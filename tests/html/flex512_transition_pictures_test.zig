//! What is seen of a page while a view transition runs: the old picture of each captured element, as it was, and the new one, as it is, in the boxes of the transition, and nothing of it in its own place
//! (CSS View Transitions 1 3.2.5, 4, 7.7; GitHub #2506).
const std = @import("std");
const testing = std.testing;
const html = @import("html");
const platform = @import("platform");
const give_up = @import("give_up");
const helpers = @import("edges_node_holders_helpers.zig");

const begin =
    \\document.head.innerHTML = '<style>body { margin: 0 } :root { view-transition-name: none } ::view-transition-group(*) { animation-duration: 10s; animation-delay: -5s; animation-play-state: paused; animation-timing-function: linear }</style><style id=more></style>';
    \\const root = document.documentElement; globalThis.show = (style, body) => { more.textContent = style; document.body.innerHTML = body; };
    \\globalThis.go = (update) => { globalThis.one = document.startViewTransition(update); };
;

/// The colors of the page at `points`, as `rrggbb`, with a space between them.
fn colors(page: helpers.Page, points: []const [2]u32) ![]u8 {
    const document = page.browser.current_context.?.document_instance.?;
    const area: platform.Rect = .{ .width = 400, .height = 200 };
    var picture = try html.page_picture.of(document, area, testing.allocator) orelse return error.NoPicture;
    defer picture.deinit();
    const pixels = try html.page_picture.pixels(&picture, area, 1, .white, testing.allocator);
    defer testing.allocator.free(pixels);
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(testing.allocator);
    for (points, 0..) |point, i| {
        const at = pixels[(point[1] * 400 + point[0]) * 4 ..][0..3];
        try out.print(testing.allocator, "{s}{x:0>2}{x:0>2}{x:0>2}", .{ if (i == 0) "" else " ", at[0], at[1], at[2] });
    }
    return out.toOwnedSlice(testing.allocator);
}

fn expectColors(page: helpers.Page, points: []const [2]u32, want: []const u8) !void {
    const got = try colors(page, points);
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(want, got);
}

fn paints() !void {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(begin);
    // From red at the left to green at the right, over a blue page: half of each, in the middle, and nothing where it was or where it is.
    try page.run("show('body { background: #0000ff } #a { view-transition-name: a; position: absolute; top: 20px; left: 0; width: 100px; height: 100px; background: #ff0000 } #a.b { left: 200px; background: #00ff00 }', '<div id=a></div>'); go(() => a.classList.add('b'));");
    try page.settle();
    try expectColors(page, &.{ .{ 150, 50 }, .{ 50, 50 }, .{ 250, 50 }, .{ 150, 10 } }, "808000 0000ff 0000ff 0000ff");
    // The new one is live, and the old one is what it was.
    try page.run("a.style.background = '#0000ff';");
    try expectColors(page, &.{.{ 150, 50 }}, "800080");
    try page.run("one.skipTransition();");
    try expectColors(page, &.{ .{ 150, 50 }, .{ 50, 50 }, .{ 250, 50 } }, "0000ff 0000ff 0000ff");
    try page.run("a.style.background = '';");
    try expectColors(page, &.{ .{ 150, 50 }, .{ 50, 50 }, .{ 250, 50 } }, "0000ff 0000ff 00ff00");
    // The whole page, whose canvas goes with it; and an element of the old one that is gone.
    try page.run("show(':root { view-transition-name: root } body { background: #ff0000 } .b { background: #0000ff }', '<p id=p style=\"margin: 0; width: 10px; height: 10px; background: #00ff00\"></p>'); go(() => { document.body.className = 'b'; p.remove(); });");
    try page.settle();
    try expectColors(page, &.{ .{ 5, 5 }, .{ 300, 150 } }, "008080 800080");
    try page.run("one.skipTransition(); document.body.className = '';");
    // Its own opacity is in its picture, and neither its own transform nor that of what it is in, which are the group's; and what reaches out of its box is seen.
    try page.run("show('#o { transform: translate(100px, 50px); opacity: .5; width: 50px; height: 50px } #a { view-transition-name: a; transform: scale(2); transform-origin: 0 0; width: 20px; height: 20px; background: #ff0000; opacity: .5; box-shadow: 30px 0 #0000ff }', '<div id=o><div id=a></div></div>'); go(() => {});");
    try page.settle();
    try expectColors(page, &.{ .{ 110, 60 }, .{ 138, 88 }, .{ 170, 60 }, .{ 145, 60 }, .{ 10, 10 } }, "ff7f7f ff7f7f 7f7fff ffffff ffffff");
    try page.run("one.skipTransition();");
    // One in another one is in its own picture alone.
    try page.run("show('#a { view-transition-name: a; width: 100px; height: 100px; background: #ff0000 } #i { view-transition-name: i; position: relative; left: 50px; width: 50px; height: 50px; background: #00ff00 } ::view-transition-group(i) { visibility: hidden }', '<div id=a><div id=i></div></div>'); go(() => {});");
    try page.settle();
    try expectColors(page, &.{ .{ 25, 25 }, .{ 75, 25 } }, "ff0000 ff0000");
    try page.run("one.skipTransition();");
}

