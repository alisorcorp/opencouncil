import SwiftUI
import CouncilCore

/// The two-column window: sidebar (Agents + Sessions) and the detail pane (conversation, verdict, or a terminal).
struct MainWindow: View {
    /// Optional on purpose: the snapshot tool builds this window with no app environment around it.
    @Environment(AppEnvironment.self) private var env: AppEnvironment?
    @Environment(\.appearsActive) private var active
    @State private var sessions: SessionsModel
    @State private var current: SessionViewModel?
    @State private var columns: NavigationSplitViewVisibility = .all
    @State private var searchRequested = false
    private let live: LiveSessions?
    private let initialSelection: String?
    private let autoStartMembers: Bool
    private let initialDetail: DetailMode?
    private let snapshotView: String?

    /// `initialSelection`, `autoStartMembers` and `initialDetail` serve the offscreen snapshot tool, which
    /// opens a given session (optionally with its members started and one terminal showing) and captures it.
    init(paths: CouncilPaths, live: LiveSessions? = nil, initialSelection: String? = nil,
         autoStartMembers: Bool = false, initialDetail: DetailMode? = nil, snapshotView: String? = nil) {
        _sessions = State(initialValue: SessionsModel(paths: paths))
        self.live = live
        self.initialSelection = initialSelection
        self.autoStartMembers = autoStartMembers
        self.initialDetail = initialDetail
        self.snapshotView = snapshotView
        if snapshotView == "collapsed" { _columns = State(initialValue: .detailOnly) }
    }

    var body: some View {
        split.withSidebarToggle(toggleButton, visible: columns == .detailOnly)
            .font(Typography.body)
            .modifier(NewSessionSheets(sessions: sessions))
            .modifier(SheetBounds())
        .background(Palette.surface)
        .onChange(of: current?.messages.isEmpty) { _, empty in
            guard empty == false, let snapshotView, let vm = current, vm.summary.id == initialSelection else { return }
            SnapshotCommand.configure(vm, for: snapshotView)
        }
        .task {
            if let initialSelection {
                await sessions.refresh()
                sessions.selectedID = initialSelection
            }
            sessions.start()
            env?.notifier.onOpenSession = { id in sessions.selectedID = id }
        }
        .onDisappear {
            current?.close()
            sessions.stop()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
            current?.saveDraft()
        }
        .onChange(of: sessions.selectedID) { _, id in
            select(id)
            env?.visibleSessionID = id
        }
        .onChange(of: sessions.sessions) { _, _ in
            // A session selected before the scan listed it (a sheet just made it, or the CLI did) has no view
            // model yet. Resolve it as soon as it appears, rather than leaving an empty pane the user has to
            // click away from and back to.
            if current == nil, let id = sessions.selectedID { select(id) }
        }
        .onChange(of: sessions.unread) { _, counts in
            env?.notifier.setBadge(counts.values.reduce(0, +))
        }
        .onReceive(NotificationCenter.default.publisher(for: .councilFindSession)) { _ in
            guard active else { return }
            columns = .all
            searchRequested = true
        }
        .onReceive(NotificationCenter.default.publisher(for: .councilToggleTerminal)) { _ in
            guard active, let vm = current else { return }
            if case .terminal = vm.detailMode {
                vm.detailMode = .conversation
            } else if let first = vm.agents.first {
                vm.toggleTerminal(for: first.name)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .councilWrapUp)) { _ in
            guard active else { return }
            current?.send("Let's wrap it up. Final conclusions, please.")
        }
        .onReceive(NotificationCenter.default.publisher(for: .councilStopMembers)) { _ in
            guard active else { return }
            current?.stopMembers()
            current?.stopVerdict()
        }
    }

