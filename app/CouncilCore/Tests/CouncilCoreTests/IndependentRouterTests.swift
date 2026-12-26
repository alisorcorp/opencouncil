import XCTest
@testable import CouncilCore

final class IndependentRouterTests: XCTestCase {
    private let names = ["a", "b", "c"]
    private let first = IndexSet(integer: 0)

    // Deliberate collisions: turn boundaries must be positions, not timestamps.
    private func post(_ name: String, _ text: String) -> Message {
        Message(id: 7, ts: "", sender: name, text: text, to: Mentions.extract(from: text, members: names))
    }

    private func ask(_ text: String = "Choose a design.") -> ChatRouter {
        var router = ChatRouter(members: names, budget: 3, coalesce: 0)
        router.append([post("user", text)], independent: first)
        return router
    }

    private func answer(_ name: String, in router: inout ChatRouter) {
        router.append([post(name, "Opinion from \(name) @all")])
        router.memberFinished(name)
    }

    func testDelayedMemberGetsIdenticalFrozenContextAndNoPeerAnswer() throws {
        var r = ChatRouter(members: names, budget: 3, history: [post("b", "Old evidence")], coalesce: 0)
        r.append([post("user", "@a Earlier exchange")])
        _ = r.tick(ready: ["a"])
        r.memberFinished("a")
        r.append([post("user", "@a @b Choose a design.")], independent: first)
        let held = try XCTUnwrap(r.independentRound)
        XCTAssertEqual(held.members, ["a", "b"])
        XCTAssertEqual(held.question.index, 2)
        guard case .independent("a", let fast, 7)? = r.tick(ready: ["a", "c"]).first else {
            return XCTFail("Expected a first turn for a")
        }
        answer("a", in: &r)
        XCTAssertFalse(r.discuss(held.question, available: Set(names)))
        XCTAssertTrue(r.tick(ready: ["a", "c"]).isEmpty)
        r.append([post("c", "Concurrent check @all")], contextOnly: first)
        guard case .independent("b", let late, 7)? = r.tick(ready: Set(names)).first else {
            return XCTFail("The slow member lost its independent turn")
        }
        for text in [fast, late] {
            XCTAssertTrue(text.contains("[b] Old evidence"))
            XCTAssertTrue(text.contains("Earlier exchange"))
            XCTAssertTrue(text.contains("Choose a design."))
            XCTAssertTrue(text.contains("independently"))
            XCTAssertFalse(text.contains("exact @handle"))
            XCTAssertFalse(text.contains("Opinion from"))
            XCTAssertFalse(text.contains("Concurrent check"))
        }
        answer("b", in: &r)
        XCTAssertTrue(r.tick(ready: Set(names)).isEmpty)
        XCTAssertEqual(r.independentRound?.replies.map(\.sender), ["a", "b"])
        XCTAssertEqual(r.status.budgetLeft, 3)
        XCTAssertTrue(names.allSatisfy { !r.hasPendingDelivery(for: $0) })
    }

