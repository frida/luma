import LumaCore
import SwiftUI

struct TraceSampleHitList: View {
    let reader: ITraceReader
    let choose: (TraceSampleHit) -> Void

    @State private var hits: [LocatedHit]?
    @State private var query = ""

    var body: some View {
        VStack(spacing: 0) {
            TextField("Filter", text: $query, prompt: Text("Sample, value or function"))
                .textFieldStyle(.roundedBorder)
                .padding(8)
            Divider()
            if let hits {
                list(of: matching(hits))
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(width: 520, height: 420)
        .task {
            hits = await Self.load(from: reader)
        }
    }

    private func list(of shown: [LocatedHit]) -> some View {
        List(shown, id: \.position) { located in
            Button {
                choose(located.hit)
            } label: {
                row(located)
            }
            .buttonStyle(.plain)
        }
        .listStyle(.plain)
        .overlay {
            if shown.isEmpty {
                Text("No matching sample hits")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func row(_ located: LocatedHit) -> some View {
        let hit = located.hit
        return VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline) {
                Text(hit.definition.title)
                    .font(.callout)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 8)
                Text(hit.preview)
                    .font(.callout.monospaced())
                    .foregroundStyle(hit.status.hasData ? .secondary : Color.red)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Text("\(located.function) \u{00B7} block \(hit.entryIndex)")
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .contentShape(Rectangle())
        .help(hit.details)
    }

    private func matching(_ hits: [LocatedHit]) -> [LocatedHit] {
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return hits }
        return hits.filter { located in
            [located.hit.definition.title, located.hit.preview, located.function].contains { $0.localizedCaseInsensitiveContains(needle) }
        }
    }

    @concurrent
    private static func load(from reader: ITraceReader) async -> [LocatedHit] {
        let calls = reader.functionCalls
        return reader.sampleHits(of: nil, offset: 0, limit: reader.sampleHitCount).hits.enumerated().map { position, hit in
            LocatedHit(position: position, hit: hit, function: reader.callIndex(containing: hit.entryIndex).map { calls[$0].shortName } ?? "")
        }
    }

    private struct LocatedHit {
        let position: Int
        let hit: TraceSampleHit
        let function: String
    }
}
