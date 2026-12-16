import Foundation
import Gtk
import LumaCore

@MainActor
final class TraceSyscallList {
    var button: MenuButton { drillDown.button }

    var onChoose: (TraceSyscall) -> Void = { _ in }

    private var reader: ITraceReader
    private let drillDown = TraceDrillDown<TraceSyscallRun>(
        tooltip: "Show the syscalls", placeholder: "Name, argument or result", emptyMessage: "No matching syscalls",
        makeRow: TraceSyscallList.makeRow)
    private var runs: [TraceSyscallRun]?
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
        drillDown.onActivate = { [weak self] run in
            guard let self else { return }
            self.drillDown.dismiss()
            self.onChoose(run.first)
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
        runs = nil
        drillDown.showLoading()
        let reader = reader
        loadTask?.cancel()
        loadTask = Task { @MainActor [weak self] in
            let loaded = await Self.load(from: reader)
            guard !Task.isCancelled, let self else { return }
            self.runs = loaded
            self.refresh()
        }
    }

    private func refresh() {
        guard let runs else { return }
        drillDown.show(query.isEmpty ? runs : runs.filter { $0.first.summary.localizedCaseInsensitiveContains(query) })
    }

    @concurrent
    private nonisolated static func load(from reader: ITraceReader) async -> [TraceSyscallRun] {
        TraceSyscallRun.runs(of: reader.syscalls(offset: 0, limit: reader.syscallCount))
    }

    private static func makeRow(_ run: TraceSyscallRun) -> Widget {
        let syscall = run.first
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
        if run.count > 1 {
            let repetition = Label(str: run.repetition)
            repetition.add(cssClass: "caption")
            repetition.add(cssClass: "numeric")
            repetition.add(cssClass: "dim-label")
            summary.append(child: repetition)
        }
        summary.append(child: result)

        let location = Label(str: "\(run.blocks) \u{00B7} \(HexAddress.string(syscall.instruction))")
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
