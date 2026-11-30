import Foundation

@MainActor
struct HTTPExchanges {
    let streamProtocol: StreamProtocol
    var clientDirection: StreamDirection?
    private var exchanges: [Int: Exchange] = [:]

    private struct Exchange {
        var request: ProtocolMessage.ID?
        var response: ProtocolMessage.ID?
        var open: [StreamDirection: ProtocolMessage.ID] = [:]
    }

    init(streamProtocol: StreamProtocol) {
        self.streamProtocol = streamProtocol
    }

    mutating func headers(
        _ fields: [HeaderField], on stream: Int, in lane: LaneKey, provenance: Provenance, log: ConversationLog
    ) -> ProtocolMessage.ID {
        var exchange = exchanges[stream] ?? Exchange()
        defer { exchanges[stream] = exchange }
        if let status = fields.value(of: ":status").flatMap(Int.init) {
            if (100..<200).contains(status) {
                let id = log.beginMessage(
                    .response, headline: Self.headline(status: status), in: lane, protocol: streamProtocol, provenance: provenance)
                log.revise(id) {
                    $0.fields = Self.shownFields(fields)
                    $0.finish()
                }
                return id
            }
            if let response = exchange.response {
                appendTrailers(fields, to: response, provenance: provenance, log: log)
                return response
            }
            let id = begin(.response, headline: Self.headline(status: status), fields: fields, in: lane, provenance: provenance, log: log)
            exchange.response = id
            if let request = exchange.request {
                log.pair(request, with: id)
            }
            exchange.open[lane.direction] = id
            return id
        }
        if let request = exchange.request {
            appendTrailers(fields, to: request, provenance: provenance, log: log)
            return request
        }
        let id = begin(.request, headline: Self.headline(request: fields), fields: fields, in: lane, provenance: provenance, log: log)
        exchange.request = id
        exchange.open[lane.direction] = id
        return id
    }

    mutating func promise(_ fields: [HeaderField], on stream: Int, in lane: LaneKey, provenance: Provenance, log: ConversationLog) {
        let id = begin(
            .request, headline: Self.headline(request: fields) + " (pushed)", fields: fields, in: lane, provenance: provenance, log: log)
        log.revise(id) { $0.finish() }
        exchanges[stream] = Exchange(request: id)
    }

    mutating func undecodableHeaders(on stream: Int, in lane: LaneKey, provenance: Provenance, log: ConversationLog) {
        var exchange = exchanges[stream] ?? Exchange()
        defer { exchanges[stream] = exchange }
        let isRequest = clientDirection.map { lane.direction == $0 } ?? (exchange.request == nil)
        let kind: ProtocolMessage.Kind = isRequest ? .request : .response
        let id = log.beginMessage(kind, headline: "Headers on stream \(stream)", in: lane, protocol: streamProtocol, provenance: provenance)
        log.revise(id) { $0.cut() }
        if kind == .request {
            exchange.request = id
        } else {
            exchange.response = id
            if let request = exchange.request {
                log.pair(request, with: id)
            }
        }
        exchange.open[lane.direction] = id
    }

    mutating func message(receiving stream: Int, in lane: LaneKey, provenance: Provenance, log: ConversationLog) -> ProtocolMessage.ID {
        if let id = exchanges[stream]?.open[lane.direction] {
            log.revise(id, adding: provenance)
            return id
        }
        let id = log.beginMessage(
            .notification, headline: "Data on stream \(stream)", in: lane, protocol: streamProtocol, provenance: provenance)
        exchanges[stream, default: Exchange()].open[lane.direction] = id
        return id
    }

    func isOpen(_ stream: Int) -> Bool {
        exchanges[stream].map { !$0.open.isEmpty } ?? false
    }

    mutating func endStream(_ stream: Int, in direction: StreamDirection, log: ConversationLog) {
        guard let id = exchanges[stream]?.open.removeValue(forKey: direction) else { return }
        log.revise(id) {
            $0.settleBodyEncoding()
            $0.finish()
        }
    }

    mutating func reset(_ stream: Int, log: ConversationLog) {
        guard let exchange = exchanges.removeValue(forKey: stream) else { return }
        for id in exchange.open.values {
            log.revise(id) { $0.abandon() }
        }
    }

