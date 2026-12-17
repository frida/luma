import Foundation
import Frida
import Observation

@Observable
@MainActor
public final class ProcessNode: Identifiable {
    public enum Phase: String, Sendable {
        case attaching
        case attached
        case detached
    }

    public let id = UUID()
    public let sessionID: UUID

    public let deviceID: String
    public let deviceName: String
    public let pid: UInt
    public let processName: String
    public let processIcons: [Icon]

    public internal(set) var phase: Phase
    public internal(set) var lastSeenAt: Date

    public private(set) var modules: [ProcessModule] = []
    public private(set) var threads: [ProcessThread] = []
    public private(set) var mainModule: ProcessModule?
    public private(set) var processInfo: ProcessInfo?

    public let device: Device
    private let process: ProcessDetails
    private let session: Session
    private let script: Script

    public enum AttachmentState: String, Sendable {
        case attached
        case detached
    }

    public struct InstrumentRef: Sendable {
        public let id: UUID
        public let kind: InstrumentKind
        public let sourceIdentifier: String
        public var displayName: String
        public var configJSON: Data
        public var state: InstrumentState
        public var attachment: AttachmentState
        public var status: InstrumentStatus?
        public var componentStatuses: [UUID: InstrumentStatus]

        public init(
            id: UUID,
            kind: InstrumentKind,
            sourceIdentifier: String,
            displayName: String,
            configJSON: Data,
            state: InstrumentState = .enabled,
            attachment: AttachmentState = .detached,
            status: InstrumentStatus? = nil,
            componentStatuses: [UUID: InstrumentStatus] = [:]
        ) {
            self.id = id
            self.kind = kind
            self.sourceIdentifier = sourceIdentifier
            self.displayName = displayName
            self.configJSON = configJSON
            self.state = state
            self.attachment = attachment
            self.status = status
            self.componentStatuses = componentStatuses
        }
    }

    public struct InstrumentPatterns: Sendable {
        public static let empty = InstrumentPatterns(folder: "", sources: [:])

        public let folder: String
        public let sources: [String: String]
    }

    public private(set) var instruments: [InstrumentRef] = []

    public var loadedPackageNames = Set<String>()
    public private(set) var fileTransfers: [RemoteFileTransfer] = []
    private var fileTransferChannels: [Int: AsyncThrowingStream<FileTransferEvent, Swift.Error>.Continuation] = [:]
    private var nextFileTransferID = 1
    private var openStreams: [AgentStream: RuntimeEvent.Traffic] = [:]

    private let _events = AsyncEventSource<RuntimeEvent>()
    private let _replResults = AsyncEventSource<REPLResult>()
    private let _traceUpdates = AsyncEventSource<TraceUpdate>()
    private let _moduleDeltas = AsyncEventSource<ModuleDelta>()
    private let _threadDeltas = AsyncEventSource<ThreadDelta>()
    private let _detachEvents = AsyncEventSource<SessionDetachReason>()

    public var events: AsyncStream<RuntimeEvent> { _events.makeStream() }
    public var replResults: AsyncStream<REPLResult> { _replResults.makeStream() }
    public var traceUpdates: AsyncStream<TraceUpdate> { _traceUpdates.makeStream() }
    public var moduleDeltas: AsyncStream<ModuleDelta> { _moduleDeltas.makeStream() }
    public var threadDeltas: AsyncStream<ThreadDelta> { _threadDeltas.makeStream() }
    public var detachEvents: AsyncStream<SessionDetachReason> { _detachEvents.makeStream() }
    var onWidgetUpdate: ((WidgetUpdate) -> Void)?
    var onActionStateChange: ((InstrumentActionStateChange) -> Void)?
    var onFileStreamTraffic: ((FileStreamTraffic) -> Void)?
    var onChildTraffic: ((ChildTraffic) -> Void)?

    private var assemblingViewStates: [InstrumentViews.Key: AssemblingViewState] = [:]
    private var scriptEventsStarted = false
    private var scriptEventsStartWaiters: [CheckedContinuation<Void, Never>] = []
    private var moduleSnapshotState: ModuleSnapshotState = .pending
    private var moduleSnapshotWaiters: [CheckedContinuation<Void, Swift.Error>] = []

    private enum ModuleSnapshotState: Equatable {
        case pending
        case ready
        case detached
    }

    private var pendingTraces: [String: PendingTrace] = [:]
    private var watchedTraceStarts: [UUID: WatchedTraceStart] = [:]

    private enum WatchedTraceStart {
        case watching
        case failed(ITrace)
    }

    private let drainService: SystemDrainService?
    private let blobStore: BlobStore
    private var symbolSource: SymbolSource = .agent

    private enum SymbolSource {
        case agent
        case agentTrackedBySystem(SystemDrainService)
        case system(SystemDrainService)
        case unavailable
    }

    public var onResolveBlockSymbols: (@MainActor ([UInt64]) async -> [SymbolDisplay])?

    struct PendingTrace {
        let id: UUID
        let origin: ITrace.Origin
        let buffer: TraceBuffer
        let scope: TraceScope
        let displayName: String
        let startedAt: Date
        let recorder: TraceRecorder
        var drain: Drain
    }

    enum Drain {
        case inAgent
        case system(SystemDrainService)

        var service: SystemDrainService? {
            guard case .system(let service) = self else { return nil }
            return service
        }

        var agentMode: String {
            switch self {
            case .inAgent: "in-agent"
            case .system: "system"
            }
        }
    }

    public init(
        sessionID: UUID,
        device: Device,
        process: ProcessDetails,
        session: Session,
        script: Script,
        instruments: [InstrumentRef] = [],
        drainService: SystemDrainService? = nil,
        blobStore: BlobStore
    ) {
        self.sessionID = sessionID
        self.device = device
        self.process = process
        self.session = session
        self.script = script
        self.deviceID = device.id
        self.deviceName = device.name
        self.pid = process.pid
        self.processName = process.name
        self.processIcons = process.icons
        self.phase = .attached
        self.lastSeenAt = Date()
        self.instruments = instruments
        self.drainService = drainService
        self.blobStore = blobStore

        startObservingSessionState()
        startObservingScriptMessages()
    }

    public func stop() {
        Task { @MainActor in
            for instrument in instruments where instrument.attachment == .attached {
                try? await disposeInstrumentOnAgent(instanceID: instrument.id)
            }
            await tearDownITrace()
            try? await session.detach()
        }
    }

    public func kill() async throws {
        try await device.kill(pid: pid)
    }

    public func resume() async throws {
        try await device.resume(pid: pid)
    }

    public func loadPackages(_ bundles: [Any]) async throws {
        try await script.exports.loadPackages(JSValue(bundles))
    }

    public func installPatternGlobals(_ globals: [Any], removing removed: [String]) async throws -> [String] {
        let refused = try await script.exports.installPatternGlobals(JSValue(globals), JSValue(removed))
        return refused as? [String] ?? []
    }

    private func startObservingSessionState() {
        Task { @MainActor [weak self] in
            guard let self else { return }

            for await event in session.events {
                switch event {
                case .detached(let reason, _):
                    self.retireAgentAsSymbolSource()
                    await self.finalizePendingTracesOnCrash()
                    await self.stopTrackingProcessSymbols()
                    self.failInitialModulesSnapshotWaitersIfNeeded()
                    self.failFileTransferChannels()
                    self._detachEvents.yield(reason)
                    self._events.finish()
                    self._replResults.finish()
                    self._traceUpdates.finish()
                    self._moduleDeltas.finish()
                    self._threadDeltas.finish()
                    self._detachEvents.finish()
                }
            }
        }
    }

    private func startObservingScriptMessages() {
        Task { @MainActor [weak self] in
            guard let self else { return }

            self.scriptEventsStarted = true
            let waiters = self.scriptEventsStartWaiters
            self.scriptEventsStartWaiters.removeAll(keepingCapacity: false)
            for w in waiters { w.resume() }

            for await event in script.events {
                switch event {
                case .message(let message, let data):
                    if !self.tryHandleMessage(message, data: data) {
                        self._events.yield(RuntimeEvent(
                            source: .repl,
                            payload: .raw(message: message, data: data)
                        ))
                    }

                case .destroyed:
                    self.endScriptMessages()
                }
            }
            self.endScriptMessages()
        }
    }

    public func waitForScriptEventsSubscription() async {
        if scriptEventsStarted { return }

        await withCheckedContinuation { cont in
            if scriptEventsStarted {
                cont.resume()
            } else {
                scriptEventsStartWaiters.append(cont)
            }
        }
    }

