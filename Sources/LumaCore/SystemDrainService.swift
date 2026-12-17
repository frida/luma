import Frida

/// Shared out-of-process itrace drainer. One script attached to the device's
/// system session (PID 0) drains every target's ringbuffer, keyed by session
/// id. Whether the system session can be had is fixed per device, so a single
/// denial disqualifies system draining for the whole device.
@MainActor
public final class SystemDrainService {
    private let device: Device
    private let agentSource: String
    private var session: Session?
    private var script: Script?
    private var acquisition: Task<Script?, Never>?

    public init(device: Device, agentSource: String) {
        self.device = device
        self.agentSource = agentSource
    }

    func openBuffer(sessionId: String, location: String) async -> Bool {
        guard let script = await acquire() else { return false }
        do {
            try await script.exports.openBuffer(sessionId, location)
            return true
        } catch {
            return false
        }
    }

    func drain(sessionId: String) async throws -> [UInt8]? {
        try await script?.exports.drain(sessionId) as? [UInt8]
    }

    func lost(sessionId: String) async -> Int {
        (try? await script?.exports.getLost(sessionId)) as? Int ?? 0
    }

    func close(sessionId: String) async throws {
        _ = try await script?.exports.close(sessionId)
    }

    func trackSymbols(pid: UInt) async -> Bool {
        do {
            try await script?.exports.trackSymbols(Int(pid))
            return true
        } catch {
            return false
        }
    }

    func symbolicate(pid: UInt, addresses: [String]) async throws -> Any? {
        try await script?.exports.symbolicate(Int(pid), addresses)
    }

    func moduleBase(named name: String) async -> UInt64? {
        let base = (try? await script?.exports.moduleBase(name)) as? String
        return base.flatMap(ITraceDecoder.parseHexAddress)
    }

    func readSharedCache(at address: UInt64, count: Int) async -> [UInt8]? {
        (try? await script?.exports.readSharedCache(String(format: "0x%llx", address), count)) as? [UInt8]
    }

    func untrackSymbols(pid: UInt) async {
        _ = try? await script?.exports.untrackSymbols(Int(pid))
    }

    func shutdown() async {
        if let script {
            try? await script.unload()
            self.script = nil
        }
        if let session {
            try? await session.detach()
            self.session = nil
        }
        acquisition = nil
    }

    private static let drainablePlatforms: Set<String> = ["darwin", "linux"]

    private func acquire() async -> Script? {
        let acquisition = self.acquisition ?? Task { await attachScript() }
        self.acquisition = acquisition
        return await acquisition.value
    }

    private func attachScript() async -> Script? {
        do {
            guard let system = SystemParameters(raw: try await device.querySystemParameters()),
                Self.drainablePlatforms.contains(system.platform),
                system.access == .full
            else {
                return nil
            }

            let sysSession = try await device.attach(pid: 0)
            let sysScript = try await sysSession.createScript(
                source: agentSource,
                name: "itrace-drain",
                runtime: .qjs
            )
            try await sysScript.load()

            session = sysSession
            script = sysScript
            return sysScript
        } catch {
            return nil
        }
    }
}
