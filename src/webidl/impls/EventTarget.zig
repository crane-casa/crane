//! Implementation for EventTarget interface
//!
//! Spec: https://dom.spec.whatwg.org/#interface-eventtarget
//! WHATWG DOM Standard §2.7

const std = @import("std");
const builtin = @import("builtin");
const log = std.log.scoped(.event_target);
const runtime = @import("runtime");
const engine = @import("engine");
const interfaces = @import("interfaces");
const abort_algorithms = @import("dom").abort_algorithms;
const dom_module = @import("dom");
const event_dispatch = dom_module.event_dispatch;
const EventState = event_dispatch.EventState;
const ActiveDispatch = event_dispatch.ActiveDispatch;
const typedefs = @import("typedefs");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const callbacks = @import("callbacks");
const webidl = @import("webidl");
const infra = @import("infra");
const invariant = @import("invariant");
const hot = invariant.hot;
const EventTarget = interfaces.EventTarget;

pub const State = EventTarget.State;

pub const ImplError = error{
    NotImplemented,
    InvalidStateError,
    OutOfMemory,
};

const listener_list = dom_module.event_listener_list;
const ListenerList = listener_list.List;
const Listener = listener_list.Listener;
const EventTypeKey = listener_list.Key;
const ListenerId = listener_list.Id;
const RawHandler = listener_list.RawHandler;

/// Internal state for EventTarget implementation: one pointer.
///
/// DOM 2.7: "Each EventTarget object has an associated event listener list
/// (a list of zero or more event listeners). It is initially the empty
/// list." HTML 8.1.8.1: an EventTarget's "event handler map", whose event
/// handlers are each a value and a listener in that list. Both are ONE block
/// (dom.event_listener_list, lane lis1, plan-v2 N5), made with the first
/// listener or event handler: a handler's value is kept in its listener, as
/// Gecko's `Listener` keeps its handler (`mListenerIsHandler`) and WebKit's
/// attribute listener its function. A target that never has one - nearly
/// every node - allocates nothing (framework-pages.md table D: 60% of a
/// React page's elements, 99.9% of a parsed page's).
pub const InternalState = struct {
    /// Kept by value in this interface's own State (runtime.OwnState, the
    /// State's `_embedded`; lane perf2 batch 5, Z7).
    pub const embedded_in_state = true;

    /// A derived State may leave EventTarget's out (runtime.FlattenedState's
    /// `absent_base`), and Node's does (lane nm3): a node keeps its event
    /// listener list in its rare block, so `Own.get` answers null for a
    /// node and every reader here goes through `Listeners`, which knows
    /// both places.
    pub const may_be_absent = true;

    /// A node's listeners are in its rare block, so its EventTarget level has
    /// nothing to end (dom.plain_teardown; only a node type is ever plain).
    pub const plain_teardown: dom_module.plain_teardown.Level = .nothing;

    // No allocator copy (lane perf2 batch 6): what the state owns is
    // allocated from its target's Browser's allocator, runtime.allocatorOf -
    // the allocator a chained target is made with (asserted in initOwn), and
    // the one a lazily made entry uses. On a worker's target that is the
    // worker's scope's: the block assumes no thread.

    /// The event listener list, the event handlers' values in their
    /// listeners, and whether the target's owner watches the list
    /// (dom.event_listener_changes: the flag is the block's, so only a
    /// target whose owner asked pays for it).
    listeners: ListenerList = .{},
    /// Where the first listener goes: nothing until there was one, and
    /// nobody's once the list grew out of it.
    ///
    /// A target that is no node is there to be listened to, and mostly by
    /// one: a signal, a request, a port, an emitter of a page's own. The
    /// block that its list had, asked of the heap with its first listener and
    /// given back at its end, was 900 of the 4,600 instructions of a target
    /// that is made, listened to and dropped, and as many of a signal's that
    /// is heard (GitHub #927). 40 bytes in each such target, for the 48 of a
    /// block beside it. Of a page's targets those that nobody listens to are
    /// nodes, which have none of this (`may_be_absent`).
    ///
    /// Blink kept its listener data in every such target
    /// (EventTargetWithInlineData) and makes it with the first listener now;
    /// WebKit's (WeakPtrImplWithEventTargetData) and Gecko's
    /// (DOMEventTargetHelper::mListenerManager) come with the first one too.
    first: listener_list.FirstBlock align(8) = undefined,

    // No current event here (lane perf2 batch 7): DOM 2.3's "current event"
    // is a Window's ("Each Window object has an associated current event"), and
    // only a Window's was ever set - 8 bytes on every target. Window keeps
    // it (as Blink's LocalDOMWindow::current_event_ and Gecko's
    // nsGlobalWindowInner::mEvent), and inner invoke swaps it through
    // dom.window_globals.

    /// runtime.VTable.ends_plainly: all that it keeps are its listeners and
    /// event handlers, which are let go of as a dead node's are
    /// (`releaseNodeListeners`): that runs no script, starts no collection and
    /// ends no other object.
    pub fn endsPlainly(state: anytype) bool {
        comptime {
            runtime.endKnowsFields(@TypeOf(state.own), &.{});
            // What is in `first` is the list's.
            runtime.endKnowsFields(InternalState, &.{ "listeners", "first" });
        }
        return true;
    }

    /// (One that its owner watches, and that nobody ever listened to, names
    /// what says so, which is nobody's: AbortSignal.timeout()'s.)
    pub fn letGo(state: anytype, _: ?*runtime.gc.DeferredTeardown, instance: *runtime.Instance) void {
        const list = &state._embedded.listeners;
        if (list.wasHeard()) releaseOwnListeners(instance, list);
    }

    /// VTable.trace_held_nodes (runtime.lifetime.heldNodesOf): what a
    /// chained, non-node target's holder anchor keeps when a collection
    /// reaches its wrapper - its listeners' traced values (`traceOwnListeners`;
    /// refcount step 8). In the atomic pause: read-only.
    pub fn traceHeldNodes(instance: *runtime.Instance, tracer: *engine.Tracer) void {
        traceOwnListeners(instance, tracer);
    }

    /// Deinitialize, releasing the engine values held - the listeners'
    /// callbacks and the event handlers' functions - only when
    /// `release_engine_values`: during final runtime cleanup the engine's
    /// agent is already gone. Native memory (types, raw handlers, the block,
    /// the listeners' signal records in `registry`) is freed either way.
    pub fn deinitEx(self: *InternalState, allocator: std.mem.Allocator, registry: ?*Registry, release_engine_values: bool) void {
        // From the end, each out of the list before it is released.
        while (self.listeners.len() > 0) {
            const listener = self.listeners.removeAt(self.listeners.len() - 1);
            releaseListener(allocator, registry, listener, release_engine_values);
        }
        self.listeners.deinit(allocator);
    }
};

// Every node carried an InternalState: 64 bytes until lane perf2 batch 6
// took out the allocator copy (16) and the lazy entry's record (24), 24
// since batch 7 moved the current event to Window (8), and one pointer since
// lane lis1 made the list, the handler map and the watched flag one block
// made with the first listener (16). Since lane nm3 a node carries none: the
// pointer is a field of its rare block, there only once it has a listener.
// Every other target has the pointer and that block's 40 bytes since lane
// evt657's round 50 (`InternalState.first`).
comptime {
    if (@sizeOf(InternalState) != 8 + listener_list.first_block_bytes) @compileError(std.fmt.comptimePrint("EventTarget's InternalState is one pointer and room for one listener, not {d} bytes", .{@sizeOf(InternalState)}));
}

/// Release what a listener taken out of a list owns: its type's copy, its
/// callback or its event handler's value - the engine's values only while
/// `engine_alive` - and the abort steps a signal holds for it, which leave
/// the signal with it (`forgetAbortSteps`; `registry` is its target's
/// Browser's).
fn releaseListener(allocator: std.mem.Allocator, registry: ?*Registry, listener: Listener, engine_alive: bool) void {
    if (listener.bits.abort_steps) forgetAbortSteps(registry, listener.bits.id);
    listener.type.deinit(allocator);
    releaseValue(allocator, listener, engine_alive);
}

/// Release a listener's callback, or an event handler's value.
fn releaseValue(allocator: std.mem.Allocator, listener: Listener, engine_alive: bool) void {
    switch (listener.bits.kind) {
        .listener => if (engine_alive) releaseObject(listener.object, listener.bits.traced),
        .handler => switch (listener.bits.value) {
            .none => {},
            .compiled => if (engine_alive) releaseObject(listener.object, listener.bits.traced),
            .raw => listener.rawHandler().?.destroy(allocator),
            // Its maker's.
            .native => {},
        },
    }
}

/// End a listener's hold of its engine value: a traced hold
/// (engine.TracedHold) or a strong one.
fn releaseObject(object: ?*anyopaque, traced: bool) void {
    if (traced) (engine.TracedHold{ .handle = object }).release() else ownedObject(object).release();
}

/// A listener's engine value, BORROWED from its hold: undefined once the
/// collector took a traced one (nothing traced its target), or for none.
fn valueOf(object: ?*anyopaque, traced: bool) runtime.JSValue {
    if (traced) return (engine.TracedHold{ .handle = object }).value();
    return ownedObject(object).value;
}

/// The engine value a list keeps as `object` - a hold of the list's own, as
/// the engine protocol hands it: a callback interface's object or a callback
/// function is an object, whose value is an engine handle. The list keeps
/// the handle alone (8 bytes, not a 32-byte JSValue); the value it stood for
/// is `ownedObject`. Anything else - the undefined value an engine with
/// nothing linked gives - is released and kept as null.
fn packObject(value: engine.Owned) ?*anyopaque {
    return switch (value.value) {
        .handle => |handle| handle.ptr,
        else => {
            value.release();
            return null;
        },
    };
}

/// The owned value `packObject` kept: the same hold, so exactly one of its
/// holders releases it.
fn ownedObject(object: ?*anyopaque) engine.Owned {
    return .{ .value = if (object) |handle| runtime.JSValue.fromHandle(handle) else runtime.JSValue.jsUndefined };
}

// ----------------------------------------------------------------------------
// The list's values, traced from the target at collection time (refcount
// step 8, decision D7; docs/refcount-design.md 3, "event listener closure
// capturing its node"; the trace-time design the integrator approved
// 2026-11-23 6:53 PM ET).
//
// A listener's callback and an event handler's compiled function are TRACED
// holds (engine.TracedHold): no root - the collector keeps one while marking
// reaches it through its target, and takes it when nothing does. A non-node
// target's wrapper is bound to a holder anchor (its type's VTable
// .trace_held_nodes, `InternalState.traceHeldNodes`), in every world, whose
// trace keeps the list's values; a node's list is traced by the walk where it
// visits the node (dom.wrapper_tracing, `traces_held`). So a closure over its
// own target - the commonest listener there is - no longer keeps the target,
// its tree and its realm alive until the realm ends: once script holds none
// of them, they go together; and a listener lives exactly as long as its
// target is reachable, from any world. Adding and removing a listener makes
// no engine call but the hold's own - nothing is rebuilt per change.
//
// - Blink: EventTarget::Trace -> EventListenerMap -> RegisteredEventListener
//   -> JSEventListener's TraceWrapperV8Reference (core/dom/events/,
//   platform/bindings/trace_wrapper_v8_reference.h): traced from the target,
//   rooted nowhere - the same model.
// - WebKit (reference only, LGPL): JSEventListener keeps `JSC::Weak` and the
//   target's wrapper marks it (EventTarget::visitJSEventListeners).
//
// A realm's global (a Window, a worker's global scope) keeps STRONG holds:
// its wrapper is the realm's global object, bound to no holder anchor, and
// lives as long as its realm, whose end weakens what its API kept (the realm
// tag). So does an entry made lazily for an instance that never ran
// EventTarget's init: it lives in its Browser's registry, behind a lock no
// collector's pause may take.
// ----------------------------------------------------------------------------

/// A callback value as a listener keeps it (`Listener.object` and
/// `bits.traced`): a traced hold where its target's list is traced, a strong
/// one otherwise. OWNED until stored.
const Kept = struct {
    object: ?*anyopaque,
    traced: bool,
    context: ?runtime.Context,
    /// A script function made in `context` (`ScriptCallback.of_context`).
    script_function: bool,

    /// `given` (the binding's, BORROWED for the call) kept for `target`'s
    /// list - traced when `traced`. During the call.
    fn ofInterface(given: runtime.BorrowedCallbackInterface, traced: bool) Kept {
        if (traced) {
            const kept = given.keepTraced();
            return .{ .object = kept.callback.hold.handle, .traced = true, .context = kept.callback.context, .script_function = kept.script_function };
        }
        const kept = given.keep();
        return .{ .object = packObject(kept.object), .traced = false, .context = kept.context, .script_function = kept.script_function };
    }
};

/// Whether `instance`'s list - `listeners` - keeps traced holds: a node's
/// (the walk traces it) and a chained target's own state (its holder anchor
/// does), but not a realm's global or a lazily made entry (`Kept`).
fn tracesValues(listeners: Listeners, instance: *runtime.Instance) bool {
    switch (listeners.place) {
        .node => return true,
        .own => {
            if (Own.get(instance) == null) return false;
            const record = instance.ctx.getRealm() orelse return true;
            const global = record.global_object orelse return true;
            return @intFromPtr(global) != @intFromPtr(instance);
        },
    }
}

/// VTable.trace_held_nodes for every chained, non-node EventTarget
/// (runtime.lifetime.heldNodesOf finds it on this level's state): its holder
/// anchor, reached in a collection's atomic pause, keeps its listeners'
/// traced values. Read-only; no allocation, no lock.
fn traceOwnListeners(instance: *runtime.Instance, tracer: *engine.Tracer) void {
    if (instance.vtable.counted != null) return;
    const internal = Own.get(instance) orelse return;
    for (internal.listeners.view()) |listener| {
        if (listener.bits.traced) engine.traceHeld(tracer, .{ .handle = listener.object });
    }
}

/// A target's event listener list, wherever the target keeps it - what
/// every step below reads and changes the list through.
///
/// - A node keeps its list's address in a slot of its rare block
///   (NodeBase.eventListeners; lane nm3, node-memory plan v2 X2). That block
///   moves when it grows and the list's own block moves when IT grows, so a
///   node's list is never held by address: every call here reads the slot
///   again, and a call that makes or moves the list's block writes the slot
///   back. A handle held across a callback - dispatch's walk - is therefore
///   as good after it as before, whatever the callback added to the node or
///   to its list.
/// - Every other target keeps the list at an address that stays put for the
///   target's life: its own State (a chained target, `Own`) or its lazily
///   made entry (`LazyEntry`).
///
/// WHAT KEEPS A NODE'S HANDLE GOOD ACROSS A CALLBACK (lane lk1, 2026-11-16).
/// `place.node` is a NodeBase's address, and dispatch's walk keeps one
/// across every listener it calls (`innerInvoke`); the items of the path
/// are addresses too. Two things, each enough alone, keep them the nodes
/// they were until the walk ends:
///
/// - NOTHING IS FREED UNDER A CALLBACK. The agent's teardown queue frees no
///   tree and runs no collected wrapper's finalizer while a callback
///   invocation is on its stack (runtime.gc.DeferredTeardown's algorithm
///   depth; engine.callUserObjectOperation counts the invocation): a
///   collection inside a listener only records what it found. The microtask
///   checkpoint after a listener returns runs inside that same invocation
///   (its "clean up after running script"), so a microtask frees nothing
///   either, and between two listeners the walk is native code that queues
///   nothing.
/// - THE PATH HOLDS ITS NODES: one counted reference on every invocation
///   target that is a node, and on every relatedTarget, from before the
///   first listener to dispatch step 9 (dom.event_dispatch
///   `DispatchPath.hold`) - as the three browsers hold every item of the
///   path for the dispatch: WebKit's EventContext keeps `RefPtr<Node>
///   m_node` and `RefPtr<EventTarget> m_currentTarget`
///   (Source/WebCore/dom/EventContext.h), Blink's NodeEventContext
///   `Member<Node> node_` and its WindowEventContext `Member<LocalDOMWindow>
///   window_` (core/dom/events/node_event_context.h,
///   window_event_context.h), Gecko's EventTargetChainItem
///   `nsCOMPtr<EventTarget> mTarget` (dom/events/EventDispatcher.cpp; each
///   read on its main branch, 2026-11-16). A tree with a counted node is
///   never garbage, whenever the queue does run.
///
/// Measured (tests/html/lk1_dispatch_path_holds_test.zig, Debug, lane
/// uaf1's freed-block instrument on): 10 of 10 as the code is; 10 of 10
/// with the path's references taken out; 10 of 10 with the queue made to
/// free at every binding exit; and with BOTH taken out the walk comes back
/// to two freed path nodes whose slots new nodes have taken, and calls the
/// new nodes' listeners. Keep both.
///
/// The one free made whatever the counts say is a realm's end, and that
/// runs from a task of its own, never under a dispatch: a removed frame's
/// realm is detached and ends once the collector has taken it. `stands`
/// (below) is the net for that free; it is not what keeps the node. A path
/// item that is not a node - the Window - has no count: only its realm's
/// end, that same task, frees it.
///
/// 16 bytes, passed by value. `view` is BORROWED as the list's is: valid
/// until the list next changes, so never across a call that can run script.
const Listeners = struct {
    place: Place,

    const Place = union(enum) {
        node: *dom_module.NodeBase,
        /// A field of its `InternalState`, which is where it is for the target's life.
        own: *ListenerList,
    };

    /// The list as it is now. A node torn down since this handle was made
    /// (a callback of the dispatch that holds it ended the node's realm)
    /// reads as empty: its NodeBase's fields are gone, its bytes are not
    /// (NodeBase.stands) - as a chained target's State reads an empty list
    /// after its teardown.
    inline fn current(self: Listeners) ListenerList {
        return switch (self.place) {
            .node => |node| if (node.stands()) node.eventListeners() else .{},
            .own => |list| list.*,
        };
    }

    /// The node whose list this is, while its NodeBase stands (`current`);
    /// null for a target that is no node.
    inline fn standingNode(self: Listeners) ?*dom_module.NodeBase {
        return switch (self.place) {
            .node => |node| if (node.stands()) node else null,
            .own => null,
        };
    }

    inline fn len(self: Listeners) usize {
        return self.current().len();
    }

    inline fn view(self: Listeners) []const Listener {
        return self.current().view();
    }

    inline fn at(self: Listeners, index: usize) Listener {
        return self.current().at(index);
    }

    inline fn watched(self: Listeners) bool {
        return self.current().watched();
    }

    inline fn indexOfId(self: Listeners, id: ListenerId) ?usize {
        return self.current().indexOfId(id);
    }

    inline fn indexOfHandler(self: Listeners, key: EventTypeKey) ?usize {
        return self.current().indexOfHandler(key);
    }

    /// The event handler listener for `key` of `world` (`HandlerWorld`):
    /// with no world scope - every Browser that made no isolated world - the
    /// one handler of the type, as `indexOfHandler`.
    fn indexOfHandlerIn(self: Listeners, key: EventTypeKey, world: HandlerWorld) ?usize {
        const scope = world orelse return self.indexOfHandler(key);
        const list = self.current();
        if (list.isLong()) {
            var handlers = list.candidates(key, .handler, false, 0);
            while (handlers.next()) |i| if (isHandlerIn(&list.view()[i], key, scope)) return i;
            return null;
        }
        for (list.view(), 0..) |*listener, i| if (isHandlerIn(listener, key, scope)) return i;
        return null;
    }

    inline fn isHandlerIn(listener: *const Listener, key: EventTypeKey, scope: u32) bool {
        return listener.isHandler(key) and handlerListenerWorld(listener.*) == scope;
    }

    inline fn clone(self: Listeners) ?listener_list.Cursor {
        return self.current().clone();
    }

    /// The next listener of the walk, copied out: what the caller does with
    /// it may move the list.
    fn next(self: Listeners, cursor: *listener_list.Cursor) ?Listener {
        while (self.current().next(cursor)) |entry| if (!entry.isGone()) return entry.*;
        return null;
    }

    // The three below change the list inside its block, which stays where
    // it is: a copy of the list's address is enough.

    fn removeAt(self: Listeners, index: usize) Listener {
        var list = self.current();
        return list.removeAt(index);
    }

    fn replaceAt(self: Listeners, index: usize, listener: Listener) Listener {
        var list = self.current();
        return list.replaceAt(index, listener);
    }

    fn appendAssumeCapacity(self: Listeners, listener: Listener, numbers: CallbackNumbers) void {
        var list = self.current();
        list.appendAssumeCapacity(listener, numbers);
    }

    // The two below can make the list's block or move it. A node's slot is
    // given its place in the rare block FIRST - the one step of the two that
    // can fail after the other succeeded - so a failure leaves the list as
    // it was, and the write-back cannot fail.

    fn ensureUnusedCapacity(self: Listeners, allocator: std.mem.Allocator, count: usize, numbers: CallbackNumbers) error{OutOfMemory}!void {
        switch (self.place) {
            .own => |list| {
                if (count == 1 and !list.wasHeard()) return list.beginIn(&@as(*InternalState, @fieldParentPtr("listeners", list)).first);
                try list.ensureUnusedCapacity(allocator, count, numbers);
            },
            .node => |node| {
                // A node torn down under this handle keeps nothing.
                if (!node.stands()) return error.OutOfMemory;
                var list = node.eventListeners();
                // Room already (a node whose listeners come and go keeps
                // its block): nothing moves, nothing to write back.
                if (list.hasUnusedCapacity(count)) return;
                // The rare block may move here; the list's own block, which
                // `list` names, does not.
                const made = !node.hasEventListenerBlock();
                try node.reserveEventListeners();
                // One that a dead node's first listener was in, or the heap's.
                const waited = if (made and count == 1) dom_module.listener_blocks.take(runtime.BrowserScope.ofInstance(node.instance())) else null;
                if (waited) |block| list = .inBlock(block) else try list.ensureUnusedCapacity(node.satelliteAllocator(), count, numbers);
                node.setEventListeners(list);
                // Its first block: the walk traces it from here.
                if (made) dom_module.wrapper_tracing.noteNodeHoldsValues(node);
            },
        }
    }

    fn watch(self: Listeners) error{OutOfMemory}!void {
        switch (self.place) {
            .own => |list| list.watch(),
            .node => |node| {
                if (!node.stands()) return error.OutOfMemory;
                try node.reserveEventListeners();
                var list = node.eventListeners();
                list.watch();
                node.setEventListeners(list);
            },
        }
    }

    /// The target is going: release what every listener owns - its type's
    /// copy, and its callback or event handler value, the engine's only
    /// while `engine_alive` - then free the list's block. The list is empty
    /// after.
    fn release(self: Listeners, allocator: std.mem.Allocator, registry: ?*Registry, engine_alive: bool) void {
        var list = self.current();
        if (list.header == null) return;
        // From the end, each out of the list before it is released.
        while (list.len() > 0) {
            const listener = list.removeAt(list.len() - 1);
            releaseListener(allocator, registry, listener, engine_alive);
        }
        switch (self.place) {
            .own => |own| {
                list.deinit(allocator);
                own.* = list;
            },
            .node => |node| {
                // The first block stays for another node's first listener.
                if (list.leaveFirstBlock()) |block| {
                    if (!dom_module.listener_blocks.keep(runtime.BrowserScope.ofInstance(node.instance()), block)) node.satelliteAllocator().free(block);
                } else list.deinit(node.satelliteAllocator());
                node.setEventListeners(list);
            },
        }
    }
};

