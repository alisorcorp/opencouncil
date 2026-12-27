import AppKit
import XCTest
@testable import Council

final class WelcomeBackgroundTests: XCTestCase {
    // Exercise visibility changes without putting a test window on the user's desktop.
    private final class TestWindow: NSWindow {
        var key = true
        var covered = false
        override var isKeyWindow: Bool { key }
        override var occlusionState: OcclusionState { covered ? [] : [.visible] }
    }

    @MainActor
    func testWelcomePausesAndNeverHandlesClicks() async throws {
        let frame = CGRect(x: 0, y: 0, width: 900, height: 560)
        let window = TestWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let view = WelcomePlot(frame: frame)
        let canAnimate = !ProcessInfo.processInfo.isLowPowerModeEnabled
        view.configure(dark: true, reduceMotion: false)
        XCTAssertFalse(view.isAnimating)
        window.contentView = view
        XCTAssertEqual(view.isAnimating, canAnimate)
        XCTAssertNil(view.hitTest(CGPoint(x: frame.midX, y: frame.midY)))

        window.covered = true
        NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: window)
        for _ in 0..<50 where view.isAnimating {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertFalse(view.isAnimating)
        window.covered = false
        window.key = false
        view.configure(dark: false, reduceMotion: false)
        XCTAssertFalse(view.isAnimating)
        window.key = true
        view.configure(dark: false, reduceMotion: true)
        XCTAssertFalse(view.isAnimating)
        view.configure(dark: false, reduceMotion: false)
        XCTAssertEqual(view.isAnimating, canAnimate)
        view.isHidden = true
        XCTAssertFalse(view.isAnimating)
        view.isHidden = false
        XCTAssertEqual(view.isAnimating, canAnimate)
        view.removeFromSuperview()
        XCTAssertFalse(view.isAnimating)
        view.stop()
    }
}
