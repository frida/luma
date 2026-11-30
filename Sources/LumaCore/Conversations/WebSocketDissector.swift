import Foundation

@MainActor
final class WebSocketDissector: ProtocolDissector {
    private var readers: [StreamDirection: Reader] = [.sent: Reader(), .received: Reader()]

    private struct Reader {
        var phase = Phase.header
        var header: [UInt8] = []
        var frame = FrameHeader()
        var payloadSeen = 0
        var control: [UInt8] = []
        var provenance = Provenance()
        var message: ProtocolMessage.ID?
        var masking: Masking?
        var pings: [(payload: [UInt8], id: ProtocolMessage.ID)] = []
        var close: ProtocolMessage.ID?
        var outOfSync: ProtocolMessage.ID?
    }

    private enum Phase {
        case header
        case payload
        case lost
    }

    private enum Masking {
        case masked
        case unmasked
    }

    private struct FrameHeader {
        var isFinal = false
        var isCompressed = false
        var opcode: UInt8 = 0
        var masking = Masking.unmasked
        var key: [UInt8] = []
        var length = 0
        var size = 0

        init() {}

        init(_ header: [UInt8]) {
            isFinal = header[0] & 0x80 != 0
            isCompressed = header[0] & 0x40 != 0
            opcode = header[0] & 0x0f
            masking = header[1] & 0x80 != 0 ? .masked : .unmasked
            size = Self.size(of: header[...])
            let lengthEnd = size - (masking == .masked ? 4 : 0)
            switch header[1] & 0x7f {
            case 126:
                length = header[2..<4].reduce(0) { $0 << 8 | Int($1) }
            case 127:
                length = header[2..<10].reduce(0) { $0 << 8 | Int($1) }
            case let short:
                length = Int(short)
            }
            key = masking == .masked ? Array(header[lengthEnd..<size]) : []
        }

        static func size(of header: some Collection<UInt8>) -> Int {
            let second = header[header.index(after: header.startIndex)]
            let mask = second & 0x80 != 0 ? 4 : 0
            switch second & 0x7f {
            case 126: return 4 + mask
            case 127: return 10 + mask
            default: return 2 + mask
            }
        }
    }

    private enum Opcode: UInt8 {
        case continuation = 0x0
        case text = 0x1
        case binary = 0x2
        case close = 0x8
        case ping = 0x9
        case pong = 0xa

        var isControl: Bool {
            rawValue & 0x8 != 0
        }
    }

    func take(_ bytes: ArraySlice<UInt8>, at position: Int, in lane: LaneKey, log: ConversationLog) -> Handoff? {
        var reader = readers[lane.direction]!
        defer { readers[lane.direction] = reader }
        var cursor = bytes.startIndex
        while cursor < bytes.endIndex {
            switch reader.phase {
            case .header:
                let wanted = (reader.header.count < 2 ? 2 : FrameHeader.size(of: reader.header)) - reader.header.count
                let piece = bytes[cursor..<min(cursor + wanted, bytes.endIndex)]
                reader.header += piece
                reader.provenance.add(piece.indices, of: log)
                cursor = piece.endIndex
                if reader.header.count >= 2, reader.header.count == FrameHeader.size(of: reader.header) {
                    beginFrame(&reader, in: lane, log: log)
                }
            case .payload:
                let piece = bytes[cursor..<min(cursor + reader.frame.length - reader.payloadSeen, bytes.endIndex)]
                cursor = piece.endIndex
                takePayload(piece, into: &reader, in: lane, log: log)
            case .lost:
                if cursor == 0, resynchronizes(bytes, masking: reader.masking) {
                    if let id = reader.outOfSync {
                        log.revise(id) { $0.finish() }
                    }
                    reader.outOfSync = nil
                    reader.phase = .header
                    continue
                }
                log.takeOutOfSync(bytes[cursor...], into: &reader.outOfSync, in: lane, protocol: .webSocket)
                cursor = bytes.endIndex
            }
        }
        return nil
    }

