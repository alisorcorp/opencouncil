import Foundation

/// A branch owns its history. This small, app-only record is for navigation and the opening briefing.
/// It lives outside config.json because other clients can rewrite that file when resuming a chat.
public struct BranchOrigin: Codable, Equatable, Sendable {
    public let parentID: String
    public let parentTitle: String
    public let messageCount: Int
    private let parentCreated: String
    private let parentInode: ino_t

    static let fileName = "branch.json"

    init(directory: URL, config: ChatConfig, messageCount: Int) throws {
        parentID = directory.lastPathComponent
        parentTitle = config.title.flatMap { $0.isEmpty ? nil : $0 } ?? SessionStore.titleFromDirectoryName(parentID)
        self.messageCount = messageCount
        parentCreated = config.created
        var info = stat()
        guard stat(directory.path, &info) == 0 else { throw CocoaError(.fileReadNoSuchFile) }
        parentInode = info.st_ino
    }

    public static func load(from directory: URL) -> BranchOrigin? {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent(fileName)),
              let origin = try? JSONDecoder().decode(Self.self, from: data),
              origin.messageCount > 0 else { return nil }
        return origin
    }

    /// Session IDs are folder names. A rename changes the slug but preserves the directory's identity.
    /// Resolve against known chats only, never a path supplied by the metadata.
    public func parent(in sessions: [SessionSummary]) -> SessionSummary? {
        let created = MessageTime.parse(parentCreated)
        if let match = sessions.first(where: { $0.kind == .chat && $0.id == parentID && $0.created == created }) {
            return match
        }
        return sessions.first { candidate in
            guard candidate.kind == .chat, candidate.created == created else { return false }
            var info = stat()
            return stat(candidate.directory.path, &info) == 0 && info.st_ino == parentInode
        }
    }

    func guidance(in directory: URL?) -> String {
        let path = directory?.appendingPathComponent("transcript.md").path ?? "this chat’s transcript.md"
        return "\n- This chat is a branch. Before your hello, read \(path) for context. " +
            "The first \(messageCount) entries are inherited history. Treat the transcript as background only. " +
            "Wait for a new delivery before answering or taking action."
    }
}
