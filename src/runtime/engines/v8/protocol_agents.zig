//! The engine protocol's engine and agents on V8 (design 4.1): the platform
//! and the snapshot agents are made from, and an agent - an isolate - with
//! the host's hooks installed on it.
//!
//! protocol.zig forwards these operations here. V8 keeps its callbacks per
//! isolate but hands most of them no data, and an isolate's four data slots
//! are taken (the isolate allocator, its templates, the snapshot's data), so
//! each agent's hooks are found by its isolate in a process-wide table.
//! Agents live on different threads (a worker's is its own), hence the lock.

const std = @import("std");
const builtin = @import("builtin");
const invariant = @import("invariant");
const hot = invariant.hot;
const runtime = @import("runtime");
const engine = @import("engine");

const ffi = @import("ffi.zig");
const snapshot_loader = @import("snapshot_loader.zig");
const external_references = @import("external_references.zig");
const current_realm = @import("current_realm.zig");
const support = @import("protocol_support.zig");
const protocol_modules = @import("protocol_modules.zig");
const isolate_lifecycle = @import("isolate_lifecycle.zig");
const isolate_allocator = @import("isolate_allocator.zig");
const shadow_realm = @import("shadow_realm.zig");
const young_generation = @import("young_generation.zig");
const navigation_collection = @import("navigation_collection.zig");
const observable_array = @import("observable_array.zig");
const context_manager = @import("context_manager.zig");
/// worker_realm.zig's agent operations.
const worker_realm = @import("worker_realm.zig");
const protocol_realms = @import("protocol_realms.zig");
const protocol_webassembly = @import("protocol_webassembly.zig");
const protocol_script_stream = @import("protocol_script_stream.zig");
/// [repl_mode]: the agent's console session (AgentRecord `repl`).
const protocol_repl = @import("protocol_repl.zig");
/// The agent's inspector (AgentRecord `inspector`; engine section 4.2b).
const protocol_inspector = @import("protocol_inspector.zig");
/// An agent's WebAssembly streaming compilations (AgentRecord
/// `webassembly_compilations`), named for tests/v8.
pub const WebAssemblyCompilations = protocol_webassembly.Compilations;

const Context = engine.Context;
const Agent = engine.Agent;
const realm_finalizers = @import("realm_finalizers.zig");
const Error = engine.Error;

const log = std.log.scoped(.protocol_agents);

// ============================================================================
// initializeEngine / deinitializeEngine
// ============================================================================

/// V8's bytes of the snapshot initializeEngine was given (its stamp split
/// off), BORROWED until deinitializeEngine. Read by createAgent on any
/// thread, written only while no agent is being made. Every agent restored
/// from it reads these bytes IN PLACE for its whole life - no copy per
/// isolate (v8_Isolate_NewFromSnapshot) - which the protocol allows: the
/// host lends them until deinitializeEngine, and that comes after every
/// agent is destroyed (engine_protocol.zig). One blob for every isolate of
/// the process, as Chromium points every isolate's StartupData into its one
/// snapshot mapping (gin/v8_initializer.cc, GetMappedFileData).
// process-wide: the one blob every isolate of the process restores from (V8 keeps one read-only heap per process); written by initializeEngine/deinitializeEngine at the process start and end - and by snapshot tests, which run alone - only when it changes (setEngineSnapshot), so another Browser's createAgent reading it on its thread races no write
var engine_snapshot: ?[]const u8 = null;

/// Set `engine_snapshot`, writing nothing when it already holds `blob`. A
/// test's own initializeEngine(.{}) beside another Browser's createAgent (the
/// many-Browsers variant: tests/html's engine-starting tests, ev1 among them)
/// then puts the null that is there back as a read, not a write - the data
/// race ThreadSanitizer reported (lane gstate4's -Dsanitize-thread
/// -Dmany-browsers tests-html run). The same rule as every hook slot's
/// install (src/process/hook.zig). A test that CHANGES the snapshot restores
/// agents from it and runs alone (build.zig `snapshot_first`).
fn setEngineSnapshot(blob: ?[]const u8) void {
    if (sameBlob(engine_snapshot, blob)) return;
    engine_snapshot = blob;
}

/// Whether two snapshot blobs are the same bytes (the same pointer and
/// length; both absent counts as the same).
fn sameBlob(a: ?[]const u8, b: ?[]const u8) bool {
    const x = a orelse return b == null;
    const y = b orelse return false;
    return x.ptr == y.ptr and x.len == y.len;
}

test "the engine snapshot is the same blob only for the same bytes, or both absent" {
    const bytes = "0123456789";
    try std.testing.expect(sameBlob(null, null));
    try std.testing.expect(sameBlob(bytes[0..4], bytes[0..4]));
    try std.testing.expect(!sameBlob(null, bytes[0..4]));
    try std.testing.expect(!sameBlob(bytes[0..4], null));
    try std.testing.expect(!sameBlob(bytes[0..4], bytes[0..5]));
    try std.testing.expect(!sameBlob(bytes[0..4], bytes[1..5]));
}

/// Prepare V8 for agents: its flags and platform - once per process: V8
/// freezes its flags when the platform starts and cannot start again after
/// it stops - and the snapshot agents may be made from.
pub fn initializeEngine(options: engine.EngineOptions) Error!void {
    // The runtime flags, then the platform, in one start that any thread may
    // be first to (v8_Platform_Start). Started already - by an isolate made
    // before this (ffi.v8_Isolate_New starts V8 with these same flags), or by
    // an earlier initializeEngine - it is a no-op; started with other flags,
    // which then stay in effect, it says so at err level. Told to wait, the
    // first isolate starts it, the same way (ffi.startForIsolate): nothing below
    // asks for it, for each is a word of this adapter's that V8 is given as an
    // isolate is made.
    if (options.most_threads) |most| ffi.v8_Platform_LimitWorkers(most);
    if (!options.waits) snapshot_loader.initializePlatformForRuntime();
    @import("cage_budget.zig").process().agents_end_together.store(options.agents_end_together, .monotonic);
    // [code_generation_checks]: the process's dispatchers, once, before any
    // agent's thread runs; each agent enables its isolate's callbacks.
    ffi.v8_SetProtocolCodeGenerationDispatchers(onCodeGenerationFromStrings, onWasmCodeGeneration);
    // HostPromiseRejectionTracker's and [module_scripts]' (import(),
    // import.meta.url and .resolve), the same way. Every createAgent used to
    // set these - one process global written on each agent's own thread, a
    // data race between Browsers (ThreadSanitizer, lane tsanfix1;
    // docs/testing/test-variant-findings-2026-11-02.tsv F1); AGENTS.md
    // "Global state" rule 2: installed once, at process start.
    ffi.v8_SetProtocolPromiseDispatch(&promise_dispatch);
    ffi.v8_SetProtocolModuleDispatchers(protocol_modules.onDynamicImport, protocol_modules.onImportMetaUrl, protocol_modules.onImportMetaResolve);
    // HostCreateShadowRealmContextCallback's, the same way.
    shadow_realm.installDispatcher();
    // [webassembly_streaming]: the WasmStreamingCallback's, the same way.
    ffi.v8_SetProtocolWasmStreamingDispatcher(protocol_webassembly.onWasmStreaming);
    // [cross_origin_objects]: the access checks' dispatch, the same way.
    @import("cross_origin.zig").installDispatch();
    const blob: ?[]const u8 = if (options.snapshot) |stamped| usableSnapshot(stamped) catch |err| {
        setEngineSnapshot(null);
        return err;
    } else null;
    setEngineSnapshot(blob);
}

/// The V8 blob inside `stamped_data`, when this build can restore it: a blob
/// this build's snapshot generator made (its stamp), that V8 accepts, made
/// against the external references this build registers. A blob restored
/// against another build's references wires every callback to whatever sits
/// at its index now (docs/lessons/
/// debugging-a-tracked-build-artifact-shadows-the-build.md).
fn usableSnapshot(stamped_data: []const u8) Error![]const u8 {
    const stamped = snapshot_loader.splitStamp(stamped_data) orelse {
        log.warn("the snapshot carries no build stamp - not made by this build's snapshot generator", .{});
        return error.OperationFailed;
    };
    if (stamped.blob.len < 8 or !ffi.v8_Snapshot_IsValid(stamped.blob.ptr, @intCast(stamped.blob.len))) {
        log.warn("V8 does not accept the snapshot", .{});
        return error.OperationFailed;
    }
    // Registered in the order the generator registered them: V8 resolves a
    // callback by its index.
    external_references.registerAllExternalReferences();
    const count = external_references.getExternalReferenceCount();
    // Another engine build's blob is refused before V8 sees it: V8 compares
    // only its version and would abort deserializing it (snapshot_loader.zig
    // stamp_magic).
    if (!snapshot_loader.stampMatches(stamped, count, snapshot_loader.build_id)) {
        snapshot_loader.warnRefused(stamped, count, snapshot_loader.build_id);
        return error.OperationFailed;
    }
    return stamped.blob;
}

/// The end of the engine for the host: the snapshot is forgotten (the host
/// may free it). V8's platform is kept - a V8 process cannot initialize it
/// again - so a later initializeEngine starts from where this left off.
///
/// The protocol calls this after every agent is destroyed. An agent restored
/// from the snapshot that is still alive reads the host's bytes in place, so
/// freeing them now would leave it a dangling blob for its next realm: said
/// loudly here, where the host broke the order, rather than as a crash in
/// whatever realm that agent makes next.
pub fn deinitializeEngine() void {
    if (engine_snapshot != null) {
        const live = liveSnapshotAgents();
        if (live != 0) log.err("deinitializeEngine with {d} agent(s) restored from the snapshot still alive: they read its bytes in place, so the host must destroy them before it frees the snapshot", .{live});
    }
    setEngineSnapshot(null);
}

// ============================================================================
// Agents
// ============================================================================

/// AgentRecord.read_path_counts: Debug builds' counts of the calls the
/// global's and a Document's read paths make into the binding.
pub const ReadPathCounts = struct {
    /// Document's named interceptor getter, run by V8 (WebIDL 3.9.1
    /// [[Get]] of a legacy platform object): a name neither the document
    /// nor its prototype chain has.
    document_named_interceptor_gets: u64 = 0,
    /// The getters of the Window attributes whose value the realm keeps on
    /// its global (`document`, `window`, `self`, `frames`): run only for a
    /// call of the getter itself, never for a property read.
    window_cached_getter_calls: u64 = 0,
    /// Calls of a getter whose answer its object keeps for the engine to read (kept_answers.zig).
    kept_answer_getter_calls: u64 = 0,
    /// The promises that specifications' steps had made with what settles them (protocol.createPromise): one that no page can have is none that is needed
    /// (tests/v8/sites2_pipe_promises_test.zig).
    promises_made: u64 = 0,
    /// GitHub #659, #948: the sequence conversions
    /// (protocol_conversions.createSequence; direct_members.answerOfList)
    /// that read an Array by index because its iteration is the default one,
    /// and the ones that walked the iterator protocol. Tests read them
    /// (tests/v8/style2_sequence_test.zig,
    /// tests/html/evt657_r39_sequence_by_index_test.zig).
    sequence_array_fast_reads: u64 = 0,
    sequence_protocol_walks: u64 = 0,
    /// GitHub #659: the sets of WebIDL's eight trap functions made for
    /// ObservableArray handlers (observable_array.zig `create`).
    observable_array_trap_sets: u64 = 0,
    /// The member calls the binding's lean path answered (lane lean1, GitHub
    /// #621; binding_plumbing.leanNodeReceiver): a simple member of a node
    /// interface called on a node's own wrapper that implements it.
    lean_member_calls: u64 = 0,
    /// The [SameObject] links run, by a script's read (binding_plumbing.
    /// linkSameObject) or by the owner that keeps the child it just made
    /// (dom.same_object_cache.made; protocol_tracing): each a full check of
    /// both edges, drawing what is missing - a read whose child is tied to its
    /// owner already runs none, and a first read one (GitHub #767).
    same_object_links: u64 = 0,
    /// GitHub #657, #665: the agent's record found on its isolate's own
    /// storage by `ownRecordOf` (windowRealmsOf) on the thread that has the
    /// isolate entered. The registry's locked answers - recordOf's and the
    /// pure-Zig accessors' - are `AgentRecord.locked_record_answers`.
    record_fast_answers: u64 = 0,
    /// GitHub #657: two callback values compared by the identity of the
    /// objects they hold (protocol_values.sameValue's object arm), with no
    /// realm entered and no handle made.
    object_identity_compares: u64 = 0,
    /// GitHub #657: a traced value read straight off its owner's wrapper
    /// (protocol_tracing.tracedValue's direct read: CustomEvent's detail),
    /// with no realm entered and no holder handle made.
    traced_value_direct_reads: u64 = 0,
    /// GitHub #665, #657: the callbacks invoked by one call into V8
    /// (protocol_callbacks.invokeDirect, v8_Callback_Call) - an event
    /// listener's, a microtask's, an observer's - where the generic path
    /// entered three realms and made a Global for each.
    callback_one_call_invokes: u64 = 0,
    /// GitHub #621: the members answered from the node alone, with no
    /// DOM-algorithm bracket (direct_members.zig).
    direct_member_calls: DebugCount = debug_zero,
    /// GitHub #621: the direct members that asked what kind of object their
    /// receiver is, because V8 had not checked it before it called
    /// (direct_members.zig Receiver.any).
    receiver_type_checks: DebugCount = debug_zero,
    /// GitHub #621: of the direct members' calls, the ones V8's optimized code
    /// made with no callback (direct_members.fastOf).
    fast_member_calls: DebugCount = debug_zero,
    /// GitHub #650: how often a member that makes an element asked what its
    /// frame's words come to (direct_members.zig tryAnswerMade): the node and
    /// the table of the receiver, the tag of the name.
    maker_lookups: DebugCount = debug_zero,
    /// Calls of overloaded operations whose overload the type of one argument told, with no handle of it (interface.chooseOverload).
    overloads_told_at_once: DebugCount = debug_zero,
    /// GitHub #653: those of them that wrote: the change of one attribute that
    /// nothing is told of.
    direct_writes: DebugCount = debug_zero,
    /// Those of the direct members' calls that made a node (`tryAnswerMade`; GitHub #758).
    direct_makes: DebugCount = debug_zero,
    /// GitHub #951: the calls of super() in a custom element's class that the one who constructs it answered
    /// (binding_plumbing.constructKnownElement).
    known_element_constructions: DebugCount = debug_zero,
    /// GitHub #621: the reads of a named property the object said it has not
    /// (named_members.zig), and the property names read out of V8 for the
    /// table the next read finds them in (string_caches.zig propertyText).
    direct_named_misses: DebugCount = debug_zero,
    property_name_reads: DebugCount = debug_zero,
    /// GitHub #621: the Window members' receivers found in their own context
    /// (context_manager.currentGlobal), with no handle and no lookup.
    current_global_calls: DebugCount = debug_zero,
    /// Of those, and of the calls with another receiver, the ones V8 was
    /// asked about: the call before had another receiver or context, or a
    /// collection came between (context_manager.askedGlobal).
    current_global_api_reads: DebugCount = debug_zero,
    /// GitHub #598: the calls answered with a held object and nothing else done
    /// (held_objects.returnedAtOnce).
    held_at_once: DebugCount = debug_zero,
    /// GitHub #764: the reads of a kept attribute answered with the object its
    /// node has, and the objects made for one (held_objects.returnedKept).
    kept_reads: DebugCount = debug_zero,
    /// GitHub #1973: the scripts and modules whose text, URL, place and referrer V8 had compiled before, for whichever document.
    scripts_compiled_before: DebugCount = debug_zero,
    kept_objects_made: DebugCount = debug_zero,
    /// Objects of numbers that became the wrapper of an instance (number_objects.zig `become`).
    number_objects_bound: DebugCount = debug_zero,
    /// GitHub #650: how often a member looked an object with no anchor up by the name it has in its last field (young_objects.zig
    /// `recordAsked`).
    young_name_reads: DebugCount = debug_zero,
    /// GitHub #766: the CSS properties set through a kept object with a String
    /// the argument table had or took (interface.setKeptCssProperty).
    kept_property_writes: DebugCount = debug_zero,
    /// GitHub #918: of those, the Numbers whose text was not made.
    kept_property_numbers: DebugCount = debug_zero,
    /// GitHub #918: of `kept_property_writes`, those with no bracket around them.
    direct_property_writes: DebugCount = debug_zero,
    /// GitHub #621: String arguments read from, and results answered with,
    /// what an earlier call kept (string_caches.zig).
    argument_string_hits: DebugCount = debug_zero,
    /// Of those, the ones in the second of the two places that a String has there.
    argument_strings_beside: DebugCount = debug_zero,
    result_string_hits: DebugCount = debug_zero,
    /// GitHub #621: a generic callback's receivers, and arguments, asked of
    /// the C++ API because the call's own words did not answer
    /// (binding_plumbing.receiverOf, conversions.quickArgument).
    receiver_api_reads: DebugCount = debug_zero,
    argument_api_reads: DebugCount = debug_zero,
    /// GitHub #829: String arguments, and attribute values, copied to the heap for the member that takes them (conversions.
    /// argumentStringBytes): one longer than the binding's buffer is, and one the member's type cannot borrow. And every text that the
    /// general conversion makes, of an argument that is no String among them.
    argument_text_copies: DebugCount = debug_zero,
    /// GitHub #621: nulls that a generic callback answered with at once, no handle made of them (binding_plumbing.finishGetter and
    /// finishOperation).
    null_results: DebugCount = debug_zero,
    /// GitHub #621: the iterator objects whose fields a step asked the C++ API
    /// for (iterator_objects.zig).
    iterator_api_reads: DebugCount = debug_zero,
    /// GitHub #621: callback arguments, and the objects that a setter of `any`
    /// is given, read where the call's frame keeps them (interface.zig
    /// frameCallback, frameObject), and the callbacks kept as a script
    /// function of their own realm, with no walk of the stack for the
    /// incumbent (protocol_callbacks.callbackContext).
    callback_frame_reads: DebugCount = debug_zero,
    callback_own_realms: DebugCount = debug_zero,
    /// Lane evt657 round 3: one-call invokes whose callback realm was the
    /// caller's hint (engine.CallbackInterface.realm), confirmed in the call's
    /// own frame - no realm id read and no context lookup of their own.
    callback_realm_hints: DebugCount = debug_zero,
    /// Lane evt657 round 3: Long Animation Frames' "record timing info for
    /// user callback" left out because the caller recorded the event listener
    /// entry point for the same realm (engine.CallbackInterface.timing_recorded).
    callback_timing_skips: DebugCount = debug_zero,
    /// Lane evt657 round 3: one-call invokes made with the callback's context
    /// already the entered and current one - no Context::Scope of their own.
    callback_context_reentries_skipped: DebugCount = debug_zero,
    /// Lane evt657 round 4: callbacks whose realm was known to be able to run
    /// one (runtime.ActivityMemo.callbacks_run), with neither the realm's
    /// state nor its document's activity looked up.
    callback_runnable_kept: DebugCount = debug_zero,
    /// Lane evt657 round 4: one-call invokes of a function the caller knew to
    /// be a script function of its realm (engine.CallbackInterface.
    /// script_function): nothing about it asked, and no backup incumbent
    /// pushed in a nested call.
    callback_script_functions: DebugCount = debug_zero,
    /// Lane evt657 round 4: one-call invokes made below other script, whose
    /// clean up after running script was left out.
    callback_clean_ups_skipped: DebugCount = debug_zero,
    /// Lane evt657 round 4: one-call invokes that passed `this` as the
    /// wrapper its node has, with no hold of the call's (engine.
    /// CallbackInterface.this_rooted).
    callback_receivers_lent: DebugCount = debug_zero,
    /// GitHub #652: constructions whose result was a wrapper their own steps
    /// had made for the instance (interface.adoptExistingWrapperIn), the
    /// receiver V8 made for the call left for the collector: two objects for
    /// one.
    receivers_set_aside: DebugCount = debug_zero,
    /// Lane evt657 round 9: one-call invokes that passed their platform
    /// object arguments as the wrappers they have too (engine.
    /// CallbackInterface.arguments_rooted).
    callback_arguments_lent: DebugCount = debug_zero,
    /// Lane evt657 rounds 9 and 10: callbacks invoked by the short call
    /// (protocol_callbacks.callKnownFunction).
    callback_known_calls: DebugCount = debug_zero,
    /// Lane evt657 round 5: the functions queueMicrotask() queued in the
    /// record of the microtask itself (enqueueFunctionMicrotask).
    function_microtasks: DebugCount = debug_zero,
    /// Lane evt657 round 5: the native microtasks queued for a host's steps
    /// that carry nothing to drop (engine.queueMicrotask, queueAgentMicrotask).
    native_microtasks: DebugCount = debug_zero,
    /// Lane evt657 round 6: the host's microtasks of every kind, and the
    /// microtasks made in V8 for them, one for each run (MicrotaskQueueState).
    host_microtasks: DebugCount = debug_zero,
    host_microtask_runs: DebugCount = debug_zero,
    /// GitHub #650: how often V8 was asked for the incumbent realm
    /// (context_manager.incumbentRealm), a walk of the stack each time.
    incumbent_realm_asks: DebugCount = debug_zero,
    /// GitHub #650: the dead wrappers of objects that are no nodes a
    /// collection told their caches of one at a time (wrapper_cache.zig
    /// `dropped`).
    lone_wrapper_deaths: DebugCount = debug_zero,
    /// GitHub #927: the records that the rows of dead objects looked at, and
    /// the objects that ended there (wrapper_cache.zig `Run.row`;
    /// tests/html/evt657_r47_rows_test.zig).
    row_looks: DebugCount = debug_zero,
    row_ends: DebugCount = debug_zero,

    /// Round 3's and 4's counters are nothing outside Debug ([ruling evt657-11]):
    /// every count of them is under a comptime `builtin.mode == .debug`.
    pub const DebugCount = if (builtin.mode == .debug) u64 else void;
    const debug_zero: DebugCount = if (builtin.mode == .debug) 0 else {};

    /// A Debug count as a diagnostics counter's value: 0 outside Debug.
    pub fn valueOf(count: DebugCount) i64 {
        return if (builtin.mode == .debug) @intCast(count) else 0;
    }
};

comptime {
    if (builtin.mode != .debug and @sizeOf(ReadPathCounts.DebugCount) != 0) @compileError("round 3's read-path counters must be empty outside Debug");
}

/// Count one call on the current agent's `read_path_counts` - in Debug
/// builds; nothing at all in the others.
pub fn countReadPath(isolate: *ffi.Isolate, comptime field: []const u8) callconv(hot) void {
    if (comptime @import("builtin").mode != .debug) return;
    const record = callbackRecordOf(isolate) orelse return;
    @field(record.read_path_counts, field) += 1;
}

/// The current isolate's agent's read path counts (diagnostics); zeros
/// with none.
pub fn readPathCountsOfCurrent() ReadPathCounts {
    const isolate = ffi.v8_Isolate_GetCurrent() orelse return .{};
    const record = callbackRecordOf(isolate) orelse return .{};
    return record.read_path_counts;
}

