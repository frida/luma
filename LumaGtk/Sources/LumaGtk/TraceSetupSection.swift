import Adw
import Gtk
import LumaCore

@MainActor
final class TraceSetupSection {
    let widget: Box

    private var setup: TraceSetup
    private let onChange: (TraceSetup) -> Void
    private let scopeEditor: TraceScopeEditor
    private let registersToggle: TraceRegistersToggle
    private let syscallArgumentsToggle: TraceSyscallArgumentsToggle
    private let sampleList: TraceSampleList
    private let registerSampleList: TraceRegisterSampleList
    private let patchList: TracePatchList

    init(
        setup: TraceSetup, modules: @escaping () -> [ProcessModule], registers: @escaping () -> [String],
        sampleableRegisters: @escaping () -> [String],
        patchSite: @escaping (AddressAnchor) async -> TracePatchSite, syscallTable: SyscallTable?, onChange: @escaping (TraceSetup) -> Void
    ) {
        self.setup = setup
        self.onChange = onChange
        scopeEditor = TraceScopeEditor(scope: setup.scope, modules: modules)
        registersToggle = TraceRegistersToggle(registers: setup.registers)
        syscallArgumentsToggle = TraceSyscallArgumentsToggle(syscallArguments: setup.syscallArguments, isAvailable: syscallTable != nil)
        sampleList = TraceSampleList(samples: setup.samples, registers: registers)
        registerSampleList = TraceRegisterSampleList(samples: setup.registerSamples, registers: sampleableRegisters)
        patchList = TracePatchList(patches: setup.patches, site: patchSite)

        widget = Box(orientation: .vertical, spacing: 8)
        widget.halign = .center
        widget.setSizeRequest(width: 480, height: -1)
        widget.marginStart = 24
        widget.marginEnd = 24
        widget.marginBottom = 24

        let heading = Label(str: "Trace Setup")
        heading.halign = .start
        heading.add(cssClass: "heading")
        widget.append(child: heading)

        let note = Label(str: "Applies to every trace the tracer starts from now on.")
        note.halign = .start
        note.add(cssClass: "dim-label")
        note.add(cssClass: "caption")
        widget.append(child: note)

        widget.append(child: scopeEditor.widget)
        scopeEditor.onChange = { [weak self] scope in
            guard let self else { return }
            self.setup.scope = scope
            self.onChange(self.setup)
        }

        widget.append(child: registersToggle.widget)
        registersToggle.onChange = { [weak self] registers in
            guard let self else { return }
            self.setup.registers = registers
            self.onChange(self.setup)
        }

        widget.append(child: syscallArgumentsToggle.widget)
        syscallArgumentsToggle.onChange = { [weak self] syscallArguments in
            guard let self else { return }
            self.setup.syscallArguments = syscallArguments
            self.onChange(self.setup)
        }

        widget.append(child: sampleList.widget)
        sampleList.onChange = { [weak self] samples in
            guard let self else { return }
            self.setup.samples = samples
            self.onChange(self.setup)
        }

        widget.append(child: registerSampleList.widget)
        registerSampleList.onChange = { [weak self] samples in
            guard let self else { return }
            self.setup.registerSamples = samples
            self.onChange(self.setup)
        }

        widget.append(child: patchList.widget)
        patchList.onChange = { [weak self] patches in
            guard let self else { return }
            self.setup.patches = patches
            self.onChange(self.setup)
        }
    }

    func update(setup newSetup: TraceSetup) {
        setup = newSetup
        scopeEditor.update(scope: newSetup.scope)
        registersToggle.update(registers: newSetup.registers)
        syscallArgumentsToggle.update(syscallArguments: newSetup.syscallArguments)
        sampleList.update(samples: newSetup.samples)
        registerSampleList.update(samples: newSetup.registerSamples)
        patchList.update(patches: newSetup.patches)
    }
}

@MainActor
private final class TraceRegistersToggle {
    let widget = Box(orientation: .vertical, spacing: 2)

    var onChange: (TraceRegisterRecording) -> Void = { _ in }

    private let toggle = Switch()

