enum HTTP1StartLine {
    case request(method: String, target: String)
    case status(code: Int, reason: String)

    init?(_ line: ArraySlice<UInt8>) {
        let parts = line.split(separator: 0x20, maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count >= 2 else { return nil }
        if Self.isVersion(parts[0]) {
            guard parts[1].count == 3, parts[1].allSatisfy({ (0x30...0x39).contains($0) }) else { return nil }
            self = .status(
                code: Int(String(decoding: parts[1], as: UTF8.self))!,
                reason: parts.count == 3 ? String(decoding: parts[2], as: UTF8.self) : "")
        } else {
            guard parts.count == 3, (1...20).contains(parts[0].count), parts[0].allSatisfy(Self.isMethodByte), !parts[1].isEmpty,
                Self.isVersion(parts[2])
            else { return nil }
            self = .request(method: String(decoding: parts[0], as: UTF8.self), target: String(decoding: parts[1], as: UTF8.self))
        }
    }

    private static func isVersion(_ bytes: ArraySlice<UInt8>) -> Bool {
        bytes.elementsEqual(http11) || bytes.elementsEqual(http10)
    }

    private static func isMethodByte(_ byte: UInt8) -> Bool {
        (0x41...0x5a).contains(byte) || byte == 0x2d || byte == 0x5f
    }

    private static let http11 = Array("HTTP/1.1".utf8)
    private static let http10 = Array("HTTP/1.0".utf8)
}
