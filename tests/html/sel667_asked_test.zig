//! What is at a point, and where a moved box is, is read from one layout (GitHub #1646). The layout asks the document for what moves a box, for its round
//! corners and for its clip path while it looks, and a style is read for the answer. The first style of a page that asks how large a size container is, or
//! one in such a container while the layout is no longer current, had the page laid out then: the boxes and the painting order that the look was in the middle
//! of were freed under it, and a click ended the browser or met whatever stood in that memory.
//!
//! What asks first here is a Debug build's own check of the styles that a variable of the root element changed: it matches every rule again, while the layout
//! brings them up to date, and `.nobody > :last-child` is in a query of a container that no style of the page has asked for. (In a build without that check a page
//! gets there with an SVG animation that is taken out: its values are made anew in the middle of the layout's reads, and the layout is an old one then.)
const std = @import("std");
const testing = std.testing;
const html = @import("html");
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

/// The element in the container is `kind`; then `read` is asked. `layouts`: how many there are for it.
fn expectAnswer(kind: []const u8, read: []const u8, answer: []const u8, layouts: ?u64) !void {
    const page = try helpers.Page.open();
    defer page.close();
    errdefer std.debug.print("{s}: {s}\n", .{ kind, read });
    try page.run(
        \\document.body.innerHTML = '<style>body { margin: 0 } #around { width: 300px; height: 200px } #box { width: 100px; height: 50px }'
        \\  + '@container (width > 100px) { .nobody > :last-child { color: red } }</style><div id=around><div id=box><b id=text>text</b></div></div><p>after</p>';
        \\globalThis.at = (x, y) => document.elementsFromPoint(x, y).map((e) => e.id || e.localName).join(' ');
        \\// `box` alone, so that no element here is a container before the first layout.
        \\globalThis.kind = (style) => { document.getElementById('box').style.cssText = style; at(20, 40); };
    );
    const setting = try std.fmt.allocPrint(testing.allocator, "kind('{s}'); around.style.containerType = 'size'; around.getBoundingClientRect(); document.documentElement.style.setProperty('--any', '1');", .{kind});
    defer testing.allocator.free(setting);
    try page.run(setting);
    const realm = page.browser.getRealm() orelse return error.NoRealm;
    const its_platform = html.platform_state.of(realm) orelse return error.NoPlatform;
    const passes = platform.adapter.layoutPasses(its_platform);
    const got = try page.evaluate(read);
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(answer, got);
    if (layouts) |count| try testing.expectEqual(passes + count, platform.adapter.layoutPasses(its_platform));
    // The container's size is known from the next layout on.
    const size = try page.evaluate("text.style.width = '50cqw'; text.style.display = 'block'; `${text.offsetWidth} ${at(20, 40)}`");
    defer testing.allocator.free(size);
    try testing.expectEqualStrings("150 box around body html", size);
}

/// (What is found at the point is asked for its style after that, whether it is inert, and has the page laid out then.)
fn expectAtPoint(kind: []const u8) !void {
    try expectAnswer(kind, "at(20, 40)", "box around body html", null);
}

fn transformAtPoint() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    try expectAtPoint("transform: translateX(5px)");
}

test "a point is looked for in one layout, though the style that says what moves a box wants another" {
    try helpers.onFreshThread(transformAtPoint);
}

fn cornersAtPoint() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    try expectAtPoint("border-radius: 10px");
}

test "a point is looked for in one layout, though the style that says how round a box is wants another" {
    try helpers.onFreshThread(cornersAtPoint);
}

fn clipPathAtPoint() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    try expectAtPoint("clip-path: inset(2px)");
}

test "a point is looked for in one layout, though the style that says how a box is clipped wants another" {
    try helpers.onFreshThread(clipPathAtPoint);
}

fn movedBox() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const moved = "transform: translateX(5px)";
    try expectAnswer(moved, "`${text.getBoundingClientRect().x}`", "5", 1);
    try expectAnswer(moved, "`${text.getClientRects()[0].x}`", "5", 1);
    try expectAnswer(moved, "`${around.scrollWidth}`", "300", 1);
}

test "a moved box is read from one layout, though the style that says what moves it wants another" {
    try helpers.onFreshThread(movedBox);
}
