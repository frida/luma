import Frida
import SwiftUI
import LumaCore
#if canImport(AppKit)
    import AppKit
#endif

struct MainWindowView: View {
    @Binding private var document: LumaProject
    private let projectURL: URL
    private let fileURL: URL?

    @State private var engineResult: Result<Engine, any Swift.Error>
    #if canImport(AppKit)
        @State private var documentEdits = DocumentEdits()
    #endif
    @State private var picker = TargetPicker()
    @State private var isShowingHostingBlockedAlert = false

    init(document: Binding<LumaProject>, fileURL: URL? = nil) {
        self._document = document
        self.projectURL = document.wrappedValue.workingProjectURL
        self.fileURL = fileURL
        let result: Result<Engine, any Swift.Error>
        do {
            let engine = try EngineRegistry.shared.engine(
                for: projectURL,
                dataDirectory: LumaAppPaths.shared.dataDirectory,
                gitHubAuth: sharedGitHubAuth()
            )
            result = .success(engine)
        } catch {
            result = .failure(error)
        }
        self._engineResult = State(initialValue: result)
    }

    var body: some View {
        switch engineResult {
        case .success(let engine):
            ProjectContentView(
                engine: engine,
                picker: picker,
                projectURL: projectURL,
                restorationPath: restorationPath,
                projectName: projectName,
                markDocumentEdited: markDocumentEdited,
                noteDocumentRecorded: noteDocumentRecorded,
                isShowingHostingBlockedAlert: $isShowingHostingBlockedAlert
            )
            .offeredFileSaving(engine: engine)
            #if canImport(AppKit)
                .background(DocumentWindowReader(edits: documentEdits))
            #endif
        case .failure(let error):
            VStack(spacing: 12) {
                Text("Failed to open project")
                    .font(.title3)
                Text(error.localizedDescription)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
            }
            .frame(minWidth: 480, minHeight: 240)
        }
    }

    private var restorationPath: String {
        (fileURL ?? projectURL).path
    }

    private var projectName: String {
        fileURL?.deletingPathExtension().lastPathComponent ?? "Untitled"
    }

    private func markDocumentEdited() {
        #if canImport(AppKit)
            documentEdits.markEdited()
        #endif
    }

    private func noteDocumentRecorded() {
        #if canImport(AppKit)
            documentEdits.noteRecorded()
        #endif
    }
}

private struct ProjectContentView: View {
    let engine: Engine
    let picker: TargetPicker
    let projectURL: URL
    let restorationPath: String
    let projectName: String
    let markDocumentEdited: () -> Void
    let noteDocumentRecorded: () -> Void

    @Binding var isShowingHostingBlockedAlert: Bool
    @Environment(\.errorPresenter) private var errorPresenter

    @State private var availableHeight: CGFloat = 800
    @State private var navigationHistory = NavigationHistory<SidebarItemID>()
    @State private var bottomEventStreamDrag: ExtentDrag?
    @State private var rightEventStreamDrag: ExtentDrag?
    @State private var eventStreamDock = EventStreamDock()
    @State private var detailColumnWidth: CGFloat = 800
    @State private var maxSidePanelWidth: CGFloat = Self.sidePanelWidthRange.upperBound
    @State private var sidePanelWidth: CGFloat = 300
    @State private var sidePanelResizingFrom: CGFloat?

    private static let collapsedEventStreamHeight: CGFloat = 32
    private static let minEventStreamHeight: Double = 120
    private static let minEventStreamWidth = EventStreamShape.rightDockMinimumWidth
    private static let defaultEventStreamWidth = EventStreamShape.rightDockMinimumWidth
    private static let minMainContentHeight: CGFloat = 160
    private nonisolated static let minDetailWidth: CGFloat = 480
    private nonisolated static let sidePanelWidthRange: ClosedRange<CGFloat> = 260...520

