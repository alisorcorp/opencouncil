import Foundation
import Observation
import Synchronization
import CouncilCore

/// A live chat: one `TerminalHost` per launchable member, the `events.jsonl` tail, the bus tail, and the two
/// pure engines that decide everything — `ChatRouter` (who is prompted, with what) and `MemberSupervisor`
/// (what became of each prompt). This type owns no rules; it performs their effects and holds the I/O.
@Observable
@MainActor
final class SessionRuntime {
    struct Problem: Equatable {
        let member: String    // "*" for the whole session
        let message: String
    }

    let id: String
    let directory: URL
    let config: ChatConfig
    let checks: CheckBook
    let usage: UsageRecorder
    private let branchOrigin: BranchOrigin?
    private let branchContext: String?
    private var openingMembers: Set<String> = []
    /// Members in config order that can run in the app (terminal backends with a launch spec).
    let members: [String]
    private(set) var hosts: [String: TerminalHost] = [:]
    private(set) var statuses: [String: AgentStatus] = [:]
    private(set) var problems: [Problem] = []
    /// Members whose terminal is currently locked for a delivery (mirrors `TerminalHost.inputLocked`, observable).
    private(set) var lockedMembers: Set<String> = []
    private(set) var appState: SessionAppState
    private(set) var startedAt: Date?
    /// Every normalised event, in file order; used by diagnostics and the drive harness.
    var onEvent: (@MainActor (_ member: String, _ raw: RawEvent, _ events: [MemberEvent]) -> Void)?
    var onExit: (@MainActor (_ member: String, _ status: Int32?) -> Void)?
    /// All terminals exited cleanly, with no Retry card left to act on.
    var onFinished: (@MainActor () -> Void)?
    /// A member posted. `isHello` marks its answer to the briefing, which is not worth telling anyone about.
    var onPost: (@MainActor (_ member: String, _ text: String, _ isHello: Bool) -> Void)?
    /// A member started needing the user: a dialog in the way, or an error it cannot get past on its own.
    var onAttention: (@MainActor (_ member: String, _ state: MemberState) -> Void)?
    /// A restart always sends a fresh briefing, so interrupted briefings never need a second paste.
    private static let briefingPrefix = "briefing-"
    private static let independentPrefix = "independent-"
    /// The bus stays CLI-compatible. Match the exact post returned by the
    /// writer on the main actor, never a generic "next user question" flag.
    private var independentPosts: [Message] = []
    /// Members whose card has already been announced, so one dialog raises one notification.
    private var announced: Set<String> = []

    private var eventTail: EventTail?
    private var busTail: BusTail?
    /// The lock and both tail callbacks belong to this particular start, even if the same runtime is reused.
    private var runID: UUID?
    /// Per-member state machine: acknowledgement retries, timeouts, outcomes (pure; see `MemberSupervisor`).
    private var supervisor: MemberSupervisor
    /// `deliveries.jsonl`: what was handed to whom, and how it ended.
    private var ledger: DeliveryLedger { DeliveryLedger(directory: directory) }
    /// Routing state: who gets prompted with what (pure; see `ChatRouter`).
    private var router: ChatRouter
    /// Every message in the log, as the router sees it; also what the transcript is rendered from.
    private(set) var messages: [Message] = []
    /// Members that have been launched but not yet briefed. Nothing is delivered to them until they are.
    private(set) var awaitingBriefing: Set<String> = []
    /// Set when this session was started with `resume`, so the briefing points at the transcript.
    private var resuming = false
    /// Held for as long as this session is live, so the CLI does not route the same chat at the same time.
    private var lock: RouterLock { RouterLock(directory: directory) }
    private var ticker: Task<Void, Never>?
    private var launchedAt: [String: Date] = [:]
    /// Members launched with `--resume` that have not proved the resume worked yet.
    private var resumeAttempt: Set<String> = []
    /// Deliveries an earlier process left open, waiting for their member to be briefed and ready again.
    private var interrupted: [String: Delivery] = [:]
    /// Kept so one member can be relaunched on its own (Retry, or a resume that did not take).
    private var launchEnvironment: MemberLaunchEnvironment?
    /// What the members' terminals say that their hooks do not (see `ScreenWatcher`).
    private let screens = ScreenWatcher()
    /// What the screen showed for a blocked member, for the sidebar and the terminal pane.
    private(set) var blockedHints: [String: String] = [:]

