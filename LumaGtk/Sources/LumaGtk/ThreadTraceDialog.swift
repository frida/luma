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
