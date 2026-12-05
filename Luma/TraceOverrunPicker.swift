import LumaCore
import SwiftUI

struct TraceOverrunPicker: View {
    @Binding var overrun: TraceOverrun

    var body: some View {
        Picker("When full", selection: $overrun) {
            ForEach(TraceOverrun.allCases, id: \.self) { overrun in
                Text(overrun.title).tag(overrun)
            }
        }
    }
}
