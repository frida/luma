import LumaCore
import SwiftUI

extension View {
    func tracePatchProposals(engine: Engine) -> some View {
        sheet(item: proposalBinding(engine: engine)) { proposal in
            TracePatchEditor(patch: proposal.patch, site: proposal.site, confirmation: "Add Patch") {
                engine.answerTracePatchProposal(with: $0)
            }
        }
    }

    private func proposalBinding(engine: Engine) -> Binding<TracePatchProposal?> {
        Binding(
            get: { engine.tracePatchProposal },
            set: { proposal in
                if proposal == nil {
                    engine.answerTracePatchProposal(with: nil)
                }
            }
        )
    }
}

struct TracePatchEditor: View {
    let patch: TracePatch
    let site: TracePatchSite
    let confirmation: String
    let answer: (TracePatch?) -> Void

    @State private var form: TracePatchForm

    init(patch: TracePatch, site: TracePatchSite, confirmation: String, answer: @escaping (TracePatch?) -> Void) {
        self.patch = patch
        self.site = site
        self.confirmation = confirmation
        self.answer = answer
        self._form = State(initialValue: TracePatchForm(patch, site: site))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Patch Instruction at \(patch.address.displayString)")
                .font(.headline)
            if let instruction = site.instruction {
                Text(instruction.text)
                    .font(.callout.monospaced())
                    .textSelection(.enabled)
            }
            Text(TracePatch.explanation)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Form {
                TextField("Label", text: $form.label, prompt: Text("Optional"))
                Section {
                    Picker("Patch", selection: $form.choice) {
                        ForEach(site.choices, id: \.self) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    switch form.choice {
                    case .setRegister:
                        Picker("Register", selection: $form.register) {
                            ForEach(site.registers, id: \.self) { Text($0).tag($0) }
                        }
                        TextField("Value", text: $form.value, prompt: Text("0, 42 or 0x1000"))
                    case .skip:
                        EmptyView()
                    case .branch:
                        Picker("Outcome", selection: $form.outcome) {
                            ForEach(TraceBranchOutcome.allCases, id: \.self) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.segmented)
                    }
                } footer: {
                    Text(form.choice.explanation)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { answer(nil) }
                    .keyboardShortcut(.cancelAction)
                Button(confirmation) { answer(form.patch(replacing: patch, at: site)) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(form.patch(replacing: patch, at: site) == nil)
            }
        }
        .padding()
        .frame(width: 420)
    }
}
