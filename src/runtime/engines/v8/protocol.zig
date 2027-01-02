//! The V8 adapter's side of the engine protocol: in a V8 build `engine_impl`
//! is the v8 module, and its root re-exports this file as `protocol` - what
//! the engine protocol (src/runtime/engine_protocol.zig) forwards to. Every
//! operation has the protocol's signature exactly; the facade checks it.
//!
//! A file of the v8 module, so it calls the adapter functions it wraps by
//! name. Each operation is one of:
//!
//! - wired: the existing adapter function that does the job, with the
//!   protocol's types around it (Owned results, the protocol's Error, the
//!   realm entered where the function works on the current context);
//! - partly wired: the existing function covers some of the operation, and
//!   the rest answers NotSupported;
//! - a stub: nothing does the job yet. It answers NotSupported - or, for an
//!   operation that cannot fail, panics - and is marked
//!   `TODO(protocol): implement - design <section>` (grep for it; step B of
//!   the plan fills them in by area).

const std = @import("std");
const runtime = @import("runtime");
const engine = @import("engine");
const invariant = @import("invariant");
const hot = invariant.hot;

const ffi = @import("ffi.zig");
const isolate_templates = @import("isolate_templates.zig");
const dom_algorithm = @import("dom_algorithm.zig");
const v8_engine = @import("engine.zig");
const realm_entry = @import("realm_entry.zig");
const context_manager = @import("context_manager.zig");
const current_realm = @import("current_realm.zig");
const value_construction = @import("value_construction.zig");
const page_realm = @import("page_realm.zig");
const array_buffer_views = @import("array_buffer_views.zig");
const observable_array = @import("observable_array.zig");
const webidl_conversions = @import("webidl_conversions.zig");
const webidl_conversions_numeric = @import("webidl_conversions_numeric.zig");
const value_operations = @import("value_operations.zig");
const structured_serialization = @import("structured_serialization.zig");
const isolate_ownership = @import("isolate_ownership.zig");
const protocol_agents = @import("protocol_agents.zig");
const cage_budget = @import("cage_budget.zig");
const protocol_modules = @import("protocol_modules.zig");
const builtin = @import("builtin");
const protocol_realms = @import("protocol_realms.zig");
const protocol_worlds = @import("protocol_worlds.zig");
const protocol_inspector = @import("protocol_inspector.zig");
const protocol_scripts = @import("protocol_scripts.zig");
/// [repl_mode]: console input in REPL mode, through the agent's inspector
/// session.
const protocol_repl = @import("protocol_repl.zig");
const protocol_webassembly = @import("protocol_webassembly.zig");
const support = @import("protocol_support.zig");

/// The worker and agent operations.
const worker_realm = @import("worker_realm.zig");
const worklet_realm = @import("worklet_realm.zig");

const Context = engine.Context;
const JSValue = engine.JSValue;
const Owned = engine.Owned;
const Error = engine.Error;
const Agent = engine.Agent;
const Instance = engine.Instance;
const Allocator = std.mem.Allocator;
const EngineError = runtime.EngineError;

pub const name = "V8";

/// engine.log_scope: engine.zig logs under it.
pub const log_scope = .v8_engine;

pub const capabilities: engine.Capabilities = .{
    .module_scripts = .native,
    .promise_rejection_tracking = .native,
    .reuse_window_proxy = .native,
    .microtask_checkpoint_control = .native,
    .exact_function_realm = .native,
    .restores_snapshots = .native,
    .can_block_control = .native,
    .heap_statistics = .native,
    .heap_snapshots = .native,
    .diagnostic_counters = .native,
    .script_abort = .native,
    // Isolate::RequestInterrupt (protocol_agents.zig).
    .script_interrupt = .native,
    // V8's trace of its samples and its collection callbacks (agent_trace.zig).
    .agent_tracing = .native,
    // memory_limit.zig's killed state, set by the host, then
    // Isolate::TerminateExecution (protocol_agents.killAgent).
    .agent_kill = .native,
    .window_agent_microtask_queues = .native,
    // Isolate::SetModifyCodeGenerationFromStringsCallback and
    // SetAllowWasmCodeGenerationCallback (protocol_agents.zig).
    .code_generation_checks = .native,
    // The construct callback sees NewTarget (FunctionCallbackInfo::NewTarget).
    .html_constructor = .native,
    // ObjectTemplate::SetAccessCheckCallbackAndHandler on the Window global
    // and Location templates, per-realm security tokens, and
    // FunctionTemplate::SetAcceptAnyReceiver (cross_origin.zig).
    .cross_origin_objects = .emulated,
    // The binding of each CrossOriginProperties(Window) member, the
    // indexed and named getters and the opener setter call the realm's
    // report_window_access (protocol_realms.reportWindowAccess).
    .window_access_reporting = .native,
    // Isolate::SetWasmStreamingCallback: V8 defines compileStreaming and
    // instantiateStreaming and hands each fulfilled source to the host
    // (protocol_webassembly.zig).
    .webassembly_streaming = .native,
    // runtime.instance_lifecycle.markWrapped where the instance is written
    // into the object: template_registry.wrapInstanceAsV8Object (every
    // outcome of its cache step), interface.zig setInstance (constructors,
    // custom element construction and upgrade), and the Window and worker
    // global bindings
    // (tests/v8/wrap_tracking_test.zig).
    .wrap_tracking = .native,
    // AgentOptions.clock: CranePlatform's CurrentClockTimeMilli* read the
    // current isolate's clock (v8_wrapper.cpp IsolateData), which Date reads
    // (JSDate::CurrentTimeValue).
    .host_clock = .native,
    // AgentOptions.random_seed: the isolate's own random number generator,
    // which seeds Math.random per context (math-random.cc), is seeded from
    // the agent's seed through V8::SetEntropySource (v8_wrapper.cpp
    // craneEntropySource), not the process-wide --random-seed.
    .seeded_random = .native,
    // REPL mode through an in-process inspector session of the agent's own
    // (protocol_repl.zig): Runtime.evaluate with replMode, as Deno's REPL
    // does - V8's REPL scripts (v8::debug::EvaluateGlobal's repl mode) are
    // public only through the inspector.
    .repl_mode = .native,
    // AgentOptions.external_memory: the change of the host's figure goes to
    // the agent's v8::ExternalMemoryAccounter at the outermost binding exit
    // and each microtask checkpoint (external_memory.zig); V8 counts it
    // toward its global allocation limit, starts incremental marking when
    // that is reached and collects when it is overshot by a large margin
    // (V8 15.7 heap.cc Heap::UpdateExternalMemory).
    .external_memory = .native,
    // The figure is told in time for V8's next limits: at the end of a
    // full collection's marking (the node anchors' weak processing) the
    // owner of the counts says which trees die with the wrappers found
    // dead, and one ExternalMemoryAccounter::Decrease takes them off V8's
    // count before Heap::RecomputeLimits (external_memory.zig endOfMarking,
    // node_wrappers.zig markedCallback).
    .external_memory_at_collection = .native,
    // Node wrapper reachability (the wrapper redesign, design 3.3): the walk
    // alone keeps trees (dom.wrapper_tracing, reached from NodeAnchor::Trace,
    // HolderAnchor::Trace and the anchors' registry in cppgc's atomic pause:
    // Blink's Node::Trace). P7 deleted node tracing's JS edges, so the host's
    // joinOpaqueRoot / leaveOpaqueRoot / keepOpaqueRoot calls for nodes
    // compile out here (they are the .emulated engines' path).
    .wrapper_tracing = .native,
    // V8's inspector (protocol_inspector.zig), with -Dcdp only: without it
    // the per-session machinery compiles out; the REPL's use of the agent's
    // inspector (repl_mode) stays.
    .inspector_protocol = if (@import("build_options").cdp) .native else .unsupported,
    // AgentOptions.memory_limit (ResourceConstraints' old generation) and
    // HostHooks.scriptExceededMemoryLimit: an isolate that reaches its
    // heap limit is killed, not the process (memory_limit.zig; GH #418).
    .memory_limit = .native,
    // ICU's default time zone, which V8 reads, is an object that answers for
    // the isolate that asks (v8_wrapper.cpp SystemTimeZone; tab_region.zig).
    .system_time_zone = .native,
    // V8's own setter of one isolate's, which is not public (v8_wrapper.cpp
    // putRegionInForce; tab_region.zig).
    .default_locale = .native,
    // ICU's dictionaries, which V8 has for Intl.Segmenter.
    .words_of_languages = .native,
};

/// Every operation is V8 code: a test binary that compiles them all links V8.
pub const links_engine = true;

/// HTML "prepare to run script" entered `realm`: undone by "clean up".
pub const ScriptScope = protocol_scripts.ScriptScope;
pub const NodeWrapperSlot = @import("node_wrappers.zig").NodeWrapperSlot;
/// engine.Tracer: the collection's cppgc visitor and the agent's registry.
pub const Tracer = @import("node_wrappers.zig").Tracer;

// ============================================================================
// Helpers
// ============================================================================

/// The adapter's internal errors (runtime.EngineError) as the protocol's:
/// its own failure codes (NoEngine, PromiseError, ...) are all the engine
/// failing.
fn protocolError(err: EngineError) Error {
    return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.TypeError => error.TypeError,
        error.ExceptionPending => error.ExceptionPending,
        error.DataCloneError => error.DataCloneError,
        error.NotSupported => error.NotSupported,
        error.NoEngine,
        error.OperationFailed,
        error.PromiseError,
        error.AsyncIteratorError,
        error.RegistrationFailed,
        error.ObjectCreationFailed,
        => error.OperationFailed,
    };
}

fn owned(value: JSValue) Owned {
    return .{ .value = value };
}

/// An OWNED handle for a Global the FFI made.
fn ownedGlobal(ptr: *anyopaque) Owned {
    return owned(realm_entry.owned(ptr));
}

fn handleOf(value: JSValue) ?*ffi.Value {
    return switch (value) {
        .handle => |h| @ptrCast(@alignCast(h.ptr)),
        else => null,
    };
}

const waiting_agent = @import("waiting_agent.zig");
/// `agent`'s isolate if it has one. What an operation answers for an agent that waits for its
/// own it says where it asks; one that needs the isolate has it made (waiting_agent.isolateOf).
const isolateOf = waiting_agent.existingIsolate;

/// Enter `realm` for an adapter function that works on the current context.
fn enter(realm: Context) Error!realm_entry.Entered {
    return realm_entry.enter(realm) catch |err| protocolError(err);
}

/// `isolate` made the current one, until `leave`, for an adapter function
/// whose V8 calls open their own HandleScope and need no context: no
/// Context::Enter, no HandleScope of its own.
const IsolateEntered = struct {
    isolate: *ffi.Isolate,
    entered: bool,

    fn leave(self: IsolateEntered) void {
        if (self.entered) ffi.v8_Isolate_Exit(self.isolate);
    }
};

fn enterIsolate(isolate: *ffi.Isolate) IsolateEntered {
    const entered = ffi.v8_Isolate_GetCurrent() != isolate;
    if (entered) ffi.v8_Isolate_Enter(isolate);
    return .{ .isolate = isolate, .entered = entered };
}

/// An operation that cannot fail, reached before it is built: fail loudly.
fn notImplemented(comptime operation: []const u8, comptime section: []const u8) noreturn {
    @panic("engine." ++ operation ++ " is not implemented on V8 yet (TODO(protocol): design " ++ section ++ ")");
}

// ============================================================================
// 4.1 Engine and agents
// ============================================================================

/// V8's platform, made now on the calling thread - the process's main
/// thread, before it creates any other - so V8 runs with thread isolation
/// where the CPU has memory protection keys (v8_wrapper.cpp CranePlatform).
pub fn initializeBeforeThreadCreation() void {
    ffi.v8_Platform_InitializeBeforeThreadCreation();
}

/// V8's worker threads are the platform's that it is given (v8_wrapper.cpp CranePlatform).
pub fn holdThreads() void {
    ffi.v8_Platform_HoldWorkers(true);
}

pub const agentCopied = protocol_agents.agentCopied;

pub fn initializeEngine(options: engine.EngineOptions) Error!void {
    return protocol_agents.initializeEngine(options);
}

/// engine.engineVersion: v8::V8::GetVersion, the version of the V8 this
/// binary links (a static string of V8's).
pub fn engineVersion() error{NotSupported}![]const u8 {
    return std.mem.span(ffi.v8_V8_GetVersion());
}

pub fn deinitializeEngine() void {
    protocol_agents.deinitializeEngine();
}

pub fn createAgent(options: engine.AgentOptions) Error!*Agent {
    return protocol_agents.createAgent(options);
}

/// The agent ends (its hooks forgotten, the adapter's per-isolate modules
/// torn down, its garbage collected) before its isolate is disposed.
pub fn destroyAgent(agent: *Agent) void {
    const isolate = isolateOf(agent) orelse return protocol_agents.endAgent(agent);
    // Read before endAgent forgets the agent's record.
    const entered_for_life = protocol_agents.enteredForLife(isolate);
    protocol_agents.endAgent(agent);
    // The entry createAgent made for the agent's life, last: every realm's
    // own entry is gone by now, so it is the thread's current one - an agent
    // ended out of the order its thread made its agents in would leave
    // another isolate current under a stale entry.
    if (entered_for_life) {
        if (ffi.v8_Isolate_GetCurrent() != isolate) std.debug.panic("destroyAgent: the agent's isolate is not its thread's current one - an isolate entered after it is still entered", .{});
        ffi.v8_Isolate_Exit(isolate);
    }
    ffi.v8_Isolate_Dispose(isolate);
}

/// engine.releaseNodeWrappers: the agent's node wrappers end - every one's
/// slot severed and emptied, its counted reference let go - and no node is
/// wrapped from here on (node_wrappers.releaseNodeWrappers; the wrapper
/// redesign, design 4.9). The isolate is entered for the call.
pub fn releaseNodeWrappers(agent: *Agent) void {
    const isolate = isolateOf(agent) orelse return;
    const entering = ffi.v8_Isolate_GetCurrent() != isolate;
    if (entering) ffi.v8_Isolate_Enter(isolate);
    defer if (entering) ffi.v8_Isolate_Exit(isolate);
    @import("node_wrappers.zig").releaseNodeWrappers(isolate);
}

pub fn agentRestoredFromSnapshot(agent: *Agent) bool {
    return protocol_agents.restoredFromSnapshot(agent);
}

pub fn agentHost(agent: *Agent) ?*anyopaque {
    return protocol_agents.agentHost(agent);
}

pub fn hostStateOf(agent: *Agent) ?*engine.HostState {
    return protocol_agents.hostStateOf(agent);
}

pub fn deferredTeardownOf(agent: *Agent) ?*engine.DeferredTeardown {
    return protocol_agents.deferredTeardownOf(agent);
}

/// The protocol's contract: whether `agent`'s JavaScript execution context
/// stack is non-empty. Only the current agent can have one on this thread;
/// then a realm execution context the host pushed ("prepare to run script",
/// not yet cleaned up) or a JavaScript frame is on it - the test "clean up
/// after running script" makes. Being entered is not running script: the
/// page's agent is entered for its whole life, and answering yes for that
/// skipped every "if the JavaScript execution context stack is empty,
/// perform a microtask checkpoint" step of the HTML parser.
pub fn hasRunningScript(agent: *Agent) bool {
    const isolate = isolateOf(agent) orelse return false;
    if (ffi.v8_Isolate_GetCurrent() != isolate) return false;
    return protocol_scripts.hasPreparedScript(isolate) or ffi.v8_Isolate_HasJavaScriptOnStack(isolate);
}

pub fn hasPendingEngineWork(agent: *Agent) bool {
    return isolateOf(agent) != null and worker_realm.hasPendingEngineWork(agent);
}

pub fn runEngineTasks(agent: *Agent) bool {
    // [memory_limit] A killed agent's engine tasks - a FinalizationRegistry's
    // cleanup, a WebAssembly compilation's end - would run its script: they
    // wait, and go with the agent (memory_limit.zig; GH #418).
    const isolate = isolateOf(agent) orelse return false;
    if (protocol_agents.memoryLimitExceeded(isolate)) return false;
    return worker_realm.runEngineTasks(agent);
}
pub fn nextEngineTaskDelay(agent: *Agent) ?u64 {
    const isolate = isolateOf(agent) orelse return null;
    var delay: u64 = undefined;
    const posted: ?u64 = if (ffi.v8_Isolate_NextForegroundTaskDelay(isolate, &delay)) delay else null;
    // What the agent's last tasks dropped is collected when it has rested (young_rounds.zig). (Not of a killed agent, whose tasks run no
    // more.)
    const rest = @import("young_rounds.zig").untilRest(isolate) orelse return posted;
    if (protocol_agents.memoryLimitExceeded(isolate)) return posted;
    return @min(rest, posted orelse rest);
}

/// The adapter's own places (collects.h), counted on the agent's isolate.
pub fn collectAtPlace(agent: *Agent, place: u32, full: bool) u32 {
    return ffi.v8_Isolate_CollectAt(isolateOf(agent) orelse return 0, place, full);
}

