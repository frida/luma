import Foundation

public struct TraceSample: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var address: AddressAnchor
    public var source: TraceSampleSource
    public var read: TraceSampleRead
    public var size: TraceSampleSize
    public var conditions: [TraceSampleCondition]
    public var label: String?

    public static let largestRead = 4096
    public static let mostConditions = 4

    public init(
        id: UUID = UUID(),
        address: AddressAnchor,
        source: TraceSampleSource,
        read: TraceSampleRead = .bytes,
        size: TraceSampleSize = .fixed(64),
        conditions: [TraceSampleCondition] = [],
        label: String? = nil
    ) {
        self.id = id
        self.address = address
        self.source = source
        self.read = read
        self.size = size
        self.conditions = conditions
        self.label = label
    }

    public var title: String {
        label ?? "\(read.title) at \(source.description)"
    }

    public var summary: String {
        traceSampleSummary(read: read, size: size, source: source, conditions: conditions)
    }

    public static func registers(forArchitecture arch: String) -> [String] {
        switch arch {
        case "arm64":
            return (0...28).map { "x\($0)" } + ["fp", "lr", "sp", "pc"]
        case "x64":
            return ["rax", "rbx", "rcx", "rdx", "rsi", "rdi", "rbp", "rsp"] + (8...15).map { "r\($0)" } + ["rip"]
        default:
            return []
        }
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case address
        case source
        case read
        case size
        case conditions
        case label
    }

    public init(from decoder: Decoder) throws {
        try decoder.refuseUnknownKeys(CodingKeys.self)
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        address = try c.decode(AddressAnchor.self, forKey: .address)
        source = try c.decode(TraceSampleSource.self, forKey: .source)
        read = try c.decode(TraceSampleRead.self, forKey: .read)
        size = try c.decode(TraceSampleSize.self, forKey: .size)
        conditions = try c.decode([TraceSampleCondition].self, forKey: .conditions)
        label = try c.decodeIfPresent(String.self, forKey: .label)
        guard conditions.count <= Self.mostConditions else {
            throw DecodingError.dataCorruptedError(
                forKey: .conditions, in: c, debugDescription: "a sample holds at most \(Self.mostConditions) conditions")
        }
    }

    var agentJSON: JSONObject {
        let length = size.agentJSON
        return [
            "id": id.uuidString,
            "address": address.toJSON(),
            "label": label ?? NSNull(),
            "title": title,
            "source": source.agentJSON,
            "read": read == .bytes ? ["type": "bytes", "size": length] : ["type": "cstring", "maxSize": length],
            "when": conditions.map(\.agentJSON),
        ]
    }
}

public struct TraceSampleSource: Codable, Equatable, Sendable {
    public var register: String
    public var offset: Int64
    public var indirection: TraceSampleIndirection

    public init(register: String, offset: Int64 = 0, indirection: TraceSampleIndirection = .direct) {
        self.register = register
        self.offset = offset
        self.indirection = indirection
    }

    public init?(parsing text: String) {
        var body = Substring(text.trimmingCharacters(in: .whitespaces).lowercased())
        let indirection: TraceSampleIndirection
        if body.hasPrefix("["), body.hasSuffix("]") {
            indirection = .pointer
            body = body.dropFirst().dropLast()
        } else {
            indirection = .direct
        }
        guard let sign = body.firstIndex(where: { $0 == "+" || $0 == "-" }) else {
            self.init(register: String(body), indirection: indirection)
            return
        }
        guard let magnitude = parseTraceNumber(String(body[body.index(after: sign)...])), magnitude <= UInt64(Int64.max) else { return nil }
        let offset = Int64(magnitude)
        self.init(register: String(body[..<sign]), offset: body[sign] == "-" ? -offset : offset, indirection: indirection)
    }

    public var description: String {
        let displacement: String
        if offset == 0 {
            displacement = ""
        } else {
            displacement = (offset < 0 ? "-" : "+") + "0x" + String(offset.magnitude, radix: 16)
        }
        let location = register + displacement
        switch indirection {
        case .direct: return location
        case .pointer: return "[\(location)]"
        }
    }

    private enum CodingKeys: String, CodingKey {
        case register
        case offset
        case indirection
    }

    public init(from decoder: Decoder) throws {
        try decoder.refuseUnknownKeys(CodingKeys.self)
        let c = try decoder.container(keyedBy: CodingKeys.self)
        register = try c.decode(String.self, forKey: .register)
        offset = try c.decode(Int64.self, forKey: .offset)
        indirection = try c.decode(TraceSampleIndirection.self, forKey: .indirection)
    }

