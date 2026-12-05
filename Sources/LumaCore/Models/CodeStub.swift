import Foundation

enum CodeStub: Sendable {
    case branch(target: UInt64)
    case pointer(slot: UInt64)
    case selector(name: UInt64)

    static let longestSize = 16

    init?(address: UInt64, code: Data) {
        let instructions = stride(from: 0, to: code.count - 3, by: 4).map { offset in
            code[code.startIndex + offset..<code.startIndex + offset + 4].enumerated()
                .reduce(UInt32(0)) { $0 | UInt32($1.element) << (8 * UInt32($1.offset)) }
        }
        let pcs = instructions.indices.map { address &+ UInt64($0 * 4) }
        switch instructions.count {
        case 3:
            if let page = Self.adrp(instructions[0], pc: pcs[0], register: 16),
                let target = Self.add(instructions[1], to: page, register: 16),
                instructions[2] == Self.brX16
            {
                self = .branch(target: target)
            } else if let page = Self.adrp(instructions[0], pc: pcs[0], register: 16),
                let slot = Self.ldr(instructions[1], from: page, register: 16),
                instructions[2] == Self.brX16
            {
                self = .pointer(slot: slot)
            } else if let page = Self.adrp(instructions[0], pc: pcs[0], register: 1),
                let name = Self.add(instructions[1], to: page, register: 1),
                Self.isBranch(instructions[2])
            {
                self = .selector(name: name)
            } else {
                return nil
            }
        case 4:
            if let page = Self.adrp(instructions[0], pc: pcs[0], register: 17),
                let slot = Self.add(instructions[1], to: page, register: 17),
                instructions[2] == Self.ldrX16FromX17,
                instructions[3] == Self.braaX16X17
            {
                self = .pointer(slot: slot)
            } else if let base = Self.adr(instructions[0], pc: pcs[0], register: 16),
                let distance = Self.movz(instructions[1], register: 17),
                let target = Self.offset(base, by: distance, as: instructions[2]),
                instructions[3] == Self.brX16
            {
                self = .branch(target: target)
            } else {
                return nil
            }
        default:
            return nil
        }
    }

    private static let brX16: UInt32 = 0xd61f_0200
    private static let braaX16X17: UInt32 = 0xd71f_0a11
    private static let ldrX16FromX17: UInt32 = 0xf940_0230

    private static func adrp(_ instruction: UInt32, pc: UInt64, register: UInt32) -> UInt64? {
        guard instruction & 0x9f00_0000 == 0x9000_0000, instruction & 0x1f == register else { return nil }
        return (pc & ~0xfff) &+ UInt64(bitPattern: pcRelativeImmediate(instruction) << 12)
    }

    private static func adr(_ instruction: UInt32, pc: UInt64, register: UInt32) -> UInt64? {
        guard instruction & 0x9f00_0000 == 0x1000_0000, instruction & 0x1f == register else { return nil }
        return pc &+ UInt64(bitPattern: pcRelativeImmediate(instruction))
    }

    private static func pcRelativeImmediate(_ instruction: UInt32) -> Int64 {
        let low = UInt64((instruction >> 29) & 0x3)
        let high = UInt64((instruction >> 5) & 0x7ffff)
        return Int64(bitPattern: ((high << 2) | low) << 43) >> 43
    }

    private static func add(_ instruction: UInt32, to base: UInt64, register: UInt32) -> UInt64? {
        guard instruction & 0xff80_0000 == 0x9100_0000 || instruction & 0xff80_0000 == 0x9140_0000,
            instruction & 0x1f == register, (instruction >> 5) & 0x1f == register
        else { return nil }
        let shift: UInt64 = instruction & 0x0040_0000 != 0 ? 12 : 0
        return base &+ (UInt64((instruction >> 10) & 0xfff) << shift)
    }

    private static func ldr(_ instruction: UInt32, from base: UInt64, register: UInt32) -> UInt64? {
        guard instruction & 0xffc0_0000 == 0xf940_0000, instruction & 0x1f == register, (instruction >> 5) & 0x1f == register
        else { return nil }
        return base &+ (UInt64((instruction >> 10) & 0xfff) << 3)
    }

    private static func movz(_ instruction: UInt32, register: UInt32) -> UInt64? {
        guard instruction & 0xff80_0000 == 0xd280_0000, instruction & 0x1f == register else { return nil }
        return UInt64((instruction >> 5) & 0xffff) << (16 * UInt64((instruction >> 21) & 0x3))
    }

    private static func offset(_ base: UInt64, by distance: UInt64, as instruction: UInt32) -> UInt64? {
        let shifted = distance << UInt64((instruction >> 10) & 0x3f)
        switch instruction & 0xffff_03ff {
        case 0x8b11_0210:
            return base &+ shifted
        case 0xcb11_0210:
            return base &- shifted
        default:
            return nil
        }
    }

    private static func isBranch(_ instruction: UInt32) -> Bool {
        instruction & 0xfc00_0000 == 0x1400_0000
    }
}

struct ResolvedStub: Sendable {
    let blockIndex: Int
    let meaning: Meaning

    static let forwardingPrefix = "stub for "

    enum Meaning: Sendable {
        case forwarding(to: UInt64)
        case sendingMessage(String)
    }

    var forwardingTarget: UInt64? {
        guard case .forwarding(let target) = meaning else { return nil }
        return target
    }
}

@MainActor
struct StubMemory {
    typealias Read = @MainActor (UInt64, Int) async -> [UInt8]?

    private let read: Read
    private var pages: [UInt64: [UInt8]?] = [:]

    private static let pageSize: UInt64 = 0x4000
    private static let addressMask: UInt64 = 0x0000_007f_ffff_ffff
    private static let longestString = 1024

    init(read: @escaping Read) {
        self.read = read
    }

    mutating func pointer(at address: UInt64) async -> UInt64? {
        guard let page = await page(containing: address) else { return nil }
        let offset = Int(address - Self.base(of: address))
        let raw = page[offset..<offset + 8].enumerated().reduce(UInt64(0)) { $0 | UInt64($1.element) << (8 * UInt64($1.offset)) }
        return raw & Self.addressMask
    }

    mutating func string(at address: UInt64) async -> String? {
        var collected: [UInt8] = []
        var cursor = address
        while collected.count < Self.longestString {
            guard let page = await page(containing: cursor) else { return nil }
            let tail = page[Int(cursor - Self.base(of: cursor))...]
            if let end = tail.firstIndex(of: 0) {
                collected += tail[..<end]
                return String(decoding: collected, as: UTF8.self)
            }
            collected += tail
            cursor = Self.base(of: cursor) + Self.pageSize
        }
        return nil
    }

    private mutating func page(containing address: UInt64) async -> [UInt8]? {
        let base = Self.base(of: address)
        if let cached = pages[base] {
            return cached
        }
        let page = await read(base, Int(Self.pageSize))
        pages[base] = page
        return page
    }

    private static func base(of address: UInt64) -> UInt64 {
        address & ~(pageSize - 1)
    }
}
