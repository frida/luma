import Adw
import CGLib
import CGtk
import Foundation
import Gtk
import LumaCore

@MainActor
final class ITraceDetailView {
    let widget: Box
    var onOpenChat: (Foundation.UUID) -> Void = { _ in }

    private var trace: ITrace
    private let otherTraces: [ITrace]
    private let engine: Engine
    private let sessionID: Foundation.UUID
    private let bodyContainer: Box
    private let captionLabel: Label
    private let baseCaption: String
    private let scopeLabel: Label
    private let tallyRow: Box
    private let blockCountLabel: Label
    private let patchHitsLabel: Label
    private let moduleList = TraceModuleList()
    private var readerTally: ReaderTally?
    private var moduleActivityTask: Task<Void, Never>?
    private let recordingSummary: TraceRecordingSummaryLabel
    private let lostSeparator: Label
    private let lostLabel: Label
    private let stopButton: Button
    private let chatButton: Button
    private let compareButton: Button
    private var comparisonPicker: ComparisonPicker?
    private var reader: ITraceReader?
    private var readerRevision: ITrace.Revision?
    private var attemptedRevision: ITrace.Revision?
    private var refreshTask: Task<Void, Never>?
    private var openingStatus: OpeningStatus?
    private var browser: Browser?
    private var disassembler: TraceDisassembler?
    private var selectedCallIndex = 0
    private var mode = Mode.graph
    private var serverTotalSize = 0
    private var invalidationListener: Task<Void, Never>?
    fileprivate var appearance: Appearance = ThemeWatcher.currentAppearance()
    private var themeSignalID: gulong = 0

    private enum Mode {
        case graph
        case list
    }

    private struct Browser {
        let breadcrumb: CallBreadcrumb
        let timeline: ITraceTimeline
        let entries: ITraceEntryList
        let graph: ITraceCFGView
    }

    private struct ReaderTally {
        let syscalls: TraceSyscallList
        let sampleHits: TraceSampleHitList
    }

    private struct OpeningStatus {
        let label: Label
        let progressBar: ProgressBar
    }

    private enum ReaderRefresh {
        case open(ITrace)
        case extend(ITraceReader, to: ITrace)

        var target: ITrace {
            switch self {
            case .open(let trace), .extend(_, let trace):
                return trace
            }
        }

        var change: ITraceReaderChange {
            switch self {
            case .open: return .reopened
            case .extend: return .extended
            }
        }

        func run(on engine: Engine, onProgress: @escaping @MainActor (Engine.TraceOpeningProgress) -> Void) async throws -> ITraceReader {
            switch self {
            case .open(let trace):
                return try await engine.openTrace(trace, onProgress: onProgress)
            case .extend(let reader, let trace):
                return try await engine.extendTrace(reader, to: trace, onProgress: onProgress)
            }
        }
    }