/// What the adapter keeps for an agent it made: the host's hooks.
pub const AgentRecord = struct {
    /// Null while the agent waits for it (waiting_agent.zig). Written on the
    /// agent's thread under `agents_lock`; read there, or under the lock.
    isolate: ?*ffi.Isolate = null,
    /// What the host calls the agent for its life (waiting_agent.zig).
    name: *Agent,
    /// What it waits with; null once it has its isolate, and for an agent that
    /// was made with one. The agent's thread only.
    waiting: ?*waiting_agent.Waiting = null,
    /// The interrupts that were asked of an agent with a name of its own, in
    /// the order they were (`requestInterrupt`), until V8 comes for them. Under
    /// `agents_lock`.
    interrupts: std.ArrayListUnmanaged(LaterInterrupt) = .empty,
    /// `createAgent` entered the isolate for the agent's life - the agent is
    /// its thread's (no other isolate was current there) - and
    /// `destroyAgent` exits it after every realm of the agent ended.
    entered_for_life: bool = false,
    hooks: *const engine.HostHooks,
    host: ?*anyopaque,
    /// AgentOptions.host_state: the embedder's state for the agent, BORROWED
    /// for its life (engine.hostStateOf).
    host_state: ?*engine.HostState = null,
    /// AgentOptions.allocator: the agent's own state.
    allocator: std.mem.Allocator,
    /// AgentOptions.engine_task_sink: what the agent's loop sleeps on. BORROWED: the isolate's task runner holds a reference until the
    /// agent's end closes it, and this is null from then on.
    engine_task_sink: ?*runtime.TaskSink = null,
    /// The isolate was restored from the engine's snapshot, whose bytes it
    /// reads in place for its whole life (v8_Isolate_NewFromSnapshot): the
    /// host may free them only after the agent is destroyed
    /// (`liveSnapshotAgents`, deinitializeEngine).
    from_snapshot: bool = false,
    /// navigation_collection.zig: how many bytes V8's heap must hold (its
    /// objects plus its ArrayBuffer backing stores) for the collection
    /// after a main frame's navigation; null: none is sent. The build's
    /// (-Dv8-navigation-collection-mb);
    /// tests/v8 give an agent another (`setNavigationCollectionThreshold`).
    navigation_collection_threshold: ?usize = navigation_collection.threshold,
    /// How many of those collections the agent was sent (tests).
    navigation_collections: u64 = 0,
    /// One of them runs: nobody asked for it (`wasAskedFor`).
    pays_navigation: bool = false,
    /// A tab has left a page that no cache keeps since the last look (`oweNavigationCollection`).
    page_left: bool = false,
    /// What the read paths of the global and of a Document called back
    /// into the binding for (lane docfast1, GitHub #556 and #559; the
    /// diagnostics counters of the same names). Counted in Debug builds only,
    /// where a test asks that an ordinary read made no such call and that the
    /// call still happens where it must.
    read_path_counts: ReadPathCounts = .{},
    /// While a clone is read, the objects that have an answer to get after it (kept_answers.zig `Owed`). BORROWED, on the stack of the read.
    owed_answers: ?*@import("kept_answers.zig").Owed = null,
    /// GitHub #657, #665: the times this record was found in the registry,
    /// under its lock (recordOf, the accessors, `ownRecordOf` off the
    /// isolate's thread). Debug builds only (a test pins that a listener call
    /// takes none); atomic, as any thread may count one.
    locked_record_answers: std.atomic.Value(u64) = .init(0),
    /// The private keys of the traced slots the agent's script read
    /// (protocol_tracing.TracedKeys; lane evt657, GitHub #657): one per slot
    /// kind, made on the agent's thread by a slot's first direct read,
    /// released by forgetAgent with the isolate entered.
    traced_keys: @import("protocol_tracing.zig").TracedKeys = .{},
    /// How many of the agent's realms have a stale cached `document`
    /// (WrapperCache.document_cache_stale, lane docfast1): above 0, an entry
    /// into any realm of the agent points them again (realm_entry.enter).
    /// Read and written on the agent's own thread.
    stale_document_caches: u32 = 0,
    /// The agent's ShadowRealms (shadow_realm.zig): made with the agent,
    /// freed by its end. Null when ShadowRealm support was not installed.
    shadow_realms: ?*shadow_realm.ShadowRealmCallbackData = null,
    /// The regexp operations' utility context and compiled regexps
    /// (engine.matchesPatternAttribute, regExpCreateCheck,
    /// regExpBuiltinExecCaptures; v8_wrapper.cpp, PatternMatcher): made on
    /// first use, on the agent's thread; deleted by its end.
    pattern_matcher: ?*ffi.PatternMatcher = null,
    /// [system_time_zone, default_locale] What the agent's tabs have that a client
    /// gave a zone or a locale (tab_region.zig). The agent's own thread only; ended
    /// as the agent's end begins (forgetAgent).
    tab_regions: @import("tab_region.zig").TabRegions = .{},
    /// [repl_mode]: the agent's console session (protocol_repl.Session) - an
    /// inspector of this isolate and one session of it, through which
    /// engine.evaluateReplScript evaluates console input. Made on the
    /// console's first use (`replSessionOf`), on the agent's thread; ended by
    /// the agent's end in two steps (endAgent says when). Never made for an
    /// agent no console evaluates in.
    repl: ?*protocol_repl.Session = null,
    /// THE agent's inspector (protocol_inspector.Inspector; engine section
    /// 4.2b): its V8Inspector - one per isolate - which the console's REPL
    /// sessions and a host's inspector sessions share. Made on the first need
    /// (`inspectorOf`), on the agent's thread; ended by the agent's end in the
    /// console session's two steps, after it (endAgent).
    inspector: ?*protocol_inspector.Inspector = null,
    /// engine.installInspectorClient's, which `inspector` has from its making on. BORROWED.
    inspector_client: ?*const engine.InspectorClient = null,
    /// AgentOptions.deferred_teardown: the host's queue a garbage tree's
    /// teardown goes to (dom.refcount_teardown, refcount step 7), BORROWED;
    /// the agent's end drains and closes it. For an agent made without one,
    /// `own_deferred_teardown`.
    deferred_teardown: ?*runtime.gc.DeferredTeardown = null,
    /// The agent's own queue, OWNED, when the host gave none (only a test's
    /// own agent): the adapter frees no node since the wrapper redesign's P2,
    /// so every agent needs a queue for what its counts leave garbage. It
    /// drains as a host's does - at a requested collection, each realm's
    /// end, the agent's end - but no event loop slices it; `endAgent` frees
    /// it, before the isolate is disposed (lane wr1 batch 2, the integrator's
    /// decision (A)).
    own_deferred_teardown: ?*runtime.gc.DeferredTeardown = null,
    /// The agent's live ObservableArray states (observable_array.Registry):
    /// made by its first array, on the agent's thread; freed by its end.
    observable_arrays: ?*observable_array.Registry = null,
    /// The Window realms the agent made and that have not ended, by realm
    /// (protocol_realms.zig): written by createWindowRealm and each realm's
    /// end, read and written on the agent's own thread only; its storage is
    /// freed with the record (forgetAgent). Every Window realm ends before
    /// its agent, so it is empty by then.
    window_realms: protocol_realms.WindowRealms = .empty,
    /// The agent's Window realms whose end is under way (protocol_realms.
    /// endRealm's re-entrancy guard): a stack of nodes on the endRealm
    /// frames' own stacks, innermost first. Read and written on the agent's
    /// own thread only, its end included. It was a `threadlocal`.
    ending_window_realms: ?*const protocol_realms.EndingRealm = null,
    /// A Window realm was given up below a script, and its end is owed
    /// (protocol_realms.endOwed).
    realms_owe: bool = false,
    /// The agent's isolated worlds (protocol_worlds.zig): its world realms,
    /// by realm and by main realm, the worlds' options, the WindowProxies a
    /// navigation kept for them, and the host's observer. Read and written on
    /// the agent's own thread only (the walk reads it in a collection's
    /// atomic pause); freed with the record (removeAgent).
    worlds: @import("protocol_worlds.zig").AgentWorlds,
    /// [webassembly_streaming]: the compilations handed to the host's
    /// compilePotentialWebAssemblyResponse that it has not ended
    /// (protocol_webassembly.zig); the agent's end ends and frees them,
    /// before the isolate is disposed.
    webassembly_compilations: protocol_webassembly.Compilations,
    /// engine.scriptStream*: the agent's streaming parses - its owners' and
    /// the released ones still running (protocol_script_stream.zig); reaped
    /// on the agent's turn, ended and waited for first at its end, before the
    /// isolate is disposed ([ruling orb1-18]).
    script_streams: protocol_script_stream.Streams = .{},
    /// engine.deferTeardowns: the walks holding this agent's teardowns, and
    /// the collected entries waiting for the last of them to end
    /// (wrapper_cache.TeardownHolds). Read and written on the agent's own
    /// thread only; its storage is freed with the record (forgetAgent).
    teardown_holds: @import("wrapper_cache.zig").TeardownHolds,
    /// The agent's realms (context_manager.Realms): the context manager's
    /// record of every context it hosts for the agent, live and retired -
    /// as Blink keeps an isolate's state on its V8PerIsolateData and WebKit
    /// on its VM's client data. Read and written on the agent's own thread
    /// only; ended by the agent's end (context_manager.endAgentRealms), which
    /// frees this agent's realms and no other's. It was a threadlocal, which
    /// the thread's host agent's end took down whole.
    realms: context_manager.Realms,
    /// The agent's module records alive, by identity hash
    /// (protocol_modules.Records), for the callbacks V8 hands a module - a
    /// Link's referrer, import.meta. Read and written on the agent's own
    /// thread only, through its end; its storage goes with the record. It
    /// was a `threadlocal`, every agent's on the thread in one map.
    modules: protocol_modules.Records = .empty,
    /// The agent's worker realms made and not yet destroyed
    /// (worker_realm.Records): what each one's end needs once the context
    /// manager has retired it. Read and written on the agent's own thread
    /// only; its storage goes with the record. It was a `threadlocal`.
    worker_realms: worker_realm.Records = .empty,
    /// The agent's live wrapper caches, one per realm (wrapper_cache.Caches):
    /// where a cache looks for another of the agent's realms still wrapping
    /// an instance before it frees it. Read and written on the agent's own
    /// thread only, through its end; its storage goes with the record. It was
    /// a `threadlocal`.
    caches: @import("wrapper_cache.zig").Caches = .empty,
    /// How many "prepare to run script"s are open on the agent without their
    /// "clean up" (protocol_scripts.zig): each a realm execution context on
    /// the agent's JavaScript execution context stack - an agent's own
    /// (ECMAScript 9.4 "an agent ... has its own execution context stack"),
    /// whether or not a JavaScript frame runs above it. Read and written on
    /// the agent's own thread only. It was a `threadlocal`: one agent's open
    /// prepare made another agent on the thread skip its checkpoint.
    prepared_scripts: u32 = 0,
    /// The isolate's default microtask queue and the host microtasks queued
    /// in it: every realm's queue but a window agent's - a worker agent's
    /// realms, a Window realm made with no window agent, the utility
    /// contexts. The agent's thread only.
    default_queue: MicrotaskQueueState = .{},
    /// [window_agent_microtask_queues] The agent's similar-origin window
    /// agents' queues (`WindowAgentQueue`), in the order they were made: one
    /// per WindowRealmOptions.agent_cluster key its live Window realms were
    /// made with, and the ones whose last realm ended until a checkpoint
    /// finds them done (`releaseEndedWindowAgents`). Null for an agent with
    /// none - a worker's, a test's - whose checkpoints are the default
    /// queue's alone, as before. The agent's thread only.
    window_agent_queues: ?*WindowAgentQueue = null,
    /// The event loop's checkpoint of every queue runs (`checkpointEveryQueue`):
    /// each queue's completion leaves HostHooks.afterMicrotaskCheckpoint
    /// (HTML "perform a microtask checkpoint" steps 5-8: rejected promises,
    /// IndexedDB transactions, Long Animation Frames' pending script) owed
    /// (`checkpoint_hook_owed`), and it runs once, after the last queue - as
    /// it ran once at the end of the one shared queue's checkpoint. Run after
    /// the default queue, before a window agent's jobs, it finished a pending
    /// script before the reaction that is its script ran
    /// (tests/html/loaf1_script_timing_test.zig). The agent's thread only.
    deferring_checkpoint_hook: bool = false,
    checkpoint_hook_owed: bool = false,
    /// A checkpoint of an agent that waits for its isolate runs
    /// (`performOwnCheckpoint`): none begins inside it, though the agent has
    /// its isolate by then. The agent's thread only.
    own_checkpoint: bool = false,
    /// An interrupt's abort in force (engine.abortInterruptedScript), and
    /// what ends it: the outermost clean up after running script, or the
    /// end of the checkpoint it was made in. The agent's thread only.
    interrupted_abort: InterruptedAbort = .none,
    /// A message of a client's that the debugger's pause runs (`runInPause`).
    /// The agent's thread only.
    paused_message: PausedMessage = .none,
    /// engine.requestInterruptLater's, until it is asked for. Under
    /// `agents_lock`.
    later_interrupt: ?LaterInterrupt = null,
    /// engine.scriptsCutShort (`noteCutShort`). The agent's thread only.
    scripts_cut_short: u32 = 0,
    /// The agent's inspector handles a protocol message (`beginDispatch`). The
    /// agent's thread only.
    dispatching: bool = false,
    /// The records of the host's microtasks (`QueuedMicrotask`), whatever
    /// queue they are in. The agent's thread only; ended by `endAgent`.
    microtask_records: MicrotaskRecords = .{},
    /// Small L1-hot freelist of `.objects`-allocated `Reaction` nodes (capped
    /// at `free_reactions_cap`), avoiding per-reaction quarantine churn in
    /// tight async pipelines (`streams.pipe-through-decoder`,
    /// `streams.transform-chain`). Freed in `endAgent`.
    free_reactions: ?*@import("protocol_promises.zig").Reaction = null,
    free_reactions_count: u8 = 0,
    /// Small L1-hot freelist of `.objects`-allocated `V8PromiseHandle` nodes
    /// (capped at `free_promise_handles_cap`), avoiding per-promise quarantine
    /// churn in tight async pipelines. Freed in `endAgent`.
    free_promise_handles: ?*@import("engine.zig").V8PromiseHandle = null,
    free_promise_handles_count: u8 = 0,
    /// The promise capabilities held strongly, by a Global each: what a
    /// realm's detach looks through for its own (`weakenHandlesOf`). A list
    /// through the handles, so that a promise is listed and taken off by a few
    /// stores. The agent's thread only.
    strong_capabilities: ?*@import("engine.zig").V8PromiseHandle = null,
    /// The agent is ending (`endAgent`): its hooks are forgotten, and
    /// `recordOf` no longer finds it - nothing reaches the host from here on,
    /// and nothing is made for the agent - while its realms end, which still
    /// look their contexts up (`realmsOf`). Then `removeAgent` takes it out.
    ending: bool = false,
    /// [memory_limit] The agent's script reached its memory limit and the
    /// agent is killed (memory_limit.zig; GH #418): nothing of it runs again.
    /// The near-heap-limit callback's data is this record.
    memory_limit: memory_limit.State = .{},
    /// How often something of the agent came to a check of V8's after its kill
    /// (`runsAfterItsKill`), for a test. The agent's thread only.
    asked_again_for_test: if (builtin.is_test) u32 else void = if (builtin.is_test) 0 else {},
};

/// What memory_limit.zig's callback reads of `data`, the agent's record. An
/// agent whose end began reaches its host no more: its hook is not called.
fn memoryLimitAgentOf(data: *anyopaque) memory_limit.Agent {
    const record: *AgentRecord = @ptrCast(@alignCast(data));
    return .{
        .isolate = record.isolate.?,
        .name = record.name,
        .hooks = if (record.ending) &no_memory_limit_hooks else record.hooks,
        .host = record.host,
        .state = &record.memory_limit,
    };
}
const no_memory_limit_hooks: engine.HostHooks = .{};

/// [memory_limit] Whether `isolate`'s agent is killed - its script reached
/// its memory limit: no script, callback, microtask or engine task of it may
/// run (memory_limit.zig). False for an isolate createAgent did not make. On
/// the agent's thread: one load there while the agent lives
/// (`fastRecordOf`), the registry - its record found through its end too,
/// unlike `recordOf` - once its end began.
pub fn memoryLimitExceeded(isolate: *ffi.Isolate) bool {
    return killed(fastRecordOf(isolate), isolate);
}

/// [memory_limit] `memoryLimitExceeded` of an agent by its name, one that waits
/// included.
pub fn isKilled(agent: *Agent) bool {
    if (waiting_agent.recordNamed(agent)) |record| return record.memory_limit.isExceeded();
    return memoryLimitExceeded(@ptrCast(agent));
}

fn killed(found: ?*AgentRecord, isolate: *ffi.Isolate) bool {
    const record = found orelse blk: {
        std.Io.Threaded.mutexLockUncancelable(&agents_lock);
        defer std.Io.Threaded.mutexUnlock(&agents_lock);
        break :blk agents.get(isolate) orelse return false;
    };
    return record.memory_limit.isExceeded();
}

/// [memory_limit] The agent's near-heap-limit callback again on top of any
/// added after it: V8's inspector adds its own on Debugger.enable
/// (src/inspector/v8-debugger.cc V8Debugger::enable), and V8 calls only the
/// newest (Heap::InvokeNearHeapLimitCallback) - which would pause, raise the
/// limit to four times the initial one, and end the process when that is
/// reached. Called after an inspector dispatch (protocol_inspector).
pub fn raiseMemoryLimitCallback(isolate: *ffi.Isolate) void {
    const record = callbackRecordOf(isolate) orelse return;
    memory_limit.raiseAbove(isolate, &record.memory_limit, record, memoryLimitAgentOf);
}

/// [memory_limit] The heap of `isolate`'s agent is looked at when its script
/// goes on (memory_limit.zig `Callback.scriptGoesOn`): V8 runs an interrupt at
/// the script's next check, before the script has asked for anything more. On
/// the agent's thread, from inside a collection too. The interrupt finds the
/// agent by its isolate, for the record goes before the isolate's last script
/// has run.
pub fn lookWhenScriptGoesOn(isolate: *ffi.Isolate) void {
    ffi.v8_Isolate_RequestInterrupt(isolate, scriptGoesOn, null);
}

fn scriptGoesOn(isolate: *ffi.Isolate, _: ?*anyopaque) callconv(.c) void {
    const record = callbackRecordOf(isolate) orelse return;
    memory_limit.Callback(memoryLimitAgentOf).scriptGoesOn(record);
}

/// The agent's teardown holds (engine.deferTeardowns); null for an isolate
/// createAgent did not make, which then holds nothing. Called on the agent's
/// own thread only.
pub fn teardownHoldsOf(agent: *const anyopaque) ?*@import("wrapper_cache.zig").TeardownHolds {
    const record = recordOf(agent) orelse return null;
    return &record.teardown_holds;
}

/// The agent's PatternMatcher, made on its first use; null for an isolate
/// createAgent did not make (a test's own), which then matches in a context
/// made for the call. Called on the agent's own thread only.
pub fn patternMatcherOf(isolate: *ffi.Isolate) ?*ffi.PatternMatcher {
    const record = callbackRecordOf(isolate) orelse return null;
    if (record.pattern_matcher == null) record.pattern_matcher = ffi.v8_PatternMatcher_New();
    return record.pattern_matcher;
}

/// The agent's inspector (protocol_inspector.zig), made on its first need
/// with the agent's allocator; null for an isolate createAgent did not make,
/// for an agent whose end has begun, or when V8 could not make one. Called
/// on the agent's own thread only, with its isolate entered.
pub fn inspectorOf(isolate: *ffi.Isolate) ?*protocol_inspector.Inspector {
    const record = recordOf(isolate) orelse return null;
    if (record.inspector == null) record.inspector = protocol_inspector.Inspector.create(record.allocator, isolate, record.inspector_client) catch null;
    return record.inspector;
}

/// engine.installInspectorClient: no need of an inspector. A Browser without a client's session has none, and a
/// process that is copied for each page (GitHub #691) has none that its copies would share the names of.
pub fn setInspectorClient(agent: *const anyopaque, client: ?*const engine.InspectorClient) void {
    const record = recordOf(agent) orelse return;
    record.inspector_client = client;
    if (record.inspector) |inspector| inspector.client = client;
}

/// The agent's inspector if one was made (never makes one): what an
/// operation that has nothing to do without one asks.
pub fn existingInspectorOf(isolate: *ffi.Isolate) ?*protocol_inspector.Inspector {
    const record = recordOf(isolate) orelse return null;
    return record.inspector;
}

/// [repl_mode] The agent's console session, made on its first use with the
/// agent's allocator; null for an isolate createAgent did not make (a test's
/// own), for an agent whose end has begun, or when V8 could not make one.
/// Called on the agent's own thread only, with its isolate entered.
pub fn replSessionOf(isolate: *ffi.Isolate) ?*protocol_repl.Session {
    const record = recordOf(isolate) orelse return null;
    if (record.repl == null) record.repl = protocol_repl.Session.create(record.allocator, isolate) catch null;
    return record.repl;
}

/// The agent's ObservableArray registry, made on its first use with the
/// agent's allocator; null for an isolate createAgent did not make, or when
/// there is no memory for it. Called on the agent's own thread only.
pub fn observableArraysOf(isolate: *ffi.Isolate) ?*observable_array.Registry {
    const record = callbackRecordOf(isolate) orelse return null;
    if (record.observable_arrays == null) record.observable_arrays = observable_array.Registry.create(record.allocator) catch null;
    return record.observable_arrays;
}

/// `observableArraysOf` for a call that `isolate`'s own script made, which has it
/// entered: what `fastRecordOf` reads, and none is made. BORROWED, for the call: the
/// registry is its agent record's, which frees it at the agent's end; null once that
/// has begun.
pub inline fn observableArraysInCall(isolate: *ffi.Isolate) ?*observable_array.Registry {
    const storage = isolate_templates.getTemplateStorage(isolate) orelse return null;
    const record: *AgentRecord = @ptrCast(@alignCast(storage.agent_record orelse return null));
    return record.observable_arrays;
}

// process-wide: the lock over `agents`, the process's one index of live agents, which every Browser's and worker's thread reaches
var agents_lock: std.Io.Mutex = .init;
/// Tests only (tests/v8/cb8_stack_roots_test.zig): hold the agents' lock
/// from a thread of the test's, to pin that a collection's atomic pause
/// takes no lock (refcount step 8's stack roots, walked there). A build that
/// is not a test refuses to compile a call.
pub fn lockAgentsForTest() void {
    if (!@import("builtin").is_test) @compileError("lockAgentsForTest is for tests only");
    std.Io.Threaded.mutexLockUncancelable(&agents_lock);
}

/// Tests only: end `lockAgentsForTest`'s hold.
pub fn unlockAgentsForTest() void {
    if (!@import("builtin").is_test) @compileError("unlockAgentsForTest is for tests only");
    std.Io.Threaded.mutexUnlock(&agents_lock);
}

/// Every agent made by createAgent and not yet destroyed, by its name
/// (`AgentRecord.name`) and by its isolate, which is most agents' name and
/// comes later to one that waited (waiting_agent.zig).
// process-wide: V8's isolates are the process's, and a hook dispatch finds its agent's record by isolate from any thread; each Browser and worker adds and removes only its own agents' records, always under agents_lock (the records themselves are their Browser's or WorkerHost's)
var agents: std.AutoHashMapUnmanaged(*const anyopaque, *AgentRecord) = .empty;

/// How many agents createAgent restored from the engine's snapshot and that
/// are not yet ended - each reads the snapshot's bytes in place, so the host
/// may free them only when this is 0 (deinitializeEngine checks it).
pub fn liveSnapshotAgents() usize {
    std.Io.Threaded.mutexLockUncancelable(&agents_lock);
    defer std.Io.Threaded.mutexUnlock(&agents_lock);
    var count: usize = 0;
    var records = agents.iterator();
    while (records.next()) |entry| {
        const record = entry.value_ptr.*;
        if (entry.key_ptr.* == @as(*const anyopaque, record.name) and record.from_snapshot) count += 1;
    }
    return count;
}

/// How many agents createAgent made that are not yet ended - each with its
/// realms, Browsers' and tests' alike. Diagnostics only (the adapter's
/// `live_agents` counter): the Crane test runner reads it after every test,
/// and an agent a test left alive fails that test by name.
pub fn liveAgentCount() usize {
    std.Io.Threaded.mutexLockUncancelable(&agents_lock);
    defer std.Io.Threaded.mutexUnlock(&agents_lock);
    var count: usize = 0;
    var records = agents.iterator();
    while (records.next()) |entry| count += @intFromBool(entry.key_ptr.* == @as(*const anyopaque, entry.value_ptr.*.name));
    return count;
}

/// [memory_limit] The cage budget's nudge (cage_budget.zig; GH #422,
/// [ruling oom422-4]): V8's moderate memory-pressure notice to every live
/// agent but `except`, from this thread (v8_wrapper.cpp
/// v8_Isolate_NudgeMemoryPressure: V8 allows another thread). An agent whose
/// end began is skipped: `ending` is set under this lock (forgetAgent) and
/// removeAgent takes it before the isolate is disposed, so every isolate
/// nudged is alive. Never waits - it runs inside a collection's callbacks -
/// so a busy lock sends nothing: false.
pub fn nudgeAgents(except: ?*ffi.Isolate) bool {
    if (!agents_lock.tryLock()) return false;
    defer std.Io.Threaded.mutexUnlock(&agents_lock);
    var records = agents.iterator();
    while (records.next()) |entry| {
        const record = entry.value_ptr.*;
        // (One that waited is listed under its name too.)
        const isolate = record.isolate orelse continue;
        if (entry.key_ptr.* == @as(*const anyopaque, isolate) and isolate != except and !record.ending) ffi.v8_Isolate_NudgeMemoryPressure(isolate);
    }
    return true;
}

/// [memory_limit] Whether `nudgeAgents` would nudge `isolate` now: false for
/// an isolate createAgent did not make or whose end began.
pub fn nudgeable(isolate: *ffi.Isolate) bool {
    std.Io.Threaded.mutexLockUncancelable(&agents_lock);
    defer std.Io.Threaded.mutexUnlock(&agents_lock);
    const record = agents.get(isolate) orelse return false;
    return !record.ending;
}

/// The hooks of the agent whose isolate this is; null for an isolate
/// createAgent did not make (a test's own), and for an agent whose end has
/// begun (`AgentRecord.ending`).
/// Whether `createAgent` entered `isolate` for its agent's life
/// (`AgentRecord.entered_for_life`): `destroyAgent` exits it last.
pub fn enteredForLife(isolate: *const anyopaque) bool {
    // Asked by destroyAgent, the agent's end: an end begun before it
    // (`forgetAgent`) hides nothing from it (`endingRecordOf`).
    const record = endingRecordOf(isolate) orelse return false;
    return record.entered_for_life;
}

/// The record of the agent whose isolate this is, whether or not its end
/// has begun (`AgentRecord.ending`); null for an isolate createAgent did not
/// make, or whose record `removeAgent` took out. For the agent's END alone
/// (destroyAgent, endAgent), which must find everything the record holds
/// whoever began the end: `recordOf` hides an ending agent from everything
/// else, and when the end itself used it after its own first step had run
/// (agents.forgetAgent), it skipped all the record's cleanup -
/// memory_limit.uninstall among it - and removeAgent freed the record with
/// V8's callbacks still holding it (GH #526).
fn endingRecordOf(agent: *const anyopaque) ?*AgentRecord {
    std.Io.Threaded.mutexLockUncancelable(&agents_lock);
    defer std.Io.Threaded.mutexUnlock(&agents_lock);
    return agents.get(agent);
}

/// The record of the agent whose isolate this is, from the agent registry
/// under its process-wide lock (about 127 ns: dom.mutation_observer_
/// algorithms.walk_before_asking): null for an isolate createAgent did not
/// make, and once its end has begun (`AgentRecord.ending`). Pure Zig - no
/// V8 call - so code an executable without V8 reaches (the src/dom module's
/// tests, through engine.hostStateOf) still links. Code that V8 itself
/// reaches - a callback, a binding - asks `callbackRecordOf`. `agent` is its
/// name or its isolate, and no more than an address here.
pub fn recordOf(agent: *const anyopaque) ?*AgentRecord {
    std.Io.Threaded.mutexLockUncancelable(&agents_lock);
    defer std.Io.Threaded.mutexUnlock(&agents_lock);
    const record = agents.get(agent) orelse return null;
    if (record.ending) return null;
    if (comptime @import("builtin").mode == .debug) _ = record.locked_record_answers.fetchAdd(1, .monotonic);
    return record;
}

/// What the host calls the agent whose isolate this is (waiting_agent.zig): the
/// isolate itself where nobody made it another, and for one createAgent did not
/// make. On the agent's thread, with the isolate entered or not.
pub fn nameOf(isolate: *ffi.Isolate) *Agent {
    const record = ownRecordOf(isolate) orelse return @ptrCast(isolate);
    return record.name;
}

/// `recordOf` for code only V8 reaches - a V8 callback, a binding, a
/// function that calls V8 already - which links V8 anyway: one load from
/// the isolate on the thread that has it entered (`fastRecordOf`), the
/// registry under its lock anywhere else (lane tpc; the integrator's
/// design (B), 5:17 PM ET: the realm's own answer for html and the DOM is
/// runtime.ContextData.host_state, a field read).
pub fn callbackRecordOf(isolate: *ffi.Isolate) callconv(hot) ?*AgentRecord {
    return fastRecordOf(isolate) orelse recordOf(isolate);
}

