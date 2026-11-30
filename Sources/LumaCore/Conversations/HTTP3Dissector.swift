import Foundation

@MainActor
final class HTTP3Dissector: ProtocolDissector {
    private var channels: [LaneKey: Channel] = [:]
    private var decoders: [StreamDirection: Decoder] = [.sent: Decoder(), .received: Decoder()]
    private var deferredData: [Int: [(direction: StreamDirection, bytes: [UInt8], provenance: Provenance)]] = [:]
    private var exchanges = HTTPExchanges(streamProtocol: .http3)

    private struct Channel {
        var role: Role
        var phase: Phase
        var varint: [UInt8] = []
        var frameType = 0
        var frameLength = 0
        var payload: [UInt8] = []
        var payloadSeen = 0
        var provenance = Provenance()
        var dataMessage: ProtocolMessage.ID?
        var outOfSync: ProtocolMessage.ID?
    }

    private enum Role {
        case request
        case control
        case push(exchange: Int)
        case encoder
        case decoder
        case ignored
    }

    private enum Phase {
        case streamType
        case pushID
        case frameType
        case frameLength
        case payload
        case instructions
        case lost
    }

    private struct Decoder {
        var qpack = QPACKDecoder()
        var instructions: [UInt8] = []
        var state = QPACKState.intact
        var blocked: [Section] = []
        var encoderStream = EncoderStream.unseen
    }

    private enum EncoderStream {
        case unseen
        case followed
        case missed
    }

    private enum QPACKState {
        case intact
        case desynchronized
    }

    private struct Section {
        let exchange: Int
        let lane: LaneKey
        let bytes: [UInt8]
        let provenance: Provenance
        let promised: Int?
    }

    private enum FrameType: Int {
        case data = 0x0
        case headers = 0x1
        case cancelPush = 0x3
        case settings = 0x4
        case pushPromise = 0x5
        case goAway = 0x7
        case maxPushID = 0xd
    }

    func take(_ bytes: ArraySlice<UInt8>, in lane: LaneKey, log: ConversationLog) -> Handoff? {
        if channels[lane] == nil, let id = lane.channel, id & 0x2 != 0 {
            exchanges.clientDirection = id & 0x1 == 0 ? lane.direction : lane.direction.opposite
        }
        var channel = channels[lane] ?? openChannel(lane, beginningWith: bytes, log: log)
        var cursor = bytes.startIndex
        while cursor < bytes.endIndex {
            switch channel.phase {
            case .streamType, .pushID, .frameType, .frameLength:
                let wanted = (channel.varint.isEmpty ? 1 : Self.varintLength(channel.varint[0])) - channel.varint.count
                let piece = bytes[cursor..<min(cursor + wanted, bytes.endIndex)]
                channel.varint += piece
                channel.provenance.add(piece.indices, of: log)
                cursor = piece.endIndex
                if channel.varint.count == Self.varintLength(channel.varint[0]) {
                    let value = Self.varint(channel.varint)
                    channel.varint = []
                    takeVarint(value, into: &channel, in: lane, log: log)
                }
            case .payload:
                let piece = bytes[cursor..<min(cursor + channel.frameLength - channel.payloadSeen, bytes.endIndex)]
                cursor = piece.endIndex
                takePayload(piece, into: &channel, in: lane, log: log)
            case .instructions:
                let piece = bytes[cursor...]
                cursor = bytes.endIndex
                if case .encoder = channel.role {
                    takeEncoderInstructions(piece, from: lane, log: log)
                }
            case .lost:
                log.takeOutOfSync(bytes[cursor...], into: &channel.outOfSync, in: lane, protocol: .http3)
                cursor = bytes.endIndex
            }
        }
        channels[lane] = channel
        return nil
    }

