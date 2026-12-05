import LumaCore
import SwiftUI

extension View {
    func threadTraceProposals(engine: Engine) -> some View {
        sheet(item: proposalBinding(engine: engine)) { proposal in
            ThreadTraceSheet(proposal: proposal) { engine.answerThreadTraceProposal(with: $0) }
        }
    }

    private func proposalBinding(engine: Engine) -> Binding<ThreadTraceProposal?> {
        Binding(
            get: { engine.threadTraceProposal },
            set: { proposal in
                if proposal == nil {
                    engine.answerThreadTraceProposal(with: nil)
                }
            }
        )
    }
}

private struct ThreadTraceSheet: View {
    let proposal: ThreadTraceProposal
    let answer: (TraceBuffer?) -> Void

    @State private var buffer: TraceBuffer

    init(proposal: ThreadTraceProposal, answer: @escaping (TraceBuffer?) -> Void) {
        self.proposal = proposal
        self.answer = answer
        self._buffer = State(initialValue: proposal.buffer)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Trace \(proposal.threadLabel)")
                .font(.headline)

            Picker("Buffer", selection: $buffer.size) {
                ForEach(TraceBuffer.sizeChoices(including: proposal.buffer.size), id: \.self) { size in
                    Text(TraceBuffer.describe(size: size)).tag(size)
                }
            }
            TraceOverrunPicker(overrun: $buffer.overrun)
            Text(buffer.overrun.explanation)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { answer(nil) }
                    .keyboardShortcut(.cancelAction)
                Button("Start Trace") { answer(buffer) }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding()
        .frame(width: 360)
    }
}
