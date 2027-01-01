//! A picture as the shape of a float (CSS Shapes 1 4; GitHub #1398, #2513): the lines beside it go around its first frame, however long it is on the page, and around
//! the pixels that the picture has, not around what makes a larger one of them smooth.
const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

/// Two pixels side by side, black and nothing; 20 ms later, and from then on, both are black.
const two_frames = "data:image/gif;base64,R0lGODlhAgABAIAAAAAAAP///yH5BAkCAAEALAAAAAACAAEAAAICRAoAIfkECXAXAQAsAAAAAAIAAQAAAgIECgA7";

const open_page =
    \\document.body.style.margin = 0;
    \\globalThis.show = (size, threshold) => { document.body.innerHTML = `<div style="width: 400px; line-height: 0"><div id=f style="float: left; width: ${size}px; height: ${size}px;
    \\  shape-outside: url(
++ two_frames ++
    \\); shape-image-threshold: ${threshold}"></div><span id=x style="display: inline-block; width: 5px; height: 5px"></span></div>`; };
    \\globalThis.at = () => String(x.getBoundingClientRect().left);
;

fn expect(page: helpers.Page, source: []const u8, wanted: []const u8) !void {
    errdefer std.debug.print("{s}\n", .{source});
    const said = try page.evaluate(source);
    defer testing.allocator.free(said);
    try testing.expectEqualStrings(wanted, said);
}

fn anAnimatedOne() !void {
    // (Where nobody lays a page out nothing has a place.)
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(open_page);
    try page.run("show(40, 0.5)");
    try page.settle();
    // It has been here for a second.
    const document = page.browser.current_context.?.document_instance orelse return error.NoDocument;
    const resources = (dom.style.engine.engineOf(document) orelse return error.NoStyleEngine).resourceState() orelse return error.NoPicture;
    var pictures = resources.cache.entries.valueIterator();
    var count: usize = 0;
    while (pictures.next()) |entry| if (entry.*.encoded) |encoded| {
        encoded.came_ns -= 1000 * std.time.ns_per_ms;
        count += 1;
    };
    try testing.expectEqual(1, count);
    // (Another shape is asked for anew.)
    try expect(page, "f.style.shapeImageThreshold = 0.6; at()", "20");
}

test "lines go around the first frame of an animated picture, whichever one is seen as they are laid out (GitHub #2513)" {
    try helpers.onFreshThread(anAnimatedOne);
}

fn aLargerOne() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(open_page);
    // As Chrome 159 and Firefox 162 have it for an `img` whose shape is its own picture. Safari 27.3 makes the picture smooth first, and some of the next pixel counts.
    for ([_][2][]const u8{ .{ "show(40, 0)", "20" }, .{ "show(40, 0.5)", "20" }, .{ "show(200, 0)", "100" }, .{ "show(205, 0)", "103" }, .{ "show(2, 0)", "1" } }) |row| {
        try page.run(row[0]);
        try page.settle();
        errdefer std.debug.print("{s}\n", .{row[0]});
        try expect(page, "at()", row[1]);
    }
}

test "lines go around the pixels of a picture that is shown larger than it is (GitHub #1398)" {
    try helpers.onFreshThread(aLargerOne);
}
