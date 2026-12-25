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
//! JavaScriptCore counts the memory behind its cells with that of the cells themselves toward its next young collection
//! (Source/JavaScriptCore/heap/Heap.cpp, reportExtraMemoryAllocated). In Chrome nodes are on a heap that has no young collections: they
//! wait for a full one, for which V8 counts their bytes.

const ffi = @import("ffi.zig");
const isolate_templates = @import("isolate_templates.zig");

/// What the objects of an agent hold more than after its last collection when it is time for the next. It is half of the least that V8 lets
/// a page's memory grow by after a collection before it begins to mark for a full one (8 MB: 15.7.112.43 and 16.0.141.32
/// src/heap/heap-controller.h, kMinimumAllocationLimitGrowingStep; 16.0 takes the limit from a square root, and never closer than that), and
/// a tree that a page copied or parsed is told to V8 at once: at 8 MB every second collection of a page that made and dropped trees was a
/// full one still. A page that makes and drops single nodes takes as many instructions for each at 2, 4 and 8 MB, whatever the size of the
/// young generation (counted at 8 and at 32 MB of it; GitHub #1382).
pub const most_grown = 4 * 1024 * 1024;

/// What the young collections that an agent asked for were worth, and when it may ask for the next (IsolateTemplates.young_pace).
///
/// V8 finds the wrapper of a node dead in a young collection only while it is as the browser made it (JSObject::IsUnmodifiedApiObject in
/// 15.7.112.43 and 16.0.141.32 src/objects/js-objects.cc), and what has lived through two is old: a full collection frees it, and no other.
/// So a young one moves all of a page's own elements, those of a class that it wrote and those that a framework has put a property on,
/// and the full one has to come for them just the same: 9 in 100 instructions more for each that a page makes and drops. A page that keeps
/// what it makes has as little of it.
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
};

/// The event loop's turn, between two tasks of the agent whose isolate this is; it is entered.
pub inline fn betweenTasks(isolate: *ffi.Isolate) void {
    const storage = isolate_templates.getTemplateStorage(isolate) orelse return;
    const memory = storage.external_memory;
    const nodes = if (memory) |m| m.grown() else 0;
    if (storage.young_pace.state != .open and !storage.young_pace.mayAsk(ffi.v8_Isolate_CollectionSerial(isolate), if (memory) |m| m.after_collection else 0)) return;
    const held = if (memory) |m| m.live else 0;
    var others: ffi.YoungCollection = undefined;
    if (!ffi.v8_Isolate_RunYoungCollection(isolate, nodes, storage.young_pace.due(), &others)) return;
    // Of a page whose nodes have no wrappers no collection finds any dead, and none says that it was here: the next is due when there are
    // as many more. So it is when V8 was marking for a full one, and this did nothing.
    if (memory) |m| m.countsFromHere();
    if (others.collection != 0) storage.young_pace.ask(.{ .collection = others.collection, .nodes = held, .grown = nodes + others.grown, .others_died = others.died });
}
