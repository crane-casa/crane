//! A property's name is read out of V8 once between two collections (string_caches.zig `propertyText`; lane bind621,
//! GitHub #621).
//!
//! V8 has one String for each name it looks up, and hands it to a named interceptor. Its text is found by its address, in
//! the table an argument's is found in - right only while no collection has begun, so the table is emptied as each begins,
//! a young one too. What a wrong rule would do is give one name's text to another String at the same address: the names
//! here are made by script, dropped, and made again after collections of both kinds.

const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const engine = @import("engine");
const page_mod = @import("evt657_page.zig");
const Page = page_mod.Page;
const ffi = @import("v8").ffi;

/// The adapter's counters count in Debug alone.
const counts = builtin.mode == .debug;

fn collect(page: *Page, young: bool) void {
    const isolate: *ffi.Isolate = @ptrCast(@alignCast(page.agent));
    if (young) ffi.v8_test_Isolate_MinorGC(isolate, 1) else ffi.v8_Isolate_RequestGarbageCollectionOwing(isolate);
}

fn counter(page: *Page, comptime name: []const u8) !i64 {
    const Read = struct {
        value: i64 = -1,
        fn steps(data: ?*anyopaque) void {
            const read: *@This() = @ptrCast(@alignCast(data.?));
            const counters = engine.diagnosticCounters(testing.allocator) catch return;
            defer testing.allocator.free(counters);
            for (counters) |c| if (std.mem.eql(u8, c.name, name)) {
                read.value = c.value;
            };
        }
    };
    var read: Read = .{};
    try engine.runInRealm(page.realm, Read.steps, &read);
    if (read.value < 0) return error.NoSuchCounter;
    return read.value;
}

const objects =
    \\globalThis.el = document.createElement('div');
    \\el.setAttribute('data-id', '7'); el.setAttribute('title', 't');
    \\globalThis.data = el.dataset; globalThis.attrs = el.attributes; globalThis.attr = attrs.title;
    \\globalThis.reads = (n) => { for (let i = 0; i < n; i++) if (data.id !== '7' || attrs.title !== attr || data.none !== undefined) return 'wrong at ' + i; return 'ok'; };
    \\reads(1)
;

test "a name is read out of V8 at the first read after a collection, young or full, and found by its String after that" {
    if (!counts) return error.SkipZigTest;
    var page = try Page.make();
    defer page.end();
    try page_mod.ok(page.realm, objects);
    for ([_]bool{ true, false, true, false }) |young| {
        errdefer std.debug.print("after a {s} collection\n", .{if (young) "young" else "full"});
        collect(&page, young);
        const before = try counter(&page, "property_name_reads");
        try page_mod.ok(page.realm, "reads(1)");
        // `id`, `title` and `none`.
        try testing.expectEqual(before + 3, try counter(&page, "property_name_reads"));
        try page_mod.ok(page.realm, "reads(50)");
        try testing.expectEqual(before + 3, try counter(&page, "property_name_reads"));
    }
}

test "a String passed as an argument and as a property's name has one text" {
    if (!counts) return error.SkipZigTest;
    var page = try Page.make();
    defer page.end();
    try page_mod.ok(page.realm, objects);
    collect(&page, false);
    const names = try counter(&page, "property_name_reads");
    // Twice: a String asked for once keeps no place in the table (string_caches.zig `Arguments.once`).
    try page_mod.ok(page.realm, "globalThis.asked = 'id'; el.hasAttribute(asked) || el.hasAttribute(asked) || data[asked] !== '7' ? 'wrong' : 'ok'");
    try testing.expectEqual(names, try counter(&page, "property_name_reads"));
}

test "names made, dropped and made again across collections are each their own text" {
    var page = try Page.make();
    defer page.end();
    try page_mod.ok(page.realm, objects);
    try page_mod.ok(page.realm,
        \\for (let i = 0; i < 64; i++) el.setAttribute('data-k' + i, 'v' + i);
        \\// No script source has these names, so V8 lets their Strings go once nothing asks.
        \\globalThis.round = (r) => {
        \\  for (let i = 0; i < 64; i++) {
        \\    const at = (i * 13 + r) % 64, text = data['k' + at];
        \\    if (text !== 'v' + at) return 'k' + at + ' is ' + text + ' in round ' + r;
        \\    if (data['z' + r + '_' + at] !== undefined || attrs['z' + at + '_' + r] !== undefined) return 'a name nobody has, in round ' + r;
        \\  }
        \\  return 'ok';
        \\};
        \\'ok'
    );
    var source: [32]u8 = undefined;
    for (0..60) |r| {
        try page_mod.ok(page.realm, try std.fmt.bufPrint(&source, "round({d})", .{r}));
        if (r % 4 != 3) collect(&page, r % 2 == 0);
    }
}
