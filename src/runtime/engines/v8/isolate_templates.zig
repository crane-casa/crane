//! V8 Isolate-Local Template Storage
//!
//! An isolate's FunctionTemplates, kept in one of V8's embedder data slots -
//! the isolate's own, as Blink keeps its templates in V8PerIsolateData
//! (`isolate->GetData(gin::kEmbedderBlink)`). Nothing of another isolate
//! reaches them, and they go with their isolate (`cleanupTemplateStorage`,
//! before it is disposed).
//!
//! ## Slot Usage
//!
//! - Slot 0: IsolateAllocator (see isolate_allocator.zig)
//! - Slot 1: IsolateTemplates (this module)
//! - Slot 2: v8_wrapper.cpp's per-isolate data
//! - Slot 3: the innermost binding catch scope (v8_wrapper.cpp)
//!
//! ## One isolate's, on its thread
//!
//! Agents live on several threads (every Browser and every worker has its
//! own, docs/instances.md), and an isolate is used by one thread at a time:
//! its storage is read and written there, without a lock. The template
//! registry (template_registry.zig) was a process-wide table of every
//! isolate's templates under a mutex, and a process-wide generation counter
//! that EVERY agent's end bumped threw away every OTHER isolate's storage -
//! a worker's end on its own thread made the page's next iterator from a new
//! template, so its prototype was not the realm's (instances B2,
//! tests/v8/agent_templates_isolation_test.zig).

const std = @import("std");
const hot = @import("invariant").hot;
const v8 = @import("ffi.zig");
const builtin = @import("builtin");
const runtime = @import("runtime");

const log = std.log.scoped(.call_roots);

/// Embedder data slot for template storage
/// V8 allows storing arbitrary data per-isolate using slot indices
/// Slot 0 is used by isolate_allocator.zig for allocator storage
// All four of V8's isolate data slots are taken: 0 isolate_allocator.zig, 1 this storage (which also carries the agent's deferred teardown queue for dom_algorithm.zig), 2 v8_wrapper.cpp kIsolateDataSlot, 3 v8_wrapper.cpp kBindingCatchScopeSlot - add a field here, never a slot.
pub const TEMPLATE_SLOT: c_int = 1;

/// A registered interface: the template its objects are made from, and its
/// place in the isolate's registration order - 0 for the first interface
/// registered, kept when the interface registers again. A wrap reads it with
/// the template and asks its realm one bit for it
/// (context_manager.InterfaceObjects): has this realm built the interface
/// object yet?
pub const Registered = struct {
    template: *v8.FunctionTemplate,
    index: u16,
};

/// The isolate's registered interfaces by name, hashed by the interface's key
/// (runtime.interfaceKey), which a vtable carries: a wrap finds its
/// interface's with no string hashed (`registeredFor`; lane node650).
pub const RegisteredByName = std.HashMapUnmanaged([]const u8, Registered, NameHash, std.hash_map.default_max_load_percentage);

const NameHash = struct {
    pub fn hash(_: NameHash, name: []const u8) u64 {
        return spread(runtime.interfaceKey(name));
    }

    pub fn eql(_: NameHash, a: []const u8, b: []const u8) bool {
        return std.mem.eql(u8, a, b);
    }

    /// The map takes a slot from a hash's low bits and a mark from its high
    /// ones: a key's 32 bits are spread over both.
    fn spread(key: u32) u64 {
        return @as(u64, key) *% 0x9E3779B97F4A7C15;
    }
};

/// The registration in `storage` of the interface whose vtable is `vtable`.
pub fn registeredFor(storage: *const IsolateTemplates, vtable: *const runtime.VTable) ?Registered {
    if (vtable.interface_key == 0) return storage.registered.get(vtable.name);
    const ByVTable = struct {
        pub fn hash(_: @This(), wanted: *const runtime.VTable) u64 {
            return NameHash.spread(wanted.interface_key);
        }

        // The registered name is the interface's own literal, as the
        // vtable's is: the same bytes unless two copies of it were made.
        pub fn eql(_: @This(), wanted: *const runtime.VTable, name: []const u8) bool {
            return wanted.name.len == name.len and (wanted.name.ptr == name.ptr or std.mem.eql(u8, wanted.name, name));
        }
    };
    return storage.registered.getAdapted(vtable, ByVTable{});
}

