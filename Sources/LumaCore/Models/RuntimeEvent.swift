import Foundation

public struct RuntimeEvent: Identifiable, Sendable {
    public let id: UUID
    public let timestamp: Date
    public var sessionID: UUID?
    public let source: Source
    public let payload: Payload
    public let data: [UInt8]?
    public internal(set) var traffic: Traffic?
    public internal(set) var index = 0
    public var placements: [PatternPlacement] = []
    public internal(set) var revision = 0

    public enum Source: Sendable {
        case processOutput(fd: Int)
        case script
        case console
        case repl
        case instrument(id: UUID, name: String, displayName: String)
        case spawnGating(deviceID: String, deviceName: String, identifier: String?, pid: UInt, outcome: SpawnGatingOutcome)
        case engine(subsystem: String)
    }

    public enum SpawnGatingOutcome: String, Sendable {
        case captured
        case released
    }

    public struct Traffic: Hashable, Sendable {
        public let streamID: UUID
        public let label: String
        public let kind: Kind
        public let position: Int
        public let length: Int
        public let channel: Int?
        public let framing: Framing?
        public let streamProtocol: StreamProtocol?
        public let start: LaneStart?
        public let local: StreamEndpoint?
        public let remote: StreamEndpoint?
        public internal(set) var continuation: Continuation?

        public enum Kind: String, Sendable {
            case opened
            case sent
            case received
            case closed

            public var marker: String {
                switch self {
                case .opened: return "++"
                case .sent: return ">>"
                case .received: return "<<"
                case .closed: return "--"
                }
            }
        }

        public enum Framing: Hashable, Sendable {
            case frames(PatternPlacement)
            case ended

            init?(json: Any?) {
                if json is NSNull {
                    self = .ended
                } else if let placement = (json as? [String: Any]).flatMap(PatternPlacement.init(streamJSON:)) {
                    self = .frames(placement)
                } else {
                    return nil
                }
            }

            var json: Any {
                switch self {
                case .frames(let placement):
                    return placement.streamJSON
                case .ended:
                    return NSNull()
                }
            }
        }

        public enum LaneStart: String, Sendable {
            case missed
        }

        public struct Continuation: Hashable, Sendable {
            public let frameStart: Int
            public let length: Int
        }

        struct Direction: Hashable {
            let streamID: UUID
            let kind: Kind
            let channel: Int?
        }

        var direction: Direction {
            Direction(streamID: streamID, kind: kind, channel: channel)
        }

        public init(
            streamID: UUID, label: String, kind: Kind, position: Int = 0, length: Int = 0, channel: Int? = nil,
            framing: Framing? = nil, streamProtocol: StreamProtocol? = nil, start: LaneStart? = nil, local: StreamEndpoint? = nil,
            remote: StreamEndpoint? = nil, continuation: Continuation? = nil
        ) {
            self.streamID = streamID
            self.label = label
            self.kind = kind
            self.position = position
            self.length = length
            self.channel = channel
            self.framing = framing
            self.streamProtocol = streamProtocol
            self.start = start
            self.local = local
            self.remote = remote
            self.continuation = continuation
        }
    }

    public enum Payload: @unchecked Sendable {
        case consoleMessage(ConsoleMessage)
        case jsError(JSError)
        case jsValue(JSInspectValue)
        case raw(message: Any, data: [UInt8]?)
    }

    public init(
        id: UUID = UUID(),
        timestamp: Date = .now,
        sessionID: UUID? = nil,
        source: Source,
        payload: Payload,
        data: [UInt8]? = nil,
        traffic: Traffic? = nil,
        placements: [PatternPlacement] = []
    ) {
        self.id = id
        self.timestamp = timestamp
        self.sessionID = sessionID
        self.source = source
        self.payload = payload
        self.data = data
        self.traffic = traffic
        self.placements = placements
    }

    public func recordingMemory(_ written: [UInt8], at address: UInt64) -> RuntimeEvent {
        let updated: Payload
        switch payload {
        case .jsValue(let value):
            updated = .jsValue(value.recordingMemory(written, at: address))
        case .consoleMessage(let message):
            updated = .consoleMessage(
                ConsoleMessage(level: message.level, values: message.values.map { $0.recordingMemory(written, at: address) }))
        case .jsError, .raw:
            return self
        }
        var recorded = RuntimeEvent(
            id: id, timestamp: timestamp, sessionID: sessionID, source: source, payload: updated, data: data, traffic: traffic,
            placements: placements)
        recorded.index = index
        return recorded
    }

