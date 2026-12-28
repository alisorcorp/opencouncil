import SwiftUI
import CouncilCore

struct ConversationView: View {
    @Bindable var vm: SessionViewModel
    @Environment(SessionsModel.self) private var sessions: SessionsModel?

    var body: some View {
        VStack(spacing: 0) {
            ChatHeader(vm: vm)
                .disabled(vm.detailMode != .conversation)
            if let error = vm.loadError {
                EmptyState(title: "Couldn’t read this chat", detail: error)
            } else {
                if let error = vm.startError {
                    SessionProblemCard(vm: vm, message: error)
                        .padding(.horizontal, 20).padding(.bottom, 8)
                }
                if !vm.sessionProblems.isEmpty || !vm.attention.isEmpty {
                    ViewThatFits(in: .vertical) {
                        MemberCards(vm: vm).fixedSize(horizontal: false, vertical: true)
                        ScrollView { MemberCards(vm: vm) }
                    }
                    .frame(maxHeight: 154)
                    .fixedSize(horizontal: false, vertical: true)
                }
                GeometryReader { geometry in
                    let width = geometry.size.width
                    let compact = width < 725
                    let inspectorWidth = min(326, max(262, width * 0.295))
                    HStack(alignment: .top, spacing: 0) {
                        column
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        if vm.showsCheck, !compact {
                            CrossCheckPane(vm: vm)
                                .frame(width: inspectorWidth)
                                .padding(.trailing, 20).padding(.bottom, 19)
                        }
                    }
                    .overlay(alignment: .trailing) {
                        if vm.showsCheck, compact {
                            ZStack(alignment: .trailing) {
                                Color.black.opacity(0.16)
                                    .contentShape(Rectangle())
                                    .onTapGesture { vm.showsCheck = false }
                                CrossCheckPane(vm: vm, compact: true)
                                    .frame(width: min(340, max(230, width - 40)))
                                    .shadow(color: .black.opacity(0.24), radius: 20, y: 8)
                                    .padding(.trailing, 12).padding(.bottom, 12)
                            }
                        }
                    }
                }
            }
        }
        .councilLinks(folder: vm.linkFolder)
        .alert("Couldn’t send message", isPresented: Binding(
            get: { vm.sendError != nil }, set: { if !$0 { vm.sendError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(vm.sendError ?? "")
        }
        .sheet(isPresented: $vm.capReached) {
            LiveCapSheet(title: vm.title, sessions: vm.runningSessions,
                         onTake: { vm.takeSlot(from: $0) }) { vm.capReached = false }
        }
        .sheet(item: $vm.branchPoint) { point in
            if let sessions { BranchChatSheet(point: point, sessions: sessions, writer: vm.config?.writer) }
        }
        .sheet(item: $vm.decisionDraft) { draft in DecisionSheet(vm: vm, draft: draft) }
    }

    private var column: some View {
        VStack(spacing: 0) {
            switch vm.chatTab {
            case .conversation:
                ConversationTranscript(vm: vm)
                    .id(vm.summary.id)
                    .overlay {
                        if vm.messages.isEmpty {
                            VStack(spacing: 8) {
                                HStack(spacing: -4) {
                                    ForEach(vm.baseAgents) { member in
                                        Avatar(label: member.label, color: Palette.member(member.colorIndex),
                                               size: 32, image: member.avatar)
                                            .overlay(Circle().stroke(Palette.canvas, lineWidth: 2))
                                    }
                                }
                                Text("Start the conversation").font(Typography.title2)
                                Text("Ask everyone, or use @ to choose a member.")
                                    .font(Typography.body).foregroundStyle(Palette.secondaryText)
                            }
                            .allowsHitTesting(false)
                        }
                    }
            case .changed:
                WhatChangedView(vm: vm)
            }
            ActivityLine(vm: vm)
                .councilReadingWidth()
            ComposerView(vm: vm)
                .id(vm.summary.id)
                .disabled(vm.detailMode != .conversation)
                .councilReadingWidth()
        }
    }
}

/// Browsing a chat never starts a model. Resume, stop and member controls stay
/// available even with the sidebar hidden.
private struct ChatHeader: View {
    let vm: SessionViewModel
    @Environment(\.openWindow) private var openWindow
    @Environment(SessionsModel.self) private var sessions: SessionsModel?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Text(vm.title)
                    .font(Typography.font(26, .bold)).foregroundStyle(Palette.ink)
                    .lineLimit(1).truncationMode(.tail)
                    .help(vm.title)
                Spacer(minLength: 2)
                Button { vm.toggleChecks() } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "sidebar.right")
                            .foregroundStyle(vm.showsCheck ? Palette.accent : Palette.secondaryText)
                        Text("Cross-check").font(Typography.font(13, .semibold))
                        if vm.checks.pending.contains(where: { !$0.method.isDiscussion }) { ProgressView().controlSize(.mini) }
                    }
                    .padding(.horizontal, 11).frame(height: 34).councilEdge(radius: 9)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain).fixedSize()
                .help("Show or hide cross-checks (⇧⌘K)")
                .keyboardShortcut("k", modifiers: [.shift, .command])
                .accessibilityValue(vm.showsCheck ? "Open" : "Closed")
                actions
            }
            if let origin = vm.branchOrigin, let sessions {
                BranchOriginLink(origin: origin, sessions: sessions)
            }
            HStack(spacing: 4) {
                ForEach(ChatTab.allCases, id: \.self) { tab in
                    ChatTabButton(tab: tab, selected: vm.chatTab == tab) {
                        if tab == .changed && vm.chatTab != tab {
                            vm.selectedQuestion = nil
                            if let i = vm.checkedSourceIndex { vm.showChanges(for: i) }
                        }
                        vm.chatTab = tab
                    }
                }
                Spacer(minLength: 2)
                if vm.config?.writer != nil, let index = latestWriterMessage {
                    Button { vm.reviewChanges(from: index) } label: {
                        Image(systemName: "doc.text.magnifyingglass")
                    }
                    .buttonStyle(QuietButtonStyle())
                    .help("Ask the reviewers to check the latest file changes")
                    .accessibilityLabel("Review file changes")
                }
                UsageButton(vm: vm)
                Button { vm.showDecisions() } label: { Image(systemName: "books.vertical") }
                    .buttonStyle(QuietButtonStyle()).help("Project decisions (⇧⌘D)")
                    .keyboardShortcut("d", modifiers: [.shift, .command])
                    .accessibilityLabel("Project decisions")
                memberControl
            }
        }
        .padding(.leading, 29).padding(.trailing, 19)
        .padding(.top, 20).padding(.bottom, 16)
    }

    private var latestWriterMessage: Int? {
        guard let name = vm.config?.writer else { return nil }
        return vm.messages.indices.last {
            vm.messages[$0].isContent && vm.messages[$0].sender == name && !vm.isGreeting($0)
                && vm.discussionReview(at: $0) == nil
        }
    }

    @ViewBuilder
    private var memberControl: some View {
        if vm.isLive {
            Button { vm.stopMembers() } label: {
                HStack(spacing: 6) {
                    Image(systemName: "stop.fill").font(.system(size: 9))
                    Text("Stop members").font(Typography.calloutMedium)
                }
                .padding(.horizontal, 8).frame(height: 28).contentShape(Rectangle())
            }.buttonStyle(.plain).foregroundStyle(Palette.secondaryText)
                .help("Stop the members in this chat")
        } else if vm.loadError == nil {
            Button { vm.startMembers(resume: vm.wasLive) } label: {
                HStack(spacing: 6) {
                    Image(systemName: "play.fill").font(.system(size: 9))
                    Text(vm.wasLive ? "Resume" : "Start members").font(Typography.calloutMedium)
                }
                .padding(.horizontal, 8).frame(height: 28).contentShape(Rectangle())
            }
            .buttonStyle(.plain).foregroundStyle(Palette.secondaryText)
            .help(vm.wasLive ? "Resume the previous member sessions" : "Start members now, or just send a message")
        }
    }

    private var actions: some View {
        Menu {
            Button { vm.showDecisions() } label: { Label("Project decisions…", systemImage: "books.vertical") }
            if let last = vm.messages.indices.last {
                Button { vm.branch(from: last) } label: { Label("Branch from latest…", systemImage: "arrow.triangle.branch") }
            }
            if let index = latestWriterMessage {
                Button { vm.reviewChanges(from: index) } label: {
                    Label("Review file changes…", systemImage: "doc.text.magnifyingglass")
                }
            }
            Toggle("Show greetings and quiet turns", isOn: Binding(
                get: { vm.showConnectionMessages }, set: { vm.showConnectionMessages = $0 }
            ))
            Divider()
            if vm.config?.members.values.contains(where: { $0.terminalBackend == .agy }) == true {
                Button("Gemini permissions…") { openWindow(id: "environment") }
            }
            if vm.config?.canChooseLeanClaude == true {
                Toggle("Lean Claude launch (skip personal MCP servers)", isOn: Binding(
                    get: { vm.leanClaude }, set: { vm.leanClaude = $0 }
                ))
                .disabled(vm.isLive)
                .help(vm.isLive ? "Stop members to change how Claude launches."
                      : "Skip MCP servers from personal and project settings for this chat.")
            }
            if !vm.isLive && vm.wasLive {
                Button("Start fresh") { vm.startMembers() }
            }
            if vm.isLive { Button("Stop members") { vm.stopMembers() } }
            Button { SessionExport.export(vm.summary) } label: {
                Label("Export as HTML…", systemImage: "square.and.arrow.up")
            }
        } label: {
            Image(systemName: "ellipsis").font(.system(size: 14, weight: .semibold))
                .frame(width: 26, height: 30).contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .accessibilityLabel("Chat actions").help("Chat actions")
    }
}

private extension SessionViewModel {
    var checkedSourceIndex: Int? {
        guard showsCheck else { return nil }
        return checkDraft?.source.index ?? selectedCheck?.source.index
    }
}

private struct ChatTabButton: View {
    let tab: ChatTab
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(tab.rawValue).font(Typography.font(13, .medium))
                .foregroundStyle(selected || hovering ? Palette.ink : Palette.secondaryText)
                .padding(.horizontal, 13).frame(height: 31)
                .background {
                    if selected { Color.clear.councilEdge(radius: 17) }
                    else if hovering { Capsule().fill(Palette.hover) }
                }.contentShape(Capsule())
        }
        .buttonStyle(.plain).fixedSize().onHover { hovering = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
