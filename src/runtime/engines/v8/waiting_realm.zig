//! A Window realm that waits for its context (engine.WindowRealmOptions.waits;
//! GitHub #1981).
//!
//! A document has a realm whether a script ever runs in it or not, and most of what
//! one costs is V8's: its context, the global and what stands on it. So the record of
//! such a realm, its Window and its document are made as any other's, and the context
//! where somebody asks for it: a script, a client, another realm that reaches for the
//! Window. Whoever asks need not know. The way to a realm's context is
//! `runtime.ContextData.engineContext`, which makes it here (`make`).
//!
//! No object of such a realm has a wrapper, and the collector knows none of them.
//! What keeps one for a script is an edge from another (protocol_tracing), and these
//! edges wait here. They are drawn when the realm gets its context. At the end of a
//! realm that never got one they say which objects are still to be freed, as the
//! records of a wrapper cache do in any other.
//!
//! Chrome makes a frame's context where a script, an extension or DevTools first asks
//! for it (WindowProxy::InitializeIfNeeded, bindings/core/v8/window_proxy.h), and Safari
//! where a script does (WindowProxy::jsWindowProxy, bindings/js/WindowProxy.h). Firefox
//! makes one with each document (nsGlobalWindowOuter::SetNewDocument).

const std = @import("std");
const runtime = @import("runtime");
const engine = @import("engine");
const dom = @import("dom");

const ffi = @import("ffi.zig");
const context_manager = @import("context_manager.zig");
const page_realm = @import("page_realm.zig");
const protocol_agents = @import("protocol_agents.zig");
const protocol_realms = @import("protocol_realms.zig");
const protocol_support = @import("protocol_support.zig");
const protocol_tracing = @import("protocol_tracing.zig");
const realm_global = @import("realm_global.zig");
const wrapper_cache = @import("wrapper_cache.zig");

const Context = engine.Context;
const Error = engine.Error;
const Instance = engine.Instance;

const log = std.log.scoped(.waiting_realm);

/// What such a realm keeps until it has its context, on its record
/// (context_manager.ContextEntry.waiting), beside what its state says anyway
/// (protocol_realms.WindowRealmState).
pub const WaitingRealm = struct {
    /// How many edges it keeps at the most. A page of four edges waits for ever; one that
    /// draws more and more has something at work in it, and gets its context: each new edge
    /// looks for the one that it takes the place of.
    pub const most_edges = 64;

    allocator: std.mem.Allocator,
    /// What its global gets with the context (engine.installWindowOperations).
    operations: ?*const runtime.WindowOperations = null,
    /// WindowRealmOptions.engine_made.
    made: ?*const fn (realm: Context, host: ?*anyopaque) void,
    /// In the order they were drawn.
    edges: std.ArrayListUnmanaged(Edge) = .empty,
    /// The objects with pending activity that are no nodes (engine.keepPlatformObjectAlive).
    keeps: std.ArrayListUnmanaged(Keep) = .empty,

    /// An object that something on its way will touch, and how many such things there are.
    const Keep = struct {
        instance: *Instance,
        generation: u64,
        count: u32,
    };

    /// A slot that is kept beyond the call that it was passed to. The name that is passed is the caller's, who writes it for the call as often as not ("rect.3", in
    /// memory of its stack), so what is kept is a copy: an edge that kept the name as it came had the name of whatever was there later, which was the next one's of the
    /// same maker, and only the last thing that an object kept was kept (GitHub #2363). It is no engine.TracedSlot, so that no passed one can be put in its place.
    const KeptSlot = struct {
        /// The realm's.
        name: []u8,
        /// All but the name.
        rest: engine.TracedSlot,

        fn of(allocator: std.mem.Allocator, slot: engine.TracedSlot) error{OutOfMemory}!KeptSlot {
            var kept: KeptSlot = .{ .name = try allocator.dupe(u8, slot.name), .rest = slot };
            kept.rest.name = "";
            return kept;
        }

        fn deinit(self: *const KeptSlot, allocator: std.mem.Allocator) void {
            allocator.free(self.name);
        }

        /// It is `slot`'s from here. One of the same name has the memory for it.
        fn become(self: *KeptSlot, allocator: std.mem.Allocator, slot: engine.TracedSlot) error{OutOfMemory}!void {
            if (!std.mem.eql(u8, self.name, slot.name)) {
                const name = try allocator.dupe(u8, slot.name);
                allocator.free(self.name);
                self.name = name;
            }
            self.rest = slot;
            self.rest.name = "";
        }

        fn is(self: *const KeptSlot, slot: engine.TracedSlot) bool {
            return self.rest.same_object == slot.same_object and std.mem.eql(u8, self.name, slot.name);
        }

        /// To pass on, for as long as this is kept.
        fn passed(self: *const KeptSlot) engine.TracedSlot {
            var slot = self.rest;
            slot.name = self.name;
            return slot;
        }
    };

    /// An object that another one keeps for a script. Both are of the realm.
    const Edge = struct {
        /// Null once its owner let go of it: a wrapper that nothing keeps would be the
        /// collector's to find.
        owner: ?*Instance,
        owner_generation: u64,
        slot: KeptSlot,
        child: *Instance,
        child_generation: u64,

        fn isIn(self: *const Edge, owner: *Instance, slot: engine.TracedSlot) bool {
            return self.owner == owner and self.owner_generation == runtime.SlabAllocator.generationOf(owner) and self.slot.is(slot);
        }

        fn standing(self: *const Edge) ?*Instance {
            const owner = self.owner orelse return null;
            return if (runtime.SlabAllocator.generationOf(owner) == self.owner_generation) owner else null;
        }

        fn hasChild(self: *const Edge) bool {
            return runtime.SlabAllocator.generationOf(self.child) == self.child_generation;
        }
    };

    fn create(options: *const engine.WindowRealmOptions) error{OutOfMemory}!*WaitingRealm {
        const self = try options.allocator.create(WaitingRealm);
        self.* = .{ .allocator = options.allocator, .made = options.engine_made };
        return self;
    }

    fn destroy(self: *WaitingRealm) void {
        for (self.edges.items) |*edge| edge.slot.deinit(self.allocator);
        self.edges.deinit(self.allocator);
        self.keeps.deinit(self.allocator);
        self.allocator.destroy(self);
    }

    /// The realm ends as it is (context_manager.removeContextByKey): its Window and its
    /// document are gone, and what was kept for a script goes, as a wrapper cache's sweep
    /// frees it in any other realm. This goes with it.
    pub fn end(self: *WaitingRealm) void {
        const lifecycle = runtime.instance_lifecycle;
        while (self.edges.pop()) |edge| {
            edge.slot.deinit(self.allocator);
            // A node goes when nothing holds it (dom.refcount), and its Window has let go
            // of the document.
            if (!edge.hasChild() or edge.child.vtable.counted != null) continue;
            if (!lifecycle.isCleanupStarted(edge.child)) {
                runtime.gc.onObjectFreed(edge.child);
            } else if (lifecycle.isCleanedUp(edge.child)) {
                // Its owner tore it down and left the storage, as what has a wrapper: that
                // goes with the teardown's last phase (WrapperCache.deinit).
                runtime.cleanup_coordinator.deferStorageRelease(edge.child, edge.child_generation);
            }
        }
        self.destroy();
    }
};

