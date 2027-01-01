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
//! finds little dead was for nothing. Each collection of the agent says so for nothing, V8's own as well, and the next is asked for by what
//! the last one found (`Pace`, `Hooks`).
//!
//! AT REST. What a page's last tasks dropped is less than `most_grown`, and when no task comes any more it would stay for as long as the
//! page is open. Before its young collections came in time every page had full ones, and V8's memory reducer comes behind those for the
//! rest; nothing of V8's does behind a young one (16.0.141.32 src/heap/memory-reducer.cc, NotifyMarkCompact). So the event loop, which asks
//! how long it may wait when it has nothing to do, is told to come back `rest_ns` later. When the agent's objects still hold what they held
//! then, and no collection came between, one runs for whatever there is, if that is not too little to look at (`least_at_rest`). A page
//! that had dropped its nodes in tasks of 200,000 held 20 MB at rest without this, and 15 when every collection was a full one.
//!
//! The array buffers of the agent count beside its objects, with a judgement of their own (`Buffers`).
//!
//! The loop is woken for what there is once, and not again whatever a collection left of it: a page at rest costs no wake-up. What ends
//! a rest is objects and not time: a page whose timer makes nothing every 50 ms has rested after 100 as any other. One whose timer makes a
//! little each time does not rest, and has no wake-up for it either, for the timer comes sooner: what it drops waits until it comes to
//! `most_grown`, and goes between two of its tasks.
//!
//! THEN THE LISTS that its collections write (node_wrappers.zig, young_nodes.zig). They keep their room while the page works: ten megabytes in
//! one that makes three hundred thousand nodes from one full collection to the next. An agent that has rested gives it back.
//!
//! AND THEN ALL OF IT. Something is left by each young collection that comes in the middle of a task: the node that script has in hand is
//! alive, and is old from there on. It is one, but the storage around it is not given back while it lives, and only a full collection finds
//! it dead. So it is with the anchors that wait for the next wrappers, as many as died together, and with V8's young generation at its full
//! size. A page whose young collections have dropped much (`much_dropped`) since the last full one has one when it has rested for longer
//! (`long_rest_ns`): V8 marks beside the page for it and reduces what it holds, as for a moderate memory pressure. (What that one wrote goes
//! in turn.)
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
const hot = @import("invariant").hot;
const platform = @import("platform");
const ffi = @import("ffi.zig");
const isolate_templates = @import("isolate_templates.zig");
const node_wrappers = @import("node_wrappers.zig");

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

/// What has to have been made before a collection for it to say anything of the page (`Pace`): as much as one is asked for the soonest.
pub const least_told = most_grown / 4;

