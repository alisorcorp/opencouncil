import Foundation
import Observation
import CouncilCore

/// Shared by the chat and its runtime. Leaving a chat keeps the check alive.
/// The only time a saved request can be sent is the click that queued it.
@MainActor @Observable
final class CheckBook {
    private(set) var records: [CrossCheck] = [] { didSet { indexRecords() } }
    private(set) var pending: [CrossCheck] = []
    private(set) var discussionReplies: [Int: CrossCheck] = [:]
    private(set) var storageIssue: String?
    private let directory: URL
    private let readOnly: Bool
    // Only a post made by the target during this precise delivery can be attached.
    @ObservationIgnored private var candidates: [String: ChatAnchor] = [:]

    init(directory: URL) {
        self.directory = directory
        do {
            records = try CrossCheck.load(from: directory)
            readOnly = false
        } catch CocoaError.fileReadNoSuchFile {
            readOnly = false
        } catch {
            storageIssue = CrossCheck.Issue.storage.localizedDescription
            readOnly = true
        }
        for i in records.indices where records[i].current.pending {
            records[i].current.status = .failed
            records[i].current.issue = "This check was interrupted. Retry when you’re ready."
        }
        // Initial assignment does not fire a property observer.
        indexRecords()
    }

    private func indexRecords() {
        pending = records.filter { $0.current.pending }
        var replies = [Int: CrossCheck]()
        for check in records where check.method.isDiscussion && check.review.status == .answered {
            if let anchor = check.review.reply { replies[anchor.index] = check }
        }
        discussionReplies = replies
    }

    func record(_ id: UUID?) -> CrossCheck? { records.first { $0.id == id } }

    func enqueue(_ check: CrossCheck) throws {
        guard !readOnly else { throw CrossCheck.Issue.storage }
        guard !pending.contains(where: { $0.recipient == check.recipient || $0.id == check.id }) else {
            throw CrossCheck.Issue.pending
        }
        var next = records
        if let i = records.firstIndex(where: { $0.id == check.id }) {
            next[i] = check
        } else {
            next.append(check)
        }
        // Persist the request before a model sees a prompt. No orphaned paid turns.
        try write(next)
        records = next
        storageIssue = nil
    }

    func begin(_ check: CrossCheck) {
        guard let i = records.firstIndex(where: { $0.id == check.id && $0.current.status == .queued }) else { return }
        records[i].current.status = .running
        persist()
    }

    @discardableResult
    func observe(_ message: Message, index: Int) -> Bool {
        guard !message.isNote, !message.isFromUser, !message.isFromSystem,
              let check = pending.first(where: { $0.recipient == message.sender && $0.current.status == .running }) else {
            return false
        }
        if message.isContent && !message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            candidates[check.current.deliveryID] = ChatAnchor(index: index, message: message)
        } else {
            candidates[check.current.deliveryID] = nil
        }
        return true
    }

    func finish(deliveryID: String, outcome: DeliveryOutcome, postID: Int64?) {
        guard CrossCheck.Turn.isCheck(deliveryID),
              let i = records.firstIndex(where: { $0.current.deliveryID == deliveryID && $0.current.status == .running }) else { return }
        let candidate = candidates.removeValue(forKey: deliveryID)
        if outcome == .posted, let candidate, candidate.id == postID {
            records[i].current.reply = candidate
            records[i].current.status = .answered
        } else {
            records[i].current.status = .failed
            records[i].current.issue = outcome == .nothingToAdd
                ? "The member finished without posting a reply."
                : "Council couldn’t confirm a reply to this check."
        }
        persist()
    }

    func fail(_ check: CrossCheck, reason: String) {
        guard let i = records.firstIndex(where: { $0.current.deliveryID == check.current.deliveryID && $0.current.pending })
        else { return }
        candidates[check.current.deliveryID] = nil
        records[i].current.status = .failed
        records[i].current.issue = reason
        persist()
    }

    func interrupt() {
        for check in pending {
            fail(check, reason: "This check was interrupted. Retry when you’re ready.")
        }
    }

    private func persist() {
        do {
            try write(records)
            storageIssue = nil
        } catch {
            storageIssue = "Couldn’t save this check. \(error.localizedDescription)"
        }
    }

    private func write(_ next: [CrossCheck]) throws {
        guard !readOnly else { throw CrossCheck.Issue.storage }
        try CrossCheck.save(next, to: directory)
    }
}
