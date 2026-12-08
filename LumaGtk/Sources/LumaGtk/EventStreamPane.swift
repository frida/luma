import Adw
import CGtk
import Foundation
import GLibObject
import Gdk
import Gtk
import LumaCore
import Observation

@MainActor
final class EventStreamPane {
    let widget = Adw.BreakpointBin()

    private weak var engine: Engine?
    private let column: Box
    private let toggleButton: Button
    private let collapseCaretButton: Button
    private let collapsedBar: Box
    private let statusLabel: Label
    private let toolbar: EventToolbar
    private let headerSeparator: Separator
    private let sourceFilterButton: MenuButton
    private let processFilterButton: MenuButton
    private let searchEntry: Entry
    private let pauseButton: ToggleButton
    private let overflowMenuButton: MenuButton
    private let copyEventsButton: Button
    private let clearEventsButton: Button
    private let soundEventsToggle: CheckButton
    private var positionChecks: [EventStreamPosition: CheckButton] = [:]
    private let liveIndicatorBox: Box
    private let liveDot: Label
    private let liveLabel: Label
    private let content: Paned
    private let scroll: ScrolledWindow
    private let listOverlay: Overlay
    private let listBin = Adw.BreakpointBin()
    private let notShownLabel = Label(str: "")
    private let eventTable: ColumnView
    private let eventModel = StringList(strings: nil)
    private let eventSelection: MultiSelection
    private var isSplicingRows = false
    private var listedIDs: Set<UUID> = []
    private var isPointerDown = false
    private var streamClickedOpen: Int?
    private let modeToggles = Adw.ToggleGroup()
    private let modePages = Stack()
    private let conversationView = ConversationView()
    private let showHiddenButton = Button()
    private var mode = LumaAppState.shared.eventStreamMode
    private let detailPane: Box
    private let detailSummary: Box
    private let detailModel = StringList(strings: nil)
    private let detailList: ListView
    private var detailEvents: [RuntimeEvent] = []
    private var itemOwners: [UnsafeMutableRawPointer: [AnyObject]] = [:]
    private var builtOwners: [AnyObject] = []
    private var awaitingContinuation: [UnsafeMutableRawPointer: (event: RuntimeEvent, decode: PatternDecodeView)] = [:]
    private var isDetailPlaced = false
    private var dividerPositionToRestore: Int?
    private var otherOrientationDividerPosition: Int?
    private var columnsHiddenWhenNarrow: [ColumnViewColumn] = []
    private let emptyStateBox: Box
    private let emptyStateTitle: Label
    private let emptyStateSubtitle: Label
    private let pendingPillButton: Button

    var onNavigateToHook: ((UUID, UUID, UUID) -> Void)?
    var onCollapsedChanged: ((Bool) -> Void)?
    var onPositionChosen: ((EventStreamPosition) -> Void)?

    var collapsed: Bool { isCollapsed }

    private var isCollapsed: Bool = true
    private var isPaused: Bool = false
    private var pendingNewEvents: Int = 0
    private var lastSeenTotal: Int = 0
    private let eventRate = EventRate()
    private var activityStrip: ShaderEffect?
    private var activityThemeToken: gulong = 0
    private let collapsedHeightRequest: Int = 36
    private let expandedHeightRequest: Int = 160
    private var minimumWidth: Int = 320

    private var displayedEvents: [RuntimeEvent] = []
    private var rows: [RuntimeEvent] = []

    private var filter = EventFilter()

    init() {
        column = Box(orientation: .vertical, spacing: 0)
        column.add(cssClass: "event-stream-pane")
        widget.set(child: WidgetRef(column))
        widget.setSizeRequest(width: minimumWidth, height: collapsedHeightRequest)

        collapsedBar = Box(orientation: .horizontal, spacing: 8)
        collapsedBar.marginStart = 4
        collapsedBar.marginEnd = 12
        collapsedBar.marginTop = 4
        collapsedBar.marginBottom = 4
        collapsedBar.setSizeRequest(width: -1, height: 28)
        column.append(child: collapsedBar)

        toggleButton = Button()
        toggleButton.label = "▲  Show Event Stream"
        toggleButton.hasFrame = false
        toggleButton.add(cssClass: "luma-event-stream-toggle")
        collapsedBar.append(child: toggleButton)

        statusLabel = Label(str: "")
        statusLabel.halign = .start
        statusLabel.hexpand = true
        collapsedBar.append(child: statusLabel)

        sourceFilterButton = MenuButton()
        sourceFilterButton.label = "All Sources"
        sourceFilterButton.add(cssClass: "flat")
        for choice in EventStreamMode.allCases {
            let toggle = Adw.Toggle()
            toggle.name = choice.rawValue
            toggle.iconName = Self.iconName(of: choice)
            toggle.tooltip = choice.title
            modeToggles.add(toggle: toggle)
        }
        modeToggles.activeName = mode.rawValue
        modeToggles.valign = .center

        processFilterButton = MenuButton()
        processFilterButton.label = "All Processes"
        processFilterButton.add(cssClass: "flat")

        showHiddenButton.add(cssClass: "flat")
        showHiddenButton.tooltipText = "Show the streams whose columns were closed"
        showHiddenButton.visible = false

        searchEntry = Entry()
        searchEntry.placeholderText = "Search\u{2026}"
        searchEntry.setSizeRequest(width: 200, height: -1)

        liveIndicatorBox = Box(orientation: .horizontal, spacing: 6)
        liveIndicatorBox.valign = .center
        liveDot = Label(str: "●")
        liveDot.add(cssClass: "luma-live-dot")
        liveDot.valign = .center
        liveLabel = Label(str: "Live")
        liveLabel.add(cssClass: "dim-label")
        liveLabel.add(cssClass: "caption")
        liveIndicatorBox.append(child: liveDot)
        liveIndicatorBox.append(child: liveLabel)

        pauseButton = ToggleButton()
        pauseButton.label = "Pause"
        pauseButton.add(cssClass: "flat")

        copyEventsButton = Button(label: "Copy Events")
        copyEventsButton.add(cssClass: "flat")
        copyEventsButton.tooltipText = "Copy the events shown as text"

        clearEventsButton = Button(label: "Clear Events")
        clearEventsButton.add(cssClass: "flat")
        clearEventsButton.add(cssClass: "luma-menu-destructive")

        soundEventsToggle = CheckButton(label: "Sound Events")
        soundEventsToggle.add(cssClass: "flat")
        soundEventsToggle.tooltipText = "Sound a note as events arrive"

        let overflowBox = Box(orientation: .vertical, spacing: 2)
        overflowBox.marginStart = 6
        overflowBox.marginEnd = 6
        overflowBox.marginTop = 6
        overflowBox.marginBottom = 6
        overflowBox.append(child: soundEventsToggle)
        overflowBox.append(child: copyEventsButton)
        overflowBox.append(child: clearEventsButton)

        let overflowPopover = Popover()
        overflowPopover.autohide = true
        overflowPopover.set(child: overflowBox)

        overflowMenuButton = MenuButton()
        overflowMenuButton.set(iconName: "view-more-symbolic")
        overflowMenuButton.hasFrame = false
        overflowMenuButton.add(cssClass: "flat")
        overflowMenuButton.tooltipText = "More actions"
        overflowMenuButton.set(popover: overflowPopover)

        collapseCaretButton = Button()
        collapseCaretButton.set(iconName: "go-down-symbolic")
        collapseCaretButton.add(cssClass: "flat")
        collapseCaretButton.tooltipText = "Hide the event stream"

        toolbar = EventToolbar(
            modeToggles: modeToggles, sourceFilter: sourceFilterButton, processFilter: processFilterButton, showHidden: showHiddenButton,
            search: searchEntry, status: liveIndicatorBox, pause: pauseButton, overflow: overflowMenuButton, overflowBox: overflowBox,
            collapse: collapseCaretButton)
        toolbar.widget.visible = false
        column.insertChildAfter(child: toolbar.widget, sibling: collapsedBar)

        eventSelection = MultiSelection(model: eventModel)
        eventTable = ColumnView(model: eventSelection)
        eventTable.add(cssClass: "data-table")
        eventTable.reorderable = false

        scroll = ScrolledWindow()
        scroll.hexpand = true
        scroll.vexpand = true
        scroll.set(child: eventTable)

        emptyStateBox = Box(orientation: .vertical, spacing: 6)
        emptyStateBox.halign = .center
        emptyStateBox.valign = .center
        emptyStateBox.canTarget = false

        emptyStateTitle = Label(str: "No events yet")
        emptyStateTitle.add(cssClass: "heading")
        emptyStateTitle.halign = .center
        emptyStateBox.append(child: emptyStateTitle)

        emptyStateSubtitle = Label(str: "Events from your sessions will appear here.")
        emptyStateSubtitle.add(cssClass: "dim-label")
        emptyStateSubtitle.halign = .center
        emptyStateSubtitle.justify = .center
        emptyStateSubtitle.wrap = true
        emptyStateBox.append(child: emptyStateSubtitle)

        pendingPillButton = Button(label: "0 new events while paused")
        pendingPillButton.add(cssClass: "luma-event-pending-pill")
        pendingPillButton.halign = .center
        pendingPillButton.valign = .end
        pendingPillButton.marginBottom = 12
        pendingPillButton.visible = false

        headerSeparator = Separator(orientation: .horizontal)
        headerSeparator.visible = false
        column.append(child: headerSeparator)

        let strip = ShaderEffect(fragmentSource: ShaderEffects.eventField, pacing: .slowerWhenSettled)
        activityStrip = strip
        strip.widget.hexpand = true
        strip.widget.setSizeRequest(width: -1, height: 3)
        column.append(child: strip.widget)

        notShownLabel.add(cssClass: "dim-label")
        notShownLabel.add(cssClass: "caption")
        notShownLabel.halign = .start
        notShownLabel.marginStart = 8
        notShownLabel.visible = false
        column.append(child: notShownLabel)

        listOverlay = Overlay()
        listOverlay.hexpand = true
        listOverlay.vexpand = true
        _ = modePages.addNamed(child: scroll, name: EventStreamMode.list.rawValue)
        _ = modePages.addNamed(child: conversationView.widget, name: EventStreamMode.conversations.rawValue)
        modePages.visibleChildName = mode.rawValue
        listOverlay.set(child: WidgetRef(modePages))
        listOverlay.addOverlay(widget: emptyStateBox)
        listOverlay.addOverlay(widget: pendingPillButton)

        detailSummary = Box(orientation: .horizontal, spacing: 10)
        detailSummary.hexpand = true

        let closeDetailButton = Button()
        closeDetailButton.set(iconName: "window-close-symbolic")
        closeDetailButton.add(cssClass: "flat")
        closeDetailButton.add(cssClass: "circular")
        closeDetailButton.tooltipText = "Close"

        let detailHeader = Box(orientation: .horizontal, spacing: 10)
        detailHeader.marginStart = Self.cellInset
        detailHeader.marginEnd = Self.cellInset
        detailHeader.append(child: detailSummary)
        detailHeader.append(child: closeDetailButton)

        let detailFactory = SignalListItemFactory()
        detailList = ListView(model: NoSelection(model: detailModel), factory: detailFactory)
        detailList.add(cssClass: "luma-event-detail")
        detailList.showSeparators = true
        detailList.vscrollPolicy = .natural

        let detailScroll = ScrolledWindow()
        detailScroll.setPolicy(hscrollbarPolicy: .never, vscrollbarPolicy: .automatic)
        detailScroll.hexpand = true
        detailScroll.vexpand = true
        detailScroll.set(child: detailList)

        detailPane = Box(orientation: .vertical, spacing: 0)
        detailPane.append(child: detailHeader)
        detailPane.append(child: detailScroll)
        detailPane.visible = false

        content = Paned(orientation: .horizontal)
        listBin.set(child: WidgetRef(listOverlay))
        listBin.setSizeRequest(width: Self.minimumListWidth, height: Self.minimumListHeight)
        content.startChild = WidgetRef(listBin)
        content.endChild = WidgetRef(detailPane)
        content.resizeStartChild = true
        content.resizeEndChild = true
        content.shrinkStartChild = false
        content.shrinkEndChild = false
        content.vexpand = true
        content.visible = false
        column.append(child: content)

        toggleButton.onClicked { [weak self] _ in
            MainActor.assumeIsolated {
                self?.toggleCollapsed()
            }
        }

        collapseCaretButton.onClicked { [weak self] _ in
            MainActor.assumeIsolated {
                self?.toggleCollapsed()
            }
        }

        searchEntry.onChanged { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.filter.query = (self.searchEntry.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                self.rebuildFiltered()
            }
        }

        pauseButton.onToggled { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.setPaused(self.pauseButton.active)
            }
        }

