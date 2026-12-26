import SwiftUI
import CouncilCore

struct DecisionSheet: View {
    let vm: SessionViewModel
    let draft: DecisionDraft
    @Environment(\.dismiss) private var dismiss

    private enum Page { case library, editor, preview }
    @State private var page: Page
    @State private var entry: ProjectDecision
    @State private var store: DecisionStore?
    @State private var records: [ProjectDecision] = []
    @State private var selection: Set<UUID> = []
    @State private var pendingDelete: ProjectDecision?
    @State private var issue: String?
    @State private var writing = false

    init(vm: SessionViewModel, draft: DecisionDraft) {
        self.vm = vm
        self.draft = draft
        _page = State(initialValue: draft.initial == nil ? .library : .editor)
        _entry = State(initialValue: draft.initial ?? ProjectDecision())
    }

    private var original: ProjectDecision? { records.first { $0.id == entry.id } }
    private var selected: [ProjectDecision] { records.filter { selection.contains($0.id) } }
    private var title: String {
        switch page {
        case .library: "Project decisions"
        case .editor: original == nil ? "Save decision" : "Edit decision"
        case .preview: "Preview for this chat"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header
            Group {
                if store == nil {
                    if let issue {
                        ContentUnavailableView("Decisions unavailable", systemImage: "folder.badge.questionmark",
                                               description: Text(issue))
                    } else {
                        ProgressView()
                    }
                } else {
                    switch page {
                    case .library: library
                    case .editor: editor
                    case .preview: preview
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            if store != nil, let issue {
                Text(issue).font(Typography.callout).foregroundStyle(Palette.vermilion)
                    .fixedSize(horizontal: false, vertical: true)
            }
            controls
        }
        .padding(22)
        .frame(width: 570, height: min(550, (NSScreen.main?.visibleFrame.height ?? 800) - 96))
        .font(Typography.body)
        .foregroundStyle(Palette.ink)
        .background(Palette.surface)
        .tint(Palette.accent)
        .disabled(writing)
        .interactiveDismissDisabled(writing || page == .editor)
        .task {
            do {
                let (store, entries) = try await Task.detached(priority: .userInitiated) { [project = draft.project] in
                    let store = try DecisionStore(project: project)
                    return (store, try store.load())
                }.value
                records = entries
                self.store = store
            } catch { issue = error.localizedDescription }
        }
        .alert("Delete this decision?", isPresented: Binding(
            get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }
        ), presenting: pendingDelete) { record in
            Button("Delete", role: .destructive) { update { try $0.delete(record) } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("This removes it from this project’s saved decisions. Existing messages and drafts stay intact.")
        }
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 7) {
                    Image(systemName: "checkmark.seal.fill").foregroundStyle(Palette.gold)
                    Text(title)
                }
                .font(Typography.title2)
                if let path = store?.projectPath ?? draft.project {
                    Text(path).font(Typography.callout).foregroundStyle(Palette.secondaryText)
                        .lineLimit(1).truncationMode(.head).help(path)
                }
            }
            Spacer()
            if page == .library, store != nil {
                Button { edit(ProjectDecision()) } label: { Label("New decision", systemImage: "plus") }
                    .buttonStyle(QuietButtonStyle()).fixedSize()
            }
        }
    }