    func lose(_ count: Int, on stream: Int, in direction: StreamDirection, log: ConversationLog) {
        guard let id = exchanges[stream]?.open[direction] else { return }
        log.revise(id) { $0.loseBody(count) }
    }

    func damage(in direction: StreamDirection, log: ConversationLog) {
        for exchange in exchanges.values {
            guard let id = exchange.open[direction] else { continue }
            log.revise(id) { $0.cut() }
        }
    }

    mutating func end(_ direction: StreamDirection, as ending: Ending, log: ConversationLog) {
        for stream in exchanges.keys {
            guard let id = exchanges[stream]!.open.removeValue(forKey: direction) else { continue }
            switch ending {
            case .abandoned:
                log.revise(id) { $0.abandon() }
            case .finished:
                log.revise(id) {
                    $0.settleBodyEncoding()
                    $0.finish()
                }
            }
        }
    }

    enum Ending {
        case abandoned
        case finished
    }

    func openMessage(on stream: Int, in direction: StreamDirection) -> ProtocolMessage.ID? {
        exchanges[stream]?.open[direction]
    }

    private func begin(
        _ kind: ProtocolMessage.Kind, headline: String, fields: [HeaderField], in lane: LaneKey, provenance: Provenance,
        log: ConversationLog
    ) -> ProtocolMessage.ID {
        let id = log.beginMessage(kind, headline: headline, in: lane, protocol: streamProtocol, provenance: provenance)
        log.revise(id) {
            $0.fields = Self.shownFields(fields)
            $0.describeBody(contentType: fields.value(of: "content-type"), contentEncoding: fields.value(of: "content-encoding"))
        }
        return id
    }

    private func appendTrailers(_ fields: [HeaderField], to id: ProtocolMessage.ID, provenance: Provenance, log: ConversationLog) {
        log.revise(id, adding: provenance)
        log.revise(id) { $0.fields += fields }
    }

    private static func shownFields(_ fields: [HeaderField]) -> [HeaderField] {
        fields.filter { !headlinePseudoHeaders.contains($0.name) }
    }

    private static let headlinePseudoHeaders: Set<String> = [":method", ":path", ":status"]

    private static func headline(request fields: [HeaderField]) -> String {
        let method = fields.value(of: ":method") ?? "?"
        let target = method == "CONNECT" ? fields.value(of: ":authority") : fields.value(of: ":path")
        return target.map { "\(method) \($0)" } ?? method
    }

    static func headline(status: Int) -> String {
        reasonPhrases[status].map { "\(status) \($0)" } ?? "\(status)"
    }

    private static let reasonPhrases: [Int: String] = [
        100: "Continue", 101: "Switching Protocols", 103: "Early Hints",
        200: "OK", 201: "Created", 202: "Accepted", 203: "Non-Authoritative Information", 204: "No Content", 205: "Reset Content",
        206: "Partial Content",
        300: "Multiple Choices", 301: "Moved Permanently", 302: "Found", 303: "See Other", 304: "Not Modified", 307: "Temporary Redirect",
        308: "Permanent Redirect",
        400: "Bad Request", 401: "Unauthorized", 402: "Payment Required", 403: "Forbidden", 404: "Not Found", 405: "Method Not Allowed",
        406: "Not Acceptable", 407: "Proxy Authentication Required", 408: "Request Timeout", 409: "Conflict", 410: "Gone",
        411: "Length Required", 412: "Precondition Failed", 413: "Content Too Large", 414: "URI Too Long", 415: "Unsupported Media Type",
        416: "Range Not Satisfiable", 417: "Expectation Failed", 421: "Misdirected Request", 422: "Unprocessable Content",
        425: "Too Early", 426: "Upgrade Required", 428: "Precondition Required", 429: "Too Many Requests",
        431: "Request Header Fields Too Large", 451: "Unavailable For Legal Reasons",
        500: "Internal Server Error", 501: "Not Implemented", 502: "Bad Gateway", 503: "Service Unavailable", 504: "Gateway Timeout",
        505: "HTTP Version Not Supported",
    ]
}