    init(registers: TraceRegisterRecording) {
        widget.marginTop = 8
        toggle.active = registers == .all
        toggle.valign = .center
        toggle.onStateSet { [weak self] _, state in
            MainActor.assumeIsolated {
                self?.onChange(state ? .all : .syscalls)
                return false
            }
        }
        widget.append(child: makeTraceSettingRow("Record register values", toggle))

        let note = Label(str: TraceRegisterRecording.explanation)
        note.halign = .start
        note.xalign = 0
        note.wrap = true
        note.add(cssClass: "dim-label")
        note.add(cssClass: "caption")
        widget.append(child: note)
    }

    func update(registers: TraceRegisterRecording) {
        let recordsAll = registers == .all
        if toggle.active != recordsAll {
            toggle.active = recordsAll
        }
    }
}

@MainActor
private final class TraceSyscallArgumentsToggle {
    let widget = Box(orientation: .vertical, spacing: 2)

    var onChange: (TraceSyscallArguments) -> Void = { _ in }

    private let toggle = Switch()

    init(syscallArguments: TraceSyscallArguments, isAvailable: Bool) {
        widget.marginTop = 8
        toggle.active = syscallArguments == .sampled
        toggle.valign = .center
        toggle.sensitive = isAvailable
        toggle.onStateSet { [weak self] _, state in
            MainActor.assumeIsolated {
                self?.onChange(state ? .sampled : .off)
                return false
            }
        }
        widget.append(child: makeTraceSettingRow("Sample syscall arguments", toggle))

        let note = Label(str: isAvailable ? TraceSyscallArguments.explanation : TraceSyscallArguments.unavailable)
        note.halign = .start
        note.xalign = 0
        note.wrap = true
        note.add(cssClass: "dim-label")
        note.add(cssClass: "caption")
        widget.append(child: note)
    }

    func update(syscallArguments: TraceSyscallArguments) {
        let isSampled = syscallArguments == .sampled
        if toggle.active != isSampled {
            toggle.active = isSampled
        }
    }
}

@MainActor
private final class TraceSampleList {
    let widget = Box(orientation: .vertical, spacing: 6)

    var onChange: ([TraceSample]) -> Void = { _ in }

    private var samples: [TraceSample]
    private let registers: () -> [String]
    private let list = ListBox()
    private let emptyNote = Label(
        str: "Choose Sample Memory Here\u{2026} on an instruction to read memory each time it is about to execute. Running traces take samples as they change.")

    init(samples: [TraceSample], registers: @escaping () -> [String]) {
        self.samples = samples
        self.registers = registers

        widget.marginTop = 8
        let heading = Label(str: "Memory Samples")
        heading.halign = .start
        heading.add(cssClass: "heading")
        widget.append(child: heading)

        emptyNote.halign = .start
        emptyNote.xalign = 0
        emptyNote.wrap = true
        emptyNote.add(cssClass: "dim-label")
        emptyNote.add(cssClass: "caption")
        widget.append(child: emptyNote)

        list.selectionMode = .none
        list.add(cssClass: "boxed-list")
        widget.append(child: list)

        refresh()
    }

    func update(samples newSamples: [TraceSample]) {
        guard newSamples != samples else { return }
        samples = newSamples
        refresh()
    }

    private func commit() {
        refresh()
        onChange(samples)
    }

    private func refresh() {
        while let child = list.firstChild {
            list.remove(child: child)
        }
        emptyNote.visible = samples.isEmpty
        list.visible = !samples.isEmpty
        for sample in samples {
            list.append(child: makeRow(sample))
        }
    }

    private func makeRow(_ sample: TraceSample) -> ListBoxRow {
        let box = Box(orientation: .horizontal, spacing: 8)
        box.marginStart = 10
        box.marginEnd = 6
        box.marginTop = 4
        box.marginBottom = 4

        let text = Box(orientation: .vertical, spacing: 2)
        text.hexpand = true
        let title = Label(str: sample.title)
        title.halign = .start
        title.ellipsize = .end
        text.append(child: title)
        let summary = Label(str: "\(sample.address.displayString) \u{00B7} \(sample.summary)")
        summary.halign = .start
        summary.ellipsize = .middle
        summary.add(cssClass: "dim-label")
        summary.add(cssClass: "caption")
        summary.add(cssClass: "monospace")
        text.append(child: summary)
        box.append(child: text)

        let id = sample.id
        let editButton = Button(iconName: "document-edit-symbolic")
        editButton.add(cssClass: "flat")
        editButton.tooltipText = "Edit"
        editButton.onClicked { [weak self] _ in
            MainActor.assumeIsolated { self?.edit(id) }
        }
        box.append(child: editButton)

        let removeButton = Button(iconName: "list-remove-symbolic")
        removeButton.add(cssClass: "flat")
        removeButton.tooltipText = "Remove"
        removeButton.onClicked { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.samples.removeAll { $0.id == id }
                self.commit()
            }
        }
        box.append(child: removeButton)

