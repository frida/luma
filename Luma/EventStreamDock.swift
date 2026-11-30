import LumaCore
import SwiftUI

@MainActor
final class EventStreamDock {
    private let stream = EventStreamState()
    private var pane: PlatformHostingView?
    #if os(macOS)
        private var window: EventStreamWindow?
    #endif

    func pane(showing engine: Engine) -> PlatformHostingView {
        if let pane {
            return pane
        }
        let made = PlatformHostingView(rootView: DockedEventStream(engine: engine, stream: stream))
        pane = made
        return made
    }

    #if os(macOS)
        func showWindow(of engine: Engine, projectName: String) {
            window = EventStreamWindow(showing: pane(showing: engine), engine: engine, projectName: projectName) { [weak self] in
                self?.window = nil
                LumaAppState.shared.dockEventStream()
            }
        }

        func retitleWindow(_ projectName: String) {
            window?.retitle(projectName)
        }

        func closeWindow() {
            window?.close()
            window = nil
        }
    #endif
}

struct EventStreamSlot: PlatformViewRepresentable {
    let pane: PlatformHostingView

    #if canImport(AppKit)
        func makeNSView(context: Context) -> NSView {
            Self.holding(pane)
        }

        func updateNSView(_ slot: NSView, context: Context) {}
    #else
        func makeUIView(context: Context) -> UIView {
            Self.holding(pane)
        }

        func updateUIView(_ slot: UIView, context: Context) {}
    #endif

    static func holding(_ pane: PlatformHostingView) -> PlatformView {
        let slot = PlatformView()
        pane.frame = slot.bounds
        #if canImport(AppKit)
            pane.autoresizingMask = [.width, .height]
        #else
            pane.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        #endif
        slot.addSubview(pane)
        return slot
    }
}

private struct DockedEventStream: View {
    let engine: Engine
    let stream: EventStreamState

    var body: some View {
        EventStreamView(
            engine: engine,
            stream: stream,
            selection: Binding(
                get: { engine.selectedSidebarItem },
                set: { engine.selectedSidebarItem = $0 }
            ),
            onCollapseRequested: { engine.setEventStreamCollapsed(true) }
        )
        .errorAlertHost()
        .background(Color.platformWindowBackground)
    }
}

#if os(macOS)
    @MainActor
    private final class EventStreamWindow: NSObject, NSWindowDelegate {
        private let window: NSWindow
        private let engine: Engine
        private let onClosed: () -> Void

        init(showing pane: PlatformHostingView, engine: Engine, projectName: String, onClosed: @escaping () -> Void) {
            let state = engine.projectUIState
            let size = NSSize(
                width: state.eventStreamWindowWidth > 0 ? state.eventStreamWindowWidth : 900,
                height: state.eventStreamWindowHeight > 0 ? state.eventStreamWindowHeight : 600)
            window = NSWindow(
                contentRect: NSRect(origin: .zero, size: size),
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered,
                defer: false)
            self.engine = engine
            self.onClosed = onClosed
            super.init()
            window.isReleasedWhenClosed = false
            window.contentMinSize = NSSize(width: 320, height: 200)
            window.contentView = EventStreamSlot.holding(pane)
            window.delegate = self
            retitle(projectName)
            window.center()
            window.makeKeyAndOrderFront(nil)
        }

        func retitle(_ projectName: String) {
            window.title = "Events \u{2014} \(projectName)"
        }

        func close() {
            window.delegate = nil
            recordSize()
            window.close()
        }

        func windowDidEndLiveResize(_ notification: Notification) {
            recordSize()
        }

        func windowWillClose(_ notification: Notification) {
            recordSize()
            onClosed()
        }

        private func recordSize() {
            let size = window.contentRect(forFrameRect: window.frame).size
            engine.setEventStreamWindowSize(width: size.width, height: size.height)
        }
    }
#endif
