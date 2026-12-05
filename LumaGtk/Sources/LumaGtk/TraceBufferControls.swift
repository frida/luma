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
func makeOverrunRow(_ dropdown: DropDown) -> Box {
    makeTraceSettingRow("When full", dropdown)
}

@MainActor
func makeTraceSettingRow(_ title: String, _ control: Widget) -> Box {
    let row = Box(orientation: .horizontal, spacing: 8)
    let label = Label(str: title)
    label.halign = .start
    label.hexpand = true
    row.append(child: label)
    control.halign = .end
    row.append(child: control)
    return row
}

func maxBytesLabel(for overrun: TraceOverrun) -> String {
    overrun == .dropNewest ? "Max per call" : "Buffer per call"
}
