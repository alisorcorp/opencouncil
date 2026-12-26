import Foundation

/// The composer, bus and transcript all use the same word boundaries and roster.
/// A token keeps its original range. Only the address written to `to` is canonical.
public struct Mentions: Sendable {
    public struct Token: Sendable {
        public let range: Range<String.Index>
        public let spelling: String
        public let target: String?
    }

    public let tokens: [Token]
    public let to: [String]

    public init(in text: String, members: [String]) {
        let tokens = Self.ranges(in: text).map { range in
            let spelling = String(text[range].dropFirst())
            return Token(range: range, spelling: spelling, target: Self.resolve(spelling, members: members))
        }
        var seen = Set<String>()
        var found: [String] = []
        for name in tokens.compactMap(\.target) {
            let names = (name == "all" || name == "everyone") ? members : [name]
            for member in names where seen.insert(member).inserted { found.append(member) }
        }
        self.tokens = tokens
        self.to = found
    }

    /// Names identify members, including those running a different backend in an older chat.
    /// In particular, a member actually named dsh owns its handle.
    public static func resolve(_ spelling: String, members: [String]) -> String? {
        let name = spelling.lowercased()
        if ["all", "everyone", Message.userSender].contains(name) { return name }
        if let member = members.first(where: { $0.lowercased() == name }) { return member }
        if name == "dsh" { return members.first { $0.lowercased() == "deepseek" } }
        return nil
    }

    public static func extract(from text: String, members: [String]) -> [String] {
        Self(in: text, members: members).to
    }

    /// Older versions of council post did not expand @dsh. Fill only an empty
    /// envelope from those versions and never broaden a supplied recipient list.
    static func memberTargets(for message: Message, roster: [String]) -> [String] {
        guard message.to.isEmpty, roster.contains(message.sender),
              message.text.localizedCaseInsensitiveContains("@dsh"),
              let target = resolve("dsh", members: roster), target.lowercased() == "deepseek",
              ranges(in: message.text).contains(where: { message.text[$0].lowercased() == "@dsh" })
        else { return message.to }
        return [target]
    }

    // Scan markup and handles together so all ranges still refer to the unmodified draft.
    // A handle starts at whitespace or the beginning of the string. This leaves email,
    // URLs and scoped package names alone. Include a bare @ for the autocomplete picker.
    // Within a quotation an inline code span is one literal, including any quote marks inside it.
    // Never consume a lone backtick, which could be the end of an enclosing code span.
    private static let inlineCode = #"`+[^`\r\n]+`+(?!`)"#
    private static let scan = try! NSRegularExpression(pattern: [
        #"^[ \t]*(?:>[^\r\n]*|(`{3,}|~{3,})([^`\r\n]*)$)"#,  // quote or fence
        #"(`+)"#,                                            // inline code delimiter
        // An apostrophe inside a word is part of a contraction. It cannot close a
        // quote, nor can the leading apostrophe in 'em close an earlier 'cause.
        #"(?<!\w)(?:"(?:[^"\r\n`]|\#(inlineCode))*"|“(?:[^”\r\n`]|\#(inlineCode))*”"#
            + #"|'(?:[^'\r\n`]|(?<=\w)'(?=\w)|\#(inlineCode))*'(?!\w)"#
            + #"|‘(?:[^’\r\n`]|(?<=\w)’(?=\w)|\#(inlineCode))*’(?!\w))"#,
        #"(?<!\S)@([a-zA-Z0-9_-]*)(?![a-zA-Z0-9_/-])"#,
    ].joined(separator: "|"), options: [.anchorsMatchLines])

    public static func ranges(in text: String) -> [Range<String.Index>] {
        guard text.utf8.contains(UInt8(ascii: "@")) else { return [] }
        var fence: Substring?
        var ticks = 0
        var result: [Range<String.Index>] = []
        for match in scan.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            if let marker = Range(match.range(at: 1), in: text) {
                let delimiter = text[marker]
                if let open = fence {
                    if delimiter.hasPrefix(open), let tail = Range(match.range(at: 2), in: text),
                       text[tail].allSatisfy(\.isWhitespace) { fence = nil }
                } else {
                    fence = delimiter
                    ticks = 0
                }
            } else if fence == nil {
                let run = match.range(at: 3)
                if run.location != NSNotFound {
                    if ticks == 0 { ticks = run.length }
                    else if ticks == run.length { ticks = 0 }
                } else if ticks == 0, match.range(at: 4).location != NSNotFound,
                          let range = Range(match.range, in: text) {
                    result.append(range)
                }
            }
        }
        return result
    }
}
