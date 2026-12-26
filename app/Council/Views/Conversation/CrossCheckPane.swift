import SwiftUI
import CouncilCore

struct ReviewAuthor: View {
    let vm: SessionViewModel
    let name: String

    var body: some View {
        let member = vm.baseAgents.first { $0.name == name }
        HStack(spacing: 7) {
            Avatar(label: vm.displayName(name), color: Palette.member(member?.colorIndex ?? 0),
                   size: 21, image: member?.avatar)
            Text(vm.displayName(name)).font(Typography.font(13.5, .semibold))
                .foregroundStyle(Palette.ink).lineLimit(1)
        }
    }
}

struct CrossCheckPane: View {
    let vm: SessionViewModel
    var compact = false
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
                Text("Cross-check").font(Typography.font(17, .semibold)).foregroundStyle(Palette.ink)
                Spacer(minLength: 4)
                if !vm.claimChecks.isEmpty { history }
                Button { vm.showsCheck = false } label: { Image(systemName: "xmark") }
                    .buttonStyle(QuietButtonStyle()).help("Close cross-check")
                    .accessibilityLabel("Close cross-check")
            }
            .padding(.horizontal, 15).padding(.top, 13).padding(.bottom, 4)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let issue = vm.checks.storageIssue { warning(issue) }
                    if let draft = vm.checkDraft {
                        if draft.source.resolve(in: vm.messages) != nil {
                            claim(draft.claim, source: draft.source)
                            CheckChoices(vm: vm, draft: draft)
                        } else { warning(CrossCheck.Issue.missingSource.localizedDescription) }
                    } else if let check = vm.selectedCheck {
                        if check.source.resolve(in: vm.messages) != nil {
                            claim(check.claim, source: check.source)
                            result(check)
                        } else { warning(CrossCheck.Issue.missingSource.localizedDescription) }
                    } else {
                        introduction
                    }
                    if let error = vm.checkError { warning(error) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16).padding(.top, 9).padding(.bottom, 16)
            }
            .id(vm.checkDraft?.source.index.description ?? vm.checkSelection?.uuidString ?? "empty")
            .scrollBounceBehavior(.basedOnSize)
        }
        .councilEdge(radius: 16)
        .onChange(of: vm.checkDraft?.source) { expanded = false }
        .onChange(of: vm.checkSelection) { expanded = false }
        .accessibilityElement(children: .contain)
    }

    private var history: some View {
        Menu {
            ForEach(vm.claimChecks.reversed()) { check in
                Button {
                    vm.inspect(check)
                } label: {
                    let line = "\(vm.displayName(check.reviewer)) · \(check.claim.prefix(58))"
                    if check.id == vm.checkSelection { Label(line, systemImage: "checkmark") }
                    else { Text(line) }
                }
            }
        } label: {
            Image(systemName: "clock.arrow.circlepath").font(.system(size: 14)).foregroundStyle(Palette.faintText)
                .frame(width: 25, height: 25)
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .help("Check history").accessibilityLabel("Check history")
    }

    private var introduction: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Choose a claim").font(Typography.title3)
            Text("Select text in a reply or click its viewfinder to ask a second member for evidence.")
                .foregroundStyle(Palette.secondaryText).lineSpacing(4)
            if vm.baseAgents.count < 2 {
                Text("A cross-check needs two members.").foregroundStyle(Palette.faintText)
            }
        }
        .font(Typography.body).fixedSize(horizontal: false, vertical: true)
    }

    private func claim(_ text: String, source: ChatAnchor) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                go(to: source)
            } label: {
                HStack(spacing: 5) {
                    Text("\(vm.displayName(source.sender))’s claim").lineLimit(1)
                    Image(systemName: "arrow.up.left").font(.system(size: 10))
                }
                .foregroundStyle(Palette.secondaryText).font(Typography.calloutMedium)
            }
            .buttonStyle(.plain).help("Show original message")
            Text("“\(text)”").font(Typography.font(14, .medium)).foregroundStyle(Palette.ink)
                .lineSpacing(4).lineLimit(expanded ? nil : 6)
                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            if text.count > 180 || text.filter({ $0 == "\n" }).count > 3 {
                Button(expanded ? "Show less" : "Full claim") { expanded.toggle() }
                    .buttonStyle(.plain).font(Typography.calloutMedium).foregroundStyle(Palette.accent)
            }
        }
    }

    @ViewBuilder
    private func result(_ check: CrossCheck) -> some View {
        let siblings = vm.checks(for: check.source.index).filter { $0.claim == check.claim && $0.method != .reflection }
        if siblings.count > 1 {
            Menu {
                ForEach(siblings) { sibling in
                    Button("\(vm.displayName(sibling.reviewer)) · \(sibling.method.title)") { vm.inspect(sibling) }
                }
            } label: {
                Text("\(siblings.count) checks on this claim").font(Typography.calloutMedium)
            }
            .menuStyle(.borderlessButton).fixedSize()
        }
        answer(check.review, from: check.reviewer, check: check)
        if let revision = check.revision {
            Divider()
            answer(revision, from: check.source.sender, check: check)
        } else if check.method != .reflection, check.review.reply?.resolve(in: vm.messages) != nil {
            Button { vm.askAuthor(check) } label: {
                Label("Ask \(vm.displayName(check.source.sender)) to reconsider", systemImage: "arrow.uturn.backward")
                    .frame(maxWidth: .infinity).multilineTextAlignment(.center)
                    .padding(.horizontal, 8).padding(.vertical, 9).councilEdge(radius: 8)
            }
            .buttonStyle(.plain).font(Typography.bodyMedium)
            .help("Send this evidence to the original author and ask whether their position changed")
        }
        if check.current.status == .answered {
            Button {
                if vm.chatTab == .changed { vm.jump(to: check.source.index) }
                else { vm.showChanges(for: check.source.index) }
                if compact { vm.showsCheck = false }
            } label: {
                Label(vm.chatTab == .changed ? "Back to conversation" : "See what changed",
                      systemImage: vm.chatTab == .changed ? "bubble.left.and.bubble.right" : "arrow.left.arrow.right")
                    .frame(maxWidth: .infinity)
            }
            .font(Typography.bodyMedium).foregroundStyle(Palette.accent).buttonStyle(.plain)
        }
        if check.method != .reflection, let other = vm.baseAgents.first(where: {
            $0.name != check.reviewer && $0.name != check.source.sender && !vm.isMuted($0.name)
        }) {
            Button("Check with another member") {
                vm.crossCheck(check.source.index, excerpt: check.claim, new: true)
                vm.checkDraft?.reviewer = other.name
                vm.checkDraft?.method = vm.suggestedMethod(for: other.name)
            }
            .font(Typography.callout).foregroundStyle(Palette.secondaryText).buttonStyle(.plain)
            .frame(maxWidth: .infinity)
        }
    }

    private func answer(_ turn: CrossCheck.Turn, from member: String, check: CrossCheck) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                ReviewAuthor(vm: vm, name: member)
                Spacer(minLength: 0)
                if let ref = turn.reply, ref.resolve(in: vm.messages) != nil {
                    Button { go(to: ref) } label: { Image(systemName: "arrow.up.left") }
                        .buttonStyle(QuietButtonStyle(size: 22)).help("Show this reply")
                        .accessibilityLabel("Show this reply in the conversation")
                }
            }
            switch turn.status {
            case .queued, .running:
                HStack(spacing: 7) {
                    ProgressView().controlSize(.small)
                    Text(turn.status == .queued ? "Waiting for this member…" : "Checking…")
                        .font(Typography.callout).foregroundStyle(Palette.secondaryText)
                }
                if vm.state(of: member).needsAttention {
                    Button("Open terminal") { vm.toggleTerminal(for: member) }
                        .buttonStyle(.plain).foregroundStyle(Palette.accent)
                } else if turn.status == .queued {
                    Button("Cancel request") { vm.checks.fail(check, reason: "Check cancelled.") }
                        .buttonStyle(.plain).foregroundStyle(Palette.faintText).font(Typography.callout)
                }
            case .failed:
                warning(turn.issue ?? "This check didn’t finish.")
                Button("Retry") { vm.retryCheck(check) }.buttonStyle(.bordered).controlSize(.small)
            case .answered:
                if let reply = turn.reply?.resolve(in: vm.messages) {
                    MessageMarkdown(text: reply.text, members: vm.config?.order ?? [],
                                    onMention: { name in
                        if vm.config?.members[name] != nil { vm.toggleTerminal(for: name) }
                    })
                    .foregroundStyle(Palette.prose)
                    .fixedSize(horizontal: false, vertical: true)
                    if member == check.reviewer && check.method != .reflection {
                        ReviewEvidence(text: reply.text, method: check.method)
                    }
                } else {
                    warning(CrossCheck.Issue.missingEvidence.localizedDescription)
                }
            }
        }
    }

    private func go(to reference: ChatAnchor) {
        guard reference.resolve(in: vm.messages) != nil else { return }
        vm.jump(to: reference.index)
        if compact { vm.showsCheck = false }
    }

    private func warning(_ text: String) -> some View {
        Text(text).font(Typography.callout).foregroundStyle(Palette.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct CheckChoices: View {
    let vm: SessionViewModel
    let draft: CheckDraft

    private var peers: [AgentInfo] { vm.baseAgents.filter { $0.name != draft.source.sender } }
    private var eligible: [AgentInfo] { peers.filter { !vm.isMuted($0.name) } }
    private var canGroup: Bool { vm.config?.writer == draft.source.sender && peers.count > 1 }
    private var members: [AgentInfo] { draft.allReviewers ? eligible : eligible.filter { $0.name == draft.reviewer } }

    var body: some View {
        if peers.isEmpty {
            Text("This chat needs another member to check the claim.")
                .font(Typography.body).foregroundStyle(Palette.secondaryText)
        } else {
            reviewerPicker
            if draft.allReviewers {
                Text(CrossCheck.Method.changes.title).font(Typography.bodyMedium).foregroundStyle(Palette.ink)
            } else {
                methodPicker
            }
            if members.isEmpty {
                Text("Unmute a reviewer to continue.").font(Typography.callout).foregroundStyle(Palette.secondaryText)
            } else if draft.claim.count > CrossCheck.maximumClaim {
                Text(CrossCheck.Issue.emptyClaim.localizedDescription)
                    .font(Typography.callout).foregroundStyle(Palette.secondaryText)
            } else {
                Text(explanation).font(Typography.body).lineSpacing(3).foregroundStyle(Palette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                if !vm.isLive {
                    Text("Sending starts the chat members.").font(Typography.callout).foregroundStyle(Palette.faintText)
                }
                Button {
                    vm.submitCheck(draft)
                } label: {
                    Text(draft.allReviewers ? "Ask \(members.count) reviewer\(members.count == 1 ? "" : "s")" : "Run cross-check")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(MintButtonStyle())
            }
        }
    }

    private var reviewerPicker: some View {
        Menu {
            if canGroup {
                Button("All unmuted reviewers") {
                    vm.checkDraft?.allReviewers = true
                    vm.checkDraft?.method = .changes
                }
                Divider()
            }
            ForEach(peers) { peer in
                Button(peer.label + (vm.isMuted(peer.name) ? " (muted)" : "")) {
                    vm.checkDraft?.allReviewers = false
                    vm.checkDraft?.reviewer = peer.name
                    vm.checkDraft?.method = vm.suggestedMethod(for: peer.name)
                    vm.checkError = nil
                }
                .disabled(vm.isMuted(peer.name))
            }
        } label: {
            HStack(spacing: 6) {
                if draft.allReviewers {
                    Label("All reviewers", systemImage: "person.2").font(Typography.headline)
                } else {
                    ReviewAuthor(vm: vm, name: draft.reviewer)
                }
                Image(systemName: "chevron.down").font(.system(size: 10))
            }
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .accessibilityLabel("Choose reviewer")
    }

    private var methodPicker: some View {
        Menu {
            ForEach(CrossCheck.Method.allCases.filter {
                !$0.isDiscussion && $0 != .reflection && ($0 != .changes || vm.config?.writer == draft.source.sender)
            }, id: \.self) { method in
                Button(method.title) { vm.checkDraft?.method = method }
            }
        } label: {
            Text(draft.method.title).font(Typography.bodyMedium).foregroundStyle(Palette.ink)
        }
        .menuStyle(.borderlessButton)
    }

    private var explanation: String {
        switch draft.method {
        case .web:
            return "Ask for an online check with links to the sources. The reviewer may send search terms to the web."
        case .files:
            return "Ask for evidence from this project, with file paths and line numbers."
        case .changes:
            return "Each reviewer gets the same claim and inspects the files independently. Replies appear in the chat."
        case .reasoning, .reflection, .summary, .challenge:
            return "Ask for assumptions, counterexamples and any gaps in the argument."
        }
    }
}

/// Only list citations actually supplied by the member. A request for an online
/// check is not evidence that the member found a supporting source.
private struct ReviewEvidence: View {
    let text: String
    let method: CrossCheck.Method
    @State private var links: [URL] = []
    @State private var loaded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !links.isEmpty {
                DisclosureGroup {
                    ForEach(links, id: \.self) { url in
                        Link(destination: url) {
                            Label(url.host() ?? url.lastPathComponent, systemImage: url.host() == nil ? "doc" : "arrow.up.right")
                                .lineLimit(2)
                        }.help(url.absoluteString)
                    }
                } label: {
                    Text("\(links.count) cited link\(links.count == 1 ? "" : "s")")
                }
                .font(Typography.calloutMedium).tint(Palette.accent).foregroundStyle(Palette.accent)
            }
            if loaded, method == .web, !links.contains(where: { $0.scheme == "https" || $0.scheme == "http" }) {
                Text("No web sources linked").font(Typography.calloutMedium).foregroundStyle(Palette.secondaryText)
            }
        }
        .task(id: text) {
            loaded = false
            links = []
            let body = text
            let result = await Task.detached(priority: .utility) { ReviewLinks.extract(from: body) }.value
            guard !Task.isCancelled else { return }
            links = result
            loaded = true
        }
    }
}
