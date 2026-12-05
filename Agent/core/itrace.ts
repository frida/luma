import {
    TraceBuffer,
    TraceBufferReader,
    TraceSession,
    type OverrunPolicy,
    type SampleRead,
    type SampleSource,
    type SampleSpec,
    type ScopeExecution,
    type ScopeSelection,
    type ScopeTarget,
    type TraceScope,
    type TraceStrategy,
} from "frida-itrace";
import { anchorModuleName, resolveAnchor, type AnchorJSON } from "./resolver.js";

export type Origin =
    | { kind: "functionCall"; hookId: string; callIndex: number }
    | { kind: "thread"; threadId: number; threadName: string | null };

export type DrainMode = "system" | "in-agent";

export type PostMessage = (type: string, payload: object, data?: ArrayBuffer | null) => void;

export interface TraceOptions {
    sessionId: string;
    origin: Origin;
    target: TraceStrategy;
    post: PostMessage;
    buffer: BufferOptions;
    scope: ScopeOptions | null;
    samples: SampleOptions[];
    maxBytes?: number;
}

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

export interface StartDetails {
    hookTarget?: string | null;
    prologueBytes?: ArrayBuffer | null;
}

const DRAIN_INTERVAL_MS = 100;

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
    #scope: ResolvedScope | null;
    #buffer: TraceBuffer;
    #session: TraceSession;
    #samples = new Map<string, AppliedSample>();
    #initialSamples: SampleChanges;
    #post: PostMessage;
    #maxBytes: number;

    #drainMode: DrainMode = "in-agent";
    #reader: TraceBufferReader | null = null;
    #drainTimer: ReturnType<typeof setInterval> | null = null;
    #bytesDrained = 0;

    constructor(opts: TraceOptions) {
        this.sessionId = opts.sessionId;
        this.origin = opts.origin;
        this.#bufferOptions = opts.buffer;
        this.#scope = (opts.scope !== null) ? resolveScope(opts.scope) : null;
        this.#post = opts.post;
        this.#maxBytes = opts.maxBytes ?? 0;
        this.#buffer = TraceBuffer.create(opts.buffer);
        this.#session = new TraceSession(opts.target, this.#buffer,
            (this.#scope !== null) ? { scope: this.#scope.session } : {});
        this.#initialSamples = this.#changeSamples(opts.samples);
    }

    start(details: StartDetails, requestStop: () => void): void {
        this.#drainMode = this.#negotiateDrain(details);
        if (this.#drainMode === "in-agent") {
            this.#reader = new TraceBufferReader(this.#buffer);
        }
        this.#session.open();
        if (this.#reader !== null) {
            this.#startDrainTimer(this.#reader, requestStop);
        }
    }

    applySamples(next: SampleOptions[]): void {
        const changes = this.#changeSamples(next);
        if (changes.samples.length !== 0 || changes.skippedSamples.length !== 0) {
            this.#post("itrace:samples", { sessionId: this.sessionId, ...changes });
        }
    }

    stop(): void {
        if (this.#drainTimer !== null) {
            clearInterval(this.#drainTimer);
            this.#drainTimer = null;
        }

        this.#session.close();

        if (this.#reader !== null) {
            const chunk = this.#reader.read();
            this.#post("itrace:stop", { sessionId: this.sessionId, lost: this.#reader.lost },
                chunk.byteLength > 0 ? chunk : null);
        } else {
            this.#post("itrace:stop", { sessionId: this.sessionId });
        }
    }

    #negotiateDrain(details: StartDetails): DrainMode {
        const token = nextToken++;
        this.#post("itrace:start", {
            token,
            sessionId: this.sessionId,
            origin: this.origin,
            buffer: this.#bufferOptions,
            scope: this.#scope?.applied ?? null,
            ...this.#initialSamples,
            bufferLocation: this.#buffer.location,
            hookTarget: details.hookTarget ?? null,
            prologueBytes: details.prologueBytes ? bufferToHex(details.prologueBytes) : null,
        });

        let drain: DrainMode = "in-agent";
        recv("itrace:ack:" + token, message => {
            if (message.drain === "system" || message.drain === "in-agent") {
                drain = message.drain;
            }
        }).wait();
        return drain;
    }

    #changeSamples(next: SampleOptions[]): SampleChanges {
        const wanted = new Map(next.map(options => [options.id, { options, key: canonicalJSON(options) }]));
        for (const [id, applied] of this.#samples) {
            if (wanted.get(id)?.key !== applied.key) {
                if (applied.sessionId !== null) {
                    this.#session.removeSample(applied.sessionId);
                }
                this.#samples.delete(id);
            }
        }

        const changes: SampleChanges = { samples: [], skippedSamples: [] };
        for (const [id, { options, key }] of wanted) {
            if (this.#samples.has(id)) {
                continue;
            }
            try {
                const sessionId = this.#session.addSample(resolveSample(options));
                this.#samples.set(id, { key, sessionId });
                changes.samples.push({ id: sessionId, origin: options.origin, label: options.label });
            } catch (e) {
                this.#samples.set(id, { key, sessionId: null });
                changes.skippedSamples.push({ title: options.title, reason: (e instanceof Error) ? e.message : String(e) });
            }
        }
        return changes;
    }

    #startDrainTimer(reader: TraceBufferReader, requestStop: () => void): void {
        this.#drainTimer = setInterval(() => {
            const chunk = reader.read();
            if (chunk.byteLength > 0) {
                this.#bytesDrained += chunk.byteLength;
                this.#post("itrace:chunk", { sessionId: this.sessionId, lost: reader.lost }, chunk);
            }
            if (this.#maxBytes > 0 && this.#bytesDrained >= this.#maxBytes) {
                requestStop();
            }
        }, DRAIN_INTERVAL_MS);
    }
}

interface AppliedSample {
    key: string;
    sessionId: number | null;
}

interface SampleChanges {
    samples: { id: number; origin: SampleOrigin; label: string | null }[];
    skippedSamples: { title: string; reason: string }[];
}

function resolveSample(options: SampleOptions): SampleSpec {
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

function whyUnresolved(anchor: AnchorJSON): string {
    const module = anchorModuleName(anchor);
    return (module !== null && Process.findModuleByName(module) === null)
        ? "its module is not loaded"
        : "its address could not be resolved";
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
