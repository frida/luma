import Frida
import LumaCore
import SwiftUI

let sidebarRowLeadingPad: CGFloat = 3
let sidebarChevronWidth: CGFloat = 14
let sidebarChevronToIconSpacing: CGFloat = 5
let sidebarIconToLabelSpacing: CGFloat = 6
let sidebarParentIconWidth: CGFloat = 24
let sidebarChildIconWidth: CGFloat = 16

let sidebarChildIndent: CGFloat =
    sidebarRowLeadingPad + sidebarChevronWidth + sidebarChevronToIconSpacing + sidebarParentIconWidth
let sidebarGrandchildIndent: CGFloat = sidebarChildIndent + sidebarChildIconWidth
let sidebarGreatGrandchildIndent: CGFloat = sidebarGrandchildIndent + sidebarChildIconWidth
let sidebarGreatGreatGrandchildIndent: CGFloat = sidebarGreatGrandchildIndent + sidebarChildIconWidth

private let subrowIconWidth: CGFloat = sidebarChildIconWidth

struct SidebarView: View {
    let engine: Engine
    @Binding var selection: SidebarItemID?

    var sessions: [LumaCore.ProcessSession] { engine.sessions }
    var packages: [LumaCore.InstalledPackage] { engine.installedPackages }
    var missions: [LumaCore.Mission] { engine.missions }
    var missionsExpansion: SidebarExpansion { engine.sidebarExpansion(of: .missions) }
    var chatsExpansion: SidebarExpansion { engine.sidebarExpansion(of: .chats) }

    @State private var selectedItems: Set<SidebarItemID> = []
    @State private var pendingRemoval: Set<RemovableItem> = []
    @State private var isConfirmingRemoval = false

    var body: some View {
        ScrollViewReader { proxy in
            sidebarList
                .environment(\.sidebarMultipleSelection, multipleSelection)
                .onDeleteCommand { requestRemovalOfSelection() }
                .confirmationDialog(
                    removalConfirmation.heading,
                    isPresented: $isConfirmingRemoval,
                    titleVisibility: .visible
                ) {
                    Button(removalConfirmation.actionTitle, role: .destructive) { removePending() }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    if let detail = removalConfirmation.detail {
                        Text(detail)
                    }
                }
                .onAppear {
                    selectedItems = Set([selection].compactMap { $0 })
                }
                .onChange(of: selectedItems) { oldItems, newItems in
                    followSelectedItems(from: oldItems, to: newItems)
                }
                .onChange(of: selection) { _, newSelection in
                    followSelection(newSelection)
                    ensureVisible(newSelection, using: proxy)
                }
                .onChange(of: sessions.map(\.id)) { oldIDs, newIDs in
                    let added = oldIDs.isEmpty ? [] : newIDs.filter { !oldIDs.contains($0) }
                    ensureVisible(added.last.map(SidebarItemID.session), using: proxy)
                }
        }
    }

