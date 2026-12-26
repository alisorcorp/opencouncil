import SwiftUI
import CouncilCore

private enum NewSessionSheet: Identifiable {
    case chat, verdict
    var id: Self { self }
}

private extension EnvironmentValues {
    @Entry var newCouncilSession: Binding<NewSessionSheet?> = .constant(nil)
}

/// Keep creation attached to the window, so the File menu still works with the sidebar hidden.
/// A sidebar click uses this window's binding directly, even if another Council window is open.
struct NewSessionSheets: ViewModifier {
    let sessions: SessionsModel
    @Environment(\.appearsActive) private var appearsActive
    @State private var sheet: NewSessionSheet?

    func body(content: Content) -> some View {
        content
            .environment(\.newCouncilSession, $sheet)
            .onReceive(NotificationCenter.default.publisher(for: .councilNewChat)) { _ in
                if appearsActive { sheet = .chat }
            }
            .onReceive(NotificationCenter.default.publisher(for: .councilNewVerdict)) { _ in
                if appearsActive { sheet = .verdict }
            }
            .sheet(item: $sheet) { choice in
                switch choice {
                case .chat:
                    NewChatSheet(paths: sessions.paths, defaultFolder: sessions.lastUsedFolder, onCreate: select)
                case .verdict:
                    NewVerdictSheet(paths: sessions.paths, defaultFolder: sessions.lastUsedFolder, onCreate: select)
                }
            }
    }

    private func select(_ directory: URL) {
        Task { await sessions.select(newSessionAt: directory, startImmediately: true) }
    }
}

struct SidebarView: View {
    @Environment(SessionsModel.self) private var sessions
    @Environment(\.newCouncilSession) private var sheet
    @AppStorage("appearance") private var appearance: Appearance = .system
    @State private var searching = false
    @State private var query = ""
    @State private var detailsHeight: CGFloat = 0
    @FocusState private var searchFocused: Bool
    @Binding var searchRequested: Bool
    let current: SessionViewModel?
    let live: LiveSessions?
    var collapse: () -> Void = {}

