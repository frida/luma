import LumaCore
import SwiftUI

struct PatternDecodeView: View {
    let data: Data
    let baseAddress: UInt64?
    let sessionID: UUID?
    let engine: Engine
    @Binding var placements: [PatternPlacement]
    var sizing: PatternDecodeSizing = .capped
    var memoryWriter: ((_ bytes: [UInt8], _ address: UInt64) async throws -> Void)? = nil
    var onTruncated: (() -> Void)? = nil
    var onReread: (() -> Void)? = nil
    var continuedBy = Data()
    var continuation: FrameContinuation? = nil
    var openEvent: (RuntimeEvent.ID) -> Void = { _ in }

    static let riseOntoTextLine = TreeMetrics.inset + HexMetrics.regular.slackAboveText

    @State private var summaries: [String: PatternSummary] = [:]
    @State private var describeProblem: String?
    @State private var results: [PatternPlacement.ID: PlacementResult] = [:]
    @State private var locations: [UUID: PatternLocation] = [:]
    @State private var annotations: [HexAnnotation] = []
    @State private var caret = 0
    @State private var selectedNodeID: UUID?
    @State private var expanded: Set<UUID> = []
    @State private var visualizations: [UUID: NodeVisualization] = [:]
    @State private var edits: [UUID: DecodedValueEdit] = [:]
    @State private var editingNodeID: UUID?
    @State private var writeProblem: String?
    @State private var openVisualizer: UUID?
    @State private var callOutcome: CallOutcome?
    @State private var browsingSource: PatternSource?
    @State private var availableWidth: CGFloat?
    @FocusState private var isTreeFocused: Bool
    @Environment(\.hexUsesCompactLayout) private var isCompactWidth

    private var canDecode: Bool {
        baseAddress != nil && !engine.patterns.placeableSources.isEmpty
    }

    private var describeKey: DescribeKey {
        let target = engine.patternTarget(forSession: sessionID)
        return DescribeKey(sources: engine.patterns.placeableSources, platform: target?.platform, arch: target?.arch)
    }

    private var decodeKey: DecodeKey {
        DecodeKey(
            placements: placements, patterns: placements.map { engine.patterns.source(withID: $0.sourceID) }, data: data,
            continuedBy: continuedBy)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 16) {
                    hexPane
                    if showsTree {
                        treePane.frame(minWidth: 360, maxWidth: 640, alignment: .topLeading)
                    }
                }
                VStack(alignment: .leading, spacing: 6) {
                    hexPane
                    if showsTree {
                        treePane
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if hexWriter != nil {
                HexEditingCaption()
            }
            ForEach([describeProblem, writeProblem].compactMap { $0 }, id: \.self) { problem in
                Text(problem)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }
        }
        .modifier(AvailableWidthReader(sizing: sizing, width: $availableWidth))
        .alignmentGuide(.firstTextBaseline) { [baseline = TreeMetrics.inset + HexMetrics.regular.baseline] _ in baseline }
        .onAppear {
            expanded.formUnion(placements.map(\.id))
        }
        .onChange(of: placements.map(\.id)) { shown, placed in
            expanded.formUnion(Set(placed).subtracting(shown))
        }
        .task(id: describeKey) {
            await describeSources()
        }
        .task(id: decodeKey) {
            await decodePlacements()
        }
    }

    private var showsTree: Bool {
        !placements.isEmpty || continuation != nil
    }

    private var caretLabel: String {
        String(format: "0x%llx", (baseAddress ?? 0) &+ UInt64(caret))
    }

    private var hexPane: some View {
        let layout = hexLayout
        return ScrollViewReader { proxy in
            DecodePane(sizing: sizing, scrollsHorizontally: layout.width > availableWidth ?? .infinity) {
                hexView(bytesPerRow: layout.bytesPerRow)
                    .padding(.top, TreeMetrics.inset)
            }
            .onChange(of: caret) { _, caret in
                proxy.scrollTo(caret / layout.bytesPerRow)
            }
            .onChange(of: emphasis?.range.lowerBound) { _, start in
                if let start {
                    proxy.scrollTo(start / layout.bytesPerRow)
                }
            }
        }
    }

