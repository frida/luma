import LumaCore
import SwiftUI

extension View {
    func threadTraceProposals(engine: Engine) -> some View {
        sheet(item: proposalBinding(engine: engine)) { proposal in
            threadTraceSheet(for: proposal, engine: engine)
        }
    }

    @MainActor
    private func threadTraceSheet(for proposal: ThreadTraceProposal, engine: Engine) -> some View {
        let setup = engine.traceSetup(sessionID: proposal.sessionID)
        return ThreadTraceSheet(
            proposal: proposal,
            engine: engine,
            initialScope: setup.scope,
            initialRegisters: setup.registers,
            initialSyscalls: setup.syscallArguments,
            modules: engine.modulesSnapshot(forSessionID: proposal.sessionID),
            syscallsAvailable: engine.syscallTable(sessionID: proposal.sessionID) != nil
        )
    }

    private func proposalBinding(engine: Engine) -> Binding<ThreadTraceProposal?> {
        Binding(
            get: { engine.threadTraceProposal },
            set: { proposal in
                if proposal == nil {
                    engine.answerThreadTraceProposal(with: nil)
                }
            }
        )
    }
}

private struct ThreadTraceSheet: View {
    let proposal: ThreadTraceProposal
    let engine: Engine
    let modules: [ProcessModule]
    let syscallsAvailable: Bool

    @State private var buffer: TraceBuffer
    @State private var scope: TraceScope
    @State private var registers: TraceRegisterRecording
    @State private var syscallArguments: TraceSyscallArguments

    init(
        proposal: ThreadTraceProposal,
        engine: Engine,
        initialScope: TraceScope,
        initialRegisters: TraceRegisterRecording,
        initialSyscalls: TraceSyscallArguments,
        modules: [ProcessModule],
        syscallsAvailable: Bool
    ) {
        self.proposal = proposal
        self.engine = engine
        self.modules = modules
        self.syscallsAvailable = syscallsAvailable
        self._buffer = State(initialValue: proposal.buffer)
        self._scope = State(initialValue: initialScope)
        self._registers = State(initialValue: initialRegisters)
        self._syscallArguments = State(initialValue: initialSyscalls)
    }

    var body: some View {
        StartTraceSheet(
            title: "Trace \(proposal.threadLabel)",
            scope: $scope,
            registers: $registers,
            syscallArguments: $syscallArguments,
            modules: modules,
            syscallsAvailable: syscallsAvailable,
            primaryLabel: "Start Trace",
            onCancel: { engine.answerThreadTraceProposal(with: nil) },
            onPrimary: start
        ) {
            TraceBufferLimits(buffer: $buffer)
        }
    }

    private func start() {
        Task { @MainActor in
            var setup = engine.traceSetup(sessionID: proposal.sessionID)
            setup.scope = scope
            setup.registers = registers
            setup.syscallArguments = syscallArguments
            await engine.setTraceSetup(setup, sessionID: proposal.sessionID)
            engine.answerThreadTraceProposal(with: buffer)
        }
    }
}