    private var sidebarList: some View {
        List(selection: $selectedItems) {
            Section {
                SidebarNotebookRow()
                    .sidebarItemTag(SidebarItemID.notebook)
                SidebarPharoRow()
                    .sidebarItemTag(SidebarItemID.pharo)
                SidebarMissionsRow(count: missions.count, isExpanded: missionsExpansion == .expanded) {
                    engine.setSidebarExpansion(section: .missions, missionsExpansion == .expanded ? .collapsed : .expanded)
                }
                .sidebarItemTag(SidebarItemID.missions)
                ForEach(missionsExpansion == .expanded ? missions : []) { mission in
                    SidebarMissionRow(mission: mission, engine: engine, selection: $selection)
                        .sidebarItemTag(SidebarItemID.mission(mission.id))
                }
                SidebarChatsRow(chats: engine.objectChats, isExpanded: chatsExpansion == .expanded) {
                    engine.setSidebarExpansion(section: .chats, chatsExpansion == .expanded ? .collapsed : .expanded)
                }
                ForEach(chatsExpansion == .expanded ? engine.objectChats.sidebarChatIDs : [], id: \.self) { chatID in
                    SidebarChatRow(chatID: chatID, engine: engine, selection: $selection)
                        .sidebarItemTag(SidebarItemID.chat(chatID))
                }
                PatternsSidebarRows(engine: engine, selection: $selection)
            }

            Section("Sessions", isExpanded: expansionBinding(for: .sessions)) {
                ForEach(sessions) { session in
                    let node = engine.node(forSessionID: session.id)
                    let instruments = engine.instrumentsBySession[session.id] ?? []
                    let insights = engine.insightsBySession[session.id] ?? []
                    let traces = engine.tracesBySession[session.id] ?? []
                    let isExpanded = engine.sidebarExpansion(forSessionID: session.id) == .expanded

                    SidebarSessionHeaderRow(
                        session: session,
                        node: node,
                        engine: engine,
                        selection: $selection,
                        isExpanded: isExpanded,
                        onToggleExpansion: { toggleSessionExpansion(sessionID: session.id) }
                    )
                    .sidebarItemTag(SidebarItemID.session(session.id))

                    if isExpanded {
                        moduleGroup(session: session)
                        threadGroup(session: session)

                        SidebarSessionREPLRow(sessionID: session.id)
                            .sidebarItemTag(SidebarItemID.repl(session.id))
                        SidebarSessionFilesRow()
                            .sidebarItemTag(SidebarItemID.files(session.id))

                        ForEach(instruments) { instance in
                            let hasChildren = hasInstrumentChildren(instance: instance)
                            let hooksExpanded = engine.hooksExpansion(forSessionID: session.id, instrumentID: instance.id) == .expanded
                            SidebarInstrumentRow(
                                session: session,
                                node: node,
                                instance: instance,
                                engine: engine,
                                hasChildren: hasChildren,
                                isExpanded: hooksExpanded,
                                onToggle: { toggleHooksExpansion(sessionID: session.id, instrumentID: instance.id) },
                                selection: $selection
                            )
                            .sidebarItemTag(SidebarItemID.instrument(session.id, instance.id))

                            if hasChildren, hooksExpanded {
                                instrumentChildren(sessionID: session.id, instance: instance)
                            }
                        }

                        ForEach(insights.sorted(by: { $0.createdAt < $1.createdAt })) { insight in
                            SidebarInsightRow(
                                session: session,
                                insight: insight,
                                engine: engine,
                                selection: $selection
                            )
                            .sidebarItemTag(SidebarItemID.insight(session.id, insight.id))
                        }

                        ForEach(traces.sorted(by: { $0.startedAt < $1.startedAt })) { trace in
                            SidebarITraceRow(
                                session: session,
                                trace: trace,
                                engine: engine,
                                selection: $selection
                            )
                            .sidebarItemTag(SidebarItemID.itrace(session.id, trace.id))
                        }
                    }
                }

            }

            CustomInstrumentsSidebarSection(
                engine: engine,
                selection: $selection,
                isSectionExpanded: expansionBinding(for: .customInstruments)
            )

            if !packages.isEmpty {
                Section("Packages", isExpanded: expansionBinding(for: .packages)) {
                    ForEach(packages) { pkg in
                        SidebarPackageRow(package: pkg, engine: engine, selection: $selection)
                            .sidebarItemTag(SidebarItemID.package(pkg.id))
                    }
                }
            }
        }
        .listStyle(.sidebar)
    }

    private var multipleSelection: SidebarMultipleSelection {
        SidebarMultipleSelection(
            items: selectedItems,
            removal: removableSelection.map(engine.removalConfirmation(for:)),
            requestRemoval: requestRemovalOfSelection
        )
    }

    private var removalConfirmation: RemovalConfirmation {
        engine.removalConfirmation(for: pendingRemoval)
    }

    private var removableSelection: Set<RemovableItem>? {
        let removable = selectedItems.compactMap(\.removable)
        guard !removable.isEmpty, removable.count == selectedItems.count else { return nil }
        return Set(removable)
    }

    private func requestRemovalOfSelection() {
        guard let removableSelection else { return }
        pendingRemoval = removableSelection
        isConfirmingRemoval = true
    }

    private func removePending() {
        let removed = pendingRemoval
        pendingRemoval = []
        if let current = selection, Self.isRemoved(current, by: removed) {
            selection = current.sessionID.flatMap { sessionID in
                removed.contains(.session(sessionID)) ? nil : SidebarItemID.repl(sessionID)
            } ?? .notebook
        }
        Task { await engine.remove(removed) }
    }

    private static func isRemoved(_ item: SidebarItemID, by removed: Set<RemovableItem>) -> Bool {
        if let removable = item.removable, removed.contains(removable) {
            return true
        }
        return item.sessionID.map { removed.contains(.session($0)) } ?? false
    }

    private func followSelectedItems(from oldItems: Set<SidebarItemID>, to newItems: Set<SidebarItemID>) {
        let added = newItems.subtracting(oldItems)
        if newItems.count == 1 {
            selection = newItems.first
        } else if added.count == 1 {
            selection = added.first
        }
    }

    private func followSelection(_ newSelection: SidebarItemID?) {
        guard let newSelection else {
            selectedItems = []
            return
        }
        if !selectedItems.contains(newSelection) {
            selectedItems = [newSelection]
        }
    }

    private func expansionBinding(for section: SidebarSection) -> Binding<Bool> {
        Binding(
            get: { engine.sidebarExpansion(of: section) == .expanded },
            set: { engine.setSidebarExpansion(section: section, $0 ? .expanded : .collapsed) }
        )
    }

    private func ensureVisible(_ selection: SidebarItemID?, using proxy: ScrollViewProxy) {
        guard let selection else { return }
        DispatchQueue.main.async {
            proxy.scrollTo(selection, anchor: nil)
        }
    }

