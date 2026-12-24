import Foundation

#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

public struct ITraceReader: Sendable {
    public let functionCalls: TraceFunctionCalls
    private let file: TraceFile
    private let layout: TraceLayout
    private let index: TraceIndex

    public var registerNames: [String] { layout.registerNames }
    public var scope: ITraceMetadata.Scope? { layout.scope }
    public var registers: TraceRegisterRecording { layout.registers }
    public var sampleDefinitions: [TraceSampleDefinition] { layout.sampleDefinitions }
    public var sampleHitCount: Int { index.samples.count }
    public var patchDefinitions: [TracePatchDefinition] { layout.patchDefinitions }
    public var patchHitCount: Int { index.patches.count }

    public var patchHitSummary: String? {
        switch patchHitCount {
        case 0: nil
        case 1: "1 patch hit"
        default: "\(patchHitCount) patch hits"
        }
    }

    public var patchListing: String {
        patchDefinitions.map { "\(HexAddress.string($0.instruction)) \u{00B7} \($0.title)" }.joined(separator: "\n")
    }
    public var syscallCount: Int { index.syscalls.count }
    public var entryCount: Int { index.entryCount }

    @concurrent
    public static func open(
        _ file: TraceFile,
        metadataJSON: Data,
        dataSize: Int,
        onProgress: @Sendable (Int) -> Void = { _ in }
    ) async throws -> ITraceReader {
        let layout = try TraceLayout(metadataJSON: metadataJSON, knownCallNames: [])
        var index = TraceIndex()
        await index.scan(file, layout: layout, upTo: dataSize, onProgress: onProgress)
        return ITraceReader(file: file, layout: layout, index: index)
    }

    @concurrent
    public func extended(
        metadataJSON: Data,
        dataSize: Int,
        onProgress: @Sendable (Int) -> Void = { _ in }
    ) async throws -> ITraceReader {
        let grownLayout = try TraceLayout(metadataJSON: metadataJSON, knownCallNames: layout.callNames)
        var grownIndex = index
        await grownIndex.scan(file, layout: grownLayout, upTo: dataSize, onProgress: onProgress)
        return ITraceReader(file: file, layout: grownLayout, index: grownIndex)
    }

    @concurrent
    public static func open(_ file: TraceFile, metadataJSON: Data, dataSize: Int, savedIndex: Data) async throws -> ITraceReader {
        var archive = TraceIndexArchive.Reading(savedIndex)
        guard try TraceIndexStamp(from: &archive) == TraceIndexStamp(file: file, metadataJSON: metadataJSON, dataSize: dataSize) else {
            throw TraceIndexArchive.Mismatch()
        }
        let layout = try TraceLayout(metadataJSON: metadataJSON, knownCallNames: [])
        return ITraceReader(file: file, layout: layout, index: try TraceIndex(from: &archive))
    }

    public func savedIndex(metadataJSON: Data, dataSize: Int) -> Data {
        var archive = TraceIndexArchive.Writing()
        TraceIndexStamp(file: file, metadataJSON: metadataJSON, dataSize: dataSize).write(to: &archive)
        index.write(to: &archive)
        return archive.data
    }

    private init(file: TraceFile, layout: TraceLayout, index: TraceIndex) {
        self.file = file
        self.layout = layout
        self.index = index
        functionCalls = TraceFunctionCalls(table: index.calls.table, names: layout.callNames, entryCount: index.entryCount)
    }

    public func entry(at entryIndex: Int) -> TraceEntry {
        entries(in: entryIndex..<(entryIndex + 1))[0]
    }

    public func entries(in range: Range<Int>) -> [TraceEntry] {
        var entries: [TraceEntry] = []
        entries.reserveCapacity(range.count)
        walk(from: range.lowerBound, through: range.upperBound - 1) { entryIndex, block, record in
            guard entryIndex >= range.lowerBound else { return }
            entries.append(entry(of: block, record: record))
        }
        return entries
    }

    public func registerState(before entryIndex: Int) -> RegisterState {
        guard entryIndex > 0 else {
            let registers = index.checkpoints.registers(at: 0)
            return RegisterState(
                values: Self.knownValues(Array(index.checkpoints.values[registers]), written: Array(index.checkpoints.written[registers])),
                changed: [])
        }
        return registerState(at: entryIndex - 1)
    }

    public func registerState(at entryIndex: Int) -> RegisterState {
        let registers = checkpointRegisters(of: entryIndex)
        var values = Array(index.checkpoints.values[registers])
        var written = Array(index.checkpoints.written[registers])
        var changed = Set<Int>()
        walk(from: entryIndex, through: entryIndex) { walkedIndex, block, record in
            for step in layout.stepRanges[block] where layout.stepRegisters[step] >= 0 {
                let register = layout.stepRegisters[step]
                values[register] = layout.value(of: step, in: record)
                written[register] = true
                if walkedIndex == entryIndex {
                    changed.insert(register)
                }
            }
        }
        return RegisterState(values: Self.knownValues(values, written: written), changed: changed)
    }

    private static func knownValues(_ values: [UInt64], written: [Bool]) -> [Int: UInt64] {
        var known: [Int: UInt64] = [:]
        for register in values.indices where written[register] {
            known[register] = values[register]
        }
        return known
    }

    public func callIndex(containing entryIndex: Int) -> Int? {
        functionCalls.index(containing: entryIndex)
    }

    public func moduleActivity() -> [TraceModuleActivity] {
        var firstCalls = [Int?](repeating: nil, count: layout.callNames.count)
        var callCounts = [Int](repeating: 0, count: layout.callNames.count)
        for position in functionCalls.indices {
            let nameID = functionCalls.functionNameID(ofCallAt: position)
            if firstCalls[nameID] == nil {
                firstCalls[nameID] = position
            }
            callCounts[nameID] += 1
        }
        var functionsByModulePath: [String?: [TraceFunctionActivity]] = [:]
        for nameID in firstCalls.indices {
            guard let firstCall = firstCalls[nameID] else { continue }
            functionsByModulePath[layout.callNameModulePaths[nameID], default: []].append(
                TraceFunctionActivity(name: layout.callNames[nameID], firstCall: firstCall, callCount: callCounts[nameID]))
        }
        return functionsByModulePath
            .map { path, functions in TraceModuleActivity(path: path, functions: functions.sorted { $0.firstCall < $1.firstCall }) }
            .sorted { $0.firstCall < $1.firstCall }
    }

    public func sampleHits(in entries: Range<Int>) -> [TraceSampleHit] {
        index.samples.positions(in: entries).map(sampleHit(at:))
    }

    public func sampleHits(of sample: UUID?, offset: Int, limit: Int) -> (hits: [TraceSampleHit], total: Int) {
        let ids = Set(layout.sampleDefinitions.filter { sample == nil || $0.sample == sample }.map(\.id))
        var positions: [Int] = []
        var total = 0
        for position in 0..<index.samples.count where ids.contains(index.samples.ids[position]) {
            if total >= offset, positions.count < limit {
                positions.append(position)
            }
            total += 1
        }
        return (positions.map(sampleHit(at:)), total)
    }

    public func patchHits(in entries: Range<Int>) -> [TracePatchHit] {
        index.patches.positions(in: entries).map(patchHit(at:))
    }

    public func patchHits(of patch: UUID?, offset: Int, limit: Int) -> (hits: [TracePatchHit], total: Int) {
        let ids = Set(layout.patchDefinitions.filter { patch == nil || $0.patch == patch }.map(\.id))
        var positions: [Int] = []
        var total = 0
        for position in 0..<index.patches.count where ids.contains(index.patches.ids[position]) {
            if total >= offset, positions.count < limit {
                positions.append(position)
            }
            total += 1
        }
        return (positions.map(patchHit(at:)), total)
    }

    public func syscalls(in entries: Range<Int>) -> [TraceSyscall] {
        syscalls(at: index.syscalls.positions(in: entries))
    }

    public func syscalls(offset: Int, limit: Int) -> [TraceSyscall] {
        syscalls(at: Swift.min(offset, syscallCount)..<Swift.min(offset + limit, syscallCount))
    }

    public func marks(ofCallAt position: Int) -> TraceMarks {
        guard index.samples.count > 0 || index.patches.count > 0 || index.syscalls.count > 0 else { return .empty }
        let ranges = functionCalls.ownEntryRanges(ofCallAt: position)
        return TraceMarks(
            sampleHits: ranges.flatMap(sampleHits(in:)), patchHits: ranges.flatMap(patchHits(in:)), syscalls: ranges.flatMap(syscalls(in:)),
            scope: .call)
    }

    public func blockBytes(at address: UInt64) -> Data? {
        layout.codeBlockIndicesByAddress[address].flatMap { layout.code(of: $0) }
    }

