public enum EventStreamPosition: String, CaseIterable, Codable, Sendable {
    case bottom
    case right
    case window

    public var menuTitle: String {
        switch self {
        case .bottom: return "Bottom"
        case .right: return "Right"
        case .window: return "Separate Window"
        }
    }
}

public enum EventStreamMode: String, CaseIterable, Codable, Sendable {
    case list
    case conversations

    public var title: String {
        switch self {
        case .list: return "List"
        case .conversations: return "Conversations"
        }
    }
}

public enum EventStreamPlacement: Equatable, Sendable {
    case collapsed
    case bottom
    case right
    case window

    public init(position: EventStreamPosition, isCollapsed: Bool) {
        switch position {
        case .window: self = .window
        case _ where isCollapsed: self = .collapsed
        case .bottom: self = .bottom
        case .right: self = .right
        }
    }
}

public struct EventStreamShape: Equatable, Sendable {
    public let isStacked: Bool
    public let isNarrow: Bool

    public init(width: Double, height: Double) {
        isNarrow = width < Self.comfortableListWidth
        isStacked = width < Self.sideBySideWidth || width <= height * Self.stackedAspectRatio
    }

    public static func listShowsAllColumns(width: Double) -> Bool {
        width >= comfortableListWidth
    }

    public static let comfortableListWidth = 720.0
    public static let detailWidth = 420.0
    public static let rightDockMinimumWidth = 440.0
    public static let sideBySideWidth = comfortableListWidth + detailWidth
    public static let stackedAspectRatio = 1.25
}
