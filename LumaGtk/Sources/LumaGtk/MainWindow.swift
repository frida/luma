import Adw
import CLuma
import Foundation
import Frida
import GLibObject
import Gdk
import Gtk
import LumaCore
import Observation
import Pango

@MainActor
final class MainWindow: InstrumentUIHost {
    private let app: Gtk.Application
    private weak var application: LumaApplication?
    let window: Adw.ApplicationWindow
    private(set) var document: LumaDocument

    private var engine: Engine?
    private var isClosing = false
    private var isDirty = false
    private var hasUnsnapshottedRecords = false
    private var storeObservers: [NSObjectProtocol] = []
    private var recordsSnapshot: Task<Void, Never>?

    private let sessionsList: ListBox
    private let packagesList: ListBox
    private let packagesSection: Box
    private let customInstrumentsList: ListBox = ListBox()
    private var customInstrumentsHeaderLabel: Label!
    private var customInstrumentDefs: [LumaCore.CustomInstrumentDef] = []
    private var customInstrumentRows: [CustomInstrumentRow] = []
    private var customInstrumentUpdateMarks: [UUID: StoreUpdateMark] = [:]
    private var sessionsHeaderLabel: Label!
    private var packagesHeaderLabel: Label!
    private var sessionsSection: Box!
    private var customInstrumentsSection: Box!
    private var packagesSidebarSection: Box!
    private let notebookListBox: ListBox
    private let notebookRow: ListBoxRow
    private let missionsListBox: ListBox
    private let missionsHeaderRow: ListBoxRow
    private var missionsExpansionChevron: Gtk.Image!
    private var missionsExpansionButton: Button!
    private var sectionExpanders: [LumaCore.SidebarSection: Expander] = [:]
    private var isReconcilingSidebar: Bool = false
    private var pendingSidebarGroupReconciles: [String: Bool] = [:]
    private var sidebarGroupReconcileTask: Task<Void, Never>?
    private var missions: [Mission] = []
    private var missionRowIDs: [UUID] = []
    private var missionSidebarRows: [UUID: ListBoxRow] = [:]
    private var currentMissionsListPane: MissionsListPane?
    private let patternsSection = Box(orientation: .vertical, spacing: 0)
    private let chatsSlot = Box(orientation: .vertical, spacing: 0)
    private var chatsSection: ChatsSidebarSection?
    private var currentChatPane: ChatColumnsPane?
    private var patternSidebar: PatternSidebar?
    private var currentPatternsListPane: PatternsListPane?
    private var currentPatternEditor: PatternEditorPane?
    private var currentMissionDetailPane: MissionDetailPane?
    private let detailContainer: Box
    private let detailTopBar = Box(orientation: .vertical, spacing: 0)
    private var detailToolbar: Box?
    private var partnerContactQuestion: PartnerContactQuestion?
    private lazy var sessionBanner = SessionDetachedBanner(
        actions: SessionDetachedBanner.Actions(
            reattach: { [weak self] in self?.reestablishSession(id: $0.id) },
            disarm: { [weak self] in self?.disarm(sessionID: $0.id) },
            arm: { [weak self] in self?.presentArmDialog(session: $0) },
            resumeGating: { [weak self] in self?.resumeGating(sessionID: $0.id) }
        )
    )
    private let eventStreamPane: EventStreamPane
    private var notebookPane: NotebookPane?
    private var pharoPane: PharoPlaygroundPane?
    private let pharoListBox = ListBox()
    private let pharoRow = ListBoxRow()
    private let desktopNotifier: DesktopNotifier
    private var currentInstrumentDetail: InstrumentDetailPane?
    private var currentCustomInstrumentDefPane: CustomInstrumentDefPane?
    private var currentREPLPane: REPLPane?
    private var currentREPLSessionID: UUID?
    private var currentInsightDetail: InsightDetailView?
    private var currentInsightID: UUID?
    private var currentITraceDetail: ITraceDetailView?
    private var currentITraceID: UUID?
    private var currentModulePane: AnyObject?
    private var moduleOutlines: [String: ModuleOutline] = [:]
    private var pendingModuleOutlines: Set<String> = []
    private var currentThreadPane: ThreadDetailPane?
    private var currentFilesPane: FilesPane?
    private var sessionDetailViews: [UUID: SessionDetailView] = [:]

    private var sessions: [LumaCore.ProcessSession] = []
    private var revealsAddedSessions = false
    private let sidebarViewport = Viewport(hadjustment: nil as Adjustment?, vadjustment: nil)
    private var installedPackages: [LumaCore.InstalledPackage] = []
    private var instrumentsBySession: [UUID: [LumaCore.InstrumentInstance]] = [:]
    private var insightsBySession: [UUID: [LumaCore.AddressInsight]] = [:]
    private var tracesBySession: [UUID: [LumaCore.ITrace]] = [:]
    private var sessionsRowKinds: [SessionsRow] = []
    private var sessionNameLabels: [UUID: Label] = [:]
    private var sessionDeviceLabels: [UUID: Label] = [:]
    private var sessionArmIcons: [UUID: Gtk.Image] = [:]
    private var sessionIndicators: [UUID: SessionRowIndicators] = [:]
    private var sessionChevronImages: [UUID: Gtk.Image] = [:]
    private var instrumentChevronImages: [UUID: Gtk.Image] = [:]
    private var instrumentChildActions: [String: @MainActor () -> Void] = [:]
    private var instrumentWaitingMarks: [UUID: InstrumentWaitingMark] = [:]
    private var instrumentChildKeyByComponent: [InstrumentComponentReference: String] = [:]
    private var groupChildActions: [String: @MainActor (WidgetProtocol) -> Void] = [:]
    private var groupChevronImages: [String: Gtk.Image] = [:]
    private var groupCountLabels: [String: Label] = [:]

    private struct InstrumentComponentReference: Hashable {
        let instrumentID: UUID
        let componentID: UUID
    }
    private var instrumentRowLabels: [UUID: Label] = [:]
    private var instrumentRowIconHosts: [UUID: Box] = [:]
    private var instrumentRowWarningHosts: [UUID: Box] = [:]
    private var instrumentUpdateMarks: [UUID: StoreUpdateMark] = [:]
    private var traceRowIcons: [UUID: Gtk.Image] = [:]
    private var traceRowSummaries: [UUID: TraceRecordingSummaryLabel] = [:]
    private var insightRowLabels: [UUID: Label] = [:]
    private var selection: SidebarSelection = .notebook
    private let navigationHistory = NavigationHistory<SidebarSelection>()
    private var navigationActions: NavigationActions!
    private var addInstrumentButton: Button!
    private var resumeProcessButton: Button!
    private var installPackageButton: Button!
    private var collaborationButton: Button!
    private var machinesButton: Button!
    private var actionQueuePopover: GlobalActionQueuePopover!
    private var collaborationPanel: CollaborationPanel?
    private var virtualMachinePanel: VirtualMachinePanel?
    private let outerPaned: Paned
    private var splitView: Adw.NavigationSplitView!
    private let eventStreamPaned = Paned(orientation: .vertical)
    private let eventStreamSidePaned = Paned(orientation: .horizontal)
    private let eventStreamHost = Box(orientation: .vertical, spacing: 0)
    private var eventStreamWindow: EventStreamWindow?
    private var eventStreamPlacement: EventStreamPlacement?
    private var pendingEventStreamDock: (paned: Paned, extent: Int)?
    private var toastOverlay: ToastOverlay!
    private var offeredFileSaver: OfferedFileSaver?
    private var pendingActionsObservation: LumaCore.StoreObservation?
    private var seenPendingActionIDs: Set<UUID> = []

    private var displayedSidePanel: SidePanel?

    private var isCollaborationPanelVisible: Bool {
        displayedSidePanel == .collaboration
    }

    private enum SidebarSelection: Hashable {
        case notebook
        case pharo
        case session(UUID)
        case module(sessionID: UUID, moduleID: String)
        case moduleSymbols(sessionID: UUID, moduleID: String, category: ModuleSymbolCategory)
        case swiftTypes(sessionID: UUID, moduleID: String)
        case swiftType(sessionID: UUID, moduleID: String, type: SwiftTypeSummary)
        case thread(sessionID: UUID, threadID: UInt)
        case repl(UUID)
        case files(UUID)
        case instrument(sessionID: UUID, instrumentID: UUID)
        case instrumentComponent(sessionID: UUID, instrumentID: UUID, componentID: UUID)
        case insight(sessionID: UUID, insightID: UUID)
        case itrace(sessionID: UUID, traceID: UUID)
        case package(UUID)
        case customInstrumentDef(UUID)
        case customInstrumentFile(UUID, String)
        case missionsList
        case mission(UUID)
        case chat(UUID)
        case patterns(PatternSidebarSelection)

        var moduleLocation: (sessionID: UUID, moduleID: String)? {
            switch self {
            case .module(let sessionID, let moduleID),
                .moduleSymbols(let sessionID, let moduleID, _),
                .swiftTypes(let sessionID, let moduleID),
                .swiftType(let sessionID, let moduleID, _):
                return (sessionID, moduleID)
            default:
                return nil
            }
        }
    }

    private enum CustomInstrumentRow: Equatable {
        case file(defID: UUID, path: String)
    }

    private typealias SidebarGroupChild = (key: String, row: ListBoxRow, onActivate: @MainActor (WidgetProtocol) -> Void)

    private enum SessionsRow: Equatable {
        case session(UUID)
        case moduleGroup(UUID)
        case moduleChild(sessionID: UUID, key: String)
        case threadGroup(UUID)
        case threadChild(sessionID: UUID, key: String)
        case repl(UUID)
        case files(UUID)
        case instrument(sessionID: UUID, instrumentID: UUID)
        case instrumentChild(sessionID: UUID, instrumentID: UUID, key: String)
        case insight(sessionID: UUID, insightID: UUID)
        case itrace(sessionID: UUID, traceID: UUID)

        var sessionID: UUID {
            switch self {
            case .session(let id),
                .moduleGroup(let id),
                .moduleChild(let id, _),
                .threadGroup(let id),
                .threadChild(let id, _),
                .repl(let id),
                .files(let id):
                return id
            case .instrument(let id, _),
                .instrumentChild(let id, _, _),
                .insight(let id, _),
                .itrace(let id, _):
                return id
            }
        }

        var removable: RemovableItem? {
            switch self {
            case .session(let id):
                return .session(id)
            case .instrument(let sessionID, let instrumentID):
                return .instrument(sessionID: sessionID, instrumentID: instrumentID)
            case .insight(let sessionID, let insightID):
                return .insight(sessionID: sessionID, insightID: insightID)
            case .itrace(let sessionID, let traceID):
                return .trace(sessionID: sessionID, traceID: traceID)
            case .moduleGroup, .moduleChild, .threadGroup, .threadChild, .repl, .files, .instrumentChild:
                return nil
            }
        }
    }

    init(app: Gtk.Application, application: LumaApplication, document: LumaDocument) {
        self.app = app
        self.application = application
        self.document = document
        let window = Adw.ApplicationWindow(app: app)
        self.desktopNotifier = DesktopNotifier(app: app, window: window)
        self.window = window
        self.outerPaned = Paned(orientation: .horizontal)
        window.title = MainWindow.makeTitle(for: document, dirty: false)
        let state = LumaState.shared
        window.setDefaultSize(width: state.windowWidth, height: state.windowHeight)
        if state.windowMaximized {
            window.maximize()
        }

        let notebookListBox = ListBox()
        let notebookRow = ListBoxRow()
        let missionsListBox = ListBox()
        let missionsHeaderRow = ListBoxRow()
        let sessionsList = ListBox()
        let packagesList = ListBox()
        let packagesSection = Box(orientation: .vertical, spacing: 0)
        let detailContainer = Box(orientation: .vertical, spacing: 0)
        let eventStreamPane = EventStreamPane()
        self.notebookListBox = notebookListBox
        self.notebookRow = notebookRow
        self.missionsListBox = missionsListBox
        self.missionsHeaderRow = missionsHeaderRow
        self.sessionsList = sessionsList
        self.packagesList = packagesList
        self.packagesSection = packagesSection
        self.detailContainer = detailContainer
        self.eventStreamPane = eventStreamPane

        let header = Adw.HeaderBar()

        // Trailing toolbar group, GNOME HIG-style: symbolic icon buttons
        // pinned to the right, tooltips carry the action names. Ordered
        // left-to-right as new session / add instrument / resume /
        // install / collaboration, followed by the main-menu chevron at
        // the far right. `packEnd` stacks right-to-left so we register
        // them in reverse.
        let primaryMenuButton = MenuButton()
        primaryMenuButton.set(iconName: "open-menu-symbolic")
        primaryMenuButton.tooltipText = "Main menu"
        if let menuModelPtr = application.primaryMenuPtr,
            let menuButtonPtr = primaryMenuButton.menu_button_ptr.map(UnsafeMutableRawPointer.init)
        {
            luma_menu_button_set_menu(menuButtonPtr, menuModelPtr)
        }
        header.packEnd(child: primaryMenuButton)

        let collaborationButton = Button()
        collaborationButton.set(iconName: "system-users-symbolic")
        collaborationButton.tooltipText = "Collaboration"
        header.packEnd(child: collaborationButton)
        self.collaborationButton = collaborationButton

        let machinesButton = Button()
        machinesButton.set(iconName: "computer-symbolic")
        machinesButton.tooltipText = "Machines"
        header.packEnd(child: machinesButton)
        self.machinesButton = machinesButton

        let actionQueuePopover = GlobalActionQueuePopover(parentWindow: window)
        header.packEnd(child: actionQueuePopover.button)
        self.actionQueuePopover = actionQueuePopover

        let installPackageButton = Button()
        installPackageButton.set(iconName: "package-x-generic-symbolic")
        installPackageButton.tooltipText = "Install Package\u{2026}"
        header.packEnd(child: installPackageButton)
        self.installPackageButton = installPackageButton

        let resumeProcessButton = Button()
        resumeProcessButton.set(iconName: "media-playback-start-symbolic")
        resumeProcessButton.tooltipText = "Resume spawned process"
        resumeProcessButton.visible = false
        header.packEnd(child: resumeProcessButton)
        self.resumeProcessButton = resumeProcessButton

        let addInstrumentButton = Button()
        addInstrumentButton.set(iconName: "applications-engineering-symbolic")
        addInstrumentButton.tooltipText = "Add Instrument\u{2026}"
        addInstrumentButton.sensitive = false
        header.packEnd(child: addInstrumentButton)
        self.addInstrumentButton = addInstrumentButton

        let newSessionButton = Button()
        newSessionButton.set(iconName: "find-location-symbolic")
        newSessionButton.tooltipText = "New Session\u{2026}"
        header.packEnd(child: newSessionButton)

        let sidebar = buildSidebar()
        let detail = buildDetailPane()
        let sidebarPage = Adw.NavigationPage(child: sidebar, title: "Luma")
        let contentPage = Adw.NavigationPage(child: detail, title: "Detail")
        let splitView = Adw.NavigationSplitView()
        splitView.set(sidebar: sidebarPage)
        splitView.set(content: contentPage)
        splitView.setMinSidebar(width: 240)
        splitView.setMaxSidebar(width: 400)
        splitView.hexpand = true
        splitView.vexpand = true
        self.splitView = splitView
        header.packStart(child: Self.makeSidebarToggle(for: splitView))
        let navigationButtons = NavigationActions.makeButtons()
        header.packStart(child: navigationButtons.back)
        header.packStart(child: navigationButtons.forward)
        window.add(breakpoint: Self.collapsingBreakpoint(for: splitView))
        window.setSizeRequest(width: Self.minimumWidth, height: Self.minimumHeight)

        outerPaned.position = state.collaborationSashPosition
        outerPaned.resizeStartChild = true
        outerPaned.resizeEndChild = false
        outerPaned.shrinkStartChild = false
        outerPaned.shrinkEndChild = false
        outerPaned.startChild = WidgetRef(splitView)
        outerPaned.hexpand = true
        outerPaned.vexpand = true

        eventStreamSidePaned.resizeStartChild = true
        eventStreamSidePaned.resizeEndChild = false
        eventStreamSidePaned.shrinkStartChild = false
        eventStreamSidePaned.shrinkEndChild = false
        eventStreamSidePaned.startChild = WidgetRef(outerPaned)

        eventStreamPaned.resizeStartChild = true
        eventStreamPaned.resizeEndChild = false
        eventStreamPaned.shrinkStartChild = true
        eventStreamPaned.shrinkEndChild = false
        eventStreamPaned.hexpand = true
        eventStreamPaned.vexpand = true
        eventStreamPaned.startChild = WidgetRef(eventStreamSidePaned)

        eventStreamHost.hexpand = true
        eventStreamHost.vexpand = true
        eventStreamHost.append(child: eventStreamPaned)
        moveEventStream(to: .collapsed)
        followEventStreamDocks()

        eventStreamPane.onCollapsedChanged = { [weak self] collapsed in
            guard let self else { return }
            self.applyEventStreamLayout()
            LumaAppState.shared.isEventStreamCollapsed = collapsed
        }
        eventStreamPane.onPositionChosen = { position in
            LumaAppState.shared.eventStreamPosition = position
        }
        let toastOverlay = ToastOverlay(content: eventStreamHost)
        self.toastOverlay = toastOverlay

        registerInstrumentUIs()

        let toolbarView = Adw.ToolbarView()
        toolbarView.addTopBar(widget: header)
        toolbarView.set(content: toastOverlay.widget)
        window.set(content: toolbarView)

        navigationActions = NavigationActions(
            on: window,
            goBack: { [weak self] in self?.goBack() },
            goForward: { [weak self] in self?.goForward() })

        newSessionButton.onClicked { [weak self] _ in
            MainActor.assumeIsolated {
                self?.requestNewSession()
            }
        }
        addInstrumentButton.onClicked { [weak self] _ in
            MainActor.assumeIsolated {
                self?.openAddInstrumentDialog()
            }
        }
        resumeProcessButton.onClicked { [weak self] _ in
            MainActor.assumeIsolated {
                self?.resumeProcess()
            }
        }
        installPackageButton.onClicked { [weak self, weak installPackageButton] _ in
            MainActor.assumeIsolated {
                guard let button = installPackageButton else { return }
                self?.openPackageSearch(anchor: button)
            }
        }
        collaborationButton.onClicked { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.setCollaborationVisible(!self.isCollaborationPanelVisible)
            }
        }
        machinesButton.onClicked { [weak self] _ in
            MainActor.assumeIsolated {
                self?.toggleVirtualMachines()
            }
        }

