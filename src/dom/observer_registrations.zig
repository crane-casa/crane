//! DOM § 4.3 a node's registered observer list, as the hook between a node
//! and the MutationObservers registered on it.
//!
//! "Nodes have a strong reference to registered observers in their registered
//! observer list. Registered observers in a node's registered observer list
//! have a weak reference to the node." Crane has no tracing collector to
//! express either, so the MutationObserver impl keeps itself alive while any
//! node lists it (it holds its own wrapper), and a node that goes away tells
//! each observer registered on it here, so the observer can forget the node
//! and let itself go once it observes nothing. The Node impl may not call into
//! the MutationObserver impl; the MutationObserver impl installs the
//! implementation in its installHooks, before any registration can exist.
//!
//! It is also where the mutation observer algorithms meet an observer's own
//! state (src/dom/mutation_observer_algorithms.zig): its record queue, whose
//! TYPE lives here and whose state the observer keeps, and the invocation of
//! its callback.
//!
//! lint-impls: hook for MutationObserver
const process_start = @import("process_start.zig");
const Hook = @import("hook.zig").Hook;

const std = @import("std");
const infra = @import("infra");
const runtime = @import("runtime");
const handles = @import("handles.zig");
const NodeBase = @import("node_base.zig").NodeBase;
const RegisteredObserver = @import("registered_observer.zig").RegisteredObserver;

/// What the MutationObserver impl supplies.
pub const Implementation = struct {
    /// `node` is going away while `observer` - taken at slab generation
    /// `generation` - is registered on it by `registered`, which is out of
    /// the node's list already. Answers whether that record's memory is the
    /// observer's (NodeBase.linkRegisteredObserver); it may be gone then.
    node_released: *const fn (observer: *runtime.Instance, generation: u64, node: *runtime.Instance, registered: *const RegisteredObserver) bool,
    /// A transient registered observer of `observer` (generation
    /// `generation`) has been appended to `node`'s list: "remove" step 15.
    /// The observer remembers the node, to take it off again.
    transient_added: *const fn (observer: *runtime.Instance, generation: u64, node: *runtime.Instance) void,
    /// "Notify mutation observers" step 6.3 for `observer`: remove all its
    /// transient registered observers from the nodes that list them.
    remove_transients: *const fn (observer: *runtime.Instance) void,
    /// `observer`'s record queue, in its state; null for one that observes
    /// nothing and holds no record.
    record_queue: *const fn (observer: *runtime.Instance) ?*RecordQueue,
    /// `observer`'s creation index (DOM 4.3), which "notify mutation
    /// observers" step 2 sorts by.
    creation_index: *const fn (observer: *runtime.Instance) u64,
    /// "Notify mutation observers" step 6.4: invoke `observer`'s callback
    /// with « `records`, `observer` », and "report" what it throws. The
    /// records are taken: wrapped, they are the wrapper cache's.
    invoke_callback: *const fn (observer: *runtime.Instance, records: []const *runtime.Instance) anyerror!void,
};

/// A MutationObserver's record queue (DOM 4.3.1: "a record queue, which is a
/// queue of zero or more MutationRecord objects"). The observer keeps it by
/// value in its state and frees the records still in it when it goes;
/// "queue a mutation record" enqueues to it (step 4.2) and "notify mutation
/// observers" empties it (steps 6.1-6.2).
///
/// A record waiting here is unwrapped, and reached only through its observer,
/// whose wrapper the agent's pending mutation observers keep: the observer
/// names each waiting record's nodes to the collector (MutationObserver's
/// `traceHeldNodes`), so their wrappers and what the page put on them last
/// until the records are the script's. WebKit keeps the targets' wrappers by
/// a set beside the queue (MutationObserver::m_pendingTargets, a
/// HashSet<GCReachableRef<Node>>), because nothing traces a waiting record
/// there; Blink traces the records (MutationObserver::Trace), as this does.
/// Such a set was here too until the records were traced, at 1,300
/// instructions a delivery (GitHub #662).
pub const RecordQueue = struct {
    allocator: std.mem.Allocator,
    /// The records, unwrapped and OWNED until delivered or taken. The first
    /// is in place: an observer that hears one change at a time allocates
    /// nothing for its queue.
    records: Records = .{},

    pub const Records = infra.FirstInPlaceList(*runtime.Instance);

    /// "Let records be a clone of mo's record queue. Empty mo's record
    /// queue.": a move, which allocates nothing.
    pub fn take(self: *RecordQueue) RecordQueue {
        const taken = self.*;
        self.records = .{};
        return taken;
    }

    /// Free the records still queued, and the queue's memory.
    pub fn deinit(self: *RecordQueue) void {
        for (self.records.items()) |record| runtime.Instance.deinit(record);
        self.records.clearAndFree(self.allocator);
    }
};

/// Process-wide, written once at start-up (process_start.zig).
var implementation: Hook(?Implementation) = .init(null);

/// Called by MutationObserver's installHooks, once, at process start (process_start.zig).
pub fn install(impl: Implementation) void {
    implementation.install(impl);
}

/// `node` (its tree node `node_base`) is going away: tell every observer
/// registered on it, head to tail, and free each entry of its registered
/// observer list that is the node's - the first step of its NodeBase's
/// teardown, before the rare data that held the list goes
/// (NodeBase.deinitRareData). The hook only edits the observer's own node list
/// and transient set; it never reaches this list.
pub fn releaseList(node: *runtime.Instance, node_base: *NodeBase) void {
    const impl = implementation.get();
    var entries = node_base.registeredObservers();
    while (entries.next()) |registered| {
        // Out of the list first: an observer that observes nothing more frees
        // the block its own registration is in.
        node_base.unlinkRegisteredObserver(registered);
        const observers_own = own: {
            const steps = impl orelse break :own false;
            const observer: *runtime.Instance = @ptrCast(@alignCast(handles.mutationObserverToAnyopaque(registered.observer) orelse break :own false));
            break :own steps.node_released(observer, registered.observer_generation, node, registered);
        };
        if (!observers_own) node_base.freeRegisteredObserver(registered);
    }
}

/// "remove" step 15: a transient registered observer of `observer` now sits
/// in `node`'s registered observer list.
pub fn transientAdded(observer: *runtime.Instance, generation: u64, node: *runtime.Instance) void {
    const impl = implementation.get() orelse return;
    impl.transient_added(observer, generation, node);
}

/// "Notify mutation observers" step 6.3: remove all transient registered
/// observers whose observer is `observer`.
pub fn removeTransients(observer: *runtime.Instance) void {
    const impl = implementation.get() orelse return;
    impl.remove_transients(observer);
}

/// `observer`'s record queue; null when it has none now (it observes nothing
/// and holds no record), and before MutationObserver has installed its steps,
/// when no observer can exist. Good until script runs: a disconnect() frees
/// it.
pub fn recordQueueOf(observer: *runtime.Instance) ?*RecordQueue {
    const impl = implementation.get() orelse return null;
    return impl.record_queue(observer);
}

/// `observer`'s creation index; 0 before MutationObserver has installed its
/// steps, when no observer can exist.
pub fn creationIndexOf(observer: *runtime.Instance) u64 {
    const impl = implementation.get() orelse return 0;
    return impl.creation_index(observer);
}

/// "Notify mutation observers" step 6.4 for `observer`: see
/// `Implementation.invoke_callback`.
pub fn invokeCallback(observer: *runtime.Instance, records: []const *runtime.Instance) !void {
    const impl = implementation.get() orelse return error.NotSupported;
    return impl.invoke_callback(observer, records);
}
