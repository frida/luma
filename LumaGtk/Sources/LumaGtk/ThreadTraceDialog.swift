import Adw
import Gtk
import LumaCore

@MainActor
enum ThreadTraceDialog {
    static func present(_ proposal: ThreadTraceProposal, over parent: WidgetProtocol, answer: @escaping (TraceBuffer?) -> Void) {
        let sizes = TraceBuffer.sizeChoices(including: proposal.buffer.size)
        var buffer = proposal.buffer

        let sizeDropDown = makeChoiceDropdown(
            sizes, labels: sizes.map(TraceBuffer.describe(size:)), initial: buffer.size
        ) { buffer.size = $0 }
        let overrunDropdown = DropDown.overrunChoices(selecting: buffer.overrun)
        let explanation = Label(str: buffer.overrun.explanation)
        overrunDropdown.onNotifySelected { dropdown, _ in
            MainActor.assumeIsolated {
                buffer.overrun = dropdown.selectedOverrun
                explanation.label = buffer.overrun.explanation
            }
        }

        let form = Box(orientation: .vertical, spacing: 12)
        form.append(child: makeTraceSettingRow("Buffer", sizeDropDown))
        form.append(child: makeOverrunRow(overrunDropdown))
        explanation.halign = .start
        explanation.xalign = 0
        explanation.wrap = true
        explanation.add(cssClass: "dim-label")
        explanation.add(cssClass: "caption")
        form.append(child: explanation)

        let dialog = Adw.AlertDialog(heading: "Trace \(proposal.threadLabel)", body: nil)
        dialog.addResponse(id: "cancel", label: "_Cancel")
        dialog.addResponse(id: "start", label: "_Start Trace")
        dialog.setResponseAppearance(response: "start", appearance: .suggested)
        dialog.setDefault(response: "start")
        dialog.setClose(response: "cancel")
        dialog.setExtra(child: form)
        dialog.onResponse { _, responseID in
            MainActor.assumeIsolated {
                answer(responseID == "start" ? buffer : nil)
            }
        }
        dialog.present(parent: WidgetRef(parent))
    }
}
