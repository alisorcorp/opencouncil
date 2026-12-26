import XCTest
@testable import CouncilCore

/// A run says what became of it through its own files, so the app can be quit mid-run — or the CLI can have
/// started it — and the next launch still knows what is missing.
final class RunStateTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_789_000_000)

    private func makeRun(rounds: Int = 1, anonymous: Bool = false) throws -> (VerdictRun, URL) {
        let root = try Fixtures.tempDir("state")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("runs"), withIntermediateDirectories: true)
        let config = try CouncilConfig.parse("""
        [members.claude]
        backend = "claude"
        [members.codex]
        backend = "codex"
        [members.deepseek]
        backend = "pi"
        """)
        let dir = try RunFactory(paths: CouncilPaths(root: root), config: config)
            .create(question: "Q", members: ["claude", "codex", "deepseek"], moderator: "deepseek",
                    rounds: rounds, anonymous: anonymous, now: now, shuffle: { $0 })
        return (try VerdictRun(directory: dir), root)
    }

    private func ok(_ words: Int = 2) -> RunDone {
        RunDone(status: "ok", elapsed: 3, words: words, finished: MessageTime.format(now))
    }
    private func bad(_ why: String) -> RunDone {
        RunDone(status: "error", error: why, elapsed: 3, words: 0, finished: MessageTime.format(now))
    }

    func testAFreshRunHasNotStarted() throws {
        let (run, root) = try makeRun()
        defer { try? FileManager.default.removeItem(at: root) }
        let state = RunState.read(run)
        XCTAssertEqual(state.phase, .notStarted)
        XCTAssertFalse(state.isInterrupted, "a run nobody has asked anything of is new, not interrupted")
        XCTAssertEqual(state.pending.map(\.member), ["claude", "codex", "deepseek"])
    }

    func testARunStoppedPartWayNamesWhatIsMissing() throws {
        let (run, root) = try makeRun()
        defer { try? FileManager.default.removeItem(at: root) }
        try run.record("claude", round: 1, answer: "a", done: ok())
        let state = RunState.read(run)
        XCTAssertEqual(state.phase, .answering(round: 1))
        XCTAssertTrue(state.isInterrupted)
        XCTAssertEqual(state.pending.map(\.member), ["codex", "deepseek"])
        XCTAssertEqual(state.pending.map(\.round), [1, 1])
        XCTAssertEqual(state.answered, ["claude"])
    }

    func testASecondRoundIsOnlyPendingForMembersThatAnsweredTheFirst() throws {
        let (run, root) = try makeRun(rounds: 2)
        defer { try? FileManager.default.removeItem(at: root) }
        try run.record("claude", round: 1, answer: "a", done: ok())
        try run.record("codex", round: 1, answer: "b", done: ok())
        try run.record("deepseek", round: 1, answer: "", done: bad("crashed"))
        let state = RunState.read(run)
        XCTAssertEqual(state.phase, .answering(round: 2))
        XCTAssertEqual(state.pending.map(\.member), ["claude", "codex"], "deepseek has nothing to critique with")
    }

    func testEveryAnswerInAndNoVerdictMeansTheModeratorIsOwed() throws {
        let (run, root) = try makeRun()
        defer { try? FileManager.default.removeItem(at: root) }
        for m in ["claude", "codex", "deepseek"] { try run.record(m, round: 1, answer: "x", done: ok()) }
        let state = RunState.read(run)
        XCTAssertEqual(state.phase, .awaitingModerator)
        XCTAssertTrue(state.isInterrupted)
        XCTAssertTrue(state.pending.isEmpty)
    }

    func testInterruptedCritiqueResumesThenModeratesAndRetriesWithTheSameSavedAnswers() throws {
        let (run, root) = try makeRun(rounds: 3, anonymous: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try run.record("claude", round: 1, answer: "Save a backup.", done: ok())
        try run.record("codex", round: 1, answer: "Old view.", done: ok())
        try run.record("deepseek", round: 1, answer: "", done: bad("unavailable"))
        try run.record("claude", round: 2, answer: "partial output", done: bad("claude stopped"))
        let interrupted = RunState.read(run)
        XCTAssertEqual(interrupted.phase, .answering(round: 2))
        XCTAssertTrue(interrupted.isInterrupted)
        XCTAssertEqual(interrupted.pending, [.init(member: "codex", round: 2)])
        var live = VerdictOrchestrator(run: run)
        XCTAssertEqual(live.begin(now: now).compactMap { effect -> String? in
            if case .ask(let member, _, _) = effect { return member }
            return nil
        }, ["codex"])
        let effects = live.answered("codex", text: "Delay until Monday.", now: now)
        guard case .moderate(_, let prompt) = effects.last else { return XCTFail("expected synthesis") }
        XCTAssertTrue(prompt.contains("## Model A\n\nAnswer from round 1 of 3."))
        XCTAssertTrue(prompt.contains("Save a backup."))
        XCTAssertTrue(prompt.contains("## Model B\n\nAnswer from round 2 of 3."))
        XCTAssertTrue(prompt.contains("Delay until Monday."))
        XCTAssertFalse(prompt.contains("partial output"))
        XCTAssertFalse(prompt.contains("Old view."))
        XCTAssertFalse(prompt.contains("claude"))

        try run.record("codex", round: 2, answer: "Delay until Monday.", done: ok())
        let ready = RunState.read(run)
        XCTAssertEqual(ready.phase, .awaitingModerator)
        XCTAssertTrue(ready.isInterrupted)
        XCTAssertTrue(ready.pending.isEmpty)
        XCTAssertEqual(ready.answered, ["claude", "codex"])
        XCTAssertTrue(RunState.participants(run, round: 3).isEmpty)
        var resumed = VerdictOrchestrator(run: run)
        let expected = VerdictOrchestrator.Effect.moderate(member: "deepseek", text: prompt)
        XCTAssertEqual(resumed.begin(now: now).last, expected)

        // VerdictRuntime writes the failure marker without the reveal footer of a completed verdict.
        try "(moderator failed: timed out)\n".write(to: run.directory.appendingPathComponent("verdict.md"),
                                                   atomically: true, encoding: .utf8)
        XCTAssertEqual(RunState.read(run).phase, .moderatorFailed("timed out"))
        var retry = VerdictOrchestrator(run: run)
        XCTAssertTrue(retry.begin(now: now).isEmpty)
        XCTAssertEqual(retry.retryModerator(now: now), [expected])
        XCTAssertEqual(run.answer("claude", round: 2), "partial output")
        XCTAssertNil(run.done("codex", round: 3))
    }

    func testInsufficientUsableAnswersNeverResumeALoneCriticOrOfferAnImpossibleRetry() throws {
        let (run, root) = try makeRun(rounds: 3)
        defer { try? FileManager.default.removeItem(at: root) }
        try run.record("claude", round: 1, answer: "One", done: ok())
        try run.record("codex", round: 1, answer: "   \n", done: ok())
        try run.record("deepseek", round: 1, answer: "partial output", done: bad("stopped"))
        XCTAssertEqual(RunState.answeredIn(run, round: 1), ["claude"])
        XCTAssertEqual(RunState.read(run).phase, .tooFewAnswers)
        XCTAssertFalse(RunState.read(run).isInterrupted)
        try run.writeVerdict("(moderator failed: stopped)")
        XCTAssertEqual(RunState.read(run).phase, .tooFewAnswers)
        var o = VerdictOrchestrator(run: run)
        XCTAssertTrue(o.begin(now: now).isEmpty)
        XCTAssertTrue(o.retryModerator(now: now).isEmpty)
    }

    func testMissingAnswerTextDoesNotEraseAnEarlierAnswer() throws {
        let (run, root) = try makeRun(rounds: 2)
        defer { try? FileManager.default.removeItem(at: root) }
        for member in run.order {
            try run.record(member, round: 1, answer: "initial \(member)", done: ok())
            try run.record(member, round: 2, answer: "final \(member)", done: ok())
        }
        try FileManager.default.removeItem(at: run.answerURL("claude", round: 2))
        var o = VerdictOrchestrator(run: run)
        guard case .moderate(_, let prompt) = o.begin(now: now).last else { return XCTFail("no moderator") }
        XCTAssertTrue(prompt.contains("Round 2 has no usable text.\n\ninitial claude"))
        XCTAssertEqual(RunState.read(run).answered, run.order)
    }

    func testUnderTwoAnswersTheRunIsOverWithoutAVerdict() throws {
        let (run, root) = try makeRun()
        defer { try? FileManager.default.removeItem(at: root) }
        try run.record("claude", round: 1, answer: "x", done: ok())
        try run.record("codex", round: 1, answer: "", done: bad("crashed"))
        try run.record("deepseek", round: 1, answer: "", done: bad("crashed"))
        let state = RunState.read(run)
        XCTAssertEqual(state.phase, .tooFewAnswers)
        XCTAssertFalse(state.isInterrupted, "there is nothing a resume could do")
    }

    func testAVerdictCompletesTheRunAndCarriesItsScore() throws {
        let (run, root) = try makeRun()
        defer { try? FileManager.default.removeItem(at: root) }
        for m in ["claude", "codex", "deepseek"] { try run.record(m, round: 1, answer: "x", done: ok()) }
        try run.writeVerdict("## Consensus\nScore: 74/100 mostly agreed.")
        let state = RunState.read(run)
        XCTAssertEqual(state.phase, .complete)
        XCTAssertEqual(state.score, 74)
        XCTAssertTrue(state.isComplete)
    }

    func testAModeratorThatGaveUpLeavesItsMarkerBehind() throws {
        let (run, root) = try makeRun()
        defer { try? FileManager.default.removeItem(at: root) }
        for m in ["claude", "codex", "deepseek"] { try run.record(m, round: 1, answer: "x", done: ok()) }
        try run.writeVerdict("(moderator failed: kept failing with an API error)")
        let state = RunState.read(run)
        XCTAssertEqual(state.phase, .moderatorFailed("kept failing with an API error"))
        XCTAssertTrue(state.isInterrupted, "the answers are there; only the synthesis has to run again")
        XCTAssertEqual(state.answered.count, 3)
    }

    func testTheFixtureRunTheCLIWroteReadsAsComplete() throws {
        let run = try VerdictRun(directory: Fixtures.runDir)
        let state = RunState.read(run)
        XCTAssertEqual(state.phase, .complete)
        XCTAssertEqual(state.score, 85, "council.py's own verdict.md, scored by the app's parser")
        XCTAssertFalse(state.answered.isEmpty)
    }
}
