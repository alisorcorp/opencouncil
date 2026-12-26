import Foundation
import Observation
import CouncilCore

enum AgentStatus: Equatable {
    case notRunning, starting, ready, working(String?), blocked, error, muted

    var label: String {
        switch self {
        case .notRunning: return "not running"
        case .starting: return "starting…"
        case .ready: return "idle"
        case .working(let what): return what ?? "working…"
        case .blocked: return "needs attention"
        case .error: return "error"
        case .muted: return "muted"
        }
    }
}

struct AgentInfo: Identifiable, Equatable {
    let name: String
    let label: String
    let effort: String?
    let backend: String
    let colorIndex: Int
    var status: AgentStatus = .notRunning
    /// Asset name of the member's avatar image, when the catalog has one.
    var avatar: String? = nil

    var id: String { name }
}

enum DetailMode: Equatable {
    case conversation
    case terminal(String)
}

/// One member's answer in a verdict round.
struct VerdictAnswer: Identifiable, Equatable, Sendable {
    let member: String
    let label: String
    let alias: String?
    let text: String
    let done: RunDone?
    var id: String { member }
}

struct VerdictContent: Equatable, Sendable {
    let config: RunConfig
    let question: String
    let rounds: [[VerdictAnswer]]     // index 0 = round 1
    let verdict: String?
    let score: Int?
    let moderatorLabel: String
    /// What the run directory says about itself: complete, part way through, or never started.
    let state: RunState
}

/// Everything the detail pane needs for the selected session. Both kinds are live: a chat tails its bus, and a
/// verdict run re-reads its directory whenever its runtime writes an answer. Member statuses come from the
/// session's runtime when its members run in the app.
@Observable
@MainActor
final class SessionViewModel {
    let summary: SessionSummary
    private(set) var config: ChatConfig?
    private(set) var messages: [Message] = []
    private(set) var conversation = ConversationLayout()
    private(set) var verdict: VerdictContent?
    private(set) var loadError: String?
    private(set) var startError: String?
    var sendError: String?
    /// Set when starting was refused only because every live slot is taken; the picker offers to free one.
    var capReached = false
    private var pendingResume = false
    /// What a refused verdict was trying to do, so taking a slot carries on with it rather than guessing.
    private var pendingVerdictMode: VerdictRuntime.StartMode = .resume
    var detailMode: DetailMode = .conversation
    /// What the user has typed but not sent. It lives here, not in the composer, so switching to a member's
    /// terminal and back does not throw the draft away; it is saved with the session's app state too.
    var draft: String = ""
    /// A one-shot composer choice. Failed sends leave the draft and choice intact.
    var askIndependently = false
    var quotedPassage: String?
    var decisionDraft: DecisionDraft?
    var composerFocus = 0
    var pendingJump: Int?
    var pendingSearch: TranscriptSearch.Hit?
    var branchPoint: BranchPoint?
    let branchOrigin: BranchOrigin?
    var chatTab: ChatTab = .conversation
    var selectedQuestion: Int?
    var showsCheck = false
    var checkDraft: CheckDraft?
    var checkSelection: UUID?
    var checkError: String?
    var discussionError: String?
    var expandedReports: Set<UUID> = []
    var showConnectionMessages = false
    let checks: CheckBook
    var bookmarks: Set<MessageBookmark> { appState.bookmarks }
    var greetings: Set<ChatAnchor> { runtime?.appState.greetings ?? appState.greetings }

    func isGreeting(_ index: Int) -> Bool {
        greetings.contains { $0.index == index && $0.resolve(in: messages) != nil }
    }


    private(set) var baseAgents: [AgentInfo] = []
    private var tail: BusTail?
    private var tailID: UUID?
    private var appState: SessionAppState
    private let live: LiveSessions?
    /// Needed to start a verdict run: the run's hidden session directory is written from `council.toml`.
    private let paths: CouncilPaths?
    private let councilConfig: CouncilConfig?
    var onRead: ((String) -> Void)?
    /// Discard on an unfinished run: the session list owns deleting.
    var onDiscard: ((SessionSummary) -> Void)?

    init(summary: SessionSummary, live: LiveSessions? = nil, paths: CouncilPaths? = nil,
         councilConfig: CouncilConfig? = nil) {
        self.summary = summary
        self.live = live
        self.paths = paths
        self.councilConfig = councilConfig
        self.appState = SessionAppState.load(from: summary.directory)
        self.branchOrigin = summary.kind == .chat ? BranchOrigin.load(from: summary.directory) : nil
        self.checks = live?.checkBook(for: summary.directory) ?? CheckBook(directory: summary.directory)
    }

