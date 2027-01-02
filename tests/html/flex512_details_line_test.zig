//! What a details element without a summary shows in its place, "Details" behind a triangle, is a pseudo-element whose style can ask how large a container is, the element itself among them. Where the layout
//! asks for it before that is known it is told once it is: it is made then, and is in the picture (GitHub #2651).
const std = @import("std");
const testing = std.testing;
const html = @import("html");
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

const area: platform.Rect = .{ .width = 400, .height = 100 };

fn pixelsOf(page: helpers.Page) ![]const u8 {
    var picture = try html.page_picture.of(page.browser.current_context.?.document_instance.?, area, testing.allocator) orelse return error.NoPicture;
    defer picture.deinit();
    return html.page_picture.pixels(&picture, area, 1, .white, testing.allocator);
}

/// (Each class or size makes the layout of a part have boxes that were not there, or are made again, in a container whose size it has or has not said yet.)
const pages = [_][]const u8{
    "const s = e('section'), d = e('details'); s.append(d); body.append(s);",
    "const d = e('details'); d.className = 'own'; body.append(d);",
    "const d = e('details'); body.append(d); body.clientHeight; d.className = 'own';",
    "const s = e('div'), d = e('details'); s.append(d); body.append(s); body.clientHeight; s.className = 'own';",
    "const s = e('div'), d = e('details'); d.className = 'own'; s.append(d); body.append(s); body.clientHeight; s.className = 'own';",
    "const o = e('section'), s = e('div'), d = e('details'); d.className = 'own'; o.append(s); s.append(d); body.append(o); body.clientHeight; s.className = 'own'; o.style.width = '300px';",
    "const d = e('details'); d.className = 'own'; body.append(d); body.clientHeight; d.style.display = 'none'; body.clientHeight; d.style.display = '';",
    "const d = e('details'); d.className = 'own'; d.innerHTML = '<summary>one</summary>'; body.append(d); body.clientHeight; d.firstChild.remove();",
    "const d = e('select'); d.innerHTML = '<option>one</option>'; d.style.appearance = 'base-select'; d.className = 'own'; body.append(d);",
    "const s = e('div'), d = e('select'); d.innerHTML = '<option>one</option>'; d.style.appearance = 'base-select'; d.className = 'own'; s.append(d); body.append(s); body.clientHeight; s.className = 'own';",
};

/// The picture once `made` has run, in a page with a rule for no element of it that asks for the size of a container, or without.
fn pictureOf(made: []const u8, asks: bool) ![]const u8 {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run("globalThis.e = (name) => document.createElement(name); globalThis.body = document.body; document.head.innerHTML = '<style>section, .own { container-type: inline-size } @container (min-width: 50px) { nav > ::after { content: \"x\" } }</style>'; body.innerHTML = '<section><details></details></section>';");
    if (!asks) try page.run("document.styleSheets[0].deleteRule(1);");
    try page.run("body.clientHeight;");
    try page.run(made);
    return pixelsOf(page);
}

fn lines() !void {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    var wrong: usize = 0;
    for (pages) |made| {
        const own = try pictureOf(made, true);
        defer testing.allocator.free(own);
        const want = try pictureOf(made, false);
        defer testing.allocator.free(want);
        if (std.mem.eql(u8, want, own)) continue;
        std.debug.print("another picture than without the rule: {s}\n", .{made});
        wrong += 1;
    }
    try testing.expectEqual(0, wrong);
}

test "a details element without a summary shows its line where the line's style asked for the size of a container" {
    try helpers.onFreshThread(lines);
}