/// A realm's agent is its isolate (context_manager records it so).
/// LowMemoryNotification: a full, synchronous collection.
pub fn requestGarbageCollection(agent: *Agent) void {
    // "As completely as the engine can": what the collection found dead is
    // finalized, and the trees it queued for deferred teardown are freed,
    // before it returns - unless a DOM algorithm is on the agent's stack
    // (TestUtils.gc() from script is itself a binding entry; a getter a
    // binding's conversion ran may call it), when both run at the outermost
    // binding exit instead, before script resumes: a frame below may hold an
    // object the collection found dead (dom_algorithm.zig; refcount design
    // 9, risk 4; GitHub #505, finalizer_safe_point.zig).
    if (protocol_agents.deferredTeardownOf(agent)) |queue| {
        if (queue.inAlgorithm() and isolateOf(agent) == null) return; // The host's walk goes on, and V8 has nothing to collect.
        if (queue.oweRequestedCollection()) {
            protocol_agents.collectGarbageOwing(agent);
            return;
        }
    }
    protocol_agents.collectGarbageNow(agent);
    protocol_agents.drainDeferredTeardown(agent);
    if (isolateOf(agent)) |isolate| _ = ffi.v8_Isolate_TakeCollectsAll(isolate);
}

pub fn notifyMemoryPressure(agent: *Agent, level: engine.MemoryPressure) void {
    protocol_agents.notifyMemoryPressure(agent, level);
}

fn keptBufferBytes() u64 {
    var stats: @import("sandbox_allocator.zig").Stats = .{};
    return if (@import("sandbox_allocator_exports.zig").v8_test_SandboxAllocator_Stats(&stats)) stats.retained_bytes else 0;
}

/// engine.releaseFreedBuffers (sandbox_allocator.zig `rest`).
pub fn releaseFreedBuffers() void {
    ffi.v8_SandboxAllocator_Rest();
}

pub fn setSystemTimeZone(agent: *Agent, tab: ?*engine.TabScope, identifier: ?[]const u8) engine.SystemTimeZoneError!void {
    return @import("tab_region.zig").setSystemTimeZone(agent, tab, identifier);
}

pub fn setDefaultLocale(agent: *Agent, tab: ?*engine.TabScope, identifier: ?[]const u8) engine.DefaultLocaleError!void {
    return @import("tab_region.zig").setDefaultLocale(agent, tab, identifier);
}

pub fn openLanguageWords() ?*engine.LanguageWords {
    return @ptrCast(ffi.v8_LanguageWords_Open() orelse return null);
}

pub fn closeLanguageWords(words: *engine.LanguageWords) void {
    ffi.v8_LanguageWords_Close(@ptrCast(words));
}

pub fn wordsIn(words: *engine.LanguageWords, text: []const u8, out: []u32) ?u32 {
    // (ICU says nothing of a script that it has no dictionary for: Tai Le has none, nor has Tai Tham.)
    // utf-8: the text is a page's as the layout has it, whole code points.
    var letters: std.unicode.Utf8Iterator = .{ .bytes = text, .i = 0 };
    switch (letters.nextCodepoint() orelse return 0) {
        0xE00...0xEFF, 0x1000...0x109F, 0x1780...0x17FF, 0xA9E0...0xA9FF, 0xAA60...0xAA7F => {},
        else => return null,
    }
    const count = ffi.v8_LanguageWords_In(@ptrCast(words), text.ptr, std.math.cast(i32, text.len) orelse return null, out.ptr, std.math.lossyCast(i32, out.len));
    return std.math.cast(u32, count);
}

// ============================================================================
// 4.2 Realms
// ============================================================================

pub fn createWindowRealm(options: *const engine.WindowRealmOptions) Error!Context {
    return protocol_realms.createWindowRealm(options);
}

pub fn destroyWindowRealm(realm: Context, how: engine.WindowRealmEnd) void {
    protocol_realms.destroyWindowRealm(realm, how);
}

pub fn detachWindowRealm(realm: Context) void {
    protocol_realms.detachWindowRealm(realm);
}

/// engine.windowDocumentChanged: the cached `document` of each of the
/// Window's realms points at its new Document (protocol_realms).
pub fn windowDocumentChanged(window: *engine.Instance) Error!void {
    return protocol_realms.windowDocumentChanged(window);
}

/// engine.windowEmulationChanged, in each of the Window's realms (protocol_realms).
pub fn windowEmulationChanged(window: *engine.Instance, emulates: runtime.Emulates) Error!void {
    return protocol_realms.windowEmulationChanged(window, emulates);
}

/// engine.documentNamedPropertyChanged: Document's binding keeps the named
/// shadow of a name its prototype chain has on each wrapper of `document`
/// (interface.zig, `shadows_as_own_properties`).
pub fn documentNamedPropertyChanged(document: *engine.Instance, property_name: []const u8) Error!void {
    return @import("interface_bindings.zig").Document.syncNamedShadow(document, property_name);
}

pub fn createWorkerRealm(agent: *Agent, options: *const engine.WorkerRealmOptions) Error!engine.WorkerRealm {
    return worker_realm.createWorkerRealm(agent, options.*) catch |err| protocolError(err);
}

pub fn destroyWorkerRealm(realm: Context, retire: ?engine.RealmSteps, data: ?*anyopaque) void {
    worker_realm.destroyWorkerRealm(realm, retire, data);
}

pub fn createWorkletRealm(agent: *Agent, options: *const engine.WorkletRealmOptions) Error!engine.WorkletRealm {
    return worklet_realm.createWorkletRealm(agent, options.*) catch |err| protocolError(err);
}

pub fn destroyWorkletRealm(realm: Context) void {
    worklet_realm.destroyWorkletRealm(realm);
}

pub fn currentRealm() ?Context {
    return current_realm.currentRealm();
}

pub fn entryRealm() ?Context {
    return protocol_realms.entryRealm();
}

pub fn incumbentRealm() ?Context {
    return protocol_realms.incumbentRealm();
}

pub fn functionRealm(value: JSValue) ?Context {
    return protocol_realms.functionRealm(value);
}

pub fn isScriptFunction(value: JSValue) bool {
    return protocol_realms.isScriptFunction(value);
}

pub fn isScriptObject(value: JSValue) bool {
    return protocol_realms.isScriptObject(value);
}

pub fn installWindowOperations(realm: Context, operations: *const engine.WindowOperations) Error!void {
    return page_realm.installWindowOperations(realm, operations) catch |err| protocolError(err);
}

pub fn defineBuiltinFunction(realm: Context, function_name: []const u8, length: u32, function: *const engine.BuiltinFunction) Error!void {
    return worker_realm.defineBuiltinFunction(realm, function_name, length, function) catch |err| protocolError(err);
}

pub fn globalBuiltinFunction(realm: Context, key: []const u8, function_name: []const u8, length: u32, function: *const engine.BuiltinFunction) Error!engine.Owned {
    return protocol_realms.globalBuiltinFunction(realm, key, function_name, length, function);
}

// ============================================================================
// 4.2a Isolated worlds (protocol_worlds.zig)
// ============================================================================

pub fn createWorldRealm(main: Context, options: *const engine.WorldRealmOptions) Error!Context {
    return protocol_worlds.createWorldRealm(main, options);
}

pub fn worldRealmFor(main: Context, world: engine.WorldId) ?Context {
    return protocol_worlds.worldRealmFor(main, world);
}

pub fn worldOf(realm: Context) engine.WorldId {
    return protocol_worlds.worldOf(realm);
}

pub fn mainRealmOf(realm: Context) Context {
    return protocol_worlds.mainRealmOf(realm);
}

pub fn worldInfoOf(realm: Context) ?engine.WorldInfo {
    return protocol_worlds.worldInfoOf(realm);
}

pub fn worldRealmsOf(main: Context, out: []Context) usize {
    return protocol_worlds.worldRealmsOf(main, out);
}

pub fn installWorldObserver(agent: *Agent, observer: ?*const engine.WorldObserver, host: ?*anyopaque) void {
    protocol_worlds.installWorldObserver(agent, observer, host);
}

// ============================================================================
// 4.2b Inspector protocol [inspector_protocol] (protocol_inspector.zig)
// ============================================================================

pub fn installInspectorClient(agent: *Agent, client: ?*const engine.InspectorClient) void {
    protocol_inspector.installInspectorClient(agent, client);
}

pub fn inspectorConnect(agent: *Agent, group: engine.InspectorGroup, channel: engine.InspectorChannel) Error!*engine.InspectorSession {
    return protocol_inspector.inspectorConnect(agent, group, channel);
}

pub fn inspectorConnectWithState(agent: *Agent, group: engine.InspectorGroup, channel: engine.InspectorChannel, state: []const u8) Error!*engine.InspectorSession {
    return protocol_inspector.inspectorConnectWithState(agent, group, channel, state);
}

pub fn inspectorSessionState(session: *engine.InspectorSession, allocator: std.mem.Allocator) Error![]u8 {
    return protocol_inspector.inspectorSessionState(session, allocator);
}

pub fn inspectorDisconnect(session: *engine.InspectorSession) void {
    protocol_inspector.inspectorDisconnect(session);
}

pub fn inspectorDispatch(session: *engine.InspectorSession, message: []const u8) void {
    protocol_inspector.inspectorDispatch(session, message);
}

pub fn inspectorCanDispatch(method: []const u8) bool {
    return protocol_inspector.inspectorCanDispatch(method);
}

pub fn inspectorContextCreated(context: *const engine.InspectorContext) Error!i64 {
    return protocol_inspector.inspectorContextCreated(context);
}

pub fn inspectorReserveContext(agent: *Agent) Error!engine.InspectorContextName {
    return protocol_inspector.inspectorReserveContext(agent);
}

pub fn inspectorContextDestroyed(realm: Context) void {
    protocol_inspector.inspectorContextDestroyed(realm);
}

pub fn inspectorResetGroup(agent: *Agent, group: engine.InspectorGroup) void {
    protocol_inspector.inspectorResetGroup(agent, group);
}

pub fn inspectorContextId(realm: Context) ?i64 {
    return protocol_inspector.inspectorContextId(realm);
}

pub fn inspectorRealmOfContextId(agent: *Agent, id: i64) ?Context {
    return protocol_inspector.inspectorRealmOfContextId(agent, id);
}

pub fn inspectorWrap(session: *engine.InspectorSession, realm: Context, value: JSValue, object_group: []const u8, allocator: std.mem.Allocator) Error![]u8 {
    return protocol_inspector.inspectorWrap(session, realm, value, object_group, allocator);
}

pub fn inspectorUnwrap(session: *engine.InspectorSession, object_id: []const u8) Error!?engine.InspectorUnwrapped {
    return protocol_inspector.inspectorUnwrap(session, object_id);
}

pub fn inspectorUnwrapWithGroup(session: *engine.InspectorSession, object_id: []const u8, allocator: std.mem.Allocator) Error!?engine.InspectorUnwrappedWithGroup {
    return protocol_inspector.inspectorUnwrapWithGroup(session, object_id, allocator);
}

pub fn inspectorFunctionLocation(realm: Context, callback: JSValue) Error!?engine.InspectorFunctionLocation {
    return protocol_inspector.inspectorFunctionLocation(realm, callback);
}

pub fn inspectorConsoleMessage(realm: Context, method: []const u8, args: []const JSValue) void {
    protocol_inspector.inspectorConsoleMessage(realm, method, args);
}

pub fn inspectorExceptionThrown(realm: Context, exception: JSValue, details: *const engine.InspectorExceptionDetails) u32 {
    return protocol_inspector.inspectorExceptionThrown(realm, exception, details);
}

pub fn inspectorExceptionRevoked(realm: Context, exception_id: u32, message: []const u8) void {
    protocol_inspector.inspectorExceptionRevoked(realm, exception_id, message);
}

pub fn inspectorKeepException(realm: Context, exception: JSValue, details: *const engine.InspectorExceptionDetails) ?*engine.InspectorException {
    return protocol_inspector.inspectorKeepException(realm, exception, details);
}

pub fn inspectorTellException(kept: *const engine.InspectorException) u32 {
    return protocol_inspector.inspectorTellException(kept);
}

pub fn inspectorReleaseException(kept: *engine.InspectorException) void {
    protocol_inspector.inspectorReleaseException(kept);
}

pub fn inspectorCaptureStack(realm: Context) ?*engine.InspectorStack {
    return protocol_inspector.inspectorCaptureStack(realm);
}

pub fn inspectorReleaseStack(stack: *engine.InspectorStack) void {
    protocol_inspector.inspectorReleaseStack(stack);
}

pub fn inspectorStackTrace(agent: *Agent, max_frames: u32, allocator: std.mem.Allocator) Error!?[]u8 {
    return protocol_inspector.inspectorStackTrace(agent, max_frames, allocator);
}

// ============================================================================
// 4.3 Running script
// ============================================================================

/// engine.holdTeardowns' rule that a hold never spans script, checked in
/// Debug builds where this adapter runs script: the operations below that
/// run a script, a module, a callback, a realm's steps or a microtask
/// checkpoint. Blink's ScriptForbiddenScope
/// (third_party/blink/renderer/platform/bindings/script_forbidden_scope.h)
/// is checked the same way, at Blink's own script entry points
/// (V8ScriptRunner). V8's v8::Isolate::DisallowJavascriptExecutionScope
/// cannot serve: it also refuses the builtins V8's API invokes - v8::Set::Add,
/// which a new wrapper's tree edges use - and a walk legitimately wraps the
/// node a range moves to (lane rangeuaf).
fn forbidScriptInHold(realm: Context) void {
    if (builtin.mode != std.builtin.OptimizeMode.Debug) return;
    if (@import("wrapper_cache.zig").teardownsHeldInRealm(realm)) @panic("script inside a teardown hold (engine.holdTeardowns)");
}

fn forbidScriptInAgentHold(agent: *Agent) void {
    if (builtin.mode != std.builtin.OptimizeMode.Debug) return;
    const holds = protocol_agents.teardownHoldsOf(agent) orelse return;
    if (holds.count != 0) @panic("script inside a teardown hold (engine.holdTeardowns)");
}

pub fn runClassicScript(realm: Context, source: engine.ScriptSource, url: []const u8, host_defined: ?engine.ScriptHostDefined, reporter: engine.Reporter) Error!void {
    return runClassicScriptWithOptions(realm, source, url, .{ .host_defined = host_defined }, reporter);
}

pub fn runClassicScriptWithOptions(realm: Context, source: engine.ScriptSource, url: []const u8, options: engine.ClassicScriptOptions, reporter: engine.Reporter) Error!void {
    forbidScriptInHold(realm);
    return protocol_scripts.runClassicScriptWithOptions(realm, source, url, options, reporter);
}

pub fn runClassicScriptRethrowingErrors(realm: Context, source: engine.ScriptSource, url: []const u8, host_defined: ?engine.ScriptHostDefined, muted_errors: bool) Error!void {
    forbidScriptInHold(realm);
    return protocol_scripts.runClassicScriptRethrowingErrors(realm, source, url, host_defined, muted_errors);
}

pub fn evaluateClassicScript(realm: Context, source: engine.ScriptSource, url: []const u8, host_defined: ?engine.ScriptHostDefined, reporter: engine.Reporter) Error!Owned {
    forbidScriptInHold(realm);
    return protocol_scripts.evaluateClassicScript(realm, source, url, host_defined, reporter);
}

pub fn evaluateClassicScriptToString(realm: Context, source: engine.ScriptSource, url: []const u8, host_defined: ?engine.ScriptHostDefined, allocator: Allocator, reporter: engine.Reporter) Error![]u8 {
    forbidScriptInHold(realm);
    return protocol_scripts.evaluateClassicScriptToString(realm, source, url, host_defined, allocator, reporter);
}

pub fn evaluateReplScript(realm: Context, source: []const u8, steps: *const engine.PromiseReactionSteps, data: ?*anyopaque) Error!engine.ReplInput {
    forbidScriptInHold(realm);
    return protocol_repl.evaluateReplScript(realm, source, steps, data);
}

pub fn compileEventHandler(realm: Context, source: *const engine.EventHandlerSource, reporter: engine.Reporter) Error!?Owned {
    return protocol_scripts.compileEventHandler(realm, source, reporter);
}

pub fn prepareToRunScript(realm: Context) Error!ScriptScope {
    return protocol_scripts.prepareToRunScript(realm);
}

pub fn cleanUpAfterRunningScript(scope: ScriptScope) void {
    protocol_scripts.cleanUpAfterRunningScript(scope);
}

pub fn runInRealm(realm: Context, steps: engine.RealmSteps, data: ?*anyopaque) Error!void {
    forbidScriptInHold(realm);
    return v8_engine.v8RunInRealm(realm, steps, data) catch |err| protocolError(err);
}

pub fn runTaskInRealm(realm: Context, steps: engine.RealmSteps, data: ?*anyopaque) Error!void {
    forbidScriptInHold(realm);
    return v8_engine.v8RunTaskInRealm(realm, steps, data) catch |err| protocolError(err);
}