    public func tryHandleMessage(_ message: Any, data: [UInt8]?) -> Bool {
        guard let envelope = message as? [String: Any],
            let envelopeType = envelope["type"] as? String
        else {
            return false
        }

        switch envelopeType {

        case "send":
            guard let inner = envelope["payload"],
                let dict = inner as? [String: Any],
                let type = dict["type"] as? String
            else {
                return false
            }

            switch type {

            case "modules-changed":
                let addedDicts = (dict["added"] as? [[String: Any]]) ?? []
                let removedDicts = (dict["removed"] as? [[String: Any]]) ?? []

                let added = addedDicts.compactMap(ProcessModule.fromJSON)
                let removed = removedDicts.compactMap(ProcessModule.fromJSON)

                if !removed.isEmpty {
                    let removedBases = Set(removed.map { $0.base })
                    modules.removeAll { removedBases.contains($0.base) }
                }

                modules.append(contentsOf: added)
                markInitialModulesReadyIfNeeded()

                _moduleDeltas.yield(ModuleDelta(added: added, removed: removed))

                return true

            case "threads-changed":
                let addedDicts = (dict["added"] as? [[String: Any]]) ?? []
                let removedIDs = (dict["removed"] as? [Int]) ?? []
                let renamedDicts = (dict["renamed"] as? [[String: Any]]) ?? []

                let addedThreads = addedDicts.compactMap(ProcessThread.fromJSON)

                let removedSet = Set(removedIDs.map { UInt($0) })
                if !removedSet.isEmpty {
                    threads.removeAll { removedSet.contains($0.id) }
                }

                threads.append(contentsOf: addedThreads)

                var renames: [ThreadDelta.Rename] = []
                for entry in renamedDicts {
                    guard let rawID = entry["id"] as? Int else { continue }
                    let tid = UInt(rawID)
                    let newName = entry["name"] as? String
                    if let i = threads.firstIndex(where: { $0.id == tid }) {
                        threads[i].name = newName
                    }
                    renames.append(ThreadDelta.Rename(id: tid, name: newName))
                }

                _threadDeltas.yield(ThreadDelta(
                    added: addedThreads,
                    removed: Array(removedSet),
                    renamed: renames
                ))

                return true

            case "console":
                guard let levelString = dict["level"] as? String,
                    let level = ConsoleLevel(rawValue: levelString),
                    let encodedArgs = dict["args"] as? [Any]
                else {
                    return false
                }

                var values: [JSInspectValue] = []
                for encoded in encodedArgs {
                    guard let value = try? JSInspectValue.decodePacked(tree: encoded, blobBytes: data) else {
                        return false
                    }
                    values.append(value)
                }

                _events.yield(RuntimeEvent(
                    source: .console,
                    payload: .consoleMessage(ConsoleMessage(level: level, values: values))
                ))

                return true

            case "fs:chunk":
                guard let id = dict["id"] as? Int, let chunk = data else { return false }
                fileTransferChannels[id]?.yield(.chunk(chunk))
                return true

            case "fs:ack":
                guard let id = dict["id"] as? Int else { return false }
                fileTransferChannels[id]?.yield(.acknowledged)
                return true

            case "fs:end":
                guard let id = dict["id"] as? Int, let channel = fileTransferChannels.removeValue(forKey: id) else { return false }
                channel.yield(.finished)
                channel.finish()
                return true

            case "fs:error":
                guard let id = dict["id"] as? Int, let message = dict["error"] as? String else { return false }
                fileTransferChannels.removeValue(forKey: id)?.finish(throwing: LumaCoreError.invalidOperation(message))
                return true

            case "itrace:start":
                guard let token = dict["token"] as? Int,
                    let sessionId = dict["sessionId"] as? String,
                    let bufferLocation = dict["bufferLocation"] as? String,
                    let originDict = dict["origin"] as? [String: Any],
                    let origin = parseTraceOrigin(originDict),
                    let bufferDict = dict["buffer"] as? [String: Any],
                    let buffer = TraceBuffer(agentJSON: bufferDict),
                    let scope = TraceScope(agentJSON: dict["scope"]),
                    let registers = (dict["registers"] as? String).flatMap(TraceRegisterRecording.init(rawValue:))
                else { return false }

                let hookTarget = dict["hookTarget"] as? String
                let prologueBytes = dict["prologueBytes"] as? String
                let probes = Self.probeIdentities(dict)
                reportSkippedProbes(dict)
                Task { @MainActor in
                    await self.handleITraceStart(
                        token: token,
                        sessionId: sessionId,
                        origin: origin,
                        buffer: buffer,
                        scope: scope,
                        registers: registers,
                        probes: probes,
                        bufferLocation: bufferLocation,
                        hookTarget: hookTarget,
                        prologueBytes: prologueBytes)
                }
                return true

            case "itrace:probes":
                guard let sessionId = dict["sessionId"] as? String else { return false }
                let probes = Self.probeIdentities(dict)
                reportSkippedProbes(dict)
                Task { @MainActor in
                    await self.pendingTraces[sessionId]?.recorder.identify(probes)
                }
                return true

            case "itrace:fail":
                guard let sessionId = dict["sessionId"] as? String,
                    let originDict = dict["origin"] as? [String: Any],
                    let origin = parseTraceOrigin(originDict),
                    let bufferDict = dict["buffer"] as? [String: Any],
                    let buffer = TraceBuffer(agentJSON: bufferDict),
                    let scope = TraceScope(agentJSON: dict["scope"]),
                    let reason = dict["reason"] as? String
                else { return false }
                handleITraceFailure(sessionId: sessionId, origin: origin, buffer: buffer, scope: scope, reason: reason)
                return true

            case "itrace:stop":
                guard let sessionId = dict["sessionId"] as? String else { return false }
                let lost = dict["lost"] as? Int ?? 0
                let abandoned = dict["abandoned"] as? Bool ?? false
                Task { @MainActor in
                    if abandoned {
                        await self.handleITraceAbandonment(sessionId: sessionId)
                    } else {
                        await self.handleITraceStop(sessionId: sessionId, lost: lost)
                    }
                }
                return true

            case "itrace:chunk":
                guard let sessionId = dict["sessionId"] as? String,
                    let chunkData = data
                else { return false }
                let lost = dict["lost"] as? Int ?? 0
                handleITraceChunk(sessionId: sessionId, data: Array(chunkData), lost: lost)
                return true

            case "luma:marker":
                guard let marker = dict["marker"] as? String else { return false }
                markerArrived(marker)
                return true

            case "instrument-batch":
                guard let items = dict["items"] as? [[String: Any]] else { return false }
                guard let instanceID = (dict["instance_id"] as? String).flatMap(UUID.init(uuidString:)),
                    instruments.contains(where: { $0.id == instanceID })
                else { return true }
                for item in items {
                    let slice: [UInt8]?
                    switch Self.slice(of: item, in: data) {
                    case .success(let bytes):
                        slice = bytes
                    case .failure(let problem):
                        onMalformedMessage?("Dropped a malformed \(item["type"] as? String ?? "untyped") item from an instrument's batch: \(problem.reason)")
                        continue
                    }
                    let envelope: [String: Any] = ["type": "send", "payload": item]
                    if !tryHandleMessage(envelope, data: slice) {
                        _events.yield(RuntimeEvent(source: .repl, payload: .raw(message: envelope, data: slice)))
                    }
                }
                return true

            case "instrument-events-dropped":
                guard let instanceId = dict["instance_id"] as? String, let instanceID = UUID(uuidString: instanceId),
                    let count = dict["count"] as? Int
                else { return false }
                onDroppedAtSource?(.events(instanceID: instanceID, count: count))
                return true

            case "widget-console-dropped":
                guard let context = decodeWidgetContext(dict), let count = dict["count"] as? Int else { return false }
                onDroppedAtSource?(.consoleEntries(instanceID: context.instanceID, widget: context.widget, count: count))
                return true

            case "instrument-event":
                guard let instanceId = dict["instance_id"] as? String,
                    let instrumentID = UUID(uuidString: instanceId),
                    let instrument = instruments.first(where: { $0.id == instrumentID }),
                    let encodedPayload = dict["payload"]
                else {
                    return false
                }

                guard let payload = try? JSInspectValue.decodePacked(tree: encodedPayload, blobBytes: data) else {
                    return false
                }

                _events.yield(RuntimeEvent(
                    source: .instrument(id: instrument.id, name: instrument.sourceIdentifier, displayName: instrument.displayName),
                    payload: .jsValue(payload)
                ))

                return true

            case "instrument-stream-open":
                guard let found = agentStream(in: dict), let label = dict["label"] as? String, let tree = dict["details"],
                    let details = try? JSInspectValue.decodePacked(tree: tree, blobBytes: data)
                else { return false }
                let opened = RuntimeEvent.Traffic(
                    streamID: UUID(), label: label, kind: .opened,
                    streamProtocol: (dict["protocol"] as? String).flatMap(StreamProtocol.init(rawValue:)),
                    messageProtocol: dict["message_protocol"] as? String, local: StreamEndpoint(json: dict["local"]),
                    remote: StreamEndpoint(json: dict["remote"]))
                openStreams[found.stream] = opened
                yieldTraffic(opened, of: found.instrument, details: details, data: nil, placements: [])
                return true

            case "instrument-stream-update":
                guard let found = agentStream(in: dict), let current = openStreams[found.stream],
                    let details = streamUpdateDetails(dict, data: data)
                else { return false }
                let updated = RuntimeEvent.Traffic(
                    streamID: current.streamID, label: dict["label"] as? String ?? current.label, kind: .updated,
                    streamProtocol: current.streamProtocol, messageProtocol: current.messageProtocol,
                    local: updatedEndpoint(dict["local"], replacing: current.local),
                    remote: updatedEndpoint(dict["remote"], replacing: current.remote))
                openStreams[found.stream] = updated
                yieldTraffic(updated, of: found.instrument, details: details, data: nil, placements: [])
                return true

            case "instrument-stream-data":
                guard let found = agentStream(in: dict), let opened = openStreams[found.stream],
                    let kind = (dict["direction"] as? String).flatMap(RuntimeEvent.Traffic.Kind.init(rawValue:)),
                    let size = dict["size"] as? Int, let tree = dict["details"],
                    let position = dict["position"] as? Int, let length = dict["length"] as? Int,
                    let bytes = data, size <= bytes.count,
                    let details = try? JSInspectValue.decodePacked(tree: tree, blobBytes: Array(bytes.dropLast(size))),
                    let placements = dict["placements"] as? [[String: Any]]
                else { return false }
                let transfer = RuntimeEvent.Traffic(
                    streamID: opened.streamID, label: opened.label, kind: kind, position: position, length: length,
                    channel: dict["channel"] as? Int, framing: RuntimeEvent.Traffic.Framing(json: dict["framing"]),
                    streamProtocol: (dict["protocol"] as? String).flatMap(StreamProtocol.init(rawValue:)),
                    start: (dict["start"] as? String).flatMap(RuntimeEvent.Traffic.LaneStart.init(rawValue:)))
                yieldTraffic(
                    transfer, of: found.instrument, details: details, data: Array(bytes.suffix(size)),
                    placements: placements.compactMap(PatternPlacement.init(streamJSON:)))
                return true

            case "instrument-stream-message":
                guard let found = agentStream(in: dict), let opened = openStreams[found.stream],
                    let kind = (dict["direction"] as? String).flatMap(RuntimeEvent.Traffic.Kind.init(rawValue:)),
                    let size = dict["size"] as? Int, let tree = dict["details"], let bytes = data, size <= bytes.count,
                    let details = try? JSInspectValue.decodePacked(tree: tree, blobBytes: Array(bytes.dropLast(size))),
                    let message = decodeStreamMessage(dict, body: Array(bytes.suffix(size))),
                    let placements = dict["placements"] as? [[String: Any]]
                else { return false }
                let bodyBytes = message.body == .bytes ? Array(bytes.suffix(size)) : nil
                let carried = RuntimeEvent.Traffic(
                    streamID: opened.streamID, label: opened.label, kind: kind, length: bodyBytes?.count ?? 0,
                    channel: dict["channel"] as? Int, message: message)
                yieldTraffic(
                    carried, of: found.instrument, details: details, data: bodyBytes,
                    placements: placements.compactMap(PatternPlacement.init(streamJSON:)))
                return true

            case "instrument-stream-close":
                guard let found = agentStream(in: dict), let opened = openStreams.removeValue(forKey: found.stream) else { return false }
                yieldTraffic(
                    RuntimeEvent.Traffic(streamID: opened.streamID, label: opened.label, kind: .closed), of: found.instrument,
                    details: .undefined, data: nil, placements: [])
                return true

            case "widget-counter-set":
                guard let update = decodeCounterSetUpdate(dict) else { return false }
                onWidgetUpdate?(update)
                return true

            case "widget-histogram-set":
                guard let update = decodeHistogramSetUpdate(dict) else { return false }
                onWidgetUpdate?(update)
                return true

            case "widget-histogram-increment":
                guard let update = decodeHistogramIncrementUpdate(dict) else { return false }
                onWidgetUpdate?(update)
                return true

            case "widget-graph-point":
                guard let update = decodeGraphPointUpdate(dict) else { return false }
                onWidgetUpdate?(update)
                return true

            case "widget-list-upsert":
                guard let update = decodeListUpsertUpdate(dict) else { return false }
                onWidgetUpdate?(update)
                return true

            case "widget-list-remove":
                guard let update = decodeListRemoveUpdate(dict) else { return false }
                onWidgetUpdate?(update)
                return true

            case "widget-table-upsert":
                guard let update = decodeTableUpsertUpdate(dict) else { return false }
                onWidgetUpdate?(update)
                return true

            case "widget-table-remove":
                guard let update = decodeTableRemoveUpdate(dict) else { return false }
                onWidgetUpdate?(update)
                return true

            case "widget-hex-set":
                guard let update = decodeHexSetUpdate(dict, data: data) else { return false }
                onWidgetUpdate?(update)
                return true

            case "widget-console-append":
                guard let update = decodeConsoleAppendUpdate(dict, data: data) else { return false }
                onWidgetUpdate?(update)
                return true

            case "widget-console-reply-done":
                guard let update = decodeConsoleReplyDoneUpdate(dict) else { return false }
                onWidgetUpdate?(update)
                return true

            case "widget-view-state":
                guard let context = decodeWidgetContext(dict),
                    let json = dict["json"] as? String,
                    let size = dict["data_size"] as? Int
                else { return false }
                if let update = startViewState(json: json, size: size, of: context) {
                    onWidgetUpdate?(update)
                }
                return true

            case "widget-view-state-data":
                guard let context = decodeWidgetContext(dict) else { return false }
                if let update = continueViewState(with: data ?? [], of: context) {
                    onWidgetUpdate?(update)
                }
                return true

            case "widget-view-event":
                guard let update = decodeViewEvent(dict, data: data) else { return false }
                onWidgetUpdate?(update)
                return true

            case "widget-clear":
                guard let update = decodeClearUpdate(dict) else { return false }
                onWidgetUpdate?(update)
                return true

            case "widget-action-enabled":
                guard let change = decodeActionEnabled(dict) else { return false }
                onActionStateChange?(change)
                return true

            case "instrument-child":
                guard let instanceId = dict["instance_id"] as? String, let instanceID = UUID(uuidString: instanceId),
                    let ref = ChildRef.fromWireJSON(dict["child"]), let title = dict["title"] as? String
                else { return false }
                let badge = (dict["badge"] as? [String: Any]).flatMap { badge -> ChildBadge? in
                    guard let text = badge["text"] as? String else { return nil }
                    return ChildBadge(text: text, tone: (badge["tone"] as? String).flatMap(ChildBadge.Tone.init(rawValue:)) ?? .neutral)
                }
                onChildTraffic?(.upsert(instanceID: instanceID, ref: ref, title: title, subtitle: dict["subtitle"] as? String, badge: badge))
                return true

            case "instrument-child-remove":
                guard let instanceId = dict["instance_id"] as? String, let instanceID = UUID(uuidString: instanceId),
                    let ref = ChildRef.fromWireJSON(dict["child"])
                else { return false }
                onChildTraffic?(.remove(instanceID: instanceID, ref: ref))
                return true

            case "luma:stream":
                guard let stanza = dict["stanza"] as? [String: Any] else { return false }
                onFileStreamTraffic?(.stanza(stanza, data.map { Data($0) }))
                return true

            case "luma:stream-abort":
                guard let actionId = dict["action_id"] as? String, let actionID = UUID(uuidString: actionId),
                    let reason = dict["reason"] as? String
                else { return false }
                onFileStreamTraffic?(.abort(actionID: actionID, reason: reason))
                return true

            case "instrument-actions-reset":
                guard let instanceId = dict["instance_id"] as? String, let instanceID = UUID(uuidString: instanceId) else { return false }
                onActionStateChange?(.reset(instanceID: instanceID))
                return true

            default:
                return false
            }

        case "error":
            guard let text = envelope["description"] as? String else {
                return false
            }
            let fileName = envelope["fileName"] as? String
            let lineNumber = envelope["lineNumber"] as? Int
            let columnNumber = envelope["columnNumber"] as? Int
            let stack = envelope["stack"] as? String

            _events.yield(RuntimeEvent(
                source: .script,
                payload: .jsError(JSError(
                    text: text,
                    fileName: fileName,
                    lineNumber: lineNumber,
                    columnNumber: columnNumber,
                    stack: stack
                ))
            ))
            return true

        default:
            return false
        }
    }