    func block(containing address: UInt64) -> TraceBlock? {
        guard let block = layout.lastCodeBlock(startingBefore: address &+ 1) else { return nil }
        let start = layout.blockAddresses[block]
        let size = layout.blockSizes[block]
        guard address < start &+ UInt64(size) else { return nil }
        return TraceBlock(address: start, size: size, functionNameID: Int(layout.blockCallNameIDs[block]))
    }

    func blockBytes(overlapping range: Range<UInt64>) -> (address: UInt64, bytes: Data)? {
        guard let block = layout.lastCodeBlock(startingBefore: range.upperBound),
            let bytes = layout.code(of: block)
        else { return nil }
        let address = layout.blockAddresses[block]
        guard address &+ UInt64(bytes.count) > range.lowerBound else { return nil }
        return (address, bytes)
    }

    var namedBlocks: [(address: UInt64, name: String)] {
        var seen = Set<UInt64>()
        return layout.blockAddresses.indices.compactMap { block in
            let address = layout.blockAddresses[block]
            guard layout.blockNames[block].utf8.contains(UInt8(ascii: "!")), seen.insert(address).inserted else { return nil }
            return (address, layout.blockNames[block])
        }
    }

    private func walk(from firstIndex: Int, through lastIndex: Int, _ visit: (Int, Int, UnsafeRawPointer) -> Void) {
        let checkpoint = index.checkpoints.position(of: firstIndex)
        let cursor = TraceCursor(
            file: file, at: index.checkpoints.offsets[checkpoint], end: index.scannedSize, capacity: TraceCursor.readCapacity)
        var entryIndex = Int(index.checkpoints.entries[checkpoint])
        while entryIndex <= lastIndex {
            let header = cursor.bytes(count: 8)!.loadUnaligned(as: UInt64.self)
            guard let block = layout.blockIndicesByKey[header] else {
                cursor.advance(by: ITraceDecoder.recordSize(ofHeader: header))
                continue
            }
            let length = layout.recordLengths[block]
            visit(entryIndex, block, cursor.bytes(count: length)!)
            cursor.advance(by: length)
            entryIndex += 1
        }
    }

    private func syscalls(at positions: Range<Int>) -> [TraceSyscall] {
        guard !positions.isEmpty, let table = layout.syscallTable, let registers = layout.syscallRegisters else { return [] }
        var found: [TraceSyscall] = []
        var position = positions.lowerBound
        while position < positions.upperBound {
            let firstEntry = Int(index.syscalls.entries[position])
            let checkpoint = index.checkpoints.position(of: firstEntry)
            let nextCheckpoint =
                checkpoint + 1 < index.checkpoints.count ? Int(index.checkpoints.entries[checkpoint + 1]) : index.entryCount
            let spanEnd = Swift.min(index.syscalls.positions(in: nextCheckpoint..<nextCheckpoint).lowerBound, positions.upperBound)
            let lastEntry = Int(index.syscalls.entries[spanEnd - 1])
            found += syscalls(from: firstEntry, through: lastEntry, table: table, registers: registers)
            position = spanEnd
        }
        let firstEntry = Int(index.syscalls.entries[positions.lowerBound])
        let leading = positions.lowerBound - index.syscalls.positions(in: firstEntry..<firstEntry).lowerBound
        return Array(found.dropFirst(leading).prefix(positions.count))
    }

    private func syscalls(from firstEntry: Int, through lastEntry: Int, table: SyscallTable, registers: SyscallRegisters) -> [TraceSyscall] {
        var values = Array(index.checkpoints.values[checkpointRegisters(of: firstEntry)])
        var found: [TraceSyscall] = []
        var returnAddress: UInt64?
        walk(from: firstEntry, through: Swift.min(lastEntry + 1, index.entryCount - 1)) { entryIndex, block, record in
            if let address = returnAddress.take(), layout.blockAddresses[block] == address {
                found[found.count - 1] = found[found.count - 1].returning(
                    syscallResult(in: block, record: record, table: table, registers: registers))
            }
            if entryIndex >= firstEntry, entryIndex <= lastEntry, !layout.blockSyscalls[block].isEmpty {
                found += syscalls(of: block, at: entryIndex, record: record, valuesBefore: values, table: table, registers: registers)
                returnAddress = layout.blockAddresses[block] + UInt64(layout.blockSizes[block])
            }
            for step in layout.stepRanges[block] where layout.stepRegisters[step] >= 0 {
                values[layout.stepRegisters[step]] = layout.value(of: step, in: record)
            }
        }
        return found
    }

    private func syscalls(
        of block: Int, at entryIndex: Int, record: UnsafeRawPointer, valuesBefore: [UInt64], table: SyscallTable,
        registers: SyscallRegisters
    ) -> [TraceSyscall] {
        let argumentHits = sampleHits(in: entryIndex..<(entryIndex + 1)).filter { $0.definition.instructionAddress == nil }
        return layout.blockSyscalls[block].map { site in
            var values = valuesBefore
            for step in layout.stepRanges[block] where layout.stepRegisters[step] >= 0 && layout.stepBlockOffsets[step] <= site.offset {
                values[layout.stepRegisters[step]] = layout.value(of: step, in: record)
            }
            let resolved = table.resolve(number: values[registers.number], firstArgument: values[registers.firstArgument])
            let shift = resolved.form == .indirect ? 1 : 0
            var arguments: [Int: TraceSyscallArgument] = [:]
            for scalar in table.scalarArguments(of: resolved) {
                let register = scalar.index + shift
                guard register < registers.arguments.count, let valueIndex = registers.arguments[register] else { continue }
                let value = values[valueIndex]
                arguments[scalar.index] = TraceSyscallArgument(
                    index: scalar.index, name: scalar.name, text: table.describe(scalar, value: value), value: value)
            }
            for hit in argumentHits where hit.definition.conditions.allSatisfy({ condition in
                layout.registerNames.firstIndex(of: condition.register).map { values[$0] == condition.value } ?? false
            }) {
                guard case .syscallArgument(let index) = hit.definition.origin, let argument = table.argument(index, of: resolved) else {
                    continue
                }
                arguments[index] = TraceSyscallArgument(index: index, text: argument.read.describe(hit), hit: hit)
            }
            return TraceSyscall(
                entryIndex: entryIndex,
                instruction: layout.blockAddresses[block] + UInt64(site.offset),
                name: resolved.title,
                form: resolved.form,
                arguments: arguments.values.sorted { $0.index < $1.index },
                result: nil
            )
        }
    }

    private func syscallResult(
        in block: Int, record: UnsafeRawPointer, table: SyscallTable, registers: SyscallRegisters
    ) -> TraceSyscallResult? {
        var result: UInt64?
        var flags: UInt64?
        for step in layout.stepRanges[block] where layout.stepBlockOffsets[step] == 0 {
            switch layout.stepRegisters[step] {
            case registers.result:
                result = layout.value(of: step, in: record)
            case registers.flags:
                flags = layout.value(of: step, in: record)
            default:
                break
            }
        }
        return result.map { table.result(value: $0, flags: flags) }
    }

    private func checkpointRegisters(of entryIndex: Int) -> Range<Int> {
        index.checkpoints.registers(at: index.checkpoints.position(of: entryIndex))
    }

    private func sampleHit(at position: Int) -> TraceSampleHit {
        let offset = index.samples.offsets[position]
        let fixed = file.read(offset..<(offset + SampleRecordIndex.fixedSize))
        let (address, status, length) = fixed.withUnsafeBytes { bytes in
            (
                UInt64(littleEndian: bytes.loadUnaligned(fromByteOffset: 8, as: UInt64.self)),
                UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: 16, as: UInt32.self)),
                Int(UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: 20, as: UInt32.self)))
            )
        }
        let dataStart = offset + SampleRecordIndex.fixedSize
        return TraceSampleHit(
            entryIndex: Int(index.samples.entries[position]),
            definition: layout.samplesByID[index.samples.ids[position]]!,
            address: address,
            status: TraceSampleStatus(rawValue: status)!,
            data: file.read(dataStart..<(dataStart + length))
        )
    }

    private func patchHit(at position: Int) -> TracePatchHit {
        TracePatchHit(entryIndex: Int(index.patches.entries[position]), definition: layout.patchesByID[index.patches.ids[position]]!)
    }

    private func entry(of block: Int, record: UnsafeRawPointer) -> TraceEntry {
        let writes = layout.stepRanges[block].compactMap { step -> RegisterWrite? in
            let register = layout.stepRegisters[step]
            guard register >= 0 else { return nil }
            return RegisterWrite(
                blockOffset: layout.stepBlockOffsets[step],
                registerName: layout.registerNames[register],
                registerIndex: register,
                value: layout.value(of: step, in: record)
            )
        }
        return TraceEntry(
            blockAddress: layout.blockAddresses[block],
            blockSize: layout.blockSizes[block],
            blockName: layout.blockNames[block],
            registerWrites: writes
        )
    }
}

public struct TraceFunctionCalls: RandomAccessCollection, Sendable {
    private let table: CallTable
    private let names: [String]
    private let entryCount: Int

