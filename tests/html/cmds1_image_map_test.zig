//! What is at a point of an image with an image map (HTML 4.8.14, "image maps"; GitHub #1282): the first area in tree order whose
//! shape has the point, for elementFromPoint() and for every pointer. The values are those of Chrome for Testing 160.0.8195.19
//! (wpt-results/lanes/cmds1/evidence/imagemap/), but for an image with a border: a shape is measured from the image itself, as the
//! standard says it and as Gecko (nsImageFrame::TranslateEventCoords) and WebKit (RenderImage::nodeAtPoint) do it, where Blink
//! measures from the border's edge.
const std = @import("std");
const testing = std.testing;
const engine = @import("engine");
const interfaces = @import("interfaces");
const html = @import("html");
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

const user_input = html.user_input;
const pointer_point = html.pointer_point;

/// show(areas, style, attributes): an image of 200 by 40 at the corner with a map of `areas`. at(x, y): what is there, and all that is,
/// topmost first. shadow(markup): what the root of a shadow tree of `markup` has at (10, 10), beside a map of the document's, and what the
/// document has.
const script =
    \\document.body.style = 'margin:0;font:10px/12px monospace';
    \\globalThis.called = e => e ? e.id || e.localName : 'null';
    \\globalThis.at = (x, y) => called(document.elementFromPoint(x, y)) + ' ' + document.elementsFromPoint(x, y).map(called).join('>');
    \\globalThis.gif = 'data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7';
    \\globalThis.image = (style = '', extra = 'usemap="#m"') => `<img id=i src="${gif}" style="display:block;width:200px;height:40px;${style}" ${extra}>`;
    \\globalThis.show = (areas, style, extra) => { document.body.innerHTML = `<map name=m>${areas}</map>${image(style, extra)}`; };
    \\globalThis.shapes = '<area id=r shape=rect coords="0,0,60,40" href=#r><area id=c shape=circle coords="100,20,15" href=#c><area id=p shape=poly coords="140,0,200,0,170,40" href=#p>';
    \\globalThis.shadow = markup => { document.body.innerHTML = `<map name=m>${shapes}</map><div id=h></div>`; h.attachShadow({ mode: 'open' }).innerHTML = markup; return called(h.shadowRoot.elementFromPoint(10, 10)) + ' ' + at(10, 10); };
;

const Case = struct { source: []const u8, expected: []const u8 };

const cases = [_]Case{
    .{ .source = "show(shapes); at(10, 10)", .expected = "r i>body>html" },
    .{ .source = "at(100, 6)", .expected = "c i>body>html" },
    .{ .source = "at(88, 6)", .expected = "i i>body>html" },
    .{ .source = "at(170, 30)", .expected = "p i>body>html" },
    .{ .source = "at(142, 30)", .expected = "i i>body>html" },
    // On an edge is in the shape.
    .{ .source = "[at(60, 10), at(61, 10), at(155, 20), at(154, 20), at(185, 20), at(186, 20)].map(what => what[0]).join()", .expected = "r,i,p,i,p,i" },
    // The first of two at one place, and what the shapes leave, wherever the default stands (docs/deviations.md).
    .{ .source = "show('<area id=a coords=\"0,0,10,10\">' + shapes); at(5, 5) + ' ' + at(15, 5)", .expected = "a i>body>html r i>body>html" },
    .{ .source = "show(shapes + '<area id=d shape=default href=#d>'); at(88, 6) + ' ' + at(10, 10)", .expected = "d i>body>html r i>body>html" },
    .{ .source = "show('<area id=d shape=default href=#d>' + shapes); at(88, 6) + ' ' + at(10, 10)", .expected = "d i>body>html r i>body>html" },
    // No href, and corners the other way round.
    .{ .source = "show('<area id=a coords=\"60,40,0,0\">'); at(10, 10)", .expected = "a i>body>html" },
    // It is asked for at each point: the map changes, and the image's name for it.
    .{ .source = "a.coords = '100,0,200,40'; at(10, 10) + ' ' + at(110, 10)", .expected = "i i>body>html a i>body>html" },
    .{ .source = "i.useMap = '#n'; at(110, 10)", .expected = "i i>body>html" },
    .{ .source = "i.useMap = 'm'; at(110, 10)", .expected = "i i>body>html" },
    // From the image, and not from what is around it.
    .{ .source = "show(shapes, 'border:5px solid;padding:10px;margin-left:7px'); at(20, 20) + ' ' + at(25, 20) + ' ' + at(80, 40) + ' ' + at(85, 40)", .expected = "i i>body>html r i>body>html r i>body>html i i>body>html" },
    // What is over the image, and what is behind one that no pointer finds.
    .{ .source = "show(shapes); document.body.insertAdjacentHTML('beforeend', '<b id=o style=\"position:absolute;left:0;top:0;width:20px;height:20px\"></b>'); at(10, 10) + ' ' + at(30, 10)", .expected = "o o>i>body>html r i>body>html" },
    .{ .source = "show(shapes, 'pointer-events:none'); at(10, 10)", .expected = "body body>html" },
    // An image in a shadow tree has the maps of that tree, and not the document's.
    .{ .source = "shadow(image())", .expected = "i h h>body>html" },
    .{ .source = "shadow(`<map name=m><area id=s shape=default></map>${image()}`)", .expected = "s h h>body>html" },
};