    private func decodeCounterSetUpdate(_ dict: [String: Any]) -> WidgetUpdate? {
        guard let context = decodeWidgetContext(dict),
            let counterObj = dict["counter"] as? [String: Any],
            let value = decodeNumber(counterObj["value"]),
            WidgetCounterValue.isFractionDigits(counterObj["fractionDigits"])
        else { return nil }
        return WidgetUpdate(
            instanceID: context.instanceID,
            widget: context.widget,
            kind: .counterSet(WidgetCounterValue(
                value: value,
                unit: (counterObj["unit"] as? String).map(Self.kept),
                delta: decodeNumber(counterObj["delta"]),
                fractionDigits: counterObj["fractionDigits"] as? Int
            ))
        )
    }

    private func decodeHistogramSetUpdate(_ dict: [String: Any]) -> WidgetUpdate? {
        guard let context = decodeWidgetContext(dict),
            let bucketArr = dict["buckets"] as? [[String: Any]]
        else { return nil }
        let buckets = bucketArr.compactMap { obj -> WidgetHistogramBucket? in
            guard let label = obj["label"] as? String,
                let count = decodeNumber(obj["count"])
            else { return nil }
            return WidgetHistogramBucket(label: label, count: count)
        }
        return WidgetUpdate(instanceID: context.instanceID, widget: context.widget, kind: .histogramSet(buckets))
    }

    private func decodeHistogramIncrementUpdate(_ dict: [String: Any]) -> WidgetUpdate? {
        guard let context = decodeWidgetContext(dict),
            let label = dict["label"] as? String,
            let by = decodeNumber(dict["by"])
        else { return nil }
        return WidgetUpdate(
            instanceID: context.instanceID,
            widget: context.widget,
            kind: .histogramIncrement(label: label, by: by)
        )
    }

    private func decodeGraphPointUpdate(_ dict: [String: Any]) -> WidgetUpdate? {
        guard let context = decodeWidgetContext(dict),
            let pointObj = dict["point"] as? [String: Any],
            let series = pointObj["series"] as? String,
            let x = decodeNumber(pointObj["x"]),
            let y = decodeNumber(pointObj["y"])
        else { return nil }
        let point = WidgetGraphPoint(series: series, x: x, y: y)
        return WidgetUpdate(instanceID: context.instanceID, widget: context.widget, kind: .graphPoint(point))
    }

    private func decodeListUpsertUpdate(_ dict: [String: Any]) -> WidgetUpdate? {
        guard let context = decodeWidgetContext(dict),
            let itemObj = dict["item"] as? [String: Any],
            let id = itemObj["id"] as? String,
            let title = itemObj["title"] as? String
        else { return nil }
        let item = WidgetListItem(
            id: id,
            title: Self.kept(title),
            subtitle: (itemObj["subtitle"] as? String).map(Self.kept),
            accessory: (itemObj["accessory"] as? String).map(Self.kept)
        )
        return WidgetUpdate(instanceID: context.instanceID, widget: context.widget, kind: .listUpsert(item))
    }

    private func decodeListRemoveUpdate(_ dict: [String: Any]) -> WidgetUpdate? {
        guard let context = decodeWidgetContext(dict),
            let itemID = dict["item"] as? String
        else { return nil }
        return WidgetUpdate(instanceID: context.instanceID, widget: context.widget, kind: .listRemove(itemID: itemID))
    }

    private func decodeTableUpsertUpdate(_ dict: [String: Any]) -> WidgetUpdate? {
        guard let context = decodeWidgetContext(dict),
            let rowObj = dict["row"] as? [String: Any],
            let id = rowObj["id"] as? String,
            let cells = rowObj["cells"] as? [String: String]
        else { return nil }
        return WidgetUpdate(
            instanceID: context.instanceID,
            widget: context.widget,
            kind: .tableUpsert(WidgetTableRow(id: id, cells: cells.mapValues(Self.kept)))
        )
    }

    private func decodeTableRemoveUpdate(_ dict: [String: Any]) -> WidgetUpdate? {
        guard let context = decodeWidgetContext(dict),
            let rowID = dict["row"] as? String
        else { return nil }
        return WidgetUpdate(instanceID: context.instanceID, widget: context.widget, kind: .tableRemove(rowID: rowID))
    }

    private func decodeHexSetUpdate(_ dict: [String: Any], data: [UInt8]?) -> WidgetUpdate? {
        guard let context = decodeWidgetContext(dict) else { return nil }
        let bytes: Data
        if let data {
            bytes = Data(data)
        } else if let b64 = (dict["hex"] as? [String: Any])?["bytes"] as? String,
            let decoded = Data(base64Encoded: b64)
        {
            bytes = decoded
        } else {
            return nil
        }
        let baseAddress = decodeAddress((dict["hex"] as? [String: Any])?["base_address"]) ?? 0
        return WidgetUpdate(
            instanceID: context.instanceID,
            widget: context.widget,
            kind: .hexSet(WidgetHexState(bytes: bytes, baseAddress: baseAddress))
        )
    }

    private func decodeConsoleAppendUpdate(_ dict: [String: Any], data: [UInt8]?) -> WidgetUpdate? {
        guard let context = decodeWidgetContext(dict),
            let entryObj = dict["entry"] as? [String: Any],
            let id = entryObj["id"] as? String,
            let kindStr = entryObj["kind"] as? String,
            let kind = WidgetConsoleEntry.Kind(rawValue: kindStr)
        else { return nil }
        let text = Self.kept((entryObj["text"] as? String) ?? "")
        let image = decodeConsoleEntryImage(entryObj["image"], data: data)
        let value = image == nil ? decodeConsoleEntryValue(entryObj["value"], data: data) : nil
        let replyTo = entryObj["reply_to"] as? String
        let entry = WidgetConsoleEntry(id: id, kind: kind, text: text, value: value, image: image, replyTo: replyTo)
        return WidgetUpdate(instanceID: context.instanceID, widget: context.widget, kind: .consoleAppend(entry))
    }

    private static func kept(_ text: String) -> String {
        DisplayTruncation.truncated(text, limit: DisplayTruncation.maxKeptBytes)
    }

    private func decodeConsoleEntryValue(_ raw: Any?, data: [UInt8]?) -> JSInspectValue? {
        guard let raw else { return nil }
        return try? JSInspectValue.decodePacked(tree: raw, blobBytes: data)
    }

    private func decodeConsoleEntryImage(_ raw: Any?, data: [UInt8]?) -> ConsoleImage? {
        guard let obj = raw as? [String: Any],
            let mediaType = obj["media_type"] as? String,
            let width = obj["width"] as? Int,
            let height = obj["height"] as? Int,
            let bytes = data
        else { return nil }
        return ConsoleImage(mediaType: mediaType, data: Data(bytes), width: width, height: height)
    }

    private func decodeConsoleReplyDoneUpdate(_ dict: [String: Any]) -> WidgetUpdate? {
        guard let context = decodeWidgetContext(dict),
            let replyTo = dict["reply_to"] as? String
        else { return nil }
        return WidgetUpdate(
            instanceID: context.instanceID,
            widget: context.widget,
            kind: .consoleReplyDone(inputEntryID: replyTo)
        )
    }

    private func startViewState(json: String, size: Int, of context: (instanceID: UUID, widget: String)) -> WidgetUpdate? {
        let key = InstrumentViews.Key(instanceID: context.instanceID, widget: context.widget)
        assemblingViewStates[key] = nil
        let kind: WidgetUpdate.Kind
        do throws(WidgetViewRefusal) {
            let value = try WidgetViewPayload(json: json).checking(atMost: WidgetViewPayload.maxStateDataBytes)
            guard (0...WidgetViewPayload.maxStateDataBytes).contains(size) else {
                throw .data(bytes: size, most: WidgetViewPayload.maxStateDataBytes)
            }
            guard size > 0 else {
                return WidgetUpdate(
                    instanceID: context.instanceID, widget: context.widget,
                    kind: .viewState(WidgetViewState(revision: 0, payload: value)))
            }
            assemblingViewStates[key] = AssemblingViewState(json: json, data: SharedBytesAssembly(count: size))
            return nil
        } catch {
            kind = .viewRefused("setState was refused: \(error.message)")
        }
        return WidgetUpdate(instanceID: context.instanceID, widget: context.widget, kind: kind)
    }

    private func continueViewState(with piece: [UInt8], of context: (instanceID: UUID, widget: String)) -> WidgetUpdate? {
        let key = InstrumentViews.Key(instanceID: context.instanceID, widget: context.widget)
        guard let assembling = assemblingViewStates[key] else { return nil }

        let data = assembling.data
        guard piece.count <= data.count - data.written else {
            assemblingViewStates[key] = nil
            return WidgetUpdate(
                instanceID: context.instanceID, widget: context.widget,
                kind: .viewRefused("setState was refused: its data ran past the \(data.count) bytes it said it carries"))
        }
        piece.withUnsafeBytes { data.append($0) }
        guard data.isComplete else { return nil }

        assemblingViewStates[key] = nil
        let payload = WidgetViewPayload(json: assembling.json, data: data.finish())
        return WidgetUpdate(
            instanceID: context.instanceID, widget: context.widget,
            kind: .viewState(WidgetViewState(revision: 0, payload: payload)))
    }