/// The NodeBase of `target` when it is a node whose NodeBase still stands -
/// where a node's event listener list is (`Listeners`) - else null: any
/// other target, a freed slot, and a node its teardown has released.
///
/// The vtable says whether it is a node (`counted`: runtime.lifetime's
/// predicate, Node's state on the chain), and a node's NodeBase is at one
/// offset of its State block (dom.node_base.ofLiveNode): two loads and a
/// bit test, no call. A freed slot's first word is the slab's free-list
/// pointer, not a vtable: its stamp is read first.
inline fn nodeOf(target: *runtime.Instance) ?*dom_module.NodeBase {
    if (runtime.SlabAllocator.generationOf(target) == runtime.SlabAllocator.dead_generation) return null;
    if (target.vtable.counted == null) return null;
    return dom_module.node_base.ofLiveNode(target);
}

/// `target`'s event listener list, or null when it keeps none: an instance
/// that never ran EventTarget's init and has no lazy entry yet, or a target
/// torn down. A node with a NodeBase always answers: its list is empty until
/// its first listener, and reading an empty list allocates nothing.
fn listenersOf(target: *runtime.Instance) ?Listeners {
    if (nodeOf(target)) |node| return .{ .place = .{ .node = node } };
    const internal = getInternalFromRegistry(target) orelse return null;
    return .{ .place = .{ .own = &internal.listeners } };
}

/// `target`'s event listener list, made for an instance that never ran
/// EventTarget's init (`lazyInternal`).
fn ensureListeners(target: *runtime.Instance) !Listeners {
    if (nodeOf(target)) |node| return .{ .place = .{ .node = node } };
    const internal = try lazyInternal(target);
    return .{ .place = .{ .own = &internal.listeners } };
}

/// `instance`, a target that is no node, ends with `list` in its own State.
noinline fn releaseOwnListeners(instance: *runtime.Instance, list: *ListenerList) void {
    const listeners: Listeners = .{ .place = .{ .own = list } };
    listeners.release(runtime.allocatorOf(instance), registryOf(instance), true);
}

/// dom.event_handlers.releaseNodeListeners: `node` is being torn down - by
/// its own deinit or by its Browser's final sweep, both while the agent
/// lives - and its rare block goes next (Node's releaseNodeBase).
fn releaseNodeListeners(node: *runtime.Instance) void {
    const base = dom_module.instance_bridge.getNodeBaseUnaudited(node) orelse return;
    const listeners: Listeners = .{ .place = .{ .node = base } };
    listeners.release(runtime.allocatorOf(node), registryOf(node), true);
}

/// What an entry made lazily records about the instance it was made for.
///
/// 236 impls of EventTarget's descendants (EventSource until 2026-10-01,
/// OffscreenCanvas, Performance, the IDB requests, the Audio, Sensor and
/// Bluetooth stubs ...) make their instance with runtime.Instance.init and
/// never chain to EventTarget's init or deinit, so their first
/// addEventListener makes the entry here and nothing removes it when the
/// instance goes. A worker's such entry outlived the worker's agent, and the
/// browser's end released its listener's handle into the disposed isolate
/// (eventsource/format-bom.any.js, at a sweep shard's exit: "Check failed:
/// node->IsInUse()").
///
/// An entry made lazily is its own block of its instance's Browser's arena:
/// the state, then this record (lane perf2 batch 6: the record was a field of
/// every InternalState, 24 bytes on every node, where only these entries use
/// it). Every entry of the Browser's `Registry` is one of these.
const LazyEntry = struct {
    /// The state the registry hands out (`getInternalFromRegistry`).
    state: InternalState = .{},
    /// The instance's realm. Its end releases the entry
    /// (`releaseRealmEntries`, an unloading cleanup step), while the realm's
    /// agent lives: listeners go with their realm.
    realm: runtime.Context,
    /// INTERIM until every EventTarget impl chains init/deinit (queue): the
    /// instance's slab generation. An entry whose instance was freed stays
    /// here until its realm ends, keyed by an address the slab hands out
    /// again; the instance that gets the slot must not inherit the dead
    /// one's listeners (`getInternalFromRegistry`). A chained impl removes
    /// its entry in deinit, and then this goes.
    generation: u64 = 0,

    /// The entry `internal` is the state of: only for a state the
    /// registry's map holds, every one of which was made lazily.
    fn of(internal: *InternalState) *LazyEntry {
        return @fieldParentPtr("state", internal);
    }
};

/// The internal state of an EventTarget whose impl chains EventTarget's
/// init - every node, and every other type whose chain runs `initOwn` - in
/// the instance's own State (`own._internal`, runtime.OwnState): read on
/// every listener call and every dispatch, it is a field of the object, not
/// an entry of a locked table (lane perf2, batch 2). The `Registry` below
/// keeps only the entries made lazily (`LazyEntry`).
const Own = runtime.OwnState(State, InternalState);

/// The hooks this type owns (src/dom), installed once, at process start,
/// by crane.Process through the generated interface (docs/instances.md).
pub fn installHooks() void {
    // A lazily made entry's realm end releases it (`lazyInternal`).
    dom_module.unloading_cleanup.install(&releaseRealmEntries);
    // Its Browser's end releases what every entry left holds, first
    // (Browser.deinit; dom.teardown_sweeps).
    dom_module.teardown_sweeps.install(.event_targets, &sweepRemaining);
    // No event can be fired before a target exists.
    @import("dom").fire_event.install(.{
        .dispatch_trusted = dispatchTrusted,
        .dispatch_forgotten = dispatchForgotten,
        .dispatch_trusted_legacy_target_override = dispatchTrustedLegacyTargetOverride,
        .dispatch_trusted_up_to = dispatchTrustedUpTo,
        .dispatch_trusted_with_throws = dispatchTrustedWithThrows,
        .dispatch_trusted_in_world = dispatchTrustedInWorld,
    });
    dom_module.event_handlers.install(.{
        .get = getHandlerValue,
        .set = setHandlerValue,
        .set_directly = setHandlerDirectly,
        .set_raw = setRawEventHandler,
        .deactivate_content_attribute = deactivateContentAttributeHandler,
        .erase = eraseAllEventListenersAndHandlers,
        .has_listeners = hasListeners,
        .release_node_listeners = releaseNodeListeners,
        .listen = listenNatively,
        .unlisten = unlistenNatively,
    });
    dom_module.event_listener_types.install(.{
        .has_listeners_of_type = hasListenersOfType,
        .has_blocking_listeners = hasBlockingListeners,
        .has_capturing_listeners_of_type = hasCapturingListenersOfType,
        .snapshot_listeners = snapshotListeners,
        .count_listeners = countListeners,
    });
    dom_module.event_listener_changes.install(watchListeners);
}

/// dom.event_listener_changes.watch: from now on, every change of
/// `target`'s event listener list calls the owners' steps
/// (`listenersChanged`). Its owner calls this from its construction steps.
fn watchListeners(target: *runtime.Instance) error{OutOfMemory}!void {
    const listeners = ensureListeners(target) catch return error.OutOfMemory;
    try listeners.watch();
}

/// After `target`'s event listener list changed - a listener appended, or
/// one removed - tell its owner, if it asked (dom.event_listener_changes;
/// WebKit's EventTarget::eventListenersDidChange, called after
/// addEventListener, a removeEventListener that removed, and
/// removeAllEventListeners). One bit test in the block for every other
/// target. Never from a teardown: the list goes with the target.
inline fn listenersChanged(listeners: Listeners, target: *runtime.Instance) void {
    if (listeners.watched()) dom_module.event_listener_changes.changed(target);
}

/// EventTarget's own construction steps, the first of every EventTarget's
/// chain: the generated root makes the instance, then this registers
/// EventTarget's internal state.
pub fn initOwn(instance: *runtime.Instance, allocator: std.mem.Allocator, comptime StateType: type, args: anytype) !void {
    // A copy made from its source, or a node of a parser's list (dom.node_copy), is a node of a
    // Browser that has one already: its node document, whose own construction made the table known.
    if (comptime @hasField(@TypeOf(args), "copied") or @hasField(@TypeOf(args), "scanned")) {
        if (comptime !leavesOutOwnState(StateType)) @compileError("only a node is made from its source");
        return;
    }
    // A node's State nests no EventTarget State (`may_be_absent`): its
    // event listener list is a field of its rare block, made with its first
    // listener. Its Browser's table is still made known here, as for every
    // chained target.
    try noteScope(instance, allocator);
    if (comptime leavesOutOwnState(StateType)) return;
    // Its internal state, in its own State, which is made of zeros: a list
    // that never had a listener.
    if (comptime !runtime.newIsZeroed(InternalState, &.{"first"})) @compileError("a new EventTarget's state is not zeros any more: write what differs");
    const internal = Own.createFor(StateType, instance);
    if (comptime builtin.mode == .debug) invariant.assert(std.mem.allEqual(u8, std.mem.asBytes(internal), 0), @src());
    if (comptime @hasField(@TypeOf(args), "tells_of_its_listeners")) internal.listeners.watch();
}

/// What a target that is no node may be made with. `tells_of_its_listeners`
/// (void): its owner hears of every change of its event listener list from the
/// first, as after dom.event_listener_changes.watch.
pub const construction_args = [_][]const u8{"tells_of_its_listeners"};

/// Whether `StateType` - the State of the interface being made - is of a
/// chain whose root leaves EventTarget's State out (`absent_base`): a
/// node's.
fn leavesOutOwnState(comptime StateType: type) bool {
    comptime {
        var Level: type = StateType;
        while (true) {
            if (@typeInfo(Level) != .@"struct") return false;
            if (@hasDecl(Level, "absent_base")) {
                if (Level.absent_base) |Absent| return Absent == State;
            }
            if (!@hasField(Level, "base")) return false;
            const Base = @FieldType(Level, "base");
            if (Base == void) return false;
            Level = Base;
        }
    }
}

/// EventTarget's own teardown, the last of every EventTarget's destruction
/// chain. The slot itself is the collector's to free, or the queue's.
pub fn deinitOwn(instance: *runtime.Instance) void {
    if (Own.get(instance)) |internal| {
        internal.deinitEx(runtime.allocatorOf(instance), registryOf(instance), true);
        Own.remove(instance);
        return;
    }
    // A node keeps no state of this level: its listeners went with its
    // NodeBase, in Node's part of the chain, which ran before this
    // (`releaseNodeListeners`). The chain reaches here for every node torn
    // down, so the table below - a lock and a hash lookup - is not asked
    // for one: an entry made lazily for a node after its teardown leaves at
    // its realm's end, as it did when it was made after this ran.
    if (instance.vtable.counted != null) return;
    // An entry made lazily for it after its own state went (a listener added
    // to a torn-down target).
    if (getInternalFromRegistry(instance)) |internal| {
        internal.deinitEx(runtime.allocatorOf(instance), registryOf(instance), true);
        removeFromRegistry(instance);
    }
}

/// Constructor implementation
/// Spec: https://dom.spec.whatwg.org/#dom-eventtarget-eventtarget
pub fn call_constructor(instance: *runtime.Instance) !void {
    _ = instance;
}

/// What every chained target's construction does first, a node's included:
/// its Browser's table exists and knows its scope, and the allocator the
/// target is made with is that Browser's. Once a realm, whose targets are one
/// Browser's: it was 80 instructions of every `new EventTarget()`, of every
/// signal and of every node, to find the same.
fn noteScope(instance: *runtime.Instance, allocator: std.mem.Allocator) callconv(hot) !void {
    if (instance.ctx.event_targets_noted and builtin.mode != .debug) return;
    return noteFirst(instance, allocator);
}

noinline fn noteFirst(instance: *runtime.Instance, allocator: std.mem.Allocator) !void {
    // The table's end releases what no deinit and no sweep reached - a scope
    // with no Browser (runtime.initializeRuntime's) runs no sweeps - so it
    // must exist, and know its scope, once a state is made here.
    const registry = try registryFor(instance);
    if (registry.scope.load(.monotonic) == null) registry.scope.store(runtime.BrowserScope.ofInstance(instance), .release);
    // What the state owns is allocated from its Browser's allocator
    // (runtime.allocatorOf), found from its address: so the allocator it was
    // made with must BE that one - true in a Browser, whose realms are given
    // its scope's allocator; a test realm is given its scope's too (lane perf2
    // batch 6, docs/lessons/architecture-a-nodes-creation-allocator-is-its-
    // browsers-only-inside-a-browser.md). Workers' targets included: a
    // worker's realm carries its owner's Browser scope
    // (tests/html/perf2b6_worker_target_allocator_test.zig).
    if (std.debug.runtime_safety and !runtime.isScopeAllocator(instance, allocator))
        std.debug.panic("an EventTarget ({s}) made with an allocator that is not its Browser's (runtime.allocatorOf would free through another)", .{instance.vtable.name});
    instance.ctx.event_targets_noted = true;
}

/// One Browser's lazily made EventTarget states (`LazyEntry`) - a side table
/// of its runtime.BrowserScope (`.event_targets`, instances B1): a Browser's
/// entries are its own, its end takes them with it, and no other Browser's
/// end reaches them. Every other EventTarget's state is in its own State
/// (`Own`).
///
/// Every lazy entry of every thread of the Browser is here - its window
/// thread and each of its workers' (docs/instances.md) - so the map is
/// reached only under `mutex`. A value is a block its instance's thread
/// allocated and frees, so a pointer read under the lock stays good after it;
/// what an entry holds of the engine (listeners' callbacks, event handlers) is
/// released OUTSIDE the lock, on the entry's own thread (`releaseEntry`).
pub const Registry = struct {
    /// Protects `map` and `guard`; held for one map operation or one sweep
    /// of the map, never across a call that can reach the engine or script.
    mutex: std.Io.Mutex = .init,
    map: ?infra.address_map.AddressHashMap(usize, *InternalState) = null,
    allocator: std.mem.Allocator,
    /// A lazy entry leaves the registry at its realm's end, or when its
    /// instance's state is torn down; the guard rehashes before an insert
    /// once the tombstones those removals leave could take half the free
    /// slots (webidl.utils.tombstones).
    guard: webidl.utils.tombstones.TombstoneGuard = .{},
    /// The scope this table is a side table of, recorded by the first state
    /// made in it (`noteFirst`): its end walks the scope's slab for the
    /// chained states left, as it releases the lazy entries left.
    scope: std.atomic.Value(?*runtime.BrowserScope) = .init(null),
    /// The Browser's listeners that a signal holds abort steps for
    /// (`Bits.abort_steps`), by listener id: each one's `SignalRemoval`,
    /// so the record leaves its signal when its listener leaves its list
    /// (`forgetAbortSteps`). Under `mutex`. A record here is still in its
    /// signal's abort algorithms, or in its abort walk; whoever takes it out
    /// of this map decides who frees it (`SignalRemoval`).
    signal_removals: std.AutoHashMapUnmanaged(u64, *SignalRemoval) = .empty,
    removals_guard: webidl.utils.tombstones.TombstoneGuard = .{},

    pub fn init(allocator: std.mem.Allocator) Registry {
        return .{ .allocator = allocator };
    }

    /// The Browser's scope ends, after its agent: what entries made since its
    /// sweep (`sweepRemaining`) still hold is released without the engine,
    /// which is gone. Their blocks go with the Browser's arena.
    pub fn deinit(self: *Registry) void {
        // The chained states left (Own): a walk of the scope's slab, which
        // ends after its tables. Without the engine, which is gone.
        if (self.scope.load(.acquire)) |scope| {
            Own.sweep(scope, self, struct {
                fn visit(registry: *Registry, instance: *runtime.Instance, internal: *InternalState) void {
                    internal.deinitEx(runtime.allocatorOf(instance), registry, false);
                }
            }.visit);
            // And the nodes left with a NodeBase (a scope no Browser swept):
            // their lists are fields of their rare blocks.
            releaseNodesListeners(scope, self, false);
        }
        if (self.takeAll()) |taken| {
            var map = taken;
            // Every entry is this scope's: its allocator is this table's.
            var iter = map.valueIterator();
            while (iter.next()) |internal_ptr| internal_ptr.*.deinitEx(self.allocator, self, false);
            map.deinit();
        }
        // Records whose listeners no release reached. Each leaves a signal
        // that still lists it (its slot is still the signal's: the slab ends
        // after the tables) and is freed: no abort walk runs at a Browser's
        // end, and a signal torn down already dropped its records, which
        // took them out of this map.
        var removals = self.signal_removals.valueIterator();
        while (removals.next()) |record| {
            if (record.*.signalStands()) _ = abort_algorithms.removeListed(record.*.signal, record.*);
            self.allocator.destroy(record.*);
        }
        self.signal_removals.deinit(self.allocator);
    }

    /// Index `record` under its listener's id. Locks `mutex`.
    fn putRemoval(self: *Registry, record: *SignalRemoval) error{OutOfMemory}!void {
        self.lock();
        defer self.unlock();
        self.removals_guard.beforeInsert(&self.signal_removals);
        try self.signal_removals.put(self.allocator, record.listener_id, record);
    }

    /// Take the record indexed under listener `id`, if any. Locks `mutex`.
    /// A table that empties after a large one gives its slots back.
    fn takeRemoval(self: *Registry, id: ListenerId) ?*SignalRemoval {
        self.lock();
        defer self.unlock();
        const kv = self.signal_removals.fetchRemove(id) orelse return null;
        self.removals_guard.noteRemoval(&self.signal_removals);
        if (self.signal_removals.count() == 0 and self.signal_removals.capacity() > 64) {
            self.signal_removals.clearAndFree(self.allocator);
            self.removals_guard.reset();
        }
        return kv.value;
    }

    fn lock(self: *Registry) void {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
    }

    fn unlock(self: *Registry) void {
        std.Io.Threaded.mutexUnlock(&self.mutex);
    }

    /// The map, made on first use. Called with `mutex` held.
    fn ensure(self: *Registry) *infra.address_map.AddressHashMap(usize, *InternalState) {
        if (self.map == null) self.map = infra.address_map.AddressHashMap(usize, *InternalState).init(self.allocator);
        return &self.map.?;
    }

    /// Take `key`'s entry out of the map. Called with `mutex` held; the
    /// caller releases it (`releaseEntry`) after unlocking.
    fn take(self: *Registry, key: usize) ?*InternalState {
        const map = &(self.map orelse return null);
        const kv = map.fetchRemove(key) orelse return null;
        self.guard.noteRemoval(map);
        return kv.value;
    }

    /// The whole map, taken out for a final sweep. Called with `mutex` held,
    /// or by the table's own end.
    fn takeAll(self: *Registry) ?infra.address_map.AddressHashMap(usize, *InternalState) {
        const map = self.map orelse return null;
        self.map = null;
        self.guard.reset();
        return map;
    }
};

