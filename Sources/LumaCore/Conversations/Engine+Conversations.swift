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

    func decodeCarriedBody(of id: ProtocolMessage.ID, in event: RuntimeEvent) {
        guard let placement = event.placements.placed(at: nil).first, let data = event.data else { return }
        Task { @MainActor [weak self] in
            guard let self, let decoded = try? await self.decode(placement, in: Data(data), at: 0, forSession: event.sessionID) else {
                return
            }
            self.eventLog.conversations.show(decoded: Self.previewLines(of: decoded), asBodyOf: id)
        }
    }

    private static func previewLines(of decoded: DecodedPattern) -> [String] {
        let shown = decoded.visibleChildren.isEmpty ? [decoded] : decoded.visibleChildren
        return shown.map { "\($0.title) = \($0.summary)" }
    }
}
