import Foundation
import GRDB

public struct ProjectUIState: Codable, Equatable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "project_ui_state"

    private var id = 1
    public var selectedItemJSON: String?
    public var collapsedSections: Set<SidebarSection>
    public var expandedPatternSources: Set<String>
    public var pharoSnippetsJSON: String?

    enum CodingKeys: String, CodingKey {
        case id
        case selectedItemJSON = "selected_item_json"
        case collapsedSections = "collapsed_sections"
        case expandedPatternSources = "expanded_pattern_sources"
        case pharoSnippetsJSON = "pharo_snippets_json"
    }

    public init(
        selectedItemJSON: String? = nil,
        collapsedSections: Set<SidebarSection> = [.chats],
        expandedPatternSources: Set<String> = [],
        pharoSnippetsJSON: String? = nil
    ) {
        self.selectedItemJSON = selectedItemJSON
        self.collapsedSections = collapsedSections
        self.expandedPatternSources = expandedPatternSources
        self.pharoSnippetsJSON = pharoSnippetsJSON
    }
}

public enum SidebarSection: String, Codable, Sendable {
    case missions
    case chats
    case patterns
    case sessions
    case customInstruments = "custom_instruments"
    case packages
}