    @ViewBuilder
    private func moduleGroup(session: LumaCore.ProcessSession) -> some View {
        let count = session.lastKnownModules?.count ?? 0
        let isExpanded = engine.sidebarExpansion(forSessionID: session.id, group: .modules) == .expanded
        SidebarGroupHeaderRow(
            title: "Modules",
            systemImage: "shippingbox",
            count: count,
            isExpanded: isExpanded,
            onToggle: { toggleGroupExpansion(sessionID: session.id, group: .modules) }
        )
        if isExpanded, count > 0 {
            ModuleSidebarChildren(sessionID: session.id, engine: engine, selection: $selection)
        }
    }

    @ViewBuilder
    private func threadGroup(session: LumaCore.ProcessSession) -> some View {
        let count = session.lastKnownThreads?.count ?? 0
        let isExpanded = engine.sidebarExpansion(forSessionID: session.id, group: .threads) == .expanded
        SidebarGroupHeaderRow(
            title: "Threads",
            systemImage: "cpu",
            count: count,
            isExpanded: isExpanded,
            onToggle: { toggleGroupExpansion(sessionID: session.id, group: .threads) }
        )
        if isExpanded, count > 0 {
            ThreadSidebarChildren(sessionID: session.id, engine: engine, selection: $selection)
        }
    }

    private func toggleGroupExpansion(sessionID: UUID, group: SessionSidebarGroup) {
        let current = engine.sidebarExpansion(forSessionID: sessionID, group: group)
        let next: SidebarExpansion = current == .expanded ? .collapsed : .expanded
        withAnimation(.easeInOut(duration: 0.18)) {
            engine.setSidebarExpansion(sessionID: sessionID, group: group, next)
        }
    }

    private func toggleSessionExpansion(sessionID: UUID) {
        let current = engine.sidebarExpansion(forSessionID: sessionID)
        let next: SidebarExpansion = current == .expanded ? .collapsed : .expanded
        withAnimation(.easeInOut(duration: 0.18)) {
            engine.setSidebarExpansion(sessionID: sessionID, next)
        }
    }

    @ViewBuilder
    private func instrumentChildren(sessionID: UUID, instance: LumaCore.InstrumentInstance) -> some View {
        if let ui = InstrumentUIRegistry.shared.ui(for: instance) {
            ui.sidebarChildren(
                sessionID: sessionID,
                instance: instance,
                engine: engine,
                selection: $selection
            )
        }
    }

    private func hasInstrumentChildren(instance: LumaCore.InstrumentInstance) -> Bool {
        InstrumentUIRegistry.shared.ui(for: instance)?.hasSidebarChildren(instance: instance, engine: engine) ?? false
    }

    private func toggleHooksExpansion(sessionID: UUID, instrumentID: UUID) {
        let current = engine.hooksExpansion(forSessionID: sessionID, instrumentID: instrumentID)
        let next: SidebarExpansion = current == .expanded ? .collapsed : .expanded
        withAnimation(.easeInOut(duration: 0.18)) {
            engine.setHooksExpansion(sessionID: sessionID, instrumentID: instrumentID, next)
        }
    }
}


private struct SidebarNotebookRow: View {
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "book.pages")
                .frame(width: 18, alignment: .center)
            Text("Notebook")
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("sidebar.notebook")
    }
}

private struct SidebarPharoRow: View {
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "curlybraces.square")
                .frame(width: 18, alignment: .center)
            Text("Playground")
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("sidebar.pharo")
    }
}

private struct SidebarMissionsRow: View {
    let count: Int
    let isExpanded: Bool
    let onToggle: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "scope")
                .frame(width: 18, alignment: .center)
            Text("Missions")
            Spacer()
            if count > 0 {
                Text("\(count)").font(.caption).foregroundStyle(.secondary)
                SidebarSectionDisclosure(isExpanded: isExpanded, title: "missions", onToggle: onToggle)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("sidebar.missions")
    }
}

struct SidebarSectionDisclosure: View {
    let isExpanded: Bool
    let title: String
    let onToggle: () -> Void

    var body: some View {
        Button(action: onToggle) {
            Image(systemName: "chevron.right")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
                .rotationEffect(.degrees(isExpanded ? 90 : 0))
                .frame(width: sidebarChevronWidth, height: sidebarChevronWidth)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isExpanded ? "Collapse \(title)" : "Expand \(title)")
    }
}

private struct SidebarChatsRow: View {
    let chats: ObjectChats
    let isExpanded: Bool
    let onToggle: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "bubble.left.and.text.bubble.right")
                .frame(width: 18, alignment: .center)
            Text("Chats")
            Spacer()
            SidebarUnreadBadge(count: chats.unreadTotal)
            if chats.otherChatCount > 0 {
                Text("\(chats.otherChatCount)").font(.caption).foregroundStyle(.secondary)
            }
            SidebarSectionDisclosure(isExpanded: isExpanded, title: "chats", onToggle: onToggle)
        }
        .contentShape(Rectangle())
        .onTapGesture { onToggle() }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("sidebar.chats")
    }
}

private struct SidebarChatRow: View {
    let chatID: UUID
    let engine: Engine
    @Binding var selection: SidebarItemID?

    @State private var isRenaming = false
    @State private var renameDraft = ""
    @State private var isDeleting = false

