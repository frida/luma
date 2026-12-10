import Adw
import Gtk
import LumaCore

@MainActor
enum ThreadTraceDialog {
    static func present(
        _ proposal: ThreadTraceProposal, engine: Engine, over parent: WidgetProtocol, answer: @escaping (TraceBuffer?) -> Void
    ) {
        let limits = TraceBufferLimits(buffer: proposal.buffer)
        let content = StartTraceDialog.Content(title: "Trace \(proposal.threadLabel)", primaryLabel: "_Start Trace", limits: limits.widget)
        let sessionID = proposal.sessionID
        let setup = engine.traceSetup(sessionID: sessionID)
        StartTraceDialog.present(content, setup: setup, engine: engine, sessionID: sessionID, over: parent) { choice in
            guard case .primary(let setup) = choice else {
                answer(nil)
                return
            }
            Task { @MainActor in
                await engine.setTraceSetup(setup, sessionID: sessionID)
                answer(limits.buffer)
            }
        }
    }
}

@MainActor
private final class TraceBufferLimits {
    let widget = Box(orientation: .vertical, spacing: 12)

    private(set) var buffer: TraceBuffer

    init(buffer: TraceBuffer) {
        self.buffer = buffer

        let sizes = TraceBuffer.sizeChoices(including: buffer.size)
        let sizeDropDown = makeChoiceDropdown(sizes, labels: sizes.map(TraceBuffer.describe(size:)), initial: buffer.size) {
            [weak self] in self?.buffer.size = $0
        }
        widget.append(child: makeTraceSettingRow("Buffer", sizeDropDown))

        let overrunDropdown = DropDown.overrunChoices(selecting: buffer.overrun)
        widget.append(child: makeOverrunRow(overrunDropdown))

        let explanation = makeTraceNote(buffer.overrun.explanation)
        widget.append(child: explanation)

        overrunDropdown.onNotifySelected { [weak self] dropdown, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.buffer.overrun = dropdown.selectedOverrun
                explanation.label = self.buffer.overrun.explanation
            }
        }
    }
}
