//! An IntersectionObserver says that its target intersects when the ratio has reached the first of its thresholds, and says nothing of what
//! is below that one (Intersection Observer, "run the update intersection observations steps"; docs/deviations.md; GitHub #1648). Every
//! value is what Chrome 160, Firefox 162 and Safari 27.3 say of the same page.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

/// `#t`, 40 px high, and `#e`, of no height, 200 px down the contents of `#s`, which shows 100 px of them. Each observer writes down what it
/// is told: how far `#s` was scrolled, whether the target intersects, and the ratio.
const script =
    \\document.body.innerHTML = '<div id=s style="width:200px;height:100px;overflow:auto;border:2px solid;position:relative"><div id=t style="position:absolute;top:200px;width:50px;height:40px"></div><div id=e style="position:absolute;top:200px;width:50px;height:0"></div><div style="height:600px"></div></div>';
    \\globalThis.$ = (id) => document.getElementById(id); globalThis.said = {};
    \\const watch = (name, options, target = 't') => { said[name] = []; new IntersectionObserver((entries) => { for (const e of entries) said[name].push(`${$('s').scrollTop} ${e.isIntersecting} ${Math.round(e.intersectionRatio * 100) / 100}`); }, { root: $('s'), ...options }).observe($(target)); };
    \\watch('1', { threshold: 1 }); watch('0.5', { threshold: 0.5 }); watch('0.25, 0.5, 0.75', { threshold: [0.25, 0.5, 0.75] }); watch('0', {}); watch('0, 1', { threshold: [0, 1] });
    \\watch('1, no height', { threshold: 1 }, 'e'); watch('0, no height', {}, 'e'); watch('1, a root that is smaller', { threshold: 1, rootMargin: '-35px 0px' });
;

/// Into view from below, through it, and out at the top: the target touches the lower edge at 100 and is whole from 140 to 200, and it
/// touches the upper edge at 240.
const offsets = [_]u32{ 90, 100, 110, 120, 130, 140, 200, 220, 230, 239, 240, 250 };

const expected = [_][2][]const u8{
    .{ "1", "0 false 0, 140 true 1, 220 false 0.5" },
    .{ "0.5", "0 false 0, 120 true 0.5, 230 false 0.25" },
    .{ "0.25, 0.5, 0.75", "0 false 0, 110 true 0.25, 120 true 0.5, 130 true 0.75, 220 true 0.5, 230 true 0.25, 239 false 0.03" },
    // The first threshold is 0: to touch is enough.
    .{ "0", "0 false 0, 100 true 0, 250 false 0" },
    .{ "0, 1", "0 false 0, 100 true 0, 140 true 1, 220 true 0.5, 250 false 0" },
    // A target without an area is seen whole or not at all.
    .{ "1, no height", "0 false 0, 100 true 1, 220 false 0" },
    .{ "0, no height", "0 false 0, 100 true 1, 220 false 0" },
    // 30 px of the 40 are the most that it can be.
    .{ "1, a root that is smaller", "0 false 0" },
};

fn walk() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(script);
    try page.settle();
    for (offsets) |y| {
        var buffer: [48]u8 = undefined;
        try page.run(try std.fmt.bufPrint(&buffer, "$('s').scrollTop = {d};", .{y}));
        try page.settle();
    }
    var failures: usize = 0;
    for (expected) |one| {
        const answer = try std.fmt.allocPrint(testing.allocator, "said['{s}'].join(', ')", .{one[0]});
        defer testing.allocator.free(answer);
        const got = try page.evaluate(answer);
        defer testing.allocator.free(got);
        if (std.mem.eql(u8, one[1], got)) continue;
        failures += 1;
        std.debug.print("\nthreshold {s}\n  expected {s}\n  got      {s}\n", .{ one[0], one[1], got });
    }
    try testing.expectEqual(@as(usize, 0), failures);
}

test "an IntersectionObserver's target intersects from the first threshold on" {
    try helpers.onFreshThread(walk);
}

/// Forty boxes wholly in view in a frame that is scaled, whose places are sums of numbers that end nowhere in binary: how many are told to
/// intersect, and as a whole. All of them in Firefox 162 and Safari 27.3; Chrome 160 says of 16 that they do not, with ratios such as 0.9999994.
const scaled =
    \\document.body.innerHTML = '<iframe id=f style="position:absolute;left:10.1px;top:7.3px;width:600.7px;height:500.3px;border:0;transform-origin:0 0;transform:scale(1.1)"></iframe>';
    \\const d = document.getElementById('f').contentDocument; d.body.innerHTML = [...Array(40).keys()].map((i) => `<div style="position:absolute;left:${3.7 * i + 0.1}px;top:${5.3 * i + 0.2}px;width:${7.9 + i / 7}px;height:${9.1 + i / 3}px"></div>`).join('');
    \\globalThis.whole = 0; globalThis.io = new IntersectionObserver((entries) => { for (const e of entries) if (e.isIntersecting && e.intersectionRatio === 1) whole++; }, { threshold: 1 }); for (const e of d.body.children) io.observe(e);
;

fn wholeInAScaledFrame() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(scaled);
    try page.settle();
    const got = try page.evaluate("whole");
    defer testing.allocator.free(got);
    try testing.expectEqualStrings("40", got);
}

test "a box that is wholly in view has the ratio 1, whatever the last digits of its place are" {
    try helpers.onFreshThread(wholeInAScaledFrame);
}
