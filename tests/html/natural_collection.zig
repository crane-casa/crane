//! The engine's own full collections, run by a page that allocates (GitHub
//! #754): what the NATURAL half of a test of collected objects waits for,
//! beside its FORCED half (TestUtils.gc()). Shared by
//! nl687_cached_collection_wrapper_test.zig, seq1_converted_object_gc_test.zig
//! and wedge1_handoff_roots_test.zig, each of which had a loop of its own.
//!
//! That loop made 1 MiB ArrayBuffers and dropped each at once. V8 runs a young
//! collection for every 64 MiB of buffer memory young objects hold (V8
//! 15.7.112.43 src/heap/heap.cc Heap::AllocateExternalBackingStore), and one
//! of those frees every dropped buffer. It collects fully only when what it
//! counts reaches a limit set at the last full collection: up to four times
//! the heap that one kept, by a factor worked out from V8's own timed
//! collection speed (src/heap/heap-controller.cc
//! MemoryController::GrowingFactor). A limit more than 64 MiB away was never
//! reached, and the loop ran to its end - 100,000 buffers, 1,562 young
//! collections and no full one, a minute each time: on a busy host, whose
//! collections V8 times as slow, and beside 32 MiB of live script objects on
//! any host. The test then timed out.
//!
//! So what is allocated here dies OLD: an array is let go once two young
//! collections have run since it was made, and has then left the young
//! generation, where only a full collection frees it. The old generation only
//! grows, and the collection comes from the allocation itself, however slow
//! the host is:
//! - the young collection that finds the limit reached starts a full marking
//!   (Heap::CollectGarbage, Heap::StartIncrementalMarkingIfAllocationLimitIsReached);
//! - the young generation filling once more ends it: while a full marking is
//!   under way, a young collection is a full one
//!   (Heap::SelectGarbageCollector, "Incremental marking forced
//!   finalization"), whether or not the marking was finished.
//! From one full collection to the next that is at most four times what the
//! first kept, plus three young generations. Measured on the page of wedge1's
//! forty-target dispatch: 30 to 38 MiB for two collections, the same idle and
//! pinned beside a busy loop on each CPU.
//!
//! Arrays and not buffers: a buffer's memory does not fill the young
//! generation, so only the marking's own steps end it, or a second and wider
//! limit. Buffers kept until a collection had run ended every call too, but
//! each call took more of them than the one before: 82 in the first of the
//! eleven reports, 1,447 in the last.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");

/// The page's script: `collectByAllocating()` allocates until the engine has
/// run two full collections by itself - the first may have started before the
/// caller let go of what it wants collected - and answers how many it saw,
/// which it leaves in `collectedHere` too. A step is 1 MiB: 16 arrays of
/// 16,384 elements. The bound on the steps only turns an engine that never
/// collects into a failure (an answer under 2), never a pass. The script calls
/// only `Probes`' functions, which are builtins and no binding: a binding's
/// exit would run the finalizers the collection owes.
pub const script =
    \\globalThis.collectedHere = 0;
    \\globalThis.collectByAllocating = function () {
    \\  const start = fullCollections();
    \\  let young = minorCollections(), made = [], older = [];
    \\  for (let i = 0; i < 4096 && fullCollections() < start + 2; i++) {
    \\    made.push(Array.from({ length: 16 }, () => new Array(1 << 14).fill(i)));
    \\    const now = minorCollections();
    \\    if (now !== young) { young = now; older = made; made = []; }
    \\  }
    \\  made = older = null;
    \\  return collectedHere = fullCollections() - start;
    \\};
;

/// The counters `script` reads, as functions of the page. BORROWED by the
/// realm they are defined in until the Browser ends: keep them that long.
pub const Probes = struct {
    full: engine.BuiltinFunction = .{ .steps = fullCollections, .data = null },
    minor: engine.BuiltinFunction = .{ .steps = minorCollections, .data = null },
    by_the_clock: engine.BuiltinFunction = .{ .steps = fullCollectionsByTheClock, .data = null },

    /// `fullCollections()` and `minorCollections()` in `realm`: the engine's
    /// full and young-generation collections so far. And of the full ones
    /// `fullCollectionsByTheClock()`: V8 has two of them when a page has
    /// allocated little for eight seconds, whatever it holds, and a page that a
    /// thread checker slows down, or a busy host, does so in the middle of its
    /// work.
    pub fn define(self: *Probes, realm: runtime.Context) !void {
        try engine.defineBuiltinFunction(realm, "fullCollections", 0, &self.full);
        try engine.defineBuiltinFunction(realm, "minorCollections", 0, &self.minor);
        try engine.defineBuiltinFunction(realm, "fullCollectionsByTheClock", 0, &self.by_the_clock);
    }
};

/// The engine's counter `name` now.
fn counterValue(name: []const u8) runtime.EngineError!runtime.JSValue {
    const counters = engine.diagnosticCounters(testing.allocator) catch return error.OutOfMemory;
    defer testing.allocator.free(counters);
    for (counters) |counter| {
        if (std.mem.eql(u8, counter.name, name)) return runtime.JSValue.fromNumber(@floatFromInt(counter.value));
    }
    return error.OperationFailed;
}

fn fullCollections(_: ?*anyopaque, _: []const runtime.JSValue) runtime.EngineError!runtime.JSValue {
    return counterValue("full_gc_count");
}

fn minorCollections(_: ?*anyopaque, _: []const runtime.JSValue) runtime.EngineError!runtime.JSValue {
    return counterValue("minor_gc_count");
}

fn fullCollectionsByTheClock(_: ?*anyopaque, _: []const runtime.JSValue) runtime.EngineError!runtime.JSValue {
    return counterValue("full_gcs_by_the_clock");
}
