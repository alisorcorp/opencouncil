import SwiftUI
import AppKit
import CouncilCore

/// Starting a chat from the app: a name, the folder the members work in, and who is at the table. The roster
/// comes from `council.toml`; members whose backend has no terminal are shown but cannot be picked (R16).
struct NewChatSheet: View {
    let paths: CouncilPaths
    /// Called with the directory of the chat that was created.
    let onCreate: (URL) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var folder: URL
    @State private var selected: Set<String> = []
    @State private var writer: String?
    @State private var leanClaude = false
    @State private var effort = "medium"
    @State private var budget = 20
    @State private var config: CouncilConfig?
    @State private var error: String?

    static let efforts = ["default", "low", "medium", "high", "xhigh", "max"]

    init(paths: CouncilPaths, defaultFolder: URL? = nil, onCreate: @escaping (URL) -> Void) {
        self.paths = paths
        self.onCreate = onCreate
        _folder = State(initialValue: defaultFolder ?? paths.root)
    }

    private var members: [CouncilConfig.Member] { config?.orderedMembers ?? [] }
    private var canChooseLeanClaude: Bool {
        members.contains { member in
            selected.contains(member.name) && LaunchPlanner.canChooseLeanClaude(
                for: member.name, backend: member.backendName, chatArgs: member.chatArgs, writer: writer)
        }
    }
    private var writerMissing: Bool { writer.map { !selected.contains($0) } ?? false }
    private var canCreate: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !selected.isEmpty &&
            (writer == nil || (!writerMissing && selected.count > 1))
    }
    /// The working folder holds the config and hook code — a caution, not a block: working on Council itself is
    /// a real use, and it is what this project's own councils do.
    private var folderExposesCouncil: Bool {
        paths.exposesCouncilRoot(folder) || CouncilPaths.holdsConfig(folder)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("New chat").font(Typography.font(19, .bold))
                .padding(.horizontal, 22).padding(.top, 20).padding(.bottom, 14)

            Form {
                Section {
                    TextField("Name", text: $title, prompt: Text("What is this chat about?"))
                        .onSubmit { if canCreate { create() } }
                    LabeledContent("Folder") {
                        HStack(spacing: 8) {
                            Text(folder.path).lineLimit(1).truncationMode(.head).foregroundStyle(.secondary)
                            Spacer()
                            Button("Choose…", action: pickFolder)
                        }
                    }
                    if folderExposesCouncil {
                        Label("This folder includes Council’s settings and hook scripts. Choose a different folder unless you intend to work on Council.",
                              systemImage: "exclamationmark.triangle")
                            .font(Typography.caption).foregroundStyle(Palette.vermilion)
                    }
                }

                Section {
                    Picker("Who can edit files", selection: $writer) {
                        Text("All members").tag(String?.none)
                        if let writer, writerMissing {
                            Text("Choose a writer…").tag(Optional(writer)).disabled(true)
                        }
                        ForEach(members.filter { selected.contains($0.name) }) { member in
                            Text("Only \(member.label)").tag(Optional(member.name))
                        }
                    }
                    .disabled(selected.count < 2 && writer == nil)
                    ForEach(members) { member in
                        MemberToggle(member: member, isOn: Binding(
                            get: { selected.contains(member.name) },
                            set: { on in
                                if on { selected.insert(member.name) } else { selected.remove(member.name) }
                            }), role: writer.map { $0 == member.name ? .writer : .reviewer })
                    }
                    if members.isEmpty {
                        Text("No members in council.toml").foregroundStyle(.secondary)
                    }
                } header: {
                    Text("Members")
                } footer: {
                    Text(writer == nil
                         ? "Members can edit project files. Pick one writer to give everyone else read-only access."
                         : "In Council.app, only the writer can edit project files. Reviewers inspect changes independently and suggest fixes in chat.")
                        .font(Typography.subheadline).foregroundStyle(.secondary)
                }

                Section {
                    if canChooseLeanClaude {
                        Toggle(isOn: $leanClaude) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Lean Claude launch")
                                Text("Skip MCP servers from personal and project settings for this chat.")
                                    .font(Typography.caption).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .help("Keeps built-in tools, Council hooks and servers specified with --mcp-config.")
                    }
                    Picker("Reasoning effort", selection: $effort) {
                        ForEach(Self.efforts, id: \.self) { Text($0).tag($0) }
                    }
                    Stepper("Replies per member, per message: \(budget)", value: $budget, in: 1...99)
                } footer: {
                    Text("Check the member terminals for command approvals.")
                        .font(Typography.subheadline).foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)

            if let error {
                Text(error).font(Typography.callout).foregroundStyle(Palette.vermilion)
                    .padding(.horizontal, 22).padding(.bottom, 6)
            }

            HStack {
                Text(summary).font(Typography.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(QuietButtonStyle()).keyboardShortcut(.cancelAction)
                Button("Start chat", action: create)
                    .buttonStyle(MintButtonStyle())
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canCreate)
            }
            .padding(.horizontal, 22).padding(.vertical, 16)
        }
        // Fit launch settings alongside the standard roster on larger displays.
        // The grouped form stays scrollable on a laptop or with a longer roster.
        .frame(width: 560, height: min(800, (NSScreen.main?.visibleFrame.height ?? 800) - 96))
        .font(Typography.body)
        .background(Palette.surface)
        .tint(Palette.accent)
        .onAppear(perform: load)
    }

    private var summary: String {
        if writerMissing { return "Choose a writer from the selected members." }
        if writer != nil && selected.count < 2 { return "Select another member to review." }
        guard canCreate else { return "Name the chat and pick at least one member." }
        let n = selected.count
        if writer != nil { return "1 writer · \(n - 1) reviewer\(n == 2 ? "" : "s")" }
        return "\(n) member\(n == 1 ? "" : "s") · members are briefed when the chat opens"
    }

    private func load() {
        do {
            let cfg = try CouncilConfig.load(from: paths.configFile)
            config = cfg
            effort = cfg.chat.effort
            budget = cfg.chat.budget
            selected = Set(cfg.chat.members.filter { cfg.members[$0]?.isAvailable ?? false })
            // council.toml is the answer until this person has made one of their own.
            if let last = SheetMemory.load(SheetMemory.Chat.self, key: SheetMemory.chatKey) {
                let offered = SheetMemory.stillOffered(last.members, in: cfg)
                if !offered.isEmpty { selected = Set(offered) }
                if Self.efforts.contains(last.effort) { effort = last.effort }
                if last.budget > 0 { budget = last.budget }
                // Never promote a replacement member or grant everyone write access implicitly.
                // An unavailable previous writer puts the picker into its explicit choice state.
                writer = last.writer
            }
        } catch {
            self.error = error.localizedDescription
        }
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

    private func create() {
        guard canCreate, let config else { return }
        do {
            let factory = ChatSessionFactory(paths: paths, config: config)
            let order = config.memberOrder.filter { selected.contains($0) }
            let dir = try factory.create(title: title.trimmingCharacters(in: .whitespaces), members: order,
                                         cwd: folder, budget: budget, effort: effort, writer: writer,
                                         leanClaude: leanClaude)
            SheetMemory.save(SheetMemory.Chat(members: order, effort: effort, budget: budget, writer: writer),
                             key: SheetMemory.chatKey)
            onCreate(dir)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// One row of the member checklist: avatar, label, backend, and why it cannot be picked when it cannot.
struct MemberToggle: View {
    let member: CouncilConfig.Member
    @Binding var isOn: Bool
    var role: ChatConfig.Role? = nil

    var body: some View {
        Toggle(isOn: $isOn) {
            HStack(spacing: 9) {
                Avatar(label: member.label, color: Palette.mutedIcon, size: 22,
                       image: AvatarCatalog.imageName(member: member.name, backend: member.backendName, model: member.model))
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 7) {
                        Text(member.label).lineLimit(1)
                        if isOn, let role {
                            HStack(spacing: 4) {
                                Image(systemName: role == .writer ? "pencil" : "eye")
                                    .foregroundStyle(role == .writer ? Palette.gold : Palette.secondaryText)
                                Text(role.label).foregroundStyle(Palette.secondaryText)
                            }
                            .font(Typography.subheadlineSemibold).fixedSize()
                        }
                    }
                    Text(member.detail).font(Typography.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
        .disabled(!member.isAvailable)
        .help(member.isAvailable ? member.model : "\(member.backendName) members have no terminal to run in")
    }
}

private extension CouncilConfig.Member {
    var detail: String {
        guard isAvailable else { return "\(backendName) · no terminal, not available in the app" }
        if backend == .agy { return "Google AI Pro · Antigravity CLI · Extra High" }
        if backend == .dsh { return "OpenRouter · DeepSeek Flash Latest · Web search" }
        return model.isEmpty ? backendName : "\(backendName) · \(model)"
    }
}
