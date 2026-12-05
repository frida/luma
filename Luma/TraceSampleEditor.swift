import LumaCore
import SwiftUI

extension View {
    func traceSampleProposals(engine: Engine) -> some View {
        sheet(item: proposalBinding(engine: engine)) { proposal in
            TraceSampleEditor(sample: proposal.sample, registers: proposal.registers, confirmation: "Add Sample") {
                engine.answerTraceSampleProposal(with: $0)
            }
        }
    }

    private func proposalBinding(engine: Engine) -> Binding<TraceSampleProposal?> {
        Binding(
            get: { engine.traceSampleProposal },
            set: { proposal in
                if proposal == nil {
                    engine.answerTraceSampleProposal(with: nil)
                }
            }
        )
    }
}

struct TraceSampleEditor: View {
    let sample: TraceSample
    let registers: [String]
    let confirmation: String
    let answer: (TraceSample?) -> Void

    @State private var form: TraceSampleForm

    init(sample: TraceSample, registers: [String], confirmation: String, answer: @escaping (TraceSample?) -> Void) {
        self.sample = sample
        self.registers = registers
        self.confirmation = confirmation
        self.answer = answer
        self._form = State(initialValue: TraceSampleForm(sample))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Sample Memory at \(sample.address.displayString)")
                .font(.headline)
            Text("Reads memory each time the instruction is about to execute in a trace.")
                .font(.caption)
                .foregroundStyle(.secondary)

            Form {
                TextField("Label", text: $form.label, prompt: Text("Optional"))
                Section("Source") {
                    registerPicker("Register", selection: $form.register)
                    TextField("Offset", text: $form.offset, prompt: Text("0, 0x10 or -0x8"))
                    Picker("Read from", selection: $form.indirection) {
                        ForEach(TraceSampleIndirection.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                }
                Section("Read") {
                    Picker("Read", selection: $form.read) {
                        ForEach(TraceSampleRead.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    Picker("Size", selection: $form.sizeKind) {
                        ForEach(TraceSampleSize.Kind.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    switch form.sizeKind {
                    case .fixed:
                        TextField(form.read == .bytes ? "Bytes" : "Longest", text: $form.size)
                    case .register:
                        registerPicker("Length register", selection: $form.sizeRegister)
                        TextField("Bytes per unit", text: $form.scale)
                        TextField("At most", text: $form.maximum)
                    }
                }
                Section("Only when") {
                    ForEach($form.conditions) { $condition in
                        HStack {
                            registerPicker("", selection: $condition.register)
                                .labelsHidden()
                                .frame(width: 90)
                            Text("=")
                            TextField("Value", text: $condition.value, prompt: Text("0x0"))
                                .labelsHidden()
                            Button {
                                form.conditions.removeAll { $0.id == condition.id }
                            } label: {
                                Image(systemName: "minus.circle")
                            }
                            .buttonStyle(.borderless)
                            .help("Remove")
                        }
                    }
                    Button("Add Condition") {
                        form.conditions.append(TraceSampleForm.Condition(register: form.register, value: "0x0"))
                    }
                    .disabled(!form.canAddCondition)
                }
            }
            .formStyle(.grouped)

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { answer(nil) }
                    .keyboardShortcut(.cancelAction)
                Button(confirmation) { answer(form.sample(replacing: sample)) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(form.sample(replacing: sample) == nil)
            }
        }
        .padding()
        .frame(width: 420)
    }

    private func registerPicker(_ title: String, selection: Binding<String>) -> some View {
        Picker(title, selection: selection) {
            ForEach(registers, id: \.self) { Text($0).tag($0) }
        }
    }
}
