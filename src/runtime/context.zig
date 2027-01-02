//! Runtime Context for WebIDL operations
//!
//! Context is passed to all namespace operations and stored in instances.
//! It provides access to the JavaScript execution environment, logging,
//! and other runtime services.
//!
//! ## Design
//!
//! The Context is a pointer to a ContextData struct that contains:
//! - Logger: For console output (console.log, console.error, etc.)
//! - Engine Context: Opaque pointer to engine-specific context
//! - Allocator: For memory management
//!
//! By using a pointer (`*ContextData`), we keep the Context small (8 bytes)
//! which is important for passing through generated code.
//!
//! ## The engine
//!
//! A ContextData is a realm to the engine protocol (`@import("engine")`,
//! src/runtime/engine_protocol.zig): every engine operation takes one and is
//! dispatched statically to the adapter the build selected. The context
//! itself holds no engine table.
//!
//! ## Usage
//!
//! ```zig
//! const runtime = @import("runtime");
//!
//! // Create context with logger (no engine)
//! var ctx_data = try runtime.ContextData.init(allocator, .{
//!     .colored = true,
//! });
//! defer ctx_data.deinit();
//!
//! const ctx: runtime.Context = &ctx_data;
//!
//! // Use in namespace operations
//! console.log(ctx, "Hello from WebIDL!");
//!
//! // Engine operations take the context as their realm
//! const engine = @import("engine");
//! const exception = try engine.createSimpleException(ctx, .TypeError, "no");
//! ```

const std = @import("std");
const Logger = @import("logger.zig").Logger;
const LoggerConfig = @import("logger.zig").LoggerConfig;
const infra = @import("infra");
const hot = @import("invariant").hot;
const timer_mod = @import("timer.zig");
const native_timer = @import("native_timer.zig");
const BrowserScope = @import("browser_scope.zig").BrowserScope;
const TabScope = @import("tab_scope.zig").TabScope;
const TaskSink = @import("task_sink.zig").TaskSink;

// Realm infrastructure for context type and exposure checking
const realm_mod = @import("realm.zig");
pub const RealmInfo = realm_mod.RealmInfo;
pub const ContextType = realm_mod.ContextType;
pub const Realm = realm_mod.Realm;
pub const Intrinsics = realm_mod.Intrinsics;

// Import event loop for streams and async operations
// Note: This is an optional dependency - event_loop is only needed for async features
const event_loop_mod = @import("event_loop");

// Import storage backend for IndexedDB and Storage Standard
const storage = @import("storage");
const StorageBackend = storage.StorageBackend;
const BackendType = storage.BackendType;

/// Storage configuration for IndexedDB and Storage Standard
///
/// Configures the storage backend selection and parameters.
/// Used by the runtime to initialize storage for the origin.
pub const StorageConfig = struct {
    /// Backend type to use (sqlite, leveldb, memory)
    backend_type: BackendType = .memory,

    /// Base path for storage data (e.g., "/data/storage" or "~/.app/storage")
    /// For memory backend, this is ignored
    data_path: []const u8 = "",

    /// Storage quota in bytes (null = unlimited)
    /// Per WHATWG Storage Standard, this is per-origin quota
    quota_bytes: ?u64 = null,

    /// Enable encryption at rest (requires backend support)
    encryption_enabled: bool = false,

    /// Create default config for testing (in-memory, no quota)
    pub fn forTesting() StorageConfig {
        return .{
            .backend_type = .memory,
            .data_path = "",
            .quota_bytes = null,
        };
    }

    /// Create default config for production (SQLite, reasonable quota)
    pub fn forProduction(data_path: []const u8) StorageConfig {
        return .{
            .backend_type = .sqlite,
            .data_path = data_path,
            .quota_bytes = 50 * 1024 * 1024, // 50MB default quota
        };
    }
};

/// Console state for console namespace operations
///
/// This state is per-context (one instance per ContextData).
/// Stores count maps, timers, and group stack for console operations.
pub const ConsoleState = struct {
    /// Map of labels to counts (for console.count/console.countReset)
    count_map: std.StringHashMap(u32),

    /// Map of labels to start times (for console.time/console.timeLog/console.timeEnd)
    timer_table: std.StringHashMap(i64),

    /// Stack of active groups (for console.group/console.groupCollapsed/console.groupEnd)
    /// Stores indent level as u32
    group_stack: std.ArrayList(u32),

    allocator: std.mem.Allocator,

    const Self = @This();

    pub fn init(allocator: std.mem.Allocator) Self {
        return .{
            .count_map = std.StringHashMap(u32).init(allocator),
            .timer_table = std.StringHashMap(i64).init(allocator),
            .group_stack = .empty,
            .allocator = allocator,
        };
    }

    pub fn deinit(self: *Self, allocator: std.mem.Allocator) void {
        // Free all keys in count_map
        var count_iter = self.count_map.keyIterator();
        while (count_iter.next()) |key| {
            allocator.free(key.*);
        }
        self.count_map.deinit();

        // Free all keys in timer_table
        var timer_iter = self.timer_table.keyIterator();
        while (timer_iter.next()) |key| {
            allocator.free(key.*);
        }
        self.timer_table.deinit();

        self.group_stack.deinit(allocator);
    }

    /// Get current indent level based on group stack depth
    pub fn getIndentLevel(self: *const Self) u32 {
        return @intCast(self.group_stack.items.len);
    }
};

