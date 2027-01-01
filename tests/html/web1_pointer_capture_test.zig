//! What a page hears of a pointer as an element gets it and loses it (Pointer Events 4, 3.1.3 and 3.1.3.2): it is over the element that has it before that one is told, and the order of
//! the events is that of Chrome 159, Firefox 162 and Safari 27.3 (GitHub #2466).
const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const html = @import("html");
const helpers = @import("edges_node_holders_helpers.zig");

const user_input = html.user_input;

fn byId(page: helpers.Page, id: []const u8) !*runtime.Instance {
    const context = page.browser.current_context orelse return error.NoPage;
    return (try interfaces.Document.call_getElementById(context.document_instance orelse return error.NoDocument, runtime.DOMString.initInterned(id))) orelse error.NoElement;
}

/// A page with `a` and `b`, and `log`, which has the pointer events as "type@id". `setup` is a script.
fn openWith(setup: []const u8) !helpers.Page {
    const page = try helpers.Page.open();
    errdefer page.close();
    try page.run(
        \\document.body.innerHTML = '<div id=a></div><div id=b></div>';
        \\globalThis.log = [];
        \\for (const type of ['over', 'enter', 'down', 'move', 'up', 'cancel', 'out', 'leave'].map((t) => 'pointer' + t).concat('gotpointercapture', 'lostpointercapture'))
        \\  addEventListener(type, (e) => { if (e.target.id || e.target === document) log.push(type.replace('pointer', '') + '@' + (e.target.id || 'document')); }, { capture: true });
    );
    try page.run(setup);
    return page;
}

fn expectLog(page: helpers.Page, want: []const u8) !void {
    const said = try page.evaluate("log.splice(0).join(' ')");
    defer testing.allocator.free(said);
    try testing.expectEqualStrings(want, said);
}

fn mouseOrder() !void {
    const page = try openWith("a.addEventListener('pointerdown', (e) => b.setPointerCapture(e.pointerId)); b.addEventListener('pointermove', (e) => b.releasePointerCapture(e.pointerId), { once: true });");
    defer page.close();
    const a = try byId(page, "a");
    var mouse: user_input.Pointer = .{};
    defer user_input.pointerGone(&mouse);
    user_input.pointerMove(&mouse, a, .{});
    user_input.pointerDown(&mouse, 0, .{});
    try expectLog(page, "over@a enter@a move@a down@a");
    user_input.pointerMove(&mouse, a, .{});
    try expectLog(page, "out@a leave@a over@b enter@b gotcapture@b move@b");
    user_input.pointerMove(&mouse, a, .{});
    try expectLog(page, "lostcapture@b out@b leave@b over@a enter@a move@a");
    user_input.pointerUp(&mouse, 0, .{});
    try expectLog(page, "up@a");
}

test "the pointer is over the element that captures it before that one is told (GitHub #2466)" {
    try helpers.onFreshThread(mouseOrder);
}

fn released() !void {
    const page = try openWith("a.addEventListener('pointerdown', (e) => b.setPointerCapture(e.pointerId));");
    defer page.close();
    var mouse: user_input.Pointer = .{};
    defer user_input.pointerGone(&mouse);
    user_input.pointerMove(&mouse, try byId(page, "a"), .{});
    user_input.pointerDown(&mouse, 0, .{});
    try expectLog(page, "over@a enter@a move@a down@a");
    user_input.pointerUp(&mouse, 0, .{});
    try expectLog(page, "out@a leave@a over@b enter@b gotcapture@b up@b lostcapture@b out@b leave@b over@a enter@a");
}

test "a release gives the pointer back to what lies under it, with no move (GitHub #2466)" {
    try helpers.onFreshThread(released);
}