    private func decodeViewEvent(_ dict: [String: Any], data: [UInt8]?) -> WidgetUpdate? {
        guard let context = decodeWidgetContext(dict), let json = dict["json"] as? String else { return nil }
        let decoded: WidgetUpdate.Kind
        do throws(WidgetViewRefusal) {
            let payload = WidgetViewPayload(json: json, data: data.map { SharedBytes(copying: $0) })
            decoded = .viewEvent(try payload.checking(atMost: WidgetViewPayload.maxEventDataBytes))
        } catch {
            decoded = .viewRefused("sendEvent was refused: \(error.message)")
        }
        return WidgetUpdate(instanceID: context.instanceID, widget: context.widget, kind: decoded)
    }

    private func decodeClearUpdate(_ dict: [String: Any]) -> WidgetUpdate? {
        guard let context = decodeWidgetContext(dict) else { return nil }
        return WidgetUpdate(instanceID: context.instanceID, widget: context.widget, kind: .clear)
    }

    private func decodeActionEnabled(_ dict: [String: Any]) -> InstrumentActionStateChange? {
        guard let context = decodeWidgetContext(dict),
            let action = dict["action"] as? String,
            let isEnabled = dict["enabled"] as? Bool
        else { return nil }
        return .set(instanceID: context.instanceID, widget: context.widget, action: action, isEnabled: isEnabled)
    }

    private struct BatchItemProblem: Swift.Error {
        let reason: String
    }

    private static func slice(of item: [String: Any], in data: [UInt8]?) -> Result<[UInt8]?, BatchItemProblem> {
        let offset = item["blob_offset"]
        let size = item["blob_size"]
        if offset == nil && size == nil {
            return .success(nil)
        }
        guard let offset = offset as? Int, let size = size as? Int, offset >= 0, size >= 0 else {
            return .failure(BatchItemProblem(reason: "its data offset and size are not both non-negative integers"))
        }
        let bytes = data ?? []
        guard offset <= bytes.count, size <= bytes.count - offset else {
            return .failure(BatchItemProblem(reason: "its \(size) bytes at \(offset) lie outside the batch's \(bytes.count) bytes"))
        }
        return .success(Array(bytes[offset..<offset + size]))
    }

    private struct AgentStream: Hashable {
        let instanceID: UUID
        let number: Int
    }

    private func agentStream(in dict: [String: Any]) -> (instrument: InstrumentRef, stream: AgentStream)? {
        guard let instanceID = (dict["instance_id"] as? String).flatMap(UUID.init(uuidString:)),
            let instrument = instruments.first(where: { $0.id == instanceID }),
            let number = dict["stream"] as? Int
        else { return nil }
        return (instrument, AgentStream(instanceID: instanceID, number: number))
    }

    private func yieldTraffic(
        _ traffic: RuntimeEvent.Traffic, of instrument: InstrumentRef, details: JSInspectValue, data: [UInt8]?,
        placements: [PatternPlacement]
    ) {
        _events.yield(RuntimeEvent(
            source: .instrument(id: instrument.id, name: instrument.sourceIdentifier, displayName: instrument.displayName),
            payload: .jsValue(details),
            data: data,
            traffic: traffic,
            placements: placements
        ))
    }

    private func streamUpdateDetails(_ dict: [String: Any], data: [UInt8]?) -> JSInspectValue? {
        guard let tree = dict["details"] else { return .undefined }
        return try? JSInspectValue.decodePacked(tree: tree, blobBytes: data)
    }

    private func updatedEndpoint(_ json: Any?, replacing current: StreamEndpoint?) -> StreamEndpoint? {
        (json == nil) ? current : StreamEndpoint(json: json)
    }

    private func decodeStreamMessage(_ dict: [String: Any], body: [UInt8]) -> RuntimeEvent.Traffic.Message? {
        let decodedBody: RuntimeEvent.Traffic.Message.Body
        switch dict["body"] as? String {
        case "bytes":
            decodedBody = .bytes
        case "value":
            guard let tree = dict["value"], let value = try? JSInspectValue.decodePacked(tree: tree, blobBytes: body) else { return nil }
            decodedBody = .value(value)
        default:
            decodedBody = .empty
        }
        return RuntimeEvent.Traffic.Message(json: dict, body: decodedBody)
    }

    private func decodeWidgetContext(_ dict: [String: Any]) -> (instanceID: UUID, widget: String)? {
        guard let instanceId = dict["instance_id"] as? String,
            let instanceID = UUID(uuidString: instanceId),
            let widget = WidgetSlot.target(in: dict)
        else { return nil }
        return (instanceID, widget)
    }

    private func decodeNumber(_ raw: Any?) -> Double? {
        if let d = raw as? Double { return d }
        if let i = raw as? Int { return Double(i) }
        if let n = raw as? NSNumber { return n.doubleValue }
        return nil
    }

    private func decodeAddress(_ raw: Any?) -> UInt64? {
        switch raw {
        case let number as NSNumber:
            return number.uint64Value
        case let text as String where text.hasPrefix("0x"):
            return UInt64(text.dropFirst(2), radix: 16)
        case let text as String:
            return UInt64(text)
        default:
            return nil
        }
    }

    private func markInitialModulesReadyIfNeeded() {
        guard moduleSnapshotState == .pending else { return }
        moduleSnapshotState = .ready

        let waiters = moduleSnapshotWaiters
        moduleSnapshotWaiters.removeAll(keepingCapacity: false)
        for w in waiters { w.resume() }
    }

    private func failInitialModulesSnapshotWaitersIfNeeded() {
        guard moduleSnapshotState == .pending else { return }
        moduleSnapshotState = .detached

        let waiters = moduleSnapshotWaiters
        moduleSnapshotWaiters.removeAll(keepingCapacity: false)
        for w in waiters {
            w.resume(throwing: LumaCoreError.invalidOperation("Session detached"))
        }
    }

    public func waitForInitialModulesSnapshot() async throws {
        switch moduleSnapshotState {
        case .ready:
            return
        case .detached:
            throw LumaCoreError.invalidOperation("Session detached")
        case .pending:
            break
        }

        try await withCheckedThrowingContinuation { cont in
            switch moduleSnapshotState {
            case .ready:
                cont.resume()
            case .detached:
                cont.resume(throwing: LumaCoreError.invalidOperation("Session detached"))
            case .pending:
                moduleSnapshotWaiters.append(cont)
            }
        }
    }

    public var evaluateRadare2: ((String) async -> REPLResult.Value)!
    public var onDroppedAtSource: ((DroppedAtSource) -> Void)?
    public var onMalformedMessage: ((String) -> Void)?
    private var markerWaiters: [String: CheckedContinuation<Void, Swift.Error>] = [:]
    private var handledMarkers: Set<String> = []
    private var abandonedMarkers: Set<String> = []
    private var scriptMessagesEnded = false

    public enum DroppedAtSource: Sendable {
        case events(instanceID: UUID, count: Int)
        case consoleEntries(instanceID: UUID, widget: String, count: Int)
    }

    @discardableResult
    public func evalInREPL(_ code: String, language: REPLLanguage = .javascript, cellID: UUID = UUID()) async -> REPLResult? {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        switch language {
        case .javascript:
            return await evalJavaScript(trimmed, cellID: cellID)
        case .r2:
            return await evalRadare2(trimmed, cellID: cellID)
        }
    }

    private func evalJavaScript(_ code: String, cellID: UUID) async -> REPLResult? {
        let (jsCode, pipeline) = splitCodeAndPipeline(code)

        do {
            let anyResult = try await script.exports.evaluate(jsCode, ["raw": pipeline != nil])

            if let pipeline {
                return try await handlePipelineResult(anyResult, cellID: cellID, originalCode: code, pipeline: pipeline)
            }

            guard let jsValue = try? JSInspectValue.decodePacked(from: anyResult) else {
                return nil
            }

            return emitREPLResult(id: cellID, code: code, language: .javascript, value: .js(jsValue))
        } catch {
            return emitREPLResult(id: cellID, code: code, language: .javascript, value: .text("Error: \(error)"))
        }
    }

    private func evalRadare2(_ command: String, cellID: UUID) async -> REPLResult? {
        let value = await evaluateRadare2(command)
        return emitREPLResult(id: cellID, code: command, language: .r2, value: value)
    }

    private func emitREPLResult(id: UUID, code: String, language: REPLLanguage, value: REPLResult.Value) -> REPLResult {
        let result = REPLResult(id: id, code: code, language: language, value: value)
        _replResults.yield(result)
        return result
    }

    private func splitCodeAndPipeline(_ code: String) -> (jsCode: String, pipeline: String?) {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)

        if let range = trimmed.range(of: "|>") {
            let jsPart = trimmed[..<range.lowerBound]
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let pipePart = trimmed[range.upperBound...]
                .trimmingCharacters(in: .whitespacesAndNewlines)

            if !jsPart.isEmpty, !pipePart.isEmpty {
                return (jsPart, pipePart)
            }
        }

