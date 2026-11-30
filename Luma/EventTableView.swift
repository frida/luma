import LumaCore
import SwiftUI

struct EventStreamRow: Identifiable {
    let event: RuntimeEvent
    let summary: EventSummary
    let delta: String?

    var id: RuntimeEvent.ID { event.id }

    var sourceColor: PlatformColor {
        Self.sourcePalette[summary.sourceColor]
    }

    func revised(_ event: RuntimeEvent, engine: Engine) -> EventStreamRow {
        EventStreamRow(event: event, summary: engine.eventSummary(for: event), delta: delta)
    }

    func text(of column: EventColumn) -> String {
        switch column {
        case .index: "#\(summary.index)"
        case .direction: summary.traffic?.arrow ?? ""
        case .time: summary.time
        case .delta: delta ?? ""
        case .process: [summary.process, summary.pid.map { "\($0)" }].compactMap { $0 }.joined(separator: " ")
        case .source: summary.source
        case .summary: summary.summary
        case .size: summary.size.map { $0.formatted() } ?? ""
        }
    }

    func color(of column: EventColumn) -> PlatformColor {
        switch column {
        case .index, .time, .delta, .size: .platformSecondaryLabel
        case .direction: summary.traffic?.color ?? .platformSecondaryLabel
        case .process: .platformLabel
        case .source: sourceColor
        case .summary: summary.level.flatMap(\.summaryColor) ?? .platformLabel
        }
    }

    private static let sourcePalette: [PlatformColor] = [
        .systemBlue, .systemGreen, .systemOrange, .systemPurple, .systemPink, .systemTeal, .systemIndigo, .systemBrown,
    ]
}

struct EventRows {
    private(set) var all: [EventStreamRow] = []
    private(set) var generation = 0
    private(set) var version = 0

    func rows(withIDs ids: Set<RuntimeEvent.ID>) -> [EventStreamRow] {
        all.filter { ids.contains($0.id) }
    }

    func indexes(of ids: Set<RuntimeEvent.ID>) -> IndexSet {
        IndexSet(all.indices.filter { ids.contains(all[$0].id) })
    }

    func indexes(inStreamOf index: Int) -> IndexSet? {
        all[index].event.traffic.map { traffic in
            IndexSet(all.indices.filter { all[$0].event.traffic?.streamID == traffic.streamID })
        }
    }

    mutating func replace(with rows: [EventStreamRow]) {
        all = rows
        generation &+= 1
        version &+= 1
    }

    mutating func slide(dropping evicted: Set<RuntimeEvent.ID>, appending added: [EventStreamRow]) {
        let dropped = all.prefix { evicted.contains($0.id) }.count
        guard dropped > 0 || !added.isEmpty else { return }
        all.removeFirst(dropped)
        all.append(contentsOf: added)
        version &+= 1
    }

    mutating func revise(_ event: RuntimeEvent, engine: Engine) {
        guard let index = all.lastIndex(where: { $0.id == event.id }) else { return }
        all[index] = all[index].revised(event, engine: engine)
        version &+= 1
    }
}

extension RowChanges {
    init(from previous: EventRows, to rows: EventRows) {
        guard rows.generation == previous.generation else {
            kind = .wholesale
            return
        }
        guard rows.version != previous.version else {
            kind = .none
            return
        }
        let dropped = rows.all.first.flatMap { first in previous.all.firstIndex { $0.id == first.id } } ?? previous.all.count
        let kept = previous.all.count - dropped
        kind = .incremental(
            removals: IndexSet(0..<dropped),
            insertions: IndexSet(kept..<rows.all.count),
            reloads: IndexSet((0..<kept).filter { rows.all[$0].event.revision != previous.all[dropped + $0].event.revision }))
    }

    var altersRows: Bool {
        switch kind {
        case .none: false
        case .incremental, .wholesale: true
        }
    }
}

enum EventColumn: String, CaseIterable {
    case index
    case direction
    case time
    case delta
    case process
    case source
    case summary
    case size

    static let compact: [EventColumn] = [.index, .direction, .time, .summary]

    var title: String {
        switch self {
        case .index: "#"
        case .direction: ""
        case .time: "Time"
        case .delta: "Δ"
        case .process: "Process"
        case .source: "Source"
        case .summary: "Summary"
        case .size: "Size"
        }
    }

    var alignment: NSTextAlignment {
        switch self {
        case .index, .delta, .size: .right
        case .direction: .center
        case .time, .process, .source, .summary: .left
        }
    }

