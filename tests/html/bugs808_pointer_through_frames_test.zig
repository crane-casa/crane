//! What each page is told of a pointer that goes into a frame of it and comes out (UI Events 3.4, Pointer Events 4 4.3; GitHub #987,
//! #982). To the page around a frame the pointer is over the frame's element. The order is Chrome 160's, asked over CDP, but for the
//! document itself, which Chrome alone sends the enter and leave events to.
const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const html = @import("html");
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

const user_input = html.user_input;
const pointer_point = html.pointer_point;

/// #p, 20 px high, over a frame of 300 by 200 with #a and, 20 px down, a frame of 200 by 100 with #x and #y; #q under the frame.
const pages =
    \\const style = '<style>*{margin:0;border:0}iframe{display:block}p{height:20px}</style>';
    \\document.body.innerHTML = style + '<p id=p tabindex=0></p><iframe id=f style="width:300px;height:200px"></iframe><p id=q></p>';
    \\const g = f.contentDocument; g.body.innerHTML = style + '<p id=a tabindex=0></p><iframe id=h style="width:200px;height:100px"></iframe>';
    \\const inner = g.getElementById('h').contentDocument; inner.body.innerHTML = style + '<p id=x tabindex=0></p><p id=y></p><p style="height:900px"></p>';
    \\globalThis.log = [];
    \\const name = n => n.id || n.localName;
    \\const watch = (d, where, kinds) => { for (const k of kinds) d.addEventListener(k, e => { if (e.target.nodeType == 1) log.push(where + k.replace('pointer', 'p.').replace('mouse', 'm.') + ' ' + name(e.target) + (e.relatedTarget ? '<' + name(e.relatedTarget) : '')); }, true); };
    \\globalThis.listen = kinds => { watch(document, '', kinds); watch(g, 'f:', kinds); watch(inner, 'h:', kinds); };
    \\globalThis.said = () => log.splice(0).join(', ');
    \\// Not ':hover' alone: a frame's first about:blank is in quirks mode, where that is for links only.
    \\globalThis.hovered = () => [document, g, inner].map(d => [...d.querySelectorAll('html:hover, body:hover, p:hover, iframe:hover')].map(name).join('>')).join(' | ');
;

const Point = pointer_point.Point;

fn documentOf(page: helpers.Page) !*runtime.Instance {
    return (page.browser.current_context orelse return error.NoPage).document_instance orelse error.NoDocument;
}

fn hitAt(page: helpers.Page, x: f64, y: f64) !*runtime.Instance {
    return pointer_point.elementAt(try documentOf(page), .{ .x = x, .y = y }) orelse error.NoElementThere;
}

fn expect(page: helpers.Page, source: []const u8, expected: []const u8) !void {
    const got = try page.evaluate(source);
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(expected, got);
}

fn boundaries() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(pages ++ "listen(['pointerover', 'pointerenter', 'pointerout', 'pointerleave', 'mouseover', 'mouseenter', 'mouseout', 'mouseleave', 'mousemove']);");
    var mouse: user_input.Pointer = .{};
    user_input.pointerMove(&mouse, try hitAt(page, 5, 5), .{});
    try expect(page, "said()", "p.over p, p.enter html, p.enter body, p.enter p, m.over p, m.enter html, m.enter body, m.enter p, m.move p");
    // Onto the frame: nothing leaves the body around it.
    user_input.pointerMove(&mouse, try hitAt(page, 5, 25), .{});
    try expect(page, "said()", "p.out p<f, p.leave p<f, p.over f<p, p.enter f<p, m.out p<f, m.leave p<f, m.over f<p, m.enter f<p, " ++
        "f:p.over a, f:p.enter html, f:p.enter body, f:p.enter a, f:m.over a, f:m.enter html, f:m.enter body, f:m.enter a, f:m.move a");
    try expect(page, "hovered()", "html>body>f | html>body>a | ");
    // Into the one in it: the page around both hears nothing.
    user_input.pointerMove(&mouse, try hitAt(page, 5, 45), .{});
    try expect(page, "said()", "f:p.out a<h, f:p.leave a<h, f:p.over h<a, f:p.enter h<a, f:m.out a<h, f:m.leave a<h, f:m.over h<a, f:m.enter h<a, " ++
        "h:p.over x, h:p.enter html, h:p.enter body, h:p.enter x, h:m.over x, h:m.enter html, h:m.enter body, h:m.enter x, h:m.move x");
    user_input.pointerMove(&mouse, try hitAt(page, 5, 65), .{});
    try expect(page, "said()", "h:p.out x<y, h:p.leave x<y, h:p.over y<x, h:p.enter y<x, h:m.out x<y, h:m.leave x<y, h:m.over y<x, h:m.enter y<x, h:m.move y");
    // Out of both at once, from the inside.
    user_input.pointerMove(&mouse, try hitAt(page, 5, 225), .{});
    try expect(page, "said()", "h:p.out y, h:p.leave y, h:p.leave body, h:p.leave html, h:m.out y, h:m.leave y, h:m.leave body, h:m.leave html, " ++
        "f:p.out h, f:p.leave h, f:p.leave body, f:p.leave html, f:m.out h, f:m.leave h, f:m.leave body, f:m.leave html, " ++
        "p.out f<q, p.leave f<q, p.over q<f, p.enter q<f, m.out f<q, m.leave f<q, m.over q<f, m.enter q<f, m.move q");
    try expect(page, "hovered()", "html>body>q |  | ");
    // And into both, from the outside.
    user_input.pointerMove(&mouse, try hitAt(page, 5, 65), .{});
    try expect(page, "said()", "p.out q<f, p.leave q<f, p.over f<q, p.enter f<q, m.out q<f, m.leave q<f, m.over f<q, m.enter f<q, " ++
        "f:p.over h, f:p.enter html, f:p.enter body, f:p.enter h, f:m.over h, f:m.enter html, f:m.enter body, f:m.enter h, " ++
        "h:p.over y, h:p.enter html, h:p.enter body, h:p.enter y, h:m.over y, h:m.enter html, h:m.enter body, h:m.enter y, h:m.move y");
}

