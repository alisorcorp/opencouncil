import SwiftUI
import Textual
import CouncilCore

/// Renders a message body as Markdown with `@mentions` turned into accent-coloured chips (links on a
/// `council://<name>` URL, so clicking one jumps to that member).
struct MessageMarkdown: View {
    let text: String
    let members: [String]
    var onMention: ((String) -> Void)?
    var checkedPassage: String?
    var isFromUser = false
    /// Installed by `councilLinks(folder:)` on the screen; absent (a snapshot, a test), links still open but
    /// relative paths have no folder to resolve against.
    @Environment(\.councilOpenLink) private var openLink

    @ViewBuilder
    private var content: some View {
        let markdown = StructuredText(MentionMarkup.apply(to: text, members: members),
                                      parser: MessageMarkdownParser(passage: checkedPassage))
            // Textual reparses on source changes only. Refresh just the active passage's
            // renderer when opening a check, without rewriting the Markdown source.
            .id(checkedPassage)
            .font(Typography.font(14))
            // SwiftUI resolves the closest environment modifier first.
            .textual.codeBlockStyle(CouncilCodeBlockStyle())
        if isFromUser {
            // Use dark ink even for links, inline code, and quoted passages on gold.
            markdown
                .textual.inlineStyle(.question)
                .textual.highlighterTheme(.plain)
                .textual.paragraphStyle(.gitHub)
                .textual.blockQuoteStyle(StructuredText.DefaultBlockQuoteStyle(
                    backgroundColor: .init(Palette.userText.opacity(0.07)),
                    borderColor: .init(Palette.userText.opacity(0.5))))
                .tint(Palette.actionInk)
                .environment(\.colorScheme, .light)
        } else {
            markdown
                .textual.inlineStyle(.council)
                .textual.structuredTextStyle(.gitHub)
        }
    }

    var body: some View {
        content
            .textual.textSelection(.enabled)
            .environment(\.openURL, OpenURLAction { url in
                if url.scheme == MentionMarkup.scheme {
                    if let name = url.host() ?? url.pathComponents.dropFirst().first { onMention?(name) }
                    return .handled
                }
                // Not `.systemAction` directly: a path link has no scheme, and the system answers that with -50.
                return openLink?(url) ?? LinkOpener.open(url, relativeTo: nil) { _ in NSSound.beep() }
            })
    }
}

/// Apply colour to the rendered words. Inserting emphasis or links into the
/// source would break existing links, mentions and inline formatting.
struct MessageMarkdownParser: MarkupParser {
    let passage: String?

    func attributedString(for input: String) throws -> AttributedString {
        var body = try AttributedStringMarkdownParser.markdown().attributedString(for: input)
        // Checks persist the words, not a range. Don't mark the wrong occurrence
        // of a repeated passage. The card itself also identifies the active reply.
        guard let passage, !passage.isEmpty, let match = body.range(of: passage),
              body[match.upperBound...].range(of: passage) == nil else { return body }
        body[match].foregroundColor = Palette.accent
        body[match].backgroundColor = Palette.accent.opacity(0.1)
        return body
    }
}

enum MentionMarkup {
    static let scheme = "council"

    /// `@codex` → `**[@codex](council://codex)**` for known members, `@user`, `@all`, `@everyone`.
    /// Fenced code blocks and inline code are left alone.
    static func apply(to text: String, members: [String]) -> String {
        guard text.utf8.contains(UInt8(ascii: "@")) else { return text }
        let known = Set(members.map { $0.lowercased() } + [Message.userSender, "all", "everyone"])
        var out = ""
        var inFence = false
        for (i, rawLine) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            let line = String(rawLine)
            if i > 0 { out += "\n" }
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") { inFence.toggle(); out += line; continue }
            if inFence { out += line; continue }
            out += rewriteLine(line, known: known)
        }
        return out
    }

    private static func rewriteLine(_ line: String, known: Set<String>) -> String {
        // Split on backticks so inline code is untouched (odd segments are inside code).
        let parts = line.components(separatedBy: "`")
        return parts.enumerated().map { i, part in
            i % 2 == 1 ? part : rewriteText(part, known: known)
        }.joined(separator: "`")
    }

    private static func rewriteText(_ text: String, known: Set<String>) -> String {
        var result = ""
        var last = text.startIndex
        for range in Mentions.ranges(in: text) {
            let name = String(text[text.index(after: range.lowerBound)..<range.upperBound]).lowercased()
            result += text[last..<range.lowerBound]
            if known.contains(name) {
                result += "**[\(text[range])](\(scheme)://\(name))**"
            } else {
                result += text[range]
            }
            last = range.upperBound
        }
        result += text[last...]
        return result
    }
}

extension InlineStyle {
    /// Links (and therefore mention chips) in the accent colour, no underline; code in a soft grey pill.
    static var council: InlineStyle {
        InlineStyle.gitHub
            .link(.foregroundColor(Palette.accent))
    }

    static var question: InlineStyle {
        InlineStyle.gitHub
            .link(.foregroundColor(Palette.actionInk), .underlineStyle(.single))
            .code(.monospaced, .fontScale(0.9), .backgroundColor(Palette.userText.opacity(0.09)))
    }
}

/// GitHub-style code block with a small header naming the language.
struct CouncilCodeBlockStyle: StructuredText.CodeBlockStyle {
    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(configuration.languageHint ?? "")
                    .font(Typography.caption2Semibold)
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    configuration.codeBlock.copyToPasteboard()
                } label: {
                    Image(systemName: "doc.on.doc").font(Typography.caption)
                }
                .buttonStyle(.borderless)
                .help("Copy code")
            }
            .padding(.horizontal, 12).padding(.top, 8)
            configuration.label
                .textual.lineSpacing(.fontScaled(0.2))
                .textual.fontScale(0.85)
                .fixedSize(horizontal: false, vertical: true)
                .monospaced()
                .padding(12)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.055))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .textual.blockSpacing(.init(top: 0, bottom: 12))
    }
}
