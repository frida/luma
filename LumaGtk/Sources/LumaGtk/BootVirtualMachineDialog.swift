import Adw
import CGtk
import CLuma
import Foundation
import Frida
import GLibObject
import Gtk
import LumaCore
import Observation

@MainActor
final class BootVirtualMachineDialog {
    private let parent: Gtk.Window
    private let engine: Engine
    private let onBooted: (Device) -> Void

    private let dialog: Adw.Dialog
    private let header: Adw.HeaderBar
    private let templateRow: Adw.ComboRow
    private let nameRow: Adw.EntryRow
    private let machineGroup: Adw.PreferencesGroup
    private let starterGroup: Adw.PreferencesGroup
    private let systemRow: Adw.ComboRow
    private let parameterGroup: Adw.PreferencesGroup
    private let agentGroup: Adw.PreferencesGroup
    private let commandLineGroup: Adw.PreferencesGroup
    private let commandLineLabel: Label
    private let failureLabel: Label
    private let form: Box
    private let cancelButton: Button
    private let bootButton: Button
    private let scroll: ScrolledWindow

    private let templates: [VirtualMachineTemplate]
    private var parameterRows: [String: ParameterRow] = [:]
    private var listedStarterImages: StarterImages?
    private var agentRow: Adw.ActionRow?
    private var agentPath: String?
    private var versionsRequested = false
    private var installedVersionFlavor: BareboneAgentFlavor?
    private var pendingFileParameter: String?
    private var machine: (any VirtualMachine)?
    private var view: VirtualMachineView?

    init(parent: Gtk.Window, engine: Engine, onBooted: @escaping (Device) -> Void) {
        self.parent = parent
        self.engine = engine
        self.onBooted = onBooted

        templates = engine.virtualMachines.templates.filter {
            engine.virtualMachines.availability(for: $0).isAvailable
        }

        dialog = Adw.Dialog()
        dialog.set(title: "Boot Virtual Machine")
        dialog.set(contentWidth: 520)
        dialog.set(contentHeight: 640)

        header = Adw.HeaderBar()
        cancelButton = Button(label: "Cancel")
        header.packStart(child: cancelButton)
        bootButton = Button(label: "Boot")
        bootButton.add(cssClass: "suggested-action")
        header.packEnd(child: bootButton)

        machineGroup = Adw.PreferencesGroup()
        machineGroup.title = "Machine"

        templateRow = Adw.ComboRow()
        templateRow.title = "Template"
        templateRow.set(model: makeStringList(templates.map(\.name)))
        machineGroup.add(child: templateRow)

        nameRow = Adw.EntryRow()
        nameRow.title = "Name"
        machineGroup.add(child: nameRow)

        starterGroup = Adw.PreferencesGroup()
        systemRow = Adw.ComboRow()
        systemRow.title = "System"
        starterGroup.add(child: systemRow)

        parameterGroup = Adw.PreferencesGroup()
        parameterGroup.title = "Parameters"

        agentGroup = Adw.PreferencesGroup()
        agentGroup.title = "Barebone Agent"

        commandLineLabel = Label(str: "")
        commandLineLabel.add(cssClass: "monospace")
        commandLineLabel.selectable = true
        commandLineLabel.xalign = 0
        commandLineLabel.marginStart = 12
        commandLineLabel.marginEnd = 12
        commandLineLabel.marginTop = 12
        commandLineLabel.marginBottom = 12

        let commandLineScroll = ScrolledWindow()
        commandLineScroll.setPolicy(hscrollbarPolicy: .automatic, vscrollbarPolicy: .never)
        commandLineScroll.child = WidgetRef(commandLineLabel)

        let commandLineRow = Adw.ExpanderRow()
        commandLineRow.title = "Command Line"
        commandLineRow.addRow(child: commandLineScroll)

        commandLineGroup = Adw.PreferencesGroup()
        commandLineGroup.add(child: commandLineRow)

        failureLabel = Label(str: "")
        failureLabel.add(cssClass: "error")
        failureLabel.wrap = true
        failureLabel.xalign = 0
        failureLabel.marginStart = 18
        failureLabel.marginEnd = 18
        failureLabel.marginTop = 12
        failureLabel.visible = false

        form = Box(orientation: .vertical, spacing: 18)
        form.marginStart = 18
        form.marginEnd = 18
        form.marginTop = 12
        form.marginBottom = 18
        form.append(child: machineGroup)
        form.append(child: starterGroup)
        form.append(child: agentGroup)
        form.append(child: parameterGroup)
        form.append(child: commandLineGroup)

        scroll = ScrolledWindow()
        scroll.hexpand = true
        scroll.vexpand = true
        scroll.child = WidgetRef(form)

        let column = Box(orientation: .vertical, spacing: 0)
        column.append(child: header)
        column.append(child: failureLabel)
        column.append(child: scroll)
        dialog.set(child: column)

        cancelButton.onClicked { [weak self] _ in
            MainActor.assumeIsolated { self?.finish() }
        }
        bootButton.onClicked { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if let machine = self.machine {
                    self.markReady(machine)
                } else {
                    self.boot()
                }
            }
        }
        templateRow.onNotifySelected { [weak self] _, _ in
            MainActor.assumeIsolated { self?.adoptTemplate() }
        }
        systemRow.onNotifySelected { [weak self] _, _ in
            MainActor.assumeIsolated { self?.refreshVariantSections() }
        }

