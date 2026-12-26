//! A young generation whose objects live grows at once and by twice as much: `--scavenger-fast-growth` (snapshot_loader.zig
//! RUNTIME_V8_FLAGS; [ruling node650-94], GitHub #1354).
//!
//! V8 lets a semispace grow to twice its size when more than it holds has lived. V8 16.0 moves what a young collection finds alive into the
//! old generation at once when most of it lived the last time, so all of it is counted once and not twice, and a page's young generation
//! grows late. With the flag one collection that 70 percent of a semispace lived through is enough, and the next is four times as large.

const std = @import("std");
const testing = std.testing;
const v8 = @import("v8");
const ffi = v8.ffi;
const loader = v8.snapshot_loader;
const Page = @import("evt657_page.zig").Page;
const ok = @import("evt657_page.zig").ok;

const mb = 1024 * 1024;

test "a young generation that its objects live in is four times as large after one collection" {
    var page = try Page.make();
    defer page.end();
    const isolate: *ffi.Isolate = @ptrCast(@alignCast(page.agent));
    // Arrays of small integers, four bytes each, all of them kept.
    try ok(page.realm, "globalThis.kept = []; globalThis.keep = (n) => { for (let i = 0; i < n; i++) kept.push(new Array(1024).fill(i)); return 'ok'; }; 'ok'");
    const before = ffi.v8_Isolate_YoungSemispace(isolate);
    errdefer std.debug.print("a semispace of {d} KB, and of {d} KB after a collection\n", .{ before / 1024, ffi.v8_Isolate_YoungSemispace(isolate) / 1024 });
    // A page begins with the least, and may have doubled it once.
    try testing.expect(before < 3 * mb);
    // Two collections: the first may find what lived before the page kept anything.
    for (0..2) |_| {
        const count = ffi.v8_Debug_MinorGCCount(isolate);
        for (0..64) |_| {
            if (ffi.v8_Debug_MinorGCCount(isolate) != count) break;
            try ok(page.realm, "keep(16)");
        } else return error.NoCollection;
        if (ffi.v8_Isolate_YoungSemispace(isolate) != before) break;
    }
    // (In pages, whose headers are no part of what the space can hold.)
    try testing.expect(ffi.v8_Isolate_YoungSemispace(isolate) > 3 * before);
}

test "V8 starts with the flag, at generation and at run time, before one whose effect a test sees" {
    for ([_][]const u8{ loader.RUNTIME_V8_FLAGS, loader.SNAPSHOT_V8_FLAGS }) |flags| {
        const at = std.mem.indexOf(u8, flags, " --scavenger-fast-growth ") orelse return error.TestExpectedFlag;
        try testing.expect(at < std.mem.indexOf(u8, flags, "--max-valid-polymorphic-map-count").?);
    }
}