pub fn performMicrotaskCheckpoint(agent: *Agent) Error!void {
    forbidScriptInAgentHold(agent);
    protocol_agents.performMicrotaskCheckpoint(agent);
}

pub fn performingMicrotaskCheckpoint(agent: *Agent) bool {
    if (waiting_agent.recordNamed(agent)) |record| if (record.own_checkpoint) return true;
    return protocol_agents.inMicrotaskCheckpoint(isolateOf(agent) orelse return false);
}

pub fn queueMicrotask(agent: *Agent, steps: engine.RealmSteps, data: ?*anyopaque) Error!void {
    return protocol_agents.queueMicrotask(agent, steps, data);
}

pub fn queueAgentMicrotask(realm: Context, steps: engine.RealmSteps, data: ?*anyopaque) Error!void {
    return protocol_agents.queueAgentMicrotask(realm, steps, data);
}

pub fn extractErrorInformation(realm: Context, value: JSValue, allocator: Allocator) Error!engine.ErrorInfo {
    return protocol_scripts.extractErrorInformation(realm, value, allocator);
}

pub fn runningScriptLocation(agent: *Agent, allocator: Allocator) Error!?engine.ScriptLocation {
    return protocol_scripts.runningScriptLocation(agent, allocator);
}

pub fn functionDefinitionLocation(realm: Context, function: JSValue, allocator: Allocator) Error!?engine.FunctionDefinitionLocation {
    return protocol_scripts.functionDefinitionLocation(realm, function, allocator);
}

pub const parseModule = protocol_modules.parseModule;
pub const parseStreamedModule = protocol_modules.parseStreamedModule;
pub const parseJSONModule = protocol_modules.parseJSONModule;
pub const createDefaultExportSyntheticModule = protocol_modules.createDefaultExportSyntheticModule;
pub const moduleRequests = protocol_modules.moduleRequests;
pub const linkModule = protocol_modules.linkModule;
pub fn evaluateModule(realm: Context, record: *engine.ModuleRecord) Error!engine.ModuleEvaluation {
    forbidScriptInHold(realm);
    return protocol_modules.evaluateModule(realm, record);
}
pub const finishDynamicImport = protocol_modules.finishDynamicImport;
pub const discardDynamicImport = protocol_modules.discardDynamicImport;
pub const releaseModuleRecord = protocol_modules.releaseModuleRecord;

// ============================================================================
// 4.4 Invoking callbacks
// ============================================================================

const protocol_callbacks = @import("protocol_callbacks.zig");

// WebIDL "invoke a callback function" (3.12) step 14, "Return", under
// "report": 14.1 clean up after running a callback, 14.2 clean up after
// running script, and only then 14.6.2 report an exception for the realm's
// global object ("call a user object's operation", 3.11: 15.1, 15.2, then
// 15.4.2). The invocation keeps what it threw
// (protocol_callbacks.DeferredReport), and the report runs here once the
// invocation is over - its DOM-algorithm scope too, which is what this
// adapter's clean up reads to know whether the JavaScript execution context
// stack is empty (protocol_callbacks.outermostCallbackCall): the "error"
// event's listeners then run at their caller's depth, as the spec has them,
// and each performs its own microtask checkpoint when that stack is empty.
// Deferred calls run last first: `leaveCallback`, then `deferred.run`.

pub fn invokeCallbackFunction(realm: Context, identifier: []const u8, callback: *const engine.CallbackFunction, this_arg: engine.CallbackThis, args: []const JSValue, behavior: engine.ExceptionBehavior) Error!engine.Completion {
    forbidScriptInHold(realm);
    // 14.6.2, after the invocation (above).
    var deferred: protocol_callbacks.DeferredReport = .{};
    defer deferred.run();
    // A native algorithm calls script: a DOM algorithm on the agent's stack
    // until the callback returns to it (dom_algorithm.zig, risk 4).
    const algorithm = dom_algorithm.enterCallback(realm);
    defer dom_algorithm.leaveCallback(algorithm);
    return protocol_callbacks.invokeCallbackFunction(realm, identifier, callback, this_arg, args, behavior, &deferred);
}

pub fn constructCallbackFunction(realm: Context, identifier: []const u8, callback: *const engine.CallbackFunction, args: []const JSValue) Error!engine.Completion {
    forbidScriptInHold(realm);
    // A native algorithm calls script: a DOM algorithm on the agent's stack
    // until the callback returns to it (dom_algorithm.zig, risk 4).
    const algorithm = dom_algorithm.enterCallback(realm);
    defer dom_algorithm.leaveCallback(algorithm);
    return protocol_callbacks.constructCallbackFunction(realm, identifier, callback, args);
}

pub fn callUserObjectOperation(realm: Context, identifier: []const u8, callback: *const engine.CallbackInterface, operation: []const u8, this_arg: engine.CallbackThis, args: []const JSValue, behavior: engine.ExceptionBehavior) Error!engine.Completion {
    forbidScriptInHold(realm);
    // 15.4.2, after the invocation (above invokeCallbackFunction).
    var deferred: protocol_callbacks.DeferredReport = .{};
    defer deferred.run();
    // A native algorithm calls script: a DOM algorithm on the agent's stack
    // until the callback returns to it (dom_algorithm.zig, risk 4).
    const algorithm = dom_algorithm.enterCallback(realm);
    defer dom_algorithm.leaveCallback(algorithm);
    return protocol_callbacks.callUserObjectOperation(realm, identifier, callback, operation, this_arg, args, behavior, &deferred);
}

/// In line, as all between its caller and the one call into V8 (protocol_callbacks.zig, "The short ways into V8").
pub inline fn invokeCallbackFunctionAs(comptime R: type, comptime return_options: engine.ReturnOptions, realm: Context, callback: *const engine.CallbackFunction, this_arg: engine.CallbackThis, args: anytype, behavior: engine.ExceptionBehavior, allocator: std.mem.Allocator) Error!engine.Returned(R) {
    forbidScriptInHold(realm);
    // 14.6.2, after the invocation (above invokeCallbackFunction).
    var deferred: protocol_callbacks.DeferredReport = .{};
    defer deferred.run();
    const algorithm = dom_algorithm.enterCallback(realm);
    defer dom_algorithm.leaveCallback(algorithm);
    return protocol_callbacks.invokeCallbackFunctionAs(R, return_options, realm, callback, this_arg, args, behavior, allocator, &deferred);
}

pub fn invokeCallbackFunctionToPromise(comptime resolution: engine.PromiseResolution, comptime identifier: []const u8, realm: Context, callback: *const engine.CallbackFunction, this_arg: engine.CallbackThis, args: anytype) Error!Owned {
    forbidScriptInHold(realm);
    const algorithm = dom_algorithm.enterCallback(realm);
    defer dom_algorithm.leaveCallback(algorithm);
    return protocol_callbacks.invokeCallbackFunctionToPromise(resolution, identifier, realm, callback, this_arg, args);
}

pub fn invokeCallbackFunctionToResult(comptime identifier: []const u8, realm: Context, callback: *const engine.CallbackFunction, this_arg: engine.CallbackThis, args: anytype) Error!?Owned {
    forbidScriptInHold(realm);
    const algorithm = dom_algorithm.enterCallback(realm);
    defer dom_algorithm.leaveCallback(algorithm);
    return protocol_callbacks.invokeCallbackFunctionToResult(identifier, realm, callback, this_arg, args);
}

pub fn constructCallbackFunctionAs(comptime R: type, comptime return_options: engine.ReturnOptions, realm: Context, callback: *const engine.CallbackFunction, args: anytype, allocator: std.mem.Allocator) Error!engine.Returned(R) {
    forbidScriptInHold(realm);
    const algorithm = dom_algorithm.enterCallback(realm);
    defer dom_algorithm.leaveCallback(algorithm);
    return protocol_callbacks.constructCallbackFunctionAs(R, return_options, realm, callback, args, allocator);
}

/// engine.constructsPlainly: whatever `value` is, nothing of a page's runs (protocol_callbacks.constructsPlainly).
pub fn constructsPlainly(realm: Context, value: JSValue) bool {
    const entered = enter(realm) catch return false;
    defer entered.leave();
    return protocol_callbacks.constructsPlainly(entered, realm, value);
}

/// engine.constructElement: the one entry into V8 where it covers the call, or the general way.
pub fn constructElement(comptime return_options: engine.ReturnOptions, realm: Context, constructor: *const engine.CallbackFunction, maker: *engine.ElementMaker, keeper: engine.ElementKeeper, allocator: std.mem.Allocator) Error!engine.ConstructedElement {
    forbidScriptInHold(realm);
    const algorithm = dom_algorithm.enterCallback(realm);
    defer dom_algorithm.leaveCallback(algorithm);
    if (try protocol_callbacks.constructElement(return_options, realm, constructor, maker, keeper, allocator)) |constructed| return constructed;
    return .{ .returned = try protocol_callbacks.constructCallbackFunctionAs(*Instance, return_options, realm, constructor, .{}, allocator) };
}

/// In line, as invokeCallbackFunctionAs.
pub inline fn callUserObjectOperationAs(comptime R: type, comptime return_options: engine.ReturnOptions, realm: Context, callback: *const engine.CallbackInterface, operation: []const u8, this_arg: engine.CallbackThis, args: anytype, behavior: engine.ExceptionBehavior, allocator: std.mem.Allocator) Error!engine.Returned(R) {
    forbidScriptInHold(realm);
    // 15.4.2, after the invocation (above invokeCallbackFunction).
    var deferred: protocol_callbacks.DeferredReport = .{};
    defer deferred.run();
    const algorithm = dom_algorithm.enterCallback(realm);
    defer dom_algorithm.leaveCallback(algorithm);
    return protocol_callbacks.callUserObjectOperationAs(R, return_options, realm, callback, operation, this_arg, args, behavior, allocator, &deferred);
}

pub fn convertFromJS(comptime T: type, realm: Context, value: JSValue, allocator: std.mem.Allocator) Error!T {
    forbidScriptInHold(realm);
    const algorithm = dom_algorithm.enterCallback(realm);
    defer dom_algorithm.leaveCallback(algorithm);
    return protocol_values.convertFromJS(T, realm, value, allocator);
}

pub fn releaseReturned(comptime R: type, allocator: std.mem.Allocator, held: engine.Held(R)) void {
    protocol_callbacks.releaseReturned(R, allocator, held);
}

/// In `realm`'s agent: a realm that cannot be entered reads nothing.
pub fn isCallable(realm: Context, value: JSValue) bool {
    const agent = support.InAgent.of(realm) orelse return false;
    defer agent.leave();
    return worker_realm.isCallable(value);
}

/// In `realm`'s agent, as isCallable.
pub fn isConstructor(realm: Context, value: JSValue) bool {
    const entered = enter(realm) catch return false;
    defer entered.leave();
    return worker_realm.isConstructor(value);
}

pub const keepCallbackFunction = protocol_callbacks.keepCallbackFunction;
pub const keepCallbackInterface = protocol_callbacks.keepCallbackInterface;
pub const keepCallbackFunctionTraced = protocol_callbacks.keepCallbackFunctionTraced;
pub const keepCallbackInterfaceTraced = protocol_callbacks.keepCallbackInterfaceTraced;
pub const keepValueTraced = protocol_tracing.keepValueTraced;
pub const noteUnwrappedTracedOwner = protocol_tracing.noteUnwrappedTracedOwner;
pub const forgetUnwrappedTracedOwner = protocol_tracing.forgetUnwrappedTracedOwner;
pub const tracedHoldValue = protocol_tracing.tracedHoldValue;
pub const tracedHoldIsEmpty = protocol_tracing.tracedHoldIsEmpty;
pub const releaseTracedHold = protocol_tracing.releaseTracedHold;
pub const traceHeld = protocol_tracing.traceHeld;
pub const traceWrapperOf = protocol_tracing.traceWrapperOf;
pub const wrapForWalk = protocol_tracing.wrapForWalk;

const protocol_weak_holds = @import("protocol_weak_holds.zig");
pub const keepValueWeak = protocol_weak_holds.keepValueWeak;
pub const weakHoldValue = protocol_weak_holds.weakHoldValue;
pub const weakHoldIs = protocol_weak_holds.weakHoldIs;
pub const weakHoldIsEmpty = protocol_weak_holds.weakHoldIsEmpty;
pub const releaseWeakHold = protocol_weak_holds.releaseWeakHold;

// ============================================================================
// 4.5 ECMAScript values
// ============================================================================

const protocol_values = @import("protocol_values.zig");
const protocol_script_stream = @import("protocol_script_stream.zig");
pub const getProperty = protocol_values.getProperty;
pub const setProperty = protocol_values.setProperty;
pub const defineOwnProperty = protocol_values.defineOwnProperty;
pub const hasProperty = protocol_values.hasProperty;
pub const hasOwnProperty = protocol_values.hasOwnProperty;
pub const thisTimeValue = protocol_values.thisTimeValue;
pub const isArrayExoticObject = protocol_values.isArrayExoticObject;
pub const objectKind = protocol_values.objectKind;
pub const keptInterface = protocol_values.keptInterface;
pub const collectionEntries = protocol_values.collectionEntries;
pub const createDate = protocol_values.createDate;
pub const typeOf = protocol_values.typeOf;
pub const sameValue = protocol_values.sameValue;
pub const sameObject = protocol_values.sameObject;
pub const identityHash = protocol_weak_holds.identityHash;
pub const toBoolean = protocol_values.toBoolean;

pub fn retainValue(realm: Context, value: JSValue) Error!Owned {
    switch (value) {
        // No engine resource to hold: by value, with nothing entered, so a
        // realm with no engine behind it (a host's stack context) will do.
        .undefined, .null, .boolean, .number => return .{ .value = value },
        // A handle of the agent the thread is in: copied, with nothing
        // entered either (support.inItsAgent; a held value a getter returns,
        // an event's data or detail).
        .handle => if (support.inItsAgent(realm)) return support.owned(ffi.v8_Global_Clone(support.handleOf(value).?) orelse return error.OperationFailed),
        else => {},
    }
    const entered = try enter(realm);
    defer entered.leave();
    // A platform object: its wrapper in its relevant realm.
    return support.owned(try support.ownGlobal(entered, value));
}

pub fn releaseValue(value: Owned) void {
    v8_engine.v8ReleaseValue(value.value);
}

pub fn throwValue(realm: Context, value: JSValue) Error!void {
    const entered = try enter(realm);
    defer entered.leave();
    // An exception that the browser made and no script has seen has its stack from here (conversions.makeException).
    const is_new_exception = value == .instance and support.lentWrapper(value.instance) == null and value.instance.implements(@import("interfaces").DOMException.State);
    const relevant = try support.Relevant.of(entered.isolate, value);
    defer relevant.release();
    if (is_new_exception) ffi.v8_PlatformWrapper_CaptureStack(entered.isolate, entered.context(), relevant.held.?);
    return value_operations.throwValue(realm, relevant.value) catch |err| protocolError(err);
}

pub const completionOf = @import("protocol_completion.zig").completionOf;

/// The innermost binding catch scope's exception set aside around `steps`
/// (v8_wrapper.cpp, "Binding catch scopes"): V8 hands a thrown exception only
/// to a TryCatch made before the throw, so the binding dispatches every
/// [CEReactions] member in one, and this sets aside and restores what it
/// holds.
pub fn withPendingExceptionSetAside(agent: *Agent, steps: *const fn (data: ?*anyopaque) void, data: ?*anyopaque) Error!void {
    const Trampoline = struct {
        steps: *const fn (data: ?*anyopaque) void,
        data: ?*anyopaque,
        fn call(raw: ?*anyopaque) callconv(.c) void {
            const self: *@This() = @ptrCast(@alignCast(raw.?));
            self.steps(self.data);
        }
    };
    var trampoline: Trampoline = .{ .steps = steps, .data = data };
    // Nothing is pending where no script has run.
    const isolate = isolateOf(agent) orelse return steps(data);
    switch (ffi.v8_WithBindingExceptionSetAside(isolate, Trampoline.call, &trampoline)) {
        // The steps ran - 1: and a termination began inside them, which stays
        // in force for the caller's script to unwind. Not an error: an error
        // says the steps did not run, and a [CEReactions] end told that pops
        // the scope the steps already popped (GH #468).
        0, 1 => return,
        // Pending outside any binding catch scope: V8 cannot reach it.
        -1 => return error.NotSupported,
        // Terminating before the steps: nothing ran.
        else => return error.ExceptionPending,
    }
}