/// THE CALL ROOTS (lane seq1, GitHub #505, [ruling seq1-4]): the Globals of
/// the platform objects the binding calls on the agent's stack reached
/// through a property read or an iteration - a dictionary member, a sequence
/// element, a record value, a union arm of one - each kept until the call
/// that converted it returns.
///
/// Such a value converts to the `*Instance` its wrapper holds, and the Global
/// its Get made was released at once (`interface.argHandleIsCopied`). Its
/// wrapper then lived only while script still reached it, and a later
/// conversion of the same call - a getter, a toString, an iterator's next() -
/// can drop that last reference and collect. The collection found the
/// wrapper dead: a requested one finalized the instance in the middle of the
/// call, and every one took the values the instance keeps on traced edges
/// from its wrapper (engine.traceValue, engine.traceChild). A direct argument
/// never had the problem: V8's argument slots root it until the callback
/// returns.
///
/// The three engines keep what a call converted alive for the call: Blink by
/// scanning the stack, where a converted interface argument is a raw `T*` and
/// a sequence a `HeapVector<Member<T>>` (Chromium 8e4f21eb5e, bindings/core/
/// v8/native_value_traits_impl.h:824-827; V8's `gc()` runs with
/// StackState::kMayContainHeapPointers, src/extensions/gc-extension.cc
/// InvokeGC); Gecko by holding a strong reference, since "Sequence and
/// dictionary members ... have to hold a strong ref to the thing being passed
/// down" (firefox 887ab0a342, dom/bindings/Codegen.py:6801-6810,
/// OwningNonNull<T>); WebKit by a Ref<T> in the converted value (4e7a0cf76a,
/// bindings/IDLTypes.h:196 IDLWrapper<T> : IDLType<Ref<T>>,
/// bindings/js/JSDOMConvertInterface.h:77). Crane keeps the Global the
/// conversion already made - Boehm's remedy for an object a native frame
/// still uses ("Destructors, Finalizers, and Synchronization", POPL 2003,
/// section 3.4: keep it reachable for the call).
///
/// A stack, like V8's HandleScopes: each binding frame marks where it began
/// (`enter`) and releases what was kept above its mark when it returns
/// (`leave`), so nested calls nest. One per agent, on its thread, no lock.
///
/// THE HAND-OFF ROOTS (lane wedge1, GitHub #604, [rulings wedge1-2,
/// wedge1-3]). The same stack keeps what native code HANDS to script: the
/// platform object a native algorithm passes to a callback as `this` or an
/// argument (protocol_callbacks: every listener call, every reaction, every
/// observer's `this`) is kept until the frame below the callback returns -
/// the binding call that ran the algorithm, or the host's native frame
/// (engine.enterNativeFrame: a task and its checkpoint) when no binding call
/// is below it. The native algorithm goes on holding the object after the
/// callback returns - a dispatch holds its event from the first listener to
/// the last, and runs script between them (an exception's report, a
/// microtask) - and a collection there took the wrapper and every value the
/// object keeps on traced edges from it, while the algorithm went on reading
/// the object and handed it to the next listener as a NEW wrapper
/// (tests/html/wedge1_handoff_roots_test.zig). Blink keeps it by scanning
/// the stack the algorithm runs on (Oilpan; the event is a raw `Event*` or a
/// Member there, and `ScriptWrappable::Trace` reaches its wrapper:
/// platform/bindings/script_wrappable.cc:63-65, chromium 461c62b66d); Gecko
/// by the RefPtr its dispatcher holds, which keeps the event's JS holders
/// traced; WebKit by the Ref<Event> its EventDispatcher holds, while the
/// wrapper lives by its own reachability. Crane keeps the Global the
/// argument conversion already made, moved here at the call's end
/// (`keepHandedOff`) - no second handle.
pub const CallRoots = struct {
    /// The kept Globals, each frame's above the mark it began at. OWNED:
    /// released by the frame that kept them, or at the storage's end.
    handles: std.ArrayListUnmanaged(*v8.Value) = .empty,
    /// Frames on the agent's stack now: binding calls, and the host's native
    /// frames (engine.enterNativeFrame). With none, nothing is kept: a
    /// conversion or a hand-off outside any frame releases its Global at
    /// once, as before.
    frames: u32 = 0,
    /// The platform objects last handed to script whose Globals `handles`
    /// keeps (`keepHandedOff`), oldest first, each with its index there: a
    /// dispatch hands its event to every listener, and keeps it once. An
    /// entry whose index a frame released is dropped with it (`release`), so
    /// every entry names a Global the stack still holds.
    recent: [recent_len]Recent = undefined,
    recent_count: u8 = 0,

    /// Capacity kept between calls once the stack has emptied: a call that
    /// converted a long sequence of platform objects gives the rest back.
    pub const kept_capacity: usize = 64;

    /// How many hand-offs the stack remembers (`keepHandedOff`, `handedOff`):
    /// a dispatch hands its event to every listener and each target of its
    /// path as `this` twice (capture, bubble), so sixteen hold a path of
    /// fifteen targets with its event - whose later listener calls then pass
    /// the Global the stack keeps, and make none of their own.
    pub const recent_len = 16;

    const Recent = struct { instance: *const anyopaque, index: usize };

    /// A frame begins: where its roots will start.
    pub inline fn enter(self: *CallRoots) usize {
        self.frames += 1;
        return self.handles.items.len;
    }

    /// The frame that began at `mark` returns: what it kept goes. With
    /// nothing kept, one compare.
    pub inline fn leave(self: *CallRoots, allocator: std.mem.Allocator, mark: usize) void {
        self.frames -|= 1;
        if (self.handles.items.len > mark or (self.frames == 0 and self.handles.capacity > kept_capacity)) self.release(allocator, mark);
    }

    /// Release every root above `mark`, newest first; with the stack empty,
    /// give back the capacity past `kept_capacity`. The hand-offs it
    /// released are forgotten with them.
    noinline fn release(self: *CallRoots, allocator: std.mem.Allocator, mark: usize) void {
        while (self.handles.items.len > mark) v8.v8_Value_Dispose(self.handles.pop().?);
        if (self.frames == 0 and self.handles.capacity > kept_capacity) self.handles.shrinkAndFree(allocator, 0);
        var kept: u8 = 0;
        for (self.recent[0..self.recent_count]) |entry| {
            if (entry.index >= mark) continue;
            self.recent[kept] = entry;
            kept += 1;
        }
        self.recent_count = kept;
    }

    /// Keep `handle` for the innermost frame. TAKES the handle: on failure it
    /// is released here and the caller's conversion fails, so that no value
    /// it converted outlives a root it lost.
    pub fn keep(self: *CallRoots, allocator: std.mem.Allocator, handle: *v8.Value) error{OutOfMemory}!void {
        self.handles.append(allocator, handle) catch {
            v8.v8_Value_Dispose(handle);
            return error.OutOfMemory;
        };
    }

    /// `handle`, a Global of `instance`'s wrapper that a native-to-script
    /// call passed as its `this` or an argument, is kept for the innermost
    /// frame - unless a recent hand-off of the same object already is, in
    /// this frame or one below it, which outlives this one. TAKES the
    /// handle. The caller checked `frames` (dom_algorithm.keepHandedOff).
    /// Out of memory the handle is released and the object is kept no
    /// longer than script keeps it, as before this keep existed: the call it
    /// was passed to is over, and nothing is left to fail (a read of what the
    /// collector then takes fails loudly in a Debug build:
    /// wrapper_cache.noteWrapperCollected).
    pub fn keepHandedOff(self: *CallRoots, allocator: std.mem.Allocator, instance: *const anyopaque, handle: *v8.Value) void {
        if (self.handedOff(instance) != null) {
            v8.v8_Value_Dispose(handle);
            return;
        }
        _ = self.keepFirst(allocator, instance, handle);
    }

    /// `keepHandedOff` of an object that `handedOff` has just not found. False out of memory.
    pub fn keepFirst(self: *CallRoots, allocator: std.mem.Allocator, instance: *const anyopaque, handle: *v8.Value) bool {
        const index = self.handles.items.len;
        self.handles.append(allocator, handle) catch {
            v8.v8_Value_Dispose(handle);
            return false;
        };
        if (self.recent_count == recent_len) {
            std.mem.copyForwards(Recent, self.recent[0 .. recent_len - 1], self.recent[1..recent_len]);
            self.recent_count -= 1;
        }
        self.recent[self.recent_count] = .{ .instance = instance, .index = index };
        self.recent_count += 1;
        return true;
    }

    /// The Global the stack keeps of `instance`'s wrapper since a recent
    /// hand-off of it, BORROWED: it lives until the frame that kept it
    /// returns, which no call made inside that frame outlives - so a later
    /// call may pass it as its argument instead of making a Global of its
    /// own (protocol_callbacks: a dispatch's event, from its second
    /// listener on). Null when no recent hand-off was of `instance`. Only for
    /// a call that converts in the main world (no isolated world active):
    /// the Global is the relevant realm's wrapper.
    pub fn handedOff(self: *const CallRoots, instance: *const anyopaque) ?*v8.Value {
        // The newest first: a dispatch asks for its event before each
        // listener, and what its caller handed out before it is older.
        var i: usize = self.recent_count;
        while (i > 0) {
            i -= 1;
            if (self.recent[i].instance == instance) return self.handles.items[self.recent[i].index];
        }
        return null;
    }

    /// The storage's end. `dispose`: release what is still kept - nothing,
    /// unless a frame never returned - before the isolate goes. A frame
    /// still open at the agent's end is a host that ended its agent inside a
    /// task, or a binding call that never returned: a bug, which a Debug
    /// build names ([ruling wedge1-3]).
    fn deinit(self: *CallRoots, allocator: std.mem.Allocator, dispose: bool) void {
        if (builtin.mode == .debug and self.frames != 0) {
            std.debug.panic("the agent ended with {d} call-roots frame(s) open (a native frame or a binding call that never left: engine.enterNativeFrame, dom_algorithm.enter)", .{self.frames});
        }
        if (dispose) {
            while (self.handles.pop()) |handle| v8.v8_Value_Dispose(handle);
        }
        self.handles.deinit(allocator);
        self.frames = 0;
        self.recent_count = 0;
    }
};

