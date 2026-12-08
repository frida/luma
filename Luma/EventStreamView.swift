import SwiftUI
import LumaCore

struct EventStreamView: View, Equatable {
    let engine: Engine
    let stream: EventStreamState
    @Binding var selection: SidebarItemID?

    #if canImport(UIKit)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    private var isCompactWidth: Bool { horizontalSizeClass == .compact }
    #else
    private var isCompactWidth: Bool { false }
    #endif

    var onCollapseRequested: (() -> Void)?

    nonisolated static func == (lhs: EventStreamView, rhs: EventStreamView) -> Bool {
        lhs.engine === rhs.engine && lhs.stream === rhs.stream
    }




    @State private var rowsFocus = RowsFocus()
    @State private var isSearchExpanded = false

    @State private var shape = EventStreamShape(width: 1200, height: 320)
    @State private var splitSize = CGSize.zero
    @State private var detailResizeStart: CGFloat?

    @Environment(\.colorScheme) private var colorScheme
    @State private var eventRate = EventRate()
    @State private var activity: Float = 0

    var body: some View {
        VStack(spacing: 0) {
            header

            Divider()

            ShaderEffectView(
                program: .builtIn(function: "eventFieldFragment"),
                scheme: colorScheme == .light ? 1.0 : 0.0,
                activity: activity
            )
            .frame(height: 3)
            .onChange(of: engine.eventLog.totalReceived) { _, total in
                let rate = eventRate.observe(totalReceived: total, at: Date.timeIntervalSinceReferenceDate)
                activity = rate ?? 0
                if let rate {
                    engine.eventChime.report(activity: rate)
                }
            }

            split
        }
        .onGeometryChange(for: EventStreamShape.self) { EventStreamShape(width: $0.size.width, height: $0.size.height) } action: {
            shape = $0
        }
        .sheet(isPresented: isShowingCompactDetail) {
            EventDetailView(
                rows: stream.detailRows, engine: engine, selection: $selection, openEvent: reveal(eventWithID:), onClose: clearSelection)
                .presentationDetents([.medium, .large])
        }
        .onAppear {
            if !stream.isPaused {
                goLive()
            }
        }
        .onChange(of: engine.eventLog.flushVersion) { _, _ in
            handleFlush(engine.eventLog.totalReceived)
        }
        .onChange(of: engine.eventLog.updateVersion) { _, _ in
            applyUpdatedEvent()
        }
        .onChange(of: stream.searchText) { _, _ in
            rebuildRows()
        }
        .onChange(of: stream.sourceFilter) { _, _ in
            rebuildRows()
        }
        .onChange(of: stream.selectedProcessName) { _, _ in
            rebuildRows()
        }
        .onChange(of: mode) { _, mode in
            if mode == .conversations, stream.isPaused, stream.pendingNewEvents > 0 {
                catchUp()
            }
        }
    }

