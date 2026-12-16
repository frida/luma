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
    private let bufferLimits: TraceBufferLimits
    private let threadCoverageChoice: TraceThreadCoverageChoice
    private let moduleLoadField: TraceFromModuleLoadField
    private let codeCacheToggle: TraceCodeCacheToggle
    private let sampleList: TraceSampleList
    private let registerSampleList: TraceRegisterSampleList
    private let patchList: TracePatchList

    init(
        setup: TraceSetup, modules: @escaping () -> [ProcessModule], syscallsAvailable: Bool, registers: @escaping () -> [String],
        sampleableRegisters: @escaping () -> [String], patchSite: @escaping (AddressAnchor) async -> TracePatchSite,
        onChange: @escaping (TraceSetup) -> Void
    ) {
        self.setup = setup
        self.onChange = onChange
        scopeEditor = TraceScopeEditor(scope: setup.scope, modules: modules)
        registersToggle = TraceRegistersToggle(registers: setup.registers)
        syscallArgumentsToggle = TraceSyscallArgumentsToggle(syscallArguments: setup.syscallArguments, isAvailable: syscallsAvailable)
        bufferLimits = TraceBufferLimits(buffer: setup.threadBuffer)
        threadCoverageChoice = TraceThreadCoverageChoice(coverage: setup.threadCoverage)
        moduleLoadField = TraceFromModuleLoadField(module: setup.tracesFromModuleLoad)
        codeCacheToggle = TraceCodeCacheToggle(codeCache: setup.codeCache)
        sampleList = TraceSampleList(samples: setup.samples, registers: registers)
        registerSampleList = TraceRegisterSampleList(samples: setup.registerSamples, registers: sampleableRegisters)
        patchList = TracePatchList(patches: setup.patches, site: patchSite)

        widget = Box(orientation: .vertical, spacing: 24)

        let instructionTraces = TraceGroup(
            title: "Instruction Traces",
            description: "What a thread trace records, and a hook that traces its calls. Applies to every trace started from now on.")
        let threadTraces = TraceGroup(title: "Thread Traces", description: "Each thread trace is drained from a buffer of its own, of this size.")
        let samplesAndPatches = TraceGroup(
            title: "Samples & Patches", description: "Apply to running traces as they change, and to every trace started from now on.")

        instructionTraces.append(child: scopeEditor.widget)
        scopeEditor.onChange = { [weak self] scope in
            guard let self else { return }
            self.setup.scope = scope
            self.onChange(self.setup)
        }

        instructionTraces.append(child: registersToggle.widget)
        registersToggle.onChange = { [weak self] registers in
            guard let self else { return }
            self.setup.registers = registers
            self.onChange(self.setup)
        }

        instructionTraces.append(child: syscallArgumentsToggle.widget)
        syscallArgumentsToggle.onChange = { [weak self] syscallArguments in
            guard let self else { return }
            self.setup.syscallArguments = syscallArguments
            self.onChange(self.setup)
        }

        instructionTraces.append(child: codeCacheToggle.widget)
        codeCacheToggle.onChange = { [weak self] codeCache in
            guard let self else { return }
            self.setup.codeCache = codeCache
            self.onChange(self.setup)
        }

        threadTraces.append(child: threadCoverageChoice.widget)
        threadCoverageChoice.onChange = { [weak self] coverage in
            guard let self else { return }
            self.setup.threadCoverage = coverage
            self.onChange(self.setup)
        }

        threadTraces.append(child: moduleLoadField.widget)
        moduleLoadField.onChange = { [weak self] module in
            guard let self else { return }
            self.setup.tracesFromModuleLoad = module
            self.onChange(self.setup)
        }

        threadTraces.append(child: bufferLimits.widget)
        bufferLimits.onChange = { [weak self] buffer in
            guard let self else { return }
            self.setup.threadBuffer = buffer
            self.onChange(self.setup)
        }

        samplesAndPatches.append(child: sampleList.widget)
        sampleList.onChange = { [weak self] samples in
            guard let self else { return }
            self.setup.samples = samples
            self.onChange(self.setup)
        }

        samplesAndPatches.append(child: registerSampleList.widget)
        registerSampleList.onChange = { [weak self] samples in
            guard let self else { return }
            self.setup.registerSamples = samples
            self.onChange(self.setup)
        }

        samplesAndPatches.append(child: patchList.widget)
        patchList.onChange = { [weak self] patches in
            guard let self else { return }
            self.setup.patches = patches
            self.onChange(self.setup)
        }

        for group in [instructionTraces, threadTraces, samplesAndPatches] {
            widget.append(child: group.widget)
        }
    }

    func update(setup newSetup: TraceSetup) {
        setup = newSetup
        scopeEditor.update(scope: newSetup.scope)
        registersToggle.update(registers: newSetup.registers)
        syscallArgumentsToggle.update(syscallArguments: newSetup.syscallArguments)
        bufferLimits.update(buffer: newSetup.threadBuffer)
        threadCoverageChoice.update(coverage: newSetup.threadCoverage)
        moduleLoadField.update(module: newSetup.tracesFromModuleLoad)
        codeCacheToggle.update(codeCache: newSetup.codeCache)
        sampleList.update(samples: newSetup.samples)
        registerSampleList.update(samples: newSetup.registerSamples)
        patchList.update(patches: newSetup.patches)
    }
}

