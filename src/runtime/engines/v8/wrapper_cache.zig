//! V8 Wrapper Identity Cache
//!
//! Per-realm cache that maintains the 1:1 mapping between Zig instances and
//! their V8 wrappers, and decides when a wrapped non-node platform object is
//! torn down: when its wrapper dies.
//!
//! ## Identity
//!
//! ```javascript
//! const p1 = url.searchParams;
//! const p2 = url.searchParams;
//! console.log(p1 === p2); // true: the one wrapper the realm's cache holds
//! ```
//!
//! ## Architecture (lane wrap1 b3; tmp/plans/object-wrap-design.md 3.4)
//!
//! - **The record** of a wrapper is a `Cell`, 40 bytes of the cache's own
//!   pool. The main world's is named by the object itself
//!   (runtime.Instance.engineWord; lane bind621, GitHub #663): one load finds
//!   it, whatever realm asks, as Blink reads ScriptWrappable::wrapper_ - an
//!   object has one main-world wrapper. An isolated world realm's cache has a
//!   table of its own (world_records.zig). A node is never here but in such a
//!   world: its wrapper lives in the node's own slot (node_wrappers.zig).
//! - **The wrapper** is held by a `v8::TracedReference` in the record, which
//!   the wrapper's anchor on the agent's C++ heap names (v8_wrapper.cpp
//!   PlatformAnchor, "The wrapper cache's records") - Blink's
//!   `ScriptWrappable::wrapper_` with the wrapper's `Object::Wrap` pointer
//!   back. The record's address is the handle every borrower gets (`get`):
//!   it is valid, and reads empty once the wrapper is collected, until the
//!   wrapper's finalizer frees the record at the agent's safe point.
//! - **Collection**: a young-generation collection drops an unmodified
//!   wrapper nothing reaches (`dropped`); a full collection's weak processing
//!   finds every record whose anchor was not marked (`processWeak`). Either
//!   ends the record's being its instance's and puts its finalizer on the agent's
//!   queue; the instance's teardown (`finalizeEntry`) runs at the agent's
//!   safe point, never inside the collector.
//! - **A wrapper V8 will not drop in a young collection** (an Event, a
//!   Location's proxy, one the binding changed) is held by a
//!   weak `v8::Global` made in the record's own word, with no callback: the
//!   collection that finds the wrapper dead empties the word, and the cache
//!   looks for the empty ones when it is over (`sweepReset`).
//! - **A wrapper with no platform anchor** - a realm's global, which has its
//!   own GlobalAnchor - is held as every wrapper was before this design: by a
//!   weak `v8::Global` with a first-pass callback and a finalizer (a `boxed`
//!   record).
//! - **Scope**: per realm. Not thread-safe: a realm is its agent's thread's.

const std = @import("std");
const invariant = @import("invariant");
const hot = invariant.hot;
const builtin = @import("builtin");
const v8 = @import("ffi.zig");
const runtime = @import("runtime");
const engine = @import("engine");
const realm_finalizers = @import("realm_finalizers.zig");
const node_wrappers = @import("node_wrappers.zig");
const platform_anchor = @import("platform_anchor.zig");
const waiting_realm = @import("waiting_realm.zig");
const node_rare_data = @import("dom").node_rare_data;
/// Isolated worlds (protocol_worlds.wrapped). Named apart from the
/// functions' own `protocol_worlds` imports, which it would shadow.
const protocol_worlds_mod = @import("protocol_worlds.zig");
const tombstones = @import("webidl").utils.tombstones;
pub const WorldRecords = @import("world_records.zig").WorldRecords;
pub const UnwrappedOwners = @import("unwrapped_owners.zig").UnwrappedOwners;
const young_objects = @import("young_objects.zig");
/// Every map keyed by an instance hashes it under a seed of its own
/// (infra.address_map): this cache's end frees objects by walking `cache`,
/// and the slab issues their slots again in that order.
const address_map = @import("infra").address_map;

const log = std.log.scoped(.wrapper_cache);

/// The cache's record of one wrapper: 40 bytes of the cache's own pool
/// (`Chunk`), which its instance names and - for a wrapper with a platform anchor
/// - the anchor names too (v8_wrapper.cpp CraneWrapperCell mirrors the
/// layout). It replaces what the cache kept per wrapper until lane wrap1 b3:
/// an 88-byte entry, a weak `v8::Global` in a 16-byte box with V8's 32-byte
/// global-handle node, and that handle's 48-byte callback record with its
/// node in the adapter's armed-handle map.
///
/// Three kinds, told apart by `bits.boxed` and `bits.weak_handle`:
/// - TRACED (the default: a non-node platform object's wrapper that V8 can
///   drop in a young collection): `wrapper` IS a
///   `v8::TracedReference<v8::Object>`, one word, attached by
///   v8_WrapperCell_Attach. Blink keeps a wrapper the same way -
///   `ScriptWrappable::wrapper_`, a TraceWrapperV8Reference traced by the
///   object the wrapper points at (platform/bindings/script_wrappable.h:147,
///   script_wrappable.cc:63-66; Chromium 157.0.8103.51). The collector tells
///   the cache when the wrapper died (`WrapperCache.processWeak`, `dropped`).
/// - WEAK HANDLE (a non-node platform object's wrapper that V8 will NOT drop
///   in a young collection: `heldByWeakHandle`, `WrapperCache.changed`):
///   `wrapper` IS a `v8::Global<v8::Object>`, made in place in the same one
///   word, weak with no callback: V8 writes null into it in the collection
///   that finds the wrapper dead, and the cache looks for the empty ones when
///   that collection is over (`WrapperCache.sweepReset`; v8_wrapper.cpp, "How
///   such a death is heard of").
/// - BOXED (an object with no platform anchor: a realm's global, which has
///   its GlobalAnchor; a test's plain object): `wrapper` is the
///   `Global<Object>*` the binding made, weak in the same way.
///
/// And most records of the second kind start with nothing beside them
/// (`Bits.named`; young_objects.zig): no anchor names the record, and before a
/// collection has seen the wrapper there is no handle either: `wrapper` points
/// at the word below that has the wrapper's address.
///
/// The record outlives its wrapper: a collection that takes the wrapper
/// leaves the record `collected`, its instance's no more, its reference empty, until
/// its finalizer (`finalizeEntry`) frees it at the agent's safe point - so a
/// handle borrowed from the cache (`handle`) reads empty there, never freed
/// memory, exactly as the weak Global's box did.
pub const Cell = extern struct {
    /// Anchored: the TracedReference's one word (V8's `internal::Address*`,
    /// a TracedNode; null when empty), written by V8 (attach, detach, a
    /// young collection's Reset) and by `processWeak` alone in Zig - raw, in
    /// a full collection's atomic pause, for a TracedNode V8 frees itself
    /// there. Boxed: the `Global<Object>*`, OWNED; null once disposed.
    wrapper: ?*anyopaque,

    /// The instance the wrapper was made for. Nothing of it is read once
    /// `slotReissued` says the slot went to another object.
    instance: *runtime.Instance,

    /// Slab generation of `instance` when the record was made
    /// (`stamp.generation`): a record whose instance was freed, or freed and
    /// its slot reissued, differs here (the slot's stamp reads dead, or
    /// later). And, in the byte a generation never uses, what the record put
    /// into its agent's figure of the instances behind live wrappers
    /// (`stamp.held`).
    stamp: Stamp,

    /// When a script-called constructor made the instance, on its agent's
    /// callback clock (runtime.gc.DeferredTeardown.freshStamp, given by the
    /// constructor trampoline to `setConstructed`); 0 - the default, and the
    /// safe answer - for every other wrap: an object an operation returned,
    /// one wrapped while it was being constructed, one made outside any
    /// callback. Its finalizer may run at a binding's return into a
    /// callback's script only when this is at or after that callback's
    /// beginning (`freshStampOf`; finalizer_safe_point.zig). While a traced
    /// record's wrapper is held strongly (`WrapperCache.makeStrong`) this is
    /// the place of its strong handle instead, and the stamp waits there
    /// (v8_wrapper.cpp StrongWrappers): a wrapper that is held has not died,
    /// so nothing asks for the stamp. And while a record with a weak handle
    /// names its wrapper's anchor (`Bits.names_anchor`), this is the anchor,
    /// and the stamp waits in `same_object_owner`.
    fresh: u32 = 0,

    bits: Bits = .{},

    /// The owner whose [SameObject] child this wrapper is, once both edges between their wrappers are in place; null for
    /// none. v8_wrapper.cpp writes it (v8_Object_LinkSameObject; CraneWrapperCell::same_object_owner says why it can name no
    /// other owner than the linked one), and it is compared, never read through. Of a child that needs no edge back,
    /// protocol_tracing.zig `drawInField`, which says why there. Or the stamp `fresh` had when the record took
    /// its wrapper's anchor for it, doubled and one more, which is no instance's address (`stampOfMaking`). Or the address V8
    /// knows the wrapper by, of a record that has no handle yet (young_objects.zig `isYoung`).
    same_object_owner: ?*align(1) const runtime.Instance = null,

    pub const Stamp = packed struct(u64) {
        /// runtime.SlabAllocator stamps 56 bits (its `generation_bits`; the
        /// slot keeps its occupant's lifecycle flags in the byte above).
        generation: u56,
        /// What this record added to the figure of the instances behind its
        /// agent's live wrappers when its cache took the wrapper
        /// (`noteWrapped`), as `heldCode` writes it; 0 for a record
        /// that added nothing, and from the moment its share left the figure
        /// (`takeHeld`: its wrapper found dead, or the record freed). The
        /// record keeps the number because what it takes out must be what it
        /// put in: `heldBytes` asked again at the wrapper's death could
        /// answer something else - a state block freed or made since - or
        /// read a slot that is another object's by then (`slotReissued`),
        /// and the difference would stay in what V8 is told for the agent's
        /// life.
        held: u8 = 0,
    };

    pub const Bits = packed struct(u32) {
        /// Pending activity (`holdForPendingActivity`), COUNTED: each owner's
        /// keep is ended by its own release, and the wrapper is held while
        /// any remains - WebKit's ActiveDOMObject
        /// `m_pendingActivityInstanceCount`, `GCReachableRefMap`'s
        /// HashCountedSet (refcount design 2.3). A flag could not carry a
        /// second owner: a script element's queued task and its fetch both
        /// keep it, and the first release ended both (fix-list D15).
        /// Saturating: a count that reached the top stays there.
        pending_activity: Keeps = 0,

        /// The wrapper has no anchor yet and no handle, and finds the record by its name (young_objects.zig).
        named: bool = false,

        /// The object is its wrapper's alone (runtime.VTable.lone; a list that a
        /// search found, `StateBlock.outside`): nobody asks it whether its
        /// wrapper is gone. The collection that takes the wrapper writes that in
        /// the record, and the object, which it does not touch, names the record
        /// until its end, or until somebody asks it for one (`mainRecordOf`).
        lone: bool = false,

        /// A record with a weak handle names its wrapper's anchor in `fresh`
        /// (v8_wrapper.cpp kWrapperCellNamesAnchor and `nameAnchor`): an
        /// emptied handle leads nowhere.
        names_anchor: bool = false,

        /// The walk of a node's tree names the wrapper wherever it visits the
        /// node (`keepByWalk`; dom.wrapper_tracing: a node's childNodes and
        /// children lists). The record stays a traced one whatever the binding
        /// writes on the wrapper (`toWeakHandle`), as a node's slot does: the
        /// walk traces no weak handle.
        by_walk: bool = false,

        /// The record is its instance's in its world: what `recordOf` answers
        /// (`WrapperCache.list`, `unlist`). Not yet between its issue and
        /// that, and no more once a collection took its wrapper, another
        /// record took its place or it was removed.
        listed: bool = false,

        /// The record is issued (a free record of the pool has every bit
        /// clear).
        in_use: bool = false,

        /// `wrapper` is a `Global<Object>*`, not a traced reference (see
        /// `Cell`). Set when the record is issued and cleared by a
        /// successful attach: the collector's weak processing never takes a
        /// record that is not attached yet for a dead anchored one.
        boxed: bool = false,

        /// Held strongly now: some reason in `shouldBeStrong` holds. An
        /// anchored record's wrapper then has a strong handle beside its
        /// reference (`WrapperCache.makeStrong`); a boxed one's Global is
        /// not weak. Kept equal to `shouldBeStrong` by `syncEntry`.
        strong: bool = false,

        /// A window's document (`holdStrong`): the window aliases the
        /// wrapper. A reason only a caller can state, orthogonal to the
        /// others - Blink keeps these apart the same way: a document is
        /// reachable from its frame, while an ActiveScriptWrappable is kept
        /// by HasPendingActivity() (platform/bindings/
        /// active_script_wrappable_base.h) - so ending one never drops
        /// another.
        hold_document: bool = false,

        /// Kept by an edge from its realm's retained store instead of a
        /// strong handle, since the realm's navigable was destroyed
        /// (`WrapperCache.detach`): set while `shouldBeStrong` holds, and
        /// cleared, the edge withdrawn, when it no longer does (`syncEntry`).
        retained: bool = false,

        /// The instance was cleaned up externally (`markAsCleanedUp`): the
        /// cache's end must not tear it down again.
        instance_already_cleaned: bool = false,

        /// A collection took the wrapper, and the record is `listed` no more.
        /// Its finalizer (`finalizeCollected`) runs at the agent's next
        /// safe point; until then the record waits (`WrapperCache.pending`).
        collected: bool = false,

        /// The collection found another record under this instance, or none:
        /// this one was replaced or removed before its wrapper died, and owns
        /// nothing but itself.
        stale: bool = false,

        /// Its finalizer ran while its agent's teardowns were held
        /// (engine.deferTeardowns): it waits on the agent's
        /// TeardownHolds.deferred for the last resume to tear it down.
        teardown_deferred: bool = false,

        /// `wrapper` is a `v8::Global` made in place, not a traced reference
        /// (see `Cell`; v8_wrapper.cpp kWrapperCellWeakHandle reads it).
        weak_handle: bool = false,

        /// A world cache's record of a NODE's wrapper (`WrapperCache.world`):
        /// it holds one counted reference on its node (runtime.lifetime.
        /// wrapperAcquired), which goes when the record is freed
        /// (`releaseWorldCount`) - each world's wrapper holds its node as
        /// every WebKit wrapper holds a Ref. Bit 30, which v8_wrapper.cpp
        /// reads as kWrapperCellWorldNode: the word that is
        /// `same_object_owner` in any other record is `kept` here.
        world_counted: bool = false,

        /// A full collection's marking reached the record's anchor
        /// (v8_wrapper.cpp PlatformAnchor::Trace, kWrapperCellMarked): written
        /// there, read and cleared by `processWeak` in the same atomic pause.
        marked: bool = false,
    };

    /// What an isolated world keeps for the node that the record's wrapper is of: the holds of the objects of its attributes that have no
    /// instance (held_objects.zig, "Isolated worlds"), as the node's rare data has the page's. In the word of `same_object_owner`: a node's
    /// wrapper is no [SameObject] child that says whose it is (v8_wrapper.cpp noteSameObjectOwner). OWNED (`endKept`).
    pub fn kept(self: *Cell) *node_rare_data.Holder {
        invariant.assert(self.bits.world_counted, @src());
        return @ptrCast(&self.same_object_owner);
    }

    /// Where `kept` has its block: with its cache, which is there for as long as its records are, and not with the node's Browser.
    pub fn keptContext(self: *Cell) node_rare_data.Context {
        return .{ .allocator = self.cache().allocator };
    }

    /// The wrapper as the `Global<Object>*` every borrower holds, BORROWED:
    /// the box, or - anchored - the record's own address, read as a Global
    /// is (a TracedReference and a Global are both one IndirectHandleBase
    /// word, and a borrower only reads it: v8_wrapper.cpp, "Node wrappers on
    /// the agent's C++ heap"). Valid until the record's finalizer or its
    /// realm's end frees it, and empty once the wrapper is collected: take a
    /// reference of your own (a Local, a clone) before anything that can
    /// collect. Never disposed, armed or tagged by a borrower.
    pub fn handle(self: *Cell) *v8.Object {
        if (self.bits.boxed) return @ptrCast(@alignCast(self.wrapper.?));
        return @ptrCast(self);
    }

    /// The record's v8::Global - a boxed record's box, a weak-handle
    /// record's own word - or null for a traced record, and for a boxed one
    /// whose box is gone.
    fn global(self: *Cell) ?*anyopaque {
        if (self.bits.boxed) return self.wrapper;
        if (self.bits.weak_handle) return @ptrCast(self);
        return null;
    }

    /// The record as v8_wrapper.cpp takes it.
    pub fn raw(self: *Cell) *v8.WrapperCell {
        return @ptrCast(self);
    }

    /// When a script-called constructor made the instance (`fresh`), wherever the record keeps it now; 0 for none.
    fn stampOfMaking(self: *const Cell) u32 {
        if (self.bits.named) return self.fresh;
        const word = @intFromPtr(self.same_object_owner);
        if (word & 1 != 0) return @truncate(word >> 1);
        return if (self.bits.names_anchor) 0 else self.fresh;
    }

    /// Whether a collection took the record's wrapper and that is all there is to say of it: it is no hold's, no box, not
    /// replaced, not another world's, and its object waits for its end.
    inline fn waitsForItsEnd(self: *const Cell) bool {
        const wanted: u32 = comptime @bitCast(Bits{ .in_use = true, .collected = true });
        const either: u32 = comptime @bitCast(Bits{ .weak_handle = true, .marked = true, .lone = true, .named = true });
        return @as(u32, @bitCast(self.bits)) & ~either == wanted;
    }

    /// The record is its instance's no more: a collection took its wrapper, and it waits for its finalizer.
    inline fn die(self: *Cell) void {
        var bits = self.bits;
        bits.collected = true;
        bits.listed = false;
        self.bits = bits;
    }

    /// The object of a record that died names it no more, and says that its wrapper is gone, as `WrapperCache.noteWrapperCollected`
    /// has it say: one read and one write of its stamp. An instance whose storage went back took its word with it.
    inline fn leaveInstance(self: *Cell) void {
        const instance = self.instance;
        const torn_down: u8 = @bitCast(runtime.instance_lifecycle.LifecycleFlags{ .cleanup_started = true });
        const flags: u8 = @bitCast(runtime.instance_lifecycle.LifecycleFlags{ .wrapper_collected = true });
        if (!runtime.SlabAllocator.markIfStands(instance, self.stamp.generation, if (self.bits.boxed) 0 else flags, torn_down)) return;
        const word = wordOf(instance);
        invariant.assert(word.* == @as(?*anyopaque, self), @src());
        word.* = null;
    }

    /// `leaveInstance` of a record that died, whose object was left alone then (`Bits.lone`) and may have been asked since.
    fn leaveAtLast(self: *Cell) void {
        if (!self.bits.lone or slotReissued(self) or wordOf(self.instance).* != @as(?*anyopaque, self)) return;
        self.leaveInstance();
    }

    /// The record names its wrapper's anchor no more: the anchor is dead, and nothing of it is read.
    fn leaveAnchor(self: *Cell) void {
        if (!self.bits.names_anchor) return;
        self.fresh = 0;
        self.bits.names_anchor = false;
    }

    /// Counted keeps (`Bits.pending_activity`).
    pub const Keeps = u15;

    /// The realm's cache whose pool the record is from.
    pub fn cache(self: *const Cell) *WrapperCache {
        return Chunk.of(self).cache;
    }
};

comptime {
    // v8_wrapper.cpp's CraneWrapperCell, field for field, and its marked bit.
    std.debug.assert(@sizeOf(Cell) == 40 and @offsetOf(Cell, "same_object_owner") == 32);
    std.debug.assert(@offsetOf(Cell, "wrapper") == 0 and @offsetOf(Cell, "instance") == 8);
    std.debug.assert(@offsetOf(Cell, "stamp") == 16 and @offsetOf(Cell, "fresh") == 24 and @offsetOf(Cell, "bits") == 28);
    // v8_wrapper.cpp kWrapperCellGenerationMask: the generation is the word's
    // low 56 bits, which is all runtime.SlabAllocator stamps.
    std.debug.assert(@bitOffsetOf(Cell.Stamp, "generation") == 0 and @bitOffsetOf(Cell.Stamp, "held") == 56);
    std.debug.assert(@bitOffsetOf(Cell.Bits, "marked") == 31 and @bitOffsetOf(Cell.Bits, "weak_handle") == 29);
    // kWrapperCellNamesAnchor, kWrapperCellNamed.
    std.debug.assert(@bitOffsetOf(Cell.Bits, "names_anchor") == 17 and @bitOffsetOf(Cell.Bits, "named") == 15);
}

/// One block of a cache's pool of records: `Chunk.bytes` at an address that
/// is a multiple of it, so a record finds its chunk - and through it its
/// cache - with one mask (`Chunk.of`) and carries no back-pointer: every
/// record of every wrapper would pay for it (the 88-byte entry kept one).
///
/// A chunk keeps its own free records and a count of the ones in use, and
/// the cache gives a chunk back to its allocator when its last record is
/// freed (`WrapperCache.freeCell`), or keeps it for the next wrappers while
/// it has no more of those than it took of them between the last two
/// collections (`WrapperCache.empties`): a pool that only grew kept, for its
/// realm's life, the memory of the most wrappers the page ever held at once,
/// where each 88-byte entry had gone back to the allocator as its wrapper
/// died. The shape is the slab allocator's: blocks of equal objects, a list
/// of the blocks that still have room, and an empty block returned
/// (Bonwick, "The Slab Allocator", USENIX Summer 1994, section 3.2).
pub const Chunk = extern struct {
    cache: *WrapperCache,
    /// Every chunk of the cache (`WrapperCache.chunks`), newest first.
    next: ?*Chunk,
    prev: ?*Chunk,
    /// The cache's chunks that have a free record (`WrapperCache.partial`):
    /// a chunk is on that list exactly while `free` is not null.
    partial_next: ?*Chunk,
    partial_prev: ?*Chunk,
    /// This chunk's free records.
    free: ?*Cell,
    /// Its records in use.
    live: usize,
    /// The cache's chunks with a record whose weak handle a young collection
    /// may empty (`WrapperCache.young`): this one is on that list while
    /// `made_at` is not 0, the collection (`WrapperCache.collections`) after
    /// which one of its records was last given such a handle.
    young_next: ?*Chunk,
    young_prev: ?*Chunk,
    made_at: u64,
    /// One more than the number that wrappers with no anchor name it by
    /// (young_objects.Names); 0 before the first does.
    number: u32,
    /// How often one of those was asked by its name (young_objects.recordAsked).
    asked: u32,
    cells: [count]Cell,
    /// Builds that compare what a collection did with what V8 says of it
    /// (young_objects.compared): a handle of V8's for each record whose
    /// wrapper has none yet (young_objects.zig `leaveShadow`).
    shadows: [if (young_objects.compared) count else 0]usize,

    const bytes = 1024;
    const alignment: std.mem.Alignment = .fromByteUnits(bytes);
    const head_bytes = 11 * @sizeOf(usize);
    pub const count = (bytes - head_bytes) / (@sizeOf(Cell) + if (young_objects.compared) @sizeOf(usize) else 0);

    pub inline fn of(cell: *const Cell) *Chunk {
        return @ptrFromInt(@intFromPtr(cell) & ~@as(usize, bytes - 1));
    }

    /// Which of `cells` the record `cell` is: by how far into its chunk it is, a number of ten bits, which a multiplication divides. (One
    /// address less another was divided, and asked whether it divides evenly, in 18 instructions of each new wrapper's.)
    pub inline fn placeOf(chunk: *const Chunk, cell: *const Cell) u32 {
        const from: u32 = @as(std.math.IntFittingRange(0, bytes - 1), @truncate(@intFromPtr(cell)));
        const place = (from - head_bytes) / @sizeOf(Cell);
        if (comptime builtin.mode == .debug) invariant.assert(&chunk.cells[place] == cell, @src());
        return place;
    }
};

comptime {
    std.debug.assert(@offsetOf(Chunk, "cells") == Chunk.head_bytes and @sizeOf(Chunk) <= Chunk.bytes);
    std.debug.assert(Chunk.count >= 16);
}

/// A free record of the pool: every bit clear, the next free record where a
/// live one keeps its instance.
const FreeCell = extern struct {
    wrapper: ?*anyopaque,
    next: ?*Cell,
    generation: u64,
    fresh: u32,
    bits: u32,
};

/// Whether `entry`'s wrapper must be held strongly: a caller's reason
/// (`hold_document`, pending activity), or the engine holding the wrapper
/// itself (a document with a default view). The default - no reason - is
/// weak, and only then. A window's Location and History are weak here too:
/// their Window's global object keeps them by traced edges (Window.zig
/// get_location, get_history; GitHub #146). A streams object is weak too: the pointers between
/// streams objects are traced edges and pending work holds what it touches
/// (pending activity), streams_js.zig "Lifetime of the objects the reactions
/// point at". (A node's wrapper has no entry here since the wrapper
/// redesign's P2: its agent's walk keeps it - `joinOpaqueRoot`'s comment says
/// how.)
fn shouldBeStrong(entry: *const Cell) bool {
    // A torn-down instance's wrapper is never what keeps anything.
    if (entry.bits.instance_already_cleaned) return false;
    if (entry.bits.hold_document or entry.bits.pending_activity != 0) return true;
    return engineHoldsWrapper(entry.instance);
}

/// What the wrapper reaches once the cache has let go of it (`letGo`).
const Link = enum {
    /// Nothing: the instance is freed (or already was, or its slot went to
    /// another object). Script elsewhere - another realm, which is how a
    /// removed frame's objects are usually held - can outlive this realm and
    /// keep the wrapper; the next read through it then fails the binding's
    /// unwrap with a TypeError instead of reaching an impl with a freed
    /// instance (23 impls unwrap `_internal` unchecked;
    /// crane/fl-xhr-frame-removed-mid-request.html panicked in
    /// XMLHttpRequest.getXHRState), and a holder's anchor traces nothing from
    /// here. Blink clears a wrapper's native pointer when the object it names
    /// goes (V8DOMWrapper::ClearNativeInfo).
    sever,
    /// Its instance, as before: the instance stays - another realm's cache
    /// still wraps it, or the entry was only removed.
    keep,
};

/// The cache lets go of `entry`'s wrapper, outside a collection: its
/// reference (anchored) or its Global (boxed) goes, and the wrapper - if
/// script still holds it - reaches what `link` says. Nothing for a record
/// whose wrapper a collection already took, but a boxed one's emptied Global
/// is still disposed. The record itself is the caller's to free (`freeCell`).
fn letGo(entry: *Cell, link: Link) void {
    if (entry.bits.world_counted) endKept(entry);
    // A wrapper that lives on by itself reaches its instance through its anchor; one that reaches nothing needs none.
    if (link == .keep) young_objects.settle(entry) else young_objects.forget(entry);
    // A wrapper the cache held strongly is held no more.
    entry.cache().dropStrongHandle(entry);
    if (!entry.bits.boxed) {
        // A record with an anchor: its cache joined its agent's caches with
        // the isolate it was handed (`register`). Its handle - the traced
        // reference, or the in-place weak Global with its arm - is Reset, and
        // the anchor stops naming it.
        v8.v8_WrapperCell_Detach(entry.cache().isolate.?, entry.raw(), link == .keep);
        // No handle and no anchor from here: the record is inert until it is
        // freed, and the collector's weak processing - a teardown the caller
        // runs next can collect - does not take it for a traced record whose
        // wrapper died.
        entry.bits.weak_handle = false;
        entry.bits.named = false;
        entry.bits.boxed = true;
        entry.wrapper = null;
        entry.same_object_owner = null;
        return;
    }
    const box: *v8.Object = @ptrCast(@alignCast(entry.wrapper orelse return));
    entry.wrapper = null;
    // A Location's wrapper is a proxy; its target is the bound
    // object, and the sever looks through it as the unwrap does.
    if (link == .sever and !v8.v8_Global_IsEmpty(@ptrCast(box))) platform_anchor.sever(box);
    // Its weak arm ends with it (v8_Object_Dispose releases the arm; a
    // finalizer still queued for it is cancelled).
    v8.v8_Object_Dispose(box);
}

/// What an isolated world keeps for `entry`'s node ends with its wrapper (`Cell.kept`): the holds are given back, whose objects the
/// collection that took the wrapper took too, or which script still has.
fn endKept(entry: *Cell) void {
    const kept = entry.kept();
    if (kept.isEmpty()) return;
    node_rare_data.releaseKeptObjects(kept);
    node_rare_data.destroy(entry.keptContext(), kept);
    invariant.assert(kept.isEmpty(), @src());
}

/// An isolated world's node wrapper's record lets its counted reference go
/// (`Bits.world_counted`): released while its node is still the one it was
/// taken on and its teardown has not begun - which let it go or forgot it -
/// else forgotten, as node_wrappers' `releaseOne` does for the main world's.
/// Only counts: a tree the release leaves with no hold is queued by the
/// counts (dom.refcount_teardown). Never inside a collection: `freeCell`'s
/// callers run at the agent's safe point, a realm's end or a remove.
fn releaseWorldCount(entry: *Cell) void {
    entry.bits.world_counted = false;
    if (slotReissued(entry) or runtime.instance_lifecycle.isCleanupStarted(entry.instance)) {
        runtime.lifetime.wrapperForgotten();
        return;
    }
    const node = @import("dom").instance_bridge.getNodeBase(@ptrCast(entry.instance)) orelse {
        runtime.lifetime.wrapperForgotten();
        return;
    };
    runtime.lifetime.wrapperReleased(node);
}

