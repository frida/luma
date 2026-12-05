import LumaCore
import SwiftUI

struct TraceRecordingSummary: View {
    let trace: LumaCore.ITrace

    var body: some View {
        if trace.isRunning {
            TimelineView(.periodic(from: trace.startedAt, by: 1)) { context in
                summary(at: context.date)
            }
        } else {
            summary(at: .now)
        }
    }

    private func summary(at now: Date) -> some View {
        Text(trace.recordingSummary(at: now))
            .monospacedDigit()
    }
}
