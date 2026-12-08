import Frida
import Gtk
import LumaCore

/// The one editor for a session's Frida attach options, shared by the target
/// picker (new session) and the session-settings dialog (existing session) so
/// the choices and their wording live in a single place.
@MainActor
final class SessionOptionsForm {
    let widget: Box

    private let realmDropdown: DropDown
    private let exceptorDropdown: DropDown
    private let exitMonitorSwitch: Switch
    private let threadSuspendMonitorSwitch: Switch
    private let unwindBrokerSwitch: Switch
    private let kernelSyscallTraceSwitch: Switch
    private let excludedSyscallsList: Box
    private let persistTimeoutSpin: SpinButton
    private var excludedSyscalls: [String] = []

    private let realms: [Realm] = [.native, .emulated]
    private let exceptors: [Exceptor] = [.full, .handlerOnly, .off]

    init() {
        widget = Box(orientation: .vertical, spacing: 0)
        realmDropdown = DropDown.listing(["Native", "Emulated"])
        realmDropdown.hexpand = true
        exceptorDropdown = DropDown.listing(["Full", "Handler only", "Off"])
        exceptorDropdown.hexpand = true
        exitMonitorSwitch = Self.makeSwitch()
        threadSuspendMonitorSwitch = Self.makeSwitch()
        unwindBrokerSwitch = Self.makeSwitch()
        kernelSyscallTraceSwitch = Self.makeSwitch()
        excludedSyscallsList = Box(orientation: .vertical, spacing: 4)
        persistTimeoutSpin = SpinButton(range: 0, max: 3600, step: 1)
        persistTimeoutSpin.valign = .center

        layOut()
    }

    func prefill(from options: SessionOptions) {
        realmDropdown.selected = realms.firstIndex(of: options.realm) ?? 0
        exceptorDropdown.selected = exceptors.firstIndex(of: options.exceptor) ?? 0
        exitMonitorSwitch.active = options.exitMonitor
        threadSuspendMonitorSwitch.active = options.threadSuspendMonitor
        unwindBrokerSwitch.active = options.unwindBroker
        kernelSyscallTraceSwitch.active = options.kernelSyscallTrace
        persistTimeoutSpin.value = Double(options.persistTimeout)
        excludedSyscalls = options.excludedSyscalls
        rebuildExcludedSyscallsList()
    }

    var options: SessionOptions {
        let realmIndex = Int(realmDropdown.selected)
        let exceptorIndex = Int(exceptorDropdown.selected)
        return SessionOptions(
            realm: realms.indices.contains(realmIndex) ? realms[realmIndex] : .native,
            exceptor: exceptors.indices.contains(exceptorIndex) ? exceptors[exceptorIndex] : .full,
            exitMonitor: exitMonitorSwitch.active,
            threadSuspendMonitor: threadSuspendMonitorSwitch.active,
            unwindBroker: unwindBrokerSwitch.active,
            persistTimeout: UInt(persistTimeoutSpin.value),
            kernelSyscallTrace: kernelSyscallTraceSwitch.active,
            excludedSyscalls: excludedSyscalls
        )
    }

    private func layOut() {
        widget.append(child: SpawnOptionsForm.section(
            title: "Realm",
            content: { $0.append(child: self.labeledControl("Realm", self.realmDropdown)) },
            hint: "Emulated attaches into a target running under an emulator rather than natively."
        ))

        widget.append(child: SpawnOptionsForm.section(
            title: "Exception Handling",
            content: { $0.append(child: self.labeledControl("Exceptor", self.exceptorDropdown)) },
            hint: "Full installs Frida's exception handler and hooks the target's handler registration, so it stays in place. Handler only installs it without hooking, so the target can take over again. Off installs neither."
        ))

        widget.append(child: SpawnOptionsForm.section(
            title: "Monitors",
            content: { $0.append(child: self.makeMonitorsBody()) },
            hint: "Each of these hooks functions in the target. Turn one off to leave its hooks out — e.g. against anti-tamper that checks them."
        ))

        widget.append(child: SpawnOptionsForm.section(
            title: "Persistence",
            content: { $0.append(child: self.labeledControl("Persist timeout (s)", self.persistTimeoutSpin)) },
            hint: "How long the session survives a dropped connection before it is torn down. Zero detaches immediately."
        ))

        widget.append(child: SpawnOptionsForm.section(
            title: "Kernel Syscalls",
            content: { $0.append(child: self.makeKernelSyscallsBody()) }
        ))
    }

