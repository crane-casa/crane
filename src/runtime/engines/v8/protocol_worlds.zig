//! The engine protocol's isolated worlds on V8 (engine_protocol.zig section
//! 4.2a; tmp/plans/cdp-part1-design.md 3.5): several JavaScript worlds over
//! one DOM.
//!
//! Blink's model, reproduced (Chromium third_party/blink/renderer/platform/
//! bindings/dom_wrapper_world.h and .cc, dom_data_store.h, script_state.h;
//! core/frame/window_proxy_manager.h, local_window_proxy.cc; BSD-3 - the
//! design is taken, no code): a world per id; a context per (frame, world),
//! made lazily by the frame's WindowProxyManager, with its own global object,
//! WindowProxy, interface objects and prototypes over the SAME C++ DOM; a
//! wrapper per (object, world) - the main world's inline in the object, the
//! other worlds' in the world's DOMDataStore; the world's contexts disposed
//! with the frame's on navigation. WebKit's DOMWrapperWorld (Source/WebCore/
//! bindings/js/DOMWrapperWorld.h, JSDOMWrapperCache.h) is the same design under
//! reference counting; its files carry LGPL headers and were read for the
//! design only.
//!
//! What Crane makes of it:
//! - A WORLD REALM per (Window realm, world): a V8 context of the agent made
//!   from the snapshot's Window context like any Window realm, whose global
//!   object is bound to the main realm's Window (protocol_realms.
//!   bindWindowToGlobal). Its runtime realm is a realm of its own - its own
//!   wrapper cache, intrinsics and window operations - whose settings are the
//!   main realm's (`principal_realm`: the API base URL, the origin and the
//!   fetch client follow it, as a ShadowRealm's follow its creator's), whose
//!   Browser, event loop and task sink are the main realm's, and whose
//!   context-manager entry says its world (ContextEntry.world).
//! - The WRAPPER of a platform object is chosen by the world of the realm
//!   converting it (`wrapperRealm`): its relevant realm's world realm for that
//!   world, made on first need. Every world realm's wrapper cache is a world
//!   cache (WrapperCache.world): it keeps NODE wrappers too - the side table
//!   Blink's DOMDataStore is for a non-main world - each holding a counted
//!   reference on its node, as every WebKit wrapper holds a Ref; the node's
//!   inline slot stays the main world's. A non-node platform object is freed
//!   when the last cache of its agent that wraps it lets go (the caches'
//!   existing rule, `wrappedElsewhere`), so a world's wrapper keeps it as the
//!   main world's does.
//! - The WALK (dom.wrapper_tracing, engine.traceNodeWrapper) keeps a reached
//!   tree's world wrappers with its main-world ones: node_wrappers'
//!   traceNodeWrapper asks `traceWorldWrappers` for each node it names once
//!   the agent has a world realm (Registry.worlds).
//! - A world realm ENDS before its main realm (protocol_realms.endRealm). When
//!   its main realm is detached (a navigation replaced its document, or its
//!   navigable went: protocol_realms.detach), so is it (`detachWorldRealm`):
//!   its script's timers and callbacks end, and it lives on for as long as
//!   something of script reaches an object of it, for a page may keep an
//!   element of a frame that has gone, and a client's world what it had of the
//!   frame (GitHub #2215). Blink's WindowProxyManager::ClearForNavigation and
//!   ClearForClose dispose every world's context with the frame's, which ends
//!   what its script would still do and leaves the context to the collector.
//! - An object of a detached realm that the world has not met is wrapped in a
//!   world realm of that realm, made then (`wrapperRealm`). Blink wraps in the
//!   realm that asks, and finds the wrapper again in the world's map, whoever
//!   asks. Here an object's wrappers are found through its own realm - by the
//!   walk, by a node's end, by an object that is kept - so that is where the
//!   world's is, as every other object's.
//! - A WindowProxy per (navigable, world): a navigation that keeps the main
//!   world's WindowProxy (WindowRealmOptions.global_this = window_proxy_of)
//!   hands each world's on too (`handOnWorldProxies`), and the next world
//!   realm made for that world under the new main realm is built around it -
//!   Blink's WindowProxy objects live in the frame's WindowProxyManager and are
//!   re-initialized in the new document.
//!
//! - A reachable world wrapper of a node keeps its tree: it is bound to a
//!   holder anchor whose trace walks from its node (platform_anchor.
//!   bindInWorld, node_wrappers.traceHolder), as a reached NodeAnchor does.
//! - A world's timers are its Window's - one map of active timers - and run
//!   in the world: the host is handed the world realm and keeps the map on
//!   its main realm (browser/Context.zig TimerMap), so a string handler is
//!   compiled in the world and a callback's this is the world's WindowProxy.
//!
//! Engine work in the sense of AGENTS.md (handle ownership, allocator
//! lifetimes, teardown order): every `v8_*` call returning a pointer made a
//! Global the caller owns.

const std = @import("std");
const invariant = @import("invariant");
const runtime = @import("runtime");
const engine = @import("engine");

const ffi = @import("ffi.zig");
const context_manager = @import("context_manager.zig");
const protocol_agents = @import("protocol_agents.zig");
const protocol_realms = @import("protocol_realms.zig");
const tombstones = @import("webidl").utils.tombstones;
const realm_global = @import("realm_global.zig");
const page_realm = @import("page_realm.zig");
const interface_bindings = @import("interface_bindings.zig");
const shared_array_buffer_exposure = @import("shared_array_buffer_exposure.zig");
const node_wrappers = @import("node_wrappers.zig");
const WrapperCache = @import("wrapper_cache.zig").WrapperCache;

const Context = engine.Context;
const WorldId = engine.WorldId;
const Error = engine.Error;

const log = std.log.scoped(.protocol_worlds);

/// The private key of the array on a realm's retained store that keeps its
/// callbacks once it ends (protocol_realms' `retained_key`, the same store).
const retained_key = "crane:retained";

/// A world's options, recorded by the first realm made for it
/// (engine.WorldRealmOptions), and kept while the world has one: a world id
/// is a frame's and is never given out again, so a definition past its last
/// realm would stay for nothing (GitHub #700). The host gives the options
/// again with the next realm it asks for (a navigation's).
const Definition = struct {
    /// OWNED (the agent's allocator, `AgentWorlds.allocator`).
    name: []u8,
    universal_access: bool,
    /// The world's own policy (engine.WorldRealmOptions.
    /// content_security_policy), OWNED (the agent's allocator); null: the page's.
    content_security_policy: ?[]u8 = null,
    /// The world's realms that have not ended.
    realms: u32 = 0,
};

/// A world realm the adapter made and that has not ended.
const WorldRealm = struct {
    allocator: std.mem.Allocator,
    realm: Context,
    /// The main-world realm whose Window the global wraps.
    main: Context,
    world: WorldId,
    /// The context handle, OWNED (a Global<Context>): disposed at the end.
    context: *ffi.Context,
    /// The context manager's key for the context, read while it lived.
    key: usize,
    /// The Window the global was bound to (the main realm's), and its slab
    /// generation then.
    window: *engine.Instance,
    /// The world's WindowProxy went on to the next world realm of the same
    /// navigable (`handOnWorldProxies`): this realm's end leaves it alone.
    window_proxy_handed_on: bool = false,
    /// Its main realm is detached, and it is too (`detachWorldRealm`):
    /// `context` is weak.
    detached: bool = false,
    /// It was made for a main realm that was detached already: the observer
    /// hears neither of its making nor of its end.
    untold: bool = false,
    /// The collector has taken its context since. It ends behind the task
    /// (`settleWorldRealms`), and is found no more until then.
    collected: bool = false,
    /// The promises and FrozenArrays of other worlds this realm's own for
    /// them is kept on (`mirrorPromise`, `mirrorFrozenArray`), as WEAK handles OWNED: each mirror is taken off its
    /// source at the realm's end (`dropMirrors`), so a source that outlives
    /// the realm keeps nothing of it alive. Handles whose source was
    /// collected are swept as the list grows (`mirrored_sweep_at`).
    mirrored: std.ArrayListUnmanaged(*ffi.Value) = .empty,
    mirrored_sweep_at: usize = 16,
    /// Its promises for other worlds' promises still to settle (`Mirror`),
    /// cut at its end (`dropMirrors`): their reactions are the source
    /// realms', and must hold nothing of this realm after it.
    pending: std.ArrayListUnmanaged(*Mirror) = .empty,
};

/// A world's WindowProxy waiting for the next world realm of its navigable,
/// after a navigation (`handOnWorldProxies`).
const HandedProxy = struct {
    world: WorldId,
    /// OWNED (v8_Object_Dispose): the detached global proxy.
    proxy: *ffi.Object,
};

/// One agent's worlds, on its record (protocol_agents.AgentRecord.worlds):
/// read and written on the agent's own thread only - the walk reads it in a
/// collection's atomic pause, when nothing else runs there. Freed by the
/// agent's end (`endAgent`). Storage: the agent's allocator (`allocator`).
pub const AgentWorlds = struct {
    /// The agent's allocator (`AgentRecord.allocator`), from the Browser's
    /// heap: given by createAgent, with no default and no fallback - an
    /// allocation here never leaves the agent's heap (audit report-B L3).
    allocator: std.mem.Allocator,
    /// Every world realm, by realm.
    realms: std.AutoHashMapUnmanaged(Context, *WorldRealm) = .empty,
    /// The world realms of each main realm, in the order they were made.
    by_main: std.AutoHashMapUnmanaged(Context, std.ArrayListUnmanaged(*WorldRealm)) = .empty,
    /// The options of the worlds that have a realm, by world.
    definitions: std.AutoHashMapUnmanaged(WorldId, Definition) = .empty,
    /// WindowProxies a navigation kept for the next main realm's worlds.
    handed: std.AutoHashMapUnmanaged(Context, std.ArrayListUnmanaged(HandedProxy)) = .empty,
    /// Bound `realms`', `by_main`'s and `handed`'s tombstones: their keys
    /// are realms, and a page's main realm and its world realms are made
    /// and ended with every navigation for the agent's life
    /// (infra.tombstones.TombstoneGuard; tools/lint_tombstones.zig).
    realms_guard: tombstones.TombstoneGuard = .{},
    by_main_guard: tombstones.TombstoneGuard = .{},
    handed_guard: tombstones.TombstoneGuard = .{},
    /// `definitions`' too: its keys are ids that never come back.
    definitions_guard: tombstones.TombstoneGuard = .{},
    /// engine.installWorldObserver.
    observer: ?*const engine.WorldObserver = null,
    observer_host: ?*anyopaque = null,
    /// The agent has made a world realm: conversions ask the world, and the
    /// walk visits world wrappers, from then on. Never cleared.
    active: bool = false,

    fn alloc(self: *const AgentWorlds) std.mem.Allocator {
        return self.allocator;
    }
};

/// The worlds of `realm`'s agent; null for a realm of no agent createAgent
/// made. From the registry of all agents, under the lock of the process: for
/// what a client asks for, or a page's end. What is asked for each object is
/// `worldsAround`'s to answer.
fn worldsOfRealm(realm: Context) ?*AgentWorlds {
    return protocol_agents.worldsOf(realm.agent orelse return null);
}

