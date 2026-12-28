import XCTest
@testable import CouncilCore

final class BranchPointTests: XCTestCase {
    private let fm = FileManager.default
    private var paths: CouncilPaths!
    private var parent: URL!
    private let now = MessageTime.parse("2026-12-01T10:11:12")!
    private var bus: Bus { Bus(directory: parent) }

    override func setUpWithError() throws {
        paths = CouncilPaths(root: try Fixtures.tempDir("branches"))
        try fm.createDirectory(at: paths.chats, withIntermediateDirectories: false)
        parent = paths.chats.appendingPathComponent(Fixtures.chatDir.lastPathComponent, isDirectory: true)
        try fm.copyItem(at: Fixtures.chatDir, to: parent)
    }

    override func tearDownWithError() throws {
        if let paths { try fm.removeItem(at: paths.root) }
    }

    private func point(at index: Int, in directory: URL? = nil) throws -> BranchPoint {
        let source = try XCTUnwrap(SessionStore.chatSummary(directory: directory ?? parent))
        let messages = try Bus(directory: source.directory).readAll()
        return try XCTUnwrap(BranchPoint(source: source, messages: messages, index: index))
    }

    func testCopiesExactlyThroughTheSelectedDuplicateIncludingNotesAndCLIFields() throws {
        let prefix = """
        {"id":9, "from":"system", "text":"note", "kind":"note"}

        {"id":5, "from":"user", "text":"@codex first", "to":["codex"], "extra":"CLI field"}
        {"id":5, "from":"codex", "text":"second 🧩"}

        """
        try Data(prefix.utf8).write(to: bus.logURL)
        let choice = try point(at: 2)
        XCTAssertEqual(choice.message.text, "second 🧩")
        try bus.appendRaw(Message(id: 5, ts: "", sender: "user", text: "later"))
        let file = try FileHandle(forWritingTo: bus.logURL)
        try file.seekToEnd()
        try file.write(contentsOf: Data(#"{"id":6,"from":"codex"}"#.utf8))
        try file.close()
        let original = try Data(contentsOf: bus.logURL)

        let directory = try choice.create(title: "  Another idea  ", in: paths, now: now)
        let child = Bus(directory: directory)
        XCTAssertEqual(try Data(contentsOf: child.logURL), Data(prefix.utf8))
        let history = try child.readAll()
        XCTAssertEqual(history.map(\.text), ["note", "@codex first", "second 🧩"])
        let config = try ChatConfig.load(from: directory)
        XCTAssertEqual(config.title, "Another idea")
        XCTAssertEqual(directory.lastPathComponent, "2026-12-01_101112_another-idea")
        XCTAssertEqual(try String(contentsOf: directory.appendingPathComponent("transcript.md"), encoding: .utf8),
                       Transcript.render(config: config, messages: history))
        try child.append(sender: "user", text: "new direction", members: config.order)
        XCTAssertEqual(try Data(contentsOf: bus.logURL), original)
        XCTAssertEqual(try child.readAll().last?.text, "new direction")
    }

    func testBranchesKeepOnlyBookmarksAndCompletedChecksAtTheSelectedPoint() throws {
        try Data().write(to: bus.logURL)
        let history = [
            Message(id: 7, ts: "", sender: "claude", text: "Ready."),
            Message(id: 7, ts: "", sender: "codex", text: "The tests failed."),
            Message(id: 6, ts: "", sender: "claude", text: "Revised: wait for the tests.")
        ]
        for message in history { try bus.appendRaw(message) }
        let bookmarks = history.indices.map { MessageBookmark(index: $0, message: history[$0]) }
        try SessionAppState.update(in: parent) { $0.bookmarks = Set(bookmarks) }
        let source = ChatAnchor(index: 0, message: history[0])
        let pending = CrossCheck(source: source, claim: "Ready.", reviewer: "codex", method: .files)
        var checked = CrossCheck(source: source, claim: "Ready.", reviewer: "codex", method: .files)
        checked.review.status = .answered
        checked.review.reply = ChatAnchor(index: 1, message: history[1])
        var reconsidered = checked
        reconsidered.revision = CrossCheck.Turn()
        reconsidered.revision?.status = .answered
        reconsidered.revision?.reply = ChatAnchor(index: 2, message: history[2])
        try CrossCheck.save([pending, reconsidered], to: parent)
        for index in history.indices {
            let child = try point(at: index).create(title: "Branch \(index)", in: paths, now: now)
            XCTAssertEqual(SessionAppState.load(from: child).bookmarks, Set(bookmarks[...index]))
            if index == 0 {
                XCTAssertFalse(fm.fileExists(atPath: child.appendingPathComponent(CrossCheck.fileName).path))
            } else {
                XCTAssertEqual(try CrossCheck.load(from: child), [index == 1 ? checked : reconsidered])
            }
        }
        XCTAssertEqual(try CrossCheck.load(from: parent), [pending, reconsidered])
    }

    func testLeanClaudeIsInheritedButCanBeChangedIndependently() throws {
        try SessionAppState.update(in: parent) { $0.leanClaude = true }
        let branch = try point(at: 0).create(title: "Explore", in: paths, now: now)
        XCTAssertTrue(SessionAppState.load(from: branch).leanClaude)
        try SessionAppState.update(in: branch) { $0.leanClaude = false }
        XCTAssertTrue(SessionAppState.load(from: parent).leanClaude)
    }

    func testFreshSessionsWithTheSameEffectiveProjectRolesAndMemberSettings() throws {
        var config = try ChatConfig.load(from: parent)
        config.writer = "codex"
        config.resumed = ["earlier"]
        try JSONEncoder().encode(config).write(to: parent.appendingPathComponent("config.json"))
        let project = paths.root.appendingPathComponent("moved project")
        try fm.createDirectory(at: project, withIntermediateDirectories: false)
        try SessionAppState.update(in: parent) {
            $0.draft = "private draft"
            $0.live = true
            $0.sessionIds = ["claude": "old-id"]
            $0.lastSeenId = 99
            $0.muted = ["codex"]
            $0.budget = 7
            $0.cwdOverride = project.path
        }
        for file in ["router.lock", "events.jsonl", "deliveries.jsonl", "transcript.md"] {
            try Data("stale".utf8).write(to: parent.appendingPathComponent(file))
        }
        let current = paths.chats.appendingPathComponent("current")
        try fm.createSymbolicLink(at: current, withDestinationURL: parent)
        let originalState = try Data(contentsOf: parent.appendingPathComponent("app.json"))
        let originalConfig = try Data(contentsOf: parent.appendingPathComponent("config.json"))
        let branch = try point(at: 3).create(title: "Explore", in: paths, now: now)
        let child = try ChatConfig.load(from: branch)
        XCTAssertEqual(child.role(for: "codex"), .writer)
        XCTAssertEqual(child.role(for: "claude"), .reviewer)
        XCTAssertEqual(child.cwd, project.path)
        XCTAssertEqual(child.budget, 7)
        XCTAssertEqual(child.order, config.order)
        XCTAssertEqual(child.effort, config.effort)
        XCTAssertNil(child.resumed)
        for (name, var original) in config.members {
            original.agent = nil
            XCTAssertEqual(child.members[name], original)
        }
        let history = try Bus(directory: branch).readAll()
        XCTAssertEqual(SessionAppState.load(from: branch), SessionAppState(lastSeenId: history.last?.id))
        XCTAssertEqual(Set(try fm.contentsOfDirectory(atPath: branch.path)),
                       ["config.json", "app.json", "branch.json", "branch-history.md", "transcript.md",
                        "chat.jsonl", "inbox", "status"])
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: current.path), parent.path)
        XCTAssertEqual(try Data(contentsOf: parent.appendingPathComponent("app.json")), originalState)
        XCTAssertEqual(try Data(contentsOf: parent.appendingPathComponent("config.json")), originalConfig)
        XCTAssertEqual(try String(contentsOf: parent.appendingPathComponent("transcript.md"), encoding: .utf8), "stale")
        let sidebar = SessionStore(paths: paths).scanSidebar()
        XCTAssertEqual(sidebar.sessions.first?.id, branch.lastPathComponent)
        XCTAssertEqual(sidebar.sessions.first?.lastActivity, now)
        XCTAssertEqual(sidebar.unread[branch.lastPathComponent], 0)
    }

