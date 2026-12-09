import Foundation

public struct TraceRegisterSample: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var address: AddressAnchor
    public var registers: [String]
    public var label: String?

    public init(id: UUID = UUID(), address: AddressAnchor, registers: [String] = [], label: String? = nil) {
        self.id = id
        self.address = address
        self.registers = registers
        self.label = label
    }

    public var title: String {
        label ?? "Registers \(summary)"
    }

    public var summary: String {
        registers.joined(separator: ", ")
    }

    public static func registers(forArchitecture arch: String) -> [String] {
        let sampleable = TraceSample.registers(forArchitecture: arch).filter { $0 != "pc" && $0 != "rip" }
        return arch == "arm64" ? sampleable + ["nzcv"] : sampleable
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case address
        case registers
        case label
    }

    public init(from decoder: Decoder) throws {
        try decoder.refuseUnknownKeys(CodingKeys.self)
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        address = try c.decode(AddressAnchor.self, forKey: .address)
        registers = try c.decode([String].self, forKey: .registers)
        label = try c.decodeIfPresent(String.self, forKey: .label)
    }

    var agentJSON: JSONObject {
        [
            "id": id.uuidString,
            "address": address.toJSON(),
            "label": label ?? NSNull(),
            "title": title,
            "registers": registers,
        ]
    }
}

public struct TraceRegisterSampleProposal: Identifiable, Sendable {
    public let id = UUID()
    public let sample: TraceRegisterSample
    public let registers: [String]
}
