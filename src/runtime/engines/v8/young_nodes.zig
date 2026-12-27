//! A node's wrapper has no handle of V8's until a collection finds it alive (GitHub #1417).
//!
//! Most wrappers of nodes die in the first collection after they were made: a text that is made and appended, an element that a loop
//! looks at. Each had a handle by which its node holds it, and a place in V8's table of pointers by which it finds its node. The
//! collection then asked of every handle whether its object had changed, took it back, and called here for it. That was two fifths of what
//! a node cost that script made, looked at once and dropped. The other objects of a page have neither from the start (young_objects.zig,
//! whose steps these are); a node's wrapper can do without them for less.
//!
//! ## What a young wrapper has
//!
//! - ITS ANCHOR, as any wrapper of a node: whoever asks the wrapper for its node does it as ever, and no wrapper has a word more. It is
//!   that of a wrapper that died before (v8_wrapper.cpp SpareAnchors), with the place that it has in V8's table: a new wrapper gets the
//!   number of the place in one store, where V8 looked for a free one, wrote it, and had it swept by the next full collection. Where none
//!   has died, as in a page that keeps its nodes, anchors are made ahead, many at once (makeAnchorsAhead).
//! - NO HANDLE. The node's slot leads to a word of the anchor, and that has the object's address. A handle is a word that has an object's
//!   address, so whoever borrows the node's wrapper reads it as ever (node_wrappers.wrapperOf). What a handle of V8's can do beside that -
//!   a root, a trace, its end - has the wrapper settled first: it gets its handle then (`settle`).
//!
//! The object itself is a copy of its interface's prepared one, four words, which is made here as V8's compiled code makes objects
//! (v8_layout_reads.zig `copyPlain`).
//!
//! ## Who knows the address
//!
//! The anchor alone, on the agent's C++ heap, where nothing moves, and the agent's list of its young anchors (`Young`). The list is
//! empty whenever V8 is in a full collection or about to mark for one, so no anchor on it is ever swept. V8 moves objects and lets go of
//! them in its collections alone, and each makes the addresses known in time:
//!
//! - A YOUNG one tells its prologue callbacks before it does anything (`begins`): a wrapper that script has changed - a property, another
//!   prototype, a place as a key of a WeakMap - gets its handle there, which V8 takes for a root, as V8 has it for every droppable handle
//!   (its IsUnmodifiedApiObject): what script put on a node's wrapper stays while the node does. (Not when the wrapper alone holds its
//!   node: the two go together, as in a full collection.) Then V8 copies what lives, comes to the
//!   sentinel (v8_wrapper.cpp "YOUNG OBJECTS"), and `judge` reads of each where it went, or that it is dead. A dead one's anchor is spare,
//!   its slot is empty, and its reference on the node goes as that of any wrapper which a young collection drops
//!   (plain_node_wrap.judge). The living get their handles at the collection's end (`over`), once.
//! - A FULL one, and the marking before it: none is young (`settleAll`). Those made while V8 marks are settled before it moves things. A
//!   heap snapshot begins with a full one.
//! - One in the middle of a callback, or of a native algorithm that has made a wrapper and not handed it out: the wrapper is what every
//!   handle but V8's own roots is, a borrowed one. Whoever needs it past the next allocation holds it by a Local, as with a droppable
//!   handle, which the same collection would take back.
//!
//! A node that has a wrapper in an isolated world too (protocol_worlds.zig), as in every page that a DevTools client drives, has a
//! young one here as any other has. The world's has a reference of its own on the node, so one that script has changed here stays, and
//! it leads to this one in a full collection alone, by the node's slot.
//!
//! ## An agent that ends, a frame that is taken away
//!
//! Neither can come in the middle of a young collection, between `begins` and `over`. V8 calls out of one to its callbacks, the
//! adapter's own, and they count, and put what they find on the agent's queues: none runs script, a finalizer or a node's teardown, which
//! wait for the agent's safe point. The end of an agent and of a frame are work of the event loop or of a script's call, and a collection
//! is whole before either and after it. Each step that would break this stops the process, in every build (`apart`): a wrap, the end of
//! a wrapper with its node, and the end of the agent, while a collection has the list.
//!
//! Between two collections:
//! - THE AGENT ends: each live anchor lets go of its node, the slots are emptied, and the list with them (v8_NodeWrappers_EndAll,
//!   `ended`). None is young from then on (`mayBeYoung`), and what V8 still collects before the isolate goes finds the list empty.
//! - A FRAME, or a realm, goes: the list is the agent's, so its nodes' wrappers stay on it. A node that script of another realm holds
//!   lives on, and the next collection asks about its wrapper as about any: only what it is compared with, its realm's prepared object, is
//!   gone (`Known.learn` finds no open table), and it gets its handle, as one that script has changed. A node that is freed with its
//!   realm takes the anchor's slot and the address with it (v8_NodeWrapper_End), and the next collection passes over it (`slotOf`).
//!
//! ## What tells when that no longer holds
//!
//! - It compiles for the V8 alone whose collections were read (young_objects.zig `read_from`), and -Dv8-young-objects=false has every
//!   wrapper of a node with its handle from the start.
//! - A young collection that ends without having come to the sentinel stops the process, before an address that means nothing is used
//!   (v8_wrapper.cpp youngObjectsNotAsked), and so does a full one that comes to its weak processing with one still young.
//! - Every build whose adapter is Debug - the unit tests, the bug-finding WPT run - has a weak handle of V8's beside each young wrapper:
//!   at every young collection what V8 says of it must be what was read here, and every copy is asked by V8's own API what it is.
//! - tests/v8/node650_young_nodes_test.zig walks at random over all that a page can do to such a wrapper, in several agents at once.

