import Foundation
import CouncilCore

/// Turns each batch of the log into conversation rows. Keep the previous day and sender between
/// batches so the next post doesn't require parsing every timestamp in the chat again.
struct ConversationLayout: Sendable {
    struct Row: Equatable, Identifiable, Sendable {
        enum Kind: Equatable, Sendable {
            case day(Date)
            case note(Message)
            case message(Message, showHeader: Bool)
        }

        let kind: Kind
        let date: Date?
        /// Position in the layout. A message id is a nanosecond timestamp and two members posting at the same
        /// moment share one; keying rows by id made `ForEach` draw one of the two and drop the other.
        let position: Int
        /// Day separators share the index of the first record of the day.
        let messageIndex: Int
        /// For a separator or note, the next tick (possibly one past the end).
        let momentIndex: Int

        var id: Int { position }
    }

    /// Ticks point back into the log. No copies of long messages or searches for their
    /// preceding questions while scrolling, navigating by keyboard or hovering.
    struct Moment: Equatable, Sendable {
        let messageIndex: Int
        let questionIndex: Int?
        var isQuestion: Bool { messageIndex == questionIndex }
    }

    static let continuationWindow: TimeInterval = 5 * 60

    /// Stable across appends. A full log replay can reuse positions for different messages.
    let generation = UUID()
    private(set) var rows: [Row] = []
    private(set) var moments: [Moment] = []
    private(set) var messageRows: [Int] = []
    private let calendar: Calendar
    private var lastDay: Date?
    private var lastBubble: (sender: String, date: Date)?

    init(_ messages: [Message] = [], calendar: Calendar = .current) {
        self.calendar = calendar
        append(messages)
    }

    static func rows(for messages: [Message], calendar: Calendar = .current) -> [Row] {
        ConversationLayout(messages, calendar: calendar).rows
    }

    /// The preview of a question includes its first reply, if one has arrived. A reply's
    /// preview pairs the selected reply with its question, even across batches and days.
    func replyIndex(for momentIndex: Int) -> Int? {
        guard moments.indices.contains(momentIndex) else { return nil }
        let next = moments[momentIndex].isQuestion ? momentIndex + 1 : momentIndex
        guard moments.indices.contains(next), !moments[next].isQuestion else { return nil }
        return moments[next].messageIndex
    }

    private mutating func add(_ kind: Row.Kind, date: Date?) {
        rows.append(Row(kind: kind, date: date, position: rows.count,
                        messageIndex: messageRows.count, momentIndex: moments.count))
    }

    mutating func append(_ messages: [Message]) {
        for m in messages {
            let date = m.date
            if let date {
                let day = calendar.startOfDay(for: date)
                if lastDay != day {
                    add(.day(day), date: day)
                    lastDay = day
                    lastBubble = nil
                }
            }
            if m.isNote {
                add(.note(m), date: date)
                messageRows.append(rows.count - 1)
                lastBubble = nil
                continue
            }
            var continues = false
            if let prev = lastBubble, prev.sender == m.sender, let date {
                continues = date >= prev.date && date.timeIntervalSince(prev.date) < Self.continuationWindow
            }
            add(.message(m, showHeader: !continues), date: date)
            if m.isContent {
                let index = messageRows.count
                moments.append(Moment(messageIndex: index,
                                      questionIndex: m.isFromUser ? index : moments.last?.questionIndex))
            }
            messageRows.append(rows.count - 1)
            lastBubble = date.map { (m.sender, $0) }
        }
    }
}
