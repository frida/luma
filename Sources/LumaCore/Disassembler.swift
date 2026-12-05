import Foundation
import SwiftyR2
import Synchronization

public enum Appearance: Sendable, Hashable {
    case light
    case dark
}

public struct DisassemblyRequest: Sendable, Hashable {
    public let address: UInt64
    public let count: Int
    public let appearance: Appearance

    public init(address: UInt64, count: Int, appearance: Appearance) {
        self.address = address
        self.count = count
        self.appearance = appearance
    }
}

public enum DisassemblyScope: Sendable {
    case span
    case function
}

public struct DisassemblyPage: Sendable {
    public let lines: [DisassemblyLine]
    public let scope: DisassemblyScope

    public init(lines: [DisassemblyLine], scope: DisassemblyScope) {
        self.lines = lines
        self.scope = scope
    }
}

@MainActor
public protocol ModuleIntrospector: AnyObject {
    var isAvailable: Bool { get }
    func getModuleIdentity(name: String) async throws -> String?
    func enumerateModuleRanges(name: String) async throws -> [ProcessNode.ModuleRange]
    func enumerateModuleFunctions(name: String) async throws -> [ModuleFunction]
}

@MainActor
public protocol MemoryReader: AnyObject {
    func read(at address: UInt64, count: Int) async throws -> [UInt8]
}

@MainActor
public protocol MemoryWriter: AnyObject {
    func write(_ bytes: [UInt8], at address: UInt64) async throws
}

@MainActor
public final class Disassembler {
    private let sessionID: UUID
    private let processInfo: ProcessSession.ProcessInfo
    private let store: ProjectStore
    private let modulesProvider: () -> [ProcessModule]
    private let introspector: ModuleIntrospector
    private let reader: MemoryReader
    private let memory = ProcessMemoryPages()

    public var onAnalysisSaved: ((ModuleAnalysis) -> Void)?
    public var onAnalysisStateChanged: ((String, ModuleAnalysisStatus) -> Void)?

    private var r2: R2Core!
    private var openTask: Task<Void, Never>?
    private var currentAppearance: Appearance?
    private var analyzedModules: Set<String> = []
    private var analyzingModules: Set<String> = []
    private var pendingAnalyses: [String: Task<Void, Never>] = [:]

    public init(
        sessionID: UUID,
        processInfo: ProcessSession.ProcessInfo,
        store: ProjectStore,
        modulesProvider: @escaping () -> [ProcessModule],
        introspector: ModuleIntrospector,
        reader: MemoryReader
    ) {
        self.sessionID = sessionID
        self.processInfo = processInfo
        self.store = store
        self.modulesProvider = modulesProvider
        self.introspector = introspector
        self.reader = reader
    }

    public func forgetModule(path: String) {
        setAnalysisStatus(.notAnalyzed, path: path)
    }

    public func analysisStatus(path: String) -> ModuleAnalysisStatus {
        if analyzedModules.contains(path) { return .analyzed }
        if analyzingModules.contains(path) { return .analyzing }
        return .notAnalyzed
    }

    public func analyze(module: ProcessModule) async {
        await beginRequest()
        await ensureModuleAnalyzed(module: module)
    }

    public func disassemble(_ request: DisassemblyRequest) async -> [DisassemblyLine] {
        await disassemblePage(request).lines
    }

    public func disassemblePage(_ request: DisassemblyRequest) async -> DisassemblyPage {
        await beginRequest()
        if currentAppearance != request.appearance {
            await r2.applyTheme(Self.r2ThemeName(for: request.appearance))
            currentAppearance = request.appearance
        }
        let hex = String(request.address, radix: 16)
        if let module = moduleContaining(address: request.address) {
            await ensureModuleAnalyzed(module: module)
        }
        if let bounded = await disassembleFunctionIfStart(at: request.address, hex: hex) {
            return DisassemblyPage(lines: bounded, scope: .function)
        }
        let out = await r2.cmd("pdJ \(request.count) @ 0x\(hex)").output ?? ""
        let flow = await flowTargets(forCommand: "pdj \(request.count) @ 0x\(hex)")
        return DisassemblyPage(lines: decodeOps(out, flow: flow), scope: .span)
    }