test "a view transition shows the old and the new picture of each element, and nothing of it elsewhere (GitHub #2506)" {
    try helpers.onFreshThread(paints);
}

/// A picture of one pixel, `color` as its base64 has it: a PNG.
fn keeps() !void {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(begin);
    try page.run("show('div { position: absolute; top: 0; width: 50px; height: 50px } #c { view-transition-name: c; left: 0 } #i { view-transition-name: i; left: 100px } img, canvas { width: 50px; height: 50px; display: block } ::view-transition-new(*) { opacity: 0 !important; animation: none } ::view-transition-old(*) { animation: none }', '<div id=c><canvas id=canvas width=1 height=1></canvas></div><div id=i><img id=img src=\"data:image/svg+xml,<svg xmlns=%22http://www.w3.org/2000/svg%22 width=%221%22 height=%221%22><rect fill=%22lime%22 width=%221%22 height=%221%22/></svg>\"></div>');" ++
        "globalThis.fill = (color) => { const on = canvas.getContext('2d'); on.fillStyle = color; on.fillRect(0, 0, 1, 1); }; fill('red'); const from = document.createElement('canvas'); from.width = from.height = 1; const on = from.getContext('2d'); on.fillStyle = 'blue'; on.fillRect(0, 0, 1, 1); globalThis.png = from.toDataURL();");
    try page.settle();
    // A drawing, and a canvas that is painted over at once.
    try page.run("go(() => { fill('lime'); img.src = png; });");
    try page.settle();
    try expectColors(page, &.{ .{ 25, 25 }, .{ 125, 25 } }, "ff0000 00ff00");
    try page.run("one.skipTransition();");
    try expectColors(page, &.{ .{ 25, 25 }, .{ 125, 25 } }, "00ff00 0000ff");
    // A file, whose element is gone when it is drawn for the first time, and twice after that.
    try page.run("go(() => { i.remove(); });");
    try page.settle();
    try expectColors(page, &.{ .{ 25, 25 }, .{ 125, 25 } }, "00ff00 0000ff");
    try expectColors(page, &.{.{ 125, 25 }}, "0000ff");
    try page.run("one.skipTransition();");
    try expectColors(page, &.{.{ 125, 25 }}, "ffffff");
}

test "the old picture of a view transition holds the files and the canvases that it shows (GitHub #2506)" {
    try helpers.onFreshThread(keeps);
}

/// By which is painted over the other, and not by which comes first in the page.
fn orders() !void {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(begin);
    try page.run("show('div { position: absolute; width: 50px; height: 50px } #a { view-transition-name: a; z-index: 2; background: #ff0000 } #b { view-transition-name: b; background: #0000ff }', '<div id=a></div><div id=b></div>'); go(() => {});");
    try page.settle();
    try expectColors(page, &.{.{ 25, 25 }}, "ff0000");
    try page.run("one.skipTransition();");
}

test "the groups of a view transition lie over one another as their elements do (GitHub #2506)" {
    try helpers.onFreshThread(orders);
}

