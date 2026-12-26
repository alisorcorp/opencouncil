import Foundation

/// Only a held question is saved. Neither a terminal paste nor permission to start
/// a discussion is recoverable from this record.
public struct IndependentRound: Codable, Equatable, Sendable {
    public let question: ChatAnchor
    public let members: [String]
    public internal(set) var waiting: Set<String>
    public internal(set) var replies: [ChatAnchor] = []

    init(question: ChatAnchor, members: [String]) {
        self.question = question
        self.members = members
        waiting = Set(members)
    }

    /// A replaced log or a later user question invalidates the whole offer. A
    /// restarted terminal cannot still be answering an earlier delivery.
    public func restored(in messages: [Message]) -> Self? {
        guard question.resolve(in: messages)?.isFromUser == true,
              messages.lastIndex(where: { $0.isFromUser && $0.isContent }) == question.index,
              Set(replies.map(\.sender)).count == replies.count,
              replies.allSatisfy({ $0.index > question.index && members.contains($0.sender)
                  && $0.resolve(in: messages) != nil }) else { return nil }
        var held = self
        held.waiting = []
        return held
    }

    public func canDiscuss(available: Set<String>) -> Bool {
        waiting.isEmpty && replies.count >= 2 && replies.contains { available.contains($0.sender) }
    }
}

/// Built once, before any answer can arrive. The context is common to everyone,
/// regardless of how far each terminal's normal chat cursor has advanced.
struct FrozenQuestion: Sendable {
    let question: ChatAnchor
    let context: String
    let deadline: Date

    init(question: ChatAnchor, messages: [Message], deadline: Date) {
        self.question = question
        self.deadline = deadline
        // Keep a bounded tail for long chats. Always send the full question,
        // even if that alone exceeds the context allowance.
        var remaining = 24_000
        var lines = [String]()
        for message in messages[..<question.index].reversed() where message.isContent {
            let line = Briefing.formatLines([message], me: "")
            if line.count > remaining {
                if remaining > 100 {
                    lines.append("[\(message.sender), excerpt] … " + line.suffix(remaining - 50))
                }
                lines.append("[Older context omitted]")
                break
            }
            lines.append(line)
            remaining -= line.count + 2
        }
        context = lines.isEmpty ? "" : "Prior conversation for context only:\n\n"
            + lines.reversed().joined(separator: "\n\n") + "\n\n"
    }

    func prompt(for member: String, message: Message, directReply: Bool) -> String {
        context + Briefing.delivery(name: member, messages: [message], directReply: directReply)
            + "\n\nAnswer the new question independently. Do not consult the live chat, council log, "
            + "transcript or other members' replies. Do not @mention anyone. The user will decide "
            + "when to open discussion. Existing project permissions still apply."
    }
}