fn letGoAtOnce() !void {
    const page = try openWith("a.addEventListener('pointerdown', (e) => b.setPointerCapture(e.pointerId)); b.addEventListener('gotpointercapture', (e) => b.releasePointerCapture(e.pointerId)); " ++
        "b.addEventListener('lostpointercapture', (e) => b.setPointerCapture(e.pointerId));");
    defer page.close();
    const a = try byId(page, "a");
    var mouse: user_input.Pointer = .{};
    defer user_input.pointerGone(&mouse);
    user_input.pointerMove(&mouse, a, .{});
    user_input.pointerDown(&mouse, 0, .{});
    user_input.pointerMove(&mouse, a, .{});
    try expectLog(page, "over@a enter@a move@a down@a out@a leave@a over@b enter@b gotcapture@b move@b");
    // The button is up by then: what it loses it cannot take back.
    user_input.pointerUp(&mouse, 0, .{});
    try expectLog(page, "lostcapture@b out@b leave@b over@a enter@a up@a");
}

test "an element that lets go of the pointer as it gets it hears of the loss before the next event (GitHub #2466)" {
    try helpers.onFreshThread(letGoAtOnce);
}

fn leavesThePage() !void {
    const page = try openWith("a.addEventListener('pointerdown', (e) => b.setPointerCapture(e.pointerId)); b.addEventListener('gotpointercapture', () => b.remove());");
    defer page.close();
    const a = try byId(page, "a");
    var mouse: user_input.Pointer = .{};
    defer user_input.pointerGone(&mouse);
    user_input.pointerMove(&mouse, a, .{});
    user_input.pointerDown(&mouse, 0, .{});
    user_input.pointerMove(&mouse, a, .{});
    user_input.pointerMove(&mouse, a, .{});
    const said = try page.evaluate("log.includes('lostcapture@document') + ' ' + log.includes('lostcapture@b')");
    defer testing.allocator.free(said);
    try testing.expectEqualStrings("true false", said);
}

test "the document hears of the loss of an element that left the page as it got the pointer (GitHub #2466)" {
    try helpers.onFreshThread(leavesThePage);
}

fn finger() !void {
    const page = try openWith("a.addEventListener('pointerdown', (e) => b.setPointerCapture(e.pointerId)); b.addEventListener('pointermove', (e) => b.releasePointerCapture(e.pointerId), { once: true });");
    defer page.close();
    var point: user_input.Pointer = .{ .pointer_id = 2, .pointer_type = .touch };
    point.touch_hit = user_input.Weak.of(try byId(page, "a"));
    for ([_]user_input.TouchChange{ .pressed, .moved, .moved, .released }) |change| {
        point.touch_change = change;
        user_input.touchFrame(&.{&point}, .{});
    }
    try expectLog(page, "over@a enter@a down@a out@a leave@a over@b enter@b gotcapture@b move@b lostcapture@b out@b leave@b over@a enter@a move@a up@a out@a leave@a");
}

test "a finger goes over what captures it and back, as a mouse does (GitHub #2466)" {
    try helpers.onFreshThread(finger);
}

fn slotted() !void {
    const page = try openWith(
        \\a.innerHTML = '<p id=child></p>'; const root = a.attachShadow({ mode: 'open' }); root.innerHTML = '<div id=inside><slot id=slot></slot></div>';
        \\log.length = 0; globalThis.told = [];
        \\for (const e of [a, root.getElementById('inside'), root.getElementById('slot'), child]) for (const t of ['pointerenter', 'pointerleave', 'mouseenter']) e.addEventListener(t, (event) => { if (event.target === e) told.push(t + '@' + e.id); });
    );
    defer page.close();
    var mouse: user_input.Pointer = .{};
    defer user_input.pointerGone(&mouse);
    user_input.pointerMove(&mouse, try byId(page, "child"), .{});
    user_input.pointerMove(&mouse, try byId(page, "b"), .{});
    const said = try page.evaluate("told.join(' ')");
    defer testing.allocator.free(said);
    try testing.expectEqualStrings("pointerenter@a pointerenter@inside pointerenter@slot pointerenter@child mouseenter@a mouseenter@inside mouseenter@slot mouseenter@child " ++
        "pointerleave@child pointerleave@slot pointerleave@inside pointerleave@a", said);
}

test "a pointer that enters a slotted element enters its slot and what is around that (GitHub #2466)" {
    try helpers.onFreshThread(slotted);
}
