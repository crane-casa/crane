//! The span engine: every State block and Instance slot a Browser makes, in
//! its own reservation (allocator-hardening design, tmp/plans/allocator-
//! hardening-design.md, batch A; the user's "Build A, B, C", 2026-11-22).
//!
//! Two partitions of the Browser's heap (runtime.BrowserScope.Heap):
//!
//! | partition | holds | where | threads |
//! |-----------|-------|-------|---------|
//! | node      | every node's State block, in buckets keyed by (size class, node kind: element, character data, other) | the cage | the window agent's only: no lock, an owner check on every allocation and free |
//! | objects   | every other State block and side block, and the Instance slots (a 32-byte bucket of their own) | the objects range (in the ladder's smaller rungs, the cage's upper half) | every agent's, under one mutex |
//!
//! In both (design 3.3-3.5, 5.1):
//! - SPANS of `span_bytes`, each serving one bucket for the Browser's life
//!   (class-stable: an emptied span is decommitted and keeps its bucket -
//!   PartitionAlloc's "continues to reserve the region for this very
//!   bucket", PartitionAlloc.md:48-56 @ CR145; Scudo, hardened_malloc);
//! - FREE STATE OUT OF LINE: a span-table entry and a 2-bit slot map per
//!   span in the metadata window (free, allocated, quarantined). Nothing is
//!   ever written into a freed block but its fill (libpas: "Libpas never
//!   puts information about a free object inside that object");
//! - LOWEST ADDRESS FIRST: the lowest span of the bucket with a free slot,
//!   then its lowest free slots - never LIFO (Firefox ca3da38c7757: address
//!   order won back 61-75% of a 10x DOM-mutation regression). A State or
//!   satellite bucket takes them a word of the slot map at a time (`Claim`);
//! - VALIDATED FREES, in every build: the block is this heap's, in a span of
//!   its class, at a slot boundary, allocated (a double free is a panic,
//!   quarantined slots included - PartitionAlloc catches only an immediate
//!   one, partition_page.h:768-777 @ CR145);
//! - ZERO ON FREE, VERIFIED ON ISSUE: a freed block is zeroed (0xdd in a
//!   poisoning heap: Debug and the bug-finding run), and a block is checked
//!   to be still zero (or poison) when it is issued again - a write after
//!   free is a panic (hardened_malloc's CONFIG_ZERO_ON_FREE +
//!   CONFIG_WRITE_AFTER_FREE_CHECK, h_malloc.c:485-503);
//! - THE TASK-SCOPED QUARANTINE: a block freed on the window agent's thread
//!   while its event loop runs a task is held until the task ends, or, in a
//!   task that frees more than the cap, for at least a quarter of the cap's
//!   later frees, a general block for an eighth (what it promises:
//!   `Quarantine`; Chrome's scheduler-loop quarantine,
//!   scheduler_loop_quarantine.cc:462-518 @ Chromium 5ae98efaacaf; purged at
//!   each task's end, 541ac7163f78);
//! - THE EMPTY-SPAN CACHE AND DECOMMIT: an emptied span stays committed, and
//!   is reused first; one empty for `decommit_age_ms` is decommitted when the
//!   loop is idle (libpas holds small pages 1.5 s on Mac, ad3ad2c6ea70;
//!   PartitionAlloc's empty slot span ring, partition_page.cc:85-130 @ CR145),
//!   and what a loop at work had no need of for half a second goes back at a
//!   task's end (`empty_ring_len` says how; GitHub #774).
//!
//! The bug-finding run (`Config.bug_finding`) adds detection only: 0xdd, an
//! 8 MiB quarantine, inaccessible (PROT_NONE) fully freed State spans, and
//! an allocation site per block.
//!
//! std-only, like browser_heap.zig: the platform's address-space operations
//! come through the heap header's table, as V8's heap takes its pages from
//! the embedder's v8::PageAllocator.

const std = @import("std");
const sorting = @import("sorting");
const invariant = @import("invariant");
const hot = invariant.hot;
const builtin = @import("builtin");
const runtime_options = @import("runtime_options");
const platform = @import("platform");
const browser_heap = @import("../browser_heap.zig");
pub const classes = @import("classes.zig");
/// The general allocator over the objects and bytes partitions (batch B).
pub const general = @import("general.zig");
/// The satellite allocator over the cage's satellite partition (batch B2).
pub const satellite = @import("satellite.zig");

/// Whether allocation/free observer callouts (for tooling / Darwin
/// `malloc_logger`, `[V2] D8`, Batch C item 5) are compiled in. False in
/// production release builds so the hot path pays zero instructions.
pub const alloc_log_compiled: bool = builtin.mode == .debug or runtime_options.heap_alloc_log;

/// Whether `-Dheap-alloc-log=true` was explicitly requested for this build
/// (wires Darwin `malloc_logger` callouts automatically in `Browser.init`).
pub const heap_alloc_log_enabled: bool = runtime_options.heap_alloc_log;

/// Allocation/free observer hook for tooling builds (`[V2] D8`, Batch C item 5).
pub const AllocObserver = struct {
    context: ?*anyopaque = null,
    on_alloc: *const fn (context: ?*anyopaque, partition: PartitionId, size: usize, address: usize) void,
    on_free: *const fn (context: ?*anyopaque, partition: PartitionId, address: usize) void,
};

const BrowserHeap = browser_heap.BrowserHeap;
const Classes = classes.Classes;
/// The classes general blocks take (batch B, M8-4a): `halves_span` - 16-byte
/// steps to 64 B, halves through 4 KiB, then span-divisor-clean 5,120 B
/// (3 slots/span, replacing 6,144 B which fit 2 and wasted 25%), 8,192 B
/// (2/span), and 16,384 B (1/span, dropping redundant 12,288 B): 19 classes.
pub const GeneralClasses = classes.SizeClasses(.halves_span);
/// Design 3.4 (`production, objects`): general objects blocks zero up to the
/// first 1 KiB on free and verify the zeroed part on issue (zeroing any
/// remainder of the request on reissue so every pointer-bearing block is zero
/// when issued; bug-finding / poisoning builds fill & verify the whole block).
const general_objects_zero_cap: usize = 1024;

/// Comptime magic multiplier for exact `within / block_bytes` over any offset
/// within a 16 KiB span (`within < 16384`, `block_bytes = 16 * m`, `1 <= m <= 1024`):
/// `((within >> 4) * magic) >> 20 == within / block_bytes` with zero runtime
/// `udiv`, and `slot * block_bytes == within` checks exact alignment in one
/// multiply-compare (batch B, M4).
const SlotDiv = struct {
    block_bytes: u32,
    magic: u32,
};
const general_slot_div: [GeneralClasses.count]SlotDiv = blk: {
    var table: [GeneralClasses.count]SlotDiv = undefined;
    for (0..GeneralClasses.count) |c| {
        const bb = GeneralClasses.bytes(c);
        const m = bb / 16;
        table[c] = .{
            .block_bytes = @intCast(bb),
            .magic = @intCast(((@as(usize, 1) << 20) + m - 1) / m),
        };
    }
    break :blk table;
};

comptime {
    // Pin exactness of the magic multiplier for every general class and
    // every 16-byte position in a span (compile-time check, zero runtime cost).
    @setEvalBranchQuota(100_000);
    for (0..GeneralClasses.count) |c| {
        const d = general_slot_div[c];
        const slots_in_span = browser_heap.span_bytes / 16;
        for (0..slots_in_span) |q| {
            const within = q * 16;
            const slot = (q * d.magic) >> 20;
            if (slot != within / d.block_bytes) @compileError("general_slot_div magic mismatch");
        }
    }
}

/// The general class of a request, or null past the largest (a large run).
inline fn generalClassOf(size: usize, alignment: usize) ?usize {
    const n = classes.requestBytes(size, alignment);
    if (n > GeneralClasses.max_size) return null;
    const class = GeneralClasses.of(n);
    invariant.assert(alignment <= classes.natural_alignment or GeneralClasses.bytes(class) % alignment == 0, @src());
    return class;
}

/// Fast general class lookup from `std.mem.Alignment` (batch B, M4/M7-1):
/// 99%+ of calls have `alignment <= 16` (`align_log2 <= 4`) and most have
/// `size <= 64`, avoiding `toByteUnits()`, `alignForward` and runtime modulo.
inline fn generalClassOfAlign(size: usize, alignment: std.mem.Alignment) ?usize {
    if (@backingInt(alignment) <= 4) {
        if (size <= 64) return if (size == 0) 0 else (size - 1) >> 4;
        if (size <= GeneralClasses.max_size) return GeneralClasses.of(size);
        return null;
    }
    return generalClassOfSlow(size, alignment.toByteUnits());
}

fn generalClassOfSlow(size: usize, alignment: usize) ?usize {
    @branchHint(.cold);
    return generalClassOf(size, alignment);
}
const layout = browser_heap.layout;

const KiB: usize = 1024;
const MiB: usize = 1024 * KiB;

/// A span (browser_heap.span_bytes).
pub const span_bytes: usize = @intCast(browser_heap.span_bytes);
/// The spans at the start of a super page that stay inaccessible (browser_heap.super_page_guard_bytes).
const guard_spans: usize = guard_bytes / span_bytes;
const guard_bytes: usize = @intCast(browser_heap.super_page_guard_bytes);
const super_page: usize = @intCast(browser_heap.super_page_bytes);
/// The spans of a super page past its guard span: the longest run a large
/// block can take (a run never crosses a super page, so its decommit never
/// does: BrowserHeap.decommit).
pub const max_run_spans: usize = super_page / span_bytes - guard_spans;
/// The most slots a span has: 16-byte blocks.
const max_slots: usize = span_bytes / 16;
/// The words of a slot map: 2 bits per slot.
const map_words: usize = max_slots * 2 / 64;
/// The largest block the engine serves: a run of every span of a super page.
pub const max_block_bytes: usize = max_run_spans * span_bytes;
/// A general block past this is HUGE (batch B, `Engine.allocHuge`): whole
/// super pages of its partition with guard spans, retired on free. A large
/// run below it. At most `max_block_bytes`; measured with time and memory
/// before it is chosen (the design's 1 MiB own-mapping threshold is 2 MiB
/// here: the runs below are batch A's large buckets).
pub const huge_threshold_bytes: usize = max_block_bytes;

/// The byte a poisoning heap fills a freed block with (the state arena's
/// and the test allocators' poison, tests/test_runner/poisoning.zig).
pub const poison_byte: u8 = 0xdd;

/// The bytes of an Instance slot the slab fills on free and checks on issue:
/// the Instance (vtable, state, ctx). The stamp after it is the slab's - a
/// freed slot's generation must read dead, and its lifecycle flags survive
/// the free (runtime.instance_lifecycle).
pub const instance_fill_bytes: usize = 24;
/// An Instance slot: the Instance and its stamp.
pub const instance_slot_bytes: usize = 32;

/// A NODE IS ONE BLOCK (lane parse2, GitHub #680, part C) of two parts, `[Instance 24 | stamp 8]` and its
/// State, where any other object is an Instance slot and a State block. One allocation, one free, one place
/// in the quarantine. Where the parts lie in their span: `NodeParts`.
///
/// A stale pointer to the Instance may still be asked for its generation for as long as the heap
/// lives (SlabAllocator.generationOf). A span keeps its bucket, so the word at 24 of a node's place is
/// a node's stamp whoever has the slot, and never bytes a page wrote; a free leaves it, and a span
/// given back reads zero there, which is dead. (No other object can have its Instance so: the objects
/// partition's classes serve side blocks too.) A bug-finding heap makes an emptied span inaccessible:
/// it is asked first there (`Engine.isRetired`).
///
/// The bytes of a node's block beside its State's. Every block of the node partition has them, a State
/// made without an Instance too (`alloc`: a test's). A size, and no distance: `nodeStateAt` says where a
/// State lies.
pub const node_head_bytes: usize = instance_slot_bytes;

/// Where the two parts of the nodes' blocks lie in a span (GitHub #877): the Instances of all its slots in
/// front, and the States behind them, each beside the next.
///
///     | Instance 0 | Instance 1 | ... | State 0 | State 1 | ... |
///
/// WHY. What walks a page - a collection, a selector, a style update - reads States and nothing else, and a
/// page's nodes lie in the order they were made, mostly the tree's. With each Instance before its own State, two
/// neighbours' States were 32 bytes farther apart: a walk waited for half as many lines again, and took up to 1.6
/// times the cycles for the same instructions (`getElementsByTagName()` in a page of 84,000 nodes: 793 to 1,291 M).
/// tests/runtime/parse2_node_parts_test.zig holds the distance: a class's bytes less the Instance's, and no more.
///
/// A slot is known by its Instance's place: 32 bytes from the next one's, whatever the class, so its number is a
/// shift of the address. Nobody goes from one part to the other by a distance of his own: a node that stands names
/// both (Instance.state; NodeBase's owner word), and for one that does not there is `nodeStateAt`.
///
/// Its two figures are counts of sixteen bytes, which every place here is a multiple of. A State's place is reached by a
/// step from its Instance's, as a pointer: made from a number, an address is asked again whether it is null and aligned,
/// which was half of what an element made in a dead one's storage paid for the parts being two.
///
/// Blink, WebKit and Gecko allocate a node as one object with nothing in front of it, and have no part that a walk
/// passes over: this is how a heap that keeps such a part does the same. JavaScriptCore's MarkedBlock and V8's pages
/// keep what is said of each cell - marks, new, freed - away from the cells for the same reason.
pub const NodeParts = struct {
    /// From the first Instance of the span to the first State.
    first: u32,
    /// How much farther it is from one State to the next than from one Instance to the next: less than nothing for the
    /// smallest.
    more: i32,

    const Sixteen = [classes.natural_alignment]u8;
    const instance_sixteens: comptime_int = instance_slot_bytes / @sizeOf(Sixteen);

    pub const none: NodeParts = .{ .first = 0, .more = 0 };

    /// Of a span whose blocks have `block_bytes`: a class's, or a run of spans that is one block.
    pub fn of(block_bytes: usize) NodeParts {
        const slots = span_bytes / block_bytes;
        // It has no neighbour.
        if (slots <= 1) return .{ .first = instance_sixteens, .more = 0 };
        const state_bytes = block_bytes - instance_slot_bytes;
        // On a cache line, where the span has that much to spare.
        const heads = slots * instance_slot_bytes;
        const on_line = std.mem.alignForward(usize, heads, 64);
        const states_at = if (on_line + slots * state_bytes <= span_bytes) on_line else heads;
        return .{ .first = @intCast(states_at / @sizeOf(Sixteen)), .more = @as(i32, @intCast(state_bytes / @sizeOf(Sixteen))) - instance_sixteens };
    }

    /// Of the block of a State of `size`/`alignment`.
    pub fn ofState(size: usize, alignment: usize) NodeParts {
        return .of(classes.blockBytesOf(node_head_bytes + size, alignment) orelse span_bytes);
    }

    /// Where the State lies of the node whose Instance is at `place`.
    pub fn stateOf(parts: NodeParts, place: *align(classes.natural_alignment) const anyopaque) callconv(hot) [*]align(classes.natural_alignment) u8 {
        return parts.stateOfSlot(place, @intFromPtr(place) % span_bytes / instance_slot_bytes);
    }

    /// The same, for a caller that knows the number of its slot.
    pub fn stateOfSlot(parts: NodeParts, place: *align(classes.natural_alignment) const anyopaque, slot: usize) callconv(hot) [*]align(classes.natural_alignment) u8 {
        const sixteens: [*]align(classes.natural_alignment) Sixteen = @ptrCast(@constCast(place));
        return @ptrCast(sixteens + (parts.first +% slot *% @as(usize, @bitCast(@as(isize, parts.more)))));
    }

    /// From the start of the span to the first State, and from each State to the next, in bytes: what the tests hold.
    pub fn statesAt(parts: NodeParts) usize {
        return @as(usize, parts.first) * @sizeOf(Sixteen);
    }

    pub fn apart(parts: NodeParts) usize {
        return @as(usize, @intCast(parts.more + instance_sixteens)) * @sizeOf(Sixteen);
    }

    /// The slot, of `slots`, whose State begins `within` bytes into the span; null where none does.
    pub fn slotOfState(parts: NodeParts, slots: usize, within: usize) ?usize {
        if (within < parts.statesAt()) return null;
        const past = within - parts.statesAt();
        const slot = past / parts.apart();
        return if (slot < slots and slot * parts.apart() == past) slot else null;
    }
};

/// Where the State lies of a node whose Instance is, or will be, at `place`: a `StateType`, known when Crane is
/// compiled. A few instructions of arithmetic, and nothing read.
pub fn nodeStateAt(comptime StateType: type, place: *align(classes.natural_alignment) const anyopaque) callconv(hot) *align(classes.natural_alignment) [@sizeOf(StateType)]u8 {
    return @ptrCast((comptime NodeParts.ofState(@sizeOf(StateType), @alignOf(StateType))).stateOf(place));
}

/// Whether this build's readers of a stamp ask first whether its span is retired
/// (SlabAllocator.generationOf): Debug, and so the bug-finding runner, whose Crane modules are. In any
/// other an emptied span of nodes stays readable, whatever the configuration.
pub const stamps_ask_first = builtin.mode == .debug;

// ============================================================================
// Configuration
// ============================================================================

pub const Fill = enum(u8) {
    /// Production: a freed block reads zero - a stale pointer read through
    /// it is null, and a decommitted page reads the same whatever the OS
    /// kept (lesson architecture-a-decommitted-page-on-macos-still-reads-
    /// its-old-bytes.md).
    zero,
    /// Debug builds and the bug-finding run: 0xdd, which no pointer, length
    /// or tag reads as valid (lane uaf1).
    poison,

    inline fn byte(fill: Fill) u8 {
        return switch (fill) {
            .zero => 0,
            .poison => poison_byte,
        };
    }
};

/// What a failed check does.
pub const Checks = enum(u8) {
    /// Every build: the process ends, naming the violation.
    panic,
    /// A test's hook (design 7: "an allocator's own corruption checks are
    /// tested through a hook that returns the error where production
    /// panics"): the violation is recorded (`takeViolation`), the free is
    /// not done, and an issue goes on.
    report,
};

pub const Config = struct {
    fill: Fill,
    /// The most bytes the window agent's quarantine holds: before it would
    /// hold more, old blocks leave at random (`Engine.pass`). Decision U2 (design 9.1), the user's ruling 2026-11-24 on
    /// batch A's numbers: 512 KiB, over the 2 MiB proposed - about half the
    /// quarantine's memory cost on the rows that free inside one task
    /// (events.dispatch peak 1.110 against 1.213 at 2 MiB; dom.build-tree
    /// 1.108 against 1.182), with random eviction unchanged.
    quarantine_cap: usize,
    /// Make a State span that has emptied inaccessible (discard, then
    /// PROT_NONE: lesson architecture-macos-recommit-needs-madv-free-reuse),
    /// up to `retired_spans_max` at once (Linux's vm.max_map_count). Never
    /// an Instance-slot span: reading a freed slot's generation is a legal
    /// read (SlabAllocator.generationOf); a node's, whose stamp is in it, where
    /// that reader asks first (`stamps_ask_first`). Detection only: a freed block takes
    /// production's path - the window cache's lock-free quarantine, its
    /// span's map - and its span retires when it empties (audit report-B M3,
    /// [ruling hardfix2-1]; tests/runtime/hardfix2_bug_finding_quarantine_test.zig).
    retire_freed_spans: bool,
    /// Keep an allocation site per block for the leak report.
    record_sites: bool,
    /// A general heap - a Profile's (GH #413, lane conc1 #413-4, [rulings
    /// conc1-78, conc1-79]): only the general allocator uses it until it
    /// hosts a worker realm, and it never makes a node. Its node, satellite
    /// and State bucket arrays are left uncommitted and unwritten (`Engine.
    /// hostRealms` writes the State and Instance buckets when a worker
    /// first needs them).
    general_heap: bool = false,

    pub const production_quarantine_cap: usize = 512 * KiB;
    pub const bug_finding_quarantine_cap: usize = 8 * MiB;
    pub const retired_spans_max: usize = 1024;

    /// What every release build ships.
    pub const production: Config = .{ .fill = .zero, .quarantine_cap = production_quarantine_cap, .retire_freed_spans = false, .record_sites = false };
    /// A Debug build's default - the unit tests and the bug-finding runner's
    /// Crane modules: poison, and sites for the leak report.
    pub const debug_default: Config = .{ .fill = .poison, .quarantine_cap = production_quarantine_cap, .retire_freed_spans = false, .record_sites = true };
    /// A Browser that asked for poisoned frees (BrowserConfig.
    /// poison_freed_state: the bug-finding WPT runner).
    pub const bug_finding: Config = .{ .fill = .poison, .quarantine_cap = bug_finding_quarantine_cap, .retire_freed_spans = true, .record_sites = true };

    /// The configuration a heap gets: `poison` (a Debug build, or a Browser
    /// that asked) and `bug_finding` (a Browser that asked). Pinned for
    /// every combination by a test.
    pub fn of(poison: bool, bug_finding_run: bool) Config {
        if (bug_finding_run) return bug_finding;
        if (poison) return debug_default;
        return production;
    }

    fn fillByte(config: Config) u8 {
        return config.fill.byte();
    }
};

/// How long an emptied span - any partition's, any kind's - stays committed
/// before an idle turn decommits it: the window loop's own idle delay
/// (`memory_release.idle_delay_ns`, 200 ms), so a page that went idle gives
/// its spans back beside libc's idle release. One age for every kind (lane
/// hardfix3 D1, queue 80): State spans waited 1 s (libpas's 1.5 s on Mac),
/// and a memory reading taken half a second after a churn counted what it
/// had freed (costfix1, 2026-11-30: page.timers +6.8% at a 500 ms settle).
/// While the loop works, what waits is bounded by its dirty bytes instead
/// (`Engine.emptied`).
pub const decommit_age_ms: u32 = 200;

/// What a heap check found.
pub const Violation = enum(u8) {
    /// The block was freed already (or is held in the quarantine).
    double_free,
    /// Not the start of a block this heap issued: an interior pointer, a
    /// span no block was issued from, a run's tail.
    invalid_free,
    /// The block's span is of another class than the size and alignment
    /// the free gives.
    wrong_size,
    /// Not this Browser's heap.
    other_heap,
    /// A freed block's bytes changed before its reissue: a write through a
    /// pointer kept past the free.
    write_after_free,
    /// A node-partition block made or freed off the window agent's thread.
    wrong_thread,

    pub fn describe(v: Violation) []const u8 {
        return switch (v) {
            .double_free => "a block freed twice (or freed while the quarantine holds it)",
            .invalid_free => "a free of an address that is not the start of a block this heap issued",
            .wrong_size => "a free whose size and alignment are of another class than the block's span",
            .other_heap => "a free of a block another Browser's heap issued, or no heap",
            .write_after_free => "a freed block was WRITTEN after its free: a pointer into it was kept past the free",
            .wrong_thread => "a node or satellite block made or freed off the window agent's thread",
        };
    }
};

/// Which partition a block goes to.
pub const NodeKind = enum(u8) { element = 0, character_data = 1, other = 2 };
const node_kinds = 3;

pub const Target = union(enum) {
    /// A node's State block, of this kind.
    node: NodeKind,
    /// Any other State block or side block.
    objects,
};

/// The partitions of a Browser's heap.
/// - `node`: node State blocks in the cage's lower half (window agent only).
/// - `satellite` (batch B2): node-linked satellite blocks in the cage's upper
///   half (window agent only, segregated from `node`, `objects`, and `bytes`).
/// - `objects`: non-node States, Instance slots, and pointer-bearing general blocks.
/// - `bytes` (batch B1): page-controlled pointer-free bytes (no quarantine, no
///   production zeroing).
pub const PartitionId = enum(u2) { node = 0, satellite = 1, objects = 2, bytes = 3 };

/// Whether `pid` is accessed concurrently by multiple agent threads (requiring
/// its mutex and atomic slot-map updates); `node` and `satellite` are
/// window-agent-only and lock-free.
inline fn isSharedPartition(pid: PartitionId) bool {
    return pid == .objects or pid == .bytes;
}

// ============================================================================
// Out-of-line metadata: span entries, slot maps, chunks
// ============================================================================

pub const SpanState = enum(u8) {
    /// Never opened: no bucket, no committed slots.
    unopened = 0,
    /// Committed and serving its bucket (full, partly used or empty).
    active = 1,
    /// Empty, its pages given back; reused after every committed span.
    decommitted = 2,
    /// Empty and inaccessible (the bug-finding run's freed spans).
    retired = 3,
    /// A span of a large block's run past its first: no block starts here.
    run_tail = 4,
    /// Committed free `bytes` large-run span held in the coalescing pool (M8-3).
    free_run = 5,
};

/// A span's entry in the span table (one per `span_bytes` of the window's
/// lower half, in the metadata window).
pub const SpanEntry = extern struct {
    /// Its bucket, in its partition; `no_bucket` while unopened.
    bucket: u16,
    state: SpanState,
    /// Per-span/page flags: `flag_map_decommitted` (M8-2) on the first span
    /// of an OS bitmap page whose slots are all inactive and decommitted;
    /// `flag_empty_dirty` while it is an emptied, committed span counted in
    /// its partition's empty dirty bytes; `flag_in_ring` while its partition's
    /// empty-span ring names it (lane hardfix3 D1, `Engine.emptied`);
    /// `flag_shed` while it is decommitted because the budget shed it, its
    /// `empty_since` then the time it was shed (D1b, `Engine.decommitEmpty`).
    flags: u8 = 0,
    /// Blocks it holds.
    slots: u16,
    /// Slots allocated or quarantined.
    used: u16,
    /// Of `used`, the quarantined ones.
    quarantined: u16,
    /// No slot below this one is free. While the span is empty and in its
    /// partition's empty-span ring (`flag_in_ring`), its place in the ring
    /// instead: an empty span's every slot is free, so the hint says nothing
    /// then, and it is set back to 0 when the span is used again
    /// (`Engine.leftEmpty`).
    hint: u16,
    /// Slots at and above this one were never issued since the span was
    /// opened (production) or committed again (a poisoning heap): they read
    /// zero, whatever the fill (`Engine.reuseReleased`).
    issued_hi: u16,
    /// Spans of its run: 1, or a large block's count.
    run: u16,
    /// The chunk of its bucket's list it is in; for a run's tail, its first
    /// span's index.
    chunk: u32,
    /// Its place in that chunk.
    ordinal: u32,
    /// The engine's clock at its last release of a slot: once it is empty,
    /// when it emptied (what idle decommit ages it from), however long its
    /// bucket's claim (`Claim`) kept it from counting as empty.
    empty_since: u32,
    /// Its sites array in the metadata pool (offset / 256 + 1), or 0.
    sites: u32,

    const no_bucket: u16 = std.math.maxInt(u16);
    const flag_map_decommitted: u8 = 1;
    const flag_empty_dirty: u8 = 2;
    const flag_in_ring: u8 = 4;
    const flag_shed: u8 = 8;
};

comptime {
    if (@sizeOf(SpanEntry) != browser_heap.span_entry_bytes) @compileError("a span entry is span_entry_bytes");
    if (map_words * 8 != browser_heap.slot_map_bytes) @compileError("a slot map is slot_map_bytes");
}

/// A slot's state, two bits in its span's slot map. `cached`: a general block
/// an agent's cache holds for its next allocation (`AgentCache`) - still free
/// state, out of the block: a free of it is a double free (`Engine.freeIn`),
/// and the span counts it as used. A slot its bucket has claimed (`Claim`) is
/// `free` here until it is issued, and counted as used too.
///
/// THE FOURTH STATE HAS TWO MEANINGS, by the span. In a general bucket's it is
/// `cached`. In a span of State blocks, Instance slots or satellites, of a
/// class - which no agent's cache holds - it is `held_young`: held by the
/// quarantine and freed since its last pass, where `quarantined` is held since
/// before that (`Engine.pass`). No other span has either: a large block's
/// (`quarantined` whatever its age: the quarantine lists it by its address) and
/// the bytes partition's runs. `Engine.fourthStateIs` says which, and a Debug
/// build asks it at every write of the state.
const SlotState = enum(u2) {
    free = 0,
    allocated = 1,
    quarantined = 2,
    cached = 3,

    const held_young: SlotState = .cached;
};

/// The tiers a bucket's spans are found in, lowest address first.
const Tier = enum(u2) {
    /// Committed, with a free slot.
    room = 0,
    /// Committed and empty (a subset of `room`): what an idle loop ages.
    empty = 1,
    /// Decommitted or retired: reused when no committed span has room.
    released = 2,
};

/// A piece of a bucket's span list, in its partition's pool: its spans in
/// address order (spans open at the partition's frontier and never change
/// bucket, so a bucket's list is in address order by construction), and a
/// mask per tier.
const Chunk = extern struct {
    masks: [3]u64,
    next: u32,
    count: u32,
    spans: [chunk_spans]u32,

    const chunk_spans = 56;
};

comptime {
    if (@sizeOf(Chunk) != 256) @compileError("a chunk is 256 bytes");
}

const no_chunk: u32 = std.math.maxInt(u32);
const no_span: u32 = std.math.maxInt(u32);

const BucketKind = enum(u8) { class, instance, large };

const Bucket = struct {
    first: u32 = no_chunk,
    last: u32 = no_chunk,
    /// The lowest span with a free slot, once found; `no_span` until the
    /// next allocation looks.
    current: u32 = no_span,
    spans: u32 = 0,
    hints: [3]u32 = .{ no_chunk, no_chunk, no_chunk },
    block_bytes: u32 = 0,
    fill_bytes: u32 = 0,
    slots: u16 = 0,
    run: u16 = 1,
    kind: BucketKind = .class,
    /// A general bucket (batch B): the bytes partition's, or one of the
    /// objects partition's past its State buckets.
    general: bool = false,
    /// One of a class of nodes' blocks: a slot's place is its Instance's
    /// (`NodeParts`). A node past the classes is a run of its own.
    node: bool = false,
    /// Its spans in the empty tier now (committed, no block in use).
    empty_count: u32 = 0,
    /// The slots its next blocks come from (State, Instance and satellite
    /// blocks: `Claim`).
    claim: Claim = .{},
    /// Blocks issued over the heap's life, and those of them freed since
    /// (held in the quarantine or let go): `live` is what is left.
    issued: usize = 0,
    freed: usize = 0,
    /// The bytes of every request over the heap's life, and of those the
    /// freed blocks': `requested`.
    requested_total: usize = 0,
    requested_freed: usize = 0,
    /// The most blocks live at once over the heap's life, up to the last
    /// free: `peak`. Not the spans' slots: a slot the quarantine holds is no
    /// live block, yet keeps its span's slot taken.
    live_peak: u32 = 0,
    /// Slots taken for the first time (the rest were freed before), those a
    /// claim holds unissued among them: `reissued`.
    fresh: usize = 0,

    // The partition's figures (PartitionStats' live and total counts) are
    // these, summed when asked (`Engine.stats`): one bucket's line is what
    // an allocation and a free touch, never a second line of totals (lane
    // hard1's P1: the totals' updates were 3.3 ns of a 36 ns pair). And each
    // side only counts up: an allocation what it issued, a free what it freed
    // (lane parse2, GitHub #735) - the difference, the peak and what a claim
    // holds are worked out by who asks.

    /// From one slot's place in its span to the next's.
    inline fn placeBytes(b: *const Bucket) usize {
        return if (b.node) instance_slot_bytes else b.block_bytes;
    }

    /// The slot whose place is `within` bytes into its span; null for any
    /// other address in it: inside a block, or past the last.
    fn slotAt(b: *const Bucket, within: usize) ?usize {
        const apart = b.placeBytes();
        const slot = within / apart;
        return if (slot < b.slots and slot * apart == within) slot else null;
    }

    /// Blocks allocated (not quarantined) now.
    inline fn live(b: *const Bucket) usize {
        return b.issued -% b.freed;
    }

    /// The most blocks live at once so far.
    fn peak(b: *const Bucket) usize {
        return @max(b.live_peak, b.live());
    }

    /// The live blocks' requests' bytes.
    fn requested(b: *const Bucket) usize {
        return b.requested_total -| b.requested_freed;
    }

    /// Of the blocks issued, those in a slot freed before.
    fn reissued(b: *const Bucket) usize {
        return b.issued - (b.fresh - if (b.claim.fresh) b.claim.count() else 0);
    }

    /// A block is no longer live. The peak is read here, before the count
    /// drops: `live` rises only between two frees.
    inline fn blockFreed(b: *Bucket) void {
        b.blocksFreed(1);
    }

    inline fn blocksFreed(b: *Bucket, n: u16) void {
        const now = b.live();
        if (now > b.live_peak) b.live_peak = @truncate(now);
        b.freed +%= n;
    }

    /// Its request's bytes. Never past those requested: a general block an
    /// agent's cache issued is not counted there.
    inline fn requestFreed(b: *Bucket, size: usize) void {
        b.requested_freed = @min(b.requested_total, b.requested_freed +| size);
    }
};

/// The slots a State, Instance or satellite bucket issues next: free slots of
/// ONE word of one span's slot map, claimed together (`Engine.claimWord`) and
/// issued one after another, lowest first (lane parse2, GitHub #735). The span
/// search, the scan of the slot map, the span's counts and tiers and the
/// question whether a slot was ever issued are then paid once a word, and an
/// allocation is: take the lowest bit, write the slot's state, compute the
/// address, check the block. They were paid for every block, 330 instructions
/// of a State block's issue.
///
/// Go's allocator does this over a span's allocBits (runtime/mbitmap.go
/// refillAllocCache and runtime/malloc.go nextFreeFast, go1.24.0: 64 slots, a
/// count of trailing zeros, one multiply), and jemalloc fills a thread's cache
/// from a slab's bitmap a word at a time (src/arena.c
/// arena_slab_reg_alloc_batch, 5.3.0). PartitionAlloc and Oilpan are as short
/// because their free list runs through the freed blocks themselves
/// (partition_freelist_entry.h, free-list.h), which this heap does not do.
///
/// WHAT HOLDS OF A CLAIMED SLOT not issued yet:
/// - its state in the slot map stays `free`, and every issue writes its own
///   slot `allocated`: a free of it is a double free, and no walk, count or
///   leak report sees a block there. No build skips a write;
/// - its span counts it as used, so the span neither empties nor offers it;
/// - it was free when it was claimed. A slot the quarantine holds is not, and
///   one released afterwards waits for a later claim: no block comes back
///   sooner than the quarantine promises, and one freed outside a task comes
///   back later than it did from the stack of released blocks this replaced
///   (the magazine, 32 deep, last released first: lane hard1's P1);
/// - it is the bucket's, under the bucket's lock or on its thread: no thread or
///   agent holds one, so none is lost when an agent ends;
/// - the next idle turn gives it back (`Engine.returnClaims`).
///
/// WHERE THE RANDOM CHOICE IS. Not in the word: a claim takes the bucket's
/// lowest span with room and its lowest word, in address order, as every
/// allocation did before. It is in the BUCKET: a node's interface draws one of
/// `random_buckets` for the Browser's life (`HalfDraw`), and each has its own
/// spans and its own claim. And which freed slots are there to be claimed is
/// the quarantine's draw, one a block (`Engine.pass`).
const Claim = struct {
    /// The slots not issued yet: the low bit of each one's pair, as `free` ^
    /// `allocated` has it.
    left: u64 = 0,
    /// The word of the slot map they are in, and the block of its slot 0.
    word: *u64 = undefined,
    base: [*]align(16) Sixteen = undefined,
    span: u32 = no_span,
    /// What an issue does besides (`Check`).
    check: Check = .zero,
    /// None of its slots was issued since its span opened, or every one was.
    fresh: bool = false,

    /// Block addresses count in sixteens: every block is a multiple of 16
    /// bytes, so the type keeps the alignment.
    const Sixteen = [classes.natural_alignment]u8;

    const Check = enum(u8) {
        /// Every slot was freed before: the block still reads zero, or it was
        /// written after its free.
        zero,
        /// Never issued (production): no free to have been written after, and
        /// reading it would only fault its page in twice (lane hardfix3 D5).
        none,
        /// The poisoning heap's checks, and a site for each block:
        /// `Engine.issueAny`.
        any,
    };

    inline fn count(c: *const Claim) u16 {
        return @popCount(c.left);
    }
};

/// The slots a claim takes at most: a word of a slot map, two bits a slot.
pub const claim_slots: usize = 32;

/// The random buckets per (size class, node kind) (design 3.2 step 5,
/// WebKit's TZone, f3f8a5374a00): each node interface goes to one of K, by a
/// per-Browser random assignment, so a stale pointer to one interface meets
/// another interface of its class and kind only if the two drew the same
/// bucket. K = 2 ships: batch A measured it within the bar against K = 1
/// (time at most 1.024, memory at most 1.021 on the tree and query rows;
/// K = 4 read 1.032 on query-selector's peak), the brief's rule; the
/// integrator's ruling 2026-11-24. A variant is this constant.
pub const random_buckets: usize = 2;

/// The Browser's draw of a random bucket for each node interface.
///
/// Multiply-shift with a random 64-bit factor and addend over 32-bit keys: for
/// any two keys, the four ways they can fall into the two halves are equally
/// likely (Dietzfelbinger 1996, "Universal hashing and k-wise independent
/// random variables via integer arithmetic without primes", theorem 3: with a
/// 32-bit key and one bit out, 64-bit arithmetic is enough). That is what is
/// asked of it - two interfaces share a half with probability 1/2, and which
/// they are does not follow from their addresses - at five instructions, where
/// splitmix64's finaliser over a seed took thirty (lane parse2, GitHub #735).
pub const HalfDraw = struct {
    factor: u64 = 0,
    addend: u64 = 0,

    pub fn of(random: std.Random) HalfDraw {
        return .{ .factor = random.int(u64), .addend = random.int(u64) };
    }

    pub inline fn half(draw: HalfDraw, key: u32) usize {
        if (random_buckets == 1) return 0;
        comptime std.debug.assert(std.math.isPowerOfTwo(random_buckets));
        return @intCast((@as(u64, key) *% draw.factor +% draw.addend) >> (64 - @ctz(random_buckets)));
    }
};

/// Buckets: node = 3 kinds x K x classes, then the large runs; satellite =
/// exact 16-B classes (`Classes`), then the large runs; objects = the State
/// blocks' classes, the Instance slots, the State blocks' large runs, then
/// the GENERAL objects blocks' classes and large runs (batch B: a freed
/// general block never becomes a State block, nor the reverse); bytes =
/// classes, then the coalescing large-run sentinel.
const node_groups = node_kinds * random_buckets;
const node_bucket_count = node_groups * Classes.count + max_run_spans;
const satellite_bucket_count = Classes.count + max_run_spans;
const objects_state_count = Classes.count + 1 + max_run_spans;
const objects_bucket_count = objects_state_count + GeneralClasses.count + max_run_spans;
/// The first general objects bucket (batch B).
const general_objects_base: usize = objects_state_count;

