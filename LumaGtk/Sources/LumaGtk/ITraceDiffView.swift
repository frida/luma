import Adw
import Foundation
import Gtk
import LumaCore

@MainActor
final class ITraceDiffView {
    struct Side: Sendable {
        let trace: ITrace
        let reader: ITraceReader
        var call: Int
    }

    let widget: Box

    private var left: Side
    private var right: Side?
    private var entryScope = EntryScope.inclusive
    private let leftHeader: SideHeader
    private let rightHeader: SideHeader
    private let scopeToggles = Adw.ToggleGroup()
    private let bodyContainer: Box
    private let divergenceLabel: Label
    private let coverageLabel: Label
    private var rows: [DiffRow] = []
    private var diffTask: Task<Void, Never>?

    private nonisolated static let blockLimit = 10_000
    private static let indentStep = 12
    private static let indentLimit = 24

    private enum EntryScope: String, CaseIterable {
        case inclusive
        case own

        var title: String {
            switch self {
            case .inclusive: "Including callees"
            case .own: "Own entries"
            }
        }
    }

    enum Counterpart {
        case call(Int)
        case trace(ITrace)
    }

    private enum SideRole {
        case left
        case right
    }

    init(left: Side, right counterpart: Counterpart, engine: Engine) {
        self.left = left

        widget = Box(orientation: .vertical, spacing: 0)
        widget.hexpand = true
        widget.vexpand = true
        widget.marginStart = 16
        widget.marginEnd = 16
        widget.marginTop = 12
        widget.marginBottom = 12

        let headerRow = Box(orientation: .horizontal, spacing: 8)
        headerRow.hexpand = true
        let titleLabel = Label(str: "Diff: \(left.trace.displayName) vs \(counterpart.trace(comparedWith: left).displayName)")
        titleLabel.halign = .start
        titleLabel.hexpand = true
        titleLabel.add(cssClass: "title-3")
        headerRow.append(child: titleLabel)
        for scope in EntryScope.allCases {
            let toggle = Adw.Toggle()
            toggle.name = scope.rawValue
            toggle.label = scope.title
            scopeToggles.add(toggle: toggle)
        }
        scopeToggles.activeName = entryScope.rawValue
        scopeToggles.valign = .center
        headerRow.append(child: scopeToggles)
        widget.append(child: headerRow)

        leftHeader = SideHeader(role: "Left")
        leftHeader.widget.marginTop = 8
        widget.append(child: leftHeader.widget)
        rightHeader = SideHeader(role: "Right")
        widget.append(child: rightHeader.widget)

        coverageLabel = Label(str: "")
        coverageLabel.halign = .start
        coverageLabel.wrap = true
        coverageLabel.marginTop = 4
        coverageLabel.add(cssClass: "warning")
        coverageLabel.visible = false
        widget.append(child: coverageLabel)

        divergenceLabel = Label(str: "")
        divergenceLabel.halign = .start
        divergenceLabel.marginTop = 4
        divergenceLabel.add(cssClass: "dim-label")
        divergenceLabel.add(cssClass: "caption")
        divergenceLabel.visible = false
        widget.append(child: divergenceLabel)

        bodyContainer = Box(orientation: .vertical, spacing: 0)
        bodyContainer.hexpand = true
        bodyContainer.vexpand = true
        bodyContainer.marginTop = 8
        widget.append(child: bodyContainer)

        leftHeader.onStep = { [weak self] direction in
            self?.step(.left, direction)
        }
        rightHeader.onStep = { [weak self] direction in
            self?.step(.right, direction)
        }
        scopeToggles.onNotifyActiveName { [weak self] toggles, _ in
            MainActor.assumeIsolated {
                self?.entryScope = EntryScope(rawValue: toggles.activeName)!
                self?.compare()
            }
        }

        leftHeader.show(left)
        switch counterpart {
        case .call(let position):
            adopt(Side(trace: left.trace, reader: left.reader, call: position))
        case .trace(let right):
            open(right, comparedWith: left, engine: engine)
        }
    }

