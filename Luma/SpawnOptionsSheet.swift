import LumaCore
import SwiftUI

struct SpawnOptionsSheet: View {
    let engine: Engine
    let sessionID: UUID
    let config: SpawnConfig

    @Environment(\.dismiss) private var dismiss

    @State private var options: SpawnOptions

    init(engine: Engine, sessionID: UUID, config: SpawnConfig) {
        self.engine = engine
        self.sessionID = sessionID
        self.config = config
        self._options = State(initialValue: SpawnOptions(config))
    }

    var body: some View {
        #if os(macOS)
            desktopLayout
        #else
            NavigationStack { compactLayout }
        #endif
    }

    private var desktopLayout: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Spawn Options")
                .font(.title2.bold())
                .padding(.horizontal)
                .padding(.top)

            formContent

            HStack {
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Save") { save() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
            }
            .padding()
        }
        .frame(minWidth: 520, minHeight: 600)
    }

    #if !os(macOS)
        private var compactLayout: some View {
            formContent
                .navigationTitle("Spawn Options")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") { save() }
                    }
                }
        }
    #endif

    private var formContent: some View {
        Form {
            Section("Target") {
                targetRow
            }

            SpawnOptionsSections(options: $options, target: TargetPickerView.SpawnSubmode(config.target), style: .fixed)
        }
        .formStyle(.grouped)
    }

    @ViewBuilder
    private var targetRow: some View {
        switch config.target {
        case .application(let identifier, let name, _):
            LabeledContent("Application") {
                VStack(alignment: .trailing, spacing: 2) {
                    Text(name)
                    Text(identifier)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .textSelection(.enabled)
            }
        case .program(let path):
            LabeledContent("Program") {
                Text(path)
                    .textSelection(.enabled)
            }
        }
    }

    private func save() {
        engine.updateSpawnConfig(ofSessionID: sessionID, to: options.config(launching: config.target))
        dismiss()
    }
}

extension TargetPickerView.SpawnSubmode {
    init(_ target: SpawnConfig.Target) {
        switch target {
        case .application:
            self = .application
        case .program:
            self = .program
        }
    }
}
