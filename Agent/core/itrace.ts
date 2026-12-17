import {
    TraceBuffer,
    TraceBufferReader,
    TraceSession,
    type BranchOutcome,
    type MemorySampleSpec,
    type OverrunPolicy,
    type PatchSpec,
    type RegisterRecording,
    type RegisterSampleSpec,
    type SampleRead,
    type SampleSource,
    type ScopeExecution,
    type ScopeSelection,
    type ScopeTarget,
    type TraceScope,
    type TraceStrategy,
} from "frida-itrace";
import { anchorModuleName, resolveAnchor, type AnchorJSON } from "./resolver.js";

export type Origin =
    | { kind: "functionCall"; hookId: string; callIndex: number }
    | ThreadOrigin;

export interface ThreadOrigin {
    kind: "thread";
    threadId: number;
    threadName: string | null;
}

export type DrainMode = "system" | "in-agent";

export type PostMessage = (type: string, payload: object, data?: ArrayBuffer | null) => void;

export interface TraceOptions {
    sessionId: string;
    origin: Origin;
    target: TraceStrategy;
    post: PostMessage;
    buffer: BufferOptions;
    scope: ScopeOptions | null;
    registers: RegisterRecording;
    probes: ProbeOptions;
    maxBytes?: number;
}

export type StartOptions = Pick<TraceOptions, "buffer" | "scope" | "registers">;

export interface BufferOptions {
    capacity: number;
    overrun: OverrunPolicy;
}

export interface ScopeOptions {
    selection: ScopeSelection;
    targets: ScopeTargetOptions[];
    execution: ScopeExecution;
}

export type ScopeTargetOptions =
    | { type: "module"; name: string }
    | { type: "range"; start: AnchorJSON; size: number };

export interface ProbeOptions {
    registerSamples: RegisterSampleOptions[];
    samples: SampleOptions[];
    patches: PatchOptions[];
}

export interface RegisterSampleOptions {
    id: string;
    address: AnchorJSON;
    label: string | null;
    title: string;
    registers: string[];
}

export type SampleOptions = SampleSiteOptions & {
    id: string;
    origin: SampleOrigin;
    label: string | null;
    title: string;
    source: SampleSource;
    read: SampleRead;
    when: { register: string; equals: string }[];
};

export type SampleSiteOptions =
    | { address: AnchorJSON }
    | { site: "syscalls" };

export type SampleOrigin =
    | { setup: string }
    | { syscallArgument: number };

export interface PatchOptions {
    id: string;
    target: PatchTargetOptions;
    label: string | null;
    title: string;
    patch: PatchKindOptions;
}

export type PatchTargetOptions =
    | { type: "at"; anchor: AnchorJSON }
    | { type: "region-relative"; anchor: AnchorJSON; source: SampleSource; delta: number };

export type PatchKindOptions =
    | { type: "set-register"; register: string; value: string }
    | { type: "skip" }
    | { type: "branch"; outcome: BranchOutcome };

export interface StartDetails {
    hookTarget?: string | null;
    prologueBytes?: ArrayBuffer | null;
}

const DRAIN_INTERVAL_MS = 100;
const MAX_CHUNKS_PER_DRAIN_TICK = 16;

let nextToken = 1;

/**
 * One instruction trace with its own buffer. The buffer is mapped the instant
 * the Trace is constructed, so its location reaches Luma — and Luma can remap
 * it out-of-process — before open() arms Stalker and risks crashing the target.
 */
export class Trace {
    readonly sessionId: string;
    readonly origin: Origin;

    #bufferOptions: BufferOptions;
    #startOptions: string;
    #scope: ResolvedScope | null;
    #registers: RegisterRecording;
    #buffer: TraceBuffer;
    #session: TraceSession;
    #registerSamples: AppliedProbes<RegisterSampleOptions>;
    #samples: AppliedProbes<SampleOptions>;
    #patches: AppliedProbes<PatchOptions>;
    #regionArmings = new Map<number, RegionArming>();
    #initialProbes: ProbeChanges;
    #post: PostMessage;
    #maxBytes: number;

    #drainMode: DrainMode = "in-agent";
    #reader: TraceBufferReader | null = null;
    #requestStop: (() => void) | null = null;
    #stopped = false;
    #drainTimer: ReturnType<typeof setInterval> | null = null;
    #bytesDrained = 0;