    @Environment(\.errorPresenter) private var errorPresenter

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: chatID == chats.conversationID ? "person.2" : "bubble.left")
                .foregroundStyle(.secondary)
                .frame(width: subrowIconWidth)
            VStack(alignment: .leading, spacing: 1) {
                Text(chat.map(chats.displayTitle(of:)) ?? "Project Chat")
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(chat.map(about(of:)) ?? "Project")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let last = chats.thread(of: chatID).messages.last {
                    Text("\(speaker(of: last)) · \(last.createdAt.formatted(date: .omitted, time: .shortened))")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            SidebarUnreadBadge(count: chats.unreadCount(in: chatID))
        }
        .padding(.leading, sidebarChildIndent)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("sidebar.chat.\(chatID.uuidString)")
        .contextMenu {
            if let chat, chatID != chats.conversationID {
                menuItems(chat)
            }
            if chats.unreadCount(in: chatID) > 0 {
                Button {
                    chats.markRead(chatID)
                } label: {
                    Label("Mark as Read", systemImage: "envelope.open")
                }
            }
        }
        .alert("Rename chat", isPresented: $isRenaming) {
            TextField("Title", text: $renameDraft)
            Button("Save") { rename() }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Delete this chat?", isPresented: $isDeleting, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { Task { await delete() } }
            Button("Cancel", role: .cancel) {}
        }
    }

    @ViewBuilder
    private func menuItems(_ chat: ObjectChat) -> some View {
        let subject = chats.subject(of: chat)
        Button {
            showSubject(subject)
        } label: {
            Label("Show Subject", systemImage: "scope")
        }
        .disabled(subjectUnavailable(subject))
        Divider()
        Button {
            renameDraft = chats.displayTitle(of: chat)
            isRenaming = true
        } label: {
            Label("Rename\u{2026}", systemImage: "pencil")
        }
        .disabled(!chats.canRename(chatID))
        Button(role: .destructive) {
            isDeleting = true
        } label: {
            Label("Delete", systemImage: "trash")
        }
        .disabled(!chats.canDelete(chatID))
    }

    private func subjectUnavailable(_ subject: ObjectChatSubjectPlace) -> Bool {
        switch subject {
        case .instruction(let place):
            place.unavailableReason != nil
        case .trace(let place):
            place.unavailableReason != nil
        case .project, .object:
            false
        }
    }

    private func showSubject(_ subject: ObjectChatSubjectPlace) {
        do {
            try engine.showSubject(subject)
        } catch {
            errorPresenter.present("Can’t show the subject", error.localizedDescription)
        }
    }

    private func rename() {
        let title = renameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        chats.rename(chatID, to: title)
    }

    private func delete() async {
        if selection == .chat(chatID) {
            selection = .chat(chats.conversationID)
        }
        do {
            try await chats.delete(chatID)
        } catch {
            errorPresenter.present("Can’t delete the chat", error.localizedDescription)
        }
    }

    private var chats: ObjectChats {
        engine.objectChats
    }

    private var chat: ObjectChat? {
        chats.chat(withID: chatID)
    }

    private func about(of chat: ObjectChat) -> String {
        switch chats.subject(of: chat) {
        case .project:
            "Project"
        case .instruction(let place):
            [place.anchor.displayString, place.sessionName].compactMap { $0 }.joined(separator: " · ")
        case .object(_, let label):
            if case .object(_, _, _, let className, _, _) = chat.subject { "\(className) · \(label)" } else { label }
        case .trace(let place):
            [place.address.map(HexAddress.string), place.traceName, place.sessionName].compactMap { $0 }.joined(separator: " · ")
        }
    }

    private func speaker(of message: ObjectChatMessage) -> String {
        switch message.role {
        case .assistant: "Assistant"
        case .user: chats.isMine(message) ? "You" : message.author?.name ?? "You"
        }
    }
}

extension ObjectChats {
    fileprivate var sidebarChatIDs: [UUID] {
        [conversationID] + listed.map(\.id).filter { $0 != conversationID }
    }

    var unreadTotal: Int {
        sidebarChatIDs.reduce(0) { $0 + unreadCount(in: $1) }
    }
}

private struct SidebarUnreadBadge: View {
    let count: Int

    var body: some View {
        if count > 0 {
            Text("\(count)")
                .font(.caption2.bold())
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(.red, in: Capsule())
                .foregroundStyle(.white)
                .accessibilityLabel("\(count) unread")
        }
    }
}

private struct SidebarMissionRow: View {
    let mission: LumaCore.Mission
    let engine: Engine
    @Binding var selection: SidebarItemID?

