import LumaCore
import SwiftUI

struct TraceSetupSection: View {
    @Binding var setup: TraceSetup
    let modules: [ProcessModule]
    let registers: [String]
    let syscallTable: SyscallTable?
    let patchSite: (AddressAnchor) async -> TracePatchSite

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Trace Setup")
                .font(.headline)
            Text("Applies to every trace the tracer starts from now on.")
                .font(.caption)
                .foregroundStyle(.secondary)
            TraceScopeEditor(scope: $setup.scope, modules: modules)
            TraceSyscallArgumentsToggle(syscallArguments: $setup.syscallArguments, isAvailable: syscallTable != nil)
            TraceSampleList(samples: $setup.samples, registers: registers)
            TracePatchList(patches: $setup.patches, site: patchSite)
        }
    }
}

private struct TraceSyscallArgumentsToggle: View {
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

private struct TraceSampleList: View {
    @Binding var samples: [TraceSample]
    let registers: [String]

    @State private var editing: TraceSample?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Memory Samples")
                .font(.subheadline.weight(.semibold))
            if samples.isEmpty {
                Text("Choose Sample Memory Here\u{2026} on an instruction to read memory each time it is about to execute. Running traces take samples as they change.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(samples.enumerated()), id: \.element.id) { index, sample in
                        row(sample)
                        if index < samples.count - 1 {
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
        .sheet(item: $editing) { sample in
            TraceSampleEditor(sample: sample, registers: registers, confirmation: "Save") { edited in
                if let edited, let position = samples.firstIndex(where: { $0.id == edited.id }) {
                    samples[position] = edited
                }
                editing = nil
            }
        }
    }

    private func row(_ sample: TraceSample) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(sample.title)
                    .font(.callout)
                    .lineLimit(1)
                Text("\(sample.address.displayString) \u{00B7} \(sample.summary)")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
            Button {
                editing = sample
            } label: {
                Image(systemName: "pencil")
            }
            .buttonStyle(.borderless)
            .help("Edit")
            Button {
                samples.removeAll { $0.id == sample.id }
            } label: {
                Image(systemName: "minus.circle")
            }
            .buttonStyle(.borderless)
            .help("Remove")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
    }
}

private struct TracePatchList: View {
    @Binding var patches: [TracePatch]
    let site: (AddressAnchor) async -> TracePatchSite

    @State private var editing: TracePatchProposal?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Patches")
                .font(.subheadline.weight(.semibold))
            if patches.isEmpty {
                Text("Choose Patch Instruction\u{2026} on an instruction to change what it does each time it is about to execute. Running traces take patches as they change.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(patches.enumerated()), id: \.element.id) { index, patch in
                        row(patch)
                        if index < patches.count - 1 {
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
        .sheet(item: $editing) { proposal in
            TracePatchEditor(patch: proposal.patch, site: proposal.site, confirmation: "Save") { edited in
                if let edited, let position = patches.firstIndex(where: { $0.id == edited.id }) {
                    patches[position] = edited
                }
                editing = nil
            }
        }
    }

    private func row(_ patch: TracePatch) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(patch.title)
                    .font(.callout)
                    .lineLimit(1)
                Text(patch.summary)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
            Button {
                Task { editing = TracePatchProposal(patch: patch, site: await site(patch.target.anchor)) }
            } label: {
                Image(systemName: "pencil")
            }
            .buttonStyle(.borderless)
            .help("Edit")
            Button {
                patches.removeAll { $0.id == patch.id }
            } label: {
                Image(systemName: "minus.circle")
            }
            .buttonStyle(.borderless)
            .help("Remove")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
    }
}

private struct TraceScopeEditor: View {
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
