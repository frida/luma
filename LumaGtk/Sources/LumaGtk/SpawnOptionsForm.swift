import Frida
import Gtk
import LumaCore

@MainActor
final class SpawnOptionsForm {
    let widget: Box

    private let argumentsEntry: Entry
    private let envListBox: Box
    private let workingDirEntry: Entry
    private let stdioInheritToggle: ToggleButton
    private let stdioPipeToggle: ToggleButton
    private let autoResumeSwitch: Switch

    private var envRows: [(row: Box, key: Entry, value: Entry)] = []

    init(target: TargetPicker.SpawnSubmode) {
        widget = Box(orientation: .vertical, spacing: 0)
        argumentsEntry = Entry()
        argumentsEntry.placeholderText = "Arguments (optional)"
        argumentsEntry.hexpand = true
        envListBox = Box(orientation: .vertical, spacing: 4)
        envListBox.hexpand = true
        workingDirEntry = Entry()
        workingDirEntry.placeholderText = "Working directory (optional)"
        workingDirEntry.hexpand = true
        stdioInheritToggle = ToggleButton()
        stdioInheritToggle.label = "Inherit"
        stdioPipeToggle = ToggleButton()
        stdioPipeToggle.label = "Pipe to Luma"
        stdioPipeToggle.set(group: ToggleButtonRef(stdioInheritToggle.toggle_button_ptr))
        stdioPipeToggle.active = true
        autoResumeSwitch = Switch()
        autoResumeSwitch.active = true
        autoResumeSwitch.valign = .center

        layOut(for: target)
    }

    func prefill(from config: SpawnConfig) {
        argumentsEntry.text = config.arguments.joined(separator: " ")
        for (key, value) in config.environment.sorted(by: { $0.key < $1.key }) {
            appendEnvRow(key: key, value: value)
        }
        workingDirEntry.text = config.workingDirectory ?? ""
        select(stdio: config.stdio)
        autoResumeSwitch.active = config.autoResume
    }

    func select(stdio: Frida.Stdio) {
        switch stdio {
        case .inherit:
            stdioInheritToggle.active = true
        case .pipe:
            stdioPipeToggle.active = true
        }
    }

    func config(launching target: SpawnConfig.Target) -> SpawnConfig {
        SpawnConfig(
            target: target,
            arguments: arguments,
            environment: environment,
            workingDirectory: workingDirectory,
            stdio: stdioInheritToggle.active ? .inherit : .pipe,
            autoResume: autoResumeSwitch.active
        )
    }

    private var arguments: [String] {
        argumentsEntry.text
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
    }

    private var environment: [String: String] {
        var result: [String: String] = [:]
        for (_, keyEntry, valueEntry) in envRows {
            let key = keyEntry.text.trimmingCharacters(in: .whitespaces)
            guard !key.isEmpty else { continue }
            result[key] = valueEntry.text
        }
        return result
    }

