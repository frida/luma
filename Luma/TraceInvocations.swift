import LumaCore

nonisolated extension TraceFunctionCalls {
    func call(_ navigation: CallNavigation, from position: Int) -> Int? {
        switch navigation {
        case .parent: parent(ofCallAt: position)
        case .firstChild: firstChild(ofCallAt: position)
        case .previousSibling: previousSibling(ofCallAt: position)
        case .nextSibling: nextSibling(ofCallAt: position)
        }
    }

    func ancestry(ofCallAt position: Int) -> [Int] {
        Array(sequence(first: position) { parent(ofCallAt: $0) }).reversed()
    }

    func calls(namedLike position: Int, limit: Int) -> (positions: [Int], total: Int) {
        let nameID = functionNameID(ofCallAt: position)
        var positions: [Int] = []
        var total = 0
        for candidate in indices where candidate != position && functionNameID(ofCallAt: candidate) == nameID {
            total += 1
            if positions.count < limit {
                positions.append(candidate)
            }
        }
        return (positions, total)
    }

    func firstCall(named name: String) -> Int? {
        indices.first { functionName(forID: functionNameID(ofCallAt: $0)) == name }
    }

    func firstChild(ofCallAt position: Int) -> Int? {
        children(ofCallAt: position).first { _ in true }
    }

    func previousSibling(ofCallAt position: Int) -> Int? {
        guard let parent = parent(ofCallAt: position) else { return nil }
        var previous: Int?
        for child in children(ofCallAt: parent) {
            if child == position {
                return previous
            }
            previous = child
        }
        return nil
    }

    func nextSibling(ofCallAt position: Int) -> Int? {
        guard let parent = parent(ofCallAt: position) else { return nil }
        return children(ofCallAt: parent).first { $0 > position }
    }
}

nonisolated extension ITraceReader {
    func callIndex(anchoredAt anchor: CallAnchor) -> Int? {
        guard let innermost = callIndex(containing: anchor.startIndex) else { return nil }
        return enclosingCalls(from: innermost).dropFirst(anchor.levelAboveInnermost).first { _ in true }
    }

    func walkInvocation(ofCallAt position: Int, _ visit: (InvocationStep) -> Void) {
        _ = walkInvocation(ofCallAt: position, ownEntryLimit: .max, visit)
    }

    func walkInvocation(ofCallAt position: Int, ownEntryLimit: Int, _ visit: (InvocationStep) -> Void) -> InvocationCoverage {
        let calls = functionCalls
        var ownEntriesRead = 0
        var cursor = calls[position].startIndex

        func readOwnEntries(upTo end: Int) -> InvocationCoverage {
            let available = end - cursor
            let wanted = min(available, ownEntryLimit - ownEntriesRead)
            for chunkStart in stride(from: cursor, to: cursor + wanted, by: Self.invocationReadChunk) {
                let chunk = chunkStart..<min(chunkStart + Self.invocationReadChunk, cursor + wanted)
                for (offset, entry) in entries(in: chunk).enumerated() {
                    visit(.block(entryIndex: chunk.lowerBound + offset, entry: entry))
                }
            }
            ownEntriesRead += wanted
            return wanted < available ? .truncated(ownEntriesShown: ownEntriesRead) : .complete
        }

        for child in calls.children(ofCallAt: position) {
            let childCall = calls[child]
            if case .truncated(let shown) = readOwnEntries(upTo: childCall.startIndex) {
                return .truncated(ownEntriesShown: shown)
            }
            visit(.callee(child))
            cursor = childCall.endIndex
        }
        return readOwnEntries(upTo: calls[position].endIndex)
    }

    private static let invocationReadChunk = 65_536

    fileprivate func enclosingCalls(from position: Int) -> UnfoldFirstSequence<Int> {
        sequence(first: position) { functionCalls.parent(ofCallAt: $0) }
    }
}

nonisolated enum CallNavigation {
    case parent
    case firstChild
    case previousSibling
    case nextSibling
}

nonisolated struct CallAnchor {
    let startIndex: Int
    let levelAboveInnermost: Int

    init(callAt position: Int, in reader: ITraceReader) {
        startIndex = reader.functionCalls[position].startIndex
        levelAboveInnermost = reader.enclosingCalls(from: reader.callIndex(containing: startIndex)!).prefix { $0 != position }.count
    }
}

nonisolated enum InvocationStep {
    case block(entryIndex: Int, entry: TraceEntry)
    case callee(Int)
}

nonisolated enum InvocationCoverage {
    case complete
    case truncated(ownEntriesShown: Int)
}