    @State private var isShowingDeleteConfirmation = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: iconName)
                .foregroundStyle(iconColor)
                .frame(width: subrowIconWidth)
            Text(displayTitle)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 0)
        }
        .padding(.leading, sidebarChildIndent)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("sidebar.mission.\(mission.id.uuidString)")
        .contextMenu {
            Button(role: .destructive) {
                isShowingDeleteConfirmation = true
            } label: {
                Label("Delete Mission", systemImage: "trash")
            }
            .disabled(!engine.canDelete(missionID: mission.id))
            .help(
                engine.canDelete(missionID: mission.id)
                    ? "Delete this mission"
                    : "Only the member who started this mission, or a lab owner, can delete it")
        }
        .confirmationDialog(
            "Delete Mission?",
            isPresented: $isShowingDeleteConfirmation,
            titleVisibility: .visible
        ) {
            Button("Delete Mission", role: .destructive) { deleteMission() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This will remove the mission and all of its turns, tool calls, and findings.")
        }
    }

    private func deleteMission() {
        if selection == .mission(mission.id) {
            selection = .missions
        }
        engine.deleteMission(missionID: mission.id)
    }

    private var displayTitle: String {
        if let title = mission.title, !title.isEmpty { return title }
        return mission.goalText.isEmpty ? "(untitled mission)" : mission.goalText
    }

    private var iconName: String {
        switch mission.status {
        case .running, .drafting: return "circle.dotted"
        case .awaitingApproval: return "hourglass"
        case .paused: return "pause.circle"
        case .completed: return "checkmark.circle.fill"
        case .failed: return "xmark.octagon"
        case .cancelled: return "stop.circle"
        }
    }

    private var iconColor: Color {
        switch mission.status {
        case .running: return .blue
        case .awaitingApproval: return .orange
        case .completed: return .green
        case .failed: return .red
        default: return .secondary
        }
    }
}

struct SidebarDisclosure: View {
    let isExpanded: Bool
    var canToggle: Bool = true
    var indent: CGFloat = sidebarChildIndent
    let onToggle: () -> Void

    var body: some View {
        chevron
            .padding(.leading, indent - sidebarChevronWidth - sidebarChevronToIconSpacing)
            .padding(.trailing, sidebarChevronToIconSpacing)
    }

    @ViewBuilder
    private var chevron: some View {
        if canToggle {
            Button(action: onToggle) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    .frame(width: sidebarChevronWidth, height: sidebarChevronWidth)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        } else {
            Color.clear.frame(width: sidebarChevronWidth, height: sidebarChevronWidth)
        }
    }
}

private struct SidebarGroupHeaderRow: View {
    let title: String
    let systemImage: String
    let count: Int
    let isExpanded: Bool
    let onToggle: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            SidebarDisclosure(isExpanded: isExpanded, onToggle: onToggle)
                .accessibilityLabel(isExpanded ? "Collapse \(title)" : "Expand \(title)")

            Image(systemName: systemImage)
                .frame(width: sidebarChildIconWidth, alignment: .center)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .padding(.trailing, sidebarIconToLabelSpacing)

            Text(title)
                .font(.callout)
            Spacer()
            if count > 0 {
                Text("\(count)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .onTapGesture { onToggle() }
    }
}

private struct SidebarSessionHeaderRow: View {
    let session: LumaCore.ProcessSession
    let node: LumaCore.ProcessNode?
    let engine: Engine
    @Binding var selection: SidebarItemID?
    let isExpanded: Bool
    let onToggleExpansion: () -> Void

    @Environment(TargetPicker.self) private var picker

    @State private var isShowingConfirmation = false
    @State private var confirmationTitle: String = ""
    @State private var confirmationMessage: String?
    @State private var confirmationDestructiveLabel: String = "Confirm"
    @State private var pendingConfirmation: (() -> Void)?

    @State private var isShowingArmPrompt = false
    @State private var armPatternDraft: String = ""

    @State private var isShowingSessionOptions = false