    constructor(opts: TraceOptions) {
        this.sessionId = opts.sessionId;
        this.origin = opts.origin;
        this.#bufferOptions = opts.buffer;
        this.#startOptions = canonicalJSON(startOptionsOf(opts));
        this.#scope = (opts.scope !== null) ? resolveScope(opts.scope) : null;
        this.#registers = opts.registers;
        this.#post = opts.post;
        this.#maxBytes = opts.maxBytes ?? 0;
        this.#buffer = TraceBuffer.create(opts.buffer);
        this.#session = new TraceSession(opts.target, this.#buffer,
            { scope: this.#scope?.session, registers: opts.registers });
        const session = this.#session;
        this.#registerSamples = new AppliedProbes(options => session.addSample(resolveRegisterSample(options)),
            id => session.removeSample(id));
        this.#samples = new AppliedProbes(options => session.addSample(resolveSample(options)), id => session.removeSample(id));
        this.#patches = new AppliedProbes(options => this.#addPatch(options), id => this.#removePatch(id));
        this.#initialProbes = this.#changeProbes(opts.probes);
    }

    start(details: StartDetails, requestStop: () => void, negotiate = true): void {
        this.#requestStop = requestStop;
        this.#drainMode = negotiate ? this.#negotiateDrain(details) : this.#announceDeferred(details);
        if (this.#drainMode === "in-agent") {
            this.#enableInAgentDrain();
        }
        this.#session.open();
    }

    #enableInAgentDrain(): void {
        if (this.#reader !== null || this.#requestStop === null || this.#stopped) {
            return;
        }
        this.#reader = new TraceBufferReader(this.#buffer);
        this.#startDrainTimer(this.#reader, this.#requestStop);
    }

    applyProbes(next: ProbeOptions): void {
        const changes = this.#changeProbes(next);
        if (Object.values(changes).some(changed => changed.length !== 0)) {
            this.#post("itrace:probes", { sessionId: this.sessionId, ...changes });
        }
    }

    startedWith(options: StartOptions): boolean {
        return canonicalJSON(startOptionsOf(options)) === this.#startOptions;
    }

    get hasRecorded(): boolean {
        return this.#buffer.bytesWritten !== 0;
    }

    stop(): void {
        this.#close();
        this.#postStop();
    }

    abandon(): void {
        this.#close();
        if (this.hasRecorded) {
            this.#postStop();
        } else {
            this.#post("itrace:stop", { sessionId: this.sessionId, abandoned: true });
        }
    }

    #close(): void {
        this.#stopped = true;
        if (this.#drainTimer !== null) {
            clearInterval(this.#drainTimer);
            this.#drainTimer = null;
        }

        this.#session.close();
    }

    #postStop(): void {
        if (this.#reader !== null) {
            this.#drainPending(this.#reader);
            this.#post("itrace:stop", { sessionId: this.sessionId, lost: this.#reader.lost });
        } else {
            this.#post("itrace:stop", { sessionId: this.sessionId });
        }
    }

    #negotiateDrain(details: StartDetails): DrainMode {
        const token = this.#announce(details);

        let drain: DrainMode = "in-agent";
        recv("itrace:ack:" + token, message => {
            if (message.drain === "system" || message.drain === "in-agent") {
                drain = message.drain;
            }
        }).wait();
        return drain;
    }

    // Arms the trace without blocking on the host's drain decision, for a trace
    // started off the message loop — a thread the observer caught at an
    // early-launch moment the target cannot answer the agent in. The host
    // usually drains the buffer out-of-process, so the agent takes no reader and
    // leaves the whole buffer to the host. But mapping the buffer out-of-process
    // can fail for a buffer armed while the target runs, and then the host falls
    // back to in-agent draining: its ack says so, and the agent starts reading,
    // so a deferred trace is captured either way.
    #announceDeferred(details: StartDetails): DrainMode {
        const token = this.#announce(details);
        recv("itrace:ack:" + token, message => {
            if (message.drain === "in-agent") {
                this.#drainMode = "in-agent";
                this.#enableInAgentDrain();
            }
        });
        return "system";
    }

    #announce(details: StartDetails): number {
        const token = nextToken++;
        this.#post("itrace:start", {
            token,
            sessionId: this.sessionId,
            origin: this.origin,
            buffer: this.#bufferOptions,
            scope: this.#scope?.applied ?? null,
            registers: this.#registers,
            ...this.#initialProbes,
            bufferLocation: this.#buffer.location,
            hookTarget: details.hookTarget ?? null,
            prologueBytes: details.prologueBytes ? bufferToHex(details.prologueBytes) : null,
        });
        return token;
    }

    #changeProbes(next: ProbeOptions): ProbeChanges {
        const registerSamples = this.#registerSamples.change(next.registerSamples);
        const samples = this.#samples.change(next.samples);
        const patches = this.#patches.change(next.patches);
        return {
            samples: samples.added.map(({ id, options }) => ({ id, origin: options.origin, label: options.label })),
            skippedSamples: [...registerSamples.skipped, ...samples.skipped],
            patches: patches.added.map(({ id, options }) => ({ id, patch: options.id, label: options.label })),
            skippedPatches: patches.skipped,
        };
    }

    #startDrainTimer(reader: TraceBufferReader, requestStop: () => void): void {
        this.#drainTimer = setInterval(() => {
            this.#drainPending(reader, MAX_CHUNKS_PER_DRAIN_TICK);
            if (this.#maxBytes > 0 && this.#bytesDrained >= this.#maxBytes) {
                requestStop();
            }
        }, DRAIN_INTERVAL_MS);
    }

    #drainPending(reader: TraceBufferReader, maxChunks = Infinity): void {
        for (let i = 0; i !== maxChunks; i++) {
            const chunk = reader.read();
            if (chunk.byteLength === 0) {
                return;
            }
            this.#bytesDrained += chunk.byteLength;
            this.#post("itrace:chunk", { sessionId: this.sessionId, lost: reader.lost }, chunk);
        }
    }

    #addPatch(options: PatchOptions): number {
        const { target } = options;
        const anchor = resolveAnchor(target.anchor);
        if (anchor === null) {
            throw new Error(whyUnresolved(target.anchor));
        }
        if (target.type === "at") {
            return this.#session.addPatch(patchSpec(anchor, options.patch));
        }

        const { source, delta } = target;
        const { patch } = options;
        const patchId = options.id;
        const session = this.#session;
        const post = this.#post;
        const sessionId = this.sessionId;
        const arming: RegionArming = { armedId: null, callout: null };
        arming.callout = new NativeCallback(context => {
            if (arming.armedId !== null) {
                return;
            }
            const address = readSourcePointer(context, source).add(delta);
            arming.armedId = session.addPatch(patchSpec(address, patch));
            post("itrace:armed", { sessionId, id: arming.armedId, patch: patchId, address: address.toString() });
        }, "void", ["pointer", "pointer"]);
        const calloutId = session.addPatch({ type: "callout", address: anchor, callout: arming.callout });
        this.#regionArmings.set(calloutId, arming);
        return calloutId;
    }

    #removePatch(id: number): void {
        const arming = this.#regionArmings.get(id);
        if (arming !== undefined) {
            this.#regionArmings.delete(id);
            if (arming.armedId !== null) {
                this.#session.removePatch(arming.armedId);
            }
        }
        this.#session.removePatch(id);
    }
}

