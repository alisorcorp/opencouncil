import SwiftUI
import AppKit
import CouncilCore

/// Asking the council: a question, who answers it, who merges the answers, and how the run is shaped. The
/// roster is `council.toml`'s; only members the app can host as terminals can be picked, because a run it
/// cannot finish is worse than one it never started (R16).
struct NewVerdictSheet: View {
    let paths: CouncilPaths
    /// Called with the directory of the run that was created.
    let onCreate: (URL) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var question = ""
    @FocusState private var editingQuestion: Bool
    @State private var folder: URL
    @State private var selected: Set<String> = []
    @State private var moderator = ""
    @State private var rounds = 1
    @State private var anonymous = false
    @State private var attachments: [URL] = []
    @State private var config: CouncilConfig?
    @State private var error: String?

    init(paths: CouncilPaths, defaultFolder: URL? = nil, onCreate: @escaping (URL) -> Void) {
        self.paths = paths
        self.onCreate = onCreate
        _folder = State(initialValue: defaultFolder ?? paths.root)
    }

    private var members: [CouncilConfig.Member] { config?.orderedMembers ?? [] }
    /// The moderator merges the answers; it does not have to be at the table, but it does need a terminal.
    private var moderators: [CouncilConfig.Member] { members.filter(\.isAvailable) }
    private var canCreate: Bool {
        !question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && selected.count >= 2 && !moderator.isEmpty
    }

    var body: some View {
        SheetForm(title: "Ask the council",
                  detail: "Members answer independently. The moderator combines their answers into a verdict.",
                  error: error) {
            VStack(alignment: .leading, spacing: SheetStyle.fieldGap) {
                HStack {
                    Text("Question").font(SheetStyle.section).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button(action: pickFiles) { Label("Attach…", systemImage: "paperclip") }
                        .buttonStyle(SheetButtonStyle()).fixedSize()
                        .accessibilityLabel("Attach files")
                }
                .padding(.horizontal, SheetStyle.inset)
                TextField("Question", text: $question,
                          prompt: Text("What should the council decide?").foregroundColor(SheetStyle.detail),
                          axis: .vertical)
                    .labelsHidden().textFieldStyle(.plain)
                    .lineLimit(5...10)
                    .focused($editingQuestion)
                    .defaultFocus($editingQuestion, true)
                    .padding(SheetStyle.inset)
                    .sheetPanel(focused: editingQuestion)
                filesAndFolder
            }

            SheetGroup(title: "Members", detail: "Choose at least two members to answer your question.",
                       trailing: "\(selected.count) of \(members.count) selected") {
                MemberChoices(members: members, selected: $selected)
            }

            SheetGroup(title: "Verdict settings") {
                SheetPicker(label: "Moderator", value: config?.members[moderator]?.label ?? "Unavailable",
                            selection: $moderator) {
                    ForEach(moderators) { Text($0.label).tag($0.name) }
                }
                .disabled(moderators.isEmpty)
                SheetStepper(label: "Rounds", value: $rounds, range: 1...4)
                    .help("Extra rounds let members critique each other’s answers and revise.")
                Toggle(isOn: $anonymous) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Anonymous answers")
                        Text(anonymous
                             ? "Members and the moderator see aliases. You see who wrote each answer."
                             : "Hide member names from each other and the moderator.")
                            .font(Typography.body).foregroundStyle(SheetStyle.detail)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .toggleStyle(SheetToggleStyle())
            }
        } actions: {
            SheetActions(title: "Ask the council", summary: summary, disabled: !canCreate, action: create)
        }
        .onAppear(perform: load)
    }

    private var filesAndFolder: some View {
        SheetGroup {
            ForEach(attachments, id: \.self) { url in
                HStack(spacing: 10) {
                    Image(systemName: "doc").foregroundStyle(SheetStyle.detail)
                    Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle).help(url.path)
                    Spacer()
                    Button { attachments.removeAll { $0 == url } } label: { Image(systemName: "xmark") }
                        .buttonStyle(QuietButtonStyle()).help("Remove attachment")
                        .accessibilityLabel("Remove \(url.lastPathComponent)")
                }
                .sheetRow()
            }
            SheetFolder(paths: paths, folder: $folder)
                .help("Choose a familiar folder to avoid first-time trust prompts.")
        }
    }

    private var summary: String {
        if selected.count < 2 { return "Pick at least two members." }
        if moderator.isEmpty { return "Choose a moderator." }
        guard canCreate else { return "Enter a question to get started." }
        let n = selected.count
        return "\(n) members · \(rounds) round\(rounds == 1 ? "" : "s") · starts immediately"
    }

    private func load() {
        do {
            let cfg = try CouncilConfig.load(from: paths.configFile)
            config = cfg
            rounds = max(cfg.defaults.rounds, 1)
            anonymous = cfg.defaults.anonymous
            let defaults = cfg.defaults.members.isEmpty ? cfg.chat.members : cfg.defaults.members
            selected = Set(defaults.filter { cfg.members[$0]?.isAvailable ?? false })
            let preferred = cfg.defaults.moderator.flatMap { cfg.members[$0]?.isAvailable == true ? $0 : nil }
            moderator = preferred ?? cfg.memberOrder.first { cfg.members[$0]?.isAvailable ?? false } ?? ""
            // As in the chat sheet: the config decides until this person has chosen for themselves. A run
            // needs two members, so a remembered pair that has shrunk below that keeps the config's answer.
            if let last = SheetMemory.load(SheetMemory.Verdict.self, key: SheetMemory.verdictKey) {
                let offered = SheetMemory.stillOffered(last.members, in: cfg)
                if offered.count >= 2 { selected = Set(offered) }
                if let saved = SheetMemory.stillOffered([last.moderator], in: cfg).first { moderator = saved }
                if (1...4).contains(last.rounds) { rounds = last.rounds }
                anonymous = last.anonymous
            }
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func pickFiles() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Attach"
        if panel.runModal() == .OK {
            for url in panel.urls where !attachments.contains(url) { attachments.append(url) }
        }
    }

    private func create() {
        guard canCreate, let config else { return }
        do {
            let factory = RunFactory(paths: paths, config: config)
            let order = config.memberOrder.filter { selected.contains($0) }
            let dir = try factory.create(question: question, members: order, moderator: moderator,
                                         rounds: rounds, anonymous: anonymous, attachments: attachments)
            SheetMemory.save(SheetMemory.Verdict(members: order, moderator: moderator, rounds: rounds,
                                                 anonymous: anonymous), key: SheetMemory.verdictKey)
            // Where the members work is app-owned state, so it goes in app.json next to the CLI's config.json
            // and survives a resume.
            try SessionAppState.update(in: dir) { $0.cwdOverride = folder.path }
            // The members' own directory is written now, so a run created here is startable even if
            // council.toml changes before anybody presses Ask.
            try factory.prepareSessions(in: dir, cwd: folder)
            onCreate(dir)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