        return (trimmed, nil)
    }

    private func handlePipelineResult(
        _ anyResult: Any?,
        cellID: UUID,
        originalCode: String,
        pipeline: String
    ) async throws -> REPLResult {
        if let dict = anyResult as? JSONObject,
            let kind = dict["kind"] as? String,
            kind == "error"
        {
            let text = (dict["text"] as? String) ?? "Unknown error"
            return emitREPLResult(id: cellID, code: originalCode, language: .javascript, value: .text(text))
        }

        if let pair = anyResult as? [Any], pair.count == 2, let bytes = pair[1] as? [UInt8] {
            let outputString = try await runPipelineToString(pipeline, input: Data(bytes))
            return emitREPLResult(id: cellID, code: originalCode, language: .javascript, value: .text(outputString))
        }

        if let bytes = anyResult as? [UInt8] {
            let outputString = try await runPipelineToString(pipeline, input: Data(bytes))
            return emitREPLResult(id: cellID, code: originalCode, language: .javascript, value: .text(outputString))
        }

        if let value = anyResult,
            JSONSerialization.isValidJSONObject(value),
            let inputData = try? JSONSerialization.data(withJSONObject: value)
        {
            let outputString = try await runPipelineToString(pipeline, input: inputData)
            return emitREPLResult(id: cellID, code: originalCode, language: .javascript, value: .text(outputString))
        }

        let s = anyResult.map { String(describing: $0) } ?? "null"
        return emitREPLResult(id: cellID, code: originalCode, language: .javascript, value: .text(s))
    }

    private func runPipelineToString(_ command: String, input: Data) async throws -> String {
        let outputData = try await runPipeline(command, input: input)
        return String(data: outputData, encoding: .utf8) ?? "(\(outputData.count) bytes from pipeline)"
    }

    private func runPipeline(_ command: String, input: Data) async throws -> Data {
        #if os(macOS) || os(Linux)
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let process = Process()
                    process.executableURL = URL(fileURLWithPath: "/bin/sh")
                    process.arguments = ["-lc", command]

                    let stdinPipe = Pipe()
                    let stdoutPipe = Pipe()
                    let stderrPipe = Pipe()

                    process.standardInput = stdinPipe
                    process.standardOutput = stdoutPipe
                    process.standardError = stderrPipe

                    try process.run()

                    stdinPipe.fileHandleForWriting.write(input)
                    stdinPipe.fileHandleForWriting.closeFile()

                    process.waitUntilExit()

                    let out = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                    let err = stderrPipe.fileHandleForReading.readDataToEndOfFile()

                    if process.terminationStatus != 0 {
                        let stderrText = String(data: err, encoding: .utf8) ?? ""
                        let error = NSError(
                            domain: "REPLPipeline",
                            code: Int(process.terminationStatus),
                            userInfo: [
                                NSLocalizedDescriptionKey:
                                    "Pipeline \"\(command)\" failed with status \(process.terminationStatus)",
                                "stderr": stderrText,
                            ]
                        )
                        continuation.resume(throwing: error)
                        return
                    }

                    continuation.resume(returning: out)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
        #else
        throw LumaCoreError.notSupported("Running shell pipelines is only supported on macOS and Linux")
        #endif
    }

    public var completeRadare2: ((String, Int) async -> [REPLCompletion])!

    public func completeInREPL(code: String, cursor: Int, language: REPLLanguage = .javascript) async -> [REPLCompletion] {
        let head = String(code.prefix(cursor)).trimmingCharacters(in: .whitespaces)
        if head.hasPrefix(":") {
            return modeCommandCompletions(typed: head.dropFirst().lowercased())
        }
        switch language {
        case .javascript:
            return await completeJavaScript(code: code, cursor: cursor)
        case .r2:
            return await completeRadare2(code, cursor)
        }
    }

    private func modeCommandCompletions(typed: String) -> [REPLCompletion] {
        [
            ("js", "Evaluate JavaScript in the target process"),
            ("r2", "Disassemble and analyze with radare2"),
        ]
        .filter { $0.0.hasPrefix(typed) }
        .map { REPLCompletion(insertText: $0.0, displayText: ":\($0.0)", detailText: $0.1) }
    }

    private func annotatedCompletion(_ name: String, base: String?) -> REPLCompletion {
        let detail = base.flatMap { FridaTypeIndex.detail(for: "\($0).\(name)") } ?? FridaTypeIndex.detail(for: name)
        guard let detail else { return REPLCompletion(name) }
        return REPLCompletion(insertText: name, displayText: name, detailText: detail)
    }

    private func completeJavaScript(code: String, cursor: Int) async -> [REPLCompletion] {
        do {
            let anyResult = try await script.exports.complete(code, cursor)

            if let items = anyResult as? [[String: Any]] {
                let base = Self.completionBase(code: code, cursor: cursor)
                let members = items.compactMap { item -> (name: String, callable: Bool)? in
                    guard let name = item["name"] as? String else { return nil }
                    return (name, (item["callable"] as? Bool) ?? false)
                }
                return members.sorted(by: Self.memberPrecedes).map { annotatedCompletion($0.name, base: base) }
            }
        } catch {
            yieldEngineEvent(subsystem: "repl", level: .warning, text: "Failed to fetch REPL completions: \(error)")
        }

        return []
    }

    private static func completionBase(code: String, cursor: Int) -> String? {
        let end = code.index(code.startIndex, offsetBy: min(cursor, code.count))
        let prefix = code[..<end]
        var start = prefix.endIndex
        while start > prefix.startIndex {
            let prev = prefix.index(before: start)
            let ch = prefix[prev]
            guard ch.isLetter || ch.isNumber || ch == "_" || ch == "$" || ch == "." else { break }
            start = prev
        }
        let token = prefix[start...]
        guard let lastDot = token.lastIndex(of: ".") else { return nil }
        let base = token[..<lastDot]
        let segment = base.lastIndex(of: ".").map { base[base.index(after: $0)...] } ?? base[...]
        return segment.isEmpty ? nil : String(segment)
    }

    private static func memberPrecedes(_ a: (name: String, callable: Bool), _ b: (name: String, callable: Bool)) -> Bool {
        if a.callable != b.callable { return !a.callable }
        let aUnderscored = a.name.hasPrefix("_")
        let bUnderscored = b.name.hasPrefix("_")
        if aUnderscored != bUnderscored { return bUnderscored }
        return a.name.lowercased() < b.name.lowercased()
    }

    public func evaluateJavaScript(_ code: String) async throws -> JSInspectValue {
        let packed = try await script.exports.evaluate(code, ["raw": false])
        return try JSInspectValue.decodePacked(from: packed)
    }

    public func readRemoteMemory(at address: UInt64, count: Int) async throws -> [UInt8] {
        let addr = String(format: "0x%llx", address)
        let any = try await script.exports.readMemory(addr, count)
        guard let bytes = any as? [UInt8] else {
            throw LumaCoreError.protocolViolation("Invalid reply")
        }
        return bytes
    }

    public func filesystemRoots() async throws -> RemoteFilesystemRoots? {
        let raw = try await script.exports.getFilesystemRoots()
        if raw is NSNull { return nil }
        guard let dict = raw as? [String: Any], let roots = RemoteFilesystemRoots.fromJSON(dict) else {
            throw LumaCoreError.protocolViolation("getFilesystemRoots: unexpected response shape")
        }
        return roots
    }

    public func listDirectory(at path: String) async throws -> RemoteDirectoryListing {
        let raw = try await script.exports.listDirectory(path)
        guard let dict = raw as? [String: Any], let listing = RemoteDirectoryListing.fromJSON(dict) else {
            throw LumaCoreError.protocolViolation("listDirectory: unexpected response shape")
        }
        return listing
    }

    public func upload(_ sources: [URL], into directory: String) -> RemoteFileTransfer {
        let transfer = RemoteFileTransfer(direction: .upload, itemNames: sources.map(\.lastPathComponent))
        track(transfer) { [unowned self] transfer in
            let entries = try sources.flatMap(LocalTreeEntry.walk)
            transfer.beginTransferring(totalBytes: entries.reduce(0) { $0 + $1.size })
            for entry in entries {
                try Task.checkCancellation()
                let remotePath = entry.components.reduce(directory, RemotePath.join)
                transfer.beginItem(named: entry.components.last!)
                switch entry.kind {
                case .directory:
                    _ = try await script.exports.makeDirectory(remotePath)
                case .file:
                    try await pushFile(from: entry.url, to: remotePath) { transfer.advance(by: $0) }
                }
            }
        }
        return transfer
    }

    public func download(_ remotePath: String, to destination: URL) -> RemoteFileTransfer {
        let transfer = RemoteFileTransfer(direction: .download, itemNames: [destination.lastPathComponent])
        track(transfer) { [unowned self] transfer in
            try? FileManager.default.removeItem(at: destination)
            try await download([(remotePath, destination)], reportingTo: transfer)
        }
        return transfer
    }

    public func download(_ remotePaths: [String], into directory: URL) -> RemoteFileTransfer {
        let transfer = RemoteFileTransfer(direction: .download, itemNames: remotePaths.map(RemotePath.lastComponent(of:)))
        track(transfer) { [unowned self] transfer in
            var claimed = Set<String>()
            let roots = remotePaths.map { remotePath in
                let destination = Self.unclaimedDestination(for: RemotePath.lastComponent(of: remotePath), in: directory, claimed: &claimed)
                return (remotePath, destination)
            }
            try await download(roots, reportingTo: transfer)
        }
        return transfer
    }

    public func removeItems(at remotePaths: [String]) async throws {
        for remotePath in remotePaths {
            do {
                _ = try await script.exports.removePath(remotePath)
            } catch {
                throw LumaCoreError.invalidOperation("\(RemotePath.lastComponent(of: remotePath)): \(error.localizedDescription)")
            }
        }
    }

    private func download(_ roots: [(remotePath: String, destination: URL)], reportingTo transfer: RemoteFileTransfer) async throws {
        var plan: [(entry: RemoteTreeEntry, destination: URL)] = []
        for root in roots {
            for entry in try await walkRemoteTree(root.remotePath) {
                plan.append((entry, entry.components.dropFirst().reduce(root.destination) { $0.appendingPathComponent($1) }))
            }
            try Task.checkCancellation()
        }
        transfer.beginTransferring(totalBytes: plan.reduce(0) { $0 + $1.entry.size })
        do {
            for (entry, destination) in plan {
                try Task.checkCancellation()
                transfer.beginItem(named: entry.components.last!)
                switch entry.kind {
                case .directory:
                    try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
                case .file:
                    try await pullFile(at: entry.path, to: destination) { transfer.advance(by: $0) }
                }
            }
        } catch {
            for root in roots {
                try? FileManager.default.removeItem(at: root.destination)
            }
            throw error
        }
    }

    private func walkRemoteTree(_ path: String) async throws -> [RemoteTreeEntry] {
        let raw = try await script.exports.walkTree(path)
        guard let items = raw as? [[String: Any]] else {
            throw LumaCoreError.protocolViolation("walkTree: unexpected response shape")
        }
        return items.compactMap(RemoteTreeEntry.fromJSON)
    }

    private func pullFile(at path: String, to destination: URL, onProgress: (Int64) -> Void) async throws {
        let (id, events) = openFileTransferChannel()
        defer { fileTransferChannels[id] = nil }
        _ = FileManager.default.createFile(atPath: destination.path, contents: nil)
        let handle = try FileHandle(forWritingTo: destination)
        defer { try? handle.close() }
        _ = try await script.exports.pullFile(path, id)
        for try await event in events {
            guard case .chunk(let chunk) = event else { return }
            try handle.write(contentsOf: chunk)
            onProgress(Int64(chunk.count))
        }
        _ = try? await script.exports.cancelPull(id)
        throw CancellationError()
    }

    private func pushFile(from source: URL, to path: String, onProgress: (Int64) -> Void) async throws {
        let (id, events) = openFileTransferChannel()
        defer { fileTransferChannels[id] = nil }
        let handle = try FileHandle(forReadingFrom: source)
        defer { try? handle.close() }
        _ = try await script.exports.pushFile(path, id)
        let messageType = "fs:push:\(id)"
        var replies = events.makeAsyncIterator()
        var unacknowledged = 0
        do {
            while let chunk = try handle.read(upToCount: Self.fileTransferChunkSize), !chunk.isEmpty {
                if unacknowledged == Self.fileTransferWindow {
                    try await awaitReply(from: &replies)
                    unacknowledged -= 1
                }
                try Task.checkCancellation()
                script.post(["type": messageType, "action": "write"], data: Array(chunk))
                unacknowledged += 1
                onProgress(Int64(chunk.count))
            }
        } catch is CancellationError {
            script.post(["type": messageType, "action": "cancel"])
            throw CancellationError()
        }
        script.post(["type": messageType, "action": "end"])
        for _ in 0..<unacknowledged {
            try await awaitReply(from: &replies)
        }
        try await awaitReply(from: &replies)
    }

    private func awaitReply(from replies: inout AsyncThrowingStream<FileTransferEvent, Swift.Error>.Iterator) async throws {
        guard try await replies.next(isolation: #isolation) != nil else { throw CancellationError() }
    }

    private func track(_ transfer: RemoteFileTransfer, _ body: @escaping @MainActor (RemoteFileTransfer) async throws -> Void) {
        fileTransfers.append(transfer)
        transfer.start { [weak self] transfer in
            defer { self?.fileTransfers.removeAll { $0 === transfer } }
            try await body(transfer)
        }
    }

    private static func unclaimedDestination(for name: String, in directory: URL, claimed: inout Set<String>) -> URL {
        let base = (name as NSString).deletingPathExtension
        let pathExtension = (name as NSString).pathExtension
        var candidate = name
        var counter = 2
        while claimed.contains(candidate) || FileManager.default.fileExists(atPath: directory.appendingPathComponent(candidate).path) {
            candidate = pathExtension.isEmpty ? "\(base) \(counter)" : "\(base) \(counter).\(pathExtension)"
            counter += 1
        }
        claimed.insert(candidate)
        return directory.appendingPathComponent(candidate)
    }

    private static let fileTransferChunkSize = 256 * 1024
    private static let fileTransferWindow = 4

    private func openFileTransferChannel() -> (id: Int, events: AsyncThrowingStream<FileTransferEvent, Swift.Error>) {
        let id = nextFileTransferID
        nextFileTransferID += 1
        let (events, channel) = AsyncThrowingStream<FileTransferEvent, Swift.Error>.makeStream()
        fileTransferChannels[id] = channel
        return (id, events)
    }

    private func failFileTransferChannels() {
        let channels = fileTransferChannels.values
        fileTransferChannels.removeAll()
        for channel in channels {
            channel.finish(throwing: LumaCoreError.invalidOperation("Session detached"))
        }
    }

    private enum FileTransferEvent: Sendable {
        case chunk([UInt8])
        case acknowledged
        case finished
    }

    public func writeRemoteMemory(at address: UInt64, bytes: [UInt8]) async throws {
        let addr = String(format: "0x%llx", address)
        _ = try await script.exports.writeMemory(addr, bytes)
    }

    public func anchor(for address: UInt64) -> AddressAnchor {
        if let m = modules.first(where: { address >= $0.base && address < ($0.base + $0.size) }) {
            return .moduleOffset(name: m.name, offset: address - m.base)
        }
        return .absolute(address)
    }

    public func resolve(_ anchor: AddressAnchor) async throws -> UInt64 {
        try await waitForInitialModulesSnapshot()

        switch anchor {
        case .absolute(let a):
            return a

        case .moduleOffset(let name, let offset):
            guard let m = modules.first(where: { $0.name == name || $0.path == name }) else {
                throw LumaCoreError.invalidArgument("Module '\(name)' not loaded in the current process")
            }
            return m.base &+ offset

        case .moduleExport(let name, _):
            guard modules.first(where: { $0.name == name || $0.path == name }) != nil else {
                throw LumaCoreError.invalidArgument("Module '\(name)' not loaded in the current process")
            }
            return try await lookupAnchor(anchor)

        case .objcMethod, .swiftFunc, .debugSymbol:
            return try await lookupAnchor(anchor)

        case .javaMethod:
            throw LumaCoreError.invalidOperation("\(anchor.displayString) is a Java method and has no native address")
        }
    }

    public func resolveSyncIfReady(_ anchor: AddressAnchor) throws -> UInt64 {
        guard moduleSnapshotState == .ready else {
            if moduleSnapshotState == .detached {
                throw LumaCoreError.invalidOperation("Session detached")
            }
            throw LumaCoreError.invalidOperation("Initial modules snapshot not ready")
        }

        switch anchor {
        case .absolute(let a):
            return a

        case .moduleOffset(let name, let offset):
            guard let m = modules.first(where: { $0.name == name }) else {
                throw LumaCoreError.invalidArgument("Module '\(name)' not loaded")
            }
            return m.base &+ offset

        case .moduleExport, .objcMethod, .swiftFunc, .debugSymbol:
            throw LumaCoreError.invalidOperation("\(anchor.displayString) requires async resolution")

        case .javaMethod:
            throw LumaCoreError.invalidOperation("\(anchor.displayString) is a Java method and has no native address")
        }
    }

    private func lookupAnchor(_ anchor: AddressAnchor) async throws -> UInt64 {
        let raw = try await script.exports.lookupAnchorAddress(anchor.toJSON())
        guard let rawString = raw as? String else {
            throw LumaCoreError.invalidArgument("Could not resolve \(anchor.displayString)")
        }
        return try parseAgentHexAddress(rawString)
    }

    public func symbolicate(addresses: [UInt64]) async throws -> [SymbolicateResult?] {
        let hexAddresses = await Task.detached { addresses.map { String(format: "0x%llx", $0) } }.value
        let raw: Any?
        switch symbolSource {
        case .agent:
            raw = try await script.exports.symbolicate(hexAddresses)
        case .agentTrackedBySystem(let drainService), .system(let drainService):
            raw = try await drainService.symbolicate(pid: pid, addresses: hexAddresses)
        case .unavailable:
            throw LumaCoreError.invalidOperation("The process is gone")
        }

        guard let arr = raw as? [Any], arr.count == addresses.count else {
            throw LumaCoreError.protocolViolation("Invalid reply")
        }

        return try arr.map(decodeSymbolicateEntry)
    }

    private func decodeSymbolicateEntry(_ entry: Any) throws -> SymbolicateResult? {
        if entry is NSNull { return nil }

        guard let dict = entry as? [String: Any],
            let module = dict["module"] as? String,
            let name = dict["name"] as? String
        else {
            throw LumaCoreError.protocolViolation("Invalid reply")
        }

        let offset = (dict["offset"] as? NSNumber).map { UInt64(truncating: $0) }
        let source = decodeSymbolSource(from: dict)

        return SymbolicateResult(module: module, name: name, offset: offset, source: source)
    }

    private func decodeSymbolSource(from dict: [String: Any]) -> SymbolicateResult.SourceLocation? {
        guard let file = dict["file"] as? String,
            let line = dict["line"] as? Int
        else { return nil }
        let column = dict["column"] as? Int
        return SymbolicateResult.SourceLocation(file: file, line: line, column: column)
    }

    public func fetchThreadSnapshot(id: UInt) async throws -> ThreadSnapshot? {
        let raw = try await script.exports.getThreadSnapshot(Int(id))
        if raw is NSNull { return nil }
        guard let dict = raw as? [String: Any] else {
            throw LumaCoreError.protocolViolation("getThreadSnapshot: unexpected response shape")
        }
        return ThreadSnapshot.fromJSON(dict)
    }

    public func enumerateModuleFunctions(name: String) async throws -> [ModuleFunction] {
        let raw = try await script.exports.enumerateModuleFunctions(name)
        guard let rows = raw as? [[String: Any]] else {
            throw LumaCoreError.protocolViolation("enumerateModuleFunctions: unexpected response shape")
        }
        return rows.compactMap(ModuleFunction.fromJSON)
    }

    public func enumerateModuleSymbols(name: String) async throws -> ModuleSymbolBundle {
        let raw = try await script.exports.enumerateModuleSymbols(name)
        guard let dict = raw as? [String: Any] else {
            throw LumaCoreError.protocolViolation("enumerateModuleSymbols: unexpected response shape")
        }
        return ModuleSymbolBundle.fromJSON(dict)
    }

    public func queryModuleSymbols(
        name: String,
        category: ModuleSymbolCategory,
        query: String,
        offset: Int = 0,
        limit: Int = ModuleSymbolPage.pageSize
    ) async throws -> ModuleSymbolPage {
        let raw = try await script.exports.queryModuleSymbols(JSValue([
            "module": name,
            "category": category.rawValue,
            "query": query,
            "offset": offset,
            "limit": limit,
        ]))
        guard let dict = raw as? [String: Any] else {
            throw LumaCoreError.protocolViolation("queryModuleSymbols: unexpected response shape")
        }
        return ModuleSymbolPage.fromJSON(dict, category: category)
    }

    public func outlineModule(name: String) async throws -> ModuleOutline {
        let raw = try await script.exports.outlineModule(name)
        guard let dict = raw as? [String: Any] else {
            throw LumaCoreError.protocolViolation("outlineModule: unexpected response shape")
        }
        return try ModuleOutline.fromJSON(dict)
    }

    public func describeSwiftType(module: String, type: SwiftTypeSummary) async throws -> SwiftTypeDescription {
        let raw = try await script.exports.describeSwiftType(JSValue(module), JSValue(type.json))
        guard let dict = raw as? [String: Any] else {
            throw LumaCoreError.protocolViolation("describeSwiftType: unexpected response shape")
        }
        return try SwiftTypeDescription.fromJSON(dict)
    }

    public func enumerateModuleRanges(name: String) async throws -> [ModuleRange] {
        let raw = try await script.exports.enumerateModuleRanges(name)
        guard let arr = raw as? [[String: Any]] else {
            throw LumaCoreError.protocolViolation("enumerateModuleRanges: unexpected response shape")
        }
        return arr.compactMap { entry in
            guard let offsetStr = entry["offset"] as? String,
                let offset = UInt64(offsetStr.dropFirst(2), radix: 16),
                let size = entry["size"] as? Int,
                let protection = entry["protection"] as? String
            else { return nil }
            return ModuleRange(offset: offset, size: UInt64(size), protection: protection)
        }
    }

    public func getModuleIdentity(name: String) async throws -> String? {
        let raw = try await script.exports.getModuleIdentity(name)
        return raw as? String
    }

    public func findRangeByAddress(_ address: UInt64) async throws -> ProcessRange? {
        let raw = try await script.exports.findRangeByAddress("0x" + String(address, radix: 16))
        guard let entry = raw as? [String: Any] else { return nil }
        guard let baseStr = entry["base"] as? String,
            let size = entry["size"] as? Int,
            let protection = entry["protection"] as? String
        else { return nil }
        let trimmed = baseStr.hasPrefix("0x") ? String(baseStr.dropFirst(2)) : baseStr
        guard let base = UInt64(trimmed, radix: 16) else { return nil }
        return ProcessRange(base: base, size: UInt64(size), protection: protection, filePath: entry["filePath"] as? String)
    }

    public struct ModuleRange: Sendable, Hashable, Codable {
        public let offset: UInt64
        public let size: UInt64
        public let protection: String

        public init(offset: UInt64, size: UInt64, protection: String) {
            self.offset = offset
            self.size = size
            self.protection = protection
        }

        private enum CodingKeys: String, CodingKey {
            case offset
            case size
            case protection
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            offset = try ModuleOffset.decode(.offset, from: c)
            size = try c.decode(UInt64.self, forKey: .size)
            protection = try c.decode(String.self, forKey: .protection)
        }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(ModuleOffset.number(offset), forKey: .offset)
            try c.encode(size, forKey: .size)
            try c.encode(protection, forKey: .protection)
        }
    }

    public struct ProcessRange: Sendable, Hashable {
        public let base: UInt64
        public let size: UInt64
        public let protection: String
        public let filePath: String?
    }

    public func resolveTargets(scope: String, query: String) async throws -> [[String: Any]] {
        let raw = try await script.exports.resolveTargets([
            "scope": scope,
            "query": query,
        ])
        guard let arr = raw as? [[String: Any]] else {
            throw LumaCoreError.protocolViolation("resolveTargets: unexpected response shape")
        }
        return arr
    }

    public func fetchProcessInfo() async -> ProcessInfo? {
        guard let anyInfo = try? await script.exports.getProcessInfo(),
            JSONSerialization.isValidJSONObject(anyInfo),
            let data = try? JSONSerialization.data(withJSONObject: anyInfo),
            let info = try? JSONDecoder().decode(ProcessInfo.self, from: data)
        else {
            return nil
        }
        processInfo = info
        mainModule = info.mainModule.map { main in
            ProcessModule(
                name: main.name,
                path: main.path,
                base: main.parsedBase,
                size: UInt64(main.size))
        }
        return info
    }

    public struct ProcessInfo: Codable, Sendable {
        public let platform: String
        public let arch: String
        public let pointerSize: Int
        public let mainModule: MainModule?
        public let identity: String

        public struct MainModule: Codable, Sendable {
            public let name: String
            public let path: String
            public let base: String
            public let size: Int

            var parsedBase: UInt64 {
                let trimmed = base.hasPrefix("0x") ? String(base.dropFirst(2)) : base
                return UInt64(trimmed, radix: 16) ?? 0
            }
        }
    }

    public func addInstrument(_ ref: InstrumentRef) {
        instruments.append(ref)
    }

    public func removeInstrument(id: UUID) {
        instruments.removeAll { $0.id == id }
    }

    public func markInstrumentAttached(id: UUID) {
        if let i = instruments.firstIndex(where: { $0.id == id }) {
            instruments[i].attachment = .attached
            instruments[i].status = nil
        }
    }

    public func markInstrumentDetached(id: UUID) {
        if let i = instruments.firstIndex(where: { $0.id == id }) {
            instruments[i].attachment = .detached
        }
    }

    public func setInstrumentStatus(id: UUID, _ status: InstrumentStatus) {
        if let i = instruments.firstIndex(where: { $0.id == id }) {
            instruments[i].attachment = .detached
            instruments[i].status = status
        }
    }

    public func clearInstrumentStatus(id: UUID) {
        if let i = instruments.firstIndex(where: { $0.id == id }) {
            instruments[i].status = nil
        }
    }

    public func replaceComponentStatuses(instrumentID: UUID, _ statuses: [UUID: InstrumentStatus]) {
        if let i = instruments.firstIndex(where: { $0.id == instrumentID }) {
            instruments[i].componentStatuses = statuses
        }
    }

    public func updateInstrumentConfig(id: UUID, configJSON: Data) {
        if let i = instruments.firstIndex(where: { $0.id == id }) {
            instruments[i].configJSON = configJSON
        }
    }

    public func renameInstrument(id: UUID, displayName: String) {
        if let i = instruments.firstIndex(where: { $0.id == id }) {
            instruments[i].displayName = displayName
        }
    }

    public func loadInstrumentOnAgent(
        instanceID: UUID,
        moduleName: String,
        source: String,
        config: Any,
        restored: [String: Any] = [:],
        childTemplates: [String] = [],
        patterns: InstrumentPatterns = .empty
    ) async throws {
        try await marked { marker in
            try await script.exports.loadInstrument(JSValue([
                "instanceId": instanceID.uuidString,
                "moduleName": moduleName,
                "source": source,
                "config": config,
                "restored": restored,
                "childTemplates": childTemplates,
                "patterns": ["folder": patterns.folder, "sources": patterns.sources],
                "marker": marker,
            ]))
        }
    }

    public func disposeInstrumentOnAgent(instanceID: UUID) async throws {
        assemblingViewStates = assemblingViewStates.filter { $0.key.instanceID != instanceID }
        _ = try await marked { marker in
            try await script.exports.disposeInstrument(JSValue(["instanceId": instanceID.uuidString, "marker": marker]))
        }
    }

    public func pushInstrumentConfig(instanceID: UUID, config: Any) async throws {
        try await marked { marker in
            try await script.exports.updateInstrumentConfig(JSValue([
                "instanceId": instanceID.uuidString,
                "config": config,
                "marker": marker,
            ]))
        }
    }

    func invokeWidgetAction(
        instanceID: UUID,
        widget: String,
        action: String,
        item: String?,
        actionID: UUID,
        savesFile: Bool
    ) async throws -> HandlerOutcome {
        var payload: [String: Any] = [
            "instanceId": instanceID.uuidString,
            "action": action,
            "actionId": actionID.uuidString,
            "savesFile": savesFile,
        ]
        WidgetSlot.addTarget(widget, to: &payload)
        if let item { payload["item"] = item }
        return try await marked { marker in
            payload["marker"] = marker
            return HandlerOutcome(try await script.exports.invokeWidgetAction(JSValue(payload)))
        }
    }

    @discardableResult
    private func marked<T>(_ call: (String) async throws -> T) async throws -> T {
        let marker = UUID().uuidString
        let result: T
        do {
            result = try await call(marker)
        } catch {
            abandon(marker)
            throw error
        }
        try await handled(marker)
        return result
    }

    private func handled(_ marker: String) async throws {
        guard handledMarkers.remove(marker) == nil else { return }
        guard !scriptMessagesEnded else { throw Self.scriptGone }
        try await withCheckedThrowingContinuation { markerWaiters[marker] = $0 }
    }

    private func abandon(_ marker: String) {
        if handledMarkers.remove(marker) == nil {
            abandonedMarkers.insert(marker)
        }
    }

    private func markerArrived(_ marker: String) {
        if let waiter = markerWaiters.removeValue(forKey: marker) {
            waiter.resume()
        } else if abandonedMarkers.remove(marker) == nil {
            handledMarkers.insert(marker)
        }
    }

    private func endScriptMessages() {
        scriptMessagesEnded = true
        handledMarkers.removeAll()
        abandonedMarkers.removeAll()
        let waiters = markerWaiters
        markerWaiters.removeAll()
        for waiter in waiters.values {
            waiter.resume(throwing: Self.scriptGone)
        }
    }

    private static let scriptGone = LumaCoreError.invalidOperation("The process's agent went away before it finished.")

    public func postViewMessage(instanceID: UUID, widget: String, payload: WidgetViewPayload, from sender: CollaborationSession.UserInfo?) {
        var message: [String: Any] = [
            "type": "luma:view-message",
            "instance_id": instanceID.uuidString,
            "value": payload.value as Any,
        ]
        WidgetSlot.addTarget(widget, to: &message)
        if let sender {
            message["from"] = ["id": sender.id, "name": sender.name]
        }
        script.post(message, data: payload.data?.array)
    }

    func submitConsoleInput(
        instanceID: UUID,
        widget: String,
        entryID: String,
        text: String,
        actionID: UUID,
        savesFile: Bool
    ) async throws -> HandlerOutcome {
        var payload: [String: Any] = [
            "instanceId": instanceID.uuidString,
            "entryId": entryID,
            "text": text,
            "actionId": actionID.uuidString,
            "savesFile": savesFile,
        ]
        WidgetSlot.addTarget(widget, to: &payload)
        return try await marked { marker in
            payload["marker"] = marker
            return HandlerOutcome(try await script.exports.submitConsoleInput(JSValue(payload)))
        }
    }

    func postFileStreamStanza(_ stanza: [String: Any]) {
        script.post(["type": "luma:stream", "stanza": stanza])
    }

    func handleITraceStart(
        token: Int,
        sessionId: String,
        origin: ITrace.Origin,
        buffer: TraceBuffer,
        scope: TraceScope,
        registers: TraceRegisterRecording,
        probes: TraceProbeIdentities,
        bufferLocation: String,
        hookTarget: String?,
        prologueBytes: String?
    ) async {
        let traceID = UUID(uuidString: sessionId) ?? UUID()
        let recorder = TraceRecorder(
            sessionId: sessionId, hookTarget: hookTarget, prologueBytes: prologueBytes, registers: registers,
            syscallTable: processInfo.flatMap { SyscallTable(platform: $0.platform, arch: $0.arch) }, file: traceFile(id: traceID))
        let pending = PendingTrace(
            id: traceID,
            origin: origin,
            buffer: buffer,
            scope: scope,
            displayName: traceDisplayName(for: origin),
            startedAt: Date(),
            recorder: recorder,
            drain: .inAgent
        )
        pendingTraces[sessionId] = pending
        emitRunningTrace(pending, progress: recorder.initialProgress)
        followUpdates(of: pending, sessionId: sessionId)
        await recorder.identify(probes)

        let drain = await negotiateDrain(sessionId: sessionId, bufferLocation: bufferLocation)
        pendingTraces[sessionId]?.drain = drain
        await recorder.start(drainingFrom: drain.service)
        script.post(["type": "itrace:ack:\(token)", "drain": drain.agentMode])
    }

    // A negotiated trace blocks awaiting this ack before it arms Stalker, so the
    // out-of-process remap (which may crash the target) is established here,
    // while the target is held and the buffer is intact. A deferred trace cannot
    // block, so its buffer is mapped while the target runs, which can fail; the
    // agent is told the fallback in the ack and drains in-agent instead.
    private func negotiateDrain(sessionId: String, bufferLocation: String) async -> Drain {
        guard let drainService,
            await drainService.openBuffer(sessionId: sessionId, location: bufferLocation)
        else {
            return .inAgent
        }

        await trackProcessSymbols(with: drainService)
        return .system(drainService)
    }

    private func trackProcessSymbols(with drainService: SystemDrainService) async {
        guard case .agent = symbolSource, await drainService.trackSymbols(pid: pid) else { return }
        symbolSource = .agentTrackedBySystem(drainService)
    }

    func failedStart(ofTrace id: UUID, during starting: () async -> Void) async -> ITrace? {
        watchedTraceStarts[id] = .watching
        await starting()
        guard case .failed(let trace) = watchedTraceStarts.removeValue(forKey: id) else { return nil }
        return trace
    }

    func handleITraceFailure(sessionId: String, origin: ITrace.Origin, buffer: TraceBuffer, scope: TraceScope, reason: String) {
        let pending = pendingTraces.removeValue(forKey: sessionId)
        let trace = ITrace(
            id: pending?.id ?? UUID(uuidString: sessionId) ?? UUID(),
            sessionID: sessionID,
            origin: origin,
            buffer: buffer,
            scope: scope,
            displayName: traceDisplayName(for: origin),
            startedAt: pending?.startedAt ?? Date(),
            stoppedAt: Date(),
            failureReason: reason
        )
        if watchedTraceStarts[trace.id] != nil {
            watchedTraceStarts[trace.id] = .failed(trace)
        }
        _traceUpdates.yield(.changed(trace))

        if let pending {
            Task { @MainActor in
                await self.discard(pending, sessionId: sessionId)
            }
        }
    }

    private static func probeIdentities(_ dict: [String: Any]) -> TraceProbeIdentities {
        TraceProbeIdentities(
            samples: identities(dict["samples"]) { object in
                TraceSampleOrigin(agentJSON: object["origin"]).map { TraceSampleIdentity(origin: $0, label: object["label"] as? String) }
            },
            patches: identities(dict["patches"]) { object in
                (object["patch"] as? String).flatMap(UUID.init(uuidString:)).map {
                    TracePatchIdentity(patch: $0, label: object["label"] as? String)
                }
            })
    }

    private static func identities<Identity>(_ raw: Any?, _ identity: ([String: Any]) -> Identity?) -> [UInt32: Identity] {
        let objects = raw as? [[String: Any]] ?? []
        return Dictionary(
            objects.compactMap { object -> (UInt32, Identity)? in
                guard let id = object["id"] as? Int, let identity = identity(object) else { return nil }
                return (UInt32(id), identity)
            }
        ) { _, latest in latest }
    }

    private func reportSkippedProbes(_ dict: [String: Any]) {
        for (key, noun) in [("skippedSamples", "sample"), ("skippedPatches", "patch")] {
            for skipped in dict[key] as? [[String: Any]] ?? [] {
                guard let title = skipped["title"] as? String, let reason = skipped["reason"] as? String else { continue }
                yieldEngineEvent(subsystem: "itrace", level: .warning, text: "Left the \(noun) “\(title)” out of the trace: \(reason)")
            }
        }
    }

    func handleITraceChunk(sessionId: String, data: [UInt8], lost: Int) {
        pendingTraces[sessionId]?.recorder.enqueueAgentChunk(data, lost: lost)
    }

    func handleITraceStop(sessionId: String, lost: Int) async {
        await finalizeTrace(sessionId: sessionId, agentLost: lost)
    }

    func handleITraceAbandonment(sessionId: String) async {
        guard let pending = pendingTraces.removeValue(forKey: sessionId) else { return }
        await discard(pending, sessionId: sessionId)
        _traceUpdates.yield(.abandoned(pending.id))
    }

    private func followUpdates(of pending: PendingTrace, sessionId: String) {
        Task { @MainActor [weak self] in
            for await update in pending.recorder.updates {
                guard let self else { return }
                switch update {
                case .progress(let progress):
                    guard self.pendingTraces[sessionId]?.id == pending.id else { continue }
                    self.emitRunningTrace(pending, progress: progress)
                case .drainFailed(let reason):
                    self.yieldEngineEvent(
                        subsystem: "itrace", level: .error, text: "Reading the trace failed, so it ends early: \(reason)")
                }
            }
        }
    }

    private func emitRunningTrace(_ pending: PendingTrace, progress: TraceRecorder.Progress) {
        _traceUpdates.yield(
            .changed(ITrace(
                id: pending.id,
                sessionID: sessionID,
                origin: pending.origin,
                buffer: pending.buffer,
                scope: pending.scope,
                displayName: pending.displayName,
                startedAt: pending.startedAt,
                stoppedAt: nil,
                metadataJSON: progress.metadataJSON,
                dataSize: progress.dataSize,
                lost: progress.missingRecords,
                skipped: progress.skippedBytes
            )))
    }

    private func traceFile(id: UUID) -> BlobAppender? {
        do {
            return try blobStore.appender(id: id, kind: .trace, mode: .truncating)
        } catch {
            yieldEngineEvent(subsystem: "itrace", level: .error, text: "Can’t record the trace: \(error.localizedDescription)")
            return nil
        }
    }

    private func finalizeTrace(sessionId: String, agentLost: Int) async {
        guard let pending = pendingTraces.removeValue(forKey: sessionId) else { return }
        let recording = await pending.recorder.finish(drainedBy: pending.drain.service, agentLost: agentLost)

        var metadataJSON = recording.metadataJSON
        var dataSize = recording.dataSize
        for panic in recording.panics {
            yieldEngineEvent(subsystem: "itrace", level: .error, text: "Panic: \(panic)")
        }
        if case .functionCall = pending.origin {
            (metadataJSON, dataSize) = await cleanedUpFunctionCallCapture(id: pending.id, metadataJSON: metadataJSON, dataSize: dataSize)
        }

        metadataJSON = await annotatingBlocksWithSymbols(metadataJSON)

        let trace = ITrace(
            id: pending.id,
            sessionID: sessionID,
            origin: pending.origin,
            buffer: pending.buffer,
            scope: pending.scope,
            displayName: pending.displayName,
            startedAt: pending.startedAt,
            stoppedAt: Date(),
            metadataJSON: metadataJSON,
            dataSize: dataSize,
            lost: recording.missingRecords,
            skipped: recording.skippedBytes
        )
        _traceUpdates.yield(.changed(trace))
    }

    private func cleanedUpFunctionCallCapture(id: UUID, metadataJSON: Data, dataSize: Int) async -> (metadataJSON: Data, dataSize: Int) {
        let blobStore = blobStore
        return await Task.detached {
            guard let file = (try? blobStore.reader(id: id, kind: .trace)).map(TraceFile.init) else { return (metadataJSON, dataSize) }
            var traceData = file.read(0..<file.size)
            var cleanedMetadataJSON = metadataJSON
            ITraceDecoder.cleanupAfterCapture(traceData: &traceData, metadataJSON: &cleanedMetadataJSON)
            try? blobStore.write(TraceFrames.packed(traceData), id: id, kind: .trace)
            return (cleanedMetadataJSON, traceData.count)
        }.value
    }

    private func annotatingBlocksWithSymbols(_ metadataJSON: Data) async -> Data {
        guard let onResolveBlockSymbols,
            let blocks = await Task.detached(operation: { Self.decodeBlocks(of: metadataJSON) }).value,
            !blocks.addresses.isEmpty
        else { return metadataJSON }

        let stubs = await resolve(blocks.stubs)
        let symbols = await onResolveBlockSymbols(blocks.addresses + stubs.compactMap(\.forwardingTarget))

        let named = await Task.detached { Self.encode(blocks.metadata, naming: symbols, stubs: stubs) }.value
        return named ?? metadataJSON
    }

    private nonisolated static func decodeBlocks(
        of metadataJSON: Data
    ) -> (metadata: ITraceMetadata, addresses: [UInt64], stubs: [(blockIndex: Int, stub: CodeStub)])? {
        guard let metadata = try? JSONDecoder().decode(ITraceMetadata.self, from: metadataJSON) else { return nil }
        let addresses = metadata.blocks.compactMap { ITraceDecoder.parseHexAddress($0.address) }
        let stubs = metadata.blocks.enumerated().compactMap { index, block -> (blockIndex: Int, stub: CodeStub)? in
            guard block.module == nil,
                let address = ITraceDecoder.parseHexAddress(block.address),
                let code = block.bytes.flatMap(ITraceDecoder.hexToData),
                let stub = CodeStub(address: address, code: code)
            else { return nil }
            return (index, stub)
        }
        return (metadata, addresses, stubs)
    }

    private func resolve(_ stubs: [(blockIndex: Int, stub: CodeStub)]) async -> [ResolvedStub] {
        var memory = StubMemory(read: await stubMemoryRead())
        var resolved: [ResolvedStub] = []
        for (blockIndex, stub) in stubs {
            switch stub {
            case .branch(let target):
                resolved.append(ResolvedStub(blockIndex: blockIndex, meaning: .forwarding(to: target)))
            case .pointer(let slot):
                guard let target = await memory.pointer(at: slot) else { continue }
                resolved.append(ResolvedStub(blockIndex: blockIndex, meaning: .forwarding(to: target)))
            case .selector(let name):
                guard let selector = await memory.string(at: name) else { continue }
                resolved.append(ResolvedStub(blockIndex: blockIndex, meaning: .sendingMessage(selector)))
            }
        }
        return resolved
    }

    private nonisolated static func encode(_ metadata: ITraceMetadata, naming symbols: [SymbolDisplay], stubs: [ResolvedStub]) -> Data? {
        var named = metadata
        for (i, symbol) in symbols.prefix(named.blocks.count).enumerated() {
            named.blocks[i].name = symbol.primary
            named.blocks[i].startsFunction = symbol.startsFunction
        }
        var targetNames = symbols.dropFirst(named.blocks.count).lazy.map(\.primary).makeIterator()
        for stub in stubs {
            switch stub.meaning {
            case .forwarding:
                guard let targetName = targetNames.next() else { continue }
                named.blocks[stub.blockIndex].name = ResolvedStub.forwardingPrefix + targetName
            case .sendingMessage(let selector):
                named.blocks[stub.blockIndex].name = "objc_msgSend$\(selector)"
            }
        }
        return try? JSONEncoder().encode(named)
    }

    private func stubMemoryRead() async -> StubMemory.Read {
        switch symbolSource {
        case .agentTrackedBySystem(let drainService), .system(let drainService):
            guard await sharesSharedCache(with: drainService) else { return agentMemoryRead }
            return { address, count in await drainService.readSharedCache(at: address, count: count) }
        case .agent, .unavailable:
            return agentMemoryRead
        }
    }

    private var agentMemoryRead: StubMemory.Read {
        { [weak self] address, count in try? await self?.readRemoteMemory(at: address, count: count) }
    }

    private func sharesSharedCache(with drainService: SystemDrainService) async -> Bool {
        guard let anchor = modules.first(where: { $0.name == Self.sharedCacheAnchor }) else { return false }
        return await drainService.moduleBase(named: anchor.name) == anchor.base
    }

    private static let sharedCacheAnchor = "libsystem_kernel.dylib"

    private func parseTraceOrigin(_ dict: [String: Any]) -> ITrace.Origin? {
        guard let kind = dict["kind"] as? String else { return nil }
        switch kind {
        case "functionCall":
            guard let hookIdString = dict["hookId"] as? String,
                let hookID = UUID(uuidString: hookIdString),
                let callIndex = dict["callIndex"] as? Int
            else { return nil }
            return .functionCall(hookID: hookID, callIndex: callIndex)
        case "thread":
            guard let threadId = dict["threadId"] as? Int else { return nil }
            let threadName = dict["threadName"] as? String
            return .thread(threadID: UInt(threadId), threadName: threadName)
        default:
            return nil
        }
    }

    private func traceDisplayName(for origin: ITrace.Origin) -> String {
        switch origin {
        case .functionCall(let hookID, let callIndex):
            let hookName = instruments.lazy
                .compactMap { ref -> String? in
                    guard let config = try? TracerConfig.decode(from: ref.configJSON) else { return nil }
                    return config.hooks.first(where: { $0.id == hookID })?.displayName
                }
                .first ?? hookID.uuidString
            return "\(hookName) call #\(callIndex)"
        case .thread(let threadID, let threadName):
            let label = threadName ?? "tid \(threadID)"
            return "Thread trace: \(label)"
        }
    }

    private func finalizePendingTracesOnCrash() async {
        // Allow any in-flight `itrace:start` IPC messages from the agent to
        // be processed before we finalize, so we don't drop traces whose
        // start arrived in the same event-loop tick as the detach.
        try? await Task.sleep(nanoseconds: 250_000_000)
        for sessionId in Array(pendingTraces.keys) {
            await finalizeTrace(sessionId: sessionId, agentLost: 0)
        }
    }

    public func tearDownITrace() async {
        let abandoned = pendingTraces
        pendingTraces.removeAll()

        for (sessionId, pending) in abandoned {
            await discard(pending, sessionId: sessionId)
        }

        await stopTrackingProcessSymbols()
    }

    private func discard(_ pending: PendingTrace, sessionId: String) async {
        await pending.recorder.abandon()
        blobStore.delete(id: pending.id, kind: .trace)
        try? await pending.drain.service?.close(sessionId: sessionId)
    }

    private func retireAgentAsSymbolSource() {
        switch symbolSource {
        case .agent:
            symbolSource = .unavailable
        case .agentTrackedBySystem(let drainService):
            symbolSource = .system(drainService)
        case .system, .unavailable:
            break
        }
    }

    private func stopTrackingProcessSymbols() async {
        switch symbolSource {
        case .agentTrackedBySystem(let drainService):
            symbolSource = .agent
            await drainService.untrackSymbols(pid: pid)
        case .system(let drainService):
            symbolSource = .unavailable
            await drainService.untrackSymbols(pid: pid)
        case .agent, .unavailable:
            break
        }
    }

    private func yieldEngineEvent(subsystem: String, level: ConsoleLevel, text: String) {
        _events.yield(RuntimeEvent(
            source: .engine(subsystem: subsystem),
            payload: .consoleMessage(ConsoleMessage(level: level, values: [.string(text)]))
        ))
    }
}

extension CollaborationSession.Session.Phase {
    public var toProcessSessionPhase: ProcessSession.Phase {
        switch self {
        case .attaching: return .attaching
        case .attached: return .attached
        case .detached: return .idle
        }
    }
}

struct HandlerOutcome {
    let file: OfferedFileSummary?
    let error: String?
    let show: ShowRequest?

    init(_ outcome: Any?) {
        let object = outcome as? [String: Any]
        file = (object?["file"] as? [String: Any]).map {
            OfferedFileSummary(name: $0["name"] as! String, mediaType: $0["media_type"] as! String, size: $0["size"] as? Int)
        }
        error = object?["error"] as? String
        show = (object?["show"] as? [String: Any]).map { ShowRequest(child: ChildRef.fromWireJSON($0["child"])) }
    }
}

enum FileStreamTraffic: @unchecked Sendable {
    case stanza([String: Any], Data?)
    case abort(actionID: UUID, reason: String)
}

private struct AssemblingViewState {
    let json: String
    let data: SharedBytesAssembly
}