/// The record of the agent whose isolate this is, for code only V8 reaches
/// that answers through the agent's end (`windowRealmsOf`): `fastRecordOf`
/// on the thread that has the isolate entered, the registry under its lock
/// anywhere else - ending or not, as the registry answers.
///
/// The same answer either way, by the order of the record's two homes: the
/// registry has it from before createAgent puts it on the isolate's storage
/// until after forgetAgent takes it off (removeAgent), so whenever the
/// storage answers, the registry would have answered the same record. Lane
/// evt657 (GitHub #657, #665): a callback call's refusal check asked for the
/// agent's Window realms twice under the lock. The accessors beside it
/// (realmsOf, preparedScriptsOf, deferredTeardownOf, ...) stay pure Zig and
/// locked, as recordOf does: executables that link no V8 - the src/dom
/// module's tests - reach them, and fastRecordOf calls into V8. Blink, WebKit
/// and Gecko reach their per-isolate state through a field
/// (V8PerIsolateData from Isolate::GetData, JSVMClientData,
/// CycleCollectedJSContext::Get), never a lock per call.
///
/// `agent` is its name or its isolate; the name of an agent that waited is its
/// record's.
fn ownRecordOf(agent: *const anyopaque) ?*AgentRecord {
    if (waiting_agent.recordNamed(agent)) |record| return record;
    if (fastRecordOf(@ptrCast(@constCast(agent)))) |record| {
        if (comptime @import("builtin").mode == .debug) record.read_path_counts.record_fast_answers += 1;
        return record;
    }
    std.Io.Threaded.mutexLockUncancelable(&agents_lock);
    defer std.Io.Threaded.mutexUnlock(&agents_lock);
    const record = agents.get(agent) orelse return null;
    if (comptime @import("builtin").mode == .debug) _ = record.locked_record_answers.fetchAdd(1, .monotonic);
    return record;
}

/// The record with no lock, for the thread that has `isolate` entered: the
/// one createAgent put on the isolate's own storage
/// (isolate_templates.IsolateTemplates.agent_record). A thread with the
/// isolate entered has the isolate to itself - one thread uses an isolate
/// at a time - and the storage's record is set and cleared only with the
/// isolate entered (createAgent, forgetAgent), so no clear or free can run
/// while this reads it. Null on any other thread, before createAgent set it
/// and after forgetAgent cleared it: the caller asks the registry then. In line:
/// two loads and their tests, which a call of its own doubled (47 instructions of
/// a queueMicrotask()).
pub fn fastRecordOf(isolate: *ffi.Isolate) callconv(hot) ?*AgentRecord {
    if (ffi.v8_Isolate_GetCurrent() != isolate) return null;
    const storage = isolate_templates.getTemplateStorage(isolate) orelse return null;
    const record = storage.agent_record orelse return null;
    return @ptrCast(@alignCast(record));
}

/// The agent's allocator (AgentOptions.allocator: its Browser's or worker's
/// heap general allocator), available through the agent's end. The hot path
/// reads V8 embedder data slot 0 (`isolate_allocator`) directly, in one call
/// with no `GetCurrent` or mutex; while the slot is empty (createAgent has
/// not installed it yet, or installing it failed) the agent's record
/// answers (`agentAllocatorOf`).
///
/// An isolate with neither - one createAgent did not make, or whose agent
/// has ended - has no allocator to answer, and asking is a programming
/// error: it panics, naming the isolate, in every build mode. It answered
/// libc's allocator once, a path out of the hardened heap for anything
/// that reached it (lane alloc2, queue 169): the snapshot generator's
/// isolate did. An isolate the adapter allocates for without an agent - a
/// test's own, the SnapshotCreator's - is given its allocator explicitly
/// first (isolate_allocator.initIsolateAllocator).
pub inline fn allocatorOf(isolate: *ffi.Isolate) std.mem.Allocator {
    if (isolate_allocator.getIsolateAllocator(isolate)) |a| return a;
    return allocatorOfSlow(isolate);
}

fn allocatorOfSlow(isolate: *ffi.Isolate) std.mem.Allocator {
    @branchHint(.cold);
    return agentAllocatorOf(isolate) orelse noAgentAllocator(isolate);
}

/// The allocator `isolate`'s adapter state is made with: the isolate's slot
/// 0, else its agent's record (on the isolate's own storage for the thread
/// that has it entered, else the registry). Null for an isolate createAgent
/// did not make that was given none, and once its agent's record has gone -
/// never libc's.
pub fn agentAllocatorOf(isolate: *ffi.Isolate) ?std.mem.Allocator {
    if (isolate_allocator.getIsolateAllocator(isolate)) |a| return a;
    if (fastRecordOf(isolate)) |r| return r.allocator;
    std.Io.Threaded.mutexLockUncancelable(&agents_lock);
    defer std.Io.Threaded.mutexUnlock(&agents_lock);
    const record = agents.get(isolate) orelse return null;
    return record.allocator;
}

fn noAgentAllocator(isolate: *ffi.Isolate) noreturn {
    @branchHint(.cold);
    std.debug.panic("protocol_agents.allocatorOf: isolate {*} has no agent allocator - createAgent did not make it, or its agent has ended. An isolate the adapter allocates for without an agent is given its allocator first (isolate_allocator.initIsolateAllocator); there is no libc fallback", .{isolate});
}

/// The stack of the agent's Window realms whose end is under way
/// (`AgentRecord.ending_window_realms`), until the agent's record goes -
/// through its end too; null for an isolate createAgent did not make. Called
/// on the agent's own thread only.
pub fn endingWindowRealmsOf(agent: *const anyopaque) ?*?*const protocol_realms.EndingRealm {
    std.Io.Threaded.mutexLockUncancelable(&agents_lock);
    defer std.Io.Threaded.mutexUnlock(&agents_lock);
    const record = agents.get(agent) orelse return null;
    if (comptime @import("builtin").mode == .debug) _ = record.locked_record_answers.fetchAdd(1, .monotonic);
    return &record.ending_window_realms;
}

/// The agent's Window realms (`AgentRecord.window_realms`;
/// protocol_realms.realmsOfAgent), until its end begins - as `recordOf`
/// answered them, which the realms' every state lookup asked under the
/// registry's lock: twice a callback call, in the callback realm's refusal
/// check (protocol_realms.isDetached, isAttachedFrame; lane evt657, GitHub
/// #665). Null for an isolate createAgent did not make, or once its end has
/// begun (`AgentRecord.ending`).
pub fn windowRealmsOf(agent: *const anyopaque) ?*protocol_realms.WindowRealms {
    const record = ownRecordOf(agent) orelse return null;
    if (record.ending) return null;
    return &record.window_realms;
}

/// The count of the agent's open "prepare to run script"s
/// (`AgentRecord.prepared_scripts`), until the agent's record goes - through
/// its end too; null for an isolate createAgent did not make. Called on the
/// agent's own thread only.
pub fn preparedScriptsOf(agent: *const anyopaque) ?*u32 {
    std.Io.Threaded.mutexLockUncancelable(&agents_lock);
    defer std.Io.Threaded.mutexUnlock(&agents_lock);
    const record = agents.get(agent) orelse return null;
    if (comptime @import("builtin").mode == .debug) _ = record.locked_record_answers.fetchAdd(1, .monotonic);
    return &record.prepared_scripts;
}

/// The module records of the agent whose isolate this is
/// (protocol_modules.Records), until the agent's record goes - through its
/// end; null for an isolate createAgent did not make. Called on the agent's
/// own thread only.
pub fn modulesOf(isolate: *ffi.Isolate) ?*protocol_modules.Records {
    std.Io.Threaded.mutexLockUncancelable(&agents_lock);
    defer std.Io.Threaded.mutexUnlock(&agents_lock);
    const record = agents.get(isolate) orelse return null;
    if (comptime @import("builtin").mode == .debug) _ = record.locked_record_answers.fetchAdd(1, .monotonic);
    return &record.modules;
}

/// The worker realms of the agent whose isolate this is
/// (worker_realm.Records), until the agent's record goes; null for an isolate
/// createAgent did not make. Called on the agent's own thread only.
pub fn workerRealmsOf(isolate: *ffi.Isolate) ?*worker_realm.Records {
    std.Io.Threaded.mutexLockUncancelable(&agents_lock);
    defer std.Io.Threaded.mutexUnlock(&agents_lock);
    const record = agents.get(isolate) orelse return null;
    if (comptime @import("builtin").mode == .debug) _ = record.locked_record_answers.fetchAdd(1, .monotonic);
    return &record.worker_realms;
}

/// The live wrapper caches of the agent whose isolate this is
/// (wrapper_cache.Caches), until the agent's record goes - through its end,
/// while its realms' caches end; null for an isolate createAgent did not
/// make. Called on the agent's own thread only.
pub fn cachesOf(isolate: *ffi.Isolate) ?*@import("wrapper_cache.zig").Caches {
    std.Io.Threaded.mutexLockUncancelable(&agents_lock);
    defer std.Io.Threaded.mutexUnlock(&agents_lock);
    const record = agents.get(isolate) orelse return null;
    if (comptime @import("builtin").mode == .debug) _ = record.locked_record_answers.fetchAdd(1, .monotonic);
    return &record.caches;
}

/// The realms of the agent whose isolate this is (context_manager.Realms),
/// until the agent's record goes - through the agent's end, while its realms
/// end; null for an isolate createAgent did not make. They allocate with the
/// agent's allocator unless a test chose another (context_manager.
/// useAllocator). Called on the agent's own thread only - with no lock where
/// that thread has the isolate entered, which every lookup by context has
/// (`ownRecordOf`; lane bind621).
pub fn realmsOf(agent: *const anyopaque) ?*context_manager.Realms {
    const record = ownRecordOf(agent) orelse return null;
    return &record.realms;
}

/// `realmsOf` for a caller that has `isolate` current - every reader of a
/// context has - from the isolate's own storage, as `fastRecordOf` reads it:
/// null before the agent's record is on it and once it has left (forgetAgent),
/// when `realmsOf` answers, through the agent's end.
pub inline fn enteredRealmsOf(isolate: *ffi.Isolate) ?*context_manager.Realms {
    if (comptime @import("builtin").mode == .debug) invariant.assert(ffi.v8_Isolate_GetCurrent() == isolate, @src());
    const storage = isolate_templates.getTemplateStorage(isolate) orelse return null;
    const record: *AgentRecord = @ptrCast(@alignCast(storage.agent_record orelse return null));
    return &record.realms;
}

/// The isolated worlds of the agent whose isolate this is
/// (`AgentRecord.worlds`), until its record goes - through its end too, as
/// `realmsOf`; null for an isolate createAgent did not make. Called on the
/// agent's own thread only.
pub fn worldsOf(agent: *const anyopaque) ?*@import("protocol_worlds.zig").AgentWorlds {
    std.Io.Threaded.mutexLockUncancelable(&agents_lock);
    defer std.Io.Threaded.mutexUnlock(&agents_lock);
    const record = agents.get(agent) orelse return null;
    if (comptime @import("builtin").mode == .debug) _ = record.locked_record_answers.fetchAdd(1, .monotonic);
    return &record.worlds;
}

/// HostHooks.agentClusterOf for `realm` of the agent whose isolate this is:
/// the realm's agent cluster key, or 0 - no cluster known, nothing checked -
/// for an agent without the hook, or an isolate createAgent did not make.
pub fn agentClusterOf(isolate: *ffi.Isolate, realm: Context) u64 {
    const record = callbackRecordOf(isolate) orelse return 0;
    const call = record.hooks.agentClusterOf orelse return 0;
    return call(record.host, realm);
}

/// HostHooks.scriptPartition for `realm` of the agent whose isolate this is: whose scripts one of the realm's may share a compiled
/// form with, BORROWED until the host runs again. "" - nobody's - where the host names none, for an agent without the hook, and for
/// an isolate createAgent did not make.
pub fn scriptPartitionOf(isolate: *ffi.Isolate, realm: Context) []const u8 {
    const record = callbackRecordOf(isolate) orelse return "";
    const call = record.hooks.scriptPartition orelse return "";
    return call(record.host, realm) orelse "";
}

/// HostHooks.recordTimingInfoForUserCallback of the agent whose isolate this
/// is (Long Animation Frames 4.1): `function` is the callback about to run,
/// BORROWED for the call, in its associated realm `relevant` (null - a realm
/// the context manager does not host - is no settings object: nothing to
/// record). One load and a branch for an agent without the hook, in line.
pub inline fn recordTimingInfoForUserCallback(isolate: *ffi.Isolate, relevant: ?Context, identifier: []const u8, function: *ffi.Value) void {
    const realm = relevant orelse return;
    const record = callbackRecordOf(isolate) orelse return;
    const hook = record.hooks.recordTimingInfoForUserCallback orelse return;
    hook(record.host, realm, identifier, runtime.JSValue.fromHandle(function));
}

/// HostHooks.recordTimingInfoForPromiseResolver of the agent whose isolate
/// this is (Long Animation Frames 4.1), for a promise made in `context`: its
/// relevant realm is the one the context manager hosts for it, looked up
/// only for an agent with the hook (none hosted: no settings object, nothing
/// recorded).
pub fn recordTimingInfoForPromiseResolver(isolate: *ffi.Isolate, context: *ffi.Context, kind: engine.PromiseResolverKind) void {
    const record = callbackRecordOf(isolate) orelse return;
    const hook = record.hooks.recordTimingInfoForPromiseResolver orelse return;
    const realm = context_manager.get(context) orelse return;
    hook(record.host, realm, kind);
}

/// `recordTimingInfoForPromiseResolver` for a promise whose relevant realm the
/// caller has.
pub fn recordTimingInfoForPromiseResolverIn(isolate: *ffi.Isolate, realm: Context, kind: engine.PromiseResolverKind) void {
    const record = callbackRecordOf(isolate) orelse return;
    const hook = record.hooks.recordTimingInfoForPromiseResolver orelse return;
    hook(record.host, realm, kind);
}

/// HTML's cross-origin isolated capability; absent hooks deny shared memory.
pub fn crossOriginIsolatedCapability(isolate: *ffi.Isolate, realm: Context) bool {
    const record = callbackRecordOf(isolate) orelse return false;
    const call = record.hooks.crossOriginIsolatedCapability orelse return false;
    return call(record.host, realm);
}

/// HostHooks.htmlConstructor [html_constructor] of the agent whose isolate
/// this is, with the host it is handed - what an [HTMLConstructor]
/// interface's construction runs (interface.zig). Null for an agent without
/// the hook, or an isolate createAgent did not make.
pub const HTMLConstructorHook = struct {
    hooks: engine.HTMLConstructorHooks,
    host: ?*anyopaque,
};

pub fn htmlConstructorHookOf(isolate: *ffi.Isolate) ?HTMLConstructorHook {
    const record = callbackRecordOf(isolate) orelse return null;
    const hooks = record.hooks.htmlConstructor orelse return null;
    return .{ .hooks = hooks, .host = record.host };
}

/// engine.agentHost: the host pointer `agent` was made with; null once
/// endAgent has forgotten it, or for an isolate createAgent did not make.
pub fn agentHost(agent: *Agent) ?*anyopaque {
    const record = recordOf(agent) orelse return null;
    return record.host;
}

/// engine.hostStateOf: the host state `agent` was made with; null when none
/// was given, once endAgent has forgotten it, or for an isolate createAgent
/// did not make.
pub fn hostStateOf(agent: *Agent) ?*engine.HostState {
    const record = recordOf(agent) orelse return null;
    return record.host_state;
}

/// The deferred teardown queue of the agent whose isolate this is: the one
/// the host gave it (AgentOptions.deferred_teardown), else the agent's own
/// (AgentRecord.own_deferred_teardown); null for an isolate createAgent did
/// not make, once its record went (removeAgent), and - a host's queue - once
/// its agent's end began.
pub fn deferredTeardownOf(agent: *const anyopaque) ?*runtime.gc.DeferredTeardown {
    std.Io.Threaded.mutexLockUncancelable(&agents_lock);
    defer std.Io.Threaded.mutexUnlock(&agents_lock);
    const record = agents.get(agent) orelse return null;
    if (comptime @import("builtin").mode == .debug) _ = record.locked_record_answers.fetchAdd(1, .monotonic);
    // A host's queue is not answered once the agent's end began: the host
    // drained it, and freed what was left of its DOM (a Browser's sweeps,
    // Browser.deinit), before ending the agent. The agent's OWN queue (a test
    // agent, which nothing sweeps) is answered through its end, until its
    // record goes: the realms that end inside it (isolate_lifecycle.
    // cleanupAll) release what their caches held - an event's target - and a
    // tree that leaves garbage is queued and drained there (context_manager.
    // endRealms), the queue closed only after.
    if (record.ending and record.own_deferred_teardown == null) return null;
    return record.deferred_teardown;
}

/// Run every teardown queued for `agent` now, its isolate entered: a full
/// collection (requestGarbageCollection) or the host short of memory asked
/// for everything the collector found to be freed.
pub fn drainDeferredTeardown(agent: *Agent) void {
    const queue = deferredTeardownOf(agent) orelse return;
    if (queue.isEmpty()) return;
    // Not inside a walk holding the agent's teardowns: what it queued is
    // torn down at the next turn instead (engine.deferTeardowns).
    if (teardownsHeld(agent)) return;
    const entered = EnteredIsolate.ifAny(agent);
    defer entered.leave();
    queue.drainAll();
}

// The test build's hooks for tests outside the adapter, which may not name
// V8 (lint-engine): the runner V8 took for an agent's engine, a task posted
// to it from any thread - as the engine posts one from another thread - and
// the agent's next queued engine deadline
// (tests/browser/oom422_window_agent_wake_test.zig, GH #469). C symbols, so
// a test of the Browser - which reaches no adapter module - can call them.
// Exported from createAgentWithYoungGeneration's test branch (`exported`),
// not from a container-level comptime block: a function's comptime export
// is made only where the function is analyzed, so only a test executable
// that makes agents - and so links the engine - has them. At container
// level they were made in every test executable that compiles this file,
// and those that link no engine (the adapter's inline tests, src-v8;
// src-html_core) failed to link on the V8 symbols they call. TestHooks is a
// plain decl named only in that test branch, so a build that is not a test
// never analyzes it and interns no type for it (docs/lessons/testing-a-
// test-only-type-in-a-release-build-renumbers-zigs-generic-names.md).
const TestHooks = struct {
    fn exported() void {
        comptime {
            @export(&engineTaskRunner, .{ .name = "crane_test_engine_task_runner" });
            @export(&releaseEngineTaskRunner, .{ .name = "crane_test_release_engine_task_runner" });
            @export(&postEngineTask, .{ .name = "crane_test_post_engine_task" });
            @export(&nextEngineTaskDelay, .{ .name = "crane_test_next_engine_task_delay" });
            @export(&holdScriptStreams, .{ .name = "crane_test_hold_script_streams" });
            @export(&holdScriptStreamEnds, .{ .name = "crane_test_hold_script_stream_ends" });
            @export(&liveScriptStreams, .{ .name = "crane_test_live_script_streams" });
            @export(&scriptStreamSlots, .{ .name = "crane_test_script_stream_slots" });
            @export(&refuseEngineAgent, .{ .name = "crane_test_refuse_engine_agent" });
        }
    }

    /// Every streaming parse that `agent` starts from now on calls `hold` on its own thread before it parses anything; null: none does.
    /// On the agent's thread. `hold` is copied.
    fn holdScriptStreams(agent: *anyopaque, hold: ?*const runtime.task_sink.Hold) callconv(.c) void {
        const record = recordOf(agent) orelse return;
        record.script_streams.probe.before_run = if (hold) |h| h.* else null;
    }

    /// As `holdScriptStreams`, once its parse has stopped and the agent's loop knows.
    fn holdScriptStreamEnds(agent: *anyopaque, hold: ?*const runtime.task_sink.Hold) callconv(.c) void {
        const record = recordOf(agent) orelse return;
        record.script_streams.probe.before_end = if (hold) |h| h.* else null;
    }

    /// How many streaming parses `agent` keeps: those that run, and those that somebody has still to take or to let go.
    fn liveScriptStreams(agent: *anyopaque) callconv(.c) usize {
        const record = recordOf(agent) orelse return 0;
        return record.script_streams.count;
    }

    /// `agent`, which waits for its isolate, is to find that there is none. On its thread.
    fn refuseEngineAgent(agent: *anyopaque) callconv(.c) void {
        waiting_agent.recordNamed(agent).?.waiting.?.refused_for_test = true;
    }

    /// How many texts that are all there the process's threads parse at a time.
    fn scriptStreamSlots() callconv(.c) usize {
        return @intCast(ffi.v8_ScriptStream_SlotsOfWhole());
    }

    fn dropNothing(_: ?*anyopaque) callconv(.c) void {}

    /// The runner V8 asked for at `agent`'s start, retained for the caller
    /// (null: none). On the agent's thread: the lookup is foreground-only
    /// (v8_wrapper.cpp CranePlatform::GetForegroundTaskRunner).
    fn engineTaskRunner(agent: *anyopaque) callconv(.c) ?*anyopaque {
        return @ptrCast(ffi.v8_test_ForegroundTaskRunner(waiting_agent.isolateOf(@ptrCast(agent)) orelse return null));
    }

    fn releaseEngineTaskRunner(runner: *anyopaque) callconv(.c) void {
        ffi.v8_test_TaskRunner_Release(@ptrCast(@alignCast(runner)));
    }

    /// Post `run(data)` to `runner` from any thread.
    fn postEngineTask(runner: *anyopaque, run: *const fn (?*anyopaque) callconv(.c) void, data: ?*anyopaque) callconv(.c) void {
        ffi.v8_test_TaskRunner_Post(@ptrCast(@alignCast(runner)), run, dropNothing, data, 0);
    }

    /// `agent`'s next queued engine deadline in nanoseconds, in `out`;
    /// false when none is queued. On the agent's thread.
    fn nextEngineTaskDelay(agent: *anyopaque, out: *u64) callconv(.c) bool {
        return ffi.v8_Isolate_NextForegroundTaskDelay(waiting_agent.isolateOf(@ptrCast(agent)) orelse return false, out);
    }
};

/// The engine queued a task for the agent - from any thread, under its
/// queue's lock (v8_wrapper.cpp ForegroundTaskRunner::post): the host's loop
/// recomputes its wait bound (engine.nextEngineTaskDelay). A bare notify,
/// as the network thread's news of a fetch: the task is the engine's, run
/// by engine.runEngineTasks, so the wake carries none. It allocates
/// nothing and leaves nothing in the sink for the loop to take and run - a
/// post here was a no-op task per engine task, and under an allocation
/// failure the window loop's "out of memory taking posted tasks"
/// ([ruling oom422-9]). A loop sees it through the wake word it read
/// before its turn looked at anything (TaskSink.waitForWorkSince: the
/// window's loop, runOnceBlocking; the worker's, WorkerEventLoop.turn).
fn wakeEngineLoop(data: ?*anyopaque) callconv(.c) void {
    const sink: *runtime.TaskSink = @ptrCast(@alignCast(data.?));
    sink.notify();
}
fn releaseEngineSink(data: ?*anyopaque) callconv(.c) void {
    const sink: *runtime.TaskSink = @ptrCast(@alignCast(data.?));
    sink.release();
}

/// A restore from `blob` was refused or failed, and the agent is made without
/// the snapshot: said at warn, with why. V8 keeps ONE read-only heap per
/// process, made by the first live isolate from ITS snapshot (v8_wrapper.cpp
/// g_read_only_heap; V8 13.1 ReadOnlyHeap::SetUp): while isolates made from
/// another snapshot live, Crane's blob cannot be restored - it crashed V8
/// (docs/testing/test-variant-findings-2026-11-02.tsv M1). Normal use never
/// gets here: a Browser's window agent is its process's first isolate, and
/// its workers come after it.
fn warnSnapshotRefused(blob: []const u8) void {
    switch (ffi.readOnlyHeapOrigin(blob)) {
        .builtin => log.warn("an agent asked for the engine's snapshot ({d} bytes at {*}) is made without it: the process's first live isolate was made from V8's built-in snapshot, and V8 keeps one read-only heap per process (a Browser with snapshot_path \"\", or a bare isolate, made before any snapshot agent)", .{ blob.len, blob.ptr }),
        .other_blob => log.warn("an agent asked for the engine's snapshot ({d} bytes at {*}) is made without it: the process's first live isolate was made from another snapshot blob, and V8 keeps one read-only heap per process", .{ blob.len, blob.ptr }),
        .none, .same, _ => log.warn("V8 could not make an isolate from the engine's snapshot ({d} bytes at {*}); making one without it", .{ blob.len, blob.ptr }),
    }
}

/// Whether `agent` was restored from the engine's snapshot
/// (engine.agentRestoredFromSnapshot): only then can its Window realms be
/// restored from it.
///
/// One that waits has been restored from nothing, and says what it would be from
/// now: it asks for the snapshot, and there is one. A realm made for it that
/// waits too asks again as it gets its context (waiting_realm.zig), for the
/// isolate may have been refused the snapshot by then (`warnSnapshotRefused`).
pub fn restoredFromSnapshot(agent: *Agent) bool {
    const record = recordOf(agent) orelse return false;
    if (record.waiting) |waiting| return waiting.options.from_snapshot and engine_snapshot != null;
    return record.from_snapshot;
}

/// HTML "obtain an agent" (a similar-origin window agent or a worker's): a
/// new isolate - restored from the engine's snapshot when asked for and one
/// was given - with [[CanBlock]] as the options say and the host's hooks
/// installed. The agent is its thread's: its isolate is entered here and
/// stays entered until `destroyAgent` (`AgentRecord.entered_for_life`), so
/// every operation on the agent's thread finds its engine current, whatever
/// realm is or is not entered - a renderer's main thread keeps its isolate
/// entered for the thread's life, and each worker thread its own. A realm's
/// own entries nest inside. (An agent made while another isolate is current
/// on the thread - a test's second agent - is not its thread's, and is
/// entered only per call, as before.)
pub fn createAgent(options: engine.AgentOptions) Error!*Agent {
    // Every agent of a build has the build's young generation
    // (-Dv8-young-generation-mb, young_generation.zig): the window agent's
    // isolate and every worker's are made here.
    return createAgentWithYoungGeneration(options, young_generation.limit);
}

