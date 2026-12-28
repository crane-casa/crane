//! What stands beside a platform object's JavaScript object is made when it is needed, and most objects die before (GitHub #650).
//!
//! What stands beside the wrapper of an object that is no node: its cache's record, an anchor on the C++ heap that the wrapper points
//! at, the anchor's entry in V8's pointer table, and a handle of V8's in the record (wrapper_cache.zig `Cell`). Most objects a page
//! makes it drops before the next collection - an event, a set of headers, a matrix, the walker of one loop - and for each of them the
//! last three were made and taken back: about 1,000 of the 2,560 instructions of `new EventTarget()` with its end, where Chrome's takes
//! 1,660. So a wrapper gets them one after another, each when something needs it:
//!
//! - it is YOUNG until a collection finds it alive: V8 has the object, the record has the object's address, and the object has the
//!   record's name;
//! - from there it is SETTLED: it has its anchor and the handle that its interface's are held by, and its record is like any other. (A
//!   weak handle in between would do for one that holds nothing for script, but V8 keeps the room of every weak handle that there ever
//!   was at once, 32 bytes, for good.);
//! - it is settled sooner when anybody takes hold of it (`settle`): an edge that its record notes, a keep, a walk that is to trace its
//!   wrapper (`WrapperCache.keepEntryInYoungCollections`); and when it is asked so often that the anchor is the shorter way
//!   (`recordAsked`).
//!
//! ## The record
//!
//! `Cell.Bits.named` says that it has no anchor. While it is young its `wrapper` word points at its own `same_object_owner` word, and
//! that has the address: so `Cell.handle` is a handle as any other, which whoever borrows it reads the object through. Nobody else reads
//! or writes either word of a young record: what would - an edge that the record notes, a keep that makes the wrapper strong - has it
//! settled first.
//!
//! ## The name
//!
//! The wrapper cannot point at its record, and V8's pointer table is what it does without. So the last of its internal fields has a
//! small integer below zero: the number of the record's chunk in the agent's table (`Names`), and the record's place there. Its
//! interface's template gives it one field more for that; an object of numbers (number_objects.zig) that has an instance needs none of
//! those that it has. A member called on the object asks for the anchor first, and goes by the name of one that has none
//! (v8_layout_reads.zig `signedPlatformLink`; v8_wrapper.cpp `namedRecordOf`).
//!
//! A name is not checked by a generation, which comes round again, but by the object: the record it leads to is this object's if its
//! word leads to this object. The name of an object whose record is another's by now, or is gone with its realm, leads nowhere, and so
//! does a number of the page's that looks like one: a member called on it ends as on a foreign object.
//!
//! ## The collections
//!
//! V8 moves objects and lets go of them in its collections alone, and each makes the addresses known in time (v8_wrapper.cpp, "YOUNG
//! OBJECTS", which says when V8 asks and what stops the process if it ever does not):
//! - in a YOUNG one, once it has copied what lives, `judge` reads of each young object where it went, or that it is dead. A dead one's
//!   record is from there what the record of any wrapper is that V8 found dead: it leaves its object and waits on the agent's queue for
//!   its end (wrapper_cache.zig `diedInRow`). A living one is settled at the collection's end (`collectionOver`), once.
//! - before a FULL one none is young (`settleAll`), and that is before V8 begins to MARK for it: an object that gets its anchor while V8
//!   marks is marked with all that it leads to, so that what is dead would live until the collection after. Those made while V8 marks
//!   are settled before it moves things, and live through that collection, as every new object does then.
//!
//! ## Isolated worlds
//!
//! In a page that has one (protocol_worlds.zig), as every page has that a DevTools client drives, the page's objects are young as in any
//! other. The world's own wrapper of one has all three from the start. The two are tied by a private property that each has for the other
//! (protocol_worlds.wrapped), which V8 follows whatever stands beside them; and where the world's was there first, the page's is made the long
//! way, which ties it (WrapperCache.wrapWaits).
//!
//! ## What keeps it true to V8
//!
//! `judge` reads two words that no public header of V8's describes: a page's flags, and the map word of an object that a young
//! collection copied (v8_layout_reads.zig `afterYoungCollection`). So:
//! - it does not compile for any V8 but the one these were read from (`read_from`). It is off in a build that says
//!   -Dv8-young-objects=false, and in no other: then every object has all three from the start, as before December 2026, and every test
//!   passes that way too;
//! - every build whose adapter is Debug - the unit tests, the bug-finding WPT run - has a weak handle of V8's beside each young object,
//!   and at every young collection what V8 said of it must be what was read here;
//! - tests/v8/node650_young_objects_test.zig walks at random over all that a page can do to such an object, in several agents at once.
//!
//! ## The others
//!
//! Gecko keeps its young DOM wrappers so: CycleCollectedJSRuntime::NurseryWrapperAdded puts the wrapper cache of an object whose wrapper
//! is in the nursery on a list, with no handle, and JSObjectsTenured asks each at the end of a minor collection whether its wrapper
//! survived (xpcom/base/CycleCollectedJSRuntime.cpp). Its engine has a call for the question, where V8 has a header's worth of facts.
//! Blink's wrapper points at the DOM object itself, which is on V8's C++ heap, and the object has a traced reference back from the start
//! (ScriptWrappable::wrapper_); WebKit's wrapper is allocated with its reference to the object inside, and the object points back
//! (JSDOMWrapperCache.h). Crane's objects live by their own counts, on no collected heap (src/AGENTS.md, "DOM lifetime"), so three
//! things stand between the two that neither has: what this file spares an object that needs none of them.

