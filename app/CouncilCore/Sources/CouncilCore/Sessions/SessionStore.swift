import Foundation

public enum SessionKind: String, Sendable, Codable, CaseIterable {
    case chat, verdict
}

/// One row of the Sessions list.
public struct SessionSummary: Sendable, Equatable, Identifiable, Hashable {
    public let id: String            // directory name
    public let directory: URL
    public let kind: SessionKind
    public let title: String
    public let created: Date?
    public let lastActivity: Date?
    public let memberOrder: [String]
    public let memberLabels: [String: String]
    public let messageCount: Int     // chat: messages in chat.jsonl; verdict: 0
    public let score: Int?           // verdict: consensus score when verdict.md exists
    public let hasVerdict: Bool
    public let cwd: String?

    public var displayTitle: String { title.isEmpty ? id : title }

    public func hash(into hasher: inout Hasher) { hasher.combine(id) }
    public static func == (a: SessionSummary, b: SessionSummary) -> Bool {
        a.id == b.id && a.lastActivity == b.lastActivity && a.messageCount == b.messageCount && a.score == b.score && a.title == b.title
    }
}

/// Enumerates `chats/` and `runs/`. Read-only; the CLI keeps creating directories in the same layout (R20).
public struct SessionStore: Sendable {
    public let paths: CouncilPaths

    public init(paths: CouncilPaths) { self.paths = paths }

    /// Every session, newest activity first. Directories without a readable config.json are skipped.
    public func scan(fileManager: FileManager = .default) -> [SessionSummary] {
        scan(fileManager: fileManager) { Self.chatSummary(directory: $0, fileManager: fileManager) }
    }

    /// Keep one small entry per chat between sidebar polls, never the messages themselves.
    public struct SidebarSnapshot: Sendable {
        public fileprivate(set) var sessions: [SessionSummary] = []
        public fileprivate(set) var unread: [String: Int] = [:]
        fileprivate var logs: [URL: LogSummary] = [:]
    }

    fileprivate struct LogSummary: Sendable {
        let stamp: LogStamp
        let lastSeen: Int64?
        let count: Int
        let lastDate: Date?
        let unread: Int
    }

    /// Include replacement and in-place changes even if a sync preserves file size and modification time.
    struct LogStamp: Equatable, Sendable {
        let device: dev_t
        let inode: ino_t
        let size: off_t
        let modified, modifiedNanos, changed, changedNanos: Int

        init?(_ url: URL) {
            var info = stat()
            guard stat(url.path, &info) == 0 else { return nil }
            device = info.st_dev
            inode = info.st_ino
            size = info.st_size
            modified = info.st_mtimespec.tv_sec
            modifiedNanos = info.st_mtimespec.tv_nsec
            changed = info.st_ctimespec.tv_sec
            changedNanos = info.st_ctimespec.tv_nsec
        }
    }

    /// Config and read position can change independently of the transcript. Refresh both, and derive
    /// the message count, activity date and unread badge from the same read of each changed log.
    public func scanSidebar(previous: SidebarSnapshot? = nil) -> SidebarSnapshot {
        scanSidebar(previous: previous) { try $0.readAll() }
    }

    func scanSidebar(previous: SidebarSnapshot?, readLog: (Bus) throws -> [Message]) -> SidebarSnapshot {
        var result = SidebarSnapshot()
        result.sessions = scan(fileManager: .default) { directory in
            guard let cfg = try? ChatConfig.load(from: directory) else { return nil }
            let state = SessionAppState.load(from: directory)
            let bus = Bus(directory: directory)
            // Stamp before reading so a concurrent append will invalidate this entry on the next scan.
            let stamp = LogStamp(bus.logURL)
            let id = directory.lastPathComponent
            if let cached = previous?.logs[directory], cached.stamp == stamp, cached.lastSeen == state.lastSeenId {
                result.logs[directory] = cached
                result.unread[id] = cached.unread
                return Self.chatSummary(directory: directory, cfg: cfg, count: cached.count, lastDate: cached.lastDate)
            }
            let messages = try? readLog(bus)
            let count = messages?.count ?? 0
            let lastDate = messages?.last?.date
            let unread = state.unreadCount(in: messages ?? [])
            result.unread[id] = unread
            if let stamp, messages != nil {
                result.logs[directory] = LogSummary(stamp: stamp, lastSeen: state.lastSeenId, count: count,
                                                    lastDate: lastDate, unread: unread)
            }
            return Self.chatSummary(directory: directory, cfg: cfg, count: count, lastDate: lastDate)
        }
        return result
    }