    init(table: CallTable, names: [String], entryCount: Int) {
        self.table = table
        self.names = names
        self.entryCount = entryCount
    }

    public var startIndex: Int { 0 }
    public var endIndex: Int { ancestorCount + table.starts.count }

    public subscript(position: Int) -> TraceFunctionCall {
        TraceFunctionCall(
            functionName: names[functionNameID(ofCallAt: position)],
            startIndex: start(ofCallAt: position),
            endIndex: end(ofCallAt: position)
        )
    }

    public func functionNameID(ofCallAt position: Int) -> Int {
        Int(position < ancestorCount ? table.ancestorNameIDs[ancestorCount - 1 - position] : table.nameIDs[position - ancestorCount])
    }

    public func functionName(forID id: Int) -> String {
        names[id]
    }

    public var maximumDepth: Int {
        Int(table.deepest) + ancestorCount
    }

    public func depth(ofCallAt position: Int) -> Int {
        position < ancestorCount ? position : Int(table.depths[position - ancestorCount]) + ancestorCount
    }

    public func parent(ofCallAt position: Int) -> Int? {
        if position < ancestorCount {
            return position > 0 ? position - 1 : nil
        }
        let parent = Int(table.parents[position - ancestorCount])
        if parent >= 0 {
            return parent + ancestorCount
        }
        let ancestor = -(parent + 1)
        return ancestor < ancestorCount ? ancestorCount - 1 - ancestor : nil
    }

    public func entryCount(ofCallAt position: Int) -> Int {
        end(ofCallAt: position) - start(ofCallAt: position)
    }

    public func ownEntryCount(ofCallAt position: Int) -> Int {
        children(ofCallAt: position).reduce(entryCount(ofCallAt: position)) { $0 - entryCount(ofCallAt: $1) }
    }

    public func children(ofCallAt position: Int) -> UnfoldSequence<Int, Int> {
        let end = end(ofCallAt: position)
        return sequence(state: position + 1) { candidate in
            guard candidate < count, start(ofCallAt: candidate) < end else { return nil }
            let child = candidate
            candidate = firstPosition(startingAtOrAfter: self.end(ofCallAt: child), from: child + 1)
            return child
        }
    }

    public func ownEntryRanges(ofCallAt position: Int) -> [Range<Int>] {
        var ranges: [Range<Int>] = []
        var cursor = start(ofCallAt: position)
        for child in children(ofCallAt: position) {
            let childStart = start(ofCallAt: child)
            if cursor < childStart {
                ranges.append(cursor..<childStart)
            }
            cursor = end(ofCallAt: child)
        }
        let end = end(ofCallAt: position)
        if cursor < end {
            ranges.append(cursor..<end)
        }
        return ranges
    }

    public func callStack(at entryIndex: Int) -> [Int] {
        guard let innermost = index(containing: entryIndex) else { return [] }
        return Array(sequence(first: innermost) { parent(ofCallAt: $0) }).reversed()
    }

    public func forEachCall(overlapping range: Range<Int>, minimumEntryCount: Int, _ body: (Int) -> Void) {
        guard !range.isEmpty, range.lowerBound < entryCount else { return }
        let upperBound = Swift.min(range.upperBound, entryCount)
        visitCalls(containing: range.lowerBound, startingIn: 0..<range.lowerBound, minimumEntryCount: minimumEntryCount, body)
        var position = firstPosition(startingAtOrAfter: range.lowerBound, from: 0)
        while position < count, start(ofCallAt: position) < upperBound {
            if entryCount(ofCallAt: position) >= minimumEntryCount {
                body(position)
                position += 1
                continue
            }
            let skippedStart = start(ofCallAt: position)
            let resumption = skippedStart + minimumEntryCount
            let skippedEnd = Swift.min(resumption, upperBound)
            visitCalls(containing: skippedEnd - 1, startingIn: (skippedStart + 1)..<skippedEnd, minimumEntryCount: minimumEntryCount, body)
            guard resumption < upperBound else { return }
            position = firstPosition(startingAtOrAfter: resumption, from: position + 1)
        }
    }

    func index(containing entryIndex: Int) -> Int? {
        guard entryIndex >= 0, entryIndex < entryCount else { return nil }
        var position = firstPosition(startingAtOrAfter: entryIndex + 1, from: ancestorCount) - 1
        while end(ofCallAt: position) <= entryIndex {
            position = parent(ofCallAt: position)!
        }
        return position
    }

    func ownEntryCounts() -> [UInt32] {
        var counts = indices.map { UInt32(entryCount(ofCallAt: $0)) }
        for position in indices {
            if let parent = parent(ofCallAt: position) {
                counts[parent] -= UInt32(entryCount(ofCallAt: position))
            }
        }
        return counts
    }

    func functionTotals(ownEntryCounts: [UInt32]) -> [TraceFunctionTotals] {
        var totals: [Int: TraceFunctionTotals] = [:]
        var activeCounts: [Int: Int] = [:]
        var open: [(end: Int, nameID: Int)] = []
        for position in indices {
            let call = self[position]
            while let innermost = open.last, innermost.end <= call.startIndex {
                activeCounts[innermost.nameID]! -= 1
                open.removeLast()
            }
            let nameID = functionNameID(ofCallAt: position)
            var functionTotals = totals[nameID] ?? TraceFunctionTotals(nameID: nameID)
            functionTotals.callCount += 1
            functionTotals.ownEntryCount += Int(ownEntryCounts[position])
            if activeCounts[nameID, default: 0] == 0 {
                functionTotals.totalEntryCount += call.entryCount
            }
            totals[nameID] = functionTotals
            activeCounts[nameID, default: 0] += 1
            open.append((call.endIndex, nameID))
        }
        return Array(totals.values)
    }

    private func visitCalls(containing entryIndex: Int, startingIn starts: Range<Int>, minimumEntryCount: Int, _ body: (Int) -> Void) {
        var position = index(containing: entryIndex)
        while let call = position, start(ofCallAt: call) >= starts.lowerBound {
            if start(ofCallAt: call) < starts.upperBound, entryCount(ofCallAt: call) >= minimumEntryCount {
                body(call)
            }
            position = parent(ofCallAt: call)
        }
    }

    private var ancestorCount: Int { table.ancestorEnds.count }

    private func start(ofCallAt position: Int) -> Int {
        position < ancestorCount ? 0 : Int(table.starts[position - ancestorCount])
    }

    private func end(ofCallAt position: Int) -> Int {
        let end = position < ancestorCount ? table.ancestorEnds[ancestorCount - 1 - position] : table.ends[position - ancestorCount]
        return end == CallTable.openEnd ? entryCount : Int(end)
    }

    private func firstPosition(startingAtOrAfter entryIndex: Int, from lowerBound: Int) -> Int {
        var low = lowerBound
        var high = lowerBound
        var stride = 1
        while high < count, start(ofCallAt: high) < entryIndex {
            low = high + 1
            high = low + stride
            stride *= 2
        }
        high = Swift.min(high, count)
        while low < high {
            let mid = (low + high) / 2
            if start(ofCallAt: mid) < entryIndex {
                low = mid + 1
            } else {
                high = mid
            }
        }
        return low
    }
}

struct TraceFunctionTotals {
    let nameID: Int
    var callCount = 0
    var ownEntryCount = 0
    var totalEntryCount = 0
}

struct TraceBlock {
    let address: UInt64
    let size: Int
    let functionNameID: Int
}

public enum BlockTerminator: Int, Codable, Sendable {
    case other
    case call
    case `return`
    case jump
}

private struct TraceLayout: Sendable {
    let scope: ITraceMetadata.Scope?
    let registers: TraceRegisterRecording
    let sampleDefinitions: [TraceSampleDefinition]
    let samplesByID: [UInt32: TraceSampleDefinition]
    let patchDefinitions: [TracePatchDefinition]
    let patchesByID: [UInt32: TracePatchDefinition]
    let syscallTable: SyscallTable?
    let syscallRegisters: SyscallRegisters?
    let registerNames: [String]
    let startValues: [UInt64]?
    let blockAddresses: [UInt64]
    let blockSizes: [Int]
    let blockNames: [String]
    let blockCode: [String?]
    let blockCallNameIDs: [UInt32]
    let blockEntryNameIDs: [UInt32]
    let blockRoles: [BlockRole]
    let blockSyscalls: [[SyscallSite]]
    let blockExits: [BlockExit]
    let blockLeavesStackPointerCurrent: [Bool]
    let recordLengths: [Int]
    let stepRanges: [Range<Int>]
    let stepBlockOffsets: [Int]
    let stepRegisters: [Int]
    let stepValueOffsets: [Int]
    let stepValueSizes: [Int]
    let blockIndicesByKey: [UInt64: Int]
    let codeBlockIndicesByAddress: [UInt64: Int]
    let codeAddresses: [UInt64]
    let callNames: [String]
    let callNameModulePaths: [String?]
    let stackPointer: StackPointerRegister?