    /// A resume that dies inside this window never really started: fall back to a fresh launch.
    static let resumeFailureWindow: TimeInterval = 25

    init(id: String, directory: URL, config: ChatConfig, checks: CheckBook? = nil) {
        self.id = id
        self.directory = directory
        // A runtime can also start from a saved config without opening the chat view first.
        self.config = config.usingCurrentAstra()
        self.checks = checks ?? CheckBook(directory: directory)
        self.usage = UsageRecorder(directory: directory, config: config)
        self.branchOrigin = BranchOrigin.load(from: directory)
        self.branchContext = branchOrigin?.openingContext(in: directory)
        self.members = config.order.filter { name in
            config.members[name].flatMap { MemberLaunchSpec(name: name, member: $0) } != nil
        }
        self.appState = SessionAppState.load(from: directory)
        self.router = ChatRouter(members: members, budget: config.budget ?? 20)
        self.supervisor = MemberSupervisor(members: members)
        for m in config.order { statuses[m] = .notRunning }
    }

    var isRunning: Bool { hosts.values.contains { $0.isRunning } }
    /// Seconds the member's visible screen has been unchanged, as last measured by the ticker (diagnostics).
    func screenStableSeconds(for member: String, now: Date = Date()) -> TimeInterval? {
        screens.stableSeconds(for: member, now: now)
    }
    var orderedHosts: [TerminalHost] { members.compactMap { hosts[$0] } }
    func host(for member: String) -> TerminalHost? { hosts[member] }
    var cwd: URL { URL(fileURLWithPath: appState.cwdOverride ?? config.cwd) }

