//! A picture of a page is made of its own boxes (html.page_picture; GitHub #717): each row is a page and the colours of some of its pixels, which no browser has otherwise. How each thing looks in
//! detail has tests of its own (src/picture); here it is that it is there, where it is, and in which order.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const html = @import("html");
const interfaces = @import("interfaces");
const runtime = @import("runtime");
const helpers = @import("edges_node_holders_helpers.zig");

const width = 200;
const height = 150;
const Pixel = struct { u32, u32, u24 };

fn documentOf(page: helpers.Page) !*runtime.Instance {
    const window = page.browser.traversableWindow(page.browser.hostTraversableId() orelse return error.NoPage) orelse return error.NoPage;
    return interfaces.Window.get_document(window);
}

const pages = [_]struct { []const u8, []const Pixel }{
    // The page is white, and has the body's background where the root has none.
    .{ "", &.{ .{ 0, 0, 0xFFFFFF }, .{ 199, 149, 0xFFFFFF } } },
    .{ "<style>body { background: #336699; margin: 50px }</style>", &.{ .{ 0, 0, 0x336699 }, .{ 199, 149, 0x336699 } } },
    .{ "<style>html { background: #ff0000 } body { background: #00ff00; margin: 0; height: 20px }</style>", &.{ .{ 5, 5, 0x00FF00 }, .{ 5, 100, 0xFF0000 } } },
    // A box, its border, and one in it that is cut off.
    .{ "<div style='position: absolute; left: 10px; top: 10px; width: 40px; height: 30px; border: 5px solid #000080; background: #ffff00; overflow: hidden'><div style='width: 100px; height: 10px; background: #ff0000'></div></div>", &.{ .{ 12, 12, 0x000080 }, .{ 20, 20, 0xFF0000 }, .{ 54, 20, 0xFF0000 }, .{ 57, 20, 0x000080 }, .{ 65, 20, 0xFFFFFF }, .{ 20, 40, 0xFFFF00 } } },
    // Which is on top.
    .{ "<div style='position: absolute; z-index: 2; width: 50px; height: 50px; background: #ff0000'></div><div style='position: absolute; z-index: 1; width: 100px; height: 100px; background: #0000ff'></div>", &.{ .{ 10, 10, 0xFF0000 }, .{ 80, 80, 0x0000FF } } },
    // Moved, turned, and seen through.
    .{ "<div style='position: absolute; width: 40px; height: 20px; background: #00ff00; transform: translate(100px, 50px)'></div>", &.{ .{ 10, 10, 0xFFFFFF }, .{ 110, 60, 0x00FF00 } } },
    .{ "<div style='position: absolute; left: 50px; top: 50px; width: 60px; height: 20px; background: #00ff00; transform: rotate(90deg)'></div>", &.{ .{ 55, 60, 0xFFFFFF }, .{ 80, 35, 0x00FF00 } } },
    .{ "<div style='opacity: 0.5'><div style='position: absolute; width: 60px; height: 60px; background: #000'></div><div style='position: absolute; width: 60px; height: 60px; background: #ff0000'></div></div>", &.{.{ 10, 10, 0xFF8080 }} },
    .{ "<div style='width: 60px; height: 60px; clip-path: inset(10px); background: #ff0000'></div>", &.{ .{ 5, 5, 0xFFFFFF }, .{ 30, 30, 0xFF0000 } } },
    .{ "<div style='width: 60px; height: 60px; background: #ff0000; -webkit-mask: linear-gradient(90deg, #000 50%, transparent 0)'></div>", &.{ .{ 29, 30, 0xFF0000 }, .{ 31, 30, 0xFFFFFF } } },
    // What is hidden, and what in it is not.
    .{ "<div style='visibility: hidden; width: 60px; height: 60px; background: #ff0000'><div style='visibility: visible; width: 20px; height: 20px; background: #0000ff'></div></div>", &.{ .{ 10, 10, 0x0000FF }, .{ 40, 40, 0xFFFFFF } } },
    // Borders that two cells share are drawn once.
    .{ "<table style='border-collapse: collapse; border: 6px solid #ff0000'><tr><td style='width: 40px; height: 30px; padding: 0; border: 2px solid #0000ff'><td style='width: 40px; padding: 0; border: 2px solid #0000ff'></table>", &.{ .{ 1, 20, 0xFF0000 }, .{ 5, 20, 0xFF0000 }, .{ 20, 20, 0xFFFFFF } } },
    // Two masks, and what of both stays.
    .{ "<div style='width: 60px; height: 60px; background: #ff0000; mask: linear-gradient(90deg, #000 50%, transparent 0) intersect, linear-gradient(#000 50%, transparent 0)'></div>", &.{ .{ 10, 10, 0xFF0000 }, .{ 40, 10, 0xFFFFFF }, .{ 10, 40, 0xFFFFFF } } },
    .{ "<div style='width: 60px; height: 60px; background: #ff0000; mask: linear-gradient(90deg, #000 50%, transparent 0) exclude, linear-gradient(#000 50%, transparent 0)'></div>", &.{ .{ 10, 10, 0xFFFFFF }, .{ 40, 10, 0xFF0000 }, .{ 10, 40, 0xFF0000 }, .{ 40, 40, 0xFFFFFF } } },
    .{ "<div style='width: 60px; height: 60px; background: #ff0000; mask: linear-gradient(90deg, #000 50%, transparent 0) subtract, linear-gradient(#000 50%, transparent 0)'></div>", &.{ .{ 10, 10, 0xFFFFFF }, .{ 40, 10, 0xFFFFFF }, .{ 10, 40, 0xFF0000 } } },
    // The letters of a pseudo-element have its colour.
    .{ "<style>p { margin: 0; color: #ff0000; font: 40px/40px monospace } p::before { content: '████'; color: #0000ff }</style><p></p>", &.{ .{ 20, 20, 0x0000FF }, .{ 60, 20, 0x0000FF } } },
    // What is behind a box is blurred, and never what is in it; an outline is over what is beside its box, and under a layer above.
    .{ "<div style='width: 40px; height: 40px; background: #ff0000; backdrop-filter: blur(10px)'><div style='width: 20px; height: 40px; background: #0000ff'></div></div>", &.{ .{ 1, 1, 0x0000FF }, .{ 19, 20, 0x0000FF }, .{ 20, 20, 0xFF0000 }, .{ 39, 39, 0xFF0000 } } },
    .{ "<div style='width: 40px; height: 40px; outline: 5px solid #ff0000'></div><div style='width: 100px; height: 40px; background: #00ff00'></div><div style='position: absolute; left: 20px; top: 20px; width: 40px; height: 40px; background: #0000ff'></div>", &.{ .{ 42, 10, 0xFF0000 }, .{ 10, 42, 0xFF0000 }, .{ 42, 30, 0x0000FF }, .{ 30, 42, 0x0000FF } } },
    .{ "<div style='position: absolute; z-index: -1; left: 0; top: 0; width: 100px; height: 100px; background: #0000ff'></div><div style='opacity: 0.5'><div style='width: 40px; height: 40px; outline: 5px solid #ff0000'></div></div>", &.{ .{ 42, 10, 0x800080 }, .{ 60, 10, 0x0000FF } } },
    // Pictures: a video's poster, whole in its box; an image button's; one in a drawing, as `preserveAspectRatio` has it; and the sign for one that is not there, with a text and without.
    .{ "<video poster='data:image/bmp;base64,Qk1OAAAAAAAAADYAAAAoAAAABAAAAAIAAAABABgAAAAAABgAAAATCwAAEwsAAAAAAAAAAAAAAIAAAIAAAIAAAIAAAIAAAIAAAIAAAIAA' style='display: block; width: 80px; height: 80px; background: #ffff00'></video>", &.{ .{ 40, 10, 0xFFFF00 }, .{ 40, 40, 0x008000 }, .{ 40, 70, 0xFFFF00 } } },
    .{ "<input type=image src='data:image/bmp;base64,Qk1OAAAAAAAAADYAAAAoAAAABAAAAAIAAAABABgAAAAAABgAAAATCwAAEwsAAAAAAAAAAAAAAIAAAIAAAIAAAIAAAIAAAIAAAIAAAIAA' style='display: block; width: 80px; height: 80px'>", &.{ .{ 5, 5, 0x008000 }, .{ 75, 75, 0x008000 } } },
    .{ "<svg style='display: block' width=100 height=100 viewBox='0 0 10 10'><image x=1 y=1 width=8 height=8 href='data:image/bmp;base64,Qk1OAAAAAAAAADYAAAAoAAAABAAAAAIAAAABABgAAAAAABgAAAATCwAAEwsAAAAAAAAAAAAAAIAAAIAAAIAAAIAAAIAAAIAAAIAAAIAA' /></svg>", &.{ .{ 50, 15, 0xFFFFFF }, .{ 15, 50, 0x008000 }, .{ 85, 50, 0x008000 }, .{ 50, 85, 0xFFFFFF } } },
    .{ "<svg style='display: block' width=100 height=100 viewBox='0 0 10 10'><image x=1 y=1 width=8 height=8 preserveAspectRatio='xMinYMin slice' href='data:image/bmp;base64,Qk1OAAAAAAAAADYAAAAoAAAABAAAAAIAAAABABgAAAAAABgAAAATCwAAEwsAAAAAAAAAAAAAAIAAAIAAAIAAAIAAAIAAAIAAAIAAAIAA' /></svg>", &.{ .{ 5, 50, 0xFFFFFF }, .{ 15, 15, 0x008000 }, .{ 85, 85, 0x008000 }, .{ 95, 50, 0xFFFFFF } } },
    .{ "<div style='font: 16px/20px sans-serif'><img alt='a' src='data:,'></div>", &.{ .{ 1, 6, 0x8A8F98 }, .{ 30, 6, 0xFFFFFF } } },
    .{ "<img style='display: block; width: 60px; height: 40px' src='data:,'>", &.{ .{ 0, 20, 0xC4C7CC }, .{ 59, 20, 0xC4C7CC }, .{ 5, 10, 0x8A8F98 }, .{ 40, 20, 0xFFFFFF } } },
    // A drawing, a control, the symbol of a list item.
    .{ "<svg style='display: block' width=60 height=60 viewBox='0 0 6 6'><g transform='translate(1 1)'><rect width=2 height=2 fill='#008000' /></g></svg>", &.{ .{ 5, 5, 0xFFFFFF }, .{ 15, 15, 0x008000 }, .{ 35, 15, 0xFFFFFF } } },
    .{ "<input type=checkbox checked style='display: block; margin: 0; width: 40px; height: 40px'>", &.{ .{ 5, 35, 0x0075FF }, .{ 50, 20, 0xFFFFFF } } },
    // The letters that a pseudo-element has are its own.
    .{ "<style>p { margin: 0; color: #ff0000; font: 40px/50px sans-serif } p::before { content: '\u{2588}'; color: #008000 } p::after { content: '\u{2588}' }</style><p></p>", &.{ .{ 12, 25, 0x008000 }, .{ 42, 25, 0xFF0000 } } },
    .{ "<ul style='margin: 0; padding-left: 40px; font: 40px/50px sans-serif'><li>&nbsp;</ul>", &.{ .{ 8, 25, 0xFFFFFF }, .{ 18, 27, 0x000000 }, .{ 35, 25, 0xFFFFFF } } },
    // A picture that a mask names by one of its elements has that as its target.
    .{ "<div style='width: 60px; height: 60px; background: #ff0000; mask-image: url(\"data:image/svg+xml,<svg xmlns=%22http://www.w3.org/2000/svg%22 viewBox=%220 0 6 6%22><style>rect { display: none } rect:target { display: inline }</style><rect id=%22a%22 width=%223%22 height=%226%22/></svg>#a\")'></div>", &.{ .{ 10, 30, 0xFF0000 }, .{ 45, 30, 0xFFFFFF } } },
    // What a closed details shows all the same, as its ::details-content says so.
    .{ "<style>summary { display: block; height: 20px } details::details-content { content-visibility: visible; background: #00ff00 }</style><details><summary></summary><div style='height: 30px'></div></details>", &.{ .{ 10, 10, 0xFFFFFF }, .{ 10, 35, 0x00FF00 }, .{ 10, 55, 0xFFFFFF } } },
    // An animation that waits makes a layer of its element, which is over what is positioned before it.
    .{ "<style>@keyframes k { from, to { transform: none } }</style><div style='position: absolute; width: 60px; height: 20px; background: #ff0000'></div><div style='width: 30px; height: 20px; background: #0000ff; animation: k 100s 100s'></div>", &.{ .{ 10, 10, 0x0000FF }, .{ 45, 10, 0xFF0000 } } },
    // A header of a table is there again in the next column.
    .{ "<div style='columns: 2; column-gap: 0; column-fill: auto; width: 100px; height: 60px'><table style='border-spacing: 0; width: 50px'><thead><tr><td style='padding: 0; height: 10px; background: #ff0000'></thead><tr><td style='padding: 0; height: 50px; background: #0000ff'><tr><td style='padding: 0; height: 40px; background: #00ff00'></table></div>", &.{ .{ 10, 5, 0xFF0000 }, .{ 10, 30, 0x0000FF }, .{ 60, 5, 0xFF0000 }, .{ 60, 30, 0x00FF00 } } },
};

