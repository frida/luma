import Foundation

public struct TracePatch: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var target: TracePatchTarget
    public var kind: TracePatchKind
    public var label: String?

    public init(id: UUID = UUID(), target: TracePatchTarget, kind: TracePatchKind, label: String? = nil) {
        self.id = id
        self.target = target
        self.kind = kind
        self.label = label
    }

    public init(id: UUID = UUID(), address: AddressAnchor, kind: TracePatchKind, label: String? = nil) {
        self.init(id: id, target: .at(address), kind: kind, label: label)
    }

    public var title: String {
        label ?? kind.title
    }

    public var summary: String {
        "\(target.displayString) \u{00B7} \(kind.effect)"
    }

    public static let explanation = "Changes what the instruction does each time it is about to execute in a trace, without touching the code."

    public static func registers(forArchitecture arch: String) -> [String] {
        switch arch {
        case "arm64":
            return (0...28).map { "x\($0)" } + ["fp", "lr", "nzcv"]
        case "x64":
            return ["rax", "rbx", "rcx", "rdx", "rsi", "rdi", "rbp"] + (8...15).map { "r\($0)" }
        default:
            return []
        }
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case target
        case kind
        case label
    }

    public init(from decoder: Decoder) throws {
        try decoder.refuseUnknownKeys(CodingKeys.self)
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        target = try c.decode(TracePatchTarget.self, forKey: .target)
        kind = try c.decode(TracePatchKind.self, forKey: .kind)
        label = try c.decodeIfPresent(String.self, forKey: .label)
    }

    var agentJSON: JSONObject {
        [
            "id": id.uuidString,
            "target": target.agentJSON,
            "label": label ?? NSNull(),
            "title": title,
            "patch": kind.agentJSON,
        ]
    }
}

public enum TracePatchTarget: Equatable, Sendable {
    case at(AddressAnchor)
    case regionRelative(anchor: AddressAnchor, source: TraceSampleSource, delta: Int64)

    public var anchor: AddressAnchor {
        switch self {
        case .at(let anchor), .regionRelative(let anchor, _, _): anchor
        }
    }

    public var isDirect: Bool {
        if case .at = self { return true }
        return false
    }

    public var displayString: String {
        switch self {
        case .at(let anchor):
            return anchor.displayString
        case .regionRelative(let anchor, let source, let delta):
            let step = delta == 0 ? "" : (delta < 0 ? "-" : "+") + "0x" + String(delta.magnitude, radix: 16)
            return "\(anchor.displayString)\u{25B8}[\(source.description)]\(step)"
        }
    }

    var agentJSON: JSONObject {
        switch self {
        case .at(let anchor):
            return ["type": "at", "anchor": anchor.toJSON()]
        case .regionRelative(let anchor, let source, let delta):
            return ["type": "region-relative", "anchor": anchor.toJSON(), "source": source.agentJSON, "delta": delta]
        }
    }
}

extension TracePatchTarget: Codable {
    private enum CodingKeys: String, CodingKey, CaseIterable {
        case at
        case regionRelative = "region_relative"
    }

    private enum RegionKeys: String, CodingKey {
        case anchor
        case source
        case delta
    }

    public init(from decoder: Decoder) throws {
        let (c, kind) = try decoder.soleKey(CodingKeys.self, of: "a patch target")
        switch kind {
        case .at:
            self = .at(try c.decode(AddressAnchor.self, forKey: .at))
        case .regionRelative:
            let region = try c.strictlyNested(RegionKeys.self, forKey: .regionRelative)
            self = .regionRelative(
                anchor: try region.decode(AddressAnchor.self, forKey: .anchor),
                source: try region.decode(TraceSampleSource.self, forKey: .source),
                delta: try region.decode(Int64.self, forKey: .delta))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .at(let anchor):
            try c.encode(anchor, forKey: .at)
        case .regionRelative(let anchor, let source, let delta):
            var region = c.nestedContainer(keyedBy: RegionKeys.self, forKey: .regionRelative)
            try region.encode(anchor, forKey: .anchor)
            try region.encode(source, forKey: .source)
            try region.encode(delta, forKey: .delta)
        }
    }
}

