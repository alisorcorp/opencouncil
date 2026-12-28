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

    var body: some View {
        SheetForm(title: "New chat", error: error) {
            SheetGroup {
                SheetNameField(label: "Name", prompt: "What is this chat about?", text: $title)
                    .onSubmit { if canCreate { create() } }
                SheetFolder(paths: paths, folder: $folder)
            }

            SheetGroup(title: "Members", detail: writer == nil
                       ? "Choose a single writer to give everyone else read-only access."
                       : "Only the writer can edit files. Reviewers can inspect changes and suggest fixes in chat.",
                       trailing: "\(selected.count) of \(members.count) selected") {
                SheetPicker(label: "Who can edit files", value: writerLabel, selection: $writer) {
                    Text("All members").tag(String?.none)
                    if let writer, writerMissing {
                        Text("Choose a writer…").tag(Optional(writer)).disabled(true)
                    }
                    ForEach(members.filter { selected.contains($0.name) }) { member in
                        Text("Only \(member.label)").tag(Optional(member.name))
                    }
                }
                .disabled(selected.count < 2 && writer == nil)
                MemberChoices(members: members, selected: $selected, writer: writer)
            }

            SheetGroup(title: "Chat settings", detail: "Check the member terminals for command approvals.") {
                if canChooseLeanClaude {
                    Toggle(isOn: $leanClaude) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Lean Claude launch")
                            Text("Skip MCP servers from personal and project settings for this chat.")
                                .font(Typography.body).foregroundStyle(SheetStyle.detail)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .toggleStyle(SheetToggleStyle())
                    .help("Keeps built-in tools, Council hooks and servers specified with --mcp-config.")
                }
                SheetPicker(label: "Reasoning effort", value: effortLabel(effort), selection: $effort) {
                    ForEach(Self.efforts, id: \.self) { Text(effortLabel($0)).tag($0) }
                }
                SheetStepper(label: "Replies per member, per message", value: $budget, range: 1...99)
            }
        } actions: {
            SheetActions(title: "Start chat", summary: summary, disabled: !canCreate, action: create)
        }
        .onAppear(perform: load)
    }

    private var writerLabel: String {
        guard let writer else { return "All members" }
        guard !writerMissing, let member = config?.members[writer] else { return "Choose a writer…" }
        return "Only \(member.label)"
    }

    private func effortLabel(_ level: String) -> String {
        level == "xhigh" ? "Extra high" : level.capitalized
    }

    private var summary: String {
        if writerMissing { return "Choose a writer from the selected members." }
        if writer != nil && selected.count < 2 { return "Select another member to review." }
        if selected.isEmpty { return "Pick at least one member." }
        guard canCreate else { return "Name the chat to get started." }
        let n = selected.count
        if writer != nil { return "1 writer · \(n - 1) reviewer\(n == 2 ? "" : "s")" }
        return "\(n) member\(n == 1 ? "" : "s") · briefed when the chat opens"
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
