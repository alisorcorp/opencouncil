import SwiftUI
import CouncilCore
import Textual

/// Each card owns its selection. Whole-message actions still work when the user
/// never selects text, including in a conversation reopened from history.
struct MessageBubble: View {
    let message: Message
    let date: Date?
    let showHeader: Bool
    let label: String
    let color: Color
    let members: [String]
    var avatar: String? = nil
    var onMention: ((String) -> Void)?
    var vm: SessionViewModel? = nil
    var index: Int = 0

    @State private var selection: TextualSelection?
    @Environment(TranscriptRowOrigin.self) private var rowOrigin: TranscriptRowOrigin?

    private static let personDisc = Palette.dynamic(light: Palette.accent.opacity(0.12), dark: Color(hex: 0x15312E))
    private static let toolbar = Palette.dynamic(light: .white, dark: Color(hex: 0x2B2B2C))

    private var session: SessionViewModel? {
        message.isContent && !message.isFromSystem ? vm : nil
    }

    var body: some View {
        Group {
            if message.isFromUser { question }
            else { reply }
        }
        .contextMenu { menu }
        .padding(.vertical, 7)
        .onChange(of: message) { selection = nil }
    }

    private var question: some View {
        HStack(alignment: .top, spacing: 9) {
            Spacer(minLength: 32)
            VStack(alignment: .trailing, spacing: 3) {
                prose()
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(Palette.user, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                HStack(spacing: 5) {
                    if let session {
                        let saved = session.isBookmarked(index)
                        Button { session.toggleBookmark(index) } label: {
                            Image(systemName: saved ? "bookmark.fill" : "bookmark")
                        }
                        .buttonStyle(QuietButtonStyle(active: saved, size: 21))
                        .accessibilityLabel(saved ? "Remove bookmark" : "Bookmark question")
                        .help(saved ? "Remove bookmark" : "Bookmark question")
                    }
                    timestamp
                }
            }
            Image(systemName: "person")
                .font(.system(size: 13))
                .foregroundStyle(Palette.accent)
                .frame(width: 23, height: 23)
                .background(Self.personDisc, in: Circle())
                .accessibilityLabel("You")
        }
        .padding(.horizontal, 2)
        .padding(.top, 5)
        .padding(.bottom, 3)
    }

    private var reply: some View {
        let passage = session?.checkedPassage(index)
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                Avatar(label: label, color: color, size: 23, image: avatar)
                    .accessibilityHidden(true)
                Text(label).font(Typography.font(13.5, .semibold)).foregroundStyle(Palette.ink)
                    .lineLimit(1).truncationMode(.tail)
                timestamp
                Spacer(minLength: 0)
                if let session {
                    actions(session, active: passage != nil)
                        .padding(.trailing, -5)
                }
            }
            if let session, let request = session.discussionReview(at: index), passage == nil {
                DiscussionAnswer(vm: session, request: request, message: message, index: index) {
                    prose()
                }
            } else {
                prose(passage: passage)
            }
            if let session { checkLinks(session) }
        }
        .padding(.horizontal, 15)
        .padding(.top, 13)
        .padding(.bottom, 14)
        .background(Palette.accent.opacity(passage == nil ? 0 : 0.02), in: shape)
        .background(Palette.bubble, in: shape)
        .overlay { shape.strokeBorder(Palette.bubbleEdge).allowsHitTesting(false) }
    }

    private var timestamp: some View {
        Text(Formatters.clock(date))
            .font(Typography.font(11.5)).foregroundStyle(Palette.faintText)
            .lineLimit(1)
    }

    private func prose(passage: String? = nil) -> some View {
        MessageMarkdown(text: message.text, members: members, onMention: onMention, checkedPassage: passage,
                        isFromUser: message.isFromUser)
            .italic(message.isUnreadable)
            .foregroundStyle(message.isFromUser ? Palette.userText : Palette.prose)
            .multilineTextAlignment(.leading)
            .environment(\.textualSelectionActions, selectionActions)
            .overlay(alignment: .topLeading) {
                if let selection, let rect = selection.anchor, !rect.isEmpty, let session {
                    selectionBar(session, selection: selection, rect: rect)
                }
            }
            .frame(maxWidth: message.isFromUser ? nil : .infinity, alignment: .leading)
    }

    private func actions(_ vm: SessionViewModel, active: Bool) -> some View {
        let saved = vm.isBookmarked(index)
        return HStack(spacing: 0) {
            if saved {
                Button { vm.toggleBookmark(index) } label: { Image(systemName: "bookmark.fill") }
                    .buttonStyle(QuietButtonStyle(active: true, size: 24)).frame(width: 27)
                    .help("Remove bookmark").accessibilityLabel("Remove bookmark")
            }
            Button { check(vm, selection) } label: { Image(systemName: "viewfinder") }
                .buttonStyle(QuietButtonStyle(active: active, size: 24)).frame(width: 27)
                .help(selection == nil ? "Cross-check reply" : "Cross-check selection")
                .accessibilityLabel(selection == nil ? "Cross-check reply" : "Cross-check selection")
            Button { quote(vm, selection) } label: { Image(systemName: "arrow.uturn.backward") }
                .buttonStyle(QuietButtonStyle(size: 24)).frame(width: 27)
                .help(selection == nil ? "Quote reply" : "Quote selection")
                .accessibilityLabel(selection == nil ? "Quote reply" : "Quote selection")
            Menu { menu } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 14))
                    .foregroundStyle(Palette.faintText)
                    .frame(width: 27, height: 24)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("More actions").help("More actions")
        }
    }

    @ViewBuilder
    private func checkLinks(_ vm: SessionViewModel) -> some View {
        let checks = vm.checks(for: index)
        let parent = vm.checkForReply(index)
        if parent != nil || !checks.isEmpty {
            HStack(spacing: 12) {
                if let parent {
                    let title = parent.method == .reflection ? "Revisited position"
                        : parent.revision?.reply?.index == index ? "Response to \(vm.displayName(parent.reviewer))"
                        : "Cross-check of \(vm.displayName(parent.source.sender))"
                    Button { vm.inspect(parent) } label: {
                        Label(title, systemImage: "arrow.turn.up.left")
                    }
                }
                if let first = checks.first {
                    if checks.count == 1 {
                        Button { vm.inspect(first) } label: {
                            Label(first.method == .reflection ? "Revisited position" : "Cross-check by \(vm.displayName(first.reviewer))",
                                  systemImage: "viewfinder")
                        }
                    } else {
                        Menu {
                            ForEach(checks.reversed()) { check in
                                Button("\(vm.displayName(check.reviewer)) · \(check.claim.prefix(52))") { vm.inspect(check) }
                            }
                        } label: {
                            Label("\(checks.count) checks", systemImage: "viewfinder")
                        }
                        .menuStyle(.borderlessButton).fixedSize()
                    }
                }
            }
            .buttonStyle(.plain).font(Typography.calloutMedium)
            .lineLimit(1).foregroundStyle(Palette.accent)
        }
    }

    private func check(_ vm: SessionViewModel, _ passage: TextualSelection?) {
        passage?.clear()
        // The footer links reopen earlier checks. The explicit action starts a
        // draft for the current passage, including when the whole reply is wanted.
        vm.crossCheck(index, excerpt: passage?.text, new: true)
    }

    private func quote(_ vm: SessionViewModel, _ passage: TextualSelection?) {
        passage?.clear()
        vm.quote(index, excerpt: passage?.text)
    }

    /// This overlay exists only for a completed selection. It doesn't participate
    /// in the layout of the text underneath it or intercept drag events.
    private func selectionBar(_ vm: SessionViewModel, selection: TextualSelection, rect: CGRect) -> some View {
        GeometryReader { proxy in
            let top = rowOrigin.map { $0.y + proxy.frame(in: .named(TranscriptRowOrigin.space)).minY }
                ?? proxy.frame(in: .scrollView).minY
            let above = top + rect.minY >= 36
            // Keep the header buttons accessible for a first-line selection.
            let reserve: CGFloat = above && rect.minY < 36 && !message.isFromUser ? 108 : 0
            // On very short questions the Quote button can be wider than the bubble.
            let maxX = message.isFromUser ? proxy.size.width - 82 : max(0, proxy.size.width - reserve - 188)
            HStack(spacing: 3) {
                if !message.isFromUser {
                    Button { check(vm, selection) } label: {
                        Label("Cross-check", systemImage: "viewfinder")
                            .font(Typography.calloutMedium)
                            .foregroundStyle(Palette.accent).padding(.horizontal, 6)
                    }
                }
                Button { quote(vm, selection) } label: {
                    Label("Quote", systemImage: "arrow.uturn.backward")
                        .font(Typography.calloutMedium)
                        .foregroundStyle(Palette.ink).padding(.horizontal, 6)
                }
            }
            .buttonStyle(QuietButtonStyle(size: 24))
            .fixedSize()
            .padding(4)
            .background(Self.toolbar, in: RoundedRectangle(cornerRadius: 10))
            .shadow(color: .black.opacity(0.4), radius: 10, y: 4)
            .offset(x: min(max(0, rect.minX), maxX), y: above ? rect.minY - 36 : rect.maxY + 4)
        }
    }

    /// Textual owns right clicks inside Markdown. Share the commands with
    /// SwiftUI's menus and leave native Copy and Share intact.
    private var selectionActions: TextualSelectionActions? {
        guard session != nil else { return nil }
        return TextualSelectionActions(changed: { selection = $0 }) { menu, passage in
            for command in commands(passage) { menu.addItem(MessageMenuItem(command)) }
        }
    }

    private var menu: some View {
        ForEach(commands(selection), id: \.title) { command in
            Button(command.title, systemImage: command.icon, action: command.perform)
        }
    }

    private func commands(_ passage: TextualSelection?) -> [MessageCommand] {
        var items: [MessageCommand] = []
        if let vm = session {
            if !message.isFromUser {
                items.append(.init(title: passage == nil ? "Cross-check reply" : "Cross-check selection", icon: "viewfinder") {
                    check(vm, passage)
                })
            }
            items.append(.init(title: passage == nil ? "Quote message" : "Quote selection", icon: "arrow.uturn.backward") {
                quote(vm, passage)
            })
            items.append(.init(title: "Save decision…", icon: "checkmark.circle") {
                passage?.clear()
                vm.saveDecision(index, excerpt: passage?.text)
            })
            items.append(.init(title: "Branch from here…", icon: "arrow.triangle.branch") { vm.branch(from: index) })
            let saved = vm.isBookmarked(index)
            items.append(.init(title: saved ? "Remove bookmark" : "Bookmark message",
                               icon: saved ? "bookmark.slash" : "bookmark") { vm.toggleBookmark(index) })
        }
        items.append(.init(title: "Copy message", icon: "doc.on.doc") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(message.text, forType: .string)
        })
        return items
    }
}

private struct MessageCommand {
    let title: String
    let icon: String
    let perform: @MainActor () -> Void
}

private final class MessageMenuItem: NSMenuItem {
    let command: MessageCommand

    init(_ command: MessageCommand) {
        self.command = command
        super.init(title: command.title, action: #selector(run), keyEquivalent: "")
        image = NSImage(systemSymbolName: command.icon, accessibilityDescription: nil)
        target = self
    }

    required init(coder: NSCoder) { fatalError() }

    @MainActor @objc private func run() { command.perform() }
}

struct NoteRow: View {
    let message: Message
    let date: Date?

    var body: some View {
        HStack(spacing: 6) {
            Text(Formatters.clock(date)).font(Typography.caption2).foregroundStyle(Palette.faintestText)
            Text(message.text).font(Typography.callout).italic().foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
    }
}

struct DaySeparator: View {
    let date: Date

    var body: some View {
        Text(Formatters.dayLabel(date))
            .font(Typography.captionMedium)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12).padding(.vertical, 5)
            .background(Capsule().fill(Palette.surface))
            .overlay(Capsule().strokeBorder(Palette.hairline))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
    }
}
