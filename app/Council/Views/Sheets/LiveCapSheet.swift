import SwiftUI
import CouncilCore

/// Three sessions may have members running at once — enough terminals to follow, few enough that forgotten
/// ones cannot pile up. When a fourth is asked for, this says which hold the slots and offers to free one,
/// rather than refusing and leaving the user to find them. Verdict runs count against the same cap as chats,
/// so this list holds both and has to say which is which.
///
/// It takes the rows rather than the view model: everything it needs is a title and a list, and a sheet that
/// depends on nothing live can be rendered on its own by the snapshot harness.
struct LiveCapSheet: View {
    typealias Row = (id: String, title: String, members: Int, since: Date?, kind: SessionKind)

    let title: String
    let sessions: [Row]
    let onTake: (String) -> Void
    let dismiss: () -> Void

    var body: some View {
        SheetForm(title: "\(LiveSessions.cap) sessions running",
                  detail: "Stop one session to start “\(title)”. Everything already written stays saved.",
                  width: 620) {
            SheetGroup(showsDividers: false) {
                ForEach(sessions, id: \.id) { session in
                    HStack(spacing: 12) {
                        IconView(session.kind == .verdict ? .verdict : .chat, size: 17)
                            .foregroundStyle(SheetStyle.detail)
                            .frame(width: 30, height: 30)
                            .background(SheetStyle.control, in: RoundedRectangle(cornerRadius: 7))
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(verbatim: session.title).lineLimit(2).help(session.title)
                                .fixedSize(horizontal: false, vertical: true)
                            Text(description(session))
                                .font(Typography.body).foregroundStyle(SheetStyle.detail)
                        }
                        Spacer(minLength: 0)
                        Button("Stop and switch") { onTake(session.id); dismiss() }
                            .buttonStyle(SheetButtonStyle(kind: .inline)).fixedSize()
                            .accessibilityLabel("Stop \(session.title) and start \(title)")
                    }
                    .sheetRow()
                }
            }
        } actions: {
            HStack {
                Spacer()
                Button("Cancel", action: dismiss)
                    .buttonStyle(SheetButtonStyle()).keyboardShortcut(.cancelAction)
            }
        }
    }

    private func description(_ session: Row) -> String {
        let type = session.kind == .verdict ? "Verdict" : "Chat"
        let count = "\(session.members) member\(session.members == 1 ? "" : "s")"
        return [type, count, session.since.map { "Running \(Formatters.relative($0))" }]
            .compactMap { $0 }.joined(separator: " · ")
    }
}
