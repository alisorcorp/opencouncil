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
        SheetForm(title: "Redo verdict",
                  detail: "Only the moderator runs again. They review the original question and each member’s latest successful answer.",
                  width: 596, error: error) {
            SheetGroup {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Original question").font(Typography.body).foregroundStyle(SheetStyle.detail)
                    Text(verbatim: source.displayTitle).lineLimit(3).help(source.displayTitle)
                }
                .sheetRow()
                if moderators.isEmpty {
                    Text("No moderator is available. Check your member settings.")
                        .foregroundStyle(SheetStyle.warning).sheetRow()
                } else {
                    SheetPicker(label: "Moderator", value: factory.config.members[moderator]?.label ?? moderator,
                                selection: $moderator) {
                        ForEach(moderators) { Text($0.label).tag($0.name) }
                    }
                    .disabled(creating)
                }
            }
        } actions: {
            SheetActions(title: "Run moderator", summary: "The new verdict is saved separately.",
                         busy: creating, disabled: moderator.isEmpty, action: create)
        }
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
