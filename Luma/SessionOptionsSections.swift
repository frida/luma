import Frida
import LumaCore
import SwiftUI

/// The one editor for a session's Frida attach options, shared by every target
/// mode (spawn, arm, attach) so the choices and their wording live in a single
/// place. Emits Form/List sections; the caller supplies the container.
struct SessionOptionsSections: View {
    @Binding var options: SessionOptions

    var body: some View {
        Section("Realm") {
            Picker("Realm", selection: $options.realm) {
                ForEach([Realm.native, .emulated], id: \.self) { realm in
                    Text(Self.label(for: realm)).tag(realm)
                }
            }
            hint("Emulated attaches into a target running under an emulator rather than natively.")
        }

        Section("Exception Handling") {
            Picker("Exceptor", selection: $options.exceptor) {
                ForEach([Exceptor.full, .handlerOnly, .off], id: \.self) { exceptor in
                    Text(Self.label(for: exceptor)).tag(exceptor)
                }
            }
            hint("Frida installs its own exception handler; turn it down to leave the target's handlers untouched.")
        }

        Section("Monitors") {
            VStack(alignment: .leading, spacing: 4) {
                Toggle("Exit monitor", isOn: $options.exitMonitor)
                hint("Hooks the process-exit functions so Luma can act before the target exits. Disable to avoid patching libSystem — e.g. against anti-tamper that checksums it.")
            }
            VStack(alignment: .leading, spacing: 4) {
                Toggle("Thread-suspend monitor", isOn: $options.threadSuspendMonitor)
                hint("Watches for the target suspending Frida's own threads. Disable to leave the thread-suspend path unhooked.")
            }
            VStack(alignment: .leading, spacing: 4) {
                Toggle("Unwind broker", isOn: $options.unwindBroker)
                hint("Brokers stack unwinding for the agent. Disable to leave unwinding to the target.")
            }
        }

        Section("Persistence") {
            VStack(alignment: .leading, spacing: 4) {
                Stepper(value: $options.persistTimeout, in: 0...3600) {
                    HStack {
                        Text("Persist timeout")
                        Spacer()
                        Text(options.persistTimeout == 0 ? "off" : "\(options.persistTimeout)s")
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
                hint("How long the session survives a dropped connection before it is torn down. Off detaches immediately.")
            }
        }

        Section("Kernel Syscalls") {
            VStack(alignment: .leading, spacing: 4) {
                Toggle("Trace kernel syscalls", isOn: $options.kernelSyscallTrace)
                hint("Records every syscall the process makes, from the kernel, starting once Luma's agent is in place, before a spawned process resumes. Sees threads in-process tracing cannot, and changes nothing in the target. Supported on iOS, Android and Linux devices.")
            }
            ForEach(options.excludedSyscalls, id: \.self) { name in
                HStack {
                    Text(name)
                        .font(.system(.body, design: .monospaced))
                    Spacer()
                    Button {
                        options.excludedSyscalls.removeAll { $0 == name }
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.borderless)
                    .help("Trace \(name) again")
                }
            }
            if !options.excludedSyscalls.isEmpty {
                hint("Excluded from the trace. Exclude more by right-clicking a syscall in the event stream.")
            }
        }
    }

    private static func label(for realm: Realm) -> String {
        switch realm {
        case .native: return "Native"
        case .emulated: return "Emulated"
        }
    }

    private static func label(for exceptor: Exceptor) -> String {
        switch exceptor {
        case .full: return "Full"
        case .handlerOnly: return "Handler only"
        case .off: return "Off"
        }
    }

    private func hint(_ text: String) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(.secondary)
    }
}

extension SessionOptions {
    /// A terse, human summary for the collapsed options bar — "Default" when
    /// nothing is customized, otherwise just what differs from Frida's defaults.
    var summary: String {
        if isDefault { return "Default" }
        var parts: [String] = []
        if realm != .native { parts.append("emulated") }
        if exceptor != .full { parts.append("exceptor \(exceptor)") }
        if !exitMonitor { parts.append("no exit monitor") }
        if !threadSuspendMonitor { parts.append("no thread-suspend monitor") }
        if !unwindBroker { parts.append("no unwind broker") }
        if persistTimeout != 0 { parts.append("persist \(persistTimeout)s") }
        if kernelSyscallTrace { parts.append("kernel syscalls traced") }
        if !excludedSyscalls.isEmpty { parts.append("\(excludedSyscalls.count) syscalls excluded") }
        return parts.joined(separator: ", ")
    }
}
