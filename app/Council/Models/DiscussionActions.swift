import Foundation
import CouncilCore

extension SessionViewModel {
    func discussionReview(at index: Int) -> CrossCheck? {
        guard let request = checks.discussionReplies[index],
              request.review.reply?.resolve(in: messages) != nil else { return nil }
        return request
    }

    /// A summary, a requested objection, and a greeting cannot stand in for
    /// the council answering the latest user question.
    var hasDiscussion: Bool {
        guard let question = conversation.moments.last?.questionIndex else { return false }
        for moment in conversation.moments.reversed() {
            let i = moment.messageIndex
            if i <= question { break }
            if !messages[i].isFromSystem, !isGreeting(i), discussionReview(at: i) == nil { return true }
        }
        return false
    }

    var discussionReady: Bool {
        checks.pending.isEmpty && runtime?.discussionInProgress != true
            && independentRound?.waiting.isEmpty != false && hasDiscussion
    }

    var discussionReviewers: [AgentInfo] {
        baseAgents.filter { agent in
            guard !isMuted(agent.name), let member = config?.members[agent.name],
                  MemberLaunchSpec(name: agent.name, member: member) != nil else { return false }
            if let runtime {
                return runtime.host(for: agent.name)?.isRunning == true && !runtime.state(of: agent.name).hasGivenUp
            }
            return true
        }
    }

    func requestDiscussion(_ method: CrossCheck.Method, reviewer: String) {
        guard discussionReady, discussionReviewers.contains(where: { $0.name == reviewer }) else {
            discussionError = "Wait for the current replies or choose an available member."
            return
        }
        do {
            let request = try CrossCheck.discussion(method, reviewer: reviewer, messages: messages,
                                                   greetings: greetings, checks: checks.records)
            requestCheck(request)
        } catch { discussionError = error.localizedDescription }
    }

    func saveSummaryDecision(_ report: DiscussionReport, at index: Int) {
        guard discussionReview(at: index)?.method == .summary,
              let decision = report.decision(session: summary, messages: messages, replyIndex: index) else { return }
        decisionDraft = DecisionDraft(sessionID: summary.id, project: cwd, initial: decision)
    }

    /// Only suppress exact machine-generated notes. The greeting anchors come from
    /// the briefing delivery, so a real reply that starts with “Hello” stays visible.
    func isQuietNote(_ message: Message) -> Bool {
        message.isNote && message.isFromSystem && baseAgents.contains { message.text == "\($0.name) had nothing to add" }
    }

    func connectionLabel(at index: Int) -> String? {
        guard isGreeting(index), !isGreeting(index - 1) else { return nil }
        var last = index
        var names: Set<String> = []
        while messages.indices.contains(last), isGreeting(last) {
            names.insert(messages[last].sender)
            last += 1
        }
        if names.count == 1 { return "\(displayName(messages[index].sender)) connected" }
        let all = names == Set(baseAgents.map(\.name))
        if all && names.count == 2 { return "Both members connected" }
        return (all ? "All " : "") + "\(names.count) members connected"
    }
}