    init(metadataJSON: Data, knownCallNames: [String]) throws {
        let metadata = try JSONDecoder().decode(ITraceMetadata.self, from: metadataJSON)
        scope = metadata.scope
        registers = metadata.registers ?? .all
        sampleDefinitions = metadata.samples ?? []
        samplesByID = Dictionary(sampleDefinitions.map { ($0.id, $0) }) { _, latest in latest }
        patchDefinitions = metadata.patches ?? []
        patchesByID = Dictionary(patchDefinitions.map { ($0.id, $0) }) { _, latest in latest }
        registerNames = metadata.regSpecs.map(\.name)
        syscallTable = metadata.syscallTable
        let syscallRegisters = metadata.syscallTable.flatMap { [registerNames] in
            SyscallRegisters(table: $0, registerNames: registerNames)
        }
        self.syscallRegisters = syscallRegisters
        let stackPointer = StackPointerRegister(registerNames: registerNames)
        self.stackPointer = stackPointer
        let registerSizes = metadata.regSpecs.map(\.size)
        startValues = metadata.startContext.flatMap(ITraceDecoder.hexToData).map { Self.values(in: $0, sizes: registerSizes) }

        var callNames = knownCallNames
        var callNameIDs = Dictionary(uniqueKeysWithValues: knownCallNames.enumerated().map { ($1, UInt32($0)) })
        var callNameModulePaths = [String?](repeating: nil, count: knownCallNames.count)
        var blockAddresses: [UInt64] = []
        var blockSizes: [Int] = []
        var blockNames: [String] = []
        var blockCode: [String?] = []
        var blockCallNameIDs: [UInt32] = []
        var blockEntryNameIDs: [UInt32] = []
        var blockRoles: [BlockRole] = []
        var blockSyscalls: [[SyscallSite]] = []
        var blockExits: [BlockExit] = []
        var blockLeavesStackPointerCurrent: [Bool] = []
        var recordLengths: [Int] = []
        var stepRanges: [Range<Int>] = []
        var stepBlockOffsets: [Int] = []
        var stepRegisters: [Int] = []
        var stepValueOffsets: [Int] = []
        var stepValueSizes: [Int] = []
        var blockIndicesByKey: [UInt64: Int] = [:]
        var codeBlockIndicesByAddress: [UInt64: Int] = [:]

        for spec in metadata.blocks {
            guard let address = ITraceDecoder.parseHexAddress(spec.address) else { continue }
            let block = blockAddresses.count
            blockAddresses.append(address)
            blockSizes.append(spec.size)
            blockNames.append(spec.name)
            blockCode.append(spec.bytes)
            blockRoles.append(BlockRole(of: spec, at: address))
            blockSyscalls.append(syscallRegisters.map { SyscallSite.sites(in: spec, registers: $0) } ?? [])
            blockExits.append(BlockExit(terminator: spec.terminator, returnAddress: address + UInt64(spec.size)))
            blockLeavesStackPointerCurrent.append(
                registers == .all || Self.recordsStackPointerOnLeaving(spec, stackPointer: stackPointer))
            let key = spec.key.flatMap(ITraceDecoder.parseHexAddress) ?? address
            if blockIndicesByKey[key] == nil {
                blockIndicesByKey[key] = block
            }
            if let bytes = spec.bytes, !bytes.isEmpty {
                codeBlockIndicesByAddress[address] = block
            }

            func callNameID(_ name: String) -> UInt32 {
                if let known = callNameIDs[name] {
                    if callNameModulePaths[Int(known)] == nil {
                        callNameModulePaths[Int(known)] = spec.module?.path
                    }
                    return known
                }
                let id = UInt32(callNames.count)
                callNameIDs[name] = id
                callNames.append(name)
                callNameModulePaths.append(spec.module?.path)
                return id
            }
            let functionNameID = callNameID(ITraceDecoder.baseSymbol(of: spec.name))
            blockCallNameIDs.append(functionNameID)
            blockEntryNameIDs.append(Self.unnamedFunctionName(enteredAt: spec, address: address).map(callNameID) ?? functionNameID)

            let firstStep = stepRegisters.count
            var valueOffset = 8
            for pair in spec.writes where pair.count == 2 {
                let register = pair[1]
                let valueSize = register < registerSizes.count ? registerSizes[register] : 8
                stepBlockOffsets.append(pair[0])
                stepRegisters.append(register < registerSizes.count ? register : -1)
                stepValueOffsets.append(valueOffset)
                stepValueSizes.append(valueSize)
                valueOffset += valueSize
            }
            stepRanges.append(firstStep..<stepRegisters.count)
            recordLengths.append(valueOffset)
        }

        self.blockAddresses = blockAddresses
        self.blockSizes = blockSizes
        self.blockNames = blockNames
        self.blockCode = blockCode
        self.blockCallNameIDs = blockCallNameIDs
        self.blockEntryNameIDs = blockEntryNameIDs
        self.blockRoles = blockRoles
        self.blockSyscalls = blockSyscalls
        self.blockExits = blockExits
        self.blockLeavesStackPointerCurrent = blockLeavesStackPointerCurrent
        self.recordLengths = recordLengths
        self.stepRanges = stepRanges
        self.stepBlockOffsets = stepBlockOffsets
        self.stepRegisters = stepRegisters
        self.stepValueOffsets = stepValueOffsets
        self.stepValueSizes = stepValueSizes
        self.blockIndicesByKey = blockIndicesByKey
        self.codeBlockIndicesByAddress = codeBlockIndicesByAddress
        self.codeAddresses = codeBlockIndicesByAddress.keys.sorted()
        self.callNames = callNames
        self.callNameModulePaths = callNameModulePaths
    }

    private static func unnamedFunctionName(enteredAt spec: ITraceMetadata.BlockSpec, address: UInt64) -> String? {
        guard let module = spec.module, let base = ITraceDecoder.parseHexAddress(module.base) else {
            return spec.name == AddressAnchor.absolute(address).displayString ? "sub_\(String(address, radix: 16))" : nil
        }
        let offset = address &- base
        guard spec.name == AddressAnchor.moduleOffset(name: module.path, offset: offset).displayString else { return nil }
        let moduleName = module.path.split(separator: "/").last.map(String.init) ?? module.path
        return "\(moduleName)!sub_\(String(offset, radix: 16))"
    }

    private static func values(in context: Data, sizes: [Int]) -> [UInt64] {
        var offset = context.startIndex
        return sizes.map { size in
            let value = context[offset..<(offset + Swift.min(size, 8))].reversed().reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
            offset += size
            return value
        }
    }

    private static func recordsStackPointerOnLeaving(_ spec: ITraceMetadata.BlockSpec, stackPointer: StackPointerRegister?) -> Bool {
        guard let stackPointer, spec.terminator == .call || spec.terminator == .return else { return false }
        return spec.writes.contains { $0.count == 2 && $0[1] == stackPointer.index }
    }

    func value(of step: Int, in record: UnsafeRawPointer) -> UInt64 {
        let start = record + stepValueOffsets[step]
        let size = stepValueSizes[step]
        if size >= 8 {
            return UInt64(littleEndian: start.loadUnaligned(as: UInt64.self))
        }
        var value: UInt64 = 0
        for byte in 0..<size {
            value |= UInt64(start.load(fromByteOffset: byte, as: UInt8.self)) << (byte * 8)
        }
        return value
    }

    func transitionMovesCalls(from source: Int, to target: Int) -> Bool {
        let exit = blockExits[source]
        switch exit.terminator {
        case .call: return blockAddresses[target] != exit.returnAddress
        case .return: return true
        case .jump: return jumpIsTailCall(from: source, to: target)
        case .other: return false
        }
    }

    func recordSize(ofHeader header: UInt64) -> Int? {
        if let block = blockIndicesByKey[header] {
            return recordLengths[block]
        }
        let id = ITraceDecoder.probeID(ofHeader: header)
        let size = ITraceDecoder.recordSize(ofHeader: header)
        switch TraceRecordKind(header: header) {
        case .probe(.sample) where size >= 8 && samplesByID[id] != nil, .probe(.patch) where size >= 8 && patchesByID[id] != nil:
            return size
        case .gap where size == ITraceDecoder.gapRecordSize:
            return size
        default:
            return nil
        }
    }

    func addressRange(of block: Int) -> Range<UInt64> {
        blockAddresses[block]..<(blockAddresses[block] + UInt64(blockSizes[block]))
    }

    func jumpIsTailCall(from source: Int, to target: Int) -> Bool {
        switch (blockRoles[source], blockRoles[target]) {
        case (.stub, _): true
        case (_, .body): false
        default: blockCallNameIDs[source] != blockCallNameIDs[target]
        }
    }

    func code(of block: Int) -> Data? {
        blockCode[block].flatMap { ITraceDecoder.hexToData($0) }
    }