/// `instance`'s Browser's registry, made on first use.
fn registryFor(instance: *runtime.Instance) !*Registry {
    return runtime.BrowserScope.ofInstance(instance).table(.event_targets, Registry);
}

/// `instance`'s Browser's registry, if it has one.
fn registryOf(instance: *runtime.Instance) ?*Registry {
    return runtime.BrowserScope.ofInstance(instance).existingTable(.event_targets, Registry);
}

/// dom.teardown_sweeps, first: at its Browser's end, release what every one
/// of `scope`'s remaining entries holds of the engine (listeners' callbacks,
/// event handlers) - BEFORE its agent ends (Browser.deinit), and after every
/// worker of the Browser has ended, so every entry left is this thread's.
fn sweepRemaining(scope: *runtime.BrowserScope) void {
    // The chained EventTargets no deinit reached: a walk of the Browser's
    // slab (runtime.OwnState.sweep), each field cleared after.
    const registry = scope.existingTable(.event_targets, Registry);
    Own.sweep(scope, registry, struct {
        fn visit(table: ?*Registry, instance: *runtime.Instance, internal: *InternalState) void {
            internal.deinitEx(runtime.allocatorOf(instance), table, true); // the agent is alive: release its values
        }
    }.visit);
    // The nodes no deinit reached: their lists are fields of their rare
    // blocks, which the `.nodes` sweep frees later, with nothing left to
    // release.
    releaseNodesListeners(scope, registry, true);
    // Then the lazy entries.
    const table = registry orelse return;
    table.lock();
    var taken = table.takeAll();
    table.unlock();
    if (taken) |*map| {
        var iter = map.valueIterator();
        while (iter.next()) |internal_ptr| {
            internal_ptr.*.deinitEx(table.allocator, table, true); // the agent is alive: release its values
        }
        map.deinit();
    }
}

/// Release the event listener list of every node of `scope` whose NodeBase
/// still stands - a walk of the Browser's slab, for its end. The engine's
/// values only while `engine_alive`; the listeners' signal records are
/// `registry`'s, the scope's table.
fn releaseNodesListeners(scope: *runtime.BrowserScope, registry: ?*Registry, engine_alive: bool) void {
    const Walk = struct {
        registry: ?*Registry,
        engine_alive: bool,
        fn visit(self: *const @This(), node: *dom_module.NodeBase) void {
            if (!node.hasEventListenerBlock()) return;
            const listeners: Listeners = .{ .place = .{ .node = node } };
            listeners.release(node.allocator(), self.registry, self.engine_alive);
        }
    };
    const walk: Walk = .{ .registry = registry, .engine_alive = engine_alive };
    dom_module.instance_bridge.visitNodes(scope, std.math.maxInt(usize), &walk, Walk.visit);
}

inline fn getInternalFromRegistry(instance: *runtime.Instance) ?*InternalState {
    // A chained EventTarget's state: a field of the object.
    if (Own.get(instance)) |internal| return internal;
    // Otherwise an entry made lazily, if any.
    return lazyEntryOf(instance);
}

noinline fn lazyEntryOf(instance: *runtime.Instance) ?*InternalState {
    const registry = registryOf(instance) orelse return null;
    registry.lock();
    const map = registry.ensure();
    const internal = map.get(@intFromPtr(instance)) orelse {
        registry.unlock();
        return null;
    };
    // INTERIM until every EventTarget impl chains init/deinit (queue): an
    // entry made lazily for an instance that has since been freed, whose slot
    // this instance now has. The listeners are the dead instance's: they go
    // now - its realm still lives, or its end would have released the entry -
    // and this instance has none.
    if (LazyEntry.of(internal).generation != runtime.SlabAllocator.generationOf(instance)) {
        const stale = registry.take(@intFromPtr(instance));
        registry.unlock();
        if (stale) |entry| releaseEntry(@intFromPtr(instance), entry);
        return null;
    }
    registry.unlock();
    return internal;
}

fn setInternalInRegistry(instance: *runtime.Instance, internal: *InternalState) !void {
    const registry = try registryFor(instance);
    var stale: ?*InternalState = null;
    defer if (stale) |entry| releaseEntry(@intFromPtr(instance), entry);
    registry.lock();
    defer registry.unlock();
    const map = registry.ensure();
    // A lazily made entry still under this address is a freed instance's
    // (see `LazyEntry`): it goes before the new one takes its place, rather
    // than being overwritten with its listeners still held.
    if (map.get(@intFromPtr(instance))) |old| {
        if (old != internal) stale = registry.take(@intFromPtr(instance));
    }
    registry.guard.beforeInsert(map);
    try map.put(@intFromPtr(instance), internal);
}

/// The entry for an instance that never ran EventTarget's init (see
/// `LazyEntry`), made on its first addEventListener.
fn lazyInternal(instance: *runtime.Instance) !*InternalState {
    if (getInternalFromRegistry(instance)) |internal| return internal;
    const entry = try runtime.arenaOf(instance).create(LazyEntry);
    errdefer runtime.arenaOf(instance).destroy(LazyEntry, entry);
    entry.* = .{ .realm = instance.ctx, .generation = runtime.SlabAllocator.generationOf(instance) };
    try setInternalInRegistry(instance, &entry.state);
    return &entry.state;
}

/// Release an entry taken out of the registry and what it holds - its
/// listeners' callbacks and its event handlers. Only for an entry whose
/// realm's agent lives, on that agent's thread, with the registry unlocked.
/// `address` is its instance's: the block goes back to that instance's
/// Browser's arena (runtime.arenaOf), where it was made.
fn releaseEntry(address: usize, internal: *InternalState) void {
    const instance: *runtime.Instance = @ptrFromInt(address);
    internal.deinitEx(runtime.allocatorOf(instance), registryOf(instance), true);
    runtime.arenaOf(instance).destroy(LazyEntry, LazyEntry.of(internal));
}

/// EventTarget's unloading cleanup step (dom.unloading_cleanup): the entries
/// made lazily for `environment`'s instances leave with it - nothing else
/// removes them (see `LazyEntry`) - and what they hold is released now,
/// while the realm's agent lives. A worker's agent ends right after its
/// realm, and the browser's end, which releases whatever is left here, is
/// too late for it.
fn releaseRealmEntries(environment: runtime.Context) void {
    // The realm's Browser's entries: its objects are that Browser's.
    const scope = environment.browserScope() orelse return;
    const registry = scope.existingTable(.event_targets, Registry) orelse return;
    // The lists live for this call: the Browser's allocator, as the table's
    // own (allocator mapped pages for them at every realm end).
    const allocator = registry.allocator;
    const Doomed = struct { address: usize, internal: *InternalState };
    var doomed: std.ArrayListUnmanaged(Doomed) = .empty;
    defer doomed.deinit(allocator);
    {
        registry.lock();
        defer registry.unlock();
        const map = &(registry.map orelse return);
        var keys: std.ArrayListUnmanaged(usize) = .empty;
        defer keys.deinit(allocator);
        var it = map.iterator();
        while (it.next()) |entry| {
            if (LazyEntry.of(entry.value_ptr.*).realm == environment) keys.append(allocator, entry.key_ptr.*) catch continue;
        }
        // Room first: an entry taken out must reach `releaseEntry`. Out of
        // memory, the entries stay in the map for the Browser's end.
        doomed.ensureTotalCapacity(allocator, keys.items.len) catch return;
        for (keys.items) |key| {
            const taken = registry.take(key) orelse continue;
            doomed.appendAssumeCapacity(.{ .address = key, .internal = taken });
        }
    }
    for (doomed.items) |entry| releaseEntry(entry.address, entry.internal);
}

fn removeFromRegistry(instance: *runtime.Instance) void {
    const registry = registryOf(instance) orelse return;
    registry.lock();
    const taken = registry.take(@intFromPtr(instance));
    registry.unlock();
    // Return the block, not just the map entry: EventTarget keeps its own
    // registry of lazy entries rather than using InstanceRegistry, so it needs
    // its own release.
    if (taken) |internal| {
        runtime.arenaOf(instance).destroy(LazyEntry, LazyEntry.of(internal));
    }
}

/// DOM §2.7 - default passive value
/// The default passive value, given an event type type and an EventTarget eventTarget
fn defaultPassiveValue(@"type": EventTypeKey, event_target: *runtime.Instance) bool {
    // DOM default passive value step 1: the four types AND the specified
    // targets. Chrome/Safari ship this; Firefox's older target defaults lag.
    // Check the common non-passive type first, without walking any tree.
    if (!@"type".isOneOf(&.{ "touchstart", "touchmove", "wheel", "mousewheel" })) return false;
    if (event_target.stateAs(interfaces.Window.State) != null) return true;
    const node_type = interfaces.Node.get_nodeType(event_target) catch return false;
    if (node_type == interfaces.Node.get_DOCUMENT_NODE()) return true;
    const document = (interfaces.Node.get_ownerDocument(event_target) catch null) orelse return false;
    if ((interfaces.Document.get_documentElement(document) catch null) == event_target) return true;
    if ((interfaces.Document.get_body(document) catch null) == event_target) return true;
    // Step 2: all other targets, including plain EventTargets, are false.
    return false;
}

/// The next listener's id: a listener is found by id only in its own
/// target's list (a signal's removal steps, dispatch's clone), so an id
/// needs no owner - only uniqueness, and that a target's next listener has a
/// greater one than its last: one counter, read with a fetch-add, gives each
/// thread increasing values, and a target's list is changed on its own
/// thread only (dom.event_listener_list `Cursor`).
// process-wide: an id counter whose only property is uniqueness in the process (a listener is found by id only in its target's list); written with an atomic fetch-add from every thread that runs script, it carries no state of any instance.
var next_listener_id: std.atomic.Value(u64) = .init(1);

fn nextListenerId() ListenerId {
    const id = next_listener_id.fetchAdd(1, .monotonic);
    // 2^48 listeners at one a microsecond is nine years of nothing else.
    return std.math.cast(ListenerId, id) orelse @panic("event listener ids exhausted");
}

/// The abort steps of "add an event listener" step 6, as the signal holds
/// them: a small record of the Browser's allocator (its target's,
/// runtime.allocatorOf), indexed by its listener's id in the Browser's
/// `Registry` while its listener is in a list (`Bits.abort_steps`).
///
/// The target is held by address and slab generation, because it can be
/// collected first - nothing V8 sees keeps it alive for the signal's sake -
/// the listener by id, and the signal by address and generation, for the
/// listener's side to take the steps off it.
///
/// Who frees it is who takes it off the signal's abort algorithms:
/// - the signal: `run` when it aborts (its walk took the list), `drop` when it
///   is torn down unaborted; each takes the index entry first, if still there;
/// - the listener's side, when the listener leaves its list - removed,
///   fired `once`, erased, or torn down with its target (`forgetAbortSteps`):
///   it takes the index entry, then the algorithm off a signal that still
///   lists it (dom.abort_algorithms.removeListed), and frees it only then. A
///   signal whose abort walk holds it (an earlier algorithm of the walk
///   removed the listener) lists it no more: the walk runs it and frees it.
///
/// Before lane leak3 this was one std.heap.page_allocator page per listener
/// (16 KiB on macOS, a mapping on Linux), left on the signal by a listener
/// removed any other way until the signal aborted or died (allocator-
/// hardening design 10.1 item 3; docs/lessons/architecture-std-heap-page-
/// allocator-maps-a-page-per-allocation.md). The design is Gecko's: a
/// listener's ListenerSignalFollower unfollows its signal when the listener
/// is removed (dom/events/EventListenerManager.cpp, `RemoveEventListenerInternal`
/// and `ListenerSignalFollower`; read, not copied - MPL), where WebKit's
/// algorithm stays on the signal until it aborts (EventTarget::addEventListener,
/// `signal->addAlgorithm`). Blink's signal holds its algorithms weakly, by a
/// handle the listener keeps (abort_signal.h `AlgorithmHandle`), which ends
/// the same way: gone with the listener.
const SignalRemoval = struct {
    target: *runtime.Instance,
    target_generation: u64,
    signal: *runtime.Instance,
    signal_generation: u64,
    listener_id: ListenerId,

    /// Whether the signal's slot is still the signal's.
    fn signalStands(self: *const SignalRemoval) bool {
        return runtime.SlabAllocator.generationOf(self.signal) == self.signal_generation;
    }

    /// The signal took it off its abort algorithms to run it or drop it, so
    /// it is the caller's to free: off the index first, if the listener's
    /// side has not taken it (it may have, while the walk held it). Returns
    /// the Browser's table, if it still has one. Its scope is read from the
    /// signal's address, which answers until the Browser ends.
    fn unindex(self: *SignalRemoval) struct { ?*Registry, std.mem.Allocator } {
        const scope = runtime.BrowserScope.ofInstance(self.signal);
        const registry = scope.existingTable(.event_targets, Registry);
        if (registry) |table| _ = table.takeRemoval(self.listener_id);
        return .{ registry, scope.allocator };
    }

    fn run(ctx: *anyopaque) void {
        const self: *SignalRemoval = @ptrCast(@alignCast(ctx));
        // Off the index before the listener goes, so its release below finds
        // nothing to take off the signal (its walk has the list).
        const registry, const allocator = self.unindex();
        defer allocator.destroy(self);
        // "Remove an event listener with eventTarget and listener."
        if (runtime.SlabAllocator.generationOf(self.target) != self.target_generation) return;
        const listeners = listenersOf(self.target) orelse return;
        const index = listeners.indexOfId(self.listener_id) orelse return;
        // "Set listener's removed to true and remove listener from
        // eventTarget's event listener list": out of the list, it is out of
        // every clone a dispatch walks (dom.event_listener_list `Cursor`).
        const removed = listeners.removeAt(index);
        releaseListener(runtime.allocatorOf(self.target), registry, removed, true);
        listenersChanged(listeners, self.target);
    }

    fn drop(ctx: *anyopaque) void {
        const self: *SignalRemoval = @ptrCast(@alignCast(ctx));
        _, const allocator = self.unindex();
        allocator.destroy(self);
    }
};

/// The listener `id` left its target's list and has abort steps on a signal
/// (`Bits.abort_steps`): take its record off the signal and free it - unless
/// the signal's abort walk holds the record, which then runs it and frees it
/// (`SignalRemoval`). `registry` is the target's Browser's.
fn forgetAbortSteps(registry: ?*Registry, id: ListenerId) void {
    const table = registry orelse return;
    // Not indexed: the signal ran or dropped it already, or arming it failed.
    const record = table.takeRemoval(id) orelse return;
    // A signal whose slot was freed without its teardown dropping its
    // algorithms holds nothing any more; one that stands gives it up only if
    // it still lists it.
    if (record.signalStands() and !abort_algorithms.removeListed(record.signal, record)) return;
    table.allocator.destroy(record);
}

/// "Add an event listener" step 6 for the listener `id` just appended to
/// `instance`'s list with `abort_steps` set: give `signal` the abort steps
/// that remove it. Its record is indexed first, so a failure after the
/// listener was stored leaves it registered with no steps, "as an
/// allocation failure anywhere else would" - and its bit finds no record.
fn armAbortSteps(instance: *runtime.Instance, signal: *runtime.Instance, id: ListenerId) !void {
    // "Add an algorithm" step 1: an aborted signal takes none. Step 2 of
    // "add an event listener" returned for one, and nothing since runs
    // script; asked again so that no record is ever indexed that no signal
    // lists.
    if (interfaces.AbortSignal.get_aborted(signal) catch true) return;
    const registry = try registryFor(instance);
    const record = try registry.allocator.create(SignalRemoval);
    record.* = .{
        .target = instance,
        .target_generation = runtime.SlabAllocator.generationOf(instance),
        .signal = signal,
        .signal_generation = runtime.SlabAllocator.generationOf(signal),
        .listener_id = id,
    };
    registry.putRemoval(record) catch |err| {
        registry.allocator.destroy(record);
        return err;
    };
    abort_algorithms.add(signal, .{ .ctx = record, .run = SignalRemoval.run, .drop = SignalRemoval.drop }) catch {
        _ = registry.takeRemoval(id);
        registry.allocator.destroy(record);
    };
}

/// The listener of `list` that "add an event listener" step 5 and
/// removeEventListener() ask for: the one whose type is `key`'s, whose
/// callback is `callback` (BORROWED) and whose capture is `capture`. A long
/// list is asked by the callback's number (`CallbackNumbers`).
inline fn indexOfListener(list: ListenerList, key: EventTypeKey, callback: runtime.JSValue, capture: bool, numbers: CallbackNumbers) ?usize {
    if (list.isLong()) return indexInLongList(list, key, callback, capture, numbers);
    const wanted: listener_list.Bits = .{ .id = 0, .tag = key.tag, .capture = capture };
    for (list.view(), 0..) |*listener, i| if (isListener(listener, wanted, key, callback)) return i;
    return null;
}

noinline fn indexInLongList(list: ListenerList, key: EventTypeKey, callback: runtime.JSValue, capture: bool, numbers: CallbackNumbers) ?usize {
    const wanted: listener_list.Bits = .{ .id = 0, .tag = key.tag, .capture = capture };
    var found = list.candidates(key, .listener, capture, numbers.ofObject(callback));
    while (found.next()) |i| if (isListener(&list.view()[i], wanted, key, callback)) return i;
    return null;
}

/// Whether `listener` is of `key`'s type, has the callback `callback` and is
/// like `wanted` in the rest: a listener, not an event handler's, and its
/// capture.
///
/// Two callback interface values are the same when they are the same object
/// (engine.sameObject): the binding makes one of nothing but an object (WebIDL
/// 3.2.16). An event handler's listener is never it: its callback is the event
/// handler processing algorithm, which script never holds, and only
/// deactivating the handler removes it.
inline fn isListener(listener: *const Listener, wanted: listener_list.Bits, key: EventTypeKey, callback: runtime.JSValue) bool {
    if (!listener.bits.looksLike(wanted) or !listener.type.matches(key)) return false;
    return engine.sameObject(valueOf(listener.object, listener.bits.traced), callback);
}

/// What a long list finds a listener's callback by (dom.event_listener_list
/// `Index`): the engine's identity hash of its object, which is the object's
/// for its life, wherever a collection moves it. In an engine that has none
/// every callback has the same number, and the listeners of one type and
/// capture are compared one after the other.
const CallbackNumbers = struct {
    /// The target's realm: any of its agent's will do.
    realm: runtime.Context,

    fn ofObject(self: CallbackNumbers, callback: runtime.JSValue) u32 {
        return engine.identityHash(self.realm, callback) catch 0;
    }

    pub fn of(self: CallbackNumbers, listener: *const Listener) u32 {
        return self.ofObject(valueOf(listener.object, listener.bits.traced));
    }
};

