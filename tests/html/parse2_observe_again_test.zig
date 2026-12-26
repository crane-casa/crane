//! A second observe() of an element with the same box is nothing (GitHub #1293): a page whose callback observes again was called in every frame,
//! with an error each time. Chrome 160 and Firefox 162 gave the calls below (Resize Observer 1, observe() step 1 says otherwise:
//! docs/deviations.md).
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn observes() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.body.innerHTML = '<div id=box style="width: 50px; height: 50px"></div>';
        \\globalThis.calls = 0; globalThis.errors = 0; globalThis.again = true;
        \\addEventListener('error', () => { errors++; });
        \\// Not for ever, where each call would bring the next one.
        \\globalThis.observer = new ResizeObserver(entries => { calls += entries.length; if (again && calls < 9) observer.observe(box); });
        \\// The calls and the errors of the next five frames.
        \\globalThis.frames = todo => { globalThis.said = 'nothing'; calls = errors = 0; todo(); let left = 5; const next = () => { if (left--) requestAnimationFrame(next); else said = calls + ' ' + errors; }; next(); };
    );
    for ([_][2][]const u8{
        .{ "observer.observe(box)", "1 0" },
        .{ "observer.observe(box)", "0 0" },
        .{ "observer.observe(box, { box: 'content-box' })", "0 0" },
        .{ "again = false, box.style.width = '60px'", "1 0" },
        // Another box starts over, and so does an observation that has ended.
        .{ "observer.observe(box, { box: 'border-box' })", "1 0" },
        .{ "observer.observe(box, { box: 'border-box' })", "0 0" },
        .{ "observer.observe(box)", "1 0" },
        .{ "observer.unobserve(box), observer.observe(box)", "1 0" },
        .{ "observer.disconnect(), observer.observe(box)", "1 0" },
    }) |row| {
        errdefer std.debug.print("{s}\n", .{row[0]});
        const source = try std.fmt.allocPrint(testing.allocator, "frames(() => {{ {s}; }})", .{row[0]});
        defer testing.allocator.free(source);
        try page.run(source);
        try page.settle();
        const said = try page.evaluate("said");
        defer testing.allocator.free(said);
        try testing.expectEqualStrings(row[1], said);
    }
}

test "a second observe() of an element with the same box is nothing" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(observes);
}
