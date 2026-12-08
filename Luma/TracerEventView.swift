import SwiftUI
import LumaCore

struct TracerEventView: View {
    let messageView: AnyView
    let sessionID: UUID?
    let backtrace: [JSInspectValue]?
    let engine: Engine
    @Binding var selection: SidebarItemID?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            messageView

            if let sessionID, let backtrace, !backtrace.isEmpty {
                let addresses = backtrace.map { $0.nativePointerAddress ?? 0 }
                BacktraceView(sessionID: sessionID, engine: engine, provisionalAddresses: addresses, selection: $selection) {
                    await engine.symbolicatedBacktrace(sessionID: sessionID, addresses: addresses)
                }
            }
        }
    }
}
