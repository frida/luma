import Foundation

extension Engine {
    public func traceOverview(sessionID: UUID, traceID: UUID) async throws -> String {
        let (trace, reader) = try await openTrace(withID: traceID, in: sessionID)
        let calls = reader.functionCalls
        var lines = [
            trace.displayName,
            "\(reader.entryCount) blocks executed in \(calls.count) function calls, nested up to \(calls.maximumDepth) deep.",
        ]
        if let scope = trace.scope.summary {
            lines.append("Scope: \(scope)")
        }
        if reader.syscallCount > 0 {
            lines.append("\(reader.syscallCount) syscalls.")
        }
        if reader.sampleHitCount > 0 {
            lines.append("\(reader.sampleHitCount) sample hits.")
        }
        if let patchHitSummary = reader.patchHitSummary {
            lines.append(patchHitSummary)
        }
        if trace.hasLosses {
            lines.append("Incomplete: \(trace.lostSummary)")
        }
        lines += ["", "Functions by the blocks they executed themselves:"]
        lines += calls.functionTotals(ownEntryCounts: calls.ownEntryCounts())
            .sorted { $0.ownEntryCount > $1.ownEntryCount }
            .prefix(Self.overviewFunctionCount)
            .map { "  \(calls.functionName(forID: $0.nameID)): \($0.ownEntryCount) blocks in \($0.callCount) calls" }
        return lines.joined(separator: "\n")
    }

    public func traceInstructionOverview(sessionID: UUID, traceID: UUID, address: UInt64) async throws -> String {
        let (trace, reader) = try await openTrace(withID: traceID, in: sessionID)
        guard let block = reader.block(containing: address) else { throw TraceOverviewError.notExecuted(address, trace.displayName) }
        let disassembler = TraceDisassembler(reader: reader, processInfo: session(id: sessionID)!.processInfo!, liveNode: node(forSessionID: sessionID))
        let listing = await disassembler.disassemble(at: block.address, size: block.size, appearance: .light).plainText
        return [
            "In \(reader.functionCalls.functionName(forID: block.functionNameID)), as \(trace.displayName) recorded it.",
            "Its block, with the instruction marked:",
            "",
            Self.marking(address, in: listing),
        ].joined(separator: "\n")
    }

    private static let overviewFunctionCount = 10

    private func openTrace(withID traceID: UUID, in sessionID: UUID) async throws -> (ITrace, ITraceReader) {
        guard let trace = tracesBySession[sessionID]?.first(where: { $0.id == traceID }) else { throw TraceOverviewError.unknownTrace }
        return (trace, try await openTrace(trace))
    }

    private static func marking(_ address: UInt64, in listing: String) -> String {
        listing.split(separator: "\n", omittingEmptySubsequences: false)
            .map { line in (firstAddress(in: line) == address ? "=> " : "   ") + line }
            .joined(separator: "\n")
    }

    private static func firstAddress(in line: Substring) -> UInt64? {
        line.firstMatch(of: /0x([0-9a-fA-F]+)/).flatMap { UInt64($0.1, radix: 16) }
    }
}

enum TraceOverviewError: LocalizedError {
    case unknownTrace
    case notExecuted(UInt64, String)

    var errorDescription: String? {
        switch self {
        case .unknownTrace:
            "The trace is not in this session."
        case .notExecuted(let address, let traceName):
            "\(HexAddress.string(address)) was not executed in \(traceName)."
        }
    }
}
