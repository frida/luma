import LumaCore
import SwiftUI

struct BacktraceView: View {
    let sessionID: UUID
    let engine: Engine
    let resolve: () async -> [BacktraceFrame]
    @Binding var selection: SidebarItemID?

    @State private var frames: [BacktraceFrame]
    @State private var isLoading = true

    @Environment(\.errorPresenter) private var errorPresenter

    init(
        sessionID: UUID,
        engine: Engine,
        provisionalAddresses: [UInt64] = [],
        selection: Binding<SidebarItemID?>,
        resolve: @escaping () async -> [BacktraceFrame]
    ) {
        self.sessionID = sessionID
        self.engine = engine
        self.resolve = resolve
        self._selection = selection
        self._frames = State(
            initialValue: provisionalAddresses.map {
                BacktraceFrame(address: $0, description: engine.anchor(sessionID: sessionID, address: $0).displayString)
            })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Backtrace")
                    .font(.subheadline.weight(.semibold))

                Spacer()

                if isLoading {
                    ProgressView()
                        .controlSize(.small)
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(frames.enumerated()), id: \.offset) { index, frame in
                    frameRow(index: index, frame: frame)
                    Divider()
                }
            }
        }
        .task {
            frames = await resolve()
            isLoading = false
        }
    }

    private func frameRow(index: Int, frame: BacktraceFrame) -> some View {
        HStack(alignment: .center, spacing: 8) {
            Text("#\(index + 1)")
                .font(.system(.footnote, design: .monospaced))
                .foregroundStyle(.secondary)
            Text(frame.description)
                .font(.system(.footnote, design: .monospaced))
                .pointerActions(
                    engine: engine,
                    sessionID: sessionID,
                    value: frame.description,
                    address: frame.address,
                    selection: $selection
                )

            Spacer(minLength: 0)

            Button {
                openDisassembly(at: frame.address)
            } label: {
                Image(systemName: "arrow.right.circle")
                    .imageScale(.small)
                    .padding(4)
            }
            .buttonStyle(.borderless)
            .help("Open Disassembly")
        }
        .padding(.vertical, 4)
    }

    private func openDisassembly(at address: UInt64) {
        do {
            let insight = try engine.getOrCreateInsight(
                sessionID: sessionID,
                pointer: address,
                kind: .disassembly
            )
            selection = .insight(sessionID, insight.id)
        } catch {
            errorPresenter.present("Can’t open disassembly", error.localizedDescription)
        }
    }
}