    var title: String { summary.displayTitle }
    var cwd: String? { appState.cwdOverride ?? summary.cwd }
    /// What a relative path in this session's messages is relative to: the folder its members work in, which
    /// for a run with no override is the run's own directory (see `runCwd`).
    var linkFolder: URL { cwd.map { URL(fileURLWithPath: $0) } ?? summary.directory }

    /// The runtime hosting this session's members, while they run in the app.
    var runtime: SessionRuntime? { live?.runtime(for: summary.id) }
    /// The runtime answering this verdict run's question, while it is being asked.
    var verdictRuntime: VerdictRuntime? { live?.verdict(for: summary.id) }
    var isLive: Bool { runtime != nil || verdictRuntime != nil }

    /// Members in order, with the live status when the session is running.
    var agents: [AgentInfo] {
        if let rt = verdictRuntime {
            return baseAgents.map { agent in
                var a = agent
                if let s = rt.statuses[agent.name] { a.status = s }
                return a
            }
        }
        let rt = runtime
        return baseAgents.map { agent in
            var a = agent
            if let s = rt?.statuses[agent.name] { a.status = s }
            if isMuted(agent.name) { a.status = .muted }
            return a
        }
    }

    func open() {
        switch summary.kind {
        case .chat: openChat()
        case .verdict: openVerdict()
        }
    }

    func close() {
        saveDraft()
        tail?.stop()
        tail = nil
        tailID = nil
    }