    private func disassembleFunctionIfStart(at address: UInt64, hex: String) async -> [DisassemblyLine]? {
        if await fetchFunctionBegin(hex: hex) == nil {
            _ = await r2.cmd("af @ 0x\(hex)")
        }
        guard let begin = await fetchFunctionBegin(hex: hex), begin == address,
            let end = await fetchFunctionEnd(hex: hex), end > begin
        else { return nil }
        let bytes = end &- begin
        let out = await r2.cmd("pDJ \(bytes) @ 0x\(hex)").output ?? ""
        guard let ops = try? JSONDecoder().decode([R2DisasmOp].self, from: Data(out.utf8)) else {
            return nil
        }
        let flow = await flowTargets(forCommand: "pDj \(bytes) @ 0x\(hex)")
        let lines = ops
            .filter { $0.isInstructionEntry }
            .map { $0.toDisassemblyLine(flow: flow[$0.addrValue]) }
            .filter { $0.address < end }
        return lines.isEmpty ? nil : lines
    }

private func fetchFunctionEnd(hex: String) async -> UInt64? {
        let result = await r2.cmd("?v $FE @ 0x\(hex)")
        if result.hasErrors { return nil }
        let raw = (result.output ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = parseHex(raw), value != 0 else { return nil }
        return value
    }

    private func decodeOps(_ raw: String, flow: [UInt64: DisassemblyFlow]) -> [DisassemblyLine] {
        guard let ops = try? JSONDecoder().decode([R2DisasmOp].self, from: Data(raw.utf8)) else {
            return []
        }
        return ops.filter { $0.isInstructionEntry }.map { $0.toDisassemblyLine(flow: flow[$0.addrValue]) }
    }

    private func flowTargets(forCommand command: String) async -> [UInt64: DisassemblyFlow] {
        let raw = await r2.cmd(command).output ?? ""
        guard let ops = try? JSONDecoder().decode([R2FlowOp].self, from: Data(raw.utf8)) else {
            return [:]
        }
        var targets: [UInt64: DisassemblyFlow] = [:]
        for op in ops {
            guard let address = parseHex(op.addr), let jump = op.jump.flatMap(parseHex) else { continue }
            targets[address] = op.type == "call" ? DisassemblyFlow(branch: nil, call: jump) : DisassemblyFlow(branch: jump, call: nil)
        }
        return targets
    }

    public func tracePatchInstruction(at address: UInt64) async -> TracePatchInstruction? {
        await beginRequest()
        let raw = await r2.cmd("pdj 1 @ 0x\(String(address, radix: 16))").output ?? ""
        guard let op = (try? JSONDecoder().decode([R2InstructionOp].self, from: Data(raw.utf8)))?.first else { return nil }
        return TracePatchInstruction(text: StyledText.parseAnsi(op.disasm).plainText, flowType: op.type, arch: processInfo.arch)
    }

    public func runCommand(_ command: String) async -> R2CommandResult {
        await beginRequest()
        return await r2.cmd(command)
    }

    public func findFunctionStart(containing address: UInt64) async -> UInt64? {
        await beginRequest()
        if let module = moduleContaining(address: address) {
            await ensureModuleAnalyzed(module: module)
        }
        return await fetchFunctionBegin(hex: String(address, radix: 16))
    }

    public func findFunctionEnd(containing address: UInt64) async -> UInt64? {
        await beginRequest()
        if let module = moduleContaining(address: address) {
            await ensureModuleAnalyzed(module: module)
        }
        return await fetchFunctionEnd(hex: String(address, radix: 16))
    }

    public func currentSeek() async -> UInt64? {
        await beginRequest()
        let raw = (await r2.cmd("?v $$").output ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return parseHex(raw)
    }

    public func seek(to address: UInt64) async {
        await beginRequest()
        await r2.cmd("s 0x\(String(address, radix: 16))")
    }

    public func applyInsightName(at address: UInt64, title: String) async {
        await beginRequest()
        if let module = moduleContaining(address: address) {
            await ensureModuleAnalyzed(module: module)
        }
        let hex = String(address, radix: 16)
        let flag = "insight." + r2FlagSafe(title)
        _ = await r2.cmd("f \(flag) @ 0x\(hex)")
        if await fetchFunctionBegin(hex: hex) == address {
            _ = await r2.cmd("afn \(r2FlagSafe(title)) @ 0x\(hex)")
        }
    }

    private func moduleContaining(address: UInt64) -> ProcessModule? {
        modulesProvider().first { address >= $0.base && address < ($0.base &+ $0.size) }
    }

    private func ensureModuleAnalyzed(module: ProcessModule) async {
        if analyzedModules.contains(module.path) { return }
        if let pending = pendingAnalyses[module.path] {
            await pending.value
            return
        }
        let analysis = Task { await analyzeModule(module) }
        pendingAnalyses[module.path] = analysis
        await analysis.value
        pendingAnalyses[module.path] = nil
    }

    private func analyzeModule(_ module: ProcessModule) async {
        setAnalysisStatus(.analyzing, path: module.path)

        let identity = try? await introspector.getModuleIdentity(name: module.path)

        if let existing = try? store.fetchModuleAnalysis(sessionID: sessionID, modulePath: module.path),
            canReuse(existing, currentIdentity: identity),
            !existing.functions.isEmpty
        {
            let blocksMissing = existing.functions.allSatisfy { $0.blocks.isEmpty }
            if !(blocksMissing && introspector.isAvailable) {
                setAnalysisStatus(.analyzed, path: module.path)
                await replayAnalysis(existing, module: module)
                return
            }
        }

        guard introspector.isAvailable else {
            setAnalysisStatus(.notAnalyzed, path: module.path)
            return
        }
        setAnalysisStatus(.analyzed, path: module.path)

        let ranges = (try? await introspector.enumerateModuleRanges(name: module.path)) ?? []
        let stub = ModuleAnalysis(
            sessionID: sessionID,
            modulePath: module.path,
            moduleUUID: identity,
            mappedRanges: ranges,
            functions: []
        )
        try? store.save(stub)

        let known = (try? await introspector.enumerateModuleFunctions(name: module.path)) ?? []
        var functions = await registerKnownFunctions(known: known, module: module)
        await runBoundedPreludeScan(ranges: ranges, module: module)
        await harvestPreludeFunctions(module: module, into: &functions)
        await harvestBasicBlocks(module: module, into: &functions)

        let analysis = ModuleAnalysis(
            sessionID: sessionID,
            modulePath: module.path,
            moduleUUID: identity,
            mappedRanges: ranges,
            functions: functions
        )
        try? store.save(analysis)
        onAnalysisSaved?(analysis)

        await applyUserInsightNames(inModule: module)
    }

    private func setAnalysisStatus(_ status: ModuleAnalysisStatus, path: String) {
        switch status {
        case .analyzed:
            analyzingModules.remove(path)
            analyzedModules.insert(path)
        case .analyzing:
            analyzingModules.insert(path)
        case .notAnalyzed:
            analyzingModules.remove(path)
            analyzedModules.remove(path)
        }
        onAnalysisStateChanged?(path, status)
    }

    public var insightDisplayTitle: ((AddressInsight) -> String)?

    private func applyUserInsightNames(inModule module: ProcessModule) async {
        guard let title = insightDisplayTitle else { return }
        let lo = module.base
        let hi = module.base &+ module.size
        let insights = (try? store.fetchInsights(sessionID: sessionID)) ?? []
        for insight in insights where insight.parentInsightID == nil {
            guard let address = insight.lastResolvedAddress, address >= lo, address < hi else { continue }
            await applyInsightName(at: address, title: title(insight))
        }
    }

    private func canReuse(_ analysis: ModuleAnalysis, currentIdentity: String?) -> Bool {
        guard let currentIdentity else { return true }
        return analysis.moduleUUID == currentIdentity
    }

    private func replayAnalysis(_ analysis: ModuleAnalysis, module: ProcessModule) async {
        for function in analysis.functions {
            let addr = module.base &+ function.offset
            await defineFunction(at: addr, name: function.name)
        }
    }

    private func registerKnownFunctions(known: [ModuleFunction], module: ProcessModule) async -> [ModuleAnalysis.Function] {
        var result: [ModuleAnalysis.Function] = []

        for function in known {
            await defineFunction(at: module.base &+ function.offset, name: function.name)
            result.append(.init(offset: function.offset, name: function.name, source: function.source))
        }

        return result
    }

    private func runBoundedPreludeScan(ranges: [ProcessNode.ModuleRange], module: ProcessModule) async {
        for range in ranges where range.protection.contains("x") {
            let lo = module.base &+ range.offset
            let hi = lo &+ range.size
            _ = await r2.cmd("e search.from=0x\(String(lo, radix: 16))")
            _ = await r2.cmd("e search.to=0x\(String(hi, radix: 16))")
            _ = await r2.cmd("aap")
        }
    }

    private func harvestPreludeFunctions(module: ProcessModule, into functions: inout [ModuleAnalysis.Function]) async {
        let raw = await r2.cmd("aflqj").output ?? ""
        guard let entries = try? JSONDecoder().decode([R2Hex].self, from: Data(raw.utf8)) else { return }
        let lo = module.base
        let hi = module.base &+ module.size
        var seen = Set(functions.map(\.offset))
        for entry in entries {
            let absolute = entry.value
            guard absolute >= lo, absolute < hi else { continue }
            let offset = absolute &- lo
            if seen.contains(offset) { continue }
            seen.insert(offset)
            functions.append(.init(offset: offset, name: nil, source: .prelude))
        }
    }

    private func harvestBasicBlocks(module: ProcessModule, into functions: inout [ModuleAnalysis.Function]) async {
        for index in functions.indices {
            let entry = module.base &+ functions[index].offset
            let raw = await r2.cmd("afbj @ 0x\(String(entry, radix: 16))").output ?? ""
            guard let entries = try? JSONDecoder().decode([R2BasicBlockEntry].self, from: Data(raw.utf8)) else { continue }
            functions[index].blocks = entries
                .compactMap { block -> ModuleAnalysis.Function.Block? in
                    guard block.addr.value >= module.base else { return nil }
                    return .init(offset: block.addr.value &- module.base, size: block.size.value)
                }
                .sorted { $0.offset < $1.offset }
        }
    }

    private func defineFunction(at address: UInt64, name: String?) async {
        guard address != 0 else { return }
        let hex = String(address, radix: 16)
        let flag = (name?.isEmpty == false) ? r2FlagSafe(name!) : "fcn.\(hex)"
        _ = await r2.cmd("af \(flag) 0x\(hex)")
    }

    private func r2FlagSafe(_ name: String) -> String {
        name.map { c -> Character in
            if c.isLetter || c.isNumber || c == "_" || c == "." { return c }
            return "_"
        }.reduce(into: "") { $0.append($1) }
    }

    private func fetchFunctionBegin(hex: String) async -> UInt64? {
        let result = await r2.cmd("?v $FB @ 0x\(hex)")
        if result.hasErrors { return nil }
        let raw = (result.output ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = parseHex(raw), value != 0 else { return nil }
        return value
    }

    private func parseHex(_ text: String) -> UInt64? {
        let lower = text.lowercased()
        if lower.hasPrefix("0x") {
            return UInt64(lower.dropFirst(2), radix: 16)
        }
        return UInt64(lower, radix: 16) ?? UInt64(lower)
    }

    public func decompile(at address: UInt64) async -> R2CommandResult {
        await beginRequest()
        let hex = String(address, radix: 16)
        await r2.cmd("af @ 0x\(hex)")
        return await r2.cmd("pdc @ 0x\(hex)")
    }

    private func beginRequest() async {
        memory.forgetAll()
        await ensureOpened()
    }

    private func ensureOpened() async {
        if let openTask {
            await openTask.value
            return
        }

        let task = Task { @MainActor in
            let r2 = await R2Core.create()
            self.r2 = r2

            await r2.registerIOPlugin(
                provider: ProcessMemoryIOProvider(reader: reader, pages: memory),
                uriSchemes: ["frida-mem://"]
            )

            await r2.setColorLimit(.mode16M)

            await r2.config.set("log.quiet", bool: true)
            await r2.config.set("scr.utf8", bool: true)
            await r2.config.set("scr.color", colorMode: .mode16M)
            await r2.config.set("cfg.json.num", string: "hex")
            await r2.config.set("asm.emu", bool: true)
            await r2.config.set("emu.str", bool: true)
            await r2.config.set("anal.cc", string: "cdecl")

            await r2.config.set("asm.os", string: processInfo.platform)
            await r2.config.set("asm.arch", string: Self.r2Arch(fromFridaArch: processInfo.arch))
            await r2.config.set("asm.bits", int: processInfo.pointerSize * 8)
            await Self.keepESILFromSearchingForAStack(in: r2)

            await r2.cmd("on frida-mem://0x0 0 rx")
            await r2.cmd("=!")

            await self.applyUserInsightNames()
        }

        openTask = task
        await task.value
    }

    private static func keepESILFromSearchingForAStack(in r2: R2Core) async {
        await r2.config.set("esil.stack.addr", int: 0)
        await r2.config.set("io.mapinc", int: 0)
    }

    private func applyUserInsightNames() async {
        guard let title = insightDisplayTitle else { return }
        let insights = (try? store.fetchInsights(sessionID: sessionID)) ?? []
        for insight in insights where insight.parentInsightID == nil {
            guard let address = insight.lastResolvedAddress else { continue }
            let hex = String(address, radix: 16)
            let flag = "insight." + r2FlagSafe(title(insight))
            _ = await r2.cmd("f \(flag) @ 0x\(hex)")
        }
    }

    static func r2ThemeName(for appearance: Appearance) -> String {
        switch appearance {
        case .dark: return "default"
        case .light: return "iaito"
        }
    }

    public static func r2Arch(fromFridaArch arch: String) -> String {
        switch arch {
        case "ia32", "x64":
            return "x86"
        case "arm64":
            return "arm"
        default:
            return arch
        }
    }
}

@MainActor
public protocol PageKeying: AnyObject {
    func attribution(pageBase: UInt64) async -> PageAttribution
    func moduleUUID(forPath path: String) async -> String?
    var processIdentity: String? { get }
}

public enum PageAttribution: Sendable {
    case module(ProcessModule)
    case anonymous
    case ephemeral
}

@MainActor
public final class CachingMemoryReader: MemoryReader {
    private let sessionID: UUID
    private let store: ProjectStore
    private let keying: PageKeying
    public var live: (MemoryReader & MemoryWriter)?
    public var publish: ((MemoryPagePublish) -> Void)?
    public var fetchRemote: ((MemoryPageRegion) async -> Data?)?

    private var ephemeralCache: [UInt64: Data] = [:]
    private var residentPages: [MemoryPageRegion: Data] = [:]
    private var unreadablePages: Set<UInt64> = []

    public init(sessionID: UUID, store: ProjectStore, keying: PageKeying, live: (MemoryReader & MemoryWriter)?) {
        self.sessionID = sessionID
        self.store = store
        self.keying = keying
        self.live = live
    }

    public func read(at address: UInt64, count: Int) async throws -> [UInt8] {
        var output: [UInt8] = []
        output.reserveCapacity(count)

        var cursor = address
        while output.count < count {
            let page = try await pageContaining(address: cursor)
            let offsetInPage = Int(cursor &- page.base)
            let copyCount = min(page.bytes.count - offsetInPage, count - output.count)
            let slice = page.bytes.subdata(in: offsetInPage..<(offsetInPage + copyCount))
            output.append(contentsOf: slice)
            cursor &+= UInt64(copyCount)
        }
        return output
    }

    public func write(_ bytes: [UInt8], at address: UInt64) async throws {
        guard let live else {
            throw DisassemblyError.detached
        }
        try await live.write(bytes, at: address)
        await forget(from: address, count: bytes.count)
    }

    public func forget(from address: UInt64, count: Int) async {
        let end = address &+ UInt64(count)
        var cursor = MemoryPage.base(of: address)
        while cursor < end {
            forget(await pageKey(for: cursor))
            cursor = cursor &+ MemoryPage.size
        }
    }

    public func forgetPages(ofModuleUUID uuid: String) {
        residentPages = residentPages.filter { region, _ in
            guard case .module(let pageUUID, _) = region else { return true }
            return pageUUID != uuid
        }
    }

    private func pageContaining(address: UInt64) async throws -> ResolvedPage {
        let key = await pageKey(for: address)
        if let bytes = cachedBytes(for: key) {
            return ResolvedPage(base: key.pageBase, bytes: bytes)
        }
        if unreadablePages.contains(key.pageBase) {
            throw DisassemblyError.unreadable(pageAddress: key.pageBase)
        }
        if let remote = try await fetchRemoteBytes(for: key) {
            persist(key, bytes: remote, publishToRoom: false)
            return ResolvedPage(base: key.pageBase, bytes: remote)
        }
        guard let live else {
            throw DisassemblyError.notCached(pageAddress: key.pageBase)
        }
        let raw: [UInt8]
        do {
            raw = try await live.read(at: key.pageBase, count: Int(MemoryPage.size))
        } catch let error as DisassemblyError {
            throw error
        } catch {
            unreadablePages.insert(key.pageBase)
            throw DisassemblyError.unreadable(pageAddress: key.pageBase)
        }
        let bytes = Data(raw)
        persist(key, bytes: bytes, publishToRoom: true)
        return ResolvedPage(base: key.pageBase, bytes: bytes)
    }

    private func ephemeralBytes(at pageBase: UInt64) -> Data? {
        ephemeralCache[pageBase]
    }

    private func fetchRemoteBytes(for key: PageKey) async throws -> Data? {
        guard let fetchRemote, case .mapped(let region) = key.region else { return nil }
        return await fetchRemote(region)
    }

    private func pageKey(for address: UInt64) async -> PageKey {
        let base = MemoryPage.base(of: address)
        switch await keying.attribution(pageBase: base) {
        case .module(let module):
            guard let uuid = await keying.moduleUUID(forPath: module.path) else {
                return PageKey(pageBase: base, region: .ephemeral)
            }
            return PageKey(pageBase: base, region: .mapped(.module(uuid: uuid, offset: base &- module.base)))
        case .anonymous:
            guard let identity = keying.processIdentity else {
                return PageKey(pageBase: base, region: .ephemeral)
            }
            return PageKey(pageBase: base, region: .mapped(.anonymous(identity: identity, address: base)))
        case .ephemeral:
            return PageKey(pageBase: base, region: .ephemeral)
        }
    }

    private func cachedBytes(for key: PageKey) -> Data? {
        guard case .mapped(let region) = key.region else {
            return ephemeralBytes(at: key.pageBase)
        }
        if let resident = residentPages[region] {
            return resident
        }
        let stored = storedBytes(for: region)
        residentPages[region] = stored
        return stored
    }

    private func storedBytes(for region: MemoryPageRegion) -> Data? {
        switch region {
        case .module(let uuid, let offset):
            return (try? store.fetchMemoryPage(sessionID: sessionID, moduleUUID: uuid, offset: offset))?.bytes
        case .anonymous(let identity, let address):
            return (try? store.fetchMemoryPage(sessionID: sessionID, processIdentity: identity, address: address))?.bytes
        }
    }

    private func forget(_ key: PageKey) {
        unreadablePages.remove(key.pageBase)
        guard case .mapped(let region) = key.region else {
            ephemeralCache[key.pageBase] = nil
            return
        }
        residentPages[region] = nil
        switch region {
        case .module(let uuid, let offset):
            try? store.deleteMemoryPage(sessionID: sessionID, moduleUUID: uuid, offset: offset)
        case .anonymous(let identity, let address):
            try? store.deleteMemoryPage(sessionID: sessionID, processIdentity: identity, address: address)
        }
    }

    private func persist(_ key: PageKey, bytes: Data, publishToRoom: Bool) {
        guard case .mapped(let region) = key.region else {
            ephemeralCache[key.pageBase] = bytes
            return
        }
        residentPages[region] = bytes
        switch region {
        case .module(let uuid, let offset):
            try? store.save(MemoryPageModule(sessionID: sessionID, moduleUUID: uuid, offset: offset, bytes: bytes))
        case .anonymous(let identity, let address):
            try? store.save(MemoryPageAnon(sessionID: sessionID, processIdentity: identity, address: address, bytes: bytes))
        }
        if publishToRoom {
            publish?(MemoryPagePublish(region: region, bytes: bytes))
        }
    }

    private struct PageKey {
        let pageBase: UInt64
        let region: Region

        enum Region {
            case mapped(MemoryPageRegion)
            case ephemeral
        }
    }

    private struct ResolvedPage {
        let base: UInt64
        let bytes: Data
    }
}

public enum DisassemblyError: Error, LocalizedError {
    case notCached(pageAddress: UInt64)
    case unreadable(pageAddress: UInt64)
    case notShared(address: UInt64)
    case detached

    public var errorDescription: String? {
        switch self {
        case .notCached(let page):
            return "No cached memory at 0x\(String(page, radix: 16)). Reattach to fetch it."
        case .unreadable(let page):
            return "Nothing readable is mapped at 0x\(String(page, radix: 16))."
        case .notShared(let address):
            return "The host’s session has not shared memory at 0x\(String(address, radix: 16)), so it cannot be read here."
        case .detached:
            return "Operation requires a live session."
        }
    }
}

private final class ProcessMemoryIOProvider: R2IOProvider, @unchecked Sendable {
    unowned let reader: MemoryReader
    let pages: ProcessMemoryPages

    init(reader: MemoryReader, pages: ProcessMemoryPages) {
        self.reader = reader
        self.pages = pages
    }

    func supports(path: String, many: Bool) -> Bool {
        path.hasPrefix("frida-mem://")
    }

    func open(path: String, access: R2IOAccess, mode: Int32) throws -> R2IOFile {
        guard let req = FridaMemURI.parse(path) else {
            throw NSError(domain: "LumaCore", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid frida-mem URI"])
        }
        let source = R2IOAsyncFileAdapter(asyncFile: ProcessMemoryIOFile(reader: reader, baseAddress: req.baseAddress))
        return PageCachingIOFile(source: source, pages: pages)
    }
}

private final class ProcessMemoryIOFile: R2IOAsyncFile, @unchecked Sendable {
    private unowned let reader: MemoryReader
    private let baseAddress: UInt64

    init(reader: MemoryReader, baseAddress: UInt64) {
        self.reader = reader
        self.baseAddress = baseAddress
    }

    func close() async throws {}

    func read(at offset: UInt64, count: Int) async throws -> [UInt8] {
        try await reader.read(at: baseAddress &+ offset, count: count)
    }

    func write(at offset: UInt64, bytes: [UInt8]) async throws -> Int { 0 }
    func size() async throws -> UInt64 { UInt64.max }
    func setSize(_ size: UInt64) async throws {}
}

private final class PageCachingIOFile: R2IOFile, @unchecked Sendable {
    private let source: R2IOFile
    private let pages: ProcessMemoryPages

    init(source: R2IOFile, pages: ProcessMemoryPages) {
        self.source = source
        self.pages = pages
    }

    func close() throws {
        try source.close()
    }

    func read(at offset: UInt64, count: Int) throws -> [UInt8] {
        try pages.read(at: offset, count: count) { pageOffset in
            try source.read(at: pageOffset, count: Int(MemoryPage.size))
        }
    }

    func write(at offset: UInt64, bytes: [UInt8]) throws -> Int { 0 }
    func size() throws -> UInt64 { UInt64.max }
    func setSize(_ size: UInt64) throws {}
}

private final class ProcessMemoryPages: Sendable {
    private let pages = Mutex<[UInt64: Result<[UInt8], any Error>]>([:])

    func forgetAll() {
        pages.withLock { $0.removeAll() }
    }

    func read(at offset: UInt64, count: Int, fetchingPagesWith fetch: (UInt64) throws -> [UInt8]) throws -> [UInt8] {
        var output: [UInt8] = []
        output.reserveCapacity(count)
        var cursor = offset
        while output.count < count {
            let base = MemoryPage.base(of: cursor)
            let page = try page(at: base, fetchingWith: fetch)
            let start = Int(cursor &- base)
            let length = min(page.count - start, count - output.count)
            output.append(contentsOf: page[start..<(start + length)])
            cursor &+= UInt64(length)
        }
        return output
    }

    private func page(at base: UInt64, fetchingWith fetch: (UInt64) throws -> [UInt8]) throws -> [UInt8] {
        if let known = pages.withLock({ $0[base] }) {
            return try known.get()
        }
        let fetched = Result { try fetch(base) }
        pages.withLock { $0[base] = fetched }
        return try fetched.get()
    }
}

private struct FridaMemURI {
    let baseAddress: UInt64

    nonisolated static func parse(_ uri: String) -> FridaMemURI? {
        guard let url = URL(string: uri), url.scheme == "frida-mem" else { return nil }
        let raw = url.host ?? ""
        guard raw.hasPrefix("0x"), let base = UInt64(raw.dropFirst(2), radix: 16) else { return nil }
        return FridaMemURI(baseAddress: base)
    }
}

private struct R2Hex: Decodable {
    let value: UInt64

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let text = try? container.decode(String.self) {
            let trimmed = text.hasPrefix("0x") ? String(text.dropFirst(2)) : text
            guard let parsed = UInt64(trimmed, radix: 16) else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "invalid hex: \(text)")
            }
            value = parsed
            return
        }
        value = try container.decode(UInt64.self)
    }
}

private struct R2BasicBlockEntry: Decodable {
    let addr: R2Hex
    let size: R2Hex
}

struct DisassemblyFlow {
    let branch: UInt64?
    let call: UInt64?
}

private struct R2InstructionOp: Decodable {
    let disasm: String
    let type: String
}

private struct R2FlowOp: Decodable {
    let addr: String
    let type: String?
    let jump: String?
}

private struct R2DisasmOp: Decodable {
    let addr: String
    let text: String

