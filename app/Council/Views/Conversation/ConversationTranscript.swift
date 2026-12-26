import SwiftUI
import CouncilCore

/// Keep a chat on its newest post while following it. Scrolling up to read history pauses
/// following until the reader returns to the bottom, jumps there, or sends a message.
struct ConversationTranscript: View {
    let vm: SessionViewModel
    @State private var position = ScrollPosition()
    @State private var readingHistory = false
    @State private var highlightedRow: Int?
    @State private var topTick = 0
    @State private var followingResize: CGSize?
    @State private var hasViewport = false

    private struct Viewport: Equatable {
        let size: CGSize
        let awayFromBottom: Bool
    }

    private var activeTick: Int {
        let layout = vm.conversation
        let last = max(0, layout.moments.count - 1)
        if let row = highlightedRow, layout.rows.indices.contains(row) {
            return min(last, layout.rows[row].momentIndex)
        }
        return readingHistory ? min(topTick, last) : last
    }

    var body: some View {
        // The history arrives asynchronously. Anchor to the first real layout,
        // even when the empty state has been on screen for a while.
        if vm.conversation.rows.isEmpty {
            Color.clear
        } else {
            transcript
        }
    }

    private var transcript: some View {
        let rows = vm.conversation.rows
        // A lazy stack can place the viewport past its last measured row when
        // short notes precede long replies. Give the bottom anchor a real,
        // bounded group of rows while keeping the rest of the log lazy.
        let tail = rows[tailStart(in: rows)...]
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    conversationRows(rows[..<tail.startIndex])
                }
                // Estimated rows can briefly extend below the lazy stack while
                // it reflows. Keep them out of the gaps between recent replies.
                .clipped()
                conversationRows(tail)
                DiscussionFooter(vm: vm)
            }
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity)
            .padding(.leading, 42)
            .padding(.trailing, 18)
            .padding(.bottom, 12)
        }
        // Lazy rows above the fold have estimated heights. Anchor the edge itself so the newest
        // post stays visible as those estimates settle and the activity line changes height.
        .defaultScrollAnchor(vm.pendingJump == nil ? .bottom : .top, for: .initialOffset)
        .defaultScrollAnchor(.top, for: .alignment)
        .defaultScrollAnchor(readingHistory || vm.pendingJump != nil || highlightedRow != nil ? nil : .bottom,
                             for: .sizeChanges)
        .scrollPosition($position)
        // Let the default anchor position the first frame. Recheck after the
        // initial text reflow just as we do after resizing the window.
        .onAppear { if vm.pendingJump == nil { followingResize = .zero } }
        .onChange(of: hasViewport ? vm.pendingJump : nil, initial: true) { _, target in
            // A match can arrive before the new scroll view has a layout.
            // Wait for a real viewport so its initial anchor cannot undo this jump.
            guard let index = target else { return }
            vm.pendingJump = nil
            guard vm.conversation.messageRows.indices.contains(index) else { return }
            let row = vm.conversation.messageRows[index]
            followingResize = nil
            highlightedRow = row
            position.scrollTo(id: row, anchor: .top)
        }
        .task(id: highlightedRow) {
            guard highlightedRow != nil else { return }
            do { try await Task.sleep(for: .seconds(1.2)) } catch { return }
            withAnimation(.easeOut(duration: 0.22)) { highlightedRow = nil }
        }
        .onScrollGeometryChange(for: Viewport.self) { geometry in
            Viewport(size: geometry.containerSize, awayFromBottom: geometry.contentSize.height - geometry.visibleRect.maxY > 24)
        } action: { old, new in
            hasViewport = new.size.width > 0 && new.size.height > 0
            // Textual measures wrapped lines over several layout passes. Preserve the
            // reader's choice until a sidebar, inspector or window resize has settled.
            if old.size != new.size, !readingHistory, highlightedRow == nil, vm.pendingJump == nil {
                followingResize = new.size
            }
            if followingResize == nil { readingHistory = new.awayFromBottom }
        }
        .onScrollPhaseChange { _, phase in
            if phase == .interacting || phase == .tracking { followingResize = nil }
        }
        .task(id: followingResize) {
            guard followingResize != nil else { return }
            do { try await Task.sleep(for: .milliseconds(75)) } catch { return }
            followingResize = nil
            if !readingHistory && highlightedRow == nil { position.scrollTo(edge: .bottom) }
        }
        .onChange(of: vm.messages.count) { old, new in
            guard new > old, vm.pendingJump == nil else { return }
            if !readingHistory || vm.messages[old...].contains(where: \.isFromUser) {
                jumpToLatest()
            }
        }
        .overlay(alignment: .leading) {
            if !vm.conversation.moments.isEmpty {
                ConversationTimeline(vm: vm, active: activeTick)
            }
        }
        .overlay(alignment: .bottom) {
            if readingHistory {
                Button(action: jumpToLatest) {
                    Label("Jump to latest", systemImage: "arrow.down")
                        .font(Typography.calloutMedium)
                        .foregroundStyle(Palette.ink)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(Palette.selection, in: Capsule())
                        .overlay(Capsule().strokeBorder(Palette.edgeLight))
                        .shadow(color: .black.opacity(0.18), radius: 7, y: 3)
                }
                .buttonStyle(.plain)
                .padding(.bottom, 10)
            }
        }
    }

    private func conversationRows(_ rows: ArraySlice<ConversationLayout.Row>) -> some View {
        ConversationRows(vm: vm, rows: rows, highlightedRow: highlightedRow, topTick: readingHistory ? $topTick : nil)
    }

    /// Hidden connection messages and notes must not push the newest visible
    /// replies out of the measured tail, especially on the first frame.
    private func tailStart(in rows: [ConversationLayout.Row]) -> Int {
        var visible = 0
        for i in rows.indices.reversed() {
            if !vm.showConnectionMessages {
                switch rows[i].kind {
                case .note(let m) where vm.isQuietNote(m): continue
                case .message where vm.isGreeting(rows[i].messageIndex): continue
                default: break
                }
            }
            visible += 1
            if visible == 6 { return i }
        }
        return rows.startIndex
    }

    private func jumpToLatest() {
        highlightedRow = nil
        readingHistory = false
        position.scrollTo(edge: .bottom)
    }
}

