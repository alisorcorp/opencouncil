import XCTest
import SwiftUI
import CouncilCore
@testable import Council
@testable import Textual

/// A local shell stands in for the terminal. Tests write the same two files as a member, with no
/// CLI, account, network connection, or model needed.
final class SessionRuntimeTests: XCTestCase {
    private var environment: MemberLaunchEnvironment {
        MemberLaunchEnvironment(tools: ToolLocations(codex: URL(fileURLWithPath: "/bin/bash")),
                                baseEnvironment: ["PATH": "/usr/bin:/bin"], piExtension: nil, isFake: true)
    }

    @MainActor
    private func chat(command: String = "exec /bin/cat >/dev/null") throws -> SessionRuntime {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("council-rt-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let member = ChatConfig.Member(name: "c", backend: "codex", chatArgs: ["-c", command])
        let config = ChatConfig(created: MessageTime.format(Date()), cwd: dir.path, title: "test",
                                members: ["c": member], order: ["c"])
        try JSONEncoder().encode(config).write(to: dir.appendingPathComponent("config.json"))
        return SessionRuntime(id: dir.lastPathComponent, directory: dir, config: config)
    }

    private func hook(_ name: String, in dir: URL, id: String = "current", member: String = "c",
                      backend: String = "codex", notification: String? = nil) throws {
        var payload: [String: JSONValue] = ["session_id": .string(id)]
        if let notification { payload["notification_type"] = .string(notification) }
        let event = RawEvent(ts: MessageTime.format(Date()), member: member, backend: backend,
                             hook: name, payload: .object(payload))
        let url = dir.appendingPathComponent(EventTail.fileName)
        if !FileManager.default.fileExists(atPath: url.path) { try Data().write(to: url) }
        let file = try FileHandle(forWritingTo: url)
        defer { try? file.close() }
        try file.seekToEnd()
        try file.write(contentsOf: JSONEncoder().encode(event) + [0x0a])
    }

    @MainActor
    private func waitUntil(file: StaticString = #filePath, line: UInt = #line,
                           _ condition: @MainActor () -> Bool) async throws {
        // Leave room for the four-second coalescing window and the following router tick.
        let deadline = ContinuousClock.now + .seconds(8)
        while !condition() {
            guard ContinuousClock.now < deadline else {
                XCTFail("Timed out waiting for the runtime", file: file, line: line)
                return
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    @MainActor
    func testTerminalRoundTripKeepsTheLiveTranscriptAndDraft() async throws {
        let fixture = try chat()
        let dir = fixture.directory
        let bus = Bus(directory: dir)
        let ts = MessageTime.format(Date())
        let paragraph = "A **long** reply that wraps across several lines. "
        for i in 0..<87 {
            try bus.appendRaw(Message(id: Int64(i), ts: ts, sender: "c",
                                      text: "Reply #\(i). " + String(repeating: paragraph, count: 2 + i * 13 % 50)))
        }
        try bus.appendRaw(Message(id: 87, ts: ts, sender: "user", text: "Where is the station?"))
        var greetings = Set<ChatAnchor>()
        for i in 88..<92 {
            let greeting = Message(id: Int64(i), ts: ts, sender: "c", text: "Ready")
            try bus.appendRaw(greeting)
            greetings.insert(ChatAnchor(index: i, message: greeting))
        }
        try SessionAppState.update(in: dir) { $0.greetings = greetings }
        let live = LiveSessions(launchEnvironment: environment)
        let vm = SessionViewModel(summary: try XCTUnwrap(SessionStore.chatSummary(directory: dir)), live: live)
        vm.open()
        let host = NSHostingView(rootView: DetailView(current: vm))
        let window = NSWindow(contentRect: NSRect(x: -30_000, y: -30_000, width: 940, height: 680),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.close(); vm.close(); live.stopAll() }

        func visibleFields(_ view: NSView) -> [NSTextInteractionView] {
            if let field = view as? NSTextInteractionView, field.model.hasText,
               field.convert(field.bounds, to: host).intersects(host.bounds), !field.visibleRect.isEmpty {
                return [field]
            }
            return view.subviews.flatMap { visibleFields($0) }
        }
        func contents(_ field: NSTextInteractionView) -> String {
            let model = field.model
            return model.text(in: .init(start: model.startPosition, end: model.endPosition))
        }
        func visibleText() -> [String] { visibleFields(host).map { contents($0) } }
        func targetY() -> CGFloat? {
            visibleFields(host).first { contents($0).hasPrefix("Reply #35.") }.map { $0.convert($0.bounds, to: host).minY }
        }
        vm.startMembers()
        let rt = try XCTUnwrap(vm.runtime)
        try hook("SessionStart", in: dir)
        try await waitUntil { rt.hasDeliveryInFlight(for: "c") }
        try hook("UserPromptSubmit", in: dir)
        vm.draft = "Unsent draft"
        try await waitUntil { visibleText().contains("Where is the station?") }
        for i in 0..<4 {
            vm.toggleTerminal(for: "c")
            try await waitUntil { window.firstResponder === vm.terminalHost(for: "c") }
            let blocked = i.isMultiple(of: 2)
            if blocked {
                try hook("PermissionRequest", in: dir, backend: "agy")
            } else {
                try hook("Notification", in: dir, backend: "agy", notification: "elicitation_complete")
            }
            try await waitUntil { rt.state(of: "c").needsAttention == blocked }
            vm.detailMode = .conversation
            try await waitUntil { window.firstResponder is ComposerNSTextView }
            try await Task.sleep(for: .milliseconds(200))
            XCTAssertTrue(visibleText().contains("Where is the station?"))
        }
        try rt.post("Connected", as: "c")
        try hook("Stop", in: dir)
        try await waitUntil { !rt.hasDeliveryInFlight(for: "c") && vm.messages.last?.text == "Connected" }
        vm.toggleTerminal(for: "c")
        try await waitUntil { window.firstResponder === vm.terminalHost(for: "c") }
        try rt.post("Take the train.", as: "c")
        try await waitUntil { vm.messages.last?.text == "Take the train." }
        vm.detailMode = .conversation
        try await waitUntil { visibleText().contains("Take the train.") }
        vm.jump(to: 35)
        try await Task.sleep(for: .milliseconds(350))
        let reading = try XCTUnwrap(targetY())
        vm.toggleTerminal(for: "c")
        try await waitUntil { window.firstResponder === vm.terminalHost(for: "c") }
        try rt.post("The station is north.", as: "c")
        try await waitUntil { vm.messages.last?.text == "The station is north." }
        XCTAssertFalse(vm.isGreeting(vm.messages.count - 1))
        vm.detailMode = .conversation
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(try XCTUnwrap(targetY()), reading, accuracy: 2)
        XCTAssertEqual(vm.draft, "Unsent draft")

        vm.jump(to: vm.messages.count - 1)
        try await waitUntil { visibleText().contains("The station is north.") }
        vm.toggleTerminal(for: "c")
        try await waitUntil { window.firstResponder === vm.terminalHost(for: "c") }
        try rt.post("Which platform?")
        try await waitUntil { vm.messages.last?.text == "Which platform?" }
        vm.detailMode = .conversation
        try await waitUntil { visibleText().contains("Which platform?") }
        XCTAssertEqual(vm.draft, "Unsent draft")
    }

    @MainActor
    func testFirstIndependentQuestionGivesLateNewcomerOnlyTheInheritedHistory() async throws {
        let fixture = try chat()
        let paths = CouncilPaths(root: fixture.directory)
        try """
        [members.c]
        backend = "codex"
        [members.gemini]
        backend = "agy"
        provider = "google-ai-pro"
        model = "gemini-4-neon-xhigh"
        """.write(to: paths.configFile, atomically: true, encoding: .utf8)
        let roster = try CouncilConfig.load(from: paths.configFile)
        let parent = try ChatSessionFactory(paths: paths, config: roster)
            .create(title: "Parent", members: ["c"], cwd: fixture.directory)
        let bus = Bus(directory: parent)
        try bus.append(sender: "user", text: "Keep the cobalt ticket.", members: ["c"])
        try bus.append(sender: "c", text: "Train at noon.", members: ["c"])
        try bus.append(sender: "user", text: "Later in the parent", members: ["c"])
        let choice = try XCTUnwrap(BranchPoint(source: XCTUnwrap(SessionStore.chatSummary(directory: parent)),
                                               messages: bus.readAll(), index: 1))
        let dir = try choice.create(title: "With a second opinion", in: paths, adding: ["gemini"])
        let rt = SessionRuntime(id: dir.lastPathComponent, directory: dir, config: try ChatConfig.load(from: dir))
        let ledger = DeliveryLedger(directory: dir)
        let terminal = paths.root.appendingPathComponent("quiet")
        try "#!/bin/sh\nexec /bin/cat >/dev/null\n".write(to: terminal, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: terminal.path)
        var env = environment
        env.tools.redirectTerminalBackends(to: terminal)
        rt.start(environment: env)
        defer { rt.stop() }
        XCTAssertTrue(rt.problems.isEmpty)
        XCTAssertEqual(rt.members, ["c", "gemini"])
        try rt.post("Which route?", independently: true)
        for (name, backend) in [("c", "codex"), ("gemini", "agy")] {
            try hook("SessionStart", in: dir, id: name, member: name, backend: backend)
            try await waitUntil { rt.hasDeliveryInFlight(for: name) }
            let greeting = try XCTUnwrap(ledger.open().first { $0.member == name }?.text)
            XCTAssertTrue(greeting.contains("Keep the cobalt ticket."))
            XCTAssertTrue(greeting.contains("Train at noon."))
            XCTAssertFalse(greeting.contains("Later in the parent"))
            XCTAssertFalse(greeting.contains("transcript.md"))
            XCTAssertFalse(greeting.contains("My private answer"))
            XCTAssertEqual(greeting.contains("Council posts your final answer automatically"), name == "gemini")
            func finish(_ text: String, approval: Bool = false) async throws {
                try hook("UserPromptSubmit", in: dir, id: name, member: name, backend: backend)
                if approval {
                    try hook("PermissionRequest", in: dir, member: name, backend: backend)
                    try await waitUntil { rt.state(of: name).needsAttention }
                    XCTAssertEqual(rt.independentRound?.waiting, [name])
                    try hook("Notification", in: dir, member: name, backend: backend, notification: "elicitation_complete")
                }
                try rt.post(text, as: name)
                try hook("Stop", in: dir, id: name, member: name, backend: backend)
            }
            try await finish("Ready")
            try await waitUntil { ledger.open().contains { $0.member == name && $0.id.hasPrefix("independent-") } }
            let question = try XCTUnwrap(ledger.open().first { $0.member == name }?.text)
            XCTAssertTrue(question.contains("Which route?"))
            XCTAssertFalse(question.contains("My private answer"))
            try await finish("My private answer from \(name)", approval: name == "gemini")
            try await waitUntil { rt.independentRound?.waiting.contains(name) == false }
        }
        XCTAssertEqual(rt.independentRound?.replies.count, 2)
        XCTAssertEqual(try bus.readAll().count, 3)
    }

    @MainActor
    func testReactionPassWaitsThroughRepeatedPermissionsForAnOpenDelivery() async throws {
        let fixture = try chat()
        let dir = fixture.directory
        var config = fixture.config
        for name in ["peer", "gemini"] {
            config.members[name] = .init(name: name, backend: "codex", chatArgs: ["-c", "exec /bin/cat >/dev/null"])
            config.order.append(name)
        }
        let rt = SessionRuntime(id: fixture.id, directory: dir, config: config)
        let ledger = DeliveryLedger(directory: dir)
        rt.start(environment: environment)
        defer { rt.stop() }
        for name in config.order {
            try hook("SessionStart", in: dir, member: name)
            try await waitUntil { rt.hasDeliveryInFlight(for: name) }
            try hook("UserPromptSubmit", in: dir, member: name)
            try rt.post("Connected", as: name)
            try hook("Stop", in: dir, member: name)
            try await waitUntil { !rt.hasDeliveryInFlight(for: name) }
        }
        try rt.post("Which platform?")
        try await waitUntil { ledger.open().count == 3 }
        for name in config.order { try hook("UserPromptSubmit", in: dir, member: name) }
        for _ in 0..<2 {
            try hook("PermissionRequest", in: dir, member: "gemini", backend: "agy")
            try await waitUntil { rt.state(of: "gemini").needsAttention }
            try hook("Notification", in: dir, member: "gemini", backend: "agy", notification: "elicitation_complete")
            try await waitUntil { !rt.state(of: "gemini").needsAttention }
        }
        for name in ["c", "peer"] {
            try rt.post("Platform 1", as: name)
            try hook("Stop", in: dir, member: name)
        }
        try await waitUntil { rt.state(of: "c") == .ready && rt.state(of: "peer") == .ready }
        // Force a routing pass while only the approved member is still answering.
        try Bus(directory: dir).append(sender: "system", text: "checkpoint", kind: Message.kindNote, members: config.order)
        try await waitUntil { rt.messages.last?.text == "checkpoint" }
        XCTAssertEqual(ledger.open().map(\.member), ["gemini"])
        try rt.post("Platform 9", as: "gemini")
        try hook("Stop", in: dir, member: "gemini", backend: "agy")
        try await waitUntil { ledger.open().count == 3 }
        for turn in ledger.open() where turn.member != "gemini" {
            XCTAssertTrue(turn.text?.contains("Platform 9") == true)
        }
    }

    @MainActor
    func testIndependentQuestionQueuesBehindApprovalsBeforeAndDuringBriefing() async throws {
        let fixture = try chat()
        let dir = fixture.directory
        var config = fixture.config
        for name in ["waiting", "starting"] {
            config.members[name] = .init(name: name, backend: "codex", chatArgs: ["-c", "exec /bin/cat >/dev/null"])
            config.order.append(name)
        }
        try JSONEncoder().encode(config).write(to: dir.appendingPathComponent("config.json"))
        let live = LiveSessions(launchEnvironment: environment)
        let vm = SessionViewModel(summary: try XCTUnwrap(SessionStore.chatSummary(directory: dir)), live: live)
        vm.open()
        vm.startMembers()
        defer { vm.close(); live.stopAll() }
        let rt = try XCTUnwrap(vm.runtime)
        let ledger = DeliveryLedger(directory: dir)
        func approval(_ member: String, _ blocked: Bool) async throws {
            try hook(blocked ? "PermissionRequest" : "Notification", in: dir, member: member,
                     backend: "agy", notification: blocked ? nil : "elicitation_complete")
            try await waitUntil { rt.state(of: member).needsAttention == blocked }
        }
        func finish(_ member: String, _ text: String) async throws {
            try rt.post(text, as: member)
            try hook("Stop", in: dir, member: member)
            try await waitUntil { !rt.hasDeliveryInFlight(for: member) }
        }
        for name in ["c", "waiting"] {
            try hook("SessionStart", in: dir, member: name)
            try await waitUntil { rt.hasDeliveryInFlight(for: name) }
            try hook("UserPromptSubmit", in: dir, member: name)
        }
        try await finish("c", "Hello")
        try await approval("waiting", true)
        try await approval("starting", true)
        vm.draft = "Which train?"
        XCTAssertTrue(vm.canAskIndependently)
        vm.askIndependently = true
        guard vm.send(vm.draft) else { return XCTFail(vm.sendError ?? "Independent send failed") }
        try await waitUntil { rt.independentRound != nil }
        XCTAssertEqual(rt.independentRound?.waiting, Set(config.order))
        // A second dialog, even before the first prompt, must not drop the queued question.
        for name in ["waiting", "starting"] {
            try await approval(name, false)
            try await approval(name, true)
        }
        try await waitUntil { rt.hasDeliveryInFlight(for: "c") }
        try hook("UserPromptSubmit", in: dir)
        try await finish("c", "The private express")
        XCTAssertEqual(rt.independentRound?.waiting, ["waiting", "starting"])
        XCTAssertFalse(vm.canDiscuss)
        rt.setMuted("starting", true)
        XCTAssertEqual(rt.independentRound?.waiting, ["waiting"])
        try await approval("waiting", false)
        try rt.post("Ready now", as: "waiting")
        try hook("Stop", in: dir, member: "waiting")
        try await waitUntil { ledger.open().contains { $0.id.hasPrefix("independent-") } }
        let prompt = try XCTUnwrap(ledger.open().first)
        XCTAssertEqual(prompt.member, "waiting")
        XCTAssertTrue(prompt.text?.contains("Which train?") == true)
        XCTAssertFalse(prompt.text?.contains("The private express") == true)
        try hook("UserPromptSubmit", in: dir, member: "waiting")
        try await finish("waiting", "The local")
        XCTAssertTrue(vm.canDiscuss)
        XCTAssertEqual(rt.independentRound?.replies.map(\.sender), ["c", "waiting"])
    }

    @MainActor
    func testIndependentQuestionWaitsForLateBriefingAndOnlyDiscussSharesReplies() async throws {
        let fixture = try chat()
        let dir = fixture.directory
        var config = fixture.config
        config.members["peer"] = .init(name: "peer", backend: "codex", chatArgs: ["-c", "exec /bin/cat >/dev/null"])
        config.order.append("peer")
        try JSONEncoder().encode(config).write(to: dir.appending(path: "config.json"))
        let live = LiveSessions(launchEnvironment: environment)
        let summary = try XCTUnwrap(SessionStore.chatSummary(directory: dir))
        let vm = SessionViewModel(summary: summary, live: live)
        vm.open()
        defer { vm.close(); live.stopAll() }
        vm.draft = "@c Just you"
        XCTAssertFalse(vm.canAskIndependently)
        vm.draft = "Which route?"
        XCTAssertTrue(vm.canAskIndependently)
        vm.askIndependently = true
        vm.startMembers(resume: true)
        let rt = try XCTUnwrap(vm.runtime)
        let ledger = DeliveryLedger(directory: dir)
        func finish(_ member: String, _ message: String) throws {
            try hook("UserPromptSubmit", in: dir, member: member)
            try rt.post(message, as: member)
            try hook("Stop", in: dir, member: member)
        }
        XCTAssertTrue(vm.send(vm.draft, quoting: "wrap it up @c"))
        XCTAssertFalse(vm.askIndependently)
        try hook("SessionStart", in: dir)
        try await waitUntil { rt.hasDeliveryInFlight(for: "c") }
        try finish("c", "Hello")
        try await waitUntil { ledger.open().first?.id.hasPrefix("independent-") == true }
        let prompt = try XCTUnwrap(ledger.open().first)
        XCTAssertNil(prompt.autoTagPeers)
        try finish("c", "Take the train @peer")
        try await waitUntil { vm.independentRound?.waiting == ["peer"] }
        XCTAssertFalse(vm.canDiscuss)
        XCTAssertTrue(ledger.open().isEmpty)

        try hook("SessionStart", in: dir, member: "peer")
        try await waitUntil { rt.hasDeliveryInFlight(for: "peer") }
        XCTAssertFalse(try XCTUnwrap(ledger.open().first?.text).contains("transcript.md"))
        try finish("peer", "Late hello")
        try await waitUntil { ledger.open().first?.id.hasPrefix("independent-") == true }
        let delayed = try XCTUnwrap(ledger.open().first)
        XCTAssertEqual(delayed.member, "peer")
        XCTAssertEqual(delayed.upToMessageId, prompt.upToMessageId)
        XCTAssertTrue(delayed.text?.contains("Which route?") == true)
        XCTAssertFalse(delayed.text?.contains("Take the train") == true)
        try finish("peer", "Take the bus @all")
        try await waitUntil { vm.canDiscuss }
        XCTAssertTrue(ledger.open().isEmpty)
        XCTAssertEqual(SessionAppState.load(from: dir).independentRound?.replies.count, 2)
        vm.discuss()
        vm.discuss()
        XCTAssertFalse(vm.canDiscuss)
        XCTAssertNil(SessionAppState.load(from: dir).independentRound)
        XCTAssertEqual(ledger.open().count, 2)
        for turn in ledger.open() {
            XCTAssertTrue(turn.id.hasPrefix("independent-discussion-"))
            let text = try XCTUnwrap(turn.text)
            XCTAssertTrue(text.contains(turn.member == "c" ? "Take the bus" : "Take the train"))
            XCTAssertFalse(text.contains("Late hello"))
        }
        XCTAssertEqual(try Bus(directory: dir).readAll().filter(\.isFromUser).count, 1)
    }

    @MainActor
    func testOneReviewerCanSummarizeThenChallengeWithNoPeerPingsOrReplays() async throws {
        let fixture = try chat()
        var cfg = fixture.config
        cfg.order.append("peer")
        cfg.members["peer"] = .init(name: "peer", backend: "codex", chatArgs: ["-c", "exec /bin/cat >/dev/null"])
        let dir = fixture.directory
        try JSONEncoder().encode(cfg).write(to: dir.appending(path: "config.json"))
        let bus = Bus(directory: dir)
        try bus.append(sender: "user", text: "How many shows?", members: cfg.order)
        try bus.append(sender: "c", text: "Four shows.", members: cfg.order)
        try bus.append(sender: "peer", text: "Agreed.", members: cfg.order)
        let live = LiveSessions(launchEnvironment: environment)
        let summary = try XCTUnwrap(SessionStore.chatSummary(directory: dir))
        let vm = SessionViewModel(summary: summary, live: live)
        vm.open()
        defer { live.stopAll(); vm.close() }
        try await waitUntil { vm.discussionReady }
        XCTAssertFalse(vm.isLive)
        vm.requestDiscussion(.summary, reviewer: "c")
        let rt = try XCTUnwrap(vm.runtime)
        let ledger = DeliveryLedger(directory: dir)
        XCTAssertFalse(vm.showsCheck)
        XCTAssertFalse(vm.discussionReady)
        XCTAssertEqual(vm.checks.pending.map(\.recipient), ["c"])
        for name in cfg.order { try hook("SessionStart", in: dir, member: name) }
        try await waitUntil { ledger.open().count == 2 }
        for name in cfg.order {
            try hook("UserPromptSubmit", in: dir, member: name)
            try rt.post("Hello from \(name)", as: name)
            try hook("Stop", in: dir, member: name)
        }
        try await waitUntil { vm.checks.pending.first?.current.status == .running && ledger.open().count == 1 }
        let request = try XCTUnwrap(ledger.open().first)
        XCTAssertEqual(request.member, "c")
        XCTAssertNil(request.autoTagPeers)
        XCTAssertTrue(request.text?.contains("## Open questions") == true)
        XCTAssertFalse(request.text?.contains("Hello from") == true)
        try hook("UserPromptSubmit", in: dir)
        try rt.post("## Recommendation\n- Four shows. [M2] [M3]\n## Agreement\n- @peer agrees. [M3]", as: "c")
        try hook("Stop", in: dir)
        try await waitUntil { vm.discussionReady && vm.discussionReview(at: 5) != nil }
        XCTAssertEqual(vm.connectionLabel(at: 3), "Both members connected")
        XCTAssertNil(vm.connectionLabel(at: 4))
        XCTAssertEqual(vm.discussionReview(at: 5)?.method, .summary)
        XCTAssertTrue(vm.claimChecks.isEmpty)
        XCTAssertNil(vm.checkForReply(5))
        XCTAssertEqual(rt.routerStatus.budgetLeft, rt.routerStatus.budget)
        vm.requestDiscussion(.challenge, reviewer: "peer")
        try await waitUntil { vm.checks.pending.first?.current.status == .running }
        let counter = try XCTUnwrap(ledger.open().first)
        XCTAssertEqual(counter.member, "peer")
        XCTAssertTrue(counter.text?.contains("## Strongest objection") == true)
        XCTAssertTrue(counter.text?.contains("earlier summary, not a vote") == true)
        try hook("UserPromptSubmit", in: dir, member: "peer")
        try rt.post("## Strongest objection\n- Four shows need a break. [M2]", as: "peer")
        try hook("Stop", in: dir, member: "peer")
        try await waitUntil { vm.discussionReady && vm.discussionReview(at: 6) != nil }
        XCTAssertTrue(ledger.open().isEmpty)
        XCTAssertEqual(rt.routerStatus.budgetLeft, rt.routerStatus.budget)
        vm.stopMembers()
        let messages = try bus.readAll()
        XCTAssertEqual(messages.filter(\.isFromUser).count, 1)
        let reopened = SessionViewModel(summary: summary)
        reopened.open()
        defer { reopened.close() }
        try await waitUntil { reopened.messages.count == messages.count }
        let saved = try XCTUnwrap(reopened.discussionReview(at: 5))
        XCTAssertEqual(reopened.discussionReview(at: 6)?.method, .challenge)
        let report = DiscussionReport(text: messages[5].text, request: saved, messages: messages)
        XCTAssertEqual(report.points.first?.references.map(\.index), [1, 2])
        reopened.saveSummaryDecision(report, at: 5)
        XCTAssertEqual(reopened.decisionDraft?.initial?.decision, "Four shows.")
        XCTAssertEqual(reopened.decisionDraft?.initial?.source?.anchor.index, 5)
        XCTAssertTrue(reopened.expandedReports.isEmpty)
        reopened.jump(to: 5)
        XCTAssertEqual(reopened.expandedReports, [saved.id])
        XCTAssertFalse(reopened.showConnectionMessages)
        reopened.jump(to: 3)
        XCTAssertTrue(reopened.showConnectionMessages)
        XCTAssertTrue(reopened.isQuietNote(Message(id: 22, ts: "", sender: "system", kind: "note", text: "peer had nothing to add")))
        XCTAssertFalse(reopened.isQuietNote(Message(id: 23, ts: "", sender: "peer", text: "peer had nothing to add")))
        XCTAssertFalse(reopened.isQuietNote(Message(id: 24, ts: "", sender: "system", kind: "note", text: "peer failed")))
        XCTAssertFalse(reopened.isLive)
        XCTAssertEqual(try bus.readAll(), messages)
    }

    @MainActor
    func testCheckWaitsForBriefingAndMatchesOnlyItsOwnDelivery() async throws {
        let fixture = try chat()
        var config = fixture.config
        config.members["author"] = .init(name: "author", backend: "codex")
        config.order.append("author")
        let rt = SessionRuntime(id: fixture.id, directory: fixture.directory, config: config)
        defer { rt.stop() }
        let dir = rt.directory
        let bus = Bus(directory: dir)
        let original = try bus.append(sender: "author", text: "The project is ready. @all", members: config.order)
        let check = CrossCheck(source: ChatAnchor(index: 0, message: original),
                               claim: original.text, reviewer: "c", method: .files)
        rt.start(environment: environment, only: ["c"])
        try rt.request(check)
        XCTAssertEqual(rt.checks.record(check.id)?.current.status, .queued)
        XCTAssertThrowsError(try rt.request(check))
        try hook("SessionStart", in: dir)
        try await waitUntil { rt.hasDeliveryInFlight(for: "c") }
        XCTAssertEqual(rt.checks.record(check.id)?.current.status, .queued)
        try hook("UserPromptSubmit", in: dir)
        try rt.post("hello", as: "c")
        try hook("Stop", in: dir)
        try await waitUntil { rt.checks.record(check.id)?.current.status == .running }
        let delivery = try XCTUnwrap(DeliveryLedger(directory: dir).open().first)
        XCTAssertEqual(delivery.id, check.review.deliveryID)
        XCTAssertTrue(delivery.text?.contains("actual files") == true)
        try hook("UserPromptSubmit", in: dir)
        try rt.post("Another message", as: "author")
        let answer = Message(id: delivery.upToMessageId, ts: "", sender: "c",
                             text: "See [file](README.md#L1). Quoting @author.", to: ["author"])
        try bus.appendRaw(answer)
        try hook("Stop", in: dir)
        try await waitUntil { rt.checks.pending.isEmpty }
        let stored = try XCTUnwrap(CheckBook(directory: dir).record(check.id))
        XCTAssertEqual(stored.review.status, .answered)
        XCTAssertEqual(stored.review.reply?.resolve(in: rt.messages)?.text, "See [file](README.md#L1). Quoting @author.")
        XCTAssertEqual(rt.routerStatus.budget, rt.routerStatus.budgetLeft)
        XCTAssertEqual(try bus.readAll().filter(\.isFromUser).count, 0)
        rt.stop()
        rt.start(environment: environment, only: ["c"])
        XCTAssertTrue(rt.checks.pending.isEmpty)
        XCTAssertEqual(rt.checks.records.first, stored)
    }

    @MainActor
    func testTwoReviewersGetIndependentRequestsAndOnlyTheWriterReconsiders() async throws {
        let fixture = try chat()
        let dir = fixture.directory
        var config = fixture.config
        config.writer = "c"
        config.members["peer"] = .init(name: "peer", backend: "codex")
        config.members["deepseek"] = .init(name: "deepseek", backend: "dsh")
        config.order += ["peer", "deepseek"]
        try JSONEncoder().encode(config).write(to: dir.appending(path: "config.json"))
        let bus = Bus(directory: dir)
        try bus.append(sender: "user", text: "Is this ready?", members: config.order)
        try bus.append(sender: "c", text: "Yes, the changes are ready.", members: config.order)
        let sink = dir.appending(path: "stand-in")
        try "#!/bin/sh\nexec /bin/cat >/dev/null\n".write(to: sink, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: sink.path)
        var env = environment
        env.tools.redirectTerminalBackends(to: sink)
        let live = LiveSessions(launchEnvironment: env)
        let summary = try XCTUnwrap(SessionStore.chatSummary(directory: dir))
        let vm = SessionViewModel(summary: summary, live: live)
        vm.open()
        defer { live.stopAll(); vm.close() }
        try await waitUntil { vm.messages.count == 2 }
        vm.reviewChanges(from: 1)
        let draft = try XCTUnwrap(vm.checkDraft)
        XCTAssertTrue(draft.allReviewers)
        XCTAssertFalse(vm.isLive)
        vm.submitCheck(draft)
        let rt = try XCTUnwrap(vm.runtime)
        let ledger = DeliveryLedger(directory: dir)
        XCTAssertEqual(vm.checks.pending.map(\.recipient), ["peer", "deepseek"])
        func emit(_ name: String, _ member: String) throws {
            try hook(name, in: dir, member: member, backend: member == "deepseek" ? "dsh" : "codex")
        }
        for member in config.order { try emit("SessionStart", member) }
        try await waitUntil { ledger.open().count == 3 }
        for member in config.order {
            try emit("UserPromptSubmit", member)
            try rt.post("Hello", as: member)
            try emit("Stop", member)
        }
        try await waitUntil { ledger.open().count == 2 && ledger.open().allSatisfy { CrossCheck.Turn.isCheck($0.id) } }
        for delivery in ledger.open() {
            let text = try XCTUnwrap(delivery.text)
            XCTAssertTrue(text.contains("Independently review"))
            XCTAssertTrue(text.contains("Yes, the changes are ready."))
            XCTAssertEqual(text.contains("council post --as"), delivery.member != "deepseek")
        }
        for member in ["deepseek", "peer"] {
            try emit("UserPromptSubmit", member)
            try rt.post("Findings by \(member): missing tests. @all", as: member)
            try emit("Stop", member)
        }
        try await waitUntil { vm.checks.pending.isEmpty && vm.messages.count >= 7 }
        XCTAssertTrue(ledger.open().isEmpty)
        XCTAssertEqual(rt.routerStatus.budget, rt.routerStatus.budgetLeft)
        let peer = try XCTUnwrap(vm.checks.records.first { $0.reviewer == "peer" })
        XCTAssertEqual(peer.review.reply?.resolve(in: vm.messages)?.sender, "peer")
        vm.askAuthor(peer)
        let request = try XCTUnwrap(ledger.open().first)
        XCTAssertEqual(request.member, "c")
        XCTAssertTrue(request.text?.contains("Findings by peer") == true)
        XCTAssertFalse(request.text?.contains("Findings by deepseek") == true)
        try emit("UserPromptSubmit", "c")
        try rt.post("Revised: add the missing tests first.", as: "c")
        try emit("Stop", "c")
        try await waitUntil { vm.checks.pending.isEmpty && vm.messages.count >= 8 }
        XCTAssertEqual(vm.greetings.count, 3)
        XCTAssertEqual(vm.greetings, SessionAppState.load(from: dir).greetings)
        let discussion = try XCTUnwrap(Discussion(messages: vm.messages, question: 0, members: config.order,
                                                  checks: vm.checks.records, greetings: vm.greetings))
        XCTAssertEqual(discussion.voices.map(\.first), [1, nil, nil])
        XCTAssertEqual(discussion.voices.map(\.latest), [1, nil, nil])
        XCTAssertEqual(discussion.voices.first?.update?.position?.resolve(in: vm.messages)?.text,
                       "Revised: add the missing tests first.")
    }

    @MainActor
    func testAnUnreadablePostClosesTheDeliveryWithoutClaimingSilence() async throws {
        let rt = try chat()
        defer { rt.stop() }
        let dir = rt.directory
        var reported: [String] = []
        rt.onPost = { _, text, _ in reported.append(text) }
        rt.start(environment: environment)
        try hook("SessionStart", in: dir)
        try await waitUntil { rt.hasDeliveryInFlight(for: "c") }
        try hook("UserPromptSubmit", in: dir)
        try Bus(directory: dir).appendRaw(Message(id: 8, ts: "", sender: "c",
                                                kind: Message.kindUnreadable, text: Bus.unreadableText))
        try hook("Stop", in: dir)
        try await waitUntil { !rt.hasDeliveryInFlight(for: "c") }
        XCTAssertEqual(DeliveryLedger(directory: dir).all().map(\.outcome), [.posted])
        XCTAssertTrue(reported.isEmpty)
        XCTAssertFalse(try Bus(directory: dir).readAll().contains { $0.text.contains("nothing to add") })
    }

    @MainActor
    func testWindowsShareChecksAcrossRuntimeRestartsAndCanMuteOffline() throws {
        let fixture = try chat()
        let summary = try XCTUnwrap(SessionStore.chatSummary(directory: fixture.directory))
        let live = LiveSessions(launchEnvironment: environment)
        defer { live.stopAll() }
        let first = SessionViewModel(summary: summary, live: live)
        first.open()
        defer { first.close() }
        first.setMuted("c", true)
        let second = SessionViewModel(summary: summary, live: live)
        second.open()
        defer { second.close() }
        XCTAssertTrue(second.isMuted("c"))
        XCTAssertTrue(first.checks === second.checks)
        let rt = try live.start(summary: summary, config: fixture.config)
        XCTAssertTrue(first.checks === rt.checks)
        XCTAssertTrue(rt.muted.contains("c"))
        second.setMuted("c", false)
        second.stopMembers()
        XCTAssertFalse(second.isMuted("c"))
        let restarted = try live.start(summary: summary, config: fixture.config)
        XCTAssertTrue(first.checks === restarted.checks)
        XCTAssertFalse(restarted.muted.contains("c"))
    }

    @MainActor
    func testInterruptedCheckIsNeverAutomaticallyRedelivered() async throws {
        let fixture = try chat()
        let dir = fixture.directory
        let ledger = DeliveryLedger(directory: dir)
        try ledger.open(Delivery(id: CrossCheck.Turn().deliveryID, member: "c", opened: "earlier",
                                 upToMessageId: 0, text: "a saved review request"))
        fixture.start(environment: environment)
        defer { fixture.stop() }
        try hook("SessionStart", in: dir)
        try await waitUntil { fixture.hasDeliveryInFlight(for: "c") }
        try hook("UserPromptSubmit", in: dir)
        try fixture.post("hello", as: "c")
        try hook("Stop", in: dir)
        try await waitUntil { !fixture.hasDeliveryInFlight(for: "c") }
        try fixture.post("poll router", as: Message.systemSender)
        try await waitUntil { fixture.messages.last?.text == "poll router" }
        XCTAssertEqual(ledger.all().map(\.outcome), [.interrupted, .posted])
        XCTAssertTrue(ledger.open().isEmpty)
    }

    func testHookTimestampsKeepTheirZoneAndFractions() throws {
        func date(_ ts: String) throws -> Date {
            try XCTUnwrap(RawEvent(ts: ts, member: "a", backend: "dsh", hook: "Stop", payload: .null).date)
        }
        XCTAssertEqual(try date("1970-01-01T00:00:00.375Z").timeIntervalSince1970, 0.375, accuracy: 0.0001)
        XCTAssertEqual(try date("1970-01-01T02:00:00+02:00").timeIntervalSince1970, 0, accuracy: 0.0001)
        let local = "2026-01-01T12:00:00"
        XCTAssertEqual(try date(local), MessageTime.parse(local))
    }

    @MainActor
    func testRestartSkipsOldHooksAndTreatsEarlierPostsAsHistory() async throws {
        let rt = try chat()
        defer { rt.stop() }
        var received: [String] = []
        var posts: [String] = []
        rt.onEvent = { _, raw, _ in received.append(raw.payload["session_id"]?.stringValue ?? "?") }
        rt.onPost = { _, text, _ in posts.append(text) }
        try hook("SessionStart", in: rt.directory, id: "before")
        rt.start(environment: environment)
        try hook("SessionStart", in: rt.directory, id: "old")
        try rt.post("old post", as: "c")
        rt.stop()
        rt.start(environment: environment)
        try rt.post("new post", as: "c")
        try hook("SessionStart", in: rt.directory, member: "not-launched")
        try hook("SessionStart", in: rt.directory)
        try await waitUntil { rt.appState.sessionIds["c"] == "current" && posts.contains("new post") }

        XCTAssertEqual(received, ["current"])
        XCTAssertEqual(posts, ["new post"])
        XCTAssertEqual(rt.messages.map(\.text), ["old post", "new post"])
        XCTAssertNil(rt.appState.sessionIds["not-launched"])
    }

    @MainActor
    func testRetryIgnoresOldExitAndUndeliveredHook() async throws {
        let fixture = try chat()
        let summary = try XCTUnwrap(SessionStore.chatSummary(directory: fixture.directory))
        let live = LiveSessions(launchEnvironment: environment)
        defer { live.stopAll() }
        let rt = try live.start(summary: summary, config: fixture.config)
        let original = try XCTUnwrap(rt.host(for: "c"))
        let oldExit = try XCTUnwrap(original.onExit)
        original.stop()
        XCTAssertFalse(rt.appState.live)
        XCTAssertTrue(live.runtime(for: summary.id) === rt, "an actionable error still needs its Retry card")
        try hook("Stop", in: rt.directory, id: "old")
        var hooks: [String] = []
        rt.onEvent = { _, raw, _ in hooks.append(raw.hook) }
        rt.restart("c", environment: environment, resume: false)
        oldExit(original, 1)
        try hook("SessionStart", in: rt.directory)
        try await waitUntil { rt.appState.sessionIds["c"] == "current" }

        XCTAssertTrue(SessionAppState.load(from: rt.directory).live)
        XCTAssertEqual(hooks, ["SessionStart"])
        XCTAssertFalse(rt.state(of: "c").hasGivenUp)
    }

    @MainActor
    func testBusKeepsIdenticalIDsAndDoesNotRedeliverHistoryOnReplacement() async throws {
        let rt = try chat()
        defer { rt.stop() }
        let bus = Bus(directory: rt.directory)
        var posts: [String] = []
        rt.onPost = { _, text, _ in posts.append(text) }
        let first = Message(id: 9, ts: "", sender: "c", text: "first")
        let second = Message(id: 9, ts: "", sender: "c", text: "second")
        try bus.appendRaw(first)
        rt.start(environment: environment)
        try bus.appendRaw(second)
        try await waitUntil { rt.messages.count == 2 }
        let third = Message(id: 8, ts: "", sender: "c", text: "third")
        let replacement = try Data(contentsOf: bus.logURL) + JSONEncoder().encode(third) + [0x0a]
        try replacement.write(to: bus.logURL, options: .atomic)
        try await waitUntil { rt.messages.count == 3 }
        XCTAssertEqual(posts, ["second", "third"])
        XCTAssertEqual(rt.messages, [first, second, third])
    }

    @MainActor
    func testMuteDefersBriefingAndInterruptedTurnUntilUnmute() async throws {
        let fixture = try chat()
        let dir = fixture.directory
        try SessionAppState.update(in: dir) { $0.muted = ["c"] }
        let rt = SessionRuntime(id: fixture.id, directory: dir, config: fixture.config)
        defer { rt.stop() }
        let ledger = DeliveryLedger(directory: dir)
        try ledger.open(Delivery(member: "c", opened: "earlier", upToMessageId: 0, text: "question"))
        rt.start(environment: environment)
        try hook("SessionStart", in: dir)
        try await waitUntil { rt.appState.sessionIds["c"] == "current" }
        try rt.post("while muted", as: Message.systemSender)
        try await waitUntil { rt.messages.last?.text == "while muted" }
        XCTAssertTrue(ledger.open().isEmpty)
        XCTAssertTrue(rt.awaitingBriefing.contains("c"))

        rt.setMuted("c", false)
        try await waitUntil { rt.hasDeliveryInFlight(for: "c") }
        rt.setMuted("c", true)
        try hook("UserPromptSubmit", in: dir)
        try rt.post("hello", as: "c")
        try hook("Stop", in: dir)
        try await waitUntil { !rt.hasDeliveryInFlight(for: "c") }
        try rt.post("still muted", as: Message.systemSender)
        try await waitUntil { rt.messages.last?.text == "still muted" }
        XCTAssertEqual(ledger.all().map(\.outcome), [.interrupted, .posted])
        XCTAssertFalse(rt.messages.contains { $0.text.contains("nothing to add") })

        rt.setMuted("c", false)
        try await waitUntil { rt.hasDeliveryInFlight(for: "c") }
        XCTAssertEqual(ledger.open().map(\.text), [Briefing.interruptedNote + "question"])
    }

    @MainActor
    func testLastCleanExitFreesLiveSlotAndRouterLock() async throws {
        let fixture = try chat(command: "exit 0")
        let summary = try XCTUnwrap(SessionStore.chatSummary(directory: fixture.directory))
        let live = LiveSessions(launchEnvironment: environment)
        defer { live.stopAll() }
        try live.start(summary: summary, config: fixture.config)
        try await waitUntil { live.count == 0 }
        XCTAssertNil(live.runtime(for: summary.id))
        XCTAssertNil(RouterLock(directory: fixture.directory).holder())
        XCTAssertFalse(SessionAppState.load(from: fixture.directory).live)
    }

    @MainActor
    func testRefusedStartDoesNotClearSavedResumeOrTakeSomeoneElsesLock() throws {
        let fixture = try chat()
        let dir = fixture.directory
        let lock = RouterLock(directory: dir)
        let owner = try lock.acquire()
        defer { lock.release() }
        try SessionAppState.update(in: dir) { $0.live = true; $0.sessionIds = ["c": "saved"] }
        var config = fixture.config
        config.cwd = dir.appendingPathComponent("missing").path
        let live = LiveSessions(launchEnvironment: environment)
        let summary = try XCTUnwrap(SessionStore.chatSummary(directory: dir))
        XCTAssertThrowsError(try live.start(summary: summary, config: config))
        XCTAssertEqual(lock.holder(), owner)
        XCTAssertTrue(SessionAppState.load(from: dir).live)
        XCTAssertEqual(live.count, 0)
    }
}