    init(
        trace: ITrace,
        otherTraces: [ITrace] = [],
        engine: Engine,
        sessionID: Foundation.UUID
    ) {
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .medium

        self.trace = trace
        self.otherTraces = otherTraces
        self.engine = engine
        self.sessionID = sessionID
        self.baseCaption = "started \(formatter.string(from: trace.startedAt))"

        widget = Box(orientation: .vertical, spacing: 0)
        widget.hexpand = true
        widget.vexpand = true
        widget.marginStart = 16
        widget.marginEnd = 16
        widget.marginTop = 12
        widget.marginBottom = 12

        let headerRow = Box(orientation: .horizontal, spacing: 8)
        headerRow.hexpand = true

        let headerLeft = Box(orientation: .vertical, spacing: 0)
        headerLeft.hexpand = true

        let titleRow = Box(orientation: .horizontal, spacing: 8)
        titleRow.halign = .start
        let titleLabel = Label(str: trace.displayName)
        titleLabel.halign = .start
        titleLabel.add(cssClass: "title-3")
        titleRow.append(child: titleLabel)
        headerLeft.append(child: titleRow)

        tallyRow = Box(orientation: .horizontal, spacing: 8)
        tallyRow.halign = .start
        tallyRow.visible = false
        headerLeft.append(child: tallyRow)

        blockCountLabel = Label(str: "")
        blockCountLabel.add(cssClass: "dim-label")
        blockCountLabel.add(cssClass: "caption")
        tallyRow.append(child: blockCountLabel)

        tallyRow.append(child: moduleList.button)

        captionLabel = Label(str: baseCaption)
        captionLabel.halign = .start
        captionLabel.add(cssClass: "dim-label")
        captionLabel.add(cssClass: "caption")
        headerLeft.append(child: captionLabel)

        scopeLabel = Label(str: "")
        scopeLabel.halign = .start
        scopeLabel.add(cssClass: "dim-label")
        scopeLabel.add(cssClass: "caption")
        headerLeft.append(child: scopeLabel)
        Self.show(scopeOf: trace, in: scopeLabel)

        patchHitsLabel = Label(str: "")
        patchHitsLabel.halign = .start
        patchHitsLabel.add(cssClass: "dim-label")
        patchHitsLabel.add(cssClass: "caption")
        patchHitsLabel.visible = false

        headerRow.append(child: headerLeft)

        let statusRow = Box(orientation: .horizontal, spacing: 4)
        statusRow.valign = .center
        recordingSummary = TraceRecordingSummaryLabel(trace: trace)
        recordingSummary.widget.add(cssClass: "dim-label")
        recordingSummary.widget.add(cssClass: "caption")
        recordingSummary.widget.visible = trace.failureReason == nil
        statusRow.append(child: recordingSummary.widget)
        lostSeparator = Label(str: "\u{00B7}")
        lostSeparator.add(cssClass: "dim-label")
        lostSeparator.add(cssClass: "caption")
        statusRow.append(child: lostSeparator)
        lostLabel = Label(str: "")
        lostLabel.add(cssClass: "error")
        lostLabel.add(cssClass: "caption")
        statusRow.append(child: lostLabel)
        headerRow.append(child: statusRow)
        Self.show(lostOf: trace, in: lostLabel, after: lostSeparator)

        stopButton = Button(label: "Stop")
        stopButton.valign = .center
        stopButton.add(cssClass: "destructive-action")
        stopButton.visible = trace.isRunning && Self.isThreadOrigin(trace.origin)
        let traceID = trace.id
        let stopSessionID = sessionID
        stopButton.onClicked { [weak engine] _ in
            MainActor.assumeIsolated {
                guard let engine else { return }
                Task { @MainActor in
                    await engine.stopThreadTrace(traceID: traceID, sessionID: stopSessionID)
                }
            }
        }
        headerRow.append(child: stopButton)

        chatButton = Button(label: "Chat")
        chatButton.valign = .center
        headerRow.append(child: chatButton)

        compareButton = Button(label: "Compare\u{2026}")
        compareButton.valign = .center
        compareButton.sensitive = false
        headerRow.append(child: compareButton)

        widget.append(child: headerRow)

        bodyContainer = Box(orientation: .vertical, spacing: 8)
        bodyContainer.hexpand = true
        bodyContainer.vexpand = true
        bodyContainer.marginTop = 12
        widget.append(child: bodyContainer)

        if case .failed(let reason) = trace.status {
            showStartFailure(reason)
        } else if trace.dataSize == 0 {
            showWaitingState()
        }

        themeSignalID = ThemeWatcher.subscribe(owner: self) { detail in
            detail.handleThemeChanged()
        }

        invalidationListener = Task { @MainActor [weak self, weak engine, traceID] in
            guard let stream = engine?.traceCacheInvalidations else { return }
            for await invalidation in stream where invalidation.traceID == traceID {
                guard let self else { return }
                self.serverTotalSize = invalidation.knownTotalSize
                self.refreshReader()
            }
        }

        let modeKey = EventControllerKey()
        modeKey.propagationPhase = .capture
        modeKey.onKeyPressed { [weak self] _, keyval, _, _ in
            MainActor.assumeIsolated {
                guard keyval == 0x020 else { return false }
                self?.toggleMode()
                return true
            }
        }
        widget.add(controller: modeKey)

        moduleList.onChoose = { [weak self] function in
            self?.selectCall(function.firstCall)
        }

        chatButton.onClicked { [weak self] _ in
            MainActor.assumeIsolated {
                self?.presentChats()
            }
        }

        compareButton.onClicked { [weak self] _ in
            MainActor.assumeIsolated {
                self?.presentComparePopover()
            }
        }

        refreshReader()
    }

    func update(with trace: ITrace) {
        self.trace = trace
        Self.show(scopeOf: trace, in: scopeLabel)
        recordingSummary.show(trace)
        recordingSummary.widget.visible = trace.failureReason == nil
        Self.show(lostOf: trace, in: lostLabel, after: lostSeparator)
        stopButton.visible = trace.isRunning && Self.isThreadOrigin(trace.origin)
        if case .failed(let reason) = trace.status {
            showStartFailure(reason)
        }
        refreshReader()
    }

