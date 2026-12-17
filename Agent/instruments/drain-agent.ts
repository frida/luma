import { TraceBuffer, TraceBufferReader } from "frida-itrace";
import { ProcessSymbolicator } from "../core/process-symbolicator.js";

const DRAIN_CHUNK_SIZE = 16 * 1024 * 1024;
const MAX_CHUNKS_PER_DRAIN = 4;
const DRAIN_REPLY_BUDGET = 4 * 1024 * 1024;
const FRAME_HEADER_SIZE = 8;
const COMPRESSION_LZ4_RAW = 0x101;

const readers = new Map<string, TraceBufferReader>();
const trackedTargets = new Set<number>();
const symbolicators = new Map<number, ProcessSymbolicator>();
let cachedSharedCache: SharedCache | null = null;
let cachedFrameEncoder: FrameEncoder | null = null;

rpc.exports = {
    openBuffer(sessionId: string, location: string) {
        const buffer = TraceBuffer.open(location);
        trackedTargets.add(JSON.parse(location).pid);
        readers.set(sessionId, new TraceBufferReader(buffer, { chunkSize: DRAIN_CHUNK_SIZE }));
    },

    drain(sessionId: string): ArrayBuffer | null {
        const reader = readers.get(sessionId);
        if (reader === undefined) {
            return null;
        }
        const encoder = frameEncoder();
        let chunks = 0;
        while (chunks !== MAX_CHUNKS_PER_DRAIN && encoder.hasRoomForChunk()) {
            const chunk = reader.read();
            if (chunk.byteLength === 0) {
                break;
            }
            encoder.append(chunk);
            chunks++;
        }
        return encoder.takeFrames();
    },

    getLost(sessionId: string): number {
        return readers.get(sessionId)?.lost ?? 0;
    },

    close(sessionId: string) {
        readers.delete(sessionId);
    },

    trackSymbols(pid: number) {
        if (!symbolicators.has(pid)) {
            symbolicators.set(pid, ProcessSymbolicator.tracking(pid));
        }
    },

    symbolicate(pid: number, addresses: string[]) {
        const symbolicator = symbolicators.get(pid)!;
        return addresses.map(address => symbolicator.symbolicate(address));
    },

    untrackSymbols(pid: number) {
        symbolicators.get(pid)!.dispose();
        symbolicators.delete(pid);
    },

    moduleBase(name: string): string | null {
        return Process.findModuleByName(name)?.base.toString() ?? null;
    },

    readSharedCache(address: string, size: number): ArrayBuffer | null {
        const start = ptr(address);
        if (!sharedCache().contains(start, size)) {
            return null;
        }
        try {
            return start.readByteArray(size);
        } catch {
            return null;
        }
    },

    dispose() {
        for (const symbolicator of symbolicators.values()) {
            symbolicator.dispose();
        }
        symbolicators.clear();
        for (const pid of trackedTargets) {
            TraceBuffer.forgetTarget(pid);
        }
        trackedTargets.clear();
    },
};

function frameEncoder(): FrameEncoder {
    cachedFrameEncoder ??= new FrameEncoder();
    return cachedFrameEncoder;
}

class FrameEncoder {
    #capacity = DRAIN_REPLY_BUDGET + FRAME_HEADER_SIZE + worstCaseBlockSize(DRAIN_CHUNK_SIZE);
    #frames = Memory.alloc(this.#capacity);
    #size = 0;
    #scratch: NativePointer;
    #encode: NativeFunction<number | UInt64, [NativePointer, number, NativePointer, number, NativePointer, number]>;

    constructor() {
        const compression = Module.load("/usr/lib/libcompression.dylib");
        const scratchSize = new NativeFunction(compression.getExportByName("compression_encode_scratch_buffer_size"), "size_t", ["int"]);
        this.#scratch = Memory.alloc(Number(scratchSize(COMPRESSION_LZ4_RAW)));
        this.#encode = new NativeFunction(compression.getExportByName("compression_encode_buffer"), "size_t",
            ["pointer", "size_t", "pointer", "size_t", "pointer", "int"]);
    }

    hasRoomForChunk(): boolean {
        return this.#size < DRAIN_REPLY_BUDGET;
    }

    append(chunk: ArrayBuffer) {
        const frame = this.#frames.add(this.#size);
        const block = frame.add(FRAME_HEADER_SIZE);
        const room = this.#capacity - this.#size - FRAME_HEADER_SIZE;
        const blockSize = Number(this.#encode(block, room, chunk.unwrap(), chunk.byteLength, this.#scratch, COMPRESSION_LZ4_RAW));
        frame.writeU32(chunk.byteLength);
        frame.add(4).writeU32(blockSize);
        this.#size += FRAME_HEADER_SIZE + blockSize;
    }

    takeFrames(): ArrayBuffer | null {
        if (this.#size === 0) {
            return null;
        }
        const frames = this.#frames.readByteArray(this.#size);
        this.#size = 0;
        return frames;
    }
}

function worstCaseBlockSize(size: number): number {
    return size + Math.ceil(size / 255) + 16;
}

function sharedCache(): SharedCache {
    cachedSharedCache ??= locateSharedCache();
    return cachedSharedCache;
}

function locateSharedCache(): SharedCache {
    const getRange = new NativeFunction(Module.getGlobalExportByName("_dyld_get_shared_cache_range"), "pointer", ["pointer"]);
    const sizeBuf = Memory.alloc(Process.pointerSize);
    const base = getRange(sizeBuf);
    const end = base.add(sizeBuf.readPointer());
    return {
        contains(start: NativePointer, size: number) {
            return start.compare(base) >= 0 && start.add(size).compare(end) <= 0;
        },
    };
}

interface SharedCache {
    contains(start: NativePointer, size: number): boolean;
}