        let row = ListBoxRow()
        row.activatable = false
        row.set(child: box)
        return row
    }

    private func edit(_ id: TraceSample.ID) {
        guard let sample = samples.first(where: { $0.id == id }) else { return }
        TraceSampleDialog.present(sample, registers: registers(), confirmation: "_Save", over: widget) { [weak self] edited in
            guard let self, let edited, let position = self.samples.firstIndex(where: { $0.id == edited.id }) else { return }
            self.samples[position] = edited
            self.commit()
        }
    }
}

@MainActor
private final class TraceRegisterSampleList {
    let widget = Box(orientation: .vertical, spacing: 6)

    var onChange: ([TraceRegisterSample]) -> Void = { _ in }

    private var samples: [TraceRegisterSample]
    private let registers: () -> [String]
    private let list = ListBox()
    private let emptyNote = Label(
        str: "Choose Sample Registers Here\u{2026} on an instruction to record registers each time it is about to execute, even in traces that leave register values out. Running traces take samples as they change.")

    init(samples: [TraceRegisterSample], registers: @escaping () -> [String]) {
        self.samples = samples
        self.registers = registers

        widget.marginTop = 8
        let heading = Label(str: "Register Samples")
        heading.halign = .start
        heading.add(cssClass: "heading")
        widget.append(child: heading)

        emptyNote.halign = .start
        emptyNote.xalign = 0
        emptyNote.wrap = true
        emptyNote.add(cssClass: "dim-label")
        emptyNote.add(cssClass: "caption")
        widget.append(child: emptyNote)

        list.selectionMode = .none
        list.add(cssClass: "boxed-list")
        widget.append(child: list)

        refresh()
    }

    func update(samples newSamples: [TraceRegisterSample]) {
        guard newSamples != samples else { return }
        samples = newSamples
        refresh()
    }

    private func commit() {
        refresh()
        onChange(samples)
    }

    private func refresh() {
        while let child = list.firstChild {
            list.remove(child: child)
        }
        emptyNote.visible = samples.isEmpty
        list.visible = !samples.isEmpty
        for sample in samples {
            list.append(child: makeRow(sample))
        }
    }

    private func makeRow(_ sample: TraceRegisterSample) -> ListBoxRow {
        let box = Box(orientation: .horizontal, spacing: 8)
        box.marginStart = 10
        box.marginEnd = 6
        box.marginTop = 4
        box.marginBottom = 4

        let text = Box(orientation: .vertical, spacing: 2)
        text.hexpand = true
        let title = Label(str: sample.title)
        title.halign = .start
        title.ellipsize = .end
        text.append(child: title)
        let summary = Label(str: "\(sample.address.displayString) \u{00B7} \(sample.summary)")
        summary.halign = .start
        summary.ellipsize = .middle
        summary.add(cssClass: "dim-label")
        summary.add(cssClass: "caption")
        summary.add(cssClass: "monospace")
        text.append(child: summary)
        box.append(child: text)

        let id = sample.id
        let editButton = Button(iconName: "document-edit-symbolic")
        editButton.add(cssClass: "flat")
        editButton.tooltipText = "Edit"
        editButton.onClicked { [weak self] _ in
            MainActor.assumeIsolated { self?.edit(id) }
        }
        box.append(child: editButton)

        let removeButton = Button(iconName: "list-remove-symbolic")
        removeButton.add(cssClass: "flat")
        removeButton.tooltipText = "Remove"
        removeButton.onClicked { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.samples.removeAll { $0.id == id }
                self.commit()
            }
        }
        box.append(child: removeButton)

        let row = ListBoxRow()
        row.activatable = false
        row.set(child: box)
        return row
    }

    private func edit(_ id: TraceRegisterSample.ID) {
        guard let sample = samples.first(where: { $0.id == id }) else { return }
        TraceRegisterSampleDialog.present(sample, registers: registers(), confirmation: "_Save", over: widget) { [weak self] edited in
            guard let self, let edited, let position = self.samples.firstIndex(where: { $0.id == edited.id }) else { return }
            self.samples[position] = edited
            self.commit()
        }
    }
}