    nonisolated(unsafe) private static let wireFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    public func toWireJSON() -> [String: Any]? {
        guard let sourceObj = Self.encodeSource(source),
            let payloadObj = Self.encodePayload(payload)
        else { return nil }
        var obj: [String: Any] = [
            "id": id.uuidString,
            "timestamp": Self.wireFormatter.string(from: timestamp),
            "source": sourceObj,
            "payload": payloadObj,
        ]
        if let data {
            obj["data"] = Data(data).base64EncodedString()
        }
        if let traffic {
            obj["traffic"] = Self.encodeTraffic(traffic)
        }
        if !placements.isEmpty {
            obj["placements"] = placements.wireJSON
        }
        return obj
    }

    public static func fromWireJSON(_ obj: [String: Any]) -> RuntimeEvent? {
        guard let idStr = obj["id"] as? String, let id = UUID(uuidString: idStr),
            let timestampStr = obj["timestamp"] as? String,
            let timestamp = wireFormatter.date(from: timestampStr),
            let sourceObj = obj["source"] as? [String: Any],
            let source = decodeSource(sourceObj, absentDisplayName: "Instrument"),
            let payloadObj = obj["payload"] as? [String: Any],
            let payload = decodePayload(payloadObj)
        else { return nil }
        let data: [UInt8]?
        if let dataStr = obj["data"] as? String,
            let bytes = Data(base64Encoded: dataStr) {
            data = Array(bytes)
        } else {
            data = nil
        }
        return RuntimeEvent(
            id: id, timestamp: timestamp, source: source,
            payload: payload, data: data, traffic: decodeTraffic(obj["traffic"]),
            placements: [PatternPlacement](wireJSON: obj["placements"] as? [[String: Any]] ?? [])
        )
    }

    public var logPayload: [String: Any] {
        Self.encodePayloadForLog(payload)
    }

    public func toLogJSON() -> [String: Any]? {
        guard let sourceObj = Self.encodeSource(source) else { return nil }
        var obj: [String: Any] = [
            "id": id.uuidString,
            "timestamp": Self.wireFormatter.string(from: timestamp),
            "source": sourceObj,
            "payload": logPayload,
            "index": index,
        ]
        if let sessionID {
            obj["session_id"] = sessionID.uuidString
        }
        if let data {
            obj["data"] = Data(data).base64EncodedString()
        }
        if let traffic {
            obj["traffic"] = Self.encodeTraffic(traffic)
        }
        if !placements.isEmpty {
            obj["placements"] = placements.wireJSON
        }
        return obj
    }

    public static func fromLogJSON(_ obj: [String: Any]) -> RuntimeEvent? {
        guard let idStr = obj["id"] as? String, let id = UUID(uuidString: idStr),
            let timestampStr = obj["timestamp"] as? String,
            let timestamp = wireFormatter.date(from: timestampStr),
            let sourceObj = obj["source"] as? [String: Any],
            let source = decodeSource(sourceObj, absentDisplayName: nil),
            let payloadObj = obj["payload"] as? [String: Any],
            let payload = decodePayloadForLog(payloadObj)
        else { return nil }
        let sessionID: UUID? = (obj["session_id"] as? String).flatMap(UUID.init)
        let data: [UInt8]?
        if let dataStr = obj["data"] as? String,
            let bytes = Data(base64Encoded: dataStr) {
            data = Array(bytes)
        } else {
            data = nil
        }
        var event = RuntimeEvent(
            id: id, timestamp: timestamp, sessionID: sessionID,
            source: source, payload: payload, data: data, traffic: decodeTraffic(obj["traffic"]),
            placements: [PatternPlacement](wireJSON: obj["placements"] as? [[String: Any]] ?? [])
        )
        event.index = obj["index"] as? Int ?? 0
        return event
    }

    private static func encodeSource(_ source: Source) -> [String: Any]? {
        switch source {
        case .processOutput(let fd):
            return ["kind": "process-output", "fd": fd]
        case .script:
            return ["kind": "script"]
        case .console:
            return ["kind": "console"]
        case .repl:
            return ["kind": "repl"]
        case .instrument(let id, let name, let displayName):
            return ["kind": "instrument", "id": id.uuidString, "name": name, "display_name": displayName]
        case .spawnGating(let deviceID, let deviceName, let identifier, let pid, let outcome):
            var dict: [String: Any] = [
                "kind": "spawn-gating",
                "device_id": deviceID,
                "device_name": deviceName,
                "pid": pid,
                "outcome": outcome.rawValue,
            ]
            if let identifier { dict["identifier"] = identifier }
            return dict
        case .engine(let subsystem):
            return ["kind": "engine", "subsystem": subsystem]
        }
    }