    var characters: Int {
        switch self {
        case .index: 6
        case .direction: 2
        case .time: 12
        case .delta: 8
        case .process: 18
        case .source: 14
        case .summary: 48
        case .size: 8
        }
    }
}

struct EventTableActions {
    var select: (Set<RuntimeEvent.ID>) -> Void
    var scrolledAway: () -> Void
    var copy: ([RuntimeEvent]) -> Void
    var eventMenuItems: (RuntimeEvent) -> [InstrumentEventMenuItem]

    func menuItems(
        for event: RuntimeEvent, copying copied: [RuntimeEvent], selectStream: @escaping () -> Void
    ) -> [InstrumentEventMenuItem] {
        let copy = InstrumentEventMenuItem(title: "Copy", systemImage: "doc.on.doc", role: .normal) { self.copy(copied) }
        let stream = event.traffic.map { _ in
            InstrumentEventMenuItem(title: "Select Stream", systemImage: "arrow.left.arrow.right", role: .normal, action: selectStream)
        }
        return [copy] + (stream.map { [$0] } ?? []) + eventMenuItems(event)
    }
}

extension RuntimeEvent.Traffic.Kind {
    var color: PlatformColor {
        switch self {
        case .sent: PlatformColor(red: 0.42, green: 0.53, blue: 0.70, alpha: 1)
        case .received: .systemGreen
        case .opened, .closed: .platformSecondaryLabel
        }
    }
}

extension ConsoleLevel {
    fileprivate var summaryColor: PlatformColor? {
        switch self {
        case .error: .systemRed
        case .warning: .systemOrange
        case .info, .debug: nil
        }
    }
}

#if os(macOS)

struct EventTableView: NSViewRepresentable {
    let rows: EventRows
    let selectedIDs: Set<RuntimeEvent.ID>
    let isLive: Bool
    let columns: [EventColumn]
    let focus: RowsFocus
    let actions: EventTableActions

    func makeCoordinator() -> EventTableController {
        EventTableController(actions: actions)
    }

    func makeNSView(context: Context) -> NSScrollView {
        context.coordinator.makeScrollView(focus: focus)
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.update(rows: rows, selectedIDs: selectedIDs, isLive: isLive, columns: columns, actions: actions)
    }
}

