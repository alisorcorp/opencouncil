import SwiftUI
import CouncilCore

/// A bookmark always refers to a message in the selected chat. Resolve it against
/// the current log before displaying any excerpt or enabling a jump.
struct SavedMomentsSection: View {
    let vm: SessionViewModel
    @State private var expanded = false
    private let limit = 3

    var body: some View {
        let saved = vm.bookmarks.filter { $0.matches(vm.messages) }.sorted { $0.index > $1.index }
        VStack(alignment: .leading, spacing: 2) {
            Text("Bookmarks")
                .font(Typography.calloutMedium)
                .foregroundStyle(Palette.faintText)
                .padding(.horizontal, 9)
                .padding(.bottom, 5)
                .accessibilityAddTraits(.isHeader)
            if saved.isEmpty {
                Text("No bookmarks yet")
                    .font(Typography.callout)
                    .foregroundStyle(Palette.faintText)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
            } else {
                ForEach(saved.prefix(expanded ? saved.count : limit), id: \.self) { mark in
                    SavedMomentRow(vm: vm, mark: mark)
                }
                if saved.count > limit {
                    Button {
                        expanded.toggle()
                    } label: {
                        Label(expanded ? "Show less" : "Show \(saved.count - limit) more",
                              systemImage: expanded ? "chevron.up" : "chevron.down")
                            .font(Typography.calloutMedium)
                            .foregroundStyle(Palette.secondaryText)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .onChange(of: vm.summary.id) { expanded = false }
    }
}

private struct SavedMomentRow: View {
    let vm: SessionViewModel
    let mark: MessageBookmark
    @State private var hovering = false

    var body: some View {
        if mark.matches(vm.messages) { row(vm.messages[mark.index]) }
    }

    private func row(_ message: Message) -> some View {
        Button {
            if mark.matches(vm.messages) { vm.jump(to: mark.index) }
        } label: {
            HStack(spacing: 9) {
                Image(systemName: "bookmark")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Palette.accent)
                Text(verbatim: message.momentExcerpt)
                    .font(Typography.bodyMedium)
                    .foregroundStyle(hovering ? Palette.ink : Palette.secondaryText)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 9)
            .frame(minHeight: 34)
            .background(hovering ? Palette.hover : .clear, in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(message.momentLabel)
        .help(message.momentLabel)
        .contextMenu {
            Button("Remove bookmark", systemImage: "bookmark.slash") { vm.toggleBookmark(mark.index) }
        }
        .accessibilityAction(named: "Remove bookmark") { vm.toggleBookmark(mark.index) }
    }
}
