//! A `use` that would show itself shows nothing (SVG 2, 5.5 and 5.5.1, "invalid circular references"): src/dom/svg_use_shadow.zig, `hasCycle`. What is
//! drawn is asked of the outermost one's getBBox(): x, y, width and height. Chrome 160 gives each of these answers; Firefox 162 goes round once more
//! where several elements make the ring (asked of both on December 29, 2026). (GitHub #2225.)
const std = @import("std");
const helpers = @import("edges_node_holders_helpers.zig");

const rect = "<rect width=10 height=10 />";

const Case = struct { svg: []const u8, box: []const u8 };

const cases = [_]Case{
    // Itself, and what it is in.
    .{ .svg = "<use id=o href=#o x=20 />", .box = "0 0 0 0" },
    .{ .svg = "<g id=a>" ++ rect ++ "<use id=o href=#a x=20 /></g>", .box = "0 0 0 0" },
    .{ .svg = "<g id=a>" ++ rect ++ "<g><use id=o href=#a x=20 /></g></g>", .box = "0 0 0 0" },
    .{ .svg = "<use id=o href=#svg x=20 />" ++ rect, .box = "0 0 0 0" },
    // An instance of it, in the tree that the outer one shows: the whole of what is shown, or a part of it.
    .{ .svg = "<use id=o href=#a /><g id=a>" ++ rect ++ "<use href=#a x=20 /></g>", .box = "0 0 10 10" },
    .{ .svg = "<use id=o href=#x /><g id=x><g id=y>" ++ rect ++ "<use href=#y x=20 /></g></g>", .box = "0 0 10 10" },
    .{ .svg = "<use id=o href=#q width=100 height=100 /><symbol id=q>" ++ rect ++ "<use href=#q x=20 width=100 height=100 /></symbol>", .box = "0 0 10 10" },
    // Rings of several: each of them once.
    .{ .svg = "<use id=o href=#p x=20 /><use id=p href=#o y=20 />", .box = "0 0 0 0" },
    .{ .svg = "<use id=o href=#a /><g id=a>" ++ rect ++ "<use href=#b x=20 /></g><g id=b>" ++ rect ++ "<use href=#a y=20 /></g>", .box = "0 0 30 10" },
    .{ .svg = "<use id=o href=#s /><g id=s>" ++ rect ++ "<use href=#a x=20 /></g><g id=a>" ++ rect ++ "<use href=#b x=20 /></g><g id=b>" ++ rect ++ "<use href=#a x=20 /></g>", .box = "0 0 50 10" },
    // The same more than once is no ring.
    .{ .svg = "<use id=o href=#p x=20 /><use id=p href=#r x=20 /><rect id=r width=10 height=10 />", .box = "40 0 10 10" },
    .{ .svg = "<use id=o href=#a /><g id=a><use href=#r /><use href=#b x=20 /></g><g id=b><use href=#r x=20 /></g><rect id=r width=10 height=10 />", .box = "0 0 50 10" },
};

fn run() !void {
    const page = try helpers.Page.open();
    defer page.close();
    var failures: usize = 0;
    for (cases) |case| {
        const markup = try std.fmt.allocPrint(std.testing.allocator, "<svg id=svg width=400 height=400>{s}</svg>", .{case.svg});
        defer std.testing.allocator.free(markup);
        const source = try std.fmt.allocPrint(std.testing.allocator, "document.body.innerHTML = {f}; {{ const b = document.querySelector('#o').getBBox(); [b.x, b.y, b.width, b.height].join(' ') }}", .{std.json.fmt(markup, .{})});
        defer std.testing.allocator.free(source);
        const box = try page.evaluate(source);
        defer std.testing.allocator.free(box);
        if (std.mem.eql(u8, box, case.box)) continue;
        std.debug.print("{s}: expected {s}, got {s}\n", .{ case.svg, case.box, box });
        failures += 1;
    }
    try std.testing.expectEqual(@as(usize, 0), failures);
}

test "a use that would show itself shows nothing, and the same thing shown twice is shown twice" {
    try helpers.onFreshThread(run);
}
