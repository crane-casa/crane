//! The Instance slots of a Browser's platform objects - now an objects-
//! partition bucket of the Browser's heap (lane hard1, allocator-hardening
//! batch A; tmp/plans/allocator-hardening-design.md 7 item 4).
//!
//! A slot is 32 bytes: the 24-byte Instance and its STAMP - the occupant's
//! generation (the low 56 bits) and its lifecycle flags (the high 8,
//! runtime.instance_lifecycle). The slots live in spans of their own bucket,
//! class-stable for the Browser's life: a freed slot is only ever reissued
//! as an Instance of the same Browser (design 3.2).
//!
//! On free the stamp is set dead (its lifecycle flags kept: a teardown still
//! asks whether a freed node's cleanup ran) and the Instance's three words
//! are zeroed (0xdd in a poisoning heap) - where the slab's free list wrote a
//! raw link before (design A7). Reissue checks they still are.
//!
//! One per Browser (runtime.BrowserScope.slab, docs/instances.md). The slot's
//! Browser is found from its address alone (`ownerOf`: browser_heap.heapOf),
//! never from its context, which a teardown may already have freed - valid
//! for every Instance the heap issued, freed or not, until the scope ends.
//! A span of slots is decommitted when empty and idle, never made
//! inaccessible: reading a freed slot's generation is a LEGAL read
//! (`generationOf`), and a decommitted slot reads generation 0, dead.
//!
//! Thread safety: every thread that makes platform objects allocates here -
//! a Browser's thread and each of its workers' (docs/instances.md) - and the
//! heap's objects partition takes its lock. `generationOf` and the
//! lifecycle flags read one slot without it: a holder only ever asks about
//! an object of its own thread, which no other thread frees. But any thread
//! REISSUES a slot once its own thread has freed it, so the stamp is read
//! and written atomically, and a holder reads nothing else of a slot unless
//! the stamp is still the generation it recorded (lane tsanfix1,
//! docs/testing/test-variant-findings-2026-11-02.tsv F2).

const std = @import("std");
const Instance = @import("instance.zig").Instance;
const VTable = @import("instance.zig").VTable;
const heap = @import("heap/root.zig");
const browser_heap = @import("browser_heap.zig");
const invariant = @import("invariant");

