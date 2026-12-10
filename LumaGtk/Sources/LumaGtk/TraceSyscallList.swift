import Foundation
import Gtk
import LumaCore

@MainActor
final class TraceSyscallList {
    var button: MenuButton { drillDown.button }

    var onChoose: (TraceSyscall) -> Void = { _ in }

    private var reader: ITraceReader
    private let drillDown = TraceDrillDown<TraceSyscall>(
        tooltip: "Show the syscalls", placeholder: "Name, argument or result", emptyMessage: "No matching syscalls",
        makeRow: TraceSyscallList.makeRow)
    private var syscalls: [TraceSyscall]?
    private var query = ""
    private var loadTask: Task<Void, Never>?

    init(reader: ITraceReader) {
        self.reader = reader
        drillDown.onShow = { [weak self] in self?.load() }
        drillDown.onQueryChanged = { [weak self] query in
            guard let self else { return }
            self.query = query
            self.refresh()
        }
        drillDown.onActivate = { [weak self] syscall in
            guard let self else { return }
            self.drillDown.dismiss()
            self.onChoose(syscall)
        }
        update(reader: reader)
    }

    func update(reader newReader: ITraceReader) {
        reader = newReader
        let count = reader.syscallCount
        drillDown.setTitle(count == 1 ? "1 syscall" : "\(count.formatted()) syscalls")
        button.visible = count > 0
    }

    private func load() {
        syscalls = nil
        drillDown.showLoading()
        let reader = reader
        loadTask?.cancel()
        loadTask = Task { @MainActor [weak self] in
            let loaded = await Self.load(from: reader)
            guard !Task.isCancelled, let self else { return }
            self.syscalls = loaded
            self.refresh()
        }
    }

    private func refresh() {
        guard let syscalls else { return }
        drillDown.show(query.isEmpty ? syscalls : syscalls.filter { $0.summary.localizedCaseInsensitiveContains(query) })
    }

    @concurrent
    private nonisolated static func load(from reader: ITraceReader) async -> [TraceSyscall] {
        reader.syscalls(offset: 0, limit: reader.syscallCount)
    }

    private static func makeRow(_ syscall: TraceSyscall) -> Widget {
        let call = Label(str: syscall.call)
        call.halign = .start
        call.hexpand = true
        call.ellipsize = .middle
        call.add(cssClass: "monospace")

        let result = Label(str: syscall.result.map { "\u{2192} \($0.description)" } ?? "did not return")
        result.add(cssClass: "monospace")
        result.add(cssClass: syscall.isFailure ? "error" : "dim-label")

        let summary = Box(orientation: .horizontal, spacing: 8)
        summary.append(child: call)
        summary.append(child: result)

        let location = Label(str: "block \(syscall.entryIndex) \u{00B7} \(HexAddress.string(syscall.instruction))")
        location.halign = .start
        location.add(cssClass: "monospace")
        location.add(cssClass: "caption")
        location.add(cssClass: "dim-label")

        let row = Box(orientation: .vertical, spacing: 2)
        row.marginTop = 4
        row.marginBottom = 4
        row.append(child: summary)
        row.append(child: location)
        return row
    }
}

extension TraceSyscall {
    fileprivate var isFailure: Bool {
        if case .failed = result { return true }
        return false
    }
}