/// The worlds of `realm`'s agent while `realm` is one of a page that has a
/// world realm: its main realm, or a world's (`noteAround`). Null for any
/// other, whose objects have no wrapper but in their own realm. A field of the
/// realm's cache, with no look-up and no lock (GitHub #2121): each node that
/// goes asks, and each object that is wrapped in a world. Blink, WebKit and
/// Gecko reach what they keep of an isolate through a field too
/// (`AgentRecord`'s `ownRecordOf` has the names); this one asks nothing of V8,
/// so that a program without it links.
fn worldsAround(realm: Context) ?*AgentWorlds {
    const cache = cacheOf(realm) orelse return null;
    return cache.page_worlds;
}

fn isolateOf(realm: Context) ?*ffi.Isolate {
    return @import("waiting_agent.zig").existingIsolate(realm.agent orelse return null);
}

fn find(worlds: *const AgentWorlds, main: Context, world: WorldId) ?*WorldRealm {
    const list = worlds.by_main.get(main) orelse return null;
    for (list.items) |w| {
        if (w.world == world and !w.collected) return w;
    }
    return null;
}

// ============================================================================
// The gate: whether a conversion has a world to ask
// ============================================================================

/// Whether a conversion of `instance` may need a world's wrapper: false -
/// a few loads, no lookup and no lock - until its Browser has made a world
/// realm (BrowserScope.isolated_worlds_active), so the main world's
/// conversions pay nothing for worlds no one made. A realm of no Browser
/// reads the standalone scope's (runtime.initializeRuntime's: the engine's
/// own tests), and with none has no world.
pub inline fn mayConvertInWorld(instance: *engine.Instance) bool {
    return realmMayHaveWorlds(instance.ctx);
}

/// Whether `isolate`'s agent has made a world realm (`noteActive` tells its
/// node wrapper registry): one call into the isolate's record, no lock - the
/// gate of a conversion with no realm at hand (conversions.memberAcrossWorlds).
pub fn agentHasWorlds(isolate: *ffi.Isolate) bool {
    const registry = node_wrappers.registryOf(isolate) orelse return false;
    return registry.worlds != null;
}

pub fn realmMayHaveWorlds(realm: Context) bool {
    const scope = realm.browserScope() orelse return false;
    return scope.isolated_worlds_active.load(.monotonic);
}

/// The world of the realm converting a value now: the current context's
/// (V8 enters a function's creation context while its callback runs, so
/// inside a binding it is the realm of the running function) - 0 with no
/// script running, or in a realm that is no world realm.
pub fn convertingWorld(isolate: *ffi.Isolate) WorldId {
    const current = ffi.v8_Isolate_GetCurrentContext(isolate) orelse return engine.main_world;
    defer ffi.v8_Context_Dispose(current);
    return worldOfContext(current);
}

/// The world of the realm whose context `context` is (0 for any realm that
/// is no world realm, or a context the context manager does not know).
pub fn worldOfContext(context: *ffi.Context) WorldId {
    const entry = context_manager.getEntry(context) orelse return engine.main_world;
    return entry.world;
}

/// The realm a platform object whose relevant realm is `relevant` is wrapped
/// in for `world`: `relevant` itself for the main world; its world realm
/// for any other - made on first need (code of the world reached an object
/// of a Window realm the world had no realm for yet, `frames[0]` or a
/// frame's document: Blink's WindowProxy::InitializeIfNeeded), with the
/// options the world was defined with. So is an object of a detached realm:
/// the realm is there for as long as script reaches one. Null when the world
/// realm could not be made, or the realm is ending. An object whose relevant
/// realm is no Window realm at all (a realm the adapter did not make as one) is
/// wrapped in `relevant`.
pub fn wrapperRealm(relevant_realm: Context, world: WorldId) ?Context {
    if (world == engine.main_world) return relevant_realm;
    // An object made in a world realm by a path that did not map it to its
    // main realm is the main realm's all the same.
    const relevant = mainRealmOf(relevant_realm);
    const worlds = worldsAround(relevant) orelse worldsOfRealm(relevant) orelse return relevant;
    if (find(worlds, relevant, world)) |w| return w.realm;
    const facts = protocol_realms.windowRealmFacts(relevant) orelse return relevant;
    // Its world realms have ended, and it is to follow.
    if (facts.ending) return null;
    if (!worlds.definitions.contains(world)) return null;
    return makeWorldRealm(worlds, relevant, facts, world) catch |err| {
        log.debug("a world realm made on first need failed: {s}", .{@errorName(err)});
        return null;
    };
}

/// Whether `realm`'s handle of its context is weak: it is detached, and the
/// collector's to take. Who makes an object in it holds the context meanwhile.
pub fn isWeak(realm: Context) bool {
    const cache = cacheOf(realm) orelse return false;
    return cache.detached_holder != null;
}

// ============================================================================
// The operations
// ============================================================================

/// engine.createWorldRealm.
pub fn createWorldRealm(main_realm: Context, options: *const engine.WorldRealmOptions) Error!Context {
    if (options.world == engine.main_world) return main_realm;
    const main = mainRealmOf(main_realm);
    const worlds = worldsOfRealm(main) orelse return error.OperationFailed;
    if (find(worlds, main, options.world)) |w| return w.realm;
    const facts = protocol_realms.windowRealmFacts(main) orelse return error.OperationFailed;
    if (facts.detached) return error.OperationFailed;
    try define(worlds, options);
    errdefer forgetUnused(worlds, options.world);
    return makeWorldRealm(worlds, main, facts, options.world);
}

/// Record the world's definition, unless a realm of it lives and it is.
fn define(worlds: *AgentWorlds, options: *const engine.WorldRealmOptions) Error!void {
    if (worlds.definitions.contains(options.world)) return;
    const alloc = worlds.alloc();
    const name = alloc.dupe(u8, options.name) catch return error.OutOfMemory;
    errdefer alloc.free(name);
    const policy: ?[]u8 = if (options.content_security_policy) |text| alloc.dupe(u8, text) catch return error.OutOfMemory else null;
    errdefer if (policy) |p| alloc.free(p);
    const definition: Definition = .{ .name = name, .universal_access = options.universal_access, .content_security_policy = policy };
    worlds.definitions_guard.beforeInsert(&worlds.definitions);
    worlds.definitions.put(alloc, options.world, definition) catch return error.OutOfMemory;
}

/// `world` has one realm less, or none could be made: with none left, its
/// definition goes.
fn forgetUnused(worlds: *AgentWorlds, world: WorldId) void {
    const kept = worlds.definitions.getPtr(world) orelse return;
    if (kept.realms != 0) return;
    const definition = kept.*;
    _ = worlds.definitions.remove(world);
    worlds.definitions_guard.noteRemoval(&worlds.definitions);
    const alloc = worlds.alloc();
    alloc.free(definition.name);
    if (definition.content_security_policy) |policy| alloc.free(policy);
}

/// engine.worldRealmFor.
pub fn worldRealmFor(main: Context, world: WorldId) ?Context {
    if (world == engine.main_world) return main;
    const worlds = worldsOfRealm(main) orelse return null;
    const w = find(worlds, main, world) orelse return null;
    return w.realm;
}

/// engine.worldOf: no lookup, no lock, for a realm of a Browser that made
/// no world (`realmMayHaveWorlds`) - the host asks it on hot paths (its
/// timer map).
pub fn worldOf(realm: Context) WorldId {
    if (!realmMayHaveWorlds(realm)) return engine.main_world;
    const w = stateOf(realm) orelse return engine.main_world;
    return w.world;
}

/// engine.mainRealmOf, as cheap as `worldOf` without worlds.
pub fn mainRealmOf(realm: Context) Context {
    if (!realmMayHaveWorlds(realm)) return realm;
    const cache = cacheOf(realm) orelse return realm;
    return cache.world_main orelse realm;
}

/// engine.worldInfoOf.
pub fn worldInfoOf(realm: Context) ?engine.WorldInfo {
    // No lookup for a Browser that made no world: the host asks on every
    // eval's code generation check.
    if (!realmMayHaveWorlds(realm)) return null;
    const worlds = worldsAround(realm) orelse return null;
    const w = worlds.realms.get(realm) orelse return null;
    const definition = worlds.definitions.get(w.world) orelse return .{ .world = w.world, .name = "", .universal_access = false, .main = w.main };
    return .{
        .world = w.world,
        .name = definition.name,
        .universal_access = definition.universal_access,
        .content_security_policy = definition.content_security_policy,
        .main = w.main,
    };
}

/// engine.worldRealmsOf.
pub fn worldRealmsOf(main: Context, out: []Context) usize {
    const worlds = worldsOfRealm(main) orelse return 0;
    const list = worlds.by_main.get(main) orelse return 0;
    for (list.items, 0..) |w, i| {
        if (i >= out.len) break;
        out[i] = w.realm;
    }
    return list.items.len;
}

/// engine.installWorldObserver.
pub fn installWorldObserver(agent: *engine.Agent, observer: ?*const engine.WorldObserver, host: ?*anyopaque) void {
    const worlds = protocol_agents.worldsOf(agent) orelse return;
    worlds.observer = observer;
    worlds.observer_host = if (observer != null) host else null;
}

/// Whether script of `realm` - a world realm made with universal access -
/// may reach every origin's objects (cross_origin.zig's IsPlatformObject-
/// SameOrigin): Blink's isolated world security origin, which
/// grantUniveralAccess gives every origin's access.
pub fn hasUniversalAccess(realm: Context) bool {
    const worlds = worldsAround(realm) orelse return false;
    const w = worlds.realms.get(realm) orelse return false;
    const definition = worlds.definitions.get(w.world) orelse return false;
    return definition.universal_access;
}

fn stateOf(realm: Context) ?*WorldRealm {
    // A realm of a page with no world realm is none.
    const worlds = worldsAround(realm) orelse return null;
    return worlds.realms.get(realm);
}

// ============================================================================
// Making a world realm
// ============================================================================