    var body: some View {
        HStack(spacing: 0) {
            Button(action: onToggleExpansion) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    .frame(width: sidebarChevronWidth, height: sidebarChevronWidth)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.leading, sidebarRowLeadingPad)
            .padding(.trailing, sidebarChevronToIconSpacing)
            .accessibilityLabel(isExpanded ? "Collapse session" : "Expand session")

            iconView
                .frame(width: sidebarParentIconWidth, height: sidebarParentIconWidth)
                .padding(.trailing, sidebarIconToLabelSpacing)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(displayProcessName).font(.headline)
                    if isArmed {
                        Image(systemName: "scope")
                            .font(.caption2)
                            .help("Armed for next matching launch")
                    }
                }
                if session.phase == .attaching, let stage = engine.connectionActivity.stage(for: session.deviceID) {
                    Text("\(stage.status)…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text(displayDeviceName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            hostBadge

            if isDetached {
                detachedIndicator
            }
        }
        .padding(.vertical, 4)
        .sidebarContextMenu(for: .session(session.id)) {
            if !engine.localUserHosts(session.id) {
                if engine.canTakeHosting(session) {
                    Button {
                        rehost()
                    } label: {
                        Label("Run on My Device…", systemImage: "rectangle.connected.to.line.below")
                    }

                    sessionOptionsMenuButton
                }
            } else if let node {
                Button(role: .destructive) {
                    presentConfirmation(
                        title: "Kill Process?",
                        message: "This will force-terminate \"\(displayProcessName)\".",
                        destructiveLabel: "Kill Process"
                    ) { killProcess() }
                } label: {
                    Label("Kill Process", systemImage: "xmark.circle")
                }

                Button {
                    engine.removeNode(node)
                } label: {
                    Label("Detach Session", systemImage: "bolt.slash")
                }

                Divider()

                sessionOptionsMenuButton
                armingMenuButton

                Divider()

                deleteSessionButton
            } else {
                if session.lastAttachedAt != nil, engine.canTakeHosting(session) {
                    Button {
                        reestablish()
                    } label: {
                        Label("\(session.kind.reestablishLabel)…", systemImage: "arrow.clockwise")
                    }
                }

                sessionOptionsMenuButton
                armingMenuButton

                Divider()

                deleteSessionButton
            }
        }
        .confirmationDialog(
            confirmationTitle,
            isPresented: $isShowingConfirmation,
            titleVisibility: .visible
        ) {
            Button(confirmationDestructiveLabel, role: .destructive) {
                pendingConfirmation?()
                pendingConfirmation = nil
            }
            Button("Cancel", role: .cancel) {
                pendingConfirmation = nil
            }
        } message: {
            if let confirmationMessage { Text(confirmationMessage) }
        }
        .alert("Arm for Next Launch", isPresented: $isShowingArmPrompt) {
            TextField("Identifier regex", text: $armPatternDraft)
                .disableAutocorrection(true)
            Button("Arm") { commitArm() }
                .disabled(armPatternDraft.trimmingCharacters(in: .whitespaces).isEmpty)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Match the next spawn whose identifier matches this regex on \(session.deviceName).")
        }
        .sheet(isPresented: $isShowingSessionOptions) {
            SessionSettingsSheet(engine: engine, session: session)
        }
    }

    @ViewBuilder
    private var sessionOptionsMenuButton: some View {
        if engine.canTakeHosting(session) {
            Button {
                isShowingSessionOptions = true
            } label: {
                Label("Session Options…", systemImage: "slider.horizontal.3")
            }
        }
    }

    @ViewBuilder
    private var armingMenuButton: some View {
        if isArmed {
            Button {
                disarm()
            } label: {
                Label("Disarm", systemImage: "scope")
            }
        } else if session.supportsArmForNextLaunch {
            Button {
                presentArmPrompt()
            } label: {
                Label("Arm for Next Launch…", systemImage: "scope")
            }
        }
    }

    private var isArmed: Bool {
        if case .armed = session.armingState { return true }
        return false
    }

    private var isDetached: Bool {
        guard node == nil, !isArmed else { return false }
        if isHostedRemotelyLive { return false }
        if session.lastAttachedAt != nil { return true }
        if case .attach = session.kind { return true }
        return false
    }

    private var isHostedRemotelyLive: Bool {
        engine.isHostedRemotelyLive(session.id)
    }

    @ViewBuilder
    private var detachedIndicator: some View {
        if session.phase == .attaching {
            ProgressView()
                .controlSize(.small)
                .help(session.kind.inProgressLabel)
        } else {
            Button(action: reestablish) {
                Image(systemName: "arrow.clockwise.circle.fill")
                    .font(.system(size: 14))
                    .foregroundStyle(detachedTint)
            }
            .buttonStyle(.plain)
            .help("\(session.kind.reestablishLabel)")
        }
    }

    private var detachedTint: Color {
        switch session.detachReason {
        case .applicationRequested:
            return .orange
        default:
            return .red
        }
    }

    private func presentArmPrompt() {
        armPatternDraft = engine.defaultArmPattern(for: session)
        isShowingArmPrompt = true
    }

    private func commitArm() {
        let pattern = armPatternDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !pattern.isEmpty else { return }
        let sessionID = session.id
        Task { @MainActor in
            await engine.armSession(id: sessionID, matchPattern: pattern)
        }
    }

    private func disarm() {
        let sessionID = session.id
        Task { @MainActor in
            await engine.disarmSession(id: sessionID)
        }
    }

    private var displayProcessName: String { node?.processName ?? session.processName }
    private var displayDeviceName: String { node?.deviceName ?? session.deviceName }

    @ViewBuilder
    private var iconView: some View {
        if let data = session.iconPNGData {
            Icon.png(data: Array(data)).swiftUIImage
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .cornerRadius(4)
        } else {
            IconPlaceholderView(
                seed: placeholderSeed,
                displayName: displayProcessName,
                cornerRadius: 4
            )
        }
    }

    @ViewBuilder
    private var hostBadge: some View {
        if let host = session.host,
           !engine.isHostingNode(session.id),
           host.id != engine.collaboration.localUser?.id
        {
            UserAvatarView(user: host, size: 16)
                .help("Hosted by @\(host.id) on \(session.deviceName)")
        }
    }

    private var placeholderSeed: String {
        "\(session.deviceID)/\(displayProcessName)"
    }

    private func reestablish() {
        Task { @MainActor in
            let result: Engine.ReestablishResult
            if localUserOwnsHost {
                result = await engine.reestablishSession(id: session.id)
            } else {
                result = await engine.reHost(sessionID: session.id)
            }
            if case .needsUserInput(let reason, let session) = result {
                picker.context = .reestablish(session: session, reason: reason)
            }
        }
    }