/// Debug builds (lane wedge1, GitHub #604, [rulings wedge1-2, wedge1-5,
/// wedge1-N5]): what a new wrap of `instance` would lose - null when it
/// loses nothing. If the collector took its relevant realm's wrapper while it
/// lived on (a non-node instance whose teardown its finalizer owes:
/// instance_lifecycle.wrapper_collected) or finalized a node's last wrapper
/// while its counts kept it (`wrapper_gone`), every value the old wrapper
/// carried on traced edges - and its expandos - is gone, and script would see
/// the object without them: why, in words.
pub fn wrapAgainLoses(instance: *const runtime.Instance) ?[]const u8 {
    const flags = runtime.instance_lifecycle.get(instance) orelse return null;
    if (flags.wrapper_collected) return "its teardown owed";
    if (flags.wrapped and flags.wrapper_gone and instance.vtable.counted != null) return "kept by its counts";
    return null;
}

/// Debug builds: `instance` is about to get a new wrapper that would hand
/// script the object without what its old wrapper carried (`wrapAgainLoses`)
/// - a native holder kept the instance without keeping its wrapper.
///
/// A NON-NODE instance fails loudly. The check was a counter first ([ruling
/// wedge1-2]): a bug-finding run of the whole 0.1 worklist with each such
/// wrap logged found none in 17,720 files, and neither did any unit test.
///
/// A NODE is counted (`node_rewraps_after_collection`, and a debug line
/// naming its interface): its counts keep it past its wrapper by design - a
/// scavenge drops an unmodified wrapper of a node its tree or a holder keeps,
/// a realm's end finalizes its nodes' wrappers - and the next read makes a
/// new wrapper script cannot tell apart. 135 unit tests do that on purpose
/// (lane wedge1's list, wpt-results/lanes/wedge1/measure/node-rewraps); what
/// tells a node's harmless new wrap from a lost expando or edge is the old
/// wrapper's state, which is gone by then.
pub fn checkNotWrappedAgain(isolate: *v8.Isolate, instance: *const runtime.Instance) void {
    const why = wrapAgainLoses(instance) orelse return;
    if (instance.vtable.counted != null) {
        if (getTemplateStorage(isolate)) |storage| storage.node_rewraps_after_collection +%= 1;
        log.debug("#604: a {s} was wrapped again after the collector took its wrapper ({s})", .{ instance.vtable.name, why });
        return;
    }
    std.debug.panic("#604: a {s} was wrapped again after the collector took its wrapper ({s}) - a native holder kept the instance without keeping its wrapper (keep it: same_object.Pin, node_holds.TaskHold, a frame's root)", .{ instance.vtable.name, why });
}

