import Foundation

public struct TraceSetup: Codable, Equatable, Sendable {
    public var scope: TraceScope
    public var registers: TraceRegisterRecording
    public var syscallArguments: TraceSyscallArguments
    public var threadBuffer: TraceBuffer
    public var threadCoverage: TraceThreadCoverage
    public var tracesFromModuleLoad: String?
    public var codeCache: TraceCodeCache
    public var registerSamples: [TraceRegisterSample]
    public var samples: [TraceSample]
    public var patches: [TracePatch]

    public init(
        scope: TraceScope = TraceScope(), registers: TraceRegisterRecording = .all, syscallArguments: TraceSyscallArguments = .off,
        threadBuffer: TraceBuffer = TraceBuffer(), threadCoverage: TraceThreadCoverage = .chosen, tracesFromModuleLoad: String? = nil, codeCache: TraceCodeCache = .off,
        registerSamples: [TraceRegisterSample] = [], samples: [TraceSample] = [], patches: [TracePatch] = []
    ) {
        self.scope = scope
        self.registers = registers
        self.syscallArguments = syscallArguments
        self.threadBuffer = threadBuffer
        self.threadCoverage = threadCoverage
        self.tracesFromModuleLoad = tracesFromModuleLoad
        self.codeCache = codeCache
        self.registerSamples = registerSamples
        self.samples = samples
        self.patches = patches
    }

    private enum CodingKeys: String, CodingKey {
        case scope
        case registers
        case syscallArguments = "syscall_arguments"
        case threadBuffer = "thread_buffer"
        case threadCoverage = "thread_coverage"
        case tracesFromModuleLoad = "traces_from_module_load"
        case codeCache = "code_cache"
        case registerSamples = "register_samples"
        case samples
        case patches
    }

    public init(from decoder: Decoder) throws {
        try decoder.refuseUnknownKeys(CodingKeys.self)
        let c = try decoder.container(keyedBy: CodingKeys.self)
        scope = try c.decode(TraceScope.self, forKey: .scope)
        registers = try c.decodeIfPresent(TraceRegisterRecording.self, forKey: .registers) ?? .all
        syscallArguments = try c.decode(TraceSyscallArguments.self, forKey: .syscallArguments)
        threadBuffer = try c.decode(TraceBuffer.self, forKey: .threadBuffer)
        threadCoverage = try c.decodeIfPresent(TraceThreadCoverage.self, forKey: .threadCoverage) ?? .chosen
        tracesFromModuleLoad = try c.decodeIfPresent(String.self, forKey: .tracesFromModuleLoad)
        codeCache = try c.decodeIfPresent(TraceCodeCache.self, forKey: .codeCache) ?? .off
        registerSamples = try c.decodeIfPresent([TraceRegisterSample].self, forKey: .registerSamples) ?? []
        samples = try c.decode([TraceSample].self, forKey: .samples)
        patches = try c.decode([TracePatch].self, forKey: .patches)
    }

    func agentJSON(syscallTable: SyscallTable?) -> JSONObject {
        let syscallSamples = syscallArguments == .sampled ? syscallTable?.argumentSamplesAgentJSON ?? [] : []
        return [
            "scope": scope.agentJSON, "registers": registers.rawValue, "codeCache": codeCache.rawValue, "registerSamples": registerSamples.map(\.agentJSON),
            "samples": samples.map(\.agentJSON) + syscallSamples, "patches": patches.map(\.agentJSON),
        ]
    }
}

public enum TraceThreadCoverage: String, Codable, CaseIterable, Sendable {
    case chosen
    case newThreads = "new-threads"
    case allThreads = "all-threads"

    public var title: String {
        switch self {
        case .chosen: "Only threads you choose"
        case .newThreads: "New threads as they start"
        case .allThreads: "Every thread, from the start"
        }
    }

    public var explanation: String {
        switch self {
        case .chosen:
            "Threads are traced as you start traces on them."
        case .newThreads:
            "Arms a thread trace on the thread-creation path, before the thread runs, so a thread that inspects the process and acts within its first instants is caught."
        case .allThreads:
            "Traces every thread the process has when the tracer loads, and every thread it starts. Spawn with this set to trace a process from its first instruction, without pausing it first."
        }
    }

