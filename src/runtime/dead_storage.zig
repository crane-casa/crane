//! The storage of dead nodes of one type, kept for the next ones of it (GitHub #650).
//!
//! A page that makes and drops elements in a loop - a list drawn again for each message, a measurement, a test - gives the
//! heap a block for every element a collection finds dead (heap.node_head_bytes) and asks for one like it for the next.
//! Birth, free and the passage through the quarantine were 750 of the 2,551 instructions of
//! `document.createElement('div')` with its death. Here the block stays with who made the node, up to as many as it made
//! since the last such safe point, and its next one is written into one of them.
//!
//! WHAT A WAITING BLOCK IS TO ANYONE ELSE. Freed. Its slot reads generation 0 and its words and its State read what the
//! heap leaves in a freed block (heap.Engine.restNode): zero in production, so that a stale pointer read through it is
//! null; poison where the heap poisons. A free of it is a double free, and is named as one. What was written into it
//! while it waited is found when it is issued (wakeNode). It is no live object to a walk, a count or a leak report.
//!
//! WHEN IT IS ISSUED AGAIN. Never while it is one of the newest: `least_age_bytes` of its type have to be freed after it, as
//! the quarantine asks of every block (heap/root.zig), and no fewer than `least_age_nodes`. Past that a draw says where among
//! what one safe point left the next one is, so what a page frees and makes does not say what it gets first. And only as a
//! node of the same type for the same maker: a stale pointer finds a node of its own type, never another's bytes under its
//! fields. Reuse of an address by its own type alone is what makes a dangling pointer harmless in P. Akritidis, "Cling: A
//! Memory Allocator to Mitigate Dangling Pointers" (USENIX Security 2010), and what WebKit's isolated heaps do for each type
//! of its DOM (bmalloc IsoHeap, WTF_MAKE_TZONE_OR_ISO_ALLOCATED); reuse of a counted cell in place, with no trip through the
//! allocator, is S. Ullrich and L. de Moura, "Counting Immutable Beans" (IFL 2019), and A. Reinking and others, "Perceus:
//! Garbage Free Reference Counting with Reuse" (PLDI 2021). Blink and Gecko give a dead object's block to their sweeper or
//! allocator.
//!
//! These three are what a stale pointer meets here, and each has its test: a block goes to its own type and maker alone
//! (tests/html/node650_reused_objects_test.zig, node650_reused_elements_test.zig), the newest are never issued, and the first
//! place in what a safe point left is drawn (tests/runtime/node650_dead_storage_test.zig). Chromium's PartitionAlloc hands out
//! the slot that was freed last, with no draw and no least age (partition_page.h, SlotSpanMetadata::PopForAlloc).
//!
//! ONE AFTER ANOTHER. What the last safe point left goes first, each followed by the one that died before it, a run of
//! `run_length` after the other: what died last is what the processor still has, and neighbours follow neighbours, which it
//! foresees. A page that makes a hundred thousand elements between two collections writes each into memory it last touched
//! that long ago, and one drawn by itself was five reads of main memory that nothing could foresee: 1,400 cycles of an
//! element whose instructions take 700. A draw among the 64 newest runs was still no better than the heap: 12 reads an event
//! that the second cache had not, and 898 cycles, where one run after another has 7 and 724. What the next run is is known a
//! run ahead, so each block is asked for while the one before it in its place is written (`take`); and nodes that died
//! together were mostly made together, side by side, as the next ones are again.
//!
//! SIDE BY SIDE. A collection finds its dead a block of its handles at a time, in the blocks' order: what a page keeps between
//! its elements moves the cuts at each one, a stretch of neighbours only ever gets shorter, and nothing here made it longer.
//! After a second of such a page 64 elements made one after another lay on 53 pages, where 2 hold them; each one's memory was a
//! page the processor had to look up and could not foresee. So when most neighbours are apart, one safe point in eight puts
//! what may be issued back into the order of its addresses (`putInOrder`). PartitionAlloc sorts a span's free slots so, by a
//! bit for each (Chromium's partition_page.cc, SlotSpanMetadata::SortFreelist).
//!
//! WHEN IT GOES. What the maker did not take by its next such safe point goes back to the heap there (`open`), and all of
//! it when the maker lets go (`letGo`), after which only what it makes from there leaves any. But when the maker took nearly
//! all that could be issued it wants as many again, and those that were too young are older than any that die now: they are the
//! first of the next period, not the heap's (`tookNearlyAll`). So a page that goes on asks the heap for next to none, and what
//! waits is never more than what it made in a period and one least age beside. A safe point that frees what
//! one collection found dead in slices, with script between them, is one: each slice's join the first's (`openMore`). What the
//! slices had no time for ends right before the first of the next collection's dead, at one safe point: it came just now, nobody
//! had a chance to take it, and it stays (`openWithRest`; GitHub #947). So does what the dead of an older collection left at the very
//! safe point where the younger one's come: they were made in one period of the maker's, and leave as many as it made then
//! (`openAgain`; GitHub #928).
//!
//! A document's nodes go by two more rules (`openFor`; GitHub #758). A collection that found few, beside what waits, came while
//! the page makes the next of what it dropped, or right after the one that found them all: those few join the others, and what
//! waits stays. It goes at the first safe point that frees more than an eighth as many, at the first idle turn, with a
//! release of memory, or when several collections came one after another and nobody took any or left any between them
//! (`Busy.collectionOver`): the page does something else now.
//!
//! OBJECTS THAT ARE NO NODES leave theirs so too (`DeadObjectStorage`; dead_objects.zig): an Instance slot and a block of the
//! engine's word and the State (SlabAllocator), kept side by side here, and each in the order of its own addresses when they
//! are put in order: a block that waits has no partner yet.
//!
//! A BLOCK THAT DEAD NODES HAD beside their own does too (`DeadBlocks`; dom.listener_blocks): one kind of them to a storage, whose
//! owner knows by the block's own words that it is none any more, for it has no stamp that says so.
//!
//! On the thread its objects are made on.

