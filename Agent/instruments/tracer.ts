import type _Java from "frida-java-bridge";
import type { OverrunPolicy, RegisterRecording } from "frida-itrace";
import type { Instrument, InstrumentContext } from '../core/instrument.js';
import { loadJavaBridge, resolveAnchor, type AnchorJSON } from '../core/resolver.js';
import { Trace, type BufferOptions, type ProbeOptions, type ScopeOptions, type StartDetails, type ThreadOrigin, type TraceOptions } from '../core/itrace.js';
import { onThreadAdded } from '../core/threads.js';

interface TracerConfig {
    hooks: TracerHookConfig[];
    threadTraces?: ThreadTraceConfig[];
    autoThreadTrace?: AutoThreadTraceConfig | null;
    fromModuleLoad?: FromModuleLoadConfig | null;
    traceSetup: TraceSetupConfig;
    callCounters?: Record<string, number>;
}

interface AutoThreadTraceConfig {
    threads: AutoTracedThreads;
    buffer: BufferOptions;
}

type AutoTracedThreads = "new" | "all";

interface FromModuleLoadConfig {
    module: string;
    buffer: BufferOptions;
}

interface TraceSetupConfig extends ProbeOptions {
    scope: ScopeOptions | null;
    registers: RegisterRecording;
    codeCache: CodeCache;
}

type CodeCache = "off" | "on-disk";

interface ThreadTraceConfig {
    id: string;
    threadId: number;
    threadName: string | null;
    buffer: BufferOptions;
}

type HookState = "enabled" | "disabled";

interface TracerHookConfig {
    id: HookID;
    displayName: string;
    addressAnchor: AnchorJSON;
    state: HookState;
    code: string;
    itraceArming?: ITraceArming;
}

interface ITraceArming {
    maxInvocations: number;
    maxBytesPerInvocation: number;
    overrun: OverrunPolicy;
}

type HookID = string;

type Handler = FunctionHandlers | InstructionHandler;

interface FunctionHandlers {
    onEnter?: EnterHandler;
    onLeave?: LeaveHandler;
}

type Hook = FunctionHook | InstructionHook | JavaHook;
type FunctionHook = [detach: () => void, config: TracerHookConfig, onEnter: EnterHandler, onLeave: LeaveHandler, kind: "function"];
type InstructionHook = [detach: () => void, config: TracerHookConfig, onHit: InstructionHandler, kind: "instruction"];
type JavaHook = [detach: () => void, config: TracerHookConfig, onEnter: JavaEnterHandler, onLeave: JavaLeaveHandler, kind: "java"];
type EnterHandler = (this: InvocationContext, log: LogHandler, args: InvocationArguments) => void;
type LeaveHandler = (this: InvocationContext, log: LogHandler, retval: InvocationReturnValue) => any;
type InstructionHandler = (this: InvocationContext, log: LogHandler, args: InvocationArguments) => void;
type JavaEnterHandler = (this: any, log: LogHandler, args: any[]) => void;
type JavaLeaveHandler = (this: any, log: LogHandler, retval: any) => any;
type LogHandler = (...args: any[]) => void;
type CutPoint = ">" | "|" | "<";

export const instrument: Instrument<TracerConfig> = {
    async create(ctx, initialConfig) {
        const tracer = new Tracer(ctx, initialConfig);
        await tracer.updateConfig(initialConfig);
        return tracer;
    }
};

class Tracer {
    #ctx: InstrumentContext;
    #config: TracerConfig;

    #hooks = new Map<string, Hook>();
    #hookTargets = new Map<string, NativePointer>();
    #prologueBackups = new Map<string, ArrayBuffer>();
    #stackDepth = new Map<ThreadId, number>();
    #callCounters = new Map<string, number>();
    #activeTraces = new Map<string, Trace>();
    #autoThreadTraces = new Set<string>();
    #autoThreadTrace: AutoThreadTraceConfig | null = null;
    #unfollowNewThreads: (() => void) | null = null;
    #moduleLoadTraces = new Set<string>();
    #fromModuleLoad: FromModuleLoadConfig | null = null;
    #moduleObserver: ModuleObserver | null = null;
    #post: (type: string, payload: object, data?: ArrayBuffer | null) => void;
    #started = Date.now();

