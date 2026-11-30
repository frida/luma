import Foundation

@MainActor
final class HTTP2Dissector: ProtocolDissector {
    private var readers: [StreamDirection: Reader] = [.sent: Reader(), .received: Reader()]
    private var exchanges = HTTPExchanges(streamProtocol: .http2)

    private struct Reader {
        var phase = Phase.start
        var header: [UInt8] = []
        var frame = FrameHeader()
        var payload: [UInt8] = []
        var payloadSeen = 0
        var payloadLost = false
        var padding = 0
        var provenance = Provenance()
        var dataMessage: ProtocolMessage.ID?
        var headerBlock = HeaderBlock()
        var hpack = HPACKDecoder()
        var hpackState = HPACKState.intact
        var latestCard: ProtocolMessage.ID?
        var outOfSync: ProtocolMessage.ID?
        var windowUpdates: WindowUpdates?
        var settings: [ProtocolMessage.ID] = []
        var pings: [(opaque: [UInt8], id: ProtocolMessage.ID)] = []
    }

    private enum Phase {
        case start
        case preface(matched: Int)
        case header
        case payload
        case lost
    }

    private enum HPACKState {
        case intact
        case desynchronized
    }

    private struct FrameHeader {
        var length = 0
        var type: UInt8 = 0
        var flags: UInt8 = 0
        var stream = 0

        func has(_ flag: Flag) -> Bool {
            flags & flag.rawValue != 0
        }
    }

    private enum Flag: UInt8 {
        case endStream = 0x01
        case endHeaders = 0x04
        case padded = 0x08
        case priority = 0x20

        static let ack = Flag.endStream
    }

    private enum FrameType: UInt8 {
        case data = 0x0
        case headers = 0x1
        case priority = 0x2
        case rstStream = 0x3
        case settings = 0x4
        case pushPromise = 0x5
        case ping = 0x6
        case goAway = 0x7
        case windowUpdate = 0x8
        case continuation = 0x9
    }

    private struct HeaderBlock {
        var stream = 0
        var promised: Int?
        var fragments: [UInt8] = []
        var endsStream = false
        var provenance = Provenance()
        var state = BlockState.whole
    }

    private enum BlockState {
        case whole
        case lost
        case begunOutOfView
    }

    private struct WindowUpdates {
        let id: ProtocolMessage.ID
        var count = 0
        var connection = 0
        var streams = 0
    }

    func take(_ bytes: ArraySlice<UInt8>, in lane: LaneKey, log: ConversationLog) -> Handoff? {
        var reader = readers[lane.direction]!
        defer { readers[lane.direction] = reader }
        if case .start = reader.phase, log.current.traffic?.start == .missed {
            reader.phase = .lost
        }
        guard let frameStart = declaredFrameStart(within: bytes, log: log) else {
            read(bytes, into: &reader, in: lane, log: log)
            return nil
        }
        takeLead(bytes[..<frameStart], into: &reader, in: lane, log: log)
        startFrames(&reader, in: lane, log: log)
        read(bytes[frameStart...], into: &reader, in: lane, log: log)
        return nil
    }

    func lose(_ count: Int, in lane: LaneKey, log: ConversationLog) {
        var reader = readers[lane.direction]!
        defer { readers[lane.direction] = reader }
        switch reader.phase {
        case .payload:
            let remaining = reader.frame.length - reader.payloadSeen
            let lost = min(count, remaining)
            if let id = reader.dataMessage {
                log.revise(id) { $0.loseBody(lost) }
            } else {
                reader.payloadLost = true
                reader.payload += repeatElement(0, count: lost)
            }
            reader.payloadSeen += lost
            if count > remaining {
                loseSync(&reader, in: lane, log: log)
            } else if reader.payloadSeen == reader.frame.length {
                completeFrame(&reader, in: lane, log: log)
            }
        case .lost:
            if let id = reader.outOfSync {
                log.revise(id) { $0.loseBody(count) }
            }
        case .start, .preface, .header:
            loseSync(&reader, in: lane, log: log)
        }
    }

    func end(_ lane: LaneKey, log: ConversationLog) {
        exchanges.end(lane.direction, as: .abandoned, log: log)
        if let id = readers[lane.direction]!.outOfSync {
            log.revise(id) { $0.finish() }
        }
        readers[lane.direction] = Reader()
    }

