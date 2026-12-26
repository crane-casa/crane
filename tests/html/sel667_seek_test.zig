//! Who waits for a box hears of what a paused animation does to it (HTML 8.1.7.3 "update the rendering", steps 16 and 19): a page moves it by hand, by a
//! scroll position or a pointer's, and no frame of the animation's own comes. Chrome 160 and Firefox 162 say each of these.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

const Step = struct { []const u8, []const u8 };

fn sought() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.body.innerHTML = '<style>* { margin: 0 } #t { width: 100px; height: 10px } #u { width: 50px; height: 50px }</style><div id=t></div><div style="height: 3000px"></div><div id=u></div>';
        \\globalThis.log = [];
        \\new ResizeObserver((all) => { for (const e of all) log.push(e.contentRect.width); }).observe(t);
        \\new IntersectionObserver((all) => { for (const e of all) log.push(e.isIntersecting); }).observe(u);
    );
    try page.settle();
    for ([_]Step{
        .{ "", "100,false" },
        .{ "globalThis.a = t.animate([{ width: '100px' }, { width: '300px' }], 1000); globalThis.b = u.animate([{ marginTop: '0' }, { marginTop: '-3000px' }], 1000); a.pause(); b.pause();", "" },
        .{ "a.currentTime = 500;", "200" },
        .{ "b.currentTime = 999;", "true" },
        .{ "a.effect.setKeyframes([{ width: '100px' }, { width: '500px' }]);", "300" },
        .{ "a.effect.updateTiming({ duration: 2000 });", "200" },
        .{ "a.effect.composite = 'add';", "300" },
        .{ "a.effect.target = u;", "100" },
        .{ "a.effect.target = t;", "300" },
        // One that moves nothing says nothing.
        .{ "a.currentTime = 500;", "" },
        .{ "a.cancel();", "100" },
        .{ "b.effect = null;", "false" },
    }) |step| {
        errdefer std.debug.print("{s}\n", .{step[0]});
        try page.run(step[0]);
        try page.settle();
        const got = try page.evaluate("log.splice(0).join()");
        defer testing.allocator.free(got);
        try testing.expectEqualStrings(step[1], got);
    }
}

test "an observer hears of what a paused animation does to a box: another time, other keyframes, another duration or target, its end" {
    try helpers.onFreshThread(sought);
}
