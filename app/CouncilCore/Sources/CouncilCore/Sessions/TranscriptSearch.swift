import Foundation

/// One actor per open search field. Keep a bounded working set of decoded chats
/// between keystrokes and release it on dismissal. Search never opens a session.
public actor TranscriptSearch {
    public enum Target: Hashable, Sendable {
        case message(ChatAnchor)
        case question
        case answer(round: Int, member: String)
        case moderator
    }

    public struct Hit: Hashable, Sendable {
        public let session: SessionSummary
        public let target: Target
        public let author: String
        public let excerpt: String
        // A run can be resumed and its answers replaced after a result appears.
        private let fingerprint: Int

        public func matches(_ text: String) -> Bool { text.hashValue == fingerprint }

        fileprivate init(session: SessionSummary, target: Target, author: String,
                         text: String, range: Range<String.Index>) {
            self.session = session
            self.target = target
            self.author = author
            fingerprint = text.hashValue
            // Slice around the match before normalizing whitespace. A single
            // pasted message can be much larger than the rest of the chat.
            let start = text.index(range.lowerBound, offsetBy: -18, limitedBy: text.startIndex) ?? text.startIndex
            let end = text.index(range.lowerBound, offsetBy: 110, limitedBy: text.endIndex) ?? text.endIndex
            excerpt = (start == text.startIndex ? "" : "…")
                + text[start..<end].split(whereSeparator: \.isWhitespace).joined(separator: " ")
                + (end == text.endIndex ? "" : "…")
        }
    }

    private var cache: [URL: (stamp: SessionStore.LogStamp, messages: [Message])] = [:]
    private var remainingBytes: Int64

    public init(cacheBytes: Int64 = 16 * 1024 * 1024) {
        remainingBytes = cacheBytes
    }

    /// Follow the sidebar's session order and the reading order within a session.
    /// Return at most one hit per message. Callers can increase the limit on demand.
    public func search(_ query: String, in sessions: [SessionSummary], limit: Int = 100) throws -> [Hit] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty, limit > 0 else { return [] }
        var hits = [Hit]()
        for session in sessions {
            try Task.checkCancellation()
            guard hits.count < limit else { break }
            switch session.kind {
            case .chat:
                try readChat(Bus(directory: session.directory).logURL) { index, message in
                    guard message.isContent, let range = message.text.localizedStandardRange(of: term) else { return true }
                    let author = message.isFromUser ? "You" : session.memberLabels[message.sender] ?? message.sender
                    hits.append(Hit(session: session, target: .message(ChatAnchor(index: index, message: message)),
                                    author: author, text: message.text, range: range))
                    return hits.count < limit
                }
            case .verdict:
                guard let run = try? VerdictRun(directory: session.directory) else { continue }
                func match(_ text: String, author: String, target: Target) {
                    guard let range = text.localizedStandardRange(of: term) else { return }
                    hits.append(Hit(session: session, target: target, author: author, text: text, range: range))
                }
                match(run.question, author: "Question", target: .question)
                for round in 1...run.rounds {
                    guard hits.count < limit else { break }
                    for name in run.order {
                        try Task.checkCancellation()
                        guard hits.count < limit else { break }
                        let label = run.label(name)
                        match(run.answer(name, round: round),
                              author: run.rounds > 1 ? "Round \(round) · \(label)" : label,
                              target: .answer(round: round, member: name))
                    }
                }
                if hits.count < limit, let text = run.verdict {
                    match(text, author: "Verdict · \(run.moderatorLabel)", target: .moderator)
                }
            }
        }
        return hits
    }

    private func readChat(_ url: URL, visit: (Int, Message) -> Bool) throws {
        guard let stamp = SessionStore.LogStamp(url) else { return }
        if let cached = cache[url], cached.stamp == stamp {
            for (index, message) in cached.messages.enumerated() {
                try Task.checkCancellation()
                if !visit(index, message) { break }
            }
            return
        }
        if let stale = cache.removeValue(forKey: url) { remainingBytes += stale.stamp.size }
        guard let file = try? FileHandle(forReadingFrom: url) else { return }
        defer { try? file.close() }
        // Larger logs need only a chunk and one partial record. Take a snapshot
        // of the length so a busy writer cannot keep this scan alive forever.
        let keep = stamp.size <= remainingBytes
        var messages = [Message]()
        var partial = Data()
        var remaining = stamp.size
        var index = 0
        while remaining > 0 {
            try Task.checkCancellation()
            guard let chunk = try? file.read(upToCount: Int(min(remaining, 128 * 1024))), !chunk.isEmpty else { return }
            remaining -= Int64(chunk.count)
            var start = chunk.startIndex
            while let newline = chunk[start...].firstIndex(of: 0x0A) {
                try Task.checkCancellation()
                partial.append(chunk[start..<newline])
                start = newline + 1
                // Bus.record preserves positions even for damaged records. An
                // unterminated final line is a write in progress, just as in BusTail.
                let record = Bus.record(partial)
                partial = Data()
                guard let message = record else { continue }
                guard visit(index, message) else { return }
                if keep { messages.append(message) }
                index += 1
            }
            partial.append(chunk[start...])
        }
        if keep {
            cache[url] = (stamp, messages)
            remainingBytes -= stamp.size
        }
    }
}