    private var split: some View {
        let layout = shape.isStacked ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
        return layout {
            eventList
            if !isCompactWidth && !stream.detailRows.isEmpty {
                ResizeHandle(axis: shape.isStacked ? .vertical : .horizontal, onDrag: resizeDetail, onEnd: { detailResizeStart = nil })
                EventDetailView(
                rows: stream.detailRows, engine: engine, selection: $selection, openEvent: reveal(eventWithID:), onClose: clearSelection)
                    .frame(width: shape.isStacked ? nil : detailExtent, height: shape.isStacked ? detailExtent : nil)
                    .frame(maxWidth: shape.isStacked ? .infinity : nil, maxHeight: shape.isStacked ? nil : .infinity)
            }
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { splitSize = $0 }
    }

    private var detailExtent: CGFloat {
        let length = shape.isStacked ? splitSize.height : splitSize.width
        let fallback = shape.isStacked ? length / 2 : max(length / 3, Self.minDetailWidth)
        let minimum = shape.isStacked ? Self.minStackedExtent : Self.minDetailWidth
        let listMinimum = shape.isStacked ? Self.minStackedExtent : Self.minListWidth
        return max(min(stream.detailExtents[shape.isStacked] ?? fallback, length - listMinimum), minimum)
    }

    private var listWidth: CGFloat {
        shape.isStacked || stream.detailRows.isEmpty ? splitSize.width : splitSize.width - detailExtent
    }

    private func resizeDetail(by translation: CGFloat) {
        let start = detailResizeStart ?? detailExtent
        detailResizeStart = start
        stream.detailExtents[shape.isStacked] = start - translation
    }

    private static let minDetailWidth = CGFloat(EventStreamShape.detailWidth)
    private static let minListWidth: CGFloat = 320
    private static let minStackedExtent: CGFloat = 120

    private var columns: [EventColumn] {
        !isCompactWidth && EventStreamShape.listShowsAllColumns(width: Double(listWidth)) ? EventColumn.allCases : EventColumn.compact
    }

    private var header: some View {
        Group {
            if isSearchExpanded {
                expandedSearchRow
            } else {
                ViewThatFits(in: .horizontal) {
                    ForEach(EventToolbarDensity.allCases, id: \.self) { density in
                        headerRow(density)
                    }
                }
            }
        }
        .padding(.horizontal, isCompactWidth ? 16 : 8)
        .padding(.vertical, 4)
    }

    private func headerRow(_ density: EventToolbarDensity) -> some View {
        HStack(spacing: 8) {
            if density.status == .shown {
                Label("Event Stream", systemImage: "waveform")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize()
            }

            modePicker

            switch density.filters {
            case .labeled:
                regularSourceFilter
                if !stream.processNames.isEmpty {
                    regularProcessFilter
                }
            case .icons:
                compactSourceFilter
                if !stream.processNames.isEmpty {
                    compactProcessFilter
                }
            case .folded:
                EmptyView()
            }

            switch density.search {
            case .field:
                filterField(reaching: .compact)
                    .frame(minWidth: density.status == .shown ? 140 : 100)
            case .button:
                searchButton
            }

            Spacer(minLength: 0)

            if density.status == .shown, let notShown = engine.eventLog.notShown {
                notShownNote(notShown)
            }

            showHiddenStreamsButton

            if density.status == .shown {
                liveIndicator
            }

            pauseButton
            overflowMenu(filters: density.filters)
            collapseButton
        }
    }

    private var expandedSearchRow: some View {
        HStack(spacing: 8) {
            filterField(reaching: .filling)
            Button("Done") {
                isSearchExpanded = false
            }
            .lineLimit(1)
            .fixedSize()
            .headerTapTarget()
        }
    }

    private var searchButton: some View {
        Button {
            isSearchExpanded = true
        } label: {
            Image(systemName: "magnifyingglass")
                .symbolVariant(searchQuery.isEmpty ? .none : .circle.fill)
        }
        .buttonStyle(.borderless)
        .headerTapTarget()
        .accessibilityLabel("Search events")
        .help("Search events")
    }

    private var liveIndicator: some View {
        HStack(spacing: 6) {
            Circle()
                .frame(width: 6, height: 6)
                .foregroundColor(stream.isPaused ? .gray : .green)
            Text(stream.isPaused ? "Paused" : "Live")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize()
        }
    }

    private var modePicker: some View {
        Picker("Mode", selection: modeChoice) {
            ForEach(EventStreamMode.allCases, id: \.self) { mode in
                Label(mode.title, systemImage: mode.systemImage)
                    .labelStyle(.iconOnly)
                    .help(mode.title)
                    .tag(mode)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
        .controlSize(Self.modePickerSize)
        .background {
            ForEach(EventStreamMode.allCases, id: \.self) { mode in
                Button(mode.title) { modeChoice.wrappedValue = mode }
                    .keyboardShortcut(mode.shortcut, modifiers: .command)
                    .opacity(0)
                    .frame(width: 0, height: 0)
                    .accessibilityHidden(true)
            }
        }
    }

    #if os(iOS)
        private static let modePickerSize = ControlSize.large
    #else
        private static let modePickerSize = ControlSize.small
    #endif

    private var modeChoice: Binding<EventStreamMode> {
        Binding(
            get: { LumaAppState.shared.eventStreamMode },
            set: { LumaAppState.shared.eventStreamMode = $0 })
    }

    private var mode: EventStreamMode {
        LumaAppState.shared.eventStreamMode
    }

    @ViewBuilder
    private var showHiddenStreamsButton: some View {
        if mode == .conversations, stream.hiddenStreamCount > 0 {
            Button("Show \(stream.hiddenStreamCount) Hidden") {
                stream.conversations.showHiddenStreams()
            }
            .lineLimit(1)
            .fixedSize()
            .controlSize(.small)
            .help("Show the streams you hid")
        }
    }

    @ViewBuilder
    private var collapseButton: some View {
        if !isCompactWidth, !isInWindow, let onCollapseRequested {
            Button {
                onCollapseRequested()
            } label: {
                Image(systemName: "chevron.down")
            }
            .buttonStyle(.borderless)
            .headerTapTarget()
            .help("Hide the event stream")
        }
    }

    private var isInWindow: Bool {
        LumaAppState.shared.eventStreamPosition == .window
    }

    private func filterField(reaching reach: RowsFilterReach) -> some View {
        RowsFilterField(text: Bindable(stream).searchText, rowsFocus: rowsFocus, reach: reach)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func notShownNote(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .fixedSize()
    }

    private var regularSourceFilter: some View {
        Picker("", selection: Bindable(stream).sourceFilter) {
            sourceFilterOptions
        }
        .pickerStyle(.menu)
        .lineLimit(1)
        .fixedSize()
        .controlSize(.small)
        .help("Filter by event source")
    }

    private var compactSourceFilter: some View {
        Menu {
            Picker("Source", selection: Bindable(stream).sourceFilter) {
                sourceFilterOptions
            }
        } label: {
            Image(systemName: "line.3.horizontal.decrease.circle")
                .symbolVariant(stream.sourceFilter == nil ? .none : .fill)
        }
        .buttonStyle(.borderless)
        .menuIndicator(.hidden)
        .fixedSize()
        .headerTapTarget()
        .accessibilityLabel("Filter by event source")
        .help("Filter by event source")
    }

    @ViewBuilder
    private var sourceFilterOptions: some View {
        Text("All Sources").tag(EventSourceFilter?.none)
        ForEach(EventSourceFilter.allCases, id: \.self) { filter in
            Text(filter.menuTitle).tag(Optional(filter))
        }
    }

    private var regularProcessFilter: some View {
        Menu {
            processFilterContent
        } label: {
            Label(
                stream.selectedProcessName ?? "All Processes",
                systemImage: "line.3.horizontal.decrease.circle"
            )
            .lineLimit(1)
        }
        .fixedSize()
        .controlSize(.small)
        .help("Filter by process")
    }

    private var compactProcessFilter: some View {
        Menu {
            processFilterContent
        } label: {
            Image(systemName: "cpu")
                .symbolVariant(stream.selectedProcessName == nil ? .none : .fill)
        }
        .buttonStyle(.borderless)
        .menuIndicator(.hidden)
        .fixedSize()
        .headerTapTarget()
        .accessibilityLabel("Filter by process")
        .help("Filter by process")
    }

    @ViewBuilder
    private var processFilterContent: some View {
        Button("All Processes") {
            stream.selectedProcessName = nil
        }

        Divider()

        ForEach(stream.processNames, id: \.self) { name in
            Button {
                stream.selectedProcessName = name
            } label: {
                if stream.selectedProcessName == name {
                    Label(name, systemImage: "checkmark")
                } else {
                    Text(name)
                }
            }
        }
    }

    private var pauseButton: some View {
        Button {
            togglePause()
        } label: {
            Image(systemName: stream.isPaused ? "play.fill" : "pause.fill")
        }
        .buttonStyle(.borderless)
        .headerTapTarget()
        .accessibilityLabel(stream.isPaused ? "Resume" : "Pause")
        .help(stream.isPaused ? "Resume live tail" : "Pause event stream")
    }

    private func overflowMenu(filters: EventToolbarFilters) -> some View {
        Menu {
            if filters == .folded {
                Menu {
                    Picker("Source", selection: Bindable(stream).sourceFilter) {
                        sourceFilterOptions
                    }
                    .pickerStyle(.inline)
                } label: {
                    Label(stream.sourceFilter?.menuTitle ?? "All Sources", systemImage: "line.3.horizontal.decrease.circle")
                }

                if !stream.processNames.isEmpty {
                    Menu {
                        processFilterContent
                    } label: {
                        Label(stream.selectedProcessName ?? "All Processes", systemImage: "cpu")
                    }
                }

                Divider()
            }

            Toggle(isOn: Binding(
                get: { engine.eventChime.isEnabled },
                set: { engine.eventChime.isEnabled = $0 }
            )) {
                Label("Sound Events", systemImage: "speaker.wave.2")
            }

            Divider()

            Button {
                Platform.copyToClipboard(engine.transcript(of: stream.rows.all.map(\.event)))
            } label: {
                Label("Copy Events", systemImage: "doc.on.doc")
            }

            Button(role: .destructive) {
                engine.clearEventLog()
                resetAllEventState()
                stream.isPaused = false
            } label: {
                Label("Clear Events", systemImage: "trash")
            }

            #if os(macOS)
                Divider()

                Picker("Position", selection: positionChoice) {
                    ForEach(EventStreamPosition.allCases, id: \.self) { position in
                        Text(position.menuTitle).tag(position)
                    }
                }
            #endif
        } label: {
            Image(systemName: "ellipsis.circle")
                .symbolVariant(filters == .folded && (stream.sourceFilter != nil || stream.selectedProcessName != nil) ? .fill : .none)
        }
        .buttonStyle(.borderless)
        .menuIndicator(.hidden)
        .fixedSize()
        .headerTapTarget()
        .help("More actions")
    }

    private var positionChoice: Binding<EventStreamPosition> {
        Binding(
            get: { LumaAppState.shared.eventStreamPosition },
            set: { LumaAppState.shared.eventStreamPosition = $0 })
    }

    private var eventList: some View {
        ZStack(alignment: .bottomTrailing) {
            VStack(alignment: .leading, spacing: 0) {
                if isCompactWidth, let notShown = engine.eventLog.notShown {
                    notShownNote(notShown)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 4)
                }
                switch mode {
                case .list:
                    EventTableView(
                        rows: stream.rows, selectedIDs: stream.selectedIDs, isLive: !stream.isPaused, columns: columns, focus: rowsFocus,
                        actions: tableActions)
                case .conversations:
                    EventConversationsView(
                        engine: engine, browser: stream.conversations, filter: stream.filter, selectedIDs: stream.selectedIDs,
                        isLive: !stream.isPaused, actions: conversationActions)
                }
            }

            if let empty = emptyStateReason {
                EmptyStateView(reason: empty, isCompactWidth: isCompactWidth)
            }

            if stream.isPaused && stream.pendingNewEvents > 0 {
                Button {
                    goLive()
                } label: {
                    Text("Show \(stream.pendingNewEvents) new event\(stream.pendingNewEvents == 1 ? "" : "s")")
                        .font(.caption)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(.thinMaterial)
                        .clipShape(Capsule())
                }
                .padding()
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: pendingPillAlignment)
            }
        }
        .frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity)
    }

    private var pendingPillAlignment: Alignment {
        switch mode {
        case .list: .bottomTrailing
        case .conversations: .bottom
        }
    }

    private var tableActions: EventTableActions {
        EventTableActions(
            select: select,
            scrolledAway: pause,
            copy: { Platform.copyToClipboard(engine.transcript(of: $0)) },
            eventMenuItems: menuItems(for:))
    }

    private var conversationActions: EventConversationsActions {
        EventConversationsActions(
            select: selectConversation,
            selectStream: selectStream,
            scrolledAway: pause,
            hiddenStreamsChanged: { stream.hiddenStreamCount = stream.conversations.hiddenStreams.count },
            copy: { Platform.copyToClipboard(engine.transcript(of: stream.rows.rows(withIDs: Set($0)).map(\.event))) },
            menuItems: conversationMenuItems(for:))
    }

    private func selectConversation(_ ids: Set<RuntimeEvent.ID>) {
        if stream.isPaused, stream.pendingNewEvents > 0, !ids.isSubset(of: Set(stream.rows.rows(withIDs: ids).map(\.id))) {
            catchUp()
        }
        select(ids)
    }

    private func selectStream(_ id: UUID) {
        selectConversation(Set(engine.eventLog.events(inStream: id).map(\.id)))
    }

    private func conversationMenuItems(for id: RuntimeEvent.ID) -> [InstrumentEventMenuItem] {
        guard let event = stream.rows.rows(withIDs: [id]).first?.event else { return [] }
        let copied = stream.selectedIDs.contains(id) ? stream.rows.rows(withIDs: stream.selectedIDs).map(\.event) : [event]
        return tableActions.menuItems(for: event, copying: copied) { selectStream(event.traffic!.streamID) }
    }

    private var isShowingCompactDetail: Binding<Bool> {
        Binding(
            get: { isCompactWidth && !stream.detailRows.isEmpty },
            set: { _ in clearSelection() })
    }

    enum EmptyReason {
        case noEvents
        case filtered
        case search
    }

    private var emptyStateReason: EmptyReason? {
        if !stream.rows.all.isEmpty {
            return nil
        }

        if stream.displayedEvents.isEmpty {
            return .noEvents
        }

        if !searchQuery.isEmpty {
            return .search
        }

        if stream.sourceFilter != nil || stream.selectedProcessName != nil {
            return .filtered
        }

        return .noEvents
    }

    private var searchQuery: String {
        stream.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func select(_ ids: Set<RuntimeEvent.ID>) {
        stream.selectedIDs = ids
        stream.detailRows = stream.rows.rows(withIDs: ids)
        if !ids.isEmpty {
            pause()
        }
    }

    private func clearSelection() {
        select([])
    }

    private func reveal(eventWithID id: RuntimeEvent.ID) {
        if stream.rows.rows(withIDs: [id]).isEmpty, stream.displayedEvents.contains(where: { $0.id == id }) {
            clearFilters()
        }
        guard !stream.rows.rows(withIDs: [id]).isEmpty else { return }
        select([id])
    }

    private func clearFilters() {
        stream.searchText = ""
        stream.sourceFilter = nil
        stream.selectedProcessName = nil
        rebuildRows()
    }

    private func pause() {
        stream.isPaused = true
    }

    private func togglePause() {
        if stream.isPaused {
            goLive()
        } else {
            pause()
        }
    }

    private func goLive() {
        stream.isPaused = false
        catchUp()
    }

    private func catchUp() {
        stream.pendingNewEvents = 0
        stream.lastEventsVersion = engine.eventLog.totalReceived
        syncWithLog()
    }

    private func handleFlush(_ total: Int) {
        if total == 0 {
            resetAllEventState()
            return
        }

        let arrived = max(0, total - stream.lastEventsVersion)
        stream.lastEventsVersion = total

        if stream.isPaused {
            stream.pendingNewEvents += arrived
            return
        }

        syncWithLog()
    }

    private func syncWithLog() {
        let events = engine.eventLog.events
        guard let last = stream.displayedEvents.last, let kept = events.lastIndex(where: { $0.id == last.id }) else {
            rebuild(from: events)
            return
        }
        let added = events[(kept + 1)...]
        let evicted = stream.displayedEvents.prefix(stream.displayedEvents.count + added.count - events.count)
        stream.displayedEvents = events
        stream.rows.slide(dropping: Set(evicted.map(\.id)), appending: makeRows(added, after: stream.rows.all.last?.event.timestamp))
        noteProcesses(of: added)
    }

    private func rebuild(from events: [RuntimeEvent]) {
        stream.displayedEvents = events
        stream.processNames = []
        noteProcesses(of: events)
        rebuildRows()
    }

    private func rebuildRows() {
        stream.rows.replace(with: makeRows(stream.displayedEvents, after: nil))
    }

    private func makeRows(_ events: some Sequence<RuntimeEvent>, after previous: Date?) -> [EventStreamRow] {
        let filter = stream.filter
        var previous = previous
        var made: [EventStreamRow] = []
        for event in events where engine.admits(event, to: filter) {
            let summary = engine.eventSummary(for: event)
            let delta = previous.flatMap { EventSummary.delta(from: $0, to: event.timestamp) }
            made.append(EventStreamRow(event: event, summary: summary, delta: delta))
            previous = event.timestamp
        }
        return made
    }

    private func noteProcesses(of events: some Sequence<RuntimeEvent>) {
        let names = Set(stream.processNames).union(events.compactMap { engine.eventSummary(for: $0).process })
        if names.count != stream.processNames.count {
            stream.processNames = names.sorted()
        }
    }

    private func applyUpdatedEvent() {
        guard let updated = engine.eventLog.lastUpdated else { return }
        if let index = stream.displayedEvents.lastIndex(where: { $0.id == updated.id }) {
            stream.displayedEvents[index] = updated
        }
        stream.rows.revise(updated, engine: engine)
        if let index = stream.detailRows.firstIndex(where: { $0.id == updated.id }) {
            stream.detailRows[index] = stream.detailRows[index].revised(updated, engine: engine)
        }
    }

    private func resetAllEventState() {
        stream.displayedEvents.removeAll()
        stream.rows.replace(with: [])
        stream.processNames.removeAll()
        stream.pendingNewEvents = 0
        stream.lastEventsVersion = 0
        clearSelection()
    }

    private func menuItems(for event: RuntimeEvent) -> [InstrumentEventMenuItem] {
        [InstrumentEventMenuItem(title: "Pin to Notebook", systemImage: "pin", role: .normal) { pin(event) }]
            + event.instrumentMenuItems(engine: engine, selection: $selection)
            + syscallMenuItems(for: event)
    }

    private func syscallMenuItems(for event: RuntimeEvent) -> [InstrumentEventMenuItem] {
        guard let syscall = event.kernelSyscall, let sessionID = event.sessionID else { return [] }
        return [
            InstrumentEventMenuItem(title: "Exclude \(syscall.name) from Trace", systemImage: "eye.slash", role: .normal) {
                engine.excludeSyscall(named: syscall.name, fromSessionID: sessionID)
            }
        ]
    }

    private func pin(_ evt: RuntimeEvent) {
        let (processName, title) = prettyContext(evt)
        let jsValue: JSInspectValue? = {
            if case .jsValue(let v) = evt.payload { return v }
            return nil
        }()

        engine.addNotebookEntry(
            LumaCore.NotebookEntry(
                title: title,
                details: evt.summaryText,
                jsValue: jsValue,
                binaryData: evt.data.map { Data($0) },
                sessionID: evt.sessionID ?? UUID(),
                processName: processName
            ))
    }

    private func prettyContext(_ evt: RuntimeEvent) -> (process: String?, title: String) {
        let processName = engine.session(id: evt.sessionID ?? UUID())?.processName ?? ""
        switch evt.source {
        case .processOutput(let fd):
            let channel: String = {
                switch fd {
                case 1: return "stdout"
                case 2: return "stderr"
                default: return "fd\(fd)"
                }
            }()
            return (processName, "Output on \(channel)")

        case .script:
            return (processName, "Script Runtime (\(processName))")

        case .console:
            return (processName, "Console (\(processName))")

        case .repl:
            return (processName, "REPL (\(processName))")

        case .instrument(_, _, let displayName):
            return (processName, displayName)

        case .spawnGating(_, let deviceName, _, _, let outcome):
            let title: String
            switch outcome {
            case .captured: title = "Spawn Captured"
            case .released: title = "Spawn Released"
            }
            return (deviceName, title)

        case .kernelSyscall(let tid):
            return (processName, "Syscall on TID \(tid)")

        case .engine(let subsystem):
            return (nil, "Engine (\(subsystem))")
        }
    }
}

@MainActor
@Observable
final class EventStreamState {
    var displayedEvents: [RuntimeEvent] = []
    var rows = EventRows()
    var processNames: [String] = []
    var isPaused = false
    var pendingNewEvents = 0
    var lastEventsVersion = 0
    var searchText = ""
    var sourceFilter: EventSourceFilter?
    var selectedProcessName: String?
    var selectedIDs: Set<RuntimeEvent.ID> = []
    var detailRows: [EventStreamRow] = []
    var detailExtents: [Bool: CGFloat] = [:]
    var hiddenStreamCount = 0
    @ObservationIgnored lazy var conversations = ConversationBrowser(geometry: ConversationFonts.shared.geometry)

    var filter: EventFilter {
        EventFilter(
            sources: sourceFilter.map { [$0] } ?? Set(EventSourceFilter.allCases), process: selectedProcessName,
            query: searchText.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

private struct EmptyStateView: View {
    let reason: EventStreamView.EmptyReason
    let isCompactWidth: Bool

    var body: some View {
        VStack(spacing: isCompactWidth ? 12 : 6) {
            switch reason {
            case .noEvents:
                Text("No events yet")
                    .font(.headline)
                Text("Events from your sessions will appear here.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

            case .filtered:
                Text("No events match the current filters")
                    .font(.headline)
                Text("Try adjusting the source or process filters.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

            case .search:
                Text("No events match your search")
                    .font(.headline)
                Text("Try a different search term.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.clear)
    }
}

private struct EventDetailView: View {
    let rows: [EventStreamRow]
    let engine: Engine
    @Binding var selection: SidebarItemID?
    let openEvent: (RuntimeEvent.ID) -> Void
    let onClose: () -> Void

    @State private var width: CGFloat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text("\(rows.count) event\(rows.count == 1 ? "" : "s")")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Spacer()

                Button {
                    onClose()
                } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.borderless)
                .help("Close")
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)

            Divider()

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(rows) { row in
                        EventDetailEntry(row: row, engine: engine, selection: $selection, width: width - 16, openEvent: openEvent)
                            .padding(8)
                        Divider()
                    }
                }
            }
            .onGeometryChange(for: CGFloat.self, of: \.size.width) { width = $0 }
        }
    }
}

private struct EventDetailEntry: View {
    let row: EventStreamRow
    let engine: Engine
    @Binding var selection: SidebarItemID?
    let width: CGFloat
    let openEvent: (RuntimeEvent.ID) -> Void

    @Environment(\.hexUsesCompactLayout) private var hexUsesCompactLayout

    private var event: RuntimeEvent { row.event }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let traffic = event.traffic {
                trafficHeader(traffic)
                trafficPayload
            } else {
                header
                payload
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func trafficHeader(_ traffic: RuntimeEvent.Traffic) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(row.summary.heading)
                .foregroundStyle(Color(platformColor: traffic.kind.color))
            Text(row.summary.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .font(.system(.caption, design: .monospaced))
    }

    @ViewBuilder
    private var trafficPayload: some View {
        if let details = event.trafficDetails {
            trafficValue(details)
        }
        if let body = event.trafficBody {
            trafficValue(body)
        }
        if let data = event.data, !data.isEmpty {
            if !event.placements.isEmpty || event.traffic?.continuation != nil {
                decodeView(of: data)
            } else if let text = event.trafficText {
                rawText(text)
            } else {
                HexView(data: Data(data), bytesPerRow: fittingBytesPerRow(count: data.count))
            }
        }
    }

    private func trafficValue(_ value: JSInspectValue) -> some View {
        JSInspectValueView(value: value, sessionID: event.sessionID ?? UUID(), engine: engine, selection: $selection)
            .font(.system(.footnote, design: .monospaced))
    }

    private func fittingBytesPerRow(count: Int) -> Int {
        HexLayout.fitting(width: width, byteCount: count, baseAddress: 0, isCompactWidth: hexUsesCompactLayout).bytesPerRow
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text(row.summary.heading)
                .foregroundStyle(.secondary)
            Text(row.summary.time)
                .foregroundStyle(.secondary)
            EventSourceBadge(row: row)

            Spacer(minLength: 8)

            ForEach(event.instrumentMenuItems(engine: engine, selection: $selection)) { item in
                Button(role: item.role == .destructive ? .destructive : nil) {
                    item.action()
                } label: {
                    Label(item.title, systemImage: item.systemImage ?? "questionmark.circle")
                }
                .buttonStyle(.borderless)
            }
        }
        .font(.system(.caption, design: .monospaced))
    }

    @ViewBuilder
    private var payload: some View {
        content
            .stored(.event(event.id), placements: event.placements)
        if let data = event.data, !data.isEmpty {
            decodeView(of: data)
        }
    }

    private func decodeView(of data: [UInt8]) -> some View {
        PatternDecodeView(
            data: Data(data),
            baseAddress: 0,
            sessionID: event.sessionID,
            engine: engine,
            placements: Binding(
                get: { event.placements.placed(at: nil) },
                set: { engine.setPlacements($0, at: nil, in: .event(event.id)) }
            ),
            continuedBy: Data(engine.eventLog.bytesContinuingFrames(placedIn: event)),
            continuation: engine.eventLog.continuation(of: event),
            openEvent: openEvent
        )
        .fixedSize(horizontal: false, vertical: true)
    }

    private var content: some View {
        Group {
            switch event.payload {
            case .jsError(let error):
                jsErrorView(error)
            case .consoleMessage(let message):
                consoleView(message)
            case .jsValue(let value):
                if let rendered = instrumentView {
                    rendered
                } else if let sessionID = event.sessionID {
                    JSInspectValueView(value: value, sessionID: sessionID, engine: engine, selection: $selection)
                        .font(.monospacedContent)
                } else {
                    rawText(String(describing: event.payload))
                }
            case .raw(let message, _):
                if let rendered = instrumentView {
                    rendered
                } else {
                    rawText(RuntimeEvent.text(ofRawMessage: message))
                    syscallBacktrace
                }
            }
        }
    }

    private var instrumentView: AnyView? {
        guard let instrument = engine.instrument(forEvent: event),
            let ui = InstrumentUIRegistry.shared.ui(for: instrument)
        else {
            return nil
        }

        return ui.renderEvent(event, engine: engine, selection: $selection)
    }

    @ViewBuilder
    private var syscallBacktrace: some View {
        if let stack = event.kernelSyscall?.stack, let sessionID = event.sessionID {
            BacktraceView(sessionID: sessionID, engine: engine, selection: $selection) {
                await engine.syscallBacktrace(sessionID: sessionID, stack: stack)
            }
            .padding(.top, 6)
        }
    }

    private func rawText(_ text: String) -> some View {
        RevealingTextView(styled: LumaCore.StyledText(text), allowance: TextReveal.event, wraps: true)
            .font(.system(.footnote, design: .monospaced))
    }

    private func jsErrorView(_ error: JSError) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(error.text)
                .font(.system(.footnote, design: .monospaced))
                .foregroundStyle(Color.red)
                .textSelection(.enabled)

            if let fileName = error.fileName, let line = error.lineNumber {
                Text("\(fileName):\(line)\(error.columnNumber.map { ":\($0)" } ?? "")")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }

            if let stack = error.stack, !stack.isEmpty {
                Text(stack)
                    .font(.system(size: 10, weight: .regular, design: .monospaced))
                    .foregroundColor(.secondary)
                    .textSelection(.enabled)
            }
        }
    }

    private func consoleView(_ message: ConsoleMessage) -> some View {
        HStack(alignment: .top, spacing: 8) {
            ConsoleLevelBadge(level: message.level)

            if let line = message.line {
                rawText(line)
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(message.values.enumerated()), id: \.0) { _, value in
                        JSInspectValueView(
                            value: value,
                            sessionID: event.sessionID ?? UUID(),
                            engine: engine,
                            selection: $selection
                        )
                        .font(.system(.footnote, design: .monospaced))
                    }
                }
            }
        }
    }
}