    private func rehost() {
        Task { @MainActor in
            let result = await engine.reHost(sessionID: session.id)
            if case .needsUserInput(let reason, let session) = result {
                picker.context = .reestablish(session: session, reason: reason)
            }
        }
    }

    private var localUserOwnsHost: Bool {
        guard let host = session.host else { return true }
        return host.id == engine.collaboration.localUser?.id
    }

    private func killProcess() {
        guard let node else { return }
        Task { @MainActor in
            do { try await node.kill() } catch {
                engine.updateSession(id: session.id) { $0.lastError = error.localizedDescription }
            }
        }
    }

    private func deleteSession() {
        let sessionID = session.id

        engine.deleteSession(id: sessionID)

        switch selection {
        case .session(let id) where id == sessionID,
            .repl(let id) where id == sessionID,
            .instrument(let id, _) where id == sessionID,
            .insight(let id, _) where id == sessionID,
            .itrace(let id, _) where id == sessionID:
            selection = .notebook
        default:
            break
        }
    }

    private var deleteSessionButton: some View {
        Button(role: .destructive) {
            presentConfirmation(
                title: "Delete Session?",
                message: "This will remove the session and its history.",
                destructiveLabel: engine.canRemoveFromLab(session) ? "Delete for Everyone in the Lab" : "Remove from This Project"
            ) { deleteSession() }
        } label: {
            Label("Delete Session", systemImage: "trash")
        }
    }

    private func presentConfirmation(
        title: String,
        message: String? = nil,
        destructiveLabel: String,
        action: @escaping () -> Void
    ) {
        confirmationTitle = title
        confirmationMessage = message
        confirmationDestructiveLabel = destructiveLabel
        pendingConfirmation = action
        isShowingConfirmation = true
    }
}

private struct SidebarSessionREPLRow: View {
    let sessionID: UUID
    private let iconWidth: CGFloat = 16

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "terminal")
                .frame(width: iconWidth, alignment: .center)
                .font(.system(size: 12))
            Text("REPL")
            Spacer()
        }
        .font(.callout)
        .padding(.leading, sidebarChildIndent)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("sidebar.repl")
    }
}

private struct SidebarSessionFilesRow: View {
    private let iconWidth: CGFloat = 16

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "folder")
                .frame(width: iconWidth, alignment: .center)
                .font(.system(size: 12))
            Text("Files")
            Spacer()
        }
        .font(.callout)
        .padding(.leading, sidebarChildIndent)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("sidebar.files")
    }
}

private struct SidebarInstrumentRow: View {
    let session: LumaCore.ProcessSession
    let node: LumaCore.ProcessNode?
    let instance: LumaCore.InstrumentInstance
    let engine: Engine
    let hasChildren: Bool
    let isExpanded: Bool
    let onToggle: () -> Void
    @Binding var selection: SidebarItemID?

    @State private var isShowingDeleteConfirm = false

    var body: some View {
        HStack(spacing: 0) {
            SidebarDisclosure(isExpanded: isExpanded, canToggle: hasChildren, onToggle: onToggle)

            InstrumentIconView(icon: descriptor.icon, pointSize: 12)
                .frame(width: subrowIconWidth, alignment: .center)
                .padding(.trailing, sidebarIconToLabelSpacing)
            Text(descriptor.displayName)
            if let status = runtimeStatus {
                InstrumentStatusIndicator(status: status)
                    .padding(.leading, 6)
            }
            if let approvalWait {
                Image(systemName: "hourglass")
                    .font(.system(size: 10))
                    .foregroundStyle(.orange)
                    .padding(.leading, 6)
                    .help(approvalWait)
                    .accessibilityLabel(approvalWait)
            }
            if let newerItem = engine.storefront.newerItem(forInstrument: instance) {
                StoreUpdateMark(item: newerItem)
                    .padding(.leading, 6)
                    .accessibilityIdentifier("sidebar.instrumentUpdate.\(instance.id.uuidString)")
            }
            Spacer()
        }
        .font(.callout)
        .contentShape(Rectangle())
        .opacity(instance.state == .enabled ? 1 : 0.3)
        .sidebarContextMenu(for: .instrument(session.id, instance.id)) {
            Button {
                let newState: LumaCore.InstrumentState = instance.state == .enabled ? .disabled : .enabled
                Task { @MainActor in
                    await engine.setInstrumentState(instance, state: newState)
                }
            } label: {
                Label(
                    instance.state == .enabled ? "Disable" : "Enable",
                    systemImage: instance.state == .enabled ? "pause.circle" : "play.circle"
                )
            }

            Divider()

            Button(role: .destructive) {
                isShowingDeleteConfirm = true
            } label: {
                Label("Delete Instrument", systemImage: "trash")
            }
        }
        .confirmationDialog(
            "Delete \"\(descriptor.displayName)\"?",
            isPresented: $isShowingDeleteConfirm,
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                deleteInstrument()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes the instrument from this session.")
        }
    }