    deinit {
        ThemeWatcher.unsubscribe(handlerID: themeSignalID)
        invalidationListener?.cancel()
        refreshTask?.cancel()
        moduleActivityTask?.cancel()
    }

    private func refreshReader() {
        guard refreshTask == nil else { return }
        let engine = self.engine
        refreshTask = Task { @MainActor [weak self] in
            while let refresh = self?.beginNextRefresh() {
                do {
                    let reader = try await refresh.run(on: engine) { [weak self] progress in
                        self?.showProgress(progress)
                    }
                    self?.adopt(reader, from: refresh)
                } catch {
                    self?.showFailure(error)
                }
            }
            self?.refreshTask = nil
        }
    }

    private func beginNextRefresh() -> ReaderRefresh? {
        guard let refresh = nextRefresh() else { return nil }
        attemptedRevision = refresh.target.revision
        if reader == nil {
            showOpeningStatus()
        }
        return refresh
    }

    private func nextRefresh() -> ReaderRefresh? {
        var target = trace
        target.dataSize = max(trace.dataSize, serverTotalSize)
        guard target.dataSize > 0, target.revision != attemptedRevision else { return nil }
        guard let reader, let readerRevision, !(readerRevision.isRunning && !target.isRunning) else { return .open(target) }
        return .extend(reader, to: target)
    }

    private func showProgress(_ progress: Engine.TraceOpeningProgress) {
        let (activity, done, total) =
            switch progress {
            case .downloading(let received, let total): ("Downloading", received, total)
            case .indexing(let scanned, let total): ("Indexing", scanned, total)
            }
        let summary = "\(activity) \(Self.formatBytes(done)) of \(Self.formatBytes(total))\u{2026}"
        if let openingStatus {
            openingStatus.label.setText(str: summary)
            openingStatus.progressBar.fraction = total > 0 ? Double(done) / Double(total) : 0
        } else if refreshTask != nil, done < total {
            captionLabel.setText(str: "\(baseCaption) · \(summary)")
        }
    }

    private func adopt(_ newReader: ITraceReader, from refresh: ReaderRefresh) {
        let anchor = reader.flatMap { $0.functionCalls.isEmpty ? nil : CallAnchor(callAt: selectedCallIndex, in: $0) }
        reader = newReader
        readerRevision = refresh.target.revision
        captionLabel.setText(str: baseCaption)
        showTally(of: newReader)
        disassembler = nil

        guard !newReader.functionCalls.isEmpty else {
            showEmptyState(isRecording: refresh.target.isRunning)
            return
        }
        selectedCallIndex = anchor?.resolve(in: newReader) ?? 0

        guard let browser else {
            showBrowser(with: newReader)
            return
        }
        let calls = newReader.functionCalls
        browser.timeline.update(reader: newReader, change: refresh.change)
        browser.timeline.setSelected(index: selectedCallIndex)
        browser.breadcrumb.show(callAt: selectedCallIndex, in: calls)
        browser.entries.update(reader: newReader, followedCall: calls[selectedCallIndex].entryRange)
        browser.graph.update(reader: newReader, selectedCallIndex: selectedCallIndex, change: refresh.change)
    }

    private func showTally(of reader: ITraceReader) {
        tallyRow.visible = true
        blockCountLabel.label = "\(reader.entryCount.formatted()) blocks"
        Self.show(patchHitsOf: reader, in: patchHitsLabel)
        summarizeModules(of: reader)
        if let readerTally {
            readerTally.syscalls.update(reader: reader)
            readerTally.sampleHits.update(reader: reader)
            return
        }
        let tally = ReaderTally(syscalls: TraceSyscallList(reader: reader), sampleHits: TraceSampleHitList(reader: reader))
        tally.syscalls.onChoose = { [weak self] syscall in
            self?.reveal(entryAt: syscall.entryIndex)
        }
        tally.sampleHits.onChoose = { [weak self] hit in
            self?.reveal(entryAt: hit.entryIndex)
        }
        tallyRow.append(child: tally.syscalls.button)
        tallyRow.append(child: tally.sampleHits.button)
        tallyRow.append(child: patchHitsLabel)
        readerTally = tally
    }

