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
        case emptyTitle, sourceChanged

        public var errorDescription: String? {
            switch self {
            case .emptyTitle: return "Give this branch a name."
            case .sourceChanged: return "The original chat changed. Reopen it and choose the message again."
            }
        }
    }

    /// Publish a complete chat in a single rename. No runtime, locks, drafts, CLI sessions or
    /// read cursors from the parent carry over. Leave the CLI's shared current link untouched.
    @discardableResult
    public func create(title: String, in paths: CouncilPaths, now: Date = Date()) throws -> URL {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw BranchError.emptyTitle }
        let parent = source.directory
        guard parent.deletingLastPathComponent().standardizedFileURL.path == paths.chats.standardizedFileURL.path
        else { throw BranchError.sourceChanged }
        var config = try ChatConfig.load(from: parent)
        guard MessageTime.parse(config.created) == source.created else { throw BranchError.sourceChanged }
        let origin = try BranchOrigin(directory: parent, config: config, messageCount: messageCount)
        let history = try verifiedHistory()
        let state = SessionAppState.load(from: parent)
        config.title = title
        config.created = MessageTime.format(now)
        config.cwd = state.cwdOverride ?? config.cwd
        config.budget = state.budget ?? config.budget
        config.resumed = nil
        for name in config.members.keys { config.members[name]?.agent = nil }

        let name = ChatSessionFactory.stamp(now) + "_" + ChatSessionFactory.slugify(title, 24)
        let destination = paths.chats.appendingPathComponent(name, isDirectory: true)
        let staging = paths.chats.appendingPathComponent(".branch-\(UUID().uuidString)", isDirectory: true)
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
    private func verifiedHistory() throws -> Data {
        let data = try Data(contentsOf: Bus(directory: source.directory).logURL)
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
