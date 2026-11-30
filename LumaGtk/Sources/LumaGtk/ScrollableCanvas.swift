import CGtk
import Foundation
import Gtk

@MainActor
final class ScrollableCanvas {
    let widget: WidgetRef
    var onDraw: (UnsafeMutablePointer<GtkSnapshot>, Double, Double) -> Void = { _, _, _ in }
    var onScrolled: () -> Void = {}
    var onResized: () -> Void = {}
    var onStyleChanged: () -> Void = {}

    private(set) var hadjustment: AdjustmentRef?
    private(set) var vadjustment: AdjustmentRef?
    private var adjustmentHandlers: [Axis: Int] = [:]
    private var policies: [Axis: GtkScrollablePolicy] = [.horizontal: GTK_SCROLL_MINIMUM, .vertical: GTK_SCROLL_MINIMUM]
    private var contentWidth = 0.0
    private var contentHeight = 0.0

    private enum Axis: guint {
        case horizontal = 1
        case vertical = 2
    }

    init(accessibleRole: GtkAccessibleRole) {
        let handle = UnsafeMutablePointer<GtkWidget>(OpaquePointer(Self.makeInstance(role: accessibleRole)))
        widget = WidgetRef(raw: handle)
        g_object_set_qdata(Self.object(handle), Self.quark, Unmanaged.passUnretained(self).toOpaque())
        gtk_widget_set_focusable(handle, 1)
        gtk_widget_set_overflow(handle, GTK_OVERFLOW_HIDDEN)
    }

    isolated deinit {
        g_object_set_qdata(Self.object(widget.widget_ptr), Self.quark, nil)
        for axis in [Axis.horizontal, .vertical] {
            release(adjustment(along: axis), along: axis)
        }
        g_object_unref(widget.widget_ptr)
    }

    var viewport: (x: Double, y: Double, width: Double, height: Double) {
        (hadjustment?.value ?? 0, vadjustment?.value ?? 0, Double(widget.width), Double(widget.height))
    }

    func setContentSize(width: Double, height: Double) {
        guard width != contentWidth || height != contentHeight else { return }
        contentWidth = width
        contentHeight = height
        configureAdjustments()
    }

    func scroll(toX x: Double? = nil, y: Double? = nil) {
        if let x, let hadjustment {
            hadjustment.value = x
        }
        if let y, let vadjustment {
            vadjustment.value = y
        }
    }

    func queueDraw() {
        widget.queueDraw()
    }

    private func configureAdjustments() {
        configure(hadjustment, content: contentWidth, page: Double(widget.width))
        configure(vadjustment, content: contentHeight, page: Double(widget.height))
    }

    private func configure(_ adjustment: AdjustmentRef?, content: Double, page: Double) {
        guard let adjustment else { return }
        let upper = max(content, page)
        adjustment.configure(
            value: min(adjustment.value, upper - page), lower: 0, upper: upper, stepIncrement: page * 0.1, pageIncrement: page * 0.9,
            pageSize: page)
    }

    private func adopt(_ pointer: UnsafeMutablePointer<GtkAdjustment>?, along axis: Axis) {
        release(adjustment(along: axis), along: axis)
        let adjustment = AdjustmentRef(
            raw: pointer.map { UnsafeMutableRawPointer($0) } ?? UnsafeMutableRawPointer(gtk_adjustment_new(0, 0, 0, 0, 0, 0)))
        _ = g_object_ref_sink(adjustment.ptr)
        adjustmentHandlers[axis] = adjustment.onValueChanged { [weak self] _ in
            MainActor.assumeIsolated {
                self?.widget.queueDraw()
                self?.onScrolled()
            }
        }
        switch axis {
        case .horizontal: hadjustment = adjustment
        case .vertical: vadjustment = adjustment
        }
        configureAdjustments()
    }

    private func adjustment(along axis: Axis) -> AdjustmentRef? {
        switch axis {
        case .horizontal: return hadjustment
        case .vertical: return vadjustment
        }
    }

    private func release(_ adjustment: AdjustmentRef?, along axis: Axis) {
        guard let adjustment, let handler = adjustmentHandlers.removeValue(forKey: axis) else { return }
        adjustment.signalHandlerDisconnect(handlerID: handler)
        g_object_unref(adjustment.ptr)
    }

    private func set(_ id: guint, from value: UnsafePointer<GValue>) {
        switch id {
        case Axis.horizontal.rawValue, Axis.vertical.rawValue:
            adopt(g_value_get_object(value).map { $0.assumingMemoryBound(to: GtkAdjustment.self) }, along: Axis(rawValue: id)!)
        default:
            policies[Axis(rawValue: id - 2)!] = GtkScrollablePolicy(rawValue: UInt32(g_value_get_enum(value)))
        }
    }

