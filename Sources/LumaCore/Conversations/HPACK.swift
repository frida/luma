struct HPACKDecoder {
    private var table: DynamicHeaderTable

    init(capacity: Int = 4096) {
        table = DynamicHeaderTable(capacity: capacity)
    }

    var tableSize: Int {
        table.size
    }

    mutating func decode(_ block: ArraySlice<UInt8>) throws -> [HeaderField] {
        var reader = HeaderBlockReader(block)
        var fields: [HeaderField] = []
        while !reader.isAtEnd {
            let first = try reader.peek()
            if first & 0x80 != 0 {
                fields.append(try field(at: try reader.integer(prefix: 7)))
            } else if first & 0x40 != 0 {
                let name = try name(from: &reader, prefix: 6)
                let value = try reader.string(prefix: 7)
                table.insert(name: name, value: value)
                fields.append(HeaderField(name: name.text, value: value.text))
            } else if first & 0x20 != 0 {
                table.resize(to: try reader.integer(prefix: 5))
            } else {
                let name = try name(from: &reader, prefix: 4)
                fields.append(HeaderField(name: name.text, value: try reader.string(prefix: 7).text))
            }
        }
        return fields
    }

    private func name(from reader: inout HeaderBlockReader, prefix bits: Int) throws -> TableString {
        let index = try reader.integer(prefix: bits)
        guard index != 0 else { return try reader.string(prefix: 7) }
        return TableString(try field(at: index).name)
    }

    private func field(at index: Int) throws -> HeaderField {
        guard index != 0 else { throw HeaderDecodingError.malformed }
        if index <= Self.staticTable.count {
            return Self.staticTable[index - 1]
        }
        return try table.field(absolute: table.insertCount - (index - Self.staticTable.count))
    }

    private static let staticTable: [HeaderField] = [
        HeaderField(name: ":authority", value: ""),
        HeaderField(name: ":method", value: "GET"),
        HeaderField(name: ":method", value: "POST"),
        HeaderField(name: ":path", value: "/"),
        HeaderField(name: ":path", value: "/index.html"),
        HeaderField(name: ":scheme", value: "http"),
        HeaderField(name: ":scheme", value: "https"),
        HeaderField(name: ":status", value: "200"),
        HeaderField(name: ":status", value: "204"),
        HeaderField(name: ":status", value: "206"),
        HeaderField(name: ":status", value: "304"),
        HeaderField(name: ":status", value: "400"),
        HeaderField(name: ":status", value: "404"),
        HeaderField(name: ":status", value: "500"),
        HeaderField(name: "accept-charset", value: ""),
        HeaderField(name: "accept-encoding", value: "gzip, deflate"),
        HeaderField(name: "accept-language", value: ""),
        HeaderField(name: "accept-ranges", value: ""),
        HeaderField(name: "accept", value: ""),
        HeaderField(name: "access-control-allow-origin", value: ""),
        HeaderField(name: "age", value: ""),
        HeaderField(name: "allow", value: ""),
        HeaderField(name: "authorization", value: ""),
        HeaderField(name: "cache-control", value: ""),
        HeaderField(name: "content-disposition", value: ""),
        HeaderField(name: "content-encoding", value: ""),
        HeaderField(name: "content-language", value: ""),
        HeaderField(name: "content-length", value: ""),
        HeaderField(name: "content-location", value: ""),
        HeaderField(name: "content-range", value: ""),
        HeaderField(name: "content-type", value: ""),
        HeaderField(name: "cookie", value: ""),
        HeaderField(name: "date", value: ""),
        HeaderField(name: "etag", value: ""),
        HeaderField(name: "expect", value: ""),
        HeaderField(name: "expires", value: ""),
        HeaderField(name: "from", value: ""),
        HeaderField(name: "host", value: ""),
        HeaderField(name: "if-match", value: ""),
        HeaderField(name: "if-modified-since", value: ""),
        HeaderField(name: "if-none-match", value: ""),
        HeaderField(name: "if-range", value: ""),
        HeaderField(name: "if-unmodified-since", value: ""),
        HeaderField(name: "last-modified", value: ""),
        HeaderField(name: "link", value: ""),
        HeaderField(name: "location", value: ""),
        HeaderField(name: "max-forwards", value: ""),
        HeaderField(name: "proxy-authenticate", value: ""),
        HeaderField(name: "proxy-authorization", value: ""),
        HeaderField(name: "range", value: ""),
        HeaderField(name: "referer", value: ""),
        HeaderField(name: "refresh", value: ""),
        HeaderField(name: "retry-after", value: ""),
        HeaderField(name: "server", value: ""),
        HeaderField(name: "set-cookie", value: ""),
        HeaderField(name: "strict-transport-security", value: ""),
        HeaderField(name: "transfer-encoding", value: ""),
        HeaderField(name: "user-agent", value: ""),
        HeaderField(name: "vary", value: ""),
        HeaderField(name: "via", value: ""),
        HeaderField(name: "www-authenticate", value: ""),
    ]
}
