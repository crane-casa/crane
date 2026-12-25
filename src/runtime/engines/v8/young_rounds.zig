//! How much an agent's objects may grow before V8 collects its young generation (GitHub #1382).
//!
//! V8 comes to a young collection by its own memory alone, and most of what a page's objects are is Crane's: a node is 16 bytes of the
//! young generation and more than a hundred outside of it. While that is 1 MB, as it is at first, it is full after 65,536 nodes, 8 MB of
//! them, and a page that makes and drops nodes is as fast as in Chrome. But V8 doubles it for a page that has kept some objects for a
//! while, and nearly every page has: at 8 MB half a million nodes would be made before it is full. They never were. What they hold and
//! what stands behind their wrappers came to V8's limit for a full collection first, each time, and a full one finds its dead at a
//! higher price, reads 60 MB that no cache holds, and drops what the next wrappers would have used again, so that the next one comes as
//! soon.
//!
//! So the young collections of an agent are paced by what its objects hold as well: between two of its tasks, one runs when that has
//! grown by `most_grown` since the last collection. How it is asked for, and why never inside a task, is in v8_wrapper.cpp, "YOUNG
//! COLLECTIONS BETWEEN TASKS".
//!
//! What a young collection costs is what lives through it, and each object that lives is moved twice at most, whenever they come. One that
//! finds little dead was for nothing, and the next waits then (`Pace`).
//!
//! AT REST. What a page's last tasks dropped is less than `most_grown`, and when no task comes any more it would stay for as long as the
//! page is open. Before its young collections came in time every page had full ones, and V8's memory reducer comes behind those for the
//! rest; nothing of V8's does behind a young one (16.0.141.32 src/heap/memory-reducer.cc, NotifyMarkCompact). So the event loop, which asks
//! how long it may wait when it has nothing to do, is told to come back `rest_ns` later. When the agent's objects still hold what they held
//! then, and no collection came between, one runs for whatever there is, if that is not too little to look at (`least_at_rest`). A page
//! that had dropped its nodes in tasks of 200,000 held 20 MB at rest without this, and 15 when every collection was a full one.
//!
//! The loop is woken for what there is once, and not again whatever a collection left of it: a page at rest costs no wake-up. What ends
//! a rest is objects and not time: a page whose timer makes nothing every 50 ms has rested after 100 as any other. One whose timer makes a
//! little each time does not rest, and has no wake-up for it either, for the timer comes sooner: what it drops waits until it comes to
//! `most_grown`, and goes between two of its tasks.
//!
//! AND THEN ALL OF IT. Something is left by each young collection that comes in the middle of a task: the node that script has in hand is
//! alive, and is old from there on. It is one, but the storage around it is not given back while it lives, and only a full collection finds
//! it dead. So it is with the anchors that wait for the next wrappers, as many as died together, and with V8's young generation at its full
//! size. A page whose young collections have dropped much (`much_dropped`) since the last full one has one when it has rested for longer
//! (`long_rest_ns`): V8 marks beside the page for it and reduces what it holds, as for a moderate memory pressure.
//!
//! JavaScriptCore has a timer for each kind of collection, the sooner the more was made (Source/JavaScriptCore/heap/GCActivityCallback.cpp
//! didAllocate, EdenGCActivityCallback.cpp, FullGCActivityCallback.cpp), and Gecko collects a nursery that a page has not filled for a while
//! (js/src/gc/Nursery.cpp, Nursery::isUnderused). To use the time when a page rests is U. Degenbaev, J. Eisinger, M. Ernst, R. McIlroy and H. Payer, "Idle Time Garbage
//! Collection Scheduling" (PLDI 2016).
//!
//! JavaScriptCore counts the memory behind its cells with that of the cells themselves toward its next young collection
//! (Source/JavaScriptCore/heap/Heap.cpp, reportExtraMemoryAllocated). In Chrome nodes are on a heap that has no young collections: they
//! wait for a full one, for which V8 counts their bytes.

const std = @import("std");
const platform = @import("platform");
const ffi = @import("ffi.zig");
const isolate_templates = @import("isolate_templates.zig");

/// What the objects of an agent hold more than after its last collection when it is time for the next. It is half of the least that V8 lets
/// a page's memory grow by after a collection before it begins to mark for a full one (8 MB: 15.7.112.43 and 16.0.141.32
/// src/heap/heap-controller.h, kMinimumAllocationLimitGrowingStep; 16.0 takes the limit from a square root, and never closer than that), and
/// a tree that a page copied or parsed is told to V8 at once: at 8 MB every second collection of a page that made and dropped trees was a
/// full one still. A page that makes and drops single nodes takes as many instructions for each at 2, 4 and 8 MB, whatever the size of the
/// young generation (counted at 8 and at 32 MB of it; GitHub #1382).
pub const most_grown = 4 * 1024 * 1024;

