struct QPACKDecoder {
    private var table: DynamicHeaderTable
    var maxTableCapacity: Int?

    init(capacity: Int = 0) {
        table = DynamicHeaderTable(capacity: capacity)
    }

    var insertCount: Int {
        table.insertCount
    }

    mutating func takeEncoderInstructions(_ pending: inout [UInt8]) throws {
        var reader = HeaderBlockReader(pending[...])
        var consumed = 0
        do {
            while !reader.isAtEnd {
                try takeEncoderInstruction(from: &reader)
                consumed = reader.consumed
            }
        } catch HeaderDecodingError.endOfInput {
        }
        pending.removeFirst(consumed)
    }

    func requiredInsertCount(of section: ArraySlice<UInt8>) throws -> Int? {
        var reader = HeaderBlockReader(section)
        let encoded = try reader.integer(prefix: 8)
        guard encoded != 0 else { return 0 }
        guard let maxTableCapacity else { return nil }
        let maxEntries = maxTableCapacity / 32
        let fullRange = 2 * maxEntries
        guard encoded <= fullRange else { throw HeaderDecodingError.malformed }
        let maxValue = table.insertCount + maxEntries
        var required = maxValue / fullRange * fullRange + encoded - 1
        if required > maxValue {
            guard required > fullRange else { throw HeaderDecodingError.malformed }
            required -= fullRange
        }
        guard required != 0 else { throw HeaderDecodingError.malformed }
        return required
    }

    func decode(_ section: ArraySlice<UInt8>, requiredInsertCount required: Int) throws -> [HeaderField] {
        var reader = HeaderBlockReader(section)
        _ = try reader.integer(prefix: 8)
        let isNegative = try reader.peek() & 0x80 != 0
        let delta = try reader.integer(prefix: 7)
        guard !isNegative || delta < required else { throw HeaderDecodingError.malformed }
        let base = isNegative ? required - delta - 1 : required + delta
        var fields: [HeaderField] = []
        while !reader.isAtEnd {
            let first = try reader.peek()
            if first & 0x80 != 0 {
                let isStatic = first & 0x40 != 0
                let index = try reader.integer(prefix: 6)
                fields.append(try field(at: index, isStatic: isStatic, base: base))
            } else if first & 0x40 != 0 {
                let isStatic = first & 0x10 != 0
                let name = try field(at: try reader.integer(prefix: 4), isStatic: isStatic, base: base).name
                fields.append(HeaderField(name: name, value: try reader.string(prefix: 7).text))
            } else if first & 0x20 != 0 {
                let name = try reader.string(prefix: 3).text
                fields.append(HeaderField(name: name, value: try reader.string(prefix: 7).text))
            } else if first & 0x10 != 0 {
                fields.append(try table.field(absolute: base + (try reader.integer(prefix: 4))))
            } else {
                let name = try table.field(absolute: base + (try reader.integer(prefix: 3))).name
                fields.append(HeaderField(name: name, value: try reader.string(prefix: 7).text))
            }
        }
        return fields
    }

    private mutating func takeEncoderInstruction(from reader: inout HeaderBlockReader) throws {
        let first = try reader.peek()
        if first & 0x80 != 0 {
            let isStatic = first & 0x40 != 0
            let index = try reader.integer(prefix: 6)
            let name = try (isStatic ? staticField(at: index) : table.field(absolute: table.insertCount - 1 - index)).name
            let value = try reader.string(prefix: 7)
            table.insert(name: TableString(name), value: value)
        } else if first & 0x40 != 0 {
            let name = try reader.string(prefix: 5)
            let value = try reader.string(prefix: 7)
            table.insert(name: name, value: value)
        } else if first & 0x20 != 0 {
            table.resize(to: try reader.integer(prefix: 5))
        } else {
            let duplicated = try table.field(absolute: table.insertCount - 1 - (try reader.integer(prefix: 5)))
            table.insert(name: TableString(duplicated.name), value: TableString(duplicated.value))
        }
    }

    private func field(at index: Int, isStatic: Bool, base: Int) throws -> HeaderField {
        try isStatic ? staticField(at: index) : table.field(absolute: base - 1 - index)
    }

    private func staticField(at index: Int) throws -> HeaderField {
        guard index < Self.staticTable.count else { throw HeaderDecodingError.malformed }
        return Self.staticTable[index]
    }

