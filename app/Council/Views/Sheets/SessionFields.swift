import SwiftUI
import CouncilCore

struct SheetNameField: View {
    let label: String
    let prompt: String
    @Binding var text: String
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 18) {
            Text(label).fixedSize()
            TextField(label, text: $text, prompt: Text(prompt).foregroundColor(SheetStyle.detail))
                .labelsHidden().textFieldStyle(.plain).focused($focused)
                .padding(.horizontal, 10).frame(height: 32)
                .background(SheetStyle.control, in: RoundedRectangle(cornerRadius: 7))
                .overlay {
                    RoundedRectangle(cornerRadius: 7)
                        .strokeBorder(focused ? Palette.accent : SheetStyle.divider)
                        .allowsHitTesting(false)
                }
        }
        .sheetRow()
        .defaultFocus($focused, true)
    }
}

struct SheetFolder: View {
    let paths: CouncilPaths
    @Binding var folder: URL

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Working folder")
                    Text(verbatim: folder.path).font(Typography.body).foregroundStyle(SheetStyle.detail)
                        .lineLimit(1).truncationMode(.head).help(folder.path)
                }
                Spacer(minLength: 0)
                Button("Choose…", action: pickFolder).buttonStyle(SheetButtonStyle()).fixedSize()
                    .accessibilityLabel("Choose working folder")
            }
            if paths.exposesCouncilRoot(folder) || CouncilPaths.holdsConfig(folder) {
                Label("This folder includes Council’s settings and hook scripts. Choose another folder unless you intend to work on Council.",
                      systemImage: "exclamationmark.triangle")
                    .font(Typography.body).foregroundStyle(SheetStyle.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .sheetRow()
    }

    private func pickFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = folder
        panel.prompt = "Use folder"
        if panel.runModal() == .OK, let url = panel.url { folder = url }
    }
}

/// The roster is shared by both ways of starting a conversation and by the branch picker.
struct MemberChoices: View {
    let members: [CouncilConfig.Member]
    @Binding var selected: Set<String>
    var writer: String? = nil
    var adding = false

    var body: some View {
        if members.isEmpty {
            Text("No members in council.toml").foregroundStyle(SheetStyle.detail).sheetRow()
        }
        ForEach(members) { member in
            let isOn = Binding(
                get: { selected.contains(member.name) },
                set: { on in
                    if on { selected.insert(member.name) } else { selected.remove(member.name) }
                })
            Toggle(isOn: isOn) {
                HStack(spacing: 12) {
                    Avatar(label: member.label, color: Palette.mutedIcon, size: 30,
                           image: AvatarCatalog.imageName(member: member.name, backend: member.backendName, model: member.model))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: member.label).lineLimit(1)
                        Text(verbatim: adding ? "@\(member.name)" : member.detail)
                            .font(Typography.body).foregroundStyle(SheetStyle.detail).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    if isOn.wrappedValue, let writer {
                        let role: ChatConfig.Role = writer == member.name ? .writer : .reviewer
                        Label(role.label, systemImage: role == .writer ? "pencil" : "eye")
                            .foregroundStyle(role == .writer ? Palette.accent : SheetStyle.detail)
                            .font(Typography.calloutMedium).fixedSize()
                    }
                }
            }
            .toggleStyle(SheetToggleStyle(checkbox: adding))
            .disabled(!member.isAvailable)
            .help(member.isAvailable ? member.model : "\(member.backendName) members have no terminal to run in")
        }
    }
}

struct SheetToggleStyle: ToggleStyle {
    var checkbox = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var enabled
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: 14) {
                configuration.label
                if checkbox {
                    Image(systemName: configuration.isOn ? "checkmark.square.fill" : "square")
                        .font(.system(size: 17))
                        .foregroundStyle(configuration.isOn ? Palette.accent : Palette.mutedIcon)
                } else {
                    Capsule()
                        .fill(configuration.isOn ? SheetStyle.onTrack : SheetStyle.offTrack)
                        .frame(width: 33, height: 20)
                        .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                            Circle().fill(.white).frame(width: 14, height: 14).padding(3)
                        }
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: configuration.isOn)
                }
            }
            .sheetRow()
            .background(hovering && enabled ? Palette.hover : .clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityRepresentation {
            if checkbox {
                Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.checkbox)
            } else {
                Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.switch)
            }
        }
    }
}

private extension CouncilConfig.Member {
    var detail: String {
        guard isAvailable else { return "\(backendName) · no terminal, not available in the app" }
        if backend == .agy { return "@\(name) · Google AI Pro · Antigravity CLI · Extra High" }
        if backend == .dsh { return "@\(name) · OpenRouter · DeepSeek Flash Latest · Web search" }
        return model.isEmpty ? "@\(name)" : "@\(name) · \(model)"
    }
}
