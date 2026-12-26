import SwiftUI
import CouncilCore

/// Top bar of the detail pane: title, member avatars, and the live/not-running state.
struct SessionHeader: View {
    let vm: SessionViewModel
    var subtitle: String

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(vm.title).font(Typography.font(22, .bold)).tracking(-0.45)
                    .foregroundStyle(Palette.ink).lineLimit(1).help(vm.title)
                Text(subtitle).font(Typography.callout).foregroundStyle(Palette.secondaryText).lineLimit(1)
            }
            Spacer()
            HStack(spacing: -8) {
                ForEach(vm.agents) { a in
                    Avatar(label: a.label, color: Palette.member(a.colorIndex), size: 28, image: a.avatar)
                        .overlay(Circle().stroke(Palette.surface, lineWidth: 2))
                        .help("\(a.label) · \(a.status.label)")
                }
            }
            Button { SessionExport.export(vm.summary) } label: {
                Image(systemName: "square.and.arrow.up")
            }
            .buttonStyle(QuietButtonStyle())
            .accessibilityLabel("Export session")
            .help("Export the whole session as an HTML page")
            if vm.isLive {
                Button("Stop members") { vm.stopMembers() }
                    .buttonStyle(QuietButtonStyle())
                    .help("Terminate this session's members")
            }
            if vm.detailMode != .conversation {
                Button { vm.detailMode = .conversation } label: {
                    Label(vm.summary.kind == .chat ? "Back to chat" : "Back to verdict", systemImage: "arrow.left")
                        .font(Typography.bodyMedium).padding(.horizontal, 11).frame(height: 32).councilEdge()
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 26)
        .padding(.top, 18).padding(.bottom, 14)
    }
}
