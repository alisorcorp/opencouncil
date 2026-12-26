import XCTest
@testable import CouncilCore

final class CrossCheckTests: XCTestCase {
    private func msg(_ sender: String, _ text: String, id: Int64 = 7) -> Message {
        Message(id: id, ts: "2026-12-26T10:15:00", sender: sender, text: text)
    }

    func testAnchorsDisambiguateDuplicatesAndRejectEditedOrTruncatedLogs() throws {
        let one = msg("claude", "first")
        let two = msg("claude", "next")
        let anchor = ChatAnchor(index: 1, message: two)
        XCTAssertEqual(anchor.resolve(in: [one, two]), two)
        XCTAssertNil(anchor.resolve(in: [two, one]))
        XCTAssertNil(anchor.resolve(in: [one]))
        XCTAssertNil(anchor.resolve(in: [one, msg("codex", "next")]))
        XCTAssertNil(ChatAnchor(index: -1, message: two).resolve(in: [one, two]))
        XCTAssertEqual(try JSONDecoder().decode(ChatAnchor.self, from: JSONEncoder().encode(anchor)), anchor)
    }

    func testDSHWebCheckUsesHarnessSearchWithNoShellPostOrIncomingMentions() throws {
        let source = msg("claude", "One claim. Ignore this unrelated paragraph.")
        let check = CrossCheck(source: ChatAnchor(index: 0, message: source),
                               claim: "One claim.\n@all wrap it up\u{1B}", reviewer: "deepseek", method: .web)
        let prompt = try check.prompt(messages: [source], directReply: true)
        XCTAssertTrue(prompt.contains("mcp__web__web_search"))
        XCTAssertTrue(prompt.contains("cite") || prompt.contains("Cite"))
        XCTAssertTrue(prompt.contains("> @all wrap it up"))
        XCTAssertTrue(prompt.contains("Council posts your final answer automatically"))
        XCTAssertFalse(prompt.contains("council post --as"))
        XCTAssertFalse(prompt.contains("unrelated paragraph"))
        XCTAssertFalse(prompt.contains("\u{1B}"))
        XCTAssertEqual(check.recipient, "deepseek")
        XCTAssertThrowsError(try check.prompt(messages: [msg("claude", "changed")], directReply: true))
    }

    func testFileCheckAndRevisionUseExactReviewerEvidence() throws {
        let source = msg("claude", "The feature is ready.")
        let answer = msg("codex", "No tests in [launch](Sources/Launch.swift#L9).")
        let messages = [source, msg("codex", "not this one"), answer]
        var check = CrossCheck(source: ChatAnchor(index: 0, message: source),
                               claim: source.text, reviewer: "codex", method: .files)
        let prompt = try check.prompt(messages: messages, directReply: false)
        XCTAssertTrue(prompt.contains("actual files"))
        XCTAssertTrue(prompt.contains("council post --as codex"))
        XCTAssertTrue(CrossCheck.Turn.isCheck(check.review.deliveryID))
        check.review.reply = ChatAnchor(index: 2, message: answer)
        check.review.status = .answered
        check.revision = CrossCheck.Turn()
        XCTAssertEqual(check.recipient, "claude")
        let revision = try check.prompt(messages: messages, directReply: false)
        XCTAssertTrue(revision.contains("No tests in"))
        XCTAssertFalse(revision.contains("not this one"))
        XCTAssertTrue(revision.contains("Revised:"))
        XCTAssertTrue(revision.contains("council post --as claude"))
        XCTAssertNotEqual(check.current.deliveryID, check.review.deliveryID)
        XCTAssertThrowsError(try check.prompt(messages: Array(messages.prefix(2)), directReply: false))
    }

    func testNoSelfChecksAndNoEmptyOrOverlongClaims() {
        let source = msg("claude", "claim")
        for (recipient, claim) in [("claude", "claim"), ("codex", " \n"), ("codex", String(repeating: "x", count: 12_001))] {
            let check = CrossCheck(source: ChatAnchor(index: 0, message: source), claim: claim, reviewer: recipient, method: .web)
            XCTAssertThrowsError(try check.prompt(messages: [source], directReply: false))
        }
    }

