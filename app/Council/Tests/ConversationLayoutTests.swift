import XCTest
import SwiftUI
import CouncilCore
@testable import Council
@testable import Textual

final class ConversationLayoutTests: XCTestCase {
    private func msg(_ id: Int64, _ ts: String, _ from: String, kind: String = Message.kindMessage) -> Message {
        Message(id: id, ts: ts, sender: from, kind: kind, text: "t\(id)")
    }

    func testDaySeparatorsNotesAndContinuations() {
        let rows = ConversationLayout.rows(for: [
            msg(1, "2026-09-10T11:36:12", "deepseek"),
            msg(2, "2026-09-10T11:36:14", "claude"),
            msg(3, "2026-09-10T11:36:20", "claude"),          // continuation: same sender, 6 s later
            msg(4, "2026-09-10T11:45:00", "claude"),          // > 5 min: header again
            msg(5, "2026-09-10T11:45:30", "system", kind: Message.kindNote),
            msg(6, "2026-09-10T11:45:40", "claude"),          // after a note: header again
            msg(7, "2026-09-11T09:00:00", "user"),            // next day
        ])
        XCTAssertEqual(rows.count, 9)
        guard case .day = rows[0].kind else { return XCTFail("first row should be a day separator") }
        XCTAssertEqual(rows[1].kind, .message(msg(1, "2026-09-10T11:36:12", "deepseek"), showHeader: true))
        XCTAssertEqual(rows[2].kind, .message(msg(2, "2026-09-10T11:36:14", "claude"), showHeader: true))
        XCTAssertEqual(rows[3].kind, .message(msg(3, "2026-09-10T11:36:20", "claude"), showHeader: false))
        XCTAssertEqual(rows[4].kind, .message(msg(4, "2026-09-10T11:45:00", "claude"), showHeader: true))
        XCTAssertEqual(rows[5].kind, .note(msg(5, "2026-09-10T11:45:30", "system", kind: Message.kindNote)))
        XCTAssertEqual(rows[6].kind, .message(msg(6, "2026-09-10T11:45:40", "claude"), showHeader: true))
        guard case .day = rows[7].kind else { return XCTFail("day separator before the next day") }
        XCTAssertEqual(rows[8].kind, .message(msg(7, "2026-09-11T09:00:00", "user"), showHeader: true))
    }

    func testRowIdsAreStable() {
        let a = ConversationLayout.rows(for: [msg(1, "2026-09-10T11:36:12", "a")])
        let b = ConversationLayout.rows(for: [msg(1, "2026-09-10T11:36:12", "a"), msg(2, "2026-09-10T11:36:13", "a")])
        XCTAssertEqual(a.map(\.id), Array(b.map(\.id).prefix(2)))
    }

    func testTimelineUsesLogPositionsAndKeepsQuestionContextAcrossBatches() {
        let first = "2026-09-10T23:59:00", next = "2026-09-11T00:01:00"
        let log = [
            msg(1, first, "claude"),
            msg(2, first, "user"),
            msg(3, first, "system", kind: Message.kindNote),
            msg(4, next, "codex", kind: Message.kindUnreadable),
            msg(5, next, "claude"),
            msg(5, next, "codex"),
            msg(6, next, "user"),
            msg(7, next, "user")
        ]
        var layout = ConversationLayout(Array(log.prefix(4)))
        XCTAssertNil(layout.replyIndex(for: 1))
        layout.append(Array(log.dropFirst(4)))
        XCTAssertEqual(layout.moments, ConversationLayout(log).moments)
        XCTAssertEqual(layout.moments.map(\.messageIndex), [0, 1, 4, 5, 6, 7])
        XCTAssertEqual(layout.moments.map(\.questionIndex), [nil, 1, 1, 1, 6, 7])
        XCTAssertEqual(layout.replyIndex(for: 0), 0)
        XCTAssertEqual(layout.replyIndex(for: 1), 4)
        XCTAssertEqual(layout.replyIndex(for: 3), 5)
        XCTAssertNil(layout.replyIndex(for: 4), "a second user question isn't a reply")
        XCTAssertNil(layout.replyIndex(for: 5))
        XCTAssertEqual(layout.messageRows, [1, 2, 3, 5, 6, 7, 8, 9])
        for (i, moment) in layout.moments.enumerated() {
            let row = layout.rows[layout.messageRows[moment.messageIndex]]
            XCTAssertEqual(row.messageIndex, moment.messageIndex)
            XCTAssertEqual(row.momentIndex, i)
        }
    }

