public struct TraceModuleActivity: Sendable, Identifiable {
    public let path: String?
    public let functions: [TraceFunctionActivity]

    public var id: String { path ?? "" }

    public var name: String? {
        guard let path else { return nil }
        let separator = path.lastIndex { $0 == "/" || $0 == "\\" }
        return String(separator.map { path[path.index(after: $0)...] } ?? path[...])
    }

    public var firstCall: Int { functions[0].firstCall }

    public var callCount: Int { functions.reduce(0) { $0 + $1.callCount } }
}

public struct TraceFunctionActivity: Sendable, Identifiable {
    public let name: String
    public let firstCall: Int
    public let callCount: Int

    public var id: Int { firstCall }

    public var shortName: String {
        ITraceDecoder.unqualifiedSymbol(of: name)
    }
}