    private static func decodeSource(_ obj: [String: Any], absentDisplayName: String?) -> Source? {
        guard let kind = obj["kind"] as? String else { return nil }
        switch kind {
        case "process-output":
            guard let fd = obj["fd"] as? Int else { return nil }
            return .processOutput(fd: fd)
        case "script":
            return .script
        case "console":
            return .console
        case "repl":
            return .repl
        case "instrument":
            guard let idStr = obj["id"] as? String,
                let id = UUID(uuidString: idStr),
                let name = obj["name"] as? String,
                let displayName = obj["display_name"] as? String ?? absentDisplayName
            else { return nil }
            return .instrument(id: id, name: name, displayName: displayName)
        case "spawn-gating":
            guard let deviceID = obj["device_id"] as? String,
                let deviceName = obj["device_name"] as? String,
                let pid = obj["pid"] as? UInt,
                let outcomeRaw = obj["outcome"] as? String,
                let outcome = SpawnGatingOutcome(rawValue: outcomeRaw)
            else { return nil }
            let identifier = obj["identifier"] as? String
            return .spawnGating(
                deviceID: deviceID,
                deviceName: deviceName,
                identifier: identifier,
                pid: pid,
                outcome: outcome
            )
        case "engine":
            guard let subsystem = obj["subsystem"] as? String else { return nil }
            return .engine(subsystem: subsystem)
        default:
            return nil
        }
    }

    private static let payloadEncoder = JSONEncoder()
    private static let payloadDecoder = JSONDecoder()

    private static func encodePayload(_ payload: Payload) -> [String: Any]? {
        switch payload {
        case .consoleMessage(let msg):
            guard let data = try? payloadEncoder.encode(msg),
                let body = try? JSONSerialization.jsonObject(with: data)
            else { return nil }
            return ["kind": "console-message", "value": body]
        case .jsError(let err):
            guard let data = try? payloadEncoder.encode(err),
                let body = try? JSONSerialization.jsonObject(with: data)
            else { return nil }
            return ["kind": "js-error", "value": body]
        case .jsValue(let value):
            guard let data = try? payloadEncoder.encode(value),
                let body = try? JSONSerialization.jsonObject(with: data)
            else { return nil }
            return ["kind": "js-value", "value": body]
        case .raw:
            return nil
        }
    }

    private static func decodePayload(_ obj: [String: Any]) -> Payload? {
        guard let kind = obj["kind"] as? String, let value = obj["value"] else { return nil }
        switch kind {
        case "console-message":
            guard let data = try? JSONSerialization.data(withJSONObject: value),
                let msg = try? payloadDecoder.decode(ConsoleMessage.self, from: data)
            else { return nil }
            return .consoleMessage(msg)
        case "js-error":
            guard let data = try? JSONSerialization.data(withJSONObject: value),
                let err = try? payloadDecoder.decode(JSError.self, from: data)
            else { return nil }
            return .jsError(err)
        case "js-value":
            guard let data = try? JSONSerialization.data(withJSONObject: value),
                let v = try? payloadDecoder.decode(JSInspectValue.self, from: data)
            else { return nil }
            return .jsValue(v)
        default:
            return nil
        }
    }

    private static func encodePayloadForLog(_ payload: Payload) -> [String: Any] {
        if let wire = encodePayload(payload) { return wire }
        guard case .raw(let message, let data) = payload else { return ["kind": "raw", "value": ""] }
        return ["kind": "raw", "value": serializableMessage(message), "has_inline_data": data != nil]
    }

    private static func decodePayloadForLog(_ obj: [String: Any]) -> Payload? {
        if let wire = decodePayload(obj) { return wire }
        guard let kind = obj["kind"] as? String, kind == "raw" else { return nil }
        let message = obj["value"] ?? ""
        return .raw(message: message, data: nil)
    }

