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

    // Inline code can wrap within a paragraph but can't cross a block boundary.
    // An ordered list can interrupt a paragraph only if it starts at 1.
    // Track content columns so "2." can still start a sibling item.
    private static let item = try! NSRegularExpression(pattern: #"([-+*]|[0-9]{1,9}[.)])(?:[ \t]++|$)"#)
    private static let underline = try! NSRegularExpression(pattern: #"(?:=++|-++)[ \t]*$"#)
    private static let separate = try! NSRegularExpression(pattern: [
        #"#{1,6}(?=[ \t]|$)"#, // headings and thematic breaks
        #"\*(?:[ \t]*+\*){2}[* \t]*$"#, #"_(?:[ \t]*+_){2}[_ \t]*$"#, #"-(?:[ \t]*+-){2}[- \t]*$"#
    ].joined(separator: "|"))
    private static let fenceMarker = try! NSRegularExpression(pattern: #"`{3,}+(?=[^`]*$)|~{3,}+"#)
    private static let ticks = try! NSRegularExpression(pattern: #"`+"#)

    private struct MarkdownBlocks {
        enum Line { case continuation, item, separate, hidden }
        private var indents: [Int] = []
        private var indent: Int { indents.last ?? 0 }
        private var paragraph = false
        private var emptyItem = false
        private var fence: String?

        private mutating func leaveItems(before column: Int) {
            while column < indent { indents.removeLast() }
        }

        mutating func classify(_ line: String) -> Line {
            let source = line as NSString
            var pos = 0, column = 0
            func skipSpaces() {
                while pos < source.length {
                    switch source.character(at: pos) {
                    case 0x20: column += 1
                    case 0x09: column += 4 - column % 4
                    default: return
                    }
                    pos += 1
                }
            }
            func match(_ pattern: NSRegularExpression) -> NSTextCheckingResult? {
                let rest = NSRange(location: pos, length: source.length - pos)
                return pattern.firstMatch(in: line, options: .anchored, range: rest)
            }

            skipSpaces()
            if let delimiter = fence {
                if pos == source.length || column >= indent {
                    let body = source.substring(from: pos)
                    // The list marker and its padding don't count toward the three
                    // columns allowed before a fence. A deeper run is literal code.
                    if column < indent + 4, body.hasPrefix(delimiter),
                       body.drop(while: { $0 == delimiter.first }).allSatisfy({ $0 == " " || $0 == "\t" }) {
                        fence = nil
                    }
                    return .hidden
                }
                fence = nil // left the containing list item
            }
            if pos == source.length {
                // Apple's renderer keeps a whitespace-only line inside an empty
                // item if its indentation reaches that item's content column.
                if emptyItem && column < indent {
                    indents.removeLast()
                    emptyItem = false
                }
                paragraph = false
                return .separate
            }
            emptyItem = false

            // An unindented soft wrap can still belong to the current item.
            if !paragraph { leaveItems(before: column) }
            var container = indents.prefix(while: { $0 <= column }).last ?? 0
            var previous: String?
            while column < container + 4, let list = match(item) {
                let marker = source.substring(with: list.range(at: 1))
                // A line such as "* * *" is a break. Test a repeated marker
                // just once, so a long "* * * ... text" stays linear.
                if marker != previous && match(separate) != nil { break }
                if paragraph && column >= indent {
                    if NSMaxRange(list.range) == source.length { break }
                    if marker.count > 1 && Int(marker.dropLast()) != 1 { break }
                }
                leaveItems(before: column)
                paragraph = false
                previous = marker
                pos += list.range(at: 1).length
                column += list.range(at: 1).length
                let end = column
                skipSpaces()
                container = pos < source.length && (1...4).contains(column - end) ? column : end + 1
                indents.append(container)
            }

            if pos == source.length {
                emptyItem = true
                return .separate
            }
            // Four spaces can start indented code, but can't interrupt prose.
            if column >= container + 4 {
                return paragraph ? .continuation : .hidden
            }
            if source.character(at: pos) == 0x3E {
                leaveItems(before: column)
                paragraph = false
                return .hidden // quoted line
            }
            if let marker = match(fenceMarker) {
                leaveItems(before: column)
                fence = source.substring(with: marker.range)
                paragraph = false
                return .hidden
            }
            let setext = paragraph && column >= indent && match(underline) != nil
            if setext || match(separate) != nil {
                leaveItems(before: column)
                paragraph = false
                return .separate
            }
            paragraph = true
            return previous == nil ? .continuation : .item
        }
    }

    private static func prose(in text: String) -> String {
        var spaces = 0
        guard text.utf8.contains(where: { byte in
            spaces = byte == UInt8(ascii: " ") ? spaces + 1 : 0
            return spaces == 4 || byte == UInt8(ascii: "\t") || byte == UInt8(ascii: "`")
                || byte == UInt8(ascii: ">") || byte == UInt8(ascii: "~")
        }) else { return text }
        var units = Array(text.utf16)
        func hide(_ range: Range<Int>) {
            // Keep UTF-16 offsets and line breaks so tokens still select the
            // original draft, including after emoji or multiline code.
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
            for var run in runs {
                left[run.length, default: 0] -= 1
                if let start = opening {
                    if run.length == start.length {
                        hide(start.location..<NSMaxRange(run))
                        opening = nil
                    }
                    continue
                }
                // Backslashes escape the first tick in prose only. Inside
                // code they are literal and cannot escape the closing run.
                var i = run.location
                while i > 0 && units[i - 1] == 0x5C { i -= 1 }
                if (run.location - i) % 2 == 1 {
                    run.location += 1
                    run.length -= 1
                }
                if left[run.length, default: 0] > 0 { opening = run }
            }
            runs.removeAll(keepingCapacity: true)
        }

        var blocks = MarkdownBlocks()
        let source = text as NSString
        source.enumerateSubstrings(in: NSRange(location: 0, length: units.count), options: .byLines) { line, range, _, _ in
            guard let line else { return }
            let kind = blocks.classify(line)
            if kind != .continuation { finishInline() }
            if kind == .hidden {
                hide(range.location..<NSMaxRange(range))
                return
            }
            guard line.utf8.contains(UInt8(ascii: "`")) else { return }
            for run in ticks.matches(in: line, range: NSRange(location: 0, length: range.length)) {
                runs.append(NSRange(location: range.location + run.range.location, length: run.range.length))
            }
            if kind == .separate { finishInline() }
        }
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
