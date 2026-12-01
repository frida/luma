import Foundation

public struct ConversationPalette: Equatable, Sendable {
    public let text: ConversationColor
    public let dim: ConversationColor
    public let accent: ConversationColor
    public let sent: ConversationColor
    public let received: ConversationColor
    public let warning: ConversationColor
    public let error: ConversationColor
    public let card: ConversationColor
    public let note: ConversationColor
    public let lane: ConversationColor
    public let bandLine: ConversationColor
    public let hoverLink: ConversationColor
    public let margin: ConversationColor
    public let rule: ConversationColor
    public let minimapBorder: ConversationColor
    public let sources: [ConversationColor]

    public init(foreground: ConversationColor, accent: ConversationColor, appearance: ConversationAppearance) {
        text = foreground
        dim = foreground.with(alpha: 0.55)
        self.accent = accent
        sent = ConversationColor(hex: EventPalette.sent).mixed(with: foreground, by: 0.2)
        warning = ConversationColor(hex: EventPalette.warning)
        error = ConversationColor(hex: EventPalette.error)
        lane = foreground.with(alpha: 0.025)
        bandLine = foreground.with(alpha: 0.06)
        hoverLink = accent.with(alpha: 0.5)
        margin = foreground.with(alpha: Self.marginAlpha)
        rule = foreground.with(alpha: Self.ruleAlpha)
        minimapBorder = foreground.with(alpha: Self.minimapBorderAlpha)
        sources = EventPalette.sources.map(ConversationColor.init(hex:))
        switch appearance {
        case .light:
            received = ConversationColor(hex: "#1b8553")
            card = ConversationColor(red: 1, green: 1, blue: 1, alpha: 0.9)
            note = ConversationColor(red: 0.97, green: 0.97, blue: 0.98, alpha: 0.95)
        case .dark:
            received = ConversationColor(hex: "#78e9ab")
            card = ConversationColor(red: 1, green: 1, blue: 1, alpha: 0.03)
            note = ConversationColor(red: 0.2, green: 0.2, blue: 0.22, alpha: 0.9)
        }
    }

    public static let marginAlpha = 0.035
    public static let ruleAlpha = 0.12
    public static let minimapBorderAlpha = 0.18

    public func tone(_ tone: ConversationTone) -> ConversationColor {
        switch tone {
        case .request: return sent
        case .response: return received
        case .notification, .event: return dim
        case .warning: return warning
        case .error: return error
        }
    }

    public func ink(_ ink: ConversationInk, tone: ConversationColor) -> ConversationColor {
        switch ink {
        case .text: return text
        case .dim: return dim
        case .tone: return tone
        case .traffic(let kind): return traffic(kind)
        case .source(let index): return sources[index]
        }
    }

    public func traffic(_ kind: RuntimeEvent.Traffic.Kind) -> ConversationColor {
        switch kind {
        case .sent: return sent
        case .received: return received
        case .opened, .updated, .closed: return dim
        }
    }
}

public enum ConversationAppearance: Sendable {
    case light
    case dark
}

public enum EventPalette {
    public static let sources = ["#1f77b4", "#ff7f0e", "#2ca02c", "#d62728", "#9467bd", "#8c564b", "#e377c2", "#17becf"]
    public static let sourceBadgeAlpha = 0.18
    public static let error = "#c01c28"
    public static let warning = "#c64600"
    public static let sent = "#5e7ea8"
}

public struct ConversationColor: Equatable, Sendable {
    public let red: Double
    public let green: Double
    public let blue: Double
    public let alpha: Double

    public init(red: Double, green: Double, blue: Double, alpha: Double) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    public init(hex: String) {
        let value = UInt32(hex.dropFirst(), radix: 16)!
        self.init(
            red: Double((value >> 16) & 0xff) / 255, green: Double((value >> 8) & 0xff) / 255, blue: Double(value & 0xff) / 255, alpha: 1)
    }

    public func with(alpha: Double) -> ConversationColor {
        ConversationColor(red: red, green: green, blue: blue, alpha: self.alpha * alpha)
    }

    public func mixed(with other: ConversationColor, by fraction: Double) -> ConversationColor {
        ConversationColor(
            red: red + (other.red - red) * fraction, green: green + (other.green - green) * fraction,
            blue: blue + (other.blue - blue) * fraction, alpha: alpha + (other.alpha - alpha) * fraction)
    }
}