/// `createAgent`, with the young generation's limit given - bytes of the
/// whole young generation, null for V8's own sizing - instead of read from
/// the build. The product has one limit, the build's, and calls
/// `createAgent`; this is the seam tests/v8/young_generation_limit_test.zig
/// pins other values through, since a test binary is one build.
pub fn createAgentWithYoungGeneration(options: engine.AgentOptions, young_generation_limit: ?usize) Error!*Agent {
    if (comptime @import("builtin").is_test) TestHooks.exported();
    // The queue the agent's garbage trees go to: the host's, else the
    // agent's own (AgentRecord.own_deferred_teardown).
    const own_queue: ?*runtime.gc.DeferredTeardown = if (options.deferred_teardown != null) null else blk: {
        const queue = options.allocator.create(runtime.gc.DeferredTeardown) catch return error.OutOfMemory;
        queue.* = runtime.gc.DeferredTeardown.init(options.allocator);
        break :blk queue;
    };
    errdefer if (own_queue) |queue| options.allocator.destroy(queue);
    const record = options.allocator.create(AgentRecord) catch return error.OutOfMemory;
    errdefer options.allocator.destroy(record);
    record.* = .{
        .name = waiting_agent.nameOfWaiting(record),
        .hooks = options.hooks,
        .host = options.host,
        .host_state = options.host_state,
        .allocator = options.allocator,
        .engine_task_sink = options.engine_task_sink,
        .deferred_teardown = options.deferred_teardown orelse own_queue,
        .own_deferred_teardown = own_queue,
        .worlds = .{ .allocator = options.allocator },
        .teardown_holds = .{ .allocator = options.allocator },
        .realms = .{ .allocator = options.allocator },
        .webassembly_compilations = .{ .allocator = options.allocator },
    };
    record.default_queue.record = record;
    if (!options.waits) {
        const grant = memory_limit.grantAtStart(options.memory_limit, cage_budget.maxYoungOf(young_generation_limit)) orelse return error.OutOfMemory;
        errdefer memory_limit.giveBack(grant);
        try startIsolate(record, &options, grant);
        return record.name;
    }
    // Where there is no room for its isolate, it is refused here, and not its first script.
    const least = memory_limit.grantToWait(options.memory_limit, cage_budget.maxYoungOf(young_generation_limit)) orelse return error.OutOfMemory;
    errdefer memory_limit.giveBack(least);
    const waiting = options.allocator.create(waiting_agent.Waiting) catch return error.OutOfMemory;
    errdefer options.allocator.destroy(waiting);
    waiting.* = .{ .options = options, .young_generation_limit = young_generation_limit, .grant = least };
    // Its host may be told of tasks as long as it waits, and lets go of the sink with
    // the agent: the hold that V8's task runner has of it is from the isolate on.
    record.waiting = waiting;
    std.Io.Threaded.mutexLockUncancelable(&agents_lock);
    defer std.Io.Threaded.mutexUnlock(&agents_lock);
    // direct-allocator: process-wide isolate -> *AgentRecord registry shared across all Browsers
    agents.put(std.heap.c_allocator, record.name, record) catch return error.OutOfMemory;
    return record.name;
}

/// waiting_agent.isolateOf: the agent of `record`, which waits, gets its isolate now, on
/// its thread. Null where it never gets one: it was killed, or it ends, or there is none for
/// it now, and it is killed for that (`refuseIsolate`).
pub noinline fn makeIsolateOf(record: *AgentRecord) ?*ffi.Isolate {
    const waiting = record.waiting orelse return null;
    if (record.ending or record.memory_limit.isExceeded()) return null;
    const node_wrappers = @import("node_wrappers.zig");
    // Before the isolate is there: nothing fails behind it.
    const room = record.allocator.create(node_wrappers.Registry) catch return refuseIsolate(record, error.OutOfMemory);
    // (Its own until the isolate has it, or `endWaitingAgent` gives it back.)
    waiting.grant = waiting.grant.grown(cage_budget.maxYoungOf(waiting.young_generation_limit));
    startIsolate(record, &waiting.options, waiting.grant) catch |err| {
        record.allocator.destroy(room);
        return refuseIsolate(record, err);
    };
    const isolate = record.isolate.?;
    // What stood on the agent's stack as it waited stands there still.
    if (isolate_templates.getTemplateStorage(isolate)) |storage| storage.call_roots.frames = waiting.native_frames;
    node_wrappers.takeKeeps(isolate, room, record.allocator, &waiting.node_keeps);
    record.waiting = null;
    record.allocator.destroy(waiting);
    // Its window agents have a queue of V8's each from here (`acquireWindowAgentQueue`),
    // but for one that V8 has none for: its realms take the default queue.
    var window_agent = record.window_agent_queues;
    while (window_agent) |queue| {
        window_agent = queue.next;
        if (queue.start(isolate)) {
            queue.state.handOver(isolate);
            continue;
        }
        // Behind what the default queue has.
        while (queue.state.waiting.popFirst()) |link| {
            QueuedMicrotask.of(link).queue = &record.default_queue;
            record.default_queue.waiting.append(link);
        }
        forgetWindowAgentQueue(record, queue);
    }
    record.default_queue.handOver(isolate);
    return isolate;
}

/// There is no isolate for the agent of `record`, whose first script is there. The page is
/// not to go on as if it had none: the agent is killed and its host told, as where its script
/// outgrows what the process has for it (memory_limit.zig; GH #422). It was promised its start
/// (`memory_limit.grantToWait`), so it is the machine that has no memory now.
fn refuseIsolate(record: *AgentRecord, why: Error) ?*ffi.Isolate {
    log.warn("an agent whose first script came did not get its isolate: {t}", .{why});
    memory_limit.markKilled(&record.memory_limit);
    if (record.hooks.scriptExceededMemoryLimit) |hook| hook(record.host, record.name);
    return null;
}

/// The isolate of the agent of `record`, with everything of the agent's that is on it. On
/// an error there is none, and the record is as it was.
/// `grant` stays the caller's then.
fn startIsolate(record: *AgentRecord, options: *const engine.AgentOptions, grant: memory_limit.Grant) Error!void {
    if (comptime builtin.is_test) if (record.waiting) |waiting| if (waiting.refused_for_test) return error.OutOfMemory;
    // [seeded_random] and [host_clock]: in the isolate's record before it
    // initializes - V8 may make its random number generator then. None of
    // either: an isolate exactly as before (v8_wrapper.cpp IsolateData).
    // The young generation's limit: the isolate's ResourceConstraints, read
    // once when its heap is configured (young_generation.zig), and less than
    // the build's where many agents share the cage (cage_budget.youngMaxAt).
    // [memory_limit] The agent's share of the process's one
    // pointer-compression cage (cage_budget.zig; GH #422), its start
    // ceiling with it, is `grant`: install takes it over.
    const isolate_options: ffi.IsolateOptions = .{
        .seeded = options.random_seed != null,
        .random_seed = options.random_seed orelse 0,
        .clock_context = if (options.clock) |agent_clock| agent_clock.context else null,
        .clock_wall_now = if (options.clock) |agent_clock| agent_clock.wall_now else null,
        .max_young_generation_bytes = grant.young_max,
        // The agent's start ceiling, under its memory limit (GH #418): its
        // old generation's ceiling until the budget grants it more.
        .max_old_generation_bytes = grant.old,
    };
    const isolate: *ffi.Isolate = blk: {
        if (options.from_snapshot) {
            if (engine_snapshot) |blob| {
                if (ffi.v8_Isolate_NewFromSnapshotWithOptions(blob.ptr, @intCast(blob.len), external_references.getRuntimeExternalReferencesPtr(), &isolate_options)) |i| break :blk i;
                warnSnapshotRefused(blob);
            }
        }
        // The engine is started by initializeEngine; a host that has not
        // called it gets the platform here, as worker_realm's agents do.
        break :blk ffi.v8_Isolate_NewWithOptions(&isolate_options) orelse return support.protocolError(error.OperationFailed);
    };
    errdefer ffi.v8_Isolate_Dispose(isolate);
    // The thread's agent: entered for its life (above). Exited before the
    // isolate is disposed, on a failure too.
    const entered_for_life = ffi.v8_Isolate_GetCurrent() == null;
    if (entered_for_life) ffi.v8_Isolate_Enter(isolate);
    errdefer if (entered_for_life) ffi.v8_Isolate_Exit(isolate);
    if (options.engine_task_sink) |sink| {
        const retained = sink.retain();
        if (!ffi.v8_Isolate_AttachForegroundTaskSink(isolate, retained, wakeEngineLoop, releaseEngineSink)) {
            retained.release();
            return error.OperationFailed;
        }
    }

    // [[CanBlock]]: false for a similar-origin window agent, whose one thread
    // Atomics.wait() would freeze - it throws a TypeError instead.
    ffi.v8_Isolate_SetAllowAtomicsWait(isolate, options.can_block);
    // [cross_origin_objects]: what V8 hands no cross-origin interceptor - a
    // [[Delete]], [[DefineOwnProperty]] or security-checked call on another
    // realm's WindowProxy or Location - throws a SecurityError.
    @import("cross_origin.zig").installOnIsolate(isolate);

    {
        std.Io.Threaded.mutexLockUncancelable(&agents_lock);
        defer std.Io.Threaded.mutexUnlock(&agents_lock);
        // direct-allocator: process-wide isolate -> *AgentRecord registry shared across all Browsers
        agents.put(std.heap.c_allocator, isolate, record) catch return error.OutOfMemory;
        record.isolate = isolate;
        // Its isolate is its name, unless it had one before that (waiting_agent.zig).
        if (record.waiting == null) record.name = @ptrCast(isolate);
        // What other threads asked before there was one to ask (`requestInterrupt`,
        // `killAgent`).
        for (record.interrupts.items) |_| ffi.v8_Isolate_RequestInterrupt(isolate, runInterrupt, null);
        if (record.memory_limit.isExceeded()) {
            askWhileItRuns(isolate);
            ffi.v8_Isolate_TerminateExecution(isolate);
        }
    }
    record.entered_for_life = entered_for_life;
    record.from_snapshot = ffi.v8_Isolate_IsFromSnapshot(isolate);
    const deferred_teardown = record.deferred_teardown;
    // The queue the "DOM algorithm active" depth is counted on, one load
    // from the isolate (dom_algorithm.zig; refcount design 9, risk 4).
    @import("dom_algorithm.zig").install(isolate, deferred_teardown);
    // [external_memory]: the host's native memory the agent's objects keep
    // alive, reported to V8 at the same safe points (external_memory.zig).
    @import("external_memory.zig").install(isolate, options.external_memory, deferred_teardown);
    // The finalizers of the agent's collected wrappers: V8's first pass
    // owes them to the queue, whose next binding exit into script runs them
    // (finalizer_safe_point.zig) - the safe point inside a task.
    @import("finalizer_safe_point.zig").install(isolate, deferred_teardown);

    // WebIDL (whatwg/webidl#1421): a DOMException has [[ErrorData]], so
    // Error.isError answers true for one - V8 asks the embedder for an API
    // wrapper (Chrome 157 and Firefox 160 pass
    // webidl/ecmascript-binding/es-exceptions/DOMException-is-error.any.js).
    ffi.v8_Isolate_SetNativeErrorInstancePredicate(isolate, &@import("conversions.zig").isDOMExceptionInstance);
    ffi.v8_Isolate_SetExceptionTexts(isolate, &@import("exception_stacks.zig").textsOf);
    // An object of an interface that has no state asks its realm for the instance that stands for all of them.
    @import("stateless_objects.zig").install(isolate);
    // One whose state is numbers becomes an instance's wrapper when something asks for the platform object itself.
    @import("number_objects.zig").install(isolate);

    // The hooks the host supplied, and only those: a hook left null is the
    // host's choice to have no such behaviour.
    if (options.hooks.promiseRejectionTracker != null) {
        // The dispatcher is the process's (initializeEngine).
        ffi.v8_Isolate_SetProtocolPromiseRejectCallback(isolate);
    }
    // A worker's agent - made from no snapshot - may end with nothing to hear.
    if (options.hooks.reportPromiseJobException != null) ffi.v8_Isolate_AddProtocolPromiseJobExceptionListener(isolate, !options.from_snapshot);
    // Every agent's, hook or none: a checkpoint that termination ended
    // marks the host microtasks it discarded (`onMicrotasksCompleted`).
    ffi.v8_Isolate_AddMicrotasksCompletedCallback(isolate, onMicrotasksCompleted, &record.default_queue);
    // [code_generation_checks]: HostEnsureCanCompileStrings (with
    // HostGetCodeForEval) and HostEnsureCanCompileWasmBytes. The strings
    // check reaches the host only from realms made with code generation
    // from strings disallowed (`restrictCodeGenerationFromStrings`).
    // The dispatchers they reach are the process's, set by initializeEngine.
    const strings = options.hooks.ensureCanCompileStrings != null;
    const wasm = options.hooks.ensureCanCompileWasmBytes != null;
    if (strings or wasm) ffi.v8_Isolate_SetProtocolCodeGenerationHooks(isolate, strings, wasm);
    // [module_scripts]: import() and import.meta.
    const load = options.hooks.loadImportedModule != null;
    const meta = options.hooks.importMetaUrl != null;
    const resolve = options.hooks.importMetaResolve != null;
    // [webassembly_streaming]: WebAssembly.compileStreaming and
    // instantiateStreaming, in every realm made from here on - V8 installs
    // them per context only on an isolate with the callback.
    if (options.hooks.compilePotentialWebAssemblyResponse != null) ffi.v8_Isolate_SetProtocolWasmStreaming(isolate);
    // The dispatchers are the process's (initializeEngine); import.meta.resolve
    // is made beside import.meta.url, so only with it.
    if (load or meta) ffi.v8_Isolate_SetProtocolModuleHooks(isolate, load, meta, meta and resolve);

    // What every agent's isolate has before a realm is made in it: the
    // isolate's allocator (the templates it caches), and ShadowRealm support
    // (HostCreateShadowRealmContextCallback, and the agent's own record of
    // its ShadowRealms). destroyAgent undoes them (the teardown steps are
    // isolate_lifecycle's constant table).
    {
        const entered = EnteredIsolate.of(isolate);
        defer entered.leave();
        // The record on the isolate's own storage, for the thread that has
        // it entered (`fastRecordOf`): set with the isolate entered here.
        // Until now every lookup asked the registry, which has it.
        if (isolate_templates.storageFor(isolate)) |storage| {
            invariant.assert(ffi.v8_Isolate_GetCurrent() == isolate, @src());
            storage.agent_record = record;
        }
        // [memory_limit] An agent whose script reaches its memory limit is
        // killed, not the process (memory_limit.zig; GH #418): the record is
        // the callback's data, and endAgent takes the callback off before
        // the record goes. V8 calls it only near the limit: nothing runs
        // until then.
        memory_limit.install(isolate, &record.memory_limit, record, memoryLimitAgentOf, grant);
        isolate_allocator.initIsolateAllocator(isolate, options.allocator, false) catch |err| {
            // One restored from a snapshot may have it already.
            if (err != error.AllocatorAlreadyInitialized) log.warn("the isolate's allocator was not made: {}", .{err});
        };
        // The slots just set are read in place from here on
        // (v8_layout.isolateData, at the offset V8's header names): checked
        // against V8's own read once per agent, in a release build too, so a
        // V8 library that is not its header's ends the process here and not
        // at a wild pointer later.
        inline for (0..4) |slot| {
            if (ffi.v8_layout.isolateData(isolate, slot) != ffi.v8_Isolate_GetData(isolate, slot))
                @panic("an isolate's data slots are not where the V8 header this adapter was compiled with puts them");
        }
        record.shadow_realms = shadow_realm.initializeShadowRealmSupport(isolate, options.allocator) catch |err| blk: {
            log.warn("ShadowRealm support was not installed: {}", .{err});
            break :blk null;
        };
        // An isolate restored from the snapshot takes the snapshot's
        // templates back into its registry, once - the templates its
        // restored contexts were made from, and its only copy of them; every
        // other template is made the first time a realm needs it (Blink:
        // V8ContextSnapshotImpl::InstallInterfaceTemplates; lane tmpl1).
        if (record.from_snapshot and !@import("interface_bindings.zig").takeSnapshotTemplates(isolate))
            log.warn("the snapshot holds no templates for this build to take back: its Window realms make their own", .{});
    }
}

/// The end of an agent that never got its isolate: `endAgent`'s steps that are not V8's.
/// Its realms have no context, and what they and their trees leave is the queue's.
fn endWaitingAgent(record: *AgentRecord) void {
    const allocator = record.allocator;
    if (record.deferred_teardown) |queue| queue.drainAll();
    {
        std.Io.Threaded.mutexLockUncancelable(&agents_lock);
        defer std.Io.Threaded.mutexUnlock(&agents_lock);
        record.ending = true;
    }
    context_manager.queueIsHosts(record);
    if (record.window_realms.count() != 0) log.err("the agent ended with {d} Window realm(s) still alive; the host must destroy them first", .{record.window_realms.count()});
    if (record.teardown_holds.count != 0) log.err("the agent ended inside {d} teardown hold(s); a walk did not release its engine.holdTeardowns", .{record.teardown_holds.count});
    context_manager.endWaitingRealms(&record.realms, record.deferred_teardown);
    record.window_realms.deinit(allocator);
    record.teardown_holds.deinit();
    // The host's last microtasks run, as every agent's do (`endAgent`), and see that it
    // ends: each frees what it carries.
    _ = performOwnCheckpoint(record);
    if (record.deferred_teardown) |queue| {
        queue.drainAll();
        invariant.assert(queue.isEmpty(), @src());
        queue.close();
    }
    while (record.window_agent_queues) |queue| {
        record.window_agent_queues = queue.next;
        queue.state.freeLeft();
        queue.destroy();
    }
    record.default_queue.freeLeft();
    record.microtask_records.end();
    record.tab_regions.end(null);
    {
        std.Io.Threaded.mutexLockUncancelable(&agents_lock);
        defer std.Io.Threaded.mutexUnlock(&agents_lock);
        _ = agents.remove(record.name);
    }
    @import("protocol_worlds.zig").endAgent(null, &record.worlds);
    @import("wrapper_cache.zig").endAgent(null, &record.caches, allocator);
    // (The caches' end wrote to it.)
    if (record.own_deferred_teardown) |queue| {
        queue.deinit();
        allocator.destroy(queue);
    }
    memory_limit.giveBack(record.waiting.?.grant);
    record.waiting.?.node_keeps.deinit(allocator);
    allocator.destroy(record.waiting.?);
    record.interrupts.deinit(allocator);
    allocator.destroy(record);
}

/// The end of an agent, before its isolate is disposed: its hooks are
/// forgotten (no callback reaches the host from here on), what the adapter
/// keeps for the agent is released - its realms (context_manager), templates
/// and allocator among it, isolate_lifecycle's steps - and its garbage
/// collected twice with a checkpoint between. The isolate is left not
/// entered, as disposal requires.
///
/// Every agent's end is the same, and frees what is the agent's and nothing
/// else. The adapter kept its context manager per THREAD, and the thread's
/// host agent - the one made with no isolate entered, as a Browser's page
/// agent is - took it down at its end, with every realm the thread's other
/// agents had made (tests/v8/agent_realms_isolation_test.zig). The realms are
/// the agent's own now (`AgentRecord.realms`), as Blink keeps an isolate's
/// state on its V8PerIsolateData and WebKit on its VM's client data.
///
/// The agent's C++ heap (cppgc: every agent has one, made with its isolate -
/// v8_wrapper.cpp IsolateData::cpp_heap) ends last, with the isolate: V8
/// detaches and terminates it inside Isolate::Dispose, and the isolate's
/// record frees it after (worker_realm.destroyAgent). Nothing is allocated on
/// it yet, so nothing of the agent's state below depends on it (the wrapper
/// redesign, tmp/redesign/wrapper-redesign-design.md 4.9).
pub fn endAgent(agent: *Agent) void {
    const isolate = waiting_agent.existingIsolate(agent) orelse return endWaitingAgent(waiting_agent.recordNamed(agent).?);
    // The record whether or not the end began before this (`forgetAgent`,
    // which this repeats as a no-op): what it holds ends here either way
    // (`endingRecordOf`; GH #526).
    const record = endingRecordOf(isolate);
    // Its streaming parses first, while the isolate is whole: each ends and
    // is waited for - a bounded wait, a collection between its slices, as a
    // parse may wait for this thread to collect - and none of V8's side
    // outlives the isolate (protocol_script_stream.zig; [ruling orb1-18]).
    if (record) |r| if (r.script_streams.count != 0) {
        const entered_for_streams = EnteredIsolate.of(isolate);
        defer entered_for_streams.leave();
        _ = r.script_streams.endAll(isolate);
    };
    if (record) |r| r.engine_task_sink = null;
    ffi.v8_Isolate_CloseForegroundTasks(isolate);
    const allocator = if (record) |r| r.allocator else allocatorOf(isolate);
    const shadow_realms = if (record) |r| r.shadow_realms else null;
    const pattern_matcher = if (record) |r| r.pattern_matcher else null;
    const deferred_teardown = if (record) |r| r.deferred_teardown else null;
    const own_deferred_teardown = if (record) |r| r.own_deferred_teardown else null;
    const observable_arrays = if (record) |r| r.observable_arrays else null;
    const repl = if (record) |r| r.repl else null;
    const inspector = if (record) |r| r.inspector else null;
    // The compilations the host never ended: V8's side of each holds a
    // WasmStreaming, which must not outlive the isolate, and its record is
    // the agent's. Ended before the record goes with forgetAgent.
    if (record) |r| r.webassembly_compilations.endAll();
    // [repl_mode] The console session ends in two steps, in this order:
    // 1. Now, while the host is still reached: every evaluation still
    //    waiting is dropped (its host's `dropped` frees its data), and the
    //    inspector forgets every context it still knows, while the contexts
    //    exist - so no inspector weak callback is left for the collections
    //    below to start and the closed task runner never to finish.
    // 2. Last, after the final microtask checkpoints and before the isolate
    //    is disposed (`destroy`, below): the inspector is deleted. Not
    //    sooner: a promise job of the inspector's still queued would run in
    //    those checkpoints and find no inspector (13.1 injected-script.cc,
    //    thenCallback reads v8::debug::GetInspector). Answers that arrive in
    //    between find no evaluation and are released.
    if (repl) |session| session.end();
    // And the agent's inspector, the same step: its host sessions
    // disconnected, every context it knows forgotten while it exists.
    if (inspector) |i| i.end();
    // Its traced holds (engine.TracedHold: listeners' callbacks, handlers'
    // functions, observers' callbacks) end LAST, with the isolate itself:
    // v8_Isolate_Dispose resets every hold's reference while the isolate
    // lives and cuts the agent's hold slab from it (v8_wrapper.cpp
    // endHoldSlab), so an owner torn down after this - a realm's end below,
    // a node the host still counts - releases a hold that reads empty and
    // makes no V8 call. Nothing here releases holds: their owners do.
    // Its node wrappers end, every one's reference let go (engine.
    // releaseNodeWrappers, idempotent: a host that called it before its last
    // drain left nothing here) - before the agent is forgotten, while the
    // counts still find its queue (the wrapper redesign's P2, design 4.9
    // step 2).
    //
    // Then the queue's last drain, still before the agent is forgotten:
    // Browser.deinit's order (releaseNodeWrappers, the last drain, then
    // destroyAgent), kept here for a host that ended its agent without it
    // (docs/lessons/testing-close-a-test-agent-in-the-browsers-end-order.md).
    // A teardown in that drain can leave more garbage - a shadow tree whose
    // host it freed, a Document whose slice waited for a detached tree of it
    // (dom.refcount: a document goes after every tree that names it) - which
    // the counts queue again and the same drain frees (drainAll takes what a
    // teardown queues meanwhile). Once the agent is forgotten a host's queue
    // is not answered (`deferredTeardownOf`), and what such a teardown
    // queued then was lost: measured (lane docfree1, ruling docfree1-2) - a
    // Document whose last detached tree went in that drain found no queue
    // to go back to and was never freed. The drain after `forgetAgent`
    // below finds the queue empty, as it asserts.
    {
        const entered_for_wrappers = EnteredIsolate.of(isolate);
        defer entered_for_wrappers.leave();
        // (First the realms that were given up below its last script.)
        protocol_realms.endOwed(isolate);
        @import("node_wrappers.zig").releaseNodeWrappers(isolate);
        if (deferred_teardown) |queue| queue.drainAll();
    }
    forgetAgent(agent);
    const entered = EnteredIsolate.of(isolate);
    defer entered.leave();
    // Its ObservableArray states: their proxies' weak handles disarmed
    // before the collections below.
    if (observable_arrays) |registry| registry.destroy();
    // Its utility context and compiled patterns: handles of this isolate,
    // released before it is disposed.
    ffi.v8_PatternMatcher_Delete(pattern_matcher);
    // The deferred teardown queue: each realm's end drained its own (they end
    // before their agent), and what the counts queued after - a holder a
    // realm's coordinated teardown released (refcount step 7) - goes now, so
    // it is empty. It closes after the agent's remaining realms end (below).
    if (deferred_teardown) |queue| {
        queue.drainAll();
        invariant.assert(queue.isEmpty(), @src());
        // No binding entry counts on it from here on.
        @import("dom_algorithm.zig").install(entered.isolate, null);
    }
    // Nor does a collection owe it finalizers: what the collections below
    // find dead runs when each returns (finalizer_safe_point.zig).
    @import("finalizer_safe_point.zig").uninstall(entered.isolate, deferred_teardown);
    // [external_memory]: V8's count goes back to where it was before the
    // agent reported, and the host's figure is no longer the agent's -
    // before the storage it lives on goes with the templates (cleanupAll).
    @import("external_memory.zig").uninstall(entered.isolate);
    // This agent's ShadowRealms, whichever kind of agent it is: they were
    // every agent's once, cleared by whichever host agent ended first.
    if (shadow_realms) |data| shadow_realm.deinitializeShadowRealmSupport(data);
    // Its realms - every one still on its record torn down, the retired
    // ones freed - while the record is still found for them (`realmsOf`),
    // then its templates and its allocator. Then the record goes.
    isolate_lifecycle.cleanupAll(isolate, allocator);
    // The realms' ends drained what they left garbage (context_manager.
    // endRealms): the queue is empty, and closed from here on - what the
    // collections below find is torn down as each returns, as before.
    if (deferred_teardown) |queue| {
        queue.drainAll();
        invariant.assert(queue.isEmpty(), @src());
        queue.close();
    }
    // The host microtasks still queued - every queue's, the window agents' too
    // - outlive `record`, which `removeAgent` frees: the final checkpoints
    // below run them, or they are freed after. The default queue's state is
    // the record's own, so its microtasks move to one of this call's; the
    // window agents' queues come off the record too, for the final checkpoints
    // and then their end. The record's pools of records go now.
    var default_left: MicrotaskQueueState = .{};
    const window_agent_queues: ?*WindowAgentQueue = if (record) |r| blk: {
        const head = r.window_agent_queues;
        r.window_agent_queues = null;
        // The records in use stay: each goes when its microtask has run or is
        // freed.
        r.microtask_records.end();
        while (r.free_reactions) |cached| {
            r.free_reactions = cached.next_free;
            cached.allocator.destroy(cached);
        }
        r.free_reactions_count = 0;
        while (r.free_promise_handles) |cached| {
            r.free_promise_handles = cached.next;
            cached.allocator.destroy(cached);
        }
        r.free_promise_handles_count = 0;
        // Its realms have ended. What a capability's owner releases later is
        // in no list: the record goes below.
        while (r.strong_capabilities) |handle| letStrongGo(handle);
        default_left.takeLeft(&r.default_queue);
        var window_agent = head;
        while (window_agent) |queue| : (window_agent = queue.next) queue.state.takeLeft(&queue.state);
        break :blk head;
    } else null;
    // [memory_limit] The near-heap-limit callback off, before its data - the
    // record - goes; a killed agent's limit stays raised for the collections
    // below. And a killed agent's queues are dropped, not run: with the
    // termination in force, V8 deletes them unrun (MicrotaskQueue::
    // RunMicrotasks), so the runaway chain is not restarted here, and the
    // host microtasks among them are freed below with the rest.
    if (record) |r| {
        if (r.memory_limit.isExceeded()) ffi.v8_Isolate_TerminateExecution(isolate);
        memory_limit.uninstall(isolate, &r.memory_limit, memoryLimitAgentOf);
    }
    removeAgent(isolate);
    // What the agent still owes its embedder, twice, as a microtask may arm
    // another: its last finalizers - the heap collected for them only while
    // one is armed (v8_Isolate_RunLastFinalizers; GitHub #823) - and its last
    // microtasks.
    for (0..2) |_| {
        ffi.v8_Isolate_RunLastFinalizers(isolate);
        ffi.v8_Isolate_PerformMicrotaskCheckpoint(isolate);
        // Each window agent's queue, unless a termination is in force (V8
        // would delete it unrun - and does nothing else here).
        var window_agent = window_agent_queues;
        while (window_agent) |queue| : (window_agent = queue.next) {
            if (ffi.v8_Isolate_IsExecutionTerminating(isolate)) break;
            ffi.v8_MicrotaskQueue_PerformCheckpoint(isolate, queue.v8Queue());
        }
    }
    default_left.freeLeft();
    // The window agents' queues go, before the isolate's C++ heap does (a
    // Persistent outliving its heap is not allowed).
    var window_agent = window_agent_queues;
    while (window_agent) |queue| {
        window_agent = queue.next;
        queue.state.freeLeft();
        queue.destroy();
    }
    // [repl_mode] Step 2 of the console session's end (above): the
    // inspector goes, with the isolate still entered and not yet disposed.
    if (repl) |session| session.destroy();
    // Then the agent's inspector itself: every V8 session of it went first.
    if (inspector) |i| i.destroy();
    // The agent's own queue (a host gave none): drained and closed above,
    // freed now - after the last collections, before the isolate is
    // disposed and its C++ heap freed (worker_realm.destroyAgent). What
    // those collections queued, if anything, goes first.
    if (own_deferred_teardown) |queue| {
        queue.drainAll();
        queue.deinit();
        allocator.destroy(queue);
    }
}