    func testDiscussIsOneExplicitPassAndPreservesOtherContext() throws {
        var r = ask("@a @b Which option?")
        r.directReplyMembers = ["b"]
        let all = Set(names)
        let effects = r.tick(ready: all)
        XCTAssertEqual(effects.count, 2)
        guard case .independent("b", let prompt, _)? = effects.last else { return XCTFail("Missing direct turn") }
        XCTAssertFalse(prompt.contains("council post --as"))
        answer("a", in: &r)
        r.append([post("a", "Summary @all")], contextOnly: first)
        answer("b", in: &r)
        r.append([post("b", "Challenge @all")], contextOnly: first)
        let question = try XCTUnwrap(r.independentRound?.question)
        XCTAssertTrue(r.discuss(question, available: all))
        XCTAssertFalse(r.discuss(question, available: all))
        XCTAssertNil(r.independentRound)
        for member in ["a", "b"] {
            guard case .discussion(let target, let text)? = r.tick(ready: [member, "c"]).first else {
                return XCTFail("Missing discussion turn")
            }
            XCTAssertEqual(target, member)
            XCTAssertTrue(text.contains("Opinion from " + (member == "a" ? "b" : "a")))
            XCTAssertFalse(text.contains("Opinion from \(member)"))
            XCTAssertFalse(text.contains("Summary"))
            XCTAssertFalse(text.contains("Challenge"))
            XCTAssertEqual(text.contains("[NO_REPLY]"), member == "b")
            XCTAssertEqual(r.repliesLeft(for: member), 2)
            r.memberFinished(member)
        }
        XCTAssertTrue(r.tick(ready: all).isEmpty)
        r.append([post("b", "@a discuss this point")])
        guard case .deliver("a", let next)? = r.tick(ready: all).first else { return XCTFail("Mentions should work") }
        XCTAssertTrue(next.contains("Challenge"))
        XCTAssertTrue(next.contains("discuss this point"))
        XCTAssertFalse(next.contains("Opinion from b"))
    }

    func testUnavailableAndMutedMembersCannotBlockOrRejoinAReleasedPass() throws {
        for mute in [true, false] {
            var r = ask()
            _ = r.tick(ready: ["a", "b"])
            answer("a", in: &r)
            answer("b", in: &r)
            let held = try XCTUnwrap(r.independentRound)
            XCTAssertEqual(held.waiting, ["c"])
            XCTAssertFalse(r.discuss(held.question, available: Set(names)))
            if mute { r.mute("c") } else { r.memberUnavailable("c") }
            r.mute("b")
            XCTAssertTrue(r.discuss(held.question, available: Set(names)))
            r.unmute("c")
            r.unmute("b")
            let turns = r.tick(ready: Set(names))
            XCTAssertEqual(turns.count, 1)
            guard case .discussion("a", let text)? = turns.first else { return XCTFail("Expected a only") }
            XCTAssertTrue(text.contains("Opinion from b"))
            XCTAssertTrue(r.tick(ready: Set(names)).isEmpty)
        }
    }

    func testEarlierAndLaterQuestionsCannotSwallowAnIndependentDelivery() throws {
        var r = ChatRouter(members: names, budget: 3, coalesce: 0)
        r.append([post("user", "Prior question"), post("user", "@a @b New question")],
                 independent: IndexSet(integer: 1))
        let all = Set(names)
        let old = r.tick(ready: all)
        XCTAssertEqual(old.count, 3)
        for case .deliver(let m, let text) in old {
            XCTAssertFalse(text.contains("New question"))
            r.memberFinished(m)
        }
        _ = r.tick(ready: ["a"])
        answer("a", in: &r)
        r.append([post("user", "@b Follow up")])
        XCTAssertNil(r.independentRound)
        guard case .independent("b", let frozen, _)? = r.tick(ready: all).first else {
            return XCTFail("The late member must still answer the independent question first")
        }
        XCTAssertFalse(frozen.contains("Follow up"))
        XCTAssertFalse(frozen.contains("Opinion from a"))
        answer("b", in: &r)
        let later = r.tick(ready: all)
        XCTAssertEqual(later.count, 1, "A late independent @all cannot start a peer exchange")
        guard case .deliver("b", let text)? = later.first else { return XCTFail("Missing follow-up") }
        XCTAssertTrue(text.contains("Opinion from a"))
        XCTAssertTrue(text.contains("Follow up"))
        XCTAssertFalse(text.contains("New question"))
    }

