import XCTest
@testable import CouncilCore

final class SessionStoreTests: XCTestCase {
    func testSidebarReadsAChangedTranscriptOnceAndReusesItsCounts() throws {
        let root = try Fixtures.tempDir("sidebar")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = CouncilPaths(root: root)
        let store = SessionStore(paths: paths)
        let dir = paths.chats.appendingPathComponent("chat")
        try FileManager.default.createDirectory(at: paths.chats, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: Fixtures.chatDir, to: dir)
        var reads = 0
        func scan(_ previous: SessionStore.SidebarSnapshot? = nil) -> SessionStore.SidebarSnapshot {
            store.scanSidebar(previous: previous) { bus in
                reads += 1
                return try bus.readAll()
            }
        }

        let first = scan()
        XCTAssertEqual(reads, 1)
        XCTAssertEqual(first.sessions, store.scan())
        XCTAssertEqual(first.unread, ["chat": 7])

        var config = try ChatConfig.load(from: dir)
        config.title = "Updated title"
        try JSONEncoder().encode(config).write(to: dir.appendingPathComponent("config.json"))
        let renamed = scan(first)
        XCTAssertEqual(reads, 1)
        XCTAssertEqual(renamed.sessions.first?.title, "Updated title")
        XCTAssertEqual(renamed.unread, first.unread)

        let bus = Bus(directory: dir)
        let last = try XCTUnwrap(bus.readAll().last)
        try SessionAppState.update(in: dir) { $0.lastSeenId = last.id }
        let seen = scan(renamed)
        XCTAssertEqual(seen.unread, ["chat": 0])

        let priorReads = reads
        try bus.appendRaw(Message(id: last.id + 1, ts: last.ts, sender: "system", kind: "note", text: "note"))
        let message = Message(id: last.id + 2, ts: "2026-09-10T13:00:00", sender: "codex", text: "reply")
        try bus.appendRaw(message)
        let appended = scan(seen)
        XCTAssertEqual(reads, priorReads + 1)
        XCTAssertEqual(appended.unread, ["chat": 1])
        XCTAssertEqual(appended.sessions.first?.messageCount, 11)
        XCTAssertEqual(appended.sessions.first?.lastActivity, message.date)

        try FileManager.default.removeItem(at: dir)
        let deleted = scan(appended)
        XCTAssertTrue(deleted.sessions.isEmpty)
        XCTAssertTrue(deleted.unread.isEmpty)
    }

    func testSidebarRetriesFailedReadsAndNoticesSameSizeLogReplacement() throws {
        let root = try Fixtures.tempDir("sidebar-replace")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = CouncilPaths(root: root)
        let store = SessionStore(paths: paths)
        let dir = paths.chats.appendingPathComponent("chat")
        try FileManager.default.createDirectory(at: paths.chats, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: Fixtures.chatDir, to: dir)
        let url = Bus(directory: dir).logURL
        let date = Date(timeIntervalSince1970: 1_000)
        func replace(sender: String) throws {
            try "{\"id\":1,\"from\":\"\(sender)\"}\n".write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        }
        try replace(sender: "kimi")
        let failed = store.scanSidebar(previous: nil) { _ in throw CocoaError(.fileReadUnknown) }
        let recovered = store.scanSidebar(previous: failed)
        XCTAssertEqual(recovered.unread, ["chat": 1])
        try replace(sender: "user")
        let replaced = store.scanSidebar(previous: recovered)
        XCTAssertEqual(replaced.unread, ["chat": 0])
    }

    func testScansChatsAndRunsNewestFirst() throws {
        let store = SessionStore(paths: CouncilPaths(root: Fixtures.root))
        let sessions = store.scan()
        XCTAssertEqual(sessions.count, 2)
        XCTAssertEqual(sessions.map(\.kind), [.chat, .verdict], "the chat (Sep 10) is newer than the run (Sep 9)")

        let chat = sessions[0]
        XCTAssertEqual(chat.title, "router")
        XCTAssertEqual(chat.memberOrder, ["claude", "codex", "deepseek"])
        XCTAssertEqual(chat.memberLabels["codex"], "Codex GPT-6 Astra", "effort suffix stripped for display")
        XCTAssertEqual(chat.messageCount, 9)
        XCTAssertEqual(chat.cwd, "/Users/you/Code/demo")
        XCTAssertNil(chat.score)

        let run = sessions[1]
        XCTAssertTrue(run.title.hasPrefix("Is it worth adding type hints"))
        XCTAssertEqual(run.memberOrder, ["codex", "gemini"])
        XCTAssertEqual(run.score, 85)
        XCTAssertTrue(run.hasVerdict)
        XCTAssertEqual(run.memberLabels["gemini"], "Gemini 3.8 Flash")
    }

    func testSkipsDirectoriesWithoutConfigAndSymlinks() throws {
        let root = try Fixtures.tempDir("store")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = CouncilPaths(root: root)
        let fm = FileManager.default
        try fm.createDirectory(at: paths.chats.appendingPathComponent("2026-01-01_000000_junk"), withIntermediateDirectories: true)
        try fm.copyItem(at: Fixtures.chatDir, to: paths.chats.appendingPathComponent(Fixtures.chatDir.lastPathComponent))
        try fm.createSymbolicLink(at: paths.chats.appendingPathComponent("current"),
                                  withDestinationURL: paths.chats.appendingPathComponent(Fixtures.chatDir.lastPathComponent))
        let sessions = SessionStore(paths: paths).scan()
        XCTAssertEqual(sessions.map(\.id), [Fixtures.chatDir.lastPathComponent])
    }

    func testTitleFallsBackToDirectoryName() {
        XCTAssertEqual(SessionStore.titleFromDirectoryName("2026-09-10_113600_router"), "router")
        XCTAssertEqual(SessionStore.titleFromDirectoryName("2026-09-10_113600_two_words"), "two_words")
        XCTAssertEqual(SessionStore.titleFromDirectoryName("odd"), "odd")
    }

    func testConsensusScoreParsing() {
        XCTAssertEqual(ConsensusScore.parse("## Verdict\n\nScore: **85**/100"), 85)
        XCTAssertEqual(ConsensusScore.parse("Score: 40 / 100"), 40)
        XCTAssertEqual(ConsensusScore.parse("Score: 250/100"), 100)
        XCTAssertNil(ConsensusScore.parse("no score here"))
    }

    /// Runs only on the development machine, against the real council folder.
    func testRealCouncilFolderIfPresent() throws {
        guard let paths = CouncilPaths.discoverRoot(), paths.isValid else { throw XCTSkip("no council folder") }
        let sessions = SessionStore(paths: paths).scan()
        XCTAssertFalse(sessions.isEmpty)
        XCTAssertTrue(sessions.contains { $0.kind == .chat })
        XCTAssertTrue(sessions.contains { $0.kind == .verdict })
        for (a, b) in zip(sessions, sessions.dropFirst()) {
            XCTAssertGreaterThanOrEqual(a.lastActivity ?? .distantPast, b.lastActivity ?? .distantPast)
        }
    }
}