public enum TracePatchKind: Codable, Equatable, Sendable {
    case setRegister(String, value: UInt64)
    case skip
    case branch(TraceBranchOutcome)

    public var choice: Choice {
        switch self {
        case .setRegister: .setRegister
        case .skip: .skip
        case .branch: .branch
        }
    }

    public var title: String {
        switch self {
        case .setRegister(let register, let value): "Set \(register) to \(HexAddress.string(value))"
        case .skip: "Skip instruction"
        case .branch(let outcome): "Force branch \(outcome.title.lowercased())"
        }
    }

    public var effect: String {
        switch self {
        case .setRegister(let register, let value): "\(register) \u{2190} \(traceValueText(value))"
        case .skip: "skipped"
        case .branch(let outcome): "branch \(outcome.title.lowercased()) (forced)"
        }
    }

    public enum Choice: String, CaseIterable, Sendable {
        case setRegister = "set_register"
        case skip
        case branch

        public var title: String {
            switch self {
            case .setRegister: "Set register"
            case .skip: "Skip"
            case .branch: "Force branch"
            }
        }

        public var explanation: String {
            switch self {
            case .setRegister: "Sets the register just before the instruction executes."
            case .skip: "Leaves the instruction out, so execution goes on to the next one."
            case .branch: "Sends the branch one way whatever its condition holds. The branch itself does not execute."
            }
        }
    }

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case setRegister = "set_register"
        case skip
        case branch
    }

    private enum SetRegisterKeys: String, CodingKey {
        case register
        case value
    }

    public init(from decoder: Decoder) throws {
        let (c, kind) = try decoder.soleKey(CodingKeys.self, of: "a patch kind")
        switch kind {
        case .setRegister:
            let setRegister = try c.strictlyNested(SetRegisterKeys.self, forKey: .setRegister)
            self = .setRegister(
                try setRegister.decode(String.self, forKey: .register), value: try HexAddress.decode(.value, from: setRegister))
        case .skip:
            guard try c.decode(Bool.self, forKey: .skip) else {
                throw DecodingError.dataCorruptedError(forKey: .skip, in: c, debugDescription: "skip is true")
            }
            self = .skip
        case .branch:
            self = .branch(try c.decode(TraceBranchOutcome.self, forKey: .branch))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .setRegister(let register, let value):
            var setRegister = c.nestedContainer(keyedBy: SetRegisterKeys.self, forKey: .setRegister)
            try setRegister.encode(register, forKey: .register)
            try setRegister.encode(HexAddress.string(value), forKey: .value)
        case .skip:
            try c.encode(true, forKey: .skip)
        case .branch(let outcome):
            try c.encode(outcome, forKey: .branch)
        }
    }

    var agentJSON: JSONObject {
        switch self {
        case .setRegister(let register, let value): ["type": "set-register", "register": register, "value": HexAddress.string(value)]
        case .skip: ["type": "skip"]
        case .branch(let outcome): ["type": "branch", "outcome": outcome.agentValue]
        }
    }
}

public enum TraceBranchOutcome: String, Codable, CaseIterable, Sendable {
    case taken
    case notTaken = "not_taken"

    public var title: String {
        switch self {
        case .taken: "Taken"
        case .notTaken: "Not taken"
        }
    }

    var agentValue: String {
        switch self {
        case .taken: "taken"
        case .notTaken: "not-taken"
        }
    }
}

public struct TracePatchSite: Sendable {
    public let registers: [String]
    public let instruction: TracePatchInstruction?

    public init(registers: [String], instruction: TracePatchInstruction?) {
        self.registers = registers
        self.instruction = instruction
    }

    public var choices: [TracePatchKind.Choice] {
        switch instruction?.role {
        case .conditionalBranch: [.branch, .skip, .setRegister]
        case .call, .other: [.setRegister, .skip]
        case .unconditionalBranch, .return: [.setRegister]
        case nil: TracePatchKind.Choice.allCases
        }
    }

    public var proposedKind: TracePatchKind {
        choices[0] == .branch ? .branch(.taken) : .setRegister(registers[0], value: 0)
    }

