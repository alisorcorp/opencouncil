import Foundation

/// One user question and the members who answered it. Checks can complete many
/// questions later, so associate them by the source record, never by proximity.
public struct Discussion: Equatable, Sendable {
    public struct Voice: Equatable, Sendable, Identifiable {
        public let id: String
        public let first: Int?
        public let latest: Int?
        public let review: CrossCheck?
        public let update: CrossCheck?
    }

    public let question: Int
    public let voices: [Voice]

    public static func questions(in messages: [Message]) -> [Int] {
        messages.indices.filter { messages[$0].isContent && messages[$0].isFromUser }
    }

    public init?(messages: [Message], question: Int, members: [String], checks: [CrossCheck],
                 greetings: Set<ChatAnchor> = []) {
        guard messages.indices.contains(question), messages[question].isFromUser, messages[question].isContent else { return nil }
        self.question = question
        let start = question + 1
        let end = messages[start...].firstIndex(where: { $0.isFromUser && $0.isContent }) ?? messages.endIndex
        let range = start..<end
        var excluded = Set<Int>()
        for ref in greetings where range.contains(ref.index) && ref.resolve(in: messages) != nil {
            excluded.insert(ref.index)
        }
        var reviews = [String: CrossCheck]()
        var updates = [String: CrossCheck]()
        for check in checks {
            for ref in [check.review.reply, check.revision?.reply].compactMap({ $0 }) {
                if range.contains(ref.index), ref.resolve(in: messages) != nil { excluded.insert(ref.index) }
            }
            guard !check.method.isDiscussion, range.contains(check.source.index),
                  check.source.resolve(in: messages) != nil else { continue }
            let author = check.source.sender
            if check.method != .reflection { reviews[author] = check }
            if let position = check.position, position.sender == author,
               position.resolve(in: messages) != nil,
               position.index > (updates[author]?.position?.index ?? -1) {
                updates[author] = check
            }
        }
        var first = [String: Int]()
        var latest = [String: Int]()
        for index in range where !excluded.contains(index) {
            let message = messages[index]
            guard message.isContent, !message.isFromSystem else { continue }
            if first[message.sender] == nil { first[message.sender] = index }
            latest[message.sender] = index
        }
        voices = members.map { name in
            Voice(id: name, first: first[name], latest: latest[name], review: reviews[name], update: updates[name])
        }
    }
}