fn everyPage() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    var wrong: usize = 0;
    for (pages) |row| {
        const markup, const pixels = row;
        const write = try std.fmt.allocPrint(testing.allocator, "document.documentElement.innerHTML = `<head></head><body style=\"margin: 0\">{s}</body>`", .{markup});
        defer testing.allocator.free(write);
        try page.run(write);
        try page.settle();
        const area: platform.Rect = .{ .width = width, .height = height };
        var picture = (try html.page_picture.of(try documentOf(page), area, testing.allocator)) orelse return error.NoPicture;
        defer picture.deinit();
        const seen = try html.page_picture.pixels(&picture, area, 1, .white, testing.allocator);
        defer testing.allocator.free(seen);
        for (pixels) |pixel| {
            const x, const y, const color = pixel;
            const at = seen[(y * width + x) * 4 ..][0..4];
            const found = @as(u24, at[0]) << 16 | @as(u24, at[1]) << 8 | at[2];
            if (found == color and at[3] == 255) continue;
            wrong += 1;
            std.debug.print("{s}\n  {d}, {d}: {x:0>6}, and not {x:0>6}\n", .{ markup, x, y, found, color });
        }
    }
    try testing.expectEqual(0, wrong);
}

test "a page's picture has what is seen of each box, where it is and in its order" {
    try helpers.onFreshThread(everyPage);
}