/// What `realm` keeps while it waits, or null for one that does not: any other, one
/// that is getting its context now, and one whose end has begun.
fn of(realm: Context) ?*WaitingRealm {
    if (realm.engine_waits == null) return null;
    return context_manager.entryOf(realm).waiting;
}

/// Whether a realm can wait: its WindowProxy is a new one. A navigation hands the one
/// it keeps to the next realm, and with it whoever holds it; a realm that has waited
/// until then has none.
pub fn canWait(options: *const engine.WindowRealmOptions) bool {
    if (!options.waits) return false;
    return switch (options.global_this) {
        .new_window_proxy => true,
        .window_proxy_of => |old| old.waitsForEngine(),
    };
}

/// protocol_realms.createWindowRealm of a realm that waits. The agent, whose record is
/// `agent`, is current, or waits for its isolate itself (waiting_agent.zig).
pub fn create(agent: *protocol_agents.AgentRecord, realms: *protocol_realms.WindowRealms, options: *const engine.WindowRealmOptions) Error!Context {
    if (options.parent) |parent| if (!parent.hasEngine()) return error.OperationFailed;
    const window_agent = protocol_realms.windowAgentOf(agent, realms, options);
    errdefer if (window_agent) |queue| protocol_agents.releaseWindowAgentQueue(queue);
    const waiting = WaitingRealm.create(options) catch return error.OutOfMemory;
    const realm = context_manager.createWaiting(agent, waiting, options.timer, options.event_loop, options.allocator) catch {
        waiting.destroy();
        return error.OutOfMemory;
    };
    var made_window: ?*Instance = null;
    var made_window_generation: u64 = 0;
    errdefer {
        realm.engine_waits = null;
        context_manager.removeWaiting(agent, realm, .freed);
        if (made_window) |window| if (runtime.window_holders.reusable) runtime.gc.releaseSevered(window, made_window_generation);
    }
    // What a realm knows before its Window is made (createWindowRealm).
    realm.browser_scope = options.browser_scope;
    realm.agent_cluster = if (window_agent) |queue| queue.key else 0;
    realm.secure_context = options.secure_context;
    realm.emulates = options.emulates;

    const window = options.create_global_object(realm, .undefined, options.host) orelse return error.OperationFailed;
    made_window = window;
    made_window_generation = runtime.SlabAllocator.generationOf(window);
    const entry = context_manager.entryOf(realm);
    // Its end finds the Window from here, and the realm answers for it (isRealmWindow).
    entry.window_instance = window;
    const record = runtime.Realm.init(options.allocator, .{
        .agent = agent.name,
        .context_type = .window,
        .global_object = @ptrCast(window),
    }) catch return error.OutOfMemory;
    realm.setRealm(record);
    entry.realm = record;

    // A frame's window has the window operations of its parent's, and a popup's those of
    // its creator's (page_realm.defineOnFrame).
    if (options.parent) |parent| if (parent.window_operations) |operations| {
        realm.window_operations = operations;
        waiting.operations = operations;
    };
    _ = try protocol_realms.recordState(agent, realms, realm, window, window_agent, options, 0);
    return realm;
}