    public func refusal(of kind: TracePatchKind) -> String? {
        if case .setRegister(let register, _) = kind, !registers.contains(register) {
            return "a patch sets one of \(registers.joined(separator: ", "))"
        }
        guard !choices.contains(kind.choice), let instruction else { return nil }
        switch kind.choice {
        case .skip: return "\(instruction.text) cannot be skipped: it has nowhere to fall through to"
        case .branch: return "\(instruction.text) is not a conditional branch"
        case .setRegister: return nil
        }
    }
}

public struct TracePatchInstruction: Sendable {
    public let text: String
    public let role: Role

    public enum Role: Sendable {
        case conditionalBranch
        case call
        case unconditionalBranch
        case `return`
        case other
    }

    init(text: String, flowType: String, arch: String) {
        self.text = text
        let mnemonic = String(text.prefix { $0 != " " }).lowercased()
        let isConditionalBranch =
            arch == "arm64"
            ? mnemonic.hasPrefix("b.") || ["cbz", "cbnz", "tbz", "tbnz"].contains(mnemonic)
            : mnemonic.hasPrefix("j") && mnemonic != "jmp"
        if isConditionalBranch {
            role = .conditionalBranch
        } else if flowType.hasSuffix("ret") {
            role = .return
        } else if flowType.hasSuffix("call") {
            role = .call
        } else if flowType.hasSuffix("jmp") {
            role = .unconditionalBranch
        } else {
            role = .other
        }
    }
}

public struct TracePatchProposal: Identifiable, Sendable {
    public let id = UUID()
    public let patch: TracePatch
    public let site: TracePatchSite

    public init(patch: TracePatch, site: TracePatchSite) {
        self.patch = patch
        self.site = site
    }
}

public struct TracePatchForm: Equatable, Sendable {
    public var label: String
    public var choice: TracePatchKind.Choice
    public var register: String
    public var value: String
    public var outcome: TraceBranchOutcome

    public init(_ patch: TracePatch, site: TracePatchSite) {
        label = patch.label ?? ""
        choice = patch.kind.choice
        register = site.registers.first ?? ""
        value = "0"
        outcome = .taken
        switch patch.kind {
        case .setRegister(let register, let value):
            self.register = register
            self.value = HexAddress.string(value)
        case .skip:
            break
        case .branch(let outcome):
            self.outcome = outcome
        }
    }

    public func patch(replacing original: TracePatch, at site: TracePatchSite) -> TracePatch? {
        guard let kind = parsedKind, site.refusal(of: kind) == nil else { return nil }
        let trimmedLabel = label.trimmingCharacters(in: .whitespaces)
        var patch = original
        patch.kind = kind
        patch.label = trimmedLabel.isEmpty ? nil : trimmedLabel
        return patch
    }

    private var parsedKind: TracePatchKind? {
        switch choice {
        case .setRegister: parseTraceNumber(value).map { .setRegister(register, value: $0) }
        case .skip: .skip
        case .branch: .branch(outcome)
        }
    }
}

public struct TracePatchDefinition: Codable, Sendable {
    public let id: UInt32
    public let patch: UUID?
    public let label: String?
    public let instruction: UInt64
    public let kind: TracePatchKind

    public var title: String {
        label ?? kind.title
    }

    init(id: UInt32, patch: UUID?, label: String?, instruction: UInt64, kind: TracePatchKind) {
        self.id = id
        self.patch = patch
        self.label = label
        self.instruction = instruction
        self.kind = kind
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case patch
        case label
        case instruction
        case kind
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UInt32.self, forKey: .id)
        patch = try c.decodeIfPresent(UUID.self, forKey: .patch)
        label = try c.decodeIfPresent(String.self, forKey: .label)
        instruction = try HexAddress.decode(.instruction, from: c)
        kind = try c.decode(TracePatchKind.self, forKey: .kind)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encodeIfPresent(patch, forKey: .patch)
        try c.encodeIfPresent(label, forKey: .label)
        try c.encode(HexAddress.string(instruction), forKey: .instruction)
        try c.encode(kind, forKey: .kind)
    }
}

public struct TracePatchHit: Sendable {
    public let entryIndex: Int
    public let definition: TracePatchDefinition
}

private func traceValueText(_ value: UInt64) -> String {
    value < 0x10000 ? String(value) : HexAddress.string(value)
}