    private var descriptor: InstrumentDescriptor {
        engine.descriptor(for: instance)
    }

    private var runtimeStatus: InstrumentStatus? {
        node?.instruments.first(where: { $0.id == instance.id })?.status
    }

    private var approvalWait: String? {
        engine.gate(of: instance).waitingLabel
    }

    private func deleteInstrument() {
        Task {
            await engine.removeInstrument(instance)
        }

        if selection == .instrument(session.id, instance.id) {
            selection = .repl(session.id)
        }
    }
}

private struct SidebarInsightRow: View {
    let session: LumaCore.ProcessSession
    let insight: LumaCore.AddressInsight
    let engine: Engine
    @Binding var selection: SidebarItemID?

    @State private var isRenaming = false
    @State private var renameDraft = ""

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: insight.kind == .memory ? "memorychip" : "cpu")
                .frame(width: subrowIconWidth, alignment: .center)
                .font(.system(size: 12))
            Text(engine.displayTitle(for: insight))
            Spacer()
        }
        .font(.callout)
        .contentShape(Rectangle())
        .padding(.leading, sidebarChildIndent)
        .help(insight.anchor.displayString)
        .sidebarContextMenu(for: .insight(session.id, insight.id)) {
            Button {
                renameDraft = engine.displayTitle(for: insight)
                isRenaming = true
            } label: {
                Label("Rename…", systemImage: "pencil")
            }
            Divider()
            Button {
                Task { await engine.rereadBytes(of: insight) }
            } label: {
                Label("Reread Bytes", systemImage: "arrow.clockwise")
            }
            .disabled(!isAttached)
            Button {
                engine.reanalyzeModule(of: insight)
            } label: {
                Label("Reanalyze Module", systemImage: "arrow.triangle.2.circlepath")
            }
            .disabled(!isAttached || engine.enclosingModule(of: insight) == nil)
            Divider()
            Button(role: .destructive) {
                deleteInsight()
            } label: {
                Label("Delete Insight", systemImage: "trash")
            }
        }
        .alert("Rename Insight", isPresented: $isRenaming) {
            TextField("Name", text: $renameDraft)
            Button("Save") {
                let trimmed = renameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty, trimmed != engine.displayTitle(for: insight) else { return }
                engine.renameInsight(insight, to: trimmed)
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var isAttached: Bool {
        engine.node(forSessionID: session.id) != nil
    }

    private func deleteInsight() {
        try? engine.store.deleteInsight(id: insight.id)

        if selection == .insight(session.id, insight.id) {
            selection = .repl(session.id)
        }
    }
}

private struct SidebarITraceRow: View {
    let session: LumaCore.ProcessSession
    let trace: LumaCore.ITrace
    let engine: Engine
    @Binding var selection: SidebarItemID?

    @State private var isShowingDeleteConfirm = false

    var body: some View {
        HStack(spacing: 6) {
            TraceStatusSymbol(status: trace.status)
                .frame(width: subrowIconWidth, alignment: .center)
                .font(.system(size: 12))
            Text(trace.displayName)
            switch trace.status {
            case .recording:
                TraceRecordingSummary(trace: trace)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            case .failed:
                Text("Failed")
                    .font(.caption)
                    .foregroundStyle(.red)
                    .help(trace.failureSummary ?? "")
            case .stopped:
                EmptyView()
            }
            Spacer()
        }
        .font(.callout)
        .contentShape(Rectangle())
        .padding(.leading, sidebarChildIndent)
        .sidebarContextMenu(for: .itrace(session.id, trace.id)) {
            Button(role: .destructive) {
                isShowingDeleteConfirm = true
            } label: {
                Label("Delete Trace", systemImage: "trash")
            }
        }
        .confirmationDialog(
            "Delete trace \(trace.displayName)?",
            isPresented: $isShowingDeleteConfirm,
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                deleteTrace()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes the recorded ITrace data from the project.")
        }
    }

    private func deleteTrace() {
        engine.deleteITrace(id: trace.id, sessionID: session.id)
        if selection == .itrace(session.id, trace.id) {
            selection = .repl(session.id)
        }
    }
}


private struct SidebarPackageRow: View {
    let package: LumaCore.InstalledPackage
    let engine: Engine
    @Binding var selection: SidebarItemID?

    @Environment(\.errorPresenter) private var errorPresenter

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "shippingbox")
            VStack(alignment: .leading, spacing: 2) {
                Text(package.name)
                    .font(.headline)
                Text(package.version)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.vertical, 2)
        .contextMenu {
            Button(role: .destructive) {
                Task { await remove() }
            } label: {
                Label("Remove Package", systemImage: "trash")
            }
        }
    }

    private func remove() async {
        do {
            try await engine.removePackage(package)
            if selection == .package(package.id) {
                selection = .notebook
            }
        } catch {
            errorPresenter.present("Can’t remove \(package.name)", error.localizedDescription)
        }
    }
}


extension View {
    func sidebarItemTag(_ id: SidebarItemID) -> some View {
        tag(id).id(id)
    }
}
