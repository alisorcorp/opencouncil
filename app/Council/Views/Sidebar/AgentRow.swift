import SwiftUI
import CouncilCore

struct AgentRow: View {
    let agent: AgentInfo
    let isShowingTerminal: Bool
    let vm: SessionViewModel
    let action: () -> Void
    @State private var hovering = false

    private var role: ChatConfig.Role? { vm.config?.role(for: agent.name) }

    private var details: String {
        let effort = agent.backend == "dsh" ? "OpenRouter" : agent.effort
        return [role?.label, agent.status.label, effort].compactMap { $0 }.joined(separator: " · ")
    }

    private var terminalAction: String {
        isShowingTerminal ? "Back to the conversation" : "Show terminal"
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Avatar(label: agent.label, color: Palette.member(agent.colorIndex), size: 24, image: agent.avatar)
                    .overlay(Circle().strokeBorder(Palette.hairline))
                    .overlay(alignment: .bottomTrailing) {
                        if agent.status != .notRunning {
                            Circle().fill(Palette.status(agent.status))
                                .frame(width: 7, height: 7)
                                .overlay(Circle().stroke(Palette.surface, lineWidth: 1.5))
                        }
                    }

                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 5) {
                        Text(verbatim: agent.label)
                            .font(Typography.font(13.5, .medium))
                            .foregroundStyle(Palette.ink)
                            .lineLimit(1)
                        if role == .writer {
                            Image(systemName: "pencil")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(Palette.gold)
                                .help("Writer")
                        }
                    }
                    if agent.status != .notRunning && agent.status != .ready {
                        Text(agent.status.label)
                            .font(Typography.subheadline)
                            .foregroundStyle(Palette.secondaryText)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Image(systemName: "terminal")
                    .font(.system(size: 13))
                    .foregroundStyle(isShowingTerminal ? Palette.accent : Palette.faintText)
                    .opacity(isShowingTerminal || hovering ? 1 : 0)
            }
            .modifier(SidebarRowStyle(isSelected: isShowingTerminal, height: 41))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(agent.label)
        .accessibilityValue(details)
        .accessibilityHint(terminalAction)
        .accessibilityAddTraits(isShowingTerminal ? .isSelected : [])
        .help("\(agent.label) · \(details)\n\(terminalAction)")
        .contextMenu {
            Text(details)
            Button(terminalAction, action: action)
            if vm.summary.kind == .chat {
                Divider()
                if vm.isMuted(agent.name) {
                    Button("Unmute") { vm.setMuted(agent.name, false) }
                } else {
                    Button("Mute") { vm.setMuted(agent.name, true) }
                }
            }
        }
    }
}
