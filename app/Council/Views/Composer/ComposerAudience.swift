import SwiftUI
import CouncilCore

/// Keep the normal state to one quiet line. More detail appears only when the
/// user needs to decide what to do with a name or an unavailable recipient.
struct ComposerAudience: View {
    @Bindable var vm: SessionViewModel
    let route: ComposerRouting
    let picking: Bool
    let correct: (ComposerTextView.Correction) -> Void
    let confirm: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if case .budget(let count) = route.command {
                Text("Set the reply budget to \(count) per member").font(Typography.subheadline)
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(summary).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                        .help(details).accessibilityLabel(details)
                    Spacer(minLength: 0)
                    if route.wrapping {
                        Text("Wrap up").foregroundStyle(Palette.accent)
                    } else {
                        Toggle("Ask independently", isOn: $vm.askIndependently)
                            .toggleStyle(.checkbox).controlSize(.small)
                            .font(Typography.subheadlineSemibold)
                            .foregroundStyle(vm.askIndependently ? Palette.accent : Palette.secondaryText)
                            .disabled(!vm.askIndependently && !route.canAskIndependently)
                            .help(independentHelp).accessibilityHint(independentHelp)
                            .fixedSize()
                    }
                }
                if !route.muted.isEmpty || !route.unavailable.isEmpty {
                    HStack(spacing: 8) {
                        if let name = route.muted.first {
                            Text("Muted \(handles(route.muted))").lineLimit(2)
                            Button("Unmute @\(name)") { vm.setMuted(name, false) }
                        }
                        if !route.unavailable.isEmpty {
                            Text("Unavailable \(handles(route.unavailable))").lineLimit(2)
                        }
                    }
                }
                if !picking, !route.unknown.isEmpty {
                    unknownWarning
                } else if let problem, !picking || route.unknown.isEmpty,
                          !route.recipients.isEmpty || (route.muted.isEmpty && route.unavailable.isEmpty) {
                    Text(problem).foregroundStyle(Palette.ink)
                } else if vm.askIndependently && !route.wrapping && !picking {
                    Text("Separate first answers. Choose Discuss to compare them.")
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 4).padding(.vertical, 2)
        .font(Typography.subheadline)
        .foregroundStyle(Palette.secondaryText)
        .buttonStyle(.link)
        .tint(Palette.accent)
    }

    private var independentHelp: String {
        route.canAskIndependently || vm.askIndependently
            ? "For this message, each member answers before seeing the others’ replies. Discuss starts a comparison."
            : "Choose at least two available members to ask independently."
    }

    private var problem: String? { route.problem(independently: vm.askIndependently) }

    private func handles(_ names: [String]) -> String {
        names.map { "@" + $0 }.joined(separator: ", ")
    }

    private var summary: String {
        var parts = [String]()
        if route.recipients.isEmpty {
            parts.append("No recipients")
        } else if picking && !route.unknown.isEmpty {
            parts.append("Choose a member")
        } else {
            let verb = route.unknown.isEmpty ? "Asks" : "Would ask"
            parts.append("\(verb) \(handles(route.recipients))")
            if !route.mentions.to.isEmpty { parts.append("Replies are shared") }
            if !route.starting.isEmpty {
                let action = vm.wasLive ? "Resumes" : "Starts"
                parts.append(route.starting == route.members ? "\(action) everyone" : "\(action) \(handles(route.starting))")
            }
        }
        return parts.joined(separator: "  ·  ")
    }

    private var details: String {
        var text = summary
        if !route.mentions.to.isEmpty {
            text += ". Direct replies are visible in this chat."
        }
        if !route.starting.isEmpty && !route.recipients.isEmpty {
            text += " Sending opens terminals for \(handles(route.starting))."
        }
        return text
    }

    @ViewBuilder
    private var unknownWarning: some View {
        if let token = route.unknown.first {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle").accessibilityHidden(true)
                Text("Unknown \(handles(route.unknown.map(\.spelling)))")
                    .foregroundStyle(Palette.ink).lineLimit(2)
                if let name = route.suggestedMember {
                    Button("Use @\(name)") {
                        correct(.init(original: route.text, range: NSRange(token.range, in: route.text),
                                      replacement: "@" + name))
                    }
                    .accessibilityLabel("Replace @\(token.spelling) with @\(name)")
                    .font(Typography.subheadlineSemibold).foregroundStyle(Palette.accent)
                    .fixedSize()
                }
                Spacer(minLength: 0)
                if problem == nil {
                    let label = route.recipients == route.members ? "Send to everyone" : "Send as written"
                    Button(label, action: confirm)
                        .foregroundStyle(Palette.accent)
                        .help("Keep the text unchanged and ask \(handles(route.recipients))")
                        .accessibilityHint("Keep the text unchanged and ask \(handles(route.recipients))")
                        .fixedSize()
                }
            }
        }
    }
}
