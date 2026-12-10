import CCairo
import CGraphene
import CGtk
import CPango
import Cairo
import Foundation
import Gdk
import Gtk
import LumaCore
import Pango

struct NodeRegisterInfo {
    let stateBeforeBlock: RegisterState
    let writes: [RegisterWrite]
}

@MainActor
final class ITraceCFGView {
    let widget: Box

    var onSelect: (Int) -> Void = { _ in }
    var onActivateCall: (Int) -> Void = { _ in }
    var onNavigate: (CallStep) -> Void = { _ in }

    private var reader: ITraceReader
    private let engine: Engine
    private let sessionID: UUID
    private let disasmProvider: ((UInt64, Int) async -> StyledText)?
    private let instructionAddressesProvider: ((UInt64, Int) async -> [UInt64])?
    private var disasmAddresses: [UInt64: [UInt64]] = [:]

    private var graph: CFGGraph = .empty
    private var blockEntries: [CFGGraph.NodeKey: NodeEntries] = [:]
    private var callSites: [CFGGraph.NodeKey: CallSite] = [:]
    private var traceMarks = TraceMarks.empty
    private var functionEntry: UInt64?
    private var shownEntries: Swift.Range<Int>?
    private var selectedCallIndex: Int
    private var buildTask: Task<Void, Never>?
    private var pendingReveal: CFGGraph.NodeKey?

    private let coverageLabel: Label
    private let overlay: Overlay
    private let drawingArea: DrawingArea
    private let fixed: Fixed
    private let container: Box

    private var nodeWidgets: [CFGGraph.NodeKey: Box] = [:]
    private var nodeInstructionList: [CFGGraph.NodeKey: ListBox] = [:]
    private var nodeInstructionRows: [CFGGraph.NodeKey: [ListBoxRow]] = [:]
    private var suppressRowSelection = false
    private var nodeHeights: [CFGGraph.NodeKey: Double] = [:]
    private var selectedKey: CFGGraph.NodeKey?
    private var selectedInstructionLine: Int = 0
    private var registerPopover: Popover?
    private var registerPopoverScroll: ScrolledWindow?

    private var disasmCache: [UInt64: StyledText] = [:]
    private var disasmFetchTask: Task<Void, Never>?

    private var panX: Double = 0
    private var panY: Double = 0
    private var zoom: Double = 1.0

    private var offsetBaseX: Double = 0
    private var offsetBaseY: Double = 0

    private var nodeWidth = ITraceCFGView.narrowestNodeWidth
    private let baseNodeHeight: Double = 30
    private let padding: Double = 20

    private static let instructionFont = "monospace 9"
    private static let instructionColumns = 64
    private static let markedLineColumns = 120
    private static let nodeChrome: Double = 40
    private static let narrowestNodeWidth = measuredNodeWidth(columns: instructionColumns)
    private static let widestNodeWidth = measuredNodeWidth(columns: markedLineColumns)

    private nonisolated static let ownEntryLimit = 100_000
    private nonisolated static let ownStretchLimit = 4_096
    private nonisolated static let readThroughGap = 64

    private enum Restoration {
        case fresh
        case preserving(View)

        struct View {
            let panX: Double
            let panY: Double
            let zoom: Double
            let selectedKey: CFGGraph.NodeKey?
            let selectedLine: Int
        }
    }

    init(
        reader: ITraceReader,
        engine: Engine,
        sessionID: UUID,
        selectedCallIndex: Int,
        disasmProvider: ((UInt64, Int) async -> StyledText)?,
        instructionAddressesProvider: ((UInt64, Int) async -> [UInt64])?
    ) {
        self.reader = reader
        self.engine = engine
        self.sessionID = sessionID
        self.selectedCallIndex = selectedCallIndex
        self.disasmProvider = disasmProvider
        self.instructionAddressesProvider = instructionAddressesProvider

        let root = Box(orientation: .vertical, spacing: 0)
        root.hexpand = true
        root.vexpand = true
        root.focusable = true
        self.container = root

        coverageLabel = Label(str: "")
        coverageLabel.halign = .start
        coverageLabel.marginStart = 4
        coverageLabel.marginBottom = 4
        coverageLabel.add(cssClass: "dim-label")
        coverageLabel.add(cssClass: "caption")
        coverageLabel.visible = false
        root.append(child: coverageLabel)

        let overlayWidget = Overlay()
        overlayWidget.hexpand = true
        overlayWidget.vexpand = true
        self.overlay = overlayWidget

        let area = DrawingArea()
        area.hexpand = true
        area.vexpand = true
        self.drawingArea = area

        let fixedContainer = Fixed()
        fixedContainer.hexpand = true
        fixedContainer.vexpand = true
        self.fixed = fixedContainer

        overlayWidget.set(child: WidgetRef(area.widget_ptr))
        overlayWidget.addOverlay(widget: fixedContainer)

        root.append(child: overlayWidget)
        self.widget = root

        area.setDrawFunc { [weak self] _, ctx, _, _ in
            MainActor.assumeIsolated {
                self?.draw(ctx: ctx)
            }
        }

        installGestures()
        installKeyController()
        rebuildGraph(restoring: .fresh)
    }

    func setSelectedCall(index: Int) {
        guard index != selectedCallIndex else { return }
        selectedCallIndex = index
        rebuildGraph(restoring: .fresh)
    }

    func reveal(blockAt address: UInt64) {
        let key = CFGGraph.nodeKey(address: address, section: 0)
        guard buildTask == nil else {
            pendingReveal = key
            return
        }
        select(revealing: key)
    }

    func update(reader: ITraceReader, selectedCallIndex: Int, change: ITraceReaderChange) {
        self.reader = reader
        self.selectedCallIndex = selectedCallIndex
        let call = reader.functionCalls[selectedCallIndex]
        switch change {
        case .reopened:
            disasmCache.removeAll()
            disasmAddresses.removeAll()
        case .extended:
            guard shownEntries != call.startIndex..<call.endIndex else { return }
        }
        rebuildGraph(
            restoring: .preserving(
                Restoration.View(panX: panX, panY: panY, zoom: zoom, selectedKey: selectedKey, selectedLine: selectedInstructionLine)))
    }

