import Foundation
import Frida
import SwiftyR2

@MainActor
public enum MissionTools {
    public static let resultByteCap = 16 * 1024
    public static let stringValueByteCap = 2 * 1024

    public static let requestUserInputToolName = "request_user_input"

    public static func registerStandard(in catalog: ToolCatalog, engine: Engine) {
        registerListDevices(in: catalog, engine: engine)
        registerListProcesses(in: catalog, engine: engine)
        registerListSessions(in: catalog, engine: engine)
        registerAttachToProcess(in: catalog, engine: engine)
        registerSpawnProcess(in: catalog, engine: engine)
        registerListModules(in: catalog, engine: engine)
        registerListThreads(in: catalog, engine: engine)
        registerListSessionInstruments(in: catalog, engine: engine)
        registerArmSession(in: catalog, engine: engine)
        registerDisarmSession(in: catalog, engine: engine)
        registerResumeSession(in: catalog, engine: engine)
        registerSummarizeRecentEvents(in: catalog, engine: engine)
        registerWaitForEvent(in: catalog, engine: engine)
        registerReadEvent(in: catalog, engine: engine)
        registerSyscallTrace(in: catalog, engine: engine)
        registerResolveSymbol(in: catalog, engine: engine)
        registerDisassemble(in: catalog, engine: engine)
        registerR2Cmd(in: catalog, engine: engine)
        registerDecompile(in: catalog, engine: engine)
        registerExplainFunction(in: catalog, engine: engine)
        registerSuggestFunctionName(in: catalog, engine: engine)
        registerSuggestFunctionSignature(in: catalog, engine: engine)
        registerSuggestLocalNames(in: catalog, engine: engine)
        registerFindVulnerabilities(in: catalog, engine: engine)
        registerReadMemory(in: catalog, engine: engine)
        registerWriteMemory(in: catalog, engine: engine)
        registerRecordFinding(in: catalog, engine: engine)
        registerListFindings(in: catalog, engine: engine)
        registerReadFinding(in: catalog, engine: engine)
        registerListNotebookEntries(in: catalog, engine: engine)
        registerReadNotebookEntry(in: catalog, engine: engine)
        registerCreateNotebookEntry(in: catalog, engine: engine)
        registerUpdateNotebookEntry(in: catalog, engine: engine)
        registerDeleteNotebookEntry(in: catalog, engine: engine)
        registerEvalREPL(in: catalog, engine: engine)
        registerInstallTracerHook(in: catalog, engine: engine)
        registerListTracerHooks(in: catalog, engine: engine)
        registerReadTracerHook(in: catalog, engine: engine)
        registerUpdateTracerHook(in: catalog, engine: engine)
        registerEditTracerHook(in: catalog, engine: engine)
        registerRemoveTracerHook(in: catalog, engine: engine)
        registerListInstruments(in: catalog, engine: engine)
        registerAttachInstrument(in: catalog, engine: engine)
        registerReadCustomInstrument(in: catalog, engine: engine)
        registerCreateCustomInstrument(in: catalog, engine: engine)
        registerUpdateCustomInstrument(in: catalog, engine: engine)
        registerLinkInstrumentFolder(in: catalog, engine: engine)
        registerReloadCustomInstrumentFromFolder(in: catalog, engine: engine)
        registerDeleteCustomInstrument(in: catalog, engine: engine)
        registerListCustomInstrumentFiles(in: catalog, engine: engine)
        registerReadCustomInstrumentFile(in: catalog, engine: engine)
        registerWriteCustomInstrumentFile(in: catalog, engine: engine)
        registerEditCustomInstrumentFile(in: catalog, engine: engine)
        registerDeleteCustomInstrumentFile(in: catalog, engine: engine)
        registerRenameCustomInstrumentFile(in: catalog, engine: engine)
        registerSetCustomInstrumentEntrypoint(in: catalog, engine: engine)
        registerReadTracerHandlerTemplate(in: catalog)
        registerReadCustomInstrumentTemplate(in: catalog)
        registerReadCustomInstrumentTypings(in: catalog, engine: engine)
        registerLookupFridaAPI(in: catalog)
        registerListPackages(in: catalog, engine: engine)
        registerInstallPackage(in: catalog, engine: engine)
        registerRemovePackage(in: catalog, engine: engine)
        registerReadTraceSetup(in: catalog, engine: engine)
        registerSetTraceScope(in: catalog, engine: engine)
        registerSetTraceRegisters(in: catalog, engine: engine)
        registerSetTraceSyscallArguments(in: catalog, engine: engine)
        registerSetTraceThreadCoverage(in: catalog, engine: engine)
        registerSetTraceThreadBuffer(in: catalog, engine: engine)
        registerSetTraceFromModuleLoad(in: catalog, engine: engine)
        registerAddTraceSample(in: catalog, engine: engine)
        registerUpdateTraceSample(in: catalog, engine: engine)
        registerRemoveTraceSample(in: catalog, engine: engine)
        registerAddTraceRegisterSample(in: catalog, engine: engine)
        registerRemoveTraceRegisterSample(in: catalog, engine: engine)
        registerAddTracePatch(in: catalog, engine: engine)
        registerUpdateTracePatch(in: catalog, engine: engine)
        registerRemoveTracePatch(in: catalog, engine: engine)
        registerStartThreadTrace(in: catalog, engine: engine)
        registerStopTrace(in: catalog, engine: engine)
        registerListTraces(in: catalog, engine: engine)
        registerSummarizeTrace(in: catalog, engine: engine)
        registerListTraceFunctionCalls(in: catalog, engine: engine)
        registerReadTraceFunctionCall(in: catalog, engine: engine)
        registerListTraceSampleHits(in: catalog, engine: engine)
        registerListTracePatchHits(in: catalog, engine: engine)
        registerListTraceSyscalls(in: catalog, engine: engine)
        registerReadTraceRegisterState(in: catalog, engine: engine)
        registerPinAsInsight(in: catalog, engine: engine)
        registerListAddressInsights(in: catalog, engine: engine)
        registerUnpinInsight(in: catalog, engine: engine)
        registerRenameInsight(in: catalog, engine: engine)
        registerPatterns(in: catalog, engine: engine)
        registerVirtualMachines(in: catalog, engine: engine)
        registerDetachSession(in: catalog, engine: engine)
        registerReadWidgetState(in: catalog, engine: engine)
        registerInvokeWidgetAction(in: catalog, engine: engine)
        registerSubmitConsoleInput(in: catalog, engine: engine)
        registerRequestUserInput(in: catalog)
        registerPharo(in: catalog, engine: engine)
    }

