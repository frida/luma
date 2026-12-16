import Foundation

/// What a stored blob holds, so one file store keeps trace captures beside a
/// Pharo result's Fuel and its snapshot rather than a store per kind.
public enum BlobKind: String, Sendable, Codable, CaseIterable {
    case trace
    case traceIndex = "trace_index"
    case pharoFuel = "pharo_fuel"
    case pharoSnapshot = "pharo_snapshot"
    case viewState = "view_state"
}

/// A file-backed blob store keyed by id and kind. The three-tier load in
/// `Engine` -- live pending, this store, then a paginated fetch -- reads
/// through it.
public final class BlobStore: Sendable {
    private let directory: URL

    private static let writes = DispatchQueue(label: "luma.blob-store")

    public static func settle() {
        writes.sync {}
    }

    public init(directory: URL) throws {
        self.directory = directory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    public func write(_ data: Data, id: UUID, kind: BlobKind) throws {
        Self.settle()
        try data.write(to: url(id: id, kind: kind), options: .atomic)
    }

    public func write(_ bytes: SharedBytes, id: UUID, kind: BlobKind) {
        let destination = url(id: id, kind: kind)
        Self.writes.async {
            bytes.withUnsafeBytes { held in
                try? Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: held.baseAddress!), count: held.count, deallocator: .none)
                    .write(to: destination, options: .atomic)
            }
        }
    }

    public func appender(id: UUID, kind: BlobKind, mode: BlobAppendMode) throws -> BlobAppender {
        Self.settle()
        let destination = url(id: id, kind: kind)
        if mode == .truncating || !FileManager.default.fileExists(atPath: destination.path) {
            FileManager.default.createFile(atPath: destination.path, contents: nil)
        }
        return try BlobAppender(url: destination)
    }

    public func reader(id: UUID, kind: BlobKind) throws -> BlobReader {
        Self.settle()
        return try BlobReader(url: url(id: id, kind: kind))
    }

    public func load(id: UUID, kind: BlobKind) throws -> Data {
        Self.settle()
        return try Data(contentsOf: url(id: id, kind: kind), options: .mappedIfSafe)
    }

    public func map(id: UUID, kind: BlobKind) throws -> SharedBytes {
        Self.settle()
        return try SharedBytes(mapping: url(id: id, kind: kind))
    }

    public func exists(id: UUID, kind: BlobKind) -> Bool {
        Self.settle()
        return FileManager.default.fileExists(atPath: url(id: id, kind: kind).path)
    }

    public func size(id: UUID, kind: BlobKind) -> Int? {
        Self.settle()
        let path = url(id: id, kind: kind).path
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path) else { return nil }
        return attrs[.size] as? Int
    }

    public func delete(id: UUID, kind: BlobKind) {
        let doomed = url(id: id, kind: kind)
        Self.writes.async {
            try? FileManager.default.removeItem(at: doomed)
        }
    }

    public func deleteAll() {
        Self.writes.sync {
            try? FileManager.default.removeItem(at: directory)
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
    }

    /// A trace keeps its bare-id name so captures written before the store was
    /// generalized still load; the other kinds tag the file so they sit beside
    /// it without colliding.
    private func url(id: UUID, kind: BlobKind) -> URL {
        switch kind {
        case .trace:
            return directory.appendingPathComponent("\(id.uuidString).bin")
        default:
            return directory.appendingPathComponent("\(id.uuidString).\(kind.rawValue).bin")
        }
    }
}

public enum BlobAppendMode: Sendable {
    case truncating
    case continuing
}

public final class BlobAppender: Sendable {
    private let handle: FileHandle

    init(url: URL) throws {
        handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
    }

    public func append(_ data: Data) throws {
        try handle.write(contentsOf: data)
    }

    public func close() throws {
        try handle.close()
    }
}

public final class BlobReader: Sendable {
    private let descriptor: Int32

    init(url: URL) throws {
        descriptor = open(url.path, O_RDONLY)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno)!) }
    }

    deinit {
        close(descriptor)
    }

    public var size: Int {
        var status = stat()
        fstat(descriptor, &status)
        return Int(status.st_size)
    }

    public func read(_ range: Range<Int>) -> Data {
        var data = Data(count: range.count)
        let count = data.withUnsafeMutableBytes { read(into: $0, at: range.lowerBound) }
        data.count = count
        return data
    }

    public func read(into buffer: UnsafeMutableRawBufferPointer, at offset: Int) -> Int {
        var total = 0
        while total < buffer.count {
            let destination = buffer.baseAddress! + total
            let length = buffer.count - total
            #if os(Windows)
            _ = lseek(descriptor, off_t(offset + total), SEEK_SET)
            let count = Int(_read(descriptor, destination, UInt32(length)))
            #else
            let count = pread(descriptor, destination, length, off_t(offset + total))
            #endif
            guard count > 0 else { break }
            total += count
        }
        return total
    }
}