fn points() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(script);
    var expected: std.ArrayList(u8) = .empty;
    defer expected.deinit(testing.allocator);
    var got: std.ArrayList(u8) = .empty;
    defer got.deinit(testing.allocator);
    for (cases) |case| {
        const value = try page.evaluate(case.source);
        defer testing.allocator.free(value);
        try expected.print(testing.allocator, "{s}: {s}\n", .{ case.source, case.expected });
        try got.print(testing.allocator, "{s}: {s}\n", .{ case.source, value });
    }
    try testing.expectEqualStrings(expected.items, got.items);
}

test "the area of an image map that has a point is what is there" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(points);
}

/// The user moves `mouse` to `at` of the page and clicks what is there.
fn click(page: helpers.Page, mouse: *user_input.Pointer, at: pointer_point.Point) !void {
    const document = (page.browser.current_context orelse return error.NoPage).document_instance orelse return error.NoDocument;
    const root = (try interfaces.Document.get_documentElement(document)) orelse return error.NoRoot;
    const hit = pointer_point.elementAt(document, at) orelse return error.NothingThere;
    // What a debugger asks for (DOM.getNodeForLocation).
    try testing.expectEqual(hit, pointer_point.elementOf(document, at, .all));
    // The user's input is a task of the event loop's, which keeps what it hands to script.
    const task = engine.enterNativeFrame(page.browser.agent);
    defer task.leave();
    mouse.place(.{ .origin = user_input.Weak.of(root), .x = at.x, .y = at.y, .from_viewport = true });
    user_input.pointerMove(mouse, hit, .{});
    user_input.pointerDown(mouse, 0, .{});
    user_input.pointerUp(mouse, 0, .{});
}

fn pressed() !void {
    const page = try helpers.Page.open();
    defer page.close();
    // In a frame too, whose own viewport the point is in.
    try page.run(script ++
        \\document.body.innerHTML = '<iframe id=f style="display:block;margin:30px;border:0;width:300px;height:100px"></iframe>';
        \\show = (areas) => { f.contentDocument.body.style.margin = 0; f.contentDocument.body.innerHTML = `<map name=m>${areas}</map>${image()}`; };
        \\show(shapes); globalThis.log = []; for (const kind of ['mousemove', 'mousedown', 'click']) f.contentWindow.addEventListener(kind, e => log.push(kind + ' ' + called(e.target) + ' ' + e.clientX));
    );
    var mouse: user_input.Pointer = .{};
    for ([_]f64{ 40, 118 }) |x| try click(page, &mouse, .{ .x = x, .y = 40 });
    const log = try page.evaluate("log.join()");
    defer testing.allocator.free(log);
    try testing.expectEqualStrings("mousemove r 10,mousedown r 10,click r 10,mousemove i 88,mousedown i 88,click i 88", log);
}

test "a pointer goes to the area of an image map that has its point" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(pressed);
}

const Turned = struct { style: []const u8, points: []const [2]f64, clicked: []const u8 };

