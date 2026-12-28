import Foundation

/// The shared config.json created once for each chat. Mutable app state lives in app.json.
public struct ChatConfig: Codable, Sendable, Equatable {
    public enum Role: Sendable, Equatable {
        case writer, reviewer

        public var label: String { self == .writer ? "Writer" : "Reviewer" }
    }

    public struct Member: Codable, Sendable, Equatable {
        public var name: String?
        public var backend: String?
        public var label: String?
        public var model: String?
        public var provider: String?
        public var chatArgs: [String]?
        public var chatKind: String?
        public var agent: String?

        public var terminalBackend: CouncilConfig.Backend? { backend.flatMap(CouncilConfig.Backend.init(rawValue:)) }

        enum CodingKeys: String, CodingKey {
            case name, backend, label, model, provider, agent
            case chatArgs = "chat_args"
            case chatKind = "chat_kind"
        }

        public init(name: String? = nil, backend: String? = nil, label: String? = nil, model: String? = nil,
                    provider: String? = nil, chatArgs: [String]? = nil, chatKind: String? = nil, agent: String? = nil) {
            self.name = name; self.backend = backend; self.label = label; self.model = model
            self.provider = provider; self.chatArgs = chatArgs; self.chatKind = chatKind; self.agent = agent
        }
    }

    public var created: String
    public var cwd: String
    public var title: String?
    public var members: [String: Member]
    public var order: [String]
    public var budget: Int?
    public var effort: String?
    public var resumed: [String]?
    /// App-only. A missing key preserves the original per-member permissions of existing chats.
    public var writer: String?

    public init(created: String, cwd: String, title: String?, members: [String: Member], order: [String],
                budget: Int? = 20, effort: String? = "medium", resumed: [String]? = nil, writer: String? = nil) {
        self.created = created; self.cwd = cwd; self.title = title; self.members = members
        self.order = order; self.budget = budget; self.effort = effort; self.resumed = resumed
        self.writer = writer
    }

    public func role(for name: String) -> Role? {
        guard let writer, members[name] != nil else { return nil }
        return name == writer ? .writer : .reviewer
    }

    public var canChooseLeanClaude: Bool {
        order.contains { name in
            LaunchPlanner.canChooseLeanClaude(for: name, backend: members[name]?.backend,
                                              chatArgs: members[name]?.chatArgs, writer: writer)
        }
    }

    public static func load(from directory: URL) throws -> ChatConfig {
        let data = try Data(contentsOf: directory.appendingPathComponent("config.json"))
        var chat = try JSONDecoder().decode(ChatConfig.self, from: data)
        for (name, member) in chat.members where member.backend == "dsh" {
            chat.members[name]?.label = CouncilConfig.displayLabel(member.label, backend: member.backend)
        }
        return chat
    }

    /// Older chats carried the stock Astra label even when Codex chose its own model.
    /// Upgrade that preset for the Mac chat only. Keep the saved record and custom models intact.
    public func usingCurrentAstra() -> ChatConfig {
        guard var codex = members["codex"], codex.backend == "codex",
              let label = codex.label, Self.splitEffortSuffix(label).label == "Codex GPT-6 Astra",
              ["", "gpt-6-astra", "gpt-6.3-astra"].contains(codex.model ?? ""),
              MemberLaunchSpec.codexModel(in: codex.chatArgs ?? []) == nil else { return self }
        codex.model = "gpt-6.3-astra"
        codex.label = label.replacingOccurrences(of: "GPT-6 Astra", with: "GPT-6.3 Astra")
        var updated = self
        updated.members["codex"] = codex
        return updated
    }

    /// Display name for a sender, like `Bus.label` in chat.py: "you" for the user, the member label, else the name.
    public func label(for sender: String) -> String {
        if sender == Message.userSender { return "you" }
        return members[sender]?.label ?? sender
    }

    /// chat.py appends ` · <effort>` to labels at chat creation; the app shows the plain label and keeps the suffix as detail.
    public static func splitEffortSuffix(_ label: String) -> (label: String, effort: String?) {
        guard let r = label.range(of: " · ", options: .backwards) else { return (label, nil) }
        let suffix = String(label[r.upperBound...])
        let known = ["low", "medium", "high", "xhigh", "max", "minimal", "default"]
        return known.contains(suffix) ? (String(label[..<r.lowerBound]), suffix) : (label, nil)
    }
}
