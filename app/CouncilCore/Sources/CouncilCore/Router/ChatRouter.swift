import Foundation

/// Who gets prompted, and with what. A pure port of `Router.route` / `Router.deliver_loop` in chat.py: the same
/// mention rules, the same reply budget, the same wrap-up behaviour and the same four-second burst coalescing.
/// It owns no I/O and no clock — the caller appends what the bus produced, ticks with the current time and the
/// set of members that can accept a prompt, and carries out the effects it returns.
public struct ChatRouter: Sendable {
    public enum Effect: Equatable, Sendable {
        /// Paste `text` into `member`'s terminal.
        case deliver(member: String, text: String)
        /// One-shot prompts have their own ledger namespace and must never be replayed.
        case independent(member: String, text: String, through: Int64)
        case discussion(member: String, text: String)
        /// Append a dim system note to the bus (visible to the CLI and the transcript too).
        case note(String)
    }

    public let members: [String]
    /// The saved roster can include a member whose backend this app can't launch.
    private let mentionRoster: [String]
    /// Replies allowed **per member** per user message, as `config.json` `budget`. Each member may have this
    /// many of its own replies routed onward before the user speaks again, so one talkative member cannot
    /// spend everyone else's turns. Changing it starts the count over.
    public var budget: Int {
        didSet { spent = [:]; noticed = [] }
    }
    /// Replies each member has had routed since the last user message.
    private var spent: [String: Int] = [:]
    /// Members already told they are out of replies, so the note is posted once each.
    private var noticed: Set<String> = []
    public private(set) var wrapping = false
    public var muted: Set<String> = []
    /// How long a burst of messages is allowed to gather before it goes out as one delivery.
    public var coalesce: TimeInterval
    /// These members return text over a protocol instead of running a command to post.
    public var directReplyMembers: Set<String> = []

    /// Every message the router has seen, in bus order (chat.py's `Router.msgs`).
    private(set) var messages: [Message] = []
    /// Per member: how far into `messages` its last delivery went (chat.py's `last`).
    private var cursors: [String: Int] = [:]
    /// Ordinary bursts coalesce until the next independent question. Keep that
    /// boundary even if the user speaks again before a slow member is free.
    private enum Pending: Sendable {
        case chat(deadline: Date, before: Int?, wrapping: Bool)
        case independent(FrozenQuestion)
        case discussion(IndependentRound)
    }
    private var pending: [String: [Pending]] = [:]
    public private(set) var independentRound: IndependentRound?
    private var answering: [String: ChatAnchor] = [:]
    /// Discuss shares selected answers only. Leave other intervening posts
    /// (e.g. a requested check) available to the next ordinary delivery.
    private var shared: [String: IndexSet] = [:]
    private var round: ReactionRound?
    /// The "not routed during wrap-up" note is posted once per wrap, not once per late mention.
    private var warnedAboutWrapMentions = false

    /// `members` is the chat's order; `history` is what the bus already holds when the chat opens. It is seeded
    /// into the buffer rather than merely counted: every cursor indexes `messages`, so handing over a count on
    /// its own would leave the cursors measuring the whole log while the buffer held only what arrived next, and
    /// the slice in `tick` would come back empty. Seeded history is context for the reaction pass and a floor for
    /// the cursors; it is never routed, so reopening a chat re-delivers nothing.
    public init(members: [String], budget: Int, history: [Message] = [], coalesce: TimeInterval = 4,
                independentRound: IndependentRound? = nil, mentionRoster: [String]? = nil) {
        self.members = members
        self.mentionRoster = mentionRoster ?? members
        self.budget = budget
        self.coalesce = coalesce
        self.messages = history
        self.independentRound = independentRound?.restored(in: history)
        for m in members { cursors[m] = history.count }
    }

    // MARK: bus

