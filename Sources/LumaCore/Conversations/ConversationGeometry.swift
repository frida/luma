import Foundation

public struct ConversationGeometry: Sendable {
    public let line: Double
    public let column: Double
    public let gap: Double
    public let top: Double
    public let inset: Double
    public let ruler: Double
    public let heading: Double

    public init(textHeight: Double, digitWidth: Double, rulerTextWidth: Double, captionHeight: Double) {
        inset = 8
        gap = 16
        top = 8
        line = (textHeight + 3).rounded(.up)
        column = (digitWidth * Self.columnCharacters + 2 * inset).rounded()
        ruler = rulerTextWidth + 2 * inset
        heading = line + captionHeight + 10
    }

    public static let rulerSample = "00:00:00.000"
    public static let cornerRadius = 5.0
    public static let badgePadding = 5.0
    public static let badgeRadius = 4.0
    public static let closerGlyph = "\u{2715}"

    private static let columnCharacters = 44.0

    public var pitch: Double {
        column + gap
    }

    public func x(of column: Double) -> Double {
        gap + column * pitch
    }

    public func frame(of rect: ConversationRect) -> ConversationFrame {
        ConversationFrame(x: x(of: rect.x), y: top + rect.y * line, width: rect.width * pitch - gap, height: rect.height * line)
    }

    public func rect(of frame: ConversationFrame) -> ConversationRect {
        ConversationRect(x: (frame.x - gap) / pitch, y: (frame.y - top) / line, width: frame.width / pitch, height: frame.height / line)
    }

    public func point(at x: Double, _ y: Double) -> ConversationPoint {
        ConversationPoint(x: (x - gap) / pitch, y: (y - top) / line)
    }

    func isInGap(_ point: ConversationPoint) -> Bool {
        (point.x - point.x.rounded(.down)) * pitch >= column
    }
}

public struct ConversationFrame: Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var maxX: Double {
        x + width
    }

    public var maxY: Double {
        y + height
    }

    public var isEmpty: Bool {
        width <= 0 || height <= 0
    }
}

public struct ConversationSize: Equatable, Sendable {
    public let width: Double
    public let height: Double

    public init(width: Double, height: Double) {
        self.width = width
        self.height = height
    }
}

public struct ConversationScroll: Equatable, Sendable {
    public let x: Double?
    public let y: Double
}
