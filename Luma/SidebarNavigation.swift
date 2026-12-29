import LumaCore
import SwiftUI

@MainActor
struct SidebarNavigator {
    let history: NavigationHistory<SidebarItemID>
    let engine: Engine

    var canGoBack: Bool { history.canGoBack }
    var canGoForward: Bool { history.canGoForward }

    func goBack() {
        guard let current = engine.selectedSidebarItem,
            let place = history.goBack(from: current, skipping: { !engine.holds($0) })
        else { return }
        engine.selectedSidebarItem = place
    }

    func goForward() {
        guard let current = engine.selectedSidebarItem,
            let place = history.goForward(from: current, skipping: { !engine.holds($0) })
        else { return }
        engine.selectedSidebarItem = place
    }
}

struct SidebarNavigationTracking: ViewModifier {
    let navigator: SidebarNavigator

    func body(content: Content) -> some View {
        content
            .environment(\.navigationHistory, navigator.history)
            .focusedSceneValue(\.sidebarNavigator, navigator)
            .onChange(of: navigator.engine.selectedSidebarItem) { origin, destination in
                guard let destination else { return }
                navigator.history.didMove(from: origin, to: destination)
            }
    }
}

struct SidebarNavigationToolbar: ToolbarContent {
    let navigator: SidebarNavigator

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            Button(action: navigator.goBack) {
                Label("Back", systemImage: "chevron.backward")
            }
            .help("Back")
            .disabled(!navigator.canGoBack)

            Button(action: navigator.goForward) {
                Label("Forward", systemImage: "chevron.forward")
            }
            .help("Forward")
            .disabled(!navigator.canGoForward)
        }
    }
}

struct SidebarNavigationCommands: Commands {
    @FocusedValue(\.sidebarNavigator) private var navigator

    var body: some Commands {
        CommandMenu("Go") {
            Button("Back") { navigator?.goBack() }
                .keyboardShortcut("[", modifiers: .command)
                .disabled(navigator?.canGoBack != true)

            Button("Forward") { navigator?.goForward() }
                .keyboardShortcut("]", modifiers: .command)
                .disabled(navigator?.canGoForward != true)
        }
    }
}

extension FocusedValues {
    @Entry var sidebarNavigator: SidebarNavigator?
}

extension EnvironmentValues {
    @Entry var navigationHistory: NavigationHistory<SidebarItemID>?
}

extension Engine {
    fileprivate func holds(_ item: SidebarItemID) -> Bool {
        if let sessionID = item.sessionID, session(id: sessionID) == nil {
            return false
        }
        switch item {
        case .mission(let id):
            return missions.contains { $0.id == id }
        case .chat(let id):
            return objectChats.chat(withID: id) != nil
        case .instrument(let sessionID, let id), .instrumentComponent(let sessionID, let id, _), .instrumentChild(let sessionID, let id, _):
            return instrumentsBySession[sessionID]?.contains { $0.id == id } == true
        case .insight(let sessionID, let id):
            return insightsBySession[sessionID]?.contains { $0.id == id } == true
        case .itrace(let sessionID, let id):
            return tracesBySession[sessionID]?.contains { $0.id == id } == true
        case .package(let id):
            return installedPackages.contains { $0.id == id }
        default:
            return true
        }
    }
}