    func focus() {
        if selectedKey == nil, let entryNode = graph.nodes[graph.entryKey] {
            select(key: entryNode.key, line: 0, notify: false)
        }
        if let key = selectedKey, let node = graph.nodes[key] {
            panToNode(node)
        }
        _ = container.grabFocus()
    }

    func invalidateDisasm() {
        disasmFetchTask?.cancel()
        disasmFetchTask = nil
        disasmCache.removeAll()
        fetchDisasmForNodes()
    }

    // MARK: - Graph build

    private func rebuildGraph(restoring restoration: Restoration) {
        buildTask?.cancel()
        disasmFetchTask?.cancel()
        disasmFetchTask = nil

        let reader = reader
        let call = selectedCallIndex
        buildTask = Task { @MainActor [weak self] in
            guard let built = await Self.buildGraph(ofCallAt: call, in: reader), !Task.isCancelled, let self else { return }
            self.buildTask = nil
            self.show(built, restoring: restoration)
        }
    }

    private func show(_ built: InvocationGraph, restoring restoration: Restoration) {
        clearNodes()
        nodeWidth = Self.narrowestNodeWidth
        graph = built.graph
        blockEntries = built.blockEntries
        callSites = built.callSites
        traceMarks = built.traceMarks
        functionEntry = built.functionEntry
        shownEntries = built.entries
        showCoverage(built.coverage)
        buildNodeWidgets()
        relayout()

        switch restoration {
        case .fresh:
            panX = 0
            panY = 0
            repositionNodes()
            if let entryNode = graph.nodes[graph.entryKey] {
                select(key: entryNode.key, line: 0, notify: false)
                panToNode(entryNode)
            }
        case .preserving(let view):
            panX = view.panX
            panY = view.panY
            zoom = view.zoom
            repositionNodes()
            if let key = view.selectedKey, graph.nodes[key] != nil {
                select(key: key, line: view.selectedLine, notify: false)
            }
        }
        if let pendingReveal {
            self.pendingReveal = nil
            select(revealing: pendingReveal)
        }

        fetchDisasmForNodes()
    }

    private func showCoverage(_ coverage: GraphCoverage) {
        switch coverage {
        case .complete:
            coverageLabel.visible = false
        case .truncated(let shown, let total):
            coverageLabel.setText(str: "Showing the first \(shown.formatted()) of \(total.formatted()) own entries")
            coverageLabel.visible = true
        }
    }

    @concurrent
    private nonisolated static func buildGraph(ofCallAt position: Int, in reader: ITraceReader) async -> InvocationGraph? {
        let calls = reader.functionCalls
        let call = calls[position]
        let ownRanges = calls.ownEntryRanges(ofCallAt: position)
        let totalOwnEntries = ownRanges.reduce(0) { $0 + $1.count }
        let shownRanges = limitedRanges(ownRanges)
        let shownOwnEntries = shownRanges.reduce(0) { $0 + $1.count }

        var builder = InvocationGraphBuilder()
        var children = calls.children(ofCallAt: position).makeIterator()
        var pendingChild = children.next()
        for batch in readBatches(of: shownRanges) {
            guard !Task.isCancelled else { return nil }
            let entries = reader.entries(in: batch.span)
            for range in batch.ranges {
                while let child = pendingChild, calls[child].startIndex < range.lowerBound {
                    builder.visitCall(at: child, in: calls)
                    pendingChild = children.next()
                }
                for index in range {
                    builder.visitBlock(entries[index - batch.span.lowerBound], at: index)
                }
            }
        }

        let coverage: GraphCoverage
        if shownOwnEntries < totalOwnEntries {
            coverage = .truncated(shown: shownOwnEntries, total: totalOwnEntries)
        } else {
            coverage = .complete
            while let child = pendingChild {
                builder.visitCall(at: child, in: calls)
                pendingChild = children.next()
            }
        }
        return InvocationGraph(
            graph: builder.graph(), blockEntries: builder.blockEntries, callSites: builder.callSites,
            traceMarks: reader.marks(ofCallAt: position), functionEntry: builder.firstBlockAddress, coverage: coverage,
            entries: call.startIndex..<call.endIndex)
    }

    private nonisolated static func limitedRanges(_ ranges: [Swift.Range<Int>]) -> [Swift.Range<Int>] {
        var limited: [Swift.Range<Int>] = []
        var budget = ownEntryLimit
        for range in ranges.prefix(ownStretchLimit) where budget > 0 {
            let taken = range.lowerBound..<(range.lowerBound + min(range.count, budget))
            limited.append(taken)
            budget -= taken.count
        }
        return limited
    }

    private nonisolated static func readBatches(of ranges: [Swift.Range<Int>]) -> [ReadBatch] {
        var batches: [ReadBatch] = []
        for range in ranges {
            if let last = batches.last, range.lowerBound - last.span.upperBound <= readThroughGap {
                batches[batches.count - 1] = ReadBatch(span: last.span.lowerBound..<range.upperBound, ranges: last.ranges + [range])
            } else {
                batches.append(ReadBatch(span: range, ranges: [range]))
            }
        }
        return batches
    }

    // MARK: - Node widgets

    private func clearNodes() {
        dismissRegisterPopover()
        for (_, box) in nodeWidgets {
            fixed.remove(widget: box)
        }
        nodeWidgets.removeAll(keepingCapacity: true)
        nodeInstructionList.removeAll(keepingCapacity: true)
        nodeInstructionRows.removeAll(keepingCapacity: true)
        nodeHeights.removeAll(keepingCapacity: true)
        selectedKey = nil
        selectedInstructionLine = 0
    }

    private func buildNodeWidgets() {
        for (key, node) in graph.nodes {
            let box: Box
            if let site = callSites[key] {
                box = makeCallBox(key: key, site: site)
                var naturalHeight: gint = 0
                box.measure(orientation: .vertical, for: Int(nodeWidth), natural: &naturalHeight)
                nodeHeights[key] = Double(naturalHeight)
            } else {
                box = makeBlockBox(node: node)
                nodeHeights[key] = baseNodeHeight
            }
            nodeWidgets[key] = box
            fixed.put(widget: box, x: 0, y: 0)
        }
    }