/// DOM §2.7 - add an event listener
/// To add an event listener, given an EventTarget object eventTarget and
/// an event listener listener - here its type and its callback, both the
/// binding's, BORROWED for the call, and its flattened options.
///
/// The callback is kept once the list is known not to have the listener:
/// adding one it has - which a page that sets its listeners up twice does, and
/// a framework on every render - makes no hold and lets none go.
fn addAnEventListener(listeners: Listeners, instance: *runtime.Instance, @"type": []const u8, callback: ?runtime.BorrowedCallbackInterface, options: FlatOptions) !void {
    // Step 1: ServiceWorkerGlobalScope warning (skipped - not applicable)

    // Step 2: If listener's signal is not null and is aborted, then return
    if (options.signal) |signal| {
        if (interfaces.AbortSignal.get_aborted(signal) catch false) return;
    }

    // Step 3: If listener's callback is null, then return
    const given = callback orelse return;

    // Step 4: If listener's passive is null, then set it to the default
    // passive value given listener's type and eventTarget.
    const key = EventTypeKey.of(@"type");
    const passive = options.passive orelse defaultPassiveValue(key, instance);
    // A host's discouragedAPIUse violation: a listener for a scroll-blocking
    // event left non-passive without saying so (Blink's EventTarget::
    // SetDefaultAddEventListenerOptions). One load while no host listens.
    if (options.passive == null and !passive) if (dom_module.performance_monitor.active(instance.ctx)) |monitor| {
        if (dom_module.performance_monitor.isScrollBlocking(@"type")) {
            var buffer: [256]u8 = undefined;
            if (std.fmt.bufPrint(&buffer, "Added non-passive event listener to a scroll-blocking '{s}' event. Consider marking event handler as 'passive' to make the page more responsive. See https://www.chromestatus.com/feature/5745543795965952", .{@"type"})) |text| {
                monitor.report(instance.ctx, .discouraged_api_use, text, 0);
            } else |_| {}
        }
    };

    // Step 5: If eventTarget's event listener list does not contain an event
    // listener whose type is listener's type, callback is listener's
    // callback, and capture is listener's capture, then append listener to
    // eventTarget's event listener list.
    //
    // Already there: its abort steps (step 6) would remove a listener that was
    // never appended, which does nothing, so none are added.
    const numbers: CallbackNumbers = .{ .realm = instance.ctx };
    if (indexOfListener(listeners.current(), key, given.object, options.capture, numbers) != null) return;

    const allocator = runtime.allocatorOf(instance);
    const kept_type = listener_list.EventType.initKeyed(allocator, key) catch return error.OutOfMemory;
    listeners.ensureUnusedCapacity(allocator, 1, numbers) catch {
        kept_type.deinit(allocator);
        return error.OutOfMemory;
    };
    // The callback interface value, a hold of the listener's own, with its
    // callback context. Last: nothing after it can fail.
    const kept: Kept = .ofInterface(given, tracesValues(listeners, instance));
    const id = nextListenerId();
    // One read of the list for the append and the owner's flag: nothing
    // between here and the end of step 5 can move it.
    var list = listeners.current();
    list.appendAssumeCapacity(.{
        .type = kept_type,
        .object = kept.object,
        .context = kept.context,
        .bits = .{
            .id = id,
            .tag = key.tag,
            .capture = options.capture,
            .passive = passive,
            .once = options.once,
            .abort_steps = options.signal != null,
            .traced = kept.traced,
            .script = if (kept.script_function) .of_context else .unknown,
        },
    }, numbers);
    // Appended: its owner hears of it before step 6 can fail.
    if (list.watched()) dom_module.event_listener_changes.changed(instance);

    // Step 6: the listener's signal, if it has one, takes the listener away
    // when it aborts.
    // The listener is stored; failing to arm its removal leaves it
    // registered, as an allocation failure anywhere else would.
    if (options.signal) |signal| try armAbortSteps(instance, signal, id);
}

/// DOM §2.7 - remove an event listener, as removeEventListener() runs it
/// ("If this's event listener list contains an event listener whose type is
/// type, callback is callback, and capture is capture, then remove an event
/// listener"). `callback` is BORROWED.
fn removeAnEventListener(listeners: Listeners, instance: *runtime.Instance, @"type": []const u8, callback: ?runtime.BorrowedCallbackInterface, capture: bool) void {
    // Step 1: ServiceWorkerGlobalScope warning (skipped - not applicable)

    // No listener has a null callback ("add an event listener" step 3).
    const given = callback orelse return;
    // One read of the list for the scan, the removal and the owner's flag:
    // the comparison runs no script, and a removal moves no block.
    var list = listeners.current();
    const index = indexOfListener(list, EventTypeKey.of(@"type"), given.object, capture, .{ .realm = instance.ctx }) orelse return;

    // Step 2: Set listener's removed to true and remove listener from
    // eventTarget's event listener list. A listener out of the list is out
    // of every clone a dispatch walks (dom.event_listener_list `Cursor`),
    // which is what its removed flag is for; its callback goes with it.
    const removed = list.removeAt(index);
    releaseListener(runtime.allocatorOf(instance), registryOf(instance), removed, true);
    if (list.watched()) dom_module.event_listener_changes.changed(instance);
}

/// An event handler's new value (HTML 8.1.8.1), until it is stored.
const NewHandlerValue = union(enum) {
    /// The callback function the binding converted, BORROWED for the call: the
    /// list makes the one hold of it.
    given: runtime.BorrowedCallbackFunction,
    /// The callback function compiling a raw handler made, OWNED.
    compiled: engine.CallbackFunction,
    /// An internal raw uncompiled handler (a content attribute).
    raw: *RawHandler,

    fn release(self: NewHandlerValue, allocator: std.mem.Allocator) void {
        switch (self) {
            .given => {},
            .compiled => |callback| callback.release(),
            .raw => |raw| raw.destroy(allocator),
        }
    }

    /// Hand the value to `listener`, an event handler's: from here on it is
    /// the list's - a function as a traced hold when `traced` (its target's
    /// list is traced: `tracesValues`), a strong one otherwise.
    fn keepIn(self: NewHandlerValue, listener: *Listener, traced: bool) void {
        // Another function, of which nothing is known (`ScriptCallback`).
        listener.bits.script = .unknown;
        switch (self) {
            .given => |callback| {
                if (traced) {
                    const kept = callback.keepTraced();
                    listener.object = kept.hold.handle;
                    listener.context = kept.context;
                } else {
                    const kept = callback.keep();
                    listener.object = packObject(kept.function);
                    listener.context = kept.context;
                }
                listener.bits.traced = traced and listener.object != null;
                listener.bits.value = if (listener.object == null) .none else .compiled;
            },
            .compiled => |callback| {
                if (traced) {
                    defer callback.release();
                    const kept = (runtime.BorrowedCallbackFunction{ .function = callback.function.value }).keepTraced();
                    listener.object = kept.hold.handle;
                    listener.bits.traced = kept.hold.handle != null;
                } else {
                    listener.object = packObject(callback.function);
                    listener.bits.traced = false;
                }
                listener.context = callback.context;
                listener.bits.value = if (listener.object == null) .none else .compiled;
            },
            .raw => |raw| {
                listener.object = raw;
                listener.context = null;
                listener.bits.value = .raw;
                listener.bits.traced = false;
            },
        }
    }
};

// ============================================================================
// Event handlers per isolated world
// ============================================================================

/// Which world's event handler a step reads or writes (engine section 4.2a):
/// null - THE FAST PATH, one load (`worldsActive`): the target's Browser
/// made no isolated world, a type has one event handler, and every lookup
/// is the one it always was - or the id of a world. Blink keeps an event
/// handler per world: EventTarget::GetAttributeRegisteredEventListener
/// answers the handler listener that BelongsToTheCurrentWorld, and
/// SetAttributeEventListener replaces or removes that one only
/// (third_party/blink/renderer/core/dom/events/event_target.cc; BSD-3 -
/// reproduced, not copied) - so a world's `onclick = f` never replaces the
/// page's handler, the page's never a world's, and each reads its own.
const HandlerWorld = ?u32;

/// Whether `target`'s Browser made an isolated world.
fn worldsActive(target: *runtime.Instance) bool {
    const scope = target.ctx.browserScope() orelse return false;
    return scope.isolated_worlds_active.load(.monotonic);
}

/// The IDL attribute's world: the world of the script getting or setting it
/// (the current realm's; none running - a host's read - the main world's).
fn currentHandlerWorld(target: *runtime.Instance) HandlerWorld {
    if (!worldsActive(target)) return null;
    const realm = engine.currentRealm() orelse return engine.main_world;
    return realm.world;
}

/// A content attribute's world: the main world's - its handler is compiled
/// in the element's document's realm (HTML 8.1.8.1, "getting the current
/// value of the event handler" step 3), Blink's JSEventHandlerForContent
/// Attribute's main-world assumption.
fn mainHandlerWorld(target: *runtime.Instance) HandlerWorld {
    if (!worldsActive(target)) return null;
    return engine.main_world;
}

/// The world an event handler listener is of: its compiled value's callback
/// context's - the realm of the script that set it (the IDL attribute
/// converts the function with the incumbent realm as its callback context),
/// read from the realm's record so that a world realm that ended keeps its
/// handlers (runtime.ContextData.world) - and the main world for a raw
/// (content attribute) handler or one with no value.
fn handlerListenerWorld(listener: Listener) u32 {
    if (listener.bits.value != .compiled) return engine.main_world;
    const context = listener.context orelse return engine.main_world;
    return context.world;
}

/// HTML 8.1.8.1: "set eventHandler's value to" `value`, "then activate an
/// event handler given eventTarget and name" - the IDL attribute setter's
/// step 4, the content attribute's change steps 5.2-5.6 and "getting the
/// current value" step 3.12. The event handler's value is kept in its
/// listener: on error `value` is still the caller's, on success the
/// list's, and a value it replaces is released.
///
/// "Activate an event handler":
/// https://html.spec.whatwg.org/multipage/webappapis.html#activate-an-event-handler
fn storeEventHandler(target: *runtime.Instance, listeners: Listeners, key: EventTypeKey, value: NewHandlerValue, world: HandlerWorld) !void {
    const allocator = runtime.allocatorOf(target);
    // Activate step 3: "If eventHandler's listener is not null, then
    // return": the listener stays where it is - only the value changes,
    // which is how a handler set again keeps its place among the listeners
    // (Gecko's SetEventHandlerInternal, WebKit's setAttributeEventListener
    // and Servo's set_inline_event_listener replace it in place).
    if (listeners.indexOfHandlerIn(key, world)) |index| {
        var updated = listeners.at(index);
        value.keepIn(&updated, tracesValues(listeners, target));
        const old = listeners.replaceAt(index, updated);
        releaseValue(allocator, old, true);
        return;
    }
    // Steps 4-7: "Let callback be the result of creating a Web IDL
    // EventListener instance representing a reference to a function of one
    // argument that executes the steps of the event handler processing
    // algorithm", a listener whose type is the event handler event type and
    // whose callback is that one, added with "add an event listener" (its
    // step 4 gives it the default passive value; it is never capturing and
    // has no signal) - appended AFTER every listener added so far, which is
    // the order "the event listeners registered with addEventListener()
    // before the first time the event handler's value was set to non-null,
    // then the callback, then the ones registered after" depends on.
    const kept_type = try listener_list.EventType.initKeyed(allocator, key);
    errdefer kept_type.deinit(allocator);
    const numbers: CallbackNumbers = .{ .realm = target.ctx };
    try listeners.ensureUnusedCapacity(allocator, 1, numbers);
    var listener: Listener = .{
        .type = kept_type,
        .object = null,
        .context = null,
        .bits = .{ .id = nextListenerId(), .tag = key.tag, .passive = defaultPassiveValue(key, target), .kind = .handler },
    };
    value.keepIn(&listener, tracesValues(listeners, target));
    listeners.appendAssumeCapacity(listener, numbers);
    listenersChanged(listeners, target);
}

/// HTML "deactivate an event handler" given `target` and the event handler
/// for `event_type`, steps 3-6: its value becomes null and its listener is
/// removed, so a later non-null value activates a NEW listener, at the end.
/// https://html.spec.whatwg.org/multipage/webappapis.html#deactivate-an-event-handler
fn deactivateEventHandler(target: *runtime.Instance, listeners: Listeners, key: EventTypeKey, world: HandlerWorld) void {
    const index = listeners.indexOfHandlerIn(key, world) orelse return;
    // Step 3: "Set eventHandler's value to null." Steps 4-6: "Let listener
    // be eventHandler's listener. If listener is not null, then remove an
    // event listener with eventTarget and listener. Set eventHandler's
    // listener to null."
    const removed = listeners.removeAt(index);
    releaseListener(runtime.allocatorOf(target), registryOf(target), removed, true);
    listenersChanged(listeners, target);
}

/// HTML "erase all event listeners and handlers" given `target` (§8.1.8.1),
/// which document.open() runs over a document's nodes and its window.
/// "1. If eventTarget has an associated event handler map, then for each
/// name -> eventHandler of eventTarget's associated event handler map,
/// deactivate an event handler given eventTarget and name. 2. Remove all
/// event listeners given eventTarget."
pub fn eraseAllEventListenersAndHandlers(target: *runtime.Instance) void {
    const listeners = listenersOf(target) orelse return;
    if (listeners.len() == 0) return;
    const allocator = runtime.allocatorOf(target);
    const registry = registryOf(target);
    // Step 1, each handler's value null and its listener removed, then step
    // 2, DOM "remove all event listeners" - for each listener, "remove an
    // event listener" (its removed flag set, out of the list): every
    // listener leaves, each out of the list before what it owns is released.
    while (listeners.len() > 0) {
        const removed = listeners.removeAt(listeners.len() - 1);
        releaseListener(allocator, registry, removed, true);
    }
    listenersChanged(listeners, target);
}

/// "Getting the current value of the event handler" (HTML §8.1.8.1):
/// compile a raw content-attribute handler on first use, in the target's
/// current document, or return the already compiled value.
pub fn eventHandler(comptime Handler: type, target: *runtime.Instance, event_type: []const u8) Handler {
    comptime std.debug.assert(Handler == dom_module.event_handlers.HandlerValue);
    return getHandlerValue(target, event_type);
}

/// The event handler IDL attribute setter's steps 3 and 4 (HTML §8.1.8.1) on
/// `target`: null deactivates the handler; any other value becomes the
/// handler's value, which is then activated.
pub fn setEventHandler(comptime Handler: type, target: *runtime.Instance, event_type: []const u8, value: Handler) !void {
    // An instance that never ran EventTarget's init (`lazyInternal`: one a
    // platform object makes for itself, as Screen makes its
    // ScreenOrientation) gets its list here, as addEventListener makes it -
    // the setter threw InvalidStateError for one (lane tpg:
    // `screen.orientation.onchange = f`). Deactivating needs none: with no
    // list there is no handler to deactivate.
    const listeners = if (value == null) (listenersOf(target) orelse return) else try ensureListeners(target);
    // The script's world's handler (`HandlerWorld`).
    const world = currentHandlerWorld(target);
    // Step 3: "If the given value is null, then deactivate an event handler
    // given eventTarget and name."
    const handler = value orelse {
        deactivateEventHandler(target, listeners, .of(event_type), world);
        return;
    };
    // Step 4: set eventHandler's value to the given value, then activate it.
    // The binding's value is borrowed for the setter: the list keeps a hold
    // of its own, and the getter hands out that hold (lane leaks7).
    try storeEventHandler(target, listeners, .of(event_type), .{ .given = handler }, world);
}

/// The getter's value: the list's own hold, BORROWED.
fn getHandlerValue(target: *runtime.Instance, event_type: []const u8) dom_module.event_handlers.HandlerValue {
    const current = currentHandlerValue(target, event_type, currentHandlerWorld(target)) orelse return null;
    // The getter's value is null for a function the collector took (refcount
    // step 8): a traced hold reads empty once no trace from its target kept
    // it - its target went unreached in a collection and is wrapped again;
    // WebKit's JSEventListener answers null the same way once its JSC::Weak
    // is cleared.
    if (current.callback.function.value.isUndefined()) return null;
    return .{ .function = current.callback.function.value };
}

/// Content attribute change steps 5.2-5.6: store an owned raw body and
/// location and activate the handler, without compiling or running script.
fn setRawEventHandler(target: *runtime.Instance, event_type: []const u8, source: dom_module.event_handlers.RawSource) anyerror!void {
    const listeners = listenersOf(target) orelse return error.InvalidStateError;
    const new_value: NewHandlerValue = .{ .raw = try RawHandler.create(runtime.allocatorOf(target), source) };
    errdefer new_value.release(runtime.allocatorOf(target));
    // A content attribute's handler is the main world's (`mainHandlerWorld`).
    try storeEventHandler(target, listeners, .of(event_type), new_value, mainHandlerWorld(target));
}

/// dom.event_handlers.deactivateForContentAttribute: the content attribute
/// was removed - "deactivate an event handler" for the main world's handler
/// (`mainHandlerWorld`), whatever world's script removed it.
fn deactivateContentAttributeHandler(target: *runtime.Instance, event_type: []const u8) void {
    const listeners = listenersOf(target) orelse return;
    deactivateEventHandler(target, listeners, .of(event_type), mainHandlerWorld(target));
}

/// "Getting the current value of the event handler" (HTML 8.1.8.1) given
/// `target` and `event_type`: the handler's value - or, for an internal raw
/// uncompiled handler, step 3: compile it now (`dom.event_handlers.compileRaw`,
/// which the content attribute's owner installs), which sets the value to the
/// function or - for a body that does not parse - reports the syntax error
/// and leaves it null ("This does not deactivate the event handler"). A
/// handler whose document still has no browsing context stays raw and is
/// null for now (step 3.2: "If scripting is disabled for document, then
/// return null").
///
/// The handler stops being raw BEFORE it is compiled: compiling reports
/// errors, which can run script that reads this handler again, and that read must find it
/// settled rather than compile it a second time.
fn currentHandlerValue(target: *runtime.Instance, event_type: []const u8, world: HandlerWorld) ?HandlerValue {
    return handlerValueOf(currentHandler(target, event_type, world) orelse return null);
}

/// `currentHandlerValue` with the listener the value is kept in, a copy.
fn currentHandler(target: *runtime.Instance, event_type: []const u8, world: HandlerWorld) ?Listener {
    const listeners = listenersOf(target) orelse return null;
    const key = EventTypeKey.of(event_type);
    const index = listeners.indexOfHandlerIn(key, world) orelse return null;
    const listener = listeners.at(index);
    switch (listener.bits.value) {
        .none => return null,
        .native => invariant.fail(@src(), "the platform's own listener is no event handler's (Listener.isHandler)"),
        .compiled => return listener,
        .raw => {
            // Step 3.7.1: null before compilation can report an error and
            // re-enter the getter. Keep the listener and its position. The
            // source is ours during reentrancy, even if the attribute changes.
            const allocator = runtime.allocatorOf(target);
            const raw = listener.rawHandler().?;
            var cleared = listener;
            cleared.object = null;
            cleared.context = null;
            cleared.bits.value = .none;
            _ = listeners.replaceAt(index, cleared);
            switch (dom_module.event_handlers.compileRaw(target, event_type, raw.source())) {
                .scripting_disabled => {
                    // Step 3.2 runs no script: the listener is where it was,
                    // and stays raw.
                    if (listeners.indexOfId(listener.bits.id)) |at| {
                        _ = listeners.replaceAt(at, listener);
                    } else raw.destroy(allocator);
                    return null;
                },
                .settled => raw.destroy(allocator),
                .compiled => |callback| {
                    raw.destroy(allocator);
                    // HTML getting the current value steps 3.12-3.13. Take
                    // the compiled callback directly: IDL conversion here
                    // would capture the getter's caller as the incumbent.
                    const current = listenersOf(target) orelse {
                        callback.release();
                        return null;
                    };
                    storeEventHandler(target, current, key, .{ .compiled = callback }, world) catch {
                        callback.release();
                        return null;
                    };
                },
            }
            // Compilation may have changed the handler (or erased the target).
            return compiledHandler(target, event_type, world);
        },
    }
}

fn setHandlerValue(target: *runtime.Instance, event_type: []const u8, value: dom_module.event_handlers.HandlerValue) anyerror!void {
    try setEventHandler(dom_module.event_handlers.HandlerValue, target, event_type, value);
}

/// `setHandlerValue` for a direct member (dom.event_handlers.DirectSetter), whose limits are direct_addEventListener's: not of a target
/// whose list an owner watches, nor where an isolated world has handlers of its own.
fn setHandlerDirectly(target: *runtime.Instance, key: EventTypeKey, value: dom_module.event_handlers.HandlerValue) error{AskGeneric}!void {
    if (worldsActive(target)) return error.AskGeneric;
    const listeners = if (value == null) (listenersOf(target) orelse return) else (ensureListeners(target) catch return error.AskGeneric);
    if (listeners.watched()) return error.AskGeneric;
    const handler = value orelse return deactivateEventHandler(target, listeners, key, null);
    storeEventHandler(target, listeners, key, .{ .given = handler }, null) catch return error.AskGeneric;
}

/// An event handler's compiled value, BORROWED from its listener: the
/// callback function (the list's hold), which the getter returns. A call of
/// the handler reads it before any script runs, and never after
/// (`callListener`), so `this.onclick = null` inside one is safe.
const HandlerValue = struct {
    callback: engine.CallbackFunction,
};

fn handlerValueOf(listener: Listener) HandlerValue {
    return .{
        .callback = .{ .function = .{ .value = valueOf(listener.object, listener.bits.traced) }, .context = listener.context },
    };
}

/// The listener of `target`'s event handler for `event_type`, when its value
/// is a compiled one.
fn compiledHandler(target: *runtime.Instance, event_type: []const u8, world: HandlerWorld) ?Listener {
    const listeners = listenersOf(target) orelse return null;
    const index = listeners.indexOfHandlerIn(EventTypeKey.of(event_type), world) orelse return null;
    const listener = listeners.at(index);
    return if (listener.bits.value == .compiled) listener else null;
}

/// The flattened options. `capture` is always resolved; the rest come only from
/// the dictionary form.
const FlatOptions = struct {
    capture: bool = false,
    once: bool = false,
    passive: ?bool = null,
    signal: ?*runtime.Instance = null,
};