interface RegionArming {
    armedId: number | null;
    callout: NativeCallback<"void", ["pointer", "pointer"]> | null;
}

class AppliedProbes<T extends { id: string; title: string }> {
    #applied = new Map<string, AppliedProbe>();
    #add: (options: T) => number;
    #remove: (sessionId: number) => void;

    constructor(add: (options: T) => number, remove: (sessionId: number) => void) {
        this.#add = add;
        this.#remove = remove;
    }

    change(next: T[]): AppliedChanges<T> {
        const wanted = new Map(next.map(options => [options.id, { options, key: canonicalJSON(options) }]));
        for (const [id, applied] of this.#applied) {
            if (wanted.get(id)?.key !== applied.key) {
                if (applied.sessionId !== null) {
                    this.#remove(applied.sessionId);
                }
                this.#applied.delete(id);
            }
        }

        const changes: AppliedChanges<T> = { added: [], skipped: [] };
        for (const [id, { options, key }] of wanted) {
            if (this.#applied.has(id)) {
                continue;
            }
            try {
                const sessionId = this.#add(options);
                this.#applied.set(id, { key, sessionId });
                changes.added.push({ id: sessionId, options });
            } catch (e) {
                this.#applied.set(id, { key, sessionId: null });
                changes.skipped.push({ title: options.title, reason: (e instanceof Error) ? e.message : String(e) });
            }
        }
        return changes;
    }
}

interface AppliedProbe {
    key: string;
    sessionId: number | null;
}

interface AppliedChanges<T> {
    added: { id: number; options: T }[];
    skipped: SkippedProbe[];
}

interface ProbeChanges {
    samples: { id: number; origin: SampleOrigin; label: string | null }[];
    skippedSamples: SkippedProbe[];
    patches: { id: number; patch: string; label: string | null }[];
    skippedPatches: SkippedProbe[];
}

