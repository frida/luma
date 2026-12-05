import Foundation

extension SyscallTable {
    func scalarArguments(of syscall: ResolvedSyscall) -> [SyscallScalar] {
        syscall.arguments.enumerated().map { index, argument in
            SyscallScalar(index: index, name: argument.name, kind: SyscallScalar.Kind(argument: argument, syscall: syscall.name))
        }
    }

    func describe(_ scalar: SyscallScalar, value: UInt64) -> String {
        scalar.kind.describe(value, platform: platform)
    }

    private var platform: SyscallPlatform {
        switch self {
        case .darwinArm64, .darwinX64: .darwin
        case .linuxArm64, .linuxX64: .linux
        }
    }
}

struct SyscallScalar: Sendable {
    let index: Int
    let name: String
    let kind: Kind

    enum Kind: Sendable {
        case address
        case size
        case int
        case fileDescriptor
        case protection
        case mmapFlags
        case vmProtection
        case vmFlags
        case openFlags
        case mode
        case raw

        init(argument: SyscallSignatureCatalog.Argument, syscall: String?) {
            let type = argument.type
            let name = argument.name
            if type.hasSuffix("*") {
                self = .address
            } else if type == "vm_prot_t" {
                self = .vmProtection
            } else if name == "flags", let syscall {
                self = Self.flagKind(of: syscall)
            } else if name == "prot" || name == "protection" {
                self = .protection
            } else if type == "mode_t" || type == "umode_t" {
                self = .mode
            } else if name == "fd" || name == "fildes" || name == "dirfd" {
                self = .fileDescriptor
            } else if Self.addressTypes.contains(type) || name == "addr" || name == "address" || name == "start" {
                self = .address
            } else if Self.sizeTypes.contains(type) || name == "size" || name == "len" || name == "length" {
                self = .size
            } else {
                self = .raw
            }
        }

        func describe(_ value: UInt64, platform: SyscallPlatform) -> String {
            switch self {
            case .address, .size, .raw:
                return HexAddress.string(value)
            case .int:
                return String(Int64(bitPattern: value))
            case .fileDescriptor:
                return String(Int64(bitPattern: value))
            case .protection:
                return bitmask(value, Self.protectionBits, none: "PROT_NONE")
            case .vmProtection:
                return bitmask(value, Self.vmProtectionBits, none: "VM_PROT_NONE")
            case .mmapFlags:
                return bitmask(value, platform.mmapFlagBits, none: platform.noMapFlags)
            case .vmFlags:
                return describeVMFlags(value)
            case .openFlags:
                return describeOpenFlags(value, platform: platform)
            case .mode:
                return "0" + String(value & 0o7777, radix: 8)
            }
        }

        private static func flagKind(of syscall: String) -> Self {
            if syscall == "mmap" {
                return .mmapFlags
            }
            if syscall == "open" || syscall == "openat" {
                return .openFlags
            }
            if syscall.hasPrefix("mach_vm") {
                return .vmFlags
            }
            return .raw
        }

        private func describeVMFlags(_ value: UInt64) -> String {
            var names = [bitmask(value & 0xff_ffff, Self.vmFlagBits, none: "VM_FLAGS_FIXED")]
            let tag = (value >> 24) & 0xff
            if tag != 0 {
                names.append("tag \(tag)")
            }
            return names.joined(separator: "|")
        }

        private func describeOpenFlags(_ value: UInt64, platform: SyscallPlatform) -> String {
            let access = Self.accessModes[value & 0o3] ?? "O_RDONLY"
            let rest = bitmask(value & ~0o3, platform.openFlagBits, none: "")
            return rest.isEmpty ? access : "\(access)|\(rest)"
        }

