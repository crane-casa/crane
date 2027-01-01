//! A pointer that a client puts on an element is over what the element has at that point (WebDriver 15.6.2, "dispatch a pointerMove action":
//! the events are those of a pointer there): a button in a row, a rectangle of a drawing, what a shadow tree shows. Where nothing of the
//! element is there it is over the element all the same, and not over what lies on it.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const user_input = @import("html").user_input;
const helpers = @import("edges_node_holders_helpers.zig");

fn inside() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.head.innerHTML = '<style>body { margin: 0 } div, button, svg { display: block; width: 200px; height: 100px; box-sizing: border-box }</style>';
        \\document.body.innerHTML = `<div id=row><button id=b>x</button></div><div id=drawing><svg id=d viewBox="0 0 200 100"><rect id=r width="100" height="100" /></svg></div><div id=host></div><div id=corners><b id=corner style="display: block; width: 20px; height: 20px"></b></div><div id=covered><button id=under>x</button></div><div id=over style="margin-top: -100px; position: relative"></div><select id=picks style="appearance: base-select; display: block"><span>one</span><button id=more>more</button><option id=o>o</option></select>`;
        \\document.getElementById('host').attachShadow({ mode: 'open' }).innerHTML = '<p id=s style="margin: 0; height: 100px">x</p>';
    );
    const document = (page.browser.current_context orelse return error.NoPage).document_instance orelse return error.NoDocument;
    var said: std.ArrayList(u8) = .empty;
    defer said.deinit(testing.allocator);
    for ([_]struct { []const u8, f64, f64 }{
        .{ "row", 0, 0 },   .{ "drawing", -10, 0 }, .{ "drawing", 10, 0 }, .{ "host", 0, 0 }, .{ "corners", 0, 0 }, .{ "corners", -95, -45 }, .{ "covered", 0, 0 },
        // What a select has in it is its picker's, or its own inert button.
        .{ "picks", 0, 0 },
        // Out of it.
        .{ "row", 0, 100 },
    }) |put| {
        const element = (try interfaces.Document.call_getElementById(document, runtime.DOMString.initInterned(put[0]))) orelse return error.NoElement;
        try said.appendSlice(testing.allocator, (try interfaces.Element.get_id(user_input.hitTest(element, put[1], put[2]))).asSlice());
        try said.append(testing.allocator, ' ');
    }
    try testing.expectEqualStrings("b r d s corners corner covered picks row ", said.items);
}

test "a pointer on an element is over what the element has at that point" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    try helpers.onFreshThread(inside);
}

/// The page has put the picker of the select over it (it stands beside that by itself: GitHub #643), so that an option is where the pointer goes.
fn onSelect() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.head.innerHTML = '<style>* { margin: 0 } select, ::picker(select) { appearance: base-select } ::picker(select) { position-area: none; position-anchor: auto; position-try-fallbacks: none; top: anchor(top); left: anchor(left) } select, option { box-sizing: border-box; width: 200px; height: 40px; border: 0; padding: 0 }</style>';
        \\document.body.innerHTML = '<select id=picks><option id=one>one</option><option id=two>two</option><option id=three>three</option></select>';
    );
    const document = (page.browser.current_context orelse return error.NoPage).document_instance orelse return error.NoDocument;
    const select = (try interfaces.Document.call_getElementById(document, runtime.DOMString.initInterned("picks"))) orelse return error.NoElement;
    var mouse: user_input.Pointer = .{ .stays = true };
    defer user_input.pointerGone(&mouse);
    user_input.pointerMove(&mouse, select, .{});
    user_input.pointerDown(&mouse, 0, .{});
    user_input.pointerUp(&mouse, 0, .{});
    try page.settle();
    const open = try page.evaluate("String(picks.matches(':open')) + ' ' + [one, two, three].some(o => { const r = o.getBoundingClientRect(), s = picks.getBoundingClientRect(); return r.top <= s.top + s.height / 2 && r.bottom > s.top + s.height / 2; })");
    defer testing.allocator.free(open);
    // An option is laid out in the middle of the select.
    try testing.expectEqualStrings("true true", open);
    try testing.expectEqual(select, user_input.hitTest(select, 0, 0));
}

test "a pointer on an open select is over the select, and not over an option" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    try helpers.onFreshThread(onSelect);
}
