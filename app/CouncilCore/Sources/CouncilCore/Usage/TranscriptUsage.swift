import Foundation

/// One launch, one hook-provided transcript. No directory scans. Keep only numeric
/// counters and Claude message IDs in memory. A new process establishes a fresh
/// boundary even when it resumes the same CLI session.
struct TranscriptUsage {
    private let claude: Bool
    private let session: String
    private let url: URL
    private var inode: ino_t?
    private var offset: UInt64 = 0
    private var needsBaseline: Bool
    private var codexTotal: ChatUsage.Tokens?
    private var claudeMessages: [String: ChatUsage.Tokens] = [:]

    init?(session: String, path: String, root: URL, claude: Bool, resumed: Bool) {
        guard UUID(uuidString: session) != nil, path.hasPrefix("/"), !path.utf8.contains(0) else { return nil }
        let url = URL(fileURLWithPath: path)
        let name = url.lastPathComponent
        guard claude ? name == session + ".jsonl" :
                (name.hasPrefix("rollout-") && name.hasSuffix("-" + session + ".jsonl")) else { return nil }
        self.session = session
        self.url = url
        self.claude = claude
        self.root = root.resolvingSymlinksInPath().path + "/"
        self.needsBaseline = resumed
        if resumed { _ = read() }
    }

    private let root: String

    /// On resume Claude needs only the end offset. Codex reports a running
    /// total, so we need its last sample. Bound that initial read and if no
    /// sample is available wait for a baseline instead of charging old turns.
    mutating func read() -> ChatUsage.Tokens? {
        guard url.resolvingSymlinksInPath().path.hasPrefix(root) else { return nil }
        let fd = Darwin.open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              info.st_size > 0, inode == nil || inode == info.st_ino else { return nil }
        let end = UInt64(info.st_size)
        guard end > offset else { return nil }
        if inode == nil {
            if !claude {
                guard let first = try? file.read(upToCount: 1024 * 1024),
                      let newline = first.firstIndex(of: 10),
                      let line = try? JSONDecoder().decode(Line.self, from: first[..<newline]),
                      line.type == "session_meta", line.payload?.id == session else { return nil }
            }
            inode = info.st_ino
            if needsBaseline {
                if claude {
                    offset = end
                    return nil
                }
                offset = end - min(end, 4 * 1024 * 1024)
                _ = consume(file, to: end)
                offset = end
                return nil
            }
        }
        return consume(file, to: end)
    }

    /// Skip oversized tool output and retry incomplete trailing records next
    /// time. Decode only the fields used for accounting, never message content.
    private mutating func consume(_ file: FileHandle, to end: UInt64) -> ChatUsage.Tokens? {
        guard (try? file.seek(toOffset: offset)) != nil else { return nil }
        var position = offset
        var pending = Data()
        var skip = false
        var sum: ChatUsage.Tokens?
        let decoder = JSONDecoder()
        while position < end, let bytes = try? file.read(upToCount: Int(min(128 * 1024, end - position))),
              !bytes.isEmpty {
            var start = bytes.startIndex
            while start < bytes.endIndex {
                let newline = bytes[start...].firstIndex(of: 10) ?? bytes.endIndex
                if pending.count + newline - start > 4 * 1024 * 1024 { skip = true }
                if !skip { pending.append(bytes[start..<newline]) }
                guard newline != bytes.endIndex else { break }
                start = bytes.index(after: newline)
                offset = position + UInt64(start)
                defer { pending.removeAll(keepingCapacity: true); skip = false }
                guard !skip, let line = try? decoder.decode(Line.self, from: pending),
                      let counts = sample(line) else { continue }
                sum = sum?.adding(counts) ?? sum ?? counts
            }
            position += UInt64(bytes.count)
        }
        return sum
    }

    private mutating func sample(_ line: Line) -> ChatUsage.Tokens? {
        let previous: ChatUsage.Tokens?
        let counts: ChatUsage.Tokens
        if claude {
            // Streaming text and tool blocks can share a message id. A later
            // block may have the final output count. Add only the increase.
            guard line.type == "assistant", line.sessionId == session, line.isSidechain != true,
                  let id = line.message?.id, !id.isEmpty, let value = line.message?.usage?.counts else { return nil }
            counts = value
            previous = claudeMessages[id]
            if let previous, counts.input < previous.input || counts.output < previous.output { return nil }
            claudeMessages[id] = value
        } else {
            // cached_input_tokens and reasoning_output_tokens are subsets.
            // Repeated rate limit notifications can have the same total.
            guard line.type == "event_msg", line.payload?.type == "token_count",
                  let value = line.payload?.info?.total_token_usage?.counts else { return nil }
            counts = value
            previous = codexTotal
            if let previous, counts.input < previous.input || counts.output < previous.output { return nil }
            codexTotal = value
            guard !needsBaseline else { needsBaseline = false; return nil }
        }
        guard let previous else { return counts }
        guard counts != previous else { return nil }
        return ChatUsage.Tokens(input: counts.input - previous.input, output: counts.output - previous.output)
    }

    private struct Line: Decodable {
        let type: String
        let sessionId: String?
        let isSidechain: Bool?
        let message: Message?
        let payload: Payload?
        struct Message: Decodable {
            let id: String?
            let usage: Usage?
        }
        struct Payload: Decodable {
            let id: String?
            let type: String?
            let info: Info?
            struct Info: Decodable { let total_token_usage: Usage? }
        }
        struct Usage: Decodable {
            let input_tokens: Int
            let output_tokens: Int
            let cache_read_input_tokens: Int?
            let cache_creation_input_tokens: Int?

            var counts: ChatUsage.Tokens? {
                var input = input_tokens
                for cache in [cache_read_input_tokens, cache_creation_input_tokens].compactMap({ $0 }) {
                    guard input >= 0, cache >= 0, input <= Int.max - cache else { return nil }
                    input += cache
                }
                return ChatUsage.Tokens(input: input, output: output_tokens)
            }
        }
    }
}
