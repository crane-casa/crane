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
//! the quarantine asks of every block (heap/root.zig), and no fewer than `least_age_nodes`. Past that a draw says which goes,
//! so what a page frees and makes does not say what it gets. And only as a node of the same type for the same maker: a
//! stale pointer finds a node of its own type, never another's bytes under its fields. Reuse of an address by its own
//! type alone is what makes a dangling pointer harmless in P. Akritidis, "Cling: A Memory Allocator to Mitigate Dangling
//! Pointers" (USENIX Security 2010), and what WebKit's isolated heaps do for each type of its DOM (bmalloc IsoHeap,
//! WTF_MAKE_TZONE_OR_ISO_ALLOCATED); reuse of a counted cell in place, with no trip through the allocator, is S. Ullrich and
//! L. de Moura, "Counting Immutable Beans" (IFL 2019), and A. Reinking and others, "Perceus: Garbage Free Reference Counting
//! with Reuse" (PLDI 2021). Blink and Gecko give a dead object's block to their sweeper or allocator.
//!
//! A RUN AT A TIME. The draw is among runs of `run_length` that died one after another, and a run is issued from its last to
//! its first. A page that makes a hundred thousand elements between two collections writes each into memory it last touched
//! that long ago, and one drawn by itself was five reads of main memory that nothing could foresee: 1,400 cycles of an
//! element whose instructions take 700. What the next run is is known a run ahead, so each block is asked for while the one
//! before it in its place is written (`take`); and nodes that died together were mostly made together, side by side, as the
//! next ones are again.
//!
//! SIDE BY SIDE. A collection finds its dead a block of its handles at a time, in the blocks' order: what a page keeps between
//! its elements moves the cuts at each one, a stretch of neighbours only ever gets shorter, and nothing here made it longer.
//! After a second of such a page 64 elements made one after another lay on 53 pages, where 2 hold them; each one's memory was a
//! page the processor had to look up and could not foresee. So when most neighbours are apart, one safe point in eight puts
//! what may be issued back into the order of its addresses (`putInOrder`). PartitionAlloc sorts a span's free slots so, by a
//! bit for each (Chromium's partition_page.cc, SlotSpanMetadata::SortFreelist).
//!
//! WHEN IT GOES. What the maker did not take by its next such safe point goes back to the heap there (`open`), and all of
//! it when the maker lets go (`letGo`).
//!
//! On the thread its nodes are made on.

const std = @import("std");
const invariant = @import("invariant");
const Instance = @import("instance.zig").Instance;
const VTable = @import("instance.zig").VTable;
const SlabAllocator = @import("slab_allocator.zig").SlabAllocator;
const heap = @import("heap/root.zig");