pub const parseJsonToValue = protocol_values.parseJsonToValue;
pub const parseJsonInNewGlobal = protocol_values.parseJsonInNewGlobal;
pub const serializeJsonToBytes = protocol_values.serializeJsonToBytes;
pub const matchesPatternAttribute = protocol_values.matchesPatternAttribute;
pub const regExpCreateCheck = protocol_values.regExpCreateCheck;
pub const regExpBuiltinExecCaptures = protocol_values.regExpBuiltinExecCaptures;
pub const parseTextAsScript = protocol_values.parseTextAsScript;
pub const scriptStreamBegin = protocol_script_stream.scriptStreamBegin;
pub const scriptStreamPush = protocol_script_stream.scriptStreamPush;
pub const scriptStreamEnd = protocol_script_stream.scriptStreamEnd;
pub const scriptStreamState = protocol_script_stream.scriptStreamState;
pub const scriptStreamFinish = protocol_script_stream.scriptStreamFinish;
pub const scriptStreamRelease = protocol_script_stream.scriptStreamRelease;

// ============================================================================
// 4.6 WebIDL: ECMAScript to IDL
// ============================================================================

pub fn convertToDOMString(realm: Context, value: JSValue, allocator: Allocator) Error![]u8 {
    return webidl_conversions.convertToDOMString(realm, value, allocator) catch |err| protocolError(err);
}

pub fn convertToUSVString(realm: Context, value: JSValue, allocator: Allocator) Error![]u8 {
    return webidl_conversions.convertToUSVString(realm, value, allocator) catch |err| protocolError(err);
}

pub fn convertToUnrestrictedDouble(realm: Context, value: JSValue) Error!f64 {
    return webidl_conversions_numeric.convertToUnrestrictedDouble(realm, value) catch |err| protocolError(err);
}

pub fn convertToPlatformObject(realm: Context, value: JSValue) ?*Instance {
    return webidl_conversions.convertToPlatformObject(realm, value);
}

pub fn convertToSequenceOfPlatformObjects(realm: Context, value: JSValue, allocator: Allocator) Error![]*Instance {
    return webidl_conversions.convertToSequenceOfPlatformObjects(realm, value, allocator) catch |err| protocolError(err);
}

/// The conversion's OWNED handles, re-typed as Owned.
pub fn convertToSequenceOfObjects(realm: Context, value: JSValue, allocator: Allocator) Error![]Owned {
    const values = webidl_conversions.convertToSequenceOfObjects(realm, value, allocator) catch |err| return protocolError(err);
    defer allocator.free(values);
    const items = allocator.alloc(Owned, values.len) catch {
        for (values) |item| v8_engine.v8ReleaseValue(item);
        return error.OutOfMemory;
    };
    for (values, items) |item, *out| out.* = owned(item);
    return items;
}

pub fn convertToSequenceOfDOMStrings(realm: Context, value: JSValue, allocator: Allocator) Error!?[][]u8 {
    return webidl_conversions.convertToSequenceOfDOMStrings(realm, value, allocator) catch |err| protocolError(err);
}

pub fn convertToRecordOfStrings(realm: Context, value: JSValue, keys: engine.StringConversion, values: engine.StringConversion, allocator: Allocator) Error![]engine.StringRecordEntry {
    return webidl_conversions.convertToRecordOfStrings(realm, value, keys, values, allocator) catch |err| protocolError(err);
}

pub fn enumerableOwnPropertyKeys(realm: Context, object: JSValue, allocator: Allocator) Error![][]u8 {
    return webidl_conversions.enumerableOwnPropertyKeys(realm, object, allocator) catch |err| protocolError(err);
}

pub fn forInPropertyKeys(realm: Context, object: JSValue, allocator: Allocator) Error![][]u8 {
    return webidl_conversions.forInPropertyKeys(realm, object, allocator) catch |err| protocolError(err);
}

pub fn getCopyOfBufferSourceBytes(realm: Context, value: JSValue, allocator: Allocator) Error!?[]u8 {
    return webidl_conversions.getCopyOfBufferSourceBytes(realm, value, allocator) catch |err| protocolError(err);
}

pub fn getCopyOfAllowSharedBufferSourceBytes(realm: Context, value: JSValue, allocator: Allocator) Error!?[]u8 {
    return webidl_conversions.getCopyOfAllowSharedBufferSourceBytes(realm, value, allocator) catch |err| protocolError(err);
}

/// engine.borrowBufferSourceBytes: an ArrayBuffer's backing store, or a
/// view's window of its ArrayBuffer (a view over an on-heap typed array is
/// given an off-heap store by its Buffer() first, so the address holds) - for
/// a buffer that is not shared. One FFI call: TextDecoder.decode makes it per
/// call.
pub fn borrowBufferSourceBytes(realm: Context, value: JSValue) ?[]const u8 {
    const target = handleOf(value) orelse return null;
    const entered = enter(realm) catch return null;
    defer entered.leave();
    var data: ?*anyopaque = null;
    var length: usize = 0;
    if (!ffi.v8_BufferSource_UnsharedBytes(target, &data, &length)) return null;
    if (length == 0 or data == null) return &.{};
    return @as([*]const u8, @ptrCast(data.?))[0..length];
}

/// engine.writeIntoBufferSource: the store is the one `getCopyOfAllowSharedBufferSourceBytes` reads.
pub fn writeIntoBufferSource(realm: Context, value: JSValue, bytes: []const u8) bool {
    const target = handleOf(value) orelse return false;
    const entered = enter(realm) catch return false;
    defer entered.leave();
    var data: ?*anyopaque = null;
    var length: usize = 0;
    if (!ffi.v8_AllowSharedBufferSource_Bytes(target, &data, &length) or length < bytes.len) return false;
    if (bytes.len > 0) @memcpy(@as([*]u8, @ptrCast(data.?))[0..bytes.len], bytes);
    return true;
}

/// engine.borrowAllowSharedBufferSourceBytes: the same store.
pub fn borrowAllowSharedBufferSourceBytes(realm: Context, value: JSValue) ?[]u8 {
    const target = handleOf(value) orelse return null;
    const entered = enter(realm) catch return null;
    defer entered.leave();
    var data: ?*anyopaque = null;
    var length: usize = 0;
    if (!ffi.v8_AllowSharedBufferSource_Bytes(target, &data, &length)) return null;
    if (length == 0 or data == null) return &.{};
    return @as([*]u8, @ptrCast(data.?))[0..length];
}

const protocol_conversions = @import("protocol_conversions.zig");
pub const convertToSequence = protocol_conversions.convertToSequence;
pub const convertToBigInt = protocol_conversions.convertToBigInt;
pub const convertToSequenceOfStringPairs = protocol_conversions.convertToSequenceOfStringPairs;
pub const iterate = protocol_conversions.iterate;
pub const getIterator = protocol_conversions.getIterator;
pub const iteratorNext = protocol_conversions.iteratorNext;
pub const iteratorReturn = protocol_conversions.iteratorReturn;
pub const iteratorResult = protocol_conversions.iteratorResult;
pub const releaseIteratorRecord = protocol_conversions.releaseIteratorRecord;
pub const keepIteratorRecordTraced = protocol_conversions.keepIteratorRecordTraced;
pub const traceIteratorRecord = protocol_conversions.traceIteratorRecord;

// ============================================================================
// 4.7 WebIDL: IDL to ECMAScript
// ============================================================================

/// Each platform object becomes its wrapper in its relevant realm
/// (support.RelevantList), not the realm the array is made in.
pub fn createSequenceOfValues(realm: Context, values: []const JSValue) Error!Owned {
    const entered = try enter(realm);
    defer entered.leave();
    var relevant: support.RelevantList = undefined;
    try relevant.init(entered.isolate, values);
    defer relevant.release();
    return owned(webidl_conversions.createSequenceOfValues(entered.isolate, entered.context(), relevant.slice()) catch |err| return protocolError(err));
}

/// engine.setContinuationState: V8 keeps one value with each promise reaction and microtask, the one that was current when it was made
/// (v8_wrapper.cpp, "The continuation state").
pub fn setContinuationState(realm: Context, values: []const JSValue) Error!void {
    if (values.len == 0) {
        if (realm_entry.agentOf(realm)) |isolate| ffi.v8_Isolate_ClearContinuation(isolate);
        return;
    }
    const entered = try enter(realm);
    defer entered.leave();
    const isolate = entered.isolate;
    var relevant: support.RelevantList = undefined;
    try relevant.init(isolate, values);
    defer relevant.release();
    var given: [ffi.continuation_values_most]ffi.ContinuationValue = @splat(.{});
    for (relevant.slice(), given[0..values.len]) |value, *slot| slot.* = switch (value) {
        .undefined => .{},
        .handle => .{ .handle = handleOf(value), .kind = .handle },
        .number => |number| .{ .number = number, .kind = .number },
        // Nobody hands on anything else (dom.scheduling_state).
        else => return error.NotSupported,
    };
    if (!ffi.v8_Isolate_SetContinuation(isolate, entered.context(), &given, values.len)) return error.OperationFailed;
}

pub fn hasContinuationState(agent: *Agent) bool {
    return ffi.v8_Isolate_HasContinuation(isolateOf(agent) orelse return false);
}

pub fn continuationStateValue(realm: Context, place: u32) ?Owned {
    const isolate = realm_entry.agentOf(realm) orelse return null;
    if (!ffi.v8_Isolate_HasContinuation(isolate)) return null;
    const entered = enter(realm) catch return null;
    defer entered.leave();
    var value: ffi.ContinuationValue = .{};
    ffi.v8_Isolate_ContinuationValue(isolate, entered.context(), place, &value);
    return switch (value.kind) {
        .undefined => null,
        .handle => owned(JSValue.fromHandle(value.handle.?)),
        .number => owned(.{ .number = value.number }),
    };
}

pub fn createSequenceOfPlatformObjects(realm: Context, instances: []const *Instance) Error!Owned {
    var stack: [16]JSValue = undefined;
    const heap_buf: ?[]JSValue = if (instances.len <= stack.len) null else blk: {
        @branchHint(.cold);
        break :blk realm.allocator.alloc(JSValue, instances.len) catch return error.OutOfMemory;
    };
    defer if (heap_buf) |b| realm.allocator.free(b);
    const values = heap_buf orelse stack[0..instances.len];
    for (instances, values) |instance, *value| value.* = .{ .instance = instance };
    return createSequenceOfValues(realm, values);
}

pub fn createLocationObject(realm: Context, ordinary_target: JSValue) Error!Owned {
    const target = handleOf(ordinary_target) orelse return error.TypeError;
    const entered = try enter(realm);
    defer entered.leave();
    const object = ffi.v8_CreateLocationObject(entered.context(), @ptrCast(target)) orelse return error.OperationFailed;
    return owned(JSValue.fromHandle(object));
}

pub fn createDictionaryObject(realm: Context, members: []const engine.DictionaryMember) Error!Owned {
    const entered = try enter(realm);
    defer entered.leave();
    var stack_values: [16]JSValue = undefined;
    const heap_values: ?[]JSValue = if (members.len <= stack_values.len) null else blk: {
        @branchHint(.cold);
        break :blk realm.allocator.alloc(JSValue, members.len) catch return error.OutOfMemory;
    };
    defer if (heap_values) |b| realm.allocator.free(b);
    const values = heap_values orelse stack_values[0..members.len];
    for (members, values) |member, *value| value.* = member.value;
    var relevant: support.RelevantList = undefined;
    try relevant.init(entered.isolate, values);
    defer relevant.release();
    var stack_members: [16]engine.DictionaryMember = undefined;
    const heap_members: ?[]engine.DictionaryMember = if (members.len <= stack_members.len) null else blk: {
        @branchHint(.cold);
        break :blk realm.allocator.alloc(engine.DictionaryMember, members.len) catch return error.OutOfMemory;
    };
    defer if (heap_members) |b| realm.allocator.free(b);
    const relevant_members = heap_members orelse stack_members[0..members.len];
    for (members, relevant.slice(), relevant_members) |member, value, *out| out.* = .{ .name = member.name, .value = value };
    return owned(value_construction.createDictionaryObject(realm, relevant_members) catch |err| return protocolError(err));
}

pub fn createObservableArray(realm: Context, options: engine.ObservableArrayOptions) Error!*engine.ObservableArray {
    return observable_array.createObservableArray(realm, options) catch |err| protocolError(err);
}

pub const observableArrayItems = observable_array.observableArrayItems;
pub const observableArrayValue = observable_array.observableArrayValue;
/// Each is entered in a realm of the array's agent by its caller's binding (a
/// setter runs in script).
pub const assignObservableArray = observable_array.assignObservableArray;
pub const replaceObservableArrayItems = observable_array.replaceObservableArrayItems;

pub const createFrozenArray = protocol_conversions.createFrozenArray;

pub const createAsyncIterator = @import("protocol_async_iterator.zig").createAsyncIterator;

// ============================================================================
// 4.8 Exceptions
// ============================================================================

/// V8's embedder API reaches no EvalError or URIError intrinsic; those are
/// NotSupported.
pub fn createSimpleException(realm: Context, kind: engine.SimpleExceptionKind, message: []const u8) Error!Owned {
    const adapter_kind: runtime.SimpleExceptionKind = switch (kind) {
        .EvalError => .EvalError,
        .RangeError => .RangeError,
        .ReferenceError => .ReferenceError,
        .TypeError => .TypeError,
        .URIError => .URIError,
        .SyntaxError => return @import("protocol_values.zig").createSyntaxError(realm, message),
    };
    return owned(value_construction.createSimpleException(realm, adapter_kind, message) catch |err| return protocolError(err));
}

pub fn createDOMException(realm: Context, exception_name: []const u8, message: []const u8) Error!Owned {
    // An exception of a realm of the agent the thread is in is made with no realm entered (conversions.makeException).
    if (support.inItsAgent(realm) and realm.world == engine.main_world) {
        const made = @import("conversions.zig").makeException(ffi.v8_Isolate_GetCurrent().?, realm, exception_name, message) orelse return error.OperationFailed;
        return support.owned(ffi.v8_Global_Clone(made.wrapper) orelse return error.OperationFailed);
    }
    return owned(v8_engine.v8CreateDOMException(realm, exception_name, message) catch |err| return protocolError(err));
}

/// engine.newDOMException on V8: `makeException`'s, in its realm's agent.
pub fn newDOMException(realm: Context, exception_name: []const u8, message: []const u8) Error!*Instance {
    const entered = if (support.inItsAgent(realm)) null else try enter(realm);
    defer if (entered) |each| each.leave();
    const made = @import("conversions.zig").makeException(ffi.v8_Isolate_GetCurrent() orelse return error.OperationFailed, realm, exception_name, message) orelse return error.OperationFailed;
    return made.instance;
}

// ============================================================================
// 4.9 Promises
// ============================================================================

pub fn createPromise(realm: Context) Error!engine.PromiseCapability {
    const entered = try enter(realm);
    defer entered.leave();
    protocol_agents.countReadPath(entered.isolate, "promises_made");
    const state = v8_engine.v8CreatePromise(@ptrCast(entered.context()), protocol_agents.allocatorOf(entered.isolate)) catch |err| return protocolError(err);
    // The capability owns the promise's Global; capabilityPromise reads it
    // from the state, which every copy of the capability shares.
    return .{ .state = state };
}

/// engine.promiseAnswerComes on V8: what the realm's detach asks of each of
/// its capabilities (protocol_agents.weakenHandlesOf).
pub fn promiseAnswerComes(capability: *engine.PromiseCapability) void {
    const handle: *v8_engine.V8PromiseHandle = @ptrCast(@alignCast(capability.state));
    handle.answer_comes = true;
}

pub fn resolvePromise(capability: *engine.PromiseCapability, value: JSValue) Error!void {
    // A detached realm's promise the collector took: nothing to settle, and
    // its context must not be entered (v8_engine.v8CreatePromise).
    if (v8_engine.promiseCollected(@ptrCast(@alignCast(capability.state)))) return;
    // LoAF 4.1, prepended to WebIDL "resolve a promise": record timing info
    // for promise resolver given p and "resolve-promise".
    recordPromiseResolver(capability, .resolve);
    const resolved = switch (value) {
        // Its wrapper in its relevant realm, not the promise's.
        .instance => |instance| blk: {
            const handle: *v8_engine.V8PromiseHandle = @ptrCast(@alignCast(capability.state));
            // The promise's own agent, then its context: never the current
            // isolate in its place ([ruling bfh1-4]; realm_entry.enterContext).
            const entered = realm_entry.enterContext(handle.isolate, handle.context) catch return error.OperationFailed;
            defer entered.leave();
            const wrapper = try support.relevantWrapper(handle.isolate, instance);
            defer ffi.v8_Global_Dispose(wrapper);
            break :blk v8_engine.v8ResolvePromise(capability.state, capability.state, wrapper);
        },
        .handle => |h| v8_engine.v8ResolvePromise(capability.state, capability.state, h.ptr),
        .undefined => v8_engine.v8ResolvePromise(capability.state, capability.state, null),
        else => resolveWithConverted(capability.state, value),
    };
    return resolved catch |err| protocolError(err);
}

/// A primitive or string, converted in the promise's realm - as
/// v8RejectPromiseWithValue converts a reason.
fn resolveWithConverted(state: *anyopaque, value: JSValue) EngineError!void {
    const handle: *v8_engine.V8PromiseHandle = @ptrCast(@alignCast(state));
    // The promise's own agent, then its context ([ruling bfh1-4]).
    const entered = try realm_entry.enterContext(handle.isolate, handle.context);
    defer entered.leave();
    const converted = try realm_entry.EngineValue.of(handle.isolate, handle.context, value);
    defer converted.release();
    if (!ffi.v8_PromiseResolver_Resolve(handle.resolver, handle.context, converted.ptr)) return EngineError.PromiseError;
}