/// The general allocator's bucket of `pid` (objects or bytes) for a block
/// of `class`, or of a large run of `run` spans (`class` null).
fn generalBucket(pid: PartitionId, class: ?usize, run: usize) u16 {
    return switch (pid) {
        .node, .satellite => invariant.fail(@src(), "the general allocator serves only the objects and bytes partitions"),
        .objects => @intCast(if (class) |c| general_objects_base + c else general_objects_base + GeneralClasses.count + run - 1),
        .bytes => if (class) |c| @intCast(c) else bytes_large_bucket,
    };
}

/// Whether `pid`'s bucket `index` serves general memory (batch B).
fn isGeneralBucket(pid: PartitionId, index: usize) bool {
    return switch (pid) {
        .node, .satellite => false,
        .objects => index >= general_objects_base,
        .bytes => true,
    };
}
/// Sentinel bucket for `bytes` coalescing large runs (M8-3): `bytes` large
/// runs (`> 16 KiB` up to `huge_threshold_bytes`) are managed by a single
/// per-super-page coalescing free-run pool instead of 127 fixed buckets.
const bytes_large_bucket: u16 = GeneralClasses.count;
const bytes_bucket_count = GeneralClasses.count + 1;
const instance_bucket: u16 = Classes.count;

fn nodeBucket(kind: NodeKind, k: usize, class: usize) u16 {
    return @intCast((@as(usize, @backingInt(kind)) * random_buckets + k) * Classes.count + class);
}

fn largeBucket(pid: PartitionId, run: usize) u16 {
    const base: usize = switch (pid) {
        .node => node_groups * Classes.count,
        .satellite => Classes.count,
        .objects => Classes.count + 1,
        .bytes => return bytes_large_bucket,
    };
    return @intCast(base + run - 1);
}

/// The run a large block of `bytes` takes.
fn runOf(bytes: usize) usize {
    return (bytes + span_bytes - 1) / span_bytes;
}

// ============================================================================
// Partitions
// ============================================================================

pub const PartitionStats = struct {
    /// Spans serving their bucket, committed (full, partly used or empty).
    spans_active: usize = 0,
    /// Of those, the empty ones (the cache).
    spans_empty: usize = 0,
    spans_decommitted: usize = 0,
    spans_retired: usize = 0,
    /// OS pages of `layout.bitmaps` currently decommitted by idle reclaim
    /// because every span in the page is inactive (M8-2).
    bitmap_pages_decommitted: usize = 0,
    // The live, quarantined and total figures below are summed by
    // `Engine.stats` (from the buckets and the quarantine); a partition's
    // own copy keeps them zero.
    live_blocks: usize = 0,
    /// Their classes' bytes.
    live_bytes: usize = 0,
    /// Their requests' bytes.
    requested_bytes: usize = 0,
    quarantined_blocks: usize = 0,
    quarantined_bytes: usize = 0,
    /// Address space assigned to spans so far (design 5.4: class-stable
    /// spans can use up address space with little live memory).
    va_assigned: usize = 0,
    /// Blocks issued over the heap's life, and of those, reissues of a slot
    /// freed before.
    total_allocations: usize = 0,
    total_requested_bytes: usize = 0,
    total_reissued: usize = 0,
    /// Bytes of committed spans (runs counted whole): what the partition
    /// keeps resident at most.
    committed_span_bytes: usize = 0,
    /// Whether the partition passed 90% of its address space (design 5.4).
    pressure_raised: bool = false,
    /// Huge blocks alive (batch B: past a large run) and their committed
    /// bytes. Counted in the live figures by `Engine.stats`.
    huge_blocks: usize = 0,
    huge_bytes: usize = 0,
    /// Free slot bytes inside non-empty committed (`.active`, `used > 0`)
    /// spans of this partition (active-span slack, design §5.1 & §7 A.1):
    /// summed as `(slots - used) * block_bytes` per non-empty active span.
    free_bytes_in_active_spans: usize = 0,
};

/// Per-class (per-bucket) statistics (allocator-hardening design §5.1 & §7 A.1):
/// active, empty, decommitted, and retired span counts, VA assigned, live and
/// quarantined blocks/bytes, and active-span slack (`free_bytes_in_active_spans`).
pub const ClassStats = struct {
    partition: PartitionId,
    bucket: u16,
    block_bytes: usize,
    general: bool,
    spans_active: usize = 0,
    spans_empty: usize = 0,
    spans_decommitted: usize = 0,
    spans_retired: usize = 0,
    va_assigned: usize = 0,
    live_blocks: usize = 0,
    live_bytes: usize = 0,
    quarantined_blocks: usize = 0,
    quarantined_bytes: usize = 0,
    free_bytes_in_active_spans: usize = 0,
};

/// A free span run inside the `bytes` partition's coalescing large-run pool
/// (M8-3, Design 3.1: `bytes` spans are pointer-free and not class-stable).
/// Never crosses a `super_page` boundary.
const BytesRun = extern struct {
    first: u32,
    len: u16,
    committed: bool,
    _pad: u8 = 0,
    empty_since: u32,
};

const Partition = struct {
    id: PartitionId,
    /// Window offsets: the partition's address space.
    lo: usize,
    hi: usize,
    /// The address space a test caps it to (A12); `hi` otherwise.
    limit: usize,
    /// The next span to open.
    frontier: usize,
    /// Data committed up to here (whole super pages).
    data_hi: usize,
    /// Metadata committed up to here: span table, slot maps.
    table_hi: usize,
    map_hi: usize,
    /// The node partition's thread token: the first that made a block in it,
    /// 0 until then (no thread's token is 0: `platform.currentThreadToken`).
    owner: usize = 0,
    /// The objects and bytes partitions' lock (every agent's thread
    /// allocates there).
    mutex: std.Io.Mutex = .init,
    /// Huge blocks' regions (batch B): a table in the metadata pool, and how
    /// many it holds.
    huge_table: u32 = no_chunk,
    huge_count: u32 = 0,
    /// The empty-span cache (lane hardfix3 D1; PartitionAlloc's empty slot
    /// span ring, partition_page.cc SlotSpanMetadata::RegisterEmpty @
    /// Chromium 461c62b66d7c, reproduced): the dirty bytes of its emptied,
    /// committed spans (`flag_empty_dirty`), and the ring that names them in
    /// the order they emptied - a pool chunk run of `empty_ring_len` span
    /// indices, `no_chunk` until the partition first empties a span; the
    /// next place to write is the oldest entry. The `bytes` partition's free
    /// committed runs (`bytes_free_committed_bytes`) and freed huge regions
    /// waiting for their discard (`huge_pending_bytes`, D2) count against
    /// the same budget (`Engine.emptyBudget`).
    empty_dirty: usize = 0,
    empty_ring: u32 = no_chunk,
    empty_ring_next: u16 = 0,
    /// How many places of the ring behind `empty_ring_next` may name a span:
    /// the first of them that does is the span that has waited longest.
    empty_ring_held: u16 = 0,
    /// What waits by need (`waitsByNeed`): the least of `empty_dirty` since the
    /// partition last looked, which nothing needed in that time, and what of the
    /// last look's still has to go back.
    empty_low: usize = 0,
    empty_unneeded: usize = 0,
    /// Bytes of freed huge regions made inaccessible at their free and
    /// discarded at idle or past the budget (lane hardfix3 D2).
    huge_pending_bytes: usize = 0,
    /// The bytes partition's alone: bytes added to its empty-span budget while
    /// it thrashes, the bytes of each span the budget shed and a block wanted
    /// again before an idle turn could age it out, up to `empty_boost_max`; 0
    /// again when an idle turn decommits an aged span (D1b, [ruling
    /// hardfix3-2], `Engine.reuseReleased`). Read and written under the
    /// partition's lock, as the budget is.
    empty_boost: usize = 0,
    /// `bytes` coalescing large-run pool (M8-3): sorted by `first`, stored
    /// lazily in `Engine`'s shared metadata pool.
    bytes_runs_chunk: u32 = no_chunk,
    bytes_runs_len: u32 = 0,
    bytes_runs_cap: u32 = 0,
    bytes_free_committed_bytes: usize = 0,
    bytes_large_live_bytes: usize = 0,
    stats: PartitionStats = .{},
};

/// A huge block's region of a partition (`Engine.allocHuge`).
const HugeRegion = extern struct {
    /// Its first data span.
    first: u32,
    data_spans: u32,
    /// The spans committed now: its block's, or 0 when it is free and
    /// discarded.
    committed: u32,
    used: bool,
    /// Free, inaccessible, its `committed` spans' pages kept until an idle
    /// turn or the empty-span budget discards them (lane hardfix3 D2; the
    /// bytes partition in production only).
    pending: bool = false,
    _pad: [2]u8 = .{ 0, 0 },
};
/// The huge regions a partition keeps at most.
const huge_regions_max: usize = 4096;
/// A huge block's span entry's bucket.
const huge_bucket: u16 = std.math.maxInt(u16) - 1;

/// The most blocks an agent's cache keeps for one class of a general
/// partition (lane hardfix3 D3). Each class keeps `cacheLimit(class)` of
/// them: as many as `cache_class_bytes` hold, at most 64, at least 8 (batch
/// B's depth for every class). PartitionAlloc's ThreadCache sizes its small
/// buckets the same way - a count per bucket that falls with the bucket's
/// size (thread_cache.h kSmallBucketBaseCount 64 x kDefaultMultiplier 2,
/// limited by kDefaultSizeThreshold) - and fills 1/8 of a bucket's limit at a
/// time (kBatchFillRatio), Chromium 461c62b66d7c. A depth of 8 for every
/// class made each task at the quarantine's cap refill from spans on
/// allocation and spill to them on eviction under the objects lock: 0.7-2.4
/// points of the main thread on the general pools' rows (hardfix3 step 1;
/// batch B's W2 had measured the depths before the quarantine took general
/// objects blocks).
pub const cache_depth: usize = 64;
/// The bytes one class of an agent's cache holds at most (D3).
pub const cache_class_bytes: usize = 8 * 1024;
/// The blocks an agent's cache keeps for `class`: `cache_class_bytes` worth,
/// within [8, `cache_depth`].
pub fn cacheLimit(class: usize) usize {
    return cache_limit[class];
}
const cache_limit: [cache_class_count]u16 = blk: {
    var limits: [cache_class_count]u16 = undefined;
    for (0..cache_class_count) |c| limits[c] = @intCast(@max(8, @min(cache_depth, cache_class_bytes / GeneralClasses.bytes(c))));
    break :blk limits;
};

/// Largest general class cached in `AgentCache` (M3): classes past 2 KiB
/// (3-16 KiB) go straight to the shared path so large spans are never
/// pinned `.cached` in a thread cache.
pub const cache_max_bytes: usize = 2048;
const cache_class_count: usize = GeneralClasses.of(cache_max_bytes) + 1;

comptime {
    if (cache_class_count > 15) @compileError("M8-1 quarantine class tag (class + 1) must fit in low 4 alignment bits");
}

/// The empty-span cache's bounds (lane hardfix3 D1): an emptied span waits
/// committed, so a loop that empties and refills spans makes no system call,
/// and the oldest go back first once their dirty bytes pass the budget.
/// PartitionAlloc's (partition_page.cc SlotSpanMetadata::RegisterEmpty and
/// partition_root.cc ShrinkEmptySlotSpansRing @ Chromium 461c62b66d7c,
/// reproduced): a ring of the spans in the order they emptied - an entry
/// overwritten when the ring comes round is decommitted - and a cap on the
/// empty spans' dirty bytes of the committed bytes >> 3 (>> 2 in the
/// foreground), past which the oldest are decommitted down to half. It
/// replaced counts per bucket (2 empty spans for a class up to 2 KiB, 1 past
/// it, 1 per large run, a 4-run / 256 KiB large ring), which decommitted and
/// recommitted spans inside hot loops - madvise and mprotect were 0.7-1.9
/// points of the main thread on six perf rows and 0 with libc (hardfix3
/// step 1) - and a thrash-adaptive cap that grew to 512 spans (8 MiB) a
/// partition while a loop ran (the peaks: create-element +8.3 MB). A count
/// is a guess at how many kinds one operation empties (lesson architecture-
/// a-cache-of-emptied-spans-bounded-by-count-thrashes-when-one-operation-
/// empties-more-kinds-than-it-holds.md): the bound is bytes.
///
/// WHEN a waiting span goes back differs by partition (lane parse2, GitHub
/// #774). The bytes partition keeps the cap above. A page that drops a tree
/// and builds the next one passes any cap that is a share of a small heap,
/// each time: DOMParser gave 1.7 MiB back inside its frees and took it again
/// inside its allocations, 5% of its cycles. So a span of a node, a State or a
/// general object waits by NEED (`waitsByNeed`):
/// - Twice a second, at a task's end (`endTask`), the partition looks at the
///   least that waited since it last looked: that much was not needed in all
///   that time, and goes back, the oldest spans first, 64 a turn
///   (`giveBackUnneeded`). Firefox's allocator purges so, what stayed dirty
///   since its last purge (mozjemalloc.cpp arena_t::PurgeToTarget and
///   mMinimumNumDirty); WebKit's gives back what was unused for 300 ms
///   (libpas's scavenger).
/// - An idle loop's turn gives back what waited `decommit_age_ms`, as before.
/// - While more than the budget waits, a span that is committed is paid for with
///   the oldest that waits (`payForCommit`): so what a partition has committed
///   never grows past what the cap would have allowed, in a task that never
///   ends too.
/// - Never more than 16 MiB waits, the ring's length in spans: past that the
///   oldest go back in the free (`empty_waiting_max`).
pub const empty_ring_len: usize = 1 << 10;
pub const empty_waiting_max: usize = empty_ring_len * span_bytes;
/// How often a loop at work looks at what was not needed, in ms, and the most
/// spans of a partition one of its turns gives back: 1 MiB.
pub const need_look_ms: u32 = 500;
pub const need_turn_spans: usize = 64;
/// The budget's share of the partition's committed span bytes: >> 3, 1/8
/// (PartitionAlloc's max_empty_slot_spans_dirty_bytes_shift = 3; 2 in the
/// foreground). >> 2 measured no better where it mattered (lane hardfix3:
/// parser rows 1.031 -> 1.025 instructions against main a42968317): one
/// collection's churn is 4-8 MiB a partition there, past any share of a
/// small heap's committed bytes - what D1b's boost answers.
pub const empty_budget_shift: u6 = 3;
/// The budget's floor per partition (node, satellite, objects, bytes): a
/// small heap's working set of emptied spans. The bytes partition keeps the
/// 4 MiB its coalescing run pool was measured to need (M8-3: a streamed
/// body's ArrayList growth reuses its freed runs with no recommit).
pub const empty_budget_floor = [4]usize{ 1 * MiB, 1 * MiB, 1 * MiB, 4 * MiB };
/// The most the bytes partition's budget grows by while it thrashes
/// (`Partition.empty_boost`, D1b): main a42968317's thrash cap, 512 spans
/// (8 MiB) a partition, in bytes.
/// Static floors of 8 MiB measured the same instructions but held 4 MB more
/// at the peak of rows that never reuse it (dom.build-tree 1.148): the boost
/// grows only where a shed span is wanted again ([ruling hardfix3-2]).
pub const empty_boost_max: usize = 8 * MiB;

/// An agent's general-memory cache (design 3.7): per small class (<= 2 KiB)
/// of the objects and bytes partitions, a stack of released blocks' offsets -
/// an array, no link in any block (libpas's thread-local cache,
/// pas_thread_local_cache.h) - which its agent's thread takes from and gives
/// back to without the partition's lock. Its blocks are `.cached` (or, for
/// window-thread `.objects` frees during a task, `.quarantined`: M8-1) in
/// their slot maps, so a double free of one is caught. Reached through its
/// allocator (heap.general), never a threadlocal; in the metadata pool.
pub const AgentCache = struct {
    engine: *Engine,
    /// The agent's thread token: the one whose calls take the cache unlocked. 0
    /// once detached.
    owner: std.atomic.Value(usize),
    /// Hot read-only geometry cached from `engine` + `engine.heap` so
    /// `cacheAlloc` and `cacheFree` never chase `cache -> engine -> heap` on
    /// the fast path (M4).
    window_base: usize = 0,
    reserved_base: usize = 0,
    reserved_size: usize = 0,
    bitmaps_base: usize = 0,
    span_table_base: usize = 0,
    part_lo: [2]usize = .{ 0, 0 },
    part_size: [2]usize = .{ 0, 0 },
    poison: bool = false,
    record_sites: bool = false,
    /// Owner-thread cached partition frontiers (objects, bytes): avoids an
    /// `.acquire` load of `p.frontier` on 99.999% of `cacheFree` calls (M4).
    seen_frontier: [2]usize = .{ 0, 0 },
    /// Per-class stack counts and their offsets. A count is written only by
    /// the cache's own thread (or with no agent left), each write one
    /// relaxed atomic store - a plain store on arm64 and x86-64 - so the
    /// stats read it from any thread (lane hardfix3 D6: the blocks a cache
    /// holds are summed from these when asked, `heldBlocks`, instead of four
    /// counter updates on every allocation and free).
    counts: [2][cache_class_count]u8 = @splat(@splat(0)),
    slots: [2][cache_class_count][cache_depth]u32 = undefined,
    next: ?*AgentCache = null,

    /// The agent's general allocator: this cache on its thread, the shared
    /// path elsewhere.
    pub fn allocator(self: *AgentCache) std.mem.Allocator {
        return general.agentAllocator(self);
    }

    inline fn setCount(self: *AgentCache, pi: usize, class: usize, count: usize) void {
        @atomicStore(u8, &self.counts[pi][class], @intCast(count), .monotonic);
    }

    /// The blocks its stacks hold for partition `pi` (0 objects, 1 bytes):
    /// out of their spans, counted live in their buckets, and no one's.
    fn stackedBlocks(self: *AgentCache, pi: usize) usize {
        var n: usize = 0;
        for (0..cache_class_count) |class| n += @atomicLoad(u8, &self.counts[pi][class], .monotonic);
        return n;
    }

    /// Their bytes.
    fn stackedBytes(self: *AgentCache, pi: usize) usize {
        var n: usize = 0;
        for (0..cache_class_count) |class| n += @as(usize, @atomicLoad(u8, &self.counts[pi][class], .monotonic)) * general_slot_div[class].block_bytes;
        return n;
    }

    /// The blocks this cache holds for partition `pi` now: its stacks, and -
    /// the window agent's, objects - the quarantine's entries it owns (M8-1:
    /// held in the quarantine, still counted live in their bucket). On the
    /// window agent's thread, or with no task running.
    pub fn heldBlocks(self: *AgentCache, pi: usize) usize {
        var n = self.stackedBlocks(pi);
        const e = self.engine;
        if (pi == 0 and e.quarantine.window_cache.load(.monotonic) == self) {
            const entries = e.quarantineEntries();
            for (entries[0..e.quarantine.count]) |raw| n += @intFromBool(raw & quarantine_tag_mask != 0);
        }
        return n;
    }

    /// Comptime-routed aligned slice allocation through this agent's cache:
    /// even when `alignment >= @alignOf(usize)`, a pointer-free `T` (such as
    /// 16-byte-aligned raw `u8` buffers) still routes to `.bytes`.
    pub fn allocAligned(self: *AgentCache, comptime T: type, comptime alignment: std.mem.Alignment, n: usize) Error![]align(alignment.toByteUnits()) T {
        comptime {
            if (alignment.toByteUnits() < @alignOf(T))
                @compileError("heap.allocAligned alignment must be >= @alignOf(T)");
        }
        const pid = comptime partitionForType(T);
        if (n == 0 or @sizeOf(T) == 0) return &.{};
        const total = std.math.mul(usize, @sizeOf(T), n) catch return error.OutOfMemory;
        const thread = platform.currentThreadToken();
        const raw = if (self.owner.load(.monotonic) == thread)
            try self.engine.cacheAlloc(self, pid, total, alignment, @returnAddress())
        else
            try self.engine.allocGeneral(pid, total, alignment.toByteUnits(), @returnAddress());
        const typed: [*]align(alignment.toByteUnits()) T = @ptrCast(@alignCast(raw));
        return typed[0..n];
    }

    /// Comptime-routed aligned slice free through this agent's cache.
    pub fn freeAligned(self: *AgentCache, memory: anytype, comptime alignment: std.mem.Alignment) void {
        const info = @typeInfo(@TypeOf(memory));
        if (info != .pointer or info.pointer.size != .slice)
            @compileError("heap.freeAligned expects a slice");
        const T = info.pointer.child;
        const pid = comptime partitionForType(T);
        if (memory.len == 0 or @sizeOf(T) == 0) return;
        const total = @sizeOf(T) * memory.len;
        const raw: [*]u8 = @ptrCast(@constCast(memory.ptr));
        const thread = platform.currentThreadToken();
        if (self.owner.load(.monotonic) == thread) {
            self.engine.cacheFree(self, pid, raw, total, alignment, thread);
        } else {
            self.engine.freeGeneral(raw, total, alignment.toByteUnits());
        }
    }
};

// ============================================================================
// The quarantine
// ============================================================================

/// M8-1: low 4 bits of a quarantine entry tag cached-class general `.objects`
/// blocks owned by the window agent's `AgentCache` (`class + 1` in `1..14`;
/// `0` = a span's own: a large block, or a general one another cache or the
/// shared path freed). All block addresses are 16-byte aligned, so low 4 bits
/// are always 0 on real addresses. A State block, an Instance slot or a
/// satellite has no entry of its own: its span has one (`Quarantine.spans`).
const quarantine_tag_mask: usize = 0xf;

/// What the frees of one span's State or satellite blocks need of it, read once
/// for a run of them (`Engine.readSpanFrees`): none of it changes while the
/// span is open, and a span never changes bucket. A cache line each, in the
/// order a free reads it.
const SpanFrees = struct {
    /// The span: its blocks' addresses over `span_bytes`. 0, which no address
    /// of a heap has: none read yet.
    key: usize align(64) = 0,
    block_bytes: u32 = 0,
    /// `block_bytes` for a span of nodes' blocks, and 0 for any other: what a
    /// free of a node must find.
    node_bytes: u32 = 0,
    /// Where their States lie.
    parts: NodeParts = .none,
    /// The same for a span of the other objects' State blocks.
    state_bytes: u32 = 0,
    div: classes.BlockDiv = .{ .reciprocal = 0 },
    span: u32 = no_span,
    map: *[map_words]u64 = undefined,
    bucket: *Bucket = undefined,
    entry: *SpanEntry = undefined,

    comptime {
        if (@sizeOf(SpanFrees) != 64) @compileError("what the frees of a span need is a cache line");
    }
};

/// The same for a span of Instance slots: every one is a slot of the one
/// Instance bucket.
const SlotFrees = struct {
    key: usize align(32) = 0,
    map: *[map_words]u64 = undefined,
    entry: *SpanEntry = undefined,
    span: u32 = no_span,
};

/// An allocated block's pair of bits in its span's slot map, as a free found it.
const Allocated = struct {
    word: *u64,
    /// The word, and the low bit of the pair in it.
    old: u64,
    bit: u64,

    /// Slot `slot`'s, or null when it is not allocated.
    fn of(map: *[map_words]u64, slot: usize) callconv(hot) ?Allocated {
        comptime std.debug.assert(@backingInt(SlotState.allocated) == 1);
        const word = &map[slot / 32];
        const bit = @as(u64, 1) << @as(u6, @truncate(slot *% 2));
        const old = @atomicLoad(u64, word, .monotonic);
        if (old & (bit * 3) != bit) return null;
        return .{ .word = word, .old = old, .bit = bit };
    }

    /// The quarantine holds it. The word's other slots change only on this
    /// thread or under the lock held: no agent cache holds a State block or an
    /// Instance slot. The write is atomic for the readers that hold neither
    /// (`slotGet`).
    inline fn hold(at: Allocated) void {
        comptime std.debug.assert(@backingInt(SlotState.held_young) == 3);
        @atomicStore(u64, at.word, at.old | at.bit << 1, .monotonic);
    }
};

/// The high bit of each slot's pair: set in a held slot's, alone (`10`) when it
/// was held at the last pass.
const pair_high: u64 = 0xaaaa_aaaa_aaaa_aaaa;
/// The low bit: set alone (`01`) in an allocated slot's.
const pair_low: u64 = pair_high >> 1;

/// The draws of a pass (`Engine.pass`), from the heap's generator: 64 bits at a
/// time, each bit set with the probability asked for, on its own.
pub const PassDraws = struct {
    prng: std.Random.DefaultPrng,

    inline fn word(draws: *PassDraws) u64 {
        return draws.prng.next();
    }

    /// Each bit set with probability `sixteenths` / 16: read as four binary
    /// places, from the last, a place of 1 is an OR with a random word and one
    /// of 0 an AND, each of which halves the odds it is given and the OR adds a
    /// half. The places after the last 1 change nothing and take no draw.
    pub inline fn oneIn(draws: *PassDraws, sixteenths: u5) u64 {
        if (sixteenths == 16) return std.math.maxInt(u64);
        var bits: u64 = 0;
        inline for (0..4) |place| {
            if (sixteenths >> place & 1 != 0) {
                bits |= draws.word();
            } else if (sixteenths & ((1 << place) - 1) != 0) {
                bits &= draws.word();
            }
        }
        return bits;
    }
};

/// The spans whose `SpanFrees` are kept, each in the place its address names. A
/// tree's teardown frees by turns into its elements' spans (each interface
/// draws one of `random_buckets`) and its texts'.
const span_frees_kept: usize = 32;
/// The same for the Instance spans (`SlotFrees`), 512 slots each.
const slot_frees_kept: usize = 8;
/// M8-4c: inline quarantine buffer inside `Engine`'s already-committed page so
/// idle/empty Browsers commit 0 external `layout.quarantine` pages (-16 KiB).
const quarantine_inline_cap: usize = 512;
/// The same for its list of spans: what a cap of nodes' blocks lies in, many
/// times over.
const quarantine_inline_spans: usize = 256;

/// The task-scoped quarantine. WHAT IT PROMISES of a pointer-bearing block (a
/// State block, an Instance slot, a general objects block) freed on the window
/// agent's thread while its event loop runs a task:
///
/// - IT IS HELD: zeroed (a general block's first 1 KiB), and issued to nobody,
///   so a stale pointer to it meets no other object. Until the task ends, if
///   the task frees less than half the cap (`Config.quarantine_cap`).
/// - FOR AT LEAST A QUARTER OF THE CAP'S LATER FREES in a task that frees
///   more, and a general block for an eighth. A page that frees a block and
///   allocates at once to get it back, with a stale pointer to it still in
///   hand, does not, wherever it stands in the quarantine when it does this.
/// - AFTER THAT IT LEAVES AT RANDOM, on its own draw, when what is held passes
///   the cap, down to three quarters of it (`Engine.pass`): which block comes
///   back, and when, does not follow from its neighbours or from the order of
///   the frees.
/// - WHAT LEAVES EARLY: a block larger than three quarters of the cap is not
///   held at all (nor is one larger than the cap in Chromium's); and with no
///   memory left for the list, a block it has no room for. The cap holds in
///   each case.
/// - A DOUBLE FREE IS CAUGHT AT THE CALL throughout: held or let go, the
///   block's slot is not `allocated`. A write after free is caught when the
///   block is issued again.
///
/// Not held: bytes blocks (they hold no pointer), a block freed on another
/// thread, and one freed with no task running.
const Quarantine = struct {
    /// The thread whose frees are held now: the window agent's, while its event
    /// loop runs a turn (`beginTask` .. `endTask`); 0, no thread's token, at
    /// any other time and in a heap with no quarantine. Read by every thread
    /// that frees.
    holder: std.atomic.Value(usize) = .init(0),
    /// The window agent's cache owning tagged (`entry & 0xf != 0`) entries
    /// (M8-1). Mutated on the window thread (or under `objects.mutex` on
    /// `detachAgent`); atomic because worker threads check it on `detachAgent`
    /// concurrently with the window thread's lock-free `cacheFree`.
    window_cache: std.atomic.Value(?*AgentCache) = .init(null),
    /// What it holds, and past how many bytes the next pass (`Engine.pass`)
    /// comes: read by every free that is held. Where more leaves between two
    /// passes than came (`Engine.hold`), the next one comes sooner by as much.
    held_bytes: usize = 0,
    next_pass: usize = 0,
    /// Over the heap's life: blocks held, those of them let go before their
    /// task ended, and the rounds of draws its passes made.
    total_held: usize = 0,
    total_evicted: usize = 0,
    total_rounds: usize = 0,

    // TWO LISTS. A State block, an Instance slot or a satellite is held in its
    // span: the span is listed, once, and WHICH of its blocks are held is
    // nowhere else than in its slot map (`.quarantined`, or `.held_young` since
    // the last pass; lane parse2, GitHub #679). Such a free writes its slot's
    // state and its span's counts and is done, and the task's end walks the
    // span's map once, a word of 32 slots at a time. It was one entry a block,
    // each released alone: about 400 instructions a block, two blocks a node.
    //
    // Browsers pay for freed blocks a batch at a time too: libpas logs a
    // thread's frees and gives them back per page (pas_thread_local_cache.h
    // `deallocation_log`, pas_thread_local_cache.c, WebKit 6ab8092a1a86), cppgc
    // sweeps a page's dead neighbours into one free-list entry (sweeper.cc
    // SweepNormalPage, V8 0811b5a8edf8), and PartitionAlloc's quarantine of a
    // thread with tasks purges whole at a task's end
    // (scheduler_loop_quarantine.h, Chromium 34c6fe708c94).
    //
    // A general block has an entry of its own: it comes back through a small
    // stack of its agent's cache, which many at once would spill.

    /// The spans listed, of State, Instance and satellite blocks, by index
    /// (`Engine.spansTop`).
    spans: usize = 0,
    /// The first `old_spans` were listed at the last pass. Every old block of a
    /// span is in one of them, and `old_span_bytes` is what those blocks take.
    old_spans: usize = 0,
    old_span_bytes: usize = 0,
    /// Entries committed for the spans' list at the end of `layout.quarantine`,
    /// from which it grows down; 0 while it fits in `inline_spans`.
    committed_spans: usize = 0,

    /// The general and the large blocks held, and their bytes.
    count: usize = 0,
    block_bytes: usize = 0,
    /// The first `old_blocks` entries are old, and the first `waiting` were
    /// held at the last mark (`Engine.markBlocks`): old at the next.
    old_blocks: usize = 0,
    waiting: usize = 0,
    /// The next mark comes when this much is held: an eighth of the cap freed
    /// since the last. What is let go in between lowers it by as much.
    next_mark: usize = 0,
    /// The general blocks' part of what is held, in 256ths, at the last mark or
    /// pass: their part of what must go.
    share: usize = 0,
    /// Of what must go, the bytes that are theirs and have not gone yet; below
    /// zero when a block that went was larger than what was owed.
    owed: isize = 0,
    /// What was held when `owed` was last worked out.
    settled: usize = 0,
    /// Whether `layout.quarantine` has been committed for them (false while
    /// `count` fits in `inline_entries`: M8-4c).
    using_external: bool = false,
    /// Entries committed in `layout.quarantine` when `using_external`.
    committed: usize = 0,

    /// The spans last freed into (`span_frees_kept`, `slot_frees_kept`).
    frees: [span_frees_kept]SpanFrees = @splat(.{}),
    slot_frees: [slot_frees_kept]SlotFrees = @splat(.{}),
    inline_spans: [quarantine_inline_spans]u32 = undefined,
    inline_entries: [quarantine_inline_cap]u64 = undefined,

    /// Nothing is held, and a task may begin.
    fn empty(q: *Quarantine, cap: usize) void {
        q.held_bytes = 0;
        q.next_pass = Engine.firstPass(cap);
        q.spans = 0;
        q.old_spans = 0;
        q.old_span_bytes = 0;
        q.count = 0;
        q.block_bytes = 0;
        q.old_blocks = 0;
        q.waiting = 0;
        q.next_mark = Engine.markInterval(cap);
        q.share = 0;
        q.owed = 0;
        q.settled = 0;
    }
};

// ============================================================================
// The engine
// ============================================================================

pub const Error = error{OutOfMemory};

pub const Stats = struct {
    node: PartitionStats,
    /// Node-linked satellites in the cage (batch B2).
    satellite: PartitionStats = .{},
    /// The objects partition: its span figures, and its State blocks' and
    /// Instance slots' live and total figures.
    objects: PartitionStats,
    /// The objects partition's general blocks (batch B): live and total
    /// figures only - their spans are counted in `objects`.
    general_objects: PartitionStats = .{},
    bytes: PartitionStats,
    quarantine_blocks: usize,
    quarantine_bytes: usize,
    /// Committed bytes in `layout.quarantine` (0 while inline buffer suffices: M8-4c).
    quarantine_external_bytes: usize = 0,
    quarantine_total_held: usize,
    quarantine_total_evicted: usize,
};

/// One leak report line: blocks alive in a bucket, by allocation site where
/// the heap records sites (a type's name, or a return address).
pub const LeakLine = struct {
    partition: PartitionId,
    block_bytes: usize,
    count: usize,
    /// The State type's name, where the block was made typed.
    type_name: ?[]const u8,
    /// The allocation's return address, where it was made untyped.
    return_address: usize,
    /// General memory (batch B): a bytes block, a huge block, or an objects
    /// block the general allocator made.
    general: bool = false,
};

/// A site: a typed allocation names its type; an untyped one its return
/// address, tagged in the top bit.
pub const Site = struct {
    name: []const u8,

    pub fn of(comptime T: type) *const Site {
        return &struct {
            const site: Site = .{ .name = @typeName(T) };
        }.site;
    }
};
const site_return_tag: usize = @as(usize, 1) << (@bitSizeOf(usize) - 1);
/// An untyped site the general allocator recorded (batch B): its blocks are
/// general memory, whose leak a test build fails on (BrowserScope's end).
const site_general_tag: usize = @as(usize, 1) << (@bitSizeOf(usize) - 2);

