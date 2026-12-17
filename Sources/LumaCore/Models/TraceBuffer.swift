import Foundation

public struct ThreadTraceProposal: Identifiable, Sendable {
    public let id = UUID()
    public let sessionID: UUID
    public let threadID: UInt
    public let threadName: String?
    public let buffer: TraceBuffer

    public var threadLabel: String {
        threadName ?? "tid \(threadID)"
    }
}

public struct TraceBuffer: Codable, Equatable, Sendable {
    public static let defaultSize = 32 * 1024 * 1024
    private static let largestSizeChoice = 512 * 1024 * 1024

    public var size: Int
    public var overrun: TraceOverrun

    public init(size: Int = TraceBuffer.defaultSize, overrun: TraceOverrun = .dropNewest) {
        self.size = size
        self.overrun = overrun
    }

    public static func sizeChoices(including size: Int) -> [Int] {
        let doublings = sequence(first: 4 * 1024 * 1024) { $0 * 2 }.prefix { $0 <= largestSizeChoice }
        return Set(doublings).union([size]).sorted()
    }

    public static func describe(size: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .memory)
    }

    private enum CodingKeys: String, CodingKey {
        case size
        case overrun
    }

    public init(from decoder: Decoder) throws {
        try decoder.refuseUnknownKeys(CodingKeys.self)
        let c = try decoder.container(keyedBy: CodingKeys.self)
        size = try c.decode(Int.self, forKey: .size)
        overrun = try c.decode(TraceOverrun.self, forKey: .overrun)
    }

    init?(agentJSON: [String: Any]) {
        guard let capacity = agentJSON["capacity"] as? Int,
            let policy = agentJSON["overrun"] as? String,
            let overrun = TraceOverrun(agentPolicy: policy)
        else { return nil }
        self.init(size: capacity, overrun: overrun)
    }

    var agentJSON: JSONObject {
        ["capacity": size, "overrun": overrun.agentPolicy]
    }
}

public enum TraceOverrun: String, Codable, CaseIterable, Sendable {
    case dropNewest = "drop_newest"
    case keepNewest = "keep_newest"
    case keepEverything = "keep_everything"

    public var title: String {
        switch self {
        case .dropNewest: "Drop newest"
        case .keepNewest: "Keep newest"
        case .keepEverything: "Keep everything"
        }
    }

    public var explanation: String {
        switch self {
        case .dropNewest: "When records arrive faster than they are read, new ones are dropped."
        case .keepNewest:
            "When records arrive faster than they are read, the oldest unread ones are discarded, so what led up to the stop is kept."
        case .keepEverything:
            "When records arrive faster than they are read, the traced thread waits, so nothing is lost and it runs no faster than it is read."
        }
    }

    init?(agentPolicy: String) {
        guard let overrun = Self.allCases.first(where: { $0.agentPolicy == agentPolicy }) else { return nil }
        self = overrun
    }

    var agentPolicy: String {
        switch self {
        case .dropNewest: "drop-newest"
        case .keepNewest: "drop-oldest"
        case .keepEverything: "wait"
        }
    }
}
