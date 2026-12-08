import Foundation

extension Engine {
    public func eventSummary(for event: RuntimeEvent) -> EventSummary {
        eventLog.summary(of: event, making: summarize)
    }

    public func admits(_ event: RuntimeEvent, to filter: EventFilter) -> Bool {
        guard filter.sources.contains(EventSourceFilter(event.source)) else { return false }
        guard filter.process != nil || !filter.query.isEmpty else { return true }
        let summary = eventSummary(for: event)
        if let process = filter.process, summary.process != process {
            return false
        }
        return filter.query.isEmpty || summary.matches(filter.query)
    }

    private func summarize(_ event: RuntimeEvent) -> EventSummary {
        let origin = origin(of: event)
        let source = sourceName(for: event)
        let time = eventTimeFormatter.string(from: event.timestamp)
        let size = event.byteCount
        let summary = singleLine(summaryText(of: event))
        return EventSummary(
            revision: event.revision,
            index: event.index,
            traffic: event.traffic?.kind,
            time: time,
            caption: caption(of: event, time: time, size: size),
            process: origin?.name,
            pid: origin?.pid,
            source: source,
            sourceColor: colorIndex(of: source),
            level: event.level,
            summary: summary,
            size: size,
            searchText: "\(sourceLabel(for: event)) \(summary) \(transcriptBody(for: event, bytes: .summary))"
        )
    }

    private func origin(of event: RuntimeEvent) -> (name: String, pid: UInt?)? {
        switch event.source {
        case .spawnGating(_, let deviceName, _, let pid, _):
            return (deviceName, pid)
        case .engine:
            return nil
        case .processOutput, .script, .console, .repl, .instrument, .kernelSyscall:
            return session(id: event.sessionID ?? UUID()).map { ($0.processName, $0.lastKnownPID == 0 ? nil : $0.lastKnownPID) }
        }
    }

    public func sourceName(for event: RuntimeEvent) -> String {
        switch event.source {
        case .processOutput(let fd):
            switch fd {
            case 1: return "stdout"
            case 2: return "stderr"
            default: return "fd\(fd)"
            }
        case .script:
            return "Script Runtime"
        case .console:
            return "Console"
        case .repl:
            return "REPL"
        case .instrument(_, _, let displayName):
            return displayName
        case .spawnGating(_, _, _, _, let outcome):
            return outcome == .captured ? "Spawn Captured" : "Spawn Released"
        case .kernelSyscall(let tid):
            return "Syscall · TID \(tid)"
        case .engine:
            return "Engine"
        }
    }

    private func caption(of event: RuntimeEvent, time: String, size: Int?) -> String {
        let parts = [
            time, event.traffic?.message.map { singleLine($0.headline) }, size.map { sizeText($0, outOf: event.traffic?.length ?? $0) },
            event.trafficDetails.map { singleLine($0.summaryText) },
        ]
        return parts.compactMap { $0 }.joined(separator: "  ")
    }

    private func sizeText(_ size: Int, outOf length: Int) -> String {
        if size < length {
            return "\(size) of \(length) bytes"
        }
        return size == 1 ? "1 byte" : "\(size) bytes"
    }

    private func colorIndex(of source: String) -> Int {
        var hash: UInt32 = 5381
        for byte in source.utf8 {
            hash = (hash &* 33) &+ UInt32(byte)
        }
        return Int(hash % 8)
    }

    private func summaryText(of event: RuntimeEvent) -> String {
        guard event.traffic == nil else { return event.summaryText }
        switch event.source {
        case .instrument:
            return instrument(forEvent: event).map { descriptor(for: $0).summarizeEvent(event) } ?? event.summaryText
        case .engine(let subsystem):
            return "\(subsystem): \(event.summaryText)"
        case .processOutput, .script, .console, .repl, .spawnGating, .kernelSyscall:
            return event.summaryText
        }
    }

    private func singleLine(_ text: String) -> String {
        let shown = text.prefix(summaryMaxLength)
        let line = String(shown.map { $0.isNewline ? " " : $0 })
        return shown.endIndex < text.endIndex ? line + "…" : line
    }
}

public struct EventSummary: Sendable {
    let revision: Int
    public let index: Int
    public let traffic: RuntimeEvent.Traffic.Kind?
    public let time: String
    public let caption: String
    public let process: String?
    public let pid: UInt?
    public let source: String
    public let sourceColor: Int
    public let level: ConsoleLevel?
    public let summary: String
    public let size: Int?
    public let searchText: String

