import Foundation
import Frida

/// How Luma attaches the Frida agent to a target, independent of whether the
/// target was spawned or attached to while already running. The defaults match
/// Frida's own, so a session that never touches these behaves as before.
public struct SessionOptions: Codable, Sendable, Equatable {
    public var realm: Realm
    public var exceptor: Exceptor
    public var exitMonitor: Bool
    public var threadSuspendMonitor: Bool
    public var unwindBroker: Bool
    public var persistTimeout: UInt
    public var kernelSyscallTrace: Bool
    public var excludedSyscalls: [String]

    public init(
        realm: Realm = .native,
        exceptor: Exceptor = .full,
        exitMonitor: Bool = true,
        threadSuspendMonitor: Bool = true,
        unwindBroker: Bool = true,
        persistTimeout: UInt = 0,
        kernelSyscallTrace: Bool = false,
        excludedSyscalls: [String] = []
    ) {
        self.realm = realm
        self.exceptor = exceptor
        self.exitMonitor = exitMonitor
        self.threadSuspendMonitor = threadSuspendMonitor
        self.unwindBroker = unwindBroker
        self.persistTimeout = persistTimeout
        self.kernelSyscallTrace = kernelSyscallTrace
        self.excludedSyscalls = excludedSyscalls
    }

    public init(from decoder: Decoder) throws {
        let fallback = SessionOptions()
        let container = try decoder.container(keyedBy: CodingKeys.self)
        realm = try container.decodeIfPresent(Realm.self, forKey: .realm) ?? fallback.realm
        exceptor = try container.decodeIfPresent(Exceptor.self, forKey: .exceptor) ?? fallback.exceptor
        exitMonitor = try container.decodeIfPresent(Bool.self, forKey: .exitMonitor) ?? fallback.exitMonitor
        threadSuspendMonitor =
            try container.decodeIfPresent(Bool.self, forKey: .threadSuspendMonitor) ?? fallback.threadSuspendMonitor
        unwindBroker = try container.decodeIfPresent(Bool.self, forKey: .unwindBroker) ?? fallback.unwindBroker
        persistTimeout = try container.decodeIfPresent(UInt.self, forKey: .persistTimeout) ?? fallback.persistTimeout
        kernelSyscallTrace =
            try container.decodeIfPresent(Bool.self, forKey: .kernelSyscallTrace) ?? fallback.kernelSyscallTrace
        excludedSyscalls =
            try container.decodeIfPresent([String].self, forKey: .excludedSyscalls) ?? fallback.excludedSyscalls
    }

    public var isDefault: Bool { self == SessionOptions() }
}
