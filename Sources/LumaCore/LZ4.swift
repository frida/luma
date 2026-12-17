import CLZ4

enum LZ4 {
    static func decompress(_ block: UnsafeRawBufferPointer, into destination: UnsafeMutableRawBufferPointer) {
        LZ4_decompress_safe(block.baseAddress, destination.baseAddress, Int32(block.count), Int32(destination.count))
    }
}
