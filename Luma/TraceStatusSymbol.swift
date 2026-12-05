import LumaCore
import SwiftUI

struct TraceStatusSymbol: View {
    let status: LumaCore.ITrace.Status

    var body: some View {
        switch status {
        case .recording:
            Image(systemName: "record.circle")
                .foregroundStyle(.red)
        case .stopped:
            Image(systemName: "waveform.path")
                .foregroundStyle(.primary)
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
        }
    }
}
