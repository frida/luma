import Adw
import Foundation
import Gtk
import LumaCore

@MainActor
enum NextCallsTraceDialog {
    static func present(
        for hook: TracerConfig.Hook, captured: Int, setup: TraceSetup, engine: Engine, sessionID: UUID, over parent: WidgetProtocol,
        onApply: @escaping (ITraceArming?, TraceSetup) -> Void
    ) {
        let limits = ITraceArmingLimits(arming: hook.itraceArming ?? ITraceArming())
        let content = StartTraceDialog.Content(
            title: "Instruction trace",
            subtitle: "Capture every call up to the caps below.",
            primaryLabel: hook.itraceArming == nil ? "_Enable" : "_Save",
            footerNote: hook.itraceArming.map { "\(captured) of \($0.maxInvocations) captured" },
            offersDisable: hook.itraceArming != nil,
            limits: limits.widget)
        StartTraceDialog.present(content, setup: setup, engine: engine, sessionID: sessionID, over: parent) { choice in
            switch choice {
            case .primary(let chosenSetup):
                onApply(limits.arming, chosenSetup)
            case .disable:
                onApply(nil, setup)
            case nil:
                break
            }
        }
    }
}

@MainActor
private final class ITraceArmingLimits {
    let widget = Box(orientation: .vertical, spacing: 12)

    var arming: ITraceArming {
        ITraceArming(
            maxInvocations: Int(invocationsSpin.value),
            maxBytesPerInvocation: bytesStepper.value,
            overrun: overrunDropdown.selectedOverrun)
    }

    private let invocationsSpin = SpinButton(range: 1, max: 100, step: 1)
    private let bytesStepper: BytesStepper
    private let overrunDropdown: DropDown

    init(arming: ITraceArming) {
        bytesStepper = BytesStepper(
            value: arming.maxBytesPerInvocation, lowerBound: 64 * 1024, upperBound: 64 * 1024 * 1024, step: 64 * 1024)
        overrunDropdown = DropDown.overrunChoices(selecting: arming.overrun)

        invocationsSpin.value = Double(arming.maxInvocations)
        widget.append(child: makeTraceSettingRow("Max calls", invocationsSpin))

        let bytesLabel = Label(str: maxBytesLabel(for: arming.overrun))
        widget.append(child: makeTraceSettingRow(bytesLabel, bytesStepper.widget))

        widget.append(child: makeOverrunRow(overrunDropdown))

        let explanation = makeTraceNote(arming.overrun.explanation)
        widget.append(child: explanation)

        overrunDropdown.onNotifySelected { dropdown, _ in
            MainActor.assumeIsolated {
                bytesLabel.label = maxBytesLabel(for: dropdown.selectedOverrun)
                explanation.label = dropdown.selectedOverrun.explanation
            }
        }
    }
}