const std = @import("std");
const builtin = @import("builtin");
const invariant = @import("invariant");
const hot = invariant.hot;
const runtime = @import("runtime");
const adapter_options = @import("adapter_options");
const ffi = @import("ffi.zig");
const layout = @import("v8_layout.zig");
const isolate_templates = @import("isolate_templates.zig");
const protocol_agents = @import("protocol_agents.zig");
const wrapper_cache = @import("wrapper_cache.zig");
const WrapperCache = wrapper_cache.WrapperCache;
const Cell = wrapper_cache.Cell;
const Chunk = wrapper_cache.Chunk;

/// The V8 whose young collections `judge` reads, by the four numbers of its own v8-version.h. What Crane's archives of it have behind them
/// ("16.0.141.32-1": which build of it, build/archives.zig) is no part of that, and of no weight here.
const read_from = layout.versionNumber(16, 0, 141, 32);

/// In every build but one that was told not to: nobody loses this without hearing of it. Whoever moves the pin makes the build option's
/// default `false` with it (engine_build.zig), reads the new version's collections (v8_layout_reads.zig `afterYoungCollection` names the
/// files, v8_wrapper.cpp "YOUNG OBJECTS" the order of the steps), runs this file's tests with `read_from` changed, and only then turns
/// it on again.
pub const enabled = adapter_options.young_objects;
comptime {
    if (enabled and layout.v8_version != read_from) @compileError("young_objects.zig reads two words of V8's heap as V8 16.0.141.32 has them, and this is another V8: see `enabled`. Until its collections are read, build with -Dv8-young-objects=false, which costs a page about 1,000 instructions for every object that it makes and drops");
}

/// Whether V8 has a weak handle beside each young object, which says what `judge` must have read (builds whose adapter is Debug).
pub const compared = enabled and layout.compared;

/// How many internal fields a wrapper of `Interface` has beside those of its traced edges, which come first
/// (runtime.lifetime.tracedFieldsOf): the one for its name. A node's wrapper has none: a node's slot has its anchor from the start.
pub fn fieldsFor(comptime Interface: type) u8 {
    if (!enabled) return 0;
    // hasdecl: codegen writes the vtable pub into every interface; a test's own probe has none (tests/v8)
    return if (@hasDecl(Interface, "vtable") and runtime.lifetime.countedOf(Interface.State) == null) 1 else 0;
}