    func lastCodeBlock(startingBefore end: UInt64) -> Int? {
        var low = 0
        var high = codeAddresses.count
        while low < high {
            let mid = (low + high) / 2
            if codeAddresses[mid] < end {
                low = mid + 1
            } else {
                high = mid
            }
        }
        return low > 0 ? codeBlockIndicesByAddress[codeAddresses[low - 1]] : nil
    }
}

private struct TraceIndex: Sendable {
    private(set) var entryCount = 0
    private(set) var scannedSize = 0
    private(set) var checkpoints = TraceCheckpoints()
    private(set) var calls = CallTreeBuilder()
    private(set) var samples = SampleRecordIndex()
    private(set) var patches = PatchRecordIndex()
    private(set) var syscalls = SyscallSiteIndex()
    private var registers = RegisterFile()
    private var stackPointerIsCurrent = true
    private var predecessor = Predecessor.outside

    static let checkpointInterval = 1024
    private static let chunkSize = 8 << 20

    mutating func scan(_ file: TraceFile, layout: TraceLayout, upTo dataSize: Int, onProgress: (Int) -> Void) async {
        if registers.isEmpty {
            registers = layout.startValues.map(RegisterFile.init(startValues:)) ?? RegisterFile(count: layout.registerNames.count)
        }
        let starts = Array(stride(from: scannedSize, to: dataSize, by: Self.chunkSize))
        let ends = Array(starts.dropFirst()) + [dataSize]
        let concurrency = ProcessInfo.processInfo.activeProcessorCount
        var unattachedProbes: [ProbeRecord] = []
        await withTaskGroup(of: (Int, TraceChunk).self) { group in
            func launch(_ chunk: Int) {
                let origin: TraceChunk.Origin = chunk == 0 ? .recordAt(starts[0]) : .recordAfter(starts[chunk])
                group.addTask { (chunk, TraceChunk.scan(file, layout: layout, from: origin, before: ends[chunk], dataSize: dataSize)) }
            }
            var launched = 0
            while launched < Swift.min(concurrency, starts.count) {
                launch(launched)
                launched += 1
            }
            var scanned: [Int: TraceChunk] = [:]
            var joined = 0
            var ending = TraceChunk.Ending.boundary
            while ending == .boundary, let (chunk, result) = await group.next() {
                scanned[chunk] = result
                while ending == .boundary, let result = scanned.removeValue(forKey: joined) {
                    let verified =
                        result.start == scannedSize
                        ? result
                        : TraceChunk.scan(file, layout: layout, from: .recordAt(scannedSize), before: ends[joined], dataSize: dataSize)
                    absorb(verified, layout: layout, unattachedProbes: &unattachedProbes)
                    onProgress(scannedSize)
                    ending = verified.ending
                    joined += 1
                    if launched < starts.count {
                        launch(launched)
                        launched += 1
                    }
                }
            }
            group.cancelAll()
        }
        scannedSize = unattachedProbes.first?.offset ?? scannedSize
        onProgress(scannedSize)
    }

    private mutating func absorb(_ chunk: TraceChunk, layout: TraceLayout, unattachedProbes: inout [ProbeRecord]) {
        let base = entryCount
        if chunk.firstEntryAfterGap == 0 {
            unattachedProbes.removeAll()
        }
        if let firstBlock = chunk.firstBlock, !unattachedProbes.isEmpty {
            attach(unattachedProbes, to: base, block: firstBlock, layout: layout)
            unattachedProbes.removeAll()
        }
        checkpoints.append(chunk.checkpoints, shiftedBy: base, over: registers, carriedBefore: chunk.firstEntryAfterGap)
        samples.append(chunk.samples, shiftedBy: base)
        patches.append(chunk.patches, shiftedBy: base)
        syscalls.append(chunk.syscalls, shiftedBy: base)
        for step in chunk.callSteps {
            let source: Int?
            if step.source >= 0 {
                source = Int(step.source)
            } else {
                switch predecessor {
                case .outside: source = nil
                case .block(let block): source = block
                case .gap: continue
                }
            }
            calls.enter(
                entry: base + Int(step.entry), after: source, block: Int(step.target), layout: layout,
                stackPointer: stackPointer(step.stackPointer, layout: layout))
        }
        if chunk.firstEntryAfterGap != nil {
            registers = chunk.registers
        } else {
            registers.overlay(chunk.registers)
        }
        switch chunk.predecessor {
        case .outside:
            break
        case .block(let block):
            predecessor = .block(block)
            stackPointerIsCurrent = layout.blockLeavesStackPointerCurrent[block]
        case .gap:
            predecessor = .gap
            stackPointerIsCurrent = false
        }
        unattachedProbes += chunk.trailingProbes
        entryCount += chunk.entryCount
        scannedSize = chunk.end
    }

    private mutating func attach(_ probes: [ProbeRecord], to entry: Int, block: Int, layout: TraceLayout) {
        samples.attach(probes.filter { $0.kind == .sample }, to: entry, block: block, layout: layout)
        patches.attach(probes.filter { $0.kind == .patch }, to: entry, block: block, layout: layout)
    }

    private func stackPointer(_ source: StackPointerSource, layout: TraceLayout) -> StackPointerReading? {
        guard let register = layout.stackPointer else { return nil }
        let value: UInt64?
        switch source {
        case .unavailable:
            value = nil
        case .recorded(let recorded):
            value = recorded
        case .carriedIn:
            value = registers.value(of: register.index)
        case .carriedInIfCurrent:
            value = stackPointerIsCurrent ? registers.value(of: register.index) : nil
        }
        return value.map { StackPointerReading(value: $0, convention: register.convention) }
    }
}

private struct TraceChunk: Sendable {
    let start: Int?
    private(set) var end: Int
    private(set) var ending = Ending.boundary
    private(set) var entryCount = 0
    private(set) var firstBlock: Int?
    private(set) var predecessor = Predecessor.outside
    private(set) var firstEntryAfterGap: Int?
    private(set) var trailingProbes: [ProbeRecord] = []
    private(set) var checkpoints = TraceCheckpoints()
    private(set) var registers: RegisterFile
    private(set) var samples = SampleRecordIndex()
    private(set) var patches = PatchRecordIndex()
    private(set) var syscalls = SyscallSiteIndex()
    private(set) var callSteps: [CallStep] = []

    enum Origin {
        case recordAt(Int)
        case recordAfter(Int)
    }

    enum Ending {
        case boundary
        case halt
    }

    private static let recordsConfirmingStart = 16

    static func scan(_ file: TraceFile, layout: TraceLayout, from origin: Origin, before end: Int, dataSize: Int) -> TraceChunk {
        let start: Int?
        switch origin {
        case .recordAt(let offset):
            start = offset
        case .recordAfter(let offset):
            start = firstRecordStart(in: file, layout: layout, from: offset, before: end, dataSize: dataSize)
        }
        var chunk = TraceChunk(start: start, end: start ?? end, registers: RegisterFile(count: layout.registerNames.count))
        if let start {
            chunk.scan(TraceCursor(file: file, at: start, end: dataSize, capacity: TraceCursor.scanCapacity), layout: layout, before: end)
        }
        return chunk
    }

    private static func firstRecordStart(
        in file: TraceFile, layout: TraceLayout, from offset: Int, before end: Int, dataSize: Int
    ) -> Int? {
        let cursor = TraceCursor(file: file, at: offset, end: dataSize, capacity: TraceCursor.readCapacity)
        return (offset..<end).first { candidate in
            cursor.seek(to: candidate)
            for confirmed in 0..<recordsConfirmingStart {
                guard let header = cursor.bytes(count: 8)?.loadUnaligned(as: UInt64.self) else { return confirmed > 0 }
                guard let size = layout.recordSize(ofHeader: header), cursor.bytes(count: size) != nil else { return false }
                cursor.advance(by: size)
            }
            return true
        }
    }

