import Foundation

public enum SyscallTable: String, Codable, Sendable {
    case darwinArm64 = "darwin-arm64"
    case darwinX64 = "darwin-x64"
    case linuxArm64 = "linux-arm64"
    case linuxX64 = "linux-x64"

    public init?(platform: String, arch: String) {
        switch (platform, arch) {
        case ("darwin", "arm64"): self = .darwinArm64
        case ("darwin", "x64"): self = .darwinX64
        case ("linux", "arm64"): self = .linuxArm64
        case ("linux", "x64"): self = .linuxX64
        default: return nil
        }
    }

    var argumentSamplesAgentJSON: [JSONObject] {
        sampledSyscalls.keys.sorted().flatMap { number in
            sampledSyscalls[number]!.flatMap { argument in
                forms.map { form in argumentSampleAgentJSON(argument, of: number, form: form) }
            }
        }
    }

    func resolve(number value: UInt64, firstArgument: UInt64) -> ResolvedSyscall {
        switch self {
        case .darwinArm64:
            let signed = Int64(bitPattern: value)
            if signed < 0 {
                return resolved(value, SyscallSignatureCatalog.darwinMachTraps[Int(-signed)], number: nil, form: .direct)
            }
            return resolveBSD(Int(signed), value: value, firstArgument: firstArgument)
        case .darwinX64:
            let number = Int(value & Self.darwinClassMask)
            switch value >> Self.darwinClassShift {
            case Self.darwinMachClass:
                return resolved(value, SyscallSignatureCatalog.darwinMachTraps[number], number: nil, form: .direct)
            case Self.darwinBSDClass:
                return resolveBSD(number, value: value, firstArgument: firstArgument)
            default:
                return resolved(value, nil, number: nil, form: .direct)
            }
        case .linuxArm64, .linuxX64:
            let number = Int(clamping: value)
            return resolved(value, linuxDefinition(number), number: number, form: .direct)
        }
    }

    private func resolved(
        _ value: UInt64, _ definition: SyscallSignatureCatalog.Definition?, number: Int?, form: TraceSyscall.Form
    ) -> ResolvedSyscall {
        ResolvedSyscall(value: value, name: definition?.name, number: number, form: form, arguments: definition?.arguments ?? [])
    }

    private func linuxDefinition(_ number: Int) -> SyscallSignatureCatalog.Definition? {
        switch self {
        case .linuxArm64: SyscallSignatureCatalog.linuxArm64[number]
        case .linuxX64: SyscallSignatureCatalog.linuxX64[number]
        case .darwinArm64, .darwinX64: nil
        }
    }

    func argument(_ index: Int, of syscall: ResolvedSyscall) -> SyscallArgument? {
        syscall.number.flatMap { sampledSyscalls[$0] }?.first { $0.index == index }
    }

    func result(value: UInt64, flags: UInt64?) -> TraceSyscallResult {
        switch self {
        case .darwinArm64:
            guard let flags, flags & Self.carryFlag != 0 else { return .returned(value) }
            return .failed(errno: Int(value), name: errnoName(Int(value)))
        case .darwinX64:
            return .returned(value)
        case .linuxArm64, .linuxX64:
            let signed = Int64(bitPattern: value)
            guard signed < 0, signed >= -Self.highestLinuxErrno else { return .returned(value) }
            return .failed(errno: Int(-signed), name: errnoName(Int(-signed)))
        }
    }

    var instruction: SyscallInstruction {
        switch self {
        case .darwinArm64, .linuxArm64: .svc
        case .darwinX64, .linuxX64: .syscall
        }
    }

    var numberRegister: String {
        switch self {
        case .darwinArm64: "x16"
        case .linuxArm64: "x8"
        case .darwinX64, .linuxX64: "rax"
        }
    }

    var argumentRegisters: [String] {
        switch self {
        case .darwinArm64, .linuxArm64: (0...7).map { "x\($0)" }
        case .darwinX64, .linuxX64: ["rdi", "rsi", "rdx", "r10", "r8", "r9"]
        }
    }

    var resultRegisters: (String, String) {
        switch self {
        case .darwinArm64, .linuxArm64: ("x0", "x1")
        case .darwinX64, .linuxX64: ("rax", "rdx")
        }
    }