    constructor(ctx: InstrumentContext, config: TracerConfig) {
        this.#ctx = ctx;
        this.#config = config;
        this.#post = ctx.post;

        if (config.callCounters !== undefined) {
            for (const [id, count] of Object.entries(config.callCounters)) {
                this.#callCounters.set(id, count);
            }
        }
    }

    async dispose() {
        this.#applyAutoThreadTrace(null);
        this.#applyFromModuleLoad(null);

        for (const [, hook] of this.#hooks) {
            hook[0]();
        }
        this.#hooks.clear();

        for (const sessionId of [...this.#activeTraces.keys()]) {
            this.#stopTrace(sessionId);
        }
    }

    async updateConfig(next: TracerConfig) {
        await this.#apply(next);
    }

    async #apply(next: TracerConfig) {
        const ctx = this.#ctx;
        const hooks = this.#hooks;

        const nextIds = new Set(next.hooks.map(h => h.id));

        for (const [id, runtime] of hooks) {
            if (!nextIds.has(id)) {
                runtime[0]();
                hooks.delete(id);
            }
        }

        for (const hookConfig of next.hooks) {
            const existing = hooks.get(hookConfig.id);
            if (existing !== undefined) {
                const config = existing[1];
                // A hook's target address can't change via update_tracer_hook/edit_tracer_hook
                // (only its code/state/itraceArming can), so the interceptor attachment never
                // needs to move. Reconcile in place whenever the handler code and enabled-state
                // are unchanged — re-attaching would make the interceptor relocate its own live
                // redirect as if it were the original prologue, dereferencing the function's own
                // bytes as a pointer (crash). The handler reads hook config fresh on every call,
                // so swapping it in place is sufficient. (Deliberately not comparing addressAnchor:
                // it is immutable for an existing id and re-serialization can spuriously differ.)
                const attachmentUnchanged =
                    config.code === hookConfig.code &&
                    config.state === hookConfig.state;
                if (attachmentUnchanged) {
                    existing[1] = hookConfig;
                    continue;
                }

                existing[0]();
                hooks.delete(hookConfig.id);
            }

            if (hookConfig.state !== "enabled") {
                continue;
            }

            try {
                hooks.set(hookConfig.id, await this.#attachHook(hookConfig));
            } catch (e) {
                this.#ctx.emit({
                    type: "tracer-error",
                    id: hookConfig.id,
                    message: (e instanceof Error) ? e.message : "Could not resolve target"
                });
            }
        }

        this.#config = next;

