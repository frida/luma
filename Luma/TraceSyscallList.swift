import LumaCore
import SwiftUI

struct TraceSyscallList: View {
    let reader: ITraceReader
    let choose: (TraceSyscall) -> Void

    @State private var runs: [TraceSyscallRun]?
    @State private var query = ""

    var body: some View {
        VStack(spacing: 0) {
            TextField("Filter", text: $query, prompt: Text("Name, argument or result"))
                .textFieldStyle(.roundedBorder)
                .padding(8)
            Divider()
            if let runs {
                list(of: matching(runs))
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(width: 520, height: 420)
        .task {
            runs = await Self.load(from: reader)
        }
    }

    private func list(of shown: [TraceSyscallRun]) -> some View {
        List(shown, id: \.listID) { run in
            Button {
                choose(run.first)
            } label: {
                row(run)
            }
            .buttonStyle(.plain)
        }
        .listStyle(.plain)
        .overlay {
            if shown.isEmpty {
                Text("No matching syscalls")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func row(_ run: TraceSyscallRun) -> some View {
        let syscall = run.first
        return VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline) {
                Text(syscall.call)
                    .font(.callout.monospaced())
                    .lineLimit(1)
                    .truncationMode(.middle)
                if run.count > 1 {
                    Text(run.repetition)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .background(.quaternary, in: Capsule())
                }
                Spacer(minLength: 8)
                Text(syscall.result.map { "\u{2192} \($0.description)" } ?? "did not return")
                    .font(.callout.monospaced())
                    .foregroundStyle(syscall.isFailure ? .red : .secondary)
                    .lineLimit(1)
            }
            Text("\(run.blocks) \u{00B7} \(HexAddress.string(syscall.instruction))")
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
    }

    private func matching(_ runs: [TraceSyscallRun]) -> [TraceSyscallRun] {
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return runs }
        return runs.filter { $0.first.summary.localizedCaseInsensitiveContains(needle) }
    }

    @concurrent
    private static func load(from reader: ITraceReader) async -> [TraceSyscallRun] {
        TraceSyscallRun.runs(of: reader.syscalls(offset: 0, limit: reader.syscallCount))
    }
}

extension TraceSyscallRun {
    fileprivate var listID: String {
        "\(first.entryIndex):\(first.instruction)"
    }
}

extension TraceSyscall {
    fileprivate var isFailure: Bool {
        if case .failed = result { return true }
        return false
    }
}