    var flagsRegister: String? {
        switch self {
        case .darwinArm64, .linuxArm64: "nzcv"
        case .darwinX64, .linuxX64: nil
        }
    }

    private func resolveBSD(_ number: Int, value: UInt64, firstArgument: UInt64) -> ResolvedSyscall {
        guard number == Self.darwinIndirectNumber else {
            return resolved(value, SyscallSignatureCatalog.darwinBSD[number], number: number, form: .direct)
        }
        let real = Int(clamping: firstArgument)
        return resolved(value, SyscallSignatureCatalog.darwinBSD[real], number: real, form: .indirect)
    }

    private var forms: [TraceSyscall.Form] {
        switch self {
        case .darwinArm64, .darwinX64: [.direct, .indirect]
        case .linuxArm64, .linuxX64: [.direct]
        }
    }

    private var sampledSyscalls: [Int: [SyscallArgument]] {
        switch self {
        case .darwinArm64, .darwinX64: Self.darwinSampledArguments
        case .linuxArm64: Self.linuxArm64SampledArguments
        case .linuxX64: Self.linuxX64SampledArguments
        }
    }

    private func argumentSampleAgentJSON(_ argument: SyscallArgument, of number: Int, form: TraceSyscall.Form) -> JSONObject {
        let shift = form == .indirect ? 1 : 0
        let register = { (index: Int) in argumentRegisters[index + shift] }
        var conditions = [TraceSampleCondition(register: numberRegister, value: numberValue(number, form: form))]
        if form == .indirect {
            conditions.append(TraceSampleCondition(register: argumentRegisters[0], value: UInt64(number)))
        }
        let (read, size) = argument.read.sampleRead(register: register)
        return [
            "id": "syscall:\(rawValue):\(number):\(argument.index):\(form.rawValue)",
            "site": "syscalls",
            "origin": TraceSampleOrigin.syscallArgument(argument.index).agentJSON,
            "label": NSNull(),
            "title": "\(syscallName(number) ?? String(number)) argument \(argument.index)",
            "source": TraceSampleSource(register: register(argument.index)).agentJSON,
            "read": read.agentJSON(size: size),
            "when": conditions.map(\.agentJSON),
        ]
    }

    private func syscallName(_ number: Int) -> String? {
        switch self {
        case .darwinArm64, .darwinX64: SyscallSignatureCatalog.darwinBSD[number]?.name
        case .linuxArm64: SyscallSignatureCatalog.linuxArm64[number]?.name
        case .linuxX64: SyscallSignatureCatalog.linuxX64[number]?.name
        }
    }

    private func numberValue(_ number: Int, form: TraceSyscall.Form) -> UInt64 {
        let carried = form == .indirect ? Self.darwinIndirectNumber : number
        switch self {
        case .darwinX64: return Self.darwinBSDClass << Self.darwinClassShift | UInt64(carried)
        case .darwinArm64, .linuxArm64, .linuxX64: return UInt64(carried)
        }
    }

    private func errnoName(_ errno: Int) -> String? {
        switch self {
        case .darwinArm64, .darwinX64: Self.commonErrnoNames[errno] ?? Self.darwinErrnoNames[errno]
        case .linuxArm64, .linuxX64: Self.commonErrnoNames[errno] ?? Self.linuxErrnoNames[errno]
        }
    }

    private static let darwinIndirectNumber = 0
    private static let darwinClassShift: UInt64 = 24
    private static let darwinClassMask: UInt64 = 0xff_ffff
    private static let darwinMachClass: UInt64 = 1
    private static let darwinBSDClass: UInt64 = 2
    private static let carryFlag: UInt64 = 1 << 29
    private static let highestLinuxErrno: Int64 = 4095
}

enum SyscallInstruction: Sendable {
    case svc
    case syscall
}

struct ResolvedSyscall {
    let value: UInt64
    let name: String?
    let number: Int?
    let form: TraceSyscall.Form
    let arguments: [SyscallSignatureCatalog.Argument]

    var title: String {
        name ?? "syscall \(HexAddress.string(value))"
    }
}

