import SwiftUI
import CouncilCore

struct ConversationTranscript: View {
    let vm: SessionViewModel

    var body: some View {
        if vm.conversation.rows.isEmpty {
            Color.clear
        } else {
            TranscriptContent(vm: vm).id(vm.conversation.generation)
        }
    }
}

private struct TranscriptContent: View {
    let vm: SessionViewModel
    @State private var viewport = TranscriptViewport()
    @State private var destination: TranscriptDestination?
    @State private var highlightedRow: Int?

    private var activeTick: Int {
        let layout = vm.conversation
        let last = max(0, layout.moments.count - 1)
        if let row = highlightedRow, layout.rows.indices.contains(row) {
            return min(last, layout.rows[row].momentIndex)
        }
        return viewport.readingHistory ? min(viewport.topTick, last) : last
    }

    var body: some View {
        TranscriptList(vm: vm, destination: destination, highlightedRow: highlightedRow, viewport: $viewport)
            .onChange(of: vm.pendingJump, initial: true) { _, target in
                guard let index = target else { return }
                vm.pendingJump = nil
                guard vm.conversation.messageRows.indices.contains(index) else { return }
                let row = vm.conversation.messageRows[index]
                highlightedRow = row
                destination = TranscriptDestination(row: row)
            }
            .task(id: destination?.id) {
                guard highlightedRow != nil else { return }
                do { try await Task.sleep(for: .seconds(1.2)) } catch { return }
                highlightedRow = nil
            }
            .onChange(of: vm.messages.count) { old, new in
                if new > old, vm.messages[old...].contains(where: \.isFromUser) {
                    jumpToLatest()
                }
            }
            .overlay(alignment: .leading) {
                if !vm.conversation.moments.isEmpty {
                    ConversationTimeline(vm: vm, active: activeTick)
                }
            }
            .overlay(alignment: .bottom) {
                if viewport.readingHistory {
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

    private func jumpToLatest() {
        highlightedRow = nil
        destination = TranscriptDestination(row: nil)
    }
}

struct ConversationRow: View {
    let vm: SessionViewModel
    let row: ConversationLayout.Row

    var body: some View {
        switch row.kind {
        case .day(let d):
            DaySeparator(date: d)
        case .note(let m):
            NoteRow(message: m, date: row.date)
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
