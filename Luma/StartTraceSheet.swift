import LumaCore
import SwiftUI

struct StartTraceSheet<Limits: View>: View {
    let title: String
    let subtitle: String?
    @Binding var scope: TraceScope
    @Binding var registers: TraceRegisterRecording
    @Binding var syscallArguments: TraceSyscallArguments
    let modules: [ProcessModule]
    let syscallsAvailable: Bool
    let primaryLabel: String
    let footerNote: String?
    let onDisable: (() -> Void)?
    let onCancel: () -> Void
    let onPrimary: () -> Void
    let limits: () -> Limits

    init(
        title: String,
        subtitle: String? = nil,
        scope: Binding<TraceScope>,
        registers: Binding<TraceRegisterRecording>,
        syscallArguments: Binding<TraceSyscallArguments>,
        modules: [ProcessModule],
        syscallsAvailable: Bool,
        primaryLabel: String,
        footerNote: String? = nil,
        onDisable: (() -> Void)? = nil,
        onCancel: @escaping () -> Void,
        onPrimary: @escaping () -> Void,
        @ViewBuilder limits: @escaping () -> Limits
    ) {
        self.title = title
        self.subtitle = subtitle
        self._scope = scope
        self._registers = registers
        self._syscallArguments = syscallArguments
        self.modules = modules
        self.syscallsAvailable = syscallsAvailable
        self.primaryLabel = primaryLabel
        self.footerNote = footerNote
        self.onDisable = onDisable
        self.onCancel = onCancel
        self.onPrimary = onPrimary
        self.limits = limits
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                if let subtitle {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            TraceScopeEditor(scope: $scope, modules: modules)
            TraceRegistersToggle(registers: $registers)
            TraceSyscallToggle(syscallArguments: $syscallArguments, isAvailable: syscallsAvailable)

            Divider()
            VStack(alignment: .leading, spacing: 8, content: limits)

            if let footerNote {
                Text(footerNote)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            Divider()
            HStack {
                if let onDisable {
                    Button(role: .destructive, action: onDisable) {
                        Label("Disable", systemImage: "stop.circle")
                    }
                }
                Spacer()
                Button("Cancel", role: .cancel, action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button(primaryLabel, action: onPrimary)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding()
        .frame(width: 520)
    }
}

struct TraceBufferLimits: View {
    @Binding var buffer: TraceBuffer

    var body: some View {
        Picker("Buffer", selection: $buffer.size) {
            ForEach(TraceBuffer.sizeChoices(including: buffer.size), id: \.self) { size in
                Text(TraceBuffer.describe(size: size)).tag(size)
            }
        }
        VStack(alignment: .leading, spacing: 4) {
            TraceOverrunPicker(overrun: $buffer.overrun)
            Text(buffer.overrun.explanation)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct NextCallsTraceSheet: View {
    let engine: Engine
    let sessionID: UUID
    let isOn: Bool
    let captured: Int
    let modules: [ProcessModule]
    let syscallsAvailable: Bool
    let onApply: (ITraceArming?) -> Void
    let dismiss: () -> Void

    @State private var arming: ITraceArming
    @State private var scope: TraceScope
    @State private var registers: TraceRegisterRecording
    @State private var syscallArguments: TraceSyscallArguments

    init(
        engine: Engine,
        sessionID: UUID,
        isOn: Bool,
        captured: Int,
        initialArming: ITraceArming,
        initialScope: TraceScope,
        initialRegisters: TraceRegisterRecording,
        initialSyscalls: TraceSyscallArguments,
        modules: [ProcessModule],
        syscallsAvailable: Bool,
        onApply: @escaping (ITraceArming?) -> Void,
        dismiss: @escaping () -> Void
    ) {
        self.engine = engine
        self.sessionID = sessionID
        self.isOn = isOn
        self.captured = captured
        self.modules = modules
        self.syscallsAvailable = syscallsAvailable
        self.onApply = onApply
        self.dismiss = dismiss
        self._arming = State(initialValue: initialArming)
        self._scope = State(initialValue: initialScope)
        self._registers = State(initialValue: initialRegisters)
        self._syscallArguments = State(initialValue: initialSyscalls)
    }

    var body: some View {
        StartTraceSheet(
            title: "Instruction trace",
            subtitle: "Capture every call up to the caps below.",
            scope: $scope,
            registers: $registers,
            syscallArguments: $syscallArguments,
            modules: modules,
            syscallsAvailable: syscallsAvailable,
            primaryLabel: isOn ? "Save" : "Enable",
            footerNote: isOn ? "\(captured) of \(arming.maxInvocations) captured" : nil,
            onDisable: isOn ? { onApply(nil); dismiss() } : nil,
            onCancel: dismiss,
            onPrimary: enable
        ) {
            ITraceArmingLimits(arming: $arming)
        }
    }

    private func enable() {
        Task { @MainActor in
            var setup = engine.traceSetup(sessionID: sessionID)
            setup.scope = scope
            setup.registers = registers
            setup.syscallArguments = syscallArguments
            await engine.setTraceSetup(setup, sessionID: sessionID)
            onApply(arming)
            dismiss()
        }
    }
}

struct ITraceArmingLimits: View {
    @Binding var arming: ITraceArming

    var body: some View {
        Stepper(value: $arming.maxInvocations, in: 1...100) {
            LabeledContent("Max calls") {
                Text("\(arming.maxInvocations)").monospacedDigit()
            }
        }
        Stepper(
            value: $arming.maxBytesPerInvocation,
            in: (64 * 1024)...(64 * 1024 * 1024),
            step: 64 * 1024
        ) {
            LabeledContent(arming.overrun == .dropNewest ? "Max per call" : "Buffer per call") {
                Text(TraceBuffer.describe(size: arming.maxBytesPerInvocation)).monospacedDigit()
            }
        }
        TraceOverrunPicker(overrun: $arming.overrun)
        Text(arming.overrun.explanation)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