    private var hexLayout: HexLayout {
        let baseAddress = baseAddress ?? 0
        guard sizing == .fill, let availableWidth else {
            return HexLayout(
                byteCount: data.count, baseAddress: baseAddress, isCompactWidth: isCompactWidth, bytesPerRow: HexLayout.widestBytesPerRow)
        }
        return HexLayout.fitting(width: availableWidth, byteCount: data.count, baseAddress: baseAddress, isCompactWidth: isCompactWidth)
    }

    private func hexView(bytesPerRow: Int) -> some View {
        HexView(
            data: data,
            baseAddress: baseAddress ?? 0,
            annotations: annotations,
            dashedAnnotations: continuationMarking.map { [$0] } ?? [],
            emphasis: emphasis,
            onCaretMove: { index in
                caret = index
                selectNode(at: index)
            },
            onWrite: hexWriter,
            bytesPerRow: bytesPerRow
        ) {
            if canDecode {
                Menu("Decode at \(caretLabel) as…") {
                    PlacementItems(
                        sources: engine.patterns.placeableSources, summaries: summaries, recent: engine.placementHistory.recent, caret: caret,
                        place: place, browse: { browsingSource = $0 })
                }
            }
            if let onReread {
                Button("Reread", action: onReread)
            }
        }
        .fixedSize(horizontal: true, vertical: false)
        .popover(item: $browsingSource, arrowEdge: .trailing) { source in
            SidebarBrowserPopover(
                placeholder: "Filter types",
                emptyMessage: "No matching types",
                items: summaries[source.id]?.decodableTypes ?? [],
                groupName: { $0.kind.title },
                title: { $0.name },
                help: { $0.kind.title },
                isDimmed: { _ in false },
                matches: { type, query in type.name.localizedCaseInsensitiveContains(query) },
                onChoose: { type in
                    place(PatternPlacement(sourceID: source.id, typeName: type.name, offset: caret))
                    browsingSource = nil
                }
            )
        }
    }

    private var emphasis: HexAnnotation? {
        guard selectedNodeID != ContinuationRow.id else { return continuationMarking }
        return selectedNodeID.flatMap { locations[$0] }.map(\.annotation)
    }

    private var continuationMarking: HexAnnotation? {
        continuation.map { HexAnnotation(id: ContinuationRow.id, range: 0..<$0.length, color: ContinuationRow.color) }
    }

    private var hexWriter: ((Int, [UInt8]) -> Void)? {
        guard memoryWriter != nil, let baseAddress else { return nil }
        return { offset, bytes in write(bytes, at: baseAddress &+ UInt64(offset)) }
    }

    private func write(_ bytes: [UInt8], at address: UInt64) {
        guard let memoryWriter else { return }
        Task {
            do {
                try await memoryWriter(bytes, address)
                writeProblem = nil
            } catch {
                writeProblem = error.localizedDescription
            }
        }
    }

    private var treePane: some View {
        ScrollViewReader { proxy in
            DecodePane(sizing: sizing) {
                tree
            }
            .onChange(of: selectedNodeID) { _, id in
                if let id {
                    proxy.scrollTo(id)
                }
            }
        }
        .focusable()
        .focusEffectDisabled()
        .focused($isTreeFocused)
        .overlay {
            if isTreeFocused {
                RoundedRectangle(cornerRadius: 5)
                    .strokeBorder(Color.accentColor.opacity(0.5), lineWidth: 3)
                    .allowsHitTesting(false)
            }
        }
        .onKeyPress(keys: [.upArrow, .downArrow, .leftArrow, .rightArrow, .space, .return]) { press in
            navigate(press.key)
        }
    }

