import LumaCore
import SwiftUI

struct TraceModuleList: View {
    let modules: [TraceModuleActivity]
    let choose: (TraceFunctionActivity) -> Void

    @AppStorage("traceModuleListOrder") private var order: Order = .firstSeen
    @State private var query = ""
    @State private var expanded: Set<String> = []

    enum Order: String, CaseIterable {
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

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                TextField("Filter", text: $query, prompt: Text("Module or function"))
                    .textFieldStyle(.roundedBorder)
                Picker("Order", selection: $order) {
                    ForEach(Order.allCases, id: \.self) { order in
                        Text(order.title).tag(order)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
            .padding(8)
            Divider()
            list(of: matching(modules))
        }
        .frame(width: 520, height: 460)
    }

    private func list(of shown: [Match]) -> some View {
        List {
            ForEach(shown, id: \.module.id) { match in
                DisclosureGroup(isExpanded: isExpanded(match)) {
                    ForEach(match.functions) { function in
                        functionRow(function)
                    }
                } label: {
                    moduleRow(match.module)
                }
            }
        }
        .listStyle(.plain)
        .overlay {
            if shown.isEmpty {
                Text("No matching modules or functions")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func moduleRow(_ module: TraceModuleActivity) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(module.name ?? "Outside any module")
                .font(.callout.monospaced().weight(.medium))
                .foregroundStyle(module.name == nil ? .secondary : .primary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 8)
            Text("\(count(module.functions.count, "function")) \u{00B7} \(count(module.callCount, "call"))")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .help(module.path ?? "")
    }

    private func functionRow(_ function: TraceFunctionActivity) -> some View {
        Button {
            choose(function)
        } label: {
            HStack(alignment: .firstTextBaseline) {
                Text(function.shortName)
                    .font(.callout.monospaced())
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 8)
                Text(count(function.callCount, "call"))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(function.name)
    }

    private func isExpanded(_ match: Match) -> Binding<Bool> {
        Binding {
            match.isNarrowed || expanded.contains(match.module.id)
        } set: { isExpanded in
            if isExpanded {
                expanded.insert(match.module.id)
            } else {
                expanded.remove(match.module.id)
            }
        }
    }

    private func matching(_ modules: [TraceModuleActivity]) -> [Match] {
        let needle = query.trimmingCharacters(in: .whitespaces)
        let matches = modules.compactMap { module -> Match? in
            if needle.isEmpty || (module.path ?? "").localizedCaseInsensitiveContains(needle) {
                return Match(module: module, functions: ordered(module.functions), isNarrowed: false)
            }
            let functions = module.functions.filter { $0.name.localizedCaseInsensitiveContains(needle) }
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

    private func count(_ value: Int, _ noun: String) -> String {
        value == 1 ? "1 \(noun)" : "\(value.formatted()) \(noun)s"
    }

    private struct Match {
        let module: TraceModuleActivity
        let functions: [TraceFunctionActivity]
        let isNarrowed: Bool
    }
}
