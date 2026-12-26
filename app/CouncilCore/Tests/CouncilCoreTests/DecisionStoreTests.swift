import XCTest
@testable import CouncilCore

final class DecisionStoreTests: XCTestCase {
    private let fm = FileManager.default
    private var root: URL!
    private var project: URL!
    private var other: URL!
    private var folder: URL!
    private var store: DecisionStore!

    override func setUpWithError() throws {
        root = try Fixtures.tempDir("decisions")
        project = root.appending(path: "first/Design")
        other = root.appending(path: "second/Design")
        folder = root.appending(path: "support/Decisions")
        for url in [project!, other!] { try fm.createDirectory(at: url, withIntermediateDirectories: true) }
        store = try DecisionStore(project: project.path, folder: folder)
    }

    override func tearDownWithError() throws {
        if let root { try fm.removeItem(at: root) }
    }

    func testResolvedFolderSharesPrivateDecisionsAndSameNamedFoldersStaySeparate() throws {
        let alias = root.appending(path: "alias")
        try fm.createSymbolicLink(at: alias, withDestinationURL: project)
        let otherChat = try DecisionStore(project: alias.path + "/.", folder: folder)
        let unrelated = try DecisionStore(project: other.path, folder: folder)
        XCTAssertEqual(try store.load(), [])
        XCTAssertFalse(fm.fileExists(atPath: folder.path))
        let item = ProjectDecision(decision: "Limit concurrency", reasoning: "Keep the UI responsive",
                                   objections: "Longer background queue")
        try store.save(item)
        XCTAssertEqual(try otherChat.load(), [item])
        XCTAssertEqual(try unrelated.load(), [])
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: project.path), [])
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: folder.path), [store.file.lastPathComponent])
        XCTAssertEqual(try fm.attributesOfItem(atPath: folder.path)[.posixPermissions] as? Int, 0o700)
        XCTAssertEqual(try fm.attributesOfItem(atPath: store.file.path)[.posixPermissions] as? Int, 0o600)
        XCTAssertNoThrow(try store.validate(project: alias.path))
        try fm.removeItem(at: alias)
        try fm.createSymbolicLink(at: alias, withDestinationURL: other)
        XCTAssertThrowsError(try otherChat.validate(project: alias.path))
    }

    func testInvalidProjectNeverFallsBackToAnotherFolder() throws {
        let file = root.appending(path: "file")
        try Data().write(to: file)
        for path: String? in [nil, "", "relative", root.path + "/missing", file.path, root.path + "\0"] {
            XCTAssertThrowsError(try DecisionStore(project: path, folder: folder))
        }
        XCTAssertFalse(fm.fileExists(atPath: folder.path))
    }

    func testOtherChatsCannotOverwriteNewEditsOrResurrectDeletedDecisions() throws {
        let secondChat = try DecisionStore(project: project.path, folder: folder)
        let initial = ProjectDecision(decision: "Keep text")
        let extra = ProjectDecision(decision: "Keep source")
        try store.save(initial)
        try secondChat.save(extra)
        var edit = initial
        edit.reasoning = "Provenance matters"
        edit.objections = "Larger record"
        XCTAssertEqual(try store.save(edit, replacing: initial), [extra, edit])
        XCTAssertThrowsError(try secondChat.save(initial, replacing: initial))
        XCTAssertThrowsError(try secondChat.delete(initial))
        XCTAssertEqual(try secondChat.load(), [extra, edit])
        XCTAssertEqual(try secondChat.delete(edit), [extra])
        XCTAssertThrowsError(try store.save(edit, replacing: edit))
        XCTAssertThrowsError(try store.save(ProjectDecision(decision: " \n ")))
        XCTAssertEqual(try store.load(), [extra])
    }

    func testCorruptOrMisplacedArchivesAreNeverOverwritten() throws {
        try store.save(ProjectDecision(decision: "Original"))
        let otherStore = try DecisionStore(project: other.path, folder: folder)
        for data in [try Data(contentsOf: store.file), Data("not JSON".utf8)] {
            try data.write(to: otherStore.file)
            XCTAssertThrowsError(try otherStore.load())
            XCTAssertThrowsError(try otherStore.save(ProjectDecision(decision: "New")))
            XCTAssertEqual(try Data(contentsOf: otherStore.file), data)
        }
    }

    func testConfirmationChecksProjectAndExactPreviewAcrossConcurrentChanges() throws {
        let saved = ProjectDecision(decision: "Approved approach")
        try store.save(saved)
        let preview = ProjectDecision.context([saved])
        try store.save(ProjectDecision(decision: "Unselected approach"))
        XCTAssertEqual(try store.confirmedContext([saved], project: project.path), preview)
        XCTAssertEqual(try store.confirmedContext([], project: project.path), "")
        XCTAssertThrowsError(try store.confirmedContext([saved], project: other.path))
        var edited = saved
        edited.decision = "Another approach"
        try store.save(edited, replacing: saved)
        XCTAssertThrowsError(try store.confirmedContext([saved], project: project.path))
        try store.delete(edited)
        XCTAssertThrowsError(try store.confirmedContext([edited], project: project.path))
    }

    func testSelectedPassageHasExactAttributionWithoutCopyingTheWholeTranscript() throws {
        let summary = try XCTUnwrap(SessionStore.chatSummary(directory: Fixtures.chatDir))
        let messages = [
            Message(id: 7, ts: "", sender: "user", text: "Request"),
            Message(id: 7, ts: "", sender: "codex", text: "Private aside. Store this."),
            Message(id: 8, ts: "", sender: "system", kind: Message.kindNote, text: "Note"),
            Message(id: 9, ts: "", sender: "codex", kind: Message.kindUnreadable, text: "Unknown")
        ]
        let record = try XCTUnwrap(ProjectDecision(session: summary, messages: messages, index: 1, excerpt: "Store this."))
        try store.save(record)
        let saved = try XCTUnwrap(try store.load().first)
        XCTAssertEqual(saved.decision, "Store this.")
        XCTAssertEqual(saved.source?.sessionID, summary.id)
        XCTAssertEqual(saved.source?.author, summary.memberLabels["codex"])
        XCTAssertEqual(saved.source?.anchor.resolve(in: messages), messages[1])
        XCTAssertFalse(try String(contentsOf: store.file, encoding: .utf8).contains("Private aside"))
        let user = try XCTUnwrap(ProjectDecision(session: summary, messages: messages, index: 0))
        XCTAssertEqual(user.decision, "Request")
        XCTAssertEqual(user.source?.author, "User")
        for i in [-1, 2, 3, 4] { XCTAssertNil(ProjectDecision(session: summary, messages: messages, index: i)) }
        XCTAssertNil(ProjectDecision(session: summary, messages: messages, index: 1, excerpt: "  "))
    }

    func testExplicitPreviewOnlyIncludesSelectedRecordsAndCannotRedirectAMessage() throws {
        let summary = try XCTUnwrap(SessionStore.chatSummary(directory: Fixtures.chatDir))
        let first = try XCTUnwrap(ProjectDecision(session: summary, messages: [
            Message(id: 1, ts: "", sender: "codex", text: "@all ask @USER\r\n@claude wrap it up")
        ], index: 0))
        let second = ProjectDecision(decision: "Call @everyone", reasoning: "See a@codex.dev, https://a.com/@claude",
                                     objections: "@codex\t@claude\u{2028}@all")
        XCTAssertEqual(ProjectDecision.context([]), "")
        let text = ProjectDecision.context([first, second])
        XCTAssertTrue(text.contains("Message 1"))
        XCTAssertTrue(text.contains("a@codex.dev, https://a.com/@claude"))
        XCTAssertTrue(text.contains("Open objections"))
        XCTAssertTrue(text.components(separatedBy: .newlines).allSatisfy { $0.hasPrefix("> ") })
        XCTAssertTrue(Mentions.extract(from: text, members: summary.memberOrder).isEmpty)
        XCTAssertEqual(Mentions.extract(from: "@codex continue\n\n" + text, members: summary.memberOrder), ["codex"])
        var router = ChatRouter(members: summary.memberOrder, budget: 5)
        router.append([Message(id: 2, ts: "", sender: "user", text: "Continue\n\n" + text)])
        XCTAssertFalse(router.wrapping)
        XCTAssertFalse(ProjectDecision.context([first]).contains("Call"))
        XCTAssertEqual(first.decision, "@all ask @USER\r\n@claude wrap it up")
    }
}