/// HTML "create a new realm" for `main`'s Window in `world`: the context,
/// as protocol_realms.createWindowRealm makes a Window realm's - from the
/// snapshot, around the world's WindowProxy a navigation kept, if any - with
/// the main realm's Window bound to its global. Not entered for its life:
/// it may be made while script runs (a world reaching another frame), and is
/// entered for each call that runs in it, as a frame's realm is.
fn makeWorldRealm(worlds: *AgentWorlds, main: Context, facts: protocol_realms.WindowRealmFacts, world: WorldId) Error!Context {
    const isolate = facts.isolate;
    const allocator = facts.allocator;
    const world_alloc = worlds.alloc();
    // Its wrappers are tied to the main realm's (`wrapped`), which has its context first.
    if (main.engineContext() == null) return error.OperationFailed;
    // The record first: nothing of the engine is made when there is no room.
    const state = world_alloc.create(WorldRealm) catch return error.OutOfMemory;
    errdefer world_alloc.destroy(state);

    const entered_isolate = ffi.v8_Isolate_GetCurrent() != isolate;
    if (entered_isolate) ffi.v8_Isolate_Enter(isolate);
    defer if (entered_isolate) ffi.v8_Isolate_Exit(isolate);

    // The world's WindowProxy a navigation kept for this navigable, OWNED.
    const reused_proxy = takeHandedProxy(worlds, main, world);
    defer if (reused_proxy) |proxy| ffi.v8_Object_Dispose(proxy);

    // The context, as createWindowRealm makes one.
    var restored = false;
    const context: *ffi.Context = blk: {
        if (facts.from_snapshot and @import("protocol.zig").capabilities.restores_snapshots != .unsupported) {
            const index = @backingInt(protocol_realms.WindowContext.of(main.secure_context));
            // [window_agent_microtask_queues] The main realm's window
            // agent's queue: a world's jobs are its Window's agent's.
            const made = if (reused_proxy) |proxy|
                ffi.v8_Context_NewFromSnapshotWithGlobal(isolate, index, proxy, facts.microtask_queue)
            else
                ffi.v8_Context_NewFromSnapshot(isolate, index, facts.microtask_queue);
            restored = made != null;
            if (made) |c| break :blk c;
        }
        const global_template = ffi.v8_FunctionTemplate_InstanceTemplate(protocol_realms.windowTemplate(isolate));
        defer ffi.v8_ObjectTemplate_Dispose(global_template);
        const made = if (reused_proxy) |proxy|
            ffi.v8_Context_NewWithGlobalTemplateAndProxy(isolate, global_template, proxy, facts.microtask_queue)
        else
            ffi.v8_Context_NewWithGlobalTemplate(isolate, global_template, facts.microtask_queue);
        break :blk made orelse return error.OperationFailed;
    };
    // Its own security token (V8's default, its global object): V8 asks the
    // access check on every access to its WindowProxy from another realm,
    // as for any Window realm (cross_origin.zig).
    protocol_agents.restrictCodeGenerationFromStrings(isolate, context);
    @import("isolate_templates.zig").countContext(isolate, .worlds);
    ffi.v8_WebAssembly_InstallAddressDescriptors(isolate, context);
    ffi.v8_Realm_InstallErrorStack(isolate, context);
    // Entered while it is made, and left at the end - it is entered for
    // each call that runs in it. A failure undoes it in createWindowRealm's
    // order: the realm, the global (a reused proxy is left with none, as
    // after the hand-on alone), the entry, the handle.
    ffi.v8_Context_Enter(context);
    var registered = false;
    errdefer {
        if (registered) context_manager.removeContext(context);
        if (reused_proxy != null) ffi.v8_Context_DetachGlobal(context);
        ffi.v8_Context_Exit(context);
        ffi.v8_Context_Dispose(context);
    }

    // The realm, on the agent's record of its realms, with the main realm's
    // timers and event loop.
    const realm = context_manager.getOrCreateWithExternalEventLoop(context, main.timer, main.event_loop, allocator) catch
        return error.OperationFailed;
    registered = true;
    const entry = context_manager.getEntry(context) orelse return error.OperationFailed;
    entry.world = world;
    // Its cache is a world cache: node wrappers are kept in it, beside the
    // node's own slot, which is the main world's.
    if (realm.getV8WrapperCacheStorage()) |storage| {
        const cache: *WrapperCache = @ptrCast(@alignCast(storage));
        cache.world = true;
    }
    // The main realm's settings, Browser and loop: the world has none of its
    // own (Blink: an isolated world's ScriptState shares the frame's
    // ExecutionContext).
    realm.browser_scope = main.browser_scope;
    realm.secure_context = main.secure_context;
    realm.emulates = main.emulates;
    realm.task_sink = main.task_sink;
    realm.principal_realm = main;
    realm.agent_cluster = facts.agent_cluster;
    // Kept after the realm ends (runtime.ContextData.world).
    realm.world = world;

    if (!restored) interface_bindings.installFreshWindowConstructs(isolate, context);
    interface_bindings.installNamespaces(isolate, context);
    shared_array_buffer_exposure.apply(isolate, context, facts.cross_origin_isolated);

    // The main realm's Window, bound to this global (BORROWED by the
    // binding, which the world cache's entry adopts).
    // realm-global: the realm is being made: its WindowProxy is its own
    const global = ffi.v8_Context_Global(context) orelse return error.OperationFailed;
    ffi.v8_Object_SetAlignedPointerInInternalField(global, 0, null);
    // A binding that cannot be made fails the world's realm, undone by the
    // errdefer above [ruling rfail1-9].
    try protocol_realms.bindWindowToGlobal(isolate, context, realm, global, facts.window, allocator);

    // The main realm's window operations (timers, animation frames), as a
    // frame takes its parent's.
    page_realm.defineOnFrame(context, realm, main);

    const key = context_manager.keyOf(context) orelse return error.OperationFailed;
    state.* = .{ .allocator = world_alloc, .realm = realm, .main = main, .world = world, .context = context, .key = key, .window = facts.window };
    worlds.realms_guard.beforeInsert(&worlds.realms);
    worlds.realms.put(world_alloc, realm, state) catch return error.OutOfMemory;
    errdefer {
        _ = worlds.realms.remove(realm);
        worlds.realms_guard.noteRemoval(&worlds.realms);
    }
    worlds.by_main_guard.beforeInsert(&worlds.by_main);
    const by_main = worlds.by_main.getOrPut(world_alloc, main) catch return error.OutOfMemory;
    if (!by_main.found_existing) by_main.value_ptr.* = .empty;
    by_main.value_ptr.append(world_alloc, state) catch return error.OutOfMemory;
    // Both callers have the definition; nothing below fails.
    if (worlds.definitions.getPtr(world)) |definition| definition.realms += 1;
    noteActive(worlds, isolate, main);
    noteAround(worlds, main);
    noteAround(worlds, realm);
    if (cacheOf(realm)) |cache| cache.world_main = main;
    keepMainRealm(main, realm);
    // Its cached `document` (lane docfast1): the Window's Document as this
    // world wraps it, which only a registered world realm can (`wrapperRealm`).
    // A wrapper that could not be made (memory) leaves it undefined until
    // the next entry: the realm is complete by now, and nothing here undoes
    // it.
    // (refreshCachedDocument marks it to try again at its next entry.)
    _ = protocol_realms.refreshCachedDocument(realm, facts.window);
    ffi.v8_Context_Exit(context);

    // One for an object of a frame that has gone: no client can ask for it,
    // and it is left to the collector behind the task that needs it now.
    if (facts.detached) {
        state.untold = true;
        protocol_realms.oweWorlds(main);
        return realm;
    }
    if (worlds.observer) |observer| observer.created(worlds.observer_host, realm);
    return realm;
}

/// The private key, on a world realm's retained store, of its main realm's.
const main_store_key = "crane:world:main";

/// `realm`, a world realm of `main`, keeps `main` from here for as long as the
/// collector finds it: its global wraps `main`'s Window, and its wrappers are of
/// `main`'s objects. (While `main` has a document it is held anyway; one that is
/// detached is not.) The other way round it is the walk that keeps: a node of
/// `main`'s that script reaches, its document above all, keeps each world's
/// wrapper of it (`traceWorldWrappers`).
fn keepMainRealm(main: Context, realm: Context) void {
    const store = realm_global.retainedStore(realm) orelse return;
    defer ffi.v8_Global_Dispose(store);
    const mains = realm_global.retainedStore(main) orelse return;
    defer ffi.v8_Global_Dispose(mains);
    ffi.v8_Object_PrivateRefUpdate(store, main_store_key.ptr, main_store_key.len, mains);
}

/// The agent has a world realm: its Browser's conversions ask the world,
/// and its collections' walks visit world wrappers.
fn noteActive(worlds: *AgentWorlds, isolate: *ffi.Isolate, main: Context) void {
    if (main.browserScope()) |scope| scope.isolated_worlds_active.store(true, .monotonic);
    if (worlds.active) return;
    worlds.active = true;
    node_wrappers.noteWorlds(isolate, worlds);
}

/// `realm` is one of a page that has a world realm from here (`worldsAround`),
/// or null: it has none any more. A world realm's cache goes with it, so only a
/// main realm is told of the end.
fn noteAround(worlds: ?*AgentWorlds, realm: Context) void {
    if (cacheOf(realm)) |cache| cache.page_worlds = worlds;
}

/// The WindowProxy a navigation kept for `main`'s `world`, taken - OWNED -
/// or null.
fn takeHandedProxy(worlds: *AgentWorlds, main: Context, world: WorldId) ?*ffi.Object {
    const list = worlds.handed.getPtr(main) orelse return null;
    for (list.items, 0..) |handed, i| {
        if (handed.world != world) continue;
        _ = list.swapRemove(i);
        return handed.proxy;
    }
    return null;
}

/// A navigation made `new_main` around `old_main`'s WindowProxy
/// (WindowRealmOptions.global_this = window_proxy_of): each world's
/// WindowProxy of `old_main` goes on too - its native info cleared and its
/// global detached, as the main world's (realm_global.handOn, Blink's
/// DisposeContext(kFrameWillBeReused) for every world) - and waits for the
/// next world realm made for that world under `new_main`. Called by
/// protocol_realms.createWindowRealm once `new_main` is recorded.
pub fn handOnWorldProxies(old_main: Context, new_main: Context) void {
    const worlds = worldsOfRealm(old_main) orelse return;
    if (!worlds.active) return;
    const list = worlds.by_main.get(old_main) orelse return;
    if (list.items.len == 0) return;
    const alloc = worlds.alloc();
    worlds.handed_guard.beforeInsert(&worlds.handed);
    const handed = worlds.handed.getOrPut(alloc, new_main) catch return;
    if (!handed.found_existing) handed.value_ptr.* = .empty;
    for (list.items) |w| {
        if (w.window_proxy_handed_on) continue;
        handed.value_ptr.ensureUnusedCapacity(alloc, 1) catch return;
        if (!isLive(w.context)) continue;
        // realm-global: handed on here, once, before the next realm has it (`window_proxy_handed_on`)
        const proxy = ffi.v8_Context_Global(w.context) orelse continue;
        realm_global.handOn(w.context);
        ffi.v8_Context_DetachGlobal(w.context);
        w.window_proxy_handed_on = true;
        handed.value_ptr.appendAssumeCapacity(.{ .world = w.world, .proxy = proxy });
    }
}

// ============================================================================
// Ending world realms
// ============================================================================

/// `main` is detached (protocol_realms.detach): each of its world realms is
/// too, and one that was made for it since. One whose context the collector
/// has taken ends. No script stands that may be of one of them, and the agent
/// is current. The WindowProxies kept for `main` are let go: their navigable
/// has gone on without them, or is gone.
pub fn settleWorldRealms(main: Context) void {
    const worlds = worldsOfRealm(main) orelse return;
    if (!worlds.active) return;
    letHandedGo(worlds, main);
    // One at a time, from a fresh look: the steps of one run what may end or
    // make another.
    while (unsettled(worlds, main)) |w| {
        if (!w.collected and detachWorldRealm(worlds, w)) continue;
        const list = worlds.by_main.getPtr(main) orelse return;
        const at = std.mem.indexOfScalar(*WorldRealm, list.items, w) orelse return;
        _ = list.orderedRemove(at);
        endWorldRealm(worlds, w);
    }
    const list = worlds.by_main.getPtr(main) orelse return;
    if (list.items.len == 0) forgetMain(worlds, main);
}

fn unsettled(worlds: *const AgentWorlds, main: Context) ?*WorldRealm {
    const list = worlds.by_main.get(main) orelse return null;
    for (list.items) |w| if (w.collected or !w.detached) return w;
    return null;
}

