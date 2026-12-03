import { TraceBuffer, TraceBufferReader } from "frida-itrace";
import { ProcessSymbolicator } from "../core/process-symbolicator.js";

const readers = new Map<string, TraceBufferReader>();
const symbolicators = new Map<number, ProcessSymbolicator>();

rpc.exports = {
    openBuffer(sessionId: string, location: string) {
        const buffer = TraceBuffer.open(location);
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

    dispose() {
        for (const symbolicator of symbolicators.values()) {
            symbolicator.dispose();
        }
        symbolicators.clear();
    },
};