/// What a realm knows about its own activity (lane evt657 round 4, GitHub
/// #657): the answers last found, good while its Browser's activity epoch is
/// still `epoch` (BrowserScope.activity_epoch, which says what moves it).
/// Only "yes" is kept - fully active, may run a callback: a "no" is rare and
/// is found again. Read and filled by dom.document_activity and, for
/// `callbacks_run`, by the engine adapter's callback check; no one else
/// reads it. On the realm's own thread.
pub const ActivityMemo = struct {
    /// The epoch the answers below were found at; 0, which no epoch is,
    /// before the first.
    epoch: u64 = 0,
    /// The realm's global object, when it is a Window whose associated
    /// Document was fully active then; null when that is not known.
    window: ?*anyopaque = null,
    /// The Document of this realm that was fully active then, and its slab
    /// generation; null when that is not known.
    ///
    /// The generation is why the address of a Document freed since is never
    /// believed when a new one takes it: the slab gives a slot a new one with
    /// each object.
    document: ?*anyopaque = null,
    document_generation: u64 = 0,
    /// Whether a callback of this realm might run then: its realm was not
    /// detached, and its Window's Document could still be fully active
    /// (v8 protocol_callbacks.realmRunnable).
    callbacks_run: bool = false,

    /// These answers, emptied when they are not `epoch`'s.
    pub fn at(self: *ActivityMemo, epoch: u64) *ActivityMemo {
        if (self.epoch != epoch) self.* = .{ .epoch = epoch };
        return self;
    }
};

/// `ContextData.relative_clock`: the time since `origin`, coarsened, in ms.
pub const RelativeClock = struct {
    /// The Performance's, which it is the functions' to read.
    origin: *const anyopaque,
    now: *const fn (origin: *const anyopaque) f64,
    /// The time since `origin` in nanoseconds, not coarsened: for who keeps
    /// a moment and tells it later (dom.performance_timeline.momentNow).
    since_origin: *const fn (origin: *const anyopaque) i64,
    /// Where the time origin is on the process's monotonic clock (clock.monotonicNanos), for a global whose clock that is, as nearly every
    /// one's: a moment is then the clock less this, with nobody called (dom.performance_timeline.momentNow). Null for another's.
    on_process_clock: ?*const i128,
    /// Whether the global is cross-origin isolated: which grid a moment is
    /// coarsened to.
    isolated: bool,
};

/// What the client of a tab emulates that a page can tell by the names on its
/// objects (GitHub #145).
pub const Emulates = struct {
    touch: bool = false,
    phone: bool = false,

    pub fn any(self: Emulates) bool {
        return self.touch or self.phone;
    }
};

