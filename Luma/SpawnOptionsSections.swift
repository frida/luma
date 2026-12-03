import Frida
import LumaCore
import SwiftUI

struct SpawnOptionsSections: View {
    @Binding var options: SpawnOptions
    let target: TargetPickerView.SpawnSubmode
    let style: Style

    enum Style {
        case fixed
        case collapsible(expanded: Binding<Set<Section>>)
    }

    enum Section: Hashable {
        case arguments
        case environment
        case workingDirectory
        case execution
    }

    var body: some View {
        section(.arguments, header: argumentsHeader) {
            TextField("Arguments (optional)", text: $options.argumentsText, axis: .vertical)
                .lineLimit(1...3)
            hint(argumentsHint)
        }

        section(.environment, header: "Environment") {
            EnvEditor(entries: $options.environment)
            hint("Environment variables are added on top of the default environment.")
        }

        section(.workingDirectory, header: "Working Directory") {
            TextField("Working directory (optional)", text: $options.workingDirectory)
                #if canImport(UIKit)
                    .textInputAutocapitalization(.never)
                #endif
                .disableAutocorrection(true)
            if target == .application {
                hint("Use an absolute path on the target device, e.g. /var/mobile.")
            }
        }

        section(.execution, header: "Execution") {
            StdioPicker(selection: $options.stdio)

            VStack(alignment: .leading, spacing: 4) {
                Toggle(isOn: $options.autoResume) {
                    Text("Automatically resume after instruments load")
                }
                hint("When turned off, the process will remain paused after spawn until you resume it from Luma.")
            }
        }
    }

    private var argumentsHeader: String {
        switch target {
        case .application: return "Launch Arguments"
        case .program: return "Arguments"
        }
    }

    private var argumentsHint: String {
        switch target {
        case .application: return "Arguments can be passed to apps too, but are not supported on all targets."
        case .program: return "Space-separated arguments. Shell-style quoting may be supported in a future version."
        }
    }

    @ViewBuilder
    private func section<Content: View>(
        _ section: Section,
        header: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        switch style {
        case .fixed:
            SwiftUI.Section {
                content()
            } header: {
                Text(header)
            }
        case .collapsible(let expanded):
            SwiftUI.Section(isExpanded: expansion(of: section, in: expanded)) {
                content()
            } header: {
                Text(header)
            }
        }
    }

    private func expansion(of section: Section, in expanded: Binding<Set<Section>>) -> Binding<Bool> {
        Binding(
            get: { expanded.wrappedValue.contains(section) },
            set: { isExpanded in
                if isExpanded {
                    expanded.wrappedValue.insert(section)
                } else {
                    expanded.wrappedValue.remove(section)
                }
            }
        )
    }

    private func hint(_ text: String) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(.secondary)
    }
}

struct SpawnOptions {
    var argumentsText = ""
    var environment: [EnvEntry] = []
    var workingDirectory = ""
    var stdio: Stdio = .pipe
    var autoResume = true

    init() {}

    init(_ config: SpawnConfig) {
        argumentsText = config.arguments.joined(separator: " ")
        environment = config.environment
            .sorted { $0.key < $1.key }
            .map { EnvEntry(key: $0.key, value: $0.value) }
        workingDirectory = config.workingDirectory ?? ""
        stdio = config.stdio
        autoResume = config.autoResume
    }

    func config(launching target: SpawnConfig.Target) -> SpawnConfig {
        SpawnConfig(
            target: target,
            arguments: argumentsText.split(whereSeparator: \.isWhitespace).map(String.init),
            environment: environmentDictionary,
            workingDirectory: trimmedWorkingDirectory,
            stdio: stdio,
            autoResume: autoResume
        )
    }

    private var environmentDictionary: [String: String] {
        var result: [String: String] = [:]
        for entry in environment {
            let key = entry.key.trimmingCharacters(in: .whitespaces)
            guard !key.isEmpty else { continue }
            result[key] = entry.value
        }
        return result
    }

    private var trimmedWorkingDirectory: String? {
        let trimmed = workingDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

struct EnvEntry: Identifiable, Hashable {
    let id: UUID
    var key: String
    var value: String

    init(id: UUID = UUID(), key: String, value: String) {
        self.id = id
        self.key = key
        self.value = value
    }
}

struct EnvEditor: View {
    @Binding var entries: [EnvEntry]

    var body: some View {
        VStack(spacing: 4) {
            ForEach($entries) { $entry in
                HStack(spacing: 8) {
                    TextField("KEY", text: $entry.key)
                        #if canImport(UIKit)
                            .textInputAutocapitalization(.never)
                        #endif
                        .disableAutocorrection(true)
                        .frame(minWidth: 80)

                    Text("=")
                        .foregroundStyle(.secondary)

                    TextField("value", text: $entry.value)
                        #if canImport(UIKit)
                            .textInputAutocapitalization(.never)
                        #endif
                        .disableAutocorrection(true)

                    Button {
                        entries.removeAll { $0.id == entry.id }
                    } label: {
                        Image(systemName: "minus.circle")
                            .symbolRenderingMode(.hierarchical)
                    }
                    .buttonStyle(.borderless)
                    .help("Remove this variable")
                }
            }

            Button {
                entries.append(EnvEntry(key: "", value: ""))
            } label: {
                Label("Add Variable", systemImage: "plus.circle")
            }
            .buttonStyle(.borderless)
            .padding(.top, 4)
        }
    }
}

struct StdioPicker: View {
    @Binding var selection: Stdio

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker("Standard I/O", selection: $selection) {
                Text("Inherit").tag(Stdio.inherit)
                Text("Pipe to Luma").tag(Stdio.pipe)
            }
            .pickerStyle(.segmented)

            Text(footerText)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private var footerText: String {
        switch selection {
        case .inherit:
            return "Use the target’s default stdin/stdout/stderr behavior."
        case .pipe:
            return "Capture output via device events and allow sending input from Luma."
        @unknown default:
            return ""
        }
    }
}