    private var tree: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(visibleRows) { row in
                treeRow(row)
            }
        }
        .font(.monospacedContent)
        .padding(TreeMetrics.inset)
    }

    @ViewBuilder
    private func treeRow(_ row: TreeRow) -> some View {
        switch row.kind {
        case .continuation(let continuation):
            ContinuationRow(
                continuation: continuation, highlight: highlight(of: row.id), select: actions(for: row.id).select, openEvent: openEvent)
        case .placement(let placement):
            PlacementRow(
                id: placement.id,
                title: title(of: placement),
                address: (baseAddress ?? 0) &+ UInt64(placement.offset),
                failure: failure(of: placement),
                root: root(of: placement),
                isExpanded: expanded.contains(row.id),
                highlight: highlight(of: row.id),
                visualization: visualizations[row.id],
                isVisualizerOpen: openVisualizer == row.id,
                callOutcome: callOutcome?.rowID == row.id ? callOutcome : nil,
                actions: actions(for: row.id),
                remove: { placements.removeAll { $0.id == placement.id } }
            )
            .equatable()
        case .node(let node):
            NodeRow(
                node: node,
                depth: row.depth,
                isExpandable: row.isExpandable,
                isExpanded: expanded.contains(row.id),
                highlight: highlight(of: row.id),
                color: locations[node.id]?.color,
                visualization: visualizations[node.id],
                isVisualizerOpen: openVisualizer == node.id,
                callOutcome: callOutcome?.rowID == node.id ? callOutcome : nil,
                edit: editState(of: node.id),
                actions: actions(for: row.id)
            )
            .equatable()
        }
    }

    private func editState(of id: UUID) -> NodeEditState {
        guard let edit = edits[id] else { return .fixed }
        return editingNodeID == id ? .editing(initial: edit.text) : .editable
    }

    private func failure(of placement: PatternPlacement) -> String? {
        guard case .failed(let message) = results[placement.id] else { return nil }
        return message
    }

    private func root(of placement: PatternPlacement) -> DecodedPattern? {
        guard case .decoded(let root) = results[placement.id] else { return nil }
        return root
    }

    private func highlight(of id: UUID) -> RowHighlight {
        guard selectedNodeID == id else { return .none }
        return isTreeFocused ? .focused : .unfocused
    }

    private func actions(for id: UUID) -> RowActions {
        RowActions(
            select: {
                selectedNodeID = id
                isTreeFocused = true
            },
            toggle: {
                if expanded.contains(id) {
                    expanded.remove(id)
                } else {
                    expanded.insert(id)
                }
            },
            press: { press(id) },
            showVisualizer: { shown in
                if shown {
                    selectedNodeID = id
                    openVisualizer = id
                } else if openVisualizer == id {
                    openVisualizer = nil
                }
            },
            dismissCallOutcome: {
                if callOutcome?.rowID == id {
                    callOutcome = nil
                }
            },
            beginEdit: { editingNodeID = id },
            commitEdit: { text in try commitEdit(of: id, text: text) },
            cancelEdit: {
                if editingNodeID == id {
                    editingNodeID = nil
                }
            }
        )
    }

    private func commitEdit(of id: UUID, text: String) throws {
        guard let edit = edits[id] else { return }
        let bytes = try edit.bytes(parsing: text)
        editingNodeID = nil
        write(bytes, at: edit.address)
    }

    private func navigate(_ key: KeyEquivalent) -> KeyPress.Result {
        guard editingNodeID == nil else { return .ignored }
        let rows = visibleRows
        guard let current = rows.firstIndex(where: { $0.id == selectedNodeID }) else {
            selectedNodeID = rows.first?.id
            return rows.isEmpty ? .ignored : .handled
        }
        let row = rows[current]
        let isExpanded = expanded.contains(row.id)
        switch key {
        case .upArrow:
            selectedNodeID = rows[max(current - 1, 0)].id
        case .downArrow:
            selectedNodeID = rows[min(current + 1, rows.count - 1)].id
        case .leftArrow:
            if row.isExpandable && isExpanded {
                expanded.remove(row.id)
            } else if let parent = row.parent {
                selectedNodeID = parent
            }
        case .rightArrow:
            if row.isExpandable && !isExpanded {
                expanded.insert(row.id)
            } else if row.isExpandable {
                selectedNodeID = rows[current + 1].id
            }
        default:
            activate(row.id)
        }
        return .handled
    }

    private var visibleRows: [TreeRow] {
        var rows: [TreeRow] = []
        if let continuation {
            rows.append(TreeRow(id: ContinuationRow.id, parent: nil, depth: 0, isExpandable: false, kind: .continuation(continuation)))
        }
        for placement in placements {
            guard case .decoded(let root) = results[placement.id] else {
                rows.append(TreeRow(id: placement.id, parent: nil, depth: 0, isExpandable: false, kind: .placement(placement)))
                continue
            }
            let children = root.visibleChildren
            rows.append(TreeRow(id: placement.id, parent: nil, depth: 0, isExpandable: !children.isEmpty, kind: .placement(placement)))
            if expanded.contains(placement.id) {
                appendRows(for: children, parent: placement.id, depth: 1, to: &rows)
            }
        }
        return rows
    }

    private func appendRows(for nodes: [DecodedPattern], parent: UUID, depth: Int, to rows: inout [TreeRow]) {
        for node in nodes {
            let children = node.visibleChildren
            rows.append(TreeRow(id: node.id, parent: parent, depth: depth, isExpandable: !children.isEmpty, kind: .node(node)))
            if expanded.contains(node.id) {
                appendRows(for: children, parent: node.id, depth: depth + 1, to: &rows)
            }
        }
    }

    private func activate(_ id: UUID) {
        guard let visualization = visualizations[id] else {
            if edits[id] != nil {
                editingNodeID = id
            }
            return
        }
        if case .ready(let ready) = visualization.outcome, visualization.presentation == .inline, ready.isInline {
            press(id)
        } else {
            openVisualizer = openVisualizer == id ? nil : id
        }
    }

    private func press(_ id: UUID) {
        guard let visualization = visualizations[id], case .ready(.button(let function, _)) = visualization.outcome, let baseAddress
        else { return }
        Task {
            do {
                let output = try await engine.call(
                    function, on: visualization.nodeID, of: visualization.placement, in: data + continuedBy, at: baseAddress,
                    forSession: sessionID)
                callOutcome = CallOutcome(rowID: id, text: output.isEmpty ? "No output." : output, isFailure: false)
            } catch {
                callOutcome = CallOutcome(rowID: id, text: error.localizedDescription, isFailure: true)
            }
        }
    }

    private func title(of placement: PatternPlacement) -> String {
        if summaries[placement.sourceID]?.rootType == placement.typeName,
            let source = engine.patterns.source(withID: placement.sourceID)
        {
            return source.name
        }
        return placement.typeName
    }

    private func place(_ placement: PatternPlacement) {
        placements.append(placement)
        engine.placementHistory.note(placement)
    }

    private func selectNode(at index: Int) {
        let hits = locations.values.filter { $0.range.contains(index) }
        guard let innermost = hits.min(by: { ($0.range.count, -$0.ancestors.count) < ($1.range.count, -$1.ancestors.count) }) else {
            if let continuation, index < continuation.length {
                selectedNodeID = ContinuationRow.id
            }
            return
        }
        selectedNodeID = innermost.node.id
        expanded.formUnion(innermost.ancestors)
    }

    private func describeSources() async {
        var described: [String: PatternSummary] = [:]
        for source in engine.patterns.placeableSources {
            do {
                described[source.id] = try await engine.describe(source, forSession: sessionID)
            } catch {
                describeProblem = "\(source.name): \(error.localizedDescription)"
            }
        }
        guard !Task.isCancelled else { return }
        summaries = described
    }

    private func decodePlacements() async {
        guard let baseAddress else { return }
        let data = data + continuedBy
        var results: [PatternPlacement.ID: PlacementResult] = [:]
        for placement in placements {
            do {
                results[placement.id] = .decoded(try await engine.decode(placement, in: data, at: baseAddress, forSession: sessionID))
            } catch {
                results[placement.id] = .failed(error.localizedDescription)
            }
        }
        guard !Task.isCancelled else { return }
        let remap = PatternNodeRemap(from: Self.roots(of: self.results), to: Self.roots(of: results), placements: Set(results.keys))
        self.results = results
        expanded = Set(expanded.compactMap(remap.callAsFunction))
        selectedNodeID = selectedNodeID.flatMap(remap.callAsFunction)
        openVisualizer = openVisualizer.flatMap(remap.callAsFunction)
        callOutcome = nil
        editingNodeID = nil
        locations = locate(results, base: baseAddress)
        annotations = locations.values.filter(\.isLeaf).map(\.annotation)
        visualizations = visualize(results)
        edits = memoryWriter == nil ? [:] : edits(of: locations)
        if results.values.contains(where: \.isTruncated) {
            onTruncated?()
        }
    }

    private static func roots(of results: [PatternPlacement.ID: PlacementResult]) -> [UUID: DecodedPattern] {
        results.compactMapValues { result in
            guard case .decoded(let root) = result else { return nil }
            return root
        }
    }

    private func visualize(_ results: [PatternPlacement.ID: PlacementResult]) -> [UUID: NodeVisualization] {
        var visualized: [UUID: NodeVisualization] = [:]
        for placement in placements {
            guard case .decoded(let root) = results[placement.id] else { continue }
            visualize(root, rowID: placement.id, root: root, placement: placement, into: &visualized)
        }
        return visualized
    }

    private func visualize(
        _ node: DecodedPattern, rowID: UUID, root: DecodedPattern, placement: PatternPlacement,
        into visualized: inout [UUID: NodeVisualization]
    ) {
        if let visualizer = node.visualizer {
            let outcome: NodeVisualization.Outcome
            do {
                outcome = .ready(try PatternVisualization(visualizer, of: node, in: root))
            } catch {
                outcome = .failed(error.localizedDescription)
            }
            visualized[rowID] = NodeVisualization(
                placement: placement, nodeID: node.nodeID, presentation: visualizer.presentation, outcome: outcome)
        }
        for child in node.children {
            visualize(child, rowID: child.id, root: root, placement: placement, into: &visualized)
        }
    }

    private func locate(_ results: [PatternPlacement.ID: PlacementResult], base: UInt64) -> [UUID: PatternLocation] {
        var located: [UUID: PatternLocation] = [:]
        for placement in placements {
            if case .decoded(let root) = results[placement.id] {
                PatternLocation.locateFields(of: root, under: placement.id, base: base, into: &located)
            }
        }
        return located
    }

    private func edits(of locations: [UUID: PatternLocation]) -> [UUID: DecodedValueEdit] {
        let bytes = Array(data)
        var edits: [UUID: DecodedValueEdit] = [:]
        for location in locations.values where location.isLeaf && location.range.upperBound <= bytes.count {
            edits[location.node.id] = DecodedValueEdit(location.node, bytes: bytes[location.range])
        }
        return edits
    }
}

