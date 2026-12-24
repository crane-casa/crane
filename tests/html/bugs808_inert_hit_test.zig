//! What is at a point where an inert element is (HTML 6.3: "Hit-testing must act as if the 'pointer-events' CSS property were set to
//! 'none'"; GitHub #729): what is behind it, for elementFromPoint() and for every pointer. The values are those of Chrome 159, Firefox
//! 161 and Safari 27.3.
const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const html = @import("html");
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

const user_input = html.user_input;
const pointer_point = html.pointer_point;

/// box(id, attributes, contents): one of 100 by 100 at the corner. at(x, y): what is there, and all that is, topmost first.
const script =
    \\document.body.style = 'margin:0;font:10px/12px monospace';
    \\globalThis.box = (id, extra = '', inner = '') => `<div id=${id} style="position:absolute;left:0;top:0;width:100px;height:100px" ${extra}>${inner}</div>`;
    \\const name = e => e ? e.id || e.localName : 'null';
    \\globalThis.at = (x, y) => name(document.elementFromPoint(x, y)) + ' ' + document.elementsFromPoint(x, y).map(name).join('>');
    \\globalThis.show = markup => { document.body.innerHTML = markup; };
;

const Case = struct { source: []const u8, expected: []const u8 };

const cases = [_]Case{
    .{ .source = "show(box('under') + box('over', 'inert', '<b>text</b>')); at(5, 5)", .expected = "under under>html" },
    .{ .source = "over.inert = false; at(50, 50)", .expected = "over over>under>html" },
    .{ .source = "show(box('under') + `<div inert>${box('c')}</div>`); at(5, 5)", .expected = "under under>html" },
    .{ .source = "show('<div id=o><div inert style=\"height:20px\"></div></div>'); at(5, 5)", .expected = "o o>body>html" },
    .{ .source = "show('<p id=p style=\"margin:0\">aaa<span inert>bbbb</span></p>'); at(25, 5)", .expected = "p p>body>html" },
    // What `pointer-events` says does not matter, nor does it change.
    .{ .source = "show(box('under') + box('over', 'inert')); over.style.pointerEvents = 'auto'; at(5, 5) + ' ' + getComputedStyle(over).pointerEvents", .expected = "under under>html auto" },
    .{ .source = "show(box('under') + '<button inert id=b style=\"position:absolute;left:0;top:0;width:100px;height:100px\">x</button>'); at(5, 5)", .expected = "under under>html" },
    // CSS UI 4 6.3, which Chrome alone has.
    .{ .source = "show(box('under') + box('over')); over.style.interactivity = 'inert'; at(5, 5)", .expected = "under under>html" },
    // The root is there wherever nothing else is, inert or not.
    .{ .source = "show(box('under')); document.body.inert = true; at(5, 5)", .expected = "html html" },
    .{ .source = "document.body.inert = false; document.documentElement.inert = true; at(5, 5)", .expected = "html html" },
    .{ .source = "document.documentElement.inert = false; at(5, 5)", .expected = "under under>html" },
    // An inert frame; what is in it is hit for the page in it.
    .{ .source = "show(box('under') + '<iframe inert id=f style=\"position:absolute;left:0;top:0;width:100px;height:100px;border:0\"></iframe>'); at(5, 5)", .expected = "under under>html" },
    // Of the flat tree: a slot's nodes, and what is in an inert host's shadow tree.
    .{ .source = "show(box('under') + '<div id=h>' + box('l') + '</div>'); h.attachShadow({ mode: 'open' }).innerHTML = '<div inert><slot></slot></div>'; at(5, 5)", .expected = "under under>html" },
    .{ .source = "show(box('under') + '<div id=h inert></div>'); h.attachShadow({ mode: 'open' }).innerHTML = box('s'); at(5, 5)", .expected = "under under>html" },
    // A modal dialog makes everything else inert, but for one in an inert element, which is not; an inert dialog is.
    .{ .source = "globalThis.modal = extra => `<style>dialog::backdrop{display:none}</style><dialog id=d ${extra} style=\"left:200px;top:200px;margin:0;width:50px;height:50px\"></dialog>`; show(box('under') + modal('')); d.showModal(); at(5, 5) + ' ' + at(230, 225)", .expected = "html html d d>html" },
    .{ .source = "d.close(); at(5, 5)", .expected = "under under>html" },
    .{ .source = "show(box('under') + `<div inert>${modal('')}</div>`); d.showModal(); at(5, 5) + ' ' + at(230, 225)", .expected = "html html d d>html" },
    .{ .source = "show(box('under') + modal('inert')); d.showModal(); at(5, 5) + ' ' + at(230, 225)", .expected = "html html html html" },
};

fn points() !void {
    try expectAt(&cases);
}