/// The Browser's Instance slots. Only ever a field of a runtime.BrowserScope.
pub const SlabAllocator = struct {
    /// A slot: the Instance, then its stamp. `extern` pins `data` at offset
    /// 0, which `asInstance` and `free` rely on.
    const Slot = extern struct {
        data: [24]u8,
        /// The slot's generation (the low 56 bits) and its occupant's
        /// lifecycle flags (the high 8, runtime.instance_lifecycle).
        ///
        /// The generation is the identity of whatever occupies this slot:
        /// stamped from a counter on every issue and set to
        /// `dead_generation` on free, so a holder that recorded the value
        /// when it took the Instance can tell "still mine" from "freed" and
        /// from "reissued to someone else".
        ///
        /// The flags survive the free and are cleared when the slot is
        /// issued again. Atomic (`loadStamp`, `storeStamp`).
        stamp: u64,

        fn loadStamp(self: *const Slot) u64 {
            return @atomicLoad(u64, &self.stamp, .monotonic);
        }

        fn storeStamp(self: *Slot, value: u64) void {
            @atomicStore(u64, &self.stamp, value, .monotonic);
        }

        fn asInstance(self: *Slot) *Instance {
            return @as(*Instance, @ptrCast(self));
        }
    };

    /// The bytes one Instance holds: its slot, the Instance and its stamp
    /// (what a Browser's DOM memory counts for a node's handle,
    /// dom.instance_bridge.storageBytes).
    pub const slot_bytes: usize = @sizeOf(Slot);

    const generation_bits = 56;
    const generation_mask: u64 = (@as(u64, 1) << generation_bits) - 1;

    /// The next generation to stamp; never reused within this Browser. A
    /// Browser's starts at its heap's random seed (runtime.BrowserScope.
    /// reserveHeap): a (pointer, generation) pair held across Browsers
    /// cannot match another Browser's object. Atomic: every thread of the
    /// Browser issues.
    next_generation: u64 = dead_generation + 1,

    /// What `generationOf` reads for a slot that is free (or never issued,
    /// or in a decommitted span).
    pub const dead_generation: u64 = 0;

    fn engine(self: *SlabAllocator) error{OutOfMemory}!*heap.Engine {
        const BrowserScope = @import("browser_scope.zig").BrowserScope;
        const scope: *BrowserScope = @fieldParentPtr("slab", self);
        return scope.heapEngine() catch return error.OutOfMemory;
    }

    /// The slab of the Browser whose heap issued `inst`. Valid for every
    /// Instance `alloc` issued, freed or not, until its scope ends.
    pub fn ownerOf(inst: *const Instance) *SlabAllocator {
        const BrowserScope = @import("browser_scope.zig").BrowserScope;
        return &BrowserScope.ofHeap(browser_heap.heapOf(inst)).slab;
    }

    /// The bytes of a State block before the State: an object that is no node
    /// has the engine's word there (`Instance.engineWord`), at the State's
    /// alignment; a node, whose wrapper is in its own NodeBase, has none.
    inline fn headOf(vtable: *const VTable, alignment: usize) usize {
        return if (vtable.counted != null) 0 else @max(@sizeOf(usize), alignment);
    }

    /// The bytes of an Instance's State block (`headOf` included), for what
    /// counts an object's memory; 0 for one with none.
    pub fn stateBlockBytes(vtable: *const VTable) usize {
        return headOf(vtable, vtable.state_align) + vtable.state_size;
    }

    /// A slot for an Instance with `vtable`, under a generation no earlier
    /// occupant of that address ever carried, with no lifecycle flags. An
    /// object that is no node gets a block for the engine's word alone, and
    /// an empty State after it.
    pub fn alloc(self: *SlabAllocator, vtable: *const VTable) !*Instance {
        const e = try self.engine();
        if (vtable.counted == null) {
            const head = headOf(vtable, vtable.state_align);
            return self.stamped(vtable, try e.allocInstanceWith(.objects, head, @max(vtable.state_align, 1), null, @returnAddress()), head);
        }
        const slot: *Slot = @ptrCast(@alignCast(try e.allocInstance()));
        const generation = @atomicRmw(u64, &self.next_generation, .Add, 1, .monotonic);
        slot.storeStamp(generation & generation_mask);
        const inst = slot.asInstance();
        inst.* = .{
            .vtable = vtable,
            .state = undefined, // Caller will set this
            .ctx = undefined, // Caller will set this
        };
        return inst;
    }

    /// `alloc`, and its State - a `StateType`, ZEROED, made as
    /// ArenaAllocator.create makes one - in one heap call
    /// (heap.Engine.allocInstanceTyped: one lock, not two). What
    /// Instance.init makes.
    pub fn allocWithState(self: *SlabAllocator, vtable: *const VTable, comptime StateType: type) !*Instance {
        // Its type says at compile time whether the object is a node, and so
        // whether its block has a head; the vtable says the same to the free
        // (`headOf`), from the same function (vtable_builder.buildVTable).
        const node = comptime @import("lifetime.zig").countedOf(StateType) != null;
        invariant.assert((vtable.counted != null) == node, @src());
        const head = comptime if (node) 0 else @max(@sizeOf(usize), @alignOf(StateType));
        const size = comptime head + @sizeOf(StateType);
        if (size == 0) {
            const inst = try self.alloc(vtable);
            inst.state = @ptrFromInt(@alignOf(StateType));
            return inst;
        }
        const ArenaAllocator = @import("arena_allocator.zig").ArenaAllocator;
        const target = comptime ArenaAllocator.targetOf(StateType);
        // Past the largest class, a run of spans, or aligned past what every
        // class block is: the call that takes any size.
        if (comptime heap.classes.classOf(size, @alignOf(StateType)) == null or @alignOf(StateType) > heap.classes.natural_alignment) {
            const e = try self.engine();
            return self.stamped(vtable, try e.allocInstanceWith(target, size, @alignOf(StateType), heap.Site.of(StateType), @returnAddress()), head);
        }
        return self.allocSized(target, size, @alignOf(StateType), head, vtable, heap.Site.of(StateType)) orelse error.OutOfMemory;
    }

    /// `allocWithState` for one target, block size (`head` included) and
    /// alignment: the interfaces that share them share the code.
    fn allocSized(self: *SlabAllocator, comptime target: heap.Target, comptime size: usize, comptime alignment: usize, comptime head: usize, vtable: *const VTable, site: *const heap.Site) ?*Instance {
        const e = self.engine() catch return null;
        return self.stamped(vtable, e.allocInstanceTyped(target, size, alignment, site) orelse return null, head);
    }

    /// The Instance of the blocks just issued - its State `head` bytes into
    /// the second - under a generation no earlier occupant of its address
    /// carried.
    inline fn stamped(self: *SlabAllocator, vtable: *const VTable, blocks: heap.Engine.InstanceBlocks, head: usize) *Instance {
        const slot: *Slot = @ptrCast(blocks.slot);
        const generation = @atomicRmw(u64, &self.next_generation, .Add, 1, .monotonic);
        slot.storeStamp(generation & generation_mask);
        const inst = slot.asInstance();
        inst.* = .{
            .vtable = vtable,
            .state = @ptrCast(@alignCast(blocks.state + head)),
            .ctx = undefined, // Caller will set this
        };
        return inst;
    }

    /// `free`, and the State block of `size`/`alignment` it points to, in
    /// one heap call (heap.Engine.freeInstanceWith): runtime.gc.releaseStorage.
    /// Of whichever Browser's slab issued it (`ownerOf`).
    pub fn freeWithState(inst: *Instance, size: usize, alignment: usize) void {
        if (isDead(inst)) return ownerOf(inst).freeSlot(inst);
        const head = headOf(inst.vtable, alignment);
        if (head + size == 0) return ownerOf(inst).freeSlot(inst);
        // An engine object that names the instance would name whatever has its
        // slot next: its wrapper is gone, or let go of, before its storage is
        // (runtime.gc.releaseStorage's callers).
        if (head != 0) invariant.assert(inst.engineWord().* == null, @src());
        const state: [*]u8 = @as([*]u8, @ptrCast(inst.state)) - head;
        const slot: *Slot = @ptrCast(inst);
        slot.storeStamp((slot.loadStamp() & ~generation_mask) | dead_generation);
        heap.Engine.of(browser_heap.heapOf(inst)).freeInstanceWith(@ptrCast(slot), state, head + size, @max(alignment, 1));
    }

    /// `inst` was torn down without its destruction chain
    /// (dom.plain_teardown): its slot reads dead from here, its lifecycle flags
    /// saying, as after the chain, that its teardown ran
    /// (runtime.instance_lifecycle). `freeTornDown` gives its storage back.
    pub inline fn markTornDown(inst: *Instance) void {
        const slot: *Slot = @ptrCast(inst);
        slot.storeStamp((@as(u64, torn_down) << generation_bits) | dead_generation);
    }

    /// `freeWithState` of Instances of one Browser marked torn down, together:
    /// one heap lock for all of them.
    pub fn freeTornDown(instances: []const *Instance) void {
        if (instances.len == 0) return;
        var frees = heap.Engine.of(browser_heap.heapOf(instances[0])).beginInstanceFrees();
        defer frees.end();
        for (instances) |inst| frees.free(@ptrCast(inst), @ptrCast(inst.state), inst.vtable.state_size, inst.vtable.state_align);
    }

    /// `inst`, torn down, keeps its two blocks for the next object of its
    /// type (dead_storage.zig): freed for whoever still names it - its slot
    /// reads dead under a mark no other slot has (`resting`), its words and its
    /// State read as in a freed block. Answers its State's block, for
    /// `issueAgain` or `endRest`.
    pub inline fn rest(inst: *Instance) [*]align(16) u8 {
        const vtable = inst.vtable;
        const head = headOf(vtable, vtable.state_align);
        const block: [*]align(16) u8 = @alignCast(@as([*]u8, @ptrCast(inst.state)) - head);
        restWith(inst, heap.Engine.of(browser_heap.heapOf(inst)), block[0 .. head + vtable.state_size]);
        return block;
    }

    /// `rest` for who has `inst`'s heap and its State's block.
    pub inline fn restWith(inst: *Instance, engine_of_it: *heap.Engine, block: []align(16) u8) void {
        const slot: *Slot = @ptrCast(inst);
        slot.storeStamp((@as(u64, resting) << generation_bits) | dead_generation);
        engine_of_it.restPair(@ptrCast(slot), block);
    }

    /// Whether `inst` stands under `generation`, with the lifecycle flags `flags` and no other: one read of its stamp.
    pub inline fn standsWith(inst: *const Instance, generation: u64, flags: u8) bool {
        const slot: *const Slot = @ptrCast(inst);
        return slot.loadStamp() == (@as(u64, flags) << generation_bits) | generation;
    }

    /// The heap of a Browser that has issued an object.
    pub fn standingHeap(self: *SlabAllocator) *heap.Engine {
        const BrowserScope = @import("browser_scope.zig").BrowserScope;
        const scope: *BrowserScope = @fieldParentPtr("slab", self);
        return scope.existingHeapEngine().?;
    }

    /// `inst`, which rested with `block`, is an object of `vtable` from here,
    /// whose State is a `StateType`: zeroed, and under a generation no earlier
    /// occupant of its address carried, as `allocWithState` makes one.
    pub inline fn issueAgain(self: *SlabAllocator, inst: *Instance, vtable: *const VTable, comptime StateType: type, block: [*]align(16) u8) void {
        const head = comptime if (@import("lifetime.zig").countedOf(StateType) != null) 0 else @max(@sizeOf(usize), @alignOf(StateType));
        if (@import("builtin").mode == .debug) invariant.assert(isResting(inst) and vtable.state_size == @sizeOf(StateType) and head == headOf(vtable, vtable.state_align), @src());
        const slot: *Slot = @ptrCast(inst);
        heap.Engine.of(browser_heap.heapOf(inst)).wakePair(@ptrCast(@alignCast(slot)), head + @sizeOf(StateType), block);
        const generation = @atomicRmw(u64, &self.next_generation, .Add, 1, .monotonic);
        slot.storeStamp(generation & generation_mask);
        inst.* = .{
            .vtable = vtable,
            .state = @ptrCast(@alignCast(block + head)),
            .ctx = undefined, // Caller will set this
        };
    }

    /// `inst`, an object of `vtable` which rested with `block`, waits for no
    /// other: it is as `markTornDown` leaves one, for `freeTornDown`.
    pub fn endRest(inst: *Instance, vtable: *const VTable, block: [*]align(16) u8) void {
        invariant.assert(isResting(inst), @src());
        inst.* = .{ .vtable = vtable, .state = @ptrCast(block + headOf(vtable, vtable.state_align)), .ctx = undefined };
        markTornDown(inst);
    }

    /// Whether `inst`'s storage rests (`rest`).
    pub inline fn isResting(inst: *const Instance) bool {
        const slot: *const Slot = @ptrCast(inst);
        return slot.loadStamp() == (@as(u64, resting) << generation_bits) | dead_generation;
    }

    const torn_down: u8 = @bitCast(@import("instance_lifecycle.zig").LifecycleFlags{ .cleanup_started = true, .cleanup_complete = true });
    /// The lifecycle flags of a resting slot: every one, which no teardown leaves.
    const resting: u8 = 0xff;

    /// Raise the generation counter to at least `seed` (never back).
    pub fn seedGenerations(self: *SlabAllocator, seed: u64) void {
        _ = @atomicRmw(u64, &self.next_generation, .Max, seed, .monotonic);
    }

    /// The generation the next Instance this allocator issues will carry:
    /// every one issued after this reading carries one at or above it, every
    /// one issued before carries one below. An atomic load, for the agent's
    /// callback entry (dom_algorithm.enterCallback), the hottest place that
    /// asks. runtime.gc.DeferredTeardown's fresh rule reads it.
    pub fn generationNow(self: *const SlabAllocator) u64 {
        return @atomicLoad(u64, &self.next_generation, .monotonic);
    }

    /// The generation stamped on the slot holding `inst`, or `dead_generation`
    /// once it has been freed. Valid for every Instance the heap issued. A
    /// holder compares this against the value it read at acquisition.
    pub fn generationOf(inst: *const Instance) u64 {
        const slot: *const Slot = @ptrCast(inst);
        return slot.loadStamp() & generation_mask;
    }

    /// The lifecycle flags of the slot holding `inst` (runtime.instance_lifecycle).
    pub fn lifecycleBitsOf(inst: *const Instance) u8 {
        const slot: *const Slot = @ptrCast(inst);
        return @truncate(slot.loadStamp() >> generation_bits);
    }

    /// Whether the slot of `inst` still holds the instance that had `generation`, with none of the lifecycle flags `without`
    /// (runtime.instance_lifecycle.LifecycleFlags' bits) set of it: one read of the stamp, for a holder that asks both.
    pub inline fn isStill(inst: *const Instance, generation: u64, comptime without: u8) bool {
        const slot: *const Slot = @ptrCast(inst);
        const asked = comptime generation_mask | @as(u64, without) << generation_bits;
        return slot.loadStamp() & asked == generation;
    }

    /// Set the lifecycle flags of the slot holding `inst` - its own thread's
    /// object, which only that thread frees.
    pub fn setLifecycleBits(inst: *const Instance, bits: u8) void {
        const slot: *Slot = @ptrCast(@constCast(inst));
        slot.storeStamp((slot.loadStamp() & generation_mask) | (@as(u64, bits) << generation_bits));
    }

    /// Set the lifecycle flags `set` of the slot holding `inst` and clear
    /// `clear`: one read and one write of its stamp (`setLifecycleBits` of
    /// `lifecycleBitsOf` reads it twice).
    pub inline fn changeLifecycleBits(inst: *const Instance, comptime set: u8, comptime clear: u8) void {
        const slot: *Slot = @ptrCast(@constCast(inst));
        slot.storeStamp((slot.loadStamp() | @as(u64, set) << generation_bits) & ~(@as(u64, clear) << generation_bits));
    }

    /// Free an Instance `alloc` made: its stamp reads dead (its lifecycle flags
    /// stay until the slot is issued again), then the heap takes the slot back
    /// - validated, its Instance words zeroed, held while its task runs - and
    /// the block of an object that is no node. (A node's State block is its
    /// caller's to free: `freeWithState` frees both.)
    pub fn free(self: *SlabAllocator, inst: *Instance) void {
        if (!isDead(inst) and inst.vtable.counted == null) return freeWithState(inst, 0, inst.vtable.state_align);
        self.freeSlot(inst);
    }

    /// Whether the slot holding `inst` is free already. A free asks before it
    /// reads the Instance: its words are zeroed with the slot, its vtable is
    /// null, and the heap is who names a double free (`freeSlot`).
    inline fn isDead(inst: *const Instance) bool {
        return generationOf(inst) == dead_generation;
    }

    /// `free` of the slot alone.
    fn freeSlot(self: *SlabAllocator, inst: *Instance) void {
        const slot: *Slot = @ptrCast(inst);
        const e = self.engine() catch @panic("SlabAllocator.free: an Instance of a scope that never had a heap");
        // Freed, and waiting for the next object of its type (`rest`): the
        // heap has its blocks as issued, and could not say so.
        if (isResting(inst)) return e.namedFreedTwice(@ptrCast(slot));
        slot.storeStamp((slot.loadStamp() & ~generation_mask) | dead_generation);
        e.freeInstance(@ptrCast(slot));
    }

    /// Call `visit(context, instance)` with every Instance this Browser has
    /// issued and not freed, span by span. The enumeration of a Browser's
    /// objects that runtime.OwnState's sweeps and counts walk.
    ///
    /// Only where no other thread makes or frees objects of this Browser
    /// meanwhile (a Browser's end, after every worker has ended; a test).
    /// `visit` may free objects of this allocator, but must not make any: a
    /// slot issued during the walk may or may not be visited.
    pub fn forEachLive(self: *SlabAllocator, context: anytype, comptime visit: fn (@TypeOf(context), *Instance) void) void {
        var it = self.iterateLive();
        while (it.next()) |instance| visit(context, instance);
    }

    /// `forEachLive` as an iterator, under the same rule.
    pub fn iterateLive(self: *SlabAllocator) LiveIterator {
        const BrowserScope = @import("browser_scope.zig").BrowserScope;
        const scope: *BrowserScope = @fieldParentPtr("slab", self);
        const e = scope.existingHeapEngine() orelse return .{ .slots = null };
        return .{ .slots = e.instanceSlots() };
    }

    pub const LiveIterator = struct {
        slots: ?heap.Engine.InstanceSlots,

        pub fn next(it: *LiveIterator) ?*Instance {
            const slots = if (it.slots) |*s| s else return null;
            while (slots.next()) |bytes| {
                const slot: *Slot = @ptrCast(@alignCast(bytes));
                if (slot.loadStamp() & generation_mask == dead_generation) continue;
                return slot.asInstance();
            }
            return null;
        }
    };

    /// Allocation statistics.
    pub fn stats(self: *SlabAllocator) Stats {
        const BrowserScope = @import("browser_scope.zig").BrowserScope;
        const scope: *BrowserScope = @fieldParentPtr("slab", self);
        const e = scope.existingHeapEngine() orelse return .{};
        const counts = e.instanceCounts();
        // Resting storage is no object's (`rest`), though the heap has it as
        // issued.
        var live = counts.live;
        var slots = e.instanceSlots();
        while (slots.next()) |bytes| {
            if (isResting(@ptrCast(@alignCast(bytes)))) live -= 1;
        }
        return .{
            .total_allocated = counts.issued,
            .total_freed = counts.issued - live,
            .currently_allocated = live,
            .peak_allocated = counts.peak,
            .total_capacity = counts.capacity,
        };
    }

    pub const Stats = struct {
        total_allocated: usize = 0,
        total_freed: usize = 0,
        currently_allocated: usize = 0,
        /// The most Instances live at once over the Browser's life.
        peak_allocated: usize = 0,
        /// Slots in the spans the Browser's Instances have taken: they never
        /// leave the Instance bucket. Since lane hard1 not the high-water
        /// mark of live Instances (`peak_allocated` is): a slot the
        /// quarantine holds through a task, or a bucket has claimed,
        /// is no live Instance but keeps its span's slot taken.
        total_capacity: usize = 0,
    };

    /// Slots per span of the Instance bucket.
    pub const slots_per_span: usize = heap.span_bytes / heap.instance_slot_bytes;

    /// The scope's end: the heap's reservation goes with every slot.
    pub fn deinit(self: *SlabAllocator) void {
        _ = self;
    }
};

// Compile-time verification
comptime {
    // The Instance occupies the slot's first 24 bytes exactly - `asInstance`,
    // `free` and `generationOf` all cast between the two - and the stamp sits
    // after it. `extern` layout is what pins `data` at offset 0.
    const Slot = SlabAllocator.Slot;
    if (@offsetOf(Slot, "data") != 0) @compileError("Slot.data must be at offset 0");
    if (@sizeOf(Instance) != 24) {
        @compileError(std.fmt.comptimePrint("Instance is {d} bytes; Slot.data holds 24", .{@sizeOf(Instance)}));
    }
    if (@alignOf(Slot) < @alignOf(Instance)) @compileError("Slot must be at least Instance-aligned");
    if (@sizeOf(Slot) != heap.instance_slot_bytes) @compileError("a slot is the heap's Instance slot");
    if (@offsetOf(Slot, "stamp") != heap.instance_fill_bytes) @compileError("the heap fills the Instance, never the stamp");
}