    var agentValue: String? {
        switch self {
        case .chosen: nil
        case .newThreads: "new"
        case .allThreads: "all"
        }
    }
}

public enum TraceRegisterRecording: String, Codable, CaseIterable, Sendable {
    case all
    case syscalls

    public static let explanation =
        "When off, only what syscalls are made with and return is recorded, along with the stack pointer at calls and returns and any register samples, which makes traces several times smaller."

    public static let absentValuesTitle = "No register values here"
    public static let absentValuesReason =
        "This trace was recorded without register values, keeping only those of syscalls, the stack pointer at calls and returns, and register samples."
}

public enum TraceCodeCache: String, Codable, CaseIterable, Sendable {
    case off
    case onDisk = "on-disk"

    public static let explanation =
        "Keeps the code Stalker compiles in the target's temporary directory, so later traces of the same code start several times faster. Where Stalker supports it."
}

public enum TraceSyscallArguments: String, Codable, CaseIterable, Sendable {
    case off
    case sampled

    public static let explanation =
        "Reads the paths, sysctl MIBs and sysctl names that syscalls are given, as traced code makes them. Syscalls are named either way."
    public static let unavailable = "Not available for this process\u{2019}s OS and architecture."
}

public struct TraceScope: Codable, Equatable, Sendable {
    public var selection: TraceScopeSelection
    public var targets: [TraceScopeTarget]
    public var execution: TraceScopeExecution

    public init(selection: TraceScopeSelection = .everything, targets: [TraceScopeTarget] = [], execution: TraceScopeExecution = .followed) {
        self.selection = selection
        self.targets = targets
        self.execution = execution
    }

    public var summary: String? {
        let execution = self.execution == .native ? ", native" : ""
        switch selection {
        case .everything: return nil
        case .include: return (targets.isEmpty ? "Nothing" : "Only \(targetsSummary)") + execution
        case .exclude: return (targets.isEmpty ? "Everything" : "All except \(targetsSummary)") + execution
        }
    }

    public var details: String {
        switch selection {
        case .everything:
            return "All code is traced."
        case .include, .exclude:
            let heading = selection == .include ? "Only code in:" : "All code except:"
            let lines = [heading] + targets.map { "  \($0.title)" } + [execution.explanation]
            return lines.joined(separator: "\n")
        }
    }

    private var targetsSummary: String {
        if targets.count == 1 {
            return targets[0].title
        }
        let modules = targets.filter(\.isModule).count
        let ranges = targets.count - modules
        return [
            modules > 0 ? "\(modules) module\(modules == 1 ? "" : "s")" : nil,
            ranges > 0 ? "\(ranges) range\(ranges == 1 ? "" : "s")" : nil,
        ].compactMap { $0 }.joined(separator: " and ")
    }

    private enum CodingKeys: String, CodingKey {
        case selection
        case targets
        case execution
    }

    public init(from decoder: Decoder) throws {
        try decoder.refuseUnknownKeys(CodingKeys.self)
        let c = try decoder.container(keyedBy: CodingKeys.self)
        selection = try c.decode(TraceScopeSelection.self, forKey: .selection)
        targets = try c.decode([TraceScopeTarget].self, forKey: .targets)
        execution = try c.decode(TraceScopeExecution.self, forKey: .execution)
    }

    init?(agentJSON: Any?) {
        if agentJSON is NSNull {
            self.init()
            return
        }
        guard let object = agentJSON as? JSONObject,
            let selection = (object["selection"] as? String).flatMap(TraceScopeSelection.init(rawValue:)),
            let targetObjects = object["targets"] as? [JSONObject],
            let execution = (object["execution"] as? String).flatMap(TraceScopeExecution.init(rawValue:))
        else { return nil }
        let targets = targetObjects.compactMap(TraceScopeTarget.init(agentJSON:))
        guard targets.count == targetObjects.count else { return nil }
        self.init(selection: selection, targets: targets, execution: execution)
    }