pub const DeadStorage = struct {
    allocator: std.mem.Allocator,
    slab: *SlabAllocator,
    /// The one type of the nodes whose storage this is.
    vtable: *const VTable,
    /// OWNED. Whole runs from the first on may be issued; those from `newest` on may not.
    dead: std.ArrayListUnmanaged(Node) = .empty,
    newest: u32 = 0,
    /// The run under way, `left` of its nodes still to be issued, and the one after it: the same one again when there is
    /// none (`next_is_drawn`). Runs of `dead`, or of nothing while `left` is 0 and none is drawn.
    now: [*]const Node = &nothing,
    next: [*]const Node = &nothing,
    left: u32 = 0,
    next_is_drawn: bool = false,
    /// The runs a draw is among, by their place in `dead`, `among` of them, and how many before them none is of yet.
    window: [drawn_among]u32 = undefined,
    among: u32 = 0,
    undrawn: u32 = 0,
    /// How many more the safe point under way may leave here.
    room: u32 = 0,
    /// How many nodes the maker made since the last one.
    made: u32 = 0,
    /// How many safe points since one put them in order.
    since_ordered: u8 = order_every,
    /// xorshift64's state; never 0.
    draw: u64,
    /// The list it is on while a safe point has something to do with it, and its place there. BORROWED: it outlives this one.
    busy: ?*Busy = null,
    is_busy: bool = false,
    next_busy: ?*DeadStorage = null,
    previous_busy: ?*DeadStorage = null,

    /// The storages a safe point has something to do with: whose maker made a node since the last one, or that keep some. A
    /// page may have a thousand makers, and a collection's dead be let go of in many steps: each step asked every maker's
    /// storage, and where a page removed frames that was 1,000,000 instructions a frame.
    pub const Busy = struct {
        first: ?*DeadStorage = null,

        pub fn open(self: *Busy, count: usize) void {
            var at = self.first;
            while (at) |one| : (at = one.next_busy) one.open(count);
        }

        /// One that keeps nothing is asked no more until its maker makes another: not at the idle turn either, so the memory of
        /// its list, eight bytes for each it once kept, goes here.
        pub fn close(self: *Busy) void {
            var at = self.first;
            while (at) |one| {
                at = one.next_busy;
                one.close();
                if (one.waiting() == 0) one.letGo();
            }
        }

        pub fn letGo(self: *Busy) void {
            while (self.first) |one| one.letGo();
        }

        fn join(self: *Busy, one: *DeadStorage) void {
            one.is_busy = true;
            one.previous_busy = null;
            one.next_busy = self.first;
            if (self.first) |first| first.previous_busy = one;
            self.first = one;
        }

        fn leave(self: *Busy, one: *DeadStorage) void {
            if (one.next_busy) |next| next.previous_busy = one.previous_busy;
            if (one.previous_busy) |previous| previous.next_busy = one.next_busy else self.first = one.next_busy;
            one.is_busy = false;
        }
    };

    /// A node that waits: where its block begins (heap.node_head_bytes).
    const Node = *align(16) Instance;

    /// None is issued before this much of its type was freed after it: the quarantine's least age, a quarter of its cap.
    pub const least_age_bytes = 128 * 1024;
    pub const least_age_nodes = 512;
    /// The draw is among this many runs, the newest that may go: enough that a page cannot say which, few enough to be near in
    /// the cache.
    const drawn_among = 64;
    pub const run_length = 16;

    const nothing: [run_length]Node = undefined;

    /// Putting them in order takes 15 instructions a node, and lasts for several collections.
    pub const order_every = 8;
    /// How many neighbours are looked at to say whether it would help.
    const looked_at = 64;

    pub fn init(allocator: std.mem.Allocator, slab: *SlabAllocator, vtable: *const VTable) DeadStorage {
        // A node's: its State is in its own block.
        invariant.assert(vtable.counted != null, @src());
        // The slab's generations start at the heap's random seed and are never shown to script.
        const seed = (slab.generationNow() ^ @intFromPtr(vtable)) *% 0x9E3779B97F4A7C15;
        return .{ .allocator = allocator, .slab = slab, .vtable = vtable, .draw = seed | 1 };
    }

    /// How many are never issued: the newest ones.
    pub fn leastAge(self: *const DeadStorage) u32 {
        return @intCast(@max(least_age_nodes, least_age_bytes / (heap.node_head_bytes + self.vtable.state_size)));
    }

    /// How many wait, for tests and reports.
    pub fn waiting(self: *const DeadStorage) usize {
        return (self.undrawn + self.among + @intFromBool(self.next_is_drawn)) * run_length + self.left + (self.dead.items.len - self.newest);
    }

    /// Storage a node of the type is made in: `allocWithState`'s answer, its State zero, under a new generation. Null
    /// when there is none: the heap's is the caller's to ask for.
    pub inline fn take(self: *DeadStorage, comptime StateType: type) ?*Instance {
        self.made +|= 1;
        if (self.left == 0 and !self.startNext()) return null;
        self.left -= 1;
        const node = self.now[self.left];
        // The lines of the one issued a run from now.
        const ahead: [*]const u8 = @ptrCast(self.next[self.left]);
        const bytes = comptime heap.node_head_bytes + @sizeOf(StateType);
        inline for (0..(bytes - 1) / line + 1) |i| @prefetch(ahead + i * line, .{ .rw = .write });
        @prefetch(ahead + bytes - 1, .{ .rw = .write });
        self.slab.issueAgain(node, self.vtable, StateType);
        return node;
    }

    /// The least a cache line is on the processors Crane is built for.
    const line = 64;

    /// The run drawn before is the one under way, and another is drawn to follow it. False when there is none. The first node
    /// since it left the list of the busy ones asks here: nothing waits in one that did.
    noinline fn startNext(self: *DeadStorage) bool {
        if (!self.is_busy) if (self.busy) |busy| busy.join(self);
        if (!self.next_is_drawn) return false;
        self.now = self.next;
        self.left = run_length;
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
        self.next = self.dead.items.ptr + drawn.* * run_length;
        // The next older one is in its place among those of the draw, while there is one.
        if (self.undrawn != 0) {
            self.undrawn -= 1;
            drawn.* = self.undrawn;
        } else {
            self.among -= 1;
            drawn.* = self.window[self.among];
        }
    }

    /// `count` nodes are about to be freed, some of this type and this maker: what was not taken since the last time goes
    /// back to the heap, and up to as many as the maker made since then may stay (`keep`), until `close`.
    pub fn open(self: *DeadStorage, count: usize) void {
        self.giveBack();
        const room: u32 = @intCast(@min(self.made, count));
        self.made = 0;
        // All of so few would be too young to issue before the next time.
        if (room <= self.leastAge()) return;
        self.dead.ensureTotalCapacity(self.allocator, room) catch return;
        self.room = room;
    }

    /// `node`, of this type and torn down, stays here; false when its storage has to go back to the heap.
    pub inline fn keep(self: *DeadStorage, node: *Instance) bool {
        if (self.room == 0) return false;
        var one = self.keeper();
        one.keep(@alignCast(node));
        self.kept(one);
        return true;
    }

    /// `keep`, for one after another with nothing else done to the storage meanwhile: what does not change is held by the
    /// caller, until `kept` is told.
    pub const Keeper = struct {
        next: [*]Node,
        room: u32,
        state_size: usize,
        engine: *heap.Engine,

        /// `node`, of this type and torn down. Only while there is `room`.
        pub inline fn keep(self: *Keeper, node: Node) void {
            SlabAllocator.rest(node, self.engine, self.state_size);
            self.put(node);
        }

        /// `keep` where the State's size is known when Crane is compiled, in a heap that `freesToZero`.
        pub inline fn keepOf(self: *Keeper, comptime state_size: usize, node: Node) void {
            SlabAllocator.restZero(node, self.engine, state_size);
            self.put(node);
        }

        /// There is room: the caller takes no more turns than that (`room`).
        inline fn put(self: *Keeper, node: Node) void {
            self.next[0] = node;
            self.next += 1;
            self.room -%= 1;
        }
    };

    pub fn keeper(self: *DeadStorage) Keeper {
        return .{
            .next = self.dead.items.ptr + self.dead.items.len,
            .room = self.room,
            .state_size = self.vtable.state_size,
            .engine = self.slab.standingHeap(),
        };
    }

    pub fn kept(self: *DeadStorage, by: Keeper) void {
        self.dead.items.len += self.room - by.room;
        self.room = by.room;
    }

    /// The nodes are freed: all but the newest may be issued from here.
    pub fn close(self: *DeadStorage) void {
        self.room = 0;
        const runs = (@as(u32, @intCast(self.dead.items.len)) -| self.leastAge()) / run_length;
        self.newest = runs * run_length;
        self.putInOrder(self.dead.items[0..self.newest]);
        self.among = @min(runs, drawn_among);
        self.undrawn = runs - self.among;
        for (self.window[0..self.among], self.undrawn..) |*place, run| place.* = @intCast(run);
        self.left = 0;
        self.drawNext();
    }

    /// `nodes`, which may be issued from here, in the order of their addresses, when most of them are not and it is time.
    fn putInOrder(self: *DeadStorage, nodes: []Node) void {
        self.since_ordered +|= 1;
        if (self.since_ordered <= order_every or nodes.len < 2 * looked_at or mostlySideBySide(nodes)) return;
        self.since_ordered = 1;
        self.order(nodes);
    }

    /// Whether, of `looked_at` neighbours taken evenly, seven in eight are on one page of memory or on two that meet.
    fn mostlySideBySide(nodes: []const Node) bool {
        const page = 4096;
        const step = nodes.len / looked_at;
        var beside: usize = 0;
        for (0..looked_at) |i| {
            const apart = @intFromPtr(nodes[i * step]) -% @intFromPtr(nodes[i * step + 1]) +% page;
            beside += @intFromBool(apart < 2 * page);
        }
        return beside * 8 >= looked_at * 7;
    }

    /// `nodes` in ascending order: a bit for each place a block can begin at, set, and read off. As it was, without memory
    /// for the bits, and where the blocks are so far apart that there would be more of those than of nodes.
    fn order(self: *DeadStorage, nodes: []Node) void {
        const place = heap.classes.natural_alignment;
        var low: usize = std.math.maxInt(usize);
        var high: usize = 0;
        for (nodes) |node| {
            low = @min(low, @intFromPtr(node));
            high = @max(high, @intFromPtr(node));
        }
        const words = (high - low) / (place * 64) + 1;
        if (words > nodes.len) return;
        const found = self.allocator.alloc(u64, words) catch return;
        defer self.allocator.free(found);
        @memset(found, 0);
        for (nodes) |node| {
            const at = (@intFromPtr(node) - low) / place;
            found[at / 64] |= @as(u64, 1) << @intCast(at % 64);
        }
        var to: usize = 0;
        for (found, 0..) |word, i| {
            var bits = word;
            while (bits != 0) : (bits &= bits - 1) {
                nodes[to] = @ptrFromInt(low + (i * 64 + @ctz(bits)) * place);
                to += 1;
            }
        }
        // Fewer: one block waited twice.
        invariant.assert(to == nodes.len, @src());
    }

    /// All of it goes back to the heap, and the list with it: no safe point has to do with it until its maker makes another.
    pub fn letGo(self: *DeadStorage) void {
        self.giveBack();
        self.dead.clearAndFree(self.allocator);
        self.room = 0;
        if (self.is_busy) self.busy.?.leave(self);
    }

    fn giveBack(self: *DeadStorage) void {
        const dead = self.dead.items;
        self.freeAll(dead[self.newest..]);
        self.freeAll(dead[0 .. self.undrawn * run_length]);
        for (self.window[0..self.among]) |run| self.freeAll(dead[run * run_length ..][0..run_length]);
        if (self.next_is_drawn) self.freeAll(self.next[0..run_length]);
        self.freeAll(self.now[0..self.left]);
        self.dead.clearRetainingCapacity();
        self.newest = 0;
        self.among = 0;
        self.undrawn = 0;
        self.next_is_drawn = false;
        self.left = 0;
    }

    fn freeAll(self: *DeadStorage, waited: []const Node) void {
        // Before the list below, which a checked build fills.
        if (waited.len == 0) return;
        var at: usize = 0;
        var some: [64]*Instance = undefined;
        while (at < waited.len) {
            const n = @min(some.len, waited.len - at);
            for (waited[at..][0..n], some[0..n]) |node, *inst| {
                SlabAllocator.endRest(node, self.vtable);
                inst.* = node;
            }
            SlabAllocator.freeTornDown(some[0..n]);
            at += n;
        }
    }
};

// Tests: tests/runtime/node650_dead_storage_test.zig; a document's, tests/html/node650_reused_elements_test.zig.
