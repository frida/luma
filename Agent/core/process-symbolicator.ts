import type { SymbolicateResult } from "./symbolicate.js";

export class ProcessSymbolicator {
    #handle: CSTypeRef;

    static tracking(pid: number): ProcessSymbolicator {
        const handle = coreSymbolication().createWithPidFlagsAndNotification(pid, TRACK_DYLD_ACTIVITY, NULL);
        if (isNull(handle)) {
            throw new Error(`Unable to symbolicate process ${pid}`);
        }
        return new ProcessSymbolicator(handle);
    }

    static forCurrentTask(): ProcessSymbolicator {
        const machTaskSelf = Module.getGlobalExportByName("mach_task_self_").readU32();
        return new ProcessSymbolicator(coreSymbolication().createWithTask(machTaskSelf));
    }

    private constructor(handle: CSTypeRef) {
        this.#handle = handle;
    }

    dispose() {
        coreSymbolication().release(this.#handle);
    }

    symbolicate(hexAddress: string): SymbolicateResult | null {
        const cs = coreSymbolication();
        const address = uint64(hexAddress);

        const symbol = cs.getSymbolWithAddressAtTime(this.#handle, address, NOW);
        if (isNull(symbol)) {
            return null;
        }
        const name = cs.symbolGetName(symbol);
        if (name.isNull()) {
            return null;
        }

        const result: SymbolicateResult = {
            module: cs.symbolOwnerGetName(cs.symbolGetSymbolOwner(symbol)).readUtf8String()!,
            name: name.readUtf8String()!,
        };

        const [start] = cs.symbolGetRange(symbol);
        const offset = address.sub(start).toNumber();
        if (offset !== 0) {
            result.offset = offset;
        }

        this.#addSourceLocation(result, address);

        return result;
    }

    #addSourceLocation(result: SymbolicateResult, address: UInt64) {
        const cs = coreSymbolication();

        const info = cs.getSourceInfoWithAddressAtTime(this.#handle, address, NOW);
        if (isNull(info)) {
            return;
        }
        const line = cs.sourceInfoGetLineNumber(info);
        if (line === 0) {
            return;
        }

        result.file = cs.sourceInfoGetPath(info).readUtf8String()!;
        result.line = line;
        const column = cs.sourceInfoGetColumn(info);
        if (column !== 0) {
            result.column = column;
        }
    }
}

type CSTypeRef = [NativePointer, NativePointer];

type CoreSymbolication = ReturnType<typeof loadCoreSymbolication>;

let api: CoreSymbolication | null = null;

function coreSymbolication(): CoreSymbolication {
    api ??= loadCoreSymbolication();
    return api;
}

function loadCoreSymbolication() {
    const cs = Module.load("/System/Library/PrivateFrameworks/CoreSymbolication.framework/CoreSymbolication");
    const fn = <R extends NativeFunctionReturnType, A extends NativeFunctionArgumentType[] | []>(name: string, retType: R, argTypes: A) =>
        new NativeFunction(cs.getExportByName(name), retType, argTypes);
    const ref: ["pointer", "pointer"] = ["pointer", "pointer"];
    const range: ["uint64", "uint64"] = ["uint64", "uint64"];

    return {
        createWithPidFlagsAndNotification: fn("CSSymbolicatorCreateWithPidFlagsAndNotification", ref, ["int", "uint32", "pointer"]),
        createWithTask: fn("CSSymbolicatorCreateWithTask", ref, ["uint"]),
        release: fn("CSRelease", "void", [ref]),
        getSymbolWithAddressAtTime: fn("CSSymbolicatorGetSymbolWithAddressAtTime", ref, [ref, "uint64", "uint64"]),
        getSourceInfoWithAddressAtTime: fn("CSSymbolicatorGetSourceInfoWithAddressAtTime", ref, [ref, "uint64", "uint64"]),
        symbolGetName: fn("CSSymbolGetName", "pointer", [ref]),
        symbolGetRange: fn("CSSymbolGetRange", range, [ref]),
        symbolGetSymbolOwner: fn("CSSymbolGetSymbolOwner", ref, [ref]),
        symbolOwnerGetName: fn("CSSymbolOwnerGetName", "pointer", [ref]),
        sourceInfoGetPath: fn("CSSourceInfoGetPath", "pointer", [ref]),
        sourceInfoGetLineNumber: fn("CSSourceInfoGetLineNumber", "int", [ref]),
        sourceInfoGetColumn: fn("CSSourceInfoGetColumn", "int", [ref]),
    };
}

function isNull([data, obj]: CSTypeRef): boolean {
    return data.isNull() && obj.isNull();
}

const TRACK_DYLD_ACTIVITY = 1;
const NOW = uint64("0x8000000000000000");
const NULL = ptr(0);