    func testIncrementalLayoutPreservesContinuationsAcrossBatches() {
        let messages = [
            msg(1, "2026-09-10T23:58:00", "claude"),
            msg(1, "2026-09-10T23:58:01", "claude"),
            msg(2, "2026-09-11T00:00:01", "claude"),
            msg(3, "2026-09-11T00:00:02", "system", kind: Message.kindNote),
            msg(4, "2026-09-11T00:00:03", "claude"),
            msg(5, "", "claude"),
            msg(6, "2026-09-11T00:00:04", "claude")
        ]
        var layout = ConversationLayout()
        for message in messages { layout.append([message]) }
        XCTAssertEqual(layout.rows, ConversationLayout.rows(for: messages))
        XCTAssertEqual(layout.rows[2].kind, .message(messages[1], showHeader: false))
        XCTAssertEqual(layout.rows.last?.kind, .message(messages[6], showHeader: true))
    }

    /// The scrollbar can be at the bottom with no message there. Check the text that
    /// was laid out inside the viewport after the asynchronous history replay.
    @MainActor
    func testOpeningHistoryShowsLastReplyWithoutScrolling() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let ts = "2026-09-10T11:36:12"
        let config = ChatConfig(created: ts, cwd: dir.path, title: "History", members: [:], order: [])
        try JSONEncoder().encode(config).write(to: dir.appendingPathComponent("config.json"))
        let bus = Bus(directory: dir)
        let paragraph = "A longer reply with **emphasis** and several lines of text to wrap across the window. "
        let lastLine = "End of the saved conversation."
        for i in 0..<76 {
            if i < 5 || i.isMultiple(of: 4) {
                try bus.appendRaw(msg(Int64(i), ts, "system", kind: Message.kindNote))
            } else {
                let text = "Reply \(i). " + String(repeating: paragraph, count: 12 + i % 21)
                try bus.appendRaw(Message(id: Int64(i), ts: ts, sender: "codex",
                                          text: i == 75 ? text + "\n\n" + lastLine : text))
            }
        }
        let vm = SessionViewModel(summary: try XCTUnwrap(SessionStore.chatSummary(directory: dir)))
        let host = NSHostingView(rootView: ConversationTranscript(vm: vm))
        let window = NSWindow(contentRect: NSRect(x: -30_000, y: -30_000, width: 1350, height: 750),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        defer {
            window.close()
            vm.close()
        }
        // Let the initially empty view finish its first layout before the log arrives.
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(110))
        vm.open()
        for _ in 0..<150 where vm.messages.count < 76 {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(vm.messages.count, 76)

        func shows(_ text: String, in view: NSView) -> Bool {
            if let field = view as? NSTextInteractionView, field.model.hasText,
               field.convert(field.bounds, to: host).intersects(host.bounds) {
                let model = field.model
                return model.text(in: .init(start: model.startPosition, end: model.endPosition)).contains(text)
            }
            return view.subviews.contains { shows(text, in: $0) }
        }

        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(shows(lastLine, in: host))
        // Both the lazy history and the measured end of the conversation are jump targets.
        vm.jump(to: 5)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(shows("Reply 5.", in: host))
        vm.jump(to: 75)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(shows(lastLine, in: host))
    }

    @MainActor
    func testIncomingPostPreservesHistoryPositionAndSendingResumesFollowing() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let ts = "2026-09-10T11:36:12"
        let config = ChatConfig(created: ts, cwd: dir.path, title: "Scroll test",
                                members: ["codex": .init(backend: "codex")], order: ["codex"])
        try JSONEncoder().encode(config).write(to: dir.appendingPathComponent("config.json"))
        let bus = Bus(directory: dir)
        for i in 0..<60 { try bus.appendRaw(msg(Int64(i), ts, "system", kind: Message.kindNote)) }
        let vm = SessionViewModel(summary: try XCTUnwrap(SessionStore.chatSummary(directory: dir)))
        vm.open()
        defer { vm.close() }
        // Same id as the last record, arriving while the history is being opened.
        try bus.appendRaw(msg(59, ts, "codex"))