    var agentJSON: Any {
        guard selection != .everything else { return NSNull() }
        return [
            "selection": selection.rawValue,
            "targets": targets.map(\.agentJSON),
            "execution": execution.rawValue,
        ] as JSONObject
    }
}

public enum TraceScopeSelection: String, Codable, CaseIterable, Sendable {
    case everything
    case include
    case exclude

    public var title: String {
        switch self {
        case .everything: "Everything"
        case .include: "Only these"
        case .exclude: "All except these"
        }
    }
}

public enum TraceScopeTarget: Codable, Hashable, Sendable {
    case module(name: String)
    case range(start: AddressAnchor, size: UInt64)

    public var title: String {
        switch self {
        case .module(let name):
            return name
        case .range(let start, let size):
            return "\(start.displayString) (\(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .memory)))"
        }
    }

    public var isModule: Bool {
        if case .module = self { return true }
        return false
    }

    public static func range(startingAt text: String, size sizeText: String, modules: [ProcessModule]) -> TraceScopeTarget? {
        guard let start = AddressAnchor(parsing: text, modules: modules), let size = parseTraceNumber(sizeText), size > 0 else {
            return nil
        }
        return .range(start: start, size: size)
    }

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case module
        case range
    }

    private enum ModuleKeys: String, CodingKey {
        case name
    }

    private enum RangeKeys: String, CodingKey {
        case start
        case size
    }

    public init(from decoder: Decoder) throws {
        let (c, kind) = try decoder.soleKey(CodingKeys.self, of: "a scope target")
        switch kind {
        case .module:
            let module = try c.strictlyNested(ModuleKeys.self, forKey: .module)
            self = .module(name: try module.decode(String.self, forKey: .name))
        case .range:
            let range = try c.strictlyNested(RangeKeys.self, forKey: .range)
            self = .range(start: try range.decode(AddressAnchor.self, forKey: .start), size: try range.decode(UInt64.self, forKey: .size))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .module(let name):
            var module = c.nestedContainer(keyedBy: ModuleKeys.self, forKey: .module)
            try module.encode(name, forKey: .name)
        case .range(let start, let size):
            var range = c.nestedContainer(keyedBy: RangeKeys.self, forKey: .range)
            try range.encode(start, forKey: .start)
            try range.encode(size, forKey: .size)
        }
    }

    init?(agentJSON object: JSONObject) {
        switch object["type"] as? String {
        case "module":
            guard let name = object["name"] as? String else { return nil }
            self = .module(name: name)
        case "range":
            guard let startObject = object["start"] as? JSONObject,
                let start = try? AddressAnchor.fromJSON(startObject),
                let size = object["size"] as? Int
            else { return nil }
            self = .range(start: start, size: UInt64(size))
        default:
            return nil
        }
    }

    var agentJSON: JSONObject {
        switch self {
        case .module(let name): ["type": "module", "name": name]
        case .range(let start, let size): ["type": "range", "start": start.toJSON(), "size": Int(size)]
        }
    }
}

public enum TraceScopeExecution: String, Codable, CaseIterable, Sendable {
    case followed
    case native

    public var title: String {
        switch self {
        case .followed: "Followed"
        case .native: "Native"
        }
    }

    public var explanation: String {
        switch self {
        case .followed: "Code out of scope is followed unrecorded, so the callbacks it makes into code in scope are traced."
        case .native: "Code out of scope runs at full speed, and so do the callbacks it makes into code in scope."
        }
    }
}

extension AddressAnchor {
    init?(parsing text: String, modules: [ProcessModule]) {
        let text = text.trimmingCharacters(in: .whitespaces)
        if let plus = text.lastIndex(of: "+"), plus != text.startIndex,
            let offset = parseTraceNumber(String(text[text.index(after: plus)...]))
        {
            self = .moduleOffset(name: String(text[..<plus]), offset: offset)
            return
        }
        guard let address = parseTraceNumber(text) else { return nil }
        guard let module = modules.first(where: { address >= $0.base && address < $0.base &+ $0.size }) else {
            self = .absolute(address)
            return
        }
        self = .moduleOffset(name: module.name, offset: address &- module.base)
    }
}