@MainActor
final class EventTableController: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
    private var rows = EventRows()
    private var actions: EventTableActions
    private var selectedIDs: Set<RuntimeEvent.ID> = []
    private var isLive = false
    private let tableView = RowsTableView()
    private var isRestoringSelection = false

    init(actions: EventTableActions) {
        self.actions = actions
    }

    func makeScrollView(focus: RowsFocus) -> NSScrollView {
        tableView.style = .plain
        tableView.backgroundColor = .clear
        tableView.intercellSpacing = NSSize(width: Self.columnSpacing, height: 0)
        tableView.rowHeight = InstrumentLayout.Metrics.page.rowHeight
        tableView.allowsMultipleSelection = true
        tableView.allowsColumnReordering = false
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.doubleAction = #selector(activateClickedRow)
        tableView.menu = makeMenu()
        tableView.onActivateSelection = { [weak self] in self?.activateSelectedRow() }
        tableView.onCopy = { [weak self] in self?.copySelectedRows() }
        tableView.onCancel = { [weak self] in self?.clearSelection() }
        focus.focusRows = { [weak self] in self?.focusRows() }
        for column in EventColumn.allCases {
            tableView.addTableColumn(makeColumn(column))
        }
        let header = NSTableHeaderView()
        header.frame.size.height = InstrumentLayout.Metrics.page.tableHeaderHeight
        tableView.headerView = header

        let scrollView = NSScrollView()
        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        NotificationCenter.default.addObserver(
            self, selector: #selector(userScrolled), name: NSScrollView.didLiveScrollNotification, object: scrollView)
        return scrollView
    }

    func update(
        rows newRows: EventRows, selectedIDs newSelectedIDs: Set<RuntimeEvent.ID>, isLive newIsLive: Bool,
        columns: [EventColumn], actions newActions: EventTableActions
    ) {
        show(columns)
        let changes = RowChanges(from: rows, to: newRows)
        let startsFollowing = newIsLive && !isLive
        rows = newRows
        actions = newActions
        isLive = newIsLive
        isRestoringSelection = true
        switch changes.kind {
        case .none:
            break
        case .wholesale:
            tableView.reloadData()
            showSelection(of: newSelectedIDs)
            revealSelection()
        case .incremental(let removals, let insertions, let reloads):
            tableView.apply(removals: removals, insertions: insertions, reloads: reloads)
        }
        if newSelectedIDs != selectedIDs {
            showSelection(of: newSelectedIDs)
            revealSelection()
        }
        isRestoringSelection = false
        if isLive && (startsFollowing || changes.altersRows) {
            scrollToEnd()
        }
    }

    private static let columnSpacing: CGFloat = 8

    private func show(_ columns: [EventColumn]) {
        let toggled = tableView.tableColumns.filter {
            $0.isHidden == columns.contains(EventColumn(rawValue: $0.identifier.rawValue)!)
        }
        guard !toggled.isEmpty else { return }
        for tableColumn in toggled {
            tableColumn.isHidden.toggle()
        }
        tableView.sizeToFit()
    }

    private func makeColumn(_ column: EventColumn) -> NSTableColumn {
        let tableColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(column.rawValue))
        tableColumn.title = column.title
        tableColumn.headerCell.alignment = column.alignment
        tableColumn.width = RowTextCell.width(ofCharacters: column.characters)
        tableColumn.minWidth = RowTextCell.width(ofCharacters: min(column.characters, WidgetRowsMetrics.minimumColumnCharacters))
        tableColumn.resizingMask = column == .summary ? [.autoresizingMask, .userResizingMask] : .userResizingMask
        return tableColumn
    }

    private func showSelection(of ids: Set<RuntimeEvent.ID>) {
        selectedIDs = ids
        tableView.selectRowIndexes(rows.indexes(of: ids), byExtendingSelection: false)
    }

    private func revealSelection() {
        if let first = tableView.selectedRowIndexes.first {
            tableView.scrollRowToVisible(first)
        }
    }

    private func scrollToEnd() {
        guard !rows.all.isEmpty else { return }
        tableView.scrollRowToVisible(rows.all.count - 1)
    }

    @objc private func userScrolled() {
        guard isLive, tableView.visibleRect.maxY < tableView.bounds.maxY - tableView.rowHeight else { return }
        actions.scrolledAway()
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        rows.all.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row index: Int) -> NSView? {
        guard let tableColumn else { return nil }
        let row = rows.all[index]
        switch EventColumn(rawValue: tableColumn.identifier.rawValue)! {
        case .source:
            let cell = tableView.reused(EventSourceCell.self, as: EventSourceCell.identifier) { EventSourceCell() }
            cell.show(row.summary.source, color: row.sourceColor)
            return cell
        case .process:
            let cell = textCell(in: tableView)
            if let pid = row.summary.pid {
                cell.show(row.summary.process ?? "", secondary: "\(pid)")
            } else {
                cell.show(row.text(of: .process), alignment: EventColumn.process.alignment)
            }
            return cell
        case let column:
            let cell = textCell(in: tableView)
            cell.show(row.text(of: column), alignment: column.alignment, color: row.color(of: column))
            return cell
        }
    }

    private func textCell(in tableView: NSTableView) -> RowTextCell {
        tableView.reused(RowTextCell.self, as: RowTextCell.identifier) { RowTextCell() }
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !isRestoringSelection else { return }
        selectedIDs = Set(tableView.selectedRowIndexes.map { rows.all[$0].id })
        actions.select(selectedIDs)
    }

    @objc private func activateClickedRow() {
        guard tableView.clickedRow >= 0 else { return }
        selectStream(of: tableView.clickedRow)
    }

    private func activateSelectedRow() {
        guard tableView.selectedRow >= 0 else { return }
        selectStream(of: tableView.selectedRow)
    }

    private func selectStream(of index: Int) {
        guard let stream = rows.indexes(inStreamOf: index) else { return }
        tableView.selectRowIndexes(stream, byExtendingSelection: false)
    }

    private func clearSelection() {
        isRestoringSelection = true
        showSelection(of: [])
        isRestoringSelection = false
        actions.select([])
    }

    private func copySelectedRows() {
        guard !tableView.selectedRowIndexes.isEmpty else { return }
        actions.copy(selectedEvents)
    }

    private var selectedEvents: [RuntimeEvent] {
        tableView.selectedRowIndexes.map { rows.all[$0].event }
    }

    private func focusRows() {
        tableView.window?.makeFirstResponder(tableView)
        guard tableView.selectedRowIndexes.isEmpty, !rows.all.isEmpty else { return }
        tableView.selectRowIndexes([rows.all.count - 1], byExtendingSelection: false)
        tableView.scrollRowToVisible(rows.all.count - 1)
    }

    private func makeMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self
        return menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let row = tableView.clickedRow
        guard row >= 0 else { return }
        let event = rows.all[row].event
        let copied = tableView.selectedRowIndexes.contains(row) ? selectedEvents : [event]
        menu.add(eventItems: actions.menuItems(for: event, copying: copied) { [weak self] in self?.selectStream(of: row) })
    }
}