/// The image scaled, turned and with a border and a padding, and what a click at points of the page is a click on: an area where the image
/// has it, wherever that is on the page. Chrome 160's answers (evidence/imagemap/turned-chrome160.txt), but for the border's two.
const turned = [_]Turned{
    .{ .style = "transform:scale(2)", .points = &.{ .{ 10, 10 }, .{ 110, 70 }, .{ 130, 70 }, .{ 200, 12 }, .{ 170, 12 }, .{ 330, 60 }, .{ 282, 60 } }, .clicked = "r,r,i,c,i,p,i" },
    .{ .style = "transform:translate(100px,0) rotate(90deg)", .points = &.{ .{ 90, 50 }, .{ 90, 70 }, .{ 80, 100 }, .{ 94, 88 }, .{ 70, 170 }, .{ 70, 142 } }, .clicked = "r,i,c,i,p,i" },
    .{ .style = "transform:translate(60px,20px) rotate(30deg)", .points = &.{ .{ 65, 30 }, .{ 100, 60 }, .{ 120, 70 }, .{ 137, 87 }, .{ 190, 100 } }, .clicked = "r,r,i,c,p" },
    // From the image itself: Chrome measures from the border's edge, and has r, r, i, i, i for both.
    .{ .style = "border:5px solid;padding:10px;transform:scale(2)", .points = &.{ .{ 20, 20 }, .{ 40, 40 }, .{ 148, 100 }, .{ 152, 100 }, .{ 230, 70 } }, .clicked = "i,r,r,i,c" },
    .{ .style = "border:5px solid;padding:10px;transform:translate(100px,0) rotate(90deg)", .points = &.{ .{ 92, 18 }, .{ 82, 18 }, .{ 50, 70 }, .{ 50, 78 }, .{ 65, 115 } }, .clicked = "i,r,r,i,c" },
};

fn turns() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(script ++ "globalThis.log = []; addEventListener('click', e => log.push(called(e.target)));");
    for (turned) |one| {
        errdefer std.debug.print("{s}\n", .{one.style});
        var buffer: [160]u8 = undefined;
        try page.run(try std.fmt.bufPrint(&buffer, "show(shapes, 'transform-origin:0 0;{s}');", .{one.style}));
        var mouse: user_input.Pointer = .{};
        for (one.points) |at| try click(page, &mouse, .{ .x = at[0], .y = at[1] });
        const log = try page.evaluate("log.splice(0).join()");
        defer testing.allocator.free(log);
        try testing.expectEqualStrings(one.clicked, log);
    }
}

test "a click on an image that is scaled, turned or has a border goes to the area that is there" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(turns);
}

fn entered() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(script ++
        \\document.body.innerHTML = `<a id=a href=#a>a</a><a id=b tabindex=0>b</a><map name=m>${shapes}<area id=n tabindex=0 coords="0,0,9,9"></map>${image()}` +
        \\  '<svg><a id=s href=#s><rect width=9 height=9 /></a><a id=x xlink:href=#x><rect width=9 height=9 /></a><a id=y tabindex=0><rect width=9 height=9 /></a></svg><a id=e href=#e contenteditable>e</a>';
        \\globalThis.log = []; addEventListener('click', e => log.push(e.target.id + ' ' + e.ctrlKey));
    );
    const document = (page.browser.current_context orelse return error.NoPage).document_instance orelse return error.NoDocument;
    var keyboard: user_input.Keyboard = .{};
    for ([_][]const u8{ "a", "b", "r", "n", "s", "x", "y", "e" }) |id| {
        var buffer: [96]u8 = undefined;
        const focused = try page.evaluate(try std.fmt.bufPrint(&buffer, "document.getElementById('{s}').focus(); document.activeElement.id", .{id}));
        defer testing.allocator.free(focused);
        try testing.expectEqualStrings(id, focused);
        for ([_]bool{ false, true }) |ctrl| {
            const task = engine.enterNativeFrame(page.browser.agent);
            defer task.leave();
            const enter: user_input.Key = .{ .key = "Enter", .code = "Enter", .key_code = 13, .text = "\r" };
            user_input.keyDown(&keyboard, document, enter, .{ .ctrl = ctrl });
            user_input.keyUp(&keyboard, document, enter, .{ .ctrl = ctrl });
        }
    }
    const log = try page.evaluate("log.join()");
    defer testing.allocator.free(log);
    try testing.expectEqualStrings("a false,a true,r false,r true,s false,s true,x false,x true", log);
}

test "Enter clicks the link that has the focus: an area's, and an SVG link's with xlink:href" {
    try helpers.onFreshThread(entered);
}