        adoptTemplate()
        observeDownloads()
    }

    private func observeDownloads() {
        withObservationTracking {
            _ = engine.virtualMachines.starterImages.states
            _ = engine.virtualMachines.agents.states
            _ = engine.virtualMachines.agents.installedVersions
            _ = engine.fridaReleases.releases
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.refreshVariantSections()
                self.observeDownloads()
            }
        }
    }

    func present() {
        dialog.own(self)
        dialog.present(parent: parent)
    }

    private var selectedTemplate: VirtualMachineTemplate? {
        let index = Int(templateRow.selected)
        return templates.indices.contains(index) ? templates[index] : nil
    }

    private func adoptTemplate() {
        for (id, row) in parameterRows {
            group(for: id).remove(child: row.widget)
        }
        parameterRows.removeAll()
        agentPath = nil
        systemRow.selected = 0

        guard let template = selectedTemplate else {
            starterGroup.visible = false
            parameterGroup.visible = false
            agentGroup.visible = false
            return
        }

        nameRow.text = template.name
        parameterGroup.visible = !template.parameters.isEmpty

        for parameter in template.parameters {
            let row = makeRow(for: parameter)
            parameterRows[parameter.id] = row
            group(for: parameter.id).add(child: row.widget)
        }

        if let archRow = parameterRows[VirtualMachineTemplate.architectureParameterID]?.widget as? Adw.ComboRow {
            archRow.onNotifySelected { [weak self] _, _ in
                MainActor.assumeIsolated { self?.refreshVariantSections() }
            }
        }
        refreshVariantSections()
    }

    private func group(for parameterID: String) -> Adw.PreferencesGroup {
        parameterID == VirtualMachineTemplate.architectureParameterID ? machineGroup : parameterGroup
    }

    private func refreshVariantSections() {
        guard let template = selectedTemplate else { return }
        let variant = template.variant(for: currentParameterValues())
        refreshSystemRow(variant.starterImages)
        rebuildAgentRow(variant.agentFlavor)
        noteParameterChange()
    }

    private func refreshSystemRow(_ images: StarterImages?) {
        if let images, images != listedStarterImages {
            let source = imageSource
            listedStarterImages = images
            systemRow.set(model: makeStringList([images.distribution, "Your Own Files"]))
            systemRow.selected = source == .starter ? 0 : 1
        }

        let hidden = imageSource == .starter ? images?.parameterIDs ?? [] : []
        for (id, row) in parameterRows where id != VirtualMachineTemplate.architectureParameterID {
            row.widget.visible = !hidden.contains(id)
        }

        guard let images else {
            starterGroup.visible = false
            return
        }

        systemRow.subtitle = imageSource == .starter ? starterDescription(images) : ""
        starterGroup.visible = true
    }

    private var imageSource: ImageSource {
        systemRow.selected == 1 ? .own : .starter
    }

    private func starterDescription(_ images: StarterImages) -> String {
        switch engine.virtualMachines.starterImages.state(for: images) {
        case .ready:
            return "Downloaded"
        case .missing:
            return "Downloaded when you boot"
        case .downloading(let fraction):
            return downloadingLabel(fraction)
        case .failed(let reason):
            return reason
        }
    }

    private func downloadingLabel(_ fraction: Double?) -> String {
        guard let fraction else { return "Downloading\u{2026}" }
        return "Downloading\u{2026} \(Int(fraction * 100))%"
    }

    private func rebuildAgentRow(_ flavor: BareboneAgentFlavor?) {
        if let agentRow {
            agentGroup.remove(child: agentRow)
            self.agentRow = nil
        }
        guard let flavor else {
            agentGroup.visible = false
            return
        }

        requestAgentVersions(flavor)

        let row = Adw.ActionRow()
        row.title = flavor.name
        row.subtitle = agentDescription(flavor)

        let agents = engine.virtualMachines.agents
        let state = agents.state(for: flavor)
        if agentPath == nil {
            if state != .ready {
                let label = agents.latestVersion(for: flavor).map { "Download \($0)" } ?? "Download"
                addDownloadButton(to: row, label: label, sensitive: !state.isDownloading, flavor: flavor)
            } else if case .available(let version) = agents.update(for: flavor) {
                addDownloadButton(to: row, label: "Update to \(version)", sensitive: true, flavor: flavor)
            }
        }

        let choose = Button(label: "Choose\u{2026}")
        choose.valign = .center
        choose.onClicked { [weak self] _ in
            MainActor.assumeIsolated { self?.browseForAgent() }
        }
        row.addSuffix(widget: choose)

        agentGroup.add(child: row)
        agentGroup.visible = true
        agentRow = row
    }

    private func addDownloadButton(to row: Adw.ActionRow, label: String, sensitive: Bool, flavor: BareboneAgentFlavor) {
        let download = Button(label: label)
        download.valign = .center
        download.sensitive = sensitive
        download.onClicked { [weak self] _ in
            MainActor.assumeIsolated { self?.downloadAgent(flavor) }
        }
        row.addSuffix(widget: download)
    }

    private func requestAgentVersions(_ flavor: BareboneAgentFlavor) {
        let releases = engine.fridaReleases
        let agents = engine.virtualMachines.agents
        if !versionsRequested {
            versionsRequested = true
            Task { @MainActor in await releases.refresh() }
        }
        if installedVersionFlavor != flavor {
            installedVersionFlavor = flavor
            Task { @MainActor in await agents.loadInstalledVersion(for: flavor) }
        }
    }

    private func agentDescription(_ flavor: BareboneAgentFlavor) -> String {
        if let agentPath {
            return agentPath
        }
        let agents = engine.virtualMachines.agents
        switch agents.state(for: flavor) {
        case .ready:
            guard let version = agents.installedVersion(for: flavor) else {
                return "Downloaded \(flavor.name)"
            }
            return "Downloaded \(flavor.name) \u{00b7} \(version.displayName)"
        case .downloading(let fraction):
            return downloadingLabel(fraction)
        case .missing:
            return "Downloaded when you boot"
        case .failed(let reason):
            return reason
        }
    }

    private func downloadAgent(_ flavor: BareboneAgentFlavor) {
        Task { @MainActor in
            do {
                _ = try await engine.virtualMachines.agents.downloadLatest(flavor)
            } catch {
                showFailure(error.localizedDescription)
            }
            self.refreshVariantSections()
        }
        refreshVariantSections()
    }

    private func browseForAgent() {
        guard let parentPtr = parent.window_ptr.map(UnsafeMutableRawPointer.init) else { return }
        pendingFileParameter = Self.agentImport
        let context = Unmanaged.passRetained(self).toOpaque()
        "Select Agent".withCString { title in
            luma_file_dialog_open(parentPtr, title, bootVirtualMachineFileThunk, context)
        }
    }

    private func noteParameterChange() {
        refreshImplicitValues()
        refreshCommandLine()
    }

    private func refreshImplicitValues() {
        guard let template = selectedTemplate else { return }
        let parameters = currentParameterValues()
        for parameter in template.parameters {
            parameterRows[parameter.id]?.showImplicitValue(
                engine.virtualMachines.implicitValue(of: parameter, for: template, parameters: parameters))
        }
    }

    private func refreshCommandLine() {
        guard let template = selectedTemplate else { return }
        do {
            guard let commandLine = try engine.virtualMachines.commandLine(for: template, parameters: previewParameterValues(for: template))
            else {
                commandLineGroup.visible = false
                return
            }
            commandLineLabel.label = commandLine.text
        } catch {
            commandLineLabel.label = error.localizedDescription
        }
        commandLineGroup.visible = true
    }

    private func previewParameterValues(for template: VirtualMachineTemplate) -> [String: VirtualMachineParameterValue] {
        let parameters = currentParameterValues()
        guard imageSource == .starter, let images = template.variant(for: parameters).starterImages else { return parameters }
        let starterPaths = engine.virtualMachines.starterImages.destinations(for: images).mapValues {
            VirtualMachineParameterValue.text($0.path)
        }
        return parameters.merging(starterPaths) { _, starter in starter }
    }

    private enum ImageSource {
        case starter
        case own
    }

    private static let agentImport = "barebone-agent"

    private func currentParameterValues() -> [String: VirtualMachineParameterValue] {
        var values: [String: VirtualMachineParameterValue] = [:]
        for (id, row) in parameterRows {
            values[id] = row.value()
        }
        return values
    }

    private func makeRow(for parameter: VirtualMachineParameter) -> ParameterRow {
        let refresh: () -> Void = { [weak self] in
            MainActor.assumeIsolated { self?.noteParameterChange() }
        }
        switch parameter.kind {
        case .text(let initial):
            let row = Adw.EntryRow()
            row.title = parameter.name
            row.text = initial
            row.onChanged { _ in refresh() }
            return ParameterRow(widget: row) { .text(row.text ?? "") }

        case .number(let initial, let minimum, let maximum, let unit):
            let row = Adw.SpinRow(range: Double(minimum), max: Double(maximum), step: 1)
            row.title = unit.map { "\(parameter.name) (\($0))" } ?? parameter.name
            row.value = Double(initial)
            row.onNotifyValue { _, _ in refresh() }
            return ParameterRow(widget: row) { .number(Int(row.value)) }

        case .choice(let options, let initial):
            let row = Adw.ComboRow()
            row.title = parameter.name
            row.set(model: makeStringList(options.map(\.name)))
            row.selected = options.firstIndex { $0.id == initial } ?? 0
            row.onNotifySelected { _, _ in refresh() }
            return ParameterRow(widget: row) {
                let index = Int(row.selected)
                return .text(options.indices.contains(index) ? options[index].id : initial)
            }

        case .toggle(let initial):
            let row = Adw.SwitchRow()
            row.title = parameter.name
            row.active = initial
            row.onNotifyActive { _, _ in refresh() }
            return ParameterRow(widget: row) { .toggle(row.active) }

        case .filePath(let extensions):
            let row = Adw.EntryRow()
            row.title = parameter.name
            if !extensions.isEmpty {
                row.tooltipText = extensions.map { ".\($0)" }.joined(separator: " ")
            }
            let implicit = Label(str: "")
            implicit.add(cssClass: "dim-label")
            implicit.valign = .center
            row.addSuffix(widget: implicit)
            let browse = Button(label: "Browse\u{2026}")
            browse.add(cssClass: "flat")
            browse.valign = .center
            browse.onClicked { [weak self] _ in
                MainActor.assumeIsolated { self?.browse(for: parameter.id, named: parameter.name) }
            }
            row.addSuffix(widget: browse)
            row.onChanged { _ in refresh() }
            return ParameterRow(widget: row, value: { .text(row.text ?? "") }) { value in
                implicit.label = value.map { "Default: \(URL(fileURLWithPath: $0).lastPathComponent)" } ?? ""
                implicit.tooltipText = value
                implicit.visible = value != nil && (row.text ?? "").isEmpty
            }

        case .textList:
            let list = ArgumentList(title: parameter.name, changed: refresh)
            return ParameterRow(widget: list.row) { .textList(list.arguments) }
        }
    }

    private func browse(for parameterID: String, named name: String) {
        guard let parentPtr = parent.window_ptr.map(UnsafeMutableRawPointer.init) else { return }
        pendingFileParameter = parameterID
        let context = Unmanaged.passRetained(self).toOpaque()
        "Select \(name)".withCString { title in
            luma_file_dialog_open(parentPtr, title, bootVirtualMachineFileThunk, context)
        }
    }

    fileprivate func adoptFilePath(_ path: String?) {
        defer { pendingFileParameter = nil }
        guard let path, let parameterID = pendingFileParameter else { return }
        if parameterID == Self.agentImport {
            agentPath = path
            refreshVariantSections()
            return
        }
        (parameterRows[parameterID]?.widget as? Adw.EntryRow)?.text = path
    }

    private func boot() {
        guard let template = selectedTemplate else { return }

        let typed = nameRow.text ?? ""
        let name = typed.isEmpty ? template.name : typed
        var parameters = currentParameterValues()
        let starterImages = imageSource == .starter ? template.variant(for: parameters).starterImages : nil
        failureLabel.visible = false
        bootButton.sensitive = false

        Task { @MainActor in
            do {
                if let starterImages {
                    for (parameterID, url) in try await engine.virtualMachines.starterImages.download(starterImages) {
                        parameters[parameterID] = .text(url.path)
                    }
                }
                self.machine = try await engine.virtualMachines.create(
                    template: template,
                    name: name,
                    parameters: parameters,
                    agentPath: agentPath.map { URL(fileURLWithPath: $0) }
                ) { record in
                    self.showBootingView(record)
                    LumaAppState.shared.sidePanel = .virtualMachines
                }
                bootButton.label = "Mark Ready"
            } catch {
                if let view = self.view {
                    self.showForm(replacing: view)
                }
                showFailure(error.localizedDescription)
            }
            bootButton.sensitive = true
        }
    }

    private func showBootingView(_ record: VirtualMachineRecord) {
        cancelButton.label = "Later"

        let content = Box(orientation: .vertical, spacing: 8)
        content.vexpand = true
        content.marginStart = 18
        content.marginEnd = 18
        content.marginTop = 12
        content.marginBottom = 18

        let view = VirtualMachineView(engine: engine, record: record, sizing: .guestResolution, fillsHeight: true)
        view.onScreenAppeared = { [weak self] in self?.fitToScreen() }
        header.packEnd(child: view.pageToggle)
        content.append(child: view.widget)
        self.view = view

        let hint = Label(str: "Drive the machine to the state you want to come back to, then mark it ready.")
        hint.add(cssClass: "dim-label")
        hint.wrap = true
        hint.xalign = 0
        content.append(child: hint)

        scroll.child = WidgetRef(content)
    }

    private func showForm(replacing view: VirtualMachineView) {
        cancelButton.label = "Cancel"

        header.remove(child: view.pageToggle)
        self.view = nil

        dialog.followsContentSize = false
        scroll.propagateNaturalWidth = false
        scroll.propagateNaturalHeight = false

        scroll.child = WidgetRef(form)
    }

    private func fitToScreen() {
        dialog.followsContentSize = true
        scroll.propagateNaturalWidth = true
        scroll.propagateNaturalHeight = true
    }

    private func markReady(_ machine: any VirtualMachine) {
        failureLabel.visible = false
        bootButton.sensitive = false

        Task { @MainActor in
            do {
                try await engine.virtualMachines.markReady(machine)
                self.finish()
            } catch {
                showFailure(error.localizedDescription)
                bootButton.sensitive = true
            }
        }
    }

    private func finish() {
        if let machine, let device = engine.virtualMachines.device(for: machine) {
            onBooted(device)
        }
        _ = dialog.close()
    }

    private func showFailure(_ message: String) {
        failureLabel.label = message
        failureLabel.visible = true
    }
}