const std = @import("std");
const invariant = @import("invariant");
const Instance = @import("instance.zig").Instance;
const VTable = @import("instance.zig").VTable;
const SlabAllocator = @import("slab_allocator.zig").SlabAllocator;
const heap = @import("heap/root.zig");

/// Of nodes.
pub const DeadStorage = StorageOf(NodeBlock);
/// Of objects that are no nodes.
pub const DeadObjectStorage = StorageOf(ObjectBlocks);
/// Of blocks of the satellite partition, whose slots have `DeadBlocks.bytes`: `take` is given nothing to make in them.
pub const DeadBlocks = StorageOf(SatelliteBlock);

/// The least a cache line is on the processors Crane is built for.
const line = 64;

/// Ask the processor for the `bytes` at `block`, which are about to be written.
inline fn askFor(block: [*]const u8, comptime bytes: usize) void {
    inline for (0..(bytes - 1) / line + 1) |i| @prefetch(block + i * line, .{ .rw = .write });
    @prefetch(block + bytes - 1, .{ .rw = .write });
}

/// A node that waits: the place of its one block, its Instance's, which says where its State lies too (heap.NodeParts).
const NodeBlock = struct {
    const Stored = *align(16) Instance;
    /// What is left here, and issued.
    const Object = *Instance;
    /// What a storage's are all of.
    const Of = *const VTable;
    const nodes = true;
    /// What of it is put in the order of its addresses.
    const columns = 1;

    inline fn rest(inst: *Instance, engine: *heap.Engine, vtable: *const VTable) Stored {
        const node: Stored = @alignCast(inst);
        SlabAllocator.rest(node, engine, vtable.state_size);
        return node;
    }

    inline fn ask(one: Stored, comptime StateType: type) void {
        @prefetch(one, .{ .rw = .write });
        askFor(heap.nodeStateAt(StateType, one), @sizeOf(StateType));
    }

    inline fn issue(one: Stored, vtable: *const VTable, comptime StateType: type, generation: u64, reads_zero: bool) *Instance {
        SlabAllocator.issueAgain(one, vtable, StateType, generation, reads_zero);
        return one;
    }

    fn endRest(one: Stored, vtable: *const VTable) *Instance {
        SlabAllocator.endRest(one, vtable);
        return one;
    }

    fn free(_: *SlabAllocator, some: []const *Instance) void {
        SlabAllocator.freeTornDown(some);
    }

    fn is(inst: *const Instance, vtable: *const VTable) bool {
        return inst.vtable == vtable and vtable.counted != null;
    }

    fn bytesOf(vtable: *const VTable) usize {
        return SlabAllocator.slot_bytes + SlabAllocator.stateBlockBytes(vtable);
    }

    inline fn address(one: Stored, comptime _: usize) usize {
        return @intFromPtr(one);
    }

    inline fn put(one: *Stored, comptime _: usize, at: usize) void {
        one.* = @ptrFromInt(at);
    }
};

