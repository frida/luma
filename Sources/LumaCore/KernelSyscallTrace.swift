import Foundation
import Frida

/// Passive, host-side kernel syscall tracing for one device, driven over its
/// `syscall-trace` service, which iOS, Android and Linux devices implement. It
/// sees every thread of a target process, including ones created outside
/// pthread and thus invisible to in-target enumeration, and perturbs nothing in
/// the target.
///
/// One service per device: the service is device-wide and tracing is scoped by
/// pid, so nodes on the same device share it and add or drop their own pid.
@MainActor
public final class KernelSyscallTrace {
    public struct Record: Sendable {
        public enum Phase: String, Sendable {
            case enter
            case exit
            case complete
        }

        public let phase: Phase
        public let pid: UInt32
        public let tid: UInt64
        public let number: Int32
        public let name: String
        public let arguments: [UInt64]
        public let returnValue: Int64?
        public let paths: [String]
        public let stackID: Int
        public let mapGen: Int

        func completed(by exit: Record) -> Record {
            Record(
                phase: .complete, pid: pid, tid: tid, number: number, name: name,
                arguments: arguments, returnValue: exit.returnValue, paths: paths + exit.paths,
                stackID: stackID >= 0 ? stackID : exit.stackID, mapGen: stackID >= 0 ? mapGen : exit.mapGen)
        }

        func isExit(of entry: Record) -> Bool {
            phase == .exit && entry.phase == .enter && tid == entry.tid && number == entry.number
        }
    }

    public struct Frame: Sendable {
        public let address: UInt64
        public let module: String?
        public let offset: UInt64?
    }

    public var onRecord: (@MainActor (Record) -> Void)?

    private let device: Device
    private var service: Service?
    private var targets: Set<UInt32> = []
    private var pump: Task<Void, Never>?
    private var draining = false
    private var drainAgain = false

    public init(device: Device) {
        self.device = device
    }

    public var isTracing: Bool { !targets.isEmpty }

    public func addTarget(pid: UInt32) async throws {
        let service = try await acquire()
        guard targets.insert(pid).inserted else { return }
        do {
            _ = try await service.request(parameters: ["type": "add-targets", "pids": [Int(pid)]])
        } catch {
            targets.remove(pid)
            throw error
        }
    }

    public func removeTarget(pid: UInt32) async {
        guard targets.remove(pid) != nil, let service else { return }
        _ = try? await service.request(parameters: ["type": "remove-targets", "pids": [Int(pid)]])
        if targets.isEmpty {
            await shutdown()
        }
    }

    public func shutdown() async {
        pump?.cancel()
        pump = nil
        targets.removeAll()
        let service = service
        self.service = nil
        if let service {
            try? await service.cancel()
        }
    }

    private func acquire() async throws -> Service {
        if let service { return service }

        let service = try await device.openService(address: "syscall-trace")
        try await service.activate()
        self.service = service

        pump = Task { @MainActor [weak self] in
            for await event in service.events {
                guard let self else { return }
                guard case .message(let message) = event else { continue }
                if (message as? [String: Any])?["type"] as? String == "events-available" {
                    await self.drain()
                }
            }
        }

        return service
    }

    private func drain() async {
        if draining {
            drainAgain = true
            return
        }
        draining = true
        defer { draining = false }

        repeat {
            drainAgain = false
            guard let service else { return }

            var more = true
            while more {
                if Task.isCancelled { return }

                let reply: Any
                do {
                    reply = try await service.request(parameters: ["type": "read-events"])
                } catch {
                    return
                }
                guard let dict = reply as? [String: Any] else { return }

                let abiByPID = Self.abiByPID(dict["processes"])
                let events = dict["events"] as? [Any] ?? []
                let records = events.compactMap { ($0 as? [Any]).flatMap { Self.decode($0, abiByPID: abiByPID) } }
                for record in Self.pairingEntriesWithExits(records) {
                    onRecord?(record)
                }

                more = !events.isEmpty && (dict["status"] as? String) == "more"
            }
        } while drainAgain
    }

    private static func pairingEntriesWithExits(_ records: [Record]) -> [Record] {
        var paired: [Record] = []
        for record in records {
            if let previous = paired.last, record.isExit(of: previous) {
                paired[paired.count - 1] = previous.completed(by: record)
            } else {
                paired.append(record)
            }
        }
        return paired
    }

    private static func abiByPID(_ processes: Any?) -> [UInt32: String] {
        var result: [UInt32: String] = [:]
        for case let pair as [Any] in (processes as? [Any] ?? []) where pair.count >= 2 {
            if let pid = u32(pair[0]), let abi = pair[1] as? String {
                result[pid] = abi
            }
        }
        return result
    }

