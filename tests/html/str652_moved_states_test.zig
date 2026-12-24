//! What is above a designated element, and becomes something else while the element is what it was.
//!
//! What is around a slot is :hover with what is in it, and the styles heard nothing where another slot had the element that the mouse
//! is over, or none (GitHub #1142). An element that moveBefore() moves keeps the focus and the press, so what stands around its new
//! place is :focus-within and :active, and what stands around the old one no more: that was right, since a move makes every style
//! again, and is pinned here for whoever makes less of it (GitHub #1109).
//!
//! What has the focus around it is Chrome 160's answer, at once (wpt-results/lanes/str652/1109-evidence/movestates.txt; and
//! dom/nodes/moveBefore/focus-within.html). The press goes along as :active is defined, which "also matches flat tree ancestors of
//! elements that are being activated" (HTML 4.16.3): Chrome leaves it at the old place, even when the button is up again, and Firefox
//! takes it from the element. What is around a slot is by the same words: the browsers look again at what is under the mouse in the
//! next frame.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const html = @import("html");
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

const user_input = html.user_input;
const Page = helpers.Page;

/// styles(): of each of the two boxes what the focus and the press make of its style and of the style of what is in it; sizes(): of
/// its box; around(): what the focus makes of the style of what is around it, which `more` has a rule for.
const markup =
    \\document.body.innerHTML = `<style>.box { height: 10px } .box:focus-within { order: 1 } .box:active { z-index: 2 } .box:focus-within > .mark { order: 4 } .box:focus-within { height: 20px } .box:active { width: 50px }</style><style id=more></style>
    \\  <div class=around id=a><div class=box id=one><input id=field><i class=mark id=m1></i></div></div><div class=around id=b><div class=box id=two><i class=mark id=m2></i></div></div><div id=host></div>`;
    \\globalThis.styles = () => [[one, m1], [two, m2]].map(([box, mark]) => [getComputedStyle(box).order, getComputedStyle(box).zIndex, getComputedStyle(mark).order].join()).join(' ');
    \\globalThis.around = () => [a, b].map(each => getComputedStyle(each).order).join();
    \\globalThis.sizes = () => [one, two].map(box => box.offsetWidth + 'x' + box.offsetHeight).join(' ').replaceAll(String(b.offsetWidth), 'all');
    \\globalThis.asked = () => [one, two].map(box => box.matches(':focus-within') + ' ' + box.matches(':active')).join(', ');
;

fn expect(page: Page, question: []const u8, expected: []const u8) !void {
    errdefer std.debug.print("{s}\n", .{question});
    const got = try page.evaluate(question);
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(expected, got);
}

fn moves() !void {
    const has_layout = platform.capabilities.layout != .unsupported;
    // What was read before the move is not what is read after it, whoever has read it. (With a rule for what an element holds, every
    // change of a child makes the styles around it again, for the focus and for all else.)
    for ([_]struct { styles: bool, sizes: bool, has: bool = false }{ .{ .styles = true, .sizes = false }, .{ .styles = false, .sizes = true }, .{ .styles = true, .sizes = true }, .{ .styles = true, .sizes = true, .has = true } }) |reads| {
        const page = try Page.open();
        defer page.close();
        try page.run(markup);
        if (reads.has) try page.run("more.textContent = '.around:has(:focus) { order: 3 }'");
        var mouse: user_input.Pointer = .{};
        const document = page.browser.current_context.?.document_instance.?;
        const field = (try interfaces.Document.call_getElementById(document, runtime.DOMString.initInterned("field"))) orelse return error.NoField;
        user_input.pointerMove(&mouse, field, .{});
        user_input.pointerDown(&mouse, 0, .{});
        const Step = struct { []const u8, []const u8, []const u8, []const u8, []const u8 };
        for ([_]Step{
            .{ "", "1,2,4 0,auto,0", "50x20 allx10", "true true, false false", "3,0" },
            .{ "two.moveBefore(field, null)", "0,auto,0 1,2,4", "allx10 50x20", "false false, true true", "0,3" },
            .{ "one.moveBefore(field, m1)", "1,2,4 0,auto,0", "50x20 allx10", "true true, false false", "3,0" },
            // Within one box, and what holds it with it.
            .{ "one.moveBefore(field, null)", "1,2,4 0,auto,0", "50x20 allx10", "true true, false false", "3,0" },
            .{ "b.moveBefore(one, two)", "1,2,4 0,auto,0", "50x20 allx10", "true true, false false", "0,3" },
        }) |step| {
            errdefer std.debug.print("after \"{s}\"\n", .{step[0]});
            try page.run(step[0]);
            if (reads.styles) try expect(page, "styles()", step[1]);
            if (reads.sizes and has_layout) try expect(page, "sizes()", step[2]);
            try expect(page, "asked()", step[3]);
            if (reads.has) try expect(page, "around()", step[4]);
            try expect(page, "document.activeElement.id", "field");
        }
        user_input.pointerUp(&mouse, 0, .{});
        if (reads.styles) try expect(page, "styles()", "1,auto,4 0,auto,0");
    }
}