    func lose(_ count: Int, in lane: LaneKey, log: ConversationLog) {
        var channel = channels[lane] ?? openChannel(lane, beginningWith: [], log: log)
        defer { channels[lane] = channel }
        switch channel.phase {
        case .payload:
            let remaining = channel.frameLength - channel.payloadSeen
            let lost = min(count, remaining)
            if let id = channel.dataMessage {
                log.revise(id) { $0.loseBody(lost) }
            } else {
                channel.payload += repeatElement(0, count: lost)
            }
            channel.payloadSeen += lost
            if count > remaining {
                loseSync(&channel, in: lane, log: log)
            } else if channel.payloadSeen == channel.frameLength {
                completeFrame(&channel, in: lane, log: log, isWhole: false)
            }
        case .instructions:
            if case .encoder = channel.role {
                decoders[lane.direction]!.instructions = []
                decoders[lane.direction]!.state = .desynchronized
            }
        case .lost:
            if let id = channel.outOfSync {
                log.revise(id) { $0.loseBody(count) }
            }
        case .streamType, .pushID, .frameType, .frameLength:
            loseSync(&channel, in: lane, log: log)
        }
    }

    func end(_ lane: LaneKey, log: ConversationLog) {
        exchanges.end(lane.direction, as: .finished, log: log)
        if let id = channels[lane]?.outOfSync {
            log.revise(id) { $0.finish() }
        }
        channels[lane] = nil
    }

    private func openChannel(_ lane: LaneKey, beginningWith bytes: ArraySlice<UInt8>, log: ConversationLog) -> Channel {
        let isUnidirectional = (lane.channel ?? 0) & 0x2 != 0
        switch (isUnidirectional, log.current.traffic?.start) {
        case (true, nil):
            return Channel(role: .ignored, phase: .streamType)
        case (true, .missed):
            skipMissedStream(from: lane.direction, log: log)
            return Channel(role: .ignored, phase: .instructions)
        case (false, nil):
            return Channel(role: .request, phase: .frameType)
        case (false, .missed):
            return Channel(role: .request, phase: bytes.first == UInt8(FrameType.headers.rawValue) ? .frameType : .lost)
        }
    }

    private func skipMissedStream(from direction: StreamDirection, log: ConversationLog) {
        guard decoders[direction]!.encoderStream == .unseen else { return }
        decoders[direction]!.encoderStream = .missed
        retryBlocked(in: direction, log: log)
    }

    private func takeVarint(_ value: Int, into channel: inout Channel, in lane: LaneKey, log: ConversationLog) {
        switch channel.phase {
        case .streamType:
            channel.provenance = Provenance()
            switch value {
            case 0x0:
                channel.role = .control
                channel.phase = .frameType
            case 0x1:
                channel.phase = .pushID
            case 0x2:
                channel.role = .encoder
                channel.phase = .instructions
                decoders[lane.direction]!.encoderStream = .followed
            case 0x3:
                channel.role = .decoder
                channel.phase = .instructions
            default:
                channel.role = .ignored
                channel.phase = .instructions
            }
        case .pushID:
            channel.provenance = Provenance()
            channel.role = .push(exchange: Self.pushExchange(value))
            channel.phase = .frameType
        case .frameType:
            channel.frameType = value
            channel.phase = .frameLength
        case .frameLength:
            channel.frameLength = value
            channel.payload = []
            channel.payloadSeen = 0
            channel.dataMessage = nil
            channel.phase = .payload
            if channel.frameType == FrameType.data.rawValue, let exchange = exchange(of: channel, in: lane),
                !decoders[lane.direction]!.blocked.contains(where: { $0.exchange == exchange })
            {
                channel.dataMessage = exchanges.message(receiving: exchange, in: lane, provenance: channel.provenance, log: log)
                channel.provenance = Provenance()
            }
            if value == 0 {
                completeFrame(&channel, in: lane, log: log, isWhole: true)
            }
        case .payload, .instructions, .lost:
            break
        }
    }

    private func takePayload(_ piece: ArraySlice<UInt8>, into channel: inout Channel, in lane: LaneKey, log: ConversationLog) {
        if let id = channel.dataMessage {
            log.revise(id, covering: piece.indices) { $0.appendBody(piece) }
        } else {
            channel.payload += piece
            channel.provenance.add(piece.indices, of: log)
        }
        channel.payloadSeen += piece.count
        if channel.payloadSeen == channel.frameLength {
            completeFrame(&channel, in: lane, log: log, isWhole: true)
        }
    }

