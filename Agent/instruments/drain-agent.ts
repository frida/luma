import { TraceBuffer, TraceBufferReader } from "frida-itrace";
import { ProcessSymbolicator } from "../core/process-symbolicator.js";

const readers = new Map<string, TraceBufferReader>();
const trackedTargets = new Set<number>();
const symbolicators = new Map<number, ProcessSymbolicator>();
let cachedSharedCache: SharedCache | null = null;

rpc.exports = {
    openBuffer(sessionId: string, location: string) {
        const buffer = TraceBuffer.open(location);
        trackedTargets.add(JSON.parse(location).pid);
        readers.set(sessionId, new TraceBufferReader(buffer));
    },

    drain(sessionId: string): ArrayBuffer | null {
        const reader = readers.get(sessionId);
        if (reader === undefined) {
            return null;
        }
        const chunk = reader.read();
        return chunk.byteLength > 0 ? chunk : null;
    },

    getLost(sessionId: string): number {
        return readers.get(sessionId)?.lost ?? 0;
    },

    close(sessionId: string): ArrayBuffer | null {
        const reader = readers.get(sessionId);
        if (reader === undefined) {
            return null;
        }
        const chunk = reader.read();
        readers.delete(sessionId);
        return chunk.byteLength > 0 ? chunk : null;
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