// ============================================================================
// Microtask checkpoints and memory
// ============================================================================

/// `agent` - its isolate - entered for the scope of a call, if it was not the
/// current one: V8 runs microtasks and collections only in the entered
/// isolate.
const isolate_templates = @import("isolate_templates.zig");
const waiting_agent = @import("waiting_agent.zig");
const memory_limit = @import("memory_limit.zig");
const cage_budget = @import("cage_budget.zig");

pub const EnteredIsolate = struct {
    isolate: *ffi.Isolate,
    entered: bool,

    pub fn of(isolate: *ffi.Isolate) EnteredIsolate {
        const entered = ffi.v8_Isolate_GetCurrent() != isolate;
        if (entered) ffi.v8_Isolate_Enter(isolate);
        return .{ .isolate = isolate, .entered = entered };
    }

    /// The isolate of `agent`, which gets one here if it waited. Null where it
    /// gets none (waiting_agent.isolateOf).
    pub fn ofAgent(agent: *Agent) ?EnteredIsolate {
        return .of(waiting_agent.isolateOf(agent) orelse return null);
    }

    /// The isolate of `agent` if it has one: for what is the host's own work, and
    /// may reach V8 where there is one to reach.
    pub fn ifAny(agent: *Agent) struct {
        entered: ?EnteredIsolate,

        pub fn leave(self: @This()) void {
            if (self.entered) |entered| entered.leave();
        }
    } {
        return .{ .entered = if (waiting_agent.existingIsolate(agent)) |isolate| .of(isolate) else null };
    }

    pub fn leave(self: EnteredIsolate) void {
        if (self.entered) ffi.v8_Isolate_Exit(self.isolate);
    }
};

/// A full collection of `agent`'s heap now (engine.requestGarbageCollection's
/// collection), with the agent's isolate entered for it as every other agent
/// operation here enters it: V8 15.7 checks that a collection runs on the
/// thread's current isolate (MainAllocator::identity, "Check failed: isolate_
/// == isolate" in Heap::FreeLinearAllocationAreas), which a worker agent made
/// on a thread whose current isolate is another, or none, is not - 13.1 did
/// not check.
pub fn collectGarbageNow(agent: *Agent) void {
    const entered = EnteredIsolate.of(waiting_agent.existingIsolate(agent) orelse return);
    defer entered.leave();
    ffi.v8_Isolate_RequestGarbageCollection(entered.isolate);
}

/// `collectGarbageNow`'s collection with nothing of what it found dead run:
/// for a collection asked for while a DOM algorithm is on the agent's stack,
/// whose finalizers and trees the agent's queue owes to the outermost
/// binding exit (DeferredTeardown.oweRequestedCollection; GitHub #505).
pub fn collectGarbageOwing(agent: *Agent) void {
    const entered = EnteredIsolate.of(waiting_agent.existingIsolate(agent) orelse return);
    defer entered.leave();
    ffi.v8_Isolate_RequestGarbageCollectionOwing(entered.isolate);
}

/// HTML "perform a microtask checkpoint" for the agent's event loop, at its
/// own points (a task's end, the parser's): every microtask queue of the
/// agent - the isolate's default, then each window agent's
/// (`checkpointEveryQueue`) - each microtask in its own context. An agent that
/// waits for its isolate has the host's alone (`performOwnCheckpoint`), and no
/// realm of it is owed an end: it was given up below no script.
pub fn performMicrotaskCheckpoint(agent: *Agent) void {
    const entered = EnteredIsolate.of(waiting_agent.existingIsolate(agent) orelse performOwnCheckpoint(waiting_agent.recordNamed(agent).?) orelse return);
    defer entered.leave();
    // The checkpoint is a native frame of its own (engine.enterNativeFrame):
    // what a host microtask's native steps hand to script keeps its wrapper
    // until the checkpoint is over, whichever host path performed it (lane
    // wedge1, GitHub #604). Inside a task's frame it nests there.
    const dom_algorithm = @import("dom_algorithm.zig");
    const frame_mark = dom_algorithm.enterNative(agent);
    defer dom_algorithm.leaveNative(agent, frame_mark);
    checkpointEveryQueue(entered.isolate);
    // A safe point after every task (the host's checkpoint after it): V8 is
    // told how the agent's DOM memory moved - not inside a DOM algorithm,
    // whose own binding exit tells it (external_memory.zig).
    const in_algorithm = if (deferredTeardownOf(entered.isolate)) |queue| queue.inAlgorithm() else false;
    if (in_algorithm) return;
    @import("external_memory.zig").reportIfMovedOn(entered.isolate);
    if (callbackRecordOf(entered.isolate)) |record| if (record.realms_owe) protocol_realms.endOwed(entered.isolate);
}

/// "Perform a microtask checkpoint" for an agent that waits for its isolate: the steps
/// that the host has queued - an image's update, a list of what an observer hears - which
/// are the only microtasks there are where no script has run, in the order that V8 runs
/// them in: each queue to its end, the default first. One of them may ask for the isolate;
/// what waits behind it is V8's then (`makeIsolateOf`), and the isolate comes back, for
/// the rest of the checkpoint. Null: it is over.
fn performOwnCheckpoint(record: *AgentRecord) ?*ffi.Isolate {
    if (record.own_checkpoint) return null;
    if (record.memory_limit.isExceeded()) {
        noteCutShort(record);
        return null;
    }
    {
        record.own_checkpoint = true;
        defer record.own_checkpoint = false;
        var state: ?*MicrotaskQueueState = &record.default_queue;
        var window_agent: ?*WindowAgentQueue = null;
        while (state) |queue| {
            while (record.isolate == null) {
                const link = queue.waiting.first orelse break;
                runQueued(QueuedMicrotask.of(link));
            }
            if (record.isolate) |isolate| return isolate;
            window_agent = if (window_agent) |one| one.next else record.window_agent_queues;
            state = if (window_agent) |one| &one.state else null;
        }
    }
    // The window agents whose last realm has ended meanwhile (`releaseWindowAgentQueue`).
    var next = record.window_agent_queues;
    while (next) |queue| {
        next = queue.next;
        if (queue.realms == 0) forgetWindowAgentQueue(record, queue);
    }
    if (!record.ending) if (record.hooks.afterMicrotaskCheckpoint) |after| after(record.host, record.name);
    return null;
}

/// 24 records to a block: under 4 KB, one block of which an agent that queues
/// microtasks one at a time keeps.
const MicrotaskRecords = @import("record_pool.zig").RecordPool(QueuedMicrotask, 24);
const free_reactions_cap: u8 = 32;
const free_promise_handles_cap: u8 = 32;

/// Acquire a `.objects`-allocated `Reaction` from the agent's L1-hot freelist
/// (or allocate one from the agent's allocator on miss).
pub inline fn acquireReaction(isolate: *ffi.Isolate) error{OutOfMemory}!*@import("protocol_promises.zig").Reaction {
    const Reaction = @import("protocol_promises.zig").Reaction;
    if (fastRecordOf(isolate)) |r| {
        if (r.free_reactions) |cached| {
            r.free_reactions = cached.next_free;
            r.free_reactions_count -= 1;
            cached.next_free = null;
            return cached;
        }
        const made = r.allocator.create(Reaction) catch return error.OutOfMemory;
        made.allocator = r.allocator;
        return made;
    }
    const alloc = allocatorOf(isolate);
    const made = alloc.create(Reaction) catch return error.OutOfMemory;
    made.allocator = alloc;
    return made;
}

/// Return a finished `Reaction` to the agent's L1-hot `.objects` freelist when
/// running on its active isolate thread; otherwise destroy it directly.
pub inline fn releaseReaction(reaction: *@import("protocol_promises.zig").Reaction) void {
    if (fastRecordOf(reaction.isolate)) |r| {
        if (r.free_reactions_count < free_reactions_cap) {
            reaction.data = null;
            reaction.holder = null;
            reaction.next_free = r.free_reactions;
            r.free_reactions = reaction;
            r.free_reactions_count += 1;
            return;
        }
    }
    reaction.allocator.destroy(reaction);
}

/// Acquire a `.objects`-allocated `V8PromiseHandle` from the agent's L1-hot
/// freelist (or allocate one from the agent's allocator on miss).
pub inline fn acquirePromiseHandle(isolate: *ffi.Isolate, fallback: std.mem.Allocator) error{OutOfMemory}!*@import("engine.zig").V8PromiseHandle {
    const V8PromiseHandle = @import("engine.zig").V8PromiseHandle;
    if (fastRecordOf(isolate)) |r| {
        if (r.free_promise_handles) |cached| {
            r.free_promise_handles = cached.next;
            r.free_promise_handles_count -= 1;
            cached.next = null;
            return cached;
        }
        const made = r.allocator.create(V8PromiseHandle) catch return error.OutOfMemory;
        made.allocator = r.allocator;
        return made;
    }
    const made = fallback.create(V8PromiseHandle) catch return error.OutOfMemory;
    made.allocator = fallback;
    return made;
}

/// Return a disposed `V8PromiseHandle` to the agent's L1-hot `.objects`
/// freelist when running on its active isolate thread; otherwise destroy it.
pub inline fn releasePromiseHandle(handle: *@import("engine.zig").V8PromiseHandle) void {
    if (fastRecordOf(handle.isolate)) |r| {
        if (r.free_promise_handles_count < free_promise_handles_cap) {
            handle.next = r.free_promise_handles;
            r.free_promise_handles = handle;
            r.free_promise_handles_count += 1;
            return;
        }
    }
    handle.allocator.destroy(handle);
}

/// `handle`'s promise is held by a Global from here: its realm's detach finds
/// it (`weakenHandlesOf`). By a tag, as a callback's, where the agent's record
/// is not at hand: an isolate createAgent did not make, an agent that ends.
pub fn holdStrongly(handle: *@import("engine.zig").V8PromiseHandle) void {
    if (handle.realm_key == 0) return;
    const r = fastRecordOf(handle.isolate) orelse return ffi.v8_Global_TagRealm(@ptrCast(handle.resolver), handle.realm_key);
    handle.next = r.strong_capabilities;
    if (r.strong_capabilities) |first| first.linked_at = &handle.next;
    handle.linked_at = &r.strong_capabilities;
    r.strong_capabilities = handle;
}

/// The Global goes, or is weak now. (A tag goes with the Global.)
pub fn letStrongGo(handle: *@import("engine.zig").V8PromiseHandle) void {
    const at = handle.linked_at orelse return;
    at.* = handle.next;
    if (handle.next) |next| next.linked_at = at;
    handle.linked_at = null;
    handle.next = null;
}

/// How many capabilities `isolate`'s agent lists. For tests.
pub fn strongCapabilities(isolate: *ffi.Isolate) usize {
    const r = fastRecordOf(isolate) orelse return 0;
    var count: usize = 0;
    var next = r.strong_capabilities;
    while (next) |handle| : (next = handle.next) count += 1;
    return count;
}

/// The realm of `realm_key` is detached, or ends: what the host holds strongly
/// for it - its promises' capabilities, and the callbacks its objects store -
/// is made weak, each value kept by an edge from `store` instead, the realm's
/// retained store (an array in its private `retained_key`). A capability whose
/// realm the collector then takes reads empty. On the agent's thread, with
/// `isolate` entered.
///
/// `awaited`: what becomes of a capability that the host is about to settle and
/// that somebody waits for (engine.promiseAnswerComes). A detached realm's
/// stays strong, and with it the realm, until the answer is given and the
/// capability released: the page that awaits it is reached from the promise
/// alone. An ended realm's goes weak as all others.
pub fn weakenHandlesOf(isolate: *ffi.Isolate, store: *ffi.Value, realm_key: usize, retained_key: []const u8, awaited: enum { stay, go }) void {
    const key_length: c_int = @intCast(retained_key.len);
    _ = ffi.v8_Object_WeakenTaggedHandles(store, realm_key, retained_key.ptr, key_length);
    const r = fastRecordOf(isolate) orelse endingRecordOf(isolate) orelse return;
    // Taken out first, into a list of this call's own that a release goes on
    // working on: drawing the edges allocates in V8's heap.
    var own: ?*@import("engine.zig").V8PromiseHandle = null;
    var next = r.strong_capabilities;
    while (next) |handle| {
        next = handle.next;
        if (handle.realm_key != realm_key) continue;
        if (awaited == .stay and handle.answer_comes and ffi.v8_Promise_HasHandler(@ptrCast(handle.promise))) continue;
        letStrongGo(handle);
        handle.next = own;
        if (own) |first| first.linked_at = &handle.next;
        handle.linked_at = &own;
        own = handle;
    }
    while (own != null) {
        var batch: [32]*ffi.Value = undefined;
        var count: usize = 0;
        while (own) |handle| {
            if (count == batch.len) break;
            letStrongGo(handle);
            batch[count] = @ptrCast(handle.resolver);
            count += 1;
        }
        ffi.v8_Object_KeepWeakly(store, &batch, @intCast(count), retained_key.ptr, key_length);
    }
}

/// A host microtask's steps and their data, until it runs (or `endAgent` frees
/// what its last checkpoints left).
///
/// A REALM microtask (engine.queueRealmMicrotask; GitHub #658) also carries
/// its realm, the host's PromiseReactionSteps and a node on the realm's
/// finalizer list, whose drain at the realm's end runs `dropped` - exactly
/// one of `fulfilled` and `dropped` runs (`enqueueRealmMicrotask`).
///
/// A FUNCTION microtask (engine.queueFunctionMicrotask; GitHub #657, #665) is
/// a realm microtask with no host steps: it carries the function, and `call`
/// calls it (`enqueueFunctionMicrotask`).
const QueuedMicrotask = struct {
    /// Whose memory it is by itself, for an isolate createAgent did not make;
    /// null for a record of the agent's pool (`AgentRecord.microtask_records`).
    alone_in: ?std.mem.Allocator = null,
    steps: engine.RealmSteps = disarmedSteps,
    data: ?*anyopaque = null,
    owner: ?*AgentRecord = null,
    /// The queue it was queued in. Null for an isolate createAgent did not
    /// make, which has no list of them: V8 alone holds the record.
    queue: ?*MicrotaskQueueState = null,
    /// Its place in that queue's `waiting`, or `discarded`.
    link: std.DoublyLinkedList.Node = .{},
    /// The first of a run: V8 holds a microtask whose data is this record
    /// (`MicrotaskQueueState`).
    starts_run: bool = false,
    /// In `discarded`, and no microtask of V8's runs it. Cleared when it is
    /// queued again.
    discarded: bool = false,
    /// A realm microtask's steps, until one of them runs; null for an
    /// agent's microtask and once a realm microtask ended.
    realm_steps: ?*const engine.PromiseReactionSteps = null,
    /// The realm a realm microtask runs in.
    realm: ?Context = null,
    /// A function microtask's function; empty for the other kinds, and once
    /// it was taken out to be called or let go.
    function: ffi.GlobalSlot = .{},
    /// What runs a function microtask (`FunctionRun`), the record in hand;
    /// null for the other kinds and once it ended.
    call: ?*const fn (queued: *QueuedMicrotask) void = null,
    /// A realm microtask's place on its realm's finalizer list.
    node: realm_finalizers.Node = .{ .drop = droppedByRealm },

    /// A realm's - host steps' or a function's - and not the agent's own.
    fn isRealms(self: *const QueuedMicrotask) bool {
        return self.realm_steps != null or self.call != null;
    }

    fn of(link: *std.DoublyLinkedList.Node) *QueuedMicrotask {
        return @alignCast(@fieldParentPtr("link", link));
    }

    /// Back to the pool it came from, or freed. Nothing of it is read after.
    fn free(self: *QueuedMicrotask) void {
        if (self.alone_in) |allocator| allocator.destroy(self) else MicrotaskRecords.give(self);
    }
};

/// One of an agent's microtask queues - the isolate's default, or a window
/// agent's - and the host microtasks (`QueuedMicrotask`) queued in it. The
/// agent's thread only.
///
/// V8 holds one microtask for a RUN of them (lane evt657 round 6, GitHub
/// #658): those queued one after another, with nothing else queued in V8's
/// queue between two of them. V8 runs it, and it runs them all
/// (`runHostMicrotasks`), so everything in the queue still runs first in,
/// first out: a promise job queued after a run began ends it, and the next
/// host microtask begins another. What V8's queue makes and does for each of
/// its microtasks - a CallbackTask and two Foreigns, an entry from its
/// builtin - is a fifth of queueMicrotask()'s instructions.
///
/// Whether anything was queued between is read from V8's own two counts, how
/// many microtasks wait in the queue and how many it has finished
/// (v8_wrapper.cpp `microtasksEntered`): nothing tells the host of a promise
/// job.
///
/// The engines: WebKit keeps every microtask in one C++ deque that both the
/// engine and the page's queueMicrotask() append to (JSC::MicrotaskQueue,
/// WebCore::MicrotaskQueue), and Gecko puts the browser's runnables into
/// SpiderMonkey's job queue: neither has a border to cross. Blink pays V8's
/// price for each (blink::scheduler::EventLoop::EnqueueMicrotask), and so
/// did this adapter. Taking neighbours from a queue as one is Milman et al.,
/// "BQ: A Lock-Free Queue with Batching" (SPAA 2018).
pub const MicrotaskQueueState = struct {
    /// The window agent's V8 queue; null for the isolate's default, which is
    /// reached through the Isolate's own API.
    queue: ?*ffi.MicrotaskQueue = null,
    /// The agent's record; set as the record is made.
    record: ?*AgentRecord = null,
    /// The host microtasks no checkpoint has run yet, in the order they were
    /// queued. V8 holds one for each that `starts_run`, in the same order; it
    /// runs that one and the ones after it, up to the next that does.
    waiting: std.DoublyLinkedList = .{},
    /// The ones a checkpoint that execution termination ended left unrun:
    /// V8 deleted its microtasks with it (`onMicrotasksCompleted`). An
    /// interrupt's abort queues them again (`requeueDiscardedMicrotasks`);
    /// after any other they stay here until their realm's end or the agent's.
    discarded: std.DoublyLinkedList = .{},
    /// The last run, and whether the next host microtask can join it.
    run: ffi.HostMicrotaskRun = .{},

    /// `queued` after everything that is in the queue.
    fn add(self: *MicrotaskQueueState, isolate: *ffi.Isolate, queued: *QueuedMicrotask) void {
        self.list(queued, ffi.v8_MicrotaskQueue_EnqueueHost(isolate, self.queue, &self.run, &runHostMicrotasks, queued));
    }

    /// `queued`, which V8 has just been told of, as the last that waits.
    fn list(self: *MicrotaskQueueState, queued: *QueuedMicrotask, told: ffi.HostMicrotaskQueued) void {
        queued.queue = self;
        queued.starts_run = told == .started;
        self.waiting.append(&queued.link);
        if (comptime builtin.mode == .debug) if (self.record) |record| {
            record.read_path_counts.host_microtasks += 1;
            if (queued.starts_run) record.read_path_counts.host_microtask_runs += 1;
        };
    }

    /// The agent waited for its isolate and has it: V8 has what waits in this queue
    /// from here on, in its order (`performOwnCheckpoint` ran what came before).
    fn handOver(self: *MicrotaskQueueState, isolate: *ffi.Isolate) void {
        var own = self.waiting;
        self.waiting = .{};
        while (own.popFirst()) |link| self.add(isolate, QueuedMicrotask.of(link));
    }

    /// The next of the run V8 is running, whose earlier ones have run; null
    /// when none is left. Never held over a microtask's steps, which may
    /// queue more of it or end the realm of one.
    fn nextOfRun(self: *const MicrotaskQueueState) ?*QueuedMicrotask {
        const queued = QueuedMicrotask.of(self.waiting.first orelse return null);
        return if (queued.starts_run) null else queued;
    }

    /// A host microtask of this queue is over: a safe point of the agent's, as
    /// a binding's return into the promise job is that the same checkpoint may
    /// run next (DeferredTeardown.returnToScript). No native frame holds what
    /// the microtask made: its own are gone, and those below the checkpoint
    /// were there before it. Host microtasks that follow one another - an
    /// observer's records, functions that queue each other - have no promise
    /// job between them, and what each dropped waited for the last of them
    /// (GitHub #874).
    inline fn microtaskOver(self: *const MicrotaskQueueState) void {
        const record = self.record orelse return;
        if (record.deferred_teardown) |teardown| teardown.returnToScript();
    }

    /// `queued` out of the list it is in.
    fn remove(self: *MicrotaskQueueState, queued: *QueuedMicrotask) void {
        (if (queued.discarded) &self.discarded else &self.waiting).remove(&queued.link);
    }

    /// Whether any host microtask is still kept, waiting or discarded.
    fn holdsAny(self: *const MicrotaskQueueState) bool {
        return self.waiting.first != null or self.discarded.first != null;
    }

    /// V8 deleted its microtasks unrun: every one that waits is discarded.
    fn discardWaiting(self: *MicrotaskQueueState) void {
        var it = self.waiting.first;
        while (it) |link| : (it = link.next) {
            const queued = QueuedMicrotask.of(link);
            queued.discarded = true;
            queued.starts_run = false;
            // A function never runs now: it goes at once, its record with
            // the realm's others.
            queued.function.reset();
        }
        self.discarded.concatByMoving(&self.waiting);
    }

    /// The microtasks of `from` - this one's own, for a window agent's - on
    /// from the end of the agent's record (`endAgent`), which none of them
    /// names any more.
    fn takeLeft(self: *MicrotaskQueueState, from: *MicrotaskQueueState) void {
        const left = .{ from.waiting, from.discarded };
        from.waiting = .{};
        from.discarded = .{};
        self.record = null;
        self.waiting, self.discarded = left;
        for ([_]std.DoublyLinkedList{ self.waiting, self.discarded }) |kept| {
            var it = kept.first;
            while (it) |link| : (it = link.next) {
                const queued = QueuedMicrotask.of(link);
                queued.owner = null;
                queued.queue = self;
            }
        }
    }

    /// What the agent's last checkpoints did not run.
    fn freeLeft(self: *MicrotaskQueueState) void {
        self.discarded.concatByMoving(&self.waiting);
        while (self.discarded.popFirst()) |link| {
            const queued = QueuedMicrotask.of(link);
            // A realm microtask still armed: its realm ends before its agent,
            // so none should be; one that is ends here, once.
            if (queued.call != null) {
                queued.node.unlink();
                dropFunction(queued);
            }
            if (queued.realm_steps) |host| {
                queued.node.unlink();
                if (host.dropped) |dropped| dropped(queued.data);
            }
            queued.free();
        }
    }

    fn addCompletedCallback(self: *MicrotaskQueueState, isolate: *ffi.Isolate, callback: *const fn (*ffi.Isolate, ?*anyopaque) callconv(.c) void) void {
        if (self.queue) |queue| {
            ffi.v8_MicrotaskQueue_AddMicrotasksCompletedCallback(queue, callback, self);
        } else {
            ffi.v8_Isolate_AddMicrotasksCompletedCallback(isolate, callback, self);
        }
    }

    fn removeCompletedCallback(self: *MicrotaskQueueState, isolate: *ffi.Isolate, callback: *const fn (*ffi.Isolate, ?*anyopaque) callconv(.c) void) void {
        if (self.queue) |queue| {
            ffi.v8_MicrotaskQueue_RemoveMicrotasksCompletedCallback(queue, callback, self);
        } else {
            ffi.v8_Isolate_RemoveMicrotasksCompletedCallback(isolate, callback, self);
        }
    }
};