    /// Drafts are written on the way out rather than on every keystroke.
    func saveDraft() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : draft
        guard appState.draft != text || appState.quotedPassage != quotedPassage else { return }
        updateState {
            $0.draft = text
            $0.quotedPassage = quotedPassage
        }
    }

    func isBookmarked(_ index: Int) -> Bool {
        guard messages.indices.contains(index), messages[index].isContent else { return false }
        return bookmarks.contains(MessageBookmark(index: index, message: messages[index]))
    }

    func toggleBookmark(_ index: Int) {
        guard messages.indices.contains(index), messages[index].isContent else { return }
        let mark = MessageBookmark(index: index, message: messages[index])
        updateState { state in
            if state.bookmarks.remove(mark) == nil { state.bookmarks.insert(mark) }
        }
    }

    func jump(to index: Int) {
        guard messages.indices.contains(index) else { return }
        if isGreeting(index) { showConnectionMessages = true }
        // The match may be in a section hidden under the recommendation.
        if let report = discussionReview(at: index) { expandedReports.insert(report.id) }
        detailMode = .conversation
        chatTab = .conversation
        pendingJump = index
    }

    /// The tail and the verdict loader both deliver history asynchronously.
    /// Only jump after validating the result against the content being shown.
    func reveal(_ hit: TranscriptSearch.Hit) {
        guard hit.session.directory == summary.directory else { return }
        detailMode = .conversation
        pendingSearch = hit
        if summary.kind == .chat {
            showsCheck = false
            chatTab = .conversation
            if !messages.isEmpty { resolveChatSearch() }
        }
    }

    private func resolveChatSearch() {
        guard case .message(let anchor) = pendingSearch?.target else { return }
        pendingSearch = nil
        if anchor.resolve(in: messages) != nil { jump(to: anchor.index) }
    }

    func branch(from index: Int) {
        branchPoint = BranchPoint(vm: self, index: index)
    }

    func insertInComposer(_ text: String) {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if !draft.isEmpty && !draft.hasSuffix("\n\n") { draft += draft.hasSuffix("\n") ? "\n" : "\n\n" }
        draft += text
        chatTab = .conversation
        detailMode = .conversation
        composerFocus &+= 1
        saveDraft()
    }

    func quote(_ index: Int, excerpt: String? = nil) {
        guard messages.indices.contains(index), messages[index].isContent else { return }
        let message = messages[index]
        let passage = (excerpt ?? message.text).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !passage.isEmpty else { return }
        quotedPassage = "\(displayName(message.sender)) · \(passage)"
        chatTab = .conversation
        composerFocus &+= 1
        saveDraft()
    }

    func toggleTerminal(for member: String) {
        detailMode = detailMode == .terminal(member) ? .conversation : .terminal(member)
    }

    // MARK: members

    var leanClaude: Bool {
        get { runtime?.appState.leanClaude ?? appState.leanClaude }
        set {
            guard !isLive, config?.canChooseLeanClaude == true else { return }
            // The next launch reads from disk. Only show the new choice after saving it.
            do {
                appState = try SessionAppState.update(in: summary.directory) { $0.leanClaude = newValue }
            } catch {
                startError = "Couldn’t save the Claude launch setting. \(error.localizedDescription)"
            }
        }
    }

    /// Launches this chat's members inside the app. Refused past the live-session cap, or when another router
    /// (the CLI, or another window) holds this chat. `resume` continues each member's previous CLI session.
    func startMembers(resume: Bool = false) {
        guard let live, let config, summary.kind == .chat else { return }
        startError = nil
        do {
            try live.start(summary: summary, config: config, resume: resume)
            capReached = false
        } catch LiveSessions.StartError.capReached {
            // Refusing outright is no help when the user cannot see which chats hold the slots: offer them.
            pendingResume = resume
            capReached = true
        } catch {
            startError = error.localizedDescription
        }
    }

    /// True when this chat had members running the last time the app closed, so resuming is the obvious offer:
    /// Claude Code and Codex can pick their own sessions back up and keep the context they had.
    var wasLive: Bool { !isLive && appState.live && !appState.sessionIds.isEmpty }

    /// The live sessions that could make room, for the picker. Chats and runs both hold slots.
    var runningSessions: [(id: String, title: String, members: Int, since: Date?, kind: SessionKind)] {
        live?.running ?? []
    }

    /// Stops another session's members and starts this one in the slot it freed. Chats and runs share the cap
    /// and this sheet, so what gets started has to follow the session — `startMembers` accepts only chats, and
    /// a run that took a slot this way used to stop the other session and then quietly do nothing.
    func takeSlot(from id: String) {
        live?.stop(id)
        capReached = false
        if summary.kind == .verdict {
            startVerdict(mode: pendingVerdictMode)
        } else {
            startMembers(resume: pendingResume)
        }
    }

    /// What the user has to act on, in config order: dialogs in the way, and members that gave up.
    var attention: [(member: String, state: MemberState)] { runtime?.attention ?? verdictRuntime?.attention ?? [] }
    /// The whole-session problems (a missing project folder, a chat another router holds).
    var sessionProblems: [String] {
        ((runtime?.problems ?? []).filter { $0.member == "*" }.map(\.message))
            + ((verdictRuntime?.problems ?? []).filter { $0.member == "*" }.map(\.message))
    }

    func state(of member: String) -> MemberState {
        runtime?.state(of: member) ?? verdictRuntime?.state(of: member) ?? .notRunning
    }
    func isSlow(_ member: String) -> Bool { runtime?.isSlow(member) ?? false }
    func hasDeliveryInFlight(for member: String) -> Bool { runtime?.hasDeliveryInFlight(for: member) ?? false }
    func hint(for member: String) -> String? { runtime?.blockedHints[member] ?? verdictRuntime?.blockedHints[member] }

    // MARK: terminals
    //
    // A verdict's members are real interactive terminals in the app, exactly like a chat's — only the thing
    // driving them differs. The terminal pane used to read `runtime` alone, so a verdict member asking for
    // permission showed "is not running" on the one screen that could have answered it.

    var terminalHosts: [TerminalHost] { runtime?.orderedHosts ?? verdictRuntime?.orderedHosts ?? [] }
    func terminalHost(for member: String) -> TerminalHost? {
        runtime?.host(for: member) ?? verdictRuntime?.host(for: member)
    }
    var lockedMembers: Set<String> { runtime?.lockedMembers ?? verdictRuntime?.lockedMembers ?? [] }
    /// The two runtimes each declare their own `Problem`, so this reads them one at a time rather than
    /// coalescing the arrays.
    func problem(for member: String) -> String? {
        func mine(_ name: String) -> Bool { name == member || name == "*" }
        if let p = runtime?.problems.first(where: { mine($0.member) }) { return p.message }
        if let p = verdictRuntime?.problems.first(where: { mine($0.member) }) { return p.message }
        return nil
    }

    /// Retry on a card: relaunch that member alone.
    func restart(_ member: String) {
        if let rt = verdictRuntime { rt.restart(member); return }
        guard let live, let rt = runtime else { return }
        rt.restart(member, environment: live.launchEnvironment)
    }

    /// Pick folder on a card: the chat runs somewhere else from now on.
    func setProjectFolder(_ url: URL) {
        startError = nil
        if config?.writer != nil, let rt = runtime, rt.cwd.standardizedFileURL != url.standardizedFileURL {
            stopMembers()
        }
        runtime?.setProjectFolder(url)
        updateState { $0.cwdOverride = url.path }
    }

    func stopMembers() {
        live?.stop(summary.id)
        if summary.kind == .chat { appState = SessionAppState.load(from: summary.directory) }
        if case .terminal = detailMode { detailMode = .conversation }
    }

    // MARK: sending

    private var launchableMembers: [String] {
        guard let config else { return summary.memberOrder }
        return config.order.filter { name in
            config.members[name].flatMap { MemberLaunchSpec(name: name, member: $0) } != nil
        }
    }

    private var availableForIndependent: Set<String> {
        runtime?.availableForIndependent ?? Set(launchableMembers.filter { !isMuted($0) })
    }

    func routing(for text: String) -> ComposerRouting {
        let members = config?.order ?? summary.memberOrder
        let launchable = launchableMembers
        return ComposerRouting(text: text, members: members, muted: Set(members.filter { isMuted($0) }),
                               launchable: launchable, available: runtime?.availableForIndependent ?? Set(launchable),
                               live: isLive)
    }

    var canAskIndependently: Bool { routing(for: draft).canAskIndependently }

    var independentRound: IndependentRound? {
        if let runtime { return runtime.independentRound }
        return appState.independentRound?.restored(in: messages)
    }

    var canDiscuss: Bool { independentRound?.canDiscuss(available: availableForIndependent) == true }

    func discuss() {
        guard let held = independentRound, canDiscuss else { return }
        sendError = nil
        if !isLive { startMembers(resume: wasLive) }
        guard let runtime else { return }
        do {
            try runtime.discuss(held.question)
            appState.independentRound = runtime.independentRound
        } catch {
            sendError = "Could not open discussion. \(error.localizedDescription)"
        }
    }

    /// Posts the user's message. Sending is what makes a read-only chat live: members start, get briefed and
    /// then receive the message. If they cannot start (no free slot, missing folder) the message is still
    /// written to the log, so nothing the user typed is lost and the CLI can pick the chat up.
    @discardableResult
    func send(_ text: String, quoting quote: String? = nil, confirmedRecipients: [String]? = nil) -> Bool {
        let message = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty, summary.kind == .chat else { return false }
        let post = quote.map { passage in
            passage.components(separatedBy: .newlines).map { "> " + $0 }.joined(separator: "\n") + "\n\n" + message
        } ?? message
        sendError = nil
        let route = routing(for: message)
        let independently = askIndependently && !route.wrapping
        if let problem = route.problem(independently: independently) {
            sendError = problem
            return false
        }
        if let unknown = route.unknown.first, confirmedRecipients != route.recipients {
            sendError = "@\(unknown.spelling) isn’t in this chat. Check the recipients before sending."
            return false
        }
        // Resume when there is something to resume. The banner above the composer offers it, but answering the
        // question in the box is the same act — and starting fresh here threw away every member's CLI session
        // without saying so, leaving them to read the chat back before they could answer.
        if !isLive { startMembers(resume: wasLive) }
        do {
            // An offline post would silently hand an independent question to
            // an ordinary CLI router. Let the user retry with the draft intact.
            if independently && (runtime == nil || !routing(for: message).canAskIndependently) {
                sendError = "Couldn’t start two members. Your independent question is still in the composer."
                return false
            }
            if let rt = runtime {
                try rt.post(post, routingText: message, independently: independently)
            } else {
                try Bus(directory: summary.directory).append(sender: Message.userSender, text: post,
                                                             members: route.members, routingText: message)
            }
            askIndependently = false
            return true
        } catch {
            sendError = error.localizedDescription
            return false
        }
    }

    // MARK: routing controls

    /// Replies left in this round and whether the council is wrapping up; nil when the chat is not live.
    var routerStatus: (budgetLeft: Int, budget: Int, wrapping: Bool)? { runtime?.routerStatus }

    func isMuted(_ member: String) -> Bool { runtime?.muted.contains(member) ?? appState.muted.contains(member) }

    func setMuted(_ member: String, _ muted: Bool) {
        guard summary.kind == .chat, config?.members[member] != nil else { return }
        if let rt = runtime {
            rt.setMuted(member, muted)
            appState.muted = rt.appState.muted
        } else {
            updateState {
                $0.muted.removeAll { $0 == member }
                if muted { $0.muted.append(member) }
            }
        }
    }

    var replyBudget: Int { routerStatus?.budget ?? appState.budget ?? config?.budget ?? 20 }

    /// The chat is not always live; a budget set while it is read-only is picked up when its members start.
    func setBudget(_ n: Int) {
        let n = max(1, n)
        if let rt = runtime {
            rt.setBudget(n)
            appState.budget = n
        } else {
            updateState { $0.budget = n }
        }
    }

    /// `/budget n` typed in the composer. The CLI prints the change; the app records it in the chat, so both
    /// sides of a shared session can see it happened.
    func setBudget(fromCommand n: Int) {
        setBudget(n)
        _ = try? Bus(directory: summary.directory).append(
            sender: Message.systemSender, text: "reply budget set to \(max(n, 1)) per member",
            kind: Message.kindNote, members: config?.order ?? [])
    }

    // MARK: chat

    private func openChat() {
        let dir = summary.directory
        let bus = Bus(directory: dir)
        do {
            let cfg = try ChatConfig.load(from: dir).usingCurrentAstra()
            config = cfg
            baseAgents = cfg.order.enumerated().map { i, name in
                let m = cfg.members[name]
                let split = ChatConfig.splitEffortSuffix(m?.label ?? name)
                return AgentInfo(name: name, label: split.label, effort: split.effort ?? cfg.effort,
                                 backend: m?.backend ?? "?", colorIndex: i,
                                 avatar: AvatarCatalog.imageName(member: name, backend: m?.backend, model: m?.model))
            }
            // Surface read errors here. The tail creates a missing log when the first post hasn't arrived.
            if FileManager.default.fileExists(atPath: bus.logURL.path) {
                try FileHandle(forReadingFrom: bus.logURL).close()
            }
            draft = appState.draft ?? ""
            quotedPassage = appState.quotedPassage
        } catch {
            loadError = error.localizedDescription
            return
        }
        // One reader for both history and appends, so a post between opening and installing the
        // watcher can't be skipped. Prepare the initial layout on the tail's serial queue too.
        let id = UUID()
        tailID = id
        let t = BusTail(bus: bus) { [weak self] batch, replay in
            let layout = replay ? ConversationLayout(batch) : nil
            DispatchQueue.main.async { [weak self] in
                guard let self, self.tailID == id else { return }
                if let layout {
                    self.messages = batch
                    self.conversation = layout
                    self.resolveChatSearch()
                } else {
                    self.messages.append(contentsOf: batch)
                    self.conversation.append(batch)
                }
                self.markRead()
            }
        }
        tail = t
        t.start(replayExisting: true)
    }

    /// Records one change to this session's `app.json`, keeping whatever the runtime has written to the same
    /// file. Both hold their own copy, so neither may write its copy back whole.
    private func updateState(_ edit: (inout SessionAppState) -> Void) {
        do { appState = try SessionAppState.update(in: summary.directory, edit) }
        catch { edit(&appState) }       // the file could not be written; at least keep this session consistent
    }

    /// The user is looking at this session, so everything in it counts as seen.
    func markRead() {
        guard let last = messages.last?.id, appState.lastSeenId != last else { return }
        updateState { $0.lastSeenId = last }
        onRead?(summary.id)
    }

    // MARK: verdict

    private func openVerdict() {
        reloadVerdict()
        verdictRuntime?.onChanged = { [weak self] in self?.reloadVerdict() }
    }

    private func reloadVerdict() {
        let dir = summary.directory
        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) { Self.loadVerdict(from: dir) }.value
            self?.apply(result)
        }
    }

    /// Asks the council. The same call resumes an interrupted run: the orchestrator reads what is on disk and
    /// asks only for the answers that are missing, so nothing already paid for is asked again.
    func startVerdict(mode: VerdictRuntime.StartMode = .resume) {
        guard let live, let paths, let councilConfig, summary.kind == .verdict else {
            startError = "The council folder is not loaded."
            return
        }
        startError = nil
        pendingVerdictMode = mode
        do {
            let run = try VerdictRun(directory: summary.directory)
            // A run the CLI created has no hidden session directory yet, and one the app created may predate a
            // change to council.toml; writing it here keeps both cases working.
            let sessionDir = try RunFactory(paths: paths, config: councilConfig)
                .prepareSessions(in: summary.directory, cwd: runCwd(for: run))
            let sessionConfig = try ChatConfig.load(from: sessionDir)
            let rt = try live.startVerdict(summary: summary, run: run, sessionDirectory: sessionDir,
                                           sessionConfig: sessionConfig, mode: mode)
            rt.onChanged = { [weak self] in self?.reloadVerdict() }
            capReached = false
            reloadVerdict()
        } catch LiveSessions.StartError.capReached {
            capReached = true
        } catch {
            startError = error.localizedDescription
        }
    }

    /// Where a run's members work. The CLI runs them in the run directory; the app keeps that, so a member
    /// that writes a scratch file leaves it with the run rather than in whatever folder was last used.
    private func runCwd(for run: VerdictRun) -> URL {
        appState.cwdOverride.map { URL(fileURLWithPath: $0) } ?? run.directory
    }

    /// Retry moderator on the verdict card: the answers stay, only the synthesis runs again.
    ///
    /// A moderator that gave up ends the run, which takes its runtime out of the live registry — so by the time
    /// the user presses Retry there is usually nothing live to ask. Starting it again is not enough either: the
    /// failure is recorded on disk, so a fresh orchestrator reads the run back as abandoned and refuses to do
    /// anything. The retry has to say that is what it is.
    func retryModerator() {
        if let rt = verdictRuntime { rt.retryModerator(); return }
        startVerdict(mode: .moderator)
    }

    func stopVerdict() { live?.stop(summary.id) }

    /// Discard on an interrupted run: the whole directory goes, as a session's Delete does.
    func discardRun() {
        live?.stop(summary.id)
        onDiscard?(summary)
    }

    /// What the run directory says about itself, whether or not it is live.
    var runState: RunState? { verdict?.state }

    /// True while this run's members are being asked. `nil` phase means it is not live.
    var runPhase: VerdictOrchestrator.Phase? { verdictRuntime?.phase }

    /// Who the run is waiting on right now, for the card spinner.
    func isWaiting(on member: String) -> Bool { verdictRuntime?.isWaiting(on: member) ?? false }

    /// What the run has said about itself: who was left out, who did not answer.
    var runNotes: [String] { verdictRuntime?.notes ?? [] }

    nonisolated private static func loadVerdict(from dir: URL) -> Result<VerdictContent, Error> {
        do {
            let cfg = try RunConfig.load(from: dir)
            let question = (try? String(contentsOf: dir.appendingPathComponent("question.md"), encoding: .utf8)) ?? ""
            var rounds: [[VerdictAnswer]] = []
            for r in 1...max(cfg.rounds, 1) {
                rounds.append(cfg.order.map { m in
                    let member = cfg.members[m]
                    let label = member?.label ?? m
                    let alias = cfg.anonymous ? member?.alias : nil
                    let text = (try? String(contentsOf: cfg.answerURL(m, round: r, in: dir), encoding: .utf8)) ?? ""
                    return VerdictAnswer(member: m, label: label, alias: alias, text: text,
                                         done: RunDone.load(cfg.doneURL(m, round: r, in: dir)))
                })
            }
            let verdictText = try? String(contentsOf: dir.appendingPathComponent("verdict.md"), encoding: .utf8)
            return .success(VerdictContent(config: cfg, question: question, rounds: rounds, verdict: verdictText,
                                           score: verdictText.flatMap(ConsensusScore.parse),
                                           moderatorLabel: cfg.moderator.label ?? cfg.moderator.name ?? "moderator",
                                           state: RunState.read(VerdictRun(directory: dir, config: cfg))))
        } catch {
            return .failure(error)
        }
    }

    private func apply(_ result: Result<VerdictContent, Error>) {
        switch result {
        case .success(let v):
            verdict = v
            var agents = v.config.order.enumerated().map { i, name in
                let m = v.config.members[name]
                return AgentInfo(name: name, label: m?.label ?? name, effort: nil, backend: m?.backend ?? "?", colorIndex: i,
                                 avatar: AvatarCatalog.imageName(member: name, backend: m?.backend, model: m?.model))
            }
            // The moderator has a terminal of its own when it is not already at the table, and the user should
            // be able to open it like any other.
            if let mod = v.config.moderator.name, !v.config.order.contains(mod) {
                agents.append(AgentInfo(name: mod, label: v.config.moderator.label ?? mod, effort: nil,
                                        backend: v.config.moderator.backend ?? "?", colorIndex: agents.count,
                                        avatar: AvatarCatalog.imageName(member: mod,
                                                                        backend: v.config.moderator.backend,
                                                                        model: v.config.moderator.model)))
            }
            baseAgents = agents
        case .failure(let e):
            loadError = e.localizedDescription
        }
    }
}