/// An object that waits and is no node: its slot, and its State's block from its first byte, the engine's word.
const ObjectBlocks = struct {
    const Stored = struct { instance: *Instance, block: [*]align(16) u8 };
    const Object = *Instance;
    const Of = *const VTable;
    const nodes = false;
    const columns = 2;

    inline fn rest(inst: *Instance, engine: *heap.Engine, vtable: *const VTable) Stored {
        return .{ .instance = inst, .block = SlabAllocator.restObject(inst, engine, vtable) };
    }

    inline fn ask(one: Stored, comptime StateType: type) void {
        @prefetch(one.instance, .{ .rw = .write });
        askFor(one.block, comptime SlabAllocator.headFor(StateType) + @sizeOf(StateType));
    }

    inline fn issue(one: Stored, vtable: *const VTable, comptime StateType: type, generation: u64, _: bool) *Instance {
        SlabAllocator.issueObjectAgain(one.instance, vtable, StateType, generation, one.block);
        return one.instance;
    }

    fn endRest(one: Stored, vtable: *const VTable) *Instance {
        SlabAllocator.endObjectRest(one.instance, vtable, one.block);
        return one.instance;
    }

    fn free(_: *SlabAllocator, some: []const *Instance) void {
        SlabAllocator.freeTornDownObjects(some);
    }

    fn is(inst: *const Instance, vtable: *const VTable) bool {
        return inst.vtable == vtable and vtable.counted == null;
    }

    const bytesOf = NodeBlock.bytesOf;

    inline fn address(one: Stored, comptime column: usize) usize {
        return if (column == 0) @intFromPtr(one.instance) else @intFromPtr(one.block);
    }

    inline fn put(one: *Stored, comptime column: usize, at: usize) void {
        if (column == 0) one.instance = @ptrFromInt(at) else one.block = @ptrFromInt(at);
    }
};

/// A block of the satellite partition that waits, whole: what it was says its storage's owner, for all of them.
const SatelliteBlock = struct {
    const bytes = 48;
    const Stored = *align(16) [bytes]u8;
    const Object = Stored;
    const Of = void;
    const nodes = false;
    const columns = 1;

    inline fn rest(block: Stored, engine: *heap.Engine, _: void) Stored {
        engine.restSatellite(bytes, block);
        return block;
    }

    inline fn ask(one: Stored, comptime _: type) void {
        askFor(one, bytes);
    }

    inline fn issue(one: Stored, _: void, comptime _: type, _: u64, reads_zero: bool) Stored {
        heap.Engine.wakeSatellite(bytes, one, reads_zero);
        return one;
    }

    fn endRest(one: Stored, _: void) Stored {
        return one;
    }

    fn free(slab: *SlabAllocator, some: []const Stored) void {
        const engine = slab.standingHeap();
        for (some) |block| engine.freeSatellite(block, bytes, 16);
    }

    fn is(_: Stored, _: void) bool {
        return true;
    }

    fn bytesOf(_: void) usize {
        return bytes;
    }

    inline fn address(one: Stored, comptime _: usize) usize {
        return @intFromPtr(one);
    }

    inline fn put(one: *Stored, comptime _: usize, at: usize) void {
        one.* = @ptrFromInt(at);
    }
};

