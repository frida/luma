import LumaCore
import SwiftUI

struct TraceSetupSections: View {
    @Binding var setup: TraceSetup
    let modules: [ProcessModule]
    let syscallsAvailable: Bool
    let registers: [String]
    let sampleableRegisters: [String]
    let patchSite: (AddressAnchor) async -> TracePatchSite

    var body: some View {
        Section {
            TraceScopeEditor(scope: $setup.scope, modules: modules)
            TraceRegistersToggle(registers: $setup.registers)
            TraceSyscallToggle(syscallArguments: $setup.syscallArguments, isAvailable: syscallsAvailable)
            TraceCodeCacheToggle(codeCache: $setup.codeCache)
        } header: {
            Text("Instruction Traces")
        } footer: {
            TraceSectionNote(
                "What a thread trace records, and a hook that traces its calls. Applies to every trace started from now on.")
        }

        Section {
            TraceThreadCoveragePicker(coverage: $setup.threadCoverage)
            TraceFromModuleLoadField(module: $setup.tracesFromModuleLoad)
            TraceBufferLimits(buffer: $setup.threadBuffer)
        } header: {
            Text("Thread Traces")
        } footer: {
            TraceSectionNote("Each thread trace is drained from a buffer of its own, of this size.")
        }

        Section {
            TraceSampleList(samples: $setup.samples, registers: registers)
            TraceRegisterSampleList(samples: $setup.registerSamples, registers: sampleableRegisters)
            TracePatchList(patches: $setup.patches, site: patchSite)
        } header: {
            Text("Samples & Patches")
        } footer: {
            TraceSectionNote("Apply to running traces as they change, and to every trace started from now on.")
        }
    }
}

struct TraceSectionNote: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct TraceThreadCoveragePicker: View {
    @Binding var coverage: TraceThreadCoverage

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Picker("Threads to trace", selection: $coverage) {
                ForEach(TraceThreadCoverage.allCases, id: \.self) { coverage in
                    Text(coverage.title).tag(coverage)
                }
            }
            Text(coverage.explanation)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct TraceCodeCacheToggle: View {
    @Binding var codeCache: TraceCodeCache

    private var isOn: Binding<Bool> {
        Binding(get: { codeCache == .onDisk }, set: { codeCache = $0 ? .onDisk : .off })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Toggle("Cache compiled code on disk", isOn: isOn)
            Text(TraceCodeCache.explanation)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct TraceFromModuleLoadField: View {
    @Binding var module: String?

    private var text: Binding<String> {
        Binding(
            get: { module ?? "" },
            set: { newValue in
                let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                module = trimmed.isEmpty ? nil : trimmed
            })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            TextField("Trace from module load", text: text, prompt: Text("Module name"))
            Text("Arms a thread trace the moment the named module loads, before its initializers run, so a module that inspects the process from a static initializer at launch is caught.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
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

private struct TraceRegisterSampleList: View {
    @Binding var samples: [TraceRegisterSample]
    let registers: [String]

    @State private var editing: TraceRegisterSample?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Register Samples")
                .font(.subheadline.weight(.semibold))
            if samples.isEmpty {
                Text("Choose Sample Registers Here\u{2026} on an instruction to record registers each time it is about to execute, even in traces that leave register values out. Running traces take samples as they change.")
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
            TraceRegisterSampleEditor(sample: sample, registers: registers, confirmation: "Save") { edited in
                if let edited, let position = samples.firstIndex(where: { $0.id == edited.id }) {
                    samples[position] = edited
                }
                editing = nil
            }
        }
    }

    private func row(_ sample: TraceRegisterSample) -> some View {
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