extension NSMenu {
    convenience init(eventItems items: [InstrumentEventMenuItem]) {
        self.init()
        autoenablesItems = false
        add(eventItems: items)
    }

    func add(eventItems items: [InstrumentEventMenuItem]) {
        for item in items {
            let action = EventMenuAction(item.action)
            let menuItem = NSMenuItem(title: item.title, action: #selector(EventMenuAction.run), keyEquivalent: "")
            menuItem.target = action
            menuItem.representedObject = action
            menuItem.image = item.systemImage.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
            addItem(menuItem)
        }
    }
}

private final class EventMenuAction: NSObject {
    private let action: () -> Void

    init(_ action: @escaping () -> Void) {
        self.action = action
    }

    @objc func run() {
        action()
    }
}

private final class EventSourceCell: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("source")

    private let badge = NSView()
    private let label = NSTextField(labelWithString: "")
    private var color = NSColor.labelColor

    init() {
        super.init(frame: .zero)
        label.font = .preferredFont(forTextStyle: .caption2)
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        badge.wantsLayer = true
        badge.layer?.cornerRadius = 4
        for view in [badge, label] {
            view.translatesAutoresizingMaskIntoConstraints = false
        }
        addSubview(badge)
        badge.addSubview(label)
        textField = label
        NSLayoutConstraint.activate([
            badge.leadingAnchor.constraint(equalTo: leadingAnchor),
            badge.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
            badge.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.leadingAnchor.constraint(equalTo: badge.leadingAnchor, constant: 6),
            label.trailingAnchor.constraint(equalTo: badge.trailingAnchor, constant: -6),
            label.topAnchor.constraint(equalTo: badge.topAnchor, constant: 1),
            label.bottomAnchor.constraint(equalTo: badge.bottomAnchor, constant: -1),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError()
    }

    func show(_ source: String, color: NSColor) {
        label.stringValue = source
        self.color = color
        paint()
    }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { paint() }
    }

    private func paint() {
        let shown = backgroundStyle == .emphasized ? NSColor.alternateSelectedControlTextColor : color
        label.textColor = shown
        badge.layer?.backgroundColor = shown.withAlphaComponent(0.15).cgColor
    }
}

#else

struct EventTableView: UIViewRepresentable {
    let rows: EventRows
    let selectedIDs: Set<RuntimeEvent.ID>
    let isLive: Bool
    let columns: [EventColumn]
    let focus: RowsFocus
    let actions: EventTableActions

    func makeCoordinator() -> EventTableController {
        EventTableController(actions: actions)
    }

    func makeUIView(context: Context) -> UITableView {
        context.coordinator.makeTableView(focus: focus)
    }

    func updateUIView(_ tableView: UITableView, context: Context) {
        context.coordinator.update(
            rows: rows,
            selectedIDs: selectedIDs,
            isLive: isLive,
            columns: columns,
            actions: actions)
    }
}

@MainActor
final class EventTableController: NSObject, UITableViewDataSource, UITableViewDelegate {
    private var rows = EventRows()
    private var actions: EventTableActions
    private var selectedIDs: Set<RuntimeEvent.ID> = []
    private var isLive = false
    private var columns: [EventColumn] = []
    private let tableView = UITableView(frame: .zero, style: .plain)

    init(actions: EventTableActions) {
        self.actions = actions
    }

    func makeTableView(focus: RowsFocus) -> UITableView {
        tableView.backgroundColor = .clear
        tableView.rowHeight = InstrumentLayout.Metrics.page.rowHeight
        tableView.sectionHeaderHeight = InstrumentLayout.Metrics.page.tableHeaderHeight
        tableView.sectionHeaderTopPadding = 0
        tableView.allowsMultipleSelection = true
        tableView.keyboardDismissMode = .onDrag
        tableView.dataSource = self
        tableView.delegate = self
        tableView.register(RowColumnsCell.self, forCellReuseIdentifier: RowColumnsCell.identifier)
        focus.focusRows = { [weak self] in _ = self?.tableView.becomeFirstResponder() }
        return tableView
    }