    func testOnlyActuallyDeliveredTurnsCountAndOneAnswerCannotDiscuss() throws {
        var r = ask()
        r.append([post("a", "Old turn @all")])
        r.memberFinished("a")
        XCTAssertEqual(r.independentRound?.waiting, Set(names))
        _ = r.tick(ready: Set(names))
        r.append([post("b", "Check @all")], contextOnly: first)
        r.append([post("a", "First draft @b")])
        answer("a", in: &r)
        r.memberFinished("b")
        r.memberFinished("c")
        let held = try XCTUnwrap(r.independentRound)
        XCTAssertTrue(held.waiting.isEmpty)
        XCTAssertEqual(held.replies.map(\.index), [4])
        XCTAssertFalse(r.discuss(held.question, available: Set(names)))
        XCTAssertTrue(r.tick(ready: Set(names)).isEmpty)
    }

    func testMutedInFlightAnswerCannotStartANewExchange() {
        var r = ask()
        _ = r.tick(ready: Set(names))
        r.mute("b")
        r.append([post("user", "@a Another question")])
        answer("b", in: &r)
        XCTAssertFalse(r.hasPendingDelivery(for: "c"))
        XCTAssertEqual(r.repliesLeft(for: "b"), 3)
    }

    func testLongContextIsBoundedAndTheWholeQuestionSurvives() throws {
        let old = post("c", "Beginning " + String(repeating: "x", count: 32_000) + " End of prior evidence")
        let question = "> wrap it up\n\n" + String(repeating: "y", count: 26_000) + " End of question"
        var r = ChatRouter(members: names, budget: 3, history: [old], coalesce: 0)
        r.append([post("user", question)], independent: first)
        guard case .independent(_, let prompt, _)? = r.tick(ready: ["b"]).first else {
            return XCTFail("A blockquote must not trigger wrap-up")
        }
        XCTAssertTrue(prompt.contains("End of prior evidence"))
        XCTAssertFalse(prompt.contains("Beginning"))
        XCTAssertTrue(prompt.contains(question))
    }

    func testReopeningRestoresOnlyMatchingHeldAnswersAndNeverRedelivers() throws {
        var r = ask()
        _ = r.tick(ready: Set(names))
        answer("a", in: &r)
        answer("c", in: &r)
        var state = SessionAppState()
        state.independentRound = r.independentRound
        let saved = try JSONDecoder().decode(SessionAppState.self, from: JSONEncoder().encode(state))
        XCTAssertEqual(state, saved)
        let held = try XCTUnwrap(saved.independentRound)
        var reopened = ChatRouter(members: names, budget: 3, history: r.messages, independentRound: held)
        XCTAssertTrue(reopened.tick(ready: Set(names)).isEmpty)
        XCTAssertEqual(reopened.independentRound?.waiting, [])
        XCTAssertTrue(reopened.discuss(held.question, available: Set(names)))
        let turns = reopened.tick(ready: Set(names))
        XCTAssertEqual(turns.count, 2)
        for case .discussion(_, let text) in turns { XCTAssertTrue(text.contains("Choose a design.")) }
        XCTAssertTrue(reopened.tick(ready: Set(names)).isEmpty)
        var replaced = r.messages
        replaced[1].text = "Replaced answer with same ID"
        XCTAssertNil(held.restored(in: replaced))
        XCTAssertNil(held.restored(in: r.messages + [post("user", "Another question")]))
        XCTAssertNil(held.restored(in: []))
        XCTAssertNil(try JSONDecoder().decode(SessionAppState.self, from: Data("{}".utf8)).independentRound)
    }

    func testWrapUpTakesPrecedenceAndRegularQuestionsStillReact() {
        var r = ask("wrap it up")
        XCTAssertNil(r.independentRound)
        XCTAssertTrue(r.wrapping)
        for case .deliver(let name, let text) in r.tick(ready: Set(names)) {
            XCTAssertTrue(text.hasSuffix(Briefing.wrapNote))
            r.memberFinished(name)
        }
        r.append([post("user", "A new ordinary question")])
        _ = r.tick(ready: Set(names))
        for name in names {
            r.append([post(name, "First thought")])
            r.memberFinished(name)
        }
        XCTAssertEqual(r.tick(ready: Set(names)).count, names.count)
    }
}