/// THE RULE for which wrappers the cache holds by a weak handle, stated once:
/// A WRAPPER V8 WOULD NOT TREAT AS AN UNMODIFIED API OBJECT IS HELD BY A WEAK
/// HANDLE; every other one by a droppable traced reference.
///
/// V8 drops a traced reference's wrapper in a young-generation collection
/// only while `JSObject::IsUnmodifiedApiObject` holds (V8 15.7.112.43
/// src/objects/js-objects.cc:3152-3168): a JS API object with no elements and
/// no identity hash whose map is still its constructor's initial map. Any
/// other wrapper would wait for a full collection, which V8 runs about every
/// 100 MB of memory it is told of - 650,000 dropped Events ended at 198 MB
/// against 88 with a weak handle (v8_wrapper.cpp, "The wrappers V8 will not
/// drop"). A weak v8::Global is processed in every collection whatever the
/// object's map. The cache knows of four ways a wrapper is not unmodified:
/// - FROM BIRTH, answered here from the interface's template
///   (interface_bindings.wrapperIsBornChanged, computed from each interface's
///   metadata, never a list of names): its instance template has own
///   properties - V8 adds them after it makes the object from the initial map
///   (src/api/api-natives.cc:351-356), so `Event`, with its
///   [LegacyUnforgeable] isTrusted, and every interface that inherits from
///   one with such a member (Location's, whose wrapper is a Proxy and so no
///   API object at all, are among them);
/// - AS SOON AS IT IS MADE, answered here too: a DOMException's gets its
///   `stack` (`WrapperFacts.gets_a_stack`);
/// - WHEN THE BINDING CHANGES IT: `WrapperCache.changed`, called by the
///   adapter's own writes on a wrapper (a traced child's or [SameObject]
///   value's private property, a prototype);
/// - when script changes it (an expando, a WeakMap key): not known here. Such
///   a wrapper waits for a full collection, as in Blink and as a node's has
///   since the wrapper redesign.
/// tests/v8/wrap1_platform_anchor_test.zig asks V8 itself, template by
/// template, and pins this answer against it.
fn heldByWeakHandle(facts: WrapperFacts) bool {
    return facts.born_changed or facts.gets_a_stack;
}

/// `heldByWeakHandle` of the wrappers of `instance`'s interface.
pub fn bornChanged(instance: *const runtime.Instance) bool {
    return heldByWeakHandle(wrapperFactsOf(instance));
}

const WrapperFacts = @import("interface_bindings.zig").WrapperFacts;

/// What the binding's tables say of `instance`'s interface, read ONCE per
/// wrap.
fn wrapperFactsOf(instance: *const runtime.Instance) WrapperFacts {
    return @import("interface_bindings.zig").wrapperFactsFor(instance.vtable);
}

/// True when the slab slot behind `entry.instance` no longer holds the
/// instance this record was made for: freed (the generation reads dead) or
/// reissued to a newcomer (a later generation) - the case in which a stale
/// callback's `Registry.remove` evicted a live document's entry (AGENTS.md,
/// "A stale weak callback's `Registry.remove` evicts the LIVE entry at a
/// recycled address").
///
/// Only the stamp is read: a slot that is no longer the record's may be
/// another thread's object by now (the slab is the Browser's, shared by its
/// window thread and its workers' threads, and its free list is LIFO), so
/// nothing else of it is read unless the stamp is still the record's.
fn slotReissued(entry: *const Cell) bool {
    return runtime.SlabAllocator.generationOf(entry.instance) != entry.stamp.generation;
}

/// The bytes of host memory `instance` holds that V8 cannot see, as far as an
/// instance says them itself: ONE function of the instance. Seven parts: its
/// slab slot, its State block (the engine's word and the size its vtable
/// carries), the cache's record of its wrapper, what V8 keeps outside the heaps it counts for the
/// record's reference to the wrapper and for the wrapper's pointer to its C++
/// anchor (interface_bindings `traced_reference_bytes`,
/// `pointer_table_entry_bytes`), each internal state block of its own that
/// its impl keeps when its State names one now (interface_bindings
/// `stateBlocksOf`, read from the generated State's types) with what that
/// block's own fields say they keep beside it (`StateBlock.outside`: the
/// nodes of a static NodeList, GitHub #784), and the hold
/// slab's cell and V8's reference of each traced value an internal state
/// keeps now (interface_bindings `tracedHoldBytes`: a MutationObserver's
/// callback). The holds and what V8 keeps came with node650
/// (GitHub #650, [rulings node650-8, node650-20]): a diagnosis console
/// measured a constructed MutationObserver at about 420 bytes of host memory
/// against 360 told, an Event at about 250 against 224 (2026-12-21,
/// wpt-results/lanes/node650/diag/; tests/v8/node650_told_bytes_test.zig).
/// What it answered before them
/// (2026-11-15, tests/v8/wrap1_platform_anchor_test.zig prints them): 200 B
/// for an Event or a CustomEvent, 288 for a URLSearchParams, 264 for a
/// Headers, 360 for a URL, 144 for an AbortController, 160 for a
/// ReadableStream, 104 for a NamedNodeMap, 184 for a DOMTokenList, 336 for a
/// NodeList, 544 for an HTMLCollection. No per-interface table.
///
/// The internal state block is the part that decides the collector's
/// schedule. It was measured while an Event's dispatch state was 1,024 bytes
/// (lane ev1 has since made it 88): with the first three parts alone V8 was
/// told 112 bytes of the 1.2 KB an Event then held, and 650,000 dropped
/// Events ended at 99.1 MB on server1 against main's 87.5; told the block too
/// they ended at 55.2 there and at 31.1 against 87.2 on chat.local (gc_bench,
/// 2026-11-15, tmp/plans/wrap1-evidence/b3-meas8-*.out). In Blink the whole
/// object is on the C++ heap, whose growth V8 counts.
///
/// It is still a FLOOR: what a state allocates beyond its block and no field
/// type says, or allocates after the wrap and does not tell
/// (`storageChanged`; a live collection's array is told: GitHub #321) - a
/// body, a queue - is not known here, so a
/// state frees the storage of what it empties, as MutationObserver's
/// disconnect() frees its node list's since node650.
pub fn instanceHeldBytes(instance: *const runtime.Instance) usize {
    return heldBytes(instance, wrapperFactsOf(instance));
}

/// What a plain wrap of `instance`'s interface needs to know of it (plain_object_wrap.zig): an object whose State names no
/// block of its own holds what every other one of its interface holds.
pub fn plainFactsOf(instance: *const runtime.Instance) @import("plain_object_wrap.zig").Facts {
    const facts = wrapperFactsOf(instance);
    var plain: @import("plain_object_wrap.zig").Facts = .{
        .held = .of(if (facts.state_blocks.len == 0) heldCode(heldBytes(instance, facts)) else 0),
        .weak = heldByWeakHandle(facts),
        .bits = @bitCast(WrapperCache.newPlainBits(heldByWeakHandle(facts), instance.vtable.lone)),
        .holds_nodes = instance.vtable.trace_held_nodes != null,
    };
    if (facts.state_blocks.len == 1) {
        const block = &facts.state_blocks[0];
        if (block.kept == .by_value and block.traced_holds == null) if (block.outside) |outside| {
            plain.outside = outside;
            plain.at = @intCast(block.offset);
            plain.fixed = @intCast(heldBytes(instance, facts) - outside(@as([*]const u8, @ptrCast(instance.state)) + block.offset).bytes);
        };
    }
    return plain;
}

/// `Cell.Stamp.held` of a wrapper made for `instance` now.
pub fn heldNow(instance: *const runtime.Instance) u8 {
    return heldCode(heldBytes(instance, wrapperFactsOf(instance)));
}

fn heldBytes(instance: *const runtime.Instance, facts: WrapperFacts) usize {
    const bindings = @import("interface_bindings.zig");
    return runtime.SlabAllocator.slot_bytes + runtime.SlabAllocator.stateBlockBytes(instance.vtable) + @sizeOf(Cell) +
        bindings.traced_reference_bytes + bindings.pointer_table_entry_bytes +
        bindings.stateBlockBytes(facts.state_blocks, instance.state) +
        bindings.tracedHoldBytes(facts.state_blocks, instance.state);
}

/// The unit of `Cell.Stamp.held`: a record keeps what it put into the figure
/// in one byte, in steps of 8 bytes (every part of `heldBytes` is a multiple
/// of a pointer's alignment). A share up to `exact_units` is kept exactly - a
/// share of 1,016 bytes, more than any state block's - and a larger one as a
/// number of three binary digits after its first and a power of two, rounded
/// DOWN: short of the share by less than an eighth, up to 60 MB. What
/// overflows its block is what a page asked for - the nodes of a
/// querySelectorAll result (GitHub #784) - so it may be any size. The figure
/// is a floor (`instanceHeldBytes`), and what leaves it is what entered it:
/// both are read from the byte.
pub const held_unit = 8;

const exact_units = 127;
const held_digits = 3;
/// The power of two of the first inexact step: 128 units, `1000` in binary
/// and four places.
const held_shift = 4;

/// What a record whose instance holds `bytes` puts into the figure
/// (`Cell.Stamp.held`), encoded: `bytes` to the next `held_unit` when that is
/// at most `exact_units` units, else `held_digits` digits and a power of two.
pub fn heldCode(bytes: usize) u8 {
    const units = bytes / held_unit + @intFromBool(bytes % held_unit != 0);
    if (units <= exact_units) return @intCast(units);
    const top = std.math.log2_int(usize, units);
    const power: usize = top - (held_digits + held_shift);
    if (power > 15) return std.math.maxInt(u8);
    const digits = (units >> @intCast(top - held_digits)) & ((1 << held_digits) - 1);
    return @intCast(128 | (power << held_digits) | digits);
}

/// The bytes `code` stands for (`heldCode`).
pub fn heldOf(code: u8) usize {
    if (code <= exact_units) return @as(usize, code) * held_unit;
    const digits: usize = (1 << held_digits) | (code & ((1 << held_digits) - 1));
    const power: std.math.Log2Int(usize) = @intCast((code & 127) >> held_digits);
    return (digits << held_shift << power) * held_unit;
}

/// What `instanceHeldBytes` becomes in the figure: itself for every instance
/// that holds a multiple of 8 bytes up to 1,016 (tests).
pub fn countedBytes(bytes: usize) usize {
    return heldOf(heldCode(bytes));
}

/// `entry`'s realm's cache took its wrapper: what its instance holds joins
/// its agent's figure of the instances behind LIVE non-node wrappers
/// (v8_wrapper.cpp, "What the instances behind non-node wrappers hold"), and
/// the record keeps the amount (`Cell.Stamp.held`). A record joins the figure
/// here and leaves it in `takeHeld`; in between its share moves only where
/// its instance says that its storage did (`storageChanged`).
fn noteWrapped(isolate: *v8.Isolate, entry: *Cell, facts: WrapperFacts) void {
    invariant.assert(entry.stamp.held == 0, @src());
    const code = heldCode(heldBytes(entry.instance, facts));
    entry.stamp.held = code;
    v8.v8_Isolate_NoteWrappedInstance(isolate, heldOf(code));
}

/// `instance` keeps more, or less, in storage of its own than it did when the
/// cache took its wrapper (engine.instanceStorageChanged): its record's share
/// of the agent's figure becomes what it holds NOW, and the DIFFERENCE joins
/// or leaves the figure. Told of the same storage twice, the second finds the
/// share as it is and adds nothing.
///
/// It only adds and stores: V8 is told by the agent's next safe point, once a
/// step's worth waits (v8_wrapper.cpp, "What the instances behind non-node
/// wrappers hold", WHEN V8 is told), so no collection and no script runs
/// inside the call.
///
/// Nothing for an instance with no wrapper in the main world - one read: its
/// wrap counts what it holds then - and nothing for one whose wrapper a
/// collection found dead, whose share has left the figure (`takeHeld`: 0; a
/// live record's is never 0). Another world's record has no share
/// (`WrapperCache.set`). On the agent's thread, outside the collector.
pub fn storageChanged(instance: *const runtime.Instance) void {
    const entry = mainRecordOf(instance) orelse return;
    const had = entry.stamp.held;
    if (had == 0) return;
    const has = heldCode(instanceHeldBytes(instance));
    if (has == had) return;
    const cache = entry.cache();
    const isolate = cache.isolate orelse return;
    entry.stamp.held = has;
    cache.told_again += 1;
    const before = heldOf(had);
    const now = heldOf(has);
    if (now > before) v8.v8_Isolate_NoteWrappedInstance(isolate, now - before) else v8.v8_Isolate_NoteInstanceGone(isolate, before - now);
}

/// How a record's share leaves its agent's figure (`takeHeld`).
const Gone = enum {
    /// A collection found the record's wrapper dead (`WrapperCache.died`,
    /// `WrapperCache.sweepUnmarked`). When that collection is a young one
    /// the share stays in what V8 is told until the next full collection
    /// (v8_wrapper.cpp v8_Isolate_NoteWrapperDead: the user's ruling of
    /// 2026-11-15, Blink's model).
    dead,
    /// The record is freed while its wrapper may live
    /// (`WrapperCache.freeCell`: a remove, a replacement, its realm's end).
    freed,
};

/// `entry`'s share of its agent's figure leaves it. Once: the record's
/// amount reads 0 after it. A store and a call that only adds and compares,
/// no V8 call here: inside a full collection V8 is told once for all its
/// dead (v8_wrapper.cpp `forgetDeadWrappedInstances`), outside one at the
/// agent's next safe point. Nothing of the instance is read - it may be
/// freed, or another object.
fn takeHeld(isolate: ?*v8.Isolate, entry: *Cell, how: Gone) void {
    if (entry.stamp.held == 0) return;
    const bytes = takeShare(entry);
    const i = isolate orelse return;
    switch (how) {
        .dead => v8.v8_Isolate_NoteWrapperDead(i, bytes),
        .freed => v8.v8_Isolate_NoteInstanceGone(i, bytes),
    }
}

/// `takeHeld` for a caller that tells the adapter itself, for this record or
/// for many at once: the bytes, 0 for a record with no share.
inline fn takeShare(entry: *Cell) usize {
    const code = entry.stamp.held;
    entry.stamp.held = 0;
    return heldOf(code);
}

/// True while something other than V8 holds `instance`: a node with a parent
/// (its tree owns it) or a document with a default view (its browsing context
/// owns it). Read at callback time from the DOM's own parent pointer, which the
/// mutation algorithms keep current - and `slotReissued` has already
/// established that `instance` is the one this entry was made for. A stale
/// registry entry at a recycled address can only answer "owned" for something
/// that is not, which keeps an instance alive a little longer, never frees a
/// live one.
fn engineOwns(instance: *runtime.Instance) bool {
    return treeOwns(instance) or templateOwns(instance) or engineHoldsWrapper(instance);
}

/// True for a template's contents while its template is alive: the template
/// owns the fragment natively (HTML 4.12.3; WebKit's HTMLTemplateElement keeps
/// a RefPtr to it, Blink's traces content_), and only the template's teardown
/// frees it - or, when script still holds the fragment, hands it to its
/// wrapper by making it nobody's (`dom.template_contents.releaseHost`). The
/// edge between the two wrappers keeps only the content's wrapper, and goes
/// with either: owned through it, the fragment was freed under a template
/// whose wrapper had been replaced or collected (PR-M1). Like `treeOwns`, an
/// instance arm only - the content's wrapper stays weak. The default is false
/// (an ordinary fragment, a shadow root, anything not a node), pinned by
/// tests/v8/template_owns_predicate_test.zig.
pub fn templateOwns(instance: *runtime.Instance) bool {
    return @import("dom").template_contents.ownedByLiveTemplate(instance);
}

/// The part of `engineOwns` that holds the WRAPPER too, not only the
/// instance: a document with a default view. (A node in a tree is the other
/// part: its instance is its tree's, its wrapper the edges' -
/// `shouldBeStrong`.) Streams objects were held here for their realm's life
/// until lane streamslife1 (2026-11-03) made their pointers traced edges
/// (tests/v8/streams_lifetime_test.zig), and a window's Location and History
/// - matched by their type's name - until GitHub #146 (lane vendor1c) made
/// them edges from their Window's global object, as Blink's DOMWindow::Trace
/// visits location_ and LocalDOMWindow::Trace visits history_
/// (third_party/blink/renderer/core/frame/dom_window.cc,
/// local_dom_window.cc): a hold through the engine protocol, the same on
/// every engine, and no name compare on every wrap.
fn engineHoldsWrapper(instance: *runtime.Instance) bool {
    // A Document is a node: any other type - every object a worker realm
    // wraps, on the worker's thread - asks the window thread's unlocked
    // Document table nothing (`treeOwns` says why).
    if (instance.vtable.counted == null) return false;
    return @import("dom").document_internals.hasDefaultView(instance);
}

/// A realm's Window: its realm's end frees it (protocol_realms). The realm
/// answers it, not the type's name (protocol_realms.isRealmWindow).
fn isRealmWindow(instance: *runtime.Instance) bool {
    return @import("protocol_realms.zig").isRealmWindow(instance);
}

/// True for a node with a parent: its tree holds it - the parent's child list
/// points at it - and only the tree's teardown may free it (Node.deinit walks a
/// root's subtree). WebKit asserts the same in Node::~Node: a node is never
/// destroyed while it has a parent. Anything that is not a node, and a node
/// that is a root, answers false and is freed as before.
///
/// Whether the instance is a node at all is its TYPE's answer, read from its
/// vtable (`VTable.counted`: `&lifetime.node` for every type whose state
/// keeps a NodeBase, pinned by tests/runtime/vtable_counted_test.zig) -
/// never from a table of its Browser. A worker realm's cache asks this of
/// each of its own objects, none of them a node, on the worker's thread (its
/// end's sweep, its finalizers), and the Browser's node table is the window
/// thread's, with no lock (runtime.InstanceRegistry): looking an instance up
/// there raced the page's node teardown - ThreadSanitizer, a worker realm's
/// end beside a navigation (tests/html/page_retention_test.zig, a port
/// transferred to a worker; lanes gstate4, crashes7). Blink asks the type
/// too: a wrapper's WrapperTypeInfo carries `wrapper_class_id`, kNodeClassId
/// for a node (platform/bindings/wrapper_type_info.h), with no lookup. A
/// node's NodeBase then comes from the node bridge, which locks
/// (dom.instance_bridge), not from Node's impl.
pub fn treeOwns(instance: *runtime.Instance) bool {
    if (instance.vtable.counted == null) return false;
    const node_base = @import("dom").instance_bridge.getNodeBase(@ptrCast(instance)) orelse return false;
    return node_base.parent_node != null;
}

/// Which node wrappers V8 may collect, and when: the walk decides, in the
/// collector's atomic pause (the wrapper redesign's P5-P7, tmp/redesign/
/// wrapper-redesign-design.md 3.2 and 4.4). A node wrapper is kept while any
/// wrapper of its host-including tree is, while a node of its node
/// document's tree keeps it, while a node of its tree is kept, and while a
/// holder whose wrapper is kept holds a node of it (dom.wrapper_tracing,
/// reached from NodeAnchor::Trace, HolderAnchor::Trace and the anchors'
/// registry) - Blink's Node::Trace through its Member edges, WebKit's
/// opaque roots (JSNodeOwner::isReachableFromOpaqueRoots). So the engine's
/// `wrapper_tracing` capability is `.native` on V8 since P7, and the
/// opaque-root operations below are the `.emulated` engines' path: the host
/// calls them only `if (engine.capabilities.wrapper_tracing == .emulated)`
/// (dom.mutation, dom.node_holds), so on V8 they are never called.
///
/// Until P7 node tracing kept the rule with JS edges: every wrapped node's
/// wrapper held its parent's (or, a root, its node document's) in a private
/// property, every parent's wrapper a JS Set of its wrapped children's, and a
/// wrap wrapped every unwrapped ancestor first so the edges reached the root
/// (the upward closure). Each edge was a property the binding wrote on the
/// wrapper - a map transition - so no node wrapper was ever an unmodified API
/// object, and V8 dropped none in a scavenge (lesson
/// architecture-droppable-wrappers-need-unmodified-wrappers-a-hidden-js-edge-
/// pins-every-one.md); a query wrapped every ancestor of its results (gc_bench
/// qsa-deep: 1,119 wrappers for 1,000 results).
///
/// engine.joinOpaqueRoot: nothing on V8 - the walk finds a tree's wrappers
/// from its nodes, whatever was inserted where.
pub fn joinOpaqueRoot(member: *runtime.Instance, parent: *runtime.Instance) void {
    _ = member;
    _ = parent;
}

/// engine.leaveOpaqueRoot: nothing on V8 (see joinOpaqueRoot).
pub fn leaveOpaqueRoot(member: *runtime.Instance, old_parent: *runtime.Instance) void {
    _ = member;
    _ = old_parent;
}

/// engine.keepOpaqueRoot: on V8 a node `member` needs no edge - the holder's
/// own trace keeps it and its trees (VTable.trace_held_nodes, the redesign's
/// P6), so the slot is emptied; a member that is not a node is kept as
/// engine.traceChild keeps it. Never makes a wrapper.
pub fn keepOpaqueRoot(owner: *runtime.Instance, member: *runtime.Instance, slot: engine.TracedSlot) void {
    const tracing = @import("protocol_tracing.zig");
    if (member.vtable.counted != null) return tracing.forgetTracedChild(owner, slot);
    // traced-edges: leak-shape: engine.keepOpaqueRoot's one caller, node_holds.keepMemberOf, names a member that is not a node only by its slab generation (MemberHold.get answers null once it is freed), so a lost edge never reads a freed member
    tracing.traceChild(owner, member, slot);
}

/// A document becomes a window's document after it may already have been
/// wrapped (an iframe's document is handed out as contentDocument before its
/// context exists). From that moment the window aliases the wrapper - WebKit's
/// `document` is a strong reference - so it must be held, not just kept: a
/// document whose wrapper was collected under the window died in
/// LookupIterator::GetRootForNonJSReceiver on the next `document` access
/// (custom-elements/connected-callbacks.html, SIGTRAP). No production caller
/// since Document.setDefaultView's edge and keep replaced it, and a node's
/// wrapper has no entry since the wrapper redesign's P2: only
/// tests/v8/engine_pending_activity_test.zig's "another reason" case calls
/// it, on a non-node instance (P9 deletes it with that case).
pub fn holdStrong(instance: *runtime.Instance) void {
    const entry = entryOf(instance) orelse return;
    entry.bits.hold_document = true;
    syncEntry(entry);
}

/// Blink's ActiveScriptWrappable: hold `instance`'s wrapper while it has
/// pending activity - a running Worker, a timeout signal whose timer is
/// pending - whatever script holds of it. COUNTED: one keep for each call,
/// each ended by one `releasePendingActivity`. The activity can begin before
/// script has seen the instance (a signal is made, and its timer armed,
/// before the binding wraps it): the keeps are then recorded against the
/// instance and taken by its wrapper when it is made.
///
/// FALLIBLE (lane traceerr1, ruling traceerr1-1): OutOfMemory when the keep
/// could not be recorded - a node's keep table, or the table a keep taken
/// before the wrapper waits in - with nothing taken, so the owner's step
/// fails rather than leave its object to the next collection (it dropped
/// the failure: tests/v8/traceerr1_constructor_keep_test.zig). A realm with
/// no cache left, or one being torn down, keeps nothing and needs nothing,
/// as before - nor does a realm the collector took (`endedWithRealm`).
pub fn holdForPendingActivity(instance: *runtime.Instance) error{OutOfMemory}!void {
    // A node's keep is its agent's (node_wrappers: the keep table), as its
    // wrapper is.
    if (instance.vtable.counted != null) return node_wrappers.keepChecked(instance);
    if (instance.ctx.engine_waits != null and try waiting_realm.keep(instance)) return;
    const cache = cacheOf(instance) orelse return;
    const protocol_worlds = @import("protocol_worlds.zig");
    if (endedWithRealm(cache)) {
        if (protocol_worlds.realmMayHaveWorlds(instance.ctx)) protocol_worlds.holdPendingActivityInOtherWorlds(instance, cache);
        return;
    }
    if (cache.recordOf(instance)) |entry| {
        entry.bits.pending_activity +|= 1;
        syncEntry(entry);
        if (protocol_worlds.realmMayHaveWorlds(instance.ctx)) protocol_worlds.holdPendingActivityInOtherWorlds(instance, cache);
        return;
    }
    const generation = runtime.SlabAllocator.generationOf(instance);
    if (cache.walks == 0) cache.pending_guard.beforeInsert(&cache.pending_before_wrap);
    const gop = try cache.pending_before_wrap.getOrPut(cache.allocator, instance);
    // A dead instance's keeps at a reissued address are not the newcomer's.
    if (!gop.found_existing or gop.value_ptr.generation != generation) gop.value_ptr.* = .{ .generation = generation, .count = 0 };
    gop.value_ptr.count +|= 1;
    // An isolated world may ALREADY have wrapped `instance` while its own
    // realm has not: keep every world wrapper alive too, while leaving the
    // canonical count in `pending_before_wrap` until its own realm wraps or
    // releases it (lane rc9 Part B.2).
    if (protocol_worlds.realmMayHaveWorlds(instance.ctx)) protocol_worlds.holdPendingActivityInOtherWorlds(instance, cache);
}

/// End one keep `holdForPendingActivity` took: when it was the last, the
/// wrapper is collectable again, unless another reason holds it. A release
/// with no keep left - one an owner never took, or took once and releases
/// twice - would end ANOTHER owner's keep under a count; it changes nothing,
/// and in Debug it is reported (an error log: fatal in unit tests, counted in
/// a sweep - decision D9) and counted on the cache (`unmatched_releases`).
/// In a realm the collector took, every keep ended with the realm's wrappers:
/// a release there ends nothing and reports nothing (`endedWithRealm`).
pub fn releasePendingActivity(instance: *runtime.Instance) void {
    if (instance.vtable.counted != null) return node_wrappers.release(instance);
    if (instance.ctx.engine_waits != null and waiting_realm.endKeep(instance)) return;
    const cache = cacheOf(instance) orelse return;
    const protocol_worlds = @import("protocol_worlds.zig");
    if (endedWithRealm(cache)) {
        if (protocol_worlds.realmMayHaveWorlds(instance.ctx)) protocol_worlds.releasePendingActivityInOtherWorlds(instance, cache);
        return;
    }
    if (cache.recordOf(instance)) |entry| {
        if (entry.bits.pending_activity == 0) return cache.unmatchedRelease(instance);
        // A count that saturated stays: its keeps can no longer be told apart.
        if (entry.bits.pending_activity != std.math.maxInt(Cell.Keeps)) entry.bits.pending_activity -= 1;
        if (entry.bits.pending_activity == 0) syncEntry(entry);
        if (protocol_worlds.realmMayHaveWorlds(instance.ctx)) protocol_worlds.releasePendingActivityInOtherWorlds(instance, cache);
        return;
    }
    const waiting = cache.pending_before_wrap.getPtr(instance) orelse return cache.unmatchedRelease(instance);
    if (waiting.generation != runtime.SlabAllocator.generationOf(instance) or waiting.count == 0) {
        if (cache.pending_before_wrap.remove(instance)) cache.pending_guard.noteRemoval(&cache.pending_before_wrap);
        return cache.unmatchedRelease(instance);
    }
    waiting.count -= 1;
    if (waiting.count == 0) {
        if (cache.pending_before_wrap.remove(instance)) cache.pending_guard.noteRemoval(&cache.pending_before_wrap);
    }
    if (protocol_worlds.realmMayHaveWorlds(instance.ctx)) protocol_worlds.releasePendingActivityInOtherWorlds(instance, cache);
}

/// Whether `cache`'s pending-activity keeps all ended with its realm: the
/// collector took the realm (`WrapperCache.realm_collected`, set in that
/// collection's first pass by protocol_realms.realmCollected), and the realm's
/// end has not run yet. A keep is a count on its wrapper's record. In a
/// detached realm a kept record hangs from the realm's retained store, which
/// the global object holds (`WrapperCache.detach`), so the collection that
/// takes the global takes every kept record and its count with it (`died`),
/// and no wrapper of the realm is made again. Its owners do not know: the
/// realm's end frees its trees, and their teardown ends the keeps it took - an
/// IntersectionObserver whose last target is torn down
/// (dom.intersection_targets). (A ResizeObserver ends its keeps earlier, at
/// its document's unloading cleanup - ResizeObserver.endObservationsIn -
/// while the realm still counts them.) Such a release ends
/// nothing, and a keep taken there has no record to count on: both are
/// no-ops, as in a cache being torn down (`cacheOf`). Before, the release
/// found no record and nothing waiting and was reported as an owner's bug -
/// "releasePlatformObject on IntersectionObserver ... with no
/// keepPlatformObjectAlive left to end", 51 of 51 such reports on Linux and
/// 134 of 134 on macOS in lane wrap456's traced four-Browser real-site mix
/// (GH #456; tests/v8/wrap456_collected_realm_keep_test.zig, tests/html/
/// wrap456_collected_realm_release_test.zig). Streams' Hold.give
/// (`engineGone`) and same_object.Pin (`hasWrapper`) applied this rule for
/// their own keeps; here it is every owner's.
///
/// The browsers keep nothing of a context that is gone for its pending
/// activity: Blink's ActiveScriptWrappableManager (platform/bindings/
/// active_script_wrappable_manager.cc, ScriptWrappableIsActive: `if
/// (asw.IsContextDestroyed()) return false;`) and WebKit's generated
/// isReachableFromOpaqueRoots (`!wrapped.isContextStopped() &&
/// wrapped.hasPendingActivity()`). A realm the collector has not taken -
/// attached, or detached with its global still reached - keeps counting, and
/// a release with no keep left there is still reported.
///
/// Asked at the two keep entry points, not by `cacheOf` ([ruling wrap456-2]):
/// cacheOf's other callers read its null as something else. One is
/// `detachedHolderOf`, whose null means "attached" to node_wrappers, which
/// would then hold a collected realm's kept nodes strongly.
fn endedWithRealm(cache: *const WrapperCache) bool {
    return cache.realm_collected;
}