        let closeHandler: (Gtk.WindowRef) -> Bool = { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.isClosing else { return false }
                if self.isDirty {
                    self.confirmCloseWithUnsavedChanges()
                } else {
                    self.proceedWithClose(persist: self.hasUnsnapshottedRecords && !self.document.isUntitled)
                }
                return true
            }
        }
        window.onCloseRequest(handler: closeHandler)
    }

    func toggleCollaboration() {
        setCollaborationVisible(!isCollaborationPanelVisible)
    }

    func resumeProcess() {
        guard let engine, let sessionID = currentSessionID(),
              let node = engine.node(forSessionID: sessionID),
              let session = try? engine.store.fetchSession(id: sessionID),
              session.phase == .awaitingInitialResume
        else { return }
        Task { @MainActor in
            await engine.resumeSpawnedProcess(node: node)
        }
    }

    private func updateResumeButtonVisibility() {
        guard let sessionID = currentSessionID(),
            let session = sessions.first(where: { $0.id == sessionID })
        else {
            resumeProcessButton.visible = false
            return
        }
        resumeProcessButton.visible = session.phase == .awaitingInitialResume
    }

    private func setCollaborationVisible(_ visible: Bool) {
        showSidePanel(visible ? .collaboration : nil)
    }

    func toggleVirtualMachines() {
        showSidePanel((displayedSidePanel == .virtualMachines) ? nil : .virtualMachines)
    }

    private func showSidePanel(_ panel: SidePanel?) {
        LumaAppState.shared.sidePanel = panel
        displayedSidePanel = panel

        let active: Widget?
        switch panel {
        case .collaboration: active = collaborationPanel?.widget
        case .virtualMachines: active = virtualMachinePanel?.widget
        case nil: active = nil
        }
        active?.visible = true
        outerPaned.endChild = active.map { WidgetRef($0) }
    }

    func present() {
        PharoModifierWatcher.install(on: window)
        window.present()
        renderDetail()
    }

    func showToast(_ message: String, durationSeconds: Double = 3.0) {
        toastOverlay?.show(message, durationSeconds: durationSeconds)
    }

    private func handleUserNotification(_ notification: LumaCore.UserNotification) {
        let summary: String
        if let message = notification.message, !message.isEmpty {
            summary = "\(notification.title) — \(message)"
        } else {
            summary = notification.title
        }
        let duration: Double = notification.severity == .error ? 8 : 3
        showToast(summary, durationSeconds: duration)
    }

    private func confirmCloseWithUnsavedChanges() {
        UnsavedChangesDialog.present(
            anchor: window,
            message: "Save changes to \(document.displayName) before closing?",
            onSave: { [weak self] in self?.saveThenClose() },
            onDiscard: { [weak self] in self?.proceedWithClose(persist: false) }
        )
    }

    private func saveThenClose() {
        if document.isUntitled {
            application?.presentSaveAsForClose(window: self)
        } else {
            proceedWithClose(persist: true)
        }
    }

    func closeForTermination() {
        proceedWithClose(persist: !isDirty && hasUnsnapshottedRecords, keepingWorkingCopy: isDirty)
    }

    func resumeUnsavedChanges() {
        markDirty()
    }

    func proceedWithClose(persist: Bool, keepingWorkingCopy: Bool = false) {
        guard !isClosing else { return }
        isClosing = true
        for observer in storeObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        recordsSnapshot?.cancel()
        persistWindowState()
        eventStreamWindow?.close()
        application?.beginWindowClose(self, persist: persist, keepingWorkingCopy: keepingWorkingCopy)
    }

    func documentDidSave() {
        isDirty = false
        hasUnsnapshottedRecords = false
        refreshTitle()
        showToast("Saved")
    }

    func documentDidChange() {
        if let updated = application?.documentForWindow(self) {
            self.document = updated
        }
        isDirty = false
        hasUnsnapshottedRecords = false
        refreshTitle()
        showToast("Saved as \(document.displayName).luma")
    }

    private func markDirty() {
        guard !isDirty else { return }
        isDirty = true
        refreshTitle()
    }

    private func refreshTitle() {
        window.title = MainWindow.makeTitle(for: document, dirty: isDirty)
        eventStreamWindow?.setTitle(document.displayName)
    }

    func destroyWindow() {
        window.destroy()
    }

    private static func makeTitle(for document: LumaDocument, dirty: Bool) -> String {
        let prefix = dirty ? "● " : ""
        return "Luma — \(prefix)\(document.displayName)"
    }

    private func handlePendingActionsChange(_ rows: [MissionAction]) {
        let currentIDs = Set(rows.map(\.id))
        let arrivals = rows.filter { action in
            !seenPendingActionIDs.contains(action.id) && engine.map { MissionActionDecision.asksMe(action, engine: $0) } == true
        }
        seenPendingActionIDs = currentIDs
        guard let newest = arrivals.max(by: { $0.requestedAt < $1.requestedAt }) else { return }
        desktopNotifier.notifyActionAwaitingApproval(newest, additionalPending: arrivals.count - 1)
    }

    private func persistWindowState() {
        var width: Int32 = 0
        var height: Int32 = 0
        window.getDefaultSize(width: &width, height: &height)
        let state = LumaState.shared
        state.saveWindowGeometry(
            width: Int(width),
            height: Int(height),
            maximized: window.isMaximized
        )
        state.saveSashes(collaboration: Int(outerPaned.position))
        recordEventStreamExtent()
    }

    private func followEventStreamDocks() {
        for paned in [eventStreamPaned, eventStreamSidePaned] {
            paned.onNotifyMaxPosition { [weak self] _, _ in
                Task { @MainActor in self?.dockPendingEventStream() }
            }
        }
    }

    private func followEventStreamPosition() {
        let position = withObservationTracking {
            LumaAppState.shared.eventStreamPosition
        } onChange: { [weak self] in
            Task { @MainActor in self?.followEventStreamPosition() }
        }
        if position == .window {
            eventStreamPane.setCollapsed(false)
        }
        eventStreamPane.show(position: position)
        applyEventStreamLayout()
    }

    private func applyEventStreamLayout() {
        moveEventStream(
            to: EventStreamPlacement(position: LumaAppState.shared.eventStreamPosition, isCollapsed: eventStreamPane.collapsed))
    }

    private func moveEventStream(to placement: EventStreamPlacement) {
        guard placement != eventStreamPlacement else { return }
        recordEventStreamExtent()
        detachEventStream()
        eventStreamPlacement = placement
        let appState = LumaAppState.shared
        switch placement {
        case .collapsed:
            eventStreamHost.append(child: eventStreamPane.widget)
        case .bottom:
            dockEventStream(in: eventStreamPaned, extent: Self.extent(appState.eventStreamBottomHeight, otherwise: 240))
        case .right:
            dockEventStream(in: eventStreamSidePaned, extent: Self.extent(appState.eventStreamRightWidth, otherwise: Int(EventStreamShape.rightDockMinimumWidth)))
        case .window:
            eventStreamWindow = EventStreamWindow(
                showing: eventStreamPane.widget,
                projectName: document.displayName,
                width: Self.extent(appState.eventStreamWindowWidth, otherwise: 900),
                height: Self.extent(appState.eventStreamWindowHeight, otherwise: 600)
            ) { [weak self] in
                self?.eventStreamWindowClosed()
            }
        }
    }

    private func recordEventStreamExtent() {
        guard pendingEventStreamDock == nil else { return }
        let appState = LumaAppState.shared
        switch eventStreamPlacement {
        case .bottom:
            appState.eventStreamBottomHeight = Double(eventStreamPaned.height - eventStreamPaned.position)
        case .right:
            appState.eventStreamRightWidth = Double(eventStreamSidePaned.width - eventStreamSidePaned.position)
        case .window:
            if let size = eventStreamWindow?.size {
                appState.setEventStreamWindowSize(width: Double(size.width), height: Double(size.height))
            }
        case .collapsed, nil:
            break
        }
    }

    private func detachEventStream() {
        pendingEventStreamDock = nil
        switch eventStreamPlacement {
        case .collapsed:
            eventStreamHost.remove(child: eventStreamPane.widget)
        case .bottom:
            eventStreamPaned.endChild = nil
        case .right:
            eventStreamSidePaned.endChild = nil
        case .window:
            eventStreamWindow?.close()
            eventStreamWindow = nil
        case nil:
            break
        }
    }

    private func dockEventStream(in paned: Paned, extent: Int) {
        paned.endChild = WidgetRef(eventStreamPane.widget)
        pendingEventStreamDock = (paned, extent)
        dockPendingEventStream()
    }

    private func dockPendingEventStream() {
        guard let (paned, extent) = pendingEventStreamDock else { return }
        let length = paned.orientation == .vertical ? paned.height : paned.width
        guard length > 0 else { return }
        pendingEventStreamDock = nil
        paned.position = length - extent
    }

    private static func extent(_ saved: Double?, otherwise fallback: Int) -> Int {
        saved.flatMap { $0 > 0 ? Int($0) : nil } ?? fallback
    }

    private func eventStreamWindowClosed() {
        recordEventStreamExtent()
        eventStreamWindow = nil
        LumaAppState.shared.dockEventStream()
    }

    func attach(engine: Engine) {
        self.engine = engine
        actionQueuePopover.attach(engine: engine)
        observeProjectCommits(storeInstanceID: engine.store.instanceID)
        showPartnerContactQuestion(for: engine.storefront)

        eventStreamPane.setInitialCollapsed(LumaAppState.shared.isEventStreamCollapsed)
        followEventStreamPosition()
        engine.onSessionListChanged = { [weak self] change in self?.handleSessionListChange(change) }
        observeModuleAnalysis()
        observeLoadedPackages()
        observeInstrumentFolders()
        followChildSelectionRequests()
        followThreadTraceProposals()
        followTraceSampleProposals()
        followTraceRegisterSampleProposals()
        followTracePatchProposals()
        observeConnectionActivity()
        offeredFileSaver = OfferedFileSaver(engine: engine, window: window, toasts: toastOverlay)
        engine.onREPLCellSaved = { [weak self] cell in self?.currentREPLPane?.showCell(cell) }
        engine.onNotebookChanged = { [weak self] change in
            guard let self else { return }
            self.notebookPane?.handleNotebookChange(change)
            guard
                case let .added(entry) = change,
                let engine = self.engine,
                let authorID = entry.author?.id,
                !engine.collaboration.isSelf(authorID)
            else { return }
            self.desktopNotifier.notifyEntryAdded(entry, labID: engine.collaboration.labID)
        }
        seenPendingActionIDs = Set(((try? engine.store.fetchAllPendingMissionActions()) ?? []).map(\.id))
        pendingActionsObservation = engine.store.observeAllPendingMissionActions { [weak self] rows in
            Task { @MainActor in
                self?.handlePendingActionsChange(rows)
            }
        }
        engine.onInstalledPackagesChanged = { [weak self] packages in self?.renderPackages(packages) }
        engine.onUserNotification = { [weak self] notification in
            self?.handleUserNotification(notification)
        }
        engine.customInstruments.observers.append { [weak self] in
            self?.renderCustomInstruments()
            self?.refreshInstrumentRowVisuals()
            self?.refreshCustomInstrumentDefPane()
        }
        renderCustomInstruments()
        followKeptFromLab()
        _ = NotificationCenter.default.addObserver(
            forName: .lumaSelectCustomInstrumentDef,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let idStr = note.userInfo?["defID"] as? String,
                let id = UUID(uuidString: idStr)
            else { return }
            Task { @MainActor in
                guard let self else { return }
                self.select(self.selectionForCustomInstrument(defID: id))
            }
        }
        engine.populateSessionList()
        revealsAddedSessions = true
        renderPackages(engine.installedPackages)
        let initialMissions = (try? engine.store.fetchMissions()) ?? []
        renderMissions(initialMissions)
        applyMissionsExpansion()
        applySectionExpansions(engine)
        engine.onMissionsChanged = { [weak self] missions in
            self?.renderMissions(missions)
        }
        installPatternSidebar(engine: engine)
        installChatsSection(engine: engine)
        eventStreamPane.attach(engine: engine)
        eventStreamPane.onNavigateToHook = { [weak self] sessionID, instrumentID, hookID in
            self?.navigateToInstrumentComponent(sessionID: sessionID, instrumentID: instrumentID, componentID: hookID)
        }
        AddressActionMenu.navigator = { [weak self] sessionID, insightID in
            guard let self else { return }
            self.select(.insight(sessionID: sessionID, insightID: insightID))
        }
        AddressActionMenu.errorReporter = { [weak self] message in
            self?.showToast(message)
        }
        PharoObjectChatPage.showSubject = { [weak self] subject in
            self?.showSubject(subject)
        }
        AddressActionMenu.navigateToTarget = { [weak self] target in
            self?.navigate(to: target)
        }
        InsightDetailView.copyFeedback = { [weak self] message in
            self?.showToast(message, durationSeconds: 1.0)
        }
        let panel = CollaborationPanel(
            engine: engine,
            desktopNotifier: desktopNotifier,
            onClose: { [weak self] in
                self?.setCollaborationVisible(false)
            }
        )
        panel.onShow = { [weak self] subject in self?.show(subject) }
        panel.onOpenProjectChat = { [weak self] in
            guard let self, let engine = self.engine else { return }
            self.select(.chat(engine.objectChats.openConversation().id))
        }
        collaborationPanel = panel
        collaborationButton.set(child: panel.toggleContent)

        let machines = VirtualMachinePanel(
            engine: engine,
            onClose: { [weak self] in
                self?.showSidePanel(nil)
            }
        )
        virtualMachinePanel = machines

        showSidePanel(LumaAppState.shared.sidePanel)
        notebookPane = NotebookPane(engine: engine)
        pharoPane = PharoPlaygroundPane(engine: engine)
        if case .notebook = selection {
            renderDetail()
        }
    }

    private func show(_ subject: LabSubject) {
        switch subject.family {
        case .mission:
            select(.mission(subject.id))
        case .pattern:
            select(.patterns(.source(subject.id.uuidString)))
        case .definition:
            select(selectionForCustomInstrument(defID: subject.id))
        case .entry:
            select(.notebook)
        case .session:
            select(.session(subject.id))
        case .instrument:
            engine?.sessionID(holding: subject).map { select(.instrument(sessionID: $0, instrumentID: subject.id)) }
        case .insight:
            engine?.sessionID(holding: subject).map { select(.insight(sessionID: $0, insightID: subject.id)) }
        case .trace:
            engine?.sessionID(holding: subject).map { select(.itrace(sessionID: $0, traceID: subject.id)) }
        case .replCell, .objectChat, .objectChatMessage:
            break
        }
    }

    private func showSubject(_ subject: ObjectChatSubjectPlace) {
        switch subject {
        case .project:
            setCollaborationVisible(true)
        case .instruction(let place):
            showInstruction(place)
        case .object(let origin, _):
            show(origin)
        case .trace(let place):
            select(.itrace(sessionID: place.sessionID, traceID: place.traceID))
        }
    }

    private func showInstruction(_ place: ObjectChatInstructionPlace) {
        guard let engine else { return }
        do {
            let insight = try engine.disassemblyInsight(at: place)
            select(.insight(sessionID: place.sessionID, insightID: insight.id))
            if currentInsightID == insight.id {
                currentInsightDetail?.reveal(place.address!)
            }
        } catch {
            showToast(error.localizedDescription)
        }
    }

    private func show(_ origin: ObjectChat.Origin) {
        switch origin {
        case .snippet:
            select(.pharo)
        case .notebookEntry:
            select(.notebook)
        case .instrumentView(let instanceID, _, let sessionID):
            select(.instrument(sessionID: sessionID, instrumentID: instanceID))
        case .chat(let chatID, _):
            select(.chat(chatID))
        }
    }

    private func showPartnerContactQuestion(for storefront: Storefront) {
        let question = PartnerContactQuestion(storefront: storefront)
        partnerContactQuestion = question
        detailTopBar.prepend(child: question.widget)
    }

    private static let collapsingWidth = 600
    private static let minimumWidth = 540
    private static let minimumHeight = 360

    private static func makeSidebarToggle(for splitView: Adw.NavigationSplitView) -> Button {
        let toggle = Button()
        toggle.set(iconName: "sidebar-show-symbolic")
        toggle.tooltipText = "Toggle Sidebar"
        toggle.visible = false
        toggle.onClicked { [splitView] _ in
            MainActor.assumeIsolated { splitView.showContent = !splitView.showContent }
        }
        splitView.onNotifyCollapsed { [toggle] view, _ in
            MainActor.assumeIsolated { toggle.visible = view.collapsed }
        }
        return toggle
    }

    private static func collapsingBreakpoint(for splitView: Adw.NavigationSplitView) -> Adw.Breakpoint {
        let breakpoint = Adw.Breakpoint(condition: Adw.BreakpointCondition.parse(str: "max-width: \(collapsingWidth)px"))
        breakpoint.addSetter(object: splitView, property: "collapsed", value: GLibObject.Value(true))
        return breakpoint
    }

    private func observeProjectCommits(storeInstanceID: UUID) {
        storeObservers = [
            observe(ProjectStore.didEditNotification, from: storeInstanceID) { $0.markDirty() },
            observe(ProjectStore.didRecordNotification, from: storeInstanceID) { $0.noteRecords() },
        ]
    }

    private func observe(_ name: Notification.Name, from storeInstanceID: UUID, _ handle: @escaping @MainActor (MainWindow) -> Void) -> NSObjectProtocol {
        NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
            guard note.userInfo?["instanceID"] as? UUID == storeInstanceID else { return }
            MainActor.assumeIsolated {
                if let self { handle(self) }
            }
        }
    }

    private func noteRecords() {
        hasUnsnapshottedRecords = true
        guard recordsSnapshot == nil, !document.isUntitled else { return }
        recordsSnapshot = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(30))
            self?.snapshotRecords()
        }
    }

    private func snapshotRecords() {
        recordsSnapshot = nil
        guard !Task.isCancelled, !isDirty, !isClosing else { return }
        application?.snapshotRecords(window: self)
        hasUnsnapshottedRecords = false
    }

    func newSession() {
        requestNewSession()
    }

    private func requestNewSession() {
        guard let engine else { return }
        if engine.canHostNewSessions {
            openTargetPicker()
        } else {
            presentHostingBlockedAlert()
        }
    }

    private func presentHostingBlockedAlert() {
        let dialog = Adw.AlertDialog(
            heading: "Only lab owners can host sessions",
            body: "You're a member of this lab. Ask an owner to promote you before starting a session."
        )
        dialog.addResponse(id: "ok", label: "OK")
        dialog.defaultResponse = "ok"
        dialog.closeResponse = "ok"
        dialog.present(parent: window)
    }

    private func openTargetPicker(reusing existing: LumaCore.ProcessSession? = nil, reason: String? = nil) {
        guard let engine else { return }
        let picker = TargetPicker(
            parent: window,
            engine: engine,
            reason: reason,
            onAttach: { [weak self] device, process, options in
                self?.attach(device: device, process: process, options: options, reusing: existing)
            },
            onSpawn: { [weak self] device, config, options in
                self?.spawn(device: device, config: config, options: options, reusing: existing)
            },
            onArm: { [weak self] device, config, regex, options in
                self?.armForLaunch(device: device, config: config, regex: regex, options: options)
            },
            initialOptions: existing?.options ?? SessionOptions()
        )
        picker.present()
    }

    private func armForLaunch(device: Frida.Device, config: SpawnConfig, regex: String, options: SessionOptions) {
        guard let engine else { return }
        Task { @MainActor in
            let session = await engine.armNewSession(device: device, config: config, matchPattern: regex, options: options)
            self.select(.session(session.id))
        }
    }

    private func spawn(
        device: Frida.Device,
        config: SpawnConfig,
        options: SessionOptions,
        reusing existing: LumaCore.ProcessSession? = nil
    ) {
        guard let engine else { return }
        let session = engine.prepareSpawnSession(device: device, config: config, options: options, reusing: existing)
        select(.session(session.id))
        Task { @MainActor in
            _ = try? await engine.spawnAndAttach(device: device, session: session)
            self.refreshAfterAttach(sessionID: session.id)
        }
    }

    private func attach(
        device: Frida.Device,
        process: ProcessDetails,
        options: SessionOptions,
        reusing existing: LumaCore.ProcessSession? = nil
    ) {
        guard let engine else { return }
        let session = engine.prepareAttachSession(device: device, process: process, options: options, reusing: existing)
        select(.session(session.id))
        Task { @MainActor in
            _ = try? await engine.attach(device: device, process: process, session: session)
            self.refreshAfterAttach(sessionID: session.id)
        }
    }

    private func refreshAfterAttach(sessionID: UUID) {
        Task { @MainActor in
            guard currentREPLSessionID == sessionID, let pane = currentREPLPane else { return }
            pane.focusInput()
        }
    }

    private func buildSidebar() -> ScrolledWindow {
        let column = Box(orientation: .vertical, spacing: 0)
        column.marginTop = 8
        column.marginBottom = 8
        column.hexpand = true
        column.vexpand = true

        column.append(child: buildNotebookSection())
        column.append(child: buildPharoSection())
        column.append(child: buildMissionsSection())
        column.append(child: chatsSlot)
        column.append(child: patternsSection)
        column.append(child: buildSessionsSection())
        column.append(child: buildCustomInstrumentsSection())
        column.append(child: buildPackagesSection())

        let scroll = ScrolledWindow()
        scroll.hexpand = true
        scroll.vexpand = true
        sidebarViewport.set(child: column)
        scroll.set(child: sidebarViewport)
        return scroll
    }

    private func buildNotebookSection() -> Box {
        notebookListBox.selectionMode = .single
        notebookListBox.add(cssClass: "navigation-sidebar")
        notebookListBox.add(cssClass: "luma-flush-sidebar-list")
        notebookListBox.onRowActivated { [weak self] _, _ in
            MainActor.assumeIsolated { self?.select(.notebook) }
        }
        notebookListBox.onRowSelected { [weak self] _, row in
            MainActor.assumeIsolated {
                guard let self, row != nil else { return }
                if case .notebook = self.selection { return }
                self.notebookListBox.unselectAll()
            }
        }

        notebookRow.set(child: SidebarFeatureRow.makeSectionHeading(iconName: "x-office-address-book-symbolic", title: "Notebook"))
        notebookListBox.append(child: notebookRow)
        notebookListBox.select(row: notebookRow)

        let wrapper = Box(orientation: .vertical, spacing: 0)
        wrapper.append(child: notebookListBox)
        return wrapper
    }

    private func buildPharoSection() -> Box {
        pharoListBox.selectionMode = .single
        pharoListBox.add(cssClass: "navigation-sidebar")
        pharoListBox.add(cssClass: "luma-flush-sidebar-list")
        pharoListBox.onRowActivated { [weak self] _, _ in
            MainActor.assumeIsolated { self?.select(.pharo) }
        }
        pharoListBox.onRowSelected { [weak self] _, row in
            MainActor.assumeIsolated {
                guard let self, row != nil else { return }
                if case .pharo = self.selection { return }
                self.pharoListBox.unselectAll()
            }
        }

        pharoRow.set(child: SidebarFeatureRow.makeSectionHeading(iconName: "applications-science-symbolic", title: "Playground"))
        pharoListBox.append(child: pharoRow)

        let wrapper = Box(orientation: .vertical, spacing: 0)
        wrapper.append(child: pharoListBox)
        return wrapper
    }

    private func buildMissionsSection() -> Box {
        missionsListBox.selectionMode = .single
        missionsListBox.add(cssClass: "navigation-sidebar")
        missionsListBox.add(cssClass: "luma-flush-sidebar-list")
        missionsListBox.onRowSelected { [weak self] _, row in
            MainActor.assumeIsolated {
                guard let self, let row else { return }
                self.handleMissionsRowSelected(rowIndex: Int(row.index))
            }
        }
        missionsListBox.onRowActivated { [weak self] _, row in
            MainActor.assumeIsolated {
                self?.handleMissionsRowSelected(rowIndex: Int(row.index))
            }
        }

        installMissionsHeaderRow()
        missionsListBox.append(child: missionsHeaderRow)

        let column = Box(orientation: .vertical, spacing: 0)
        column.append(child: missionsListBox)
        return column
    }

    private func renderMissions(_ snapshot: [Mission]) {
        let visibleMissions = snapshot.filter { $0.providerID != "external" }
        diffMissionSidebarRows(visibleMissions)
        missions = visibleMissions
        missionRowIDs = visibleMissions.map(\.id)

        missionsExpansionButton.visible = !visibleMissions.isEmpty

        currentMissionsListPane?.updateMissions(visibleMissions)

        if case .mission(let id) = selection {
            if let mission = visibleMissions.first(where: { $0.id == id }) {
                currentMissionDetailPane?.updateMission(mission)
                if let idx = missionRowIDs.firstIndex(of: id),
                    let row = missionsListBox.getRowAt(index: idx + 1)
                {
                    missionsListBox.select(row: row)
                }
            } else {
                select(.missionsList)
            }
        }
    }

    private func diffMissionSidebarRows(_ missions: [Mission]) {
        let previousByID = Dictionary(uniqueKeysWithValues: self.missions.map { ($0.id, $0) })
        let nextIDs = Set(missions.map(\.id))

        for id in missionSidebarRows.keys where !nextIDs.contains(id) {
            if let row = missionSidebarRows.removeValue(forKey: id) {
                missionsListBox.remove(child: row)
            }
        }

        let orderChanged = self.missions.map(\.id) != missions.map(\.id)
        if orderChanged {
            rebuildMissionSidebarRows(missions)
            return
        }

        for (index, mission) in missions.enumerated() {
            if let previous = previousByID[mission.id],
                previous.updatedAt == mission.updatedAt,
                missionSidebarRows[mission.id] != nil {
                continue
            }
            if let stale = missionSidebarRows[mission.id] {
                missionsListBox.remove(child: stale)
            }
            let row = makeMissionSidebarRow(mission)
            row.visible = missionsExpansion == .expanded
            missionSidebarRows[mission.id] = row
            missionsListBox.insert(child: row, position: index + 1)
        }
    }

    private func rebuildMissionSidebarRows(_ missions: [Mission]) {
        while let row = missionsListBox.getRowAt(index: 1) {
            missionsListBox.remove(child: row)
        }
        missionSidebarRows.removeAll()
        for mission in missions {
            let row = makeMissionSidebarRow(mission)
            row.visible = missionsExpansion == .expanded
            missionSidebarRows[mission.id] = row
            missionsListBox.append(child: row)
        }
    }

    private func makeMissionsListPane() -> MissionsListPane {
        guard let engine else { fatalError("Engine not attached") }
        let pane = MissionsListPane(
            engine: engine,
            onSelectMission: { [weak self] id in
                self?.select(.mission(id))
            },
            onNewMission: { [weak self] in
                self?.openNewMissionDialog()
            },
            onCopied: { [weak self] message in
                self?.showToast(message, durationSeconds: 1.5)
            }
        )
        pane.updateMissions(missions)
        return pane
    }

    private func makeMissionDetailPane(for mission: Mission) -> MissionDetailPane {
        guard let engine else { fatalError("Engine not attached") }
        return MissionDetailPane(
            engine: engine,
            mission: mission,
            parentWindow: window,
            onCopied: { [weak self] message in
                self?.showToast(message, durationSeconds: 1.5)
            },
            onAddNotebookEntry: { [weak self] entry in
                self?.engine?.addNotebookEntry(entry)
                self?.showToast("Added to notebook")
            }
        )
    }

    private func installMissionsHeaderRow() {
        let box = SidebarFeatureRow.makeSectionHeading(iconName: "applications-engineering-symbolic", title: "Missions")

        let chevron = Gtk.Image(iconName: "pan-down-symbolic")
        chevron.pixelSize = 12
        chevron.add(cssClass: "dim-label")
        missionsExpansionChevron = chevron

        let chevronButton = Button()
        chevronButton.set(child: chevron)
        chevronButton.add(cssClass: "flat")
        chevronButton.add(cssClass: "circular")
        chevronButton.add(cssClass: "luma-sidebar-chevron")
        chevronButton.tooltipText = "Hide missions"
        chevronButton.visible = false
        chevronButton.onClicked { [weak self] _ in
            MainActor.assumeIsolated { self?.toggleMissionsExpansion() }
        }
        missionsExpansionButton = chevronButton
        box.append(child: chevronButton)

        missionsHeaderRow.set(child: box)
    }

    private func makeMissionSidebarRow(_ mission: Mission) -> ListBoxRow {
        let row = ListBoxRow()
        let box = Box(orientation: .horizontal, spacing: 8)
        box.marginStart = 28
        box.marginEnd = 12
        box.marginTop = 4
        box.marginBottom = 4

        let avatarSeed = mission.title?.isEmpty == false ? mission.title! : mission.goalText
        let avatar = Adw.Avatar(size: 18, text: avatarSeed, showInitials: true)
        box.append(child: avatar)

        let column = Box(orientation: .vertical, spacing: 1)
        column.hexpand = true

        let title = Label(str: missionDisplayTitle(mission))
        title.halign = .start
        title.ellipsize = EllipsizeMode.end
        title.maxWidthChars = 26
        title.xalign = 0
        column.append(child: title)

        let subtitle = Label(str: missionSubtitleText(mission))
        subtitle.halign = .start
        subtitle.add(cssClass: "dim-label")
        subtitle.add(cssClass: "caption")
        subtitle.ellipsize = EllipsizeMode.end
        subtitle.maxWidthChars = 26
        subtitle.xalign = 0
        column.append(child: subtitle)

        box.append(child: column)

        let statusIndicator = makeMissionStatusDot(for: mission)
        statusIndicator.valign = .center
        box.append(child: statusIndicator)

        row.set(child: box)
        attachMissionContextMenu(row: row, anchor: box, mission: mission)
        return row
    }

    private func openNewMissionDialog() {
        guard let engine else { return }
        let dialog = NewMissionDialog(
            parent: window,
            engine: engine
        ) { [weak self] mission in
            guard let self else { return }
            self.select(.mission(mission.id))
            self.showToast("Mission started")
        }
        dialog.present()
    }

    private func handleMissionsRowSelected(rowIndex: Int) {
        if rowIndex == 0 {
            select(.missionsList)
        } else {
            select(.mission(missionRowIDs[rowIndex - 1]))
        }
    }

    private func toggleMissionsExpansion() {
        guard let engine else { return }
        engine.setSidebarExpansion(section: .missions, missionsExpansion == .expanded ? .collapsed : .expanded)
        applyMissionsExpansion()
    }

    private func applyMissionsExpansion() {
        let isExpanded = missionsExpansion == .expanded
        missionsExpansionChevron.set(name: isExpanded ? "pan-down-symbolic" : "pan-end-symbolic")
        missionsExpansionButton.tooltipText = isExpanded ? "Hide missions" : "Show missions"
        for index in missionRowIDs.indices {
            missionsListBox.getRowAt(index: index + 1)?.visible = isExpanded
        }
    }

    private var missionsExpansion: SidebarExpansion {
        engine?.sidebarExpansion(of: .missions) ?? .expanded
    }

    private func missionDisplayTitle(_ mission: Mission) -> String {
        if let title = mission.title, !title.isEmpty { return title }
        let trimmed = mission.goalText.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Mission" : firstLine(of: trimmed, max: 40)
    }

    private func missionSubtitleText(_ mission: Mission) -> String {
        switch mission.status {
        case .running: return "Running…"
        case .awaitingApproval: return "Awaiting approval"
        case .paused: return "Paused"
        case .completed: return "Completed · \(RelativeTime.string(from: mission.updatedAt))"
        case .failed: return "Failed"
        case .cancelled: return "Canceled"
        case .drafting: return "Drafting"
        }
    }

    private func makeMissionStatusDot(for mission: Mission) -> Label {
        let color = MissionPalette.color(for: mission.status)
        let label = Label(str: "")
        label.useMarkup = true
        label.setMarkup(str: "<span foreground=\"\(color.hex)\">●</span>")
        label.tooltipText = MissionPalette.label(for: mission.status)
        return label
    }

    private func attachMissionContextMenu(
        row: ListBoxRow,
        anchor: Widget,
        mission: Mission
    ) {
        let click = GestureClick()
        click.set(button: 3)
        click.onPressed { [weak self, anchor] _, _, x, y in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.presentMissionContextMenu(anchor: anchor, x: x, y: y, mission: mission)
            }
        }
        row.add(controller: click)
    }

    private func firstLine(of text: String, max: Int) -> String {
        let firstLine = text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: true)
            .first.map(String.init) ?? text
        if firstLine.count <= max { return firstLine }
        return String(firstLine.prefix(max - 1)) + "…"
    }

    private func presentMissionContextMenu(
        anchor: Widget,
        x: Double,
        y: Double,
        mission: Mission
    ) {
        var sections: [[ContextMenu.Item]] = []
        if mission.status.isLive {
            let canStop = engine?.canStop(mission) ?? false
            sections.append([
                .init(
                    "Stop Mission",
                    detail: canStop ? nil : "Only the member who started this mission, or a lab owner, can stop it",
                    enabled: canStop
                ) { [weak self] in
                    self?.engine?.cancelMission(missionID: mission.id)
                }
            ])
        }
        sections.append([
            deleteMissionItem(mission)
        ])
        ContextMenu.present(sections, at: anchor, x: x, y: y)
    }

    private func deleteMissionItem(_ mission: Mission) -> ContextMenu.Item {
        let canDelete = engine?.canDelete(missionID: mission.id) ?? false
        return ContextMenu.Item(
            "Delete Mission",
            detail: canDelete ? nil : "Only the member who started this mission, or a lab owner, can delete it",
            destructive: true,
            enabled: canDelete
        ) { [weak self] in
            self?.confirmDeleteMission(mission)
        }
    }

    private func confirmDeleteMission(_ mission: Mission) {
        let title = mission.title?.isEmpty == false ? mission.title! : "this mission"
        confirmDestructive(
            message: "Delete \(title)?",
            detail: "This removes the mission and its history from the project.",
            destructiveLabel: "Delete"
        ) { [weak self] in
            self?.engine?.deleteMission(missionID: mission.id)
            self?.showToast("Mission deleted")
        }
    }

    private func installChatsSection(engine: Engine) {
        let section = ChatsSidebarSection(engine: engine)
        section.onSelect = { [weak self] chatID in
            self?.select(.chat(chatID))
        }
        chatsSlot.append(child: section.listBox)
        chatsSection = section
    }

    private func installPatternSidebar(engine: Engine) {
        let sidebar = PatternSidebar(engine: engine, window: window)
        sidebar.onSelect = { [weak self] pattern in
            self?.select(.patterns(pattern))
        }
        sidebar.onError = { [weak self] message in
            self?.showToast(message)
        }
        patternsSection.append(child: sidebar.widget)
        patternSidebar = sidebar
    }

    private func makePatternsListPane() -> PatternsListPane {
        guard let engine else { fatalError("Engine not attached") }
        return PatternsListPane(
            engine: engine,
            window: window,
            onSelect: { [weak self] id in
                self?.select(.patterns(.source(id)))
            },
            onError: { [weak self] message in
                self?.showToast(message)
            }
        )
    }

    private func patternEditor(sourceID: String, focusedType: String?) -> Widget {
        guard let engine, let source = engine.patterns.source(withID: sourceID) else {
            return MainWindow.makeEmptyState(
                icon: "view-grid-symbolic",
                title: "Pattern unavailable",
                subtitle: "This pattern is no longer in the library."
            )
        }
        let pane: PatternEditorPane
        if let existing = currentPatternEditor, existing.sourceID == sourceID {
            pane = existing
            if pane.widget.parent != nil {
                pane.widget.unparent()
            }
        } else {
            pane = PatternEditorPane(engine: engine, source: source) { [weak self] message in
                self?.showToast(message)
            }
            pane.onCaretInType = { [weak self] typeName in
                self?.select(.patterns(typeName.map { .type(sourceID: sourceID, name: $0) } ?? .source(sourceID)))
            }
            currentPatternEditor = pane
        }
        pane.show(focusedType: focusedType)
        return pane.widget
    }

    private func buildSessionsSection() -> Box {
        sessionsList.selectionMode = .multiple
        sessionsList.add(cssClass: "navigation-sidebar")
        sessionsList.add(cssClass: "luma-tight-sidebar")
        sessionsList.add(cssClass: "sidebar-sessions")
        sessionsList.onRowSelected { [weak self] _, row in
            MainActor.assumeIsolated {
                guard let self, let row else { return }
                guard !self.isReconcilingSidebar else { return }
                let index = Int(row.index)
                guard index >= 0, index < self.sessionsRowKinds.count else { return }
                switch self.sessionsRowKinds[index] {
                case .session(let id):
                    self.select(.session(id))
                case .moduleGroup, .threadGroup:
                    break
                case .moduleChild(let sid, let key):
                    self.activateGroupChild(sessionID: sid, group: .modules, key: key)
                case .threadChild(let sid, let key):
                    self.activateGroupChild(sessionID: sid, group: .threads, key: key)
                case .repl(let id):
                    self.select(.repl(id))
                case .files(let id):
                    self.select(.files(id))
                case .instrument(let sid, let iid):
                    self.select(.instrument(sessionID: sid, instrumentID: iid))
                case .instrumentChild(let sid, let iid, let key):
                    self.activateInstrumentChild(sessionID: sid, instrumentID: iid, key: key)
                case .insight(let sid, let iid):
                    self.select(.insight(sessionID: sid, insightID: iid))
                case .itrace(let sid, let tid):
                    self.select(.itrace(sessionID: sid, traceID: tid))
                }
            }
        }
        sessionsList.onRowActivated { [weak self] _, row in
            MainActor.assumeIsolated {
                guard let self else { return }
                let index = Int(row.index)
                guard index >= 0, index < self.sessionsRowKinds.count else { return }
                switch self.sessionsRowKinds[index] {
                case .moduleChild(let sid, let key) where self.isBrowseChildKey(key):
                    self.activateGroupChild(sessionID: sid, group: .modules, key: key)
                case .threadChild(let sid, let key) where key == "browse":
                    self.activateGroupChild(sessionID: sid, group: .threads, key: key)
                case .instrumentChild(let sid, let iid, let key) where key.hasPrefix("browse"):
                    self.activateInstrumentChild(sessionID: sid, instrumentID: iid, key: key)
                default:
                    break
                }
            }
        }

        let keys = EventControllerKey()
        keys.onKeyPressed { [weak self] _, keyval, _, _ in
            MainActor.assumeIsolated {
                guard let self, Int32(keyval) == Gdk.keyDelete, !self.selectedSessionsRows.isEmpty else { return false }
                self.confirmRemovalOfSelectedSessionsRows()
                return true
            }
        }
        sessionsList.add(controller: keys)

        let headerLabel = Label(str: "Sessions (0)")
        headerLabel.halign = .start
        headerLabel.add(cssClass: "caption-heading")
        headerLabel.add(cssClass: "dim-label")
        sessionsHeaderLabel = headerLabel

        let expander = makeSectionExpander(.sessions, headerLabel: headerLabel, child: sessionsList)

        let column = Box(orientation: .vertical, spacing: 0)
        column.marginTop = 12
        column.append(child: expander)
        column.visible = false
        sessionsSection = column
        return column
    }

    private func buildCustomInstrumentsSection() -> Box {
        customInstrumentsList.selectionMode = .single
        customInstrumentsList.add(cssClass: "navigation-sidebar")
        customInstrumentsList.add(cssClass: "luma-tight-sidebar")
        customInstrumentsList.onRowSelected { [weak self] _, row in
            MainActor.assumeIsolated {
                guard let self, let row else { return }
                let index = Int(row.index)
                guard index >= 0, index < self.customInstrumentRows.count else { return }
                if case .file(let defID, let path) = self.customInstrumentRows[index] {
                    self.select(.customInstrumentFile(defID, path))
                }
            }
        }

        let headerLabel = Label(str: "Custom Instruments (0)")
        headerLabel.halign = .start
        headerLabel.add(cssClass: "caption-heading")
        headerLabel.add(cssClass: "dim-label")
        customInstrumentsHeaderLabel = headerLabel

        let expander = makeSectionExpander(.customInstruments, headerLabel: headerLabel, child: customInstrumentsList)

        let column = Box(orientation: .vertical, spacing: 0)
        column.marginTop = 12
        column.append(child: expander)
        column.visible = false
        customInstrumentsSection = column
        return column
    }

    private func renderCustomInstruments() {
        guard let engine else { return }
        let defs = engine.customInstruments.defs
        customInstrumentDefs = defs

        while let child = customInstrumentsList.firstChild {
            customInstrumentsList.remove(child: child)
        }
        customInstrumentUpdateMarks.removeAll()

        var rows: [CustomInstrumentRow] = []
        for def in defs {
            let auxiliaryFiles = CustomInstrumentFile.sortedByPath(
                engine.customInstruments.files(forDefID: def.id).filter { $0.path != def.entrypoint },
                entrypoint: def.entrypoint
            )
            let expansion = engine.sidebarExpansion(forCustomInstrumentDefID: def.id)
            let isExpanded = auxiliaryFiles.isEmpty || expansion == .expanded
            customInstrumentsList.append(child: makeCustomInstrumentDefRow(
                def: def,
                hasAuxiliaryFiles: !auxiliaryFiles.isEmpty,
                isExpanded: isExpanded
            ))
            rows.append(.file(defID: def.id, path: def.entrypoint))

            if isExpanded {
                for file in auxiliaryFiles {
                    customInstrumentsList.append(child: makeCustomInstrumentFileRow(def: def, file: file))
                    rows.append(.file(defID: def.id, path: file.path))
                }
            }
        }
        customInstrumentRows = rows
        customInstrumentsHeaderLabel?.label = "Custom Instruments (\(defs.count))"
        customInstrumentsSection?.visible = !defs.isEmpty

        invalidateStaleCustomInstrumentSelection(defs: defs, engine: engine)
    }

    private func invalidateStaleCustomInstrumentSelection(
        defs: [LumaCore.CustomInstrumentDef],
        engine: Engine
    ) {
        switch selection {
        case .customInstrumentDef(let id):
            if !defs.contains(where: { $0.id == id }) {
                select(.notebook)
                notebookListBox.select(row: notebookRow)
            }
        case .customInstrumentFile(let id, let path):
            if !defs.contains(where: { $0.id == id }) {
                select(.notebook)
                notebookListBox.select(row: notebookRow)
            } else if engine.customInstruments.file(defID: id, path: path) == nil {
                select(.customInstrumentDef(id))
            }
        default:
            break
        }
    }

    private func followKeptFromLab() {
        guard let engine else { return }
        withObservationTracking {
            _ = engine.subjectsKeptFromLab
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.renderCustomInstruments()
                self?.followKeptFromLab()
            }
        }
    }

    private func makeCustomInstrumentDefRow(
        def: LumaCore.CustomInstrumentDef,
        hasAuxiliaryFiles: Bool,
        isExpanded: Bool
    ) -> ListBoxRow {
        let row = ListBoxRow()
        let box = Box(orientation: .horizontal, spacing: 0)
        box.marginStart = MainWindow.sidebarRowLeadingPad
        box.marginEnd = 12
        box.marginTop = 4
        box.marginBottom = 4

        let chevronWidget: Widget
        if hasAuxiliaryFiles {
            chevronWidget = makeCustomInstrumentChevron(isExpanded: isExpanded) { [weak self] in
                self?.toggleCustomInstrumentExpansion(defID: def.id)
            }
        } else {
            chevronWidget = makeChevronSpacer()
        }
        chevronWidget.marginEnd = MainWindow.sidebarChevronToIconSpacing
        box.append(child: chevronWidget)

        let iconHost = MainWindow.makeParentIconHost()
        iconHost.marginEnd = MainWindow.sidebarIconToLabelSpacing
        let icon = InstrumentIconView.makeImage(for: def.icon, pixelSize: 16)
        MainWindow.centerInIconHost(icon)
        iconHost.append(child: icon)
        box.append(child: iconHost)

        let label = Label(str: def.name)
        label.halign = .start
        box.append(child: label)
        if let kept = MainWindow.keptFromLab(.definition, def.id.uuidString, in: engine!) {
            let keptMark = MainWindow.makeKeptFromLabMark(reason: engine!.keptFromLabReason(kept))
            keptMark.marginStart = MainWindow.sidebarIconToLabelSpacing
            box.append(child: keptMark)
        }
        let updateMark = StoreUpdateMark(storefront: engine!.storefront, defID: def.id)
        updateMark.widget.marginStart = MainWindow.sidebarIconToLabelSpacing
        box.append(child: updateMark.widget)
        customInstrumentUpdateMarks[def.id] = updateMark
        let trailingSpace = Box(orientation: .horizontal, spacing: 0)
        trailingSpace.hexpand = true
        box.append(child: trailingSpace)
        if let drift = engine?.instrumentFolderDrifts[def.id] {
            box.append(child: makeFolderDriftButton(def: def, drift: drift))
        }
        row.set(child: box)
        attachCustomInstrumentContextMenu(row: row, anchor: box, def: def)
        return row
    }

    static func keptFromLab(_ family: LabSubject.Family, _ id: String, in engine: Engine) -> LabSubject? {
        guard engine.collaboration.isCollaborative else { return nil }
        return engine.subjectsKeptFromLab.first { $0.family == family && $0.id.uuidString == id }
    }

    static func makeKeptFromLabMark(reason: String) -> Label {
        let mark = Label(str: "Not in the lab")
        mark.add(cssClass: "caption")
        mark.add(cssClass: "dim-label")
        mark.tooltipText = reason
        return mark
    }

    private func makeFolderDriftButton(def: LumaCore.CustomInstrumentDef, drift: InstrumentFolderDrift) -> Button {
        let button = Button()
        button.add(cssClass: "flat")
        button.add(cssClass: "warning")
        button.valign = .center
        switch drift {
        case .folderChanged:
            button.set(iconName: "document-revert-symbolic")
            button.tooltipText = "Changed on disk \u{2014} reload"
            button.onClicked { [weak self] _ in
                MainActor.assumeIsolated { self?.reloadCustomInstrumentFromFolder(def: def) }
            }
        case .diverged:
            button.set(iconName: "dialog-warning-symbolic")
            button.tooltipText = "Changed both here and on disk"
            button.onClicked { [weak self] clicked in
                MainActor.assumeIsolated {
                    self?.presentFolderDivergenceMenu(anchor: clicked, def: def)
                }
            }
        }
        return button
    }

    private func presentFolderDivergenceMenu(anchor: ButtonRef, def: LumaCore.CustomInstrumentDef) {
        ContextMenu.present([
            [
                .init("Reload from Folder, Discarding Edits Made Here") { [weak self] in
                    self?.reloadCustomInstrumentFromFolder(def: def)
                },
                .init("Write to Folder, Discarding Changes on Disk") { [weak self] in
                    self?.writeCustomInstrumentToFolder(def: def)
                },
            ]
        ], at: anchor, x: 0, y: 0)
    }

    private func makeChevronSpacer() -> Widget {
        let spacer = Box(orientation: .horizontal, spacing: 0)
        spacer.setSizeRequest(width: MainWindow.sidebarChevronColumnWidth, height: -1)
        return spacer
    }

    private func toggleCustomInstrumentExpansion(defID: UUID) {
        guard let engine else { return }
        let current = engine.sidebarExpansion(forCustomInstrumentDefID: defID)
        let next: SidebarExpansion = current == .expanded ? .collapsed : .expanded
        engine.setSidebarExpansion(customInstrumentDefID: defID, next)
        Task { @MainActor [weak self] in
            self?.renderCustomInstruments()
        }
    }

    private func makeCustomInstrumentChevron(isExpanded: Bool, onToggle: @escaping () -> Void) -> Widget {
        let chevronImage = Gtk.Image(iconName: isExpanded ? "pan-down-symbolic" : "pan-end-symbolic")
        chevronImage.pixelSize = 12
        chevronImage.add(cssClass: "dim-label")
        let button = Button()
        button.set(child: chevronImage)
        button.add(cssClass: "flat")
        button.add(cssClass: "luma-sidebar-chevron")
        button.valign = .center
        button.onClicked { _ in
            MainActor.assumeIsolated { onToggle() }
        }
        return button
    }

    private func makeCustomInstrumentFileRow(
        def: LumaCore.CustomInstrumentDef,
        file: LumaCore.CustomInstrumentFile
    ) -> ListBoxRow {
        let row = ListBoxRow()
        let (box, iconHost) = MainWindow.makeChildRowBox()
        let icon = Gtk.Image(iconName: file.patternKind?.iconName ?? "text-x-generic-symbolic")
        icon.pixelSize = 16
        MainWindow.centerInIconHost(icon)
        iconHost.append(child: icon)
        let label = Label(str: file.path)
        label.halign = .start
        label.hexpand = true
        if file.path == def.entrypoint {
            label.add(cssClass: "heading")
        }
        box.append(child: label)
        row.set(child: box)
        attachCustomInstrumentFileContextMenu(row: row, anchor: box, def: def, file: file)
        return row
    }

    private func refreshInstrumentRowVisuals() {
        guard let engine else { return }
        for (id, label) in instrumentRowLabels {
            guard let instrument = instrument(withID: id) else { continue }
            let descriptor = engine.descriptor(for: instrument)
            label.label = descriptor.displayName
            if let host = instrumentRowIconHosts[id] {
                replaceIconHostContents(host, with: descriptor.icon)
            }
            if let host = instrumentRowWarningHosts[id] {
                populateStatusWarning(host: host, status: instrumentRuntimeStatus(for: instrument))
            }
        }
    }

    private func populateStatusWarning(host: Box, status: InstrumentStatus?) {
        while let child = host.firstChild {
            host.remove(child: child)
        }
        guard let status else { return }
        host.append(child: InstrumentStatusPopover.makeIndicator(status: status))
    }

    private func replaceIconHostContents(_ host: Box, with icon: InstrumentIcon) {
        while let child = host.firstChild {
            host.remove(child: child)
        }
        host.append(child: InstrumentIconView.makeImage(for: icon, pixelSize: 16))
    }

    private func refreshCustomInstrumentDefPane() {
        guard let pane = currentCustomInstrumentDefPane,
            let engine,
            let updated = engine.customInstruments.def(withId: pane.def.id),
            let file = engine.customInstruments.file(defID: pane.def.id, path: pane.file.path)
                ?? engine.customInstruments.files(forDefID: pane.def.id).first
        else { return }
        pane.refresh(def: updated, file: file)
    }

    private func customInstrumentPaneWidget(defID: UUID, path: String?) -> Widget {
        guard let engine, let def = engine.customInstruments.def(withId: defID) else {
            return MainWindow.makeEmptyState(
                icon: "applications-utilities-symbolic",
                title: "Custom instrument unavailable",
                subtitle: "This custom instrument is no longer in the project."
            )
        }
        let resolvedPath = path ?? def.entrypoint
        guard let file = engine.customInstruments.file(defID: defID, path: resolvedPath)
            ?? engine.customInstruments.files(forDefID: defID).first
        else {
            return MainWindow.makeEmptyState(
                icon: "text-x-generic-symbolic",
                title: "File unavailable",
                subtitle: "This file no longer exists in the instrument."
            )
        }
        let pane: CustomInstrumentDefPane
        if let existing = currentCustomInstrumentDefPane, existing.def.id == defID {
            existing.refresh(def: def, file: file)
            pane = existing
        } else {
            pane = CustomInstrumentDefPane(
                engine: engine,
                def: def,
                file: file
            )
            pane.onRevertNavigation = { [weak self] revertedPath in
                self?.select(.customInstrumentFile(defID, revertedPath))
            }
            pane.onPresentMenu = { [weak self] button in
                guard let self, let def = self.engine?.customInstruments.def(withId: defID) else { return }
                self.presentCustomInstrumentContextMenu(anchor: button, x: 0, y: Double(button.height), def: def)
            }
            currentCustomInstrumentDefPane = pane
        }
        if pane.widget.parent != nil {
            pane.widget.unparent()
        }
        return pane.widget
    }

    private func instrument(withID id: UUID) -> LumaCore.InstrumentInstance? {
        for instruments in instrumentsBySession.values {
            if let match = instruments.first(where: { $0.id == id }) {
                return match
            }
        }
        return nil
    }

    private func attachCustomInstrumentContextMenu(
        row: ListBoxRow,
        anchor: Widget,
        def: LumaCore.CustomInstrumentDef
    ) {
        let click = GestureClick()
        click.set(button: 3)
        click.onPressed { [weak self, anchor] _, _, x, y in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.presentCustomInstrumentContextMenu(anchor: anchor, x: x, y: y, def: def)
            }
        }
        row.add(controller: click)
        let longPress = GestureLongPress()
        longPress.onPressed { [weak self, anchor] _, x, y in
            MainActor.assumeIsolated {
                self?.presentCustomInstrumentContextMenu(anchor: anchor, x: x, y: y, def: def)
            }
        }
        row.add(controller: longPress)
        let keys = EventControllerKey()
        keys.onKeyPressed { [weak self, anchor] _, keyval, _, state in
            MainActor.assumeIsolated {
                let key = Int32(keyval)
                guard key == Gdk.keyMenu || (key == Gdk.keyF10 && state.contains(.shiftMask)) else { return false }
                self?.presentCustomInstrumentContextMenu(anchor: anchor, x: 0, y: Double(anchor.height), def: def)
                return true
            }
        }
        row.add(controller: keys)
    }

    private func presentCustomInstrumentContextMenu(
        anchor: Widget,
        x: Double,
        y: Double,
        def: LumaCore.CustomInstrumentDef
    ) {
        ContextMenu.present([
            [
                .init("Rename & Icon\u{2026}") { [weak self] in self?.presentCustomInstrumentRenameDialog(def: def) },
                .init("Compatibility\u{2026}") { [weak self] in self?.presentCustomInstrumentCompatibilityDialog(def: def) },
                .init("Settings\u{2026}") { [weak self] in self?.presentCustomInstrumentSettingsDialog(def: def) },
                .init("Widgets\u{2026}") { [weak self] in self?.presentCustomInstrumentWidgetsDialog(def: def, page: .widgets) },
                .init("Layout\u{2026}") { [weak self] in self?.presentCustomInstrumentWidgetsDialog(def: def, page: .layout) },
                .init("Packages\u{2026}") { [weak self] in self?.presentCustomInstrumentPackagesDialog(def: def) },
            ],
            [
                .init("Add File\u{2026}") { [weak self] in self?.presentAddCustomInstrumentFileDialog(def: def) },
                .init("Rename Entrypoint File\u{2026}") { [weak self] in
                    guard let self else { return }
                    self.presentRenameEntrypointFileDialog(def: def)
                },
            ],
            customInstrumentFolderMenuItems(def: def) + MainWindow.addToLabMenuItems(.definition, def.id.uuidString, engine: engine!),
            [.init("Delete Custom Instrument", destructive: true) { [weak self] in
                self?.confirmDeleteCustomInstrument(def: def)
            }],
        ], at: anchor, x: x, y: y)
    }

    private func customInstrumentFolderMenuItems(def: LumaCore.CustomInstrumentDef) -> [ContextMenu.Item] {
        let export = ContextMenu.Item("Export to Folder\u{2026}") { [weak self] in self?.presentExportToFolderDialog(def: def) }
        guard let engine, engine.instrumentFolderLinks[def.id] != nil else { return [export] }
        let reload = ContextMenu.Item("Reload from Folder") { [weak self] in self?.reloadCustomInstrumentFromFolder(def: def) }
        let write = ContextMenu.Item("Write to Folder") { [weak self] in self?.writeCustomInstrumentToFolder(def: def) }
        let unlink = ContextMenu.Item("Unlink Folder") { [weak self] in self?.engine?.unlinkInstrumentFolder(defID: def.id) }
        let publish = ContextMenu.Item("Publish to Store\u{2026}") { [weak self] in self?.presentStorePublishDialog(def: def) }
        let folderItems = engine.instrumentFolderDrifts[def.id] == .diverged ? [reload, write, unlink, export] : [reload, unlink, export]
        return folderItems + [publish]
    }

    static func addToLabMenuItems(_ family: LabSubject.Family, _ id: String, engine: Engine) -> [ContextMenu.Item] {
        guard let subject = keptFromLab(family, id, in: engine) else { return [] }
        return [.init("Add to Lab") { engine.addToLab(subject) }]
    }

    private func reloadCustomInstrumentFromFolder(def: LumaCore.CustomInstrumentDef) {
        do {
            try engine?.reloadCustomInstrumentFromFolder(defID: def.id)
        } catch {
            presentCustomInstrumentError(message: error.localizedDescription)
        }
    }

    private func writeCustomInstrumentToFolder(def: LumaCore.CustomInstrumentDef) {
        do {
            try engine?.writeCustomInstrumentToFolder(defID: def.id)
        } catch {
            presentCustomInstrumentError(message: error.localizedDescription)
        }
    }

    private func presentStorePublishDialog(def: LumaCore.CustomInstrumentDef) {
        guard let engine else { return }
        StorePublishDialog(storefront: engine.storefront, def: def).present(over: window)
    }

    private func attachCustomInstrumentFileContextMenu(
        row: ListBoxRow,
        anchor: Widget,
        def: LumaCore.CustomInstrumentDef,
        file: LumaCore.CustomInstrumentFile
    ) {
        let click = GestureClick()
        click.set(button: 3)
        click.onPressed { [weak self, anchor] _, _, x, y in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.presentCustomInstrumentFileContextMenu(anchor: anchor, x: x, y: y, def: def, file: file)
            }
        }
        row.add(controller: click)
    }

    private func presentCustomInstrumentFileContextMenu(
        anchor: Widget,
        x: Double,
        y: Double,
        def: LumaCore.CustomInstrumentDef,
        file: LumaCore.CustomInstrumentFile
    ) {
        let isEntrypoint = file.path == def.entrypoint
        var editItems: [ContextMenu.Item] = []
        if !isEntrypoint && file.patternKind == nil {
            editItems.append(
                .init("Set as Entrypoint") { [weak self] in self?.setCustomInstrumentEntrypoint(defID: def.id, path: file.path) }
            )
        }
        editItems.append(
            .init("Rename\u{2026}") { [weak self] in
                self?.presentRenameCustomInstrumentFileDialog(def: def, file: file, heading: "Rename File")
            }
        )
        var sections = [editItems]
        if !isEntrypoint {
            sections.append([
                .init("Delete", destructive: true) { [weak self] in
                    self?.confirmDeleteCustomInstrumentFile(def: def, file: file)
                }
            ])
        }
        ContextMenu.present(sections, at: anchor, x: x, y: y)
    }

    private func presentAddCustomInstrumentFileDialog(def: LumaCore.CustomInstrumentDef) {
        guard let engine else { return }
        CustomInstrumentFileDialogs.presentAdd(engine: engine, def: def, parent: window) { [weak self] newPath in
            self?.select(.customInstrumentFile(def.id, newPath))
        }
    }

    private func presentRenameCustomInstrumentFileDialog(
        def: LumaCore.CustomInstrumentDef,
        file: LumaCore.CustomInstrumentFile,
        heading: String
    ) {
        guard let engine else { return }
        CustomInstrumentFileDialogs.presentRename(engine: engine, def: def, file: file, heading: heading, parent: window) { [weak self] newPath in
            if self?.selection == .customInstrumentFile(def.id, file.path) {
                self?.select(.customInstrumentFile(def.id, newPath))
            }
        }
    }

    private func selectionForCustomInstrument(defID: UUID) -> SidebarSelection {
        if let entrypoint = engine?.customInstruments.def(withId: defID)?.entrypoint {
            return .customInstrumentFile(defID, entrypoint)
        }
        return .customInstrumentDef(defID)
    }

    private func presentRenameEntrypointFileDialog(def: LumaCore.CustomInstrumentDef) {
        guard let engine,
            let file = engine.customInstruments.file(defID: def.id, path: def.entrypoint)
        else { return }
        presentRenameCustomInstrumentFileDialog(def: def, file: file, heading: "Rename Entrypoint File")
    }

    private func setCustomInstrumentEntrypoint(defID: UUID, path: String) {
        guard let engine else { return }
        Task { @MainActor in
            do {
                _ = try engine.setCustomInstrumentEntrypoint(defID: defID, path: path)
            } catch {
                self.presentCustomInstrumentError(message: error.localizedDescription)
            }
        }
    }

    private func confirmDeleteCustomInstrumentFile(
        def: LumaCore.CustomInstrumentDef,
        file: LumaCore.CustomInstrumentFile
    ) {
        confirmDestructive(
            message: "Delete \"\(file.path)\"?",
            detail: "Removes this file from the instrument.",
            destructiveLabel: "Delete"
        ) { [weak self] in
            guard let self, let engine = self.engine else { return }
            let defID = def.id
            let path = file.path
            let entrypoint = def.entrypoint
            Task { @MainActor in
                do {
                    try engine.deleteCustomInstrumentFile(defID: defID, path: path)
                    if self.selection == .customInstrumentFile(defID, path) {
                        self.select(.customInstrumentFile(defID, entrypoint))
                    }
                } catch {
                    self.presentCustomInstrumentError(message: error.localizedDescription)
                }
            }
        }
    }

    private func presentExportToFolderDialog(def: LumaCore.CustomInstrumentDef) {
        guard let parentPtr = window.window_ptr.map(UnsafeMutableRawPointer.init) else { return }
        let context = InstrumentFolderExportContext(window: self, def: def)
        let opaque = Unmanaged.passRetained(context).toOpaque()
        let initialName = InstrumentFolderExportContext.suggestedFilename(for: def.name)
        "Export to Folder".withCString { title in
            initialName.withCString { initial in
                luma_file_dialog_save(parentPtr, title, initial, instrumentFolderExportPathThunk, opaque)
            }
        }
    }

    fileprivate func handleInstrumentFolderExport(def: LumaCore.CustomInstrumentDef, path: String) {
        guard let engine else { return }
        let folderURL = URL(fileURLWithPath: path)
        do {
            try engine.exportCustomInstrument(defID: def.id, to: folderURL)
        } catch {
            presentExportError(message: error.localizedDescription)
        }
    }

    private func presentCustomInstrumentError(message: String) {
        let dialog = Adw.AlertDialog(heading: "Custom instrument error", body: message)
        dialog.addResponse(id: "ok", label: "OK")
        dialog.setDefault(response: "ok")
        dialog.setClose(response: "ok")
        dialog.present(parent: window)
    }

    private func presentExportError(message: String) {
        let dialog = Adw.AlertDialog(heading: "Export failed", body: message)
        dialog.addResponse(id: "ok", label: "OK")
        dialog.setDefault(response: "ok")
        dialog.setClose(response: "ok")
        dialog.present(parent: window)
    }

    private func confirmDeleteCustomInstrument(def: LumaCore.CustomInstrumentDef) {
        confirmDestructive(
            message: "Delete \"\(def.name)\"?",
            detail: "This removes the custom instrument from the project and from any sessions where it is loaded.",
            destructiveLabel: "Delete"
        ) { [weak self] in
            guard let engine = self?.engine else { return }
            Task { @MainActor in
                await engine.deleteCustomInstrument(def.id)
            }
        }
    }

    private func presentCustomInstrumentSettingsDialog(def: LumaCore.CustomInstrumentDef) {
        guard let engine else { return }
        CustomInstrumentSettingsDialog(engine: engine, def: def).present(parent: window)
    }

    private func presentCustomInstrumentWidgetsDialog(def: LumaCore.CustomInstrumentDef, page: CustomInstrumentWidgetsDialog.Page) {
        guard let engine else { return }
        CustomInstrumentWidgetsDialog(engine: engine, def: def, page: page).present(parent: window)
    }

    private func presentCustomInstrumentPackagesDialog(def: LumaCore.CustomInstrumentDef) {
        guard let engine else { return }
        CustomInstrumentPackagesDialog(engine: engine, def: def).present(parent: window)
    }

    private func presentCustomInstrumentRenameDialog(def: LumaCore.CustomInstrumentDef) {
        guard let engine else { return }
        CustomInstrumentRenameDialog(engine: engine, def: def, parentWindow: window).present()
    }

    private func presentCustomInstrumentCompatibilityDialog(def: LumaCore.CustomInstrumentDef) {
        guard let engine else { return }
        CustomInstrumentCompatibilityDialog(engine: engine, def: def).present(parent: window)
    }

    private func buildPackagesSection() -> Box {
        packagesList.selectionMode = .single
        packagesList.add(cssClass: "navigation-sidebar")
        packagesList.onRowSelected { [weak self] _, row in
            MainActor.assumeIsolated {
                guard let self, let row else { return }
                let index = Int(row.index)
                guard index >= 0, index < self.installedPackages.count else { return }
                self.select(.package(self.installedPackages[index].id))
            }
        }

        let headerLabel = Label(str: "Packages (0)")
        headerLabel.halign = .start
        headerLabel.add(cssClass: "caption-heading")
        headerLabel.add(cssClass: "dim-label")
        packagesHeaderLabel = headerLabel

        let expander = makeSectionExpander(.packages, headerLabel: headerLabel, child: packagesList)

        packagesSection.marginTop = 12
        packagesSection.append(child: expander)
        packagesSection.visible = false
        packagesSidebarSection = packagesSection
        return packagesSection
    }

    private func makeSectionExpander(_ section: LumaCore.SidebarSection, headerLabel: Label, child: ListBox) -> Expander {
        let expander = Expander(label: "")
        expander.set(labelWidget: headerLabel)
        expander.set(child: child)
        expander.expanded = true
        expander.marginStart = 4
        expander.marginEnd = 4
        expander.onNotifyExpanded { [weak self] expander, _ in
            MainActor.assumeIsolated {
                self?.engine?.setSidebarExpansion(section: section, expander.expanded ? .expanded : .collapsed)
            }
        }
        sectionExpanders[section] = expander
        return expander
    }

    private func applySectionExpansions(_ engine: Engine) {
        for (section, expander) in sectionExpanders {
            expander.expanded = engine.sidebarExpansion(of: section) == .expanded
        }
    }

    private func buildDetailPane() -> Adw.ToolbarView {
        detailContainer.hexpand = true
        detailContainer.vexpand = true

        let scroll = ScrolledWindow()
        scroll.hexpand = true
        scroll.vexpand = true
        scroll.set(child: detailContainer)

        detailTopBar.append(child: sessionBanner.widget)

        let toolbarView = Adw.ToolbarView()
        toolbarView.topBarStyle = .raised
        toolbarView.addTopBar(widget: detailTopBar)
        toolbarView.set(content: WidgetRef(scroll))
        return toolbarView
    }

    private func renderDetail() {
        if case .repl(let id) = selection {
            if currentREPLSessionID != id {
                currentREPLPane = nil
                currentREPLSessionID = nil
            }
        } else {
            currentREPLPane = nil
            currentREPLSessionID = nil
        }
        if let iid = activeInstrumentID(in: selection) {
            if currentInstrumentDetail?.instrumentID != iid {
                currentInstrumentDetail = nil
            }
        } else {
            currentInstrumentDetail = nil
        }
        if case .insight(_, let iid) = selection {
            if currentInsightID != iid {
                currentInsightDetail = nil
                currentInsightID = nil
            }
        } else {
            currentInsightDetail = nil
            currentInsightID = nil
        }
        if case .itrace(_, let tid) = selection {
            if currentITraceID != tid {
                currentITraceDetail = nil
                currentITraceID = nil
            }
        } else {
            currentITraceDetail = nil
            currentITraceID = nil
        }
        if selection.moduleLocation == nil {
            currentModulePane = nil
        }
        if case .files(let id) = selection {
            if currentFilesPane?.sessionID != id {
                currentFilesPane = nil
            }
        } else {
            currentFilesPane = nil
        }
        if case .thread = selection {} else {
            currentThreadPane = nil
        }
        switch selection {
        case .customInstrumentDef(let defID), .customInstrumentFile(let defID, _):
            if currentCustomInstrumentDefPane?.def.id != defID {
                currentCustomInstrumentDefPane?.flushDraftIfNeeded()
                currentCustomInstrumentDefPane = nil
            }
        default:
            currentCustomInstrumentDefPane?.flushDraftIfNeeded()
            currentCustomInstrumentDefPane = nil
        }
        if case .mission(let id) = selection {
            if currentMissionDetailPane?.missionID != id {
                currentMissionDetailPane?.stop()
                currentMissionDetailPane = nil
            }
        } else {
            currentMissionDetailPane?.stop()
            currentMissionDetailPane = nil
        }
        if case .missionsList = selection {
        } else {
            currentMissionsListPane = nil
        }
        if case .patterns(.library) = selection {} else {
            currentPatternsListPane = nil
        }
        if case .patterns(let pattern) = selection, pattern.sourceID == currentPatternEditor?.sourceID {
        } else {
            currentPatternEditor?.flushDraftIfNeeded()
            currentPatternEditor = nil
        }
        let widget: Widget
        switch selection {
        case .notebook:
            if let pane = notebookPane {
                widget = pane.widget
            } else {
                widget = makePlaceholder(
                    title: "Notebook",
                    subtitle: "Pinned events and notes will appear here."
                )
            }
        case .pharo:
            if let pane = pharoPane {
                widget = pane.widget
            } else {
                widget = makePlaceholder(
                    title: "Pharo",
                    subtitle: "A Smalltalk playground will appear here."
                )
            }
        case .session(let id):
            if let session = sessions.first(where: { $0.id == id }) {
                widget = makeSessionDetail(session: session)
            } else {
                widget = MainWindow.makeEmptyState(
                    icon: "computer-symbolic",
                    title: "Session unavailable",
                    subtitle: "This session is no longer in the store."
                )
            }
        case .module(let sid, let moduleID):
            widget = makeModuleDetail(sessionID: sid, moduleID: moduleID) { engine, module in
                let pane = ModuleOverviewPane(engine: engine, sessionID: sid, module: module) { [weak self] target in
                    guard let self else { return }
                    self.select(self.moduleSelection(for: target, sessionID: sid, moduleID: moduleID))
                }
                return (pane, pane.widget)
            }
        case .moduleSymbols(let sid, let moduleID, let category):
            widget = makeModuleDetail(sessionID: sid, moduleID: moduleID) { engine, module in
                let pane = ModuleSymbolsPane(engine: engine, sessionID: sid, module: module, category: category)
                return (pane, pane.widget)
            }
        case .swiftTypes(let sid, let moduleID):
            widget = makeModuleDetail(sessionID: sid, moduleID: moduleID) { engine, module in
                let pane = SwiftTypesPane(engine: engine, sessionID: sid, module: module) { [weak self] type in
                    self?.select(.swiftType(sessionID: sid, moduleID: moduleID, type: type))
                }
                return (pane, pane.widget)
            }
        case .swiftType(let sid, let moduleID, let type):
            widget = makeModuleDetail(sessionID: sid, moduleID: moduleID) { engine, module in
                let pane = SwiftTypePane(engine: engine, sessionID: sid, module: module, type: type)
                return (pane, pane.widget)
            }
        case .thread(let sid, let threadID):
            if let engine, let thread = sessionThreads(sid).first(where: { $0.id == threadID }) {
                let pane = ThreadDetailPane(engine: engine, sessionID: sid, thread: thread)
                currentThreadPane = pane
                widget = pane.widget
            } else {
                widget = MainWindow.makeEmptyState(
                    icon: "cpu-symbolic",
                    title: "Thread unavailable",
                    subtitle: "This thread is no longer running."
                )
            }
        case .files(let id):
            if sessions.contains(where: { $0.id == id }), let engine {
                let pane = currentFilesPane ?? FilesPane(engine: engine, sessionID: id, window: window) { [weak self] message in
                    self?.showToast(message)
                }
                currentFilesPane = pane
                widget = pane.widget
            } else {
                widget = MainWindow.makeEmptyState(
                    icon: "folder-symbolic",
                    title: "Files unavailable",
                    subtitle: "The owning session is no longer in the store."
                )
            }
        case .repl(let id):
            if let session = sessions.first(where: { $0.id == id }), let engine {
                widget = makeREPLDetail(session: session, engine: engine)
            } else {
                widget = MainWindow.makeEmptyState(
                    icon: "utilities-terminal-symbolic",
                    title: "REPL unavailable",
                    subtitle: "The owning session is no longer in the store."
                )
            }
        case .insight(let sid, let iid):
            let cached = insightsBySession[sid]?.first { $0.id == iid }
            let insight = cached ?? (try? engine?.store.fetchInsights(sessionID: sid))?.first { $0.id == iid }
            let session = sessions.first(where: { $0.id == sid })
            if let insight, let engine, let session {
                let detail: InsightDetailView
                if let existing = currentInsightDetail, currentInsightID == iid {
                    existing.applySessionState()
                    detail = existing
                } else {
                    detail = InsightDetailView(engine: engine, session: session, insight: insight)
                    currentInsightDetail = detail
                    currentInsightID = iid
                }
                widget = detail.widget
            } else {
                widget = MainWindow.makeEmptyState(
                    icon: "text-x-generic-symbolic",
                    title: "Insight not found",
                    subtitle: "This insight is no longer in the store."
                )
            }
        case .itrace(let sid, let tid):
            let cached = tracesBySession[sid]
            let allTraces = cached ?? (try? engine?.store.fetchITraces(sessionID: sid)) ?? []
            if let trace = allTraces.first(where: { $0.id == tid }), let engine {
                let detail: ITraceDetailView
                if let existing = currentITraceDetail, currentITraceID == tid {
                    detail = existing
                } else {
                    let others = allTraces.filter { $0.id != tid }
                    detail = ITraceDetailView(
                        trace: trace,
                        otherTraces: others,
                        engine: engine,
                        sessionID: sid
                    )
                    detail.onOpenChat = { [weak self] chatID in
                        self?.select(.chat(chatID))
                    }
                    let place = SidebarSelection.itrace(sessionID: sid, traceID: tid)
                    detail.onJump = { [weak self] in
                        guard let self else { return }
                        self.noteCurrentSpot()
                        self.navigationHistory.willJump(within: place)
                        self.refreshNavigationActions()
                    }
                    if let spot = navigationHistory.takeRestoration(for: place) {
                        detail.restore(spot)
                    }
                    currentITraceDetail = detail
                    currentITraceID = tid
                }
                widget = detail.widget
            } else {
                widget = MainWindow.makeEmptyState(
                    icon: "system-run-symbolic",
                    title: "Trace unavailable",
                    subtitle: "This ITrace is no longer in the store."
                )
            }
        case .instrument(let sid, let iid),
            .instrumentComponent(let sid, let iid, _):
            if let session = sessions.first(where: { $0.id == sid }),
                let instrument = (instrumentsBySession[sid] ?? []).first(where: { $0.id == iid })
            {
                widget = makeInstrumentDetail(session: session, instrument: instrument)
            } else {
                widget = MainWindow.makeEmptyState(
                    icon: "applications-development-symbolic",
                    title: "Instrument unavailable",
                    subtitle: "This instrument is no longer in the store."
                )
            }
        case .customInstrumentDef(let defID):
            widget = customInstrumentPaneWidget(defID: defID, path: nil)
        case .customInstrumentFile(let defID, let path):
            widget = customInstrumentPaneWidget(defID: defID, path: path)
        case .package(let id):
            if let package = installedPackages.first(where: { $0.id == id }), let engine {
                let pane = PackageDetailPane(engine: engine, package: package)
                pane.onChanged = { [weak self] in
                    self?.refreshPackages()
                    self?.showToast("Updated \(package.name)")
                }
                widget = pane.widget
            } else {
                widget = MainWindow.makeEmptyState(
                    icon: "package-x-generic-symbolic",
                    title: "Package unavailable",
                    subtitle: "This package is no longer installed."
                )
            }
        case .chat(let chatID):
            if let engine {
                let pane = currentChatPane?.chatID == chatID ? currentChatPane! : ChatColumnsPane(engine: engine, chatID: chatID)
                currentChatPane = pane
                widget = pane.widget
            } else {
                widget = Box(orientation: .vertical, spacing: 0)
            }
        case .missionsList:
            let pane = currentMissionsListPane ?? makeMissionsListPane()
            pane.refreshExternalMCP()
            currentMissionsListPane = pane
            widget = pane.widget
        case .mission(let id):
            if let mission = missions.first(where: { $0.id == id }) ?? (try? engine?.store.fetchMission(id: id)).flatMap({ $0 }) {
                let pane: MissionDetailPane
                if let existing = currentMissionDetailPane, existing.missionID == id {
                    pane = existing
                    pane.updateMission(mission)
                } else {
                    pane = makeMissionDetailPane(for: mission)
                    pane.start()
                    currentMissionDetailPane = pane
                }
                widget = pane.widget
            } else {
                widget = MainWindow.makeEmptyState(
                    icon: "applications-engineering-symbolic",
                    title: "Mission unavailable",
                    subtitle: "This mission is no longer in the project."
                )
            }
        case .patterns(.library):
            let pane = currentPatternsListPane ?? makePatternsListPane()
            currentPatternsListPane = pane
            widget = pane.widget
        case .patterns(.source(let id)):
            widget = patternEditor(sourceID: id, focusedType: nil)
        case .patterns(.type(let id, let name)):
            widget = patternEditor(sourceID: id, focusedType: name)
        }
        replaceDetail(with: wrapWithCollabHeader(widget))
        show(detailToolbar: paneToolbar())
        refreshSessionBanner()
        addInstrumentButton.sensitive = currentSessionID() != nil
        if case .insight = selection {
            currentInsightDetail?.requestFocus()
        }
    }

    private func wrapWithCollabHeader<T: WidgetProtocol>(_ widget: T) -> Box {
        let column = Box(orientation: .vertical, spacing: 0)
        column.hexpand = true
        column.vexpand = true

        widget.hexpand = true
        widget.vexpand = true
        column.append(child: widget)
        return column
    }

    private func paneToolbar() -> Box? {
        switch selection {
        case .files:
            return currentFilesPane?.toolbar
        case .patterns(.library):
            return currentPatternsListPane?.toolbar
        default:
            return nil
        }
    }

    private func show(detailToolbar toolbar: Box?) {
        if let detailToolbar {
            detailTopBar.remove(child: detailToolbar)
        }
        if let toolbar {
            detailTopBar.append(child: toolbar)
        }
        detailToolbar = toolbar
    }

    private func refreshSessionBanner() {
        let session = currentSessionID().flatMap { id in sessions.first { $0.id == id } }
        sessionBanner.update(for: session, engine: engine)
    }

    private func currentSessionID() -> UUID? {
        switch selection {
        case .session(let id), .repl(let id), .files(let id):
            return id
        case .module(let id, _),
            .moduleSymbols(let id, _, _),
            .swiftTypes(let id, _),
            .swiftType(let id, _, _),
            .thread(let id, _),
            .instrument(let id, _),
            .instrumentComponent(let id, _, _),
            .insight(let id, _),
            .itrace(let id, _):
            return id
        default:
            return nil
        }
    }

    private func makeModuleDetail(
        sessionID: UUID,
        moduleID: String,
        build: (Engine, LumaCore.ProcessModule) -> (pane: AnyObject, widget: Widget)
    ) -> Widget {
        guard let engine, let module = sessionModules(sessionID).first(where: { $0.id == moduleID }) else {
            return MainWindow.makeEmptyState(
                icon: "package-x-generic-symbolic",
                title: "Module unavailable",
                subtitle: "This module is no longer loaded."
            )
        }
        let (pane, widget) = build(engine, module)
        currentModulePane = pane
        return widget
    }

    private func moduleSelection(
        for target: ModuleOverviewPane.Target,
        sessionID: UUID,
        moduleID: String
    ) -> SidebarSelection {
        switch target {
        case .symbols(let category):
            return .moduleSymbols(sessionID: sessionID, moduleID: moduleID, category: category)
        case .swiftTypes:
            return .swiftTypes(sessionID: sessionID, moduleID: moduleID)
        }
    }

    private func makeInstrumentDetail(
        session: LumaCore.ProcessSession,
        instrument: LumaCore.InstrumentInstance
    ) -> Widget {
        guard let engine else {
            return MainWindow.makeEmptyState(
                icon: "applications-development-symbolic",
                title: "Instrument unavailable",
                subtitle: "Engine is not attached."
            )
        }
        if let existing = currentInstrumentDetail, existing.instrumentID == instrument.id {
            existing.applySessionState()
            if existing.widget.parent != nil {
                existing.widget.unparent()
            }
            return existing.widget
        }
        let sessionID = session.id
        let instrumentID = instrument.id
        let pane = InstrumentDetailPane(
            engine: engine,
            instrument: instrument,
            host: self,
            onComponentAdded: { [weak self] componentID in
                self?.navigateToInstrumentComponent(sessionID: sessionID, instrumentID: instrumentID, componentID: componentID)
            }
        )
        currentInstrumentDetail = pane
        return pane.widget
    }

    private func toggleInstrument(_ instrument: LumaCore.InstrumentInstance) {
        guard let engine else { return }
        let newState: LumaCore.InstrumentState = instrument.state == .enabled ? .disabled : .enabled
        Task { @MainActor in
            await engine.setInstrumentState(instrument, state: newState)
            self.renderDetail()
        }
    }

    private func deleteInstrument(_ instrument: LumaCore.InstrumentInstance) {
        guard let engine else { return }
        let title = engine.descriptor(for: instrument).displayName
        Task { @MainActor in
            await engine.removeInstrument(instrument)
            if case .instrument(_, let id) = self.selection, id == instrument.id {
                self.select(.session(instrument.sessionID))
            } else {
                self.renderDetail()
            }
            self.showToast("Removed \(title)")
        }
    }

    private func makeSessionDetail(session: LumaCore.ProcessSession) -> Box {
        let column = Box(orientation: .vertical, spacing: 0)
        column.hexpand = true
        column.vexpand = true

        guard let engine else {
            let subtitle = "\(session.deviceName) · pid \(session.lastKnownPID)"
            column.append(child: makePlaceholder(title: session.processName, subtitle: subtitle))
            return column
        }

        let detail: SessionDetailView
        if let cached = sessionDetailViews[session.id] {
            detail = cached
            if detail.widget.parent != nil {
                detail.widget.unparent()
            }
        } else {
            detail = SessionDetailView(engine: engine, session: session)
            sessionDetailViews[session.id] = detail
        }
        detail.applySessionState()
        column.append(child: detail.widget)
        return column
    }

    private func makeREPLDetail(session: LumaCore.ProcessSession, engine: Engine) -> Box {
        let column = Box(orientation: .vertical, spacing: 0)
        column.hexpand = true
        column.vexpand = true

        let repl = REPLPane(engine: engine, sessionID: session.id)
        currentREPLPane = repl
        currentREPLSessionID = session.id
        column.append(child: repl.widget)
        Task { @MainActor [weak self] in
            guard let self, self.currentREPLPane === repl else { return }
            repl.focusInput()
        }
        return column
    }

    func addInstrument() {
        openAddInstrumentDialog()
    }

    private func openAddInstrumentDialog() {
        guard let engine, let sessionID = currentSessionID() else { return }
        let existing = (try? engine.store.fetchInstruments(sessionID: sessionID)) ?? []
        let disabledDescriptorIDs = Set(existing.map { engine.descriptor(for: $0).id })
        Task { @MainActor [weak self] in
            guard let self else { return }
            let systemParameters = await self.resolveSystemParameters(
                engine: engine,
                sessionID: sessionID
            )
            let dialog = AddInstrumentDialog(
                parent: self.window,
                engine: engine,
                sessionID: sessionID,
                descriptors: engine.descriptors,
                disabledDescriptorIDs: disabledDescriptorIDs,
                systemParameters: systemParameters
            ) { [weak self] instance, opensEditor in
                guard let self else { return }
                if opensEditor, let defID = UUID(uuidString: instance.sourceIdentifier) {
                    self.select(self.selectionForCustomInstrument(defID: defID))
                } else {
                    self.expandSessionIfCollapsed(sessionID)
                    self.select(.instrument(sessionID: sessionID, instrumentID: instance.id))
                }
                self.showToast("Added \(engine.descriptor(for: instance).displayName)")
            }
            dialog.present()
        }
    }

    private func resolveSystemParameters(
        engine: Engine,
        sessionID: UUID
    ) async -> SystemParameters? {
        guard let session = engine.sessions.first(where: { $0.id == sessionID }) else { return nil }
        let devices = await engine.deviceManager.currentDevices()
        guard let device = devices.first(where: { $0.id == session.deviceID }) else { return nil }
        return await engine.systemParameters.parameters(for: device)
    }

    func reestablishSession(id: UUID) {
        guard let engine else { return }
        let session = engine.sessions.first(where: { $0.id == id })
        let ownsHost = session.map { engine.localUserHosts($0) } ?? true
        Task { @MainActor in
            let result: Engine.ReestablishResult
            if ownsHost {
                result = await engine.reestablishSession(id: id)
            } else {
                result = await engine.reHost(sessionID: id)
            }
            if case .needsUserInput(let reason, let session) = result {
                self.openTargetPicker(reusing: session, reason: reason)
            }
        }
    }

    private func makePlaceholder(title: String, subtitle: String) -> Box {
        let stack = Box(orientation: .vertical, spacing: 8)
        stack.marginStart = 24
        stack.marginEnd = 24
        stack.marginTop = 24
        stack.marginBottom = 24

        let titleLabel = Label(str: title)
        titleLabel.halign = .start
        titleLabel.add(cssClass: "title-2")
        stack.append(child: titleLabel)

        let subtitleLabel = Label(str: subtitle)
        subtitleLabel.halign = .start
        subtitleLabel.wrap = true
        stack.append(child: subtitleLabel)

        return stack
    }

    static func makeEmptyState(
        icon: String,
        title: String,
        subtitle: String,
        actionLabel: String? = nil,
        onAction: (() -> Void)? = nil
    ) -> Adw.StatusPage {
        let page = Adw.StatusPage()
        page.hexpand = true
        page.vexpand = true
        page.set(iconName: icon)
        page.set(title: title)
        page.set(description: subtitle)

        if let actionLabel, let onAction {
            let button = Button(label: actionLabel)
            button.add(cssClass: "suggested-action")
            button.add(cssClass: "pill")
            button.halign = .center
            button.onClicked { _ in
                MainActor.assumeIsolated { onAction() }
            }
            page.set(child: button)
        }

        return page
    }

    private func replaceDetail<T: WidgetProtocol>(with widget: T) {
        while let child = detailContainer.firstChild {
            detailContainer.remove(child: child)
        }
        detailContainer.append(child: widget)
    }

    private func registerInstrumentUIs() {
        let registry = InstrumentUIRegistry.shared
        registry.register(.tracer, ui: TracerUIKind())
        registry.register(.codeShare, ui: CodeShareUIKind())
        registry.register(.custom, ui: CustomUIKind())
    }

    func navigateToInstrument(sessionID: UUID, instrumentID: UUID) {
        select(.instrument(sessionID: sessionID, instrumentID: instrumentID))
    }

    func selectedComponentID(sessionID: UUID, instrumentID: UUID) -> UUID? {
        guard case .instrumentComponent(let sid, let iid, let cid) = selection,
            sid == sessionID, iid == instrumentID
        else { return nil }
        return cid
    }

    func reconcileSidebarChildren(sessionID: UUID, instrumentID: UUID) {
        guard let instrument = instrumentsBySession[sessionID]?.first(where: { $0.id == instrumentID }) else { return }
        if (instrumentChevronImages[instrumentID] != nil) != hasSidebarChildren(instrument) {
            rebuildInstrumentRow(instrument)
        }
        reconcileInstrumentChildren(for: instrument)
        if case .instrumentComponent(let sid, let iid, let cid) = selection, sid == sessionID, iid == instrumentID,
            !instrumentComponentExistsInSidebar(sessionID: sid, instrumentID: iid, componentID: cid)
        {
            navigateToInstrument(sessionID: sessionID, instrumentID: instrumentID)
        }
    }

    private func followChildSelectionRequests() {
        guard let engine else { return }
        let request = withObservationTracking {
            engine.childSelectionRequest
        } onChange: { [weak self] in
            Task { @MainActor in self?.followChildSelectionRequests() }
        }
        guard let request else { return }
        engine.consumeChildSelectionRequest()
        show(request)
    }

    private func show(_ request: ChildSelectionRequest) {
        expandSessionIfCollapsed(request.sessionID)
        if engine?.hooksExpansion(forSessionID: request.sessionID, instrumentID: request.instanceID) == .collapsed {
            toggleHooksExpansion(sessionID: request.sessionID, instrumentID: request.instanceID)
        }
        guard let child = request.child else {
            return navigateToInstrument(sessionID: request.sessionID, instrumentID: request.instanceID)
        }
        navigateToInstrumentComponent(
            sessionID: request.sessionID, instrumentID: request.instanceID,
            componentID: InstrumentChildComponents.id(of: child, in: request.instanceID))
    }

    private func followThreadTraceProposals() {
        guard let engine else { return }
        let proposal = withObservationTracking {
            engine.threadTraceProposal
        } onChange: { [weak self] in
            Task { @MainActor in self?.followThreadTraceProposals() }
        }
        guard let proposal else { return }
        ThreadTraceDialog.present(proposal, engine: engine, over: window) { [weak engine] in engine?.answerThreadTraceProposal(with: $0) }
    }

    private func followTraceSampleProposals() {
        guard let engine else { return }
        let proposal = withObservationTracking {
            engine.traceSampleProposal
        } onChange: { [weak self] in
            Task { @MainActor in self?.followTraceSampleProposals() }
        }
        guard let proposal else { return }
        TraceSampleDialog.present(proposal.sample, registers: proposal.registers, confirmation: "_Add Sample", over: window) {
            [weak engine] in engine?.answerTraceSampleProposal(with: $0)
        }
    }

    private func followTraceRegisterSampleProposals() {
        guard let engine else { return }
        let proposal = withObservationTracking {
            engine.traceRegisterSampleProposal
        } onChange: { [weak self] in
            Task { @MainActor in self?.followTraceRegisterSampleProposals() }
        }
        guard let proposal else { return }
        TraceRegisterSampleDialog.present(proposal.sample, registers: proposal.registers, confirmation: "_Add Sample", over: window) {
            [weak engine] in engine?.answerTraceRegisterSampleProposal(with: $0)
        }
    }

    private func followTracePatchProposals() {
        guard let engine else { return }
        let proposal = withObservationTracking {
            engine.tracePatchProposal
        } onChange: { [weak self] in
            Task { @MainActor in self?.followTracePatchProposals() }
        }
        guard let proposal else { return }
        TracePatchDialog.present(proposal.patch, at: proposal.site, confirmation: "_Add Patch", over: window) {
            [weak engine] in engine?.answerTracePatchProposal(with: $0)
        }
    }

    func navigateToInstrumentComponent(sessionID: UUID, instrumentID: UUID, componentID: UUID) {
        if let engine, engine.sidebarExpansion(forSessionID: sessionID) == .collapsed {
            setSessionExpansion(sessionID: sessionID, .expanded)
        }
        isReconcilingSidebar = true
        select(.instrumentComponent(sessionID: sessionID, instrumentID: instrumentID, componentID: componentID))
        Task { @MainActor in
            await Task.yield()
            if let instrument = instrumentsBySession[sessionID]?.first(where: { $0.id == instrumentID }) {
                reconcileInstrumentChildren(for: instrument)
            }
            isReconcilingSidebar = false
            restoreSidebarSelectionVisual()
        }
    }

    func navigateToModule(sessionID: UUID, moduleID: String) {
        expandSessionIfCollapsed(sessionID)
        select(.module(sessionID: sessionID, moduleID: moduleID))
    }

    func navigateToThread(sessionID: UUID, threadID: UInt) {
        expandSessionIfCollapsed(sessionID)
        select(.thread(sessionID: sessionID, threadID: threadID))
    }

    private func expandSessionIfCollapsed(_ sessionID: UUID) {
        if let engine, engine.sidebarExpansion(forSessionID: sessionID) == .collapsed {
            setSessionExpansion(sessionID: sessionID, .expanded)
        }
    }

    private func instrumentComponentExistsInSidebar(sessionID: UUID, instrumentID: UUID, componentID: UUID) -> Bool {
        instrumentChildKeyByComponent[
            InstrumentComponentReference(instrumentID: instrumentID, componentID: componentID)
        ] != nil
    }

    func navigate(to target: LumaCore.NavigationTarget) {
        switch target {
        case .instrumentComponent(let sessionID, let instrumentID, let componentID):
            navigateToInstrumentComponent(sessionID: sessionID, instrumentID: instrumentID, componentID: componentID)
        case .itrace(let sessionID, let traceID):
            select(.itrace(sessionID: sessionID, traceID: traceID))
        }
    }

    private func goBack() {
        noteCurrentSpot()
        guard let place = navigationHistory.goBack(from: selection, skipping: { [unowned self] in !holds($0) }) else { return }
        arrive(at: place)
    }

    private func goForward() {
        noteCurrentSpot()
        guard let place = navigationHistory.goForward(from: selection, skipping: { [unowned self] in !holds($0) }) else { return }
        arrive(at: place)
    }

    private func noteCurrentSpot() {
        guard case .itrace = selection, let spot = currentITraceDetail?.spot else { return }
        navigationHistory.note(spot, at: selection)
    }

    private func holds(_ place: SidebarSelection) -> Bool {
        guard let engine else { return false }
        switch place {
        case .session(let sid), .repl(let sid), .files(let sid), .module(let sid, _), .moduleSymbols(let sid, _, _),
            .swiftTypes(let sid, _), .swiftType(let sid, _, _), .thread(let sid, _):
            return engine.session(id: sid) != nil
        case .instrument(let sid, let iid), .instrumentComponent(let sid, let iid, _):
            return engine.instrumentsBySession[sid]?.contains { $0.id == iid } == true
        case .insight(let sid, let iid):
            return engine.insightsBySession[sid]?.contains { $0.id == iid } == true
        case .itrace(let sid, let tid):
            return engine.tracesBySession[sid]?.contains { $0.id == tid } == true
        case .mission(let id):
            return engine.missions.contains { $0.id == id }
        case .chat(let id):
            return engine.objectChats.chat(withID: id) != nil
        case .package(let id):
            return engine.installedPackages.contains { $0.id == id }
        default:
            return true
        }
    }

    private func arrive(at place: SidebarSelection) {
        if place == selection {
            if let spot = navigationHistory.takeRestoration(for: place) {
                currentITraceDetail?.restore(spot)
            }
        } else {
            select(place)
        }
        refreshNavigationActions()
    }

    private func refreshNavigationActions() {
        navigationActions.update(canGoBack: navigationHistory.canGoBack, canGoForward: navigationHistory.canGoForward)
    }

    private func select(_ newValue: SidebarSelection) {
        splitView.showContent = true
        guard selection != newValue else { return }
        noteCurrentSpot()
        navigationHistory.didMove(from: selection, to: newValue)
        selection = newValue
        refreshNavigationActions()
        if currentChatPane.map({ newValue != .chat($0.chatID) }) == true {
            currentChatPane = nil
        }
        unselectSidebarLists(except: sidebarList(owning: newValue))
        switch newValue {
        case .notebook:
            notebookListBox.select(row: notebookRow)
        case .pharo:
            pharoListBox.select(row: pharoRow)
        case .session, .module, .moduleSymbols, .swiftTypes, .swiftType, .thread, .repl, .files, .instrument, .instrumentComponent,
            .insight, .itrace:
            if let location = newValue.moduleLocation {
                revealModuleContents(of: newValue)
                reconcileSidebarGroupAfterSelection(sessionID: location.sessionID, group: .modules)
            } else if case .thread(let sid, _) = newValue {
                reconcileSidebarGroupAfterSelection(sessionID: sid, group: .threads)
            } else {
                selectCurrentSessionsRow()
            }
        case .package(let id):
            if let idx = installedPackages.firstIndex(where: { $0.id == id }),
                let row = packagesList.getRowAt(index: idx)
            {
                packagesList.select(row: row)
            }
        case .customInstrumentDef(let defID):
            if let def = engine?.customInstruments.def(withId: defID),
                let idx = customInstrumentRows.firstIndex(of: .file(defID: defID, path: def.entrypoint)),
                let row = customInstrumentsList.getRowAt(index: idx)
            {
                customInstrumentsList.select(row: row)
            }
        case .customInstrumentFile(let defID, let path):
            if let idx = customInstrumentRows.firstIndex(of: .file(defID: defID, path: path)),
                let row = customInstrumentsList.getRowAt(index: idx)
            {
                customInstrumentsList.select(row: row)
            }
        case .missionsList:
            missionsListBox.select(row: missionsHeaderRow)
        case .mission(let id):
            if let idx = missionRowIDs.firstIndex(of: id),
                let row = missionsListBox.getRowAt(index: idx + 1)
            {
                missionsListBox.select(row: row)
            }
        case .chat(let chatID):
            chatsSection?.select(chatID)
        case .patterns(let pattern):
            patternSidebar?.select(pattern)
        }
        updateResumeButtonVisibility()
        if case .patterns(let pattern) = newValue, let pane = currentPatternEditor, pane.sourceID == pattern.sourceID {
            pane.show(focusedType: pattern.typeName)
        } else {
            renderDetail()
        }
        switch newValue {
        case .instrument:
            currentInstrumentDetail?.showConfigurationView()
        case .instrumentComponent(_, _, let componentID):
            currentInstrumentDetail?.selectComponent(id: componentID)
        default:
            break
        }
        focusEditorIfNeeded(for: newValue)
    }

    private func unselectSidebarLists(except owner: SidebarList) {
        for list in SidebarList.allCases where list != owner {
            switch list {
            case .notebook: notebookListBox.unselectAll()
            case .pharo: pharoListBox.unselectAll()
            case .sessions: sessionsList.unselectAll()
            case .packages: packagesList.unselectAll()
            case .customInstruments: customInstrumentsList.unselectAll()
            case .missions: missionsListBox.unselectAll()
            case .chats: chatsSection?.select(nil)
            case .patterns: patternSidebar?.unselectAll()
            }
        }
    }

    private func sidebarList(owning selection: SidebarSelection) -> SidebarList {
        switch selection {
        case .notebook: .notebook
        case .pharo: .pharo
        case .session, .module, .moduleSymbols, .swiftTypes, .swiftType, .thread, .repl, .files, .instrument, .instrumentComponent,
            .insight, .itrace:
            .sessions
        case .package: .packages
        case .customInstrumentDef, .customInstrumentFile: .customInstruments
        case .missionsList, .mission: .missions
        case .chat: .chats
        case .patterns: .patterns
        }
    }

    private enum SidebarList: CaseIterable {
        case notebook
        case pharo
        case sessions
        case packages
        case customInstruments
        case missions
        case chats
        case patterns
    }

    private func reconcileSidebarGroupAfterSelection(sessionID: UUID, group: SessionSidebarGroup) {
        // Rebuild the rows after the row signal finishes emitting; mutating the
        // list mid-emission faults inside GTK.
        scheduleGroupChildrenReconcile(sessionID: sessionID, group: group, force: true, reselect: true)
    }

    private func scheduleGroupChildrenReconcile(
        sessionID: UUID,
        group: SessionSidebarGroup,
        force: Bool = false,
        reselect: Bool = false
    ) {
        let key = groupKey(sessionID: sessionID, group: group)
        pendingSidebarGroupReconciles[key] = (pendingSidebarGroupReconciles[key] ?? false) || force
        if reselect {
            pendingSidebarGroupReconciles["reselect"] = true
        }
        guard sidebarGroupReconcileTask == nil else { return }
        sidebarGroupReconcileTask = Task { @MainActor [weak self] in
            await Task.yield()
            guard let self else { return }
            self.sidebarGroupReconcileTask = nil
            let pending = self.pendingSidebarGroupReconciles
            self.pendingSidebarGroupReconciles.removeAll()
            let shouldReselect = pending["reselect"] == true
            for (key, force) in pending where key != "reselect" {
                guard let slash = key.lastIndex(of: "/") else { continue }
                let sessionPart = String(key[..<slash])
                let groupPart = String(key[key.index(after: slash)...])
                guard let sessionID = UUID(uuidString: sessionPart) else { continue }
                let group: SessionSidebarGroup? = switch groupPart {
                case "modules": .modules
                case "threads": .threads
                default: nil
                }
                if let group {
                    self.reconcileGroupChildren(sessionID: sessionID, group: group, force: force)
                }
            }
            if shouldReselect {
                self.selectCurrentSessionsRow()
            }
        }
    }

    private func selectCurrentSessionsRow() {
        guard let idx = currentSelectionRowIndex(), let row = sessionsList.getRowAt(index: idx) else { return }
        selectSessionsRow(row)
    }

    private func focusEditorIfNeeded(for selection: SidebarSelection) {
        switch selection {
        case .customInstrumentDef, .customInstrumentFile:
            currentCustomInstrumentDefPane?.focusEditor()
        default:
            break
        }
    }

    private func handleSessionListChange(_ change: LumaCore.SessionListChange) {
        switch change {
        case .sessionAdded(let session):
            let index = sessions.sidebarIndex(for: session)
            sessions.insert(session, at: index)
            insertSessionRows(session, at: index)
            if revealsAddedSessions, engine?.sidebarExpansion(of: .sessions) == .expanded,
                let row = sessionsList.getRowAt(index: rowPosition(ofSessionAt: index))
            {
                sidebarViewport.scrollTo(descendant: row)
            }
        case .sessionUpdated(let session):
            if let i = sessions.firstIndex(where: { $0.id == session.id }) {
                sessions.remove(at: i)
                let index = sessions.sidebarIndex(for: session)
                sessions.insert(session, at: index)
                if index != i {
                    moveSessionRows(session.id, to: index)
                }
            }
            sessionNameLabels[session.id]?.label = session.processName
            sessionDeviceLabels[session.id]?.label = deviceSubtitle(for: session)
            sessionArmIcons[session.id]?.visible = isArmed(session)
            refreshDetachedIndicator(for: session)
            refreshSessionBanner()
            if currentREPLSessionID == session.id {
                currentREPLPane?.applySessionState()
            }
            currentInstrumentDetail?.applySessionState()
            currentInsightDetail?.applySessionState()
            if currentFilesPane?.sessionID == session.id {
                currentFilesPane?.applySessionState()
            }
            sessionDetailViews[session.id]?.applySessionState()
            scheduleGroupChildrenReconcile(sessionID: session.id, group: .modules)
            scheduleGroupChildrenReconcile(sessionID: session.id, group: .threads)
            updateResumeButtonVisibility()
        case .sessionRemoved(let id):
            removeSessionRows(id)
            sessions.removeAll { $0.id == id }
            for instrument in instrumentsBySession[id] ?? [] {
                instrumentRowLabels.removeValue(forKey: instrument.id)
                instrumentRowIconHosts.removeValue(forKey: instrument.id)
                instrumentRowWarningHosts.removeValue(forKey: instrument.id)
                instrumentUpdateMarks.removeValue(forKey: instrument.id)
                instrumentChevronImages.removeValue(forKey: instrument.id)
            }
            instrumentsBySession.removeValue(forKey: id)
            insightsBySession.removeValue(forKey: id)
            for trace in tracesBySession[id] ?? [] {
                traceRowIcons.removeValue(forKey: trace.id)
                traceRowSummaries.removeValue(forKey: trace.id)
            }
            tracesBySession.removeValue(forKey: id)
            sessionDetailViews.removeValue(forKey: id)
            sessionNameLabels.removeValue(forKey: id)
            sessionDeviceLabels.removeValue(forKey: id)
            sessionArmIcons.removeValue(forKey: id)
            sessionIndicators.removeValue(forKey: id)
            sessionChevronImages.removeValue(forKey: id)
            for group in [SessionSidebarGroup.modules, .threads] {
                groupChevronImages.removeValue(forKey: groupKey(sessionID: id, group: group))
                groupCountLabels.removeValue(forKey: groupKey(sessionID: id, group: group))
            }
            groupChildActions = groupChildActions.filter { !$0.key.hasPrefix(id.uuidString) }
            switch selection {
            case .session(let sid),
                .module(let sid, _),
                .moduleSymbols(let sid, _, _),
                .swiftTypes(let sid, _),
                .swiftType(let sid, _, _),
                .thread(let sid, _),
                .repl(let sid),
                .files(let sid),
                .instrument(let sid, _),
                .instrumentComponent(let sid, _, _),
                .insight(let sid, _),
                .itrace(let sid, _):
                if sid == id {
                    select(.notebook)
                    notebookListBox.select(row: notebookRow)
                }
            default: break
            }
        case .instrumentAdded(let instrument):
            instrumentsBySession[instrument.sessionID, default: []].append(instrument)
            insertChildRow(makeInstrumentRow(instrument), kind: .instrument(sessionID: instrument.sessionID, instrumentID: instrument.id), sessionID: instrument.sessionID)
            reconcileInstrumentChildren(for: instrument)
        case .instrumentUpdated(let instrument):
            if let arr = instrumentsBySession[instrument.sessionID],
                let i = arr.firstIndex(where: { $0.id == instrument.id })
            {
                instrumentsBySession[instrument.sessionID]![i] = instrument
            }
            if let warningHost = instrumentRowWarningHosts[instrument.id] {
                populateStatusWarning(host: warningHost, status: instrumentRuntimeStatus(for: instrument))
            }
            if (instrumentChevronImages[instrument.id] != nil) != hasSidebarChildren(instrument) {
                rebuildInstrumentRow(instrument)
            }
            reconcileInstrumentChildren(for: instrument)
            if let detail = currentInstrumentDetail, detail.instrumentID == instrument.id {
                detail.update(instrument)
                detail.applySessionState()
            }
        case .instrumentRemoved(let id, let sessionID):
            instrumentsBySession[sessionID]?.removeAll { $0.id == id }
            instrumentRowLabels.removeValue(forKey: id)
            instrumentRowIconHosts.removeValue(forKey: id)
            instrumentRowWarningHosts.removeValue(forKey: id)
            instrumentWaitingMarks.removeValue(forKey: id)
            instrumentUpdateMarks.removeValue(forKey: id)
            instrumentChevronImages.removeValue(forKey: id)
            removeInstrumentChildRows(sessionID: sessionID, instrumentID: id)
            removeChildRow(kind: .instrument(sessionID: sessionID, instrumentID: id))
            if case .instrumentComponent(let sid, let iid, _) = selection, sid == sessionID, iid == id {
                select(.session(sessionID))
            }
        case .insightAdded(let insight):
            insightsBySession[insight.sessionID, default: []].append(insight)
            insertChildRow(makeInsightRow(insight), kind: .insight(sessionID: insight.sessionID, insightID: insight.id), sessionID: insight.sessionID)
        case .insightUpdated(let insight):
            if let idx = insightsBySession[insight.sessionID]?.firstIndex(where: { $0.id == insight.id }) {
                insightsBySession[insight.sessionID]?[idx] = insight
            }
            insightRowLabels[insight.id]?.label = engine?.displayTitle(for: insight) ?? insight.anchor.displayString
            currentInsightDetail?.handleInsightUpdated(insight)
        case .insightRemoved(let id, let sessionID):
            insightsBySession[sessionID]?.removeAll { $0.id == id }
            insightRowLabels.removeValue(forKey: id)
            removeChildRow(kind: .insight(sessionID: sessionID, insightID: id))
            if case .insight(_, let iid) = selection, iid == id {
                select(.session(sessionID))
            }
        case .traceUpdated(let trace):
            upsertTrace(trace)
        case .traceRemoved(let id, let sessionID):
            tracesBySession[sessionID]?.removeAll { $0.id == id }
            traceRowIcons.removeValue(forKey: id)
            traceRowSummaries.removeValue(forKey: id)
            removeChildRow(kind: .itrace(sessionID: sessionID, traceID: id))
            if case .itrace(_, let tid) = selection, tid == id {
                select(.session(sessionID))
            }
        case .descriptorsChanged, .customInstrumentDefsChanged:
            refreshInstrumentRowVisuals()
        }
        sessionsHeaderLabel?.label = "Sessions (\(sessions.count))"
        sessionsSection?.visible = !sessions.isEmpty
    }

    private func insertSessionRows(_ session: LumaCore.ProcessSession, at sessionIndex: Int) {
        let pos = rowPosition(ofSessionAt: sessionIndex)

        let headerRow = ListBoxRow()
        let headerBox = Box(orientation: .horizontal, spacing: 0)
        headerBox.marginStart = MainWindow.sidebarRowLeadingPad
        headerBox.marginEnd = 3
        headerBox.marginTop = 4
        headerBox.marginBottom = 4

        let expansion = engine?.sidebarExpansion(forSessionID: session.id) ?? .expanded
        let chevron = makeDisclosureChevron(expansion: expansion) { [weak self] in
            self?.toggleSessionExpansion(sessionID: session.id)
        }
        sessionChevronImages[session.id] = chevron.image
        chevron.button.tooltipText = "Toggle session"
        chevron.button.marginEnd = MainWindow.sidebarChevronToIconSpacing
        headerBox.append(child: chevron.button)

        let icon = makeSessionIcon(for: session, node: engine?.node(forSessionID: session.id))
        icon.marginEnd = MainWindow.sidebarIconToLabelSpacing
        headerBox.append(child: icon)

        let titles = Box(orientation: .vertical, spacing: 2)
        titles.halign = .start
        titles.hexpand = true
        let nameRow = Box(orientation: .horizontal, spacing: 4)
        let nameLabel = Label(str: session.processName)
        nameLabel.halign = .start
        nameLabel.add(cssClass: "title-4")
        nameRow.append(child: nameLabel)
        let armIcon = Gtk.Image(iconName: "find-location-symbolic")
        armIcon.pixelSize = 12
        armIcon.add(cssClass: "accent")
        armIcon.tooltipText = "Armed for next matching launch"
        armIcon.visible = isArmed(session)
        nameRow.append(child: armIcon)
        titles.append(child: nameRow)
        let deviceLabel = Label(str: deviceSubtitle(for: session))
        deviceLabel.halign = .start
        deviceLabel.add(cssClass: "caption")
        deviceLabel.add(cssClass: "dim-label")
        titles.append(child: deviceLabel)
        headerBox.append(child: titles)

        let indicators = SessionRowIndicators()
        let sessionID = session.id
        indicators.onReestablish = { [weak self] in
            self?.reestablishSession(id: sessionID)
        }
        headerBox.append(child: indicators.widget)

        sessionNameLabels[session.id] = nameLabel
        sessionDeviceLabels[session.id] = deviceLabel
        sessionArmIcons[session.id] = armIcon
        sessionIndicators[session.id] = indicators
        refreshDetachedIndicator(for: session)

        headerRow.set(child: headerBox)
        attachSessionContextMenu(row: headerRow, anchor: headerBox, session: session)
        sessionsList.insert(child: headerRow, position: pos)
        sessionsRowKinds.insert(.session(session.id), at: pos)

        insertGroupHeaders(session: session)

        let replRow = ListBoxRow()
        let (replBox, replIconHost) = MainWindow.makeChildRowBox()
        let replIcon = Gtk.Image(iconName: "utilities-terminal-symbolic")
        replIcon.pixelSize = 16
        MainWindow.centerInIconHost(replIcon)
        replIconHost.append(child: replIcon)
        let replLabel = Label(str: "REPL")
        replLabel.halign = .start
        replBox.append(child: replLabel)
        replRow.set(child: replBox)
        insertChildRow(replRow, kind: .repl(session.id), sessionID: session.id)

        let filesRow = ListBoxRow()
        let (filesBox, filesIconHost) = MainWindow.makeChildRowBox()
        let filesIcon = Gtk.Image(iconName: "folder-symbolic")
        filesIcon.pixelSize = 16
        MainWindow.centerInIconHost(filesIcon)
        filesIconHost.append(child: filesIcon)
        let filesLabel = Label(str: "Files")
        filesLabel.halign = .start
        filesBox.append(child: filesLabel)
        filesRow.set(child: filesBox)
        insertChildRow(filesRow, kind: .files(session.id), sessionID: session.id)

        reconcileGroupChildren(sessionID: session.id, group: .modules)
        reconcileGroupChildren(sessionID: session.id, group: .threads)
    }

    private func makeDisclosureChevron(
        expansion: SidebarExpansion,
        onToggle: @escaping () -> Void
    ) -> (button: Button, image: Gtk.Image) {
        let image = Gtk.Image(iconName: chevronIconName(for: expansion))
        image.pixelSize = 12
        image.add(cssClass: "dim-label")
        let button = Button()
        button.set(child: image)
        button.add(cssClass: "flat")
        button.add(cssClass: "luma-sidebar-chevron")
        button.valign = .center
        button.onClicked { _ in
            MainActor.assumeIsolated { onToggle() }
        }
        return (button, image)
    }

    private func chevronIconName(for expansion: SidebarExpansion) -> String {
        expansion == .expanded ? "pan-down-symbolic" : "pan-end-symbolic"
    }

    private func toggleSessionExpansion(sessionID: UUID) {
        guard let engine else { return }
        let current = engine.sidebarExpansion(forSessionID: sessionID)
        setSessionExpansion(sessionID: sessionID, current == .expanded ? .collapsed : .expanded)
    }

    private func setSessionExpansion(sessionID: UUID, _ expansion: SidebarExpansion) {
        guard let engine else { return }
        engine.setSidebarExpansion(sessionID: sessionID, expansion)
        sessionChevronImages[sessionID]?.setFrom(iconName: chevronIconName(for: expansion))
        for (index, kind) in sessionsRowKinds.enumerated() {
            guard kind.sessionID == sessionID,
                let row = sessionsList.getRowAt(index: index)
            else { continue }
            row.visible = isRowVisible(kind)
        }
    }

    private func applySessionExpansionVisibility(row: ListBoxRow, sessionID: UUID) {
        let expansion = engine?.sidebarExpansion(forSessionID: sessionID) ?? .expanded
        row.visible = expansion == .expanded
    }

    private func moveSessionRows(_ sessionID: UUID, to sessionIndex: Int) {
        let wasGuarded = isReconcilingSidebar
        isReconcilingSidebar = true
        let indices = sessionsRowKinds.indices.filter { sessionsRowKinds[$0].sessionID == sessionID }
        let kinds = indices.map { sessionsRowKinds[$0] }
        let rows = indices.map { ListBoxRow(retaining: sessionsList.getRowAt(index: $0).list_box_row_ptr) }
        for row in rows {
            sessionsList.remove(child: row)
        }
        sessionsRowKinds.removeAll { $0.sessionID == sessionID }
        let pos = rowPosition(ofSessionAt: sessionIndex)
        for (offset, row) in rows.enumerated() {
            sessionsList.insert(child: row, position: pos + offset)
        }
        sessionsRowKinds.insert(contentsOf: kinds, at: pos)
        if !wasGuarded {
            isReconcilingSidebar = false
        }
        selectCurrentSessionsRow()
    }

    private func rowPosition(ofSessionAt sessionIndex: Int) -> Int {
        sessions[..<sessionIndex].reduce(0) { $0 + rowCount(forSessionID: $1.id) }
    }

    private func removeSessionRows(_ sessionID: UUID) {
        while let idx = sessionsRowKinds.firstIndex(where: { $0.sessionID == sessionID }) {
            if let row = sessionsList.getRowAt(index: idx) {
                sessionsList.remove(child: row)
            }
            sessionsRowKinds.remove(at: idx)
        }
    }

    private func insertChildRow(_ row: ListBoxRow, kind: SessionsRow, sessionID: UUID) {
        let pos = insertPosition(for: kind, sessionID: sessionID)
        applySessionExpansionVisibility(row: row, sessionID: sessionID)
        sessionsList.insert(child: row, position: pos)
        sessionsRowKinds.insert(kind, at: pos)
    }

    private func removeChildRow(kind: SessionsRow) {
        guard let idx = sessionsRowKinds.firstIndex(where: { $0 == kind }) else { return }
        if let row = sessionsList.getRowAt(index: idx) {
            sessionsList.remove(child: row)
        }
        sessionsRowKinds.remove(at: idx)
    }

    private func rowCount(forSessionID id: UUID) -> Int {
        sessionsRowKinds.filter { $0.sessionID == id }.count
    }

    private func insertPosition(for kind: SessionsRow, sessionID: UUID) -> Int {
        guard let start = sessionsRowKinds.firstIndex(where: { if case .session(let id) = $0 { return id == sessionID }; return false }) else {
            return sessionsRowKinds.count
        }
        let kindOrder: (SessionsRow) -> Int = { k in
            switch k {
            case .session: return 0
            case .moduleGroup, .moduleChild: return 1
            case .threadGroup, .threadChild: return 2
            case .repl: return 3
            case .files: return 4
            case .instrument, .instrumentChild: return 5
            case .insight: return 6
            case .itrace: return 7
            }
        }
        let target = kindOrder(kind)
        var pos = start + 1
        while pos < sessionsRowKinds.count {
            let existing = sessionsRowKinds[pos]
            guard existing.sessionID == sessionID else { break }
            if kindOrder(existing) > target { break }
            pos += 1
        }
        return pos
    }

    private func activeInstrumentID(in selection: SidebarSelection) -> UUID? {
        switch selection {
        case .instrument(_, let iid):
            return iid
        case .instrumentComponent(_, let iid, _):
            return iid
        default:
            return nil
        }
    }

    private func reconcileInstrumentChildren(for instrument: LumaCore.InstrumentInstance) {
        let outerGuard = isReconcilingSidebar
        isReconcilingSidebar = true
        defer {
            if !outerGuard {
                isReconcilingSidebar = false
                restoreSidebarSelectionVisual()
            }
        }

        removeInstrumentChildRows(sessionID: instrument.sessionID, instrumentID: instrument.id)
        guard let engine else { return }

        let children = InstrumentUIRegistry.shared
            .ui(for: instrument.kind)
            .makeSidebarChildren(engine: engine, instrument: instrument, host: self)
        guard !children.isEmpty else { return }

        guard let instrumentIndex = sessionsRowKinds.firstIndex(where: { row in
            if case .instrument(let sid, let iid) = row {
                return sid == instrument.sessionID && iid == instrument.id
            }
            return false
        }) else { return }

        var insertAt = instrumentIndex + 1
        for child in children {
            let kind = SessionsRow.instrumentChild(sessionID: instrument.sessionID, instrumentID: instrument.id, key: child.key)
            child.row.visible = isRowVisible(kind)
            sessionsList.insert(child: child.row, position: insertAt)
            sessionsRowKinds.insert(kind, at: insertAt)
            instrumentChildActions[instrumentChildActionKey(instrumentID: instrument.id, key: child.key)] = child.onActivate
            if let componentID = child.componentID {
                instrumentChildKeyByComponent[InstrumentComponentReference(instrumentID: instrument.id, componentID: componentID)] = child.key
            }
            insertAt += 1
        }
    }

    private func rebuildInstrumentRow(_ instrument: LumaCore.InstrumentInstance) {
        guard let idx = sessionsRowKinds.firstIndex(where: { row in
            if case .instrument(let sid, let iid) = row {
                return sid == instrument.sessionID && iid == instrument.id
            }
            return false
        }) else { return }

        isReconcilingSidebar = true
        defer {
            isReconcilingSidebar = false
            restoreSidebarSelectionVisual()
        }

        if let old = sessionsList.getRowAt(index: idx) {
            sessionsList.remove(child: old)
        }
        instrumentChevronImages.removeValue(forKey: instrument.id)
        let row = makeInstrumentRow(instrument)
        applySessionExpansionVisibility(row: row, sessionID: instrument.sessionID)
        sessionsList.insert(child: row, position: idx)
    }

    private func restoreSidebarSelectionVisual() {
        guard let idx = currentSelectionRowIndex(),
            let row = sessionsList.getRowAt(index: idx)
        else { return }
        selectSessionsRow(row)
    }

    private func selectSessionsRow<T: ListBoxRowProtocol>(_ row: T) {
        let wasGuarded = isReconcilingSidebar
        isReconcilingSidebar = true
        if !row.isSelected {
            sessionsList.unselectAll()
        }
        sessionsList.select(row: row)
        if !wasGuarded {
            isReconcilingSidebar = false
        }
    }

    private func removeInstrumentChildRows(sessionID: UUID, instrumentID: UUID) {
        var index = 0
        while index < sessionsRowKinds.count {
            if case .instrumentChild(let sid, let iid, let key) = sessionsRowKinds[index],
                sid == sessionID, iid == instrumentID
            {
                if let row = sessionsList.getRowAt(index: index) {
                    sessionsList.remove(child: row)
                }
                sessionsRowKinds.remove(at: index)
                instrumentChildActions.removeValue(forKey: instrumentChildActionKey(instrumentID: instrumentID, key: key))
            } else {
                index += 1
            }
        }
        instrumentChildKeyByComponent = instrumentChildKeyByComponent.filter { $0.key.instrumentID != instrumentID }
    }

    private func activateInstrumentChild(sessionID: UUID, instrumentID: UUID, key: String) {
        let actionKey = instrumentChildActionKey(instrumentID: instrumentID, key: key)
        instrumentChildActions[actionKey]?()
    }

    private func instrumentChildActionKey(instrumentID: UUID, key: String) -> String {
        "\(instrumentID.uuidString)/\(key)"
    }

    private func insertGroupHeaders(session: LumaCore.ProcessSession) {
        let moduleHeader = makeGroupHeaderRow(
            sessionID: session.id, group: .modules, title: "Modules", iconName: "package-x-generic-symbolic")
        insertChildRow(moduleHeader, kind: .moduleGroup(session.id), sessionID: session.id)
        let threadHeader = makeGroupHeaderRow(
            sessionID: session.id, group: .threads, title: "Threads", iconName: "cpu-symbolic")
        insertChildRow(threadHeader, kind: .threadGroup(session.id), sessionID: session.id)
    }

    private func makeGroupHeaderRow(
        sessionID: UUID,
        group: SessionSidebarGroup,
        title: String,
        iconName: String
    ) -> ListBoxRow {
        let row = ListBoxRow()
        row.selectable = false

        let expansion = engine?.sidebarExpansion(forSessionID: sessionID, group: group) ?? .expanded
        let (box, iconHost, chevronImage) = makeDisclosureRowBox(expansion: expansion) { [weak self] in
            self?.toggleGroupExpansion(sessionID: sessionID, group: group)
        }
        groupChevronImages[groupKey(sessionID: sessionID, group: group)] = chevronImage

        let icon = Gtk.Image(iconName: iconName)
        icon.pixelSize = 16
        MainWindow.centerInIconHost(icon)
        iconHost.append(child: icon)

        let label = Label(str: title)
        label.halign = .start
        box.append(child: label)

        let countLabel = Label(str: groupCountText(sessionID: sessionID, group: group))
        countLabel.halign = .start
        countLabel.marginStart = 6
        countLabel.add(cssClass: "dim-label")
        box.append(child: countLabel)
        groupCountLabels[groupKey(sessionID: sessionID, group: group)] = countLabel

        let click = GestureClick()
        click.set(button: 1)
        click.onReleased { [weak self] _, _, _, _ in
            MainActor.assumeIsolated {
                self?.toggleGroupExpansion(sessionID: sessionID, group: group)
            }
        }
        row.add(controller: click)

        row.set(child: box)
        return row
    }

    private func reconcileGroupChildren(sessionID: UUID, group: SessionSidebarGroup, force: Bool = false) {
        let children = makeGroupChildren(sessionID: sessionID, group: group)
        let desiredKeys = children.map(\.key)
        let existingKeys = sessionsRowKinds.compactMap { groupChildKey($0, sessionID: sessionID, group: group) }
        groupCountLabels[groupKey(sessionID: sessionID, group: group)]?.label =
            groupCountText(sessionID: sessionID, group: group)
        if !force, desiredKeys == existingKeys {
            for child in children {
                groupChildActions[groupChildActionKey(sessionID: sessionID, group: group, key: child.key)] =
                    child.onActivate
            }
            return
        }

        let outerGuard = isReconcilingSidebar
        isReconcilingSidebar = true
        defer {
            if !outerGuard {
                isReconcilingSidebar = false
                restoreSidebarSelectionVisual()
            }
        }

        removeGroupChildRows(sessionID: sessionID, group: group)
        guard let headerIndex = groupHeaderIndex(sessionID: sessionID, group: group) else { return }

        var insertAt = headerIndex + 1
        for child in children {
            let kind: SessionsRow = group == .modules
                ? .moduleChild(sessionID: sessionID, key: child.key)
                : .threadChild(sessionID: sessionID, key: child.key)
            child.row.visible = isRowVisible(kind)
            sessionsList.insert(child: child.row, position: insertAt)
            sessionsRowKinds.insert(kind, at: insertAt)
            groupChildActions[groupChildActionKey(sessionID: sessionID, group: group, key: child.key)] = child.onActivate
            insertAt += 1
        }
    }

    private func makeGroupChildren(
        sessionID: UUID,
        group: SessionSidebarGroup
    ) -> [SidebarGroupChild] {
        guard let engine else { return [] }
        switch group {
        case .modules:
            return makeModuleChildren(sessionID: sessionID, engine: engine)
        case .threads:
            return makeThreadChildren(sessionID: sessionID, engine: engine)
        }
    }

    private func makeModuleChildren(
        sessionID: UUID,
        engine: Engine
    ) -> [SidebarGroupChild] {
        let modules = sessionModules(sessionID)
        let highlights = modules.sidebarHighlights(
            mainModule: sessionMainModule(sessionID), selectedID: selectedModuleID(in: sessionID))
        var children: [SidebarGroupChild] = []
        for module in highlights {
            let status = engine.moduleAnalysisStatus(sessionID: sessionID, modulePath: module.path)
            let moduleID = module.id
            let isExpanded = engine.sidebarExpansion(forSessionID: sessionID, moduleID: moduleID) == .expanded
            let disclosure = SidebarFeatureRow.Disclosure(expansion: isExpanded ? .expanded : .collapsed) { [weak self] in
                self?.toggleModuleExpansion(sessionID: sessionID, moduleID: moduleID)
            }
            let (row, anchor) = ModuleSidebar.makeModuleRow(module: module, status: status, disclosure: disclosure)
            ModuleSidebar.attachContextMenu(to: anchor, module: module, engine: engine, sessionID: sessionID)
            children.append((
                key: moduleChildKey(moduleID: moduleID),
                row: row,
                onActivate: { [weak self] _ in self?.navigateToModule(sessionID: sessionID, moduleID: moduleID) }
            ))
            if isExpanded {
                children += makeModuleContentsChildren(sessionID: sessionID, module: module)
            }
        }
        if modules.count > highlights.count {
            let (row, _) = SidebarFeatureRow.makeBrowseAll(totalCount: modules.count)
            children.append((
                key: "browse",
                row: row,
                onActivate: { [weak self] anchor in
                    ModuleSidebar.presentBrowser(modules: modules, anchor: anchor) { module in
                        self?.navigateToModule(sessionID: sessionID, moduleID: module.id)
                    }
                }
            ))
        }
        return children
    }

    private func makeModuleContentsChildren(sessionID: UUID, module: LumaCore.ProcessModule) -> [SidebarGroupChild] {
        let moduleID = module.id
        let outline = moduleOutline(sessionID: sessionID, module: module)
        var children: [SidebarGroupChild] = ModuleSymbolCategory.allCases.map { category in
            (
                key: moduleCategoryKey(moduleID: moduleID, category: category),
                row: ModuleSidebar.makeCategoryRow(category, count: outline?.counts[category]),
                onActivate: { @MainActor [weak self] _ in
                    self?.select(.moduleSymbols(sessionID: sessionID, moduleID: moduleID, category: category))
                }
            )
        }
        let selectSwiftTypes: @MainActor (WidgetProtocol) -> Void = { [weak self] _ in
            self?.select(.swiftTypes(sessionID: sessionID, moduleID: moduleID))
        }
        switch outline?.swiftTypes {
        case .needsBridge:
            children.append((
                key: swiftTypesKey(moduleID: moduleID),
                row: ModuleSidebar.makeSwiftTypesRow(count: nil, disclosure: nil),
                onActivate: selectSwiftTypes
            ))
        case .available(let types):
            let isExpanded = engine?.swiftTypesExpansion(forSessionID: sessionID, moduleID: moduleID) == .expanded
            let disclosure = types.isEmpty
                ? nil
                : SidebarFeatureRow.Disclosure(expansion: isExpanded ? .expanded : .collapsed) { [weak self] in
                    self?.toggleSwiftTypesExpansion(sessionID: sessionID, moduleID: moduleID)
                }
            children.append((
                key: swiftTypesKey(moduleID: moduleID),
                row: ModuleSidebar.makeSwiftTypesRow(count: types.count, disclosure: disclosure),
                onActivate: selectSwiftTypes
            ))
            if isExpanded {
                children += makeSwiftTypeChildren(sessionID: sessionID, module: module, types: types)
            }
        case .absent, nil:
            break
        }
        return children
    }

    private func makeSwiftTypeChildren(
        sessionID: UUID,
        module: LumaCore.ProcessModule,
        types: [SwiftTypeSummary]
    ) -> [SidebarGroupChild] {
        let moduleID = module.id
        let highlights = types.sidebarHighlights(selectedID: selectedSwiftTypeName(in: sessionID, moduleID: moduleID))
        var children: [SidebarGroupChild] = highlights.map { type in
            (
                key: swiftTypeKey(moduleID: moduleID, typeName: type.name),
                row: ModuleSidebar.makeSwiftTypeRow(type, module: module),
                onActivate: { @MainActor [weak self] _ in self?.select(.swiftType(sessionID: sessionID, moduleID: moduleID, type: type)) }
            )
        }
        if types.count > highlights.count {
            let (row, _) = SidebarFeatureRow.makeBrowseAll(totalCount: types.count, depth: 2)
            children.append((
                key: swiftTypeKey(moduleID: moduleID, typeName: "browse"),
                row: row,
                onActivate: { [weak self] anchor in
                    ModuleSidebar.presentSwiftTypeBrowser(types: types, module: module, anchor: anchor) { type in
                        self?.select(.swiftType(sessionID: sessionID, moduleID: moduleID, type: type))
                    }
                }
            ))
        }
        return children
    }

    private func moduleOutline(sessionID: UUID, module: LumaCore.ProcessModule) -> ModuleOutline? {
        let key = moduleExpansionKey(sessionID: sessionID, moduleID: module.id)
        if let outline = moduleOutlines[key] {
            return outline
        }
        loadModuleOutline(sessionID: sessionID, module: module, key: key)
        return nil
    }

    private func loadModuleOutline(sessionID: UUID, module: LumaCore.ProcessModule, key: String) {
        guard !pendingModuleOutlines.contains(key), let node = engine?.node(forSessionID: sessionID) else { return }
        pendingModuleOutlines.insert(key)
        Task { @MainActor [weak self] in
            let outline = try? await node.outlineModule(name: module.name)
            guard let self else { return }
            self.pendingModuleOutlines.remove(key)
            self.moduleOutlines[key] = outline
            if outline != nil {
                self.scheduleGroupChildrenReconcile(sessionID: sessionID, group: .modules, force: true)
            }
        }
    }

    private func toggleModuleExpansion(sessionID: UUID, moduleID: String) {
        guard let engine else { return }
        let current = engine.sidebarExpansion(forSessionID: sessionID, moduleID: moduleID)
        engine.setSidebarExpansion(sessionID: sessionID, moduleID: moduleID, current == .expanded ? .collapsed : .expanded)
        scheduleGroupChildrenReconcile(sessionID: sessionID, group: .modules, force: true)
    }

    private func toggleSwiftTypesExpansion(sessionID: UUID, moduleID: String) {
        guard let engine else { return }
        let current = engine.swiftTypesExpansion(forSessionID: sessionID, moduleID: moduleID)
        engine.setSwiftTypesExpansion(sessionID: sessionID, moduleID: moduleID, current == .expanded ? .collapsed : .expanded)
        scheduleGroupChildrenReconcile(sessionID: sessionID, group: .modules, force: true)
    }

    private func makeThreadChildren(
        sessionID: UUID,
        engine: Engine
    ) -> [SidebarGroupChild] {
        let threads = sessionThreads(sessionID)
        let highlights = threads.sidebarHighlights(selectedID: selectedThreadID(in: sessionID))
        var children: [SidebarGroupChild] = []
        for thread in highlights {
            let (row, anchor) = ThreadSidebar.makeThreadRow(thread: thread)
            ThreadSidebar.attachContextMenu(to: anchor, thread: thread, engine: engine, sessionID: sessionID)
            let threadID = thread.id
            children.append((
                key: threadChildKey(threadID: threadID),
                row: row,
                onActivate: { [weak self] _ in self?.navigateToThread(sessionID: sessionID, threadID: threadID) }
            ))
        }
        if threads.count > highlights.count {
            let (row, _) = SidebarFeatureRow.makeBrowseAll(totalCount: threads.count)
            children.append((
                key: "browse",
                row: row,
                onActivate: { [weak self] anchor in
                    ThreadSidebar.presentBrowser(threads: threads, anchor: anchor) { thread in
                        self?.navigateToThread(sessionID: sessionID, threadID: thread.id)
                    }
                }
            ))
        }
        return children
    }

    private func removeGroupChildRows(sessionID: UUID, group: SessionSidebarGroup) {
        var index = 0
        while index < sessionsRowKinds.count {
            if let key = groupChildKey(sessionsRowKinds[index], sessionID: sessionID, group: group) {
                if let row = sessionsList.getRowAt(index: index) {
                    sessionsList.remove(child: row)
                }
                sessionsRowKinds.remove(at: index)
                groupChildActions.removeValue(forKey: groupChildActionKey(sessionID: sessionID, group: group, key: key))
            } else {
                index += 1
            }
        }
    }

    private func groupChildKey(_ kind: SessionsRow, sessionID: UUID, group: SessionSidebarGroup) -> String? {
        switch (group, kind) {
        case (.modules, .moduleChild(let sid, let key)) where sid == sessionID:
            return key
        case (.threads, .threadChild(let sid, let key)) where sid == sessionID:
            return key
        default:
            return nil
        }
    }

    private func groupHeaderIndex(sessionID: UUID, group: SessionSidebarGroup) -> Int? {
        sessionsRowKinds.firstIndex {
            switch (group, $0) {
            case (.modules, .moduleGroup(let sid)): return sid == sessionID
            case (.threads, .threadGroup(let sid)): return sid == sessionID
            default: return false
            }
        }
    }

    private func activateGroupChild(sessionID: UUID, group: SessionSidebarGroup, key: String) {
        guard let row = groupChildRow(sessionID: sessionID, group: group, key: key) else { return }
        groupChildActions[groupChildActionKey(sessionID: sessionID, group: group, key: key)]?(row)
    }

    private func groupChildRow(sessionID: UUID, group: SessionSidebarGroup, key: String) -> WidgetProtocol? {
        let index = sessionsRowKinds.firstIndex {
            groupChildKey($0, sessionID: sessionID, group: group) == key
        }
        guard let index else { return nil }
        return sessionsList.getRowAt(index: index)
    }

    private func toggleGroupExpansion(sessionID: UUID, group: SessionSidebarGroup) {
        guard let engine else { return }
        let current = engine.sidebarExpansion(forSessionID: sessionID, group: group)
        setGroupExpansion(sessionID: sessionID, group: group, current == .expanded ? .collapsed : .expanded)
    }

    private func setGroupExpansion(sessionID: UUID, group: SessionSidebarGroup, _ expansion: SidebarExpansion) {
        guard let engine else { return }
        engine.setSidebarExpansion(sessionID: sessionID, group: group, expansion)
        groupChevronImages[groupKey(sessionID: sessionID, group: group)]?.setFrom(iconName: chevronIconName(for: expansion))
        for (index, kind) in sessionsRowKinds.enumerated() {
            guard groupChildKey(kind, sessionID: sessionID, group: group) != nil,
                let row = sessionsList.getRowAt(index: index)
            else { continue }
            row.visible = isRowVisible(kind)
        }
    }

    private func isRowVisible(_ kind: SessionsRow) -> Bool {
        guard let engine else { return true }
        if case .session = kind { return true }
        guard engine.sidebarExpansion(forSessionID: kind.sessionID) == .expanded else { return false }
        switch kind {
        case .moduleChild(let sid, _):
            return engine.sidebarExpansion(forSessionID: sid, group: .modules) == .expanded
        case .threadChild(let sid, _):
            return engine.sidebarExpansion(forSessionID: sid, group: .threads) == .expanded
        case .instrumentChild(let sid, let iid, _):
            return engine.hooksExpansion(forSessionID: sid, instrumentID: iid) == .expanded
        default:
            return true
        }
    }

    private func groupCountText(sessionID: UUID, group: SessionSidebarGroup) -> String {
        let count: Int
        switch group {
        case .modules: count = sessionModules(sessionID).count
        case .threads: count = sessionThreads(sessionID).count
        }
        return count > 0 ? "(\(count))" : ""
    }

    private func sessionModules(_ sessionID: UUID) -> [LumaCore.ProcessModule] {
        if let node = engine?.node(forSessionID: sessionID), !node.modules.isEmpty {
            return node.modules
        }
        return engine?.session(id: sessionID)?.lastKnownModules ?? []
    }

    private func sessionThreads(_ sessionID: UUID) -> [LumaCore.ProcessThread] {
        if let node = engine?.node(forSessionID: sessionID), !node.threads.isEmpty {
            return node.threads
        }
        return engine?.session(id: sessionID)?.lastKnownThreads ?? []
    }

    private func sessionMainModule(_ sessionID: UUID) -> LumaCore.ProcessModule? {
        engine?.session(id: sessionID)?.lastKnownMainModule ?? engine?.node(forSessionID: sessionID)?.mainModule
    }

    private func selectedModuleID(in sessionID: UUID) -> String? {
        guard let location = selection.moduleLocation, location.sessionID == sessionID else { return nil }
        return location.moduleID
    }

    private func selectedThreadID(in sessionID: UUID) -> UInt? {
        guard case .thread(let sid, let threadID) = selection, sid == sessionID else { return nil }
        return threadID
    }

    private func selectedSwiftTypeName(in sessionID: UUID, moduleID: String) -> String? {
        guard case .swiftType(sessionID, moduleID, let type) = selection else { return nil }
        return type.name
    }

    private func revealModuleContents(of selection: SidebarSelection) {
        guard let location = selection.moduleLocation, let engine else { return }
        engine.setSidebarExpansion(sessionID: location.sessionID, moduleID: location.moduleID, .expanded)
        if case .swiftType = selection {
            engine.setSwiftTypesExpansion(sessionID: location.sessionID, moduleID: location.moduleID, .expanded)
        }
    }

    private func moduleContentsKey(for selection: SidebarSelection) -> String? {
        switch selection {
        case .module(_, let moduleID):
            return moduleChildKey(moduleID: moduleID)
        case .moduleSymbols(_, let moduleID, let category):
            return moduleCategoryKey(moduleID: moduleID, category: category)
        case .swiftTypes(_, let moduleID):
            return swiftTypesKey(moduleID: moduleID)
        case .swiftType(_, let moduleID, let type):
            return swiftTypeKey(moduleID: moduleID, typeName: type.name)
        default:
            return nil
        }
    }

    private func moduleChildKey(moduleID: String) -> String { "module:\(moduleID)" }

    private func moduleCategoryKey(moduleID: String, category: ModuleSymbolCategory) -> String {
        "\(moduleChildKey(moduleID: moduleID))/\(category.rawValue)"
    }

    private func swiftTypesKey(moduleID: String) -> String { "\(moduleChildKey(moduleID: moduleID))/swift" }

    private func swiftTypeKey(moduleID: String, typeName: String) -> String {
        "\(swiftTypesKey(moduleID: moduleID))/\(typeName)"
    }

    private func moduleExpansionKey(sessionID: UUID, moduleID: String) -> String {
        "\(sessionID.uuidString)/\(moduleID)"
    }

    private func isBrowseChildKey(_ key: String) -> Bool {
        key == "browse" || key.hasSuffix("/browse")
    }

    private func threadChildKey(threadID: UInt) -> String { "thread:\(threadID)" }

    private func groupKey(sessionID: UUID, group: SessionSidebarGroup) -> String {
        "\(sessionID.uuidString)/\(groupToken(group))"
    }

    private func groupChildActionKey(sessionID: UUID, group: SessionSidebarGroup, key: String) -> String {
        "\(sessionID.uuidString)/\(groupToken(group))/\(key)"
    }

    private func groupToken(_ group: SessionSidebarGroup) -> String {
        switch group {
        case .modules: return "modules"
        case .threads: return "threads"
        }
    }

    private func deviceSubtitle(for session: LumaCore.ProcessSession) -> String {
        if session.phase == .attaching, let stage = engine?.connectionActivity.stage(for: session.deviceID) {
            return "\(stage.status)\u{2026}"
        }
        return session.deviceName
    }

    private func observeConnectionActivity() {
        guard let engine else { return }
        withObservationTracking {
            _ = engine.connectionActivity.stages
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                for session in self.sessions {
                    self.sessionDeviceLabels[session.id]?.label = self.deviceSubtitle(for: session)
                }
                self.observeConnectionActivity()
            }
        }
    }

    private func observeModuleAnalysis() {
        guard let engine else { return }
        withObservationTracking {
            _ = engine.moduleAnalysisStatuses
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                for session in self.sessions {
                    self.scheduleGroupChildrenReconcile(sessionID: session.id, group: .modules, force: true)
                }
                self.observeModuleAnalysis()
            }
        }
    }

    private func observeInstrumentFolders() {
        guard let engine else { return }
        withObservationTracking {
            _ = engine.instrumentFolderLinks
            _ = engine.instrumentFolderDrifts
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.renderCustomInstruments()
                self.observeInstrumentFolders()
            }
        }
    }

    private func observeLoadedPackages() {
        guard let engine else { return }
        withObservationTracking {
            for node in engine.processNodes {
                _ = node.loadedPackageNames
            }
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.moduleOutlines.removeAll()
                for session in self.sessions {
                    self.scheduleGroupChildrenReconcile(sessionID: session.id, group: .modules, force: true)
                }
                if case .swiftTypes = self.selection {
                    self.renderDetail()
                }
                self.observeLoadedPackages()
            }
        }
    }

    private static let sidebarRowLeadingPad = 3
    private static let sidebarChevronColumnWidth = 24
    private static let sidebarChevronToIconSpacing = 5
    private static let sidebarIconColumnWidth = 24
    private static let sidebarIconToLabelSpacing = 6
    private static let sidebarChildIconColumnWidth = 16
    static let sessionChildMarginStart = sidebarRowLeadingPad
        + sidebarChevronColumnWidth
        + sidebarChevronToIconSpacing
        + sidebarIconColumnWidth
    static let sessionGrandchildMarginStart = sessionChildMarginStart + sidebarChildIconColumnWidth

    private static func makeChildRowBox() -> (rowBox: Box, iconHost: Box) {
        let rowBox = Box(orientation: .horizontal, spacing: sidebarIconToLabelSpacing)
        rowBox.halign = .start
        rowBox.marginStart = sessionChildMarginStart
        rowBox.marginEnd = 12
        rowBox.marginTop = 2
        rowBox.marginBottom = 2
        let iconHost = makeChildIconHost()
        rowBox.append(child: iconHost)
        return (rowBox, iconHost)
    }

    private func makeDisclosureRowBox(
        expansion: SidebarExpansion,
        onToggle: @escaping () -> Void
    ) -> (rowBox: Box, iconHost: Box, chevronImage: Gtk.Image) {
        let rowBox = Box(orientation: .horizontal, spacing: 0)
        rowBox.halign = .start
        rowBox.marginStart = MainWindow.sessionChildMarginStart
            - MainWindow.sidebarChevronColumnWidth
            - MainWindow.sidebarChevronToIconSpacing
        rowBox.marginEnd = 12
        rowBox.marginTop = 2
        rowBox.marginBottom = 2

        let chevron = makeDisclosureChevron(expansion: expansion, onToggle: onToggle)
        chevron.button.setSizeRequest(width: MainWindow.sidebarChevronColumnWidth, height: -1)
        chevron.button.marginEnd = MainWindow.sidebarChevronToIconSpacing
        rowBox.append(child: chevron.button)

        let iconHost = MainWindow.makeChildIconHost()
        iconHost.marginEnd = MainWindow.sidebarIconToLabelSpacing
        rowBox.append(child: iconHost)

        return (rowBox, iconHost, chevron.image)
    }

    private static func makeParentIconHost() -> Box {
        makeFixedWidthIconHost(width: sidebarIconColumnWidth)
    }

    private static func makeChildIconHost() -> Box {
        makeFixedWidthIconHost(width: sidebarChildIconColumnWidth)
    }

    private static func makeFixedWidthIconHost(width: Int) -> Box {
        let iconHost = Box(orientation: .horizontal, spacing: 0)
        iconHost.setSizeRequest(width: width, height: -1)
        iconHost.hexpand = false
        return iconHost
    }

    private static func centerInIconHost<T: WidgetProtocol>(_ icon: T) {
        icon.hexpand = true
        icon.halign = .center
    }

    private func makeInstrumentRow(_ instrument: LumaCore.InstrumentInstance) -> ListBoxRow {
        let row = ListBoxRow()
        let descriptor = engine!.descriptor(for: instrument)
        let (rowBox, iconHost) = instrumentRowBox(instrument)
        let instrumentImage = InstrumentIconView.makeImage(for: descriptor.icon, pixelSize: 16)
        MainWindow.centerInIconHost(instrumentImage)
        iconHost.append(child: instrumentImage)
        let ilabel = Label(str: descriptor.displayName)
        ilabel.halign = .start
        rowBox.append(child: ilabel)
        if instrument.kind == .custom, let defID = UUID(uuidString: instrument.sourceIdentifier) {
            let updateMark = StoreUpdateMark(storefront: engine!.storefront, defID: defID)
            rowBox.append(child: updateMark.widget)
            instrumentUpdateMarks[instrument.id] = updateMark
        }
        let waitingMark = InstrumentWaitingMark(engine: engine!, instance: instrument)
        rowBox.append(child: waitingMark.widget)
        instrumentWaitingMarks[instrument.id] = waitingMark
        let warningHost = Box(orientation: .horizontal, spacing: 0)
        rowBox.append(child: warningHost)
        populateStatusWarning(host: warningHost, status: instrumentRuntimeStatus(for: instrument))
        instrumentRowLabels[instrument.id] = ilabel
        instrumentRowIconHosts[instrument.id] = iconHost
        instrumentRowWarningHosts[instrument.id] = warningHost
        if instrument.state == .disabled {
            rowBox.opacity = 0.3
        }
        row.set(child: rowBox)
        attachInstrumentContextMenu(row: row, anchor: rowBox, instrument: instrument)
        return row
    }

    private func instrumentRowBox(_ instrument: LumaCore.InstrumentInstance) -> (rowBox: Box, iconHost: Box) {
        guard hasSidebarChildren(instrument) else {
            return MainWindow.makeChildRowBox()
        }
        let expansion = engine?.hooksExpansion(forSessionID: instrument.sessionID, instrumentID: instrument.id) ?? .expanded
        let (rowBox, iconHost, chevronImage) = makeDisclosureRowBox(expansion: expansion) { [weak self] in
            self?.toggleHooksExpansion(sessionID: instrument.sessionID, instrumentID: instrument.id)
        }
        instrumentChevronImages[instrument.id] = chevronImage
        return (rowBox, iconHost)
    }

    private func hasSidebarChildren(_ instrument: LumaCore.InstrumentInstance) -> Bool {
        guard let engine else { return false }
        return InstrumentUIRegistry.shared.ui(for: instrument.kind).hasSidebarChildren(instrument: instrument, engine: engine)
    }

    private func toggleHooksExpansion(sessionID: UUID, instrumentID: UUID) {
        guard let engine else { return }
        let next: SidebarExpansion = engine.hooksExpansion(forSessionID: sessionID, instrumentID: instrumentID) == .expanded ? .collapsed : .expanded
        engine.setHooksExpansion(sessionID: sessionID, instrumentID: instrumentID, next)
        instrumentChevronImages[instrumentID]?.setFrom(iconName: chevronIconName(for: next))
        for (index, kind) in sessionsRowKinds.enumerated() {
            guard case .instrumentChild(let sid, let iid, _) = kind, sid == sessionID, iid == instrumentID,
                let row = sessionsList.getRowAt(index: index)
            else { continue }
            row.visible = isRowVisible(kind)
        }
    }

    private func instrumentRuntimeStatus(for instrument: LumaCore.InstrumentInstance) -> InstrumentStatus? {
        guard let node = engine?.node(forSessionID: instrument.sessionID) else { return nil }
        return node.instruments.first(where: { $0.id == instrument.id })?.status
    }

    private func makeInsightRow(_ insight: LumaCore.AddressInsight) -> ListBoxRow {
        let row = ListBoxRow()
        let (rowBox, iconHost) = MainWindow.makeChildRowBox()
        let iconName = insight.kind == .memory ? "memorychip-symbolic" : "cpu-symbolic"
        let iconImage = Gtk.Image(iconName: iconName)
        iconImage.pixelSize = 16
        MainWindow.centerInIconHost(iconImage)
        iconHost.append(child: iconImage)
        let lbl = Label(str: engine?.displayTitle(for: insight) ?? insight.anchor.displayString)
        lbl.halign = .start
        rowBox.append(child: lbl)
        insightRowLabels[insight.id] = lbl
        row.set(child: rowBox)
        attachInsightContextMenu(row: row, anchor: rowBox, insight: insight)
        return row
    }

    private func makeTraceRow(_ trace: LumaCore.ITrace) -> ListBoxRow {
        let row = ListBoxRow()
        let (rowBox, iconHost) = MainWindow.makeChildRowBox()
        let iconImage = Gtk.Image(iconName: traceIconName(for: trace))
        iconImage.pixelSize = 16
        iconImage.tooltipText = trace.failureSummary
        MainWindow.centerInIconHost(iconImage)
        traceRowIcons[trace.id] = iconImage
        iconHost.append(child: iconImage)
        let lbl = Label(str: trace.displayName)
        lbl.halign = .start
        rowBox.append(child: lbl)
        let summary = TraceRecordingSummaryLabel(trace: trace)
        summary.widget.add(cssClass: "dim-label")
        summary.widget.add(cssClass: "caption")
        summary.widget.visible = trace.isRunning
        traceRowSummaries[trace.id] = summary
        rowBox.append(child: summary.widget)
        row.set(child: rowBox)
        attachTraceContextMenu(row: row, anchor: rowBox, trace: trace)
        return row
    }

    private func traceIconName(for trace: LumaCore.ITrace) -> String {
        switch trace.status {
        case .recording: "media-record-symbolic"
        case .stopped: "system-run-symbolic"
        case .failed: "dialog-error-symbolic"
        }
    }

    private func upsertTrace(_ trace: LumaCore.ITrace) {
        var traces = tracesBySession[trace.sessionID] ?? []
        if let idx = traces.firstIndex(where: { $0.id == trace.id }) {
            traces[idx] = trace
            tracesBySession[trace.sessionID] = traces
            traceRowIcons[trace.id]?.set(name: traceIconName(for: trace))
            traceRowIcons[trace.id]?.tooltipText = trace.failureSummary
            if let summary = traceRowSummaries[trace.id] {
                summary.show(trace)
                summary.widget.visible = trace.isRunning
            }
            if let detail = currentITraceDetail, currentITraceID == trace.id {
                detail.update(with: trace)
            }
            return
        }
        traces.append(trace)
        tracesBySession[trace.sessionID] = traces
        insertChildRow(
            makeTraceRow(trace),
            kind: .itrace(sessionID: trace.sessionID, traceID: trace.id),
            sessionID: trace.sessionID
        )
    }

    private func makeSessionIcon(
        for session: LumaCore.ProcessSession,
        node: LumaCore.ProcessNode?
    ) -> Widget {
        let pixelSize = 24

        if let lastIcon = node?.processIcons.last,
            let image = IconPixbuf.makeImage(from: lastIcon, pixelSize: pixelSize)
        {
            image.add(cssClass: "luma-session-icon")
            return image
        }

        if let data = session.iconPNGData,
            let image = IconPixbuf.makeImage(fromPNGData: data, pixelSize: pixelSize)
        {
            image.add(cssClass: "luma-session-icon")
            return image
        }

        return IconPlaceholderView.make(
            seed: "\(session.deviceID)/\(session.processName)",
            displayName: session.processName,
            pixelSize: pixelSize
        )
    }

    private func attachSessionContextMenu(
        row: ListBoxRow,
        anchor: Widget,
        session: LumaCore.ProcessSession
    ) {
        let click = GestureClick()
        click.set(button: 3)
        let sessionID = session.id
        click.onPressed { [weak self, anchor] _, _, x, y in
            MainActor.assumeIsolated {
                guard let self, let current = self.sessions.first(where: { $0.id == sessionID }) else { return }
                self.presentSessionContextMenu(anchor: anchor, x: x, y: y, session: current)
            }
        }
        row.add(controller: click)
    }

    private func presentSessionContextMenu(anchor: Widget, x: Double, y: Double, session: LumaCore.ProcessSession) {
        if presentSelectionContextMenu(including: .session(session.id), anchor: anchor, x: x, y: y) { return }
        let node = engine?.node(forSessionID: session.id)
        if engine?.localUserHosts(session.id) == false {
            var hosting: [ContextMenu.Item] = []
            if engine?.canTakeHosting(session) == true {
                hosting.append(.init("Run on My Device…") { [weak self] in
                    self?.rehost(sessionID: session.id)
                })
            }
            if let sessionOptions = sessionOptionsItem(for: session) {
                hosting.append(sessionOptions)
            }
            ContextMenu.present([
                hosting,
                [.init("Delete Session", destructive: true) { [weak self] in self?.confirmDeleteSession(session) }],
            ], at: anchor, x: x, y: y)
            return
        }

        var topSection: [ContextMenu.Item] = []
        if node != nil {
            topSection.append(.init("Kill Process", destructive: true) { [weak self] in
                self?.confirmKillProcess(session: session)
            })
            topSection.append(.init("Detach Session") { [weak self] in
                if let node = self?.engine?.node(forSessionID: session.id) {
                    self?.engine?.removeNode(node)
                    self?.showToast("Detached \(session.processName)")
                }
            })
        } else if session.lastAttachedAt != nil, engine?.canTakeHosting(session) == true {
            topSection.append(.init("Reestablish…") { [weak self] in
                self?.reestablishSession(id: session.id)
            })
        }
        if let sessionOptions = sessionOptionsItem(for: session) {
            topSection.append(sessionOptions)
        }

        var armingSection: [ContextMenu.Item] = []
        if isArmed(session) {
            armingSection.append(.init("Disarm") { [weak self] in self?.disarm(sessionID: session.id) })
        } else if session.supportsArmForNextLaunch {
            armingSection.append(.init("Arm for Next Launch…") { [weak self] in self?.presentArmDialog(session: session) })
        }

        ContextMenu.present([
            topSection,
            armingSection,
            [.init("Delete Session", destructive: true) { [weak self] in self?.confirmDeleteSession(session) }],
        ], at: anchor, x: x, y: y)
    }

    private func sessionOptionsItem(for session: LumaCore.ProcessSession) -> ContextMenu.Item? {
        guard let engine, engine.canTakeHosting(session) else { return nil }
        return .init("Session Options…") { [weak self] in
            guard let self else { return }
            SessionSettingsDialog(engine: engine, session: session).present(parent: window)
        }
    }

    private func isArmed(_ session: LumaCore.ProcessSession) -> Bool {
        if case .armed = session.armingState { return true }
        return false
    }

    private func refreshDetachedIndicator(for session: LumaCore.ProcessSession) {
        guard let indicators = sessionIndicators[session.id] else { return }
        indicators.show(remoteHost: remoteHost(of: session), deviceName: session.deviceName)
        indicators.show(detachment(of: session))
    }

    private func remoteHost(of session: LumaCore.ProcessSession) -> LumaCore.CollaborationSession.UserInfo? {
        guard let engine,
              let host = session.host,
              engine.node(forSessionID: session.id) == nil,
              host.id != engine.localUserID
        else { return nil }
        return host
    }

    private func detachment(of session: LumaCore.ProcessSession) -> SessionRowIndicators.Detachment? {
        guard shouldShowDetachedIndicator(session) else { return nil }
        let label = session.kind.reestablishLabel
        if session.phase == .attaching {
            return .reestablishing(label: label)
        }
        return .detached(label: label, tint: detachedTint(for: session))
    }

    private func shouldShowDetachedIndicator(_ session: LumaCore.ProcessSession) -> Bool {
        guard let engine, engine.node(forSessionID: session.id) == nil, !isArmed(session) else { return false }
        if engine.isHostedRemotelyLive(session.id) { return false }
        if session.lastAttachedAt != nil { return true }
        if case .attach = session.kind { return true }
        return false
    }

    private func detachedTint(for session: LumaCore.ProcessSession) -> SessionRowIndicators.Tint {
        switch session.detachReason {
        case .applicationRequested:
            return .warning
        default:
            return .error
        }
    }

    private func disarm(sessionID: UUID) {
        guard let engine else { return }
        Task { @MainActor in
            await engine.disarmSession(id: sessionID)
        }
    }

    func presentArmDialog(session: LumaCore.ProcessSession) {
        guard let engine else { return }
        let initialPattern = engine.defaultArmPattern(for: session)

        let dialog = Adw.Dialog()
        dialog.set(title: "Arm for Next Launch")
        dialog.set(contentWidth: 480)

        let headerBar = Adw.HeaderBar()
        let armActionButton = Button(label: "Arm")
        armActionButton.add(cssClass: "suggested-action")
        headerBar.packEnd(child: armActionButton)

        let body = Box(orientation: .vertical, spacing: 8)
        body.marginStart = 16
        body.marginEnd = 16
        body.marginTop = 12
        body.marginBottom = 12

        let intro = Label(str: "Match the next spawn whose identifier matches this regex on \(session.deviceName).")
        intro.halign = .start
        intro.add(cssClass: "dim-label")
        intro.wrap = true
        body.append(child: intro)

        let regexEntry = Entry()
        regexEntry.text = initialPattern
        regexEntry.hexpand = true
        body.append(child: regexEntry)

        let toolbarView = Adw.ToolbarView()
        toolbarView.addTopBar(widget: headerBar)
        toolbarView.set(content: body)
        dialog.set(child: toolbarView)

        let dialogKey = ObjectIdentifier(dialog)
        MainWindow.armDialogRetainer[dialogKey] = dialog
        dialog.onClosed { _ in
            MainActor.assumeIsolated {
                MainWindow.armDialogRetainer[dialogKey] = nil
            }
        }

        let sessionID = session.id
        armActionButton.onClicked { [weak self, weak dialog, regexEntry] _ in
            MainActor.assumeIsolated {
                let pattern = regexEntry.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !pattern.isEmpty else { return }
                Task { @MainActor in
                    await self?.engine?.armSession(id: sessionID, matchPattern: pattern)
                }
                _ = dialog?.close()
            }
        }

        dialog.present(parent: window)
    }

    private static var armDialogRetainer: [ObjectIdentifier: Adw.Dialog] = [:]

    private func resumeGating(sessionID: UUID) {
        guard let engine else { return }
        Task { @MainActor in
            await engine.resumeGating(forSessionID: sessionID)
        }
    }

    private func rehost(sessionID: UUID) {
        guard let engine else { return }
        Task { @MainActor in
            let result = await engine.reHost(sessionID: sessionID)
            if case .needsUserInput(let reason, let session) = result {
                self.openTargetPicker(reusing: session, reason: reason)
            }
        }
    }

    private func attachInstrumentContextMenu(
        row: ListBoxRow,
        anchor: Widget,
        instrument: LumaCore.InstrumentInstance
    ) {
        let click = GestureClick()
        click.set(button: 3)
        click.onPressed { [weak self, anchor] _, _, x, y in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.presentInstrumentContextMenu(anchor: anchor, x: x, y: y, instrument: instrument)
            }
        }
        row.add(controller: click)
    }

    private func presentInstrumentContextMenu(
        anchor: Widget,
        x: Double,
        y: Double,
        instrument: LumaCore.InstrumentInstance
    ) {
        let row = SessionsRow.instrument(sessionID: instrument.sessionID, instrumentID: instrument.id)
        if presentSelectionContextMenu(including: row, anchor: anchor, x: x, y: y) { return }
        let toggleLabel = instrument.state == .enabled ? "Disable" : "Enable"
        ContextMenu.present([
            [.init(toggleLabel) { [weak self] in self?.toggleInstrument(instrument) }],
            [.init("Delete Instrument", destructive: true) { [weak self] in self?.confirmDeleteInstrument(instrument) }],
        ], at: anchor, x: x, y: y)
    }

    private func attachInsightContextMenu(
        row: ListBoxRow,
        anchor: Widget,
        insight: LumaCore.AddressInsight
    ) {
        let click = GestureClick()
        click.set(button: 3)
        click.onPressed { [weak self, anchor] _, _, x, y in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.presentInsightContextMenu(anchor: anchor, x: x, y: y, insight: insight)
            }
        }
        row.add(controller: click)
    }

    private func presentInsightContextMenu(
        anchor: Widget,
        x: Double,
        y: Double,
        insight: LumaCore.AddressInsight
    ) {
        guard let engine else { return }
        let row = SessionsRow.insight(sessionID: insight.sessionID, insightID: insight.id)
        if presentSelectionContextMenu(including: row, anchor: anchor, x: x, y: y) { return }
        let isAttached = engine.node(forSessionID: insight.sessionID) != nil
        ContextMenu.present([
            [.init("Rename…") { [weak self] in self?.presentRenameInsight(insight) }],
            [
                .init("Reread Bytes", enabled: isAttached) { [weak engine] in
                    Task { await engine?.rereadBytes(of: insight) }
                },
                .init("Reanalyze Module", enabled: isAttached && engine.enclosingModule(of: insight) != nil) { [weak engine] in
                    engine?.reanalyzeModule(of: insight)
                },
            ],
            [.init("Delete Insight", destructive: true) { [weak self] in self?.confirmDeleteInsight(insight) }],
        ], at: anchor, x: x, y: y)
    }

    private func presentRenameInsight(_ insight: LumaCore.AddressInsight) {
        guard let engine else { return }
        let entry = Entry()
        entry.text = engine.displayTitle(for: insight)
        entry.hexpand = true
        entry.activatesDefault = true
        entry.onMap { mapped in
            _ = mapped.grabFocus()
        }
        let dialog = Adw.AlertDialog(heading: "Rename Insight", body: insight.anchor.displayString)
        dialog.addResponse(id: "cancel", label: "_Cancel")
        dialog.addResponse(id: "rename", label: "_Rename")
        dialog.setResponseAppearance(response: "rename", appearance: .suggested)
        dialog.setDefault(response: "rename")
        dialog.setClose(response: "cancel")
        dialog.setExtra(child: entry)
        dialog.onResponse { [weak engine] _, responseID in
            MainActor.assumeIsolated {
                guard responseID == "rename" else { return }
                let trimmed = entry.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty, trimmed != engine?.displayTitle(for: insight) else { return }
                engine?.renameInsight(insight, to: trimmed)
            }
        }
        dialog.present(parent: window)
    }

    private func attachTraceContextMenu(
        row: ListBoxRow,
        anchor: Widget,
        trace: LumaCore.ITrace
    ) {
        let click = GestureClick()
        click.set(button: 3)
        click.onPressed { [weak self, anchor] _, _, x, y in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.presentTraceContextMenu(anchor: anchor, x: x, y: y, trace: trace)
            }
        }
        row.add(controller: click)
    }

    private func presentTraceContextMenu(
        anchor: Widget,
        x: Double,
        y: Double,
        trace: LumaCore.ITrace
    ) {
        let row = SessionsRow.itrace(sessionID: trace.sessionID, traceID: trace.id)
        if presentSelectionContextMenu(including: row, anchor: anchor, x: x, y: y) { return }
        ContextMenu.present([
            [.init("Delete Trace", destructive: true) { [weak self] in self?.confirmDeleteTrace(trace) }],
        ], at: anchor, x: x, y: y)
    }

    private func confirmKillProcess(session: LumaCore.ProcessSession) {
        confirmDestructive(
            message: "Kill \(session.processName)?",
            detail: "This will force-terminate the process. Any unsaved work in the target will be lost.",
            destructiveLabel: "Kill"
        ) { [weak self] in
            guard let self, let node = self.engine?.node(forSessionID: session.id) else { return }
            Task { @MainActor in
                do {
                    try await node.kill()
                    self.showToast("Killed \(session.processName)")
                } catch {
                    self.showToast("Kill failed: \(error)")
                }
            }
        }
    }

    private func presentSelectionContextMenu(including row: SessionsRow, anchor: Widget, x: Double, y: Double) -> Bool {
        let selected = selectedSessionsRows
        guard selected.count > 1, selected.contains(row), let engine else { return false }
        let removable = Self.removable(selected)
        let title = removable.map { engine.removalConfirmation(for: $0).actionTitle } ?? "Delete \(selected.count) Items"
        ContextMenu.present([
            [.init(title, destructive: true, enabled: removable != nil) { [weak self] in self?.confirmRemovalOfSelectedSessionsRows() }],
        ], at: anchor, x: x, y: y)
        return true
    }

    private var selectedSessionsRows: [SessionsRow] {
        sessionsRowKinds.indices.compactMap { index in
            sessionsList.getRowAt(index: index)?.isSelected == true ? sessionsRowKinds[index] : nil
        }
    }

    private static func removable(_ rows: [SessionsRow]) -> Set<RemovableItem>? {
        let removable = rows.compactMap(\.removable)
        guard !removable.isEmpty, removable.count == rows.count else { return nil }
        return Set(removable)
    }

    private func confirmRemovalOfSelectedSessionsRows() {
        guard let engine, let items = Self.removable(selectedSessionsRows) else { return }
        let confirmation = engine.removalConfirmation(for: items)
        confirmDestructive(
            message: confirmation.heading,
            detail: confirmation.detail,
            destructiveLabel: confirmation.actionTitle
        ) { [weak self] in
            Task { @MainActor in
                await engine.remove(items)
                guard let self else { return }
                if case .instrument(let sessionID, let instrumentID) = self.selection,
                    items.contains(.instrument(sessionID: sessionID, instrumentID: instrumentID))
                {
                    self.select(.session(sessionID))
                }
                self.showToast("Deleted \(confirmation.summary)")
            }
        }
    }

    private func confirmDeleteSession(_ session: LumaCore.ProcessSession) {
        confirmDestructive(
            message: "Delete session “\(session.processName)”?",
            detail: "This removes the session and its history from the project.",
            destructiveLabel: engine?.canRemoveFromLab(session) == true ? "Delete for Everyone in the Lab" : "Remove from This Project"
        ) { [weak self] in
            self?.engine?.deleteSession(id: session.id)
            self?.showToast("Deleted \(session.processName)")
        }
    }

    private func confirmDeleteInstrument(_ instrument: LumaCore.InstrumentInstance) {
        let title = engine?.descriptor(for: instrument).displayName ?? "Instrument"
        confirmDestructive(
            message: "Delete \"\(title)\"?",
            detail: "This removes the instrument from this session.",
            destructiveLabel: "Delete"
        ) { [weak self] in
            self?.deleteInstrument(instrument)
        }
    }

    private func confirmDeleteInsight(_ insight: LumaCore.AddressInsight) {
        confirmDestructive(
            message: "Delete insight \(engine?.displayTitle(for: insight) ?? insight.anchor.displayString)?",
            detail: nil,
            destructiveLabel: "Delete"
        ) { [weak self] in
            self?.engine?.deleteInsight(id: insight.id, sessionID: insight.sessionID)
            self?.showToast("Deleted insight")
        }
    }

    private func confirmDeleteTrace(_ trace: LumaCore.ITrace) {
        confirmDestructive(
            message: "Delete trace \(trace.displayName)?",
            detail: "This removes the recorded ITrace data from the project.",
            destructiveLabel: "Delete"
        ) { [weak self] in
            self?.engine?.deleteITrace(id: trace.id, sessionID: trace.sessionID)
            self?.showToast("Deleted trace")
        }
    }

    private func confirmDestructive(
        message: String,
        detail: String?,
        destructiveLabel: String,
        action: @escaping () -> Void
    ) {
        let dialog = Adw.AlertDialog(heading: message, body: detail)
        dialog.addResponse(id: "cancel", label: "_Cancel")
        dialog.addResponse(id: "confirm", label: destructiveLabel)
        dialog.setResponseAppearance(response: "confirm", appearance: .destructive)
        dialog.setDefault(response: "cancel")
        dialog.setClose(response: "cancel")
        dialog.onResponse { _, responseID in
            MainActor.assumeIsolated {
                if responseID == "confirm" {
                    action()
                }
            }
        }
        dialog.present(parent: window)
    }

    private func currentSelectionRowIndex() -> Int? {
        switch selection {
        case .session(let id):
            return sessionsRowKinds.firstIndex {
                if case .session(let s) = $0 { return s == id }
                return false
            }
        case .module, .moduleSymbols, .swiftTypes, .swiftType:
            guard let location = selection.moduleLocation, let key = moduleContentsKey(for: selection) else { return nil }
            let sid = location.sessionID
            return sessionsRowKinds.firstIndex {
                if case .moduleChild(let s, let k) = $0 { return s == sid && k == key }
                return false
            }
        case .thread(let sid, let threadID):
            let key = threadChildKey(threadID: threadID)
            return sessionsRowKinds.firstIndex {
                if case .threadChild(let s, let k) = $0 { return s == sid && k == key }
                return false
            }
        case .repl(let id):
            return sessionsRowKinds.firstIndex {
                if case .repl(let s) = $0 { return s == id }
                return false
            }
        case .files(let id):
            return sessionsRowKinds.firstIndex {
                if case .files(let s) = $0 { return s == id }
                return false
            }
        case .instrument(_, let id):
            return sessionsRowKinds.firstIndex {
                if case .instrument(_, let i) = $0 { return i == id }
                return false
            }
        case .instrumentComponent(_, let instrumentID, let componentID):
            guard let key = instrumentChildKeyByComponent[
                InstrumentComponentReference(instrumentID: instrumentID, componentID: componentID)
            ] else { return nil }
            return sessionsRowKinds.firstIndex {
                if case .instrumentChild(_, let iid, let k) = $0 {
                    return iid == instrumentID && k == key
                }
                return false
            }
        case .insight(_, let id):
            return sessionsRowKinds.firstIndex {
                if case .insight(_, let i) = $0 { return i == id }
                return false
            }
        case .itrace(_, let id):
            return sessionsRowKinds.firstIndex {
                if case .itrace(_, let t) = $0 { return t == id }
                return false
            }
        default:
            return nil
        }
    }

    private func renderPackages(_ snapshot: [LumaCore.InstalledPackage]) {
        installedPackages = snapshot
        packagesList.removeAll()
        for package in snapshot {
            let row = ListBoxRow()
            let content = Box(orientation: .horizontal, spacing: 8)
            content.marginStart = 12
            content.marginEnd = 12
            content.marginTop = 4
            content.marginBottom = 4
            let icon = Image(iconName: "package-x-generic-symbolic")
            content.append(child: icon)
            let textColumn = Box(orientation: .vertical, spacing: 2)
            let nameLabel = Label(str: package.name)
            nameLabel.halign = .start
            nameLabel.add(cssClass: "heading")
            textColumn.append(child: nameLabel)
            let versionLabel = Label(str: package.version)
            versionLabel.halign = .start
            versionLabel.add(cssClass: "caption")
            versionLabel.add(cssClass: "dim-label")
            textColumn.append(child: versionLabel)
            content.append(child: textColumn)
            row.set(child: content)
            ContextMenu.attach(to: row, anchor: content) { [weak self, content] x, y in
                self?.presentPackageContextMenu(anchor: content, x: x, y: y, package: package)
            }
            packagesList.append(child: row)
        }
        packagesHeaderLabel?.label = "Packages (\(snapshot.count))"
        packagesSidebarSection?.visible = !snapshot.isEmpty
    }

    private func presentPackageContextMenu(anchor: Widget, x: Double, y: Double, package: LumaCore.InstalledPackage) {
        ContextMenu.present([
            [
                .init("Remove Package", destructive: true) { [weak self] in
                    Task { @MainActor [weak self] in
                        guard let self, let engine = self.engine else { return }
                        do {
                            try await engine.removePackage(package)
                            if self.selection == .package(package.id) {
                                self.select(.notebook)
                            }
                        } catch {
                            self.showToast("Can\u{2019}t remove \(package.name): \(error.localizedDescription)")
                        }
                    }
                }
            ]
        ], at: anchor, x: x, y: y)
    }

    func managePackages() {
        openPackageSearch(anchor: installPackageButton)
    }

    private func openPackageSearch(anchor: Button) {
        guard let engine else { return }
        PackageSearchDialog.present(from: anchor, engine: engine, category: .any) { [weak self] installed in
            self?.reloadPackages()
            self?.select(.package(installed.id))
            self?.showToast("Package installed")
        }
    }

    private func refreshPackages() {
        reloadPackages()
        if case .package(let id) = selection, !installedPackages.contains(where: { $0.id == id }) {
            select(.notebook)
            notebookListBox.select(row: notebookRow)
        } else {
            renderDetail()
        }
    }

    private func reloadPackages() {
        guard let engine else { return }
        let snapshot = (try? engine.store.fetchPackagesState())?.packages ?? []
        renderPackages(snapshot)
    }

}

