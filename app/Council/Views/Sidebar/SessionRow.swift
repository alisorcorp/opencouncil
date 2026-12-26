import SwiftUI
import CouncilCore

struct SessionRow: View {
    static let height: CGFloat = 36

    let session: SessionSummary
    let unread: Int
    let isSelected: Bool
    let live: LiveSessions?
    let current: SessionViewModel?
    let sessions: SessionsModel
    let action: () -> Void

    private var subtitle: String {
        let count = session.memberOrder.count
        let members = "\(count) member\(count == 1 ? "" : "s")"
        switch session.kind {
        case .chat:
            let n = session.messageCount
            return "\(members) · \(n) message\(n == 1 ? "" : "s")"
        case .verdict:
            if let s = session.score { return "Consensus \(s)/100 · \(members)" }
            return session.hasVerdict ? "Verdict · \(members)" : "No verdict yet"
        }
    }

    private var isLive: Bool {
        live?.runtime(for: session.id) != nil || live?.verdict(for: session.id) != nil
    }

    private var details: String {
        var parts = [subtitle]
        if isLive { parts.append("Members running") }
        if unread > 0 { parts.append("\(unread) unread") }
        if let date = session.lastActivity { parts.append(Formatters.relative(date)) }
        return parts.joined(separator: " · ")
    }

    private var icon: String {
        session.kind == .chat ? "bubble.left.and.bubble.right" : "checkmark.bubble"
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: icon)
                    .font(.system(size: 13))
                    .foregroundStyle(isSelected ? Palette.accent : Palette.secondaryText)
                    .frame(width: 16)
                Text(verbatim: session.displayTitle)
                    .font(Typography.font(13.5, unread > 0 ? .semibold : .medium))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if isLive {
                    Circle().fill(Palette.accent)
                        .frame(width: 6, height: 6)
                        .help("Members running")
                }
                if unread > 0 {
                    Text(unread > 99 ? "99+" : "\(unread)")
                        .font(Typography.tabular(10, .bold))
                        .foregroundStyle(Palette.actionInk)
                        .padding(.horizontal, 5)
                        .frame(minWidth: 17, minHeight: 17)
                        .background(Palette.mint, in: Capsule())
                        .fixedSize()
                } else if let score = session.score {
                    Text("\(score)")
                        .font(Typography.tabular(11, .medium))
                        .foregroundStyle(Palette.faintText)
                        .fixedSize()
                }
            }
            .modifier(SidebarRowStyle(isSelected: isSelected, height: Self.height))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(session.displayTitle)
        .accessibilityValue(details)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .help("\(session.displayTitle)\n\(details)")
        .contextMenu { SessionActions(session: session, live: live, current: current, sessions: sessions) }
    }
}
