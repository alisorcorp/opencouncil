import Foundation
import CouncilCore

enum ChatTab: String, CaseIterable {
    case conversation = "Conversation"
    case changed = "What changed"
}

struct CheckDraft: Equatable {
    let source: ChatAnchor
    let claim: String
    var reviewer: String
    var method: CrossCheck.Method
    var allReviewers = false

    var request: CrossCheck {
        CrossCheck(source: source, claim: claim, reviewer: reviewer, method: method)
    }
}

extension SessionViewModel {
    func displayName(_ sender: String) -> String {
        if sender == Message.userSender { return "You" }
        return baseAgents.first { $0.name == sender }?.label ?? sender
    }

    var selectedCheck: CrossCheck? { checks.record(checkSelection) }
    var claimChecks: [CrossCheck] { checks.records.filter { !$0.method.isDiscussion } }

    func checks(for index: Int) -> [CrossCheck] {
        checks.records.filter { !$0.method.isDiscussion && $0.source.index == index && $0.source.resolve(in: messages) != nil }
    }

    func checkForReply(_ index: Int) -> CrossCheck? {
        checks.records.first { check in
            !check.method.isDiscussion && [check.review.reply, check.revision?.reply].contains { ref in
                ref?.index == index && ref?.resolve(in: messages) != nil
            }
        }
    }

    func checkedPassage(_ index: Int) -> String? {
        guard showsCheck else { return nil }
        if let draft = checkDraft, draft.source.index == index, draft.source.resolve(in: messages) != nil {
            return draft.claim
        }
        if let check = selectedCheck, check.source.index == index, check.source.resolve(in: messages) != nil {
            return check.claim
        }
        return nil
    }

    func toggleChecks() {
        if showsCheck { showsCheck = false; return }
        if checkDraft != nil || selectedCheck != nil { showsCheck = true; return }
        if let last = claimChecks.last(where: { $0.method != .reflection }) {
            inspect(last)
        } else if let i = messages.indices.last(where: { index in
            let post = messages[index]
            return post.isContent && !post.isFromUser && !post.isFromSystem
                && config?.members[post.sender] != nil && !isGreeting(index)
        }) {
            crossCheck(i)
        } else {
            showsCheck = true
        }
    }

    /// Highlighting a claim opens an editable choice of peer and method. Only
    /// the explicit submit button starts the members or asks a question.
    func crossCheck(_ index: Int, excerpt: String? = nil, new: Bool = false) {
        guard messages.indices.contains(index) else { return }
        let source = messages[index]
        guard source.isContent, !source.isFromSystem, !source.isFromUser else { return }
        if !new, excerpt == nil, let check = checks(for: index).last(where: { $0.method != .reflection }) {
            inspect(check)
            return
        }
        let claim = (excerpt ?? source.text).trimmingCharacters(in: .whitespacesAndNewlines)
        let peers = baseAgents.filter { $0.name != source.sender && !isMuted($0.name) }
        let preferred = peers.first(where: { $0.backend == "dsh" }) ?? peers.first(where: { $0.backend == "codex" }) ?? peers.first
        let reviewer = preferred?.name ?? baseAgents.first(where: { $0.name != source.sender })?.name ?? ""
        checkDraft = CheckDraft(source: ChatAnchor(index: index, message: source), claim: claim,
                                reviewer: reviewer, method: suggestedMethod(for: reviewer))
        checkSelection = nil
        checkError = nil
        showsCheck = true
    }

    func suggestedMethod(for reviewer: String) -> CrossCheck.Method {
        switch config?.members[reviewer]?.backend {
        case "dsh": .web
        case "codex": .files
        default: .reasoning
        }
    }

    func inspect(_ check: CrossCheck) {
        checkDraft = nil
        checkSelection = check.id
        checkError = nil
        showsCheck = true
    }

    func reviewChanges(from index: Int) {
        guard messages.indices.contains(index), messages[index].sender == config?.writer else { return }
        crossCheck(index, new: true)
        checkDraft?.method = .changes
        checkDraft?.allReviewers = baseAgents.count > 2
    }

    func submitCheck(_ draft: CheckDraft) {
        guard draft.allReviewers, draft.method == .changes, draft.source.sender == config?.writer else {
            requestCheck(draft.request)
            return
        }
        let reviewers = baseAgents.filter { $0.name != draft.source.sender && !isMuted($0.name) }
        var errors: [String] = []
        for member in reviewers {
            requestCheck(CrossCheck(source: draft.source, claim: draft.claim, reviewer: member.name, method: .changes))
            if let checkError { errors.append("\(member.label) · \(checkError)") }
        }
        if !errors.isEmpty { checkError = errors.joined(separator: "\n") }
    }

    func requestCheck(_ check: CrossCheck) {
        if check.method.isDiscussion { discussionError = nil }
        else { checkError = nil }
        do {
            guard config?.members[check.recipient] != nil else { throw CrossCheck.Issue.invalidMember }
            guard !isMuted(check.recipient) else { throw CrossCheck.Issue.muted }
            _ = try check.prompt(messages: messages, directReply: config?.members[check.recipient]?.backend == "dsh")
            if !isLive { startMembers(resume: wasLive) }
            guard let rt = runtime else {
                let reason = capReached ? "Start the members, then send your request." : startError ?? CrossCheck.Issue.unavailable.localizedDescription
                if check.method.isDiscussion { discussionError = reason } else { checkError = reason }
                return
            }
            try rt.request(check)
            if !check.method.isDiscussion { inspect(check) }
        } catch {
            if check.method.isDiscussion { discussionError = error.localizedDescription }
            else { checkError = error.localizedDescription }
        }
    }

    func askAuthor(_ check: CrossCheck) {
        guard var current = checks.record(check.id), current.review.status == .answered,
              !current.method.isDiscussion, current.method != .reflection, current.revision == nil else { return }
        current.revision = CrossCheck.Turn()
        requestCheck(current)
    }

    func retryCheck(_ check: CrossCheck) {
        guard var current = checks.record(check.id), current.current.status == .failed else { return }
        current.current = CrossCheck.Turn()
        requestCheck(current)
    }

    func revisit(_ index: Int, after context: [Int]) {
        guard messages.indices.contains(index) else { return }
        let message = messages[index]
        let otherPositions = context.compactMap { i in
            messages.indices.contains(i) ? ChatAnchor(index: i, message: messages[i]) : nil
        }
        let check = CrossCheck(source: ChatAnchor(index: index, message: message),
                               claim: String(message.text.prefix(CrossCheck.maximumClaim)), reviewer: message.sender,
                               method: .reflection, context: otherPositions)
        showsCheck = true
        requestCheck(check)
    }

    func showChanges(for index: Int) {
        guard messages.indices.contains(index) else { return }
        selectedQuestion = messages[...index].lastIndex(where: { $0.isFromUser && $0.isContent })
        chatTab = .changed
    }
}