@MainActor
fileprivate final class InstrumentFolderExportContext {
    let window: MainWindow
    let def: LumaCore.CustomInstrumentDef

    init(window: MainWindow, def: LumaCore.CustomInstrumentDef) {
        self.window = window
        self.def = def
    }

    static func suggestedFilename(for name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let allowed = CharacterSet.alphanumerics.union(.init(charactersIn: "-_"))
        let slug = trimmed.lowercased().unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" }
        let collapsed = String(slug).split(separator: "-", omittingEmptySubsequences: true).joined(separator: "-")
        return collapsed.isEmpty ? "instrument" : collapsed
    }
}

private let instrumentFolderExportPathThunk: @convention(c) (
    UnsafePointer<CChar>?,
    UnsafeMutableRawPointer?
) -> Void = { pathPtr, userData in
    guard let userData else { return }
    let context = Unmanaged<InstrumentFolderExportContext>.fromOpaque(userData).takeRetainedValue()
    guard let pathPtr else { return }
    let path = String(cString: pathPtr)
    Task { @MainActor in
        context.window.handleInstrumentFolderExport(def: context.def, path: path)
    }
}

extension InstrumentStatus {
    var gtkIconName: String {
        switch self {
        case .incompatible:
            return "dialog-warning-symbolic"
        case .loadFailed, .reloadFailed, .configInvalid:
            return "dialog-error-symbolic"
        }
    }
}