/// A page that looks as it does without a transition, while one shows nothing but what is there now, in its place.
fn looksTheSame() !void {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(begin);
    const points = comptime points: {
        var all: [40 * 20][2]u32 = undefined;
        for (&all, 0..) |*point, i| point.* = .{ (i % 40) * 5, (i / 40) * 5 };
        // (Where the edges of the boxes with a fraction are.)
        for (all[0..8], 0..) |*point, i| point.* = .{ 98 + i, 2 };
        break :points all;
    };
    const now = "body { font: 10px/10px Ahem, monospace } ::view-transition-new(*) { animation: none; opacity: 1 } ::view-transition-old(*) { animation: none; opacity: 0 } ";
    for ([_][2][]const u8{
        // Of a width and in a place that are no whole pixels.
        .{ "#a { view-transition-name: a; position: absolute; left: .4px; width: 100.125px; height: 50.875px; background: #ff0000; box-shadow: 2px 2px #0000ff }", "<div id=a></div>" },
        // On several lines, the first of which begins farther to the right, and with a block in it.
        .{ "p { margin: 0; width: 120px } #a { view-transition-name: a; background: #ff0000; border: 2px solid #0000ff }", "<p><b style=\"display: inline-block; width: 60px; height: 10px\"></b><span id=a><i style=\"display: inline-block; width: 50px; height: 10px\"></i> <i style=\"display: inline-block; width: 80px; height: 10px\"></i></span></p>" },
        .{ "div { width: 120px } #a { view-transition-name: a; background: #ff0000; border: 2px solid #0000ff } #a div { width: 30px; height: 20px; background: #00ff00 }", "<div><b style=\"display: inline-block; width: 60px; height: 10px\"></b><span id=a><i style=\"display: inline-block; width: 30px; height: 10px\"></i><div></div></span></div>" },
        // A table with a caption.
        .{ "#a { view-transition-name: a; background: #ff0000 } caption { background: #0000ff; height: 30px } td { width: 60px; height: 30px }", "<table id=a><caption></caption><tr><td></td></tr></table>" },
    }) |case| {
        var script: std.ArrayList(u8) = .empty;
        defer script.deinit(testing.allocator);
        try script.print(testing.allocator, "show('{s}{s}', '{s}');", .{ now, case[0], case[1] });
        try page.run(script.items);
        try page.settle();
        const before = try colors(page, &points);
        defer testing.allocator.free(before);
        try testing.expect(std.mem.indexOf(u8, before, "ff0000") != null);
        try page.run("go(() => {});");
        try page.settle();
        try page.run("if (getComputedStyle(root, '::view-transition-new(a)').opacity !== '1') throw new Error('no transition');");
        try expectColors(page, &points, before);
        try page.run("one.skipTransition();");
    }
}

test "a view transition that shows an element as it is shows it where it is, to the pixel (GitHub #2506)" {
    try helpers.onFreshThread(looksTheSame);
}

