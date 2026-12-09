import LumaCore
import SwiftUI

extension View {
    func traceRegisterSampleProposals(engine: Engine) -> some View {
        sheet(item: registerSampleProposalBinding(engine: engine)) { proposal in
            TraceRegisterSampleEditor(sample: proposal.sample, registers: proposal.registers, confirmation: "Add Sample") {
                engine.answerTraceRegisterSampleProposal(with: $0)
            }
        }
    }

    private func registerSampleProposalBinding(engine: Engine) -> Binding<TraceRegisterSampleProposal?> {
        Binding(
            get: { engine.traceRegisterSampleProposal },
            set: { proposal in
                if proposal == nil {
                    engine.answerTraceRegisterSampleProposal(with: nil)
                }
            }
        )
    }
}

struct TraceRegisterSampleEditor: View {
    let sample: TraceRegisterSample
    let registers: [String]
    let confirmation: String
    let answer: (TraceRegisterSample?) -> Void

    @State private var label: String
    @State private var chosen: Set<String>

    private static let columns = Array(repeating: GridItem(.flexible(), alignment: .leading), count: 4)

    init(sample: TraceRegisterSample, registers: [String], confirmation: String, answer: @escaping (TraceRegisterSample?) -> Void) {
        self.sample = sample
        self.registers = registers
        self.confirmation = confirmation
        self.answer = answer
        self._label = State(initialValue: sample.label ?? "")
        self._chosen = State(initialValue: Set(sample.registers))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Sample Registers at \(sample.address.displayString)")
                .font(.headline)
            Text("Records the registers\u{2019} values each time the instruction is about to execute in a trace.")
                .font(.caption)
                .foregroundStyle(.secondary)

            TextField("Label", text: $label, prompt: Text("Optional"))
                .textFieldStyle(.roundedBorder)

            LazyVGrid(columns: Self.columns, alignment: .leading, spacing: 6) {
                ForEach(registers, id: \.self) { register in
                    Toggle(register, isOn: isChosen(register))
                        .font(.body.monospaced())
                }
            }

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { answer(nil) }
                    .keyboardShortcut(.cancelAction)
                Button(confirmation) { answer(edited) }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(chosen.isEmpty)
            }
        }
        .padding()
        .frame(width: 420)
    }

    private var edited: TraceRegisterSample {
        var edited = sample
        edited.registers = registers.filter(chosen.contains)
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        edited.label = trimmed.isEmpty ? nil : trimmed
        return edited
    }

    private func isChosen(_ register: String) -> Binding<Bool> {
        Binding(
            get: { chosen.contains(register) },
            set: { isOn in
                if isOn {
                    chosen.insert(register)
                } else {
                    chosen.remove(register)
                }
            }
        )
    }
}
