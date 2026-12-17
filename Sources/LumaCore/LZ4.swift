import CLZ4

enum LZ4 {
    static func compressed(_ source: UnsafeRawBufferPointer) -> [UInt8] {
        let capacity = Int(LZ4_compressBound(Int32(source.count)))
        return [UInt8](unsafeUninitializedCapacity: capacity) { block, size in
            size = Int(LZ4_compress_default(source.baseAddress, block.baseAddress, Int32(source.count), Int32(capacity)))
        }
    }

    static func decompress(_ block: UnsafeRawBufferPointer, into destination: UnsafeMutableRawBufferPointer) {
        LZ4_decompress_safe(block.baseAddress, destination.baseAddress, Int32(block.count), Int32(destination.count))
    }
}