    private func open(_ right: ITrace, comparedWith left: Side, engine: Engine) {
        let loadingLabel = showLoading("Opening \(right.displayName)\u{2026}")
        Task { @MainActor [weak self] in
            do {
                let rightReader = try await engine.openTrace(right) { loadingLabel.setText(str: Self.describe($0, of: right)) }
                let rightCall = await Self.counterpart(of: left, in: rightReader)
                self?.adopt(Side(trace: right, reader: rightReader, call: rightCall))
            } catch {
                self?.showFailure(error)
            }
        }
    }

    private func adopt(_ side: Side) {
        right = side
        rightHeader.show(side)
        compare()
    }

    private func step(_ role: SideRole, _ direction: InvocationDirection) {
        guard let current = side(role) else { return }
        let from = direction == .forward ? current.call + 1 : current.call - 1
        Task { @MainActor [weak self] in
            let name = current.reader.functionCalls[current.call].functionName
            guard let next = await Self.invocation(of: name, in: current.reader.functionCalls, from: from, toward: direction),
                let self
            else { return }
            switch role {
            case .left:
                self.left.call = next
                self.leftHeader.show(self.left)
            case .right:
                self.right!.call = next
                self.rightHeader.show(self.right!)
            }
            self.compare()
        }
    }

    private func side(_ role: SideRole) -> Side? {
        switch role {
        case .left: left
        case .right: right
        }
    }

    private func compare() {
        guard let right else { return }
        diffTask?.cancel()
        let left = left
        let scope = entryScope
        showLoading("Comparing\u{2026}")
        diffTask = Task { @MainActor [weak self] in
            let diff = await Self.diff(left, right, scope: scope)
            guard !Task.isCancelled else { return }
            self?.show(diff)
        }
    }

    @discardableResult
    private func showLoading(_ text: String) -> Label {
        clearBody()
        let loading = Box(orientation: .horizontal, spacing: 8)
        loading.halign = .center
        loading.marginTop = 24
        loading.append(child: Adw.Spinner())
        let label = Label(str: text)
        loading.append(child: label)
        bodyContainer.append(child: loading)
        return label
    }

    private static func describe(_ progress: Engine.TraceOpeningProgress, of trace: ITrace) -> String {
        switch progress {
        case .downloading(let received, let total):
            "Downloading \(trace.displayName): \(percentage(received, of: total))"
        case .indexing(let scanned, let total):
            "Indexing \(trace.displayName): \(percentage(scanned, of: total))"
        }
    }

    private static func percentage(_ done: Int, of total: Int) -> String {
        "\(total > 0 ? done * 100 / total : 0)%"
    }

    private func showFailure(_ error: Error) {
        clearBody()
        let errorLabel = Label(str: "Failed to open traces: \(error)")
        errorLabel.halign = .start
        errorLabel.wrap = true
        errorLabel.add(cssClass: "error")
        bodyContainer.append(child: errorLabel)
    }

    private func show(_ diff: TraceDiff) {
        clearBody()

        switch diff.coverage {
        case .whole:
            coverageLabel.visible = false
        case .firstBlocks(let leftCount, let rightCount):
            coverageLabel.setText(
                str: "Only the first \(Self.blockLimit.formatted()) blocks of each call are compared: "
                    + "the left one has \(leftCount.formatted()) and the right one \(rightCount.formatted()).")
            coverageLabel.visible = true
        }

        guard let firstDivergence = diff.firstDivergence else {
            divergenceLabel.visible = false
            let empty = Label(str: "The calls are identical.")
            empty.halign = .center
            empty.add(cssClass: "dim-label")
            bodyContainer.append(child: empty)
            return
        }
        divergenceLabel.label = "First divergence at row \(firstDivergence)"
        divergenceLabel.visible = true

        rows = diff.rows
        let list = makeRowList()
        let scroll = ScrolledWindow()
        scroll.hexpand = true
        scroll.vexpand = true
        scroll.setPolicy(hscrollbarPolicy: .never, vscrollbarPolicy: .automatic)
        scroll.set(child: list)
        bodyContainer.append(child: scroll)

        list.scrollTo(pos: firstDivergence, flags: .none)
    }

    private func clearBody() {
        while let child = bodyContainer.firstChild {
            bodyContainer.remove(child: child)
        }
    }