    private static func encodeTraffic(_ traffic: Traffic) -> [String: Any] {
        var obj: [String: Any] = [
            "stream_id": traffic.streamID.uuidString, "label": traffic.label, "kind": traffic.kind.rawValue,
            "position": traffic.position, "length": traffic.length,
        ]
        if let channel = traffic.channel {
            obj["channel"] = channel
        }
        if let framing = traffic.framing {
            obj["framing"] = framing.json
        }
        if let streamProtocol = traffic.streamProtocol {
            obj["protocol"] = streamProtocol.rawValue
        }
        if let start = traffic.start {
            obj["start"] = start.rawValue
        }
        if let local = traffic.local {
            obj["local"] = local.json
        }
        if let remote = traffic.remote {
            obj["remote"] = remote.json
        }
        if let continuation = traffic.continuation {
            obj["continuation"] = ["frame_start": continuation.frameStart, "length": continuation.length]
        }
        return obj
    }

    private static func decodeTraffic(_ raw: Any?) -> Traffic? {
        guard let obj = raw as? [String: Any],
            let streamID = (obj["stream_id"] as? String).flatMap(UUID.init(uuidString:)),
            let label = obj["label"] as? String,
            let kind = (obj["kind"] as? String).flatMap(Traffic.Kind.init(rawValue:)),
            let position = obj["position"] as? Int,
            let length = obj["length"] as? Int
        else { return nil }
        return Traffic(
            streamID: streamID, label: label, kind: kind, position: position, length: length, channel: obj["channel"] as? Int,
            framing: Traffic.Framing(json: obj["framing"]), streamProtocol: (obj["protocol"] as? String).flatMap(StreamProtocol.init),
            start: (obj["start"] as? String).flatMap(Traffic.LaneStart.init), local: StreamEndpoint(json: obj["local"]),
            remote: StreamEndpoint(json: obj["remote"]), continuation: decodeContinuation(obj["continuation"]))
    }

    private static func decodeContinuation(_ raw: Any?) -> Traffic.Continuation? {
        guard let obj = raw as? [String: Any], let frameStart = obj["frame_start"] as? Int, let length = obj["length"] as? Int
        else { return nil }
        return Traffic.Continuation(frameStart: frameStart, length: length)
    }

    public static func text(ofRawMessage message: Any) -> String {
        let envelope = message as? [String: Any]
        let sent = envelope?["type"] as? String == "send" ? envelope?["payload"] ?? message : message
        if let text = sent as? String {
            return text
        }
        guard JSONSerialization.isValidJSONObject(sent),
            let json = try? JSONSerialization.data(withJSONObject: sent, options: [.sortedKeys, .withoutEscapingSlashes])
        else {
            return String(describing: sent)
        }
        return String(decoding: json, as: UTF8.self)
    }

    private static func serializableMessage(_ message: Any) -> Any {
        if let s = message as? String { return s }
        if let n = message as? NSNumber { return n }
        if JSONSerialization.isValidJSONObject(message) { return message }
        if let dict = message as? [String: Any], JSONSerialization.isValidJSONObject(dict) { return dict }
        if let arr = message as? [Any], JSONSerialization.isValidJSONObject(arr) { return arr }
        return String(describing: message)
    }
}

public enum StreamProtocol: String, CaseIterable, Sendable {
    case http1 = "http/1.1"
    case http2 = "h2"
    case http3 = "h3"
    case webSocket = "websocket"

    public var displayName: String {
        switch self {
        case .http1: return "HTTP/1.1"
        case .http2: return "HTTP/2"
        case .http3: return "HTTP/3"
        case .webSocket: return "WebSocket"
        }
    }
}

public enum StreamEndpoint: Hashable, Sendable, CustomStringConvertible {
    case ip(String, port: Int)
    case unix(path: String)

    public init?(json: Any?) {
        guard let obj = json as? [String: Any] else { return nil }
        if let ip = obj["ip"] as? String, let port = obj["port"] as? Int {
            self = .ip(ip, port: port)
        } else if let path = obj["path"] as? String {
            self = .unix(path: path)
        } else {
            return nil
        }
    }

    public var description: String {
        switch self {
        case .ip(let address, let port):
            return address.contains(":") ? "[\(address)]:\(port)" : "\(address):\(port)"
        case .unix(let path):
            return path
        }
    }

    var json: [String: Any] {
        switch self {
        case .ip(let address, let port):
            return ["ip": address, "port": port]
        case .unix(let path):
            return ["path": path]
        }
    }
}