    private var workingDirectory: String? {
        let trimmed = workingDirEntry.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func layOut(for target: TargetPicker.SpawnSubmode) {
        let argumentsTitle: String
        let argumentsHint: String
        switch target {
        case .application:
            argumentsTitle = "Launch Arguments"
            argumentsHint = "Arguments can be passed to apps too, but are not supported on all targets."
        case .program:
            argumentsTitle = "Arguments"
            argumentsHint = "Space-separated arguments. Shell-style quoting may be supported in a future version."
        }
        widget.append(child: Self.section(
            title: argumentsTitle,
            content: { $0.append(child: argumentsEntry) },
            hint: argumentsHint
        ))

        widget.append(child: Self.section(
            title: "Environment",
            content: { $0.append(child: makeEnvironmentBody()) },
            hint: "Environment variables are added on top of the default environment."
        ))

        widget.append(child: Self.section(
            title: "Working Directory",
            content: { $0.append(child: workingDirEntry) },
            hint: "Use an absolute path on the target device, e.g. /var/mobile."
        ))

        widget.append(child: Self.section(
            title: "Execution",
            content: { $0.append(child: makeExecutionBody()) }
        ))
    }

    private func makeEnvironmentBody() -> Box {
        let body = Box(orientation: .vertical, spacing: 4)
        body.append(child: envListBox)
        let addButton = Button(label: "Add Variable")
        addButton.halign = .start
        addButton.add(cssClass: "flat")
        addButton.onClicked { [weak self] _ in
            MainActor.assumeIsolated { self?.appendEnvRow() }
        }
        body.append(child: addButton)
        return body
    }

    private func makeExecutionBody() -> Box {
        let body = Box(orientation: .vertical, spacing: 8)
        body.marginStart = 12
        body.marginEnd = 12
        body.marginTop = 8
        body.marginBottom = 8

        let stdioRow = Box(orientation: .horizontal, spacing: 8)
        let stdioLabel = Label(str: "Stdio")
        stdioLabel.halign = .start
        stdioLabel.valign = .center
        stdioLabel.setSizeRequest(width: 80, height: -1)
        stdioRow.append(child: stdioLabel)
        let stdioToggles = Box(orientation: .horizontal, spacing: 0)
        stdioToggles.add(cssClass: "linked")
        stdioToggles.append(child: stdioInheritToggle)
        stdioToggles.append(child: stdioPipeToggle)
        stdioRow.append(child: stdioToggles)
        body.append(child: stdioRow)

        let resumeColumn = Box(orientation: .vertical, spacing: 4)
        let resumeRow = Box(orientation: .horizontal, spacing: 8)
        resumeRow.append(child: autoResumeSwitch)
        let resumeLabel = Label(str: "Automatically resume after instruments load")
        resumeLabel.halign = .start
        resumeRow.append(child: resumeLabel)
        resumeColumn.append(child: resumeRow)
        let resumeHint = Label(str: "When turned off, the process will remain paused after spawn until you resume it from Luma.")
        resumeHint.halign = .start
        resumeHint.add(cssClass: "caption")
        resumeHint.add(cssClass: "dim-label")
        resumeHint.wrap = true
        resumeColumn.append(child: resumeHint)
        body.append(child: resumeColumn)

        return body
    }

    private func appendEnvRow(key: String = "", value: String = "") {
        let row = Box(orientation: .horizontal, spacing: 6)
        let keyEntry = Entry()
        keyEntry.placeholderText = "KEY"
        keyEntry.text = key
        keyEntry.hexpand = true
        let valueEntry = Entry()
        valueEntry.placeholderText = "value"
        valueEntry.text = value
        valueEntry.hexpand = true
        let removeButton = Button()
        removeButton.set(iconName: "list-remove-symbolic")
        removeButton.add(cssClass: "flat")
        row.append(child: keyEntry)
        row.append(child: valueEntry)
        row.append(child: removeButton)

        removeButton.onClicked { [weak self, weak row] _ in
            MainActor.assumeIsolated {
                guard let self, let row else { return }
                self.envListBox.remove(child: row)
                self.envRows.removeAll { $0.row === row }
            }
        }

        envListBox.append(child: row)
        envRows.append((row: row, key: keyEntry, value: valueEntry))
    }

    static func section(
        title: String,
        content: (Box) -> Void,
        hint: String? = nil
    ) -> Box {
        let section = Box(orientation: .vertical, spacing: 4)
        section.marginTop = 4
        section.marginBottom = 12

        let heading = Label(str: title.uppercased())
        heading.halign = .start
        heading.marginStart = 4
        heading.marginBottom = 2
        heading.add(cssClass: "caption-heading")
        heading.add(cssClass: "dim-label")
        section.append(child: heading)

        let body = Box(orientation: .vertical, spacing: 6)
        body.add(cssClass: "card")
        content(body)
        section.append(child: body)

        if let hint {
            let hintLabel = Label(str: hint)
            hintLabel.halign = .start
            hintLabel.marginStart = 4
            hintLabel.marginTop = 4
            hintLabel.add(cssClass: "caption")
            hintLabel.add(cssClass: "dim-label")
            hintLabel.wrap = true
            section.append(child: hintLabel)
        }

        return section
    }
}