    private func makeRowList() -> ListView {
        let model = StringList(strings: nil)
        "".withCString { blank in
            let items = [UnsafePointer<CChar>?](repeating: blank, count: rows.count) + [nil]
            items.withUnsafeBufferPointer {
                model.splice(position: 0, nRemovals: 0, additions: $0.baseAddress)
            }
        }
        let factory = SignalListItemFactory()
        factory.onBind { [weak self] _, object in
            MainActor.assumeIsolated {
                guard let self else { return }
                let item = ListItemRef(raw: object.ptr)
                item.set(child: Self.makeRowWidget(self.rows[Int(item.position)], index: Int(item.position)))
            }
        }
        return ListView(model: NoSelection(model: model), factory: factory)
    }

    private static func makeRowWidget(_ row: DiffRow, index: Int) -> Box {
        let rowBox = Box(orientation: .horizontal, spacing: 8)
        rowBox.add(cssClass: row.cssClass)
        rowBox.marginStart = 4
        rowBox.marginEnd = 4

        let indexLabel = Label(str: String(format: "%4d", index))
        indexLabel.add(cssClass: "monospace")
        indexLabel.add(cssClass: "caption")
        indexLabel.add(cssClass: "dim-label")
        rowBox.append(child: indexLabel)

        let indicator = Label(str: row.indicator)
        indicator.add(cssClass: "monospace")
        indicator.add(cssClass: "caption")
        if let indicatorCssClass = row.indicatorCssClass {
            indicator.add(cssClass: indicatorCssClass)
        }
        indicator.setSizeRequest(width: 12, height: -1)
        rowBox.append(child: indicator)

        let name = Label(str: row.blockName.compactSymbolName)
        name.halign = .start
        name.hexpand = true
        name.xalign = 0
        name.ellipsize = .middle
        name.tooltipText = row.blockName
        name.add(cssClass: "monospace")
        name.add(cssClass: "caption")
        name.add(cssClass: "luma-diff-block-name")
        name.marginStart = min(row.depth, indentLimit) * indentStep
        rowBox.append(child: name)

        for diff in row.registerDiffs.prefix(3) {
            rowBox.append(child: makeRegisterDiffWidget(diff))
        }

        if row.registerDiffs.count > 3 {
            let overflow = Label(str: "+\(row.registerDiffs.count - 3)")
            overflow.add(cssClass: "monospace")
            overflow.add(cssClass: "caption")
            overflow.add(cssClass: "dim-label")
            rowBox.append(child: overflow)
        }

        return rowBox
    }

    private static func makeRegisterDiffWidget(_ diff: RegisterDiff) -> Box {
        let diffBox = Box(orientation: .horizontal, spacing: 2)
        let regName = Label(str: diff.registerName)
        regName.add(cssClass: "monospace")
        regName.add(cssClass: "caption")
        regName.add(cssClass: "dim-label")
        diffBox.append(child: regName)

        if let lv = diff.leftValue {
            let lbl = Label(str: String(format: "0x%llx", lv))
            lbl.add(cssClass: "monospace")
            lbl.add(cssClass: "caption")
            lbl.add(cssClass: "luma-diff-val-left")
            diffBox.append(child: lbl)
        }

        let arrow = Label(str: "\u{2192}")
        arrow.add(cssClass: "caption")
        arrow.add(cssClass: "dim-label")
        diffBox.append(child: arrow)

        if let rv = diff.rightValue {
            let lbl = Label(str: String(format: "0x%llx", rv))
            lbl.add(cssClass: "monospace")
            lbl.add(cssClass: "caption")
            lbl.add(cssClass: "luma-diff-val-right")
            diffBox.append(child: lbl)
        }

        return diffBox
    }

    // MARK: - Diff computation

    private enum DiffCoverage {
        case whole
        case firstBlocks(leftCount: Int, rightCount: Int)
    }

    private struct TraceDiff: Sendable {
        let rows: [DiffRow]
        let firstDivergence: Int?
        let coverage: DiffCoverage
    }

    private struct RegisterDiff: Sendable {
        let registerName: String
        let leftValue: UInt64?
        let rightValue: UInt64?
    }

