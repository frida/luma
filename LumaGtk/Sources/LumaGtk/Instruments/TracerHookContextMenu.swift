import Adw
import Foundation
import Gtk
import LumaCore

@MainActor
enum TracerHookContextMenu {
    struct Actions {
        var toggleEnabled: (() -> Void)?
        var setITraceArming: (ITraceArming?) -> Void
        var editITraceArming: () -> Void
        var confirmDelete: () -> Void
    }

    static func sections(for hook: TracerConfig.Hook, actions: Actions) -> [[ContextMenu.Item]] {
        var sections: [[ContextMenu.Item]] = []

        if let toggleEnabled = actions.toggleEnabled {
            sections.append([
                .init(hook.state == .enabled ? "Disable Hook" : "Enable Hook", handler: toggleEnabled)
            ])
        }

        if hook.kind == .function {
            var itraceItems: [ContextMenu.Item] = []
            if hook.itraceArming != nil {
                itraceItems.append(.init("Stop Instruction Trace") {
                    actions.setITraceArming(nil)
                })
                itraceItems.append(.init("Edit Instruction Trace\u{2026}", handler: actions.editITraceArming))
            } else {
                itraceItems.append(.init("Start Instruction Trace\u{2026}", handler: actions.editITraceArming))
            }
            sections.append(itraceItems)
        }

        sections.append([
            .init("Delete Hook", destructive: true, handler: actions.confirmDelete)
        ])

        return sections
    }

    static func present(
        at anchor: Widget,
        x: Double,
        y: Double,
        hook: TracerConfig.Hook,
        actions: Actions
    ) {
        ContextMenu.present(sections(for: hook, actions: actions), at: anchor, x: x, y: y)
    }

    static func makePopover(
        for hook: TracerConfig.Hook,
        actions: Actions,
        dismiss: @escaping () -> Void
    ) -> Popover {
        let popover = Popover()
        popover.autohide = true

        let menuBox = Box(orientation: .vertical, spacing: 2)
        menuBox.marginStart = 6
        menuBox.marginEnd = 6
        menuBox.marginTop = 6
        menuBox.marginBottom = 6

        let secs = sections(for: hook, actions: actions)
        for (idx, section) in secs.enumerated() {
            if idx > 0 {
                menuBox.append(child: Separator(orientation: .horizontal))
            }
            for item in section {
                let button = Button(label: item.label)
                button.add(cssClass: "flat")
                if item.isDestructive {
                    button.add(cssClass: "luma-menu-destructive")
                }
                let handler = item.handler
                button.onClicked { _ in
                    MainActor.assumeIsolated {
                        dismiss()
                        handler()
                    }
                }
                menuBox.append(child: button)
            }
        }
        popover.set(child: menuBox)
        return popover
    }

    static func liveActions(
        hook: TracerConfig.Hook,
        anchor: Widget,
        engine: Engine,
        sessionID: UUID,
        instrumentID: UUID,
        host: InstrumentUIHost
    ) -> Actions {
        Actions(
            toggleEnabled: {
                let newState: TracerConfig.Hook.State = hook.state == .enabled ? .disabled : .enabled
                Task { @MainActor in
                    await engine.updateTracerHook(sessionID: sessionID, hookID: hook.id) { hook in
                        hook.state = newState
                    }
                }
            },
            setITraceArming: { arming in
                applyITraceArming(arming, toHook: hook.id, engine: engine, sessionID: sessionID)
            },
            editITraceArming: {
                NextCallsTraceDialog.present(
                    for: hook, captured: capturedTraceCount(ofHook: hook.id, engine: engine, sessionID: sessionID),
                    setup: engine.traceSetup(sessionID: sessionID), engine: engine, sessionID: sessionID, over: anchor
                ) { arming, setup in
                    Task { @MainActor in
                        await engine.setTraceSetup(setup, sessionID: sessionID)
                        applyITraceArming(arming, toHook: hook.id, engine: engine, sessionID: sessionID)
                    }
                }
            },
            confirmDelete: {
                presentDeleteDialog(anchor: anchor, hook: hook) {
                    let isSelected = host.selectedComponentID(
                        sessionID: sessionID,
                        instrumentID: instrumentID
                    ) == hook.id
                    Task { @MainActor in
                        await engine.removeTracerHook(sessionID: sessionID, hookID: hook.id)
                        if isSelected {
                            host.navigateToInstrument(sessionID: sessionID, instrumentID: instrumentID)
                        }
                    }
                }
            }
        )
    }

    private static func applyITraceArming(_ arming: ITraceArming?, toHook hookID: UUID, engine: Engine, sessionID: UUID) {
        Task { @MainActor in
            await engine.updateTracerHook(sessionID: sessionID, hookID: hookID) { hook in
                hook.itraceArming = arming
            }
        }
    }

    private static func capturedTraceCount(ofHook hookID: UUID, engine: Engine, sessionID: UUID) -> Int {
        let traces = engine.tracesBySession[sessionID] ?? []
        return traces.reduce(into: 0) { count, trace in
            if case .functionCall(let id, _) = trace.origin, id == hookID { count += 1 }
        }
    }

    static func presentDeleteDialog(
        anchor: Widget,
        hook: TracerConfig.Hook,
        onConfirm: @escaping () -> Void
    ) {
        let dialog = Adw.AlertDialog(
            heading: "Delete \u{201C}\(hook.displayName)\u{201D}?",
            body: "This will remove the hook from the tracer."
        )
        dialog.addResponse(id: "cancel", label: "_Cancel")
        dialog.addResponse(id: "delete", label: "Delete Hook")
        dialog.setResponseAppearance(response: "delete", appearance: .destructive)
        dialog.setDefault(response: "cancel")
        dialog.setClose(response: "cancel")
        dialog.onResponse { _, responseID in
            MainActor.assumeIsolated {
                guard responseID == "delete" else { return }
                onConfirm()
            }
        }
        dialog.present(parent: WidgetRef(anchor))
    }
}