        private static let addressTypes: Set<String> = [
            "mach_vm_address_t", "mach_vm_offset_t", "caddr_t", "caddr_ut", "user_addr_t", "void*",
        ]
        private static let sizeTypes: Set<String> = [
            "mach_vm_size_t", "size_t", "size_ut", "user_size_t",
        ]
        private static let protectionBits: [(UInt64, String)] = [
            (1, "PROT_READ"), (2, "PROT_WRITE"), (4, "PROT_EXEC"),
        ]
        private static let vmProtectionBits: [(UInt64, String)] = [
            (1, "VM_PROT_READ"), (2, "VM_PROT_WRITE"), (4, "VM_PROT_EXECUTE"),
        ]
        private static let vmFlagBits: [(UInt64, String)] = [
            (0x1, "VM_FLAGS_ANYWHERE"), (0x2, "VM_FLAGS_PURGABLE"), (0x8, "VM_FLAGS_RANDOM_ADDR"),
            (0x4000, "VM_FLAGS_OVERWRITE"),
        ]
        private static let accessModes: [UInt64: String] = [
            0: "O_RDONLY", 1: "O_WRONLY", 2: "O_RDWR", 3: "O_ACCMODE",
        ]
    }
}

enum SyscallPlatform: Sendable {
    case darwin
    case linux

    var mmapFlagBits: [(UInt64, String)] {
        switch self {
        case .darwin:
            return [
                (0x1, "MAP_SHARED"), (0x2, "MAP_PRIVATE"), (0x10, "MAP_FIXED"), (0x40, "MAP_NORESERVE"),
                (0x400, "MAP_NOCACHE"), (0x800, "MAP_JIT"), (0x1000, "MAP_ANON"), (0x2000, "MAP_RESILIENT_CODESIGN"),
                (0x4000, "MAP_RESILIENT_MEDIA"), (0x20000, "MAP_TRANSLATED_ALLOW_EXECUTE"), (0x40000, "MAP_UNIX03"),
            ]
        case .linux:
            return [
                (0x1, "MAP_SHARED"), (0x2, "MAP_PRIVATE"), (0x10, "MAP_FIXED"), (0x20, "MAP_ANONYMOUS"),
                (0x100, "MAP_GROWSDOWN"), (0x800, "MAP_DENYWRITE"), (0x1000, "MAP_EXECUTABLE"), (0x2000, "MAP_LOCKED"),
                (0x4000, "MAP_NORESERVE"), (0x8000, "MAP_POPULATE"), (0x20000, "MAP_STACK"), (0x100000, "MAP_FIXED_NOREPLACE"),
            ]
        }
    }

    var openFlagBits: [(UInt64, String)] {
        switch self {
        case .darwin:
            return [
                (0x4, "O_NONBLOCK"), (0x8, "O_APPEND"), (0x80, "O_SYNC"), (0x100, "O_NOFOLLOW"), (0x200, "O_CREAT"),
                (0x400, "O_TRUNC"), (0x800, "O_EXCL"), (0x8000, "O_EVTONLY"), (0x20000, "O_NOCTTY"),
                (0x100000, "O_DIRECTORY"), (0x200000, "O_SYMLINK"), (0x1000000, "O_CLOEXEC"),
            ]
        case .linux:
            return [
                (0o100, "O_CREAT"), (0o200, "O_EXCL"), (0o400, "O_NOCTTY"), (0o1000, "O_TRUNC"), (0o2000, "O_APPEND"),
                (0o4000, "O_NONBLOCK"), (0o200000, "O_DIRECTORY"), (0o400000, "O_NOFOLLOW"), (0o2000000, "O_CLOEXEC"),
            ]
        }
    }

    var noMapFlags: String {
        switch self {
        case .darwin: "MAP_FILE"
        case .linux: "0"
        }
    }
}

private func bitmask(_ value: UInt64, _ bits: [(UInt64, String)], none: String) -> String {
    var remaining = value
    var names: [String] = []
    for (bit, name) in bits where remaining & bit == bit {
        names.append(name)
        remaining &= ~bit
    }
    if remaining != 0 {
        names.append(HexAddress.string(remaining))
    }
    return names.isEmpty ? none : names.joined(separator: "|")
}
