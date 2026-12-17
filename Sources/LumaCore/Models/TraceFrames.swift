import Foundation

enum TraceFrames {
    static let headerSize = 8
    static let storedFrameSize = 1 << 20

    struct Header {
        let rawSize: Int
        let blockSize: Int

        init(rawSize: Int, blockSize: Int) {
            self.rawSize = rawSize
            self.blockSize = blockSize
        }

        init(_ bytes: UnsafeRawBufferPointer) {
            rawSize = Int(UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: 0, as: UInt32.self)))
            blockSize = Int(UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: 4, as: UInt32.self)))
        }

        func append(to frames: inout Data) {
            withUnsafeBytes(of: UInt32(rawSize).littleEndian) { frames.append(contentsOf: $0) }
            withUnsafeBytes(of: UInt32(blockSize).littleEndian) { frames.append(contentsOf: $0) }
        }
    }

    static func packed(_ raw: Data) -> Data {
        raw.withUnsafeBytes { bytes in
            var frames = Data()
            var offset = 0
            while offset != bytes.count {
                let size = min(storedFrameSize, bytes.count - offset)
                let block = LZ4.compressed(UnsafeRawBufferPointer(rebasing: bytes[offset..<(offset + size)]))
                Header(rawSize: size, blockSize: block.count).append(to: &frames)
                frames.append(contentsOf: block)
                offset += size
            }
            return frames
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
