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

@MainActor
final class BytesStepper {
    let widget: Box

    private(set) var value: Int
    private let lowerBound: Int
    private let upperBound: Int
    private let step: Int

    private let valueLabel: Label
    private let decreaseButton: Button
    private let increaseButton: Button

    init(value: Int, lowerBound: Int, upperBound: Int, step: Int) {
        self.lowerBound = lowerBound
        self.upperBound = upperBound
        self.step = step
        self.value = clampToRange(value, lowerBound: lowerBound, upperBound: upperBound)

        widget = Box(orientation: .horizontal, spacing: 0)
        widget.add(cssClass: "linked")

        decreaseButton = Button()
        decreaseButton.set(iconName: "list-remove-symbolic")
        widget.append(child: decreaseButton)

        valueLabel = Label(str: "")
        valueLabel.add(cssClass: "monospace")
        valueLabel.add(cssClass: "numeric")
        valueLabel.setSizeRequest(width: 84, height: -1)
        let valueWrap = Box(orientation: .horizontal, spacing: 0)
        valueWrap.add(cssClass: "card")
        valueWrap.append(child: valueLabel)
        widget.append(child: valueWrap)

        increaseButton = Button()
        increaseButton.set(iconName: "list-add-symbolic")
        widget.append(child: increaseButton)

        decreaseButton.onClicked { [weak self] _ in
            MainActor.assumeIsolated { self?.adjust(by: -1) }
        }
        increaseButton.onClicked { [weak self] _ in
            MainActor.assumeIsolated { self?.adjust(by: 1) }
        }

        refresh()
    }

    func setValue(_ newValue: Int) {
        let clamped = clampToRange(newValue, lowerBound: lowerBound, upperBound: upperBound)
        guard clamped != value else { return }
        value = clamped
        refresh()
    }

    private func adjust(by direction: Int) {
        setValue(value + direction * step)
    }

    private func refresh() {
        valueLabel.label = ByteCountFormatter.string(
            fromByteCount: Int64(value),
            countStyle: .memory
        )
        decreaseButton.sensitive = value > lowerBound
        increaseButton.sensitive = value < upperBound
    }
}

private func clampToRange(_ value: Int, lowerBound: Int, upperBound: Int) -> Int {
    if value < lowerBound { return lowerBound }
    if value > upperBound { return upperBound }
    return value
}
