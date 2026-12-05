import Foundation

enum SyscallSignatureCatalog {
    struct Definition: Sendable {
        let name: String
        let arguments: [Argument]
    }

    struct Argument: Sendable, Decodable {
        let type: String
        let name: String
    }

    static let darwinMachTraps: [Int: Definition] = keyed(tables.darwin.machTraps) { -$0.nr }
    static let darwinBSD: [Int: Definition] = keyed(tables.darwin.bsd) { $0.nr }
    static let linuxX64: [Int: Definition] = keyed(tables.linuxX64) { $0.nr }
    static let linuxArm64: [Int: Definition] = keyed(tables.linuxArm64) { $0.nr }

    private static func keyed(_ signatures: [Signature], by key: (Signature) -> Int) -> [Int: Definition] {
        Dictionary(signatures.map { (key($0), Definition(name: $0.name, arguments: $0.args)) }) { first, _ in first }
    }

    private struct Signature: Decodable {
        let nr: Int
        let name: String
        let args: [Argument]
    }

    private struct Tables: Decodable {
        let darwin: Darwin
        let linuxX64: [Signature]
        let linuxArm64: [Signature]

        struct Darwin: Decodable {
            let machTraps: [Signature]
            let bsd: [Signature]
        }

        enum CodingKeys: String, CodingKey {
            case darwin
            case linuxX64 = "linux-x64"
            case linuxArm64 = "linux-arm64"
        }
    }

    private struct Root: Decodable {
        let tables: Tables
    }

    private static let tables = (try! JSONDecoder().decode(Root.self, from: GeneratedSyscallSignatures.json)).tables
}