    /// Launches every launchable member. A member whose tool is missing gets a problem instead of a host.
    /// `only` restricts the launch to some members (diagnostics); nil launches every launchable member.
    func start(environment: MemberLaunchEnvironment, resume: Bool = false, only: Set<String>? = nil) {
        guard runID == nil else { return }
        let now = Date()
        startedAt = now
        problems = []
        if let writer = config.writer, !members.contains(writer) || members.count < 2 || Set(members).count != members.count {
            problems.append(Problem(member: "*", message: "This chat needs one valid writer and distinct reviewers."))
            return
        }
        let cwd = self.cwd
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: cwd.path, isDirectory: &isDir), isDir.boolValue else {
            problems.append(Problem(member: "*", message: "Project folder is missing: \(cwd.path)"))
            return
        }
        do {
            try lock.acquire()
        } catch {
            problems.append(Problem(member: "*", message: error.localizedDescription))
            return
        }
        let runID = UUID()
        self.runID = runID
        launchEnvironment = environment
        resuming = resume
        if resume {
            postNote("chat resumed \(MessageTime.format(now)) · members: \(members.joined(separator: ", "))")
        }
        do {
            let bus = try startBusTail(runID: runID)
            try startEventTail(runID: runID, bus: bus)
        } catch {
            problems.append(Problem(member: "*", message: "Could not watch this chat: \(error.localizedDescription)"))
            stop()
            return
        }
        for name in members where only?.contains(name) ?? true {
            launch(name, environment: environment, cwd: cwd, resume: resume)
        }
        guard isRunning else { stop(); return }
        reportInterruptedDeliveries(now: now)
        appState.live = true
        saveState()
        startTicker()
    }

    /// Starts one member's terminal. Shared by the initial launch and by Retry on an error card.
    private func launch(_ name: String, environment: MemberLaunchEnvironment, cwd: URL, resume: Bool) {
        guard let spec = config.members[name].flatMap({ MemberLaunchSpec(name: name, member: $0) }) else { return }
        do {
            var ctx = LaunchContext(sessionDir: directory, cwd: cwd, baseEnvironment: environment.baseEnvironment,
                                    tools: environment.tools, piExtension: environment.piExtension,
                                    effort: config.effort,
                                    resumeSessionId: resume ? appState.sessionIds[name] : nil, writer: config.writer)
            if spec.backend == .claude {
                ctx.leanClaude = appState.leanClaude
                ctx.claudeSettingsFile = try HookConfig.writeClaudeSettings(
                    sessionDir: directory, member: name, councilExecutable: environment.tools.councilCommand)
            }
            if spec.backend == .agy {
                ctx.geminiYOLO = UserDefaults.standard.bool(forKey: AppEnvironment.geminiYOLOKey)
            }
            if spec.backend == .kimi {
                ctx.kimiHome = try HookConfig.writeKimiHome(
                    sessionDir: directory, member: name, cwd: cwd,
                    councilExecutable: environment.tools.councilCommand)
            }
            let plan = try LaunchPlanner.plan(member: spec, context: ctx)
            let host = TerminalHost(member: name)
            host.onExit = { [weak self] host, status in self?.hostExited(host, status: status) }
            // Drain the old terminal's hooks before marking the new launch, without dropping the
            // other members' events. Their callbacks may already be waiting on the main queue.
            if launchedAt[name] != nil { eventTail?.pollSync() }
            let now = Date()
            hosts[name] = host
            supervisor.launched(name, now: now)
            statuses[name] = .starting
            launchedAt[name] = now
            announced.remove(name)
            awaitingBriefing.insert(name)
            if plan.isResume { resumeAttempt.insert(name) } else { resumeAttempt.remove(name) }
            if let sid = plan.sessionId { appState.sessionIds[name] = sid }
            usage.launched(member: name, plan: plan)
            host.launch(plan)
        } catch {
            problems.append(Problem(member: name, message: error.localizedDescription))
            statuses[name] = .error
        }
    }

    /// Relaunches one member after an error without disturbing the others. It is briefed again as soon as it
    /// is ready, and `resume` continues its previous CLI session so it keeps its own context.
    func restart(_ member: String, environment: MemberLaunchEnvironment, resume: Bool = true) {
        // A member can give up with its process still alive — an API error that outlasted its retries, a prompt
        // it never acknowledged, no sign of life at all. Retry on those cards has to replace the terminal, not
        // decline because something is still running inside it.
        let gaveUp = supervisor.state(of: member).hasGivenUp
        guard runID != nil, members.contains(member), gaveUp || hosts[member]?.isRunning != true else { return }
        if let old = hosts[member] { old.onExit = nil; old.stop() }
        hosts[member] = nil
        unlock(member)
        screens.forget(member)
        blockedHints[member] = nil
        problems.removeAll { $0.member == member }
        // Reopening the terminal is not enough: the question it gave up on would be abandoned in the ledger
        // with nobody ever answering it. It goes out again, marked as a repeat, once the member is back.
        if gaveUp, interrupted[member] == nil, let dropped = lastFailedDelivery(for: member) {
            interrupted[member] = dropped
        }
        launch(member, environment: environment, cwd: cwd, resume: resume && appState.sessionIds[member] != nil)
        appState.live = isRunning
        saveState()
    }

    /// The question a member gave up on, for Retry to ask again. Only its most recent delivery counts —
    /// anything older was either answered or already superseded by what came after it.
    private func lastFailedDelivery(for member: String) -> Delivery? {
        guard let last = ledger.all(for: member).last, !CrossCheck.Turn.isCheck(last.id),
              !last.id.hasPrefix(Self.independentPrefix),
              !last.id.hasPrefix(Self.briefingPrefix), last.outcome == .failed,
              last.text?.isEmpty == false else { return nil }
        return last
    }

    /// Points this chat at a different project folder, for when the original moved or was deleted.
    func setProjectFolder(_ url: URL) {
        // Reviewer permissions belong to the folder each terminal launched in.
        if config.writer != nil, cwd != url { stop() }
        appState.cwdOverride = url.path
        saveState()
        problems.removeAll { $0.member == "*" }
    }

    /// Terminates every member and stops tailing events.
    func stop() {
        // In particular, a refused start must not clear some other runtime's state or lock.
        guard runID != nil else { return }
        runID = nil
        usage.stop()
        ticker?.cancel()
        ticker = nil
        screens.forgetAll()
        blockedHints = [:]
        for host in orderedHosts { host.onExit = nil; host.stop() }
        eventTail?.stop()
        eventTail = nil
        busTail?.stop()
        busTail = nil
        awaitingBriefing = []
        launchEnvironment = nil
        resumeAttempt = []
        interrupted = [:]
        independentPosts = []
        hosts = [:]
        lockedMembers = []
        // Whatever was in flight did not finish; say so on the bus rather than leaving it open for ever.
        performSupervisor(members.flatMap { supervisor.exited($0, status: 0, now: Date()) })
        for m in config.order { statuses[m] = .notRunning }
        if !launchedAt.isEmpty {
            appState.live = false
            saveState()
            launchedAt = [:]
        }
        checks.interrupt()
        lock.release()
    }

    /// Pastes `text` into each recipient's terminal and submits it, locking its input until the member's CLI
    /// reports the prompt. The supervisor decides when to paste again and when to give up, so nothing here
    /// schedules a timeout of its own.
    func deliver(_ text: String, to recipients: [String]) async {
        for host in recipients.compactMap({ hosts[$0] }) {
            let name = host.member
            guard hosts[name] === host, host.isRunning else { continue }
            host.inputLocked = true
            lockedMembers.insert(name)
            await host.paste(text)
        }
    }

    /// Hands a delivery to a member through the supervisor, which opens a ledger entry for it first.
    private func send(_ text: String, to member: String, autoTagPeers: Bool, now: Date = Date()) {
        performSupervisor(supervisor.send(text, to: member, upTo: messages.last?.id ?? 0, now: now,
                                          autoTagPeers: autoTagPeers))
    }

    private func unlock(_ name: String) {
        hosts[name]?.inputLocked = false
        lockedMembers.remove(name)
    }

    // MARK: chat

    /// Posts the user's message to the bus. The tail picks it up like any other post, so the CLI and the app
    /// route identically and the transcript stays in step.
    func post(_ text: String, as sender: String = Message.userSender, routingText: String? = nil,
              independently: Bool = false) throws {
        let post = try Bus(directory: directory).append(sender: sender, text: text, members: config.order, routingText: routingText)
        if independently && post.isFromUser { independentPosts.append(post) }
        busTail?.poll()
    }

    var independentRound: IndependentRound? { router.independentRound }

    // Eligibility means a question can be queued. Only readyForDelivery decides
    // when to send it, including after a startup dialog or a tool approval.
    var availableForIndependent: Set<String> {
        Set(members.filter { !muted.contains($0) && hosts[$0]?.isRunning == true && !state(of: $0).hasGivenUp })
    }

    func discuss(_ question: ChatAnchor) throws {
        // Persist consumption before any terminal sees this request. On a
        // write failure leave the offer intact, with no model work started.
        let available = availableForIndependent
        guard let held = independentRound, held.question == question, held.canDiscuss(available: available) else { return }
        appState = try SessionAppState.update(in: directory) { $0.independentRound = nil }
        if router.discuss(question, available: available) { runRouter() }
    }

    /// The first batch is history. Establish that boundary before start() returns, so a message sent
    /// immediately by the composer cannot slip between a whole-file read and opening the watcher.
    private func startBusTail(runID: UUID) throws -> BusTail {
        let initial = Mutex<[Message]?>(nil)
        let tail = BusTail(bus: Bus(directory: directory)) { [weak self] batch, replay in
            if replay, initial.withLock({ history in
                guard history == nil else { return false }
                history = batch
                return true
            }) { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.runID == runID else { return }
                self.received(batch, replay: replay)
            }
        }
        busTail = tail
        tail.start(replayExisting: true)
        tail.pollSync()
        guard let history = initial.withLock({ value in
            defer { value = [] }  // release the history and keep forwarding later replays
            return value
        }) else { throw CocoaError(.fileReadUnknown) }
        seedRouter(history)
        return tail
    }

    private func seedRouter(_ history: [Message]) {
        messages = history
        openingMembers = branchOrigin?.messageCount == history.count ? Set(members) : []
        router = ChatRouter(members: members, budget: appState.budget ?? config.budget ?? 20, history: messages,
                            independentRound: appState.independentRound, mentionRoster: config.order)
        router.directReplyMembers = Set(members.filter { config.members[$0]?.terminalBackend?.usesACP == true })
        router.muted = Set(appState.muted)
    }

    /// Append batches use file order, so even posts with identical timestamps stay distinct. Only a
    /// replacement or truncation needs a comparison with history. Never re-route old messages on a reset.
    private func received(_ batch: [Message], replay: Bool) {
        if replay, !batch.starts(with: messages) {
            checks.interrupt()
            independentPosts = []
            seedRouter(batch)
            if appState.independentRound != independentRound { saveState() }
            return
        }
        let fresh = replay ? Array(batch.dropFirst(messages.count)) : batch
        guard !fresh.isEmpty else { return }
        let first = messages.count
        messages.append(contentsOf: fresh)
        var contextOnly = IndexSet()
        var hasNewGreetings = false
        for (offset, m) in fresh.enumerated() where !m.isNote && !m.isFromUser && !m.isFromSystem {
            let greeting = supervisor.deliveryID(for: m.sender)?.hasPrefix(Self.briefingPrefix) == true
            if greeting || checks.observe(m, index: first + offset) {
                contextOnly.insert(offset)
            }
            // An attributed transport failure is a post, but never a quotation or evidence.
            supervisor.posted(member: m.sender, messageId: m.id, now: Date(), appendedAfterDelivery: true)
            guard m.isContent else { continue }
            if greeting {
                appState.greetings.insert(ChatAnchor(index: first + offset, message: m))
                hasNewGreetings = true
            }
            onPost?(m.sender, m.text, greeting)
        }
        var independent = IndexSet()
        for (offset, m) in fresh.enumerated() where m.isFromUser && independentPosts.first == m {
            independentPosts.removeFirst()
            independent.insert(offset)
        }
        for effect in router.append(fresh, contextOnly: contextOnly, independent: independent) { perform(effect) }
        // A tool missing at launch won't emit a later exit event.
        if !independent.isEmpty, let held = independentRound {
            for name in held.waiting.subtracting(availableForIndependent) { router.memberUnavailable(name) }
        }
        if hasNewGreetings || appState.independentRound != independentRound { saveState() }
        try? Transcript.write(config: config, messages: messages, to: directory)
        runRouter()
    }

    /// Members that can take a prompt right now: running, briefed, idle and with nothing in flight.
    private var readyForDelivery: Set<String> {
        Set(members.filter { name in
            guard let host = hosts[name], host.isRunning else { return false }
            return supervisor.isReady(name) && !lockedMembers.contains(name) && !awaitingBriefing.contains(name)
        })
    }

    /// One pass of the delivery loop: brief whoever is newly ready, then hand out whatever the router has due.
    private func runRouter(now: Date = Date()) {
        for name in members where awaitingBriefing.contains(name) && !muted.contains(name) {
            guard supervisor.isReady(name), !lockedMembers.contains(name), hosts[name]?.isRunning == true else { continue }
            awaitingBriefing.remove(name)
            // A late hello must not direct its member to read a live file
            // containing the faster members' answers.
            let frozen = !independentPosts.isEmpty || router.hasIndependentQuestion(for: name)
                || independentRound?.members.contains(name) == true
            let firstGreeting = openingMembers.remove(name) != nil
            let inherited = frozen || firstGreeting ? branchContext : nil
            let readLive = !frozen && inherited == nil
            let text = (inherited ?? "") + Briefing.briefing(
                name: name, members: config.order, cwd: cwd.path,
                resumeDirectory: readLive && (resuming || branchOrigin != nil) ? directory : nil,
                backend: config.members[name]?.terminalBackend,
                writer: config.writer, branch: readLive ? branchOrigin : nil)
                + (frozen ? "\nDo not read the live log or transcript. Wait for a delivery with its own context." : "")
            performSupervisor(supervisor.send(text, to: name, upTo: messages.last?.id ?? 0, now: now,
                                              deliveryID: Self.briefingPrefix + UUID().uuidString))
        }
        for name in members where interrupted[name] != nil && !muted.contains(name) {
            guard supervisor.isReady(name), !awaitingBriefing.contains(name), !lockedMembers.contains(name),
                  hosts[name]?.isRunning == true else { continue }
            guard let delivery = interrupted.removeValue(forKey: name), let text = delivery.text else { continue }
            send(Briefing.interruptedNote + text, to: name, autoTagPeers: delivery.autoTagPeers == true, now: now)
        }
        // If a resume briefing was already in flight when the user asked,
        // let that read finish before the first answer reaches transcript.md.
        var ready = readyForDelivery
        if (resuming || branchOrigin != nil), members.contains(where: {
            supervisor.deliveryID(for: $0)?.hasPrefix(Self.briefingPrefix) == true && router.hasIndependentQuestion(for: $0)
        }) {
            ready = ready.filter { !router.hasIndependentQuestion(for: $0) }
        }
        for effect in router.tick(now: now, ready: ready) { perform(effect) }
        dispatchChecks(now: now)
    }

    /// A one-to-one check cannot share a paste with an unrelated user turn. Keep it
    /// queued until the member has finished the briefing and normal chat deliveries.
    func request(_ check: CrossCheck) throws {
        let member = check.recipient
        guard runID != nil, members.contains(member), hosts[member]?.isRunning == true,
              !state(of: member).hasGivenUp else { throw CrossCheck.Issue.unavailable }
        guard !muted.contains(member) else { throw CrossCheck.Issue.muted }
        _ = try check.prompt(messages: messages, backend: config.members[member]?.terminalBackend)
        try checks.enqueue(check)
        runRouter()
    }

    private func dispatchChecks(now: Date) {
        guard independentPosts.isEmpty, independentRound?.waiting.isEmpty != false else { return }
        for check in checks.pending where check.current.status == .queued {
            let member = check.recipient
            guard hosts[member]?.isRunning == true, !state(of: member).hasGivenUp, !muted.contains(member) else {
                checks.fail(check, reason: (muted.contains(member) ? CrossCheck.Issue.muted : .unavailable).localizedDescription)
                continue
            }
            guard !router.hasPendingDelivery(for: member), readyForDelivery.contains(member) else { continue }
            do {
                let prompt = try check.prompt(messages: messages, backend: config.members[member]?.terminalBackend)
                checks.begin(check)
                performSupervisor(supervisor.send(prompt, to: member, upTo: messages.last?.id ?? 0,
                                                   now: now, deliveryID: check.current.deliveryID))
            } catch {
                checks.fail(check, reason: error.localizedDescription)
            }
        }
    }

    private func perform(_ effect: ChatRouter.Effect) {
        switch effect {
        case .deliver(let member, let text):
            send(text, to: member, autoTagPeers: !router.wrapping)
        case .independent(let member, let text, let through):
            performSupervisor(supervisor.send(text, to: member, upTo: through, now: Date(),
                                              deliveryID: Self.independentPrefix + UUID().uuidString))
        case .discussion(let member, let text):
            performSupervisor(supervisor.send(text, to: member, upTo: messages.last?.id ?? 0, now: Date(),
                                              deliveryID: Self.independentPrefix + "discussion-" + UUID().uuidString,
                                              autoTagPeers: true))
        case .note(let text):
            postNote(text)
        }
    }

    // MARK: mute and budget

    var muted: Set<String> { router.muted }
    /// Replies left before the council has to be prompted again, and whether it is writing its closing statements.
    var routerStatus: (budgetLeft: Int, budget: Int, wrapping: Bool) { router.status }

    func setMuted(_ member: String, _ muted: Bool) {
        if muted { router.mute(member) } else { router.unmute(member) }
        appState.muted = router.muted.sorted()
        saveState()
    }

    func setBudget(_ n: Int) {
        router.budget = max(1, n)
        appState.budget = router.budget
        saveState()
    }

    // MARK: screen fallbacks

    /// Once a second: run the supervisor's own timeouts, then read the screens it cannot see. A CLI sitting in
    /// a pre-session dialog (folder trust, hook review, login) is blocked; one that drew its prompt and went
    /// quiet is ready (Codex only reports SessionStart with the first prompt); one that has been sitting on an
    /// error line mid-delivery gets nudged. Hooks take over as soon as they speak.
    private func startTicker() {
        ticker?.cancel()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled else { return }
                self.tick()
                self.runRouter()
            }
        }
    }

    private func tick() {
        let now = Date()
        performSupervisor(supervisor.tick(now: now))
        for (name, host) in hosts where host.isRunning {
            let signals = screens.poll(member: name, host: host, state: supervisor.state(of: name),
                                       hasDeliveryInFlight: supervisor.hasDeliveryInFlight(for: name),
                                       launchedAt: launchedAt[name] ?? now, now: now)
            for signal in signals {
                switch signal {
                case .event(let event):
                    performSupervisor(supervisor.apply(event, to: name, now: now))
                case .apiError(let line):
                    performSupervisor(supervisor.sawApiError(line, for: name, now: now))
                }
            }
            if let hint = screens.blockedHints[name] { blockedHints[name] = hint }
        }
    }

    // MARK: events

    private func startEventTail(runID: UUID, bus: BusTail) throws {
        // Watch from EOF before spawning any writer. Even a same-second restart has a precise boundary.
        let tail = EventTail(directory: directory) { [weak self] member, raw, events in
            let observed = Date()
            let timestamp = raw.date
            // A post and its Stop arrive on different queues. Drain new bus lines on the bus queue
            // before submitting Stop to the same FIFO main queue as those posts.
            if events.contains(where: \.isTerminalForTurn) { bus.pollSync() }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.runID == runID, self.hosts[member]?.isRunning == true,
                      let launch = self.launchedAt[member], observed >= launch,
                      !self.supervisor.state(of: member).hasGivenUp else { return }
                // An older hook may also be written late. CLI timestamps have only second precision.
                if let timestamp, timestamp < launch.addingTimeInterval(-1) { return }
                self.handle(member: member, raw: raw, events: events)
            }
        }
        try tail.startFromEnd()
        eventTail = tail
    }

    private func handle(member: String, raw: RawEvent, events: [MemberEvent]) {
        usage.observe(raw)
        for event in events { apply(event, to: member) }
        onEvent?(member, raw, events)
    }

    private func apply(_ event: MemberEvent, to member: String) {
        if screens.hookSpoke(for: member) { blockedHints[member] = nil }
        if case .started = event { resumeAttempt.remove(member) }
        // Codex and kimi report the id they chose; Claude Code and pi echo the pre-assigned one. An empty id
        // is not one of them: written down, it would come back as a resume that no CLI can honour.
        if case .started(let sessionId, _) = event, let sid = sessionId, !sid.isEmpty,
           appState.sessionIds[member] != sid {
            appState.sessionIds[member] = sid
            saveState()
        }
        performSupervisor(supervisor.apply(event, to: member, now: Date()))
    }

    private func hostExited(_ host: TerminalHost, status: Int32?) {
        let member = host.member
        guard hosts[member] === host else { return }
        unlock(member)
        awaitingBriefing.remove(member)
        performSupervisor(supervisor.exited(member, status: status, now: Date()))
        onExit?(member, status)
        guard hosts[member] === host else { return }
        if resumeFailed(member) { return }
        if !isRunning {
            appState.live = false
            saveState()
            if attention.isEmpty { onFinished?() }
        }
    }

    // MARK: supervisor

    /// Carries out what the supervisor decided, and mirrors its states into the statuses the UI reads.
    private func performSupervisor(_ effects: [MemberSupervisor.Effect]) {
        for effect in effects {
            switch effect {
            case .paste(let member, let text):
                // Claim the current terminal now. A queued paste must never lock or type into a
                // replacement terminal after Retry, or re-lock one the submit hook already freed.
                guard let host = hosts[member], host.isRunning else { continue }
                host.inputLocked = true
                lockedMembers.insert(member)
                Task { [weak self, weak host] in
                    guard let host, self?.hosts[member] === host, host.inputLocked, host.isRunning else { return }
                    await host.paste(text)
                }
            case .unlock(let member):
                unlock(member)
            case .note(let text):
                postNote(text)
            case .open(let delivery):
                try? ledger.open(delivery)
            case .attempt(let id, let attempts):
                try? ledger.attempt(id: id, attempts: attempts)
            case .close(let id, let outcome, let postId):
                checks.finish(deliveryID: id, outcome: outcome, postID: postId)
                try? ledger.close(id: id, outcome: outcome, postId: postId, at: MessageTime.format(Date()))
            case .finished(let member):
                router.memberFinished(member)
            case .unavailable(let member):
                // A dialog can pause a delivery or precede the first one. Keep both
                // active and queued turns until the member answers, exits or fails.
                switch supervisor.state(of: member) {
                case .blocked, .blockedBeforeStart: continue
                default: router.memberUnavailable(member, inFlight: supervisor.hasDeliveryInFlight(for: member))
                }
            }
        }
        if appState.independentRound != independentRound { saveState() }
        syncStatuses()
    }

    /// `MemberState` is the truth; `AgentStatus` is what the sidebar and the header draw.
    private func syncStatuses() {
        for member in members {
            let state = supervisor.state(of: member)
            let status: AgentStatus
            switch state {
            case .notRunning: status = problems.contains { $0.member == member } ? .error : .notRunning
            case .starting: status = .starting
            case .blockedBeforeStart, .blocked: status = .blocked
            case .ready: status = .ready
            case .prompted: status = .working("reading the prompt")
            case .working(let activity): status = .working(activity)
            case .error: status = .error
            }
            if statuses[member] != status { statuses[member] = status }
            if let reason = state.reason, state.needsAttention {
                if blockedHints[member] != reason { blockedHints[member] = reason }
                if !announced.contains(member) {
                    announced.insert(member)
                    onAttention?(member, state)
                }
            } else if blockedHints[member] != nil, !screens.blocked.contains(member) {
                blockedHints[member] = nil
            }
            if !state.needsAttention { announced.remove(member) }
        }
    }

    /// What the user has to do something about, in config order: the blocked and error cards.
    var attention: [(member: String, state: MemberState)] {
        members.compactMap { m in
            let s = supervisor.state(of: m)
            if let problem = problems.first(where: { $0.member == m }) {
                return (m, .error(reason: problem.message))
            }
            return s.needsAttention ? (m, s) : nil
        }
    }

    func state(of member: String) -> MemberState { supervisor.state(of: member) }
    func isSlow(_ member: String, now: Date = Date()) -> Bool { supervisor.isSlow(member, now: now) }
    func hasDeliveryInFlight(for member: String) -> Bool { supervisor.hasDeliveryInFlight(for: member) }

    /// A quiet gap between a post and its queued follow-up isn't the end of the discussion.
    var discussionInProgress: Bool {
        members.contains { name in
            guard !muted.contains(name) else { return false }
            if hasDeliveryInFlight(for: name) || (hosts[name]?.isRunning == true && router.hasPendingDelivery(for: name)) {
                return true
            }
            switch statuses[name] {
            case .working, .starting: return true
            default: return false
            }
        }
    }

    private func postNote(_ text: String) {
        _ = try? Bus(directory: directory).append(sender: Message.systemSender, text: text,
                                                  kind: Message.kindNote, members: config.order)
        busTail?.poll()
    }

    /// Deliveries an earlier process left open never reached anybody. They are closed as interrupted, and the
    /// ones whose text was recorded are queued to go out again as soon as their member is briefed and idle —
    /// R14 does not stop applying because the app was quit.
    private func reportInterruptedDeliveries(now: Date) {
        guard let orphans = try? ledger.closeOrphans(at: MessageTime.format(now)), !orphans.isEmpty else { return }
        for delivery in orphans where members.contains(delivery.member) && !CrossCheck.Turn.isCheck(delivery.id)
            && !delivery.id.hasPrefix(Self.independentPrefix)
            && !delivery.id.hasPrefix(Self.briefingPrefix) {
            if delivery.text != nil {
                interrupted[delivery.member] = delivery      // the most recent one wins
            } else {
                postNote("\(delivery.member) was mid-reply when the chat last closed; it was not asked again")
            }
        }
        for member in members where interrupted[member] != nil {
            let when = muted.contains(member) ? " when unmuted" : ""
            postNote("\(member) was mid-reply when the chat last closed; it will be asked again\(when)")
        }
    }

    /// A CLI asked to resume a session it no longer has exits at once. Rather than leaving an error card for
    /// something the app can fix, the member starts fresh and is briefed with the transcript instead — which is
    /// what the CLI does when a pane is gone.
    private func resumeFailed(_ member: String) -> Bool {
        guard resumeAttempt.remove(member) != nil,
              let started = launchedAt[member], Date().timeIntervalSince(started) < Self.resumeFailureWindow,
              let environment = launchEnvironment else { return false }
        appState.sessionIds[member] = nil
        resuming = true          // the briefing points at transcript.md, as a resumed chat's does
        postNote("\(member) could not resume its previous session; it starts fresh and reads the transcript")
        hosts[member] = nil
        launch(member, environment: environment, cwd: cwd, resume: false)
        saveState()
        return true
    }

    /// Writes back the fields this runtime owns, keeping whatever the view model has put in the same file. It
    /// holds its own copy for the draft and the read position, and a whole-struct write from here would undo
    /// whichever of those had changed since this copy was loaded.
    private func saveState() {
        do {
            appState = try SessionAppState.update(in: directory) {
                $0.sessionIds = appState.sessionIds
                $0.live = appState.live
                $0.greetings = appState.greetings
                $0.independentRound = independentRound
                $0.muted = appState.muted
                $0.budget = appState.budget
                $0.cwdOverride = appState.cwdOverride
            }
        } catch {
            problems.append(Problem(member: "*", message: "Could not save app.json: \(error.localizedDescription)"))
        }
    }
}

extension RawEvent {
    /// `council event` writes local seconds. The pi and ACP adapters include an ISO time zone.
    var date: Date? {
        if ts.utf8.count == 19 { return MessageTime.parse(ts) }
        return try? Date.ISO8601FormatStyle(includingFractionalSeconds: ts.contains(".")).parse(ts)
    }
}