/// [window_agent_microtask_queues] A similar-origin window agent's microtask
/// queue (lane mtq1, GH #162). HTML gives each window agent an event loop,
/// and each event loop one microtask queue; a Browser runs every window
/// agent's realms in this one agent. Blink makes one v8::MicrotaskQueue per
/// WindowAgent and every context of the agent's windows with it
/// (window_agent.cc; local_window_proxy.cc LocalWindowProxy::CreateContext,
/// Chromium 157.0.8103.51, BSD-3: the design). So a checkpoint a termination
/// ends deletes only its own window agent's queue (V8 15.7
/// MicrotaskQueue::RunMicrotasks deletes the RUNNING queue's ring), and the
/// other window agents' jobs run after.
///
/// Made by the first Window realm with its key
/// (WindowRealmOptions.agent_cluster; `acquireWindowAgentQueue`), counted by
/// every Window realm made with it - a frame or popup made with 0 takes its
/// parent's or creator's - and given back at each one's end
/// (`releaseWindowAgentQueue`). With no realm left it stays listed until a
/// checkpoint of the agent has run it empty (`releaseEndedWindowAgents`),
/// as the one shared queue ran an ended realm's queued jobs before, and is
/// let go then; V8 keeps the queue itself for as long as an attached context
/// holds it (cppgc; v8_wrapper.cpp WindowAgentQueueHolder), so a context
/// that outlives the record never reaches a freed one. The agent's end lets
/// every one go, after its last checkpoints and before the isolate is
/// disposed.
pub const WindowAgentQueue = struct {
    state: MicrotaskQueueState,
    /// The adapter's hold of the V8 queue. Null, and the queue with it, while the
    /// agent waits for its isolate (`start`).
    holder: ?*ffi.WindowAgentQueueHolder = null,
    /// WindowRealmOptions.agent_cluster: the window agent's key.
    key: u64,
    /// The Window realms made with it that have not ended.
    realms: u32 = 0,
    allocator: std.mem.Allocator,
    next: ?*WindowAgentQueue = null,

    pub fn v8Queue(self: *const WindowAgentQueue) *ffi.MicrotaskQueue {
        return self.state.queue.?;
    }

    /// V8's queue is made, with `isolate` entered. False when it could not be.
    fn start(self: *WindowAgentQueue, isolate: *ffi.Isolate) bool {
        const holder = ffi.v8_WindowAgentQueue_New(isolate) orelse return false;
        self.state.queue = ffi.v8_WindowAgentQueue_Get(holder) orelse {
            ffi.v8_WindowAgentQueue_Delete(holder);
            return false;
        };
        self.holder = holder;
        // HTML "perform a microtask checkpoint" step 5 and the discard marks, as
        // for the default queue (createAgent).
        self.state.addCompletedCallback(isolate, onMicrotasksCompleted);
        return true;
    }

    /// The hold goes, and the record with it.
    fn destroy(self: *WindowAgentQueue) void {
        if (self.holder) |holder| ffi.v8_WindowAgentQueue_Delete(holder);
        self.allocator.destroy(self);
    }
};

/// The window agent whose key is `key`, made on its first use: one more
/// Window realm made with it. Null - the realm takes the default queue - for
/// an isolate createAgent did not make, or when the queue could not be made.
/// On the agent's thread, with its isolate entered. An agent that waits for its
/// isolate has the record alone, and V8's queue with the isolate (`makeIsolateOf`).
pub fn acquireWindowAgentQueue(record: *AgentRecord, key: u64) ?*WindowAgentQueue {
    var last: ?*WindowAgentQueue = null;
    var it = record.window_agent_queues;
    while (it) |queue| : (it = queue.next) {
        if (queue.key == key) {
            queue.realms += 1;
            return queue;
        }
        last = queue;
    }
    const made = record.allocator.create(WindowAgentQueue) catch return null;
    made.* = .{ .state = .{ .record = record }, .key = key, .realms = 1, .allocator = record.allocator };
    if (record.isolate) |isolate| if (!made.start(isolate)) {
        made.destroy();
        return null;
    };
    // In the order made: the event loop's checkpoint runs them so.
    if (last) |tail| tail.next = made else record.window_agent_queues = made;
    return made;
}

/// `queue`, a window agent of `record`'s, goes, and nothing waits in it: its last realm
/// has ended while the agent waits for its isolate, or V8 has none for it as the agent
/// gets that - and its realms, which have no context yet, take the default one.
fn forgetWindowAgentQueue(record: *AgentRecord, queue: *WindowAgentQueue) void {
    var states = record.window_realms.valueIterator();
    while (states.next()) |state| if (state.*.window_agent == queue) {
        state.*.window_agent = null;
    };
    var link: *?*WindowAgentQueue = &record.window_agent_queues;
    while (link.*) |listed| : (link = &listed.next) if (listed == queue) {
        link.* = queue.next;
        return queue.destroy();
    };
}

/// One more Window realm made with `queue` (a frame or popup made with key 0,
/// in its parent's or creator's).
pub fn retainWindowAgentQueue(queue: *WindowAgentQueue) void {
    queue.realms += 1;
}

/// A Window realm made with `queue` ended. With none left, the queue is let
/// go at the agent's next checkpoint that finds it done
/// (`releaseEndedWindowAgents`).
///
/// An agent that waits for its isolate lets it go at once, if nothing is queued there.
pub fn releaseWindowAgentQueue(queue: *WindowAgentQueue) void {
    queue.realms -|= 1;
    if (queue.realms != 0) return;
    const record = queue.state.record orelse return;
    if (record.isolate == null and !record.own_checkpoint and !queue.state.holdsAny()) forgetWindowAgentQueue(record, queue);
}

/// The window agents' queues whose last realm ended and that hold nothing
/// more of the host's, not running: let go. Called by the agent's
/// checkpoint, after it ran them.
fn releaseEndedWindowAgents(isolate: *ffi.Isolate, record: *AgentRecord) void {
    var link: *?*WindowAgentQueue = &record.window_agent_queues;
    while (link.*) |queue| {
        if (queue.realms != 0 or queue.state.holdsAny() or ffi.v8_MicrotaskQueue_IsRunningMicrotasks(queue.v8Queue())) {
            link = &queue.next;
            continue;
        }
        link.* = queue.next;
        queue.state.removeCompletedCallback(isolate, onMicrotasksCompleted);
        queue.destroy();
    }
}

/// The queue whose checkpoint runs now, if one does.
fn runningQueue(isolate: *ffi.Isolate, record: *AgentRecord) ?*MicrotaskQueueState {
    if (ffi.v8_Isolate_IsRunningMicrotasks(isolate)) return &record.default_queue;
    var it = record.window_agent_queues;
    while (it) |queue| : (it = queue.next) {
        if (ffi.v8_MicrotaskQueue_IsRunningMicrotasks(queue.v8Queue())) return &queue.state;
    }
    return null;
}

/// Whether the host may perform a checkpoint now, with window agents' queues:
/// none of the agent's queues runs one, and no adapter suppression scope is
/// open - what V8's own check of the one default queue answered while every
/// realm shared it (SuppressHostMicrotasks in v8_wrapper.cpp). One call into
/// the adapter's C++, which lists the isolate's queues on its record: the
/// gate runs at every checkpoint, twice per task.
fn hostCheckpointAllowed(isolate: *ffi.Isolate) bool {
    return ffi.v8_Isolate_HostCheckpointAllowed(isolate);
}

/// The event loop's "perform a microtask checkpoint": the default queue,
/// then each window agent's in the order they were made - Blink's task end,
/// MainThreadSchedulerImpl::PerformMicrotaskCheckpoint (the isolate's
/// default, then every AgentGroupScheduler's agents). A queue is not run
/// while a termination is in force - V8 would delete it unrun - and waits for
/// the next checkpoint. Then the window agents done with are let go.
fn checkpointEveryQueue(isolate: *ffi.Isolate) void {
    const record = callbackRecordOf(isolate) orelse return ffi.v8_Isolate_PerformMicrotaskCheckpoint(isolate);
    // [memory_limit] A killed agent runs no microtask (memory_limit.zig).
    if (record.memory_limit.isExceeded()) return noteCutShort(record);
    if (record.own_checkpoint) return;
    // No window agent: the default queue alone, as before.
    if (record.window_agent_queues == null) return ffi.v8_Isolate_PerformMicrotaskCheckpoint(isolate);
    if (!hostCheckpointAllowed(isolate)) return;
    // The host's after-checkpoint steps run once, after every queue ran
    // (`AgentRecord.deferring_checkpoint_hook`).
    record.deferring_checkpoint_hook = true;
    record.checkpoint_hook_owed = false;
    defer {
        record.deferring_checkpoint_hook = false;
        if (record.checkpoint_hook_owed) {
            record.checkpoint_hook_owed = false;
            if (record.hooks.afterMicrotaskCheckpoint) |after| after(record.host, record.name);
        }
    }
    ffi.v8_Isolate_PerformMicrotaskCheckpoint(isolate);
    // A microtask may make a realm, whose new window agent is listed last
    // and so run here too; none is let go during the walk.
    var it = record.window_agent_queues;
    while (it) |queue| : (it = queue.next) {
        if (ffi.v8_Isolate_IsExecutionTerminating(isolate)) return;
        ffi.v8_MicrotaskQueue_PerformCheckpoint(isolate, queue.v8Queue());
    }
    if (!ffi.v8_Isolate_IsExecutionTerminating(isolate)) releaseEndedWindowAgents(isolate, record);
}

/// HTML "clean up after running script" step 3's "perform a microtask
/// checkpoint" for the script or callback that ran in `context`: its realm's
/// event loop's - the queue of its window agent alone, as Blink's
/// V8ScriptRunner performs it with a v8::MicrotasksScope on the context's own
/// queue; another window agent's jobs wait for that agent's own checkpoint,
/// the event loop's at the end of the task. The isolate's default queue for
/// a realm made with none (`context` null too: the caller knows no context).
pub fn cleanUpCheckpoint(isolate: *ffi.Isolate, context: ?*ffi.Context) void {
    const record = callbackRecordOf(isolate) orelse return ffi.v8_Isolate_PerformMicrotaskCheckpoint(isolate);
    // [memory_limit] A killed agent runs no microtask (memory_limit.zig).
    if (record.memory_limit.isExceeded()) return noteCutShort(record);
    if (record.own_checkpoint) return;
    if (record.window_agent_queues == null) return ffi.v8_Isolate_PerformMicrotaskCheckpoint(isolate);
    if (!hostCheckpointAllowed(isolate)) return;
    // A detached context's queue is cleared (Context::DetachGlobal): its
    // window agent's jobs wait for the event loop's checkpoint.
    const queue = if (context) |c| ffi.v8_Context_GetMicrotaskQueue(c) else null;
    if (queue) |q| ffi.v8_MicrotaskQueue_PerformCheckpoint(isolate, q) else ffi.v8_Isolate_PerformMicrotaskCheckpoint(isolate);
}

/// Whether a checkpoint of any of `agent`'s queues runs now: the default
/// queue's, or one the isolate's record lists (v8_wrapper.cpp).
pub fn inMicrotaskCheckpoint(isolate: *ffi.Isolate) bool {
    return ffi.v8_Isolate_AnyMicrotaskQueueRunning(isolate);
}

/// V8 runs one of its microtasks that the host's are the work of: the run
/// that begins with the record `raw` (`MicrotaskQueueState`). The first runs
/// here, as V8's own microtask; for the others the adapter does what V8 does
/// between two of its own (v8_wrapper.cpp v8_Isolate_RunHostMicrotasks).
fn runHostMicrotasks(raw: ?*anyopaque) callconv(.c) void {
    const first: *QueuedMicrotask = @ptrCast(@alignCast(raw orelse return));
    const queue = first.queue orelse return runQueued(first);
    // V8 runs its microtasks in the order the list has them.
    invariant.assert(queue.waiting.first == &first.link, @src());
    runQueued(first);
    queue.microtaskOver();
    if (queue.nextOfRun() != null) ffi.v8_Isolate_RunHostMicrotasks(&runNextOfRun, queue);
}

/// The next host microtask of the run of `raw`, a MicrotaskQueueState:
/// whether another is left after it.
fn runNextOfRun(raw: ?*anyopaque) callconv(.c) bool {
    const queue: *MicrotaskQueueState = @ptrCast(@alignCast(raw orelse return false));
    runQueued(queue.nextOfRun() orelse return false);
    queue.microtaskOver();
    return queue.nextOfRun() != null;
}

/// One host microtask: off its queue's list, and its steps.
fn runQueued(queued: *QueuedMicrotask) void {
    if (queued.queue) |queue| queue.remove(queued);
    if (queued.call) |call| return call(queued);
    const steps = queued.steps;
    const data = queued.data;
    const realm_steps = queued.realm_steps;
    const realm = queued.realm;
    // A realm microtask leaves its realm's list before its steps run: they
    // may end the realm.
    queued.node.unlink();
    const owner = queued.owner;
    releaseQueued(queued);
    if (realm_steps) |host| return runRealmMicrotask(owner, realm.?, host, data);
    steps(data);
}

/// The record as the next microtask expects to find it, and back to its
/// agent's pool. Nothing of it is read after.
fn releaseQueued(queued: *QueuedMicrotask) void {
    // A function was taken out to be called, or let go (`dropFunction`): a
    // record that goes with one would keep it for good.
    invariant.assert(queued.function.isEmpty(), @src());
    queued.data = null;
    queued.call = null;
    queued.realm_steps = null;
    queued.realm = null;
    queued.queue = null;
    queued.discarded = false;
    queued.free();
}

/// Steps of a realm microtask its realm's end disarmed: V8 still holds the
/// record, the first of a run, and runs this, which does nothing.
fn disarmedSteps(_: ?*anyopaque) void {}

/// A realm microtask's run: `fulfilled(data, undefined)` with its realm
/// entered, between "prepare to run script" and "clean up after running
/// script" as HTML HostEnqueuePromiseJob runs a job - the scope a host
/// reaction's step has had since this was a reaction to a resolved promise
/// (protocol_promises.zig Reaction.settled): the JavaScript execution
/// context stack is not empty while the steps run, so a callback they
/// invoke performs no checkpoint of its own when it returns. V8 runs a
/// CallbackTask with no context entered (builtins-microtask-queue-gen.cc
/// RunSingleMicrotask, `is_callback`). A realm that cannot be entered any
/// more runs the dropped step instead: exactly one end.
fn runRealmMicrotask(owner: ?*AgentRecord, realm: Context, host: *const engine.PromiseReactionSteps, data: ?*anyopaque) void {
    // The job's realm execution context is held by the call's own handle: the
    // steps may end the realm (a stable-state continuation retires its
    // document's), and the realm's handle of its context goes with it.
    // protocol_scripts.prepareToRunJob holds its own for the same reason.
    var run: RealmRun = .{ .owner = owner, .host = host, .data = data };
    if (realm.engineContext()) |engine_ctx| if (@import("realm_entry.zig").agentOf(realm)) |isolate| {
        if (ffi.v8_Context_Run(isolate, @ptrCast(@alignCast(engine_ctx)), RealmRun.steps, &run)) return;
    };
    if (host.dropped) |dropped| dropped(data);
}

const RealmRun = struct {
    owner: ?*AgentRecord,
    host: *const engine.PromiseReactionSteps,
    data: ?*anyopaque,

    fn steps(raw: ?*anyopaque) callconv(.c) void {
        const self: *const RealmRun = @ptrCast(@alignCast(raw.?));
        const prepared: ?*u32 = if (self.owner) |r| prepared: {
            // As every entry into a realm does (realm_entry.enter).
            if (r.stale_document_caches != 0) @import("protocol_realms.zig").refreshStaleDocuments(r);
            break :prepared &r.prepared_scripts;
        } else null;
        if (prepared) |count| count.* += 1;
        defer if (prepared) |count| {
            count.* -|= 1;
        };
        if (self.host.fulfilled) |fulfilled| return fulfilled(self.data, .undefined);
        if (self.host.dropped) |dropped| dropped(self.data);
    }
};

/// The realm's end (its finalizer list's drain; the node already off it):
/// the steps are disarmed and `dropped` runs. A record V8 still holds - the
/// first of a run - stays listed for V8 to run (it runs nothing) or for
/// `endAgent` to free; any other goes now.
fn droppedByRealm(node: *realm_finalizers.Node) void {
    const queued: *QueuedMicrotask = @fieldParentPtr("node", node);
    if (queued.call != null) {
        dropFunction(queued);
        queued.realm = null;
        forgetUnheld(queued);
        return;
    }
    const host = queued.realm_steps orelse return;
    const data = queued.data;
    queued.realm_steps = null;
    queued.realm = null;
    queued.data = null;
    queued.steps = disarmedSteps;
    forgetUnheld(queued);
    if (host.dropped) |dropped| dropped(data);
}

/// A disarmed record off its queue's list and freed, unless V8 holds it.
fn forgetUnheld(queued: *QueuedMicrotask) void {
    if (queued.starts_run) return;
    const queue = queued.queue orelse return;
    queue.remove(queued);
    releaseQueued(queued);
}

/// A realm microtask V8 does not hold (unlinked from its queue's list by the
/// caller) ended without running: off its realm's list, `dropped`, freed.
fn dropRealmRecord(queued: *QueuedMicrotask) void {
    const host = queued.realm_steps;
    const data = queued.data;
    queued.node.unlink();
    dropFunction(queued);
    releaseQueued(queued);
    if (host) |h| if (h.dropped) |dropped| dropped(data);
}

/// engine.queueRealmMicrotask on the native path (GitHub #658): a host
/// microtask in the queue of `realm`'s window agent - the queue of the
/// realm's context, where its promise jobs go, so it runs first in, first
/// out with them - whose record carries the host's steps and sits on the
/// realm's finalizer list. Gecko's shape (nsIGlobalObject::QueueMicrotask:
/// a MicroTaskRunnable on the one FIFO of promise jobs, CycleCollectedJSContext::
/// DispatchToMicroTask), where it was a reaction to an already-resolved
/// promise: a promise, two builtin functions, a derived promise, a reaction
/// record and a weak handle per call. Ends, exactly one of:
/// - run: `runRealmMicrotask`;
/// - the realm's end: `droppedByRealm`;
/// - a terminated checkpoint deleted its job: dropped at the interrupt's
///   abort end (`requeueDiscardedMicrotasks`), else at the realm's end;
/// - the agent's end with it still listed: dropped there (`endAgent`).
/// error.NotSupported: no native path for this realm - no finalizer list (a
/// context the host made by hand) or an isolate createAgent did not make -
/// and the caller takes the promise reaction's. error.OperationFailed: the
/// realm's end began. On an error nothing runs and `data` stays the caller's.
pub fn enqueueRealmMicrotask(realm: Context, steps: *const engine.PromiseReactionSteps, data: ?*anyopaque) Error!void {
    const agent = realm.agent orelse return error.NotSupported;
    // A job of a realm that waits for its context runs in it.
    if (realm.waitsForEngine() and realm.engineContext() == null) return error.OperationFailed;
    const list = realm_finalizers.listOf(realm) orelse return error.NotSupported;
    if (list.ended) return error.OperationFailed;
    const entered = EnteredIsolate.ofAgent(agent) orelse return error.OperationFailed;
    defer entered.leave();
    const record = callbackRecordOf(entered.isolate) orelse return error.NotSupported;
    const state = queueOfRealm(record, realm);
    const queued = try acquireQueued(record, disarmedSteps, data);
    queued.realm_steps = steps;
    queued.realm = realm;
    list.add(&queued.node) catch {
        releaseQueued(queued);
        return error.OperationFailed;
    };
    state.add(entered.isolate, queued);
}

/// engine.queueFunctionMicrotask: `callback`, a script function of `realm`,
/// in the record of a host microtask - `enqueueRealmMicrotask`'s, in the
/// same queue and with the same ends - with nothing else made for it: no host
/// record, no box for its handle, no incumbent. HTML queueMicrotask() keeps
/// the incumbent settings object (WebIDL 3.2.19 step 2), but a script
/// function is the topmost script on the stack for as long as it runs, so no
/// one asks for the one kept beside it (protocol_callbacks.invokeDirectIn).
///
/// Not V8's own queue of functions (MicrotaskQueue::EnqueueMicrotask(Function),
/// a CallableTask, which Blink's EventLoop does not use either): V8 makes the
/// message of what such a function throws after its frames are gone
/// (Runtime_ReportMessageFromMicrotask), so a thrown string or number would
/// be reported with no place, and a muted script's in full ([ruling
/// evt657-31]).
///
/// False - nothing was done - for what it does not cover: a function that is
/// not a script's or not `realm`'s (V8's to say, in the one call), a realm of
/// a Browser with isolated worlds (invokeDirect's reason), one with no
/// finalizer list or whose end began, another thread's agent.
///
/// In line in queueMicrotask(), its one caller (protocol_callbacks.zig, "The
/// short ways into V8").
pub inline fn enqueueFunctionMicrotask(realm: Context, comptime host: engine.FunctionMicrotask, callback: engine.BorrowedCallbackFunction) Error!bool {
    const function = support.handleOf(callback.function) orelse return false;
    const isolate = waiting_agent.existingIsolate(realm.agent orelse return false) orelse return false;
    const record = fastRecordOf(isolate) orelse return false;
    const context: *ffi.Context = @ptrCast(@alignCast(realm.engine_ctx orelse return false));
    const list = realm_finalizers.listOf(realm) orelse return false;
    if (list.ended or @import("protocol_worlds.zig").realmMayHaveWorlds(realm)) return false;
    const state = queueOfRealm(record, realm);
    const queued = try acquireQueued(record, disarmedSteps, null);
    const told = ffi.v8_MicrotaskQueue_EnqueueFunction(isolate, state.queue, &state.run, function, context, &queued.function, &runHostMicrotasks, queued);
    if (told == .refused) {
        releaseQueued(queued);
        return false;
    }
    queued.call = FunctionRun(host).run;
    queued.realm = realm;
    // The list has not ended (above), and queueing ran nothing.
    list.add(&queued.node) catch |err| invariant.unexpected(err, @src());
    state.list(queued, told);
    if (comptime builtin.mode == .debug) record.read_path_counts.function_microtasks += 1;
    return true;
}

/// Let go of a function microtask's function: it never runs. The record runs
/// nothing if V8 still holds it.
fn dropFunction(queued: *QueuedMicrotask) void {
    queued.function.reset();
    queued.call = null;
}

/// A function microtask's run, for the host's `host`: "invoke callback with «
/// » and "report"" in the realm it was queued in, which is its own. The
/// JavaScript execution context stack counts as not empty meanwhile, as for a
/// realm microtask (`runRealmMicrotask`); the realm is entered by the call,
/// not here. A realm that can run no script any more refuses the callback, as
/// everywhere (protocol_callbacks refusalOf): nothing is run or reported.
fn FunctionRun(comptime host: engine.FunctionMicrotask) type {
    return struct {
        fn run(queued: *QueuedMicrotask) void {
            const realm = queued.realm.?;
            const owner = queued.owner;
            // Off its realm's list and back to the agent before the function
            // runs: it may end the realm, and queue others.
            queued.node.unlink();
            // Moved out: a strong Global is the one word.
            var function = queued.function;
            defer function.reset();
            queued.function = .{};
            releaseQueued(queued);
            if (owner) |r| r.prepared_scripts += 1;
            defer if (owner) |r| {
                r.prepared_scripts -|= 1;
            };
            const callback: engine.CallbackInterface = .{
                .object = .{ .value = .{ .handle = .{ .ptr = function.asValue() } } },
                .context = null,
                .realm = realm,
                .script_function = true,
            };
            // An error is a realm that refused it or the host's abort: no
            // completion, nothing to report.
            const returned = engine.callUserObjectOperationAs(void, .{ .identifier = host.identifier }, realm, &callback, "", .undefined, .{}, .{
                .report = .{ .report = host.report, .host = realm },
            }, realm.allocator) catch return;
            switch (returned) {
                .normal => |held| held.release(realm.allocator),
                // Never: the behaviour is "report".
                .throw => |thrown| thrown.release(),
            }
        }
    };
}

/// A record for `steps(data)`, from the agent's pool.
fn acquireQueued(r: *AgentRecord, steps: engine.RealmSteps, data: ?*anyopaque) Error!*QueuedMicrotask {
    const queued = try r.microtask_records.take(r.allocator);
    queued.steps = steps;
    queued.data = data;
    queued.owner = r;
    return queued;
}

/// Shared callback microtask enqueue on an entered `isolate`: tracks the record
/// on its `AgentRecord` so a discarded microtask (aborted checkpoint or isolate
/// disposal) is freed at `endAgent` instead of leaking.
///
/// The queue is the surrounding agent's (HTML "queue a microtask": "the
/// surrounding agent's event loop's microtask queue"): the current
/// context's - the realm whose script or native step queues it - as V8's own
/// Isolate::EnqueueMicrotask(Function) picks the current context's
/// (api.cc), so a microtask queued between two promise jobs of a realm runs
/// between them; the default queue with no window agent current.
pub fn enqueueMicrotask(isolate: *ffi.Isolate, steps: engine.RealmSteps, data: ?*anyopaque) Error!void {
    const record = callbackRecordOf(isolate);
    const state: ?*MicrotaskQueueState = if (record) |r| queueOfCurrentContext(isolate, r) else null;
    return enqueueMicrotaskIn(isolate, record, state, steps, data);
}

/// `enqueueMicrotask` in the queue of `realm`'s window agent
/// (runtime.ContextData.agent_cluster; a ShadowRealm's is its principal
/// realm's), else the agent's own: engine.queueAgentMicrotask. Found by the
/// realm's key, with no V8 call; a realm whose window agent's queue was let
/// go (its last realm ended) gets the agent's own.
pub fn enqueueAgentMicrotaskOf(isolate: *ffi.Isolate, realm: Context, steps: engine.RealmSteps, data: ?*anyopaque) Error!void {
    const record = callbackRecordOf(isolate);
    const state: ?*MicrotaskQueueState = if (record) |r| queueOfRealm(r, realm) else null;
    return enqueueMicrotaskIn(isolate, record, state, steps, data);
}

/// The queue of `realm`'s window agent, or the default one.
fn queueOfRealm(record: *AgentRecord, realm: Context) *MicrotaskQueueState {
    if (record.window_agent_queues == null) return &record.default_queue;
    const key = if (realm.agent_cluster != 0) realm.agent_cluster else if (realm.principal_realm) |principal| principal.agent_cluster else 0;
    if (key == 0) return &record.default_queue;
    var it = record.window_agent_queues;
    while (it) |queue| : (it = queue.next) {
        if (queue.key == key) return &queue.state;
    }
    return &record.default_queue;
}

fn enqueueMicrotaskIn(isolate: *ffi.Isolate, record: ?*AgentRecord, state: ?*MicrotaskQueueState, steps: engine.RealmSteps, data: ?*anyopaque) Error!void {
    if (comptime builtin.mode == .debug) if (record) |r| {
        r.read_path_counts.native_microtasks += 1;
    };
    const queued: *QueuedMicrotask = if (record) |r| try acquireQueued(r, steps, data) else blk: {
        const alloc = allocatorOf(isolate);
        const made = alloc.create(QueuedMicrotask) catch return error.OutOfMemory;
        made.* = .{ .alone_in = alloc, .steps = steps, .data = data };
        break :blk made;
    };
    if (state) |queue| return queue.add(isolate, queued);
    ffi.v8_Isolate_EnqueueMicrotask(isolate, @ptrCast(&runHostMicrotasks), queued);
}

/// The queue of the context current on `isolate`: its window agent's, or
/// the default one.
fn queueOfCurrentContext(isolate: *ffi.Isolate, record: *AgentRecord) *MicrotaskQueueState {
    if (record.window_agent_queues == null) return &record.default_queue;
    const current = ffi.v8_Isolate_CurrentContextMicrotaskQueue(isolate) orelse return &record.default_queue;
    var it = record.window_agent_queues;
    while (it) |queue| : (it = queue.next) {
        if (queue.state.queue == current) return &queue.state;
    }
    return &record.default_queue;
}

