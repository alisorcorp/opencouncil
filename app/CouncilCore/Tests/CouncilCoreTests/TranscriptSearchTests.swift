import XCTest
@testable import CouncilCore

@MainActor
final class TranscriptSearchTests: XCTestCase {
    private func makeChat(_ dir: URL) throws -> Bus {
        let config = ChatConfig(created: "2026-09-10T11:36:12", cwd: dir.path, title: "Search",
                                members: [:], order: [])
        try JSONEncoder().encode(config).write(to: dir.appendingPathComponent("config.json"))
        return Bus(directory: dir)
    }

    func testSearchUsesDecodedPositionsAndBoundedUnicodeExcerpts() async throws {
        let dir = try Fixtures.tempDir("search")
        defer { try? FileManager.default.removeItem(at: dir) }
        let bus = try makeChat(dir)
        try Data(" \nnot json\n{\"id\": 0, \"from\": \"someone\", \"text\": bad}\n".utf8).write(to: bus.logURL)
        try bus.appendRaw(Message(id: 7, ts: "", sender: "system", kind: "note", text: "cafe"))
        try bus.appendRaw(Message(id: 8, ts: "", sender: "user", text: "At the café\n\nwith friends"))
        let long = String(repeating: "💭", count: 90_000) + "\nCAFÉ exactly here.\n" + String(repeating: "x", count: 3_000)
        try bus.appendRaw(Message(id: 8, ts: "", sender: "user", text: long))
        let handle = try FileHandle(forWritingTo: bus.logURL)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(#"{"id":9,"from":"codex","text":"cafe"}"#.utf8))
        try handle.close()
        let session = try XCTUnwrap(SessionStore.chatSummary(directory: dir))
        let messages = try bus.readAll()
        XCTAssertEqual(messages.count, 4)
        let search = TranscriptSearch(cacheBytes: 0)
        let hits = try await search.search(" cafe ", in: [session])
        XCTAssertEqual(hits.map(\.author), ["You", "You"])
        XCTAssertEqual(hits.first?.excerpt, "At the café with friends")
        XCTAssertTrue(hits.last?.excerpt.contains("CAFÉ exactly here.") == true)
        XCTAssertLessThan(try XCTUnwrap(hits.last?.excerpt.count), 150)
        XCTAssertEqual(hits.map(\.target), [2, 3].map { .message(ChatAnchor(index: $0, message: messages[$0])) })
    }

    func testLimitAndChangedLogNeverReusePartialOrStaleResults() async throws {
        let dir = try Fixtures.tempDir("search-cache")
        defer { try? FileManager.default.removeItem(at: dir) }
        let bus = try makeChat(dir)
        for _ in 0..<3 { try bus.appendRaw(Message(id: 1, ts: "", sender: "codex", text: "Same phrase")) }
        let session = try XCTUnwrap(SessionStore.chatSummary(directory: dir))
        let search = TranscriptSearch()
        let partial = try await search.search("same", in: [session], limit: 1)
        let full = try await search.search("same", in: [session])
        XCTAssertEqual(partial.count, 1)
        XCTAssertEqual(full.count, 3)
        let original = try String(contentsOf: bus.logURL, encoding: .utf8)
        try original.replacingOccurrences(of: "Same", with: "Next").write(to: bus.logURL, atomically: true, encoding: .utf8)
        let stale = try await search.search("same", in: [session])
        let fresh = try await search.search("NEXT PHRASE", in: [session])
        XCTAssertTrue(stale.isEmpty)
        XCTAssertEqual(fresh.count, 3)
        try bus.appendRaw(Message(id: 1, ts: "", sender: "user", text: "same"))
        let appended = try await search.search("same", in: [session])
        XCTAssertEqual(appended.map(\.author), ["You"])
    }

    func testSearchAcrossChatsAndVerdictsFindsQuestionRoundAndModerator() async throws {
        let root = try Fixtures.tempDir("search-runs")
        defer { try? FileManager.default.removeItem(at: root) }
        let dir = root.appendingPathComponent("run")
        try FileManager.default.copyItem(at: Fixtures.runDir, to: dir)
        let bus = try makeChat(root)
        try bus.appendRaw(Message(id: 7, ts: "", sender: "codex", text: "UniquePhrase in chat"))
        let run = try VerdictRun(directory: dir)
        try "UniquePhrase?".write(to: dir.appendingPathComponent("question.md"), atomically: true, encoding: .utf8)
        try run.record("codex", round: 2, answer: "A UniquePhrase.", done: RunDone(status: "ok"))
        try run.writeVerdict("UniquePhrase resolved")
        let sessions = try [XCTUnwrap(SessionStore.chatSummary(directory: root)),
                            XCTUnwrap(SessionStore.runSummary(directory: dir))]
        let search = TranscriptSearch()
        let hits = try await search.search("uniquephrase", in: sessions)
        XCTAssertEqual(hits.count, 4)
        XCTAssertEqual(hits.first?.session.directory, sessions.first?.directory)
        XCTAssertEqual(hits.dropFirst().map(\.target), [.question, .answer(round: 2, member: "codex"), .moderator])
        XCTAssertTrue(hits.last?.matches(run.verdict ?? "") == true)
        XCTAssertFalse(hits.last?.matches("a different verdict") == true)
        let empty = try await search.search("  ", in: sessions)
        XCTAssertTrue(empty.isEmpty)
    }
}