/// A separate view per row keeps the lazy stack's child count predictable and avoids building
/// markdown views for offscreen messages to find out which kind of row each one is.
struct ConversationRows: View {
    let vm: SessionViewModel
    let rows: ArraySlice<ConversationLayout.Row>
    var highlightedRow: Int?
    var topTick: Binding<Int>?

    var body: some View {
        ForEach(rows) { row in
            ConversationRow(vm: vm, row: row)
                // Track the row crossing the top of the viewport. Using a scroll target
                // layout here re-pins a reader to the bottom on incoming messages.
                .onGeometryChange(for: Bool.self) { proxy in
                    // While following, the last tick is active regardless of row frames.
                    guard topTick != nil else { return false }
                    let frame = proxy.frame(in: .scrollView)
                    return frame.minY <= 15 && frame.maxY > 15
                } action: { atTop in
                    if atTop { topTick?.wrappedValue = row.momentIndex }
                }
                .background {
                    if highlightedRow == row.id {
                        RoundedRectangle(cornerRadius: 10)
                            .fill(Palette.accent.opacity(0.12))
                            .padding(.horizontal, -6)
                    }
                }
        }
    }
}

private struct ConversationRow: View {
    let vm: SessionViewModel
    let row: ConversationLayout.Row

    var body: some View {
        switch row.kind {
        case .day(let d):
            DaySeparator(date: d)
        case .note(let m):
            if vm.showConnectionMessages || !vm.isQuietNote(m) {
                NoteRow(message: m, date: row.date)
            }
        case .message(let m, let showHeader):
            if !vm.showConnectionMessages, vm.isGreeting(row.messageIndex) {
                if let label = vm.connectionLabel(at: row.messageIndex) {
                    Button { vm.showConnectionMessages = true } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "checkmark.circle")
                            Text(label)
                            Image(systemName: "chevron.down").font(.system(size: 9))
                        }
                        .font(Typography.calloutMedium).foregroundStyle(Palette.faintText)
                        .frame(maxWidth: .infinity).padding(.vertical, 9)
                        .contentShape(Rectangle())
                    }.buttonStyle(.plain).help("Show connection messages and quiet turns")
                }
            } else {
                bubble(m, showHeader: showHeader)
            }
        }
    }

    private func bubble(_ m: Message, showHeader: Bool) -> some View {
        // Live activity belongs on the cards. The historical transcript doesn't change
        // whenever a member starts working or the terminal's activity label changes.
        let agent = vm.baseAgents.first { $0.name == m.sender }
        return MessageBubble(message: m, date: row.date, showHeader: showHeader,
                             label: agent?.label ?? vm.config?.label(for: m.sender).replacingEffortSuffix ?? m.sender,
                             color: agent.map { Palette.member($0.colorIndex) } ?? .gray,
                             members: vm.config?.order ?? [], avatar: agent?.avatar,
                             onMention: { name in
                                 if vm.baseAgents.contains(where: { $0.name == name }) { vm.toggleTerminal(for: name) }
                             }, vm: vm, index: row.messageIndex)
    }
}

private extension String {
    var replacingEffortSuffix: String { ChatConfig.splitEffortSuffix(self).label }
}
