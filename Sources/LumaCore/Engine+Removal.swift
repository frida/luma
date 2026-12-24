import Foundation

public enum RemovableItem: Hashable, Sendable {
    case session(UUID)
    case instrument(sessionID: UUID, instrumentID: UUID)
    case insight(sessionID: UUID, insightID: UUID)
    case trace(sessionID: UUID, traceID: UUID)

    public var sessionID: UUID {
        switch self {
        case .session(let id),
            .instrument(let id, _),
            .insight(let id, _),
            .trace(let id, _):
            return id
        }
    }
}

public struct RemovalConfirmation: Sendable {
    public let summary: String
    public let detail: String?
    public let actionTitle: String

    public var heading: String {
        "Delete \(summary)?"
    }
}

extension Engine {
    public func removalConfirmation(for items: Set<RemovableItem>) -> RemovalConfirmation {
        let removed = Self.withoutChildrenOfRemovedSessions(items)
        var sessionCount = 0
        var instrumentCount = 0
        var insightCount = 0
        var traceCount = 0
        for item in removed {
            switch item {
            case .session: sessionCount += 1
            case .instrument: instrumentCount += 1
            case .insight: insightCount += 1
            case .trace: traceCount += 1
            }
        }
        let what = [
            Self.counted(sessionCount, "session"),
            Self.counted(instrumentCount, "instrument"),
            Self.counted(insightCount, "insight"),
            Self.counted(traceCount, "trace"),
        ].compactMap { $0 }
        let sharedSessions = removed.contains { item in
            guard case .session(let id) = item, let session = self.session(id: id) else { return false }
            return canRemoveFromLab(session)
        }
        return RemovalConfirmation(
            summary: Self.listed(what),
            detail: sharedSessions ? "Sessions shared in the lab are deleted for everyone in it." : nil,
            actionTitle: removed.count == 1 ? "Delete" : "Delete \(removed.count) Items"
        )
    }

    public func remove(_ items: Set<RemovableItem>) async {
        for item in Self.withoutChildrenOfRemovedSessions(items) {
            switch item {
            case .session(let id):
                deleteSession(id: id)
            case .instrument(let sessionID, let instrumentID):
                if let instance = instrumentsBySession[sessionID]?.first(where: { $0.id == instrumentID }) {
                    await removeInstrument(instance)
                }
            case .insight(let sessionID, let insightID):
                deleteInsight(id: insightID, sessionID: sessionID)
            case .trace(let sessionID, let traceID):
                deleteITrace(id: traceID, sessionID: sessionID)
            }
        }
    }

    private static func withoutChildrenOfRemovedSessions(_ items: Set<RemovableItem>) -> Set<RemovableItem> {
        let removedSessions = Set(items.compactMap { item -> UUID? in
            guard case .session(let id) = item else { return nil }
            return id
        })
        return items.filter { item in
            if case .session = item { return true }
            return !removedSessions.contains(item.sessionID)
        }
    }

    private static func counted(_ count: Int, _ noun: String) -> String? {
        switch count {
        case 0: return nil
        case 1: return "1 \(noun)"
        default: return "\(count) \(noun)s"
        }
    }

    private static func listed(_ phrases: [String]) -> String {
        guard phrases.count > 1 else { return phrases.first ?? "" }
        return phrases.dropLast().joined(separator: ", ") + " and " + phrases.last!
    }
}