    private mutating func scan(_ cursor: TraceCursor, layout: TraceLayout, before end: Int) {
        var pendingProbes: [ProbeRecord] = []
        var stackPointerIsCurrent = false
        while cursor.offset < end {
            guard let header = cursor.bytes(count: 8)?.loadUnaligned(as: UInt64.self) else {
                ending = .halt
                break
            }
            guard let block = layout.blockIndicesByKey[header] else {
                let size = ITraceDecoder.recordSize(ofHeader: header)
                switch TraceRecordKind(header: header) {
                case .probe(let kind) where size >= 8 && cursor.bytes(count: size) != nil:
                    pendingProbes.append(ProbeRecord(kind: kind, offset: cursor.offset, id: ITraceDecoder.probeID(ofHeader: header)))
                case .gap where size == ITraceDecoder.gapRecordSize && cursor.bytes(count: size) != nil:
                    pendingProbes.removeAll()
                    breakContinuity()
                default:
                    ending = .halt
                }
                guard ending == .boundary else { break }
                cursor.advance(by: size)
                continue
            }
            guard let record = cursor.bytes(count: layout.recordLengths[block]) else {
                ending = .halt
                break
            }
            if entryCount % TraceIndex.checkpointInterval == 0 || predecessor == .gap {
                checkpoints.append(entry: entryCount, offset: cursor.offset, registers: registers)
            }
            switch predecessor {
            case .block(let lastBlock):
                if layout.transitionMovesCalls(from: lastBlock, to: block) {
                    callSteps.append(
                        CallStep(
                            entry: UInt32(entryCount), source: Int32(lastBlock), target: Int32(block),
                            stackPointer: stackPointerIsCurrent ? stackPointer(in: layout) : .unavailable))
                }
            case .outside:
                firstBlock = block
                callSteps.append(CallStep(entry: 0, source: -1, target: Int32(block), stackPointer: .carriedInIfCurrent))
            case .gap:
                firstBlock = firstBlock ?? block
            }
            for step in layout.stepRanges[block] where layout.stepRegisters[step] >= 0 {
                registers.record(layout.value(of: step, in: record), in: layout.stepRegisters[step])
            }
            stackPointerIsCurrent = layout.blockLeavesStackPointerCurrent[block]
            if !pendingProbes.isEmpty {
                samples.attach(pendingProbes.filter { $0.kind == .sample }, to: entryCount, block: block, layout: layout)
                patches.attach(pendingProbes.filter { $0.kind == .patch }, to: entryCount, block: block, layout: layout)
                pendingProbes.removeAll(keepingCapacity: true)
            }
            syscalls.record(layout.blockSyscalls[block].count, at: entryCount)
            cursor.advance(by: layout.recordLengths[block])
            entryCount += 1
            predecessor = .block(block)
        }
        self.end = cursor.offset
        trailingProbes = pendingProbes
    }

    private mutating func breakContinuity() {
        predecessor = .gap
        firstEntryAfterGap = firstEntryAfterGap ?? entryCount
        registers = RegisterFile(count: registers.values.count)
    }

    private func stackPointer(in layout: TraceLayout) -> StackPointerSource {
        guard let register = layout.stackPointer else { return .unavailable }
        let carriedIn: StackPointerSource = firstEntryAfterGap == nil ? .carriedIn : .unavailable
        return registers.value(of: register.index).map(StackPointerSource.recorded) ?? carriedIn
    }
}

private enum Predecessor: Equatable, Sendable {
    case outside
    case block(Int)
    case gap
}

private struct CallStep: Sendable {
    let entry: UInt32
    let source: Int32
    let target: Int32
    let stackPointer: StackPointerSource
}

private enum StackPointerSource: Sendable {
    case unavailable
    case recorded(UInt64)
    case carriedIn
    case carriedInIfCurrent
}

private struct RegisterFile: Sendable {
    private(set) var values: [UInt64]
    private(set) var written: [Bool]

    var isEmpty: Bool { values.isEmpty }

    init() {
        values = []
        written = []
    }

    init(count: Int) {
        values = Array(repeating: 0, count: count)
        written = Array(repeating: false, count: count)
    }

    init(startValues: [UInt64]) {
        values = startValues
        written = Array(repeating: true, count: startValues.count)
    }

    func value(of register: Int) -> UInt64? {
        written[register] ? values[register] : nil
    }

    mutating func record(_ value: UInt64, in register: Int) {
        values[register] = value
        written[register] = true
    }

    mutating func overlay(_ later: RegisterFile) {
        for register in later.values.indices where later.written[register] {
            record(later.values[register], in: register)
        }
    }
}

private struct TraceCheckpoints: Sendable {
    private(set) var entries: [UInt32] = []
    private(set) var offsets: [Int] = []
    private(set) var values: [UInt64] = []
    private(set) var written: [Bool] = []
    private var registerCount = 0

    var count: Int { entries.count }

    func position(of entryIndex: Int) -> Int {
        firstPosition(atOrAfter: entryIndex + 1, among: entries) - 1
    }

    func registers(at position: Int) -> Range<Int> {
        (position * registerCount)..<((position + 1) * registerCount)
    }

    mutating func append(entry: Int, offset: Int, registers: RegisterFile) {
        registerCount = registers.values.count
        entries.append(UInt32(entry))
        offsets.append(offset)
        values.append(contentsOf: registers.values)
        written.append(contentsOf: registers.written)
    }

    mutating func append(_ later: TraceCheckpoints, shiftedBy base: Int, over registers: RegisterFile, carriedBefore end: Int?) {
        let cleared = RegisterFile(count: registers.values.count)
        for position in later.entries.indices {
            let first = later.registers(at: position).lowerBound
            let carriesRegisters = end.map { Int(later.entries[position]) < $0 } ?? true
            var state = carriesRegisters ? registers : cleared
            for register in 0..<later.registerCount where later.written[first + register] {
                state.record(later.values[first + register], in: register)
            }
            append(entry: base + Int(later.entries[position]), offset: later.offsets[position], registers: state)
        }
    }
}

private struct ProbeRecord: Sendable {
    let kind: TraceProbeKind
    let offset: Int
    let id: UInt32
}

private struct SampleRecordIndex: Sendable {
    private(set) var entries: [UInt32] = []
    private(set) var offsets: [Int] = []
    private(set) var ids: [UInt32] = []

    static let fixedSize = 24

    var count: Int { entries.count }

    mutating func attach(_ records: [ProbeRecord], to entry: Int, block: Int, layout: TraceLayout) {
        let blockRange = layout.addressRange(of: block)
        for record in records {
            guard let definition = layout.samplesByID[record.id] else { continue }
            if case .instruction(let address) = definition.site, !blockRange.contains(address) {
                continue
            }
            entries.append(UInt32(entry))
            offsets.append(record.offset)
            ids.append(record.id)
        }
    }

    mutating func append(_ later: SampleRecordIndex, shiftedBy base: Int) {
        entries += later.entries.map { $0 + UInt32(base) }
        offsets += later.offsets
        ids += later.ids
    }

    func positions(in range: Range<Int>) -> Range<Int> {
        positionsOfEntries(in: range, among: entries)
    }
}

private struct PatchRecordIndex: Sendable {
    private(set) var entries: [UInt32] = []
    private(set) var ids: [UInt32] = []

    var count: Int { entries.count }

    mutating func attach(_ records: [ProbeRecord], to entry: Int, block: Int, layout: TraceLayout) {
        let blockRange = layout.addressRange(of: block)
        for record in records {
            guard let definition = layout.patchesByID[record.id], blockRange.contains(definition.instruction) else { continue }
            entries.append(UInt32(entry))
            ids.append(record.id)
        }
    }

    mutating func append(_ later: PatchRecordIndex, shiftedBy base: Int) {
        entries += later.entries.map { $0 + UInt32(base) }
        ids += later.ids
    }

    func positions(in range: Range<Int>) -> Range<Int> {
        positionsOfEntries(in: range, among: entries)
    }
}

private struct SyscallSiteIndex: Sendable {
    private(set) var entries: [UInt32] = []

    var count: Int { entries.count }

    mutating func record(_ sites: Int, at entry: Int) {
        for _ in 0..<sites {
            entries.append(UInt32(entry))
        }
    }

    mutating func append(_ later: SyscallSiteIndex, shiftedBy base: Int) {
        entries += later.entries.map { $0 + UInt32(base) }
    }

    func positions(in range: Range<Int>) -> Range<Int> {
        positionsOfEntries(in: range, among: entries)
    }
}

private func positionsOfEntries(in range: Range<Int>, among entries: [UInt32]) -> Range<Int> {
    firstPosition(atOrAfter: range.lowerBound, among: entries)..<firstPosition(atOrAfter: range.upperBound, among: entries)
}

private func firstPosition(atOrAfter entry: Int, among entries: [UInt32]) -> Int {
    var low = 0
    var high = entries.count
    while low < high {
        let mid = (low + high) / 2
        if Int(entries[mid]) < entry {
            low = mid + 1
        } else {
            high = mid
        }
    }
    return low
}

private struct CallTreeBuilder: Sendable {
    private(set) var table = CallTable()
    private var frames: [CallFrame] = []
    private var bottomStackPointer: UInt64?

    mutating func enter(entry: Int, after source: Int?, block: Int, layout: TraceLayout, stackPointer: StackPointerReading?) {
        guard let source else {
            let root = table.open(start: entry, parent: CallTable.ancestor(0), depth: 0, nameID: layout.blockCallNameIDs[block])
            frames.append(
                CallFrame(
                    invocation: root, depth: 0, arrival: .call, role: layout.blockRoles[block], returnAddress: nil,
                    returnStackPointer: nil))
            return
        }
        follow(from: source, to: block, entry: entry, layout: layout, stackPointer: stackPointer)
    }

