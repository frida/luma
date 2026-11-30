import Foundation

extension Engine {
    public func conversationLayout(
        filter: EventFilter, hiding hiddenStreams: Set<UUID> = [], metrics: ConversationLayout.Metrics = ConversationLayout.Metrics()
    ) -> ConversationLayout {
        ConversationLayout(
            log: eventLog.conversations, admission: conversationAdmission(for: filter, hiding: hiddenStreams), metrics: metrics)
    }

    public func conversationAdmission(for filter: EventFilter, hiding hiddenStreams: Set<UUID> = []) -> ConversationAdmission {
        ConversationAdmission(
            events: { [weak self] event in self?.admits(event, to: filter) ?? false },
            streams: { [weak self] stream in
                guard filter.sources.contains(EventSourceFilter(stream.source)) else { return false }
                guard let process = filter.process else { return true }
                return stream.sessionID.flatMap { self?.session(id: $0) }?.processName == process
            },
            query: filter.query, hiddenStreams: hiddenStreams)
    }

    func decodeCarriedBody(
        of id: ProtocolMessage.ID, placedAs placement: PatternPlacement, in bytes: [UInt8], forSession sessionID: UUID?
    ) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let lines: [String]
            do {
                lines = Self.previewLines(of: try await self.decode(placement, in: Data(bytes), at: 0, forSession: sessionID))
            } catch {
                lines = [error.localizedDescription]
            }
            self.eventLog.conversations.show(decoded: lines, asBodyOf: id)
        }
    }

    private static func previewLines(of decoded: DecodedPattern) -> [String] {
        let shown = decoded.visibleChildren.isEmpty ? [decoded] : decoded.visibleChildren
        let fields = shown.map { "\($0.title) = \($0.summary)" }
        guard let failure = decoded.originatedFailure else { return fields }
        return [failure] + fields
    }
}