    private func summarizeModules(of reader: ITraceReader) {
        moduleActivityTask?.cancel()
        moduleActivityTask = Task { @MainActor [weak self] in
            let activity = await Self.moduleActivity(of: reader)
            guard !Task.isCancelled else { return }
            self?.moduleList.show(activity)
        }
    }

    @concurrent
    private nonisolated static func moduleActivity(of reader: ITraceReader) async -> [TraceModuleActivity] {
        reader.moduleActivity()
    }

    private func showBrowser(with reader: ITraceReader) {
        clearBody()

        let breadcrumb = CallBreadcrumb()
        breadcrumb.onSelect = { [weak self] callIndex in
            self?.selectCall(callIndex)
        }
        let timeline = ITraceTimeline(reader: reader)
        timeline.onSelect = { [weak self] callIndex in
            self?.selectCall(callIndex)
        }
        timeline.onNavigate = { [weak self] step in
            self?.navigate(step)
        }
        let entries = ITraceEntryList(reader: reader)
        entries.onSelect = { [weak self] entryIndex in
            self?.followEntry(entryIndex)
        }
        let graph = makeGraphView(reader: reader)

        bodyContainer.append(child: breadcrumb.widget)
        bodyContainer.append(child: timeline.widget)
        bodyContainer.append(child: entries.widget)
        bodyContainer.append(child: graph.widget)
        browser = Browser(breadcrumb: breadcrumb, timeline: timeline, entries: entries, graph: graph)
        compareButton.sensitive = true
        timeline.setSelected(index: selectedCallIndex)
        breadcrumb.show(callAt: selectedCallIndex, in: reader.functionCalls)
        entries.follow(call: reader.functionCalls[selectedCallIndex].entryRange)
        applyMode()
    }

    private func makeGraphView(reader: ITraceReader) -> ITraceCFGView {
        let canDisassemble = engine.session(id: sessionID)?.processInfo != nil
        let disasmProvider: (UInt64, Int) async -> StyledText = { [weak self] address, size in
            guard let self else { return StyledText(spans: []) }
            return await self.currentDisassembler().disassemble(at: address, size: size, appearance: self.appearance, withFlags: false)
        }
        let addressesProvider: (UInt64, Int) async -> [UInt64] = { [weak self] address, size in
            guard let self else { return [] }
            return await self.currentDisassembler().instructionAddresses(at: address, size: size)
        }

        let view = ITraceCFGView(
            reader: reader,
            engine: engine,
            sessionID: sessionID,
            selectedCallIndex: selectedCallIndex,
            disasmProvider: canDisassemble ? disasmProvider : nil,
            instructionAddressesProvider: canDisassemble ? addressesProvider : nil
        )
        view.onSelect = { [weak self] entryIndex in
            self?.browser?.entries.select(entryIndex)
        }
        view.onActivateCall = { [weak self] entryIndex in
            guard let self, let reader = self.reader else { return }
            self.selectCall(reader.callIndex(containing: entryIndex)!)
        }
        view.onNavigate = { [weak self] step in
            self?.navigate(step)
        }
        view.onChat = { [weak self] address in
            self?.startChat(aboutInstructionAt: address)
        }
        return view
    }

    private func currentDisassembler() -> TraceDisassembler {
        if let disassembler {
            return disassembler
        }
        let made = TraceDisassembler(
            reader: reader!, processInfo: engine.session(id: sessionID)!.processInfo!, liveNode: engine.node(forSessionID: sessionID))
        disassembler = made
        return made
    }

    private func navigate(_ step: CallStep) {
        guard let target = reader?.functionCalls.call(step, from: selectedCallIndex) else { return }
        selectCall(target)
    }

    private func selectCall(_ index: Int) {
        guard let browser, let reader else { return }
        selectedCallIndex = index
        browser.timeline.setSelected(index: index)
        browser.breadcrumb.show(callAt: index, in: reader.functionCalls)
        browser.entries.follow(call: reader.functionCalls[index].entryRange)
        if mode == .graph {
            browser.graph.setSelectedCall(index: index)
        }
    }

    private func reveal(entryAt entryIndex: Int) {
        guard let reader, let browser else { return }
        selectCall(reader.callIndex(containing: entryIndex)!)
        switch mode {
        case .graph:
            browser.graph.reveal(blockAt: reader.entry(at: entryIndex).blockAddress)
        case .list:
            browser.entries.select(entryIndex)
        }
    }