interface SkippedProbe {
    title: string;
    reason: string;
}

function resolveRegisterSample(options: RegisterSampleOptions): RegisterSampleSpec {
    const address = resolveAnchor(options.address);
    if (address === null) {
        throw new Error(whyUnresolved(options.address));
    }
    return { address, registers: options.registers };
}

function resolveSample(options: SampleOptions): MemorySampleSpec {
    const details = {
        source: options.source,
        read: options.read,
        when: options.when.map(({ register, equals }) => ({ register, equals: uint64(equals) })),
    };
    if ("site" in options) {
        return { site: options.site, ...details };
    }
    const address = resolveAnchor(options.address);
    if (address === null) {
        throw new Error(whyUnresolved(options.address));
    }
    return { address, ...details };
}

function patchSpec(address: NativePointer, patch: PatchKindOptions): PatchSpec {
    switch (patch.type) {
        case "set-register":
            return { type: patch.type, address, register: patch.register, value: uint64(patch.value) };
        case "skip":
            return { type: patch.type, address };
        case "branch":
            return { type: patch.type, address, outcome: patch.outcome };
    }
}

function readSourcePointer(context: NativePointer, source: SampleSource): NativePointer {
    const pointer = context.add(cpuContextRegisterOffset(source.register)).readPointer().add(source.offset ?? 0);
    return source.indirect ? pointer.readPointer() : pointer;
}

function cpuContextRegisterOffset(register: string): number {
    const name = register.toLowerCase();
    switch (Process.arch) {
        case "arm64":
            if (name === "pc") return 0;
            if (name === "sp") return 8;
            if (name === "nzcv") return 16;
            if (name === "fp" || name === "x29") return 256;
            if (name === "lr" || name === "x30") return 264;
            if (name.startsWith("x")) {
                const index = parseInt(name.slice(1), 10);
                if (index >= 0 && index <= 28) return 24 + 8 * index;
            }
            throw new Error(`unknown arm64 register '${register}'`);
        case "x64": {
            const index = X64_CONTEXT_ORDER.indexOf(name);
            if (index !== -1) return 8 * index;
            throw new Error(`unknown x64 register '${register}'`);
        }
        default:
            throw new Error(`region-relative patches need arm64 or x64, not ${Process.arch}`);
    }
}

const X64_CONTEXT_ORDER = [
    "rip", "r15", "r14", "r13", "r12", "r11", "r10", "r9", "r8",
    "rdi", "rsi", "rbp", "rsp", "rbx", "rdx", "rcx", "rax",
];

function whyUnresolved(anchor: AnchorJSON): string {
    const module = anchorModuleName(anchor);
    return (module !== null && Process.findModuleByName(module) === null)
        ? "its module is not loaded"
        : "its address could not be resolved";
}

function startOptionsOf({ buffer, scope, registers }: StartOptions): StartOptions {
    return { buffer, scope, registers };
}

function canonicalJSON(value: unknown): string {
    if (Array.isArray(value)) {
        return `[${value.map(canonicalJSON).join(",")}]`;
    }
    if (value !== null && typeof value === "object") {
        const object = value as Record<string, unknown>;
        return `{${Object.keys(object).sort().map(key => `${JSON.stringify(key)}:${canonicalJSON(object[key])}`).join(",")}}`;
    }
    return JSON.stringify(value);
}

interface ResolvedScope {
    applied: ScopeOptions;
    session: TraceScope;
}

function resolveScope(scope: ScopeOptions): ResolvedScope {
    const loaded = scope.targets.flatMap(target => {
        const resolved = resolveScopeTarget(target);
        return (resolved !== null) ? [{ target, resolved }] : [];
    });
    if (scope.selection === "include" && loaded.length === 0) {
        throw new Error("Nothing in the trace's scope is loaded");
    }

    const targets = loaded.map(t => t.resolved);
    const { execution } = scope;
    return {
        applied: { ...scope, targets: loaded.map(t => t.target) },
        session: (scope.selection === "include") ? { include: targets, execution } : { exclude: targets, execution },
    };
}

function resolveScopeTarget(target: ScopeTargetOptions): ScopeTarget | null {
    switch (target.type) {
        case "module":
            return Process.findModuleByName(target.name);
        case "range": {
            const base = resolveAnchor(target.start);
            return (base !== null) ? { base, size: target.size } : null;
        }
    }
}

function bufferToHex(buf: ArrayBuffer): string {
    return Array.from(new Uint8Array(buf))
        .map(b => b.toString(16).padStart(2, "0"))
        .join("");
}
