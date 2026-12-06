import Foundation

struct SymbolNaming: Sendable {
    let sessionID: UUID
    let modules: [ProcessModule]
    let insightTitles: [UInt64: String]
    let store: ProjectStore

    struct Outcome: Sendable {
        let displays: [SymbolDisplay]
        let learnedSymbols: [SessionOp.UpdateModuleSymbols.Entry]
    }

    func name(_ addresses: [UInt64], live: [SymbolicateResult?]) -> Outcome {
        var liveByAddress: [UInt64: SymbolicateResult] = [:]
        for (address, result) in zip(addresses, live) {
            if let result { liveByAddress[address] = result }
        }
        let layout = ModuleLayout(modules)
        let learned = learnedSymbols(liveByAddress, layout: layout)
        try? store.upsertModuleSymbols(sessionID: sessionID, entries: learned)
        let displays =
            (try? store.readModuleSymbols(sessionID: sessionID) { index in
                addresses.map { display(of: $0, live: liveByAddress[$0], layout: layout, index: index) }
            }) ?? []
        return Outcome(displays: displays, learnedSymbols: learned)
    }

    private func learnedSymbols(
        _ liveByAddress: [UInt64: SymbolicateResult], layout: ModuleLayout
    ) -> [SessionOp.UpdateModuleSymbols.Entry] {
        liveByAddress.compactMap { address, result in
            guard let module = layout.module(named: result.module) else { return nil }
            let entryAddress = address &- (result.offset ?? 0)
            guard entryAddress >= module.base, entryAddress < (module.base &+ module.size) else { return nil }
            return .init(modulePath: module.path, offset: entryAddress &- module.base, name: result.name)
        }
    }

    private func display(of address: UInt64, live: SymbolicateResult?, layout: ModuleLayout, index: ModuleSymbolIndex) -> SymbolDisplay {
        let module = layout.module(containing: address)
        let startsFunction = module.map { self.startsFunction(at: address, in: $0, index: index) } ?? false
        if let overlay = overlay(of: address, module: module, index: index) {
            return SymbolDisplay(
                primary: overlay.title + offsetSuffix(overlay.offset),
                source: live?.source,
                raw: live,
                overlay: overlay,
                startsFunction: startsFunction
            )
        }
        if let live {
            return SymbolDisplay(primary: live.qualifiedName, source: live.source, raw: live, startsFunction: startsFunction)
        }
        if let module, let derived = derivedName(of: address, module: module, index: index) {
            return SymbolDisplay(primary: derived, startsFunction: startsFunction)
        }
        let anchor: AddressAnchor = module.map { .moduleOffset(name: $0.name, offset: address &- $0.base) } ?? .absolute(address)
        return SymbolDisplay(primary: anchor.displayString)
    }

    private func startsFunction(at address: UInt64, in module: ProcessModule, index: ModuleSymbolIndex) -> Bool {
        let offset = address &- module.base
        return index.enclosingSymbol(modulePath: module.path, offset: offset)?.offset == offset
            || index.enclosingFunction(modulePath: module.path, offset: offset)?.functionOffset == offset
    }

    private func overlay(of address: UInt64, module: ProcessModule?, index: ModuleSymbolIndex) -> SymbolDisplay.Overlay? {
        if let title = insightTitles[address] {
            return SymbolDisplay.Overlay(title: title, offset: 0)
        }
        guard !insightTitles.isEmpty, let module,
            let function = index.enclosingFunction(modulePath: module.path, offset: address &- module.base)
        else { return nil }
        let entryAddress = module.base &+ function.functionOffset
        guard let title = insightTitles[entryAddress] else { return nil }
        return SymbolDisplay.Overlay(title: title, offset: address &- entryAddress)
    }

    private func derivedName(of address: UInt64, module: ProcessModule, index: ModuleSymbolIndex) -> String? {
        let offset = address &- module.base
        if let symbol = index.enclosingSymbol(modulePath: module.path, offset: offset) {
            return "\(module.name)!\(symbol.name)\(offsetSuffix(offset &- symbol.offset))"
        }
        if let function = index.enclosingFunction(modulePath: module.path, offset: offset) {
            let name = function.name ?? "sub_\(String(function.functionOffset, radix: 16))"
            return "\(module.name)!\(name)\(offsetSuffix(offset &- function.functionOffset))"
        }
        return nil
    }

    private func offsetSuffix(_ offset: UInt64) -> String {
        offset == 0 ? "" : "+0x\(String(offset, radix: 16))"
    }
}

private struct ModuleLayout {
    private let modulesByBase: [ProcessModule]
    private let modulesByName: [String: ProcessModule]

    init(_ modules: [ProcessModule]) {
        modulesByBase = modules.sorted { $0.base < $1.base }
        var byName: [String: ProcessModule] = [:]
        for module in modules {
            if byName[module.name] == nil { byName[module.name] = module }
            if byName[module.path] == nil { byName[module.path] = module }
        }
        modulesByName = byName
    }

    func module(named nameOrPath: String) -> ProcessModule? {
        modulesByName[nameOrPath]
    }

    func module(containing address: UInt64) -> ProcessModule? {
        var low = 0
        var high = modulesByBase.count
        while low < high {
            let mid = (low + high) / 2
            if modulesByBase[mid].base <= address {
                low = mid + 1
            } else {
                high = mid
            }
        }
        guard low > 0 else { return nil }
        let candidate = modulesByBase[low - 1]
        return address < (candidate.base &+ candidate.size) ? candidate : nil
    }
}
