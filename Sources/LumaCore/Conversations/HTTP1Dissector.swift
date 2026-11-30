import Foundation

@MainActor
final class HTTP1Dissector: ProtocolDissector {
    private var parsers: [StreamDirection: Parser] = [.sent: Parser(), .received: Parser()]
    private var unanswered: [StreamDirection: [Request]] = [.sent: [], .received: []]

    private struct Parser {
        var state = State.startLine
        var line: [UInt8] = []
        var provenance = Provenance()
        var startLine: HTTP1StartLine?
        var fields: [HeaderField] = []
        var message: ProtocolMessage.ID?
        var outOfSync: ProtocolMessage.ID?
    }

    private enum State {
        case startLine
        case headers
        case body(remaining: Int)
        case chunkSize
        case chunkData(remaining: Int)
        case chunkDataEnd
        case trailers
        case untilClose
        case lost
    }

    private struct Request {
        let id: ProtocolMessage.ID
        let method: String
    }

    private enum BodyFraming {
        case none
        case length(Int)
        case chunked
        case untilClose
        case handOver(LaneMode)
    }

    func take(_ bytes: ArraySlice<UInt8>, at position: Int, in lane: LaneKey, log: ConversationLog) -> Handoff? {
        var parser = parsers[lane.direction]!
        defer { parsers[lane.direction] = parser }
        var cursor = bytes.startIndex
        if case .lost = parser.state, bytes.startIndex == 0, ProtocolSniffer.startsHTTP1Message(bytes) {
            if let id = parser.outOfSync {
                log.revise(id) { $0.finish() }
            }
            parser = Parser()
        }
        while cursor < bytes.endIndex {
            switch parser.state {
            case .startLine, .headers, .chunkSize, .chunkDataEnd, .trailers:
                guard let end = bytes[cursor...].firstIndex(of: 0x0a) else {
                    parser.line += bytes[cursor...]
                    parser.provenance.add(cursor..<bytes.endIndex, of: log)
                    if parser.line.count > ProtocolSniffer.maxStartLine * 8 {
                        loseSync(&parser, in: lane, log: log)
                    }
                    return nil
                }
                parser.line += bytes[cursor..<end]
                parser.provenance.add(cursor..<end + 1, of: log)
                if parser.line.last == 0x0d {
                    parser.line.removeLast()
                }
                cursor = end + 1
                let line = parser.line
                parser.line = []
                if let mode = takeLine(line[...], into: &parser, in: lane, log: log) {
                    parser = Parser()
                    return Handoff(resumeAt: cursor, mode: mode)
                }
            case .body(let remaining), .chunkData(let remaining):
                let piece = bytes[cursor..<min(cursor + remaining, bytes.endIndex)]
                log.revise(parser.message!, covering: piece.indices) { $0.appendBody(piece) }
                cursor = piece.endIndex
                advance(&parser, pastBody: piece.count, of: remaining, log: log)
            case .untilClose:
                let piece = bytes[cursor...]
                log.revise(parser.message!, covering: piece.indices) { $0.appendBody(piece) }
                cursor = bytes.endIndex
            case .lost:
                log.takeOutOfSync(bytes[cursor...], into: &parser.outOfSync, in: lane, protocol: .http1)
                cursor = bytes.endIndex
            }
        }
        return nil
    }

    func lose(_ count: Int, in lane: LaneKey, log: ConversationLog) {
        var parser = parsers[lane.direction]!
        defer { parsers[lane.direction] = parser }
        switch parser.state {
        case .body(let remaining), .chunkData(let remaining):
            let lost = min(count, remaining)
            log.revise(parser.message!) { $0.loseBody(lost) }
            advance(&parser, pastBody: lost, of: remaining, log: log)
            if count > remaining {
                loseSync(&parser, in: lane, log: log)
            }
        case .untilClose:
            log.revise(parser.message!) { $0.loseBody(count) }
        case .lost:
            if let id = parser.outOfSync {
                log.revise(id) { $0.loseBody(count) }
            }
        case .startLine, .headers, .chunkSize, .chunkDataEnd, .trailers:
            loseSync(&parser, in: lane, log: log)
        }
    }

    func end(_ lane: LaneKey, log: ConversationLog) {
        guard let parser = parsers[lane.direction] else { return }
        if let id = parser.message {
            if case .untilClose = parser.state {
                log.revise(id) { $0.finish() }
            } else {
                log.revise(id) { $0.abandon() }
            }
        }
        if let id = parser.outOfSync {
            log.revise(id) { $0.finish() }
        }
        parsers[lane.direction] = Parser()
    }

    private func takeLine(_ line: ArraySlice<UInt8>, into parser: inout Parser, in lane: LaneKey, log: ConversationLog) -> LaneMode? {
        switch parser.state {
        case .startLine:
            guard !line.isEmpty else {
                parser.provenance = Provenance()
                return nil
            }
            guard let startLine = HTTP1StartLine(line) else {
                loseSync(&parser, in: lane, log: log)
                return nil
            }
            parser.startLine = startLine
            parser.state = .headers
        case .headers:
            guard !line.isEmpty else {
                return beginMessage(&parser, in: lane, log: log)
            }
            guard takeField(line, into: &parser.fields) else {
                loseSync(&parser, in: lane, log: log)
                return nil
            }
        case .chunkSize:
            let digits = line.prefix { $0 != 0x3b }
            guard let size = Int(String(decoding: digits, as: UTF8.self).trimmingCharacters(in: .whitespaces), radix: 16) else {
                loseSync(&parser, in: lane, log: log)
                return nil
            }
            parser.state = size == 0 ? .trailers : .chunkData(remaining: size)
        case .chunkDataEnd:
            guard line.isEmpty else {
                loseSync(&parser, in: lane, log: log)
                return nil
            }
            parser.state = .chunkSize
        case .trailers:
            guard !line.isEmpty else {
                finishMessage(&parser, log: log)
                return nil
            }
            var trailers: [HeaderField] = []
            guard takeField(line, into: &trailers) else {
                loseSync(&parser, in: lane, log: log)
                return nil
            }
            log.revise(parser.message!) { $0.fields += trailers }
        case .body, .chunkData, .untilClose, .lost:
            break
        }
        return nil
    }