/// The current isolate's `node_rewraps_after_collection`; 0 with none.
pub fn nodeRewrapsAfterCollectionOfCurrent() u64 {
    const isolate = v8.v8_Isolate_GetCurrent() orelse return 0;
    const storage = getTemplateStorage(isolate) orelse return 0;
    return storage.node_rewraps_after_collection;
}

/// A realm of `isolate` builds one of its constructs (`constructs_made`).
pub fn countConstruct(isolate: *v8.Isolate) void {
    if (getTemplateStorage(isolate)) |storage| storage.constructs_made += 1;
}

/// How many contexts an agent's Window realms have got, and its isolated worlds'.
pub const ContextsMade = struct { windows: u64 = 0, worlds: u64 = 0 };

/// A realm of `isolate` gets its context (`contexts_made`).
pub fn countContext(isolate: *v8.Isolate, comptime of: enum { windows, worlds }) void {
    if (getTemplateStorage(isolate)) |storage| @field(storage.contexts_made, @tagName(of)) += 1;
}

/// The current isolate's `contexts_made`; none with no isolate.
pub fn contextsMadeOfCurrent() ContextsMade {
    const isolate = v8.v8_Isolate_GetCurrent() orelse return .{};
    const storage = getTemplateStorage(isolate) orelse return .{};
    return storage.contexts_made;
}