private struct PlacementItems: View {
    static let typeLimit = 8

    let sources: [PatternSource]
    let summaries: [String: PatternSummary]
    let recent: [PatternPlacementHistory.Entry]
    let caret: Int
    let place: (PatternPlacement) -> Void
    let browse: (PatternSource) -> Void

    var body: some View {
        let recentPlacements = recent.compactMap(recentPlacement(for:))
        if !recentPlacements.isEmpty {
            Section("Recent") {
                ForEach(recentPlacements, id: \.placement.typeName) { entry in
                    Button(sources.count > 1 ? "\(entry.placement.typeName) (\(entry.source.name))" : entry.placement.typeName) {
                        place(entry.placement)
                    }
                }
            }
        }
        if sources.count == 1 {
            items(for: sources[0])
        } else {
            ForEach(sources) { source in
                if summaries[source.id] != nil {
                    Menu(source.name) {
                        items(for: source)
                    }
                }
            }
        }
    }

    private func recentPlacement(for entry: PatternPlacementHistory.Entry) -> (source: PatternSource, placement: PatternPlacement)? {
        guard let source = sources.first(where: { $0.id == entry.sourceID }),
            summaries[source.id]?.decodableTypes.contains(where: { $0.name == entry.typeName }) == true
        else { return nil }
        return (source, PatternPlacement(sourceID: source.id, typeName: entry.typeName, offset: caret))
    }

