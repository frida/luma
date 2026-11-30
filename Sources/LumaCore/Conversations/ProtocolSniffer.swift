enum ProtocolSniffer {
    static func sniff(_ bytes: ArraySlice<UInt8>, at position: Int, in lane: LaneKey, opposite: LaneMode?) -> LaneMode {
        guard lane.channel == nil else { return .fallback }
        if position == 0, startsHTTP2Preface(bytes) {
            return .dissected(.http2)
        }
        if opposite == .dissected(.http2), position == 0, startsHTTP2Settings(bytes) {
            return .dissected(.http2)
        }
        if startsHTTP1Message(bytes) {
            return .dissected(.http1)
        }
        return .fallback
    }

    static let http2Preface = Array("PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n".utf8)

    private static func startsHTTP2Preface(_ bytes: ArraySlice<UInt8>) -> Bool {
        let shown = min(bytes.count, http2Preface.count)
        return shown >= 16 && bytes.prefix(shown).elementsEqual(http2Preface.prefix(shown))
    }

    private static func startsHTTP2Settings(_ bytes: ArraySlice<UInt8>) -> Bool {
        guard bytes.count >= 9 else { return false }
        let header = Array(bytes.prefix(9))
        let length = Int(header[0]) << 16 | Int(header[1]) << 8 | Int(header[2])
        return header[3] == 0x04 && header[4] == 0 && header[5...8].allSatisfy { $0 == 0 } && length % 6 == 0
    }

    private static func startsHTTP1Message(_ bytes: ArraySlice<UInt8>) -> Bool {
        guard let end = bytes.prefix(maxStartLine).firstIndex(of: 0x0d), bytes.index(after: end) < bytes.endIndex,
            bytes[bytes.index(after: end)] == 0x0a
        else { return false }
        return HTTP1StartLine(bytes[..<end]) != nil
    }

    static let maxStartLine = 8192
}
