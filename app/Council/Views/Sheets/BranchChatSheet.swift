import SwiftUI
import CouncilCore

extension BranchPoint {
    @MainActor
    init?(vm: SessionViewModel, index: Int) {
        self.init(source: vm.summary, messages: vm.messages, index: index)
    }
}

struct BranchChatSheet: View {
    let point: BranchPoint
    let sessions: SessionsModel
    @Environment(\.dismiss) private var dismiss
    @FocusState private var editingName: Bool
    @State private var name: String
    @State private var creating = false
    @State private var error: String?

    init(point: BranchPoint, sessions: SessionsModel) {
        self.point = point
        self.sessions = sessions
        _name = State(initialValue: "\(point.source.displayTitle) · Branch \(point.messageCount)")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.triangle.branch").foregroundStyle(Palette.accent)
                    Text("Branch from here")
                }
                .font(Typography.title2)
                Text("Copy the conversation through this message into a new chat. The original stays unchanged.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            preview

            VStack(alignment: .leading, spacing: 7) {
                Text("Branch name").font(Typography.headline)
                TextField("Branch name", text: $name)
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.large)
                    .focused($editingName)
                    .disabled(creating)
                if let error {
                    Text(error).font(Typography.callout).foregroundStyle(Palette.vermilion)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            HStack {
                if creating {
                    ProgressView().controlSize(.small)
                } else {
                    Text("Members start when you send.")
                        .font(Typography.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel") { dismiss() }
                    .buttonStyle(QuietButtonStyle())
                    .keyboardShortcut(.cancelAction)
                    .disabled(creating)
                Button("Create branch", action: create)
                    .buttonStyle(MintButtonStyle())
                    .keyboardShortcut(.defaultAction)
                    .disabled(creating || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(24)
        .frame(width: 484)
        .font(Typography.body)
        .background(Palette.surface)
        .tint(Palette.accent)
        .onAppear { editingName = true }
        .interactiveDismissDisabled(creating)
    }

    private var preview: some View {
        let message = point.message
        let sender = message.isFromUser ? "You" : point.source.memberLabels[message.sender] ?? message.sender
        return HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 2)
                .fill(Palette.accent)
                .frame(width: 3)
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(point.source.displayTitle).lineLimit(1)
                    Spacer(minLength: 2)
                    Text("Message \(point.messageCount)").fixedSize()
                }
                .font(Typography.callout)
                .foregroundStyle(.secondary)
                Text(sender).font(Typography.headline).lineLimit(1)
                Text(verbatim: String(message.text.prefix(500)))
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(13)
        .background(Palette.canvas, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.hairline))
    }

    private func create() {
        guard !creating else { return }
        creating = true
        error = nil
        Task { [name, point, paths = sessions.paths] in
            do {
                let directory = try await Task.detached(priority: .userInitiated) {
                    try point.create(title: name, in: paths)
                }.value
                dismiss()
                if sessions.selectedID == point.source.id {
                    await sessions.select(newSessionAt: directory)
                } else {
                    await sessions.refresh()
                }
            } catch {
                creating = false
                self.error = error.localizedDescription
            }
        }
    }
}

/// Also usable in a session menu. Deleting the parent leaves a readable breadcrumb.
struct BranchOriginLink: View {
    let origin: BranchOrigin
    let sessions: SessionsModel

    var body: some View {
        let parent = origin.parent(in: sessions.sessions)
        let title = parent?.displayTitle ?? origin.parentTitle
        Button {
            if let parent { sessions.selectedID = parent.id }
        } label: {
            Label("From \(title)", systemImage: "arrow.triangle.branch")
                .font(Typography.calloutMedium)
                .lineLimit(1)
        }
        .buttonStyle(.plain)
        .foregroundStyle(Palette.accent)
        .disabled(parent == nil)
        .help(parent == nil ? "The original chat is unavailable" : "Open \(title) · Branched at message \(origin.messageCount)")
        .accessibilityLabel("Branched from \(title) at message \(origin.messageCount)")
    }
}