    private var matches: [SessionSummary] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return sessions.sessions }
        return sessions.sessions.filter { $0.displayTitle.localizedStandardContains(term) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                CouncilWordmark(width: 110)
                Spacer()
                Button(action: collapse) { Image(systemName: "sidebar.left") }
                    .buttonStyle(QuietButtonStyle())
                    .accessibilityLabel("Hide sidebar").help("Hide sidebar")
            }
            .padding(.leading, 19).padding(.trailing, 12)
            .padding(.top, 12).padding(.bottom, 17)
            chatsHeader

            // History scrolls independently of the selected chat. A short history
            // takes only its own height, leaving the roster just below it.
            GeometryReader { space in
                let rows = matches
                VStack(spacing: 0) {
                    history(rows)
                        .frame(height: historyHeight(rows.count, available: space.size.height))
                    if let vm = current {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 24) {
                                members(vm)
                                if vm.summary.kind == .chat { SavedMomentsSection(vm: vm) }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 10)
                            .padding(.bottom, 4)
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { detailsHeight = $0 }
                        }
                        .id(vm.summary.id)
                        .padding(.top, 24)
                    }
                }
            }
            footer
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(Palette.surface.ignoresSafeArea())
        .onChange(of: searchRequested, initial: true) { _, requested in
            // A collapsed column might not have a view yet when the menu command arrives.
            guard requested else { return }
            searchRequested = false
            searching = true
            searchFocused = true
        }
    }

    /// Fit whole rows above the measured roster and bookmarks. Even an expanded
    /// bookmark list leaves a quarter of the available height for chat history.
    private func historyHeight(_ count: Int, available: CGFloat) -> CGFloat {
        let gap: CGFloat = 2
        let pitch = SessionRow.height + gap
        let reserved = current == nil ? 0 : min(detailsHeight + 24, available * 0.75)
        let capacity = max(1, ((available - reserved + gap) / pitch).rounded(.down))
        return min(CGFloat(max(count, 1)), capacity) * pitch - gap
    }

    private var chatsHeader: some View {
        HStack(spacing: 2) {
            if searching {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 13)).foregroundStyle(Palette.faintText)
                TextField("Search titles", text: $query)
                    .font(Typography.body)
                    .textFieldStyle(.plain)
                    .focused($searchFocused)
                    .padding(.leading, 6)
                    .onAppear { searchFocused = true }
                    .onSubmit { if let first = matches.first { select(first) } }
                    .onExitCommand(perform: closeSearch)
                Button(action: closeSearch) { Image(systemName: "xmark.circle.fill") }
                    .accessibilityLabel("Close search")
                    .help("Close search (Esc)")
            } else {
                sectionTitle("Chats")
                Spacer(minLength: 4)
                Button { searching = true } label: { Image(systemName: "magnifyingglass") }
                    .accessibilityLabel("Search chat and verdict titles")
                    .help("Search chat and verdict titles (⌘F)")
                Button { sheet.wrappedValue = .verdict } label: { Image(systemName: "checkmark.bubble") }
                    .accessibilityLabel("Ask the Council")
                    .help("Ask the Council (⇧⌘N)")
                Button { sheet.wrappedValue = .chat } label: { Image(systemName: "square.and.pencil") }
                    .accessibilityLabel("New chat")
                    .help("New chat (⌘N)")
            }
        }
        .buttonStyle(QuietButtonStyle())
        .padding(.leading, 9)
        .padding(.trailing, 3)
        .frame(height: 30)
        .background(searching ? Palette.selection : .clear, in: RoundedRectangle(cornerRadius: 7))
        .padding(.horizontal, 10)
        .padding(.bottom, 4)
    }

    private func history(_ rows: [SessionSummary]) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if rows.isEmpty {
                        Text(searching ? "No matching titles" : "No chats or verdicts yet")
                            .font(Typography.callout).foregroundStyle(Palette.faintText)
                            .padding(.horizontal, 9).frame(height: SessionRow.height)
                    }
                    ForEach(rows) { session in
                        SessionRow(session: session, unread: sessions.unread[session.id] ?? 0,
                                   isSelected: sessions.selectedID == session.id, live: live,
                                   current: current, sessions: sessions) {
                            select(session)
                        }
                    }
                }
                .padding(.horizontal, 10)
            }
            .onChange(of: sessions.selectedID, initial: true) { _, id in
                if let id {
                    closeSearch()
                    proxy.scrollTo(id)
                }
            }
            .onChange(of: detailsHeight) {
                if query.isEmpty, let id = sessions.selectedID { proxy.scrollTo(id) }
            }
            .onChange(of: query) {
                if query.isEmpty, let id = sessions.selectedID {
                    proxy.scrollTo(id)
                } else if let first = rows.first {
                    proxy.scrollTo(first.id, anchor: .top)
                }
            }
        }
    }

    private func closeSearch() {
        searchFocused = false
        searching = false
        query = ""
    }

    private func select(_ session: SessionSummary) {
        closeSearch()
        if sessions.selectedID == session.id {
            current?.detailMode = .conversation
        } else {
            sessions.selectedID = session.id
        }
    }

    private func members(_ vm: SessionViewModel) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            sectionTitle("Members")
                .padding(.horizontal, 9)
                .padding(.bottom, 5)
            ForEach(vm.agents) { agent in
                AgentRow(agent: agent, isShowingTerminal: vm.detailMode == .terminal(agent.name), vm: vm) {
                    vm.toggleTerminal(for: agent.name)
                }
            }
        }
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text)
            .font(Typography.calloutMedium)
            .foregroundStyle(Palette.faintText)
            .accessibilityAddTraits(.isHeader)
    }

    private var footer: some View {
        HStack {
            Button { appearance = appearance.next } label: { IconView(appearance.icon, size: 17) }
                .accessibilityLabel(appearance.help)
                .help(appearance.help)
            Spacer()
            Button { Task { await sessions.refresh() } } label: { Image(systemName: "arrow.clockwise") }
                .accessibilityLabel("Rescan chats and verdicts")
                .help("Rescan chats and verdicts")
        }
        .buttonStyle(QuietButtonStyle())
        .padding(.horizontal, 13)
        .padding(.top, 6)
        .padding(.bottom, 10)
    }
}

/// Applied inside the button so its entire padded row takes the click.
struct SidebarRowStyle: ViewModifier {
    let isSelected: Bool
    let height: CGFloat
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .foregroundStyle(isSelected || hovering ? Palette.ink : Palette.secondaryText)
            .padding(.horizontal, 9)
            .frame(maxWidth: .infinity, minHeight: height, alignment: .leading)
            .background(isSelected ? Palette.selection : hovering ? Palette.hover : .clear,
                        in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
    }
}


/// Nothing opens a project until the reader chooses a chat or creates one.
struct CouncilWelcome: View {
    @Environment(\.newCouncilSession) private var sheet

    var body: some View {
        VStack(spacing: 24) {
            CouncilWordmark(width: 176)
            HStack(spacing: 12) {
                Button { sheet.wrappedValue = .chat } label: {
                    Label("New chat", systemImage: "square.and.pencil")
                }
                .buttonStyle(MintButtonStyle()).help("New chat (⌘N)")
                Button { sheet.wrappedValue = .verdict } label: {
                    Label("Ask for a verdict", systemImage: "checkmark.bubble")
                        .font(Typography.bodyMedium)
                        .padding(.horizontal, 13).frame(height: 32).councilEdge(radius: 8)
                }
                .buttonStyle(.plain).help("Ask for a verdict (⇧⌘N)")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