/// Runtime context data structure
///
/// This struct contains all runtime services: logging, memory management,
/// JS engine integration, and event loop for async operations.
pub const ContextData = struct {
    allocator: std.mem.Allocator,
    logger: Logger,

    /// The engine's own context of this realm, opaque here. Null in a realm that
    /// has none: one made without an engine, one that has ended, and one that
    /// waits for it (`engine_waits`). So this field says only what is there;
    /// whoever needs the engine asks `engineContext`, and whoever asks whether
    /// the realm still stands asks `hasEngine`.
    engine_ctx: ?*anyopaque,

    /// Set in a realm that waits (engine.WindowRealmOptions.waits): makes the
    /// engine's half of it and answers its context, or null when it could not be
    /// made, and the realm waits on. Cleared as it is made, and at the realm's
    /// end.
    engine_waits: ?*const fn (realm: *ContextData) ?*anyopaque = null,

    /// The engine realm that was behind this context has gone - the
    /// collector took it (a detached realm), or the realm ended: set by the
    /// adapter where it clears `engine_ctx`, and never cleared. It tells
    /// such a realm from a context made with no engine (a DOM unit test's):
    /// `hasEngine` is false for both (`engineGone`, `everHadEngine`).
    engine_gone: bool = false,

    /// What ends a task in this realm beyond the microtask checkpoint, when
    /// its event loop does more - a worker's forwards what the worker posted
    /// and schedules its next dispatch. Set by the host that runs the realm;
    /// the engine's `runTaskInRealm` calls it after the task's steps. Null
    /// for a window realm, whose host loop ends its own tasks.
    end_of_task: ?*const fn (realm: *ContextData) void = null,

    /// HTML "report an exception" steps this realm's host owns, for an
    /// exception nothing else reports - one an event listener threw, say. A
    /// worker realm's fires an ErrorEvent at its WorkerGlobalScope and, when
    /// that is not handled, at its Worker with `error` null. Set by the host
    /// that runs the realm (the worker host installs it); null for a window
    /// realm, whose global object reports its own.
    report_exception: ?*const fn (realm: *ContextData, info: *const @import("engine_types.zig").ErrorInfo) void = null,

    /// The worker host that runs this realm (html.worker_host's WorkerHost),
    /// for its hooks above and its own lookups by realm: set as the host
    /// records the realm, cleared as the realm's end begins. Null for any
    /// other realm - a Window's, a ShadowRealm's. It was a per-thread list
    /// of the thread's worker hosts, searched by realm.
    worker_host: ?*anyopaque = null,

    /// The Browser this realm belongs to: its scope, where the Browser's state
    /// lives as supplements (docs/instances.md, rule 2) - its live workers
    /// (html.WorkerRegistry). Set by the host that makes the realm: the
    /// Browser's window realm (browser/Context.zig), a frame its parent's, a
    /// worker realm its owner's. BORROWED: the Browser outlives its realms.
    browser_scope: ?*BrowserScope = null,

    /// The tab this realm belongs to: its scope, where the tab's state lives
    /// (docs/instances.md, rule 2: "a realm will carry its Browser's scope
    /// and its Tab's scope") - session storage, session history, the frame
    /// clock, system visibility and focus. A Window realm's is its Window's
    /// browsing context's tab: set by the Window as its browsing context
    /// becomes final, and released and cleared at the Window's end, so a
    /// realm the engine keeps after its end names no tab. A COUNTED
    /// reference (runtime.TabScope.retain). A worklet's realm has its owner
    /// Window's (html.worklet_host). Null for any other realm - a worker's has
    /// no tab; an isolated world's and a ShadowRealm's are read through their
    /// main or principal realm (`TabScope.ofRealm`).
    tab_scope: ?*TabScope = null,

    /// The navigable that this realm's Window shows (html BrowsingContext),
    /// named while the Window holds it (BrowsingContext.window_holds): set as
    /// the Window takes it and cleared at the Window's end (webidl Window.zig
    /// carryNavigable and dropNavigable), so that who asks where a document is
    /// shown - each step of an update of the rendering, for each document -
    /// has it in one load, as Blink's DOMWindow has its frame
    /// (dom.browser_state.navigableShowing). The navigable may show another
    /// Window by now: whether it shows this one is its to say. Null otherwise,
    /// and in an isolated world's realm: it is looked for among the Browser's
    /// navigables then. Opaque here.
    navigable: ?*anyopaque = null,

    /// [window_agent_microtask_queues] The key of the similar-origin window
    /// agent this realm is in (engine.WindowRealmOptions.agent_cluster, as
    /// the engine resolved it: a frame or popup made with 0 takes its
    /// parent's or creator's): realms with one key share their window
    /// agent's event loop's microtask queue, and its per-agent state the
    /// host keeps (html AgentHost.windowAgent: the mutation observers' and
    /// custom elements'). 0: the engine agent's own - a worker's realm, a
    /// realm made with no window agent, an engine that has one queue per
    /// agent. Set by the adapter as it makes a Window realm or a world realm
    /// of one; a ShadowRealm's is read through its principal realm.
    agent_cluster: u64 = 0,

    /// The host's state for that window agent (html AgentHost.WindowAgent),
    /// cached while this realm's Window holds it - set as the Window is made,
    /// cleared at its end (webidl Window.zig carryWindowAgent and
    /// dropWindowAgent) - so a [CEReactions] call or a mutation finds it in
    /// one load. Null otherwise: the host then finds it by `agent_cluster`.
    /// Opaque here.
    window_agent_state: ?*anyopaque = null,

    /// The open [CEReactions] scopes of that window agent's custom element
    /// reactions stack - of the engine agent's own, for a Window in no window
    /// agent of its own (an opaque origin's) - named while the Window lives: a
    /// [CEReactions] member counts its scope here and is done with it, when
    /// nothing was queued in it (ce_reactions.zig). Null: the stack's owner
    /// finds it.
    reaction_scopes: ?*infra.ReactionScopes = null,

    /// What performance.now() reads in this realm - its global's Performance's
    /// time origin, on that global's clock (HR-Time) - named by the first
    /// reading of it, until the Performance ends: every event's timeStamp is
    /// one (dom.performance_timeline.now).
    relative_clock: ?RelativeClock = null,

    /// The cross-thread inbox of this realm's event loop (runtime.TaskSink):
    /// what another thread posts a task of this realm to - a message for a
    /// port of the realm, a worker's end for a Worker of it. Set with
    /// `event_loop`, from the same loop: the window realm's by
    /// browser/Context.zig, a frame's from its parent, a worker realm's by
    /// its host. BORROWED: a holder that keeps it past a call takes a
    /// reference (`TaskSink.retain`).
    task_sink: ?*TaskSink = null,

    /// The agent this realm belongs to (V8: its isolate), set by the adapter
    /// that created the realm. Operations that enter a realm from outside it
    /// - a task fired from the page's loop into a worker's realm - enter its
    /// agent, which for a worker realm is never the page's.
    agent: ?*@import("engine_types.zig").Agent = null,

    /// The embedder's state for `agent` (engine.hostStateOf: html's
    /// AgentHost for every agent a Browser or worker host makes), cached by
    /// the adapter when it sets `agent`, so the DOM and html read their
    /// agent's state from the realm in one load (dom.agent_hosts.of /
    /// ofOwnAgent) - the agent registry's locked lookup was paid around every
    /// [CEReactions] call before (lane tpc). Opaque here: `engine.HostState`,
    /// which the runtime tier cannot name. BORROWED: the agent - and its
    /// host state, which lives as long as the agent - outlives its realms.
    /// Null for a realm with no agent, or an agent made without host state.
    host_state: ?*anyopaque = null,

    /// The deferred teardown queue of `agent` (engine.deferredTeardownOf),
    /// which each dispatch of an event asks for (dom.refcount_teardown.
    /// queueOf): under the lock of the registry of all agents, until GitHub
    /// #2691. BORROWED, set by the adapter with `agent` and taken off where
    /// that one has none to answer with any more: a host's own queue, once
    /// the agent's end has begun. Null says nothing: then the engine is asked.
    /// Read on the agent's thread.
    deferred_teardown: ?*@import("gc_integration.zig").DeferredTeardown = null,

    /// The storage of dead objects of this realm that are no nodes, for its
    /// next ones (dead_objects.zig): null until one of an interface it keeps
    /// it of dies, and once the realm left its agent. The adapter's wrapper
    /// cache of the realm ends it (engines/v8 plain_object_wrap.zig `close`).
    dead_objects: ?*@import("dead_objects.zig").DeadObjects = null,

    /// Whether this realm's environment settings object is a secure context
    /// (HTML 8.1.3.5), as the host decided it when it asked for the realm
    /// (WindowRealmOptions/WorkerRealmOptions.secure_context). The engine
    /// records it before any interface object is made; a realm made with
    /// false exposes no [SecureContext] construct (WebIDL 3.3.13). Exposure
    /// only: a Window's isSecureContext answers from its document each time
    /// (html.secure_context), and a Window realm reused across in-page loads
    /// keeps this creation answer.
    secure_context: bool = true,

    /// What the tab's client emulated when this realm was made for it
    /// (WindowRealmOptions.emulates): its objects have what a page on such a
    /// device has.
    emulates: Emulates = .{},

    /// The URL this realm's settings object records as its document's (a
    /// Window) or its script's (a worker): the API base URL that fetch, XHR,
    /// WebSocket and module resolution resolve against. Realm state, not
    /// engine state - it used to live in the V8 adapter's context manager.
    /// Owned; set with `setDocumentUrl` when a document is made, and with
    /// `updateDocumentUrl` by a same-document change (history.pushState and
    /// replaceState, a fragment navigation).
    document_url: ?[]u8 = null,

    /// The settings object's creation URL: the URL its document (or worker
    /// script) had when it was made - what `setDocumentUrl` last recorded,
    /// which a same-document change (`updateDocumentUrl`) leaves. The cookie
    /// URL document.cookie and the Cookie Store API use is it (or a creator's,
    /// dom.global_settings.cookieUrlOf); document.open() moves it to the
    /// entry document's (`setCreationUrl`). Owned.
    creation_url: ?[]u8 = null,

    /// For a ShadowRealm's realm, the realm that created it: HTML's
    /// ShadowRealm integration gives a ShadowRealm a synthetic realm settings
    /// object, whose principal realm - followed through ShadowRealms made
    /// inside ShadowRealms - supplies the API base URL, the origin and the
    /// fetch client. Host data, set by the adapter when it registers the
    /// ShadowRealm's context; null for every other realm. BORROWED: a realm's
    /// ContextData is never freed while the process runs.
    ///
    /// Spec: https://github.com/whatwg/html/pull/9893 ("principal realm")
    principal_realm: ?*ContextData = null,

    /// The isolated world this realm is of (engine section 4.2a): 0, the
    /// main world, for every realm but a world realm, whose engine adapter
    /// sets it as it makes the realm and never clears it - so what the
    /// realm's script left behind (an event handler on a page's node) is
    /// still known as that world's after the realm ended, when
    /// engine.worldOf answers the main world for it.
    world: u32 = 0,

    /// The last answers about this realm's activity, with the epoch of its
    /// Browser they were found at (`ActivityMemo`; lane evt657 round 4).
    activity: ActivityMemo = .{},

    console_state: ConsoleState,

    /// Of a worker's realm, who hears what the browser says in its console: a
    /// `dom.console_messages.Listener`, set and taken back by its DevTools on
    /// the worker's thread. Null for nobody, and for a Window, whose Browser
    /// has one for all its pages.
    console_listener: ?*const anyopaque = null,

    /// Event loop for async operations (streams, promises, etc.)
    /// Optional - only needed for async features like ReadableStream
    event_loop: ?event_loop_mod.EventLoop,

    /// Timer interface for setTimeout/clearTimeout (AbortSignal.timeout, etc.)
    /// Optional - only available with engines that support timers (V8+libuv)
    timer: ?timer_mod.TimerInterface,

    /// Storage backend for IndexedDB and Storage Standard
    /// Optional - only needed for IndexedDB, localStorage, sessionStorage, etc.
    storage_backend: ?*StorageBackend,

    /// Storage configuration
    storage_config: StorageConfig,

    /// V8 wrapper cache (optional, only used with V8 engine)
    /// Maintains 1:1 mapping between Zig instances and V8 wrappers for identity
    _v8_wrapper_cache_storage: ?*anyopaque,

    /// Realm information for this context
    /// Identifies execution environment (Window, Worker, etc.)
    /// Used for WebIDL [Exposed] attribute checking
    realm_info: RealmInfo,

    /// Full Realm object for cross-realm support
    /// Contains V8 context, intrinsics, and global object references.
    /// Optional - only set for contexts that need cross-realm functionality.
    /// This enables proper cross-realm TypeError throwing, object creation, etc.
    realm: ?*Realm,

    /// HTML "report an exception" step 6: whether this realm's global is in
    /// error reporting mode (html.report_exception) - the global's own flag,
    /// set while an error event fires at it. It was eight process-wide slots
    /// shared by every Browser, and a global nested ninth went unguarded.
    in_error_reporting_mode: bool = false,

    /// The realm made an event target before: its Browser's table of them is
    /// there and knows its scope (EventTarget's `noteScope`, whose own it is).
    event_targets_noted: bool = false,

    /// The window operations this Window realm's timers and animation frames
    /// run (engine.installWindowOperations: the host's steps behind
    /// setTimeout and the rest), recorded by the engine adapter: a page's
    /// realm installs them, and a frame's or a popup's takes its parent's
    /// when it is made. BORROWED (the host's table, which outlives every
    /// realm); null for any other realm, and from the realm's end on. It was
    /// one per thread, ended by whichever realm installed it last.
    window_operations: ?*const @import("engine_types.zig").WindowOperations = null,

    /// HTML 8.6: this global's map of active timers, by the id script holds -
    /// "each object that implements WindowOrWorkerGlobalScope has a map of
    /// active timers". Its values are the host's timer records, typed by the
    /// host that runs the global's timers (browser/Context.zig for a Window),
    /// which frees each one and empties the map when the global's timers
    /// are cleared; its storage is `allocator`'s and goes with the realm
    /// (or sooner, when the host gives it back). It was one map per thread,
    /// every Window's timers in it.
    active_timers: native_timer.TimerIdMap(*anyopaque) = .empty,

    /// The next id this global's timer initialization steps give out (HTML
    /// 8.6 step 2: "an implementation-defined integer that is greater than
    /// zero and does not already exist in global's map of active timers"):
    /// each global counts its own from 1, wrapping past the greatest `long`
    /// - as Blink's DOMTimerCoordinator, Gecko's TimeoutManager and WebKit's
    /// ScriptExecutionContext count per global, and a worker's global here
    /// does (html.worker_host takeTimerId).
    next_timer_id: i32 = 1,

    /// The realm's own platform objects of each kind that something must
    /// reach as a whole - HTML "destroy a document" step 5's MessagePorts,
    /// "abort a document"'s fetches - each list kept by the object's owner
    /// (`objects`), holding objects of this realm only, on its thread. Their
    /// storage is `allocator`'s, given back when a list empties and at the
    /// realm's end. They were one list per THREAD, filtered by realm.
    object_lists: [object_kind_count]ObjectList = @splat(.{}),

    /// A Window's HTML "run steps after a timeout" entries of its map of
    /// active timers, linked in no order (browser/Context.zig StepTimer:
    /// AbortSignal.timeout()'s): held with its timers while its document is
    /// inactive, cleared with them.
    timeout_steps: std.DoublyLinkedList = .{},

    /// The text a member of one of this realm's objects makes for its answer
    /// (`memberText`): its storage stays for the next.
    member_text: std.ArrayListUnmanaged(u8) = .empty,

    const Self = @This();

    /// Where a member that must make its answer's text - a computed value, a
    /// declaration block serialized - writes it, empty, to grow by
    /// `allocator`: the answer is the list's own bytes, BORROWED
    /// (DOMString.initInterned). The binding makes script's String of them
    /// before anything else of the realm runs, and nothing else may keep them:
    /// the next member that asks writes over them. Each such answer was a list
    /// grown, a block of its own and both freed (GitHub #598). For a function
    /// only a binding calls (webidl/codegen/held_results.zig); native code
    /// takes a text that is its own.
    pub fn memberText(self: *Self) *std.ArrayListUnmanaged(u8) {
        // A long one is not kept for the realm's life.
        if (self.member_text.capacity > member_text_kept) self.member_text.clearAndFree(self.allocator) else self.member_text.clearRetainingCapacity();
        return &self.member_text;
    }

    const member_text_kept = 4096;

    /// The kinds of a realm's own object lists (`object_lists`).
    pub const ObjectKind = RealmObjectKind;

    /// The realm's own list of objects of `kind`, OWNED by the realm: one
    /// comes with `addObject` and goes with `forgetObject`.
    pub fn objects(self: *Self, kind: ObjectKind) *const std.ArrayListUnmanaged(*anyopaque) {
        return &self.object_lists[@backingInt(kind)].items;
    }

    /// Whether `object` is on the realm's list of `kind`: an owner that names one that may have ended asks before it reads it.
    pub fn hasObject(self: *const Self, kind: ObjectKind, object: *const anyopaque) bool {
        return self.object_lists[@backingInt(kind)].has(object);
    }

    /// Add `object`, which is not on it, to the realm's list of `kind`.
    pub fn addObject(self: *Self, kind: ObjectKind, object: *anyopaque) std.mem.Allocator.Error!void {
        try self.object_lists[@backingInt(kind)].add(self.allocator, object);
    }

    /// Take `object` out of the realm's list of `kind`, if it is there - the
    /// list's order is not kept. The list's storage goes with its last
    /// object, so a realm that ended holds none.
    pub fn forgetObject(self: *Self, kind: ObjectKind, object: *anyopaque) void {
        self.object_lists[@backingInt(kind)].forget(self.allocator, object);
    }

    /// `addObject` for a kind whose objects each keep their own place in the
    /// list: which that is. Every change of it is told to the object that
    /// moved (`forgetObjectAt`), so none is looked for.
    pub fn addObjectWithPlace(self: *Self, kind: ObjectKind, object: *anyopaque) std.mem.Allocator.Error!u32 {
        const items = &self.object_lists[@backingInt(kind)].items;
        const place: u32 = @intCast(items.items.len);
        try items.append(self.allocator, object);
        return place;
    }

    /// Take the object at `place` out of the realm's list of `kind`, whose
    /// objects keep their places: the last one goes there, and `movedTo` tells
    /// it. The storage goes with the last object, as in `forgetObject`.
    pub fn forgetObjectAt(self: *Self, kind: ObjectKind, place: u32, comptime movedTo: fn (object: *anyopaque, place: u32) void) callconv(hot) void {
        const items = &self.object_lists[@backingInt(kind)].items;
        _ = items.swapRemove(place);
        if (place < items.items.len) return movedTo(items.items[place], place);
        if (items.items.len == 0) items.clearAndFree(self.allocator);
    }

    /// Every object leaves the realm's list of `kind`.
    pub fn forgetObjects(self: *Self, kind: ObjectKind) void {
        self.object_lists[@backingInt(kind)].deinit(self.allocator);
    }

    /// Objects in no order, of which one goes in as many steps however many
    /// there are (GitHub #892): a page's ports go when the collector takes
    /// them, or all at its end, and each was searched for among the others.
    const ObjectList = struct {
        items: std.ArrayListUnmanaged(*anyopaque) = .empty,
        /// Where each of many is.
        places: ?*infra.AddressPlaces = null,

        fn add(self: *ObjectList, allocator: std.mem.Allocator, object: *anyopaque) std.mem.Allocator.Error!void {
            try self.items.append(allocator, object);
            infra.AddressPlaces.added(&self.places, allocator, *anyopaque, self.items.items, 0, addressOf);
        }

        fn has(self: *const ObjectList, object: *const anyopaque) bool {
            if (self.places) |places| return places.has(@intFromPtr(object));
            for (self.items.items) |item| if (item == object) return true;
            return false;
        }

        fn forget(self: *ObjectList, allocator: std.mem.Allocator, object: *anyopaque) void {
            const place = if (self.places) |places|
                places.take(addressOf(object)) orelse return
            else
                std.mem.indexOfScalar(*anyopaque, self.items.items, object) orelse return;
            _ = self.items.swapRemove(place);
            if (self.items.items.len == 0) return self.deinit(allocator);
            if (place == self.items.items.len) return;
            if (self.places) |places| places.moved(addressOf(self.items.items[place]), place);
        }

        fn deinit(self: *ObjectList, allocator: std.mem.Allocator) void {
            infra.AddressPlaces.forget(&self.places, allocator);
            self.items.clearAndFree(allocator);
        }

        fn addressOf(object: *anyopaque) usize {
            return @intFromPtr(object);
        }
    };

    /// Context initialization options
    pub const Options = struct {
        /// Logger configuration
        colored: bool = true,
        show_timestamp: bool = false,
        show_labels: bool = false,

        /// JS engine context (V8 Isolate, JSC VM, etc.)
        /// This is an opaque pointer to the engine-specific context
        engine_ctx: ?*anyopaque = null,

        /// Event loop for async operations
        /// Optional - only needed for async features like streams, promises
        /// If not provided, async operations will fail with error.NoEventLoop
        event_loop: ?event_loop_mod.EventLoop = null,

        /// Timer interface for setTimeout/clearTimeout
        /// Optional - only needed for AbortSignal.timeout() and similar APIs
        /// If not provided, timer operations will return error.NoTimerSupport
        timer: ?timer_mod.TimerInterface = null,

        /// Storage backend for IndexedDB and Storage Standard
        /// Optional - only needed for storage APIs
        /// If not provided, storage operations will return error.NoStorageBackend
        storage_backend: ?*StorageBackend = null,

        /// Storage configuration
        /// Default is memory backend with no quota (for testing)
        storage_config: ?StorageConfig = null,

        /// Realm information for this context
        /// Defaults to unknown (for testing)
        realm_info: ?RealmInfo = null,

        /// Full Realm object for cross-realm support
        /// Optional - only needed for multi-context scenarios (iframes, etc.)
        realm: ?*Realm = null,
    };

    /// Initialize a new runtime context
    pub fn init(allocator: std.mem.Allocator, options: Options) !Self {
        const logger = Logger.init(allocator, .{
            .colored = options.colored,
            .show_timestamp = options.show_timestamp,
            .show_labels = options.show_labels,
        });

        return .{
            .allocator = allocator,
            .logger = logger,
            .engine_ctx = options.engine_ctx,
            .console_state = ConsoleState.init(allocator),
            // The host's event loop, or none (async operations then fail).
            .event_loop = options.event_loop,
            .timer = options.timer,
            .storage_backend = options.storage_backend,
            .storage_config = options.storage_config orelse StorageConfig.forTesting(),
            ._v8_wrapper_cache_storage = null, // Initialized later via initV8WrapperCache
            .realm_info = options.realm_info orelse RealmInfo.forTesting(),
            .realm = options.realm,
        };
    }

    /// The Browser whose platform objects this realm makes (`Instance.init`):
    /// its own `browser_scope`; a ShadowRealm's, its principal realm's (as
    /// its settings follow the principal realm); for a realm no Browser
    /// made, the standalone scope (runtime.initializeRuntime), if any.
    pub fn browserScope(self: *const Self) ?*BrowserScope {
        var realm: ?*const Self = self;
        while (realm) |r| : (realm = r.principal_realm) {
            if (r.browser_scope) |scope| return scope;
        }
        return BrowserScope.standalone();
    }

    /// Whether this realm exposes the testing APIs - the constructs codegen
    /// marks `testing_only`, the TestUtils Standard's TestUtils namespace
    /// (GitHub #601): its Browser's switch (`BrowserScope.test_utils`, from
    /// BrowserConfig.enable_test_utils; a Profile-hosted worker's, its
    /// Profile's). The Standard's section 3 lets them be enabled only in a
    /// testing configuration, so a realm with no Browser answers false - the
    /// default is the safe answer. Every engine adapter asks it as it
    /// installs a realm's namespaces (docs/engine-protocol.md).
    pub fn exposesTestUtils(self: *const Self) bool {
        const scope = self.browserScope() orelse return false;
        return scope.test_utils;
    }

    /// WebDriver's webdriver-active flag, for this realm's Browser
    /// (`BrowserScope.automation_holds`); false for a realm with none.
    pub fn isUnderRemoteControl(self: *const Self) bool {
        const scope = self.browserScope() orelse return false;
        return scope.automation_holds != 0;
    }

    /// Deinitialize context and cleanup resources
    pub fn deinit(self: *Self) void {
        // NOTE: V8 wrapper cache cleanup is handled by context_manager
        // before calling this function (to avoid circular module dependencies)

        self.clearDocumentUrl();
        self.console_state.deinit(self.allocator);
        self.logger.deinit();
        // Its timers' records and its objects are their owners', gone by now;
        // what is left is the storage of the realm's own tables.
        self.active_timers.deinit(self.allocator);
        for (&self.object_lists) |*list| list.deinit(self.allocator);
        self.member_text.deinit(self.allocator);
    }

    /// The URL this realm records for its document (or worker script), if any.
    pub fn documentUrl(self: *const Self) ?[]const u8 {
        return self.document_url;
    }

    /// The settings object's creation URL, if any (`creation_url`).
    pub fn creationUrl(self: *const Self) ?[]const u8 {
        return self.creation_url;
    }

    /// Record `url` as the URL of a document (or worker script) made in this
    /// realm: its document URL and its creation URL, replacing any before.
    /// A same-document change is `updateDocumentUrl`.
    pub fn setDocumentUrl(self: *Self, url: []const u8) !void {
        const copy = try self.allocator.dupe(u8, url);
        errdefer self.allocator.free(copy);
        const creation = try self.allocator.dupe(u8, url);
        self.clearDocumentUrl();
        self.document_url = copy;
        self.creation_url = creation;
    }

    /// A same-document change of the document's URL (history.pushState and
    /// replaceState, a fragment navigation): the document URL only - the
    /// creation URL stays the one the document was made with.
    pub fn updateDocumentUrl(self: *Self, url: []const u8) !void {
        const copy = try self.allocator.dupe(u8, url);
        if (self.document_url) |old| self.allocator.free(old);
        self.document_url = copy;
    }

    /// Set the creation URL alone (document.open(): the cookie URL becomes
    /// the entry document's).
    pub fn setCreationUrl(self: *Self, url: []const u8) !void {
        const copy = try self.allocator.dupe(u8, url);
        if (self.creation_url) |old| self.allocator.free(old);
        self.creation_url = copy;
    }

    /// Forget the recorded document URL and creation URL, freeing them.
    pub fn clearDocumentUrl(self: *Self) void {
        if (self.document_url) |url| self.allocator.free(url);
        self.document_url = null;
        if (self.creation_url) |url| self.allocator.free(url);
        self.creation_url = null;
    }

    /// Get V8 wrapper cache storage (returns null if not initialized)
    ///
    /// This is used by template_registry.wrapInstanceAsV8Object to access the cache.
    /// The cache is initialized and cleaned up by context_manager.
    pub fn getV8WrapperCacheStorage(self: *Self) ?*anyopaque {
        return self._v8_wrapper_cache_storage;
    }

    /// Set V8 wrapper cache storage (called by context_manager during init)
    ///
    /// This is an internal method used by context_manager to inject the cache.
    pub fn setV8WrapperCacheStorage(self: *Self, cache_storage: *anyopaque) void {
        self._v8_wrapper_cache_storage = cache_storage;
    }

    /// Clear V8 wrapper cache storage (called by context_manager during cleanup)
    ///
    /// This is an internal method used by context_manager.
    pub fn clearV8WrapperCacheStorage(self: *Self) void {
        self._v8_wrapper_cache_storage = null;
    }

    /// Whether an engine realm is behind this context: false for a context
    /// made without one (the DOM's unit tests), and for a realm the adapter
    /// has retired. True in a realm that waits: whoever asks the engine for
    /// anything in it finds it.
    pub fn hasEngine(self: *const Self) bool {
        return self.engine_ctx != null or self.engine_waits != null;
    }

    /// Whether the realm waits for the engine's half of it: no script has run in
    /// it, no object of it has a wrapper, and nothing of it listens or holds a
    /// value of a script's. For who can do with less then.
    pub fn waitsForEngine(self: *const Self) bool {
        return self.engine_waits != null;
    }

    /// The engine's context of this realm, made now if the realm waited for it.
    /// Null in a realm without an engine, in one that has ended, and when it
    /// could not be made. The way to it for all that need it, so that nobody has
    /// to know that a realm can wait. Not while the collector runs, and not in a
    /// realm's end: `engine_ctx` says there what is left.
    pub fn engineContext(self: *Self) callconv(hot) ?*anyopaque {
        return self.engine_ctx orelse self.makeEngine();
    }

    noinline fn makeEngine(self: *Self) ?*anyopaque {
        @branchHint(.cold);
        const make = self.engine_waits orelse return null;
        return make(self);
    }

    /// Whether this context HAD an engine realm that is gone now - taken by
    /// the collector, or ended. No wrapper is made for an object of such a
    /// realm any more. False for a live realm, and for a context made with
    /// no engine.
    pub fn engineGone(self: *const Self) bool {
        return self.engine_gone;
    }

    /// Whether an engine realm is behind this context or was: the question of
    /// an object's END (`deinit`, `deinitOwn`), where the answer says who
    /// frees something. An object of a context with an engine may have got a
    /// wrapper, and what has one is its record's to end - also once the engine
    /// has gone: the end of a realm that the collector took ends the records
    /// it left, each object's before or after those it made. Only in a context
    /// that never had an engine has nothing one. `hasEngine` answers false for
    /// both, so an end that frees by it frees what was freed (DataTransfer's
    /// lists; `zig build lint-impls` refuses it there). An end that only wants
    /// its edges gone need ask nothing: engine.forgetTracedChild answers for
    /// every context.
    pub fn everHadEngine(self: *const Self) bool {
        return self.hasEngine() or self.engine_gone;
    }

    /// Get the JS engine context (opaque pointer to V8 Isolate, JSC VM, etc.)
    pub fn getEngineContext(self: *Self) ?*anyopaque {
        return self.engineContext();
    }

    /// Get the JS engine context as a specific type (type-safe cast)
    ///
    /// This is a convenience method for getting the engine context as a typed pointer,
    /// avoiding the need for @ptrCast(@alignCast(...)) at call sites.
    ///
    /// Usage:
    /// ```zig
    /// const v8_ctx = ctx.getEngineContextAs(v8_engine.ffi.Context) orelse return error.NoEngineContext;
    /// ```
    pub fn getEngineContextAs(self: *Self, comptime T: type) ?*T {
        const ptr = self.engineContext() orelse return null;
        return @ptrCast(@alignCast(ptr));
    }

    /// Get the allocator for this context
    pub fn getAllocator(self: *const Self) std.mem.Allocator {
        return self.allocator;
    }

    /// Check if this context has an event loop
    pub fn hasEventLoop(self: *const Self) bool {
        return self.event_loop != null;
    }

    /// Get the event loop (returns error if not available)
    pub fn getEventLoop(self: *const Self) !event_loop_mod.EventLoop {
        return self.event_loop orelse error.NoEventLoop;
    }

    /// Get optional event loop
    pub fn getOptionalEventLoop(self: *const Self) ?event_loop_mod.EventLoop {
        return self.event_loop;
    }

    /// Check if this context has timer support
    pub fn hasTimer(self: *const Self) bool {
        return self.timer != null;
    }

    /// Get the timer interface (returns error if not available)
    pub fn getTimer(self: *const Self) timer_mod.TimerError!timer_mod.TimerInterface {
        return self.timer orelse timer_mod.TimerError.NoTimerSupport;
    }

    /// Get optional timer interface
    pub fn getOptionalTimer(self: *const Self) ?timer_mod.TimerInterface {
        return self.timer;
    }

    /// Set the timer interface (called by external code during setup)
    ///
    /// This allows setting timer support after context creation,
    /// useful when the timer manager is created separately.
    pub fn setTimer(self: *Self, timer_interface: timer_mod.TimerInterface) void {
        self.timer = timer_interface;
    }

    /// Check if this context has storage backend support
    pub fn hasStorageBackend(self: *const Self) bool {
        return self.storage_backend != null;
    }

    /// Get the storage backend (returns error if not available)
    pub fn getStorageBackend(self: *const Self) error{NoStorageBackend}!*StorageBackend {
        return self.storage_backend orelse error.NoStorageBackend;
    }

    /// Get optional storage backend
    pub fn getOptionalStorageBackend(self: *const Self) ?*StorageBackend {
        return self.storage_backend;
    }

    /// Get the storage configuration
    pub fn getStorageConfig(self: *const Self) StorageConfig {
        return self.storage_config;
    }

    /// Set the storage backend (called by external code during setup)
    ///
    /// This allows setting storage backend after context creation,
    /// useful when the backend is created separately.
    pub fn setStorageBackend(self: *Self, backend: *StorageBackend) void {
        self.storage_backend = backend;
    }

    /// Set the storage configuration
    pub fn setStorageConfig(self: *Self, config: StorageConfig) void {
        self.storage_config = config;
    }

    // ========================================================================
    // Realm and Context Type Methods
    // ========================================================================

    /// Get the realm info for this context
    pub fn getRealmInfo(self: *const Self) RealmInfo {
        return self.realm_info;
    }

    /// Check if this is a Window context
    pub fn isWindow(self: *const Self) bool {
        return self.realm_info.isWindow();
    }

    /// Check if this is any Worker context (Dedicated, Shared, or Service)
    pub fn isWorker(self: *const Self) bool {
        return self.realm_info.isWorker();
    }

    /// Check if this is a Worklet context
    pub fn isWorklet(self: *const Self) bool {
        return self.realm_info.isWorklet();
    }

    // ========================================================================
    // Full Realm Access (Cross-Realm Support)
    // ========================================================================

    /// Check if this context has a full Realm object
    ///
    /// Returns true if cross-realm functionality is available.
    pub fn hasRealm(self: *const Self) bool {
        return self.realm != null;
    }

    /// Get the full Realm object
    ///
    /// Returns the Realm for cross-realm operations (creating errors,
    /// objects in correct realm, etc.), or null if not available.
    pub fn getRealm(self: *const Self) ?*Realm {
        return self.realm;
    }

    /// Set the Realm object
    ///
    /// Called during context setup to associate a Realm with this context.
    pub fn setRealm(self: *Self, realm: *Realm) void {
        self.realm = realm;
        // Sync realm_info with the realm's info
        self.realm_info = realm.info;
    }

    /// Clear the Realm object
    ///
    /// Called during cleanup. Does NOT deinit the Realm - that must be
    /// done separately by the owner.
    pub fn clearRealm(self: *Self) void {
        self.realm = null;
    }
};

