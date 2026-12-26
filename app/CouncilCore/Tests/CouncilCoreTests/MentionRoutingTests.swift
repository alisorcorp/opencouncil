import XCTest
@testable import CouncilCore

final class MentionRoutingTests: XCTestCase {
    private let roster = ["claude", "codex", "deepseek"]

    func testSameRecipientsAsCouncilPost() throws {
        struct Example: Decodable {
            let text: String
            let members: [String]?
            let to: [String]
        }
        let data = try Data(contentsOf: Fixtures.root.appendingPathComponent("mentions.json"))
        for example in try JSONDecoder().decode([Example].self, from: data) {
            for newline in ["\n", "\r\n"] {
                let text = example.text.replacingOccurrences(of: "\n", with: newline)
                XCTAssertEqual(Mentions.extract(from: text, members: example.members ?? roster), example.to, text)
            }
        }
    }

    func testAliasKeepsTheOriginalPostAndDeduplicatesAddresses() throws {
        let dir = try Fixtures.tempDir("alias")
        defer { try? FileManager.default.removeItem(at: dir) }
        let bus = Bus(directory: dir)
        let text = "@DsH, @deepseek and @CODEX, double-check this."
        let message = try bus.append(sender: "user", text: text, members: roster)
        XCTAssertEqual(message.text, text)
        XCTAssertEqual(message.to, ["deepseek", "codex"])
        XCTAssertEqual(try bus.readAll(), [message])
        XCTAssertEqual(Mentions.extract(from: "@DsH", members: ["DeepSeek"]), ["DeepSeek"])
        XCTAssertEqual(Mentions.extract(from: "@DsH", members: roster + ["DSH"]), ["DSH"])
        XCTAssertNil(Mentions.resolve("dsh", members: ["claude", "codex"]))
        XCTAssertEqual(Mentions.extract(from: "@dsh @all @everyone", members: roster),
                       ["deepseek", "claude", "codex"])
    }

    func testOnlyProseCanAddressMembers() {
        let text = """
        📬 @codex, ask me@claude.com or look up https://site/@deepseek
        He wrote “please @dsh” and she replied "hey @all".
        Don't count 'ask @claude' or ‘hello @dsh’ either.
        > Should @dsh and @all weigh in?
          >> @claude
        Try `echo @dsh` or `` echo ` @all ` ``, and install @org/package
           ````sh
        ```
        a @claude
        ````
        ~~~
        @all
        ~~~
        @codxe, hello!
        """
        let parsed = Mentions(in: text, members: roster)
        XCTAssertEqual(parsed.tokens.map { String(text[$0.range]) }, ["@codex", "@codxe"])
        XCTAssertNil(parsed.tokens.last?.target)
        XCTAssertEqual(parsed.to, ["codex"])
        XCTAssertEqual(Mentions.extract(from: text.replacingOccurrences(of: "\n", with: "\r\n"),
                                        members: roster), ["codex"])
    }

    func testAppCanRouteAPythonPostedAliasWithoutBroadeningOtherPosts() {
        func recipients(_ text: String, to: [String] = [], fullRoster: [String]? = nil) -> [String] {
            var router = ChatRouter(members: roster, budget: 2, mentionRoster: fullRoster)
            router.append([Message(id: 1, ts: "", sender: "claude", text: text, to: to)])
            return roster.filter { router.hasPendingDelivery(for: $0) }
        }
        XCTAssertEqual(recipients("Thoughts, @DsH?"), ["deepseek"])
        XCTAssertEqual(recipients("@dsh and @codex", to: ["codex"]), ["codex"])
        XCTAssertEqual(recipients("@dsh", fullRoster: roster + ["dsh"]), [])
        XCTAssertEqual(recipients("@dsh", to: ["user"]), [])
        XCTAssertEqual(recipients("Try `ping @dsh` or a@dsh.com\n> @dsh"), [])
    }
}