    func update(
        rows newRows: EventRows, selectedIDs newSelectedIDs: Set<RuntimeEvent.ID>, isLive newIsLive: Bool,
        columns newColumns: [EventColumn], actions newActions: EventTableActions
    ) {
        let changes = RowChanges(from: rows, to: newRows)
        let startsFollowing = newIsLive && !isLive
        let columnsChanged = newColumns != columns
        rows = newRows
        actions = newActions
        isLive = newIsLive
        columns = newColumns
        switch (changes.kind, columnsChanged) {
        case (.wholesale, _), (_, true):
            tableView.reloadData()
            showSelection(of: newSelectedIDs)
            revealSelection()
        case (.incremental(let removals, let insertions, let reloads), false):
            tableView.apply(removals: removals, insertions: insertions, reloads: reloads)
        case (.none, false):
            break
        }
        if newSelectedIDs != selectedIDs {
            showSelection(of: newSelectedIDs)
            revealSelection()
        }
        if isLive && (startsFollowing || changes.altersRows) {
            scrollToEnd()
        }
    }

    private var shares: [CGFloat] {
        columns.map { CGFloat($0.characters) }
    }

    private func showSelection(of ids: Set<RuntimeEvent.ID>) {
        selectedIDs = ids
        select(rows.indexes(of: ids))
    }

    private func select(_ indexes: IndexSet) {
        for selected in tableView.indexPathsForSelectedRows ?? [] where !indexes.contains(selected.row) {
            tableView.deselectRow(at: selected, animated: false)
        }
        for index in indexes {
            tableView.selectRow(at: IndexPath(row: index, section: 0), animated: false, scrollPosition: .none)
        }
    }

    private func revealSelection() {
        if let first = tableView.indexPathsForSelectedRows?.min() {
            tableView.scrollToRow(at: first, at: .none, animated: false)
        }
    }

    private func scrollToEnd() {
        guard !rows.all.isEmpty else { return }
        tableView.scrollToRow(at: IndexPath(row: rows.all.count - 1, section: 0), at: .bottom, animated: false)
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        let visibleBottom = scrollView.contentOffset.y + scrollView.bounds.height - scrollView.adjustedContentInset.bottom
        guard isLive, scrollView.isDragging, visibleBottom < scrollView.contentSize.height - tableView.rowHeight else { return }
        actions.scrolledAway()
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        rows.all.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: RowColumnsCell.identifier, for: indexPath) as! RowColumnsCell
        let row = rows.all[indexPath.row]
        cell.columns.show(
            columns.map { RowColumnsView.Cell(text: row.text(of: $0), alignment: $0.alignment, color: row.color(of: $0)) },
            shares: shares)
        return cell
    }

    func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
        let header = RowColumnsView()
        header.backgroundColor = .systemBackground
        header.show(columns.map { RowColumnsView.Cell(text: $0.title, alignment: $0.alignment, color: .secondaryLabel) }, shares: shares)
        return header
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        select([indexPath.row])
        reportSelection()
    }

    func tableView(_ tableView: UITableView, didDeselectRowAt indexPath: IndexPath) {
        reportSelection()
    }

    private func selectStream(of index: Int) {
        guard let stream = rows.indexes(inStreamOf: index) else { return }
        select(stream)
        reportSelection()
    }

    private func reportSelection() {
        selectedIDs = Set(selectedIndexes.map { rows.all[$0].id })
        actions.select(selectedIDs)
    }

    private var selectedIndexes: IndexSet {
        IndexSet((tableView.indexPathsForSelectedRows ?? []).map(\.row))
    }

    func tableView(
        _ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath, point: CGPoint
    ) -> UIContextMenuConfiguration? {
        let row = indexPath.row
        let event = rows.all[row].event
        let selected = selectedIndexes
        let copied = selected.contains(row) ? selected.map { rows.all[$0].event } : [event]
        let items = actions.menuItems(for: event, copying: copied) { [weak self] in self?.selectStream(of: row) }
        return UIContextMenuConfiguration(actionProvider: { _ in UIMenu(eventItems: items) })
    }
}

extension UIMenu {
    convenience init(eventItems items: [InstrumentEventMenuItem]) {
        self.init(
            children: items.map { item in
                UIAction(
                    title: item.title, image: item.systemImage.flatMap { UIImage(systemName: $0) },
                    attributes: item.role == .destructive ? .destructive : []
                ) { _ in item.action() }
            })
    }
}

#endif