    private func makeBlockBox(node: CFGGraph.Node) -> Box {
        let box = makeNodeBox()

        let nameLabel = makeNameLabel(node.name)
        nameLabel.marginBottom = 4
        box.append(child: nameLabel)

        let instructions = ListBox()
        instructions.selectionMode = .single
        instructions.add(cssClass: "luma-cfg-instr-list")
        instructions.hexpand = true
        let listKey = node.key
        instructions.onRowSelected { [weak self] _, row in
            MainActor.assumeIsolated {
                guard let self, !self.suppressRowSelection, let row else { return }
                let line = Int(row.index)
                self.selectLine(key: listKey, line: line, notify: true)
                if self.registerPopover == nil, self.selectedMarkDetails(of: listKey) != nil {
                    self.showRegisterPopover()
                }
                _ = self.container.grabFocus()
            }
        }
        box.append(child: instructions)
        nodeInstructionList[node.key] = instructions

        return box
    }

    private func makeCallBox(key: CFGGraph.NodeKey, site: CallSite) -> Box {
        let box = makeNodeBox()
        box.add(cssClass: "luma-cfg-call-node")

        box.append(child: makeNameLabel(site.functionName, prefix: "\u{2192} "))

        let invocations = site.invocations > 1 ? " \u{00B7} \(site.invocations.formatted()) calls" : ""
        let detail = Label(str: "\(site.entryCount.formatted()) entries\(invocations)")
        detail.halign = .start
        detail.add(cssClass: "caption")
        detail.add(cssClass: "dim-label")
        box.append(child: detail)

        let click = GestureClick()
        click.set(button: 1)
        click.onPressed { [weak self] _, presses, _, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                _ = self.container.grabFocus()
                if presses == 2 {
                    self.onActivateCall(site.firstStart)
                } else {
                    self.select(key: key, notify: true)
                }
            }
        }
        box.add(controller: click)

