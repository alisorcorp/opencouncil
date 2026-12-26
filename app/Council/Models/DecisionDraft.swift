import Foundation
import CouncilCore

/// Capture the originating project and selected passage at the moment the sheet opens.
struct DecisionDraft: Identifiable {
    let id = UUID()
    let sessionID: String
    let project: String?
    let initial: ProjectDecision?
}

extension SessionViewModel {
    func saveDecision(_ index: Int, excerpt: String? = nil) {
        guard let entry = ProjectDecision(session: summary, messages: messages, index: index, excerpt: excerpt)
        else { return }
        decisionDraft = DecisionDraft(sessionID: summary.id, project: cwd, initial: entry)
    }

    func showDecisions() {
        guard summary.kind == .chat else { return }
        decisionDraft = DecisionDraft(sessionID: summary.id, project: cwd, initial: nil)
    }
}
