//! The storage of dead objects of one type, kept for the next ones of it (GitHub #650).
//!
//! A page that makes and drops elements in a loop - a list drawn again for each message, a measurement, a test - gives the
//! heap two blocks for every element a collection finds dead and asks for two like them for the next. Birth, free and
//! the passage through the quarantine were 750 of the 2,551 instructions of `document.createElement('div')` with its
//! death. Here the two blocks stay with who made the object, up to as many as it made since the last such safe point,
//! and its next one is written into a pair of them.
//!
//! WHAT A WAITING PAIR IS TO ANYONE ELSE. Freed. Its slot reads generation 0 and its words and its State read what the
//! heap leaves in a freed block (heap.Engine.restPair): zero in production, so that a stale pointer read through it is
//! null; poison where the heap poisons. A free of it is a double free, and is named as one. What was written into it
//! while it waited is found when it is issued (wakePair). It is no live object to a walk, a count or a leak report.
//!
//! WHEN IT IS ISSUED AGAIN. Never while it is one of the newest: `least_age_bytes` of its type have to be freed after it, as
//! the quarantine asks of every block (heap/root.zig), and no fewer than `least_age_pairs`. Past that a draw says which goes,
//! so what a page frees and makes does not say what it gets. And only as an object of the same type for the same maker: a
//! stale pointer finds an object of its own type, never another's bytes under its fields. Reuse of an address by its own
//! type alone is what makes a dangling pointer harmless in P. Akritidis, "Cling: A Memory Allocator to Mitigate Dangling
//! Pointers" (USENIX Security 2010), and what WebKit's isolated heaps do for each type of its DOM (bmalloc IsoHeap,
//! WTF_MAKE_TZONE_OR_ISO_ALLOCATED); reuse of a counted cell in place, with no trip through the allocator, is S. Ullrich and
//! L. de Moura, "Counting Immutable Beans" (IFL 2019), and A. Reinking and others, "Perceus: Garbage Free Reference Counting
//! with Reuse" (PLDI 2021). Blink and Gecko give a dead object's block to their sweeper or allocator.
//!
//! A RUN AT A TIME. The draw is among runs of `run_pairs` that died one after another, and a run is issued from its last to
//! its first. A page that makes a hundred thousand elements between two collections writes each into memory it last touched
//! that long ago, and a pair drawn by itself was five reads of main memory that nothing could foresee: 1,400 cycles of an
//! element whose instructions take 700. What the next run is is known a run ahead, so each pair is asked for while the one
//! before it in its place is written (`take`); and objects that died together were mostly made together, side by side, as
//! the next ones are again.
//!
//! SIDE BY SIDE. A collection finds its dead a block of its handles at a time, in the blocks' order: what a page keeps between
//! its elements moves the cuts at each one, a stretch of neighbours only ever gets shorter, and nothing here made it longer.
//! After a second of such a page 64 elements made one after another lay on 53 pages, where 2 hold them; each one's memory was a
//! page the processor had to look up and could not foresee. So when most neighbours are apart, one safe point in eight puts
//! what may be issued back into the order of its addresses (`putInOrder`), the slots and the States each by themselves: a
//! block that waits has no partner yet. PartitionAlloc sorts a span's free slots so, by a bit for each (Chromium's
//! partition_page.cc, SlotSpanMetadata::SortFreelist).
//!
//! WHEN IT GOES. What the maker did not take by its next such safe point goes back to the heap there (`open`), and all of
//! it when the maker lets go (`letGo`).
//!
//! On the thread its objects are made on.

const std = @import("std");
const invariant = @import("invariant");
const Instance = @import("instance.zig").Instance;
const VTable = @import("instance.zig").VTable;
const SlabAllocator = @import("slab_allocator.zig").SlabAllocator;

