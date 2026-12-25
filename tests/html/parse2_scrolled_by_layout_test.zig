//! What is scrolled is moved back when there is less of it, and hears of that (CSSOM View 13.2, "whenever an element gets scrolled"): in the frame
//! after the change, whether or not somebody asks where it is.
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

fn shorter() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.head.innerHTML = '<style>body { margin: 0 }</style>';
        \\document.body.innerHTML = '<div id=s style="width: 100px; height: 100px; overflow: auto"><div id=c style="height: 300px"></div></div><div id=t style="height: 3000px"></div>';
        \\globalThis.s = document.getElementById('s'); globalThis.c = document.getElementById('c'); globalThis.t = document.getElementById('t');
        \\globalThis.heard = [];
        \\globalThis.take = () => heard.splice(0).join();
        \\for (const type of ['scroll', 'scrollend']) { s.addEventListener(type, () => heard.push(type + ' ' + s.scrollTop)); addEventListener(type, () => heard.push('page ' + type + ' ' + scrollY)); }
        \\s.scrollTop = 100; scrollTo(0, 1000);
    );
    var said: std.ArrayList(u8) = .empty;
    defer said.deinit(testing.allocator);
    for ([_][]const u8{
        "",
        // Less in it than it was scrolled by, and nothing.
        "c.style.height = '150px'",
        "c.remove()",
        // It does not go back.
        "s.append(c); c.style.height = '300px'",
        // The page.
        "t.style.height = '1000px'",
        "t.remove()",
    }) |change| {
        try page.run(change);
        try page.settle();
        const heard = try page.evaluate("take()");
        defer testing.allocator.free(heard);
        try said.appendSlice(testing.allocator, heard);
        try said.append(testing.allocator, '\n');
    }
    const view = try page.evaluate("String(1100 - innerHeight)");
    defer testing.allocator.free(view);
    const expected = try std.fmt.allocPrint(testing.allocator,
        \\scroll 100,page scroll 1000,scrollend 100,page scrollend 1000
        \\scroll 50,scrollend 50
        \\scroll 0,scrollend 0
        \\
        \\page scroll {s},page scrollend {s}
        \\page scroll 0,page scrollend 0
        \\
    , .{ view, view });
    defer testing.allocator.free(expected);
    try testing.expectEqualStrings(expected, said.items);
}

test "what is scrolled hears of the end of its contents in the next frame" {
    try helpers.onFreshThread(shorter);
}
