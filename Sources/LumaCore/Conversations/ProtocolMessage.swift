import Foundation

public struct ProtocolMessage: Identifiable, Sendable {
    public typealias ID = Int

    public let id: ID
    public let streamID: UUID
    public let direction: StreamDirection
    public let channel: Int?
    public let streamProtocol: StreamProtocol?
    public let kind: Kind
    public let start: Date
    public internal(set) var headline: String
    public internal(set) var fields: [HeaderField] = []
    public internal(set) var body = Body()
    public internal(set) var decodedBody: [String] = []
    public internal(set) var sources: [Source] = []
    public internal(set) var partner: ID?
    public internal(set) var status = Status.arriving
    public internal(set) var missingBytes = 0
    private var integrity = Integrity.intact

    init(
        id: ID, streamID: UUID, direction: StreamDirection, channel: Int?, streamProtocol: StreamProtocol?, kind: Kind, start: Date,
        headline: String
    ) {
        self.id = id
        self.streamID = streamID
        self.direction = direction
        self.channel = channel
        self.streamProtocol = streamProtocol
        self.kind = kind
        self.start = start
        self.headline = headline
    }

    public enum Kind: String, Sendable {
        case request
        case response
        case notification
    }

    public enum Status: Sendable {
        case arriving
        case complete
        case truncated
        case incomplete
    }

    public struct Body: Sendable {
        public internal(set) var bytes: [UInt8] = []
        public internal(set) var length = 0
        public internal(set) var encoding = BodyEncoding.binary
        public internal(set) var contentType: String?

        public var isCut: Bool {
            bytes.count < length
        }

        static let keptBytes = 1 << 20
    }

    private enum Integrity: Sendable {
        case intact
        case damaged
    }

    public enum BodyEncoding: Sendable {
        case text
        case binary
        case value
    }

    public struct Source: Hashable, Sendable {
        public let eventID: RuntimeEvent.ID
        public let eventIndex: Int
        public internal(set) var bytes: Range<Int>
    }

    var firstEventIndex: Int {
        sources.first?.eventIndex ?? 0
    }

    var lastEventIndex: Int {
        sources.last?.eventIndex ?? 0
    }

    mutating func finish() {
        guard status == .arriving else { return }
        status = missingBytes > 0 || integrity == .damaged ? .truncated : .complete
    }

    mutating func cut() {
        integrity = .damaged
        if status == .complete {
            status = .truncated
        }
    }

    mutating func abandon() {
        guard status == .arriving else { return }
        status = integrity == .damaged ? .truncated : .incomplete
    }

    mutating func appendBody(_ bytes: ArraySlice<UInt8>) {
        body.length += bytes.count
        let room = Body.keptBytes - body.bytes.count
        body.bytes += bytes.prefix(room)
    }

    mutating func carryBody(_ carried: RuntimeEvent.Traffic.Message.Body, bytes: [UInt8]) {
        switch carried {
        case .empty:
            break
        case .bytes:
            appendBody(bytes[...])
            settleBodyEncoding()
        case .value(.string(let text)):
            appendBody(Array(text.utf8)[...])
            settleBodyEncoding()
        case .value(let value):
            appendBody(Array(value.prettyDescription().utf8)[...])
            body.encoding = .value
        }
    }

    mutating func loseBody(_ count: Int) {
        body.length += count
        missingBytes += count
        cut()
    }

    mutating func describeBody(contentType: String?, contentEncoding: String?) {
        body.contentType = contentType
        body.encoding = Self.encoding(contentType: contentType, contentEncoding: contentEncoding)
    }

    mutating func settleBodyEncoding() {
        guard body.contentType == nil else { return }
        body.encoding = printableText(Data(body.bytes.prefix(512))) != nil ? .text : .binary
    }

    private static func encoding(contentType: String?, contentEncoding: String?) -> BodyEncoding {
        if let contentEncoding, contentEncoding.lowercased() != "identity" {
            return .binary
        }
        guard let contentType else { return .binary }
        let essence = contentType.split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces).lowercased() } ?? ""
        if essence.hasPrefix("text/") || essence.hasSuffix("+json") || essence.hasSuffix("+xml") || textualTypes.contains(essence) {
            return .text
        }
        return .binary
    }

    private static let textualTypes: Set<String> = [
        "application/json", "application/xml", "application/javascript", "application/x-www-form-urlencoded",
        "application/graphql", "application/x-ndjson", "application/ld+json",
    ]
}

public enum StreamDirection: String, Sendable {
    case sent
    case received

    var opposite: StreamDirection {
        switch self {
        case .sent: return .received
        case .received: return .sent
        }
    }
}

extension Array where Element == HeaderField {
    func value(of name: String) -> String? {
        first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value
    }
}
