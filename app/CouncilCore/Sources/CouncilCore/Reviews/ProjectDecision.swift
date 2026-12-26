import Foundation

/// A user's editable record of a decision. The source is attribution, not a claim
/// that a member agreed with the user's interpretation or the recorded objections.
public struct ProjectDecision: Identifiable, Codable, Equatable, Sendable {
    public struct Source: Codable, Equatable, Sendable {
        public let sessionID: String
        public let title: String
        public let author: String
        public let anchor: ChatAnchor

        public var attribution: String { "\(author) · \(title) · Message \(anchor.index + 1)" }
    }

    public let id: UUID
    public let created: Date
    public let source: Source?
    public var decision: String
    public var reasoning: String
    public var objections: String

    public init(decision: String = "", reasoning: String = "", objections: String = "", source: Source? = nil) {
        self.id = UUID()
        self.created = Date()
        self.source = source
        self.decision = decision
        self.reasoning = reasoning
        self.objections = objections
    }

    public init?(session: SessionSummary, messages: [Message], index: Int, excerpt: String? = nil) {
        guard session.kind == .chat, messages.indices.contains(index) else { return nil }
        let message = messages[index]
        let passage = (excerpt ?? message.text).trimmingCharacters(in: .whitespacesAndNewlines)
        guard message.isContent, !message.isFromSystem, !passage.isEmpty else { return nil }
        let author = message.isFromUser ? "User" : session.memberLabels[message.sender] ?? message.sender
        let source = Source(sessionID: session.id, title: session.displayTitle, author: author,
                            anchor: ChatAnchor(index: index, message: message))
        self.init(decision: passage, source: source)
    }

    public var hasDecision: Bool { !decision.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// Use exactly this text for both preview and insertion. Blockquotes keep commands
    /// out of the request. Escape mention starts in all fields, including chat titles,
    /// while preserving email addresses and URLs and leaving stored text untouched.
    public static func context(_ records: [ProjectDecision]) -> String {
        guard !records.isEmpty else { return "" }
        let sections = records.map { record in
            var lines = ["Decision — \(record.decision)"]
            if !record.reasoning.isEmpty { lines.append("Reasoning — \(record.reasoning)") }
            if !record.objections.isEmpty { lines.append("Open objections — \(record.objections)") }
            if let source = record.source { lines.append("Source — \(source.attribution)") }
            return lines.joined(separator: "\n")
        }
        return sections.joined(separator: "\n\n")
            .replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: .newlines).map { "> " + $0 }.joined(separator: "\n")
            .replacingOccurrences(of: #"(?<!\S)@"#, with: #"\\@"#, options: .regularExpression)
    }
}