    func lose(_ count: Int, in lane: LaneKey, log: ConversationLog) {
        var reader = readers[lane.direction]!
        defer { readers[lane.direction] = reader }
        switch reader.phase {
        case .payload:
            let remaining = reader.frame.length - reader.payloadSeen
            let lost = min(count, remaining)
            if Opcode(rawValue: reader.frame.opcode)?.isControl == true {
                reader.control += repeatElement(0, count: lost)
            } else if let id = reader.message {
                log.revise(id) { $0.loseBody(lost) }
            }
            reader.payloadSeen += lost
            if count > remaining {
                loseSync(&reader, log: log)
            } else if reader.payloadSeen == reader.frame.length {
                completeFrame(&reader, in: lane, log: log)
            }
        case .lost:
            if let id = reader.outOfSync {
                log.revise(id) { $0.loseBody(count) }
            }
        case .header:
            loseSync(&reader, log: log)
        }
    }

    func end(_ lane: LaneKey, log: ConversationLog) {
        let reader = readers[lane.direction]!
        for id in [reader.message, reader.outOfSync].compactMap({ $0 }) {
            log.revise(id) { $0.abandon() }
        }
        readers[lane.direction] = Reader()
    }

    private func beginFrame(_ reader: inout Reader, in lane: LaneKey, log: ConversationLog) {
        reader.frame = FrameHeader(reader.header)
        reader.header = []
        reader.payloadSeen = 0
        reader.control = []
        reader.masking = reader.frame.masking
        reader.phase = .payload
        switch Opcode(rawValue: reader.frame.opcode) {
        case .text, .binary:
            if let id = reader.message {
                log.revise(id) { $0.cut() }
            }
            let isText = reader.frame.opcode == Opcode.text.rawValue
            let id = log.beginMessage(
                .notification, headline: isText ? "Text message" : "Binary message", in: lane, protocol: .webSocket,
                provenance: reader.provenance)
            let isCompressed = reader.frame.isCompressed
            log.revise(id) {
                $0.body.encoding = isText && !isCompressed ? .text : .binary
                if isCompressed {
                    $0.fields = [HeaderField(name: "Compressed", value: "permessage-deflate")]
                }
            }
            reader.message = id
            reader.provenance = Provenance()
        case .continuation:
            if let id = reader.message {
                log.revise(id, adding: reader.provenance)
                reader.provenance = Provenance()
            } else {
                reader.message = log.beginMessage(
                    .notification, headline: "Continued message", in: lane, protocol: .webSocket, provenance: reader.provenance)
                log.revise(reader.message!) { $0.cut() }
                reader.provenance = Provenance()
            }
        case .close, .ping, .pong:
            break
        case nil:
            loseSync(&reader, log: log)
            return
        }
        if reader.frame.length == 0 {
            completeFrame(&reader, in: lane, log: log)
        }
    }

    private func takePayload(_ piece: ArraySlice<UInt8>, into reader: inout Reader, in lane: LaneKey, log: ConversationLog) {
        let unmasked = unmask(piece, from: reader.payloadSeen, with: reader.frame)
        if Opcode(rawValue: reader.frame.opcode)!.isControl {
            reader.control += unmasked
            reader.provenance.add(piece.indices, of: log)
        } else {
            log.revise(reader.message!, covering: piece.indices) { $0.appendBody(unmasked[...]) }
        }
        reader.payloadSeen += piece.count
        if reader.payloadSeen == reader.frame.length {
            completeFrame(&reader, in: lane, log: log)
        }
    }