    var addrValue: UInt64 { UInt64(addr.dropFirst(2), radix: 16) ?? 0 }

    var isInstructionEntry: Bool {
        StyledText.parseAnsi(text).plainText.contains(addr)
    }

    func toDisassemblyLine(flow: DisassemblyFlow?) -> DisassemblyLine {
        let styled = StyledText.parseAnsi(text)
        let plain = styled.plainText

        let addrR = plain.range(of: addr) ?? plain.startIndex..<plain.startIndex
        let addrStart = plain.distance(from: plain.startIndex, to: addrR.lowerBound)
        let addrEnd = plain.distance(from: plain.startIndex, to: addrR.upperBound)

        let afterAddr = plain[addrR.upperBound...]
        let trimmedAfterAddr = afterAddr.drop(while: { $0 == " " || $0 == "\t" })
        let bytesStartInAfter = afterAddr.distance(from: afterAddr.startIndex, to: trimmedAfterAddr.startIndex)
        let bytesStart = addrEnd + bytesStartInAfter

        let bytesToken = trimmedAfterAddr.prefix { $0 != " " && $0 != "\t" }
        let bytesEnd = bytesStart + bytesToken.count

        var remStart = bytesEnd
        while remStart < plain.count {
            let idx = plain.index(plain.startIndex, offsetBy: remStart)
            if plain[idx] == " " || plain[idx] == "\t" { remStart += 1 } else { break }
        }
        let remainder = String(plain.dropFirst(remStart))

        let asmPlain: String
        let commentPlain: String?
        if let semi = remainder.firstIndex(of: ";") {
            asmPlain = remainder[..<semi].trimmingCharacters(in: .whitespaces)
            commentPlain = remainder[semi...].trimmingCharacters(in: .whitespaces)
        } else {
            asmPlain = remainder.trimmingCharacters(in: .whitespaces)
            commentPlain = nil
        }

        let asmOffsetInRem = remainder.range(of: asmPlain)?.lowerBound ?? remainder.startIndex
        let asmStart = remStart + remainder.distance(from: remainder.startIndex, to: asmOffsetInRem)
        let asmEnd = asmStart + asmPlain.count

        let commentSlice: StyledText?
        if let commentPlain, let cr = remainder.range(of: commentPlain) {
            let cStart = remStart + remainder.distance(from: remainder.startIndex, to: cr.lowerBound)
            let cEnd = cStart + commentPlain.count
            commentSlice = styled.slice(charRange: cStart..<cEnd)
        } else {
            commentSlice = nil
        }

        return DisassemblyLine(
            address: addrValue,
            branchTarget: flow?.branch,
            callTarget: flow?.call,
            addressText: styled.slice(charRange: addrStart..<addrEnd),
            bytesText: styled.slice(charRange: bytesStart..<bytesEnd),
            asmText: styled.slice(charRange: asmStart..<asmEnd),
            commentText: commentSlice
        )
    }
}
