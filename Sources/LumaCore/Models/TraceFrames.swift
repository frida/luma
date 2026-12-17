import Foundation

enum TraceFrames {
    static let headerSize = 8

    struct Header {
        let rawSize: Int
        let blockSize: Int

        init(_ bytes: UnsafeRawBufferPointer) {
            rawSize = Int(UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: 0, as: UInt32.self)))
            blockSize = Int(UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: 4, as: UInt32.self)))
        }
    }

    static func unpacked(_ frames: [UInt8]) -> [[UInt8]] {
        frames.withUnsafeBytes { bytes in
            var chunks: [[UInt8]] = []
            var offset = 0
            while offset != bytes.count {
                let header = Header(UnsafeRawBufferPointer(rebasing: bytes[offset...]))
                let block = offset + headerSize
                chunks.append(unpacked(UnsafeRawBufferPointer(rebasing: bytes[block..<(block + header.blockSize)]), rawSize: header.rawSize))
                offset = block + header.blockSize
            }
            return chunks
        }
    }

    private static func unpacked(_ block: UnsafeRawBufferPointer, rawSize: Int) -> [UInt8] {
        [UInt8](unsafeUninitializedCapacity: rawSize) { chunk, size in
            LZ4.decompress(block, into: UnsafeMutableRawBufferPointer(chunk))
            size = rawSize
        }
    }
}
