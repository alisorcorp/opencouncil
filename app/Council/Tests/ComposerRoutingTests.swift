import XCTest
import CouncilCore
@testable import Council

final class ComposerRoutingTests: XCTestCase {
    @MainActor
    private func chat() throws -> SessionViewModel {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let roster = ["claude", "codex", "deepseek"]
        let config = ChatConfig(created: MessageTime.format(Date()), cwd: directory.path, title: "Routing",
                                members: ["claude": .init(backend: "claude"), "codex": .init(backend: "codex"),
                                          "deepseek": .init(backend: "pi")], order: roster)
        try JSONEncoder().encode(config).write(to: directory.appending(path: "config.json"))
        let vm = SessionViewModel(summary: try XCTUnwrap(SessionStore.chatSummary(directory: directory)))
        vm.open()
        return vm
    }

    @MainActor
    func testUnknownAndAddressOnlyDraftsCannotStartOrWriteToTheChat() throws {
        let vm = try chat()
        defer { vm.close() }
        vm.askIndependently = true
        vm.quotedPassage = "Hey @all"
        vm.draft = "@codxe, check this"
        XCTAssertEqual(vm.routing(for: vm.draft).suggestedMember, "codex")
        XCTAssertFalse(vm.send(vm.draft, quoting: vm.quotedPassage))
        XCTAssertEqual(vm.draft, "@codxe, check this")
        XCTAssertEqual(vm.quotedPassage, "Hey @all")
        XCTAssertTrue(vm.askIndependently)
        vm.askIndependently = false
        for text in ["@codxe, check this", "@codex @unknown compare", "@user hello", "@codex",
                     "@all, @dsh!", "@codex\n@claude  ", "@dsh?"] {
            XCTAssertFalse(vm.send(text), text)
        }
        XCTAssertTrue(try Bus(directory: vm.summary.directory).readAll().isEmpty)
    }

    @MainActor
    func testPreviewAndSavedRecipientsAgreeForCodeAndLongQuotes() throws {
        let vm = try chat()
        defer { vm.close() }
        let drafts = [
            "Use `\"` here. @codex, check `\"` there?",
            "How do I type a backtick (`)? @codex, please check.",
            "How do I type a backtick (`)?\n\n@codex, can you check `foo`?",
            "- Use `foo\n- @codex and `bar`",
            "Use `foo\n1. @codex bar`",
            "Use `foo\n2. @all bar` @codex, check this.",
            "“" + String(repeating: "x", count: 50_000) + " @all” @codex, check this.",
        ]
        for text in drafts {
            XCTAssertEqual(vm.routing(for: text).recipients, ["codex"])
            XCTAssertTrue(vm.send(text))
        }
        let posts = try Bus(directory: vm.summary.directory).readAll()
        XCTAssertEqual(posts.map(\.text), drafts)
        XCTAssertEqual(posts.map(\.to), Array(repeating: ["codex"], count: drafts.count))
    }

    @MainActor
    func testIndentationHasTheSameMeaningInThePreviewAndThePost() throws {
        let vm = try chat()
        defer { vm.close() }
        let drafts = [
            "    @all\n@codex please check.",
            "@codex please check.\n\n    @all",
            "@codex, check this sample\n- ~~~text\n      ~~~\n  @all\n  ~~~",
            "Check this sample\n    ~~~text\n@codex, thoughts?",
        ]
        for text in drafts {
            XCTAssertEqual(vm.routing(for: text).recipients, ["codex"])
            XCTAssertTrue(vm.send(text))
        }
        let posts = try Bus(directory: vm.summary.directory).readAll()
        XCTAssertEqual(posts.map(\.text), drafts)
        XCTAssertEqual(posts.map(\.to), Array(repeating: ["codex"], count: drafts.count))
    }

    @MainActor
    func testAnIntentionalHandleRequiresConfirmationOfTheCurrentAudience() throws {
        let vm = try chat()
        defer { vm.close() }
        let message = "Tell me about @alice"
        let route = vm.routing(for: message)
        XCTAssertFalse(vm.send(message))
        vm.setMuted("codex", true)
        XCTAssertFalse(vm.send(message, confirmedRecipients: route.recipients))
        XCTAssertTrue(vm.send(message, confirmedRecipients: ["claude", "deepseek"]))
        let direct = "@codex ask @alice about this"
        vm.setMuted("codex", false)
        XCTAssertTrue(vm.send(direct, confirmedRecipients: ["codex"]))
        let posts = try Bus(directory: vm.summary.directory).readAll()
        XCTAssertEqual(posts.map(\.text), [message, direct])
        XCTAssertEqual(posts.last?.to, ["codex"])
    }

    @MainActor
    func testMutedMembersAndTheAliasMatchWhatTheBusReceives() throws {
        let vm = try chat()
        defer { vm.close() }
        vm.draft = "@DsH @codex, compare"
        XCTAssertTrue(vm.canAskIndependently)
        vm.setMuted("codex", true)
        XCTAssertFalse(vm.canAskIndependently)
        let route = vm.routing(for: vm.draft)
        XCTAssertEqual(route.starting, ["claude", "codex", "deepseek"])
        XCTAssertEqual(route.recipients, ["deepseek"])
        XCTAssertEqual(route.muted, ["codex"])
        XCTAssertFalse(vm.send("@codex, compare"))
        XCTAssertTrue(vm.send(vm.draft, quoting: "What about @all?"))
        let post = try XCTUnwrap(Bus(directory: vm.summary.directory).readAll().last)
        XCTAssertEqual(post.to, ["deepseek", "codex"])
        XCTAssertEqual(post.text, "> What about @all?\n\n" + vm.draft)
        vm.setMuted("deepseek", true)
        vm.setMuted("claude", true)
        XCTAssertFalse(vm.send("Anyone?"))
        XCTAssertEqual(vm.routing(for: "/budget 5").command, .budget(5))
        XCTAssertNil(vm.routing(for: "/budget 5").problem(independently: true))
    }

    @MainActor
    func testPickerAndTranscriptKeepAliasAndAvoidCollisions() throws {
        let vm = try chat()
        defer { vm.close() }
        var agents = vm.agents
        XCTAssertEqual(MentionChoice.matches("dsh", in: agents).map(\.agent.name), ["deepseek"])
        XCTAssertEqual(MentionChoice.matches("ds", in: agents).map(\.handle), ["dsh"])
        let text = "@DsH, see `try @dsh`\n> @dsh"
        XCTAssertEqual(MentionMarkup.apply(to: text, members: agents.map(\.name)),
                       "**[@DsH](council://deepseek)**, see `try @dsh`\n> @dsh")
        agents.append(AgentInfo(name: "dsh", label: "Other", effort: nil, backend: "codex", colorIndex: 3))
        XCTAssertEqual(MentionChoice.matches("dsh", in: agents).map(\.agent.name), ["dsh"])
        agents.insert(AgentInfo(name: "dsh-dev", label: "DSH 2", effort: nil, backend: "codex", colorIndex: 4), at: 0)
        XCTAssertEqual(MentionChoice.matches("dsh", in: agents).first?.agent.name, "dsh")
        XCTAssertEqual(MentionMarkup.apply(to: "@DSH", members: agents.map(\.name)), "**[@DSH](council://dsh)**")
    }
}
