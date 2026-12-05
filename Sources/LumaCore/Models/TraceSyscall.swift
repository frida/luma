import Foundation

public struct TraceSyscall: Sendable {
    public let entryIndex: Int
    public let instruction: UInt64
    public let name: String
    public let form: Form
    public let arguments: [TraceSyscallArgument]
    public let result: TraceSyscallResult?

    public enum Form: String, Sendable {
        case direct
        case indirect
    }

    public var call: String {
        guard !arguments.isEmpty else { return name }
        var shown: [String] = []
        var nextIndex = 0
        for argument in arguments {
            if argument.index > nextIndex {
                shown.append("\u{2026}")
            }
            shown.append(argument.text)
            nextIndex = argument.index + 1
        }
        return "\(name)(\(shown.joined(separator: ", ")))"
    }

    public var summary: String {
        result.map { "\(call) \u{2192} \($0.description)" } ?? call
    }

    public var details: String {
        var facts = ["entry \(entryIndex)", HexAddress.string(instruction)]
        if form == .indirect {
            facts.append("through syscall(2)")
        }
        if result == nil {
            facts.append("did not return in the trace")
        }
        return facts.joined(separator: " \u{00B7} ") + "\n" + summary
    }
}

public struct TraceSyscallArgument: Sendable {
    public let index: Int
    public let name: String?
    public let text: String
    public let value: UInt64?
    public let hit: TraceSampleHit?

    public init(index: Int, name: String? = nil, text: String, value: UInt64? = nil, hit: TraceSampleHit? = nil) {
        self.index = index
        self.name = name
        self.text = text
        self.value = value
        self.hit = hit
    }
}

public enum TraceSyscallResult: Sendable {
    case returned(UInt64)
    case failed(errno: Int, name: String?)

    public var description: String {
        switch self {
        case .returned(let value):
            return value < Self.largestDecimal ? String(value) : HexAddress.string(value)
        case .failed(let errno, let name):
            return name.map { "\($0) (\(errno))" } ?? "errno \(errno)"
        }
    }

    private static let largestDecimal: UInt64 = 0x10000
}
