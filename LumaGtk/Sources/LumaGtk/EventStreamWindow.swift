import Adw
import Gtk

@MainActor
final class EventStreamWindow {
    private let window = Adw.Window()
    private let toolbarView = Adw.ToolbarView()

    init(showing pane: Widget, projectName: String, width: Int, height: Int, onClosed: @escaping () -> Void) {
        window.setDefaultSize(width: width, height: height)
        toolbarView.addTopBar(widget: Adw.HeaderBar())
        toolbarView.set(content: pane)
        window.set(content: toolbarView)
        setTitle(projectName)

        window.onCloseRequest { [weak self] _ in
            MainActor.assumeIsolated {
                self?.releasePane()
                onClosed()
            }
            return false
        }
        window.present()
    }

    var size: (width: Int, height: Int) {
        var width: Int32 = 0
        var height: Int32 = 0
        window.getDefaultSize(width: &width, height: &height)
        return (Int(width), Int(height))
    }

    func setTitle(_ projectName: String) {
        window.title = "Events \u{2014} \(projectName)"
    }

    func close() {
        releasePane()
        window.destroy()
    }

    private func releasePane() {
        toolbarView.set(content: nil as WidgetRef?)
    }
}
