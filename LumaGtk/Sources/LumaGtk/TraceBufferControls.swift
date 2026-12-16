import Gtk
import LumaCore

extension DropDown {
    static func overrunChoices(selecting overrun: TraceOverrun) -> DropDown {
        let dropdown = listing(TraceOverrun.allCases.map(\.title))
        dropdown.selectedOverrun = overrun
        return dropdown
    }
}

extension DropDownProtocol {
    var selectedOverrun: TraceOverrun {
        get { TraceOverrun.allCases[Int(selected)] }
        nonmutating set { selected = TraceOverrun.allCases.firstIndex(of: newValue)! }
    }
}

@MainActor
final class TraceBufferLimits {
    let widget = Box(orientation: .vertical, spacing: 12)

    var onChange: (TraceBuffer) -> Void = { _ in }

    private(set) var buffer: TraceBuffer

    private let sizeSlot = Box(orientation: .vertical, spacing: 0)
    private let overrunDropdown: DropDown
    private let explanation: Label

    init(buffer: TraceBuffer) {
        self.buffer = buffer
        overrunDropdown = DropDown.overrunChoices(selecting: buffer.overrun)
        explanation = makeTraceNote(buffer.overrun.explanation)

        widget.append(child: sizeSlot)
        showSizeChoices()
        widget.append(child: makeOverrunRow(overrunDropdown))
        widget.append(child: explanation)

        overrunDropdown.onNotifySelected { [weak self] dropdown, _ in
            MainActor.assumeIsolated {
                guard let self, dropdown.selectedOverrun != self.buffer.overrun else { return }
                self.buffer.overrun = dropdown.selectedOverrun
                self.explanation.label = self.buffer.overrun.explanation
                self.onChange(self.buffer)
            }
        }
    }

    func update(buffer newBuffer: TraceBuffer) {
        guard newBuffer != buffer else { return }
        buffer = newBuffer
        showSizeChoices()
        overrunDropdown.selectedOverrun = newBuffer.overrun
        explanation.label = newBuffer.overrun.explanation
    }

    private func showSizeChoices() {
        while let child = sizeSlot.firstChild {
            sizeSlot.remove(child: child)
        }
        let sizes = TraceBuffer.sizeChoices(including: buffer.size)
        let dropdown = makeChoiceDropdown(sizes, labels: sizes.map(TraceBuffer.describe(size:)), initial: buffer.size) {
            [weak self] size in
            guard let self, size != self.buffer.size else { return }
            self.buffer.size = size
            self.onChange(self.buffer)
        }
        sizeSlot.append(child: makeTraceSettingRow("Buffer", dropdown))
    }
}

@MainActor
func makeOverrunRow(_ dropdown: DropDown) -> Box {
    makeTraceSettingRow("When full", dropdown)
}

@MainActor
func makeTraceSettingRow(_ title: String, _ control: Widget) -> Box {
    makeTraceSettingRow(Label(str: title), control)
}

@MainActor
func makeTraceSettingRow(_ label: Label, _ control: Widget) -> Box {
    let row = Box(orientation: .horizontal, spacing: 8)
    label.halign = .start
    label.hexpand = true
    row.append(child: label)
    control.halign = .end
    row.append(child: control)
    return row
}

@MainActor
func makeTraceNote(_ text: String) -> Label {
    let note = Label(str: text)
    note.halign = .start
    note.xalign = 0
    note.wrap = true
    note.add(cssClass: "dim-label")
    note.add(cssClass: "caption")
    return note
}

func maxBytesLabel(for overrun: TraceOverrun) -> String {
    overrun == .dropNewest ? "Max per call" : "Buffer per call"
}
