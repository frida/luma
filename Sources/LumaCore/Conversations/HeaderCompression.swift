public struct HeaderField: Hashable, Sendable {
    public let name: String
    public let value: String
    public let decoding: Decoding

    public enum Decoding: Sendable {
        case complete
        case missingEntry
    }

    public init(name: String, value: String) {
        self.init(name: name, value: value, decoding: .complete)
    }

    private init(name: String, value: String, decoding: Decoding) {
        self.name = name
        self.value = value
        self.decoding = decoding
    }

    static let missingEntry = HeaderField(name: "unknown", value: "indexed before capture", decoding: .missingEntry)

    func withValue(_ value: String) -> HeaderField {
        HeaderField(name: name, value: value, decoding: decoding)
    }
}

enum HeaderDecodingError: Error {
    case malformed
    case unknownEntry
    case endOfInput
}

struct HeaderBlockReader {
    private let bytes: ArraySlice<UInt8>
    private var cursor: Int

    init(_ bytes: ArraySlice<UInt8>) {
        self.bytes = bytes
        cursor = bytes.startIndex
    }

    var isAtEnd: Bool {
        cursor == bytes.endIndex
    }

    var consumed: Int {
        cursor - bytes.startIndex
    }

    func peek() throws -> UInt8 {
        guard cursor < bytes.endIndex else { throw HeaderDecodingError.endOfInput }
        return bytes[cursor]
    }

    mutating func integer(prefix bits: Int) throws -> Int {
        let limit = (1 << bits) - 1
        var value = Int(try next()) & limit
        guard value == limit else { return value }
        var shift = 0
        while true {
            let byte = try next()
            value += Int(byte & 0x7f) << shift
            guard byte & 0x80 != 0 else { return value }
            shift += 7
            guard shift <= 56 else { throw HeaderDecodingError.malformed }
        }
    }

    mutating func string(prefix bits: Int) throws -> TableString {
        let isHuffman = try peek() & (1 << bits) != 0
        let count = try integer(prefix: bits)
        guard count <= bytes.endIndex - cursor else { throw HeaderDecodingError.endOfInput }
        let raw = bytes[cursor..<cursor + count]
        cursor += count
        guard isHuffman else { return TableString(raw) }
        guard let decoded = HuffmanCode.decode(raw) else { throw HeaderDecodingError.malformed }
        return TableString(decoded[...])
    }

    private mutating func next() throws -> UInt8 {
        let byte = try peek()
        cursor += 1
        return byte
    }
}

struct TableString {
    let text: String
    let octets: Int

    init(_ bytes: ArraySlice<UInt8>) {
        text = String(decoding: bytes, as: UTF8.self)
        octets = bytes.count
    }
}

struct DynamicHeaderTable {
    private var entries: [Entry] = []
    private var head = 0
    private var evicted = 0
    private(set) var size = 0
    private(set) var capacity: Int

    private struct Entry {
        let field: HeaderField
        let size: Int
    }

    init(capacity: Int) {
        self.capacity = capacity
    }

    var insertCount: Int {
        evicted + entries.count - head
    }

    func field(absolute index: Int) -> HeaderField? {
        guard index >= evicted, index < insertCount else { return nil }
        return entries[head + index - evicted].field
    }

    mutating func insert(_ field: HeaderField, octets: Int) {
        let entrySize = octets + 32
        size += entrySize
        entries.append(Entry(field: field, size: entrySize))
        evictToFit()
    }

    mutating func resize(to capacity: Int) {
        self.capacity = capacity
        evictToFit()
    }

    private mutating func evictToFit() {
        while size > capacity {
            size -= entries[head].size
            head += 1
            evicted += 1
        }
        if head > 64, head * 2 > entries.count {
            entries.removeFirst(head)
            head = 0
        }
    }
}