    private var split: some View {
        NavigationSplitView(columnVisibility: $columns) {
            SidebarView(searchRequested: $searchRequested, current: current, live: live, collapse: toggleSidebar)
                .environment(sessions)
                // The system toggle has to be removed on the sidebar column itself, not on the split view, and
                // before the width is set: the toolbar modifier otherwise swallows the column width.
                .toolbar(removing: .sidebarToggle)
                .navigationSplitViewColumnWidth(min: 216, ideal: 242, max: 360)
        } detail: {
            DetailView(current: current)
                .environment(sessions)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(LinearGradient(colors: [Palette.deskTop, Palette.deskBase],
                                           startPoint: .topLeading, endPoint: .bottomTrailing))
                .clipShape(RoundedRectangle(cornerRadius: 17, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 17, style: .continuous)
                        .strokeBorder(LinearGradient(colors: [Palette.edgeLight, Palette.hairline.opacity(0.28)],
                                                     startPoint: .top, endPoint: .bottom))
                        .allowsHitTesting(false)
                }
                .padding(.leading, columns == .detailOnly ? 8 : 1)
                .padding([.trailing, .bottom], 8).padding(.top, 5)
                .background(Palette.surface)
                .ignoresSafeArea(.container, edges: columns == .detailOnly ? [] : .top)
        }
        .navigationSplitViewStyle(.balanced)
    }

    /// Our own collapse control: the glyph alone, in the same muted grey as the other secondary icons.
    private func toggleSidebar() {
        withAnimation(.easeOut(duration: 0.18)) {
            columns = columns == .detailOnly ? .all : .detailOnly
        }
    }

    private var toggleButton: some View {
        Button(action: toggleSidebar) {
            Image(systemName: "sidebar.left")
                .font(Typography.font(15, .regular))
                .foregroundStyle(Palette.mutedIcon)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Hide or show the sidebar")
    }

    private func select(_ id: String?) {
        current?.close()
        guard let summary = sessions.summary(for: id) else { current = nil; return }
        let vm = SessionViewModel(summary: summary, live: live, paths: sessions.paths,
                                  councilConfig: env?.config)
        vm.onRead = { [sessions] id in sessions.markRead(id) }
        vm.onDiscard = { [sessions, live] summary in
            Task { await sessions.delete(summary, live: live) }
        }
        vm.open()
        current = vm
        if let hit = sessions.takeSearchResult(for: summary.id) {
            vm.reveal(hit)
            return
        }
        if summary.id == initialSelection {
            if let initialDetail { vm.detailMode = initialDetail }
            // Starting members mutates observable state; do it after this view update, like a button click would.
            if autoStartMembers { Task { @MainActor in vm.startMembers() } }
        }
        // A session created from a sheet starts straight away: the sheet is the deliberate act, and stopping
        // to press a second button in an empty view is not a decision anybody is making. For a chat it means
        // the members connect and introduce themselves while you are still deciding what to type, rather than
        // after your first message — which read as though they had ignored it.
        if sessions.takeAutoStart(for: summary.id) {
            Task { @MainActor in
                if summary.kind == .verdict { vm.startVerdict() } else { vm.startMembers() }
            }
        }
    }
}

extension View {
    /// Puts `button` in the titlebar where the system sidebar toggle used to sit. On macOS 26 a toolbar item is
    /// drawn inside a glass capsule unless the shared background is hidden, which is the circle we do not want.
    @ViewBuilder
    func withSidebarToggle(_ button: some View, visible: Bool) -> some View {
        if #available(macOS 26.0, *) {
            self.toolbar {
                if visible {
                    ToolbarItem(id: "sidebar-toggle", placement: .navigation) { button }
                        .sharedBackgroundVisibility(.hidden)
                }
            }
        } else {
            self.toolbar { if visible { ToolbarItem(placement: .navigation) { button } } }
        }
    }
}

struct DetailView: View {
    let current: SessionViewModel?

    var body: some View {
        if let vm = current {
            switch vm.summary.kind {
            case .chat:
                // Replacing the lazy transcript while permission cards resize it can leave
                // the bottom viewport empty. Keep its layout and reading position alive.
                let inChat = vm.detailMode == .conversation
                ConversationView(vm: vm)
                    .id(vm.summary.id)
                    .allowsHitTesting(inChat)
                    .accessibilityHidden(!inChat)
                    .overlay {
                        if case .terminal(let member) = vm.detailMode {
                            TerminalPane(vm: vm, member: member)
                                .background(LinearGradient(colors: [Palette.deskTop, Palette.deskBase],
                                                           startPoint: .topLeading, endPoint: .bottomTrailing))
                        }
                    }
            case .verdict:
                switch vm.detailMode {
                case .terminal(let member): TerminalPane(vm: vm, member: member)
                case .conversation: VerdictView(vm: vm).id(vm.summary.id)
                }
            }
        } else {
            CouncilWelcome()
        }
    }
}
