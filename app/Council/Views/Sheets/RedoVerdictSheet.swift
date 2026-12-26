import SwiftUI
import CouncilCore

struct RedoVerdictSheet: View {
    let source: SessionSummary
    let sessions: SessionsModel
    let factory: RunFactory
    let moderators: [CouncilConfig.Member]
    @Environment(\.dismiss) private var dismiss
    @State private var moderator: String
    @State private var creating = false
    @State private var error: String?

    init(source: SessionSummary, preferred: String?, sessions: SessionsModel, factory: RunFactory) {
        self.source = source
        self.sessions = sessions
        self.factory = factory
        let available = factory.config.orderedMembers.filter(\.isAvailable)
        moderators = available
        let choice = [preferred, factory.config.defaults.moderator].compactMap { $0 }
            .first { name in available.contains { $0.name == name } }
        _moderator = State(initialValue: choice ?? available.first?.name ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Redo verdict").font(Typography.title2)
            Text(source.displayTitle).font(Typography.headline).lineLimit(2)
            Text("Only the moderator will run. They’ll review the original question and each member’s latest successful answer. Council saves the new verdict separately.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if moderators.isEmpty {
                Text("No moderator is available. Check your member settings.").foregroundStyle(Palette.vermilion)
            } else {
                Picker("Moderator", selection: $moderator) {
                    ForEach(moderators) { Text($0.label).tag($0.name) }
                }
                .disabled(creating)
            }
            if let error {
                Text(error).font(Typography.callout).foregroundStyle(Palette.vermilion)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if creating { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") { dismiss() }
                    .buttonStyle(QuietButtonStyle()).keyboardShortcut(.cancelAction).disabled(creating)
                Button("Run moderator", action: create)
                    .buttonStyle(MintButtonStyle()).keyboardShortcut(.defaultAction)
                    .disabled(creating || moderator.isEmpty)
            }
        }
        .padding(24)
        .frame(width: 460)
        .font(Typography.body)
        .background(Palette.surface)
        .tint(Palette.accent)
        .interactiveDismissDisabled(creating)
    }

    private func create() {
        guard !creating, !moderator.isEmpty else { return }
        creating = true
        error = nil
        Task { [factory, source, moderator] in
            do {
                let directory = try await Task.detached(priority: .userInitiated) {
                    try factory.redoVerdict(from: source.directory, moderator: moderator)
                }.value
                dismiss()
                if sessions.selectedID == source.id {
                    await sessions.select(newSessionAt: directory, startImmediately: true)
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