@MainActor
private struct ParameterRow {
    let widget: Widget
    let value: () -> VirtualMachineParameterValue
    var showImplicitValue: (String?) -> Void = { _ in }
}

@MainActor
private final class ArgumentList {
    let row: Adw.ExpanderRow
    private let changed: () -> Void
    private var entries: [Adw.EntryRow] = []

    init(title: String, changed: @escaping () -> Void) {
        row = Adw.ExpanderRow()
        row.title = title
        row.subtitleLines = 1
        self.changed = changed

        let add = Button(iconName: "list-add-symbolic")
        add.add(cssClass: "flat")
        add.valign = .center
        add.tooltipText = "Add Argument"
        add.onClicked { [weak self] _ in
            MainActor.assumeIsolated { self?.addArgument() }
        }
        row.addSuffix(widget: add)

        refreshSummary()
    }

    var arguments: [String] {
        entries.map { $0.text ?? "" }
    }

    private func addArgument() {
        let entry = Adw.EntryRow()
        entry.title = "Argument"

        let remove = Button(iconName: "list-remove-symbolic")
        remove.add(cssClass: "flat")
        remove.valign = .center
        remove.tooltipText = "Remove"
        remove.onClicked { [weak self, weak entry] _ in
            MainActor.assumeIsolated {
                guard let entry else { return }
                self?.remove(entry)
            }
        }
        entry.addSuffix(widget: remove)
        entry.onChanged { [weak self] _ in
            MainActor.assumeIsolated { self?.noteChange() }
        }

        row.addRow(child: entry)
        entries.append(entry)
        row.expanded = true
        noteChange()
        _ = entry.grabFocus()
    }

    private func remove(_ entry: Adw.EntryRow) {
        row.remove(child: entry)
        entries.removeAll { $0 === entry }
        noteChange()
    }

    private func noteChange() {
        refreshSummary()
        changed()
    }

    private func refreshSummary() {
        let given = arguments.filter { !$0.isEmpty }
        row.subtitle = given.isEmpty ? "None" : given.joined(separator: " ")
        row.enableExpansion = !entries.isEmpty
    }
}

private let bootVirtualMachineFileThunk: @convention(c) (
    UnsafePointer<CChar>?, UnsafeMutableRawPointer?
) -> Void = { pathPtr, userData in
    guard let userData else { return }
    let raw = UInt(bitPattern: userData)
    let path: String? = pathPtr.map { String(cString: $0) }
    MainActor.assumeIsolated {
        let ptr = UnsafeMutableRawPointer(bitPattern: raw)!
        let dialog = Unmanaged<BootVirtualMachineDialog>.fromOpaque(ptr).takeRetainedValue()
        dialog.adoptFilePath(path)
    }
}

@MainActor
func makeStringList(_ labels: [String]) -> StringList {
    let list = StringList(strings: nil)
    for label in labels {
        list.append(string: label)
    }
    return list
}
