import SwiftUI
import XCTest
import CouncilCore
@testable import Council

@MainActor
final class RedoVerdictTests: XCTestCase {
    func testConfirmingARedoSelectsOnlyTheNewModeratorAndKeepsTheSource() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = CouncilPaths(root: root)
        let config = try CouncilConfig.parse("""
        [defaults]
        members = ["claude", "codex"]
        moderator = "codex"
        [members.claude]
        backend = "claude"
        label = "Claude"
        [members.codex]
        backend = "codex"
        label = "Codex"
        """)
        let factory = RunFactory(paths: paths, config: config)
        let source = try factory.create(question: "Ready?", members: ["claude", "codex"], moderator: "codex")
        let run = try VerdictRun(directory: source)
        try run.record("claude", round: 1, answer: "Yes", done: .init(status: "ok"))
        try run.record("codex", round: 1, answer: "No", done: .init(status: "ok"))
        try run.writeVerdict("Keep this.")
        let sessions = SessionsModel(paths: paths)
        await sessions.refresh()
        let original = try XCTUnwrap(sessions.summary(for: source.lastPathComponent))
        sessions.selectedID = original.id

        // Mount the actual confirmation sheet without a live runtime. Return should request a single
        // start for the new run, even if the previous moderator isn't on the current roster.
        let sheet = RedoVerdictSheet(source: original, preferred: "retired", sessions: sessions, factory: factory)
        let window = NSWindow(contentRect: NSRect(x: -30_000, y: -30_000, width: 460, height: 340),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: sheet)
        window.orderFrontRegardless()
        window.makeKey()
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(sessions.sessions.count, 1)
        let enter = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\r",
            charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        window.sendEvent(enter)
        for _ in 0..<100 where sessions.selectedID == original.id {
            try await Task.sleep(for: .milliseconds(25))
        }
        let redo = try XCTUnwrap(sessions.summary(for: sessions.selectedID))
        XCTAssertNotEqual(redo.id, original.id)
        XCTAssertEqual(sessions.sessions.count, 2)
        XCTAssertTrue(sessions.takeAutoStart(for: redo.id))
        XCTAssertFalse(sessions.takeAutoStart(for: redo.id))
        XCTAssertEqual(run.verdict, "Keep this.\n")
        let vm = SessionViewModel(summary: redo, paths: paths, councilConfig: config)
        vm.open()
        defer { vm.close() }
        for _ in 0..<100 where vm.verdict == nil { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(vm.verdict?.config.verdictSource, original.id)
        XCTAssertEqual(vm.verdict?.state.phase, .awaitingModerator)
        XCTAssertEqual(vm.agents.map(\.name), ["codex"])
    }
}
