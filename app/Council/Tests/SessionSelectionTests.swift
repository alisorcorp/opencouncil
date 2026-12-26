import AppKit
import SwiftUI
import XCTest
import CouncilCore
@testable import Council

/// Landing in a session that was just created. The bug this covers: the directory watcher fires on the new
/// folder, `refresh` skips a scan while one is already running, and a single refresh could therefore return
/// before the session was listed — leaving the row selected in the sidebar and "No session selected" beside it.
final class SessionSelectionTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("council-select-\(UUID().uuidString)")
        for sub in ["chats", "runs"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(sub),
                                                    withIntermediateDirectories: true)
        }
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    @discardableResult
    private func makeRun(_ name: String) throws -> URL {
        let dir = root.appendingPathComponent("runs/\(name)")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("r1"), withIntermediateDirectories: true)
        let config: [String: Any] = [
            "created": "2026-01-01T00:00:00", "question_preview": "Walk or drive?",
            "order": ["claude", "codex"], "rounds": 1, "anonymous": false,
            "members": ["claude": ["name": "claude", "backend": "claude", "label": "Claude"],
                        "codex": ["name": "codex", "backend": "codex", "label": "Codex"]],
            "moderator": ["name": "claude", "backend": "claude", "label": "Claude"],
        ]
        try JSONSerialization.data(withJSONObject: config, options: [.prettyPrinted, .sortedKeys])
            .write(to: dir.appendingPathComponent("config.json"))
        try "Walk or drive?\n".write(to: dir.appendingPathComponent("question.md"), atomically: true, encoding: .utf8)
        return dir
    }

    @MainActor
    func testTheNewSessionIsListedBeforeItIsSelected() async throws {
        let model = SessionsModel(paths: CouncilPaths(root: root))
        await model.refresh()
        let dir = try makeRun("2026-01-01_120000_walk-or-drive")

        // A scan kicked off just before, as the directory watcher does when the folder appears.
        let concurrent = Task { await model.refresh() }
        await model.select(newSessionAt: dir)
        await concurrent.value

        XCTAssertEqual(model.selectedID, "2026-01-01_120000_walk-or-drive")
        XCTAssertTrue(model.sessions.contains { $0.id == model.selectedID },
                      "the selected id has to resolve to a session, or the detail pane has nothing to show")
    }

    @MainActor
    func testAskingStraightAwayIsOfferedOnceAndOnlyToThatSession() async throws {
        let model = SessionsModel(paths: CouncilPaths(root: root))
        let dir = try makeRun("2026-01-01_120000_walk-or-drive")
        await model.select(newSessionAt: dir, startImmediately: true)

        XCTAssertFalse(model.takeAutoStart(for: "some-other-session"))
        XCTAssertTrue(model.takeAutoStart(for: dir.lastPathComponent))
        XCTAssertFalse(model.takeAutoStart(for: dir.lastPathComponent),
                       "re-selecting the session later must not start it again")
    }

    @MainActor
    func testASessionOpenedNormallyIsNotStarted() async throws {
        let model = SessionsModel(paths: CouncilPaths(root: root))
        let dir = try makeRun("2026-01-01_120000_walk-or-drive")
        await model.select(newSessionAt: dir)
        XCTAssertFalse(model.takeAutoStart(for: dir.lastPathComponent))
    }

    private func makeChat() throws -> URL {
        let dir = root.appendingPathComponent("chats/2026-01-01_120000_a-chat")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let config: [String: Any] = [
            "created": "2026-01-01T00:00:00", "title": "a chat", "cwd": root.path,
            "order": ["claude"], "budget": 20,
            "members": ["claude": ["name": "claude", "backend": "claude", "label": "Claude"]],
        ]
        try JSONSerialization.data(withJSONObject: config, options: [.prettyPrinted, .sortedKeys])
            .write(to: dir.appendingPathComponent("config.json"))
        FileManager.default.createFile(atPath: dir.appendingPathComponent("chat.jsonl").path, contents: Data())
        return dir
    }

    /// A shortcut attached to the magnifying glass can be handled by the hidden
    /// sidebar without ever revealing the search field.
    @MainActor
    func testFindFromCollapsedWindowRevealsAndFocusesTitleSearch() async throws {
        let chat = try makeChat()
        // XCTest's hidden window must receive the command without activating
        // the test process in front of the user's current app.
        let host = NSHostingView(rootView:
            MainWindow(paths: CouncilPaths(root: root), initialSelection: chat.lastPathComponent,
                       snapshotView: "collapsed")
                .environment(\.appearsActive, true))
        let window = NSWindow(contentRect: NSRect(x: -30_000, y: -30_000, width: 1040, height: 640),
                              styleMask: [.titled, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        window.makeKey()
        defer { window.close() }
        func settle(until ready: () -> Bool) async throws {
            for _ in 0..<100 where !ready() {
                try await Task.sleep(for: .milliseconds(30))
                host.layoutSubtreeIfNeeded()
            }
        }
        try await settle { window.firstResponder is ComposerNSTextView }
        XCTAssertTrue(window.firstResponder is ComposerNSTextView)
        NotificationCenter.default.post(name: .councilFindSession, object: nil)
        try await settle {
            guard let field = window.firstResponder as? NSTextView else { return false }
            return field.isFieldEditor && field.visibleRect.width > 30
        }
        let editor = try XCTUnwrap(window.firstResponder as? NSTextView)
        XCTAssertTrue(editor.isFieldEditor)
        XCTAssertTrue(editor.window === window)
        XCTAssertFalse(editor.isHiddenOrHasHiddenAncestor)
        XCTAssertGreaterThan(editor.visibleRect.width, 30)
        XCTAssertLessThan(editor.convert(editor.bounds, to: nil).midX, 360)
    }

    /// A chat created from the sheet starts its members too, not only a run. Until it did, the members
    /// introduced themselves after the first message instead of before it, which read as though they had
    /// ignored what was typed.
    @MainActor
    func testAChatCreatedFromTheSheetAsksToStartAsWell() async throws {
        let model = SessionsModel(paths: CouncilPaths(root: root))
        let dir = try makeChat()
        await model.select(newSessionAt: dir, startImmediately: true)
        XCTAssertTrue(model.takeAutoStart(for: dir.lastPathComponent), "a new chat does not start its members")
    }

    @MainActor
    func testReadingDuringRefreshWinsOverTheOldBadgeButNotTheNextReply() async throws {
        let model = SessionsModel(paths: CouncilPaths(root: root))
        let dir = try makeChat()
        let id = dir.lastPathComponent
        let bus = Bus(directory: dir)
        try bus.appendRaw(Message(id: 1, ts: "", sender: "claude", text: "Hello"))
        await model.refresh()
        XCTAssertEqual(model.unread[id], 1)

        // Queue the read on the same actor so it runs when refresh yields. Leave app.json at the
        // previous position to model a scan that has already read it.
        let read = Task { @MainActor in model.markRead(id) }
        await model.refresh()
        await read.value
        XCTAssertEqual(model.unread[id], 0)

        try SessionAppState.update(in: dir) { $0.lastSeenId = 1 }
        try bus.appendRaw(Message(id: 2, ts: "", sender: "claude", text: "New reply"))
        await model.refresh()
        XCTAssertEqual(model.unread[id], 1)
    }

    @MainActor
    func testASelectionMadeWhileOpeningANewChatIsRespected() async throws {
        let model = SessionsModel(paths: CouncilPaths(root: root))
        let other = try makeRun("2026-01-01_110000_other").lastPathComponent
        await model.refresh()
        let dir = try makeChat()
        let click = Task { @MainActor in model.selectedID = other }
        await model.select(newSessionAt: dir, startImmediately: true)
        await click.value
        XCTAssertEqual(model.selectedID, other)
        XCTAssertFalse(model.takeAutoStart(for: dir.lastPathComponent))
    }

    @MainActor
    func testRenameDuringRefreshReturnsWithTheNewRowSelected() async throws {
        let model = SessionsModel(paths: CouncilPaths(root: root))
        let dir = try makeChat()
        await model.select(newSessionAt: dir)
        let chat = try XCTUnwrap(model.summary(for: model.selectedID))

        let rename = Task { @MainActor in
            let error = await model.rename(chat, to: "renamed", live: nil)
            XCTAssertNil(error)
            XCTAssertEqual(model.summary(for: model.selectedID)?.title, "renamed")
        }
        await model.refresh()
        await rename.value
        XCTAssertEqual(model.selectedID, "2026-01-01_120000_renamed")
    }
}