/// What an agent's collections were worth, V8's own and those that it asked for, and when it may ask for the next (IsolateTemplates.
/// young_pace).
///
/// In a page that keeps what it makes a young collection finds little dead, and what has lived through two is old: a full collection frees
/// it, and no other. So it is in a page that makes and drops trees with wrappers of several nodes and something of its own on one of them,
/// as a component with a shadow root has: the others hold the tree as well, so a young collection keeps the changed one, and that they do so
/// for each other alone a full one can say (young_nodes.zig `begins`). A young one moves all of these for nothing.
///
/// V8 has collections of its own meanwhile, and each says for nothing what became of what was made since the one before (`judge`):
/// - LITTLE DEAD, AND MUCH OF IT FROM EARLIER TASKS: the page keeps what it makes. None is asked for until V8 has had another. V8's own come
///   in the middle of a task, which has what it is building in hand and may drop all of it at its end. So what the task under way has made
///   says nothing: the dead have to be less than half of what the tasks before it had made. A full one can say that too, for it finds the
///   young dead with the old ones.
///   One that has nothing to say ends the waiting as well, and is no reason to wait for the next that has: a page that kept what it came
///   with, and drops what it makes from here on, would hold all of that until V8's next one. The third of a page of elements came 210,000
///   elements after the second, 28 MB of them. One that is asked for and finds nothing costs the page a few milliseconds, once.
/// - MORE THAN HALF DEAD: the young ones are worth it, whoever's it was, and all waiting is over. A page that kept its nodes and begins to
///   drop them has its young collections back after V8's next. (A full one does not say it: its dead may all be old.)
///
/// After one that the agent asked for, and in vain, the next waits for longer each time: until V8 has had one of its own, then three, then
/// seven. V8's own come seldom in a page of few and large objects, and have next to nothing to look at. The next is asked for sooner then, at
/// a quarter of the growth: it is to say whether they are worth it again, and in vain it moves a quarter as many.
///
/// In Gecko the nursery grows by how much of it was promoted (js/src/gc/Nursery.cpp, Nursery::targetSize), and V8's own semispace when more
/// than it holds has lived (src/heap/heap.cc, survived_since_last_expansion_); in JavaScriptCore the next collection is a full one when a young one leaves
/// less than a third of the room (Source/JavaScriptCore/heap/Heap.cpp, updateAllocationLimits). Crane has no such size to change: what
/// it asks for is one collection.
pub const Pace = struct {
    /// Which collection the last one was (v8_Isolate_CollectionSerial).
    collection: u32 = 0,
    /// The last one that had enough before it to say anything, until it has been judged.
    last: ?Look = null,
    /// By how much the agent's objects had grown when the task under way began (`betweenTasks`), since the last collection; 0 when that
    /// came in this task.
    before_task: usize = 0,
    /// None is asked for before the collection `until`: the page keeps what it makes, says one of V8's own or one of ours.
    waits: enum { no, for_v8s, for_ours } = .no,
    until: u32 = 0,
    /// How many of ours in a row were in vain, as far as that is counted; one for V8's own.
    in_vain: u2 = 0,
    /// The event loop has had nothing to do since the agent's objects were what `rest.objects` says.
    rest: Rest = .{},

    /// What a collection had before it, and found.
    pub const Look = struct {
        full: bool = false,
        /// What the agent's nodes held when it began, and its other objects.
        nodes: usize,
        others: usize,
        /// By how much both had grown since the one before, and how much of that the tasks before the one under way had made.
        grown: usize,
        before_task: usize,
        /// What it found dead of the others.
        others_died: usize = 0,
        /// The agent had asked for it.
        ours: bool = false,
    };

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
        /// What is looked at then: its young objects, the lists of its collections, or all that it has.
        what: What = .young,

        pub const What = enum(u8) { young, lists, all };

        const over = std.math.maxInt(u64);
    };

    /// By how much the agent's objects have grown when the next is due.
    pub fn due(self: *const Pace) callconv(hot) usize {
        return if (self.in_vain == 0) most_grown else least_told;
    }

    /// The collection `collection` begins, a full one or a young one, and has found nothing yet. The agent's nodes hold `nodes` and its other
    /// objects `others`, `grown` more than after the one before.
    pub fn begins(self: *Pace, collection: u32, full: bool, nodes: usize, others: usize, grown: usize) void {
        self.collection = collection;
        const before_task = @min(self.before_task, grown);
        self.before_task = 0;
        if (grown < least_told) {
            // It has next to nothing before it. One that no turn has asked about yet, the first of V8's two when memory is short, say, had
            // all of that before it as well, and what this one finds dead of it counts with what that one did.
            if (self.last) |*last| last.full = last.full or full;
            return;
        }
        // (Of two that had much before them, between two turns, it cannot be said what the first found.)
        self.last = .{ .full = full, .nodes = nodes, .others = others, .grown = grown, .before_task = before_task };
    }

    /// It is over: the agent's objects that are no nodes hold `others` now.
    pub fn over(self: *Pace, others: usize) void {
        if (self.last) |*last| last.others_died = last.others -| others;
    }

    /// The agent has asked for one, the last until then being `before`. False when none came of it.
    pub fn asked(self: *Pace, before: u32) bool {
        if (self.collection == before) return false;
        if (self.last) |*last| last.ours = true;
        return true;
    }

    /// The last collection is judged, once what it found dead has gone: `nodes` is what the agent's nodes hold, or the least since.
    pub fn judge(self: *Pace, nodes: usize) void {
        const last = self.last orelse return;
        self.last = null;
        const died = last.others_died + (last.nodes -| nodes);
        if (!last.full and died >= last.grown / 2) {
            self.waits = .no;
            self.in_vain = 0;
        } else if (last.before_task >= least_told and died < last.before_task / 2) {
            if (last.ours) {
                self.in_vain +|= 1;
                self.waits = .for_ours;
                self.until = self.collection +% ((@as(u32, 1) << self.in_vain) - 1);
            } else {
                self.in_vain = @max(self.in_vain, 1);
                // (One of ours may have it wait for longer.)
                if (self.waits == .for_ours and !self.isOver()) return;
                self.waits = .for_v8s;
                self.until = self.collection +% 1;
            }
        }
    }

    /// Whether the next may be asked for.
    pub fn mayAsk(self: *const Pace) bool {
        return self.waits == .no or self.isOver();
    }

    /// V8 has had the collection that is waited for.
    fn isOver(self: *const Pace) bool {
        return @as(i32, @bitCast(self.until -% self.collection)) <= 0;
    }

    /// The event loop has nothing to do at `now`. The agent's objects are `objects`, and its young collections have dropped `dropped` of them
    /// since the last full one; `lists`: those of its collections have room to give. How long from here it may wait until that is looked at.
    /// Null: for as long as it likes. Not at the young ones alone where those that the agent asked for found little dead. (What V8's own
    /// found while a page was loaded says nothing of what is left of that, and it is looked at once.)
    pub fn untilRest(self: *Pace, objects: Objects, dropped: u64, lists: bool, now: u64) ?u64 {
        const what: Rest.What = if (objects.grown >= least_at_rest and (self.waits != .for_ours or self.isOver())) .young else if (lists) .lists else if (dropped >= much_dropped) .all else {
            self.rest = .{};
            return null;
        };
        if (self.rest.due == 0 or !std.meta.eql(self.rest.objects, objects) or self.rest.what != what) {
            self.rest = .{ .objects = objects, .due = now + if (what == .all) long_rest_ns else rest_ns, .what = what };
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

/// v8_wrapper.cpp's CraneRoundHooks, field for field: each collection of an agent is told, with its storage. In V8's collector.
pub const Hooks = extern struct {
    begins: *const fn (storage: ?*anyopaque, collection: u32, full: bool, live: usize) callconv(.c) void,
    over: *const fn (storage: ?*anyopaque, live: usize) callconv(.c) void,
};

/// What an agent's objects that are no nodes hold which were made since the last collection, of an agent that nobody counts them for.
pub const none_counted: usize = 0;

/// What array buffers an agent makes (v8_wrapper.cpp CraneBufferCount, field for field; GitHub #1942): its allocator counts them, on whatever thread one is made.
/// V8 counts their bytes toward its next full collection alone, and a page that reads a body as a stream makes 4 MB of them for 4 MB of it: a full collection
/// came for every 12 MB, for buffers that were dead since the turn after their making. A young one finds them as well.
///
/// What was made since the last collection is what the next one is for, and not by how much there is more: V8 gives the dead ones back beside the page, on a thread
/// that has its turn when it has. Where other work kept it waiting they went in the middle of what the page made next, which was taken for none then, and full
/// collections came in place of the young (GitHub #2563). What goes without any collection, as a buffer whose page detaches it, is counted as the others.
///
/// THEIR OWN JUDGEMENT. What a collection found dead V8 takes from its own count at once, in its pause (16.0.141.32 src/heap/array-buffer-sweeper.cc, RequestSweep:
/// a fact). Where that is less than half of what was new, the page keeps its buffers, and the next is due at twice as much, up to `most_due`. Any collection says it, a
/// full one of V8's as well: that finds what the page kept for a while and then dropped.
pub const Buffers = extern struct {
    made: usize = 0,
    /// What had been made at the last collection.
    seen: usize = 0,
    /// What V8 counted of the memory outside of its heap when the one under way began.
    before: usize = 0,
    /// How much may be made until the next; 0: `most_grown`.
    due: usize = 0,

    const most_due = 16 * most_grown;
    const least_judged = most_grown / 4;

    /// What was made since the last collection.
    fn grown(self: *const Buffers) callconv(hot) usize {
        return @atomicLoad(usize, &self.made, .monotonic) -% self.seen;
    }

    fn mostGrown(self: *const Buffers) callconv(hot) usize {
        return if (self.due == 0) most_grown else self.due;
    }

    /// Whether they call for a collection.
    fn isDue(self: *const Buffers) callconv(hot) bool {
        return self.grown() >= self.mostGrown();
    }

    /// One begins, for whatever. `bytes`: what V8 counts of the memory outside of its heap.
    fn begins(self: *Buffers, bytes: usize) void {
        self.before = bytes;
    }

    /// It is over: whether it was worth it. (Of one that had little new nothing is known.)
    fn over(self: *Buffers, bytes: usize) void {
        const new = self.grown();
        if (new >= least_judged) self.due = if (self.before -| bytes >= new / 2) most_grown else @min(2 * self.mostGrown(), most_due);
        self.countsFromHere();
    }

    fn countsFromHere(self: *Buffers) void {
        self.seen = @atomicLoad(usize, &self.made, .monotonic);
    }
};

/// The collections of the agent whose isolate and storage these are are told to it from here (isolate_templates.
/// getOrCreateTemplateStorage), until `uninstall`.
pub fn install(isolate: *ffi.Isolate, storage: *isolate_templates.IsolateTemplates) void {
    if (ffi.v8_Isolate_SetRoundHooks(isolate, &.{ .begins = &beginsHook, .over = &overHook }, storage)) |young| storage.young_others = young;
    storage.buffers = ffi.v8_Isolate_BufferCount(isolate);
}

pub fn uninstall(isolate: *ffi.Isolate) void {
    _ = ffi.v8_Isolate_SetRoundHooks(isolate, null, null);
}

/// What V8 counts of the memory outside of its heap, in a collection: its isolate is the current one.
fn outside() usize {
    return ffi.v8_Isolate_GetExternalMemory(ffi.v8_Isolate_GetCurrent() orelse return 0);
}

fn beginsHook(raw: ?*anyopaque, collection: u32, full: bool, live: usize) callconv(.c) void {
    const storage: *isolate_templates.IsolateTemplates = @ptrCast(@alignCast(raw.?));
    // (Is one due for those that wait still? The agent's next engine-task step says so: protocol_agents.payNavigationCollection.)
    if (full and storage.let_go.collected()) if (storage.external_isolate) |isolate| ffi.v8_Isolate_OweNavigationCollection(@ptrCast(isolate));
    const memory = storage.external_memory;
    const grown = storage.young_others.* + if (memory) |m| m.grown() else 0;
    if (storage.buffers) |buffers| buffers.begins(outside());
    storage.young_pace.begins(collection, full, if (memory) |m| m.live else 0, live, grown);
}

fn overHook(raw: ?*anyopaque, live: usize) callconv(.c) void {
    const storage: *isolate_templates.IsolateTemplates = @ptrCast(@alignCast(raw.?));
    // Of a page whose nodes have no wrappers no collection finds any dead, and no safe point says that it was here. What the dead of any
    // other hold goes at the next one (`ExternalMemory.collected`).
    if (storage.external_memory) |memory| memory.countsFromHere();
    if (storage.buffers) |buffers| buffers.over(outside());
    storage.young_pace.over(live);
}

/// The event loop's turn, between two tasks of the agent whose isolate this is; it is entered.
pub fn betweenTasks(isolate: *ffi.Isolate) callconv(hot) void {
    const storage = isolate_templates.getTemplateStorage(isolate) orelse return;
    const memory = storage.external_memory;
    const nodes = if (memory) |m| m.grown() else 0;
    const grown = nodes + storage.young_others.*;
    const pace = &storage.young_pace;
    pace.before_task = grown;
    if (pace.rest.due != 0 and collectsAtRest(isolate, storage, nodes)) return;
    if (pace.last != null and canBeJudged(storage)) pace.judge(if (memory) |m| m.after_collection else 0);
    if (grown < pace.due() or !pace.mayAsk()) {
        const buffers = storage.buffers orelse return ffi.v8_Isolate_YoungCollectionWhenFull(isolate);
        if (!buffers.isDue()) return ffi.v8_Isolate_YoungCollectionWhenFull(isolate);
        // (What it finds dead of the objects says nothing of whether these are worth one. While V8 marks for a full one its task does nothing.)
        const last = pace.collection;
        if (ffi.v8_Isolate_RunYoungCollection(isolate, nodes + buffers.grown(), 1) and pace.collection == last) buffers.countsFromHere();
        return;
    }
    const before = pace.collection;
    if (!ffi.v8_Isolate_RunYoungCollection(isolate, nodes, pace.due())) return;
    // While V8 marks for a full one its task does nothing, and the next is due when there is as much more.
    if (!pace.asked(before)) if (memory) |m| m.countsFromHere();
}

/// Whether what the last collection found dead has gone: the safe point after it was here (external_memory.zig `collectionOver`), and if it
/// was a full one nothing is left of the pages that it may have found, which go in slices (DeferredTeardown.left; GitHub #2121). An agent
/// with no nodes has nothing to wait for.
fn canBeJudged(storage: *const isolate_templates.IsolateTemplates) callconv(hot) bool {
    if (storage.external_memory == null) return true;
    if (storage.external_collection != storage.young_pace.collection) return false;
    const queue = storage.deferred_teardown orelse return true;
    return !queue.leftWaits() or !storage.young_pace.last.?.full;
}

/// The collection that a navigation owed is over (protocol_agents.payNavigationCollection). It found the page that was left, whose nodes go
/// after it, and says nothing of what the page that is there now keeps: that one has the young collections which it is due.
pub fn navigationPaid(isolate: *ffi.Isolate) void {
    const storage = isolate_templates.getTemplateStorage(isolate) orelse return;
    storage.young_pace.last = null;
}

/// The agent asks V8 to mark in steps, for pages that the back/forward cache let go (protocol_agents.collectWhatWasLetGo): between two tasks, a
/// young collection of what there is goes before it. The wrapper of a node that script has looked at and dropped is gone behind a young one, and
/// behind a full one it is old and stays with its node, for the walk of the tree keeps it: each page that the cache keeps would be marked with all
/// that its script ever looked at, once for every page that goes after it.
pub fn beforeSteps(isolate: *ffi.Isolate) void {
    const storage = isolate_templates.getTemplateStorage(isolate) orelse return;
    if (!ffi.v8_Isolate_RunYoungCollection(isolate, if (storage.external_memory) |memory| memory.grown() else 0, 1)) return;
    // It comes while a page loads, or has just loaded, and says nothing of what that one drops while it works.
    storage.young_pace.last = null;
}

/// `betweenTasks` where the loop has waited, with something to look at: whether it waited for long enough, and a collection came of it.
noinline fn collectsAtRest(isolate: *ffi.Isolate, storage: *isolate_templates.IsolateTemplates, nodes: usize) bool {
    const pace = &storage.young_pace;
    const now = platform.monotonicNow().ns;
    const objects = objectsOf(storage, nodes);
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
        .young => {
            if (!ffi.v8_Isolate_RunYoungCollection(isolate, nodes + if (storage.buffers) |buffers| buffers.grown() else 0, least_at_rest)) return false;
            // What a page has at rest, one that has just loaded, say, tells nothing of what it drops while it works.
            pace.last = null;
            if (storage.external_memory) |memory| memory.countsFromHere();
        },
        // V8 marks beside the page from here, and ends that in tasks of its own.
        .all => {
            storage.let_go.asked();
            ffi.v8_Isolate_MemoryPressureNotification(isolate, .moderate);
        },
        .lists => {
            if (node_wrappers.registryOf(isolate)) |registry| registry.giveRoomBack();
            return false;
        },
    }
    return true;
}

/// The event loop has nothing to do, and asks how long it may wait: until the agent whose isolate this is has rested, when there is
/// something to look at then (`Pace.untilRest`). Null: for nothing of that.
pub fn untilRest(isolate: *ffi.Isolate) ?u64 {
    const storage = isolate_templates.getTemplateStorage(isolate) orelse return null;
    const objects = objectsOf(storage, if (storage.external_memory) |memory| memory.grown() else 0);
    const dropped = ffi.v8_Isolate_DroppedSinceFull(isolate);
    const lists = if (node_wrappers.registryOf(isolate)) |registry| registry.hasRoomToGive() else false;
    // (No clock is read for a page that makes nothing.)
    return storage.young_pace.untilRest(objects, dropped, lists, if (objects.grown < least_at_rest and dropped < much_dropped and !lists) 0 else platform.monotonicNow().ns);
}

/// `nodes`: what of it the agent's nodes hold.
fn objectsOf(storage: *const isolate_templates.IsolateTemplates, nodes: usize) Pace.Objects {
    return .{ .grown = nodes + storage.young_others.* + if (storage.buffers) |buffers| buffers.grown() else 0, .collection = storage.young_pace.collection };
}
