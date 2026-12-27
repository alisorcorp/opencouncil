import XCTest
@testable import CouncilCore

final class AntigravityTests: XCTestCase {
    private let model = "gemini-4-neon-xhigh"
    private let provider = "google-ai-pro"
    private let roster = ["claude", "codex", "deepseek", "gemini"]

    func testNeonIsPinnedInChatAndVerdictAndOldPiSessionsKeepTheirRoute() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let config = try CouncilConfig.load(from: root.appendingPathComponent("council.toml"))
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let paths = CouncilPaths(root: scratch)
        XCTAssertEqual(config.memberOrder.filter(roster.contains), roster)
        XCTAssertEqual(config.members["gemini"]?.backend, .agy)
        XCTAssertFalse(CouncilConfig.Backend.agy.isCLIBackend)
        let factory = ChatSessionFactory(paths: paths, config: config)
        for effort in ["medium", "xhigh", "max"] {
            let members = factory.buildMembers(roster, effort: effort)
            let neon = try XCTUnwrap(members["gemini"])
            XCTAssertEqual(neon.label, "Gemini Neon")
            XCTAssertEqual(neon.model, model)
            XCTAssertEqual(neon.provider, provider)
            XCTAssertEqual(neon.chatArgs, [])
            XCTAssertEqual(members["deepseek"]?.backend, "dsh")
        }
        let runs = RunFactory(paths: paths, config: config)
        let run = try runs.create(question: "Choose a site", members: roster, moderator: "gemini")
        let session = try runs.prepareSessions(in: run, cwd: scratch)
        let saved = try ChatConfig.load(from: session)
        XCTAssertEqual(saved.members["gemini"]?.model, model)
        XCTAssertEqual(saved.members["gemini"]?.provider, provider)
        XCTAssertEqual(saved.members["gemini"]?.terminalBackend, .agy)
        XCTAssertEqual(saved.order, roster)
        let old = ChatConfig.Member(name: "gemini", backend: "pi", model: "google/gemini-3.8-flash",
                                    provider: "openrouter", chatArgs: ["--no-session"])
        let spec = try XCTUnwrap(MemberLaunchSpec(name: "gemini", member: old))
        XCTAssertEqual(spec.backend, .pi)
        XCTAssertEqual(spec.model, old.model)
        XCTAssertFalse(spec.backend.usesACP)
    }

    func testLocalSubscriptionLaunchAndResumeDoNotInheritSDKBillingOrUserArguments() throws {
        let tool = URL(fileURLWithPath: "/usr/local/bin/agy")
        let bridge = URL(fileURLWithPath: "/app/agy-council.mjs")
        let session = URL(fileURLWithPath: "/test chat")
        let member = MemberLaunchSpec(name: "gemini", backend: .agy, chatArgs: ["--dangerously-skip-permissions"],
                                      model: model, provider: provider)
        let keys = ["GOOGLE_API_KEY", "GEMINI_API_KEY", "AGY_ADC_AUTH", "GOOGLE_CLOUD_PROJECT",
                    "GOOGLE_GENAI_USE_VERTEXAI", "GOOGLE_APPLICATION_CREDENTIALS", "GOOGLE_CLOUD_LOCATION"]
        let env = Dictionary(uniqueKeysWithValues: keys.map { ($0, "test") })
        var ctx = LaunchContext(sessionDir: session, cwd: session, baseEnvironment: env, tools: ToolLocations())
        XCTAssertThrowsError(try LaunchPlanner.plan(member: member, context: ctx)) {
            XCTAssertEqual($0 as? LaunchError, .toolMissing(.agy))
        }
        ctx.tools.agy = tool
        XCTAssertThrowsError(try LaunchPlanner.plan(member: member, context: ctx)) {
            XCTAssertEqual($0 as? LaunchError, .missingAntigravityBridge)
        }
        ctx.tools.agyBridge = bridge
        let plan = try LaunchPlanner.plan(member: member, context: ctx)
        XCTAssertTrue(plan.usesACP)
        XCTAssertEqual(plan.arguments, ["node", bridge.path, tool.path, "council", provider, model])
        XCTAssertTrue(keys.allSatisfy { plan.environment[$0] == nil })
        XCTAssertEqual(plan.environment["COUNCIL_AS"], "gemini")
        XCTAssertNil(plan.environment["DSH_PERMISSION_MODE"])
        ctx.resumeSessionId = "old-id"
        let resumed = try LaunchPlanner.plan(member: member, context: ctx)
        XCTAssertEqual(resumed.arguments, plan.arguments + ["--resume", "old-id"])
        let fake = URL(fileURLWithPath: "/fake-member.py")
        ctx.tools.redirectTerminalBackends(to: fake)
        let redirected = try LaunchPlanner.plan(member: member, context: ctx)
        XCTAssertEqual(redirected.executable, fake)
        XCTAssertFalse(redirected.usesACP)
        XCTAssertEqual(redirected.arguments, ["--resume", "old-id"])
    }

    func testGeminiDirectReplyPromptsNeverNameTheDeepSeekPlugin() throws {
        let source = Message(id: 1, ts: "", sender: "claude", text: "Please verify this.")
        let check = CrossCheck(source: ChatAnchor(index: 0, message: source), claim: source.text,
                               reviewer: "gemini", method: .web)
        let briefing = Briefing.briefing(name: "gemini", members: roster, cwd: "/tmp", backend: .agy, writer: "codex")
        XCTAssertTrue(briefing.contains("read-only reviewer"))
        XCTAssertTrue(briefing.contains("@deepseek"))
        for prompt in [briefing, try check.prompt(messages: [source], backend: .agy)] {
            XCTAssertFalse(prompt.contains("mcp__web__web_search"))
            XCTAssertFalse(prompt.contains("council post --as"))
            XCTAssertTrue(prompt.contains("web search"))
            XCTAssertTrue(prompt.contains("Council posts your final answer automatically"))
        }
        let raw = RawEvent(ts: "", member: "gemini", backend: "agy", hook: "PermissionRequest",
                           payload: .object(["tool_name": .string("shell")]))
        XCTAssertEqual(EventNormalizer.normalize(raw), [.blocked(reason: "permission requested for shell")])
    }
}
