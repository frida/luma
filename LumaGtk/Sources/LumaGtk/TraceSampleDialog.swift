import Adw
import Gtk
import LumaCore

@MainActor
final class TraceSampleDialog {
    private let sample: TraceSample
    private let registers: [String]
    private let answer: (TraceSample?) -> Void
    private var form: TraceSampleForm
    private let dialog: Adw.AlertDialog
    private let fixedSizeRows = Box(orientation: .vertical, spacing: 8)
    private let registerSizeRows = Box(orientation: .vertical, spacing: 8)
    private let conditionRows = Box(orientation: .vertical, spacing: 6)
    private let addConditionButton = Button(label: "Add Condition")

    static func present(
        _ sample: TraceSample, registers: [String], confirmation: String, over parent: WidgetProtocol,
        answer: @escaping (TraceSample?) -> Void
    ) {
        let editor = TraceSampleDialog(sample: sample, registers: registers, confirmation: confirmation, answer: answer)
        editor.dialog.own(editor)
        editor.dialog.present(parent: WidgetRef(parent))
    }

    private init(sample: TraceSample, registers: [String], confirmation: String, answer: @escaping (TraceSample?) -> Void) {
        self.sample = sample
        self.registers = registers
        self.answer = answer
        form = TraceSampleForm(sample)

        dialog = Adw.AlertDialog(
            heading: "Sample Memory at \(sample.address.displayString)",
            body: "Reads memory each time the instruction is about to execute in a trace.")
        dialog.addResponse(id: "cancel", label: "_Cancel")
        dialog.addResponse(id: "save", label: confirmation)
        dialog.setResponseAppearance(response: "save", appearance: .suggested)
        dialog.setDefault(response: "save")
        dialog.setClose(response: "cancel")
        dialog.setExtra(child: makeForm())
        dialog.onResponse { [weak self] _, responseID in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.answer(responseID == "save" ? self.form.sample(replacing: self.sample) : nil)
            }
        }
        refresh()
    }

    private func makeForm() -> Box {
        let column = Box(orientation: .vertical, spacing: 8)
        column.setSizeRequest(width: 380, height: -1)

        column.append(child: makeTraceSettingRow("Label", entry(form.label, placeholder: "Optional") { $0.label = $1 }))

        column.append(child: heading("Source"))
        column.append(child: makeTraceSettingRow("Register", registerDropdown(form.register) { $0.register = $1 }))
        column.append(child: makeTraceSettingRow("Offset", entry(form.offset, placeholder: "0, 0x10 or -0x8") { $0.offset = $1 }))
        column.append(
            child: makeTraceSettingRow(
                "Read from",
                makeChoiceDropdown(
                    TraceSampleIndirection.allCases, labels: TraceSampleIndirection.allCases.map(\.title), initial: form.indirection,
                    onChanged: change { $0.indirection = $1 })))

        column.append(child: heading("Read"))
        column.append(
            child: makeTraceSettingRow(
                "Read",
                makeChoiceDropdown(
                    TraceSampleRead.allCases, labels: TraceSampleRead.allCases.map(\.title), initial: form.read,
                    onChanged: change { $0.read = $1 })))
        column.append(
            child: makeTraceSettingRow(
                "Size",
                makeChoiceDropdown(
                    TraceSampleSize.Kind.allCases, labels: TraceSampleSize.Kind.allCases.map(\.title), initial: form.sizeKind,
                    onChanged: change { $0.sizeKind = $1 })))
        fixedSizeRows.append(child: makeTraceSettingRow("Bytes", entry(form.size) { $0.size = $1 }))
        column.append(child: fixedSizeRows)
        registerSizeRows.append(child: makeTraceSettingRow("Length register", registerDropdown(form.sizeRegister) { $0.sizeRegister = $1 }))
        registerSizeRows.append(child: makeTraceSettingRow("Bytes per unit", entry(form.scale) { $0.scale = $1 }))
        registerSizeRows.append(child: makeTraceSettingRow("At most", entry(form.maximum) { $0.maximum = $1 }))
        column.append(child: registerSizeRows)

        column.append(child: heading("Only when"))
        column.append(child: conditionRows)
        addConditionButton.halign = .start
        addConditionButton.onClicked { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.form.conditions.append(TraceSampleForm.Condition(register: self.form.register, value: "0x0"))
                self.rebuildConditions()
            }
        }
        column.append(child: addConditionButton)
        rebuildConditions()
        return column
    }

    private func rebuildConditions() {
        while let child = conditionRows.firstChild {
            conditionRows.remove(child: child)
        }
        for condition in form.conditions {
            let row = Box(orientation: .horizontal, spacing: 6)
            let id = condition.id
            row.append(
                child: registerDropdown(condition.register) { form, register in
                    form.conditions[form.conditions.firstIndex { $0.id == id }!].register = register
                })
            row.append(child: Label(str: "="))
            let value = entry(condition.value, placeholder: "0x0") { form, value in
                form.conditions[form.conditions.firstIndex { $0.id == id }!].value = value
            }
            value.hexpand = true
            row.append(child: value)
            let removeButton = Button(iconName: "list-remove-symbolic")
            removeButton.add(cssClass: "flat")
            removeButton.tooltipText = "Remove"
            removeButton.onClicked { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.form.conditions.removeAll { $0.id == id }
                    self.rebuildConditions()
                }
            }
            row.append(child: removeButton)
            conditionRows.append(child: row)
        }
        refresh()
    }

    private func refresh() {
        fixedSizeRows.visible = form.sizeKind == .fixed
        registerSizeRows.visible = form.sizeKind == .register
        conditionRows.visible = !form.conditions.isEmpty
        addConditionButton.sensitive = form.canAddCondition
        dialog.setResponseEnabled(response: "save", enabled: form.sample(replacing: sample) != nil)
    }

    private func change<Value>(_ apply: @escaping (inout TraceSampleForm, Value) -> Void) -> (Value) -> Void {
        { [weak self] value in
            guard let self else { return }
            apply(&self.form, value)
            self.refresh()
        }
    }

    private func entry(_ text: String, placeholder: String? = nil, _ apply: @escaping (inout TraceSampleForm, String) -> Void) -> Entry {
        let entry = Entry()
        entry.text = text
        entry.placeholderText = placeholder
        entry.widthChars = 16
        let changed = change(apply)
        entry.onChanged { entry in
            MainActor.assumeIsolated { changed(entry.text ?? "") }
        }
        return entry
    }

    private func registerDropdown(_ register: String, _ apply: @escaping (inout TraceSampleForm, String) -> Void) -> DropDown {
        makeChoiceDropdown(registers, labels: registers, initial: register, onChanged: change(apply))
    }

    private func heading(_ title: String) -> Label {
        let label = Label(str: title)
        label.halign = .start
        label.marginTop = 6
        label.add(cssClass: "heading")
        return label
    }
}