/// `w` is as its detached main realm is from here (protocol_realms.detach says
/// each step of it): the observer is told, what its script would still do -
/// timers, animation frames, callbacks, the promises that it waits for - does
/// not come any more, and nothing here holds its context, which goes with the
/// last object that script reaches of it. False when it cannot be: it is to end.
fn detachWorldRealm(worlds: *AgentWorlds, w: *WorldRealm) bool {
    const realm = w.realm;
    const isolate = isolateOf(realm) orelse return false;
    if (!isLive(w.context)) return false;
    const store = realm_global.retainedStore(realm) orelse return false;
    defer ffi.v8_Global_Dispose(store);
    w.detached = true;
    if (worlds.observer) |observer| if (!w.untold) observer.destroyed(worlds.observer_host, realm);
    page_realm.frameWindowDestroyed(realm);
    page_realm.endWindowOperations(realm);
    dropMirrors(w);
    if (cacheOf(realm)) |cache| cache.detach(store);
    if (realm.realm) |record| @import("realm_v8.zig").weakenIntrinsics(record);
    @import("protocol_modules.zig").weakenRealmRecords(isolate, realm);
    protocol_agents.weakenHandlesOf(isolate, store, w.key, retained_key, .stay);
    ffi.v8_Isolate_ContextDisposedNotification(isolate, w.context, true);
    ffi.v8_Global_SetWeakFinalizer(@ptrCast(w.context), w, worldCollected, collectedWorldEnds);
    return true;
}

/// The collector took a detached world realm's context: V8's first pass, where
/// no engine call may be made. Nothing enters the realm from here, and its
/// wrapper cache keeps what went with it until its end
/// (WrapperCache.realm_collected): its main realm may have gone in the same
/// collection.
fn worldCollected(data: ?*anyopaque, _: usize) callconv(.c) void {
    const w: *WorldRealm = @ptrCast(@alignCast(data orelse return));
    w.collected = true;
    w.realm.engine_ctx = null;
    w.realm.engine_gone = true;
    if (w.realm.realm) |record| record.engine_realm = null;
    if (cacheOf(w.realm)) |cache| cache.realm_collected = true;
}

/// The agent's safe point after that collection, which a script may stand
/// around: the end comes behind it. (Not asked for a realm that has ended
/// since: its handle's end takes this back.)
fn collectedWorldEnds(data: ?*anyopaque, _: usize) callconv(.c) void {
    const w: *WorldRealm = @ptrCast(@alignCast(data orelse return));
    protocol_realms.oweWorlds(w.main);
}

/// Every world realm of `main` ends - the most recent first - and the
/// WindowProxies kept for them are let go: the first step of `main`'s end
/// (protocol_realms), its only caller. No host ends a world
/// while its main realm lives (lane rc9 removed that host-only operation):
/// Blink ends every world of a frame with the frame (WindowProxyManager::
/// ClearForNavigation, ClearForClose).
pub fn destroyWorldRealms(main: Context) void {
    const worlds = worldsOfRealm(main) orelse return;
    if (!worlds.active) return;
    destroyWorldRealmsIn(worlds, main);
}

/// `destroyWorldRealms` on the agent's record: `main` leaves `by_main` and
/// `handed` whatever its world realms' ends do.
fn destroyWorldRealmsIn(worlds: *AgentWorlds, main: Context) void {
    while (true) {
        const list = worlds.by_main.getPtr(main) orelse break;
        const w = list.pop() orelse {
            forgetMain(worlds, main);
            break;
        };
        endWorldRealm(worlds, w);
    }
    letHandedGo(worlds, main);
}

/// `main` has no world realm any more: its list goes.
fn forgetMain(worlds: *AgentWorlds, main: Context) void {
    var gone = worlds.by_main.fetchRemove(main) orelse return;
    worlds.by_main_guard.noteRemoval(&worlds.by_main);
    gone.value.deinit(worlds.alloc());
    noteAround(null, main);
}

/// The WindowProxies that wait for a world realm of `main` are let go.
fn letHandedGo(worlds: *AgentWorlds, main: Context) void {
    const kv = worlds.handed.fetchRemove(main) orelse return;
    worlds.handed_guard.noteRemoval(&worlds.handed);
    var proxies = kv.value;
    for (proxies.items) |handed| ffi.v8_Object_Dispose(handed.proxy);
    proxies.deinit(worlds.alloc());
}

/// A context handle that still reaches its context.
fn isLive(context: *ffi.Context) bool {
    return !ffi.v8_Global_IsEmpty(@ptrCast(context));
}

/// The end of one world realm (Blink's LocalWindowProxy::DisposeContext for
/// an isolated world): the observer told, its window operations ended, the
/// callbacks its script registered let go weak, its global severed from the
/// Window - which stays: it is the main realm's - its realm retired by the
/// context manager (its wrapper cache's end lets go of every wrapper and of
/// the counted references its node wrappers held), V8 told, its handle
/// released. Of a detached one, that is what `detachWorldRealm` left. `w` is
/// off the main realm's list already.
fn endWorldRealm(worlds: *AgentWorlds, w: *WorldRealm) void {
    const alloc = w.allocator;
    defer alloc.destroy(w);
    // Last: what the end runs may still ask for the world's name.
    defer {
        if (worlds.definitions.getPtr(w.world)) |definition| definition.realms -= 1;
        forgetUnused(worlds, w.world);
    }
    // What a function of the world answers for its origin from now on: its
    // page's, or every one (`hasUniversalAccess`, which reads the record).
    if (isLive(w.context)) protocol_realms.keepOrigin(w.main, w.context, hasUniversalAccess(w.realm));
    if (worlds.observer) |observer| if (!w.detached and !w.untold) observer.destroyed(worlds.observer_host, w.realm);
    if (worlds.realms.remove(w.realm)) worlds.realms_guard.noteRemoval(&worlds.realms);
    const realm = w.realm;
    if (cacheOf(realm)) |cache| cache.world_main = null;
    const context = w.context;
    const isolate = isolateOf(realm);

    // Its timers and animation frame callbacks end - the ones it set, in
    // its Window's map (the host tells a world realm from its main realm by
    // engine.worldOf and ends only the world's: browser/Context.zig) - then
    // its window operations: nothing reaches the host's steps through it
    // again.
    page_realm.frameWindowDestroyed(realm);
    page_realm.endWindowOperations(realm);

    // Its promises for other worlds' promises are taken off them.
    dropMirrors(w);

    // Its wrappers' links to other realms' wrappers of the same objects are
    // cut (`cutWorldLinks`).
    if (isLive(context)) cutWorldLinks(w);

    if (isLive(context)) {
        // The callbacks this realm's script registered on objects - the
        // page's nodes' listeners included - tagged with its key: kept from
        // its retained store and made weak (protocol_realms.endRealm's
        // rule), so a listener closing over the world does not keep it.
        if (realm_global.retainedStore(realm)) |store| {
            defer ffi.v8_Global_Dispose(store);
            if (isolate) |iso| protocol_agents.weakenHandlesOf(iso, store, w.key, retained_key, .go);
        }
        // The global names the Window no more: a world function script
        // still holds finds no Window, not one the main realm freed.
        if (!w.window_proxy_handed_on) realm_global.clearInstance(context, w.window);
    }

    // The realm: its cache lets go of its wrappers (a node wrapper's
    // reference with it), its Window's entry is taken out and the Window
    // left to its main realm (ContextEntry.world), and the entry retired.
    context_manager.removeContextByKey(w.key, .freed);

    if (!w.detached and isLive(context)) {
        if (isolate) |iso| ffi.v8_Isolate_ContextDisposedNotification(iso, context, true);
    }
    ffi.v8_Context_Dispose(context);
}

/// The agent ends: its world realms ended with their main realms (or with
/// the agent's realms, context_manager.endAgentRealms -> `endAllOfAgent`);
/// what is left of the record goes.
/// `isolate` null: the agent never got one.
pub fn endAgent(isolate: ?*ffi.Isolate, worlds: *AgentWorlds) void {
    const alloc = worlds.alloc();
    if (isolate) |iso| node_wrappers.noteWorlds(iso, null);
    if (worlds.realms.count() != 0) log.err("the agent ended with {d} world realm(s) still alive", .{worlds.realms.count()});
    var lists = worlds.by_main.valueIterator();
    while (lists.next()) |list| list.deinit(alloc);
    worlds.by_main.deinit(alloc);
    var proxies = worlds.handed.valueIterator();
    while (proxies.next()) |list| {
        for (list.items) |handed| ffi.v8_Object_Dispose(handed.proxy);
        list.deinit(alloc);
    }
    worlds.handed.deinit(alloc);
    var definitions = worlds.definitions.valueIterator();
    while (definitions.next()) |definition| {
        alloc.free(definition.name);
        if (definition.content_security_policy) |policy| alloc.free(policy);
    }
    worlds.definitions.deinit(alloc);
    var states = worlds.realms.valueIterator();
    while (states.next()) |state| state.*.allocator.destroy(state.*);
    worlds.realms.deinit(alloc);
    worlds.* = .{ .allocator = alloc };
}

/// Every world realm of the agent ends - before its realms do
/// (context_manager.endAgentRealms): a world realm's Window is its main
/// realm's, which the agent's end frees.
pub fn endAllOfAgent(isolate: *ffi.Isolate) void {
    const worlds = protocol_agents.worldsOf(isolate) orelse return;
    while (true) {
        var mains = worlds.by_main.keyIterator();
        const main = (mains.next() orelse break).*;
        destroyWorldRealmsIn(worlds, main);
    }
    // Proxies kept for a main realm that never made its world realms again.
    while (true) {
        var mains = worlds.handed.keyIterator();
        const main = (mains.next() orelse break).*;
        destroyWorldRealmsIn(worlds, main);
    }
}

// ============================================================================
// Values across worlds
// ============================================================================

/// JavaScript null, as a value to hand back (V8's null is a root: it is
/// never absent).
fn jsNull(isolate: *ffi.Isolate) *ffi.Value {
    return ffi.v8_Null(isolate) orelse invariant.fail(@src(), "an isolate always has null");
}