/// DOM "flatten" (https://dom.spec.whatwg.org/#concept-flatten-options)
/// over removeEventListener's `(EventListenerOptions or boolean)` and "flatten
/// more" (#event-flatten-more) over addEventListener's
/// `(AddEventListenerOptions or boolean)`, each as the binding converted it.
/// WebIDL 3.2.25 has already chosen the member - undefined, null and any
/// object are the dictionary, anything else ToBoolean (`true`, "AAAA", 2.3
/// are capture; "", NaN, 0 are not:
/// dom/events/EventListenerOptions-capture.html) - and read the dictionary's
/// members in order, the inherited `capture` first, then `once`, `passive`,
/// `signal`; a throwing getter, or a `signal` that is no AbortSignal (null
/// included), threw there.
fn flatten(options: webidl.Opt(typedefs.EventListenerOptionsOrBoolean)) bool {
    if (!options.wasPassed()) return false;
    return switch (options.getValue()) {
        // 1. "If options is a boolean, then return options."
        .boolean => |capture| capture,
        // 2. "Return options["capture"]."
        .event_listener_options => |dictionary| dictionary.capture orelse false,
    };
}

fn flattenMore(options: webidl.Opt(typedefs.AddEventListenerOptionsOrBoolean)) FlatOptions {
    if (!options.wasPassed()) return .{};
    return switch (options.getValue()) {
        // 1. "Let capture be the result of flattening options."
        .boolean => |capture| .{ .capture = capture },
        // 2-4. once, passive ("if options["passive"] exists": absent leaves
        // the default passive value to decide, which is not `passive:
        // false`) and signal.
        .add_event_listener_options => |dictionary| flatOf(&dictionary),
    };
}

/// "Flatten more" steps 2 to 4, and step 1, for a dictionary.
fn flatOf(dictionary: *const dictionaries.AddEventListenerOptions) FlatOptions {
    return .{
        .capture = dictionary.base.capture orelse false,
        .once = dictionary.once orelse false,
        .passive = dictionary.passive,
        .signal = dictionary.signal,
    };
}

/// Operation: addEventListener
/// Spec: https://dom.spec.whatwg.org/#dom-eventtarget-addeventlistener
pub fn call_addEventListener(instance: *runtime.Instance, @"type": runtime.DOMString, callback: ?runtime.BorrowedCallbackInterface, options: webidl.Opt(typedefs.AddEventListenerOptionsOrBoolean)) anyerror!void {
    // https://dom.spec.whatwg.org/#concept-flatten-more
    const flat = flattenMore(options);

    // Its event listener list - made, for an instance that never ran
    // EventTarget's init. The options' getters ran in the binding's
    // conversion, before this call: nothing below runs script before the
    // listener is in the list.
    const listeners = ensureListeners(instance) catch return error.OutOfMemory;

    // "Add an event listener with this and an event listener whose type is
    // type, callback is callback, capture is capture, passive is passive,
    // once is once, and signal is signal." The type and the callback are
    // BORROWED from the binding for the call: the list keeps an id for a type
    // the platform fires and a copy of any other, and a hold of its own of
    // the callback.
    try addAnEventListener(listeners, instance, @"type".asSlice(), callback, flat);
}

/// Operation: removeEventListener
/// Spec: https://dom.spec.whatwg.org/#dom-eventtarget-removeeventlistener
///
/// `options` is converted before this runs, whether or not the target has a
/// listener: WebIDL converts the arguments before the method's steps, and
/// Chrome 157, Firefox 159 and Safari 27 all run the options' `capture`
/// getter on a target with no listener and with a null callback (probe
/// tmp/probes/bind1-nullmember/report-g3.txt, 2026-11-24). The hand
/// conversion this replaced ran after the "no listener list" return below, so
/// the getter never ran there (crane/bind1-g3-conversion-order.html).
pub fn call_removeEventListener(instance: *runtime.Instance, @"type": runtime.DOMString, callback: ?runtime.BorrowedCallbackInterface, options: webidl.Opt(typedefs.EventListenerOptionsOrBoolean)) anyerror!void {
    const listeners = listenersOf(instance) orelse return;

    // https://dom.spec.whatwg.org/#concept-flatten
    //
    // Removal matches on type, callback AND capture, so discarding the flag
    // here meant `removeEventListener(t, fn, true)` could never find the
    // listener that `addEventListener(t, fn, true)` added.
    const capture = flatten(options);

    // The callback interface value, BORROWED for the call: only compared,
    // so nothing is kept.
    removeAnEventListener(listeners, instance, @"type".asSlice(), callback, capture);
}

// ----------------------------------------------------------------------------
// Direct members (src/webidl/codegen/direct_members.zig; lane bind621, GitHub
// #621): a target's listener added or removed by its type, its callback and its
// options: none, a boolean, or a dictionary whose members the binding read of a
// plain object of the page's, with no getter to run (GitHub #873). The
// same steps as the operations': they run no script, make no wrapper and free
// no node, so they need nothing of the binding's bracket. A list whose owner
// hears of its changes, and a host that hears of a listener that can block
// scrolling, are the operations' to tell. No fact of a document sends another
// listener there.
// ----------------------------------------------------------------------------

/// A direct member's target, a node or `dom.WithState(State)`, and where its listeners are: none kept for an object that never
/// ran EventTarget's init, the generic callback's to make.
inline fn directTarget(target: anytype) error{AskGeneric}!struct { *runtime.Instance, Listeners } {
    if (comptime @TypeOf(target) == *dom_module.NodeBase) return .{ target.instance(), .{ .place = .{ .node = target } } };
    const own = Own.ofState(target.state) orelse return error.AskGeneric;
    return .{ @constCast(target.instance), .{ .place = .{ .own = @constCast(&own.listeners) } } };
}

pub fn direct_addEventListener(target: anytype, @"type": *dom_module.CallText, callback: runtime.BorrowedCallbackInterface, options: *const dictionaries.AddEventListenerOptions) error{AskGeneric}!void {
    const instance, const listeners = try directTarget(target);
    if (listeners.current().watched()) return error.AskGeneric;
    // A host that hears of discouraged API use (DevTools, for as long as its session is open) is told of these alone.
    if (dom_module.performance_monitor.active(instance.ctx) != null and dom_module.performance_monitor.isScrollBlocking(@"type".bytes())) return error.AskGeneric;
    // No memory: nothing was added, and the operation, run from its first step, says so to script.
    addAnEventListener(listeners, instance, @"type".bytes(), callback, flatOf(options)) catch return error.AskGeneric;
}

pub fn direct_removeEventListener(target: anytype, @"type": *dom_module.CallText, callback: runtime.BorrowedCallbackInterface, options: *const dictionaries.EventListenerOptions) error{AskGeneric}!void {
    const instance, const listeners = try directTarget(target);
    if (listeners.current().watched()) return error.AskGeneric;
    removeAnEventListener(listeners, instance, @"type".bytes(), callback, options.capture orelse false);
}

/// Operation: dispatchEvent
/// Spec: https://dom.spec.whatwg.org/#dom-eventtarget-dispatchevent
pub fn call_dispatchEvent(instance: *runtime.Instance, event: *runtime.Instance) anyerror!bool {
    return dispatchEventWithTrust(instance, event, false, null, null, dom_module.event_dispatch.DispatchPath.any_world, .unasked);
}

/// dispatchEvent(event) of a page's script, whose receiver and argument are
/// the main-world wrappers of `target` and `event`: both in the calling frame
/// until the call returns (ActiveDispatch.event_kept). `own` is the target's
/// State, null for a node and for the Window. The binding calls it in place of
/// the generic callback (codegen direct_members.zig); it opens the bracket that
/// callback runs in, `script`, once somebody may hear the event.
/// `error.AskGeneric`, with no listener called and the event as it was, for one
/// that throws: the generic callback says so.
pub inline fn direct_dispatchEvent(target: *runtime.Instance, own: ?*const State, event: dom_module.WithState(interfaces.Event.State), script: anytype) error{AskGeneric}!bool {
    if (own) |state| if (dispatchUnheard(target, state, event)) |answer| return answer;
    const frame = script.enter();
    defer script.leave(frame);
    return dispatchEventWithTrust(target, @constCast(event.instance), false, null, null, dom_module.event_dispatch.DispatchPath.any_world, .yes) catch error.AskGeneric;
}

/// `dispatchEventWithTrust` for script's event at a target that stands alone
/// (`standsAlone`) and has no listener: what the event is left with, and
/// nothing that runs script, makes an object or lets a node go - so it needs no
/// bracket. Null, and nothing done, for any other, and for an event that holds
/// the node it was sent at before. A page that builds on events sends most of
/// them to nobody.
inline fn dispatchUnheard(target: *runtime.Instance, own: *const State, event: dom_module.WithState(interfaces.Event.State)) ?bool {
    const listeners = Own.ofState(own) orelse return null;
    if (listeners.listeners.len() != 0) return null;
    const state = event_dispatch.ofState(event.state) orelse return null;
    if (state.dispatch_flag or !state.initialized_flag or state.target_hold.hold.node != null or !standsAlone(target, state)) return null;
    state.is_trusted = false;
    state.target = target;
    state.finishDispatch(@constCast(event.instance), false);
    return !state.canceled_flag;
}

/// Whether the script that calls dispatchEvent(`event`) keeps the event's
/// main-world wrapper until the call returns: it passed that wrapper, and an
/// argument stays in the calling frame (dom.event_dispatch.ActiveDispatch.
/// event_kept) - and so does the receiver, the target's main-world wrapper
/// (`callListener`). Not an event with no wrapper, which no script passed: native
/// code dispatches one through this operation (HTMLElement's synthetic
/// click). Nor an isolated world's script's, which passed its own world's.
/// Asked before the dispatch's first listener, while the calling script's
/// realm is still the current one.
fn callerKeepsEvent(target: *runtime.Instance, event: *runtime.Instance) bool {
    dom_module.event_listener_list.DispatchCounts.count(target, .keeper_questions);
    if (!engine.hasWrapper(event)) return false;
    if (!worldsActive(target)) return true;
    const caller = engine.currentRealm() orelse return false;
    return caller.world == engine.main_world;
}

/// DOM 2.10 "fire an event", for an event the user agent has already created
/// and initialized: dispatch it with isTrusted true. Script's dispatchEvent()
/// is the only thing that makes an event untrusted. Everything reaches it
/// through `dom.fire_event`, which this installs.
fn dispatchTrusted(target: *runtime.Instance, event: *runtime.Instance) anyerror!bool {
    return dispatchEventWithTrust(target, event, true, null, null, dom_module.event_dispatch.DispatchPath.any_world, .no);
}

/// dom.fire_event.dispatchForgotten: an event that its caller made and never
/// looks at again, whose frame, `by`, keeps it (ActiveDispatch.event_kept).
fn dispatchForgotten(target: *runtime.Instance, event: *runtime.Instance, trusted: bool, by: *ActiveDispatch.Forgotten) anyerror!bool {
    return dispatchEventWithTrust(target, event, trusted, null, null, dom_module.event_dispatch.DispatchPath.any_world, .{ .forgotten = by });
}

/// dom.fire_event.dispatchTrustedInWorld: a trusted dispatch whose listeners
/// are isolated world `world`'s only - an error report's (Blink's
/// ErrorEvent::CanBeDispatchedInWorld).
fn dispatchTrustedInWorld(target: *runtime.Instance, event: *runtime.Instance, world: u32) anyerror!bool {
    return dispatchEventWithTrust(target, event, true, null, null, world, .no);
}

/// "Fire an event" at the Window `window` "with legacy target override flag
/// set" (HTML's Window load, pageshow, pagehide and unload): DOM dispatch
/// step 5's targetOverride is the Window's associated Document. A Window
/// with no Document (gone) dispatches as plain.
fn dispatchTrustedLegacyTargetOverride(window: *runtime.Instance, event: *runtime.Instance) anyerror!bool {
    const document = interfaces.Window.get_document(window) catch null;
    // The path holds its invocation targets, and every other target it
    // records is one of them - but the Document is not on a Window's path:
    // held here for the dispatch, as dispatch holds activationTarget
    // (refcount step 5g; Blink's LocalDOMWindow::DispatchEvent keeps the
    // Document it passes as the target).
    var document_hold: dom_module.node_holds.RefHold = .{};
    defer document_hold.release();
    document_hold.set(document);
    const special: ?dom_module.event_path.Special = if (document) |override| .{ .target_override = override } else null;
    return dispatchEventWithTrust(window, event, true, null, if (special) |*said| said else null, dom_module.event_dispatch.DispatchPath.any_world, .no);
}

/// dom.fire_event.dispatchTrustedUpTo: a trusted dispatch whose way up ends below the first parent of which `ends` says yes.
fn dispatchTrustedUpTo(target: *runtime.Instance, event: *runtime.Instance, ends: *const fn (parent: *runtime.Instance) bool) anyerror!bool {
    return dispatchEventWithTrust(target, event, true, null, &.{ .ends_below = ends }, dom_module.event_dispatch.DispatchPath.any_world, .no);
}

/// The dispatch of an event for steps that go by whether a listener threw: DOM's
/// "legacyOutputDidListenersThrowFlag", which inner invoke sets as it reports
/// what one threw. IndexedDB alone has it: a transaction is aborted when a
/// listener of its event threw, and committed otherwise when it has no request
/// left (5.7 step 10.6, 5.9 step 8, 5.10 step 8).
///
/// Departure, golden rule 2 [ruling cmds1-29]: a listener that did not run to
/// its end because its host ended it, or did not let it begin, sets the flag as
/// one that threw, and the microtasks behind it do. "Abort a running script"
/// (HTML 8.1.4.5) throws nothing: by the letter such a listener has returned,
/// and what it had asked for by then is all of the transaction. A page that is
/// closed in the middle of an upgrade, or a worker that is terminated there,
/// would leave a version with half of its stores to every page after it
/// (GitHub #1581). Of a listener that was ended, Chrome 160 and Firefox 162
/// keep nothing (Blink's JSBasedEventListener::Invoke sets the flag for all that
/// its TryCatch caught, a termination too; Gecko's EventListenerManager::
/// HandleEventSingleListener for a call that failed). Of a microtask behind it
/// they do keep what it had asked for: Firefox always, Chrome where the page
/// goes on. An upgrade that awaits its requests, as one does with any of the
/// libraries, runs in those microtasks, so half of it is as wrong there.
fn dispatchTrustedWithThrows(target: *runtime.Instance, event: *runtime.Instance, did_throw: *bool) anyerror!bool {
    // The agent's, for the target may be gone after its listeners ran.
    const agent = target.ctx.agent;
    const cut_short = if (agent) |own| engine.scriptsCutShort(own) else 0;
    const not_canceled = try dispatchEventWithTrust(target, event, true, did_throw, null, dom_module.event_dispatch.DispatchPath.any_world, .no);
    if (agent) |own| if (engine.scriptsCutShort(own) != cut_short) {
        did_throw.* = true;
    };
    return not_canceled;
}

/// dispatchEvent()'s steps with isTrusted given: false for script (DOM 2.8
/// step 2), true when the user agent fires the event.
/// `event_kept`: whether the frame of a script that asked for it keeps the
/// event's wrapper (ActiveDispatch.event_kept).
// inline: one load and a branch around `dispatchEventPlainly`, for a client's trace.
inline fn dispatchEventWithTrust(instance: *runtime.Instance, event: *runtime.Instance, trusted: bool, did_throw: ?*bool, special: ?*const dom_module.event_path.Special, only_world: u32, event_kept: ActiveDispatch.EventKept) anyerror!bool {
    if (dom_module.trace.onIn(instance.ctx, .event_dispatch) != null) return dispatchTraced(instance, event, trusted, did_throw, special, only_world, event_kept);
    return dispatchEventPlainly(instance, event, trusted, did_throw, special, only_world, event_kept);
}

/// `dispatchEventPlainly`, for a client that records a trace: when it began and ended, if anybody has heard the event.
noinline fn dispatchTraced(instance: *runtime.Instance, event: *runtime.Instance, trusted: bool, did_throw: ?*bool, special: ?*const dom_module.event_path.Special, only_world: u32, event_kept: ActiveDispatch.EventKept) anyerror!bool {
    @branchHint(.cold);
    // (The monitor is there for as long as the trace is, and the Browser's.)
    const monitor = dom_module.performance_monitor.active(instance.ctx) orelse return dispatchEventPlainly(instance, event, trusted, did_throw, special, only_world, event_kept);
    const heard = monitor.heard;
    const from = dom_module.trace.nowNs();
    const its_type = interfaces.Event.get_type(event) catch runtime.DOMString.initEmpty();
    const allocator = monitor.allocator;
    // Its listeners may let go of the event.
    const name = try allocator.dupe(u8, its_type.asSlice());
    defer allocator.free(name);
    defer if (monitor.heard != heard) monitor.traceEnds(.{ .event_dispatch = .{ .type = name } }, from);
    return dispatchEventPlainly(instance, event, trusted, did_throw, special, only_world, event_kept);
}

fn dispatchEventPlainly(instance: *runtime.Instance, event: *runtime.Instance, trusted: bool, did_throw: ?*bool, special: ?*const dom_module.event_path.Special, only_world: u32, event_kept: ActiveDispatch.EventKept) anyerror!bool {
    // DOM "fire an event" (a trusted dispatch: the user agent fires the
    // event) step 1: "Let recordingTimingAsTask be the result of calling
    // start recording task time if needed given target's relevant settings
    // object" (Long Animation Frames §3.2.1), and step 7: if it is true,
    // record task end time once the dispatch is done. An event fired outside
    // any task with a document is a pseudo-task of its own, every listener's
    // script in it (loaf-event-listener.html's "pseudo-task records all
    // listeners"); inside one, nothing past the lookup.
    const pseudo_task = if (trusted) dom_module.script_timing.startRecordingTaskTimeIfNeeded(instance.ctx) else null;
    defer if (pseudo_task != null) dom_module.script_timing.endPseudoTask(pseudo_task);

    // The event's dispatch state, taken once: every step below works on it.
    // An event with none never ran Event's constructing steps, so its
    // initialized flag is unset.
    const state = event_dispatch.of(event) orelse return error.InvalidStateError;

    // Step 1: If event's dispatch flag is set, or if its initialized flag is not
    //         set, then throw an "InvalidStateError" DOMException.
    //
    // The initialized-flag half is not optional: `document.createEvent("Event")`
    // hands back an event with the flag UNSET, and dispatching it must throw
    // until `initEvent` runs. Skipping the check made 8 subtests of
    // EventTarget-dispatchEvent.html report "did not throw".
    if (state.dispatch_flag or !state.initialized_flag)
        return if (state.dispatch_flag) runtime.exception_text.fail(error.InvalidStateError, "This event is being dispatched already.") else runtime.exception_text.fail(error.InvalidStateError, "This event is not initialized.");

    // Step 2: Initialize event's isTrusted attribute to false - or, for an
    // event the user agent fires, true.
    state.is_trusted = trusted;

    // Step 3: Return the result of dispatching event to this
    if (standsAlone(instance, state) and special == null) {
        const listeners = listenersOf(instance);
        // Nobody hears it: dispatch leaves the event its target, and nothing
        // that ran saw the rest. (An event the user agent fires may be timed.)
        if (!trusted and (listeners == null or listeners.?.len() == 0)) {
            state.target = instance;
            state.finishDispatch(event, false);
            return !state.canceled_flag;
        }
        if (listeners) |heard| return dispatchWithThrowFlag(instance, event, state, did_throw, null, only_world, event_kept, heard);
    }
    return dispatchWithThrowFlag(instance, event, state, did_throw, special, only_world, event_kept, null);
}

// ============================================================================
// DOM §2.9 - Dispatching events
// https://dom.spec.whatwg.org/#concept-event-dispatch
// ============================================================================

/// The two values the spec's `phase` argument to "invoke" can take.
const ListenerPhase = enum { capturing, bubbling };

/// DOM §2.9 - dispatch
/// https://dom.spec.whatwg.org/#concept-event-dispatch
///
/// `state` is `event`'s (`dom.event_dispatch.of`), BORROWED for the dispatch.
/// Returns false if the event's canceled flag is set, true otherwise.
///
/// Steps 4-6.11 - the path across shadow trees, activationTarget and
/// clearTargets - are dom.event_path's; the passes over the path and steps
/// 1 and 7-13 are here, beside the listener lists they read.
///
/// The event's path is this dispatch's: a local of this frame, as WebKit's
/// EventPath is a local of
/// EventDispatcher::dispatchEventWithoutDebuggerDeferral and Gecko's target
/// chain a local of EventDispatcher::Dispatch (dom.event_dispatch, "THE PATH
/// IS THE DISPATCH'S"). The event points at it from the build (steps 4-6.11) to
/// step 9, which every exit of `dispatchOnPath` runs; a nested dispatch -
/// another event's, or this one's again from its activation behaviour - has
/// a frame and a path of its own.
fn dispatchWithThrowFlag(target: *runtime.Instance, event: *runtime.Instance, state: *EventState, did_throw: ?*bool, special: ?*const dom_module.event_path.Special, only_world: u32, event_kept: ActiveDispatch.EventKept, alone: ?Listeners) !bool {
    // Runtime safety off for the declaration only: ReleaseSafe would fill
    // the path's inline items with 0xaa on every dispatch, and `init` writes
    // every field that is read before it is written (the approved form:
    // dom.mutation's `insert`).
    @setRuntimeSafety(false);
    var path: dom_module.event_dispatch.DispatchPath = undefined;
    path.init(runtime.allocatorOf(event));
    path.only_world = only_world;
    defer path.deinit();
    // The path's nodes keep their wrappers - and with them the listeners
    // still to be called - while the dispatch runs (refcount step 8), and a
    // `once` listener's callback stays while it is called.
    var active: ActiveDispatch = .{ .path = &path, .event_kept = event_kept };
    active.begin(target);
    defer active.end();
    // Whatever way the dispatch left, the event does not point at this
    // frame once it is gone.
    defer if (state.path == &path) state.clearPath();
    if (alone) |listeners| return dispatchAlone(&active, target, event, state, did_throw, listeners);
    return dispatchOnPath(&active, target, event, state, did_throw, special);
}

