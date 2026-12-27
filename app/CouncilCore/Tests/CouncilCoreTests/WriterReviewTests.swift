import XCTest
@testable import CouncilCore

final class WriterReviewTests: XCTestCase {
    private let fm = FileManager.default
    private var root: URL!
    private var project: URL!
    private var session: URL!
    private var alias: URL!
    private var reader: URL!

    override func setUpWithError() throws {
        root = try Fixtures.tempDir("review")
        project = root.appendingPathComponent("My project = café")
        alias = root.appendingPathComponent("linked project")
        session = project.appendingPathComponent("chats/test")
        try fm.createDirectory(at: session, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: alias, withDestinationURL: project)
        try Data("original".utf8).write(to: project.appendingPathComponent("source"))
        try Data("settings".utf8).write(to: session.appendingPathComponent("config.json"))
        try Data().write(to: session.appendingPathComponent("chat.jsonl"))
        reader = root.appendingPathComponent("test-reader")
        try writeExecutable("""
        #!/bin/sh
        set -e
        [ "$(cat source)" = original ]
        if (echo edited > source) 2>/dev/null; then exit 11; fi
        if (echo added > new-file) 2>/dev/null; then exit 12; fi
        if /bin/mv source moved 2>/dev/null; then exit 13; fi
        if /bin/rm source 2>/dev/null; then exit 14; fi
        if (echo edited > "$COUNCIL_CHAT/config.json") 2>/dev/null; then exit 15; fi
        echo reply >> "$COUNCIL_CHAT/chat.jsonl"
        echo event >> "$COUNCIL_CHAT/events.jsonl"
        """, to: reader)
    }

    override func tearDownWithError() throws { if let root { try fm.removeItem(at: root) } }

