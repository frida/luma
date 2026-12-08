public struct BacktraceFrame: Sendable, Hashable {
    public let address: UInt64
    public let description: String

    public init(address: UInt64, description: String) {
        self.address = address
        self.description = description
    }
}