    var agentJSON: JSONObject {
        ["register": register, "offset": offset, "indirect": indirection == .pointer]
    }
}

public enum TraceSampleIndirection: String, Codable, CaseIterable, Sendable {
    case direct
    case pointer

    public var title: String {
        switch self {
        case .direct: "Register + offset"
        case .pointer: "Pointer read from there"
        }
    }
}

public enum TraceSampleRead: String, Codable, CaseIterable, Sendable {
    case bytes
    case cString = "c_string"

    public var title: String {
        switch self {
        case .bytes: "Bytes"
        case .cString: "C string"
        }
    }
}

public enum TraceSampleSize: Codable, Equatable, Sendable {
    case fixed(Int)
    case register(String, scale: Int, max: Int)

    public var kind: Kind {
        switch self {
        case .fixed: .fixed
        case .register: .register
        }
    }

    public var maximum: Int {
        switch self {
        case .fixed(let size): size
        case .register(_, _, let max): max
        }
    }

    public var description: String {
        switch self {
        case .fixed(let size):
            return "\(size) bytes"
        case .register(let register, let scale, let max):
            let units = scale == 1 ? register : "\(register) × \(scale)"
            return "\(units) bytes, at most \(max)"
        }
    }

    public enum Kind: String, CaseIterable, Sendable {
        case fixed
        case register

        public var title: String {
            switch self {
            case .fixed: "Fixed"
            case .register: "From register"
            }
        }
    }

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case fixed
        case register
    }

    private enum RegisterKeys: String, CodingKey {
        case name
        case scale
        case max
    }

    public init(from decoder: Decoder) throws {
        let (c, kind) = try decoder.soleKey(CodingKeys.self, of: "a sample size")
        switch kind {
        case .fixed:
            self = .fixed(try c.decode(Int.self, forKey: .fixed))
        case .register:
            let register = try c.strictlyNested(RegisterKeys.self, forKey: .register)
            self = .register(
                try register.decode(String.self, forKey: .name), scale: try register.decode(Int.self, forKey: .scale),
                max: try register.decode(Int.self, forKey: .max))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .fixed(let size):
            try c.encode(size, forKey: .fixed)
        case .register(let name, let scale, let max):
            var register = c.nestedContainer(keyedBy: RegisterKeys.self, forKey: .register)
            try register.encode(name, forKey: .name)
            try register.encode(scale, forKey: .scale)
            try register.encode(max, forKey: .max)
        }
    }

    var agentJSON: Any {
        switch self {
        case .fixed(let size): size
        case .register(let name, let scale, let max): ["register": name, "scale": scale, "max": max] as JSONObject
        }
    }
}

public struct TraceSampleCondition: Codable, Equatable, Hashable, Sendable {
    public var register: String
    public var value: UInt64

    public init(register: String, value: UInt64) {
        self.register = register
        self.value = value
    }

    public var description: String {
        "\(register) = \(HexAddress.string(value))"
    }

    private enum CodingKeys: String, CodingKey {
        case register
        case value
    }

    public init(from decoder: Decoder) throws {
        try decoder.refuseUnknownKeys(CodingKeys.self)
        let c = try decoder.container(keyedBy: CodingKeys.self)
        register = try c.decode(String.self, forKey: .register)
        value = try HexAddress.decode(.value, from: c)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(register, forKey: .register)
        try c.encode(HexAddress.string(value), forKey: .value)
    }

    var agentJSON: JSONObject {
        ["register": register, "equals": HexAddress.string(value)]
    }
}

public struct TraceSampleProposal: Identifiable, Sendable {
    public let id = UUID()
    public let sample: TraceSample
    public let registers: [String]
}

public struct TraceSampleForm: Equatable, Sendable {
    public var label: String
    public var register: String
    public var offset: String
    public var indirection: TraceSampleIndirection
    public var read: TraceSampleRead
    public var sizeKind: TraceSampleSize.Kind
    public var size: String
    public var sizeRegister: String
    public var scale: String
    public var maximum: String
    public var conditions: [Condition]

    public struct Condition: Equatable, Identifiable, Sendable {
        public let id = UUID()
        public var register: String
        public var value: String

        public init(register: String, value: String) {
            self.register = register
            self.value = value
        }
    }