/// What `overflow` and paint containment of a picture's pseudo-element cut off, and the window of the page's own.
fn cutsOff() !void {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(begin);
    for ([_][]const u8{ "overflow: hidden", "contain: paint" }) |how| {
        var script: std.ArrayList(u8) = .empty;
        defer script.deinit(testing.allocator);
        try script.print(testing.allocator, "show('#a {{ view-transition-name: a; width: 50px; height: 50px; background: #ff0000; box-shadow: 30px 0 #0000ff }} ::view-transition-old(a) {{ animation: none; opacity: 0 }} ::view-transition-new(a) {{ animation: none; opacity: 1; {s} }}', '<div id=a></div>'); go(() => {{}});", .{how});
        try page.run(script.items);
        try page.settle();
        try expectColors(page, &.{ .{ 25, 25 }, .{ 65, 25 } }, "ff0000 ffffff");
        try page.run("one.skipTransition();");
        try expectColors(page, &.{ .{ 25, 25 }, .{ 65, 25 } }, "ff0000 0000ff");
    }
    // As far as the margin around its edge says; and so it is with a picture of the page.
    try page.run("show('#a { view-transition-name: a; width: 50px; height: 50px; background: #ff0000; box-shadow: 30px 0 #0000ff } ::view-transition-old(a) { animation: none; opacity: 0 } ::view-transition-new(a) { animation: none; opacity: 1; overflow: clip; overflow-clip-margin: 10px }', '<div id=a></div>'); go(() => {});");
    try page.settle();
    try expectColors(page, &.{ .{ 25, 25 }, .{ 55, 25 }, .{ 65, 25 } }, "ff0000 0000ff ffffff");
    try page.run("one.skipTransition();");
    try page.run("show('img { display: block; width: 50px; height: 50px; object-fit: none; object-position: 0 0; overflow-clip-margin: 10px }', '<img src=\"data:image/svg+xml,<svg xmlns=%22http://www.w3.org/2000/svg%22 width=%22100%22 height=%22100%22><rect fill=%22lime%22 width=%22100%22 height=%22100%22/></svg>\">');");
    try page.settle();
    try expectColors(page, &.{ .{ 25, 25 }, .{ 55, 25 }, .{ 65, 25 } }, "00ff00 00ff00 ffffff");
    // The page's own picture ends with the window, and has the canvas under it, which is white without a background: of the boxes around it nothing is seen through it.
    for ([_][]const u8{ "old", "new" }, [_][]const u8{ "new", "old" }) |shown, other| {
        var script: std.ArrayList(u8) = .empty;
        defer script.deinit(testing.allocator);
        try script.print(testing.allocator, "show(':root {{ view-transition-name: root }} #a {{ width: 50px; height: 3000px; background: #00ff00 }} ::view-transition {{ background: #ff0000 }} ::view-transition-group(root) {{ left: 20px; top: -100vh; margin-top: 100px }} ::view-transition-{s}(root) {{ animation: none; opacity: 1 }} ::view-transition-{s}(root) {{ animation: none; opacity: 0 }}', '<div id=a></div>'); go(() => {{}});", .{ shown, other });
        try page.run(script.items);
        try page.settle();
        try expectColors(page, &.{ .{ 10, 10 }, .{ 30, 10 }, .{ 200, 10 }, .{ 30, 150 }, .{ 200, 150 } }, "ff0000 00ff00 ffffff ff0000 ff0000");
        try page.run("one.skipTransition();");
    }
    // An element with a name is drawn as one picture, in the page too: what is far behind it in space is on it.
    try page.run("show('body { perspective: 1000px } #a { view-transition-name: a; transform-style: preserve-3d; width: 100px; height: 100px; background: #ff0000 } #i { width: 100px; height: 100px; background: #00ff00; transform: translateZ(-1px) }', '<div id=a><div id=i></div></div>');");
    try expectColors(page, &.{.{ 50, 50 }}, "00ff00");
}

test "the picture of a captured element is cut off where its style says so, and the page's at the window (GitHub #2506)" {
    try helpers.onFreshThread(cutsOff);
}

/// A group in another one is cut off with that, where its `::view-transition-group-children()` is (GitHub #2507).
fn nested() !void {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(begin);
    try page.run("show('#a { view-transition-name: a; view-transition-group: contain; width: 50px; height: 50px; border: 10px solid #ff0000; overflow: clip } #i { view-transition-name: i; width: 100px; height: 20px; background: #00ff00 } ::view-transition-group-children(a) { overflow: clip }', '<div id=a><div id=i></div></div>'); go(() => {});");
    try page.settle();
    try expectColors(page, &.{ .{ 5, 5 }, .{ 15, 15 }, .{ 65, 15 }, .{ 90, 15 }, .{ 15, 40 } }, "ff0000 00ff00 ff0000 ffffff ffffff");
    // And not without that.
    try page.run("more.textContent = more.textContent.replace('::view-transition-group-children(a) { overflow: clip }', '');");
    try expectColors(page, &.{ .{ 65, 15 }, .{ 90, 15 } }, "00ff00 00ff00");
    // What is seen through the outer one is seen through the inner one too.
    try page.run("more.textContent += '::view-transition-group(a) { opacity: .5 }';");
    try expectColors(page, &.{ .{ 90, 15 }, .{ 5, 5 } }, "80ff80 ff8080");
    try page.run("one.skipTransition();");
}

test "a group of a view transition that is in another one is cut off with it (GitHub #2507)" {
    try helpers.onFreshThread(nested);
}

