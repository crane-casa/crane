//! What a `use` element costs to show, and to take away, does not grow with how many others wait for their trees (src/dom/svg_use_shadow.zig): a drawing of 100,000 of them took minutes, and
//! Chrome 160, Firefox 162 and Safari 27.3 take a second or a few.
const std = @import("std");
const instruction_count = @import("instruction_count");
const helpers = @import("edges_node_holders_helpers.zig");

/// The instructions of `source`, in a page with `count` icons that nobody has looked at yet.
fn costIn(count: usize, source: []const u8) !u64 {
    var least: u64 = std.math.maxInt(u64);
    for (0..3) |_| {
        const page = try helpers.Page.open();
        defer page.close();
        const make = try std.fmt.allocPrint(std.testing.allocator,
            \\globalThis.svg = new DOMParser().parseFromString('<svg xmlns="http://www.w3.org/2000/svg"><rect id="r" width="4" height="4"/>' + '<use href="#r"/>'.repeat({d}) + '</svg>', 'text/xml').documentElement;
            \\document.body.append(svg);
        , .{count});
        defer std.testing.allocator.free(make);
        var counter: ?instruction_count.Counter = null;
        defer if (counter) |*one| one.deinit();
        // (One task has all of it: none of the trees is made behind it.)
        try page.run(make);
        counter = try .start();
        try page.run(source);
        least = @min(least, counter.?.read());
    }
    return least;
}

fn shown() !void {
    const look = "for (let i = 0; i < 50; i++) if (svg.children[20 + i].getBBox().width !== 4) throw i;";
    const some = try costIn(200, look);
    const many = try costIn(8000, look);
    if (many >= some + some / 2) std.debug.print("50 icons of 200: {d} instructions, of 8,000: {d}\n", .{ some, many });
    try std.testing.expect(many < some + some / 2);
}

test "an icon is shown at the same cost, however many others wait" {
    try helpers.onFreshThread(shown);
}

fn takenAway() !void {
    const some = try costIn(1000, "svg.remove();");
    const many = try costIn(8000, "svg.remove();");
    if (many >= 12 * some) std.debug.print("1,000 icons go: {d} instructions, 8,000: {d}\n", .{ some, many });
    try std.testing.expect(many < 12 * some);
}

test "icons that go cost as many times more as they are" {
    try helpers.onFreshThread(takenAway);
}
