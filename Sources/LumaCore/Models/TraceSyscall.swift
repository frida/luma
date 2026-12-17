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

    func returning(_ result: TraceSyscallResult?) -> TraceSyscall {
        TraceSyscall(entryIndex: entryIndex, instruction: instruction, name: name, form: form, arguments: arguments, result: result)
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

public struct TraceSyscallRun: Sendable {
    public let first: TraceSyscall
    public let lastEntryIndex: Int
    public let count: Int

    public var repetition: String {
        "\u{00D7}\(count.formatted())"
    }

    public var blocks: String {
        count > 1 ? "blocks \(first.entryIndex)\u{2013}\(lastEntryIndex)" : "block \(first.entryIndex)"
    }

    public static func runs(of syscalls: [TraceSyscall]) -> [TraceSyscallRun] {
        var runs: [TraceSyscallRun] = []
        for syscall in syscalls {
            if let run = runs.last, run.first.instruction == syscall.instruction, run.first.summary == syscall.summary {
                runs[runs.count - 1] = TraceSyscallRun(first: run.first, lastEntryIndex: syscall.entryIndex, count: run.count + 1)
            } else {
                runs.append(TraceSyscallRun(first: syscall, lastEntryIndex: syscall.entryIndex, count: 1))
            }
        }
        return runs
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
