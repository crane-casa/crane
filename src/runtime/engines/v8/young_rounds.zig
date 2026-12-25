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
//! What a young collection costs is what lives through it, and each object that lives is moved twice at most, whenever they come. A page
//! that keeps what it makes pays a few of them for nothing, one for each 4 MB of its nodes, which took it fifty times as long to make.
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

/// The event loop's turn, between two tasks of the agent whose isolate this is; it is entered.
pub inline fn betweenTasks(isolate: *ffi.Isolate) void {
    const storage = isolate_templates.getTemplateStorage(isolate) orelse return;
    const nodes = if (storage.external_memory) |memory| memory.grown() else 0;
    if (!ffi.v8_Isolate_RunYoungCollection(isolate, nodes, most_grown)) return;
    // Of a page whose nodes have no wrappers no collection finds any dead, and none says that it was here: the next is due when there are
    // as many more. So it is when V8 was marking for a full one, and this did nothing.
    if (storage.external_memory) |memory| memory.countsFromHere();
}
