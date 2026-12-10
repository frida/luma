import Adw
import Foundation
import Gtk
import LumaCore

@MainActor
final class StartTraceDialog {
    struct Content {
        let title: String
        var subtitle: String?
        let primaryLabel: String
        var footerNote: String?
        var offersDisable = false
        let limits: Widget
    }

    enum Choice {
        case primary(TraceSetup)
        case disable
    }

    private var setup: TraceSetup
    private let answer: (Choice?) -> Void
    private let dialog: Adw.AlertDialog
    private let scopeEditor: TraceScopeEditor
    private let registersToggle: TraceRegistersToggle
    private let syscallArgumentsToggle: TraceSyscallArgumentsToggle

    static func present(
        _ content: Content, setup: TraceSetup, engine: Engine, sessionID: UUID, over parent: WidgetProtocol,
        answer: @escaping (Choice?) -> Void
    ) {
        let starter = StartTraceDialog(content, setup: setup, engine: engine, sessionID: sessionID, answer: answer)
        starter.dialog.own(starter)
        starter.dialog.present(parent: WidgetRef(parent))
    }

    private init(_ content: Content, setup: TraceSetup, engine: Engine, sessionID: UUID, answer: @escaping (Choice?) -> Void) {
        self.setup = setup
        self.answer = answer
        scopeEditor = TraceScopeEditor(
            scope: setup.scope, modules: { [weak engine] in engine?.modulesSnapshot(forSessionID: sessionID) ?? [] })
        registersToggle = TraceRegistersToggle(registers: setup.registers)
        syscallArgumentsToggle = TraceSyscallArgumentsToggle(
            syscallArguments: setup.syscallArguments, isAvailable: engine.syscallTable(sessionID: sessionID) != nil)

        dialog = Adw.AlertDialog(heading: content.title, body: content.subtitle)
        if content.offersDisable {
            dialog.addResponse(id: "disable", label: "_Disable")
            dialog.setResponseAppearance(response: "disable", appearance: .destructive)
        }
        dialog.addResponse(id: "cancel", label: "_Cancel")
        dialog.addResponse(id: "primary", label: content.primaryLabel)
        dialog.setResponseAppearance(response: "primary", appearance: .suggested)
        dialog.setDefault(response: "primary")
        dialog.setClose(response: "cancel")
        dialog.setExtra(child: makeForm(limits: content.limits, footerNote: content.footerNote))
        dialog.onResponse { [weak self] _, responseID in
            MainActor.assumeIsolated {
                self?.respond(to: responseID)
            }
        }

        scopeEditor.onChange = { [weak self] in self?.setup.scope = $0 }
        registersToggle.onChange = { [weak self] in self?.setup.registers = $0 }
        syscallArgumentsToggle.onChange = { [weak self] in self?.setup.syscallArguments = $0 }
    }

    private func makeForm(limits: Widget, footerNote: String?) -> Box {
        let form = Box(orientation: .vertical, spacing: 12)
        form.setSizeRequest(width: 480, height: -1)
        form.append(child: scopeEditor.widget)
        form.append(child: registersToggle.widget)
        form.append(child: syscallArgumentsToggle.widget)
        form.append(child: Separator(orientation: .horizontal))
        form.append(child: limits)
        if let footerNote {
            let note = makeTraceNote(footerNote)
            note.add(cssClass: "numeric")
            form.append(child: note)
        }
        return form
    }

    private func respond(to responseID: String) {
        switch responseID {
        case "primary":
            answer(.primary(setup))
        case "disable":
            answer(.disable)
        default:
            answer(nil)
        }
    }
}
