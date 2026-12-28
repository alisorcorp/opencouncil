import SwiftUI
import CouncilCore

struct DecisionSheet: View {
    let vm: SessionViewModel
    let draft: DecisionDraft
    @Environment(\.dismiss) private var dismiss
    @Environment(\.councilSheetHeight) private var heightLimit

    private enum Page { case library, editor, preview }
    @State private var page: Page
    @State private var entry: ProjectDecision
    @State private var store: DecisionStore?
    @State private var records: [ProjectDecision] = []
    @State private var selection: Set<UUID> = []
    @State private var pendingDelete: ProjectDecision?
    @State private var issue: String?
    @State private var writing = false
    @FocusState private var activeField: String?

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

    private var height: CGFloat { min(heightLimit, page == .editor ? 820 : 650) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.leading, SheetStyle.margin + SheetStyle.inset)
                .padding(.trailing, SheetStyle.margin)
                .padding(.top, SheetStyle.top).padding(.bottom, 28)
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
            .padding(.horizontal, SheetStyle.margin)
            .padding(.bottom, 28)
            controls.sheetFooter(error: store == nil ? nil : issue)
        }
        .frame(width: 720)
        .frame(idealHeight: height, maxHeight: height)
        .sheetSurface()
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
                Text(title).font(SheetStyle.title).accessibilityAddTraits(.isHeader)
                if let path = store?.projectPath ?? draft.project {
                    Text(verbatim: path).font(SheetStyle.label).foregroundStyle(SheetStyle.detail)
                        .lineLimit(1).truncationMode(.head).help(path)
                }
            }
            Spacer()
            if page == .library, store != nil {
                Button { edit(ProjectDecision()) } label: { Label("New decision", systemImage: "plus") }
                    .buttonStyle(SheetButtonStyle()).fixedSize()
            }
        }
    }

    @ViewBuilder private var library: some View {
        if records.isEmpty {
            ContentUnavailableView("No decisions yet", systemImage: "checkmark.seal",
                                   description: Text("Save a message or a selected passage, or write a new decision here."))
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(records) { record in
                        if record.id != records.first?.id { SheetDivider().padding(.horizontal, SheetStyle.inset) }
                        DecisionRow(record: record, selected: Binding(get: { selection.contains(record.id) }, set: { on in
                            if on { selection.insert(record.id) } else { selection.remove(record.id) }
                        }), edit: { edit(record) }, remove: { pendingDelete = record })
                    }
                }
                .sheetPanel()
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    private var editor: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                field("Decision", prompt: "What did you decide?", text: $entry.decision,
                      detail: entry.source?.attribution, height: 154)
                field("Reasoning", prompt: "Why did you choose this approach?", text: $entry.reasoning)
                field("Open objections", prompt: "What concerns remain?", text: $entry.objections)
            }
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    private func field(_ label: String, prompt: String, text: Binding<String>,
                       detail: String? = nil, height: CGFloat = 125) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text(label).font(SheetStyle.section).accessibilityAddTraits(.isHeader)
                if let detail {
                    Text(verbatim: detail).lineLimit(1).help(detail)
                        .font(SheetStyle.label).foregroundStyle(SheetStyle.detail)
                }
            }
            .padding(.horizontal, SheetStyle.inset)
            TextEditor(text: text)
                .font(SheetStyle.label)
                .focused($activeField, equals: label)
                .scrollContentBackground(.hidden)
                .padding(.horizontal, 11).padding(.vertical, SheetStyle.inset)
                .frame(height: height)
                .overlay(alignment: .topLeading) {
                    if text.wrappedValue.isEmpty {
                        Text(prompt).foregroundStyle(SheetStyle.detail)
                            .padding(SheetStyle.inset).allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
                .sheetPanel(focused: activeField == label)
                .accessibilityLabel(label)
        }
    }

    private var preview: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(vm.draft.isEmpty ? "Add this text to the message box. You can edit it before sending."
                 : "Add this text after your existing draft. You can edit it before sending.")
                .font(Typography.body).foregroundStyle(SheetStyle.detail)
                .padding(.horizontal, SheetStyle.inset)
            ScrollView {
                Text(verbatim: ProjectDecision.context(selected))
                    .lineSpacing(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .padding(SheetStyle.inset)
            }
            .sheetPanel()
        }
    }

    private var controls: some View {
        HStack(spacing: 8) {
            if writing { ProgressView().controlSize(.small) }
            else if store != nil {
                Text(page == .preview ? "Nothing is sent until you press Send." : "Saved on this Mac for chats in this folder.")
                    .font(Typography.body).foregroundStyle(SheetStyle.detail)
            }
            Spacer()
            Button(page == .preview ? "Back" : page == .editor && store != nil ? "Cancel" : "Close") {
                if page == .library || draft.initial != nil || store == nil { dismiss() }
                else { page = .library; issue = nil }
            }
            .buttonStyle(SheetButtonStyle(kind: .quiet))
            .keyboardShortcut(.cancelAction)
            if store != nil {
                switch page {
                case .library:
                    if !records.isEmpty {
                        Button(selection.isEmpty ? "Preview" : "Preview (\(selection.count))") { page = .preview; issue = nil }
                            .buttonStyle(SheetButtonStyle(kind: .primary)).disabled(selection.isEmpty)
                    }
                case .editor:
                    Button(original == nil ? "Save decision" : "Save changes") {
                        update { [entry, original] in try $0.save(entry, replacing: original) }
                    }
                    .buttonStyle(SheetButtonStyle(kind: .primary))
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(!entry.hasDecision)
                case .preview:
                    Button("Add to draft", action: insert)
                        .buttonStyle(SheetButtonStyle(kind: .primary)).disabled(selection.isEmpty)
                }
            }
        }
        .frame(minHeight: 34)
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
            Toggle("Select decision", isOn: $selected).toggleStyle(.checkbox).labelsHidden().padding(.top, 5)
                .accessibilityLabel("Select \(record.decision.prefix(70))")
            VStack(alignment: .leading, spacing: 6) {
                Button { expanded.toggle() } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(verbatim: record.decision).font(Typography.font(14, .medium))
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
                    .font(Typography.body).foregroundStyle(SheetStyle.detail)
                    .lineLimit(expanded ? nil : 1)
            }
            .padding(.vertical, 5)
            HStack(spacing: 2) {
                Button(action: edit) { Image(systemName: "pencil") }.help("Edit decision").accessibilityLabel("Edit decision")
                Button(action: remove) { Image(systemName: "trash") }.help("Delete decision").accessibilityLabel("Delete decision")
            }
            .buttonStyle(QuietButtonStyle())
        }
        .sheetRow()
        .background(selected ? Palette.accent.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 9))
    }

    @ViewBuilder private func detail(_ title: String, _ text: String) -> some View {
        if !text.isEmpty {
            Text(title).font(Typography.calloutSemibold).foregroundStyle(Palette.secondaryText).padding(.top, 4)
            Text(verbatim: text).textSelection(.enabled)
        }
    }
}