pub fn rejectPromise(capability: *engine.PromiseCapability, reason: JSValue) Error!void {
    const handle: *v8_engine.V8PromiseHandle = @ptrCast(@alignCast(capability.state));
    // A detached realm's promise the collector took: nothing to settle, and
    // its context must not be entered (v8_engine.v8CreatePromise).
    if (v8_engine.promiseCollected(handle)) return;
    // LoAF 4.1, prepended to WebIDL "reject a promise": record timing info
    // for promise resolver given p and "reject-promise".
    recordPromiseResolver(capability, .reject);
    // The promise's own agent, then its context ([ruling bfh1-4]).
    const entered = realm_entry.enterContext(handle.isolate, handle.context) catch return error.OperationFailed;
    defer entered.leave();
    const relevant = try support.Relevant.of(handle.isolate, reason);
    defer relevant.release();
    return v8_engine.v8RejectPromiseWithValue(capability.state, relevant.value) catch |err| protocolError(err);
}

/// HostHooks.recordTimingInfoForPromiseResolver for the capability's
/// promise, whose relevant realm is the context it was made in
/// (`createPromise`). A context the context manager hosts no realm for has
/// no settings object: nothing is recorded.
fn recordPromiseResolver(capability: *engine.PromiseCapability, kind: engine.PromiseResolverKind) void {
    const handle: *v8_engine.V8PromiseHandle = @ptrCast(@alignCast(capability.state));
    protocol_agents.recordTimingInfoForPromiseResolver(handle.isolate, handle.context, kind);
}

pub fn releasePromiseCapability(capability: *engine.PromiseCapability) void {
    const handle: *v8_engine.V8PromiseHandle = @ptrCast(@alignCast(capability.state));
    // A traced capability has no promise Global: its one hold cell is the
    // resolver's too, ended by v8DestroyPromiseHandle.
    if (!handle.traced and !handle.one_global) ffi.v8_Global_Dispose(@ptrCast(handle.promise));
    v8_engine.v8DestroyPromiseHandle(capability.state, handle.allocator);
}

/// engine.capabilityPromise on V8: the state's promise handle - a Global, or
/// the traced hold cell read as one - null once the collector took it.
pub fn capabilityPromise(capability: *const engine.PromiseCapability) ?JSValue {
    const handle: *const v8_engine.V8PromiseHandle = @ptrCast(@alignCast(capability.state));
    if (v8_engine.promiseCollected(handle)) return null;
    return .{ .handle = .{ .ptr = @ptrCast(handle.promise) } };
}

/// engine.keepPromiseCapabilityTraced on V8: one hold cell of the agent's
/// hold slab for the JSPromise (resolver and promise are one object), the
/// Global ended. An owner
/// with no wrapper yet is registered first (noteUnwrappedTracedOwner), as
/// engine.keepValueTracedFor does: its trace hook runs for it until it is
/// wrapped. Nothing changes on any failure.
pub fn keepPromiseCapabilityTraced(owner: *Instance, capability: *engine.PromiseCapability) Error!void {
    const handle: *v8_engine.V8PromiseHandle = @ptrCast(@alignCast(capability.state));
    if (handle.traced or v8_engine.promiseCollected(handle)) return;
    // The promise's agent only: v8_TracedHold_New opens its own HandleScope
    // and needs no context - entering the realm (a Context::Enter and a
    // heap-allocated HandleScope) was a fifth of this step's cost on every
    // read that waits (lane leak2's profile of streams.enqueue-read, [ruling
    // leak2-c3]).
    const entered = enterIsolate(handle.isolate);
    defer entered.leave();
    const cell = ffi.v8_TracedHold_New(@ptrCast(handle.promise)) orelse return error.OutOfMemory;
    @import("wrapper_cache.zig").noteUnwrappedTracedOwner(owner) catch |err| {
        ffi.v8_TracedHold_Dispose(cell);
        return err;
    };
    protocol_agents.letStrongGo(handle);
    ffi.v8_Global_Dispose(@ptrCast(handle.resolver));
    if (!handle.one_global) ffi.v8_Global_Dispose(@ptrCast(handle.promise));
    handle.resolver = @ptrCast(cell);
    handle.promise = @ptrCast(cell);
    handle.traced = true;
    handle.one_global = false;
}

/// engine.tracePromiseCapability on V8: the hold cell traced and stamped, as
/// engine.traceHeld does.
pub fn tracePromiseCapability(tracer: *Tracer, capability: *const engine.PromiseCapability) void {
    const handle: *const v8_engine.V8PromiseHandle = @ptrCast(@alignCast(capability.state));
    if (!handle.traced) return;
    ffi.v8_Tracer_TraceHeld(tracer.visitor, @ptrCast(handle.resolver));
}

/// engine.keepPromiseCapabilityStrong on V8: one Global again, listed with
/// the agent - the resolver is the promise, so one serves as both (`one_global`) -
/// made from the cell (a Global is made in the isolate's global handle
/// blocks: no JavaScript heap allocation, so no collection), then the cell
/// ended. A cell the collector already emptied is left as it is - its
/// settle does nothing, as for any collected capability.
pub fn keepPromiseCapabilityStrong(capability: *engine.PromiseCapability) Error!void {
    const handle: *v8_engine.V8PromiseHandle = @ptrCast(@alignCast(capability.state));
    if (!handle.traced or v8_engine.promiseCollected(handle)) return;
    // The agent only, as keepPromiseCapabilityTraced: v8_Global_Clone opens
    // its own HandleScope. Its realm is the one it was made in
    // (V8PromiseHandle.realm_key): a pipe's promise may stay strong across
    // tasks, where its realm's detach must find it.
    const entered = enterIsolate(handle.isolate);
    defer entered.leave();
    const global = ffi.v8_Global_Clone(@ptrCast(handle.resolver)) orelse return error.OutOfMemory;
    ffi.v8_TracedHold_Dispose(@ptrCast(handle.resolver));
    handle.resolver = @ptrCast(global);
    handle.promise = @ptrCast(global);
    handle.traced = false;
    handle.one_global = true;
    protocol_agents.holdStrongly(handle);
}

/// engine.createHeldPromise on V8: the JSPromise - which a
/// v8::Promise::Resolver is - in a cell of the agent's hold slab, and a Global
/// of it for the caller to hand out, both from the one local of one call. No
/// realm tag: neither keeps the realm. The owner first, as for a capability
/// kept traced: after the promise is made nothing here can collect.
pub fn createHeldPromise(owner: *Instance) Error!engine.HeldPromise.Made {
    const realm = owner.ctx;
    const context = contextOf(realm) orelse return error.OperationFailed;
    const isolate = realm_entry.agentOf(realm) orelse return error.OperationFailed;
    const entered = enterIsolate(isolate);
    defer entered.leave();
    try @import("wrapper_cache.zig").noteUnwrappedTracedOwner(owner);
    var promise: ?*ffi.Value = null;
    const cell = ffi.v8_HeldPromise_New(isolate, context, &promise) orelse return error.OperationFailed;
    return .{ .held = .{ .state = cell }, .promise = ownedGlobal(promise.?) };
}

/// engine.traceHeldPromise on V8: the cell traced and stamped, as
/// engine.traceHeld does.
pub fn traceHeldPromise(tracer: *Tracer, held: engine.HeldPromise) void {
    ffi.v8_Tracer_TraceHeld(tracer.visitor, held.state);
}

/// engine.resolveHeldPromiseWithDictionary on V8: one call, which takes the
/// promise out of its cell before it makes the object. A value that is no
/// JavaScript value yet is made one first, by the generic path: the promise
/// waits in a Global then, because making it can collect.
pub fn resolveHeldPromiseWithDictionary(realm: Context, held: engine.HeldPromise, shape: *const engine.DictionaryShape, values: []const JSValue) Error!void {
    invariant.assert(values.len == shape.count, @src());
    const settling = Settling.of(realm, held) orelse return;
    const entered = enterIsolate(settling.isolate);
    defer entered.leave();
    // LoAF 4.1, prepended to WebIDL "resolve a promise".
    protocol_agents.recordTimingInfoForPromiseResolverIn(settling.isolate, realm, .resolve);
    var made: value_construction.ShapeValues = undefined;
    if (made.of(values)) {
        if (!ffi.v8_HeldPromise_ResolveWithDictionary(settling.isolate, held.state, settling.context, shape, &made.values)) return error.OperationFailed;
        return;
    }
    const resolver = ffi.v8_HeldPromise_Take(settling.isolate, held.state) orelse return;
    defer ffi.v8_Global_Dispose(@ptrCast(resolver));
    const object = owned(value_construction.createShapedObject(realm, shape, values) catch |err| return protocolError(err));
    defer object.release();
    if (!ffi.v8_PromiseResolver_Resolve(resolver, settling.context, handleOf(object.value).?)) return error.OperationFailed;
}

/// engine.rejectHeldPromise on V8. The promise waits in a Global: a reason
/// that is a platform object is given as its wrapper, which may have to be
/// made.
pub fn rejectHeldPromise(realm: Context, held: engine.HeldPromise, reason: JSValue) Error!void {
    const settling = Settling.of(realm, held) orelse return;
    const isolate_entered = enterIsolate(settling.isolate);
    defer isolate_entered.leave();
    const resolver = ffi.v8_HeldPromise_Take(settling.isolate, held.state) orelse return;
    defer ffi.v8_Global_Dispose(@ptrCast(resolver));
    // LoAF 4.1, prepended to WebIDL "reject a promise".
    protocol_agents.recordTimingInfoForPromiseResolverIn(settling.isolate, realm, .reject);
    const entered = try enter(realm);
    defer entered.leave();
    const value = realm_entry.EngineValue.of(settling.isolate, settling.context, reason) catch |err| return protocolError(err);
    defer value.release();
    if (!ffi.v8_PromiseResolver_Reject(resolver, settling.context, value.ptr)) return error.OperationFailed;
}

pub fn dropHeldPromise(held: engine.HeldPromise) void {
    ffi.v8_TracedHold_Dispose(held.state);
}

/// Where a held promise settles. Null, with the hold ended, for one nothing
/// can settle any more: the collector took it, or its realm has ended.
const Settling = struct {
    isolate: *ffi.Isolate,
    context: *ffi.Context,

    fn of(realm: Context, held: engine.HeldPromise) ?Settling {
        if (!ffi.v8_TracedHold_IsEmpty(held.state)) {
            if (contextOf(realm)) |context| {
                if (realm_entry.agentOf(realm)) |isolate| return .{ .isolate = isolate, .context = context };
            }
        }
        dropHeldPromise(held);
        return null;
    }
};

/// engine.createPromiseResolvedWithDictionary on V8: one call, with no handle
/// but the promise's.
pub fn createPromiseResolvedWithDictionary(realm: Context, shape: *const engine.DictionaryShape, values: []const JSValue) Error!Owned {
    invariant.assert(values.len == shape.count, @src());
    const context = contextOf(realm) orelse return error.OperationFailed;
    const isolate = realm_entry.agentOf(realm) orelse return error.OperationFailed;
    const entered = enterIsolate(isolate);
    defer entered.leave();
    var made: value_construction.ShapeValues = undefined;
    // LoAF 4.1, prepended to WebIDL "resolve a promise".
    protocol_agents.recordTimingInfoForPromiseResolverIn(isolate, realm, .resolve);
    if (made.of(values)) return ownedGlobal(ffi.v8_Promise_ResolvedWithDictionary(isolate, context, shape, &made.values) orelse return error.OperationFailed);
    const object = owned(value_construction.createShapedObject(realm, shape, values) catch |err| return protocolError(err));
    defer object.release();
    return createResolvedPromise(realm, object.value);
}

fn contextOf(realm: Context) ?*ffi.Context {
    return @ptrCast(@alignCast(realm.engineContext() orelse return null));
}

pub fn createResolvedPromise(realm: Context, value: JSValue) Error!Owned {
    const entered = try enter(realm);
    defer entered.leave();
    const relevant = try support.Relevant.of(entered.isolate, value);
    defer relevant.release();
    return owned(value_construction.createResolvedPromise(realm, relevant.value) catch |err| return protocolError(err));
}

pub fn createRejectedPromise(realm: Context, reason: JSValue) Error!Owned {
    const entered = try enter(realm);
    defer entered.leave();
    const relevant = try support.Relevant.of(entered.isolate, reason);
    defer relevant.release();
    return owned(value_construction.createRejectedPromise(realm, relevant.value) catch |err| return protocolError(err));
}

/// ECMAScript PromiseResolve(%Promise%, x) in `realm`
/// (protocol_support.promiseResolve).
pub fn promiseResolve(realm: Context, value: JSValue) Error!engine.Completion {
    const entered = try enter(realm);
    defer entered.leave();
    const x = try support.ownGlobal(entered, value);
    defer ffi.v8_Global_Dispose(x);
    return switch (try support.promiseResolve(entered, x)) {
        .normal => |promise| .{ .normal = support.owned(promise) },
        .thrown => |thrown| .{ .throw = support.owned(thrown) },
    };
}

pub const reactToPromise = @import("protocol_promises.zig").reactToPromise;
pub const reactToPromiseFor = @import("protocol_promises.zig").reactToPromiseFor;

/// engine.createPromiseOfUndefined: PerformPromiseThen(promise, F, undefined, a
/// new capability), F a native function that returns undefined.
pub fn createPromiseOfUndefined(realm: Context, promise: JSValue) Error!Owned {
    const entered = try enter(realm);
    defer entered.leave();
    const target = handleOf(promise) orelse return error.TypeError;
    const derived = ffi.v8_Promise_ThenUndefined(entered.context(), target) orelse return error.OperationFailed;
    return support.owned(derived);
}

/// engine.queueRealmMicrotask: one native microtask of V8's on the realm's
/// queue (protocol_agents.enqueueRealmMicrotask, GitHub #658). A realm with
/// no finalizer list - a context the host made by hand - or an isolate
/// createAgent did not make has no native path: for it, a reaction to an
/// already-fulfilled promise, whose weak handle and the realm's end give the
/// dropped end (protocol_promises.zig).
pub fn queueRealmMicrotask(realm: Context, steps: *const engine.PromiseReactionSteps, data: ?*anyopaque) Error!void {
    protocol_agents.enqueueRealmMicrotask(realm, steps, data) catch |err| switch (err) {
        error.NotSupported => return queueRealmMicrotaskAsReaction(realm, steps, data),
        else => return err,
    };
}

/// engine.queueFunctionMicrotask: the function in the record of V8's native
/// microtask (GitHub #657, #665).
pub inline fn queueFunctionMicrotask(realm: Context, comptime host: engine.FunctionMicrotask, callback: engine.BorrowedCallbackFunction) Error!bool {
    return protocol_agents.enqueueFunctionMicrotask(realm, host, callback);
}

fn queueRealmMicrotaskAsReaction(realm: Context, steps: *const engine.PromiseReactionSteps, data: ?*anyopaque) Error!void {
    const isolate = realm_entry.madeAgentOf(realm) orelse return error.OperationFailed;
    var pending: struct {
        realm: Context,
        steps: *const engine.PromiseReactionSteps,
        data: ?*anyopaque,
        result: Error!void = error.OperationFailed,

        fn run(raw: ?*anyopaque) callconv(.c) void {
            const self: *@This() = @ptrCast(@alignCast(raw.?));
            const promise = createResolvedPromise(self.realm, .undefined) catch |err| {
                self.result = err;
                return;
            };
            defer promise.release();
            self.result = reactToPromise(self.realm, promise.value, self.steps, self.data);
        }
    } = .{ .realm = realm, .steps = steps, .data = data };
    // V8's automatic policy may checkpoint when either nested API call
    // leaves. Hold it off until both operations have returned to the host.
    ffi.v8_RunWithMicrotasksSuppressed(isolate, @TypeOf(pending).run, &pending);
    return pending.result;
}

/// A `.handle` is a Global either way it is tagged; the FFI leaves anything
/// but a promise alone.
pub fn markPromiseAsHandled(realm: Context, promise: JSValue) void {
    const value = handleOf(promise) orelse return;
    const entered = enter(realm) catch return;
    defer entered.leave();
    ffi.v8_Promise_MarkAsHandled(value);
}

pub fn promiseIsHandled(realm: Context, promise: JSValue) bool {
    const value = handleOf(promise) orelse return false;
    const entered = enter(realm) catch return false;
    defer entered.leave();
    return ffi.v8_Promise_HasHandler(value);
}

// ============================================================================
// 4.10 Buffers
// ============================================================================

pub fn createArrayBuffer(realm: Context, bytes: []const u8) Error!Owned {
    const entered = try enter(realm);
    defer entered.leave();
    return ownedGlobal(v8_engine.v8CreateArrayBuffer(@ptrCast(entered.context()), bytes) catch |err| return protocolError(err));
}