const std = @import("std");
const invariant = @import("invariant");
const hot = invariant.hot;
const dom = @import("dom");
const ffi = @import("ffi.zig");
const layout = @import("v8_layout.zig");
const node_wrappers = @import("node_wrappers.zig");
const plain_node_wrap = @import("plain_node_wrap.zig");
const young_objects = @import("young_objects.zig");
const NodeWrapperSlot = node_wrappers.NodeWrapperSlot;
const Registry = node_wrappers.Registry;

pub const enabled = young_objects.enabled;

/// Whether V8 has a weak handle beside each young wrapper, which says what `judge` must have read (builds whose adapter is Debug).
pub const compared = young_objects.compared;

const Anchor = layout.NodeAnchor;

/// v8_wrapper.cpp's CraneYoungNodeHooks, field for field.
pub const Hooks = extern struct {
    begins: *const fn (?*anyopaque) callconv(.c) void,
    judge: *const fn (?*anyopaque) callconv(.c) void,
    over: *const fn (?*anyopaque) callconv(.c) void,
    settle_all: *const fn (?*anyopaque) callconv(.c) void,
};

/// v8_wrapper.cpp's CraneYoungNodesShared, field for field. BORROWED, for the isolate's life.
pub const Shared = extern struct {
    armed: *const bool,
    marks: *const bool,
    spare: *?*Anchor,
    dropped: *u64,
    spare_count: *usize,
    reused: *u64,
    plain_wraps: *u64,
};