    private func declaredFrameStart(within bytes: ArraySlice<UInt8>, log: ConversationLog) -> Int? {
        guard case .frames(let frames) = log.current.traffic?.framing, frames.offset <= bytes.endIndex else { return nil }
        return frames.offset
    }

    private func takeLead(_ lead: ArraySlice<UInt8>, into reader: inout Reader, in lane: LaneKey, log: ConversationLog) {
        switch reader.phase {
        case .start where lead.first != ProtocolSniffer.http2Preface[0], .lost:
            if !lead.isEmpty {
                log.takeOutOfSync(lead, into: &reader.outOfSync, in: lane, protocol: .http2)
            }
        case .start, .preface, .header, .payload:
            read(lead, into: &reader, in: lane, log: log)
        }
    }

    private func startFrames(_ reader: inout Reader, in lane: LaneKey, log: ConversationLog) {
        switch reader.phase {
        case .header where reader.header.isEmpty:
            return
        case .start, .lost:
            break
        case .preface, .header, .payload:
            loseSync(&reader, in: lane, log: log)
        }
        resynchronize(&reader, log: log)
    }

    private func read(_ bytes: ArraySlice<UInt8>, into reader: inout Reader, in lane: LaneKey, log: ConversationLog) {
        var cursor = bytes.startIndex
        while cursor < bytes.endIndex {
            switch reader.phase {
            case .start:
                reader.phase = bytes[cursor] == ProtocolSniffer.http2Preface[0] ? .preface(matched: 0) : .lost
                if case .preface = reader.phase {
                    exchanges.clientDirection = lane.direction
                }
            case .preface(let matched):
                let expected = ProtocolSniffer.http2Preface[matched...]
                let piece = bytes[cursor..<min(cursor + expected.count, bytes.endIndex)]
                guard piece.elementsEqual(expected.prefix(piece.count)) else {
                    loseSync(&reader, in: lane, log: log)
                    continue
                }
                cursor = piece.endIndex
                reader.phase =
                    matched + piece.count == ProtocolSniffer.http2Preface.count ? .header : .preface(matched: matched + piece.count)
            case .header:
                let piece = bytes[cursor..<min(cursor + 9 - reader.header.count, bytes.endIndex)]
                reader.header += piece
                reader.provenance.add(piece.indices, of: log)
                cursor = piece.endIndex
                if reader.header.count == 9 {
                    beginFrame(&reader, in: lane, log: log)
                }
            case .payload:
                let piece = bytes[cursor..<min(cursor + reader.frame.length - reader.payloadSeen, bytes.endIndex)]
                cursor = piece.endIndex
                takePayload(piece, into: &reader, in: lane, log: log)
            case .lost:
                if cursor == 0, resynchronizes(bytes) {
                    resynchronize(&reader, log: log)
                    continue
                }
                log.takeOutOfSync(bytes[cursor...], into: &reader.outOfSync, in: lane, protocol: .http2)
                cursor = bytes.endIndex
            }
        }
    }

    private func resynchronize(_ reader: inout Reader, log: ConversationLog) {
        if let id = reader.outOfSync {
            log.revise(id) { $0.finish() }
        }
        reader.outOfSync = nil
        reader.phase = .header
    }

    private func loseSync(_ reader: inout Reader, in lane: LaneKey, log: ConversationLog) {
        exchanges.damage(in: lane.direction, log: log)
        reader.phase = .lost
        reader.header = []
        reader.provenance = Provenance()
        reader.headerBlock = HeaderBlock(state: .lost)
        reader.hpackState = .desynchronized
        reader.latestCard = nil
    }

    private func resynchronizes(_ bytes: ArraySlice<UInt8>) -> Bool {
        guard let first = plausibleFrame(in: bytes, at: bytes.startIndex) else { return false }
        let next = bytes.startIndex + 9 + first.length
        if next == bytes.endIndex {
            return true
        }
        if next > bytes.endIndex {
            return first.type == FrameType.data.rawValue && exchanges.isOpen(first.stream)
        }
        return plausibleFrame(in: bytes, at: next) != nil
    }

    private func plausibleFrame(in bytes: ArraySlice<UInt8>, at offset: Int) -> FrameHeader? {
        guard bytes.endIndex - offset >= 9 else { return nil }
        let header = bytes[offset..<offset + 9]
        let frame = frameHeader(Array(header))
        guard let type = FrameType(rawValue: frame.type), frame.length <= 1 << 14, header[header.startIndex + 5] & 0x80 == 0 else {
            return nil
        }
        switch type {
        case .settings, .ping, .goAway:
            return frame.stream == 0 ? frame : nil
        case .windowUpdate:
            return frame
        case .data, .headers, .priority, .rstStream, .pushPromise, .continuation:
            return frame.stream != 0 ? frame : nil
        }
    }

