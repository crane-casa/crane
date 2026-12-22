//! An isolated world's wrapper records, by instance.
//!
//! The main world's record of an object is a word of the object itself (runtime.Instance.engineWord; a node's is in its
//! NodeBase): one load. A page may have any number of isolated worlds, so an object has no word for theirs, and each
//! world realm's cache keeps this table - Blink's DOMDataStore, whose main world uses ScriptWrappable::wrapper_ and
//! every other world a wrapper_map_ (platform/bindings/dom_data_store.h).
//!
//! It was every realm's until lane bind621 (GitHub #663): what is written here about its tombstones and its size was
//! learned from the main world's churn, and holds for a world whose scripts churn as much.

const std = @import("std");
const runtime = @import("runtime");
const tombstones = @import("webidl").utils.tombstones;
/// Hashed under a seed of its own (infra.address_map).
const address_map = @import("infra").address_map;
const Cell = @import("wrapper_cache.zig").Cell;

pub const WorldRecords = struct {
    /// Each record is the cache's pool's, not the map's: a `*Cell` read out of the map stays valid however the map
    /// moves its slots.
    map: address_map.AddressHashMapUnmanaged(*runtime.Instance, *Cell) = .empty,

    /// Bounds the tombstones the removals leave (webidl.utils.tombstones). Every collected wrapper's entry goes, so a
    /// page that makes and drops wrappers puts and removes keys it never sees again: std's map never counts a tombstone
    /// against its load, never grows, and a miss probes until a FREE slot. Without the guard gc_bench's append/remove
    /// ended with no free slot in 10 of 14 runs - each miss walked all 16,384 slots. Every removal is counted here, and
    /// `reserve` rehashes in place first once they could take half the unused slots - WTF::HashTable's policy (HashTable.h:
    /// `shouldExpand` counts deleted buckets, `mustRehashInPlace` rebuilds at the same size).
    guard: tombstones.TombstoneGuard = .{},

    /// How many times `shrinkIfSparse` rebuilt the map smaller: a make-and-drop loop must not rebuild it at each young
    /// collection (tests/v8/world_records_test.zig).
    shrinks: u32 = 0,

    /// The most entries the map held in the collection epoch under way, and in the two before it, the newer first
    /// (`endEpoch`): what `shrinkIfSparse` asks before it rebuilds a map at or below `shrink_floor`. An epoch ends where
    /// the records one collection took have all been freed (WrapperCache.freeCell). Only a collection that TOOK records
    /// ends one, so a world that goes quiet after a burst ends no more of them: the burst stays among the last two until
    /// two later collections take something, or the host's critical notice (`giveBackSlots`).
    epoch_peak: u32 = 0,
    ended_epoch_peaks: [2]u32 = .{ 0, 0 },

    pub fn deinit(self: *WorldRecords, allocator: std.mem.Allocator) void {
        self.map.deinit(allocator);
        self.* = .{};
    }

    pub inline fn get(self: *const WorldRecords, instance: *runtime.Instance) ?*Cell {
        return self.map.get(instance);
    }

    /// Room for one more record (`put`).
    pub fn reserve(self: *WorldRecords, allocator: std.mem.Allocator) error{OutOfMemory}!void {
        self.guard.beforeInsert(&self.map);
        try self.map.ensureUnusedCapacity(allocator, 1);
    }

    /// `entry` is its instance's record from here: it has none, and `reserve` made room.
    pub fn put(self: *WorldRecords, entry: *Cell) void {
        self.map.putAssumeCapacityNoClobber(entry.instance, entry);
        self.epoch_peak = @max(self.epoch_peak, self.map.count());
    }

    /// `entry`, which is its instance's record, is so no more. It inserts nothing and calls nothing: a collection does
    /// this (WrapperCache.died).
    pub fn remove(self: *WorldRecords, entry: *const Cell) void {
        if (self.map.remove(entry.instance)) self.guard.noteRemoval(&self.map);
    }

    /// A collection epoch is over: the next begins with what the map holds now.
    pub fn endEpoch(self: *WorldRecords) void {
        // One at a time: a literal of both is built in place, and its second value would read the first's new one.
        self.ended_epoch_peaks[1] = self.ended_epoch_peaks[0];
        self.ended_epoch_peaks[0] = self.epoch_peak;
        self.epoch_peak = self.map.count();
    }

    /// The map's slots follow the live wrappers down, as the pool's chunks do (WrapperCache.releaseIfSpare): std's map
    /// only grows. Called where a record is freed, outside the collector. With no memory for the smaller map, the map
    /// stays.
    ///
    /// When an eighth or less of the slots is in use:
    /// - Over `shrink_floor`, the entries move at once to a map with room for twice as many, never under a quarter of
    ///   the floor. A page that held 200,000 streams at once - each with its reader and its controller - kept a million
    ///   slots, 17.8 MB, for the realm's life once they were collected (lane wrap1 b3's reading of the perf suite's
    ///   streams page).
    /// - At or below it, once two whole collection epochs, and the one under way, each held an eighth or less
    ///   (`ended_epoch_peaks`, `epoch_peak`) - or at once when the host's critical memory-pressure notice has made the
    ///   table forget them (`giveBackSlots`) - to a map with room for twice the most of them, never for fewer than
    ///   `min_entries`. A make-and-drop loop fills the map between two young collections and empties it at each, so the map keeps its
    ///   size while the loop runs, and comes down at the end of the second epoch with no burst. ONE quiet epoch says
    ///   nothing: a full collection asked for by what the loop's instances hold comes when that account is due, and
    ///   right after a young one it ends an epoch the loop had no time to fill (lane str652, GitHub #652: 400,000 Events
    ///   rebuilt the map 6 times in 13 young collections). Rebuilt at each young collection instead (a floor of 256
    ///   slots), dom.event-ctor cost 2.1% more instructions, and with the floor alone the realm kept 65,536 slots -
    ///   1.1 MB, every page of it written - after one row of Events (lane retain1, 2026-12-01).
    ///
    /// The tables the browsers keep come down as far: WTF::HashTable (Blink's platform/wtf/hash_table.h and WebKit's
    /// Source/WTF/wtf/HashTable.h, `ShouldShrink` / `shouldShrink`) shrinks a table whose keys take under a sixth of it
    /// to its minimum of 8 slots, with its grow point at a half as the hysteresis; V8's ObjectHashTable::Remove shrinks
    /// at a quarter, to a floor of 16 (src/objects/hash-table.h kMinShrinkCapacity). This map's churn follows the young
    /// collections, so its hysteresis is a collection epoch, not a load. (WebKit's HashTable.h is LGPL and Blink's
    /// hash_table.h is BSD: the policies were read, no code taken.) Each rebuild at least halves the slots, so a free
    /// pays a constant share.
    pub fn shrinkIfSparse(self: *WorldRecords, allocator: std.mem.Allocator) void {
        const capacity = self.map.capacity();
        const count = self.map.count();
        if (count > capacity / 8) return;
        const busiest = @max(self.epoch_peak, self.ended_epoch_peaks[0], self.ended_epoch_peaks[1]);
        if (capacity <= shrink_floor and busiest > capacity / 8) return;
        // Room for so many ENTRIES, which take more slots: 128 for `min_entries`. A rebuild that would not make the map
        // smaller is none: a realm of sixteen wrappers or fewer has such a map, and was rebuilt at 128 slots for every
        // record it freed (node650, GitHub #650).
        const room = if (capacity > shrink_floor)
            @max(count * 2, shrink_floor / 4)
        else
            @max(@max(count, busiest) * 2, min_entries);
        if (@TypeOf(self.map).capacityOf(room) >= capacity) return;
        var smaller: @TypeOf(self.map) = .empty;
        smaller.ensureTotalCapacity(allocator, room) catch return;
        var entries = self.map.iterator();
        while (entries.next()) |kv| smaller.putAssumeCapacityNoClobber(kv.key_ptr.*, kv.value_ptr.*);
        self.map.deinit(allocator);
        self.map = smaller;
        // A new table has no tombstones.
        self.guard.reset();
        self.shrinks +%= 1;
    }

    /// The host's critical memory-pressure notice (wrapper_cache.memoryPressure): the bursts of the epochs so far are
    /// forgotten and the map comes down to the wrappers it holds now, as the browsers give back the slack of their tables
    /// and caches at one. A map past `shrink_floor` comes down in two rebuilds, each at least halving it, so the loop ends.
    pub fn giveBackSlots(self: *WorldRecords, allocator: std.mem.Allocator) void {
        self.ended_epoch_peaks = .{ 0, 0 };
        self.epoch_peak = self.map.count();
        while (true) {
            const rebuilds = self.shrinks;
            self.shrinkIfSparse(allocator);
            if (self.shrinks == rebuilds) return;
        }
    }

    /// Over this many slots a sparse map is rebuilt smaller at once; at or below it only after two collection epochs with
    /// no burst, or at the host's critical notice: 17 bytes a slot, 1.1 MB - what the perf suite's Event rows fill
    /// between two young collections.
    pub const shrink_floor = 1 << 16;

    /// The map is never rebuilt with room for fewer entries than this (128 slots, 2 KiB): a realm's own few wrappers.
    pub const min_entries = 64;
};
