import LumaCore
import SwiftUI

/// Edits a session's settings after it exists: for a spawn session its spawn
/// options, and for every session the Frida attach options. Both apply the next
/// time the session is (re)established, as spawn options always have.
struct SessionSettingsSheet: View {
    let engine: Engine
    let session: ProcessSession

    @Environment(\.dismiss) private var dismiss

    @State private var spawnOptions: SpawnOptions
    @State private var sessionOptions: SessionOptions

    init(engine: Engine, session: ProcessSession) {
        self.engine = engine
        self.session = session
        if case .spawn(let config) = session.kind {
            _spawnOptions = State(initialValue: SpawnOptions(config))
        } else {
            _spawnOptions = State(initialValue: SpawnOptions())
        }
        _sessionOptions = State(initialValue: session.options)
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
            Text("Session Options")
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
                .navigationTitle("Session Options")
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
            if case .spawn(let config) = session.kind {
                Section("Target") {
                    targetRow(config.target)
                }
                SpawnOptionsSections(
                    options: $spawnOptions, target: TargetPickerView.SpawnSubmode(config.target), style: .fixed)
            }

            SessionOptionsSections(options: $sessionOptions)
        }
        .formStyle(.grouped)
    }

    @ViewBuilder
    private func targetRow(_ target: SpawnConfig.Target) -> some View {
        switch target {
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
        if case .spawn(let config) = session.kind {
            engine.updateSpawnConfig(ofSessionID: session.id, to: spawnOptions.config(launching: config.target))
        }
        engine.updateSessionOptions(ofSessionID: session.id, to: sessionOptions)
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
