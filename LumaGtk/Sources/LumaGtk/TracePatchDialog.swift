import Adw
import Gtk
import LumaCore

@MainActor
final class TracePatchDialog {
    private let patch: TracePatch
    private let site: TracePatchSite
    private let answer: (TracePatch?) -> Void
    private var form: TracePatchForm
    private let dialog: Adw.AlertDialog
    private let setRegisterRows = Box(orientation: .vertical, spacing: 8)
    private let choiceNote = Label(str: "")
    private let branchRows = Box(orientation: .vertical, spacing: 8)

    static func present(
        _ patch: TracePatch, at site: TracePatchSite, confirmation: String, over parent: WidgetProtocol,
        answer: @escaping (TracePatch?) -> Void
    ) {
        let editor = TracePatchDialog(patch: patch, site: site, confirmation: confirmation, answer: answer)
        editor.dialog.own(editor)
        editor.dialog.present(parent: WidgetRef(parent))
    }

    private init(patch: TracePatch, site: TracePatchSite, confirmation: String, answer: @escaping (TracePatch?) -> Void) {
        self.patch = patch
        self.site = site
        self.answer = answer
        form = TracePatchForm(patch, site: site)

        dialog = Adw.AlertDialog(heading: "Patch Instruction at \(patch.address.displayString)", body: TracePatch.explanation)
        dialog.addResponse(id: "cancel", label: "_Cancel")
        dialog.addResponse(id: "save", label: confirmation)
        dialog.setResponseAppearance(response: "save", appearance: .suggested)
        dialog.setDefault(response: "save")
        dialog.setClose(response: "cancel")
        dialog.setExtra(child: makeForm())
        dialog.onResponse { [weak self] _, responseID in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.answer(responseID == "save" ? self.form.patch(replacing: self.patch, at: self.site) : nil)
            }
        }
        refresh()
    }

    private func makeForm() -> Box {
        let column = Box(orientation: .vertical, spacing: 8)
        column.setSizeRequest(width: 380, height: -1)

        if let instruction = site.instruction {
            let text = Label(str: instruction.text)
            text.halign = .start
            text.selectable = true
            text.add(cssClass: "monospace")
            column.append(child: text)
        }

        column.append(child: makeTraceSettingRow("Label", entry(form.label, placeholder: "Optional") { $0.label = $1 }))
        column.append(
            child: makeTraceSettingRow(
                "Patch",
                makeChoiceDropdown(site.choices, labels: site.choices.map(\.title), initial: form.choice, onChanged: change { $0.choice = $1 })))
        choiceNote.halign = .start
        choiceNote.xalign = 0
        choiceNote.wrap = true
        choiceNote.add(cssClass: "dim-label")
        choiceNote.add(cssClass: "caption")
        column.append(child: choiceNote)

        setRegisterRows.append(
            child: makeTraceSettingRow(
                "Register",
                makeChoiceDropdown(site.registers, labels: site.registers, initial: form.register, onChanged: change { $0.register = $1 })))
        setRegisterRows.append(child: makeTraceSettingRow("Value", entry(form.value, placeholder: "0, 42 or 0x1000") { $0.value = $1 }))
        column.append(child: setRegisterRows)

        branchRows.append(
            child: makeTraceSettingRow(
                "Outcome",
                makeChoiceDropdown(
                    TraceBranchOutcome.allCases, labels: TraceBranchOutcome.allCases.map(\.title), initial: form.outcome,
                    onChanged: change { $0.outcome = $1 })))
        column.append(child: branchRows)
        return column
    }

    private func refresh() {
        setRegisterRows.visible = form.choice == .setRegister
        choiceNote.label = form.choice.explanation
        branchRows.visible = form.choice == .branch
        dialog.setResponseEnabled(response: "save", enabled: form.patch(replacing: patch, at: site) != nil)
    }

    private func change<Value>(_ apply: @escaping (inout TracePatchForm, Value) -> Void) -> (Value) -> Void {
        { [weak self] value in
            guard let self else { return }
            apply(&self.form, value)
            self.refresh()
        }
    }

    private func entry(_ text: String, placeholder: String, _ apply: @escaping (inout TracePatchForm, String) -> Void) -> Entry {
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
}