/// One agent's young wrappers of nodes: a field of its registry of node wrappers. Used on the agent's thread alone.
pub const Young = struct {
    /// Where the next one goes, unless that is the `end`: so it is after each collection and before the first, when the next wrap has the
    /// sentinel made (`makeSlowly`).
    next: [*]*Anchor = nowhere,
    end: [*]*Anchor = nowhere,
    /// OWNED: `room` places from here, the registry's allocator's.
    first: [*]*Anchor = nowhere,
    room: usize = 0,
    /// How many of them, from the first, lived through the young collection under way.
    lived: usize = 0,
    /// How many places the list needs: as many as were on it when it was last emptied, or an eighth less than before (`isTooLong`).
    needed: usize = 0,
    /// How many of them the last one dropped, and whether that was less than half: the page keeps what it makes.
    last_gone: usize = 0,
    most_lived: bool = false,
    shared: Shared = undefined,
    /// The registry's record has the hooks.
    installed: bool = false,
    /// A young collection has the list: from `begins` to `over`.
    collecting: bool = false,
    /// V8's weak handles beside those on the list (`compared`).
    shadows: if (compared) Shadows else void = if (compared) .{} else {},

    const nowhere: [*]*Anchor = @ptrFromInt(@alignOf(*Anchor));
    const least_room = 256;

    pub fn install(self: *Young, registry: *Registry) void {
        if (comptime !enabled) return;
        const hooks: Hooks = .{ .begins = &beginsHook, .judge = &judgeHook, .over = &overHook, .settle_all = &settleAllHook };
        self.installed = ffi.v8_Isolate_SetYoungNodes(registry.isolate, &hooks, &self.shared);
    }

    pub fn deinit(self: *Young, allocator: std.mem.Allocator) void {
        if (comptime !enabled) return;
        self.leaveShadows();
        if (comptime compared) self.shadows.deinit(allocator);
        if (self.room != 0) node_wrappers.freeRaw(*Anchor, allocator, self.first[0..self.room]);
        self.* = .{};
    }

    fn list(self: *const Young) callconv(hot) []*Anchor {
        return self.first[0 .. (@intFromPtr(self.next) - @intFromPtr(self.first)) / @sizeOf(*Anchor)];
    }

    /// No young collection is under way: nothing that wraps, or ends a wrapper, may be called out of one.
    pub fn apart(self: *const Young) callconv(hot) void {
        if (comptime enabled) invariant.assert(!self.collecting, @src());
    }

    /// None is on the list, and the next wrap goes the slow way.
    fn close(self: *Young) void {
        self.leaveShadows();
        self.next = self.first;
        self.end = self.first;
        self.lived = 0;
    }

    /// There is a place for one more. False without memory.
    fn open(self: *Young, allocator: std.mem.Allocator) bool {
        const taken = self.list().len;
        if (taken == self.room) {
            const room = @max(least_room, self.room * 2);
            const block = node_wrappers.rawSlice(*Anchor, allocator, room) orelse return false;
            @memcpy(block[0..taken], self.first[0..taken]);
            if (self.room != 0) node_wrappers.freeRaw(*Anchor, allocator, self.first[0..self.room]);
            self.first = block.ptr;
            self.next = block.ptr + taken;
            self.end = self.next;
            self.room = room;
        }
        // (A debug build has the room for the handles beside them with the places: from here on nothing asks for memory.)
        if (comptime compared) self.shadows.reserve(allocator, self.room) catch return false;
        self.end = self.first + self.room;
        return true;
    }

    /// A copy of the object that `prepared` holds, its realm's prepared one of its interface, is the wrapper of the node whose empty slot
    /// `slot` is, and young. False, with nothing done, when it needs a handle from the start.
    pub fn make(self: *Young, isolate: *ffi.Isolate, prepared: *const ffi.Object, slot: *NodeWrapperSlot) callconv(hot) bool {
        if (comptime !enabled) return false;
        if (self.next != self.end) if (self.shared.spare.*) |anchor| {
            const object = layout.copyPlain(isolate, prepared, entryOf(anchor));
            if (object != 0) {
                self.link(isolate, anchor, slot, object);
                if (comptime compared) self.shared.plain_wraps.* += 1;
                if (comptime compared) invariant.assert(ffi.v8_Debug_IsYoungWrapper(isolate, prepared, object, @ptrCast(slot)), @src());
                return true;
            }
        };
        return self.makeSlowly(isolate, prepared, slot);
    }

    /// The object that V8 made for the construct call `info` is the wrapper of the node whose empty slot `slot` is, and young. False as
    /// `make` says.
    pub fn takeReceiver(self: *Young, isolate: *ffi.Isolate, info: *const ffi.FunctionCallbackInfo, slot: *NodeWrapperSlot) callconv(hot) bool {
        if (comptime !enabled) return false;
        // Not while V8 marks: a thread of its own may come to this object as soon as something leads to it, before it sees what is written
        // here, and Object::Wrap marks the anchor itself. (A copy is still where V8 lets none of them: v8_wrapper.cpp setTableEntry.)
        if (self.next != self.end and !self.shared.marks.*) if (self.shared.spare.*) |anchor| {
            const object = layout.receiverObject(info);
            if (layout.isYoung(object)) {
                layout.setTableEntry(object, entryOf(anchor));
                self.link(isolate, anchor, slot, object);
                if (comptime compared) invariant.assert(ffi.v8_Debug_IsYoungWrapper(isolate, null, object, @ptrCast(slot)), @src());
                return true;
            }
        };
        return self.takeSlowly(isolate, info, slot);
    }

    /// `anchor`, the first of the spare ones, is that of the young wrapper at `object`, `slot`'s node's, and on the list.
    fn link(self: *Young, isolate: *ffi.Isolate, anchor: *Anchor, slot: *NodeWrapperSlot, object: layout.Tagged) callconv(hot) void {
        self.shared.spare.* = @ptrFromInt(anchor.object);
        anchor.slot = @intFromPtr(slot);
        anchor.object = object;
        slot.handle = &anchor.object;
        self.next[0] = anchor;
        self.next += 1;
        if (comptime compared) {
            self.shared.spare_count.* -= 1;
            self.shared.reused.* += 1;
            self.shadow(isolate, slot);
        }
    }

    /// The first after a collection, one more than there are spare anchors or places on the list, and one that V8 is to make or to link
    /// itself.
    noinline fn makeSlowly(self: *Young, isolate: *ffi.Isolate, prepared: *const ffi.Object, slot: *NodeWrapperSlot) bool {
        if (!self.mayBeYoung()) return false;
        var young: ?*Anchor = null;
        if (!ffi.v8_NodeWrapper_MakeYoung(isolate, prepared, @ptrCast(slot), &young)) return false;
        self.add(isolate, young orelse return true, slot);
        return true;
    }

    noinline fn takeSlowly(self: *Young, isolate: *ffi.Isolate, info: *const ffi.FunctionCallbackInfo, slot: *NodeWrapperSlot) bool {
        if (!self.mayBeYoung()) return false;
        var young: ?*Anchor = null;
        if (!ffi.v8_NodeWrapper_TakeYoung(info, @ptrCast(slot), &young)) return false;
        self.add(isolate, young orelse return true, slot);
        return true;
    }

    fn mayBeYoung(self: *Young) bool {
        self.apart();
        const registry: *Registry = @fieldParentPtr("young", self);
        return self.installed and !registry.ended;
    }

    /// `anchor`, `slot`'s node's, has a young wrapper from here, and comes on the list; without memory for it the wrapper gets its handle.
    fn add(self: *Young, isolate: *ffi.Isolate, anchor: *Anchor, slot: *NodeWrapperSlot) void {
        const registry: *Registry = @fieldParentPtr("young", self);
        if (self.next == self.end and !self.open(registry.allocator)) return ffi.v8_NodeWrappers_Settle(isolate, &.{anchor}, 1);
        self.next[0] = anchor;
        self.next += 1;
        self.shadow(isolate, slot);
    }

    /// Debug builds: V8 has a weak handle beside the last one on the list, `slot`'s node's wrapper.
    fn shadow(self: *Young, isolate: *ffi.Isolate, slot: *NodeWrapperSlot) callconv(hot) void {
        if (comptime compared) self.shadowOf(isolate, slot);
    }

    fn shadowOf(self: *Young, isolate: *ffi.Isolate, slot: *NodeWrapperSlot) void {
        self.shadows.add(isolate, slot);
        invariant.assert(self.shadows.beside.items.len == self.list().len, @src());
    }

    fn leaveShadows(self: *Young) callconv(hot) void {
        if (comptime compared) self.shadows.keep(0);
    }

    /// The first `count` of the list are left, in their order.
    fn keep(self: *Young, count: usize) void {
        if (comptime compared) self.shadows.keep(count);
        self.next = self.first + count;
    }

    /// `at` of the list takes the place `to`, which is no later.
    fn move(self: *Young, to: usize, at: usize) callconv(hot) void {
        self.first[to] = self.first[at];
        if (comptime compared) std.mem.swap(*usize, &self.shadows.beside.items[to], &self.shadows.beside.items[at]);
    }

    /// V8 is about to collect its young generation, and has moved nothing. A wrapper whose object is not what its interface's prepared one
    /// is any more gets its handle, and V8 judges it by that: it is a root. Not one that alone holds its node: when nothing reaches that
    /// wrapper, nothing will come to the node again either, whatever script put on it. So a custom element that a page makes and drops
    /// goes with the next young collection; a class of the page's has another prototype, which V8 takes for a change. No collection can
    /// come of any of this.
    fn begins(self: *Young, registry: *Registry) void {
        self.collecting = true;
        // (Whoever wraps now goes the slow way, and is told.)
        defer self.end = self.next;
        const all = self.list();
        if (all.len == 0) return;
        var known: Known = .{};
        var kept: usize = 0;
        // Those that get their handle, many at once.
        var changed: [64]*Anchor = undefined;
        var count: usize = 0;
        for (all, 0..) |anchor, i| {
            if (all.len - i > 16) @prefetch(all[i + 16], .{ .rw = .write });
            // (It was settled since, or its node has gone from under it.)
            const slot = slotOf(anchor) orelse continue;
            if (!known.has(anchor.object) and !known.learn(registry, anchor.object, slot) and !dom.refcount.onlyItsWrapperHolds(slot)) {
                changed[count] = anchor;
                count += 1;
                if (count == changed.len) {
                    ffi.v8_NodeWrappers_Settle(registry.isolate, &changed, count);
                    count = 0;
                }
                continue;
            }
            if (kept != i) self.move(kept, i);
            kept += 1;
        }
        if (count != 0) ffi.v8_NodeWrappers_Settle(registry.isolate, &changed, count);
        self.keep(kept);
    }

    /// V8 is in a young collection, has copied what lives and has given nothing back. No call of V8's: a wrapper's reference on its node goes
    /// by counting, or waits in `Registry.released`.
    fn judge(self: *Young, registry: *Registry) void {
        // The last ones got their handles at the end of the collection that found them alive.
        invariant.assert(self.lived == 0, @src());
        const all = self.list();
        registry.expectDropped(@min(all.len, self.last_gone + self.last_gone / 8));
        const waiting = registry.released.items.len;
        const gone = if (self.most_lived) self.judgeEach(registry, all, false) else self.judgeEach(registry, all, true);
        self.last_gone = gone;
        self.most_lived = gone < all.len / 2;
        self.shared.dropped.* += gone;
        if (comptime layout.compared) self.shared.spare_count.* += gone;
        registry.dropped_in_place += gone -| (registry.released.items.len - waiting);
        if (self.isTooLong(all.len)) self.giveBack(registry.allocator);
    }

    /// Those of `all` that are dead go, and their number is the answer; the others are the first of the list, where they are now. The nodes
    /// of the dead are read here, and not those of the living: `mostly_dead`, as the last collection found them, says whether it is worth
    /// asking for each before it is known.
    fn judgeEach(self: *Young, registry: *Registry, all: []*Anchor, comptime mostly_dead: bool) usize {
        const spare = self.shared.spare;
        var gone: usize = 0;
        for (all, 0..) |anchor, i| {
            // The anchors, then their nodes, and then the nodes' Instances, whose addresses the ones before say: each was last touched when
            // it was made, tens of thousands of nodes ago.
            if (all.len - i > 24) @prefetch(all[i + 24], .{ .rw = .write });
            if (comptime mostly_dead) {
                if (all.len - i > 16) if (slotOf(all[i + 16])) |slot| plain_node_wrap.expectNode(slot);
                if (all.len - i > 8) if (slotOf(all[i + 8])) |slot| plain_node_wrap.expectInstance(slot);
            }
            const object = anchor.object;
            const slot = slotOf(anchor) orelse continue;
            const now = layout.afterYoungCollection(object);
            if (comptime compared) invariant.assert(ffi.v8_YoungObjects_ShadowIs(self.shadows.beside.items[i], now), @src());
            if (now != 0) {
                anchor.object = now;
                self.move(self.lived, i);
                self.lived += 1;
                continue;
            }
            anchor.slot = @as(usize, layout.tableEntryOf(object)) << Anchor.entry_shift | Anchor.entry_bit;
            anchor.object = @intFromPtr(spare.*);
            spare.* = anchor;
            slot.* = .empty;
            plain_node_wrap.judge(registry, slot);
            gone += 1;
        }
        return gone;
    }

    /// A collection empties the list, which had `made` wrappers: whether its block is eight times as long as it needs. A page that makes
    /// many again and again writes where it wrote before (GitHub #1417), and a page's burst is forgotten after a dozen collections.
    fn isTooLong(self: *Young, made: usize) bool {
        self.needed = @max(made, self.needed - self.needed / 8);
        return self.room > least_room and self.needed < self.room / 8;
    }

    /// How many bytes its block has more than an agent that rests needs.
    pub fn roomToGive(self: *const Young) usize {
        return (self.room - @min(self.room, @max(self.list().len, least_room))) * @sizeOf(*Anchor);
    }

    /// The agent rests, or memory is short (`Registry.giveRoomBack`).
    pub fn giveRoomBack(self: *Young, allocator: std.mem.Allocator) void {
        if (comptime !enabled) return;
        self.apart();
        self.needed = 0;
        if (self.roomToGive() == 0) return;
        // (The next one goes the slow way, and has its place there.)
        const count = self.list().len;
        self.lived = count;
        self.giveBack(allocator);
        self.lived = 0;
    }

    /// The list's block is as long as what lived needs, or `least_room`; the next one is made as long as it is needed again.
    fn giveBack(self: *Young, allocator: std.mem.Allocator) void {
        const room = @max(least_room, self.lived);
        const block = node_wrappers.rawSlice(*Anchor, allocator, room) orelse return;
        @memcpy(block[0..self.lived], self.first[0..self.lived]);
        node_wrappers.freeRaw(*Anchor, allocator, self.first[0..self.room]);
        self.first = block.ptr;
        self.next = block.ptr + self.lived;
        self.end = self.next;
        self.room = room;
    }

    /// A young collection is over.
    fn over(self: *Young, registry: *Registry) void {
        if (self.lived != 0) ffi.v8_NodeWrappers_Settle(registry.isolate, self.first, self.lived);
        self.close();
        self.collecting = false;
    }

    /// None is young from here: V8 begins to mark for a full collection or is about to move what lives, or the agent ends (v8_wrapper.cpp
    /// settleYoungObjects).
    fn settleAll(self: *Young, registry: *Registry) void {
        const all = self.list();
        if (all.len != 0) ffi.v8_NodeWrappers_Settle(registry.isolate, all.ptr, all.len);
        const too_long = self.isTooLong(all.len);
        self.close();
        if (!too_long) return;
        node_wrappers.freeRaw(*Anchor, registry.allocator, self.first[0..self.room]);
        self.first = nowhere;
        self.next = nowhere;
        self.end = nowhere;
        self.room = 0;
    }

    /// Every wrapper of the agent has ended.
    pub fn ended(self: *Young) void {
        if (comptime enabled) self.close();
    }
};

