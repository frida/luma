import Foundation

public struct KernelSyscallEvent: Sendable {
    public let name: String
    public let stack: Stack?

    public struct Stack: Sendable, Hashable {
        public let id: Int
        public let mapGen: Int
    }
}

extension RuntimeEvent {
    public var kernelSyscall: KernelSyscallEvent? {
        guard case .kernelSyscall = source, case .raw(let raw, _) = payload, let message = raw as? [String: Any],
            let name = message["name"] as? String
        else { return nil }
        let stack = (message["stack_id"] as? Int).flatMap { id in
            (message["map_gen"] as? Int).map { KernelSyscallEvent.Stack(id: id, mapGen: $0) }
        }
        return KernelSyscallEvent(name: name, stack: stack)
    }
}
