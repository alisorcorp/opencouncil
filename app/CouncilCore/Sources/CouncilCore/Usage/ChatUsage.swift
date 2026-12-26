import Foundation

/// Local to one Council chat. Missing values are distinct from reported zeros.
/// Input includes cache reads and writes. Output already includes reasoning.
public struct ChatUsage: Codable, Sendable, Equatable {
    public struct Tokens: Codable, Sendable, Equatable {
        public let input: Int
        public let output: Int
        public var total: Int { input + output }

        init?(input: Int, output: Int) {
            guard input >= 0, output >= 0, input <= Int.max - output else { return nil }
            self.input = input
            self.output = output
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            guard let value = try Self(input: c.decode(Int.self, forKey: .input),
                                       output: c.decode(Int.self, forKey: .output)) else {
                throw DecodingError.dataCorruptedError(forKey: .input, in: c, debugDescription: "Invalid token counts")
            }
            self = value
        }

        func adding(_ other: Self) -> Self? {
            guard total <= Int.max - other.total else { return nil }
            return Self(input: input + other.input, output: output + other.output)
        }
    }

    public struct Context: Codable, Sendable, Equatable {
        public let used: Int
        public let size: Int
    }

    public struct Member: Codable, Sendable, Equatable {
        public internal(set) var tokens: Tokens?
        public internal(set) var costs: [String: Decimal] = [:]
        public internal(set) var context: Context?
        private var lastCost: Cost?

        private struct Cost: Codable, Sendable, Equatable {
            let session: String
            let currency: String
            let amount: Decimal
        }

        mutating func add(_ counts: Tokens) {
            tokens = tokens.flatMap { $0.adding(counts) } ?? tokens ?? counts
        }

        /// ACP reports the latest context occupancy and a cumulative session cost.
        /// Never add repeated snapshots, or import an unknown pre-resume balance.
        mutating func recordACP(_ payload: JSONValue, session: String, resumed: Bool) {
            if let input = payload.path("tokens.input")?.countValue,
               let output = payload.path("tokens.output")?.countValue,
               let counts = Tokens(input: input, output: output) {
                add(counts)
            }
            if let used = payload.path("context.used")?.countValue,
               let size = payload.path("context.size")?.countValue, size > 0 {
                context = Context(used: used, size: size)
            }
            guard case let .number(value) = payload.path("cost.amount"), value.isFinite, value >= 0,
                  let currency = payload.path("cost.currency")?.stringValue, currency.utf8.count == 3,
                  currency.utf8.allSatisfy({ (65...90).contains($0) }),
                  let amount = Decimal(string: String(value), locale: Locale(identifier: "en_US_POSIX")) else { return }
            if let previous = lastCost, previous.session == session {
                guard previous.currency == currency, amount >= previous.amount else { return }
                costs[currency, default: 0] += amount - previous.amount
            } else if !resumed {
                costs[currency, default: 0] += amount
            }
            lastCost = Cost(session: session, currency: currency, amount: amount)
        }
    }

    public internal(set) var members: [String: Member] = [:]
    public init() {}

    public var total: Member {
        members.values.reduce(into: Member()) { result, member in
            if let counts = member.tokens { result.add(counts) }
            for (currency, cost) in member.costs { result.costs[currency, default: 0] += cost }
        }
    }

    public static let fileName = "usage.json"

    public static func load(from directory: URL) -> Self {
        let url = directory.appendingPathComponent(fileName)
        guard let file = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              file.isRegularFile == true, let size = file.fileSize, size <= 1024 * 1024,
              let data = try? Data(contentsOf: url),
              let usage = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        return usage
    }
}

private extension JSONValue {
    var countValue: Int? {
        guard case let .number(value) = self, value >= 0 else { return nil }
        return Int(exactly: value)
    }
}