@MainActor
private final class TracePatchList {
    let widget = Box(orientation: .vertical, spacing: 6)

    var onChange: ([TracePatch]) -> Void = { _ in }

    private var patches: [TracePatch]
    private let site: (AddressAnchor) async -> TracePatchSite
    private let list = ListBox()
    private let emptyNote = Label(
        str: "Choose Patch Instruction\u{2026} on an instruction to change what it does each time it is about to execute. Running traces take patches as they change.")

    init(patches: [TracePatch], site: @escaping (AddressAnchor) async -> TracePatchSite) {
        self.patches = patches
        self.site = site

        widget.marginTop = 8
        let heading = Label(str: "Patches")
        heading.halign = .start
        heading.add(cssClass: "heading")
        widget.append(child: heading)

        emptyNote.halign = .start
        emptyNote.xalign = 0
        emptyNote.wrap = true
        emptyNote.add(cssClass: "dim-label")
        emptyNote.add(cssClass: "caption")
        widget.append(child: emptyNote)

        list.selectionMode = .none
        list.add(cssClass: "boxed-list")
        widget.append(child: list)

        refresh()
    }

    func update(patches newPatches: [TracePatch]) {
        guard newPatches != patches else { return }
        patches = newPatches
        refresh()
    }

    private func commit() {
        refresh()
        onChange(patches)
    }

    private func refresh() {
        while let child = list.firstChild {
            list.remove(child: child)
        }
        emptyNote.visible = patches.isEmpty
        list.visible = !patches.isEmpty
        for patch in patches {
            list.append(child: makeRow(patch))
        }
    }

    private func makeRow(_ patch: TracePatch) -> ListBoxRow {
        let box = Box(orientation: .horizontal, spacing: 8)
        box.marginStart = 10
        box.marginEnd = 6
        box.marginTop = 4
        box.marginBottom = 4

        let text = Box(orientation: .vertical, spacing: 2)
        text.hexpand = true
        let title = Label(str: patch.title)
        title.halign = .start
        title.ellipsize = .end
        text.append(child: title)
        let summary = Label(str: patch.summary)
        summary.halign = .start
        summary.ellipsize = .middle
        summary.add(cssClass: "dim-label")
        summary.add(cssClass: "caption")
        summary.add(cssClass: "monospace")
        text.append(child: summary)
        box.append(child: text)

        let id = patch.id
        let editButton = Button(iconName: "document-edit-symbolic")
        editButton.add(cssClass: "flat")
        editButton.tooltipText = "Edit"
        editButton.onClicked { [weak self] _ in
            MainActor.assumeIsolated { self?.edit(id) }
        }
        box.append(child: editButton)

        let removeButton = Button(iconName: "list-remove-symbolic")
        removeButton.add(cssClass: "flat")
        removeButton.tooltipText = "Remove"
        removeButton.onClicked { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.patches.removeAll { $0.id == id }
                self.commit()
            }
        }
        box.append(child: removeButton)

        let row = ListBoxRow()
        row.activatable = false
        row.set(child: box)
        return row
    }

    private func edit(_ id: TracePatch.ID) {
        guard let patch = patches.first(where: { $0.id == id }) else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let site = await self.site(patch.target.anchor)
            TracePatchDialog.present(patch, at: site, confirmation: "_Save", over: self.widget) { [weak self] edited in
                guard let self, let edited, let position = self.patches.firstIndex(where: { $0.id == edited.id }) else { return }
                self.patches[position] = edited
                self.commit()
            }
        }
    }
}

@MainActor
private final class TraceScopeEditor {
    let widget: Box

    var onChange: (TraceScope) -> Void = { _ in }

    private var scope: TraceScope
    private let modules: () -> [ProcessModule]

    private let selectionToggles = Adw.ToggleGroup()
    private let filteredSection = Box(orientation: .vertical, spacing: 8)
    private let targetList = ListBox()
    private let executionToggles = Adw.ToggleGroup()
    private let executionExplanation = Label(str: "")
    private let modulePicker: ModulePicker
    private let rangeForm: RangeForm