    private func followEntry(_ entryIndex: Int) {
        let callIndex = reader!.callIndex(containing: entryIndex)!
        guard callIndex != selectedCallIndex else { return }
        selectedCallIndex = callIndex
        browser?.timeline.setSelected(index: callIndex)
        browser?.breadcrumb.show(callAt: callIndex, in: reader!.functionCalls)
        browser?.entries.highlight(call: reader!.functionCalls[callIndex].entryRange)
    }

    private func toggleMode() {
        switch mode {
        case .graph: mode = .list
        case .list: mode = .graph
        }
        applyMode()
    }

    private func applyMode() {
        guard let browser else { return }
        browser.entries.widget.visible = mode == .list
        browser.graph.widget.visible = mode == .graph
        switch mode {
        case .graph:
            browser.graph.setSelectedCall(index: selectedCallIndex)
            browser.graph.focus()
        case .list:
            browser.entries.focus()
        }
    }

    private func presentChats() {
        let chats = engine.objectChats
        let found = chats.chats(aboutTrace: trace.id)
        guard !found.isEmpty else {
            startChat(aboutInstructionAt: nil)
            return
        }
        let titled: [ContextMenu.Item] = found.map { chat in
            .init(chats.displayTitle(of: chat)) { [weak self] in self?.onOpenChat(chat.id) }
        }
        let newChat: [ContextMenu.Item] = [.init("New Chat about This Trace") { [weak self] in self?.startChat(aboutInstructionAt: nil) }]
        ContextMenu.present([titled, newChat], at: chatButton, x: 0, y: Double(chatButton.height))
    }

    private func startChat(aboutInstructionAt address: UInt64?) {
        let chats = engine.objectChats
        let traceID = trace.id
        let sessionID = sessionID
        Task { @MainActor [weak self] in
            do {
                let started =
                    if let address {
                        try await chats.start(aboutInstructionAt: address, inTrace: traceID, in: sessionID)
                    } else {
                        try await chats.start(aboutTrace: traceID, in: sessionID)
                    }
                self?.onOpenChat(started.chat.id)
            } catch {
                AddressActionMenu.errorReporter?("Can\u{2019}t start a chat: \(error.localizedDescription)")
            }
        }
    }

    private func presentComparePopover() {
        let sameHookTraces = otherTraces
            .filter { Self.isSameHook($0.origin, trace.origin) }
            .sorted { $0.startedAt < $1.startedAt }
        let picker = ComparisonPicker(callAt: selectedCallIndex, in: reader!, otherTraces: sameHookTraces)
        picker.onPick = { [weak self] counterpart in
            self?.compare(with: counterpart)
        }
        picker.present(from: compareButton)
        comparisonPicker = picker
    }

    private func compare(with counterpart: ITraceDiffView.Counterpart) {
        ITraceDiffView.present(
            from: compareButton,
            left: ITraceDiffView.Side(trace: trace, reader: reader!, call: selectedCallIndex),
            right: counterpart,
            engine: engine)
    }

    fileprivate func handleThemeChanged() {
        let now = ThemeWatcher.currentAppearance()
        guard now != appearance else { return }
        appearance = now
        browser?.graph.invalidateDisasm()
    }

    private func clearBody() {
        while let child = bodyContainer.firstChild {
            bodyContainer.remove(child: child)
        }
        openingStatus = nil
        browser = nil
        compareButton.sensitive = false
    }

    private func showOpeningStatus() {
        clearBody()

        let status = Box(orientation: .vertical, spacing: 8)
        status.halign = .center
        status.marginTop = 24

        let label = Label(str: "Opening trace\u{2026}")
        label.add(cssClass: "dim-label")
        status.append(child: label)

        let progressBar = ProgressBar()
        progressBar.setSizeRequest(width: 320, height: -1)
        status.append(child: progressBar)

        bodyContainer.append(child: status)
        openingStatus = OpeningStatus(label: label, progressBar: progressBar)
    }

    private func showWaitingState() {
        clearBody()

        let waiting = Box(orientation: .vertical, spacing: 8)
        waiting.halign = .center
        waiting.valign = .center
        waiting.marginTop = 24
        waiting.marginBottom = 24

        let icon = Gtk.Image(iconName: "media-record-symbolic")
        icon.add(cssClass: "error")
        waiting.append(child: icon)

        let label = Label(str: "Waiting for trace data\u{2026}")
        label.add(cssClass: "dim-label")
        waiting.append(child: label)

        bodyContainer.append(child: waiting)
    }