    @ViewBuilder
    private func items(for source: PatternSource) -> some View {
        if let summary = summaries[source.id] {
            if let rootType = summary.rootType {
                Button("Run file") {
                    place(PatternPlacement(sourceID: source.id, typeName: rootType, offset: 0))
                }
                Divider()
            }
            ForEach(summary.decodableTypes.prefix(Self.typeLimit)) { type in
                Button(type.name) {
                    place(PatternPlacement(sourceID: source.id, typeName: type.name, offset: caret))
                }
            }
            if summary.decodableTypes.count > Self.typeLimit {
                Divider()
                Button("All \(summary.decodableTypes.count) types…") {
                    browse(source)
                }
            }
        }
    }
}

private struct TreeRow: Identifiable {
    let id: UUID
    let parent: UUID?
    let depth: Int
    let isExpandable: Bool
    let kind: Kind

    enum Kind {
        case placement(PatternPlacement)
        case node(DecodedPattern)
        case continuation(FrameContinuation)
    }
}

private struct NodeVisualization {
    let placement: PatternPlacement
    let nodeID: UInt
    let presentation: DecodedVisualizer.Presentation
    let outcome: Outcome

    enum Outcome {
        case ready(PatternVisualization)
        case failed(String)
    }
}

private struct CallOutcome: Equatable {
    let rowID: UUID
    let text: String
    let isFailure: Bool
}