    private func completeFrame(_ channel: inout Channel, in lane: LaneKey, log: ConversationLog, isWhole: Bool) {
        let payload = channel.payload
        let provenance = channel.provenance
        channel.provenance = Provenance()
        channel.phase = .frameType
        let exchange = exchange(of: channel, in: lane)
        switch FrameType(rawValue: channel.frameType) {
        case .data:
            guard let exchange else { return }
            if let id = channel.dataMessage {
                finishIfWhole(id, on: exchange, in: lane.direction, log: log)
            } else {
                deferredData[exchange, default: []].append((lane.direction, payload, provenance))
            }
        case .headers:
            guard let exchange else { return }
            takeSection(
                Section(exchange: exchange, lane: lane, bytes: payload, provenance: provenance, promised: nil), isWhole: isWhole, log: log)
        case .pushPromise:
            guard let exchange, let (pushID, length) = Self.varint(in: payload[...]) else { return }
            takeSection(
                Section(
                    exchange: exchange, lane: lane, bytes: Array(payload.dropFirst(length)), provenance: provenance,
                    promised: Self.pushExchange(pushID)), isWhole: isWhole, log: log)
        case .settings:
            takeSettings(payload, provenance: provenance, in: lane, log: log)
        case .goAway:
            addCard(
                "GOAWAY", fields: [field("Identifier", Self.varint(in: payload[...])?.value ?? 0)], provenance: provenance, in: lane,
                log: log)
        case .cancelPush:
            addCard(
                "CANCEL_PUSH", fields: [field("Push", Self.varint(in: payload[...])?.value ?? 0)], provenance: provenance, in: lane,
                log: log)
        case .maxPushID:
            addCard(
                "MAX_PUSH_ID", fields: [field("Push", Self.varint(in: payload[...])?.value ?? 0)], provenance: provenance, in: lane,
                log: log)
        case nil:
            break
        }
    }

    private func exchange(of channel: Channel, in lane: LaneKey) -> Int? {
        switch channel.role {
        case .request:
            return lane.channel ?? 0
        case .push(let exchange):
            return exchange
        case .control, .encoder, .decoder, .ignored:
            return nil
        }
    }

    private func takeSection(_ section: Section, isWhole: Bool, log: ConversationLog) {
        let direction = section.lane.direction
        guard isWhole else {
            decoders[direction]!.state = .desynchronized
            exchanges.undecodableHeaders(
                on: section.promised ?? section.exchange, in: section.lane, provenance: section.provenance, log: log)
            return
        }
        guard (try? decode(section, log: log)) != nil else {
            decoders[direction]!.blocked.append(section)
            return
        }
    }

    private func decode(_ section: Section, log: ConversationLog) throws {
        let direction = section.lane.direction
        let decoder = decoders[direction]!
        let fields: [HeaderField]?
        do {
            fields = try decoder.qpack.decode(section.bytes[...], requiredInsertCount: try requiredInsertCount(of: section))
        } catch HeaderDecodingError.endOfInput {
            throw HeaderDecodingError.endOfInput
        } catch {
            fields = nil
        }
        guard let fields else {
            decoders[direction]!.state = .desynchronized
            exchanges.undecodableHeaders(
                on: section.promised ?? section.exchange, in: section.lane, provenance: section.provenance, log: log)
            return
        }
        if let promised = section.promised {
            exchanges.promise(fields, on: promised, in: section.lane, provenance: section.provenance, log: log)
            return
        }
        let id = exchanges.headers(fields, on: section.exchange, in: section.lane, provenance: section.provenance, log: log)
        if decoder.state == .desynchronized {
            log.revise(id) { $0.cut() }
        }
        if fields.value(of: ":status") != nil {
            exchanges.endStream(section.exchange, in: direction.opposite, log: log)
        }
        for deferred in deferredData.removeValue(forKey: section.exchange) ?? [] {
            let lane = LaneKey(direction: deferred.direction, channel: section.lane.channel)
            let data = exchanges.message(receiving: section.exchange, in: lane, provenance: deferred.provenance, log: log)
            log.revise(data) { $0.appendBody(deferred.bytes[...]) }
            finishIfWhole(data, on: section.exchange, in: deferred.direction, log: log)
        }
        finishIfWhole(id, on: section.exchange, in: direction, log: log)
    }