/// The context of `realm`, which waited for it (runtime.ContextData.engine_waits): what
/// createWindowRealm does for any other, now. Null when it could not be made, and the
/// realm waits on.
///
/// Whoever asks may be a script of another realm, or the host between two tasks: a
/// realm can be made below either (createWindowRealm). The collector and a realm's end
/// never ask.
pub fn make(realm: Context) ?*anyopaque {
    const waiting = of(realm) orelse return null;
    // First the agent's isolate, if that waited too. Without it the realm waits on.
    if (@import("waiting_agent.zig").isolateOf(realm.agent orelse return null) == null) return null;
    const agent_entry = protocol_realms.AgentEntry.of(realm);
    defer agent_entry.leave();
    // What asks below here finds what there is by then.
    realm.engine_waits = null;
    makeContext(realm, waiting) catch |err| {
        log.warn("a realm that waited for its context did not get one: {s}", .{@errorName(err)});
        realm.engine_waits = &make;
        return null;
    };
    context_manager.entryOf(realm).waiting = null;
    const made = waiting.made;
    waiting.destroy();
    if (made) |tell| tell(realm, protocol_realms.stateOf(realm).?.host);
    return realm.engine_ctx;
}

fn makeContext(realm: Context, waiting: *WaitingRealm) !void {
    const state = protocol_realms.stateOf(realm) orelse return error.OperationFailed;
    const isolate = state.agent.isolate orelse return error.OperationFailed;
    const window = state.window orelse return error.OperationFailed;
    const fresh = protocol_realms.makeContext(isolate, state.from_snapshot and state.agent.from_snapshot, realm.secure_context, null, if (state.window_agent) |queue| queue.v8Queue() else null) orelse return error.OperationFailed;
    const context = fresh.context;
    errdefer ffi.v8_Context_Dispose(context);
    ffi.v8_Context_Enter(context);
    defer ffi.v8_Context_Exit(context);
    try context_manager.giveContext(realm, context);
    errdefer {
        realm_global.clearInstance(context, window);
        dom.window_globals.bind(window, null);
        context_manager.takeContextBack(realm);
    }
    const global = protocol_realms.dressGlobal(isolate, fresh, state.cross_origin_isolated) orelse return error.OperationFailed;
    dom.window_globals.bind(window, @ptrCast(global));
    try protocol_realms.bindWindowToGlobal(isolate, context, realm, global, window, waiting.allocator);
    // Before anything is wrapped that one of them keeps: a wrapper that no edge holds is
    // the collector's to take, and its object with it.
    for (waiting.edges.items) |*edge| if (edge.standing()) |owner| if (edge.hasChild()) try protocol_tracing.traceChildChecked(owner, edge.child, edge.slot.passed());
    for (waiting.keeps.items) |keep_| if (runtime.SlabAllocator.generationOf(keep_.instance) == keep_.generation) {
        for (0..keep_.count) |_| try wrapper_cache.holdForPendingActivity(keep_.instance);
    };
    if (waiting.operations) |operations| try page_realm.installWindowOperations(realm, operations);
    // What its owner let go of before there was a collector to find it is that one's now.
    for (waiting.edges.items) |*edge| if (edge.standing() == null and edge.hasChild()) ffi.v8_Global_Dispose(try protocol_support.relevantWrapper(isolate, edge.child));
    _ = protocol_realms.refreshCachedDocument(realm, window);
}

/// engine.installWindowOperations of a realm that waits: true, and its global gets them
/// with its context.
pub fn install(realm: Context, operations: *const runtime.WindowOperations) bool {
    const waiting = of(realm) orelse return false;
    realm.window_operations = operations;
    waiting.operations = operations;
    return true;
}

