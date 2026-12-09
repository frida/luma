import Adw
import Gtk
import LumaCore

@MainActor
final class TraceRegisterSampleDialog {
    private let sample: TraceRegisterSample
    private let registers: [String]
    private let answer: (TraceRegisterSample?) -> Void
    private var label: String
    private var chosen: Set<String>
    private let dialog: Adw.AlertDialog

    private static let columns = 4

    static func present(
        _ sample: TraceRegisterSample, registers: [String], confirmation: String, over parent: WidgetProtocol,
        answer: @escaping (TraceRegisterSample?) -> Void
    ) {
        let editor = TraceRegisterSampleDialog(sample: sample, registers: registers, confirmation: confirmation, answer: answer)
        editor.dialog.own(editor)
        editor.dialog.present(parent: WidgetRef(parent))
    }

    private init(
        sample: TraceRegisterSample, registers: [String], confirmation: String, answer: @escaping (TraceRegisterSample?) -> Void
    ) {
        self.sample = sample
        self.registers = registers
        self.answer = answer
        label = sample.label ?? ""
        chosen = Set(sample.registers)

        dialog = Adw.AlertDialog(
            heading: "Sample Registers at \(sample.address.displayString)",
            body: "Records the registers\u{2019} values each time the instruction is about to execute in a trace.")
        dialog.addResponse(id: "cancel", label: "_Cancel")
        dialog.addResponse(id: "save", label: confirmation)
        dialog.setResponseAppearance(response: "save", appearance: .suggested)
        dialog.setDefault(response: "save")
        dialog.setClose(response: "cancel")
        dialog.setExtra(child: makeForm())
        dialog.onResponse { [weak self] _, responseID in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.answer(responseID == "save" ? self.edited : nil)
            }
        }
        refresh()
    }

    private var edited: TraceRegisterSample {
        var edited = sample
        edited.registers = registers.filter(chosen.contains)
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        edited.label = trimmed.isEmpty ? nil : trimmed
        return edited
    }

    private func makeForm() -> Box {
        let column = Box(orientation: .vertical, spacing: 8)
        column.setSizeRequest(width: 380, height: -1)
        column.append(child: makeTraceSettingRow("Label", labelEntry()))
        column.append(child: registerGrid())
        return column
    }

    private func labelEntry() -> Entry {
        let entry = Entry()
        entry.text = label
        entry.placeholderText = "Optional"
        entry.widthChars = 16
        entry.onChanged { [weak self] entry in
            MainActor.assumeIsolated { self?.label = entry.text ?? "" }
        }
        return entry
    }

    private func registerGrid() -> Grid {
        let grid = Grid()
        grid.columnSpacing = 8
        grid.rowSpacing = 2
        grid.columnHomogeneous = true
        for (position, register) in registers.enumerated() {
            let check = CheckButton(label: register)
            check.active = chosen.contains(register)
            check.add(cssClass: "monospace")
            check.onToggled { [weak self] button in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if button.active {
                        self.chosen.insert(register)
                    } else {
                        self.chosen.remove(register)
                    }
                    self.refresh()
                }
            }
            grid.attach(child: check, column: position % Self.columns, row: position / Self.columns, width: 1, height: 1)
        }
        return grid
    }

    private func refresh() {
        dialog.setResponseEnabled(response: "save", enabled: !chosen.isEmpty)
    }
}