/// v8_wrapper.cpp's CraneYoungHooks, field for field.
pub const Hooks = extern struct {
    data: ?*anyopaque,
    judge: *const fn (?*anyopaque) callconv(.c) void,
    settle_all: *const fn (?*anyopaque) callconv(.c) void,
    settle: *const fn (?*anyopaque, *ffi.WrapperCell) callconv(.c) void,
    named: *const fn (?*anyopaque, u32) callconv(.c) ?*ffi.WrapperCell,
    is_young: *const fn (usize) callconv(.c) bool,
};

/// v8_wrapper.cpp's CraneYoungShared, field for field: what `take` reads and writes of the isolate's record. BORROWED, for the
/// isolate's life.
pub const Shared = extern struct {
    armed: *const bool,
    bytes_live: *usize,
    bytes_young: *usize,
    plain_wraps: *u64,
};

/// The most that the instances of an agent's newest wrappers hold before V8 is told of it (v8_wrapper.cpp kWrappedInstancesUntoldMost).
const untold_most = 32 << 20;

/// What a young record says (`Cell.Bits`), but for what the object adds (`Cell.Bits.lone`).
const young_bits: u32 = @bitCast(Cell.Bits{ .in_use = true, .listed = true, .weak_handle = true, .named = true });
const lone_bit: u32 = @bitCast(Cell.Bits{ .lone = true });

/// The names that lead to the records of an agent's wrappers with no anchor: a field of its storage (isolate_templates.IsolateTemplates).
pub const Names = struct {
    /// The agent's caches, whose list this is not (protocol_agents.AgentRecord.caches); null while there are none, and for an isolate
    /// that is no agent's.
    caches: ?*wrapper_cache.Caches = null,
    isolate: *ffi.Isolate = undefined,
    shared: Shared = undefined,
    /// The chunks of records by their numbers, OWNED: the storage's allocator's.
    slots: [*]Slot = undefined,
    /// How many numbers were given so far, and how many `slots` has room for.
    count: u32 = 0,
    room: u32 = 0,
    /// The first of the numbers that chunks gave back.
    free: u32 = none,
    /// How many young objects lived through the young collection under way.
    lived: usize = 0,
    /// The objects that were found by their names last, the last one first: a loop over a new list asks for one object again and again,
    /// and most such loops are short. An address is one object's from one collection to the next, and an object's record is its own until
    /// the cache lets go of the wrapper: both empty this (`collectionOver`, `forget`).
    asked: [2]Asked = @splat(.{}),

    const none = std.math.maxInt(u32);

    /// An object with no anchor, by its address, and what a member called on it knows it by (v8_layout_reads.zig `PlatformLink.word`).
    /// `left`: how often it is asked before it gets its anchor.
    const Asked = struct { object: layout.Tagged = 0, link: usize = 0, left: u32 = 0 };

    /// A chunk, or - its low bit set - the next free number.
    const Slot = extern union { chunk: *Chunk, word: usize };

    /// A chunk's records have five bits of a name, and the chunk's number the rest of its thirty.
    const place_bits = 5;
    const most = 1 << (30 - place_bits);
    comptime {
        std.debug.assert(Chunk.count <= 1 << place_bits);
    }

    pub fn deinit(self: *Names, allocator: std.mem.Allocator) void {
        if (self.room != 0) allocator.free(self.slots[0..self.room]);
        self.* = .{};
    }

    /// The record that `name` leads to, whoever has it; null when none has that name.
    pub inline fn recordNamed(self: *const Names, name: u32) ?*Cell {
        const number = name >> place_bits;
        const place = name & ((1 << place_bits) - 1);
        if (number >= self.count or place >= Chunk.count) return null;
        const slot = self.slots[number];
        if (slot.word & 1 != 0) return null;
        return &slot.chunk.cells[place];
    }

    /// `chunk` gets a number, which it has until `takeBack`. False without memory, or when a million and more have one.
    noinline fn give(self: *Names, chunk: *Chunk) bool {
        const number = if (self.free != none) number: {
            const number = self.free;
            self.free = @intCast(self.slots[number].word >> 1);
            break :number number;
        } else number: {
            if (self.count == self.room and !self.grow()) return false;
            self.count += 1;
            break :number self.count - 1;
        };
        self.slots[number] = .{ .chunk = chunk };
        chunk.number = number + 1;
        return true;
    }

    fn grow(self: *Names) bool {
        if (self.room == most) return false;
        const storage = isolate_templates.getTemplateStorage(self.isolate) orelse return false;
        const room = if (self.room == 0) 32 else self.room * 2;
        const slots = storage.allocator.alloc(Slot, room) catch return false;
        @memcpy(slots[0..self.count], self.slots[0..self.count]);
        if (self.room != 0) storage.allocator.free(self.slots[0..self.room]);
        self.slots = slots.ptr;
        self.room = room;
        return true;
    }

    /// `chunk`'s memory goes: its number is another's from here.
    pub fn takeBack(self: *Names, chunk: *Chunk) void {
        if (chunk.number == 0) return;
        const number = chunk.number - 1;
        chunk.number = 0;
        invariant.assert(self.slots[number].chunk == chunk, @src());
        self.slots[number] = .{ .word = @as(usize, self.free) << 1 | 1 };
        self.free = number;
    }

    /// Whether the wrapper that `record`, one of `cache`'s, was taken for may be young: the next young collection asks about it, and the
    /// record can be named. It may collect.
    fn ready(self: *Names, cache: *WrapperCache, record: *Cell) callconv(hot) bool {
        if (!self.shared.armed.*) if (!self.arm(cache, record.instance)) return false;
        const chunk = Chunk.of(record);
        return chunk.number != 0 or self.give(chunk);
    }

    /// The first after a collection, if no node came before it (young_nodes.zig). It makes an object of V8's, and that may collect.
    /// `instance`, whose wrapper is made next, may hold values for script by then which only its wrapper is to trace: an observer has had its
    /// callback since the first step of its constructor. So its realm's list of the unwrapped has it until it is wrapped
    /// (`WrapperCache.tracedByWrapper`), and a full collection empties no hold of its (GitHub #1671). Once a collection, where every
    /// constructor of such an object would have had to do it for itself.
    noinline fn arm(self: *Names, cache: *WrapperCache, instance: *runtime.Instance) bool {
        cache.unwrapped_traced_owners.note(cache.allocator, instance, cache.walks != 0) catch return false;
        return ffi.v8_YoungObjects_Arm(self.isolate);
    }
};