    var body: some View {
        VStack(spacing: 0) {
            NavigationSplitView {
                SidebarView(engine: engine, selection: selection)
                    .navigationSplitViewColumnWidth(min: 180, ideal: 220, max: 320)
            } detail: {
                detailWithSidePanel
            }
            .sheet(
                item: Binding(
                    get: { picker.context },
                    set: { newValue in
                        Task { @MainActor in
                            picker.context = newValue
                        }
                    }
                ),
                onDismiss: {
                    picker.context = nil
                },
                content: { context in
                    targetPickerSheet(context: context)
                }
            )
            .toolbarRole(.editor)
            .toolbar {
                SidebarNavigationToolbar(navigator: navigator)
                ProjectToolbar(
                    engine: engine,
                    picker: picker,
                    selection: selection,
                    isShowingHostingBlockedAlert: $isShowingHostingBlockedAlert
                )
            }
            #if os(macOS)
                .toolbarBackground(.hidden, for: .windowToolbar)
            #endif
            .onChange(of: isShowingHostingBlockedAlert) {
                guard isShowingHostingBlockedAlert else { return }
                isShowingHostingBlockedAlert = false
                errorPresenter.present(
                    "Only lab owners can host sessions",
                    "You're a member of this lab. Ask an owner to promote you before starting a session.")
            }
            .frame(minHeight: Self.minMainContentHeight, maxHeight: .infinity, alignment: .topLeading)
            .environment(picker)
            .modifier(SidebarNavigationTracking(navigator: navigator))
            .task {
                await EngineRegistry.shared.startIfNeeded(for: projectURL)
                engine.attachInstrumentUIs()
                #if os(macOS)
                    engine.attachLocalNotifier()
                #endif
                if engine.associatedLabID != nil {
                    LumaAppState.shared.sidePanel = .collaboration
                }
                if engine.selectedSidebarItem == nil {
                    engine.selectedSidebarItem = .notebook
                }
            }
            .onChange(of: restorationPath, initial: true) { _, newPath in
                LumaAppState.shared.lastDocumentPath = newPath
                #if os(macOS)
                    eventStreamDock.retitleWindow(projectName)
                #endif
            }
            #if os(macOS)
                .onChange(of: eventStreamPlacement == .window, initial: true) { _, inWindow in
                    if inWindow {
                        LumaAppState.shared.isEventStreamCollapsed = false
                        eventStreamDock.showWindow(of: engine, projectName: projectName)
                    } else {
                        eventStreamDock.closeWindow()
                    }
                }
            #endif
            .onDisappear {
                #if os(macOS)
                    eventStreamDock.closeWindow()
                #endif
                let url = projectURL
                Task { @MainActor in
                    await EngineRegistry.shared.release(workingProjectURL: url)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: ProjectStore.didEditNotification)) { note in
                guard isAboutThisProject(note) else { return }
                markDocumentEdited()
            }
            .onReceive(NotificationCenter.default.publisher(for: ProjectStore.didRecordNotification)) { note in
                guard isAboutThisProject(note) else { return }
                noteDocumentRecorded()
            }
            eventStreamBottomBar
        }
        .frame(
            minWidth: 900,
            idealWidth: 1100,
            maxWidth: .infinity,
            minHeight: 600,
            idealHeight: 680,
            maxHeight: .infinity,
            alignment: .topLeading
        )
        .background {
            GeometryReader { proxy in
                Color.clear
                    .onChange(of: proxy.size.height, initial: true) { _, height in
                        availableHeight = height
                    }
            }
        }
    }

    private var eventStreamPlacement: EventStreamPlacement {
        EventStreamPlacement(
            position: LumaAppState.shared.eventStreamPosition, isCollapsed: LumaAppState.shared.isEventStreamCollapsed)
    }

    private func isAboutThisProject(_ note: Notification) -> Bool {
        note.userInfo?["instanceID"] as? UUID == engine.store.instanceID
    }

    private var navigator: SidebarNavigator {
        SidebarNavigator(history: navigationHistory, engine: engine)
    }

    private var selection: Binding<SidebarItemID?> {
        Binding(
            get: { engine.selectedSidebarItem },
            set: { engine.selectedSidebarItem = $0 }
        )
    }

