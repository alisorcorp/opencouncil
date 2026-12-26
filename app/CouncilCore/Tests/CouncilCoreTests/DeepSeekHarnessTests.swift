import XCTest
@testable import CouncilCore

final class DeepSeekHarnessTests: XCTestCase {
    private let model = "~deepseek/deepseek-flash-latest"

    func testAppRosterAndSessionUseHarnessWithoutChangingSavedBackends() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let config = try CouncilConfig.load(from: root.appendingPathComponent("council.toml"))
        XCTAssertNil(config.members["kimi"])
        XCTAssertEqual(config.memberOrder.filter { $0 == "deepseek" }.count, 1)
        let names = config.proposedMembers(["claude", "codex", "kimi", "deepseek"])
        XCTAssertEqual(names, ["claude", "codex", "deepseek"])
        let factory = ChatSessionFactory(paths: CouncilPaths(root: root), config: config)
        let member = try XCTUnwrap(factory.buildMembers(names, effort: "xhigh")["deepseek"])
        XCTAssertEqual(member.backend, "dsh")
        XCTAssertEqual(member.provider, "openrouter")
        XCTAssertEqual(member.model, model)
        XCTAssertEqual(member.chatArgs, [])
        XCTAssertFalse(CouncilConfig.Backend.dsh.isCLIBackend)
        for (name, backend) in [("kimi", "kimi"), ("deepseek", "pi")] {
            let saved = ChatConfig.Member(backend: backend)
            XCTAssertEqual(MemberLaunchSpec(name: name, member: saved)?.backend.rawValue, backend)
        }
    }

    func testLaunchAndResumeRequireTheBridgeAndRespectFakeMode() throws {
        let member = MemberLaunchSpec(name: "deepseek", backend: .dsh, chatArgs: [], model: model, provider: "openrouter")
        let dir = URL(fileURLWithPath: "/test chat")
        var ctx = LaunchContext(sessionDir: dir, cwd: dir, baseEnvironment: [:], tools: ToolLocations())
        XCTAssertThrowsError(try LaunchPlanner.plan(member: member, context: ctx)) {
            XCTAssertEqual($0 as? LaunchError, .toolMissing(.dsh))
        }
        ctx.tools.dsh = URL(fileURLWithPath: "/opt/bin/dsh")
        XCTAssertThrowsError(try LaunchPlanner.plan(member: member, context: ctx)) {
            XCTAssertEqual($0 as? LaunchError, .missingHarnessBridge)
        }
        ctx.tools.dshBridge = URL(fileURLWithPath: "/app/dsh-council.mjs")
        let plan = try LaunchPlanner.plan(member: member, context: ctx)
        XCTAssertEqual(plan.arguments, ["node", "/app/dsh-council.mjs", "/opt/bin/dsh", "council", "openrouter", model])
        XCTAssertEqual(plan.environment["DSH_PERMISSION_MODE"], "workspace-write")
        XCTAssertEqual(plan.environment["COUNCIL_AS"], "deepseek")
        XCTAssertNil(plan.sessionId)
        XCTAssertTrue(plan.usesACP)
        ctx.resumeSessionId = "existing-id"
        let resumed = try LaunchPlanner.plan(member: member, context: ctx)
        XCTAssertEqual(resumed.arguments.suffix(2), ["--resume", "existing-id"])
        let fake = URL(fileURLWithPath: "/fake-member.py")
        ctx.tools.redirectTerminalBackends(to: fake)
        let redirected = try LaunchPlanner.plan(member: member, context: ctx)
        XCTAssertEqual(redirected.executable, fake)
        XCTAssertFalse(redirected.usesACP)
        XCTAssertEqual(redirected.arguments, ["--resume", "existing-id"])
    }

    func testRouterUsesDirectRepliesOnlyForProtocolMembers() throws {
        var router = ChatRouter(members: ["claude", "deepseek"], budget: 3, coalesce: 0)
        router.directReplyMembers = ["deepseek"]
        router.append([Message(id: 1, ts: "", sender: "user", text: "What's new?")])
        let effects = router.tick(ready: ["claude", "deepseek"])
        XCTAssertEqual(effects.count, 2)
        for effect in effects {
            guard case let .deliver(member, text) = effect else { return XCTFail("unexpected effect") }
            XCTAssertTrue(text.contains("What's new?"))
            XCTAssertEqual(text.contains("council post --as"), member == "claude")
        }
        let hello = Briefing.briefing(name: "deepseek", members: ["claude", "deepseek"], cwd: "/tmp", directReply: true)
        XCTAssertTrue(hello.contains("mcp__web__web_search"))
        XCTAssertTrue(Briefing.reaction(name: "deepseek", messages: [], directReply: true).contains("[NO_REPLY]"))
        let prompt = VerdictPrompts.memberPaste(name: "deepseek", round: 1, rounds: 1, length: "short",
                                               question: "Explain council post --as abc", peerAnswers: [], ownPrevious: nil)
        let direct = VerdictPrompts.directReply(prompt, name: "deepseek")
        XCTAssertTrue(direct.contains("Explain council post --as abc"))
        XCTAssertFalse(direct.contains("council post --as deepseek"))
    }

    func testSearchAndApprovalEvents() {
        func events(_ hook: String, _ tool: String) -> [MemberEvent] {
            EventNormalizer.normalize(RawEvent(ts: "", member: "deepseek", backend: "dsh", hook: hook,
                                               payload: .object(["tool_name": .string(tool)])))
        }
        let name = "mcp__web__web_search"
        XCTAssertEqual(events("PreToolUse", name), [.toolStarted(tool: name, activity: "browsing the web")])
        XCTAssertEqual(events("PostToolUse", name), [.toolEnded(tool: name, failed: false)])
        XCTAssertEqual(events("PermissionRequest", "shell"), [.blocked(reason: "permission requested for shell")])
    }
}
