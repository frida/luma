import CGtk
import GIO
import GLib
import Gtk
import LumaCore

@MainActor
func installModeShortcuts(on widget: WidgetProtocol, choose: @escaping (EventStreamMode) -> Void) {
    let actions = SimpleActionGroup()
    let shortcuts = ShortcutController()
    shortcuts.set(scope: .managed)
    for mode in EventStreamMode.allCases {
        let action = SimpleAction(name: mode.rawValue, parameterType: VariantTypeRef?.none)
        action.onActivate { _, _ in
            MainActor.assumeIsolated { choose(mode) }
        }
        actions.add(action: action)
        let trigger = gtk_shortcut_trigger_parse_string(accelerator(of: mode))
        let named = gtk_named_action_new("event-mode.\(mode.rawValue)")
        shortcuts.add(shortcut: Shortcut(gtk_shortcut_new(trigger, named)))
    }
    widget.insertActionGroup(name: "event-mode", group: actions)
    widget.add(controller: shortcuts)
}

private func accelerator(of mode: EventStreamMode) -> String {
    switch mode {
    case .list: return "<Primary>1"
    case .conversations: return "<Primary>2"
    }
}
