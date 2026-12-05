import Foundation

public struct TraceMarks: Sendable {
    public static let empty = TraceMarks(hits: [], syscalls: [], scope: .call)

    private let hitsByInstruction: [UInt64: [TraceSampleHit]]
    private let syscallsByInstruction: [UInt64: [TraceSyscall]]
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

    public init(hits: [TraceSampleHit], syscalls: [TraceSyscall], scope: Scope) {
        let instructionHits = hits.filter { $0.definition.instructionAddress != nil }
        hitsByInstruction = Dictionary(grouping: instructionHits) { $0.definition.instructionAddress! }
        syscallsByInstruction = Dictionary(grouping: syscalls, by: \.instruction)
        self.scope = scope
    }

    public var isEmpty: Bool {
        hitsByInstruction.isEmpty && syscallsByInstruction.isEmpty
    }

    public var instructions: [UInt64] {
        Set(hitsByInstruction.keys).union(syscallsByInstruction.keys).sorted()
    }

    public func marker(at instruction: UInt64) -> String? {
        let markers = [syscallMarker(at: instruction), sampleMarker(at: instruction)].compactMap { $0 }
        return markers.isEmpty ? nil : markers.joined(separator: "  ")
    }

    public func details(at instruction: UInt64) -> String? {
        let details = [syscallDetails(at: instruction), sampleDetails(at: instruction)].compactMap { $0 }
        return details.isEmpty ? nil : details.joined(separator: "\n\n")
    }

    private func syscallMarker(at instruction: UInt64) -> String? {
        guard let syscalls = syscallsByInstruction[instruction], let last = syscalls.last else { return nil }
        return "\u{25B8} \(last.summary)\(Self.repetition(syscalls.count))"
    }

    private func sampleMarker(at instruction: UInt64) -> String? {
        guard let hits = hitsByInstruction[instruction], let last = hits.last else { return nil }
        return "\u{25C6} \(last.preview)\(Self.repetition(hits.count))"
    }

    private func syscallDetails(at instruction: UInt64) -> String? {
        guard let syscalls = syscallsByInstruction[instruction] else { return nil }
        let count = syscalls.count == 1 ? "1 syscall" : "\(syscalls.count) syscalls"
        var lines = ["\(count) in this \(scope.title)"]
        for (number, syscall) in syscalls.prefix(Self.detailedItems).enumerated() {
            lines.append("#\(number + 1)  \(syscall.details)")
        }
        if syscalls.count > Self.detailedItems {
            lines.append("\(syscalls.count - Self.detailedItems) more not shown")
        }
        return lines.joined(separator: "\n")
    }

    private func sampleDetails(at instruction: UInt64) -> String? {
        guard let hits = hitsByInstruction[instruction] else { return nil }
        let bySample = Dictionary(grouping: hits, by: \.definition.id)
        return bySample.keys.sorted().map { id in
            let sampleHits = bySample[id]!
            let definition = sampleHits[0].definition
            let count = sampleHits.count == 1 ? "1 hit" : "\(sampleHits.count) hits"
            var lines = ["\(definition.title) \u{00B7} \(definition.summary) \u{00B7} \(count) in this \(scope.title)"]
            for (number, hit) in sampleHits.prefix(Self.detailedItems).enumerated() {
                lines.append("#\(number + 1)  \(hit.details)")
            }
            if sampleHits.count > Self.detailedItems {
                lines.append("\(sampleHits.count - Self.detailedItems) more not shown")
            }
            return lines.joined(separator: "\n")
        }.joined(separator: "\n\n")
    }

    private static func repetition(_ count: Int) -> String {
        count > 1 ? " \u{00D7}\(count)" : ""
    }

    private static let detailedItems = 16
}