        // Exercise a transcript that already has content when it first appears.
        for _ in 0..<150 where vm.messages.count < 61 {
            try await Task.sleep(for: .milliseconds(20))
        }
        let host = NSHostingView(rootView: ConversationTranscript(vm: vm))
        let window = NSWindow(contentRect: NSRect(x: -30_000, y: -30_000, width: 600, height: 300),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.close() }
        func settle(_ expected: Int) async throws {
            for _ in 0..<150 where vm.messages.count < expected {
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertEqual(vm.messages.count, expected)
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(250))
            host.layoutSubtreeIfNeeded()
        }
        func findScroll(_ view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView { return scroll }
            for child in view.subviews { if let scroll = findScroll(child) { return scroll } }
            return nil
        }
        try await settle(61)
        let scroll = try XCTUnwrap(findScroll(host))
        let document = try XCTUnwrap(scroll.documentView)
        XCTAssertEqual(scroll.documentVisibleRect.maxY, document.bounds.height, accuracy: 2)
        XCTAssertGreaterThan(scroll.documentVisibleRect.minY, 400)
        scroll.contentView.scroll(to: CGPoint(x: 0, y: scroll.documentVisibleRect.minY - 400))
        scroll.reflectScrolledClipView(scroll.contentView)
        try await settle(61)
        XCTAssertGreaterThan(document.bounds.height - scroll.documentVisibleRect.maxY, 100)
        let reading = scroll.documentVisibleRect.minY
        try bus.appendRaw(msg(62, ts, "codex"))
        try await settle(62)
        XCTAssertEqual(scroll.documentVisibleRect.minY, reading, accuracy: 2)

        XCTAssertTrue(vm.send("my reply"))
        try await settle(63)
        XCTAssertEqual(scroll.documentVisibleRect.maxY, document.bounds.height, accuracy: 2)
        try bus.appendRaw(msg(64, ts, "codex"))
        try await settle(64)
        XCTAssertEqual(scroll.documentVisibleRect.maxY, document.bounds.height, accuracy: 2)
        let long = String(repeating: "Line wrapping changes while the inspector opens. ", count: 25)
        try bus.appendRaw(Message(id: 65, ts: ts, sender: "codex", text: long))
        try await settle(65)
        for width in [895.0, 436.0, 730.0] {
            window.setContentSize(NSSize(width: width, height: width > 500 ? 360 : 270))
            try await settle(65)
            XCTAssertEqual(scroll.documentVisibleRect.maxY, document.bounds.height, accuracy: 2, "width \(width)")
        }
        // The jump triggered by sending must release the edge for a second scroll as well.
        scroll.contentView.scroll(to: CGPoint(x: 0, y: scroll.documentVisibleRect.minY - 400))
        scroll.reflectScrolledClipView(scroll.contentView)
        try await settle(65)
        XCTAssertGreaterThan(document.bounds.height - scroll.documentVisibleRect.maxY, 100)
    }

    /// Two members posting in the same nanosecond share a message id. Rows keyed by id made `ForEach` draw one
    /// of the two and silently drop the other — from the conversation the user reads, not just from a test.
    func testSimultaneousPostsBothGetARow() {
        let rows = ConversationLayout.rows(for: [
            msg(1789101085693330000, "2026-09-11T00:31:25", "claude"),
            msg(1789101085693330000, "2026-09-11T00:31:25", "codex"),
        ])
        XCTAssertEqual(rows.filter { if case .message = $0.kind { return true } else { return false } }.count, 2)
        XCTAssertEqual(Set(rows.map(\.id)).count, rows.count, "every row needs its own identity")
    }

    func testInitials() {
        XCTAssertEqual(Palette.initials("Claude Fable 5.1"), "CF")
        XCTAssertEqual(Palette.initials("Codex GPT-6 Astra"), "CG")
        XCTAssertEqual(Palette.initials("codex"), "CO")
        XCTAssertEqual(Palette.initials("DeepSeek V4.1 Flash"), "DV")
    }
}
