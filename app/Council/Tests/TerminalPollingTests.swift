import XCTest
import CouncilCore
@testable import Council

final class TerminalPollingTests: XCTestCase {
    @MainActor
    func testRecentLinesPreserveBlanksAndPickUpEditsAndScrolling() {
        let host = TerminalHost(member: "t")
        host.getTerminal().resize(cols: 50, rows: 5)
        host.feed(text: "first\r\n\r\nthird\r\n")
        XCTAssertEqual(host.recentLines(3), ["first", "", "third"])
        XCTAssertEqual(host.recentLines(2), ["", "third"])
        XCTAssertEqual(host.recentLines(0), [])
        XCTAssertEqual(host.recentLines(-1), [])

        host.feed(text: "\u{1b}[3;1Hother")
        XCTAssertEqual(host.recentLines(1), ["other"])
        host.feed(text: "\r\nfour\r\nfive\r\nsix")
        XCTAssertEqual(host.recentLines(2), ["five", "six"])
        host.scroll(toPosition: 0)
        XCTAssertEqual(host.recentLines(2), ["four", "five"])
        host.scroll(toPosition: 1)
        XCTAssertEqual(host.recentLines(2), ["five", "six"])
        host.feed(text: "\u{1b}[2J")
        XCTAssertEqual(host.recentLines(), [])
    }

    @MainActor
    func testDialogAndReadinessOnQuietAndRedrawnScreens() {
        let host = TerminalHost(member: "t")
        let watcher = ScreenWatcher()
        let start = Date()
        func poll(_ seconds: TimeInterval, state: MemberState) -> [ScreenWatcher.Signal] {
            watcher.poll(member: "t", host: host, state: state, hasDeliveryInFlight: false,
                         launchedAt: start, now: start.addingTimeInterval(seconds))
        }
        let reason = "folder trust dialog"
        host.dataReceived(slice: Array("Yes, I trust this folder".utf8)[...])
        XCTAssertEqual(poll(0, state: .starting), [.event(.blocked(reason: reason))])
        XCTAssertEqual(poll(6, state: .blockedBeforeStart(reason: reason)), [])
        XCTAssertNotNil(watcher.blockedHints["t"])
        host.dataReceived(slice: Array("\r\u{1b}[2Kready ⠋".utf8)[...])
        XCTAssertEqual(poll(7, state: .blockedBeforeStart(reason: reason)), [.event(.unblocked)])
        XCTAssertNil(watcher.blockedHints["t"])
        host.dataReceived(slice: Array("\rready ⠙".utf8)[...])
        XCTAssertEqual(poll(9, state: .starting), [])
        XCTAssertEqual(poll(10, state: .starting), [.event(.started(sessionId: nil, reason: "settled screen"))])
    }

    @MainActor
    func testAPIErrorQuietTimeDoesNotIncludeLaunchTimeOrRepeatImmediately() {
        let host = TerminalHost(member: "t")
        let watcher = ScreenWatcher()
        let start = Date()
        func poll(_ seconds: TimeInterval, answering: Bool) -> [ScreenWatcher.Signal] {
            watcher.poll(member: "t", host: host, state: answering ? .working(activity: nil) : .starting,
                         hasDeliveryInFlight: answering, launchedAt: start, now: start.addingTimeInterval(seconds))
        }
        host.dataReceived(slice: Array("Error: offline".utf8)[...])
        let quiet = ScreenWatcher.apiErrorQuietFor
        XCTAssertEqual(poll(0, answering: false), [])
        XCTAssertEqual(poll(quiet, answering: true), [])
        XCTAssertEqual(poll(2 * quiet, answering: true), [.apiError("Error: offline")])
        XCTAssertEqual(poll(2 * quiet + 1, answering: true), [])
    }

    private func shell(_ command: String) -> LaunchPlan {
        LaunchPlan(backend: .claude, executable: URL(fileURLWithPath: "/bin/bash"),
                   arguments: ["-c", command], environment: ["PATH": "/usr/bin:/bin"],
                   currentDirectory: URL(fileURLWithPath: NSTemporaryDirectory()), sessionId: nil, isResume: false)
    }

    @MainActor
    func testExitCallbackSeesStoppedMember() async throws {
        let host = TerminalHost(member: "t")
        var runningAtExit: Bool?
        host.onExit = { member, _ in runningAtExit = member.isRunning }
        host.launch(shell("exit 7"))
        defer { host.stop() }
        let deadline = ContinuousClock.now + .seconds(3)
        while runningAtExit == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(runningAtExit, false)
        XCTAssertEqual(host.exitStatus, 7)
    }

    @MainActor
    func testStopReapsMemberIgnoringTerminationEvenAfterHostIsReleased() async throws {
        var exits = 0
        let pid: pid_t
        do {
            let host = TerminalHost(member: "t")
            host.onExit = { _, _ in exits += 1 }
            host.launch(shell("trap '' HUP TERM; printf ready; exec /bin/sleep 10"))
            defer { host.stop() }
            let deadline = ContinuousClock.now + .seconds(3)
            while host.outputBytes == 0, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertGreaterThan(host.outputBytes, 0)
            pid = host.pid
            guard pid > 0 else { return XCTFail("No child pid") }
            host.stop(grace: .milliseconds(50))
        }
        let deadline = ContinuousClock.now + .seconds(3)
        while kill(pid, 0) == 0, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(kill(pid, 0) == -1 && errno == ESRCH)
        XCTAssertEqual(exits, 1)
    }
}