    private var detailWithSidePanel: some View {
        HStack(spacing: 0) {
            DetailView(engine: engine, selection: selection)
                .frame(maxWidth: .infinity)
                .clipped()

            if let panel = LumaAppState.shared.sidePanel {
                ResizeHandle(axis: .horizontal, onDrag: resizeSidePanel, onEnd: { sidePanelResizingFrom = nil })
                sidePanel(panel)
                    .frame(width: displayedSidePanelWidth)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }

            if eventStreamPlacement == .right {
                ResizeHandle(axis: .horizontal, onDrag: resizeRightEventStream, onEnd: finishResizingRightEventStream)
                EventStreamSlot(pane: eventStreamDock.pane(showing: engine))
                    .frame(width: currentEventStreamWidth)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: {
            detailColumnWidth = $0
            maxSidePanelWidth = Self.maxSidePanelWidth(forDetailWidth: $0)
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            PartnerContactQuestion(storefront: engine.storefront)
        }
        .childSelectionRequests(engine: engine)
        .threadTraceProposals(engine: engine)
        .traceSampleProposals(engine: engine)
        .traceRegisterSampleProposals(engine: engine)
        .tracePatchProposals(engine: engine)
    }

    @ViewBuilder
    private func sidePanel(_ panel: SidePanel) -> some View {
        switch panel {
        case .collaboration:
            CollaborationPanel(engine: engine, selection: selection)
        case .virtualMachines:
            #if canImport(AppKit)
            VirtualMachinePanel(engine: engine)
            #endif
        }
    }

    private var displayedSidePanelWidth: CGFloat {
        min(sidePanelWidth, maxSidePanelWidth)
    }

    private func resizeSidePanel(by translation: CGFloat) {
        let base = sidePanelResizingFrom ?? displayedSidePanelWidth
        sidePanelResizingFrom = base
        sidePanelWidth = min(max(base - translation, Self.sidePanelWidthRange.lowerBound), maxSidePanelWidth)
    }

    private var currentEventStreamWidth: CGFloat {
        let width = rightEventStreamDrag?.extent ?? LumaAppState.shared.eventStreamRightWidth ?? Self.defaultEventStreamWidth
        return CGFloat(min(max(width, Self.minEventStreamWidth), maxEventStreamWidth))
    }

    private var maxEventStreamWidth: Double {
        let sidePanel = LumaAppState.shared.sidePanel == nil ? 0 : displayedSidePanelWidth
        return max(Self.minEventStreamWidth, Double(detailColumnWidth - Self.minDetailWidth - sidePanel))
    }

    private func resizeRightEventStream(by translation: CGFloat) {
        let start = rightEventStreamDrag?.start ?? Double(currentEventStreamWidth)
        let width = min(max(start - Double(translation), Self.minEventStreamWidth), maxEventStreamWidth)
        rightEventStreamDrag = ExtentDrag(start: start, extent: width)
    }

    private func finishResizingRightEventStream() {
        guard let drag = rightEventStreamDrag else { return }
        LumaAppState.shared.eventStreamRightWidth = drag.extent
        rightEventStreamDrag = nil
    }

    private nonisolated static func maxSidePanelWidth(forDetailWidth detailWidth: CGFloat) -> CGFloat {
        let range = sidePanelWidthRange
        return min(max(detailWidth - minDetailWidth, range.lowerBound), range.upperBound)
    }

    private func targetPickerSheet(context: TargetPickerContext) -> some View {
        TargetPickerView(
            engine: engine,
            deviceManager: engine.deviceManager,
            reason: {
                if case .reestablish(_, let reason) = context {
                    reason
                } else {
                    nil
                }
            }(),
            onSpawn: handleSpawn(device:config:options:),
            onAttach: handleAttach(device:proc:options:),
            onArm: handleArm(device:config:regex:options:),
            initialSessionOptions: {
                if case .reestablish(let session, _) = context { session.options } else { SessionOptions() }
            }()
        )
    }

    private func handleSpawn(device: Device, config: SpawnConfig, options: SessionOptions) {
        Task { @MainActor in
            let session = engine.prepareSpawnSession(device: device, config: config, options: options)
            engine.selectedSidebarItem = .session(session.id)
            _ = try? await engine.spawnAndAttach(device: device, session: session)
        }
    }

    private func handleArm(device: Device, config: SpawnConfig, regex: String, options: SessionOptions) {
        Task { @MainActor in
            let session = await engine.armNewSession(
                device: device,
                config: config,
                matchPattern: regex,
                options: options
            )
            engine.selectedSidebarItem = .session(session.id)
        }
    }

    private func handleAttach(device: Device, proc: ProcessDetails, options: SessionOptions) {
        let pickerContext = picker.context

        Task { @MainActor in
            if let existingNode = engine.processNodes.first(where: {
                $0.deviceID == device.id && $0.pid == proc.pid
            }) {
                engine.selectedSidebarItem = .session(engine.sessionID(for: existingNode))
                return
            }

            let reusedFromReestablish: LumaCore.ProcessSession? =
                if case .reestablish(let session, _) = pickerContext { session } else { nil }

            let session = engine.prepareAttachSession(device: device, process: proc, options: options, reusing: reusedFromReestablish)
            engine.selectedSidebarItem = .session(session.id)

            _ = try? await engine.attach(device: device, process: proc, session: session)
        }
    }

    @ViewBuilder
    private var eventStreamBottomBar: some View {
        switch eventStreamPlacement {
        case .collapsed:
            VStack(spacing: 0) {
                Divider()
                CollapsedEventStreamBar(engine: engine)
                    .frame(height: Self.collapsedEventStreamHeight)
            }
            .frame(maxWidth: .infinity)
            .background(eventStreamBackground)
        case .bottom:
            VStack(spacing: 0) {
                ResizeHandle(axis: .vertical, onDrag: resizeBottomEventStream, onEnd: finishResizingBottomEventStream)
                EventStreamSlot(pane: eventStreamDock.pane(showing: engine))
            }
            .frame(maxWidth: .infinity)
            .frame(height: currentEventStreamHeight)
        case .right, .window:
            EmptyView()
        }
    }

    private var eventStreamBackground: Color {
        #if canImport(AppKit)
            Color(nsColor: .windowBackgroundColor)
        #else
            Color(uiColor: .systemBackground)
        #endif
    }

    private var currentEventStreamHeight: CGFloat {
        let height = bottomEventStreamDrag?.extent ?? LumaAppState.shared.eventStreamBottomHeight ?? Self.minEventStreamHeight
        return CGFloat(min(max(height, Self.minEventStreamHeight), maxEventStreamHeight))
    }

    private var maxEventStreamHeight: Double {
        max(Self.minEventStreamHeight, Double(availableHeight - Self.minMainContentHeight))
    }

    private func resizeBottomEventStream(by translation: CGFloat) {
        let start = bottomEventStreamDrag?.start ?? Double(currentEventStreamHeight)
        let height = min(max(start - Double(translation), Self.minEventStreamHeight), maxEventStreamHeight)
        bottomEventStreamDrag = ExtentDrag(start: start, extent: height)
    }

    private func finishResizingBottomEventStream() {
        guard let drag = bottomEventStreamDrag else { return }
        LumaAppState.shared.eventStreamBottomHeight = drag.extent
        bottomEventStreamDrag = nil
    }
}

private struct ExtentDrag {
    let start: Double
    let extent: Double
}

private struct CollapsedEventStreamBar: View {
    let engine: Engine

    @State private var newEvents = 0
    @State private var baseline: Int

    init(engine: Engine) {
        self.engine = engine
        _baseline = State(initialValue: engine.eventLog.totalReceived)
    }

    var body: some View {
        HStack {
            Button {
                LumaAppState.shared.isEventStreamCollapsed = false
            } label: {
                if newEvents > 0 {
                    Label("Show Event Stream (\(newEvents) new)", systemImage: "chevron.up")
                } else {
                    Label("Show Event Stream", systemImage: "chevron.up")
                }
            }
            .buttonStyle(.borderless)
            .font(.footnote)
            .accessibilityIdentifier("eventStream.expand")

            Spacer()
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(newEvents > 0 ? Color.accentColor.opacity(0.12) : Color.clear)
        .onChange(of: engine.eventLog.totalReceived) { _, newVersion in
            newEvents += max(0, newVersion - baseline)
            baseline = newVersion
        }
    }
}

struct ProjectToolbar: ToolbarContent {
    let engine: Engine
    let picker: TargetPicker
    @Binding var selection: SidebarItemID?
    @Binding var isShowingHostingBlockedAlert: Bool

    @State var showingAddInstrumentSheetForProcess: LumaCore.ProcessSession?
    @State private var showingCodeShareSheetForProcess: LumaCore.ProcessSession?
    @State private var pendingCodeShareAfterAddInstrumentDismiss: LumaCore.ProcessSession?
    @State private var isShowingPackageManager = false

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                if engine.canHostNewSessions {
                    picker.context = .newSession
                } else {
                    isShowingHostingBlockedAlert = true
                }
            } label: {
                Label("New Session…", systemImage: "target")
            }
            .keyboardShortcut("n", modifiers: [.command, .option])
            .accessibilityIdentifier("toolbar.newSession")

            let session = selectedProcessSession

            Button {
                showingAddInstrumentSheetForProcess = session
            } label: {
                Label("Add Instrument…", systemImage: "waveform.path.ecg")
            }
            .disabled(session == nil)
            .keyboardShortcut("i", modifiers: [.command, .shift])
            .sheet(
                item: $showingAddInstrumentSheetForProcess,
                onDismiss: {
                    if let session = pendingCodeShareAfterAddInstrumentDismiss {
                        pendingCodeShareAfterAddInstrumentDismiss = nil
                        showingCodeShareSheetForProcess = session
                    }
                }
            ) { session in
                AddInstrumentSheet(
                    session: session,
                    engine: engine,
                    selection: $selection,
                    onInstrumentAdded: { instrument in
                        showAdded(instrument, in: session)
                    },
                    onBrowseCodeShare: {
                        pendingCodeShareAfterAddInstrumentDismiss = session
                    }
                )
            }
            .sheet(item: $showingCodeShareSheetForProcess) { session in
                CodeShareBrowserView(
                    session: session,
                    engine: engine,
                    onInstrumentAdded: { instrument in
                        showingCodeShareSheetForProcess = nil
                        showAdded(instrument, in: session)
                    }
                )
            }

            if let node = selectedProcessNode,
                let session = session,
                session.phase == .awaitingInitialResume
            {
                Button {
                    Task { @MainActor in
                        await engine.resumeSpawnedProcess(node: node)
                    }
                } label: {
                    Label("Resume Process", systemImage: "play.fill")
                }
                .help("Call resume(\(session.lastKnownPID)) on this device.")
                .keyboardShortcut("r", modifiers: [.command])
            }

            Button {
                isShowingPackageManager = true
            } label: {
                Label("Manage Packages…", systemImage: "shippingbox")
            }
            .keyboardShortcut("p", modifiers: [.command, .option])
            .sheet(isPresented: $isShowingPackageManager) {
                VStack(alignment: .leading) {
                    Text("Add Package")
                        .font(.title2)
                        .bold()
                        .padding(.bottom, 8)

                    PackageSearchView(engine: engine, selection: $selection)
                }
                .padding()
            }

            GlobalActionQueueToolbarItem(engine: engine)

            Button {
                LumaAppState.shared.toggleSidePanel(.virtualMachines)
            } label: {
                Label(
                    "Machines",
                    systemImage: LumaAppState.shared.sidePanel == .virtualMachines
                        ? "desktopcomputer.and.arrow.down"
                        : "desktopcomputer"
                )
            }
            .help("Show or hide the virtual machines panel")

            Button {
                LumaAppState.shared.toggleSidePanel(.collaboration)
            } label: {
                Label(
                    "Collaboration",
                    systemImage: LumaAppState.shared.sidePanel == .collaboration
                        ? "person.2.wave.2.fill"
                        : "person.2.wave.2"
                )
                .overlay(alignment: .topTrailing) {
                    ToolbarCountBadge(count: engine.objectChats.unreadTotal)
                }
            }
            .help("Show or hide the collaboration panel")
            .keyboardShortcut("c", modifiers: [.command, .option])
        }
    }

