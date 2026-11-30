import CGtk
import Gtk

extension WidgetProtocol {
    func setAccessibleLabel(_ label: String) {
        update(GTK_ACCESSIBLE_PROPERTY_LABEL, to: label)
    }

    func setAccessibleDescription(_ description: String) {
        update(GTK_ACCESSIBLE_PROPERTY_DESCRIPTION, to: description)
    }

    private func update(_ property: GtkAccessibleProperty, to text: String) {
        var value = GValue()
        g_value_init(&value, GType(64))
        g_value_set_string(&value, text)
        var property = property
        let accessible = UnsafeMutableRawPointer(widget_ptr)?.assumingMemoryBound(to: GtkAccessible.self)
        gtk_accessible_update_property_value(accessible, 1, &property, &value)
        g_value_unset(&value)
    }
}