    init(scope: TraceScope, modules: @escaping () -> [ProcessModule]) {
        self.scope = scope
        self.modules = modules

        widget = Box(orientation: .vertical, spacing: 8)

        for selection in TraceScopeSelection.allCases {
            let toggle = Adw.Toggle()
            toggle.name = selection.rawValue
            toggle.label = selection.title
            selectionToggles.add(toggle: toggle)
        }
        selectionToggles.activeName = scope.selection.rawValue
        widget.append(child: makeTraceSettingRow("Scope", selectionToggles))

        targetList.selectionMode = .none
        targetList.add(cssClass: "boxed-list")
        filteredSection.append(child: targetList)

        modulePicker = ModulePicker(modules: modules)
        rangeForm = RangeForm(modules: modules)
        let addRow = Box(orientation: .horizontal, spacing: 6)
        addRow.halign = .start
        addRow.append(child: modulePicker.button)
        addRow.append(child: rangeForm.button)
        filteredSection.append(child: addRow)

        for execution in TraceScopeExecution.allCases {
            let toggle = Adw.Toggle()
            toggle.name = execution.rawValue
            toggle.label = execution.title
            executionToggles.add(toggle: toggle)
        }
        executionToggles.activeName = scope.execution.rawValue
        filteredSection.append(child: makeTraceSettingRow("Code out of scope", executionToggles))

        executionExplanation.halign = .start
        executionExplanation.xalign = 0
        executionExplanation.wrap = true
        executionExplanation.add(cssClass: "dim-label")
        executionExplanation.add(cssClass: "caption")
        filteredSection.append(child: executionExplanation)
        widget.append(child: filteredSection)

        selectionToggles.onNotifyActiveName { [weak self] toggles, _ in
            MainActor.assumeIsolated {
                guard let self, let selection = TraceScopeSelection(rawValue: toggles.activeName), selection != self.scope.selection else {
                    return
                }
                self.scope.selection = selection
                self.commit()
            }
        }
        executionToggles.onNotifyActiveName { [weak self] toggles, _ in
            MainActor.assumeIsolated {
                guard let self, let execution = TraceScopeExecution(rawValue: toggles.activeName), execution != self.scope.execution else {
                    return
                }
                self.scope.execution = execution
                self.commit()
            }
        }
        modulePicker.isChosen = { [weak self] name in
            self?.scope.targets.contains(.module(name: name)) ?? false
        }
        modulePicker.onPick = { [weak self] name in
            self?.add(.module(name: name))
        }
        rangeForm.onAdd = { [weak self] target in
            self?.add(target)
        }

        refresh()
    }

    func update(scope newScope: TraceScope) {
        guard newScope != scope else { return }
        scope = newScope
        selectionToggles.activeName = scope.selection.rawValue
        executionToggles.activeName = scope.execution.rawValue
        refresh()
    }

    private func add(_ target: TraceScopeTarget) {
        guard !scope.targets.contains(target) else { return }
        scope.targets.append(target)
        commit()
    }

    private func remove(at index: Int) {
        scope.targets.remove(at: index)
        commit()
    }

    private func commit() {
        refresh()
        onChange(scope)
    }

    private func refresh() {
        filteredSection.visible = scope.selection != .everything
        executionExplanation.label = scope.execution.explanation

        while let child = targetList.firstChild {
            targetList.remove(child: child)
        }
        targetList.visible = !scope.targets.isEmpty
        for (index, target) in scope.targets.enumerated() {
            targetList.append(child: makeTargetRow(target, at: index))
        }
    }

    private func makeTargetRow(_ target: TraceScopeTarget, at index: Int) -> ListBoxRow {
        let box = Box(orientation: .horizontal, spacing: 8)
        box.marginStart = 10
        box.marginEnd = 6
        box.marginTop = 4
        box.marginBottom = 4

        let title = Label(str: target.title)
        title.halign = .start
        title.hexpand = true
        title.ellipsize = .middle
        if !target.isModule {
            title.add(cssClass: "monospace")
        }
        box.append(child: title)

        let removeButton = Button(iconName: "list-remove-symbolic")
        removeButton.add(cssClass: "flat")
        removeButton.tooltipText = "Remove"
        removeButton.onClicked { [weak self] _ in
            MainActor.assumeIsolated { self?.remove(at: index) }
        }
        box.append(child: removeButton)

        let row = ListBoxRow()
        row.activatable = false
        row.set(child: box)
        return row
    }
}

@MainActor
private final class ModulePicker {
    let button = MenuButton()

    var isChosen: (String) -> Bool = { _ in false }
    var onPick: (String) -> Void = { _ in }

