import XCTest
@testable import CouncilCore

/// Only files inside a fresh temporary HOME. Never launch a CLI or open real session files.
@MainActor
final class UsageTests: XCTestCase {
    private let session = "12345678-1234-4234-9234-123456789abc"
    private let other = "87654321-1234-4234-9234-123456789abc"

    private func directory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    private func append(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: url.path) { try Data().write(to: url) }
        let file = try FileHandle(forWritingTo: url)
        defer { try? file.close() }
        try file.seekToEnd()
        try file.write(contentsOf: Data(text.utf8))
    }

    private func start(_ backend: CouncilConfig.Backend, in dir: URL, resume: Bool = false, path: URL? = nil,
                       member: String = "writer") -> UsageRecorder {
        let config = ChatConfig(created: "", cwd: dir.path, title: nil,
                                members: [member: .init(backend: backend.rawValue)], order: [member])
        let recorder = UsageRecorder(directory: dir, config: config)
        recorder.launched(member: member, plan: LaunchPlan(
            backend: backend, executable: dir, arguments: [], environment: ["HOME": dir.path],
            currentDirectory: dir, sessionId: resume || backend == .claude ? session : nil, isResume: resume
        ))
        let fields: [String: JSONValue] = path.map { ["transcript_path": .string($0.path)] } ?? [:]
        send(recorder, backend.rawValue, "SessionStart", fields, member: member)
        send(recorder, backend.rawValue, "UserPromptSubmit", member: member)
        return recorder
    }

    private func send(_ recorder: UsageRecorder, _ backend: String, _ hook: String,
                      _ payload: [String: JSONValue] = [:], member: String = "writer") {
        let data = payload.merging(["session_id": JSONValue.string(session)]) { lhs, _ in lhs }
        recorder.observe(RawEvent(ts: "", member: member, backend: backend, hook: hook, payload: .object(data)))
    }

    private func claude(_ id: String, output: Int, sessionId: String? = nil) -> String {
        """
        {"type":"assistant","sessionId":"\(sessionId ?? session)","message":{"id":"\(id)","content":"sensitive","usage":{"input_tokens":10,"cache_read_input_tokens":12,"cache_creation_input_tokens":3,"output_tokens":\(output)}}}

        """
    }

    private func codex(_ input: Int, _ output: Int) -> String {
        """
        {"type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":\(input),"cached_input_tokens":3,"output_tokens":\(output),"reasoning_output_tokens":2},"last_token_usage":{"input_tokens":200}}}}

        """
    }

    func testClaudeCountsCacheOnceDeduplicatesBlocksAndPersistsNoContent() async throws {
        let dir = try directory()
        let log = dir.appendingPathComponent(".claude/projects/test/\(session).jsonl")
        let recorder = start(.claude, in: dir, path: log)
        try append(claude("a", output: 1) + claude("a", output: 6) + claude("a", output: 6) +
                   claude("b", output: 7) + claude("x", output: 999, sessionId: other), to: log)
        send(recorder, "claude", "Stop")
        send(recorder, "claude", "Stop")
        let report = await UsageRecorder.snapshot(from: dir)
        XCTAssertEqual(report.members["writer"]?.tokens, .init(input: 50, output: 13))
        XCTAssertTrue(report.total.costs.isEmpty)
        let file = try String(contentsOf: dir.appendingPathComponent(ChatUsage.fileName), encoding: .utf8)
        for secret in ["sensitive", "projects", session, "transcript_path"] { XCTAssertFalse(file.contains(secret)) }

        recorder.stop()
        let resumed = start(.claude, in: dir, resume: true, path: log)
        _ = await UsageRecorder.snapshot(from: dir)
        try append(claude("next", output: 9), to: log)
        send(resumed, "claude", "Stop")
        let stored = await UsageRecorder.snapshot(from: dir)
        XCTAssertEqual(stored.total.tokens, .init(input: 75, output: 22))
        XCTAssertEqual(ChatUsage.load(from: dir), stored)
    }

    func testCodexUsesOnlyNewCumulativeCountsAcrossResumeAndPartialRecords() async throws {
        let dir = try directory()
        let log = dir.appendingPathComponent(".codex/sessions/2026/01/01/rollout-date-\(session).jsonl")
        try append("{\"type\":\"session_meta\",\"payload\":{\"id\":\"\(session)\"}}\n" + codex(100, 40), to: log)
        let recorder = start(.codex, in: dir, resume: true, path: log)
        _ = await UsageRecorder.snapshot(from: dir)
        let partial = codex(150, 60)
        try append(codex(110, 50) + codex(110, 50) + String(partial.prefix(27)), to: log)
        send(recorder, "codex", "Stop")
        let first = await UsageRecorder.snapshot(from: dir)
        XCTAssertEqual(first.total.tokens, .init(input: 10, output: 10))
        send(recorder, "codex", "UserPromptSubmit")
        try append(String(partial.dropFirst(27)), to: log)
        send(recorder, "codex", "Interrupt")
        let second = await UsageRecorder.snapshot(from: dir)
        XCTAssertEqual(second.total.tokens, .init(input: 50, output: 20))
        XCTAssertTrue(second.total.costs.isEmpty)
    }

    func testIgnoresWrongChatIdentitySymlinksAndUnrelatedEvents() async throws {
        let dir = try directory()
        let outside = dir.appendingPathComponent("other/\(session).jsonl")
        try append(claude("a", output: 5), to: outside)
        let link = dir.appendingPathComponent(".claude/projects/test/\(session).jsonl")
        try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        for path in [link, outside] {
            let recorder = start(.claude, in: dir, path: path)
            send(recorder, "claude", "Stop")
        }
        let log = dir.appendingPathComponent(".codex/sessions/rollout-x-\(session).jsonl")
        try append("{\"type\":\"session_meta\",\"payload\":{\"id\":\"\(other)\"}}\n" + codex(55, 40), to: log)
        let recorder = start(.codex, in: dir, path: log)
        send(recorder, "codex", "Stop")
        let dsh = start(.dsh, in: dir)
        let fake: JSONValue = .object(["input": .number(400), "output": .number(2)])
        send(dsh, "dsh", "Stop", ["tokens": fake], member: "stranger")
        send(dsh, "dsh", "Stop", ["session_id": .string(other), "tokens": fake])
        send(dsh, "claude", "Stop", ["tokens": fake])
        send(dsh, "dsh", "Stop", ["tokens": .object(["input": .number(-1), "output": .number(3)])])
        let report = await UsageRecorder.snapshot(from: dir)
        XCTAssertEqual(report, ChatUsage())
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent(ChatUsage.fileName).path))
    }

    func testAntigravityStopCountsOnlyOnceForTheMatchingSession() async throws {
        let dir = try directory()
        let recorder = start(.agy, in: dir, resume: true, member: "gemini")
        let counts: JSONValue = .object(["input": .number(40), "output": .number(7)])
        send(recorder, "agy", "Stop", ["session_id": .string(other), "tokens": counts], member: "gemini")
        send(recorder, "agy", "Stop", ["tokens": counts, "context": .object(["used": .number(23), "size": .number(100)])],
             member: "gemini")
        send(recorder, "agy", "Stop", ["tokens": counts], member: "gemini")
        let report = await UsageRecorder.snapshot(from: dir)
        XCTAssertEqual(report.members["gemini"]?.tokens?.total, 47)
        XCTAssertEqual(report.members["gemini"]?.context?.used, 23)
    }

    func testContextIsNotSpentAndReportedZeroIsDistinctFromMissing() async throws {
        let dir = try directory()
        let dsh = start(.dsh, in: dir)
        send(dsh, "dsh", "Stop", ["context": .object(["used": .number(100), "size": .number(1000)])])
        let report = await UsageRecorder.snapshot(from: dir)
        XCTAssertEqual(report.members["writer"]?.context?.used, 100)
        XCTAssertNil(report.total.tokens)
        XCTAssertTrue(report.total.costs.isEmpty)
        send(dsh, "dsh", "UserPromptSubmit")
        send(dsh, "dsh", "StopFailure", ["tokens": .object(["input": .number(0), "output": .number(0)]),
                                        "cost": .object(["amount": .number(0), "currency": .string("USD")])])
        let zero = await UsageRecorder.snapshot(from: dir)
        XCTAssertEqual(zero.total.tokens?.total, 0)
        XCTAssertEqual(zero.total.costs, ["USD": 0])
    }

    func testChatCombinesMembersAndDeltasSessionCostWithoutMixingCurrencies() async throws {
        let dir = try directory()
        let log = dir.appendingPathComponent(".codex/sessions/rollout-x-\(session).jsonl")
        try append("{\"type\":\"session_meta\",\"payload\":{\"id\":\"\(session)\"}}\n" + codex(55, 40), to: log)
        let codex = start(.codex, in: dir, path: log)
        send(codex, "codex", "Stop")
        for (member, price, code, resume) in [("a", 0.012, "USD", false), ("a", 0.018, "USD", true),
                                              ("b", 0.3, "EUR", false), ("c", 10, "USD", true)] {
            let dsh = start(.dsh, in: dir, resume: resume, member: member)
            send(dsh, "dsh", "Stop", ["tokens": .object(["input": .number(10), "output": .number(5)]),
                                       "cost": .object(["amount": .number(price), "currency": .string(code)])],
                 member: member)
        }
        let report = await UsageRecorder.snapshot(from: dir)
        XCTAssertEqual(report.total.tokens, .init(input: 95, output: 60))
        XCTAssertEqual(report.total.costs, ["USD": 0.018, "EUR": 0.3])
        XCTAssertTrue(try XCTUnwrap(report.members["c"]).costs.isEmpty)
    }
}