/// The current isolate's `constructs_made`; 0 with none.
pub fn constructsMadeOfCurrent() u64 {
    const isolate = v8.v8_Isolate_GetCurrent() orelse return 0;
    const storage = getTemplateStorage(isolate) orelse return 0;
    return storage.constructs_made;
}

/// The current isolate's call roots: how many Globals its frames keep now
/// (CallRoots.handles), and its open frames.
pub fn callRootsOfCurrent() struct { kept: usize, frames: u32 } {
    const isolate = v8.v8_Isolate_GetCurrent() orelse return .{ .kept = 0, .frames = 0 };
    const storage = getTemplateStorage(isolate) orelse return .{ .kept = 0, .frames = 0 };
    return .{ .kept = storage.call_roots.handles.items.len, .frames = storage.call_roots.frames };
}

/// Per-isolate template storage
pub const IsolateTemplates = struct {
    allocator: std.mem.Allocator,
    /// The binding's cache: the template it made for each interface
    /// (createTemplateCached), and each iterable interface's iterator
    /// prototype template ("<Interface> Iterator"). Disposed with the
    /// storage (`deinit`), each once: the ones objects are made from are
    /// also `registered`, and the rest - the iterator prototype templates,
    /// an interface made for a namespace object - are this map's alone.
    templates: std.StringHashMap(*v8.FunctionTemplate),
    /// The template registry (template_registry.register): the template each
    /// interface's objects of this isolate are made from, by interface name,
    /// with the interface's registration index (`Registered`).
    /// The names are BORROWED (the generated interfaces' comptime names); the
    /// templates are disposed with the storage.
    registered: RegisteredByName = .empty,
    /// The agent's deferred teardown queue (engine.AgentOptions.
    /// deferred_teardown), BORROWED from createAgent to the agent's end, for
    /// the "DOM algorithm active" depth every binding entry and callback
    /// invocation counts (dom_algorithm.zig): one load from the isolate, on
    /// the hottest path. Null for an isolate createAgent did not make.
    deferred_teardown: ?*@import("runtime").gc.DeferredTeardown = null,
    /// The agent's record (protocol_agents.AgentRecord), for the thread that
    /// has the isolate entered to find it with no lock
    /// (protocol_agents.fastRecordOf): set by createAgent once the record is
    /// in the agent registry, cleared by forgetAgent when the agent's end
    /// begins - both with the isolate entered on the calling thread - and so
    /// cleared before the record or this storage is freed. Null for an
    /// isolate createAgent did not make.
    agent_record: ?*anyopaque = null,
    /// The host's native memory the agent's objects keep alive
    /// (engine.AgentOptions.external_memory), BORROWED from createAgent to
    /// the agent's end, and what V8 was last told of it
    /// (external_memory.zig): read at the outermost binding exit and each
    /// microtask checkpoint.
    external_memory: ?*@import("runtime").gc.ExternalMemory = null,
    /// The last collection its figure was told of (external_memory.zig `collectionOver`).
    external_collection: u32 = 0,
    /// Debug builds (lane wedge1, GitHub #604, [rulings wedge1-2, wedge1-5]):
    /// how many wraps made a new wrapper for a node whose last wrapper was
    /// finalized while its counts kept it (`checkNotWrappedAgain`).
    /// engine.diagnosticCounters' `node_rewraps_after_collection`.
    node_rewraps_after_collection: u64 = 0,
    /// How many of their constructs the agent's realms have built because
    /// something read them from a global, and how many namespace objects.
    /// engine.diagnosticCounters' `constructs_made`.
    constructs_made: u64 = 0,
    /// engine.diagnosticCounters' `window_contexts_made` and `world_contexts_made`.
    contexts_made: ContextsMade = .{},
    external_reported: usize = 0,
    /// This storage's isolate, for the report (set with `external_memory`).
    external_isolate: ?*anyopaque = null,
    /// The agent's v8::ExternalMemoryAccounter (ffi.ExternalMemoryAccounter,
    /// set with `external_memory`): OWNED, deleted by
    /// external_memory.uninstall at the agent's end.
    external_accounter: ?*anyopaque = null,
    /// The agent's call roots (`CallRoots`; dom_algorithm.zig `Frame` and
    /// `keepForCall`): what the binding calls on its stack keep alive until
    /// they return. Read at every binding entry and exit, beside
    /// `deferred_teardown`.
    call_roots: CallRoots = .{},
    /// Debug builds: the newest of the holds that stand (engine.FrameHold), on
    /// the frame that entered it.
    frame_hold: if (builtin.mode == .debug) ?*const @import("protocol.zig").FrameHold else void = if (builtin.mode == .debug) null else {},
    /// The agent's room for a plain object's or a plain array's pairs of
    /// texts (conversions.plainPairs), made with the first. OWNED.
    pairs: ?*@import("conversions.zig").PairsRoom = null,
    /// The innermost construct call whose constructor steps are running
    /// (binding_plumbing.Construction), on that call's own stack; null with
    /// none.
    construction: ?*@import("binding_plumbing.zig").Construction = null,
    /// The innermost construction of a custom element's class that
    /// `engine.constructElement` runs (protocol_callbacks.zig), on that call's
    /// own stack; null with none.
    element_construction: ?*@import("protocol_callbacks.zig").ElementConstruction = null,
    /// The @@iterator methods that the calls on the agent's stack got while
    /// they chose their overloads (found_iterator.zig), the innermost first,
    /// each on its call's own stack; null with none.
    found_iterator: ?*@import("found_iterator.zig").Found = null,
    /// The short Strings the agent passes to DOM members and is given back
    /// (string_caches.zig): made at the first.
    strings: ?*@import("string_caches.zig").StringCaches = null,
    /// Where the isolate keeps the last call's context, realm and global
    /// (context_manager.callRealm, currentGlobal): the bridge's own record of
    /// the isolate, which outlives this storage. Null before the first asks.
    last_call: ?*v8.LastCall = null,
    /// The names a collection's enumerator listed behind its indices, while
    /// V8 goes over them (listed_names.zig).
    listed_names: @import("listed_names.zig").ListedNames = .{},
    /// The constructors the agent's realms answer from the call's own words
    /// (plain_object_wrap.zig).
    constructors: @import("plain_object_wrap.zig").Constructors = .{},
    /// The names of the agent's objects that no collection has seen
    /// (young_objects.zig).
    young: @import("young_objects.zig").Names = .{},
    /// What the agent's collections were worth, its own and those that it
    /// asked for (young_rounds.zig).
    young_pace: @import("young_rounds.zig").Pace = .{},
    /// What its objects that are no nodes hold which were made since the last
    /// collection: a word of its isolate's record, BORROWED for the isolate's
    /// life.
    young_others: *const usize = &@import("young_rounds.zig").none_counted,
    /// What its array buffers hold: BORROWED for the isolate's life (young_rounds.zig).
    buffers: ?*@import("young_rounds.zig").Buffers = null,
    /// The pages that the back/forward cache let go and that wait for a
    /// collection (navigation_collection.zig).
    let_go: @import("navigation_collection.zig").LetGo = .{},

    /// Initialize isolate-local template storage
    pub fn init(allocator: std.mem.Allocator) IsolateTemplates {
        return .{
            .allocator = allocator,
            .templates = std.StringHashMap(*v8.FunctionTemplate).init(allocator),
        };
    }

    /// Free the maps. `dispose`: every template either map holds too, each
    /// handle once - one in both maps is one handle.
    ///
    /// This disposed only the registered ones, so a template that was only
    /// in `templates` outlived its storage: every iterable interface's
    /// iterator prototype template (interface.zig, iteratorPrototypeTemplate)
    /// was one Global<FunctionTemplate> left behind per worker realm that
    /// iterated one - a worker realm ends its storage with it - and per
    /// agent for a Window (lane sw1-b2's leaks --atExit: 21 x 16 B from
    /// `V8Interface(Headers).returnNewIterator` on worker threads).
    pub fn deinit(self: *IsolateTemplates, dispose: bool) void {
        if (dispose) {
            self.disposeAll();
            self.listed_names.end();
        }
        self.call_roots.deinit(self.allocator, dispose);
        if (comptime builtin.mode == .debug) if (self.frame_hold != null) std.debug.panic("the agent ended while a frame's hold stood (engine.FrameHold): its frame never left it", .{});
        self.young.deinit(self.allocator);
        if (self.pairs) |room| self.allocator.destroy(room);
        self.registered.deinit(self.allocator);
        self.templates.deinit();
    }

    /// Dispose every distinct template the two maps hold.
    fn disposeAll(self: *IsolateTemplates) void {
        var distinct: std.AutoHashMapUnmanaged(*v8.FunctionTemplate, void) = .empty;
        defer distinct.deinit(self.allocator);
        distinct.ensureTotalCapacity(self.allocator, self.registered.count() + self.templates.count()) catch {
            // Out of memory: the registered ones at least, as before.
            var registered = self.registered.valueIterator();
            while (registered.next()) |entry| v8.v8_FunctionTemplate_Dispose(entry.template);
            return;
        };
        var registered = self.registered.valueIterator();
        while (registered.next()) |entry| distinct.putAssumeCapacity(entry.template, {});
        var cached = self.templates.valueIterator();
        while (cached.next()) |template| distinct.putAssumeCapacity(template.*, {});
        var each = distinct.keyIterator();
        while (each.next()) |template| v8.v8_FunctionTemplate_Dispose(template.*);
    }

    /// Get a template by interface name
    pub fn get(self: *IsolateTemplates, name: []const u8) ?*v8.FunctionTemplate {
        return self.templates.get(name);
    }

    /// Store a template for an interface name
    pub fn put(self: *IsolateTemplates, name: []const u8, template: *v8.FunctionTemplate) !void {
        try self.templates.put(name, template);
    }

    /// Check if a template exists for an interface name
    pub fn contains(self: *IsolateTemplates, name: []const u8) bool {
        return self.templates.contains(name);
    }

    /// Get the number of stored templates
    pub fn count(self: *IsolateTemplates) usize {
        return self.templates.count();
    }

    /// Clear all templates (but keep the storage allocated)
    pub fn clear(self: *IsolateTemplates) void {
        self.templates.clearRetainingCapacity();
    }
};