    public init(_ sample: TraceSample) {
        label = sample.label ?? ""
        register = sample.source.register
        offset = sample.source.offset == 0 ? "0" : TraceSampleSource(register: "", offset: sample.source.offset).description
        indirection = sample.source.indirection
        read = sample.read
        sizeKind = sample.size.kind
        switch sample.size {
        case .fixed(let fixed):
            size = String(fixed)
            sizeRegister = sample.source.register
            scale = "1"
            maximum = String(TraceSample.largestRead)
        case .register(let register, let scale, let max):
            size = String(max)
            sizeRegister = register
            self.scale = String(scale)
            maximum = String(max)
        }
        conditions = sample.conditions.map { Condition(register: $0.register, value: HexAddress.string($0.value)) }
    }

    public var canAddCondition: Bool {
        conditions.count < TraceSample.mostConditions
    }

    public func sample(replacing original: TraceSample) -> TraceSample? {
        guard let offset = parseTraceOffset(offset), let size = parsedSize else { return nil }
        let conditions = conditions.compactMap { condition in
            parseTraceNumber(condition.value).map { TraceSampleCondition(register: condition.register, value: $0) }
        }
        guard conditions.count == self.conditions.count else { return nil }
        let trimmedLabel = label.trimmingCharacters(in: .whitespaces)
        var sample = original
        sample.source = TraceSampleSource(register: register, offset: offset, indirection: indirection)
        sample.read = read
        sample.size = size
        sample.conditions = conditions
        sample.label = trimmedLabel.isEmpty ? nil : trimmedLabel
        return sample
    }

    private var parsedSize: TraceSampleSize? {
        let readable = 1...TraceSample.largestRead
        switch sizeKind {
        case .fixed:
            guard let size = parseTraceNumber(size).map(Int.init), readable.contains(size) else { return nil }
            return .fixed(size)
        case .register:
            guard let scale = parseTraceNumber(scale).map(Int.init), scale >= 1, scale <= TraceSample.largestRead,
                let max = parseTraceNumber(maximum).map(Int.init), readable.contains(max)
            else { return nil }
            return .register(sizeRegister, scale: scale, max: max)
        }
    }
}

public struct TraceSampleDefinition: Codable, Sendable {
    public let id: UInt32
    public let sample: UUID?
    public let label: String?
    public let site: TraceSampleSite
    public let source: TraceSampleSource
    public let read: TraceSampleRead
    public let size: TraceSampleSize
    public let conditions: [TraceSampleCondition]

    public var title: String {
        label ?? "\(read.title) at \(source.description)"
    }

    public var summary: String {
        traceSampleSummary(read: read, size: size, source: source, conditions: conditions)
    }

    public var instructionAddress: UInt64? {
        guard case .instruction(let address) = site else { return nil }
        return address
    }
}

public enum TraceSampleSite: Codable, Equatable, Sendable {
    case instruction(UInt64)
    case syscalls

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case instruction
        case syscalls
    }

    public init(from decoder: Decoder) throws {
        let (c, kind) = try decoder.soleKey(CodingKeys.self, of: "a sample site")
        switch kind {
        case .instruction: self = .instruction(try HexAddress.decode(.instruction, from: c))
        case .syscalls: self = .syscalls
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .instruction(let address): try c.encode(HexAddress.string(address), forKey: .instruction)
        case .syscalls: try c.encode(true, forKey: .syscalls)
        }
    }
}

public struct TraceSampleHit: Sendable {
    public let entryIndex: Int
    public let definition: TraceSampleDefinition
    public let address: UInt64
    public let status: TraceSampleStatus
    public let data: Data

    public var text: String? {
        guard definition.read == .cString, status.hasData else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    public var preview: String {
        let shown: String
        switch status {
        case .fault, .pointerFault:
            return "\(status.title) at \(HexAddress.string(address))"
        case .complete, .truncated:
            if let text {
                shown = quotedTraceText(text, limit: Self.previewCharacters)
            } else {
                shown = hexPreview(data, count: Self.previewBytes)
            }
        }
        return status == .complete ? shown : "\(shown) (\(status.title.lowercased()))"
    }

    public var details: String {
        var lines = ["entry \(entryIndex) · \(HexAddress.string(address)) · \(status.title.lowercased()) · \(data.count) bytes"]
        if let text {
            lines.append(quotedTraceText(text, limit: nil))
        } else if !data.isEmpty {
            lines.append(hexDump(data, baseAddress: address))
        }
        return lines.joined(separator: "\n")
    }

    private static let previewCharacters = 32
    private static let previewBytes = 8
}

public enum TraceSampleStatus: UInt32, Sendable {
    case complete
    case truncated
    case fault
    case pointerFault