pub fn allocateArrayBuffer(realm: Context, byte_length: usize) Error!Owned {
    const entered = try enter(realm);
    defer entered.leave();
    return ownedGlobal(ffi.v8_ArrayBuffer_Allocate(byte_length) orelse return error.OperationFailed);
}

pub fn createArrayBufferView(realm: Context, view_type: engine.ViewType, buffer: JSValue, byte_offset: usize, length: usize) Error!Owned {
    const target = handleOf(buffer) orelse return error.TypeError;
    const kind: ffi.ViewKind = switch (view_type) {
        .int8_array => .int8,
        .uint8_array => .uint8,
        .uint8_clamped_array => .uint8_clamped,
        .int16_array => .int16,
        .uint16_array => .uint16,
        .int32_array => .int32,
        .uint32_array => .uint32,
        .float32_array => .float32,
        .float64_array => .float64,
        .bigint64_array => .bigint64,
        .biguint64_array => .biguint64,
        .data_view => .data_view,
        .float16_array => .float16,
    };
    const entered = try enter(realm);
    defer entered.leave();
    return ownedGlobal(ffi.v8_ArrayBufferView_New(kind, target, byte_offset, length) orelse return error.OperationFailed);
}

pub fn describeArrayBufferView(realm: Context, value: JSValue) ?engine.ArrayBufferViewDescription {
    const entered = enter(realm) catch return null;
    defer entered.leave();
    return array_buffer_views.describeArrayBufferView(value);
}

pub fn writeIntoArrayBufferView(realm: Context, view: JSValue, bytes: []const u8, starting_offset: usize) Error!void {
    const entered = try enter(realm);
    defer entered.leave();
    return array_buffer_views.writeIntoArrayBufferView(view, bytes, starting_offset) catch |err| protocolError(err);
}

pub fn borrowArrayBufferBytes(realm: Context, buffer: JSValue) ?[]u8 {
    const target = handleOf(buffer) orelse return null;
    const entered = enter(realm) catch return null;
    defer entered.leave();
    var data: ?*anyopaque = null;
    var byte_length: usize = 0;
    if (!ffi.v8_ArrayBuffer_Bytes(target, &data, &byte_length)) return null;
    const bytes: [*]u8 = @ptrCast(data orelse return @constCast(&[_]u8{}));
    return bytes[0..byte_length];
}

pub fn isDetachedBuffer(realm: Context, buffer: JSValue) bool {
    const target = handleOf(buffer) orelse return false;
    const entered = enter(realm) catch return false;
    defer entered.leave();
    return ffi.v8_ArrayBuffer_IsDetachedValue(target);
}

pub fn canTransferArrayBuffer(realm: Context, buffer: JSValue) bool {
    const target = handleOf(buffer) orelse return false;
    const entered = enter(realm) catch return false;
    defer entered.leave();
    return ffi.v8_ArrayBuffer_CanTransfer(target);
}

pub fn transferArrayBuffer(realm: Context, buffer: JSValue) Error!Owned {
    const target = handleOf(buffer) orelse return error.TypeError;
    const entered = try enter(realm);
    defer entered.leave();
    return ownedGlobal(ffi.v8_ArrayBuffer_Transfer(target) orelse return error.TypeError);
}

pub fn getViewedArrayBuffer(realm: Context, view: JSValue) Error!Owned {
    const target = handleOf(view) orelse return error.TypeError;
    const entered = try enter(realm);
    defer entered.leave();
    return ownedGlobal(ffi.v8_ArrayBufferView_Buffer(target) orelse return error.TypeError);
}

// ============================================================================
// 4.11 Structured serialization
// ============================================================================

pub fn structuredSerializeForStorage(realm: Context, value: JSValue, allocator: Allocator) Error![]u8 {
    return v8_engine.v8StructuredSerializeForStorage(realm, value, allocator) catch |err| protocolError(err);
}

pub fn structuredSerializeForStorageWithAttachments(realm: Context, value: JSValue, allocator: Allocator) Error!engine.SerializedForStorage {
    return v8_engine.v8StructuredSerializeForStorageWithAttachments(realm, value, allocator) catch |err| protocolError(err);
}

pub fn structuredDeserialize(realm: Context, bytes: []const u8) Error!Owned {
    return owned(v8_engine.v8StructuredDeserialize(realm, bytes) catch |err| return protocolError(err));
}

pub fn structuredSerializeWithTransfer(realm: Context, value: JSValue, transfer_list: []const JSValue, check: engine.TransferableCheck, check_data: ?*anyopaque, allocator: Allocator) Error!engine.SerializedWithTransfer {
    return structured_serialization.structuredSerializeWithTransfer(realm, value, transfer_list, check, check_data, allocator) catch |err| protocolError(err);
}

pub fn structuredDeserializeWithTransfer(realm: Context, serialized: []const u8, array_buffers: []const []const u8, transferred: []const *Instance) Error!Owned {
    return structuredDeserializeWithOptions(realm, serialized, .{ .array_buffers = array_buffers, .transferred = transferred });
}

pub fn clonePlainData(realm: Context, value: JSValue) Error!?Owned {
    return owned((structured_serialization.clonePlainData(realm, value) catch |err| return protocolError(err)) orelse return null);
}

pub fn structuredDeserializeWithOptions(realm: Context, serialized: []const u8, options: engine.StructuredDeserializeOptions) Error!Owned {
    return owned(structured_serialization.structuredDeserializeWithOptions(realm, serialized, options) catch |err| return protocolError(err));
}
pub fn retainSharedMemory(memory: *engine.SharedMemory) void {
    ffi.v8_SharedMemory_Retain(@ptrCast(memory));
}
pub fn releaseSharedMemory(memory: *engine.SharedMemory) void {
    ffi.v8_SharedMemory_Release(@ptrCast(memory));
}

// ============================================================================
// 4.11a WebAssembly Web API 2 [webassembly_streaming] (protocol_webassembly.zig)
// ============================================================================

pub const appendWebAssemblyResponseBytes = protocol_webassembly.appendWebAssemblyResponseBytes;
pub const finishWebAssemblyResponse = protocol_webassembly.finishWebAssemblyResponse;
pub const abortWebAssemblyResponse = protocol_webassembly.abortWebAssemblyResponse;

// ============================================================================
// 4.12 Platform objects
// ============================================================================

/// engine.bindConstructed: the trampoline's receiver becomes `instance`'s
/// wrapper (binding_plumbing.Construction).
pub fn bindConstructed(instance: *Instance) Error!bool {
    return @import("binding_plumbing.zig").Construction.bindOf(instance) catch |err| return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        else => error.OperationFailed,
    };
}

/// engine.hasWrapper: a wrapper in ANY world - the wrapper cache of the
/// realm it was created in, or a node's own slot, then (once its Browser made
/// an isolated world: one load until then) each world realm's cache of its
/// realm group (protocol_worlds.hasWrapperInOtherWorld). "Has script seen
/// it" asks every world: a caller that frees an instance it finds unwrapped
/// must not free one only a world's wrapper reaches (main's ruling of
/// 2026-11-23 12:17 PM ET, lane rc8; Blink keeps a wrapper per world in each
/// world's DOMDataStore, and any of them keeps its object).
///
/// An object that is no node says itself which record its main world's
/// wrapper has: whoever asks of one that script just handed in, as the steps
/// that make `response.headers`, asks no more than that word (GitHub #2653).
pub fn hasWrapper(instance: *Instance) callconv(hot) bool {
    const wrapper_cache = @import("wrapper_cache.zig");
    // (The cache first: in a realm with none nothing was ever wrapped, and of the object no more than its realm is read.)
    if (instance.ctx.getV8WrapperCacheStorage()) |storage| if (instance.vtable.counted == null and !@as(*const wrapper_cache.WrapperCache, @ptrCast(@alignCast(storage))).world) {
        // (None: an event that the browser fired at a page that did not look at it. Only an isolated world may have one then.)
        if (wrapper_cache.mainRecordOf(instance) != null) return true;
        return protocol_worlds.realmMayHaveWorlds(instance.ctx) and protocol_worlds.hasWrapperInOtherWorld(instance);
    };
    return hasWrapperElsewhere(instance);
}

/// `hasWrapper` of a node, of an object of an isolated world's realm, and in a realm that waits for its context.
noinline fn hasWrapperElsewhere(instance: *Instance) bool {
    @import("wrapper_cache.zig").countSearch(instance.ctx.getV8WrapperCacheStorage());
    if (hasOwnRealmWrapper(instance)) return true;
    if (!protocol_worlds.realmMayHaveWorlds(instance.ctx)) return false;
    return protocol_worlds.hasWrapperInOtherWorld(instance);
}

/// A wrapper in `instance`'s own realm's cache - a node's, in its own slot
/// (node_wrappers).
fn hasOwnRealmWrapper(instance: *Instance) bool {
    const cache = instance.ctx.getV8WrapperCacheStorage() orelse return @import("waiting_realm.zig").keeps(instance);
    if (instance.vtable.counted != null) return @import("node_wrappers.zig").hasWrapper(instance);
    return v8_engine.v8GetWrapperForInstance(cache, cache, instance) != null;
}

/// engine.instanceStorageChanged: the share the instance's record has of the
/// agent's figure of what live wrappers keep, worked out again. A node's
/// memory is its Browser's to tell (runtime.BrowserScope.dom_memory): nothing.
pub fn instanceStorageChanged(instance: *Instance) void {
    @import("wrapper_cache.zig").storageChanged(instance);
}

/// engine.ownByWrapper in a realm that waits for its context.
pub fn ownByWaitingRealm(instance: *Instance) Error!bool {
    return @import("waiting_realm.zig").own(instance);
}

/// engine.keepPlatformObjectAliveChecked: a node's keep in its agent's keep
/// table (node_wrappers.keepChecked); any other instance's on its realm's
/// wrapper cache record, or in the table its wrapper takes it from
/// (wrapper_cache.holdForPendingActivity).
pub fn keepPlatformObjectAliveChecked(instance: *Instance) Error!void {
    return worker_realm.keepPlatformObjectAlive(instance);
}

pub fn releasePlatformObject(instance: *Instance) void {
    worker_realm.releasePlatformObject(instance);
}

pub fn platformObjectDestroyed(instance: *Instance) void {
    context_manager.markInstanceCleanedUp(instance);
}

/// engine.deferTeardowns: the agent's finalizers flag their entries
/// instead of tearing them down (wrapper_cache.TeardownHolds).
pub fn deferTeardowns(realm: Context) void {
    @import("wrapper_cache.zig").deferTeardowns(realm);
}

/// engine.resumeTeardowns: the last resume runs the flagged teardowns.
pub fn resumeTeardowns(realm: Context) void {
    @import("wrapper_cache.zig").resumeTeardowns(realm);
}

/// engine.beginNativeFrame (engine.enterNativeFrame's engine half): a frame of the agent's call roots
/// (dom_algorithm.enterNative).
pub fn beginNativeFrame(agent: *Agent) usize {
    return dom_algorithm.enterNative(agent);
}

/// engine.keepInNativeFrame: among the hand-offs of the agent's call roots
/// (dom_algorithm.keepWrapper), which hold a wrapper of the main world. Where a
/// world may be handed the object too, they may hold that world's.
pub fn keepInNativeFrame(instance: *Instance) bool {
    const isolate = realm_entry.agentOf(instance.ctx) orelse return false;
    if (ffi.v8_Isolate_GetCurrent() != isolate or protocol_worlds.realmMayHaveWorlds(instance.ctx)) return false;
    return dom_algorithm.keepWrapper(isolate, instance);
}

/// engine.FrameHold: a handle scope of the algorithm's own, with one local, of the wrapper that the object has in the main world or
/// that is made in one entry into V8 where its realm knows what of (conversions.plainWrapper). Not where a world may be handed the
/// object too, as `keepInNativeFrame`.
///
/// `keepInNativeFrame`'s Global, with its place among the call roots, was 390 of the 11,200 instructions of a controller that is made,
/// listened to and aborted, and as many of every event that the browser fires.
pub const FrameHold = struct {
    keep: ffi.WrapperKeep = .{},
    /// Debug builds: what `leave` is asked by (`refused`).
    entered: if (checked) Entered else void = if (checked) .{} else {},

    const checked = builtin.mode == .debug;
    const Entered = struct {
        at: ?*const FrameHold = null,
        /// The agent's newest before it.
        outer: ?*const FrameHold = null,
        of: ?*isolate_templates.IsolateTemplates = null,
    };

    pub fn enter(self: *FrameHold, instance: *Instance) bool {
        const isolate = realm_entry.agentOf(instance.ctx) orelse return false;
        if (ffi.v8_Isolate_GetCurrent() != isolate or protocol_worlds.realmMayHaveWorlds(instance.ctx)) return false;
        const wrapper = @import("conversions.zig").plainWrapper(isolate, instance) orelse return false;
        self.keep.enter(isolate, @ptrCast(wrapper));
        if (comptime checked) {
            const of = isolate_templates.getTemplateStorage(isolate).?;
            self.entered = .{ .at = self, .outer = of.frame_hold, .of = of };
            of.frame_hold = self;
        }
        return true;
    }

    pub fn leave(self: *FrameHold) void {
        if (comptime checked) {
            if (self.refused()) |why| std.debug.panic("a frame's hold is left ({s}): V8 would end another's scope for it, and what that one keeps is nobody's from there", .{why});
            self.entered.of.?.frame_hold = self.entered.outer;
            self.entered = .{};
        }
        self.keep.leave();
    }

    /// Debug builds: why this one may not be left now, or null.
    pub fn refused(self: *const FrameHold) ?[]const u8 {
        if (self.entered.at != self) return if (self.entered.at == null) "it was not entered" else "it moved since it was entered";
        if (self.entered.of.?.frame_hold != self) return "one entered after it still stands";
        return null;
    }

    /// Debug builds: how many stand in the current agent, for tests: none between tasks.
    pub fn standing() usize {
        if (comptime !checked) return 0;
        const of = isolate_templates.getTemplateStorage(ffi.v8_Isolate_GetCurrent() orelse return 0) orelse return 0;
        var count: usize = 0;
        var at = of.frame_hold;
        while (at) |hold| : (at = hold.entered.outer) count += 1;
        return count;
    }
};

/// engine.keepForCall: one of the agent's call roots (dom_algorithm.keepForCall). What is no handle has nothing to keep.
pub fn keepForCall(realm: Context, value: Owned) Error!bool {
    const handle = support.handleOf(value.value) orelse return true;
    const isolate = realm_entry.agentOf(realm) orelse return false;
    if (ffi.v8_Isolate_GetCurrent() != isolate or !dom_algorithm.hasFrame(isolate)) return false;
    try dom_algorithm.keepForCall(isolate, handle);
    return true;
}

/// engine.endNativeFrame (engine.NativeFrame.leave; dom_algorithm.leaveNative).
pub fn endNativeFrame(agent: *Agent, mark: usize) void {
    dom_algorithm.leaveNative(agent, mark);
}

const protocol_tracing = @import("protocol_tracing.zig");
pub const traceChildChecked = protocol_tracing.traceChildChecked;
pub const traceEachOther = protocol_tracing.traceEachOther;
pub const traceChildFromWrappers = protocol_tracing.traceChildFromWrappers;
pub const forgetTracedChild = protocol_tracing.forgetTracedChild;
pub const traceValueChecked = protocol_tracing.traceValueChecked;
pub const valueInPlace = protocol_tracing.valueInPlace;
pub const keepValueInPlace = protocol_tracing.keepValueInPlace;
pub const tracedValue = protocol_tracing.tracedValue;
pub const joinOpaqueRoot = @import("wrapper_cache.zig").joinOpaqueRoot;
pub const leaveOpaqueRoot = @import("wrapper_cache.zig").leaveOpaqueRoot;
pub const keepOpaqueRoot = @import("wrapper_cache.zig").keepOpaqueRoot;

/// engine.traceNodeWrapper / traceVisitOnce (the wrapper redesign's P5,
/// design 4.4): the walk names wrappers through the cppgc visitor of the
/// collection's atomic pause, deduplicated per collection in the agent's
/// registry (node_wrappers.zig "The walk").
pub const traceNodeWrapper = @import("node_wrappers.zig").traceNodeWrapper;
/// engine.keepWrapperInYoungCollections (refcount step 8; lane worlds2,
/// GitHub #112): a node's slot (node_wrappers.zig), or any other object's
/// wrapper cache records (wrapper_cache.zig), made references young
/// collections keep.
pub const keepWrapperInYoungCollections = @import("wrapper_cache.zig").keepWrapperInYoungCollections;
pub const traceVisitOnce = @import("node_wrappers.zig").traceVisitOnce;

// ============================================================================
// 4.13 Diagnostics tier
// ============================================================================

