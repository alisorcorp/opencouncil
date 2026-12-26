import SwiftUI
import XCTest
import CouncilCore
@testable import Council
@testable import Textual

@MainActor
final class SearchNavigationTests: XCTestCase {
    private func makeChat(_ root: URL, title: String) throws -> URL {
        let dir = root.appendingPathComponent("chats/\(title)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let config = ChatConfig(created: "2026-01-01T00:00:00", cwd: root.path, title: title, members: [:], order: [])
        try JSONEncoder().encode(config).write(to: dir.appendingPathComponent("config.json"))
        return dir
    }

    private func settle(until ready: () -> Bool) async throws {
        for _ in 0..<150 where !ready() {
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private func visible(_ text: String, in host: NSView) -> Bool {
        func showsTarget(_ view: NSView) -> Bool {
            if let field = view as? NSTextInteractionView, field.model.hasText,
               field.convert(field.bounds, to: host).intersects(host.bounds) {
                let model = field.model
                return model.text(in: .init(start: model.startPosition, end: model.endPosition)).contains(text)
            }
            return view.subviews.contains { showsTarget($0) }
        }
        return showsTarget(host)
    }

    func testJumpWaitsForReplayAndRejectsReplacedMessagesEvenWithSameID() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let dir = try makeChat(root, title: "History")
        let bus = Bus(directory: dir)
        try bus.appendRaw(Message(id: 1, ts: "", sender: "user", text: "hello"))
        try bus.appendRaw(Message(id: 1, ts: "", sender: "user", text: "find this"))
        let sessions = SessionsModel(paths: CouncilPaths(root: root))
        await sessions.refresh()
        let hits = try await TranscriptSearch().search("find this", in: sessions.sessions)
        let hit = try XCTUnwrap(hits.first)
        sessions.select(hit, current: nil)
        XCTAssertEqual(sessions.selectedID, hit.session.id)
        XCTAssertFalse(sessions.takeAutoStart(for: hit.session.id))
        let vm = SessionViewModel(summary: hit.session)
        vm.open()
        defer { vm.close() }
        vm.reveal(try XCTUnwrap(sessions.takeSearchResult(for: hit.session.id)))
        XCTAssertNil(sessions.takeSearchResult(for: hit.session.id))
        try await settle { vm.pendingJump != nil }
        XCTAssertEqual(vm.pendingJump, 1)
        XCTAssertNil(vm.pendingSearch)
        vm.pendingJump = nil
        vm.detailMode = .terminal("codex")
        vm.chatTab = .changed
        vm.showsCheck = true
        sessions.select(hit, current: vm)
        XCTAssertEqual(vm.pendingJump, 1)
        XCTAssertEqual(vm.detailMode, .conversation)
        XCTAssertEqual(vm.chatTab, .conversation)
        XCTAssertFalse(vm.showsCheck)
        vm.close()

        let log = try String(contentsOf: bus.logURL, encoding: .utf8)
        try log.replacingOccurrences(of: "find this", with: "different").write(to: bus.logURL, atomically: true, encoding: .utf8)
        let changed = SessionViewModel(summary: hit.session)
        changed.open()
        defer { changed.close() }
        changed.reveal(hit)
        try await settle { changed.messages.count == 2 }
        XCTAssertEqual(changed.messages.last?.text, "different")
        XCTAssertNil(changed.pendingJump)
        XCTAssertNil(changed.pendingSearch)
    }

    /// Exercise the real field editor and require the matched message to land
    /// in the viewport, even though this chat first opens with an empty tail.
    func testKeyboardOpensMessagePastTitleMatchInAnotherChat() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let first = try makeChat(root, title: "Needle title")
        let bus = Bus(directory: try makeChat(root, title: "Elsewhere"))
        let target = "Needle in the haystack"
        let middle = 27 // Outside both the initial page and the measured tail.
        for i in 0..<60 {
            try bus.appendRaw(Message(id: Int64(i), ts: "2026-01-01T00:00:00", sender: "codex",
                                      text: i == middle ? target : "A separate message \(i)."))
        }
        // This match starts out collapsed with the connection messages.
        let greeting = ChatAnchor(index: middle, message: try bus.readAll()[middle])
        try SessionAppState.update(in: bus.directory) { $0.greetings = [greeting] }
        let host = NSHostingView(rootView:
            MainWindow(paths: CouncilPaths(root: root), initialSelection: first.lastPathComponent)
                .environment(\.appearsActive, true))
        let window = NSWindow(contentRect: NSRect(x: -30_000, y: -30_000, width: 1040, height: 640),
                              styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        window.makeKey()
        defer { window.close() }
        try await settle { window.firstResponder is ComposerNSTextView }
        XCTAssertTrue(window.firstResponder is ComposerNSTextView)
        NotificationCenter.default.post(name: .councilFindSession, object: nil)
        try await settle { (window.firstResponder as? NSTextView)?.isFieldEditor == true }
        let editor = try XCTUnwrap(window.firstResponder as? NSTextView)
        editor.insertText("needle", replacementRange: editor.selectedRange())
        try await Task.sleep(for: .milliseconds(330))

        func key(_ value: String, code: UInt16) throws {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: value,
                charactersIgnoringModifiers: value, isARepeat: false, keyCode: code))
            window.sendEvent(event)
        }
        try key("\u{F701}", code: 125)
        try await Task.sleep(for: .milliseconds(50))
        try key("\r", code: 36)

        try await settle { visible(target, in: host) }
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertTrue(visible(target, in: host))

        // Find a measured tail row in the same chat, submitting before the
        // debounced body search has had time to publish its first result.
        let last = "A separate message 59."
        XCTAssertFalse(visible(last, in: host))
        NotificationCenter.default.post(name: .councilFindSession, object: nil)
        try await settle { (window.firstResponder as? NSTextView)?.isFieldEditor == true }
        let field = try XCTUnwrap(window.firstResponder as? NSTextView)
        field.insertText(last, replacementRange: field.selectedRange())
        try await Task.sleep(for: .milliseconds(30))
        try key("\r", code: 36)
        try await settle { visible(last, in: host) }
        XCTAssertTrue(visible(last, in: host))
    }

    func testVerdictJumpLandsOnTheMatchingRoundAfterOpeningARun() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let config = RunConfig(created: "2026-01-01T00:00:00", questionPreview: "Options?",
                               members: ["codex": .init(name: "codex")], order: ["codex"],
                               moderator: .init(name: "codex"), rounds: 2, anonymous: false)
        try JSONEncoder().encode(config).write(to: dir.appendingPathComponent("config.json"))
        let run = VerdictRun(directory: dir, config: config)
        let answer = "This is the second round"
        let filler = String(repeating: "A paragraph to push another card off screen.\n\n", count: 32)
        try run.record("codex", round: 1, answer: filler, done: RunDone(status: "ok"))
        try run.record("codex", round: 2, answer: answer, done: RunDone(status: "ok"))
        try run.writeVerdict(filler)
        let summary = try XCTUnwrap(SessionStore.runSummary(directory: dir))
        let hits = try await TranscriptSearch().search(answer, in: [summary])
        let vm = SessionViewModel(summary: summary)
        vm.open()
        vm.reveal(try XCTUnwrap(hits.first))
        let host = NSHostingView(rootView: VerdictView(vm: vm))
        let window = NSWindow(contentRect: NSRect(x: -30_000, y: -30_000, width: 810, height: 540),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.close(); vm.close() }
        try await settle { visible(answer, in: host) }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(visible(answer, in: host))
        XCTAssertNil(vm.pendingSearch)
    }
}
