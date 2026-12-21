//! What a realm's end must finalize that no wrapper owns: the host data of
//! the promise reactions that have not run (engine.PromiseReactionSteps
//! .dropped, protocol_promises.zig) and of the asynchronous iterators still
//! alive (engine.AsyncIteratorSteps.finalize, protocol_async_iterator.zig).
//!
//! Each such record is a node on its realm's list - the realm's WrapperCache
//! keeps it (`WrapperCache.finalizers`), as Blink keeps per-context state on
//! V8PerContextData - and leaves it when it ends another way: its promise
//! settled, or the collector took it. The realm's end drains the list before
//! the realm's objects are torn down (context_manager.removeContextByKey),
//! and the wrapper cache's end drains it again as a safety net: each node
//! still there is unlinked and its `drop` runs, once.
//!
//! Single-threaded, like the realm: a list is reached only on the thread
//! that runs its realm.

const std = @import("std");
const invariant = @import("invariant");
const runtime = @import("runtime");

const WrapperCache = @import("wrapper_cache.zig").WrapperCache;
const ffi = @import("ffi.zig");

/// A record on a realm's list. Embedded in the record; `drop` finds the
/// record with @fieldParentPtr.
pub const Node = struct {
    prev: ?*Node = null,
    next: ?*Node = null,
    /// The list the node is on; null once it left.
    list: ?*List = null,
    /// The realm ended first: disarm what script could still reach, free the
    /// host's data and the record. Called with the node already unlinked.
    /// Never runs script; never runs while the engine collects.
    drop: *const fn (node: *Node) void,

    /// Leave the list, if on one. A node that is not on a list is left
    /// alone.
    pub fn unlink(self: *Node) void {
        const list = self.list orelse return;
        if (self.prev) |prev| prev.next = self.next else list.head = self.next;
        if (self.next) |next| next.prev = self.prev;
        self.prev = null;
        self.next = null;
        self.list = null;
        list.count -= 1;
    }
};

/// The functions of a realm's settled promise reactions, kept for its next
/// reactions (protocol_promises.zig, lane str652, GitHub #652 batch B1b).
/// V8 calls a reaction's handler once, when its promise settles, so a
/// function whose reaction ended by its own settlement is free; the realm's
/// next reaction re-arms it (ffi.v8_Promise_ReactAgain) instead of making
/// one. Each holder handle is WEAK with no finalizer (ffi.v8_Reaction_Pool):
/// the pool roots nothing - a detached realm with a full pool is collected -
/// and one the collector emptied is let go when it is taken.
pub const ReactionPool = struct {
    pub const cap = 16;
    holders: [cap]*ffi.Value = undefined,
    count: usize = 0,

    /// A pooled holder whose function may be re-armed, or null: one the
    /// collector emptied is let go on the way.
    pub fn take(self: *ReactionPool) ?*ffi.Value {
        while (self.count > 0) {
            self.count -= 1;
            const holder = self.holders[self.count];
            if (!ffi.v8_Global_IsEmpty(holder)) return holder;
            ffi.v8_Reaction_PoolRelease(holder);
        }
        return null;
    }

    /// Keep `holder` (OWNED, made ready by ffi.v8_Reaction_Pool), or let it
    /// go when the pool is full.
    pub fn give(self: *ReactionPool, holder: *ffi.Value) void {
        if (self.count == cap) return ffi.v8_Reaction_PoolRelease(holder);
        self.holders[self.count] = holder;
        self.count += 1;
    }

    /// The realm ends: every pooled holder let go.
    fn drain(self: *ReactionPool) void {
        while (self.count > 0) {
            self.count -= 1;
            ffi.v8_Reaction_PoolRelease(self.holders[self.count]);
        }
    }
};

/// A realm's records.
pub const List = struct {
    head: ?*Node = null,
    count: usize = 0,
    /// The realm has ended (`drain` ran): nothing joins any more.
    ended: bool = false,
    /// Its settled reactions' functions (protocol_promises.zig): only while
    /// the realm has not ended; `drain` lets them go.
    reaction_pool: ReactionPool = .{},

    /// Put `node` on the list. error.RealmEnded once the realm has ended:
    /// the caller still owns the record.
    pub fn add(self: *List, node: *Node) error{RealmEnded}!void {
        invariant.assert(node.list == null, @src());
        if (self.ended) return error.RealmEnded;
        node.prev = null;
        node.next = self.head;
        if (self.head) |head| head.prev = node;
        self.head = node;
        node.list = self;
        self.count += 1;
    }

    /// The realm ends: every node still here is unlinked and dropped, and
    /// nothing joins after. A drop that adds or unlinks nodes is fine: the
    /// list is re-read after each.
    pub fn drain(self: *List) void {
        self.ended = true;
        while (self.head) |node| {
            node.unlink();
            node.drop(node);
        }
        self.reaction_pool.drain();
    }
};

/// `realm`'s list: its wrapper cache's. Null for a realm with no wrapper
/// cache - a context a host made by hand (tests), or one already retired:
/// its records then end only when they settle or are collected.
pub fn listOf(realm: runtime.Context) ?*List {
    const storage = realm.getV8WrapperCacheStorage() orelse return null;
    const cache: *WrapperCache = @ptrCast(@alignCast(storage));
    return &cache.finalizers;
}