        return box
    }

    private func makeNodeBox() -> Box {
        let box = Box(orientation: .vertical, spacing: 0)
        box.setSizeRequest(width: Int(nodeWidth), height: -1)
        box.add(cssClass: "luma-cfg-node")
        box.halign = .start
        box.valign = .start
        return box
    }

    private func makeNameLabel(_ name: String, prefix: String = "") -> Label {
        let label = Label(str: prefix + name.compactSymbolName)
        if let moduleName = name.moduleName {
            label.useMarkup = true
            label.setMarkup(
                str: StyledTextPango.escape(prefix + name.compactSymbolName) + "  <span weight=\"normal\" alpha=\"55%\">"
                    + StyledTextPango.escape(String(moduleName)) + "</span>")
            label.ellipsize = .end
        } else {
            label.ellipsize = .middle
        }
        label.tooltipText = name
        label.halign = .start
        label.add(cssClass: "caption-heading")
        label.add(cssClass: "monospace")
        label.setSizeRequest(width: Int(nodeWidth) - 20, height: -1)
        return label
    }

    // MARK: - Layout

    private func relayout() {
        graph.assignPositions(nodeWidth: nodeWidth) { [nodeHeights, baseNodeHeight] key in
            nodeHeights[key] ?? baseNodeHeight
        }

        let (minX, minY, _, _) = boundsOfGraph()
        offsetBaseX = padding - minX
        offsetBaseY = padding - minY

        repositionNodes()
        drawingArea.queueDraw()
    }

    private func boundsOfGraph() -> (Double, Double, Double, Double) {
        var minX = Double.infinity
        var minY = Double.infinity
        var maxX = -Double.infinity
        var maxY = -Double.infinity
        for node in graph.nodes.values {
            let h = nodeHeights[node.key] ?? baseNodeHeight
            minX = min(minX, node.position.x - nodeWidth / 2)
            minY = min(minY, node.position.y - h / 2)
            maxX = max(maxX, node.position.x + nodeWidth / 2)
            maxY = max(maxY, node.position.y + h / 2)
        }
        if !minX.isFinite { return (0, 0, nodeWidth, baseNodeHeight) }
        return (minX, minY, maxX, maxY)
    }

    private func repositionNodes() {
        for (key, node) in graph.nodes {
            guard let box = nodeWidgets[key] else { continue }
            let h = nodeHeights[key] ?? baseNodeHeight
            let x = (node.position.x - nodeWidth / 2 + offsetBaseX) * zoom + panX
            let y = (node.position.y - h / 2 + offsetBaseY) * zoom + panY
            fixed.move(widget: box, x: CDouble(x), y: CDouble(y))
        }
    }

    // MARK: - Disasm fetch

    private func fetchDisasmForNodes() {
        guard let provider = disasmProvider else { return }
        var toFetch: [(CFGGraph.NodeKey, UInt64, Int)] = []
        for (key, node) in graph.nodes where blockEntries[key] != nil {
            if disasmCache[node.address] == nil {
                toFetch.append((key, node.address, node.size))
            } else {
                applyDisasm(key: key, styled: disasmCache[node.address]!, relayoutAfter: false)
            }
        }

        relayout()

        guard !toFetch.isEmpty else { return }

        disasmFetchTask = Task { @MainActor [weak self] in
            for (key, addr, size) in toFetch {
                if Task.isCancelled { return }
                guard let self else { return }
                if self.disasmCache[addr] == nil {
                    let styled = await provider(addr, size)
                    if Task.isCancelled { return }
                    self.disasmCache[addr] = styled
                    self.disasmAddresses[addr] = await self.instructionAddressesProvider?(addr, size) ?? []
                }
                if let styled = self.disasmCache[addr] {
                    self.applyDisasm(key: key, styled: styled, relayoutAfter: false)
                }
            }
            if Task.isCancelled { return }
            self?.relayout()
        }
    }

    private func applyDisasm(key: CFGGraph.NodeKey, styled: StyledText, relayoutAfter: Bool) {
        guard let instrList = nodeInstructionList[key] else { return }

        suppressRowSelection = true
        defer { suppressRowSelection = false }

        while let row = instrList.firstChild {
            instrList.remove(child: row)
        }

        let lines = splitLines(styled)
        let lineAddresses = graph.nodes[key].flatMap { disasmAddresses[$0.address] } ?? []
        var markedLines: [Box] = []
        var rows: [ListBoxRow] = []
        rows.reserveCapacity(lines.count)
        for (index, line) in lines.enumerated() {
            let row = ListBoxRow()
            row.add(cssClass: "luma-cfg-instr")
            let label = instructionLabel(line)
            label.marginStart = 4
            label.marginEnd = 4
            row.set(child: label)
            instrList.append(child: row)
            rows.append(row)
            if index < lineAddresses.count {
                let address = lineAddresses[index]
                var anchor: Widget = label
                if let marker = traceMarks.marker(at: address) {
                    let markedLine = markedLine(line, marker: marker, details: traceMarks.details(at: address))
                    row.set(child: markedLine)
                    markedLines.append(markedLine)
                    anchor = markedLine
                }
                AddressActionMenu.attach(
                    to: anchor,
                    engine: engine,
                    sessionID: sessionID,
                    address: address,
                    value: String(format: "0x%llx", address),
                    copyLabel: "Copy Address",
                    includeDisassembly: false,
                    context: AddressContext(kind: .code),
                    facts: AddressFacts(mapping: .executable, isFunctionStart: address == functionEntry))
            }
        }
        nodeInstructionRows[key] = rows
        widenNodes(toFit: markedLines)

        if selectedKey == key {
            applyLineHighlight(key: key)
        }

        var natH: gint = 0
        nodeWidgets[key]?.measure(orientation: .vertical, for: -1, natural: &natH)
        let newHeight = natH > 0 ? Double(natH) : baseNodeHeight
        nodeHeights[key] = newHeight

        if relayoutAfter {
            relayout()
        }
    }

    private func instructionLabel(_ line: StyledText) -> Label {
        let label = Label(str: "")
        label.setMarkup(str: "<span font_desc=\"\(Self.instructionFont)\">\(StyledTextPango.markup(for: line))</span>")
        label.halign = .start
        label.xalign = 0
        label.hexpand = true
        label.ellipsize = .end
        return label
    }

    private func markedLine(_ line: StyledText, marker: String, details: String?) -> Box {
        let box = Box(orientation: .horizontal, spacing: 4)
        box.marginStart = 4
        let (instruction, comment) = Self.splitComment(of: line)
        let instructionPart = instructionLabel(instruction)
        instructionPart.hexpand = comment == nil
        instructionPart.ellipsize = .none
        box.append(child: instructionPart)
        if let comment {
            box.append(child: instructionLabel(comment))
        }
        let markerLabel = Label(str: marker)
        markerLabel.add(cssClass: "luma-cfg-mark")
        markerLabel.ellipsize = .end
        markerLabel.marginEnd = 4
        markerLabel.tooltipText = details
        box.append(child: markerLabel)
        return box
    }

    private static func splitComment(of line: StyledText) -> (instruction: StyledText, comment: StyledText?) {
        guard let start = line.spans.firstIndex(where: { $0.text.contains(";") }) else { return (line, nil) }
        let span = line.spans[start]
        let semicolon = span.text.firstIndex(of: ";")!
        let head = String(span.text[..<semicolon]).replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
        let tail = String(span.text[semicolon...])
        let instruction = line.spans[..<start] + [StyledText.Span(text: head, foreground: span.foreground, isBold: span.isBold)]
        let comment = [StyledText.Span(text: tail, foreground: span.foreground, isBold: span.isBold)] + line.spans[(start + 1)...]
        return (StyledText(spans: Array(instruction)), StyledText(spans: Array(comment)))
    }

    private func widenNodes(toFit markedLines: [Box]) {
        let widest = markedLines.map { line -> Double in
            var natural: gint = 0
            line.measure(orientation: .horizontal, for: -1, natural: &natural)
            return Double(natural) + Self.nodeChrome
        }.max() ?? 0
        let fitted = min(Self.widestNodeWidth, widest)
        guard fitted > nodeWidth else { return }
        nodeWidth = fitted
        for box in nodeWidgets.values {
            box.setSizeRequest(width: Int(nodeWidth), height: -1)
        }
    }

    private func applyLineHighlight(key: CFGGraph.NodeKey) {
        guard let list = nodeInstructionList[key],
            let rows = nodeInstructionRows[key],
            selectedInstructionLine >= 0,
            selectedInstructionLine < rows.count
        else { return }
        suppressRowSelection = true
        list.select(row: rows[selectedInstructionLine])
        suppressRowSelection = false
    }

    private func clearLineHighlight(key: CFGGraph.NodeKey) {
        guard let list = nodeInstructionList[key] else { return }
        suppressRowSelection = true
        list.unselectAll()
        suppressRowSelection = false
    }

    private func splitLines(_ styled: StyledText) -> [StyledText] {
        // StyledText has spans; build per-line subsets by splitting on "\n".
        var lines: [StyledText] = []
        var currentSpans: [StyledText.Span] = []
        for span in styled.spans {
            var remaining = span.text
            while let nl = remaining.firstIndex(of: "\n") {
                let head = String(remaining[..<nl])
                if !head.isEmpty {
                    currentSpans.append(
                        StyledText.Span(
                            text: head, foreground: span.foreground, isBold: span.isBold))
                }
                lines.append(StyledText(spans: currentSpans))
                currentSpans.removeAll(keepingCapacity: true)
                remaining = String(remaining[remaining.index(after: nl)...])
            }
            if !remaining.isEmpty {
                currentSpans.append(
                    StyledText.Span(
                        text: remaining, foreground: span.foreground, isBold: span.isBold))
            }
        }
        if !currentSpans.isEmpty {
            lines.append(StyledText(spans: currentSpans))
        }
        if lines.isEmpty {
            lines.append(StyledText(spans: []))
        }
        return lines
    }

    // MARK: - Selection

    private func select(key: CFGGraph.NodeKey?, line: Int = 0, notify: Bool) {
        if let prev = selectedKey, let prevBox = nodeWidgets[prev] {
            prevBox.remove(cssClass: "selected")
            clearLineHighlight(key: prev)
        }
        selectedKey = key
        selectedInstructionLine = line
        if let key, let box = nodeWidgets[key] {
            box.add(cssClass: "selected")
            applyLineHighlight(key: key)
        }
        drawingArea.queueDraw()
        if registerPopover != nil {
            if let key, blockEntries[key] != nil {
                updateRegisterPopover()
            } else {
                dismissRegisterPopover()
            }
        }
        if notify, let key {
            onSelect(blockEntries[key]?.first ?? callSites[key]!.firstStart)
        }
    }

    private func select(revealing key: CFGGraph.NodeKey) {
        guard let node = graph.nodes[key] else { return }
        select(key: key, notify: false)
        panToNode(node)
    }

    private func selectLine(key: CFGGraph.NodeKey, line: Int, notify: Bool) {
        if selectedKey == key {
            selectedInstructionLine = line
            applyLineHighlight(key: key)
            if registerPopover != nil { updateRegisterPopover() }
            return
        }
        select(key: key, line: line, notify: notify)
    }

    // MARK: - Drawing (edges)

    private func draw(ctx: Cairo.ContextRef) {
        cairo_save(ctx.context_ptr)
        cairo_translate(ctx.context_ptr, panX, panY)
        cairo_scale(ctx.context_ptr, zoom, zoom)

        for edge in graph.edges {
            guard
                let from = graph.nodes[edge.from],
                let to = graph.nodes[edge.to]
            else { continue }

            let fromH = nodeHeights[edge.from] ?? baseNodeHeight
            let toH = nodeHeights[edge.to] ?? baseNodeHeight

            let x1 = from.position.x + offsetBaseX
            let y1 = from.position.y + fromH / 2 + offsetBaseY
            let x2 = to.position.x + offsetBaseX
            let y2 = to.position.y - toH / 2 + offsetBaseY

            let width = min(8.0, max(1.0, log2(Double(edge.count) + 1)))
            ctx.lineWidth = width

            if edge.from == selectedKey || edge.to == selectedKey {
                ctx.setSource(red: 0.33, green: 0.55, blue: 0.93, alpha: 0.95)
            } else {
                ctx.setSource(red: 0.6, green: 0.6, blue: 0.62, alpha: 0.75)
            }

            if callSites[edge.from] != nil || callSites[edge.to] != nil {
                ctx.setDash([6.0, 4.0], offset: 0.0)
            } else {
                ctx.setDash([], offset: 0.0)
            }

            ctx.moveTo(x1, y1)
            ctx.lineTo(x2, y2)
            ctx.stroke()

            drawArrowHead(ctx: ctx, x1: x1, y1: y1, x2: x2, y2: y2, width: width)
        }

        cairo_restore(ctx.context_ptr)
    }

    private func drawArrowHead(
        ctx: Cairo.ContextRef,
        x1: Double, y1: Double, x2: Double, y2: Double, width: Double
    ) {
        let dx = x2 - x1
        let dy = y2 - y1
        let len = sqrt(dx * dx + dy * dy)
        guard len > 0.001 else { return }
        let ux = dx / len
        let uy = dy / len
        let size = max(6.0, width * 2.5)
        let baseX = x2 - ux * size
        let baseY = y2 - uy * size
        let px = -uy
        let py = ux
        ctx.setDash([], offset: 0.0)
        ctx.moveTo(x2, y2)
        ctx.lineTo(baseX + px * size * 0.5, baseY + py * size * 0.5)
        ctx.lineTo(baseX - px * size * 0.5, baseY - py * size * 0.5)
        ctx.closePath()
        ctx.fill()
    }

    // MARK: - Gestures / Pan+Zoom

    private func installGestures() {
        let drag = GestureDrag()
        var lastX: Double = 0
        var lastY: Double = 0
        drag.onDragBegin { _, _, _ in
            MainActor.assumeIsolated {
                lastX = 0
                lastY = 0
            }
        }
        drag.onDragUpdate { [weak self] _, offX, offY in
            MainActor.assumeIsolated {
                guard let self else { return }
                let dx = offX - lastX
                let dy = offY - lastY
                lastX = offX
                lastY = offY
                self.panX += dx
                self.panY += dy
                self.repositionNodes()
                self.drawingArea.queueDraw()
            }
        }
        container.add(controller: drag)

        let scroll = EventControllerScroll(flags: .bothAxes)
        let motionForPos = EventControllerMotion()
        var lastMouseX: Double = 0
        var lastMouseY: Double = 0
        motionForPos.onMotion { _, x, y in
            MainActor.assumeIsolated {
                lastMouseX = x
                lastMouseY = y
            }
        }
        container.add(controller: motionForPos)

        scroll.onScroll { [weak self] controller, dx, dy in
            MainActor.assumeIsolated {
                guard let self else { return false }
                let state = controller.currentEventState
                let isCtrl = state.contains(.controlMask)
                if isCtrl {
                    let oldZoom = self.zoom
                    let factor = 1.0 - dy * 0.1
                    var newZoom = oldZoom * factor
                    newZoom = max(0.25, min(4.0, newZoom))
                    let worldX = (lastMouseX - self.panX) / oldZoom
                    let worldY = (lastMouseY - self.panY) / oldZoom
                    self.zoom = newZoom
                    self.panX = lastMouseX - worldX * newZoom
                    self.panY = lastMouseY - worldY * newZoom
                } else {
                    // SURFACE unit (trackpads) reports per-event pixel deltas;
                    // WHEEL unit reports discrete ticks that need to be scaled
                    // up to feel like normal scrolling.
                    let multiplier = controller.unit == .wheel ? 30.0 : 1.0
                    self.panX -= dx * multiplier
                    self.panY -= dy * multiplier
                }
                self.repositionNodes()
                self.drawingArea.queueDraw()
                return true
            }
        }
        container.add(controller: scroll)
    }

    private func panToNode(_ node: CFGGraph.Node) {
        let h = nodeHeights[node.key] ?? baseNodeHeight
        let nodeCX = (node.position.x + offsetBaseX) * zoom + panX
        let nodeCY = (node.position.y + offsetBaseY) * zoom + panY
        let halfW = nodeWidth / 2 * zoom
        let halfH = h / 2 * zoom
        let viewW = Double(container.width)
        let viewH = Double(container.height)
        guard viewW > 0, viewH > 0 else { return }

        let margin = 20.0
        var dx = 0.0
        var dy = 0.0

        if nodeCX - halfW < margin {
            dx = margin - (nodeCX - halfW)
        } else if nodeCX + halfW > viewW - margin {
            dx = (viewW - margin) - (nodeCX + halfW)
        }

        if nodeCY - halfH < margin {
            dy = margin - (nodeCY - halfH)
        } else if nodeCY + halfH > viewH - margin {
            dy = (viewH - margin) - (nodeCY + halfH)
        }

        if dx != 0 || dy != 0 {
            panX += dx
            panY += dy
            repositionNodes()
            drawingArea.queueDraw()
        }
    }

    // MARK: - Keyboard

    private func installKeyController() {
        let key = EventControllerKey()
        key.onKeyPressed { [weak self] _, keyval, _, state in
            MainActor.assumeIsolated {
                self?.handleKey(keyval, modifiers: state) ?? false
            }
        }
        container.add(controller: key)
    }

    private func handleKey(_ keyval: UInt, modifiers: Gdk.ModifierType) -> Bool {
        switch Int32(keyval) {
        case GDK_KEY_Left, GDK_KEY_h:
            onNavigate(.previousSibling)
        case GDK_KEY_Right, GDK_KEY_l:
            onNavigate(.nextSibling)
        case GDK_KEY_Up, GDK_KEY_k:
            if modifiers.contains(.altMask) {
                onNavigate(.parent)
            } else {
                moveLine(by: -1)
            }
        case GDK_KEY_Down, GDK_KEY_j:
            if modifiers.contains(.altMask) {
                onNavigate(.firstChild)
            } else {
                moveLine(by: 1)
            }
        case GDK_KEY_K, GDK_KEY_Page_Up:
            selectNextIn(orderedNodes(), direction: -1)
        case GDK_KEY_J, GDK_KEY_Page_Down:
            selectNextIn(orderedNodes(), direction: 1)
        case GDK_KEY_g, GDK_KEY_Home:
            jumpToFirst()
        case GDK_KEY_G, GDK_KEY_End:
            jumpToLast()
        case GDK_KEY_Return, GDK_KEY_KP_Enter:
            activateSelection()
        case GDK_KEY_Escape:
            if registerPopover != nil {
                dismissRegisterPopover()
            } else {
                select(key: nil, notify: false)
            }
        default:
            return false
        }
        return true
    }

    private func moveLine(by delta: Int) {
        guard let currentKey = selectedKey, let rows = nodeInstructionRows[currentKey],
            rows.indices.contains(selectedInstructionLine + delta)
        else {
            let hadPopover = registerPopover != nil
            selectNextIn(orderedNodes(), direction: delta > 0 ? 1 : -1)
            if hadPopover { showRegisterPopover() }
            return
        }
        selectLine(key: currentKey, line: selectedInstructionLine + delta, notify: false)
    }

    private func selectNextIn(_ sorted: [CFGGraph.Node], direction: Int) {
        guard !sorted.isEmpty else { return }
        let next: Int
        if let current = sorted.firstIndex(where: { $0.key == selectedKey }) {
            next = current + direction
            guard sorted.indices.contains(next) else { return }
        } else {
            next = direction > 0 ? 0 : sorted.count - 1
        }
        let node = sorted[next]
        let line = direction > 0 ? 0 : max(0, (nodeInstructionRows[node.key]?.count ?? 1) - 1)
        select(key: node.key, line: line, notify: true)
        panToNode(node)
    }

    private func jumpToFirst() {
        guard let first = orderedNodes().first else { return }
        select(key: first.key, line: 0, notify: true)
        panToNode(first)
    }

    private func jumpToLast() {
        guard let last = orderedNodes().last else { return }
        select(key: last.key, line: max(0, (nodeInstructionRows[last.key]?.count ?? 1) - 1), notify: true)
        panToNode(last)
    }

    private func activateSelection() {
        guard let key = selectedKey else { return }
        if let site = callSites[key] {
            onActivateCall(site.firstStart)
        } else {
            toggleRegisterPopover()
        }
    }

    private func orderedNodes() -> [CFGGraph.Node] {
        graph.nodes.values.sorted { ($0.position.y, $0.position.x) < ($1.position.y, $1.position.x) }
    }

    // MARK: - Register popover

    private func toggleRegisterPopover() {
        if registerPopover != nil {
            dismissRegisterPopover()
        } else {
            showRegisterPopover()
        }
    }

    private static let registerPopoverChrome = 32
    private static let registerPopoverMargin = 16
    private static let registerPopoverMinWidth = 260
    private static let registerPopoverMinHeight = 180

    private func showRegisterPopover() {
        guard let key = selectedKey,
            blockEntries[key] != nil,
            let node = graph.nodes[key],
            let anchor = nodeWidgets[key]
        else { return }

        dismissRegisterPopover()

        let inner = buildRegisterContent(for: key)
        let natural = naturalSize(of: inner)
        ensureRoomForRegisterPopover(node: node, contentWidth: natural.width)

        let scroll = ScrolledWindow()
        scroll.setPolicy(
            hscrollbarPolicy: PolicyType.automatic,
            vscrollbarPolicy: PolicyType.automatic
        )
        scroll.add(cssClass: "luma-popover-scroll")
        scroll.set(child: inner)
        applyScrollSize(scroll: scroll, node: node, contentSize: natural)

        let pop = Popover()
        pop.autohide = false
        pop.canFocus = false
        pop.position = .right
        pop.set(child: WidgetRef(scroll.widget_ptr))
        pop.set(parent: anchor)
        applyPopoverPointingTo(popover: pop, anchor: anchor)
        pop.popup()
        registerPopover = pop
        registerPopoverScroll = scroll
    }

    private func updateRegisterPopover() {
        guard let pop = registerPopover, let key = selectedKey,
            let node = graph.nodes[key],
            let anchor = nodeWidgets[key]
        else { return }
        let inner = buildRegisterContent(for: key)
        let natural = naturalSize(of: inner)
        registerPopoverScroll?.set(child: inner)
        registerPopoverScroll.flatMap {
            applyScrollSize(scroll: $0, node: node, contentSize: natural)
        }
        applyPopoverPointingTo(popover: pop, anchor: anchor)
    }

    private func naturalSize(of widget: Box) -> (width: Int, height: Int) {
        var natW: gint = 0
        var natH: gint = 0
        widget.measure(orientation: .horizontal, for: -1, natural: &natW)
        widget.measure(orientation: .vertical, for: Int(natW), natural: &natH)
        return (Int(natW), Int(natH))
    }

    private func applyScrollSize(
        scroll: ScrolledWindow,
        node: CFGGraph.Node,
        contentSize: (width: Int, height: Int)
    ) {
        let avail = availableSizeRightOf(node: node)
        scroll.setSizeRequest(
            width: min(contentSize.width, avail.width),
            height: min(contentSize.height, avail.height)
        )
    }

    /// Right edge of `node` in the CFG container's coordinate system, computed
    /// from our internal pan/zoom state. Using this instead of
    /// `gtk_widget_compute_bounds` matters because compute_bounds returns the
    /// allocation from the *previous* layout pass, so a fresh `ensureRoom…`
    /// call won't see the panning we just applied.
    private func nodeRightInContainer(_ node: CFGGraph.Node) -> Double {
        return (node.position.x + nodeWidth / 2 + offsetBaseX) * zoom + panX
    }

    private func availableSizeRightOf(node: CFGGraph.Node) -> (width: Int, height: Int) {
        let chrome = Double(Self.registerPopoverChrome)
        let margin = Double(Self.registerPopoverMargin)
        var width = Self.registerPopoverMinWidth
        var height = Self.registerPopoverMinHeight
        let containerW = Double(container.width)
        let containerH = Double(container.height)
        if containerW > 0 {
            let nodeRight = nodeRightInContainer(node)
            let availW = containerW - nodeRight - chrome - margin
            width = max(Self.registerPopoverMinWidth, Int(availW))
        }
        if containerH > 0 {
            let availH = containerH - 2 * margin
            height = max(Self.registerPopoverMinHeight, Int(availH))
        }
        return (width, height)
    }

    private func ensureRoomForRegisterPopover(node: CFGGraph.Node, contentWidth: Int) {
        let containerW = Double(container.width)
        guard containerW > 0 else { return }
        let nodeRight = nodeRightInContainer(node)
        let chrome = Double(Self.registerPopoverChrome)
        let margin = Double(Self.registerPopoverMargin)
        let needed = Double(contentWidth) + chrome + margin
        let available = containerW - nodeRight
        if available < needed {
            panX -= (needed - available)
            repositionNodes()
            drawingArea.queueDraw()
        }
    }

    private func applyPopoverPointingTo(popover: Popover, anchor: Box) {
        // Pin to the node's vertical center so the popover stays put while
        // the user navigates instructions inside the same block. The arrow
        // ends up at the node's middle; the contents update to reflect the
        // selected instruction.
        let anchorWidth = anchor.width
        let anchorHeight = anchor.height
        guard anchorWidth > 0, anchorHeight > 0 else { return }
        var rect = GdkRectangle(
            x: gint(anchorWidth - 1),
            y: gint(anchorHeight / 2),
            width: 1,
            height: 1
        )
        withUnsafeMutablePointer(to: &rect) { ptr in
            gtk_popover_set_pointing_to(popover.popover_ptr, ptr)
        }
    }

    private func dismissRegisterPopover() {
        registerPopover?.popdown()
        registerPopover = nil
        registerPopoverScroll = nil
    }

    private func buildRegisterContent(for key: CFGGraph.NodeKey) -> Box {
        let info = registerInfo(of: key)

        let instrOffset = selectedInstructionLine * 4
        var values = info.stateBeforeBlock.values
        var changed = Set<Int>()
        for write in info.writes where write.blockOffset <= instrOffset {
            values[write.registerIndex] = write.value
            if write.blockOffset == instrOffset {
                changed.insert(write.registerIndex)
            }
        }

        var nameToIdx: [String: Int] = [:]
        for (i, name) in reader.registerNames.enumerated() {
            nameToIdx[name] = i
        }
        let layout = registerLayout(nameToIdx: nameToIdx, values: values)

        let outer = Box(orientation: .vertical, spacing: 4)
        outer.marginStart = 10
        outer.marginEnd = 10
        outer.marginTop = 8
        outer.marginBottom = 8

        if layout.gpr.isEmpty && layout.vec.isEmpty {
            appendAbsentValuesNote(into: outer)
        }
        appendRegisterRows(layout.gpr, into: outer, changed: changed)
        if !layout.vec.isEmpty {
            let separator = Separator(orientation: .horizontal)
            separator.marginTop = 4
            separator.marginBottom = 4
            outer.append(child: separator)
            appendRegisterRows(layout.vec, into: outer, changed: changed)
        }
        if let details = selectedMarkDetails(of: key) {
            let separator = Separator(orientation: .horizontal)
            separator.marginTop = 4
            separator.marginBottom = 4
            outer.append(child: separator)
            let samples = Label(str: details)
            samples.add(cssClass: "monospace")
            samples.xalign = 0
            samples.selectable = true
            outer.append(child: samples)
        }
        return outer
    }

    private func appendAbsentValuesNote(into container: Box) {
        let title = Label(str: TraceRegisterRecording.absentValuesTitle)
        title.add(cssClass: "heading")
        title.xalign = 0
        container.append(child: title)

        let reason = Label(str: TraceRegisterRecording.absentValuesReason)
        reason.add(cssClass: "dim-label")
        reason.wrap = true
        reason.maxWidthChars = 44
        reason.xalign = 0
        container.append(child: reason)
    }

    private func selectedMarkDetails(of key: CFGGraph.NodeKey) -> String? {
        guard let node = graph.nodes[key], let addresses = disasmAddresses[node.address], selectedInstructionLine < addresses.count
        else { return nil }
        return traceMarks.details(at: addresses[selectedInstructionLine])
    }

    private func registerInfo(of key: CFGGraph.NodeKey) -> NodeRegisterInfo {
        let index = blockEntries[key]!.last
        let writes = reader.entry(at: index).registerWrites
        switch reader.registers {
        case .all:
            return NodeRegisterInfo(stateBeforeBlock: reader.registerState(before: index), writes: writes)
        case .syscalls:
            return NodeRegisterInfo(stateBeforeBlock: RegisterState(values: [:], changed: []), writes: writes)
        }
    }

    private func appendRegisterRows(
        _ rows: [[RegEntry]],
        into container: Box,
        changed: Set<Int>
    ) {
        for row in rows {
            let rowBox = Box(orientation: .horizontal, spacing: 12)
            for entry in row {
                let padded = entry.name.padding(toLength: 4, withPad: " ", startingAt: 0)
                let valueText = String(format: "0x%016llx", entry.value)
                let cell = Label(str: "\(padded): \(valueText)")
                cell.add(cssClass: "monospace")
                if changed.contains(entry.index) {
                    cell.add(cssClass: "luma-cfg-reg-changed")
                }
                cell.xalign = 0
                rowBox.append(child: cell)
            }
            container.append(child: rowBox)
        }
    }

    private struct RegEntry {
        let index: Int
        let name: String
        let value: UInt64
    }

    private struct RegisterLayout {
        let gpr: [[RegEntry]]
        let vec: [[RegEntry]]
    }

    private func registerLayout(
        nameToIdx: [String: Int],
        values: [Int: UInt64]
    ) -> RegisterLayout {
        func entry(_ name: String) -> RegEntry? {
            guard let idx = nameToIdx[name], let val = values[idx] else { return nil }
            return RegEntry(index: idx, name: name, value: val)
        }

        func rows(_ names: [[String]]) -> [[RegEntry]] {
            names.map { $0.compactMap(entry) }.filter { !$0.isEmpty }
        }

        if let grid = CpuRegisterLayout.arm64Grid(present: Set(nameToIdx.keys)) {
            return RegisterLayout(gpr: rows(grid.gpr), vec: rows(grid.vector))
        }

        let sorted = values.keys.sorted()
        var gpr: [[RegEntry]] = []
        var row: [RegEntry] = []
        for idx in sorted {
            guard idx < reader.registerNames.count else { continue }
            row.append(RegEntry(index: idx, name: reader.registerNames[idx], value: values[idx]!))
            if row.count == 4 {
                gpr.append(row)
                row.removeAll()
            }
        }
        if !row.isEmpty { gpr.append(row) }

        return RegisterLayout(gpr: gpr, vec: [])
    }

    private static func measuredNodeWidth(columns: Int) -> Double {
        let layout = Label(str: "").createPangoLayout(text: String(repeating: "0", count: columns))!
        layout.setFontDescription(desc: Pango.fontDescriptionFromString(str: instructionFont))
        var width: gint = 0
        layout.getPixelSize(width: &width)
        return Double(width) + nodeChrome
    }
}