fn expectAt(asked: []const Case) !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(script);
    var expected: std.ArrayList(u8) = .empty;
    defer expected.deinit(testing.allocator);
    var got: std.ArrayList(u8) = .empty;
    defer got.deinit(testing.allocator);
    for (asked) |case| {
        const value = try page.evaluate(case.source);
        defer testing.allocator.free(value);
        try expected.print(testing.allocator, "{s}: {s}\n", .{ case.source, case.expected });
        try got.print(testing.allocator, "{s}: {s}\n", .{ case.source, value });
    }
    try testing.expectEqualStrings(expected.items, got.items);
}

test "an inert element is not hit: what is behind it is (HTML 6.3)" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(points);
}

fn pressed() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(script ++ "show(box('under') + box('over', 'inert')); globalThis.log = []; for (const kind of ['mousemove', 'mousedown', 'click']) addEventListener(kind, e => log.push(kind + ' ' + name(e.target)));");
    const document = (page.browser.current_context orelse return error.NoPage).document_instance orelse return error.NoDocument;
    const hit = pointer_point.elementAt(document, .{ .x = 5, .y = 5 }) orelse return error.NothingThere;
    var mouse: user_input.Pointer = .{};
    user_input.pointerMove(&mouse, hit, .{});
    user_input.pointerDown(&mouse, 0, .{});
    user_input.pointerUp(&mouse, 0, .{});
    const log = try page.evaluate("log.join()");
    defer testing.allocator.free(log);
    try testing.expectEqualStrings("mousemove under,mousedown under,click under", log);
}

test "a pointer goes to what is behind an inert element" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(pressed);
}

fn reached() !void {
    const page = try helpers.Page.open();
    defer page.close();
    // How far the page scrolls: to the end of an absolutely positioned box, and of what flows out of one.
    const got = try page.evaluate(
        \\document.body.style.margin = 0;
        \\document.body.innerHTML = '<div style="position:absolute;left:3000px;top:4000px;width:10px;height:20px"></div>';
        \\const root = document.documentElement, all = [root.scrollWidth, root.scrollHeight];
        \\scrollTo(0, 99999); all.push(scrollY + innerHeight); scrollTo(0, 0);
        \\document.body.innerHTML = '<div style="position:relative;height:10px"><div style="position:absolute;top:100%;left:0;width:10px"><p style="margin:0;height:5000px"></p></div></div>';
        \\all.push(root.scrollHeight, document.body.scrollHeight);
        \\all.join()
    );
    defer testing.allocator.free(got);
    try testing.expectEqualStrings("3010,4020,4020,5010,5010", got);
}

test "absolutely positioned boxes are in what the page scrolls to" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(reached);
}

/// beside(style, attributes): what is at a point beside a modal dialog, and at one in it.
const backdrops = [_]Case{
    .{ .source = "globalThis.beside = (style = '', extra = '') => { show(box('under') + `<style>${style}</style><div id=pop popover=manual style=\"margin:0;left:0;top:0;width:50px;height:50px\"></div><dialog id=d ${extra} style=\"left:200px;top:200px;margin:0;width:50px;height:50px\"></dialog>`); d.showModal(); return at(5, 5) + ' ' + at(230, 225); }; beside()", .expected = "d d>html d d>html" },
    .{ .source = "pop.showPopover(); at(5, 5)", .expected = "d d>html" },
    .{ .source = "d.close(); at(5, 5)", .expected = "pop pop>under>html" },
    .{ .source = "d.show(); pop.hidePopover(); at(5, 5)", .expected = "under under>html" },
    .{ .source = "beside('dialog::backdrop{display:none}')", .expected = "html html d d>html" },
    .{ .source = "beside('dialog::backdrop{visibility:hidden}')", .expected = "html html d d>html" },
    .{ .source = "beside('dialog::backdrop{pointer-events:none}')", .expected = "html html d d>html" },
    .{ .source = "beside('dialog{pointer-events:none}')", .expected = "html html html html" },
    .{ .source = "beside('dialog{pointer-events:none} dialog::backdrop{pointer-events:auto}')", .expected = "d d>html d d>html" },
    .{ .source = "beside('dialog{visibility:hidden}')", .expected = "html html html html" },
    .{ .source = "beside('dialog{display:none !important}')", .expected = "html html html html" },
    .{ .source = "beside('dialog{opacity:0}')", .expected = "d d>html d d>html" },
    .{ .source = "beside('', 'inert')", .expected = "html html html html" },
    // The one that was opened last, whatever it is in.
    .{ .source = "show(box('under') + '<dialog id=d style=\"left:200px;top:200px;margin:0;width:50px;height:50px\"><dialog id=e style=\"left:300px;top:200px;margin:0;width:50px;height:50px\"></dialog></dialog>'); d.showModal(); e.showModal(); at(5, 5) + ' ' + at(210, 210)", .expected = "e e>html e e>html" },
    .{ .source = "e.close(); at(5, 5)", .expected = "d d>html" },
};

fn beside() !void {
    try expectAt(&backdrops);
}

test "beside a modal dialog is its backdrop, which is the dialog's (HTML 15.3.2)" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(beside);
}