/// `instance`'s realm's cache, or null when it has none or it is being torn
/// down.
pub fn cacheOf(instance: *runtime.Instance) ?*WrapperCache {
    const cache_storage = instance.ctx.getV8WrapperCacheStorage() orelse return null;
    const cache: *WrapperCache = @ptrCast(@alignCast(cache_storage));
    if (cache.is_tearing_down) return null;
    return cache;
}

/// engine.keepWrapperInYoungCollections (refcount step 8; lane worlds2, queue
/// 180, GitHub #112): every wrapper `instance` has is kept by young-generation
/// collections from here (`keep`), or no longer (`keep` false: an object
/// that is no node, once nothing the walk traces names it). A node's slot,
/// and its world wrappers, through node_wrappers.keepInYoungCollections - a
/// node's keep is never ended. Any other object's record in its own realm's
/// cache and in each other realm's of its group: a MutationObserver a node's
/// registered observer list holds is reached only by the walk of a FULL
/// collection (engine.traceWrapperOf), so an unmodified wrapper of one script
/// no longer names - a droppable traced reference - was dropped by a
/// scavenge, and the instance its wrapper owned freed under the node's
/// registration. On the agent's thread, outside the collector. A realm with
/// no engine left, a cache being torn down, an agent that ended: nothing (an
/// object of a realm the Browser's final sweep reaches after its engine is
/// gone). The isolate is entered for the call when it is not the current
/// one (a teardown slice run with no script on the stack).
pub fn keepWrapperInYoungCollections(instance: *runtime.Instance, keep: bool) void {
    if (instance.vtable.counted != null) {
        if (keep) node_wrappers.keepInYoungCollections(instance);
        return;
    }
    if (instance.ctx.engine_ctx == null) return;
    const own = cacheOf(instance) orelse return;
    const isolate = own.isolate orelse return;
    const current = v8.v8_Isolate_GetCurrent();
    const enter = current != isolate;
    if (enter) v8.v8_Isolate_Enter(isolate);
    defer if (enter) v8.v8_Isolate_Exit(isolate);
    own.keepEntryInYoungCollections(isolate, instance, keep);
    if (protocol_worlds_mod.realmMayHaveWorlds(instance.ctx)) protocol_worlds_mod.keepWrappersInOtherWorldsInYoungCollections(instance, own, keep);
}

/// The walk of a node's tree names `instance`'s wrapper from here on
/// (`Bits.by_walk`; engine.TracedSlot.by_walk): true, or false for one that no
/// traced reference holds, which the walk could not trace.
pub fn keepByWalk(instance: *runtime.Instance) bool {
    const entry = entryOf(instance) orelse return false;
    traceable(entry);
    if (entry.bits.boxed or entry.bits.weak_handle or entry.bits.collected) return false;
    entry.bits.by_walk = true;
    return true;
}

/// `entry`'s wrapper is held by a traced reference from here, which a walk can trace, where V8 drops the wrappers of its interface in a
/// young collection (`heldByWeakHandle`): a new object's is held by a weak handle, whatever its interface (young_objects.zig).
fn traceable(entry: *Cell) void {
    if (!entry.bits.weak_handle or entry.bits.collected or slotReissued(entry) or bornChanged(entry.instance)) return;
    young_objects.settle(entry);
    // (One that its cache holds, or that the binding changed, has a weak handle still.)
    if (entry.bits.weak_handle) entry.cache().toTraced(entry);
}

/// `instance`'s entry in its realm's cache, or null when it has no wrapper
/// there or the cache is being torn down.
fn entryOf(instance: *runtime.Instance) ?*Cell {
    const cache = cacheOf(instance) orelse return null;
    return cache.recordOf(instance);
}

/// The record of `instance`'s wrapper in the isolated world, and in the realm,
/// that `beside` - a record of a world realm's cache - is of; null for an
/// instance that has none there. Read only: nothing is made.
pub fn recordBeside(beside: *const Cell, instance: *const runtime.Instance) ?*Cell {
    const cache = beside.cache();
    if (comptime @import("builtin").mode == .debug) invariant.assert(cache.world, @src());
    return cache.world_records.get(@constCast(instance));
}

/// The main world's record of `instance`'s wrapper, or null: the word its
/// object keeps for the engine. A node has none (its wrapper is in its own
/// slot: node_wrappers.zig).
pub fn mainRecordOf(instance: *const runtime.Instance) callconv(hot) ?*Cell {
    if (instance.vtable.counted != null) return null;
    const entry: *Cell = @ptrCast(@alignCast(instance.engineWord().* orelse return null));
    return if (entry.bits.collected) leftAtLast(entry) else entry;
}

/// None: the wrapper of `entry` is gone, and the object, which nobody asked since (`Bits.lone`), says so from here.
noinline fn leftAtLast(entry: *Cell) ?*Cell {
    entry.leaveInstance();
    return null;
}

/// Hold or let go of `entry`'s wrapper to match `shouldBeStrong` - the one
/// path by which a wrapper's strength changes after it is made.
///
/// In a detached cache (`WrapperCache.detach`) no wrapper is strong: one that
/// should be is kept by an edge from the realm's retained store instead
/// (`retainKept`), and the edge is withdrawn when no reason is left
/// (`withdrawKept`) - a keep that ends after the detach lets the wrapper go,
/// as an attached cache makes it weak. Drawn once and never withdrawn, as it
/// was from the realm-end split (62092f0fd) to lane keepaudit1, it kept a
/// detached realm's object for as long as script held the realm's global (a
/// parent holding a removed frame's WindowProxy) once its keep ended after
/// the detach: an AbortSignal whose timer fired, a constructed sheet whose
/// replace() task ran behind the detach task, an IntersectionObserver whose
/// target was collected (queue 245; tests/v8/ka1_detached_release_test.zig).
/// The browsers keep nothing of a destroyed context for its pending activity:
/// Blink's ScriptWrappableIsActive (platform/bindings/
/// active_script_wrappable_manager.cc) answers false once
/// IsContextDestroyed(), and WebKit's generated isReachableFromOpaqueRoots
/// asks `!isContextStopped()` before hasPendingActivity(). Crane frees the
/// instance with its wrapper - Blink's Oilpan keeps the C++ object when the
/// wrapper goes - so a keep whose work is still in flight keeps holding; only
/// the last release lets go, exactly as in an attached realm.
fn syncEntry(entry: *Cell) void {
    const cache = entry.cache();
    if (cache.detached_holder) |holder| {
        const keep = shouldBeStrong(entry);
        if (keep != entry.bits.retained) {
            if (keep) retainKept(holder, @ptrCast(entry.handle())) else withdrawKept(holder, @ptrCast(entry.handle()));
            entry.bits.retained = keep;
        }
        if (entry.bits.strong) cache.makeWeak(entry);
        return;
    }
    const strong = shouldBeStrong(entry);
    if (entry.bits.strong == strong) return;
    if (strong) cache.makeStrong(entry) else cache.makeWeak(entry);
}

/// The private key of the array on a detached realm's global object that
/// keeps what is kept for the realm's remaining life, never withdrawn: the
/// children waiting for their owners' wrappers (`edges_before_wrap`) and the
/// realm-tagged callbacks (v8_Object_WeakenTaggedHandles).
const retained_key = "crane:retained";

/// The private key of the Set on a detached realm's global object that keeps
/// what its cache, and its agent's node keep table, would hold strongly for a
/// reason that can end - pending activity above all (`syncEntry`,
/// node_wrappers): each member is withdrawn when its reason ends. A Set, not
/// the array, so a withdrawal is one delete.
const retained_keeps_key = "crane:retained-keeps";

/// Keep `value` by an edge from `holder`, a detached realm's retained store
/// (which its global object keeps, never its proxy), for the realm's
/// remaining life. A no-op once collected.
pub fn retainOnGlobal(holder: *v8.Value, value: *v8.Value) void {
    v8.v8_Object_RetainInPrivateArray(holder, retained_key.ptr, retained_key.len, value);
}

/// Keep `value` - a wrapper held for a reason that can end - by an edge from
/// `holder`, a detached realm's retained store, until `withdrawKept`. A no-op
/// once the store is collected.
pub fn retainKept(holder: *v8.Value, value: *v8.Value) void {
    v8.v8_Object_PrivateSetUpdate(holder, retained_keeps_key.ptr, retained_keeps_key.len, value, true);
}

/// The reason `retainKept` kept `value` for has ended: the store's edge to it
/// goes, and the wrapper is collectable again unless script holds it. A no-op
/// once the store is collected, or for a value it does not keep.
pub fn withdrawKept(holder: *v8.Value, value: *v8.Value) void {
    v8.v8_Object_PrivateSetUpdate(holder, retained_keeps_key.ptr, retained_keeps_key.len, value, false);
}

/// The retained store of `instance`'s realm once that realm is detached
/// (`WrapperCache.detach`), BORROWED; null while it is attached, or with no
/// cache. node_wrappers keeps a detached realm's kept nodes by it.
pub fn detachedHolderOf(instance: *runtime.Instance) ?*v8.Value {
    const cache = cacheOf(instance) orelse return null;
    return cache.detached_holder;
}

/// The weak arm of `WrapperCache.detached_holder`: nothing to do when the
/// global object is collected - the handle reads empty, and every retain
/// through it is a no-op from then on.
fn detachedHolderCollected(_: ?*anyopaque, _: usize) callconv(.c) void {}

/// A deferred edge's child, made weak at a realm's detach once it is kept
/// from the global object: nothing to do when it is collected.
fn deferredChildCollected(_: ?*anyopaque, _: usize) callconv(.c) void {}

/// One agent's live WrapperCaches - one per realm: a field of its record
/// (protocol_agents.AgentRecord.caches). A node has one wrapper whatever
/// realm reads it (its bound wrapper), but any other platform object gets a
/// wrapper in each realm's cache that wraps it: a span's DOMStringMap read by
/// its frame and by the frame's parent has two. The instance must outlive all
/// of them - Blink traces it from every world's wrapper - so a cache frees an
/// instance only when no other live cache of its agent still wraps it.
/// Freeing it on the first wrapper's death left the other realm's wrapper,
/// and the element's [SameObject] cache, on freed memory. A platform object
/// is one agent's, so its wrappers are all in that agent's caches. It was a
/// `threadlocal`, every agent's caches on the thread in one list.
pub const Caches = std.ArrayListUnmanaged(*WrapperCache);

/// The agent whose live caches `caches` are.
fn recordOfCaches(caches: *Caches) *@import("protocol_agents.zig").AgentRecord {
    return @alignCast(@fieldParentPtr("caches", caches));
}

/// The current agent's live caches; null with no isolate current, or for an
/// isolate createAgent did not make.
fn currentCaches() ?*Caches {
    const isolate = v8.v8_Isolate_GetCurrent() orelse return null;
    return @import("protocol_agents.zig").cachesOf(isolate);
}

/// The host asks `isolate`'s agent for its memory back
/// (engine.notifyMemoryPressure at `.critical`, protocol_agents.zig), and the
/// collection of that notice has returned: each of the agent's caches - every
/// realm's, every isolated world's - forgets the bursts its map was kept
/// large for (`WorldRecords.giveBackSlots`). On the agent's own thread,
/// outside the collector.
pub fn memoryPressure(isolate: *v8.Isolate) void {
    const caches = @import("protocol_agents.zig").cachesOf(isolate) orelse return;
    // The main world's records are words of their objects: only an isolated
    // world's cache has a map.
    for (caches.items) |cache| if (cache.world and !cache.is_tearing_down) cache.world_records.giveBackSlots(cache.allocator);
    letGoOfEmpties(caches);
}

/// The chunks of records that wait for an agent's next wrappers go back to the
/// allocator, with the storage of its dead objects: the event loop has nothing
/// to do, or the host asks for memory (runtime.DeadObjects.Agent.letGo).
fn letGoOfEmpties(data: *anyopaque) void {
    const caches: *Caches = @ptrCast(@alignCast(data));
    for (caches.items) |cache| {
        cache.empty_most = 0;
        cache.freeEmpties(0);
    }
}

/// The wrappers every live cache of the current agent holds - every realm's -
/// for the diagnostics tier (protocol.zig diagnosticCounters,
/// `wrapper_cache_entries`). A cache left registered at its agent's end is
/// reported then (`endAgent`).
pub fn liveEntryCount() usize {
    const caches = currentCaches() orelse return 0;
    var total: usize = 0;
    for (caches.items) |cache| total += cache.size();
    return total;
}

/// Debug builds count one search for a wrapper in the cache `storage` is.
pub fn countSearch(storage: ?*anyopaque) void {
    if (comptime builtin.mode != .debug) return;
    const cache: *WrapperCache = @ptrCast(@alignCast(storage orelse return));
    cache.searches += 1;
}

/// `WrapperCache.searches` of the current agent's caches (diagnostics:
/// `wrapper_searches`); 0 outside Debug.
pub fn liveSearchCount() u64 {
    if (comptime builtin.mode != .debug) return 0;
    const caches = currentCaches() orelse return 0;
    var total: u64 = 0;
    for (caches.items) |cache| total += cache.searches;
    return total;
}

/// The records of the current agent's caches whose wrapper a collection took
/// and whose finalizer has not run (diagnostics: `wrapper_cache_pending`).
pub fn livePendingCount() usize {
    const caches = currentCaches() orelse return 0;
    var total: usize = 0;
    for (caches.items) |cache| total += cache.pending;
    return total;
}

/// How many times a collection of the current agent took a weak-handle
/// record's share out of the figure while its wrapper lived
/// (`WrapperCache.heldAgain`), over its live caches (diagnostics:
/// `wrapped_instance_mispredictions`; expected 0).
pub fn liveMispredictionCount() usize {
    const caches = currentCaches() orelse return 0;
    var total: usize = 0;
    for (caches.items) |cache| total += cache.mispredicted;
    return total;
}

/// How many times an instance of the current agent's live caches told the
/// figure that its storage had changed and it had (`storageChanged`), for
/// tests: a list that is asked again and again and does not change tells
/// nothing (GitHub #321).
pub fn liveToldAgainCount() usize {
    const caches = currentCaches() orelse return 0;
    var total: usize = 0;
    for (caches.items) |cache| total += cache.told_again;
    return total;
}

/// The bytes of the record pools of the current agent's caches (diagnostics:
/// `wrapper_cache_pool_bytes`): every chunk a cache holds, in use or not.
pub fn livePoolBytes() usize {
    const caches = currentCaches() orelse return 0;
    var total: usize = 0;
    for (caches.items) |cache| total += (cache.chunk_count + cache.empty_count) * Chunk.bytes;
    return total;
}

/// The edges every live cache of the current agent holds for owners script
/// has not seen yet (`WrapperCache.deferEdge`), for tests and diagnostics.
pub fn liveDeferredEdgeCount() usize {
    const caches = currentCaches() orelse return 0;
    var total: usize = 0;
    for (caches.items) |cache| total += cache.deferredEdgeCount();
    return total;
}

/// The agent's end, once its realms - and so their caches - have ended
/// (protocol_agents.removeAgent): the list's storage goes, and `isolate`'s
/// collections ask the caches nothing from here (the list they were handed
/// is the agent's record's). A cache still on it outlived its agent's
/// realms; it is taken off, so that its own end touches no freed list.
pub fn endAgent(maybe_isolate: ?*v8.Isolate, caches: *Caches, allocator: std.mem.Allocator) void {
    // Null: the agent never got one, and none of its realms a cache.
    if (maybe_isolate) |isolate| {
        _ = v8.v8_Isolate_SetPlatformWrapperHooks(isolate, null, &noWeakProcessing, &nothingDropped, &nothingChanged, &finalizeCollected, &endPlainRun, &drained, null, null);
        v8.v8_Isolate_SetUnwrappedTracedHook(isolate, null);
        young_objects.uninstall(isolate);
    }
    if (recordOfCaches(caches).deferred_teardown) |queue| queue.dead_objects.beside = null;
    if (caches.items.len != 0) log.err("{d} wrapper cache(s) outlived their agent's realms", .{caches.items.len});
    for (caches.items) |cache| {
        cache.peers = null;
        cache.registered = false;
    }
    caches.deinit(allocator);
    caches.* = .empty;
}

/// Whether a live cache other than `except`, of its agent, holds a wrapper
/// for this very instance - same slot, same generation.
fn wrappedElsewhere(instance: *runtime.Instance, except: *const WrapperCache) bool {
    if (mainRecordOf(instance)) |entry| if (entry.cache() != except) return true;
    const generation = runtime.SlabAllocator.generationOf(instance);
    const caches = except.peers orelse currentCaches() orelse return false;
    for (caches.items) |other| {
        if (other == except or !other.world) continue;
        const entry = other.recordOf(instance) orelse continue;
        if (entry.stamp.generation == generation) return true;
    }
    return false;
}

/// Arm a record's v8::Global weak - a boxed record's box, a weak-handle
/// record's own word: the collection that finds the wrapper dead takes the
/// record out of the cache, in its first pass or at its end (`sweepReset`),
/// and its instance is torn down after it.
fn armWeak(entry: *Cell) void {
    if (entry.bits.weak_handle) {
        v8.v8_WrapperCell_ArmWeak(entry.raw());
        // It may have been held since it was young.
        entry.cache().mayBeReset(entry);
        return;
    }
    invariant.assert(entry.bits.boxed, @src());
    v8.v8_Global_SetWeakFinalizer(@ptrCast(entry.wrapper.?), @ptrCast(entry), unlinkCollected, finalizeCollected);
}

/// End the weak arm of a record's v8::Global, which stays: a boxed record's
/// box, a weak-handle record's own word. Nothing for a traced record.
fn disarm(entry: *Cell) void {
    // (One that is young has no handle.)
    if (young_objects.isYoung(entry)) return;
    if (entry.bits.weak_handle) return v8.v8_WrapperCell_Disarm(entry.raw());
    if (entry.bits.boxed) {
        if (entry.wrapper) |box| v8.v8_Global_ClearWeak(box);
    }
}

/// V8's FIRST pass for a BOXED record: its wrapper was collected and its
/// Global Reset. No V8 API may be called here (v8-weak-callback-info.h) -
/// other wrappers of this collection may still hold the 0xCA11 zap value - so
/// this only makes the record unreachable, as Blink's firstWeakCallback reset
/// the object's wrapper (`WrapperCache.died`). The finalizer is queued by the
/// handle's own first pass (v8_wrapper.cpp WeakCallbackWrapper).
fn unlinkCollected(data: ?*anyopaque, _: usize) callconv(.c) void {
    const entry: *Cell = @ptrCast(@alignCast(data orelse return));
    entry.cache().died(entry);
}

/// The caches' weak processing in a full collection's atomic pause, after
/// its marking (v8_wrapper.cpp NodeWrapperRegistry::ProcessWeak): `data` is
/// the collecting agent's live caches. Every live anchored record whose
/// anchor the marking did not reach is a dead wrapper's
/// (`WrapperCache.sweepUnmarked`). No V8 API but the finalizer queue's push,
/// no allocation on either collected heap, no instance freed.
fn processWeak(data: ?*anyopaque) callconv(.c) void {
    const caches: *Caches = @ptrCast(@alignCast(data orelse return));
    for (caches.items) |cache| cache.sweepUnmarked();
}

/// Unwrapped-owner trace hook (lane rc9; NodeWrapperRegistry::Trace in
/// v8_wrapper.cpp): runs in every full collection's atomic pause and invokes
/// `VTable.trace_held_nodes` on every live unwrapped owner registered via
/// `noteUnwrappedTracedOwner`, keeping its `TracedHold` values alive until
/// the owner receives a wrapper.
fn traceUnwrapped(data: ?*anyopaque, raw_registry: ?*anyopaque, visitor: ?*anyopaque) callconv(.c) void {
    const caches: *Caches = @ptrCast(@alignCast(data orelse return));
    const registry: *node_wrappers.Registry = @ptrCast(@alignCast(raw_registry orelse return));
    const vis = visitor orelse return;
    if (registry.ended) return;
    var tracer: node_wrappers.Tracer = .{ .visitor = vis, .registry = registry };
    for (caches.items) |cache| {
        if (cache.is_tearing_down) continue;
        var owners = cache.unwrapped_traced_owners.iterator();
        while (owners.next()) |owner| {
            const trace = owner.vtable.trace_held_nodes orelse continue;
            registry.in_walk = true;
            defer registry.in_walk = false;
            trace(owner, &tracer);
        }
    }
}

/// Register `owner` as holding TracedHold values while it has no wrapper yet
/// (lane rc9). No-op if `owner` already has a wrapper in its own realm or any
/// isolated world. Removed on first wrap (`set`/`setNode`) or unwrapped
/// teardown (`forgetUnwrappedTracedOwner`). error.OutOfMemory when it could
/// not be recorded - in the map, or with the agent whose collections trace
/// it (`register`): nothing would trace `owner`'s holds, and the next full
/// collection would empty them (lane rc10; it was swallowed).
pub fn noteUnwrappedTracedOwner(owner: *runtime.Instance) error{OutOfMemory}!void {
    if (owner.ctx.engine_waits != null) _ = owner.ctx.engineContext();
    const cache = cacheOf(owner) orelse return;
    if (cache.get(owner) != null) return;
    const protocol_worlds = @import("protocol_worlds.zig");
    if (protocol_worlds.realmMayHaveWorlds(owner.ctx) and protocol_worlds.hasWrapperInOtherWorld(owner)) return;
    if (!cache.registered) {
        if (v8.v8_Isolate_GetCurrent()) |isolate| cache.register(isolate);
        if (!cache.registered) return error.OutOfMemory;
    }
    node_wrappers.noteWrapWaits(owner);
    try cache.unwrapped_traced_owners.note(cache.allocator, owner, cache.walks != 0);
}

/// Remove any pending unwrapped-owner trace registration for `owner`.
pub fn forgetUnwrappedTracedOwner(owner: *runtime.Instance) void {
    const cache = cacheOf(owner) orelse return;
    cache.unwrapped_traced_owners.remove(owner);
}

/// A collection took `raw`'s wrapper, and the record's handle is Reset and
/// its anchor severed already: a young-generation collection dropped an
/// unmodified API object nothing reached (v8_wrapper.cpp
/// NodeWrapperRootsHandler::resetPlatformRoot), and nobody hears its end. The record leaves its cache's map, under the
/// weak processing's rules: no V8 call. The answer has the caller do the rest,
/// which is the adapter's own: the bytes of the record's share leave the
/// figure, and its finalizer joins the agent's queue - one more, for a cache
/// that is some agent's.
fn dropped(data: ?*anyopaque, raw: *v8.WrapperCell) callconv(.c) usize {
    comptime std.debug.assert(held_unit % 2 == 0);
    if (comptime builtin.mode == std.builtin.OptimizeMode.Debug) if (data) |caches| {
        const record: *@import("protocol_agents.zig").AgentRecord = @alignCast(@fieldParentPtr("caches", @as(*Caches, @ptrCast(@alignCast(caches)))));
        record.read_path_counts.lone_wrapper_deaths += 1;
    };
    const entry: *Cell = @ptrCast(@alignCast(raw));
    const cache = entry.cache();
    const share = takeShare(entry);
    cache.died(entry);
    return share | @intFromBool(cache.isolate != null);
}

/// `dropped` for the wrappers a young collection dropped, at its end
/// (v8_wrapper.cpp droppedCellsDied): `words` are the records' addresses, which
/// go on the agent's queue next. Answers the bytes of the records' shares.
///
/// A page drops such objects by the thousand, and each was last touched when it
/// was made, tens of thousands of objects ago: the records of some of them are
/// asked for before the first of them is looked at, and the slots and the words
/// before the States of those that have to say it (`WrapperCache.diedInRow`).
/// Nearly all are one realm's, and what its cache counts is counted once for a
/// row of them.
fn diedTogether(_: ?*anyopaque, words: [*]const usize, n: usize) callconv(.c) usize {
    const entries: []const *Cell = @as([*]const *Cell, @ptrCast(words))[0..n];
    var share: usize = 0;
    var at: usize = 0;
    while (at < n) {
        const some = entries[at..@min(at + died_together, n)];
        for (some) |entry| @prefetch(entry, .{ .rw = .write });
        // Each row of one cache's.
        var from: usize = 0;
        for (some, 0..) |entry, i| {
            const cache = some[from].cache();
            if (entry.cache() == cache) continue;
            share += cache.diedInRow(some[from..i]);
            from = i;
        }
        share += some[from].cache().diedInRow(some[from..]);
        at += some.len;
    }
    return share;
}

/// How many of a collection's dead are looked at together.
pub const died_together = 64;

/// The binding changed the wrapper `raw` holds by a traced reference
/// (v8_wrapper.cpp notePlatformWrapperChanged: a private property, a
/// prototype, a captured stack): V8 will not drop it in a young collection
/// any more, so the record holds it by a weak handle from here
/// (`heldByWeakHandle`'s rule).
fn changed(_: ?*anyopaque, raw: *v8.WrapperCell) callconv(.c) void {
    const entry: *Cell = @ptrCast(@alignCast(raw));
    entry.cache().toWeakHandle(entry);
}

/// A collection is over, a full one or a young one: every cache looks for the
/// records whose weak handle it emptied (`WrapperCache.sweepReset`).
fn collectionOver(data: ?*anyopaque, full: bool) callconv(.c) void {
    const caches: *Caches = @ptrCast(@alignCast(data orelse return));
    for (caches.items) |cache| cache.sweepReset(full);
    if (recordOfCaches(caches).isolate) |isolate| young_objects.collectionOver(isolate, full);
}

/// The hooks of an agent that ended: its caches are gone.
fn noWeakProcessing(_: ?*anyopaque) callconv(.c) void {}
fn nothingDropped(_: ?*anyopaque, _: *v8.WrapperCell) callconv(.c) usize {
    return 0;
}
fn nothingChanged(_: ?*anyopaque, _: *v8.WrapperCell) callconv(.c) void {}

/// The finalizer of a collected wrapper (`WrapperCache.died` ran), at its
/// agent's safe point - never while the engine is collecting: the collection
/// only queues it (v8_wrapper.cpp `runQueuedFinalizers`: a binding's return
/// into script, the pump, a forced collection's return) - the instance's
/// teardown runs here, and may do any engine work - a dropped Response
/// cancels its open body transfer, which reports to its page.
fn finalizeCollected(data: ?*anyopaque, _: usize) callconv(.c) void {
    const entry: *Cell = @ptrCast(@alignCast(data orelse return));
    // A walk holds the agent's teardowns (engine.deferTeardowns): this one
    // waits for the last resume, flagged and listed on the agent's holds.
    // The engine is done with it - its reference is empty and its record is
    // off the queue - so the later finalizeEntry tears it down as the cache's
    // end does for a record still waiting.
    //
    // The realm is collected and has not ended (lane tl1): the record stays
    // collected and counted (`WrapperCache.pending`), off the agent's queue
    // and on no hold, and the realm's end tears it down
    // (`WrapperCache.realm_collected`, `finalizePending`).
    const cache = entry.cache();
    if (cache.realm_collected) return;
    if (cache.teardownHolds()) |holds| {
        // A record the holds' list has no memory for still waits: it stays
        // collected and counted on its cache's pending list, off the queue
        // and on no hold, and its cache's end tears it down
        // (`finalizePending`), as a collected realm's do - a leak bounded by
        // the realm, never a teardown inside the hold, where a walk may
        // still be stepping through it (lane traceerr1:
        // tests/v8/traceerr1_teardown_hold_test.zig).
        if (holds.count != 0) {
            _ = holds.wait(entry);
            return;
        }
        if (endPlainly(cache, entry, &holds.torn_down)) return;
    }
    finalizeEntry(entry);
}