    private let modules: () -> [ProcessModule]
    private let search = SearchEntry()
    private let list = ListBox()
    private let emptyLabel = Label(str: "")
    private var shown: [ProcessModule] = []

    init(modules: @escaping () -> [ProcessModule]) {
        self.modules = modules

        button.label = "Add Module\u{2026}"

        let column = Box(orientation: .vertical, spacing: 8)
        column.marginStart = 8
        column.marginEnd = 8
        column.marginTop = 8
        column.marginBottom = 8
        search.placeholderText = "Search modules"
        column.append(child: search)

        list.selectionMode = .none
        list.add(cssClass: "boxed-list")
        let scroll = ScrolledWindow()
        scroll.setSizeRequest(width: 360, height: 320)
        scroll.set(child: list)
        column.append(child: scroll)

        emptyLabel.add(cssClass: "dim-label")
        emptyLabel.add(cssClass: "caption")
        column.append(child: emptyLabel)

        let popover = Popover()
        popover.autohide = true
        popover.set(child: column)
        button.set(popover: popover)

        popover.onShow { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.search.text = ""
                self.rebuild()
                _ = self.search.grabFocus()
            }
        }
        search.onSearchChanged { [weak self] _ in
            MainActor.assumeIsolated { self?.rebuild() }
        }
        list.onRowActivated { [weak self] _, row in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.onPick(self.shown[Int(row.index)].name)
                self.button.popdown()
            }
        }
    }

    private func rebuild() {
        while let child = list.firstChild {
            list.remove(child: child)
        }
        let all = modules()
        let query = search.text.trimmingCharacters(in: .whitespaces)
        shown = all.sortedByOrigin().filter { module in
            !isChosen(module.name) && (query.isEmpty || module.name.localizedCaseInsensitiveContains(query))
        }
        for module in shown {
            let title = Label(str: module.name)
            title.halign = .start
            title.ellipsize = .middle
            title.marginStart = 10
            title.marginEnd = 10
            title.marginTop = 6
            title.marginBottom = 6
            title.tooltipText = module.path
            let row = ListBoxRow()
            row.activatable = true
            row.set(child: title)
            list.append(child: row)
        }
        list.visible = !shown.isEmpty
        emptyLabel.visible = shown.isEmpty
        emptyLabel.label = all.isEmpty ? "Attach to the process to list its modules." : "No module matches."
    }
}

@MainActor
private final class RangeForm {
    let button = MenuButton()

    var onAdd: (TraceScopeTarget) -> Void = { _ in }

    private let modules: () -> [ProcessModule]
    private let startEntry = Entry()
    private let sizeEntry = Entry()
    private let addButton = Button(label: "Add")

    init(modules: @escaping () -> [ProcessModule]) {
        self.modules = modules

        button.label = "Add Range\u{2026}"

        startEntry.placeholderText = "0x1000 or module+0x1000"
        startEntry.widthChars = 28
        sizeEntry.placeholderText = "0x100"
        sizeEntry.widthChars = 28
        addButton.add(cssClass: "suggested-action")
        addButton.halign = .end
        addButton.sensitive = false

        let column = Box(orientation: .vertical, spacing: 8)
        column.marginStart = 10
        column.marginEnd = 10
        column.marginTop = 10
        column.marginBottom = 10
        column.append(child: makeTraceSettingRow("Start", startEntry))
        column.append(child: makeTraceSettingRow("Size", sizeEntry))
        column.append(child: addButton)

        let popover = Popover()
        popover.autohide = true
        popover.set(child: column)
        button.set(popover: popover)

        popover.onShow { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.startEntry.text = ""
                self.sizeEntry.text = ""
                _ = self.startEntry.grabFocus()
            }
        }
        for entry in [startEntry, sizeEntry] {
            entry.onChanged { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.addButton.sensitive = self.target != nil
                }
            }
            entry.onActivate { [weak self] _ in
                MainActor.assumeIsolated { self?.addTarget() }
            }
        }
        addButton.onClicked { [weak self] _ in
            MainActor.assumeIsolated { self?.addTarget() }
        }
    }

    private func addTarget() {
        guard let target else { return }
        onAdd(target)
        button.popdown()
    }

    private var target: TraceScopeTarget? {
        TraceScopeTarget.range(startingAt: startEntry.text, size: sizeEntry.text, modules: modules())
    }
}