    private func writeExecutable(_ text: String, to url: URL) throws {
        try text.write(to: url, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    }

    private var context: LaunchContext {
        let tools = ToolLocations(claude: reader, codex: reader, pi: reader, kimi: reader, dsh: reader, agy: reader)
        return LaunchContext(sessionDir: session, cwd: alias,
                             baseEnvironment: ["PATH": "/usr/bin:/bin", "HOME": root.path, "CODEX_HOME": root.path],
                             tools: tools, effort: "high", writer: "writer")
    }

    private func run(_ plan: LaunchPlan) throws -> Int32 {
        let process = Process()
        process.executableURL = plan.executable
        process.arguments = plan.arguments
        process.currentDirectoryURL = plan.currentDirectory
        process.environment = plan.environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }

    func testNewAndExistingChats() throws {
        let config = try CouncilConfig.parse("""
        [members.claude]
        backend = "claude"
        [members.codex]
        backend = "codex"
        [members.deepseek]
        backend = "dsh"
        """)
        let names = ["claude", "codex", "deepseek"]
        let factory = ChatSessionFactory(paths: CouncilPaths(root: root), config: config)
        let review = try factory.create(title: "Review", members: names, cwd: project, writer: "codex")
        let chat = try ChatConfig.load(from: review)
        XCTAssertEqual(chat.writer, "codex")
        XCTAssertEqual(names.map { chat.role(for: $0) }, [.reviewer, .writer, .reviewer])
        XCTAssertNil(chat.role(for: Message.userSender))

        let normal = try factory.create(title: "Normal", members: names, cwd: project)
        let old = try ChatConfig.load(from: normal)
        XCTAssertNil(old.writer)
        XCTAssertNil(old.role(for: "codex"))
        let data = try JSONEncoder().encode(old)
        XCTAssertNil((try JSONSerialization.jsonObject(with: data) as? [String: Any])?["writer"])
        for roster in [["claude", "deepseek"], ["codex"], ["codex", "codex"]] {
            XCTAssertThrowsError(try factory.create(title: "Bad", members: roster, cwd: project, writer: "codex")) {
                XCTAssertEqual($0 as? ChatSessionFactory.CreateError, .invalidWriter)
            }
        }
    }

    func testBriefingsCoverBothTransportsAndResume() {
        for direct in [true, false] {
            func brief(_ member: String, writer: String?) -> String {
                Briefing.briefing(name: member, members: ["author", "reviewer"], cwd: project.path,
                                  resumeDirectory: session, backend: direct ? .dsh : .claude, writer: writer)
            }
            XCTAssertTrue(brief("author", writer: "author").contains("only writer"))
            let review = brief("reviewer", writer: "author")
            XCTAssertTrue(review.contains("read-only reviewer"))
            XCTAssertTrue(review.contains("Only author"))
            XCTAssertTrue(review.contains("independently"))
            XCTAssertTrue(review.contains("transcript.md"))
            XCTAssertEqual(review.contains("mcp__web__web_search"), direct)
            XCTAssertEqual(review.contains("council post --as"), !direct)
            XCTAssertFalse(brief("reviewer", writer: nil).contains("read-only reviewer"))
        }
    }

    func testWriterKeepsNormalLaunchAndCanEdit() throws {
        let tool = root.appendingPathComponent("writer")
        try writeExecutable("#!/bin/sh\necho updated > source", to: tool)
        var ctx = context
        ctx.tools.claude = tool
        let member = MemberLaunchSpec(name: "writer", backend: .claude, chatArgs: ["--permission-mode", "acceptEdits"])
        let plan = try LaunchPlanner.plan(member: member, context: ctx)
        ctx.writer = nil
        ctx.newSessionId = { plan.sessionId! }
        XCTAssertEqual(try LaunchPlanner.plan(member: member, context: ctx), plan)
        XCTAssertEqual(try run(plan), 0)
        XCTAssertEqual(try String(contentsOf: project.appendingPathComponent("source"), encoding: .utf8), "updated\n")
    }

    func testClaudeReviewerAlwaysHasTheSameStrictReadOnlyLaunch() throws {
        var ctx = context
        ctx.resumeSessionId = "previous"
        let reviewer = MemberLaunchSpec(name: "review", backend: .claude,
                                        chatArgs: ["--mcp-config", "extra.json", "--dangerously-skip-permissions"])
        let original = try LaunchPlanner.plan(member: reviewer, context: ctx)
        XCTAssertEqual(original.arguments.filter { $0 == "--strict-mcp-config" }.count, 1)
        XCTAssertFalse(original.arguments.contains("extra.json"))
        XCTAssertEqual(original.executable.path, "/usr/bin/sandbox-exec")
        ctx.leanClaude = true
        XCTAssertEqual(try LaunchPlanner.plan(member: reviewer, context: ctx), original)
    }

    func testSandboxProtectsLiveProjectAndLeavesOnlyTheBusWritableInTheChat() throws {
        let backends = CouncilConfig.Backend.allCases.filter(\.isTerminalBackend)
        for backend in backends {
            var ctx = context
            ctx.resumeSessionId = "restore"
            if backend == .codex || backend.usesACP { ctx.tools.redirectTerminalBackends(to: reader) }
            let spec = MemberLaunchSpec(name: "reviewer", backend: backend, chatArgs: ["--auto", "--dangerously-skip-permissions"])
            let plan = try LaunchPlanner.plan(member: spec, context: ctx)
            XCTAssertEqual(plan.executable.path, "/usr/bin/sandbox-exec")
            XCTAssertEqual(plan.sessionId, "restore")
            XCTAssertFalse(plan.arguments.contains("--auto"))
            XCTAssertFalse(plan.arguments.contains("--dangerously-skip-permissions"))
            XCTAssertEqual(try run(plan), 0, backend.rawValue)
        }
        XCTAssertEqual(try String(contentsOf: project.appendingPathComponent("source"), encoding: .utf8), "original")
        XCTAssertEqual(try String(contentsOf: session.appendingPathComponent("chat.jsonl"), encoding: .utf8),
                       String(repeating: "reply\n", count: backends.count))
        XCTAssertEqual(try String(contentsOf: session.appendingPathComponent("events.jsonl"), encoding: .utf8),
                       String(repeating: "event\n", count: backends.count))
    }

    func testDSHStillUsesACPAndTheWebAdapter() throws {
        var ctx = context
        ctx.tools.dshBridge = root.appendingPathComponent("dsh-council.mjs")
        let spec = MemberLaunchSpec(name: "deepseek", backend: .dsh, chatArgs: [],
                                    model: "~deepseek/deepseek-flash-latest", provider: "openrouter")
        let plan = try LaunchPlanner.plan(member: spec, context: ctx)
        XCTAssertTrue(plan.usesACP)
        XCTAssertEqual(plan.environment["DSH_PERMISSION_MODE"], "read-only")
        XCTAssertTrue(plan.arguments.contains(ctx.tools.dshBridge!.path))
        XCTAssertEqual(plan.arguments.suffix(2), ["openrouter", spec.model])
    }

    func testNeonReviewerKeepsTheSandboxAndDoesNotBypassApprovals() throws {
        var ctx = context
        ctx.tools.agyBridge = root.appendingPathComponent("agy-council.mjs")
        let spec = MemberLaunchSpec(name: "gemini", backend: .agy, chatArgs: ["--dangerously-skip-permissions"],
                                    model: "gemini-4-neon-xhigh", provider: "google-ai-pro")
        let plan = try LaunchPlanner.plan(member: spec, context: ctx)
        XCTAssertTrue(plan.usesACP)
        XCTAssertEqual(plan.executable.path, "/usr/bin/sandbox-exec")
        XCTAssertTrue(plan.arguments.contains(ctx.tools.agyBridge!.path))
        XCTAssertFalse(plan.arguments.contains("--dangerously-skip-permissions"))
        XCTAssertEqual(plan.arguments.suffix(2), ["google-ai-pro", spec.model])
    }

    func testNoLaunchIfTheFolderCannotBeResolved() {
        var ctx = context
        ctx.cwd = root.appendingPathComponent("missing")
        XCTAssertThrowsError(try LaunchPlanner.plan(member: .init(name: "r", backend: .claude, chatArgs: []), context: ctx))
    }

    func testCodexRefusesUnsupportedLogPath() throws {
        var ctx = context
        ctx.sessionDir = root.appendingPathComponent("chat \"log\"")
        try fm.createDirectory(at: ctx.sessionDir, withIntermediateDirectories: true)
        XCTAssertThrowsError(try LaunchPlanner.plan(member: .init(name: "r", backend: .codex, chatArgs: []), context: ctx)) {
            XCTAssertEqual($0 as? ReviewerAccess.Failure, .unsupportedChatPath)
        }
    }

    func testCodexRejectsUnverifiedSandboxBeforeStartingOrResuming() throws {
        let unsupported = root.appendingPathComponent("unsupported-codex")
        try writeExecutable("""
        #!/bin/sh
        if [ "$1" = sandbox ]; then exit 0; fi
        touch launched
        """, to: unsupported)
        var ctx = context
        ctx.tools.codex = unsupported
        for resume in [nil, "restore"] {
            ctx.resumeSessionId = resume
            let member = MemberLaunchSpec(name: "r", backend: .codex, chatArgs: ["--yolo", "-m", "chosen-model"])
            let plan = try LaunchPlanner.plan(member: member, context: ctx)
            XCTAssertTrue(plan.arguments.contains("chosen-model"))
            XCTAssertFalse(plan.arguments.contains("--yolo"))
            XCTAssertTrue(plan.arguments.contains("never"))
            XCTAssertNotEqual(try run(plan), 0)
            XCTAssertFalse(fm.fileExists(atPath: project.appendingPathComponent("launched").path))
        }
    }

    /// Explicit opt-in. Both branches invoke the local sandbox subcommand only. The second
    /// applies the exact permission arguments the app forwarded to the TUI to our test reader.
    func testInstalledCodexSandbox() throws {
        guard let tool = ProcessInfo.processInfo.environment["COUNCIL_TEST_CODEX"] else {
            throw XCTSkip("Set COUNCIL_TEST_CODEX to the absolute path of a local codex executable.")
        }
        let probe = root.appendingPathComponent("sandbox probe")
        try writeExecutable("""
        #!/bin/sh
        if [ "$1" = sandbox ]; then shift; exec "$TEST_TOOL" sandbox "$@"; fi
        while [ "$#" -gt 4 ]; do shift; done
        exec "$TEST_TOOL" sandbox "$@" -- "$TEST_READER"
        """, to: probe)
        var ctx = context
        ctx.tools.codex = probe
        ctx.cwd = root.appendingPathComponent("A \"quoted\" project")
        try fm.createDirectory(at: ctx.cwd, withIntermediateDirectories: true)
        try Data("original".utf8).write(to: ctx.cwd.appendingPathComponent("source"))
        ctx.baseEnvironment["TEST_TOOL"] = tool
        ctx.baseEnvironment["TEST_READER"] = reader.path
        let plan = try LaunchPlanner.plan(member: .init(name: "r", backend: .codex, chatArgs: []), context: ctx)
        XCTAssertEqual(try run(plan), 0)
        XCTAssertEqual(try String(contentsOf: session.appendingPathComponent("chat.jsonl"), encoding: .utf8), "reply\n")
    }
}