    private func completeFrame(_ reader: inout Reader, in lane: LaneKey, log: ConversationLog) {
        let frame = reader.frame
        reader.phase = .header
        switch Opcode(rawValue: frame.opcode)! {
        case .text, .binary, .continuation:
            guard frame.isFinal, let id = reader.message else { return }
            log.revise(id) { $0.finish() }
            reader.message = nil
        case .ping:
            let id = addControlCard("Ping", fields: [], into: &reader, in: lane, log: log)
            reader.pings.append((reader.control, id))
        case .pong:
            let id = addControlCard("Pong", fields: [], into: &reader, in: lane, log: log)
            var opposite = readers[lane.direction.opposite]!
            if let index = opposite.pings.firstIndex(where: { $0.payload == reader.control }) {
                log.pair(opposite.pings.remove(at: index).id, with: id)
                readers[lane.direction.opposite] = opposite
            }
        case .close:
            let payload = reader.control
            var fields: [HeaderField] = []
            if payload.count >= 2 {
                let code = Int(payload[0]) << 8 | Int(payload[1])
                fields.append(HeaderField(name: "Code", value: closeCodeNames[code].map { "\(code) (\($0))" } ?? "\(code)"))
                fields.append(HeaderField(name: "Reason", value: String(decoding: payload.dropFirst(2), as: UTF8.self)))
            }
            reader.control = []
            let id = addControlCard("Close", fields: fields, into: &reader, in: lane, log: log)
            if let answered = readers[lane.direction.opposite]!.close {
                log.pair(answered, with: id)
            } else {
                reader.close = id
            }
        }
    }

    private func addControlCard(
        _ headline: String, fields: [HeaderField], into reader: inout Reader, in lane: LaneKey, log: ConversationLog
    ) -> ProtocolMessage.ID {
        let id = log.beginMessage(.notification, headline: headline, in: lane, protocol: .webSocket, provenance: reader.provenance)
        let payload = reader.control
        log.revise(id) {
            $0.fields = fields
            $0.appendBody(payload[...])
            $0.settleBodyEncoding()
            $0.finish()
        }
        reader.provenance = Provenance()
        return id
    }

    private func loseSync(_ reader: inout Reader, log: ConversationLog) {
        if let id = reader.message {
            log.revise(id) { $0.cut() }
        }
        reader.phase = .lost
        reader.header = []
        reader.provenance = Provenance()
    }

    private func resynchronizes(_ bytes: ArraySlice<UInt8>, masking: Masking?) -> Bool {
        guard let first = plausibleFrame(in: bytes, at: bytes.startIndex, masking: masking) else { return false }
        let next = bytes.startIndex + first.size + first.length
        if next >= bytes.endIndex {
            return next == bytes.endIndex || Opcode(rawValue: first.opcode)?.isControl == false
        }
        return plausibleFrame(in: bytes, at: next, masking: masking) != nil
    }

    private func plausibleFrame(in bytes: ArraySlice<UInt8>, at offset: Int, masking: Masking?) -> FrameHeader? {
        guard bytes.endIndex - offset >= 2 else { return nil }
        let size = FrameHeader.size(of: bytes[offset..<offset + 2])
        guard bytes.endIndex - offset >= size, bytes[offset] & 0x30 == 0 else { return nil }
        let frame = FrameHeader(Array(bytes[offset..<offset + size]))
        guard let opcode = Opcode(rawValue: frame.opcode), opcode != .continuation, masking.map({ $0 == frame.masking }) ?? true,
            !opcode.isControl || (frame.isFinal && frame.length <= 125)
        else { return nil }
        return frame
    }

    private func unmask(_ piece: ArraySlice<UInt8>, from offset: Int, with frame: FrameHeader) -> [UInt8] {
        guard frame.masking == .masked else { return Array(piece) }
        var unmasked = Array(piece)
        for i in unmasked.indices {
            unmasked[i] ^= frame.key[(offset + i) & 3]
        }
        return unmasked
    }

    private let closeCodeNames = [
        1000: "Normal Closure", 1001: "Going Away", 1002: "Protocol Error", 1003: "Unsupported Data", 1005: "No Status Received",
        1006: "Abnormal Closure", 1007: "Invalid Payload Data", 1008: "Policy Violation", 1009: "Message Too Big",
        1010: "Mandatory Extension", 1011: "Internal Error", 1012: "Service Restart", 1013: "Try Again Later", 1014: "Bad Gateway",
        1015: "TLS Handshake",
    ]
}
