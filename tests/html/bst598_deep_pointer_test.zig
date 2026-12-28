//! What the elements of a page hear as the pointer comes, goes on and leaves, however deep it is (UI Events 3.4, Pointer Events 4 4.3; GitHub #2103): the ones that
//! it leaves and enters are those that are not around both, and each of them hears of it. A page deeper than 64 elements had 64 of them told, each time the pointer
//! went to an element that is not as deep, and those further out never.
//!
//! Chrome 160, Firefox 162 and Safari 27.3 were asked with the same page: the same events at 10, 60, 66 and 100 levels.
const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const html = @import("html");
const helpers = @import("edges_node_holders_helpers.zig");

const user_input = html.user_input;

/// 200 elements deep, <html> and <body> with them: #a and #b in the last of them, #c in another one beside them, and #far in the hundredth. What each hears is told
/// by its number from the root on (#a and #b are 201, #inner is 201, #c 202 and #far 101), or its name where it has one.
const deep =
    \\let at = document.body, hundredth; for (let i = 3; i <= 200; i++) { at = at.appendChild(document.createElement('div')); at.dataset.n = i; if (i === 100) hundredth = at; }
    \\document.documentElement.dataset.n = 1; document.body.dataset.n = 2;
    \\const leaf = (id, to, n) => { const e = to.appendChild(document.createElement('div')); e.id = id; e.dataset.n = n; return e; };
    \\leaf('a', at, 201); leaf('b', at, 201); leaf('c', leaf('inner', at, 201), 202); leaf('far', hundredth, 101);
    \\globalThis.heard = []; globalThis.watch = (...types) => { for (const e of document.querySelectorAll('*')) for (const t of types) if (e.dataset.n) e.addEventListener(t, (x) => { if (x.eventPhase === 2) heard.push([t, +e.dataset.n, e.id]); }); };
    \\// Runs of one type are said as from-to.
    \\globalThis.said = () => { const runs = []; for (const [t, n, id] of heard.splice(0)) { const last = runs.at(-1); if (last && last.t === t && Math.abs(n - last.to) === 1) { last.to = n; last.id = id; } else runs.push({ t, from: n, to: n, id }); }
    \\  return runs.map((r) => `${r.t} ${r.from === r.to ? (r.id || r.from) : r.from + '-' + r.to}`).join(', '); };
;

fn byId(page: helpers.Page, id: []const u8) !*runtime.Instance {
    const document = (page.browser.current_context orelse return error.NoPage).document_instance orelse return error.NoDocument;
    return (try interfaces.Document.call_getElementById(document, runtime.DOMString.initInterned(id))) orelse error.NoElement;
}

fn expectSaid(page: helpers.Page, expected: []const u8) !void {
    const got = try page.evaluate("said()");
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(expected, got);
}

fn mouse() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(deep ++ "watch('mouseenter', 'mouseleave');");
    var pointer: user_input.Pointer = .{};
    user_input.pointerMove(&pointer, try byId(page, "a"), .{});
    try expectSaid(page, "mouseenter 1-201");
    user_input.pointerMove(&pointer, try byId(page, "b"), .{});
    try expectSaid(page, "mouseleave a, mouseenter b");
    user_input.pointerMove(&pointer, try byId(page, "c"), .{});
    try expectSaid(page, "mouseleave b, mouseenter 201-202");
    user_input.pointerMove(&pointer, try byId(page, "a"), .{});
    try expectSaid(page, "mouseleave 202-201, mouseenter a");
    // Its stream ends, as where a drag begins: each has lost it.
    try page.run("watch('pointerleave')");
    user_input.suppressPointerStream(&pointer, .{});
    try expectSaid(page, "pointerleave 201-1");
}

fn pressAndRelease() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(deep ++ "watch('click');");
    var pointer: user_input.Pointer = .{};
    // Down on one and up on another: the click goes to the nearest one around both.
    for ([_][3][]const u8{ .{ "a", "b", "click 200" }, .{ "c", "a", "click 200" }, .{ "a", "c", "click 200" }, .{ "c", "inner", "click inner" }, .{ "c", "c", "click c" }, .{ "far", "c", "click 100" }, .{ "c", "far", "click 100" } }) |way| {
        user_input.pointerMove(&pointer, try byId(page, way[0]), .{});
        user_input.pointerDown(&pointer, 0, .{});
        user_input.pointerMove(&pointer, try byId(page, way[1]), .{});
        user_input.pointerUp(&pointer, 0, .{});
        try expectSaid(page, way[2]);
    }
}

fn touch() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(deep ++ "watch('pointerenter', 'pointerleave', 'mouseenter', 'mouseleave');");
    var point: user_input.Pointer = .{ .pointer_id = 2, .pointer_type = .touch };
    for ([_][2][]const u8{
        .{ "a", "pointerenter 1-201, pointerleave 201-1, mouseenter 1-201" },
        // The mouse that a tap moves goes on from where the last one left it.
        .{ "c", "pointerenter 1-202, pointerleave 202-1, mouseleave a, mouseenter 201-202" },
    }) |tap| {
        point.touch_hit = user_input.Weak.of(try byId(page, tap[0]));
        point.touch_change = .pressed;
        user_input.touchFrame(&.{&point}, .{});
        point.touch_change = .released;
        user_input.touchFrame(&.{&point}, .{});
        try expectSaid(page, tap[1]);
    }
}

test "bst598 deep pointer: a mouse leaves and enters what is not around both elements, two hundred levels deep" {
    try helpers.onFreshThread(mouse);
}

test "bst598 deep pointer: a press and a release give their click to the nearest element around both, two hundred levels deep" {
    try helpers.onFreshThread(pressAndRelease);
}

test "bst598 deep pointer: a touch enters and leaves every element around it, two hundred levels deep" {
    try helpers.onFreshThread(touch);
}
