import SwiftUI
import CouncilCore

/// The field keeps keyboard focus while the selection moves through titles
/// and messages. The actor and all excerpts belong only to this presentation.
struct SidebarSearch: View {
    @Environment(SessionsModel.self) private var sessions
    @Binding var requested: Bool
    let current: SessionViewModel?
    let live: LiveSessions?
    let select: (SessionSummary) -> Void
    let close: () -> Void

    @FocusState private var focused: Bool
    @State private var engine = TranscriptSearch()
    @State private var query = ""
    @State private var cursor = 0
    @State private var limit = 100
    @State private var hits: [TranscriptSearch.Hit] = []
    @State private var completed: String?
    @State private var submitWhenReady: String?

    private struct Request: Equatable {
        let term: String
        let sessions: [SessionSummary]
        let limit: Int
    }

    private enum Row: Hashable {
        case title(SessionSummary)
        case message(TranscriptSearch.Hit)
        case more
    }

    private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var rows: [Row] {
        let term = self.term
        let titles = term.isEmpty ? sessions.sessions : sessions.sessions.filter { $0.displayTitle.localizedStandardContains(term) }
        var rows = titles.map(Row.title)
        if completed == term {
            rows.append(contentsOf: hits.prefix(limit).map(Row.message))
            if hits.count > limit { rows.append(.more) }
        }
        return rows
    }

    var body: some View {
        let request = Request(term: term, sessions: sessions.sessions, limit: limit)
        let rows = self.rows
        ScrollViewReader { proxy in
            VStack(alignment: .leading, spacing: 4) {
                field
                    .onSubmit(submit)
                    .onKeyPress(keys: [.upArrow, .downArrow]) { key in
                        guard key.modifiers.intersection([.command, .option, .control, .shift]).isEmpty,
                              !rows.isEmpty else { return .ignored }
                        cursor = min(rows.count - 1, max(0, cursor + (key.key == .upArrow ? -1 : 1)))
                        proxy.scrollTo(rows[cursor])
                        return .handled
                    }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(rows.enumerated()), id: \.element) { index, row in
                            switch row {
                            case .title(let session):
                                if index == 0 && !term.isEmpty { heading("Titles") }
                                SessionRow(session: session, unread: sessions.unread[session.id] ?? 0,
                                           isSelected: cursor == index, live: live, current: current, sessions: sessions) {
                                    select(session)
                                }
                            case .message(let hit):
                                if hit == hits.first { heading("Messages") }
                                match(hit, term: term, selected: cursor == index)
                            case .more:
                                Button { limit += 100 } label: {
                                    Text("Show more results").font(Typography.calloutMedium)
                                        .modifier(SidebarRowStyle(isSelected: cursor == index, height: 34))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        if !term.isEmpty && completed != term {
                            heading("Searching messages…")
                        } else if rows.isEmpty {
                            heading(term.isEmpty ? "No chats or verdicts yet" : "No matching titles or messages")
                        }
                    }
                    .padding(.horizontal, 10)
                }
                .onChange(of: term) {
                    cursor = 0
                    limit = 100
                    if submitWhenReady != term { submitWhenReady = nil }
                    if let first = rows.first { proxy.scrollTo(first, anchor: .top) }
                }
                .onChange(of: rows.count) { cursor = min(cursor, max(0, rows.count - 1)) }
            }
        }
        .task(id: request) {
            let term = request.term
            guard !term.isEmpty else { return }
            do {
                try await Task.sleep(for: .milliseconds(130))
                let found = try await engine.search(term, in: request.sessions, limit: request.limit + 1)
                try Task.checkCancellation()
                completed = term
                hits = found
                if submitWhenReady == term, let first = found.first { open(first) }
                submitWhenReady = nil
            } catch { return } // Superseded by another query or a closed search field.
        }
    }

    /// The field editor can retain its submit handler across a results update.
    /// Resolve the current selection at Return, including during the debounce.
    private func submit() {
        let rows = self.rows
        guard rows.indices.contains(cursor) else {
            if !term.isEmpty && completed != term { submitWhenReady = term }
            return
        }
        switch rows[cursor] {
        case .title(let session): select(session)
        case .message(let hit): open(hit)
        case .more: limit += 100
        }
    }

    private var field: some View {
        HStack(spacing: 2) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13)).foregroundStyle(Palette.faintText)
            TextField("Titles and messages", text: $query)
                .font(Typography.body)
                .textFieldStyle(.plain)
                .focused($focused)
                .padding(.leading, 6)
                .onAppear { focused = true }
                .onChange(of: requested, initial: true) { _, request in
                    if request { requested = false; focused = true }
                }
                .onExitCommand(perform: close)
            Button(action: close) { Image(systemName: "xmark.circle.fill") }
                .accessibilityLabel("Close search")
                .help("Close search (Esc)")
        }
        .buttonStyle(QuietButtonStyle())
        .padding(.leading, 9)
        .padding(.trailing, 3)
        .frame(height: 30)
        .background(Palette.selection, in: RoundedRectangle(cornerRadius: 7))
        .padding(.horizontal, 10)
    }

    private func heading(_ title: String) -> some View {
        Text(title).font(Typography.calloutMedium).foregroundStyle(Palette.faintText)
            .padding(.horizontal, 9).padding(.top, 9).padding(.bottom, 4)
            .accessibilityAddTraits(.isHeader)
    }

    private func match(_ hit: TranscriptSearch.Hit, term: String, selected: Bool) -> some View {
        var excerpt = AttributedString(hit.excerpt)
        if let range = excerpt.range(of: term, options: [.caseInsensitive, .diacriticInsensitive]) {
            excerpt[range].foregroundColor = Palette.accent
            excerpt[range].font = Typography.calloutSemibold
        }
        return Button { open(hit) } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: hit.session.displayTitle)
                    .font(Typography.bodyMedium).lineLimit(1)
                Text(verbatim: hit.author).font(Typography.subheadline).foregroundStyle(Palette.faintText)
                    .lineLimit(1)
                Text(excerpt).font(Typography.callout).lineLimit(3).lineSpacing(1)
            }
            .multilineTextAlignment(.leading)
            .padding(.vertical, 8)
            .modifier(SidebarRowStyle(isSelected: selected, height: 34))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help("\(hit.session.displayTitle)\n\(hit.author) · \(hit.excerpt)")
    }

    private func open(_ hit: TranscriptSearch.Hit) {
        sessions.select(hit, current: current)
        close()
    }
}