        applyCodeCache(next.traceSetup.codeCache);
        for (const trace of this.#activeTraces.values()) {
            trace.applyProbes(next.traceSetup);
        }
        this.#applyThreadTraces(next.threadTraces ?? []);
        this.#applyAutoThreadTrace(next.autoThreadTrace ?? null);
        this.#applyFromModuleLoad(next.fromModuleLoad ?? null);
    }

    async #attachHook(hookConfig: TracerHookConfig): Promise<Hook> {
        const handler = compileHandler(hookConfig.code);

        if (hookConfig.addressAnchor.type === "javaMethod") {
            if (typeof handler === "function") {
                throw new Error("Java hooks require onEnter/onLeave handlers");
            }
            return this.#attachJavaHook(hookConfig, hookConfig.addressAnchor, handler);
        }

        const resolved = resolveAnchor(hookConfig.addressAnchor);
        if (resolved === null) {
            throw new Error("Could not resolve target");
        }
        const target = resolved.strip();

        this.#hookTargets.set(hookConfig.id, target);

        // Snapshot the pristine prologue before the interceptor redirects the entry, so itrace
        // arming can hand the original bytes to the backend even when arming is toggled on after
        // the hook is already live. Captured once per target so a later re-attach never overwrites
        // it with an already-redirected prologue.
        const targetKey = target.toString();
        if (!this.#prologueBackups.has(targetKey)) {
            const backup = target.readByteArray(64);
            if (backup !== null) {
                this.#prologueBackups.set(targetKey, backup);
            }
        }

        if (typeof handler === "function") {
            return this.#attachNativeInstructionHook(hookConfig, target, handler);
        }
        return this.#attachNativeFunctionHook(hookConfig, target, handler);
    }

    #attachNativeFunctionHook(hookConfig: TracerHookConfig, target: NativePointer, handlers: FunctionHandlers): FunctionHook {
        const hook: FunctionHook = [
            () => { },
            hookConfig,
            handlers.onEnter ?? noop,
            handlers.onLeave ?? noop,
            "function",
        ];
        const listener = Interceptor.attach(target, this.#makeNativeFunctionListener(hook));
        hook[0] = () => listener.detach();
        return hook;
    }

    #attachNativeInstructionHook(hookConfig: TracerHookConfig, target: NativePointer, onHit: InstructionHandler): InstructionHook {
        const hook: InstructionHook = [
            () => { },
            hookConfig,
            onHit,
            "instruction",
        ];
        const listener = Interceptor.attach(target, this.#makeNativeInstructionListener(hook));
        hook[0] = () => listener.detach();
        return hook;
    }

    async #attachJavaHook(hookConfig: TracerHookConfig, anchor: JavaMethodAnchor, handlers: FunctionHandlers): Promise<JavaHook> {
        const Java = await loadJavaBridge();

        const hook: JavaHook = [
            () => { },
            hookConfig,
            handlers.onEnter ?? noop,
            handlers.onLeave ?? noop,
            "java",
        ];

        const overloads: _Java.Method[] = [];
        Java.perform(() => {
            const klass = Java.use(anchor.className);
            const dispatcher = klass[anchor.methodName];
            if (dispatcher === undefined) {
                throw new Error(`Method '${anchor.methodName}' not found on '${anchor.className}'`);
            }
            for (const method of dispatcher.overloads) {
                method.implementation = this.#makeJavaImplementation(hook, method);
                overloads.push(method);
            }
        });

        hook[0] = () => {
            Java.perform(() => {
                for (const method of overloads) {
                    method.implementation = null;
                }
            });
        };

        return hook;
    }

    #makeNativeFunctionListener(hook: FunctionHook): InvocationListenerCallbacks {
        const tracer = this;

        return {
            onEnter(args) {
                const [_, config, onEnter, __] = hook;

                const arming = config.itraceArming;
                if (arming !== undefined) {
                    const callIndex = tracer.#callCounters.get(config.id) ?? 0;
                    if (arming.maxInvocations < 0 || callIndex < arming.maxInvocations) {
                        tracer.#callCounters.set(config.id, callIndex + 1);
                        const target = tracer.#hookTargets.get(config.id);
                        const prologueBackup = target !== undefined
                            ? tracer.#prologueBackups.get(target.toString()) ?? null
                            : null;
                        const sessionId = `${config.id}:${callIndex}`;
                        const started = tracer.#startTrace({
                            sessionId,
                            origin: { kind: "functionCall", hookId: config.id, callIndex },
                            target: { type: "thread", threadId: this.threadId },
                            post: tracer.#post,
                            buffer: { capacity: arming.maxBytesPerInvocation, overrun: arming.overrun },
                            scope: tracer.#config.traceSetup.scope,
                            registers: tracer.#config.traceSetup.registers,
                            probes: tracer.#config.traceSetup,
                            maxBytes: (arming.overrun === "drop-newest") ? arming.maxBytesPerInvocation : undefined,
                        }, { hookTarget: target?.toString() ?? null, prologueBytes: prologueBackup });
                        if (started) {
                            (this as any)._itraceSessionId = sessionId;
                        } else {
                            hook[1] = { ...config, itraceArming: undefined };
                        }
                    }
                }

                tracer.#invokeNativeHandler(onEnter, config, this, args, ">");
            },
            onLeave(retval) {
                const [_, config, __, onLeave] = hook;
                tracer.#invokeNativeHandler(onLeave, config, this, retval, "<");

                const sessionId = (this as any)._itraceSessionId as string | undefined;
                if (sessionId !== undefined) {
                    tracer.#stopTrace(sessionId);
                    (this as any)._itraceSessionId = undefined;
                }
            }
        };
    }

    #makeNativeInstructionListener(hook: InstructionHook): InstructionProbeCallback {
        const agent = this;

        return function (args) {
            const [_, config, onHit] = hook;
            agent.#invokeNativeHandler(onHit, config, this, args, "|");
        };
    }

    #makeJavaImplementation(hook: JavaHook, method: _Java.Method): _Java.MethodImplementation {
        const tracer = this;
        return function (...args: any[]) {
            const [, config, onEnter, onLeave] = hook;
            tracer.#invokeJavaHandler(onEnter, config, this, args, ">");
            const retval = method.apply(this, args);
            const replacement = tracer.#invokeJavaHandler(onLeave, config, this, retval, "<");
            return (replacement !== undefined) ? replacement : retval;
        };
    }

    #invokeNativeHandler(callback: EnterHandler | LeaveHandler | InstructionHandler, config: TracerHookConfig,
        context: InvocationContext, param: any, cutPoint: CutPoint) {
        const threadId = context.threadId;
        const depth = this.#updateDepth(threadId, cutPoint);

        const timestamp = Date.now() - this.#started;
        const caller = context.returnAddress;
        const backtrace = Thread.backtrace(context.context);

        const log = (...message: any[]) => {
            this.#ctx.emit([config.id, timestamp, threadId, depth, caller, backtrace, message]);
        };

        callback.call(context, log, param);
    }

    #invokeJavaHandler(callback: JavaEnterHandler | JavaLeaveHandler, config: TracerHookConfig,
        context: any, param: any, cutPoint: CutPoint): any {
        const threadId = Process.getCurrentThreadId();
        const depth = this.#updateDepth(threadId, cutPoint);

        const timestamp = Date.now() - this.#started;

        const log = (...message: any[]) => {
            this.#ctx.emit([config.id, timestamp, threadId, depth, NULL, [], message]);
        };

        return callback.call(context, log, param);
    }

    #updateDepth(threadId: ThreadId, cutPoint: CutPoint): number {
        const depthEntries = this.#stackDepth;

        let depth = depthEntries.get(threadId) ?? 0;
        if (cutPoint === ">") {
            depthEntries.set(threadId, depth + 1);
        } else if (cutPoint === "<") {
            depth--;
            if (depth !== 0) {
                depthEntries.set(threadId, depth);
            } else {
                depthEntries.delete(threadId);
            }
        }

        return depth;
    }

    #applyThreadTraces(next: ThreadTraceConfig[]) {
        const desired = new Set(next.map(t => t.id));

        for (const [sessionId, trace] of this.#activeTraces) {
            if (trace.origin.kind === "thread" && !desired.has(sessionId) && !this.#autoThreadTraces.has(sessionId) && !this.#moduleLoadTraces.has(sessionId)) {
                this.#stopTrace(sessionId);
            }
        }

        for (const config of next) {
            if (this.#activeTraces.has(config.id)) {
                continue;
            }
            this.#startTrace({
                sessionId: config.id,
                origin: { kind: "thread", threadId: config.threadId, threadName: config.threadName },
                target: { type: "thread", threadId: config.threadId },
                post: this.#post,
                buffer: config.buffer,
                scope: this.#config.traceSetup.scope,
                registers: this.#config.traceSetup.registers,
                probes: this.#config.traceSetup,
            }, {});
        }
    }

    #applyAutoThreadTrace(next: AutoThreadTraceConfig | null) {
        const tracedExistingThreads = this.#autoThreadTrace?.threads === "all";
        this.#autoThreadTrace = next;

        if (next === null) {
            this.#unfollowNewThreads?.();
            this.#unfollowNewThreads = null;
            for (const sessionId of [...this.#autoThreadTraces]) {
                this.#stopTrace(sessionId);
            }
            return;
        }

        if (this.#unfollowNewThreads === null) {
            this.#unfollowNewThreads = onThreadAdded(thread => this.#traceNewThread(thread.id, thread.name ?? null));
        }

        if (next.threads === "all" && !tracedExistingThreads) {
            for (const thread of Process.enumerateThreads()) {
                this.#startAutoThreadTrace(thread.id, thread.name ?? null, next.buffer, this.#autoThreadTraces);
            }
        }

        this.#restartUnrecordedThreadTraces(this.#autoThreadTraces, next.buffer);
    }

    #traceNewThread(threadId: number, threadName: string | null) {
        const config = this.#autoThreadTrace;
        if (config !== null) {
            this.#startAutoThreadTrace(threadId, threadName, config.buffer, this.#autoThreadTraces);
        }
    }

    #applyFromModuleLoad(next: FromModuleLoadConfig | null) {
        this.#fromModuleLoad = next;

        if (next === null) {
            this.#moduleObserver?.detach();
            this.#moduleObserver = null;
            for (const sessionId of [...this.#moduleLoadTraces]) {
                this.#stopTrace(sessionId);
            }
            return;
        }

        if (this.#moduleObserver === null) {
            this.#moduleObserver = Process.attachModuleObserver({
                onAdded: module => this.#onModuleAdded(module),
            });
        }

        this.#restartUnrecordedThreadTraces(this.#moduleLoadTraces, next.buffer);
    }

    #onModuleAdded(module: Module) {
        const config = this.#fromModuleLoad;
        if (config === null || module.name !== config.module) {
            return;
        }
        this.#startAutoThreadTrace(Process.getCurrentThreadId(), null, config.buffer, this.#moduleLoadTraces);
    }

    #restartUnrecordedThreadTraces(bucket: Set<string>, buffer: BufferOptions) {
        const { scope, registers } = this.#config.traceSetup;
        for (const sessionId of [...bucket]) {
            const trace = this.#activeTraces.get(sessionId)!;
            if (trace.startedWith({ buffer, scope, registers }) || trace.hasRecorded) {
                continue;
            }
            const { threadId, threadName } = trace.origin as ThreadOrigin;
            this.#activeTraces.delete(sessionId);
            bucket.delete(sessionId);
            trace.abandon();
            this.#startAutoThreadTrace(threadId, threadName, buffer, bucket);
        }
    }

    #startAutoThreadTrace(threadId: number, threadName: string | null, buffer: BufferOptions, bucket: Set<string>) {
        for (const trace of this.#activeTraces.values()) {
            if (trace.origin.kind === "thread" && trace.origin.threadId === threadId) {
                return;
            }
        }
        const sessionId = mintSessionId();
        bucket.add(sessionId);
        this.#startTrace({
            sessionId,
            origin: { kind: "thread", threadId, threadName },
            target: { type: "thread", threadId },
            post: this.#post,
            buffer,
            scope: this.#config.traceSetup.scope,
            registers: this.#config.traceSetup.registers,
            probes: this.#config.traceSetup,
        }, {}, false);
    }

    #startTrace(options: TraceOptions, details: StartDetails, negotiate = true): boolean {
        const { sessionId } = options;
        try {
            const trace = new Trace(options);
            this.#activeTraces.set(sessionId, trace);
            trace.start(details, () => this.#stopTrace(sessionId), negotiate);
            return true;
        } catch (e) {
            this.#activeTraces.delete(sessionId);
            this.#post("itrace:fail", {
                sessionId,
                origin: options.origin,
                buffer: options.buffer,
                scope: options.scope,
                reason: (e instanceof Error) ? e.message : String(e),
            });
            return false;
        }
    }

    #stopTrace(sessionId: string) {
        const trace = this.#activeTraces.get(sessionId);
        if (trace === undefined) {
            return;
        }
        this.#activeTraces.delete(sessionId);
        this.#autoThreadTraces.delete(sessionId);
        this.#moduleLoadTraces.delete(sessionId);
        trace.stop();
    }
}