    private func makeMonitorsBody() -> Box {
        let body = Box(orientation: .vertical, spacing: 10)
        body.marginStart = 12
        body.marginEnd = 12
        body.marginTop = 8
        body.marginBottom = 8
        body.append(child: switchColumn(
            exitMonitorSwitch, title: "Exit monitor",
            hint: "Hooks the C library's process-exit functions so Luma can act before the target exits."))
        body.append(child: switchColumn(
            threadSuspendMonitorSwitch, title: "Thread-suspend monitor",
            hint: "Hooks thread suspension to keep the target from suspending Frida's own threads."))
        body.append(child: switchColumn(
            unwindBrokerSwitch, title: "Unwind broker",
            hint: "Hooks the system unwinder to broker stack unwinding for the agent."))
        return body
    }

    private func makeKernelSyscallsBody() -> Box {
        let body = Box(orientation: .vertical, spacing: 10)
        body.marginStart = 12
        body.marginEnd = 12
        body.marginTop = 8
        body.marginBottom = 8
        body.append(child: switchColumn(
            kernelSyscallTraceSwitch, title: "Trace kernel syscalls",
            hint: "Records every syscall the process makes, from the kernel, starting once Luma's agent is in place, before a spawned process resumes. Sees threads in-process tracing cannot, and changes nothing in the target. Supported on iOS, Android and Linux devices."))
        body.append(child: excludedSyscallsList)
        return body
    }

    private func rebuildExcludedSyscallsList() {
        while let child = excludedSyscallsList.firstChild {
            excludedSyscallsList.remove(child: child)
        }
        for name in excludedSyscalls {
            excludedSyscallsList.append(child: makeExcludedSyscallRow(name))
        }
        if !excludedSyscalls.isEmpty {
            let hint = Label(str: "Excluded from the trace. Exclude more by right-clicking a syscall in the event stream.")
            hint.halign = .start
            hint.add(cssClass: "caption")
            hint.add(cssClass: "dim-label")
            hint.wrap = true
            excludedSyscallsList.append(child: hint)
        }
    }

    private func makeExcludedSyscallRow(_ name: String) -> Box {
        let row = Box(orientation: .horizontal, spacing: 8)
        let label = Label(str: name)
        label.halign = .start
        label.hexpand = true
        label.add(cssClass: "monospace")
        row.append(child: label)
        let remove = Button(iconName: "list-remove-symbolic")
        remove.add(cssClass: "flat")
        remove.valign = .center
        remove.tooltipText = "Trace \(name) again"
        remove.onClicked { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.excludedSyscalls.removeAll { $0 == name }
                self.rebuildExcludedSyscallsList()
            }
        }
        row.append(child: remove)
        return row
    }

    private func switchColumn(_ control: Switch, title: String, hint: String) -> Box {
        let column = Box(orientation: .vertical, spacing: 4)
        let row = Box(orientation: .horizontal, spacing: 8)
        row.append(child: control)
        let label = Label(str: title)
        label.halign = .start
        row.append(child: label)
        column.append(child: row)
        let hintLabel = Label(str: hint)
        hintLabel.halign = .start
        hintLabel.add(cssClass: "caption")
        hintLabel.add(cssClass: "dim-label")
        hintLabel.wrap = true
        column.append(child: hintLabel)
        return column
    }

    private func labeledControl(_ title: String, _ control: Widget) -> Box {
        let row = Box(orientation: .horizontal, spacing: 8)
        row.marginStart = 12
        row.marginEnd = 12
        row.marginTop = 8
        row.marginBottom = 8
        let label = Label(str: title)
        label.halign = .start
        label.valign = .center
        label.setSizeRequest(width: 120, height: -1)
        row.append(child: label)
        row.append(child: control)
        return row
    }

    private static func makeSwitch() -> Switch {
        let toggle = Switch()
        toggle.active = true
        toggle.valign = .center
        return toggle
    }
}