    private func beginFrame(_ reader: inout Reader, in lane: LaneKey, log: ConversationLog) {
        reader.frame = frameHeader(reader.header)
        reader.header = []
        reader.payload = []
        reader.payloadSeen = 0
        reader.payloadLost = false
        reader.padding = 0
        reader.dataMessage = nil
        if reader.frame.type == FrameType.data.rawValue {
            reader.dataMessage = exchanges.message(receiving: reader.frame.stream, in: lane, provenance: reader.provenance, log: log)
            reader.provenance = Provenance()
        }
        reader.phase = .payload
        if reader.frame.length == 0 {
            completeFrame(&reader, in: lane, log: log)
        }
    }

    private func takePayload(_ piece: ArraySlice<UInt8>, into reader: inout Reader, in lane: LaneKey, log: ConversationLog) {
        if let id = reader.dataMessage {
            let offset = reader.payloadSeen
            if offset == 0, reader.frame.has(.padded), let first = piece.first {
                reader.padding = Int(first)
            }
            let dataStart = reader.frame.has(.padded) ? 1 : 0
            let dataEnd = reader.frame.length - reader.padding
            let lower = piece.startIndex + max(0, dataStart - offset)
            let upper = piece.startIndex + max(0, min(piece.count, dataEnd - offset))
            let data = lower < upper ? piece[lower..<upper] : piece[piece.startIndex..<piece.startIndex]
            log.revise(id, covering: piece.indices) { $0.appendBody(data) }
        } else {
            reader.payload += piece
            reader.provenance.add(piece.indices, of: log)
        }
        reader.payloadSeen += piece.count
        if reader.payloadSeen == reader.frame.length {
            completeFrame(&reader, in: lane, log: log)
        }
    }

    private func completeFrame(_ reader: inout Reader, in lane: LaneKey, log: ConversationLog) {
        let frame = reader.frame
        let payload = reader.payload
        let provenance = reader.provenance
        reader.provenance = Provenance()
        reader.phase = .header
        if reader.payloadLost {
            reader.headerBlock.state = .lost
            guard isHeaderBlockFrame(frame.type) else { return }
        }
        switch FrameType(rawValue: frame.type) {
        case .data:
            if frame.has(.endStream) {
                exchanges.endStream(frame.stream, in: lane.direction, log: log)
            }
        case .headers:
            var fragment = unpadded(payload[...], of: frame)
            if frame.has(.priority) {
                fragment = fragment.dropFirst(5)
            }
            reader.headerBlock = HeaderBlock(stream: frame.stream, endsStream: frame.has(.endStream), state: reader.headerBlock.state)
            continueHeaderBlock(fragment, of: frame, provenance: provenance, into: &reader, in: lane, log: log)
        case .pushPromise:
            let fragment = unpadded(payload[...], of: frame)
            let promised = fragment.prefix(4).reduce(0) { $0 << 8 | Int($1) } & 0x7fff_ffff
            reader.headerBlock = HeaderBlock(stream: frame.stream, promised: promised, state: reader.headerBlock.state)
            continueHeaderBlock(fragment.dropFirst(4), of: frame, provenance: provenance, into: &reader, in: lane, log: log)
        case .continuation:
            if reader.headerBlock.stream == 0, reader.headerBlock.state == .whole {
                reader.headerBlock = HeaderBlock(stream: frame.stream, state: .begunOutOfView)
            }
            continueHeaderBlock(payload[...], of: frame, provenance: provenance, into: &reader, in: lane, log: log)
        case .settings:
            takeSettings(payload, of: frame, provenance: provenance, into: &reader, in: lane, log: log)
        case .ping:
            takePing(payload, of: frame, provenance: provenance, into: &reader, in: lane, log: log)
        case .windowUpdate:
            takeWindowUpdate(payload, of: frame, provenance: provenance, into: &reader, in: lane, log: log)
        case .rstStream:
            exchanges.reset(frame.stream, log: log)
            addCard(
                "RST_STREAM", fields: [field("Stream", frame.stream), HeaderField(name: "Error", value: errorName(payload.prefix(4)))],
                provenance: provenance,
                into: &reader, in: lane, log: log)
        case .goAway:
            let id = addCard(
                "GOAWAY",
                fields: [
                    field("Last stream", payload.prefix(4).reduce(0) { $0 << 8 | Int($1) } & 0x7fff_ffff),
                    HeaderField(name: "Error", value: errorName(payload.dropFirst(4).prefix(4))),
                ], provenance: provenance, into: &reader, in: lane, log: log)
            let debug = payload.dropFirst(8)
            log.revise(id) {
                $0.appendBody(debug)
                $0.settleBodyEncoding()
            }
        case .priority:
            addCard("PRIORITY", fields: [field("Stream", frame.stream)], provenance: provenance, into: &reader, in: lane, log: log)
        case nil:
            addCard(
                String(format: "Frame type 0x%02x", frame.type), fields: [field("Stream", frame.stream)], provenance: provenance,
                into: &reader, in: lane, log: log)
        }
    }