/// `value`, about to reach script of the realm whose context is `context` -
/// a JSValue an impl hands back (an attribute's, an operation's: a value it
/// stored, a traced value) or a callback's argument - as a value of that
/// realm's world (engine section 4.2a): Blink's WorldSafeV8Reference::
/// GetAcrossWorld (third_party/blink/renderer/platform/bindings/
/// world_safe_v8_reference.h and .cc, ToWorldSafeValue; BSD-3 - reproduced,
/// not copied), so no object of one world reaches another's script:
/// - a primitive is every world's: kept;
/// - an object made in the target realm's world: kept;
/// - a platform object of another world: the target world's wrapper of the
///   same instance (one object, a wrapper per world), or - for one with no
///   instance - a new one there, of the same node (held_objects.zig) or, where
///   its interface has no state, of nothing (stateless_objects.zig);
/// - an observable array of another world (a document's adoptedStyleSheets):
///   the target world's own, of the same list (observable_array.zig inWorld);
/// - a promise of another world: the target world's promise for it, settled
///   with the value across worlds (`mirrorPromise`: Blink's
///   ScriptPromiseProperty keeps a promise per world);
/// - any other object of another world: structured-cloned into the target
///   realm - and null when it cannot be (a function, a symbol inside), as
///   Blink's serialization swallows the exception and answers null (`Clone`).
/// The worlds are compared - the value's creation context's against the
/// target context's - before any conversion work. OWNED: a new handle; null
/// when `value` is kept as it is. OutOfMemory when a platform object's
/// wrapper in the target world could not be recorded in its world realm's
/// wrapper cache: the caller's step fails, never a null in its place (lane
/// traceerr1, ruling traceerr1-4; Blink's world wrapper cannot fail).
///
/// THE FAST PATH is the callers': they ask only for a `.handle` value of a
/// realm whose Browser made an isolated world (`realmMayHaveWorlds`: two
/// loads, no lookup), so a page with no world pays one predictable branch.
pub fn acrossWorlds(isolate: *ffi.Isolate, value: *ffi.Value, context: *ffi.Context) error{OutOfMemory}!?*ffi.Value {
    if (!ffi.v8_Value_IsObject(value)) return null;
    // The worlds first: the common case - the value is the target world's
    // own - does no conversion work.
    const target_world = worldOfContext(context);
    const creation = ffi.v8_Object_GetCreationContext(@ptrCast(value)) orelse return null;
    defer ffi.v8_Context_Dispose(creation);
    const source_world = worldOfContext(creation);
    if (source_world == target_world) return null;

    // A platform object: its wrapper in the target world.
    if (@import("platform_anchor.zig").instanceOf(@ptrCast(value))) |raw| {
        const instance: *engine.Instance = @ptrCast(@alignCast(raw));
        const wrapper = try @import("conversions.zig").instanceToV8InWorld(isolate, instance, target_world);
        // An undefined is the conversion's own (no wrapper there): owned.
        if (ffi.v8_Value_IsUndefined(wrapper)) return wrapper;
        return ffi.v8_Global_Clone(wrapper) orelse jsNull(isolate);
    }

    // A platform object with no instance (held_objects.zig): the target
    // world's own, of the same node.
    if (try @import("held_objects.zig").inWorld(isolate, @ptrCast(value), context, target_world)) |held| return @ptrCast(held);

    // One whose interface has no state (stateless_objects.zig): an object of
    // the target world's own.
    if (try @import("stateless_objects.zig").inWorld(isolate, @ptrCast(value), creation, target_world)) |own| return own;

    // An observable array: the target world's own array of the same list.
    if (try @import("observable_array.zig").inWorld(isolate, value, context, target_world)) |own| return own;

    // A promise: the target world's own promise for it (`mirrorPromise`) -
    // a structured clone cannot carry one.
    if (ffi.v8_Value_IsPromise(value)) {
        const source_realm = context_manager.get(creation) orelse return jsNull(isolate);
        return mirrorPromise(isolate, value, source_realm, context, .value);
    }

    // Any other object: a structured clone into the target realm, its
    // exceptions swallowed (`Clone`).
    var clone: Clone = .{
        .source_realm = context_manager.get(creation) orelse return jsNull(isolate),
        .target_realm = context_manager.get(context) orelse return jsNull(isolate),
        .value = value,
    };
    var exception: ?*ffi.Value = null;
    _ = ffi.v8_RunCatching(isolate, Clone.run, &clone, &exception);
    if (exception) |thrown| ffi.v8_Global_Dispose(thrown);
    return clone.result orelse jsNull(isolate);
}

/// What the browser itself made as an operation's result, around platform
/// objects or script's own values: the operation's IDL type says it (codegen's
/// `made_results`), for the value looks like any other. `.value` is what it did
/// not make: an `any`, a platform object, a primitive.
pub const Made = enum { value, sequence, frozen_array, dictionary };

/// `value`, an operation's result or the promise of one, as script of `context`'s
/// realm reads it (`acrossWorlds`), where the browser made it (`made`): an array
/// or an object of that realm's own, each part across worlds. WebIDL 3.2.17,
/// 3.2.20 and 3.2.27 make it in the realm that asked, and in Blink that is the
/// calling world's (ToV8Traits<IDLSequence<T>> and a dictionary's ToV8 take its
/// ScriptState). A structured clone, which is what another object becomes,
/// carries no platform object - getRegistrations() was null, and Playwright could
/// not write the storage of a site with a service worker - and copies what the
/// world itself had put in, a stream's chunk (GitHub #1647).
/// OWNED; null when `value` is kept as it is. OutOfMemory as `acrossWorlds`'s,
/// for any part.
pub fn resultAcrossWorlds(isolate: *ffi.Isolate, value: *ffi.Value, context: *ffi.Context, made: Made) error{OutOfMemory}!?*ffi.Value {
    if (made == .value) return acrossWorlds(isolate, value, context);
    if (!ffi.v8_Value_IsObject(value)) return null;
    const creation = ffi.v8_Object_GetCreationContext(@ptrCast(value)) orelse return null;
    defer ffi.v8_Context_Dispose(creation);
    if (worldOfContext(creation) == worldOfContext(context)) return null;
    if (ffi.v8_Value_IsPromise(value)) return mirrorPromise(isolate, value, context_manager.get(creation) orelse return jsNull(isolate), context, made);
    if (made == .dictionary) return try dictionaryAcrossWorlds(isolate, @ptrCast(value), creation, context) orelse jsNull(isolate);
    if (!ffi.v8_Value_IsArray(value)) return acrossWorlds(isolate, value, context);
    const array = try arrayAcrossWorlds(isolate, value, creation, context) orelse return jsNull(isolate);
    if (made == .frozen_array and !ffi.v8_Object_Freeze(@ptrCast(array), context)) {
        ffi.v8_Global_Dispose(array);
        return jsNull(isolate);
    }
    return array;
}

/// `value`, the array a FrozenArray<T> attribute's getter returned - the
/// binding knows the IDL type at compile time (codegen's
/// `Meta.frozen_array_attributes`, binding_plumbing.finishGetter) - as script
/// of `context`'s realm reads it: an array of another world becomes that
/// realm's own frozen array of the same elements, each across worlds
/// (`acrossWorlds`: a node or a port is its wrapper there). Blink's
/// FrozenArray makes its JS array per world (third_party/blink/renderer/
/// bindings/core/v8/frozen_array_base.cc, FrozenArrayBase::ToV8; BSD-3 -
/// reproduced, not copied). One per (array, world realm), kept on the array
/// as a promise's mirror is (`keepMirror`; taken off at the realm's end):
/// the world reads one array until the attribute's value changes - the
/// impl hands out a new array - as the page does. A value that is no array
/// goes as `acrossWorlds` takes it. OWNED; null when `value` is kept as it is.
/// OutOfMemory as `acrossWorlds`'s, for any element.
pub fn frozenArrayAcrossWorlds(isolate: *ffi.Isolate, value: *ffi.Value, context: *ffi.Context) error{OutOfMemory}!?*ffi.Value {
    if (!ffi.v8_Value_IsArray(value)) return acrossWorlds(isolate, value, context);
    const target_world = worldOfContext(context);
    const creation = ffi.v8_Object_GetCreationContext(@ptrCast(value)) orelse return null;
    defer ffi.v8_Context_Dispose(creation);
    if (worldOfContext(creation) == target_world) return null;
    return mirrorFrozenArray(isolate, value, creation, context);
}

/// `frozenArrayAcrossWorlds`'s array for `context`'s realm: kept (a world
/// realm's), or made - each element of `source` across worlds, then frozen
/// (WebIDL 3.2.36: "SetIntegrityLevel(array, "frozen")").
fn mirrorFrozenArray(isolate: *ffi.Isolate, source: *ffi.Value, source_context: *ffi.Context, context: *ffi.Context) error{OutOfMemory}!*ffi.Value {
    const target_realm = context_manager.get(context) orelse return jsNull(isolate);
    const state = stateOf(target_realm);
    if (state != null) if (ffi.v8_Object_RealmEntryGet(source, .world_mirrors, context)) |kept| return kept;
    const made = try arrayAcrossWorlds(isolate, source, source_context, context) orelse return jsNull(isolate);
    if (!ffi.v8_Object_Freeze(@ptrCast(made), context)) {
        ffi.v8_Global_Dispose(made);
        return jsNull(isolate);
    }
    if (state) |w| keepMirror(w, source, made);
    return made;
}

/// A new array of `context`'s realm with the elements of `source`, each across
/// worlds. OWNED; null when it could not be made.
fn arrayAcrossWorlds(isolate: *ffi.Isolate, source: *ffi.Value, source_context: *ffi.Context, context: *ffi.Context) error{OutOfMemory}!?*ffi.Value {
    const length = ffi.v8_Array_Length(@ptrCast(source));
    const array = ffi.v8_Array_NewInContext(context, @intCast(length)) orelse return null;
    const made: *ffi.Value = @ptrCast(array);
    var whole = false;
    defer if (!whole) ffi.v8_Global_Dispose(made);
    var index: u32 = 0;
    while (index < length) : (index += 1) {
        const element = ffi.v8_Array_Get(source_context, @ptrCast(source), index) orelse return null;
        defer ffi.v8_Global_Dispose(element);
        const across = try acrossWorlds(isolate, element, context);
        defer if (across) |converted| ffi.v8_Global_Dispose(converted);
        if (!ffi.v8_Array_Set(array, context, index, across orelse element)) return null;
    }
    whole = true;
    return made;
}

/// A new object of `context`'s realm with the members of `source`, a dictionary's
/// object, in their order, each across worlds. OWNED; null when it could not be
/// made.
fn dictionaryAcrossWorlds(isolate: *ffi.Isolate, source: *ffi.Object, source_context: *ffi.Context, context: *ffi.Context) error{OutOfMemory}!?*ffi.Value {
    const names = ffi.v8_Object_GetOwnPropertyNamesAsStrings(source_context, source) orelse return null;
    defer ffi.v8_Global_Dispose(@ptrCast(names));
    const object = ffi.v8_Object_NewInContext(context) orelse return null;
    const made: *ffi.Value = @ptrCast(object);
    var whole = false;
    defer if (!whole) ffi.v8_Global_Dispose(made);
    const count = ffi.v8_Array_Length(names);
    var index: u32 = 0;
    while (index < count) : (index += 1) {
        const name = ffi.v8_Array_Get(source_context, names, index) orelse return null;
        defer ffi.v8_Global_Dispose(name);
        const member = ffi.v8_Object_Get(source, source_context, name) orelse return null;
        defer ffi.v8_Global_Dispose(member);
        const across = try acrossWorlds(isolate, member, context);
        defer if (across) |converted| ffi.v8_Global_Dispose(converted);
        if (!ffi.v8_Object_CreateDataProperty(object, context, @ptrCast(name), across orelse member)) return null;
    }
    whole = true;
    return made;
}

