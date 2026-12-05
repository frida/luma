import Foundation

public struct TraceMarks: Sendable {
    public static let empty = TraceMarks(sampleHits: [], patchHits: [], syscalls: [], scope: .call)

    private let sampleHitsByInstruction: [UInt64: [TraceSampleHit]]
    private let patchHitsByInstruction: [UInt64: [TracePatchHit]]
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

    public init(sampleHits: [TraceSampleHit], patchHits: [TracePatchHit], syscalls: [TraceSyscall], scope: Scope) {
        let instructionHits = sampleHits.filter { $0.definition.instructionAddress != nil }
        sampleHitsByInstruction = Dictionary(grouping: instructionHits) { $0.definition.instructionAddress! }
        patchHitsByInstruction = Dictionary(grouping: patchHits, by: \.definition.instruction)
        syscallsByInstruction = Dictionary(grouping: syscalls, by: \.instruction)
        self.scope = scope
    }

    public var isEmpty: Bool {
        sampleHitsByInstruction.isEmpty && patchHitsByInstruction.isEmpty && syscallsByInstruction.isEmpty
    }

    public var instructions: [UInt64] {
        Set(sampleHitsByInstruction.keys).union(patchHitsByInstruction.keys).union(syscallsByInstruction.keys).sorted()
    }

    public func marker(at instruction: UInt64) -> String? {
        let markers = [patchMarker(at: instruction), syscallMarker(at: instruction), sampleMarker(at: instruction)].compactMap { $0 }
        return markers.isEmpty ? nil : markers.joined(separator: "  ")
    }

    public func details(at instruction: UInt64) -> String? {
        let details = [patchDetails(at: instruction), syscallDetails(at: instruction), sampleDetails(at: instruction)].compactMap { $0 }
        return details.isEmpty ? nil : details.joined(separator: "\n\n")
    }

    private func patchMarker(at instruction: UInt64) -> String? {
        guard let hits = patchHitsByInstruction[instruction] else { return nil }
        let byPatch = Self.groupedByPatch(hits)
        let effects = byPatch.map { $0[0].definition.kind.effect }.joined(separator: ", ")
        return "\u{270E} \(effects)\(Self.repetition(byPatch.map(\.count).max()!))"
    }

    private func syscallMarker(at instruction: UInt64) -> String? {
        guard let syscalls = syscallsByInstruction[instruction], let last = syscalls.last else { return nil }
        return "\u{25B8} \(last.summary)\(Self.repetition(syscalls.count))"
    }

    private func sampleMarker(at instruction: UInt64) -> String? {
        guard let hits = sampleHitsByInstruction[instruction], let last = hits.last else { return nil }
        return "\u{25C6} \(last.preview)\(Self.repetition(hits.count))"
    }

    private func patchDetails(at instruction: UInt64) -> String? {
        guard let hits = patchHitsByInstruction[instruction] else { return nil }
        return Self.groupedByPatch(hits).map { patchHits in
            let definition = patchHits[0].definition
            let count = patchHits.count == 1 ? "applied once" : "applied \(patchHits.count) times"
            let heading = [definition.label, definition.kind.title, "\(count) in this \(scope.title)"].compactMap { $0 }
            let entries = patchHits.prefix(Self.detailedItems).map { String($0.entryIndex) }.joined(separator: ", ")
            let more = patchHits.count > Self.detailedItems ? " and \(patchHits.count - Self.detailedItems) more" : ""
            return heading.joined(separator: " \u{00B7} ") + "\nentries \(entries)\(more)"
        }.joined(separator: "\n\n")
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
        guard let hits = sampleHitsByInstruction[instruction] else { return nil }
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

    private static func groupedByPatch(_ hits: [TracePatchHit]) -> [[TracePatchHit]] {
        let byPatch = Dictionary(grouping: hits, by: \.definition.id)
        return byPatch.keys.sorted().map { byPatch[$0]! }
    }

    private static func repetition(_ count: Int) -> String {
        count > 1 ? " \u{00D7}\(count)" : ""
    }

    private static let detailedItems = 16
}