/// `finalizeCollected` for the first of `n` waiting records whose objects have
/// nothing to end (v8_wrapper.cpp `endPlainRun`): how many, from the first on.
/// A page drops such objects by the thousand, and each was taken off its list,
/// had the clock, the lists and the holds asked for it, and was called for by
/// itself: 350 instructions of an Event's 9,300. It runs no script, starts no
/// collection and calls no other finalizer, so what is asked once holds for
/// the run. A word with its low bit set is no record of a cache's. All were
/// found dead by `collection`, and `waiting` such records are left with them.
///
/// `innermost` is not 0 where a binding returned into the script of a callback
/// that began then (`freshStampOf`): the run goes as far as the objects that
/// were made since. It may put the words in another order (`Run.sort`).
fn endPlainRun(data: ?*anyopaque, words: [*]usize, n: usize, collection: u32, waiting: usize, innermost: u32) callconv(.c) usize {
    const caches: *Caches = @ptrCast(@alignCast(data orelse return 0));
    const record = recordOfCaches(caches);
    const holds = &record.teardown_holds;
    // A walk holds the agent's teardowns, or a realm's is under way: each
    // record waits, or ends, by itself.
    if (holds.count != 0 or runtime.cleanup_coordinator.isContextTearingDown()) return 0;
    const left: Left = .{ .torn_down = &holds.torn_down, .queue = record.deferred_teardown, .collection = collection, .waiting = waiting };
    var run: Run = .{ .rows = .{ .{ .left = left }, .{ .left = left } }, .torn_down = left.torn_down, .queue = left.queue };
    return if (innermost == 0) run.end(words[0..n], .any, 0) else run.end(words[0..n], .fresh, innermost);
}

/// A run of plain ends (`endPlainRun`), on the stack while it lasts. Nearly all
/// of its records are one realm's and of one interface: what is a cache's to
/// say, or an interface's, is asked, and what a cache counts is counted, once
/// for each row of them.
///
/// What that gives, by a count (linux x86_64, release cranes one after the
/// other, a million objects made and dropped in a timer), against ends that each
/// asked for the memory of one some objects ahead, and a queue in a vector: an
/// Event 2,277 instructions and 2,094 with it, a TreeWalker 2,002 and 1,774, a
/// NodeIterator 2,145 and 1,915, a Range 2,159 and 1,930, an XPathResult 4,686
/// and 4,447, with no more cycles (GitHub #973, #650).
const Run = struct {
    /// The row under way, `now`, and the one of another interface before it,
    /// which goes on where an object of that one comes next. A page drops the
    /// objects of two interfaces in turn - a controller and its signal, a
    /// request and its headers - and every one of them began a row of one: what
    /// its interface says asked again, and its realm's storage closed and found,
    /// 300 instructions of each two (GitHub #927).
    rows: [2]Row,
    now: u1 = 0,
    /// The agent's.
    torn_down: *TornDown,
    queue: ?*DeferredTeardown,
    /// The cache of the rows, whether its records may be plain ones at all
    /// (`endPlainly`), and how many of the run ended before its first.
    cache: ?*WrapperCache = null,
    may_be_plain: bool = false,
    before: usize = 0,
    /// Those that a look at a row has read of (`row`).
    objects: [row_most]*runtime.Instance = undefined,
    /// The rest of the run is in order (`sort`), and a bit for each word of it where another interface's begin.
    sorted: bool = false,
    begins: u64 = 0,
    /// How often an object was of another interface than the one before it, and whether the last one was the first of its own.
    turns: u8 = 0,
    another: bool = false,

    const Row = struct {
        /// What the row's objects have in common.
        kind: Kind = .none,
        left: Left,

        /// Whether the object of the record `word` is of the row's interface.
        inline fn isLike(self: *const Row, word: usize) bool {
            return !isWeakArm(word) and @as(*const Cell, @ptrFromInt(word)).instance.vtable == self.kind.vtable;
        }
    };

    const Which = enum { any, fresh };

    /// End the first of `words`, as far as each has nothing to end and - for
    /// `fresh` ones, `freshStampOf`'s rule - was made since the innermost
    /// callback began: how many.
    fn end(self: *Run, words: []usize, comptime which: Which, innermost: u32) usize {
        const ended = self.endSome(words, which, innermost);
        self.enter(null, ended);
        // The nodes that these were the last to have (`takeLastHold`), before anything else runs.
        if (self.queue) |of| if (of.last_held != 0) of.endLastHolds();
        return ended;
    }

    inline fn endSome(self: *Run, words: []usize, comptime which: Which, innermost: u32) usize {
        if (words.len == 0 or !self.one(words, 0, which, innermost)) return 0;
        if (words.len == 1) return 1;
        // (One that has something to end is looked at by itself, and the next run begins behind it.)
        const first = &self.rows[self.now];
        if (first.kind.ends_row == null) askAhead(words[1..], &first.kind) else {
            // A row asks for its objects itself.
            askForRecords(words[1..]);
            if (!isWeakArm(words[1]) and !first.isLike(words[1])) self.sort(words, 1);
        }
        self.another = false;
        var ended: usize = 1;
        while (ended < words.len) {
            const under_way = &self.rows[self.now];
            // The next one is asked before a look at the rest: up to 64 records before the first of the objects.
            if (under_way.left.room != 0) if (under_way.kind.ends_row) |ends_row| if (under_way.isLike(words[ended])) {
                const reach = &self.torn_down.reach;
                const looked_at = @min(self.ofOneKind(words, ended), under_way.left.room, reach.*);
                const took = self.row(under_way, ends_row, words[ended..][0..looked_at], which, innermost);
                ended += took;
                if (took != looked_at) {
                    reach.* = @intCast(@max(took, TornDown.least_reach));
                } else {
                    reach.* = @intCast(@min(@max(reach.*, 2 * took), row_most));
                    // All of them were like it, and so may the next ones be.
                    continue;
                }
            };
            if (!self.one(words, ended, which, innermost)) break;
            ended += 1;
            if (!self.another) continue;
            self.another = false;
            if (self.turns == 2 and !self.sorted) self.sort(words, ended);
            if (self.rows[self.now].kind.ends_row == null and ended < words.len) askAhead(words[ended..][0..self.ofOneKind(words, ended)], &self.rows[self.now].kind);
        }
        return ended;
    }

    /// How many of `words` from the `at`th on are of one interface at the most, as far as they are in order.
    inline fn ofOneKind(self: *const Run, words: []const usize, at: usize) usize {
        const behind = self.begins >> @intCast(at) >> 1;
        return @min(words.len - at, if (behind == 0) words.len else @ctz(behind) + 1);
    }

    /// How many interfaces `sort` tells apart.
    const sorted_most = 8;

    /// `words` from the `at`th on in rows: those of the row under way first, and each other interface's behind them, each in the
    /// order that they had. A page drops several kinds in turn, a controller with the reason that it was aborted with or a request with
    /// its headers and its signal: each object was a row of its own there, and ended by itself, 340 instructions for the 100 that one
    /// takes in a row (GitHub #928).
    ///
    /// Nobody can tell. V8 says in no order what it found dead, all of it in one collection, and an object that has something to end
    /// is still ended after those of its interface that were before it. What is no record of the cache under way stays where it is,
    /// with everything behind it.
    noinline fn sort(self: *Run, words: []usize, at: usize) void {
        self.sorted = true;
        const cache = self.cache.?;
        const rest = words[at..];
        const entries: []const *const Cell = @ptrCast(rest);
        for (rest, entries) |word, *entry| if (!isWeakArm(word)) @prefetch(entry.*.instance, .{ .rw = .write });
        var vtables: [sorted_most]usize = @splat(0);
        var counts: [sorted_most]u8 = @splat(0);
        var kinds: [row_most]u8 = @splat(0);
        vtables[0] = @intFromPtr(self.rows[self.now].kind.vtable.?);
        const n = for (rest, entries, 0..) |word, *entry, i| {
            if (isWeakArm(word) or entry.*.cache() != cache) break i;
            // (What a slot says that is another's by now, or nobody's, costs a place and nothing else.)
            const vtable = @as(*const usize, @ptrCast(&entry.*.instance.vtable)).*;
            const kind = for (&vtables, 0..) |*known, k| {
                if (known.* == vtable) break k;
                if (known.* != 0) continue;
                known.* = vtable;
                break k;
            } else break i;
            kinds[i] = @intCast(kind);
            counts[kind] += 1;
        } else rest.len;
        var places: [sorted_most]u8 = undefined;
        var place: u8 = 0;
        for (counts, &places) |count, *first| {
            first.* = place;
            if (count != 0 and place != 0) self.begins |= @as(u64, 1) << @intCast(at + place);
            place += count;
        }
        if (n < rest.len) self.begins |= @as(u64, 1) << @intCast(at + n);
        // (The run's own room for a look, which is none now.)
        const before: *[row_most]usize = @ptrCast(&self.objects);
        @memcpy(before[0..n], rest[0..n]);
        for (before[0..n], kinds[0..n]) |word, kind| {
            rest[places[kind]] = word;
            places[kind] += 1;
        }
    }

    /// How many objects a row has at the most: as many as a run.
    const row_most = 64;

    /// End the first of `words`, objects like the last one of the row `under_way`, while their realm has room for what they leave
    /// (`VTable.ends_row`): how many. Fewer than there are when one is not like them, or has something to end: `one` looks at it.
    /// There are `row_most` of `words` at the most, no more than there is room for.
    ///
    /// Everything that `endsPlainly` asks of an object is asked here, of each before the first of them ends: the records first, then
    /// the objects, each of which was asked for while the one before it was looked at.
    noinline fn row(self: *Run, under_way: *Row, ends_row: EndsRow, words: []const usize, comptime which: Which, innermost: u32) usize {
        const kind = under_way.kind;
        if (kind.worlds) return 0;
        const cache = self.cache.?;
        const entries: []const *Cell = @ptrCast(words);
        const objects = &self.objects;
        // One Browser's, all of them: which of its generations are of the callback under way is asked once.
        const made_since = if (which == .fresh) (if (self.queue) |queue| queue.madeSince(entries[0].instance) else null) orelse std.math.maxInt(u64) else 0;
        var count: usize = 0;
        for (words, entries) |word, *of| {
            if (isWeakArm(word)) break;
            const entry = of.*;
            if (entry.cache() != cache or !entry.waitsForItsEnd() or entry.wrapper != null) break;
            if (which == .fresh) {
                const stamp = entry.stampOfMaking();
                if (if (stamp != 0) stamp < innermost else entry.stamp.generation < made_since) break;
            }
            const instance = entry.instance;
            @prefetch(instance, .{ .rw = .write });
            objects[count] = instance;
            count += 1;
        }
        const alike = switch (kind.lines) {
            inline 1...4 => |lines| standAlike(objects[0..count], entries, kind.vtable.?, lines),
            else => |lines| standAlike(objects[0..count], entries, kind.vtable.?, lines),
        };
        const all = objects[0..alike];
        if (kind.vtable.?.ends_ahead) |ask| for (all) |instance| ask(instance);
        if (comptime builtin.mode == .debug) for (all) |instance| invariant.assert(!isRealmWindow(instance) and !engineOwns(instance), @src());
        const ended = ends_row(all, @ptrCast(entries[0..alike]), &under_way.left.keeper, self.queue);
        under_way.left.room -= @intCast(ended);
        cache.giveBackRow(entries[0..ended]);
        if (comptime builtin.mode == .debug) countRow(cache, @min(count + 1, words.len), ended);
        return ended;
    }

    /// Debug builds: how many records the rows look at, and how many objects end there.
    fn countRow(cache: *const WrapperCache, looked_at: usize, ended: usize) void {
        const record = @import("protocol_agents.zig").callbackRecordOf(cache.isolate orelse return) orelse return;
        record.read_path_counts.row_looks += looked_at;
        record.read_path_counts.row_ends += ended;
    }

    /// How many of `objects`, from the first one on, are of the interface whose vtable is `vtable` and the ones that their records
    /// `entries` were made for, whose share of the figure is gone and whose teardown has not begun.
    inline fn standAlike(objects: []const *runtime.Instance, entries: []const *Cell, vtable: *const runtime.VTable, lines: usize) usize {
        for (objects, entries[0..objects.len], 0..) |instance, entry, i| {
            // (The byte of the share is that of the object's flags.)
            if (instance.vtable != vtable or !runtime.SlabAllocator.standsAs(instance, @bitCast(entry.stamp), .{ .wrapped = true, .wrapper_collected = true })) return i;
            askForState(instance, lines);
        }
        return objects.len;
    }

    /// Whether `entry`'s object was made since the callback that began at `innermost` (`freshStampOf`).
    inline fn isFresh(self: *const Run, entry: *const Cell, innermost: u32) bool {
        const stamp = entry.stampOfMaking();
        if (stamp != 0) return stamp >= innermost;
        const queue = self.queue orelse return false;
        return queue.madeInCallback(entry.instance, entry.stamp.generation);
    }

    /// End the `at`th of `words`, before which all have ended. False, and nothing done, when it is not to end so.
    inline fn one(self: *Run, words: []const usize, at: usize, comptime which: Which, innermost: u32) bool {
        if (isWeakArm(words[at])) return false;
        const entry = @as([]const *Cell, @ptrCast(words))[at];
        const cache = entry.cache();
        if (cache != self.cache) self.enter(cache, at);
        if (!self.may_be_plain) return false;
        if (which == .fresh and !self.isFresh(entry, innermost)) return false;
        // (The record's place is written over with the next free one's.)
        const instance = entry.instance;
        // (What a slot says that is another's by now, or nobody's, costs a row and nothing else: `endsPlainly` asks for the object.)
        if (self.rows[self.now].kind.vtable) |like| if (like != instance.vtable) self.turnTo(instance.vtable);
        const under_way = &self.rows[self.now];
        if (!endsPlainly(cache, entry, &under_way.kind, self.queue)) return false;
        cache.giveBack(entry);
        under_way.left.take(cache, instance);
        return true;
    }

    /// The next object is of another interface than the last one, the one whose vtable is `vtable`: the row before this one goes on, if
    /// it is of that interface, and else one begins in its place.
    inline fn turnTo(self: *Run, vtable: *const runtime.VTable) void {
        self.turns +|= 1;
        self.another = true;
        self.now ^= 1;
        const row_of = &self.rows[self.now];
        if (row_of.kind.vtable == vtable) return;
        row_of.left.close();
        row_of.kind = .none;
    }

    /// The rows are over, `ended` of the run have ended, and `cache`'s begin.
    fn enter(self: *Run, cache: ?*WrapperCache, ended: usize) void {
        for (&self.rows) |*each| {
            each.left.close();
            each.kind = .none;
        }
        if (self.cache) |of| of.pending -= ended - self.before;
        self.before = ended;
        self.cache = cache;
        // (Its records are put in order by themselves.)
        self.sorted = false;
        self.turns = 0;
        self.may_be_plain = if (cache) |of| !of.world and !of.realm_collected else false;
    }
};

const EndsRow = std.meta.Child(@FieldType(runtime.VTable, "ends_row"));

/// What the plain ends of one realm's objects of one interface have in common.
const Kind = struct {
    vtable: ?*const runtime.VTable,
    /// The interface's `VTable.ends_plainly`; null: none of its objects ends so.
    ends: ?*const fn (*runtime.Instance, ?*DeferredTeardown) bool = null,
    /// Its `VTable.ends_row`; null: its objects leave no storage with their realm.
    ends_row: ?EndsRow = null,
    /// How many lines of memory a State's block has, with the word before it.
    lines: usize = 0,
    /// The realm's Browser has had an isolated world, where an object may have another wrapper.
    worlds: bool = false,

    /// Of no object yet.
    const none: Kind = .{ .vtable = null };

    /// Of an object that stands.
    noinline fn become(self: *Kind, instance: *const runtime.Instance) void {
        const vtable = instance.vtable;
        self.* = .{
            .vtable = vtable,
            .ends = vtable.ends_plainly,
            .ends_row = vtable.ends_row,
            .lines = linesOf(vtable),
            .worlds = protocol_worlds_mod.realmMayHaveWorlds(instance.ctx),
        };
    }

    inline fn linesOf(vtable: *const runtime.VTable) usize {
        return (vtable.state_size + @sizeOf(usize) + line - 1) / line;
    }
};

/// The word before the State of `instance`, an object that a record of a main
/// world's cache names and so no node (`Instance.engineWord`, which asks).
inline fn wordOf(instance: *const runtime.Instance) *align(1) ?*anyopaque {
    return @ptrFromInt(@intFromPtr(instance.state) - @sizeOf(usize));
}

/// The least a line of memory is on the processors Crane is built for.
const line = 64;

/// Whether a word of the queue is a weak arm's; every other one is a record's address.
inline fn isWeakArm(word: usize) bool {
    return word & 1 != 0;
}

/// Ask the processor for what the ends of the objects of `words` will read and
/// write, each address out of what was asked for before it: the records, the
/// objects' slots, their States, and what a level gives back
/// (`VTable.ends_ahead`). A page that makes tens of thousands of objects
/// between two collections used each of them last that long ago, and
/// `diedTogether` read no more of it than the record, the slot and one word.
/// One read of main memory takes as long as three or four such ends, which wait
/// for one another: a URL's reads and writes at its end were 500 cycles of the
/// 2,400 that `new URL(text)` took with it (GitHub #829).
///
/// All of a run before the first of them: what they are is a quarter of the
/// first cache. Each is a hint, and nothing is asked about an object, whose slot
/// is there to be read whoever has it: what its end asks was asked here too,
/// some objects ahead of each, and was 60 of the 230 instructions of an event's.
/// `kind` is that of the object before the first.
///
/// (Those of an interface that has an `ends_row` are asked for as they are
/// looked at, `Run.row`.)
noinline fn askAhead(words: []const usize, kind: *const Kind) void {
    const entries: []const *Cell = @ptrCast(words);
    const vtable = kind.vtable orelse return;
    askForRecords(words);
    for (words, entries) |word, *entry| if (!isWeakArm(word)) @prefetch(entry.*.instance, .{ .rw = .write });
    switch (kind.lines) {
        inline 1...6 => |n| askForStates(words, n),
        else => |n| askForStates(words, n),
    }
    if (vtable.ends_ahead) |ask| for (words, entries) |word, *entry| if (!isWeakArm(word)) {
        const instance = entry.*.instance;
        // Dead, and with nothing of its end begun: what it owns stands.
        if (!runtime.SlabAllocator.standsAs(instance, entry.*.stamp.generation, .{ .wrapped = true, .wrapper_collected = true })) continue;
        if (instance.vtable == vtable) ask(instance);
    };
}

inline fn askForRecords(words: []const usize) void {
    for (words) |word| @prefetch(@as(*allowzero const u8, @ptrFromInt(word)), .{ .rw = .write });
}

inline fn askForStates(words: []const usize, lines: usize) void {
    const entries: []const *Cell = @ptrCast(words);
    for (words, entries) |word, *entry| if (!isWeakArm(word)) askForState(entry.*.instance, lines);
}

/// The State of `instance`, in `lines` lines with the word before it.
inline fn askForState(instance: *const runtime.Instance, lines: usize) void {
    const block = @intFromPtr(instance.state) -% @sizeOf(usize);
    for (0..lines) |i| @prefetch(@as(*allowzero const u8, @ptrFromInt(block +% i * line)), .{ .rw = .write });
}

/// The same for what `WrapperCache.leaveObject` reads and writes of the objects
/// of `entries`, whose records are at hand. (The slot of one whose storage went
/// back says so: its State is not asked for there.)
inline fn askForObjects(entries: []const *Cell) void {
    for (entries) |entry| @prefetch(entry.instance, .{ .rw = .write });
    for (entries) |entry| @prefetch(@as(*allowzero const u8, @ptrFromInt(@intFromPtr(entry.instance.state) -% @sizeOf(usize))), .{ .rw = .write });
}

/// Where the objects of a row leave their storage: with their realm, for its
/// next ones of their interface (runtime.DeadObjects), or for the heap.
const Left = struct {
    torn_down: *TornDown,
    /// The agent's.
    queue: ?*DeferredTeardown,
    collection: u32,
    waiting: usize,
    /// Whether `storage` was asked for, for the row under way.
    asked: bool = false,
    storage: ?*runtime.DeadObjectStorage = null,
    /// `storage`'s, which has `room` for so many more.
    keeper: runtime.DeadObjectStorage.Keeper = undefined,
    room: u32 = 0,

    inline fn take(self: *Left, cache: *WrapperCache, instance: *runtime.Instance) void {
        if (self.room == 0) return self.takeElsewhere(cache, instance);
        self.room -= 1;
        self.keeper.keep(instance);
    }

    /// The first of a row, and each that its realm has no room for.
    noinline fn takeElsewhere(self: *Left, cache: *WrapperCache, instance: *runtime.Instance) void {
        if (!self.asked) {
            self.asked = true;
            self.find(cache, instance);
            if (self.room != 0) return self.take(cache, instance);
        }
        runtime.SlabAllocator.markTornDown(instance);
        self.torn_down.add(instance);
    }

    fn find(self: *Left, cache: *WrapperCache, instance: *runtime.Instance) void {
        const queue = self.queue orelse return;
        // A realm that left its agent's map, or is detached, makes no more.
        if (!cache.in_realm_map or cache.is_tearing_down or cache.detached_holder != null) return;
        // The record of an object whose own realm had ended before anything read it is in the cache of the realm that did (conversions.
        // instanceToV8InWorld): that one's storage is not for it, and nothing gives back what waits with an ended one (GitHub #1545).
        if (cacheOf(instance) != cache) return;
        const realms = queue.dead_objects.storageFor(queue.allocator, instance.ctx, instance.vtable, self.collection, self.waiting);
        cache.dead_objects = instance.ctx.dead_objects;
        const storage = realms orelse return;
        self.storage = storage;
        self.keeper = storage.keeper();
        self.room = self.keeper.room;
    }

    /// The row is over: what it left with its realm is the storage's from here.
    fn close(self: *Left) void {
        if (self.storage) |storage| {
            self.torn_down.ended += self.keeper.next - self.keeper.first;
            storage.kept(self.keeper);
        }
        self.storage = null;
        self.room = 0;
        self.asked = false;
    }
};

/// The agent's objects whose end had nothing to do (`endPlainly`), their
/// storage not given back yet: the heap takes a run of them under one lock
/// (SlabAllocator.freeTornDownObjects), as it takes the nodes of a dead tree
/// (dom.plain_teardown). None waits past the run of the queued finalizers it
/// ended in (`drained`), and their bytes stay in what V8 is told of the
/// agent's memory as every dead wrapper's do (v8_wrapper.cpp, "What the
/// instances behind non-node wrappers hold").
pub const TornDown = struct {
    objects: [64]*runtime.Instance = undefined,
    count: u8 = 0,
    /// How many records the next look at a row of like objects goes over at the most (`Run.endSome`): what the last one took, or
    /// twice that if it took all that it looked at. A page goes on as it did, from one run and one collection to the next.
    reach: u8 = least_reach,
    /// How many ended so since `drained` last said.
    ended: u64 = 0,

    const least_reach = 4;

    inline fn add(self: *TornDown, instance: *runtime.Instance) void {
        self.objects[self.count] = instance;
        self.count += 1;
        if (self.count == self.objects.len) self.giveBack();
    }

    noinline fn giveBack(self: *TornDown) void {
        runtime.SlabAllocator.freeTornDownObjects(self.objects[0..self.count]);
        self.ended += self.count;
        self.count = 0;
    }
};

/// A run of the agent's queued finalizers is over (v8_wrapper.cpp
/// `drainFinalizers`, v8_Isolate_RunFreshFinalizers): what ended plainly in
/// it gives its storage back. Answers how many did (`plain_object_ends`).
fn drained(data: ?*anyopaque) callconv(.c) u64 {
    const caches: *Caches = @ptrCast(@alignCast(data orelse return 0));
    const record = recordOfCaches(caches);
    const torn_down = &record.teardown_holds.torn_down;
    if (torn_down.count != 0) torn_down.giveBack();
    if (record.deferred_teardown) |queue| queue.dead_objects.close();
    const ended = torn_down.ended;
    torn_down.ended = 0;
    return ended;
}

/// The end of `entry`'s object when it has nothing to end
/// (runtime.VTable.ends_plainly: an Event nothing was dispatched at): its
/// slot reads freed from here, its storage goes back to the heap with the others
/// of this safe point (`TornDown`), and the record goes to its pool. False, and
/// nothing done, for whatever there is more to - `finalizeEntry` asks each
/// question by itself, and this asks the same ones:
/// - the record is its object's, dead by a collection and nothing else: no
///   hold's, no box, not replaced, not another world's;
/// - the object is still the one it was made for, no teardown of it has
///   begun, and script has no newer wrapper of it, here or in another world;
/// - its realm was not collected before it ended (`WrapperCache.realm_collected`);
/// - no realm's coordinated teardown is under way, whose later phases read
///   what it frees.
/// A Window, a document and a node are no types that end so.
fn endPlainly(cache: *WrapperCache, entry: *Cell, torn_down: *TornDown) bool {
    if (cache.world or cache.realm_collected or runtime.cleanup_coordinator.isContextTearingDown()) return false;
    const instance = entry.instance;
    var kind: Kind = .none;
    if (!endsPlainly(cache, entry, &kind, null)) return false;
    cache.pending -= 1;
    cache.giveBack(entry);
    runtime.SlabAllocator.markTornDown(instance);
    torn_down.add(instance);
    return true;
}

/// Whether the object of `entry` has nothing to end, and then it has let go of
/// what it held (`endPlainly`, whose record is `cache`'s and may be a plain one,
/// with no realm's teardown under way): what is left of it is its storage, and
/// of the record its place. `kind` is what the cache's object before it had in
/// common with its like, and is this one's from here. The last hold of a node
/// that it lets go of is `queue`'s to end when the run is over; null for an
/// object that ends alone.
inline fn endsPlainly(cache: *WrapperCache, entry: *Cell, kind: *Kind, queue: ?*DeferredTeardown) bool {
    if (!entry.waitsForItsEnd()) return false;
    const instance = entry.instance;
    if (!runtime.SlabAllocator.standsAs(instance, entry.stamp.generation, .{ .wrapped = true, .wrapper_collected = true })) return false;
    entry.leaveAtLast();
    if (instance.vtable != kind.vtable) kind.become(instance);
    const ends = kind.ends orelse return false;
    if (wordOf(instance).* != null) return false;
    if (kind.worlds and wrappedElsewhere(instance, cache)) return false;
    if (!ends(instance, queue)) return false;
    if (comptime builtin.mode == std.builtin.OptimizeMode.Debug) auditPlainEnd(entry);
    // A collection emptied the record's handle and took its share of the
    // figure (`died`): there is nothing of it but its place.
    invariant.assert(entry.wrapper == null and entry.stamp.held == 0, @src());
    return true;
}

/// Debug builds: the destruction chain of an object about to be freed without
/// it gives no block back.
fn auditPlainEnd(entry: *Cell) void {
    const instance = entry.instance;
    invariant.assert(!isRealmWindow(instance) and !engineOwns(instance), @src());
    runtime.auditPlainEnd(instance);
}

/// The stamp of the object a queued finalizer is for, for the agent's safe
/// point inside a callback (finalizer_safe_point.zig): the constructor's
/// (`Cell.fresh`) when a script-called constructor made it; otherwise the
/// one its slab generation earns against the callbacks on the stack
/// (DeferredTeardown.freshSerialOf, lane mem1: whatever made it - a factory
/// method, the DOM's own algorithms - an object made inside the innermost
/// callback is fresh for it). The record's own generation is asked, the
/// instance's when it was wrapped, never its slot's now: a slot freed and
/// reissued reads another object's. 0 - never fresh - for a finalizer that
/// is not a wrapper cache record's (an observable array's, an asynchronous
/// iterator's, a promise reaction's), and for a realm whose agent has no
/// queue. `data` is what the finalizer was queued with; it has not been
/// cancelled (the caller checked). The agent's isolate is entered (the
/// queue's fresh steps), as `deferredQueue` needs.
pub fn freshStampOf(finalize: v8.WeakCallbackFn, data: ?*anyopaque) u32 {
    if (finalize != &finalizeCollected) return 0;
    const entry: *const Cell = @ptrCast(@alignCast(data orelse return 0));
    const stamp = entry.stampOfMaking();
    if (stamp != 0) return stamp;
    const queue = entry.cache().deferredQueue() orelse return 0;
    return queue.freshSerialOf(runtime.SlabAllocator.ownerOf(entry.instance), entry.stamp.generation);
}

/// v8_Isolate_TakeQueuedFinalizers' two callbacks for a cache's end: the
/// queued finalizers of `context`'s own records leave the agent's queue
/// uncalled - the cache then finalizes, or drops, each record itself
/// (`WrapperCache.finalizePending`, `orphanPending`), by walking its pool.
fn belongsToCache(data: ?*anyopaque, context: ?*anyopaque) callconv(.c) bool {
    const entry: *const Cell = @ptrCast(@alignCast(data orelse return false));
    return @as(?*anyopaque, @ptrCast(entry.cache())) == context;
}
fn takenOffQueue(_: ?*anyopaque, _: ?*anyopaque) callconv(.c) void {}