/// engine.traceChildChecked for an owner whose realm waits: true, and the edge waits
/// too. False, with nothing done, for any other owner, and for a child of another realm,
/// whose collector may know it: that edge has to be drawn.
pub fn trace(owner: *Instance, child: *Instance, slot: engine.TracedSlot) error{OutOfMemory}!bool {
    const here = of(owner.ctx) orelse return false;
    if (child.ctx != owner.ctx) return false;
    var left: ?*WaitingRealm.Edge = null;
    var replaced: ?usize = null;
    for (here.edges.items, 0..) |*edge, at| {
        const same = edge.child == child and edge.hasChild();
        if (edge.isIn(owner, slot)) {
            if (same) return true;
            replaced = at;
        }
        if (left == null and same and edge.standing() == null) left = edge;
    }
    // An owner that is gone, or let go of it, leaves its edge to the next one that keeps the same object: a storage has another owner in each event that says of a
    // change, and its page hears of thousands. (Nothing is changed where there is no memory: engine.traceChildChecked.)
    if (left) |edge| {
        try edge.slot.become(here.allocator, slot);
        if (replaced) |at| here.edges.items[at].owner = null;
        edge.owner = owner;
        edge.owner_generation = runtime.SlabAllocator.generationOf(owner);
        return true;
    }
    // (With its context it lets go of what the slot kept until now, as any other.)
    const waiting = withRoom(owner.ctx) orelse return false;
    try waiting.edges.ensureUnusedCapacity(waiting.allocator, 1);
    const kept: WaitingRealm.KeptSlot = try .of(waiting.allocator, slot);
    if (replaced) |at| waiting.edges.items[at].owner = null;
    waiting.edges.appendAssumeCapacity(.{
        .owner = owner,
        .owner_generation = runtime.SlabAllocator.generationOf(owner),
        .slot = kept,
        .child = child,
        .child_generation = runtime.SlabAllocator.generationOf(child),
    });
    // It is nobody's to free who asks whether a wrapper has it (Instance.releaseIfUnwrapped).
    runtime.instance_lifecycle.markWrapped(child);
    return true;
}

/// What `realm` keeps while it waits. Null for one that does not, and for one that keeps so
/// much that it gets its context now.
fn withRoom(realm: Context) ?*WaitingRealm {
    const waiting = of(realm) orelse return null;
    if (waiting.edges.items.len < WaitingRealm.most_edges) return waiting;
    return if (realm.engineContext() == null) waiting else null;
}

/// engine.ownByWrapper for an object of such a realm: true, and it is the realm's until
/// something keeps it, as an object whose owner let go of it.
pub fn own(instance: *Instance) error{OutOfMemory}!bool {
    const waiting = withRoom(instance.ctx) orelse return false;
    try waiting.edges.append(waiting.allocator, .{
        .owner = null,
        .owner_generation = 0,
        .slot = .{ .name = &.{}, .rest = .{ .name = "" } },
        .child = instance,
        .child_generation = runtime.SlabAllocator.generationOf(instance),
    });
    runtime.instance_lifecycle.markWrapped(instance);
    return true;
}

/// engine.forgetTracedChild for such an owner.
pub fn forget(owner: *Instance, slot: engine.TracedSlot) void {
    const waiting = of(owner.ctx) orelse return;
    for (waiting.edges.items) |*edge| if (edge.isIn(owner, slot)) {
        edge.owner = null;
    };
}

/// engine.keepPlatformObjectAliveChecked for `instance`, which is no node: true, and the keep
/// waits, for an object whose realm does. Nothing collects it until then.
pub fn keep(instance: *Instance) error{OutOfMemory}!bool {
    const waiting = of(instance.ctx) orelse return false;
    if (keepOf(waiting, instance)) |held| {
        held.count +|= 1;
    } else try waiting.keeps.append(waiting.allocator, .{ .instance = instance, .generation = runtime.SlabAllocator.generationOf(instance), .count = 1 });
    return true;
}

/// engine.releasePlatformObject for such an object: true, and one keep of it has ended.
pub fn endKeep(instance: *Instance) bool {
    const waiting = of(instance.ctx) orelse return false;
    const held = keepOf(waiting, instance) orelse return false;
    held.count -= 1;
    if (held.count == 0) _ = waiting.keeps.swapRemove(held - waiting.keeps.items.ptr);
    return true;
}

fn keepOf(waiting: *WaitingRealm, instance: *Instance) ?*WaitingRealm.Keep {
    for (waiting.keeps.items) |*held| {
        if (held.instance != instance) continue;
        if (held.generation == runtime.SlabAllocator.generationOf(instance)) return held;
    }
    return null;
}

/// engine.hasWrapper for an object of such a realm: whether it is the realm's to free, as
/// one with a wrapper is the collector's. Its Window is, and what an edge keeps, which gets
/// a wrapper with the context.
pub fn keeps(instance: *Instance) bool {
    const waiting = of(instance.ctx) orelse return false;
    if (protocol_realms.isRealmWindow(instance)) return true;
    for (waiting.edges.items) |*edge| if (edge.child == instance and edge.hasChild()) return true;
    return false;
}
