//! Absolutely positioned boxes that `align-self` and `justify-self` place (CSS Position 3 4.3, CSS Align 3 6.1.2, 6.2.2; GitHub #1325): a dialog, a spinner or a
//! badge in the middle of its container by `inset: 0; place-self: center`. It stood in the top left corner, and without a size it was as large as the container.
//!
//! The rows are in sel667_aligned.js, which a browser runs as it stands.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn rows() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(@embedFile("sel667_aligned.js"));
    const answer = try page.evaluate("aligned()");
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings("ok", answer);
}

test "an absolutely positioned box is where its self-alignment says between its insets, and in a grid container without any" {
    try helpers.onFreshThread(rows);
}

fn changes() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.body.innerHTML = '<style>* { margin: 0 } #h { position: relative; font: 10px/1 Ahem; width: 400px; height: 100px } #g { height: 60px } #b { position: absolute; width: 20px; height: 20px }</style><div id=h><div id=g><div id=b>XX</div></div></div>';
        \\globalThis.at = () => { const c = h.getBoundingClientRect(), r = b.getBoundingClientRect(); return `${r.left - c.left},${r.top - c.top} ${r.width}x${r.height}`; };
    );
    // Each after the one before it, with nothing laid out but what a change reaches: Chrome 160 says the same of all of them, and Firefox 162 but that it
    // does not move the box when the one around it becomes higher.
    for ([_][2][]const u8{
        .{ "at()", "0,0 20x20" },
        .{ "b.style.inset = '10px 40px 20px 30px'; at()", "30,10 20x20" },
        .{ "b.style.placeSelf = 'center'; at()", "185,35 20x20" },
        .{ "b.style.placeSelf = 'end'; at()", "340,60 20x20" },
        .{ "h.style.width = '300px'; at()", "240,60 20x20" },
        .{ "h.style.height = '200px'; at()", "240,160 20x20" },
        .{ "b.style.width = b.style.height = 'auto'; at()", "240,170 20x10" },
        .{ "b.textContent = 'XXXX'; at()", "220,170 40x10" },
        .{ "b.style.placeSelf = 'stretch'; at()", "30,10 230x170" },
        .{ "b.style.placeSelf = ''; at()", "30,10 230x170" },
        .{ "b.style.alignSelf = 'center'; at()", "30,90 230x10" },
        .{ "b.style.justifySelf = 'right'; at()", "220,90 40x10" },
        .{ "h.style.direction = 'rtl'; at()", "220,90 40x10" },
        .{ "b.style.justifySelf = 'end'; at()", "30,90 40x10" },
        .{ "h.style.direction = ''; b.style.inset = ''; g.style.display = 'grid'; at()", "260,25 40x10" },
        .{ "g.style.height = '100px'; at()", "260,45 40x10" },
        .{ "g.style.padding = '10px 20px 30px 40px'; at()", "240,55 40x10" },
        .{ "b.style.placeSelf = ''; at()", "40,10 40x10" },
        .{ "g.style.placeItems = 'end center'; at()", "140,100 40x10" },
        .{ "b.style.alignSelf = 'start'; at()", "140,10 40x10" },
        .{ "g.style.position = 'relative'; at()", "130,0 40x10" },
        .{ "g.style.placeItems = ''; at()", "0,0 40x10" },
        .{ "b.style.alignSelf = 'end'; at()", "0,130 40x10" },
        .{ "g.style.height = '50px'; at()", "0,80 40x10" },
    }) |case| {
        const found = try page.evaluate(case[0]);
        defer testing.allocator.free(found);
        testing.expectEqualStrings(case[1], found) catch |err| {
            std.debug.print("{s}\n", .{case[0]});
            return err;
        };
    }
}

test "a change of what aligns a positioned box, of its size and of what it is in moves it at once" {
    try helpers.onFreshThread(changes);
}