/// How long an agent's objects have to hold the same for the agent to have rested, from the first time that the event loop had nothing to
/// do. Longer than a page that draws waits for its next frame, and shorter than the loop waits before it gives memory back
/// (src/browser/memory_release.zig, idle_delay_ns), which has what this freed to give back then.
pub const rest_ns: u64 = 100 * std.time.ns_per_ms;

/// What an agent's objects hold more than after the last collection when it is worth one at rest: two thousand nodes.
pub const least_at_rest = most_grown / 16;

/// How long it rests until all that it has is looked at, when that is worth it (`much_dropped`).
pub const long_rest_ns: u64 = std.time.ns_per_s;

/// How many objects the young collections since the last full one have dropped when an agent that rests has a full one: 17 MB of nodes. A
/// page's heap grows by half as much until V8 comes to one by itself, when no young ones come in time.
pub const much_dropped: u64 = 1 << 17;

/// What the young collections that an agent asked for were worth, and when it may ask for the next (IsolateTemplates.young_pace).
///
/// In a page that keeps what it makes one finds little dead, and what has lived through two is old: a full collection frees it, and no
/// other. So it is in a page that makes and drops trees with wrappers of several nodes and something of its own on one of them, as a
/// component with a shadow root has: the others hold the tree as well, so a young collection keeps the changed one, and that they do so
/// for each other alone a full one can say (young_nodes.zig `begins`). A young one moves all of these for nothing.
///
/// So after one that found less than half of what was made since the last dead, the next waits until V8 has had a collection of its own,
/// after a second in a row until V8 has had three, and seven after more. And it is asked for sooner then, at a quarter of the growth: it is
/// to say whether they are worth it again, and in vain it moves a quarter as many. The first that was ends that. A page that kept its nodes
/// and begins to drop them pays for no more than seven full collections before it has its young ones back.
///
/// In Gecko the nursery grows by how much of it was promoted (js/src/gc/Nursery.cpp, Nursery::targetSize), and V8's own semispace when more
/// than it holds has lived (src/heap/heap.cc, survived_since_last_expansion_); in JavaScriptCore the next collection is a full one when a young one leaves
/// less than a third of the room (Source/JavaScriptCore/heap/Heap.cpp, updateAllocationLimits). Crane has no such size to change: what
/// it asks for is one collection.
pub const Pace = struct {
    state: enum(u8) {
        /// The next is asked for when it is due.
        open,
        /// One was asked for in the last turn, whose dead have gone since: is it worth it?
        asked,
        /// None before the collection `until`.
        waits,
    } = .open,
    /// How many in a row were not worth it, as far as that is counted.
    in_vain: u2 = 0,
    until: u32 = 0,
    /// The one that was asked for: which collection it was, what the agent's nodes held when it began, how much its objects had grown since
    /// the one before, and how much of those that are no nodes it found dead.
    last: Asked = .{ .collection = 0, .nodes = 0, .grown = 0, .others_died = 0 },
    /// The event loop has had nothing to do since the agent's objects were what `rest.objects` says.
    rest: Rest = .{},

    /// What an agent's objects are, as far as that says whether it works.
    pub const Objects = struct {
        /// By how much they have grown since the last collection.
        grown: usize = 0,
        /// Which one that was: a page that does the same again and again has grown by as much again behind the next.
        collection: u32 = 0,
    };

    pub const Rest = struct {
        objects: Objects = .{},
        /// When the agent will have rested, by the monotonic clock; 0 when it does not rest, and `over` when it was looked at.
        due: u64 = 0,
        /// What is looked at then: its young objects, or all.
        what: enum(u8) { young, all } = .young,

        const over = std.math.maxInt(u64);
    };

    pub const Asked = struct {
        collection: u32,
        nodes: usize,
        grown: usize,
        others_died: usize,
    };

    /// By how much the agent's objects have grown when the next is due.
    pub inline fn due(self: *const Pace) usize {
        return if (self.in_vain == 0) most_grown else most_grown / 4;
    }

    pub fn ask(self: *Pace, asked: Asked) void {
        self.last = asked;
        self.state = .asked;
    }

    /// Whether the next may be asked for. `collection` is the last that there was, and `nodes` what the agent's hold now, or the least since
    /// then: without those that were found dead.
    pub fn mayAsk(self: *Pace, collection: u32, nodes: usize) bool {
        if (self.state == .asked) {
            self.state = .open;
            // (Of two collections it cannot be said what the first found.)
            if (collection == self.last.collection) {
                const died = self.last.others_died + (self.last.nodes -| nodes);
                if (died >= self.last.grown / 2) {
                    self.in_vain = 0;
                } else {
                    self.in_vain +|= 1;
                    self.until = collection +% ((@as(u32, 1) << self.in_vain) - 1);
                    self.state = .waits;
                }
            }
        }
        if (self.state == .waits and @as(i32, @bitCast(collection -% self.until)) >= 0) self.state = .open;
        return self.state == .open;
    }

    /// The event loop has nothing to do at `now`. The agent's objects are `objects`, and its young collections have dropped `dropped` of them
    /// since the last full one: how long from here it may wait until that is looked at. Null: for as long as it likes. Not at the young ones
    /// alone where the last young collections found little dead.
    pub fn untilRest(self: *Pace, objects: Objects, dropped: u64, now: u64) ?u64 {
        const young = objects.grown >= least_at_rest and self.state == .open;
        if (!young and dropped < much_dropped) {
            self.rest = .{};
            return null;
        }
        if (self.rest.due == 0 or !std.meta.eql(self.rest.objects, objects) or (self.rest.what == .young) != young) {
            self.rest = .{ .objects = objects, .due = now + if (young) rest_ns else long_rest_ns, .what = if (young) .young else .all };
        }
        return if (self.rest.due == Rest.over) null else self.rest.due -| now;
    }

    /// Whether the agent, whose objects are `objects`, has rested at `now`.
    pub fn hasRested(self: *const Pace, objects: Objects, now: u64) bool {
        return self.rest.due != 0 and self.rest.due != Rest.over and std.meta.eql(self.rest.objects, objects) and now >= self.rest.due;
    }

    /// It was looked at. Whatever came of that, the loop is not woken for the same again.
    pub fn looked(self: *Pace) void {
        self.rest.due = Rest.over;
    }
};