enum PatternDecodeSizing {
    case capped
    case fill
}

private struct AvailableWidthReader: ViewModifier {
    let sizing: PatternDecodeSizing
    @Binding var width: CGFloat?

    func body(content: Content) -> some View {
        switch sizing {
        case .capped:
            content
        case .fill:
            content
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self, of: \.size.width) { width = $0 }
        }
    }
}

private struct DecodePane<Content: View>: View {
    let sizing: PatternDecodeSizing
    var scrollsHorizontally = false
    @ViewBuilder let content: Content

    @State private var contentHeight: CGFloat = 0

    var body: some View {
        switch sizing {
        case .capped:
            scrollView
                .frame(height: min(contentHeight, TreeMetrics.cappedPaneHeight))
        case .fill:
            scrollView
                .frame(maxHeight: .infinity, alignment: .top)
        }
    }

    private var scrollView: some View {
        ScrollView(scrollsHorizontally ? [.horizontal, .vertical] : .vertical) {
            content
                .onGeometryChange(for: CGFloat.self, of: \.size.height) { contentHeight = $0 }
        }
    }
}

private enum TreeMetrics {
    static let inset: CGFloat = 4
    static let cappedPaneHeight: CGFloat = 400
    static let rowHeight = HexMetrics.regular.rowHeight
}

private enum RowHighlight {
    case none
    case unfocused
    case focused
}

private struct RowActions {
    let select: () -> Void
    let toggle: () -> Void
    let press: () -> Void
    let showVisualizer: (Bool) -> Void
    let dismissCallOutcome: () -> Void
    let beginEdit: () -> Void
    let commitEdit: (String) throws -> Void
    let cancelEdit: () -> Void
}

private enum NodeEditState: Equatable {
    case fixed
    case editable
    case editing(initial: String)
}

private enum PlacementResult {
    case decoded(DecodedPattern)
    case failed(String)

    var isTruncated: Bool {
        guard case .decoded(let root) = self else { return false }
        return root.status == .truncated
    }
}

private struct DescribeKey: Equatable {
    let sources: [PatternSource]
    let platform: String?
    let arch: String?
}

private struct DecodeKey: Equatable {
    let placements: [PatternPlacement]
    let patterns: [PatternSource?]
    let data: Data
    let continuedBy: Data
}

private struct ContinuationRow: View {
    static let id = UUID()
    static let color = Color.gray

    let continuation: FrameContinuation
    let highlight: RowHighlight
    let select: () -> Void
    let openEvent: (RuntimeEvent.ID) -> Void

    var body: some View {
        HStack(spacing: 6) {
            DisclosureChevron(isExpanded: false, isVisible: false, toggle: {})
            RoundedRectangle(cornerRadius: 2)
                .fill(Self.color)
                .frame(width: 8, height: 8)
            title
                .fontWeight(.semibold)
            Text(continuation.length == 1 ? "1 byte" : "\(continuation.length) bytes")
                .foregroundStyle(.secondary)
            Spacer(minLength: 12)
        }
        .modifier(RowStyle(highlight: highlight, select: select))
    }

    @ViewBuilder
    private var title: some View {
        if let origin = continuation.origin {
            Text(Self.title(linking: origin))
                .environment(\.openURL, OpenURLAction { _ in
                    openEvent(origin.id)
                    return .handled
                })
                .help("Show the event this frame starts in")
        } else {
            Text("Continuation of an earlier frame")
        }
    }

    private static func title(linking origin: FrameContinuation.Origin) -> AttributedString {
        var link = AttributedString("#\(origin.index)")
        link.link = URL(string: "luma-event:origin")
        return AttributedString("Continuation of ") + link
    }
}

