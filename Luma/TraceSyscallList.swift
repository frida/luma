import LumaCore
import SwiftUI

struct TraceSyscallList: View {
    let reader: ITraceReader
    let choose: (TraceSyscall) -> Void

    @State private var syscalls: [TraceSyscall]?
    @State private var query = ""

    var body: some View {
        VStack(spacing: 0) {
            TextField("Filter", text: $query, prompt: Text("Name, argument or result"))
                .textFieldStyle(.roundedBorder)
                .padding(8)
            Divider()
            if let syscalls {
                list(of: matching(syscalls))
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(width: 520, height: 420)
        .task {
            syscalls = await Self.load(from: reader)
        }
    }

    private func list(of shown: [TraceSyscall]) -> some View {
        List(shown, id: \.listID) { syscall in
            Button {
                choose(syscall)
            } label: {
                row(syscall)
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

    private func row(_ syscall: TraceSyscall) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline) {
                Text(syscall.call)
                    .font(.callout.monospaced())
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 8)
                Text(syscall.result.map { "\u{2192} \($0.description)" } ?? "did not return")
                    .font(.callout.monospaced())
                    .foregroundStyle(syscall.isFailure ? .red : .secondary)
                    .lineLimit(1)
            }
            Text("block \(syscall.entryIndex) \u{00B7} \(HexAddress.string(syscall.instruction))")
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
    }

    private func matching(_ syscalls: [TraceSyscall]) -> [TraceSyscall] {
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return syscalls }
        return syscalls.filter { $0.summary.localizedCaseInsensitiveContains(needle) }
    }

    @concurrent
    private static func load(from reader: ITraceReader) async -> [TraceSyscall] {
        reader.syscalls(offset: 0, limit: reader.syscallCount)
    }
}

extension TraceSyscall {
    fileprivate var listID: String {
        "\(entryIndex):\(instruction)"
    }

    fileprivate var isFailure: Bool {
        if case .failed = result { return true }
        return false
    }
}
