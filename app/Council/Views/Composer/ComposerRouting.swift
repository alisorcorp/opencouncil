import Foundation
import CouncilCore

/// One snapshot for the preview and send preflight. The attached quote is
/// deliberately separate from the draft, just as it is in Bus.append.
struct ComposerRouting {
    let text: String
    let members: [String]
    let mentions: Mentions
    let command: ChatCommand?
    let wrapping: Bool
    let recipients: [String]
    let muted: [String]
    let unavailable: [String]
    let starting: [String]
    let canAskIndependently: Bool

    init(text: String, members: [String], muted: Set<String>, launchable: [String],
         available: Set<String>, live: Bool) {
        self.text = text
        self.members = members
        let message = text.trimmingCharacters(in: .whitespacesAndNewlines)
        command = ChatCommand.parse(message)
        wrapping = ChatRouter.isWrapUpRequest(message)
        mentions = Mentions(in: text, members: members)
        let targets = (mentions.to.isEmpty ? members : mentions.to).filter { $0 != Message.userSender }
        self.muted = targets.filter { muted.contains($0) }
        unavailable = targets.filter { !muted.contains($0) && !launchable.contains($0) }
        recipients = targets.filter { !muted.contains($0) && launchable.contains($0) }
        starting = live ? [] : launchable
        canAskIndependently = command == nil && !wrapping && available.intersection(recipients).count >= 2
    }

    var unknown: [Mentions.Token] { mentions.tokens.filter { $0.target == nil } }

    var onlyHandles: Bool {
        guard !mentions.tokens.isEmpty else { return false }
        let separators = CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters)
        var start = text.startIndex
        for token in mentions.tokens {
            guard text[start..<token.range.lowerBound].unicodeScalars.allSatisfy(separators.contains) else { return false }
            start = token.range.upperBound
        }
        return text[start...].unicodeScalars.allSatisfy(separators.contains)
    }

    /// A literal handle in ordinary prose can be sent unchanged via a separate,
    /// explicitly addressed action. Return and command-Return never confirm it.
    func problem(independently: Bool) -> String? {
        if command != nil { return nil }
        if recipients.isEmpty { return "No one will reply. Choose an unmuted member." }
        if onlyHandles { return "Add a question after the names." }
        if independently && !wrapping && !canAskIndependently {
            return "Choose two available members or turn off Ask independently."
        }
        return nil
    }

    /// Offer an unambiguous single edit, including adjacent transposition (@codxe).
    /// Never infer a group mention or rewrite the draft without a click.
    var suggestedMember: String? {
        guard let spelling = unknown.first?.spelling.lowercased(), spelling.count >= 2 else { return nil }
        let candidates = members.filter { name in
            let other = name.lowercased()
            let common = spelling.commonPrefix(with: other).count
            let a = spelling.dropFirst(common), b = other.dropFirst(common)
            if a.count == b.count {
                if a.dropFirst() == b.dropFirst() { return true }
                return a.prefix(2).elementsEqual(b.prefix(2).reversed()) && a.dropFirst(2) == b.dropFirst(2)
            }
            return a.dropFirst() == b || a == b.dropFirst()
        }
        return candidates.count == 1 ? candidates[0] : nil
    }
}