/// Whether the path of the event whose state is `state` is `target` alone, and
/// no other target is the event's. `target` is no node, whose parent is its
/// tree's, and no other target whose get the parent gives one - an IndexedDB
/// request or transaction: an application's own EventTarget, an AbortSignal, a
/// port, a request, the Window. And the event has no relatedTarget and no touch
/// targets, which are retargeted against it.
inline fn standsAlone(target: *runtime.Instance, state: *const EventState) bool {
    if (target.vtable.counted != null) return false;
    if (state.related_target != null or state.touch_target_list.toSlice().len != 0) return false;
    // No heir's object: what `new EventTarget()` makes, for a class of the page's too.
    return target.vtable == &interfaces.EventTarget.vtable or dom_module.indexeddb.getTheParent(target) == null;
}

/// DOM "dispatch" at a target that stands alone (`standsAlone`), whose event
/// listener list is `listeners`: `dispatchOnPath`'s steps for a path of one
/// item, which is at its target in both passes. There is nothing to retarget or
/// to activate, no element type's own step, and no node whose tree is a shadow
/// tree to clear the targets for: 700 of the 3,500 instructions of a listener's
/// call were those questions (lane evt657 round 14, GitHub #873). Blink has the
/// function apart too: EventTarget::DispatchEventInternal, which Node overrides
/// (core/dom/events/event_target.cc).
fn dispatchAlone(active: *ActiveDispatch, target: *runtime.Instance, event: *runtime.Instance, state: *EventState, did_throw: ?*bool, listeners: Listeners) !bool {
    // Step 1.
    state.dispatch_flag = true;
    // Steps 7-10 have to happen however we leave.
    errdefer state.endDispatch(event);
    const event_type_string = interfaces.Event.get_type(event) catch runtime.DOMString.initEmpty();
    const event_type = event_type_string.asSlice();
    const timing_entry = dom_module.event_timing.beginDispatch(event, state.is_trusted, event_type);
    defer dom_module.event_timing.endDispatch(timing_entry, event, target);
    const type_key = EventTypeKey.of(event_type);

    // Step 6.3: the one struct of event's path.
    state.path = active.path;
    const item = try active.path.addOne();
    item.* = .{
        .invocation_target = target,
        .related_target = null,
        .target = target,
        .has_shadow_adjusted_target = true,
        .invocation_target_in_shadow_tree = false,
        .root_of_closed_tree = false,
        .slot_in_closed_tree = false,
    };

    // Steps 6.13-6.14, with invoke's steps 1-4 and the phase the same in both.
    state.target = target;
    state.phase = event_dispatch.Phase.at_target;
    dom_module.event_listener_list.DispatchCounts.count(target, .list_reads);
    const both = listeners.current().callsOfBoth(type_key);
    inline for (.{ ListenerPhase.capturing, ListenerPhase.bubbling }) |phase| {
        // Invoke step 6.
        if (state.stop_propagation_flag) break;
        // Steps 8 to 10: the list as it is now. A listener of the capturing
        // pass may have changed it, or one of the type's legacy name (step 11).
        const capture = phase == .capturing;
        const calls = if (capture) both.capturing else if (both.capturing.first == null and (both.capturing.of_type or !state.is_trusted)) both.bubbling else again: {
            dom_module.event_listener_list.DispatchCounts.count(target, .list_reads);
            break :again listeners.current().calls(type_key, false);
        };
        if (calls.first) |first| {
            active.path.setCurrentTarget(target);
            innerInvoke(active, item, event, state, listeners, first.*, calls.cursor, capture, did_throw, type_key);
        }
        // Step 11.
        if (!calls.of_type and state.is_trusted) invokeAsLegacyType(active, item, event, state, listeners, capture, did_throw);
    }

    // Steps 7-11. An event with no other target clears none.
    state.finishDispatch(event, false);
    // Step 13.
    return !state.canceled_flag;
}

/// `dispatchWithThrowFlag` with the dispatch's roots, `active`, whose path is
/// empty on entry and the caller's to free.
fn dispatchOnPath(active: *ActiveDispatch, target: *runtime.Instance, event: *runtime.Instance, state: *EventState, did_throw: ?*bool, special: ?*const dom_module.event_path.Special) !bool {
    const dispatch_path = active.path;
    // Step 1: Set event's dispatch flag.
    state.dispatch_flag = true;

    // Steps 7-10 have to happen however we leave.
    errdefer state.endDispatch(event);

    // `get_type` hands back a borrowed slice into the event's own storage, and
    // `initEvent` returns early while the dispatch flag is set, so no callback
    // can invalidate it mid-dispatch.
    const event_type_string = interfaces.Event.get_type(event) catch runtime.DOMString.initEmpty();
    const event_type = event_type_string.asSlice();
    // Event Timing 3.1, right after step 1: compute interactionId and
    // initialize event timing (dom.event_timing); right before the dispatch
    // returns, whichever way, finalize event timing. An untrusted event -
    // every script's dispatchEvent - pays one branch.
    const timing_entry = dom_module.event_timing.beginDispatch(event, state.is_trusted, event_type);
    defer dom_module.event_timing.endDispatch(timing_entry, event, target);
    const bubbles = interfaces.Event.get_bubbles(event) catch false;
    // The type every listener is matched against, looked up once for the
    // whole dispatch (dom.event_listener_list.Key): the event's type cannot
    // change while it is dispatched, but for invoke step 11's rename.
    const type_key = EventTypeKey.of(event_type);
    // Not a DOM step: an element type's own step for this event type at its
    // place on the path, before its listeners (dom.local_event_steps,
    // Blink's HandleLocalEvents) - looked up once; with none for the type,
    // invoke runs none.
    const local_step = dom_module.local_event_steps.forType(type_key);

    // Steps 2-6.11. Step 5: targetOverride is target, or - legacy target
    // override flag set - `special`, the Window's associated
    // Document (dispatchTrustedLegacyTargetOverride). Step 6.4:
    // isActivationEvent - "event is a MouseEvent object and
    // event's type attribute is click"; the behaviours are the element
    // types' own (dom.activation).
    const is_activation_event = type_key.isOneOf(&.{"click"}) and event.stateAs(interfaces.MouseEvent.State) != null;
    const built = try dom_module.event_path.build(state, dispatch_path, target, .{
        .event_type = event_type,
        .composed = interfaces.Event.get_composed(event) catch false,
        .bubbles = bubbles,
        .activation_of = if (is_activation_event) &dom_module.activation.of else null,
        .special = special,
    });
    const activation_target = built.activation_target;
    // Dispatch holds activationTarget across steps 6.12-12: step 9 empties
    // the path, which held it, before step 12 runs its activation behaviour
    // (refcount step 5g; WebKit's EventDispatcher::dispatchEvent holds
    // `Ref protectedNode` and its legacy pre-activation input in a
    // `RefPtr` for the whole dispatch, Source/WebCore/dom/
    // EventDispatcher.cpp). SHADOW MODE: counted only.
    var activation_hold: dom_module.node_holds.RefHold = .{};
    defer activation_hold.release();
    if (activation_target) |at| activation_hold.set(at.target);

    // The path does not change while it runs: nothing appends to it until
    // step 9 empties it, and a listener can neither redispatch this event
    // (step 1 of dispatchEvent) nor reinitialize it (initEvent's step 1).
    const path = dispatch_path.constItems();

    // Not a DOM step: the items whose visit does nothing are passed by (lane
    // evt657 round 12, GitHub #657). An item whose target has no event
    // listener list (`hasNoList`) has nothing to run in either pass, and what
    // invoke's steps 1 to 5 set there only a listener reads: the next visit
    // sets it again, and after the passes the event is left with the last
    // one's. Most of a path is such targets, and a visit took 150
    // instructions. A target is asked at its turn, so a listener that an
    // earlier item's callback added is heard. Every item is visited while an
    // element type has a step of its own for the event, and for a TouchEvent,
    // whose touch target list each visit sets - and for a target that is no
    // node, whose path is itself: asking it first would be one more question.
    //
    // The three browsers do the same: Blink's Node::HandleLocalEvents
    // (core/dom/node.cc) and WebKit's EventContext::handleLocalEvents
    // (Source/WebCore/dom/EventContext.cpp) return for a node with no event
    // target data, once the event's targets are set. Gecko notes at each
    // item, as it builds the chain, whether its target may have a listener
    // manager, and asks one that had none again only when some manager was
    // made since, which a count of them all says (ELMCreationDetector,
    // dom/events/EventDispatcher.cpp); a node here answers from two words of
    // its own, as fast as a note would.
    const visits_all = local_step != null or dispatch_path.touch_count != 0 or (path.len != 0 and path[0].invocation_node == null);

    // Whether anything of this dispatch can let a node of the path go: only
    // then does the path hold them (refcount step 5g), until step 9 empties
    // it. The capturing pass begins at the last item with a list, whatever
    // step 6.12 does: it runs no script.
    // (The passes read the items by index below the path's length, as every
    // index here is by how it is made: no length is asked at each.)
    const items = path.ptr;
    var i = if (visits_all) path.len else endOfHeard(items, path.len);
    const heard = i != 0;
    if (heard or activation_target != null) dispatch_path.hold();

    // Step 6.12: legacy-pre-activation behaviour.
    if (activation_target) |at| {
        if (at.behavior.legacy_pre_activation) |pre| pre(at.target);
    }

    // Step 6.13: for each item of event's path, IN REVERSE ORDER, invoke with
    // "capturing".
    while (i > 0) {
        i -= 1;
        const item = &items[i];
        // Steps 6.13.1-6.13.2.
        state.phase = if (item.has_shadow_adjusted_target)
            event_dispatch.Phase.at_target
        else
            event_dispatch.Phase.capturing;
        // Step 6.13.3.
        invoke(active, item, event, state, .capturing, did_throw, type_key, local_step);
        if (!visits_all) i = endOfHeard(items, i);
    }

    // Step 6.14: for each item of event's path, in order, invoke with
    // "bubbling" - for an event that does not bubble (step 6.14.2.1) those
    // with a shadow-adjusted target alone, so none past the last of them.
    const visited = path[0..if (bubbles) path.len else @min(path.len, built.last_target_index + 1)];
    if (heard) for (visited) |*item| {
        if (item.has_shadow_adjusted_target) {
            // Step 6.14.1 - a target is AT_TARGET in both passes, which is
            // how its capturing listeners run before its bubbling ones.
            if (!visits_all and hasNoList(item)) continue;
            state.phase = event_dispatch.Phase.at_target;
        } else {
            // Step 6.14.2.1
            if (!bubbles) continue;
            if (!visits_all and hasNoList(item)) continue;
            // Step 6.14.2.2
            state.phase = event_dispatch.Phase.bubbling;
        }
        // Step 6.14.3
        invoke(active, item, event, state, .bubbling, did_throw, type_key, local_step);
    };
    // Invoke's steps 1 to 4 at the last item the passes come to: what the
    // event ends with, whether that item was visited or passed by.
    if (visited.len != 0) {
        const last = &visited[visited.len - 1];
        state.target = last.target;
        state.related_target = last.related_target;
    }

    // (Before the path is emptied: who is farther out than activationTarget, and may have something to do with the click in step 12.)
    var way: dom_module.activation.Way = .{};
    defer way.release();
    if (activation_target) |at| if (!state.canceled_flag) {
        var is_behind = false;
        for (visited) |*item| {
            if (is_behind and (bubbles or item.has_shadow_adjusted_target)) way.add(item.invocation_target);
            is_behind = is_behind or item.invocation_target == at.target;
        }
    };

    // Steps 7-11: eventPhase NONE, currentTarget null, the path empty, the
    // flags unset and - when clearTargets - the target, relatedTarget and
    // touch target list cleared; then the values the event keeps are kept.
    state.finishDispatch(event, built.clear_targets);

    // Step 12: "If activationTarget is non-null: if event's canceled flag is
    // unset, then run activationTarget's activation behavior with event;
    // otherwise, if activationTarget has legacy-canceled-activation behavior,
    // run it."
    // defaultPrevented is the canceled flag ("return true if this's canceled
    // flag is set").
    // Deviation (docs/deviations.md): not activationTarget alone, but each element outward until one has done something (dom.activation.Way).
    if (activation_target) |at| {
        if (!state.canceled_flag) {
            if (!at.behavior.run(at.target, event, target)) way.run(event, target);
        } else if (at.behavior.legacy_canceled_activation) |canceled| canceled(at.target);
    }

    // Step 13: return false if event's canceled flag is set; otherwise true.
    return !state.canceled_flag;
}

/// How many of the first `end` items of a path are left when the last ones,
/// whose targets have no event listener list, are taken off: the capturing
/// pass goes on at the last of them. The path has `end` items or more.
inline fn endOfHeard(items: [*]const dom_module.event_dispatch.PathItem, end: usize) usize {
    var i = end;
    while (i > 0 and hasNoList(&items[i - 1])) i -= 1;
    return i;
}

/// Whether `item`'s invocation target has no event listener list now, so that
/// a visit would find nothing to call: for a node two loads and two compares.
/// A list whose last listener was removed is still one, and is visited.
inline fn hasNoList(item: *const dom_module.event_dispatch.PathItem) bool {
    const node = item.invocation_node orelse {
        const listeners = listenersOf(item.invocation_target) orelse return true;
        return listeners.len() == 0;
    };
    // A node torn down since the path was built has none (`Listeners.current`).
    return !node.stands() or !node.hasEventListenerBlock();
}

/// DOM §2.9 - invoke
/// https://dom.spec.whatwg.org/#concept-event-listener-invoke
///
/// `item` is BORROWED from the event's path, `active.path`, which outlives the
/// call.
/// `event_type` is the event's type, looked up once per dispatch, and
/// `local_step` the element types' own step for it (dom.local_event_steps),
/// if any.
fn invoke(active: *ActiveDispatch, item: *const dom_module.event_dispatch.PathItem, event: *runtime.Instance, state: *EventState, phase: ListenerPhase, did_throw: ?*bool, event_type: EventTypeKey, local_step: ?dom_module.local_event_steps.Run) void {
    // Steps 1-3: event's target is the shadow-adjusted target of the last
    // item at or before this one whose shadow-adjusted target is non-null -
    // recorded on the item when the path was built. Written raw: the path
    // holds it, and the end of dispatch keeps the one the event ends with.
    state.target = item.target;

    // Step 4: "Set event's relatedTarget to pathItem's relatedTarget."
    state.related_target = item.related_target;

    // Step 5: "Set event's touch target list to pathItem's touch target
    // list." Both are empty for every event but a TouchEvent's.
    const touch_targets = active.path.touchTargetsOf(item);
    if (touch_targets.len > 0 or state.touch_target_list.toSlice().len > 0) {
        state.touch_target_list.assign(runtime.allocatorOf(event), touch_targets) catch {};
    }

    // Step 6: stopPropagation() ends the walk here, but the caller still has to
    // run steps 7-10, so this returns rather than unwinding.
    if (state.stop_propagation_flag) return;

    // Not a DOM step: the invocation target's own step for this event, before
    // its listeners (dom.local_event_steps; Blink's
    // NodeEventContext::HandleLocalEvents, which EventDispatcher runs per
    // node in both passes). A stop sets the stop propagation flag - as the
    // step's stopPropagation() does in Blink - and runs none of this item's
    // listeners.
    if (local_step) |step| {
        if (step(item.invocation_target, item.target, state.phase) == .stop) {
            state.stop_propagation_flag = true;
            return;
        }
    }

    // Not a DOM step: a target with no listener - visited for its local step
    // or a touch event, else `dispatchOnPath` passed it by - runs nothing at
    // this item, and neither does one whose listeners this event does not
    // call in this pass - of another type, or of the other pass (lane evt657
    // round 3, GitHub #657). Inner invoke would call nothing; the currentTarget step 7
    // sets is read only by script this item runs - the next item's step 7
    // sets it again before any of its listeners, and the end of dispatch
    // clears it. So the visit ends here, after steps 1-6 and the local step,
    // which the event keeps and runs. The list is read at the visit, as step
    // 8 reads it: a listener an earlier item's callback added here runs. The
    // browsers return the same way, per target at its visit: Blink's
    // Node::HandleLocalEvents (core/dom/node.cc) and WebKit's
    // EventContext::handleLocalEvents (Source/WebCore/dom/EventContext.cpp)
    // for a node with no event target data, Gecko's
    // EventTargetChainItem::HandleEvent for a target with no listener
    // manager (dom/events/EventDispatcher.cpp).
    const target = item.invocation_target;
    const listeners = listenersOf(target) orelse {
        dom_module.event_listener_list.DispatchCounts.count(target, .listless_visits);
        return;
    };
    const list = listeners.current();
    dom_module.event_listener_list.DispatchCounts.count(target, .list_reads);
    if (list.len() == 0) {
        dom_module.event_listener_list.DispatchCounts.count(target, .listless_visits);
        return;
    }
    if (comptime builtin.mode == .debug) countTypesCompared(target, list, event_type);

    // Step 8: "Let listeners be a clone of event's currentTarget attribute
    // value's event listener list" - which copies nothing (`List.clone`) -
    // with inner invoke's steps 1 to 2.4 for it: which of its listeners this
    // pass calls, and whether any is of the event's type (`List.calls`).
    //
    // Event handler IDL attributes (onclick, onload, ...) run from inside
    // here too: HTML specifies them as ordinary event listeners in the same
    // list, and "activate an event handler" puts one there, so a handler runs
    // in registration order among the addEventListener listeners - and, being
    // non-capturing, only in the bubbling pass.
    const capture = phase == .capturing;
    const calls = list.calls(event_type, capture);
    if (calls.first) |first| {
        // Step 7: the currentTarget attribute's value is the dispatch's to
        // keep (null outside dispatch), with its slab generation.
        active.path.setCurrentTarget(target);
        // Steps 9-10.
        innerInvoke(active, item, event, state, listeners, first.*, calls.cursor, capture, did_throw, event_type);
    }

    // Step 11: "If found is false and event's isTrusted attribute is true:"
    if (!calls.of_type and state.is_trusted) invokeAsLegacyType(active, item, event, state, listeners, capture, did_throw);
}

/// Invoke step 11, for a trusted event that found no listener of its type in
/// this pass: the listeners registered under the legacy name of the type, if it
/// has one. `listeners` is the list of `item`'s target, which no listener
/// has run since step 8 cloned.
fn invokeAsLegacyType(active: *ActiveDispatch, item: *const dom_module.event_dispatch.PathItem, event: *runtime.Instance, state: *EventState, listeners: Listeners, capture: bool, did_throw: ?*bool) void {
    const type_string = interfaces.Event.get_type(event) catch return;
    // Step 11.2: rename a legacy-mapped type, "and return otherwise".
    const legacy = dom_module.event_dispatch.legacyEventType(type_string.asSlice()) orelse return;
    // Step 11.3's inner invoke, over the list step 8 cloned: found was false,
    // so no listener ran and it is still that one.
    const legacy_key: EventTypeKey = .of(legacy);
    const legacy_calls = listeners.current().calls(legacy_key, capture);
    const legacy_first = legacy_calls.first orelse return;
    // Step 11.1: "Let originalEventType be event's type attribute value" -
    // the value the event held, handed back by the rename.
    const original_event_type = dom_module.event_dispatch.swapType(event, runtime.DOMString.initInterned(legacy)) orelse return;
    active.path.setCurrentTarget(item.invocation_target);
    innerInvoke(active, item, event, state, listeners, legacy_first.*, legacy_calls.cursor, capture, did_throw, legacy_key);
    // Step 11.4: "Set event's type attribute value to originalEventType."
    _ = dom_module.event_dispatch.swapType(event, original_event_type);
}

