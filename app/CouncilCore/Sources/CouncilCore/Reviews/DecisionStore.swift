import CryptoKit
import Darwin
import Foundation

/// One private file per resolved project, outside the checkout and chat logs.
/// Opening a project with no decisions creates nothing.
public struct DecisionStore: Sendable {
    public enum Issue: LocalizedError {
        case noProject, projectChanged, unreadable, stale, empty

        public var errorDescription: String? {
            switch self {
            case .noProject: "Choose an available project folder for this chat to use decisions."
            case .projectChanged: "This chat’s project changed. Reopen decisions for the new folder."
            case .unreadable: "Council couldn’t read the decisions for this project. The file is unchanged."
            case .stale: "This decision changed in another window. Reopen decisions to see the latest version."
            case .empty: "Enter a decision before saving."
            }
        }
    }

    private struct Archive: Codable {
        let project: String
        var decisions: [ProjectDecision]
    }

    public let projectPath: String
    private let folder: URL
    private let projectKey: String
    var file: URL { folder.appendingPathComponent(projectKey + ".json") }

    public init(project: String?, folder: URL = URL.applicationSupportDirectory.appending(path: "Council/Decisions")) throws {
        projectPath = try Self.resolve(project)
        projectKey = SHA256.hash(data: Data(projectPath.utf8)).map { String(format: "%02x", $0) }.joined()
        self.folder = folder
    }

    private static func resolve(_ path: String?) throws -> String {
        // Refuse a fallback to the app's working directory or the last project used.
        guard let path, path.hasPrefix("/"), !path.utf8.contains(0), let resolved = realpath(path, nil)
        else { throw Issue.noProject }
        defer { free(resolved) }
        var info = stat()
        guard stat(resolved, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { throw Issue.noProject }
        return String(cString: resolved)
    }

    public func validate(project: String?) throws {
        guard try Self.resolve(project) == projectPath else { throw Issue.projectChanged }
    }

    public func load() throws -> [ProjectDecision] {
        do {
            let data = try Data(contentsOf: file)
            let archive = try JSONDecoder().decode(Archive.self, from: data)
            let records = archive.decisions
            guard archive.project == projectKey, Set(records.map(\.id)).count == records.count,
                  records.allSatisfy(\.hasDecision) else { throw Issue.unreadable }
            return records
        } catch CocoaError.fileReadNoSuchFile {
            return []
        } catch is DecodingError {
            throw Issue.unreadable
        }
    }

    /// A preview belongs to a single folder and the exact records the user saw.
    /// Another window may have edited or deleted one while the preview was open.
    public func confirmedContext(_ selection: [ProjectDecision], project: String?) throws -> String {
        try validate(project: project)
        guard !selection.isEmpty else { return "" }
        let ids = Set(selection.map(\.id))
        let latest = try load().filter { ids.contains($0.id) }
        guard latest == selection else { throw Issue.stale }
        return ProjectDecision.context(latest)
    }

    @discardableResult
    public func save(_ value: ProjectDecision, replacing old: ProjectDecision? = nil) throws -> [ProjectDecision] {
        guard value.hasDecision else { throw Issue.empty }
        var entry = value
        entry.decision = entry.decision.trimmingCharacters(in: .whitespacesAndNewlines)
        entry.reasoning = entry.reasoning.trimmingCharacters(in: .whitespacesAndNewlines)
        entry.objections = entry.objections.trimmingCharacters(in: .whitespacesAndNewlines)
        return try update { records in
            if let old {
                guard old.id == entry.id, let index = records.firstIndex(of: old) else { throw Issue.stale }
                records[index] = entry
            } else {
                guard !records.contains(where: { $0.id == entry.id }) else { throw Issue.stale }
                records.insert(entry, at: 0)
            }
        }
    }

    @discardableResult
    public func delete(_ old: ProjectDecision) throws -> [ProjectDecision] {
        try update { records in
            guard let index = records.firstIndex(of: old) else { throw Issue.stale }
            records.remove(at: index)
        }
    }

    private func update(_ edit: (inout [ProjectDecision]) throws -> Void) throws -> [ProjectDecision] {
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // Lock the directory rather than the file whose inode changes at every replacement.
        let fd = open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw Self.systemError() }
        defer { close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { throw Self.systemError() }
        var records = try load()
        try edit(&records)
        let data = try JSONEncoder().encode(Archive(project: projectKey, decisions: records))

        // Stage privately (0600) on the same volume. A failed write leaves the last
        // successfully saved version untouched.
        var path = Array(folder.appendingPathComponent(".decision-XXXXXX").path.utf8CString)
        let temp = mkstemp(&path)
        guard temp >= 0 else { throw Self.systemError() }
        defer { unlink(path) }
        let handle = FileHandle(fileDescriptor: temp, closeOnDealloc: true)
        try handle.write(contentsOf: data)
        try handle.synchronize()
        try handle.close()
        guard rename(path, file.path) == 0 else { throw Self.systemError() }
        return records
    }

    private static func systemError() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
}