    private func showStartFailure(_ reason: String) {
        clearBody()

        let failure = Box(orientation: .vertical, spacing: 8)
        failure.halign = .center
        failure.valign = .center
        failure.hexpand = true
        failure.vexpand = true

        let icon = Gtk.Image(iconName: "dialog-error-symbolic")
        icon.pixelSize = 32
        icon.add(cssClass: "error")
        failure.append(child: icon)

        let title = Label(str: "Unable to start trace")
        title.add(cssClass: "title-4")
        failure.append(child: title)

        let detail = Label(str: reason)
        detail.add(cssClass: "dim-label")
        detail.wrap = true
        detail.justify = .center
        detail.selectable = true
        failure.append(child: detail)

        bodyContainer.append(child: failure)
    }

    private func showFailure(_ error: Error) {
        clearBody()

        let errorLabel = Label(str: "Failed to open trace: \(error)")
        errorLabel.halign = .start
        errorLabel.wrap = true
        errorLabel.add(cssClass: "error")
        bodyContainer.append(child: errorLabel)
    }

    private func showEmptyState(isRecording: Bool) {
        clearBody()

        let empty = Box(orientation: .vertical, spacing: 8)
        empty.halign = .center
        empty.valign = .center
        empty.hexpand = true
        empty.vexpand = true

        let icon = Gtk.Image(iconName: isRecording ? "media-record-symbolic" : "view-grid-symbolic")
        icon.pixelSize = 32
        if isRecording { icon.add(cssClass: "error") } else { icon.add(cssClass: "dim-label") }
        empty.append(child: icon)

        let title = Label(str: isRecording ? "Recording\u{2026}" : "No control-flow data")
        title.add(cssClass: "title-4")
        empty.append(child: title)

        let detail = Label(str: isRecording
            ? "Waiting for the first executed instructions to arrive."
            : "This trace finished without capturing any executed instructions.")
        detail.add(cssClass: "dim-label")
        detail.wrap = true
        detail.justify = .center
        empty.append(child: detail)

        bodyContainer.append(child: empty)
    }

    private static func show(scopeOf trace: ITrace, in label: Label) {
        label.label = trace.scope.summary.map { "Scope: \($0)" } ?? ""
        label.tooltipText = trace.scope.details
        label.visible = trace.scope.summary != nil
    }

    private static func show(patchHitsOf reader: ITraceReader, in label: Label) {
        label.label = reader.patchHitSummary ?? ""
        label.tooltipText = reader.patchListing
        label.visible = reader.patchHitSummary != nil
    }

    private static func show(lostOf trace: ITrace, in label: Label, after separator: Label) {
        label.label = trace.lostSummary
        separator.visible = trace.hasLosses
        label.visible = trace.hasLosses
    }

    private static func isThreadOrigin(_ origin: ITrace.Origin) -> Bool {
        if case .thread = origin { return true }
        return false
    }

    private static func isSameHook(_ a: ITrace.Origin, _ b: ITrace.Origin) -> Bool {
        if case .functionCall(let aHook, _) = a, case .functionCall(let bHook, _) = b {
            return aHook == bHook
        }
        return false
    }

    private static func formatBytes(_ count: Int) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: Int64(count))
    }
}

@MainActor
private final class CallBreadcrumb {
    let widget = Box(orientation: .horizontal, spacing: 8)
    var onSelect: (Int) -> Void = { _ in }

    private let scroll = ScrolledWindow()
    private let row = Box(orientation: .horizontal, spacing: 0)
    private let countLabel = Label(str: "")
    private var crumbs: [Crumb] = []

    private static let labelCharacters = 40

    private struct Crumb {
        let call: Int
        let box: Box
        let label: Label
    }

    init() {
        widget.hexpand = true
        scroll.hexpand = true
        scroll.setPolicy(hscrollbarPolicy: .automatic, vscrollbarPolicy: .never)
        scroll.set(child: row)
        widget.append(child: scroll)
        countLabel.valign = .center
        countLabel.add(cssClass: "caption")
        countLabel.add(cssClass: "numeric")
        countLabel.add(cssClass: "dim-label")
        widget.append(child: countLabel)
        scroll.hadjustment.onChanged { adjustment in
            MainActor.assumeIsolated {
                adjustment.value = adjustment.upper - adjustment.pageSize
            }
        }
    }