    public var heading: String {
        guard let traffic else { return "#\(index)" }
        return "\(traffic.marker) #\(index)"
    }

    public func matches(_ query: String) -> Bool {
        searchText.range(of: query, options: .caseInsensitive) != nil
    }

    public static func delta(from previous: Date, to current: Date) -> String? {
        let dt = current.timeIntervalSince(previous)
        let ms = dt * 1000.0
        if ms < 1.0 {
            return nil
        }
        if ms < 1000.0 {
            return String(format: "+%.0f ms", ms)
        }
        if dt < 60.0 {
            return String(format: "+%.2f s", dt)
        }
        return String(format: "+%.0f s", dt)
    }
}

public struct EventFilter: Hashable, Sendable {
    public var sources: Set<EventSourceFilter>
    public var process: String?
    public var query: String

    public init(sources: Set<EventSourceFilter> = Set(EventSourceFilter.allCases), process: String? = nil, query: String = "") {
        self.sources = sources
        self.process = process
        self.query = query
    }
}

public enum EventSourceFilter: String, CaseIterable, Hashable, Sendable {
    case processOutput
    case script
    case console
    case repl
    case instrument
    case spawnGating
    case engine
    case syscall

    public init(_ source: RuntimeEvent.Source) {
        switch source {
        case .processOutput: self = .processOutput
        case .script: self = .script
        case .console: self = .console
        case .repl: self = .repl
        case .instrument: self = .instrument
        case .spawnGating: self = .spawnGating
        case .kernelSyscall: self = .syscall
        case .engine: self = .engine
        }
    }

    public var menuTitle: String {
        switch self {
        case .processOutput: return "Process Output"
        case .script: return "Script Runtime"
        case .console: return "Console"
        case .repl: return "REPL"
        case .instrument: return "Instruments"
        case .spawnGating: return "Spawn Gating"
        case .engine: return "Engine"
        case .syscall: return "Kernel Syscalls"
        }
    }
}

extension RuntimeEvent {
    public var summaryText: String {
        if let traffic {
            return trafficSummary(of: traffic)
        }
        switch payload {
        case .consoleMessage(let message):
            return Self.summaryText(ofArguments: message.values)
        case .jsError(let error):
            return error.text
        case .jsValue(let value):
            return value.summaryText
        case .raw(let message, _):
            return Self.text(ofRawMessage: message)
        }
    }

    private func trafficSummary(of traffic: Traffic) -> String {
        switch traffic.kind {
        case .opened, .updated, .closed:
            let headline = "\(traffic.label) \(traffic.kind.rawValue)"
            return trafficDetails.map { "\(headline) — \($0.summaryText)" } ?? headline
        case .sent, .received:
            return "\(traffic.label) — \(traffic.message?.headline ?? trafficPreview)"
        }
    }

    private var trafficPreview: String {
        if let line = trafficText?.split(whereSeparator: \.isNewline).first {
            return String(line)
        }
        if let details = trafficDetails {
            return details.summaryText
        }
        return hexPreview(Data(data ?? []))
    }

    public var trafficDetails: JSInspectValue? {
        guard traffic != nil, case .jsValue(let details) = payload, details != .undefined else { return nil }
        return details
    }

    public var trafficBody: JSInspectValue? {
        guard case .value(let value) = traffic?.message?.body else { return nil }
        return value
    }

    public var trafficText: String? {
        printableText(Data(data ?? [])).map { String($0.withoutTrailing(where: \.isNewline)) }
    }

    public static func summaryText(ofArguments arguments: [JSInspectValue]) -> String {
        arguments.map(\.summaryText).joined(separator: " ")
    }

    var level: ConsoleLevel? {
        guard case .consoleMessage(let message) = payload else { return nil }
        return message.level
    }

    var byteCount: Int? {
        if traffic != nil {
            return data?.count
        }
        switch payload {
        case .consoleMessage(let message):
            let counts = message.values.compactMap(\.byteCount)
            return counts.isEmpty ? nil : counts.reduce(0, +)
        case .jsValue(let value):
            return value.byteCount
        case .raw(_, let inline):
            return (data ?? inline)?.count
        case .jsError:
            return nil
        }
    }
}

private let summaryMaxLength = 512

private let eventTimeFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.dateFormat = "HH:mm:ss.SSS"
    return formatter
}()

extension BidirectionalCollection {
    func withoutTrailing(where isTrimmed: (Element) -> Bool) -> SubSequence {
        self[..<(lastIndex { !isTrimmed($0) }.map(index(after:)) ?? startIndex)]
    }
}
