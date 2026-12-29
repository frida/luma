import CGtk
import GIO
import GLib
import Gtk

@MainActor
struct NavigationActions {
    let back: SimpleAction
    let forward: SimpleAction

    init(on widget: WidgetProtocol, goBack: @escaping () -> Void, goForward: @escaping () -> Void) {
        back = Self.makeAction(named: "back", perform: goBack)
        forward = Self.makeAction(named: "forward", perform: goForward)

        let group = SimpleActionGroup()
        group.add(action: back)
        group.add(action: forward)
        widget.insertActionGroup(name: "navigation", group: group)

        let shortcuts = ShortcutController()
        shortcuts.set(scope: .managed)
        Self.addShortcut("<Alt>Left", activating: "navigation.back", to: shortcuts)
        Self.addShortcut("<Alt>Right", activating: "navigation.forward", to: shortcuts)
        widget.add(controller: shortcuts)
    }

    func update(canGoBack: Bool, canGoForward: Bool) {
        back.set(enabled: canGoBack)
        forward.set(enabled: canGoForward)
    }

    static func makeButtons() -> (back: Button, forward: Button) {
        (
            makeButton(iconName: "go-previous-symbolic", tooltip: "Back", action: "navigation.back"),
            makeButton(iconName: "go-next-symbolic", tooltip: "Forward", action: "navigation.forward")
        )
    }

    private static func makeAction(named name: String, perform: @escaping () -> Void) -> SimpleAction {
        let action = SimpleAction(name: name, parameterType: VariantTypeRef?.none)
        action.onActivate { _, _ in
            MainActor.assumeIsolated { perform() }
        }
        action.set(enabled: false)
        return action
    }

    private static func addShortcut(_ accelerator: String, activating action: String, to shortcuts: ShortcutController) {
        let trigger = gtk_shortcut_trigger_parse_string(accelerator)
        let named = gtk_named_action_new(action)
        shortcuts.add(shortcut: Shortcut(gtk_shortcut_new(trigger, named)))
    }

    private static func makeButton(iconName: String, tooltip: String, action: String) -> Button {
        let button = Button()
        button.set(iconName: iconName)
        button.tooltipText = tooltip
        button.set(actionName: action)
        return button
    }
}
