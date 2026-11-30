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
}
