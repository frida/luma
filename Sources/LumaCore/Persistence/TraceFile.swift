import Foundation

public final class TraceFile: @unchecked Sendable {
    private let blob: BlobReader
    private let lock = NSLock()
    private var frames: [Frame] = []
    private var scannedBlobSize = 0
    private var lastUnpacked: (frame: Frame, bytes: [UInt8])?

    private struct Frame: Equatable {
        let start: Int
        let size: Int
        let blockOffset: Int
        let blockSize: Int

        var end: Int { start + size }
    }

    public init(_ blob: BlobReader) {
        self.blob = blob
    }

    public var size: Int {
        lock.withLock {
            scanNewFrames()
            return frames.last?.end ?? 0
        }
    }

    public func read(_ range: Range<Int>) -> Data {
        var data = Data(count: range.count)
        let count = data.withUnsafeMutableBytes { read(into: $0, at: range.lowerBound) }
        data.count = count
        return data
    }

    public func read(into buffer: UnsafeMutableRawBufferPointer, at offset: Int) -> Int {
        var total = 0
        for frame in frames(holding: offset..<(offset + buffer.count)) {
            let wanted = max(frame.start, offset)..<min(frame.end, offset + buffer.count)
            let destination = UnsafeMutableRawBufferPointer(rebasing: buffer[(wanted.lowerBound - offset)..<(wanted.upperBound - offset)])
            if wanted.count == frame.size {
                unpack(frame, into: destination)
            } else {
                unpacked(frame).withUnsafeBytes { bytes in
                    destination.copyMemory(from: UnsafeRawBufferPointer(rebasing: bytes[(wanted.lowerBound - frame.start)..<(wanted.upperBound - frame.start)]))
                }
            }
            total += wanted.count
        }
        return total
    }

    private func frames(holding range: Range<Int>) -> ArraySlice<Frame> {
        lock.withLock {
            if range.upperBound > (frames.last?.end ?? 0) {
                scanNewFrames()
            }
            let first = frames.partitioningIndex { $0.end > range.lowerBound }
            let last = frames.partitioningIndex { $0.start >= range.upperBound }
            return frames[first..<last]
        }
    }

    private func scanNewFrames() {
        let blobSize = blob.size
        var header = [UInt8](repeating: 0, count: TraceFrames.headerSize)
        while scannedBlobSize + TraceFrames.headerSize <= blobSize {
            _ = header.withUnsafeMutableBytes { blob.read(into: $0, at: scannedBlobSize) }
            let sizes = header.withUnsafeBytes(TraceFrames.Header.init)
            let blockOffset = scannedBlobSize + TraceFrames.headerSize
            guard blockOffset + sizes.blockSize <= blobSize else { break }
            frames.append(Frame(start: frames.last?.end ?? 0, size: sizes.rawSize, blockOffset: blockOffset, blockSize: sizes.blockSize))
            scannedBlobSize = blockOffset + sizes.blockSize
        }
    }

    private func unpacked(_ frame: Frame) -> [UInt8] {
        lock.withLock {
            if let lastUnpacked, lastUnpacked.frame == frame {
                return lastUnpacked.bytes
            }
            let bytes = [UInt8](unsafeUninitializedCapacity: frame.size) { bytes, size in
                unpack(frame, into: UnsafeMutableRawBufferPointer(bytes))
                size = frame.size
            }
            lastUnpacked = (frame, bytes)
            return bytes
        }
    }

    private func unpack(_ frame: Frame, into destination: UnsafeMutableRawBufferPointer) {
        withUnsafeTemporaryAllocation(byteCount: frame.blockSize, alignment: 1) { block in
            _ = blob.read(into: block, at: frame.blockOffset)
            LZ4.decompress(UnsafeRawBufferPointer(block), into: destination)
        }
    }
}