@MainActor
private final class TraceGroup {
    let widget = Adw.PreferencesGroup()

    private let controls = Box(orientation: .vertical, spacing: 12)

    init(title: String, description: String) {
        widget.title = title
        widget.description = description
        widget.add(child: controls)
    }

    func append(child: WidgetProtocol) {
        controls.append(child: child)
    }
}

@MainActor
private final class TraceThreadCoverageChoice {
    let widget = Box(orientation: .vertical, spacing: 2)

    var onChange: (TraceThreadCoverage) -> Void = { _ in }

    private let dropdown: DropDown
    private let note: Label

    init(coverage: TraceThreadCoverage) {
        widget.marginTop = 8
        note = makeTraceNote(coverage.explanation)
        dropdown = DropDown.listing(TraceThreadCoverage.allCases.map(\.title))
        dropdown.selected = TraceThreadCoverage.allCases.firstIndex(of: coverage) ?? 0
        dropdown.valign = .center
        dropdown.onNotifySelected { [weak self] dropdown, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let coverage = TraceThreadCoverage.allCases[Int(dropdown.selected)]
                self.note.label = coverage.explanation
                self.onChange(coverage)
            }
        }
        widget.append(child: makeTraceSettingRow("Threads to trace", dropdown))
        widget.append(child: note)
    }

    func update(coverage: TraceThreadCoverage) {
        guard let index = TraceThreadCoverage.allCases.firstIndex(of: coverage), Int(dropdown.selected) != index else { return }
        dropdown.selected = index
    }
}

@MainActor
private final class TraceFromModuleLoadField {
    let widget = Box(orientation: .vertical, spacing: 2)

    var onChange: (String?) -> Void = { _ in }

    private let entry = Entry()

    init(module: String?) {
        widget.marginTop = 8
        entry.placeholderText = "Trace from the load of module\u{2026}"
        entry.text = module ?? ""
        entry.onChanged { [weak self] entry in
            MainActor.assumeIsolated {
                self?.onChange(Self.module(named: entry.text))
            }
        }
        widget.append(child: entry)
        widget.append(
            child: makeTraceNote(
                "Arms a thread trace the moment the named module loads, before its initializers run, so a module that inspects the process from a static initializer at launch is caught."
            ))
    }

    func update(module: String?) {
        guard Self.module(named: entry.text) != module else { return }
        entry.text = module ?? ""
    }

    private static func module(named text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

@MainActor
private final class TraceCodeCacheToggle {
    let widget = Box(orientation: .vertical, spacing: 2)

    var onChange: (TraceCodeCache) -> Void = { _ in }

    private let toggle = Switch()

    init(codeCache: TraceCodeCache) {
        widget.marginTop = 8
        toggle.active = codeCache == .onDisk
        toggle.valign = .center
        toggle.onStateSet { [weak self] _, state in
            MainActor.assumeIsolated {
                self?.onChange(state ? .onDisk : .off)
                return false
            }
        }
        widget.append(child: makeTraceSettingRow("Cache compiled code on disk", toggle))
        widget.append(child: makeTraceNote(TraceCodeCache.explanation))
    }

    func update(codeCache: TraceCodeCache) {
        let active = codeCache == .onDisk
        if toggle.active != active {
            toggle.active = active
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