pub const Engine = struct {
    magic: u64 = magic_value,
    heap: *BrowserHeap,
    config: Config,
    checks: Checks = .panic,
    last_violation: ?Violation = null,
    /// A test's count of the slot map words the agents' caches changed with a partition's lock held (`takeSlots`, `giveBack`).
    cache_map_writes: if (builtin.is_test) usize else void = if (builtin.is_test) 0 else {},
    page: usize,
    node: Partition,
    /// Node-linked satellites in the cage's upper half (batch B2): window
    /// agent only, no lock.
    satellite: Partition,
    objects: Partition,
    /// The page's bytes (batch B): empty (lo == hi) in a rung without
    /// general pools, where general memory stays on the host's allocator.
    bytes: Partition,
    node_buckets: [node_bucket_count]Bucket,
    satellite_buckets: [satellite_bucket_count]Bucket,
    objects_buckets: [objects_bucket_count]Bucket,
    bytes_buckets: [bytes_bucket_count]Bucket,
    quarantine: Quarantine = .{},
    prng: std.Random.DefaultPrng,
    /// The Browser's draw for `randomBucket`.
    halves: HalfDraw = .{},
    /// The engine's clock, ms: what the window agent's loop last read
    /// (`setNow`), so a free never reads a clock.
    now_ms: std.atomic.Value(u32) = .init(0),
    /// The clock when the partitions that keep spans by need last looked
    /// (`giveBackUnneeded`).
    need_looked_ms: u32 = 0,
    /// The bug-finding run's retired spans now.
    retired: std.atomic.Value(usize) = .init(0),
    /// Called once a partition passes 90% of its address space, after the
    /// quarantine is purged and every empty span decommitted (design 5.4).
    pressure_hook: ?PressureHook = null,
    /// Called once after each `askOfFree`, when something that a thread freed in a partition that threads share waits for its idle pass: such a heap, a
    /// Profile's, has no loop that would look for it (GitHub #2197). Under the partition's lock, inside a free: it takes no lock and frees nothing.
    free_hook: ?FreeHook = null,
    asks_of_free: std.atomic.Value(bool) = .init(false),
    /// A test build's failure injector (design 7 batch A item 1): asked
    /// before a span opens, as the state arena's chunk growth asked its
    /// backing allocator, so a scope made over std.testing's FailingAllocator
    /// still fails its State allocations in checkAllAllocationFailures
    /// sweeps. False fails the allocation with OutOfMemory.
    grow_hook: ?GrowHook = null,
    /// A test's failure injector at the cold point (`hostRealms`): false
    /// fails it with OutOfMemory, as `grow_hook` fails a span's opening.
    realm_hook: ?GrowHook = null,
    /// Whether the objects partition's State and Instance buckets are
    /// written: from the start in a Browser's heap; in a general heap from
    /// its first worker realm (`hostRealms`). Read by the passes over the
    /// partitions (never by an allocation), which skip them until then.
    realms: std.atomic.Value(bool) = .init(true),
    /// Shared metadata pool across all three partitions (M8-4c: saves 32 KiB
    /// per Browser by placing `node`, `objects`, and `bytes` chunks, caches,
    /// and run tables in one committed OS page instead of three). Guarded by
    /// `meta_pool_mutex` (cold paths only: new chunk every 56 spans or attach).
    meta_pool_mutex: std.Io.Mutex = .init,
    meta_pool_base: usize = 0,
    meta_pool_bytes: usize = 0,
    meta_pool_used: usize = 0,
    meta_pool_hi: usize = 0,
    /// The agents' general-memory caches (batch B): those attached now, and
    /// those detached for reuse. Under the objects partition's lock.
    caches: ?*AgentCache = null,
    free_caches: ?*AgentCache = null,
    /// Allocation/free observer (Batch C item 5, `[V2] D8`), only invoked when
    /// `alloc_log_compiled` is true (Debug or `-Dheap-alloc-log=true`).
    alloc_observer: ?AllocObserver = null,
    /// What one thread frees while it asks (`watchFrees`), in the builds that
    /// have the observer.
    free_watch: if (alloc_log_compiled) FreeWatch else void = if (alloc_log_compiled) .{} else {},

    const FreeWatch = struct {
        /// The token of the thread that asked, 0 for none. Every thread that
        /// frees reads it; only that thread counts.
        thread: std.atomic.Value(usize) = .init(0),
        frees: usize = 0,
    };

    /// Count the blocks the calling thread frees from here until
    /// `endFreeWatch`: dom.plain_teardown's Debug check that a node's
    /// destruction chain frees nothing. One watch at a time: false, and
    /// nothing is counted, while another thread has one - a page and its
    /// workers, whose objects are one heap's, each check their own.
    pub fn watchFrees(self: *Engine) bool {
        if (comptime !alloc_log_compiled) return false;
        if (self.free_watch.thread.cmpxchgStrong(0, platform.currentThreadToken(), .acquire, .monotonic) != null) return false;
        self.free_watch.frees = 0;
        return true;
    }

    /// How many it freed: for the thread that `watchFrees` answered true.
    pub fn endFreeWatch(self: *Engine) usize {
        if (comptime !alloc_log_compiled) return 0;
        const freed = self.free_watch.frees;
        self.free_watch.thread.store(0, .release);
        return freed;
    }

    pub fn setAllocObserver(self: *Engine, observer: ?AllocObserver) void {
        self.alloc_observer = observer;
    }

    fn noteAlloc(self: *const Engine, pid: PartitionId, size: usize, address: usize) callconv(hot) void {
        if (comptime !alloc_log_compiled) return;
        if (self.alloc_observer) |obs| obs.on_alloc(obs.context, pid, size, address);
    }

    inline fn noteFree(self: *Engine, pid: PartitionId, address: usize) void {
        if (comptime !alloc_log_compiled) return;
        const watching = self.free_watch.thread.load(.monotonic);
        if (watching != 0 and watching == platform.currentThreadToken()) self.free_watch.frees += 1;
        if (self.alloc_observer) |obs| obs.on_free(obs.context, pid, address);
    }

    pub const magic_value: u64 = 0x4352_414e_4553_4e31; // "CRANESN1"

    pub const GrowHook = struct {
        context: *anyopaque,
        call: *const fn (context: *anyopaque) bool,
    };

    pub const PressureHook = struct {
        context: *anyopaque,
        call: *const fn (context: *anyopaque, partition: PartitionId) void,
    };

    pub const FreeHook = struct {
        context: *anyopaque,
        call: *const fn (context: *anyopaque) void,
    };

    /// Where a heap's engine is: after its header, in the header's super
    /// page of the metadata window.
    const engine_offset: usize = std.mem.alignForward(usize, @sizeOf(BrowserHeap), 64);

    comptime {
        if (engine_offset + @sizeOf(Engine) + @as(usize, @intCast(layout.header_offset % super_page)) > super_page and layout.window_bytes != 0)
            @compileError("the span engine's state does not fit its header's super page");
    }

    /// `heap`'s engine. Only after `init`.
    pub fn of(heap: *BrowserHeap) callconv(hot) *Engine {
        const engine: *Engine = @ptrFromInt(@intFromPtr(heap) + engine_offset);
        if (builtin.mode == .debug and engine.magic != magic_value) @panic("heap.Engine.of: a heap whose engine was not started");
        return engine;
    }

    /// What this heap has drawn at random is drawn anew, from `seed`: in the copy of a process, where every other copy has the same (GitHub
    /// #2337). On the window agent's thread, before the Browser has a node: one that is there already stays in the bucket that its kind had, and
    /// goes back to that one.
    pub fn drawAnew(engine: *Engine, seed: u64) void {
        engine.prng = .init(seed);
        engine.halves = .of(engine.prng.random());
    }

    /// Start `heap`'s engine: commit its state and lay out its partitions
    /// by the rung the heap got. `seed` seeds the quarantine's evictions
    /// (the Browser's random stream, so a seeded run replays them).
    pub fn init(heap: *BrowserHeap, config: Config, seed: u64) (Error || error{NotSupported})!*Engine {
        if (browser_heap.profile == .pointer32) return error.NotSupported;
        const page = heap.platform.page_size();
        const header_bytes = std.mem.alignForward(usize, @sizeOf(BrowserHeap), page);
        const state_end = std.mem.alignForward(usize, engine_offset + @sizeOf(Engine), page);
        const header_offset: usize = @intCast(layout.header_offset);
        // The state's pages; a general heap's but those wholly inside the
        // bucket arrays it does not use (`unusedRanges`), which stay
        // inaccessible - a stray read faults, never reads a zeroed bucket as
        // a live one ([ruling conc1-79]).
        if (state_end > header_bytes) {
            var at = header_bytes;
            if (config.general_heap) for (unusedRanges(page)) |hole| {
                if (hole.len == 0) continue;
                if (hole.start > at) heap.commit(header_offset + at, hole.start - at) catch return error.OutOfMemory;
                at = hole.start + hole.len;
            };
            if (state_end > at) heap.commit(header_offset + at, state_end - at) catch return error.OutOfMemory;
        }
        const engine: *Engine = @ptrFromInt(@intFromPtr(heap) + engine_offset);

        // The partitions' address space: inside the cage, `node` takes the
        // lower half and `satellite` (batch B2) takes the upper half past a
        // guard super page, so N10's future 32-bit links decode to both while
        // the two partitions never share a super page. In a rung without an
        // objects range, the cage splits 1/4 node, 1/4 satellite, 1/2 objects
        // (with guard super pages between).
        const cage_lo = heap.cage_lo + super_page;
        const cage_hi = heap.cage_hi - super_page;
        const node_lo = cage_lo;
        var node_hi: usize = undefined;
        var satellite_lo: usize = undefined;
        var satellite_hi: usize = undefined;
        var objects_lo: usize = @intCast(layout.objects.offset);
        var objects_hi: usize = @intCast(layout.objects.end());
        if (!heap.general_pools or layout.objects.bytes == 0) {
            const q1 = cage_lo + std.mem.alignBackward(usize, (cage_hi - cage_lo) / 4, super_page);
            const q2 = cage_lo + std.mem.alignBackward(usize, (cage_hi - cage_lo) / 2, super_page);
            node_hi = q1;
            satellite_lo = q1 + super_page;
            satellite_hi = q2;
            objects_lo = q2 + super_page;
            objects_hi = cage_hi;
        } else {
            const mid = cage_lo + std.mem.alignBackward(usize, (cage_hi - cage_lo) / 2, super_page);
            node_hi = mid;
            satellite_lo = mid + super_page;
            satellite_hi = cage_hi;
        }
        const pools: usize = @intCast(layout.meta_pools.offset);
        const total_pool_bytes: usize = @intCast(layout.meta_pools.bytes);
        // The bytes range, in the full rung only (batch B).
        const bytes_lo: usize = if (heap.general_pools) @intCast(layout.bytes.offset) else 0;
        const bytes_hi: usize = if (heap.general_pools) @intCast(layout.bytes.end()) else 0;

        // The fields one by one: a struct literal writes the bucket arrays
        // too - `undefined` is 0xAA in a safe build, the release console's -
        // and so every page of the state, used or not (GH #413, #413-4: a
        // Profile's 252 KB of buckets, all resident for the 166 it uses).
        engine.magic = magic_value;
        engine.heap = heap;
        engine.config = config;
        engine.checks = .panic;
        engine.last_violation = null;
        engine.page = page;
        engine.node = partitionAt(.node, node_lo, node_hi, page);
        engine.satellite = partitionAt(.satellite, satellite_lo, satellite_hi, page);
        engine.objects = partitionAt(.objects, objects_lo, objects_hi, page);
        engine.bytes = partitionAt(.bytes, bytes_lo, bytes_hi, page);
        engine.quarantine = .{};
        engine.prng = .init(seed);
        engine.halves = .{};
        engine.now_ms = .init(0);
        engine.need_looked_ms = 0;
        engine.retired = .init(0);
        engine.pressure_hook = null;
        engine.free_hook = null;
        engine.asks_of_free = .init(false);
        engine.grow_hook = null;
        engine.realm_hook = null;
        engine.realms = .init(!config.general_heap);
        engine.meta_pool_mutex = .init;
        engine.meta_pool_base = pools;
        engine.meta_pool_bytes = total_pool_bytes;
        engine.meta_pool_used = 0;
        engine.meta_pool_hi = 0;
        engine.caches = null;
        engine.free_caches = null;
        engine.alloc_observer = null;
        engine.halves = .of(engine.prng.random());
        if (!config.general_heap) {
            for (&engine.node_buckets, 0..) |*b, i| b.* = bucketShape(.node, i);
            for (&engine.satellite_buckets, 0..) |*b, i| b.* = bucketShape(.satellite, i);
            for (engine.objects_buckets[0..general_objects_base], 0..) |*b, i| b.* = bucketShape(.objects, i);
        }
        for (engine.objects_buckets[general_objects_base..], general_objects_base..) |*b, i| b.* = bucketShape(.objects, i);
        for (&engine.bytes_buckets, 0..) |*b, i| b.* = bucketShape(.bytes, i);
        return engine;
    }

    /// A page-aligned part of the state, from the heap's header (its start
    /// and length in bytes).
    const StateRange = struct { start: usize, len: usize };

    /// The pages wholly inside the bucket arrays a general heap does not
    /// use until it hosts a worker realm, or never - the node and satellite
    /// buckets, and the objects partition's State and Instance buckets -
    /// lowest first: what it leaves uncommitted.
    fn unusedRanges(page: usize) [3]StateRange {
        const node_at = engine_offset + @offsetOf(Engine, "node_buckets");
        const satellite_at = engine_offset + @offsetOf(Engine, "satellite_buckets");
        var ranges = [3]StateRange{
            interior(node_at, node_bucket_count * @sizeOf(Bucket), page),
            interior(satellite_at, satellite_bucket_count * @sizeOf(Bucket), page),
            stateRange(page),
        };
        sorting.stable(StateRange, &ranges, {}, struct {
            fn lessThan(_: void, a: StateRange, b: StateRange) bool {
                return a.start < b.start;
            }
        }.lessThan);
        return ranges;
    }

    /// The pages wholly inside the objects partition's State and Instance
    /// buckets (`hostRealms` commits and writes them).
    fn stateRange(page: usize) StateRange {
        return interior(engine_offset + @offsetOf(Engine, "objects_buckets"), general_objects_base * @sizeOf(Bucket), page);
    }

    /// The whole pages of [at, at + len).
    fn interior(at: usize, len: usize, page: usize) StateRange {
        const first = std.mem.alignForward(usize, at, page);
        const end = std.mem.alignBackward(usize, at + len, page);
        return if (end > first) .{ .start = first, .len = end - first } else .{ .start = first, .len = 0 };
    }

    /// The bytes a general heap leaves uncommitted, with pages of `page`
    /// bytes (a test's figure).
    pub fn generalHeapUnusedBytes(page: usize) usize {
        var total: usize = 0;
        for (unusedRanges(page)) |hole| total += hole.len;
        return total;
    }

    /// Whether the objects partition's State and Instance buckets are
    /// written (`realms`).
    pub fn realmsHosted(self: *const Engine) bool {
        return self.realms.load(.acquire);
    }

    /// The cold point: before a worker realm's first State or Instance
    /// block, a general heap commits and writes its objects partition's
    /// State and Instance buckets - once, under the objects lock. A
    /// Browser's heap has them from its start: one load. Out of memory, the
    /// buckets stay uncommitted and unwritten, and the next call tries
    /// again. From the worker's start (html worker_host attachWorkerCache),
    /// before its agent and realm exist.
    pub fn hostRealms(self: *Engine) Error!void {
        if (self.realms.load(.acquire)) return;
        std.Io.Threaded.mutexLockUncancelable(&self.objects.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.objects.mutex);
        if (self.realms.load(.monotonic)) return;
        if (self.realm_hook) |hook| if (!hook.call(hook.context)) return error.OutOfMemory;
        const range = stateRange(self.page);
        if (range.len != 0) self.heap.commit(@as(usize, @intCast(layout.header_offset)) + range.start, range.len) catch return error.OutOfMemory;
        for (self.objects_buckets[0..general_objects_base], 0..) |*b, i| b.* = bucketShape(.objects, i);
        self.realms.store(true, .release);
    }

    fn partitionAt(id: PartitionId, lo: usize, hi: usize, page: usize) Partition {
        const table = @as(usize, @intCast(layout.span_table.offset)) + lo / span_bytes * @as(usize, @intCast(browser_heap.span_entry_bytes));
        const map = @as(usize, @intCast(layout.bitmaps.offset)) + lo / span_bytes * @as(usize, @intCast(browser_heap.slot_map_bytes));
        return .{
            .id = id,
            .lo = lo,
            .hi = hi,
            .limit = hi,
            .frontier = lo,
            .data_hi = lo,
            .table_hi = std.mem.alignBackward(usize, table, page),
            .map_hi = std.mem.alignBackward(usize, map, page),
        };
    }

    fn bucketShape(pid: PartitionId, index: usize) Bucket {
        // General buckets (the bytes partition's, and the objects
        // partition's past its State buckets): the general classes, then
        // the large runs (bytes uses a single coalescing pool sentinel).
        if (pid == .bytes or (pid == .objects and index >= general_objects_base)) {
            const local = if (pid == .bytes) index else index - general_objects_base;
            if (local < GeneralClasses.count) {
                const bytes = GeneralClasses.bytes(local);
                return .{
                    .block_bytes = @intCast(bytes),
                    .fill_bytes = @intCast(bytes),
                    .slots = @intCast(span_bytes / bytes),
                    .kind = .class,
                    .general = true,
                };
            }
            if (pid == .bytes) {
                return .{ .block_bytes = 0, .fill_bytes = 0, .slots = 1, .run = 1, .kind = .large, .general = true };
            }
            const run = local - GeneralClasses.count + 1;
            return .{ .block_bytes = @intCast(run * span_bytes), .fill_bytes = @intCast(run * span_bytes), .slots = 1, .run = @intCast(run), .kind = .large, .general = true };
        }
        // Satellite buckets (batch B2): exact 16-B classes (`Classes`) up to
        // 4 KiB + 8/16 KiB, then large runs up to 2 MiB.
        if (pid == .satellite) {
            if (index < Classes.count) {
                const bytes = Classes.bytes(index);
                return .{
                    .block_bytes = @intCast(bytes),
                    .fill_bytes = @intCast(bytes),
                    .slots = @intCast(span_bytes / bytes),
                    .kind = .class,
                };
            }
            const run = index - Classes.count + 1;
            return .{ .block_bytes = @intCast(run * span_bytes), .fill_bytes = @intCast(run * span_bytes), .slots = 1, .run = @intCast(run), .kind = .large };
        }
        const class_end: usize = switch (pid) {
            .node => node_groups * Classes.count,
            .objects, .bytes => Classes.count,
            .satellite => invariant.fail(@src(), "satellite buckets returned above"),
        };
        if (index < class_end) {
            const bytes = Classes.bytes(index % Classes.count);
            return .{ .block_bytes = @intCast(bytes), .fill_bytes = @intCast(bytes), .slots = @intCast(span_bytes / bytes), .kind = .class, .node = pid == .node };
        }
        if (pid == .objects and index == instance_bucket)
            return .{ .block_bytes = instance_slot_bytes, .fill_bytes = instance_fill_bytes, .slots = @intCast(span_bytes / instance_slot_bytes), .kind = .instance };
        const run = index - class_end - @as(usize, if (pid == .objects) 1 else 0) + 1;
        return .{ .block_bytes = @intCast(run * span_bytes), .fill_bytes = @intCast(run * span_bytes), .slots = 1, .run = @intCast(run), .kind = .large };
    }

    // ------------------------------------------------------------------
    // Addresses
    // ------------------------------------------------------------------

    inline fn partition(self: *Engine, pid: PartitionId) *Partition {
        return switch (pid) {
            .node => &self.node,
            .satellite => &self.satellite,
            .objects => &self.objects,
            .bytes => &self.bytes,
        };
    }

    inline fn buckets(self: *Engine, pid: PartitionId) []Bucket {
        return switch (pid) {
            .node => &self.node_buckets,
            .satellite => &self.satellite_buckets,
            .objects => &self.objects_buckets,
            .bytes => &self.bytes_buckets,
        };
    }

    /// The written buckets of `pid`, for a pass over the partition, and the
    /// index of the first: a general heap's node and satellite buckets are
    /// never written, and its State and Instance buckets only from its
    /// first worker realm (`hostRealms`) - their pages are uncommitted.
    fn writtenBuckets(self: *Engine, pid: PartitionId) struct { first: usize, buckets: []Bucket } {
        return switch (pid) {
            .node, .satellite => if (self.config.general_heap) .{ .first = 0, .buckets = &.{} } else .{ .first = 0, .buckets = self.buckets(pid) },
            .objects => if (self.realms.load(.acquire)) .{ .first = 0, .buckets = &self.objects_buckets } else .{ .first = general_objects_base, .buckets = self.objects_buckets[general_objects_base..] },
            .bytes => .{ .first = 0, .buckets = &self.bytes_buckets },
        };
    }

    inline fn entry(self: *Engine, index: usize) *SpanEntry {
        return @ptrFromInt(self.heap.at(layout.span_table.offset) + index * @sizeOf(SpanEntry));
    }

    inline fn slotMap(self: *Engine, index: usize) *[map_words]u64 {
        return @ptrFromInt(self.heap.at(layout.bitmaps.offset) + index * (map_words * 8));
    }

    inline fn chunk(self: *Engine, _: *const Partition, id: u32) *Chunk {
        return @ptrFromInt(self.heap.window_base + self.meta_pool_base + @as(usize, id) * @sizeOf(Chunk));
    }

    inline fn spanAddress(self: *Engine, index: usize) usize {
        return self.heap.window_base + index * span_bytes;
    }

    fn partitionOfOffset(self: *Engine, offset: usize) ?PartitionId {
        if (offset >= self.node.lo and offset < self.node.hi) return .node;
        if (offset >= self.satellite.lo and offset < self.satellite.hi) return .satellite;
        if (offset >= self.objects.lo and offset < self.objects.hi) return .objects;
        if (offset >= self.bytes.lo and offset < self.bytes.hi) return .bytes;
        return null;
    }

    // A slot map's words are read and written atomically everywhere: the
    // general partitions' agent caches (batch B) move their own blocks'
    // states (allocated <-> cached) without the partition's lock while a
    // holder of it changes another slot of the same word (`mapShared`). Every
    // other word has one writer at a time - the node partition's thread, or
    // the holder of the objects lock - and changes with a load and a store.

    inline fn slotGet(map: *const [map_words]u64, slot: usize) SlotState {
        const word = @atomicLoad(u64, &map[slot / 32], .monotonic);
        return @fromBackingInt(@intCast(@as(u2, @truncate(word >> @intCast((slot % 32) * 2)))));
    }

    /// Set `slot`'s state; `shared` (`mapShared`): one atomic step, so a
    /// cache's lock-free move of another slot of the word is never lost.
    /// Otherwise a load and a store, for the word's one writer: the node
    /// partition's thread, or the holder of the objects lock.
    inline fn slotSet(map: *[map_words]u64, slot: usize, state: SlotState, shared: bool) void {
        const shift: u6 = @intCast((slot % 32) * 2);
        const mask = @as(u64, 3) << shift;
        const bits = @as(u64, @backingInt(state)) << shift;
        const word = &map[slot / 32];
        var old = @atomicLoad(u64, word, .monotonic);
        if (!shared) return @atomicStore(u64, word, (old & ~mask) | bits, .monotonic);
        while (@cmpxchgWeak(u64, word, old, (old & ~mask) | bits, .monotonic, .monotonic)) |actual| old = actual;
    }

    /// Whether an agent's cache may move a slot of one of `b`'s spans without
    /// the partition's lock: a general block's, never a State block's or an
    /// Instance slot's.
    inline fn mapShared(p: *const Partition, b: *const Bucket) bool {
        return p.id == .bytes or (p.id == .objects and (b.general or b.kind == .large));
    }

    /// Move `slot` from `.cached` (11) to `.allocated` (01) in one atomic
    /// bit-clear (M4: single arm64 `ldclr` with no CAS loop), returning
    /// whether the slot was `.cached`.
    inline fn slotClaimCached(map: *[map_words]u64, slot: usize) bool {
        const shift: u6 = @intCast((slot % 32) * 2);
        const prev = @atomicRmw(u64, &map[slot / 32], .And, ~(@as(u64, 2) << shift), .monotonic);
        return ((prev >> shift) & 3) == @backingInt(SlotState.cached);
    }

    /// Move `slot` from `.quarantined` (10) to `.cached` (11) in one atomic
    /// bit-set (M8-1: single arm64 `ldset` with no CAS loop).
    inline fn slotReleaseQuarantinedToCached(map: *[map_words]u64, slot: usize) void {
        const shift: u6 = @intCast((slot % 32) * 2);
        const prev = @atomicRmw(u64, &map[slot / 32], .Or, @as(u64, 1) << shift, .monotonic);
        if (((prev >> shift) & 3) != @backingInt(SlotState.quarantined)) {
            @branchHint(.cold);
            @panic("heap: a quarantined block left its quarantine state (allocator-hardening design 3.3)");
        }
    }

    /// Move `slot` from `from` to `to` in one atomic step; false, and no
    /// change, when it was not in `from` (an agent cache's free of a block
    /// not allocated: a double free).
    inline fn slotSwap(map: *[map_words]u64, slot: usize, from: SlotState, to: SlotState) bool {
        const shift: u6 = @intCast((slot % 32) * 2);
        const mask = @as(u64, 3) << shift;
        const word = &map[slot / 32];
        var old = @atomicLoad(u64, word, .monotonic);
        while (true) {
            if ((old & mask) >> shift != @backingInt(from)) return false;
            old = @cmpxchgWeak(u64, word, old, (old & ~mask) | (@as(u64, @backingInt(to)) << shift), .monotonic, .monotonic) orelse return true;
        }
    }

    /// The lowest free slot at or above `from`, below `slots`.
    fn findFree(map: *const [map_words]u64, from: usize, slots: usize) ?usize {
        var w = from / 32;
        const last = (slots + 31) / 32;
        while (w < last) : (w += 1) {
            const word = @atomicLoad(u64, &map[w], .monotonic);
            // A free slot is 00: both bits clear.
            var open = ~(word | (word >> 1)) & 0x5555_5555_5555_5555;
            if (w == from / 32) open &= ~((@as(u64, 1) << @intCast((from % 32) * 2)) - 1);
            if (open == 0) continue;
            const slot = w * 32 + @ctz(open) / 2;
            if (slot >= slots) return null;
            return slot;
        }
        return null;
    }

    /// The lowest allocated slot at or above `from`, below `slots`.
    fn findAllocated(map: *const [map_words]u64, from: usize, slots: usize) ?usize {
        var w = from / 32;
        const last = (slots + 31) / 32;
        while (w < last) : (w += 1) {
            const word = @atomicLoad(u64, &map[w], .monotonic);
            // An allocated slot is 01.
            var found = word & ~(word >> 1) & 0x5555_5555_5555_5555;
            if (w == from / 32) found &= ~((@as(u64, 1) << @intCast((from % 32) * 2)) - 1);
            if (found == 0) continue;
            const slot = w * 32 + @ctz(found) / 2;
            return if (slot < slots) slot else null;
        }
        return null;
    }

    // ------------------------------------------------------------------
    // Violations
    // ------------------------------------------------------------------

    fn violation(self: *Engine, v: Violation, address: usize) void {
        @branchHint(.cold);
        switch (self.checks) {
            .panic => std.debug.panic("heap: {s} (block {x}). In production this block would have gone to another owner; the allocator's checks end the process instead (allocator-hardening design 3.3).", .{ v.describe(), address }),
            .report => self.last_violation = v,
        }
    }

    /// The last violation a `report` heap recorded, cleared.
    pub fn takeViolation(self: *Engine) ?Violation {
        defer self.last_violation = null;
        return self.last_violation;
    }

    /// The node partition's owner check: the window agent's thread, the
    /// first that made a node block (design 3.7). False, and recorded, off
    /// it.
    inline fn onNodeThread(self: *Engine, address: usize, now: usize) bool {
        if (self.node.owner == now) return true;
        return self.takeNodeThread(address, now);
    }

    fn takeNodeThread(self: *Engine, address: usize, now: usize) bool {
        @branchHint(.cold);
        if (self.node.owner == 0) {
            self.node.owner = now;
            return true;
        }
        self.violation(.wrong_thread, address);
        return false;
    }

    // ------------------------------------------------------------------
    // Committing
    // ------------------------------------------------------------------

    fn commitMeta(self: *Engine, watermark: *usize, end: usize) Error!void {
        if (end <= watermark.*) return;
        const to = std.mem.alignForward(usize, end, self.page);
        self.heap.commit(watermark.*, to - watermark.*) catch return error.OutOfMemory;
        watermark.* = to;
    }

    fn poolAlloc(self: *Engine, _: *Partition, bytes: usize) Error!u32 {
        std.Io.Threaded.mutexLockUncancelable(&self.meta_pool_mutex);
        defer std.Io.Threaded.mutexUnlock(&self.meta_pool_mutex);
        return self.poolAllocLocked(bytes);
    }

    fn poolAllocLocked(self: *Engine, bytes: usize) Error!u32 {
        const at = std.mem.alignForward(usize, self.meta_pool_used, @sizeOf(Chunk));
        if (at + bytes > self.meta_pool_bytes) return error.OutOfMemory;
        const end = self.meta_pool_base + at + bytes;
        if (self.meta_pool_hi == 0) self.meta_pool_hi = self.meta_pool_base;
        try self.commitMeta(&self.meta_pool_hi, end);
        self.meta_pool_used = at + bytes;
        return @intCast(at / @sizeOf(Chunk));
    }

    /// Recommit the OS bitmap page covering `index` if idle reclaim decommitted
    /// it (M8-2). Caller holds `p.mutex` (or is on the window thread for `node`).
    fn ensureBitmapCommitted(self: *Engine, p: *Partition, index: usize) Error!void {
        const spans_per_page = self.page / (map_words * 8);
        const page_first = index & ~(spans_per_page - 1);
        const head = self.entry(page_first);
        if (head.flags & SpanEntry.flag_map_decommitted == 0) return;
        const page_off = @as(usize, @intCast(layout.bitmaps.offset)) + page_first * (map_words * 8);
        self.heap.recommit(page_off, self.page, false) catch return error.OutOfMemory;
        head.flags &= ~SpanEntry.flag_map_decommitted;
        p.stats.bitmap_pages_decommitted -|= 1;
    }

    /// Open a span (a run of `run` spans) for bucket `bi` at the frontier.
    fn openSpan(self: *Engine, p: *Partition, bi: u16) Error!u32 {
        const b = &self.buckets(p.id)[bi];
        const run: usize = b.run;
        var at = p.frontier;
        // A super page's first span is its guard (oss R19), and a run never
        // crosses a super page.
        if (at % super_page == 0) at += guard_bytes;
        if (at % super_page + run * span_bytes > super_page) at = std.mem.alignForward(usize, at, super_page) + guard_bytes;
        // Design §4.4: permanently skip the cage super page containing
        // 0xDDDDDDDD so a dereferenced bug-finding poisoned Link always faults.
        if (browser_heap.overlapsPoisonSuperPage(at, run * span_bytes)) {
            at = @as(usize, @intCast(browser_heap.poison_super_page_offset)) + super_page + guard_bytes;
        }
        const end = at + run * span_bytes;
        if (end > p.limit) return error.OutOfMemory;
        if (self.grow_hook) |hook| if (!hook.call(hook.context)) return error.OutOfMemory;
        // Data: whole super pages past their guard (Linux: one mprotect per
        // super page, design 5.3). Skip the uncommitted poison guard super page.
        while (p.data_hi < end) {
            const super_start = std.mem.alignBackward(usize, p.data_hi, super_page);
            if (browser_heap.overlapsPoisonSuperPage(super_start, super_page)) {
                p.data_hi = super_start + super_page;
                continue;
            }
            self.heap.commit(super_start + guard_bytes, super_page - guard_bytes) catch return error.OutOfMemory;
            p.data_hi = super_start + super_page;
        }
        const first = at / span_bytes;
        try self.commitMeta(&p.table_hi, @as(usize, @intCast(layout.span_table.offset)) + (first + run) * @sizeOf(SpanEntry));
        try self.commitMeta(&p.map_hi, @as(usize, @intCast(layout.bitmaps.offset)) + (first + run) * map_words * 8);
        try self.ensureBitmapCommitted(p, first);

        // Its place in the bucket's list.
        if (b.last == no_chunk or self.chunk(p, b.last).count == Chunk.chunk_spans) {
            const id = try self.poolAlloc(p, @sizeOf(Chunk));
            const c = self.chunk(p, id);
            c.* = .{ .masks = .{ 0, 0, 0 }, .next = no_chunk, .count = 0, .spans = undefined };
            if (b.last == no_chunk) b.first = id else self.chunk(p, b.last).next = id;
            b.last = id;
        }
        const c = self.chunk(p, b.last);
        const ordinal = c.count;
        c.spans[ordinal] = @intCast(first);
        c.count += 1;

        var sites: u32 = 0;
        if (self.config.record_sites) {
            // Sites take what the chunks leave: never the room a chunk
            // needs (each span of the partition in a chunk, each bucket's
            // partly filled one).
            const reserve = ((p.hi - p.lo) / span_bytes / Chunk.chunk_spans + self.buckets(p.id).len + 1) * @sizeOf(Chunk);
            const want = @as(usize, b.slots) * @sizeOf(usize);
            std.Io.Threaded.mutexLockUncancelable(&self.meta_pool_mutex);
            defer std.Io.Threaded.mutexUnlock(&self.meta_pool_mutex);
            if (std.mem.alignForward(usize, self.meta_pool_used, @sizeOf(Chunk)) + want + reserve <= self.meta_pool_bytes) {
                if (self.poolAllocLocked(want)) |id| {
                    sites = id + 1;
                } else |_| {}
            }
        }

        // Atomic: an agent cache's lock-free free reads it (batch B).
        @atomicStore(usize, &p.frontier, end, .release);
        self.entry(first).* = .{
            .bucket = bi,
            .state = .active,
            .slots = b.slots,
            .used = 0,
            .quarantined = 0,
            .hint = 0,
            .issued_hi = 0,
            .run = @intCast(run),
            .chunk = b.last,
            .ordinal = ordinal,
            .empty_since = self.now_ms.load(.monotonic),
            .sites = sites,
        };
        for (1..run) |k| self.entry(first + k).* = .{
            .bucket = bi,
            .state = .run_tail,
            .slots = 0,
            .used = 0,
            .quarantined = 0,
            .hint = 0,
            .issued_hi = 0,
            .run = 0,
            .chunk = @intCast(first),
            .ordinal = 0,
            .empty_since = 0,
            .sites = 0,
        };
        @memset(self.slotMap(first), 0);
        b.spans += 1;
        p.stats.spans_active += 1;
        p.stats.spans_empty += 1;
        p.stats.committed_span_bytes += run * span_bytes;
        p.stats.va_assigned = p.frontier - p.lo;
        self.setTier(p, b, self.entry(first), .room, true);
        self.setTier(p, b, self.entry(first), .empty, true);
        if (!p.stats.pressure_raised and (p.frontier - p.lo) * 10 >= (p.limit - p.lo) * 9) self.raisePressure(p);
        self.payForCommit(p, run * span_bytes);
        return @intCast(first);
    }

    fn setTier(self: *Engine, p: *Partition, b: *Bucket, e: *const SpanEntry, tier: Tier, on: bool) void {
        const c = self.chunk(p, e.chunk);
        const bit = @as(u64, 1) << @intCast(e.ordinal);
        const t = @backingInt(tier);
        const was = c.masks[t] & bit != 0;
        if (tier == .empty and was != on) {
            if (on) b.empty_count += 1 else b.empty_count -= 1;
        }
        if (on) {
            c.masks[t] |= bit;
            if (b.hints[t] == no_chunk or e.chunk < b.hints[t]) b.hints[t] = e.chunk;
        } else {
            c.masks[t] &= ~bit;
        }
    }

    /// The lowest span of `b` in `tier`.
    fn lowest(self: *Engine, p: *const Partition, b: *Bucket, tier: Tier) ?u32 {
        const t = @backingInt(tier);
        var id = b.hints[t];
        while (id != no_chunk) {
            const c = self.chunk(p, id);
            if (c.masks[t] != 0) {
                b.hints[t] = id;
                return c.spans[@ctz(c.masks[t])];
            }
            id = c.next;
        }
        b.hints[t] = no_chunk;
        return null;
    }

    /// Bring a released span back: commit it again and take it into its
    /// bucket's committed tiers, empty.
    fn reuseReleased(self: *Engine, p: *Partition, b: *Bucket, index: u32) Error!void {
        const e = self.entry(index);
        const was_retired = e.state == .retired;
        const bytes = @as(usize, e.run) * span_bytes;
        try self.ensureBitmapCommitted(p, index);
        self.heap.recommit(index * span_bytes, bytes, was_retired) catch return error.OutOfMemory;
        @memset(self.slotMap(index), 0);
        // What the span's pages read now: zero where the OS took them back,
        // or (darwin, MADV_FREE_REUSABLE) the bytes they held - what each
        // freed block's free left there (platform.decommitPages: "either
        // zero or the old bytes"; lesson architecture-a-decommitted-page-on-
        // macos-still-reads-its-old-bytes.md).
        // - A poisoning heap's freed slots read poison: start it over as
        //   zero, every slot never issued (`issued_hi` below).
        // - Production keeps `issued_hi`: a slot issued before is issued
        //   AGAIN, verified and zeroed as a reissue is. A general objects
        //   block past 1 KiB was zeroed on free only up to
        //   `general_objects_zero_cap` (design 3.4), so on darwin its tail
        //   still holds the last owner's bytes; counted as never issued, the
        //   tail went out unzeroed (lane hardfix3, P5: red on darwin at main
        //   a42968317). A slot at or past `issued_hi` was never issued since
        //   the span opened: it reads zero on every OS.
        if (self.config.fill == .poison) {
            @memset(@as([*]u8, @ptrFromInt(self.spanAddress(index)))[0..bytes], 0);
            e.issued_hi = 0;
        }
        const now_ms = self.now_ms.load(.monotonic);
        // A span the budget shed, wanted again before an idle turn could
        // have aged it out: one collection's churn is more than the budget
        // holds, and each cycle would decommit and commit it again. Its
        // bytes join the partition's boost, up to `empty_boost_max`: the
        // boost is the shortfall measured, a collection's churn where a
        // parser drops a document, a few spans where a loop barely misses
        // (D1b, [ruling hardfix3-2]; main a42968317's M8-4b thrash-adaptive
        // retention, in bytes and per partition - doubling reached the cap
        // after four spans and held 4 MB at dom.build-tree's peak).
        if (e.flags & SpanEntry.flag_shed != 0) {
            e.flags &= ~SpanEntry.flag_shed;
            if (now_ms -% e.empty_since < decommit_age_ms)
                p.empty_boost = @min(empty_boost_max, p.empty_boost + bytes);
        }
        e.hint = 0;
        e.state = .active;
        e.empty_since = now_ms;
        if (was_retired) {
            p.stats.spans_retired -= 1;
            _ = self.retired.fetchSub(1, .monotonic);
        } else p.stats.spans_decommitted -= 1;
        p.stats.spans_active += 1;
        p.stats.spans_empty += 1;
        p.stats.committed_span_bytes += bytes;
        self.setTier(p, b, e, .released, false);
        self.setTier(p, b, e, .room, true);
        self.setTier(p, b, e, .empty, true);
        self.payForCommit(p, bytes);
    }

    // ------------------------------------------------------------------
    // Allocation
    // ------------------------------------------------------------------

    /// A State block of `size`/`alignment` for `target`, ZEROED (its request's
    /// bytes). `site`: the type's site where the caller knows it. A node's is
    /// the State of a node's block, whose Instance's place nobody uses.
    pub fn alloc(self: *Engine, target: Target, size: usize, alignment: usize, site: ?*const Site, return_address: usize) Error![*]u8 {
        if (alignment > span_bytes) @panic("heap: an alignment past a span");
        switch (target) {
            .node => |kind| return (try self.allocNode(kind, size, alignment, site, return_address)).state,
            .objects => {
                const bytes = classes.requestBytes(size, alignment);
                if (bytes > max_block_bytes) return error.OutOfMemory;
                const bi: u16 = if (classes.classOf(size, alignment)) |class| @intCast(class) else largeBucket(.objects, runOf(bytes));
                std.Io.Threaded.mutexLockUncancelable(&self.objects.mutex);
                defer std.Io.Threaded.mutexUnlock(&self.objects.mutex);
                return self.allocIn(&self.objects, bi, size, site, return_address);
            },
        }
    }

    /// A node's block for a State of `size`/`alignment` (`node_head_bytes`): its
    /// two parts. All of it reads zero but the stamp, which its last occupant's
    /// free left, or 0: dead either way.
    fn allocNode(self: *Engine, kind: NodeKind, size: usize, alignment: usize, site: ?*const Site, return_address: usize) Error!InstanceBlocks {
        if (alignment > classes.natural_alignment) @panic("heap: a node's State past a block's own alignment");
        const whole = node_head_bytes + size;
        const bytes = classes.requestBytes(whole, alignment);
        if (bytes > max_block_bytes) return error.OutOfMemory;
        const bi: u16 = if (classes.classOf(whole, alignment)) |class| nodeBucket(kind, self.randomBucket(site), class) else largeBucket(.node, runOf(bytes));
        if (!self.onNodeThread(0, platform.currentThreadToken())) return error.OutOfMemory;
        const slot = try self.allocIn(&self.node, bi, whole, site, return_address);
        const place: *align(classes.natural_alignment) [instance_slot_bytes]u8 = @ptrCast(@alignCast(slot));
        return .{ .slot = place, .state = NodeParts.ofState(size, alignment).stateOf(place) };
    }

    /// The random bucket of a node interface, by its State type's site: the
    /// low 32 bits of its address, which no two sites of a binary under 4 GB
    /// share.
    inline fn randomBucket(self: *const Engine, site: ?*const Site) usize {
        return self.halves.half(@truncate(@intFromPtr(site orelse return 0)));
    }

    /// An Instance slot (32 bytes), its Instance bytes zero; its stamp is
    /// the slab's.
    pub fn allocInstance(self: *Engine) Error!*[instance_slot_bytes]u8 {
        std.Io.Threaded.mutexLockUncancelable(&self.objects.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.objects.mutex);
        const ptr = try self.allocIn(&self.objects, instance_bucket, instance_fill_bytes, null, 0);
        return @ptrCast(ptr);
    }

    pub const InstanceBlocks = struct {
        slot: *align(classes.natural_alignment) [instance_slot_bytes]u8,
        state: [*]align(classes.natural_alignment) u8,
    };

    /// An Instance and its State in one call, as Instance.init asks for them:
    /// a node's block, which holds both; for any other object `allocInstance`
    /// and `alloc` together, the objects lock taken once (lane hard1's P1, cut
    /// 4: two calls and two locks were part of the core's 17 ns a pair). A
    /// failure gives back what was made.
    pub fn allocInstanceWith(self: *Engine, target: Target, size: usize, alignment: usize, site: ?*const Site, return_address: usize) Error!InstanceBlocks {
        if (alignment > span_bytes) @panic("heap: an alignment past a span");
        const bytes = classes.requestBytes(size, alignment);
        if (bytes > max_block_bytes) return error.OutOfMemory;
        switch (target) {
            .node => |kind| return self.allocNode(kind, size, alignment, site, return_address),
            .objects => {
                const bi: u16 = if (classes.classOf(size, alignment)) |class| @intCast(class) else largeBucket(.objects, runOf(bytes));
                std.Io.Threaded.mutexLockUncancelable(&self.objects.mutex);
                defer std.Io.Threaded.mutexUnlock(&self.objects.mutex);
                const slot = try self.allocIn(&self.objects, instance_bucket, instance_fill_bytes, null, 0);
                const state = self.allocIn(&self.objects, bi, size, site, return_address) catch |err| {
                    self.freeIn(&self.objects, @intFromPtr(slot) - self.heap.window_base, instance_bucket, true, instance_fill_bytes, null);
                    return err;
                };
                return .{ .slot = @ptrCast(@alignCast(slot)), .state = @alignCast(state) };
            },
        }
    }

    /// `allocInstanceWith` for a State whose size, alignment and target the
    /// caller knows at compile time - a platform object's: with its slots
    /// claimed (`Claim`), each block is a bit taken, its state written, its
    /// address computed and its bytes checked. Null: out of memory, or a node
    /// made off the window agent's thread; nothing is kept then.
    pub inline fn allocInstanceTyped(self: *Engine, comptime target: Target, comptime size: usize, comptime alignment: usize, site: *const Site) ?InstanceBlocks {
        switch (target) {
            .node => |kind| return self.allocNodeTyped(kind, size, alignment, site),
            .objects => {
                const class = comptime classes.classOf(size, alignment) orelse @compileError("a State past the largest class is a run of spans: allocInstanceWith");
                std.Io.Threaded.mutexLockUncancelable(&self.objects.mutex);
                defer std.Io.Threaded.mutexUnlock(&self.objects.mutex);
                const slot = self.issue(.objects, &self.objects_buckets[instance_bucket], instance_slot_bytes, instance_fill_bytes, null) orelse return null;
                if (self.issue(.objects, &self.objects_buckets[class], Classes.bytes(class), size, site)) |state|
                    return .{ .slot = @ptrCast(slot), .state = state };
                self.freeIn(&self.objects, @intFromPtr(slot) - self.heap.window_base, instance_bucket, true, instance_fill_bytes, null);
                return null;
            },
        }
    }

    /// `allocNode` for a State known at compile time. Null as `allocInstanceTyped` gives it.
    inline fn allocNodeTyped(self: *Engine, comptime kind: NodeKind, comptime size: usize, comptime alignment: usize, site: *const Site) ?InstanceBlocks {
        const whole = node_head_bytes + size;
        const class = comptime classes.classOf(whole, alignment) orelse @compileError("a node's block past the largest class is a run of spans: allocInstanceWith");
        if (!self.onNodeThread(0, platform.currentThreadToken())) return null;
        const slot = self.issue(.node, self.nodeBucketOf(kind, class, site), Classes.bytes(class), whole, site) orelse return null;
        return .{ .slot = @ptrCast(slot), .state = (comptime NodeParts.of(Classes.bytes(class))).stateOf(@ptrCast(slot)) };
    }

    /// `alloc` for a type's block, all of it known at compile time but its
    /// site. Null as `allocInstanceTyped` gives it.
    pub inline fn allocTyped(self: *Engine, comptime target: Target, comptime size: usize, comptime alignment: usize, site: *const Site) ?[*]align(16) u8 {
        switch (target) {
            .node => |kind| return (self.allocNodeTyped(kind, size, alignment, site) orelse return null).state,
            .objects => {
                const class = comptime classes.classOf(size, alignment) orelse @compileError("a block past the largest class is a run of spans: alloc");
                std.Io.Threaded.mutexLockUncancelable(&self.objects.mutex);
                defer std.Io.Threaded.mutexUnlock(&self.objects.mutex);
                return self.issue(.objects, &self.objects_buckets[class], Classes.bytes(class), size, site);
            },
        }
    }

    /// The bucket of a node's State block: its kind's and class's, in the half
    /// its interface drew.
    inline fn nodeBucketOf(self: *Engine, comptime kind: NodeKind, comptime class: usize, site: ?*const Site) *Bucket {
        const first = comptime nodeBucket(kind, 0, class);
        return &self.node_buckets[first + self.randomBucket(site) * Classes.count];
    }

    /// The next block of bucket `b`, of a size known at compile time; null
    /// out of memory. `issueAny` for everything but a slot already claimed.
    inline fn issue(self: *Engine, comptime pid: PartitionId, b: *Bucket, comptime block_bytes: usize, comptime size: usize, site: ?*const Site) ?[*]align(16) u8 {
        const p = if (pid == .node) &self.node else &self.objects;
        const check = b.claim.check;
        if (b.claim.left == 0 or check == .any) {
            @branchHint(.unlikely);
            return self.issueAny(p, b, size, site, 0) catch null;
        }
        const block = takeClaimed(b, comptime if (pid == .node) instance_slot_bytes else block_bytes, size);
        if (check == .zero) {
            // All of its request's bytes read zero as its free left them.
            const zero = if (pid == .node)
                nodeReadsZero(size - node_head_bytes, block, (comptime NodeParts.of(block_bytes)).stateOf(@ptrCast(block)))
            else
                zeroSized(size, block);
            if (!zero) self.verifyIssued(p, b, block, size, false);
        }
        self.noteAlloc(p.id, size, @intFromPtr(block));
        return block;
    }

    /// Whether a freed node's block reads zero as its free left it: its Instance and its State, not its stamp.
    fn nodeReadsZero(comptime state_bytes: usize, slot: [*]align(16) const u8, state: [*]align(16) const u8) callconv(hot) bool {
        return zeroSized(instance_fill_bytes, slot) and zeroSized(state_bytes, state);
    }

    /// `verifyFreed` of a block of `p` about to be issued for `size` bytes, of its bucket `b`.
    fn verifyIssued(self: *Engine, p: *const Partition, b: *const Bucket, block: [*]u8, size: usize, fresh: bool) void {
        if (p.id != .node) return self.verifyFreed(block[0..size], fresh);
        const state = NodeParts.of(b.block_bytes).stateOf(@ptrCast(@alignCast(block)));
        self.verifyNode(block, state[0 .. size - node_head_bytes], fresh);
    }

    /// The same of a node's two parts: its stamp is neither read nor written.
    fn verifyNode(self: *Engine, slot: [*]u8, state: []u8, fresh: bool) void {
        self.verifyFreed(slot[0..instance_fill_bytes], fresh);
        self.verifyFreed(state, fresh);
    }

    /// The lowest slot the bucket has claimed and not issued is issued: its
    /// state, its count, its request's bytes. Its block's place, `apart` bytes
    /// from the next's (`Bucket.placeBytes`).
    inline fn takeClaimed(b: *Bucket, apart: usize, size: usize) [*]align(16) u8 {
        comptime std.debug.assert(@backingInt(SlotState.free) == 0 and @backingInt(SlotState.allocated) == 1);
        const claim = &b.claim;
        const bit = claim.left & (0 -% claim.left);
        claim.left ^= bit;
        // One writer a word: the node partition's thread, or the holder of the
        // objects lock (`slotSet`).
        const word = @atomicLoad(u64, claim.word, .monotonic);
        // Nothing changes a claimed slot but this: `free`, and a free of it is
        // refused (`freeIn`, `freeHeld`).
        if (builtin.mode == .debug) invariant.assert(word & (bit | bit << 1) == 0, @src());
        @atomicStore(u64, claim.word, word | bit, .monotonic);
        b.issued +%= 1;
        b.requested_total +%= size;
        const slot: usize = @ctz(bit) / 2;
        return @ptrCast(claim.base + slot *% (apart / @sizeOf(Claim.Sixteen)));
    }

    /// `issue` for any size, for a bucket with nothing claimed, and for a heap
    /// that poisons or records sites.
    fn issueAny(self: *Engine, p: *Partition, b: *Bucket, size: usize, site: ?*const Site, return_address: usize) Error![*]align(16) u8 {
        if (b.claim.left == 0) try self.claimWord(p, b);
        const claim = &b.claim;
        const block = takeClaimed(b, b.placeBytes(), size);
        // Production skips the read of a slot never issued, as hardened_malloc's
        // write_after_free_check runs only on a slab that was used before
        // (h_malloc.c allocate_small); a poisoning heap reads every block.
        if (claim.check != .none) self.verifyIssued(p, b, block, size, claim.fresh);
        const e = self.entry(claim.span);
        if (e.sites != 0) {
            const at = @intFromPtr(block) - self.spanAddress(claim.span);
            self.sitesOf(e)[at / b.placeBytes()] = if (site) |s| @intFromPtr(s) else return_address | site_return_tag;
        }
        self.noteAlloc(p.id, size, @intFromPtr(block));
        return block;
    }

    /// Claim free slots for the bucket's next blocks (`Claim`): those of the
    /// lowest word with one, in its lowest span with room. All of them were
    /// issued before or none was - the ones issued before first, they are the
    /// lower ones - so that one question answers for the claim.
    fn claimWord(self: *Engine, p: *Partition, b: *Bucket) Error!void {
        invariant.assert(b.claim.left == 0 and !b.general and b.kind != .large, @src());
        const index = try self.spanWithRoom(p, b);
        const e = self.entry(index);
        if (e.used == 0) self.leftEmpty(p, e);
        const map = self.slotMap(index);
        var w: usize = e.hint / claim_slots;
        var open = freePairs(map, w) & ~pairsBelow(e.hint % claim_slots);
        while (open == 0) {
            w += 1;
            invariant.assert(w * claim_slots < e.slots, @src());
            open = freePairs(map, w);
        }
        const first = w * claim_slots;
        open &= pairsBelow(@as(usize, e.slots) - first);
        invariant.assert(open != 0, @src());
        const issued_before = open & pairsBelow(@as(usize, e.issued_hi) -| first);
        const fresh = issued_before == 0;
        const take = if (fresh) open else issued_before;
        const n: u16 = @popCount(take);
        if (fresh) {
            e.issued_hi = @intCast(first + (63 - @as(usize, @clz(take))) / 2 + 1);
            b.fresh += n;
        }
        const left = open ^ take;
        e.hint = @intCast(first + if (left == 0) claim_slots else @ctz(left) / 2);
        self.slotsTaken(p, b, e, n);
        b.claim = .{
            .left = take,
            .word = &map[w],
            .base = @ptrFromInt(self.spanAddress(index) + first * b.placeBytes()),
            .span = index,
            .check = if (self.config.fill == .poison or e.sites != 0) .any else if (fresh) .none else .zero,
            .fresh = fresh,
        };
    }

    /// The slots of word `w` of the map that are free (00), by the low bits of
    /// their pairs.
    inline fn freePairs(map: *const [map_words]u64, w: usize) u64 {
        const word = @atomicLoad(u64, &map[w], .monotonic);
        return ~(word | (word >> 1)) & pair_low;
    }

    /// Both bits of a slot's pair.
    const pair: u64 = 3;

    /// The low bits of the pairs of a word's first `n` slots.
    inline fn pairsBelow(n: usize) u64 {
        return if (n >= claim_slots) pair_low else pair_low & ((@as(u64, 1) << @intCast(2 * n)) - 1);
    }

    /// What the bucket claimed and has not issued goes back to its span: the
    /// span may be empty then, aged from its last release. A slot that was
    /// never issued is that again.
    fn returnClaim(self: *Engine, p: *Partition, b: *Bucket) void {
        const claim = &b.claim;
        if (claim.left == 0) return;
        const n = claim.count();
        const e = self.entry(claim.span);
        const w = (@intFromPtr(claim.word) - @intFromPtr(self.slotMap(claim.span))) / 8;
        const lowest_slot = w * claim_slots + @ctz(claim.left) / 2;
        if (claim.fresh) {
            // The claim ran to `issued_hi`, and issued its lowest ones.
            e.issued_hi = @intCast(lowest_slot);
            b.fresh -= n;
        }
        claim.left = 0;
        self.slotsFreed(p, b, claim.span, lowest_slot, n, e.empty_since);
    }

    /// Every claim of the partition back to its span: what idle decommit and
    /// pressure ask first, so no span is kept open by blocks nothing uses.
    fn returnClaimsOf(self: *Engine, p: *Partition) void {
        for (self.writtenBuckets(p.id).buckets) |*b| self.returnClaim(p, b);
    }

    /// Every bucket's claim back to its span, on the window agent's thread (a
    /// test's step: the next block of a bucket is then its lowest free one).
    pub fn returnClaims(self: *Engine) void {
        self.returnClaimsOf(&self.node);
        self.returnClaimsOf(&self.satellite);
        std.Io.Threaded.mutexLockUncancelable(&self.objects.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.objects.mutex);
        self.returnClaimsOf(&self.objects);
    }

    /// Whether `ptr` is a slot its bucket has claimed for its next blocks and
    /// not issued (a test's question): the block, or a node's State.
    pub fn isClaimed(self: *Engine, ptr: *const anyopaque) bool {
        const offset = self.offsetOf(@intFromPtr(ptr)) orelse return false;
        const pid = self.partitionOfOffset(offset) orelse return false;
        if (offset >= self.partition(pid).frontier) return false;
        const index: u32 = @intCast(offset / span_bytes);
        const e = self.entry(index);
        if (e.state != .active or e.bucket >= self.buckets(pid).len) return false;
        const b = &self.buckets(pid)[e.bucket];
        if (b.claim.left == 0 or b.claim.span != index) return false;
        const slot = slotNamed(pid, b, offset % span_bytes) orelse return false;
        if (&self.slotMap(index)[slot / claim_slots] != b.claim.word) return false;
        return b.claim.left >> @intCast(slot % claim_slots * 2) & 1 != 0;
    }

    /// The slot of a span of `b` that an address names, `within` bytes into it:
    /// its block's place, or for a node its State.
    fn slotNamed(pid: PartitionId, b: *const Bucket, within: usize) ?usize {
        if (pid == .node) if (NodeParts.of(b.block_bytes).slotOfState(b.slots, within)) |slot| return slot;
        return b.slotAt(within);
    }

    /// The slots of span `index` its bucket has claimed and not issued: counted
    /// in its `used`, no one's blocks.
    fn claimedIn(b: *const Bucket, index: u32) u16 {
        return if (b.claim.left != 0 and b.claim.span == index) b.claim.count() else 0;
    }

    /// The span the bucket's next slots come from: its current one, or the
    /// lowest committed one with a free slot, or the lowest released one, or a
    /// new one.
    fn spanWithRoom(self: *Engine, p: *Partition, b: *Bucket) Error!u32 {
        if (self.committedWithRoom(p, b)) |index| return index;
        const bi: u16 = @intCast((@intFromPtr(b) - @intFromPtr(self.buckets(p.id).ptr)) / @sizeOf(Bucket));
        const index = self.lowest(p, b, .released) orelse {
            b.current = try self.openSpan(p, bi);
            return b.current;
        };
        try self.reuseReleased(p, b, index);
        b.current = index;
        return index;
    }

    /// `spanWithRoom` among the committed spans alone: null when none has a free slot.
    fn committedWithRoom(self: *Engine, p: *Partition, b: *Bucket) ?u32 {
        if (b.current != no_span and self.entry(b.current).used != self.entry(b.current).slots) return b.current;
        b.current = self.lowest(p, b, .room) orelse return null;
        return b.current;
    }

    /// `n` free slots of the span are free no more: its counts and tiers.
    fn slotsTaken(self: *Engine, p: *Partition, b: *Bucket, e: *SpanEntry, n: u16) void {
        if (e.used == 0) {
            self.setTier(p, b, e, .empty, false);
            p.stats.spans_empty -= 1;
        }
        e.used += n;
        if (e.used == e.slots) {
            self.setTier(p, b, e, .room, false);
            b.current = no_span;
        }
    }

    inline fn sitesOf(self: *Engine, e: *const SpanEntry) [*]usize {
        return @ptrFromInt(self.heap.window_base + self.meta_pool_base + (@as(usize, e.sites) - 1) * @sizeOf(Chunk));
    }

    /// A block of bucket `bi`: a claimed slot (`issueAny`), or one slot taken
    /// from its span - a general block past what the agents' caches serve, or
    /// a large one.
    fn allocIn(self: *Engine, p: *Partition, bi: u16, size: usize, site: ?*const Site, return_address: usize) Error![*]u8 {
        const b = &self.buckets(p.id)[bi];
        if (!b.general and b.kind != .large) return self.issueAny(p, b, size, site, return_address);
        const index = try self.spanWithRoom(p, b);
        const e = self.entry(index);
        if (e.used == 0) self.leftEmpty(p, e);
        const map = self.slotMap(index);
        const slot = findFree(map, e.hint, e.slots) orelse invariant.fail(@src(), "the span taken has a free slot (its used count is below its slots)");
        slotSet(map, slot, .allocated, mapShared(p, b));
        e.hint = @intCast(slot + 1);
        self.slotsTaken(p, b, e, 1);
        const fresh = slot >= e.issued_hi;
        if (fresh) {
            e.issued_hi = @intCast(slot + 1);
            b.fresh += 1;
        }
        b.issued += 1;
        b.requested_total += size;

        const address = self.spanAddress(index) + slot * b.placeBytes();
        const block: [*]u8 = @ptrFromInt(address);
        // A slot never issued since its span opened (production keeps
        // `issued_hi` across a recommit: `reuseReleased`) was never freed:
        // no write after free can be in it, and it reads zero. Production
        // skips its read (lane hardfix3 D5) - hardened_malloc's
        // write_after_free_check runs only on a slab that was used before,
        // never on a fresh or purged one (h_malloc.c allocate_small). Every
        // reissued block is still verified; a poisoning heap verifies all.
        const never_issued = fresh and self.config.fill == .zero;
        if (self.fills(p) and !never_issued) {
            if (b.general and p.id == .objects and self.config.fill == .zero) {
                // Design 3.4 (`production, objects`): verify the zeroed prefix
                // (up to 1 KiB) and zero any remainder of the request on reissue.
                const cap = @min(size, general_objects_zero_cap);
                self.verifyZeroSlice(block[0..cap]);
                if (!fresh and size > general_objects_zero_cap) @memset(block[general_objects_zero_cap..size], 0);
            } else {
                self.verifyIssued(p, b, block, size, fresh);
            }
        }
        if (e.sites != 0) self.sitesOf(e)[slot] = if (site) |s| @intFromPtr(s) else return_address | site_return_tag;
        self.noteAlloc(p.id, size, address);
        return block;
    }

    /// A block about to be issued: still what its free left (zero, or the
    /// poison; zero for a slot never issued), then zeroed.
    /// Whether `p`'s freed blocks are filled (and checked on issue): every
    /// partition's but the bytes', which only a poisoning heap fills.
    inline fn fills(self: *const Engine, p: *const Partition) bool {
        return p.id != .bytes or self.config.fill == .poison;
    }

    /// Fast production zero-verification (M8-1): skips `^ pattern` XOR and
    /// unrolls 4x16B NEON vector `orr` across 64-byte cache lines.
    inline fn verifyZeroSlice(self: *Engine, block: []u8) void {
        if (!isZero(block)) self.wroteAfterFree(block);
    }

    /// The smallest page of the systems that Crane runs on: a larger one has several of these beginnings.
    const page_step = 4096;

    /// Whether a page of memory begins in the `len` bytes from `offset` on: the block that has the beginning is the first of its page to be given out, in new
    /// memory and in memory that went back to the system (`takeSlots` takes the lowest first).
    fn beginsPage(offset: usize, len: usize) callconv(hot) bool {
        return ((offset -% 1) ^ (offset + len - 1)) >= page_step;
    }

    /// The page that begins in the block at `address` is written to before it is read: a read of a page that nobody wrote to has the system put one of zeros there,
    /// and the first write another one, two entries into the kernel for each page (GitHub #2281). 0 takes the place of 0 alone: a byte that somebody wrote after the
    /// end of a block stays for the check behind this to find.
    ///
    /// On x86-64: there such an exchange enters the kernel as a write. An arm64 processor says of it that it read, so that Linux gives the page of zeros all the
    /// same, and no write that is not one of a value unread would do better: it could take the byte away that the check is for.
    fn takePage(address: usize) void {
        const at: *u64 = @ptrFromInt(std.mem.alignForward(usize, address, page_step));
        _ = @cmpxchgStrong(u64, at, 0, 0, .monotonic, .monotonic);
    }

    fn wroteAfterFree(self: *Engine, block: []u8) void {
        @branchHint(.cold);
        self.violation(.write_after_free, @intFromPtr(block.ptr));
        @memset(block, 0);
    }

    /// Whether the `size` bytes at `block` are 0, for a size known at compile
    /// time: one load and one OR a 16 bytes, one comparison (lane parse2,
    /// GitHub #735: 13 instructions for 112 bytes, 5 for an Instance).
    fn zeroSized(comptime size: usize, block: [*]align(16) const u8) callconv(hot) bool {
        if (size % 8 != 0 or size > 512) return isZero(block[0..size]);
        const words: [*]const u64 = @ptrCast(block);
        if (size <= 32) {
            var any = words[0];
            inline for (1..size / 8) |i| any |= words[i];
            return any == 0;
        }
        const V = @Vector(2, u64);
        const pairs: [*]const V = @ptrCast(block);
        var any = pairs[0];
        inline for (1..size / 16) |i| any |= pairs[i];
        if (size % 16 != 0) any |= V{ words[size / 8 - 1], 0 };
        return @as(u128, @bitCast(any)) == 0;
    }

    fn verifyFreed(self: *Engine, block: []u8, fresh: bool) void {
        const expected: u8 = if (fresh) 0 else self.config.fillByte();
        if (expected == 0) {
            self.verifyZeroSlice(block);
            return;
        }
        if (!allBytes(block, expected)) {
            @branchHint(.cold);
            self.violation(.write_after_free, @intFromPtr(block.ptr));
            @memset(block, 0);
            return;
        }
        @memset(block, 0);
    }

    /// `allZero` for a block of any length, whole for the lengths nearly every
    /// block has (`fillHeld`'s).
    fn isZero(block: []const u8) bool {
        if (block.len % 8 == 0) switch (block.len / 8) {
            inline 1...16 => |words| return allZero(block[0 .. words * 8]),
            else => {},
        };
        return allZero(block);
    }

    /// `allBytes` of 0: with the byte known when it is compiled nothing is left of the differences (M8-1).
    inline fn allZero(block: []const u8) bool {
        return allBytes(block, 0);
    }

    /// Whether every byte of `block` is `byte`: one OR of the differences
    /// over the whole block, then one comparison - no branch per word (lane
    /// hard1's P1: the branch per word was most of verify's 5 ns a pair).
    /// Its length says once how many 16 bytes there are, and they are read
    /// through its pointer: read as slices of it, a release build asked for
    /// the bounds of each 16, two thirds of the 160 instructions that a block
    /// of 300 bytes took (GitHub #918).
    inline fn allBytes(block: []const u8, byte: u8) bool {
        const V = @Vector(16, u8);
        const start = block.ptr;
        if (block.len < 16) {
            const word = @as(u64, byte) * 0x0101_0101_0101_0101;
            if (block.len < 8) {
                var differ: u8 = 0;
                for (block) |one| differ |= one ^ byte;
                return differ == 0;
            }
            return (std.mem.readInt(u64, start[0..8], .little) ^ word) | (std.mem.readInt(u64, (start + (block.len - 8))[0..8], .little) ^ word) == 0;
        }
        const pattern: V = @splat(byte);
        const pieces: [*]align(1) const V = @ptrCast(start);
        const whole = block.len / 16;
        var one: V = @splat(0);
        var other: V = @splat(0);
        var i: usize = 0;
        while (i != whole & ~@as(usize, 3)) : (i +%= 4) {
            one |= (pieces[i] ^ pattern) | (pieces[i +% 1] ^ pattern);
            other |= (pieces[i +% 2] ^ pattern) | (pieces[i +% 3] ^ pattern);
        }
        while (i != whole) : (i +%= 1) one |= pieces[i] ^ pattern;
        // The bytes past the last 16, with some of those again.
        const last: *align(1) const V = @ptrCast(start + (block.len - 16));
        return @as(u128, @bitCast(one | other | (last.* ^ pattern))) == 0;
    }

    // ------------------------------------------------------------------
    // Satellites (allocator-hardening batch B2, item 3)
    // ------------------------------------------------------------------

    /// A satellite block of `size`/`alignment` in the cage's `.satellite`
    /// partition (window agent's thread only, lock-free), ZEROED (its
    /// request's bytes). Past a large run, a huge block (`allocHuge`).
    pub fn allocSatellite(self: *Engine, size: usize, alignment: usize, return_address: usize) Error![*]u8 {
        if (alignment > span_bytes) @panic("heap: an alignment past a span");
        const thread = platform.currentThreadToken();
        if (!self.onNodeThread(0, thread)) return error.OutOfMemory;
        const p = &self.satellite;
        if (p.lo == p.hi) return error.OutOfMemory;
        const bytes = classes.requestBytes(size, alignment);
        if (bytes > huge_threshold_bytes) return self.allocHuge(p, bytes);
        const bi: u16 = if (classes.classOf(size, alignment)) |class| @intCast(class) else largeBucket(.satellite, runOf(bytes));
        return self.allocIn(p, bi, size, null, return_address);
    }

    /// Free a satellite block: validated (cage `.satellite`, window thread,
    /// class, alignment, allocated), full-block zeroed (0xdd in poisoning
    /// builds), and held in the task-scoped quarantine while a task runs.
    pub fn freeSatellite(self: *Engine, ptr: [*]u8, size: usize, alignment: usize) void {
        const address = @intFromPtr(ptr);
        const offset = self.offsetOf(address) orelse return self.violation(.other_heap, address);
        const pid = self.partitionOfOffset(offset) orelse return self.violation(.invalid_free, address);
        if (pid != .satellite) return self.violation(.invalid_free, address);
        const thread = platform.currentThreadToken();
        if (!self.onNodeThread(address, thread)) return;
        const p = &self.satellite;
        const bytes = classes.requestBytes(size, alignment);
        if (offset >= p.frontier) return self.violation(.invalid_free, address);
        const e = self.entry(offset / span_bytes);
        if (e.bucket == huge_bucket and e.state != .run_tail and e.state != .unopened) return self.freeHuge(p, offset, bytes);
        if (bytes > huge_threshold_bytes) return self.violation(if (e.state == .active) .wrong_size else .invalid_free, address);
        const want: u16 = if (classes.classOf(size, alignment)) |class| @intCast(class) else largeBucket(.satellite, runOf(bytes));
        if (self.holds(thread) and self.freeHeld(ptr, size, alignment, thread, false)) return;
        self.freeIn(p, offset, want, false, size, thread);
    }

    /// Free a satellite block whose caller knows it lives in a Browser's cage
    /// (`browser_heap.heapOf` contract, e.g. `ElementStyle.destroy`).
    pub fn freeSatelliteOf(ptr: *anyopaque, size: usize, alignment: usize) void {
        Engine.of(browser_heap.heapOf(ptr)).freeSatellite(@ptrCast(ptr), size, alignment);
    }

    /// Whether a satellite block of `old_size` may become `new_size` in place:
    /// the same class, large run, or huge span count.
    pub fn resizesSatelliteInPlace(_: *Engine, old_size: usize, new_size: usize, alignment: usize) bool {
        const old_bytes = classes.requestBytes(old_size, alignment);
        const new_bytes = classes.requestBytes(new_size, alignment);
        if (old_bytes > huge_threshold_bytes or new_bytes > huge_threshold_bytes)
            return old_bytes > huge_threshold_bytes and new_bytes > huge_threshold_bytes and runOf(old_bytes) == runOf(new_bytes);
        const old_class = classes.classOf(old_size, alignment);
        const new_class = classes.classOf(new_size, alignment);
        if (old_class) |o| return if (new_class) |n| o == n else false;
        if (new_class != null) return false;
        return runOf(old_bytes) == runOf(new_bytes);
    }

    // ------------------------------------------------------------------
    // General memory (allocator-hardening batch B)
    // ------------------------------------------------------------------

    /// A general block of `size`/`alignment` from `pid` (objects or bytes):
    /// the shared path, under the partition's lock - what heap.general's
    /// allocator takes on a thread that is not its agent's, and what an
    /// agent's cache refills from. An objects block is issued zero, as every
    /// objects block is; a bytes block is not (std's allocator fills it on
    /// issue). Past a large run, a huge block (`allocHuge`).
    pub fn allocGeneral(self: *Engine, pid: PartitionId, size: usize, alignment: usize, return_address: usize) Error![*]u8 {
        invariant.assert(pid == .objects or pid == .bytes, @src());
        if (alignment > span_bytes) @panic("heap: an alignment past a span");
        const p = self.partition(pid);
        if (p.lo == p.hi) return error.OutOfMemory;
        const bytes = classes.requestBytes(size, alignment);
        std.Io.Threaded.mutexLockUncancelable(&p.mutex);
        defer std.Io.Threaded.mutexUnlock(&p.mutex);
        if (bytes > huge_threshold_bytes) return self.allocHuge(p, bytes);
        const class = generalClassOf(size, alignment);
        if (pid == .bytes and class == null) return self.allocBytesLarge(p, bytes, size);
        const bi = generalBucket(pid, class, runOf(bytes));
        return self.allocIn(p, bi, size, null, return_address | site_general_tag);
    }

    /// Free a general block: validated as a State block's free is (its
    /// partition's, a block's start, its class, allocated), then - an
    /// objects block - zeroed and held while the window agent runs a task on
    /// this thread; a bytes block goes back at once.
    pub fn freeGeneral(self: *Engine, ptr: [*]u8, size: usize, alignment: usize) void {
        const address = @intFromPtr(ptr);
        const offset = self.offsetOf(address) orelse return self.violation(.other_heap, address);
        const pid = self.partitionOfOffset(offset) orelse return self.violation(.invalid_free, address);
        if (pid == .node or pid == .satellite) return self.violation(.invalid_free, address);
        const p = self.partition(pid);
        const bytes = classes.requestBytes(size, alignment);
        std.Io.Threaded.mutexLockUncancelable(&p.mutex);
        defer std.Io.Threaded.mutexUnlock(&p.mutex);
        if (offset >= p.frontier) return self.violation(.invalid_free, address);
        const e = self.entry(offset / span_bytes);
        if (e.bucket == huge_bucket and e.state != .run_tail and e.state != .unopened) return self.freeHuge(p, offset, bytes);
        if (bytes > huge_threshold_bytes) return self.violation(if (e.state == .active) .wrong_size else .invalid_free, address);
        if (pid == .bytes and e.bucket == bytes_large_bucket and e.state != .unopened) {
            return self.freeBytesLarge(p, offset, bytes, size);
        }
        const class = generalClassOf(size, alignment);
        if (pid == .bytes and class == null) return self.violation(if (e.state == .active) .wrong_size else .invalid_free, address);
        const want = generalBucket(pid, class, runOf(bytes));
        self.freeIn(p, offset, want, false, size, null);
    }

    // ------------------------------------------------------------------
    // Agent caches (allocator-hardening batch B, design 3.7)
    // ------------------------------------------------------------------

    /// Summary of currently attached `AgentCache`s (thread-safe snapshot under
    /// `objects.mutex`, reading atomic `owner` and `held` counters).
    pub const AttachedCacheSummary = struct {
        total: usize = 0,
        non_window: usize = 0,
        non_window_held: usize = 0,
    };

    pub fn attachedCacheSummary(self: *Engine, window_thread: usize) AttachedCacheSummary {
        std.Io.Threaded.mutexLockUncancelable(&self.objects.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.objects.mutex);
        var summary: AttachedCacheSummary = .{};
        var at = self.caches;
        while (at) |cache| : (at = cache.next) {
            summary.total += 1;
            const owner = cache.owner.load(.monotonic);
            if (owner != 0 and owner != window_thread) {
                summary.non_window += 1;
                summary.non_window_held += cache.stackedBlocks(0) + cache.stackedBlocks(1);
            }
        }
        return summary;
    }

    /// A cache for the agent whose thread calls this (the window agent's,
    /// or a worker's): its allocator (AgentCache.allocator) takes and gives
    /// back general class blocks without a lock on that thread. Detach it
    /// at the agent's end (`detachAgent`).
    pub fn attachAgent(self: *Engine) Error!*AgentCache {
        std.Io.Threaded.mutexLockUncancelable(&self.objects.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.objects.mutex);
        const token = platform.currentThreadToken();
        const cache: *AgentCache = if (self.free_caches) |reused| reused: {
            self.free_caches = reused.next;
            // Immutable geometry fields (`engine`, `window_base`, etc.) were
            // written before this cache was ever published and must NOT be
            // overwritten on reuse: another thread holding an `Allocator` from
            // an ended agent reads `cache.owner` (atomic) and `cache.engine`
            // (immutable) without locking (`detachAgent`'s contract).
            reused.seen_frontier = .{ 0, 0 };
            reused.owner.store(token, .monotonic);
            break :reused reused;
        } else made: {
            const id = try self.poolAlloc(&self.objects, @sizeOf(AgentCache));
            const fresh: *AgentCache = @ptrFromInt(self.heap.window_base + self.meta_pool_base + @as(usize, id) * @sizeOf(Chunk));
            fresh.* = .{
                .engine = self,
                .owner = .init(token),
                .window_base = self.heap.window_base,
                .reserved_base = self.heap.reserved.base,
                .reserved_size = self.heap.reserved.size,
                .bitmaps_base = self.heap.at(layout.bitmaps.offset),
                .span_table_base = self.heap.at(layout.span_table.offset),
                .part_lo = .{ self.objects.lo, self.bytes.lo },
                .part_size = .{ self.objects.hi - self.objects.lo, self.bytes.hi - self.bytes.lo },
                .poison = self.config.fill == .poison,
                .record_sites = self.config.record_sites,
            };
            break :made fresh;
        };
        cache.next = self.caches;
        self.caches = cache;
        return cache;
    }

    /// Convert any cache-owned quarantined entries belonging to `cache` into
    /// standard span-owned quarantine entries so `cache` can be safely detached
    /// even mid-task without releasing quarantined blocks early (M8-1).
    /// Caller holds `self.objects.mutex`.
    fn migrateWindowCacheQuarantineLocked(self: *Engine, cache: *AgentCache) void {
        if (self.quarantine.window_cache.load(.monotonic) != cache) return;
        const entries = self.quarantineEntries();
        for (entries[0..self.quarantine.count]) |*slot| {
            const raw: usize = @intCast(slot.*);
            const tag = raw & quarantine_tag_mask;
            if (tag == 0) continue;
            const class = tag - 1;
            const address = raw & ~quarantine_tag_mask;
            slot.* = address;
            const offset = address - cache.window_base;
            const index = offset / span_bytes;
            const e = self.entry(index);
            const b = &self.objects_buckets[generalBucket(.objects, class, 0)];
            b.blockFreed();
            e.quarantined += 1;
        }
        self.quarantine.window_cache.store(null, .monotonic);
    }

    /// The agent ended: every block its cache holds goes back to its span,
    /// and the cache to the engine's reuse list. Its allocator stays valid:
    /// an operation through it after this takes the shared path.
    pub fn detachAgent(self: *Engine, cache: *AgentCache) void {
        {
            std.Io.Threaded.mutexLockUncancelable(&self.objects.mutex);
            defer std.Io.Threaded.mutexUnlock(&self.objects.mutex);
            self.migrateWindowCacheQuarantineLocked(cache);
        }
        self.flushCache(cache, null);
        cache.owner.store(0, .monotonic);
        std.Io.Threaded.mutexLockUncancelable(&self.objects.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.objects.mutex);
        var link: *?*AgentCache = &self.caches;
        while (link.*) |current| : (link = &current.next) {
            if (current != cache) continue;
            link.* = current.next;
            break;
        }
        cache.next = self.free_caches;
        self.free_caches = cache;
    }

    /// Every attached cache's blocks back to their spans: the scope's end,
    /// once every agent is gone, before the leak report reads the buckets.
    pub fn flushAllCaches(self: *Engine) void {
        var at = self.caches;
        while (at) |cache| : (at = cache.next) self.flushCache(cache, null);
    }

    /// The caches whose agent runs on this thread give their blocks back
    /// (idle decommit's first step: a span only a cache keeps open would be
    /// kept committed). `empty_since`: the timestamp idle-flushed spans are
    /// aged from (M7-3: preserves the idle delay already waited before
    /// `decommitAged` ran, instead of resetting `empty_since` to `now`).
    fn flushCachesOfThisThread(self: *Engine, empty_since: ?u32) void {
        const thread = platform.currentThreadToken();
        var found: [8]*AgentCache = undefined;
        var n: usize = 0;
        {
            std.Io.Threaded.mutexLockUncancelable(&self.objects.mutex);
            defer std.Io.Threaded.mutexUnlock(&self.objects.mutex);
            var at = self.caches;
            while (at) |cache| : (at = cache.next) {
                if (cache.owner.load(.monotonic) != thread or n == found.len) continue;
                found[n] = cache;
                n += 1;
            }
        }
        for (found[0..n]) |cache| self.flushCache(cache, empty_since);
    }

    fn flushCache(self: *Engine, cache: *AgentCache, empty_since: ?u32) void {
        inline for (.{ PartitionId.objects, PartitionId.bytes }, 0..) |pid, pi| {
            const p = self.partition(pid);
            std.Io.Threaded.mutexLockUncancelable(&p.mutex);
            defer std.Io.Threaded.mutexUnlock(&p.mutex);
            for (0..cache_class_count) |class| {
                const count = cache.counts[pi][class];
                if (count == 0) continue;
                self.giveBack(p, generalBucket(pid, class, 0), cache.slots[pi][class][0..count], empty_since);
                cache.setCount(pi, class, 0);
            }
        }
    }

    /// Blocks a cache held (`at`: offsets / 16, state `.cached`) back to
    /// their spans. The partition's lock held. A word of a slot map changes in
    /// one step for the blocks beside each other in `at` that it has, and a
    /// span's counts and tiers once (as `takeSlots`).
    fn giveBack(self: *Engine, p: *Partition, bi: u16, at: []const u32, empty_since: ?u32) void {
        const b = &self.buckets(p.id)[bi];
        const since = empty_since orelse self.now_ms.load(.monotonic);
        const class: usize = if (p.id == .bytes) bi else bi - general_objects_base;
        const magic = general_slot_div[class].magic;
        const span_units = span_bytes / 16;
        var i: usize = 0;
        while (i < at.len) {
            const index = at[i] / span_units;
            const map = self.slotMap(index);
            var n: u16 = 0;
            var lowest_slot: usize = std.math.maxInt(usize);
            while (i < at.len and at[i] / span_units == index) {
                const w = slotOf(at[i], magic) / claim_slots;
                var given: u64 = 0;
                while (i < at.len and at[i] / span_units == index) : (i += 1) {
                    const slot = slotOf(at[i], magic);
                    if (slot / claim_slots != w) break;
                    given |= @as(u64, pair) << @intCast(slot % claim_slots * 2);
                    lowest_slot = @min(lowest_slot, slot);
                    n += 1;
                }
                // 11 to 00.
                const was = @atomicRmw(u64, &map[w], .And, ~given, .monotonic);
                if (was & given != given) {
                    @branchHint(.cold);
                    @panic("heap: a cached block left its cache's state (allocator-hardening design 3.3)");
                }
                if (builtin.is_test) _ = @atomicRmw(usize, &self.cache_map_writes, .Add, 1, .monotonic); // each partition has a lock of its own
            }
            b.blocksFreed(n);
            self.slotsFreed(p, b, index, lowest_slot, n, since);
        }
    }

    /// The slot of the block at `offset` / 16 in its span, whose class's divisor is `magic`.
    inline fn slotOf(at: u32, magic: usize) usize {
        return (at % (span_bytes / 16) * magic) >> 20;
    }

    /// A general class block from `cache`, on its agent's thread: comptime
    /// specialized by partition so the hot `.bytes` path uses constant cache
    /// offsets and drops all `.objects` verify/quarantine checks (M4/M8-1).
    pub inline fn cacheAlloc(self: *Engine, cache: *AgentCache, comptime pid: PartitionId, size: usize, alignment: std.mem.Alignment, return_address: usize) Error![*]u8 {
        const pi = comptime cacheIndex(pid);
        const class = generalClassOfAlign(size, alignment) orelse {
            @branchHint(.cold);
            return self.allocGeneral(pid, size, alignment.toByteUnits(), return_address);
        };
        if (class >= cache_class_count) {
            @branchHint(.cold);
            return self.allocGeneral(pid, size, alignment.toByteUnits(), return_address);
        }
        var count = cache.counts[pi][class];
        if (count == 0) {
            @branchHint(.cold);
            try self.refill(cache, pid, class);
            count = cache.counts[pi][class];
        }
        count -= 1;
        cache.setCount(pi, class, count);
        const offset = @as(usize, cache.slots[pi][class][count]) * 16;
        const div = general_slot_div[class];
        const index = offset / span_bytes;
        const within = offset & (span_bytes - 1);
        const slot = ((within >> 4) * div.magic) >> 20;
        const map: *[map_words]u64 = @ptrFromInt(cache.bitmaps_base + index * (map_words * 8));
        if (!slotClaimCached(map, slot)) {
            @branchHint(.cold);
            @panic("heap: a cached block left its cache's state (allocator-hardening design 3.3)");
        }
        const block: [*]u8 = @ptrFromInt(cache.window_base + offset);
        if (pid != .bytes) {
            if (!cache.poison) {
                const checked = @min(size, general_objects_zero_cap);
                if (comptime builtin.cpu.arch == .x86_64) if (beginsPage(offset, checked)) takePage(@intFromPtr(block));
                self.verifyZeroSlice(block[0..checked]);
                if (size > general_objects_zero_cap) @memset(block[general_objects_zero_cap..size], 0);
            } else {
                self.verifyFreed(block[0..size], false);
            }
        } else if (cache.poison) {
            self.verifyFreed(block[0..size], false);
        }
        if (cache.record_sites) {
            @branchHint(.cold);
            const e: *SpanEntry = @ptrFromInt(cache.span_table_base + index * @sizeOf(SpanEntry));
            if (e.sites != 0) {
                const sites: [*]usize = @ptrFromInt(cache.window_base + self.meta_pool_base + (@as(usize, e.sites) - 1) * @sizeOf(Chunk));
                sites[slot] = return_address | site_return_tag | site_general_tag;
            }
        }
        self.noteAlloc(pid, size, @intFromPtr(block));
        return block;
    }

    /// Free a general block through `cache`, on its agent's thread: comptime
    /// specialized by the alignment's expected partition so the hot `.bytes`
    /// path skips all `.objects` quarantine/fill checks, and window-thread
    /// `.objects` frees during a task stay lock-free in the per-agent
    /// quarantine branch (M4/M8-1). Cross-partition invalid frees fall back
    /// to `freeGeneral` for full diagnostics.
    pub inline fn cacheFree(self: *Engine, cache: *AgentCache, comptime expected: PartitionId, ptr: [*]u8, size: usize, alignment: std.mem.Alignment, thread: usize) void {
        const pi = comptime cacheIndex(expected);
        const class = generalClassOfAlign(size, alignment) orelse {
            @branchHint(.cold);
            return self.freeGeneral(ptr, size, alignment.toByteUnits());
        };
        if (class >= cache_class_count) {
            @branchHint(.cold);
            return self.freeGeneral(ptr, size, alignment.toByteUnits());
        }
        const address = @intFromPtr(ptr);
        if (address -% cache.reserved_base >= cache.reserved_size) {
            @branchHint(.cold);
            return self.violation(.other_heap, address);
        }
        const offset = address - cache.window_base;
        if (offset -% cache.part_lo[pi] >= cache.part_size[pi]) {
            @branchHint(.cold);
            return self.freeGeneral(ptr, size, alignment.toByteUnits());
        }
        const want = generalBucket(expected, class, 0);
        if (offset >= cache.seen_frontier[pi]) {
            @branchHint(.cold);
            const p = self.partition(expected);
            const f = @atomicLoad(usize, &p.frontier, .acquire);
            cache.seen_frontier[pi] = f;
            if (offset >= f) return self.violation(.invalid_free, address);
        }
        const index = offset / span_bytes;
        const e: *SpanEntry = @ptrFromInt(cache.span_table_base + index * @sizeOf(SpanEntry));
        if (e.state != .active or e.bucket != want) {
            @branchHint(.cold);
            if (e.state != .active) {
                return self.violation(if (e.state == .unopened or e.state == .run_tail) .invalid_free else .double_free, address);
            }
            return self.violation(if (e.bucket >= self.buckets(expected).len or self.buckets(expected)[e.bucket].kind == .instance) .invalid_free else .wrong_size, address);
        }
        const div = general_slot_div[class];
        const within = offset & (span_bytes - 1);
        const slot = ((within >> 4) * div.magic) >> 20;
        if (slot * div.block_bytes != within) {
            @branchHint(.cold);
            return self.violation(.invalid_free, address);
        }
        const map: *[map_words]u64 = @ptrFromInt(cache.bitmaps_base + index * (map_words * 8));
        if (expected == .objects and self.holds(thread)) {
            if (!slotSwap(map, slot, .allocated, .quarantined)) {
                @branchHint(.cold);
                return self.violation(.double_free, address);
            }
            const fill_len = if (cache.poison) div.block_bytes else @min(div.block_bytes, general_objects_zero_cap);
            @memset(ptr[0..fill_len], if (cache.poison) poison_byte else 0);
            // M8-1: lock-free per-agent quarantine branch: keep cached-class
            // general `.objects` blocks owned by window's `AgentCache`
            // (its bucket's counts and `e.used` unchanged, counted in `held`). On random
            // eviction or `endTask` purge, a single arm64 `ldset` moves
            // `.quarantined -> .cached` straight into `cache.slots[0]`,
            // eliminating `objects.mutex` on the hot `.objects` alloc/free path.
            // The bug-finding run takes it too (audit report-B M3, [ruling
            // hardfix2-1]): its job is to find a use after free in the paths
            // production's freed blocks take. Its retired spans still come
            // when the cache gives the blocks back (spill, flush) and a span
            // empties (`releaseSlot`).
            const window_cache = self.quarantine.window_cache.load(.monotonic);
            if (window_cache == null or window_cache == cache) {
                if (window_cache == null) self.quarantine.window_cache.store(cache, .monotonic);
                self.hold(address | (class + 1), div.block_bytes, false);
                self.noteFree(expected, address);
                return;
            }
            std.Io.Threaded.mutexLockUncancelable(&self.objects.mutex);
            defer std.Io.Threaded.mutexUnlock(&self.objects.mutex);
            const b = &self.objects_buckets[want];
            b.blockFreed();
            b.requestFreed(size);
            e.quarantined += 1;
            self.hold(address, div.block_bytes, true);
            self.noteFree(expected, address);
            return;
        }
        if (builtin.mode == .debug) invariant.assert(self.fourthStateIs(index) == .cached, @src());
        if (!slotSwap(map, slot, .allocated, .cached)) {
            @branchHint(.cold);
            return self.violation(.double_free, address);
        }
        if (expected != .bytes) {
            const fill_len = if (cache.poison) div.block_bytes else @min(div.block_bytes, general_objects_zero_cap);
            @memset(ptr[0..fill_len], if (cache.poison) poison_byte else 0);
        } else if (cache.poison) {
            @memset(ptr[0..div.block_bytes], poison_byte);
        }
        var count = cache.counts[pi][class];
        if (count == cache_limit[class]) {
            @branchHint(.cold);
            self.spillCacheLocked(cache, expected, want, class, false);
            count = cache.counts[pi][class];
        }
        cache.slots[pi][class][count] = @intCast(offset / 16);
        cache.setCount(pi, class, @as(usize, count) + 1);
        self.noteFree(expected, address);
    }

    fn spillCacheLocked(self: *Engine, cache: *AgentCache, pid: PartitionId, want: u16, class: usize, already_locked: bool) void {
        @branchHint(.cold);
        const p = self.partition(pid);
        const pi = cacheIndex(pid);
        const limit: usize = cache_limit[class];
        const half = limit / 2;
        const arr = &cache.slots[pi][class];
        if (already_locked) {
            self.giveBack(p, want, arr[0..half], null);
        } else {
            std.Io.Threaded.mutexLockUncancelable(&p.mutex);
            defer std.Io.Threaded.mutexUnlock(&p.mutex);
            self.giveBack(p, want, arr[0..half], null);
        }
        std.mem.copyForwards(u32, arr[0 .. limit - half], arr[half..limit]);
        cache.setCount(pi, class, limit - half);
    }

    /// Fill `cache`'s stack for `class` of `pid` with up to `want` blocks (a
    /// quarter of the class's limit, D3, and at most ~2 KiB), lowest address
    /// first, under the partition's lock. Past the first span, only committed
    /// spans with room are drawn from: refill never opens or recommits an extra
    /// span just to top up a cache (M3/M7-4).
    fn refill(self: *Engine, cache: *AgentCache, pid: PartitionId, class: usize) Error!void {
        const p = self.partition(pid);
        if (p.lo == p.hi) return error.OutOfMemory;
        const b = &self.buckets(pid)[generalBucket(pid, class, 0)];
        const pi = cacheIndex(pid);
        const arr = &cache.slots[pi][class];
        const want: usize = @max(@as(usize, 1), @min(@as(usize, cache_limit[class]) / 4, 2048 / general_slot_div[class].block_bytes));
        std.Io.Threaded.mutexLockUncancelable(&p.mutex);
        defer std.Io.Threaded.mutexUnlock(&p.mutex);
        var got: [cache_depth]u32 = undefined;
        var n = self.takeSlots(p, b, try self.spanWithRoom(p, b), got[0..want]);
        while (n < want) n += self.takeSlots(p, b, self.committedWithRoom(p, b) orelse break, got[n..want]);
        // Lowest address on top: the stack pops from the end.
        for (0..n) |i| arr[i] = got[n - 1 - i];
        cache.setCount(pi, class, n);
        cache.seen_frontier[pi] = p.frontier;
    }

    /// Free slots of span `index` for an agent's cache (`.cached`), the lowest
    /// first: as many as `out` takes or the span has, their offsets / 16 in
    /// `out`. How many. The partition's lock held.
    ///
    /// Each word of the slot map is read once and changed in one step for all
    /// its slots, and the span's counts and tiers change once (GitHub #651):
    /// slot by slot, a refill cost 160 instructions a block, more than the
    /// allocation it was for.
    fn takeSlots(self: *Engine, p: *Partition, b: *Bucket, index: u32, out: []u32) usize {
        const e = self.entry(index);
        if (e.used == 0) self.leftEmpty(p, e);
        if (builtin.mode == .debug) invariant.assert(self.fourthStateIs(index) == .cached and mapShared(p, b), @src());
        const map = self.slotMap(index);
        const base = index * @as(u32, span_bytes / 16);
        const step: u32 = @intCast(b.block_bytes / 16);
        var n: usize = 0;
        var end: usize = e.hint;
        var first = end - end % claim_slots;
        while (n < out.len and first < e.slots) : (first += claim_slots) {
            var open = freePairs(map, first / claim_slots) & ~pairsBelow(@as(usize, e.hint) -| first) & pairsBelow(@as(usize, e.slots) - first);
            var taken: u64 = 0;
            while (open != 0 and n < out.len) : (open &= open - 1) {
                const low: u6 = @intCast(@ctz(open));
                taken |= @as(u64, pair) << low;
                end = first + low / 2 + 1;
                out[n] = base + @as(u32, @intCast(end - 1)) * step;
                n += 1;
            }
            if (taken == 0) continue;
            // 00 to 11. Another agent may move a slot of its own in this word.
            const was = @atomicRmw(u64, &map[first / claim_slots], .Or, taken, .monotonic);
            invariant.assert(was & taken == 0, @src());
            if (builtin.is_test) _ = @atomicRmw(usize, &self.cache_map_writes, .Add, 1, .monotonic); // each partition has a lock of its own
        }
        invariant.assert(n != 0, @src());
        e.hint = @intCast(end);
        if (end > e.issued_hi) {
            // No slot at or above `issued_hi` was free no more: all from there to `end` are of these.
            if (self.config.fill == .poison) for (e.issued_hi..end) |slot|
                @memset(@as([*]u8, @ptrFromInt(self.spanAddress(index) + slot * b.block_bytes))[0..b.fill_bytes], poison_byte);
            b.fresh += @intCast(end - e.issued_hi);
            e.issued_hi = @intCast(end);
        }
        b.issued +%= @intCast(n);
        self.slotsTaken(p, b, e, @intCast(n));
        return n;
    }

    inline fn cacheIndex(pid: PartitionId) usize {
        return switch (pid) {
            .objects => 0,
            .bytes => 1,
            .node, .satellite => invariant.fail(@src(), "only the objects and bytes partitions have per-agent caches"),
        };
    }

    /// Whether a general block of `old_size` may become `new_size` in place:
    /// the same class (or, huge, the same spans committed), or for `bytes`
    /// large runs (M8-3) shrinking or growing in place into an adjacent free
    /// span run in the same super page.
    pub fn resizesInPlace(self: *Engine, ptr: [*]u8, old_size: usize, new_size: usize, alignment: usize) bool {
        const old_bytes = classes.requestBytes(old_size, alignment);
        const new_bytes = classes.requestBytes(new_size, alignment);
        if (old_bytes > huge_threshold_bytes or new_bytes > huge_threshold_bytes)
            return old_bytes > huge_threshold_bytes and new_bytes > huge_threshold_bytes and runOf(old_bytes) == runOf(new_bytes);
        const old_class = generalClassOf(old_size, alignment);
        const new_class = generalClassOf(new_size, alignment);
        if (old_class) |o| return if (new_class) |n| o == n else false;
        if (new_class != null) return false;
        const old_run = runOf(old_bytes);
        const new_run = runOf(new_bytes);
        if (old_run == new_run) return true;
        // M8-3: `bytes` large runs can shrink or expand in place into adjacent
        // free spans in the same super page (zero-copy `ArrayList(u8)` growth!).
        const offset = self.offsetOf(@intFromPtr(ptr)) orelse return false;
        if (self.partitionOfOffset(offset) != .bytes) return false;
        return self.resizeBytesLarge(offset, old_run, new_run, old_size, new_size);
    }

    // ------------------------------------------------------------------
    // Bytes coalescing large-run allocator (M8-3, Design 3.1)
    // ------------------------------------------------------------------

    const spans_per_super: usize = super_page / span_bytes;

    inline fn sameSuperPage(a: u32, b: u32) bool {
        return (a / spans_per_super) == (b / spans_per_super);
    }

    inline fn bytesRunsPtr(self: *Engine, p: *const Partition) [*]BytesRun {
        return @ptrFromInt(self.heap.window_base + self.meta_pool_base + @as(usize, p.bytes_runs_chunk) * @sizeOf(Chunk));
    }

    fn ensureBytesRunsCap(self: *Engine, p: *Partition, want: u32) Error![*]BytesRun {
        if (p.bytes_runs_cap >= want) return self.bytesRunsPtr(p);
        const new_cap: u32 = @max(@as(u32, 256), p.bytes_runs_cap * 2);
        const id = try self.poolAlloc(p, @as(usize, new_cap) * @sizeOf(BytesRun));
        const new_ptr: [*]BytesRun = @ptrFromInt(self.heap.window_base + self.meta_pool_base + @as(usize, id) * @sizeOf(Chunk));
        if (p.bytes_runs_len > 0) {
            const old_ptr = self.bytesRunsPtr(p);
            @memcpy(new_ptr[0..p.bytes_runs_len], old_ptr[0..p.bytes_runs_len]);
        }
        p.bytes_runs_chunk = id;
        p.bytes_runs_cap = new_cap;
        return new_ptr;
    }

    fn insertBytesFreeRun(self: *Engine, p: *Partition, first: u32, len: u16, committed: bool, since: u32) void {
        const state: SpanState = if (committed) .free_run else .decommitted;
        for (0..len) |k| {
            self.entry(first + k).* = .{
                .bucket = bytes_large_bucket,
                .state = state,
                .slots = 0,
                .used = 0,
                .quarantined = 0,
                .hint = 0,
                .issued_hi = 0,
                .run = 0,
                .chunk = no_chunk,
                .ordinal = 0,
                .empty_since = since,
                .sites = 0,
            };
        }
        const n = p.bytes_runs_len;
        const runs = self.ensureBytesRunsCap(p, n + 1) catch return;
        var pos: u32 = 0;
        while (pos < n and runs[pos].first < first) : (pos += 1) {}
        const merge_left = pos > 0 and runs[pos - 1].committed == committed and
            sameSuperPage(runs[pos - 1].first, first) and runs[pos - 1].first + runs[pos - 1].len == first;
        const merge_right = pos < n and runs[pos].committed == committed and
            sameSuperPage(first, runs[pos].first) and first + len == runs[pos].first;
        if (merge_left and merge_right) {
            runs[pos - 1].len += len + runs[pos].len;
            runs[pos - 1].empty_since = since;
            var k = pos;
            while (k + 1 < n) : (k += 1) runs[k] = runs[k + 1];
            p.bytes_runs_len = n - 1;
        } else if (merge_left) {
            runs[pos - 1].len += len;
            runs[pos - 1].empty_since = since;
        } else if (merge_right) {
            runs[pos].first = first;
            runs[pos].len += len;
            runs[pos].empty_since = since;
        } else {
            var k = n;
            while (k > pos) : (k -= 1) runs[k] = runs[k - 1];
            runs[pos] = .{ .first = first, .len = len, .committed = committed, .empty_since = since };
            p.bytes_runs_len = n + 1;
        }
    }

    fn decommitBytesRunAt(self: *Engine, p: *Partition, idx: u32) bool {
        const runs = self.bytesRunsPtr(p);
        const r = runs[idx];
        invariant.assert(r.committed, @src());
        const bytes = @as(usize, r.len) * span_bytes;
        self.heap.decommit(@as(usize, r.first) * span_bytes, bytes) catch return false;
        var k = idx;
        while (k + 1 < p.bytes_runs_len) : (k += 1) runs[k] = runs[k + 1];
        p.bytes_runs_len -= 1;
        p.bytes_free_committed_bytes -= bytes;
        p.stats.committed_span_bytes -= bytes;
        p.stats.spans_active -= r.len;
        p.stats.spans_empty -= r.len;
        p.stats.spans_decommitted += r.len;
        self.insertBytesFreeRun(p, r.first, r.len, false, r.empty_since);
        self.giveBackSharedPages(p, r.first, r.len);
        return true;
    }

    fn evictBytesFreeRuns(self: *Engine, p: *Partition, budget: usize) void {
        const now_ms = self.now_ms.load(.monotonic);
        while (p.bytes_free_committed_bytes > budget) {
            const runs = self.bytesRunsPtr(p);
            var oldest_idx: ?u32 = null;
            var oldest_age: u32 = 0;
            for (0..p.bytes_runs_len) |i| {
                if (!runs[i].committed) continue;
                const age = now_ms -% runs[i].empty_since;
                if (oldest_idx == null or age >= oldest_age) {
                    oldest_idx = @intCast(i);
                    oldest_age = age;
                }
            }
            const idx = oldest_idx orelse break;
            if (!self.decommitBytesRunAt(p, idx)) break;
        }
    }

    fn decommitBytesRunsAged(self: *Engine, p: *Partition, now_ms: u32, age_limit: u32, budget: usize, result: *DecommitResult) void {
        if (p.bytes_free_committed_bytes == 0 or p.bytes_runs_len == 0) return;
        var i: u32 = 0;
        while (i < p.bytes_runs_len) {
            const runs = self.bytesRunsPtr(p);
            const r = runs[i];
            if (!r.committed) {
                i += 1;
                continue;
            }
            const age = now_ms -% r.empty_since;
            if (age < age_limit) {
                const due = r.empty_since +% age_limit;
                result.next_due_ms = if (result.next_due_ms) |d| @min(d, due) else due;
                i += 1;
                continue;
            }
            if (result.decommitted >= budget) {
                result.more = true;
                return;
            }
            if (!self.decommitBytesRunAt(p, i)) {
                i += 1;
                continue;
            }
            result.decommitted += 1;
            // Restart from 0 because coalescing into `.decommitted` may have shifted indices.
            i = 0;
        }
    }

    /// Allocate a `bytes` large run (`> 16 KiB` up to `huge_threshold_bytes`)
    /// from the coalescing span-run pool (M8-3). `p.mutex` held.
    fn allocBytesLarge(self: *Engine, p: *Partition, bytes: usize, req_size: usize) Error![*]u8 {
        const need: u16 = @intCast(runOf(bytes));
        const run_bytes = @as(usize, need) * span_bytes;
        var first: u32 = 0;
        var found = false;
        var from_committed_free = false;

        // 1. Best-fit (smallest len, tie-break lowest address) committed free run.
        if (p.bytes_runs_len > 0) {
            const runs = self.bytesRunsPtr(p);
            var best: ?u32 = null;
            for (0..p.bytes_runs_len) |i| {
                const r = runs[i];
                if (!r.committed or r.len < need) continue;
                if (best == null or r.len < runs[best.?].len or (r.len == runs[best.?].len and r.first < runs[best.?].first)) {
                    best = @intCast(i);
                }
            }
            if (best) |idx| {
                first = runs[idx].first;
                if (runs[idx].len == need) {
                    var k = idx;
                    while (k + 1 < p.bytes_runs_len) : (k += 1) runs[k] = runs[k + 1];
                    p.bytes_runs_len -= 1;
                } else {
                    runs[idx].first += need;
                    runs[idx].len -= need;
                }
                p.bytes_free_committed_bytes -= run_bytes;
                p.stats.spans_empty -= need;
                found = true;
                from_committed_free = true;
            }
        }

        // 2. Best-fit decommitted free run (recommit only the needed spans).
        if (!found and p.bytes_runs_len > 0) {
            const runs = self.bytesRunsPtr(p);
            var best: ?u32 = null;
            for (0..p.bytes_runs_len) |i| {
                const r = runs[i];
                if (r.committed or r.len < need) continue;
                if (best == null or r.len < runs[best.?].len or (r.len == runs[best.?].len and r.first < runs[best.?].first)) {
                    best = @intCast(i);
                }
            }
            if (best) |idx| {
                const candidate = runs[idx].first;
                self.heap.recommit(@as(usize, candidate) * span_bytes, run_bytes, false) catch return error.OutOfMemory;
                first = candidate;
                if (runs[idx].len == need) {
                    var k = idx;
                    while (k + 1 < p.bytes_runs_len) : (k += 1) runs[k] = runs[k + 1];
                    p.bytes_runs_len -= 1;
                } else {
                    runs[idx].first += need;
                    runs[idx].len -= need;
                }
                p.stats.spans_decommitted -= need;
                p.stats.spans_active += need;
                p.stats.committed_span_bytes += run_bytes;
                if (self.config.fill == .poison) @memset(@as([*]u8, @ptrFromInt(self.spanAddress(first)))[0..run_bytes], 0);
                found = true;
            }
        }

        // 3. Open fresh spans at `p.frontier` (super-page safe, no bitmap needed).
        if (!found) {
            var at = p.frontier;
            if (at % super_page == 0) at += guard_bytes;
            if (at % super_page + run_bytes > super_page) at = std.mem.alignForward(usize, at, super_page) + guard_bytes;
            const end = at + run_bytes;
            if (end > p.limit) return error.OutOfMemory;
            if (self.grow_hook) |hook| if (!hook.call(hook.context)) return error.OutOfMemory;
            while (p.data_hi < end) {
                const super_start = std.mem.alignBackward(usize, p.data_hi, super_page);
                self.heap.commit(super_start + guard_bytes, super_page - guard_bytes) catch return error.OutOfMemory;
                p.data_hi = super_start + super_page;
            }
            first = @intCast(at / span_bytes);
            try self.commitMeta(&p.table_hi, @as(usize, @intCast(layout.span_table.offset)) + (@as(usize, first) + need) * @sizeOf(SpanEntry));
            @atomicStore(usize, &p.frontier, end, .release);
            p.stats.spans_active += need;
            p.stats.committed_span_bytes += run_bytes;
            p.stats.va_assigned = p.frontier - p.lo;
            if (!p.stats.pressure_raised and (p.frontier - p.lo) * 10 >= (p.limit - p.lo) * 9) self.raisePressure(p);
        }

        self.entry(first).* = .{
            .bucket = bytes_large_bucket,
            .state = .active,
            .slots = need,
            .used = 1,
            .quarantined = 0,
            .hint = 0,
            .issued_hi = 1,
            .run = need,
            .chunk = no_chunk,
            .ordinal = 0,
            .empty_since = 0,
            .sites = 0,
        };
        for (1..need) |k| self.entry(first + k).* = .{
            .bucket = bytes_large_bucket,
            .state = .run_tail,
            .slots = 0,
            .used = 0,
            .quarantined = 0,
            .hint = 0,
            .issued_hi = 0,
            .run = 0,
            .chunk = first,
            .ordinal = 0,
            .empty_since = 0,
            .sites = 0,
        };
        const b = &self.bytes_buckets[bytes_large_bucket];
        b.issued += 1;
        b.requested_total += req_size;
        p.bytes_large_live_bytes += run_bytes;
        const block: [*]u8 = @ptrFromInt(self.spanAddress(first));
        if (self.config.fill == .poison and from_committed_free) {
            self.verifyFreed(block[0..req_size], false);
        }
        self.noteAlloc(p.id, req_size, @intFromPtr(block));
        return block;
    }

    fn freeBytesLarge(self: *Engine, p: *Partition, offset: usize, bytes: usize, req_size: usize) void {
        const address = self.heap.window_base + offset;
        const first: u32 = @intCast(offset / span_bytes);
        const e = self.entry(first);
        if (offset % span_bytes != 0 or e.state == .run_tail or e.state == .unopened) return self.violation(.invalid_free, address);
        if (e.state != .active) return self.violation(.double_free, address);
        if (bytes <= GeneralClasses.max_size or runOf(bytes) != e.run) return self.violation(.wrong_size, address);
        self.noteFree(p.id, address);
        const run: u16 = e.run;
        const run_bytes = @as(usize, run) * span_bytes;
        if (self.config.fill == .poison) @memset(@as([*]u8, @ptrFromInt(address))[0..run_bytes], poison_byte);
        const b = &self.bytes_buckets[bytes_large_bucket];
        b.blockFreed();
        b.requestFreed(req_size);
        p.bytes_large_live_bytes -|= run_bytes;
        const now_ms = self.now_ms.load(.monotonic);
        p.bytes_free_committed_bytes += run_bytes;
        p.stats.spans_empty += run;
        self.insertBytesFreeRun(p, first, run, true, now_ms);
        self.boundEmpty(p);
    }

    /// The bytes partition's free committed runs (and freed huge regions,
    /// D2) wait in the empty-span cache's budget (D1): past it, what waits
    /// goes back the oldest first. The bug-finding run keeps no run
    /// (detection: a freed run is released at once).
    fn boundEmpty(self: *Engine, p: *Partition) void {
        if (self.config.retire_freed_spans) {
            if (p.bytes_free_committed_bytes > 0) self.evictBytesFreeRuns(p, 0);
            return;
        }
        const budget = self.emptyBudget(p);
        if (emptyWaiting(p) > budget) self.shrinkEmpty(p, @min(emptyWaiting(p) / 2, budget));
        if (self.free_hook != null) self.tellOfFree();
    }

    /// The next thing that is freed and waits is told of (`free_hook`). Asked before a look at what waits, it leaves nothing untold that comes during the look.
    pub fn askOfFree(self: *Engine) void {
        self.asks_of_free.store(true, .release);
    }

    noinline fn tellOfFree(self: *Engine) void {
        if (!self.asks_of_free.load(.monotonic) or !self.asks_of_free.swap(false, .acq_rel)) return;
        const hook = self.free_hook.?;
        hook.call(hook.context);
    }

    fn resizeBytesLarge(self: *Engine, offset: usize, old_run: usize, new_run: usize, old_size: usize, new_size: usize) bool {
        if (offset % span_bytes != 0) return false;
        const p = &self.bytes;
        std.Io.Threaded.mutexLockUncancelable(&p.mutex);
        defer std.Io.Threaded.mutexUnlock(&p.mutex);
        if (offset >= p.frontier) return false;
        const first: u32 = @intCast(offset / span_bytes);
        const e = self.entry(first);
        if (e.state != .active or e.bucket != bytes_large_bucket or e.run != old_run) return false;
        const b = &self.bytes_buckets[bytes_large_bucket];
        if (new_run < old_run) {
            const drop: u16 = @intCast(old_run - new_run);
            const drop_first: u32 = first + @as(u32, @intCast(new_run));
            const drop_bytes = @as(usize, drop) * span_bytes;
            if (self.config.fill == .poison) @memset(@as([*]u8, @ptrFromInt(self.spanAddress(drop_first)))[0..drop_bytes], poison_byte);
            e.run = @intCast(new_run);
            e.slots = @intCast(new_run);
            p.bytes_large_live_bytes -|= drop_bytes;
            b.requestFreed(old_size - new_size);
            const now_ms = self.now_ms.load(.monotonic);
            p.bytes_free_committed_bytes += drop_bytes;
            p.stats.spans_empty += drop;
            self.insertBytesFreeRun(p, drop_first, drop, true, now_ms);
            self.boundEmpty(p);
            return true;
        }
        // Grow in place: check if the immediately trailing run in the same super page is free!
        if (!sameSuperPage(first, first + @as(u32, @intCast(new_run - 1)))) return false;
        if (p.bytes_runs_len == 0) return false;
        const need_extra: u16 = @intCast(new_run - old_run);
        const tail_start: u32 = first + @as(u32, @intCast(old_run));
        const runs = self.bytesRunsPtr(p);
        for (0..p.bytes_runs_len) |i| {
            if (runs[i].first != tail_start) continue;
            if (runs[i].len < need_extra) return false;
            const extra_bytes = @as(usize, need_extra) * span_bytes;
            if (!runs[i].committed) {
                self.heap.recommit(@as(usize, tail_start) * span_bytes, extra_bytes, false) catch return false;
                p.stats.spans_decommitted -= need_extra;
                p.stats.spans_active += need_extra;
                p.stats.committed_span_bytes += extra_bytes;
            } else {
                p.bytes_free_committed_bytes -= extra_bytes;
                p.stats.spans_empty -= need_extra;
            }
            if (runs[i].len == need_extra) {
                var k: u32 = @intCast(i);
                while (k + 1 < p.bytes_runs_len) : (k += 1) runs[k] = runs[k + 1];
                p.bytes_runs_len -= 1;
            } else {
                runs[i].first += need_extra;
                runs[i].len -= need_extra;
            }
            for (0..need_extra) |k| self.entry(tail_start + k).* = .{
                .bucket = bytes_large_bucket,
                .state = .run_tail,
                .slots = 0,
                .used = 0,
                .quarantined = 0,
                .hint = 0,
                .issued_hi = 0,
                .run = 0,
                .chunk = first,
                .ordinal = 0,
                .empty_since = 0,
                .sites = 0,
            };
            e.run = @intCast(new_run);
            e.slots = @intCast(new_run);
            p.bytes_large_live_bytes += extra_bytes;
            b.requested_total += new_size - old_size;
            if (self.config.fill == .poison) @memset(@as([*]u8, @ptrFromInt(self.spanAddress(tail_start)))[0..extra_bytes], 0);
            return true;
        }
        return false;
    }

    /// A huge block: past a large run, whole super pages of `p`'s range. Its
    /// first span is its super page's guard, its data the spans after it,
    /// and the next super page's first span its trailing guard (oss R19,
    /// design 3.1's "its own mapping ... a guard page on each side"). Its
    /// entry names `huge_bucket`; `slots` the spans its block needs (what its
    /// free's size is checked against), `run` the region's. A freed region is
    /// decommitted and kept: the next huge block that fits it takes it (first
    /// fit, lowest address), so churning large bodies cannot use up the
    /// range. The partition's lock held.
    fn allocHuge(self: *Engine, p: *Partition, bytes: usize) Error![*]u8 {
        const need = runOf(bytes);
        if (need > std.math.maxInt(u16)) return error.OutOfMemory;
        const regions = try self.hugeRegions(p);
        // A freed region whose pages wait, of this very span count (D2): one
        // call opens it again, no fresh pages - a decoder's ring buffer made
        // and freed per body (Brotli's 2,064 KiB, just past a large run).
        var same: ?usize = null;
        for (regions[0..p.huge_count], 0..) |r, i| {
            if (r.used or !r.pending or r.committed != need) continue;
            if (same == null or r.first < regions[same.?].first) same = i;
        }
        if (same) |i| {
            const r = &regions[i];
            try self.hugeRange(@as(usize, r.first) * span_bytes, need * span_bytes, .unprotect);
            r.pending = false;
            r.used = true;
            p.huge_pending_bytes -= need * span_bytes;
            p.stats.committed_span_bytes -= need * span_bytes;
        }
        // Else a kept region it fits, lowest first.
        var best: ?usize = null;
        if (same == null) for (regions[0..p.huge_count], 0..) |r, i| {
            if (r.used or r.data_spans < need) continue;
            if (best == null or r.first < regions[best.?].first) best = i;
        };
        const index: usize = if (same) |i| regions[i].first else if (best) |i| index: {
            const r = &regions[i];
            // A region whose pages wait for their discard, of another span
            // count: discarded first, then taken as a retired one.
            if (r.pending) self.discardHugeRegion(p, r);
            // Its freed region was retired (inaccessible): bring the block's
            // spans back, a super page at a time.
            try self.hugeRange(@as(usize, r.first) * span_bytes, need * span_bytes, .recommit);
            if (self.fills(p)) @memset(@as([*]u8, @ptrFromInt(self.spanAddress(r.first)))[0 .. need * span_bytes], 0);
            r.used = true;
            r.committed = @intCast(need);
            break :index r.first;
        } else index: {
            if (p.huge_count == huge_regions_max) return error.OutOfMemory;
            var at = std.mem.alignForward(usize, p.frontier, super_page);
            const supers = (guard_bytes + need * span_bytes + super_page - 1) / super_page;
            if (browser_heap.overlapsPoisonSuperPage(at, supers * super_page)) {
                at = @as(usize, @intCast(browser_heap.poison_super_page_offset)) + super_page;
            }
            const end = at + supers * super_page;
            if (end > p.limit) return error.OutOfMemory;
            if (self.grow_hook) |hook| if (!hook.call(hook.context)) return error.OutOfMemory;
            const first = at / span_bytes + guard_spans;
            const data_spans = supers * (super_page / span_bytes) - guard_spans;
            try self.commitMeta(&p.table_hi, @as(usize, @intCast(layout.span_table.offset)) + (first + data_spans) * @sizeOf(SpanEntry));
            try self.hugeRange(first * span_bytes, need * span_bytes, .commit);
            // Class spans open past it: nothing commits over its guards.
            @atomicStore(usize, &p.frontier, end, .release);
            p.data_hi = @max(p.data_hi, end);
            p.stats.va_assigned = p.frontier - p.lo;
            for (1..data_spans) |k| self.entry(first + k).* = .{ .bucket = huge_bucket, .state = .run_tail, .slots = 0, .used = 0, .quarantined = 0, .hint = 0, .issued_hi = 0, .run = 0, .chunk = @intCast(first), .ordinal = 0, .empty_since = 0, .sites = 0 };
            regions[p.huge_count] = .{ .first = @intCast(first), .data_spans = @intCast(data_spans), .committed = @intCast(need), .used = true };
            p.huge_count += 1;
            if (!p.stats.pressure_raised and (p.frontier - p.lo) * 10 >= (p.limit - p.lo) * 9) self.raisePressure(p);
            break :index first;
        };
        self.entry(index).* = .{ .bucket = huge_bucket, .state = .active, .slots = @intCast(need), .used = 1, .quarantined = 0, .hint = 0, .issued_hi = 1, .run = @intCast(need), .chunk = no_chunk, .ordinal = 0, .empty_since = 0, .sites = 0 };
        p.stats.huge_blocks += 1;
        p.stats.huge_bytes += need * span_bytes;
        p.stats.committed_span_bytes += need * span_bytes;
        const address = self.spanAddress(index);
        self.noteAlloc(p.id, need * span_bytes, address);
        return @ptrFromInt(address);
    }

    /// Free a huge block at `offset` (its entry names `huge_bucket`), of
    /// `bytes`: its committed spans are decommitted and its region kept.
    fn freeHuge(self: *Engine, p: *Partition, offset: usize, bytes: usize) void {
        const address = self.heap.window_base + offset;
        const index = offset / span_bytes;
        const e = self.entry(index);
        if (offset % span_bytes != 0) return self.violation(.invalid_free, address);
        if (e.state != .active) return self.violation(.double_free, address);
        if (bytes <= huge_threshold_bytes or runOf(bytes) != e.slots) return self.violation(.wrong_size, address);
        const regions = self.hugeRegions(p) catch |err| invariant.unexpected(err, @src());
        const r = for (regions[0..p.huge_count]) |*r| {
            if (r.first == index) break r;
        } else return self.violation(.invalid_free, address);
        self.noteFree(p.id, address);
        const committed: usize = r.committed;
        e.state = .decommitted;
        r.used = false;
        p.stats.huge_blocks -= 1;
        p.stats.huge_bytes -= committed * span_bytes;
        // Made inaccessible at once: a read through a pointer kept past the
        // free faults, where a decommitted page would read zero. A bytes
        // block in production keeps its pages until an idle turn or the
        // empty-span budget discards them (D2): taken again before then -
        // the next body's decoder buffer - it costs one call and no fresh
        // pages. Its bytes are the page's own (pointer-free, never zeroed in
        // production: design 3.4). Everything else is discarded at once.
        if (p.id == .bytes and self.config.fill == .zero and !self.config.retire_freed_spans) {
            if (self.hugeRange(index * span_bytes, committed * span_bytes, .protect_none)) |_| {
                r.pending = true;
                e.empty_since = self.now_ms.load(.monotonic);
                p.huge_pending_bytes += committed * span_bytes;
                self.boundEmpty(p);
                return;
            } else |_| {}
        }
        self.hugeRange(index * span_bytes, committed * span_bytes, .retire) catch {};
        r.committed = 0;
        p.stats.committed_span_bytes -= committed * span_bytes;
    }

    /// Discard a freed huge region whose pages waited (D2): opened, given
    /// back and closed again - darwin discards only accessible pages (oss
    /// R3, BrowserHeap.retire) - and counted as retired.
    fn discardHugeRegion(self: *Engine, p: *Partition, r: *HugeRegion) void {
        invariant.assert(r.pending and !r.used, @src());
        const length = @as(usize, r.committed) * span_bytes;
        const offset = @as(usize, r.first) * span_bytes;
        self.hugeRange(offset, length, .unprotect) catch {};
        self.hugeRange(offset, length, .retire) catch {};
        r.pending = false;
        r.committed = 0;
        p.huge_pending_bytes -= length;
        p.stats.committed_span_bytes -= length;
    }

    /// Discard waiting huge regions, the oldest freed first, until what
    /// waits in `p` is at most `target`.
    fn discardPendingHuge(self: *Engine, p: *Partition, target: usize) void {
        const regions = self.hugeRegions(p) catch return;
        while (emptyWaiting(p) > target and p.huge_pending_bytes > 0) {
            var oldest: ?*HugeRegion = null;
            var oldest_since: u32 = 0;
            const now = self.now_ms.load(.monotonic);
            for (regions[0..p.huge_count]) |*r| {
                if (!r.pending) continue;
                const age = now -% self.entry(r.first).empty_since;
                if (oldest == null or age > oldest_since) {
                    oldest = r;
                    oldest_since = age;
                }
            }
            self.discardHugeRegion(p, oldest orelse return);
        }
    }

    /// An idle turn's part (D2): waiting huge regions freed at least
    /// `min_age_ms` before `now_ms` are discarded; the others say when.
    fn discardPendingHugeAged(self: *Engine, p: *Partition, now_ms: u32, min_age_ms: u32, result: *DecommitResult) void {
        if (p.huge_pending_bytes == 0) return;
        const regions = self.hugeRegions(p) catch return;
        for (regions[0..p.huge_count]) |*r| {
            if (!r.pending) continue;
            const since = self.entry(r.first).empty_since;
            if (now_ms -% since < min_age_ms) {
                const due = since +% min_age_ms;
                result.next_due_ms = if (result.next_due_ms) |d| @min(d, due) else due;
                continue;
            }
            self.discardHugeRegion(p, r);
            result.decommitted += 1;
        }
    }

    /// Commit, retire or recommit `[offset, offset + length)` of a huge region - with the
    /// rest of its last page, which is the region's - a super page at a time
    /// (BrowserHeap: never across a super page).
    fn hugeRange(self: *Engine, offset: usize, length: usize, comptime op: enum { commit, retire, recommit, protect_none, unprotect }) Error!void {
        var at = offset;
        const end = std.mem.alignForward(usize, offset + length, self.page);
        while (at < end) {
            const piece = @min(end, std.mem.alignForward(usize, at + 1, super_page)) - at;
            switch (op) {
                .commit => self.heap.commit(at, piece) catch return error.OutOfMemory,
                .retire => self.heap.retire(at, piece) catch return error.OutOfMemory,
                .recommit => self.heap.recommit(at, piece, true) catch return error.OutOfMemory,
                .protect_none => self.heap.protectNone(at, piece) catch return error.OutOfMemory,
                .unprotect => self.heap.unprotect(at, piece) catch return error.OutOfMemory,
            }
            at += piece;
        }
    }

    /// `p`'s huge regions: a table in the metadata pool, made at its first
    /// huge block.
    fn hugeRegions(self: *Engine, p: *Partition) Error![*]HugeRegion {
        if (p.huge_table == no_chunk) p.huge_table = try self.poolAlloc(p, huge_regions_max * @sizeOf(HugeRegion));
        return @ptrFromInt(self.heap.window_base + self.meta_pool_base + @as(usize, p.huge_table) * @sizeOf(Chunk));
    }

    // ------------------------------------------------------------------
    // Free
    // ------------------------------------------------------------------

    /// Free a State block: validated (design 3.3), filled, then held in the
    /// quarantine (a window-thread free while a task runs) or released. A
    /// node's State goes with the whole of its block.
    pub fn free(self: *Engine, ptr: [*]u8, size: usize, alignment: usize) void {
        const address = @intFromPtr(ptr);
        const offset = self.offsetOf(address) orelse return self.violation(.other_heap, address);
        const thread = platform.currentThreadToken();
        switch (self.partitionOfOffset(offset) orelse return self.violation(.invalid_free, address)) {
            .node => self.freeNode(self.nodeOfState(offset) orelse return self.violation(.invalid_free, address), size, alignment, thread, self.holds(thread)),
            .objects => {
                const want: u16 = if (classes.classOf(size, alignment)) |class| @intCast(class) else largeBucket(.objects, runOf(classes.requestBytes(size, alignment)));
                std.Io.Threaded.mutexLockUncancelable(&self.objects.mutex);
                defer std.Io.Threaded.mutexUnlock(&self.objects.mutex);
                if (self.holds(thread) and self.freeHeld(ptr, size, alignment, thread, true)) return;
                self.freeIn(&self.objects, offset, want, false, size, thread);
            },
            // A State block is never in the page's bytes or satellite partition.
            .bytes, .satellite => self.violation(.invalid_free, address),
        }
    }

    /// The place of the node whose State is at `state`; null where none is (a test's question).
    pub fn placeOfState(self: *Engine, state: *const anyopaque) ?*[instance_slot_bytes]u8 {
        const offset = self.offsetOf(@intFromPtr(state)) orelse return null;
        return if (self.partitionOfOffset(offset) == .node) self.nodeOfState(offset) else null;
    }

    /// The place of the node whose State begins at `offset` of the node partition; null where none does.
    fn nodeOfState(self: *Engine, offset: usize) ?*[instance_slot_bytes]u8 {
        const b = self.nodeBucketAt(offset) orelse return null;
        const slot = NodeParts.of(b.block_bytes).slotOfState(b.slots, offset % span_bytes) orelse return null;
        return @ptrFromInt(self.heap.window_base + offset - offset % span_bytes + slot * b.placeBytes());
    }

    /// The bucket of the span at `offset` of the node partition, once it was opened: a span never changes it. Null for one that
    /// was not, and for the later spans of a run.
    fn nodeBucketAt(self: *Engine, offset: usize) ?*const Bucket {
        if (offset >= self.node.frontier) return null;
        const e = self.entry(offset / span_bytes);
        if (e.state == .unopened or e.state == .run_tail or e.bucket >= self.node_buckets.len) return null;
        return &self.node_buckets[e.bucket];
    }

    /// Free a node's block, its Instance's slot `slot`, its stamp set dead by the slab, its State of
    /// `size`/`alignment`. `held`: a task runs on this thread (`NodeFrees`). The node partition is the
    /// window agent's alone: no lock.
    inline fn freeNode(self: *Engine, slot: *[instance_slot_bytes]u8, size: usize, alignment: usize, thread: usize, held: bool) void {
        const block: [*]u8 = @ptrCast(slot);
        const whole = node_head_bytes + size;
        if (held and self.freeNodeHeld(block, whole, alignment, thread)) return;
        self.freeNodeIn(block, whole, alignment, thread);
    }

    /// `freeNode`'s way for a block that is not held in its span - freed outside a task, a State past
    /// the classes - and for a free that is not valid, which it names.
    noinline fn freeNodeIn(self: *Engine, block: [*]u8, size: usize, alignment: usize, thread: usize) void {
        const address = @intFromPtr(block);
        const offset = self.offsetOf(address) orelse return self.violation(.other_heap, address);
        if (self.partitionOfOffset(offset) != .node) return self.violation(.invalid_free, address);
        if (!self.onNodeThread(address, thread)) return;
        // The free is untyped: any kind of the class is the right one.
        const want: u16 = if (classes.classOf(size, alignment)) |class| @intCast(class) else largeBucket(.node, runOf(classes.requestBytes(size, alignment)));
        self.freeIn(&self.node, offset, want, false, size, thread);
    }

    /// Free several nodes, one after the other (a dropped tree's, dom.plain_teardown): the task is
    /// asked about once for all of them.
    pub const NodeFrees = struct {
        engine: *Engine,
        thread: usize,
        /// Whether the frees are held in their spans: the window agent's thread, inside its task.
        held: bool,

        pub inline fn free(self: NodeFrees, slot: *[instance_slot_bytes]u8, size: usize, alignment: usize) void {
            self.engine.freeNode(slot, size, alignment, self.thread, self.held);
        }
    };

    pub inline fn nodeFrees(self: *Engine) NodeFrees {
        const thread = platform.currentThreadToken();
        return .{ .engine = self, .thread = thread, .held = self.holds(thread) };
    }

    /// Whether a node's place is at `offset`.
    fn startsNode(self: *Engine, offset: usize) bool {
        const b = self.nodeBucketAt(offset) orelse return false;
        return b.slotAt(offset % span_bytes) != null;
    }

    /// Free an Instance slot whose stamp the slab has set dead.
    pub fn freeInstance(self: *Engine, slot: *[instance_slot_bytes]u8) void {
        const address = @intFromPtr(slot);
        const offset = self.offsetOf(address) orelse return self.violation(.other_heap, address);
        switch (self.partitionOfOffset(offset) orelse return self.violation(.invalid_free, address)) {
            .objects => {},
            // A node's goes with its State (`freeNode`): asked for alone, it is dead already.
            .node => return self.violation(if (self.startsNode(offset)) .double_free else .invalid_free, address),
            .satellite, .bytes => return self.violation(.invalid_free, address),
        }
        const thread = platform.currentThreadToken();
        std.Io.Threaded.mutexLockUncancelable(&self.objects.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.objects.mutex);
        if (self.holds(thread) and self.freeInstanceHeld(slot)) return;
        self.freeIn(&self.objects, offset, instance_bucket, true, instance_fill_bytes, thread);
    }

    /// Free an Instance and its State of `size`/`alignment` at `state`, no node's
    /// (`freeNode`): `free` of the State block, then `freeInstance` of the slot
    /// (`allocInstanceWith`'s counterpart).
    ///
    /// Inside a task both are held in their spans, the objects lock taken once.
    /// Whatever is not - a State past the classes, a free that is not valid, a
    /// free outside a task - goes the two calls' way, which says what is wrong
    /// with either: nothing was changed before.
    pub fn freeInstanceWith(self: *Engine, slot: *[instance_slot_bytes]u8, state: [*]u8, size: usize, alignment: usize) void {
        const thread = platform.currentThreadToken();
        if (self.holds(thread)) {
            std.Io.Threaded.mutexLockUncancelable(&self.objects.mutex);
            defer std.Io.Threaded.mutexUnlock(&self.objects.mutex);
            if (self.freeBothHeld(slot, state, size, alignment, thread)) return;
        }
        self.free(state, size, alignment);
        self.freeInstance(slot);
    }

    /// `freeInstanceWith` of several objects, one after the other: the lock is
    /// taken once and the task asked about once for all of them (what a safe
    /// point frees of a collection's dead events: SlabAllocator.
    /// freeTornDownObjects). Until `end` the caller asks nothing else of this
    /// heap.
    pub fn objectFrees(self: *Engine) ObjectFrees {
        const thread = platform.currentThreadToken();
        const held = self.holds(thread);
        if (held) std.Io.Threaded.mutexLockUncancelable(&self.objects.mutex);
        return .{ .engine = self, .thread = thread, .held = held };
    }

    pub const ObjectFrees = struct {
        engine: *Engine,
        thread: usize,
        /// Whether the frees are held in their spans (the window agent's
        /// thread, inside its task): then, and only then, the objects lock is.
        held: bool,

        pub inline fn free(self: *ObjectFrees, slot: *[instance_slot_bytes]u8, state: [*]u8, size: usize, alignment: usize) void {
            if (self.held and self.engine.freeBothHeld(slot, state, size, alignment, self.thread)) return;
            self.freeEach(slot, state, size, alignment);
        }

        /// The two calls' way, each with its own lock.
        noinline fn freeEach(self: *ObjectFrees, slot: *[instance_slot_bytes]u8, state: [*]u8, size: usize, alignment: usize) void {
            if (self.held) std.Io.Threaded.mutexUnlock(&self.engine.objects.mutex);
            defer if (self.held) std.Io.Threaded.mutexLockUncancelable(&self.engine.objects.mutex);
            self.engine.free(state, size, alignment);
            self.engine.freeInstance(slot);
        }

        pub fn end(self: *ObjectFrees) void {
            if (self.held) std.Io.Threaded.mutexUnlock(&self.engine.objects.mutex);
            self.* = undefined;
        }
    };

    // ------------------------------------------------------------------
    // Storage that waits for the next node of its type
    // ------------------------------------------------------------------

    /// A node's block, `slot` and its State, freed for everyone but the one who
    /// keeps it for the next node of that type (runtime.DeadStorage): filled as a
    /// freed one is, all but its stamp (`fillNode`), from here until `wakeNode`.
    /// The heap has it as issued meanwhile: no quarantine, no span takes it, and
    /// its site stays what it was, that type's.
    pub inline fn restNode(self: *Engine, slot: *align(16) [instance_slot_bytes]u8, state: []align(16) u8) void {
        switch (self.config.fill) {
            inline else => |fill| fillNode(slot, state.ptr, state.len, fill.byte()),
        }
        if (comptime alloc_log_compiled) self.noteFree(.node, @intFromPtr(slot));
    }

    /// Whether a freed block of this heap reads zero: what `restZero` is for.
    pub fn freesToZero(self: *const Engine) bool {
        return self.config.fill == .zero;
    }

    /// `restNode` for a State of `state_bytes`, known when Crane is compiled, in a heap that `freesToZero`: ten stores, with
    /// nothing asked for each of a collection's hundred thousand dead.
    pub inline fn restZero(self: *Engine, comptime state_bytes: usize, slot: *align(16) [instance_slot_bytes]u8, state: *align(8) [state_bytes]u8) void {
        slot[0..instance_fill_bytes].* = @splat(0);
        state.* = @splat(0);
        if (comptime alloc_log_compiled) self.noteFree(.node, @intFromPtr(slot));
    }

    /// The block is issued to a node again: it reads as `restNode` left it, or
    /// someone wrote into a freed block, which is said; and it is zero, all but
    /// its stamp, which the caller writes. `reads_zero`: as its heap says
    /// (`freesToZero`). Its heap is found by its address when there is something
    /// to say.
    pub fn wakeNode(comptime state_bytes: usize, slot: *align(16) [instance_slot_bytes]u8, state: *align(16) [state_bytes]u8, reads_zero: bool) callconv(hot) void {
        if (builtin.mode == .debug) invariant.assert(reads_zero == of(browser_heap.heapOf(slot)).freesToZero(), @src());
        if (!reads_zero or !nodeReadsZero(state_bytes, slot, state)) {
            @branchHint(.unlikely);
            of(browser_heap.heapOf(slot)).verifyNode(slot, state, false);
        }
        if (comptime alloc_log_compiled) of(browser_heap.heapOf(slot)).noteAlloc(.node, node_head_bytes + state_bytes, @intFromPtr(slot));
    }

    /// `restNode` for an object that is no node: its Instance slot and its
    /// State's block, both the objects partition's.
    pub inline fn restPair(self: *Engine, slot: *[instance_slot_bytes]u8, state: []align(16) u8) void {
        switch (self.config.fill) {
            inline else => |fill| {
                fillHeld(state.ptr, state.len, fill.byte());
                @memset(slot[0..instance_fill_bytes], fill.byte());
            },
        }
        if (comptime alloc_log_compiled) {
            self.noteFree(.objects, @intFromPtr(slot));
            self.noteFree(.objects, @intFromPtr(state.ptr));
        }
    }

    /// `restPair` for a State's block of `state_bytes`, known when Crane is
    /// compiled: in a heap that fills with zeros, a store for each 16 of them.
    pub inline fn restPairOf(self: *Engine, comptime state_bytes: usize, slot: *[instance_slot_bytes]u8, state: *align(16) [state_bytes]u8) void {
        if (self.config.fill != .zero) return self.restPair(slot, state);
        state.* = @splat(0);
        slot[0..instance_fill_bytes].* = @splat(0);
        if (comptime alloc_log_compiled) {
            self.noteFree(.objects, @intFromPtr(slot));
            self.noteFree(.objects, @intFromPtr(state));
        }
    }

    /// `wakeNode` for the two of an object that is no node, `state_bytes` of
    /// its State's block.
    pub inline fn wakePair(self: *Engine, slot: *align(16) [instance_slot_bytes]u8, comptime state_bytes: usize, state: [*]align(16) u8) void {
        if (self.config.fill != .zero or !zeroSized(state_bytes, state) or !zeroSized(instance_fill_bytes, slot)) {
            self.verifyFreed(state[0..state_bytes], false);
            self.verifyFreed(slot[0..instance_fill_bytes], false);
        }
        if (comptime alloc_log_compiled) {
            self.noteAlloc(.objects, instance_fill_bytes, @intFromPtr(slot));
            self.noteAlloc(.objects, state_bytes, @intFromPtr(state));
        }
    }

    /// `restNode` for a satellite: the `bytes` of its slot, all of it.
    pub inline fn restSatellite(self: *Engine, comptime bytes: usize, block: *align(16) [bytes]u8) void {
        switch (self.config.fill) {
            inline else => |fill| block.* = @splat(fill.byte()),
        }
        if (comptime alloc_log_compiled) self.noteFree(.satellite, @intFromPtr(block));
    }

    /// `wakeNode` for one: it reads as `restSatellite` left it, and is zero.
    pub inline fn wakeSatellite(comptime bytes: usize, block: *align(16) [bytes]u8, reads_zero: bool) void {
        if (builtin.mode == .debug) invariant.assert(reads_zero == of(browser_heap.heapOf(block)).freesToZero(), @src());
        if (!reads_zero or !zeroSized(bytes, block)) {
            @branchHint(.unlikely);
            of(browser_heap.heapOf(block)).verifyFreed(block, false);
        }
        if (comptime alloc_log_compiled) of(browser_heap.heapOf(block)).noteAlloc(.satellite, bytes, @intFromPtr(block));
    }

    /// Storage that waits was freed already.
    pub fn namedFreedTwice(self: *Engine, slot: *[instance_slot_bytes]u8) void {
        self.violation(.double_free, @intFromPtr(slot));
    }

    inline fn offsetOf(self: *Engine, address: usize) ?usize {
        const base = self.heap.reserved.base;
        if (address -% base >= self.heap.reserved.size) return null;
        return address - self.heap.window_base;
    }

    /// `want`: the bucket a node free's class names in kind 0, or the exact
    /// bucket.
    /// `thread`: the freeing thread's id where the caller read it already.
    fn freeIn(self: *Engine, p: *Partition, offset: usize, want: u16, instance: bool, size: usize, thread: ?usize) void {
        const address = self.heap.window_base + offset;
        const index = offset / span_bytes;
        const e = self.entry(index);
        if (offset >= p.frontier or e.state == .unopened or e.state == .run_tail) return self.violation(.invalid_free, address);
        if (e.state != .active) return self.violation(.double_free, address);
        // A huge block's span, freed as a class or a large run.
        if (e.bucket == huge_bucket) return self.violation(.wrong_size, address);
        const b = &self.buckets(p.id)[e.bucket];
        // Not the start of one of the span's blocks: an interior pointer.
        const slot = b.slotAt(offset - index * span_bytes) orelse return self.violation(.invalid_free, address);
        // A block's start, freed as another class.
        const matches = if (p.id == .node and !instance and b.kind == .class)
            e.bucket % Classes.count == want
        else
            e.bucket == want;
        if (!matches) return self.violation(if (instance or b.kind == .instance) .invalid_free else .wrong_size, address);
        const map = self.slotMap(index);
        if (slotGet(map, slot) != .allocated) return self.violation(.double_free, address);
        self.noteFree(p.id, address);

        const block: [*]u8 = @ptrFromInt(address);
        // The page's bytes are neither zeroed nor held (design 1.2: the
        // bytes partition's traffic is the census's tiny, short-lived
        // strings, and its blocks hold no pointer to stale); a poisoning heap
        // poisons them, to find a read after free. Design 3.4: production
        // general objects zero up to the first 1 KiB on free (remainder zeroed
        // on reissue).
        if (self.fills(p)) {
            if (p.id == .node) {
                const state = NodeParts.of(b.block_bytes).stateOf(@ptrCast(@alignCast(block)));
                fillNode(block, state, b.fill_bytes - node_head_bytes, self.config.fillByte());
            } else {
                const fill_len = if (b.general and p.id == .objects and self.config.fill == .zero)
                    @min(b.fill_bytes, general_objects_zero_cap)
                else
                    b.fill_bytes;
                @memset(block[0..fill_len], self.config.fillByte());
            }
        }
        b.blockFreed();
        b.requestFreed(size);

        // A State block or an Instance slot comes here past `freeHeld` only
        // when it is larger than the quarantine takes: free at once.
        if (p.id != .bytes and self.holds(thread) and (b.general or b.kind == .large)) {
            slotSet(map, slot, .quarantined, mapShared(p, b));
            e.quarantined += 1;
            self.hold(address, b.block_bytes, p.id == .objects);
            return;
        }
        self.releaseSlot(p, b, index, slot, self.now_ms.load(.monotonic));
    }

    /// Free a State or satellite block and hold it in its span: every check
    /// `freeIn` makes, its fill, its slot's state and the counts, all now. The
    /// quarantine's list gets the span's one entry with its first held block
    /// (`Quarantine.spans`). False, and nothing changed: not a valid free of a
    /// block of a class, or one past the cap - `freeIn` frees it, or says what
    /// is wrong.
    ///
    /// On the window agent's thread (`thread`), inside its task. For a block
    /// of the objects partition the caller holds its lock (`objects_locked`).
    fn freeHeld(self: *Engine, block: [*]u8, size: usize, alignment: usize, thread: usize, objects_locked: bool) bool {
        const g = self.spanFreesOf(block, thread, objects_locked) orelse return false;
        if (g.block_bytes != classes.blockBytesOf(size, alignment) orelse return false) return false;
        const slot = g.div.at(@intFromPtr(block) & (span_bytes - 1)) orelse return false;
        const at = Allocated.of(g.map, slot) orelse return false;
        at.hold();
        if (alloc_log_compiled) self.noteFree(self.partitionOfOffset(@as(usize, g.span) * span_bytes).?, @intFromPtr(block));
        switch (self.config.fill) {
            inline else => |fill| fillHeld(block, g.block_bytes, fill.byte()),
        }
        g.bucket.freed +%= 1;
        g.bucket.requested_freed +%= size;
        self.quarantine.total_held += 1;
        self.quarantine.held_bytes += g.block_bytes;
        self.heldIn(g.entry, g.span);
        if (self.quarantine.held_bytes > self.quarantine.next_pass) self.pass(g.block_bytes, &.{.{ .span = g.span, .slot = slot }}, objects_locked);
        return true;
    }

    /// `freeHeld` of a node's block of `size` bytes in all (lane parse2, GitHub #735: every node that
    /// dies comes here).
    inline fn freeNodeHeld(self: *Engine, block: [*]u8, size: usize, alignment: usize, thread: usize) bool {
        const q = &self.quarantine;
        const g = self.spanFreesOf(block, thread, false) orelse return false;
        if (g.node_bytes != classes.blockBytesOf(size, alignment) orelse return false) return false;
        const within = @intFromPtr(block) & (span_bytes - 1);
        if (within % instance_slot_bytes != 0) return false;
        // An address among the States is a slot past the last, which nobody was given: not allocated.
        const slot = within / instance_slot_bytes;
        const at = Allocated.of(g.map, slot) orelse return false;
        at.hold();
        if (alloc_log_compiled) self.noteFree(.node, @intFromPtr(block));
        const state = g.parts.stateOfSlot(@ptrCast(@alignCast(block)), slot);
        switch (self.config.fill) {
            inline else => |fill| fillNode(block, state, g.node_bytes - node_head_bytes, fill.byte()),
        }
        g.bucket.blockFreed();
        g.bucket.requested_freed +%= size;
        q.total_held += 1;
        q.held_bytes += g.node_bytes;
        self.heldIn(g.entry, g.span);
        if (q.held_bytes > q.next_pass) self.pass(g.node_bytes, &.{.{ .span = g.span, .slot = slot }}, false);
        return true;
    }

    /// Fill a freed node's block, its place `slot` and its State's `state_bytes`: all of it but the stamp, which the slab
    /// set dead and a stale reader still asks (`node_head_bytes`).
    inline fn fillNode(slot: [*]u8, state: [*]u8, state_bytes: usize, byte: u8) void {
        @memset(slot[0..instance_fill_bytes], byte);
        fillHeld(state, state_bytes, byte);
    }

    /// `freeHeld` of an Instance slot. The objects lock held.
    fn freeInstanceHeld(self: *Engine, slot: *[instance_slot_bytes]u8) bool {
        const g = self.slotFreesOf(slot) orelse return false;
        const within = @intFromPtr(slot) & (span_bytes - 1);
        if (within % instance_slot_bytes != 0) return false;
        const at = Allocated.of(g.map, within / instance_slot_bytes) orelse return false;
        self.holdInstance(slot, at);
        self.quarantine.total_held += 1;
        self.quarantine.held_bytes += instance_slot_bytes;
        self.heldIn(g.entry, g.span);
        if (self.quarantine.held_bytes > self.quarantine.next_pass) self.pass(instance_slot_bytes, &.{.{ .span = g.span, .slot = within / instance_slot_bytes }}, true);
        return true;
    }

    /// `freeHeld` of a State block and `freeInstanceHeld` of its slot, one after
    /// the other in every count, with one lock, one question about the task and
    /// one about the next pass. Each is checked before either is changed. The
    /// objects lock held.
    inline fn freeBothHeld(self: *Engine, slot: *[instance_slot_bytes]u8, state: [*]u8, size: usize, alignment: usize, thread: usize) bool {
        const q = &self.quarantine;
        const g = self.spanFreesOf(state, thread, true) orelse return false;
        if (g.state_bytes != classes.blockBytesOf(size, alignment) orelse return false) return false;
        const state_slot = g.div.at(@intFromPtr(state) & (span_bytes - 1)) orelse return false;
        const state_at = Allocated.of(g.map, state_slot) orelse return false;
        const h = self.slotFreesOf(slot) orelse return false;
        const within = @intFromPtr(slot) & (span_bytes - 1);
        if (within % instance_slot_bytes != 0) return false;
        const slot_at = Allocated.of(h.map, within / instance_slot_bytes) orelse return false;

        state_at.hold();
        if (alloc_log_compiled) self.noteFree(.objects, @intFromPtr(state));
        switch (self.config.fill) {
            inline else => |fill| fillHeld(state, g.state_bytes, fill.byte()),
        }
        g.bucket.freed +%= 1;
        g.bucket.requested_freed +%= size;
        self.holdInstance(slot, slot_at);
        q.total_held += 2;
        q.held_bytes += g.state_bytes + instance_slot_bytes;
        self.heldIn(g.entry, g.span);
        self.heldIn(h.entry, h.span);
        if (q.held_bytes > q.next_pass) self.pass(g.state_bytes + instance_slot_bytes, &.{
            .{ .span = g.span, .slot = state_slot },
            .{ .span = h.span, .slot = within / instance_slot_bytes },
        }, true);
        return true;
    }

    /// An Instance slot's own part of its hold: its state, its fill, its count.
    inline fn holdInstance(self: *Engine, slot: *[instance_slot_bytes]u8, at: Allocated) void {
        at.hold();
        if (alloc_log_compiled) self.noteFree(.objects, @intFromPtr(slot));
        switch (self.config.fill) {
            inline else => |fill| @memset(slot[0..instance_fill_bytes], fill.byte()),
        }
        const b = &self.objects_buckets[instance_bucket];
        b.blockFreed();
        b.requested_freed +%= instance_fill_bytes;
    }

    /// One more block of span `index` is held: the span's count, and with its
    /// first its entry in the list.
    inline fn heldIn(self: *Engine, e: *SpanEntry, index: u32) void {
        if (builtin.mode == .debug) invariant.assert(self.fourthStateIs(index) == .held_young, @src());
        e.quarantined += 1;
        if (e.quarantined == 1) self.listHeldSpan(index);
    }

    noinline fn listHeldSpan(self: *Engine, index: u32) void {
        const q = &self.quarantine;
        const capacity: usize = if (q.committed_spans != 0) q.committed_spans else quarantine_inline_spans;
        if (q.spans == capacity and !self.growSpans()) {
            // No room for the span: free at once.
            q.total_evicted += 1;
            q.held_bytes -= self.releaseHeldSpan(index);
            return;
        }
        (self.spansTop() - 1 - q.spans)[0] = index;
        q.spans += 1;
    }

    /// What the frees of the span `block` is in need of it; null for a span
    /// whose blocks are not held in it, or no span of State or satellite
    /// blocks at all.
    inline fn spanFreesOf(self: *Engine, block: [*]u8, thread: usize, objects_locked: bool) ?*SpanFrees {
        const key = @intFromPtr(block) / span_bytes;
        const g = &self.quarantine.frees[key % span_frees_kept];
        if (g.key != key and !self.readSpanFrees(g, key, thread, objects_locked)) return null;
        return g;
    }

    inline fn slotFreesOf(self: *Engine, slot: *[instance_slot_bytes]u8) ?*SlotFrees {
        const key = @intFromPtr(slot) / span_bytes;
        const g = &self.quarantine.slot_frees[key % slot_frees_kept];
        if (g.key != key and !self.readSlotFrees(g, key)) return null;
        return g;
    }

    /// Fill a freed State block. Nearly every one is a node's (96 or 112 bytes)
    /// or a dropped event's (up to 256): a store or two a cache line, where a
    /// call to memset costs more than it writes (57 instructions for a plain
    /// event's).
    inline fn fillHeld(block: [*]u8, len: usize, byte: u8) void {
        switch (len / 8) {
            inline 1...32 => |words| {
                invariant.assert(len == words * 8, @src());
                @memset(block[0 .. words * 8], byte);
            },
            else => if (len >= 128 and len <= 256) fillTwice(block, len, byte) else @memset(block[0..len], byte),
        }
    }

    /// `fillHeld` of 128 to 256 bytes, as the State of an event, a URL or an
    /// observer is: the first 128 and the last 128, whatever is between them
    /// twice. A call to memset was 71 instructions of each event's end.
    inline fn fillTwice(block: [*]u8, len: usize, byte: u8) void {
        invariant.assert(len >= 128, @src());
        block[0..128].* = @splat(byte);
        block[len - 128 ..][0..128].* = @splat(byte);
    }

    /// Read what the frees of the span at `key` need of it into `g`; false,
    /// and `g` as it was, for a span whose blocks are not held in it.
    noinline fn readSpanFrees(self: *Engine, g: *SpanFrees, key: usize, thread: usize, objects_locked: bool) bool {
        const offset = self.offsetOf(key * span_bytes) orelse return false;
        const pid = self.partitionOfOffset(offset) orelse return false;
        switch (pid) {
            .node, .satellite => if (self.node.owner != thread) return false,
            .objects => if (!objects_locked) return false,
            .bytes => return false,
        }
        if (offset >= self.partition(pid).frontier) return false;
        const index: u32 = @intCast(offset / span_bytes);
        const e = self.entry(index);
        if (e.state != .active or e.bucket == huge_bucket) return false;
        const b = &self.buckets(pid)[e.bucket];
        // With the slot freed with it, a block must fit under what a pass
        // leaves (`pass`).
        if (b.general or b.kind != .class or b.block_bytes + instance_slot_bytes > heldBlockMax(self.config.quarantine_cap)) return false;
        g.* = .{
            .key = key,
            .block_bytes = b.block_bytes,
            .node_bytes = if (pid == .node) b.block_bytes else 0,
            .parts = if (pid == .node) .of(b.block_bytes) else .none,
            .state_bytes = if (pid == .objects) b.block_bytes else 0,
            .div = .of(b.block_bytes),
            .span = index,
            .map = self.slotMap(index),
            .bucket = b,
            .entry = e,
        };
        return true;
    }

    /// `readSpanFrees` for a span of Instance slots. The objects lock held.
    noinline fn readSlotFrees(self: *Engine, g: *SlotFrees, key: usize) bool {
        const offset = self.offsetOf(key * span_bytes) orelse return false;
        if (self.partitionOfOffset(offset) != .objects or offset >= self.objects.frontier) return false;
        const index: u32 = @intCast(offset / span_bytes);
        const e = self.entry(index);
        if (e.state != .active or e.bucket != instance_bucket) return false;
        if (instance_slot_bytes > heldBlockMax(self.config.quarantine_cap)) return false;
        g.* = .{ .key = key, .map = self.slotMap(index), .entry = e, .span = index };
        return true;
    }

    /// Whether a free on this thread now is held: the window agent's loop
    /// runs a task, on this thread.
    inline fn holds(self: *Engine, thread: ?usize) bool {
        return self.quarantine.holder.load(.monotonic) == (thread orelse platform.currentThreadToken());
    }

    /// Every held block of span `index` is free again, all at once: one write
    /// to each word of its slot map, one step of its counts. Returns their
    /// bytes.
    ///
    /// The span takes them in one write; a later claim issues them, lowest
    /// first (`Claim`). The objects lock held for a span of that partition.
    fn releaseHeldSpan(self: *Engine, index: usize) usize {
        const e = self.entry(index);
        var n: u16 = 0;
        var lowest_slot: usize = 0;
        for (self.slotMap(index)[0..issuedWords(e)], 0..) |*word, w| {
            const old = @atomicLoad(u64, word, .monotonic);
            const held = heldPairs(old);
            if (held == 0) continue;
            @atomicStore(u64, word, old & ~(held | held >> 1), .monotonic);
            if (n == 0) lowest_slot = w * 32 + @ctz(held) / 2;
            n += @popCount(held);
        }
        return self.heldFreed(index, lowest_slot, n);
    }

    /// The words of the span's slot map with a slot ever issued.
    inline fn issuedWords(e: *const SpanEntry) usize {
        return (@as(usize, e.issued_hi) + 31) / 32;
    }

    /// What the fourth state of a slot of span `index` means (`SlotState`):
    /// `held_young` in a span the quarantine holds blocks in, `cached` in one an
    /// agent's cache takes blocks from, and neither in any other.
    fn fourthStateIs(self: *Engine, index: usize) enum { held_young, cached, neither } {
        const pid = self.partitionOfOffset(index * span_bytes).?;
        const e = self.entry(index);
        if (e.bucket >= self.buckets(pid).len) return .neither;
        const b = &self.buckets(pid)[e.bucket];
        if (b.kind == .large) return .neither;
        if (b.general) return .cached;
        return if (pid == .bytes) .neither else .held_young;
    }

    /// The held slots of a word of a span's slot map, old and young, by their
    /// pairs' high bits.
    inline fn heldPairs(word: u64) u64 {
        comptime std.debug.assert(@backingInt(SlotState.quarantined) == 2 and @backingInt(SlotState.held_young) == 3);
        return word & pair_high;
    }

    /// The old ones alone.
    inline fn oldPairs(word: u64) u64 {
        return word & pair_high & ~(word << 1);
    }

    /// `n` held slots of span `index` are free in its map: its counts.
    fn heldFreed(self: *Engine, index: usize, lowest_slot: usize, n: u16) usize {
        if (n == 0) return 0;
        const p = self.partition(self.partitionOfOffset(index * span_bytes).?);
        const e = self.entry(index);
        const b = &self.buckets(p.id)[e.bucket];
        e.quarantined -= n;
        self.slotsFreed(p, b, index, lowest_slot, n, self.now_ms.load(.monotonic));
        return @as(usize, n) * b.block_bytes;
    }

    /// The slot is free in its span again: the span may have room, or be
    /// empty (aged from `since`, its last release).
    fn releaseSlot(self: *Engine, p: *Partition, b: *Bucket, index: usize, slot: usize, since: u32) void {
        slotSet(self.slotMap(index), slot, .free, mapShared(p, b));
        self.slotsFreed(p, b, index, slot, 1, since);
    }

    /// `n` slots of the span are free in its map again, `lowest` the lowest
    /// of them: its counts, its tiers, and - with none of its slots in use -
    /// its emptying.
    fn slotsFreed(self: *Engine, p: *Partition, b: *Bucket, index: usize, lowest_slot: usize, n: u16, since: u32) void {
        const e = self.entry(index);
        e.empty_since = since;
        if (lowest_slot < e.hint) e.hint = @intCast(lowest_slot);
        const was_full = e.used == e.slots;
        e.used -= n;
        if (was_full) {
            self.setTier(p, b, e, .room, true);
            if (b.current == no_span or index < b.current) b.current = @intCast(index);
        }
        if (e.used == 0) {
            self.setTier(p, b, e, .empty, true);
            p.stats.spans_empty += 1;
            // The bug-finding run makes it inaccessible at once - unless it
            // is the span the bucket allocates from next (no lower span has
            // room): a block made and freed alone would otherwise retire and
            // recommit its span on every cycle.
            if (self.config.retire_freed_spans and b.kind != .instance and (p.id != .node or stamps_ask_first) and
                b.current != no_span and b.current < index and
                self.retired.load(.monotonic) < Config.retired_spans_max)
            {
                self.releaseSpan(p, b, @intCast(index), true);
                return;
            }
            self.emptied(p, @intCast(index));
            if (self.free_hook != null) self.tellOfFree();
        }
    }

    // ------------------------------------------------------------------
    // The empty-span cache (lane hardfix3 D1)
    // ------------------------------------------------------------------

    /// Whether `p`'s emptied spans wait by need, and not under a cap alone
    /// (`empty_ring_len` says how): every partition's but the bytes one's.
    inline fn waitsByNeed(p: *const Partition) bool {
        return p.id != .bytes;
    }

    /// The dirty bytes `p`'s emptied spans and freed runs may hold while
    /// they wait for an idle turn: the committed span bytes >> shift, never
    /// under the partition's floor (`empty_budget_shift`, `empty_budget_floor`),
    /// and the bytes partition's boost while it thrashes (`Partition.
    /// empty_boost`, D1b). For spans that wait by need, what may wait when a
    /// span is committed (`payForCommit`).
    fn emptyBudget(self: *const Engine, p: *const Partition) usize {
        _ = self;
        return @max(empty_budget_floor[@backingInt(p.id)], p.stats.committed_span_bytes >> empty_budget_shift) + p.empty_boost;
    }

    /// What waits now: emptied spans, the bytes partition's free committed
    /// runs, and its freed huge regions not yet discarded (D2).
    inline fn emptyWaiting(p: *const Partition) usize {
        return p.empty_dirty + p.bytes_free_committed_bytes + p.huge_pending_bytes;
    }

    /// The ring of `p`'s emptied spans, made at its first use (a run of pool
    /// chunks, every entry `no_span`); null when the pool has no room - the
    /// budget is then kept by decommitting the span that emptied.
    fn emptyRing(self: *Engine, p: *Partition) ?[*]u32 {
        if (p.empty_ring == no_chunk) {
            p.empty_ring = self.poolAlloc(p, empty_ring_len * @sizeOf(u32)) catch return null;
            const ring: [*]u32 = @ptrFromInt(self.heap.window_base + self.meta_pool_base + @as(usize, p.empty_ring) * @sizeOf(Chunk));
            @memset(ring[0..empty_ring_len], no_span);
            return ring;
        }
        return @ptrFromInt(self.heap.window_base + self.meta_pool_base + @as(usize, p.empty_ring) * @sizeOf(Chunk));
    }

    /// Span `index` of `p` has emptied (its last block went back): it waits,
    /// committed, counted in the partition's empty dirty bytes and named in
    /// its ring as the newest. The ring's oldest entry, overwritten, goes
    /// back to the OS. In the bytes partition, past the budget the oldest go
    /// back until what waits is half the budget (PartitionAlloc's RegisterEmpty
    /// and ShrinkEmptySlotSpansRing, partition_page.cc / partition_root.cc @
    /// Chromium 461c62b66d7c, reproduced); in the others past
    /// `empty_waiting_max` alone. Never this span first: a free followed by an
    /// allocation of its class finds it committed.
    fn emptied(self: *Engine, p: *Partition, index: u32) void {
        const e = self.entry(index);
        invariant.assert(e.used == 0 and e.state == .active and e.flags & (SpanEntry.flag_empty_dirty | SpanEntry.flag_in_ring) == 0, @src());
        p.empty_dirty += @as(usize, e.run) * span_bytes;
        e.flags |= SpanEntry.flag_empty_dirty;
        const ring = self.emptyRing(p) orelse {
            if (emptyWaiting(p) > self.emptyBudget(p)) self.decommitEmpty(p, index);
            return;
        };
        const at = p.empty_ring_next;
        const oldest = ring[at];
        if (oldest != no_span) self.decommitEmpty(p, oldest);
        ring[at] = index;
        e.flags |= SpanEntry.flag_in_ring;
        e.hint = at;
        p.empty_ring_next = @intCast((@as(usize, at) + 1) % empty_ring_len);
        p.empty_ring_held = @min(p.empty_ring_held + 1, empty_ring_len);
        if (waitsByNeed(p)) {
            // Runs of several spans: the ring's places are not what bounds them.
            if (p.empty_dirty > empty_waiting_max) _ = self.giveBackOldest(p, p.empty_dirty - empty_waiting_max, empty_ring_len);
            return;
        }
        const budget = self.emptyBudget(p);
        if (emptyWaiting(p) > budget) self.shrinkEmpty(p, @min(emptyWaiting(p) / 2, budget));
    }

    /// The span at `e` stops waiting - a block is issued from it again, or
    /// it is decommitted: out of the empty dirty bytes and out of the ring,
    /// its hint the lowest slot again.
    fn leftEmpty(self: *Engine, p: *Partition, e: *SpanEntry) void {
        if (e.flags & SpanEntry.flag_empty_dirty != 0) {
            p.empty_dirty -= @as(usize, e.run) * span_bytes;
            p.empty_low = @min(p.empty_low, p.empty_dirty);
            e.flags &= ~SpanEntry.flag_empty_dirty;
        }
        if (e.flags & SpanEntry.flag_in_ring != 0) {
            const ring = self.emptyRing(p).?;
            invariant.assert(ring[e.hint] != no_span, @src());
            ring[e.hint] = no_span;
            e.flags &= ~SpanEntry.flag_in_ring;
            e.hint = 0;
        }
    }

    /// The span that has waited longest in `p`'s ring, or null when none waits
    /// there. The places passed on the way are of spans that left it.
    fn oldestWaiting(self: *Engine, p: *Partition) ?u32 {
        if (p.empty_ring_held == 0) return null;
        const ring = self.emptyRing(p).?;
        while (p.empty_ring_held != 0) : (p.empty_ring_held -= 1) {
            const at = (@as(usize, p.empty_ring_next) + empty_ring_len - p.empty_ring_held) % empty_ring_len;
            if (ring[at] != no_span) return ring[at];
        }
        return null;
    }

    /// Give back the spans that waited longest in `p`, until `bytes` went or
    /// `spans` of them did. What of `bytes` is left: 0 when no span waits.
    fn giveBackOldest(self: *Engine, p: *Partition, bytes: usize, spans: usize) usize {
        var left = bytes;
        for (0..spans) |_| {
            if (left == 0) return 0;
            const index = self.oldestWaiting(p) orelse return 0;
            const e = self.entry(index);
            self.releaseSpan(p, &self.buckets(p.id)[e.bucket], index, false);
            // The OS kept it: it waits on, and is not asked for again now.
            if (e.state == .active) return 0;
            left -|= @as(usize, e.run) * span_bytes;
        }
        return left;
    }

    /// `bytes` of spans of `p` were committed, for a block that no span that
    /// waits can serve: while more than the budget waits, as many bytes that
    /// waited longest go back for them.
    fn payForCommit(self: *Engine, p: *Partition, bytes: usize) void {
        if (!waitsByNeed(p)) return;
        const waiting = p.empty_dirty;
        const budget = self.emptyBudget(p);
        if (waiting > budget) _ = self.giveBackOldest(p, @min(bytes, waiting - budget), empty_ring_len);
    }

    /// A task ended while the loop has more to do: what the partitions had no
    /// need of goes back (`empty_ring_len`). The window agent's turns ask, and
    /// its thread owns the node and satellite partitions; the objects one is
    /// every agent's, under its lock.
    fn giveBackUnneeded(self: *Engine) void {
        const now = self.now_ms.load(.monotonic);
        const look = now -% self.need_looked_ms >= need_look_ms;
        if (look) self.need_looked_ms = now;
        self.giveBackUnneededOf(&self.node, look);
        self.giveBackUnneededOf(&self.satellite, look);
        // Written here alone, so read without the lock.
        if (!look and self.objects.empty_unneeded == 0) return;
        std.Io.Threaded.mutexLockUncancelable(&self.objects.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.objects.mutex);
        self.giveBackUnneededOf(&self.objects, look);
    }

    fn giveBackUnneededOf(self: *Engine, p: *Partition, look: bool) void {
        if (look) {
            p.empty_unneeded = p.empty_low;
            p.empty_low = p.empty_dirty;
        }
        if (p.empty_unneeded != 0) p.empty_unneeded = self.giveBackOldest(p, p.empty_unneeded, need_turn_spans);
    }

    /// Decommit span `index` if it still waits empty: its ring's place is
    /// needed, or the bytes partition's budget sheds it - then marked, with
    /// the time, so a block that wants it again before an idle turn could have
    /// aged it out shows the partition thrashes (D1b, `reuseReleased`).
    fn decommitEmpty(self: *Engine, p: *Partition, index: u32) void {
        const e = self.entry(index);
        if (e.state != .active or e.used != 0) return;
        self.releaseSpan(p, &self.buckets(p.id)[e.bucket], index, false);
        if (e.state == .decommitted and !waitsByNeed(p)) {
            e.flags |= SpanEntry.flag_shed;
            e.empty_since = self.now_ms.load(.monotonic);
        }
    }

    /// Decommit what waits, the oldest first, until it is at most `target`:
    /// the ring's spans from its oldest entry on, then (the bytes partition)
    /// its free committed runs and its freed huge regions, oldest first.
    fn shrinkEmpty(self: *Engine, p: *Partition, target: usize) void {
        if (self.emptyRing(p)) |ring| {
            var at: usize = p.empty_ring_next;
            var seen: usize = 0;
            while (emptyWaiting(p) > target and p.empty_dirty > 0 and seen < empty_ring_len) : (seen += 1) {
                const index = ring[at];
                if (index != no_span) self.decommitEmpty(p, index);
                at = (at + 1) % empty_ring_len;
            }
        }
        if (p.id == .bytes) {
            if (emptyWaiting(p) > target and p.bytes_free_committed_bytes > 0) {
                self.evictBytesFreeRuns(p, p.bytes_free_committed_bytes -| (emptyWaiting(p) - target));
            }
            if (emptyWaiting(p) > target and p.huge_pending_bytes > 0) self.discardPendingHuge(p, target);
        }
    }

    /// `run` spans from `first` were given back. Where the system's page is
    /// larger than a span only the whole pages among them went
    /// (BrowserHeap.decommit): the pages at their two ends go now, each if no
    /// other span in it is in use.
    inline fn giveBackSharedPages(self: *Engine, p: *const Partition, first: usize, run: usize) void {
        if (self.page > span_bytes) self.giveBackEndPages(p, first, run);
    }

    noinline fn giveBackEndPages(self: *Engine, p: *const Partition, first: usize, run: usize) void {
        const in_page = self.page / span_bytes;
        const first_page = first / in_page;
        const last_page = (first + run - 1) / in_page;
        self.giveBackSharedPage(p, first_page * in_page, in_page);
        if (last_page != first_page) self.giveBackSharedPage(p, last_page * in_page, in_page);
    }

    fn giveBackSharedPage(self: *Engine, p: *const Partition, at: usize, in_page: usize) void {
        for (at..at + in_page) |index| {
            // Past the frontier no span has an entry.
            if (index * span_bytes >= p.frontier) break;
            const e = self.entry(index);
            switch (e.state) {
                .unopened, .decommitted => {},
                // Its run's first span says.
                .run_tail => if (self.entry(e.chunk).state != .decommitted) return,
                else => return,
            }
        }
        // What could not be given back waits for the next time.
        self.heap.decommit(at * span_bytes, in_page * span_bytes) catch {};
    }

    /// Give an empty span's pages back: decommit it, or (the bug-finding
    /// run) retire it - discard, then make it inaccessible.
    fn releaseSpan(self: *Engine, p: *Partition, b: *Bucket, index: u32, retire: bool) void {
        const e = self.entry(index);
        invariant.assert(e.used == 0 and e.state == .active, @src());
        const bytes = @as(usize, e.run) * span_bytes;
        if (retire) {
            self.heap.retire(index * span_bytes, bytes) catch return;
        } else {
            self.heap.decommit(index * span_bytes, bytes) catch return;
        }
        self.leftEmpty(p, e);
        e.state = if (retire) .retired else .decommitted;
        self.setTier(p, b, e, .room, false);
        self.setTier(p, b, e, .empty, false);
        self.setTier(p, b, e, .released, true);
        if (b.current == index) b.current = no_span;
        if (!retire) self.giveBackSharedPages(p, index, e.run);
        p.stats.spans_active -= 1;
        p.stats.spans_empty -= 1;
        p.stats.committed_span_bytes -= bytes;
        if (retire) {
            p.stats.spans_retired += 1;
            _ = self.retired.fetchAdd(1, .monotonic);
        } else p.stats.spans_decommitted += 1;
    }

    // ------------------------------------------------------------------
    // The quarantine (window agent's thread)
    // ------------------------------------------------------------------

    /// The window agent's event loop begins a turn on this thread: frees on
    /// it are held until `endTask`.
    pub fn beginTask(self: *Engine) void {
        if (self.config.quarantine_cap == 0) return;
        if (self.quarantine.held_bytes == 0) self.quarantine.empty(self.config.quarantine_cap);
        self.quarantine.holder.store(platform.currentThreadToken(), .monotonic);
    }

    /// A task (or a teardown slice) ended: everything held is free again
    /// (design 3.5: "when stack memory is likely empty"). M8-1: cache-owned
    /// general `.objects` entries transition `.quarantined -> .cached` via a
    /// single `ldset` directly into `window_cache` without taking `objects.mutex`
    /// unless a span-owned `.objects` entry is present or a stack spills.
    pub fn purge(self: *Engine) void {
        const q = &self.quarantine;
        if (q.held_bytes == 0) return;
        var objects_locked = false;
        defer if (objects_locked) std.Io.Threaded.mutexUnlock(&self.objects.mutex);
        var span = self.spansTop();
        for (0..q.spans) |_| {
            span -= 1;
            const index: usize = span[0];
            if (!objects_locked and self.partitionOfOffset(index * span_bytes).? == .objects) {
                std.Io.Threaded.mutexLockUncancelable(&self.objects.mutex);
                objects_locked = true;
            }
            _ = self.releaseHeldSpan(index);
        }
        const entries = self.quarantineEntries();
        for (entries[0..q.count]) |entry_word| {
            const raw: usize = @intCast(entry_word);
            const tag = raw & quarantine_tag_mask;
            if (tag != 0) {
                _ = self.recycleCachedQuarantined(raw, objects_locked);
                continue;
            }
            const offset = raw - self.heap.window_base;
            if (self.partitionOfOffset(offset) == .objects and !objects_locked) {
                std.Io.Threaded.mutexLockUncancelable(&self.objects.mutex);
                objects_locked = true;
            }
            _ = self.releaseHeld(raw);
        }
        q.empty(self.config.quarantine_cap);
    }

    /// The turn ended: purge, hold nothing until the next, and give back the
    /// emptied spans nothing needed for a while.
    pub fn endTask(self: *Engine) void {
        self.purge();
        self.quarantine.holder.store(0, .monotonic);
        self.giveBackUnneeded();
    }

    /// The state of the span `ptr` is in (a test's question).
    pub fn spanStateOf(self: *Engine, ptr: *const anyopaque) ?SpanState {
        const offset = self.offsetOf(@intFromPtr(ptr)) orelse return null;
        const pid = self.partitionOfOffset(offset) orelse return null;
        if (offset >= self.partition(pid).frontier) return null;
        return self.entry(offset / span_bytes).state;
    }

    /// The dirty bytes `pid`'s emptied spans may hold while they wait for an
    /// idle turn (a test's question; lane hardfix3 D1).
    pub fn emptySpanBudget(self: *Engine, pid: PartitionId) usize {
        return self.emptyBudget(self.partition(pid));
    }

    /// The bytes `pid`'s budget has grown by while it thrashes (a test's
    /// question; lane hardfix3 D1b).
    pub fn emptySpanBoost(self: *Engine, pid: PartitionId) usize {
        return self.partition(pid).empty_boost;
    }

    /// The dirty bytes of `pid`'s emptied spans and freed runs that wait for
    /// an idle turn now (a test's question; lane hardfix3 D1, D2).
    pub fn emptySpanDirtyBytes(self: *Engine, pid: PartitionId) usize {
        return emptyWaiting(self.partition(pid));
    }

    /// Whether the quarantine holds `ptr` now (a test's question).
    pub fn isQuarantined(self: *Engine, ptr: *const anyopaque) bool {
        const offset = self.offsetOf(@intFromPtr(ptr)) orelse return false;
        const pid = self.partitionOfOffset(offset) orelse return false;
        if (offset >= self.partition(pid).frontier) return false;
        const index = offset / span_bytes;
        const e = self.entry(index);
        if (e.state != .active or e.bucket >= self.buckets(pid).len) return false;
        const b = &self.buckets(pid)[e.bucket];
        if (b.block_bytes == 0) return false;
        const slot = slotNamed(pid, b, offset - index * span_bytes) orelse return false;
        const state = slotGet(self.slotMap(index), slot);
        return state == .quarantined or (state == SlotState.held_young and self.fourthStateIs(index) == .held_young);
    }

    /// Whether the span `ptr` is in was made inaccessible when it emptied (`Config.retire_freed_spans`):
    /// what a reader of a stale Instance's stamp asks a bug-finding heap first.
    pub fn isRetired(self: *Engine, ptr: *const anyopaque) bool {
        if (self.retired.load(.monotonic) == 0) return false;
        const offset = self.offsetOf(@intFromPtr(ptr)) orelse return false;
        // A node's: only the window agent's thread, which retires them, has one.
        if (self.partitionOfOffset(offset) != .node) return false;
        return self.entry(offset / span_bytes).state == .retired;
    }

    /// Whether the quarantine holds the State block, the Instance slot or the
    /// satellite `ptr` since before its last pass (a test's question).
    pub fn isHeldOld(self: *Engine, ptr: *const anyopaque) bool {
        if (!self.isQuarantined(ptr)) return false;
        const offset = self.offsetOf(@intFromPtr(ptr)).?;
        const index = offset / span_bytes;
        const pid = self.partitionOfOffset(offset).?;
        const slot = slotNamed(pid, &self.buckets(pid)[self.entry(index).bucket], offset % span_bytes).?;
        return self.fourthStateIs(index) == .held_young and slotGet(self.slotMap(index), slot) == .quarantined;
    }

    inline fn quarantineEntries(self: *Engine) [*]u64 {
        if (self.quarantine.using_external) return @ptrFromInt(self.heap.at(layout.quarantine.offset));
        return &self.quarantine.inline_entries;
    }

    /// The end of the list of spans, which grows down from it: entry `i` is
    /// `i + 1` before it.
    inline fn spansTop(self: *Engine) [*]u32 {
        if (self.quarantine.committed_spans != 0) return @ptrFromInt(self.heap.at(layout.quarantine.end()));
        return @as([*]u32, &self.quarantine.inline_spans) + quarantine_inline_spans;
    }

    /// Hold a freed block that is not held in its span (`freeHeld`): a general
    /// block of the window agent's cache, tagged with its class, or a large
    /// one. A block larger than `heldBlockMax` is free at once, as one larger
    /// than the cap is in Chromium's scheduler-loop quarantine.
    ///
    /// Past `heldBlockMax`, OLD GENERAL BLOCKS LEAVE HERE, at random, as many
    /// bytes as are theirs of what was freed since the last look (`settle`): one
    /// for one where a task frees nothing else, and on the average of any
    /// steady mix, since their part of what is held is then their part of what
    /// is freed. The cache's stack gets back what the next allocations take.
    /// Left to the passes, a tenth of thousands of small blocks came at once,
    /// the stacks spilled them to their spans under the lock and fetched them
    /// again a refill at a time: 4 to 9 % of the style and event rows that
    /// allocate a few blocks a rule or a listener (lane parse2, GitHub #735).
    /// No free lets more than twice its own bytes go, and what the last block of
    /// them is larger by; the rest waits for the next one, or for the pass.
    ///
    /// A LARGE BLOCK leaves so too, for a small one that is freed. Its room is
    /// not the later frees' to fill before a pass comes: they would be most of
    /// what is held, and too little of it old (`pass`, NEVER PAST THE CAP).
    fn hold(self: *Engine, entry_raw: usize, bytes: usize, objects_locked: bool) void {
        const q = &self.quarantine;
        const most = heldBlockMax(self.config.quarantine_cap);
        if (bytes > most or !self.addEntry(entry_raw)) {
            _ = self.releaseHeldLocked(entry_raw, objects_locked);
            return;
        }
        const before = q.held_bytes;
        q.held_bytes += bytes;
        q.block_bytes += bytes;
        q.total_held += 1;
        if (q.held_bytes >= q.next_mark) {
            @branchHint(.unlikely);
            if (self.markBlocks(bytes)) return self.pass(bytes, &.{}, objects_locked);
        }
        if (q.held_bytes > most or q.owed > 0) {
            self.settle(most);
            var due = @min(q.owed, @as(isize, @intCast(2 * bytes)));
            while (due > 0 and q.old_blocks != 0) due -= @intCast(self.letBlockGo(objects_locked));
            q.settled = q.held_bytes;
            // What went past what was owed is room for both kinds now.
            if (q.held_bytes <= most) q.owed = @max(q.owed, 0);
            if (q.held_bytes < before) q.next_pass -= before - q.held_bytes;
        }
        if (q.held_bytes > q.next_pass) self.pass(bytes, &.{}, objects_locked);
    }

    /// The general blocks' part of what was freed since the last time, past
    /// `most` held, is owed.
    inline fn settle(self: *Engine, most: usize) void {
        const q = &self.quarantine;
        const from = @max(q.settled, most);
        if (q.held_bytes > from) q.owed += @intCast((q.held_bytes - from) * q.share >> 8);
    }

    /// An eighth of the cap was freed since the last mark, the last of it a
    /// general block of `bytes` that is the list's last: what was held at that
    /// mark is old, and what came since waits for the next. A block that is an
    /// interval by itself makes every other old, and a pass must come now: true.
    fn markBlocks(self: *Engine, bytes: usize) bool {
        const q = &self.quarantine;
        const interval = markInterval(self.config.quarantine_cap);
        q.old_blocks = if (bytes >= interval) q.count - 1 else q.waiting;
        q.waiting = q.count;
        q.next_mark = q.held_bytes + interval;
        q.share = (q.block_bytes << 8) / q.held_bytes;
        return bytes >= interval;
    }

    /// One old general or large block, any of them as likely, is free again.
    /// Its place in the list goes to the last old one, that one's to the last
    /// that waits, and that one's to the last. Returns its bytes.
    fn letBlockGo(self: *Engine, objects_locked: bool) usize {
        const q = &self.quarantine;
        const entries = self.quarantineEntries();
        // Below `old_blocks` by a multiply and a shift of 32 random bits
        // (Lemire, "Fast Random Integer Generation in an Interval", ACM TOMACS
        // 29(1), 2019), without its rejection: the odds of two blocks differ
        // by less than a part in 2^13.
        const at: usize = @intCast((self.prng.next() >> 32) * q.old_blocks >> 32);
        const raw: usize = @intCast(entries[at]);
        q.old_blocks -= 1;
        q.waiting -= 1;
        q.count -= 1;
        entries[at] = entries[q.old_blocks];
        entries[q.old_blocks] = entries[q.waiting];
        entries[q.waiting] = entries[q.count];
        const bytes = self.releaseHeldLocked(raw, objects_locked);
        q.held_bytes -= bytes;
        q.block_bytes -= bytes;
        q.next_mark -= bytes;
        q.owed -= @intCast(bytes);
        q.total_evicted += 1;
        return bytes;
    }

    /// Add a block to the list; false when there is no room for one.
    fn addEntry(self: *Engine, raw: u64) bool {
        const q = &self.quarantine;
        const capacity: usize = if (q.using_external) q.committed else quarantine_inline_cap;
        if (q.count == capacity) {
            @branchHint(.cold);
            if (!self.growEntries()) return false;
        }
        self.quarantineEntries()[q.count] = raw;
        q.count += 1;
        return true;
    }

    /// Spill the blocks' list from its inline buffer to `layout.quarantine`
    /// (M8-4c), or double what is committed there; false with no room left.
    fn growEntries(self: *Engine) bool {
        const q = &self.quarantine;
        const base: usize = @intCast(layout.quarantine.offset);
        const have = if (q.using_external) q.committed * @sizeOf(u64) else 0;
        const room = @as(usize, @intCast(layout.quarantine.bytes)) - q.committed_spans * @sizeOf(u32);
        const min_want = @max(self.page, quarantine_inline_cap * 2 * @sizeOf(u64));
        const want = @min(room, std.mem.alignForward(usize, @max(have * 2, min_want), self.page));
        if (want <= have) return false;
        self.heap.commit(base + have, want - have) catch return false;
        if (!q.using_external) {
            const ext: [*]u64 = @ptrFromInt(self.heap.at(layout.quarantine.offset));
            @memcpy(ext[0..q.count], q.inline_entries[0..q.count]);
            q.using_external = true;
        }
        q.committed = want / @sizeOf(u64);
        return true;
    }

    /// The same for the list of spans, at the end of `layout.quarantine`. Both
    /// have room in it up to the cap: a block takes 16 bytes of the cap at the
    /// least and 8 of the list, and a span has one of them and takes 4.
    fn growSpans(self: *Engine) bool {
        @branchHint(.cold);
        const q = &self.quarantine;
        const end: usize = @intCast(layout.quarantine.end());
        const have = q.committed_spans * @sizeOf(u32);
        const blocks = if (q.using_external) q.committed * @sizeOf(u64) else 0;
        const room = @as(usize, @intCast(layout.quarantine.bytes)) - blocks;
        const want = @min(room, std.mem.alignForward(usize, @max(have * 2, quarantine_inline_spans * 2 * @sizeOf(u32)), self.page));
        if (want <= have) return false;
        self.heap.commit(end - want, want - have) catch return false;
        if (have == 0) {
            const from = self.spansTop() - q.spans;
            q.committed_spans = want / @sizeOf(u32);
            @memcpy((self.spansTop() - q.spans)[0..q.spans], from[0..q.spans]);
        } else q.committed_spans = want / @sizeOf(u32);
        return true;
    }

    /// The bytes freed between two passes: a quarter of the cap.
    ///
    /// It was an eighth until GitHub #774's batch. Then a pass let 3 of 16 old
    /// blocks go, and the words of slots it thinned had 4 free places of 32: a
    /// bucket's claim of one (`Claim`) was used up after 4 blocks, and three
    /// allocations in four of an insertAdjacentHTML looked for the next word. At
    /// a quarter 6 of 16 leave, a claim serves about 12 blocks, and there are
    /// half as many passes. A block is held twice as long at the least, and
    /// outlives a cap's worth of later frees as often (`pass`, HOW MANY).
    inline fn passInterval(cap: usize) usize {
        return cap / 4;
    }

    /// The bytes freed between two marks of the general blocks (`markBlocks`):
    /// an eighth of the cap.
    inline fn markInterval(cap: usize) usize {
        return cap / 8;
    }

    /// The largest block held, and the most held when a pass ends: three
    /// quarters of the cap, so that the next interval fits under it.
    inline fn heldBlockMax(cap: usize) usize {
        return cap - passInterval(cap);
    }

    /// The held bytes past which a task's first pass comes: it lets nothing
    /// go, but gives the second one - the first past three quarters of the cap -
    /// its old blocks. A task that frees less than this makes no pass.
    inline fn firstPass(cap: usize) usize {
        return cap - 2 * passInterval(cap);
    }

    /// A free took what is held past `next_pass`: old blocks leave at random
    /// until it is within three quarters of the cap again, and what is held
    /// then is old for the next pass. `just_bytes` is what that free freed, and
    /// `just` its blocks' places, or none for a general block, the list's last.
    ///
    /// WHO MAY LEAVE ([ruling parse2-31]): only an OLD block, one held at the
    /// last pass, or one freed before a block that is an interval by itself.
    /// (A general block: at the last but one `markBlocks`, an eighth of the cap
    /// apart.) So every block stays held until a quarter of the cap has been
    /// freed after it, a general one until an eighth has, or its task ends. A
    /// page that frees a block and allocates at once to get it back never does,
    /// wherever in the interval it frees it.
    ///
    /// WHICH LEAVES: each old block on its own draw, at odds that are enough:
    /// as many sixteenths as take a little more than what must go (`thinOld`),
    /// 6 of 16 in a task that frees small blocks. So each is as likely to leave as any other, and that its
    /// neighbour left says nothing about it ([ruling parse2-28]).
    ///
    /// The spans' blocks do so here, and the general ones where one is freed
    /// (`hold`), but for what they still owe.
    ///
    /// NEVER PAST THE CAP. With C the cap, I = C/4 the passes' interval and
    /// M = C/8 the marks' (`markBlocks`): a pass ends with at most C - I held,
    /// and the free that takes it more than I further makes the next pass before
    /// it returns, so every free leaves at most C. A pass always gets there,
    /// because what is not old is little. After a block of M bytes or more that
    /// is this block alone, and none larger than C - I is held. Else it is under
    /// 6M, which is C - I:
    ///
    /// - the block just freed: under M;
    /// - the spans' blocks freed since the last pass: under I = 2M. What the
    ///   general blocks do in between only makes the pass come sooner: one that
    ///   comes adds to what is held, and where more leaves than came the next
    ///   pass moves down with what is held (`hold`);
    /// - the general blocks freed since the last mark: under M;
    /// - those of the interval before it: under 2M.
    ///
    /// HOW MANY: to free I of at most C - I old bytes, 1 in 3 leaves at the
    /// least, and 6 of 16 as the draws are made: a block outlives a cap's worth
    /// of later frees - the interval it is held in and three passes - with
    /// probability (10/16)^3, about 1/4, as it did with twice the passes and 3 of
    /// 16. One random block a free, as Chromium's scheduler-loop quarantine does
    /// it (scheduler_loop_quarantine.cc, SchedulerLoopQuarantineBranch::
    /// QuarantineWithSize and PurgeInternal, Chromium 461c62b66d7c) and this
    /// heap did, gives 1/e - but lets the block just freed go at once now and
    /// then. Scudo empties its quarantine a batch at a time, to 90% of its
    /// size (scudo/standalone/quarantine.h, GlobalQuarantine::init's MinSize
    /// and recycle, LLVM 40984676bec4), oldest batches first.
    ///
    /// WHY NOT ONE BLOCK A FREE. The general blocks do leave so. A span's did
    /// until lane parse2, with the same randomness and no minimum. With an entry a block it read a cold
    /// span and a cold word of its slot map at every free past the cap. With
    /// an entry for a word of blocks it was not uniform either: the draw picked
    /// an entry and then a slot of it, a word with few blocks left mostly
    /// showed an empty slot, and after three of those the last entry drawn gave
    /// a block whatever it had left, so the blocks of nearly empty words - the
    /// old ones - were let go too soon (A9 of hard1_state_heap_test.zig and G2
    /// of parse2_held_spans_test.zig were red on it, and are the pass's tests).
    /// A pass reads each word once for all its slots.
    ///
    /// WHAT IS OLD is in the slot maps too (`SlotState.held_young`): the pass's
    /// end takes one bit away from every young slot, a word of 32 at a time.
    /// The first version kept the old slots of each span apart, in the
    /// quarantine's own pages, and drew 1 in 8 until it was enough - mostly
    /// twice. This one needs no memory of its own, and one round (GitHub #735).
    fn pass(self: *Engine, just_bytes: usize, just: []const HeldSlot, objects_locked: bool) void {
        const q = &self.quarantine;
        const cap = self.config.quarantine_cap;
        const interval = markInterval(cap);
        const most = heldBlockMax(cap);
        if (!objects_locked) std.Io.Threaded.mutexLockUncancelable(&self.objects.mutex);
        defer if (!objects_locked) std.Io.Threaded.mutexUnlock(&self.objects.mutex);
        if (q.held_bytes >= q.next_mark) {
            // The spans' frees made an interval (`hold` has looked for its own).
            q.old_blocks = if (just_bytes >= interval) q.count else q.waiting;
            q.waiting = q.count;
            q.next_mark = q.held_bytes + interval;
        }
        if (just_bytes >= interval) {
            self.markOld();
            for (just) |at| {
                const word = &self.slotMap(at.span)[at.slot / 32];
                @atomicStore(u64, word, @atomicLoad(u64, word, .monotonic) | @as(u64, 1) << @intCast(at.slot % 32 * 2), .monotonic);
            }
            if (just.len != 0) q.old_span_bytes -= just_bytes;
        }
        if (q.held_bytes > most) {
            self.settle(most);
            while (q.owed > 0 and q.old_blocks != 0) _ = self.letBlockGo(true);
            while (q.held_bytes > most) {
                if (q.old_span_bytes != 0) self.thinOld() else _ = self.letBlockGo(true);
            }
            // The rounds took more than was too much: the general blocks' part
            // of that goes with their next frees.
            q.owed = @intCast((most - q.held_bytes) * q.share >> 8);
        }
        self.markOld();
        q.settled = q.held_bytes;
        q.next_pass = q.held_bytes + passInterval(cap);
        q.share = (q.block_bytes << 8) / q.held_bytes;
    }

    const HeldSlot = struct { span: u32, slot: usize };

    /// What the spans hold now is old from here on.
    fn markOld(self: *Engine) void {
        const q = &self.quarantine;
        const entries: [*]SpanEntry = @ptrCast(self.entry(0));
        const maps: [*][map_words]u64 = @ptrCast(self.slotMap(0));
        var span = self.spansTop();
        for (0..q.spans) |_| {
            span -= 1;
            const index = span[0];
            for (maps[index][0..issuedWords(&entries[index])]) |*word| {
                const slots = @atomicLoad(u64, word, .monotonic);
                // 11 is 10 from here on; 01 stays.
                const young = slots & slots >> 1 & pair_low;
                if (young != 0) @atomicStore(u64, word, slots ^ young, .monotonic);
            }
        }
        q.old_spans = q.spans;
        q.old_span_bytes = q.held_bytes - q.block_bytes;
    }

    /// Each old block of a span leaves at odds that take what is held to three
    /// quarters of the cap: 1 in 8 at the least, or as many sixteenths of the old
    /// bytes as are too many by now and a sixteenth of that more, so that one
    /// round is mostly enough (a round takes about 1,800 blocks of a page's nodes,
    /// and their number's standard deviation is 2% of it).
    fn thinOld(self: *Engine) void {
        const q = &self.quarantine;
        const over = q.held_bytes - heldBlockMax(self.config.quarantine_cap);
        const wanted = over + over / 16;
        const sixteenths: u5 = @intCast(@min(16, (wanted * 16 + q.old_span_bytes - 1) / q.old_span_bytes));
        // Those of a task that frees small blocks have their draws' steps known
        // where they are made: 6 when every block held is a span's, fewer where
        // general blocks left between two passes.
        switch (sixteenths) {
            0...2 => self.thin(2, 2),
            3 => self.thin(3, 3),
            4...6 => self.thin(6, 6),
            else => self.thin(null, sixteenths),
        }
    }

    /// Each old block of a span leaves with probability `sixteenths` / 16. The
    /// list keeps its order, the order the spans came: the task-end purge then
    /// releases them mostly in address order, and the old entries stay ahead of
    /// the young. The objects lock held.
    noinline fn thin(self: *Engine, comptime known: ?u5, given: u5) void {
        const sixteenths = known orelse given;
        const q = &self.quarantine;
        const table: [*]SpanEntry = @ptrCast(self.entry(0));
        const maps: [*][map_words]u64 = @ptrCast(self.slotMap(0));
        // Nothing a release calls draws from the heap's generator.
        var draws: PassDraws = .{ .prng = self.prng };
        defer self.prng = draws.prng;
        const top = self.spansTop();
        var span = top;
        var kept = top;
        var freed: usize = 0;
        var evicted: usize = 0;
        for (0..q.old_spans) |_| {
            span -= 1;
            const index = span[0];
            const e = &table[index];
            const before = e.quarantined;
            freed += self.thinSpan(index, &maps[index], issuedWords(e), &draws, sixteenths);
            evicted += before - e.quarantined;
            if (e.quarantined == 0) continue;
            kept -= 1;
            kept[0] = index;
        }
        const old_spans = top - kept;
        if (old_spans != q.old_spans) {
            for (q.old_spans..q.spans) |_| {
                span -= 1;
                kept -= 1;
                kept[0] = span[0];
            }
            q.spans = top - kept;
            q.old_spans = old_spans;
        }
        q.old_span_bytes -= freed;
        q.held_bytes -= freed;
        q.next_mark -= freed;
        q.total_evicted += evicted;
        q.total_rounds += 1;
    }

    /// Each old slot of the span is free again with that probability. Returns
    /// their bytes.
    inline fn thinSpan(self: *Engine, index: usize, map: *[map_words]u64, issued: usize, draws: *PassDraws, sixteenths: u5) usize {
        comptime std.debug.assert(map_words % 2 == 0);
        var n: u16 = 0;
        var lowest_slot: usize = 0;
        var w: usize = 0;
        while (w < issued) : (w += 2) {
            // No other thread writes a word of these spans (`Allocated.hold`).
            const words = map[w..][0..2];
            const slots: [2]u64 = .{ @atomicLoad(u64, &words[0], .monotonic), @atomicLoad(u64, &words[1], .monotonic) };
            const old = oldPairs(slots[0]) | oldPairs(slots[1]) >> 1;
            if (old == 0) continue;
            const leaving = old & draws.oneIn(sixteenths);
            if (leaving == 0) continue;
            const pairs: [2]u64 = .{ leaving & pair_high, leaving << 1 & pair_high };
            // Both, whether or not one has a slot leaving.
            @atomicStore(u64, &words[0], slots[0] ^ pairs[0], .monotonic);
            @atomicStore(u64, &words[1], slots[1] ^ pairs[1], .monotonic);
            if (n == 0) lowest_slot = w * 32 + (if (pairs[0] != 0) @ctz(pairs[0]) else 64 + @as(usize, @ctz(pairs[1]))) / 2;
            n += @popCount(leaving);
        }
        return self.heldFreed(index, lowest_slot, n);
    }

    /// Recycle a cache-owned quarantined `.objects` block directly back into
    /// `window_cache.slots[0][class]` with a single lock-free `ldset`
    /// (`.quarantined -> .cached`), spilling in batches of 4 only when full (M8-1).
    inline fn recycleCachedQuarantined(self: *Engine, raw: usize, objects_locked: bool) usize {
        const class = (raw & quarantine_tag_mask) - 1;
        const address = raw & ~quarantine_tag_mask;
        const cache = self.quarantine.window_cache.load(.monotonic).?;
        const offset = address - cache.window_base;
        const index = offset / span_bytes;
        const div = general_slot_div[class];
        const within = offset & (span_bytes - 1);
        const slot = ((within >> 4) * div.magic) >> 20;
        const map: *[map_words]u64 = @ptrFromInt(cache.bitmaps_base + index * (map_words * 8));
        if (builtin.mode == .debug) invariant.assert(self.fourthStateIs(index) == .cached, @src());
        slotReleaseQuarantinedToCached(map, slot);
        var count = cache.counts[0][class];
        if (count == cache_limit[class]) {
            @branchHint(.cold);
            self.spillCacheLocked(cache, .objects, generalBucket(.objects, class, 0), class, objects_locked);
            count = cache.counts[0][class];
        }
        cache.slots[0][class][count] = @intCast(offset / 16);
        cache.setCount(0, class, @as(usize, count) + 1);
        return div.block_bytes;
    }

    /// `releaseHeld`, taking the objects lock for an objects block unless
    /// the caller holds it (or recycling lock-free for a cache-owned general
    /// objects entry: M8-1). Returns the block's bytes.
    fn releaseHeldLocked(self: *Engine, entry_raw: usize, objects_locked: bool) usize {
        if ((entry_raw & quarantine_tag_mask) != 0) {
            return self.recycleCachedQuarantined(entry_raw, objects_locked);
        }
        const offset = entry_raw - self.heap.window_base;
        if (self.partitionOfOffset(offset) == .objects and !objects_locked) {
            std.Io.Threaded.mutexLockUncancelable(&self.objects.mutex);
            defer std.Io.Threaded.mutexUnlock(&self.objects.mutex);
            return self.releaseHeld(entry_raw);
        }
        return self.releaseHeld(entry_raw);
    }

    /// A held block leaves the quarantine (the objects lock held, or the
    /// block is the node partition's). Returns its bytes: the caller keeps
    /// the quarantine's count.
    fn releaseHeld(self: *Engine, address: usize) usize {
        const offset = address - self.heap.window_base;
        const pid = self.partitionOfOffset(offset).?;
        const p = self.partition(pid);
        const index = offset / span_bytes;
        const e = self.entry(index);
        const b = &self.buckets(pid)[e.bucket];
        const within = offset & (span_bytes - 1);
        const slot = if (b.general and b.kind == .class) blk: {
            const class: usize = if (pid == .bytes) e.bucket else e.bucket - general_objects_base;
            break :blk ((within >> 4) * general_slot_div[class].magic) >> 20;
        } else within / b.placeBytes();
        invariant.assert(slotGet(self.slotMap(index), slot) == .quarantined, @src());
        e.quarantined -= 1;
        self.releaseSlot(p, b, index, slot, self.now_ms.load(.monotonic));
        return b.block_bytes;
    }

    // ------------------------------------------------------------------
    // Idle: decommit, pressure
    // ------------------------------------------------------------------

    /// The window agent's loop's clock reading, ms: what span ages are
    /// measured in.
    pub fn setNow(self: *Engine, now_ms: u32) void {
        self.now_ms.store(now_ms, .monotonic);
    }

    pub const DecommitResult = struct {
        /// Spans decommitted now.
        decommitted: usize = 0,
        /// Empty spans not old enough yet: ask again then.
        next_due_ms: ?u32 = null,
        /// Spans left for a later call: the budget ran out.
        more: bool = false,
    };

    /// Decommit up to `budget` empty spans emptied at least `min_age_ms`
    /// before `now_ms` (design 5.1), lowest first. On the window agent's
    /// thread, from its idle turn; the node partition is skipped off it.
    pub fn decommitAged(self: *Engine, now_ms: u32, min_age_ms: u32, budget: usize) DecommitResult {
        var result: DecommitResult = .{};
        // A span only an agent's cache keeps open would stay committed: this
        // thread's agents give their blocks back first, aged from the idle
        // window already waited (`min_age_ms`) so idle-flushed spans
        // decommit on this pass instead of waiting another cycle (M7-3).
        self.flushCachesOfThisThread(now_ms -% min_age_ms);
        const on_owner = self.node.owner == 0 or self.node.owner == platform.currentThreadToken();
        if (on_owner) {
            self.returnClaimsOf(&self.node);
            self.decommitIn(&self.node, now_ms, min_age_ms, budget, &result);
            self.decommitBitmapPages(&self.node);
            self.returnClaimsOf(&self.satellite);
            self.decommitIn(&self.satellite, now_ms, min_age_ms, budget, &result);
            self.decommitBitmapPages(&self.satellite);
        }
        self.decommitShared(now_ms, min_age_ms, budget, &result);
        return result;
    }

    /// `decommitAged` for the two partitions that threads share, each under its own lock and not both at once.
    fn decommitShared(self: *Engine, now_ms: u32, min_age_ms: u32, budget: usize, result: *DecommitResult) void {
        {
            std.Io.Threaded.mutexLockUncancelable(&self.objects.mutex);
            defer std.Io.Threaded.mutexUnlock(&self.objects.mutex);
            self.returnClaimsOf(&self.objects);
            self.decommitIn(&self.objects, now_ms, min_age_ms, budget, result);
            self.decommitBitmapPages(&self.objects);
        }
        if (self.bytes.lo != self.bytes.hi) {
            std.Io.Threaded.mutexLockUncancelable(&self.bytes.mutex);
            defer std.Io.Threaded.mutexUnlock(&self.bytes.mutex);
            self.decommitIn(&self.bytes, now_ms, min_age_ms, budget, result);
            self.decommitBytesRunsAged(&self.bytes, now_ms, min_age_ms, budget, result);
            self.discardPendingHugeAged(&self.bytes, now_ms, min_age_ms, result);
            self.decommitBitmapPages(&self.bytes);
        }
    }

    /// `decommitAged` of a heap that is no window agent's, a Profile's: any thread may ask, while others take from the heap and give to it. The locks
    /// are let go after every `shared_slice` spans or runs, for a thread that waits to allocate waits for that many system calls at most.
    pub fn decommitSharedAged(self: *Engine, now_ms: u32, min_age_ms: u32) DecommitResult {
        invariant.assert(self.config.general_heap, @src());
        var result: DecommitResult = .{};
        // What the caller's own agent keeps of it for its next allocation (Browser.init `profile_cache`).
        self.flushCachesOfThisThread(now_ms -% min_age_ms);
        self.decommitShared(now_ms, min_age_ms, shared_slice, &result);
        return result;
    }

    /// What this thread's agents keep of such a heap for their next allocations goes back to it, as old as the idle stretch that is behind them.
    pub fn giveBackWhatAgentsKeep(self: *Engine, now_ms: u32, idle_ms: u32) void {
        self.flushCachesOfThisThread(now_ms -% idle_ms);
    }

    /// The most spans or runs that `decommitSharedAged` gives back at a time.
    pub const shared_slice: usize = 8;

    /// Memory pressure on such a heap: all that is free in it now goes back, whenever it was freed. What other threads free meanwhile is not waited for.
    pub fn relieveSharedPressure(self: *Engine) void {
        const now = self.stats();
        // (Each call gives back `shared_slice` at least where it says that there is more.)
        var calls = (now.objects.spans_empty + now.bytes.spans_empty) / shared_slice + 1;
        while (calls != 0) : (calls -= 1) if (!self.decommitSharedAged(self.now_ms.load(.monotonic), 0).more) return;
    }

    fn decommitIn(self: *Engine, p: *Partition, now_ms: u32, min_age_ms: u32, budget: usize, result: *DecommitResult) void {
        if (p.stats.spans_empty == 0) return;
        for (self.writtenBuckets(p.id).buckets) |*b| {
            const age_limit = min_age_ms;
            var id = b.hints[@backingInt(Tier.empty)];
            while (id != no_chunk) : (id = self.chunk(p, id).next) {
                const c = self.chunk(p, id);
                var mask = c.masks[@backingInt(Tier.empty)];
                while (mask != 0) : (mask &= mask - 1) {
                    const index = c.spans[@ctz(mask)];
                    const e = self.entry(index);
                    const age = now_ms -% e.empty_since;
                    if (age < age_limit) {
                        const due = e.empty_since +% age_limit;
                        result.next_due_ms = if (result.next_due_ms) |d| @min(d, due) else due;
                        continue;
                    }
                    if (result.decommitted >= budget) {
                        result.more = true;
                        return;
                    }
                    self.releaseSpan(p, b, index, false);
                    result.decommitted += 1;
                    // An idle turn reclaims: the partition's thrash is over
                    // (D1b), its budget the base again.
                    p.empty_boost = 0;
                }
            }
        }
    }

    /// Idle reclaim of `layout.bitmaps` OS pages (M8-2): a 16 KiB bitmap page
    /// on macOS covers 64 spans (4 KiB = 16 spans on Linux). After bursty
    /// workloads (e.g. `streams.html` 10,407 decommitted spans = 3.4 MiB of
    /// zeroed bitmaps), decommit any bitmap page whose spans are ALL inactive
    /// so physical footprint drops immediately; `ensureBitmapCommitted`
    /// recommits on reuse. Caller holds `p.mutex` (or window thread for `node`).
    fn decommitBitmapPages(self: *Engine, p: *Partition) void {
        if (p.lo == p.hi) return;
        const bitmaps_off: usize = @intCast(layout.bitmaps.offset);
        const table_off: usize = @intCast(layout.span_table.offset);
        const map_lo = std.mem.alignBackward(usize, bitmaps_off + (p.lo / span_bytes) * (map_words * 8), self.page);
        if (p.map_hi <= map_lo) return;
        const spans_per_page = self.page / (map_words * 8);
        const max_table_span = if (p.table_hi > table_off) (p.table_hi - table_off) / @sizeOf(SpanEntry) else 0;
        var page_off = map_lo;
        while (page_off < p.map_hi) : (page_off += self.page) {
            const first_span = (page_off - bitmaps_off) / (map_words * 8);
            if (first_span >= max_table_span) break;
            const head = self.entry(first_span);
            if (head.flags & SpanEntry.flag_map_decommitted != 0) continue;
            const end_span = @min(first_span + spans_per_page, max_table_span);
            var any_active = false;
            var sp = first_span;
            while (sp < end_span) : (sp += 1) {
                const e = self.entry(sp);
                // `bytes_large_bucket` (19) is a coalescing-run sentinel ONLY
                // inside `.bytes`; in `.objects` and `.node` bucket 19 is a
                // regular active 320 B State bucket (e.g. HTMLFormElement).
                if (e.state == .active and e.bucket != huge_bucket and !(p.id == .bytes and e.bucket == bytes_large_bucket)) {
                    any_active = true;
                    break;
                }
            }
            if (!any_active) {
                self.heap.decommit(page_off, self.page) catch continue;
                head.flags |= SpanEntry.flag_map_decommitted;
                p.stats.bitmap_pages_decommitted += 1;
            }
        }
    }

    /// Memory pressure (design 5.4): purge the quarantine and decommit every
    /// empty span. From the window agent's thread - for a critical event,
    /// in the task after the one that collected, so the spans that
    /// collection emptied are among them (src/browser/platform_events.zig).
    pub fn relievePressure(self: *Engine) usize {
        self.purge();
        var total: usize = 0;
        while (true) {
            const r = self.decommitAged(self.now_ms.load(.monotonic), 0, std.math.maxInt(usize));
            total += r.decommitted;
            if (!r.more) return total;
        }
    }

    fn raisePressure(self: *Engine, p: *Partition) void {
        p.stats.pressure_raised = true;
        if (self.pressure_hook) |hook| hook.call(hook.context, p.id);
    }

    /// A test's cap on a partition's address space (A12: pressure at 90% of
    /// a small cage without filling 4 GiB).
    pub fn limitForTest(self: *Engine, pid: PartitionId, bytes: usize) void {
        const p = self.partition(pid);
        p.limit = @min(p.hi, p.lo + bytes);
    }

    // ------------------------------------------------------------------
    // Reading the heap
    // ------------------------------------------------------------------

    /// The heap's figures. The live and total counts are summed from the
    /// buckets and the quarantined ones counted from the quarantine, here:
    /// an allocation and a free touch only their bucket's line.
    pub fn stats(self: *Engine) Stats {
        // The objects lock, then the bytes lock: the one order both are
        // ever taken together in.
        std.Io.Threaded.mutexLockUncancelable(&self.objects.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.objects.mutex);
        std.Io.Threaded.mutexLockUncancelable(&self.bytes.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.bytes.mutex);
        var s: Stats = .{
            .node = self.node.stats,
            .satellite = self.satellite.stats,
            .objects = self.objects.stats,
            .bytes = self.bytes.stats,
            .quarantine_blocks = 0,
            .quarantine_bytes = self.quarantine.held_bytes,
            .quarantine_external_bytes = self.quarantine.committed_spans * @sizeOf(u32) +
                if (self.quarantine.using_external) self.quarantine.committed * @sizeOf(u64) else 0,
            .quarantine_total_held = self.quarantine.total_held,
            .quarantine_total_evicted = self.quarantine.total_evicted,
        };
        // The written buckets only (`writtenBuckets`).
        self.sumBuckets(&self.node, &s.node, self.writtenBuckets(.node).buckets);
        self.sumBuckets(&self.satellite, &s.satellite, self.writtenBuckets(.satellite).buckets);
        self.sumBuckets(&self.objects, &s.objects, if (self.realms.load(.acquire)) self.objects_buckets[0..general_objects_base] else &.{});
        self.sumBuckets(&self.objects, &s.general_objects, self.objects_buckets[general_objects_base..]);
        self.sumBuckets(&self.bytes, &s.bytes, &self.bytes_buckets);
        // `bytes` coalescing large runs (M8-3) track their live bytes on the partition.
        s.bytes.live_bytes += self.bytes.bytes_large_live_bytes;
        // Huge blocks are counted in their partition's live figures.
        s.satellite.live_blocks += s.satellite.huge_blocks;
        s.satellite.live_bytes += s.satellite.huge_bytes;
        s.general_objects.live_blocks += s.objects.huge_blocks;
        s.general_objects.live_bytes += s.objects.huge_bytes;
        s.bytes.live_blocks += s.bytes.huge_blocks;
        s.bytes.live_bytes += s.bytes.huge_bytes;
        // What the agents' caches hold is counted live in its bucket and is
        // no one's (the objects lock, held, guards the cache list): their
        // stacks, summed from their counts (D6), and the window cache's
        // quarantined entries, tagged below.
        var at = self.caches;
        while (at) |cache| : (at = cache.next) {
            s.general_objects.live_blocks -|= cache.stackedBlocks(0);
            s.general_objects.live_bytes -|= cache.stackedBytes(0);
            s.bytes.live_blocks -|= cache.stackedBlocks(1);
            s.bytes.live_bytes -|= cache.stackedBytes(1);
        }
        var span = self.spansTop();
        for (0..self.quarantine.spans) |_| {
            span -= 1;
            self.countHeld(&s, span[0], self.entry(span[0]).quarantined);
        }
        for (self.quarantineEntries()[0..self.quarantine.count]) |entry_word| {
            const raw: usize = @intCast(entry_word);
            const tag = raw & quarantine_tag_mask;
            if (tag != 0) {
                s.general_objects.live_blocks -|= 1;
                s.general_objects.live_bytes -|= general_slot_div[tag - 1].block_bytes;
            }
            self.countHeld(&s, ((raw & ~quarantine_tag_mask) - self.heap.window_base) / span_bytes, 1);
        }
        return s;
    }

    /// `blocks` blocks of span `index` that the quarantine holds.
    fn countHeld(self: *Engine, s: *Stats, index: usize, blocks: usize) void {
        const pid = self.partitionOfOffset(index * span_bytes).?;
        const ps = switch (pid) {
            .node => &s.node,
            .satellite => &s.satellite,
            .objects => &s.objects,
            .bytes => &s.bytes,
        };
        s.quarantine_blocks += blocks;
        ps.quarantined_blocks += blocks;
        ps.quarantined_bytes += blocks * self.buckets(pid)[self.entry(index).bucket].block_bytes;
    }

    fn sumBuckets(self: *Engine, p: *const Partition, ps: *PartitionStats, bs: []const Bucket) void {
        for (bs) |*b| {
            ps.live_blocks += b.live();
            ps.live_bytes += b.live() * b.block_bytes;
            ps.requested_bytes += b.requested();
            ps.total_allocations += b.issued;
            ps.total_requested_bytes += b.requested_total;
            ps.total_reissued += b.reissued();
            if (b.spans != 0) ps.free_bytes_in_active_spans += self.bucketSlack(p, b);
        }
    }

    fn bucketSlack(self: *Engine, p: *const Partition, b: *const Bucket) usize {
        var slack: usize = 0;
        var id = b.first;
        while (id != no_chunk) : (id = self.chunk(p, id).next) {
            const c = self.chunk(p, id);
            for (c.spans[0..c.count]) |index| {
                const e = self.entry(index);
                if (e.state == .active and e.used > 0) {
                    slack += (@as(usize, e.slots) - e.used + claimedIn(b, index)) * b.block_bytes;
                }
            }
        }
        return slack;
    }

    /// Iterate per-class statistics for every active/allocated bucket in `pid`
    /// (allocator-hardening design §5.1 & §7 A.1). Takes `p.mutex` for shared
    /// partitions (`.objects`, `.bytes`).
    pub fn classStats(self: *Engine, pid: PartitionId, context: anytype, comptime visit: fn (@TypeOf(context), ClassStats) void) void {
        const p = self.partition(pid);
        if (isSharedPartition(pid)) std.Io.Threaded.mutexLockUncancelable(&p.mutex);
        defer if (isSharedPartition(pid)) std.Io.Threaded.mutexUnlock(&p.mutex);
        const written = self.writtenBuckets(pid);
        for (written.buckets, written.first..) |*b, bi| {
            if (pid == .bytes and bi == bytes_large_bucket) {
                if (b.live() == 0 and p.bytes_runs_len == 0) continue;
                var cs: ClassStats = .{
                    .partition = .bytes,
                    .bucket = @intCast(bi),
                    .block_bytes = if (b.live() > 0) p.bytes_large_live_bytes / b.live() else 0,
                    .general = true,
                    .live_blocks = b.live(),
                    .live_bytes = p.bytes_large_live_bytes,
                };
                const live_spans = p.bytes_large_live_bytes / span_bytes;
                cs.spans_active = live_spans;
                if (p.bytes_runs_len > 0) {
                    const runs = self.bytesRunsPtr(p);
                    for (0..p.bytes_runs_len) |i| {
                        if (runs[i].committed) {
                            cs.spans_active += runs[i].len;
                            cs.spans_empty += runs[i].len;
                        } else {
                            cs.spans_decommitted += runs[i].len;
                        }
                    }
                }
                cs.va_assigned = (cs.spans_active + cs.spans_decommitted) * span_bytes;
                visit(context, cs);
                continue;
            }
            if (b.spans == 0) continue;
            var cs: ClassStats = .{
                .partition = pid,
                .bucket = @intCast(bi),
                .block_bytes = b.block_bytes,
                .general = b.general,
                .va_assigned = @as(usize, b.spans) * b.run * span_bytes,
                .live_blocks = b.live(),
                .live_bytes = b.live() * b.block_bytes,
            };
            var id = b.first;
            while (id != no_chunk) : (id = self.chunk(p, id).next) {
                const c = self.chunk(p, id);
                for (c.spans[0..c.count]) |index| {
                    const e = self.entry(index);
                    switch (e.state) {
                        .active => {
                            cs.spans_active += 1;
                            if (e.used == 0) {
                                cs.spans_empty += 1;
                            } else {
                                cs.free_bytes_in_active_spans += (@as(usize, e.slots) - e.used + claimedIn(b, index)) * b.block_bytes;
                            }
                            cs.quarantined_blocks += e.quarantined;
                            cs.quarantined_bytes += @as(usize, e.quarantined) * b.block_bytes;
                        },
                        .decommitted => cs.spans_decommitted += 1,
                        .retired => cs.spans_retired += 1,
                        else => {},
                    }
                }
            }
            visit(context, cs);
        }
    }

    /// The address space a bucket's spans take (A12: per class).
    pub fn bucketSpans(self: *Engine, target: Target, size: usize, alignment: usize) usize {
        const class = classes.classOf(size, alignment) orelse return 0;
        // Unwritten buckets hold no span (`writtenBuckets`).
        switch (target) {
            .node => if (self.config.general_heap) return 0,
            .objects => if (!self.realms.load(.acquire)) return 0,
        }
        return switch (target) {
            .node => |kind| total: {
                var spans: usize = 0;
                for (0..random_buckets) |k| spans += self.node_buckets[nodeBucket(kind, k, class)].spans;
                break :total spans;
            },
            .objects => self.objects_buckets[class].spans,
        };
    }

    /// The partition a block is in (a test's question).
    pub fn partitionOf(self: *Engine, ptr: *const anyopaque) ?PartitionId {
        const offset = self.offsetOf(@intFromPtr(ptr)) orelse return null;
        return self.partitionOfOffset(offset);
    }

    /// The node kind of the span a node block is in.
    pub fn nodeKindOf(self: *Engine, ptr: *const anyopaque) ?NodeKind {
        const offset = self.offsetOf(@intFromPtr(ptr)) orelse return null;
        if (self.partitionOfOffset(offset) != .node) return null;
        if (self.config.general_heap) return null;
        const e = self.entry(offset / span_bytes);
        if (self.node_buckets[e.bucket].kind != .class) return null;
        return @fromBackingInt(@intCast(e.bucket / Classes.count / random_buckets));
    }

    /// Every Instance slot allocated now, span by span, lowest first. Only
    /// where no other thread makes or frees objects meanwhile (SlabAllocator.
    /// forEachLive): no lock is held, so the caller may free the slot it was
    /// given, but must make none - a slot issued during the walk may or may
    /// not be visited.
    pub const InstanceSlots = struct {
        engine: *Engine,
        /// The chunk of the walked bucket's spans to go on from.
        chunk_id: u32,
        at: u32 = 0,
        slot: usize = 0,
        /// The nodes' buckets come after the Instance bucket: the next one.
        node_bucket: usize = 0,
        /// The walked bucket's slots, whose places are their Instances'.
        partition: PartitionId = .objects,
        apart: usize = instance_slot_bytes,

        pub fn next(it: *InstanceSlots) ?*[instance_slot_bytes]u8 {
            const e = it.engine;
            while (true) {
                const p = e.partition(it.partition);
                while (it.chunk_id != no_chunk) {
                    const c = e.chunk(p, it.chunk_id);
                    while (it.at < c.count) {
                        const index = c.spans[it.at];
                        const span = e.entry(index);
                        if (span.state == .active and span.used != 0) {
                            if (findAllocated(e.slotMap(index), it.slot, span.slots)) |slot| {
                                it.slot = slot + 1;
                                return @ptrFromInt(e.spanAddress(index) + slot * it.apart);
                            }
                        }
                        it.at += 1;
                        it.slot = 0;
                    }
                    it.chunk_id = c.next;
                    it.at = 0;
                }
                // A general heap has no node's bucket to walk.
                if (e.config.general_heap or it.node_bucket == node_bucket_count) return null;
                const b = &e.node_buckets[it.node_bucket];
                it.node_bucket += 1;
                it.partition = .node;
                it.apart = b.placeBytes();
                it.chunk_id = b.first;
            }
        }
    };

    pub fn instanceSlots(self: *Engine) InstanceSlots {
        if (!self.realms.load(.acquire)) return .{ .engine = self, .chunk_id = no_chunk, .node_bucket = node_bucket_count };
        return .{ .engine = self, .chunk_id = self.objects_buckets[instance_bucket].first };
    }

    /// Iterator over every active non-empty span in the `.node` partition,
    /// across all `(class, kind, random_bucket)` buckets and large-run buckets.
    /// Window agent's thread only (or teardown when no other thread touches
    /// `.node`); callers must not open new `.node` spans during the walk.
    pub const NodeSpans = struct {
        engine: *Engine,
        bucket_idx: usize = 0,
        chunk_id: u32 = no_chunk,
        at: u32 = 0,

        pub fn next(it: *NodeSpans) ?NodeSpan {
            const e = it.engine;
            const p = &e.node;
            while (true) {
                while (it.chunk_id != no_chunk) {
                    const c = e.chunk(p, it.chunk_id);
                    const bi = it.bucket_idx - 1;
                    const b = &e.node_buckets[bi];
                    while (it.at < c.count) {
                        const index = c.spans[it.at];
                        it.at += 1;
                        const span = e.entry(index);
                        const used = span.used - claimedIn(b, index);
                        if (span.state == .active and used != 0) {
                            const is_large = b.kind == .large;
                            const kind: ?NodeKind = if (is_large)
                                null
                            else
                                @fromBackingInt(@intCast(bi / Classes.count / random_buckets));
                            return .{
                                .span_index = index,
                                .address = e.spanAddress(index),
                                .block_bytes = b.block_bytes,
                                .slots = span.slots,
                                .used = used,
                                .kind = kind,
                                .is_large = is_large,
                            };
                        }
                    }
                    it.chunk_id = c.next;
                    it.at = 0;
                }
                if (it.bucket_idx >= node_bucket_count) return null;
                it.chunk_id = e.node_buckets[it.bucket_idx].first;
                it.bucket_idx += 1;
                it.at = 0;
            }
        }
    };

    /// Iterate active non-empty `.node` partition spans (N11/H3 preparation).
    pub fn nodeSpans(self: *Engine) NodeSpans {
        // A general heap has no node bucket to walk.
        if (self.config.general_heap) return .{ .engine = self, .bucket_idx = node_bucket_count };
        return .{ .engine = self };
    }

    /// Visit every live (`.allocated`) node's block across all `.node`
    /// partition spans, skipping `.free` (claimed ones too),
    /// `.cached` and `.quarantined` slots (allocator-hardening design §4.4).
    /// Returns the number of live node blocks visited.
    pub fn forEachLiveNode(self: *Engine, context: anytype, comptime visit: fn (@TypeOf(context), LiveNode) void) usize {
        var count: usize = 0;
        var it = self.nodeSpans();
        while (it.next()) |ns| {
            const map = self.slotMap(ns.span_index);
            const parts: NodeParts = .of(ns.block_bytes);
            for (0..ns.slots) |slot| {
                if (slotGet(map, slot) != .allocated) continue;
                // A large one is its span's only slot.
                const place: *align(classes.natural_alignment) anyopaque = @ptrFromInt(ns.address + slot * instance_slot_bytes);
                visit(context, .{
                    .ptr = @ptrCast(place),
                    .state = parts.stateOf(place),
                    .block_bytes = ns.block_bytes,
                    .kind = ns.kind,
                });
                count += 1;
            }
        }
        return count;
    }

    /// The leak report: every block alive now, by bucket - and by site,
    /// where the heap records sites. `report(context, line)` for each.
    pub fn leakReport(self: *Engine, context: anytype, comptime report: fn (@TypeOf(context), LeakLine) void) usize {
        var total: usize = 0;
        inline for (.{ PartitionId.node, PartitionId.satellite, PartitionId.objects, PartitionId.bytes }) |pid| {
            const p = self.partition(pid);
            for (self.writtenBuckets(pid).buckets) |*b| {
                if (b.live() == 0 or b.kind == .instance) continue;
                total += b.live();
                if (pid == .bytes and b.kind == .large) {
                    report(context, .{ .partition = .bytes, .block_bytes = p.bytes_large_live_bytes / b.live(), .count = b.live(), .type_name = null, .return_address = 0, .general = true });
                } else {
                    self.reportBucket(p, b, context, report);
                }
            }
            // Huge blocks (batch B): one line per partition, by count.
            if (p.stats.huge_blocks != 0) {
                total += p.stats.huge_blocks;
                report(context, .{ .partition = pid, .block_bytes = p.stats.huge_bytes / p.stats.huge_blocks, .count = p.stats.huge_blocks, .type_name = null, .return_address = 0, .general = pid != .satellite });
            }
        }
        return total;
    }

    fn reportBucket(self: *Engine, p: *const Partition, b: *Bucket, context: anytype, comptime report: fn (@TypeOf(context), LeakLine) void) void {
        const general_memory = isGeneralBucket(p.id, (@intFromPtr(b) - @intFromPtr(self.buckets(p.id).ptr)) / @sizeOf(Bucket));
        // Group by site: a few distinct ones per bucket at most.
        var sites: [16]usize = undefined;
        var counts: [16]usize = undefined;
        var n: usize = 0;
        var unsited: usize = 0;
        var id = b.first;
        while (id != no_chunk) : (id = self.chunk(p, id).next) {
            const c = self.chunk(p, id);
            for (c.spans[0..c.count]) |index| {
                const e = self.entry(index);
                if (e.state != .active) continue;
                const map = self.slotMap(index);
                for (0..e.slots) |slot| {
                    if (slotGet(map, slot) != .allocated) continue;
                    if (e.sites == 0) {
                        unsited += 1;
                        continue;
                    }
                    const site_array: [*]const usize = @ptrFromInt(self.heap.window_base + self.meta_pool_base + (@as(usize, e.sites) - 1) * @sizeOf(Chunk));
                    const site = site_array[slot];
                    const found: ?usize = for (sites[0..n], 0..) |s, k| {
                        if (s == site) break k;
                    } else null;
                    if (found) |k| {
                        counts[k] += 1;
                    } else if (n == sites.len) {
                        unsited += 1;
                    } else {
                        sites[n] = site;
                        counts[n] = 1;
                        n += 1;
                    }
                }
            }
        }
        for (sites[0..n], counts[0..n]) |site, count| {
            const typed = site & site_return_tag == 0;
            report(context, .{
                .partition = p.id,
                .block_bytes = b.block_bytes,
                .count = count,
                .type_name = if (typed) @as(*const Site, @ptrFromInt(site)).name else null,
                .return_address = if (typed) 0 else site & ~(site_return_tag | site_general_tag),
                .general = general_memory,
            });
        }
        if (unsited > 0) report(context, .{ .partition = p.id, .block_bytes = b.block_bytes, .count = unsited, .type_name = null, .return_address = 0, .general = general_memory });
    }

    pub const InstanceCounts = struct {
        issued: usize = 0,
        live: usize = 0,
        /// At most: the sum of each kind's own peak.
        peak: usize = 0,
        capacity: usize = 0,
        /// Of `issued` and `live`, those with a slot of their own: no node's.
        slots_issued: usize = 0,
        slots_live: usize = 0,
    };

    /// Instances issued over the heap's life, and alive now: the slots of the objects that are no
    /// nodes, and the nodes' blocks. On the window agent's thread, or where no node is made or freed
    /// meanwhile.
    pub fn instanceCounts(self: *Engine) InstanceCounts {
        std.Io.Threaded.mutexLockUncancelable(&self.objects.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.objects.mutex);
        if (!self.realms.load(.monotonic)) return .{};
        const b = &self.objects_buckets[instance_bucket];
        var counts: InstanceCounts = .{ .issued = b.issued, .live = b.live(), .peak = b.peak(), .capacity = @as(usize, b.spans) * b.slots, .slots_issued = b.issued, .slots_live = b.live() };
        for (self.writtenBuckets(.node).buckets) |*n| {
            counts.issued += n.issued;
            counts.live += n.live();
            counts.peak += n.peak();
            counts.capacity += @as(usize, n.spans) * n.slots;
        }
        return counts;
    }

    /// A test's choice of configuration, before the heap issues anything.
    pub fn configureForTest(self: *Engine, config: Config) void {
        const issued = issued: {
            var n: usize = 0;
            inline for (.{ PartitionId.node, PartitionId.satellite, PartitionId.objects }) |pid| {
                for (self.writtenBuckets(pid).buckets) |*b| n += b.issued;
            }
            break :issued n;
        };
        if (issued != 0)
            @panic("heap.Engine.configureForTest: the heap has issued blocks already");
        self.config = config;
    }

    /// Comptime-routed aligned slice allocation on the shared general path.
    pub fn allocAlignedTyped(self: *Engine, comptime T: type, comptime alignment: std.mem.Alignment, n: usize) Error![]align(alignment.toByteUnits()) T {
        comptime {
            if (alignment.toByteUnits() < @alignOf(T))
                @compileError("heap.allocAligned alignment must be >= @alignOf(T)");
        }
        const pid = comptime partitionForType(T);
        if (n == 0 or @sizeOf(T) == 0) return &.{};
        const total = std.math.mul(usize, @sizeOf(T), n) catch return error.OutOfMemory;
        const raw = try self.allocGeneral(pid, total, alignment.toByteUnits(), @returnAddress());
        const typed: [*]align(alignment.toByteUnits()) T = @ptrCast(@alignCast(raw));
        return typed[0..n];
    }

    /// Comptime-routed aligned slice free on the shared general path.
    pub fn freeAlignedTyped(self: *Engine, memory: anytype, comptime alignment: std.mem.Alignment) void {
        const info = @typeInfo(@TypeOf(memory));
        if (info != .pointer or info.pointer.size != .slice)
            @compileError("heap.freeAligned expects a slice");
        const T = info.pointer.child;
        _ = comptime partitionForType(T);
        if (memory.len == 0 or @sizeOf(T) == 0) return;
        const raw: [*]u8 = @ptrCast(@constCast(memory.ptr));
        self.freeGeneral(raw, @sizeOf(T) * memory.len, alignment.toByteUnits());
    }
};

