import Frida
import LumaCore
import SwiftUI
import SwiftyPharo

struct ITraceDetailView: View {
    let trace: LumaCore.ITrace
    let session: LumaCore.ProcessSession
    let engine: Engine
    @Binding var selection: SidebarItemID?

    @State private var reading: Reading = .opening
    @State private var readRevision: LumaCore.ITrace.Revision?
    @State private var following: Following = .idle
    @State private var progress: Engine.TraceOpeningProgress?
    @State private var disassembler: TraceDisassembler?
    @State private var readerOpenings = 0
    @State private var selectedCallIndex: Int?
    @State private var invocationGraph: InvocationGraph?
    @State private var cfgTask: Task<Void, Never>?
    @State private var cfgSelectedNodeKey: CFGGraph.NodeKey?
    @State private var pendingNodeKey: CFGGraph.NodeKey?
    @State private var pendingViewport: GraphViewport?
    @State private var pendingTimelineViewport: FlameChartViewport?
    @State private var isShowingSyscalls = false
    @State private var isShowingSampleHits = false
    @State private var isShowingModules = false
    @State private var moduleActivity: [TraceModuleActivity]?
    @State private var moduleActivityTask: Task<Void, Never>?
    @State private var showComparisonPicker = false
    @State private var comparison: ComparisonTarget?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.navigationHistory) private var navigationHistory
    @Environment(\.errorPresenter) private var errorPresenter

    private enum Reading {
        case empty
        case opening
        case failed(String)
        case open(ITraceReader)
    }

    private enum Following {
        case idle
        case catchingUp
    }

    private enum ReaderChange {
        case extended
        case reopened
    }

    private var node: LumaCore.ProcessNode? {
        engine.node(forSessionID: session.id)
    }

    private var place: SidebarItemID {
        .itrace(session.id, trace.id)
    }

    private var liveTrace: LumaCore.ITrace {
        engine.tracesBySession[session.id]?.first(where: { $0.id == trace.id }) ?? trace
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()

            switch reading {
            case .empty:
                emptyState(liveTrace.status)
            case .opening:
                openingState
            case .failed(let message):
                Text(message)
                    .font(.system(.body, design: .monospaced))
                    .foregroundStyle(.red)
                    .padding()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            case .open(let reader):
                traceContent(reader)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onAppear { followTrace() }
        .onChange(of: liveTrace.revision) { _, _ in
            followTrace()
        }
        .onChange(of: selectedCallIndex) { _, _ in
            rebuildCFG()
            noteSpot()
        }
        .onChange(of: cfgSelectedNodeKey) { _, _ in
            noteSpot()
        }
        .onChange(of: navigationHistory?.restoration) { _, _ in
            guard openReader != nil, let spot = navigationHistory?.takeRestoration(for: place) else { return }
            restore(spot)
        }
    }

    private var header: some View {
        let live = liveTrace
        return HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(live.displayName)
                    .font(.headline)
                HStack(spacing: 12) {
                    if case .open(let reader) = reading {
                        Text("\(reader.entryCount) blocks")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if let moduleActivity, !moduleActivity.isEmpty {
                            modulesButton(moduleActivity)
                        }
                        if reader.syscallCount > 0 {
                            syscallsButton(reader)
                        }
                        if reader.sampleHitCount > 0 {
                            sampleHitsButton(reader)
                        }
                        if let patchHitSummary = reader.patchHitSummary {
                            Text(patchHitSummary)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .help(reader.patchListing)
                        }
                    }
                    switch live.status {
                    case .recording:
                        Label("recording", systemImage: "record.circle")
                            .font(.caption)
                            .foregroundStyle(.red)
                    case .failed:
                        Label("failed", systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.red)
                    case .stopped:
                        EmptyView()
                    }
                    if case .open = reading, following == .catchingUp, let progress {
                        Text(progressDescription(progress))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Text((live.stoppedAt ?? live.startedAt).formatted(date: .abbreviated, time: .standard))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if let scope = live.scope.summary {
                        Text("Scope: \(scope)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .help(live.scope.details)
                    }
                }
            }

            Spacer()

            if live.failureReason == nil {
                recordingStatus(live)
            }

            if live.isRunning, isThreadOrigin(live.origin) {
                Button {
                    Task { @MainActor in
                        await engine.stopThreadTrace(traceID: trace.id, sessionID: session.id)
                    }
                } label: {
                    Label("Stop", systemImage: "stop.circle")
                }
                .tint(.red)
            }

            chatControl

            Button("Compare…") {
                showComparisonPicker = true
            }
            .disabled(selectedCallIndex == nil)
            .popover(isPresented: $showComparisonPicker) {
                if let openReader, let selectedCallIndex {
                    ComparisonPicker(reader: openReader, callIndex: selectedCallIndex, otherTraces: otherTracesForSameHook) {
                        comparison = $0
                        showComparisonPicker = false
                    }
                }
            }
            .sheet(item: $comparison) { target in
                comparisonSheet(for: target)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private var chatControl: some View {
        let chats = engine.objectChats.chats(aboutTrace: trace.id)
        if chats.isEmpty {
            Button {
                startChat(aboutInstructionAt: nil)
            } label: {
                Label("Chat", systemImage: "bubble.left.and.text.bubble.right")
            }
        } else {
            Menu {
                ForEach(chats) { chat in
                    Button(engine.objectChats.displayTitle(of: chat)) { selection = .chat(chat.id) }
                }
                Divider()
                Button("New Chat about This Trace") { startChat(aboutInstructionAt: nil) }
            } label: {
                Label("Chat", systemImage: "bubble.left.and.text.bubble.right")
            }
            .fixedSize()
        }
    }

    private func startChat(aboutInstructionAt address: UInt64?) {
        let traceID = trace.id
        let sessionID = session.id
        Task { @MainActor in
            do {
                selection = .chat(try await engine.startChat(aboutInstructionAt: address, inTrace: traceID, in: sessionID))
            } catch {
                errorPresenter.present("Can’t start the chat", error.localizedDescription)
            }
        }
    }

    private func recordingStatus(_ live: LumaCore.ITrace) -> some View {
        HStack(spacing: 4) {
            TraceRecordingSummary(trace: live)
            if live.hasLosses {
                Text("\u{00B7}")
                Text(live.lostSummary)
                    .foregroundStyle(.red)
            }
        }
        .foregroundStyle(.secondary)
        .font(.caption)
    }

    @ViewBuilder
    private func emptyState(_ status: LumaCore.ITrace.Status) -> some View {
        switch status {
        case .recording:
            emptyState(
                symbol: "record.circle", tint: .red, title: "Recording…",
                detail: "Waiting for the first executed instructions to arrive.")
        case .stopped:
            emptyState(
                symbol: "square.on.square.dashed", tint: .secondary, title: "No control-flow data",
                detail: "This trace finished without capturing any executed instructions.")
        case .failed(let reason):
            emptyState(symbol: "exclamationmark.triangle.fill", tint: .red, title: "Unable to start trace", detail: reason)
        }
    }

    private func emptyState(symbol: String, tint: Color, title: String, detail: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 32))
                .foregroundStyle(tint)
            Text(title)
                .font(.headline)
            Text(detail)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .textSelection(.enabled)
                .padding(.horizontal, 24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var openingState: some View {
        Group {
            if let progress {
                ProgressView(value: progressFraction(progress)) {
                    Text(progressDescription(progress))
                }
            } else {
                ProgressView("Opening trace…")
            }
        }
        .frame(maxWidth: 360)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func modulesButton(_ modules: [TraceModuleActivity]) -> some View {
        drillDownButton(modules.count == 1 ? "1 module" : "\(modules.count) modules", help: "Show the modules and functions called") {
            isShowingModules.toggle()
        }
        .popover(isPresented: $isShowingModules, arrowEdge: .bottom) {
            TraceModuleList(modules: modules) { function in
                isShowingModules = false
                jump(toCallAt: function.firstCall)
            }
        }
    }

    private func syscallsButton(_ reader: ITraceReader) -> some View {
        drillDownButton(reader.syscallCount == 1 ? "1 syscall" : "\(reader.syscallCount) syscalls", help: "Show the syscalls") {
            isShowingSyscalls.toggle()
        }
        .popover(isPresented: $isShowingSyscalls, arrowEdge: .bottom) {
            TraceSyscallList(reader: reader) { syscall in
                isShowingSyscalls = false
                reveal(entryAt: syscall.entryIndex, in: reader)
            }
        }
    }

    private func sampleHitsButton(_ reader: ITraceReader) -> some View {
        drillDownButton(reader.sampleHitCount == 1 ? "1 sample hit" : "\(reader.sampleHitCount) sample hits", help: "Show the sample hits") {
            isShowingSampleHits.toggle()
        }
        .popover(isPresented: $isShowingSampleHits, arrowEdge: .bottom) {
            TraceSampleHitList(reader: reader) { hit in
                isShowingSampleHits = false
                reveal(entryAt: hit.entryIndex, in: reader)
            }
        }
    }

    private func drillDownButton(_ title: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption)
                .underline()
                .foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private func reveal(entryAt entryIndex: Int, in reader: ITraceReader) {
        guard let callIndex = reader.callIndex(containing: entryIndex) else { return }
        recordJump()
        show(callAt: callIndex, nodeKey: CFGGraph.nodeKey(address: reader.entry(at: entryIndex).blockAddress, section: callIndex))
    }

    private func jump(toCallAt callIndex: Int) {
        recordJump()
        selectedCallIndex = callIndex
    }

    private func recordJump() {
        navigationHistory?.willJump(within: place)
    }

    private func restore(_ spot: NavigationSpot) {
        switch spot {
        case .trace(let spot):
            pendingViewport = spot.viewport
            pendingTimelineViewport = spot.timeline
            show(callAt: spot.callIndex, nodeKey: spot.block.map { CFGGraph.nodeKey(address: $0, section: spot.callIndex) })
        }
    }

    private func show(callAt callIndex: Int, nodeKey: CFGGraph.NodeKey?) {
        if callIndex == selectedCallIndex, invocationGraph != nil {
            cfgSelectedNodeKey = nodeKey
        } else {
            pendingNodeKey = nodeKey
            selectedCallIndex = callIndex
        }
    }

    private func noteSpot(changing change: (inout TraceSpot) -> Void = { _ in }) {
        guard let navigationHistory, let selectedCallIndex else { return }
        var spot = noted(navigationHistory) ?? TraceSpot(callIndex: selectedCallIndex)
        if spot.callIndex != selectedCallIndex {
            spot.callIndex = selectedCallIndex
            spot.viewport = nil
        }
        spot.block = cfgSelectedNodeKey.flatMap { $0.section == selectedCallIndex ? $0.address : nil }
        change(&spot)
        navigationHistory.note(.trace(spot), at: place)
    }

    private func noted(_ history: NavigationHistory<SidebarItemID>) -> TraceSpot? {
        guard case .trace(let spot) = history.spot(at: place) else { return nil }
        return spot
    }

    @ViewBuilder
    private func traceContent(_ reader: ITraceReader) -> some View {
        if reader.functionCalls.isEmpty {
            emptyState(liveTrace.status)
        } else {
            VStack(spacing: 0) {
                ITraceTimeline(
                    reader: reader,
                    selectedCallIndex: $selectedCallIndex,
                    viewportToRestore: pendingTimelineViewport,
                    onViewportRestored: { pendingTimelineViewport = nil },
                    onViewportChange: { viewport in noteSpot { $0.timeline = viewport } })
                    .padding(.horizontal, 8)
                    .padding(.top, 6)
                    .padding(.bottom, 2)

                if let selectedCallIndex {
                    CallBreadcrumb(calls: reader.functionCalls, selectedCallIndex: selectedCallIndex) {
                        jump(toCallAt: $0)
                    }
                }

                Divider()

                if let invocationGraph {
                    cfgView(invocationGraph, reader: reader)
                } else {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func cfgView(_ invocation: InvocationGraph, reader: ITraceReader) -> some View {
        ITraceCFGView(
            graph: invocation.graph,
            readerOpening: invocation.readerOpening,
            currentSection: selectedCallIndex ?? 0,
            blockBytes: { reader.blockBytes(at: $0) },
            registerInfo: { invocation.registerInfo(of: $0, in: reader) },
            registerNames: reader.registerNames,
            disasmProvider: disassembler.map { d in
                { [colorScheme] addr, size in
                    await d.disassemble(at: addr, size: size, appearance: colorScheme == .dark ? .dark : .light, withFlags: false)
                }
            },
            instructionAddressesProvider: disassembler.map { d in
                { addr, size in
                    await d.instructionAddresses(at: addr, size: size)
                }
            },
            engine: engine,
            sessionID: session.id,
            functionEntries: invocation.functionEntries,
            callees: invocation.callees,
            traceMarks: invocation.traceMarks,
            selectedNodeKey: $cfgSelectedNodeKey,
            viewportToRestore: pendingViewport,
            onViewportRestored: { pendingViewport = nil },
            onViewportChange: { viewport in noteSpot { $0.viewport = viewport } },
            onNavigateFunction: { direction in
                navigate(direction < 0 ? .previousSibling : .nextSibling, in: reader)
            },
            onOpenCallee: { jump(toCallAt: $0) },
            onNavigate: { selection = $0 },
            onChat: { startChat(aboutInstructionAt: $0) }
        )
    }

    private var openReader: ITraceReader? {
        if case .open(let reader) = reading { return reader }
        return nil
    }

    private var otherTracesForSameHook: [LumaCore.ITrace] {
        (engine.tracesBySession[session.id] ?? [])
            .filter { sameHook($0.origin, trace.origin) && $0.id != trace.id }
            .sorted(by: { $0.startedAt < $1.startedAt })
    }

    @ViewBuilder
    private func comparisonSheet(for target: ComparisonTarget) -> some View {
        if let openReader, let selectedCallIndex {
            DiffLoader(
                engine: engine,
                left: DiffSubject(reader: openReader, callIndex: selectedCallIndex, traceName: trace.displayName),
                target: target
            )
        }
    }

    private func followTrace() {
        guard following == .idle else { return }
        following = .catchingUp
        Task { @MainActor in
            await catchUp()
            following = .idle
        }
    }

    private func catchUp() async {
        var target = liveTrace
        while target.revision != readRevision {
            progress = nil
            if target.dataSize == 0 {
                reading = .empty
                readRevision = target.revision
            } else {
                do {
                    let (reader, change) = try await read(target)
                    adopt(reader, revision: target.revision, change: change)
                } catch {
                    reading = .failed("Failed to open trace: \(error.localizedDescription)")
                    readRevision = target.revision
                }
            }
            target = liveTrace
        }
    }

    private func read(_ target: LumaCore.ITrace) async throws -> (ITraceReader, ReaderChange) {
        if let openReader, target.isRunning {
            return (try await engine.extendTrace(openReader, to: target) { progress = $0 }, .extended)
        }
        if openReader == nil {
            reading = .opening
        }
        return (try await engine.openTrace(target) { progress = $0 }, .reopened)
    }

    private func adopt(_ reader: ITraceReader, revision: LumaCore.ITrace.Revision, change: ReaderChange) {
        let previous = openReader.flatMap { previous in selectedCallIndex.map { (call: previous.functionCalls[$0], anchor: CallAnchor(callAt: $0, in: previous)) } }
        reading = .open(reader)
        readRevision = revision
        summarizeModules(of: reader)
        disassembler = TraceDisassembler(reader: reader, processInfo: session.processInfo!, liveNode: node)
        if change == .reopened {
            readerOpenings += 1
        }

        if previous == nil, let spot = navigationHistory?.takeRestoration(for: place) {
            restore(spot)
            return
        }

        let callIndex = previous.flatMap { reader.callIndex(anchoredAt: $0.anchor) } ?? (reader.functionCalls.isEmpty ? nil : 0)
        if callIndex != selectedCallIndex {
            selectedCallIndex = callIndex
        } else if let callIndex, change == .reopened || previous?.call.endIndex != reader.functionCalls[callIndex].endIndex {
            rebuildCFG()
        }
    }

    private func summarizeModules(of reader: ITraceReader) {
        moduleActivityTask?.cancel()
        moduleActivityTask = Task { @MainActor in
            let activity = await Self.moduleActivity(of: reader)
            guard !Task.isCancelled else { return }
            moduleActivity = activity
        }
    }

    @concurrent
    private static func moduleActivity(of reader: ITraceReader) async -> [TraceModuleActivity] {
        reader.moduleActivity()
    }

    private func navigate(_ navigation: CallNavigation, in reader: ITraceReader) -> Bool {
        guard let selectedCallIndex, let target = reader.functionCalls.call(navigation, from: selectedCallIndex) else { return false }
        self.selectedCallIndex = target
        return true
    }

    private func rebuildCFG() {
        cfgTask?.cancel()
        guard let reader = openReader, let callIndex = selectedCallIndex else {
            invocationGraph = nil
            return
        }
        let readerOpening = readerOpenings
        cfgTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(60))
            guard !Task.isCancelled else { return }
            let graph = await InvocationGraph.build(from: reader, opening: readerOpening, callIndex: callIndex)
            guard !Task.isCancelled else { return }
            invocationGraph = graph
            if let pendingNodeKey {
                cfgSelectedNodeKey = pendingNodeKey
                self.pendingNodeKey = nil
            }
        }
    }

    private func progressDescription(_ progress: Engine.TraceOpeningProgress) -> String {
        switch progress {
        case .downloading(let received, let total):
            "Downloading \(formatBytes(received)) of \(formatBytes(total))"
        case .indexing(let scanned, let total):
            "Indexing \(formatBytes(scanned)) of \(formatBytes(total))"
        }
    }

    private func progressFraction(_ progress: Engine.TraceOpeningProgress) -> Double {
        switch progress {
        case .downloading(let done, let total), .indexing(let done, let total):
            Double(done) / Double(max(total, 1))
        }
    }

    private func formatBytes(_ count: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(count), countStyle: .file)
    }

    private func isThreadOrigin(_ origin: LumaCore.ITrace.Origin) -> Bool {
        if case .thread = origin { return true }
        return false
    }

    private func sameHook(_ a: LumaCore.ITrace.Origin, _ b: LumaCore.ITrace.Origin) -> Bool {
        if case .functionCall(let aHook, _) = a, case .functionCall(let bHook, _) = b {
            return aHook == bHook
        }
        return false
    }
}

private struct ComparisonPicker: View {
    let reader: ITraceReader
    let callIndex: Int
    let otherTraces: [LumaCore.ITrace]
    let onPick: (ComparisonTarget) -> Void

    @State private var namesakes: Namesakes?

    nonisolated private static let listedNamesakeLimit = 200

    var body: some View {
        let calls = reader.functionCalls
        VStack(alignment: .leading, spacing: 8) {
            Text("Compare \(calls[callIndex].shortName) with:")
                .font(.headline)
            List {
                Section("Other calls in this trace") {
                    namesakeRows
                }
                if !otherTraces.isEmpty {
                    Section("The same function in another trace") {
                        ForEach(otherTraces) { other in
                            Button(other.displayName) {
                                onPick(.trace(other))
                            }
                        }
                    }
                }
            }
            .frame(minWidth: 340, minHeight: 260)
        }
        .padding(12)
        .task {
            namesakes = await Self.namesakes(of: callIndex, in: reader)
        }
    }

    @ViewBuilder
    private var namesakeRows: some View {
        let calls = reader.functionCalls
        switch namesakes {
        case nil:
            ProgressView()
                .controlSize(.small)
        case .some(let namesakes) where namesakes.positions.isEmpty:
            Text("None")
                .foregroundStyle(.secondary)
        case .some(let namesakes):
            ForEach(namesakes.positions, id: \.self) { position in
                Button {
                    onPick(.call(position))
                } label: {
                    Text("At block \(calls[position].startIndex.formatted()), \(calls.entryCount(ofCallAt: position).formatted()) blocks")
                        .monospacedDigit()
                }
            }
            if namesakes.total > namesakes.positions.count {
                Text("\((namesakes.total - namesakes.positions.count).formatted()) more not listed")
                    .foregroundStyle(.secondary)
            }
        }
    }

    @concurrent
    private static func namesakes(of callIndex: Int, in reader: ITraceReader) async -> Namesakes {
        let found = reader.functionCalls.calls(namedLike: callIndex, limit: listedNamesakeLimit)
        return Namesakes(positions: found.positions, total: found.total)
    }

    private struct Namesakes {
        let positions: [Int]
        let total: Int
    }
}

private enum ComparisonTarget: Identifiable {
    case call(Int)
    case trace(LumaCore.ITrace)

    var id: String {
        switch self {
        case .call(let position): "call-\(position)"
        case .trace(let trace): "trace-\(trace.id)"
        }
    }
}

private struct DiffLoader: View {
    let engine: LumaCore.Engine
    let left: DiffSubject
    let target: ComparisonTarget

    @State private var right: Counterpart = .opening

    private enum Counterpart {
        case opening
        case failed(String)
        case found(DiffSubject)
    }

    var body: some View {
        Group {
            switch right {
            case .opening:
                ProgressView().padding()
            case .failed(let message):
                Text(message).padding()
            case .found(let subject):
                ITraceDiffView(left: left, right: subject)
                    .frame(minWidth: 700, minHeight: 500)
            }
        }
        .task(id: target.id) {
            right = await counterpart()
        }
    }

    private func counterpart() async -> Counterpart {
        switch target {
        case .call(let position):
            return .found(DiffSubject(reader: left.reader, callIndex: position, traceName: left.traceName))
        case .trace(let other):
            do {
                let reader = try await engine.openTrace(other)
                guard !reader.functionCalls.isEmpty else { return .failed("\(other.displayName) holds no blocks.") }
                let name = left.reader.functionCalls[left.callIndex].functionName
                let callIndex = await Self.firstCall(named: name, in: reader) ?? 0
                return .found(DiffSubject(reader: reader, callIndex: callIndex, traceName: other.displayName))
            } catch {
                return .failed("Failed to open: \(error.localizedDescription)")
            }
        }
    }

    @concurrent
    private static func firstCall(named name: String, in reader: ITraceReader) async -> Int? {
        reader.functionCalls.firstCall(named: name)
    }
}

private struct CallBreadcrumb: View {
    let calls: TraceFunctionCalls
    let selectedCallIndex: Int
    let onSelect: (Int) -> Void

    @State private var scrollPosition = ScrollPosition(edge: .trailing)

    var body: some View {
        let path = calls.ancestry(ofCallAt: selectedCallIndex)
        HStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 3) {
                    ForEach(path, id: \.self) { position in
                        if position != path.first {
                            Image(systemName: "chevron.compact.right")
                                .foregroundStyle(.tertiary)
                        }
                        crumb(position)
                    }
                }
                .padding(.horizontal, 10)
            }
            .scrollPosition($scrollPosition)
            .onChange(of: selectedCallIndex) { _, _ in
                scrollPosition.scrollTo(edge: .trailing)
            }

            Text("\(calls.entryCount(ofCallAt: selectedCallIndex).formatted()) blocks, \(calls.ownEntryCount(ofCallAt: selectedCallIndex).formatted()) own")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .fixedSize()
                .padding(.trailing, 10)
        }
        .frame(height: 22)
    }

    private func crumb(_ position: Int) -> some View {
        let isSelected = position == selectedCallIndex
        return Button(calls[position].shortName) {
            onSelect(position)
        }
        .buttonStyle(.plain)
        .font(.system(size: 11, weight: isSelected ? .semibold : .regular, design: .monospaced))
        .foregroundStyle(isSelected ? .primary : .secondary)
        .help(calls[position].functionName)
    }
}

nonisolated private struct InvocationGraph {
    let graph: CFGGraph
    let readerOpening: Int
    let callees: [CFGGraph.NodeKey: CFGCallee]
    let traceMarks: TraceMarks
    let functionEntries: Set<UInt64>
    private let lastVisits: [CFGGraph.NodeKey: Int]

    @concurrent
    static func build(from reader: ITraceReader, opening readerOpening: Int, callIndex: Int) async -> sending InvocationGraph {
        let calls = reader.functionCalls
        var builder = InvocationGraphBuilder(section: callIndex)
        reader.walkInvocation(ofCallAt: callIndex) { step in
            switch step {
            case .block(let entryIndex, let entry):
                builder.visit(entry, at: entryIndex)
            case .callee(let callee):
                builder.visitCallee(callee, in: calls)
            }
        }
        return InvocationGraph(
            graph: builder.graph(),
            readerOpening: readerOpening,
            callees: builder.callees,
            traceMarks: reader.marks(ofCallAt: callIndex),
            functionEntries: builder.firstBlockAddress.map { [$0] } ?? [],
            lastVisits: builder.lastVisits
        )
    }

    func registerInfo(of key: CFGGraph.NodeKey, in reader: ITraceReader) -> NodeRegisterInfo? {
        guard let entryIndex = lastVisits[key] else { return nil }
        let writes = reader.entry(at: entryIndex).registerWrites
        switch reader.registers {
        case .all:
            return NodeRegisterInfo(stateBeforeBlock: reader.registerState(before: entryIndex), writes: writes)
        case .syscalls:
            return NodeRegisterInfo(stateBeforeBlock: RegisterState(values: [:], changed: []), writes: writes)
        }
    }
}

nonisolated private struct InvocationGraphBuilder {
    let section: Int
    private(set) var callees: [CFGGraph.NodeKey: CFGCallee] = [:]
    private(set) var lastVisits: [CFGGraph.NodeKey: Int] = [:]
    private(set) var firstBlockAddress: UInt64?
    private var blocks: [CFGGraph.NodeKey: TraceEntry] = [:]
    private var visitCounts: [CFGGraph.NodeKey: Int] = [:]
    private var calleeKeys: [CallSite: CFGGraph.NodeKey] = [:]
    private var edgeCounts: [Transition: Int] = [:]
    private var entryKey: CFGGraph.NodeKey?
    private var previous: CFGGraph.NodeKey?

    init(section: Int) {
        self.section = section
    }

    mutating func visit(_ entry: TraceEntry, at entryIndex: Int) {
        let key = CFGGraph.nodeKey(address: entry.blockAddress, section: section)
        if blocks[key] == nil {
            blocks[key] = entry
        }
        if firstBlockAddress == nil {
            firstBlockAddress = entry.blockAddress
        }
        visitCounts[key, default: 0] += 1
        lastVisits[key] = entryIndex
        advance(to: key)
    }

    mutating func visitCallee(_ callee: Int, in calls: TraceFunctionCalls) {
        let site = CallSite(caller: previous, calleeNameID: calls.functionNameID(ofCallAt: callee))
        let key = calleeKeys[site] ?? CFGGraph.nodeKey(address: UInt64.max - UInt64(calleeKeys.count), section: section)
        calleeKeys[site] = key
        let tally = callees[key]
        callees[key] = CFGCallee(
            firstCall: tally?.firstCall ?? callee,
            name: calls[callee].functionName,
            invocationCount: (tally?.invocationCount ?? 0) + 1,
            entryCount: (tally?.entryCount ?? 0) + calls.entryCount(ofCallAt: callee)
        )
        advance(to: key)
    }

    func graph() -> CFGGraph {
        var nodes: [CFGGraph.NodeKey: CFGGraph.Node] = [:]
        for (key, entry) in blocks {
            nodes[key] = CFGGraph.Node(
                key: key, address: entry.blockAddress, name: entry.blockName, size: entry.blockSize, visitCount: visitCounts[key]!,
                section: section)
        }
        for (key, callee) in callees {
            nodes[key] = CFGGraph.Node(
                key: key, address: key.address, name: callee.name, size: 0, visitCount: callee.invocationCount, section: section)
        }
        let edges = edgeCounts.map { CFGGraph.Edge(from: $0.key.from, to: $0.key.to, count: $0.value) }
        var graph = CFGGraph(nodes: nodes, edges: edges, entryKey: entryKey!)
        graph.layout()
        return graph
    }

    private mutating func advance(to key: CFGGraph.NodeKey) {
        if let previous {
            edgeCounts[Transition(from: previous, to: key), default: 0] += 1
        } else {
            entryKey = key
        }
        previous = key
    }

    private struct CallSite: Hashable {
        let caller: CFGGraph.NodeKey?
        let calleeNameID: Int
    }

    private struct Transition: Hashable {
        let from: CFGGraph.NodeKey
        let to: CFGGraph.NodeKey
    }
}

extension Engine {
    fileprivate func startChat(aboutInstructionAt address: UInt64?, inTrace traceID: UUID, in sessionID: UUID) async throws -> UUID {
        try await PharoRuntime.shared.startBundledImage(for: self)
        guard let address else { return try await objectChats.start(aboutTrace: traceID, in: sessionID).chat.id }
        return try await objectChats.start(aboutInstructionAt: address, inTrace: traceID, in: sessionID).chat.id
    }
}