/// V8's weak handles beside the young wrappers of an agent, in the order of its list (Debug builds). V8 empties one where it is, so each
/// has a word that stays.
const Shadows = struct {
    beside: std.ArrayListUnmanaged(*usize) = .empty,
    /// The words that no handle is in, and the blocks that all are in. OWNED.
    free: std.ArrayListUnmanaged(*usize) = .empty,
    blocks: std.ArrayListUnmanaged(*[block_words]usize) = .empty,

    const block_words = 256;

    /// There are words for `count` handles in all.
    fn reserve(self: *Shadows, allocator: std.mem.Allocator, count: usize) error{OutOfMemory}!void {
        while (self.blocks.items.len * block_words < count) {
            const words = (self.blocks.items.len + 1) * block_words;
            try self.free.ensureTotalCapacity(allocator, words);
            try self.beside.ensureTotalCapacity(allocator, words);
            try self.blocks.ensureUnusedCapacity(allocator, 1);
            const block = try allocator.create([block_words]usize);
            self.blocks.appendAssumeCapacity(block);
            for (block) |*word| self.free.appendAssumeCapacity(word);
        }
    }

    fn add(self: *Shadows, isolate: *ffi.Isolate, slot: *NodeWrapperSlot) void {
        const word = self.free.pop().?;
        ffi.v8_NodeWrapper_Shadow(isolate, @ptrCast(slot), word);
        self.beside.appendAssumeCapacity(word);
    }

    /// Those from `count` on go.
    fn keep(self: *Shadows, count: usize) void {
        for (self.beside.items[count..]) |word| {
            ffi.v8_YoungObjects_Unshadow(word);
            self.free.appendAssumeCapacity(word);
        }
        self.beside.shrinkRetainingCapacity(count);
    }

    fn deinit(self: *Shadows, allocator: std.mem.Allocator) void {
        for (self.blocks.items) |block| allocator.destroy(block);
        self.blocks.deinit(allocator);
        self.free.deinit(allocator);
        self.beside.deinit(allocator);
    }
};