/// Until the callback of the transition runs, which ends when the test says so. (Once the loop has nothing left to do, the limit of 4 s for a callback is over too.)
fn untilHeld(page: helpers.Page) !void {
    const waiting: give_up.Deadline = .default();
    while (waiting.on("the callback of the transition")) {
        const said = try page.evaluate("String(isHeld)");
        defer testing.allocator.free(said);
        if (std.mem.eql(u8, said, "true")) return page.run("isHeld = false;");
        try page.turn();
    }
    return error.NeverHeld;
}

/// From the capture of the old state to the new one a page looks as it did, though its script goes on with it, and so does a frame on a page that goes on itself (GitHub #2597).
fn stands() !void {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(begin);
    const wait = "globalThis.isHeld = false; globalThis.wait = (change, on = document) => on.startViewTransition(() => { change(); globalThis.isHeld = true; return new Promise((done) => { globalThis.goOn = done; }); });";
    try page.run(wait ++ "show('::view-transition-new(*) { animation: none; opacity: 1 } ::view-transition-old(*) { animation: none; opacity: 0 } div { width: 50px; height: 50px; background: #ff0000 }', '<div id=a></div><div id=long style=\"height: 1000px; width: 10px\"></div>');");
    // With no element captured, with one, and with the root alone.
    for ([_][]const u8{ "none", "none", "root" }, [_][]const u8{ "none", "a", "none" }) |root, own| {
        var script: std.ArrayList(u8) = .empty;
        defer script.deinit(testing.allocator);
        try script.print(testing.allocator, "document.activeViewTransition?.skipTransition(); root.style.viewTransitionName = '{s}'; a.style.cssText = 'view-transition-name: {s}'; document.body.style.background = '';", .{ root, own });
        try page.run(script.items);
        try page.settle();
        try page.run("wait(() => { a.style.background = '#00ff00'; document.body.style.background = '#0000ff'; scrollTo(0, 100); });");
        try untilHeld(page);
        try expectColors(page, &.{ .{ 25, 25 }, .{ 200, 25 }, .{ 5, 100 } }, "ff0000 ffffff ff0000");
        try page.run("scrollTo(0, 0); goOn();");
        try page.settle();
        try expectColors(page, &.{ .{ 25, 25 }, .{ 200, 25 } }, "00ff00 0000ff");
    }
    // One that is skipped goes on at once.
    try page.run("wait(() => { a.style.background = '#ff0000'; });");
    try untilHeld(page);
    try expectColors(page, &.{.{ 25, 25 }}, "00ff00");
    try page.run("document.activeViewTransition.skipTransition();");
    try expectColors(page, &.{.{ 25, 25 }}, "ff0000");
    // One whose document element is not displayed, and one that has none.
    try page.run("root.style.display = 'none'; wait(() => { root.style.display = ''; a.style.background = '#00ff00'; });");
    try untilHeld(page);
    try expectColors(page, &.{.{ 25, 25 }}, "ffffff");
    try page.run("goOn();");
    try page.settle();
    try expectColors(page, &.{.{ 25, 25 }}, "00ff00");
    try page.run("wait(() => { document.append(root); }); root.remove();");
    try untilHeld(page);
    try expectColors(page, &.{.{ 25, 25 }}, "ffffff");
    try page.run("document.activeViewTransition.skipTransition();");
    try expectColors(page, &.{.{ 25, 25 }}, "00ff00");
    // A frame.
    try page.run("root.style.viewTransitionName = ''; show('iframe { display: block; border: 10px solid #ff0000; width: 50px; height: 50px } iframe.b { border-color: #00ff00 }', '<iframe id=f></iframe>'); f.contentDocument.body.style.background = '#0000ff'; f.contentDocument.body.textContent = ' ';");
    try page.settle();
    try page.run("wait(() => { f.contentDocument.body.style.background = '#ffff00'; f.className = 'b'; }, f.contentDocument);");
    try untilHeld(page);
    try expectColors(page, &.{ .{ 5, 5 }, .{ 35, 35 } }, "00ff00 0000ff");
    try page.run("goOn();");
    try page.settle();
    try page.run("f.contentDocument.activeViewTransition?.skipTransition();");
    try expectColors(page, &.{ .{ 5, 5 }, .{ 35, 35 } }, "00ff00 ffff00");
}

test "a page that is held for a view transition looks as it did, in a frame too (GitHub #2597)" {
    try helpers.onFreshThread(stands);
}