/// `acrossWorlds`'s structured clone of `value` from `source_realm` into
/// `target_realm`, run under a TryCatch: what cannot be cloned - a function,
/// a node inside, a getter that throws - answers null with nothing left
/// pending, as Blink's SerializedScriptValue::SerializeAndSwallowExceptions
/// does for WorldSafeV8Reference.
///
/// Not for storage (lane stateser1, queue 145): StructuredSerializeInternal
/// with forStorage false and no transfer list, then StructuredDeserialize
/// into the target realm - structuredClone()'s pair. A WebAssembly.Module
/// clones, and shared memory of a cross-origin isolated page reaches the
/// world over the same memory; a target that may not receive it (no
/// cross-origin isolated capability, another agent cluster) fails the
/// deserialization, and the value is null. Blink's ToWorldSafeValue
/// serializes with SerializeOptions(), kNotForStorage, and answers null
/// when the serialization holds shared memory its target's execution
/// context may not take (bindings/core/v8/world_safe_v8_reference.cc,
/// serialization/serialized_script_value.cc; chromium 6b163243b6); WebKit's
/// cloneAcrossWorlds serializes with SerializationForStorage::No,
/// SerializationContext::CloneAcrossWorlds (bindings/js/JSDOMWrapper.cpp;
/// WebKit 23e9a38d9447). Gecko has no clone across worlds (Xray wrappers).
/// BSD-3 / BSD-2 - reproduced, not copied.
///
/// A file-backed Blob or File inside is carried as a handle in the
/// serialization's sidecar, its file not read (lane blobsync1): the target
/// world's Blob shares its data and reads the file when script reads it, so
/// a file that cannot be read no longer makes the value null. Blink's
/// WorldSafeV8Reference::ToWorldSafeValue clones through
/// SerializedScriptValue::SerializeAndSwallowExceptions, whose
/// SerializedScriptValue keeps the BlobDataHandles
/// (third_party/blink/renderer/platform/bindings/world_safe_v8_reference.cc;
/// bindings/core/v8/serialization/serialized_script_value.cc and
/// v8_script_value_serializer.cc AttachBlob, chromium a2f044cad5e0; BSD-3 -
/// reproduced, not copied).
const Clone = struct {
    source_realm: Context,
    target_realm: Context,
    value: *ffi.Value,
    result: ?*ffi.Value = null,

    fn run(data: ?*anyopaque) callconv(.c) void {
        const self: *Clone = @ptrCast(@alignCast(data.?));
        const protocol = @import("protocol.zig");
        const alloc = self.source_realm.allocator;
        var serialized = protocol.structuredSerializeWithTransfer(self.source_realm, .{ .handle = .{ .ptr = self.value } }, &.{}, nothingTransferable, null, alloc) catch return;
        defer serialized.deinit(alloc);
        const cloned = protocol.structuredDeserializeWithOptions(self.target_realm, serialized.serialized, .{
            .array_buffers = serialized.array_buffers,
            .shared_memory = serialized.shared_memory,
            .attachments = serialized.attachments,
        }) catch return;
        switch (cloned.value) {
            .handle => |h| self.result = @ptrCast(@alignCast(h.ptr)),
            else => cloned.release(),
        }
    }

    /// The transfer list is empty, so nothing is ever asked.
    fn nothingTransferable(_: ?*anyopaque, _: *runtime.Instance) runtime.TransferableState {
        return .not_transferable;
    }
};

/// The target world's promise for `source`, a promise of another world:
/// Blink's ScriptPromiseProperty, which keeps one promise per world and
/// settles each with the value as that world sees it (third_party/blink/
/// renderer/bindings/core/v8/script_promise_property.h, ScriptPromiseProperty
/// ::Promise(DOMWrapperWorld&); BSD-3 - reproduced, not copied).
///
/// For a world realm, one per (promise, realm): kept on `source` as the
/// realm's entry under the key every realm's mirrors share (`keepMirror`), so
/// the world reads one promise every time
/// (`document.fonts.ready === document.fonts.ready` in a world too). Nothing
/// of `source` keeps the world realm once it ends (`dropMirrors`): the kept
/// promise is taken off every source still alive, and the reaction that
/// settles it - made in `source_realm`, so its functions are the source
/// world's - lets go of the world's resolver (`Mirror.resolver`). A main
/// realm reading a world's promise (one a world stored in a page object) is
/// handed a new one each read, its reaction the main realm's.
///
/// Marked handled: a rejection is reported once, by `source`'s own realm.
/// `made`: what the browser settles `source` with (`resultAcrossWorlds`), the
/// same for every read of one promise.
/// OWNED; null when it cannot be made.
fn mirrorPromise(isolate: *ffi.Isolate, source: *ffi.Value, source_realm: Context, context: *ffi.Context, made: Made) *ffi.Value {
    const target_realm = context_manager.get(context) orelse return jsNull(isolate);
    const state = stateOf(target_realm);
    // The one this realm made before, found by its creation context.
    if (state != null) if (ffi.v8_Object_RealmEntryGet(source, .world_mirrors, context)) |kept| return kept;
    // Nobody settles a promise for a page that has gone, and one that waited
    // for `source` would hold the realm, which only the collector ends now.
    const never = if (state) |w| w.detached and ffi.v8_Promise_State(@ptrCast(source)) == 0 else false;
    const resolver = ffi.v8_PromiseResolver_New(context) orelse return jsNull(isolate);
    const promise: *ffi.Value = @ptrCast(ffi.v8_PromiseResolver_GetPromise(resolver) orelse {
        ffi.v8_PromiseResolver_Dispose(resolver);
        return jsNull(isolate);
    });
    ffi.v8_Promise_MarkAsHandled(promise);
    if (never) {
        ffi.v8_PromiseResolver_Dispose(resolver);
        return promise;
    }
    const mirror_alloc = protocol_agents.allocatorOf(isolate);
    const mirror = mirror_alloc.create(Mirror) catch {
        ffi.v8_PromiseResolver_Dispose(resolver);
        ffi.v8_Global_Dispose(promise);
        return jsNull(isolate);
    };
    mirror.* = .{ .allocator = mirror_alloc, .resolver = resolver, .realm = target_realm, .made = made };
    // A world realm's: on its pending list, to be cut at its end. No room:
    // no mirror.
    if (state) |w| w.pending.append(w.allocator, mirror) catch {
        mirror.release();
        ffi.v8_Global_Dispose(promise);
        return jsNull(isolate);
    };
    if (state) |w| mirror.index = w.pending.items.len - 1;
    // The reaction: the source's realm's for a world realm's mirror (its
    // functions hold nothing of the world), the target's otherwise. Fails
    // only when that realm's end is under way: no mirror then, and what it
    // holds is freed here (`data` stays the caller's).
    const reaction_realm = if (state != null) source_realm else target_realm;
    @import("protocol_promises.zig").reactToPromise(reaction_realm, .{ .handle = .{ .ptr = source } }, &Mirror.steps, mirror) catch {
        mirror.release();
        ffi.v8_Global_Dispose(promise);
        return jsNull(isolate);
    };
    if (state) |w| keepMirror(w, source, promise);
    return promise;
}

/// Keep `kept`, a value of the world realm whose context `context` is, as long as
/// the object `source` of another world lives, or that realm (`keepMirror`).
pub fn keepInWorld(context: *ffi.Context, source: *ffi.Value, kept: *ffi.Value) void {
    keepMirror(stateOf(context_manager.get(context) orelse return) orelse return, source, kept);
}

/// Keep `kept`, `w`'s value for `source` - its promise for a promise, its
/// frozen array for a FrozenArray - on `source`, as `w`'s entry under the
/// one key every realm's mirrors share (ffi.RealmEntryKind.world_mirrors:
/// the realm is the entry's creation context, never a part of the key - a
/// key per realm was a name V8 registered for the isolate's life, GitHub
/// #693) - and a weak handle of `source` on `w`, to take it off at `w`'s
/// end. When there is no room for the handle the promise is not kept (the
/// next read makes another).
fn keepMirror(w: *WorldRealm, source: *ffi.Value, kept: *ffi.Value) void {
    const weak = ffi.v8_Global_Clone(source) orelse return;
    w.mirrored.append(w.allocator, weak) catch {
        ffi.v8_Global_Dispose(weak);
        return;
    };
    ffi.v8_Global_SetWeak(@ptrCast(weak), null, noteSourceCollected);
    ffi.v8_Object_RealmEntrySet(source, .world_mirrors, kept);
    if (w.mirrored.items.len < w.mirrored_sweep_at) return;
    // The sources the collector took: their handles are empty.
    var i: usize = 0;
    while (i < w.mirrored.items.len) {
        if (ffi.v8_Global_IsEmpty(w.mirrored.items[i])) {
            ffi.v8_Global_Dispose(w.mirrored.swapRemove(i));
        } else i += 1;
    }
    w.mirrored_sweep_at = @max(16, w.mirrored.items.len * 2);
}

/// A kept mirror's source was collected: its handle is empty now, swept by
/// `keepMirror` or disposed at the realm's end. (V8's first pass: nothing
/// may be done here.)
fn noteSourceCollected(data: ?*anyopaque, length_in_bytes: usize) callconv(.c) void {
    _ = data;
    _ = length_in_bytes;
}

/// `w` ends: nothing of another world's promise keeps it alive after. Its
/// entry on each source still alive is taken off it (the entries made in
/// `w`'s context; the private property with the last of them) - and each
/// mirror still pending lets go of its resolver (`Mirror.cut`): the
/// reaction, the source realm's, settles or drops it later with nothing to
/// do.
fn dropMirrors(w: *WorldRealm) void {
    for (w.pending.items) |mirror| mirror.cut();
    w.pending.deinit(w.allocator);
    w.pending = .empty;
    defer {
        for (w.mirrored.items) |weak| ffi.v8_Global_Dispose(weak);
        w.mirrored.deinit(w.allocator);
        w.mirrored = .empty;
    }
    if (w.mirrored.items.len == 0 or !isLive(w.context)) return;
    for (w.mirrored.items) |weak| {
        if (!ffi.v8_Global_IsEmpty(weak)) ffi.v8_Object_RealmEntryDelete(weak, .world_mirrors, w.context);
    }
}