    private mutating func follow(from source: Int, to target: Int, entry: Int, layout: TraceLayout, stackPointer: StackPointerReading?) {
        let exit = layout.blockExits[source]
        let address = layout.blockAddresses[target]
        let enteredFunction = Callee(nameID: layout.blockEntryNameIDs[target], role: layout.blockRoles[target])
        switch exit.terminator {
        case .call:
            guard address != exit.returnAddress else { return }
            call(enteredFunction, returningTo: exit.returnAddress, entry: entry, stackPointer: stackPointer?.value)
        case .return:
            let resumedFunction = Callee(nameID: layout.blockCallNameIDs[target], role: layout.blockRoles[target])
            returned(to: address, entry: entry, callee: resumedFunction, stackPointer: stackPointer)
        case .jump:
            if layout.blockRoles[source] == .stub, let frame = frame(returningTo: address) {
                unwind(keeping: frameReturning(from: frame), at: entry)
            } else if layout.jumpIsTailCall(from: source, to: target) {
                tailCall(enteredFunction, entry: entry, stackPointer: stackPointer?.value)
            }
        case .other:
            break
        }
    }

    private mutating func call(_ callee: Callee, returningTo returnAddress: UInt64, entry: Int, stackPointer: UInt64?) {
        if frameReturning(from: frames.count - 1) == 0, let stackPointer {
            bottomStackPointer = Swift.max(bottomStackPointer ?? 0, stackPointer)
        }
        let caller = frames.last!
        let depth = caller.depth + 1
        let invocation = table.open(start: entry, parent: caller.invocation, depth: depth, nameID: callee.nameID)
        frames.append(
            CallFrame(
                invocation: invocation, depth: depth, arrival: .call, role: callee.role, returnAddress: returnAddress,
                returnStackPointer: stackPointer))
    }

    private mutating func tailCall(_ callee: Callee, entry: Int, stackPointer: UInt64?) {
        let jumper = frames.last!
        let depth = jumper.depth + 1
        let invocation = table.open(start: entry, parent: jumper.invocation, depth: depth, nameID: callee.nameID)
        frames.append(
            CallFrame(
                invocation: invocation, depth: depth, arrival: .tailCall, role: callee.role, returnAddress: jumper.returnAddress,
                returnStackPointer: stackPointer))
    }

    private mutating func returned(to address: UInt64, entry: Int, callee: Callee, stackPointer: StackPointerReading?) {
        if let frame = frame(returningTo: address) {
            unwind(keeping: frameReturning(from: frame), at: entry)
            return
        }
        if let stackPointer, let callback = callbackReturning(at: stackPointer.value) {
            reenter(callback, with: callee, entry: entry, stackPointer: stackPointer.value)
            return
        }
        guard let stackPointer = stackPointer?.valueAfterReturn else {
            let returning = frameReturning(from: frames.count - 1)
            if returning > 0 {
                unwind(keeping: returning, at: entry)
            } else {
                ascend(at: entry, callee: callee, stackPointer: nil)
            }
            return
        }
        var survivors = frames.count
        while survivors > 1, let returnStackPointer = frames[survivors - 1].returnStackPointer, stackPointer >= returnStackPointer {
            survivors -= 1
        }
        unwind(keeping: survivors, at: entry)
        if survivors == 1, bottomStackPointer.map({ stackPointer > $0 }) ?? true {
            ascend(at: entry, callee: callee, stackPointer: stackPointer)
        }
    }

    private func frame(returningTo address: UInt64) -> Int? {
        frames.lastIndex(where: { $0.returnAddress == address })
    }

    private func frameReturning(from frame: Int) -> Int {
        var returning = frame
        while frames[returning].arrival == .tailCall {
            returning -= 1
        }
        return returning
    }

    private func callbackReturning(at stackPointer: UInt64) -> Int? {
        guard frames.count > 1, let entered = frames.last!.returnStackPointer, stackPointer <= entered else { return nil }
        let returning = frameReturning(from: frames.count - 1)
        let callback = frames[returning].role == .stub ? returning + 1 : returning
        return (callback > 0 && callback < frames.count) ? callback : nil
    }

    private mutating func reenter(_ callback: Int, with callee: Callee, entry: Int, stackPointer: UInt64) {
        let ended = frames[callback]
        let caller = frames[callback - 1]
        unwind(keeping: callback, at: entry)
        let invocation = table.open(start: entry, parent: caller.invocation, depth: ended.depth, nameID: callee.nameID)
        frames.append(
            CallFrame(
                invocation: invocation, depth: ended.depth, arrival: ended.arrival, role: callee.role, returnAddress: ended.returnAddress,
                returnStackPointer: stackPointer))
    }

    private mutating func unwind(keeping survivors: Int, at entry: Int) {
        for frame in frames[survivors...] {
            table.close(frame.invocation, at: entry)
        }
        frames.removeLast(frames.count - survivors)
    }

    private mutating func ascend(at entry: Int, callee: Callee, stackPointer: UInt64?) {
        unwind(keeping: 1, at: entry)
        let bottom = frames[0]
        table.close(bottom.invocation, at: entry)
        frames[0] = CallFrame(
            invocation: table.openAncestor(nameID: callee.nameID), depth: bottom.depth - 1, arrival: .call, role: callee.role,
            returnAddress: nil, returnStackPointer: nil)
        bottomStackPointer = stackPointer
    }
}

private struct Callee {
    let nameID: UInt32
    let role: BlockRole
}

private struct CallFrame: Sendable {
    let invocation: Int32
    let depth: Int32
    let arrival: Arrival
    let role: BlockRole
    let returnAddress: UInt64?
    let returnStackPointer: UInt64?

    enum Arrival: Sendable {
        case call
        case tailCall
    }
}

struct CallTable: Sendable {
    private(set) var starts: [UInt32] = []
    private(set) var ends: [UInt32] = []
    private(set) var parents: [Int32] = []
    private(set) var depths: [Int32] = []
    private(set) var nameIDs: [UInt32] = []
    private(set) var ancestorEnds: [UInt32] = []
    private(set) var ancestorNameIDs: [UInt32] = []
    private(set) var deepest: Int32 = 0

    static let openEnd = UInt32.max

    mutating func open(start: Int, parent: Int32, depth: Int32, nameID: UInt32) -> Int32 {
        starts.append(UInt32(start))
        ends.append(Self.openEnd)
        parents.append(parent)
        depths.append(depth)
        nameIDs.append(nameID)
        deepest = max(deepest, depth)
        return Int32(starts.count - 1)
    }

    mutating func openAncestor(nameID: UInt32) -> Int32 {
        ancestorEnds.append(Self.openEnd)
        ancestorNameIDs.append(nameID)
        return Self.ancestor(ancestorEnds.count - 1)
    }

    static func ancestor(_ index: Int) -> Int32 {
        -Int32(index + 1)
    }

    mutating func close(_ invocation: Int32, at entry: Int) {
        if invocation >= 0 {
            ends[Int(invocation)] = UInt32(entry)
        } else {
            ancestorEnds[Int(-invocation - 1)] = UInt32(entry)
        }
    }
}

private enum BlockRole: Sendable {
    case body
    case functionStart
    case stub

    init(of spec: ITraceMetadata.BlockSpec, at address: UInt64) {
        if spec.size <= CodeStub.longestSize, let code = spec.bytes.flatMap(ITraceDecoder.hexToData),
            CodeStub(address: address, code: code) != nil
        {
            self = .stub
        } else if spec.startsFunction == true {
            self = .functionStart
        } else {
            self = .body
        }
    }
}

private struct SyscallRegisters: Sendable {
    let instruction: SyscallInstruction
    let number: Int
    let firstArgument: Int
    let arguments: [Int?]
    let result: Int
    let flags: Int?

    init?(table: SyscallTable, registerNames: [String]) {
        let index = { (name: String) in registerNames.firstIndex(of: name) }
        guard let number = index(table.numberRegister), let firstArgument = index(table.argumentRegisters[0]),
            let result = index(table.resultRegister)
        else { return nil }
        instruction = table.instruction
        self.number = number
        self.firstArgument = firstArgument
        arguments = table.argumentRegisters.map(index)
        self.result = result
        flags = table.flagsRegister.flatMap(index)
    }
}

private struct SyscallSite: Sendable {
    let offset: Int

    static func sites(in spec: ITraceMetadata.BlockSpec, registers: SyscallRegisters) -> [SyscallSite] {
        guard spec.terminator == .other, let code = spec.bytes.flatMap(ITraceDecoder.hexToData).map(Array.init) else { return [] }
        switch registers.instruction {
        case .svc:
            guard code.count >= 4 else { return [] }
            let word = code.suffix(4).reversed().reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
            return word & svcMask == svcPattern ? [SyscallSite(offset: code.count - 4)] : []
        case .syscall:
            return code.suffix(2) == [0x0f, 0x05] ? [SyscallSite(offset: code.count - 2)] : []
        }
    }