    private func requiredInsertCount(of section: Section) throws -> Int? {
        let direction = section.lane.direction
        guard decoders[direction]!.encoderStream != .missed else { return nil }
        let qpack = decoders[direction]!.qpack
        guard let required = try qpack.requiredInsertCount(of: section.bytes[...]), required <= qpack.insertCount else {
            throw HeaderDecodingError.endOfInput
        }
        return required
    }

    private func finishIfWhole(_ id: ProtocolMessage.ID, on exchange: Int, in direction: StreamDirection, log: ConversationLog) {
        guard let message = log.message(id), exchanges.openMessage(on: exchange, in: direction) == id,
            let expected = message.fields.value(of: "content-length").flatMap(Int.init), message.body.length >= expected
        else { return }
        exchanges.endStream(exchange, in: direction, log: log)
    }

    private func takeEncoderInstructions(_ bytes: ArraySlice<UInt8>, from lane: LaneKey, log: ConversationLog) {
        var decoder = decoders[lane.direction]!
        decoder.instructions += bytes
        do {
            try decoder.qpack.takeEncoderInstructions(&decoder.instructions)
        } catch {
            decoder.instructions = []
            decoder.state = .desynchronized
        }
        decoders[lane.direction] = decoder
        retryBlocked(in: lane.direction, log: log)
    }

    private func retryBlocked(in direction: StreamDirection, log: ConversationLog) {
        let blocked = decoders[direction]!.blocked
        decoders[direction]!.blocked = []
        for section in blocked {
            if (try? decode(section, log: log)) == nil {
                decoders[direction]!.blocked.append(section)
            }
        }
    }

    private func takeSettings(_ payload: [UInt8], provenance: Provenance, in lane: LaneKey, log: ConversationLog) {
        var fields: [HeaderField] = []
        var rest = payload[...]
        var tableCapacity = 0
        while let (identifier, identifierLength) = Self.varint(in: rest),
            let (value, valueLength) = Self.varint(in: rest.dropFirst(identifierLength))
        {
            rest = rest.dropFirst(identifierLength + valueLength)
            if identifier == 0x1 {
                tableCapacity = value
            }
            if let name = settingNames[identifier] {
                fields.append(field(name, value))
            }
        }
        addCard("SETTINGS", fields: fields, provenance: provenance, in: lane, log: log)
        decoders[lane.direction.opposite]!.qpack.maxTableCapacity = tableCapacity
        retryBlocked(in: lane.direction.opposite, log: log)
    }

    private func addCard(_ headline: String, fields: [HeaderField], provenance: Provenance, in lane: LaneKey, log: ConversationLog) {
        let id = log.beginMessage(.notification, headline: headline, in: lane, protocol: .http3, provenance: provenance)
        log.revise(id) {
            $0.fields = fields
            $0.finish()
        }
    }

    private func loseSync(_ channel: inout Channel, in lane: LaneKey, log: ConversationLog) {
        if let exchange = exchange(of: channel, in: lane), let id = exchanges.openMessage(on: exchange, in: lane.direction) {
            log.revise(id) { $0.cut() }
        }
        channel.phase = .lost
        channel.varint = []
        channel.provenance = Provenance()
    }

    private func field(_ name: String, _ value: Int) -> HeaderField {
        HeaderField(name: name, value: String(value))
    }

    private static func pushExchange(_ pushID: Int) -> Int {
        -1 - pushID
    }

    private static func varintLength(_ first: UInt8) -> Int {
        1 << Int(first >> 6)
    }

    private static func varint(_ bytes: [UInt8]) -> Int {
        bytes.dropFirst().reduce(Int(bytes[0] & 0x3f)) { $0 << 8 | Int($1) }
    }

    private static func varint(in bytes: ArraySlice<UInt8>) -> (value: Int, length: Int)? {
        guard let first = bytes.first else { return nil }
        let length = varintLength(first)
        guard bytes.count >= length else { return nil }
        return (varint(Array(bytes.prefix(length))), length)
    }

    private let settingNames = [
        0x1: "QPACK_MAX_TABLE_CAPACITY", 0x6: "MAX_FIELD_SECTION_SIZE", 0x7: "QPACK_BLOCKED_STREAMS", 0x8: "ENABLE_CONNECT_PROTOCOL",
        0x33: "H3_DATAGRAM",
    ]
}