fn StorageOf(comptime Kind: type) type {
    return struct {
        const Self = @This();
        const Stored = Kind.Stored;
        /// The bytes of each, of blocks.
        pub const bytes = Kind.bytes;

        allocator: std.mem.Allocator,
        slab: *SlabAllocator,
        /// The one type of the objects whose storage this is; of blocks, nothing.
        vtable: Kind.Of,
        /// OWNED. Whole runs up to `newest`; those from there on may not be issued yet. It does not grow while any of them is
        /// to be issued: `open` makes its room.
        dead: std.ArrayListUnmanaged(Stored) = .empty,
        newest: u32 = 0,
        /// OWNED. The runs to be issued, by their place in `dead`: neither the one under way nor the one after it. The last is
        /// the next.
        runs: std.ArrayListUnmanaged(u32) = .empty,
        /// The run under way, `left` of its objects still to be issued, and the one after it: the same one again when there is
        /// none (`has_next`). Runs of `dead`, or of nothing while `left` is 0 and there is none.
        now: [*]const Stored = &nothing,
        next: [*]const Stored = &nothing,
        left: u32 = 0,
        has_next: bool = false,
        /// The first of the generations of the run under way, one for each of its objects (SlabAllocator.takeGenerations).
        generations: u64 = 0,
        /// How many more the slice under way may leave here, and those after it.
        room: u32 = 0,
        room_after: u32 = 0,
        /// How many objects the maker made since the last one, or since this was let go of, or as many as the runs begun since
        /// then have: they are counted by the run. While there is any, it is on the list below.
        made: u32 = 0,
        /// How many waited when a slice began to leave some here, and what `made` was: while that stands no object was made, and
        /// those that wait beside them came at this safe point (`restCame`).
        stood: u32 = 0,
        stood_at: u32 = 0,
        /// `Busy.giveBackOld` passed it over since.
        spared: bool = false,
        /// The safe point under way opened it, and `close` has yet to end that.
        opened: bool = false,
        /// How many more of what the maker made before the last opening may stay: the dead of a younger collection (`openAgain`).
        owed: u32 = 0,
        /// What waits reads zero (heap.Engine.freesToZero), which its heap was asked when it began to wait.
        reads_zero: bool = false,
        /// How many safe points since one put them in order, and whether the one under way may.
        since_ordered: u8 = order_every,
        may_order: bool = false,
        /// xorshift64's state; never 0.
        draw: u64,
        /// Whether a run was begun or a run's worth was left since the last collection was over, and for how many collections in
        /// a row neither was (`unused`).
        used: bool = false,
        unused_for: u8 = 0,
        /// The list it is on while a safe point has something to do with it, and its place there. BORROWED: it outlives this one.
        busy: ?*Busy = null,
        is_busy: bool = false,
        next_busy: ?*Self = null,
        previous_busy: ?*Self = null,

        /// The storages a safe point has something to do with: whose maker made an object since the last one, or that keep some.
        /// A page may have a thousand makers, and a collection's dead be let go of in many steps: each step asked every maker's
        /// storage, and where a page removed frames that was 1,000,000 instructions a frame.
        pub const Busy = struct {
            first: ?*Self = null,
            /// The figure of the Browser whose agent has more of these to free (runtime.lifetime.LetGo.waits): its queue is told
            /// once, when the first maker began on the last of what the step before left it. BORROWED: their scope's.
            wakes: ?*@import("gc_integration.zig").ExternalMemory = null,

            fn wake(self: *Busy) void {
                const memory = self.wakes orelse return;
                self.wakes = null;
                if (memory.queue) |queue| queue.oweReleases();
            }

            pub fn open(self: *Busy, count: usize) void {
                var at = self.first;
                while (at) |one| : (at = one.next_busy) one.open(count);
            }

            pub fn openFor(self: *Busy, dead: usize, most: usize) void {
                var at = self.first;
                while (at) |one| : (at = one.next_busy) one.openFor(dead, most);
            }

            /// Others of what `openFor` was told of are about to be freed.
            pub fn openMore(self: *Busy) void {
                var at = self.first;
                while (at) |one| : (at = one.next_busy) one.openMore();
            }

            /// One that keeps nothing, and whose maker made none since the last opening, is asked no more until it makes another:
            /// not at the idle turn either, so the memory of its list, eight bytes for each it once kept, goes here. (A slice that
            /// ended what an older collection found had each storage forget what its maker had made by then: at the next opening
            /// that was too few to keep any for, and so at every one after it. A page that sent each of its new elements an
            /// event asked the heap for all of them; GitHub #947.)
            pub fn close(self: *Busy) void {
                var at = self.first;
                while (at) |one| {
                    at = one.next_busy;
                    one.close();
                    if (one.waiting() == 0 and one.made == 0) one.letGo();
                }
            }

            /// `close` before `openMore`: one that keeps nothing yet, and has room, may be left some then.
            pub fn closeForNow(self: *Busy) void {
                var at = self.first;
                while (at) |one| {
                    at = one.next_busy;
                    one.close();
                    if (one.waiting() == 0 and one.made == 0 and one.room_after == 0) one.letGo();
                }
            }

            pub fn letGo(self: *Busy) void {
                while (self.first) |one| one.letGo();
            }

            /// What was not taken since the last safe point goes back to the heap, whoever's it is.
            pub fn giveBack(self: *Busy) void {
                var at = self.first;
                while (at) |one| {
                    at = one.next_busy;
                    one.giveBack();
                    if (one.made == 0) one.letGo();
                }
            }

            /// `giveBack` for one that opens each of them when the first of its dead comes, which it may not: what came at the
            /// safe point under way waits for that (`restCame`), and what the next period begins with (`tookNearlyAll`), once. One
            /// that this safe point opened has what it left alone.
            pub fn giveBackOld(self: *Busy) void {
                var at = self.first;
                while (at) |one| {
                    at = one.next_busy;
                    if (one.opened and one.made == 0) continue;
                    if (!one.spared and (one.restCame() or one.tookNearlyAll())) {
                        one.spared = true;
                        continue;
                    }
                    one.giveBack();
                    if (one.made == 0) one.letGo();
                }
            }

            /// A collection is over, a young or a full one, and what it found dead has left here what it leaves. One of these that
            /// nobody took from or left any in for `unused_most` of them gives the heap all it has: a page that makes such nodes
            /// no more has no other safe point that would ask. How many its maker made stands, for when those die.
            pub fn collectionOver(self: *Busy) void {
                var at = self.first;
                while (at) |one| {
                    at = one.next_busy;
                    if (!one.unused() or one.waiting() == 0) continue;
                    one.unused_for = 0;
                    one.giveBack();
                    if (one.made == 0) one.letGo();
                }
            }

            fn join(self: *Busy, one: *Self) void {
                one.is_busy = true;
                one.previous_busy = null;
                one.next_busy = self.first;
                if (self.first) |first| first.previous_busy = one;
                self.first = one;
            }

            fn leave(self: *Busy, one: *Self) void {
                if (one.next_busy) |next| next.previous_busy = one.previous_busy;
                if (one.previous_busy) |previous| previous.next_busy = one.next_busy else self.first = one.next_busy;
                one.is_busy = false;
            }
        };

        /// None is issued before this much of its type was freed after it: the quarantine's least age, a quarter of its cap.
        pub const least_age_bytes = 128 * 1024;
        pub const least_age_count = 512;
        pub const run_length = 16;

        const nothing: [run_length]Stored = undefined;

        /// Putting them in order takes 15 instructions a block, and lasts for several collections.
        pub const order_every = 8;
        /// How many neighbours are looked at to say whether it would help.
        const looked_at = 64;

        pub fn init(allocator: std.mem.Allocator, slab: *SlabAllocator, vtable: Kind.Of) Self {
            if (Kind.Of == *const VTable) invariant.assert((vtable.counted != null) == Kind.nodes, @src());
            // The slab's generations start at the heap's random seed and are never shown to script.
            const of_type: u64 = if (Kind.Of == *const VTable) @intFromPtr(vtable) else 0;
            const seed = (slab.generationNow() ^ of_type) *% 0x9E3779B97F4A7C15;
            return .{ .allocator = allocator, .slab = slab, .vtable = vtable, .draw = seed | 1 };
        }

        /// How many are never issued: the newest ones.
        pub fn leastAge(self: *const Self) u32 {
            return @intCast(@max(least_age_count, least_age_bytes / Kind.bytesOf(self.vtable)));
        }

        /// How many collections in a row what waits stays through with nobody using it. The engine may follow one that found
        /// them with another at once, a young one with a full one, and a page does other things between two renders; the memory
        /// of the garbage that eight take to come is more than what waits.
        pub const unused_most = 8;

        /// Whether nobody used it for the last `unused_most` times that this was asked. What it has now does not say: a page
        /// that draws the same rows again and again leaves it as it was each time.
        fn unused(self: *Self) bool {
            if (self.used) {
                self.used = false;
                self.unused_for = 0;
                return false;
            }
            self.unused_for += @intFromBool(self.unused_for < unused_most);
            return self.unused_for == unused_most;
        }

        /// How many wait, for tests and reports.
        pub fn waiting(self: *const Self) usize {
            return self.issuable() + (self.dead.items.len - self.newest);
        }

        /// Storage an object of the type is made in: `allocWithState`'s answer, its State zero, under a new generation. Null
        /// when there is none: the heap's is the caller's to ask for.
        pub inline fn take(self: *Self, comptime StateType: type) ?Kind.Object {
            if (self.left == 0) {
                // Nothing waits, as for most of what a page makes and keeps: one more is counted.
                if (self.is_busy and !self.has_next) {
                    self.made +|= 1;
                    return null;
                }
                if (!self.startNext()) return null;
            }
            // There is one: `startNext` begins a whole run.
            self.left -%= 1;
            const one = self.now[self.left];
            // The lines of the one issued a run from now.
            Kind.ask(self.next[self.left], StateType);
            return Kind.issue(one, self.vtable, StateType, self.generations +% self.left, self.reads_zero);
        }

        /// The run that was to follow is the one under way, and another is to follow it. False when there is none. The first
        /// object since it left the list of the busy ones asks here: nothing waits in one that did.
        noinline fn startNext(self: *Self) bool {
            if (!self.is_busy) if (self.busy) |busy| busy.join(self);
            self.used = true;
            if (!self.has_next) {
                self.made +|= 1;
                return false;
            }
            self.made +|= run_length;
            self.now = self.next;
            self.left = run_length;
            if (Kind.Of == *const VTable) self.generations = self.slab.takeGenerations(run_length);
            self.setNext();
            // The last run: more are asked for while it is issued.
            if (!self.has_next) if (self.busy) |busy| busy.wake();
            return true;
        }

        fn setNext(self: *Self) void {
            const run = self.runs.pop();
            self.has_next = run != null;
            if (run) |place| self.next = self.dead.items.ptr + place * run_length;
        }

        /// A number below `count`, which is not 0.
        fn drawBelow(self: *Self, count: usize) usize {
            self.draw ^= self.draw << 13;
            self.draw ^= self.draw >> 7;
            self.draw ^= self.draw << 17;
            return @intCast((self.draw >> 32) * @as(u64, count) >> 32);
        }

        /// `count` objects are about to be freed, some of this type and this maker: what was not taken since the last time goes
        /// back to the heap, and up to as many as the maker made since then may stay (`keep`), until `close`.
        pub fn open(self: *Self, count: usize) void {
            if (self.opened and self.made == 0) return self.openAgain(count);
            self.opened = true;
            if (self.openWithRest(count)) return;
            const made = self.made;
            const carried = self.carryOrGiveBack();
            self.since_ordered +|= 1;
            self.may_order = self.since_ordered >= order_every;
            const room: u32 = @intCast(@min(made, count));
            self.begin();
            self.owed = made;
            // All of so few would be too young to issue before the next time.
            if (room + carried <= self.leastAge()) return self.giveBack();
            // Nobody would find again what it kept.
            if (@import("builtin").mode == .debug) invariant.assert(self.is_busy or self.busy == null, @src());
            // Without memory for more, those carried wait on.
            self.dead.ensureTotalCapacity(self.allocator, room + carried) catch return;
            self.giveRoom(room);
        }

        /// Whether the maker took nearly all that could be issued, and so wants as many again: those that it could not take yet are
        /// the oldest of the period that begins. (Not where the last safe point had to put what it left in order: these were too young
        /// for that, and lie as far apart as the others did.)
        fn tookNearlyAll(self: *const Self) bool {
            return self.made > self.leastAge() and self.issuable() * few <= self.made and self.since_ordered != 0;
        }

        /// A period is over: how many of those that wait stay, the oldest of the next one, or 0, and all go back to the heap.
        fn carryOrGiveBack(self: *Self) u32 {
            const carried = if (self.tookNearlyAll()) self.carryNewest() else 0;
            if (carried == 0) self.giveBack();
            return carried;
        }

        /// `open` for the dead of a younger collection, at the safe point that has just freed an older one's: the maker made nothing
        /// between the two, and what it made before them is what both leave. Where a page's calls all fail, or script runs on
        /// without one, two collections come before any safe point, and the second opening gave the heap all that the first one's had
        /// left: a page that tried `document.createElement('1')` 5,000 times asked the heap for every exception (GitHub #928).
        fn openAgain(self: *Self, count: usize) void {
            // (The older one's may have been fewer than their room: `count` is that of all that died.)
            self.owed += self.room;
            self.room = 0;
            const room: u32 = @intCast(@min(self.owed, count));
            if (room == 0 or self.waiting() + room <= self.leastAge()) return;
            if (@import("builtin").mode == .debug) invariant.assert(self.is_busy or self.busy == null, @src());
            // Without memory for more, what waits waits on.
            if (!self.gather(room)) return;
            self.giveRoom(room);
        }

        /// The slice under way may leave `room` of what the maker is owed.
        fn giveRoom(self: *Self, room: u32) void {
            self.owed -= room;
            self.room = room;
            self.room_after = 0;
            self.reads_zero = self.slab.standingHeap().freesToZero();
        }

        /// Another slice of the safe point `open` began is about to free objects its collection found dead: they join the
        /// others, as far as that one's room goes.
        pub fn openMore(self: *Self) void {
            self.opened = true;
            self.room = self.room_after;
            if (self.made == self.stood_at) return;
            self.stood_at = self.made;
            self.stood = @intCast(self.waiting());
            self.spared = false;
        }

        /// Another period of the maker's begins: it made none yet, and what waits was there before it.
        inline fn begin(self: *Self) void {
            self.made = 0;
            self.stood_at = 0;
            self.stood = 0;
            self.spared = false;
            self.owed = 0;
        }

        /// Whether most of what waits came at the safe point under way, and is no more than what the maker made since the last
        /// opening, but for the few that the two may be apart.
        fn restCame(self: *const Self) bool {
            const waits = self.waiting();
            return self.made != 0 and self.made == self.stood_at and (waits -| self.stood) * 2 > waits and waits <= @as(usize, self.made) + self.made / few + self.leastAge();
        }

        /// `open` or `openFor` where the rest of the collection before has just ended (`restCame`): it stays, and up to `count`
        /// more, as many in all as the maker made since the last opening. False, and nothing done, elsewhere.
        fn openWithRest(self: *Self, count: usize) bool {
            if (!self.restCame()) return false;
            const more: u32 = @intCast(self.made -| self.waiting());
            const room: u32 = @intCast(@min(more, count));
            if (!self.gather(room)) return false;
            self.since_ordered +|= 1;
            self.may_order = self.since_ordered >= order_every;
            self.begin();
            self.owed = more;
            self.giveRoom(room);
            return true;
        }

        /// All that wait lie one after another, the newest last, in a list with room for `room` more: which of them may be issued
        /// `close` says. False, and nothing changed, without memory for the list.
        fn gather(self: *Self, room: u32) bool {
            var all: std.ArrayListUnmanaged(Stored) = .empty;
            all.ensureTotalCapacityPrecise(self.allocator, self.waiting() + room) catch return false;
            for (self.runs.items) |run| all.appendSliceAssumeCapacity(self.dead.items[run * run_length ..][0..run_length]);
            if (self.has_next) all.appendSliceAssumeCapacity(self.next[0..run_length]);
            all.appendSliceAssumeCapacity(self.now[0..self.left]);
            all.appendSliceAssumeCapacity(self.dead.items[self.newest..]);
            self.dead.deinit(self.allocator);
            self.dead = all;
            self.newest = 0;
            self.runs.clearRetainingCapacity();
            self.has_next = false;
            self.left = 0;
            return true;
        }

        /// `open` of a document's nodes: `dead` died that script held, and with what hung from them no more than `most`. The
        /// maker is the page, which may be in the middle of its next ones (the file's comment, "WHEN IT GOES").
        pub fn openFor(self: *Self, dead: usize, most: usize) void {
            if (dead *| few < self.waiting()) return self.openMore();
            if (self.openWithRest(most)) return;
            const made = self.made;
            const carried = self.carryOrGiveBack();
            self.since_ordered +|= 1;
            self.may_order = self.since_ordered >= order_every;
            const room: u32 = @intCast(@min(made, most));
            self.begin();
            if (room + carried <= self.leastAge()) return self.giveBack();
            // Without memory for more, those carried wait on.
            self.dead.ensureTotalCapacity(self.allocator, room + carried) catch return;
            self.room = room;
            self.room_after = 0;
            self.reads_zero = self.slab.standingHeap().freesToZero();
        }

        /// A few are fewer than one in so many.
        const few = 8;

        /// How many wait that may be issued: all but the newest.
        fn issuable(self: *const Self) usize {
            return (self.runs.items.len + @intFromBool(self.has_next)) * run_length + self.left;
        }

        /// The newest are the oldest of the period that begins, and the few beside them that were not taken go. How many those are.
        fn carryNewest(self: *Self) u32 {
            self.giveBackIssuable();
            const waits = self.dead.items[self.newest..];
            std.mem.copyForwards(Stored, self.dead.items[0..waits.len], waits);
            self.dead.items.len = waits.len;
            self.newest = 0;
            self.room_after = 0;
            return @intCast(waits.len);
        }

        /// `inst`, of this type and torn down, stays here; false when its storage has to go back to the heap.
        pub inline fn keep(self: *Self, inst: Kind.Object) bool {
            if (self.room == 0) return false;
            self.room -= 1;
            if (@import("builtin").mode == .debug) invariant.assert(Kind.is(inst, self.vtable), @src());
            self.dead.appendAssumeCapacity(Kind.rest(inst, self.slab.standingHeap(), self.vtable));
            return true;
        }

        /// `keep`, for one after another with nothing else done to the storage meanwhile: what does not change is held by the
        /// caller, until `kept` is told.
        pub const Keeper = struct {
            /// Where the first one goes, and the next: how many there are is what lies between.
            first: [*]Stored,
            next: [*]Stored,
            /// For how many there is room, all of them: no turn counts it down.
            room: u32,
            vtable: *const VTable,
            engine: *heap.Engine,

            /// `inst`, of this type and torn down. Only while there is `room`.
            pub inline fn keep(self: *Keeper, inst: *Instance) void {
                self.put(Kind.rest(inst, self.engine, self.vtable));
            }

            /// `keep` of a node whose State's size is known when Crane is compiled, in a heap that `freesToZero`. `state`: it.
            pub inline fn keepOf(self: *Keeper, comptime state_size: usize, node: *align(16) Instance, state: *align(8) [state_size]u8) void {
                SlabAllocator.restZero(node, self.engine, state_size, state);
                self.put(node);
            }

            /// `keep` of an object that is no node, whose State's type is known when Crane is compiled. `state`: its State.
            pub inline fn keepObjectOf(self: *Keeper, comptime StateType: type, inst: *Instance, state: *StateType) void {
                self.put(.{ .instance = inst, .block = SlabAllocator.restObjectOf(StateType, inst, self.engine, state) });
            }

            /// There is room: the caller takes no more turns than that (`room`).
            inline fn put(self: *Keeper, one: Stored) void {
                self.next[0] = one;
                self.next += 1;
            }
        };

        pub fn keeper(self: *Self) Keeper {
            const next = self.dead.items.ptr + self.dead.items.len;
            return .{
                .first = next,
                .next = next,
                .room = self.room,
                .vtable = self.vtable,
                .engine = self.slab.standingHeap(),
            };
        }

        pub fn kept(self: *Self, by: Keeper) void {
            const count = by.next - by.first;
            self.dead.items.len += count;
            self.room -= @intCast(count);
        }

        /// The slice's objects are freed: all but the newest may be issued from here.
        pub fn close(self: *Self) void {
            self.opened = false;
            self.room_after = self.room;
            self.room = 0;
            const whole = (@as(u32, @intCast(self.dead.items.len)) -| self.leastAge()) / run_length;
            const before = self.newest / run_length;
            if (whole > before) {
                // Without memory for their places they wait with the newest, and go back with them.
                const places = self.runs.addManyAsSlice(self.allocator, whole - before) catch return;
                // The last place is the next to go: a draw says which run is there, and they go backwards from it, and
                // from the last run on to the one after it.
                const turned = self.drawBelow(places.len);
                for (places[0 .. places.len - turned], before + turned..) |*place, run| place.* = @intCast(run);
                for (places[places.len - turned ..], before..) |*place, run| place.* = @intCast(run);
                self.newest = whole * run_length;
                self.used = true;
                self.putInOrder(self.dead.items[before * run_length .. self.newest]);
            }
            if (!self.has_next) self.setNext();
        }

        /// `waits`, which may be issued from here, in the order of their addresses, when most of them are not and it is time.
        fn putInOrder(self: *Self, waits: []Stored) void {
            if (!self.may_order or waits.len < 2 * looked_at or mostlySideBySide(waits)) return;
            self.since_ordered = 0;
            inline for (0..Kind.columns) |column| self.order(waits, column);
        }

        /// Whether, of `looked_at` neighbours taken evenly, seven in eight are on one page of memory or on two that meet.
        fn mostlySideBySide(waits: []const Stored) bool {
            const page = 4096;
            const step = waits.len / looked_at;
            var beside: usize = 0;
            for (0..looked_at) |i| {
                var near = true;
                inline for (0..Kind.columns) |column| near = near and Kind.address(waits[i * step], column) -% Kind.address(waits[i * step + 1], column) +% page < 2 * page;
                beside += @intFromBool(near);
            }
            return beside * 8 >= looked_at * 7;
        }

        /// One column of `waits` in ascending order: a bit for each place a block can begin at, set, and read off. As it was,
        /// without memory for the bits, and where the blocks are so far apart that there would be more of those than of blocks.
        fn order(self: *Self, waits: []Stored, comptime column: usize) void {
            const place = heap.classes.natural_alignment;
            var low: usize = std.math.maxInt(usize);
            var high: usize = 0;
            for (waits) |one| {
                low = @min(low, Kind.address(one, column));
                high = @max(high, Kind.address(one, column));
            }
            const words = (high - low) / (place * 64) + 1;
            if (words > waits.len) return;
            const found = self.allocator.alloc(u64, words) catch return;
            defer self.allocator.free(found);
            @memset(found, 0);
            for (waits) |one| {
                const at = (Kind.address(one, column) - low) / place;
                found[at / 64] |= @as(u64, 1) << @intCast(at % 64);
            }
            var to: usize = 0;
            for (found, 0..) |word, i| {
                var bits = word;
                while (bits != 0) : (bits &= bits - 1) {
                    Kind.put(&waits[to], column, low + (i * 64 + @ctz(bits)) * place);
                    to += 1;
                }
            }
            // Fewer: one block waited twice.
            invariant.assert(to == waits.len, @src());
        }

        /// All of it goes back to the heap, and the list with it: no safe point has to do with it until its maker makes another,
        /// and what it made before leaves nothing here.
        pub fn letGo(self: *Self) void {
            self.giveBack();
            self.dead.clearAndFree(self.allocator);
            self.room = 0;
            self.begin();
            if (self.is_busy) self.busy.?.leave(self);
            self.runs.clearAndFree(self.allocator);
        }

        fn giveBack(self: *Self) void {
            self.freeAll(self.dead.items[self.newest..]);
            self.giveBackIssuable();
            self.dead.clearRetainingCapacity();
            self.newest = 0;
            self.room_after = 0;
        }

        /// `giveBack` of all but the newest, which stay where they are.
        fn giveBackIssuable(self: *Self) void {
            for (self.runs.items) |run| self.freeAll(self.dead.items[run * run_length ..][0..run_length]);
            if (self.has_next) self.freeAll(self.next[0..run_length]);
            self.freeAll(self.now[0..self.left]);
            self.runs.clearRetainingCapacity();
            self.has_next = false;
            self.left = 0;
        }

        fn freeAll(self: *Self, waited: []const Stored) void {
            // Before the list below, which a checked build fills.
            if (waited.len == 0) return;
            var at: usize = 0;
            var some: [64]Kind.Object = undefined;
            while (at < waited.len) {
                const n = @min(some.len, waited.len - at);
                for (waited[at..][0..n], some[0..n]) |one, *inst| inst.* = Kind.endRest(one, self.vtable);
                Kind.free(self.slab, some[0..n]);
                at += n;
            }
        }
    };
}