    @ViewBuilder private var library: some View {
        if records.isEmpty {
            ContentUnavailableView("No decisions yet", systemImage: "checkmark.seal",
                                   description: Text("Save a message or a selected passage, or write a new decision here."))
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(records) { record in
                        DecisionRow(record: record, selected: Binding(get: { selection.contains(record.id) }, set: { on in
                            if on { selection.insert(record.id) } else { selection.remove(record.id) }
                        }), edit: { edit(record) }, remove: { pendingDelete = record })
                    }
                }
            }
        }
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let source = entry.source {
                Label(source.attribution, systemImage: "quote.opening").lineLimit(1).help(source.attribution)
                    .font(Typography.calloutMedium).foregroundStyle(Palette.secondaryText)
            }
            field("Decision", text: $entry.decision)
            field("Reasoning", text: $entry.reasoning)
            field("Open objections", text: $entry.objections)
        }
    }

    private func field(_ label: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(Typography.headline)
            TextEditor(text: text)
                .font(Typography.font(14))
                .scrollContentBackground(.hidden)
                .padding(8)
                .councilEdge(radius: 8)
                .accessibilityLabel(label)
        }
    }

    private var preview: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(vm.draft.isEmpty ? "Add this text to the message box. You can edit it before sending."
                 : "Add this text after your existing draft. You can edit it before sending.")
                .foregroundStyle(Palette.secondaryText)
            ScrollView {
                Text(verbatim: ProjectDecision.context(selected))
                    .lineSpacing(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .padding(14)
            }
            .councilEdge()
        }
    }

    private var controls: some View {
        HStack(spacing: 14) {
            if writing { ProgressView().controlSize(.small) }
            else if store != nil {
                Text(page == .preview ? "Nothing is sent until you press Send." : "Saved on this Mac for chats in this folder.")
                    .font(Typography.callout).foregroundStyle(Palette.secondaryText)
            }
            Spacer()
            Button(page == .preview ? "Back" : page == .editor && store != nil ? "Cancel" : "Close") {
                if page == .library || draft.initial != nil || store == nil { dismiss() }
                else { page = .library; issue = nil }
            }
            .buttonStyle(QuietButtonStyle())
            .keyboardShortcut(.cancelAction)
            if store != nil {
                switch page {
                case .library:
                    if !records.isEmpty {
                        Button(selection.isEmpty ? "Preview" : "Preview (\(selection.count))") { page = .preview; issue = nil }
                            .buttonStyle(MintButtonStyle()).disabled(selection.isEmpty)
                    }
                case .editor:
                    Button(original == nil ? "Save decision" : "Save changes") {
                        update { [entry, original] in try $0.save(entry, replacing: original) }
                    }
                    .buttonStyle(MintButtonStyle())
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(!entry.hasDecision)
                case .preview:
                    Button("Add to draft", action: insert)
                        .buttonStyle(MintButtonStyle()).disabled(selection.isEmpty)
                }
            }
        }
        .frame(minHeight: 32)
    }

    private func edit(_ record: ProjectDecision) {
        entry = record
        issue = nil
        page = .editor
    }

    private func validate(_ store: DecisionStore) throws {
        guard vm.summary.id == draft.sessionID else { throw DecisionStore.Issue.projectChanged }
        try store.validate(project: vm.cwd)
    }

    private func update(_ operation: @escaping @Sendable (DecisionStore) throws -> [ProjectDecision]) {
        guard let store, !writing else { return }
        writing = true
        issue = nil
        Task {
            defer { writing = false }
            do {
                try validate(store)
                records = try await Task.detached(priority: .userInitiated) { try operation(store) }.value
                selection.formIntersection(records.map(\.id))
                if draft.initial != nil { dismiss() } else { page = .library }
            } catch { issue = error.localizedDescription }
        }
    }

    private func insert() {
        guard let store, !selected.isEmpty, !writing else { return }
        writing = true
        Task {
            defer { writing = false }
            do {
                let text = try await Task.detached(priority: .userInitiated) { [selected, project = vm.cwd] in
                    try store.confirmedContext(selected, project: project)
                }.value
                try validate(store)
                vm.insertInComposer(text)
                dismiss()
            } catch { issue = error.localizedDescription }
        }
    }
}

private struct DecisionRow: View {
    let record: ProjectDecision
    @Binding var selected: Bool
    let edit: () -> Void
    let remove: () -> Void
    @State private var expanded = false

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Toggle("Select decision", isOn: $selected).toggleStyle(.checkbox).labelsHidden().padding(.top, 6)
                .accessibilityLabel("Select \(record.decision.prefix(70))")
            VStack(alignment: .leading, spacing: 6) {
                Button { expanded.toggle() } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(verbatim: record.decision).font(Typography.font(14, .semibold))
                            .lineLimit(expanded ? nil : 2)
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                            .font(.system(size: 11)).foregroundStyle(Palette.secondaryText)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(expanded ? "Collapse decision" : "Show full decision and reasoning")
                if expanded {
                    detail("Reasoning", record.reasoning)
                    detail("Open objections", record.objections)
                }
                Text([record.source?.attribution, record.created.formatted(date: .abbreviated, time: .omitted)]
                    .compactMap { $0 }.joined(separator: " · "))
                    .font(Typography.callout).foregroundStyle(Palette.secondaryText)
                    .lineLimit(expanded ? nil : 1)
            }
            .padding(.vertical, 5)
            HStack(spacing: 2) {
                Button(action: edit) { Image(systemName: "pencil") }.help("Edit decision").accessibilityLabel("Edit decision")
                Button(action: remove) { Image(systemName: "trash") }.help("Delete decision").accessibilityLabel("Delete decision")
            }
            .buttonStyle(QuietButtonStyle())
        }
        .padding(12)
        .councilEdge()
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(selected ? Palette.accent : .clear))
    }

    @ViewBuilder private func detail(_ title: String, _ text: String) -> some View {
        if !text.isEmpty {
            Text(title).font(Typography.calloutSemibold).foregroundStyle(Palette.secondaryText).padding(.top, 4)
            Text(verbatim: text).textSelection(.enabled)
        }
    }
}
