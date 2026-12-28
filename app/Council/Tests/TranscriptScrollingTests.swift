import SwiftUI
import XCTest
import CouncilCore
@testable import Council
@testable import Textual

@MainActor
final class TranscriptScrollingTests: XCTestCase {
    /// A long question followed by connection notices, a quiet turn and answers of
    /// different lengths used to leave a gap on the return trip through the replies.
    func testMouseWheelReturnsThroughEveryReplyWithoutGapsOrBackwardJumps() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let ts = "2026-09-10T11:36:12"
        let config = ChatConfig(created: ts, cwd: dir.path, title: "Wheel",
                                members: ["left": .init(backend: "codex"), "right": .init(backend: "agy")],
                                order: ["left", "right"])
        try JSONEncoder().encode(config).write(to: dir.appendingPathComponent("config.json"))
        let bus = Bus(directory: dir)
        let phrase = "Choose a weekend to visit the observatory and plan for rain. "
        var greetings = Set<ChatAnchor>()
        let question = 102
        let answers = [104, 108, 109, 111, 112, 113, 114]
        for i in 0...114 {
            let sender = i == question ? "user" : i.isMultiple(of: 2) ? "left" : "right"
            var post = Message(id: Int64(i), ts: ts, sender: sender, text: "Entry \(i). ")
            if [103, 105, 106, 107].contains(i) {
                post.text += "Connected."
                greetings.insert(ChatAnchor(index: i, message: post))
            } else if i == 110 {
                post.sender = "system"
                post.kind = Message.kindNote
                post.text = "left had nothing to add"
            } else {
                post.text += String(repeating: phrase, count: i == question || i == 111 ? 34 : 3 + i * 13 % 17)
            }
            try bus.appendRaw(post)
        }
        try SessionAppState.update(in: dir) { $0.greetings = greetings }
        let vm = SessionViewModel(summary: try XCTUnwrap(SessionStore.chatSummary(directory: dir)))
        let host = NSHostingView(rootView: ConversationTranscript(vm: vm))
        let window = NSWindow(contentRect: NSRect(x: -30_000, y: -30_000, width: 1544, height: 883),
                              styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        vm.open()
        defer { window.close(); vm.close() }
        for _ in 0..<150 where vm.messages.count < 115 { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(vm.messages.count, 115)
        try await Task.sleep(for: .milliseconds(250))
        func transcript(_ view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView, scroll.bounds.width > 300,
               (scroll.documentView?.bounds.height ?? 0) > 1000 { return scroll }
            return view.subviews.lazy.compactMap(transcript).first
        }
        let scroll = try XCTUnwrap(transcript(host))
        let document = try XCTUnwrap(scroll.documentView)
        // Inspect actual selectable text. The old scrollbar still moved while
        // the viewport went blank or jumped back to a previous message.
        func fields(_ view: NSView) -> [(Int, CGRect)] {
            if let field = view as? NSTextInteractionView, field.model.hasText {
                let frame = field.convert(field.bounds, to: scroll.contentView)
                    .offsetBy(dx: 0, dy: -scroll.contentView.bounds.minY)
                let model = field.model
                let text = model.text(in: .init(start: model.startPosition, end: model.endPosition))
                if frame.maxY > 0, frame.minY < scroll.contentSize.height, text.hasPrefix("Entry "),
                   let number = Int(text.dropFirst(6).prefix(while: \.isNumber)) {
                    return [(number, frame)]
                }
            }
            return view.subviews.flatMap(fields)
        }
        var previous = fields(document)
        XCTAssertTrue(previous.contains { $0.0 == answers.last })
        for unit in [CGScrollEventUnit.pixel, .line] {
            var returned = Set<Int>()
            for direction in [-1, 1] {
                let delta = -direction * (unit == .line ? 8 : 84)
                let event = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: unit, wheelCount: 1,
                                                  wheel1: Int32(delta), wheel2: 0, wheel3: 0))
                if unit == .line {
                    event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 0)
                    event.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: Int64(delta))
                    event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: Double(delta))
                    event.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: Int64(delta * 10))
                }
                let wheel = try XCTUnwrap(NSEvent(cgEvent: event))
                XCTAssertNotEqual(wheel.scrollingDeltaY, 0)
                for _ in 0..<80 {
                    scroll.scrollWheel(with: wheel)
                    try await Task.sleep(for: .milliseconds(24))
                    host.layoutSubtreeIfNeeded()
                    let current = fields(document).sorted { $0.1.minY < $1.1.minY }
                    var edge: CGFloat = 0
                    for (index, frame) in current {
                        if let last = previous.first(where: { $0.0 == index }) {
                            let reverse = (frame.minY - last.1.minY) * CGFloat(direction)
                            XCTAssertLessThanOrEqual(reverse, 1, "Entry \(index) moved against the wheel")
                        }
                        XCTAssertLessThan(frame.minY - edge, 200, "Gap before entry \(index)")
                        edge = max(edge, frame.maxY)
                        if direction > 0, index > question { returned.insert(index) }
                    }
                    XCTAssertLessThan(scroll.contentSize.height - edge, 200, "Gap below the last visible text")
                    previous = current
                    if direction < 0, current.contains(where: { $0.0 == question }) { break }
                    if direction > 0, scroll.documentVisibleRect.maxY >= document.bounds.height - 1 { break }
                }
                if direction < 0 { XCTAssertTrue(previous.contains { $0.0 == question }) }
            }
            XCTAssertEqual(returned, Set(answers))
            XCTAssertEqual(scroll.documentVisibleRect.maxY, document.bounds.height, accuracy: 2)
        }
    }
}