private struct PlacementRow: View, Equatable {
    let id: UUID
    let title: String
    let address: UInt64
    let failure: String?
    let root: DecodedPattern?
    let isExpanded: Bool
    let highlight: RowHighlight
    let visualization: NodeVisualization?
    let isVisualizerOpen: Bool
    let callOutcome: CallOutcome?
    let actions: RowActions
    let remove: () -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.title == rhs.title && lhs.address == rhs.address && lhs.failure == rhs.failure
            && lhs.root?.id == rhs.root?.id && lhs.isExpanded == rhs.isExpanded && lhs.highlight == rhs.highlight
            && lhs.isVisualizerOpen == rhs.isVisualizerOpen && lhs.callOutcome == rhs.callOutcome
    }

    var body: some View {
        HStack(spacing: 6) {
            DisclosureChevron(isExpanded: isExpanded, isVisible: failure == nil, toggle: actions.toggle)
            Text(title)
                .fontWeight(.semibold)
                .foregroundStyle(failureStyle(of: root?.status))
            Text(String(format: "@ 0x%llx", address))
                .foregroundStyle(.secondary)
            if let failure = failure ?? root?.originatedFailure {
                Text(failure)
                    .foregroundStyle(.red)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(failure)
            }
            if root?.status == .truncated {
                Text("truncated")
                    .foregroundStyle(.red)
            }
            Spacer(minLength: 12)
            if let root, let visualization {
                VisualizationControl(
                    visualization: visualization, isOpen: isVisualizerOpen, callOutcome: callOutcome, actions: actions
                ) {
                    Text(root.summary)
                        .lineLimit(1)
                }
            }
            Button(action: remove) {
                Image(systemName: "xmark.circle")
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
        }
        .modifier(RowStyle(highlight: highlight, select: actions.select))
    }
}

private struct NodeRow: View, Equatable {
    let node: DecodedPattern
    let depth: Int
    let isExpandable: Bool
    let isExpanded: Bool
    let highlight: RowHighlight
    let color: Color?
    let visualization: NodeVisualization?
    let isVisualizerOpen: Bool
    let callOutcome: CallOutcome?
    let edit: NodeEditState
    let actions: RowActions

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.node.id == rhs.node.id && lhs.depth == rhs.depth && lhs.isExpandable == rhs.isExpandable
            && lhs.isExpanded == rhs.isExpanded && lhs.highlight == rhs.highlight && lhs.color == rhs.color
            && lhs.isVisualizerOpen == rhs.isVisualizerOpen && lhs.callOutcome == rhs.callOutcome && lhs.edit == rhs.edit
    }

    var body: some View {
        HStack(spacing: 6) {
            DisclosureChevron(isExpanded: isExpanded, isVisible: isExpandable, toggle: actions.toggle)
            RoundedRectangle(cornerRadius: 2)
                .fill(color ?? .clear)
                .frame(width: 8, height: 8)
            Text(node.title)
                .fontWeight(.semibold)
                .foregroundStyle(failureStyle(of: node.status))
            Text(node.typeName)
                .foregroundStyle(.secondary)
            if let failure = node.originatedFailure {
                Text(failure)
                    .foregroundStyle(.red)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(failure)
            }
            Spacer(minLength: 12)
            value
        }
        .padding(.leading, CGFloat(depth) * 14)
        .modifier(RowStyle(highlight: highlight, select: actions.select))
        .help(node.comment ?? String(format: "0x%llx", node.address))
    }

    @ViewBuilder
    private var value: some View {
        if case .editing(let initial) = edit {
            NodeValueEditor(initial: initial, commit: actions.commitEdit, cancel: actions.cancelEdit)
        } else if let visualization {
            VisualizationControl(visualization: visualization, isOpen: isVisualizerOpen, callOutcome: callOutcome, actions: actions) {
                summary
            }
        } else {
            summary
        }
    }

    @ViewBuilder
    private var summary: some View {
        if edit == .editable {
            summaryText
                .onTapGesture(count: 2, perform: actions.beginEdit)
                .help("Double-click to change")
        } else {
            summaryText
        }
    }

    private var summaryText: some View {
        Text(node.summary)
            .foregroundStyle(node.status == .truncated ? AnyShapeStyle(.red) : AnyShapeStyle(.foreground))
            .lineLimit(1)
    }
}

private func failureStyle(of status: DecodedStatus?) -> AnyShapeStyle {
    if case .failed? = status {
        return AnyShapeStyle(.red)
    }
    return AnyShapeStyle(.foreground)
}