test "what moveBefore() takes along has its focus and its press around its new place, and none around the old one" {
    try helpers.onFreshThread(moves);
}

fn intoAShadowTree() !void {
    const page = try Page.open();
    defer page.close();
    try page.run(markup);
    try page.run(
        \\document.head.insertAdjacentHTML('beforeend', '<style>#host:focus-within { order: 1 } #host:focus { z-index: 2 }</style>');
        \\const root = host.attachShadow({ mode: 'open', delegatesFocus: true }); root.innerHTML = '<div id=inner></div>'; globalThis.inner = root.firstChild;
        \\globalThis.hosts = () => [getComputedStyle(host).order, getComputedStyle(host).zIndex, getComputedStyle(one).order].join();
        \\field.focus();
    );
    try expect(page, "hosts()", "0,auto,1");
    try page.run("inner.moveBefore(field, null)");
    try expect(page, "hosts()", "1,2,0");
    try expect(page, "document.activeElement.id + ' ' + host.shadowRoot.activeElement.id", "host field");
    try page.run("one.moveBefore(host.shadowRoot.activeElement, m1)");
    try expect(page, "hosts()", "0,auto,1");
}

test "the host of a shadow tree has the focus that moveBefore() brings into it" {
    try helpers.onFreshThread(intoAShadowTree);
}

fn throughSlots() !void {
    const has_layout = platform.capabilities.layout != .unsupported;
    for ([_]struct { styles: bool, sizes: bool }{ .{ .styles = true, .sizes = false }, .{ .styles = false, .sizes = true }, .{ .styles = true, .sizes = true } }) |reads| {
        const page = try Page.open();
        defer page.close();
        try page.run(
            \\document.body.innerHTML = `<div id=host><p id=light tabindex=0><b id=deep>text</b></p></div><div id=other></div>`;
            \\const root = host.attachShadow({ mode: 'open' });
            \\root.innerHTML = `<style>.f { height: 10px; width: 100px } .f:hover { order: 1; height: 20px } .f:active { z-index: 2; width: 50px }</style><div class=f><slot></slot></div><div class=f><slot name=two></slot></div>`;
            \\globalThis.frames = [...root.querySelectorAll('.f')];
            \\globalThis.styles = () => frames.map(f => getComputedStyle(f).order + ',' + getComputedStyle(f).zIndex).join(' ');
            \\globalThis.sizes = () => frames.map(f => f.offsetWidth + 'x' + f.offsetHeight).join(' ');
            \\globalThis.asked = () => frames.map(f => f.matches(':hover') + ' ' + f.matches(':active')).join(', ');
        );
        var mouse: user_input.Pointer = .{};
        const document = page.browser.current_context.?.document_instance.?;
        const deep = (try interfaces.Document.call_getElementById(document, runtime.DOMString.initInterned("deep"))) orelse return error.NoElement;
        const other = (try interfaces.Document.call_getElementById(document, runtime.DOMString.initInterned("other"))) orelse return error.NoElement;
        user_input.pointerMove(&mouse, deep, .{});
        user_input.pointerDown(&mouse, 0, .{});
        for ([_]struct { []const u8, []const u8, []const u8, []const u8 }{
            .{ "", "1,2 0,auto", "50x20 100x10", "true true, false false" },
            .{ "light.slot = 'two'", "0,auto 1,2", "100x10 50x20", "false false, true true" },
            .{ "light.slot = 'none'", "0,auto 0,auto", "100x10 100x10", "false false, false false" },
            .{ "light.slot = ''", "1,2 0,auto", "50x20 100x10", "true true, false false" },
            // The slots change, and the element does not.
            .{ "const [first, second] = host.shadowRoot.querySelectorAll('slot'); first.name = 'one'; second.name = ''", "0,auto 1,2", "100x10 50x20", "false false, true true" },
            // It leaves the host for another place, and for none.
            .{ "other.moveBefore(light, null)", "0,auto 0,auto", "100x10 100x10", "false false, false false" },
        }) |step| {
            errdefer std.debug.print("after \"{s}\"\n", .{step[0]});
            try page.run(step[0]);
            if (reads.styles) try expect(page, "styles()", step[1]);
            if (reads.sizes and has_layout) try expect(page, "sizes()", step[2]);
            try expect(page, "asked()", step[3]);
        }
        user_input.pointerUp(&mouse, 0, .{});
        // It comes back while the mouse is elsewhere (what comes back under a mouse that stands still is GitHub #1030), and is gone.
        user_input.pointerMove(&mouse, other, .{});
        try page.run("host.append(light)");
        user_input.pointerMove(&mouse, deep, .{});
        if (reads.styles) try expect(page, "styles()", "0,auto 1,auto");
        if (reads.sizes and has_layout) try expect(page, "sizes()", "100x10 100x20");
        try page.run("light.remove()");
        if (reads.styles) try expect(page, "styles()", "0,auto 0,auto");
        if (reads.sizes and has_layout) try expect(page, "sizes()", "100x10 100x10");
    }
}

test "what is around a slot is :hover and :active with what is in the slot, and no more when that has left it" {
    try helpers.onFreshThread(throughSlots);
}