/// Debug counting (DispatchCounts.types_compared): the listeners of `list`
/// whose type is held against `key`'s, for having its tag.
fn countTypesCompared(target: *runtime.Instance, list: ListenerList, key: EventTypeKey) void {
    for (list.view()) |listener| {
        if (listener.bits.tag == key.tag) dom_module.event_listener_list.DispatchCounts.count(target, .types_compared);
    }
}

/// DOM §2.9 - inner invoke
/// https://dom.spec.whatwg.org/#concept-event-listener-inner-invoke
///
/// For the listeners the event calls in this pass, of which `first` is the
/// first and `place` the walk's place at it (`List.calls`): its steps 1 to
/// 2.4 are done, and what it returns, `found`, is `Calls.of_type`. `listeners`
/// is the list of `item`'s invocation target, the event's currentTarget;
/// `event_type` is the event's type attribute value now, and `capture` whether
/// this is the capturing pass.
fn innerInvoke(active: *ActiveDispatch, item: *const dom_module.event_dispatch.PathItem, event: *runtime.Instance, state: *EventState, listeners: Listeners, first: Listener, place: listener_list.Cursor, capture: bool, did_throw: ?*bool, event_type: EventTypeKey) void {
    const current_target = item.invocation_target;
    // The dispatch is about to run its first listener: before that no script
    // ran, and nothing made the event a wrapper, since script asked for it.
    if (active.event_kept == .unasked) active.event_kept = if (callerKeepsEvent(current_target, event)) .yes else .no;
    // An event that the browser made: the engine keeps it for the algorithm
    // that did, or for this dispatch alone, from its first listener on. Said
    // once, every listener's call is the short one, as for an event script
    // passed.
    switch (active.event_kept) {
        .no, .forgotten => active.keepEvent(event),
        .unasked, .yes, .in_frame, .in_frame_with_target => {},
    }
    // Step 8 of "invoke": "Let listeners be a clone of event's currentTarget
    // attribute value's event listener list." The clone copies nothing: it
    // is the listeners in the list now, walked by id, and every step below
    // reads the list as it is when it reaches them (dom.event_listener_list
    // `List.clone`: Gecko's end-limited walk of the live array, where Blink,
    // WebKit and Servo copy a vector of references per dispatch). A listener
    // the callbacks append is never reached; one they remove has left the
    // list and is never reached either; the list may move while they run, so
    // nothing here holds a pointer into it.
    var cursor = place;
    // Out of the list from here on: the list can change.
    var listener = first;

    // A host's performance monitor (dom.performance_monitor: handler and
    // blockedEvent violations): one load and a branch while none listens,
    // and no clock read then (Blink's PerformanceMonitor::enabled_). Read
    // once for the walk: it is the Browser's, alive as long as its realms,
    // and a host that subscribes or lets go while a listener runs is served
    // from the next inner invoke.
    const monitor = dom_module.performance_monitor.active(current_target.ctx);
    const blocked_delay: ?i64 = if (monitor) |m| blockedEventDelay(m, event, current_target) else null;

    // Step 2: "For each listener of listeners, whose removed is false:" -
    // steps 2.1 to 2.4 chose the ones this pass calls. At the target both
    // passes run, which is why [capture, bubble, capture] fires 1, 3, 2.
    while (true) {
        // Step 2.5: "If listener's once is true, then remove an event listener
        // given event's currentTarget attribute value and listener" - BEFORE
        // invoking it, so a re-entrant dispatch cannot reach it. Its callback
        // is then this call's to release, after the call, and the dispatch's
        // to name to the collector until then: out of the list nothing else
        // does.
        var expired: ?Listener = null;
        if (listener.bits.once) {
            if (listener.bits.traced) active.once_callback = .{ .handle = listener.object };
            expired = detachListener(listeners, current_target, listener.bits.id);
        }
        defer if (expired) |gone| {
            active.once_callback = .{};
            releaseObject(gone.object, gone.bits.traced);
        };

        // Step 2.11 (passive): set event's in passive listener flag.
        if (listener.bits.passive) state.in_passive_listener_flag = true;

        // Step 2.13 - an exception is reported, never propagated. An event
        // handler's listener runs the event handler processing algorithm.
        // Steps 2.9-2.10 and 2.15 (the listener global's current event) are
        // the callers', around the call. A listener's callback is the
        // list's - borrowed until callListener takes a hold of its own, before
        // any script runs - or, for a once listener, this call's.
        const started: ?i64 = if (monitor) |m| m.willCallback(false) else null;
        switch (listener.bits.kind) {
            .listener => {
                // A once listener has left the list: nothing to record there.
                if (expired) |gone| {
                    callListener(.listener, active, item, gone, null, listeners, event, did_throw);
                } else callListener(.listener, active, item, listener, cursor, listeners, event, did_throw);
            },
            .handler => callHandler(active, item, listener, cursor, listeners, event, did_throw),
        }
        if (monitor) |m| {
            m.heard += 1;
            reportListenerViolations(m, event, current_target, listener.bits.id, listener.bits.passive, started, blocked_delay);
        }

        // Step 2.14
        if (listener.bits.passive) state.in_passive_listener_flag = false;

        // Step 2.16
        if (state.stop_immediate_propagation_flag) return;

        // That was the last listener this pass calls: the list is not asked.
        if (cursor.atEnd()) return;
        // The callback ran: the list may have moved, grown or gone. (A node's
        // is a slot of its rare block, which may have moved too: `Listeners`.)
        dom_module.event_listener_list.DispatchCounts.count(current_target, .list_reads);
        listener = (listeners.current().nextCalled(&cursor, event_type, capture) orelse return).*;
    }
}

/// blockedEvent's delay for this dispatch: how long ago a cancelable
/// scroll-blocking event was made, when that is past the subscribed
/// threshold (Blink's BlockedEventsWarningThreshold and FireEventListeners'
/// `now - event.PlatformTimeStamp() > threshold`); else null.
fn blockedEventDelay(monitor: *dom_module.performance_monitor.Monitor, event: *runtime.Instance, target: *runtime.Instance) ?i64 {
    const limit = monitor.threshold(.blocked_event) orelse return null;
    if (!(interfaces.Event.get_cancelable(event) catch false)) return null;
    var event_type = interfaces.Event.get_type(event) catch return null;
    defer event_type.deinit(event.ctx.allocator);
    if (!dom_module.performance_monitor.isScrollBlocking(event_type.asSlice())) return null;
    const now_ms = dom_module.performance_timeline.now(target.ctx) orelse return null;
    const made_ms = interfaces.Event.get_timeStamp(event) catch return null;
    const delay: i64 = @intFromFloat((now_ms - made_ms) * std.time.ns_per_ms);
    return if (delay > limit) delay else null;
}

/// After a listener ran, with a performance monitor listening: the handler
/// violation when it took the threshold (PerformanceMonitor::Did), and the
/// blockedEvent one for a non-passive listener that did not cancel
/// (FireEventListeners' ReportBlockedEvent).
fn reportListenerViolations(monitor: *dom_module.performance_monitor.Monitor, event: *runtime.Instance, target: *runtime.Instance, listener_id: u64, passive: bool, started: ?i64, blocked_delay: ?i64) void {
    const took = monitor.didCallback(false, started);
    const blocked = if (blocked_delay) |delay| (if (!passive and !(interfaces.Event.get_defaultPrevented(event) catch true)) delay else null) else null;
    if (took == null and blocked == null) return;
    var event_type = interfaces.Event.get_type(event) catch return;
    defer event_type.deinit(event.ctx.allocator);
    if (took) |duration| monitor.reportHandler(target.ctx, event_type.asSlice(), false, duration);
    if (blocked) |delay| monitor.reportBlockedEvent(target.ctx, event_type.asSlice(), listener_id, delay);
}

/// DOM §2.7 "remove an event listener", for inner invoke's step 2.5: the
/// listener whose id is `id`, if it is still in the list.
///
/// Returns the callback WITHOUT releasing it - the caller owns it until the
/// callback has finished running. `target` is the list's: its owner hears
/// of the removal, before the callback runs (WebKit's
/// innerInvokeEventListeners removes a once listener through
/// removeEventListener, which calls eventListenersDidChange).
fn detachListener(listeners: Listeners, target: *runtime.Instance, id: ListenerId) ?Listener {
    const index = listeners.indexOfId(id) orelse return null;
    // "Set listener's removed to true and remove listener from eventTarget's
    // event listener list."
    const removed = listeners.removeAt(index);
    // Its abort steps leave its signal with it (`forgetAbortSteps`).
    if (removed.bits.abort_steps) forgetAbortSteps(registryOf(target), removed.bits.id);
    removed.type.deinit(runtime.allocatorOf(target));
    listenersChanged(listeners, target);
    // Its hold is the caller's from here (`releaseObject` after the call).
    return removed;
}

/// Inner invoke step 2.11 - "call a user object's operation" with the listener's
/// callback, "handleEvent", « event », and event's currentTarget.
///
/// `listener`'s callback is BORROWED: the record's, or the detached once
/// listener's. The callback can remove its listener and so release the
/// record's hold - which the call needs no copy of: the engine reads a
/// callback lent for a call before any script runs and never after
/// (engine.callUserObjectOperationAs; lane evt657, GitHub #665: the copy was
/// an entry into the realm and a Global made and dropped on every listener
/// call). Only what reads it after the call holds a value of its own: Long
/// Animation Frames' entry point, whose attribution is taken at its end.
///
/// `item` is the path item being invoked, whose target's list `listeners` is.
/// `place` is where the walk of it read `listener`, with nothing run since;
/// null for a listener that is in no list any more (`listenerRealm`), or that
/// the walk did not read.
///
/// An event handler's listener has the event handler processing algorithm for
/// its callback (`processEventHandler`), whose first step, the current value of
/// the event handler, is `callHandler`'s. Everything around the call is the
/// same for both. The listener's listenerGlobal is the handler function's
/// realm's global, not the target's: golden rule 2 - Chrome and Safari pass
/// dom/events/event-global-is-still-set-when-reporting-exception-onerror.html
/// (window.onerror set to another frame's function sets THAT frame's
/// window.event), Firefox fails it as Crane did.
///
/// A function for each `kind`, `listener`'s: the call into script is in line in
/// the source down to V8 (GitHub #650), and one function for both would carry
/// the variables of both calls in its frame at each level of events that a page
/// nests (GitHub #911).
noinline fn callListener(comptime kind: listener_list.Kind, active: *const ActiveDispatch, item: *const dom_module.event_dispatch.PathItem, listener: Listener, place: ?listener_list.Cursor, listeners: Listeners, event: *runtime.Instance, did_throw: ?*bool) void {
    const current_target = item.invocation_target;
    const realm = current_target.ctx;
    // The callback's object, read once: undefined when the collector took it
    // (`valueOf`), whose realm nothing names.
    const object = valueOf(listener.object, listener.bits.traced);
    const found_realm = listenerRealm(listener, object, place, listeners);
    // The node behind currentTarget, which the walk's list is a slot of.
    const node = listeners.standingNode();

    // Steps 2.9-2.10: the global of the listener callback's associated realm
    // has the event as its current event for the duration of the call
    // (`window.event`) - unless invocationTargetInShadowTree, when it keeps
    // the one it has - and step 2.15 restores whatever it was before.
    const listener_realm = found_realm.realm orelse listener.context orelse realm;

    // The event handler processing algorithm step 2: "If callback is null,
    // then return." A non-callable object - [LegacyTreatNonObjectAsNull]
    // keeps one - is invoked as nothing (WebIDL "invoke a callback function"
    // step 4).
    if (comptime kind == .handler) if (!found_realm.script_function and !engine.isCallable(realm, object)) return;

    // An error report reaches the listeners of its throwing script's world
    // only (`skippedForWorld`); every other dispatch is for `any_world`.
    const only_world = active.path.only_world;
    if (only_world != dom_module.event_dispatch.DispatchPath.any_world) {
        if (skippedForWorld(only_world, listener_realm)) return;
    }

    // Steps 2.6-2.8: "If targetGlobal or listenerGlobal is a Window object
    // whose associated Document is not fully active, then continue."
    // (whatwg/dom#1084; Chrome and Safari pass
    // dom/events/event-listener-not-fully-active-navigated.html 3/3.) Lane
    // events1 wrote these steps and took them back out (b38b85cb01c) for two
    // defects elsewhere, both fixed with them: an IndexedDB request is made
    // in its receiver's realm (IDBTransaction enqueueRequest), and a frame's
    // navigation API events fire while its document is still fully active
    // (destroy a child navigable step 4 runs before step 5 destroys it).
    const listener_global = realmGlobal(listener_realm);
    if (!listener_global.runs or !targetGlobalRuns(targetGlobalDocument(current_target, node), listener_realm)) return;
    const listener_window = listener_global.window;

    // The Window keeps its current event (dom.window_globals; DOM 2.3 "Each
    // Window object has an associated current event"), looked up on each
    // swap: a listener can end the window it runs in.
    const current_event_window = if (item.invocation_target_in_shadow_tree) null else listener_window;
    const previous_event = if (current_event_window) |w| dom_module.window_globals.swapCurrentEvent(w, event) else null;
    defer if (current_event_window) |w| {
        _ = dom_module.window_globals.swapCurrentEvent(w, previous_event);
    };

    // Step 2.12: "If listenerGlobal is a Window object, then record timing
    // info for event listener given event and listener" (Long Animation
    // Frames; its settings object is the listener callback's realm's).
    const timing = if (listener_window != null) dom_module.script_timing.recordTimingInfoForEventListener(listener_realm, event, current_target, object) else null;
    // An entry point it opened reads the callback when its attribution is
    // taken - at the checkpoint the call ends with, or at `leave` - after
    // the listener may have let go of its list's hold: it reads a hold of
    // its own, released after `leave` (defers run last first).
    var timing_hold: ?engine.Owned = null;
    defer if (timing_hold) |hold| hold.release();
    if (timing != null) {
        timing_hold = engine.retainValue(realm, object) catch null;
        dom_module.script_timing.holdEventListenerCallback(timing, if (timing_hold) |hold| hold.value else runtime.JSValue.jsUndefined);
    }
    defer dom_module.script_timing.leave(timing);

    // The realm found above, for the call to confirm rather than find
    // again (engine.CallbackInterface.realm; lane evt657 round 3, [ruling
    // evt657-10]) - only a function realm the engine named, never the
    // fallback. Step 2.12 ran for it when listenerGlobal is a Window, so
    // the call's user callback entry point, nested in it, is left out.
    const timing_recorded = found_realm.realm != null and listener_window != null;
    // The dispatch keeps its path's nodes with their wrappers through
    // every collection (dom.event_dispatch.ActiveDispatch), and a
    // Window's wrapper is its realm's global object: nothing more to keep
    // for the walk. Any other target of script's own dispatch is that call's
    // receiver, which the engine keeps in the calling frame as it keeps the
    // event (`callerKeepsEvent`): the path's first item, not the transaction
    // and the database behind an IndexedDB request. Those, and the target of
    // an event the browser made, are kept as that event is.
    const arguments_rooted = active.event_kept != .no;
    const this_rooted = node != null or windowOfRealm(realm) == current_target or
        ((active.event_kept == .yes or active.event_kept == .in_frame_with_target) and item == &active.path.constItems()[0]) or
        (arguments_rooted and engine.keepInNativeFrame(current_target));
    if (comptime kind == .handler) return processEventHandler(current_target, event, &.{
        .function = .{ .value = object },
        .context = listener.context,
        .realm = found_realm.realm,
        .timing_recorded = timing_recorded,
        .script_function = found_realm.script_function,
        .this_rooted = this_rooted,
        .arguments_rooted = arguments_rooted,
        // Step 5 of the event handler processing algorithm.
        .return_boolean = true,
    }, did_throw);
    const callback: engine.CallbackInterface = .{
        .object = .{ .value = object },
        .context = listener.context,
        .realm = found_realm.realm,
        .timing_recorded = timing_recorded,
        .script_function = found_realm.script_function,
        .script_object = found_realm.script_object,
        .this_rooted = this_rooted,
        .arguments_rooted = arguments_rooted,
    };

    // Step 2.11: call a user object's operation with the listener's callback,
    // "handleEvent", « event », and event's currentTarget attribute value -
    // a function listener is called with `this` bound to it
    // (EventTarget-this-of-listener.html). "If this throws an exception
    // exception: report exception for listener's callback's corresponding
    // JavaScript object's associated realm's global object."
    // EventListener's generated invoker: `undefined handleEvent(Event event)`.
    var reporter = DispatchReporter{ .realm = realm, .did_throw = did_throw };
    const returned = interfaces.EventListener.invoke_handleEvent(realm, &callback, .{ .value = .{ .instance = current_target } }, event, reporter.behavior(), realm.allocator) catch |err| {
        log.debug("listener call failed: {}", .{err});
        return;
    };
    switch (returned) {
        .throw => |thrown| {
            if (did_throw) |flag| flag.* = true;
            thrown.release();
        },
        .normal => |value| value.release(realm.allocator),
    }
}

/// Whether a listener whose callback is of `listener_realm` is skipped
/// because the dispatch is an error report of another isolated world
/// (engine section 4.2a; dom.event_dispatch.DispatchPath.only_world):
/// Blink's ErrorEvent keeps the world of the script that threw, and
/// JSBasedEventListener::Invoke returns for a listener of another world
/// (ErrorEvent::CanBeDispatchedInWorld; third_party/blink/renderer/core/
/// events/error_event.h, bindings/core/v8/js_based_event_listener.cc; BSD-3 -
/// reproduced, not copied) - after a once listener was removed, as there.
/// The fast path is the callers': every dispatch but an error report's has
/// `any_world` - one predictable branch at each call, no lookup, the
/// listener's realm not even computed - and engine.worldOf answers the main
/// world with no lookup for a Browser that made no isolated world.
fn skippedForWorld(only_world: u32, listener_realm: runtime.Context) bool {
    return engine.worldOf(listener_realm) != only_world;
}

/// The listener of an event handler - or the platform's own, which has the place
/// of one (dom.event_listener_list.Native) - reached by inner invoke: the event handler
/// processing algorithm (HTML §8.1.8.1) step 1, "Let callback be the result of
/// getting the current value of the event handler given eventTarget and name",
/// and `callListener` with it. The value is the listener's own
/// (`storeEventHandler`), read as the walk read it - unless it is still a
/// content attribute's source, which is compiled here.
fn callHandler(active: *const ActiveDispatch, item: *const dom_module.event_dispatch.PathItem, listener: Listener, place: listener_list.Cursor, listeners: Listeners, event: *runtime.Instance, did_throw: ?*bool) void {
    switch (listener.bits.value) {
        .none => {},
        .native => {
            const native: *const listener_list.Native = @ptrCast(@alignCast(listener.object.?));
            native.heard(native, event);
        },
        .compiled => callListener(.handler, active, item, listener, place, listeners, event, did_throw),
        .raw => {
            const target = item.invocation_target;
            const event_type = interfaces.Event.get_type(event) catch return;
            // Whether event handlers are per world here (`HandlerWorld`): one
            // load for a Browser with no isolated world. A world made while a
            // listener runs (an automation call served at a debugger pause)
            // changes nothing for this walk: its handlers are appended, so
            // the clone holds none of them, and the page's handler is the
            // first of its name with or without the worlds told apart.
            const world: HandlerWorld = if (worldsActive(target)) handlerListenerWorld(listener) else null;
            // Compiling can report an error, which runs script: the list may
            // have moved, and the listener with it.
            const compiled = currentHandler(target, event_type.asSlice(), world) orelse return;
            callListener(.handler, active, item, compiled, null, listeners, event, did_throw);
        },
    }
}

/// The event handler processing algorithm (HTML §8.1.8.1) from its step 3 on,
/// for `instance`'s event handler for `event`'s type, whose value is
/// `callback` - what inner invoke step 2.11 calls for the event handler's
/// listener, everything of steps 2.6 to 2.12 done (`callListener`). `callback`
/// is BORROWED for the call, which reads it before any script runs and never
/// after.
///
/// The two kinds of handler that are called with something else, or give
/// something else back, have functions of their own: each holds a copy of the
/// call into script, and in line here they made the frame of every handler three
/// times as large (GitHub #911).
fn processEventHandler(instance: *runtime.Instance, event: *runtime.Instance, callback: *const engine.CallbackFunction, did_throw: ?*bool) void {
    const realm = instance.ctx;
    const event_type_str = interfaces.Event.get_type(event) catch return;

    // Step 3: special error event handling - an ErrorEvent named "error" whose
    // currentTarget is a global (WindowOrWorkerGlobalScope). Brand checks go
    // through the vtable ancestry, never through a registry keyed on a
    // recyclable address.
    if (std.mem.eql(u8, event_type_str.asSlice(), "error") and
        event.stateAs(interfaces.ErrorEvent.State) != null and
        (instance.stateAs(interfaces.Window.State) != null or
            instance.stateAs(interfaces.WorkerGlobalScope.State) != null)) return processErrorHandler(instance, event, callback, did_throw);
    // Step 4's other callback type.
    if (std.mem.eql(u8, event_type_str.asSlice(), "beforeunload")) return processBeforeUnloadHandler(instance, event, callback, did_throw);

    // Step 4: invoke callback with the event, with callback this value set to
    // event's currentTarget: EventHandlerNonNull's generated invoker, whose
    // return type is `any`.
    // "If an exception gets thrown by the callback, it will be rethrown,
    // ending these steps. The exception will propagate to the DOM event
    // dispatch logic, which will then report it" - for the global of the
    // callback's associated realm (DOM inner invoke step 2.11): reported
    // here (`DispatchReporter`), and the completion is then normal undefined,
    // which step 5 ignores.
    var reporter = DispatchReporter{ .realm = realm, .did_throw = did_throw };
    const allocator = event.ctx.allocator;
    const returned = callbacks.call.EventHandlerNonNull.invoke(realm, callback, .{ .value = .{ .instance = instance } }, .{ .event = event }, reporter.behavior(), allocator) catch |err| {
        log.debug("event handler not invoked: {}", .{err});
        return;
    };
    // Step 5: an exact false cancels.
    cancelIfReturned(false, realm, event, returned, did_throw, allocator);
}