// ============================================================================
// Comptime-typed routing entry points (design §3.1, §4.1, §7 B.2)
// ============================================================================
//
// The general allocator routes every `std.mem.Allocator` call by its
// alignment (design 7 B.2: "routing with no change at 5,000 call sites"), so
// the typed form is needed only where alignment gets it wrong: a pointer-free
// buffer that asks for a pointer's alignment or more, which alignment would
// put in `.objects`. `allocAligned` / `freeAligned` are that form - the
// remedy lint-objects-bytes names (tools/lint_objects_bytes.zig). The rest of
// the typed family (create, destroy, alloc, free) had no caller and went
// (audit report-B M5, [ruling hardfix2-1]).

/// Whether `T` contains any runtime pointer field (recursively across structs,
/// unions, optionals, error unions, arrays, and vectors).
pub fn containsPointer(comptime T: type) bool {
    return switch (@typeInfo(T)) {
        .pointer, .@"fn", .@"opaque" => true,
        .optional => |opt| containsPointer(opt.child),
        .error_union => |eu| containsPointer(eu.payload),
        .array => |arr| containsPointer(arr.child),
        .vector => |vec| containsPointer(vec.child),
        .@"struct" => |s| blk: {
            for (s.field_types, s.field_attrs) |field_type, attr| {
                if (attr.@"comptime") continue;
                if (containsPointer(field_type)) break :blk true;
            }
            break :blk false;
        },
        .@"union" => |u| blk: {
            for (u.field_types) |field_type| {
                if (containsPointer(field_type)) break :blk true;
            }
            break :blk false;
        },
        else => false,
    };
}