/// HTML "queue a microtask" on the agent (engine.queueMicrotask): the queue of
/// the context current on its isolate - the realm whose script or native step
/// queues it (`enqueueMicrotask`).
pub fn queueMicrotask(agent: *Agent, steps: engine.RealmSteps, data: ?*anyopaque) Error!void {
    if (waitingRecordOf(agent)) |record| return enqueueOwn(record, &record.default_queue, steps, data);
    const entered = EnteredIsolate.ofAgent(agent) orelse return error.OperationFailed;
    defer entered.leave();
    return enqueueMicrotask(entered.isolate, steps, data);
}

/// HTML "queue a microtask" on the surrounding agent's event loop, the agent
/// being `realm`'s (engine.queueAgentMicrotask): [window_agent_microtask_queues]
/// its window agent's queue, whichever context is current - Blink queues a
/// mutation observer's delivery and a custom element backup queue's
/// processing on the relevant object's agent's EventLoop
/// (MutationObserverAgentData, CustomElementReactionStack: each a
/// Supplement<Agent>). The steps are the agent's: no dropped end, and the
/// realm's end does not drop them.
pub fn queueAgentMicrotask(realm: Context, steps: engine.RealmSteps, data: ?*anyopaque) Error!void {
    const agent = realm.agent orelse return error.NotSupported;
    if (waitingRecordOf(agent)) |record| return enqueueOwn(record, queueOfRealm(record, realm), steps, data);
    const entered = EnteredIsolate.ofAgent(agent) orelse return error.OperationFailed;
    defer entered.leave();
    return enqueueAgentMicrotaskOf(entered.isolate, realm, steps, data);
}

/// The record of `agent` while it waits for its isolate, and is not ending.
fn waitingRecordOf(agent: *Agent) ?*AgentRecord {
    const record = waiting_agent.recordNamed(agent) orelse return null;
    return if (record.waiting != null and !record.ending) record else null;
}

/// A host microtask of an agent that waits for its isolate, which V8 is not told of
/// (`performOwnCheckpoint`).
fn enqueueOwn(record: *AgentRecord, queue: *MicrotaskQueueState, steps: engine.RealmSteps, data: ?*anyopaque) Error!void {
    const queued = try acquireQueued(record, steps, data);
    queued.queue = queue;
    queued.starts_run = false;
    queue.waiting.append(&queued.link);
}

/// agentCopied: V8's worker threads begin, and the isolate has its random number generator,
/// made here if it had none.
pub fn agentCopied(agent: *Agent) bool {
    const entered = EnteredIsolate.of(waiting_agent.existingIsolate(agent) orelse {
        // What it draws at random is its isolate's, which is still to be made here.
        ffi.v8_Platform_HoldWorkers(false);
        return true;
    });
    defer entered.leave();
    const is_own = ffi.v8_Isolate_MakeRandomNumbers(entered.isolate);
    ffi.v8_Platform_HoldWorkers(false);
    return is_own;
}

/// notifyMemoryPressure: Isolate::MemoryPressureNotification at both levels,
/// the one signal Blink sends V8 for memory pressure (content/renderer/
/// blink_isolates_pressure_listener.cc OnReleaseMemory ->
/// blink::MemoryPressureNotificationToAllIsolates, Chromium 157.0.8103.51;
/// Blink's MemoryPurgeManager reaches the same call with a critical notice
/// for a renderer left in the background). The agent's isolate is entered on
/// this thread, so V8 answers before the call returns (15.7 src/heap/heap.cc
/// Heap::CheckMemoryPressure):
/// - `.moderate` starts an incremental collection that reduces the footprint;
///   V8's marking job finishes it in foreground tasks, the event loop's
///   engine-task step. Nothing is collected here.
/// - `.critical` first ends the isolate's background optimizing compiles -
///   TurboFan's and Maglev's, waiting for the running ones (v8_wrapper.cpp
///   endConcurrentCompiles, GitHub #546): a running job holds the page whose
///   code it compiles, and V8's own notices abort without waiting, so the
///   collection took nothing of a page left while one ran. Blink does not
///   wait, and keeps such a page; SpiderMonkey and JavaScriptCore make their
///   collector wait. Then it drops V8's caches and collects everything now -
///   once, and a second time when the first left much to free
///   (Heap::CollectGarbageOnMemoryPressure) - with the weak callbacks' second
///   pass run inside it (kGCCallbackFlagCollectAllAvailableGarbage), so what
///   the collection found dead is finalized before it returns. Then the
///   reactions those finalizers queued run (a checkpoint), and the trees the
///   collection queued are torn down now - the host wants the memory back -
///   unless a walk holds the agent's teardowns, when they wait for its end or
///   the next turn (engine.deferTeardowns). What the teardown let go of is
///   V8's to collect at its next collection, as what a Blink finalizer lets
///   go of is. Last, every wrapper cache of the agent forgets the bursts its
///   map was kept large for and brings it down to what it holds
///   (wrapper_cache.memoryPressure) - inside a DOM algorithm too.
/// Inside a DOM algorithm (a getter a binding's conversion ran, a callback a
/// native algorithm invoked), `.critical` collects and runs nothing it found
/// dead: no finalizer - a frame below may hold the object - no checkpoint -
/// HTML performs one only when the JavaScript execution context stack is
/// empty (8.1.4.4 "clean up after running script", step 3) - and no
/// teardown. The agent's queue owes them to the outermost binding exit, as
/// a requested collection's (DeferredTeardown.oweRequestedCollection;
/// GitHub #505).
/// It was three LowMemoryNotifications with checkpoints between at
/// `.critical` - at least six full collections for every page that ended -
/// and ContextDisposedNotification at `.moderate`, which starts no collection.
pub fn notifyMemoryPressure(agent: *Agent, level: engine.MemoryPressure) void {
    noticeMemoryPressure(agent, level, .freed);
}

/// `notifyMemoryPressure`, and at `.critical` what becomes of the trees that nothing holds any more: they are freed there, or `queued`,
/// left to the event loop's slices.
fn noticeMemoryPressure(agent: *Agent, level: engine.MemoryPressure, trees: context_manager.Garbage) void {
    const entered = EnteredIsolate.of(waiting_agent.existingIsolate(agent) orelse {
        // No heap of V8's. What the host has queued is freed as below.
        const queue = deferredTeardownOf(agent) orelse return;
        if (level != .critical) return;
        queue.dead_objects.letGo();
        if (trees == .freed and !queue.inAlgorithm() and !teardownsHeld(agent)) queue.drainAll();
        return;
    });
    defer entered.leave();
    switch (level) {
        .critical => {
            // The host wants memory back: the kept result Strings go first.
            if (@import("isolate_templates.zig").getTemplateStorage(entered.isolate)) |storage| {
                if (storage.strings) |strings| strings.forgetResults();
            }
            // And the storage its realms keep for their next objects, to which
            // this collection's own dead add nothing (DeadStorage.letGo).
            if (deferredTeardownOf(entered.isolate)) |queue| queue.dead_objects.letGo();
            // This collection takes the page a navigation left, too: what
            // that navigation owed is paid (navigation_collection.zig).
            _ = ffi.v8_Isolate_TakeNavigationCollectionOwed(entered.isolate);
            // Whoever asked for it has what it leaves freed here (`trees`).
            defer _ = ffi.v8_Isolate_TakeCollectsAll(entered.isolate);
            // Last, whichever way the notice ends: the wrapper caches' maps
            // follow what the collection left (wrapper_cache.memoryPressure).
            defer @import("wrapper_cache.zig").memoryPressure(entered.isolate);
            if (deferredTeardownOf(entered.isolate)) |queue| {
                if (queue.oweRequestedCollection()) {
                    ffi.v8_Isolate_MemoryPressureNotificationOwing(entered.isolate, .critical);
                    return;
                }
            }
            ffi.v8_Isolate_MemoryPressureNotification(entered.isolate, .critical);
            checkpointEveryQueue(entered.isolate);
            if (trees == .freed and !teardownsHeld(entered.isolate)) {
                if (deferredTeardownOf(entered.isolate)) |queue| queue.drainAll();
            }
            // Its lists are written, and their room is the page's no more (node_wrappers.zig `giveRoomBack`).
            if (@import("node_wrappers.zig").registryOf(entered.isolate)) |registry| registry.giveRoomBack();
        },
        .rests => if (recordOf(entered.isolate)) |record| memory_limit.rest(entered.isolate, &record.memory_limit, memoryLimitAgentOf),
        .moderate => {
            // It takes the pages that the back/forward cache let go, too.
            if (@import("isolate_templates.zig").getTemplateStorage(entered.isolate)) |storage| storage.let_go.asked();
            ffi.v8_Isolate_MemoryPressureNotification(entered.isolate, .moderate);
        },
    }
}

/// navigation_collection.zig, WHEN: a navigation gave a main frame's
/// navigable a new Window, and the old realm's context of `isolate` was
/// disposed (protocol_realms.zig `detach`). Nothing is collected here, in
/// the realm's end: the agent's next engine-task step looks.
pub fn oweNavigationCollection(isolate: *ffi.Isolate) void {
    if (recordOf(isolate)) |record| record.page_left = true;
    ffi.v8_Isolate_OweNavigationCollection(isolate);
}

/// navigation_collection.zig, THE PAGES THAT THE BACK/FORWARD CACHE LETS GO: one more, whose documents held `dom` of the DOM memory that the
/// agent reports. The agent's next engine-task step looks here too.
pub fn pageLetGo(isolate: *ffi.Isolate, dom: usize) void {
    const storage = @import("isolate_templates.zig").getTemplateStorage(isolate) orelse return;
    storage.let_go.add(dom);
    ffi.v8_Isolate_OweNavigationCollection(isolate);
}

/// navigation_collection.zig, IF and WHAT: at the agent's engine-task step
/// (worker_realm.zig `runEngineTasks`) - the event loop's own turn, no DOM
/// algorithm on the stack. When a navigation's collection is owed and V8's
/// heap and the DOM the agent reports hold at least the agent's threshold
/// (v8::HeapStatistics used_heap_size + external_memory, + what V8 was last
/// told of the host's figure, external_memory.zig), one critical
/// memory-pressure notice (`notifyMemoryPressure`), as Blink sends
/// at a main frame's context disposal when the page being left used much
/// memory (v8_gc_for_context_dispose.cc:69-87, Chromium 157.0.8103.50).
/// Below the threshold, or with none, what was owed is forgotten: V8 was
/// told of the disposal, and collects by its own limits.
pub fn payNavigationCollection(agent: *Agent) void {
    const isolate = waiting_agent.existingIsolate(agent) orelse return;
    // Almost always false: one read of the isolate's own record.
    if (!ffi.v8_Isolate_TakeNavigationCollectionOwed(isolate)) return;
    const record = recordOf(isolate) orelse return;
    const page_left = record.page_left;
    record.page_left = false;
    const threshold = record.navigation_collection_threshold orelse return;
    var used: usize = 0;
    var external: usize = 0;
    ffi.v8_Isolate_GetHeapUsage(isolate, &used, null, &external);
    // The DOM the agent reports: V8 counts it toward its own limit, and
    // HeapStatistics does not show it (navigation_collection.zig, IF).
    const dom = @import("external_memory.zig").reportedOn(isolate);
    const all = used + external + dom;
    if (!page_left or all < threshold) return collectWhatWasLetGo(agent, record, threshold, used + external, all);
    record.navigation_collections += 1;
    // The page that was left goes behind the tasks of the one that comes (DeferredTeardown.left; GitHub #2121).
    record.pays_navigation = true;
    defer record.pays_navigation = false;
    noticeMemoryPressure(agent, .critical, .queued);
    @import("young_rounds.zig").navigationPaid(isolate);
}

/// navigation_collection.zig, THE PAGES THAT THE BACK/FORWARD CACHE LETS GO: a collection in steps for those that wait, if one is due. Of `all`
/// that the agent holds, `heap` is not of its DOM.
fn collectWhatWasLetGo(agent: *Agent, record: *AgentRecord, threshold: usize, heap: usize, all: usize) void {
    const storage = @import("isolate_templates.zig").getTemplateStorage(record.isolate.?) orelse return;
    const let_go = &storage.let_go;
    if (let_go.since != null or let_go.waiting.count == 0) return;
    var pages: usize = 0;
    var realms = record.window_realms.valueIterator();
    while (realms.next()) |state| pages += @intFromBool(state.*.top_level and state.*.detached == null);
    if (!navigation_collection.isDue(threshold, let_go.holds(heap, pages), all)) return;
    record.navigation_collections += 1;
    @import("young_rounds.zig").beforeSteps(record.isolate.?);
    noticeMemoryPressure(agent, .moderate, .queued);
}

/// Whether somebody asked for the full collection that runs in `isolate`, whose first pass this is: a client with
/// HeapProfiler.collectGarbage, a script with gc(), whoever is short of memory. What is asked for is done at once and whole, for the
/// next question may be what is there still; what nobody asked for - the collection that a navigation owes, and V8's own - leaves
/// the page that it took to the event loop's slices (DeferredTeardown.left; GitHub #2121).
pub fn wasAskedFor(isolate: *ffi.Isolate) bool {
    if (!ffi.v8_Isolate_CollectsAll(isolate)) return false;
    const record = fastRecordOf(isolate) orelse return true;
    return !record.pays_navigation;
}

/// The engine's tasks have run, and `isolate`'s agent is current. Was a collection among them that a client asked for, then what is left of
/// the pages that the agent's tabs have left goes with it (`wasAskedFor`).
pub fn finishWhatWasAskedFor(isolate: *ffi.Isolate) void {
    if (!ffi.v8_Isolate_TakeCollectsAll(isolate)) return;
    const record = fastRecordOf(isolate) orelse return;
    if (record.deferred_teardown) |queue| queue.drainLeft();
}

/// For tests/v8: give `isolate`'s agent another threshold than the build's
/// (bytes; null: never) - a test binary is one build.
pub fn setNavigationCollectionThreshold(isolate: *ffi.Isolate, threshold: ?usize) void {
    const record = recordOf(isolate) orelse return;
    record.navigation_collection_threshold = threshold;
}

/// For tests/v8: the navigation collections `isolate`'s agent was sent; 0
/// for an isolate createAgent did not make.
pub fn navigationCollectionsOf(isolate: *ffi.Isolate) u64 {
    const record = recordOf(isolate) orelse return 0;
    return record.navigation_collections;
}

/// Whether a walk holds the agent's teardowns now (engine.deferTeardowns).
fn teardownsHeld(agent: *const anyopaque) bool {
    const holds = teardownHoldsOf(agent) orelse return false;
    return holds.count != 0;
}

/// Forget `agent`'s hooks, before its isolate is disposed: from here on
/// `recordOf` does not find it (`AgentRecord.ending`). The record itself stays
/// for the agent's realms, which end after this (endAgent), and goes with
/// `removeAgent`.
pub fn forgetAgent(agent: *Agent) void {
    const isolate = waiting_agent.existingIsolate(agent) orelse return;
    const record = blk: {
        std.Io.Threaded.mutexLockUncancelable(&agents_lock);
        defer std.Io.Threaded.mutexUnlock(&agents_lock);
        const record = agents.get(isolate) orelse return;
        if (record.ending) return;
        record.ending = true;
        break :blk record;
    };
    context_manager.queueIsHosts(record);
    // Off the isolate's storage too (`fastRecordOf`), with the isolate
    // entered - the thread ending the agent is the one using its isolate -
    // and so before the storage (isolate_lifecycle.cleanupAll) and the
    // record (removeAgent) are freed.
    {
        const entered = EnteredIsolate.of(isolate);
        defer entered.leave();
        invariant.assert(ffi.v8_Isolate_GetCurrent() == isolate, @src());
        if (isolate_templates.getTemplateStorage(isolate)) |storage| storage.agent_record = null;
        // The traced slots' keys (protocol_tracing.TracedKeys): read only
        // through the storage's record, which is gone now - released with the
        // isolate still alive.
        record.traced_keys.deinit(record.allocator);
        // No realm is asked for its tab's time zone from here on: the realms'
        // entries are freed before the agent's last calls into script.
        record.tab_regions.end(isolate);
    }
    // This isolate's tracker alone: the dispatcher is every agent's. Its
    // listener for promise jobs' exceptions too, before the collections of
    // endAgent, each of which would sweep what V8 keeps for it.
    if (record.hooks.promiseRejectionTracker != null) ffi.v8_Isolate_ClearProtocolPromiseRejectCallback(isolate);
    if (record.hooks.reportPromiseJobException != null) ffi.v8_Isolate_RemoveProtocolPromiseJobExceptionListener(isolate);
    ffi.v8_Isolate_RemoveMicrotasksCompletedCallback(isolate, onMicrotasksCompleted, &record.default_queue);
    // And each window agent's queue's: nothing of a checkpoint reaches the
    // host from here on (endAgent's last checkpoints run without them).
    var window_agent = record.window_agent_queues;
    while (window_agent) |queue| : (window_agent = queue.next) {
        ffi.v8_MicrotaskQueue_RemoveMicrotasksCompletedCallback(queue.v8Queue(), onMicrotasksCompleted, &queue.state);
    }
    // Its Window realms' map: every one has ended, so only its storage is
    // left - which a thread-local map kept after its thread had gone.
    if (record.window_realms.count() != 0) log.err("the agent ended with {d} Window realm(s) still alive; the host must destroy them first", .{record.window_realms.count()});
    record.window_realms.deinit(record.allocator);
    // Its teardown holds: every walk ended (a hold is scoped to one), and
    // every entry it deferred was torn down by the last resume or by its
    // realm's end, which ran before.
    if (record.teardown_holds.count != 0) log.err("the agent ended inside {d} teardown hold(s); a walk did not release its engine.holdTeardowns", .{record.teardown_holds.count});
    record.teardown_holds.forgetCaches(&record.caches);
    record.teardown_holds.deinit();
}

/// The end of `isolate`'s agent record, once its realms have ended
/// (context_manager.endAgentRealms): taken out of the agents, and freed.
fn removeAgent(isolate: *ffi.Isolate) void {
    // endAgentRealms freed the lists and left them empty; a realm made in
    // the agent after that - by a teardown step - ends here, not with the
    // record's memory.
    if (realmsOf(isolate)) |realms| if (realms.contexts.count() != 0 or realms.retired.items.len != 0) {
        log.err("a realm was made in the agent while it ended; ending it now", .{});
        context_manager.endAgentRealms(isolate);
    };
    const record = blk: {
        std.Io.Threaded.mutexLockUncancelable(&agents_lock);
        defer std.Io.Threaded.mutexUnlock(&agents_lock);
        const kv = agents.fetchRemove(isolate) orelse return;
        // An agent that waited for its isolate has a name beside it.
        _ = agents.remove(kv.value.name);
        break :blk kv.value;
    };
    invariant.assert(record.ending, @src());
    // V8 holds the record as the data of the memory limit's near-heap-limit
    // callback and collection epilogue until memory_limit.uninstall takes
    // them off: freed with them on, the end's own last collections run the
    // epilogue on freed memory (GH #526: a worker's object written over, the
    // cage budget's count underflowed). Corruption in any build, so checked
    // in every build.
    if (record.memory_limit.installed) std.debug.panic("removeAgent: the agent's record would be freed with its memory-limit callbacks still on its isolate (memory_limit.uninstall did not run)", .{});
    const alloc = record.allocator;
    @import("protocol_worlds.zig").endAgent(isolate, &record.worlds);
    protocol_modules.endAgent(&record.modules, alloc);
    worker_realm.endAgent(&record.worker_realms, alloc);
    @import("wrapper_cache.zig").endAgent(isolate, &record.caches, alloc);
    record.interrupts.deinit(alloc);
    alloc.destroy(record);
}

// ============================================================================
// The hooks' dispatch
// ============================================================================

/// V8's PromiseRejectEvent values HostPromiseRejectionTracker has an
/// operation for; the other two (a resolve or reject of a promise already
/// resolved) are not the spec's.
const kPromiseRejectWithNoHandler = 0;
const kPromiseHandlerAddedAfterReject = 1;

/// ECMAScript HostPromiseRejectionTracker(promise, operation), for the host
/// of the agent whose isolate this is. HTML's steps 1-4 choose the settings
/// object - the running script's, or the current one: V8 hands the callback
/// neither script nor muted-errors flag, so the realm is the current realm
/// (the promise's own when no context is current), and the flag is asked of
/// the script that runs.
fn onPromiseReject(isolate: *ffi.Isolate, event: c_int, promise: *ffi.Value, reason: ?*ffi.Value) callconv(.c) void {
    var handed_on = false;
    defer if (!handed_on) {
        ffi.v8_Global_Dispose(promise);
        if (reason) |r| ffi.v8_Global_Dispose(r);
    };

    // A V8 callback, on the isolate's thread: the record with no lock.
    const record = callbackRecordOf(isolate) orelse return;
    const tracker = record.hooks.promiseRejectionTracker orelse return;
    const operation: engine.RejectionOperation = switch (event) {
        kPromiseRejectWithNoHandler => .reject,
        kPromiseHandlerAddedAfterReject => .handle,
        else => return,
    };
    const realm: Context = current_realm.currentRealm() orelse support.associatedRealm(promise) orelse return;
    // HTML HostPromiseRejectionTracker steps 1-2: of a running script with
    // muted errors the page hears neither the rejection nor its handler. The
    // agent's inspector does (GitHub #1463), and where none knows the realm,
    // which is read with no lock, nothing is adopted.
    const muted = ffi.v8_Isolate_CurrentScriptHasMutedErrors(isolate);
    if (muted and !protocol_inspector.mayBeRegistered(realm)) return;
    handed_on = true;
    // The rejection's value goes with "reject" (PromiseRejectionEvent's
    // reason); "handle" has none.
    const handed_reason: ?engine.Owned = switch (operation) {
        .reject => if (reason) |r| support.owned(r) else null,
        .handle => blk: {
            if (reason) |r| ffi.v8_Global_Dispose(r);
            break :blk null;
        },
    };
    tracker(record.host, realm, support.owned(promise), operation, handed_reason, muted);
}

/// The process's dispatchers for what V8 says of promises, for every agent.
const promise_dispatch: ffi.ProtocolPromiseDispatch = .{
    .rejection = onPromiseReject,
    .job_exception = onPromiseJobException,
};

/// HTML HostEnqueuePromiseJob step 2.4, for the host of the agent whose
/// isolate this is: a promise job ended with the exception `info` tells of
/// (v8_wrapper.cpp ProtocolMessageListener), V8 having made the job's realm
/// current. An agent that has ended hears nothing.
fn onPromiseJobException(isolate: *ffi.Isolate, info: *ffi.V8ErrorInfo) callconv(.c) void {
    defer ffi.v8_FreeErrorInfo(info);
    const record = callbackRecordOf(isolate) orelse return;
    const report = record.hooks.reportPromiseJobException orelse return;
    const realm: Context = current_realm.currentRealm() orelse return;
    const extracted = @import("protocol_scripts.zig").protocolErrorInfo(info, realm);
    report(record.host, realm, &extracted);
}

// ---- lane: cspenforce ----

/// A realm of `isolate`'s agent, just made as `context`: when the agent's
/// host checks string compilation (HostHooks.ensureCanCompileStrings), the
/// context disallows code generation from strings, which is when V8 asks
/// the ModifyCodeGenerationFromStringsCallback
/// (Compiler::ValidateDynamicCompilationSource) - so every eval and Function
/// call in it reaches the host. Every realm path calls this: a window realm
/// (fresh, restored from the snapshot, a frame's) and a worker realm. The
/// isolate is entered. A realm of an agent with no such hook keeps V8's
/// default and never asks.
pub fn restrictCodeGenerationFromStrings(isolate: *ffi.Isolate, context: *ffi.Context) void {
    const record = recordOf(isolate) orelse return;
    if (record.hooks.ensureCanCompileStrings == null) return;
    ffi.v8_Context_AllowCodeGenerationFromStrings(context, false);
}

/// The prefixes CreateDynamicFunction gives the source it compiles, one per
/// constructor: V8 wraps ECMAScript's sourceString in parentheses
/// (builtins-function.cc: "(" + token + " anonymous(" ... "\n})").
const dynamic_function_prefixes = [_][]const u8{
    "(function anonymous(",
    "(async function anonymous(",
    "(function* anonymous(",
    "(async function* anonymous(",
};

/// What HostEnsureCanCompileStrings is told of a source V8 hands its
/// callback, which names no compilationType: a source of
/// CreateDynamicFunction's shape is a constructor's, its outer parentheses
/// stripped to ECMAScript's sourceString; anything else is eval's. Stated
/// V8 deviation (docs/engine-protocol.md): an eval of a string of exactly
/// that shape is reported as a constructor's.
pub fn stringCompilationOf(source: []const u8, is_code_like: bool) engine.StringCompilation {
    if (std.mem.endsWith(u8, source, "\n})")) {
        for (dynamic_function_prefixes) |prefix| {
            if (std.mem.startsWith(u8, source, prefix)) return .{
                .compilation_type = .function,
                .code_string = source[1 .. source.len - 1],
                .arguments_are_code_like = is_code_like,
            };
        }
    }
    return .{ .compilation_type = .eval, .code_string = source, .arguments_are_code_like = is_code_like };
}

/// V8's ModifyCodeGenerationFromStringsCallback, through
/// v8_wrapper.cpp's dispatcher: HostEnsureCanCompileStrings for a string;
/// for an object, HostGetCodeForEval first - its code, if it has any, is
/// checked as eval's with every argument code-like, and compiled in the
/// object's place. 0 blocked, 1 allowed as given, 2 allowed with `code.*`
/// (malloc'd; the dispatcher frees it). A context with no realm - a scratch
/// context the adapter made - and an agent the host never hooked are
/// allowed.
fn onCodeGenerationFromStrings(
    isolate: *ffi.Isolate,
    context: *ffi.Context,
    source: ?[*]const u8,
    source_len: usize,
    object: ?*ffi.Value,
    is_code_like: bool,
    code: *?[*]u8,
    code_len: *usize,
) callconv(.c) c_int {
    const allowed: c_int = 1;
    const record = recordOf(isolate) orelse return allowed;
    const ensure = record.hooks.ensureCanCompileStrings orelse return allowed;
    const realm = context_manager.get(context) orelse return allowed;
    if (source) |bytes| {
        const compilation = stringCompilationOf(bytes[0..source_len], is_code_like);
        return if (ensure(record.host, realm, &compilation) == .allowed) allowed else 0;
    }
    // An object: HostGetCodeForEval(argument). No code: eval returns it.
    const get_code = record.hooks.getCodeForEval orelse return allowed;
    const argument = object orelse return allowed;
    const eval_code = get_code(record.host, realm, .{ .handle = .{ .ptr = argument } }, record.allocator) orelse return allowed;
    defer record.allocator.free(eval_code);
    // PerformEval: HostEnsureCanCompileStrings with the code, the object as
    // bodyArg - a TrustedScript, so isTrusted.
    const compilation: engine.StringCompilation = .{ .compilation_type = .eval, .code_string = eval_code, .arguments_are_code_like = true };
    if (ensure(record.host, realm, &compilation) != .allowed) return 0;
    // The code goes back as V8's modified source: malloc'd for the
    // dispatcher's free().
    const copy: [*]u8 = @ptrCast(std.c.malloc(eval_code.len + 1) orelse return 0);
    @memcpy(copy[0..eval_code.len], eval_code);
    copy[eval_code.len] = 0;
    code.* = copy;
    code_len.* = eval_code.len;
    return 2;
}

