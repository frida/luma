import Foundation

actor TraceRecorder {
    nonisolated let updates: AsyncStream<Update>
    nonisolated let initialProgress: Progress

    private let sessionId: String
    private let hookTarget: String?
    private let prologueBytes: String?
    private let registers: TraceRegisterRecording
    private let syscallTable: SyscallTable?
    private let file: BlobAppender?
    private var stream = ITraceDecoder.RawStream()
    private var dataSize = 0
    private var lost = 0
    private let updatesContinuation: AsyncStream<Update>.Continuation
    private var progressDelivery: Task<Void, Never>?
    private let agentChunks: AsyncStream<AgentChunk>
    private let agentChunksContinuation: AsyncStream<AgentChunk>.Continuation
    private var agentChunkIntake: Task<Void, Never>?
    private var drainLoop: Task<Void, Never>?
    private var drainState: DrainState = .idle

    private static let progressInterval: UInt64 = 250_000_000
    private static let idleDrainInterval: UInt64 = 50_000_000

    enum Update: Sendable {
        case progress(Progress)
        case drainFailed(String)
    }

    struct Progress: Sendable {
        let dataSize: Int
        let missingRecords: Int
        let skippedBytes: Int
        let metadataJSON: Data
    }

    struct Recording: Sendable {
        let metadataJSON: Data
        let dataSize: Int
        let panics: [String]
        let missingRecords: Int
        let skippedBytes: Int
    }

    private struct AgentChunk: Sendable {
        let data: [UInt8]
        let lost: Int
    }

    private enum DrainState {
        case idle
        case draining
        case finishing
        case abandoning
    }

    init(
        sessionId: String, hookTarget: String?, prologueBytes: String?, registers: TraceRegisterRecording, syscallTable: SyscallTable?,
        file: BlobAppender?
    ) {
        self.sessionId = sessionId
        self.hookTarget = hookTarget
        self.prologueBytes = prologueBytes
        self.registers = registers
        self.syscallTable = syscallTable
        self.file = file
        initialProgress = Progress(
            dataSize: 0,
            missingRecords: 0,
            skippedBytes: 0,
            metadataJSON: ITraceDecoder.RawStream().metadataJSON(
                hookTarget: hookTarget, prologueBytes: prologueBytes, registers: registers, syscallTable: syscallTable)
        )
        (updates, updatesContinuation) = AsyncStream.makeStream()
        (agentChunks, agentChunksContinuation) = AsyncStream.makeStream()
    }

    func start(drainingFrom drainService: SystemDrainService?) {
        agentChunkIntake = Task {
            for await chunk in agentChunks {
                ingest(chunk.data)
                recordLost(chunk.lost)
            }
        }

        if let drainService {
            drainState = .draining
            drainLoop = Task.detached { await self.drain(from: drainService) }
        }
    }

    nonisolated func enqueueAgentChunk(_ data: [UInt8], lost: Int) {
        agentChunksContinuation.yield(AgentChunk(data: data, lost: lost))
    }

    func identify(_ identities: TraceProbeIdentities) {
        stream.identify(identities)
        progressChanged()
    }

    func finish(drainedBy drainService: SystemDrainService?, agentLost: Int) async -> Recording {
        await stopDraining(.finishing)
        if let drainService {
            recordLost(await drainService.lost(sessionId: sessionId))
            try? await drainService.close(sessionId: sessionId)
        }

        agentChunksContinuation.finish()
        await agentChunkIntake?.value
        recordLost(agentLost)

        stopUpdates()
        try? file?.close()
        return Recording(
            metadataJSON: metadataJSON,
            dataSize: dataSize,
            panics: stream.panics,
            missingRecords: missingRecords,
            skippedBytes: stream.skippedBytes
        )
    }

    func abandon() async {
        await stopDraining(.abandoning)
        agentChunksContinuation.finish()
        stopUpdates()
        try? file?.close()
    }

    private nonisolated func drain(from drainService: SystemDrainService) async {
        var nextChunks = Self.requestChunks(from: drainService, sessionId: sessionId)
        while true {
            let chunks: [[UInt8]]
            do {
                chunks = try await nextChunks.value
            } catch {
                if case .abandoning = await drainState {
                    return
                }
                await reportDrainFailure(error)
                return
            }

            let state = await drainState
            if case .abandoning = state {
                return
            }
            if chunks.isEmpty {
                guard case .draining = state else { return }
                try? await Task.sleep(nanoseconds: Self.idleDrainInterval)
                nextChunks = Self.requestChunks(from: drainService, sessionId: sessionId)
                continue
            }

            nextChunks = Self.requestChunks(from: drainService, sessionId: sessionId)
            let lostQuery = Self.queryLost(from: drainService, sessionId: sessionId)
            for chunk in chunks {
                await ingest(chunk)
            }
            await recordLost(lostQuery.value)
        }
    }

    private static func requestChunks(from drainService: SystemDrainService, sessionId: String) -> Task<[[UInt8]], Error> {
        Task { TraceFrames.unpacked(try await drainService.drain(sessionId: sessionId) ?? []) }
    }

    private static func queryLost(from drainService: SystemDrainService, sessionId: String) -> Task<Int, Never> {
        Task { await drainService.lost(sessionId: sessionId) }
    }

    private func ingest(_ chunk: [UInt8]) {
        guard !chunk.isEmpty else { return }
        let records = stream.records(from: chunk)
        if (try? file?.append(TraceFrames.packed(records))) != nil {
            dataSize += records.count
        }
        progressChanged()
    }

    private func reportDrainFailure(_ error: Error) {
        updatesContinuation.yield(.drainFailed(error.localizedDescription))
    }

    private func stopDraining(_ ending: DrainState) async {
        guard case .draining = drainState else { return }
        drainState = ending
        await drainLoop?.value
    }

    private func recordLost(_ lost: Int) {
        self.lost = max(self.lost, lost)
    }

    private func progressChanged() {
        guard progressDelivery == nil else { return }
        progressDelivery = Task {
            try? await Task.sleep(nanoseconds: Self.progressInterval)
            guard !Task.isCancelled else { return }
            deliverProgress()
        }
    }

    private func deliverProgress() {
        progressDelivery = nil
        updatesContinuation.yield(
            .progress(
                Progress(dataSize: dataSize, missingRecords: missingRecords, skippedBytes: stream.skippedBytes, metadataJSON: metadataJSON)))
    }

    private func stopUpdates() {
        progressDelivery?.cancel()
        progressDelivery = nil
        updatesContinuation.finish()
    }

    private var missingRecords: Int {
        lost + stream.undescribedRecords
    }

    private var metadataJSON: Data {
        stream.metadataJSON(hookTarget: hookTarget, prologueBytes: prologueBytes, registers: registers, syscallTable: syscallTable)
    }
}