/// The general heap partition for type `T` (allocator-hardening design §3.1):
/// pointer-bearing types route to `.objects` (comptime-asserting pointer
/// alignment), while pointer-free byte/scalar types route to `.bytes`.
pub fn partitionForType(comptime T: type) PartitionId {
    if (comptime containsPointer(T)) {
        if (@sizeOf(T) > 0 and @alignOf(T) < @alignOf(usize))
            @compileError("heap.partitionForType: pointer-bearing type " ++ @typeName(T) ++ " has alignment below @alignOf(usize)");
        return .objects;
    }
    return .bytes;
}

/// Allocate a slice of `n` elements of `T` with explicit `alignment` from
/// `source`, routing by `partitionForType(T)` at comptime (so pointer-free
/// aligned buffers still land in `.bytes`, never `.objects`).
pub fn allocAligned(source: anytype, comptime T: type, comptime alignment: std.mem.Alignment, n: usize) Error![]align(alignment.toByteUnits()) T {
    comptime {
        if (alignment.toByteUnits() < @alignOf(T))
            @compileError("heap.allocAligned alignment must be >= @alignOf(T)");
    }
    _ = comptime partitionForType(T);
    const S = @TypeOf(source);
    if (S == *Engine) return source.allocAlignedTyped(T, alignment, n);
    if (S == *AgentCache) return source.allocAligned(T, alignment, n);
    if (S == std.mem.Allocator) {
        if (general.agentCacheOf(source)) |cache| return cache.allocAligned(T, alignment, n);
        if (general.engineOf(source)) |eng| return eng.allocAlignedTyped(T, alignment, n);
        return source.alignedAlloc(T, alignment, n);
    }
    @compileError("heap.allocAligned expects *heap.Engine, *heap.AgentCache, or std.mem.Allocator");
}