    private static let svcMask: UInt32 = 0xffe0_001f
    private static let svcPattern: UInt32 = 0xd400_0001
}

private struct BlockExit: Sendable {
    let terminator: BlockTerminator
    let returnAddress: UInt64
}

private struct StackPointerRegister: Sendable {
    let index: Int
    let convention: ReturnConvention

    init?(registerNames: [String]) {
        if let index = registerNames.firstIndex(of: "rsp") {
            self.index = index
            convention = .returnAddressOnStack
        } else if let index = registerNames.firstIndex(of: "sp") {
            self.index = index
            convention = .linkRegister
        } else {
            return nil
        }
    }
}

private struct StackPointerReading {
    let value: UInt64
    let convention: ReturnConvention

    var valueAfterReturn: UInt64 {
        switch convention {
        case .linkRegister: value
        case .returnAddressOnStack: value &+ 8
        }
    }
}

private enum ReturnConvention: Sendable {
    case linkRegister
    case returnAddressOnStack
}

private final class TraceCursor {
    private let file: TraceFile
    private let end: Int
    private let buffer: UnsafeMutableRawBufferPointer
    private var bufferStart: Int
    private var bufferCount = 0
    private(set) var offset: Int

    static let scanCapacity = 8 << 20
    static let readCapacity = 256 << 10

    init(file: TraceFile, at offset: Int, end: Int, capacity: Int) {
        self.file = file
        self.end = end
        self.offset = offset
        bufferStart = offset
        buffer = .allocate(byteCount: capacity, alignment: 8)
    }

    deinit {
        buffer.deallocate()
    }

    func bytes(count: Int) -> UnsafeRawPointer? {
        guard offset + count <= end else { return nil }
        if offset < bufferStart || offset + count > bufferStart + bufferCount {
            bufferStart = offset
            let wanted = min(buffer.count, end - offset)
            bufferCount = file.read(into: UnsafeMutableRawBufferPointer(rebasing: buffer[0..<wanted]), at: offset)
            guard count <= bufferCount else { return nil }
        }
        return UnsafeRawPointer(buffer.baseAddress! + (offset - bufferStart))
    }

    func advance(by count: Int) {
        offset += count
    }

    func seek(to offset: Int) {
        self.offset = offset
    }
}

private struct TraceIndexStamp: Equatable {
    let version: [UInt8]
    let dataSize: Int
    let metadataDigest: [UInt8]
    let dataDigest: [UInt8]

    private static let sampledDataSize = 64 << 10

    init(file: TraceFile, metadataJSON: Data, dataSize: Int) {
        version = Array(LumaVersion.string.utf8)
        self.dataSize = dataSize
        metadataDigest = Array(SHA256.hash(data: metadataJSON))
        let head = file.read(0..<Swift.min(dataSize, Self.sampledDataSize))
        let tail = file.read(Swift.max(0, dataSize - Self.sampledDataSize)..<dataSize)
        dataDigest = Array(SHA256.hash(data: head + tail))
    }

    init(from archive: inout TraceIndexArchive.Reading) throws {
        guard try archive.read(UInt64.self) == TraceIndexArchive.magic else { throw TraceIndexArchive.Mismatch() }
        version = try archive.readArray()
        dataSize = try archive.read()
        metadataDigest = try archive.readArray()
        dataDigest = try archive.readArray()
    }

    func write(to archive: inout TraceIndexArchive.Writing) {
        archive.write(TraceIndexArchive.magic)
        archive.write(version)
        archive.write(dataSize)
        archive.write(metadataDigest)
        archive.write(dataDigest)
    }
}

private enum TraceIndexArchive {
    static let magic: UInt64 = 0x3158_4544_4e49_414c

    struct Mismatch: Error {}

    struct Writing {
        private(set) var data = Data()

        mutating func write<T: BitwiseCopyable>(_ value: T) {
            withUnsafeBytes(of: value) { data.append(contentsOf: $0) }
        }

        mutating func write<T: BitwiseCopyable>(_ values: [T]) {
            write(values.count)
            values.withUnsafeBytes { data.append(contentsOf: $0) }
        }
    }

    struct Reading {
        private let data: Data
        private var offset = 0

        init(_ data: Data) {
            self.data = data
        }

        mutating func read<T: BitwiseCopyable>(_: T.Type = T.self) throws -> T {
            let size = MemoryLayout<T>.size
            guard size <= data.count - offset else { throw Mismatch() }
            let value = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: T.self) }
            offset += size
            return value
        }

        mutating func readArray<T: BitwiseCopyable>(_: T.Type = T.self) throws -> [T] {
            let count: Int = try read()
            let stride = MemoryLayout<T>.stride
            guard count >= 0, count <= (data.count - offset) / Swift.max(stride, 1) else { throw Mismatch() }
            let byteCount = count * stride
            let start = offset
            let values = [T](unsafeUninitializedCapacity: count) { buffer, initialized in
                data.withUnsafeBytes { source in
                    UnsafeMutableRawBufferPointer(buffer).copyMemory(from: UnsafeRawBufferPointer(rebasing: source[start..<(start + byteCount)]))
                }
                initialized = count
            }
            offset += byteCount
            return values
        }
    }
}

extension TraceIndex {
    init(from archive: inout TraceIndexArchive.Reading) throws {
        entryCount = try archive.read()
        scannedSize = try archive.read()
        checkpoints = try TraceCheckpoints(from: &archive)
        calls = try CallTreeBuilder(from: &archive)
        samples = try SampleRecordIndex(from: &archive)
        patches = try PatchRecordIndex(from: &archive)
        syscalls = try SyscallSiteIndex(from: &archive)
        registers = try RegisterFile(from: &archive)
        stackPointerIsCurrent = try archive.read()
        predecessor = try archive.read()
    }

    func write(to archive: inout TraceIndexArchive.Writing) {
        archive.write(entryCount)
        archive.write(scannedSize)
        checkpoints.write(to: &archive)
        calls.write(to: &archive)
        samples.write(to: &archive)
        patches.write(to: &archive)
        syscalls.write(to: &archive)
        registers.write(to: &archive)
        archive.write(stackPointerIsCurrent)
        archive.write(predecessor)
    }
}

extension TraceCheckpoints {
    init(from archive: inout TraceIndexArchive.Reading) throws {
        entries = try archive.readArray()
        offsets = try archive.readArray()
        values = try archive.readArray()
        written = try archive.readArray()
        registerCount = try archive.read()
    }

    func write(to archive: inout TraceIndexArchive.Writing) {
        archive.write(entries)
        archive.write(offsets)
        archive.write(values)
        archive.write(written)
        archive.write(registerCount)
    }
}

extension CallTreeBuilder {
    init(from archive: inout TraceIndexArchive.Reading) throws {
        table = try CallTable(from: &archive)
        frames = try archive.readArray()
        bottomStackPointer = try archive.read()
    }

    func write(to archive: inout TraceIndexArchive.Writing) {
        table.write(to: &archive)
        archive.write(frames)
        archive.write(bottomStackPointer)
    }
}

extension CallTable {
    fileprivate init(from archive: inout TraceIndexArchive.Reading) throws {
        starts = try archive.readArray()
        ends = try archive.readArray()
        parents = try archive.readArray()
        depths = try archive.readArray()
        nameIDs = try archive.readArray()
        ancestorEnds = try archive.readArray()
        ancestorNameIDs = try archive.readArray()
        deepest = try archive.read()
    }

    fileprivate func write(to archive: inout TraceIndexArchive.Writing) {
        archive.write(starts)
        archive.write(ends)
        archive.write(parents)
        archive.write(depths)
        archive.write(nameIDs)
        archive.write(ancestorEnds)
        archive.write(ancestorNameIDs)
        archive.write(deepest)
    }
}

extension SampleRecordIndex {
    init(from archive: inout TraceIndexArchive.Reading) throws {
        entries = try archive.readArray()
        offsets = try archive.readArray()
        ids = try archive.readArray()
    }

    func write(to archive: inout TraceIndexArchive.Writing) {
        archive.write(entries)
        archive.write(offsets)
        archive.write(ids)
    }
}

extension PatchRecordIndex {
    init(from archive: inout TraceIndexArchive.Reading) throws {
        entries = try archive.readArray()
        ids = try archive.readArray()
    }

    func write(to archive: inout TraceIndexArchive.Writing) {
        archive.write(entries)
        archive.write(ids)
    }
}

extension SyscallSiteIndex {
    init(from archive: inout TraceIndexArchive.Reading) throws {
        entries = try archive.readArray()
    }

    func write(to archive: inout TraceIndexArchive.Writing) {
        archive.write(entries)
    }
}

extension RegisterFile {
    init(from archive: inout TraceIndexArchive.Reading) throws {
        values = try archive.readArray()
        written = try archive.readArray()
    }

    func write(to archive: inout TraceIndexArchive.Writing) {
        archive.write(values)
        archive.write(written)
    }
}
