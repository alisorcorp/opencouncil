import XCTest
import CouncilCore
@testable import Council

final class GeminiPermissionTests: XCTestCase {
    /// Inspect the environment at the terminal boundary. The chat and verdict share
    /// a preference and inherited shell environment, but only the chat should opt in.
    @MainActor
    func testYOLOPreferenceIsLimitedToChat() async throws {
        let defaults = UserDefaults.standard
        let domain = UserDefaults.argumentDomain
        let saved = defaults.volatileDomain(forName: domain)
        var arguments = saved
        arguments[AppEnvironment.geminiYOLOKey] = true
        defaults.setVolatileDomain(arguments, forName: domain)
        defer { defaults.setVolatileDomain(saved, forName: domain) }
        XCTAssertTrue(defaults.bool(forKey: AppEnvironment.geminiYOLOKey))

        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let chatDir = root.appendingPathComponent("chat")
        let verdictDir = root.appendingPathComponent(".app")
        for dir in [chatDir, verdictDir] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        defer { try? FileManager.default.removeItem(at: root) }

        let stub = root.appendingPathComponent("node")
        try """
        #!/bin/sh
        printf '%s' "$COUNCIL_AGY_PERMISSIONS" > "$COUNCIL_CHAT/mode"
        exec /bin/cat >/dev/null
        """.write(to: stub, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: stub.path)
        let disabled = URL(fileURLWithPath: "/usr/bin/false")
        var tools = ToolLocations(agy: disabled, council: disabled)
        tools.agyBridge = stub
        let env = MemberLaunchEnvironment(tools: tools,
            baseEnvironment: ["PATH": root.path, "COUNCIL_AGY_PERMISSIONS": "yolo"], piExtension: nil, isFake: true)

        let created = MessageTime.format(Date())
        let config = ChatConfig(created: created, cwd: root.path, title: "Permissions",
                                members: ["gemini": .init(name: "gemini", backend: "agy")], order: ["gemini"])
        let run = RunConfig(created: created, questionPreview: "Which route?",
                            members: ["gemini": .init(name: "gemini")], order: ["gemini"],
                            moderator: .init(name: "gemini"), rounds: 1, anonymous: false)
        let chat = SessionRuntime(id: "chat", directory: chatDir, config: config)
        let verdict = VerdictRuntime(id: "verdict", run: VerdictRun(directory: root, config: run),
                                     sessionDirectory: verdictDir, sessionConfig: config)
        defer { chat.stop(); verdict.stop() }
        chat.start(environment: env)
        verdict.start(environment: env)
        func mode(_ dir: URL) -> String? {
            try? String(contentsOf: dir.appendingPathComponent("mode"), encoding: .utf8)
        }
        for _ in 0..<100 where (mode(chatDir) ?? "").isEmpty || (mode(verdictDir) ?? "").isEmpty {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(mode(chatDir), "yolo")
        XCTAssertEqual(mode(verdictDir), "ask")
    }
}