/// Free a slice allocated with explicit `alignment` by `heap.allocAligned`.
pub fn freeAligned(source: anytype, memory: anytype, comptime alignment: std.mem.Alignment) void {
    const info = @typeInfo(@TypeOf(memory));
    if (info != .pointer or info.pointer.size != .slice)
        @compileError("heap.freeAligned expects a slice");
    const T = info.pointer.child;
    _ = comptime partitionForType(T);
    const S = @TypeOf(source);
    if (S == *Engine) return source.freeAlignedTyped(memory, alignment);
    if (S == *AgentCache) return source.freeAligned(memory, alignment);
    if (S == std.mem.Allocator) {
        if (general.agentCacheOf(source)) |cache| return cache.freeAligned(memory, alignment);
        if (general.engineOf(source)) |eng| return eng.freeAlignedTyped(memory, alignment);
        if (memory.len == 0 or @sizeOf(T) == 0) return;
        const aligned: []align(alignment.toByteUnits()) T = @alignCast(@constCast(memory));
        return source.free(aligned);
    }
    @compileError("heap.freeAligned expects *heap.Engine, *heap.AgentCache, or std.mem.Allocator");
}

/// One active `.node` partition span yielded by `Engine.nodeSpans`
/// (allocator-hardening design §4.4, N11/H3 preparation).
pub const NodeSpan = struct {
    span_index: u32,
    address: usize,
    block_bytes: usize,
    slots: u16,
    used: u16,
    kind: ?NodeKind,
    is_large: bool,
};

/// One live (`.allocated`) block yielded by `Engine.forEachLiveNode`
/// (design §4.4, N11/H3 preparation).
pub const LiveNode = struct {
    /// Its place, its Instance's, and its State (`NodeParts`).
    ptr: [*]u8,
    state: [*]u8,
    /// The bytes of both.
    block_bytes: usize,
    kind: ?NodeKind,
};

test {
    _ = classes;
}