    /// Records new bus messages and routes them. Returns the notes to post; deliveries follow from `tick`.
    @discardableResult
    public mutating func append(_ new: [Message], now: Date = Date(), contextOnly: IndexSet = [],
                                independent: IndexSet = []) -> [Effect] {
        var effects: [Effect] = []
        for (offset, m) in new.enumerated() {
            messages.append(m)
            // A requested review can inform a later question, but never initiates
            // a mention or gets mistaken for a reply to a concurrent question.
            if contextOnly.contains(offset) {
                round?.contextOnly.insert(messages.count - 1)
                continue
            }
            effects += route(m, now: now, independently: independent.contains(offset))
        }
        return effects
    }

    /// chat.py `Router.route`. An unreadable record routes nothing: whatever mentions it carried did not
    /// survive either, and the only text it has is the app's account of failing to read it.
    private mutating func route(_ m: Message, now: Date, independently: Bool) -> [Effect] {
        guard !m.isNote, !m.isUnreadable else { return [] }
        var effects: [Effect] = []
        var targets: [String]
        if m.isFromUser {
            wrapping = ChatRouter.isWrapUpRequest(m.text)
            spent = [:]
            noticed = []
            targets = (m.to.isEmpty ? members : m.to).filter { $0 != Message.userSender }
            round = nil
            independentRound = nil
            warnedAboutWrapMentions = false
        } else {
            // A late answer is still an independent turn even after the user
            // moved on. It cannot mention peers or join the new reaction pass.
            if let question = answering[m.sender] {
                if question == independentRound?.question, independentRound?.waiting.contains(m.sender) == true,
                   !m.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    independentRound?.replies.removeAll { $0.sender == m.sender }
                    independentRound?.replies.append(ChatAnchor(index: messages.count - 1, message: m))
                }
                round?.contextOnly.insert(messages.count - 1)
                return []
            }
            guard independentRound == nil else { return [] }
            let addresses = Mentions.memberTargets(for: m, roster: mentionRoster)
            if wrapping {
                // The council is writing its closing statements; a late @mention would start a new thread.
                let late = addresses.contains { $0 != m.sender && $0 != Message.userSender }
                if late, !warnedAboutWrapMentions {
                    warnedAboutWrapMentions = true
                    return [.note("mentions are not routed during wrap-up")]
                }
                return []
            }
            targets = addresses.filter { $0 != m.sender && $0 != Message.userSender }
            if targets.isEmpty { return [] }
            if spent[m.sender, default: 0] >= budget {
                if noticed.insert(m.sender).inserted {
                    effects.append(.note("reply budget (\(budget)) reached for \(m.sender); say something to continue"))
                }
                return effects
            }
            spent[m.sender, default: 0] += 1
        }
        let delivered = targets.filter { members.contains($0) && !muted.contains($0) }
        if m.isFromUser && independently && !wrapping {
            freeze(m, for: delivered, now: now)
            return []
        }
        for t in delivered {
            var deadline = now.addingTimeInterval(coalesce)
            if case .chat(let original, nil, let wrap) = pending[t]?.last {
                guard wrapping != wrap else { continue }
                pending[t]?.removeLast()
                deadline = original
            }
            pending[t, default: []].append(.chat(deadline: deadline, before: nil, wrapping: wrapping))
        }
        if m.isFromUser {
            // A question put to the whole council gets the reaction pass; one addressed to a single member is
            // answered by that member, and nobody is asked to react to the answer.
            round = (!wrapping && delivered.count > 1) ? ReactionRound(replyStart: messages.count, waiting: Set(delivered)) : nil
        } else if round != nil {
            // A member pulled into the round by a mention is already replying; it does not need a nudge to react.
            for t in delivered { round?.excluded.insert(t) }
        }
        return effects
    }

    // MARK: deliveries

    private mutating func freeze(_ message: Message, for targets: [String], now: Date) {
        let question = ChatAnchor(index: messages.count - 1, message: message)
        independentRound = IndependentRound(question: question, members: targets)
        let frozen = FrozenQuestion(question: question, messages: messages, deadline: now.addingTimeInterval(coalesce))
        for member in members {
            // Even someone outside the audience can have a prior burst waiting.
            // Its delivery must stop before this question.
            if case .chat(let deadline, nil, let wrap) = pending[member]?.last {
                pending[member]?.removeLast()
                pending[member]?.append(.chat(deadline: deadline, before: question.index, wrapping: wrap))
            }
            if targets.contains(member) { pending[member, default: []].append(.independent(frozen)) }
        }
    }

    /// Claim the offer before scheduling anything. A busy recipient can take
    /// their turn later, but a second click cannot enqueue a second pass.
    @discardableResult
    public mutating func discuss(_ question: ChatAnchor, available: Set<String>) -> Bool {
        let eligible = available.intersection(members).subtracting(muted)
        guard let held = independentRound, held.question == question, held.canDiscuss(available: eligible) else {
            return false
        }
        independentRound = nil
        for reply in held.replies where eligible.contains(reply.sender) {
            pending[reply.sender, default: []].append(.discussion(held))
            spent[reply.sender, default: 0] += 1
        }
        return true
    }

    /// Deliveries whose coalescing window has passed, for members that can take a prompt right now. `ready` keeps
    /// one prompt in flight per member: a member that is working stays queued until it comes back.
    public mutating func tick(now: Date = Date(), ready: Set<String>) -> [Effect] {
        var effects: [Effect] = []
        for member in members {
            guard let next = pending[member]?.first, ready.contains(member), !muted.contains(member) else { continue }
            let direct = directReplyMembers.contains(member)
            switch next {
            case .independent(let frozen):
                guard frozen.deadline <= now else { continue }
                pending[member]?.removeFirst()
                let question = frozen.question
                answering[member] = question
                cursors[member] = question.index + 1
                shared[member] = nil
                let text = frozen.prompt(for: member, message: messages[question.index], directReply: direct)
                effects.append(.independent(member: member, text: text, through: question.id))
                continue
            case .discussion(let held):
                pending[member]?.removeFirst()
                let others = held.replies.filter { $0.sender != member }
                shared[member, default: []].formUnion(IndexSet(others.map(\.index)))
                // A fresh terminal after reopening has no memory of the question.
                let text = "The user opened discussion of this question:\n\n\(messages[held.question.index].text)\n\n"
                    + Briefing.reaction(name: member, messages: others.map { messages[$0.index] },
                                        directReply: direct, members: members)
                effects.append(.discussion(member: member, text: text))
                continue
            case .chat(let deadline, let before, let wrap):
                guard deadline <= now else { continue }
                pending[member]?.removeFirst()
                let end = before ?? messages.count
                let seen = shared.removeValue(forKey: member) ?? []
                let cursor = cursors[member] ?? 0
                let fresh = messages[min(cursor, end)..<end].indices.compactMap { index -> Message? in
                    let m = messages[index]
                    return !seen.contains(index) && m.sender != member && m.isContent ? m : nil
                }
                cursors[member] = end
                guard !fresh.isEmpty else { continue }
                if before == nil, round?.waiting.contains(member) == true { round?.started.insert(member) }
                effects.append(.deliver(member: member, text: Briefing.delivery(
                    name: member, messages: fresh, wrapping: before == nil ? wrapping : wrap,
                    directReply: direct, members: members)))
            }
        }
        effects += reactionEffects(now: now, ready: ready)
        return effects
    }

    /// R11a: once every member that received the user's message has had its turn, each of them is asked to read
    /// what the others said and reply only if it has something to add. One pass per user message, never while
    /// wrapping up, and it spends one of that member's replies like any other round.
    private mutating func reactionEffects(now: Date, ready: Set<String>) -> [Effect] {
        // The gate opens only once every member that was going to answer has been prompted and has finished.
        guard let pass = round, pass.started == pass.delivered, pass.waiting.isEmpty, !wrapping else { return [] }
        round = nil
        let candidates = pass.delivered.filter {
            ready.contains($0) && !muted.contains($0) && !pass.excluded.contains($0) && spent[$0, default: 0] < budget
        }
        guard candidates.count > 1 else { return [] }
        var effects: [Effect] = []
        for member in members where candidates.contains(member) {
            let others = messages[pass.replyStart...].indices.compactMap { index -> Message? in
                let message = messages[index]
                guard !pass.contextOnly.contains(index), message.sender != member, message.isContent else { return nil }
                return message
            }
            guard !others.isEmpty else { continue }
            effects.append(.deliver(member: member, text: Briefing.reaction(
                name: member, messages: others, directReply: directReplyMembers.contains(member), members: members)))
            spent[member, default: 0] += 1
            cursors[member] = messages.count
            pending[member] = nil
        }
        return effects
    }

    /// A member's turn ended. The reaction pass waits for all of them before it opens.
    public mutating func memberFinished(_ member: String) {
        if let question = answering.removeValue(forKey: member), question == independentRound?.question {
            independentRound?.waiting.remove(member)
        }
        guard round?.started.contains(member) == true else { return }
        round?.waiting.remove(member)
    }

    /// A member will not answer this round (it exited, is stuck on a dialog, or was muted mid-round): the pass
    /// closes without it instead of waiting forever.
    public mutating func memberUnavailable(_ member: String, inFlight: Bool = false) {
        independentRound?.waiting.remove(member)
        // A mute or dialog can happen mid-answer. Continue suppressing its
        // mentions even if the user has moved on by the time the post arrives.
        if !inFlight { answering[member] = nil }
        pending[member]?.removeAll {
            if case .chat = $0 { return false }
            return true
        }
        round?.waiting.remove(member)
        round?.delivered.remove(member)
        round?.started.remove(member)
    }

    // MARK: state

    public mutating func mute(_ member: String) {
        muted.insert(member)
        pending[member] = nil
        memberUnavailable(member, inFlight: true)
    }

    public mutating func unmute(_ member: String) { muted.remove(member) }

    /// Everything the header needs: replies left, wrapping or not. The budget is per member, so what is
    /// reported is the smallest remaining — "at least this many left for everyone".
    public var status: (budgetLeft: Int, budget: Int, wrapping: Bool) {
        let left = members.map { budget - spent[$0, default: 0] }.min() ?? budget
        return (max(left, 0), budget, wrapping)
    }

    /// Replies `member` has left before the user must speak again.
    public func repliesLeft(for member: String) -> Int { max(budget - spent[member, default: 0], 0) }

    /// Whether a delivery is queued or in flight for `member` (the composer shows it as "queued").
    public func hasPendingDelivery(for member: String) -> Bool { pending[member]?.isEmpty == false }

    public func hasIndependentQuestion(for member: String) -> Bool {
        pending[member]?.contains {
            if case .independent = $0 { return true }
            return false
        } == true
    }

    /// A quoted “wrap it up” is context. Keep the composer's eligibility
    /// preview and the router on exactly the same request text.
    public static func isWrapUpRequest(_ text: String) -> Bool {
        let request = text.contains("> ")
            ? text.components(separatedBy: "\n").filter { !$0.hasPrefix("> ") }.joined(separator: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            : text
        return isWrapUp(request)
    }

    private static let wrapRegex = try! NSRegularExpression(
        pattern: #"\bwrap(?:ping)?\s+(?:it|this|things)?\s*up\b|^/wrap\b"#, options: [.caseInsensitive])

    /// chat.py's `WRAP_RE`: "wrap it up", "wrapping up", "/wrap" at the start of the message.
    public static func isWrapUp(_ text: String) -> Bool {
        let ns = text as NSString
        return wrapRegex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) != nil
    }

    private struct ReactionRound: Sendable {
        /// Position just after the question. Timestamp IDs can collide or arrive out of order.
        let replyStart: Int
        /// Members still to finish their turn on this user message.
        var waiting: Set<String>
        /// Everyone the user's message went to, which is who the pass is offered to.
        var delivered: Set<String>
        /// Members whose delivery has actually gone out; the pass waits for all of them.
        var started: Set<String> = []
        /// Members a peer has already pulled back into the conversation with a mention.
        var excluded: Set<String> = []
        var contextOnly = IndexSet()

        init(replyStart: Int, waiting: Set<String>) {
            self.replyStart = replyStart
            self.waiting = waiting
            self.delivered = waiting
        }
    }
}