    private struct DiffRow: Sendable {
        let indicator: String
        let indicatorCssClass: String?
        let blockName: String
        let depth: Int
        let registerDiffs: [RegisterDiff]
        let cssClass: String
    }

    private struct CallEntries: Sendable {
        let entries: [TraceEntry]
        let depths: [Int]
        let total: Int
    }

    private enum Alignment {
        case same(Int, Int)
        case removed(Int)
        case added(Int)
    }

    @concurrent
    private nonisolated static func counterpart(of left: Side, in reader: ITraceReader) async -> Int {
        let name = left.reader.functionCalls[left.call].functionName
        return firstInvocation(of: name, in: reader.functionCalls, from: 0, toward: .forward) ?? 0
    }

    @concurrent
    private nonisolated static func invocation(
        of name: String, in calls: TraceFunctionCalls, from start: Int, toward direction: InvocationDirection
    ) async -> Int? {
        firstInvocation(of: name, in: calls, from: start, toward: direction)
    }

    private nonisolated static func firstInvocation(
        of name: String, in calls: TraceFunctionCalls, from start: Int, toward direction: InvocationDirection
    ) -> Int? {
        let positions =
            switch direction {
            case .forward: stride(from: start, to: calls.count, by: 1)
            case .backward: stride(from: start, to: -1, by: -1)
            }
        var verdicts: [Int: Bool] = [:]
        return positions.first { position in
            let nameID = calls.functionNameID(ofCallAt: position)
            if let verdict = verdicts[nameID] {
                return verdict
            }
            let verdict = calls.functionName(forID: nameID) == name
            verdicts[nameID] = verdict
            return verdict
        }
    }

    @concurrent
    private nonisolated static func diff(_ leftSide: Side, _ rightSide: Side, scope: EntryScope) async -> TraceDiff {
        let left = entries(of: leftSide, scope: scope)
        let right = entries(of: rightSide, scope: scope)
        let coverage: DiffCoverage =
            left.total <= blockLimit && right.total <= blockLimit ? .whole : .firstBlocks(leftCount: left.total, rightCount: right.total)

        var rows: [DiffRow] = []
        var firstDivergence: Int?
        for step in align(left.entries.map(\.blockAddress), right.entries.map(\.blockAddress)) {
            let row: DiffRow
            let diverges: Bool
            switch step {
            case .same(let li, let ri):
                let regDiffs = compareRegisters(left.entries[li], right.entries[ri])
                row = DiffRow(
                    indicator: " ",
                    indicatorCssClass: nil,
                    blockName: left.entries[li].blockName,
                    depth: left.depths[li],
                    registerDiffs: regDiffs,
                    cssClass: regDiffs.isEmpty ? "luma-diff-same" : "luma-diff-changed"
                )
                diverges = !regDiffs.isEmpty
            case .removed(let li):
                row = DiffRow(
                    indicator: "\u{2212}",
                    indicatorCssClass: "luma-diff-indicator-removed",
                    blockName: left.entries[li].blockName,
                    depth: left.depths[li],
                    registerDiffs: [],
                    cssClass: "luma-diff-removed"
                )
                diverges = true
            case .added(let ri):
                row = DiffRow(
                    indicator: "+",
                    indicatorCssClass: "luma-diff-indicator-added",
                    blockName: right.entries[ri].blockName,
                    depth: right.depths[ri],
                    registerDiffs: [],
                    cssClass: "luma-diff-added"
                )
                diverges = true
            }
            if firstDivergence == nil, diverges {
                firstDivergence = rows.count
            }
            rows.append(row)
        }
        return TraceDiff(rows: rows, firstDivergence: firstDivergence, coverage: coverage)
    }