/// The isolate's caches have young objects from here: its first cache joined its agent's (`WrapperCache.register`). Null: none has.
pub fn install(isolate: *ffi.Isolate, caches: *wrapper_cache.Caches) ?*Names {
    if (comptime !enabled) return null;
    const storage = isolate_templates.getTemplateStorage(isolate) orelse return null;
    const names = &storage.young;
    if (names.caches == null) {
        const hooks: Hooks = .{ .data = names, .judge = &judge, .settle_all = &settleAll, .settle = &settleHook, .named = &namedHook, .is_young = &isYoungAddress };
        if (!ffi.v8_Isolate_SetYoungObjects(isolate, &hooks, &names.shared)) return null;
        names.isolate = isolate;
        names.caches = caches;
    }
    return names;
}

/// The agent ends, or its storage does, which has the names: every wrapper has its anchor from here.
pub fn uninstall(isolate: *ffi.Isolate) void {
    if (comptime !enabled) return;
    const storage = isolate_templates.getTemplateStorage(isolate) orelse return;
    const caches = storage.young.caches orelse return;
    ffi.v8_YoungObjects_SettleAll(isolate);
    ffi.v8_Isolate_EndYoungObjects(isolate);
    // (One that outlived its agent's realms: `WrapperCache.endAgent` says so.)
    for (caches.items) |cache| cache.names = null;
    storage.young.caches = null;
}

/// The object V8 made for the construct call `info` is the wrapper of the object `record` was taken for (`WrapperCache.takeCell`), and
/// young. False with nothing done: it needs all that stands beside a wrapper.
pub fn takeReceiver(cache: *WrapperCache, info: *const ffi.FunctionCallbackInfo, record: *Cell, made: u32, bits: u32, held: u32) callconv(hot) bool {
    const names = cache.names orelse return false;
    if (!names.ready(cache, record)) return false;
    // (Read now: `ready` may have collected.)
    take(names, cache, record, layout.receiverObject(info), made, bits, held);
    return true;
}