private struct InvocationGraph: @unchecked Sendable {
    let graph: CFGGraph
    let blockEntries: [CFGGraph.NodeKey: NodeEntries]
    let callSites: [CFGGraph.NodeKey: CallSite]
    let traceMarks: TraceMarks
    let functionEntry: UInt64?
    let coverage: GraphCoverage
    let entries: Swift.Range<Int>
}

private enum GraphCoverage {
    case complete
    case truncated(shown: Int, total: Int)
}

private struct InvocationGraphBuilder {
    private(set) var blockEntries: [CFGGraph.NodeKey: NodeEntries] = [:]
    private(set) var callSites: [CFGGraph.NodeKey: CallSite] = [:]
    private(set) var firstBlockAddress: UInt64?
    private var blocks: [CFGGraph.NodeKey: TraceEntry] = [:]
    private var callKeys: [CallSiteKey: CFGGraph.NodeKey] = [:]
    private var edgeCounts: [CFGGraph.NodeKey: [CFGGraph.NodeKey: Int]] = [:]
    private var entryKey: CFGGraph.NodeKey?
    private var previousKey: CFGGraph.NodeKey?
    private var previousBlockAddress: UInt64?

    mutating func visitBlock(_ entry: TraceEntry, at index: Int) {
        let key = CFGGraph.nodeKey(address: entry.blockAddress, section: 0)
        if blocks[key] == nil {
            blocks[key] = entry
        }
        if firstBlockAddress == nil {
            firstBlockAddress = entry.blockAddress
        }
        blockEntries[key, default: NodeEntries(first: index, last: index, visits: 0)].record(index)
        previousBlockAddress = entry.blockAddress
        follow(to: key)
    }