    private func continueHeaderBlock(
        _ fragment: ArraySlice<UInt8>, of frame: FrameHeader, provenance: Provenance, into reader: inout Reader, in lane: LaneKey,
        log: ConversationLog
    ) {
        reader.headerBlock.fragments += fragment
        reader.headerBlock.provenance.append(provenance)
        guard frame.has(.endHeaders) else { return }
        let block = reader.headerBlock
        reader.headerBlock = HeaderBlock()
        reader.latestCard = nil
        let fields = decodedFields(of: block, into: &reader)
        if let fields, let promised = block.promised {
            exchanges.promise(fields, on: promised, in: lane, provenance: block.provenance, log: log)
        } else if let fields {
            let id = exchanges.headers(fields, on: block.stream, in: lane, provenance: block.provenance, log: log)
            if reader.hpackState == .desynchronized {
                log.revise(id) { $0.cut() }
            }
        } else {
            exchanges.undecodableHeaders(on: block.promised ?? block.stream, in: lane, provenance: block.provenance, log: log)
        }
        if block.endsStream {
            exchanges.endStream(block.stream, in: lane.direction, log: log)
        }
    }

    private func decodedFields(of block: HeaderBlock, into reader: inout Reader) -> [HeaderField]? {
        switch block.state {
        case .whole:
            do {
                return try reader.hpack.decode(block.fragments[...])
            } catch {
                reader.hpackState = .desynchronized
                return nil
            }
        case .lost:
            reader.hpackState = .desynchronized
            return nil
        case .begunOutOfView:
            return nil
        }
    }

    private func takeSettings(
        _ payload: [UInt8], of frame: FrameHeader, provenance: Provenance, into reader: inout Reader, in lane: LaneKey,
        log: ConversationLog
    ) {
        if frame.has(.ack) {
            var opposite = readers[lane.direction.opposite]!
            guard !opposite.settings.isEmpty else {
                addCard("SETTINGS acknowledged", fields: [], provenance: provenance, into: &reader, in: lane, log: log)
                return
            }
            let acknowledged = opposite.settings.removeFirst()
            readers[lane.direction.opposite] = opposite
            log.revise(acknowledged, adding: provenance)
            log.revise(acknowledged) { $0.headline = "SETTINGS, acknowledged" }
            return
        }
        let fields = stride(from: 0, to: payload.count - payload.count % 6, by: 6).map { offset in
            let identifier = Int(payload[offset]) << 8 | Int(payload[offset + 1])
            let value = payload[(offset + 2)..<(offset + 6)].reduce(0) { $0 << 8 | Int($1) }
            return field(settingNames[identifier] ?? String(format: "0x%04x", identifier), value)
        }
        reader.settings.append(addCard("SETTINGS", fields: fields, provenance: provenance, into: &reader, in: lane, log: log))
    }

    private func takePing(
        _ payload: [UInt8], of frame: FrameHeader, provenance: Provenance, into reader: inout Reader, in lane: LaneKey,
        log: ConversationLog
    ) {
        if frame.has(.ack) {
            var opposite = readers[lane.direction.opposite]!
            if let index = opposite.pings.firstIndex(where: { $0.opaque == payload }) {
                let ping = opposite.pings.remove(at: index)
                readers[lane.direction.opposite] = opposite
                log.revise(ping.id, adding: provenance)
                log.revise(ping.id) { $0.headline = "PING, acknowledged" }
                return
            }
            addCard(
                "PING acknowledged", fields: [HeaderField(name: "Data", value: hex(payload))], provenance: provenance, into: &reader,
                in: lane, log: log)
            return
        }
        let id = addCard(
            "PING", fields: [HeaderField(name: "Data", value: hex(payload))], provenance: provenance, into: &reader, in: lane, log: log)
        reader.pings.append((payload, id))
    }

