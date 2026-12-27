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
                       ["config.json", "app.json", "branch.json", "transcript.md", "chat.jsonl", "inbox", "status"])
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: current.path), parent.path)
        XCTAssertEqual(try Data(contentsOf: parent.appendingPathComponent("app.json")), originalState)
        XCTAssertEqual(try Data(contentsOf: parent.appendingPathComponent("config.json")), originalConfig)
        XCTAssertEqual(try String(contentsOf: parent.appendingPathComponent("transcript.md"), encoding: .utf8), "stale")
        let sidebar = SessionStore(paths: paths).scanSidebar()
        XCTAssertEqual(sidebar.sessions.first?.id, branch.lastPathComponent)
        XCTAssertEqual(sidebar.sessions.first?.lastActivity, now)
        XCTAssertEqual(sidebar.unread[branch.lastPathComponent], 0)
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