    mutating func visitCall(at position: Int, in calls: TraceFunctionCalls) {
        let siteKey = CallSiteKey(site: previousBlockAddress, functionNameID: calls.functionNameID(ofCallAt: position))
        let key = callKeys[siteKey] ?? CFGGraph.nodeKey(address: UInt64.max - UInt64(callKeys.count), section: 0)
        callKeys[siteKey] = key
        let call = calls[position]
        callSites[key, default: CallSite(functionName: call.functionName, site: previousBlockAddress ?? 0, firstStart: call.startIndex)]
            .record(entryCount: call.entryCount)
        follow(to: key)
    }

    func graph() -> CFGGraph {
        var nodes: [CFGGraph.NodeKey: CFGGraph.Node] = [:]
        for (key, entry) in blocks {
            nodes[key] = CFGGraph.Node(
                key: key, address: entry.blockAddress, name: entry.blockName, size: entry.blockSize,
                visitCount: blockEntries[key]!.visits, section: 0)
        }
        for (key, site) in callSites {
            nodes[key] = CFGGraph.Node(
                key: key, address: site.site, name: site.functionName, size: 0, visitCount: site.invocations, section: 0)
        }
        let edges = edgeCounts.flatMap { from, targets in
            targets.map { to, count in CFGGraph.Edge(from: from, to: to, count: count) }
        }
        var graph = CFGGraph(nodes: nodes, edges: edges, entryKey: entryKey ?? CFGGraph.empty.entryKey)
        graph.layout()
        return graph
    }

    private mutating func follow(to key: CFGGraph.NodeKey) {
        if let previousKey {
            edgeCounts[previousKey, default: [:]][key, default: 0] += 1
        } else {
            entryKey = key
        }
        previousKey = key
    }
}

private struct NodeEntries {
    let first: Int
    var last: Int
    var visits: Int

    mutating func record(_ index: Int) {
        last = index
        visits += 1
    }
}

private struct CallSite {
    let functionName: String
    let site: UInt64
    let firstStart: Int
    var invocations = 0
    var entryCount = 0

    mutating func record(entryCount count: Int) {
        invocations += 1
        entryCount += count
    }
}

private struct CallSiteKey: Hashable {
    let site: UInt64?
    let functionNameID: Int
}

private struct ReadBatch {
    let span: Swift.Range<Int>
    let ranges: [Swift.Range<Int>]
}