    private nonisolated static func entries(of side: Side, scope: EntryScope) -> CallEntries {
        let calls = side.reader.functionCalls
        switch scope {
        case .inclusive:
            let range = calls[side.call].entryRange
            let compared = range.lowerBound..<min(range.upperBound, range.lowerBound + blockLimit)
            let callDepth = calls.depth(ofCallAt: side.call)
            let depths = compared.map { calls.depth(ofCallAt: side.reader.callIndex(containing: $0)!) - callDepth }
            return CallEntries(entries: side.reader.entries(in: compared), depths: depths, total: range.count)
        case .own:
            let ranges = calls.ownEntryRanges(ofCallAt: side.call)
            var entries: [TraceEntry] = []
            for range in ranges where entries.count < blockLimit {
                entries += side.reader.entries(in: range.lowerBound..<min(range.upperBound, range.lowerBound + blockLimit - entries.count))
            }
            return CallEntries(
                entries: entries, depths: Array(repeating: 0, count: entries.count), total: ranges.reduce(0) { $0 + $1.count })
        }
    }

    private nonisolated static func align(_ a: [UInt64], _ b: [UInt64]) -> [Alignment] {
        var prefix = 0
        while prefix < a.count, prefix < b.count, a[prefix] == b[prefix] {
            prefix += 1
        }
        var suffix = 0
        while suffix < a.count - prefix, suffix < b.count - prefix, a[a.count - 1 - suffix] == b[b.count - 1 - suffix] {
            suffix += 1
        }
        let middle = alignByLongestCommonSubsequence(
            Array(a[prefix..<(a.count - suffix)]), Array(b[prefix..<(b.count - suffix)]), offset: prefix)
        let leading = (0..<prefix).map { Alignment.same($0, $0) }
        let trailing = (0..<suffix).map { Alignment.same(a.count - suffix + $0, b.count - suffix + $0) }
        return leading + middle + trailing
    }

    private nonisolated static func alignByLongestCommonSubsequence(_ a: [UInt64], _ b: [UInt64], offset: Int) -> [Alignment] {
        let moves = LCSMoves(a, b)
        var i = a.count
        var j = b.count
        var steps: [Alignment] = []
        while i > 0, j > 0 {
            switch moves[i - 1, j - 1] {
            case .diagonal:
                steps.append(.same(offset + i - 1, offset + j - 1))
                i -= 1
                j -= 1
            case .up:
                steps.append(.removed(offset + i - 1))
                i -= 1
            case .left:
                steps.append(.added(offset + j - 1))
                j -= 1
            }
        }
        while j > 0 {
            steps.append(.added(offset + j - 1))
            j -= 1
        }
        while i > 0 {
            steps.append(.removed(offset + i - 1))
            i -= 1
        }
        return steps.reversed()
    }

    private nonisolated static func compareRegisters(
        _ a: TraceEntry, _ b: TraceEntry
    ) -> [RegisterDiff] {
        var aByIndex: [Int: RegisterWrite] = [:]
        for w in a.registerWrites { aByIndex[w.registerIndex] = w }
        var bByIndex: [Int: RegisterWrite] = [:]
        for w in b.registerWrites { bByIndex[w.registerIndex] = w }

        var diffs: [RegisterDiff] = []
        for idx in Set(aByIndex.keys).union(bByIndex.keys).sorted() {
            let aVal = aByIndex[idx]?.value
            let bVal = bByIndex[idx]?.value
            if aVal != bVal {
                let name = aByIndex[idx]?.registerName
                    ?? bByIndex[idx]?.registerName ?? "r\(idx)"
                diffs.append(RegisterDiff(
                    registerName: name, leftValue: aVal, rightValue: bVal))
            }
        }
        return diffs
    }

    // MARK: - Presentation

    static func present(from anchor: Widget, left: Side, right: Counterpart, engine: Engine) {
        let view = ITraceDiffView(left: left, right: right, engine: engine)

        let window = Adw.Window()
        window.title = "ITrace Diff"
        window.setDefaultSize(width: 900, height: 600)
        window.destroyWithParent = true

        if let rootPtr = anchor.root?.ptr {
            window.setTransientFor(parent: Gtk.WindowRef(raw: rootPtr))
        }

        let header = Adw.HeaderBar()

        let toolbarView = Adw.ToolbarView()
        toolbarView.addTopBar(widget: header)
        toolbarView.set(content: view.widget)
        window.set(content: toolbarView)

        Self.retain(view: view, window: window)

        installEscapeShortcut(on: window)
        window.present()
    }

    private static var retained: [ObjectIdentifier: ITraceDiffView] = [:]
    private static var retainedWindows: [ObjectIdentifier: Adw.Window] = [:]