        pendingPillButton.onClicked { [weak self] _ in
            MainActor.assumeIsolated {
                self?.setPaused(false)
            }
        }

        for scroller in [scroll, conversationView.scroller] {
            let userScroll = EventControllerScroll(flags: .vertical)
            userScroll.onScroll { [weak self] _, _, dy in
                MainActor.assumeIsolated { self?.userScrolled(by: dy) }
                return false
            }
            scroller.add(controller: userScroll)
        }
        addColumns()
        followSelection()
        followConversations()
        showDetailItems(of: detailFactory)

        closeDetailButton.onClicked { [weak self] _ in
            MainActor.assumeIsolated {
                self?.hideDetail()
            }
        }

        soundEventsToggle.onToggled { [weak self] button in
            MainActor.assumeIsolated {
                self?.engine?.eventChime.isEnabled = button.active
            }
        }

        copyEventsButton.onClicked { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.overflowMenuButton.popdown()
                self.copyToClipboard(self.rows)
            }
        }

        clearEventsButton.onClicked { [weak self] _ in
            MainActor.assumeIsolated {
                self?.overflowMenuButton.popdown()
                self?.clearEvents()
            }
        }

        overflowBox.append(child: Separator(orientation: .horizontal))
        appendPositionChoices(to: overflowBox)
        adaptToShape()

        rebuildSourceFilterMenu()
        rebuildProcessFilterMenu()

        if let strip = activityStrip {
            applyStripAppearance(strip)
            activityThemeToken = ThemeWatcher.subscribe(owner: self) { owner in
                if let strip = owner.activityStrip {
                    owner.applyStripAppearance(strip)
                }
            }
        }
    }

    deinit {
        ThemeWatcher.unsubscribe(handlerID: activityThemeToken)
    }

    private func appendPositionChoices(to box: Box) {
        let heading = Label(str: "Position")
        heading.add(cssClass: "dim-label")
        heading.add(cssClass: "caption")
        heading.halign = .start
        heading.marginStart = 6
        heading.marginTop = 4
        box.append(child: heading)

        var group: CheckButton?
        for position in EventStreamPosition.allCases {
            let check = CheckButton(label: position.menuTitle)
            check.add(cssClass: "flat")
            if let group {
                check.set(group: CheckButtonRef(group))
            }
            group = group ?? check
            check.onToggled { [weak self] button in
                MainActor.assumeIsolated {
                    guard let self, button.active else { return }
                    self.overflowMenuButton.popdown()
                    self.onPositionChosen?(position)
                }
            }
            positionChecks[position] = check
            box.append(child: check)
        }
    }

    private func adaptToShape() {
        let stacked = Adw.Breakpoint(condition: Self.stackedCondition)
        stackDetail(when: stacked)

        let narrow = Adw.Breakpoint(condition: Self.narrowCondition)
        stackDetail(when: narrow)

        widget.add(breakpoint: stacked)
        widget.add(breakpoint: narrow)

        let cramped = Adw.Breakpoint(condition: Self.narrowCondition)
        for column in columnsHiddenWhenNarrow {
            cramped.addSetter(object: column, property: "visible", value: GLibObject.Value(false))
        }
        listBin.add(breakpoint: cramped)

        content.onNotifyOrientation { [weak self] _, _ in
            MainActor.assumeIsolated { self?.swapDividerPositions() }
        }
    }

    private static let minimumListWidth = 200
    private static let minimumListHeight = 80

    private static var stackedCondition: Adw.BreakpointCondition {
        let ratio = Int(EventStreamShape.stackedAspectRatio * 100)
        return Adw.BreakpointCondition.parse(
            str: "max-width: \(Int(EventStreamShape.sideBySideWidth) - 1)px or max-aspect-ratio: \(ratio)/100")
    }

    private static var narrowCondition: Adw.BreakpointCondition {
        Adw.BreakpointCondition.parse(str: "max-width: \(Int(EventStreamShape.comfortableListWidth) - 1)px")
    }

    private func stackDetail(when breakpoint: Adw.Breakpoint) {
        let vertical = GLibObject.Value()
        _ = vertical.init_(gType: gtk_orientation_get_type())
        vertical.setEnum(vEnum: Int(GTK_ORIENTATION_VERTICAL.rawValue))
        breakpoint.addSetter(object: content, property: "orientation", value: vertical)
    }

    private func swapDividerPositions() {
        let previous = isDetailPlaced ? content.position : dividerPositionToRestore
        dividerPositionToRestore = otherOrientationDividerPosition
        otherOrientationDividerPosition = previous
        isDetailPlaced = false
        Task { @MainActor [weak self] in self?.placeDetail() }
    }

    private func applyStripAppearance(_ strip: ShaderEffect) {
        let dark = ThemeWatcher.currentAppearance() == .dark
        strip.setScheme(dark ? 0 : 1)
        if dark {
            strip.setClearColor(red: 0.105, green: 0.082, blue: 0.098)
        } else {
            strip.setClearColor(red: 0.980, green: 0.968, blue: 0.958)
        }
    }

    private func reportActivity(totalReceived: Int) {
        guard let rate = eventRate.observe(totalReceived: totalReceived, at: Date.timeIntervalSinceReferenceDate)
        else { return }
        if let strip = activityStrip {
            strip.reportActivity(rate)
        }
        engine?.eventChime.report(activity: rate)
    }

    func attach(engine: Engine) {
        self.engine = engine
        soundEventsToggle.active = engine.eventChime.isEnabled
        lastSeenTotal = engine.eventLog.totalReceived

        engine.eventLog.onEventsAppended = { [weak self] newEvents in
            self?.handleEventsAppended(newEvents)
        }
        engine.eventLog.onEventsCleared = { [weak self] in
            self?.handleEventsCleared()
        }
        engine.eventLog.onEventUpdated = { [weak self] event in
            self?.handleEventUpdated(event)
        }

        syncSnapshot()
        openConversations()
    }

    func setInitialCollapsed(_ value: Bool) {
        guard isCollapsed != value else { return }
        isCollapsed = value
        applyCollapsedState()
        updateBar()
        updatePendingPill()
    }

    func setCollapsed(_ value: Bool) {
        guard isCollapsed != value else { return }
        toggleCollapsed()
    }

    func show(position: EventStreamPosition) {
        positionChecks[position]!.active = true
        collapseCaretButton.visible = position != .window
        toolbar.refresh()
        for other in EventStreamPosition.allCases {
            column.remove(cssClass: Self.positionClass(other))
        }
        column.add(cssClass: Self.positionClass(position))
        minimumWidth = position == .right ? Int(EventStreamShape.rightDockMinimumWidth) : 320
        requestSize()
    }

    private static func positionClass(_ position: EventStreamPosition) -> String {
        "at-\(position.rawValue)"
    }

    private func setPaused(_ paused: Bool) {
        guard isPaused != paused else { return }
        isPaused = paused
        pauseButton.active = paused
        pauseButton.label = paused ? "Resume" : "Pause"
        conversationView.following = paused ? .reader : .newest
        if !paused {
            syncSnapshot()
            pendingNewEvents = 0
            showNewest()
        }
        updateLiveIndicator()
        updatePendingPill()
    }

    private func userScrolled(by dy: Double) {
        if dy < 0 {
            setPaused(true)
            return
        }
        Task { @MainActor [weak self] in
            guard let self, let adjustment = self.shownScroller.vadjustment else { return }
            if adjustment.upper - (adjustment.value + adjustment.pageSize) < Self.bottomZone {
                self.setPaused(false)
            }
        }
    }

    private static let bottomZone = 20.0

    private var shownScroller: ScrolledWindow {
        switch mode {
        case .list: return scroll
        case .conversations: return conversationView.scroller
        }
    }

    private func toggleCollapsed() {
        isCollapsed.toggle()
        applyCollapsedState()
        if !isCollapsed {
            pendingNewEvents = 0
            syncSnapshot()
        }
        updateBar()
        updatePendingPill()
        onCollapsedChanged?(isCollapsed)
    }

    private func applyCollapsedState() {
        requestSize()
        collapsedBar.visible = isCollapsed
        toolbar.widget.visible = !isCollapsed
        headerSeparator.visible = !isCollapsed
        content.visible = !isCollapsed
        showNotShown()
        if isCollapsed {
            column.remove(cssClass: "is-expanded")
        } else {
            column.add(cssClass: "is-expanded")
        }
    }

    private func requestSize() {
        widget.setSizeRequest(width: minimumWidth, height: isCollapsed ? collapsedHeightRequest : expandedHeightRequest)
    }

    private func handleEventsAppended(_ newEvents: ArraySlice<RuntimeEvent>) {
        guard let engine else { return }
        reportActivity(totalReceived: engine.eventLog.totalReceived)
        continueDetail(with: newEvents)

        if isCollapsed || (isPaused && mode == .list) {
            pendingNewEvents += newEvents.count
            lastSeenTotal = engine.eventLog.totalReceived
            if isCollapsed { updateBar() } else { updatePendingPill() }
            return
        }
        if isPaused {
            pendingNewEvents += newEvents.count
        }

        lastSeenTotal = engine.eventLog.totalReceived
        displayedEvents.append(contentsOf: newEvents)
        if displayedEvents.count > engine.eventLog.maxInMemory {
            displayedEvents.removeFirst(displayedEvents.count - engine.eventLog.maxInMemory)
        }

        let admitted = newEvents.filter { engine.admits($0, to: filter) }
        let excess = max(0, rows.count + admitted.count - engine.eventLog.maxInMemory)
        rows.removeFirst(excess)
        spliceRows(at: 0, removing: excess, adding: 0)
        rows.append(contentsOf: admitted)
        spliceRows(at: rows.count - admitted.count, removing: 0, adding: admitted.count)
        showNotShown()

        if !admitted.isEmpty {
            emptyStateBox.visible = false
            showNewest()
        }
        updateBar()
        updatePendingPill()
    }

    private func continueDetail(with arrivals: ArraySlice<RuntimeEvent>) {
        let log = engine!.eventLog
        for (item, awaiting) in awaitingContinuation {
            if log.continuesFrames(placedIn: awaiting.event, in: arrivals) {
                awaiting.decode.setContinuedBy(Data(log.bytesContinuingFrames(placedIn: awaiting.event)))
            }
            if !log.mayContinueFrames(placedIn: awaiting.event) {
                awaitingContinuation[item] = nil
            }
        }
    }

    private func showNotShown() {
        let text = engine?.eventLog.notShown
        notShownLabel.label = text ?? ""
        notShownLabel.visible = !isCollapsed && text != nil
    }

    private func handleEventUpdated(_ event: RuntimeEvent) {
        if let index = displayedEvents.lastIndex(where: { $0.id == event.id }) {
            displayedEvents[index] = event
        }
        if let index = rows.lastIndex(where: { $0.id == event.id }) {
            rows[index] = event
            spliceRows(at: index, removing: 1, adding: 1)
        }
        if let index = detailEvents.firstIndex(where: { $0.id == event.id }) {
            detailEvents[index] = event
            showDetailSummary()
            Self.splicePlaceholders(in: detailModel, at: index, removing: 1, adding: 1)
        }
    }

    private func syncSnapshot() {
        guard let engine else {
            displayedEvents = []
            rebuildFiltered()
            return
        }
        displayedEvents = engine.eventLog.events
        lastSeenTotal = engine.eventLog.totalReceived
        pendingNewEvents = 0
        rebuildProcessFilterMenu()
        rebuildFiltered()
        updatePendingPill()
        showNotShown()
        showNewest()
    }

    private func clearEvents() {
        engine?.clearEventLog()
    }

    private func handleEventsCleared() {
        displayedEvents.removeAll()
        pendingNewEvents = 0
        lastSeenTotal = engine?.eventLog.totalReceived ?? 0
        hideDetail()
        rebuildFiltered()
        updatePendingPill()
    }

    private func rebuildFiltered() {
        let previousCount = rows.count
        rows = engine.map { engine in displayedEvents.filter { engine.admits($0, to: filter) } } ?? []
        listedIDs = Set(detailEvents.map(\.id))
        spliceRows(at: 0, removing: previousCount, adding: rows.count)
        conversationView.show(filter: filter)
        emptyStateBox.visible = rows.isEmpty
        if rows.isEmpty {
            applyEmptyState()
        }
        updateBar()
    }

    private func spliceRows(at position: Int, removing removals: Int, adding additions: Int) {
        guard removals > 0 || additions > 0 else { return }
        isSplicingRows = true
        Self.splicePlaceholders(in: eventModel, at: position, removing: removals, adding: additions)
        keepSelection()
        isSplicingRows = false
    }

    private static func splicePlaceholders(in model: StringList, at position: Int, removing removals: Int, adding additions: Int) {
        "".withCString { blank in
            let items = [UnsafePointer<CChar>?](repeating: blank, count: additions) + [nil]
            items.withUnsafeBufferPointer {
                model.splice(position: position, nRemovals: removals, additions: $0.baseAddress)
            }
        }
    }

    private func keepSelection() {
        guard !listedIDs.isEmpty else { return }
        let positions = selectedPositions()
        if positions.count == listedIDs.count, positions.allSatisfy({ listedIDs.contains(rows[$0].id) }) {
            return
        }
        let listed = rows.indices.filter { listedIDs.contains(rows[$0].id) }
        listedIDs = Set(listed.map { rows[$0].id })
        select(listed)
    }

    private func selectedPositions() -> [Int] {
        let selection = Bitset(raw: eventSelection.getSelection().ptr)
        var iterator = GtkBitsetIter()
        var position: guint = 0
        var positions: [Int] = []
        var more = gtk_bitset_iter_init_first(&iterator, selection.bitset_ptr, &position)
        while more != 0 {
            positions.append(Int(position))
            more = gtk_bitset_iter_next(&iterator, &position)
        }
        return positions
    }

    private func select(_ positions: [Int]) {
        let selected = Bitset.newEmpty()!
        for position in positions {
            _ = selected.add(value: position)
        }
        _ = eventSelection.setSelection(selected: selected, mask: Bitset(range: 0, nItems: rows.count))
    }

    private func showNewest() {
        guard !isPaused, !isCollapsed, !rows.isEmpty else { return }
        switch mode {
        case .list: eventTable.scrollTo(pos: rows.count - 1, flags: .none)
        case .conversations: conversationView.scrollToNewest()
        }
    }

    private func applyEmptyState() {
        let hasSourceFilter = filter.sources != Set(EventSourceFilter.allCases)
        let hasProcessFilter = filter.process != nil

        if displayedEvents.isEmpty {
            emptyStateTitle.setText(str: "No events yet")
            emptyStateSubtitle.setText(str: "Events from your sessions will appear here.")
        } else if !filter.query.isEmpty {
            emptyStateTitle.setText(str: "No events match your search")
            emptyStateSubtitle.setText(str: "Try a different search term.")
        } else if hasSourceFilter || hasProcessFilter {
            emptyStateTitle.setText(str: "No events match the current filters")
            emptyStateSubtitle.setText(str: "Try adjusting the source or process filters.")
        } else {
            emptyStateTitle.setText(str: "No events yet")
            emptyStateSubtitle.setText(str: "Events from your sessions will appear here.")
        }
    }

    private func updateBar() {
        if isCollapsed {
            if pendingNewEvents > 0 {
                toggleButton.label = "▲  Show Event Stream (\(pendingNewEvents) new)"
                column.add(cssClass: "has-pending-events")
            } else {
                toggleButton.label = "▲  Show Event Stream"
                column.remove(cssClass: "has-pending-events")
            }
        } else {
            column.remove(cssClass: "has-pending-events")
        }
        updateLiveIndicator()
    }

    private func updateLiveIndicator() {
        liveLabel.setText(str: isPaused ? "Paused" : "Live")
        if isPaused {
            liveDot.remove(cssClass: "luma-live-dot")
            liveDot.add(cssClass: "luma-paused-dot")
        } else {
            liveDot.remove(cssClass: "luma-paused-dot")
            liveDot.add(cssClass: "luma-live-dot")
        }
    }

    private func updatePendingPill() {
        let show = !isCollapsed && isPaused && pendingNewEvents > 0
        pendingPillButton.visible = show
        if show {
            let plural = pendingNewEvents == 1 ? "" : "s"
            pendingPillButton.label = "Show \(pendingNewEvents) new event\(plural)"
        }
    }

    private func rebuildSourceFilterMenu() {
        let popover = Popover()
        popover.autohide = true
        let box = Box(orientation: .vertical, spacing: 2)
        box.marginStart = 8
        box.marginEnd = 8
        box.marginTop = 8
        box.marginBottom = 8

        for source in EventSourceFilter.allCases {
            let check = CheckButton(label: source.menuTitle)
            check.active = filter.sources.contains(source)
            check.onToggled { [weak self] ref in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if ref.active {
                        self.filter.sources.insert(source)
                    } else {
                        self.filter.sources.remove(source)
                    }
                    self.updateSourceFilterButtonLabel()
                    self.rebuildFiltered()
                }
            }
            box.append(child: check)
        }

        popover.set(child: box)
        sourceFilterButton.set(popover: popover)
        updateSourceFilterButtonLabel()
    }

    private func updateSourceFilterButtonLabel() {
        let state: EventToolbar.FilterState = filter.sources.count == EventSourceFilter.allCases.count ? .inactive : .active
        if filter.sources.count == EventSourceFilter.allCases.count {
            toolbar.show(sourceFilter: "All Sources", state)
        } else if filter.sources.isEmpty {
            toolbar.show(sourceFilter: "No Sources", state)
        } else if filter.sources.count == 1, let only = filter.sources.first {
            toolbar.show(sourceFilter: only.menuTitle, state)
        } else {
            toolbar.show(sourceFilter: "\(filter.sources.count) Sources", state)
        }
    }

    private func rebuildProcessFilterMenu() {
        let popover = Popover()
        popover.autohide = true
        let box = Box(orientation: .vertical, spacing: 2)
        box.marginStart = 8
        box.marginEnd = 8
        box.marginTop = 8
        box.marginBottom = 8

        let allButton = Button(label: "All Processes")
        allButton.add(cssClass: "flat")
        allButton.onClicked { [weak self, popover] _ in
            MainActor.assumeIsolated {
                self?.filter.process = nil
                self?.toolbar.show(processFilter: "All Processes", .inactive)
                self?.rebuildFiltered()
                popover.popdown()
            }
        }
        box.append(child: allButton)

        let names = engine.map { engine in Set(displayedEvents.compactMap { engine.eventSummary(for: $0).process }).sorted() } ?? []
        if !names.isEmpty {
            box.append(child: Separator(orientation: .horizontal))
        }
        for name in names {
            let item = Button(label: name)
            item.add(cssClass: "flat")
            item.onClicked { [weak self, popover] _ in
                MainActor.assumeIsolated {
                    self?.filter.process = name
                    self?.toolbar.show(processFilter: name, .active)
                    self?.rebuildFiltered()
                    popover.popdown()
                }
            }
            box.append(child: item)
        }

        popover.set(child: box)
        processFilterButton.set(popover: popover)

        if let process = filter.process, !names.contains(process) {
            filter.process = nil
            toolbar.show(processFilter: "All Processes", .inactive)
        }
    }

    private func addColumns() {
        addColumn("#", width: Self.width(of: Self.makeNumber("000000")), cell: { Self.makeNumber("") }) { [weak self] cell, position in
            guard let self else { return }
            LabelRef(raw: cell.ptr).setText(str: String(self.summary(at: position).index))
        }
        addColumn("", width: Self.width(of: Self.makeDirection()), cell: { Self.makeDirection() }) { [weak self] cell, position in
            guard let self else { return }
            Self.show(self.summary(at: position).traffic, inDirection: LabelRef(raw: cell.ptr))
        }
        addColumn("Time", width: Self.width(of: Self.makeDimText("00:00:00.000")), cell: { Self.makeDimText("") }) {
            [weak self] cell, position in
            guard let self else { return }
            LabelRef(raw: cell.ptr).setText(str: self.summary(at: position).time)
        }
        let delta = addColumn("\u{0394}", width: Self.width(of: Self.makeDimText("+99.9 s")), cell: { Self.makeDelta() }) {
            [weak self] cell, position in
            guard let self else { return }
            LabelRef(raw: cell.ptr).setText(str: self.delta(at: position) ?? "")
        }
        let process = addColumn("Process", width: Self.width(of: Self.makeProcessCell(name: "process", pid: "1234567")), cell: {
            Self.makeProcessCell(name: "", pid: "")
        }) { [weak self] cell, position in
            guard let self else { return }
            let summary = self.summary(at: position)
            let name = LabelRef(raw: cell.firstChild!.ptr)
            name.setText(str: summary.process ?? "")
            LabelRef(raw: name.nextSibling!.ptr).setText(str: summary.pid.map(String.init) ?? "")
        }
        let source = addColumn("Source", width: Self.width(of: Self.makeSourceBadge()), cell: { Self.makeSourceCell() }) {
            [weak self] cell, position in
            guard let self else { return }
            Self.show(self.summary(at: position), inSourceBadge: LabelRef(raw: cell.firstChild!.ptr))
        }
        addColumn("Summary", width: nil, cell: { Self.makeSummaryCell() }) { [weak self] cell, position in
            guard let self else { return }
            Self.show(self.rows[position], self.summary(at: position), inSummaryCell: cell)
        }
        let size = addColumn("Size", width: Self.width(of: Self.makeNumber("000000")), cell: { Self.makeNumber("") }) {
            [weak self] cell, position in
            guard let self else { return }
            LabelRef(raw: cell.ptr).setText(str: self.summary(at: position).size.map(String.init) ?? "")
        }
        columnsHiddenWhenNarrow = [delta, process, source, size]
    }

    @discardableResult
    private func addColumn(
        _ title: String,
        width: Int?,
        cell makeCell: @escaping () -> Widget,
        show: @escaping (WidgetRef, Int) -> Void
    ) -> ColumnViewColumn {
        let factory = SignalListItemFactory()
        factory.onSetup { [weak self] _, object in
            MainActor.assumeIsolated {
                let item = ListItemRef(raw: object.ptr)
                let cell = makeCell()
                self?.attachRowMenu(to: cell, of: item)
                item.set(child: cell)
            }
        }
        factory.onBind { _, object in
            MainActor.assumeIsolated {
                let item = ListItemRef(raw: object.ptr)
                show(item.child!, item.position)
            }
        }
        let column = ColumnViewColumn(title: title, factory: factory)
        column.resizable = true
        if let width {
            column.fixedWidth = width + Self.cellPadding
        } else {
            column.expand = true
        }
        eventTable.append(column: column)
        return column
    }

    private static let cellPadding = 16
    private static let cellInset = 6

    private func summary(at position: Int) -> EventSummary {
        engine!.eventSummary(for: rows[position])
    }

    private func delta(at position: Int) -> String? {
        guard position > 0 else { return nil }
        return EventSummary.delta(from: rows[position - 1].timestamp, to: rows[position].timestamp)
    }

    private static func width(of widget: Widget) -> Int {
        widget.naturalSize(along: .horizontal)
    }

    private static func makeDimText(_ text: String) -> Label {
        let label = Label(str: text)
        label.add(cssClass: "dim-label")
        label.add(cssClass: "monospace")
        label.xalign = 0
        return label
    }

    private static func makeDelta() -> Label {
        let label = makeDimText("")
        label.add(cssClass: "luma-event-delta")
        label.xalign = 1
        return label
    }

    private static func makeNumber(_ text: String) -> Label {
        let label = Label(str: text)
        label.add(cssClass: "monospace")
        label.xalign = 1
        return label
    }

    private static func makeDirection() -> Label {
        let label = Label(str: "\u{2192}")
        label.add(cssClass: "luma-traffic-mark")
        return label
    }

    private static func show(_ traffic: RuntimeEvent.Traffic.Kind?, inDirection label: LabelRef) {
        label.setText(str: traffic?.arrow ?? "")
        swapClass(of: label, to: traffic.map(trafficClass), among: trafficClasses)
    }

    private static func trafficClass(_ traffic: RuntimeEvent.Traffic.Kind) -> String {
        switch traffic {
        case .sent: return "luma-traffic-sent"
        case .received: return "luma-traffic-received"
        case .opened, .updated, .closed: return "luma-traffic-control"
        }
    }

    private static let trafficClasses = ["luma-traffic-sent", "luma-traffic-received", "luma-traffic-control"]

    private static func makeProcessCell(name: String, pid: String) -> Box {
        let cell = Box(orientation: .horizontal, spacing: 6)
        let nameLabel = Label(str: name)
        nameLabel.xalign = 0
        nameLabel.ellipsize = .end
        cell.append(child: nameLabel)
        cell.append(child: makeDimText(pid))
        return cell
    }

    private static func makeSourceCell() -> Box {
        let cell = Box(orientation: .horizontal, spacing: 0)
        cell.append(child: makeSourceBadge())
        return cell
    }

    private static func makeSourceBadge() -> Label {
        let badge = Label(str: "Script Runtime")
        badge.add(cssClass: "luma-event-badge")
        badge.ellipsize = .end
        return badge
    }

    private static func show(_ summary: EventSummary, inSourceBadge badge: LabelRef) {
        badge.setText(str: summary.source)
        badge.tooltipText = summary.source
        swapClass(of: badge, to: sourceClasses[summary.sourceColor], among: sourceClasses)
    }

    private static let sourceClasses = (0..<8).map { "luma-event-source-\($0)" }

    private static func swapClass(of widget: some WidgetProtocol, to wanted: String?, among classes: [String]) {
        for cssClass in classes where cssClass != wanted {
            widget.remove(cssClass: cssClass)
        }
        if let wanted {
            widget.add(cssClass: wanted)
        }
    }

    private static func makeSummaryCell() -> Box {
        let cell = Box(orientation: .horizontal, spacing: 6)
        let badge = makeLevelBadge(.error)
        badge.setSizeRequest(width: levelBadgeWidth, height: -1)
        cell.append(child: badge)
        let text = Label(str: "")
        text.add(cssClass: "monospace")
        text.xalign = 0
        text.hexpand = true
        text.ellipsize = .end
        cell.append(child: text)
        return cell
    }

    private static func show(_ event: RuntimeEvent, _ summary: EventSummary, inSummaryCell cell: WidgetRef) {
        let badge = LabelRef(raw: cell.firstChild!.ptr)
        let text = LabelRef(raw: badge.nextSibling!.ptr)
        let badged = summary.level.flatMap { isBadged($0) ? $0 : nil }
        badge.visible = badged != nil
        if let badged {
            badge.setText(str: badged.badge)
            swapClass(of: badge, to: levelClass(badged), among: levelClasses)
        }
        text.setText(str: summary.summary)
        swapClass(of: text, to: emphasisClass(of: event, summary), among: emphasisClasses)
    }

    private static func emphasisClass(of event: RuntimeEvent, _ summary: EventSummary) -> String? {
        if case .jsError = event.payload {
            return "luma-event-error"
        }
        switch summary.level {
        case .error: return "luma-event-error"
        case .warning: return "luma-event-warning"
        case .debug: return "dim-label"
        case .info, nil: return nil
        }
    }

    private static let emphasisClasses = ["luma-event-error", "luma-event-warning", "dim-label"]

    private static func isBadged(_ level: ConsoleLevel) -> Bool {
        level == .warning || level == .error
    }

    private static let levelBadgeWidth = ConsoleLevel.allCases
        .filter { isBadged($0) }
        .map { makeLevelBadge($0).naturalSize(along: .horizontal) }
        .max()!

    private static func makeLevelBadge(_ level: ConsoleLevel) -> Label {
        let badge = Label(str: level.badge)
        badge.add(cssClass: "luma-event-badge")
        badge.add(cssClass: levelClass(level))
        return badge
    }

    private static let levelClasses = ConsoleLevel.allCases.map { levelClass($0) }

    private static func levelClass(_ level: ConsoleLevel) -> String {
        switch level {
        case .info: return "luma-event-level-info"
        case .debug: return "luma-event-level-debug"
        case .warning: return "luma-event-level-warn"
        case .error: return "luma-event-level-error"
        }
    }

    private func attachRowMenu(to cell: Widget, of item: ListItemRef) {
        let anchor = WidgetRef(raw: cell.ptr)
        ContextMenu.attach(to: cell, anchor: cell) { [weak self] x, y in
            self?.presentRowMenu(at: item.position, anchor: anchor, x: x, y: y)
        }
    }

    private func presentRowMenu(at position: Int, anchor: WidgetRef, x: Double, y: Double) {
        if !eventSelection.isSelected(position: position) {
            _ = eventSelection.selectItem(position: position, unselectRest: true)
        }
        let event = rows[position]
        let selected = selectedPositions().map { rows[$0] }
        var items: [ContextMenu.Item] = [
            .init(selected.count == 1 ? "Copy" : "Copy \(selected.count) Events") { [weak self] in self?.copyToClipboard(selected) }
        ]
        if event.traffic != nil {
            items.append(.init("Select Stream") { [weak self] in self?.selectStream(of: event) })
        }
        if selected.count == 1 {
            items.append(.init("Pin to Notebook") { [weak self] in self?.pinToNotebook(event) })
            if let hook = hookTarget(of: event) {
                items.append(.init("Go to Hook") { [weak self] in self?.onNavigateToHook?(hook.sessionID, hook.instrumentID, hook.hookID) })
            }
            if let syscall = event.kernelSyscall, let sessionID = event.sessionID {
                items.append(.init("Exclude \(syscall.name) from Trace") { [weak self] in
                    self?.engine?.excludeSyscall(named: syscall.name, fromSessionID: sessionID)
                })
            }
        }
        ContextMenu.present([items], at: anchor, x: x, y: y)
    }

    private func selectStream(of event: RuntimeEvent) {
        guard let streamID = event.traffic?.streamID else { return }
        selectStream(streamID)
    }

    private func selectStream(_ streamID: UUID) {
        select(events: engine!.eventLog.events(inStream: streamID).map(\.id))
    }

    private func select(events: [RuntimeEvent.ID]) {
        let wanted = Set(events)
        select(rows.indices.filter { wanted.contains(rows[$0].id) })
    }

    private func hookTarget(of event: RuntimeEvent) -> (sessionID: UUID, instrumentID: UUID, hookID: UUID)? {
        guard case .instrument(let instrumentID, _, _) = event.source,
            case .jsValue(let value) = event.payload,
            let parsed = Engine.parseTracerEvent(from: value),
            let sessionID = event.sessionID
        else { return nil }
        return (sessionID, instrumentID, parsed.id)
    }

    private func copyToClipboard(_ events: [RuntimeEvent]) {
        Display.getDefault()!.clipboard.set(text: engine!.transcript(of: events))
    }

    private func pinToNotebook(_ event: RuntimeEvent) {
        guard let engine else { return }
        let process = engine.session(id: event.sessionID ?? UUID())?.processName ?? ""
        let title: String
        switch event.source {
        case .processOutput(let fd):
            let channel: String
            switch fd {
            case 1: channel = "stdout"
            case 2: channel = "stderr"
            default: channel = "fd\(fd)"
            }
            title = "Output on \(channel)"
        case .script: title = "Script Runtime (\(process))"
        case .console: title = "Console (\(process))"
        case .repl: title = "REPL (\(process))"
        case .instrument(_, _, let displayName):
            title = displayName
        case .spawnGating(_, _, _, _, let outcome):
            title = outcome == .captured ? "Spawn Captured" : "Spawn Released"
        case .kernelSyscall(let tid):
            title = "Syscall on TID \(tid)"
        case .engine(let subsystem):
            title = "Engine (\(subsystem))"
        }

        var jsValue: JSInspectValue? = nil
        if case .jsValue(let v) = event.payload {
            jsValue = v
        }

        var entry = LumaCore.NotebookEntry(
            title: title,
            details: event.summaryText,
            sessionID: event.sessionID ?? UUID(),
            processName: process
        )
        if let jsValue {
            entry.jsValue = jsValue
        }
        engine.addNotebookEntry(entry)
    }

    private func followSelection() {
        eventSelection.onSelectionChanged { [weak self] _, _, _ in
            MainActor.assumeIsolated {
                self?.selectionChanged()
            }
        }
        eventTable.onActivate { [weak self] _, position in
            MainActor.assumeIsolated {
                self?.activate(at: Int(position))
            }
        }
        let clicks = EventControllerLegacy()
        clicks.propagationPhase = .capture
        clicks.onEvent { [weak self] _, event in
            MainActor.assumeIsolated {
                self?.follow(event.eventType)
            }
            return false
        }
        eventTable.add(controller: clicks)
        let keys = EventControllerKey()
        keys.onKeyPressed { [weak self] _, keyval, _, state in
            MainActor.assumeIsolated {
                guard let self else { return false }
                return self.handleKey(Int32(keyval), state: state)
            }
        }
        content.add(controller: keys)
    }

    private func followConversations() {
        modeToggles.onNotifyActiveName { [weak self] toggles, _ in
            MainActor.assumeIsolated {
                self?.show(mode: EventStreamMode(rawValue: toggles.activeName)!)
            }
        }
        installModeShortcuts(on: widget) { [weak self] mode in self?.modeToggles.activeName = mode.rawValue }
        conversationView.onSelectEntry = { [weak self] events in self?.select(events: events) }
        conversationView.onSelectStream = { [weak self] streamID in self?.selectStream(streamID) }
        conversationView.onMenu = { [weak self] eventID, anchor, x, y in
            guard let self, let position = self.rows.lastIndex(where: { $0.id == eventID }) else { return }
            self.presentRowMenu(at: position, anchor: anchor, x: x, y: y)
        }
        conversationView.onHiddenStreamsChanged = { [weak self] in self?.showHiddenStreamCount() }
        showHiddenButton.onClicked { [weak self] _ in
            MainActor.assumeIsolated { self?.conversationView.showHiddenStreams() }
        }
    }

    private static func iconName(of mode: EventStreamMode) -> String {
        switch mode {
        case .list: return "view-list-symbolic"
        case .conversations: return "view-dual-symbolic"
        }
    }

    private func show(mode: EventStreamMode) {
        guard mode != self.mode else { return }
        self.mode = mode
        LumaAppState.shared.eventStreamMode = mode
        modePages.visibleChildName = mode.rawValue
        switch mode {
        case .list:
            conversationView.close()
            if let position = selectedPositions().first {
                eventTable.scrollTo(pos: position, flags: .none)
            } else {
                showNewest()
            }
        case .conversations:
            if isPaused, pendingNewEvents > 0 {
                syncSnapshot()
            }
            openConversations()
        }
        showHiddenStreamCount()
    }

    private func openConversations() {
        guard mode == .conversations, let engine else { return }
        conversationView.open(engine: engine, filter: filter)
        conversationView.show(selection: detailEvents.map(\.id), reveal: !detailEvents.isEmpty)
    }

    private func showHiddenStreamCount() {
        let count = conversationView.hiddenStreams.count
        showHiddenButton.visible = mode == .conversations && count > 0
        toolbar.refresh()
        showHiddenButton.label = "Show \(count) Hidden"
    }

    private func activate(at position: Int) {
        if isPointerDown {
            streamClickedOpen = position
        } else {
            selectStream(of: rows[position])
        }
    }

    private func follow(_ type: Gdk.EventType) {
        switch type {
        case .buttonPress:
            isPointerDown = true
            streamClickedOpen = nil
        case .buttonRelease:
            isPointerDown = false
            guard let position = streamClickedOpen else { return }
            streamClickedOpen = nil
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.selectStream(of: self.rows[position])
            }
        default:
            break
        }
    }

    private func handleKey(_ key: Int32, state: Gdk.ModifierType) -> Bool {
        switch key {
        case Gdk.keyEscape where !detailEvents.isEmpty:
            hideDetail()
            return true
        case Gdk.keyc where state.contains(.controlMask) && !detailEvents.isEmpty:
            copyToClipboard(detailEvents)
            return true
        default:
            return false
        }
    }

    private func selectionChanged() {
        guard !isSplicingRows else { return }
        let events = selectedPositions().map { rows[$0] }
        guard !events.isEmpty else { return hideDetail() }
        guard events.map(\.id) != detailEvents.map(\.id) else { return }
        setPaused(true)
        listedIDs = Set(events.map(\.id))
        showDetail(of: events)
        conversationView.show(selection: events.map(\.id), reveal: false)
    }

    private func showDetail(of events: [RuntimeEvent]) {
        let previousCount = detailEvents.count
        detailEvents = events
        showDetailSummary()
        Self.splicePlaceholders(in: detailModel, at: 0, removing: previousCount, adding: events.count)
        detailPane.visible = true
        placeDetail()
    }

    private func hideDetail() {
        let previousCount = detailEvents.count
        detailEvents = []
        listedIDs = []
        _ = eventSelection.unselectAll()
        conversationView.show(selection: [], reveal: false)
        Self.splicePlaceholders(in: detailModel, at: 0, removing: previousCount, adding: 0)
        detailPane.visible = false
    }

    private func placeDetail() {
        guard !isDetailPlaced, detailPane.visible, content.width > 0 else { return }
        isDetailPlaced = true
        content.position = dividerPositionToRestore ?? defaultDividerPosition
        dividerPositionToRestore = nil
    }

    private var defaultDividerPosition: Int {
        if content.orientation == .horizontal {
            return content.width - max(content.width / 3, Int(EventStreamShape.detailWidth))
        }
        return content.height / 2
    }

    private func showDetailSummary() {
        clearChildren(of: detailSummary)
        guard detailEvents.count == 1 else {
            let labels = Set(detailEvents.map { $0.traffic?.label })
            let stream = labels.count == 1 ? labels.first.flatMap { $0 } : nil
            let count = "\(detailEvents.count) events"
            let title = Label(str: stream.map { "\($0) \u{00B7} \(count)" } ?? count)
            title.add(cssClass: "heading")
            title.ellipsize = .end
            detailSummary.append(child: title)
            return
        }
        let event = detailEvents[0]
        let summary = engine!.eventSummary(for: event)
        detailSummary.append(child: Self.makeDimText(summary.time))
        if let index = rows.lastIndex(where: { $0.id == event.id }), let delta = delta(at: index) {
            detailSummary.append(child: Self.makeDimText(delta))
        }
        if let process = summary.process {
            detailSummary.append(child: Self.makeProcessCell(name: process, pid: summary.pid.map(String.init) ?? ""))
        }
        detailSummary.append(child: makeBadge(showing: summary))
    }

    private func clearChildren(of container: some BoxProtocol) {
        while let child = container.firstChild {
            container.remove(child: child)
        }
    }

    private func makeBadge(showing summary: EventSummary) -> Widget {
        let badge = Self.makeSourceBadge()
        Self.show(summary, inSourceBadge: LabelRef(raw: badge.ptr))
        badge.valign = .center
        badge.halign = .start
        return badge
    }

    private func showDetailItems(of factory: SignalListItemFactory) {
        factory.onSetup { _, object in
            MainActor.assumeIsolated {
                let item = ListItemRef(raw: object.ptr)
                item.activatable = false
                item.set(child: Box(orientation: .vertical, spacing: 6))
            }
        }
        factory.onBind { [weak self] _, object in
            MainActor.assumeIsolated {
                guard let self else { return }
                let item = ListItemRef(raw: object.ptr)
                self.show(self.detailEvents[item.position], in: BoxRef(raw: item.child!.ptr), of: item)
            }
        }
        factory.onUnbind { [weak self] _, object in
            MainActor.assumeIsolated {
                let item = ListItemRef(raw: object.ptr)
                self?.clearChildren(of: BoxRef(raw: item.child!.ptr))
                self?.itemOwners[item.ptr] = nil
                self?.awaitingContinuation[item.ptr] = nil
            }
        }
    }

    private func show(_ event: RuntimeEvent, in cell: BoxRef, of item: ListItemRef) {
        builtOwners = []
        if detailEvents.count > 1 || event.traffic != nil {
            cell.append(child: makeItemHeader(for: event))
        }
        if event.traffic != nil {
            appendTrafficBody(of: event, to: cell, of: item)
        } else {
            cell.append(child: makePayload(for: event))
            if let decode = makeDecodeView(for: event) {
                cell.append(child: decode.widget)
            }
        }
        itemOwners[item.ptr] = builtOwners
    }

    private func makeItemHeader(for event: RuntimeEvent) -> Widget {
        let summary = engine!.eventSummary(for: event)
        let header = Box(orientation: .horizontal, spacing: 10)
        let heading = Label(str: summary.heading)
        heading.add(cssClass: "monospace")
        if let traffic = summary.traffic {
            heading.add(cssClass: Self.trafficClass(traffic))
        }
        header.append(child: heading)
        let caption = Self.makeDimText(summary.caption)
        caption.ellipsize = .end
        header.append(child: caption)
        if summary.traffic == nil {
            header.append(child: makeBadge(showing: summary))
        }
        return header
    }

    private func appendTrafficBody(of event: RuntimeEvent, to cell: BoxRef, of item: ListItemRef) {
        if let details = event.trafficDetails {
            cell.append(child: makeExpandableValue(details, of: event) ?? makeTextPayload(details.summaryText))
        }
        if let body = event.trafficBody {
            cell.append(child: makeExpandableValue(body, of: event) ?? makeTextPayload(body.summaryText))
        }
        if event.placements.isEmpty, event.traffic?.continuation == nil, let text = event.trafficText {
            cell.append(child: makeTextPayload(text))
        } else if let decode = makeDecodeView(for: event) {
            cell.append(child: decode.widget)
            if engine!.eventLog.mayContinueFrames(placedIn: event) {
                awaitingContinuation[item.ptr] = (event, decode)
            }
        }
    }

    private func makePayload(for event: RuntimeEvent) -> Widget {
        makeTracerPayload(for: event)
            ?? makeKernelSyscallPayload(for: event)
            ?? makeJSErrorPayload(for: event)
            ?? makeConsolePayload(for: event)
            ?? makeExpandablePayload(for: event)
            ?? makeTextPayload(event.summaryText)
    }

    private func makeTracerPayload(for event: RuntimeEvent) -> Widget? {
        guard let hook = hookTarget(of: event),
            case .jsValue(let v) = event.payload,
            let parsed = Engine.parseTracerEvent(from: v)
        else { return nil }

        let column = Box(orientation: .vertical, spacing: 10)
        column.hexpand = true

        if case .array(_, let elems) = parsed.message,
            elems.count == 1,
            case .string(let s) = elems[0]
        {
            column.append(child: makeTextPayload(s))
        } else {
            let wrapper = JSInspectValueWidget.make(
                value: parsed.message, engine: engine!, sessionID: hook.sessionID, stored: .event(event.id))
            builtOwners.append(wrapper)
            wrapper.widget.hexpand = true
            column.append(child: wrapper.widget)
        }

        let goToHook = Button(label: "Go to Hook")
        goToHook.halign = .start
        goToHook.onClicked { [weak self] _ in
            MainActor.assumeIsolated {
                self?.onNavigateToHook?(hook.sessionID, hook.instrumentID, hook.hookID)
            }
        }
        column.append(child: goToHook)

        if let backtrace = parsed.backtrace, !backtrace.isEmpty {
            let engine = engine!
            let sessionID = hook.sessionID
            let addresses = backtrace.compactMap { $0.nativePointerAddress }
            column.append(child: makeBacktrace(sessionID: sessionID, provisionalAddresses: addresses) {
                await engine.symbolicatedBacktrace(sessionID: sessionID, addresses: addresses)
            })
        }

        return column
    }

    private func makeKernelSyscallPayload(for event: RuntimeEvent) -> Widget? {
        guard let stack = event.kernelSyscall?.stack, let sessionID = event.sessionID else { return nil }
        let engine = engine!
        let column = Box(orientation: .vertical, spacing: 10)
        column.hexpand = true
        column.append(child: makeTextPayload(event.summaryText))
        column.append(child: makeBacktrace(sessionID: sessionID) {
            await engine.syscallBacktrace(sessionID: sessionID, stack: stack)
        })
        return column
    }

    private func makeBacktrace(
        sessionID: UUID,
        provisionalAddresses: [UInt64] = [],
        resolve: @escaping @MainActor () async -> [BacktraceFrame]
    ) -> Widget {
        let engine = engine!
        let column = Box(orientation: .vertical, spacing: 6)

        let header = Box(orientation: .horizontal, spacing: 8)
        let title = Label(str: "Backtrace")
        title.add(cssClass: "heading")
        title.halign = .start
        header.append(child: title)
        let spinner = Adw.Spinner()
        spinner.valign = .center
        header.append(child: spinner)
        column.append(child: header)

        let listBox = Box(orientation: .vertical, spacing: 0)
        column.append(child: listBox)

        let provisionalFrames = provisionalAddresses.map {
            BacktraceFrame(address: $0, description: engine.anchor(sessionID: sessionID, address: $0).displayString)
        }
        fillBacktrace(listBox, with: provisionalFrames, sessionID: sessionID)

        Task { @MainActor [weak self] in
            defer { spinner.visible = false }
            let frames = await resolve()
            self?.fillBacktrace(listBox, with: frames, sessionID: sessionID)
        }
        return column
    }

    private func fillBacktrace(_ listBox: Box, with frames: [BacktraceFrame], sessionID: UUID) {
        let engine = engine!
        while let child = listBox.firstChild {
            listBox.remove(child: child)
        }
        for (index, frame) in frames.enumerated() {
            let address = frame.address
            let row = Box(orientation: .horizontal, spacing: 8)
            row.marginTop = 4
            row.marginBottom = 4
            let num = Label(str: "#\(index + 1)")
            num.add(cssClass: "dim-label")
            num.add(cssClass: "monospace")
            num.valign = .center
            row.append(child: num)
            let line = Label(str: frame.description)
            line.add(cssClass: "monospace")
            line.halign = .start
            line.hexpand = true
            line.valign = .center
            line.selectable = false
            row.append(child: line)
            AddressActionMenu.attach(
                to: line, engine: engine, sessionID: sessionID, address: address, value: String(format: "0x%llx", address))

            let openButton = Button()
            openButton.set(child: Image(iconName: "go-next-symbolic"))
            openButton.add(cssClass: "circular")
            openButton.add(cssClass: "flat")
            openButton.valign = .center
            openButton.tooltipText = "Open Disassembly"
            openButton.onClicked { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.openDisassembly(sessionID: sessionID, address: address)
                }
            }
            row.append(child: openButton)

            listBox.append(child: row)
            if index < frames.count - 1 {
                listBox.append(child: Separator(orientation: .horizontal))
            }
        }
    }

    private func openDisassembly(sessionID: UUID, address: UInt64) {
        guard let engine else { return }
        do {
            let insight = try engine.getOrCreateInsight(
                sessionID: sessionID,
                pointer: address,
                kind: .disassembly
            )
            AddressActionMenu.navigator?(sessionID, insight.id)
        } catch {
            AddressActionMenu.errorReporter?("Can\u{2019}t open disassembly: \(error.localizedDescription)")
        }
    }

    private func makeJSErrorPayload(for event: RuntimeEvent) -> Widget? {
        guard case .jsError(let error) = event.payload else { return nil }
        let column = Box(orientation: .vertical, spacing: 2)
        column.hexpand = true

        let textLabel = makeTextPayload(error.text)
        textLabel.add(cssClass: "luma-event-error")
        column.append(child: textLabel)

        if let fileName = error.fileName, let line = error.lineNumber {
            let colSuffix = error.columnNumber.map { ":\($0)" } ?? ""
            let loc = Label(str: "\(fileName):\(line)\(colSuffix)")
            loc.add(cssClass: "dim-label")
            loc.add(cssClass: "caption")
            loc.halign = .start
            loc.marginStart = 12
            loc.selectable = true
            column.append(child: loc)
        }

        if let stack = error.stack, !stack.isEmpty {
            let stackLabel = makeTextPayload(stack)
            stackLabel.add(cssClass: "dim-label")
            stackLabel.marginStart = 12
            column.append(child: stackLabel)
        }

        return column
    }

    private func makeConsolePayload(for event: RuntimeEvent) -> Widget? {
        guard case .consoleMessage(let message) = event.payload else { return nil }
        let row = Box(orientation: .horizontal, spacing: 8)
        row.hexpand = true

        if Self.isBadged(message.level) {
            let badge = Self.makeLevelBadge(message.level)
            badge.valign = .start
            row.append(child: badge)
        }

        if let line = message.line {
            row.append(child: makeTextPayload(line))
        } else if let engine, let sessionID = event.sessionID {
            let column = Box(orientation: .vertical, spacing: 4)
            column.hexpand = true
            for value in message.values {
                let wrapper = JSInspectValueWidget.make(value: value, engine: engine, sessionID: sessionID, stored: .event(event.id))
                builtOwners.append(wrapper)
                wrapper.widget.halign = .fill
                wrapper.widget.hexpand = true
                column.append(child: wrapper.widget)
            }
            row.append(child: column)
        } else {
            row.append(child: makeTextPayload(RuntimeEvent.summaryText(ofArguments: message.values)))
        }

        return row
    }

    private func makeExpandablePayload(for event: RuntimeEvent) -> Widget? {
        guard case .jsValue(let value) = event.payload else { return nil }
        return makeExpandableValue(value, of: event)
    }

    private func makeExpandableValue(_ value: JSInspectValue, of event: RuntimeEvent) -> Widget? {
        guard let engine, let sessionID = event.sessionID, isStructured(value) else { return nil }

        let wrapper = JSInspectValueWidget.make(value: value, engine: engine, sessionID: sessionID, stored: .event(event.id))
        builtOwners.append(wrapper)
        wrapper.widget.hexpand = true
        return wrapper.widget
    }

    private func isStructured(_ value: JSInspectValue) -> Bool {
        switch value {
        case .object, .array, .map, .set, .error, .bytes:
            return true
        default:
            return false
        }
    }

    private func makeTextPayload(_ text: String) -> Label {
        let label = Label(str: text)
        label.add(cssClass: "monospace")
        label.halign = .fill
        label.xalign = 0
        label.hexpand = true
        label.wrap = true
        label.wrapMode = .wordChar
        label.selectable = true
        return label
    }

    private func makeDecodeView(for event: RuntimeEvent) -> PatternDecodeView? {
        guard let engine, let data = event.data, !data.isEmpty else { return nil }
        let eventID = event.id
        let decode = PatternDecodeView(
            engine: engine, sessionID: event.sessionID, data: Data(data), baseAddress: 0,
            placements: event.placements.placed(at: nil), sizing: .capped,
            continuedBy: Data(engine.eventLog.bytesContinuingFrames(placedIn: event)),
            continuation: engine.eventLog.continuation(of: event),
            onOpenEvent: { [weak self] id in self?.reveal(eventWithID: id) }
        ) { [weak engine] placements in
            engine?.setPlacements(placements, at: nil, in: .event(eventID))
        }
        builtOwners.append(decode)
        return decode
    }

    private func reveal(eventWithID id: RuntimeEvent.ID) {
        if !rows.contains(where: { $0.id == id }), displayedEvents.contains(where: { $0.id == id }) {
            clearFilters()
        }
        guard let position = rows.lastIndex(where: { $0.id == id }) else { return }
        switch mode {
        case .list:
            eventTable.scrollTo(pos: position, flags: .select)
        case .conversations:
            select([position])
            conversationView.show(selection: [id], reveal: true)
        }
    }

    private func clearFilters() {
        filter.sources = Set(EventSourceFilter.allCases)
        rebuildSourceFilterMenu()
        filter.process = nil
        toolbar.show(processFilter: "All Processes", .inactive)
        if (searchEntry.text ?? "").isEmpty {
            rebuildFiltered()
        } else {
            searchEntry.text = ""
        }
    }
}
