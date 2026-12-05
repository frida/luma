import CGLib
import Foundation
import GLib
import Gtk
import LumaCore

@MainActor
final class TraceRecordingSummaryLabel {
    let widget: Label

    private var trace: ITrace
    private var tickSourceID: guint?

    init(trace: ITrace) {
        widget = Label(str: "")
        widget.add(cssClass: "numeric")
        self.trace = trace
        show(trace)
    }

    deinit {
        if let tickSourceID {
            g_source_remove(tickSourceID)
        }
    }

    func show(_ trace: ITrace) {
        self.trace = trace
        render()
        switch (trace.isRunning, tickSourceID) {
        case (true, nil):
            startTicking()
        case (false, let sourceID?):
            g_source_remove(sourceID)
            tickSourceID = nil
        default:
            break
        }
    }

    private func render() {
        widget.label = trace.recordingSummary(at: Date())
    }

    private func startTicking() {
        tickSourceID = guint(
            timeout(add: 1000) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return false }
                    self.render()
                    return true
                }
            })
    }
}