/// Where V8's table of pointers has `anchor`, a spare one.
fn entryOf(anchor: *const Anchor) callconv(hot) u32 {
    return @truncate(anchor.slot >> Anchor.entry_shift);
}

/// The slot of the node whose young wrapper `anchor` has, or null when that is young no more.
fn slotOf(anchor: *const Anchor) callconv(hot) ?*NodeWrapperSlot {
    return if (anchor.isYoung()) @ptrFromInt(anchor.slot) else null;
}

/// What the wrappers look like that a collection has come to, by their maps: four or five in most pages.
const Known = struct {
    /// What stands for the properties and the elements of an object that has none.
    rest: u64 = 0,
    /// Those of the interfaces' prepared objects.
    maps: [places]u32 = @splat(0),
    /// Those that are no interface's: of a class that the page wrote, and of objects that it has put something on. V8 gives a map to one
    /// interface of one realm, or to what became of its objects.
    others: [places]u32 = @splat(0),

    const places = 64;

    fn placeOf(map: u32) callconv(hot) usize {
        // (Two maps are ten words apart at the least.)
        return map >> 5 & (places - 1);
    }

    /// Whether the wrapper at `object` is as one of those is.
    fn has(self: *const Known, object: layout.Tagged) callconv(hot) bool {
        const shape = layout.shapeOf(object);
        return self.maps[placeOf(shape.map)] == shape.map and self.rest == shape.rest;
    }

    /// Whether the wrapper at `object`, `slot`'s node's, is as the prepared object of its interface is in its realm, which is known from
    /// here.
    noinline fn learn(self: *Known, registry: *Registry, object: layout.Tagged, slot: *NodeWrapperSlot) bool {
        const shape = layout.shapeOf(object);
        if (self.others[placeOf(shape.map)] == shape.map) return false;
        const instance = node_wrappers.instanceOfSlot(@ptrCast(slot)) orelse return false;
        const table = plain_node_wrap.openTable(registry.isolate, instance.ctx) orelse return false;
        const interface = table.objects.find(instance.vtable) orelse return false;
        const same = layout.shapeOf(layout.objectOfHandle(interface.prepared));
        if (shape.map != same.map) self.others[placeOf(shape.map)] = shape.map;
        if (shape.map != same.map or shape.rest != same.rest) return false;
        self.rest = same.rest;
        self.maps[placeOf(shape.map)] = shape.map;
        return true;
    }
};

fn of(registry: ?*anyopaque) *Registry {
    return @ptrCast(@alignCast(registry.?));
}

fn beginsHook(raw: ?*anyopaque) callconv(.c) void {
    of(raw).young.begins(of(raw));
}

fn judgeHook(raw: ?*anyopaque) callconv(.c) void {
    of(raw).young.judge(of(raw));
}

fn overHook(raw: ?*anyopaque) callconv(.c) void {
    of(raw).young.over(of(raw));
}

fn settleAllHook(raw: ?*anyopaque) callconv(.c) void {
    of(raw).young.settleAll(of(raw));
}