    private func get(_ id: guint, into value: UnsafeMutablePointer<GValue>) {
        switch id {
        case Axis.horizontal.rawValue:
            g_value_set_object(value, hadjustment?.ptr)
        case Axis.vertical.rawValue:
            g_value_set_object(value, vadjustment?.ptr)
        default:
            g_value_set_enum(value, gint(policies[Axis(rawValue: id - 2)!]!.rawValue))
        }
    }

    private static let quark = g_quark_from_static_string("luma-scrollable-canvas")

    private static func object(_ pointer: UnsafeMutableRawPointer) -> UnsafeMutablePointer<GObject> {
        pointer.assumingMemoryBound(to: GObject.self)
    }

    private static func canvas(_ pointer: UnsafeMutableRawPointer?) -> ScrollableCanvas? {
        g_object_get_qdata(object(pointer!), quark).map { Unmanaged<ScrollableCanvas>.fromOpaque($0).takeUnretainedValue() }
    }

    private static func makeInstance(role: GtkAccessibleRole) -> UnsafeMutableRawPointer {
        var value = GValue()
        g_value_init(&value, gtk_accessible_role_get_type())
        g_value_set_enum(&value, gint(role.rawValue))
        defer { g_value_unset(&value) }
        return withUnsafePointer(to: value) { valuePointer in
            "accessible-role".withCString { name in
                var names: [UnsafePointer<CChar>?] = [name]
                return UnsafeMutableRawPointer(g_object_new_with_properties(gtype, 1, &names, valuePointer))!
            }
        }
    }

    nonisolated(unsafe) private static var parentClass: UnsafeMutablePointer<GtkWidgetClass>!

    private static let gtype: GType = {
        var query = GTypeQuery()
        g_type_query(gtk_widget_get_type(), &query)
        var info = GTypeInfo(
            class_size: guint16(query.class_size), base_init: nil, base_finalize: nil, class_init: classInit, class_finalize: nil,
            class_data: nil, instance_size: guint16(query.instance_size), n_preallocs: 0, instance_init: nil, value_table: nil)
        let type = g_type_register_static(gtk_widget_get_type(), "LumaScrollableCanvas", &info, GTypeFlags(rawValue: 0))
        var scrollable = GInterfaceInfo(interface_init: nil, interface_finalize: nil, interface_data: nil)
        g_type_add_interface_static(type, gtk_scrollable_get_type(), &scrollable)
        return type
    }()

    private static let classInit: GClassInitFunc = { klass, _ in
        parentClass = g_type_class_peek_parent(klass)!.assumingMemoryBound(to: GtkWidgetClass.self)
        let objectClass = klass!.assumingMemoryBound(to: GObjectClass.self)
        objectClass.pointee.set_property = { instance, id, value, _ in
            nonisolated(unsafe) let instance = instance
            nonisolated(unsafe) let value = value
            MainActor.assumeIsolated { canvas(instance)?.set(id, from: value!) }
        }
        objectClass.pointee.get_property = { instance, id, value, _ in
            nonisolated(unsafe) let instance = instance
            nonisolated(unsafe) let value = value
            MainActor.assumeIsolated { canvas(instance)?.get(id, into: value!) }
        }
        g_object_class_override_property(objectClass, 1, "hadjustment")
        g_object_class_override_property(objectClass, 2, "vadjustment")
        g_object_class_override_property(objectClass, 3, "hscroll-policy")
        g_object_class_override_property(objectClass, 4, "vscroll-policy")
        let widgetClass = klass!.assumingMemoryBound(to: GtkWidgetClass.self)
        widgetClass.pointee.snapshot = { instance, snapshot in
            nonisolated(unsafe) let instance = instance
            nonisolated(unsafe) let snapshot = snapshot
            MainActor.assumeIsolated {
                guard let canvas = canvas(instance) else { return }
                canvas.onDraw(snapshot!, Double(canvas.widget.width), Double(canvas.widget.height))
            }
        }
        widgetClass.pointee.size_allocate = { instance, width, height, baseline in
            parentClass.pointee.size_allocate?(instance, width, height, baseline)
            nonisolated(unsafe) let instance = instance
            MainActor.assumeIsolated {
                guard let canvas = canvas(instance) else { return }
                canvas.configureAdjustments()
                canvas.onResized()
            }
        }
        widgetClass.pointee.css_changed = { instance, change in
            parentClass.pointee.css_changed?(instance, change)
            nonisolated(unsafe) let instance = instance
            MainActor.assumeIsolated { canvas(instance)?.onStyleChanged() }
        }
    }
}
