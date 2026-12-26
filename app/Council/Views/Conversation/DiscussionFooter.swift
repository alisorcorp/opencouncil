import SwiftUI
import CouncilCore

/// Lives *inside* the transcript. Reading older replies never leaves a toolbar floating over them.
struct DiscussionFooter: View {
    let vm: SessionViewModel
    @State private var dismissed: UUID?

    private var latestRequest: CrossCheck? {
        vm.checks.records.last(where: { $0.method.isDiscussion })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let round = vm.independentRound {
                independent(round)
            }
            if let error = vm.discussionError {
                HStack {
                    Text(error).foregroundStyle(Palette.vermilion)
                    Button("Dismiss") { vm.discussionError = nil }
                }
            }
            if let request = latestRequest, request.current.pending {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    let action = request.method == .summary ? "Summarizing" : "Challenging the consensus"
                    Text("\(action) · \(vm.displayName(request.recipient))")
                    if request.current.status == .queued {
                        Button("Cancel") { vm.checks.fail(request, reason: "Request cancelled."); dismissed = request.id }
                    }
                }
            } else if vm.discussionReady {
                if let request = latestRequest, request.id != dismissed, request.current.status == .failed,
                   request.source.index == vm.conversation.moments.last?.questionIndex {
                    HStack(spacing: 9) {
                        Text(request.current.issue ?? "The member didn’t finish this request.")
                        Button("Retry") { vm.retryCheck(request) }
                        Button("Dismiss") { dismissed = request.id }
                    }
                }
                if !vm.discussionReviewers.isEmpty {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 22) { actions }.fixedSize()
                        VStack(alignment: .leading, spacing: 6) { actions }
                    }
                    .padding(.top, 4)
                    .tint(Palette.secondaryText)
                }
            }
        }
        .buttonStyle(.plain).tint(Palette.accent)
        .font(Typography.calloutMedium).foregroundStyle(Palette.secondaryText)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 6)
    }

    @ViewBuilder private var actions: some View {
        choose(.summary, symbol: "text.alignleft")
        choose(.challenge, symbol: "exclamationmark.bubble")
    }

    private func choose(_ method: CrossCheck.Method, symbol: String) -> some View {
        let previous = vm.conversation.moments.last.flatMap { vm.checks.discussionReplies[$0.messageIndex] }
        let repeatTitle = method == .summary ? "Another summary" : "Another challenge"
        let title = previous?.method == method ? repeatTitle : method.title
        return Menu {
            Text(vm.isLive ? "Choose a member · One turn" : "Starts members · One requested turn")
            ForEach(vm.discussionReviewers) { member in
                Button(member.label) { vm.requestDiscussion(method, reviewer: member.name) }
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                Text(title)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .medium))
            }
            .frame(height: 28).contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .accessibilityLabel(title)
        .help(method == .summary
              ? "Ask one member to summarize this discussion and link back to the replies."
              : "Ask one member to make the strongest evidence-based case against the leading recommendation.")
    }

    private func independent(_ round: IndependentRound) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "person.2").foregroundStyle(Palette.accent)
            if !round.waiting.isEmpty {
                Text("Independent replies · \(round.replies.count) of \(round.members.count)")
            } else if round.replies.count < 2 {
                Text("Fewer than two independent answers arrived. Ask a follow-up to continue.")
            } else {
                Text("\(round.replies.count) independent answers")
                Button {
                    vm.discuss()
                } label: {
                    Label("Discuss", systemImage: "bubble.left.and.bubble.right")
                        .foregroundStyle(vm.canDiscuss ? Palette.accent : Palette.faintText)
                        .padding(.horizontal, 10).frame(height: 28).councilEdge(radius: 8)
                }
                .disabled(!vm.canDiscuss || !vm.checks.pending.isEmpty)
                .help("Share these answers with the members who replied and invite them to discuss.")
            }
        }
        .padding(.vertical, 3)
    }
}
