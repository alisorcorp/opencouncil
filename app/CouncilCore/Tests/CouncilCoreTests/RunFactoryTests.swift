import XCTest
@testable import CouncilCore

/// A run the app creates has to be a run the CLI can read: `council runs`, `council show` and a resumed
/// `council ask` all work off this directory layout (R20).
final class RunFactoryTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_789_000_000)   // 2026-09-09 local

    private func factory() throws -> (RunFactory, CouncilPaths, URL) {
        let root = try Fixtures.tempDir("runs")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("runs"), withIntermediateDirectories: true)
        let config = try CouncilConfig.parse("""
        [defaults]
        members = ["claude", "codex"]
        moderator = "deepseek"
        length = "about 200 words"
        [members.claude]
        backend = "claude"
        label = "Claude"
        [members.codex]
        backend = "codex"
        label = "Codex"
        model = "gpt-6"
        [members.deepseek]
        backend = "pi"
        label = "DeepSeek"
        model = "deepseek/v4.1"
        provider = "openrouter"
        [members.local]
        backend = "openai"
        label = "Local"
        model = "qwen"
        """)
        let paths = CouncilPaths(root: root)
        return (RunFactory(paths: paths, config: config), paths, root)
    }

    func testTheDirectoryLooksLikeThePythonOne() throws {
        let (factory, paths, root) = try factory()
        defer { try? FileManager.default.removeItem(at: root) }
        let dir = try factory.create(question: "Should we ship the router this week?",
                                     members: ["claude", "codex"], moderator: "deepseek", rounds: 2, now: now)
        XCTAssertEqual(dir.deletingLastPathComponent(), paths.runs)
        XCTAssertTrue(dir.lastPathComponent.hasSuffix("_should-we-ship-the-router-this-week"), dir.lastPathComponent)
        let fm = FileManager.default
        XCTAssertTrue(fm.fileExists(atPath: dir.appendingPathComponent("r1").path))
        XCTAssertTrue(fm.fileExists(atPath: dir.appendingPathComponent("r2").path))
        XCTAssertFalse(fm.fileExists(atPath: dir.appendingPathComponent("r3").path))
        let question = try String(contentsOf: dir.appendingPathComponent("question.md"), encoding: .utf8)
        XCTAssertEqual(question, "Should we ship the router this week?\n")

        let cfg = try RunConfig.load(from: dir)
        XCTAssertEqual(cfg.order, ["claude", "codex"])
        XCTAssertEqual(cfg.rounds, 2)
        XCTAssertFalse(cfg.anonymous)
        XCTAssertEqual(cfg.length, "about 200 words")
        XCTAssertEqual(cfg.questionPreview, "Should we ship the router this week?")
        XCTAssertEqual(cfg.members["codex"]?.model, "gpt-6")
        XCTAssertEqual(cfg.members["claude"]?.alias, "Claude", "a named run aliases nobody")
        XCTAssertEqual(cfg.moderator.name, "deepseek")
        XCTAssertEqual(cfg.moderator.provider, "openrouter", "the moderator has to be launchable from this alone")
    }

    func testRedoPreservesTheOriginalAndOnlyAsksTheNewModerator() throws {
        let (factory, paths, root) = try factory()
        defer { try? FileManager.default.removeItem(at: root) }
        let dir = try factory.create(question: "When should we go?", members: ["claude", "codex"],
                                     moderator: "deepseek", rounds: 2, anonymous: true, now: now, shuffle: { $0 })
        let original = try VerdictRun(directory: dir)
        try original.record("claude", round: 1, answer: "Saturday", done: RunDone(status: "ok"))
        try original.record("codex", round: 1, answer: "Friday", done: RunDone(status: "ok"))
        try original.record("codex", round: 2, answer: "Sunday", done: RunDone(status: "ok"))
        try original.writeVerdict("Original verdict")
        try original.writeTranscript(verdict: "Original verdict")
        try SessionAppState.update(in: dir) { $0.sessionIds = ["codex": "old-secret"] }
        try factory.prepareSessions(in: dir, cwd: root)
        let verdict = original.verdict
        let transcript = try Data(contentsOf: dir.appendingPathComponent("transcript.md"))

        // The member who missed the final round isn't even configured any more.
        var config = factory.config
        config.members["claude"] = nil
        let current = RunFactory(paths: paths, config: config)
        let later = now.addingTimeInterval(86_400)
        let target = try current.redoVerdict(from: dir, moderator: "codex", now: later)
        let copy = try VerdictRun(directory: target)
        XCTAssertEqual(copy.config.verdictSource, dir.lastPathComponent)
        XCTAssertEqual(copy.question, original.question)
        XCTAssertEqual(copy.config.members, original.config.members)
        XCTAssertEqual(copy.order, original.order)
        XCTAssertTrue(copy.anonymous)
        XCTAssertNil(copy.verdict)
        XCTAssertTrue(SessionAppState.load(from: target).sessionIds.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: RunFactory.sessionsDirectory(of: target).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.appendingPathComponent("transcript.md").path))
        XCTAssertEqual(SessionStore.runSummary(directory: target)?.lastActivity, later)
        XCTAssertEqual(RunState.read(copy).phase, .awaitingModerator)
        let sessions = try current.prepareSessions(in: target, cwd: target)
        XCTAssertEqual(try ChatConfig.load(from: sessions).order, ["codex"])
        var resumed = VerdictOrchestrator(run: copy)
        let effects = resumed.begin(now: later)
        let prompts = effects.compactMap { effect -> String? in
            switch effect {
            case .ask: XCTFail("A redo must never request missing replies")
            case .moderate(let member, let text):
                XCTAssertEqual(member, "codex")
                return text
            default: break
            }
            return nil
        }
        XCTAssertEqual(prompts.count, 1)
        let prompt = try XCTUnwrap(prompts.first)
        XCTAssertTrue(prompt.contains("Saturday"))
        XCTAssertTrue(prompt.contains("Sunday"))
        for hidden in ["Friday", "Original verdict", "Claude", "Codex"] {
            XCTAssertFalse(prompt.contains(hidden))
        }
        try copy.writeVerdict("New verdict")
        var finished = VerdictOrchestrator(run: copy)
        XCTAssertEqual(finished.begin(now: later), [])
        XCTAssertEqual(finished.retryModerator(now: later), [])
        XCTAssertEqual(original.verdict, verdict)
        XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent("transcript.md")), transcript)
        XCTAssertNil(try RunConfig.load(from: dir).verdictSource)
        XCTAssertNotEqual(try current.redoVerdict(from: dir, moderator: "codex", now: later), target)
    }

    func testRedoRequiresAFinishedRunTwoDistinctAnswersAndAHostableModerator() throws {
        let (factory, paths, root) = try factory()
        defer { try? FileManager.default.removeItem(at: root) }
        let dir = try factory.create(question: "Which day?", members: ["claude", "codex"],
                                     moderator: "deepseek", now: now)
        let run = try VerdictRun(directory: dir)
        try run.record("claude", round: 1, answer: "Sunday", done: RunDone(status: "ok"))
        try run.writeVerdict("Legacy verdict")
        XCTAssertThrowsError(try factory.redoVerdict(from: dir, moderator: "codex"))
        try run.record("codex", round: 1, answer: "Friday", done: RunDone(status: "ok"))
        XCTAssertThrowsError(try factory.redoVerdict(from: dir, moderator: "local"))
        XCTAssertThrowsError(try factory.redoVerdict(from: dir, moderator: "missing"))
        try run.writeVerdict("(moderator failed: offline)")
        XCTAssertThrowsError(try factory.redoVerdict(from: dir, moderator: "codex"))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: paths.runs.path), [dir.lastPathComponent])
    }

    func testAnAnonymousRunHidesWhoIsWho() throws {
        let (factory, _, root) = try factory()
        defer { try? FileManager.default.removeItem(at: root) }
        // A fixed shuffle, so the test is about the aliasing rather than about luck.
        let dir = try factory.create(question: "Q", members: ["claude", "codex"], moderator: "deepseek",
                                     anonymous: true, now: now, shuffle: { $0.reversed() })
        let cfg = try RunConfig.load(from: dir)
        XCTAssertEqual(cfg.order, ["codex", "claude"], "order follows the shuffle, not the roster")
        XCTAssertEqual(cfg.members["codex"]?.alias, "Model A")
        XCTAssertEqual(cfg.members["claude"]?.alias, "Model B")
        XCTAssertTrue(cfg.anonymous)
    }

    func testAnAttachmentIsFencedLongerThanAnythingInsideIt() throws {
        let (factory, _, root) = try factory()
        defer { try? FileManager.default.removeItem(at: root) }
        let plain = root.appendingPathComponent("notes.md")
        try "just text\n\n".write(to: plain, atomically: true, encoding: .utf8)
        let fenced = root.appendingPathComponent("readme.md")
        try "before\n```swift\nlet x = 1\n```\nafter\n".write(to: fenced, atomically: true, encoding: .utf8)

        let dir = try factory.create(question: "Look at these", members: ["claude", "codex"],
                                     moderator: "deepseek", attachments: [plain, fenced], now: now)
        let text = try String(contentsOf: dir.appendingPathComponent("question.md"), encoding: .utf8)
        XCTAssertTrue(text.hasPrefix("Look at these\n"))
        XCTAssertTrue(text.contains("## Attached file: notes.md\n\n```\njust text\n```"), text)
        XCTAssertTrue(text.contains("## Attached file: readme.md\n\n````\nbefore"), "a file with fences needs a longer one")
        XCTAssertTrue(text.contains("after\n````\n"))
        XCTAssertEqual(try RunConfig.load(from: dir).attachments, ["notes.md", "readme.md"])
    }

    func testARunIsNotHalfCreatedWhenSomethingIsWrong() throws {
        let (factory, paths, root) = try factory()
        defer { try? FileManager.default.removeItem(at: root) }
        let missing = root.appendingPathComponent("nope.txt")
        XCTAssertThrowsError(try factory.create(question: "Q", members: ["claude", "codex"],
                                                moderator: "deepseek", attachments: [missing], now: now))
        let left = try FileManager.default.contentsOfDirectory(atPath: paths.runs.path)
        XCTAssertTrue(left.isEmpty, "a failed run leaves nothing behind: \(left)")
    }

    func testTheRulesAboutWhoCanBeInARun() throws {
        let (factory, _, root) = try factory()
        defer { try? FileManager.default.removeItem(at: root) }
        XCTAssertThrowsError(try factory.create(question: "Q", members: ["claude"], moderator: "deepseek", now: now)) {
            XCTAssertEqual($0 as? RunFactory.CreateError, .tooFewMembers)
        }
        XCTAssertThrowsError(try factory.create(question: "Q", members: ["claude", "nobody"],
                                                moderator: "deepseek", now: now)) {
            XCTAssertEqual($0 as? RunFactory.CreateError, .unknownMember("nobody"))
        }
        XCTAssertThrowsError(try factory.create(question: "Q", members: ["claude", "local"],
                                                moderator: "deepseek", now: now)) {
            XCTAssertEqual($0 as? RunFactory.CreateError, .notHostable("local"))
        }
        XCTAssertThrowsError(try factory.create(question: "   ", members: ["claude", "codex"],
                                                moderator: "deepseek", now: now)) {
            XCTAssertEqual($0 as? RunFactory.CreateError, .emptyQuestion)
        }
    }

    // MARK: interop

    /// The strongest check available without spending anyone's quota: council.py's own `Run` class reads the
    /// directory the app wrote, and reports the same fields back.
    func testCouncilPyReadsARunTheAppCreated() throws {
        let repo = try repoRoot()
        let (factory, _, root) = try factory()
        defer { try? FileManager.default.removeItem(at: root) }
        let dir = try factory.create(question: "Is the ledger enough?", members: ["claude", "codex"],
                                     moderator: "deepseek", rounds: 2, anonymous: true, now: now,
                                     shuffle: { $0.reversed() })

        let script = """
        import sys
        sys.path.insert(0, sys.argv[1])
        import council
        run = council.Run(sys.argv[2])
        print(run.rounds, run.anonymous, ",".join(run.order), run.display("claude"), run.cfg["length"], sep="|")
        print(run.answer_path("claude", 1).name, run.done_path("codex", 2).name, sep="|")
        """
        let python = Process()
        python.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        python.arguments = ["python3", "-c", script, repo.path, dir.path]
        let pipe = Pipe()
        python.standardOutput = pipe
        python.standardError = pipe
        try python.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        python.waitUntilExit()
        let output = String(data: data, encoding: .utf8) ?? ""
        XCTAssertEqual(python.terminationStatus, 0, "council.py could not read the run:\n\(output)")
        let lines = output.split(separator: "\n").map(String.init)
        XCTAssertEqual(lines.first, "2|True|codex,claude|Model B|about 200 words", output)
        XCTAssertEqual(lines.last, "claude.md|codex.done", output)
    }

    private func repoRoot() throws -> URL {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { url = url.deletingLastPathComponent() }
        try XCTSkipUnless(FileManager.default.fileExists(atPath: url.appendingPathComponent("council.py").path),
                          "council.py not found at \(url.path)")
        return url
    }
}
