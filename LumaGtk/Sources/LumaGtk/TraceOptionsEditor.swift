import Adw
import Gtk
import LumaCore

@MainActor
final class TraceScopeEditor {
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
        selectionToggles.activeName = newScope.selection.rawValue
        executionToggles.activeName = newScope.execution.rawValue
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
final class TraceRegistersToggle {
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
        widget.append(child: makeTraceNote(TraceRegisterRecording.explanation))
    }

    func update(registers: TraceRegisterRecording) {
        let active = registers == .all
        if toggle.active != active {
            toggle.active = active
        }
    }
}

@MainActor
final class TraceSyscallArgumentsToggle {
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
        widget.append(child: makeTraceNote(isAvailable ? TraceSyscallArguments.explanation : TraceSyscallArguments.unavailable))
    }

    func update(syscallArguments: TraceSyscallArguments) {
        let active = syscallArguments == .sampled
        if toggle.active != active {
            toggle.active = active
        }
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