pub const DeadStorage = struct {
    allocator: std.mem.Allocator,
    slab: *SlabAllocator,
    /// The one type of the objects whose storage this is.
    vtable: *const VTable,
    /// OWNED. Whole runs from the first on may be issued; those from `newest` on may not.
    pairs: std.ArrayListUnmanaged(Pair) = .empty,
    newest: u32 = 0,
    /// The run under way, `left` of its pairs still to be issued, and the one after it: the same one again when there is
    /// none (`next_is_drawn`). Runs of `pairs`, or of nothing while `left` is 0 and none is drawn.
    now: [*]const Pair = &nothing,
    next: [*]const Pair = &nothing,
    left: u32 = 0,
    next_is_drawn: bool = false,
    /// The runs a draw is among, by their place in `pairs`, `among` of them, and how many before them none is of yet.
    window: [drawn_among]u32 = undefined,
    among: u32 = 0,
    undrawn: u32 = 0,
    /// How many more the safe point under way may leave here.
    room: u32 = 0,
    /// How many objects the maker made since the last one.
    made: u32 = 0,
    /// How many safe points since one put the pairs in order.
    since_ordered: u8 = order_every,
    /// xorshift64's state; never 0.
    draw: u64,

    const Pair = struct {
        instance: *Instance,
        /// The State's block, from its first byte (SlabAllocator.rest).
        block: [*]align(16) u8,
    };

    /// No pair is issued before this much of its type was freed after it: the quarantine's least age, a quarter of its cap.
    pub const least_age_bytes = 128 * 1024;
    pub const least_age_pairs = 512;
    /// The draw is among this many runs, the newest that may go: enough that a page cannot say which, few enough to be near in
    /// the cache.
    const drawn_among = 64;
    pub const run_pairs = 16;

    const nothing: [run_pairs]Pair = undefined;

    /// Putting them in order takes 30 instructions a pair, and lasts for several collections.
    pub const order_every = 8;
    /// How many neighbours are looked at to say whether it would help.
    const looked_at = 64;

    pub fn init(allocator: std.mem.Allocator, slab: *SlabAllocator, vtable: *const VTable) DeadStorage {
        // The slab's generations start at the heap's random seed and are never shown to script.
        const seed = (slab.generationNow() ^ @intFromPtr(vtable)) *% 0x9E3779B97F4A7C15;
        return .{ .allocator = allocator, .slab = slab, .vtable = vtable, .draw = seed | 1 };
    }

    /// How many pairs are never issued: the newest ones.
    pub fn leastAge(self: *const DeadStorage) u32 {
        const bytes = SlabAllocator.slot_bytes + SlabAllocator.stateBlockBytes(self.vtable);
        return @intCast(@max(least_age_pairs, least_age_bytes / bytes));
    }

    /// Pairs waiting, for tests and reports.
    pub fn waiting(self: *const DeadStorage) usize {
        return (self.undrawn + self.among + @intFromBool(self.next_is_drawn)) * run_pairs + self.left + (self.pairs.items.len - self.newest);
    }

    /// Storage an object of the type is made in: `allocWithState`'s answer, its State zero, under a new generation. Null
    /// when there is none: the heap's is the caller's to ask for.
    pub inline fn take(self: *DeadStorage, comptime StateType: type) ?*Instance {
        self.made +|= 1;
        if (self.left == 0 and !self.startNext()) return null;
        self.left -= 1;
        const pair = self.now[self.left];
        // The pair issued a run from now: its slot, and the lines of its State.
        const ahead = self.next[self.left];
        @prefetch(ahead.instance, .{ .rw = .write });
        inline for (0..(@sizeOf(StateType) - 1) / line + 1) |i| @prefetch(ahead.block + i * line, .{ .rw = .write });
        @prefetch(ahead.block + @sizeOf(StateType) - 1, .{ .rw = .write });
        self.slab.issueAgain(pair.instance, self.vtable, StateType, pair.block);
        return pair.instance;
    }

    /// The least a cache line is on the processors Crane is built for.
    const line = 64;

    /// The run drawn before is the one under way, and another is drawn to follow it. False when there is none.
    noinline fn startNext(self: *DeadStorage) bool {
        if (!self.next_is_drawn) return false;
        self.now = self.next;
        self.left = run_pairs;
        self.drawNext();
        return true;
    }

    fn drawNext(self: *DeadStorage) void {
        self.next_is_drawn = self.among != 0;
        if (self.among == 0) return;
        self.draw ^= self.draw << 13;
        self.draw ^= self.draw >> 7;
        self.draw ^= self.draw << 17;
        const drawn = &self.window[@intCast((self.draw >> 32) * self.among >> 32)];
        self.next = self.pairs.items.ptr + drawn.* * run_pairs;
        // The next older one is in its place among those of the draw, while there is one.
        if (self.undrawn != 0) {
            self.undrawn -= 1;
            drawn.* = self.undrawn;
        } else {
            self.among -= 1;
            drawn.* = self.window[self.among];
        }
    }

    /// `dead` objects are about to be freed, some of this type and this maker: what was not taken since the last time goes
    /// back to the heap, and up to as many as the maker made since then may stay (`keep`), until `close`.
    pub fn open(self: *DeadStorage, dead: usize) void {
        self.giveBack();
        const room: u32 = @intCast(@min(self.made, dead));
        self.made = 0;
        // All of so few would be too young to issue before the next time.
        if (room <= self.leastAge()) return;
        self.pairs.ensureTotalCapacity(self.allocator, room) catch return;
        self.room = room;
    }

    /// `inst`, of this type and torn down, stays here; false when its storage has to go back to the heap.
    pub inline fn keep(self: *DeadStorage, inst: *Instance) bool {
        if (self.room == 0) return false;
        self.room -= 1;
        if (@import("builtin").mode == .debug) invariant.assert(inst.vtable == self.vtable, @src());
        self.pairs.appendAssumeCapacity(.{ .instance = inst, .block = SlabAllocator.rest(inst) });
        return true;
    }

    /// `keep`, for one after another with nothing else done to the storage meanwhile: what does not change is held by the
    /// caller, until `kept` is told.
    pub const Keeper = struct {
        next: [*]Pair,
        room: u32,
        size: usize,
        engine: *@import("heap/root.zig").Engine,

        /// `inst`, a node of this type and torn down, whose State is at `state`.
        pub inline fn keepNode(self: *Keeper, inst: *Instance, state: [*]align(16) u8) void {
            SlabAllocator.restWith(inst, self.engine, state[0..self.size]);
            self.next[0] = .{ .instance = inst, .block = state };
            self.next += 1;
            self.room -= 1;
        }
    };

    /// For nodes: their State's block has no head.
    pub fn keeper(self: *DeadStorage) Keeper {
        invariant.assert(self.vtable.counted != null, @src());
        return .{
            .next = self.pairs.items.ptr + self.pairs.items.len,
            .room = self.room,
            .size = self.vtable.state_size,
            .engine = self.slab.standingHeap(),
        };
    }

    pub fn kept(self: *DeadStorage, by: Keeper) void {
        self.pairs.items.len += self.room - by.room;
        self.room = by.room;
    }

    /// The objects are freed: all but the newest may be issued from here.
    pub fn close(self: *DeadStorage) void {
        self.room = 0;
        const runs = (@as(u32, @intCast(self.pairs.items.len)) -| self.leastAge()) / run_pairs;
        self.newest = runs * run_pairs;
        self.putInOrder(self.pairs.items[0..self.newest]);
        self.among = @min(runs, drawn_among);
        self.undrawn = runs - self.among;
        for (self.window[0..self.among], self.undrawn..) |*place, run| place.* = @intCast(run);
        self.left = 0;
        self.drawNext();
    }

    /// `pairs`, which may be issued from here, in the order of their addresses, when most of them are not and it is time: the
    /// slots in theirs and the States' blocks in theirs, for any of the one goes with any of the other.
    fn putInOrder(self: *DeadStorage, pairs: []Pair) void {
        self.since_ordered +|= 1;
        if (self.since_ordered <= order_every or pairs.len < 2 * looked_at or mostlySideBySide(pairs)) return;
        self.since_ordered = 1;
        self.orderColumn(pairs, "instance");
        self.orderColumn(pairs, "block");
    }

    /// Whether, of `looked_at` neighbours taken evenly, seven in eight are on one page of memory or on two that meet.
    fn mostlySideBySide(pairs: []const Pair) bool {
        const page = 4096;
        const step = pairs.len / looked_at;
        var beside: usize = 0;
        for (0..looked_at) |i| {
            const one = pairs[i * step];
            const next = pairs[i * step + 1];
            const slots = @intFromPtr(one.instance) -% @intFromPtr(next.instance) +% page;
            const blocks = @intFromPtr(one.block) -% @intFromPtr(next.block) +% page;
            beside += @intFromBool(slots < 2 * page and blocks < 2 * page);
        }
        return beside * 8 >= looked_at * 7;
    }

    /// One column of `pairs` in ascending order: a bit for each place a block can begin at, set, and read off. As it was,
    /// without memory for the bits, and where the blocks are so far apart that there would be more of those than of pairs.
    fn orderColumn(self: *DeadStorage, pairs: []Pair, comptime column: []const u8) void {
        // Every slot and every State's block begins at a multiple of it.
        const place = 16;
        var low: usize = std.math.maxInt(usize);
        var high: usize = 0;
        for (pairs) |pair| {
            const at = @intFromPtr(@field(pair, column));
            low = @min(low, at);
            high = @max(high, at);
        }
        const words = (high - low) / (place * 64) + 1;
        if (words > pairs.len) return;
        const found = self.allocator.alloc(u64, words) catch return;
        defer self.allocator.free(found);
        @memset(found, 0);
        for (pairs) |pair| {
            const at = (@intFromPtr(@field(pair, column)) - low) / place;
            found[at / 64] |= @as(u64, 1) << @intCast(at % 64);
        }
        var to: usize = 0;
        for (found, 0..) |word, i| {
            var bits = word;
            while (bits != 0) : (bits &= bits - 1) {
                @field(pairs[to], column) = @ptrFromInt(low + (i * 64 + @ctz(bits)) * place);
                to += 1;
            }
        }
        // Fewer: one block waited twice.
        invariant.assert(to == pairs.len, @src());
    }

    /// Every pair goes back to the heap, and the list with them.
    pub fn letGo(self: *DeadStorage) void {
        self.giveBack();
        self.pairs.clearAndFree(self.allocator);
    }

    fn giveBack(self: *DeadStorage) void {
        const pairs = self.pairs.items;
        self.freeAll(pairs[self.newest..]);
        self.freeAll(pairs[0 .. self.undrawn * run_pairs]);
        for (self.window[0..self.among]) |run| self.freeAll(pairs[run * run_pairs ..][0..run_pairs]);
        if (self.next_is_drawn) self.freeAll(self.next[0..run_pairs]);
        self.freeAll(self.now[0..self.left]);
        self.pairs.clearRetainingCapacity();
        self.newest = 0;
        self.among = 0;
        self.undrawn = 0;
        self.next_is_drawn = false;
        self.left = 0;
    }

    fn freeAll(self: *DeadStorage, waited: []const Pair) void {
        var at: usize = 0;
        var some: [64]*Instance = undefined;
        while (at < waited.len) {
            const n = @min(some.len, waited.len - at);
            for (waited[at..][0..n], some[0..n]) |pair, *inst| {
                SlabAllocator.endRest(pair.instance, self.vtable, pair.block);
                inst.* = pair.instance;
            }
            SlabAllocator.freeTornDown(some[0..n]);
            at += n;
        }
    }
};

// Tests: tests/runtime/node650_dead_storage_test.zig; a document's, tests/html/node650_reused_elements_test.zig.