/// An agent's holds on the teardowns of its collected platform objects
/// (engine.deferTeardowns / resumeTeardowns), kept on its agent record
/// (protocol_agents.teardownHoldsOf). The collections a hold spans still run
/// and still unlink what they collect; `finalizeCollected` only flags the
/// entry and lists it here, and the resume that ends the last hold runs
/// `finalizeEntry` for each. Read and written on the agent's thread only.
pub const TeardownHolds = struct {
    /// Holds in progress, nested: teardowns wait while any remains - and,
    /// in Debug builds, the adapter refuses to run script
    /// (protocol.forbidScriptInHold).
    count: u32 = 0,
    /// The agent's allocator (`AgentRecord.allocator`), from the Browser's
    /// heap: given by createAgent, with no default and no fallback - an
    /// allocation here never leaves the agent's heap (audit report-B L3).
    allocator: std.mem.Allocator,
    /// The entries waiting, each still on its cache's pending list and
    /// flagged `teardown_deferred`. OWNED storage; the entries are their caches'.
    deferred: std.ArrayListUnmanaged(*Cell) = .empty,
    /// The other end of the same objects: torn down already, their storage
    /// not given back yet.
    torn_down: TornDown = .{},

    fn alloc(self: *const TeardownHolds) std.mem.Allocator {
        return self.allocator;
    }

    /// List `entry` to wait, and flag it; false - tear it down now - when
    /// there is no memory to list it.
    fn wait(self: *TeardownHolds, entry: *Cell) bool {
        self.deferred.append(self.alloc(), entry) catch return false;
        entry.bits.teardown_deferred = true;
        return true;
    }

    /// `entry` is torn down or dropped some other way while it waits - its
    /// cache's end: it leaves the list.
    fn forget(self: *TeardownHolds, entry: *Cell) void {
        entry.bits.teardown_deferred = false;
        const index = std.mem.indexOfScalar(*Cell, self.deferred.items, entry) orelse return;
        _ = self.deferred.swapRemove(index);
    }

    /// Entries waiting for the last resume (tests, diagnostics).
    pub fn deferredCount(self: *const TeardownHolds) usize {
        return self.deferred.items.len;
    }

    pub fn deinit(self: *TeardownHolds) void {
        invariant.assert(self.torn_down.count == 0, @src());
        self.deferred.deinit(self.alloc());
        self.deferred = .empty;
        self.count = 0;
    }

    /// Whether a hold is in progress: teardowns wait, and in Debug builds
    /// the adapter's script-running operations refuse (tests).
    pub fn forbidsScript(self: *const TeardownHolds) bool {
        return self.count != 0;
    }

    /// The agent's record is going (protocol_agents.forgetAgent): no cache
    /// of the agent (`caches`, its live ones) may read these holds again;
    /// one that does holds nothing from now on.
    pub fn forgetCaches(self: *TeardownHolds, caches: *const Caches) void {
        for (caches.items) |cache| {
            if (cache.holds == self) cache.holds = null;
        }
    }
};

/// The holds of `realm`'s agent, through the realm's wrapper cache, which
/// keeps the answer: null for a realm with no engine behind it, or of an
/// isolate createAgent did not make. A realm that waits for its context has no
/// cache, and may have one when the hold that begins now ends.
fn holdsOfRealm(realm: runtime.Context) ?*TeardownHolds {
    const agent = realm.agent orelse return null;
    if (realm.waitsForEngine()) return @import("protocol_agents.zig").teardownHoldsOf(agent);
    const storage = realm.getV8WrapperCacheStorage() orelse return null;
    const cache: *WrapperCache = @ptrCast(@alignCast(storage));
    return cache.teardownHoldsOf(@import("waiting_agent.zig").existingIsolate(agent) orelse return null);
}

/// engine.deferTeardowns: one more hold on `realm`'s agent.
pub fn deferTeardowns(realm: runtime.Context) void {
    const holds = holdsOfRealm(realm) orelse return;
    holds.count += 1;
}

/// Whether `realm`'s agent holds its teardowns now: the Debug check of the
/// adapter's script-running operations (protocol.forbidScriptInHold).
pub fn teardownsHeldInRealm(realm: runtime.Context) bool {
    const holds = holdsOfRealm(realm) orelse return false;
    return holds.count != 0;
}

/// engine.resumeTeardowns: end one hold; the last runs what waited.
pub fn resumeTeardowns(realm: runtime.Context) void {
    const holds = holdsOfRealm(realm) orelse return;
    if (holds.count == 0) {
        if (builtin.mode == std.builtin.OptimizeMode.Debug) log.err("resumeTeardowns with no deferTeardowns left to end: a walk released a hold it did not take", .{});
        return;
    }
    holds.count -= 1;
    if (holds.count != 0) return;
    runDeferredTeardowns(holds);
    // And the node wrappers' releases the hold kept waiting.
    if (realm.agent) |agent| if (@import("waiting_agent.zig").existingIsolate(agent)) |isolate| node_wrappers.drainOf(isolate);
}

/// The last hold has ended: tear down every entry it kept waiting. One at a
/// time, taking the next from the list afresh each time and never holding a
/// slice of it or of a pending list across `finalizeEntry`: a teardown may
/// allocate, start a collection, and that collection's own teardowns -
/// unheld now - edit the pending lists at once; a teardown that walks a
/// document's live ranges takes and ends a hold of its own, whose resume
/// runs this loop too.
fn runDeferredTeardowns(holds: *TeardownHolds) void {
    while (holds.count == 0) {
        const entry = holds.deferred.pop() orelse return;
        entry.bits.teardown_deferred = false;
        finalizeEntry(entry);
    }
}

/// The teardown of a collected record: free its instance unless something
/// still owns it, then the record. Run by the finalizer, or by the cache's
/// end for one whose finalizer has not run yet. (A counted instance - a node
/// - is never here: its wrapper is its agent's, node_wrappers.zig.)
fn finalizeEntry(entry: *Cell) void {
    const cache = entry.cache();
    // Waiting for a hold's end (engine.deferTeardowns) and torn down another
    // way first - its cache's end: it leaves the agent's list.
    if (entry.bits.teardown_deferred) {
        if (cache.holds) |holds| holds.forget(entry) else entry.bits.teardown_deferred = false;
    }
    const instance = entry.instance;
    entry.leaveAtLast();

    // An isolated world's wrapper of a node (`Bits.world_counted`): its
    // reference goes with the record (`freeCell`), and nothing of the node is
    // torn down here - its counts decide, as for the main world's wrapper.
    if (entry.bits.world_counted) return cache.freeCell(entry);

    // Replaced or removed before it was collected: nothing of the instance
    // is this record's.
    if (entry.bits.stale) return cache.freeCell(entry);

    // The SlabAllocator can reuse instance addresses: an instance freed
    // since (its own teardown, or the realm's end) and its slot reissued is
    // not this record's to free.
    if (slotReissued(entry)) {
        log.debug("[finalizeEntry] INSTANCE REUSED: instance={*} - generation mismatch, skipping cleanup", .{instance});
        return cache.freeCell(entry);
    }

    // Wrapped again since the collection - script reached the instance
    // through something the host holds, and a new wrapper was made: that
    // wrapper owns it now. Blink's second pass dropped only the collected
    // wrapper's reference for the same reason.
    if (cache.recordOf(instance)) |current| {
        if (current.stamp.generation == entry.stamp.generation) return cache.freeCell(entry);
    }

    // If the CleanupCoordinator is handling teardown, type-specific cleanup
    // must still happen for an instance nothing has cleaned up yet - unless
    // another realm still wraps it.
    //
    // The wrapper finalized here was the last engine object of an instance
    // no other realm wraps, so nothing in script reaches the instance any
    // more (lane pageretention1). One its owner already tore down hands its
    // storage to the teardown, which returns it after its last phase; one
    // still to be torn down is marked released, so that its teardown returns
    // its storage the same way.
    if (runtime.cleanup_coordinator.isContextTearingDown()) {
        const started = runtime.instance_lifecycle.isCleanupStarted(instance);
        const elsewhere = wrappedElsewhere(instance, cache);
        // Never a realm's Window: its realm's end frees it, whatever
        // collection took its global first - a detached frame's realm the
        // collector takes while another realm's teardown is under way
        // (lane winslot1's E10, tests/v8/window_finalized_in_teardown_test.zig).
        // Until lane wrap1 b3 nothing here said so: that test's Window
        // carried a vtable of the test's own, which the entry's vtable
        // comparison took for a reissued slot.
        if (isRealmWindow(instance)) return cache.freeCell(entry);
        if (!started and !elsewhere) {
            runtime.gc.onObjectFreed(instance);
        } else if (!elsewhere) {
            if (!started) {
                runtime.instance_lifecycle.markWrapperGone(instance);
            } else if (runtime.instance_lifecycle.isCleanedUp(instance)) {
                runtime.cleanup_coordinator.deferStorageRelease(instance, entry.stamp.generation);
            }
        }
        return cache.freeCell(entry);
    }

    // Already being cleaned up (its own teardown ran): free the storage a
    // completed cleanup left.
    if (runtime.instance_lifecycle.isCleanupStarted(instance)) {
        if (runtime.instance_lifecycle.isCleanedUp(instance)) runtime.gc.releaseStorage(instance);
        return cache.freeCell(entry);
    }

    // An instance the ENGINE still owns is not freed when JS drops its
    // wrapper: a node in a tree is its tree's, a template's contents its
    // template's, a document with a default view its browsing context's
    // (`engineOwns`). Only the wrapper goes; a later wrap makes a fresh one. A realm's Window is freed
    // by its realm's end, never by its wrapper's death.
    if (isRealmWindow(instance) or engineOwns(instance)) {
        log.debug("[finalizeEntry] ENGINE-OWNED: instance={*} - wrapper released, instance kept", .{instance});
        // [wrap_tracking]: this was the instance's last engine object - no
        // other realm's cache wraps it, and it is no realm's global - so
        // nothing in script reaches it now, and the host's teardown of it may
        // return its storage (instance_lifecycle.provablyUnwrapped; lane
        // pageretention1). WebKit: the wrapper's `Ref` to its object goes
        // with the wrapper (JSDOMWrapper::m_wrapped).
        if (!isRealmWindow(instance) and !wrappedElsewhere(instance, cache))
            runtime.instance_lifecycle.markWrapperGone(instance);
        return cache.freeCell(entry);
    }

    // Another realm's cache still wraps this instance: only this realm's
    // wrapper goes. See `Caches`.
    if (wrappedElsewhere(instance, cache)) return cache.freeCell(entry);

    // The type's deinit (e.g., Response.deinit frees headers, body, URL
    // list), which returns the Instance to the SlabAllocator - engine calls
    // allowed: it may release the values it holds. The record goes after it:
    // a teardown can collect, and the weak processing skips a record that is
    // still marked collected.
    runtime.gc.onObjectFreed(instance);
    cache.freeCell(entry);
}

const DeferredTeardown = runtime.gc.DeferredTeardown;

