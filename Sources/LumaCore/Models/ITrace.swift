import Foundation
import GRDB

public struct ITrace: Codable, Identifiable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "itrace"

    public var id: UUID
    public var sessionID: UUID
    public var origin: Origin
    public var buffer: TraceBuffer
    public var scope: TraceScope
    public var displayName: String
    public var startedAt: Date
    public var stoppedAt: Date?
    public var failureReason: String?
    public var metadataJSON: Data
    public var dataSize: Int
    public var lost: Int
    public var skipped: Int

    public enum Origin: Codable, Sendable, Hashable {
        case functionCall(hookID: UUID, callIndex: Int)
        case thread(threadID: UInt, threadName: String?)

        private enum CodingKeys: String, CodingKey, CaseIterable {
            case functionCall = "function_call"
            case thread
        }

        private enum FunctionCallKeys: String, CodingKey {
            case hookID = "hook_id"
            case callIndex = "call_index"
        }

        private enum ThreadKeys: String, CodingKey {
            case threadID = "thread_id"
            case threadName = "thread_name"
        }

        public init(from decoder: Decoder) throws {
            let (c, kind) = try decoder.soleKey(CodingKeys.self, of: "a trace's origin")
            switch kind {
            case .functionCall:
                let call = try c.strictlyNested(FunctionCallKeys.self, forKey: .functionCall)
                self = .functionCall(hookID: try call.decode(UUID.self, forKey: .hookID), callIndex: try call.decode(Int.self, forKey: .callIndex))
            case .thread:
                let thread = try c.strictlyNested(ThreadKeys.self, forKey: .thread)
                self = .thread(
                    threadID: try thread.decode(UInt.self, forKey: .threadID),
                    threadName: try thread.decodeIfPresent(String.self, forKey: .threadName))
            }
        }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            switch self {
            case .functionCall(let hookID, let callIndex):
                var call = c.nestedContainer(keyedBy: FunctionCallKeys.self, forKey: .functionCall)
                try call.encode(hookID, forKey: .hookID)
                try call.encode(callIndex, forKey: .callIndex)
            case .thread(let threadID, let threadName):
                var thread = c.nestedContainer(keyedBy: ThreadKeys.self, forKey: .thread)
                try thread.encode(threadID, forKey: .threadID)
                try thread.encodeIfPresent(threadName, forKey: .threadName)
            }
        }
    }

    enum CodingKeys: String, CodingKey {
        case id
        case sessionID = "session_id"
        case origin
        case buffer
        case scope
        case displayName = "display_name"
        case startedAt = "started_at"
        case stoppedAt = "stopped_at"
        case failureReason = "failure_reason"
        case metadataJSON = "metadata_json"
        case dataSize = "data_size"
        case lost
        case skipped
    }

    public init(
        id: UUID = UUID(),
        sessionID: UUID,
        origin: Origin,
        buffer: TraceBuffer,
        scope: TraceScope,
        displayName: String,
        startedAt: Date = Date(),
        stoppedAt: Date? = nil,
        failureReason: String? = nil,
        metadataJSON: Data = Data(),
        dataSize: Int = 0,
        lost: Int = 0,
        skipped: Int = 0
    ) {
        self.id = id
        self.sessionID = sessionID
        self.origin = origin
        self.buffer = buffer
        self.scope = scope
        self.displayName = displayName
        self.startedAt = startedAt
        self.stoppedAt = stoppedAt
        self.failureReason = failureReason
        self.metadataJSON = metadataJSON
        self.dataSize = dataSize
        self.lost = lost
        self.skipped = skipped
    }

    public var isRunning: Bool { stoppedAt == nil }

    public var status: Status {
        if let failureReason {
            return .failed(reason: failureReason)
        }
        return isRunning ? .recording : .stopped
    }

    public enum Status: Equatable, Sendable {
        case recording
        case stopped
        case failed(reason: String)
    }

    public var failureSummary: String? {
        failureReason.map { "Unable to start trace: \($0)" }
    }

    public func recordingSummary(at now: Date) -> String {
        let size = ByteCountFormatter.string(fromByteCount: Int64(dataSize), countStyle: .file)
        return "\(Self.formatElapsed(duration(at: now))) \u{00B7} \(size)"
    }

    public var hasLosses: Bool { lost > 0 || skipped > 0 }

    public var lostSummary: String {
        var parts: [String] = []
        if lost > 0 {
            parts.append(lostRecordsSummary)
        }
        if skipped > 0 {
            parts.append("\(ByteCountFormatter.string(fromByteCount: Int64(skipped), countStyle: .file)) skipped to catch up")
        }
        return parts.joined(separator: ", ")
    }

    private var lostRecordsSummary: String {
        let count = lost.formatted(.number.notation(.compactName))
        switch buffer.overrun {
        case .dropNewest:
            return lost == 1 ? "1 record lost" : "\(count) records lost"
        case .keepNewest:
            return lost == 1 ? "1 older record discarded" : "\(count) older records discarded"
        case .keepEverything:
            return lost == 1 ? "1 record lost after the wait ran out" : "\(count) records lost after the wait ran out"
        }
    }

    public func duration(at now: Date) -> TimeInterval {
        (stoppedAt ?? now).timeIntervalSince(startedAt)
    }

    private static func formatElapsed(_ interval: TimeInterval) -> String {
        let total = Int(interval)
        let (hours, minutes, seconds) = (total / 3600, total / 60 % 60, total % 60)
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, seconds) : String(format: "%d:%02d", minutes, seconds)
    }

    public var revision: Revision { Revision(dataSize: dataSize, isRunning: isRunning) }

    public struct Revision: Equatable, Sendable {
        public let dataSize: Int
        public let isRunning: Bool

        public init(dataSize: Int, isRunning: Bool) {
            self.dataSize = dataSize
            self.isRunning = isRunning
        }
    }

    private static let wireEncoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.dataEncodingStrategy = .base64
        return e
    }()

    private static let wireDecoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        d.dataDecodingStrategy = .base64
        return d
    }()

    public func toWireJSON() -> [String: Any]? {
        guard let data = try? Self.wireEncoder.encode(self),
            let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        return obj
    }

    public static func fromWireJSON(_ obj: [String: Any]) -> ITrace? {
        guard let data = try? JSONSerialization.data(withJSONObject: obj),
            let trace = try? wireDecoder.decode(ITrace.self, from: data)
        else { return nil }
        return trace
    }
}

public enum TraceUpdate: Sendable {
    case changed(ITrace)
    case abandoned(UUID)
}