    private static func registerListDevices(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "list_devices",
            description: "List devices reachable to Frida (local, USB-attached, network). Use when no existing session fits the goal and you need to find a target.",
            inputSchemaJSON: """
                {"type":"object","properties":{},"additionalProperties":false}
                """,
            isObserve: true,
            needs: [.project]
        )
        catalog.register(spec: spec) { [weak engine] _ in
            guard let engine else { return errorResult("engine unavailable", code: .unavailable) }
            let devices = await engine.deviceManager.currentDevices()
            let array: [[String: Any]] = devices.map { d in
                [
                    "id": d.id,
                    "name": d.name,
                    "kind": String(describing: d.type),
                    "is_lost": d.isLost,
                ]
            }
            return makeResult(jsonObject: array, summary: "Listed \(devices.count) device\(devices.count == 1 ? "" : "s")")
        }
    }

    private static func registerListProcesses(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "list_processes",
            description: "List running processes on a Frida device. Pass name_pattern (case-insensitive regex on the process name) to narrow the result; omit it to browse all processes. Use after list_devices when looking for a pid to attach to.",
            inputSchemaJSON: """
                {"type":"object","properties":{"device_id":{"type":"string"},"name_pattern":{"type":"string","description":"Case-insensitive regex matched against process names. Omit to return everything."},"scope":{"type":"string","enum":["minimal","metadata","full"],"default":"minimal","description":"metadata adds parameters; full also adds icons (slower)"}},"required":["device_id"],"additionalProperties":false}
                """,
            isObserve: true,
            needs: [.project]
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            guard let engine else { return errorResult("engine unavailable", code: .unavailable) }
            guard let deviceID = invocation.args["device_id"] as? String else {
                return errorResult("missing device_id", code: .invalidInput)
            }
            let devices = await engine.deviceManager.currentDevices()
            guard let device = devices.first(where: { $0.id == deviceID }) else {
                return errorResult("no device with id \(deviceID)", code: .notFound)
            }
            let scope = parseProcessScope(invocation.args["scope"] as? String)
            let patternString = (invocation.args["name_pattern"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let regex: Regex<AnyRegexOutput>?
            if let patternString, !patternString.isEmpty {
                do {
                    regex = try Regex(patternString).ignoresCase()
                } catch {
                    return errorResult("invalid name_pattern: \(error.localizedDescription)", code: .invalidInput)
                }
            } else {
                regex = nil
            }
            do {
                let processes = try await device.enumerateProcesses(scope: scope)
                let matches: [ProcessDetails]
                if let regex {
                    matches = processes.filter { $0.name.contains(regex) }
                } else {
                    matches = processes
                }
                let array: [[String: Any]] = matches.map { p in
                    ["pid": p.pid, "name": p.name]
                }
                let payload: [String: Any] = [
                    "matches": array,
                    "match_count": matches.count,
                    "total_scanned": processes.count,
                ]
                let summary = describeProcessMatchSummary(
                    matchCount: matches.count,
                    totalScanned: processes.count,
                    pattern: patternString,
                    deviceName: device.name
                )
                return makeResult(jsonObject: payload, summary: summary)
            } catch {
                return errorResult("enumerate failed: \(error.localizedDescription)")
            }
        }
    }

    private static func describeProcessMatchSummary(matchCount: Int, totalScanned: Int, pattern: String?, deviceName: String) -> String {
        let processWord = matchCount == 1 ? "process" : "processes"
        if let pattern, !pattern.isEmpty {
            return "Matched \(matchCount) \(processWord) of \(totalScanned) on \(deviceName) (pattern: \(pattern))"
        }
        return "Found \(totalScanned) \(processWord) on \(deviceName)"
    }

    private static func registerListSessions(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "list_sessions",
            description: "List sessions (attached processes) in this project. Returns id, process name, device, and whether the session is currently attached.",
            inputSchemaJSON: """
                {"type":"object","properties":{},"additionalProperties":false}
                """,
            isObserve: true,
            needs: [.project]
        )
        catalog.register(spec: spec) { [weak engine] _ in
            guard let engine else { return ActionResult(summary: "engine unavailable", resultJSON: "[]", isError: true) }
            let sessions = engine.sessions
            let array: [[String: Any]] = sessions.map { s in
                var entry: [String: Any] = [
                    "id": s.id.uuidString,
                    "process_name": s.processName,
                    "device_id": s.deviceID,
                    "device_name": s.deviceName,
                    "phase": phaseDescription(s.phase),
                    "last_known_pid": s.lastKnownPID,
                ]
                if let error = s.lastError, !error.isEmpty {
                    entry["last_error"] = error
                }
                return entry
            }
            return makeResult(jsonObject: array, summary: "Found \(sessions.count) session\(sessions.count == 1 ? "" : "s")")
        }
    }

    private static func registerAttachToProcess(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "attach_to_process",
            description: "Attach Frida to an already-running process by pid. Idempotent: if a session for the same device and pid already exists, the existing session is reused (re-attaching when needed) instead of creating a duplicate. Requires user approval.",
            inputSchemaJSON: """
                {"type":"object","properties":{"device_id":{"type":"string"},"pid":{"type":"integer","minimum":0}},"required":["device_id","pid"],"additionalProperties":false}
                """,
            isObserve: false,
            requiresSession: false
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            guard let engine else { return errorResult("engine unavailable", code: .unavailable) }
            guard let deviceID = invocation.args["device_id"] as? String else {
                return errorResult("missing device_id", code: .invalidInput)
            }
            guard let pidNumber = invocation.args["pid"] as? Int, pidNumber >= 0 else {
                return errorResult("missing or invalid pid", code: .invalidInput)
            }
            let pid = UInt(pidNumber)
            let devices = await engine.deviceManager.currentDevices()
            guard let device = devices.first(where: { $0.id == deviceID }) else {
                return errorResult("no device with id \(deviceID)", code: .notFound)
            }
            do {
                let processes = try await device.enumerateProcesses(pids: [pid], scope: .full)
                guard let process = processes.first else {
                    return errorResult("pid \(pid) not found on \(device.name)", code: .notFound)
                }
                if let existing = findExistingAttach(in: engine, deviceID: device.id, pid: pid) {
                    return await reuseAttachSession(existing, engine: engine, device: device, process: process)
                }
                let session = engine.prepareAttachSession(device: device, process: process)
                do {
                    let attached = try await engine.attach(device: device, process: process, session: session)
                    return attachSuccessResult(session: attached, process: process, device: device, reused: false, successVerb: "Attached")
                } catch {
                    return errorResult("attach failed for \(process.name) (pid \(pid)) on \(device.name): \(error.localizedDescription)")
                }
            } catch {
                return errorResult("attach failed: \(error.localizedDescription)")
            }
        }
    }

    private static func registerSpawnProcess(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "spawn_process",
            description: "Spawn a process under Frida and attach. target_kind=program takes a 'path'; target_kind=application takes an 'identifier' (bundle ID on Apple, package name on Android). auto_resume defaults to true. Idempotent: if a session for the same device and target already exists, the existing session is reused (re-spawning when needed) instead of creating a duplicate. Requires user approval.",
            inputSchemaJSON: """
                {"type":"object","properties":{"device_id":{"type":"string"},"target_kind":{"type":"string","enum":["program","application"]},"path":{"type":"string"},"identifier":{"type":"string"},"name":{"type":"string"},"arguments":{"type":"array","items":{"type":"string"}},"environment":{"type":"object","additionalProperties":{"type":"string"}},"working_directory":{"type":"string"},"auto_resume":{"type":"boolean","default":true}},"required":["device_id","target_kind"],"additionalProperties":false}
                """,
            isObserve: false,
            requiresSession: false
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            guard let engine else { return errorResult("engine unavailable", code: .unavailable) }
            guard let deviceID = invocation.args["device_id"] as? String else {
                return errorResult("missing device_id", code: .invalidInput)
            }
            let devices = await engine.deviceManager.currentDevices()
            guard let device = devices.first(where: { $0.id == deviceID }) else {
                return errorResult("no device with id \(deviceID)", code: .notFound)
            }
            guard let kind = invocation.args["target_kind"] as? String else {
                return errorResult("missing target_kind", code: .invalidInput)
            }

            let target: SpawnConfig.Target
            switch kind {
            case "program":
                guard let path = invocation.args["path"] as? String, !path.isEmpty else {
                    return errorResult("program target requires non-empty 'path'", code: .invalidInput)
                }
                target = .program(path: path)
            case "application":
                guard let identifier = invocation.args["identifier"] as? String, !identifier.isEmpty else {
                    return errorResult("application target requires non-empty 'identifier'", code: .invalidInput)
                }
                let displayName = (invocation.args["name"] as? String) ?? identifier
                target = .application(identifier: identifier, name: displayName, iconPNGData: nil)
            default:
                return errorResult("unknown target_kind: \(kind)", code: .invalidInput)
            }

            let arguments = (invocation.args["arguments"] as? [String]) ?? []
            let environment = (invocation.args["environment"] as? [String: String]) ?? [:]
            let workingDirectory = invocation.args["working_directory"] as? String
            let autoResume = (invocation.args["auto_resume"] as? Bool) ?? true

            let config = SpawnConfig(
                target: target,
                arguments: arguments,
                environment: environment,
                workingDirectory: workingDirectory,
                stdio: .inherit,
                autoResume: autoResume
            )
            if let existing = findExistingSpawn(in: engine, deviceID: device.id, target: target) {
                return await reuseSpawnSession(existing, engine: engine, device: device, config: config)
            }
            let session = engine.prepareSpawnSession(device: device, config: config)
            do {
                let attached = try await engine.spawnAndAttach(device: device, session: session)
                return spawnSuccessResult(session: attached, processName: config.defaultDisplayName, device: device, autoResume: autoResume, reused: false, successVerb: "Spawned")
            } catch {
                return errorResult("spawn failed for \(config.defaultDisplayName) on \(device.name): \(error.localizedDescription)")
            }
        }
    }

    private static func findExistingAttach(in engine: Engine, deviceID: String, pid: UInt) -> ProcessSession? {
        engine.sessions.first { session in
            guard case .attach = session.kind else { return false }
            return session.deviceID == deviceID && session.lastKnownPID == pid
        }
    }

    private static func reuseAttachSession(_ session: ProcessSession, engine: Engine, device: Device, process: ProcessDetails) async -> ActionResult {
        if engine.node(forSessionID: session.id) != nil {
            return attachSuccessResult(session: session, process: process, device: device, reused: true, successVerb: "Already attached")
        }
        do {
            let attached = try await engine.attach(device: device, process: process, session: session)
            return attachSuccessResult(session: attached, process: process, device: device, reused: true, successVerb: "Re-attached")
        } catch {
            return errorResult("attach failed for \(process.name) (pid \(process.pid)) on \(device.name): \(error.localizedDescription)")
        }
    }

    private static func findExistingSpawn(in engine: Engine, deviceID: String, target: SpawnConfig.Target) -> ProcessSession? {
        engine.sessions.first { session in
            guard case .spawn(let cfg) = session.kind else { return false }
            return session.deviceID == deviceID && spawnTargetsMatch(cfg.target, target)
        }
    }

    private static func reuseSpawnSession(_ session: ProcessSession, engine: Engine, device: Device, config: SpawnConfig) async -> ActionResult {
        if engine.node(forSessionID: session.id) != nil {
            return spawnSuccessResult(session: session, processName: session.processName, device: device, autoResume: config.autoResume, reused: true, successVerb: "Already attached to")
        }
        do {
            let attached = try await engine.spawnAndAttach(device: device, session: session)
            return spawnSuccessResult(session: attached, processName: session.processName, device: device, autoResume: config.autoResume, reused: true, successVerb: "Re-spawned")
        } catch {
            return errorResult("spawn failed for \(session.processName) on \(device.name): \(error.localizedDescription)")
        }
    }

    private static func attachSuccessResult(session: ProcessSession, process: ProcessDetails, device: Device, reused: Bool, successVerb: String) -> ActionResult {
        var payload: [String: Any] = [
            "session_id": session.id.uuidString,
            "process_name": process.name,
            "pid": process.pid,
            "phase": phaseDescription(session.phase),
        ]
        if reused { payload["reused"] = true }
        return makeResult(jsonObject: payload, summary: "\(successVerb) to \(process.name) (pid \(process.pid)) on \(device.name)")
    }

    private static func spawnSuccessResult(session: ProcessSession, processName: String, device: Device, autoResume: Bool, reused: Bool, successVerb: String) -> ActionResult {
        var payload: [String: Any] = [
            "session_id": session.id.uuidString,
            "process_name": processName,
            "auto_resume": autoResume,
            "phase": phaseDescription(session.phase),
            "pid": session.lastKnownPID,
        ]
        if reused { payload["reused"] = true }
        return makeResult(jsonObject: payload, summary: "\(successVerb) \(processName) on \(device.name)")
    }

    private static func phaseDescription(_ phase: ProcessSession.Phase) -> String {
        switch phase {
        case .idle: return "idle"
        case .attaching: return "attaching"
        case .awaitingInitialResume: return "awaiting_initial_resume"
        case .attached: return "attached"
        }
    }

    private static func spawnTargetsMatch(_ a: SpawnConfig.Target, _ b: SpawnConfig.Target) -> Bool {
        switch (a, b) {
        case (.program(let p1), .program(let p2)):
            return p1 == p2
        case (.application(let id1, _, _), .application(let id2, _, _)):
            return id1 == id2
        default:
            return false
        }
    }

    private static func registerListModules(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "list_modules",
            description: "List loaded modules (libraries, frameworks, main binary) in the target process. Real processes can have ~1000 modules, so the result is filtered and capped by default. Pass 'match' (case-insensitive substring matched against name and path) to narrow, 'offset'/'limit' to page, and 'detail' to choose projection. Default detail 'summary' returns {name, base}; 'full' adds size and path. Response shape: {total, matched, offset, returned, truncated, modules}.",
            inputSchemaJSON: """
                {"type":"object","properties":{"session_id":{"type":"string","description":"Session UUID to query"},"match":{"type":"string","description":"Case-insensitive substring matched against module name and path. Omit to consider all modules."},"offset":{"type":"integer","minimum":0,"description":"Number of matched modules to skip before returning rows (default 0)."},"limit":{"type":"integer","minimum":1,"maximum":500,"description":"Max modules to return (default 64)"},"detail":{"type":"string","enum":["summary","full"],"description":"'summary' = name+base only (default). 'full' adds size and path."}},"required":["session_id"],"additionalProperties":false}
                """,
            isObserve: true,
            requiresSession: true
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            guard let engine, let sessionID = parseSessionID(invocation.args) else {
                return errorResult("missing or invalid session_id", code: .invalidInput)
            }
            guard let node = engine.node(forSessionID: sessionID) else {
                return errorResult("no attached session for id \(sessionID)", code: .notFound)
            }
            let all = node.modules
            let needle = (invocation.args["match"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let matched: [ProcessModule]
            if let needle {
                let lowered = needle.lowercased()
                matched = all.filter { $0.name.lowercased().contains(lowered) || $0.path.lowercased().contains(lowered) }
            } else {
                matched = all
            }
            let offset = max(0, (invocation.args["offset"] as? Int) ?? 0)
            let limit = max(1, min(500, (invocation.args["limit"] as? Int) ?? 64))
            let returned = Array(matched.dropFirst(offset).prefix(limit))
            let truncated = matched.count > offset + returned.count
            let detail = (invocation.args["detail"] as? String) ?? "summary"
            let modulesJSON: [[String: Any]] = returned.map { m in
                var entry: [String: Any] = [
                    "name": m.name,
                    "base": String(format: "0x%llx", m.base),
                ]
                if detail == "full" {
                    entry["size"] = m.size
                    entry["path"] = m.path
                }
                return entry
            }
            let payload: [String: Any] = [
                "total": all.count,
                "matched": matched.count,
                "offset": offset,
                "returned": returned.count,
                "truncated": truncated,
                "modules": modulesJSON,
            ]
            let summary: String
            if let needle {
                summary = "Matched \(matched.count)/\(all.count) module\(matched.count == 1 ? "" : "s") for '\(needle)'\(truncated ? " (returning \(returned.count))" : "")"
            } else {
                summary = "\(all.count) module\(all.count == 1 ? "" : "s") loaded\(truncated ? "; returning \(returned.count) from offset \(offset)" : "")"
            }
            return makeResult(jsonObject: payload, summary: summary)
        }
    }

    private static func registerListThreads(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "list_threads",
            description: "List the target process's known threads. Thread-heavy processes can have hundreds of rows, so the result is capped by default. Pass 'offset'/'limit' to page and 'detail' to choose projection. Default detail 'summary' returns {id, name}; 'full' also includes entrypoint. Live for attached sessions; falls back to the last cached snapshot when the session is detached. Response shape: {total, offset, returned, truncated, threads}.",
            inputSchemaJSON: """
                {"type":"object","properties":{"session_id":{"type":"string"},"offset":{"type":"integer","minimum":0,"description":"Number of threads to skip before returning rows (default 0)."},"limit":{"type":"integer","minimum":1,"maximum":500,"description":"Max threads to return (default 64)."},"detail":{"type":"string","enum":["summary","full"],"description":"'summary' = id+name only (default). 'full' adds entrypoint."}},"required":["session_id"],"additionalProperties":false}
                """,
            isObserve: true,
            requiresSession: true
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            guard let engine, let sessionID = parseSessionID(invocation.args) else {
                return errorResult("missing or invalid session_id", code: .invalidInput)
            }
            let liveThreads = engine.node(forSessionID: sessionID)?.threads
            let cached = engine.sessions.first(where: { $0.id == sessionID })?.lastKnownThreads
            guard let threads = liveThreads ?? cached else {
                return errorResult("no thread data for session \(sessionID)", code: .notFound)
            }
            let offset = max(0, (invocation.args["offset"] as? Int) ?? 0)
            let limit = max(1, min(500, (invocation.args["limit"] as? Int) ?? 64))
            let returned = Array(threads.dropFirst(offset).prefix(limit))
            let truncated = threads.count > offset + returned.count
            let detail = (invocation.args["detail"] as? String) ?? "summary"
            let array: [[String: Any]] = returned.map { threadJSON($0, detail: detail) }
            let payload: [String: Any] = [
                "total": threads.count,
                "offset": offset,
                "returned": returned.count,
                "truncated": truncated,
                "threads": array,
            ]
            let suffix = truncated ? "; returning \(returned.count) from offset \(offset)" : ""
            return makeResult(jsonObject: payload, summary: "Listed \(threads.count) thread\(threads.count == 1 ? "" : "s")\(suffix)")
        }
    }

    private static func threadJSON(_ thread: ProcessThread, detail: String) -> [String: Any] {
        var obj: [String: Any] = ["id": Int(thread.id)]
        if let name = thread.name {
            obj["name"] = name
        }
        if detail == "full", let entrypoint = thread.entrypoint {
            var ep: [String: Any] = ["routine": String(format: "0x%llx", entrypoint.routine)]
            if let parameter = entrypoint.parameter {
                ep["parameter"] = String(format: "0x%llx", parameter)
            }
            obj["entrypoint"] = ep
        }
        return obj
    }

    private static func registerListSessionInstruments(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "list_session_instruments",
            description: "List all instruments currently attached to a session: tracer hooks, custom instrument instances, and codeshare snippets. Returns id, kind, source_identifier, state (enabled/disabled), attachment (attached/detached), status (present when the instance failed to load/reload/validate), and component_statuses (per-hook compile failures on tracer instances). Use to understand what's already running and whether anything is in error before adding more.",
            inputSchemaJSON: """
                {"type":"object","properties":{"session_id":{"type":"string"}},"required":["session_id"],"additionalProperties":false}
                """,
            isObserve: true,
            requiresSession: true
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            guard let engine, let sessionID = parseSessionID(invocation.args) else {
                return errorResult("missing or invalid session_id", code: .invalidInput)
            }
            let instances = engine.instrumentsBySession[sessionID] ?? []
            let node = engine.node(forSessionID: sessionID)
            let array: [[String: Any]] = instances.map { instance in
                instanceListEntry(instance, ref: node?.instruments.first(where: { $0.id == instance.id }))
            }
            return makeResult(jsonObject: array, summary: "\(array.count) instrument\(array.count == 1 ? "" : "s") attached")
        }
    }

    private static func instanceListEntry(_ instance: InstrumentInstance, ref: ProcessNode.InstrumentRef?) -> [String: Any] {
        var entry: [String: Any] = [
            "id": instance.id.uuidString,
            "kind": instance.kind.rawValue,
            "source_identifier": instance.sourceIdentifier,
            "state": instance.state.rawValue,
            "attachment": ref?.attachment.rawValue ?? "detached",
        ]
        if let status = ref?.status {
            entry["status"] = status.toWireJSON()
        }
        if let statuses = ref?.componentStatuses, !statuses.isEmpty {
            entry["component_statuses"] = statuses.map { (id, status) -> [String: Any] in
                var obj = status.toWireJSON()
                obj["component_id"] = id.uuidString
                return obj
            }
        }
        return entry
    }

    private static func registerArmSession(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "arm_session",
            description: "Arm spawn-gating on the session's device with the given match pattern (glob over identifiers / process names). Newly-spawned processes that match get held for inspection until the session resumes them. Requires user approval.",
            inputSchemaJSON: """
                {"type":"object","properties":{"session_id":{"type":"string"},"match_pattern":{"type":"string","description":"Glob matched against new process identifiers / names"}},"required":["session_id","match_pattern"],"additionalProperties":false}
                """,
            isObserve: false,
            requiresSession: true
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            guard let engine, let sessionID = parseSessionID(invocation.args) else {
                return errorResult("missing or invalid session_id", code: .invalidInput)
            }
            guard let pattern = invocation.args["match_pattern"] as? String, !pattern.isEmpty else {
                return errorResult("missing match_pattern", code: .invalidInput)
            }
            guard engine.sessions.contains(where: { $0.id == sessionID }) else {
                return errorResult("no session with id \(sessionID)", code: .notFound)
            }
            await engine.armSession(id: sessionID, matchPattern: pattern)
            let payload: [String: Any] = ["session_id": sessionID.uuidString, "match_pattern": pattern]
            return makeResult(jsonObject: payload, summary: "Armed session with pattern \(pattern)")
        }
    }

    private static func registerDisarmSession(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "disarm_session",
            description: "Stop spawn-gating on the session's device.",
            inputSchemaJSON: """
                {"type":"object","properties":{"session_id":{"type":"string"}},"required":["session_id"],"additionalProperties":false}
                """,
            isObserve: false,
            requiresSession: true
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            guard let engine, let sessionID = parseSessionID(invocation.args) else {
                return errorResult("missing or invalid session_id", code: .invalidInput)
            }
            guard engine.sessions.contains(where: { $0.id == sessionID }) else {
                return errorResult("no session with id \(sessionID)", code: .notFound)
            }
            await engine.disarmSession(id: sessionID)
            let payload: [String: Any] = ["session_id": sessionID.uuidString]
            return makeResult(jsonObject: payload, summary: "Disarmed session")
        }
    }

    private static func registerSyscallTrace(in catalog: ToolCatalog, engine: Engine) {
        let startSpec = ActionSpec(
            name: "start_syscall_trace",
            description:
                "Start passive kernel syscall tracing for a session's process (iOS, Android and Linux devices, via the device's syscall-trace service), and keep tracing it every time the session spawns or attaches again. It records from the kernel, so it sees every thread of the target — including threads created outside pthread that in-target tracing (Stalker, the thread observer, follow-new-threads) cannot see — and perturbs nothing in the target. Decoded syscalls land in the global event log as kernel_syscall events; read them with summarize_recent_events / wait_for_event using kind=\"syscall\". Each event payload has phase (enter, exit, or complete when the exit directly followed its entry), name, nr, tid, pid, args (enter/complete) and ret (exit/complete), paths for path-valued arguments, and stack_id/map_gen when a user-space stack was captured. Pass that stack_id/map_gen to resolve_syscall_backtrace to see which module made the call — direct SVC included. Stop it with stop_syscall_trace.",
            inputSchemaJSON: """
                {"type":"object","properties":{"session_id":{"type":"string"}},"required":["session_id"],"additionalProperties":false}
                """,
            isObserve: false,
            requiresSession: true
        )
        catalog.register(spec: startSpec) { [weak engine] invocation in
            guard let engine, let sessionID = parseSessionID(invocation.args) else {
                return errorResult("missing or invalid session_id", code: .invalidInput)
            }
            do {
                try await engine.enableKernelSyscallTrace(sessionID: sessionID)
            } catch {
                return errorResult("could not start syscall trace: \(error.localizedDescription)")
            }
            let payload: [String: Any] = ["session_id": sessionID.uuidString, "tracing": true]
            return makeResult(jsonObject: payload, summary: "Started kernel syscall trace")
        }

        let stopSpec = ActionSpec(
            name: "stop_syscall_trace",
            description: "Stop kernel syscall tracing for a session's process, now and when the session next spawns or attaches. Already-logged syscall events stay in the event log.",
            inputSchemaJSON: """
                {"type":"object","properties":{"session_id":{"type":"string"}},"required":["session_id"],"additionalProperties":false}
                """,
            isObserve: false,
            requiresSession: true
        )
        catalog.register(spec: stopSpec) { [weak engine] invocation in
            guard let engine, let sessionID = parseSessionID(invocation.args) else {
                return errorResult("missing or invalid session_id", code: .invalidInput)
            }
            await engine.disableKernelSyscallTrace(sessionID: sessionID)
            let payload: [String: Any] = ["session_id": sessionID.uuidString, "tracing": false]
            return makeResult(jsonObject: payload, summary: "Stopped kernel syscall trace")
        }

        let resolveSpec = ActionSpec(
            name: "resolve_syscall_backtrace",
            description:
                "Resolve the user-space backtrace of one kernel-syscall event captured by start_syscall_trace. Pass the session_id and the stack_id and map_gen from the event's payload (events without stack_id captured no stack). Returns the calling stack innermost-first as frames of module + offset, so you can see which module and code made a syscall — including a direct SVC that bypasses libsystem_kernel. Resolve while the trace is still running: the capture is released when it stops.",
            inputSchemaJSON: """
                {"type":"object","properties":{"session_id":{"type":"string"},"stack_id":{"type":"integer"},"map_gen":{"type":"integer"}},"required":["session_id","stack_id","map_gen"],"additionalProperties":false}
                """,
            isObserve: true,
            requiresSession: true
        )
        catalog.register(spec: resolveSpec) { [weak engine] invocation in
            guard let engine, let sessionID = parseSessionID(invocation.args) else {
                return errorResult("missing or invalid session_id", code: .invalidInput)
            }
            guard let stackID = invocation.args["stack_id"] as? Int, let mapGen = invocation.args["map_gen"] as? Int else {
                return errorResult("missing or invalid stack_id/map_gen", code: .invalidInput)
            }
            guard let frames = await engine.resolveSyscallBacktrace(sessionID: sessionID, stackID: stackID, mapGen: mapGen) else {
                return errorResult("no active syscall trace for this session", code: .notFound)
            }
            let array: [[String: Any]] = frames.map { frame in
                var obj: [String: Any] = ["address": String(format: "0x%llx", frame.address)]
                if let module = frame.module {
                    obj["module"] = module
                    if let offset = frame.offset {
                        obj["offset"] = String(format: "0x%llx", offset)
                        obj["symbol"] = "\(module)+0x\(String(offset, radix: 16))"
                    }
                }
                return obj
            }
            return makeResult(jsonObject: array, summary: "Resolved \(array.count) backtrace frame\(array.count == 1 ? "" : "s")")
        }
    }

    private static func registerResumeSession(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "resume_session",
            description: "Resume a session held after a gated-spawn attach (phase = awaiting_initial_resume). Use after arm_session captures the target and you've installed any hooks; the target process actually starts running. No-op if the session is already running.",
            inputSchemaJSON: """
                {"type":"object","properties":{"session_id":{"type":"string"}},"required":["session_id"],"additionalProperties":false}
                """,
            isObserve: false,
            requiresSession: true
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            guard let engine, let sessionID = parseSessionID(invocation.args) else {
                return errorResult("missing or invalid session_id", code: .invalidInput)
            }
            guard let node = engine.node(forSessionID: sessionID) else {
                return errorResult("no attached session for id \(sessionID)", code: .notFound)
            }
            await engine.resumeSpawnedProcess(node: node)
            let payload: [String: Any] = ["session_id": sessionID.uuidString]
            return makeResult(jsonObject: payload, summary: "Resumed session")
        }
    }

    private static func registerSummarizeRecentEvents(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "summarize_recent_events",
            description: "Read the most recent runtime events from the global event log. Filter by session_id, kind (substring on the event kind name), or match_pattern (case-insensitive regex on the event summary). Pass since_event_id to only get events newer than a previously-seen id. Each event includes a compact structured 'payload' field using $type-tagged JS values (NativePointer / BigInt / Date / RegExp / Uint8Array / Function / Error / Map / Set / Truncated / ref). Tracer events are decoded into named fields with caller and backtrace pre-symbolicated as $type:Symbol references. Pass include_payload=false to omit payloads, or symbolicate=false to keep tracer addresses as raw NativePointer.",
            inputSchemaJSON: """
                {"type":"object","properties":{"session_id":{"type":"string"},"kind":{"type":"string","description":"Filter by event kind, e.g. tracer, repl"},"match_pattern":{"type":"string","description":"Case-insensitive regex matched against the event summary."},"since_event_id":{"type":"string","description":"Only return events that arrived after this id."},"limit":{"type":"integer","minimum":1,"maximum":200,"description":"Max events to return (default 50)"},"include_payload":{"type":"boolean","description":"Include each event's structured payload (default true, capped to a compact depth)."},"symbolicate":{"type":"boolean","description":"For tracer events, symbolicate caller and backtrace addresses (default true)."}},"additionalProperties":false}
                """,
            isObserve: true,
            needs: [.project]
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            guard let engine else { return errorResult("engine unavailable", code: .unavailable) }
            let limit = (invocation.args["limit"] as? Int) ?? 50
            do {
                let request = try parseEventListingRequest(invocation.args, defaultDetail: .compact)
                let matched = filteredEvents(engine.eventLog.events, filter: request.filter)
                let returned = Array(matched.suffix(limit))
                return await eventListingResult(returned, totalConsidered: matched.count, options: request.options, engine: engine)
            } catch let error as EventFilterError {
                return errorResult(error.message, code: .invalidInput)
            } catch {
                return errorResult("filter failed: \(error.localizedDescription)")
            }
        }
    }

    private static func registerWaitForEvent(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "wait_for_event",
            description: "Block until at least one matching runtime event arrives, or the timeout elapses. Same filter and payload shape as summarize_recent_events. Pair it with a hook install or a user-driven trigger so the agent doesn't need to poll. Returns matching events newer than since_event_id, or an empty list on timeout.",
            inputSchemaJSON: """
                {"type":"object","properties":{"session_id":{"type":"string"},"kind":{"type":"string"},"match_pattern":{"type":"string"},"since_event_id":{"type":"string"},"limit":{"type":"integer","minimum":1,"maximum":200,"description":"Max events to return (default 50)"},"timeout_ms":{"type":"integer","minimum":100,"maximum":60000,"description":"Maximum wait in milliseconds (default 30000, capped at 60000)"},"include_payload":{"type":"boolean"},"symbolicate":{"type":"boolean"}},"additionalProperties":false}
                """,
            isObserve: true,
            requiresSession: false
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            guard let engine else { return errorResult("engine unavailable", code: .unavailable) }
            let limit = (invocation.args["limit"] as? Int) ?? 50
            let timeoutMs = min((invocation.args["timeout_ms"] as? Int) ?? 30_000, 60_000)
            let request: EventListingRequest
            do {
                request = try parseEventListingRequest(invocation.args, defaultDetail: .compact)
            } catch let error as EventFilterError {
                return errorResult(error.message, code: .invalidInput)
            } catch {
                return errorResult("filter failed: \(error.localizedDescription)")
            }

            let pollIntervalNs: UInt64 = 100_000_000
            let deadline = Date().addingTimeInterval(Double(timeoutMs) / 1000.0)
            while true {
                try? Task.checkCancellation()
                let matched = filteredEvents(engine.eventLog.events, filter: request.filter)
                if !matched.isEmpty {
                    let returned = Array(matched.suffix(limit))
                    return await eventListingResult(returned, totalConsidered: matched.count, options: request.options, engine: engine)
                }
                if Date() >= deadline {
                    return await eventListingResult([], totalConsidered: 0, options: request.options, engine: engine, summary: "No matching events within \(timeoutMs)ms")
                }
                try? await Task.sleep(nanoseconds: pollIntervalNs)
            }
        }
    }

    private static func registerReadEvent(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "read_event",
            description: "Read a single runtime event by id, returning its full structured payload (uncapped depth). Tracer events are decoded into named fields with caller and backtrace pre-symbolicated as $type:Symbol references. The event log is a bounded ring buffer, so older ids may have been evicted; in that case the tool returns not-found.",
            inputSchemaJSON: """
                {"type":"object","properties":{"event_id":{"type":"string"},"symbolicate":{"type":"boolean","description":"For tracer events, symbolicate caller and backtrace addresses (default true)."}},"required":["event_id"],"additionalProperties":false}
                """,
            isObserve: true,
            needs: [.project]
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            guard let engine else { return errorResult("engine unavailable", code: .unavailable) }
            guard let raw = invocation.args["event_id"] as? String, let eventID = UUID(uuidString: raw) else {
                return errorResult("missing or invalid event_id", code: .invalidInput)
            }
            guard let event = engine.eventLog.events.first(where: { $0.id == eventID }) else {
                return errorResult("no event with id \(eventID); the ring buffer may have evicted it", code: .notFound)
            }
            let symbolicate = (invocation.args["symbolicate"] as? Bool) ?? true
            let options = EventListingOptions(payloadDetail: .full, symbolicateAddresses: symbolicate)
            let symbols = await collectSymbolLookup(in: [event], options: options, engine: engine)
            let obj = renderEventJSON(event, options: options, symbols: symbols)
            return makeResult(jsonObject: obj, summary: "Event \(eventID.uuidString) (\(describeEventKind(event)))")
        }
    }

    private struct EventListingRequest {
        let filter: EventFilter
        let options: EventListingOptions
    }

    private struct EventListingOptions {
        enum PayloadDetail {
            case omit
            case compact
            case full

            var jsonOptions: JSInspectValue.AgentJSONOptions? {
                switch self {
                case .omit: return nil
                case .compact: return .compact
                case .full: return .full
                }
            }
        }

        let payloadDetail: PayloadDetail
        let symbolicateAddresses: Bool
    }

    private struct EventFilter {
        var sessionID: UUID?
        var kindSubstring: String?
        var pattern: Regex<AnyRegexOutput>?
        var sinceEventID: UUID?
    }

    private struct EventFilterError: Swift.Error {
        let message: String
    }

    private static func parseEventListingRequest(_ args: [String: Any], defaultDetail: EventListingOptions.PayloadDetail) throws -> EventListingRequest {
        let filter = try parseEventFilter(args)
        let includePayload = (args["include_payload"] as? Bool) ?? true
        let symbolicate = (args["symbolicate"] as? Bool) ?? true
        let options = EventListingOptions(
            payloadDetail: includePayload ? defaultDetail : .omit,
            symbolicateAddresses: symbolicate
        )
        return EventListingRequest(filter: filter, options: options)
    }

    private static func parseEventFilter(_ args: [String: Any]) throws -> EventFilter {
        var filter = EventFilter()
        filter.sessionID = parseSessionID(args)
        if let kind = args["kind"] as? String, !kind.isEmpty {
            filter.kindSubstring = kind
        }
        if let raw = (args["match_pattern"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            do {
                filter.pattern = try Regex(raw).ignoresCase()
            } catch {
                throw EventFilterError(message: "invalid match_pattern: \(error.localizedDescription)")
            }
        }
        if let sinceRaw = args["since_event_id"] as? String, !sinceRaw.isEmpty {
            guard let id = UUID(uuidString: sinceRaw) else {
                throw EventFilterError(message: "invalid since_event_id")
            }
            filter.sinceEventID = id
        }
        return filter
    }

    private static func filteredEvents(_ events: [RuntimeEvent], filter: EventFilter) -> [RuntimeEvent] {
        var slice = events[...]
        if let since = filter.sinceEventID, let cut = slice.firstIndex(where: { $0.id == since }) {
            slice = slice[slice.index(after: cut)...]
        }
        return slice.filter { event in
            if let id = filter.sessionID, event.sessionID != id { return false }
            if let kind = filter.kindSubstring, !describeEventKind(event).contains(kind) { return false }
            if let pattern = filter.pattern, !describeEventSummary(event).contains(pattern) { return false }
            return true
        }
    }

    private static func eventListingResult(
        _ events: [RuntimeEvent],
        totalConsidered: Int,
        options: EventListingOptions,
        engine: Engine,
        summary: String? = nil
    ) async -> ActionResult {
        let symbols = await collectSymbolLookup(in: events, options: options, engine: engine)
        let array = events.map { renderEventJSON($0, options: options, symbols: symbols) }
        let resolvedSummary = summary ?? "Returned \(events.count) of \(totalConsidered) matching event\(totalConsidered == 1 ? "" : "s")"
        return makeResult(jsonObject: array, summary: resolvedSummary)
    }

    private static func collectSymbolLookup(in events: [RuntimeEvent], options: EventListingOptions, engine: Engine) async -> SymbolLookup {
        guard options.symbolicateAddresses else { return SymbolLookup() }

        var addressesBySession: [UUID: Set<UInt64>] = [:]
        for event in events {
            guard let sid = event.sessionID, isTracerEvent(event) else { continue }
            guard case .jsValue(let value) = event.payload,
                let tracer = Engine.parseTracerEvent(from: value)
            else { continue }
            var addresses = addressesBySession[sid] ?? []
            if let address = tracer.caller.nativePointerAddress {
                addresses.insert(address)
            }
            for pointer in tracer.backtrace ?? [] {
                if let address = pointer.nativePointerAddress {
                    addresses.insert(address)
                }
            }
            addressesBySession[sid] = addresses
        }

        var bySession: [UUID: [UInt64: SymbolDisplay]] = [:]
        for (sessionID, addressSet) in addressesBySession where !addressSet.isEmpty {
            let addresses = Array(addressSet)
            let displays = await engine.symbolDisplay(sessionID: sessionID, addresses: addresses)
            var map: [UInt64: SymbolDisplay] = [:]
            for (idx, display) in displays.enumerated() where idx < addresses.count {
                map[addresses[idx]] = display
            }
            bySession[sessionID] = map
        }

        return SymbolLookup(bySession: bySession)
    }

    private struct SymbolLookup {
        private let bySession: [UUID: [UInt64: SymbolDisplay]]

        init(bySession: [UUID: [UInt64: SymbolDisplay]] = [:]) {
            self.bySession = bySession
        }

        func symbol(for address: UInt64, sessionID: UUID) -> SymbolDisplay? {
            bySession[sessionID]?[address]
        }
    }

    private static func renderEventJSON(_ event: RuntimeEvent, options: EventListingOptions, symbols: SymbolLookup) -> [String: Any] {
        let formatter = ISO8601DateFormatter()
        var obj: [String: Any] = [
            "id": event.id.uuidString,
            "kind": describeEventKind(event),
            "timestamp": formatter.string(from: event.timestamp),
            "summary": describeEventSummary(event),
        ]
        if let sid = event.sessionID { obj["session_id"] = sid.uuidString }
        if let jsonOptions = options.payloadDetail.jsonOptions,
            let payload = renderEventPayload(event, jsonOptions: jsonOptions, symbols: symbols) {
            obj["payload"] = payload
        }
        return obj
    }

    private static func renderEventPayload(_ event: RuntimeEvent, jsonOptions: JSInspectValue.AgentJSONOptions, symbols: SymbolLookup) -> Any? {
        switch event.payload {
        case .consoleMessage(let msg):
            return [
                "$type": "ConsoleMessage",
                "level": msg.level.rawValue,
                "values": msg.values.map { $0.toAgentJSON(options: jsonOptions) },
            ] as [String: Any]
        case .jsError(let err):
            return jsErrorPayload(err, jsonOptions: jsonOptions)
        case .jsValue(let value):
            if isTracerEvent(event),
                let decoded = decodeTracerPayload(value, sessionID: event.sessionID, jsonOptions: jsonOptions, symbols: symbols) {
                return decoded
            }
            return value.toAgentJSON(options: jsonOptions)
        case .raw(let message, _):
            if isSyscallEvent(event), let dict = message as? [String: Any] {
                return dict
            }
            return nil
        }
    }

    private static func isSyscallEvent(_ event: RuntimeEvent) -> Bool {
        if case .kernelSyscall = event.source { return true }
        return false
    }

    private static func syscallSummary(_ dict: [String: Any]) -> String {
        let name = (dict["name"] as? String) ?? "syscall"
        if (dict["phase"] as? String) == "exit" {
            if let ret = dict["ret"] { return "\(name) = \(ret)" }
            return "\(name) exit"
        }
        let args = (dict["args"] as? [String]) ?? []
        let paths = (dict["paths"] as? [String]) ?? []
        let suffix = paths.isEmpty ? "" : "  " + paths.joined(separator: ", ")
        let ret = dict["ret"].map { " = \($0)" } ?? ""
        return "\(name)(\(args.prefix(6).joined(separator: ", ")))\(ret)\(suffix)"
    }

    private static func isTracerEvent(_ event: RuntimeEvent) -> Bool {
        if case .instrument(_, let name, _) = event.source, name == "tracer" { return true }
        return false
    }

    private static func decodeTracerPayload(
        _ value: JSInspectValue,
        sessionID: UUID?,
        jsonOptions: JSInspectValue.AgentJSONOptions,
        symbols: SymbolLookup
    ) -> [String: Any]? {
        guard let tracer = Engine.parseTracerEvent(from: value) else { return nil }
        var obj: [String: Any] = [
            "$type": "TracerEvent",
            "hook_id": tracer.id.uuidString,
            "timestamp_ms": tracer.timestamp,
            "thread_id": tracer.threadId,
            "depth": tracer.depth,
            "caller": symbolReferenceJSON(for: tracer.caller, sessionID: sessionID, symbols: symbols),
            "message": tracer.message.toAgentJSON(options: jsonOptions),
        ]
        if let backtrace = tracer.backtrace {
            obj["backtrace"] = backtrace.map { symbolReferenceJSON(for: $0, sessionID: sessionID, symbols: symbols) }
        }
        return obj
    }

    private static func symbolReferenceJSON(for pointer: JSInspectValue, sessionID: UUID?, symbols: SymbolLookup) -> Any {
        guard case .nativePointer(let raw) = pointer else {
            return pointer.toAgentJSON(options: .compact)
        }
        guard let sid = sessionID,
            let address = pointer.nativePointerAddress,
            let display = symbols.symbol(for: address, sessionID: sid),
            display.raw != nil || display.overlay != nil
        else {
            return ["$type": "NativePointer", "value": raw] as [String: Any]
        }
        return symbolJSON(display, address: raw)
    }

    private static func symbolJSON(_ display: SymbolDisplay, address: String) -> [String: Any] {
        var obj: [String: Any] = [
            "$type": "Symbol",
            "address": address,
            "name": display.primary,
        ]
        if let raw = display.raw {
            obj["module"] = raw.module
            obj["raw_name"] = raw.name
            if let offset = raw.offset {
                obj["raw_offset"] = offset
            }
        }
        if let overlay = display.overlay {
            obj["insight_name"] = overlay.title
            if overlay.offset != 0 {
                obj["insight_offset"] = overlay.offset
            }
        }
        if let source = display.source {
            obj["file"] = source.file
            obj["line"] = source.line
            if let column = source.column {
                obj["column"] = column
            }
        }
        return obj
    }

    private static func jsErrorPayload(_ err: JSError, jsonOptions: JSInspectValue.AgentJSONOptions) -> [String: Any] {
        var dict: [String: Any] = [
            "$type": "Error",
            "message": err.text,
        ]
        if let fileName = err.fileName {
            dict["file"] = fileName
        }
        if let lineNumber = err.lineNumber {
            dict["line"] = lineNumber
        }
        if let columnNumber = err.columnNumber {
            dict["column"] = columnNumber
        }
        if let stack = err.stack, !stack.isEmpty {
            dict["stack"] = stack
        }
        return dict
    }

    private static func registerResolveSymbol(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "resolve_symbol",
            description: "Resolve a symbol query to one or more addresses. Queries support globbing (e.g. '*Keychain*'). 'function' searches module exports; 'objc-method' / 'swift-func' / 'java-method' / 'debug-symbol' search those runtimes (Java requires the frida-java-bridge package — install via install_package). 'absolute-instruction' just packages a hex address as an instruction anchor; 'relative-function' takes 'MODULE!OFFSET'.",
            inputSchemaJSON: """
                {"type":"object","properties":{"session_id":{"type":"string"},"scope":{"type":"string","enum":["function","module","imports","relative-function","absolute-instruction","objc-method","swift-func","java-method","debug-symbol"]},"query":{"type":"string"}},"required":["session_id","scope","query"],"additionalProperties":false}
                """,
            isObserve: true,
            requiresSession: true
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            guard let engine, let sessionID = parseSessionID(invocation.args) else {
                return errorResult("missing or invalid session_id", code: .invalidInput)
            }
            guard let node = engine.node(forSessionID: sessionID) else {
                return errorResult("no attached session for id \(sessionID)", code: .notFound)
            }
            guard let scope = invocation.args["scope"] as? String,
                let query = invocation.args["query"] as? String
            else {
                return errorResult("missing scope or query", code: .invalidInput)
            }
            do {
                let results = try await node.resolveTargets(scope: scope, query: query).map(toolTarget)
                return makeResult(jsonObject: results, summary: "Found \(results.count) match\(results.count == 1 ? "" : "es")")
            } catch {
                return errorResult("resolve failed: \(error.localizedDescription)")
            }
        }
    }

    private static func registerDisassemble(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "disassemble",
            description: "Disassemble instructions starting at the given address. Returns plain-text assembly with addresses and bytes. Use after resolve_symbol to look at a function's body. The 'scope' field is 'function' when the address is a known function start (output covers the whole function, may be shorter than count) or 'span' otherwise (output is exactly count instructions from the address).",
            inputSchemaJSON: """
                {"type":"object","properties":{"session_id":{"type":"string"},"address":{"type":"string","description":"Hex address, e.g. 0x1004500"},"count":{"type":"integer","minimum":1,"maximum":256,"default":32}},"required":["session_id","address"],"additionalProperties":false}
                """,
            isObserve: true,
            requiresSession: true
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            guard let engine, let sessionID = parseSessionID(invocation.args) else {
                return errorResult("missing or invalid session_id", code: .invalidInput)
            }
            guard let addrString = invocation.args["address"] as? String,
                let address = parseHexAddress(addrString)
            else {
                return errorResult("missing or invalid address", code: .invalidInput)
            }
            let count = (invocation.args["count"] as? Int) ?? 32
            guard let dis = engine.disassembler(forSessionID: sessionID) else {
                return errorResult("no disassembler for session", code: .notFound)
            }
            guard engine.node(forSessionID: sessionID) != nil else {
                return errorResult("no attached session for id \(sessionID)", code: .notFound)
            }
            let page = await dis.disassemblePage(DisassemblyRequest(address: address, count: count, appearance: .light))
            let text: String = page.lines.map { (line: DisassemblyLine) -> String in
                let addr: String = String(format: "0x%llx", line.address)
                let asm: String = line.asmText.plainText
                let comment: String = line.commentText?.plainText ?? ""
                let suffix: String = comment.isEmpty ? "" : "  \(comment)"
                return "\(addr)  \(asm)\(suffix)"
            }.joined(separator: "\n")
            let scopeLabel: String
            switch page.scope {
            case .function: scopeLabel = "function"
            case .span: scopeLabel = "span"
            }
            let payload: [String: Any] = [
                "address": addrString,
                "count": page.lines.count,
                "scope": scopeLabel,
                "text": text,
            ]
            return makeResult(jsonObject: payload, summary: "Disassembled \(page.lines.count) instruction\(page.lines.count == 1 ? "" : "s") at \(addrString)")
        }
    }

    private static func registerReadMemory(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "read_memory",
            description: "Read up to 4096 bytes of process memory. 'format' picks the response shape: 'hex' (space-separated hex bytes, default), 'utf8' (decoded string up to the first invalid sequence), or 'cstring' (NUL-terminated C string, count is the maximum scan length). Use the narrowest format that answers your question — large hex dumps burn tokens.",
            inputSchemaJSON: """
                {"type":"object","properties":{"session_id":{"type":"string"},"address":{"type":"string","description":"Hex address"},"count":{"type":"integer","minimum":1,"maximum":4096,"default":256},"format":{"type":"string","enum":["hex","utf8","cstring"],"default":"hex"}},"required":["session_id","address"],"additionalProperties":false}
                """,
            isObserve: true,
            requiresSession: true
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            guard let engine, let sessionID = parseSessionID(invocation.args) else {
                return errorResult("missing or invalid session_id", code: .invalidInput)
            }
            guard let addrString = invocation.args["address"] as? String,
                let address = parseHexAddress(addrString)
            else {
                return errorResult("missing or invalid address", code: .invalidInput)
            }
            let count = min((invocation.args["count"] as? Int) ?? 256, 4096)
            let format = (invocation.args["format"] as? String) ?? "hex"
            guard ["hex", "utf8", "cstring"].contains(format) else {
                return errorResult("format must be one of hex, utf8, cstring", code: .invalidInput)
            }
            guard let node = engine.node(forSessionID: sessionID) else {
                return errorResult("no attached session for id \(sessionID)", code: .notFound)
            }
            do {
                let bytes = try await node.readRemoteMemory(at: address, count: count)
                var payload: [String: Any] = [
                    "address": addrString,
                    "count": bytes.count,
                    "format": format,
                ]
                switch format {
                case "hex":
                    payload["hex"] = bytes.map { String(format: "%02x", $0) }.joined(separator: " ")
                case "utf8":
                    payload["string"] = String(bytes: bytes, encoding: .utf8) as Any? ?? NSNull()
                case "cstring":
                    let nulIndex = bytes.firstIndex(of: 0) ?? bytes.endIndex
                    payload["string"] = String(bytes: bytes[..<nulIndex], encoding: .utf8) as Any? ?? NSNull()
                default:
                    break
                }
                return makeResult(jsonObject: payload, summary: "Read \(bytes.count) bytes at \(addrString)")
            } catch {
                return errorResult("memory read failed: \(error.localizedDescription)", code: .failed)
            }
        }
    }

    private static func registerWriteMemory(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "write_memory",
            description: "Write up to 4096 bytes to process memory. Pass 'bytes' as a hex string (e.g. 'deadbeef'). Returns the number of bytes written. Requires user approval; only use when you've justified the patch in a finding.",
            inputSchemaJSON: """
                {"type":"object","properties":{"session_id":{"type":"string"},"address":{"type":"string","description":"Hex address"},"bytes":{"type":"string","description":"Hex string of bytes to write (no 0x prefix, no spaces, even length)"}},"required":["session_id","address","bytes"],"additionalProperties":false}
                """,
            isObserve: false,
            requiresSession: true
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            guard let engine, let sessionID = parseSessionID(invocation.args) else {
                return errorResult("missing or invalid session_id", code: .invalidInput)
            }
            guard let addrString = invocation.args["address"] as? String,
                let address = parseHexAddress(addrString)
            else {
                return errorResult("missing or invalid address", code: .invalidInput)
            }
            guard let hexString = invocation.args["bytes"] as? String,
                let bytes = parseHexBytes(hexString),
                !bytes.isEmpty,
                bytes.count <= 4096
            else {
                return errorResult("bytes must be a non-empty even-length hex string up to 8192 chars", code: .invalidInput)
            }
            guard let node = engine.node(forSessionID: sessionID) else {
                return errorResult("no attached session for id \(sessionID)", code: .notFound)
            }
            do {
                try await node.writeRemoteMemory(at: address, bytes: bytes)
                let payload: [String: Any] = [
                    "address": addrString,
                    "count": bytes.count,
                ]
                return makeResult(jsonObject: payload, summary: "Wrote \(bytes.count) bytes at \(addrString)")
            } catch {
                return errorResult("memory write failed: \(error.localizedDescription)")
            }
        }
    }

    private static func registerListNotebookEntries(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "list_notebook_entries",
            description: "List notebook entries in this project. Returns id, kind (note or capture), title, a short details preview, and optional session/process attribution. Use read_notebook_entry to fetch full bodies.",
            inputSchemaJSON: """
                {"type":"object","properties":{},"additionalProperties":false}
                """,
            isObserve: true,
            requiresSession: false
        )
        catalog.register(spec: spec) { [weak engine] _ in
            guard let engine else { return errorResult("engine unavailable", code: .unavailable) }
            let array = engine.notebookEntries.map(notebookListEntry)
            return makeResult(jsonObject: array, summary: "\(array.count) notebook entr\(array.count == 1 ? "y" : "ies")")
        }
    }

    private static func registerReadNotebookEntry(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "read_notebook_entry",
            description: "Read a notebook entry's full body, including the complete details text.",
            inputSchemaJSON: """
                {"type":"object","properties":{"entry_id":{"type":"string"}},"required":["entry_id"],"additionalProperties":false}
                """,
            isObserve: true,
            requiresSession: false
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            guard let engine else { return errorResult("engine unavailable", code: .unavailable) }
            guard let entryID = (invocation.args["entry_id"] as? String).flatMap(UUID.init(uuidString:)) else {
                return errorResult("missing or invalid entry_id", code: .invalidInput)
            }
            guard let entry = engine.notebookEntries.first(where: { $0.id == entryID }) else {
                return errorResult("no notebook entry with id \(entryID)", code: .notFound)
            }
            var payload = notebookListEntry(entry)
            payload["details"] = entry.details
            return makeResult(jsonObject: payload, summary: "Notebook entry: \(entry.title)")
        }
    }

    private static func registerCreateNotebookEntry(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "create_notebook_entry",
            description: "Create a notebook entry. 'kind' defaults to 'note' (a freeform note). Use 'capture' when the body comes from a target observation. Requires user approval.",
            inputSchemaJSON: """
                {"type":"object","properties":{"title":{"type":"string"},"details":{"type":"string"},"kind":{"type":"string","enum":["note","capture"],"default":"note"},"session_id":{"type":"string"}},"required":["title","details"],"additionalProperties":false}
                """,
            isObserve: false,
            requiresSession: false
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            guard let engine else { return errorResult("engine unavailable", code: .unavailable) }
            guard let title = invocation.args["title"] as? String, !title.isEmpty else {
                return errorResult("missing title", code: .invalidInput)
            }
            guard let details = invocation.args["details"] as? String else {
                return errorResult("missing details", code: .invalidInput)
            }
            let kind: NotebookEntry.Kind = ((invocation.args["kind"] as? String) == "capture") ? .capture : .note
            let sessionID = (invocation.args["session_id"] as? String).flatMap(UUID.init(uuidString:))
            let processName = sessionID.flatMap { id in engine.sessions.first(where: { $0.id == id })?.processName }
            let entry = NotebookEntry(
                kind: kind,
                title: title.withoutInlineMarkdown,
                details: details,
                sessionID: sessionID,
                processName: processName
            )
            engine.addNotebookEntry(entry)
            return makeResult(jsonObject: ["entry_id": entry.id.uuidString, "title": entry.title], summary: "Created notebook entry: \(entry.title)")
        }
    }

    private static func registerUpdateNotebookEntry(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "update_notebook_entry",
            description: "Update a notebook entry's title, details, or kind. Only fields you pass change. Requires user approval.",
            inputSchemaJSON: """
                {"type":"object","properties":{"entry_id":{"type":"string"},"title":{"type":"string"},"details":{"type":"string"},"kind":{"type":"string","enum":["note","capture"]}},"required":["entry_id"],"additionalProperties":false}
                """,
            isObserve: false,
            requiresSession: false
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            guard let engine else { return errorResult("engine unavailable", code: .unavailable) }
            guard let entryID = (invocation.args["entry_id"] as? String).flatMap(UUID.init(uuidString:)) else {
                return errorResult("missing or invalid entry_id", code: .invalidInput)
            }
            guard var entry = engine.notebookEntries.first(where: { $0.id == entryID }) else {
                return errorResult("no notebook entry with id \(entryID)", code: .notFound)
            }
            if let title = invocation.args["title"] as? String, !title.isEmpty {
                entry.title = title.withoutInlineMarkdown
            }
            if let details = invocation.args["details"] as? String {
                entry.details = details
            }
            if let kindRaw = invocation.args["kind"] as? String {
                entry.kind = (kindRaw == "capture") ? .capture : .note
            }
            engine.updateNotebookEntry(entry)
            return makeResult(jsonObject: ["entry_id": entry.id.uuidString, "title": entry.title], summary: "Updated notebook entry: \(entry.title)")
        }
    }

    private static func registerDeleteNotebookEntry(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "delete_notebook_entry",
            description: "Delete a notebook entry. Requires user approval.",
            inputSchemaJSON: """
                {"type":"object","properties":{"entry_id":{"type":"string"}},"required":["entry_id"],"additionalProperties":false}
                """,
            isObserve: false,
            requiresSession: false
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            guard let engine else { return errorResult("engine unavailable", code: .unavailable) }
            guard let entryID = (invocation.args["entry_id"] as? String).flatMap(UUID.init(uuidString:)) else {
                return errorResult("missing or invalid entry_id", code: .invalidInput)
            }
            guard let entry = engine.notebookEntries.first(where: { $0.id == entryID }) else {
                return errorResult("no notebook entry with id \(entryID)", code: .notFound)
            }
            engine.deleteNotebookEntry(entry)
            return makeResult(jsonObject: ["entry_id": entryID.uuidString, "removed": true], summary: "Deleted notebook entry: \(entry.title)")
        }
    }

    private static func notebookListEntry(_ entry: NotebookEntry) -> [String: Any] {
        var payload: [String: Any] = [
            "entry_id": entry.id.uuidString,
            "kind": entry.kind.rawValue,
            "title": entry.title,
            "preview": String(entry.details.prefix(200)),
            "timestamp": ISO8601DateFormatter().string(from: entry.timestamp),
        ]
        if let sessionID = entry.sessionID {
            payload["session_id"] = sessionID.uuidString
        }
        if let processName = entry.processName {
            payload["process_name"] = processName
        }
        return payload
    }

    private static func registerEvalREPL(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "eval_repl",
            description: "Run a one-off JavaScript snippet in the target process via Frida's REPL and return its value inline. The result is `{cell_id, code, kind, value?, text?}` where kind is 'value' (JS expression result, `value` is the $type-tagged structured encoding used elsewhere) or 'text' (pipeline output or error message in `text`). Requires user approval — `intent` is shown to the approver and recorded in the audit log, so write a sentence that makes the why obvious.",
            inputSchemaJSON: """
                {"type":"object","properties":{"session_id":{"type":"string"},"code":{"type":"string"},"intent":{"type":"string","description":"One sentence shown to the approver explaining why you're running this; logged with the action."}},"required":["session_id","code","intent"],"additionalProperties":false}
                """,
            isObserve: false,
            requiresSession: true,
            codePreview: CodePreviewArg(field: "code", language: .fridaJavaScript)
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            guard let engine, let sessionID = parseSessionID(invocation.args) else {
                return errorResult("missing or invalid session_id", code: .invalidInput)
            }
            guard let code = invocation.args["code"] as? String, !code.isEmpty else {
                return errorResult("missing code", code: .invalidInput)
            }
            guard let node = engine.node(forSessionID: sessionID) else {
                return errorResult("no attached session for id \(sessionID)", code: .notFound)
            }
            let cellID = UUID()
            guard let result = await node.evalInREPL(code, cellID: cellID) else {
                return errorResult("REPL evaluation produced no result", code: .unavailable)
            }
            return evalREPLResult(result)
        }
    }

    private static func evalREPLResult(_ result: REPLResult) -> ActionResult {
        let cellShort = result.id.uuidString.prefix(8)
        var payload: [String: Any] = [
            "cell_id": result.id.uuidString,
            "code": result.code,
        ]
        let summary: String
        switch result.value {
        case .js(let value):
            payload["kind"] = "value"
            payload["value"] = value.toAgentJSON(options: .compact)
            summary = "REPL cell \(cellShort) → \(value.agentSummary())"
        case .text(let text):
            payload["kind"] = "text"
            payload["text"] = text
            let preview = text.count > 96 ? text.prefix(95) + "…" : Substring(text)
            summary = "REPL cell \(cellShort) → \(preview)"
        case .styled(let styled):
            let text = styled.plainText
            payload["kind"] = "text"
            payload["text"] = text
            let preview = text.count > 96 ? text.prefix(95) + "…" : Substring(text)
            summary = "REPL cell \(cellShort) → \(preview)"
        case .binary(let data, _):
            payload["kind"] = "binary"
            payload["byte_count"] = data.count
            summary = "REPL cell \(cellShort) → \(data.count) bytes"
        }
        return makeResult(jsonObject: payload, summary: summary)
    }

    private static func registerInstallTracerHook(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "install_tracer_hook",
            description: "Install a tracer hook. 'target' is either a hex address or a query for the chosen 'scope' (function / objc-method / swift-func / java-method / debug-symbol). 'kind' controls when the hook fires: 'function' on entry/exit, 'instruction' on a single instruction. Pass 'code' to start with custom JS in one shot; omit to install the default stub. The hook is enabled on install. If a hook already exists at the same anchor, the existing hook is returned unchanged — use update_tracer_hook to modify it. For Java, install_package frida-java-bridge first.",
            inputSchemaJSON: """
                {"type":"object","properties":{"session_id":{"type":"string"},"target":{"type":"string","description":"Hex address (0x...) or symbol query for the chosen scope"},"scope":{"type":"string","enum":["function","objc-method","swift-func","java-method","debug-symbol"],"default":"function","description":"Resolver to use when target isn't a hex address. Ignored when target is hex."},"kind":{"type":"string","enum":["function","instruction"],"default":"function"},"code":{"type":"string","description":"Custom JS handler. Omit to use the default stub for this hook kind."}},"required":["session_id","target"],"additionalProperties":false}
                """,
            isObserve: false,
            requiresSession: true,
            codePreview: CodePreviewArg(field: "code", language: .fridaTypeScript)
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            guard let engine, let sessionID = parseSessionID(invocation.args) else {
                return errorResult("missing or invalid session_id", code: .invalidInput)
            }
            guard let target = invocation.args["target"] as? String, !target.isEmpty else {
                return errorResult("missing target", code: .invalidInput)
            }
            let kindString = (invocation.args["kind"] as? String) ?? "function"
            let kind: TracerHookKind = kindString == "instruction" ? .instruction : .function
            let code = (invocation.args["code"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let scope = (invocation.args["scope"] as? String) ?? "function"

            let address: UInt64
            var preferredAnchor: AddressAnchor?
            var preferredDisplayName: String?
            if let parsed = parseHexAddress(target) {
                address = parsed
            } else {
                guard let node = engine.node(forSessionID: sessionID) else {
                    return errorResult("no attached session for id \(sessionID)", code: .notFound)
                }
                do {
                    let resolved = try await node.resolveTargets(scope: scope, query: target)
                    guard let first = resolved.first,
                        let addrStr = first["address"] as? String,
                        let parsed = parseHexAddress(addrStr)
                    else {
                        return errorResult("could not resolve target '\(target)' under scope '\(scope)'", code: .notFound)
                    }
                    address = parsed
                    preferredAnchor = decodeAnchorJSON(first["anchor"] as? [String: Any])
                    preferredDisplayName = first["displayName"] as? String
                } catch {
                    return errorResult("resolve failed: \(error.localizedDescription)")
                }
            }

            guard let result = await engine.addTracerHook(
                sessionID: sessionID,
                address: address,
                kind: kind,
                code: code,
                preferredAnchor: preferredAnchor,
                preferredDisplayName: preferredDisplayName
            ) else {
                return errorResult("failed to install hook at \(String(format: "0x%llx", address))")
            }
            let payload: [String: Any] = [
                "instrument_id": result.instrumentID.uuidString,
                "hook_id": result.hookID.uuidString,
                "address": String(format: "0x%llx", address),
                "target": target,
            ]
            return makeResult(
                jsonObject: payload,
                summary: "Installed tracer hook at \(String(format: "0x%llx", address)) (\(target))"
            )
        }
    }

    private static func toolTarget(_ resolved: [String: Any]) -> [String: Any] {
        [
            "scope": resolved["scope"] as Any,
            "display_name": resolved["displayName"] as Any,
            "detail": resolved["detail"] ?? NSNull(),
            "address": resolved["address"] as Any,
            "anchor": (resolved["anchor"] as? JSONObject).flatMap { try? AddressAnchor.fromJSON($0) }?.toolJSON ?? NSNull(),
        ]
    }

    private static func decodeAnchorJSON(_ obj: [String: Any]?) -> AddressAnchor? {
        guard let obj, let type = obj["type"] as? String else { return nil }
        switch type {
        case "absolute":
            guard let addrStr = obj["address"] as? String, let addr = parseHexAddress(addrStr) else { return nil }
            return .absolute(addr)
        case "moduleOffset":
            guard let name = obj["name"] as? String, let offset = obj["offset"] as? Int else { return nil }
            return .moduleOffset(name: name, offset: UInt64(offset))
        case "moduleExport":
            guard let name = obj["name"] as? String, let export = obj["export"] as? String else { return nil }
            return .moduleExport(name: name, export: export)
        case "objcMethod":
            guard let selector = obj["selector"] as? String else { return nil }
            return .objcMethod(selector: selector)
        case "swiftFunc":
            guard let module = obj["module"] as? String, let function = obj["function"] as? String else { return nil }
            return .swiftFunc(module: module, function: function)
        case "javaMethod":
            guard let className = obj["className"] as? String, let methodName = obj["methodName"] as? String else { return nil }
            return .javaMethod(className: className, methodName: methodName)
        case "debugSymbol":
            guard let name = obj["name"] as? String else { return nil }
            return .debugSymbol(name: name)
        default:
            return nil
        }
    }

    private static func registerListTracerHooks(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "list_tracer_hooks",
            description: "List tracer hooks installed on the session. Returns metadata only (id, target, kind, state, itrace) plus `compile_error` on any hook whose JS failed to compile. Fetch the JS body via read_tracer_hook when you need it.",
            inputSchemaJSON: """
                {"type":"object","properties":{"session_id":{"type":"string"}},"required":["session_id"],"additionalProperties":false}
                """,
            isObserve: true,
            requiresSession: true
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            guard let engine, let sessionID = parseSessionID(invocation.args) else {
                return errorResult("missing or invalid session_id", code: .invalidInput)
            }
            guard let hooks = engine.tracerHooks(forSessionID: sessionID) else {
                return makeResult(jsonObject: [], summary: "No tracer instrument on this session")
            }
            let array: [[String: Any]] = hooks.map { hook in
                var entry = hookListEntry(hook)
                if let err = tracerHookComponentStatus(engine: engine, sessionID: sessionID, hookID: hook.id) {
                    entry["compile_error"] = err
                }
                return entry
            }
            return makeResult(jsonObject: array, summary: "\(hooks.count) tracer hook\(hooks.count == 1 ? "" : "s")")
        }
    }

    private static func registerReadTracerHook(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "read_tracer_hook",
            description: "Read a tracer hook's full body, including its JS handler code. The `code` field is line-numbered (1-based, `<lineno>\\t<text>\\n`); strip the prefix before reuse. `line_count` is also returned. Use this only when you intend to read or edit the code; list_tracer_hooks is cheaper for surveying hooks.",
            inputSchemaJSON: """
                {"type":"object","properties":{"session_id":{"type":"string"},"hook_id":{"type":"string"}},"required":["session_id","hook_id"],"additionalProperties":false}
                """,
            isObserve: true,
            requiresSession: true
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            guard let engine, let sessionID = parseSessionID(invocation.args) else {
                return errorResult("missing or invalid session_id", code: .invalidInput)
            }
            guard let hookID = (invocation.args["hook_id"] as? String).flatMap(UUID.init(uuidString:)) else {
                return errorResult("missing or invalid hook_id", code: .invalidInput)
            }
            guard let hook = engine.tracerHook(sessionID: sessionID, hookID: hookID) else {
                return errorResult("no tracer hook with id \(hookID)", code: .notFound)
            }
            var payload = hookListEntry(hook)
            payload["code"] = numberedContent(hook.code)
            payload["line_count"] = lineCount(of: hook.code)
            if let err = tracerHookComponentStatus(engine: engine, sessionID: sessionID, hookID: hookID) {
                payload["compile_error"] = err
            }
            return makeResult(jsonObject: payload, summary: "Hook \(hook.displayName)")
        }
    }

    private static func registerUpdateTracerHook(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "update_tracer_hook",
            description: "Update one or more fields of a tracer hook. Only fields you pass change. Pass 'code' to swap the JS handler. Pass 'state' (\"enabled\" or \"disabled\") to toggle the hook. Pass 'itrace_arming' to arm instruction tracing for this hook with safety caps (max_invocations stops new captures once it's reached; max_bytes_per_invocation is each capture's buffer size). 'overrun' says what gives way when a capture outgrows its buffer: drop_newest (the default) drops new records and stops the capture once it has recorded max_bytes_per_invocation; keep_newest discards the oldest unread records instead and runs to the end of the call, so its end is always kept; keep_everything has the traced thread wait for the reader instead, so nothing is lost and the call runs no faster than it is read. Pass null to disarm.",
            inputSchemaJSON: """
                {"type":"object","properties":{"session_id":{"type":"string"},"hook_id":{"type":"string"},"code":{"type":"string"},"display_name":{"type":"string"},"state":{"type":"string","enum":["enabled","disabled"]},"itrace_arming":{"type":["object","null"],"properties":{"max_invocations":{"type":"integer","minimum":1,"default":5},"max_bytes_per_invocation":{"type":"integer","minimum":65536,"maximum":536870912,"default":1000000},"overrun":{"type":"string","enum":["drop_newest","keep_newest","keep_everything"],"default":"drop_newest"}},"additionalProperties":false}},"required":["session_id","hook_id"],"additionalProperties":false}
                """,
            isObserve: false,
            requiresSession: true,
            codePreview: CodePreviewArg(field: "code", language: .fridaTypeScript)
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            guard let engine, let sessionID = parseSessionID(invocation.args) else {
                return errorResult("missing or invalid session_id", code: .invalidInput)
            }
            guard let hookID = (invocation.args["hook_id"] as? String).flatMap(UUID.init(uuidString:)) else {
                return errorResult("missing or invalid hook_id", code: .invalidInput)
            }
            let code = invocation.args["code"] as? String
            let displayName = invocation.args["display_name"] as? String
            let state = (invocation.args["state"] as? String).flatMap(TracerConfig.Hook.State.init(rawValue:))
            let armingArg = invocation.args["itrace_arming"]

            guard let updated = await engine.updateTracerHook(sessionID: sessionID, hookID: hookID, { hook in
                if let code { hook.updateCode(code) }
                if let displayName { hook.displayName = displayName }
                if let state { hook.state = state }
                if armingArg is NSNull {
                    hook.itraceArming = nil
                } else if let armingObj = armingArg as? [String: Any] {
                    let maxInvocations = (armingObj["max_invocations"] as? Int) ?? ITraceArming.defaultMaxInvocations
                    let maxBytes = (armingObj["max_bytes_per_invocation"] as? Int) ?? ITraceArming.defaultMaxBytesPerInvocation
                    let overrun = (armingObj["overrun"] as? String).flatMap(TraceOverrun.init(rawValue:)) ?? .dropNewest
                    hook.itraceArming = ITraceArming(maxInvocations: maxInvocations, maxBytesPerInvocation: maxBytes, overrun: overrun)
                }
            }) else {
                return errorResult("no tracer hook with id \(hookID)", code: .notFound)
            }
            return tracerHookEditResult(engine: engine, sessionID: sessionID, hook: updated, summaryPrefix: "Updated hook \(updated.displayName)")
        }
    }

    private static func registerEditTracerHook(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "edit_tracer_hook",
            description: """
                Replace a contiguous range of lines in a tracer hook's JS handler. Lines are 1-based and inclusive; \
                `start_line` is the first line replaced and `end_line` is the last. To insert without replacing, pass \
                `end_line = start_line - 1`; to append, use `start_line = line_count + 1, end_line = line_count`. \
                `new_content` may span multiple lines and does not need a trailing newline. Prefer this over \
                update_tracer_hook's `code` field for targeted edits.
                """,
            inputSchemaJSON: """
                {"type":"object","properties":{"session_id":{"type":"string"},"hook_id":{"type":"string"},"start_line":{"type":"integer","minimum":1},"end_line":{"type":"integer","minimum":0},"new_content":{"type":"string"}},"required":["session_id","hook_id","start_line","end_line","new_content"],"additionalProperties":false}
                """,
            isObserve: false,
            requiresSession: true,
            codePreview: CodePreviewArg(field: "new_content", language: .fridaTypeScript)
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            guard let engine, let sessionID = parseSessionID(invocation.args) else {
                return errorResult("missing or invalid session_id", code: .invalidInput)
            }
            guard let hookID = (invocation.args["hook_id"] as? String).flatMap(UUID.init(uuidString:)) else {
                return errorResult("missing or invalid hook_id", code: .invalidInput)
            }
            guard let startLine = invocation.args["start_line"] as? Int else {
                return errorResult("missing or invalid start_line", code: .invalidInput)
            }
            guard let endLine = invocation.args["end_line"] as? Int else {
                return errorResult("missing or invalid end_line", code: .invalidInput)
            }
            guard let newContent = invocation.args["new_content"] as? String else {
                return errorResult("missing new_content", code: .invalidInput)
            }
            guard let existing = engine.tracerHook(sessionID: sessionID, hookID: hookID) else {
                return errorResult("no tracer hook with id \(hookID)", code: .notFound)
            }
            let updatedCode: String
            switch spliceLines(in: existing.code, startLine: startLine, endLine: endLine, replacement: newContent) {
            case .success(let result):
                updatedCode = result
            case .failure(let message):
                return errorResult(message, code: .invalidInput)
            }
            guard let updated = await engine.updateTracerHook(sessionID: sessionID, hookID: hookID, { hook in
                hook.updateCode(updatedCode)
            }) else {
                return errorResult("no tracer hook with id \(hookID)", code: .notFound)
            }
            return tracerHookEditResult(
                engine: engine,
                sessionID: sessionID,
                hook: updated,
                summaryPrefix: "Edited hook \(updated.displayName) lines \(startLine)–\(endLine)",
                extraFields: ["line_count": lineCount(of: updatedCode)]
            )
        }
    }

    private static func tracerHookEditResult(
        engine: Engine,
        sessionID: UUID,
        hook: TracerConfig.Hook,
        summaryPrefix: String,
        extraFields: [String: Any] = [:]
    ) -> ActionResult {
        var payload = hookListEntry(hook)
        for (k, v) in extraFields { payload[k] = v }
        let apply = tracerHookApplyJSON(engine: engine, sessionID: sessionID, hookID: hook.id)
        payload["apply"] = apply
        return makeResult(jsonObject: payload, summary: summaryPrefix + applySummarySuffix(apply))
    }

    private static func hookListEntry(_ hook: TracerConfig.Hook) -> [String: Any] {
        var entry: [String: Any] = [
            "hook_id": hook.id.uuidString,
            "display_name": hook.displayName,
            "kind": hook.kind.rawValue,
            "state": hook.state.rawValue,
        ]
        if let arming = hook.itraceArming {
            entry["itrace_arming"] = [
                "max_invocations": arming.maxInvocations,
                "max_bytes_per_invocation": arming.maxBytesPerInvocation,
                "overrun": arming.overrun.rawValue,
            ]
        }
        return entry
    }

    private static func tracerHookComponentStatus(engine: Engine, sessionID: UUID, hookID: UUID) -> [String: Any]? {
        guard let node = engine.node(forSessionID: sessionID),
            let ref = node.instruments.first(where: { $0.kind == .tracer }),
            let status = ref.componentStatuses[hookID]
        else { return nil }
        return status.toWireJSON()
    }

    private static func tracerHookApplyJSON(engine: Engine, sessionID: UUID, hookID: UUID) -> [String: Any] {
        guard let node = engine.node(forSessionID: sessionID),
            let ref = node.instruments.first(where: { $0.kind == .tracer }),
            ref.attachment == .attached
        else {
            return ["applied": false, "reason": "session not attached — edit persisted; will compile on next attach"]
        }
        if let status = ref.componentStatuses[hookID] {
            return ["applied": false, "compile_error": status.toWireJSON()]
        }
        if let status = ref.status {
            return ["applied": false, "instrument_error": status.toWireJSON()]
        }
        return ["applied": true]
    }

    private static func applySummarySuffix(_ apply: [String: Any]) -> String {
        if apply["applied"] as? Bool == true { return "" }
        if let err = apply["compile_error"] as? [String: Any], let msg = err["message"] as? String {
            return " — compile error: \(msg.prefix(80))"
        }
        if let err = apply["instrument_error"] as? [String: Any], let msg = err["message"] as? String {
            return " — instrument error: \(msg.prefix(80))"
        }
        if let reason = apply["reason"] as? String {
            return " — \(reason)"
        }
        return ""
    }

    private static func registerRemoveTracerHook(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "remove_tracer_hook",
            description: "Remove a tracer hook from the session.",
            inputSchemaJSON: """
                {"type":"object","properties":{"session_id":{"type":"string"},"hook_id":{"type":"string"}},"required":["session_id","hook_id"],"additionalProperties":false}
                """,
            isObserve: false,
            requiresSession: true
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            guard let engine, let sessionID = parseSessionID(invocation.args) else {
                return errorResult("missing or invalid session_id", code: .invalidInput)
            }
            guard let hookID = (invocation.args["hook_id"] as? String).flatMap(UUID.init(uuidString:)) else {
                return errorResult("missing or invalid hook_id", code: .invalidInput)
            }
            let removed = await engine.removeTracerHook(sessionID: sessionID, hookID: hookID)
            guard removed else {
                return errorResult("no tracer hook with id \(hookID)", code: .notFound)
            }
            let payload: [String: Any] = ["hook_id": hookID.uuidString, "removed": true]
            return makeResult(jsonObject: payload, summary: "Removed hook \(hookID)")
        }
    }

    private static func registerListInstruments(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "list_instruments",
            description: "List the instruments this project can attach, and the instrument folders it could link. Attachable entries have `id` (opaque descriptor id; pass to attach_instrument), `kind` (tracer | custom), `name`, `icon`. Custom instruments also report `def_id` (UUID for the custom_instrument_file/def tools) and source counts; one linked to a folder on disk reports `linked_folder` and `folder_state`: `in_sync`, `folder_changed` once its files were edited on disk (call reload_custom_instrument_from_folder to take them), or `diverged` when the project's copy was edited as well. Entries of `kind` folder are instruments in Luma's library that this project has not linked yet: pass their `path` to link_instrument_folder to get one you can attach.",
            inputSchemaJSON: """
                {"type":"object","properties":{},"additionalProperties":false}
                """,
            isObserve: true,
            requiresSession: false
        )
        catalog.register(spec: spec) { [weak engine] _ in
            guard let engine else { return errorResult("engine unavailable", code: .unavailable) }
            let attachable = engine.descriptors.compactMap { instrumentDescriptorListEntry($0, engine: engine) }
            let array = attachable + linkableInstrumentFolderListEntries(engine: engine)
            return makeResult(jsonObject: array, summary: "\(array.count) instrument\(array.count == 1 ? "" : "s")")
        }
    }

    private static func instrumentDescriptorListEntry(_ descriptor: InstrumentDescriptor, engine: Engine) -> [String: Any]? {
        var entry: [String: Any] = [
            "id": descriptor.id,
            "name": descriptor.displayName,
            "icon": describeIcon(descriptor.icon),
        ]
        switch descriptor.kind {
        case .tracer:
            entry["kind"] = "tracer"
        case .custom:
            guard let defID = UUID(uuidString: descriptor.sourceIdentifier),
                let def = engine.customInstruments.def(withId: defID)
            else { return nil }
            entry["kind"] = "custom"
            entry["def_id"] = defID.uuidString
            entry["setting_count"] = def.settings.count
            entry["widget_count"] = def.widgets.count
            entry.merge(linkedInstrumentFolderJSON(defID: defID, engine: engine)) { _, new in new }
        case .codeShare:
            return nil
        }
        return entry
    }

    private static func linkableInstrumentFolderListEntries(engine: Engine) -> [[String: Any]] {
        engine.instrumentFolders.reload()
        return engine.instrumentFolders.folders
            .filter { engine.customInstrumentID(linkedToFolderAt: $0.folderURL) == nil }
            .map { folder in
                [
                    "kind": "folder",
                    "name": folder.name,
                    "icon": describeIcon(folder.icon),
                    "path": folder.folderURL.path,
                ]
            }
    }

    private static func linkedInstrumentFolderJSON(defID: UUID, engine: Engine) -> [String: Any] {
        guard let link = engine.instrumentFolderLinks[defID] else { return [:] }
        return [
            "linked_folder": link.path,
            "folder_state": instrumentFolderStateName(engine.instrumentFolderDrifts[defID]),
        ]
    }

    private static func instrumentFolderStateName(_ drift: InstrumentFolderDrift?) -> String {
        switch drift {
        case nil: "in_sync"
        case .folderChanged: "folder_changed"
        case .diverged: "diverged"
        }
    }

    private static func registerReadCustomInstrument(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "read_custom_instrument",
            description: "Read a custom instrument's metadata: entrypoint, dependencies, settings, widgets, and the list of file paths, plus `linked_folder` and `folder_state` (in_sync | folder_changed | diverged) when it is linked to a folder on disk. File contents are NOT included — call read_custom_instrument_file for each path you need.",
            inputSchemaJSON: """
                {"type":"object","properties":{"def_id":{"type":"string"}},"required":["def_id"],"additionalProperties":false}
                """,
            isObserve: true,
            requiresSession: false
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            await withResolvedCustomInstrumentDef(invocation.args, engine: engine) { engine, defID, def in
                let files = engine.customInstruments.files(forDefID: defID)
                let payload = customInstrumentJSON(def: def, files: files)
                    .merging(linkedInstrumentFolderJSON(defID: defID, engine: engine)) { _, new in new }
                return makeResult(jsonObject: payload, summary: "Custom instrument \(def.name)")
            }
        }
    }

    private static func registerCreateCustomInstrument(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "create_custom_instrument",
            description: "Create a custom instrument definition seeded with a `main.ts` file containing the canonical skeleton (the entrypoint). Use write_custom_instrument_file to replace its contents, and add helper files as needed. Optional 'icon' is a catalog id (e.g. wand-stars, bug, scope, network). Optional 'dependencies' names the npm packages the instrument imports; 'settings' declares config toggles; 'widgets' declares live UI elements; 'layout' says how the instance page places them.",
            inputSchemaJSON: """
                {"type":"object","properties":{"name":{"type":"string"},"dependencies":{"type":"object","additionalProperties":{"type":"string"},"description":"npm packages this instrument imports, as name → version range (e.g. {\\"frida-java-bridge\\":\\"^7.0.0\\"}). Installed for this instrument alone, ahead of the project-wide packages."},"icon":{"type":"string","description":"Catalog id like wand-stars, bug, scope, network — see list_custom_instrument_icons"},"compatibility":\(compatibilitySchemaJSON),"settings":{"type":"array","items":{"type":"object","properties":{"id":{"type":"string"},"name":{"type":"string"},"enabled_by_default":{"type":"boolean","default":true}},"required":["id","name"],"additionalProperties":false}},"widgets":\(widgetsSchemaJSON),"layout":\(layoutSchemaJSON)},"required":["name"],"additionalProperties":false}
                """,
            isObserve: false,
            requiresSession: false
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            guard let engine else { return errorResult("engine unavailable", code: .unavailable) }
            guard let name = invocation.args["name"] as? String, !name.isEmpty else {
                return errorResult("missing name", code: .invalidInput)
            }
            let icon = parseIconArg(invocation.args["icon"] as? String)
            let compatibility = parseCompatibilityArg(invocation.args["compatibility"])
            let dependencies = (invocation.args["dependencies"] as? [String: String]) ?? [:]
            let settings = parseSettingsArg(invocation.args["settings"])
            let widgets = parseWidgetsArg(invocation.args["widgets"])
            if let problem = widgetProblem(in: widgets) {
                return errorResult(problem, code: .invalidInput)
            }
            let layout: InstrumentLayout?
            do throws(InstrumentWidget.Problem) {
                layout = try parseLayoutArg(invocation.args["layout"], placing: widgets)
            } catch {
                return errorResult(layoutProblemText(error), code: .invalidInput)
            }
            var def = engine.createCustomInstrument(name: name, icon: icon)
            if !compatibility.isUniversal || !dependencies.isEmpty || !settings.isEmpty || !widgets.isEmpty {
                def.compatibility = compatibility
                def.dependencies = dependencies
                def.settings = settings
                def.widgets = widgets
                def.layout = layout
                engine.updateCustomInstrument(def)
            }
            return makeResult(
                jsonObject: ["def_id": def.id.uuidString, "name": def.name, "entrypoint": def.entrypoint],
                summary: "Created custom instrument \(def.name)"
            )
        }
    }

    private static func registerUpdateCustomInstrument(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "update_custom_instrument",
            description: "Update a custom instrument's metadata: name, dependencies, icon, compatibility, settings, widgets, or layout. Only fields you pass change. Passing 'dependencies', 'settings' or 'widgets' replaces the whole set — pass an empty one to clear. Passing 'layout' replaces it, null being the plain stack; a layout places every widget exactly once, so pass it again when the widgets it places change. File contents are managed via write_custom_instrument_file; the entrypoint via set_custom_instrument_entrypoint.",
            inputSchemaJSON: """
                {"type":"object","properties":{"def_id":{"type":"string"},"name":{"type":"string"},"dependencies":{"type":"object","additionalProperties":{"type":"string"},"description":"npm packages this instrument imports, as name → version range (e.g. {\\"frida-java-bridge\\":\\"^7.0.0\\"}). Installed for this instrument alone, ahead of the project-wide packages."},"icon":{"type":"string"},"compatibility":\(compatibilitySchemaJSON),"settings":{"type":"array","items":{"type":"object","properties":{"id":{"type":"string"},"name":{"type":"string"},"enabled_by_default":{"type":"boolean","default":true}},"required":["id","name"],"additionalProperties":false}},"widgets":\(widgetsSchemaJSON),"layout":\(layoutSchemaJSON)},"required":["def_id"],"additionalProperties":false}
                """,
            isObserve: false,
            requiresSession: false
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            await withResolvedCustomInstrumentDef(invocation.args, engine: engine) { engine, _, defConst in
                var def = defConst
                if let name = invocation.args["name"] as? String, !name.isEmpty {
                    def.name = name
                }
                if let iconID = invocation.args["icon"] as? String {
                    def.icon = parseIconArg(iconID)
                }
                if invocation.args["compatibility"] != nil {
                    def.compatibility = parseCompatibilityArg(invocation.args["compatibility"])
                }
                if let dependencies = invocation.args["dependencies"] as? [String: String] {
                    def.dependencies = dependencies
                }
                if invocation.args["settings"] != nil {
                    def.settings = parseSettingsArg(invocation.args["settings"])
                }
                if invocation.args["widgets"] != nil {
                    def.widgets = parseWidgetsArg(invocation.args["widgets"])
                    if let problem = widgetProblem(in: def.widgets) {
                        return errorResult(problem, code: .invalidInput)
                    }
                }
                do throws(InstrumentWidget.Problem) {
                    if invocation.args["layout"] != nil {
                        def.layout = try parseLayoutArg(invocation.args["layout"], placing: def.widgets)
                    } else if let problem = def.layout?.problem(placing: def.widgets, keys: .snakeCase, widgetsName: "widgets", layoutName: "layout") {
                        throw problem
                    }
                } catch {
                    return errorResult(layoutProblemText(error), code: .invalidInput)
                }
                engine.updateCustomInstrument(def)
                await engine.awaitCustomInstrumentReload(defID: def.id)
                return customInstrumentEditResult(
                    engine: engine,
                    defID: def.id,
                    summaryPrefix: "Updated custom instrument \(def.name)",
                    extraFields: ["name": def.name]
                )
            }
        }
    }

    private static func registerLinkInstrumentFolder(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "link_instrument_folder",
            description: "Bring an instrument that lives in a folder on disk into the project as a custom instrument, and remember the folder so the instrument can be reloaded after its files change. The folder holds a package.json beside its sources: `main` names the TypeScript entrypoint, `dependencies` the npm packages it imports, and an optional `luma` object carries `icon`, `compatibility`, `settings`, `widgets` and the store listing `store`, and nothing else: a key in it Luma does not know is refused, naming it. To share code between several instruments in one repository, give `luma.root`, a relative path to a folder above this one: files under it that the sources import by relative path are taken in too, and paths are then relative to that root. Hidden files and node_modules are left out. Returns `def_id` and the `id` to pass to attach_instrument; linking a folder this project already linked returns that instrument. `displayName` is the name shown, falling back to `name`. From then on the folder follows the project: edits made through the custom instrument tools are written to it, as long as its files have not been changed on disk in the meantime. Luma also keeps the instrument's typings in `luma.d.ts` there, for an editor to pick up.",
            inputSchemaJSON: """
                {"type":"object","properties":{"path":{"type":"string","description":"Absolute path of the folder"}},"required":["path"],"additionalProperties":false}
                """,
            isObserve: false,
            requiresSession: false
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            guard let engine else { return errorResult("engine unavailable", code: .unavailable) }
            guard let path = invocation.args["path"] as? String, !path.isEmpty else {
                return errorResult("missing path", code: .invalidInput)
            }
            do {
                let def = try engine.linkInstrumentFolder(at: URL(fileURLWithPath: path, isDirectory: true))
                let payload: [String: Any] = [
                    "def_id": def.id.uuidString,
                    "id": engine.customInstruments.descriptor(for: def).id,
                    "name": def.name,
                    "entrypoint": def.entrypoint,
                    "linked_folder": path,
                ]
                return makeResult(jsonObject: payload, summary: "Linked \(def.name)")
            } catch {
                return errorResult(error.localizedDescription, code: .invalidInput)
            }
        }
    }

    private static func registerReloadCustomInstrumentFromFolder(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "reload_custom_instrument_from_folder",
            description: "Re-read a linked custom instrument from its folder on disk — package.json and every source file — replacing what the project holds, then recompile its running instances. Call this after editing the files. Compile errors come back under `apply.errors`. Running instances are disposed and created again, so state they held in memory is lost. When `folder_state` is `diverged`, this discards the edits made to the project's copy.",
            inputSchemaJSON: """
                {"type":"object","properties":{"def_id":{"type":"string"}},"required":["def_id"],"additionalProperties":false}
                """,
            isObserve: false,
            requiresSession: false
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            await withResolvedCustomInstrumentDef(invocation.args, engine: engine) { engine, defID, def in
                do {
                    try engine.reloadCustomInstrumentFromFolder(defID: defID)
                } catch {
                    return errorResult(error.localizedDescription, code: .invalidInput)
                }
                await engine.awaitCustomInstrumentReload(defID: defID)
                return customInstrumentEditResult(
                    engine: engine,
                    defID: defID,
                    summaryPrefix: "Reloaded \(def.name) from its folder"
                )
            }
        }
    }

    private static func registerListCustomInstrumentFiles(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "list_custom_instrument_files",
            description: "List the file paths inside a custom instrument's source tree. Contents are not included; call read_custom_instrument_file for each path you need.",
            inputSchemaJSON: """
                {"type":"object","properties":{"def_id":{"type":"string"}},"required":["def_id"],"additionalProperties":false}
                """,
            isObserve: true,
            requiresSession: false
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            await withResolvedCustomInstrumentDef(invocation.args, engine: engine) { engine, defID, def in
                let paths = engine.customInstruments.files(forDefID: defID).map(\.path).sorted()
                return makeResult(
                    jsonObject: ["def_id": defID.uuidString, "entrypoint": def.entrypoint, "paths": paths],
                    summary: "\(paths.count) file\(paths.count == 1 ? "" : "s") in \(def.name)"
                )
            }
        }
    }

    private static func registerReadCustomInstrumentFile(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "read_custom_instrument_file",
            description: "Read one file's TypeScript source from a custom instrument. The `content` field is line-numbered (1-based, `<lineno>\\t<text>\\n`) so you can target edit_custom_instrument_file precisely; strip the prefix before reusing the text elsewhere. `line_count` is also returned.",
            inputSchemaJSON: """
                {"type":"object","properties":{"def_id":{"type":"string"},"path":{"type":"string"}},"required":["def_id","path"],"additionalProperties":false}
                """,
            isObserve: true,
            requiresSession: false
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            await withResolvedCustomInstrumentFile(invocation.args, engine: engine) { _, defID, _, file in
                makeResult(
                    jsonObject: [
                        "def_id": defID.uuidString,
                        "path": file.path,
                        "content": numberedContent(file.content),
                        "line_count": lineCount(of: file.content),
                    ],
                    summary: "Read \(file.path)"
                )
            }
        }
    }

    private static func registerWriteCustomInstrumentFile(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "write_custom_instrument_file",
            description: "Create or replace the contents of one file in a custom instrument. Path is relative inside the instrument's source tree (subdirectories allowed). Use this to split an instrument across multiple files by concept (e.g. symbols.ts, decoder.ts); imports between them must use a `.js` extension even though the on-disk file is `.ts` (e.g. `import { resolveSymbol } from \"./symbols.js\"`) — standard NodeNext/ESM convention enforced by the bundler. Files ending in `.hexpat` are patterns: import them as-is (e.g. `import { parse } from \"./header.hexpat\"`) to get a typed `parse(address, size?)` for the pattern's root placement; `.pat` files are pattern libraries other patterns import. Running instances are recompiled.",
            inputSchemaJSON: """
                {"type":"object","properties":{"def_id":{"type":"string"},"path":{"type":"string"},"content":{"type":"string"}},"required":["def_id","path","content"],"additionalProperties":false}
                """,
            isObserve: false,
            requiresSession: false,
            codePreview: CodePreviewArg(field: "content", language: .fridaTypeScript)
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            await withResolvedCustomInstrumentDef(invocation.args, engine: engine) { engine, defID, _ in
                guard let path = invocation.args["path"] as? String, !path.isEmpty else {
                    return errorResult("missing path", code: .invalidInput)
                }
                guard let content = invocation.args["content"] as? String else {
                    return errorResult("missing content", code: .invalidInput)
                }
                do {
                    let writtenPath = try engine.writeCustomInstrumentFile(defID: defID, path: path, content: content, by: .mission)
                    await engine.awaitCustomInstrumentReload(defID: defID)
                    return customInstrumentEditResult(
                        engine: engine,
                        defID: defID,
                        summaryPrefix: "Wrote \(writtenPath)",
                        extraFields: ["path": writtenPath]
                    )
                } catch {
                    return errorResult(error.localizedDescription, code: .invalidInput)
                }
            }
        }
    }

    private static func registerEditCustomInstrumentFile(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "edit_custom_instrument_file",
            description: """
                Replace a contiguous range of lines in one file of a custom instrument. Lines are 1-based and inclusive; \
                `start_line` is the first line replaced and `end_line` is the last. To insert without replacing, pass \
                `end_line = start_line - 1` (inserts before `start_line`); to append, use `start_line = line_count + 1, \
                end_line = line_count`. `new_content` may span multiple lines and does not need a trailing newline. Prefer \
                this over write_custom_instrument_file for targeted edits to large files. Running instances are recompiled.
                """,
            inputSchemaJSON: """
                {"type":"object","properties":{"def_id":{"type":"string"},"path":{"type":"string"},"start_line":{"type":"integer","minimum":1},"end_line":{"type":"integer","minimum":0},"new_content":{"type":"string"}},"required":["def_id","path","start_line","end_line","new_content"],"additionalProperties":false}
                """,
            isObserve: false,
            requiresSession: false,
            codePreview: CodePreviewArg(field: "new_content", language: .fridaTypeScript)
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            await withResolvedCustomInstrumentFile(invocation.args, engine: engine) { engine, defID, _, file in
                guard let startLine = invocation.args["start_line"] as? Int else {
                    return errorResult("missing or invalid start_line", code: .invalidInput)
                }
                guard let endLine = invocation.args["end_line"] as? Int else {
                    return errorResult("missing or invalid end_line", code: .invalidInput)
                }
                guard let newContent = invocation.args["new_content"] as? String else {
                    return errorResult("missing new_content", code: .invalidInput)
                }
                let updated: String
                switch spliceLines(in: file.content, startLine: startLine, endLine: endLine, replacement: newContent) {
                case .success(let result):
                    updated = result
                case .failure(let message):
                    return errorResult(message, code: .invalidInput)
                }
                do {
                    let writtenPath = try engine.writeCustomInstrumentFile(defID: defID, path: file.path, content: updated, by: .mission)
                    await engine.awaitCustomInstrumentReload(defID: defID)
                    return customInstrumentEditResult(
                        engine: engine,
                        defID: defID,
                        summaryPrefix: "Edited \(writtenPath) lines \(startLine)–\(endLine)",
                        extraFields: ["path": writtenPath, "line_count": lineCount(of: updated)]
                    )
                } catch {
                    return errorResult(error.localizedDescription, code: .invalidInput)
                }
            }
        }
    }

    private static func registerDeleteCustomInstrumentFile(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "delete_custom_instrument_file",
            description: "Delete one file from a custom instrument. Refuses to delete the entrypoint — call set_custom_instrument_entrypoint first to point at a different file.",
            inputSchemaJSON: """
                {"type":"object","properties":{"def_id":{"type":"string"},"path":{"type":"string"}},"required":["def_id","path"],"additionalProperties":false}
                """,
            isObserve: false,
            requiresSession: false
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            await withResolvedCustomInstrumentFile(invocation.args, engine: engine) { engine, defID, def, file in
                if def.entrypoint == file.path {
                    return errorResult("cannot delete entrypoint '\(file.path)' — re-point with set_custom_instrument_entrypoint first", code: .invalidInput)
                }
                do {
                    try engine.deleteCustomInstrumentFile(defID: defID, path: file.path, by: .mission)
                    await engine.awaitCustomInstrumentReload(defID: defID)
                    return customInstrumentEditResult(
                        engine: engine,
                        defID: defID,
                        summaryPrefix: "Deleted \(file.path)",
                        extraFields: ["path": file.path]
                    )
                } catch {
                    return errorResult(error.localizedDescription, code: .invalidInput)
                }
            }
        }
    }

    private static func registerRenameCustomInstrumentFile(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "rename_custom_instrument_file",
            description: "Rename a file inside a custom instrument. If the renamed file was the entrypoint, the entrypoint is updated automatically.",
            inputSchemaJSON: """
                {"type":"object","properties":{"def_id":{"type":"string"},"from":{"type":"string"},"to":{"type":"string"}},"required":["def_id","from","to"],"additionalProperties":false}
                """,
            isObserve: false,
            requiresSession: false
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            await withResolvedCustomInstrumentDef(invocation.args, engine: engine) { engine, defID, _ in
                guard let from = invocation.args["from"] as? String, !from.isEmpty,
                    let to = invocation.args["to"] as? String, !to.isEmpty
                else {
                    return errorResult("missing from/to", code: .invalidInput)
                }
                guard engine.customInstruments.file(defID: defID, path: from) != nil else {
                    return errorResult("no file '\(from)'", code: .notFound)
                }
                do {
                    let renamedPath = try engine.renameCustomInstrumentFile(defID: defID, from: from, to: to, by: .mission)
                    await engine.awaitCustomInstrumentReload(defID: defID)
                    return customInstrumentEditResult(
                        engine: engine,
                        defID: defID,
                        summaryPrefix: "Renamed \(from) → \(renamedPath)",
                        extraFields: ["from": from, "to": renamedPath]
                    )
                } catch {
                    return errorResult(error.localizedDescription, code: .invalidInput)
                }
            }
        }
    }

    private static func registerSetCustomInstrumentEntrypoint(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "set_custom_instrument_entrypoint",
            description: "Mark which file is the entrypoint the agent loads first. The path must exist among the instrument's files.",
            inputSchemaJSON: """
                {"type":"object","properties":{"def_id":{"type":"string"},"path":{"type":"string"}},"required":["def_id","path"],"additionalProperties":false}
                """,
            isObserve: false,
            requiresSession: false
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            await withResolvedCustomInstrumentFile(invocation.args, engine: engine) { engine, defID, _, file in
                do {
                    let entrypoint = try engine.setCustomInstrumentEntrypoint(defID: defID, path: file.path)
                    await engine.awaitCustomInstrumentReload(defID: defID)
                    return customInstrumentEditResult(
                        engine: engine,
                        defID: defID,
                        summaryPrefix: "Entrypoint set to \(entrypoint)",
                        extraFields: ["entrypoint": entrypoint]
                    )
                } catch {
                    return errorResult(error.localizedDescription, code: .invalidInput)
                }
            }
        }
    }

    private static func customInstrumentEditResult(
        engine: Engine,
        defID: UUID,
        summaryPrefix: String,
        extraFields: [String: Any] = [:]
    ) -> ActionResult {
        var payload: [String: Any] = ["def_id": defID.uuidString]
        for (k, v) in extraFields { payload[k] = v }
        let apply = customInstrumentApplyJSON(engine: engine, defID: defID)
        payload["apply"] = apply
        return makeResult(jsonObject: payload, summary: summaryPrefix + customInstrumentSummarySuffix(apply))
    }

    private static func customInstrumentApplyJSON(engine: Engine, defID: UUID) -> [String: Any] {
        let key = defID.uuidString
        var appliedSessions: [[String: Any]] = []
        var errors: [[String: Any]] = []
        var detachedSessions: [String] = []
        for (sessionID, instances) in engine.instrumentsBySession {
            for inst in instances where inst.kind == .custom && inst.sourceIdentifier == key {
                guard let node = engine.node(forSessionID: sessionID),
                    let ref = node.instruments.first(where: { $0.id == inst.id })
                else {
                    detachedSessions.append(sessionID.uuidString)
                    continue
                }
                if let status = ref.status {
                    errors.append([
                        "session_id": sessionID.uuidString,
                        "instance_id": inst.id.uuidString,
                        "error": status.toWireJSON(),
                    ])
                } else if ref.attachment == .attached {
                    appliedSessions.append([
                        "session_id": sessionID.uuidString,
                        "instance_id": inst.id.uuidString,
                    ])
                } else {
                    detachedSessions.append(sessionID.uuidString)
                }
            }
        }
        var out: [String: Any] = ["applied_sessions": appliedSessions]
        if !errors.isEmpty { out["errors"] = errors }
        if !detachedSessions.isEmpty { out["detached_sessions"] = detachedSessions }
        return out
    }

    private static func customInstrumentSummarySuffix(_ apply: [String: Any]) -> String {
        if let errors = apply["errors"] as? [[String: Any]], let first = errors.first,
            let status = first["error"] as? [String: Any], let msg = status["message"] as? String
        {
            let n = errors.count
            return " — error on \(n) session\(n == 1 ? "" : "s"): \(msg.prefix(80))"
        }
        let appliedCount = (apply["applied_sessions"] as? [[String: Any]])?.count ?? 0
        if appliedCount > 0 {
            return " — applied on \(appliedCount) session\(appliedCount == 1 ? "" : "s")"
        }
        return ""
    }

    private static func registerDeleteCustomInstrument(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "delete_custom_instrument",
            description: "Delete a custom instrument definition. Any sessions where it's currently attached have the instance removed automatically.",
            inputSchemaJSON: """
                {"type":"object","properties":{"def_id":{"type":"string"}},"required":["def_id"],"additionalProperties":false}
                """,
            isObserve: false,
            requiresSession: false
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            guard let engine else { return errorResult("engine unavailable", code: .unavailable) }
            guard let defID = (invocation.args["def_id"] as? String).flatMap(UUID.init(uuidString:)) else {
                return errorResult("missing or invalid def_id", code: .invalidInput)
            }
            guard engine.customInstruments.def(withId: defID) != nil else {
                return errorResult("no custom instrument with id \(defID)", code: .notFound)
            }
            await engine.deleteCustomInstrument(defID)
            return makeResult(jsonObject: ["def_id": defID.uuidString, "removed": true], summary: "Deleted custom instrument \(defID)")
        }
    }

    private static func registerAttachInstrument(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "attach_instrument",
            description: "Attach an instrument (tracer or custom instrument) to a session. Pass the `id` returned by list_instruments. An instrument can only be attached once per session; calling again returns the existing instance with `already_attached: true`.",
            inputSchemaJSON: """
                {"type":"object","properties":{"session_id":{"type":"string"},"id":{"type":"string","description":"Descriptor id from list_instruments"}},"required":["session_id","id"],"additionalProperties":false}
                """,
            isObserve: false,
            requiresSession: true
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            guard let engine, let sessionID = parseSessionID(invocation.args) else {
                return errorResult("missing or invalid session_id", code: .invalidInput)
            }
            guard let descriptorID = invocation.args["id"] as? String, !descriptorID.isEmpty else {
                return errorResult("missing id", code: .invalidInput)
            }
            guard let descriptor = engine.descriptor(withID: descriptorID) else {
                return errorResult("no instrument with id '\(descriptorID)'", code: .notFound)
            }
            guard descriptor.kind != .codeShare else {
                return errorResult("codeshare snippets are attached via their own flow, not via this tool", code: .invalidInput)
            }
            if let existing = engine.instrumentsBySession[sessionID]?.first(where: {
                $0.kind == descriptor.kind && $0.sourceIdentifier == descriptor.sourceIdentifier
            }) {
                let payload: [String: Any] = [
                    "instrument_id": existing.id.uuidString,
                    "id": descriptor.id,
                    "kind": descriptor.kind.rawValue,
                    "session_id": sessionID.uuidString,
                    "already_attached": true,
                ]
                return makeResult(jsonObject: payload, summary: "\(descriptor.displayName) already attached to session")
            }
            guard let instance = await engine.addInstrument(
                kind: descriptor.kind,
                sourceIdentifier: descriptor.sourceIdentifier,
                configJSON: descriptor.makeInitialConfigJSON(),
                sessionID: sessionID
            ) else {
                return errorResult("could not attach \(descriptor.displayName) to session", code: .unavailable)
            }
            let payload: [String: Any] = [
                "instrument_id": instance.id.uuidString,
                "id": descriptor.id,
                "kind": descriptor.kind.rawValue,
                "session_id": sessionID.uuidString,
            ]
            return makeResult(jsonObject: payload, summary: "Attached \(descriptor.displayName) to session")
        }
    }

    private static func registerReadTracerHandlerTemplate(in catalog: ToolCatalog) {
        let spec = ActionSpec(
            name: "read_tracer_handler_template",
            description: "Return the canonical defineHandler() skeleton for a tracer hook. 'kind' is one of: instruction, native, objc, swift, java. Use this when authoring code for install_tracer_hook or update_tracer_hook.",
            inputSchemaJSON: """
                {"type":"object","properties":{"kind":{"type":"string","enum":["instruction","native","objc","swift","java"]}},"required":["kind"],"additionalProperties":false}
                """,
            isObserve: true,
            requiresSession: false
        )
        catalog.register(spec: spec) { invocation in
            guard let kind = invocation.args["kind"] as? String else {
                return errorResult("missing kind", code: .invalidInput)
            }
            guard let template = tracerHandlerTemplate(kind: kind) else {
                return errorResult("unknown kind '\(kind)'", code: .invalidInput)
            }
            return makeResult(jsonObject: ["kind": kind, "template": template], summary: "\(kind) tracer handler template")
        }
    }

    private static func registerReadCustomInstrumentTemplate(in catalog: ToolCatalog) {
        let spec = ActionSpec(
            name: "read_custom_instrument_template",
            description: "Return the canonical TypeScript skeleton for a custom instrument: how create(ctx, config) is called, how to emit events via ctx.emit, how settings are typed, and how dispose() should undo every side effect.",
            inputSchemaJSON: """
                {"type":"object","properties":{},"additionalProperties":false}
                """,
            isObserve: true,
            requiresSession: false
        )
        catalog.register(spec: spec) { _ in
            return makeResult(
                jsonObject: ["template": CustomInstrumentDef.defaultEntrypointSource],
                summary: "Custom instrument source template"
            )
        }
    }

    private static func registerReadCustomInstrumentTypings(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "read_custom_instrument_typings",
            description: "Return the TypeScript ambient declarations the editor injects when authoring this custom instrument's source: the shared CustomInstrument* surface plus the def-scoped CustomInstrumentSettingMap and CustomInstrumentWidgetMap that narrow `config.settings.<id>`, `ctx.widget(<id>)`, and the `onAction` parameter to the exact ids/series/actions you declared. Use this to write source that compiles against the same types the editor enforces.",
            inputSchemaJSON: """
                {"type":"object","properties":{"def_id":{"type":"string"}},"required":["def_id"],"additionalProperties":false}
                """,
            isObserve: true,
            requiresSession: false
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            guard let engine else { return errorResult("engine unavailable", code: .unavailable) }
            guard let defID = (invocation.args["def_id"] as? String).flatMap(UUID.init(uuidString:)) else {
                return errorResult("missing or invalid def_id", code: .invalidInput)
            }
            guard let def = engine.customInstruments.def(withId: defID) else {
                return errorResult("no custom instrument with id \(defID)", code: .notFound)
            }
            let scoped = CustomInstrumentTypings.defScopedDeclarations(for: def)
            let payload: [String: Any] = [
                "ambient": CustomInstrumentTypings.ambientDeclarations,
                "scoped": scoped,
            ]
            return makeResult(jsonObject: payload, summary: "Typings for \(def.name)")
        }
    }

    private static func registerLookupFridaAPI(in catalog: ToolCatalog) {
        let spec = ActionSpec(
            name: "lookup_frida_api",
            description: "Search Frida's GumJS TypeScript declarations. Returns matching declarations with their doc comments. Use this when the LLM training data may be stale (Frida 17 reorganized the Module API; symbols like findGlobalExportByName replaced the older findExportByName). Pass a function or class name as 'query' (case-insensitive substring match).",
            inputSchemaJSON: """
                {"type":"object","properties":{"query":{"type":"string"},"max_matches":{"type":"integer","minimum":1,"maximum":40,"default":12}},"required":["query"],"additionalProperties":false}
                """,
            isObserve: true,
            requiresSession: false
        )
        catalog.register(spec: spec) { invocation in
            guard let query = (invocation.args["query"] as? String)?.trimmingCharacters(in: .whitespaces), !query.isEmpty else {
                return errorResult("missing query", code: .invalidInput)
            }
            let fridaGumSource = TypeScriptTypings.fridaGum.map(\.content).joined(separator: "\n")
            let cap = (invocation.args["max_matches"] as? Int) ?? 12
            let matches = searchFridaDeclarations(in: fridaGumSource, query: query, limit: cap)
            let payload: [String: Any] = [
                "query": query,
                "match_count": matches.count,
                "matches": matches,
            ]
            return makeResult(
                jsonObject: payload,
                summary: matches.isEmpty ? "No declarations matched '\(query)'" : "\(matches.count) declaration\(matches.count == 1 ? "" : "s") matched '\(query)'"
            )
        }
    }

    private static func tracerHandlerTemplate(kind: String) -> String? {
        switch kind {
        case "instruction":
            return defaultTracerCode(kind: .instruction, anchor: .absolute(0), displayName: "myTarget")
        case "native":
            return defaultTracerCode(kind: .function, anchor: .absolute(0), displayName: "myTarget")
        case "objc":
            return defaultTracerCode(kind: .function, anchor: .objcMethod(selector: "-[MyClass doThing:]"), displayName: "-[MyClass doThing:]")
        case "swift":
            return defaultTracerCode(kind: .function, anchor: .swiftFunc(module: "MyModule", function: "MyType.doThing()"), displayName: "MyModule.MyType.doThing()")
        case "java":
            return defaultTracerCode(kind: .function, anchor: .javaMethod(className: "com.example.MyClass", methodName: "doThing"), displayName: "com.example.MyClass.doThing")
        default:
            return nil
        }
    }

    private static func searchFridaDeclarations(in source: String, query: String, limit: Int) -> [[String: String]] {
        let blocks = fridaDeclarationBlocks(from: source)
        let needle = query.lowercased()
        var matches: [[String: String]] = []
        for block in blocks {
            if block.declaration.lowercased().contains(needle) {
                matches.append([
                    "declaration": block.declaration,
                    "doc": block.doc,
                ])
                if matches.count >= limit { break }
            }
        }
        return matches
    }

    private struct FridaBlock {
        var doc: String
        var declaration: String
    }

    private static func fridaDeclarationBlocks(from source: String) -> [FridaBlock] {
        var blocks: [FridaBlock] = []
        var docLines: [String] = []
        var inDoc = false
        for raw in source.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(raw)
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if inDoc {
                docLines.append(line)
                if trimmed.hasSuffix("*/") { inDoc = false }
                continue
            }
            if trimmed.hasPrefix("/**") {
                docLines = [line]
                if trimmed.hasSuffix("*/") {
                    inDoc = false
                } else {
                    inDoc = true
                }
                continue
            }
            if trimmed.isEmpty || trimmed.hasPrefix("//") {
                docLines = []
                continue
            }
            blocks.append(FridaBlock(doc: docLines.joined(separator: "\n"), declaration: line))
            docLines = []
        }
        return blocks
    }

    private static func registerListPackages(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "list_packages",
            description: "List npm packages installed in the project's compiler workspace. These are available to all sessions, custom instruments, and tracer hooks. Common ones: frida-java-bridge (Android Java tracing), frida-objc-bridge.",
            inputSchemaJSON: """
                {"type":"object","properties":{},"additionalProperties":false}
                """,
            isObserve: true,
            requiresSession: false
        )
        catalog.register(spec: spec) { [weak engine] _ in
            guard let engine else { return errorResult("engine unavailable", code: .unavailable) }
            let array: [[String: Any]] = engine.installedPackages.map { pkg in
                var entry: [String: Any] = [
                    "name": pkg.name,
                    "version": pkg.version,
                ]
                if let alias = pkg.globalAlias, !alias.isEmpty {
                    entry["global_alias"] = alias
                }
                return entry
            }
            return makeResult(jsonObject: array, summary: "\(array.count) installed package\(array.count == 1 ? "" : "s")")
        }
    }

    private static func registerInstallPackage(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "install_package",
            description: "Install an npm package into the project's compiler workspace. Use this to enable runtime bridges (e.g. frida-java-bridge for Java tracing). Requires user approval.",
            inputSchemaJSON: """
                {"type":"object","properties":{"name":{"type":"string"},"version":{"type":"string","description":"npm semver range (e.g. ^7.0.0). Omit for latest."},"global_alias":{"type":"string","description":"Optional global identifier the package should expose at runtime (e.g. 'Java' for frida-java-bridge)."}},"required":["name"],"additionalProperties":false}
                """,
            isObserve: false,
            requiresSession: false
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            guard let engine else { return errorResult("engine unavailable", code: .unavailable) }
            guard let name = invocation.args["name"] as? String, !name.isEmpty else {
                return errorResult("missing name", code: .invalidInput)
            }
            let version = invocation.args["version"] as? String
            let globalAlias = invocation.args["global_alias"] as? String
            do {
                let pkg = try await engine.installPackage(name: name, versionSpec: version, globalAlias: globalAlias)
                let payload: [String: Any] = [
                    "name": pkg.name,
                    "version": pkg.version,
                ]
                return makeResult(jsonObject: payload, summary: "Installed \(pkg.name)@\(pkg.version)")
            } catch {
                return errorResult("install failed: \(error.localizedDescription)")
            }
        }
    }

    private static func registerRemovePackage(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "remove_package",
            description: "Remove a previously installed npm package from the project's compiler workspace. Requires user approval.",
            inputSchemaJSON: """
                {"type":"object","properties":{"name":{"type":"string"}},"required":["name"],"additionalProperties":false}
                """,
            isObserve: false,
            requiresSession: false
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            guard let engine else { return errorResult("engine unavailable", code: .unavailable) }
            guard let name = invocation.args["name"] as? String, !name.isEmpty else {
                return errorResult("missing name", code: .invalidInput)
            }
            guard let pkg = engine.installedPackages.first(where: { $0.name == name }) else {
                return errorResult("no installed package named '\(name)'", code: .notFound)
            }
            do {
                try await engine.removePackage(pkg)
                return makeResult(jsonObject: ["name": name, "removed": true], summary: "Removed \(name)")
            } catch {
                return errorResult("remove failed: \(error.localizedDescription)")
            }
        }
    }

    private static func registerReadTraceSetup(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "read_trace_setup",
            description: "Read the tracer's trace setup, which every trace the tracer starts is recorded under, thread traces and hooks' per-call traces alike. 'scope' says what code is traced: 'selection' is everything, include (only code in 'targets') or exclude (all code except 'targets'); a target is {\"module\": name} or {\"range\": {\"start\", \"size\"}}; execution' says how code out of scope runs, followed or native. Change it with set_trace_scope. 'registers' is all or syscalls: whether traces record every register value traced code writes, or only what syscalls are made with and return, plus the stack pointer at calls and returns. Change it with set_trace_registers. 'syscall_arguments' is off or sampled: whether the paths, sysctl MIBs and sysctl names that syscalls are given are read as traced code makes them; syscalls are named either way. Change it with set_trace_syscall_arguments. 'thread_buffer' is the ring buffer every thread trace is drained from ({buffer_size, overrun}), as start_thread_trace takes it; change it with set_trace_thread_buffer. 'thread_coverage' says which threads the tracer traces by itself: chosen (only those a trace is started on), new-threads (every thread that starts, each armed on the thread-creation path before it runs, so a thread that detects and acts in its first instants is caught), or all-threads (those too, and every thread the process has when the tracer loads, which on a spawn is the main thread before it runs). Change it with set_trace_thread_coverage. 'traces_from_module_load' is the name of a module the tracer starts a thread trace from the moment it loads (armed before its initializers run, on the thread it loads on), or absent for none. Change it with set_trace_from_module_load. 'register_samples' are the registers recorded at an instruction, as add_trace_register_sample takes them, each with its sample_id. 'samples' are the memory samples taken as traced code runs, as add_trace_sample takes them, each with its sample_id. 'patches' are the instruction patches applied as traced code runs, as add_trace_patch takes them, each with its patch_id.",
            inputSchemaJSON: """
                {"type":"object","properties":{"session_id":{"type":"string"}},"required":["session_id"],"additionalProperties":false}
                """,
            isObserve: true,
            requiresSession: true
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            guard let engine, let sessionID = parseSessionID(invocation.args) else {
                return errorResult("missing or invalid session_id", code: .invalidInput)
            }
            let setup = engine.traceSetup(sessionID: sessionID)
            return makeResult(
                jsonObject: [
                    "scope": scopeToolJSON(setup.scope),
                    "registers": setup.registers.rawValue,
                    "syscall_arguments": setup.syscallArguments.rawValue,
                    "thread_buffer": ["buffer_size": setup.threadBuffer.size, "overrun": setup.threadBuffer.overrun.rawValue],
                    "thread_coverage": setup.threadCoverage.rawValue,
                    "traces_from_module_load": setup.tracesFromModuleLoad as Any,
                    "register_samples": setup.registerSamples.map(registerSampleToolJSON),
                    "samples": setup.samples.map(sampleToolJSON),
                    "patches": setup.patches.map(patchToolJSON),
                ],
                summary:
                    "Scope: \(setup.scope.summary ?? "everything"), registers \(setup.registers.rawValue), syscall arguments \(setup.syscallArguments.rawValue), "
                    + "threads \(setup.threadCoverage.rawValue), "
                    + "\(setup.samples.count) samples, \(setup.patches.count) patches")
        }
    }

    private static func registerSetTraceScope(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "set_trace_scope",
            description: "Choose what code the tracer's traces record, thread traces and hooks' per-call traces alike. A trace keeps the scope it started with, so this applies to traces started from now on. 'selection': everything (the default), include (only code in 'targets') or exclude (all code except 'targets'). A target is {\"module\": name}, or {\"range\": {\"start\": address, \"size\": bytes}} with start a hex address, anchored to the module it falls in, or module+0xoffset. A module that is not loaded when a trace starts is left out of that trace's scope, and a trace whose include scope then holds nothing fails to start. 'execution' says how code out of scope runs: followed (the default) runs it under Stalker unrecorded, so the callbacks it makes into code in scope are traced, each its own call; native runs it at full speed, and the callbacks it makes run natively too, unrecorded. Either way a call into code out of scope shows up as a call whose callee was not followed. Omitting 'targets' or 'execution' keeps the current ones.",
            inputSchemaJSON: """
                {"type":"object","properties":{"session_id":{"type":"string"},"selection":{"type":"string","enum":["everything","include","exclude"]},"targets":{"type":"array","items":{"type":"object","properties":{"module":{"type":"string"},"range":{"type":"object","properties":{"start":{"type":"string","description":"Hex address (0x...) or module+0xoffset"},"size":{"type":"integer","minimum":1}},"required":["start","size"],"additionalProperties":false}},"additionalProperties":false}},"execution":{"type":"string","enum":["followed","native"]}},"required":["session_id","selection"],"additionalProperties":false}
                """,
            isObserve: false,
            requiresSession: true
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            guard let engine, let sessionID = parseSessionID(invocation.args) else {
                return errorResult("missing or invalid session_id", code: .invalidInput)
            }
            guard let selection = (invocation.args["selection"] as? String).flatMap(TraceScopeSelection.init(rawValue:)) else {
                return errorResult("selection is one of everything, include, exclude", code: .invalidInput)
            }
            var setup = engine.traceSetup(sessionID: sessionID)
            setup.scope.selection = selection
            if let targets = invocation.args["targets"] {
                guard let parsed = scopeTargets(targets, modules: engine.modulesSnapshot(forSessionID: sessionID)) else {
                    return errorResult(
                        "a target is {\"module\": name} or {\"range\": {\"start\": address, \"size\": bytes}}, with start a hex address or module+0xoffset",
                        code: .invalidInput)
                }
                setup.scope.targets = parsed
            }
            if let execution = invocation.args["execution"] as? String {
                guard let parsed = TraceScopeExecution(rawValue: execution) else {
                    return errorResult("execution is followed or native", code: .invalidInput)
                }
                setup.scope.execution = parsed
            }
            await engine.setTraceSetup(setup, sessionID: sessionID)
            return makeResult(jsonObject: ["scope": scopeToolJSON(setup.scope)], summary: "Scope: \(setup.scope.summary ?? "everything")")
        }
    }

    private static func registerSetTraceRegisters(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "set_trace_registers",
            description: "Choose which register values the tracer's traces record, thread traces and hooks' per-call traces alike: all records every value traced code writes; syscalls records only what syscalls are made with and return, which makes traces several times smaller, while samples, patches and syscalls (named, with their arguments and results) are recorded as before. Such a trace has no register state to read, and its calls are followed without the stack pointer. A trace keeps what it started with, so this applies to traces started from now on.",
            inputSchemaJSON: """
                {"type":"object","properties":{"session_id":{"type":"string"},"registers":{"type":"string","enum":["all","syscalls"]}},"required":["session_id","registers"],"additionalProperties":false}
                """,
            isObserve: false,
            requiresSession: true
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            guard let engine, let sessionID = parseSessionID(invocation.args) else {
                return errorResult("missing or invalid session_id", code: .invalidInput)
            }
            guard let registers = (invocation.args["registers"] as? String).flatMap(TraceRegisterRecording.init(rawValue:)) else {
                return errorResult("registers is all or syscalls", code: .invalidInput)
            }
            var setup = engine.traceSetup(sessionID: sessionID)
            setup.registers = registers
            await engine.setTraceSetup(setup, sessionID: sessionID)
            return makeResult(jsonObject: ["registers": registers.rawValue], summary: "Registers \(registers.rawValue)")
        }
    }

    private static func registerSetTraceSyscallArguments(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "set_trace_syscall_arguments",
            description: "Choose whether the tracer's traces read the arguments syscalls are given, thread traces and hooks' per-call traces alike: sampled reads the paths, sysctl MIBs and sysctl names as traced code makes the syscalls, off reads nothing. Syscalls are named, with their return values, either way. Running traces take the change at once. Only for processes on Darwin or Linux, arm64 or x86_64.",
            inputSchemaJSON: """
                {"type":"object","properties":{"session_id":{"type":"string"},"syscall_arguments":{"type":"string","enum":["off","sampled"]}},"required":["session_id","syscall_arguments"],"additionalProperties":false}
                """,
            isObserve: false,
            requiresSession: true
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            guard let engine, let sessionID = parseSessionID(invocation.args) else {
                return errorResult("missing or invalid session_id", code: .invalidInput)
            }
            guard let syscallArguments = (invocation.args["syscall_arguments"] as? String).flatMap(TraceSyscallArguments.init(rawValue:))
            else {
                return errorResult("syscall_arguments is off or sampled", code: .invalidInput)
            }
            if syscallArguments == .sampled, engine.syscallTable(sessionID: sessionID) == nil {
                return errorResult(TraceSyscallArguments.unavailable, code: .invalidInput)
            }
            var setup = engine.traceSetup(sessionID: sessionID)
            setup.syscallArguments = syscallArguments
            await engine.setTraceSetup(setup, sessionID: sessionID)
            return makeResult(
                jsonObject: ["syscall_arguments": syscallArguments.rawValue], summary: "Syscall arguments \(syscallArguments.rawValue)")
        }
    }

    private static func registerSetTraceThreadCoverage(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "set_trace_thread_coverage",
            description: "Choose which threads the tracer traces by itself, each under the current scope, syscall-argument and sample/patch setup. 'chosen': only threads a trace is started on. 'new-threads': also every thread that starts from now on, armed on the thread-creation path before it runs its first instruction, which catches a thread that inspects the process and acts within its first instants -- too fast to attach to by listing threads and starting a trace, which the target can starve during launch. 'all-threads': also every thread the process has when the setting is applied, or when the tracer loads. Set it on a spawned session's tracer before spawning, with the spawn resuming by itself, to trace the process from its first instruction without pausing it: a launch watchdog counts the paused time too. The traces appear in list_sessions like any other; read them with summarize_trace and the trace readers. Threads already traced are left alone. Going back to 'chosen' stops the traces it started.",
            inputSchemaJSON: """
                {"type":"object","properties":{"session_id":{"type":"string"},"coverage":{"type":"string","enum":["chosen","new-threads","all-threads"]}},"required":["session_id","coverage"],"additionalProperties":false}
                """,
            isObserve: false,
            requiresSession: true
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            guard let engine, let sessionID = parseSessionID(invocation.args) else {
                return errorResult("missing or invalid session_id", code: .invalidInput)
            }
            guard let coverage = (invocation.args["coverage"] as? String).flatMap(TraceThreadCoverage.init(rawValue:)) else {
                return errorResult("coverage is chosen, new-threads or all-threads", code: .invalidInput)
            }
            var setup = engine.traceSetup(sessionID: sessionID)
            setup.threadCoverage = coverage
            await engine.setTraceSetup(setup, sessionID: sessionID)
            return makeResult(jsonObject: ["thread_coverage": coverage.rawValue], summary: "Tracing \(coverage.title.lowercased())")
        }
    }

    private static func registerSetTraceThreadBuffer(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "set_trace_thread_buffer",
            description: "Set the ring buffer that thread traces are drained from: those the tracer starts by itself (set_trace_thread_coverage, set_trace_from_module_load) and start_thread_trace's default. 'buffer_size' is its size in bytes. 'overrun' says what gives way when it fills faster than it is drained: drop_newest drops new records, keep_newest discards the oldest unread ones, keep_everything has the traced thread wait for the reader, so nothing is lost and the thread runs no faster than it is read. Traces that have recorded anything keep their buffer. Omit either to leave it as it is.",
            inputSchemaJSON: """
                {"type":"object","properties":{"session_id":{"type":"string"},"buffer_size":{"type":"integer","minimum":65536,"maximum":536870912},"overrun":{"type":"string","enum":["drop_newest","keep_newest","keep_everything"]}},"required":["session_id"],"additionalProperties":false}
                """,
            isObserve: false,
            requiresSession: true
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            guard let engine, let sessionID = parseSessionID(invocation.args) else {
                return errorResult("missing or invalid session_id", code: .invalidInput)
            }
            var setup = engine.traceSetup(sessionID: sessionID)
            if let size = invocation.args["buffer_size"] as? Int {
                setup.threadBuffer.size = size
            }
            if let overrun = invocation.args["overrun"] as? String {
                guard let overrun = TraceOverrun(rawValue: overrun) else {
                    return errorResult("overrun is drop_newest, keep_newest or keep_everything", code: .invalidInput)
                }
                setup.threadBuffer.overrun = overrun
            }
            await engine.setTraceSetup(setup, sessionID: sessionID)
            let buffer = setup.threadBuffer
            return makeResult(
                jsonObject: ["buffer_size": buffer.size, "overrun": buffer.overrun.rawValue],
                summary: "Thread buffer \(TraceBuffer.describe(size: buffer.size)), \(buffer.overrun.title.lowercased())")
        }
    }

    private static func registerSetTraceFromModuleLoad(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "set_trace_from_module_load",
            description: "Start a thread trace the moment a named module loads, armed on the module-load path before the module's initializers run, under the current scope, syscall-argument and sample/patch setup. It traces the thread the module loads on — the main thread, when the load is a launch-time dependency — so a module that inspects the process from a static initializer is caught, which no post-resume trace can reach: the target can starve the agent's RPC through the whole launch, yet a scope of only that module runs near full speed, so no launch watchdog fires. Pass the module's name (as list_modules gives it), or empty to turn it off. Combine with set_trace_scope include of the same module and native execution, and add_trace_patch, to observe and neutralize a module's launch-time checks. The trace appears in list_sessions like any other. A trace already running on the load thread is left alone; turning it off stops the following, and traces already started keep running until stopped.",
            inputSchemaJSON: """
                {"type":"object","properties":{"session_id":{"type":"string"},"module":{"type":"string","description":"Module name to arm on, or empty to turn off"}},"required":["session_id","module"],"additionalProperties":false}
                """,
            isObserve: false,
            requiresSession: true
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            guard let engine, let sessionID = parseSessionID(invocation.args) else {
                return errorResult("missing or invalid session_id", code: .invalidInput)
            }
            guard let module = invocation.args["module"] as? String else {
                return errorResult("module is a string", code: .invalidInput)
            }
            let trimmed = module.trimmingCharacters(in: .whitespacesAndNewlines)
            var setup = engine.traceSetup(sessionID: sessionID)
            setup.tracesFromModuleLoad = trimmed.isEmpty ? nil : trimmed
            await engine.setTraceSetup(setup, sessionID: sessionID)
            return makeResult(
                jsonObject: ["traces_from_module_load": setup.tracesFromModuleLoad as Any],
                summary: setup.tracesFromModuleLoad.map { "Tracing from load of \($0)" } ?? "Not tracing from module load")
        }
    }

    private static func scopeTargets(_ raw: Any, modules: [ProcessModule]) -> [TraceScopeTarget]? {
        guard let objects = raw as? [JSONObject] else { return nil }
        let targets = objects.compactMap { object -> TraceScopeTarget? in
            guard object.count == 1 else { return nil }
            if let name = object["module"] as? String {
                return .module(name: name)
            }
            guard let range = object["range"] as? JSONObject, let start = range["start"] as? String, let size = range["size"] as? Int else {
                return nil
            }
            return .range(startingAt: start, size: String(size), modules: modules)
        }
        return targets.count == objects.count ? targets : nil
    }

    private static func scopeToolJSON(_ scope: TraceScope) -> JSONObject {
        [
            "selection": scope.selection.rawValue,
            "targets": scope.targets.map { target -> JSONObject in
                switch target {
                case .module(let name): ["module": name]
                case .range(let start, let size): ["range": ["start": start.displayString, "size": Int(size)] as JSONObject]
                }
            },
            "execution": scope.execution.rawValue,
        ]
    }

    private static let sampleFieldsSchemaJSON = """
        "address":{"type":"string","description":"The instruction to sample before: a hex address (0x...), anchored to the module it falls in, or module+0xoffset"},"source":{"type":"string","description":"Where the memory is: a register, an offset from one, or a pointer read from there, e.g. x1, x1+0x8, [x1], [x1+0x8]"},"read":{"type":"string","enum":["bytes","c_string"]},"size":{"type":"integer","minimum":1,"maximum":4096,"description":"Bytes to read, or the longest C string"},"size_from":{"type":"object","properties":{"register":{"type":"string"},"scale":{"type":"integer","minimum":1,"default":1},"max":{"type":"integer","minimum":1,"maximum":4096}},"required":["register","max"],"additionalProperties":false,"description":"Read a length from a register instead: register × scale bytes, at most max"},"when":{"type":"array","maxItems":4,"items":{"type":"object","properties":{"register":{"type":"string"},"equals":{"type":"string","description":"Hex value (0x...)"}},"required":["register","equals"],"additionalProperties":false}},"label":{"type":"string"}
        """

    private static func registerAddTraceSample(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "add_trace_sample",
            description: "Add a memory sample to the tracer's trace setup: each time the instruction at 'address' is about to execute in a trace, the memory at 'source' is read and recorded with the trace. Read 'size' bytes or a C string of at most 'size' bytes (at most 4096), or take the length from a register with 'size_from'. 'when' samples only while every register condition holds (up to 4). Running traces pick the sample up at once and record hits from then on; traces started later include it too. A sample whose module is not loaded when a trace starts, or when it is added, is left out of that trace, and the event log says so. Returns the sample with its sample_id. Read hits with list_trace_sample_hits or read_trace_function_call.",
            inputSchemaJSON: """
                {"type":"object","properties":{"session_id":{"type":"string"},\(sampleFieldsSchemaJSON)},"required":["session_id","address","source"],"additionalProperties":false}
                """,
            isObserve: false,
            requiresSession: true
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            guard let engine, let sessionID = parseSessionID(invocation.args) else {
                return errorResult("missing or invalid session_id", code: .invalidInput)
            }
            let registers = engine.traceSampleRegisters(sessionID: sessionID)
            guard !registers.isEmpty else {
                return errorResult("samples need an arm64 or x86_64 process", code: .invalidInput)
            }
            var sample = TraceSample(address: .absolute(0), source: TraceSampleSource(register: registers[0]))
            let modules = engine.modulesSnapshot(forSessionID: sessionID)
            if let problem = applySampleFields(invocation.args, to: &sample, registers: registers, modules: modules) {
                return errorResult(problem, code: .invalidInput)
            }
            var setup = engine.traceSetup(sessionID: sessionID)
            setup.samples.append(sample)
            await engine.setTraceSetup(setup, sessionID: sessionID)
            return makeResult(jsonObject: sampleToolJSON(sample), summary: "Added sample \(sample.title)")
        }
    }

    private static func registerUpdateTraceSample(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "update_trace_sample",
            description: "Change a memory sample in the tracer's trace setup, by sample_id from read_trace_setup. Fields left out keep their values; 'size' and 'size_from' replace each other, and 'when' replaces all conditions. Running traces take the change at once, recording it as a new sample from then on.",
            inputSchemaJSON: """
                {"type":"object","properties":{"session_id":{"type":"string"},"sample_id":{"type":"string"},\(sampleFieldsSchemaJSON)},"required":["session_id","sample_id"],"additionalProperties":false}
                """,
            isObserve: false,
            requiresSession: true
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            guard let engine, let sessionID = parseSessionID(invocation.args) else {
                return errorResult("missing or invalid session_id", code: .invalidInput)
            }
            var setup = engine.traceSetup(sessionID: sessionID)
            guard let sampleID = (invocation.args["sample_id"] as? String).flatMap(UUID.init(uuidString:)),
                let position = setup.samples.firstIndex(where: { $0.id == sampleID })
            else {
                return errorResult("missing or unknown sample_id", code: .invalidInput)
            }
            let registers = engine.traceSampleRegisters(sessionID: sessionID)
            let modules = engine.modulesSnapshot(forSessionID: sessionID)
            if let problem = applySampleFields(invocation.args, to: &setup.samples[position], registers: registers, modules: modules) {
                return errorResult(problem, code: .invalidInput)
            }
            await engine.setTraceSetup(setup, sessionID: sessionID)
            let updated = setup.samples[position]
            return makeResult(jsonObject: sampleToolJSON(updated), summary: "Updated sample \(updated.title)")
        }
    }

    private static func registerRemoveTraceSample(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "remove_trace_sample",
            description: "Remove a memory sample from the tracer's trace setup, by sample_id. Running traces stop taking it at once; what they recorded so far stays.",
            inputSchemaJSON: """
                {"type":"object","properties":{"session_id":{"type":"string"},"sample_id":{"type":"string"}},"required":["session_id","sample_id"],"additionalProperties":false}
                """,
            isObserve: false,
            requiresSession: true
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            guard let engine, let sessionID = parseSessionID(invocation.args) else {
                return errorResult("missing or invalid session_id", code: .invalidInput)
            }
            var setup = engine.traceSetup(sessionID: sessionID)
            guard let sampleID = (invocation.args["sample_id"] as? String).flatMap(UUID.init(uuidString:)),
                let position = setup.samples.firstIndex(where: { $0.id == sampleID })
            else {
                return errorResult("missing or unknown sample_id", code: .invalidInput)
            }
            let removed = setup.samples.remove(at: position)
            await engine.setTraceSetup(setup, sessionID: sessionID)
            return makeResult(jsonObject: ["sample_id": removed.id.uuidString, "removed": true], summary: "Removed sample \(removed.title)")
        }
    }

    private static func registerAddTraceRegisterSample(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "add_trace_register_sample",
            description: "Add a register sample to the tracer's trace setup: each time the instruction at 'address' is about to execute in a trace, the values of 'registers' are recorded with the trace, also when the trace setup's 'registers' is syscalls. Running traces pick it up at once; traces started later include it too. Read the values with read_trace_register_state. Returns the sample with its sample_id.",
            inputSchemaJSON: """
                {"type":"object","properties":{"session_id":{"type":"string"},"address":{"type":"string","description":"The instruction to sample before: a hex address (0x...), anchored to the module it falls in, or module+0xoffset"},"registers":{"type":"array","minItems":1,"items":{"type":"string"}},"label":{"type":"string"}},"required":["session_id","address","registers"],"additionalProperties":false}
                """,
            isObserve: false,
            requiresSession: true
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            guard let engine, let sessionID = parseSessionID(invocation.args) else {
                return errorResult("missing or invalid session_id", code: .invalidInput)
            }
            let sampleable = engine.traceRegisterSampleRegisters(sessionID: sessionID)
            guard !sampleable.isEmpty else {
                return errorResult("samples need an arm64 or x86_64 process", code: .invalidInput)
            }
            let modules = engine.modulesSnapshot(forSessionID: sessionID)
            guard let address = (invocation.args["address"] as? String).flatMap({ AddressAnchor(parsing: $0, modules: modules) }) else {
                return errorResult("address is a hex address (0x...) or module+0xoffset", code: .invalidInput)
            }
            guard let registers = invocation.args["registers"] as? [String], !registers.isEmpty,
                registers.allSatisfy(sampleable.contains)
            else {
                return errorResult("registers are one or more of \(sampleable.joined(separator: ", "))", code: .invalidInput)
            }
            let sample = TraceRegisterSample(address: address, registers: registers, label: invocation.args["label"] as? String)
            var setup = engine.traceSetup(sessionID: sessionID)
            setup.registerSamples.append(sample)
            await engine.setTraceSetup(setup, sessionID: sessionID)
            return makeResult(jsonObject: registerSampleToolJSON(sample), summary: "Added register sample \(sample.title)")
        }
    }

    private static func registerRemoveTraceRegisterSample(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "remove_trace_register_sample",
            description: "Remove a register sample from the tracer's trace setup, by sample_id. Running traces stop taking it at once; what they recorded so far stays.",
            inputSchemaJSON: """
                {"type":"object","properties":{"session_id":{"type":"string"},"sample_id":{"type":"string"}},"required":["session_id","sample_id"],"additionalProperties":false}
                """,
            isObserve: false,
            requiresSession: true
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            guard let engine, let sessionID = parseSessionID(invocation.args) else {
                return errorResult("missing or invalid session_id", code: .invalidInput)
            }
            var setup = engine.traceSetup(sessionID: sessionID)
            guard let sampleID = (invocation.args["sample_id"] as? String).flatMap(UUID.init(uuidString:)),
                let position = setup.registerSamples.firstIndex(where: { $0.id == sampleID })
            else {
                return errorResult("missing or unknown sample_id", code: .invalidInput)
            }
            let removed = setup.registerSamples.remove(at: position)
            await engine.setTraceSetup(setup, sessionID: sessionID)
            return makeResult(jsonObject: ["sample_id": removed.id.uuidString, "removed": true], summary: "Removed register sample \(removed.title)")
        }
    }

    private static func registerSampleToolJSON(_ sample: TraceRegisterSample) -> JSONObject {
        [
            "sample_id": sample.id.uuidString,
            "address": sample.address.displayString,
            "registers": sample.registers,
            "label": sample.label ?? NSNull(),
        ]
    }

    private static func applySampleFields(
        _ args: JSONObject, to sample: inout TraceSample, registers: [String], modules: [ProcessModule]
    ) -> String? {
        let knownRegister = { (name: String) in registers.contains(name) }
        let registerList = registers.joined(separator: ", ")
        if let text = args["address"] as? String {
            guard let address = AddressAnchor(parsing: text, modules: modules) else {
                return "address is a hex address (0x...) or module+0xoffset"
            }
            sample.address = address
        }
        if let text = args["source"] as? String {
            guard let source = TraceSampleSource(parsing: text), knownRegister(source.register) else {
                return "source is a register, register+offset, [register] or [register+offset], with a register among \(registerList)"
            }
            sample.source = source
        }
        if let text = args["read"] as? String {
            guard let read = TraceSampleRead(rawValue: text) else { return "read is bytes or c_string" }
            sample.read = read
        }
        let readable = 1...TraceSample.largestRead
        switch (args["size"] as? Int, args["size_from"] as? JSONObject) {
        case (.some, .some):
            return "give size or size_from, not both"
        case (.some(let size), nil):
            guard readable.contains(size) else { return "size is from 1 to \(TraceSample.largestRead)" }
            sample.size = .fixed(size)
        case (nil, .some(let from)):
            let scale = from["scale"] as? Int ?? 1
            guard let register = from["register"] as? String, knownRegister(register),
                let max = from["max"] as? Int, readable.contains(max), scale >= 1
            else {
                return "size_from is {register, scale, max}, with a register among \(registerList), max at most \(TraceSample.largestRead)"
            }
            sample.size = .register(register, scale: scale, max: max)
        case (nil, nil):
            break
        }
        if let when = args["when"] as? [JSONObject] {
            let conditions = when.compactMap { object -> TraceSampleCondition? in
                guard let register = object["register"] as? String, knownRegister(register),
                    let value = (object["equals"] as? String).flatMap(parseTraceNumber)
                else { return nil }
                return TraceSampleCondition(register: register, value: value)
            }
            guard conditions.count == when.count, conditions.count <= TraceSample.mostConditions else {
                return "when holds up to \(TraceSample.mostConditions) {register, equals: hex value}, with a register among \(registerList)"
            }
            sample.conditions = conditions
        }
        if let label = args["label"] as? String {
            sample.label = label.isEmpty ? nil : label
        }
        return nil
    }

    private static func sampleToolJSON(_ sample: TraceSample) -> JSONObject {
        var object: JSONObject = [
            "sample_id": sample.id.uuidString,
            "address": sample.address.displayString,
            "source": sample.source.description,
            "read": sample.read.rawValue,
            "when": sample.conditions.map { ["register": $0.register, "equals": HexAddress.string($0.value)] },
        ]
        switch sample.size {
        case .fixed(let size): object["size"] = size
        case .register(let register, let scale, let max):
            object["size_from"] = ["register": register, "scale": scale, "max": max] as JSONObject
        }
        if let label = sample.label {
            object["label"] = label
        }
        return object
    }

    private static let patchFieldsSchemaJSON = """
        "address":{"type":"string","description":"A direct target: the instruction to patch, a hex address (0x...) anchored to the module it falls in, or module+0xoffset"},"anchor":{"type":"string","description":"A region-relative target, for code in an unbacked region (JIT, unpacked, obfuscator VM) whose base moves each run. A stable landmark reached before the target: a hex address or module+0xoffset. Needs 'source' and 'delta'."},"source":{"type":"string","description":"For a region-relative target: where the region pointer is read when the anchor executes, a register or a pointer read from there, e.g. x8, x8+0x10, [x8]"},"delta":{"type":"string","description":"For a region-relative target: a signed offset (hex 0x... or decimal) added to the pointer read at the anchor to reach the instruction to patch"},"type":{"type":"string","enum":["set_register","skip","branch"]},"register":{"type":"string","description":"For set_register: the register to set, not PC or SP"},"value":{"type":"string","description":"For set_register: the value, hex (0x...) or decimal"},"outcome":{"type":"string","enum":["taken","not_taken"],"description":"For branch: which way the conditional branch goes"},"label":{"type":"string"}
        """

    private static func registerAddTracePatch(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "add_trace_patch",
            description: "Add an instruction patch to the tracer's trace setup: each time the target instruction is about to execute in a trace, it is changed without touching the code. The target is either direct ('address', the common case) or region-relative ('anchor' + 'source' + 'delta', for code in an unbacked region whose base moves each run, such as an obfuscator VM): the patch arms itself when the anchor executes, reading 'source' there and adding 'delta' to reach the instruction. 'type' set_register sets 'register' to 'value' first (not PC or SP); skip leaves the instruction out, falling through to the next one, which is how a call is suppressed (not an unconditional branch or a return, which have nowhere to fall through to); branch forces a conditional branch's 'outcome', taken or not_taken, and the branch itself does not execute. Patches apply before samples at the same instruction, in the order they were added. Running traces apply the patch at once; traces started later include it too. A patch whose module is not loaded when a trace starts, or when it is added, is left out of that trace, and the event log says so. The trace records each time a patch applied, and a set_register patch's register as written before the instruction. Returns the patch with its patch_id. Read where it applied with list_trace_patch_hits or read_trace_function_call.",
            inputSchemaJSON: """
                {"type":"object","properties":{"session_id":{"type":"string"},\(patchFieldsSchemaJSON)},"required":["session_id","type"],"additionalProperties":false}
                """,
            isObserve: false,
            requiresSession: true
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            guard let engine, let sessionID = parseSessionID(invocation.args) else {
                return errorResult("missing or invalid session_id", code: .invalidInput)
            }
            guard engine.session(id: sessionID)?.processInfo.map({ !TracePatch.registers(forArchitecture: $0.arch).isEmpty }) == true else {
                return errorResult("patches need an arm64 or x86_64 process", code: .invalidInput)
            }
            guard invocation.args["address"] is String || invocation.args["anchor"] is String else {
                return errorResult("a patch needs a target: 'address' for a direct one, or 'anchor' with 'source' and 'delta' for a region-relative one", code: .invalidInput)
            }
            var patch = TracePatch(address: .absolute(0), kind: .skip)
            if let problem = await applyPatchFields(invocation.args, to: &patch, sessionID: sessionID, engine: engine) {
                return errorResult(problem, code: .invalidInput)
            }
            var setup = engine.traceSetup(sessionID: sessionID)
            setup.patches.append(patch)
            await engine.setTraceSetup(setup, sessionID: sessionID)
            return makeResult(jsonObject: patchToolJSON(patch), summary: "Added patch \(patch.title)")
        }
    }

    private static func registerUpdateTracePatch(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "update_trace_patch",
            description: "Change an instruction patch in the tracer's trace setup, by patch_id from read_trace_setup. Fields left out keep their values; a new 'type' needs the fields that go with it. Running traces take the change at once, applying it as a new patch from then on, after the patches already there.",
            inputSchemaJSON: """
                {"type":"object","properties":{"session_id":{"type":"string"},"patch_id":{"type":"string"},\(patchFieldsSchemaJSON)},"required":["session_id","patch_id"],"additionalProperties":false}
                """,
            isObserve: false,
            requiresSession: true
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            guard let engine, let sessionID = parseSessionID(invocation.args) else {
                return errorResult("missing or invalid session_id", code: .invalidInput)
            }
            var setup = engine.traceSetup(sessionID: sessionID)
            guard let patchID = (invocation.args["patch_id"] as? String).flatMap(UUID.init(uuidString:)),
                let position = setup.patches.firstIndex(where: { $0.id == patchID })
            else {
                return errorResult("missing or unknown patch_id", code: .invalidInput)
            }
            if let problem = await applyPatchFields(invocation.args, to: &setup.patches[position], sessionID: sessionID, engine: engine) {
                return errorResult(problem, code: .invalidInput)
            }
            await engine.setTraceSetup(setup, sessionID: sessionID)
            let updated = setup.patches[position]
            return makeResult(jsonObject: patchToolJSON(updated), summary: "Updated patch \(updated.title)")
        }
    }

    private static func registerRemoveTracePatch(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "remove_trace_patch",
            description: "Remove an instruction patch from the tracer's trace setup, by patch_id. Running traces stop applying it at once; what they recorded so far stays.",
            inputSchemaJSON: """
                {"type":"object","properties":{"session_id":{"type":"string"},"patch_id":{"type":"string"}},"required":["session_id","patch_id"],"additionalProperties":false}
                """,
            isObserve: false,
            requiresSession: true
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            guard let engine, let sessionID = parseSessionID(invocation.args) else {
                return errorResult("missing or invalid session_id", code: .invalidInput)
            }
            var setup = engine.traceSetup(sessionID: sessionID)
            guard let patchID = (invocation.args["patch_id"] as? String).flatMap(UUID.init(uuidString:)),
                let position = setup.patches.firstIndex(where: { $0.id == patchID })
            else {
                return errorResult("missing or unknown patch_id", code: .invalidInput)
            }
            let removed = setup.patches.remove(at: position)
            await engine.setTraceSetup(setup, sessionID: sessionID)
            return makeResult(jsonObject: ["patch_id": removed.id.uuidString, "removed": true], summary: "Removed patch \(removed.title)")
        }
    }

    private static func applyPatchFields(_ args: JSONObject, to patch: inout TracePatch, sessionID: UUID, engine: Engine) async -> String? {
        let modules = engine.modulesSnapshot(forSessionID: sessionID)
        if let text = args["anchor"] as? String {
            guard let anchor = AddressAnchor(parsing: text, modules: modules) else {
                return "anchor is a hex address (0x...) or module+0xoffset"
            }
            guard let sourceText = args["source"] as? String, let source = TraceSampleSource(parsing: sourceText) else {
                return "source is a register, an offset from one, or a pointer read from there, e.g. x8, x8+0x10, [x8]"
            }
            guard let deltaText = args["delta"] as? String, let delta = parseTraceOffset(deltaText) else {
                return "delta is a signed hex (0x...) or decimal offset"
            }
            patch.target = .regionRelative(anchor: anchor, source: source, delta: delta)
        } else if let text = args["address"] as? String {
            guard let address = AddressAnchor(parsing: text, modules: modules) else {
                return "address is a hex address (0x...) or module+0xoffset"
            }
            patch.target = .at(address)
        }
        let choice: TracePatchKind.Choice
        if let text = args["type"] as? String {
            guard let parsed = TracePatchKind.Choice(rawValue: text) else { return "type is set_register, skip or branch" }
            choice = parsed
        } else {
            choice = patch.kind.choice
        }
        switch choice {
        case .setRegister:
            var register: String?
            var value: UInt64?
            if case .setRegister(let current, let currentValue) = patch.kind {
                register = current
                value = currentValue
            }
            register = args["register"] as? String ?? register
            if let text = args["value"] as? String {
                guard let parsed = parseTraceNumber(text) else { return "value is a hex (0x...) or decimal number" }
                value = parsed
            }
            guard let register, let value else { return "set_register needs a register and a value" }
            patch.kind = .setRegister(register, value: value)
        case .skip:
            patch.kind = .skip
        case .branch:
            var outcome: TraceBranchOutcome?
            if case .branch(let current) = patch.kind {
                outcome = current
            }
            if let text = args["outcome"] as? String {
                guard let parsed = TraceBranchOutcome(rawValue: text) else { return "outcome is taken or not_taken" }
                outcome = parsed
            }
            guard let outcome else { return "branch needs an outcome, taken or not_taken" }
            patch.kind = .branch(outcome)
        }
        if let label = args["label"] as? String {
            patch.label = label.isEmpty ? nil : label
        }
        guard case .at(let anchor) = patch.target else { return nil }
        return await engine.tracePatchSite(sessionID: sessionID, anchor: anchor).refusal(of: patch.kind)
    }

    private static func patchToolJSON(_ patch: TracePatch) -> JSONObject {
        var object = patchKindToolJSON(patch.kind)
        object["patch_id"] = patch.id.uuidString
        switch patch.target {
        case .at(let anchor):
            object["address"] = anchor.displayString
        case .regionRelative(let anchor, let source, let delta):
            object["anchor"] = anchor.displayString
            object["source"] = source.description
            object["delta"] = delta
        }
        if let label = patch.label {
            object["label"] = label
        }
        return object
    }

    private static func patchKindToolJSON(_ kind: TracePatchKind) -> JSONObject {
        var object: JSONObject = ["type": kind.choice.rawValue, "effect": kind.effect]
        switch kind {
        case .setRegister(let register, let value):
            object["register"] = register
            object["value"] = HexAddress.string(value)
        case .skip:
            break
        case .branch(let outcome):
            object["outcome"] = outcome.rawValue
        }
        return object
    }

    private static func registerStartThreadTrace(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "start_thread_trace",
            description: "Start an instruction trace for a specific thread. Returns trace_id, or an error saying why the trace could not start; pair with stop_trace once you've triggered the behavior you want to observe. The trace is drained from a ring buffer of buffer_size bytes as it runs, so the longer it runs the more is captured — keep it short. 'overrun' says what gives way when the ring fills faster than it is drained: drop_newest drops new records, keep_newest discards the oldest unread ones, so what led up to the stop is always kept, keep_everything has the traced thread wait for the reader, so nothing is lost and the thread runs no faster than it is read. Both default to the tracer's thread buffer (read_trace_setup), which then becomes what this trace used. The trace records the code in the tracer's scope (read_trace_setup, set_trace_scope).",
            inputSchemaJSON: """
                {"type":"object","properties":{"session_id":{"type":"string"},"thread_id":{"type":"integer","minimum":0},"thread_name":{"type":"string"},"buffer_size":{"type":"integer","minimum":65536,"maximum":536870912},"overrun":{"type":"string","enum":["drop_newest","keep_newest","keep_everything"]}},"required":["session_id","thread_id"],"additionalProperties":false}
                """,
            isObserve: false,
            requiresSession: true
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            guard let engine, let sessionID = parseSessionID(invocation.args) else {
                return errorResult("missing or invalid session_id", code: .invalidInput)
            }
            guard let threadIDRaw = invocation.args["thread_id"] as? Int, threadIDRaw >= 0 else {
                return errorResult("missing or invalid thread_id", code: .invalidInput)
            }
            let threadName = invocation.args["thread_name"] as? String
            var buffer = engine.traceSetup(sessionID: sessionID).threadBuffer
            if let size = invocation.args["buffer_size"] as? Int {
                buffer.size = size
            }
            if let overrun = (invocation.args["overrun"] as? String).flatMap(TraceOverrun.init(rawValue:)) {
                buffer.overrun = overrun
            }
            guard
                let trace = await engine.startThreadTrace(
                    sessionID: sessionID, threadID: UInt(threadIDRaw), threadName: threadName, buffer: buffer)
            else {
                return errorResult("failed to start thread trace")
            }
            if let failure = trace.failureSummary {
                return errorResult(failure)
            }
            return makeResult(jsonObject: traceListEntry(trace), summary: "Started \(trace.displayName)")
        }
    }

    private static func registerStopTrace(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "stop_trace",
            description: "Stop a running instruction trace. After this returns, summarize_trace and the read_* tools have a stable picture.",
            inputSchemaJSON: """
                {"type":"object","properties":{"session_id":{"type":"string"},"trace_id":{"type":"string"}},"required":["session_id","trace_id"],"additionalProperties":false}
                """,
            isObserve: false,
            requiresSession: true
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            guard let engine, let sessionID = parseSessionID(invocation.args) else {
                return errorResult("missing or invalid session_id", code: .invalidInput)
            }
            guard let traceID = (invocation.args["trace_id"] as? String).flatMap(UUID.init(uuidString:)) else {
                return errorResult("missing or invalid trace_id", code: .invalidInput)
            }
            await engine.stopThreadTrace(traceID: traceID, sessionID: sessionID)
            return makeResult(jsonObject: ["trace_id": traceID.uuidString, "stopped": true], summary: "Stopped trace \(traceID)")
        }
    }

    private static func registerListTraces(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "list_traces",
            description: "List instruction traces saved on this session — id, origin (functionCall hookID/callIndex or thread tid), display name, status (running, stopped, or failed with its failure_reason), byte size, seconds recorded, the ring buffer it was drained from (buffer_size, overrun) and lost_records: records that never reached the trace, the newest at the time under drop_newest, the oldest unread under keep_newest, and under keep_everything those written after a wait for the reader ran out, skipped_bytes: what the drain skipped to catch up with a writer it could not keep up with, leaving a gap in the trace, and the scope it was recorded under (as set_trace_scope takes it, less any module that was not loaded when it started). Use summarize_trace before reading raw entries.",
            inputSchemaJSON: """
                {"type":"object","properties":{"session_id":{"type":"string"}},"required":["session_id"],"additionalProperties":false}
                """,
            isObserve: true,
            requiresSession: true
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            guard let engine, let sessionID = parseSessionID(invocation.args) else {
                return errorResult("missing or invalid session_id", code: .invalidInput)
            }
            let traces = engine.tracesBySession[sessionID] ?? []
            let array = traces.map(traceListEntry)
            return makeResult(jsonObject: array, summary: "\(traces.count) trace\(traces.count == 1 ? "" : "s")")
        }
    }

    private static func registerSummarizeTrace(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "summarize_trace",
            description: "Summarize a trace: total entries, function-call count, deepest nesting, the top-N functions by entries of their own (excluding callees), and the top-N longest calls, how many syscalls it made (list_trace_syscalls), and how many times its patches applied (list_trace_patch_hits). A call is one invocation, with its callees nested inside it, including a function it jumps to the start of (a tail call), and the scope the trace was recorded under, with the address ranges it covered (scoped_ranges). Under a scope with followed execution, each callback that code out of scope makes into code in scope is a call of its own, nested under the call that went out of scope. Cheap; doesn't return raw entries.",
            inputSchemaJSON: """
                {"type":"object","properties":{"session_id":{"type":"string"},"trace_id":{"type":"string"},"top_n":{"type":"integer","minimum":1,"maximum":50,"default":10}},"required":["session_id","trace_id"],"additionalProperties":false}
                """,
            isObserve: true,
            requiresSession: true
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            guard let engine, let sessionID = parseSessionID(invocation.args) else {
                return errorResult("missing or invalid session_id", code: .invalidInput)
            }
            guard let traceID = (invocation.args["trace_id"] as? String).flatMap(UUID.init(uuidString:)) else {
                return errorResult("missing or invalid trace_id", code: .invalidInput)
            }
            guard let trace = engine.tracesBySession[sessionID]?.first(where: { $0.id == traceID }),
                let reader = try? await engine.openTrace(trace)
            else {
                return errorResult("could not decode trace \(traceID)")
            }
            let topN = (invocation.args["top_n"] as? Int) ?? 10
            let calls = reader.functionCalls
            let ownEntryCounts = ownEntryCounts(of: calls)
            let topFunctions = functionTotals(of: calls, ownEntryCounts: ownEntryCounts)
                .sorted { $0.ownEntryCount > $1.ownEntryCount }
                .prefix(topN)
                .map { totals -> [String: Any] in
                    [
                        "function_name": calls.functionName(forID: totals.nameID),
                        "call_count": totals.callCount,
                        "own_entry_count": totals.ownEntryCount,
                        "total_entry_count": totals.totalEntryCount,
                    ]
                }
            let longest = longestCalls(in: calls, limit: topN)
                .map { position in describeCall(at: position, in: calls, ownEntryCount: Int(ownEntryCounts[position])) }
            var payload: [String: Any] = [
                "trace_id": traceID.uuidString,
                "entry_count": reader.entryCount,
                "function_call_count": calls.count,
                "max_depth": calls.maximumDepth,
                "register_count": reader.registerNames.count,
                "syscall_count": reader.syscallCount,
                "patch_hit_count": reader.patchHitCount,
                "top_functions": Array(topFunctions),
                "longest_function_calls": longest,
                "scope": scopeToolJSON(trace.scope),
            ]
            if let scope = reader.scope {
                payload["scoped_ranges"] = scope.ranges.map { ["base": $0.base, "size": Int($0.size)] as JSONObject }
            }
            if reader.entryCount > 0 {
                payload["first_block_address"] = String(format: "0x%llx", reader.entry(at: 0).blockAddress)
                payload["last_block_address"] = String(format: "0x%llx", reader.entry(at: reader.entryCount - 1).blockAddress)
            }
            return makeResult(jsonObject: payload, summary: "\(reader.entryCount) entries, \(reader.functionCalls.count) function calls")
        }
    }

    private static func registerListTraceFunctionCalls(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "list_trace_function_calls",
            description: "Paginate through function calls observed in a trace, in the order they started. A call is one invocation, with its callees nested inside it, including a function it jumps to the start of (a tail call). Pass parent_index to list only the calls it made. Returns name, depth, parent, entry range, and entry counts with and without callees — no addresses or register state.",
            inputSchemaJSON: """
                {"type":"object","properties":{"session_id":{"type":"string"},"trace_id":{"type":"string"},"parent_index":{"type":"integer","minimum":0},"offset":{"type":"integer","minimum":0,"default":0},"limit":{"type":"integer","minimum":1,"maximum":200,"default":50}},"required":["session_id","trace_id"],"additionalProperties":false}
                """,
            isObserve: true,
            requiresSession: true
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            guard let engine, let sessionID = parseSessionID(invocation.args) else {
                return errorResult("missing or invalid session_id", code: .invalidInput)
            }
            guard let traceID = (invocation.args["trace_id"] as? String).flatMap(UUID.init(uuidString:)) else {
                return errorResult("missing or invalid trace_id", code: .invalidInput)
            }
            guard let reader = await openTrace(traceID, sessionID: sessionID, in: engine) else {
                return errorResult("could not decode trace \(traceID)")
            }
            let offset = (invocation.args["offset"] as? Int) ?? 0
            let limit = (invocation.args["limit"] as? Int) ?? 50
            let calls = reader.functionCalls
            let parentIndex = invocation.args["parent_index"] as? Int
            if let parentIndex, parentIndex >= calls.count {
                return errorResult("parent_index \(parentIndex) out of range (\(calls.count) calls)", code: .invalidInput)
            }
            let page: [Int]
            let total: Int
            if let parentIndex {
                let children = Array(calls.children(ofCallAt: parentIndex))
                page = Array(children.dropFirst(offset).prefix(limit))
                total = children.count
            } else {
                page = Array(calls.indices.dropFirst(offset).prefix(limit))
                total = calls.count
            }
            let array = page.map { position in
                describeCall(at: position, in: calls, ownEntryCount: calls.ownEntryCount(ofCallAt: position))
            }
            var payload: [String: Any] = [
                "trace_id": traceID.uuidString,
                "total": total,
                "offset": offset,
                "function_calls": array,
            ]
            if let parentIndex {
                payload["parent_index"] = parentIndex
            }
            return makeResult(jsonObject: payload, summary: "\(page.count) of \(total) function calls")
        }
    }

    private static func registerReadTraceFunctionCall(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "read_trace_function_call",
            description: "Read what one function call (resolved by index from list_trace_function_calls) executed, in order: its own basic blocks, each with address and size, and a single item for each call it made, with that call's index and entry count rather than its blocks. A block where memory samples were taken lists them under 'samples', as list_trace_sample_hits returns them, one where patches applied lists them under 'patches', as list_trace_patch_hits returns them, and one that made syscalls lists them under 'syscalls', as list_trace_syscalls returns them. Capped to max_blocks items. Pair with the disassemble tool for instruction text.",
            inputSchemaJSON: """
                {"type":"object","properties":{"session_id":{"type":"string"},"trace_id":{"type":"string"},"call_index":{"type":"integer","minimum":0},"max_blocks":{"type":"integer","minimum":1,"maximum":1000,"default":200}},"required":["session_id","trace_id","call_index"],"additionalProperties":false}
                """,
            isObserve: true,
            requiresSession: true
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            guard let engine, let sessionID = parseSessionID(invocation.args) else {
                return errorResult("missing or invalid session_id", code: .invalidInput)
            }
            guard let traceID = (invocation.args["trace_id"] as? String).flatMap(UUID.init(uuidString:)) else {
                return errorResult("missing or invalid trace_id", code: .invalidInput)
            }
            guard let callIndex = invocation.args["call_index"] as? Int, callIndex >= 0 else {
                return errorResult("missing or invalid call_index", code: .invalidInput)
            }
            guard let reader = await openTrace(traceID, sessionID: sessionID, in: engine) else {
                return errorResult("could not decode trace \(traceID)")
            }
            guard callIndex < reader.functionCalls.count else {
                return errorResult("call_index \(callIndex) out of range (\(reader.functionCalls.count) calls)", code: .invalidInput)
            }
            let calls = reader.functionCalls
            let call = calls[callIndex]
            let maxBlocks = (invocation.args["max_blocks"] as? Int) ?? 200
            let items = callContents(of: callIndex, in: calls, limit: maxBlocks + 1)
            let returned = items.prefix(maxBlocks).map { item -> [String: Any] in
                switch item {
                case .block(let entryIndex):
                    let entry = reader.entry(at: entryIndex)
                    var block: [String: Any] = [
                        "kind": "block",
                        "entry_index": entryIndex,
                        "address": String(format: "0x%llx", entry.blockAddress),
                        "size": entry.blockSize,
                        "name": entry.blockName,
                    ]
                    let entries = entryIndex..<(entryIndex + 1)
                    let hits = reader.sampleHits(in: entries).filter { $0.definition.instructionAddress != nil }
                    if !hits.isEmpty {
                        block["samples"] = hits.map { sampleHitToolJSON($0, block: entry.blockAddress, syscalls: []) }
                    }
                    let patchHits = reader.patchHits(in: entries)
                    if !patchHits.isEmpty {
                        block["patches"] = patchHits.map { patchHitToolJSON($0, block: entry.blockAddress) }
                    }
                    let syscalls = reader.syscalls(in: entries)
                    if !syscalls.isEmpty {
                        block["syscalls"] = syscalls.map(syscallToolJSON)
                    }
                    return block
                case .call(let position):
                    return [
                        "kind": "call",
                        "call_index": position,
                        "function_name": calls[position].functionName,
                        "entry_count": calls.entryCount(ofCallAt: position),
                    ]
                }
            }
            let payload: [String: Any] = [
                "trace_id": traceID.uuidString,
                "call_index": callIndex,
                "function_name": call.functionName,
                "depth": calls.depth(ofCallAt: callIndex),
                "start_index": call.startIndex,
                "end_index": call.endIndex,
                "entry_count": call.entryCount,
                "own_entry_count": calls.ownEntryCount(ofCallAt: callIndex),
                "returned": returned.count,
                "truncated": items.count > maxBlocks,
                "items": returned,
            ]
            return makeResult(jsonObject: payload, summary: "\(returned.count) items for \(call.shortName)")
        }
    }

    private static func registerListTraceSampleHits(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "list_trace_sample_hits",
            description: "Page through the memory samples a trace recorded, in the order they were taken, optionally only those of one sample_id (from read_trace_setup). Each hit has the entry_index of the block it was taken in, that block's address, the instruction it was taken before, the sample_id and label, the address read, the status (complete; truncated, when the read ran into memory that is not there or a C string did not end in time; fault, when nothing could be read at address; pointer_fault, when the pointer to read from could not be), the length read, the data as hex, and as text for a C string. A hit taken at a syscall, of an argument the trace setup's syscall_arguments sampled, has no sample_id but the syscall's name and the argument's index and decoded text. 'samples' lists how the trace took each sample.",
            inputSchemaJSON: """
                {"type":"object","properties":{"session_id":{"type":"string"},"trace_id":{"type":"string"},"sample_id":{"type":"string"},"offset":{"type":"integer","minimum":0,"default":0},"limit":{"type":"integer","minimum":1,"maximum":200,"default":50}},"required":["session_id","trace_id"],"additionalProperties":false}
                """,
            isObserve: true,
            requiresSession: true
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            guard let engine, let sessionID = parseSessionID(invocation.args) else {
                return errorResult("missing or invalid session_id", code: .invalidInput)
            }
            guard let traceID = (invocation.args["trace_id"] as? String).flatMap(UUID.init(uuidString:)) else {
                return errorResult("missing or invalid trace_id", code: .invalidInput)
            }
            let sampleID: UUID?
            if let text = invocation.args["sample_id"] as? String {
                guard let parsed = UUID(uuidString: text) else { return errorResult("invalid sample_id", code: .invalidInput) }
                sampleID = parsed
            } else {
                sampleID = nil
            }
            guard let reader = await openTrace(traceID, sessionID: sessionID, in: engine) else {
                return errorResult("could not decode trace \(traceID)")
            }
            let offset = (invocation.args["offset"] as? Int) ?? 0
            let limit = (invocation.args["limit"] as? Int) ?? 50
            let page = reader.sampleHits(of: sampleID, offset: offset, limit: limit)
            let hits = page.hits.map { hit in
                let syscalls = hit.definition.instructionAddress == nil ? reader.syscalls(in: hit.entryIndex..<(hit.entryIndex + 1)) : []
                return sampleHitToolJSON(hit, block: reader.entry(at: hit.entryIndex).blockAddress, syscalls: syscalls)
            }
            let payload: [String: Any] = [
                "trace_id": traceID.uuidString,
                "total": page.total,
                "offset": offset,
                "samples": reader.sampleDefinitions.map(sampleDefinitionToolJSON),
                "hits": hits,
            ]
            return makeResult(jsonObject: payload, summary: "\(hits.count) of \(page.total) sample hits")
        }
    }

    private static func registerListTracePatchHits(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "list_trace_patch_hits",
            description: "Page through the times a trace's instruction patches applied, in order, optionally only those of one patch_id (from read_trace_setup). Each hit has the entry_index of the block it applied in, that block's address, the patched instruction, the patch_id and label, its type and the effect it had, e.g. x0 ← 0, skipped, or branch taken (forced). A set_register patch's register shows as written before the instruction in read_trace_register_state. 'patches' lists how the trace applied each patch.",
            inputSchemaJSON: """
                {"type":"object","properties":{"session_id":{"type":"string"},"trace_id":{"type":"string"},"patch_id":{"type":"string"},"offset":{"type":"integer","minimum":0,"default":0},"limit":{"type":"integer","minimum":1,"maximum":200,"default":50}},"required":["session_id","trace_id"],"additionalProperties":false}
                """,
            isObserve: true,
            requiresSession: true
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            guard let engine, let sessionID = parseSessionID(invocation.args) else {
                return errorResult("missing or invalid session_id", code: .invalidInput)
            }
            guard let traceID = (invocation.args["trace_id"] as? String).flatMap(UUID.init(uuidString:)) else {
                return errorResult("missing or invalid trace_id", code: .invalidInput)
            }
            let patchID: UUID?
            if let text = invocation.args["patch_id"] as? String {
                guard let parsed = UUID(uuidString: text) else { return errorResult("invalid patch_id", code: .invalidInput) }
                patchID = parsed
            } else {
                patchID = nil
            }
            guard let reader = await openTrace(traceID, sessionID: sessionID, in: engine) else {
                return errorResult("could not decode trace \(traceID)")
            }
            let offset = (invocation.args["offset"] as? Int) ?? 0
            let limit = (invocation.args["limit"] as? Int) ?? 50
            let page = reader.patchHits(of: patchID, offset: offset, limit: limit)
            let hits = page.hits.map { patchHitToolJSON($0, block: reader.entry(at: $0.entryIndex).blockAddress) }
            let payload: [String: Any] = [
                "trace_id": traceID.uuidString,
                "total": page.total,
                "offset": offset,
                "patches": reader.patchDefinitions.map(patchDefinitionToolJSON),
                "hits": hits,
            ]
            return makeResult(jsonObject: payload, summary: "\(hits.count) of \(page.total) patch hits")
        }
    }

    private static func registerListTraceSyscalls(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "list_trace_syscalls",
            description: "Page through the syscalls a trace made, in the order they were made. Each has the entry_index of the block it was made in, the SVC or SYSCALL instruction, the syscall's name (or syscall 0x… when the number is not known), its form (direct, or indirect through syscall(2)), its 'arguments', each with its index and decoded text: a scalar register argument (for the memory and file syscalls that carry one) also carries a 'name' and the raw 'value' it decodes, with addresses, sizes and flags (protection, mmap and vm flags, open flags, file modes) decoded from the registers the syscall was made with; a pointer argument the trace setup's syscall_arguments sampled instead carries its read 'status', 'call' showing the whole call, and its result: the value returned, or the errno and its name when it failed. A syscall with no result did not return within the trace.",
            inputSchemaJSON: """
                {"type":"object","properties":{"session_id":{"type":"string"},"trace_id":{"type":"string"},"offset":{"type":"integer","minimum":0,"default":0},"limit":{"type":"integer","minimum":1,"maximum":200,"default":50}},"required":["session_id","trace_id"],"additionalProperties":false}
                """,
            isObserve: true,
            requiresSession: true
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            guard let engine, let sessionID = parseSessionID(invocation.args) else {
                return errorResult("missing or invalid session_id", code: .invalidInput)
            }
            guard let traceID = (invocation.args["trace_id"] as? String).flatMap(UUID.init(uuidString:)) else {
                return errorResult("missing or invalid trace_id", code: .invalidInput)
            }
            guard let reader = await openTrace(traceID, sessionID: sessionID, in: engine) else {
                return errorResult("could not decode trace \(traceID)")
            }
            let offset = (invocation.args["offset"] as? Int) ?? 0
            let limit = (invocation.args["limit"] as? Int) ?? 50
            let syscalls = reader.syscalls(offset: offset, limit: limit)
            let payload: [String: Any] = [
                "trace_id": traceID.uuidString,
                "total": reader.syscallCount,
                "offset": offset,
                "syscalls": syscalls.map(syscallToolJSON),
            ]
            return makeResult(jsonObject: payload, summary: "\(syscalls.count) of \(reader.syscallCount) syscalls")
        }
    }

    private static func syscallToolJSON(_ syscall: TraceSyscall) -> JSONObject {
        var object: JSONObject = [
            "entry_index": syscall.entryIndex,
            "instruction": HexAddress.string(syscall.instruction),
            "name": syscall.name,
            "form": syscall.form.rawValue,
            "call": syscall.call,
            "arguments": syscall.arguments.map { argument -> JSONObject in
                var object: JSONObject = ["index": argument.index, "text": argument.text]
                object["name"] = argument.name
                object["value"] = argument.value.map(HexAddress.string)
                object["status"] = argument.hit.map { $0.status.toolName }
                return object
            },
        ]
        switch syscall.result {
        case .returned(let value):
            object["result"] = ["value": HexAddress.string(value)] as JSONObject
        case .failed(let errno, let name):
            var failure: JSONObject = ["errno": errno]
            failure["errno_name"] = name
            object["result"] = failure
        case nil:
            break
        }
        return object
    }

    private static func sampleHitToolJSON(_ hit: TraceSampleHit, block: UInt64, syscalls: [TraceSyscall]) -> JSONObject {
        var object: JSONObject = [
            "entry_index": hit.entryIndex,
            "block": HexAddress.string(block),
            "address": HexAddress.string(hit.address),
            "status": hit.status.toolName,
            "length": hit.data.count,
            "data_hex": hit.data.map { String(format: "%02x", $0) }.joined(),
        ]
        if let instruction = hit.definition.instructionAddress {
            object["instruction"] = HexAddress.string(instruction)
        }
        if let sample = hit.definition.sample {
            object["sample_id"] = sample.uuidString
        }
        if let label = hit.definition.label {
            object["label"] = label
        }
        if let text = hit.text {
            object["text"] = text
        }
        if case .syscallArgument(let index) = hit.definition.origin {
            object["syscall_argument"] = index
            if let (syscall, argument) = syscallArgument(hit, among: syscalls) {
                object["syscall"] = syscall.name
                object["decoded"] = argument.text
            }
        }
        return object
    }

    private static func syscallArgument(_ hit: TraceSampleHit, among syscalls: [TraceSyscall]) -> (TraceSyscall, TraceSyscallArgument)? {
        for syscall in syscalls {
            if let argument = syscall.arguments.first(where: { $0.hit?.definition.id == hit.definition.id }) {
                return (syscall, argument)
            }
        }
        return nil
    }

    private static func sampleDefinitionToolJSON(_ definition: TraceSampleDefinition) -> JSONObject {
        var object: JSONObject = [
            "summary": definition.summary,
        ]
        if let instruction = definition.instructionAddress {
            object["instruction"] = HexAddress.string(instruction)
        }
        if let sample = definition.sample {
            object["sample_id"] = sample.uuidString
        }
        if case .syscallArgument(let index) = definition.origin {
            object["syscall_argument"] = index
        }
        if let label = definition.label {
            object["label"] = label
        }
        return object
    }

    private static func patchHitToolJSON(_ hit: TracePatchHit, block: UInt64) -> JSONObject {
        var object = patchDefinitionToolJSON(hit.definition)
        object["entry_index"] = hit.entryIndex
        object["block"] = HexAddress.string(block)
        return object
    }

    private static func patchDefinitionToolJSON(_ definition: TracePatchDefinition) -> JSONObject {
        var object = patchKindToolJSON(definition.kind)
        object["instruction"] = HexAddress.string(definition.instruction)
        if let patch = definition.patch {
            object["patch_id"] = patch.uuidString
        }
        if let label = definition.label {
            object["label"] = label
        }
        return object
    }

    private static func registerReadTraceRegisterState(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "read_trace_register_state",
            description: "Return the register state at a specific entry in a trace. Useful for spotting argument or return values around a particular block. Pass the entry_index you got from read_trace_function_call. In a trace whose registers setting was syscalls, only the registers that block recorded are given: its register samples and syscall registers.",
            inputSchemaJSON: """
                {"type":"object","properties":{"session_id":{"type":"string"},"trace_id":{"type":"string"},"entry_index":{"type":"integer","minimum":0}},"required":["session_id","trace_id","entry_index"],"additionalProperties":false}
                """,
            isObserve: true,
            requiresSession: true
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            guard let engine, let sessionID = parseSessionID(invocation.args) else {
                return errorResult("missing or invalid session_id", code: .invalidInput)
            }
            guard let traceID = (invocation.args["trace_id"] as? String).flatMap(UUID.init(uuidString:)) else {
                return errorResult("missing or invalid trace_id", code: .invalidInput)
            }
            guard let entryIndex = invocation.args["entry_index"] as? Int, entryIndex >= 0 else {
                return errorResult("missing or invalid entry_index", code: .invalidInput)
            }
            guard let reader = await openTrace(traceID, sessionID: sessionID, in: engine) else {
                return errorResult("could not decode trace \(traceID)")
            }
            guard entryIndex < reader.entryCount else {
                return errorResult("entry_index \(entryIndex) out of range (\(reader.entryCount) entries)", code: .invalidInput)
            }
            let state = registerState(at: entryIndex, in: reader)
            var values: [String: String] = [:]
            for (idx, value) in state.values {
                values[reader.registerNames[idx]] = String(format: "0x%llx", value)
            }
            let changed = state.changed.map { reader.registerNames[$0] }
            let payload: [String: Any] = [
                "trace_id": traceID.uuidString,
                "entry_index": entryIndex,
                "registers": values,
                "changed": changed,
            ]
            return makeResult(jsonObject: payload, summary: "Register state at entry \(entryIndex)")
        }
    }

    private static func registerState(at entryIndex: Int, in reader: ITraceReader) -> RegisterState {
        switch reader.registers {
        case .all:
            return reader.registerState(at: entryIndex)
        case .syscalls:
            let writes = reader.entry(at: entryIndex).registerWrites
            return RegisterState(
                values: Dictionary(writes.map { ($0.registerIndex, $0.value) }, uniquingKeysWith: { $1 }),
                changed: Set(writes.map(\.registerIndex)))
        }
    }

    private static func openTrace(_ traceID: UUID, sessionID: UUID, in engine: Engine) async -> ITraceReader? {
        guard let trace = engine.tracesBySession[sessionID]?.first(where: { $0.id == traceID }) else { return nil }
        return try? await engine.openTrace(trace)
    }

    private static func ownEntryCounts(of calls: TraceFunctionCalls) -> [UInt32] {
        var counts = calls.indices.map { UInt32(calls.entryCount(ofCallAt: $0)) }
        for position in calls.indices {
            if let parent = calls.parent(ofCallAt: position) {
                counts[parent] -= UInt32(calls.entryCount(ofCallAt: position))
            }
        }
        return counts
    }

    private static func functionTotals(of calls: TraceFunctionCalls, ownEntryCounts: [UInt32]) -> [FunctionTotals] {
        var totals: [Int: FunctionTotals] = [:]
        var activeCounts: [Int: Int] = [:]
        var open: [(end: Int, nameID: Int)] = []
        for position in calls.indices {
            let call = calls[position]
            while let innermost = open.last, innermost.end <= call.startIndex {
                activeCounts[innermost.nameID]! -= 1
                open.removeLast()
            }
            let nameID = calls.functionNameID(ofCallAt: position)
            var functionTotals = totals[nameID] ?? FunctionTotals(nameID: nameID)
            functionTotals.callCount += 1
            functionTotals.ownEntryCount += Int(ownEntryCounts[position])
            if activeCounts[nameID, default: 0] == 0 {
                functionTotals.totalEntryCount += call.entryCount
            }
            totals[nameID] = functionTotals
            activeCounts[nameID, default: 0] += 1
            open.append((call.endIndex, nameID))
        }
        return Array(totals.values)
    }

    private struct FunctionTotals {
        let nameID: Int
        var callCount = 0
        var ownEntryCount = 0
        var totalEntryCount = 0
    }

    private static func longestCalls(in calls: TraceFunctionCalls, limit: Int) -> [Int] {
        var longest: [Int] = []
        for position in calls.indices {
            let entryCount = calls.entryCount(ofCallAt: position)
            guard longest.count < limit || entryCount > calls.entryCount(ofCallAt: longest.last!) else { continue }
            let rank = longest.firstIndex { calls.entryCount(ofCallAt: $0) < entryCount } ?? longest.count
            longest.insert(position, at: rank)
            if longest.count > limit {
                longest.removeLast()
            }
        }
        return longest
    }

    private static func describeCall(at position: Int, in calls: TraceFunctionCalls, ownEntryCount: Int) -> [String: Any] {
        let call = calls[position]
        var description: [String: Any] = [
            "index": position,
            "function_name": call.functionName,
            "depth": calls.depth(ofCallAt: position),
            "start_index": call.startIndex,
            "end_index": call.endIndex,
            "entry_count": call.entryCount,
            "own_entry_count": ownEntryCount,
        ]
        if let parent = calls.parent(ofCallAt: position) {
            description["parent_index"] = parent
        }
        return description
    }

    private static func callContents(of position: Int, in calls: TraceFunctionCalls, limit: Int) -> [CallContent] {
        var contents: [CallContent] = []
        var children = calls.children(ofCallAt: position).makeIterator()
        var nextChild = children.next()
        var entryIndex = calls[position].startIndex
        let end = calls[position].endIndex
        while entryIndex < end, contents.count < limit {
            if let child = nextChild, calls[child].startIndex == entryIndex {
                contents.append(.call(position: child))
                entryIndex = calls[child].endIndex
                nextChild = children.next()
            } else {
                contents.append(.block(entryIndex: entryIndex))
                entryIndex += 1
            }
        }
        return contents
    }

    private enum CallContent {
        case block(entryIndex: Int)
        case call(position: Int)
    }

    private static func traceListEntry(_ trace: ITrace) -> [String: Any] {
        var entry: [String: Any] = [
            "trace_id": trace.id.uuidString,
            "display_name": trace.displayName,
            "data_size": trace.dataSize,
            "started_at": ISO8601DateFormatter().string(from: trace.startedAt),
            "elapsed_seconds": Int(trace.duration(at: Date())),
            "buffer_size": trace.buffer.size,
            "overrun": trace.buffer.overrun.rawValue,
            "lost_records": trace.lost,
            "skipped_bytes": trace.skipped,
            "scope": scopeToolJSON(trace.scope),
        ]
        switch trace.status {
        case .recording:
            entry["status"] = "running"
        case .stopped:
            entry["status"] = "stopped"
        case .failed(let reason):
            entry["status"] = "failed"
            entry["failure_reason"] = reason
        }
        if let stoppedAt = trace.stoppedAt {
            entry["stopped_at"] = ISO8601DateFormatter().string(from: stoppedAt)
        }
        switch trace.origin {
        case .functionCall(let hookID, let callIndex):
            entry["origin"] = [
                "kind": "function_call",
                "hook_id": hookID.uuidString,
                "call_index": callIndex,
            ]
        case .thread(let tid, let name):
            var origin: [String: Any] = [
                "kind": "thread",
                "thread_id": tid,
            ]
            if let name { origin["thread_name"] = name }
            entry["origin"] = origin
        }
        return entry
    }

    private static func describeIcon(_ icon: InstrumentIcon) -> String {
        switch icon {
        case .symbolic(let id): return id
        case .pixels: return "pixels"
        }
    }

    private static func parseIconArg(_ raw: String?) -> InstrumentIcon {
        guard let raw, !raw.isEmpty else {
            return .symbolic(InstrumentIconCatalog.default.id)
        }
        return .symbolic(InstrumentIconCatalog.concept(forID: raw).id)
    }

    private static let compatibilitySchemaJSON: String = """
        {"type":"object","description":"Optional platform/OS/arch gate. Omit a field to leave that axis unconstrained; pass an empty object to clear all constraints.","properties":{"platforms":{"type":"array","items":{"type":"string","enum":["windows","darwin","linux","freebsd","qnx","barebone"]}},"osIDs":{"type":"array","items":{"type":"string","enum":["windows","macos","linux","ios","watchos","tvos","visionos","android","freebsd","qnx"]}},"archs":{"type":"array","items":{"type":"string","enum":["ia32","x64","arm","arm64","mips"]}}},"additionalProperties":false}
        """

    private static func parseCompatibilityArg(_ raw: Any?) -> InstrumentCompatibility {
        guard let obj = raw as? [String: Any] else { return .universal }
        let platforms = (obj["platforms"] as? [String]).map(Set.init)
        let osIDs = (obj["osIDs"] as? [String]).map(Set.init)
        let archs = (obj["archs"] as? [String]).map(Set.init)
        return InstrumentCompatibility(platforms: platforms, osIDs: osIDs, archs: archs)
    }

    private static func parseSettingsArg(_ raw: Any?) -> [CustomInstrumentDef.Setting] {
        guard let arr = raw as? [[String: Any]] else { return [] }
        return arr.compactMap { obj in
            guard let id = obj["id"] as? String, let name = obj["name"] as? String else { return nil }
            let enabled = (obj["enabled_by_default"] as? Bool) ?? true
            return CustomInstrumentDef.Setting(id: id, name: name, schema: .boolean(default: enabled), optional: false, enabledByDefault: enabled)
        }
    }

    private static let widgetsSchemaJSON: String = """
        {"type":"array","items":{"type":"object","properties":{"id":{"type":"string"},"name":{"type":"string","description":"The title shown above the widget. Leave it out for a widget shown with no title; it may not be empty."},"kind":{"type":"string","enum":["counter","histogram","graph","list","table","hex","console","view"]},"unit":{"type":"string","description":"For kind=counter: optional default unit label rendered next to the value."},"max_buckets":{"type":"integer","minimum":1,"default":100,"description":"For kind=histogram: rolling cap on bucket count."},"series":{"type":"array","description":"For kind=graph: line series the agent will push points to.","items":{"type":"object","properties":{"id":{"type":"string"},"name":{"type":"string"}},"required":["id","name"],"additionalProperties":false}},"max_points":{"type":"integer","minimum":1,"default":5000,"description":"For kind=graph: rolling cap per series. Oldest points drop when exceeded."},"columns":{"type":"array","description":"For kind=table: ordered columns; each row's cells map column id to string.","items":{"type":"object","properties":{"id":{"type":"string"},"name":{"type":"string"},"alignment":{"type":"string","enum":["leading","trailing"],"default":"leading"}},"required":["id","name"],"additionalProperties":false}},"actions":{"type":"array","description":"For any kind: buttons in the widget's header, in this order; a click invokes onAction with {widget,action} and no item. Luma has no Clear of its own: declare one here and call clear() on the widget when the user should be able to empty it. Ids are unique across actions, row_actions, row_activation and row_selection.","items":{"type":"object","properties":{"id":{"type":"string"},"name":{"type":"string"}},"required":["id","name"],"additionalProperties":false}},"row_actions":{"type":"array","description":"For kind=list/table: per-row action buttons; a click invokes onAction with {widget,action,item}, item being the row's id.","items":{"type":"object","properties":{"id":{"type":"string"},"name":{"type":"string"}},"required":["id","name"],"additionalProperties":false}},"row_activation":{"type":"object","description":"For kind=list/table: what a double-click or Return on a row does, with no button of its own; it invokes onAction with {widget,action,item} like a row action. Use it for a row's main action, such as showing what the row stands for.","properties":{"id":{"type":"string"},"name":{"type":"string"}},"required":["id","name"],"additionalProperties":false},"row_selection":{"type":"object","description":"For kind=list/table: what selecting a row does, once the selection settles, with no button of its own; it invokes onAction with {widget,action,item} like a row action. Use it to show a row in a detail view beside the table, so arrowing through rows previews each; leave opening something new to row_activation.","properties":{"id":{"type":"string"},"name":{"type":"string"}},"required":["id","name"],"additionalProperties":false},"max_items":{"type":"integer","minimum":1,"default":1000,"description":"For kind=list: rolling cap. Oldest items drop when exceeded."},"max_rows":{"type":"integer","minimum":1,"default":1000,"description":"For kind=table: rolling cap on rows."},"max_bytes":{"type":"integer","minimum":1,"default":16384,"description":"For kind=hex: trailing-window cap on bytes shown."},"max_entries":{"type":"integer","minimum":1,"default":1000,"description":"For kind=console: rolling cap on entries shown. Oldest entries drop when exceeded."},"prompt":{"type":"string","description":"For kind=console: optional prompt glyph rendered before each entry and on the input row (default '›')."},"placeholder":{"type":"string","description":"For kind=console: optional placeholder text shown in the input field."},"run_button_label":{"type":"string","description":"For kind=console: optional label for the submit button (default 'Run')."},"class":{"type":"string","description":"For kind=view: the class, defined in the instrument's Tonel .st files, whose instance shows the widget inside Luma. The agent feeds it with setState(value, data?) and sendEvent(value, data?); it answers through onViewMessage."},"height":{"type":"integer","minimum":1,"default":360,"description":"For kind=view: the widget's height in points."},"persistence":{"type":"string","enum":["none","session"],"default":"none","description":"'none' = data lives in memory, lost on detach. 'session' = data survives reattach and app restart, replayed to create() via the `restored` argument."}},"required":["id","kind"],"additionalProperties":false}}
        """

    private static func parseWidgetsArg(_ raw: Any?) -> [InstrumentWidget] {
        guard let arr = raw as? [[String: Any]] else { return [] }
        return arr.compactMap { obj in
            guard let id = obj["id"] as? String, let kindStr = obj["kind"] as? String else { return nil }
            let name = obj["name"] as? String
            let actions = parseActionsArg(obj["actions"])
            let persistence = (obj["persistence"] as? String).flatMap(InstrumentWidget.Persistence.init(rawValue:)) ?? .none
            switch kindStr {
            case "counter":
                let cfg = InstrumentWidget.CounterConfig(unit: obj["unit"] as? String)
                return InstrumentWidget(id: id, name: name, kind: .counter(cfg), actions: actions, persistence: persistence)
            case "histogram":
                let maxBuckets = (obj["max_buckets"] as? Int) ?? InstrumentWidget.HistogramConfig.defaultMaxBuckets
                let cfg = InstrumentWidget.HistogramConfig(maxBuckets: max(1, maxBuckets))
                return InstrumentWidget(id: id, name: name, kind: .histogram(cfg), actions: actions, persistence: persistence)
            case "graph":
                let cfg = parseGraphConfigArg(seriesRaw: obj["series"], maxPointsRaw: obj["max_points"])
                return InstrumentWidget(id: id, name: name, kind: .graph(cfg), actions: actions, persistence: persistence)
            case "list":
                let cfg = parseListConfigArg(
                    rowActionsRaw: obj["row_actions"], rowActivationRaw: obj["row_activation"], rowSelectionRaw: obj["row_selection"],
                    maxItemsRaw: obj["max_items"])
                return InstrumentWidget(id: id, name: name, kind: .list(cfg), actions: actions, persistence: persistence)
            case "table":
                let cfg = parseTableConfigArg(
                    columnsRaw: obj["columns"], rowActionsRaw: obj["row_actions"], rowActivationRaw: obj["row_activation"],
                    rowSelectionRaw: obj["row_selection"], maxRowsRaw: obj["max_rows"])
                return InstrumentWidget(id: id, name: name, kind: .table(cfg), actions: actions, persistence: persistence)
            case "hex":
                let maxBytes = (obj["max_bytes"] as? Int) ?? InstrumentWidget.HexConfig.defaultMaxBytes
                let cfg = InstrumentWidget.HexConfig(maxBytes: max(1, maxBytes))
                return InstrumentWidget(id: id, name: name, kind: .hex(cfg), actions: actions, persistence: persistence)
            case "console":
                let cfg = parseConsoleConfigArg(
                    promptRaw: obj["prompt"],
                    placeholderRaw: obj["placeholder"],
                    runLabelRaw: obj["run_button_label"],
                    maxEntriesRaw: obj["max_entries"]
                )
                return InstrumentWidget(id: id, name: name, kind: .console(cfg), actions: actions, persistence: persistence)
            case "view":
                guard let className = obj["class"] as? String else { return nil }
                let height = (obj["height"] as? Int) ?? InstrumentWidget.ViewConfig.defaultHeight
                let cfg = InstrumentWidget.ViewConfig(className: className, height: max(1, height))
                return InstrumentWidget(id: id, name: name, kind: .view(cfg), actions: actions, persistence: persistence)
            default:
                return nil
            }
        }
    }

    private static func widgetProblem(in widgets: [InstrumentWidget]) -> String? {
        if let text = InstrumentWidget.countProblem(widgets.count) {
            return "widgets: \(text)"
        }
        for (index, widget) in widgets.enumerated() {
            if let problem = widget.problem {
                return "widgets[\(index)]\(toolArgumentPath(problem.path)): \(problem.text)"
            }
        }
        if let problem = InstrumentWidget.repeatedIDProblem(in: widgets) {
            return "widgets\(toolArgumentPath(problem.path)): \(problem.text)"
        }
        return nil
    }

    private static let layoutSchemaJSON: String = """
        {"type":["string","object","null"],"description":"How the instance page places the widgets; leave it out, or pass null, for the plain stack in declaration order. A node is a widget id (natural height), {\\"widget\\": id, \\"share\\"?: 1-100, \\"max_rows\\"?: 1-1000}, {\\"row\\": [node, …], \\"share\\"?, \\"fold_below\\"?: 240-4000} or {\\"column\\": [node, …], \\"share\\"?}. In a column an entry with a share takes that share of the height the natural entries leave, and the page then fills the window instead of scrolling while everything fits; in a row, share is a share of the width (default 1) and every entry takes the row's height. max_rows, for tables and lists, is where their natural height stops (default 12 rows). A row stacks its entries below fold_below points of page width (default 280 per entry). A row holds 1-6 entries, a column 1-32, at most 3 rows and columns deep, and every widget is placed exactly once. Example: {\\"column\\": [{\\"widget\\": \\"services\\", \\"max_rows\\": 8}, {\\"widget\\": \\"messages\\", \\"share\\": 1}]}"}
        """

    private static func parseLayoutArg(_ raw: Any?, placing widgets: [InstrumentWidget]) throws(InstrumentWidget.Problem) -> InstrumentLayout? {
        guard let raw, !(raw is NSNull) else { return nil }
        let data = try! JSONSerialization.data(withJSONObject: raw, options: .fragmentsAllowed)
        let layout = try InstrumentLayout(json: try! JSONDecoder().decode(JSONValue.self, from: data), keys: .snakeCase)
        if let problem = layout.problem(placing: widgets, keys: .snakeCase, widgetsName: "widgets", layoutName: "layout") {
            throw problem
        }
        return layout
    }

    private static func layoutProblemText(_ problem: InstrumentWidget.Problem) -> String {
        "layout\(InstrumentLayout.text(of: problem.path)): \(problem.text)"
    }

    private static func toolArgumentPath(_ path: [InstrumentWidget.Problem.Step]) -> String {
        path.filter { $0 != .key("config") }.map { step in
            switch step {
            case .key(let key): return "." + (toolArgumentKeys[key] ?? key)
            case .index(let index): return "[\(index)]"
            }
        }.joined()
    }

    private static let toolArgumentKeys = ["rowActions": "row_actions", "rowActivation": "row_activation", "rowSelection": "row_selection"]

    private static func parseActionsArg(_ raw: Any?) -> [InstrumentWidget.Action] {
        let entries = (raw as? [[String: Any]]) ?? []
        return entries.compactMap(parseActionArg)
    }

    private static func parseActionArg(_ raw: Any?) -> InstrumentWidget.Action? {
        guard let obj = raw as? [String: Any], let aid = obj["id"] as? String, let aname = obj["name"] as? String else { return nil }
        return InstrumentWidget.Action(id: aid, name: aname)
    }

    private static func parseGraphConfigArg(seriesRaw: Any?, maxPointsRaw: Any?) -> InstrumentWidget.GraphConfig {
        let entries = (seriesRaw as? [[String: Any]]) ?? []
        let series = entries.compactMap { obj -> InstrumentWidget.Series? in
            guard let sid = obj["id"] as? String, let sname = obj["name"] as? String else { return nil }
            return InstrumentWidget.Series(id: sid, name: sname)
        }
        let maxPoints = (maxPointsRaw as? Int) ?? InstrumentWidget.GraphConfig.defaultMaxPoints
        return InstrumentWidget.GraphConfig(series: series, maxPoints: max(1, maxPoints))
    }

    private static func parseListConfigArg(
        rowActionsRaw: Any?, rowActivationRaw: Any?, rowSelectionRaw: Any?, maxItemsRaw: Any?
    ) -> InstrumentWidget.ListConfig {
        let maxItems = (maxItemsRaw as? Int) ?? InstrumentWidget.ListConfig.defaultMaxItems
        return InstrumentWidget.ListConfig(
            rowActions: parseActionsArg(rowActionsRaw), rowActivation: parseActionArg(rowActivationRaw),
            rowSelection: parseActionArg(rowSelectionRaw), maxItems: max(1, maxItems))
    }

    private static func parseTableConfigArg(
        columnsRaw: Any?, rowActionsRaw: Any?, rowActivationRaw: Any?, rowSelectionRaw: Any?, maxRowsRaw: Any?
    ) -> InstrumentWidget.TableConfig {
        let columnEntries = (columnsRaw as? [[String: Any]]) ?? []
        let columns = columnEntries.compactMap { obj -> InstrumentWidget.Column? in
            guard let cid = obj["id"] as? String, let cname = obj["name"] as? String else { return nil }
            let alignment = (obj["alignment"] as? String).flatMap(InstrumentWidget.Column.Alignment.init(rawValue:)) ?? .leading
            return InstrumentWidget.Column(id: cid, name: cname, alignment: alignment)
        }
        let maxRows = (maxRowsRaw as? Int) ?? InstrumentWidget.TableConfig.defaultMaxRows
        return InstrumentWidget.TableConfig(
            columns: columns, rowActions: parseActionsArg(rowActionsRaw), rowActivation: parseActionArg(rowActivationRaw),
            rowSelection: parseActionArg(rowSelectionRaw), maxRows: max(1, maxRows))
    }

    private static func parseConsoleConfigArg(
        promptRaw: Any?,
        placeholderRaw: Any?,
        runLabelRaw: Any?,
        maxEntriesRaw: Any?
    ) -> InstrumentWidget.ConsoleConfig {
        let maxEntries = (maxEntriesRaw as? Int) ?? InstrumentWidget.ConsoleConfig.defaultMaxEntries
        return InstrumentWidget.ConsoleConfig(
            prompt: optionalString(promptRaw),
            placeholder: optionalString(placeholderRaw),
            runButtonLabel: optionalString(runLabelRaw),
            maxEntries: max(1, maxEntries)
        )
    }

    private static func optionalString(_ raw: Any?) -> String? {
        guard let str = raw as? String, !str.isEmpty else { return nil }
        return str
    }

    private static func customInstrumentJSON(def: CustomInstrumentDef, files: [CustomInstrumentFile]) -> [String: Any] {
        let settings: [[String: Any]] = def.settings.map { setting in
            [
                "id": setting.id,
                "name": setting.name,
                "enabled_by_default": setting.enabledByDefault,
            ]
        }
        let widgets: [[String: Any]] = def.widgets.map(customInstrumentWidgetJSON)
        var described: [String: Any] = [
            "id": def.id.uuidString,
            "name": def.name,
            "icon": describeIcon(def.icon),
            "entrypoint": def.entrypoint,
            "dependencies": def.dependencies,
            "paths": files.map(\.path).sorted(),
            "settings": settings,
            "widgets": widgets,
        ]
        if let layout = def.layout {
            described["layout"] = layout.wireJSON
        }
        return described
    }

    private static func withResolvedCustomInstrumentDef(
        _ args: [String: Any],
        engine engineMaybe: Engine?,
        body: @MainActor (Engine, UUID, CustomInstrumentDef) async -> ActionResult
    ) async -> ActionResult {
        guard let engine = engineMaybe else { return errorResult("engine unavailable", code: .unavailable) }
        guard let defID = (args["def_id"] as? String).flatMap(UUID.init(uuidString:)) else {
            return errorResult("missing or invalid def_id", code: .invalidInput)
        }
        guard let def = engine.customInstruments.def(withId: defID) else {
            return errorResult("no custom instrument with id \(defID)", code: .notFound)
        }
        return await body(engine, defID, def)
    }

    private static func withResolvedCustomInstrumentFile(
        _ args: [String: Any],
        engine engineMaybe: Engine?,
        body: @MainActor (Engine, UUID, CustomInstrumentDef, CustomInstrumentFile) async -> ActionResult
    ) async -> ActionResult {
        await withResolvedCustomInstrumentDef(args, engine: engineMaybe) { engine, defID, def in
            guard let path = args["path"] as? String, !path.isEmpty else {
                return errorResult("missing path", code: .invalidInput)
            }
            guard let file = engine.customInstruments.file(defID: defID, path: path) else {
                return errorResult("no file '\(path)' in custom instrument \(defID)", code: .notFound)
            }
            return await body(engine, defID, def, file)
        }
    }

    private static func customInstrumentWidgetJSON(_ widget: InstrumentWidget) -> [String: Any] {
        var obj: [String: Any] = [
            "id": widget.id,
            "persistence": widget.persistence.rawValue,
        ]
        if let name = widget.name {
            obj["name"] = name
        }
        if !widget.actions.isEmpty {
            obj["actions"] = widget.actions.map { ["id": $0.id, "name": $0.name] }
        }
        switch widget.kind {
        case .counter(let cfg):
            obj["kind"] = "counter"
            if let unit = cfg.unit { obj["unit"] = unit }
        case .histogram(let cfg):
            obj["kind"] = "histogram"
            obj["max_buckets"] = cfg.maxBuckets
        case .graph(let cfg):
            obj["kind"] = "graph"
            obj["series"] = cfg.series.map { ["id": $0.id, "name": $0.name] }
            obj["max_points"] = cfg.maxPoints
        case .list(let cfg):
            obj["kind"] = "list"
            obj["row_actions"] = cfg.rowActions.map { ["id": $0.id, "name": $0.name] }
            obj["row_activation"] = cfg.rowActivation.map { ["id": $0.id, "name": $0.name] }
            obj["row_selection"] = cfg.rowSelection.map { ["id": $0.id, "name": $0.name] }
            obj["max_items"] = cfg.maxItems
        case .table(let cfg):
            obj["kind"] = "table"
            obj["columns"] = cfg.columns.map { ["id": $0.id, "name": $0.name, "alignment": $0.alignment.rawValue] }
            obj["row_actions"] = cfg.rowActions.map { ["id": $0.id, "name": $0.name] }
            obj["row_activation"] = cfg.rowActivation.map { ["id": $0.id, "name": $0.name] }
            obj["row_selection"] = cfg.rowSelection.map { ["id": $0.id, "name": $0.name] }
            obj["max_rows"] = cfg.maxRows
        case .hex(let cfg):
            obj["kind"] = "hex"
            obj["max_bytes"] = cfg.maxBytes
        case .console(let cfg):
            obj["kind"] = "console"
            if let prompt = cfg.prompt { obj["prompt"] = prompt }
            if let placeholder = cfg.placeholder { obj["placeholder"] = placeholder }
            if let label = cfg.runButtonLabel { obj["run_button_label"] = label }
            obj["max_entries"] = cfg.maxEntries
        case .view(let cfg):
            obj["kind"] = "view"
            obj["class"] = cfg.className
            obj["height"] = cfg.height
        }
        return obj
    }

    private static func registerRecordFinding(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "record_finding",
            description: "Record a grounded finding. Every finding must reference at least one prior tool call (action) by its tool_call_id, or an event_id from summarize_recent_events. Findings without evidence are rejected.",
            inputSchemaJSON: """
                {"type":"object","properties":{"title":{"type":"string"},"body_markdown":{"type":"string"},"confidence":{"type":"string","enum":["low","medium","high"]},"kind":{"type":"string"},"session_id":{"type":"string"},"evidence":{"type":"array","minItems":1,"items":{"type":"object","properties":{"kind":{"type":"string","enum":["action","event","disasm_span","memory_read","symbol_match","insight"]},"ref":{"type":"object","description":"Either {tool_call_id} for action/observe results, or {event_id}, or a free ref"}},"required":["kind","ref"]}}},"required":["title","body_markdown","confidence","kind","evidence"],"additionalProperties":false}
                """,
            isObserve: true,
            requiresSession: false
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            guard let engine else { return errorResult("engine unavailable", code: .unavailable) }
            guard let title = invocation.args["title"] as? String,
                let body = invocation.args["body_markdown"] as? String,
                let confidenceStr = invocation.args["confidence"] as? String,
                let confidence = MissionFindingConfidence(rawValue: confidenceStr),
                let kind = invocation.args["kind"] as? String,
                let evidenceList = invocation.args["evidence"] as? [[String: Any]],
                !evidenceList.isEmpty
            else {
                return errorResult("invalid arguments — title, body_markdown, confidence, kind, and non-empty evidence are required", code: .invalidInput)
            }

            let actions = (try? engine.store.fetchMissionActions(missionID: invocation.mission.id)) ?? []
            let knownToolCallIDs = Set(actions.compactMap { $0.toolCallID })

            var validatedEvidence: [(MissionEvidenceKind, [String: Any])] = []
            for entry in evidenceList {
                guard let kindStr = entry["kind"] as? String,
                    let evKind = MissionEvidenceKind(rawValue: kindStr),
                    let ref = entry["ref"] as? [String: Any]
                else {
                    return errorResult("evidence entry malformed: \(entry)", code: .invalidInput)
                }

                if evKind == .action {
                    guard let cid = ref["tool_call_id"] as? String,
                        knownToolCallIDs.contains(cid)
                    else {
                        return errorResult("evidence references unknown tool_call_id; this finding is not grounded", code: .invalidInput)
                    }
                }
                validatedEvidence.append((evKind, ref))
            }

            let sessionID = parseSessionID(invocation.args)
            let finding = MissionFinding(
                missionID: invocation.mission.id,
                title: title.withoutInlineMarkdown,
                bodyMarkdown: body,
                confidence: confidence,
                kind: kind,
                sessionID: sessionID
            )
            do {
                try engine.store.save(finding)
                engine.collaboration.enqueueMissionFinding(finding)
                for (evKind, ref) in validatedEvidence {
                    let refData = try JSONSerialization.data(withJSONObject: ref, options: [.sortedKeys])
                    let refJSON = String(data: refData, encoding: .utf8) ?? "{}"
                    let evidence = MissionEvidence(findingID: finding.id, kind: evKind, refJSON: refJSON)
                    try engine.store.save(evidence)
                    engine.collaboration.enqueueMissionEvidence(missionID: invocation.mission.id, evidence: evidence)
                }
            } catch {
                return errorResult("could not persist finding: \(error.localizedDescription)")
            }

            let payload: [String: Any] = [
                "finding_id": finding.id.uuidString,
                "title": title,
                "confidence": confidence.rawValue,
                "evidence_count": validatedEvidence.count,
            ]
            return makeResult(
                jsonObject: payload,
                summary: "Recorded finding \"\(title)\" (\(confidence.rawValue), \(validatedEvidence.count) evidence)"
            )
        }
    }

    private static func registerListFindings(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "list_findings",
            description: "List findings recorded during this mission. Returns id, title, confidence, kind, status, session_id, and created_at. Use to remember what you've already grounded so you don't double-record.",
            inputSchemaJSON: """
                {"type":"object","properties":{"status":{"type":"string","enum":["proposed","accepted","refuted","superseded"]},"confidence":{"type":"string","enum":["low","medium","high"]},"limit":{"type":"integer","minimum":1,"maximum":500,"description":"Max results (default 100)"}},"additionalProperties":false}
                """,
            isObserve: true,
            requiresSession: false
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            guard let engine else { return errorResult("engine unavailable", code: .unavailable) }
            let limit = (invocation.args["limit"] as? Int) ?? 100
            let statusFilter = (invocation.args["status"] as? String).flatMap(MissionFindingStatus.init(rawValue:))
            let confidenceFilter = (invocation.args["confidence"] as? String).flatMap(MissionFindingConfidence.init(rawValue:))
            let findings = (try? engine.store.fetchMissionFindings(missionID: invocation.mission.id)) ?? []
            let filtered = findings.filter { f in
                (statusFilter == nil || f.status == statusFilter) &&
                (confidenceFilter == nil || f.confidence == confidenceFilter)
            }
            let array = filtered.suffix(limit).map(findingSummaryJSON)
            return makeResult(jsonObject: Array(array), summary: "\(array.count) finding\(array.count == 1 ? "" : "s")")
        }
    }

    private static func findingSummaryJSON(_ finding: MissionFinding) -> [String: Any] {
        var obj: [String: Any] = [
            "finding_id": finding.id.uuidString,
            "title": finding.title,
            "confidence": finding.confidence.rawValue,
            "kind": finding.kind,
            "status": finding.status.rawValue,
            "created_at": ISO8601DateFormatter().string(from: finding.createdAt),
        ]
        if let sessionID = finding.sessionID {
            obj["session_id"] = sessionID.uuidString
        }
        return obj
    }

    private static func registerReadFinding(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "read_finding",
            description: "Read the full body and evidence list for a finding. Use after list_findings to fetch markdown and the evidence references that grounded the claim.",
            inputSchemaJSON: """
                {"type":"object","properties":{"finding_id":{"type":"string"}},"required":["finding_id"],"additionalProperties":false}
                """,
            isObserve: true,
            requiresSession: false
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            guard let engine else { return errorResult("engine unavailable", code: .unavailable) }
            guard let idString = invocation.args["finding_id"] as? String,
                let findingID = UUID(uuidString: idString)
            else {
                return errorResult("missing or invalid finding_id", code: .invalidInput)
            }
            let findings = (try? engine.store.fetchMissionFindings(missionID: invocation.mission.id)) ?? []
            guard let finding = findings.first(where: { $0.id == findingID }) else {
                return errorResult("no finding with id \(findingID)", code: .notFound)
            }
            let evidence = (try? engine.store.fetchMissionEvidence(findingID: findingID)) ?? []
            var obj = findingSummaryJSON(finding)
            obj["body_markdown"] = finding.bodyMarkdown
            obj["evidence"] = evidence.map(evidenceJSON)
            return makeResult(jsonObject: obj, summary: "Read finding \"\(finding.title)\"")
        }
    }

    private static func evidenceJSON(_ evidence: MissionEvidence) -> [String: Any] {
        var obj: [String: Any] = ["kind": evidence.kind.rawValue]
        if let data = evidence.refJSON.data(using: .utf8),
            let ref = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        {
            obj["ref"] = ref
        }
        return obj
    }

    private static func registerR2Cmd(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "r2_cmd",
            description: "Run a radare2 command in this session's r2 context and return its stdout. Use for ad-hoc queries the typed tools don't cover (e.g. axt for xrefs, izz~pattern for strings, iiq for imports, afi for function info). The r2 instance analyses the target process via Frida-backed memory IO; commands cannot affect the live process. Output is truncated to max_output_chars.",
            inputSchemaJSON: """
                {"type":"object","properties":{"session_id":{"type":"string"},"command":{"type":"string","description":"r2 command line, e.g. 'axt @ 0x1004500' or 'izz~http'"},"max_output_chars":{"type":"integer","minimum":256,"maximum":262144,"default":32768}},"required":["session_id","command"],"additionalProperties":false}
                """,
            isObserve: true,
            requiresSession: true
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            guard let engine, let sessionID = parseSessionID(invocation.args) else {
                return errorResult("missing or invalid session_id", code: .invalidInput)
            }
            guard let command = (invocation.args["command"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                !command.isEmpty
            else {
                return errorResult("missing or empty command", code: .invalidInput)
            }
            guard let dis = engine.disassembler(forSessionID: sessionID) else {
                return errorResult("no disassembler for session", code: .notFound)
            }
            let limit = (invocation.args["max_output_chars"] as? Int) ?? 32_768
            let result = await dis.runCommand(command)
            let (text, wasTruncated) = truncated(result.output ?? "", to: limit)
            var payload: [String: Any] = ["command": command, "output": text]
            if wasTruncated {
                payload["truncated"] = true
                payload["original_chars"] = (result.output ?? "").count
            }
            if !result.logs.isEmpty {
                payload["logs"] = result.logs.map(logEntryToJSON)
            }
            let suffix = result.hasErrors ? " (errors)" : (wasTruncated ? " (truncated)" : "")
            return makeResult(jsonObject: payload, summary: "r2: \(command)\(suffix)")
        }
    }

    private static func logEntryToJSON(_ entry: R2LogEntry) -> [String: Any] {
        var obj: [String: Any] = [
            "level": logLevelName(entry.level),
            "message": entry.message,
        ]
        if let origin = entry.origin {
            obj["origin"] = origin
        }
        return obj
    }

    private static func logLevelName(_ level: R2LogLevel) -> String {
        switch level {
        case .fatal: return "fatal"
        case .error: return "error"
        case .warn: return "warn"
        case .info: return "info"
        case .todo: return "todo"
        case .debug: return "debug"
        case .trace: return "trace"
        }
    }

    private static func truncated(_ text: String, to limit: Int) -> (String, Bool) {
        if text.count <= limit {
            return (text, false)
        }
        let head = text.prefix(limit)
        return (head + "\n[truncated]", true)
    }

    private static func registerDecompile(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "decompile",
            description: "Pseudo-decompile a function via radare2's pdc command. Returns C-like text. Use for higher-level reasoning when raw disassembly is too verbose.",
            inputSchemaJSON: """
                {"type":"object","properties":{"session_id":{"type":"string"},"address":{"type":"string","description":"Hex address of function start"}},"required":["session_id","address"],"additionalProperties":false}
                """,
            isObserve: true,
            requiresSession: true
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            guard let engine, let sessionID = parseSessionID(invocation.args) else {
                return errorResult("missing or invalid session_id", code: .invalidInput)
            }
            guard let addrString = invocation.args["address"] as? String,
                let address = parseHexAddress(addrString)
            else {
                return errorResult("missing or invalid address", code: .invalidInput)
            }
            guard let dis = engine.disassembler(forSessionID: sessionID) else {
                return errorResult("no disassembler for session", code: .notFound)
            }
            let text = await dis.decompile(at: address).output ?? ""
            let payload: [String: Any] = ["address": addrString, "text": text]
            return makeResult(jsonObject: payload, summary: "Decompiled function at \(addrString) (\(text.split(separator: "\n").count) lines)")
        }
    }

    private static func registerExplainFunction(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "explain_function",
            description: "Get a focused natural-language explanation of a function. Internally pulls the function's disassembly + pseudo-decompile from radare2 and asks the mission's LLM to summarize. Cheaper to read than raw disassembly when you just need to understand what a function does.",
            inputSchemaJSON: """
                {"type":"object","properties":{"session_id":{"type":"string"},"address":{"type":"string","description":"Hex address of function start"},"focus":{"type":"string","description":"Optional question to focus the explanation, e.g. 'how is the password handled here'"}},"required":["session_id","address"],"additionalProperties":false}
                """,
            isObserve: true,
            requiresSession: true
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            guard let engine, let sessionID = parseSessionID(invocation.args) else {
                return errorResult("missing or invalid session_id", code: .invalidInput)
            }
            guard let addrString = invocation.args["address"] as? String,
                let address = parseHexAddress(addrString)
            else {
                return errorResult("missing or invalid address", code: .invalidInput)
            }
            guard let dis = engine.disassembler(forSessionID: sessionID) else {
                return errorResult("no disassembler for session", code: .notFound)
            }
            let focus = (invocation.args["focus"] as? String) ?? ""

            let lines = await dis.disassemble(DisassemblyRequest(address: address, count: 64, appearance: .light))
            let disasmText = lines.map { line in
                String(format: "0x%llx", line.address) + "  " + line.asmText.plainText
            }.joined(separator: "\n")
            let decompText = await dis.decompile(at: address).output ?? ""

            let system = "You are a concise reverse-engineering assistant. Given disassembly and a pseudo-decompile of a function, produce a 2-4 sentence explanation of what the function does. Be specific about what the function reads/writes/calls. Do not restate the input."
            var user = "Address: \(addrString)\n\nDisassembly:\n\(disasmText)\n\nPseudo-C:\n\(decompText)\n"
            if !focus.isEmpty {
                user += "\nFocus on: \(focus)\n"
            }

            let outcome = await runLLMQuery(
                engine: engine,
                providerID: invocation.mission.providerID,
                modelID: invocation.mission.modelID,
                system: system,
                user: user
            )

            switch outcome {
            case .success(let explanation):
                let payload: [String: Any] = ["address": addrString, "explanation": explanation]
                return makeResult(jsonObject: payload, summary: "Explained function at \(addrString)")
            case .failure(let reason):
                return errorResult("explanation failed: \(reason)")
            }
        }
    }

    private static func registerSuggestFunctionName(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "suggest_function_name",
            description: "Propose a better name for a function based on its callers, callees, strings, and decompile. Returns a proposal only — does not rename anything in the project. The agent can choose to apply it via r2_cmd with the suggested `afn` line.",
            inputSchemaJSON: """
                {"type":"object","properties":{"session_id":{"type":"string"},"address":{"type":"string","description":"Hex address of function start"}},"required":["session_id","address"],"additionalProperties":false}
                """,
            isObserve: true,
            requiresSession: true
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            guard let engine, let sessionID = parseSessionID(invocation.args) else {
                return errorResult("missing or invalid session_id", code: .invalidInput)
            }
            guard let addrString = invocation.args["address"] as? String,
                let address = parseHexAddress(addrString)
            else {
                return errorResult("missing or invalid address", code: .invalidInput)
            }
            guard let dis = engine.disassembler(forSessionID: sessionID) else {
                return errorResult("no disassembler for session", code: .notFound)
            }
            let hex = String(address, radix: 16)
            _ = await dis.runCommand("af @ 0x\(hex)")
            let xrefs = await dis.runCommand("axff~$[3] @ 0x\(hex)").output ?? ""
            let nearby = await dis.runCommand("fd. @ 0x\(hex)").output ?? ""
            let decomp = await dis.decompile(at: address).output ?? ""

            let system = "You suggest concise, descriptive function names for reverse-engineered binaries. Output exactly one line: an `afn NEWNAME` r2 command. NEWNAME must be a single alphanumeric/underscore identifier. No prose, no markdown."
            let user = "Address: \(addrString)\n\nCallees / xrefs:\n\(xrefs)\n\nNearby flags:\n\(nearby)\n\nPseudo-C:\n\(decomp)\n"

            let outcome = await runLLMQuery(
                engine: engine,
                providerID: invocation.mission.providerID,
                modelID: invocation.mission.modelID,
                system: system,
                user: user
            )
            switch outcome {
            case .success(let line):
                let payload: [String: Any] = ["address": addrString, "afn_command": line]
                return makeResult(jsonObject: payload, summary: "Name suggestion for \(addrString)")
            case .failure(let reason):
                return errorResult("name suggestion failed: \(reason)")
            }
        }
    }

    private static func registerSuggestFunctionSignature(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "suggest_function_signature",
            description: "Propose an improved C-style signature for a function based on argument/return usage. Returns a proposal only — does not modify the project.",
            inputSchemaJSON: """
                {"type":"object","properties":{"session_id":{"type":"string"},"address":{"type":"string","description":"Hex address of function start"}},"required":["session_id","address"],"additionalProperties":false}
                """,
            isObserve: true,
            requiresSession: true
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            guard let engine, let sessionID = parseSessionID(invocation.args) else {
                return errorResult("missing or invalid session_id", code: .invalidInput)
            }
            guard let addrString = invocation.args["address"] as? String,
                let address = parseHexAddress(addrString)
            else {
                return errorResult("missing or invalid address", code: .invalidInput)
            }
            guard let dis = engine.disassembler(forSessionID: sessionID) else {
                return errorResult("no disassembler for session", code: .notFound)
            }
            let hex = String(address, radix: 16)
            _ = await dis.runCommand("af @ 0x\(hex)")
            let vars = await dis.runCommand("afv @ 0x\(hex)").output ?? ""
            let current = await dis.runCommand("afs @ 0x\(hex)").output ?? ""
            let decomp = await dis.decompile(at: address).output ?? ""

            let system = "You infer C function signatures from low-level analysis. Output exactly one line: an `afs SIGNATURE` r2 command. Do NOT print the function body. No prose, no markdown."
            let user = "Variables:\n\(vars)\n\nCurrent signature:\n\(current)\n\nPseudo-C:\n\(decomp)\n"

            let outcome = await runLLMQuery(
                engine: engine,
                providerID: invocation.mission.providerID,
                modelID: invocation.mission.modelID,
                system: system,
                user: user
            )
            switch outcome {
            case .success(let line):
                let payload: [String: Any] = ["address": addrString, "afs_command": line]
                return makeResult(jsonObject: payload, summary: "Signature suggestion for \(addrString)")
            case .failure(let reason):
                return errorResult("signature suggestion failed: \(reason)")
            }
        }
    }

    private static func registerSuggestLocalNames(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "suggest_local_names",
            description: "Propose better names and types for local variables and arguments of a function. Returns an r2 script of `afvn`/`afvt` commands — the agent can apply them via r2_cmd.",
            inputSchemaJSON: """
                {"type":"object","properties":{"session_id":{"type":"string"},"address":{"type":"string","description":"Hex address of function start"}},"required":["session_id","address"],"additionalProperties":false}
                """,
            isObserve: true,
            requiresSession: true
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            guard let engine, let sessionID = parseSessionID(invocation.args) else {
                return errorResult("missing or invalid session_id", code: .invalidInput)
            }
            guard let addrString = invocation.args["address"] as? String,
                let address = parseHexAddress(addrString)
            else {
                return errorResult("missing or invalid address", code: .invalidInput)
            }
            guard let dis = engine.disassembler(forSessionID: sessionID) else {
                return errorResult("no disassembler for session", code: .notFound)
            }
            let hex = String(address, radix: 16)
            _ = await dis.runCommand("af @ 0x\(hex)")
            let vars = await dis.runCommand("afv @ 0x\(hex)").output ?? ""
            let decomp = await dis.decompile(at: address).output ?? ""

            let system = "You rename local variables and arguments based on how they're used. Output an r2 script of `afvn` (rename) and `afvt` (retype) commands, one per line. No prose, no markdown."
            let user = "Variables:\n\(vars)\n\nPseudo-C:\n\(decomp)\n"

            let outcome = await runLLMQuery(
                engine: engine,
                providerID: invocation.mission.providerID,
                modelID: invocation.mission.modelID,
                system: system,
                user: user
            )
            switch outcome {
            case .success(let script):
                let payload: [String: Any] = ["address": addrString, "script": script]
                return makeResult(jsonObject: payload, summary: "Local-name suggestions for \(addrString)")
            case .failure(let reason):
                return errorResult("local-name suggestion failed: \(reason)")
            }
        }
    }

    private static func registerFindVulnerabilities(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "find_vulnerabilities",
            description: "Inspect a function's pseudo-decompile for likely vulnerabilities or bugs. Returns a short analysis with suggested mitigations and, where relevant, a sketched exploit. Heuristic — verify before recording findings.",
            inputSchemaJSON: """
                {"type":"object","properties":{"session_id":{"type":"string"},"address":{"type":"string","description":"Hex address of function start"}},"required":["session_id","address"],"additionalProperties":false}
                """,
            isObserve: true,
            requiresSession: true
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            guard let engine, let sessionID = parseSessionID(invocation.args) else {
                return errorResult("missing or invalid session_id", code: .invalidInput)
            }
            guard let addrString = invocation.args["address"] as? String,
                let address = parseHexAddress(addrString)
            else {
                return errorResult("missing or invalid address", code: .invalidInput)
            }
            guard let dis = engine.disassembler(forSessionID: sessionID) else {
                return errorResult("no disassembler for session", code: .notFound)
            }
            let decomp = await dis.decompile(at: address).output ?? ""

            let system = "You are a security analyst. Given a function's pseudo-decompile, identify likely vulnerabilities or bugs. Do not show the input code. Produce a short analysis with: (1) findings, (2) suggested mitigations, (3) a brief exploit sketch where relevant."
            let user = "Address: \(addrString)\n\nPseudo-C:\n\(decomp)\n"

            let outcome = await runLLMQuery(
                engine: engine,
                providerID: invocation.mission.providerID,
                modelID: invocation.mission.modelID,
                system: system,
                user: user,
                maxOutputTokens: 2048
            )
            switch outcome {
            case .success(let analysis):
                let payload: [String: Any] = ["address": addrString, "analysis": analysis]
                return makeResult(jsonObject: payload, summary: "Vulnerability analysis for \(addrString)")
            case .failure(let reason):
                return errorResult("vulnerability analysis failed: \(reason)")
            }
        }
    }

    private static func registerPinAsInsight(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "pin_as_insight",
            description: "Promote a finding into a persistent AddressInsight in the session sidebar. The insight stays open across mission boundaries so the user can keep inspecting the address. Pass either a hex 'address' (resolved against the session's modules into a moduleOffset anchor) or an explicit 'anchor' object.",
            inputSchemaJSON: """
                {"type":"object","properties":{"session_id":{"type":"string"},"finding_id":{"type":"string"},"kind":{"type":"string","enum":["disassembly","memory"],"default":"disassembly"},"address":{"type":"string","description":"Hex address (auto-anchored against modules)"},"anchor":{"type":"object","description":"Explicit anchor, as resolve returns it: {type, ...}, type one of absolute (address), module_offset (name, offset), module_export (name, export), objc_method (selector), swift_func (module, function), debug_symbol (name), java_method (class_name, method_name); address is a hex string such as \"0x1f00\", offset a number"},"title":{"type":"string"}},"required":["session_id","finding_id"],"additionalProperties":false}
                """,
            isObserve: false,
            requiresSession: true
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            guard let engine, let sessionID = parseSessionID(invocation.args) else {
                return errorResult("missing or invalid session_id", code: .invalidInput)
            }
            guard let findingIDString = invocation.args["finding_id"] as? String,
                let findingID = UUID(uuidString: findingIDString),
                var finding = (try? engine.store.fetchMissionFindings(missionID: invocation.mission.id))?.first(where: { $0.id == findingID })
            else {
                return errorResult("finding_id does not match a finding in this mission", code: .invalidInput)
            }

            let kindString = (invocation.args["kind"] as? String) ?? "disassembly"
            let insightKind: AddressInsight.Kind = kindString == "memory" ? .memory : .disassembly

            let anchor: AddressAnchor
            if let anchorObj = invocation.args["anchor"] as? [String: Any] {
                do {
                    anchor = try AddressAnchor(toolJSON: anchorObj)
                } catch {
                    return errorResult("anchor parse failed: \(error.localizedDescription)", code: .invalidInput)
                }
            } else if let addrString = invocation.args["address"] as? String, let address = parseHexAddress(addrString) {
                guard let node = engine.node(forSessionID: sessionID) else {
                    return errorResult("no attached session for id \(sessionID)", code: .notFound)
                }
                anchor = node.anchor(for: address)
            } else {
                return errorResult("must supply either 'address' or 'anchor'", code: .invalidInput)
            }

            let title = ((invocation.args["title"] as? String) ?? finding.title).withoutInlineMarkdown
            let insight = AddressInsight(sessionID: sessionID, userTitle: title, kind: insightKind, anchor: anchor)

            do {
                try engine.store.save(insight)
                finding.pinnedInsightID = insight.id
                finding.sessionID = sessionID
                try engine.store.save(finding)
                engine.collaboration.enqueueMissionFinding(finding)
            } catch {
                return errorResult("could not persist insight: \(error.localizedDescription)")
            }

            let payload: [String: Any] = [
                "insight_id": insight.id.uuidString,
                "finding_id": finding.id.uuidString,
                "anchor": anchor.displayString,
                "kind": kindString,
            ]
            return makeResult(jsonObject: payload, summary: "Pinned finding \"\(title)\" as \(kindString) insight at \(anchor.displayString)")
        }
    }

    private static func registerListAddressInsights(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "list_address_insights",
            description: "List the address insights pinned in this session: id, kind (memory or disassembly), title, anchor display, byte count, and last resolved address. Use to revisit prior pins or pick stale ones for unpin_insight.",
            inputSchemaJSON: """
                {"type":"object","properties":{"session_id":{"type":"string"}},"required":["session_id"],"additionalProperties":false}
                """,
            isObserve: true,
            requiresSession: true
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            guard let engine, let sessionID = parseSessionID(invocation.args) else {
                return errorResult("missing or invalid session_id", code: .invalidInput)
            }
            let insights = engine.insightsBySession[sessionID] ?? []
            let array: [[String: Any]] = insights.map { addressInsightJSON($0, engine: engine) }
            return makeResult(jsonObject: array, summary: "\(array.count) insight\(array.count == 1 ? "" : "s")")
        }
    }

    private static func registerUnpinInsight(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "unpin_insight",
            description: "Remove a pinned address insight from the session sidebar. The underlying finding stays; only the persistent pin is removed.",
            inputSchemaJSON: """
                {"type":"object","properties":{"session_id":{"type":"string"},"insight_id":{"type":"string"}},"required":["session_id","insight_id"],"additionalProperties":false}
                """,
            isObserve: false,
            requiresSession: true
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            guard let engine, let sessionID = parseSessionID(invocation.args) else {
                return errorResult("missing or invalid session_id", code: .invalidInput)
            }
            guard let idString = invocation.args["insight_id"] as? String,
                let insightID = UUID(uuidString: idString)
            else {
                return errorResult("missing or invalid insight_id", code: .invalidInput)
            }
            guard (engine.insightsBySession[sessionID] ?? []).contains(where: { $0.id == insightID }) else {
                return errorResult("no insight \(insightID) on session \(sessionID)", code: .notFound)
            }
            engine.deleteInsight(id: insightID, sessionID: sessionID)
            let payload: [String: Any] = ["insight_id": insightID.uuidString, "removed": true]
            return makeResult(jsonObject: payload, summary: "Unpinned insight \(insightID.uuidString.prefix(8))")
        }
    }

    private static func registerRenameInsight(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "rename_insight",
            description: "Rename a pinned address insight. Use after you've inferred what a routine does — give it a meaningful name so the new title shows in the sidebar and as an r2 flag (and as the function name if the insight sits on a function start). Keep names short, lowercase, snake or camel.",
            inputSchemaJSON: """
                {"type":"object","properties":{"session_id":{"type":"string"},"insight_id":{"type":"string"},"title":{"type":"string","minLength":1}},"required":["session_id","insight_id","title"],"additionalProperties":false}
                """,
            isObserve: true,
            requiresSession: true
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            guard let engine, let sessionID = parseSessionID(invocation.args) else {
                return errorResult("missing or invalid session_id", code: .invalidInput)
            }
            guard let idString = invocation.args["insight_id"] as? String,
                let insightID = UUID(uuidString: idString)
            else {
                return errorResult("missing or invalid insight_id", code: .invalidInput)
            }
            guard let raw = invocation.args["title"] as? String else {
                return errorResult("missing title", code: .invalidInput)
            }
            let title = raw.withoutInlineMarkdown.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else {
                return errorResult("title must be non-empty", code: .invalidInput)
            }
            guard let insight = (engine.insightsBySession[sessionID] ?? []).first(where: { $0.id == insightID }) else {
                return errorResult("no insight \(insightID) on session \(sessionID)", code: .notFound)
            }
            engine.renameInsight(insight, to: title)
            let payload: [String: Any] = ["insight_id": insightID.uuidString, "title": title]
            return makeResult(jsonObject: payload, summary: "Renamed insight to \"\(title)\"")
        }
    }

    private static func registerReadWidgetState(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "read_widget_state",
            description: "Read the current cached state of a widget on a running instrument instance. Returns graph series points, list items, table rows, counter value, histogram buckets, hex bytes (base64), or console entries — whichever the widget is. Console image entries are delivered as image attachments; pass `image_options.max_dimension` (longest edge, default 1568, min 64) to cap resolution and token cost.",
            inputSchemaJSON: """
                {"type":"object","properties":{"session_id":{"type":"string"},"instance_id":{"type":"string"},"widget":{"type":"string"},"image_options":{"type":"object","properties":{"max_dimension":{"type":"integer","minimum":64,"default":1568,"description":"Longest edge in pixels. Larger images are scaled down before being returned as attachments."}},"additionalProperties":false}},"required":["session_id","instance_id","widget"],"additionalProperties":false}
                """,
            isObserve: true,
            requiresSession: true
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            guard let engine, parseSessionID(invocation.args) != nil else {
                return errorResult("missing or invalid session_id", code: .invalidInput)
            }
            guard let instanceIDStr = invocation.args["instance_id"] as? String,
                let instanceID = UUID(uuidString: instanceIDStr)
            else {
                return errorResult("missing or invalid instance_id", code: .invalidInput)
            }
            guard let widgetID = invocation.args["widget"] as? String, !widgetID.isEmpty else {
                return errorResult("missing widget", code: .invalidInput)
            }
            let maxDimension = parseImageMaxDimension(invocation.args["image_options"])
            guard engine.gate(ofInstance: instanceID) == .none else {
                return errorResult("the instrument is waiting for its code to be allowed, and its widgets show nothing until then", code: .unavailable)
            }
            let state = engine.widgetState(instanceID: instanceID, widget: widgetID)
            let (payload, attachments) = widgetStatePayload(
                state,
                imageProcessor: engine.imageProcessor,
                maxDimension: maxDimension
            )
            return makeResult(
                jsonObject: payload,
                attachments: attachments,
                summary: "Read state of widget \(widgetID)"
            )
        }
    }

    private static let defaultImageMaxDimension = 1568

    private static func parseImageMaxDimension(_ raw: Any?) -> Int {
        guard let obj = raw as? [String: Any],
            let value = obj["max_dimension"] as? Int,
            value >= 64
        else { return defaultImageMaxDimension }
        return value
    }

    private static func widgetStatePayload(
        _ state: WidgetState,
        imageProcessor: ImageProcessor?,
        maxDimension: Int
    ) -> (payload: [String: Any], attachments: [LLMAttachment]) {
        var points: [[String: Any]] = []
        for (seriesID, seriesPoints) in state.graphSeries {
            for point in seriesPoints {
                points.append(["series": seriesID, "x": point.x, "y": point.y])
            }
        }
        let items = state.listItems.map { item -> [String: Any] in
            var obj: [String: Any] = ["id": item.id, "title": item.title]
            if let s = item.subtitle { obj["subtitle"] = s }
            if let a = item.accessory { obj["accessory"] = a }
            return obj
        }
        let rows = state.tableRows.map { row -> [String: Any] in
            ["id": row.id, "cells": row.cells]
        }
        let buckets = state.histogram.map { ["label": $0.label, "count": $0.count] }

        var attachments: [LLMAttachment] = []
        let consoleEntries = state.consoleEntries.map { entry -> [String: Any] in
            consoleEntryPayload(
                entry,
                imageProcessor: imageProcessor,
                maxDimension: maxDimension,
                attachments: &attachments
            )
        }

        var obj: [String: Any] = [
            "points": points,
            "items": items,
            "rows": rows,
            "buckets": buckets,
            "entries": consoleEntries,
        ]
        if let counter = state.counter {
            var counterObj: [String: Any] = ["value": counter.value]
            if let unit = counter.unit { counterObj["unit"] = unit }
            if let delta = counter.delta { counterObj["delta"] = delta }
            obj["counter"] = counterObj
        }
        if let hex = state.hex {
            obj["hex"] = [
                "bytes": hex.bytes.base64EncodedString(),
                "base_address": String(format: "0x%llx", hex.baseAddress),
            ]
        }
        return (obj, attachments)
    }

    private static func consoleEntryPayload(
        _ entry: WidgetConsoleEntry,
        imageProcessor: ImageProcessor?,
        maxDimension: Int,
        attachments: inout [LLMAttachment]
    ) -> [String: Any] {
        var obj: [String: Any] = [
            "id": entry.id,
            "kind": entry.kind.rawValue,
            "text": entry.text,
        ]
        if let replyTo = entry.replyTo { obj["reply_to"] = replyTo }
        if let image = entry.image {
            let attachmentID = "attachment-\(attachments.count + 1)"
            let processed = imageProcessor?.scaleDown(
                data: image.data,
                mediaType: image.mediaType,
                maxDimension: maxDimension
            )
            let delivered = processed ?? ProcessedImage(
                mediaType: image.mediaType,
                data: image.data,
                width: image.width,
                height: image.height
            )
            attachments.append(LLMAttachment(
                kind: .image,
                mediaType: delivered.mediaType,
                base64: delivered.data.base64EncodedString()
            ))
            obj["image"] = [
                "attachment_id": attachmentID,
                "media_type": delivered.mediaType,
                "width": delivered.width,
                "height": delivered.height,
                "original_width": image.width,
                "original_height": image.height,
            ]
        }
        return obj
    }

    private static func registerInvokeWidgetAction(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "invoke_widget_action",
            description: "Trigger an action a widget declares, as clicking its button would: one of the widget's own actions (a header button; omit item) or one of a list's or table's row actions (pass the row's id as item). The instrument's onAction handler runs in the host's agent. A file the action offers for saving is dropped, since only a person can save one.",
            inputSchemaJSON: """
                {"type":"object","properties":{"session_id":{"type":"string"},"instance_id":{"type":"string"},"widget":{"type":"string"},"action":{"type":"string"},"item":{"type":"string","description":"The row's id, for a row action; omitted for a widget's own action"}},"required":["session_id","instance_id","widget","action"],"additionalProperties":false}
                """,
            isObserve: false,
            requiresSession: true
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            guard let engine, let sessionID = parseSessionID(invocation.args) else {
                return errorResult("missing or invalid session_id", code: .invalidInput)
            }
            guard let instanceIDStr = invocation.args["instance_id"] as? String,
                let instanceID = UUID(uuidString: instanceIDStr)
            else {
                return errorResult("missing or invalid instance_id", code: .invalidInput)
            }
            guard let widget = invocation.args["widget"] as? String, !widget.isEmpty,
                let action = invocation.args["action"] as? String, !action.isEmpty
            else {
                return errorResult("missing widget or action", code: .invalidInput)
            }
            let instance: InstrumentInstance
            switch resolveLiveInstrument(engine: engine, sessionID: sessionID, instanceID: instanceID) {
            case .found(let live): instance = live.instance
            case .error(let err): return err
            }
            let item = invocation.args["item"] as? String
            let offeredFile = await engine.invokeAction(instance: instance, widget: widget, action: action, item: item, chooser: .mission)
            var payload: [String: Any] = [
                "instance_id": instanceID.uuidString,
                "widget": widget,
                "action": action,
            ]
            if let item { payload["item"] = item }
            noteDroppedFile(offeredFile, in: &payload, offeredBy: "action")
            return makeResult(jsonObject: payload, summary: "Invoked \(action) on \(widget)")
        }
    }

    private static func registerSubmitConsoleInput(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "submit_console_input",
            description: "Send a line of input to a console widget and wait for the instrument's responses (entries posted with `respond.output` / `respond.error` / `respond.value` from `onConsoleInput`). A file the input offers for saving is dropped, since only a person can save one. Returns whatever responses arrived within `timeout_ms` (default 2000). Free-form output the instrument emits via appendOutput / appendError / appendValue is NOT included — only entries explicitly tied back to this input.",
            inputSchemaJSON: """
                {"type":"object","properties":{"session_id":{"type":"string"},"instance_id":{"type":"string"},"widget":{"type":"string"},"text":{"type":"string"},"timeout_ms":{"type":"integer","minimum":1,"maximum":60000,"default":2000}},"required":["session_id","instance_id","widget","text"],"additionalProperties":false}
                """,
            isObserve: false,
            requiresSession: true
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            guard let engine, let sessionID = parseSessionID(invocation.args) else {
                return errorResult("missing or invalid session_id", code: .invalidInput)
            }
            guard let instanceIDStr = invocation.args["instance_id"] as? String,
                let instanceID = UUID(uuidString: instanceIDStr)
            else {
                return errorResult("missing or invalid instance_id", code: .invalidInput)
            }
            guard let widget = invocation.args["widget"] as? String, !widget.isEmpty else {
                return errorResult("missing widget", code: .invalidInput)
            }
            guard let text = invocation.args["text"] as? String else {
                return errorResult("missing text", code: .invalidInput)
            }
            let instance: InstrumentInstance
            switch resolveLiveInstrument(engine: engine, sessionID: sessionID, instanceID: instanceID) {
            case .found(let live): instance = live.instance
            case .error(let err): return err
            }
            let timeoutMs = (invocation.args["timeout_ms"] as? Int) ?? 2000
            let response = await engine.submitConsoleInputAndAwait(
                instance: instance,
                widget: widget,
                text: text,
                timeout: .milliseconds(timeoutMs)
            )
            let replies = response.replies.map(consoleEntryJSON)
            var payload: [String: Any] = [
                "instance_id": instanceID.uuidString,
                "widget": widget,
                "input_entry_id": response.inputEntryID,
                "replies": replies,
            ]
            noteDroppedFile(response.offeredFile, in: &payload, offeredBy: "input")
            return makeResult(jsonObject: payload, summary: "Submitted to \(widget), \(replies.count) repl\(replies.count == 1 ? "y" : "ies")")
        }
    }

    private static func noteDroppedFile(_ file: OfferedFileSummary?, in payload: inout [String: Any], offeredBy trigger: String) {
        guard let file else { return }
        payload["offered_file"] = ["name": file.name, "media_type": file.mediaType, "size": file.size.map { $0 as Any } ?? NSNull()]
        payload["note"] = "The \(trigger) offered a file, which only a person can save; it was dropped."
    }

    private static func consoleEntryJSON(_ entry: WidgetConsoleEntry) -> [String: Any] {
        entry.toWireJSON()
    }

    private struct LiveInstrument {
        let instance: InstrumentInstance
        let node: ProcessNode
        let ref: ProcessNode.InstrumentRef
    }

    private enum LiveInstrumentLookup {
        case found(LiveInstrument)
        case error(ActionResult)
    }

    private static func resolveLiveInstrument(
        engine: Engine,
        sessionID: UUID,
        instanceID: UUID
    ) -> LiveInstrumentLookup {
        guard let session = engine.sessions.first(where: { $0.id == sessionID }) else {
            return .error(errorResult("no session with id \(sessionID)", code: .notFound))
        }
        guard let node = engine.node(forSessionID: sessionID) else {
            return .error(errorResult(
                "session \(sessionID) is not attached (phase=\(phaseDescription(session.phase)))",
                code: .unavailable
            ))
        }
        guard let instance = engine.instrumentsBySession[sessionID]?.first(where: { $0.id == instanceID }) else {
            return .error(errorResult("no instrument \(instanceID) on session \(sessionID)", code: .notFound))
        }
        if engine.instrumentViews.approvalWanted(byInstance: instanceID) != nil {
            return .error(errorResult(
                "the instrument “\(engine.descriptor(for: instance).displayName)” is waiting for the user to allow its code to run; "
                    + "nothing of it runs until they do, so this cannot be done now",
                code: .unavailable))
        }
        guard let ref = node.instruments.first(where: { $0.id == instanceID }), ref.attachment == .attached else {
            return .error(errorResult(
                "instrument \(instanceID) is not attached on session \(sessionID) — recompile may have failed",
                code: .unavailable
            ))
        }
        if let status = ref.status {
            return .error(errorResult(
                "instrument \(instanceID) is in error state: \(status.summary)",
                code: .unavailable
            ))
        }
        return .found(LiveInstrument(instance: instance, node: node, ref: ref))
    }

    private static func registerDetachSession(in catalog: ToolCatalog, engine: Engine) {
        let spec = ActionSpec(
            name: "detach_session",
            description: "Drop a session entirely: detach Frida, dispose any attached instruments, and remove the session record from the project. Use to clean up sessions you created when a mission is finishing. Requires user approval.",
            inputSchemaJSON: """
                {"type":"object","properties":{"session_id":{"type":"string"}},"required":["session_id"],"additionalProperties":false}
                """,
            isObserve: false,
            requiresSession: true
        )
        catalog.register(spec: spec) { [weak engine] invocation in
            guard let engine, let sessionID = parseSessionID(invocation.args) else {
                return errorResult("missing or invalid session_id", code: .invalidInput)
            }
            guard engine.sessions.contains(where: { $0.id == sessionID }) else {
                return errorResult("no session with id \(sessionID)", code: .notFound)
            }
            engine.deleteSession(id: sessionID)
            let payload: [String: Any] = ["session_id": sessionID.uuidString, "removed": true]
            return makeResult(jsonObject: payload, summary: "Detached session \(sessionID.uuidString.prefix(8))")
        }
    }

    private static func addressInsightJSON(_ insight: AddressInsight, engine: Engine) -> [String: Any] {
        var obj: [String: Any] = [
            "id": insight.id.uuidString,
            "title": engine.displayTitle(for: insight),
            "kind": insight.kind == .disassembly ? "disassembly" : "memory",
            "anchor": insight.anchor.displayString,
            "byte_count": insight.byteCount,
            "created_at": ISO8601DateFormatter().string(from: insight.createdAt),
        ]
        if let addr = insight.lastResolvedAddress {
            obj["last_resolved_address"] = String(format: "0x%llx", addr)
        }
        if !insight.placements.isEmpty {
            obj["placements"] = insight.placements.map { placement -> [String: Any] in
                ["id": placement.id.uuidString, "pattern_id": placement.sourceID, "type": placement.typeName, "offset": placement.offset]
            }
        }
        return obj
    }

    private static func registerRequestUserInput(in catalog: ToolCatalog) {
        let spec = ActionSpec(
            name: requestUserInputToolName,
            description: "Pause the mission and ask the user a clarifying question. The user's text answer becomes the tool result. Optionally provide a small list of suggested options.",
            inputSchemaJSON: """
                {"type":"object","properties":{"question":{"type":"string","description":"The question to ask the user"},"options":{"type":"array","items":{"type":"string"},"description":"Optional short list of suggested answers"}},"required":["question"],"additionalProperties":false}
                """,
            isObserve: false,
            requiresSession: false
        )
        catalog.register(spec: spec) { _ in
            errorResult("request_user_input must be answered via the Action Queue, not approved directly", code: .rejected)
        }
    }

    private static func lineCount(of content: String) -> Int {
        if content.isEmpty { return 0 }
        var count = content.reduce(0) { $1 == "\n" ? $0 + 1 : $0 }
        if !content.hasSuffix("\n") { count += 1 }
        return count
    }

    private static func numberedContent(_ content: String) -> String {
        if content.isEmpty { return "" }
        var lines = content.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if content.hasSuffix("\n") {
            lines.removeLast()
        }
        let width = max(4, String(lines.count).count)
        var result = ""
        result.reserveCapacity(content.count + lines.count * (width + 2))
        for (index, line) in lines.enumerated() {
            let n = String(index + 1)
            let pad = String(repeating: " ", count: width - n.count)
            result += pad + n + "\t" + line + "\n"
        }
        return result
    }

    private enum SpliceOutcome {
        case success(String)
        case failure(String)
    }

    private static func spliceLines(in content: String, startLine: Int, endLine: Int, replacement: String) -> SpliceOutcome {
        let hasTrailingNewline = content.hasSuffix("\n")
        var lines = content.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if hasTrailingNewline, !lines.isEmpty {
            lines.removeLast()
        }
        let total = lines.count
        if startLine < 1 || startLine > total + 1 {
            return .failure("start_line \(startLine) out of range (file has \(total) line\(total == 1 ? "" : "s"))")
        }
        if endLine < startLine - 1 || endLine > total {
            return .failure("end_line \(endLine) out of range for start_line \(startLine) (file has \(total) line\(total == 1 ? "" : "s"))")
        }
        var insertion = replacement.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if replacement.hasSuffix("\n"), !insertion.isEmpty {
            insertion.removeLast()
        }
        lines.replaceSubrange((startLine - 1)..<endLine, with: insertion)
        let joined = lines.joined(separator: "\n")
        let needsTrailingNewline = hasTrailingNewline || !replacement.isEmpty
        return .success(needsTrailingNewline && !joined.hasSuffix("\n") ? joined + "\n" : joined)
    }

    static func parseSessionID(_ args: [String: Any]) -> UUID? {
        guard let str = args["session_id"] as? String else { return nil }
        return UUID(uuidString: str)
    }

    private static func parseProcessScope(_ raw: String?) -> Scope {
        switch raw {
        case "metadata": return .metadata
        case "full": return .full
        default: return .minimal
        }
    }

    static func parseHexAddress(_ s: String) -> UInt64? {
        let trimmed = s.lowercased()
        if trimmed.hasPrefix("0x") {
            return UInt64(trimmed.dropFirst(2), radix: 16)
        }
        return UInt64(trimmed)
    }

    private static func parseHexBytes(_ s: String) -> [UInt8]? {
        let trimmed = s.lowercased().hasPrefix("0x") ? String(s.dropFirst(2)) : s
        guard trimmed.count % 2 == 0 else { return nil }
        var result: [UInt8] = []
        result.reserveCapacity(trimmed.count / 2)
        var index = trimmed.startIndex
        while index < trimmed.endIndex {
            let next = trimmed.index(index, offsetBy: 2)
            guard let byte = UInt8(trimmed[index..<next], radix: 16) else { return nil }
            result.append(byte)
            index = next
        }
        return result
    }

    static func makeResult(
        jsonObject: Any,
        attachments: [LLMAttachment] = [],
        summary: String
    ) -> ActionResult {
        let scrubbed = truncatingOversizedStrings(jsonObject, cap: stringValueByteCap)
        guard JSONSerialization.isValidJSONObject(scrubbed) else {
            let offender = describeNonJSONValue(scrubbed) ?? "unknown"
            return errorResult("internal: tool produced non-JSON value (\(offender))")
        }
        let data = (try? JSONSerialization.data(withJSONObject: scrubbed, options: [.sortedKeys])) ?? Data("{}".utf8)
        var json = String(data: data, encoding: .utf8) ?? "{}"
        if json.utf8.count > resultByteCap {
            json = String(json.prefix(resultByteCap))
            json += "\n/* truncated — request a narrower view */"
        }
        return ActionResult(summary: summary, resultJSON: json, attachments: attachments)
    }

    private static func describeNonJSONValue(_ value: Any, path: String = "$") -> String? {
        if let dict = value as? [String: Any] {
            for (k, v) in dict {
                if let hit = describeNonJSONValue(v, path: "\(path).\(k)") {
                    return hit
                }
            }
            return nil
        }
        if let arr = value as? [Any] {
            for (i, v) in arr.enumerated() {
                if let hit = describeNonJSONValue(v, path: "\(path)[\(i)]") {
                    return hit
                }
            }
            return nil
        }
        if JSONSerialization.isValidJSONObject([value]) { return nil }
        return "\(path)=<\(type(of: value))>"
    }

    private static func truncatingOversizedStrings(_ value: Any, cap: Int) -> Any {
        if let str = value as? String {
            let byteCount = str.utf8.count
            if byteCount <= cap { return str }
            let head = String(decoding: str.utf8.prefix(cap), as: UTF8.self)
            return "\(head)… <truncated; original \(byteCount) bytes>"
        }
        if let dict = value as? [String: Any] {
            return dict.mapValues { truncatingOversizedStrings($0, cap: cap) }
        }
        if let arr = value as? [Any] {
            return arr.map { truncatingOversizedStrings($0, cap: cap) }
        }
        return value
    }

    static func errorResult(_ message: String, code: ToolErrorCode = .failed) -> ActionResult {
        let json = "{\"error\":\"\(escapeJSON(message))\",\"code\":\"\(code.rawValue)\"}"
        return ActionResult(summary: message, resultJSON: json, isError: true)
    }

    enum ToolErrorCode: String {
        case invalidInput = "invalid_input"
        case notFound = "not_found"
        case unavailable = "unavailable"
        case rejected = "rejected"
        case failed = "failed"
    }

    private enum LLMQueryOutcome {
        case success(String)
        case failure(String)
    }

    private static func runLLMQuery(
        engine: Engine,
        providerID: String,
        modelID: String,
        system: String,
        user: String,
        maxOutputTokens: Int = 1024,
        temperature: Double = 0.2
    ) async -> LLMQueryOutcome {
        guard let provider = engine.llmRegistry.provider(id: providerID) else {
            return .failure("provider \(providerID) not registered")
        }
        let apiKey = (try? await engine.llmCredentials.apiKey(providerID: providerID)) ?? nil
        if provider.descriptor.capabilities.supports(.apiKey), apiKey == nil {
            return .failure("missing API key for provider \(providerID)")
        }

        let request = LLMTurnRequest(
            modelID: modelID,
            systemBlocks: [LLMContentBlock(content: .text(system), cacheBoundary: true)],
            messages: [LLMMessage(role: .user, blocks: [.text(user)])],
            tools: [],
            maxOutputTokens: maxOutputTokens,
            thinkingBudget: 0,
            temperature: temperature
        )

        var output = ""
        do {
            let baseURL = LumaAppState.shared.providerBaseURL(providerID: providerID).flatMap(URL.init(string:))
            for try await event in provider.streamTurn(request, apiKey: apiKey, baseURL: baseURL) {
                if case .finalMessage(_, let blocks) = event {
                    for block in blocks {
                        if case .text(let t) = block.content {
                            output += t
                        }
                    }
                }
            }
        } catch {
            return .failure(error.localizedDescription)
        }
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return .failure("model returned empty response")
        }
        return .success(trimmed)
    }

    private static func describeEventKind(_ event: RuntimeEvent) -> String {
        switch event.source {
        case .processOutput: return "process_output"
        case .script: return "script"
        case .console: return "console"
        case .repl: return "repl"
        case .instrument(_, let name, _): return "instrument:\(name)"
        case .spawnGating: return "spawn_gating"
        case .kernelSyscall: return "kernel_syscall"
        case .engine(let subsystem): return "engine:\(subsystem)"
        }
    }

    private static func describeEventSummary(_ event: RuntimeEvent) -> String {
        switch event.payload {
        case .consoleMessage(let msg):
            return msg.description
        case .jsError(let err):
            return err.text
        case .jsValue(let value):
            if isTracerEvent(event), let tracer = Engine.parseTracerEvent(from: value) {
                return tracer.message.agentSummary()
            }
            return value.agentSummary()
        case .raw(let message, _):
            if isSyscallEvent(event), let dict = message as? [String: Any] {
                return syscallSummary(dict)
            }
            return "[raw payload]"
        }
    }

    private static func escapeJSON(_ s: String) -> String {
        var out = ""
        for c in s {
            switch c {
            case "\"": out.append("\\\"")
            case "\\": out.append("\\\\")
            case "\n": out.append("\\n")
            case "\r": out.append("\\r")
            case "\t": out.append("\\t")
            default: out.append(c)
            }
        }
        return out
    }
}

extension String {
    var withoutInlineMarkdown: String {
        let unheaded = replacingOccurrences(of: #"^\s*#{1,6}\s+"#, with: "", options: .regularExpression)
        return unheaded.split(separator: "`", omittingEmptySubsequences: false).enumerated()
            .map { index, part in index.isMultiple(of: 2) ? Self.withoutEmphasis(String(part)) : String(part) }
            .joined()
    }

    private static func withoutEmphasis(_ text: String) -> String {
        var plain = text.replacingOccurrences(of: #"\[([^\]]*)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
        plain = plain.replacingOccurrences(of: "**", with: "")
        plain = plain.replacingOccurrences(of: #"(?<!\w)__(?!\s)(.+?)(?<!\s)__(?!\w)"#, with: "$1", options: .regularExpression)
        plain = plain.replacingOccurrences(of: #"(?<![\w*])\*(?!\s)(.+?)(?<!\s)\*(?![\w*])"#, with: "$1", options: .regularExpression)
        return plain.replacingOccurrences(of: #"(?<![\w_])_(?!\s)(.+?)(?<!\s)_(?![\w_])"#, with: "$1", options: .regularExpression)
    }
}