struct SyscallArgument {
    let index: Int
    let read: SyscallArgumentRead

    static func path(_ index: Int) -> SyscallArgument {
        SyscallArgument(index: index, read: .path)
    }
}

enum SyscallArgumentRead {
    case path
    case integers(countArgument: Int)
    case text(lengthArgument: Int)

    func sampleRead(register: (Int) -> String) -> (TraceSampleRead, TraceSampleSize) {
        switch self {
        case .path:
            return (.cString, .fixed(Self.longestPath))
        case .integers(let countArgument):
            return (.bytes, .register(register(countArgument), scale: Self.integerSize, max: Self.mostIntegers * Self.integerSize))
        case .text(let lengthArgument):
            return (.bytes, .register(register(lengthArgument), scale: 1, max: TraceSample.largestRead))
        }
    }

    func describe(_ hit: TraceSampleHit) -> String {
        guard hit.status.hasData else { return hit.preview }
        let suffix = hit.status == .truncated ? "\u{2026}" : ""
        switch self {
        case .path:
            return quotedTraceText(String(decoding: hit.data, as: UTF8.self), limit: nil) + suffix
        case .integers:
            let integers = stride(from: 0, to: hit.data.count - Self.integerSize + 1, by: Self.integerSize).map { offset in
                hit.data[(hit.data.startIndex + offset)..<(hit.data.startIndex + offset + Self.integerSize)]
                    .reversed().reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
            }
            return "[" + integers.map { String(Int32(bitPattern: $0)) }.joined(separator: ", ") + suffix + "]"
        case .text:
            let text = hit.data.last == 0 ? hit.data.dropLast() : hit.data
            return quotedTraceText(String(decoding: text, as: UTF8.self), limit: nil) + suffix
        }
    }

    private static let longestPath = 1024
    private static let integerSize = 4
    private static let mostIntegers = 12
}

extension SyscallTable {
    fileprivate static let darwinSampledArguments: [Int: [SyscallArgument]] = [
        5: [.path(0)],
        10: [.path(0)],
        12: [.path(0)],
        33: [.path(0)],
        58: [.path(0)],
        59: [.path(0)],
        128: [.path(0), .path(1)],
        136: [.path(0)],
        157: [.path(0)],
        188: [.path(0)],
        190: [.path(0)],
        202: [SyscallArgument(index: 0, read: .integers(countArgument: 1))],
        220: [.path(0)],
        244: [.path(1)],
        274: [SyscallArgument(index: 0, read: .text(lengthArgument: 1))],
        338: [.path(0)],
        340: [.path(0)],
        345: [.path(0)],
        398: [.path(0)],
        463: [.path(1)],
        464: [.path(1)],
        465: [.path(1), .path(3)],
        466: [.path(1)],
        469: [.path(1)],
        470: [.path(1)],
        472: [.path(1)],
        473: [.path(1)],
        475: [.path(1)],
        476: [.path(1)],
    ]

    fileprivate static let linuxArm64SampledArguments: [Int: [SyscallArgument]] = [
        34: [.path(1)],
        35: [.path(1)],
        38: [.path(1), .path(3)],
        43: [.path(0)],
        48: [.path(1)],
        49: [.path(0)],
        56: [.path(1)],
        78: [.path(1)],
        79: [.path(1)],
        221: [.path(0)],
        276: [.path(1), .path(3)],
        281: [.path(1)],
        291: [.path(1)],
        439: [.path(1)],
    ]

    fileprivate static let linuxX64SampledArguments: [Int: [SyscallArgument]] = [
        2: [.path(0)],
        4: [.path(0)],
        6: [.path(0)],
        21: [.path(0)],
        59: [.path(0)],
        80: [.path(0)],
        82: [.path(0), .path(1)],
        83: [.path(0)],
        87: [.path(0)],
        89: [.path(0)],
        137: [.path(0)],
        257: [.path(1)],
        258: [.path(1)],
        262: [.path(1)],
        263: [.path(1)],
        264: [.path(1), .path(3)],
        267: [.path(1)],
        269: [.path(1)],
        316: [.path(1), .path(3)],
        322: [.path(1)],
        332: [.path(1)],
        439: [.path(1)],
    ]
}