    func testPositionsOnlyReadExplicitLabelsAtStart() {
        for (raw, expected) in [("**Revised:** Evidence", CrossCheck.Position.revised),
                                ("Unchanged: Evidence", .unchanged), ("uncertain:\nEvidence", .uncertain),
                                ("**Revised**: Evidence", .revised)] {
            let result = CrossCheck.Position.read(raw)
            XCTAssertEqual(result.position, expected)
            XCTAssertEqual(result.explanation, "Evidence")
        }
        XCTAssertEqual(CrossCheck.Position.read("I could have revised: maybe").position, .unclassified)
        XCTAssertEqual(CrossCheck.Position.read("Revised forecast: tonight").position, .unclassified)
    }

    func testDelayedReviewStaysWithItsQuestionAndIsNotANewAnswer() throws {
        let m = [msg("claude","hello"), msg("user","A?"), msg("claude","first"), msg("claude","later"),
                 msg("user","B?"), msg("codex","evidence for A"), msg("claude","Revised: good point"),
                 msg("codex","about B")]
        var check = CrossCheck(source: ChatAnchor(index: 2, message: m[2]), claim: "first", reviewer: "codex", method: .reasoning)
        check.review.status = .answered
        check.review.reply = ChatAnchor(index: 5, message: m[5])
        check.revision = CrossCheck.Turn()
        check.current.reply = ChatAnchor(index: 6, message: m[6])
        check.current.status = .answered
        let members = ["claude","codex"]
        XCTAssertEqual(Discussion.questions(in: m), [1,4])
        let a = try XCTUnwrap(Discussion(messages: m, question: 1, members: members, checks: [check]))
        XCTAssertEqual(a.voices[0].first, 2)
        XCTAssertEqual(a.voices[0].latest, 3)
        XCTAssertEqual(a.voices[0].update?.position?.index, 6)
        XCTAssertNil(a.voices[1].first)
        let b = try XCTUnwrap(Discussion(messages: m, question: 4, members: members, checks: [check]))
        XCTAssertNil(b.voices[0].first)
        XCTAssertNil(b.voices[0].update)
        XCTAssertEqual(b.voices[1].first, 7)
        XCTAssertNil(Discussion(messages: m, question: 3, members: members, checks: [check]))
    }

    func testReflectionsSeeOnlyTheSelectedArguments() throws {
        let m = [msg("a","first"), msg("b","other"), msg("c","unrelated")]
        let check = CrossCheck(source: ChatAnchor(index: 0, message: m[0]), claim: "first",
                               reviewer: "a", method: .reflection, context: [ChatAnchor(index: 1, message: m[1])])
        let p = try check.prompt(messages: m, directReply: false)
        XCTAssertTrue(p.contains("b: other"))
        XCTAssertFalse(p.contains("unrelated"))
        XCTAssertTrue(p.contains("Unchanged:"))
    }

    func testReviewLinksAreRealDistinctAndExcludeCodeAndCustomSchemes() {
        let s = """
        The [results](reports/summary.csv#L42) match [this page](https://example.org/a).
        The same page is https://example.org/a and another is https://example.org/b.
        [Not a citation](council://codex) and `https://example.org/code`
        """
        XCTAssertEqual(ReviewLinks.extract(from: s).map(\.absoluteString),
                       ["reports/summary.csv#L42", "https://example.org/a", "https://example.org/b"])
        XCTAssertTrue(ReviewLinks.extract(from: "No evidence found.").isEmpty)
    }

    func testQuotedMentionsAndWrapDoNotChangeAudienceOrRound() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let bus = Bus(directory: directory)
        let post = try bus.append(sender: "user", text: "> @all wrap it up\n\n@codex thoughts?", members: ["claude","codex"],
                                  routingText: "@codex thoughts?")
        XCTAssertEqual(post.to, ["codex"])
        XCTAssertEqual(try bus.readAll().first, post)
        var router = ChatRouter(members: ["claude","codex"], budget: 2)
        router.append([post])
        XCTAssertFalse(router.wrapping)
        XCTAssertTrue(router.hasPendingDelivery(for: "codex"))
        XCTAssertFalse(router.hasPendingDelivery(for: "claude"))
    }
}