function mintSessionId(): string {
    const bytes = new Uint8Array(16);
    for (let i = 0; i !== 16; i++) {
        bytes[i] = (Math.random() * 256) & 0xff;
    }
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    const hex = Array.from(bytes, b => b.toString(16).padStart(2, "0"));
    return [
        hex.slice(0, 4).join(""),
        hex.slice(4, 6).join(""),
        hex.slice(6, 8).join(""),
        hex.slice(8, 10).join(""),
        hex.slice(10, 16).join(""),
    ].join("-").toUpperCase();
}

function compileHandler(code: string): Handler {
    let handler: Handler | null = null;

    function defineHandler(h: Handler) {
        handler = h;
    }

    const fn = new Function("defineHandler", `"use strict";\n${code}`);
    fn(defineHandler);

    if (handler === null) {
        throw new Error("Hook did not call defineHandler");
    }
    return handler;
}

type JavaMethodAnchor = Extract<AnchorJSON, { type: "javaMethod" }>;

function noop() {
}

function applyCodeCache(cache: CodeCache): void {
    const dir = (cache === "on-disk") ? Process.getTmpDir() + "/luma-code-cache" : null;
    if (Stalker.cacheDir === dir) {
        return;
    }
    try {
        Stalker.cacheDir = dir;
    } catch {
    }
}
