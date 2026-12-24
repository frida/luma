import LumaCore
import SwiftUI

struct SidebarMultipleSelection {
    var items: Set<SidebarItemID> = []
    var removal: RemovalConfirmation?
    var requestRemoval: () -> Void = {}

    func includes(_ item: SidebarItemID) -> Bool {
        items.count > 1 && items.contains(item)
    }
}

extension View {
    func sidebarContextMenu<MenuItems: View>(for item: SidebarItemID, @ViewBuilder menuItems: () -> MenuItems) -> some View {
        modifier(SidebarContextMenu(item: item, menuItems: menuItems()))
    }
}

private struct SidebarContextMenu<MenuItems: View>: ViewModifier {
    let item: SidebarItemID
    let menuItems: MenuItems

    @Environment(\.sidebarMultipleSelection) private var selection

    func body(content: Content) -> some View {
        content.contextMenu {
            if selection.includes(item) {
                SidebarMultipleSelectionMenu()
            } else {
                menuItems
            }
        }
    }
}

private struct SidebarMultipleSelectionMenu: View {
    @Environment(\.sidebarMultipleSelection) private var selection

    var body: some View {
        Button(role: .destructive) {
            selection.requestRemoval()
        } label: {
            Label(selection.removal?.actionTitle ?? "Delete \(selection.items.count) Items", systemImage: "trash")
        }
        .disabled(selection.removal == nil)
    }
}

extension SidebarItemID {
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
        default:
            return nil
        }
    }
}

private struct SidebarMultipleSelectionKey: EnvironmentKey {
    static let defaultValue = SidebarMultipleSelection()
}

extension EnvironmentValues {
    var sidebarMultipleSelection: SidebarMultipleSelection {
        get { self[SidebarMultipleSelectionKey.self] }
        set { self[SidebarMultipleSelectionKey.self] = newValue }
    }
}
