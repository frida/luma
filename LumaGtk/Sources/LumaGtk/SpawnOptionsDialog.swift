import Adw
import Foundation
import Gtk
import LumaCore

@MainActor
final class SpawnOptionsDialog {
    private let engine: Engine
    private let sessionID: UUID
    private let target: SpawnConfig.Target
    private let dialog: Adw.Dialog
    private let form: SpawnOptionsForm

    init(engine: Engine, sessionID: UUID, config: SpawnConfig) {
        self.engine = engine
        self.sessionID = sessionID
        self.target = config.target

        dialog = Adw.Dialog()
        dialog.set(title: "Spawn Options")
        dialog.set(followsContentSize: true)

        form = SpawnOptionsForm(target: TargetPicker.SpawnSubmode(config.target))
        form.prefill(from: config)

        layOut()
    }

    func present(parent: Gtk.Window) {
        dialog.own(self)
        dialog.present(parent: parent)
    }

    private func layOut() {
        let content = Box(orientation: .vertical, spacing: 0)
        content.marginStart = 16
        content.marginEnd = 16
        content.marginTop = 12
        content.marginBottom = 12
        content.setSizeRequest(width: 520, height: -1)
        content.append(child: SpawnOptionsForm.section(
            title: "Target",
            content: { $0.append(child: makeTargetSummary()) }
        ))
        content.append(child: form.widget)

        let scroll = ScrolledWindow()
        scroll.set(child: content)
        scroll.propagateNaturalHeight = true
        scroll.propagateNaturalWidth = true
        scroll.maxContentHeight = 600
        scroll.setPolicy(hscrollbarPolicy: .never, vscrollbarPolicy: .automatic)

        let toolbarView = Adw.ToolbarView()
        toolbarView.addTopBar(widget: makeHeader())
        toolbarView.set(content: scroll)
        dialog.set(child: toolbarView)
    }

    private func makeTargetSummary() -> Box {
        let summary = Box(orientation: .vertical, spacing: 2)
        summary.marginStart = 12
        summary.marginEnd = 12
        summary.marginTop = 8
        summary.marginBottom = 8

        switch target {
        case .application(let identifier, let name, _):
            summary.append(child: makeTargetLabel(name))
            let identifierLabel = makeTargetLabel(identifier)
            identifierLabel.add(cssClass: "caption")
            identifierLabel.add(cssClass: "dim-label")
            summary.append(child: identifierLabel)
        case .program(let path):
            summary.append(child: makeTargetLabel(path))
        }

        return summary
    }

    private func makeTargetLabel(_ text: String) -> Label {
        let label = Label(str: text)
        label.halign = .start
        label.selectable = true
        label.wrap = true
        label.xalign = 0
        return label
    }

    private func makeHeader() -> Adw.HeaderBar {
        let header = Adw.HeaderBar()
        header.showStartTitleButtons = false
        header.showEndTitleButtons = false

        let cancelButton = Button(label: "Cancel")
        cancelButton.onClicked { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }
        header.packStart(child: cancelButton)

        let saveButton = Button(label: "Save")
        saveButton.add(cssClass: "suggested-action")
        saveButton.onClicked { [weak self] _ in
            MainActor.assumeIsolated { self?.save() }
        }
        header.packEnd(child: saveButton)

        return header
    }

    private func save() {
        engine.updateSpawnConfig(ofSessionID: sessionID, to: form.config(launching: target))
        close()
    }

    private func close() {
        _ = dialog.close()
    }
}

extension TargetPicker.SpawnSubmode {
    init(_ target: SpawnConfig.Target) {
        switch target {
        case .application:
            self = .application
        case .program:
            self = .program
        }
    }
}