test "the page around a frame has the pointer over the frame's element, and each page the events of its own" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(boundaries);
}

fn frameGoes() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(pages ++ "listen(['mouseover', 'mouseenter', 'mouseout', 'mouseleave']);");
    var mouse: user_input.Pointer = .{};
    user_input.pointerMove(&mouse, try hitAt(page, 5, 45), .{});
    try page.run("said()");
    // The inner frame has another page: the ones around it are where they were.
    try page.run("g.getElementById('h').srcdoc = '<p id=z style=\"margin:0;height:50px\">z</p>'");
    try page.settle();
    user_input.pointerMove(&mouse, try hitAt(page, 5, 45), .{});
    try expect(page, "said()", "");
    try expect(page, "hovered()", "html>body>f | html>body>h | ");
    // The frame that the pointer is in is gone: the page around it is entered nowhere again.
    try page.run("f.remove()");
    user_input.pointerMove(&mouse, try hitAt(page, 5, 25), .{});
    try expect(page, "said().includes('enter body') + ' ' + hovered()", "false html>body>q | html>body>h | ");
}

test "a page whose frame has another page, or loses it, is not entered again" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(frameGoes);
}

fn presses() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(pages ++ "listen(['mousedown', 'mouseup', 'click', 'wheel']); globalThis.at = null; inner.addEventListener('mousedown', e => at = e.clientX + ' ' + e.clientY);");
    var mouse: user_input.Pointer = .{};
    const top = try documentOf(page);
    mouse.place(.{ .origin = user_input.Weak.of((try interfaces.Document.get_documentElement(top)).?), .x = 7, .y = 49, .from_viewport = true });
    user_input.pointerMove(&mouse, try hitAt(page, 7, 49), .{});
    user_input.pointerDown(&mouse, 0, .{});
    user_input.pointerUp(&mouse, 0, .{});
    // In the innermost page alone, at its own coordinates; and its element has the focus, each page around it the frame.
    try expect(page, "said()", "h:m.down x, h:m.up x, h:click x");
    try expect(page, "at", "7 9");
    try expect(page, "[document, g, inner].map(d => d.activeElement.id).join()", "f,h,x");
    // The activation is the page's that was pressed and of those around it (HTML 6.4.1), so of all three here.
    try expect(page, "[window, f.contentWindow, inner.defaultView].map(w => w.navigator.userActivation.hasBeenActive).join()", "true,true,true");
    // The wheel is the innermost page's.
    _ = user_input.wheel(&mouse, try hitAt(page, 7, 49), .{ .y = 30 }, .{});
    try expect(page, "said() + ' ' + [scrollY, f.contentWindow.scrollY, inner.defaultView.scrollY].join()", "h:wheel x 0,0,30");
}

test "a press and a wheel through a frame in a frame are the innermost page's, with its focus and the user's activation" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(presses);
}