    private static func decode(_ row: [Any], abiByPID: [UInt32: String]) -> Record? {
        guard row.count >= 8,
            let phaseRaw = row[0] as? String,
            let phase = Record.Phase(rawValue: phaseRaw),
            let tid = u64(row[2]),
            let pid = u32(row[3]),
            let number = i32(row[4])
        else { return nil }

        var arguments: [UInt64] = []
        var returnValue: Int64?
        switch phase {
        case .enter:
            arguments = (row[7] as? [Any] ?? []).compactMap(u64)
        case .exit:
            returnValue = i64(row[7])
        case .complete:
            return nil
        }

        var paths: [String] = []
        if row.count >= 9, let attachments = row[8] as? [Any] {
            for case let attachment as [Any] in attachments where attachment.count >= 2 {
                if let path = string(attachment[1]) { paths.append(path) }
            }
        }

        let abi = abiByPID[pid] ?? "native"
        let name = signatureName(number: number, abi: abi)

        let stackID = i64(row[5]).map { Int($0) } ?? -1
        let mapGen = i64(row[6]).map { Int($0) } ?? -1

        return Record(
            phase: phase, pid: pid, tid: tid, number: number, name: name,
            arguments: arguments, returnValue: returnValue, paths: paths,
            stackID: stackID, mapGen: mapGen)
    }

    /// Resolve the user-space backtrace for a captured syscall, through the
    /// service's own cached stacks and module map (`mapGen`), so it answers
    /// even after the target exits -- which these targets tend to do fast.
    public func resolveBacktrace(stackID: Int, mapGen: Int, pid: UInt32) async -> [Frame] {
        guard stackID >= 0, let service else { return [] }

        let addresses: [UInt64]
        do {
            let reply = try await service.request(parameters: ["type": "resolve-stacks", "ids": [stackID]])
            guard let dict = reply as? [String: Any],
                let stacks = dict["stacks"] as? [Any],
                let first = stacks.first as? [Any]
            else { return [] }
            addresses = first.compactMap(Self.u64)
        } catch {
            return []
        }
        guard !addresses.isEmpty else { return [] }

        let symbols: [String: Any]
        do {
            nonisolated(unsafe) let parameters: [String: Any] = [
                "type": "resolve-symbols",
                "pid": Int(pid),
                "gen": mapGen,
                "addresses": addresses.map { $0 as Any },
            ]
            let reply = try await service.request(parameters: parameters)
            guard let dict = reply as? [String: Any] else {
                return addresses.map { Frame(address: $0, module: nil, offset: nil) }
            }
            symbols = dict
        } catch {
            return addresses.map { Frame(address: $0, module: nil, offset: nil) }
        }

        let modules = symbols["modules"] as? [Any] ?? []
        let entries = symbols["symbols"] as? [Any] ?? []

        return addresses.enumerated().map { index, address in
            guard index < entries.count, let pair = entries[index] as? [Any], pair.count >= 2,
                let moduleIndex = Self.u32(pair[0]), moduleIndex != 0xFFFF_FFFF, Int(moduleIndex) < modules.count,
                let moduleEntry = modules[Int(moduleIndex)] as? [Any], let path = moduleEntry.first as? String,
                let offset = Self.u64(pair[1])
            else {
                return Frame(address: address, module: nil, offset: nil)
            }
            let base = path.split(separator: "/").last.map(String.init) ?? path
            return Frame(address: address, module: base, offset: offset)
        }
    }

    private static func signatureName(number: Int32, abi: String) -> String {
        let definition: SyscallSignatureCatalog.Definition?
        if abi.hasPrefix("linux") {
            definition = abi.contains("arm64")
                ? SyscallSignatureCatalog.linuxArm64[Int(number)]
                : SyscallSignatureCatalog.linuxX64[Int(number)]
        } else if number < 0 {
            definition = SyscallSignatureCatalog.darwinMachTraps[Int(-number)]
        } else {
            definition = SyscallSignatureCatalog.darwinBSD[Int(number)]
        }
        return definition?.name ?? "syscall_\(number)"
    }

    private static func u64(_ value: Any) -> UInt64? {
        switch value {
        case let v as UInt64: return v
        case let v as UInt32: return UInt64(v)
        case let v as Int64: return v >= 0 ? UInt64(v) : UInt64(bitPattern: v)
        case let v as Int32: return UInt64(bitPattern: Int64(v))
        case let v as Int: return UInt64(bitPattern: Int64(v))
        default: return nil
        }
    }

    private static func i64(_ value: Any) -> Int64? {
        switch value {
        case let v as Int64: return v
        case let v as Int32: return Int64(v)
        case let v as Int: return Int64(v)
        case let v as UInt64: return Int64(bitPattern: v)
        case let v as UInt32: return Int64(v)
        default: return nil
        }
    }

    private static func u32(_ value: Any) -> UInt32? {
        switch value {
        case let v as UInt32: return v
        case let v as UInt64: return UInt32(truncatingIfNeeded: v)
        case let v as Int32: return UInt32(bitPattern: v)
        case let v as Int64: return UInt32(truncatingIfNeeded: v)
        case let v as Int: return UInt32(truncatingIfNeeded: v)
        default: return nil
        }
    }

    private static func i32(_ value: Any) -> Int32? {
        switch value {
        case let v as Int32: return v
        case let v as Int64: return Int32(truncatingIfNeeded: v)
        case let v as Int: return Int32(truncatingIfNeeded: v)
        case let v as UInt32: return Int32(bitPattern: v)
        case let v as UInt64: return Int32(truncatingIfNeeded: v)
        default: return nil
        }
    }

    private static func string(_ value: Any) -> String? {
        if let s = value as? String { return s.isEmpty ? nil : s }
        if let bytes = value as? [UInt8] {
            let trimmed = bytes.prefix { $0 != 0 }
            return trimmed.isEmpty ? nil : String(decoding: trimmed, as: UTF8.self)
        }
        return nil
    }
}
