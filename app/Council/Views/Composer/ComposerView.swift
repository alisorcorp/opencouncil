import SwiftUI
import CouncilCore

/// The message box. Typing is never blocked (R11): a chat whose members are not running starts them when the
/// first message is sent, and a message is written to the log even if the members cannot start, so nothing the
/// user typed is ever lost.
struct ComposerView: View {
    @Bindable var vm: SessionViewModel
    @State private var mention: ComposerTextView.MentionQuery?
    @State private var completion: String?
    @State private var isComposing = false
    @State private var highlighted = 0
    @State private var height: CGFloat = 21
    @State private var showingBudget = false

    /// Members whose name or label matches what has been typed after the `@`.
    private var suggestions: [AgentInfo] {
        guard let mention else { return [] }
        guard !mention.prefix.isEmpty else { return vm.agents }
        return vm.agents.filter {
            $0.name.hasPrefix(mention.prefix) || $0.label.lowercased().hasPrefix(mention.prefix)
        }
    }

    var body: some View {
        let canSend = !isComposing && vm.draft.unicodeScalars.contains { !CharacterSet.whitespacesAndNewlines.contains($0) }
        let matches = suggestions
        VStack(alignment: .leading, spacing: 0) {
            if !matches.isEmpty { MentionList(agents: matches, highlighted: highlighted, pick: complete) }
            VStack(spacing: 5) {
                if let quote = vm.quotedPassage {
                    HStack(spacing: 6) {
                        Image(systemName: "quote.opening")
                        Text(quote).lineLimit(1).truncationMode(.tail)
                        Spacer(minLength: 2)
                        Button {
                            vm.quotedPassage = nil
                            vm.composerFocus &+= 1
                            vm.saveDraft()
                        } label: { Image(systemName: "xmark") }
                            .buttonStyle(QuietButtonStyle(size: 22))
                            .help("Remove quote").accessibilityLabel("Remove quote")
                    }
                    .font(Typography.calloutMedium).foregroundStyle(Palette.accent)
                    .padding(.leading, 4)
                }
                HStack(alignment: .bottom, spacing: 9) {
                    audience
                    ComposerTextView(text: $vm.draft, mention: $mention, completion: $completion,
                                     isComposing: $isComposing, focusRequest: vm.composerFocus,
                                     onHeight: { height = $0 }, onSubmit: send, onNavigationKey: navigate)
                        .frame(height: height)
                        .overlay(alignment: .topLeading) {
                            if vm.draft.isEmpty && !isComposing {
                                Text("Message the council…").font(Typography.font(14))
                                    .foregroundStyle(Palette.faintText).lineLimit(1).padding(.top, 2)
                                    .allowsHitTesting(false).accessibilityHidden(true)
                            }
                        }
                        .padding(.vertical, 5.5)
                        .layoutPriority(1)
                    ComposerTools(vm: vm, showingBudget: $showingBudget, onWrapUp: wrapUp)
                    Button(action: send) {
                        Image(systemName: "arrow.up").font(.system(size: 16, weight: .semibold))
                    }
                    .buttonStyle(MintButtonStyle(iconOnly: true))
                    .disabled(!canSend)
                    .accessibilityLabel("Send message")
                    .help(vm.isLive ? "Send (↩) · Shift ↩ for a new line" : "Send and start the members (↩)")
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 9)
            .councilEdge(radius: 14)
        }
        .padding(.bottom, 19).padding(.top, 9)
        .onChange(of: mention) { highlighted = 0 }
    }

    private var audience: some View {
        Menu {
            Button("Everyone") { address("all") }
            Divider()
            ForEach(vm.agents) { member in
                Button(member.label + (vm.isMuted(member.name) ? " (muted)" : "")) { address(member.name) }
                    .disabled(vm.isMuted(member.name))
            }
        } label: {
            Image(systemName: "at").font(.system(size: 16, weight: .medium))
                .frame(width: 32, height: 32).foregroundStyle(Palette.secondaryText)
                .background(Palette.surface, in: RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
        }
        .menuStyle(.button).menuIndicator(.hidden).buttonStyle(.plain).fixedSize()
        .frame(width: 32, height: 32)
        .disabled(isComposing)
        .accessibilityLabel("Choose who replies").help("Choose who replies")
    }

    /// Add a recipient without disturbing the current text or a quoted passage.
    private func address(_ name: String) {
        let recipient = "@" + name
        if !vm.draft.split(whereSeparator: \.isWhitespace).contains(where: { $0.lowercased() == recipient }) {
            vm.draft = recipient + " " + vm.draft
        }
        mention = nil
        vm.composerFocus &+= 1
    }

    private func send() {
        guard !isComposing else { return }
        let message = vm.draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty else { return }
        switch ChatCommand.parse(message) {
        case .budget(let n): vm.setBudget(fromCommand: n)
        case nil:
            guard vm.send(message, quoting: vm.quotedPassage) else { return }
            vm.quotedPassage = nil
            vm.chatTab = .conversation
        }
        vm.draft = ""
        vm.saveDraft()
        mention = nil
        completion = nil
    }

    private func wrapUp() {
        vm.send("Let's wrap it up. Final conclusions, please.")
    }

    /// The text view owns the edit so it stays undoable and the caret lands after the name.
    private func complete(_ agent: AgentInfo) { completion = agent.name }

    /// Keys the mention list claims while it is open.
    private func navigate(_ key: ComposerTextView.NavigationKey) -> Bool {
        let matches = suggestions
        guard !matches.isEmpty else { return false }
        switch key {
        case .up: highlighted = max(0, highlighted - 1); return true
        case .down: highlighted = min(matches.count - 1, highlighted + 1); return true
        case .tab, .accept:
            complete(matches[min(highlighted, matches.count - 1)])
            highlighted = 0
            return true
        case .escape: mention = nil; return true
        }
    }
}

/// Secondary routing controls stay within reach without a second row of chrome.
struct ComposerTools: View {
    let vm: SessionViewModel
    @Binding var showingBudget: Bool
    let onWrapUp: () -> Void

    var body: some View {
        Menu {
            Button(action: onWrapUp) { Label("Wrap up", systemImage: "checkmark.circle") }
            Button { showingBudget = true } label: {
                let count = vm.routerStatus.map { "\($0.budgetLeft)/\($0.budget)" } ?? String(vm.replyBudget)
                Label("Reply budget · \(count) each", systemImage: "dial.low")
            }
            Divider()
            ForEach(vm.agents) { member in
                let muted = vm.isMuted(member.name)
                Button { vm.setMuted(member.name, !muted) } label: {
                    Label((muted ? "Unmute " : "Mute ") + member.label, systemImage: muted ? "bell" : "bell.slash")
                }
            }
            Divider()
            Button { vm.showDecisions() } label: { Label("Insert a decision…", systemImage: "books.vertical") }
        } label: {
            let muted = vm.agents.contains { vm.isMuted($0.name) }
            let wrapping = vm.routerStatus?.wrapping == true
            Image(systemName: muted ? "bell.slash" : wrapping ? "checkmark.circle" : "slider.horizontal.3")
                .font(.system(size: 14)).foregroundStyle(muted || wrapping ? Palette.accent : Palette.faintText)
                .frame(width: 25, height: 32).contentShape(Rectangle())
        }
        .menuStyle(.button).menuIndicator(.hidden).buttonStyle(.plain).fixedSize()
        .frame(width: 25, height: 32)
        .accessibilityLabel("Chat controls").help("Wrap up, reply budget, mutes and project decisions")
        .popover(isPresented: $showingBudget, arrowEdge: .top) {
            BudgetPopover(vm: vm, value: vm.replyBudget)
        }
    }
}

struct BudgetPopover: View {
    let vm: SessionViewModel
    @State var value: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Replies per member").font(Typography.calloutSemibold)
            Text("How many times each member may answer the others before you speak again. Typing "
                 + "/budget 20 in the chat does the same thing.")
                .font(Typography.caption).foregroundStyle(.secondary).frame(width: 240, alignment: .leading)
            Stepper("\(value)", value: $value, in: 1...999)
                .onChange(of: value) { _, n in vm.setBudget(n) }
        }
        .padding(14)
    }
}

/// The `@name` picker above the composer.
struct MentionList: View {
    let agents: [AgentInfo]
    let highlighted: Int
    let pick: (AgentInfo) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(agents.enumerated()), id: \.element.id) { i, agent in
                Button { pick(agent) } label: {
                    HStack(spacing: 8) {
                        Avatar(label: agent.label, color: Palette.member(agent.colorIndex), size: 20, image: agent.avatar)
                        Text(agent.name).font(Typography.calloutMedium)
                        Text(agent.label).font(Typography.caption).foregroundStyle(.secondary).lineLimit(1)
                        Spacer(minLength: 4)
                        Text(agent.status.label).font(Typography.caption2).foregroundStyle(Palette.faintText)
                    }
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(i == highlighted ? Palette.accent.opacity(0.15) : .clear)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: 360, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Palette.surface))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Palette.hairline))
        .shadow(color: .black.opacity(0.18), radius: 12, y: 4)
        .padding(.bottom, 6)
    }
}