/// V8's AllowWasmCodeGenerationCallback: HostEnsureCanCompileWasmBytes.
fn onWasmCodeGeneration(isolate: *ffi.Isolate, context: *ffi.Context) callconv(.c) bool {
    const record = recordOf(isolate) orelse return true;
    const ensure = record.hooks.ensureCanCompileWasmBytes orelse return true;
    const realm = context_manager.get(context) orelse return true;
    return ensure(record.host, realm);
}

// ---- end lane: cspenforce ----

/// HTML "perform a microtask checkpoint" step 5 - "notify about rejected
/// promises" - after every checkpoint of the agent's queue: V8's automatic
/// ones (kAuto) and explicit ones alike.
///
/// First, before anything else the checkpoint's end runs could queue: a
/// checkpoint execution termination ended deleted V8's whole queue
/// (MicrotaskQueue::RunMicrotasks: the ring goes when execution terminates,
/// and V8 still calls this after), so every host microtask that waits was
/// discarded with it - kept for `requeueDiscardedMicrotasks`. And the last
/// run is over: what is queued from here on starts another.
///
/// Every queue of the agent has it - the default's and each window agent's
/// ([window_agent_microtask_queues]) - with that queue's state: a
/// terminated checkpoint discards only its own queue's microtasks.
///
/// And here alone V8 tells of a checkpoint that a termination ended, whoever
/// asked for it, an inspector's timeout among them: the caller of the callback
/// before it hears of nothing (engine.scriptsCutShort).
fn onMicrotasksCompleted(isolate: *ffi.Isolate, data: ?*anyopaque) callconv(.c) void {
    const queue: *MicrotaskQueueState = @ptrCast(@alignCast(data orelse return));
    queue.run = .{ .drained = true };
    const ended = ffi.v8_Isolate_IsExecutionTerminating(isolate);
    if (ended and queue.waiting.first != null) queue.discardWaiting();
    const record = queue.record orelse return;
    if (ended) noteCutShort(record);
    // Inside the event loop's checkpoint of every queue: once, after the
    // last (`checkpointEveryQueue`).
    if (record.deferring_checkpoint_hook) {
        record.checkpoint_hook_owed = true;
        return;
    }
    const after = record.hooks.afterMicrotaskCheckpoint orelse return;
    after(record.host, record.name);
}

// ---- lane: speed ----
/// engine.abortRunningScript: V8's Isolate::TerminateExecution, which any
/// thread may call without the isolate's lock (v8-isolate.h). The script
/// running on the isolate's thread throws V8's uncatchable termination
/// exception at its next interrupt check - a loop's back edge, a function
/// entry - so no `catch` or `finally` runs; every API call it is inside
/// returns empty, which callers treat as an abrupt completion.
pub fn abortRunningScript(agent: *Agent) void {
    if (waiting_agent.recordNamed(agent) == null) return ffi.v8_Isolate_TerminateExecution(@ptrCast(agent));
    // One that waits for its isolate runs none.
    std.Io.Threaded.mutexLockUncancelable(&agents_lock);
    defer std.Io.Threaded.mutexUnlock(&agents_lock);
    const record = agents.get(agent) orelse return;
    if (record.isolate) |isolate| ffi.v8_Isolate_TerminateExecution(isolate);
}

/// engine.killAgent [agent_kill]: the agent ends for good, from any thread -
/// the same end as memory_limit.zig's kill at the agent's limit (GH #418),
/// without the host hook: the host asked. The killed state FIRST, under the
/// agents' lock (the record of an agent whose end began is not reached):
/// every withdrawal of a termination - resumeScripts, the interrupted
/// abort's ends - reads it and leaves the termination in force, and every
/// later entry into the agent's script, callback, checkpoint or engine task
/// refuses a killed agent; then Isolate::TerminateExecution, which any
/// thread may ask (v8-isolate.h), ends the script running now at its next
/// stack check, a microtask checkpoint with it - or no more than a callback
/// in it, so it is asked again (`askWhileItRuns`). An isolate createAgent did
/// not make has no record: its running script is terminated, nothing more. One
/// that waits for its isolate gets none any more (`makeIsolateOf`).
pub fn killAgent(agent: *Agent) void {
    {
        std.Io.Threaded.mutexLockUncancelable(&agents_lock);
        defer std.Io.Threaded.mutexUnlock(&agents_lock);
        if (agents.get(agent)) |record| if (!record.ending and !record.memory_limit.isExceeded()) {
            memory_limit.markKilled(&record.memory_limit);
            if (record.isolate) |isolate| askWhileItRuns(isolate);
        };
    }
    abortRunningScript(agent);
}

/// [agent_kill] V8 is asked for the end of a killed agent again and again, for
/// as long as anything of it still runs: besides the termination that was
/// asked for with the kill, there is an interrupt from now on. V8 handles a
/// termination first and leaves the others for the next check (stack-guard.cc
/// FetchAndClearInterrupts), so `runsAfterItsKill` runs only where one was not
/// enough. The agent's thread, or any under `agents_lock`.
///
/// One is not enough where native code meets it. V8 takes the request back at
/// the check that finds it, and what it throws there goes with the call: a
/// stream's `pull` ended, the stream went on, its next call of V8 cleared what
/// was pending (api-inl.h PrepareForExecutionScope), and the script around it
/// ran on, for ever where its microtasks queue each other (GitHub #1587). Nor
/// is one more there, as the stream's next call met that in a builtin of V8's.
///
/// WebKit's request stays until the VM clears it, and what sends it comes back
/// every millisecond until it was handled (runtime/VMTraps.cpp
/// SignalSender::work, VM::hasTerminationRequest; WebKit 6491640d4cf8, BSD-2:
/// the design, not the code). Gecko's interrupt callback refuses for as long as
/// the worker is to end (dom/workers/WorkerPrivate.cpp InterruptCallback;
/// firefox f10ce310bbb4). Blink asks V8 once (core/workers/worker_thread.cc
/// EnsureScriptExecutionTerminates; chromium 7ff513b735b7).
pub fn askWhileItRuns(isolate: *ffi.Isolate) void {
    ffi.v8_Isolate_RequestInterrupt(isolate, runsAfterItsKill, null);
}

/// How long after an interrupt the next one is asked for.
const ask_again_ms = 1;

/// Something of a killed agent has come to a check of V8's, on its thread. Its
/// script is to end there, or what V8 runs between two microtasks; not a
/// builtin that the host's own code calls as it takes the agent apart, which
/// would fail for nothing.
///
/// The next interrupt is another thread's to ask for: V8 runs one that is asked
/// for here before it goes on, and so without end (isolate.cc
/// InvokeApiInterruptCallbacks).
fn runsAfterItsKill(isolate: *ffi.Isolate, _: ?*anyopaque) callconv(.c) void {
    // Its end has begun, which runs none of its script.
    const record = callbackRecordOf(isolate) orelse return;
    if (record.prepared_scripts != 0 or inMicrotaskCheckpoint(isolate) or ffi.v8_Isolate_HasJavaScriptOnStack(isolate)) ffi.v8_Isolate_TerminateExecution(isolate);
    if (comptime builtin.is_test) record.asked_again_for_test += 1;
    ffi.v8_Platform_CallOnWorkerThread(askAgain, isolate, ask_again_ms);
}

/// On one of V8's own threads. `data` is the isolate that the agent had, and no
/// more than a name here: the agent may have ended by now, and another's isolate
/// may be where its was. What the agents have of it is alive while the lock is
/// held, which `removeAgent` takes before an isolate is disposed. Nobody waits for
/// this call: a process that ends first ends without it.
fn askAgain(data: ?*anyopaque) callconv(.c) void {
    const isolate: *ffi.Isolate = @ptrCast(@alignCast(data.?));
    std.Io.Threaded.mutexLockUncancelable(&agents_lock);
    defer std.Io.Threaded.mutexUnlock(&agents_lock);
    const record = agents.get(isolate) orelse return;
    if (!record.ending and record.memory_limit.isExceeded()) askWhileItRuns(isolate);
}

/// engine.resumeScripts: Isolate::CancelTerminateExecution. V8 also ends the
/// termination by itself once it has unwound past the outermost script (the
/// outermost TryCatch at call depth zero clears it, one inside another hands
/// it on: api.cc, TryCatch::~TryCatch); a termination requested while no
/// script ran stays pending until this.
pub fn resumeScripts(agent: *Agent) void {
    // [memory_limit] Never for a killed agent: its termination is for good.
    if (isKilled(agent)) return;
    ffi.v8_Isolate_CancelTerminateExecution(waiting_agent.existingIsolate(agent) orelse return);
}
// ---- end lane: speed ----

/// engine.requestInterrupt: V8's Isolate::RequestInterrupt, which any thread
/// may call without the isolate's lock (v8-isolate.h: "can be invoked from
/// another thread"). V8 runs the callback on the isolate's thread at the
/// running script's next stack check, or when script next runs; an isolate
/// disposed with a request pending never runs it. The callback has V8's
/// InterruptCallback shape - the isolate is the agent - so nothing is
/// allocated per request.
///
/// An agent with a name of its own (waiting_agent.zig) keeps what was asked, for
/// V8 would call back with the isolate, which the host does not know it by; and
/// one that has no isolate yet asks V8 as it gets one.
pub fn requestInterrupt(agent: *Agent, callback: engine.InterruptCallback, data: ?*anyopaque) void {
    if (waiting_agent.recordNamed(agent) == null) return ffi.v8_Isolate_RequestInterrupt(@ptrCast(agent), @ptrCast(callback), data);
    std.Io.Threaded.mutexLockUncancelable(&agents_lock);
    defer std.Io.Threaded.mutexUnlock(&agents_lock);
    askOf(agents.get(agent) orelse return, .{ .callback = callback, .data = data });
}

/// One more interrupt of `record`'s agent, under `agents_lock`.
fn askOf(record: *AgentRecord, asked: LaterInterrupt) void {
    if (record.ending) return;
    record.interrupts.append(record.allocator, asked) catch return log.err("no memory for an interrupt that was asked of an agent: it does not come", .{});
    if (record.isolate) |isolate| ffi.v8_Isolate_RequestInterrupt(isolate, runInterrupt, null);
}

pub const LaterInterrupt = struct { callback: engine.InterruptCallback, data: ?*anyopaque };

/// engine.requestInterruptLater. An isolate that createAgent did not make has
/// none. (V8's platform has a clock and threads for what comes later, and an
/// isolate has no more.)
pub fn requestInterruptLater(agent: *Agent, callback: engine.InterruptCallback, data: ?*anyopaque, after_ms: u32) void {
    {
        std.Io.Threaded.mutexLockUncancelable(&agents_lock);
        defer std.Io.Threaded.mutexUnlock(&agents_lock);
        const record = agents.get(agent) orelse return;
        if (record.ending) return;
        // No script runs that it could come to, and none that is over by then is
        // to be interrupted.
        if (record.isolate == null) return;
        const waits = record.later_interrupt != null;
        record.later_interrupt = .{ .callback = callback, .data = data };
        if (waits) return;
    }
    ffi.v8_Platform_CallOnWorkerThread(askLater, agent, after_ms);
}

/// As `askAgain`: `data` is no more than a name here.
fn askLater(data: ?*anyopaque) callconv(.c) void {
    std.Io.Threaded.mutexLockUncancelable(&agents_lock);
    defer std.Io.Threaded.mutexUnlock(&agents_lock);
    const record = agents.get(data.?) orelse return;
    const later = record.later_interrupt orelse return;
    record.later_interrupt = null;
    if (record.ending) return;
    if (waiting_agent.recordNamed(record.name) != null) return askOf(record, later);
    ffi.v8_Isolate_RequestInterrupt(record.isolate.?, @ptrCast(later.callback), later.data);
}

/// V8 is between two steps of a script of the agent whose isolate this is, and
/// comes for one of the interrupts that were asked of it (`requestInterrupt`):
/// the first that still waits. The agent's end has them all.
fn runInterrupt(isolate: *ffi.Isolate, _: ?*anyopaque) callconv(.c) void {
    const name, const asked = first: {
        std.Io.Threaded.mutexLockUncancelable(&agents_lock);
        defer std.Io.Threaded.mutexUnlock(&agents_lock);
        const record = agents.get(isolate) orelse return;
        if (record.ending or record.interrupts.items.len == 0) return;
        break :first .{ record.name, record.interrupts.orderedRemove(0) };
    };
    asked.callback(name, asked.data);
}

pub const PausedMessage = enum {
    none,
    runs,
    /// What it ran was aborted, and V8 is asked for that until it is over.
    aborted,
};

/// engine.runInPause (v8_wrapper.cpp LetsInterruptsThrough). An abort in it
/// reaches the script that the message runs, which V8 unwinds to the call that
/// the message made; the script that stands at the breakpoint is below that, and
/// must not hear of it, so the request is withdrawn here.
pub fn runInPause(agent: *Agent, run: *const fn (data: ?*anyopaque) callconv(.c) void, data: ?*anyopaque) void {
    const isolate = waiting_agent.existingIsolate(agent) orelse return run(data); // No script is paused.
    const record = callbackRecordOf(isolate) orelse return ffi.v8_Isolate_RunInPause(isolate, run, data);
    const outer = record.paused_message;
    record.paused_message = .runs;
    ffi.v8_Isolate_RunInPause(isolate, run, data);
    const aborted = record.paused_message == .aborted;
    record.paused_message = outer;
    if (!aborted) return;
    if (comptime @import("builtin").is_test) probeAbortEnded(isolate);
    // [memory_limit] A killed agent's termination is never withdrawn.
    if (record.memory_limit.isExceeded()) return;
    ffi.v8_Isolate_CancelTerminateExecution(isolate);
}

/// engine.scriptsCutShort: 0 for an isolate that createAgent did not make.
pub fn scriptsCutShort(agent: *Agent) u32 {
    const isolate = waiting_agent.existingIsolate(agent) orelse return 0;
    return if (callbackRecordOf(isolate)) |record| record.scripts_cut_short else 0;
}

/// A callback or a checkpoint of the agent did not run to its end, or was not
/// begun, for its host's sake: where a callback's operation says so
/// (protocol_callbacks.zig, `terminated`), at the end of a checkpoint that a
/// termination ended (`onMicrotasksCompleted`), and for each that a killed
/// agent does not begin.
pub fn noteCutShort(record: *AgentRecord) void {
    record.scripts_cut_short +%= 1;
}

/// What ends an interrupt's abort (`AgentRecord.interrupted_abort`).
pub const InterruptedAbort = enum {
    none,
    /// Made in a script: the outermost "clean up after running script"
    /// (`endInterruptedAbortAtCleanUp`), or V8's call-completed callback for
    /// a call made outside one.
    call,
    /// Made in a microtask: the checkpoint's end.
    checkpoint,
};

/// engine.interruptedInMicrotask: one of the agent's queues - the default,
/// or a window agent's - is running a checkpoint.
pub fn interruptedInMicrotask(agent: *Agent) bool {
    const isolate = waiting_agent.existingIsolate(agent) orelse return false;
    // What a client runs at a breakpoint is a script of its own.
    if (callbackRecordOf(isolate)) |record| if (record.paused_message != .none) return false;
    return inMicrotaskCheckpoint(isolate);
}

/// engine.abortInterruptedScript: Isolate::TerminateExecution, ended by
/// Isolate::CancelTerminateExecution at the first moment the interrupted
/// script is over - V8's inspector's design for Runtime.terminateExecution
/// (src/inspector/v8-debugger.cc V8Debugger::terminateExecution,
/// installTerminateExecutionCallbacks and reportTermination; BSD-3,
/// reproduced, not copied). V8 delivers a termination at the next stack check
/// (stack-guard.cc HandleInterrupts fetches its flags once, TERMINATE before
/// API_INTERRUPT), so one asked for at a script's last check would otherwise
/// end whatever script runs next. Inside a microtask checkpoint, the moment is
/// the checkpoint's end (`endInterruptedAbortAfterCheckpoint`). Elsewhere it
/// is the outermost "clean up after running script"
/// (`endInterruptedAbortAtCleanUp`), a script's or a callback's: every script
/// the host runs is called inside a SuppressMicrotaskExecutionScope
/// (v8_RunWithMicrotasksSuppressed), and every callback it invokes too (the
/// call-catching helpers protocol_callbacks calls, whose clean up is
/// cleanUpAfterCallbackCall), which raises V8's call depth itself (api.cc),
/// so the call-completed callback V8's inspector waits for never comes for
/// them - that callback (`endInterruptedAbort`) ends only an abort made in a
/// call outside those. One made while the inspector handles a protocol message
/// ends with that (`beginDispatch`), and one made in what a client runs at a
/// breakpoint with its message (`runInPause`).
pub fn abortInterruptedScript(agent: *Agent) void {
    const isolate = waiting_agent.existingIsolate(agent) orelse return;
    const record = callbackRecordOf(isolate);
    if (record) |r| if (r.paused_message != .none) {
        r.paused_message = .aborted;
        ffi.v8_Isolate_TerminateExecution(isolate);
        if (comptime @import("builtin").is_test) probeAbortAsked(isolate);
        return;
    };
    // The queue whose checkpoint runs - the default, or a window agent's:
    // the abort ends with that checkpoint, and only its microtasks are
    // discarded (and queued again).
    const running: ?*MicrotaskQueueState = if (record) |r| runningQueue(isolate, r) else null;
    if (running) |queue| {
        record.?.interrupted_abort = .checkpoint;
        queue.addCompletedCallback(isolate, endInterruptedAbortAfterCheckpoint);
    } else if (record == null and ffi.v8_Isolate_IsRunningMicrotasks(isolate)) {
        ffi.v8_Isolate_AddMicrotasksCompletedCallback(isolate, endInterruptedAbortAfterCheckpoint, null);
    } else {
        if (record) |r| r.interrupted_abort = .call;
        ffi.v8_Isolate_AddCallCompletedCallback(isolate, endInterruptedAbort);
    }
    ffi.v8_Isolate_TerminateExecution(isolate);
    if (comptime @import("builtin").is_test) probeAbortAsked(isolate);
}

/// A test build's notes on the agent's queue (runtime.gc.TeardownProbe) that
/// an interrupt's abort was asked, and that the script it was asked in is
/// over: how many binding entries that script made in between - more than
/// none while V8 delivers a termination asked for inside an interrupt at the
/// next check, not the one running the interrupt. Called only under
/// `comptime builtin.is_test`, so no other build analyzes them.
fn probeAbortAsked(isolate: *ffi.Isolate) void {
    const queue = (isolate_templates.getTemplateStorage(isolate) orelse return).deferred_teardown orelse return;
    queue.probe.abortAsked();
}

/// `probeAbortAsked`'s other half.
fn probeAbortEnded(isolate: *ffi.Isolate) void {
    const queue = (isolate_templates.getTemplateStorage(isolate) orelse return).deferred_teardown orelse return;
    queue.probe.abortEnded();
}

/// HTML "clean up after running script" emptied the agent's execution
/// context stack (protocol_scripts.cleanUpAfterRunningScript, and a
/// callback's: protocol_callbacks.cleanUpAfterCallbackCall), before its
/// checkpoint: the script an interrupt's abort was made in is over. Its
/// caller has read how it ended; a termination still pending - one that never
/// reached the script, which returned before its next stack check - is
/// withdrawn now, so neither the checkpoint (which a termination in force
/// ends at once, deleting every realm's queued jobs) nor the next script
/// sees it. One that did reach the script V8 has ended as before (hung tab
/// 12 passes without this too); withdrawing it again here is a no-op.
pub fn endInterruptedAbortAtCleanUp(record: *AgentRecord, isolate: *ffi.Isolate) void {
    if (record.interrupted_abort != .call) return;
    record.interrupted_abort = .none;
    if (comptime @import("builtin").is_test) probeAbortEnded(isolate);
    ffi.v8_Isolate_RemoveCallCompletedCallback(isolate, endInterruptedAbort);
    // [memory_limit] A killed agent's termination is never withdrawn.
    if (record.memory_limit.isExceeded()) return;
    ffi.v8_Isolate_CancelTerminateExecution(isolate);
}

/// The host is about to dispatch a protocol message to the agent's inspector
/// (or its console session). Until `endInterruptedAbortAfterDispatch`, which
/// takes what this returns, the scripts it runs are one to an interrupt's
/// abort: a command may run several - Runtime.callFunctionOn the one that
/// declares its function, then the function - and V8's call depth is zero
/// between them, where its call-completed callback would withdraw a termination
/// that the first returned before. The function then ran with nothing left to
/// stop it (GitHub #903).
pub fn beginDispatch(isolate: *ffi.Isolate) bool {
    const record = callbackRecordOf(isolate) orelse return false;
    defer record.dispatching = true;
    return record.dispatching;
}

/// A protocol message the host dispatched to the agent's inspector (or its
/// console session) has been handled: an evaluation it ran is over, and
/// whatever stopped it. `outer` is what `beginDispatch` returned.
///
/// - Its own `timeout` may have ended the checkpoint of its microtasks
///   (InspectorCommandScope in v8_wrapper.cpp; GitHub #803). V8's inspector has
///   withdrawn that termination, and the host microtasks the checkpoint
///   discarded go back in their queue, as after an interrupt's abort.
/// - An interrupt's abort made in it ends here, when nothing ended it before:
///   the call-completed callback leaves it (`beginDispatch`), and no clean up
///   after running script comes - unless the dispatch was nested in script (a
///   session message run while the agent is paused inside one), whose own
///   clean up ends it.
pub fn endInterruptedAbortAfterDispatch(isolate: *ffi.Isolate, outer: bool) void {
    const record = callbackRecordOf(isolate) orelse return;
    record.dispatching = outer;
    if (!ffi.v8_Isolate_IsExecutionTerminating(isolate)) {
        requeueDiscardedMicrotasks(isolate, &record.default_queue);
        var it = record.window_agent_queues;
        while (it) |queue| : (it = queue.next) requeueDiscardedMicrotasks(isolate, &queue.state);
    }
    if (record.interrupted_abort != .call) return;
    if (record.prepared_scripts != 0 or ffi.v8_Isolate_HasJavaScriptOnStack(isolate)) return;
    endInterruptedAbortAtCleanUp(record, isolate);
}

/// The outermost call an interrupt's abort was made in has returned - a
/// call outside the host's scripts, callbacks and dispatches, whose clean
/// ups end theirs (`abortInterruptedScript`). A
/// termination that reached the script is unwinding still - the caller's
/// TryCatch reads it (HasTerminated) and V8 ends it as the outermost TryCatch
/// goes at call depth zero, as for any abort - so it is left alone: cancelling it
/// here would reset that TryCatch before the caller had read it. One that
/// never reached the script (it returned before its next stack check) is
/// only V8's pending request, which CancelTerminateExecution withdraws
/// (StackGuard::ClearTerminateExecution).
fn endInterruptedAbort(isolate: *ffi.Isolate) callconv(.c) void {
    const record = callbackRecordOf(isolate);
    if (record) |r| if (r.dispatching) return;
    ffi.v8_Isolate_RemoveCallCompletedCallback(isolate, endInterruptedAbort);
    if (record) |r| {
        if (r.interrupted_abort != .call) return;
        r.interrupted_abort = .none;
        if (comptime @import("builtin").is_test) probeAbortEnded(isolate);
        // [memory_limit] A killed agent's termination is never withdrawn.
        if (r.memory_limit.isExceeded()) return;
    }
    if (ffi.v8_Isolate_IsExecutionTerminating(isolate)) return;
    ffi.v8_Isolate_CancelTerminateExecution(isolate);
}

/// The checkpoint an interrupt's abort was made in has ended - after
/// `onMicrotasksCompleted`, added before it was. The host microtasks the
/// termination discarded go back in the queue; then the termination is
/// withdrawn - unless the checkpoint ran inside script (a checkpoint the host
/// performed from within a script's call), whose outermost call it ends with.
fn endInterruptedAbortAfterCheckpoint(isolate: *ffi.Isolate, data: ?*anyopaque) callconv(.c) void {
    // The queue whose checkpoint it was (null: an isolate createAgent did not
    // make, whose default queue it was).
    const queue: ?*MicrotaskQueueState = if (data) |raw| @ptrCast(@alignCast(raw)) else null;
    if (queue) |q| q.removeCompletedCallback(isolate, endInterruptedAbortAfterCheckpoint) else ffi.v8_Isolate_RemoveMicrotasksCompletedCallback(isolate, endInterruptedAbortAfterCheckpoint, null);
    const record: ?*AgentRecord = if (queue) |q| q.record else null;
    if (queue) |q| requeueDiscardedMicrotasks(isolate, q);
    if (ffi.v8_Isolate_HasJavaScriptOnStack(isolate)) {
        if (record) |r| r.interrupted_abort = .call;
        ffi.v8_Isolate_AddCallCompletedCallback(isolate, endInterruptedAbort);
        return;
    }
    if (record) |r| {
        r.interrupted_abort = .none;
        if (comptime @import("builtin").is_test) probeAbortEnded(isolate);
        // [memory_limit] A killed agent's termination is never withdrawn.
        if (r.memory_limit.isExceeded()) return;
    }
    ffi.v8_Isolate_CancelTerminateExecution(isolate);
}

/// The host microtasks a terminated checkpoint of `queue` discarded, queued
/// again in it in the order they were first queued: the agent's own
/// bookkeeping - a mutation observer's notify, a custom element reaction's
/// backup queue, a timer's nesting reset - each of which leaves its owner
/// waiting on a flag until it runs. A realm microtask's job is the realm's,
/// not the agent's: V8 deleted it with the queue, as it deleted the realm's
/// promise jobs, and it is dropped rather than queued again (GitHub #658: it
/// was a promise job until then). `dropped` runs no script and ends no realm.
fn requeueDiscardedMicrotasks(isolate: *ffi.Isolate, queue: *MicrotaskQueueState) void {
    var agents_own = queue.discarded;
    queue.discarded = .{};
    var realms_own: std.DoublyLinkedList = .{};
    var it = agents_own.first;
    while (it) |link| {
        it = link.next;
        if (!QueuedMicrotask.of(link).isRealms()) continue;
        agents_own.remove(link);
        realms_own.append(link);
    }
    while (realms_own.popFirst()) |link| dropRealmRecord(QueuedMicrotask.of(link));
    while (agents_own.popFirst()) |link| {
        const queued = QueuedMicrotask.of(link);
        queued.discarded = false;
        queue.add(isolate, queued);
    }
}
