import Frida
import LumaCore
import SwiftUI

struct ITraceDiffView: View {
    let left: DiffSubject
    let right: DiffSubject

    @State private var extent: Extent = .inclusive
    @State private var comparison: Comparison?

    @Environment(\.dismiss) private var dismiss

    nonisolated enum Extent: Hashable {
        case inclusive
        case own
    }

    nonisolated enum Side {
        case both
        case leftOnly
        case rightOnly
    }

    nonisolated struct DiffEntry: Identifiable {
        let id = UUID()
        let side: Side
        let leftEntry: TraceEntry?
        let rightEntry: TraceEntry?
        let registerDiffs: [RegisterDiff]
    }

    nonisolated struct RegisterDiff {
        let registerName: String
        let leftValue: UInt64?
        let rightValue: UInt64?
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()

            if let comparison {
                if comparison.firstDivergenceIndex == nil {
                    Text("The calls are identical.")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollViewReader { scrollProxy in
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 0) {
                                ForEach(Array(comparison.entries.enumerated()), id: \.element.id) { index, entry in
                                    DiffRow(entry: entry)
                                        .id(index)
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 4)
                        }
                        .onAppear {
                            if let idx = comparison.firstDivergenceIndex {
                                scrollProxy.scrollTo(idx, anchor: .center)
                            }
                        }
                    }
                }
            } else {
                ProgressView("Comparing…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: extent) {
            comparison = nil
            comparison = await Comparison.compute(left, right, extent: extent)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Diff: \(left.title) vs \(right.title)")
                        .font(.headline)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text("\(left.traceName) vs \(right.traceName)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Done") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
            }
            HStack(spacing: 12) {
                Picker("Blocks", selection: $extent) {
                    Text("Including callees").tag(Extent.inclusive)
                    Text("Own only").tag(Extent.own)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                if case .leadingBlocks(let count) = comparison?.scope {
                    Label("Comparing only the first \(count.formatted()) blocks of each call", systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                Spacer()
                if let idx = comparison?.firstDivergenceIndex {
                    Text("First divergence at entry \(idx)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    nonisolated struct Comparison {
        let scope: Scope
        let entries: [DiffEntry]
        let firstDivergenceIndex: Int?

        enum Scope {
            case wholeCalls
            case leadingBlocks(Int)
        }

        private static let blockLimit = 10_000

        @concurrent
        static func compute(_ left: DiffSubject, _ right: DiffSubject, extent: Extent) async -> Comparison {
            let leftSelection = left.entries(extent: extent, limit: blockLimit)
            let rightSelection = right.entries(extent: extent, limit: blockLimit)
            let leftEntries = leftSelection.entries
            let rightEntries = rightSelection.entries
            let alignment = TraceAlignment(leftEntries.map(\.blockAddress), rightEntries.map(\.blockAddress))

            var entries: [DiffEntry] = []
            var firstDivergenceIndex: Int?
            for step in alignment.steps {
                let entry: DiffEntry
                switch step {
                case .both(let l, let r):
                    entry = DiffEntry(
                        side: .both,
                        leftEntry: leftEntries[l],
                        rightEntry: rightEntries[r],
                        registerDiffs: compareRegisters(leftEntries[l], rightEntries[r])
                    )
                case .leftOnly(let l):
                    entry = DiffEntry(side: .leftOnly, leftEntry: leftEntries[l], rightEntry: nil, registerDiffs: [])
                case .rightOnly(let r):
                    entry = DiffEntry(side: .rightOnly, leftEntry: nil, rightEntry: rightEntries[r], registerDiffs: [])
                }
                if firstDivergenceIndex == nil, entry.side != .both || !entry.registerDiffs.isEmpty {
                    firstDivergenceIndex = entries.count
                }
                entries.append(entry)
            }
            let scope: Scope = (leftSelection.completeness, rightSelection.completeness) == (.whole, .whole)
                ? .wholeCalls
                : .leadingBlocks(blockLimit)
            return Comparison(scope: scope, entries: entries, firstDivergenceIndex: firstDivergenceIndex)
        }

        private static func compareRegisters(_ a: TraceEntry, _ b: TraceEntry) -> [RegisterDiff] {
            var diffs: [RegisterDiff] = []

            var aByIndex: [Int: RegisterWrite] = [:]
            for w in a.registerWrites { aByIndex[w.registerIndex] = w }
            var bByIndex: [Int: RegisterWrite] = [:]
            for w in b.registerWrites { bByIndex[w.registerIndex] = w }

            let allIndices = Set(aByIndex.keys).union(bByIndex.keys).sorted()

            for idx in allIndices {
                let aVal = aByIndex[idx]?.value
                let bVal = bByIndex[idx]?.value

                if aVal != bVal {
                    let name = aByIndex[idx]?.registerName
                        ?? bByIndex[idx]?.registerName ?? "r\(idx)"
                    diffs.append(RegisterDiff(
                        registerName: name,
                        leftValue: aVal,
                        rightValue: bVal
                    ))
                }
            }

            return diffs
        }
    }
}

nonisolated struct DiffSubject {
    let reader: ITraceReader
    let callIndex: Int
    let traceName: String

    var title: String {
        let call = reader.functionCalls[callIndex]
        return "\(call.shortName) at block \(call.startIndex.formatted())"
    }

    func entries(extent: ITraceDiffView.Extent, limit: Int) -> EntrySelection {
        switch extent {
        case .inclusive:
            let call = reader.functionCalls[callIndex]
            let end = min(call.endIndex, call.startIndex + limit)
            return EntrySelection(entries: reader.entries(in: call.startIndex..<end), completeness: end == call.endIndex ? .whole : .leading)
        case .own:
            var entries: [TraceEntry] = []
            let coverage = reader.walkInvocation(ofCallAt: callIndex, ownEntryLimit: limit) { step in
                if case .block(_, let entry) = step {
                    entries.append(entry)
                }
            }
            switch coverage {
            case .complete: return EntrySelection(entries: entries, completeness: .whole)
            case .truncated: return EntrySelection(entries: entries, completeness: .leading)
            }
        }
    }

    struct EntrySelection {
        let entries: [TraceEntry]
        let completeness: Completeness
    }

    enum Completeness {
        case whole
        case leading
    }
}

private struct DiffRow: View {
    let entry: ITraceDiffView.DiffEntry

    var body: some View {
        HStack(spacing: 8) {
            sideIndicator

            let name = entry.leftEntry?.blockName
                ?? entry.rightEntry?.blockName ?? ""
            Text(name)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.cyan)

            if !entry.registerDiffs.isEmpty {
                HStack(spacing: 6) {
                    ForEach(
                        entry.registerDiffs.prefix(3),
                        id: \.registerName
                    ) { diff in
                        registerDiffText(diff)
                    }
                    if entry.registerDiffs.count > 3 {
                        Text("+\(entry.registerDiffs.count - 3)")
                            .font(.system(.caption2, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(.vertical, 2)
        .padding(.horizontal, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(backgroundColor)
    }

    @ViewBuilder
    private var sideIndicator: some View {
        switch entry.side {
        case .both:
            Text(" ")
                .font(.system(.caption, design: .monospaced))
                .frame(width: 12)
        case .leftOnly:
            Text("-")
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.red)
                .frame(width: 12)
        case .rightOnly:
            Text("+")
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.green)
                .frame(width: 12)
        }
    }

    private var backgroundColor: Color {
        switch entry.side {
        case .both:
            if entry.registerDiffs.isEmpty {
                return .clear
            }
            return .yellow.opacity(0.1)
        case .leftOnly:
            return .red.opacity(0.1)
        case .rightOnly:
            return .green.opacity(0.1)
        }
    }

    private func registerDiffText(_ diff: ITraceDiffView.RegisterDiff) -> some View {
        HStack(spacing: 2) {
            Text(diff.registerName)
                .font(.system(.caption2, design: .monospaced))
                .foregroundStyle(.secondary)
            if let l = diff.leftValue {
                Text(String(format: "0x%llx", l))
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(.red)
            }
            Text("→")
                .font(.system(.caption2, design: .monospaced))
                .foregroundStyle(.secondary)
            if let r = diff.rightValue {
                Text(String(format: "0x%llx", r))
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(.green)
            }
        }
    }
}

nonisolated private struct TraceAlignment {
    enum Step {
        case both(Int, Int)
        case leftOnly(Int)
        case rightOnly(Int)
    }

    let steps: [Step]

    init(_ left: [UInt64], _ right: [UInt64]) {
        let sharedPrefix = zip(left, right).prefix { $0 == $1 }.count
        let sharedSuffix = zip(left[sharedPrefix...].reversed(), right[sharedPrefix...].reversed()).prefix { $0 == $1 }.count
        let leftMiddle = sharedPrefix..<(left.count - sharedSuffix)
        let rightMiddle = sharedPrefix..<(right.count - sharedSuffix)

        var steps = (0..<sharedPrefix).map { Step.both($0, $0) }
        steps += Self.longestCommonSubsequence(left, leftMiddle, right, rightMiddle)
        steps += (0..<sharedSuffix).map { Step.both(leftMiddle.upperBound + $0, rightMiddle.upperBound + $0) }
        self.steps = steps
    }

    private static func longestCommonSubsequence(
        _ left: [UInt64], _ leftRange: Range<Int>, _ right: [UInt64], _ rightRange: Range<Int>
    ) -> [Step] {
        let m = leftRange.count
        let n = rightRange.count
        var moves = MoveTable(rows: m, columns: n)
        var below = [Int32](repeating: 0, count: n + 1)
        var current = [Int32](repeating: 0, count: n + 1)
        for i in stride(from: m - 1, through: 0, by: -1) {
            let a = left[leftRange.lowerBound + i]
            current[n] = 0
            for j in stride(from: n - 1, through: 0, by: -1) {
                if a == right[rightRange.lowerBound + j] {
                    current[j] = below[j + 1] + 1
                    moves[i, j] = .both
                } else if below[j] >= current[j + 1] {
                    current[j] = below[j]
                    moves[i, j] = .leftOnly
                } else {
                    current[j] = current[j + 1]
                    moves[i, j] = .rightOnly
                }
            }
            swap(&below, &current)
        }

        var steps: [Step] = []
        var i = 0
        var j = 0
        while i < m || j < n {
            let move: MoveTable.Move = i == m ? .rightOnly : j == n ? .leftOnly : moves[i, j]
            switch move {
            case .both:
                steps.append(.both(leftRange.lowerBound + i, rightRange.lowerBound + j))
                i += 1
                j += 1
            case .leftOnly:
                steps.append(.leftOnly(leftRange.lowerBound + i))
                i += 1
            case .rightOnly:
                steps.append(.rightOnly(rightRange.lowerBound + j))
                j += 1
            }
        }
        return steps
    }
}

nonisolated private struct MoveTable {
    enum Move: UInt8 {
        case both
        case leftOnly
        case rightOnly
    }

    private let columns: Int
    private var packed: [UInt8]

    init(rows: Int, columns: Int) {
        self.columns = columns
        packed = [UInt8](repeating: 0, count: (rows * columns + 3) / 4)
    }

    subscript(row: Int, column: Int) -> Move {
        get {
            let cell = row * columns + column
            return Move(rawValue: (packed[cell >> 2] >> UInt8((cell & 3) * 2)) & 3)!
        }
        set {
            let cell = row * columns + column
            let shift = UInt8((cell & 3) * 2)
            packed[cell >> 2] = packed[cell >> 2] & ~(3 << shift) | (newValue.rawValue << shift)
        }
    }
}