    private func showAdded(_ instrument: LumaCore.InstrumentInstance, in session: LumaCore.ProcessSession) {
        engine.setSidebarExpansion(sessionID: session.id, .expanded)
        selection = .instrument(session.id, instrument.id)
    }

    var selectedProcessSession: LumaCore.ProcessSession? {
        guard let id = selection else { return nil }

        switch id {
        case .notebook, .pharo, .missions, .mission(_), .chat(_), .patterns, .pattern(_), .patternType(_, _), .package(_),
            .customInstrumentDef(_), .customInstrumentFile(_, _):
            return nil

        case .session(let sessionID),
            .repl(let sessionID),
            .files(let sessionID),
            .module(let sessionID, _),
            .moduleSymbols(let sessionID, _, _),
            .swiftTypes(let sessionID, _),
            .swiftType(let sessionID, _, _),
            .thread(let sessionID, _),
            .instrument(let sessionID, _),
            .instrumentComponent(let sessionID, _, _),
            .instrumentChild(let sessionID, _, _),
            .insight(let sessionID, _),
            .itrace(let sessionID, _):
            return engine.session(id: sessionID)
        }
    }

    var selectedProcessNode: LumaCore.ProcessNode? {
        guard let id = selection else { return nil }

        switch id {
        case .notebook, .pharo, .missions, .mission(_), .chat(_), .patterns, .pattern(_), .patternType(_, _), .package(_),
            .customInstrumentDef(_), .customInstrumentFile(_, _):
            return nil
        case .session(let sessionID),
            .repl(let sessionID),
            .files(let sessionID),
            .module(let sessionID, _),
            .moduleSymbols(let sessionID, _, _),
            .swiftTypes(let sessionID, _),
            .swiftType(let sessionID, _, _),
            .thread(let sessionID, _),
            .instrument(let sessionID, _),
            .instrumentComponent(let sessionID, _, _),
            .instrumentChild(let sessionID, _, _),
            .insight(let sessionID, _),
            .itrace(let sessionID, _):
            return engine.node(forSessionID: sessionID)
        }
    }
}