private struct EventSourceBadge: View {
    let row: EventStreamRow

    var body: some View {
        let color = Color(platformColor: row.sourceColor)
        Text(row.summary.source)
            .font(.caption2)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(EventPalette.sourceBadgeAlpha))
            .foregroundStyle(color)
            .clipShape(RoundedRectangle(cornerRadius: 4))
    }
}

private struct ConsoleLevelBadge: View {
    let level: ConsoleLevel

    var body: some View {
        ZStack {
            ForEach(ConsoleLevel.allCases, id: \.self) { level in
                Text(level.badge)
                    .hidden()
            }
            Text(level.badge)
        }
        .font(.caption2.weight(.semibold))
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(level.badgeColor.opacity(0.15))
        .foregroundStyle(level.badgeColor)
        .clipShape(RoundedRectangle(cornerRadius: 4))
    }
}

extension RuntimeEvent {
    fileprivate func instrumentMenuItems(engine: Engine, selection: Binding<SidebarItemID?>) -> [InstrumentEventMenuItem] {
        guard let instrument = engine.instrument(forEvent: self),
            let ui = InstrumentUIRegistry.shared.ui(for: instrument)
        else {
            return []
        }

        return ui.makeEventContextMenuItems(self, engine: engine, selection: selection)
    }
}

extension View {
    fileprivate func headerTapTarget() -> some View {
        #if os(iOS)
            frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        #else
            self
        #endif
    }
}

extension EventStreamMode {
    fileprivate var systemImage: String {
        switch self {
        case .list: "list.bullet"
        case .conversations: "rectangle.split.3x1"
        }
    }

    fileprivate var shortcut: KeyEquivalent {
        switch self {
        case .list: "1"
        case .conversations: "2"
        }
    }
}

extension ConsoleLevel {
    fileprivate var badgeColor: Color {
        switch self {
        case .info: return .accentColor
        case .debug: return .blue
        case .warning: return .orange
        case .error: return .red
        }
    }
}
