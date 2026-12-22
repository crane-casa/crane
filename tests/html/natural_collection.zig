//! The engine's own full collections, run by a page that allocates (GitHub
//! #754): what the NATURAL half of a test of collected objects waits for,
//! beside its FORCED half (TestUtils.gc()). The loop is the one
//! nl687_cached_collection_wrapper_test.zig, seq1_converted_object_gc_test.zig
//! and wedge1_handoff_roots_test.zig each have, as they have it.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");

/// The page's script: `collectByAllocating()` allocates until the engine has
/// run two full collections by itself, and answers how many it saw, which it
/// leaves in `collectedHere` too.
pub const script =
    \\globalThis.collectedHere = 0;
    \\globalThis.collectByAllocating = function () {
    \\  const start = fullCollections();
    \\  let junk = null;
    \\  for (let i = 0; i < 100000 && fullCollections() < start + 2; i++) junk = [new ArrayBuffer(1 << 20), { i }];
    \\  junk = null;
    \\  return collectedHere = fullCollections() - start;
    \\};
;

/// The counters `script` reads, as functions of the page. BORROWED by the
/// realm they are defined in until the Browser ends: keep them that long.
pub const Probes = struct {
    full: engine.BuiltinFunction = .{ .steps = fullCollections, .data = null },
    minor: engine.BuiltinFunction = .{ .steps = minorCollections, .data = null },

    /// `fullCollections()` and `minorCollections()` in `realm`: the engine's
    /// full and young-generation collections so far.
    pub fn define(self: *Probes, realm: runtime.Context) !void {
        try engine.defineBuiltinFunction(realm, "fullCollections", 0, &self.full);
        try engine.defineBuiltinFunction(realm, "minorCollections", 0, &self.minor);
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