/// The isolate's template storage, made with `allocator` if it has none.
pub fn getOrCreateTemplateStorage(
    isolate: *v8.Isolate,
    allocator: std.mem.Allocator,
) !*IsolateTemplates {
    if (getTemplateStorage(isolate)) |existing| return existing;

    const storage = try allocator.create(IsolateTemplates);
    storage.* = IsolateTemplates.init(allocator);
    v8.v8_Isolate_SetData(isolate, TEMPLATE_SLOT, storage);
    @import("young_rounds.zig").install(isolate, storage);
    return storage;
}

/// The isolate's template storage, made if it has none: with the isolate's
/// agent allocator (protocol_agents.allocatorOf). An isolate createAgent did
/// not make - the snapshot generator's, a test's own - is given its
/// allocator first (isolate_allocator.initIsolateAllocator); there is no
/// libc fallback. Null when out of memory. On the isolate's own thread.
pub fn storageFor(isolate: *v8.Isolate) ?*IsolateTemplates {
    if (getTemplateStorage(isolate)) |existing| return existing;
    const allocator = @import("protocol_agents.zig").allocatorOf(isolate);
    return getOrCreateTemplateStorage(isolate, allocator) catch null;
}

/// Get template storage for an isolate (returns null if not initialized)
pub fn getTemplateStorage(isolate: *v8.Isolate) callconv(hot) ?*IsolateTemplates {
    // The word read as what it is (this file alone writes it): a cast of its
    // value would test its alignment at every call.
    const word: ?*anyopaque = v8.v8_layout.isolateData(isolate, TEMPLATE_SLOT);
    return @as(*const ?*IsolateTemplates, @ptrCast(&word)).*;
}

/// End the isolate's template storage: its registered templates disposed,
/// its maps and the storage freed, the slot cleared.
///
/// MUST be called BEFORE disposing the isolate, on its thread.
pub fn cleanupTemplateStorage(isolate: *v8.Isolate, _: std.mem.Allocator) void {
    endStorage(isolate, true);
}

/// `cleanupTemplateStorage` without disposing anything: for a test whose
/// templates are synthetic pointers.
pub fn forgetTemplateStorage(isolate: *v8.Isolate) void {
    endStorage(isolate, false);
}

fn endStorage(isolate: *v8.Isolate, dispose: bool) void {
    const storage = getTemplateStorage(isolate) orelse return;
    // Its isolate's collections ask it no more: a worker's agent lives past its realm, which ends this.
    @import("young_objects.zig").uninstall(isolate);
    @import("young_rounds.zig").uninstall(isolate);
    v8.v8_Isolate_SetData(isolate, TEMPLATE_SLOT, null);
    // The storage's own allocator: the isolate's agent allocator it was made
    // with (`storageFor`).
    const storage_allocator = storage.allocator;
    if (storage.strings) |strings| strings.destroy(isolate, storage_allocator);
    storage.deinit(dispose);
    storage_allocator.destroy(storage);
}
