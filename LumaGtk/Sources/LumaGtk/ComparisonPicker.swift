import Adw
import CGtk
import Foundation
import Gtk
import LumaCore

@MainActor
final class ComparisonPicker {
    var onPick: (ITraceDiffView.Counterpart) -> Void = { _ in }

    private let popover = Popover()
    private let callList = ListBox()
    private let traceList = ListBox()
    private var namesakeTask: Task<Void, Never>?

    private nonisolated static let listedNamesakeLimit = 200

    init(callAt callIndex: Int, in reader: ITraceReader, otherTraces: [ITrace]) {
        let calls = reader.functionCalls

        let column = Box(orientation: .vertical, spacing: 8)
        column.marginStart = 12
        column.marginEnd = 12
        column.marginTop = 12
        column.marginBottom = 12

        let title = Label(str: "Compare \(calls[callIndex].shortName) with:")
        title.halign = .start
        title.add(cssClass: "heading")
        column.append(child: title)

        let sections = Box(orientation: .vertical, spacing: 8)
        sections.append(child: makeSectionHeading("Other calls in this trace"))
        configure(callList)
        callList.append(child: makeNoteRow(Adw.Spinner()))
        sections.append(child: callList)
        if !otherTraces.isEmpty {
            sections.append(child: makeSectionHeading("The same function in another trace"))
            configure(traceList)
            for other in otherTraces {
                traceList.append(child: makeChoiceRow(other.displayName))
            }
            sections.append(child: traceList)
        }

        let scroll = ScrolledWindow()
        scroll.setSizeRequest(width: 340, height: 260)
        scroll.setPolicy(hscrollbarPolicy: .never, vscrollbarPolicy: .automatic)
        scroll.set(child: sections)
        column.append(child: scroll)

        popover.autohide = true
        popover.set(child: column)

        traceList.onRowActivated { [weak self] _, row in
            MainActor.assumeIsolated {
                self?.pick(.trace(otherTraces[Int(row.index)]))
            }
        }

        namesakeTask = Task { @MainActor [weak self] in
            let namesakes = await Self.namesakes(ofCallAt: callIndex, in: calls)
            self?.show(namesakes, in: calls)
        }
    }

    deinit {
        namesakeTask?.cancel()
    }

    func present(from anchor: Widget) {
        popover.set(parent: anchor)
        popover.onClosed { closed in
            MainActor.assumeIsolated {
                gtk_widget_unparent(closed.widget_ptr)
            }
        }
        popover.popup()
    }

    private func show(_ namesakes: Namesakes, in calls: TraceFunctionCalls) {
        while let row = callList.firstChild {
            callList.remove(child: row)
        }
        if namesakes.positions.isEmpty {
            callList.append(child: makeNoteRow(makeDimLabel("None")))
            return
        }
        for position in namesakes.positions {
            let row = makeChoiceRow(
                "At block \(calls[position].startIndex.formatted()), \(calls.entryCount(ofCallAt: position).formatted()) blocks")
            row.child?.add(cssClass: "numeric")
            callList.append(child: row)
        }
        let unlisted = namesakes.total - namesakes.positions.count
        if unlisted > 0 {
            callList.append(child: makeNoteRow(makeDimLabel("\(unlisted.formatted()) more not listed")))
        }
        callList.onRowActivated { [weak self] _, row in
            MainActor.assumeIsolated {
                self?.pick(.call(namesakes.positions[Int(row.index)]))
            }
        }
    }

    private func pick(_ counterpart: ITraceDiffView.Counterpart) {
        popover.popdown()
        onPick(counterpart)
    }

    private func makeSectionHeading(_ text: String) -> Label {
        let heading = Label(str: text)
        heading.halign = .start
        heading.add(cssClass: "caption-heading")
        heading.add(cssClass: "dim-label")
        return heading
    }

    private func configure(_ list: ListBox) {
        list.selectionMode = .none
        list.add(cssClass: "boxed-list")
    }

    private func makeNoteRow(_ content: Widget) -> ListBoxRow {
        content.halign = .start
        content.marginStart = 10
        content.marginTop = 6
        content.marginBottom = 6
        let row = ListBoxRow()
        row.activatable = false
        row.set(child: content)
        return row
    }

    private func makeChoiceRow(_ text: String) -> ListBoxRow {
        let label = Label(str: text)
        label.halign = .start
        label.ellipsize = .end
        label.marginStart = 10
        label.marginEnd = 10
        label.marginTop = 6
        label.marginBottom = 6
        let row = ListBoxRow()
        row.activatable = true
        row.set(child: label)
        return row
    }

    private func makeDimLabel(_ text: String) -> Label {
        let label = Label(str: text)
        label.add(cssClass: "dim-label")
        return label
    }

    @concurrent
    private nonisolated static func namesakes(ofCallAt position: Int, in calls: TraceFunctionCalls) async -> Namesakes {
        let nameID = calls.functionNameID(ofCallAt: position)
        var positions: [Int] = []
        var total = 0
        for candidate in 0..<calls.count where candidate != position && calls.functionNameID(ofCallAt: candidate) == nameID {
            total += 1
            if positions.count < listedNamesakeLimit {
                positions.append(candidate)
            }
        }
        return Namesakes(positions: positions, total: total)
    }

    private struct Namesakes {
        let positions: [Int]
        let total: Int
    }
}
