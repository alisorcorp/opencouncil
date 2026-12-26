import AppKit
import CouncilCore
import SwiftUI
import XCTest
@testable import Council
@testable import Textual

final class MessageSelectionTests: XCTestCase {
    @MainActor
    func testHighlightKeepsLinksAndEmphasisAndSkipsAmbiguousPassages() throws {
        let parser = MessageMarkdownParser(passage: "bold link")
        let text = try parser.attributedString(for: "**bold** [link](https://example.com) after")
        XCTAssertEqual(String(text.characters), "bold link after")
        let bold = try XCTUnwrap(text.range(of: "bold"))
        let link = try XCTUnwrap(text.range(of: "link"))
        let after = try XCTUnwrap(text.range(of: "after"))
        XCTAssertEqual(text[bold].foregroundColor, Palette.accent)
        XCTAssertTrue(text[bold].inlinePresentationIntent?.contains(.stronglyEmphasized) == true)
        XCTAssertEqual(text[link].link?.absoluteString, "https://example.com")
        XCTAssertNotNil(text[link].backgroundColor)
        XCTAssertNil(text[after].backgroundColor)
        let repeated = try parser.attributedString(for: "bold link, bold link")
        XCTAssertTrue(repeated.runs.allSatisfy { $0.backgroundColor == nil })
    }

    /// Exercise Textual's actual AppKit interaction view, not a synthetic string callback.
    @MainActor
    func testSelectingFromLinkQuotesSavesAndChecksOnlyTheRenderedWords() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let ts = "2026-12-20T12:00:00"
        let config = ChatConfig(created: ts, cwd: dir.path, title: "Selection", members: [:], order: [])
        try JSONEncoder().encode(config).write(to: dir.appendingPathComponent("config.json"))
        let message = Message(id: 12, ts: ts, sender: "writer",
                              text: "Before [source](council://reviewer) with **facts** after.")
        try Bus(directory: dir).appendRaw(message)
        let vm = SessionViewModel(summary: try XCTUnwrap(SessionStore.chatSummary(directory: dir)))
        vm.open()
        defer { vm.close() }
        for _ in 0..<150 where vm.messages.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(vm.messages, [message])

        var opened: [String] = []
        let host = NSHostingView(rootView:
            MessageBubble(message: message, date: nil, showHeader: true, label: "Writer",
                          color: .orange, members: [], onMention: { opened.append($0) }, vm: vm, index: 0))
        let window = NSWindow(contentRect: NSRect(x: -30_000, y: -30_000, width: 580, height: 250),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.close() }
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(250))
        host.layoutSubtreeIfNeeded()

        func interaction(_ view: NSView) -> NSTextInteractionView? {
            if let hit = view as? NSTextInteractionView { return hit }
            for subview in view.subviews { if let hit = interaction(subview) { return hit } }
            return nil
        }
        let view = try XCTUnwrap(interaction(host))
        let model = view.model
        let excerpt = "source with facts"
        let start = "Before ".utf16.count
        let end = start + excerpt.utf16.count
        func event(_ kind: NSEvent.EventType, _ offset: Int) throws -> NSEvent {
            let position = try XCTUnwrap(model.position(from: model.startPosition, offset: offset))
            let caret = model.caretRect(for: position)
            let location = view.convert(CGPoint(x: caret.midX + 0.5, y: caret.midY), to: nil)
            return try XCTUnwrap(NSEvent.mouseEvent(with: kind, location: location, modifierFlags: [],
                                                    timestamp: ProcessInfo.processInfo.systemUptime,
                                                    windowNumber: window.windowNumber, context: nil,
                                                    eventNumber: 1, clickCount: 1, pressure: 1))
        }
        view.mouseDown(with: try event(.leftMouseDown, start + 1))
        view.mouseUp(with: try event(.leftMouseUp, start + 1))
        XCTAssertEqual(opened, ["reviewer"])

        for command in ["Quote selection", "Save decision…", "Cross-check selection"] {
            view.mouseDown(with: try event(.leftMouseDown, start))
            view.mouseDragged(with: try event(.leftMouseDragged, end))
            view.mouseUp(with: try event(.leftMouseUp, end))
            let menu = try XCTUnwrap(view.menu(for: event(.rightMouseDown, start + 1)))
            XCTAssertTrue(menu.items.contains { $0.action == NSSelectorFromString("copy:") })
            let item = try XCTUnwrap(menu.item(withTitle: command))
            menu.performActionForItem(at: menu.index(of: item))
            XCTAssertNil(model.selectedRange)
        }
        XCTAssertEqual(opened.count, 1, "Dragging from a link must not open it.")
        XCTAssertEqual(vm.quotedPassage, "writer · \(excerpt)")
        XCTAssertEqual(vm.decisionDraft?.initial?.decision, excerpt)
        XCTAssertEqual(vm.checkDraft?.claim, excerpt)
        XCTAssertFalse(vm.isLive)
    }
}
