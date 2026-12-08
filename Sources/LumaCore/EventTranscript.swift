import Foundation

extension Engine {
    public func transcript(of events: [RuntimeEvent]) -> String {
        events.map(transcriptEntry).joined(separator: "\n")
    }

    private func transcriptEntry(for event: RuntimeEvent) -> String {
        let header = "\(transcriptTimestampFormatter.string(from: event.timestamp))  [\(sourceLabel(for: event))]"
        let body = transcriptBody(for: event, bytes: .hexDump)
        if body.contains("\n") {
            let indentedBody = body.split(separator: "\n", omittingEmptySubsequences: false)
                .map { "    \($0)" }
                .joined(separator: "\n")
            return "\(header)\n\(indentedBody)"
        }
        return "\(header) \(body)"
    }

    public func sourceLabel(for event: RuntimeEvent) -> String {
        let source = sourceName(for: event)
        let process = session(id: event.sessionID ?? UUID())?.processName ?? ""
        switch event.source {
        case .instrument:
            return "\(source) • \(process)"
        case .spawnGating(_, let deviceName, _, _, _):
            return "\(deviceName) • \(source)"
        case .engine(let subsystem):
            return "\(source) • \(subsystem)"
        case .processOutput, .script, .console, .repl, .kernelSyscall:
            return "\(process) • \(source)"
        }
    }

    func transcriptBody(for event: RuntimeEvent, bytes bytesPresentation: JSInspectValue.BytesPresentation) -> String {
        if let traffic = event.traffic {
            return trafficTranscript(of: event, traffic: traffic, bytes: bytesPresentation)
        }
        switch event.payload {
        case .consoleMessage(let message):
            return "\(message.level.rawValue.uppercased()) \(transcriptText(ofArguments: message.values, bytes: bytesPresentation))"
        case .jsError(let error):
            return [error.text, error.stack].compactMap { $0 }.joined(separator: "\n")
        case .jsValue(let value):
            if case .instrument = event.source,
                let tracerEvent = Engine.parseTracerEvent(from: value),
                case .array(_, let arguments) = tracerEvent.message
            {
                return transcriptText(ofArguments: arguments, bytes: bytesPresentation)
            }
            return transcriptText(ofArguments: [value], bytes: bytesPresentation)
        case .raw(let message, _):
            return RuntimeEvent.text(ofRawMessage: message)
        }
    }

    private func trafficTranscript(
        of event: RuntimeEvent, traffic: RuntimeEvent.Traffic, bytes bytesPresentation: JSInspectValue.BytesPresentation
    ) -> String {
        let data = Data(event.data ?? [])
        let content = data.isEmpty ? nil : event.trafficText ?? (bytesPresentation == .hexDump ? hexDump(data) : hexPreview(data))
        let message = traffic.message.map { message in
            (["\(message.kind.rawValue) \(message.headline)"] + message.fields.map { "\($0.name): \($0.value)" }).joined(separator: "\n")
        }
        return [
            "\(traffic.kind.marker) \(traffic.label)", message, event.trafficDetails?.prettyDescription(bytes: bytesPresentation),
            event.trafficBody?.prettyDescription(bytes: bytesPresentation), content,
        ]
        .compactMap { $0 }
        .joined(separator: "\n")
    }

    private func transcriptText(ofArguments arguments: [JSInspectValue], bytes bytesPresentation: JSInspectValue.BytesPresentation) -> String {
        arguments.map { argument in
            if case .string(let text) = argument { return text }
            return argument.prettyDescription(bytes: bytesPresentation)
        }.joined(separator: " ")
    }
}

private let transcriptTimestampFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
    return formatter
}()