/// Runtime context - pointer to ContextData
///
/// This is what gets passed to all namespace operations.
/// By keeping it as a simple pointer, we maintain small size and
/// compatibility with generated code.
/// The kinds of a realm's own object lists (`ContextData.object_lists`), each
/// its owner's.
pub const RealmObjectKind = enum {
    /// MessagePort (webidl impl): every port of the realm, from its creation
    /// to its end - "destroy a document" disentangles them. Each keeps its
    /// place (`addObjectWithPlace`).
    message_ports,
    /// WebSocket (webidl impl): every socket of the realm not yet freed.
    web_sockets,
    /// fetch() (WindowOrWorkerGlobalScope impl): the calls in flight.
    fetch_calls,
    /// XMLHttpRequest (webidl impl): its send()s' fetches in flight.
    xhr_fetches,
    /// html.script_execution: classic script fetches not yet delivered.
    classic_script_fetches,
    /// html.style_sheet_loading: style sheet and font loads in flight.
    style_sheet_loads,
    /// html.style_sheet_loading: those of them that insertRule()'s @import rules started, which no element knows of.
    inserted_import_loads,
    /// html.icon_loading: top-level document icon loads in flight or tracked.
    icon_loads,
    /// Worker (webidl impl): every Worker object of the realm, from its
    /// construction to its end - its owner's end terminates its worker and
    /// ends its pending activity.
    dedicated_workers,
    /// SharedWorker (webidl impl): every SharedWorker object of the realm,
    /// from its construction to its end - its global's end ends its pending
    /// activity.
    shared_workers,
    /// FileReader (webidl impl): the realm's FileReaders with a read in
    /// flight, from the read method to the read's end - its global's
    /// teardown terminates each and ends its pending activity.
    file_reader_reads,
    /// html.script_parse: scripts that the speculative parser fetched and
    /// another thread parses, until an element's fetch takes one or the
    /// document has been parsed.
    scripts_parsed_ahead,
};
/// How many kinds of object list a realm keeps.
const object_kind_count = @typeInfo(RealmObjectKind).@"enum".field_names.len;

pub const Context = *ContextData;

/// Null context helper for testing
///
/// Creates a minimal context without a JS engine.
/// Uses unknown context type (for testing).
/// Useful for testing WebIDL implementations in isolation.
pub fn createNullContext(allocator: std.mem.Allocator) !ContextData {
    return ContextData.init(allocator, .{
        .colored = false,
        .engine_ctx = null,
        .realm_info = RealmInfo.forTesting(),
    });
}