/// A copy of `prepared`, its realm's prepared object of its interface, is the wrapper of the object `record` was taken for, and young. False
/// as `takeReceiver` says.
pub fn takeCopy(cache: *WrapperCache, prepared: *const ffi.Object, record: *Cell, bits: u32, held: u32) callconv(hot) bool {
    const names = cache.names orelse return false;
    // (V8 is not asked for the copy most of the time, and a test's collection has a place here as well: collects.h.)
    if (comptime compared) ffi.v8_Isolate_Place(names.isolate);
    if (!names.ready(cache, record)) return false;
    // (The second may collect too, and has the next collection ask about the copy.)
    var object = layout.copyPrepared(names.isolate, prepared);
    if (object == 0) object = ffi.v8_YoungObjects_Copy(names.isolate, prepared);
    if (object == 0) return false;
    if (comptime compared) invariant.assert(ffi.v8_Debug_IsCopy(names.isolate, prepared, object), @src());
    take(names, cache, record, object, 0, bits, held);
    return true;
}

/// Nothing here collects. `bits` says whether the record is `Cell.Bits.lone`; `held` bytes are what the object behind it holds.
inline fn take(names: *Names, cache: *WrapperCache, record: *Cell, object: layout.Tagged, made: u32, bits: u32, held: u32) void {
    const chunk = Chunk.of(record);
    const instance = record.instance;
    record.same_object_owner = @ptrFromInt(object);
    record.wrapper = @ptrCast(&record.same_object_owner);
    record.fresh = made;
    // (In Zig `&` binds no tighter than `|`.)
    record.bits = @bitCast(young_bits | (bits & lone_bit));
    // Its chunk is one of those that the end of the next young collection looks at.
    cache.mayBeReset(record);
    instance.engineWord().* = record;
    cache.listed += 1;
    layout.setName(object, (chunk.number - 1) << Names.place_bits | chunk.placeOf(record));
    // As `noteWrappedInstance` in v8_wrapper.cpp, which is asked once more than may wait is young.
    names.shared.bytes_live.* += held;
    const young = names.shared.bytes_young.* + held;
    names.shared.bytes_young.* = young;
    if (young > untold_most) ffi.v8_Isolate_NoteWrappedInstance(names.isolate, 0);
    if (comptime compared) {
        names.shared.plain_wraps.* += 1;
        invariant.assert(recordOf(names.isolate, object) == @as(?*const Cell, record), @src());
        ffi.v8_YoungObjects_Shadow(names.isolate, record.raw(), shadowOf(record));
    }
}

/// The record of `object`, an API object with no anchor, when it is a wrapper; null for any other.
pub inline fn recordOf(isolate: *ffi.Isolate, object: layout.Tagged) ?*const Cell {
    if (comptime !enabled) return null;
    const name = layout.nameOf(object) orelse return null;
    const storage = isolate_templates.getTemplateStorage(isolate) orelse return null;
    const record = storage.young.recordNamed(name) orelse return null;
    // Whatever kind of record it is, its word leads to its object.
    const word: *align(1) const layout.Tagged = @ptrCast(record.wrapper orelse return null);
    return if (record.bits.named and word.* == object) record else null;
}

/// How often an object is asked, or the objects of one chunk by their names, before the one that is asked then gets its anchor: most are
/// asked a few times and dropped, and ten times each is what a chunk's have. An anchor and its end cost what a hundred of these do more.
const most_asked = 256;

/// `recordOf` for a member that is called on `object`, or takes it. An object that is asked again and again has an anchor from here, which
/// its members find in half the instructions. Nothing on V8's heap is allocated for it, so a fast call may do it too.
pub inline fn recordAsked(isolate: *ffi.Isolate, object: layout.Tagged) ?*const Cell {
    const record = recordOf(isolate, object) orelse return null;
    protocol_agents.countReadPath(isolate, "young_name_reads");
    const chunk = Chunk.of(record);
    chunk.asked += 1;
    if (chunk.asked >= most_asked) {
        @branchHint(.unlikely);
        chunk.asked = 0;
        settle(@constCast(record));
    }
    return record;
}