/// The event loop's turn, between two tasks of the agent whose isolate this is; it is entered.
pub inline fn betweenTasks(isolate: *ffi.Isolate) void {
    const storage = isolate_templates.getTemplateStorage(isolate) orelse return;
    const memory = storage.external_memory;
    const nodes = if (memory) |m| m.grown() else 0;
    const pace = &storage.young_pace;
    if (pace.rest.due != 0 and collectsAtRest(isolate, storage, nodes)) return;
    if (pace.state != .open and !pace.mayAsk(ffi.v8_Isolate_CollectionSerial(isolate), if (memory) |m| m.after_collection else 0)) return;
    const held = if (memory) |m| m.live else 0;
    var others: ffi.YoungCollection = undefined;
    if (!ffi.v8_Isolate_RunYoungCollection(isolate, nodes, pace.due(), &others)) return;
    // Of a page whose nodes have no wrappers no collection finds any dead, and none says that it was here: the next is due when there are
    // as many more. So it is when V8 was marking for a full one, and this did nothing.
    if (memory) |m| m.countsFromHere();
    if (others.collection != 0) pace.ask(.{ .collection = others.collection, .nodes = held, .grown = nodes + others.grown, .others_died = others.died });
}

/// `betweenTasks` where the loop has waited, with something to look at: whether it waited for long enough, and a collection came of it.
noinline fn collectsAtRest(isolate: *ffi.Isolate, storage: *isolate_templates.IsolateTemplates, nodes: usize) bool {
    const pace = &storage.young_pace;
    const now = platform.monotonicNow().ns;
    const objects = objectsOf(isolate, nodes);
    if (!pace.hasRested(objects, now)) {
        // It works again, and the turns from here ask no more.
        if (!std.meta.eql(pace.rest.objects, objects)) pace.rest = .{};
        return false;
    }
    // A loop that turns inside a task has script beneath it, and no collection may come: the loop asks again meanwhile.
    if (ffi.v8_Isolate_HasJavaScriptOnStack(isolate)) {
        pace.rest.due = now + rest_ns;
        return false;
    }
    const what = pace.rest.what;
    pace.looked();
    switch (what) {
        // (Not `Pace.ask`: what a page has at rest, one that has just loaded, say, tells nothing of what it drops while it works.)
        .young => {
            if (!ffi.v8_Isolate_RunYoungCollection(isolate, nodes, least_at_rest, null)) return false;
            if (storage.external_memory) |memory| memory.countsFromHere();
        },
        // V8 marks beside the page from here, and ends that in tasks of its own.
        .all => ffi.v8_Isolate_MemoryPressureNotification(isolate, .moderate),
    }
    return true;
}

/// The event loop has nothing to do, and asks how long it may wait: until the agent whose isolate this is has rested, when there is
/// something to look at then (`Pace.untilRest`). Null: for nothing of that.
pub fn untilRest(isolate: *ffi.Isolate) ?u64 {
    const storage = isolate_templates.getTemplateStorage(isolate) orelse return null;
    const objects = objectsOf(isolate, if (storage.external_memory) |memory| memory.grown() else 0);
    const dropped = ffi.v8_Isolate_DroppedSinceFull(isolate);
    // (No clock is read for a page that makes nothing.)
    return storage.young_pace.untilRest(objects, dropped, if (objects.grown < least_at_rest and dropped < much_dropped) 0 else platform.monotonicNow().ns);
}

/// `nodes`: what of it the agent's nodes hold.
fn objectsOf(isolate: *ffi.Isolate, nodes: usize) Pace.Objects {
    return .{ .grown = nodes + ffi.v8_Isolate_YoungInstanceBytes(isolate), .collection = ffi.v8_Isolate_CollectionSerial(isolate) };
}