private struct VisualizationControl<Summary: View>: View {
    let visualization: NodeVisualization
    let isOpen: Bool
    let callOutcome: CallOutcome?
    let actions: RowActions
    @ViewBuilder let summary: Summary

    var body: some View {
        if case .ready(let ready) = visualization.outcome, visualization.presentation == .inline, ready.isInline {
            PatternInlineVisualizationView(visualization: ready, press: actions.press)
                .popover(isPresented: callOutcomeShown, arrowEdge: .bottom) {
                    if let callOutcome {
                        Text(callOutcome.text)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(callOutcome.isFailure ? .red : .primary)
                            .textSelection(.enabled)
                            .padding(10)
                    }
                }
        } else {
            summary
            Button {
                actions.showVisualizer(!isOpen)
            } label: {
                Image(systemName: symbolName)
            }
            .buttonStyle(.borderless)
            .help("Visualize")
            .popover(isPresented: visualizerShown, arrowEdge: .bottom) {
                switch visualization.outcome {
                case .ready(let ready):
                    PatternVisualizationView(visualization: ready)
                case .failed(let message):
                    Text(message)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.red)
                        .padding(10)
                }
            }
        }
    }

    private var symbolName: String {
        guard case .ready(let ready) = visualization.outcome else { return "exclamationmark.triangle" }
        return ready.symbolName
    }

    private var visualizerShown: Binding<Bool> {
        Binding(get: { isOpen }, set: { actions.showVisualizer($0) })
    }

    private var callOutcomeShown: Binding<Bool> {
        Binding(get: { callOutcome != nil }, set: { if !$0 { actions.dismissCallOutcome() } })
    }
}

private struct NodeValueEditor: View {
    let initial: String
    let commit: (String) throws -> Void
    let cancel: () -> Void

    @State private var text = ""
    @State private var problem: String?
    @FocusState private var isFocused: Bool

    var body: some View {
        TextField("", text: $text)
            .textFieldStyle(.roundedBorder)
            .font(.monospacedContent)
            .frame(minWidth: 140)
            .focused($isFocused)
            .onAppear {
                text = initial
                isFocused = true
            }
            .onSubmit {
                do {
                    try commit(text)
                } catch {
                    problem = error.localizedDescription
                }
            }
            #if os(macOS)
                .onExitCommand(perform: cancel)
            #else
                .onChange(of: isFocused) { _, focused in
                    if !focused {
                        cancel()
                    }
                }
            #endif
            .popover(isPresented: problemShown, arrowEdge: .bottom) {
                if let problem {
                    Text(problem)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.red)
                        .padding(10)
                }
            }
    }

    private var problemShown: Binding<Bool> {
        Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })
    }
}

private struct RowStyle: ViewModifier {
    let highlight: RowHighlight
    let select: () -> Void

    func body(content: Content) -> some View {
        content
            .frame(height: TreeMetrics.rowHeight)
            .padding(.trailing, 2)
            .foregroundStyle(highlight == .focused ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
            .background(background, in: RoundedRectangle(cornerRadius: 3))
            .contentShape(Rectangle())
            .onTapGesture(perform: select)
    }

    private var background: Color {
        switch highlight {
        case .none:
            .clear
        case .unfocused:
            Color.secondary.opacity(0.25)
        case .focused:
            .accentColor
        }
    }
}

private struct DisclosureChevron: View {
    let isExpanded: Bool
    let isVisible: Bool
    let toggle: () -> Void

    var body: some View {
        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(.secondary)
            .frame(width: 10)
            .opacity(isVisible ? 1 : 0)
            .contentShape(Rectangle())
            .onTapGesture(perform: toggle)
    }
}

enum PatternPalette {
    private static let colors: [Color] = [.blue, .green, .orange, .purple, .pink, .teal, .yellow, .red]

    static func color(for tint: PatternTint) -> Color {
        switch tint {
        case .palette(let index):
            return colors[index % colors.count]
        case .rgb(let red, let green, let blue):
            return Color(red: Double(red) / 255, green: Double(green) / 255, blue: Double(blue) / 255)
        }
    }
}

extension PatternLocation {
    var color: Color {
        PatternPalette.color(for: tint)
    }

    var annotation: HexAnnotation {
        HexAnnotation(id: node.id, range: range, color: color)
    }
}