/// A world's promise for another world's (`mirrorPromise`): its resolver,
/// settled once by the reaction to the source. Freed when the reaction ends
/// (it settles, or is dropped); a world realm's is on the realm's `pending`
/// list until then, or until the realm's end cuts it.
const Mirror = struct {
    allocator: std.mem.Allocator,
    /// The target realm's resolver, OWNED; null once the target realm ended
    /// (`cut`).
    resolver: ?*ffi.PromiseResolver,
    /// The target realm: read only while `resolver` is set.
    realm: Context,
    /// What the browser fulfills the source with.
    made: Made,
    /// Its place on its world realm's `pending` list; null for a main
    /// realm's mirror, which is on none.
    index: ?usize = null,

    const steps: engine.PromiseReactionSteps = .{ .fulfilled = fulfilled, .rejected = rejected, .dropped = dropped };

    fn fulfilled(data: ?*anyopaque, value: engine.JSValue) void {
        settle(@ptrCast(@alignCast(data.?)), value, false);
    }

    fn rejected(data: ?*anyopaque, reason: engine.JSValue) void {
        settle(@ptrCast(@alignCast(data.?)), reason, true);
    }

    /// The reaction's realm ended, or the source was collected, first: the
    /// world's promise stays pending.
    fn dropped(data: ?*anyopaque) void {
        const self: *Mirror = @ptrCast(@alignCast(data.?));
        self.release();
    }

    fn settle(self: *Mirror, value: engine.JSValue, is_rejection: bool) void {
        defer self.release();
        const resolver = self.resolver orelse return;
        const entered = @import("protocol_support.zig").enter(self.realm) catch return;
        defer entered.leave();
        const context = entered.context();
        const raw = @import("realm_entry.zig").EngineValue.of(entered.isolate, context, value) catch return;
        defer raw.release();
        // The value as the target world sees it. A platform object whose
        // wrapper there could not be recorded rejects the world's promise
        // with an Error of its own - never settles it with a null in the
        // object's place (lane traceerr1, ruling traceerr1-4).
        const across = resultAcrossWorlds(entered.isolate, raw.ptr, context, if (is_rejection) .value else self.made) catch {
            const text = "Out of memory mirroring the promise's value into this world";
            const message = ffi.v8_String_NewFromUtf8(entered.isolate, text, text.len) orelse return;
            defer ffi.v8_String_Dispose(message);
            const failure = ffi.v8_Exception_ErrorInContext(context, message) orelse return;
            defer ffi.v8_Value_Dispose(failure);
            _ = ffi.v8_PromiseResolver_Reject(resolver, context, failure);
            return;
        };
        defer if (across) |converted| ffi.v8_Global_Dispose(converted);
        const settled = across orelse raw.ptr;
        _ = if (is_rejection)
            ffi.v8_PromiseResolver_Reject(resolver, context, settled)
        else
            ffi.v8_PromiseResolver_Resolve(resolver, context, settled);
    }

    /// The target world realm ends (`dropMirrors`, which empties its list
    /// after): the resolver goes, and the reaction finds nothing to settle.
    fn cut(self: *Mirror) void {
        if (self.resolver) |resolver| ffi.v8_PromiseResolver_Dispose(resolver);
        self.resolver = null;
        self.index = null;
    }

    /// The end of the record: off its realm's list (the realm lives while
    /// the resolver is set), its resolver released.
    fn release(self: *Mirror) void {
        if (self.resolver) |resolver| {
            if (self.index) |index| if (stateOf(self.realm)) |w| {
                _ = w.pending.swapRemove(index);
                if (index < w.pending.items.len) w.pending.items[index].index = index;
            };
            ffi.v8_PromiseResolver_Dispose(resolver);
        }
        const alloc = self.allocator;
        alloc.destroy(self);
    }
};

// ============================================================================
// The walk and node teardown
// ============================================================================

/// The walk named `instance`'s node (engine.traceNodeWrapper, in a
/// collection's atomic pause): its wrapper in each world realm of its
/// relevant realm is kept too - Blink's DOMDataStore for a non-main world is
/// an ephemeron table keyed by the object, so a world's wrapper lives while
/// the walk keeps the object's tree. Read-only; no allocation; no V8 call but
/// the visitor's.
pub fn traceWorldWrappers(worlds: *const AgentWorlds, instance: *engine.Instance, visitor: *anyopaque) void {
    const list = worlds.by_main.get(instance.ctx) orelse return;
    for (list.items) |w| {
        const storage = w.realm.getV8WrapperCacheStorage() orelse continue;
        const cache: *const WrapperCache = @ptrCast(@alignCast(storage));
        cache.traceWorldEntry(instance, visitor);
    }
}

/// engine.keepWrapperInYoungCollections for a node, the worlds' half
/// (node_wrappers.keepInYoungCollections): `instance`, a node, keeps values
/// for script from now on - its wrapper in each world realm of its relevant
/// realm is kept by young-generation collections from here, as its main
/// world's is. A node wrapped only in a world is held by that world's
/// wrapper alone, and the walk that traces its listeners visits held nodes
/// only. `worlds` is the agent's (its registry's, non-null only once a world
/// realm was made: an agent with none pays nothing). On the agent's thread,
/// outside the collector.
pub fn keepNodeWrappersInYoungCollections(worlds: *const AgentWorlds, isolate: *ffi.Isolate, instance: *engine.Instance) void {
    const list = worlds.by_main.get(instance.ctx) orelse return;
    for (list.items) |w| {
        const storage = w.realm.getV8WrapperCacheStorage() orelse continue;
        const cache: *const WrapperCache = @ptrCast(@alignCast(storage));
        cache.keepEntryInYoungCollections(isolate, instance, true);
    }
}

/// `instance`, a node, was torn down while wrappers of it may live (a forced
/// realm end's coordinated teardown: context_manager.markInstanceCleanedUp):
/// each world realm's wrapper of it is severed and its reference forgotten,
/// as node_wrappers.nodeDestroyed does for the main world's.
pub fn nodeDestroyed(instance: *engine.Instance) void {
    const worlds = worldsAround(instance.ctx) orelse return;
    const list = worlds.by_main.get(instance.ctx) orelse return;
    for (list.items) |w| {
        const storage = w.realm.getV8WrapperCacheStorage() orelse continue;
        const cache: *WrapperCache = @ptrCast(@alignCast(storage));
        cache.worldNodeDestroyed(instance);
    }
}

// ============================================================================
// Wrappers in other worlds
// ============================================================================
//
// An object has a wrapper per world. "Has script seen it" asks every world
// (engine.hasWrapper; main's ruling of 2026-11-23 12:17 PM ET, lane rc8):
// the realm group's caches - the main realm's and each world realm's - are
// read through `eachOtherWrapper`. (What an owner keeps for script is traced
// from the owner itself - engine.TracedHold - whichever world's wrapper the
// collector reaches: Blink's model, with no copy per wrapper.)

/// `realm`'s wrapper cache, or null.
fn cacheOf(realm: Context) ?*WrapperCache {
    const storage = realm.getV8WrapperCacheStorage() orelse return null;
    return @ptrCast(@alignCast(storage));
}

/// Whether `cache` is `other`.
fn isCache(cache: *const WrapperCache, other: ?*const WrapperCache) bool {
    const that = other orelse return false;
    return cache == that;
}

/// Each wrapper `owner` has in its realm group - its main realm's and each
/// of its world realms' - but the one `except` keeps, handed to `visit`
/// BORROWED from its cache with the world of that cache's realm, until
/// `visit` answers false. None for a Window: its sets hang on its main
/// realm's retained store (protocol_realms.tracedEdgeHolderOfWindow), which
/// outlives every world realm of it. None while its agent has made no world
/// realm.
fn eachOtherWrapper(owner: *engine.Instance, except: ?*const WrapperCache, context: anytype, comptime visit: fn (@TypeOf(context), WorldId, *ffi.Object) bool) void {
    if (isOwnWindow(owner)) return;
    const worlds = worldsAround(owner.ctx) orelse return;
    const main = mainRealmOf(owner.ctx);
    if (cacheOf(main)) |cache| {
        if (!isCache(cache, except) and !cache.is_tearing_down) {
            if (cache.get(owner)) |wrapper| {
                if (!visit(context, engine.main_world, wrapper)) return;
            }
        }
    }
    const list = worlds.by_main.get(main) orelse return;
    for (list.items) |w| {
        const cache = cacheOf(w.realm) orelse continue;
        if (isCache(cache, except) or cache.is_tearing_down) continue;
        const wrapper = cache.get(owner) orelse continue;
        if (!visit(context, w.world, wrapper)) return;
    }
}

/// Each wrapper `owner` has in a WORLD realm of its group - not its main
/// realm's, which the caller reads itself - handed to `visit` BORROWED from
/// that realm's cache (lane docfast1: a document's named shadows go on every
/// world's wrapper of it). Nothing until its Browser made a world realm.
pub fn eachWorldWrapper(owner: *engine.Instance, context: anytype, comptime visit: fn (@TypeOf(context), *ffi.Object) void) void {
    if (!realmMayHaveWorlds(owner.ctx)) return;
    if (isOwnWindow(owner)) return;
    const worlds = worldsAround(owner.ctx) orelse return;
    const list = worlds.by_main.get(mainRealmOf(owner.ctx)) orelse return;
    for (list.items) |w| {
        const cache = cacheOf(w.realm) orelse continue;
        if (cache.is_tearing_down) continue;
        const wrapper = cache.get(owner) orelse continue;
        visit(context, wrapper);
    }
}

/// engine.hasWrapper beyond `instance`'s own realm: whether another realm of
/// its group - a world realm's cache, or its main realm's for an instance of
/// a world realm - has a wrapper of it. The caller made sure a world realm
/// may exist (`realmMayHaveWorlds`). A Window's other wrappers are its world
/// realms' globals, which it does not count: those realms end before its own.
pub fn hasWrapperInOtherWorld(instance: *engine.Instance) bool {
    const Found = struct {
        found: bool = false,

        fn visit(self: *@This(), _: WorldId, _: *ffi.Object) bool {
            self.found = true;
            return false;
        }
    };
    var found: Found = .{};
    const own: ?*const WrapperCache = cacheOf(instance.ctx);
    eachOtherWrapper(instance, own, &found, Found.visit);
    return found.found;
}

/// engine.traceChildFromWrappers, the other worlds' half (lane isoedge1,
/// [ruling isoedge1-1]): `value` - the child's wrapper - set as the private
/// property `key` on every wrapper `owner` has in a realm of its group but
/// its own (`eachOtherWrapper`; none for a realm's own Window). Each wrapper
/// is held by a Global of its own for its set: the cache's handle is only
/// borrowed, and a set can allocate on V8's heap. How many got the edge.
/// On the agent's thread, its realm entered, outside the collector.
pub fn setPrivateOnOtherWorldWrappers(owner: *engine.Instance, key: []const u8, value: *ffi.Value) usize {
    const Draw = struct {
        key: []const u8,
        value: *ffi.Value,
        drawn: usize = 0,

        fn visit(self: *@This(), _: WorldId, borrowed: *ffi.Object) bool {
            const wrapper = ffi.v8_Global_Clone(@ptrCast(borrowed)) orelse return true;
            defer ffi.v8_Global_Dispose(wrapper);
            if (!ffi.v8_Value_IsObject(wrapper)) return true;
            ffi.v8_Object_SetPrivateRef(@ptrCast(wrapper), self.key.ptr, @intCast(self.key.len), self.value);
            self.drawn += 1;
            return true;
        }
    };
    var draw: Draw = .{ .key = key, .value = value };
    eachOtherWrapper(owner, cacheOf(owner.ctx), &draw, Draw.visit);
    return draw.drawn;
}

// ============================================================================
// Every world's wrapper and the relevant realm's keep each other
// ============================================================================
//
// Blink keeps every world's wrapper of an object for as long as the object
// lives - the main world's inline in the ScriptWrappable, which
// ScriptWrappable::Trace visits, every other world's in its DOMDataStore's
// ephemeron map: "V8 wrapper will be kept alive as long as ScriptWrappable
// is" - and any world's wrapper keeps the object, which traces its children
// (third_party/blink/renderer/platform/bindings/dom_data_store.h,
// dom_data_store.cc DOMDataStore::Trace, script_wrappable.cc
// ScriptWrappable::Trace; chromium 58b238199b93, BSD-3: the design, read -
// no code). So nothing waits for one world's wrapper, and a property a
// world's script set on its wrapper lives as long as the object.
//
// Crane's stand-in for the object is its wrapper in its RELEVANT realm (R):
// every edge it traces hangs there (protocol_tracing: an owner a world's
// script holds gets R made for its edge, never a wait). A NODE's wrappers in
// every world keep each other already - a world's node wrapper traces the
// main world's slot (node_wrappers.traceHolder) and a reached main anchor
// traces the world wrappers (traceWorldWrappersOfSlot) - so a tree lives
// while any world's wrapper in it does. For any other object, R and each
// other realm's wrapper of it (W) keep each other by two private
// properties (lane worlds2, queue 143 and 144, GitHub #108 and #109): W's
// `relevant_link_key` names R, and R's entry for W's realm under the one key
// every realm's links share (ffi.RealmEntryKind.world_wrappers) names W.
// They are drawn when the second of a pair is made (`wrapped`, from
// WrapperCache.set) and cut where a world realm ends (`cutWorldLinks`), so
// an R that outlives the world - a main realm a navigation detached -
// keeps nothing of it, as `dropMirrors` does for promise mirrors.
//
// R's key names no world (GitHub #693): it was `crane:world:wrapper:<world
// id>`, a name V8 registered for the isolate's life with every world a page
// made. What the id kept apart - the wrappers of several realms of a page on
// one R, each realm's end cutting only its own - the entries do, one per
// realm, found by their creation context; no world id comes back on an R
// after its realm ends (its page's world realms all end with the page,
// which makes none after).

