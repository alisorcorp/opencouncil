import Darwin
import Foundation

/// A snapshot of what the reader selected, including the selected row. IDs can repeat or go
/// backwards, so the boundary is an index in the decoded bus, never a timestamp or a message ID.
public struct BranchPoint: Identifiable, Sendable {
    public let id = UUID()
    public let source: SessionSummary
    public let message: Message
    public var messageCount: Int { prefix.count }
    private let prefix: ArraySlice<Message>

    public init?(source: SessionSummary, messages: [Message], index: Int) {
        guard source.kind == .chat, messages.indices.contains(index) else { return nil }
        self.source = source
        self.message = messages[index]
        self.prefix = messages[...index]
    }

    public enum BranchError: Error, LocalizedError, Equatable {
        case emptyTitle, sourceChanged, rosterChanged

        public var errorDescription: String? {
            switch self {
            case .emptyTitle: return "Give this branch a name."
            case .sourceChanged: return "The original chat changed. Reopen it and choose the message again."
            case .rosterChanged: return "The available members changed. Reopen the branch sheet and choose again."
            }
        }
    }

    /// A saved member owns its handle, even if today's roster uses a different model for it.
    public func availableAdditions(in roster: CouncilConfig) -> [CouncilConfig.Member] {
        var taken = ChatSessionFactory.reserved
        for name in source.memberOrder + Array(source.memberLabels.keys) { taken.insert(name.lowercased()) }
        return roster.orderedMembers.filter { member in
            member.isAvailable && !member.name.isEmpty && taken.insert(member.name.lowercased()).inserted
        }
    }

    /// Publish a complete chat in a single rename. No runtime, locks, drafts, CLI sessions or
    /// read cursors from the parent carry over. Leave the CLI's shared current link untouched.
    @discardableResult
    public func create(title: String, in paths: CouncilPaths, adding selected: Set<String> = [],
                       now: Date = Date()) throws -> URL {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw BranchError.emptyTitle }
        // Directory enumeration can resolve a workspace link that the configured path retains.
        // Accept either route to the same chat, but reject a redirected session folder.
        let chats = paths.chats.resolvingSymlinksInPath()
        let parent = source.directory.resolvingSymlinksInPath()
        guard parent.deletingLastPathComponent().path == chats.path, parent.lastPathComponent == source.id
        else { throw BranchError.sourceChanged }
        var config = try ChatConfig.load(from: parent)
        guard MessageTime.parse(config.created) == source.created else { throw BranchError.sourceChanged }
        if !selected.isEmpty {
            let roster = try CouncilConfig.load(from: paths.configFile)
            let names = availableAdditions(in: roster).map(\.name).filter(selected.contains)
            guard names.count == selected.count, config.order == source.memberOrder,
                  Set(config.members.keys) == Set(source.memberLabels.keys) else { throw BranchError.rosterChanged }
            let factory = ChatSessionFactory(paths: paths, config: roster)
            let additions = factory.buildMembers(names, effort: config.effort ?? roster.chat.effort)
            try config.members.merge(additions) { _, _ in throw BranchError.rosterChanged }
            config.order.append(contentsOf: names)
        }
        let origin = try BranchOrigin(directory: parent, config: config, messageCount: messageCount)
        let history = try verifiedHistory(in: parent)
        let state = SessionAppState.load(from: parent)
        config.title = title
        config.created = MessageTime.format(now)
        config.cwd = state.cwdOverride ?? config.cwd
        config.budget = state.budget ?? config.budget
        config.resumed = nil
        for name in config.members.keys { config.members[name]?.agent = nil }

        let name = ChatSessionFactory.stamp(now) + "_" + ChatSessionFactory.slugify(title, 24)
        let destination = chats.appendingPathComponent(name, isDirectory: true)
        let staging = chats.appendingPathComponent(".branch-\(UUID().uuidString)", isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: staging) }
        for folder in ["inbox", "status"] {
            try fm.createDirectory(at: staging.appendingPathComponent(folder), withIntermediateDirectories: false)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(config).write(to: staging.appendingPathComponent("config.json"))
        try encoder.encode(origin).write(to: staging.appendingPathComponent(BranchOrigin.fileName))
        try history.write(to: Bus(directory: staging).logURL)
        let copied = Array(prefix)
        try Transcript.write(config: config, messages: copied, to: staging)
        // transcript.md changes as soon as anyone posts. Preserve the selected boundary for late arrivals.
        try fm.copyItem(at: staging.appendingPathComponent("transcript.md"),
                        to: staging.appendingPathComponent(BranchOrigin.historyFileName))
        try SessionAppState.update(in: staging) {
            $0.leanClaude = state.leanClaude
            $0.lastSeenId = copied.lazy.map(\.id).max()
            $0.bookmarks = state.bookmarks.filter { $0.matches(copied) }
            $0.greetings = state.greetings.filter { $0.resolve(in: copied) != nil }
        }
        if let checks = try? CrossCheck.load(from: parent) {
            let completed = checks.compactMap { $0.completed(in: copied) }
            if !completed.isEmpty { try CrossCheck.save(completed, to: staging) }
        }

        // An existence check followed by a move can race another window, even for an empty target.
        guard renamex_np(staging.path, destination.path, UInt32(RENAME_EXCL)) == 0 else {
            let code = errno
            if code == EEXIST { throw ChatSessionFactory.CreateError.directoryExists(destination) }
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        return destination
    }

    /// Use the same complete-line/repair rules as the live tail. Verify each visible record, then
    /// copy the original bytes so optional CLI fields, formatting and duplicate IDs survive exactly.
    /// New appends beyond the chosen row, including a partial last line, do not invalidate the choice.
    private func verifiedHistory(in parent: URL) throws -> Data {
        let data = try Data(contentsOf: Bus(directory: parent).logURL)
        var start = data.startIndex
        var index = prefix.startIndex
        while let end = data[start...].firstIndex(of: 0x0A) {
            defer { start = end + 1 }
            guard let message = Bus.record(data[start..<end]) else { continue }
            guard message == prefix[index] else { throw BranchError.sourceChanged }
            index += 1
            if index == prefix.endIndex { return data[...end] }
        }
        throw BranchError.sourceChanged
    }
}
