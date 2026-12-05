import Foundation
import SwiftyR2

@MainActor
public final class TraceDisassembler {
    private let code: TraceCode
    private let processInfo: ProcessSession.ProcessInfo
    private weak var liveNode: ProcessNode?

    private var r2: R2Core!
    private var openTask: Task<Void, Never>?
    private var currentAppearance: Appearance?

    public convenience init(
        reader: ITraceReader,
        processInfo: ProcessSession.ProcessInfo,
        liveNode: ProcessNode?
    ) {
        self.init(code: TraceCode(reader: reader), processInfo: processInfo, liveNode: liveNode)
    }

    private init(code: TraceCode, processInfo: ProcessSession.ProcessInfo, liveNode: ProcessNode?) {
        self.code = code
        self.processInfo = processInfo
        self.liveNode = liveNode
    }

    public func disassemble(at address: UInt64, size: Int, appearance: Appearance, withFlags: Bool = true) async -> StyledText {
        await ensureOpened()
        if currentAppearance != appearance {
            await r2.applyTheme(Disassembler.r2ThemeName(for: appearance))
            currentAppearance = appearance
        }
        if !withFlags {
            await r2.config.set("asm.flags", bool: false)
        }
        var raw = await r2.cmd("pD \(size) @ 0x\(String(address, radix: 16))").output ?? ""
        if !withFlags {
            await r2.config.set("asm.flags", bool: true)
        }
        while raw.hasSuffix("\n") { raw.removeLast() }
        return StyledText.parseAnsi(raw)
    }

    public func instructionAddresses(at address: UInt64, size: Int) async -> [UInt64] {
        await ensureOpened()
        let raw = await r2.cmd("pDj \(size) @ 0x\(String(address, radix: 16))").output ?? ""
        guard let data = raw.data(using: .utf8),
            let array = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
        else { return [] }
        return array.compactMap { parseInstructionAddress($0["addr"]) }
    }

    private func parseInstructionAddress(_ value: Any?) -> UInt64? {
        if let number = value as? NSNumber {
            return number.uint64Value
        }
        if let string = value as? String {
            let trimmed = string.hasPrefix("0x") ? String(string.dropFirst(2)) : string
            return UInt64(trimmed, radix: 16)
        }
        return nil
    }

    private func ensureOpened() async {
        if let openTask {
            await openTask.value
            return
        }

        let task = Task { @MainActor in
            let r2 = await R2Core.create()
            self.r2 = r2

            let provider = TraceIOProvider(code: code, liveNode: liveNode)
            await r2.registerIOPlugin(asyncProvider: provider, uriSchemes: ["itrace://"])

            await r2.setColorLimit(.mode16M)

            await r2.config.set("log.quiet", bool: true)
            await r2.config.set("scr.utf8", bool: true)
            await r2.config.set("scr.color", colorMode: .mode16M)
            await r2.config.set("cfg.json.num", string: "hex")
            await r2.config.set("asm.lines", bool: false)
            await r2.config.set("asm.emu", bool: true)
            await r2.config.set("emu.str", bool: true)
            await r2.config.set("anal.cc", string: "cdecl")

            await r2.config.set("asm.os", string: processInfo.platform)
            await r2.config.set("asm.arch", string: Disassembler.r2Arch(fromFridaArch: processInfo.arch))
            await r2.config.set("asm.bits", int: processInfo.pointerSize * 8)

            let uri = "itrace://0x0"
            await r2.openFile(uri: uri)
            await r2.cmd("=!")
            await r2.binLoad(uri: uri)

            await registerFlags()
        }

        openTask = task
        await task.value
    }

    private func registerFlags() async {
        let commands = await code.flagCommands()
        for start in stride(from: 0, to: commands.count, by: Self.flagCommandBatchSize) {
            let batch = commands[start..<min(start + Self.flagCommandBatchSize, commands.count)]
            _ = await r2.cmd(batch.joined(separator: "\n"))
        }
    }

    private static let flagCommandBatchSize = 4096
}

private struct TraceCode: Sendable {
    let reader: ITraceReader