pub fn heapStatistics(agent: *Agent) engine.HeapStatistics {
    var statistics: engine.HeapStatistics = .{ .used = 0, .total = 0, .external = 0, .realm_count = 0, .detached_realm_count = 0 };
    const isolate = isolateOf(agent) orelse return statistics;
    ffi.v8_Isolate_GetHeapUsage(isolate, &statistics.used, &statistics.total, null);
    // External: all V8 counts toward its collections - its ArrayBuffers'
    // backing stores and the host's DOM it was told about (external_memory.zig) -
    // not HeapStatistics' figure, which is the backing stores alone in 13.1.
    statistics.external = ffi.v8_Isolate_GetExternalMemory(isolate);
    ffi.v8_Isolate_GetContextCounts(isolate, &statistics.realm_count, &statistics.detached_realm_count);
    return statistics;
}

pub fn writeHeapSnapshot(agent: *Agent, path: [:0]const u8) bool {
    return ffi.v8_Debug_WriteHeapSnapshot(waiting_agent.isolateOf(agent) orelse return false, path.ptr);
}

/// The adapter's counters, every one cumulative or live as its comment says:
/// - live handles by kind: Globals created minus disposed, of the whole
///   process. `live_object_globals` is counted per handle and
///   `live_context_globals` where one is made and released, both in the test
///   executables, the bug-finding WPT runner and gc_bench alone
///   (-DCRANE_COUNT_LIVE_HANDLES=1);
///   `live_string_globals`, per handle, in gc_bench's build alone
///   (-DCRANE_TRACK_GLOBALS=1). 0 in every other build: a browser reads none;
/// - `global_handle_bytes`: V8's used global handle bytes for the current
///   isolate (0 with none), which counts every Global whoever made it;
/// - `global_handle_capacity_bytes`: the bytes of every block V8's global
///   handle table holds for the current isolate (0 with none), in use or
///   not - it never falls, so it is the most Globals alive at one moment so
///   far, to the next block of 256 (v8_Isolate_GetGlobalHandleCapacityBytes);
/// - `wrapper_cache_entries`: the wrappers every realm's wrapper cache on this
///   thread holds, each keeping its instance alive until the wrapper dies;
/// - `wrapper_cache_pool_bytes`: the memory of the record pools of those
///   caches, in use or not (a pool gives a chunk back when its last record is
///   freed: wrapper_cache.zig `Chunk`);
/// - `node_wrappers`: the current isolate's agent's node wrappers alive, each
///   in its node's own slot and holding one counted reference on the node
///   (node_wrappers.zig; never in a wrapper cache since the wrapper
///   redesign's P2);
/// - `full_gc_count`, `full_gc_pause_max_us`, `full_gc_pause_p95_us`: the
///   current isolate's (its agent's) full collections since it was made, the
///   longest pause and the 95th percentile of the last 1,024, in
///   microseconds; a pause is V8's GC prologue to its epilogue for one
///   mark-compact, which brackets the atomic pause (v8_wrapper.cpp
///   GCPauses); 0 with no isolate current. The wrapper redesign's baseline
///   (tmp/redesign/wrapper-redesign-design.md section 7, P0);
/// - `full_gcs_by_the_clock`: those of `full_gc_count` that V8 began because
///   the agent had allocated little for some seconds, whatever its objects hold
///   (V8's memory reducer; v8_wrapper.cpp isMemoryReducer); 0 but in the
///   builds that test Crane;
/// - `minor_gc_count`: the current isolate's young-generation collections
///   (scavenges and minor mark-sweeps) since it was made, cumulative - where
///   V8 may drop an unmodified node wrapper (design 4.11, P8); 0 with no
///   isolate current;
/// - `node_wrapper_walks`, `wrapper_trace_check_failures`: the current
///   isolate's walks so far - anchors and keeps whose tree the collector
///   asked the host about (the wrapper redesign's P5, node_wrappers.zig "The
///   walk") - and the walk oracle's findings (-Dv8-wrapper-trace-check; 0 in
///   every other build), cumulative; 0 with no isolate current;
/// - `node_wrapper_walk_lookups`: the current isolate's look-ups so far in
///   the set of trees a collection has walked (engine.traceVisitOnce);
/// - `node_wrapper_table_bytes`: what the current isolate's V8 is told, as
///   external memory, of the pointer-table entries left by node wrappers
///   dropped since its last full collection began (v8_wrapper.cpp
///   `reportDroppedTableEntries`); 0 with no isolate current;
/// - `wrapped_instance_bytes_live`, `wrapped_instance_bytes_reported`,
///   `wrapped_instance_mispredictions`: what the instances behind the
///   current isolate's live non-node wrappers hold (v8_wrapper.cpp, "What
///   the instances behind non-node wrappers hold"), how much of it V8 holds
///   now as external memory, and how many times a full collection took a
///   record's share out while its wrapper lived (wrapper_cache.zig
///   `heldAgain`; expected 0); 0 with no isolate current;
/// - `node_anchors_registered`: the current isolate's node anchors that name
///   a node - those whose wrapper may still live - now;
/// - `node_anchors_dropped_waiting`: anchors whose wrapper a scavenge
///   dropped, a node's or any other platform object's, or that were made
///   ahead for nodes, and that wait for the next wrap of their kind now
///   (v8_wrapper.cpp SpareAnchors);
/// - `node_anchors_made`, `node_anchors_reused`: the current isolate's
///   anchors made on the C++ heap so far, of nodes and of other platform
///   objects, and the wraps that took one that waited;
/// - `kept_buffer_bytes`: the memory of freed array buffers that the process keeps for the
///   next ones (releaseFreedBuffers).
/// - `young_wrappers`: 1 in a build whose wrappers have no handle of V8's until a
///   collection finds them alive, 0 with -Dv8-young-objects=false
///   (engine_build.zig);
/// - `plain_node_wraps`, `plain_object_wraps`: the current isolate's node
///   wrappers made in one entry so far (plain_node_wrap.zig), of the ones
///   made, and other platform objects' (plain_object_wrap.zig) - these two,
///   `node_anchors_reused` and `node_anchors_dropped_waiting` are counted in
///   the builds that test alone, and are 0 in Crane as it ships
///   (engine_build_protocol.zig `LinkRequest.for_tests`);
/// - `plain_object_ends`: the current isolate's objects that are no nodes
///   freed without their destruction chain so far (wrapper_cache.zig), and
///   `plain_object_runs`, the runs of them that were ended together, counted
///   in the builds that test alone;
/// - `node_wrapper_handles`: the current isolate's node wrappers that got a
///   handle so far, from the start or from the collection that found them
///   alive (young_nodes.zig), counted in the builds that test alone;
/// - `node_wraps_by_calls`: the current isolate's node wrappers that were made and
///   linked by calls of V8's so far, and not in one step (young_nodes.zig `make`),
///   counted in the builds that test alone;
/// - `young_wrapper_places`: how many wrappers of nodes the current isolate's list
///   of young ones has room for (young_nodes.zig);
/// - `arrays_on_engine_heap`: the Uint8Arrays of a few bytes that the binding
///   made on V8's own heap so far (v8_FunctionCallbackInfo_SetReturnUtf8),
///   counted in the builds that test alone;
/// - `node_anchor_weak_ns_max`, `node_anchor_weak_slots_max`: the anchors'
///   weak processing in one full collection at most - its walk over the
///   registry's slots, and the slots (v8_wrapper.cpp GCPhaseStats);
/// - `gc_atomic_*_us_max`, `cpp_atomic_*_us_max`: one full collection's
///   atomic pause at most, whole and by phase (mark, weak, compact, sweep),
///   for the whole heap and for the C++ heap's share, as V8 reports them to
///   the isolate's metrics recorder (GCPhaseStats; gc_bench's build only,
///   0 in every other) - with the two above, where a pause goes (lane wr1
///   batch 8); 0 with no isolate current;
/// - `globals_created`: Globals made through the wrapper's tracked path,
///   cumulative - 0 but in the builds that test Crane (v8_wrapper.cpp
///   COUNT_FOR_TESTS);
/// - `object_globals_from.<entry point>`: Global<Object> creations by the FFI
///   entry point that made them, cumulative - which of them a per-element
///   leak comes from;
/// - `live_agents`: agents createAgent made that are not yet destroyed, each
///   with its realms (protocol_agents.liveAgentCount);
/// - `cpp_heap_used_bytes`: the bytes of the objects on the current isolate's
///   C++ heap (cppgc, every agent's since the wrapper redesign's P3), 0 with
///   no isolate current - counted by V8 itself, which collects by it
///   (Heap::GlobalSizeOfObjects);
/// - `cage_budget_capacity_bytes`, `cage_budget_granted_bytes`,
///   `cage_budget_refusals`: the process's budget for V8's one
///   pointer-compression cage (cage_budget.zig; GH #422) - its capacity, what
///   the live agents' grants hold of it, and the asks it refused,
///   cumulative;
/// - `script_traces_made`, `script_traces_shared`, `script_traces_alive`: the
///   traces that V8 made for exceptions of the current isolate's scripts, the
///   exceptions that took one that was there (both counted in the builds that
///   test alone), and the traces that live (v8_wrapper.cpp ScriptTraces);
/// - `throws_with_no_message`: the exceptions that members of the browser's
///   threw on the current isolate and V8 made no message of, since each knows
///   its calls (v8_Isolate_ThrowMade), counted in the builds that test alone;
/// - `flag_writes`: how many times V8 flags were set outside the start
///   (v8_SetFlagsFromString) - V8 cannot read its flags back, and they
///   freeze when it starts, so a write before the start is the one way to
///   change the flags of every later user of the process;
/// and, where the Phase 5 instrument is compiled in, how many agent-ownership
/// checks failed and - where each check is counted, Debug builds - how many
/// ran (isolate_ownership.zig) - hosts read "not measured" when neither is
/// reported, and "checks not counted" when only the violations are.
pub fn diagnosticCounters(allocator: Allocator) Error![]engine.Counter {
    var full_gcs: u64 = 0;
    var full_gc_max_us: u64 = 0;
    var full_gc_p95_us: u64 = 0;
    ffi.v8_Debug_FullGCPauses(ffi.v8_Isolate_GetCurrent(), &full_gcs, &full_gc_max_us, &full_gc_p95_us);
    var anchors: ffi.NodeAnchorStats = .{};
    ffi.v8_Debug_NodeAnchorStats(ffi.v8_Isolate_GetCurrent(), &anchors);
    const walk_counts = @import("node_wrappers.zig").walkCountsOfCurrent();
    const handles = [_]engine.Counter{
        .{ .name = "live_string_globals", .value = ffi.v8_Debug_LiveStringGlobals() },
        .{ .name = "live_context_globals", .value = ffi.v8_Debug_LiveContextGlobals() },
        .{ .name = "live_object_globals", .value = ffi.v8_Debug_LiveObjectGlobals() },
        .{ .name = "live_weak_callback_data", .value = ffi.v8_Debug_LiveWeakCallbackData() },
        // V8's own count (used_global_handles_size) for the current isolate:
        // no bookkeeping of ours in it, so it is the cross-check on the
        // counters above.
        .{ .name = "global_handle_bytes", .value = if (ffi.v8_Isolate_GetCurrent()) |isolate| @intCast(ffi.v8_Isolate_GetGlobalHandleBytes(isolate)) else 0 },
        // What V8 keeps for the table whether the handles live or not: the
        // peak, which only the isolate's end gives back.
        .{ .name = "global_handle_capacity_bytes", .value = if (ffi.v8_Isolate_GetCurrent()) |isolate| @intCast(ffi.v8_Isolate_GetGlobalHandleCapacityBytes(isolate)) else 0 },
        .{ .name = "wrapper_cache_entries", .value = @intCast(@import("wrapper_cache.zig").liveEntryCount()) },
        .{ .name = "node_wrappers", .value = @intCast(@import("node_wrappers.zig").liveCount()) },
        .{ .name = "full_gc_count", .value = @intCast(full_gcs) },
        .{ .name = "full_gc_pause_max_us", .value = @intCast(full_gc_max_us) },
        .{ .name = "full_gc_pause_p95_us", .value = @intCast(full_gc_p95_us) },
        .{ .name = "full_gcs_by_the_clock", .value = @intCast(ffi.v8_Debug_FullGCsByTheClock(ffi.v8_Isolate_GetCurrent())) },
        .{ .name = "minor_gc_count", .value = @intCast(ffi.v8_Debug_MinorGCCount(ffi.v8_Isolate_GetCurrent())) },
        .{ .name = "node_wrapper_walks", .value = @intCast(walk_counts.walks) },
        .{ .name = "node_wrapper_walk_lookups", .value = @intCast(walk_counts.visit_lookups) },
        .{ .name = "node_wrapper_holder_traces", .value = @intCast(walk_counts.holder_traces) },
        .{ .name = "wrapper_trace_check_failures", .value = @intCast(walk_counts.check_failures) },
        .{ .name = "node_anchors_registered", .value = @intCast(anchors.registered) },
        .{ .name = "node_anchors_dropped_waiting", .value = @intCast(anchors.dropped_waiting) },
        .{ .name = "node_wrapper_table_bytes", .value = @intCast(ffi.v8_Debug_NodeWrapperTableBytes(ffi.v8_Isolate_GetCurrent())) },
        .{ .name = "wrapped_instance_bytes_live", .value = @intCast(ffi.v8_Debug_WrappedInstanceBytes(ffi.v8_Isolate_GetCurrent(), false)) },
        .{ .name = "wrapped_instance_bytes_reported", .value = @intCast(ffi.v8_Debug_WrappedInstanceBytes(ffi.v8_Isolate_GetCurrent(), true)) },
        .{ .name = "wrapped_instance_bytes_dead", .value = @intCast(ffi.v8_Debug_WrappedInstanceDeadBytes(ffi.v8_Isolate_GetCurrent())) },
        .{ .name = "wrapped_instance_mispredictions", .value = @intCast(@import("wrapper_cache.zig").liveMispredictionCount()) },
        .{ .name = "wrapper_cache_pending", .value = @intCast(@import("wrapper_cache.zig").livePendingCount()) },
        .{ .name = "wrapper_searches", .value = @intCast(@import("wrapper_cache.zig").liveSearchCount()) },
        // The current agent's call roots (isolate_templates.CallRoots): the
        // Globals its frames keep now and its open frames - both 0 between
        // tasks (lane wedge1, GitHub #604).
        .{ .name = "call_roots_kept", .value = @intCast(isolate_templates.callRootsOfCurrent().kept) },
        .{ .name = "call_roots_frames", .value = @intCast(isolate_templates.callRootsOfCurrent().frames) },
        // The frames' own holds (engine.FrameHold) that stand: counted in Debug builds, 0 between tasks.
        .{ .name = "frame_holds", .value = @intCast(FrameHold.standing()) },
        // Debug builds: new wraps of a node whose last wrapper was finalized
        // while its counts kept it (isolate_templates.checkNotWrappedAgain);
        // 0 in release builds, which do not count.
        .{ .name = "node_rewraps_after_collection", .value = @intCast(isolate_templates.nodeRewrapsAfterCollectionOfCurrent()) },
        // The constructs that the current agent's realms have built so far
        // (isolate_templates.countConstruct).
        .{ .name = "constructs_made", .value = @intCast(isolate_templates.constructsMadeOfCurrent()) },
        // The isolates that the process has made: an agent that waits for its
        // own has none (waiting_agent.zig).
        .{ .name = "engine_agents_made", .value = @intCast(@import("cage_budget.zig").process().isolates.load(.monotonic)) },
        // The contexts that its Window realms have got: a realm that waits for
        // its own has none (waiting_realm.zig).
        .{ .name = "window_contexts_made", .value = @intCast(isolate_templates.contextsMadeOfCurrent().windows) },
        // Those of its isolated worlds.
        .{ .name = "world_contexts_made", .value = @intCast(isolate_templates.contextsMadeOfCurrent().worlds) },
        // The members that were put on its objects by a call each, a new
        // realm's global among them (v8_Debug_MembersDefined).
        .{ .name = "members_defined", .value = @intCast(ffi.v8_Debug_MembersDefined(ffi.v8_Isolate_GetCurrent())) },
        .{ .name = "wrapper_cache_pool_bytes", .value = @intCast(@import("wrapper_cache.zig").livePoolBytes()) },
        .{ .name = "node_anchors_made", .value = @intCast(anchors.made) },
        .{ .name = "node_anchors_reused", .value = @intCast(anchors.reused) },
        .{ .name = "young_wrappers", .value = @intFromBool(@import("young_objects.zig").enabled) },
        .{ .name = "kept_buffer_bytes", .value = @intCast(keptBufferBytes()) },
        .{ .name = "plain_node_wraps", .value = @intCast(anchors.plain_node_wraps) },
        .{ .name = "plain_object_wraps", .value = @intCast(anchors.plain_object_wraps) },
        .{ .name = "plain_object_ends", .value = @intCast(anchors.plain_object_ends) },
        .{ .name = "plain_object_runs", .value = @intCast(anchors.plain_object_runs) },
        .{ .name = "node_wrapper_handles", .value = @intCast(anchors.node_handles) },
        .{ .name = "node_wraps_by_calls", .value = @intCast(anchors.node_wraps_here) },
        .{ .name = "young_wrapper_places", .value = @intCast(@import("node_wrappers.zig").youngPlacesOfCurrent()) },
        .{ .name = "arrays_on_engine_heap", .value = @intCast(ffi.v8_Debug_ArraysOnHeap(ffi.v8_Isolate_GetCurrent())) },
        .{ .name = "node_anchor_weak_ns_max", .value = @intCast(anchors.weak_ns_max) },
        .{ .name = "node_anchor_weak_slots_max", .value = @intCast(anchors.weak_slots_max) },
        .{ .name = "gc_atomic_us_max", .value = anchors.atomic_us_max },
        .{ .name = "gc_atomic_mark_us_max", .value = anchors.atomic_mark_us_max },
        .{ .name = "gc_atomic_weak_us_max", .value = anchors.atomic_weak_us_max },
        .{ .name = "gc_atomic_compact_us_max", .value = anchors.atomic_compact_us_max },
        .{ .name = "gc_atomic_sweep_us_max", .value = anchors.atomic_sweep_us_max },
        .{ .name = "cpp_atomic_us_max", .value = anchors.cpp_us_max },
        .{ .name = "cpp_atomic_mark_us_max", .value = anchors.cpp_mark_us_max },
        .{ .name = "cpp_atomic_weak_us_max", .value = anchors.cpp_weak_us_max },
        .{ .name = "cpp_atomic_compact_us_max", .value = anchors.cpp_compact_us_max },
        .{ .name = "cpp_atomic_sweep_us_max", .value = anchors.cpp_sweep_us_max },
        .{ .name = "globals_created", .value = ffi.v8_Debug_CreatedGlobals() },
        // Lane str652 (GitHub #652, batch B1b): the current isolate's pooled
        // reaction functions now - at most realm_finalizers.ReactionPool.cap a
        // live realm, none of an ended realm's - and, cumulative, the reaction
        // functions made, the reactions that re-armed a pooled one and the
        // pooled holders let go.
        .{ .name = "reaction_pool_live", .value = @intCast(ffi.v8_Debug_ReactionPoolLive(ffi.v8_Isolate_GetCurrent())) },
        .{ .name = "reaction_functions_made", .value = @intCast(ffi.v8_Debug_ReactionFunctionsMade(ffi.v8_Isolate_GetCurrent())) },
        .{ .name = "reactions_rearmed", .value = @intCast(ffi.v8_Debug_ReactionsRearmed(ffi.v8_Isolate_GetCurrent())) },
        .{ .name = "reaction_pool_released", .value = @intCast(ffi.v8_Debug_ReactionPoolReleased(ffi.v8_Isolate_GetCurrent())) },
        // v8_wrapper.cpp's g_obj_src slots, in its order. Nothing counts 3 and 4
        // since their functions went (lane gcp1: a wrap looks no prototype up).
        .{ .name = "object_globals_from.FunctionCallbackInfo_This", .value = ffi.v8_Debug_ObjSrc(0) },
        .{ .name = "object_globals_from.PropertyCallbackInfo_Holder", .value = ffi.v8_Debug_ObjSrc(1) },
        .{ .name = "object_globals_from.Context_Global", .value = ffi.v8_Debug_ObjSrc(2) },
        .{ .name = "object_globals_from.GetGlobalPrototype", .value = ffi.v8_Debug_ObjSrc(3) },
        .{ .name = "object_globals_from.FunctionTemplate_GetPrototypeObject", .value = ffi.v8_Debug_ObjSrc(4) },
        .{ .name = "object_globals_from.ObjectTemplate_NewInstance", .value = ffi.v8_Debug_ObjSrc(5) },
        .{ .name = "live_agents", .value = @intCast(protocol_agents.liveAgentCount()) },
        // Lane docfast1 (GitHub #556, #559): Debug builds' counts of the calls
        // the global's and a Document's read paths make into the binding.
        .{ .name = "document_named_interceptor_gets", .value = @intCast(protocol_agents.readPathCountsOfCurrent().document_named_interceptor_gets) },
        .{ .name = "window_cached_getter_calls", .value = @intCast(protocol_agents.readPathCountsOfCurrent().window_cached_getter_calls) },
        .{ .name = "kept_answer_getter_calls", .value = @intCast(protocol_agents.readPathCountsOfCurrent().kept_answer_getter_calls) },
        // Lane lean1 (GitHub #621): the member calls the binding's lean path
        // answered, and the [SameObject] links the binding ran.
        .{ .name = "lean_member_calls", .value = @intCast(protocol_agents.readPathCountsOfCurrent().lean_member_calls) },
        .{ .name = "direct_member_calls", .value = protocol_agents.ReadPathCounts.valueOf(protocol_agents.readPathCountsOfCurrent().direct_member_calls) },
        .{ .name = "maker_lookups", .value = protocol_agents.ReadPathCounts.valueOf(protocol_agents.readPathCountsOfCurrent().maker_lookups) },
        .{ .name = "overloads_told_at_once", .value = protocol_agents.ReadPathCounts.valueOf(protocol_agents.readPathCountsOfCurrent().overloads_told_at_once) },
        .{ .name = "fast_member_calls", .value = protocol_agents.ReadPathCounts.valueOf(protocol_agents.readPathCountsOfCurrent().fast_member_calls) },
        .{ .name = "receiver_type_checks", .value = protocol_agents.ReadPathCounts.valueOf(protocol_agents.readPathCountsOfCurrent().receiver_type_checks) },
        .{ .name = "direct_writes", .value = protocol_agents.ReadPathCounts.valueOf(protocol_agents.readPathCountsOfCurrent().direct_writes) },
        .{ .name = "direct_makes", .value = protocol_agents.ReadPathCounts.valueOf(protocol_agents.readPathCountsOfCurrent().direct_makes) },
        .{ .name = "known_element_constructions", .value = protocol_agents.ReadPathCounts.valueOf(protocol_agents.readPathCountsOfCurrent().known_element_constructions) },
        .{ .name = "direct_named_misses", .value = protocol_agents.ReadPathCounts.valueOf(protocol_agents.readPathCountsOfCurrent().direct_named_misses) },
        .{ .name = "property_name_reads", .value = protocol_agents.ReadPathCounts.valueOf(protocol_agents.readPathCountsOfCurrent().property_name_reads) },
        .{ .name = "incumbent_realm_asks", .value = protocol_agents.ReadPathCounts.valueOf(protocol_agents.readPathCountsOfCurrent().incumbent_realm_asks) },
        .{ .name = "lone_wrapper_deaths", .value = protocol_agents.ReadPathCounts.valueOf(protocol_agents.readPathCountsOfCurrent().lone_wrapper_deaths) },
        // GitHub #843: the dictionary members asked of an object one at a time,
        // and those read where a plain one has them, in the builds that count,
        // and the shapes of such objects learned.
        .{ .name = "dictionary_member_gets", .value = if (ffi.v8_Isolate_GetCurrent()) |isolate| @intCast(ffi.v8_Debug_DictionaryMemberGets(isolate)) else 0 },
        .{ .name = "dictionary_members_in_place", .value = if (ffi.v8_Isolate_GetCurrent()) |isolate| @intCast(ffi.v8_Debug_DictionaryMembersInPlace(isolate)) else 0 },
        .{ .name = "script_traces_made", .value = if (ffi.v8_Isolate_GetCurrent()) |isolate| @intCast(ffi.v8_Debug_ScriptTraces(isolate, 0)) else 0 },
        .{ .name = "script_traces_shared", .value = if (ffi.v8_Isolate_GetCurrent()) |isolate| @intCast(ffi.v8_Debug_ScriptTraces(isolate, 1)) else 0 },
        .{ .name = "script_traces_alive", .value = if (ffi.v8_Isolate_GetCurrent()) |isolate| @intCast(ffi.v8_Debug_ScriptTraces(isolate, 2)) else 0 },
        .{ .name = "throws_with_no_message", .value = if (ffi.v8_Isolate_GetCurrent()) |isolate| @intCast(ffi.v8_Debug_ScriptTraces(isolate, 3)) else 0 },
        .{ .name = "plain_clones", .value = if (ffi.v8_Isolate_GetCurrent()) |isolate| @intCast(ffi.v8_Debug_PlainClones(isolate)) else 0 },
        .{ .name = "plain_pairs_read", .value = if (ffi.v8_Isolate_GetCurrent()) |isolate| @intCast(ffi.v8_Debug_PlainPairsRead(isolate)) else 0 },
        .{ .name = "dictionary_shapes_learned", .value = if (ffi.v8_Isolate_GetCurrent()) |isolate| @intCast(ffi.v8_Debug_DictionaryShapesLearned(isolate)) else 0 },
        .{ .name = "current_global_calls", .value = protocol_agents.ReadPathCounts.valueOf(protocol_agents.readPathCountsOfCurrent().current_global_calls) },
        .{ .name = "held_at_once", .value = protocol_agents.ReadPathCounts.valueOf(protocol_agents.readPathCountsOfCurrent().held_at_once) },
        .{ .name = "scripts_compiled_before", .value = protocol_agents.ReadPathCounts.valueOf(protocol_agents.readPathCountsOfCurrent().scripts_compiled_before) },
        .{ .name = "kept_reads", .value = protocol_agents.ReadPathCounts.valueOf(protocol_agents.readPathCountsOfCurrent().kept_reads) },
        .{ .name = "kept_objects_made", .value = protocol_agents.ReadPathCounts.valueOf(protocol_agents.readPathCountsOfCurrent().kept_objects_made) },
        .{ .name = "number_objects_bound", .value = protocol_agents.ReadPathCounts.valueOf(protocol_agents.readPathCountsOfCurrent().number_objects_bound) },
        .{ .name = "young_name_reads", .value = protocol_agents.ReadPathCounts.valueOf(protocol_agents.readPathCountsOfCurrent().young_name_reads) },
        .{ .name = "kept_property_writes", .value = protocol_agents.ReadPathCounts.valueOf(protocol_agents.readPathCountsOfCurrent().kept_property_writes) },
        .{ .name = "kept_property_numbers", .value = protocol_agents.ReadPathCounts.valueOf(protocol_agents.readPathCountsOfCurrent().kept_property_numbers) },
        .{ .name = "direct_property_writes", .value = protocol_agents.ReadPathCounts.valueOf(protocol_agents.readPathCountsOfCurrent().direct_property_writes) },
        .{ .name = "argument_string_hits", .value = protocol_agents.ReadPathCounts.valueOf(protocol_agents.readPathCountsOfCurrent().argument_string_hits) },
        .{ .name = "argument_strings_beside", .value = protocol_agents.ReadPathCounts.valueOf(protocol_agents.readPathCountsOfCurrent().argument_strings_beside) },
        .{ .name = "result_string_hits", .value = protocol_agents.ReadPathCounts.valueOf(protocol_agents.readPathCountsOfCurrent().result_string_hits) },
        .{ .name = "receiver_api_reads", .value = protocol_agents.ReadPathCounts.valueOf(protocol_agents.readPathCountsOfCurrent().receiver_api_reads) },
        .{ .name = "argument_api_reads", .value = protocol_agents.ReadPathCounts.valueOf(protocol_agents.readPathCountsOfCurrent().argument_api_reads) },
        .{ .name = "argument_text_copies", .value = protocol_agents.ReadPathCounts.valueOf(protocol_agents.readPathCountsOfCurrent().argument_text_copies) },
        .{ .name = "null_results", .value = protocol_agents.ReadPathCounts.valueOf(protocol_agents.readPathCountsOfCurrent().null_results) },
        .{ .name = "same_object_links", .value = @intCast(protocol_agents.readPathCountsOfCurrent().same_object_links) },
        // GitHub #659, #948: the Arrays read by index for a sequence, and the iterables walked for one.
        .{ .name = "sequence_array_fast_reads", .value = @intCast(protocol_agents.readPathCountsOfCurrent().sequence_array_fast_reads) },
        .{ .name = "sequence_protocol_walks", .value = @intCast(protocol_agents.readPathCountsOfCurrent().sequence_protocol_walks) },
        // Lane evt657 round 5: the callbacks called by one call into V8
        // (protocol_callbacks.invokeDirect) and the native microtasks queued.
        .{ .name = "callback_one_call_invokes", .value = @intCast(protocol_agents.readPathCountsOfCurrent().callback_one_call_invokes) },
        // Rounds 9 and 10: those of them the caller knew (callKnownFunction).
        .{ .name = "callback_known_calls", .value = protocol_agents.ReadPathCounts.valueOf(protocol_agents.readPathCountsOfCurrent().callback_known_calls) },
        .{ .name = "native_microtasks", .value = protocol_agents.ReadPathCounts.valueOf(protocol_agents.readPathCountsOfCurrent().native_microtasks) },
        // Round 6: the host's microtasks of every kind, and those V8 was given.
        .{ .name = "host_microtasks", .value = protocol_agents.ReadPathCounts.valueOf(protocol_agents.readPathCountsOfCurrent().host_microtasks) },
        .{ .name = "host_microtask_runs", .value = protocol_agents.ReadPathCounts.valueOf(protocol_agents.readPathCountsOfCurrent().host_microtask_runs) },
        // Round 47: what the rows of dead objects looked at, and ended.
        .{ .name = "row_looks", .value = protocol_agents.ReadPathCounts.valueOf(protocol_agents.readPathCountsOfCurrent().row_looks) },
        .{ .name = "row_ends", .value = protocol_agents.ReadPathCounts.valueOf(protocol_agents.readPathCountsOfCurrent().row_ends) },
        .{ .name = "cpp_heap_used_bytes", .value = if (ffi.v8_Isolate_GetCurrent()) |isolate| @intCast(ffi.v8_Isolate_CppHeapUsedBytes(isolate)) else 0 },
        .{ .name = "flag_writes", .value = ffi.v8_Platform_FlagWrites() },
        // [memory_limit] The process's cage budget (cage_budget.zig; GH
        // #422): its capacity, what every live agent's grant holds of it,
        // and the asks it refused (each a refused start or a killed agent).
        .{ .name = "cage_budget_capacity_bytes", .value = @intCast(cage_budget.process().capacityBytes()) },
        .{ .name = "cage_budget_granted_bytes", .value = @intCast(cage_budget.process().grantedBytes()) },
        .{ .name = "cage_budget_refusals", .value = @intCast(cage_budget.process().refusals.load(.monotonic)) },
    };
    // The violations wherever the instrument is compiled in; the checks
    // only where each is counted - Debug builds (isolate_ownership.
    // counts_checks; lane lean1, GitHub #617): a release build's run has no
    // denominator, and a host reads "checks not counted" from its absence.
    const ownership = [_]engine.Counter{
        .{ .name = "ownership_violations", .value = @intCast(isolate_ownership.violations()) },
        .{ .name = "ownership_checks", .value = @intCast(isolate_ownership.checks()) },
    };
    const measured = isolate_ownership.mode != .off;
    const reported: usize = if (!measured) 0 else if (isolate_ownership.counts_checks) 2 else 1;
    const counters = allocator.alloc(engine.Counter, handles.len + reported) catch return error.OutOfMemory;
    @memcpy(counters[0..handles.len], &handles);
    @memcpy(counters[handles.len..], ownership[0..reported]);
    return counters;
}

