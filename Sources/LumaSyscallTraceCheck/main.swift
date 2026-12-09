import Foundation
import Frida
import LumaCore

struct Options {
    var program = ""
    var deviceID: String?
    var mode = Mode.baseline
    var duration: Duration = .seconds(6)
    var dumpPath: String?
    var tracesKernel = true

    enum Mode: String {
        case baseline
        case attached
        case attachedMinimal = "attached-minimal"
        case stalked
    }

    static let usage = """
        usage: LumaSyscallTraceCheck <program> [--device <id>] [--mode baseline|attached|attached-minimal|stalked]
                                     [--seconds <n>] [--dump <path>] [--no-kernel-trace]
        """

    static func parse(_ arguments: [String]) -> Options? {
        var options = Options()
        var remaining = arguments[...]
        while let argument = remaining.popFirst() {
            switch argument {
            case "--device":
                guard let id = remaining.popFirst() else { return nil }
                options.deviceID = id
            case "--mode":
                guard let mode = remaining.popFirst().flatMap(Mode.init(rawValue:)) else { return nil }
                options.mode = mode
            case "--seconds":
                guard let seconds = remaining.popFirst().flatMap(Double.init) else { return nil }
                options.duration = .seconds(seconds)
            case "--dump":
                guard let path = remaining.popFirst() else { return nil }
                options.dumpPath = path
            case "--no-kernel-trace":
                options.tracesKernel = false
            default:
                guard options.program.isEmpty, !argument.hasPrefix("-") else { return nil }
                options.program = argument
            }
        }
        return options.program.isEmpty ? nil : options
    }
}

let followingThreadsScript = """
    const [mainThread] = Process.enumerateThreads();
    let observing = false;
    Process.attachThreadObserver({
      onAdded(thread) {
        if (observing) {
          follow(thread.id);
        }
      },
    });
    observing = true;
    follow(mainThread.id);

    function follow(id) {
      try {
        Stalker.follow(id);
        send({ following: id });
      } catch (e) {
        send({ failedToFollow: id, reason: e.message });
      }
    }
    """

let inspectionSyscalls: Set<String> = [
    "csops", "csops_audittoken", "sysctl", "sysctlbyname", "proc_info", "ptrace", "shared_region_check_np", "getppid",
]

@MainActor
final class RecordCollector {
    private(set) var records: [KernelSyscallTrace.Record] = []

    func add(_ record: KernelSyscallTrace.Record) {
        records.append(record)
    }
}

@MainActor
func run(_ options: Options) async throws {
    let device = try await findDevice(id: options.deviceID)
    let collector = RecordCollector()
    let trace = KernelSyscallTrace(device: device)
    trace.onRecord = { collector.add($0) }

    note("spawning \(options.program) on \(device.name), \(options.mode.rawValue)")
    let pid = try await device.spawn(program: options.program)
    if options.tracesKernel {
        try await trace.addTarget(pid: UInt32(pid))
    }
    let script = try await instrument(pid: pid, on: device, as: options.mode)

    try await device.resume(pid: pid)
    try await Task.sleep(for: options.duration)
    try? await script?.unload()
    if options.tracesKernel {
        await trace.shutdown()
    }

    note("captured \(collector.records.count) records")
    if let dumpPath = options.dumpPath {
        try listing(of: collector.records).write(toFile: dumpPath, atomically: true, encoding: .utf8)
        note("wrote \(dumpPath)")
    }
    for (thread, counts) in inspectionCounts(in: collector.records).sorted(by: { $0.key < $1.key }) {
        note("thread \(thread) inspected with \(counts.sorted { $0.key < $1.key }.map { "\($0.key) ×\($0.value)" }.joined(separator: ", "))")
    }
}

@MainActor
func findDevice(id: String?) async throws -> Device {
    let manager = DeviceManager()
    let search = Task { @MainActor () -> Device? in
        for await snapshot in await manager.snapshots() {
            if let device = snapshot.first(where: { device in id.map { device.id == $0 } ?? (device.type == .usb) }) {
                return device
            }
        }
        return nil
    }
    let deadline = Task {
        try await Task.sleep(for: .seconds(12))
        search.cancel()
    }
    defer { deadline.cancel() }
    guard let device = await search.value else {
        throw CheckError(description: id.map { "no device \($0)" } ?? "no USB device")
    }
    return device
}

@MainActor
func instrument(pid: UInt, on device: Device, as mode: Options.Mode) async throws -> Script? {
    let session: Session
    switch mode {
    case .baseline:
        return nil
    case .attached, .stalked:
        session = try await device.attach(pid: pid)
    case .attachedMinimal:
        session = try await device.attach(
            pid: pid, realm: .native, exceptor: .off, unwindBroker: false, exitMonitor: false, threadSuspendMonitor: false)
    }
    let script = try await session.createScript(source: mode == .stalked ? followingThreadsScript : "")
    Task { @MainActor in
        for await event in script.events {
            if case .message(let message, _) = event {
                note("agent: \(message)")
            }
        }
    }
    try await script.load()
    return script
}

func listing(of records: [KernelSyscallTrace.Record]) -> String {
    records.enumerated().map { position, record in
        let arguments = "(" + record.arguments.prefix(4).map { "0x" + String($0, radix: 16) }.joined(separator: ", ") + ")"
        let result = record.returnValue.map { " = \($0)" } ?? ""
        let paths = record.paths.isEmpty ? "" : "\t" + record.paths.joined(separator: ",")
        let call = record.phase == .exit ? result : arguments + result
        return "\(position)\t\(record.tid)\t\(record.phase.rawValue)\t\(record.number)\t\(record.name)\t\(call)\(paths)\n"
    }.joined()
}

func inspectionCounts(in records: [KernelSyscallTrace.Record]) -> [UInt64: [String: Int]] {
    var counts: [UInt64: [String: Int]] = [:]
    for record in records where record.phase != .exit && inspectionSyscalls.contains(record.name) {
        counts[record.tid, default: [:]][record.name, default: 0] += 1
    }
    return counts
}

func note(_ message: String) {
    FileHandle.standardError.write(Data("\(message)\n".utf8))
}

struct CheckError: Swift.Error, CustomStringConvertible {
    let description: String
}

guard let options = Options.parse(Array(CommandLine.arguments.dropFirst())) else {
    note(Options.usage)
    exit(2)
}
do {
    try await run(options)
} catch {
    note("FAIL: \(error)")
    exit(1)
}
