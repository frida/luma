import Foundation

public struct ConversationCardFace: Sendable {
    public let lines: ConversationCardLines
    public let rows: [Row]

    public struct Row: Sendable {
        public let lead: String
        public let text: String
        public let line: Int
        public let placement: Placement
        public let font: ConversationFont
        public let ink: ConversationInk

        init(_ text: String, lead: String = "", line: Int, placement: Placement = .leading(0), font: ConversationFont, ink: ConversationInk) {
            self.lead = lead
            self.text = text
            self.line = line
            self.placement = placement
            self.font = font
            self.ink = ink
        }

        public var whole: String {
            lead + text
        }
    }

    public enum Placement: Sendable {
        case leading(Double)
        case following(Double)
    }

    @MainActor
    init?(of item: ConversationItem, in layout: ConversationLayout, engine: Engine) {
        guard let text = layout.text(of: item.id), let entry = engine.eventLog.conversations.entry(item.id) else { return nil }
        lines = item.lines
        switch entry {
        case .event(_, let event) where event.traffic == nil:
            rows = Self.noteRows(summary: engine.eventSummary(for: event), tone: item.tone)
        case .message(let message):
            rows = Self.messageRows(message, text: text)
        case .event(_, let event):
            rows = Self.trafficEventRows(of: event.traffic!.kind, text: text)
        }
    }

    private static func noteRows(summary: EventSummary, tone: ConversationTone) -> [Row] {
        let isAlarming = tone == .error || tone == .warning
        return [
            Row(
                summary.source, line: 0, placement: .leading(ConversationGeometry.badgePadding), font: .small,
                ink: .source(summary.sourceColor)),
            Row(
                summary.summary, line: 0, placement: .following(ConversationGeometry.badgePadding + 6), font: .regular,
                ink: isAlarming ? .tone : .text),
        ]
    }

    private static func messageRows(_ message: ProtocolMessage, text: ConversationCardText) -> [Row] {
        let kind: RuntimeEvent.Traffic.Kind = message.direction == .sent ? .sent : .received
        var rows = [
            Row(kind.arrow, line: 0, font: .bold, ink: .traffic(kind)),
            Row(text.headline, line: 0, placement: .following(6), font: .bold, ink: .text),
        ]
        for (index, field) in text.fields.enumerated() {
            let isMissing = field.decoding == .missingEntry
            rows.append(
                Row(
                    " \(field.value)", lead: "\(field.name):", line: 1 + index, font: isMissing ? .italic : .regular,
                    ink: isMissing ? .dim : .text))
        }
        return rows + detailRows(of: text, bodyFont: .monospace)
    }

    private static func trafficEventRows(of kind: RuntimeEvent.Traffic.Kind, text: ConversationCardText) -> [Row] {
        [
            Row(kind.arrow, line: 0, font: .bold, ink: .traffic(kind)),
            Row(text.headline, line: 0, placement: .following(6), font: .regular, ink: .dim),
        ] + detailRows(of: text, bodyFont: .regular)
    }

    private static func detailRows(of text: ConversationCardText, bodyFont: ConversationFont) -> [Row] {
        var rows: [Row] = []
        var line = 1 + text.fields.count
        if let more = text.moreFields {
            rows.append(Row(more, line: line, font: .italic, ink: .dim))
            line += 1
        }
        for body in text.body {
            rows.append(Row(body, line: line, font: bodyFont, ink: .text))
            line += 1
        }
        if let cut = text.cut {
            rows.append(Row("\u{2026} \(cut)", line: line, font: .italic, ink: .dim))
        }
        return rows
    }
}

public enum ConversationFont: Sendable {
    case regular
    case bold
    case italic
    case small
    case monospace
    case monospaceSmall
}

public enum ConversationInk: Sendable {
    case text
    case dim
    case tone
    case traffic(RuntimeEvent.Traffic.Kind)
    case source(Int)
}

extension RuntimeEvent.Traffic.Kind {
    public var arrow: String {
        switch self {
        case .opened: return "+"
        case .updated: return "~"
        case .sent: return "\u{2192}"
        case .received: return "\u{2190}"
        case .closed: return "\u{2212}"
        }
    }
}
