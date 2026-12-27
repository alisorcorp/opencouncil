import Foundation

/// Receives only this runtime's live hooks, after SessionRuntime's launch and
/// member checks. All state and I/O are confined to one utility queue, including
/// any last writes still pending when a stopped chat is opened again.
public final class UsageRecorder: @unchecked Sendable {
    public static let didChange = Notification.Name("CouncilChatUsageChanged")
    private static let queue = DispatchQueue(label: "council.usage", qos: .utility)
    private let directory: URL
    private let backends: [String: String]
    private var launches: [String: Launch] = [:]

    private final class Launch {
        var session: String?
        let resumed: Bool
        let root: URL
        var transcript: TranscriptUsage?
        var inTurn = false
        var lastStop: UUID?

        init(session: String?, resumed: Bool, root: URL) {
            self.session = session
            self.resumed = resumed
            self.root = root
        }
    }

    public init(directory: URL, config: ChatConfig) {
        self.directory = directory
        backends = config.members.compactMapValues(\.backend)
    }

    public func launched(member: String, plan: LaunchPlan) {
        guard backends[member] == plan.backend.rawValue else { return }
        let home = plan.environment["HOME"] ?? FileManager.default.homeDirectoryForCurrentUser.path
        let claude = plan.backend == .claude
        let base = claude ? plan.environment["CLAUDE_CONFIG_DIR"] ?? home + "/.claude"
                          : plan.environment["CODEX_HOME"] ?? home + "/.codex"
        let root = URL(fileURLWithPath: base).appendingPathComponent(claude ? "projects" : "sessions")
        let session = plan.sessionId, resumed = plan.isResume
        Self.queue.async { [self] in launches[member] = Launch(session: session, resumed: resumed, root: root) }
    }

    public func stop() {
        Self.queue.async { [self] in launches.removeAll() }
    }

    public func observe(_ raw: RawEvent) {
        let member = raw.member, backend = raw.backend, hook = raw.hook
        let usesACP = CouncilConfig.Backend(rawValue: backend)?.usesACP == true
        guard backends[member] == backend, usesACP || backend == "claude" || backend == "codex",
              ["SessionStart", "UserPromptSubmit", "Stop", "StopFailure", "Interrupt", "SessionEnd"].contains(hook),
              let session = raw.payload["session_id"]?.stringValue ?? raw.payload["thread_id"]?.stringValue,
              !session.isEmpty else { return }
        let path = raw.payload["transcript_path"]?.stringValue
        let continuing = ["resume", "fork"].contains(raw.payload["source"]?.stringValue ?? "")
        let acp: JSONValue? = usesACP && (hook == "Stop" || hook == "StopFailure") ? raw.payload : nil
        Self.queue.async { [self] in
            guard let launch = launches[member] else { return }
            if launch.session == nil && hook == "SessionStart" { launch.session = session }
            guard launch.session == session else { return }
            if launch.transcript == nil, !usesACP, let path {
                launch.transcript = TranscriptUsage(session: session, path: path, root: launch.root,
                                                    claude: backend == "claude", resumed: launch.resumed || continuing)
            }
            if hook == "UserPromptSubmit" {
                launch.inTurn = true
                launch.lastStop = nil
            }
            guard launch.inTurn, ["Stop", "StopFailure", "Interrupt", "SessionEnd"].contains(hook) else { return }
            launch.inTurn = false
            if let acp {
                update(member) { $0.recordACP(acp, session: session, resumed: launch.resumed) }
            } else if launch.transcript != nil {
                if let counts = launch.transcript?.read() { update(member) { $0.add(counts) } }
                // A CLI can flush its last record just after Stop. The same
                // cursor makes this pass idempotent. Never cross a relaunch.
                let stop = UUID()
                launch.lastStop = stop
                Self.queue.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                    guard let self, launches[member]?.lastStop == stop,
                          let counts = launches[member]?.transcript?.read() else { return }
                    update(member) { $0.add(counts) }
                }
            }
        }
    }

    private func update(_ member: String, _ change: (inout ChatUsage.Member) -> Void) {
        var usage = ChatUsage.load(from: directory)
        let before = usage.members[member] ?? ChatUsage.Member()
        var after = before
        change(&after)
        guard before != after else { return }
        usage.members[member] = after
        do {
            try JSONEncoder().encode(usage).write(to: directory.appendingPathComponent(ChatUsage.fileName),
                                                  options: .atomic)
            DispatchQueue.main.async { [directory] in
                NotificationCenter.default.post(name: Self.didChange, object: directory)
            }
        } catch {
            // Accounting must not prevent delivery or add a message to the bus.
        }
    }

    public static func snapshot(from directory: URL) async -> ChatUsage {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: ChatUsage.load(from: directory)) }
        }
    }
}