/// The private key, on W, of the relevant realm's wrapper R of the same
/// object.
const relevant_link_key = "crane:world:relevant";

/// `relevant` (R) and `other` (W, a wrapper in another realm of its page)
/// of one object keep each other: W's `relevant_link_key` names R, and W is
/// R's entry for W's realm. Both BORROWED; the caller holds each by a Global
/// for the call (a private property's name allocates, and a collection then
/// must not take either). The realm entered is any of the agent's.
fn linkWrappers(relevant: *ffi.Object, other: *ffi.Object) void {
    ffi.v8_Object_SetPrivateRef(other, relevant_link_key.ptr, @intCast(relevant_link_key.len), @ptrCast(relevant));
    ffi.v8_Object_RealmEntrySet(@ptrCast(relevant), .world_wrappers, @ptrCast(other));
}

/// WrapperCache.set took `wrapper` as `instance`'s wrapper in `cache`, in a
/// Browser that made a world realm (the caller asked `realmMayHaveWorlds`).
/// `wrapper` is the caller's box, held until set returns. A node's wrappers
/// keep each other through the walk, and a realm's own Window is every world
/// realm's global's: neither is linked.
///
/// - `cache` is `instance`'s own realm's: R was just made. Each wrapper
///   another realm of the group has of it is linked to R.
/// - `cache` is another realm's - an isolated world's: W was just made. If
///   edges still wait for `instance` in its own realm's cache - traced
///   before any world had wrapped it: a constructor's (ToggleEvent's
///   source, CustomEvent's detail) or a parse's (a template's content) -
///   R is made now, which draws them on it (WrapperCache.drawDeferredEdges)
///   and, through its own set, links W. Otherwise, if R exists, W is linked
///   to it.
pub fn wrapped(instance: *engine.Instance, wrapper: *ffi.Object, cache: *WrapperCache) void {
    if (isOwnWindow(instance)) return;
    const own = cacheOf(instance.ctx) orelse return;
    if (own.is_tearing_down) return;
    const is_node = instance.vtable.counted != null;
    if (own == cache) {
        if (is_node) return;
        const Link = struct {
            relevant: *ffi.Object,

            fn visit(self: *@This(), _: WorldId, borrowed: *ffi.Object) bool {
                const other = ffi.v8_Global_Clone(@ptrCast(borrowed)) orelse return true;
                defer ffi.v8_Global_Dispose(other);
                if (!ffi.v8_Value_IsObject(other)) return true;
                linkWrappers(self.relevant, @ptrCast(other));
                return true;
            }
        };
        var link: Link = .{ .relevant = wrapper };
        eachOtherWrapper(instance, cache, &link, Link.visit);
        return;
    }
    if (own.hasDeferredEdges(instance)) {
        makeRelevantWrapper(instance);
        return;
    }
    if (is_node) return;
    const relevant_borrowed = own.get(instance) orelse return;
    const relevant = ffi.v8_Global_Clone(@ptrCast(relevant_borrowed)) orelse return;
    defer ffi.v8_Global_Dispose(relevant);
    if (!ffi.v8_Value_IsObject(relevant)) return;
    linkWrappers(@ptrCast(relevant), wrapper);
}

/// `instance`'s wrapper in its own realm, made (the caller saw edges wait
/// for it there). A wrap that fails leaves the edges waiting, as before.
fn makeRelevantWrapper(instance: *engine.Instance) void {
    const isolate = isolateOf(instance.ctx) orelse return;
    const made = @import("conversions.zig").instanceToV8InWorld(isolate, instance, engine.main_world) catch |err| {
        log.debug("a world's wrap could not make its object's relevant-realm wrapper: {s}", .{@errorName(err)});
        return;
    };
    // The cache's Global, BORROWED - or a new undefined, OWNED, when the
    // object has no template (conversions.instanceToV8InWorld).
    if (ffi.v8_Value_IsUndefined(made)) ffi.v8_Global_Dispose(made);
}

/// A world realm is ending (`endWorldRealm`, its context still live): every
/// link between its wrappers and other realms' is cut. R's entries for this
/// realm's wrappers go (those made in its context), so an R that outlives
/// the world keeps none of them (nor, through them, the world's context);
/// and W's elsewhere that name an R of this realm - an object whose own
/// realm is this world realm - let it go. The wrappers are read into Globals first and the properties deleted
/// after: a deletion allocates, and the collection that may start must not
/// run while the cache's records are walked.
fn cutWorldLinks(w: *WorldRealm) void {
    const cache = cacheOf(w.realm) orelse return;
    const Cut = struct { holder: *ffi.Value, own_realm: bool };
    var cuts: std.ArrayListUnmanaged(Cut) = .empty;
    defer {
        for (cuts.items) |cut| ffi.v8_Global_Dispose(cut.holder);
        cuts.deinit(w.allocator);
    }
    const Collect = struct {
        cuts: *std.ArrayListUnmanaged(Cut),
        allocator: std.mem.Allocator,
        failed: bool = false,

        fn visit(self: *@This(), _: WorldId, borrowed: *ffi.Object) bool {
            const other = ffi.v8_Global_Clone(@ptrCast(borrowed)) orelse return true;
            self.cuts.append(self.allocator, .{ .holder = other, .own_realm = true }) catch {
                ffi.v8_Global_Dispose(other);
                self.failed = true;
                return false;
            };
            return true;
        }
    };
    cache.beginPoolWalk();
    defer cache.endPoolWalk();
    var iter = cache.records();
    while (iter.next()) |entry| {
        const instance = entry.instance;
        if (instance.vtable.counted != null) continue;
        if (runtime.SlabAllocator.generationOf(instance) != entry.stamp.generation) continue;
        if (entry.bits.instance_already_cleaned) continue;
        if (isOwnWindow(instance)) continue;
        const own = cacheOf(instance.ctx) orelse continue;
        if (own.is_tearing_down) continue;
        if (own == cache) {
            // This realm holds R: each W elsewhere names it.
            var collect: Collect = .{ .cuts = &cuts, .allocator = w.allocator };
            eachOtherWrapper(instance, cache, &collect, Collect.visit);
            if (collect.failed) break;
            continue;
        }
        const relevant = own.get(instance) orelse continue;
        const held = ffi.v8_Global_Clone(@ptrCast(relevant)) orelse continue;
        cuts.append(w.allocator, .{ .holder = held, .own_realm = false }) catch {
            ffi.v8_Global_Dispose(held);
            break;
        };
    }
    if (cuts.items.len == 0) return;
    ffi.v8_Context_Enter(w.context);
    defer ffi.v8_Context_Exit(w.context);
    for (cuts.items) |cut| {
        if (ffi.v8_Global_IsEmpty(cut.holder)) continue;
        if (cut.own_realm) {
            ffi.v8_Object_DeletePrivateRef(@ptrCast(cut.holder), relevant_link_key.ptr, @intCast(relevant_link_key.len));
        } else {
            ffi.v8_Object_RealmEntryDelete(cut.holder, .world_wrappers, w.context);
        }
    }
}

/// Apply `op` to every live WrapperCache in `instance`'s realm group other
/// than `except` (the instance's own realm's cache). Used by
/// `holdForPendingActivity` / `releasePendingActivity` so pending activity
/// keeps every world's wrapper of `instance`, not only its own realm's
/// (lane rc9 Part B.2; lesson
/// architecture-a-has-script-seen-it-check-must-ask-every-world.md).
fn forEachOtherWorldCache(instance: *engine.Instance, except: *const WrapperCache, comptime op: fn (*WrapperCache, *engine.Instance) void) void {
    // A realm's own Window is every world realm's global's (their globals
    // wrap it): a keep on it there would keep a world's global itself. Asked
    // of the realm, not of the type's name.
    if (isOwnWindow(instance)) return;
    const worlds = worldsAround(instance.ctx) orelse return;
    const main = mainRealmOf(instance.ctx);
    if (cacheOf(main)) |cache| {
        if (!isCache(cache, except) and !cache.is_tearing_down) op(cache, instance);
    }
    const list = worlds.by_main.get(main) orelse return;
    for (list.items) |w| {
        const cache = cacheOf(w.realm) orelse continue;
        if (isCache(cache, except) or cache.is_tearing_down) continue;
        op(cache, instance);
    }
}

/// Whether `instance` is the Window of the Window realm it belongs to - the
/// realm's answer from its global's binding on, never the type's name
/// (protocol_realms.isRealmWindow; lane smallrt1).
fn isOwnWindow(instance: *engine.Instance) bool {
    return @import("protocol_realms.zig").isRealmWindow(instance);
}

/// engine.keepWrapperInYoungCollections for an object that is no node, the
/// other realms' half (wrapper_cache.keepWrapperInYoungCollections): its
/// record in each realm of its group but its own - a world's - is kept by
/// young-generation collections too, or no longer (`keep` false; lane
/// worlds2, GitHub #112).
pub fn keepWrappersInOtherWorldsInYoungCollections(instance: *engine.Instance, except: *const WrapperCache, keep: bool) void {
    if (keep) forEachOtherWorldCache(instance, except, keepEntryInYoungCollections) else forEachOtherWorldCache(instance, except, dropEntryInYoungCollections);
}

fn keepEntryInYoungCollections(cache: *WrapperCache, instance: *engine.Instance) void {
    const isolate = cache.isolate orelse return;
    cache.keepEntryInYoungCollections(isolate, instance, true);
}

fn dropEntryInYoungCollections(cache: *WrapperCache, instance: *engine.Instance) void {
    const isolate = cache.isolate orelse return;
    cache.keepEntryInYoungCollections(isolate, instance, false);
}

/// engine.keepPlatformObjectAlive, the other worlds' half: hold every wrapper
/// of `instance` already cached in another realm of its group.
pub fn holdPendingActivityInOtherWorlds(instance: *engine.Instance, except: *const WrapperCache) void {
    forEachOtherWorldCache(instance, except, WrapperCache.holdWorldEntryPendingActivity);
}

/// engine.releasePlatformObject, the other worlds' half: release one keep on
/// every wrapper of `instance` cached in another realm of its group.
pub fn releasePendingActivityInOtherWorlds(instance: *engine.Instance, except: *const WrapperCache) void {
    forEachOtherWorldCache(instance, except, WrapperCache.releaseWorldEntryPendingActivity);
}