    private static func retain(view: ITraceDiffView, window: Adw.Window) {
        let id = ObjectIdentifier(view)
        retained[id] = view
        retainedWindows[id] = window
        window.onDestroy { _ in
            MainActor.assumeIsolated {
                retained.removeValue(forKey: id)
                retainedWindows.removeValue(forKey: id)
            }
        }
    }
}

@MainActor
private final class SideHeader {
    let widget = Box(orientation: .horizontal, spacing: 6)
    var onStep: (InvocationDirection) -> Void = { _ in }

    private let callLabel = Label(str: "")

    init(role: String) {
        let roleLabel = Label(str: role)
        roleLabel.add(cssClass: "caption-heading")
        roleLabel.add(cssClass: "dim-label")
        roleLabel.setSizeRequest(width: 48, height: -1)
        roleLabel.xalign = 0
        widget.append(child: roleLabel)

        callLabel.halign = .start
        callLabel.hexpand = true
        callLabel.xalign = 0
        callLabel.ellipsize = .middle
        callLabel.add(cssClass: "monospace")
        callLabel.add(cssClass: "caption")
        widget.append(child: callLabel)

        widget.append(child: makeStepButton("go-previous-symbolic", tooltip: "Previous call of this function", direction: .backward))
        widget.append(child: makeStepButton("go-next-symbolic", tooltip: "Next call of this function", direction: .forward))
    }

    func show(_ side: ITraceDiffView.Side) {
        let call = side.reader.functionCalls[side.call]
        callLabel.setText(
            str: "\(side.trace.displayName) \u{00B7} \(call.functionName.compactSymbolName) \u{00B7} "
                + "\(call.entryCount.formatted()) entries from #\(call.startIndex)")
        callLabel.tooltipText = call.functionName
    }

    private func makeStepButton(_ iconName: String, tooltip: String, direction: InvocationDirection) -> Button {
        let button = Button(iconName: iconName)
        button.add(cssClass: "flat")
        button.tooltipText = tooltip
        button.onClicked { [weak self] _ in
            MainActor.assumeIsolated {
                self?.onStep(direction)
            }
        }
        return button
    }
}

private enum InvocationDirection {
    case forward
    case backward
}

private struct LCSMoves {
    enum Move: UInt8 {
        case diagonal
        case up
        case left
    }

    private let columns: Int
    private let packed: [UInt8]

    init(_ a: [UInt64], _ b: [UInt64]) {
        columns = b.count
        packed = Self.trace(a, b)
    }

    subscript(row: Int, column: Int) -> Move {
        let cell = row * columns + column
        return Move(rawValue: (packed[cell >> 2] >> UInt8((cell & 3) * 2)) & 3)!
    }

    private static func trace(_ a: [UInt64], _ b: [UInt64]) -> [UInt8] {
        let n = b.count
        var packed = [UInt8](repeating: 0, count: (a.count * n + 3) / 4)
        var previous = [UInt16](repeating: 0, count: n + 1)
        var current = [UInt16](repeating: 0, count: n + 1)
        packed.withUnsafeMutableBufferPointer { moves in
            b.withUnsafeBufferPointer { b in
                for (row, value) in a.enumerated() {
                    previous.withUnsafeBufferPointer { above in
                        current.withUnsafeMutableBufferPointer { here in
                            var cell = row * n
                            for column in 0..<n {
                                let move: Move
                                if value == b[column] {
                                    here[column + 1] = above[column] + 1
                                    move = .diagonal
                                } else if above[column + 1] > here[column] {
                                    here[column + 1] = above[column + 1]
                                    move = .up
                                } else {
                                    here[column + 1] = here[column]
                                    move = .left
                                }
                                moves[cell >> 2] |= move.rawValue << UInt8((cell & 3) * 2)
                                cell += 1
                            }
                        }
                    }
                    swap(&previous, &current)
                }
            }
        }
        return packed
    }
}

extension ITraceDiffView.Counterpart {
    fileprivate func trace(comparedWith left: ITraceDiffView.Side) -> ITrace {
        switch self {
        case .call: left.trace
        case .trace(let other): other
        }
    }
}