    private static let staticTable: [HeaderField] = [
        HeaderField(name: ":authority", value: ""),
        HeaderField(name: ":path", value: "/"),
        HeaderField(name: "age", value: "0"),
        HeaderField(name: "content-disposition", value: ""),
        HeaderField(name: "content-length", value: "0"),
        HeaderField(name: "cookie", value: ""),
        HeaderField(name: "date", value: ""),
        HeaderField(name: "etag", value: ""),
        HeaderField(name: "if-modified-since", value: ""),
        HeaderField(name: "if-none-match", value: ""),
        HeaderField(name: "last-modified", value: ""),
        HeaderField(name: "link", value: ""),
        HeaderField(name: "location", value: ""),
        HeaderField(name: "referer", value: ""),
        HeaderField(name: "set-cookie", value: ""),
        HeaderField(name: ":method", value: "CONNECT"),
        HeaderField(name: ":method", value: "DELETE"),
        HeaderField(name: ":method", value: "GET"),
        HeaderField(name: ":method", value: "HEAD"),
        HeaderField(name: ":method", value: "OPTIONS"),
        HeaderField(name: ":method", value: "POST"),
        HeaderField(name: ":method", value: "PUT"),
        HeaderField(name: ":scheme", value: "http"),
        HeaderField(name: ":scheme", value: "https"),
        HeaderField(name: ":status", value: "103"),
        HeaderField(name: ":status", value: "200"),
        HeaderField(name: ":status", value: "304"),
        HeaderField(name: ":status", value: "404"),
        HeaderField(name: ":status", value: "503"),
        HeaderField(name: "accept", value: "*/*"),
        HeaderField(name: "accept", value: "application/dns-message"),
        HeaderField(name: "accept-encoding", value: "gzip, deflate, br"),
        HeaderField(name: "accept-ranges", value: "bytes"),
        HeaderField(name: "access-control-allow-headers", value: "cache-control"),
        HeaderField(name: "access-control-allow-headers", value: "content-type"),
        HeaderField(name: "access-control-allow-origin", value: "*"),
        HeaderField(name: "cache-control", value: "max-age=0"),
        HeaderField(name: "cache-control", value: "max-age=2592000"),
        HeaderField(name: "cache-control", value: "max-age=604800"),
        HeaderField(name: "cache-control", value: "no-cache"),
        HeaderField(name: "cache-control", value: "no-store"),
        HeaderField(name: "cache-control", value: "public, max-age=31536000"),
        HeaderField(name: "content-encoding", value: "br"),
        HeaderField(name: "content-encoding", value: "gzip"),
        HeaderField(name: "content-type", value: "application/dns-message"),
        HeaderField(name: "content-type", value: "application/javascript"),
        HeaderField(name: "content-type", value: "application/json"),
        HeaderField(name: "content-type", value: "application/x-www-form-urlencoded"),
        HeaderField(name: "content-type", value: "image/gif"),
        HeaderField(name: "content-type", value: "image/jpeg"),
        HeaderField(name: "content-type", value: "image/png"),
        HeaderField(name: "content-type", value: "text/css"),
        HeaderField(name: "content-type", value: "text/html; charset=utf-8"),
        HeaderField(name: "content-type", value: "text/plain"),
        HeaderField(name: "content-type", value: "text/plain;charset=utf-8"),
        HeaderField(name: "range", value: "bytes=0-"),
        HeaderField(name: "strict-transport-security", value: "max-age=31536000"),
        HeaderField(name: "strict-transport-security", value: "max-age=31536000; includesubdomains"),
        HeaderField(name: "strict-transport-security", value: "max-age=31536000; includesubdomains; preload"),
        HeaderField(name: "vary", value: "accept-encoding"),
        HeaderField(name: "vary", value: "origin"),
        HeaderField(name: "x-content-type-options", value: "nosniff"),
        HeaderField(name: "x-xss-protection", value: "1; mode=block"),
        HeaderField(name: ":status", value: "100"),
        HeaderField(name: ":status", value: "204"),
        HeaderField(name: ":status", value: "206"),
        HeaderField(name: ":status", value: "302"),
        HeaderField(name: ":status", value: "400"),
        HeaderField(name: ":status", value: "403"),
        HeaderField(name: ":status", value: "421"),
        HeaderField(name: ":status", value: "425"),
        HeaderField(name: ":status", value: "500"),
        HeaderField(name: "accept-language", value: ""),
        HeaderField(name: "access-control-allow-credentials", value: "FALSE"),
        HeaderField(name: "access-control-allow-credentials", value: "TRUE"),
        HeaderField(name: "access-control-allow-headers", value: "*"),
        HeaderField(name: "access-control-allow-methods", value: "get"),
        HeaderField(name: "access-control-allow-methods", value: "get, post, options"),
        HeaderField(name: "access-control-allow-methods", value: "options"),
        HeaderField(name: "access-control-expose-headers", value: "content-length"),
        HeaderField(name: "access-control-request-headers", value: "content-type"),
        HeaderField(name: "access-control-request-method", value: "get"),
        HeaderField(name: "access-control-request-method", value: "post"),
        HeaderField(name: "alt-svc", value: "clear"),
        HeaderField(name: "authorization", value: ""),
        HeaderField(name: "content-security-policy", value: "script-src 'none'; object-src 'none'; base-uri 'none'"),
        HeaderField(name: "early-data", value: "1"),
        HeaderField(name: "expect-ct", value: ""),
        HeaderField(name: "forwarded", value: ""),
        HeaderField(name: "if-range", value: ""),
        HeaderField(name: "origin", value: ""),
        HeaderField(name: "purpose", value: "prefetch"),
        HeaderField(name: "server", value: ""),
        HeaderField(name: "timing-allow-origin", value: "*"),
        HeaderField(name: "upgrade-insecure-requests", value: "1"),
        HeaderField(name: "user-agent", value: ""),
        HeaderField(name: "x-forwarded-for", value: ""),
        HeaderField(name: "x-frame-options", value: "deny"),
        HeaderField(name: "x-frame-options", value: "sameorigin"),
    ]
}