    public var title: String {
        switch self {
        case .complete: "Complete"
        case .truncated: "Truncated"
        case .fault: "Fault"
        case .pointerFault: "Pointer fault"
        }
    }

    public var toolName: String {
        switch self {
        case .complete: "complete"
        case .truncated: "truncated"
        case .fault: "fault"
        case .pointerFault: "pointer_fault"
        }
    }

    var hasData: Bool {
        self == .complete || self == .truncated
    }
}

public struct TraceSampleMarks: Sendable {
    public static let empty = TraceSampleMarks(hits: [], scope: .call)

    private let hitsByInstruction: [UInt64: [TraceSampleHit]]
    private let scope: Scope

    public enum Scope: Sendable {
        case call
        case block

        var title: String {
            switch self {
            case .call: "call"
            case .block: "block"
            }
        }
    }

    public init(hits: [TraceSampleHit], scope: Scope) {
        let instructionHits = hits.filter { $0.definition.instructionAddress != nil }
        hitsByInstruction = Dictionary(grouping: instructionHits) { $0.definition.instructionAddress! }
        self.scope = scope
    }

    public var isEmpty: Bool {
        hitsByInstruction.isEmpty
    }

    public var instructions: [UInt64] {
        hitsByInstruction.keys.sorted()
    }

    public func hits(at instruction: UInt64) -> [TraceSampleHit] {
        hitsByInstruction[instruction] ?? []
    }

    public func marker(at instruction: UInt64) -> String? {
        guard let hits = hitsByInstruction[instruction], let last = hits.last else { return nil }
        let count = hits.count > 1 ? " ×\(hits.count)" : ""
        return "\u{25C6} \(last.preview)\(count)"
    }

    public func details(at instruction: UInt64) -> String? {
        guard let hits = hitsByInstruction[instruction] else { return nil }
        let bySample = Dictionary(grouping: hits, by: \.definition.id)
        return bySample.keys.sorted().map { id in
            let sampleHits = bySample[id]!
            let definition = sampleHits[0].definition
            let count = sampleHits.count == 1 ? "1 hit" : "\(sampleHits.count) hits"
            var lines = ["\(definition.title) · \(definition.summary) · \(count) in this \(scope.title)"]
            for (number, hit) in sampleHits.prefix(Self.detailedHits).enumerated() {
                lines.append("#\(number + 1)  \(hit.details)")
            }
            if sampleHits.count > Self.detailedHits {
                lines.append("\(sampleHits.count - Self.detailedHits) more not shown")
            }
            return lines.joined(separator: "\n")
        }.joined(separator: "\n\n")
    }

    private static let detailedHits = 16
}

private func traceSampleSummary(
    read: TraceSampleRead, size: TraceSampleSize, source: TraceSampleSource, conditions: [TraceSampleCondition]
) -> String {
    let what = read == .bytes ? size.description : "C string, \(size.description)"
    let when = conditions.isEmpty ? "" : " when " + conditions.map(\.description).joined(separator: ", ")
    return "\(what) at \(source.description)\(when)"
}

private func quotedTraceText(_ text: String, limit: Int?) -> String {
    let escaped = text.unicodeScalars.map { scalar -> String in
        switch scalar {
        case "\n": "\\n"
        case "\r": "\\r"
        case "\t": "\\t"
        case "\"": "\\\""
        case "\\": "\\\\"
        default: scalar.properties.generalCategory == .control ? String(format: "\\x%02x", scalar.value) : String(scalar)
        }
    }.joined()
    guard let limit, escaped.count > limit else { return "\"\(escaped)\"" }
    return "\"\(escaped.prefix(limit))\u{2026}\""
}

func parseTraceNumber(_ text: String) -> UInt64? {
    let text = text.trimmingCharacters(in: .whitespaces).lowercased()
    return text.hasPrefix("0x") ? UInt64(text.dropFirst(2), radix: 16) : UInt64(text)
}

private func parseTraceOffset(_ text: String) -> Int64? {
    let text = text.trimmingCharacters(in: .whitespaces)
    let negative = text.hasPrefix("-")
    let magnitudeText = negative || text.hasPrefix("+") ? String(text.dropFirst()) : text
    guard let magnitude = parseTraceNumber(magnitudeText), magnitude <= UInt64(Int64.max) else { return nil }
    return negative ? -Int64(magnitude) : Int64(magnitude)
}