/// What a Browser's dead nodes leave for its next ones: their storage, which their documents keep, and the blocks that they had
/// beside their own. A safe point opens and closes the two together.
pub const DeadOfNodes = struct {
    nodes: DeadStorage.Busy = .{},
    blocks: DeadBlocks.Busy = .{},
    /// Room was made for what the newest collection found dead.
    opened: bool = false,

    pub fn openFor(self: *DeadOfNodes, dead: usize, most: usize) void {
        self.opened = true;
        self.nodes.openFor(dead, most);
        self.blocks.openFor(dead, most);
    }

    pub fn openMore(self: *DeadOfNodes) void {
        self.nodes.openMore();
        self.blocks.openMore();
    }

    pub fn close(self: *DeadOfNodes) void {
        self.nodes.close();
        self.blocks.close();
    }

    pub fn closeForNow(self: *DeadOfNodes) void {
        self.nodes.closeForNow();
        self.blocks.closeForNow();
    }

    pub fn letGo(self: *DeadOfNodes) void {
        self.nodes.letGo();
        self.blocks.letGo();
    }

    pub fn collectionOver(self: *DeadOfNodes) void {
        self.opened = false;
        self.nodes.collectionOver();
        self.blocks.collectionOver();
    }
};

// Tests: tests/runtime/node650_dead_storage_test.zig; a document's, tests/html/node650_reused_elements_test.zig.
