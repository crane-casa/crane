//! A picture has what reaches into it, and not the rest of a long page (GitHub #2605).
const std = @import("std");
const testing = std.testing;
const html = @import("html");
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

const area: platform.Rect = .{ .width = 400, .height = 200 };

/// How many entries the list of the page's window has.
fn lengthOf(page: helpers.Page) !usize {
    var picture = try html.page_picture.of(page.browser.current_context.?.document_instance.?, area, testing.allocator) orelse return error.NoPicture;
    defer picture.deinit();
    var out: usize = 0;
    inline for (@typeInfo(platform.display_list.Tables).@"struct".field_names) |name| out += @field(picture.list.list.tables, name).len;
    return out;
}

fn expectColor(page: helpers.Page, x: u32, y: u32, want: []const u8) !void {
    var picture = try html.page_picture.of(page.browser.current_context.?.document_instance.?, area, testing.allocator) orelse return error.NoPicture;
    defer picture.deinit();
    const pixels = try html.page_picture.pixels(&picture, area, 1, .white, testing.allocator);
    defer testing.allocator.free(pixels);
    var said: [6]u8 = undefined;
    const at = pixels[(y * 400 + x) * 4 ..][0..3];
    try testing.expectEqualStrings(want, try std.fmt.bufPrint(&said, "{x:0>2}{x:0>2}{x:0>2}", .{ at[0], at[1], at[2] }));
}

fn lengths() !void {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run("document.head.innerHTML = '<style>body { margin: 0 } p { border: 1px solid; margin: 4px; box-shadow: 1px 1px 2px gray } .far { transform: rotate(1deg) }</style>'; globalThis.fill = (count) => { document.body.innerHTML = '<p>one <b>two</b></p><ul><li>three</li></ul>'.repeat(count); }; fill(100);");
    try page.settle();
    const short = try lengthOf(page);
    try page.run("fill(2000);");
    try page.settle();
    const long = try lengthOf(page);
    errdefer std.debug.print("{d} entries for 100 paragraphs, {d} for 2,000\n", .{ short, long });
    try testing.expectEqual(short, long);
    try testing.expect(short > 20);
    // And from its middle, where there is as much above as below.
    try page.run("scrollTo(0, 50000);");
    try testing.expect(try lengthOf(page) <= 2 * short);
}

test "the picture of a window costs what the window shows, however long the page is (GitHub #2605)" {
    try helpers.onFreshThread(lengths);
}

/// What stands far away, and is seen in the window all the same.
fn reaches() !void {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    const box = "position: absolute; top: 0; left: -9000px; width: 50px; height: 50px; ";
    for ([_][]const u8{
        "<i style=\"" ++ box ++ "box-shadow: 9000px 0 #ff0000\"></i>",
        "<i style=\"" ++ box ++ "background: #ff0000; transform: translateX(9000px)\"></i>",
        "<div style=\"transform: translateX(9000px)\"><i style=\"" ++ box ++ "background: #ff0000\"></i></div>",
        "<div style=\"filter: drop-shadow(9000px 0 #ff0000)\"><div><i style=\"" ++ box ++ "background: #0000ff\"></i></div></div>",
        "<div style=\"filter: drop-shadow(4000px 0 #ff0000)\"><div style=\"filter: drop-shadow(5000px 0 #ff0000)\"><i style=\"" ++ box ++ "background: #0000ff\"></i></div></div>",
        "<i style=\"" ++ box ++ "outline: 9000px solid #ff0000\"></i>",
        "<b style=\"" ++ box ++ "font: 50px/50px Ahem; color: #0000ff; text-shadow: 9000px 0 #ff0000\">X</b>",
        "<svg style=\"" ++ box ++ "overflow: visible\"><rect x=\"9000\" width=\"50\" height=\"50\" fill=\"#ff0000\"/></svg>",
        "<div style=\"position: absolute; top: 0; left: -9000px; width: 9050px; height: 50px; background: #ff0000\"></div>",
        "<div style=\"position: absolute; top: 0; left: -9000px; width: 10px; height: 10px\"><i style=\"position: absolute; left: 9000px; width: 50px; height: 50px; background: #ff0000\"></i></div>",
    }) |source| {
        var script: std.ArrayList(u8) = .empty;
        defer script.deinit(testing.allocator);
        try script.print(testing.allocator, "document.body.innerHTML = '{s}';", .{source});
        try page.run(script.items);
        try page.settle();
        errdefer std.debug.print("{s}\n", .{source});
        try expectColor(page, 25, 25, "ff0000");
    }
}

test "what stands far from the window and is seen in it is in the picture (GitHub #2605)" {
    try helpers.onFreshThread(reaches);
}
