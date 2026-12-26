import XCTest
import CouncilCore
@testable import Council

final class CheckBookTests: XCTestCase {
    private func folder() throws -> URL {
        let dir = URL.temporaryDirectory.appending(path: "council-checks-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    private let claim = Message(id: 6, ts: "", sender: "claude", text: "Is it safe?")
    private var check: CrossCheck {
        CrossCheck(source: ChatAnchor(index: 0, message: claim), claim: claim.text, reviewer: "dsh", method: .web)
    }

    @MainActor
    func testCompetingTurnsAndIdenticalPostIDsDoNotContaminateEvidence() throws {
        let dir = try folder()
        let log = CheckBook(directory: dir)
        let request = check
        try log.enqueue(request)
        XCTAssertThrowsError(try log.enqueue(check))
        let answer = Message(id: 7, ts: "", sender: "dsh", text: "[Findings](https://example.org)")
        XCTAssertFalse(log.observe(answer, index: 1))
        log.begin(request)
        let other = Message(id: 7, ts: "", sender: "codex", text: "unrelated")
        XCTAssertFalse(log.observe(other, index: 2))
        XCTAssertTrue(log.observe(answer, index: 3))
        log.finish(deliveryID: "someone-else", outcome: .posted, postID: answer.id)
        XCTAssertEqual(log.pending.count, 1)
        log.finish(deliveryID: request.review.deliveryID, outcome: .posted, postID: answer.id)
        XCTAssertTrue(log.pending.isEmpty)
        var checked = try XCTUnwrap(log.record(request.id))
        XCTAssertEqual(checked.review.reply?.index, 3)
        XCTAssertEqual(CheckBook(directory: dir).records, [checked])
        checked.revision = CrossCheck.Turn()
        try log.enqueue(checked)
        log.begin(checked)
        XCTAssertTrue(log.observe(claim, index: 4))
        log.finish(deliveryID: checked.current.deliveryID, outcome: .posted, postID: claim.id)
        let disk = CheckBook(directory: dir)
        XCTAssertEqual(disk.records.count, 1)
        XCTAssertEqual(disk.records.first?.position?.index, 4)
        XCTAssertEqual(disk.records.first?.review.reply?.index, 3)
    }

    @MainActor
    func testNoPostWrongPostAndInterruptedTurnsAreRetryableNotEvidence() throws {
        let dir = try folder()
        let log = CheckBook(directory: dir)
        var request = check
        try log.enqueue(request)
        log.begin(request)
        let interrupted = CheckBook(directory: dir)
        XCTAssertTrue(interrupted.pending.isEmpty)
        XCTAssertEqual(interrupted.record(request.id)?.current.status, .failed)
        log.finish(deliveryID: request.current.deliveryID, outcome: .nothingToAdd, postID: nil)
        XCTAssertEqual(log.record(request.id)?.review.status, .failed)
        request.current = CrossCheck.Turn()
        try log.enqueue(request)
        log.begin(request)
        XCTAssertTrue(log.observe(Message(id: 44, ts: "", sender: "dsh", text: "someone else"), index: 1))
        log.finish(deliveryID: request.current.deliveryID, outcome: .posted, postID: 45)
        XCTAssertNil(log.record(request.id)?.current.reply)
        XCTAssertEqual(log.record(request.id)?.current.status, .failed)
        XCTAssertTrue(log.pending.isEmpty)
    }

    @MainActor
    func testUnreadableHistoryIsNeverOverwritten() throws {
        let dir = try folder()
        let url = dir.appending(path: "cross-checks.json")
        let data = Data("broken".utf8)
        try data.write(to: url)
        let log = CheckBook(directory: dir)
        XCTAssertNotNil(log.storageIssue)
        XCTAssertThrowsError(try log.enqueue(check))
        XCTAssertEqual(try Data(contentsOf: url), data)
    }

    @MainActor
    func testBrowsingBookmarksQuoteDecisionAndReviewStayOfflineAndSurviveReopening() async throws {
        let dir = try folder()
        let config = ChatConfig(created: MessageTime.format(Date()), cwd: dir.path, title: "Example",
                                members: ["claude": .init(name: "claude", backend: "claude"),
                                          "dsh": .init(name: "dsh", backend: "dsh")], order: ["claude", "dsh"])
        try JSONEncoder().encode(config).write(to: dir.appending(path: "config.json"))
        let bus = Bus(directory: dir)
        try bus.appendRaw(claim)
        let summary = try XCTUnwrap(SessionStore.chatSummary(directory: dir))
        let vm = SessionViewModel(summary: summary)
        vm.open()
        defer { vm.close() }
        for _ in 0..<150 where vm.messages.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(vm.messages, [claim])
        vm.toggleBookmark(0)
        vm.quote(0, excerpt: "it safe?")
        vm.insertInComposer("More context")
        vm.crossCheck(0)
        XCTAssertEqual(vm.checkDraft?.method, .web)
        XCTAssertEqual(vm.checkDraft?.reviewer, "dsh")
        XCTAssertEqual(vm.checkedPassage(0), claim.text)
        XCTAssertTrue(vm.checks.records.isEmpty)
        vm.chatTab = .changed
        vm.jump(to: 0)
        XCTAssertEqual(vm.chatTab, .conversation)
        XCTAssertEqual(vm.pendingJump, 0)
        vm.branch(from: 0)
        XCTAssertEqual(vm.branchPoint?.messageCount, 1)
        vm.saveDecision(0, excerpt: "safe")
        XCTAssertEqual(vm.decisionDraft?.initial?.decision, "safe")
        XCTAssertFalse(vm.isLive)
        XCTAssertEqual(try bus.readAll(), [claim])
        vm.close()
        let again = SessionViewModel(summary: summary)
        again.open()
        defer { again.close() }
        for _ in 0..<150 where again.messages.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(again.isBookmarked(0))
        XCTAssertTrue(again.quotedPassage?.contains("it safe?") == true)
        XCTAssertEqual(again.draft, "More context")
        XCTAssertTrue(again.send("@claude clarify", quoting: "What about @dsh? @all"))
        XCTAssertEqual(try bus.readAll().last?.to, ["claude"])
    }
}
