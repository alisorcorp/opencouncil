import Foundation

/// A live run and a run loaded from disk use the same rules. A critique needs two replies from the
/// preceding round. Synthesis can use the last successful reply from each distinct member.
struct VerdictHistory: Sendable {
    typealias Records = [Int: [String: VerdictOrchestrator.Answer]]
    let order: [String]
    let rounds: Int
    var records: Records
    private var moderatorOnly = false

    init(order: [String], rounds: Int, records: Records) {
        var seen = Set<String>()
        self.order = order.filter { seen.insert($0).inserted }
        self.rounds = max(rounds, 1)
        self.records = records
    }

    init(run: VerdictRun) {
        self.init(order: run.order, rounds: run.rounds, records: [:])
        moderatorOnly = run.config.verdictSource != nil
        for round in 1...rounds {
            for member in order {
                // An answer file alone may still be in flight. The .done record commits the result.
                guard let done = run.done(member, round: round) else { continue }
                records[round, default: [:]][member] = .init(text: run.answer(member, round: round), done: done)
            }
        }
    }

    func lastSuccess(_ member: String) -> Int? {
        (1...rounds).reversed().first { records[$0]?[member]?.isOK == true }
    }

    var contributors: [String] { order.filter { lastSuccess($0) != nil } }

    func answered(in round: Int) -> [String] {
        order.filter { records[round]?[$0]?.isOK == true }
    }

    func participants(in round: Int) -> [String] {
        guard round > 1 else { return order }
        let previous = answered(in: round - 1)
        return previous.count >= RunState.minimumAnswers ? previous : []
    }

    /// Only the first unfinished round is due. Never ask a lone survivor to critique on resume.
    var pendingRound: (number: Int, members: [String])? {
        guard !moderatorOnly else { return nil }
        for round in 1...rounds {
            let due = participants(in: round)
            if due.isEmpty { break }
            let missing = due.filter { records[round]?[$0] == nil }
            if !missing.isEmpty { return (round, missing) }
        }
        return nil
    }
}

/// What a run directory says about itself. Derived from the files alone, so a run the app was in the middle
/// of when it quit — or one the CLI started — reads the same on the next launch: nothing about a run's
/// progress lives only in memory.
public struct RunState: Sendable, Equatable {
    public enum Phase: Sendable, Equatable {
        /// Nothing has been recorded: the run directory exists and no member has been asked yet.
        case notStarted
        /// This round still has members to hear from.
        case answering(round: Int)
        /// No more member rounds are due and the moderator has not produced a verdict.
        case awaitingModerator
        /// `verdict.md` holds the CLI's moderator-failure marker.
        case moderatorFailed(String)
        /// Fewer than two members answered, so there is nothing to synthesize.
        case tooFewAnswers
        case complete
    }

    /// One member's round that has not been decided yet — what a resume would ask again.
    public struct Pending: Sendable, Equatable {
        public let member: String
        public let round: Int
        public init(member: String, round: Int) { self.member = member; self.round = round }
    }

    public var phase: Phase
    /// Members and rounds with no `.done` file, in run order.
    public var pending: [Pending]
    /// Members who answered the current round while asking, or any round once synthesis is due.
    public var answered: [String]
    public var score: Int?

    /// The CLI writes this into `verdict.md` when the moderator itself failed.
    public static let moderatorFailurePrefix = "(moderator failed:"

    public var isComplete: Bool { phase == .complete }

    /// True when work was started and stopped part way: the app was quit, or the CLI's run was abandoned.
    /// A run that has not been touched at all is not interrupted, it is simply new.
    public var isInterrupted: Bool {
        switch phase {
        case .notStarted, .complete, .tooFewAnswers: return false
        case .moderatorFailed: return true
        case .answering: return !answered.isEmpty || pending.count < expected
        case .awaitingModerator: return true
        }
    }

    /// How many member-rounds the run expects in total; used only to tell a fresh run from a half-done one.
    private var expected: Int

    public init(phase: Phase, pending: [Pending], answered: [String], score: Int? = nil, expected: Int = 0) {
        self.phase = phase
        self.pending = pending
        self.answered = answered
        self.score = score
        self.expected = expected
    }

    /// Reads the state off disk.
    public static func read(_ run: VerdictRun) -> RunState {
        read(VerdictHistory(run: run), verdict: run.verdict)
    }

    static func read(_ history: VerdictHistory, verdict: String?) -> RunState {
        let answered = history.contributors
        let enough = answered.count >= minimumAnswers
        if let verdict {
            let trimmed = verdict.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix(moderatorFailurePrefix) {
                let reason = trimmed.dropFirst(moderatorFailurePrefix.count)
                    .trimmingCharacters(in: CharacterSet(charactersIn: " )\n"))
                let failure = Phase.moderatorFailed(reason.isEmpty ? "the moderator failed" : reason)
                return RunState(phase: enough ? failure : .tooFewAnswers, pending: [], answered: answered)
            }
            return RunState(phase: .complete, pending: [], answered: answered, score: ConsensusScore.parse(verdict))
        }

        if let (round, missing) = history.pendingRound {
            let pending = missing.map { Pending(member: $0, round: round) }
            let phase: Phase = history.records.isEmpty ? .notStarted : .answering(round: round)
            return RunState(phase: phase, pending: pending, answered: history.answered(in: round),
                            expected: history.order.count * round)
        }
        return RunState(phase: enough ? .awaitingModerator : .tooFewAnswers, pending: [], answered: answered)
    }

    public static let minimumAnswers = 2

    /// Everyone in round one, then the previous round's respondents if at least two remain.
    public static func participants(_ run: VerdictRun, round: Int) -> [String] {
        VerdictHistory(run: run).participants(in: round)
    }

    /// Members with a usable answer in `round`, in run order.
    public static func answeredIn(_ run: VerdictRun, round: Int) -> [String] {
        VerdictHistory(run: run).answered(in: round)
    }
}