    private let roster = """
    [members.claude]
    backend = "claude"
    [members.deepseek]
    backend = "dsh"
    [members.gemini]
    backend = "pi"
    [members.reader]
    backend = "claude"
    chat_args = ["--permission-mode", "acceptEdits"]
    [members.http]
    backend = "openai"
    [members.everyone]
    backend = "claude"
    [members.CODEX]
    backend = "codex"
    [app.members.gemini]
    backend = "agy"
    label = "Gemini Neon"
    provider = "google-ai-pro"
    model = "gemini-4-neon-xhigh"
    """

    func testAdditionsFollowRosterOrderAndInheritRolesWithoutReplacingOlderMembers() throws {
        try roster.write(to: paths.configFile, atomically: true, encoding: .utf8)
        var saved = try ChatConfig.load(from: parent)
        saved.writer = "codex"
        try JSONEncoder().encode(saved).write(to: parent.appendingPathComponent("config.json"))
        let point = try point(at: 2)
        let cfg = try CouncilConfig.load(from: paths.configFile)
        XCTAssertEqual(point.availableAdditions(in: cfg).map(\.name), ["gemini", "reader"])
        let child = try point.create(title: "More eyes", in: paths, adding: ["reader", "gemini"], now: now)
        let result = try ChatConfig.load(from: child)
        XCTAssertEqual(result.order, saved.order + ["gemini", "reader"])
        XCTAssertEqual(result.members["gemini"]?.backend, "agy")
        XCTAssertEqual(result.members["gemini"]?.provider, "google-ai-pro")
        XCTAssertEqual(result.members["gemini"]?.model, "gemini-4-neon-xhigh")
        XCTAssertEqual(result.members["reader"]?.chatArgs, ["--permission-mode", "acceptEdits", "--effort", "medium"])
        XCTAssertEqual(result.members["deepseek"]?.backend, "pi")
        XCTAssertEqual(result.role(for: "gemini"), .reviewer)
        XCTAssertEqual(result.role(for: "reader"), .reviewer)
        XCTAssertEqual(result.role(for: "codex"), .writer)
        XCTAssertEqual(try ChatConfig.load(from: parent), saved)
        XCTAssertTrue(try self.point(at: 0, in: child).availableAdditions(in: cfg).isEmpty)
        let posted = try Bus(directory: child).append(sender: "user", text: "@gemini, weigh in.", members: result.order)
        XCTAssertEqual(posted.to, ["gemini"])
    }

