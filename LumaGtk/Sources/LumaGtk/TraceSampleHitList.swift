import Foundation
import Gtk
import LumaCore

@MainActor
final class TraceSampleHitList {
    var button: MenuButton { drillDown.button }

    var onChoose: (TraceSampleHit) -> Void = { _ in }

    private var reader: ITraceReader
    private let drillDown = TraceDrillDown<LocatedHit>(
        tooltip: "Show the sample hits", placeholder: "Sample, value or function", emptyMessage: "No matching sample hits",
        makeRow: TraceSampleHitList.makeRow)
    private var hits: [LocatedHit]?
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
        drillDown.onActivate = { [weak self] located in
            guard let self else { return }
            self.drillDown.dismiss()
            self.onChoose(located.hit)
        }
        update(reader: reader)
    }

    func update(reader newReader: ITraceReader) {
        reader = newReader
        let count = reader.sampleHitCount
        drillDown.setTitle(count == 1 ? "1 sample hit" : "\(count.formatted()) sample hits")
        button.visible = count > 0
    }

    private func load() {
        hits = nil
        drillDown.showLoading()
        let reader = reader
        loadTask?.cancel()
        loadTask = Task { @MainActor [weak self] in
            let loaded = await Self.load(from: reader)
            guard !Task.isCancelled, let self else { return }
            self.hits = loaded
            self.refresh()
        }
    }

    private func refresh() {
        guard let hits else { return }
        drillDown.show(query.isEmpty ? hits : hits.filter { $0.matches(query) })
    }

    @concurrent
    private nonisolated static func load(from reader: ITraceReader) async -> [LocatedHit] {
        let calls = reader.functionCalls
        return reader.sampleHits(of: nil, offset: 0, limit: reader.sampleHitCount).hits.map { hit in
            LocatedHit(hit: hit, function: reader.callIndex(containing: hit.entryIndex).map { calls[$0].shortName } ?? "")
        }
    }

    private static func makeRow(_ located: LocatedHit) -> Widget {
        let hit = located.hit

        let title = Label(str: hit.definition.title)
        title.halign = .start
        title.hexpand = true
        title.ellipsize = .end

        let preview = Label(str: hit.preview)
        preview.ellipsize = .end
        preview.maxWidthChars = 32
        preview.add(cssClass: "monospace")
        preview.add(cssClass: hit.status.hasData ? "dim-label" : "error")

        let summary = Box(orientation: .horizontal, spacing: 8)
        summary.append(child: title)
        summary.append(child: preview)

        let location = Label(str: "\(located.function) \u{00B7} block \(hit.entryIndex)")
        location.halign = .start
        location.ellipsize = .middle
        location.add(cssClass: "monospace")
        location.add(cssClass: "caption")
        location.add(cssClass: "dim-label")

        let row = Box(orientation: .vertical, spacing: 2)
        row.marginTop = 4
        row.marginBottom = 4
        row.tooltipText = hit.details
        row.append(child: summary)
        row.append(child: location)
        return row
    }

    private struct LocatedHit: Sendable {
        let hit: TraceSampleHit
        let function: String

        func matches(_ query: String) -> Bool {
            [hit.definition.title, hit.preview, function].contains { $0.localizedCaseInsensitiveContains(query) }
        }
    }
}
