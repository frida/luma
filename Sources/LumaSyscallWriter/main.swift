import Foundation

let arguments = CommandLine.arguments
guard arguments.count == 3 else {
    fail("usage: LumaSyscallWriter <signatures.json> <output>")
}
let input = URL(fileURLWithPath: arguments[1])
let output = URL(fileURLWithPath: arguments[2])

guard let signatures = try? Data(contentsOf: input) else {
    fail("could not read \(input.path)")
}
guard (try? JSONSerialization.jsonObject(with: signatures)) != nil else {
    fail("\(input.path) is not valid JSON")
}

let source = """
    import Foundation

    enum GeneratedSyscallSignatures {
        static let json = Data(base64Encoded: "\(signatures.base64EncodedString())")!
    }

    """

let written = try? String(contentsOf: output, encoding: .utf8)
if written != source {
    try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
    try source.write(to: output, atomically: true, encoding: .utf8)
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("\(message)\n".utf8))
    exit(1)
}