    func testStaleOrInvalidAdditionsCannotPublishAPartialBranch() throws {
        let choice = try point(at: 1)
        try roster.write(to: paths.configFile, atomically: true, encoding: .utf8)
        for bad in ["claude", "CODEX", "http", "everyone", "unknown"] {
            XCTAssertThrowsError(try choice.create(title: bad, in: paths, adding: ["gemini", bad])) {
                XCTAssertEqual($0 as? BranchPoint.BranchError, .rosterChanged)
            }
        }
        try fm.removeItem(at: paths.configFile)
        XCTAssertThrowsError(try choice.create(title: "Missing", in: paths, adding: ["gemini"]))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: paths.chats.path), [parent.lastPathComponent])
        let child = try choice.create(title: "Original group", in: paths)
        XCTAssertEqual(try ChatConfig.load(from: child).order, choice.source.memberOrder)
    }

    func testBranchFromLastMessageThroughLinkedWorkspaceAddsMember() throws {
        try roster.write(to: paths.configFile, atomically: true, encoding: .utf8)
        let home = try Fixtures.tempDir("branch-link")
        defer { try? fm.removeItem(at: home) }
        let link = home.appendingPathComponent("workspace")
        try fm.createSymbolicLink(at: link, withDestinationURL: paths.root)
        let linked = CouncilPaths(root: link)

        // The sidebar can return a physical directory even when the configured root is a link.
        let history = try bus.readAll()
        let choice = try point(at: history.count - 1)
        let child = try choice.create(title: "More eyes", in: linked, adding: ["gemini"], now: now)
        XCTAssertEqual(try Bus(directory: child).readAll(), history)
        XCTAssertEqual(try ChatConfig.load(from: child).order, choice.source.memberOrder + ["gemini"])
        let sessions = SessionStore(paths: linked).scanSidebar().sessions
        let origin = try XCTUnwrap(BranchOrigin.load(from: child))
        XCTAssertEqual(origin.parent(in: sessions)?.id, choice.source.id)
        XCTAssertTrue(sessions.contains { $0.id == child.lastPathComponent })
    }

    func testBranchRejectsSourceRedirectedOutsideChats() throws {
        let choice = try point(at: 0)
        let moved = paths.root.appendingPathComponent(parent.lastPathComponent)
        try fm.moveItem(at: parent, to: moved)
        try fm.createSymbolicLink(at: parent, withDestinationURL: moved)
        XCTAssertThrowsError(try choice.create(title: "Wrong folder", in: paths, now: now)) {
            XCTAssertEqual($0 as? BranchPoint.BranchError, .sourceChanged)
        }
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: paths.chats.path), [parent.lastPathComponent])
    }

    func testOpeningContextAlwaysStopsAtTheSelectedMessage() throws {
        try Data().write(to: bus.logURL)
        try bus.appendRaw(Message(id: 1, ts: "", sender: "user", text: "Remember the orchid."))
        try bus.appendRaw(Message(id: 2, ts: "", sender: "claude", text: "The pot is blue."))
        try bus.appendRaw(Message(id: 3, ts: "", sender: "codex", text: "Later in the parent"))
        let child = try point(at: 1).create(title: "Blue", in: paths)
        let origin = try XCTUnwrap(BranchOrigin.load(from: child))
        let original = try XCTUnwrap(origin.openingContext(in: child))
        XCTAssertTrue(original.contains("Remember the orchid."))
        XCTAssertTrue(original.contains("The pot is blue."))
        XCTAssertFalse(original.contains("Later in the parent"))
        try "Another reply".write(to: child.appendingPathComponent("transcript.md"), atomically: true, encoding: .utf8)
        try fm.removeItem(at: parent)
        XCTAssertEqual(origin.openingContext(in: child), original)
        try fm.removeItem(at: child.appendingPathComponent(BranchOrigin.historyFileName))
        XCTAssertNil(origin.openingContext(in: child))
    }

    func testLongAndControlBearingMessagesStayInTheSnapshot() throws {
        for (index, text) in [String(repeating: "🪴", count: 8_000), "\u{1B}[201~"].enumerated() {
            try Data().write(to: bus.logURL)
            try bus.appendRaw(Message(id: 1, ts: "", sender: "user", text: text))
            let child = try point(at: 0).create(title: "Stored \(index)", in: paths)
            let origin = try XCTUnwrap(BranchOrigin.load(from: child))
            let guidance = try XCTUnwrap(origin.openingContext(in: child))
            let file = child.appendingPathComponent(BranchOrigin.historyFileName)
            XCTAssertTrue(guidance.contains(file.path))
            XCTAssertFalse(guidance.contains(text))
            XCTAssertFalse(guidance.contains("transcript.md"))
            XCTAssertTrue(try String(contentsOf: file, encoding: .utf8).contains(text))
        }
    }

    func testHistoryInformsBriefingWithoutRoutingOldMessages() throws {
        let branch = try point(at: 3).create(title: "Explore", in: paths, now: now)
        let origin = try XCTUnwrap(BranchOrigin.load(from: branch))
        XCTAssertEqual(origin.messageCount, 4)
        let history = try Bus(directory: branch).readAll()
        var router = ChatRouter(members: ["codex"], budget: 3, history: history, coalesce: 0)
        XCTAssertEqual(router.tick(now: now, ready: ["codex"]), [])
        for direct in [false, true] {
            let prompt = Briefing.briefing(name: "codex", members: ["claude", "codex"], cwd: "/project",
                                           resumeDirectory: branch, backend: direct ? .dsh : .claude, writer: "claude", branch: origin)
            XCTAssertTrue(prompt.contains(branch.appendingPathComponent("transcript.md").path))
            XCTAssertTrue(prompt.contains("first 4 entries"))
            XCTAssertTrue(prompt.contains("read-only reviewer"))
            XCTAssertFalse(prompt.contains(parent.path))
        }
        router.append([Message(id: 1, ts: "", sender: "user", text: "only the new turn")], now: now)
        XCTAssertEqual(router.tick(now: now, ready: ["codex"]), [
            .deliver(member: "codex", text: Briefing.delivery(name: "codex",
                messages: [Message(id: 1, ts: "", sender: "user", text: "only the new turn")]))
        ])
    }

    func testTheEntirePrefixMustStillMatchIncludingTheFirstMessage() throws {
        let choice = try point(at: 3)
        let history = try bus.readAll()
        var changed = history
        changed[0].text += " edited"
        try Data().write(to: bus.logURL)
        try changed.forEach(bus.appendRaw)
        XCTAssertThrowsError(try choice.create(title: "Reject edit", in: paths)) {
            XCTAssertEqual($0 as? BranchPoint.BranchError, .sourceChanged)
        }
        try Data().write(to: bus.logURL)
        try history.prefix(3).forEach(bus.appendRaw)
        XCTAssertThrowsError(try choice.create(title: "Reject truncation", in: paths)) {
            XCTAssertEqual($0 as? BranchPoint.BranchError, .sourceChanged)
        }
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: paths.chats.path), [parent.lastPathComponent])
    }

    func testExistingDestinationIsNeverReplacedAndFailedStagingIsRemoved() throws {
        let source = try XCTUnwrap(SessionStore.chatSummary(directory: parent))
        let history = try bus.readAll()
        XCTAssertNil(BranchPoint(source: source, messages: history, index: -1))
        XCTAssertNil(BranchPoint(source: source, messages: history, index: history.count))
        let choice = try point(at: 0)
        XCTAssertThrowsError(try choice.create(title: " \n", in: paths)) {
            XCTAssertEqual($0 as? BranchPoint.BranchError, .emptyTitle)
        }
        let existing = paths.chats.appendingPathComponent("2026-12-01_101112_explore", isDirectory: true)
        try fm.createDirectory(at: existing, withIntermediateDirectories: false)
        XCTAssertThrowsError(try choice.create(title: "Explore", in: paths, now: now)) {
            XCTAssertEqual($0 as? ChatSessionFactory.CreateError, .directoryExists(existing))
        }
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: existing.path), [])
        XCTAssertEqual(Set(try fm.contentsOfDirectory(atPath: paths.chats.path)),
                       [parent.lastPathComponent, existing.lastPathComponent])
    }

    func testNestedBranchesFollowOnlyTheirImmediateParentAcrossRenameAndSurviveDeletion() throws {
        let store = SessionStore(paths: paths)
        let first = try point(at: 4).create(title: "First", in: paths, now: now)
        let second = try point(at: 0, in: first).create(title: "Second", in: paths, now: now)
        let origin = try XCTUnwrap(BranchOrigin.load(from: second))
        XCTAssertEqual(origin.parentTitle, "First")
        XCTAssertEqual(origin.parent(in: store.scan())?.id, first.lastPathComponent)
        let renamed = paths.chats.appendingPathComponent("2026-12-01_101112_renamed")
        try fm.moveItem(at: first, to: renamed)
        XCTAssertEqual(origin.parent(in: store.scan())?.id, renamed.lastPathComponent)
        try fm.removeItem(at: renamed)
        XCTAssertNil(origin.parent(in: store.scan()))
        XCTAssertEqual(try Bus(directory: second).readAll(), Array(try bus.readAll().prefix(1)))
    }
}