    private func scan(fileManager: FileManager, chat: (URL) -> SessionSummary?) -> [SessionSummary] {
        var out: [SessionSummary] = []
        for dir in subdirectories(of: paths.chats, fileManager: fileManager) {
            if let s = chat(dir) { out.append(s) }
        }
        for dir in subdirectories(of: paths.runs, fileManager: fileManager) {
            if let s = Self.runSummary(directory: dir, fileManager: fileManager) { out.append(s) }
        }
        return out.sorted { ($0.lastActivity ?? .distantPast) > ($1.lastActivity ?? .distantPast) }
    }

    private func subdirectories(of url: URL, fileManager: FileManager) -> [URL] {
        guard let items = try? fileManager.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey],
                                                               options: [.skipsHiddenFiles]) else { return [] }
        return items.filter { item in
            // Skip the CLI's `chats/current` symlink and anything that is not a real directory.
            guard let values = try? item.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else { return false }
            return values.isDirectory == true && values.isSymbolicLink != true
        }
    }

    public static func chatSummary(directory: URL, fileManager: FileManager = .default) -> SessionSummary? {
        guard let cfg = try? ChatConfig.load(from: directory) else { return nil }
        let messages = (try? Bus(directory: directory).readAll()) ?? []
        return chatSummary(directory: directory, cfg: cfg, count: messages.count, lastDate: messages.last?.date)
    }

    private static func chatSummary(directory: URL, cfg: ChatConfig, count: Int, lastDate: Date?) -> SessionSummary {
        let created = MessageTime.parse(cfg.created)
        // A branch may be newer than every entry in its inherited history. Ignore filesystem mtimes.
        let last = [created, lastDate].compactMap { $0 }.max()
        var labels: [String: String] = [:]
        for (name, m) in cfg.members { labels[name] = ChatConfig.splitEffortSuffix(m.label ?? name).label }
        return SessionSummary(id: directory.lastPathComponent, directory: directory, kind: .chat,
                              title: cfg.title ?? titleFromDirectoryName(directory.lastPathComponent),
                              created: created, lastActivity: last, memberOrder: cfg.order, memberLabels: labels,
                              messageCount: count, score: nil, hasVerdict: false, cwd: cfg.cwd)
    }

    public static func runSummary(directory: URL, fileManager: FileManager = .default) -> SessionSummary? {
        guard let cfg = try? RunConfig.load(from: directory) else { return nil }
        let created = MessageTime.parse(cfg.created)
        let verdictURL = directory.appendingPathComponent("verdict.md")
        let verdict = try? String(contentsOf: verdictURL, encoding: .utf8)
        // A redo inherits the timestamps of its source answers, which can be months older.
        let last = cfg.verdictSource == nil ? (cfg.latestFinished(in: directory) ?? created) : created
        let title = cfg.verdictSource == nil ? cfg.questionPreview : "Redo · " + cfg.questionPreview
        var labels: [String: String] = [:]
        for (name, m) in cfg.members { labels[name] = m.label ?? name }
        return SessionSummary(id: directory.lastPathComponent, directory: directory, kind: .verdict,
                              title: title, created: created, lastActivity: last,
                              memberOrder: cfg.order, memberLabels: labels, messageCount: 0,
                              score: verdict.flatMap(ConsensusScore.parse), hasVerdict: verdict != nil, cwd: nil)
    }

    /// `2026-09-10_113600_nfl` → `nfl` (older chats may predate the `title` field).
    static func titleFromDirectoryName(_ name: String) -> String {
        let parts = name.split(separator: "_", maxSplits: 2, omittingEmptySubsequences: false)
        return parts.count == 3 ? String(parts[2]) : name
    }
}
