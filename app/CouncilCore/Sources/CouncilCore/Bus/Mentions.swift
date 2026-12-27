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

    // Handle Markdown before looking for quotations. A quote inside code cannot
    // open or close one in prose. Keep UTF-16 offsets and line breaks so token
    // ranges still select the original draft, even after emoji or multiline code.
    private static let markup = try! NSRegularExpression(
        pattern: #"^[ \t]*(?:>[^\r\n]*|(`{3,}|~{3,})([^`\r\n]*)$)|(`+)"#,
        options: [.anchorsMatchLines])

    private static func prose(in text: String) -> String {
        let markers = markup.matches(in: text, range: NSRange(text.startIndex..., in: text))
        guard !markers.isEmpty else { return text }
        var units = Array(text.utf16)
        func hide(_ range: Range<Int>) {
            // Like a backtick, # is neither whitespace nor a word character.
            for i in range where units[i] != 0x0A && units[i] != 0x0D { units[i] = 0x23 }
        }

        // Only a run of exactly the same length can close an inline span.
        // Count ahead once per block so unmatched runs stay literal and never
        // prevent a later, differently delimited span from being recognized.
        var runs: [NSRange] = []
        func finishInline() {
            guard !runs.isEmpty else { return }
            var left: [Int: Int] = [:]
            for run in runs { left[run.length, default: 0] += 1 }
            var opening: NSRange?
            for run in runs {
                left[run.length, default: 0] -= 1
                if let start = opening {
                    if run.length == start.length {
                        hide(start.location..<NSMaxRange(run))
                        opening = nil
                    }
                } else if left[run.length, default: 0] > 0 {
                    opening = run
                }
            }
            runs.removeAll(keepingCapacity: true)
        }

        var fence: (start: Int, delimiter: Substring)?
        for marker in markers {
            if let range = Range(marker.range(at: 1), in: text) {
                let delimiter = text[range]
                if let open = fence {
                    if delimiter.hasPrefix(open.delimiter), let tail = Range(marker.range(at: 2), in: text),
                       text[tail].allSatisfy(\.isWhitespace) {
                        hide(open.start..<NSMaxRange(marker.range))
                        fence = nil
                    }
                } else {
                    finishInline()
                    fence = (marker.range.location, delimiter)
                }
            } else if fence == nil {
                if marker.range(at: 3).location != NSNotFound {
                    runs.append(marker.range)
                } else {
                    finishInline()
                    hide(marker.range.location..<NSMaxRange(marker.range)) // quoted line
                }
            }
        }
        if let fence { hide(fence.start..<units.count) }
        finishInline()
        return String(decoding: units, as: UTF16.self)
    }

    // Match delimiters, never a whole quotation. That keeps a long or
    // unclosed line from exhausting ICU's stack or rescanning the same suffix.
    // A bare @ is a token for the autocomplete picker.
    private static let scan = try! NSRegularExpression(pattern: [
        #"(?<!\S)(@[a-zA-Z0-9_-]*)(?![a-zA-Z0-9_/-])"#,
        #"(?<afterWord>(?<=\w))?(?<quote>["'“”‘’])(?<beforeWord>(?=\w))?"#,
        #"[\r\n]+"#,
    ].joined(separator: "|"))
    private static let closing: [Unicode.Scalar: Unicode.Scalar] = ["\"": "\"", "'": "'", "“": "”", "‘": "’"]

    public static func ranges(in text: String) -> [Range<String.Index>] {
        guard text.utf8.contains(UInt8(ascii: "@")) else { return [] }
        let visible = prose(in: text)
        let source = visible as NSString
        var result: [Range<String.Index>] = []
        // Keep addresses until a matching close proves they are quoted. Each
        // quote style can have at most one pending opener on the current line.
        var pending: [(end: Unicode.Scalar, count: Int)] = []
        scan.enumerateMatches(in: visible, range: NSRange(location: 0, length: source.length)) { match, _, _ in
            guard let match else { return }
            if match.range(at: 1).location != NSNotFound {
                if let range = Range(match.range, in: text) { result.append(range) }
                return
            }
            // Read one UTF-16 unit for each delimiter. Building substrings and
            // looking up capture names per quote is costly on minified JSON.
            let quote = match.range(at: 3)
            guard quote.location != NSNotFound, let mark = Unicode.Scalar(source.character(at: quote.location)) else {
                pending.removeAll(keepingCapacity: true)
                return
            }
            let afterWord = match.range(at: 2).location != NSNotFound
            let beforeWord = match.range(at: 4).location != NSNotFound
            if let i = pending.firstIndex(where: { $0.end == mark }) {
                if beforeWord && (mark == "'" || mark == "’") {
                    if afterWord { return } // isn't
                    pending.remove(at: i)  // 'em cannot close an earlier 'cause
                } else {
                    result.removeSubrange(pending[i].count...)
                    pending.removeSubrange(i...)
                    return
                }
            }
            if !afterWord, let end = closing[mark], !pending.contains(where: { $0.end == end }) {
                pending.append((end, result.count))
            }
        }
        return result
    }
}