fn letters() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run("document.body.innerHTML = '<p style=\"margin: 0; font: 40px/50px sans-serif\">ii</p>'");
    try page.settle();
    const area: platform.Rect = .{ .width = width, .height = height };
    var picture = (try html.page_picture.of(try documentOf(page), area, testing.allocator)) orelse return error.NoPicture;
    defer picture.deinit();
    // The letters are there as letters, with their text, and not as shapes: what a PDF needs.
    const list = &picture.list.list;
    try testing.expectEqual(1, list.tables.glyphs.len);
    try testing.expectEqualStrings("ii", list.textOf(list.tables.glyphs[0].text));
    const seen = try html.page_picture.pixels(&picture, area, 1, .white, testing.allocator);
    defer testing.allocator.free(seen);
    // Two stems with nothing between them.
    var changes: usize = 0;
    for (1..width) |x| {
        const row = 35 * width;
        if ((seen[(row + x) * 4] < 128) != (seen[(row + x - 1) * 4] < 128)) changes += 1;
    }
    try testing.expectEqual(4, changes);
}

test "a page's picture has its text as letters of a font" {
    try helpers.onFreshThread(letters);
}

fn broughtFonts() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    if (comptime platform.capabilities.font_decoding == .unsupported) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    const allocator = testing.allocator;
    const bytes = try std.Io.Dir.cwd().readFileAlloc(testing.io, "tests/platform/fixtures/fonts/inter-headline.ttf", allocator, .limited(1 << 20));
    defer allocator.free(bytes);
    const encoder = std.base64.standard.Encoder;
    const text = try allocator.alloc(u8, encoder.calcSize(bytes.len));
    defer allocator.free(text);
    const area: platform.Rect = .{ .width = width, .height = height };
    var seen: [3][]u8 = @splat(&.{});
    defer for (seen) |one| allocator.free(one);
    // With no font, with one that is none, and with its own.
    for (&seen, [_][]const u8{ "", "AAAA", encoder.encode(text, bytes) }) |*out, font| {
        const write = try std.fmt.allocPrint(allocator,
            \\document.documentElement.innerHTML = '<head></head><body style="margin: 0"></body>'; globalThis.drawing = new Image; document.body.append(drawing);
            \\drawing.src = 'data:image/svg+xml,' + encodeURIComponent(`<svg xmlns="http://www.w3.org/2000/svg" width="200" height="100"><style>@font-face {{ font-family: own; src: url(nowhere.woff), url(data:font/ttf;base64,{s}) }}</style><text y="60" font-size="40" font-family="own, monospace">three</text></svg>`);
        , .{font});
        defer allocator.free(write);
        try page.run(write);
        try page.settle();
        var picture = (try html.page_picture.of(try documentOf(page), area, allocator)) orelse return error.NoPicture;
        defer picture.deinit();
        out.* = try html.page_picture.pixels(&picture, area, 1, .white, allocator);
    }
    // (There is a text at all.)
    try testing.expect(!std.mem.allEqual(u8, seen[0], 0xFF));
    try testing.expectEqualSlices(u8, seen[0], seen[1]);
    try testing.expect(!std.mem.eql(u8, seen[0], seen[2]));
}

test "a drawing that is a file has the letters of the font that it brings with it, and asks for no other" {
    try helpers.onFreshThread(broughtFonts);
}