    func show(callAt position: Int, in calls: TraceFunctionCalls) {
        let stack = Array(sequence(first: position) { calls.parent(ofCallAt: $0) }.reversed())
        let kept = zip(crumbs, stack).prefix { $0.call == $1 }.count
        for crumb in crumbs[kept...] {
            row.remove(child: crumb.box)
        }
        crumbs.removeLast(crumbs.count - kept)
        crumbs.last?.label.remove(cssClass: "accent")
        for call in stack[kept...] {
            crumbs.append(makeCrumb(for: call, in: calls))
        }
        crumbs.last!.label.add(cssClass: "accent")
        countLabel.label =
            "\(calls.entryCount(ofCallAt: position).formatted()) blocks, \(calls.ownEntryCount(ofCallAt: position).formatted()) own"
    }

    private func makeCrumb(for call: Int, in calls: TraceFunctionCalls) -> Crumb {
        let box = Box(orientation: .horizontal, spacing: 0)
        if !crumbs.isEmpty {
            let separator = Label(str: "\u{203A}")
            separator.add(cssClass: "dim-label")
            box.append(child: separator)
        }

        let function = calls[call]
        let name = function.functionName.compactSymbolName
        let label = Label(str: name)
        label.ellipsize = .middle
        label.widthChars = min(name.count, Self.labelCharacters)
        label.maxWidthChars = Self.labelCharacters
        let button = Button()
        button.add(cssClass: "flat")
        button.add(cssClass: "caption")
        button.set(child: label)
        button.tooltipText = "\(function.functionName) \u{00B7} \(function.entryCount.formatted()) entries"
        button.onClicked { [weak self] _ in
            MainActor.assumeIsolated {
                self?.onSelect(call)
            }
        }
        box.append(child: button)

        row.append(child: box)
        return Crumb(call: call, box: box, label: label)
    }
}

private struct CallAnchor {
    let startIndex: Int
    let levelAboveInnermost: Int

    init(callAt position: Int, in reader: ITraceReader) {
        startIndex = reader.functionCalls[position].startIndex
        levelAboveInnermost = Self.enclosingCalls(ofEntry: startIndex, in: reader).prefix { $0 != position }.count
    }

    func resolve(in reader: ITraceReader) -> Int {
        Self.enclosingCalls(ofEntry: startIndex, in: reader).dropFirst(levelAboveInnermost).first { _ in true }!
    }

    private static func enclosingCalls(ofEntry index: Int, in reader: ITraceReader) -> UnfoldFirstSequence<Int> {
        sequence(first: reader.callIndex(containing: index)!) { reader.functionCalls.parent(ofCallAt: $0) }
    }
}

enum ITraceReaderChange {
    case extended
    case reopened
}

enum CallStep {
    case parent
    case firstChild
    case previousSibling
    case nextSibling
}

extension TraceFunctionCall {
    var entryRange: Swift.Range<Int> {
        startIndex..<endIndex
    }
}

extension TraceFunctionCalls {
    func call(_ step: CallStep, from position: Int) -> Int? {
        switch step {
        case .parent: return parent(ofCallAt: position)
        case .firstChild: return firstChild(ofCallAt: position)
        case .previousSibling: return previousSibling(ofCallAt: position)
        case .nextSibling: return nextSibling(ofCallAt: position)
        }
    }

    private func firstChild(ofCallAt position: Int) -> Int? {
        let candidate = position + 1
        guard candidate < count, parent(ofCallAt: candidate) == position else { return nil }
        return candidate
    }

    private func previousSibling(ofCallAt position: Int) -> Int? {
        guard let parent = parent(ofCallAt: position) else { return nil }
        var candidate = position - 1
        while candidate != parent {
            let candidateParent = self.parent(ofCallAt: candidate)!
            if candidateParent == parent {
                return candidate
            }
            candidate = candidateParent
        }
        return nil
    }

    private func nextSibling(ofCallAt position: Int) -> Int? {
        let candidate = firstPosition(startingAtOrAfter: self[position].endIndex)
        guard candidate < count, parent(ofCallAt: candidate) == parent(ofCallAt: position) else { return nil }
        return candidate
    }

    private func firstPosition(startingAtOrAfter entryIndex: Int) -> Int {
        var low = 0
        var high = count
        while low < high {
            let middle = (low + high) / 2
            if self[middle].startIndex < entryIndex {
                low = middle + 1
            } else {
                high = middle
            }
        }
        return low
    }
}
