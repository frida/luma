import Foundation
import GRDB

#if canImport(CryptoKit)
    import CryptoKit
#else
    import Crypto
#endif

public struct ObjectChat: Codable, Equatable, Identifiable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "object_chat"

    public var id: UUID
    public var title: String?
    public var subject: Subject
    public var sessionID: UUID?
    public var editors: [Author]
    public var createdAt: Date
    public var updatedAt: Date

    public var creator: Author? { editors.first }

    public enum Subject: Codable, Sendable, Equatable {
        case project
        case instruction(sessionID: UUID, anchor: AddressAnchor)
        case object(origin: Origin, label: String, source: String?, className: String, printString: String, snapshot: PharoSnapshot?)
        case trace(sessionID: UUID, traceID: UUID)
        case traceInstruction(sessionID: UUID, traceID: UUID, address: UInt64)

        enum CodingKeys: String, CodingKey, CaseIterable {
            case project
            case instruction
            case object
            case trace
            case traceInstruction = "trace_instruction"
        }

        enum InstructionCodingKeys: String, CodingKey {
            case sessionID = "session_id"
            case anchor
        }

        enum ObjectCodingKeys: String, CodingKey {
            case origin
            case label
            case source
            case className = "class_name"
            case printString = "print_string"
            case snapshot
        }

        enum TraceCodingKeys: String, CodingKey {
            case sessionID = "session_id"
            case traceID = "trace_id"
        }

        enum TraceInstructionCodingKeys: String, CodingKey {
            case sessionID = "session_id"
            case traceID = "trace_id"
            case address
        }

        public var sessionID: UUID? {
            switch self {
            case .project:
                nil
            case .instruction(let sessionID, _), .trace(let sessionID, _), .traceInstruction(let sessionID, _, _):
                sessionID
            case .object(let origin, _, _, _, _, _):
                origin.sessionID
            }
        }

        public var traceID: UUID? {
            switch self {
            case .trace(_, let traceID), .traceInstruction(_, let traceID, _):
                traceID
            case .project, .instruction, .object:
                nil
            }
        }

        public init(from decoder: Decoder) throws {
            let (c, kind) = try decoder.soleKey(CodingKeys.self, of: "a chat's subject")
            switch kind {
            case .project:
                self = .project
            case .instruction:
                let instruction = try c.strictlyNested(InstructionCodingKeys.self, forKey: .instruction)
                self = .instruction(
                    sessionID: try instruction.decode(UUID.self, forKey: .sessionID),
                    anchor: try instruction.decode(AddressAnchor.self, forKey: .anchor))
            case .object:
                let object = try c.strictlyNested(ObjectCodingKeys.self, forKey: .object)
                self = .object(
                    origin: try object.decode(Origin.self, forKey: .origin),
                    label: try object.decode(String.self, forKey: .label),
                    source: try object.decodeIfPresent(String.self, forKey: .source),
                    className: try object.decode(String.self, forKey: .className),
                    printString: try object.decode(String.self, forKey: .printString),
                    snapshot: try object.decodeIfPresent(PharoSnapshot.self, forKey: .snapshot))
            case .trace:
                let trace = try c.strictlyNested(TraceCodingKeys.self, forKey: .trace)
                self = .trace(sessionID: try trace.decode(UUID.self, forKey: .sessionID), traceID: try trace.decode(UUID.self, forKey: .traceID))
            case .traceInstruction:
                let instruction = try c.strictlyNested(TraceInstructionCodingKeys.self, forKey: .traceInstruction)
                self = .traceInstruction(
                    sessionID: try instruction.decode(UUID.self, forKey: .sessionID),
                    traceID: try instruction.decode(UUID.self, forKey: .traceID),
                    address: try HexAddress.decode(.address, from: instruction))
            }
        }

        public func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            switch self {
            case .project:
                _ = container.nestedContainer(keyedBy: CodingKeys.self, forKey: .project)
            case .instruction(let sessionID, let anchor):
                var instruction = container.nestedContainer(keyedBy: InstructionCodingKeys.self, forKey: .instruction)
                try instruction.encode(sessionID, forKey: .sessionID)
                try instruction.encode(anchor, forKey: .anchor)
            case .object(let origin, let label, let source, let className, let printString, let snapshot):
                var object = container.nestedContainer(keyedBy: ObjectCodingKeys.self, forKey: .object)
                try object.encode(origin, forKey: .origin)
                try object.encode(label, forKey: .label)
                try object.encodeIfPresent(source, forKey: .source)
                try object.encode(className, forKey: .className)
                try object.encode(printString, forKey: .printString)
                try object.encodeIfPresent(snapshot, forKey: .snapshot)
            case .trace(let sessionID, let traceID):
                var trace = container.nestedContainer(keyedBy: TraceCodingKeys.self, forKey: .trace)
                try trace.encode(sessionID, forKey: .sessionID)
                try trace.encode(traceID, forKey: .traceID)
            case .traceInstruction(let sessionID, let traceID, let address):
                var instruction = container.nestedContainer(keyedBy: TraceInstructionCodingKeys.self, forKey: .traceInstruction)
                try instruction.encode(sessionID, forKey: .sessionID)
                try instruction.encode(traceID, forKey: .traceID)
                try instruction.encode(HexAddress.string(address), forKey: .address)
            }
        }
    }

    public enum Origin: Codable, Sendable, Equatable {
        case snippet(snippetID: UUID)
        case notebookEntry(entryID: UUID)
        case instrumentView(instanceID: UUID, widget: String, sessionID: UUID)
        case chat(chatID: UUID, objectID: String)

        enum CodingKeys: String, CodingKey {
            case snippet
            case notebookEntry = "notebook_entry"
            case instrumentView = "instrument_view"
            case chat
        }

        enum SnippetCodingKeys: String, CodingKey {
            case snippetID = "snippet_id"
        }

        enum NotebookEntryCodingKeys: String, CodingKey {
            case entryID = "entry_id"
        }

        enum InstrumentViewCodingKeys: String, CodingKey {
            case instanceID = "instance_id"
            case widget
            case sessionID = "session_id"
        }

        enum ChatCodingKeys: String, CodingKey {
            case chatID = "chat_id"
            case objectID = "object_id"
        }

        public var sessionID: UUID? {
            if case .instrumentView(_, _, let sessionID) = self { return sessionID }
            return nil
        }
    }

    enum CodingKeys: String, CodingKey {
        case id
        case title
        case subject
        case sessionID = "session_id"
        case editors
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }

    public static let soloConversationID = conversationID(named: "luma:project:conversation")

    public static func conversationID(ofLab labID: String) -> UUID {
        conversationID(named: "luma:lab:\(labID):conversation")
    }

    private static func conversationID(named name: String) -> UUID {
        let namespace = withUnsafeBytes(of: urlNamespace.uuid) { Array($0) }
        var digest = Array(Insecure.SHA1.hash(data: Data(namespace + Array(name.utf8))).prefix(16))
        digest[6] = (digest[6] & 0x0F) | 0x50
        digest[8] = (digest[8] & 0x3F) | 0x80
        return UUID(
            uuid: (
                digest[0], digest[1], digest[2], digest[3], digest[4], digest[5], digest[6], digest[7],
                digest[8], digest[9], digest[10], digest[11], digest[12], digest[13], digest[14], digest[15]
            ))
    }

    private static let urlNamespace = UUID(uuidString: "6BA7B811-9DAD-11D1-80B4-00C04FD430C8")!

    public init(id: UUID = UUID(), title: String?, subject: Subject, editors: [Author]) {
        let now = Date()
        self.id = id
        self.title = title
        self.subject = subject
        self.sessionID = subject.sessionID
        self.editors = editors
        self.createdAt = now
        self.updatedAt = now
    }
}