    private func takeWindowUpdate(
        _ payload: [UInt8], of frame: FrameHeader, provenance: Provenance, into reader: inout Reader, in lane: LaneKey,
        log: ConversationLog
    ) {
        let increment = payload.prefix(4).reduce(0) { $0 << 8 | Int($1) } & 0x7fff_ffff
        var updates: WindowUpdates
        if let run = reader.windowUpdates, run.id == reader.latestCard {
            updates = run
            log.revise(run.id, adding: provenance)
        } else {
            updates = WindowUpdates(id: addCard("WINDOW_UPDATE", fields: [], provenance: provenance, into: &reader, in: lane, log: log))
        }
        updates.count += 1
        if frame.stream == 0 {
            updates.connection += increment
        } else {
            updates.streams += 1
        }
        reader.windowUpdates = updates
        let shown = updates
        log.revise(shown.id) {
            $0.headline = shown.count == 1 ? "WINDOW_UPDATE" : "WINDOW_UPDATE ×\(shown.count)"
            $0.fields = [field("Connection", shown.connection), field("Stream updates", shown.streams)]
        }
    }

    @discardableResult
    private func addCard(
        _ headline: String, fields: [HeaderField], provenance: Provenance, into reader: inout Reader, in lane: LaneKey,
        log: ConversationLog
    ) -> ProtocolMessage.ID {
        let id = log.beginMessage(.notification, headline: headline, in: lane, protocol: .http2, provenance: provenance)
        log.revise(id) {
            $0.fields = fields
            $0.finish()
        }
        reader.latestCard = id
        return id
    }

    private func frameHeader(_ header: [UInt8]) -> FrameHeader {
        FrameHeader(
            length: Int(header[0]) << 16 | Int(header[1]) << 8 | Int(header[2]), type: header[3], flags: header[4],
            stream: Int(header[5] & 0x7f) << 24 | Int(header[6]) << 16 | Int(header[7]) << 8 | Int(header[8]))
    }

    private func isHeaderBlockFrame(_ type: UInt8) -> Bool {
        type == FrameType.headers.rawValue || type == FrameType.pushPromise.rawValue || type == FrameType.continuation.rawValue
    }

    private func unpadded(_ payload: ArraySlice<UInt8>, of frame: FrameHeader) -> ArraySlice<UInt8> {
        guard frame.has(.padded), let padding = payload.first else { return payload }
        return payload.dropFirst().dropLast(Int(padding))
    }

    private func field(_ name: String, _ value: Int) -> HeaderField {
        HeaderField(name: name, value: String(value))
    }

    private func errorName(_ code: ArraySlice<UInt8>) -> String {
        let value = code.reduce(0) { $0 << 8 | Int($1) }
        return errorNames[value] ?? String(format: "0x%x", value)
    }

    private func hex(_ bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02x", $0) }.joined()
    }

    private let settingNames = [
        1: "HEADER_TABLE_SIZE", 2: "ENABLE_PUSH", 3: "MAX_CONCURRENT_STREAMS", 4: "INITIAL_WINDOW_SIZE", 5: "MAX_FRAME_SIZE",
        6: "MAX_HEADER_LIST_SIZE", 8: "ENABLE_CONNECT_PROTOCOL", 9: "NO_RFC7540_PRIORITIES",
    ]

    private let errorNames = [
        0x0: "NO_ERROR", 0x1: "PROTOCOL_ERROR", 0x2: "INTERNAL_ERROR", 0x3: "FLOW_CONTROL_ERROR", 0x4: "SETTINGS_TIMEOUT",
        0x5: "STREAM_CLOSED", 0x6: "FRAME_SIZE_ERROR", 0x7: "REFUSED_STREAM", 0x8: "CANCEL", 0x9: "COMPRESSION_ERROR",
        0xa: "CONNECT_ERROR", 0xb: "ENHANCE_YOUR_CALM", 0xc: "INADEQUATE_SECURITY", 0xd: "HTTP_1_1_REQUIRED",
    ]
}