    private func takeField(_ line: ArraySlice<UInt8>, into fields: inout [HeaderField]) -> Bool {
        if line.first == 0x20 || line.first == 0x09, let last = fields.popLast() {
            let folded = String(decoding: line, as: UTF8.self).trimmingCharacters(in: .whitespaces)
            fields.append(HeaderField(name: last.name, value: last.value + " " + folded))
            return true
        }
        guard let colon = line.firstIndex(of: 0x3a), colon > line.startIndex else { return false }
        fields.append(
            HeaderField(
                name: String(decoding: line[..<colon], as: UTF8.self),
                value: String(decoding: line[(colon + 1)...], as: UTF8.self).trimmingCharacters(in: .whitespaces)))
        return true
    }

    private func beginMessage(_ parser: inout Parser, in lane: LaneKey, log: ConversationLog) -> LaneMode? {
        let framing = openMessage(&parser, in: lane, log: log)
        switch framing {
        case .none:
            finishMessage(&parser, log: log)
        case .length(let length):
            parser.state = .body(remaining: length)
            if length == 0 {
                finishMessage(&parser, log: log)
            }
        case .chunked:
            parser.state = .chunkSize
        case .untilClose:
            parser.state = .untilClose
        case .handOver(let mode):
            finishMessage(&parser, log: log)
            log.switchLane(lane.opposite, to: mode)
            return mode
        }
        return nil
    }

    private func openMessage(_ parser: inout Parser, in lane: LaneKey, log: ConversationLog) -> BodyFraming {
        let fields = parser.fields
        let framing: BodyFraming
        let id: ProtocolMessage.ID
        switch parser.startLine! {
        case .request(let method, let target):
            id = log.beginMessage(.request, headline: "\(method) \(target)", in: lane, protocol: .http1, provenance: parser.provenance)
            unanswered[lane.direction]!.append(Request(id: id, method: method))
            framing = requestBodyFraming(fields)
        case .status(let code, let reason):
            id = log.beginMessage(
                .response, headline: reason.isEmpty ? "\(code)" : "\(code) \(reason)", in: lane, protocol: .http1,
                provenance: parser.provenance)
            let request = code >= 200 || code == 101 ? answer(in: lane.direction.opposite) : nil
            if let request {
                log.pair(request.id, with: id)
            }
            framing = responseBodyFraming(fields, status: code, method: request?.method)
        }
        log.revise(id) {
            $0.fields = fields
            $0.describeBody(contentType: fields.value(of: "content-type"), contentEncoding: fields.value(of: "content-encoding"))
        }
        parser.message = id
        parser.fields = []
        parser.provenance = Provenance()
        return framing
    }

    private func answer(in direction: StreamDirection) -> Request? {
        guard !unanswered[direction]!.isEmpty else { return nil }
        return unanswered[direction]!.removeFirst()
    }

    private func requestBodyFraming(_ fields: [HeaderField]) -> BodyFraming {
        if isChunked(fields) {
            return .chunked
        }
        return contentLength(fields).map(BodyFraming.length) ?? BodyFraming.none
    }

    private func responseBodyFraming(_ fields: [HeaderField], status: Int, method: String?) -> BodyFraming {
        if status == 101 {
            let upgrade = fields.value(of: "upgrade")?.lowercased() ?? ""
            if upgrade.contains("websocket") {
                return .handOver(.dissected(.webSocket))
            }
            return .handOver(upgrade.contains("h2c") ? .dissected(.http2) : .fallback)
        }
        if method == "CONNECT", (200..<300).contains(status) {
            return .handOver(.fallback)
        }
        if method == "HEAD" || (100..<200).contains(status) || status == 204 || status == 304 {
            return BodyFraming.none
        }
        if isChunked(fields) {
            return .chunked
        }
        return contentLength(fields).map(BodyFraming.length) ?? .untilClose
    }

    private func isChunked(_ fields: [HeaderField]) -> Bool {
        fields.value(of: "transfer-encoding")?.split(separator: ",").last?.trimmingCharacters(in: .whitespaces).lowercased() == "chunked"
    }

    private func contentLength(_ fields: [HeaderField]) -> Int? {
        fields.value(of: "content-length").flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
    }

    private func advance(_ parser: inout Parser, pastBody count: Int, of remaining: Int, log: ConversationLog) {
        let left = remaining - count
        switch parser.state {
        case .body:
            parser.state = .body(remaining: left)
            if left == 0 {
                finishMessage(&parser, log: log)
            }
        case .chunkData:
            parser.state = left == 0 ? .chunkDataEnd : .chunkData(remaining: left)
        case .startLine, .headers, .chunkSize, .chunkDataEnd, .trailers, .untilClose, .lost:
            break
        }
    }

    private func finishMessage(_ parser: inout Parser, log: ConversationLog) {
        log.revise(parser.message!) {
            $0.settleBodyEncoding()
            $0.finish()
        }
        parser.message = nil
        parser.state = .startLine
    }

    private func loseSync(_ parser: inout Parser, in lane: LaneKey, log: ConversationLog) {
        if case .headers = parser.state {
            _ = openMessage(&parser, in: lane, log: log)
        }
        if let id = parser.message {
            log.revise(id) {
                $0.cut()
                $0.finish()
            }
        }
        parser = Parser()
        parser.state = .lost
    }
}