// ---- lane: speed ----
// 4.1 "abort a running script" (protocol_agents.zig).

pub fn abortRunningScript(agent: *Agent) void {
    protocol_agents.abortRunningScript(agent);
}

pub fn resumeScripts(agent: *Agent) void {
    protocol_agents.resumeScripts(agent);
}

pub fn scriptsCutShort(agent: *Agent) u32 {
    return protocol_agents.scriptsCutShort(agent);
}

pub fn killAgent(agent: *Agent) void {
    protocol_agents.killAgent(agent);
}
// ---- end lane: speed ----

// 4.1 what V8 says of its own work in a trace (agent_trace.zig).
pub const startTrace = @import("agent_trace.zig").start;
pub const stopSamples = @import("agent_trace.zig").stopSamples;
pub const stopTrace = @import("agent_trace.zig").stop;
pub const setIdle = @import("agent_trace.zig").setIdle;

// 4.1 an interrupt of the agent's running script (protocol_agents.zig).
pub fn requestInterrupt(agent: *Agent, callback: engine.InterruptCallback, data: ?*anyopaque) void {
    protocol_agents.requestInterrupt(agent, callback, data);
}

pub fn requestInterruptLater(agent: *Agent, callback: engine.InterruptCallback, data: ?*anyopaque, after_ms: u32) void {
    protocol_agents.requestInterruptLater(agent, callback, data, after_ms);
}

pub fn runInPause(agent: *Agent, run: *const fn (data: ?*anyopaque) callconv(.c) void, data: ?*anyopaque) void {
    protocol_agents.runInPause(agent, run, data);
}

pub fn interruptedInMicrotask(agent: *Agent) bool {
    return protocol_agents.interruptedInMicrotask(agent);
}

pub fn abortInterruptedScript(agent: *Agent) void {
    protocol_agents.abortInterruptedScript(agent);
}
