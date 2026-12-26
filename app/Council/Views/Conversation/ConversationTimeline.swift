import SwiftUI
import CouncilCore

/// The rail scrolls independently when the conversation outgrows the viewport. Lazy rows
/// keep every post reachable at a usable size, including in very long conversations.
struct ConversationTimeline: View {
    let vm: SessionViewModel
    let active: Int

    private enum Focus { case rail, bookmark }
    @FocusState private var focus: Focus?
    @State private var preview: Int?
    @State private var overTick: Int?
    @State private var overCard = false
    @State private var keyboardBrowsing = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var canDismiss: Bool {
        preview != nil && overTick == nil && !overCard && !keyboardBrowsing
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(spacing: 0) {
                    ForEach(vm.conversation.moments.indices, id: \.self) { i in
                        // A tail reset can discard rows that the lazy stack still holds.
                        ZStack {
                            if vm.conversation.moments.indices.contains(i) { tick(i) }
                        }
                    }
                }
                .padding(.top, 3)
            }
            .frame(width: 30)
            .focusable(true)
            .focused($focus, equals: .rail)
            .focusEffectDisabled()
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Conversation timeline")
            .accessibilityHint("Use the arrow keys to browse, Return to jump and B to bookmark.")
            .onChange(of: active, initial: true) { _, current in
                if preview == nil { proxy.scrollTo(current) }
            }
            .onChange(of: focus) { _, next in
                // macOS may assign an initial key view on its own. Open a card only on
                // intentional keyboard navigation, never just from opening the window.
                if next == nil { keyboardBrowsing = false }
                if next == .rail, NSApp.currentEvent?.type == .keyDown {
                    keyboardBrowsing = true
                    preview = preview ?? active
                    proxy.scrollTo(preview ?? active)
                }
            }
            .onKeyPress(keys: [.upArrow, .downArrow, .rightArrow, .return, .space, "b"]) { key in
                guard key.modifiers.intersection([.command, .control, .option]).isEmpty else { return .ignored }
                let i = preview ?? active
                guard vm.conversation.moments.indices.contains(i) else { return .ignored }
                keyboardBrowsing = true
                preview = i
                switch key.key {
                case .upArrow, .downArrow:
                    let next = min(max(0, i + (key.key == .upArrow ? -1 : 1)), vm.conversation.moments.count - 1)
                    preview = next
                    proxy.scrollTo(next)
                case .rightArrow: focus = .bookmark
                case "b": vm.toggleBookmark(vm.conversation.moments[i].messageIndex)
                default: jump(i)
                }
                return .handled
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlayPreferenceValue(TickBounds.self) { anchor in
            GeometryReader { geometry in
                if let anchor, let i = preview, vm.conversation.moments.indices.contains(i) {
                    let y = geometry[anchor].midY
                    let height = geometry.size.height
                    if y >= 0, y <= height {
                        Color.clear.allowsHitTesting(false)
                            .overlay(alignment: .topLeading) {
                                card(i)
                                    .frame(width: max(0, min(275, geometry.size.width - 42)))
                                    .alignmentGuide(.leading) { _ in -34 }
                                    .alignmentGuide(.top) { dimensions in
                                        -max(0, min(y - dimensions.height / 2, height - dimensions.height))
                                    }
                                    .onHover { overCard = $0 }
                                    .onDisappear { overCard = false }
                            }
                    }
                }
            }
        }
        .onKeyPress(.escape) {
            preview = nil
            focus = nil
            return .handled
        }
        // Leave a small grace period to cross the gap between the tick and its preview.
        .task(id: canDismiss) {
            guard canDismiss else { return }
            do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
            preview = nil
        }
    }

    private func tick(_ i: Int) -> some View {
        let moment = vm.conversation.moments[i]
        let index = moment.messageIndex
        let selected = i == preview
        let current = i == active
        let saved = vm.isBookmarked(index)
        let neighbor = preview.map { abs($0 - i) == 1 } ?? false
        let length: CGFloat = selected || current ? 23 : saved ? 17 : moment.isQuestion ? 15 : neighbor ? 14 : 6
        let color = selected || current ? Palette.ink : saved ? Palette.accent
            : moment.isQuestion ? Palette.faintText : Palette.ink.opacity(0.32)
        return Button { jump(i) } label: {
            Capsule().fill(color)
                .frame(width: length, height: selected || current ? 2 : 1.5)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: length)
                .padding(.leading, 6)
                .frame(width: 30, height: 17, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .accessibilityLabel(vm.messages[index].momentLabel)
        .accessibilityValue(saved ? "Bookmarked" : "")
        .accessibilityAddTraits(current ? .isSelected : [])
        .accessibilityAction(named: saved ? "Remove bookmark" : "Bookmark") { vm.toggleBookmark(index) }
        .anchorPreference(key: TickBounds.self, value: .bounds) { selected ? $0 : nil }
        .onHover { inside in
            if inside {
                keyboardBrowsing = false
                overTick = i
                preview = i
            } else if overTick == i {
                overTick = nil
            }
        }
    }

    private func card(_ i: Int) -> some View {
        let moment = vm.conversation.moments[i]
        let index = moment.messageIndex
        let saved = vm.isBookmarked(index)
        let reply = vm.conversation.replyIndex(for: i)
        let source = reply ?? index
        let message = vm.messages[source]
        let author = vm.displayName(message.sender)
        let title = moment.questionIndex.map { vm.messages[$0].momentExcerpt } ?? author
        let time = Formatters.clock(vm.conversation.rows[vm.conversation.messageRows[source]].date)
        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .top, spacing: 8) {
                Button { jump(i) } label: {
                    Text(verbatim: title)
                        .font(Typography.headline)
                        .lineLimit(3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .focusable(false)
                Button { vm.toggleBookmark(index) } label: {
                    Image(systemName: saved ? "bookmark.fill" : "bookmark")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(saved ? Palette.accent : Palette.secondaryText)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .focused($focus, equals: .bookmark)
                .onKeyPress(.leftArrow) { focus = .rail; return .handled }
                .accessibilityLabel(saved ? "Remove bookmark" : "Bookmark message")
                .help(saved ? "Remove bookmark (B)" : "Bookmark message (B)")
            }
            Button { jump(i) } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: time.isEmpty ? author : "\(author) · \(time)")
                        .font(Typography.calloutMedium)
                        .foregroundStyle(Palette.faintText)
                    if reply != nil {
                        Text(verbatim: message.momentExcerpt)
                            .font(Typography.body)
                            .lineLimit(4)
                            .lineSpacing(2)
                            .foregroundStyle(Palette.secondaryText)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .focusable(false)
        }
        .buttonStyle(.plain)
        .multilineTextAlignment(.leading)
        .foregroundStyle(Palette.ink)
        .padding(12)
        .background(Palette.selection, in: RoundedRectangle(cornerRadius: 13))
        .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(Palette.hairline))
        .shadow(color: .black.opacity(0.24), radius: 14, y: 6)
    }

    private func jump(_ i: Int) {
        preview = nil
        focus = nil
        guard vm.conversation.moments.indices.contains(i) else { return }
        vm.jump(to: vm.conversation.moments[i].messageIndex)
    }
}

private struct TickBounds: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = value ?? nextValue()
    }
}

extension Message {
    /// Bound work for long code blocks and show a single plain-text excerpt in the sidebar.
    var momentExcerpt: String {
        let value = text.prefix(320).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return value.isEmpty ? (isFromUser ? "Your question" : sender) : value
    }

    var momentLabel: String { "\(isFromUser ? "You" : sender) · \(momentExcerpt)" }
}
