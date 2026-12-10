import Adw
import Foundation
import Gtk
import LumaCore

@MainActor
final class TraceModuleList {
    var button: MenuButton { drillDown.button }

    var onChoose: (TraceFunctionActivity) -> Void = { _ in }

    private let drillDown = TraceDrillDown<Row>(
        tooltip: "Show the modules and functions called", placeholder: "Module or function",
        emptyMessage: "No matching modules or functions", makeRow: TraceModuleList.makeRow)
    private let orderToggles = Adw.ToggleGroup()
    private var modules: [TraceModuleActivity] = []
    private var order = Order(rawValue: LumaState.shared.traceModuleListOrder ?? "") ?? .firstSeen
    private var query = ""
    private var expanded: Set<String> = []

    private enum Order: String, CaseIterable {
        case firstSeen
        case name
        case calls

        var title: String {
            switch self {
            case .firstSeen: "First Seen"
            case .name: "Name"
            case .calls: "Calls"
            }
        }
    }

    private enum Row {
        case module(TraceModuleActivity, isExpanded: Bool)
        case function(TraceFunctionActivity)
    }

    init() {
        for order in Order.allCases {
            let toggle = Adw.Toggle()
            toggle.name = order.rawValue
            toggle.label = order.title
            orderToggles.add(toggle: toggle)
        }
        orderToggles.activeName = order.rawValue
        orderToggles.valign = .center
        drillDown.addHeaderControl(orderToggles)
        button.visible = false

        orderToggles.onNotifyActiveName { [weak self] toggles, _ in
            MainActor.assumeIsolated {
                guard let self, let order = Order(rawValue: toggles.activeName) else { return }
                self.order = order
                LumaState.shared.traceModuleListOrder = order.rawValue
                self.refresh()
            }
        }
        drillDown.onShow = { [weak self] in
            self?.expanded = []
            self?.refresh()
        }
        drillDown.onQueryChanged = { [weak self] query in
            guard let self else { return }
            self.query = query
            self.refresh()
        }
        drillDown.onActivate = { [weak self] row in
            self?.activate(row)
        }
    }

    func show(_ newModules: [TraceModuleActivity]) {
        modules = newModules
        drillDown.setTitle(modules.count == 1 ? "1 module" : "\(modules.count.formatted()) modules")
        button.visible = !modules.isEmpty
        refresh()
    }

    private func activate(_ row: Row) {
        switch row {
        case .module(let module, let isExpanded):
            if isExpanded {
                expanded.remove(module.id)
            } else {
                expanded.insert(module.id)
            }
            refresh()
        case .function(let function):
            drillDown.dismiss()
            onChoose(function)
        }
    }

    private func refresh() {
        drillDown.show(
            matches().flatMap { match -> [Row] in
                let isExpanded = match.isNarrowed || expanded.contains(match.module.id)
                return [.module(match.module, isExpanded: isExpanded)] + (isExpanded ? match.functions.map(Row.function) : [])
            })
    }

    private func matches() -> [Match] {
        let matches = modules.compactMap { module -> Match? in
            if query.isEmpty || (module.path ?? "").localizedCaseInsensitiveContains(query) {
                return Match(module: module, functions: ordered(module.functions), isNarrowed: false)
            }
            let functions = module.functions.filter { $0.name.localizedCaseInsensitiveContains(query) }
            return functions.isEmpty ? nil : Match(module: module, functions: ordered(functions), isNarrowed: true)
        }
        switch order {
        case .firstSeen:
            return matches
        case .name:
            return matches.sorted { ($0.module.name ?? "").localizedStandardCompare($1.module.name ?? "") == .orderedAscending }
        case .calls:
            return matches.sorted { $0.module.callCount > $1.module.callCount }
        }
    }

    private func ordered(_ functions: [TraceFunctionActivity]) -> [TraceFunctionActivity] {
        switch order {
        case .firstSeen:
            functions
        case .name:
            functions.sorted { $0.shortName.localizedStandardCompare($1.shortName) == .orderedAscending }
        case .calls:
            functions.sorted { $0.callCount > $1.callCount }
        }
    }

    private static func makeRow(_ row: Row) -> Widget {
        switch row {
        case .module(let module, let isExpanded):
            return makeModuleRow(module, isExpanded: isExpanded)
        case .function(let function):
            return makeFunctionRow(function)
        }
    }

    private static func makeModuleRow(_ module: TraceModuleActivity, isExpanded: Bool) -> Widget {
        let disclosure = Gtk.Image(iconName: isExpanded ? "pan-down-symbolic" : "pan-end-symbolic")
        disclosure.add(cssClass: "dim-label")

        let name = Label(str: module.name ?? "Outside any module")
        name.halign = .start
        name.hexpand = true
        name.ellipsize = .middle
        name.add(cssClass: "monospace")
        name.add(cssClass: module.name == nil ? "dim-label" : "heading")

        let tally = Label(str: "\(count(module.functions.count, "function")) \u{00B7} \(count(module.callCount, "call"))")
        tally.add(cssClass: "caption")
        tally.add(cssClass: "numeric")
        tally.add(cssClass: "dim-label")

        let row = Box(orientation: .horizontal, spacing: 6)
        row.marginTop = 4
        row.marginBottom = 4
        row.tooltipText = module.path
        row.append(child: disclosure)
        row.append(child: name)
        row.append(child: tally)
        return row
    }

    private static func makeFunctionRow(_ function: TraceFunctionActivity) -> Widget {
        let name = Label(str: function.shortName)
        name.halign = .start
        name.hexpand = true
        name.ellipsize = .middle
        name.add(cssClass: "monospace")

        let calls = Label(str: count(function.callCount, "call"))
        calls.add(cssClass: "caption")
        calls.add(cssClass: "numeric")
        calls.add(cssClass: "dim-label")

        let row = Box(orientation: .horizontal, spacing: 8)
        row.marginStart = 22
        row.marginTop = 2
        row.marginBottom = 2
        row.tooltipText = function.name
        row.append(child: name)
        row.append(child: calls)
        return row
    }

    private static func count(_ value: Int, _ noun: String) -> String {
        value == 1 ? "1 \(noun)" : "\(value.formatted()) \(noun)s"
    }

    private struct Match {
        let module: TraceModuleActivity
        let functions: [TraceFunctionActivity]
        let isNarrowed: Bool
    }
}
