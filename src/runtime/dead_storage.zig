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
//! the quarantine asks of every block (heap/root.zig), and no fewer than `least_age_pairs`. Past that a draw says which one goes,
//! so what a page frees and makes does not say what it gets. And only as an object of the same type for the same maker: a
//! stale pointer finds an object of its own type, never another's bytes under its fields. Reuse of an address by its own
//! type alone is what makes a dangling pointer harmless in P. Akritidis, "Cling: A Memory Allocator to Mitigate Dangling
//! Pointers" (USENIX Security 2010), and what WebKit's isolated heaps do for each type of its DOM (bmalloc IsoHeap,
//! WTF_MAKE_TZONE_OR_ISO_ALLOCATED); reuse of a counted cell in place, with no trip through the allocator, is S. Ullrich and
//! L. de Moura, "Counting Immutable Beans" (IFL 2019), and A. Reinking and others, "Perceus: Garbage Free Reference Counting
//! with Reuse" (PLDI 2021). Blink and Gecko give a dead object's block to their sweeper or allocator.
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
    /// OWNED. Those before `ready` may be issued, in the order they came but for the draws; those from `newest` on may not.
    /// Between the two: issued already.
    pairs: std.ArrayListUnmanaged(Pair) = .empty,
    ready: u32 = 0,
    newest: u32 = 0,
    /// How many more the safe point under way may leave here.
    room: u32 = 0,
    /// How many objects the maker made since the last one.
    made: u32 = 0,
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
    /// The draw is among this many, the newest that may go: enough that a page cannot say which, few enough to be near in
    /// the cache.
    const drawn_among = 1024;
    /// How many that died one after another go one after another. (Stubbed: each is drawn by itself.)
    pub const run_pairs = 16;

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
        return self.ready + (self.pairs.items.len - self.newest);
    }

    /// Storage an object of the type is made in: `allocWithState`'s answer, its State zero, under a new generation. Null
    /// when there is none: the heap's is the caller's to ask for.
    pub inline fn take(self: *DeadStorage, comptime StateType: type) ?*Instance {
        self.made +|= 1;
        if (self.ready == 0) return null;
        self.draw ^= self.draw << 13;
        self.draw ^= self.draw >> 7;
        self.draw ^= self.draw << 17;
        const among = @min(self.ready, drawn_among);
        const last = self.ready - 1;
        const drawn = last - @as(u32, @intCast((self.draw >> 32) * among >> 32));
        const pairs = self.pairs.items.ptr;
        const pair = pairs[drawn];
        pairs[drawn] = pairs[last];
        self.ready = last;
        self.slab.issueAgain(pair.instance, self.vtable, StateType, pair.block);
        return pair.instance;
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

    /// The objects are freed: all but the newest may be issued from here.
    pub fn close(self: *DeadStorage) void {
        self.room = 0;
        const count: u32 = @intCast(self.pairs.items.len);
        self.ready = count -| self.leastAge();
        self.newest = self.ready;
    }

    /// Every pair goes back to the heap, and the list with them.
    pub fn letGo(self: *DeadStorage) void {
        self.giveBack();
        self.pairs.clearAndFree(self.allocator);
    }

    fn giveBack(self: *DeadStorage) void {
        const pairs = self.pairs.items;
        for ([_][]Pair{ pairs[0..self.ready], pairs[self.newest..] }) |waited| {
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
        self.pairs.clearRetainingCapacity();
        self.ready = 0;
        self.newest = 0;
    }
};

// Tests: tests/runtime/node650_dead_storage_test.zig; a document's, tests/html/node650_reused_elements_test.zig.