    @concurrent
    func flagCommands() async -> [String] {
        var seen = Set<UInt64>()
        var usedNames = Set<String>()
        var commands: [String] = []

        for block in reader.namedBlocks {
            guard seen.insert(block.address).inserted else { continue }
            guard let bangIdx = block.name.firstIndex(of: "!") else { continue }

            let symbol = String(block.name[block.name.index(after: bangIdx)...]).replacingOccurrences(of: "0x", with: "")
            var name = Self.sanitizeFlagName(symbol)
            guard !name.isEmpty else { continue }

            if usedNames.contains(name) {
                var i = 2
                while usedNames.contains("\(name)_\(i)") { i += 1 }
                name = "\(name)_\(i)"
            }
            usedNames.insert(name)

            commands.append("f \(name) @ 0x\(String(block.address, radix: 16))")
        }

        return commands
    }

    func bytesOverlapping(_ range: Range<UInt64>) -> (address: UInt64, bytes: Data)? {
        reader.blockBytes(overlapping: range)
    }

    private static func sanitizeFlagName(_ name: String) -> String {
        String(name.map { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "." ? $0 : "_" })
    }
}

private final class TraceIOProvider: R2IOAsyncProvider, @unchecked Sendable {
    private let code: TraceCode
    private weak var liveNode: ProcessNode?

    init(code: TraceCode, liveNode: ProcessNode?) {
        self.code = code
        self.liveNode = liveNode
    }

    func supports(path: String, many: Bool) -> Bool {
        path.hasPrefix("itrace://")
    }

    func open(path: String, access: R2IOAccess, mode: Int32) async throws -> R2IOAsyncFile {
        TraceIOFile(code: code, liveNode: liveNode)
    }
}

private final class TraceIOFile: R2IOAsyncFile, @unchecked Sendable {
    private let code: TraceCode
    private weak var liveNode: ProcessNode?

    init(code: TraceCode, liveNode: ProcessNode?) {
        self.code = code
        self.liveNode = liveNode
    }

    func close() async throws {}

    func read(at offset: UInt64, count: Int) async throws -> [UInt8] {
        let reqStart = offset
        let reqEnd = offset + UInt64(count)

        if let (blockAddr, data) = code.bytesOverlapping(reqStart..<reqEnd) {
            let blockEnd = blockAddr + UInt64(data.count)

            var result = [UInt8](repeating: 0, count: count)

            let overlapStart = max(reqStart, blockAddr)
            let overlapEnd = min(reqEnd, blockEnd)
            let srcOffset = Int(overlapStart - blockAddr)
            let dstOffset = Int(overlapStart - reqStart)
            let overlapLen = Int(overlapEnd - overlapStart)
            data.copyBytes(
                to: &result[dstOffset],
                from: srcOffset..<(srcOffset + overlapLen)
            )

            if reqStart < blockAddr {
                let prefixLen = Int(blockAddr - reqStart)
                if let liveBytes = try? await readLive(at: reqStart, count: prefixLen) {
                    result.replaceSubrange(0..<prefixLen, with: liveBytes.prefix(prefixLen))
                }
            }

            if reqEnd > blockEnd {
                let suffixStart = blockEnd
                let suffixLen = Int(reqEnd - blockEnd)
                let dstStart = Int(suffixStart - reqStart)
                if let liveBytes = try? await readLive(at: suffixStart, count: suffixLen) {
                    result.replaceSubrange(dstStart..<(dstStart + suffixLen), with: liveBytes.prefix(suffixLen))
                }
            }

            return result
        }

        if let liveBytes = try? await readLive(at: offset, count: count) {
            return liveBytes
        }

        return [UInt8](repeating: 0, count: count)
    }

    private func readLive(at address: UInt64, count: Int) async throws -> [UInt8] {
        guard let liveNode else {
            throw NSError(domain: "LumaCore", code: 1, userInfo: [NSLocalizedDescriptionKey: "Process not available"])
        }
        return try await liveNode.readRemoteMemory(at: address, count: count)
    }

    func write(at offset: UInt64, bytes: [UInt8]) async throws -> Int { 0 }
    func size() async throws -> UInt64 { UInt64.max }
    func setSize(_ size: UInt64) async throws {}
}
