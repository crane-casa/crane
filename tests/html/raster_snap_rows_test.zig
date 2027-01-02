//! A page with many rows that snap is snapped anew after each layout, and each row looks at what is in it (html.scroll_snap `settle`; GitHub #2736). It looked at all that snaps anywhere on the page: a front
//! page with some thirty rows spent most of each frame so.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const instruction_count = @import("instruction_count");
const helpers = @import("edges_node_holders_helpers.zig");

const script =
    \\globalThis.make = (rows) => { document.body.innerHTML = '<div id=beside style="height: 10px"></div>' + `<div class=row style="display: flex; overflow: auto; width: 300px; scroll-snap-type: x mandatory">${'<p style="flex: 0 0 200px; scroll-snap-align: start">part</p>'.repeat(10)}</div>`.repeat(rows);
    \\  for (const row of document.querySelectorAll('.row')) row.scrollLeft = 200; n = 0; globalThis.where = () => [...document.querySelectorAll('.row')].map((row) => row.scrollLeft).join(); };
    \\globalThis.n = 0; globalThis.next = () => { beside.style.height = 10 + ++n % 2 + 'px'; return document.querySelector('.row').scrollLeft; };
;

fn change(page: helpers.Page) !void {
    try page.run("for (let i = 0; i < 20; i++) next()");
}

fn check() !void {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(script);
    var counts: [2]u64 = undefined;
    for (&counts, [_]u32{ 8, 64 }) |*count, rows| {
        var source: [32]u8 = undefined;
        try page.run(try std.fmt.bufPrint(&source, "make({d})", .{rows}));
        try change(page);
        count.* = try instruction_count.of(change, .{page});
        // Each is where it was, at its second part.
        const where = try page.evaluate("new Set(where().split(',')).size + ' ' + where().split(',')[0]");
        defer testing.allocator.free(where);
        try testing.expectEqualStrings("1 200", where);
    }
    errdefer std.debug.print("{d} instructions with 8 rows, {d} with 64\n", .{ counts[0], counts[1] });
    // (Eight times as many rows: 64 times the work, where each looked at what is in all of them.)
    try testing.expect(counts[1] < 16 * counts[0]);
}

test "after a layout each row that snaps looks at what is in it, and not at what is in all of them" {
    try helpers.onFreshThread(check);
}

/// Boxes that are placed by an anchor are laid out again when something is scrolled. To learn how far a container goes it was scrolled there and back.
const anchored =
    \\document.body.innerHTML = '<div id=beside style="height: 10px"></div><div style="anchor-name: --a; width: 10px; height: 10px"></div><div style="position: absolute; position-anchor: --a; top: anchor(bottom); width: 5px; height: 5px"></div>' + '<div class=row style="display: flex; overflow: auto; width: 300px; scroll-snap-type: x mandatory"><p style="flex: 0 0 200px; scroll-snap-align: start">part</p><p style="flex: 0 0 200px; scroll-snap-align: start">part</p></div>'.repeat(20);
;

fn placed() !void {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    var counts: [2]u64 = undefined;
    for (&counts, [_][]const u8{ "0", "1" }) |*count, has| {
        try page.run(script ++ "\n" ++ anchored);
        // (The same page, with that box beside its anchor, and with it where it says itself.)
        if (has[0] == '0') try page.run("document.body.children[2].style.cssText = 'position: absolute; top: 20px; width: 5px; height: 5px'");
        try change(page);
        count.* = try instruction_count.of(change, .{page});
    }
    errdefer std.debug.print("{d} instructions without the anchored box, {d} with it\n", .{ counts[0], counts[1] });
    try testing.expect(counts[1] < 2 * counts[0]);
}

test "a container that snaps is not scrolled to learn how far it goes, so that what is placed by an anchor is not laid out for it" {
    try helpers.onFreshThread(placed);
}
