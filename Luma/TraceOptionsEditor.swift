import LumaCore
import SwiftUI

struct TraceScopeEditor: View {
    @Binding var scope: TraceScope
    let modules: [ProcessModule]

    @State private var isPickingModule = false
    @State private var isAddingRange = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Scope", selection: $scope.selection) {
                ForEach(TraceScopeSelection.allCases, id: \.self) { selection in
                    Text(selection.title).tag(selection)
                }
            }
            .pickerStyle(.segmented)

            if scope.selection != .everything {
                targetList
                HStack {
                    Button("Add Module\u{2026}") { isPickingModule = true }
                        .popover(isPresented: $isPickingModule, arrowEdge: .bottom) {
                            ModulePicker(modules: modules, chosen: chosenModuleNames) { name in
                                scope.targets.append(.module(name: name))
                                isPickingModule = false
                            }
                        }
                    Button("Add Range\u{2026}") { isAddingRange = true }
                        .popover(isPresented: $isAddingRange, arrowEdge: .bottom) {
                            RangeForm(modules: modules) { target in
                                if !scope.targets.contains(target) {
                                    scope.targets.append(target)
                                }
                                isAddingRange = false
                            }
                        }
                }
                Picker("Code out of scope", selection: $scope.execution) {
                    ForEach(TraceScopeExecution.allCases, id: \.self) { execution in
                        Text(execution.title).tag(execution)
                    }
                }
                .pickerStyle(.segmented)
                Text(scope.execution.explanation)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var chosenModuleNames: Set<String> {
        Set(scope.targets.compactMap { target in
            if case .module(let name) = target { return name }
            return nil
        })
    }

    @ViewBuilder
    private var targetList: some View {
        if !scope.targets.isEmpty {
            VStack(spacing: 0) {
                ForEach(Array(scope.targets.enumerated()), id: \.element) { index, target in
                    HStack {
                        Text(target.title)
                            .font(target.isModule ? .callout : .callout.monospaced())
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Button {
                            scope.targets.remove(at: index)
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless)
                        .help("Remove")
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    if index < scope.targets.count - 1 {
                        Divider()
                    }
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(Color.secondary.opacity(0.25), lineWidth: 1)
            )
        }
    }
}

struct TraceRegistersToggle: View {
    @Binding var registers: TraceRegisterRecording

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Toggle("Record register values", isOn: recordsAll)
            Text(TraceRegisterRecording.explanation)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var recordsAll: Binding<Bool> {
        Binding(
            get: { registers == .all },
            set: { registers = $0 ? .all : .syscalls }
        )
    }
}

struct TraceSyscallToggle: View {
    @Binding var syscallArguments: TraceSyscallArguments
    let isAvailable: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Toggle("Sample syscall arguments", isOn: isSampled)
                .disabled(!isAvailable)
            Text(isAvailable ? TraceSyscallArguments.explanation : TraceSyscallArguments.unavailable)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var isSampled: Binding<Bool> {
        Binding(
            get: { syscallArguments == .sampled },
            set: { syscallArguments = $0 ? .sampled : .off }
        )
    }
}

private struct ModulePicker: View {
    let modules: [ProcessModule]
    let chosen: Set<String>
    let onPick: (String) -> Void

    @State private var query = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Search modules", text: $query)
                .textFieldStyle(.roundedBorder)
                #if canImport(UIKit)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled(true)
                #endif
            if shown.isEmpty {
                Text(modules.isEmpty ? "Attach to the process to list its modules." : "No module matches.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                List(shown) { module in
                    Button {
                        onPick(module.name)
                    } label: {
                        Text(module.name)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(module.path)
                }
                .listStyle(.plain)
            }
        }
        .padding(12)
        .frame(width: 360, height: 360)
    }

    private var shown: [ProcessModule] {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        return modules.sortedByOrigin().filter { module in
            !chosen.contains(module.name) && (trimmed.isEmpty || module.name.localizedCaseInsensitiveContains(trimmed))
        }
    }
}

private struct RangeForm: View {
    let modules: [ProcessModule]
    let onAdd: (TraceScopeTarget) -> Void

    @State private var start = ""
    @State private var size = ""

    var body: some View {
        VStack(alignment: .trailing, spacing: 8) {
            LabeledContent("Start") {
                TextField("0x1000 or module+0x1000", text: $start)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 220)
            }
            LabeledContent("Size") {
                TextField("0x100", text: $size)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 220)
            }
            Button("Add") {
                if let target { onAdd(target) }
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(target == nil)
        }
        .padding(12)
    }

    private var target: TraceScopeTarget? {
        TraceScopeTarget.range(startingAt: start, size: size, modules: modules)
    }
}