/// `processEventHandler`'s steps 4 and 5 for special error event handling: the
/// callback is OnErrorEventHandlerNonNull, called with the event's message,
/// filename, lineno, colno and error, and an exact true cancels.
noinline fn processErrorHandler(instance: *runtime.Instance, event: *runtime.Instance, callback: *const engine.CallbackFunction, did_throw: ?*bool) void {
    const realm = instance.ctx;
    const allocator = event.ctx.allocator;
    var error_arguments = ErrorEventArguments.of(event) catch return;
    defer error_arguments.deinit(allocator);
    var reporter = DispatchReporter{ .realm = realm, .did_throw = did_throw };
    const returned = callbacks.call.OnErrorEventHandlerNonNull.invoke(realm, callback, .{ .value = .{ .instance = instance } }, error_arguments.args(), reporter.behavior(), allocator) catch |err| {
        log.debug("event handler not invoked: {}", .{err});
        return;
    };
    cancelIfReturned(true, realm, event, returned, did_throw, allocator);
}

/// `processEventHandler`'s steps 4 and 5 for a "beforeunload" event: the
/// callback is OnBeforeUnloadEventHandlerNonNull, whose return type is
/// DOMString?, even for an ordinary Event. WebIDL invoke converts before cleanup
/// of either callback scope; a throwing toString is reported by DOM here.
noinline fn processBeforeUnloadHandler(instance: *runtime.Instance, event: *runtime.Instance, callback: *const engine.CallbackFunction, did_throw: ?*bool) void {
    const realm = instance.ctx;
    const allocator = event.ctx.allocator;
    var reporter = DispatchReporter{ .realm = realm, .did_throw = did_throw };
    const completion = callbacks.call.OnBeforeUnloadEventHandlerNonNull.invoke(realm, callback, .{ .value = .{ .instance = instance } }, .{ .event = event }, reporter.behavior(), allocator) catch |err| {
        log.debug("event handler not invoked: {}", .{err});
        return;
    };
    const held = switch (completion) {
        .normal => |normal| normal,
        .throw => |thrown| {
            if (did_throw) |flag| flag.* = true;
            thrown.release();
            return;
        },
    };
    defer held.release(allocator);

    // Step 5: "If event is a BeforeUnloadEvent object and event's type is
    // beforeunload": return value is already converted to DOMString?.
    // "If return value is not null, then: set event's canceled flag; if
    // event's returnValue attribute's value is the empty string, then set
    // it to return value." (An ordinary Event("beforeunload") never sees
    // boolean false from a DOMString? callback.)
    if (event.stateAs(interfaces.BeforeUnloadEvent.State) != null) {
        const text = held.value orelse return;
        dom_module.event_construction.forceCanceledFlag(event);
        const current = interfaces.BeforeUnloadEvent.get_returnValue(event) catch return;
        if (current.asSlice().len == 0) {
            interfaces.BeforeUnloadEvent.set_returnValue(event, runtime.DOMString.initInterned(text.asSlice())) catch {};
        }
    }
}

/// The event handler processing algorithm step 5 for a return value of type
/// `any`: "process the return value". Only an exact `canceling` - true for
/// special error event handling, false for everything else - cancels, through
/// preventDefault's "set the canceled flag", which respects cancelable and the
/// passive listener flag, as Blink's and WebKit's handlers do. (The call answers
/// an exact boolean as one: CallbackFunction.return_boolean.)
inline fn cancelIfReturned(comptime canceling: bool, realm: runtime.Context, event: *runtime.Instance, returned: anytype, did_throw: ?*bool, allocator: std.mem.Allocator) void {
    const return_value = switch (returned) {
        .normal => |held| held,
        .throw => |thrown| {
            if (did_throw) |flag| flag.* = true;
            thrown.release();
            return;
        },
    };
    defer return_value.release(allocator);
    const returned_boolean = switch (return_value.value) {
        .boolean => |boolean| boolean,
        .undefined => return,
        else => if (engine.typeOf(realm, return_value.value) == .boolean) engine.toBoolean(realm, return_value.value) else return,
    };
    if (returned_boolean == canceling) interfaces.Event.call_preventDefault(event) catch {};
}

/// The five arguments `onerror` on a global is invoked with: the ErrorEvent's
/// message, filename, lineno, colno and error - OnErrorEventHandlerNonNull's
/// `(Event or DOMString) event, optional DOMString source, optional unsigned
/// long lineno, optional unsigned long colno, optional any error`, which its
/// generated invoker converts. The strings are the getters' copies and the
/// error is the getter's hold (a getter's result is its caller's -
/// retainValue().take()), all released by `deinit`.
const ErrorEventArguments = struct {
    message: runtime.DOMString,
    filename: []const u8,
    lineno: u32,
    colno: u32,
    @"error": engine.Owned,

    fn of(event: *runtime.Instance) !ErrorEventArguments {
        const ErrorEvent = interfaces.ErrorEvent;
        const allocator = event.ctx.allocator;
        // Getters hand ownership of their strings to the caller (AGENTS.md).
        var message = try ErrorEvent.get_message(event);
        errdefer message.deinit(allocator);
        const filename = try ErrorEvent.get_filename(event);
        const @"error": engine.Owned = .{ .value = ErrorEvent.get_error(event) catch runtime.JSValue.jsUndefined };
        return .{
            .message = message,
            .filename = filename,
            .lineno = ErrorEvent.get_lineno(event) catch 0,
            .colno = ErrorEvent.get_colno(event) catch 0,
            .@"error" = @"error",
        };
    }

    /// The arguments as the callback's typed Args, BORROWING this struct's
    /// strings and error.
    fn args(self: *const ErrorEventArguments) callbacks.call.OnErrorEventHandlerNonNull.Args {
        return .{
            .event = .{ .domstring = runtime.DOMString.initInterned(self.message.asSlice()) },
            .source = .passed(runtime.DOMString.initInterned(self.filename)),
            .lineno = .passed(self.lineno),
            .colno = .passed(self.colno),
            .@"error" = .passed(self.@"error".value),
        };
    }

    fn deinit(self: *ErrorEventArguments, allocator: std.mem.Allocator) void {
        self.message.deinit(allocator);
        if (self.filename.len > 0) allocator.free(self.filename);
        self.@"error".release();
    }
};

/// `realm`'s global object, when it is a Window.
fn windowOfRealm(realm: runtime.Context) ?*runtime.Instance {
    const record = realm.getRealm() orelse return null;
    const global: *runtime.Instance = @ptrCast(@alignCast(record.global_object orelse return null));
    if (global.stateAs(interfaces.Window.State) == null) return null;
    return global;
}

/// The realm of `listener`'s callback object (its function realm), or null
/// where the engine cannot name it - the caller falls back to the callback
/// context. That of a script's function or object, made in the callback
/// context's realm, is asked once, before the listener's first call, and is
/// `Listener.context` from then on (`ScriptCallback`): it cannot change. `value`
/// is that object. `place` is where the walk of `listeners` read `listener`,
/// with nothing run since; null for a listener that is in no list any more.
fn listenerRealm(listener: Listener, value: runtime.JSValue, place: ?listener_list.Cursor, listeners: Listeners) ListenerRealm {
    if (comptime engine.capabilities.exact_function_realm == .unsupported) return .{ .realm = null };
    if (listener.bits.script == .of_context) {
        const context = listener.context.?;
        // The function holds its realm's context, so the realm is hosted
        // while the listener is - but for a realm that ended under it.
        if (context.hasEngine()) {
            if (comptime builtin.mode == .debug) invariant.assert(engine.functionRealm(value) == context and engine.isScriptFunction(value), @src());
            return .{ .realm = context, .script_function = true };
        }
    }
    if (listener.bits.script == .object_of_context) {
        // So does an object, by its map.
        const context = listener.context.?;
        if (context.hasEngine()) {
            if (comptime builtin.mode == .debug) invariant.assert(engine.functionRealm(value) == context and engine.isScriptObject(value), @src());
            return .{ .realm = context, .script_object = true };
        }
    }
    dom_module.event_listener_list.DispatchCounts.countIn(listener.context, .listener_realm_lookups);
    const found = engine.functionRealm(value);
    if (listener.bits.script == .unknown) if (place) |at| {
        const kind: listener_list.ScriptCallback = if (found == null or found != listener.context)
            .other
        else if (engine.isScriptFunction(value)) .of_context else if (engine.isScriptObject(value)) .object_of_context else .other;
        listeners.current().setScriptCallback(at, listener.bits.id, kind);
        return .{ .realm = found, .script_function = kind == .of_context, .script_object = kind == .object_of_context };
    };
    return .{ .realm = found };
}

/// What is known of a listener's callback object before its call: its
/// function realm, null where the engine cannot name it, and whether it is a
/// script function of that realm (`ScriptCallback.of_context`) or an ordinary
/// object of it (`.object_of_context`).
const ListenerRealm = struct {
    realm: ?runtime.Context,
    script_function: bool = false,
    script_object: bool = false,
};

/// What DOM inner invoke steps 2.6-2.8 ask of a global, targetGlobal or
/// listenerGlobal: the Window it is, if it is one, and whether it lets the
/// listener run - "If targetGlobal or listenerGlobal is a Window object
/// whose associated Document is not fully active, then continue."
const RealmGlobal = struct {
    window: ?*runtime.Instance,
    runs: bool,
};

/// `realm`'s global object, asked before every listener: a listener can
/// remove the frame a later one lives in. One compare while the realm knows
/// its Window to be fully active (dom.document_activity.knownActiveWindow:
/// whatever changes that moves the Browser's activity epoch).
inline fn realmGlobal(realm: runtime.Context) RealmGlobal {
    if (dom_module.document_activity.knownActiveWindow(realm)) |window| return .{ .window = window, .runs = true };
    return findRealmGlobal(realm);
}

fn findRealmGlobal(realm: runtime.Context) RealmGlobal {
    @branchHint(.cold);
    const window = windowOfRealm(realm) orelse return .{ .window = null, .runs = true };
    const active = windowFullyActive(window);
    if (active) dom_module.document_activity.keepWindow(realm, window);
    return .{ .window = window, .runs = active };
}

/// Steps 2.6 and 2.8 for targetGlobal: "event's currentTarget's node
/// document's relevant global object if event's currentTarget is a node;
/// otherwise event's currentTarget's relevant global object". Every listener
/// of an inner invoke has the same currentTarget, but a listener can adopt
/// it into another document, so the node document is read off the node
/// before each (`targetGlobalDocument`, which answered `document`: the loads
/// Node.ownerDocument's getter makes). `listener_realm`'s global was asked
/// just before, and lets the listener run: the same realm is not asked again.
fn targetGlobalRuns(document: *runtime.Instance, listener_realm: runtime.Context) bool {
    const realm = document.ctx;
    if (realm == listener_realm and realm.hasEngine()) return true;
    // One that has ended - a removed frame's - has no global left to ask,
    // and its Window's associated Document was destroyed with it: not fully
    // active. A retired realm keeps its agent; a context that never had an
    // engine (native parsing) has none and no realm to end
    // (KeptInstance.get draws the same line).
    if (!realm.hasEngine() and realm.agent != null) return false;
    return realmGlobal(realm).runs;
}

/// The instance whose realm is step 2.6's targetGlobal's: `current_target`'s
/// node document while it lives, `current_target` itself for a document, a
/// node whose document is unset or was freed under it, or a target that is
/// not a node - what targetGlobalRealm read through Node.ownerDocument
/// (`(get_ownerDocument(current_target) catch null) orelse current_target`),
/// read off the node (Node's liveOwnerDocument: NodeBase.documentInstance,
/// documentIsLive). `target_node` is `current_target`'s NodeBase, null for
/// none.
fn targetGlobalDocument(current_target: *runtime.Instance, target_node: ?*dom_module.NodeBase) *runtime.Instance {
    const node = target_node orelse return current_target;
    if (node.node_type == dom_module.NodeBase.DOCUMENT_NODE) return current_target;
    const document = node.documentInstance() orelse return current_target;
    if (!node.documentIsLive()) return current_target;
    return document;
}

/// Whether `window`'s associated Document is fully active.
///
/// Every Window a navigable makes has an associated Document. A Window made
/// with no navigable - a bare realm's, as unit tests make them - has none,
/// so there is no Document to be inactive and its listeners run.
fn windowFullyActive(window: *runtime.Instance) bool {
    if (dom_module.document_activity.fullyActive(window, runtime.SlabAllocator.generationOf(window))) return true;
    _ = interfaces.Window.get_document(window) catch return true;
    return false;
}

/// The report behavior turns an abrupt completion into normal undefined.
/// Observe it where the engine reports, retaining the exact throw-site info.
const DispatchReporter = struct {
    realm: runtime.Context,
    did_throw: ?*bool,

    fn report(host: ?*anyopaque, info: *const engine.ErrorInfo) void {
        const self: *DispatchReporter = @ptrCast(@alignCast(host.?));
        // DOM inner invoke 2.13.1: report for the callback's associated realm.
        @import("html").report_exception.reportForRealm(self.realm, info);
        // DOM inner invoke 2.13.2: set the legacy output flag, if given.
        if (self.did_throw) |flag| flag.* = true;
    }

    /// What a call does with an exception: it is told here.
    inline fn behavior(self: *DispatchReporter) engine.ExceptionBehavior {
        return .{ .report = .{ .report = report, .host = self } };
    }
};

/// Operation: when (Observable)
/// Spec: https://wicg.github.io/observable-api/#dom-eventtarget-when
/// This is part of the Observable API proposal
pub fn call_when(instance: *runtime.Instance, @"type": runtime.DOMString, options: webidl.Opt(dictionaries.ObservableEventListenerOptions)) anyerror!*runtime.Instance {
    _ = instance;
    _ = @"type";
    _ = options;
    // TODO: Implement Observable API
    return error.NotImplemented;
}

// ============================================================================
// Helper functions for subclasses (Node, Element, etc.)
// ============================================================================

/// The node type of an EventTarget that is a node, 0 for one that is not:
/// its NodeBase's, which Node's construction sets (no copy is kept here).
pub fn getNodeType(instance: *runtime.Instance) u16 {
    const node_base = dom_module.instance_bridge.getNodeBase(instance) orelse return 0;
    return node_base.node_type;
}

/// dom.event_handlers: whether `instance`'s event listener list holds a
/// listener whose removed is false - an event handler's included. Every
/// listener in the list is one (a removed one has left it).
fn hasListeners(instance: *runtime.Instance) bool {
    const listeners = listenersOf(instance) orelse return false;
    return listeners.len() > 0;
}

/// dom.event_listener_types: whether `instance`'s event listener list holds
/// a listener of `event_type` whose removed is false - an activated event
/// handler's included.
fn hasListenersOfType(instance: *runtime.Instance, event_type: *const EventTypeKey) bool {
    const listeners = listenersOf(instance) orelse return false;
    return listeners.current().holdsType(event_type.*);
}

/// dom.event_listener_types: how many listeners `instance` has, the platform's
/// own left out.
fn countListeners(instance: *runtime.Instance) usize {
    if (nodeOf(instance) == null and !instance.implements(EventTarget.State)) return 0;
    const listeners = listenersOf(instance) orelse return 0;
    var count = listeners.len();
    for (listeners.view()) |listener| if (listener.isNative()) {
        count -= 1;
    };
    return count;
}

/// dom.event_handlers.listen: `native` hears the events of type `event_type`
/// at `target` from here on, in the bubbling pass, after the listeners that are
/// there now. What it is called there, for `unlistenNatively`.
fn listenNatively(target: *runtime.Instance, event_type: []const u8, native: *const listener_list.Native) anyerror!ListenerId {
    const listeners = try ensureListeners(target);
    const allocator = runtime.allocatorOf(target);
    const key: EventTypeKey = .of(event_type);
    const numbers: CallbackNumbers = .{ .realm = target.ctx };
    const kept_type = try listener_list.EventType.initKeyed(allocator, key);
    listeners.ensureUnusedCapacity(allocator, 1, numbers) catch |err| {
        kept_type.deinit(allocator);
        return err;
    };
    const id = nextListenerId();
    listeners.appendAssumeCapacity(.{
        .type = kept_type,
        .object = @constCast(native),
        .context = null,
        // (It prevents nothing, so nothing waits for it as for one that may.)
        .bits = .{ .id = id, .tag = key.tag, .passive = true, .kind = .handler, .value = .native },
    }, numbers);
    listenersChanged(listeners, target);
    return id;
}

/// dom.event_handlers.unlisten: the platform's listener `id` leaves `target`,
/// if it is still there: a dispatch that has not come to it does not call it.
fn unlistenNatively(target: *runtime.Instance, id: ListenerId) void {
    _ = detachListener(listenersOf(target) orelse return, target, id);
}

/// dom.event_listener_types: whether one of them is not passive.
fn hasBlockingListeners(instance: *runtime.Instance, event_type: *const EventTypeKey) bool {
    const listeners = listenersOf(instance) orelse return false;
    return listeners.current().holdsBlocking(event_type.*);
}

/// dom.event_listener_types: whether one of those captures.
fn hasCapturingListenersOfType(instance: *runtime.Instance, event_type: *const EventTypeKey) bool {
    const listeners = listenersOf(instance) orelse return false;
    return listeners.current().calls(event_type.*, true).first != null;
}

/// dom.event_listener_types: snapshot every active listener on `instance` for
/// CDP `DOMDebugger.getEventListeners` (Blink
/// `InspectorDOMDebuggerAgent::CollectEventListeners`). Uses `Cursor` so
/// compiling a raw content-attribute handler on demand cannot invalidate
/// iteration.
fn snapshotListeners(instance: *runtime.Instance, allocator: std.mem.Allocator) error{OutOfMemory}![]dom_module.event_listener_types.InspectorListener {
    const InspectorListener = dom_module.event_listener_types.InspectorListener;
    const listeners = listenersOf(instance) orelse return &.{};
    var cursor = listeners.clone() orelse return &.{};

    var out: std.ArrayListUnmanaged(InspectorListener) = .empty;
    errdefer {
        for (out.items) |entry| {
            allocator.free(entry.event_type);
            entry.handler.release();
        }
        out.deinit(allocator);
    }

    while (listeners.next(&cursor)) |listener| {
        const event_type = try allocator.dupe(u8, listener.type.slice());
        errdefer allocator.free(event_type);

        var val: runtime.JSValue = runtime.JSValue.jsUndefined;
        var ctx: ?runtime.Context = listener.context;
        switch (listener.bits.kind) {
            .listener => {
                val = valueOf(listener.object, listener.bits.traced);
            },
            .handler => switch (listener.bits.value) {
                // (The platform's own is nothing that a page did.)
                .none, .native => {
                    allocator.free(event_type);
                    continue;
                },
                .compiled => {
                    val = valueOf(listener.object, listener.bits.traced);
                },
                .raw => {
                    const compiled = currentHandlerValue(instance, event_type, mainHandlerWorld(instance)) orelse {
                        allocator.free(event_type);
                        continue;
                    };
                    val = compiled.callback.function.value;
                    ctx = compiled.callback.context;
                },
            },
        }
        if (val.isUndefined() or val.isNull()) {
            allocator.free(event_type);
            continue;
        }
        const retain_realm = ctx orelse instance.ctx;
        if (!retain_realm.hasEngine()) {
            allocator.free(event_type);
            continue;
        }
        const owned = engine.retainValue(retain_realm, val) catch {
            allocator.free(event_type);
            continue;
        };
        errdefer owned.release();

        try out.append(allocator, .{
            .event_type = event_type,
            .capture = listener.bits.capture,
            .passive = listener.bits.passive,
            .once = listener.bits.once,
            .handler = owned,
            .context = ctx,
        });
    }

    return try out.toOwnedSlice(allocator);
}