/// V8 Wrapper Identity Cache
///
/// Per-context cache maintaining 1:1 mapping between Zig instances and V8 wrappers.
pub const WrapperCache = struct {
    /// An isolated world's records by instance; empty in a main world's realm,
    /// whose records their objects name (`recordOf`).
    world_records: WorldRecords = .{},

    /// How many of the pool's records are their instances' now
    /// (`Cell.Bits.listed`).
    listed: usize = 0,

    /// Walks in progress that call out of this file and read a map of this
    /// cache (`beginWalk`), nested. A rehash moves the map's slots, so an
    /// insert made while one is reading them does not rehash; the guard keeps
    /// counting, and the first insert after the walk does it.
    walks: u32 = 0,

    /// Allocator for cache entries
    allocator: std.mem.Allocator,

    /// Flag indicating the cache is being torn down.
    /// When true, markAsCleanedUp becomes a no-op to prevent
    /// re-entrant access during deinit iteration.
    is_tearing_down: bool = false,

    /// V8 Context (unused currently, kept for future extensions)
    context: *v8.Context,

    /// An isolated world realm's cache (protocol_worlds.zig): it keeps NODE
    /// wrappers too - the world's, beside the node's own slot, which is the
    /// main world's (Blink's DOMDataStore of a non-main world) - each record
    /// holding a counted reference on its node (`Bits.world_counted`). Set
    /// once, when the world realm is made, before its first wrap.
    world: bool = false,

    /// The main world's realm whose Window an isolated world's realm wraps, of
    /// that realm's cache while its agent's worlds have it
    /// (protocol_worlds.zig `mainRealmOf`); null for any other. BORROWED: a
    /// world's realm ends before it.
    world_main: ?runtime.Context = null,

    /// The isolated worlds of the agent, while this cache's realm is one of a
    /// page that has a world realm - the page's main realm, or a world's
    /// (protocol_worlds.zig `worldsAround`): where else its objects may have
    /// wrappers. BORROWED from the agent's record; a main realm's goes with
    /// the last of its world realms, all of which end before it.
    page_worlds: ?*protocol_worlds_mod.AgentWorlds = null,

    /// The realm's cached `document` (lane docfast1: Window's cached
    /// accessor) could not be pointed at its Window's Document - the wrapper
    /// could not be made, for want of memory - so the next entry into any
    /// realm of its agent tries again (realm_entry.enter, protocol_realms
    /// `refreshStaleDocuments`): the agent's count of such realms, which this
    /// cache adds one to while it is stale (AgentRecord.stale_document_caches,
    /// which outlives every realm of the agent); null while it is not.
    document_cache_stale: ?*u32 = null,

    /// A Window realm's constant objects are on its global object
    /// (protocol_realms.keepWindowObjects).
    window_objects_kept: bool = false,

    /// Whether this cache is on its agent's live caches (`peers`).
    registered: bool = false,

    /// Whether this cache's realm is in its agent's realm map
    /// (context_manager `Realms.contexts`): set as the realm's entry goes in,
    /// cleared the moment removeContextByKey takes it out - before the
    /// realm's teardown, which dismantles this cache. While it is set, a wrap
    /// of an object of this realm reads this cache straight from the
    /// object's realm (template_registry.wrapInstanceAsV8Object) instead of
    /// asking the context manager for it (lane gebn1, GitHub #595).
    in_realm_map: bool = false,
    /// Test builds only: the wraps that read this cache straight from their
    /// object's realm (`in_realm_map`), for the test that the path engaged
    /// (tests/v8/gebn1_wrap_realm_test.zig). No byte of a release build.
    direct_reads_for_test: if (builtin.is_test) u64 else void = if (builtin.is_test) 0 else {},
    /// Tests: how often the long way of a wrap found that a node of the realm has its wrapper
    /// (template_registry.wrapInstanceAsV8Object).
    nodes_met_for_test: if (builtin.is_test) u64 else void = if (builtin.is_test) 0 else {},
    /// The realm's node interfaces whose next wrapper is one entry into the
    /// engine (plain_node_wrap.zig): open from the first one wrapped here
    /// until the realm leaves its agent's map or is detached.
    plain: @import("plain_node_wrap.zig").Table = .{},
    /// The same of an isolated world's realm (world_node_wrap.zig).
    world_nodes: @import("world_node_wrap.zig").Table = .{},
    /// The realm's prepared objects of the kinds with no instance
    /// (held_objects.zig): open and closed as `plain` is.
    held: @import("held_objects.zig").Prepared = .{},
    /// The instances that stand for the realm's objects with no state
    /// (stateless_objects.zig). OWNED until the cache ends.
    stateless: @import("stateless_objects.zig").Instances = .{},
    /// The same of its interfaces whose objects are no nodes
    /// (plain_object_wrap.zig).
    plain_objects: @import("plain_object_wrap.zig").Table = .{},
    /// The storage of the realm's dead objects that are no nodes, for its
    /// next ones (runtime.DeadObjects; `Left`). OWNED: `plain_object_wrap.
    /// close` ends it, when the realm leaves its agent's map or is detached.
    dead_objects: ?*runtime.DeadObjects = null,
    /// Its agent's live caches (`Caches`, on the agent's record), which it
    /// joined at its first `set`; null until then, and once its agent ended.
    peers: ?*Caches = null,

    /// Pending-activity holds placed before the instance was wrapped
    /// (`holdForPendingActivity`), by slab generation so a reissued address
    /// does not inherit one. `set` moves a hold onto the new wrapper's entry.
    pending_before_wrap: address_map.AddressHashMapUnmanaged(*runtime.Instance, PendingBeforeWrap) = .empty,
    /// Bounds `pending_before_wrap`'s tombstones: every object kept before
    /// script sees it is a key the map never saw, removed when its wrapper
    /// is made, so the map never grew (a 1,069-file runner sample: starved
    /// in 151 of 2,432 samples). Gated on `walks` as `guard` is; nothing
    /// iterates this map but the cache's end.
    pending_guard: tombstones.TombstoneGuard = .{},

    /// Releases of pending activity with no keep left to end
    /// (`releasePendingActivity`): an owner that released what it did not
    /// keep. Zero when every owner balances its keeps.
    unmatched_releases: usize = 0,
    /// Tests that make an unmatched release on purpose, to pin that one is
    /// still reported: that many are counted in `unmatched_releases` without
    /// the error log, which would fail the test (tests/v8/
    /// wrap456_collected_realm_keep_test.zig). A test build's field only
    /// ([ruling wrap456-2]): no byte of a release build's cache, nor of its
    /// code, changes for it.
    unmatched_expected_for_test: if (builtin.is_test) u32 else void = if (builtin.is_test) 0 else {},

    /// Edges `traceChild` drew from an owner script had not seen yet
    /// (protocol_tracing.zig): each child's wrapper held strongly here until
    /// the owner's wrapper is made - `set` draws the edges on it - or this
    /// realm ends. By slab generation, so an owner freed unwrapped and its
    /// address reissued leaves nothing to a newcomer.
    edges_before_wrap: address_map.AddressHashMapUnmanaged(*runtime.Instance, DeferredEdges) = .empty,
    /// Bounds `edges_before_wrap`'s tombstones: every owner that traces a
    /// child before script sees it is a key the map never saw, removed when
    /// its wrapper is made or its edges are pruned (a 1,069-file runner
    /// sample: capacity 16,384 with 73 slots free, 1,338 of 14,167 samples
    /// starved). Gated on `walks` as `guard` is: `detach` walks this map
    /// inside one, and `pruneDeferredEdges` finishes its walk before
    /// `deferEdge` inserts. A `*DeferredEdges` is read and written only
    /// between an insert and the next.
    edges_guard: tombstones.TombstoneGuard = .{},

    /// Unwrapped owners whose TracedHold values must survive full collections
    /// until they receive a wrapper (`noteUnwrappedTracedOwner`, lane rc9):
    /// traced during every full collection's atomic pause (`traceUnwrapped`),
    /// and removed on first wrap or unwrapped teardown.
    unwrapped_traced_owners: UnwrappedOwners = .{},

    /// Past `small_deferred_map` owners, `deferEdge` prunes dead owners'
    /// edges only once the map has grown to this many - then to twice what
    /// the prune left. Pruning on every call walked the whole map each time: a
    /// page whose owners stay unwrapped and alive - every testharness Test
    /// keeps an AbortController whose signal script never reads, and aborts it
    /// at cleanup, keeping the reason (traceValue) - paid O(n) per edge, and
    /// 8,000 test() calls took 1.5 s instead of 0.3 s.
    prune_watermark: usize = small_deferred_map,

    /// Its realm is detached (`detach`): the realm's retained store - which
    /// its global object keeps through its GlobalAnchor - as a WEAK handle
    /// the cache owns, empty once collected. Every wrapper that would be held
    /// strongly is kept by an edge from it instead, for as long as it would
    /// be held (`syncEntry`).
    detached_holder: ?*v8.Value = null,

    /// The collector took this cache's realm - a detached realm nothing of
    /// script reached any more (protocol_realms.realmCollected) - and the
    /// realm's end, a task that queues, has not run yet. Until it has, the
    /// realm's Window and its tree are still allocated, and native code can
    /// still reach them through a weak reference (an address and a slab
    /// generation: the embedder's pointer was over one of its elements). The
    /// Window names the objects it made by plain pointers - its Performance,
    /// its Navigator, its Storage objects, each kept alive by a traced edge
    /// from the global object - and the same collection took their wrappers.
    /// So their teardown waits for the realm's end (`finalizeCollected`),
    /// which frees them after the Window, in its own order, as it does for
    /// a realm that ends without having been collected. Freed at the safe
    /// point instead, the Window named freed objects for that while: an
    /// event made in the realm read its Performance for its timestamp - a
    /// segmentation fault in 3 of 96 WPT runner processes
    /// (tests/html/tl1_collected_realm_window_test.zig). Blink has no such
    /// state: a window's Performance is traced from the window, so it lives
    /// exactly as long as the window does - LocalDOMWindow::Trace
    /// (core/frame/local_dom_window.cc) traces its supplements
    /// (Supplementable<LocalDOMWindow>::Trace), and the supplement that
    /// holds the Performance traces it (core/timing/global_performance.cc,
    /// GlobalPerformanceImpl::Trace: `visitor->Trace(performance_)`; read at
    /// chromium main, 2026-11-15). Its pending-activity keeps ended with its
    /// records: a keep or release from here on is a no-op (`endedWithRealm`).
    realm_collected: bool = false,

    /// The pool the records are issued from (`allocCell`): its chunks, newest
    /// first, and those of them that have a free record. A chunk is the
    /// cache's allocator's; it goes back when its last record is freed
    /// (`freeCell`), and whatever is left at the cache's end.
    chunks: ?*Chunk = null,
    partial: ?*Chunk = null,
    /// Those of them a young collection looks at (`sweepReset`): in each a
    /// record got a weak handle since the third collection before the next.
    young: ?*Chunk = null,
    /// The agent's names for the records of its young objects, with `peers`:
    /// null in an isolated world's realm, and where no object is young
    /// (young_objects.zig).
    names: ?*young_objects.Names = null,
    /// One more than the collections this cache has seen end.
    collections: u64 = 1,
    /// How many chunks the pool holds.
    chunk_count: usize = 0,
    /// Walks over `chunks` under way that free records (`finalizePending`,
    /// `orphanPending`): while one runs no chunk is given back - the walk
    /// stands on one - and the empty ones go when the last walk ends.
    pool_walks: u32 = 0,
    pool_release_owed: bool = false,
    /// Chunks with no record in use, linked by `partial_next` and on none of
    /// the lists above: the next `addChunk` takes one. A page that makes and
    /// drops a hundred thousand objects between two collections took four
    /// thousand chunks from the allocator and gave them back, each written
    /// anew: 23 of the 2,550 instructions of an event. As many wait as the
    /// pool took between the last two collections (`turnOver`), and none once
    /// the page is at rest or the host asks for memory (`letGoOfEmpties`).
    empties: ?*Chunk = null,
    empty_count: u32 = 0,
    empty_most: u32 = 0,
    /// How many chunks the pool took since the last collection.
    chunks_taken: u32 = 0,
    /// Tests of a wrap that runs out of memory: the next record comes from a
    /// new chunk whatever the pool has free (`takeFreeRecordsForTest`).
    pool_grows_for_test: bool = false,
    /// Debug builds: how often the engine was asked whether an object of this
    /// cache's realm has a wrapper and looked for one (protocol.hasWrapper,
    /// `countSearch`; GitHub #2653).
    searches: if (builtin.mode == .debug) u64 else void = if (builtin.mode == .debug) 0 else {},

    /// Records whose wrapper a collection took and whose finalizer has not
    /// run (`died` -> `finalizeCollected`): each is out of the map, flagged
    /// `collected`, and on its agent's finalizer queue or its teardown
    /// holds. The cache's end finalizes what still waits (`finalizePending`):
    /// a finalizer its agent's safe points never reached does not run on a
    /// freed pool.
    pending: usize = 0,
    /// Every record a collection ever took, and how many of them were taken
    /// off the agent's queue the last time the cache emptied it of its own
    /// (`takePendingOffQueue`).
    deaths: usize = 0,

    /// Weak-handle records whose share a collection took out of the agent's
    /// figure while their wrapper lived (`heldAgain`): expected 0, logged at
    /// the cache's end when it is not, and read by tests and diagnostics
    /// (`liveMispredictionCount`).
    mispredicted: usize = 0,
    deaths_taken: usize = 0,
    /// Shares of the figure that moved after the wrap (`storageChanged`,
    /// `liveToldAgainCount`).
    told_again: usize = 0,

    /// The realm's isolate, from the first `set`; null before.
    isolate: ?*v8.Isolate = null,
    /// Whether this cache may hold a wrapper by an anchored record: it is on
    /// its agent's live caches and the agent's collections ask them
    /// (`register`). Otherwise every record is boxed.
    anchors: bool = false,

    /// What this realm's end finalizes that no wrapper owns: its promise
    /// reactions that have not run and its asynchronous iterators still
    /// alive (realm_finalizers.zig). The realm's end drains it before the
    /// realm's objects are torn down (context_manager.removeContextByKey);
    /// the cache's own end drains what is left.
    finalizers: realm_finalizers.List = .{},
    /// How many of `finalizers` are the agent's inspector's registrations of
    /// this realm (protocol_inspector `Registered`: contextCreated, and not
    /// forgotten): kept by protocol_inspector as each joins and leaves, so
    /// whether a realm is known to the inspector is read here, on the realm,
    /// with no lock - the agent registry's (protocol_agents.recordOf) costs
    /// about 127 ns, paid on every unhandled rejection of a Browser with no
    /// session, and on every console call and reported exception, before
    /// (lane tpc). At most one in practice: a realm is
    /// registered once, in one group.
    inspector_registrations: u32 = 0,
    /// How many times protocol_inspector went past that check to find the
    /// agent's inspector - for a rejection's stack, a console call, a
    /// reported exception (`mayBeRegistered`; tests read it:
    /// tests/v8/inspector_bridge_test.zig).
    inspector_lookups: u64 = 0,

    /// The agent's deferred teardown queue (engine.AgentOptions.
    /// deferred_teardown), looked up by the first collected node this cache
    /// queues (`deferredQueue`); null before, or when the agent has none.
    /// Every item this cache queued is drained by this realm's end.
    deferred: ?*DeferredTeardown = null,
    deferred_looked_up: bool = false,

    /// The agent's teardown holds (engine.deferTeardowns), looked up by this
    /// cache's first finalizer (`teardownHolds`); null before, or for an
    /// isolate createAgent did not make. The agent outlives its realms'
    /// caches.
    holds: ?*TeardownHolds = null,
    holds_looked_up: bool = false,

    const Self = @This();

    /// Pending activity kept on an instance script has not seen yet.
    pub const PendingBeforeWrap = struct { generation: u64, count: u32 };

    /// A release of pending activity found no keep to end.
    fn unmatchedRelease(self: *Self, instance: *runtime.Instance) void {
        self.unmatched_releases += 1;
        if (comptime builtin.is_test) {
            if (self.unmatched_expected_for_test != 0) {
                self.unmatched_expected_for_test -= 1;
                return;
            }
        }
        if (builtin.mode == std.builtin.OptimizeMode.Debug) log.err("releasePlatformObject on {s} {*} with no keepPlatformObjectAlive left to end: an owner released what it did not keep", .{ instance.vtable.name, instance });
    }

    /// The queue a collected node of this realm goes to: its agent's - the
    /// isolate collecting, entered in a weak callback.
    fn deferredQueue(self: *Self) ?*DeferredTeardown {
        if (!self.deferred_looked_up) {
            // Looked up only with the realm's isolate entered: a lookup made
            // without one answers nothing and is not remembered (the realm's
            // end asks too, refcount step 7, and a remembered null would make
            // every later finalizer take the queue-less path).
            const isolate = v8.v8_Isolate_GetCurrent() orelse return null;
            self.deferred_looked_up = true;
            self.deferred = @import("protocol_agents.zig").deferredTeardownOf(isolate);
        }
        return self.deferred;
    }

    /// The holds on this realm's agent's teardowns, from a finalizer: the
    /// isolate that collected is entered, as `deferredQueue` finds it.
    fn teardownHolds(self: *Self) ?*TeardownHolds {
        if (self.holds_looked_up) return self.holds;
        const isolate = v8.v8_Isolate_GetCurrent() orelse return null;
        return self.teardownHoldsOf(isolate);
    }

    /// The holds of `isolate`'s agent - this realm's - looked up once.
    fn teardownHoldsOf(self: *Self, isolate: *v8.Isolate) ?*TeardownHolds {
        if (!self.holds_looked_up) {
            self.holds_looked_up = true;
            self.holds = @import("protocol_agents.zig").teardownHoldsOf(isolate);
        }
        return self.holds;
    }

    /// This realm is ending: tear down every node it queued, now, before
    /// anything of the realm goes - what the finalizer would have done had
    /// the teardown not been deferred.
    pub fn drainDeferred(self: *Self) void {
        const queue = self.deferred orelse return;
        queue.drainOwner(self);
    }

    /// This cache's realm, `realm`, ends: the garbage trees the counts queued
    /// under it (dom.refcount_teardown, refcount step 7) are freed now, while
    /// everything of the realm lives - before its coordinated teardown. The
    /// isolate is entered (the realm's end runs inside it).
    pub fn drainRealmGarbage(self: *Self, realm: runtime.Context) void {
        const queue = self.deferredQueue() orelse return;
        @import("dom").refcount_teardown.drainRealm(queue, realm);
    }

    /// Nodes this realm queued and the queue has not freed yet (tests).
    pub fn deferredCount(self: *const Self) usize {
        const queue = self.deferred orelse return 0;
        var count: usize = 0;
        for ([_]*const DeferredTeardown.Row{ &queue.items, &queue.left }) |row| {
            var at = row.head;
            while (at) |item| : (at = item.next) {
                if (item.owner == @as(?*const anyopaque, self)) count += 1;
            }
        }
        return count;
    }

    /// A walk over one of this cache's maps that calls out of this file
    /// begins: until the matching `endWalk` nothing is inserted with a rehash,
    /// so the slots the walk's iterator reads stay where they are.
    fn beginWalk(self: *Self) void {
        self.walks += 1;
    }

    fn endWalk(self: *Self) void {
        invariant.assert(self.walks != 0, @src());
        self.walks -= 1;
    }

    /// This cache's record of `instance`'s wrapper, or null when it has none:
    /// the object's own word in the main world, whatever realm's cache is
    /// asked - an object has one main-world wrapper - and a world realm's
    /// table in an isolated one.
    pub inline fn recordOf(self: *const Self, instance: *runtime.Instance) ?*Cell {
        if (self.world) return self.world_records.get(instance);
        return mainRecordOf(instance);
    }

    /// `entry` is its instance's record from here: it has none in this world.
    /// (A world's table has room: `set` reserved it.)
    fn list(self: *Self, entry: *Cell) void {
        invariant.assert(!entry.bits.listed, @src());
        if (self.world) self.world_records.put(entry) else entry.instance.engineWord().* = entry;
        entry.bits.listed = true;
        self.listed += 1;
    }

    /// `entry`, a record `takeCell` gave for an object with no wrapper, holds one now, made with its anchor and told to the collector's schedule
    /// in one entry, which wrote what the record says of it (plain_object_wrap.zig): the object names its record, and the cache counts it.
    pub inline fn tookPlain(self: *Self, entry: *Cell, comptime weak: bool) void {
        // (An isolated world's wrapper is made the long way.)
        if (comptime builtin.mode == .debug) invariant.assert(!self.world and entry.bits == newPlainBits(weak, entry.bits.lone), @src());
        if (weak) self.mayBeReset(entry);
        entry.instance.engineWord().* = entry;
        self.listed += 1;
    }

    /// What `Cell.bits` of a record says that a plain wrapper was just made for: by a weak handle, which names the wrapper's anchor, when
    /// `weak`, and by a traced reference otherwise. `lone`: `Cell.Bits.lone`.
    pub fn newPlainBits(weak: bool, lone: bool) Cell.Bits {
        return .{ .in_use = true, .listed = true, .weak_handle = weak, .names_anchor = weak, .lone = lone };
    }

    /// Whether the first wrapper of `instance`, an object of this realm, has more to do than hold it: something waited for it -
    /// a keep, an edge - or it is to be tied to the wrapper the object has in another world. `setConstructed` does each. Not
    /// asked: whether it holds nodes or values for script, which its wrapper traces by being there (`tracedByWrapper`).
    pub inline fn wrapWaits(self: *const Self, instance: *runtime.Instance) bool {
        return waitsIn(&self.pending_before_wrap, instance) or waitsIn(&self.edges_before_wrap, instance) or
            protocol_worlds_mod.realmMayHaveWorlds(instance.ctx) and protocol_worlds_mod.hasWrapperInOtherWorld(instance);
    }

    /// `wrapWaits` of `instance`, an object of this realm, for its first wrapper in an isolated world: what waits for the one in this
    /// realm is done with that (`setConstructed`, protocol_worlds.wrapped).
    pub fn wrapWaitsInWorld(self: *const Self, instance: *runtime.Instance) bool {
        return waitsIn(&self.pending_before_wrap, instance) or waitsIn(&self.edges_before_wrap, instance);
    }

    /// `entry`, a record `takeCell` gave for a node, holds this world's wrapper of it now, made in one entry which wrote what the record
    /// says of it (world_node_wrap.zig): the table names it, for which there is room (`WorldRecords.reserve`), and the cache counts it.
    pub fn tookForWorld(self: *Self, entry: *Cell) void {
        invariant.assert(self.world and entry.bits.listed and entry.bits.world_counted, @src());
        self.world_records.put(entry);
        self.listed += 1;
    }

    /// Whether `map`, whose keys are objects with no wrapper yet, has an entry for `instance`: one that an object freed
    /// unwrapped left at the same address is not its own.
    inline fn waitsIn(map: anytype, instance: *runtime.Instance) bool {
        return map.count() != 0 and waitsAmong(map, instance);
    }

    noinline fn waitsAmong(map: anytype, instance: *runtime.Instance) bool {
        const waiting = map.getPtr(instance) orelse return false;
        return waiting.generation == runtime.SlabAllocator.generationOf(instance);
    }

    /// `wrapWaits` of an object a constructor just made, or whether that constructor's steps wrapped it already.
    pub inline fn constructedWaits(self: *const Self, instance: *runtime.Instance) bool {
        return mainRecordOf(instance) != null or self.wrapWaits(instance);
    }

    /// `instance` has a wrapper from here, whose anchor traces the nodes and the values it holds for script: the realm's list
    /// of unwrapped owners does no more (`noteUnwrappedTracedOwner`).
    pub inline fn tracedByWrapper(self: *Self, instance: *runtime.Instance) void {
        self.unwrapped_traced_owners.remove(instance);
    }

    /// `entry` is its instance's record no more. It calls nothing and
    /// allocates nothing: a collection does this (`died`). An instance whose
    /// storage went back took its word with it.
    fn unlist(self: *Self, entry: *Cell) void {
        invariant.assert(entry.bits.listed, @src());
        entry.bits.listed = false;
        self.listed -= 1;
        if (self.world) return self.world_records.remove(entry);
        if (slotReissued(entry)) return;
        const word = entry.instance.engineWord();
        invariant.assert(word.* == @as(?*anyopaque, entry), @src());
        word.* = null;
    }

    /// The records that are their instances' (`Cell.Bits.listed`), in the
    /// pool's order. Between `beginPoolWalk` and `endPoolWalk`, which keep the
    /// chunks: a record may be unlisted, removed or freed while one runs, the
    /// one it gave last included, and one listed meanwhile may or may not be
    /// met.
    pub const Records = struct {
        chunk: ?*Chunk,
        index: usize = 0,

        pub fn next(self: *Records) ?*Cell {
            while (self.chunk) |chunk| {
                while (self.index < Chunk.count) {
                    const entry = &chunk.cells[self.index];
                    self.index += 1;
                    if (entry.bits.listed) return entry;
                }
                self.chunk = chunk.next;
                self.index = 0;
            }
            return null;
        }
    };

    pub fn records(self: *const Self) Records {
        invariant.assert(self.pool_walks != 0, @src());
        return .{ .chunk = self.chunks };
    }

    /// Tests: walk the records as this cache's own walks do, calling `visit`
    /// with each instance - which may wrap new objects.
    pub fn walkEntriesForTest(self: *Self, context: anytype, comptime visit: fn (@TypeOf(context), *runtime.Instance) anyerror!void) !void {
        self.beginPoolWalk();
        defer self.endPoolWalk();
        var it = self.records();
        while (it.next()) |entry| try visit(context, entry.instance);
    }

    /// Tests: whether a record names `instance` - by address alone: it may be freed, and nothing of it is read.
    pub fn namesForTest(self: *Self, instance: *const runtime.Instance) bool {
        self.beginPoolWalk();
        defer self.endPoolWalk();
        var it = self.records();
        while (it.next()) |entry| if (entry.instance == instance) return true;
        return false;
    }

    /// A new chunk for the pool, every record free, at the head of both
    /// lists.
    fn addChunk(self: *Self) error{OutOfMemory}!*Chunk {
        const waited = if (self.pool_grows_for_test) null else self.empties;
        const chunk = if (waited) |one| one: {
            self.empties = one.partial_next;
            self.empty_count -= 1;
            break :one one;
        } else try self.newChunk();
        self.chunks_taken +|= 1;
        chunk.prev = null;
        chunk.next = self.chunks;
        if (self.chunks) |head| head.prev = chunk;
        self.chunks = chunk;
        self.chunk_count += 1;
        self.listPartial(chunk);
        return chunk;
    }

    /// The allocator's, with every record free.
    fn newChunk(self: *Self) error{OutOfMemory}!*Chunk {
        const memory = try self.allocator.alignedAlloc(u8, Chunk.alignment, Chunk.bytes);
        const chunk: *Chunk = @ptrCast(memory.ptr);
        chunk.shadows = @splat(0);
        chunk.cache = self;
        chunk.live = 0;
        chunk.young_next = null;
        chunk.young_prev = null;
        chunk.made_at = 0;
        chunk.number = 0;
        chunk.asked = 0;
        chunk.free = null;
        // Threaded last to first, so the pool issues a chunk's records in
        // address order.
        var index: usize = Chunk.count;
        while (index > 0) {
            index -= 1;
            const free: *FreeCell = @ptrCast(&chunk.cells[index]);
            free.* = .{ .wrapper = null, .next = chunk.free, .generation = 0, .fresh = 0, .bits = 0 };
            chunk.free = &chunk.cells[index];
        }
        return chunk;
    }

    fn freeChunk(self: *Self, chunk: *Chunk) void {
        if (self.names) |names| names.takeBack(chunk);
        const memory: [*]align(Chunk.bytes) u8 = @ptrCast(@alignCast(chunk));
        self.allocator.free(memory[0..Chunk.bytes]);
    }

    /// A collection is over: of the chunks that waited since the one before,
    /// those that nobody took go back, and as many may wait from here as were
    /// taken.
    fn turnOver(self: *Self) void {
        self.empty_most = self.chunks_taken;
        self.chunks_taken = 0;
        self.freeEmpties(self.empty_most);
    }

    /// No more than `most` chunks wait.
    fn freeEmpties(self: *Self, most: u32) void {
        while (self.empty_count > most) {
            const chunk = self.empties.?;
            self.empties = chunk.partial_next;
            self.empty_count -= 1;
            self.freeChunk(chunk);
        }
    }

    /// `chunk` has a free record again, or for the first time: it joins the
    /// chunks records are issued from, at their head.
    fn listPartial(self: *Self, chunk: *Chunk) void {
        chunk.partial_prev = null;
        chunk.partial_next = self.partial;
        if (self.partial) |head| head.partial_prev = chunk;
        self.partial = chunk;
    }

    /// `chunk` leaves the chunks records are issued from: its last free
    /// record was issued, or it is about to be given back.
    fn unlistPartial(self: *Self, chunk: *Chunk) void {
        if (chunk.partial_prev) |prev| prev.partial_next = chunk.partial_next else self.partial = chunk.partial_next;
        if (chunk.partial_next) |next| next.partial_prev = chunk.partial_prev;
        chunk.partial_prev = null;
        chunk.partial_next = null;
    }

    /// `chunk` has no record in use: it goes back to the allocator - unless
    /// it is the only chunk with a free record, which stays, so that a
    /// wrapper made and dropped where the pool is otherwise full does not
    /// allocate a chunk each time; and not while a walk stands on the chunks
    /// (`pool_walks`: the walk's end gives the empty ones back).
    fn releaseIfSpare(self: *Self, chunk: *Chunk) void {
        invariant.assert(chunk.live == 0, @src());
        if (self.pool_walks != 0) {
            self.pool_release_owed = true;
            return;
        }
        if (self.partial == chunk and chunk.partial_next == null) return;
        if (chunk.made_at != 0) self.leaveYoung(chunk);
        self.unlistPartial(chunk);
        if (chunk.prev) |prev| prev.next = chunk.next else self.chunks = chunk.next;
        if (chunk.next) |next| next.prev = chunk.prev;
        self.chunk_count -= 1;
        if (self.empty_count >= self.empty_most) return self.freeChunk(chunk);
        chunk.partial_next = self.empties;
        self.empties = chunk;
        self.empty_count += 1;
    }

    /// `entry` has a weak handle from here, which a young collection may empty:
    /// its chunk is looked at when the next three are over.
    pub inline fn mayBeReset(self: *Self, entry: *Cell) void {
        const chunk = Chunk.of(entry);
        if (chunk.made_at != self.collections) self.joinYoung(chunk);
    }

    fn joinYoung(self: *Self, chunk: *Chunk) void {
        if (chunk.made_at == 0) {
            chunk.young_prev = null;
            chunk.young_next = self.young;
            if (self.young) |head| head.young_prev = chunk;
            self.young = chunk;
        }
        chunk.made_at = self.collections;
    }

    fn leaveYoung(self: *Self, chunk: *Chunk) void {
        if (chunk.young_prev) |prev| prev.young_next = chunk.young_next else self.young = chunk.young_next;
        if (chunk.young_next) |next| next.young_prev = chunk.young_prev;
        chunk.young_next = null;
        chunk.young_prev = null;
        chunk.made_at = 0;
    }

    /// A walk over `chunks` that may free records begins (`pool_walks`).
    pub fn beginPoolWalk(self: *Self) void {
        self.pool_walks += 1;
    }

    /// The walk ends; the last one's end gives back the chunks the walks
    /// emptied.
    pub fn endPoolWalk(self: *Self) void {
        invariant.assert(self.pool_walks != 0, @src());
        self.pool_walks -= 1;
        if (self.pool_walks != 0 or !self.pool_release_owed) return;
        self.pool_release_owed = false;
        var at = self.chunks;
        while (at) |chunk| {
            at = chunk.next;
            if (chunk.live == 0) self.releaseIfSpare(chunk);
        }
    }

    /// A record of the pool, issued: every field but `wrapper` and the kind
    /// is the caller's to fill (`bits.in_use` and `bits.boxed` are set: a
    /// record is no anchored one until it is attached).
    pub fn allocCell(self: *Self, instance: *runtime.Instance, stamp: u32) error{OutOfMemory}!*Cell {
        const chunk = if (self.pool_grows_for_test) try self.addChunk() else self.partial orelse try self.addChunk();
        const cell = chunk.free.?;
        const free: *FreeCell = @ptrCast(cell);
        chunk.free = free.next;
        chunk.live += 1;
        if (chunk.free == null) self.unlistPartial(chunk);
        cell.* = .{
            .wrapper = null,
            .instance = instance,
            .stamp = .{ .generation = @intCast(runtime.SlabAllocator.generationOf(instance)) },
            .fresh = stamp,
            .bits = .{ .in_use = true, .boxed = true },
        };
        return cell;
    }

    /// `allocCell` for `instance`, an object with no wrapper, whose first is made next by a step that writes the rest of the record in one go:
    /// `wrapper`, `fresh`, `bits` and `same_object_owner` (v8_wrapper.cpp `holdPlatformWrapper`). Until then the record reads as a free one
    /// does, which is what a collection that the wrapper's making asks for passes by. `held` is its share of the figure, and `instance` is
    /// one that a wrapper was made for (instance_lifecycle.markWrapped): with that said here its stamp is read once and written once.
    pub inline fn takeCell(self: *Self, instance: *runtime.Instance, held: u8) error{OutOfMemory}!*Cell {
        const chunk = if (comptime builtin.mode == .debug) (if (self.pool_grows_for_test) null else self.partial) orelse try self.addChunk() else self.partial orelse try self.addChunk();
        const cell = chunk.free.?;
        const next = @as(*FreeCell, @ptrCast(cell)).next;
        chunk.free = next;
        chunk.live += 1;
        if (next == null) self.unlistPartial(chunk);
        cell.instance = instance;
        cell.stamp = .{ .generation = @intCast(runtime.instance_lifecycle.markWrappedNow(instance)), .held = held };
        return cell;
    }

    /// `entry`, which `takeCell` gave and nothing was written into, is the pool's again. (Its object stays marked as one that was wrapped, which
    /// keeps no more than its storage: instance_lifecycle.markWrapped.)
    pub fn putBack(self: *Self, entry: *Cell) void {
        self.giveBack(entry);
    }

    /// `entry` goes back to the pool: nothing names it any more - not its
    /// instance, not the agent's finalizer queue or holds, not its wrapper's
    /// anchor (the caller let go of a live record's wrapper first, `letGo`;
    /// a collected one's is gone). What it still owns goes with it: a boxed
    /// record's emptied Global, the strong handle of one that was held. Its
    /// chunk goes back to the allocator when this was its last record
    /// (`releaseIfSpare`): `entry` is not read after this.
    fn freeCell(self: *Self, entry: *Cell) void {
        invariant.assert(entry.bits.in_use and entry.cache() == self, @src());
        invariant.assert(!entry.bits.strong and !entry.bits.listed, @src());
        // A boxed record's Global, emptied by its collection; an anchored
        // record's reference is empty by now (let go of, or collected).
        letGo(entry, .keep);
        if (entry.bits.world_counted) releaseWorldCount(entry);
        if (entry.bits.collected) self.pending -= 1;
        // The last record the collections so far took: their epoch is over.
        const epoch_ended = entry.bits.collected and self.pending == 0;
        // A record freed with its wrapper not found dead (a remove, a
        // replacement, its realm's end): its share of the figure goes with
        // it.
        takeHeld(self.isolate, entry, .freed);
        self.giveBack(entry);
        if (!self.world) return;
        if (epoch_ended) self.world_records.endEpoch();
        if (!self.is_tearing_down) self.world_records.shrinkIfSparse(self.allocator);
    }

    /// `freeCell` of a record with nothing left to let go of: its place in the
    /// pool is free, and its chunk goes back to the allocator when it was the
    /// last one in use there.
    inline fn giveBack(self: *Self, entry: *Cell) void {
        const chunk = Chunk.of(entry);
        const was_full = chunk.free == null;
        const free: *FreeCell = @ptrCast(entry);
        free.* = .{ .wrapper = null, .next = chunk.free, .generation = 0, .fresh = 0, .bits = 0 };
        chunk.free = entry;
        chunk.live -= 1;
        if (was_full) self.listPartial(chunk);
        if (chunk.live == 0) self.releaseIfSpare(chunk);
    }

    /// `giveBack` of `entries`, a row's: those of one chunk, which lie side by side as the pool issued them, are counted once.
    fn giveBackRow(self: *Self, entries: []const *Cell) void {
        var at: usize = 0;
        while (at < entries.len) {
            const chunk = Chunk.of(entries[at]);
            const was_full = chunk.free == null;
            const first = at;
            var next = chunk.free;
            while (at < entries.len and Chunk.of(entries[at]) == chunk) : (at += 1) {
                const entry = entries[at];
                @as(*FreeCell, @ptrCast(entry)).* = .{ .wrapper = null, .next = next, .generation = 0, .fresh = 0, .bits = 0 };
                next = entry;
            }
            chunk.free = next;
            chunk.live -= at - first;
            if (was_full) self.listPartial(chunk);
            if (chunk.live == 0) self.releaseIfSpare(chunk);
        }
    }

    /// The pool's memory, at the cache's end: every record was freed.
    fn freeChunks(self: *Self) void {
        while (self.chunks) |chunk| {
            self.chunks = chunk.next;
            self.freeChunk(chunk);
        }
        self.freeEmpties(0);
        self.empty_most = 0;
        self.chunk_count = 0;
        self.partial = null;
        self.young = null;
        self.pool_walks = 0;
        self.pool_release_owed = false;
    }

    /// Hold `entry`'s wrapper strongly: a record's v8::Global (a boxed
    /// record's, a weak-handle record's) stops being weak; a traced record's
    /// wrapper gets a strong handle beside its reference, kept by its
    /// isolate's record (v8_WrapperCell_SetStrong: a droppable reference is
    /// no root in a young collection, and a traced one none in a full one).
    /// Few wrappers are held: most are only script's.
    fn makeStrong(self: *Self, entry: *Cell) void {
        young_objects.settle(entry);
        // The bit first: a weak-handle record's first pass reads it
        // (v8_wrapper.cpp kWrapperCellStrong).
        entry.bits.strong = true;
        if (entry.bits.boxed or entry.bits.weak_handle) {
            disarm(entry);
        } else v8.v8_WrapperCell_SetStrong(self.isolate.?, entry.raw(), true);
    }

    /// End `makeStrong`'s hold: the wrapper is the collector's again.
    fn makeWeak(self: *Self, entry: *Cell) void {
        if (entry.bits.boxed or entry.bits.weak_handle) {
            entry.bits.strong = false;
            if (entry.global() != null) armWeak(entry);
            return;
        }
        self.dropStrongHandle(entry);
    }

    fn dropStrongHandle(self: *Self, entry: *Cell) void {
        if (!entry.bits.strong) return;
        entry.bits.strong = false;
        if (!entry.bits.boxed and !entry.bits.weak_handle) v8.v8_WrapperCell_SetStrong(self.isolate.?, entry.raw(), false);
    }

    /// A traced record becomes a weak-handle record: its wrapper is one V8
    /// will not drop in a young collection any more (`changed`). The handle
    /// borrowers hold - the record's address - is the same handle after it.
    /// A record the cache holds strongly stays held: its Global is strong.
    fn toWeakHandle(self: *Self, entry: *Cell) void {
        if (entry.bits.boxed or entry.bits.weak_handle or entry.bits.collected or !entry.bits.in_use) return;
        // An isolated world's node wrapper stays traced (`setConstructed`):
        // the walk keeps it with its node's tree. So does a list of a node's
        // children (`keepByWalk`).
        if (entry.bits.world_counted or entry.bits.by_walk) return;
        const was_strong = entry.bits.strong;
        self.dropStrongHandle(entry);
        // Armed weak in the same call, unless the cache keeps the wrapper.
        if (!v8.v8_WrapperCell_ToWeakHandle(self.isolate.?, entry.raw(), !was_strong)) {
            if (was_strong) self.makeStrong(entry);
            return;
        }
        entry.bits.weak_handle = true;
        entry.bits.marked = false;
        self.mayBeReset(entry);
        if (was_strong) entry.bits.strong = true;
    }

    /// The other way round, for a wrapper that a walk is to trace (`traceable`): `entry` has its anchor.
    fn toTraced(self: *Self, entry: *Cell) void {
        const was_strong = entry.bits.strong;
        if (!v8.v8_WrapperCell_ToTraced(self.isolate.?, entry.raw())) return;
        entry.bits.strong = false;
        if (was_strong) self.makeStrong(entry);
    }

    /// A collection took `entry`'s wrapper (its reference is empty): the
    /// record is its instance's no more and waits for its finalizer. Inside the
    /// collector - a young collection's ResetRoot, a full one's weak
    /// processing, a boxed record's first pass - so nothing here calls V8 or
    /// allocates: the record is only made unreachable. A wrap from here on makes a new wrapper; the
    /// instance's teardown is the finalizer's, after the collection.
    fn died(self: *Self, entry: *Cell) void {
        if (entry.bits.listed and !self.world) return self.diedNamed(entry);
        entry.bits.collected = true;
        // What its instance holds is no live wrapper's any more: it leaves
        // the figure here, where the collector decided - not at the
        // finalizer, which runs after V8 has computed its next limits.
        takeHeld(self.isolate, entry, .dead);
        self.pending += 1;
        self.deaths +%= 1;
        const current = entry.bits.listed;
        // The mark first, while the instance still says whether a newer record
        // replaced this one (`noteWrapperCollected`).
        if (current or slotReissued(entry) or self.recordOf(entry.instance) == null) self.noteWrapperCollected(entry);
        if (current) return self.unlist(entry);
        entry.bits.stale = true;
    }

    /// `died` of a record its object names, as nearly every one is: the
    /// object's slot is asked once for the mark and for the name.
    inline fn diedNamed(self: *Self, entry: *Cell) void {
        takeHeld(self.isolate, entry, .dead);
        leaveObject(entry);
        self.leftTheirObjects(1);
    }

    /// `died` for `entries`, records of this cache that one collection took,
    /// `died_together` at the most: what the cache counts of them is counted
    /// once. Answers the bytes of their shares, which are the caller's to tell
    /// of. One by one an event's was 94 instructions.
    pub fn diedInRow(self: *Self, entries: []const *Cell) usize {
        if (comptime builtin.mode == std.builtin.OptimizeMode.Debug) invariant.assert(self.isolate != null, @src());
        var share: usize = 0;
        var asked: [died_together]*Cell = undefined;
        var count: usize = 0;
        for (entries) |entry| {
            share += takeShare(entry);
            // (Never a world's.)
            if (entry.bits.lone and entry.bits.listed) {
                entry.die();
                continue;
            }
            asked[count] = entry;
            count += 1;
        }
        self.leftTheirObjects(entries.len - if (count != 0) self.objectsToldOf(asked[0..count]) else 0);
        return share;
    }

    /// `diedInRow` for `entries`, whose objects may be asked whether their wrapper is gone, and say so from here. How many of them were
    /// their objects' no more before, or are a world's, and are counted.
    noinline fn objectsToldOf(self: *Self, entries: []const *Cell) usize {
        askForObjects(entries);
        var counted: usize = 0;
        for (entries) |entry| {
            if (!entry.bits.listed or self.world) {
                self.died(entry);
                counted += 1;
            } else leaveObject(entry);
        }
        return counted;
    }

    /// `count` records of this cache left their objects (`leaveObject`), and
    /// wait for their end.
    fn leftTheirObjects(self: *Self, count: usize) void {
        self.pending += count;
        self.deaths +%= count;
        self.listed -= count;
    }

    /// The object of `entry`, whose wrapper a collection took, names it no
    /// more, and the record says that it waits. A lone one's object is left
    /// alone until its end (`Bits.lone`).
    inline fn leaveObject(entry: *Cell) void {
        entry.die();
        if (!entry.bits.lone) entry.leaveInstance();
    }

    /// `entry`'s instance lives on past its wrapper - its teardown waits for
    /// the finalizer - so mark it (instance_lifecycle.markWrapperCollected),
    /// in every build (lane nl687, GitHub #687): from here a weak holder that
    /// hands the instance to script reads it as gone - a document's cached
    /// live collections (dom.live_collections.Link.get) make a new one, as
    /// Blink's weak processing clears a WeakMember in the pause that found
    /// its object dead - and a Debug build fails loudly where native code
    /// still uses it (lane wedge1, GitHub #604, [rulings wedge1-2,
    /// wedge1-5]): a traced value read through it
    /// (protocol_tracing.tracedValue), a native free of it
    /// (runtime.Instance.releaseIfUnwrapped), and a new wrap of it, refused
    /// (isolate_templates.checkNotWrappedAgain). Only the relevant realm's
    /// record: an isolated world's wrapper that dies leaves the realm's,
    /// which keeps the edges. Inside the collector: a write to the
    /// instance's slot byte, no V8 call, no allocation; a record whose slot
    /// went to another object, or that a newer record replaced (the caller
    /// asks the instance), marks nothing.
    fn noteWrapperCollected(self: *Self, entry: *Cell) void {
        if (self.world or entry.bits.boxed) return;
        if (slotReissued(entry)) return;
        if (runtime.instance_lifecycle.isCleanupStarted(entry.instance)) return;
        runtime.instance_lifecycle.markWrapperCollected(entry.instance);
    }

    /// `entries`, anchored records a full collection just took (`died`), join
    /// their agent's finalizer queue (a boxed record's handle queues its own).
    /// With no queue - an isolate with no record - they wait for the cache's
    /// end (`finalizePending`).
    fn queueFinalizers(self: *Self, entries: []const *v8.WrapperCell) void {
        if (entries.len != 0) v8.v8_Isolate_QueueDeadWrappers(self.isolate orelse return, entries.ptr, entries.len);
    }

    /// The weak processing of a full collection's atomic pause (`processWeak`)
    /// for this cache: every live anchor's Trace has marked its record
    /// (v8_wrapper.cpp PlatformAnchor::Trace), so an anchored record left
    /// unmarked is a dead wrapper's. Its reference is written empty - raw: V8
    /// frees the unmarked TracedNode itself in this pause
    /// (TracedHandles::ResetDeadNodes; a Reset would free it twice) - and it
    /// leaves its instance for the finalizer queue. A record is 40 bytes and a
    /// chunk's records are adjacent.
    ///
    /// A weak-handle record's wrapper is not judged here - V8 does that, later
    /// in this pause, and `sweepReset` reads its answer - but what its
    /// instance holds leaves the figure here when the marking did not reach
    /// its anchor, which the C++ heap's sweep is about to free: the record names
    /// it no more.
    fn sweepUnmarked(self: *Self) void {
        // What the dead held, which leaves the figure once for all of them.
        var share: usize = 0;
        defer if (share != 0) if (self.isolate) |isolate| v8.v8_Isolate_NoteWrapperDead(isolate, share);
        // Their records, which join the agent's queue some at a time.
        var dead: [64]*v8.WrapperCell = undefined;
        var count: usize = 0;
        defer self.queueFinalizers(dead[0..count]);
        var at = self.chunks;
        while (at) |chunk| : (at = chunk.next) {
            for (&chunk.cells) |*entry| {
                const bits = entry.bits;
                if (!bits.in_use or bits.boxed or bits.collected) continue;
                if (bits.weak_handle) {
                    // (None that lives is here without an anchor: young_objects.zig `settleAll`.)
                    if (bits.named) {
                        if (entry.wrapper == null) share += takeShare(entry);
                        continue;
                    }
                    // A live wrapper's anchor is always traced (the wrapper
                    // points at it), so an anchor this marking did not reach
                    // is a dead wrapper's: what its instance holds leaves the
                    // figure in this pause, with the traced records' dead -
                    // V8 computes its next limits from what it is told here
                    // (v8_wrapper.cpp `forgetDeadWrappedInstances`). The record
                    // itself waits for V8 to empty it.
                    if (!bits.marked) {
                        share += takeShare(entry);
                        entry.leaveAnchor();
                        continue;
                    }
                    entry.bits.marked = false;
                    if (entry.stamp.held == 0) self.heldAgain(entry);
                    continue;
                }
                if (bits.marked) {
                    entry.bits.marked = false;
                    continue;
                }
                entry.wrapper = null;
                share += takeShare(entry);
                self.died(entry);
                dead[count] = entry.raw();
                count += 1;
                if (count == dead.len) {
                    self.queueFinalizers(&dead);
                    count = 0;
                }
            }
        }
    }

    /// A collection is over. V8 emptied the weak handle of each record whose
    /// wrapper it found dead, and says no more of it (v8_wrapper.cpp, "How such
    /// a death is heard of"): the records are found here, leave their objects
    /// (`died`) and join the agent's queue. A full collection may have emptied
    /// any. A young one can have emptied only that of a wrapper made lately,
    /// since an object that lives through two of them is old: it looks at the
    /// chunks where a record got such a handle since the third collection
    /// before this one (`young`), one more than that takes.
    ///
    /// In the collection's epilogue callback: no V8 call, nothing on either
    /// collected heap, no instance freed and no chunk given back but those
    /// that nobody took since the last one (`turnOver`).
    fn sweepReset(self: *Self, full: bool) void {
        self.turnOver();
        const isolate = self.isolate orelse return;
        var reset: Reset = .{ .cache = self, .isolate = isolate, .full = full };
        if (full) {
            var at = self.chunks;
            while (at) |chunk| : (at = chunk.next) reset.look(chunk);
        }
        var at = self.young;
        while (at) |chunk| {
            at = chunk.young_next;
            if (!full) reset.look(chunk);
            if (self.collections - chunk.made_at >= 2) self.leaveYoung(chunk);
        }
        reset.take();
        self.collections += 1;
    }

    /// The records `sweepReset` found, some at a time: a page drops such
    /// objects by the thousand, and each one's slot and the word before its
    /// State were last touched tens of thousands of objects ago.
    const Reset = struct {
        cache: *Self,
        isolate: *v8.Isolate,
        full: bool,
        cells: [64]*Cell = undefined,
        count: usize = 0,

        const asked: u32 = @bitCast(Cell.Bits{ .in_use = true, .boxed = true, .collected = true, .weak_handle = true });
        const answer: u32 = @bitCast(Cell.Bits{ .in_use = true, .weak_handle = true });

        inline fn look(self: *Reset, chunk: *Chunk) void {
            if (chunk.live == 0) return;
            for (&chunk.cells) |*entry| {
                if (entry.wrapper != null or @as(u32, @bitCast(entry.bits)) & asked != answer) continue;
                self.cells[self.count] = entry;
                self.count += 1;
                if (self.count == self.cells.len) self.take();
            }
        }

        fn take(self: *Reset) void {
            const cells = self.cells[0..self.count];
            self.count = 0;
            if (cells.len == 0) return;
            const share = self.cache.diedInRow(cells);
            if (share != 0) v8.v8_Isolate_NoteWrapperDead(self.isolate, share);
            v8.v8_Isolate_QueueResetWrappers(self.isolate, @ptrCast(cells.ptr), cells.len, !self.full);
        }
    };

    /// A weak-handle record whose share left the figure in an earlier
    /// collection's weak processing - that marking had not reached its
    /// anchor - and whose anchor THIS collection's marking reached: the
    /// wrapper lived, so what its instance holds is counted again, and the
    /// case is counted (`mispredicted`). It should not happen: a live
    /// wrapper points at its anchor, V8's marker pushes the anchor of every
    /// wrapper it marks or wraps while a cycle marks (v8_wrapper.cpp
    /// collectingRecord), and every pushed anchor is traced in the pause.
    /// The count is what says so on real pages (the bug-finding sweep reads
    /// the line `endStorage` logs), and the figure does not stay low if it
    /// ever does. An instance torn down under its live wrapper
    /// (`markAsCleanedUp`) or gone is not read.
    fn heldAgain(self: *Self, entry: *Cell) void {
        if (!self.registered or entry.bits.instance_already_cleaned or slotReissued(entry)) return;
        const isolate = self.isolate orelse return;
        self.mispredicted += 1;
        noteWrapped(isolate, entry, wrapperFactsOf(entry.instance));
    }

    /// Tests: `instance`'s live record loses its share of the figure, as in
    /// a weak processing whose marking did not reach its anchor - what
    /// `heldAgain` repairs at the next collection that does.
    pub fn forgetHeldForTest(self: *Self, instance: *runtime.Instance) bool {
        const entry = self.recordOf(instance) orelse return false;
        takeHeld(self.isolate, entry, .freed);
        return true;
    }

    /// Tests: stand in for the collection that takes `instance`'s wrapper -
    /// the record leaves its instance as `died` leaves it, its wrapper severed
    /// and let go - without queueing its finalizer: the window between a
    /// collection and the agent's safe point, which `finalizePendingForTest`
    /// ends.
    pub fn collectForTest(self: *Self, instance: *runtime.Instance) bool {
        const entry = self.recordOf(instance) orelse return false;
        self.dropStrongHandle(entry);
        if (entry.bits.boxed) {
            if (entry.wrapper) |box| v8.v8_Global_ClearWeak(@ptrCast(box));
        } else letGo(entry, .sever);
        self.died(entry);
        return true;
    }

    /// Tests of the pool alone (tests/v8/wrapper_cache_pool_test.zig), with
    /// no engine behind the records: how many records a chunk holds, a
    /// record issued for `instance` and given back (never listed, its
    /// wrapper never set), a walk that frees records, and whether the pool
    /// is down to one chunk that records are issued from.
    pub const records_per_chunk = Chunk.count;

    pub fn allocRecordForTest(self: *Self, instance: *runtime.Instance, stamp: u32) error{OutOfMemory}!*Cell {
        return self.allocCell(instance, stamp);
    }

    pub fn freeRecordForTest(self: *Self, entry: *Cell) void {
        self.freeCell(entry);
    }

    pub fn beginPoolWalkForTest(self: *Self) void {
        self.beginPoolWalk();
    }

    pub fn endPoolWalkForTest(self: *Self) void {
        self.endPoolWalk();
    }

    /// How many chunks wait for the next records, and a collection's end as
    /// the pool sees it.
    pub fn waitingChunksForTest(self: *const Self) usize {
        return self.empty_count;
    }

    pub fn turnOverForTest(self: *Self) void {
        self.turnOver();
    }

    pub fn ownsRecordForTest(self: *const Self, entry: *const Cell) bool {
        return entry.cache() == self;
    }

    pub fn poolIsOneOpenChunkForTest(self: *const Self) bool {
        const only = self.chunks orelse return false;
        return only.next == null and self.partial == only;
    }

    /// Tests of a wrap that runs out of memory: the pool's free records are
    /// set aside - the next `set` asks the allocator for a chunk - until
    /// they are given back. What was in force before, for the give-back.
    pub fn takeFreeRecordsForTest(self: *Self) bool {
        const before = self.pool_grows_for_test;
        self.pool_grows_for_test = true;
        return before;
    }

    pub fn giveFreeRecordsForTest(self: *Self, taken: bool) void {
        self.pool_grows_for_test = taken;
    }

    /// Tests whose wrappers are mock memory with no engine behind it:
    /// `instance`'s record leaves the cache with no engine call - its box is
    /// the test's to end. Whether there was one.
    pub fn forgetMockForTest(self: *Self, instance: *runtime.Instance) bool {
        const entry = self.recordOf(instance) orelse return false;
        self.unlist(entry);
        invariant.assert(entry.bits.boxed, @src());
        entry.wrapper = null;
        self.freeCell(entry);
        return true;
    }

    /// Tests: run the finalizers waiting for the agent's safe point now.
    pub fn finalizePendingForTest(self: *Self) void {
        self.finalizePending();
    }

    /// Records collected and not finalized yet (tests, diagnostics).
    pub fn pendingFinalizerCount(self: *const Self) usize {
        return self.pending;
    }

    /// This cache's collected records leave the agent's finalizer queue,
    /// uncalled: the cache is about to finalize or drop each one itself, and
    /// then frees the memory a queued finalizer would be handed. Nothing to
    /// take when no record died since the last time (a record joins the
    /// queue only where it dies).
    fn takePendingOffQueue(self: *Self) void {
        if (self.deaths == self.deaths_taken) return;
        self.deaths_taken = self.deaths;
        const isolate = self.isolate orelse return;
        v8.v8_Isolate_TakeQueuedFinalizers(isolate, &finalizeCollected, &belongsToCache, &takenOffQueue, self);
    }

    /// The cache is ending: run every finalizer still waiting for its safe
    /// point now - outside any collection - each as it would have run there.
    /// The pool is walked for the records a collection took; a teardown can
    /// collect, and what that collection takes joins the wait (and the
    /// agent's queue, which is emptied of this cache's records before each
    /// one is finalized), so the walk repeats until none is left.
    fn finalizePending(self: *Self) void {
        self.beginPoolWalk();
        defer self.endPoolWalk();
        while (self.pending != 0) {
            var progressed = false;
            var at = self.chunks;
            while (at) |chunk| : (at = chunk.next) {
                for (&chunk.cells) |*entry| {
                    if (!entry.bits.in_use or !entry.bits.collected) continue;
                    self.takePendingOffQueue();
                    finalizeEntry(entry);
                    progressed = true;
                }
            }
            if (!progressed) break;
        }
    }

    /// The cache is being destroyed without running teardowns
    /// (`deinitWithoutCallbacks`): each waiting record goes now, its instance
    /// with the batch free.
    fn orphanPending(self: *Self) void {
        self.takePendingOffQueue();
        self.beginPoolWalk();
        defer self.endPoolWalk();
        var at = self.chunks;
        while (at) |chunk| : (at = chunk.next) {
            for (&chunk.cells) |*entry| {
                if (!entry.bits.in_use or !entry.bits.collected) continue;
                if (entry.bits.teardown_deferred) {
                    if (self.holds) |holds| holds.forget(entry) else entry.bits.teardown_deferred = false;
                }
                self.freeCell(entry);
            }
        }
    }

    /// The realm is detached - its navigable was destroyed, or a navigation
    /// replaced its document - and lives on only for as long as script
    /// reaches anything of it (protocol_realms, HTML "destroy a child
    /// navigable", "destroy a document"). A strong handle here would keep it
    /// forever, so each wrapper held strongly - a document with a default
    /// view, a kept node, pending activity - is kept from the realm's retained store
    /// instead, until its reason ends (`syncEntry`), and so is each child
    /// waiting for its owner's wrapper (`edges_before_wrap`), for the realm's
    /// remaining life. `global` is that store - which
    /// the realm's global object keeps through its GlobalAnchor
    /// (realm_global.retainedStore), never the proxy a navigation hands on -
    /// BORROWED: the cache keeps a weak clone of it for the entries synced
    /// later.
    pub fn detach(self: *Self, global: *v8.Value) void {
        if (self.detached_holder != null) return;
        // From here the collector may take the realm, its prepared objects
        // with it.
        self.plain.close(self.allocator);
        self.world_nodes.close(self.allocator);
        self.held.close();
        @import("plain_object_wrap.zig").close(self);
        const holder = v8.v8_Global_Clone(global) orelse return;
        v8.v8_Global_SetWeak(@ptrCast(holder), null, detachedHolderCollected);
        self.detached_holder = holder;
        // A walk: syncEntry makes V8 calls that may allocate, and a
        // collection they start runs first passes here (removals only) and
        // queues the teardowns for the agent's safe point.
        self.beginWalk();
        defer self.endWalk();
        self.beginPoolWalk();
        defer self.endPoolWalk();
        var iter = self.records();
        while (iter.next()) |entry| syncEntry(entry);
        var deferred_iter = self.edges_before_wrap.valueIterator();
        while (deferred_iter.next()) |deferred| {
            for (deferred.edges.items) |edge| {
                // A reservation has no child yet (`reserveDeferredEdge`).
                const child = edge.child orelse continue;
                retainOnGlobal(holder, child);
                v8.v8_Global_SetWeak(@ptrCast(child), null, deferredChildCollected);
            }
        }
        // The realm's kept nodes: their wrappers are their agent's, held in
        // its keep table (node_wrappers), by the same rule.
        node_wrappers.detachRealm(@ptrCast(self), holder);
    }

    /// One owner's edges waiting for its wrapper.
    pub const DeferredEdges = struct {
        generation: u64,
        edges: std.ArrayListUnmanaged(DeferredEdge) = .empty,

        fn dispose(self: *DeferredEdges, allocator: std.mem.Allocator) void {
            for (self.edges.items) |edge| edge.dispose(allocator);
            self.edges.deinit(allocator);
        }
    };

    /// A private key (owned) and the child's wrapper, a strong Global
    /// (owned): what `v8_Object_SetPrivateRef` will set on the owner - or, for
    /// a slot its wrapper has a `field` for, `v8_Object_SetTracedField`. No
    /// child is a reservation (`reserveDeferredEdge`): the edge's storage,
    /// made before the child's wrap, which every reader skips.
    pub const DeferredEdge = struct {
        key: []u8,
        field: ?u8,
        child: ?*v8.Value,

        fn dispose(self: DeferredEdge, allocator: std.mem.Allocator) void {
            if (self.child) |child| v8.v8_Global_Dispose(child);
            allocator.free(self.key);
        }
    };

    /// Hold `child` - a Global the cache takes over, on failure too - for
    /// `owner`, whose wrapper is not made yet, under `key`; until then the
    /// hold is strong. Replaces an edge in the same key.
    pub fn deferEdge(self: *Self, owner: *runtime.Instance, key: []const u8, child: *v8.Value) error{OutOfMemory}!void {
        errdefer v8.v8_Global_Dispose(child);
        const edge = try self.edgeOf(owner, key, null);
        if (edge.child) |previous| v8.v8_Global_Dispose(previous);
        edge.child = child;
    }

    /// `owner`'s deferred edge under `key`, made - with no child - when it
    /// has none; OutOfMemory with nothing made.
    fn edgeOf(self: *Self, owner: *runtime.Instance, key: []const u8, field: ?u8) error{OutOfMemory}!*DeferredEdge {
        node_wrappers.noteWrapWaits(owner);
        const owners = self.edges_before_wrap.count();
        if (owners < small_deferred_map or owners >= self.prune_watermark) {
            self.pruneDeferredEdges();
            self.prune_watermark = @max(small_deferred_map, 2 * self.edges_before_wrap.count());
        }
        const generation = runtime.SlabAllocator.generationOf(owner);
        if (self.walks == 0) self.edges_guard.beforeInsert(&self.edges_before_wrap);
        const gop = try self.edges_before_wrap.getOrPut(self.allocator, owner);
        if (!gop.found_existing) {
            gop.value_ptr.* = .{ .generation = generation };
        } else if (gop.value_ptr.generation != generation) {
            // A dead owner's edges at a reissued address: not the newcomer's.
            gop.value_ptr.dispose(self.allocator);
            gop.value_ptr.* = .{ .generation = generation };
        }
        for (gop.value_ptr.edges.items) |*edge| {
            if (std.mem.eql(u8, edge.key, key)) return edge;
        }
        // An owner entry left with no edge on failure is harmless: it draws
        // nothing at the wrap, and a dead owner's is pruned.
        const owned_key = try self.allocator.dupe(u8, key);
        errdefer self.allocator.free(owned_key);
        try gop.value_ptr.edges.append(self.allocator, .{ .key = owned_key, .field = field, .child = null });
        return &gop.value_ptr.edges.items[gop.value_ptr.edges.items.len - 1];
    }

    /// Make the storage of `owner`'s deferred edge under `key` BEFORE its
    /// child is wrapped (engine.traceChildChecked on an owner script has not
    /// seen; lane traceerr1): the only allocation the edge needs comes
    /// first, so a failure changes nothing - no child wrapped for an edge
    /// that could not be kept - and a wrap that succeeds is always kept
    /// (`fillDeferredEdge`). An edge already in `key` is its own
    /// reservation, and keeps its child until the fill.
    pub fn reserveDeferredEdge(self: *Self, owner: *runtime.Instance, key: []const u8, field: ?u8) error{OutOfMemory}!void {
        _ = try self.edgeOf(owner, key, field);
    }

    /// Keep `child` - a Global the cache takes over, on failure too - in the
    /// edge `reserveDeferredEdge` made (or found) for `owner` under `key`,
    /// replacing what it held. Allocates only when the reservation is gone,
    /// which nothing between a reservation and its fill does.
    pub fn fillDeferredEdge(self: *Self, owner: *runtime.Instance, key: []const u8, child: *v8.Value) error{OutOfMemory}!void {
        if (self.reservedEdge(owner, key)) |edge| {
            if (edge.child) |previous| v8.v8_Global_Dispose(previous);
            edge.child = child;
            return;
        }
        return self.deferEdge(owner, key, child);
    }

    /// The child's wrap failed: a reservation `reserveDeferredEdge` made for
    /// it goes; an edge that was already there keeps its child.
    pub fn cancelDeferredEdge(self: *Self, owner: *runtime.Instance, key: []const u8) void {
        const deferred = self.edges_before_wrap.getPtr(owner) orelse return;
        for (deferred.edges.items, 0..) |edge, i| {
            if (!std.mem.eql(u8, edge.key, key)) continue;
            if (edge.child != null) return;
            edge.dispose(self.allocator);
            _ = deferred.edges.swapRemove(i);
            return;
        }
    }

    fn reservedEdge(self: *Self, owner: *runtime.Instance, key: []const u8) ?*DeferredEdge {
        const deferred = self.edges_before_wrap.getPtr(owner) orelse return null;
        if (deferred.generation != runtime.SlabAllocator.generationOf(owner)) return null;
        for (deferred.edges.items) |*edge| {
            if (std.mem.eql(u8, edge.key, key)) return edge;
        }
        return null;
    }

    /// End a deferred edge (engine.forgetTracedChild on an owner script has
    /// not seen). A no-op when there is none.
    pub fn forgetDeferredEdge(self: *Self, owner: *runtime.Instance, key: []const u8) void {
        const deferred = self.edges_before_wrap.getPtr(owner) orelse return;
        for (deferred.edges.items, 0..) |edge, i| {
            if (!std.mem.eql(u8, edge.key, key)) continue;
            edge.dispose(self.allocator);
            _ = deferred.edges.swapRemove(i);
            return;
        }
    }

    /// What `owner` keeps under `key` while it waits for its wrapper - a
    /// child's wrapper or a traced value - BORROWED; null when nothing waits
    /// (or what waits is a dead owner's at a reissued address, or a value a
    /// detached realm let go weak and the collector took).
    pub fn deferredEdge(self: *Self, owner: *runtime.Instance, key: []const u8) ?*v8.Value {
        const deferred = self.edges_before_wrap.getPtr(owner) orelse return null;
        if (deferred.generation != runtime.SlabAllocator.generationOf(owner)) return null;
        for (deferred.edges.items) |edge| {
            if (!std.mem.eql(u8, edge.key, key)) continue;
            const child = edge.child orelse return null;
            if (v8.v8_Global_IsEmpty(child)) return null;
            return child;
        }
        return null;
    }

    /// The owner's wrapper is made: draw the edges waiting for it, and let
    /// the strong holds go. Needs a current context, which every wrap has.
    fn drawDeferredEdges(self: *Self, instance: *runtime.Instance, generation: u64, wrapper: *v8.Object) void {
        var kv = self.edges_before_wrap.fetchRemove(instance) orelse return;
        self.edges_guard.noteRemoval(&self.edges_before_wrap);
        defer kv.value.dispose(self.allocator);
        if (kv.value.generation != generation) return;
        for (kv.value.edges.items) |edge| {
            // A reservation has no child; a child a detached realm let go
            // weak may be gone.
            const child = edge.child orelse continue;
            if (v8.v8_Global_IsEmpty(child)) continue;
            if (edge.field) |field| {
                invariant.assert(v8.v8_Object_SetTracedField(self.isolate.?, wrapper, field, child), @src());
                continue;
            }
            v8.v8_Object_SetPrivateRef(wrapper, edge.key.ptr, @intCast(edge.key.len), child);
        }
    }

    /// Drop the edges of owners freed unwrapped whose teardown did not end
    /// them (their slot's generation moved on): a backstop - an owner that
    /// can be freed unwrapped ends its edges in its teardown
    /// (engine.forgetTracedChild).
    fn pruneDeferredEdges(self: *Self) void {
        var iter = self.edges_before_wrap.iterator();
        while (iter.next()) |kv| {
            if (runtime.SlabAllocator.generationOf(kv.key_ptr.*) == kv.value_ptr.generation) continue;
            kv.value_ptr.dispose(self.allocator);
            // Removing during iteration: the map's own tombstone removal
            // leaves the iterator valid, and noting it never rehashes.
            self.edges_before_wrap.removeByPtr(kv.key_ptr);
            self.edges_guard.noteRemoval(&self.edges_before_wrap);
        }
    }

    /// A map of fewer owners than this is pruned on every `deferEdge` - a walk
    /// that cheap costs less than the edges it lets go; past it, pruning is
    /// amortized (`prune_watermark`).
    const small_deferred_map = 64;

    /// Whether an edge waits here for `instance`'s wrapper, holding its child
    /// (an owner traced from before any realm wrapped it): a world that
    /// wraps it has its wrapper here made, which draws them
    /// (protocol_worlds.wrapped; lane worlds2). A reservation holds nothing,
    /// and a dead owner's edges at a reissued address are not `instance`'s.
    pub fn hasDeferredEdges(self: *Self, instance: *runtime.Instance) bool {
        if (self.edges_before_wrap.count() == 0) return false;
        const deferred = self.edges_before_wrap.getPtr(instance) orelse return false;
        if (deferred.generation != runtime.SlabAllocator.generationOf(instance)) return false;
        for (deferred.edges.items) |edge| {
            if (edge.child != null) return true;
        }
        return false;
    }

    /// The edges waiting for their owners' wrappers, in this cache.
    pub fn deferredEdgeCount(self: *const Self) usize {
        var total: usize = 0;
        var iter = self.edges_before_wrap.valueIterator();
        while (iter.next()) |deferred| total += deferred.edges.items.len;
        return total;
    }

    /// Every deferred edge's hold, at the realm's end.
    /// The weak handle `detach` kept, at the cache's end.
    fn disposeDetachedHolder(self: *Self) void {
        const holder = self.detached_holder orelse return;
        self.detached_holder = null;
        v8.v8_Global_Dispose(holder);
    }

    fn disposeDeferredEdges(self: *Self) void {
        var iter = self.edges_before_wrap.valueIterator();
        while (iter.next()) |deferred| deferred.dispose(self.allocator);
        self.edges_before_wrap.deinit(self.allocator);
        self.edges_before_wrap = .empty;
        self.edges_guard = .{};
    }

    /// Initialize a new wrapper cache
    ///
    /// Creates an empty HashMap ready to cache wrappers.
    ///
    /// ## Parameters
    /// - allocator: Memory allocator for the map and the pool of records
    /// - context: V8 Context this cache belongs to
    ///
    /// ## Returns
    /// Initialized WrapperCache
    pub fn init(allocator: std.mem.Allocator, context: *v8.Context) !Self {
        return .{
            .allocator = allocator,
            .context = context,
        };
    }

    /// Clean up cache resources
    ///
    /// Lets go of every cached wrapper and frees the pool.
    /// Should be called when the V8 Context is destroyed.
    /// This also calls gc.onObjectFreed for each instance to ensure
    /// type-specific deinit is called (the collector may never find a wrapper
    /// dead during shutdown).
    pub fn deinit(self: *Self) void {
        // The pool gives no chunk back from here: the sweeps below free
        // records while they walk them, and
        // `endStorage` frees every chunk at the end.
        self.beginPoolWalk();

        // The nodes this realm queued for deferred teardown go first, while
        // the cache can still answer whether one was wrapped again. Its end
        // (context_manager.removeContextByKey) drained them already, unless it
        // ended some other way.
        self.drainDeferred();
        self.stateless.end();

        // Mark as tearing down to prevent re-entrant access during cleanup.
        // When a teardown calls markInstanceCleanedUp, it will be a no-op.
        self.is_tearing_down = true;

        // The realm's records no wrapper owns - its end drained them
        // already, unless it ended some other way.
        self.finalizers.drain();

        // PHASE 0: wrappers already collected whose finalizer has not run -
        // it would find this cache gone. Run them now.
        self.finalizePending();

        // PHASE 1: End every weak arm first - a boxed record's, a weak-handle
        // record's - so that no first pass fires for one during cleanup. (A
        // traced record a collection takes while the sweep below runs - a
        // teardown can collect - only joins the wait, and is finalized after
        // the sweep.)
        {
            var iter = self.records();
            while (iter.next()) |entry| disarm(entry);
        }

        // PHASE 2: Now clean up all entries.
        // (No dump of the entries' instances here: an entry's slot may be
        // another thread's object by now - the slab is the Browser's - and
        // nothing of it but its stamp is read until `slotReissued` says it is
        // still the entry's.)
        log.debug("[wrapper_cache.deinit] cache={*} PHASE 2: Processing {} entries", .{ self, self.listed });
        // Each entry leaves its instance before anything of it is torn down, so
        // that only the entries still to come answer - never one freed
        // below. A teardown here runs a type's own steps, and they can reach
        // this cache: a response body freed ends its fetch's body, and mark
        // resource timing makes a PerformanceResourceTiming and asks whether
        // it is wrapped (engine.hasWrapper, through `get`). Left in the map,
        // a handled entry answered for whatever object the slab gave its
        // address next - "wrapped", by a freed record's wrapper - and that
        // object was never freed (lane exitleak1: the runner's intermittent
        // groups of 5 and 6 leaked blocks at exit). `set` refuses while the
        // cache is torn down, so nothing joins what this walks either.
        var iter = self.records();
        var processed: usize = 0;
        var skipped_cleaned: usize = 0;
        var skipped_started: usize = 0;
        while (iter.next()) |entry| {
            self.unlist(entry);
            processed += 1;
            const instance = entry.instance;

            // Only call deinit if not already cleaned up externally
            // Check both:
            // 1. instance_already_cleaned flag (set by markAsCleanedUp)
            // 2. isCleanupStarted flag (set at the start of the instance's teardown)
            // The second check catches cases where markAsCleanedUp couldn't set the flag
            // (e.g., if is_tearing_down was already true or entry wasn't found)
            //
            // CRITICAL: Also check if the instance has been reused (its slot's generation
            // moved). The SlabAllocator can reuse memory addresses multiple times. If the
            // instance at this address is different from what we cached, we must NOT call
            // onObjectFreed as it would deinit the wrong object.
            const is_reused = slotReissued(entry);
            const is_started = !entry.bits.world_counted and !is_reused and runtime.instance_lifecycle.isCleanupStarted(instance);
            if (entry.bits.world_counted) {
                // An isolated world's wrapper of a node, at its world realm's
                // end: the wrapper - script may still hold it - reaches the
                // node no more, and its reference goes with the record below.
                // The node is its tree's and its counts', never this sweep's.
                letGo(entry, .sever);
            } else if (entry.bits.instance_already_cleaned) {
                letGo(entry, .sever);
                skipped_cleaned += 1;
                // Its teardown began under its live wrapper (markAsCleanedUp),
                // and the finalizer that would have freed the storage it left
                // will not run. Inside the realm's coordinated teardown the
                // coordinator returns it after the teardown's LAST phase
                // (releaseDeferredStorage), not here: a teardown later in this
                // sweep can still read it, and a slot returned now could be
                // reissued under that read by an allocation the sweep makes.
                // Outside one, it stays as it did (lane unwrapped1).
                if (!is_reused and runtime.instance_lifecycle.isCleanedUp(instance) and
                    !wrappedElsewhere(instance, self))
                    runtime.cleanup_coordinator.deferStorageRelease(instance, entry.stamp.generation);
            } else if (is_reused) {
                // Its slot holds another object now, or none: the wrapper
                // must not reach it. Nothing of the instance is torn down:
                // it is not this entry's.
                letGo(entry, .sever);
                log.debug("[wrapper_cache.deinit] SKIP_REUSED instance={*}", .{instance});
            } else if (is_started) {
                skipped_started += 1;
                // Its owner tore it down and left the storage: free that, and
                // only that - deinit has run. Inside a coordinated teardown,
                // after its last phase (the coordinator), as for an entry
                // `instance_already_cleaned`: returned here, mid-sweep, the
                // slot was the next allocation of any type's (the slab's free
                // list is LIFO) while a teardown later in this sweep could
                // still read it (lane pageretention1; unwrapped1's rule).
                if (runtime.instance_lifecycle.isCleanedUp(instance)) {
                    letGo(entry, .sever);
                    if (runtime.cleanup_coordinator.isContextTearingDown()) {
                        runtime.cleanup_coordinator.deferStorageRelease(instance, entry.stamp.generation);
                    } else {
                        runtime.gc.releaseStorage(instance);
                    }
                } else letGo(entry, .keep);
            } else if (isRealmWindow(instance)) {
                // A Window entry this sweep meets is no realm's own: the
                // realm's end takes its Window's entry out before the sweep
                // (context_manager.removeContextByKey). A Window is freed by
                // its own realm's end, never by another realm's cache: only
                // the wrapper goes (lane winslot1, E3).
                letGo(entry, .sever);
            } else if (wrappedElsewhere(instance, self)) {
                // Another realm's cache still wraps it; that one frees it.
                letGo(entry, .keep);
            } else {
                // The wrapper may outlive this realm (script elsewhere holds
                // it): it must not reach the instance freed next.
                letGo(entry, .sever);
                // Call GC integration to invoke type-specific deinit
                // This is essential for cleanup since the collector may never find the wrapper dead during shutdown
                runtime.gc.onObjectFreed(instance);
            }

            // The record goes - reading nothing of an instance this pass
            // freed.
            self.freeCell(entry);
        }

        // The anchored records a collection took while the sweep ran.
        self.finalizePending();

        log.debug("[wrapper_cache.deinit] Summary: processed={}, skipped_cleaned={}, skipped_started={}", .{ processed, skipped_cleaned, skipped_started });
        // The realm's node wrappers are the agent's (node_wrappers): their
        // owed releases ran before the realm's teardown judged its trees
        // (context_manager.removeContextByKey), and no node is freed here
        // (refcount step 7b).
        self.endStorage();
    }

    /// The cache's own memory, once every record is freed (`deinit`,
    /// `deinitWithoutCallbacks`).
    fn endStorage(self: *Self) void {
        // The figure's one prediction, checked: logged when it was wrong,
        // and for every cache that saw a wrapper die when a runner asked for
        // the counts' diagnostics (CRANE_REFCOUNT_CHECK: the positive control
        // that shows the line can reach a sweep's log at all, as the dying
        // trees' line - dom.refcount_teardown).
        if (self.mispredicted != 0 or (self.deaths != 0 and @import("dom").refcount.diagnosticsOn()))
            log.warn("wrapped instances: {d} wrapper(s) found dead by this cache's collections, {d} weak-handle record(s) taken out of the figure while their wrapper lived", .{ self.deaths, self.mispredicted });
        // A stale cached `document` (lane docfast1) is no longer its agent's
        // to point.
        if (self.document_cache_stale) |count| count.* -|= 1;
        self.document_cache_stale = null;
        self.unregister();
        self.plain.close(self.allocator);
        self.world_nodes.close(self.allocator);
        self.held.close();
        @import("plain_object_wrap.zig").close(self);
        invariant.assert(self.listed == 0, @src());
        self.world_records.deinit(self.allocator);
        self.pending_before_wrap.deinit(self.allocator);
        self.unwrapped_traced_owners.deinit(self.allocator);
        self.disposeDeferredEdges();
        self.disposeDetachedHolder();
        self.freeChunks();
    }

    /// Clean up cache without calling onObjectFreed callbacks.
    /// Used during context manager teardown to avoid use-after-free
    /// when cleaning up cross-context references (e.g., iframe Windows).
    ///
    /// During normal operation, onObjectFreed is called to trigger
    /// type-specific cleanup. During teardown, all instances will be
    /// batch-freed anyway, so calling individual deinit functions
    /// can cause crashes if they reference already-freed memory.
    ///
    /// No finalizer of this cache's runs after it: the records waiting for
    /// one leave the agent's queue first (`orphanPending`), and every live
    /// record's wrapper is let go of - a boxed one's weak arm ends with its
    /// Global, an anchored one's anchor stops naming the record - before the
    /// pool goes.
    pub fn deinitWithoutCallbacks(self: *Self) void {
        // Mark as tearing down to prevent re-entrant access
        self.is_tearing_down = true;
        // No chunk goes back before `endStorage` frees them all (`deinit`).
        self.beginPoolWalk();

        // The realm's records no wrapper owns: each is disarmed and its host
        // data freed, exactly once, as at any realm end.
        self.finalizers.drain();

        // Collected records waiting for their finalizer: nothing of theirs
        // runs now either; they go.
        self.orphanPending();
        // And the nodes they queued for deferred teardown: forgotten, their
        // instances going with the batch free like every other here.
        if (self.deferred) |queue| queue.dropOwner(self);

        // Every live record: its wrapper let go of (its instance goes with
        // the batch free, after this), then the record.
        {
            var iter = self.records();
            while (iter.next()) |entry| {
                self.unlist(entry);
                letGo(entry, .keep);
                self.freeCell(entry);
            }
        }
        self.endStorage();
    }

    /// Join its agent's live caches (`isolate`'s: the realm's, whose wrapper
    /// `set` is storing) - on first use, when this cache's address is final
    /// (callers copy `init`'s result into place) - and have the agent's
    /// collections ask its caches about their wrappers (`processWeak`,
    /// `dropped`: installed once per isolate, by its first cache). A cache of
    /// an isolate createAgent did not make joins none, and holds every
    /// wrapper by a weak Global (a boxed record): no collection would find
    /// an anchored record's wrapper dead.
    fn register(self: *Self, isolate: *v8.Isolate) void {
        if (self.registered) return;
        self.isolate = isolate;
        const protocol_agents = @import("protocol_agents.zig");
        const caches = protocol_agents.cachesOf(isolate) orelse return;
        caches.append(protocol_agents.allocatorOf(isolate), self) catch return;
        self.peers = caches;
        self.registered = true;
        // The anchors' registry, whose weak processing calls the caches',
        // is made with the agent's node wrapper registry.
        node_wrappers.prepareHolderTracing(isolate);
        if (recordOfCaches(caches).deferred_teardown) |queue| queue.dead_objects.beside = .{ .of = caches, .letGo = &letGoOfEmpties };
        self.anchors = v8.v8_Isolate_SetPlatformWrapperHooks(isolate, caches, &processWeak, &dropped, &changed, &finalizeCollected, &endPlainRun, &drained, &diedTogether, &collectionOver);
        if (self.anchors) v8.v8_Isolate_SetUnwrappedTracedHook(isolate, &traceUnwrapped);
        if (self.anchors and !self.world) self.names = young_objects.install(isolate, caches);
    }

    fn unregister(self: *Self) void {
        self.anchors = false;
        if (!self.registered) return;
        const caches = self.peers orelse return;
        for (caches.items, 0..) |c, i| {
            if (c == self) {
                _ = caches.swapRemove(i);
                break;
            }
        }
        // The list's memory goes with its last cache (and with its agent,
        // `endAgent`).
        if (caches.items.len == 0) {
            const alloc = if (self.isolate) |iso| @import("protocol_agents.zig").allocatorOf(iso) else self.allocator;
            caches.clearAndFree(alloc);
        }
        self.registered = false;
        self.peers = null;
    }

    /// The wrapper `instance` already has, BORROWED - a node's one wrapper
    /// whatever realm made it (its alias), else this cache's live entry -
    /// or null when script has not seen it. What a constructor whose
    /// instance was wrapped while it was made returns, instead of binding
    /// the object V8 made for NewTarget (which `set` refuses).
    pub fn existingWrapper(self: *Self, instance: *runtime.Instance) ?*v8.Object {
        if (instance.vtable.counted != null and !self.world) return node_wrappers.wrapperOfInstance(instance);
        const entry = self.recordOf(instance) orelse return null;
        if (entry.bits.instance_already_cleaned or slotReissued(entry)) return null;
        return entry.handle();
    }

    /// [wrap_tracking] The object a wrap bound to `instance` was severed and
    /// disposed because this cache could not take it: `set` failed (its
    /// record could not be allocated) - template_registry's
    /// failed insert, a constructor's unbound receiver. When that object was
    /// the instance's last - no wrapper of it in this cache or another
    /// realm's, none in a node's slot, and it is no realm's Window - the
    /// binding is marked gone, as `finalizeEntry` marks a collected one, so
    /// that `instance_lifecycle.provablyUnwrapped` tells the truth: nothing
    /// in script reaches the instance, and an owner may free it
    /// (gc.releaseOwned, gc.releaseFailedConstruction, a node's teardown).
    /// Left marked, it read reachable for good with no engine object behind
    /// it, and nothing could ever free it (lane flakes4, queue 85; Blink has
    /// no such state: DOMDataStore::SetWrapper fails only for an object
    /// already wrapped, third_party/blink/renderer/platform/bindings/
    /// dom_data_store.h).
    pub fn discardedBind(self: *Self, instance: *runtime.Instance) void {
        if (isRealmWindow(instance)) return;
        if (instance.vtable.counted != null) {
            if (node_wrappers.slotOfInstance(instance)) |slot| if (!slot.isEmpty()) return;
        }
        if (self.existingWrapper(instance) != null) return;
        if (wrappedElsewhere(instance, self)) return;
        runtime.instance_lifecycle.markWrapperGone(instance);
    }

    /// Get cached wrapper for an instance
    ///
    /// ## Parameters
    /// - instance: The Zig instance to look up
    ///
    /// ## Returns
    /// The wrapper's handle if cached, BORROWED (`Cell.handle`), null
    /// otherwise
    pub inline fn get(self: *const Self, instance: *runtime.Instance) ?*v8.Object {
        // A node's wrapper is in its own slot, whatever realm asks
        // (node_wrappers): never in a cache - but an isolated world's, which
        // its world realm's cache keeps (`world`).
        if (instance.vtable.counted != null and !self.world) return node_wrappers.wrapperOfInstance(instance);
        if (self.recordOf(instance)) |entry| return entry.handle();
        return null;
    }

    /// Take `wrapper` - a fresh `Global<Object>*` the binding made, OWNED by
    /// the caller until this succeeds - as `instance`'s wrapper in this
    /// realm, and answer the handle the caller holds it by from here,
    /// BORROWED (`Cell.handle`): the cache's record for a platform object's
    /// wrapper - `wrapper`'s box is gone then, disposed once the record's
    /// reference holds the object - `wrapper` itself for an object with no
    /// platform anchor (a realm's global: a boxed record), and for a NODE its
    /// slot's handle (node_wrappers.adopt and arm: the wrapper redesign's P2
    /// and P4, the node's wrapper is its agent's, a TracedReference in its
    /// own slot, never in a cache). On an error nothing was taken and
    /// `wrapper` is still the caller's.
    pub fn set(
        self: *Self,
        instance: *runtime.Instance,
        wrapper: *v8.Object,
        isolate: *v8.Isolate,
    ) !*v8.Object {
        return self.setConstructed(instance, wrapper, isolate, 0);
    }

    /// `set` for the receiver of a script-called constructor, whose
    /// `instance` that same binding call created: `stamp` is when, on its
    /// agent's callback clock (`Cell.fresh`; 0: not fresh). Only the
    /// constructor trampoline calls it, and only for an instance nothing
    /// wrapped while it was made (interface.adoptExistingWrapper returns
    /// first). A node takes no stamp: its wrapper is its slot's, and its
    /// end frees no node.
    pub fn setConstructed(
        self: *Self,
        instance: *runtime.Instance,
        wrapper: *v8.Object,
        isolate: *v8.Isolate,
        stamp: u32,
    ) !*v8.Object {
        // A cache being torn down takes no wrapper: its sweep (`deinit`)
        // walks the records, and one listed now would be met or not as its
        // place fell - a wrapper whose instance the sweep then never
        // freed. The object stays its maker's to free (releaseIfUnwrapped
        // finds it unwrapped). A node of a realm being torn down is not
        // wrapped either: the teardown under way frees it.
        if (self.is_tearing_down) return error.CacheTornDown;
        self.register(isolate);
        const counted = instance.vtable.counted != null;
        if (counted and !self.world) return self.setNode(instance, wrapper, isolate);

        // An instance has ONE wrapper in a world. One that is live already
        // is never replaced: every edge drawn on it - a traced child, a
        // [SameObject] value - would go with it (a template's content was
        // freed this way when a constructor bound the template to
        // NewTarget's object, PR-M1). A constructor whose instance was
        // wrapped while it was made returns that wrapper instead
        // (interface.zig, `adoptExistingWrapper`). Only an entry left by a
        // torn-down instance (or, in an isolated world's table, by a dead one
        // at a reissued address) gives way below - and a realm's Window, whose wrapper is its realm's
        // global object, bound here when the realm is made: none of its edges
        // hang on a cached wrapper (protocol_tracing.zig holderOf hangs them
        // on the global object).
        const replaced = self.recordOf(instance);
        if (replaced) |existing| {
            if (!existing.bits.instance_already_cleaned and !slotReissued(existing) and !isRealmWindow(instance))
                return error.AlreadyWrapped;
        }

        if (self.world) try self.world_records.reserve(self.allocator);
        const entry = try self.allocCell(instance, stamp);
        errdefer self.freeCell(entry);
        // An isolated world's wrapper of a node takes its own reference on
        // the node (`Bits.world_counted`), before anything can see the
        // wrapper - as node_wrappers.adopt's step 1 does for the main
        // world's. Released when the record is freed, on every path.
        var world_node: ?*anyopaque = null;
        if (counted) {
            world_node = runtime.lifetime.wrapperAcquired(instance) orelse return error.NotANode;
            entry.bits.world_counted = true;
        }

        // An existing entry here is a dead or torn-down instance's, or a
        // realm's Window's (a live one was refused above): it is let go of
        // as `remove` lets go of one - its wrapper severed, unless it is the
        // realm's global - before its place is taken.
        if (replaced) |old_entry| {
            log.debug("[set] replacing existing wrapper for instance={*} old_entry={*} new_entry={*}", .{ instance, old_entry, entry });
            const holder = old_entry.cache();
            holder.unlist(old_entry);
            letGo(old_entry, if (isRealmWindow(instance)) .keep else .sever);
            holder.freeCell(old_entry);
        }
        self.list(entry);

        // The cache's handle. A platform object's wrapper - an object
        // platform_anchor.bind bound, behind its proxy or not - is held by
        // the record itself, and its anchor names the record: by a weak
        // Global made in the record when V8 would not drop the wrapper in a
        // young collection (`heldByWeakHandle`), by a droppable traced
        // reference otherwise. Anything else (a realm's global) is held by
        // the caller's Global.
        const facts = wrapperFactsOf(instance);
        // An isolated world's node wrapper is always held by a traced
        // reference: the walk keeps it with its node's tree
        // (`traceWorldEntry`), which a weak handle would not let it - it
        // waits for a full collection, as every main-world node wrapper does
        // since the wrapper redesign.
        if (self.anchors and !counted and heldByWeakHandle(facts)) {
            // Armed weak from here; `wrapper`, the caller's box, holds the
            // object until this function's end.
            if (v8.v8_WrapperCell_AttachWeak(isolate, wrapper, entry.raw(), !self.world)) {
                entry.bits.weak_handle = true;
                entry.bits.boxed = false;
                self.mayBeReset(entry);
            }
        } else if (self.anchors and v8.v8_WrapperCell_Attach(isolate, wrapper, entry.raw(), !self.world)) {
            entry.bits.boxed = false;
            // A world's wrapper of a node that keeps values for script (a
            // listener, a registered observer: refcount step 8) is one
            // young-generation collections keep, as the main world's is
            // (node_wrappers.adopt): the walk traces those values only while
            // the node is held, and this wrapper may be its only hold.
            if (world_node) |node| if (runtime.lifetime.keepsValues(node)) v8.v8_NodeWrapper_KeepInYoungCollections(isolate, @ptrCast(entry), true);
        }
        if (entry.bits.boxed) entry.wrapper = @ptrCast(wrapper);

        // What the instance holds, for the collector's schedule (the one
        // call: v8_wrapper.cpp, "What the instances behind non-node wrappers
        // hold") - in an agent's realm; a cache of no agent's isolate
        // reports nothing. Here, before anything below allocates: the record
        // is listed, and a full collection that found it with nothing noted
        // would count it by itself (`heldAgain`), so that it was counted twice
        // (GitHub #1645).
        // (A node's own memory is counted by its Browser - dom_memory - not
        // here: an isolated world's node wrapper adds nothing to the figure.)
        if (self.registered and !counted) noteWrapped(isolate, entry, facts);

        // Pending-activity keeps placed before the wrapper existed. When
        // wrapping an instance of another realm in its group (e.g. an isolated
        // world wrapping a main-realm object), inherit the canonical count from
        // its own realm's cache without removing `pending_before_wrap` there.
        const own_cache: ?*Self = cacheOf(instance);
        if (own_cache != null and own_cache.? != self) {
            entry.bits.pending_activity = own_cache.?.pendingActivityCount(instance, entry.stamp.generation);
        } else if (self.pending_before_wrap.fetchRemove(instance)) |held| {
            self.pending_guard.noteRemoval(&self.pending_before_wrap);
            if (held.value.generation == entry.stamp.generation) entry.bits.pending_activity = @intCast(@min(held.value.count, std.math.maxInt(Cell.Keeps)));
        }
        // Edges traced from the instance before script saw it.
        self.drawDeferredEdges(instance, entry.stamp.generation, wrapper);
        // Owner is now wrapped (in its own realm or an isolated world): its
        // wrapper's HolderAnchor traces its TracedHold values from here on.
        if (own_cache) |oc| oc.unwrapped_traced_owners.remove(instance);
        // In a Browser that made an isolated world: this wrapper and the
        // object's wrappers in the other realms of its group keep each other,
        // and a world's wrap of an object whose edges still wait in its own
        // realm's cache gets them drawn on its wrapper there
        // (protocol_worlds.wrapped; lane worlds2, queue 143 and 144). Before
        // the record is armed: `wrapper`, the caller's box, holds the object
        // strongly until then, across the allocations this makes.
        if (protocol_worlds_mod.realmMayHaveWorlds(instance.ctx)) protocol_worlds_mod.wrapped(instance, wrapper, self);
        // (A holder of nodes was bound to its HolderAnchor with the wrapper -
        // platform_anchor.bind - so a collection that keeps this wrapper
        // keeps the wrappers of what it holds for script: the redesign's P6,
        // design 4.4 "Holders"; Blink's holders trace their Member<Node>s.)
        // (A node never gets here: its wrapper is its agent's, in its own
        // slot - `setNode` - a constructor's included, and the walk keeps it.)
        // (A weak-handle record is armed already: where it was attached,
        // or where the edges just drawn made a traced record one -
        // `changed`.)
        if (shouldBeStrong(entry) and self.detached_holder == null) {
            self.makeStrong(entry);
        } else {
            if (entry.bits.boxed) armWeak(entry);
            if (self.detached_holder != null) syncEntry(entry);
        }

        if (entry.bits.boxed) return wrapper;
        if (!self.world and !counted) entry.bits.lone = plainFactsOf(instance).isLone(instance);
        // The record's reference holds the wrapper from here; until here the
        // caller's box did, across everything above that allocates.
        v8.v8_Object_Dispose(wrapper);
        return entry.handle();
    }

    /// `set` for a node: its wrapper goes into the node's own slot, its
    /// agent's, with its anchor on the agent's C++ heap (node_wrappers.adopt)
    /// - then, as for every wrapper, the edges traced from it before script
    /// saw it. Nothing else is written on the wrapper: the walk keeps a
    /// tree's wrappers (the wrapper redesign's P7 deleted node tracing's
    /// edges and the upward closure), so a wrapper nothing else changes stays
    /// an unmodified API object V8 may drop in a scavenge (design 4.11, P8)
    /// and a wrap makes exactly one wrapper.
    fn setNode(self: *Self, instance: *runtime.Instance, box: *v8.Object, isolate: *v8.Isolate) !*v8.Object {
        const generation = runtime.SlabAllocator.generationOf(instance);
        const adopted = try node_wrappers.adopt(isolate, instance, box);
        // Held strongly - by `box`, which `arm` disposes - while the deferred
        // edges are drawn: they allocate, and a collection then must not take
        // this wrapper.
        defer node_wrappers.arm(isolate, instance, adopted);
        // Edges traced from the node before script saw it.
        self.drawDeferredEdges(instance, generation, adopted.handle);
        self.unwrapped_traced_owners.remove(instance);
        return adopted.handle;
    }

    /// Clear the entire cache
    ///
    /// Lets go of all cached wrappers and tears their instances down. Useful for testing or explicit cache invalidation.
    pub fn clear(self: *Self) void {
        // The sweep below frees records while it walks them: the pool
        // gives its empty chunks back when it is done.
        self.beginPoolWalk();
        defer self.endPoolWalk();

        // Collected entries waiting for their finalizer run it now, and the
        // nodes they queued are torn down.
        self.finalizePending();
        self.drainDeferred();

        // PHASE 1: End every weak arm first, as `deinit` does.
        {
            var iter = self.records();
            while (iter.next()) |entry| disarm(entry);
        }

        // PHASE 2: Now clean up all entries. (A teardown run here can wrap a
        // new object, `set`.)
        var iter = self.records();
        while (iter.next()) |entry| {
            self.unlist(entry);
            const instance = entry.instance;

            // Call GC integration to invoke type-specific deinit - unless
            // another realm's cache still wraps the instance. The wrapper of
            // an instance freed here reaches it no more.
            if (entry.bits.world_counted) {
                // An isolated world's node wrapper: its reference goes with
                // the record, the node stays its counts'.
                letGo(entry, .sever);
            } else if (!wrappedElsewhere(instance, self)) {
                letGo(entry, .sever);
                runtime.gc.onObjectFreed(instance);
            } else letGo(entry, .keep);

            self.freeCell(entry);
        }
        // The anchored records a collection took while the entries were torn
        // down.
        self.finalizePending();
        self.disposeDeferredEdges();
    }

    /// Mark an entry as already cleaned (instance deinit already called)
    ///
    /// This is used when the instance is being cleaned up by other means.
    /// We mark it so that wrapper_cache.deinit() won't call onObjectFreed
    /// again (double-free).
    ///
    /// We don't let go of the wrapper here because we might still be in
    /// JavaScript execution context. That happens during
    /// wrapper_cache.deinit(), or when the wrapper is collected.
    ///
    /// ## Parameters
    /// - instance: The Zig instance that has been cleaned up
    ///
    /// ## Returns
    /// true if entry was found and marked, false if not in cache
    pub fn markAsCleanedUp(self: *Self, instance: *runtime.Instance) bool {
        // Skip during teardown: the cache's end is letting go of every entry.
        //
        // Instead, callers should use runtime.instance_lifecycle.markCleanupStarted()
        // which uses a SEPARATE tracking data structure that's safe to access
        // during teardown. The wrapper_cache.deinit loop already checks
        // isCleanupStarted() before calling gc.onObjectFreed.
        if (self.is_tearing_down) {
            return false;
        }

        if (self.recordOf(instance)) |entry| {
            // Mark as already cleaned - deinit will skip onObjectFreed
            entry.bits.instance_already_cleaned = true;
            // The instance is gone, its wrapper not: script may still hold
            // it. Weak from here, whatever held it before - its finalizer,
            // which skips an instance whose cleanup started, frees the
            // storage the teardown left (releaseStorage). It used to be held
            // strongly until the page ended, a wrapper and an instance a
            // torn-down object, and with it everything it reaches.
            if (entry.bits.strong) self.makeWeak(entry);
            return true;
        }
        return false;
    }

    /// Remove a specific entry from the cache
    ///
    /// Removes the entry completely: the cache lets go of the wrapper, which
    /// - if script still holds it - reaches its instance as before, cached
    /// no more. Use markAsCleanedUp() instead if still in JS execution
    /// context.
    ///
    /// ## Parameters
    /// - instance: The Zig instance to remove from cache
    ///
    /// ## Returns
    /// true if entry was found and removed, false if not in cache
    pub fn remove(self: *Self, instance: *runtime.Instance) bool {
        if (self.recordOf(instance)) |entry| {
            if (entry.cache() != self) return false;
            self.unlist(entry);
            letGo(entry, .keep);
            self.freeCell(entry);
            return true;
        }
        return false;
    }

    /// The walk named `instance`'s node (protocol_worlds.traceWorldWrappers,
    /// in a collection's atomic pause): this world cache's wrapper of it is
    /// kept - its traced reference traced through the collection's visitor,
    /// as engine.traceNodeWrapper traces a node's own slot. A record held by
    /// a weak handle (a wrapper the binding changed) is not: only script
    /// keeps it. Read-only; nothing allocated.
    pub fn traceWorldEntry(self: *const Self, instance: *runtime.Instance, visitor: *anyopaque) void {
        const entry = self.recordOf(instance) orelse return;
        const bits = entry.bits;
        if (!bits.in_use or bits.boxed or bits.weak_handle or bits.collected) return;
        if (entry.wrapper == null) return;
        // The record's first word IS the TracedReference (`Cell.wrapper`).
        v8.v8_NodeTracer_TraceSlot(visitor, @ptrCast(entry));
        // What the world keeps for the node, as the walk traces what the page does (dom.wrapper_tracing).
        if (!bits.world_counted) return;
        const kept = entry.kept().*;
        if (kept.isEmpty()) return;
        inline for (node_rare_data.object_holds) |field| if (node_rare_data.get(kept, field)) |hold| v8.v8_Tracer_TraceHeld(visitor, hold);
    }

    /// engine.keepWrapperInYoungCollections, one cache's record: this
    /// cache's wrapper of `instance` - a world's node wrapper
    /// (protocol_worlds.keepNodeWrappersInYoungCollections), or any realm's
    /// wrapper of an object that is no node (`keepWrapperInYoungCollections`,
    /// lane worlds2, GitHub #112) - has its record's droppable traced
    /// reference made a default one (`keep`): a root in a young-generation
    /// collection, traced by the walk in a full one as before
    /// (`traceWorldEntry`); or, `keep` false, droppable again, as the record
    /// was made. The record's address, the handle its borrowers hold, does
    /// not change. Nothing for an object this cache has not wrapped (a
    /// world's `set` asks for a node when it does), or for a record with no
    /// traced reference: a boxed one, or a weak handle - a wrapper V8 never
    /// drops in a scavenge (`heldByWeakHandle`).
    pub fn keepEntryInYoungCollections(self: *const Self, isolate: *v8.Isolate, instance: *runtime.Instance, keep: bool) void {
        const entry = self.recordOf(instance) orelse return;
        if (keep) traceable(entry);
        const bits = entry.bits;
        if (!bits.in_use or bits.boxed or bits.weak_handle or bits.collected) return;
        if (entry.wrapper == null) return;
        v8.v8_NodeWrapper_KeepInYoungCollections(isolate, @ptrCast(entry), keep);
    }

    /// The canonical pending-activity keep count for `instance` on its own
    /// realm's cache (lane rc9 Part B.2): read by another world's `set` when
    /// it wraps an already-kept instance.
    pub fn pendingActivityCount(self: *const Self, instance: *runtime.Instance, generation: u64) Cell.Keeps {
        if (self.is_tearing_down) return 0;
        if (self.recordOf(instance)) |entry| {
            if (entry.stamp.generation == generation) return entry.bits.pending_activity;
        }
        if (self.pending_before_wrap.get(instance)) |held| {
            if (held.generation == generation) return @intCast(@min(held.count, std.math.maxInt(Cell.Keeps)));
        }
        return 0;
    }

    /// engine.keepPlatformObjectAlive, another world's half
    /// (protocol_worlds.holdPendingActivityInOtherWorlds): increment the keep
    /// count on this world cache's wrapper of `instance`, if it has one.
    pub fn holdWorldEntryPendingActivity(self: *Self, instance: *runtime.Instance) void {
        if (self.is_tearing_down) return;
        const entry = self.recordOf(instance) orelse return;
        if (entry.stamp.generation != runtime.SlabAllocator.generationOf(instance)) return;
        entry.bits.pending_activity +|= 1;
        syncEntry(entry);
    }

    /// engine.releasePlatformObject, another world's half
    /// (protocol_worlds.releasePendingActivityInOtherWorlds): decrement one
    /// keep on this world cache's wrapper of `instance`, if it has one.
    pub fn releaseWorldEntryPendingActivity(self: *Self, instance: *runtime.Instance) void {
        if (self.is_tearing_down) return;
        const entry = self.recordOf(instance) orelse return;
        if (entry.stamp.generation != runtime.SlabAllocator.generationOf(instance)) return;
        if (entry.bits.pending_activity == 0) return;
        if (entry.bits.pending_activity != std.math.maxInt(Cell.Keeps)) entry.bits.pending_activity -= 1;
        if (entry.bits.pending_activity == 0) syncEntry(entry);
    }

    /// `instance`, a node, was torn down whatever its counts said (a forced
    /// realm end's coordinated teardown): this world cache's wrapper of it
    /// reaches it no more, and its reference is forgotten with the node - as
    /// node_wrappers.nodeDestroyed ends the main world's. Not while the
    /// cache is torn down: its sweep severs every record.
    pub fn worldNodeDestroyed(self: *Self, instance: *runtime.Instance) void {
        if (self.is_tearing_down or !self.world) return;
        const entry = self.recordOf(instance) orelse return;
        self.unlist(entry);
        letGo(entry, .sever);
        if (entry.bits.world_counted) {
            entry.bits.world_counted = false;
            runtime.lifetime.wrapperForgotten();
        }
        self.freeCell(entry);
    }

    /// Get cache statistics
    ///
    /// Returns the number of cached wrappers.
    /// Useful for debugging and monitoring.
    pub fn size(self: *const Self) usize {
        return self.listed;
    }
};

// No test lives in this file: a test block inside src/runtime/engines/v8/ is
// never collected (build.zig, "V8 engine tests"). The pool's and the map's
// tests are tests/v8/wrapper_cache_pool_test.zig and
// wrap1_platform_anchor_test.zig; the cache with mock wrappers is
// wrapper_cache_gc_test.zig.