/// What the object that was asked last is known by, when it is `object`; null for any other, and for one whose turn it is to get its
/// anchor.
pub fn askedLast(isolate: *ffi.Isolate, object: layout.Tagged) callconv(hot) ?usize {
    const storage = isolate_templates.getTemplateStorage(isolate) orelse return null;
    const last = &storage.young.asked[0];
    if (last.object != object) return null;
    last.left -= 1;
    return if (last.left != 0) last.link else null;
}

/// ... of any object with no anchor: its record's address and `mark`, or 0 for one that is no wrapper.
pub inline fn askedByName(isolate: *ffi.Isolate, object: layout.Tagged, comptime mark: usize) usize {
    const storage = isolate_templates.getTemplateStorage(isolate) orelse return 0;
    const asked = &storage.young.asked;
    // Two that a loop asks by turns stay where they are.
    for (asked) |*one| if (one.object == object) {
        if (one.left > 1) {
            one.left -= 1;
            return one.link;
        }
        const link = one.link;
        one.* = .{};
        settle(@ptrFromInt(link - mark));
        return link;
    };
    const record = recordAsked(isolate, object) orelse return 0;
    const link = @intFromPtr(record) + mark;
    // (It may have its anchor by now.)
    if (record.bits.named) {
        const before = asked[0];
        asked.* = .{ .{ .object = object, .link = link, .left = most_asked }, before };
    }
    return link;
}

/// Whether nothing but its record stands beside `record`'s wrapper.
pub inline fn isYoung(record: *const Cell) bool {
    return (comptime enabled) and record.bits.named and @intFromPtr(record.wrapper) == @intFromPtr(&record.same_object_owner);
}

/// `record`'s wrapper has its anchor from here, and the handle that its interface's are held by (wrapper_cache.zig `bornChanged`): the
/// record is as if it had had both from the start, and its words are its own. Nothing for one that has them, or whose wrapper is gone.
/// On the agent's thread, inside a collection's callbacks or outside them.
pub inline fn settle(record: *Cell) void {
    if (isYoung(record)) settleNamed(record);
}

noinline fn settleNamed(record: *Cell) void {
    const isolate = record.cache().isolate.?;
    invariant.assert(isYoung(record), @src());
    leaveShadow(record);
    const lives = runtime.SlabAllocator.generationOf(record.instance) == record.stamp.generation;
    // A wrapper that its cache holds is held by the handle that it has.
    const traced = lives and !record.bits.strong and !wrapper_cache.bornChanged(record.instance);
    ffi.v8_WrapperCell_Settle(isolate, record.raw(), holdsForScript(record), traced);
    invariant.assert(!record.bits.named and record.bits.weak_handle != traced, @src());
}

/// Whether the object of `record` may hold nodes or values for script, which its anchor traces (VTable.trace_held_nodes). Of one that is
/// gone under its wrapper, whose slot may be another's, nothing is read.
inline fn holdsForScript(record: *const Cell) bool {
    return runtime.SlabAllocator.generationOf(record.instance) == record.stamp.generation and record.instance.vtable.trace_held_nodes != null;
}

/// The cache lets go of the wrapper of `record`, which reaches nothing from here (wrapper_cache.zig `letGo`). Of a young one the record
/// says what one says whose handle a collection emptied, and the name leads nowhere. Nothing for one that has an anchor.
pub inline fn forget(record: *Cell) void {
    if ((comptime !enabled) or !record.bits.named) return;
    if (record.cache().names) |names| names.asked = @splat(.{});
    if (!isYoung(record)) return;
    leaveShadow(record);
    empty(record);
}

inline fn empty(record: *Cell) void {
    record.wrapper = null;
    record.same_object_owner = null;
}

/// Where the weak handle is that V8 has beside the object of `record`, a young one's (`compared`).
inline fn shadowOf(record: *const Cell) *usize {
    const chunk = Chunk.of(record);
    return &chunk.shadows[chunk.placeOf(record)];
}

inline fn leaveShadow(record: *Cell) void {
    if (comptime compared) ffi.v8_YoungObjects_Unshadow(shadowOf(record));
}

/// Each young object of the agent's caches, `ago` young collections after the one that it was made before.
inline fn each(names: *Names, ago: u64, context: anytype, comptime visit: anytype) void {
    const caches = names.caches orelse return;
    for (caches.items) |cache| {
        var at = cache.young;
        while (at) |chunk| {
            at = chunk.young_next;
            if (chunk.made_at + ago != cache.collections) continue;
            for (&chunk.cells) |*record| if (isYoung(record)) visit(context, record);
        }
    }
}

/// V8 is in a young collection, has copied what lives and has given nothing back (v8_wrapper.cpp judgeYoungObjects). No call of V8's.
fn judge(data: ?*anyopaque) callconv(.c) void {
    const names: *Names = @ptrCast(@alignCast(data.?));
    // The last ones got their handles at the end of the collection that found them alive.
    invariant.assert(names.lived == 0, @src());
    var dead: Dead = .{ .names = names };
    each(names, 0, &dead, struct {
        inline fn visit(found: *Dead, record: *Cell) void {
            const now = layout.afterYoungCollection(@intFromPtr(record.same_object_owner));
            if (comptime compared) invariant.assert(ffi.v8_YoungObjects_ShadowIs(shadowOf(record), now), @src());
            if (now != 0) {
                record.same_object_owner = @ptrFromInt(now);
                found.names.lived += 1;
                return;
            }
            leaveShadow(record);
            empty(record);
            found.add(record);
        }
    }.visit);
    dead.take();
}

/// The dead that `judge` found and has said to nobody yet: records of one cache, as many as are looked at together. They leave their
/// objects while the collection is under way, as a full one's do in its weak processing: nothing here calls V8 or allocates on its heaps.
const Dead = struct {
    names: *Names,
    records: [wrapper_cache.died_together]*Cell = undefined,
    count: usize = 0,

    inline fn add(self: *Dead, record: *Cell) void {
        if (self.count == self.records.len or (self.count != 0 and self.records[0].cache() != record.cache())) self.take();
        self.records[self.count] = record;
        self.count += 1;
    }

    fn take(self: *Dead) void {
        const records = self.records[0..self.count];
        self.count = 0;
        if (records.len == 0) return;
        const share = records[0].cache().diedInRow(records);
        ffi.v8_YoungObjects_Died(self.names.isolate, @ptrCast(records.ptr), records.len, share);
    }
};

/// A collection is over, a `full` one or a young one, and every cache has looked for its dead (wrapper_cache.zig `collectionOver`). What
/// lived through a young one is settled.
pub fn collectionOver(isolate: *ffi.Isolate, full: bool) void {
    if (comptime !enabled) return;
    const storage = isolate_templates.getTemplateStorage(isolate) orelse return;
    const names = &storage.young;
    names.asked = @splat(.{});
    if (full or names.lived == 0) return;
    names.lived = 0;
    each(names, 1, {}, struct {
        inline fn visit(_: void, record: *Cell) void {
            settleNamed(record);
        }
    }.visit);
}

/// None is young from here: V8 begins to mark for a full collection or is about to move what lives, or the agent ends (v8_wrapper.cpp
/// settleYoungObjects).
fn settleAll(data: ?*anyopaque) callconv(.c) void {
    const names: *Names = @ptrCast(@alignCast(data.?));
    each(names, 0, {}, struct {
        inline fn visit(_: void, record: *Cell) void {
            settleNamed(record);
        }
    }.visit);
}

fn settleHook(_: ?*anyopaque, record: *ffi.WrapperCell) callconv(.c) void {
    settle(@ptrCast(@alignCast(record)));
}

fn namedHook(data: ?*anyopaque, name: u32) callconv(.c) ?*ffi.WrapperCell {
    const names: *const Names = @ptrCast(@alignCast(data.?));
    return @ptrCast(names.recordNamed(name) orelse return null);
}

fn isYoungAddress(address: usize) callconv(.c) bool {
    return layout.isYoung(address);
}
