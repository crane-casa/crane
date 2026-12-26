//! UIEvent.which of the mouse's events and of a key's (UI Events 7.1.1; GitHub #1673): the button and one, by which jQuery UI's mouse
//! plugin (`event.which === 1`) and routers such as page.js know a click of the left button.
//!
//! The values are what Chrome 160.0.8195.19, Firefox 162.0.1 and WebKit 27.2 say (wpt-results/lanes/cmds1/evidence/which/). Where they
//! differ, for an event that no button made, Crane says which button is down, as Chrome and WebKit do for a move: Firefox says 1 for each,
//! by which a page would take a mere move for one with the left button down.
const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const html = @import("html");
const runtime = @import("runtime");
const helpers = @import("edges_node_holders_helpers.zig");

const user_input = html.user_input;

fn expectSaid(page: helpers.Page, code: []const u8, expected: []const u8) !void {
    const said = try page.evaluate(code);
    defer testing.allocator.free(said);
    try testing.expectEqualStrings(expected, said);
}

fn eventsOfAPage() !void {
    const page = try helpers.Page.open();
    defer page.close();
    // `button` and one, whatever the dictionary's own `which` says.
    for ([_][]const u8{ "MouseEvent", "PointerEvent", "WheelEvent", "DragEvent" }) |interface| {
        const code = try std.fmt.allocPrint(testing.allocator, "[new {0s}('x'), ...[{{}}, {{ button: 0 }}, {{ button: 1 }}, {{ button: 2 }}, {{ button: 4 }}, {{ button: -1 }}, {{ buttons: 2 }}, {{ which: 7 }}, {{ which: 7, button: 2 }}].map(i => new {0s}('x', i))].map(e => e.which).join()", .{interface});
        defer testing.allocator.free(code);
        try expectSaid(page, code, "1,1,1,2,3,5,0,1,1,3");
        // A constructor that is called again and again is answered another way, by its words alone.
        const again = try std.fmt.allocPrint(testing.allocator, "[...new Set(Array.from({{ length: 40 }}, () => new {s}('x').which))].join()", .{interface});
        defer testing.allocator.free(again);
        try expectSaid(page, again, "1");
    }
    try expectSaid(page, "(() => { const e = document.createEvent('MouseEvents'); const seen = []; for (const button of [0, 1, 2]) { e.initMouseEvent('mousedown', true, true, window, 1, 0, 0, 0, 0, false, false, false, false, button, null); seen.push(e.which); } return seen.join(); })()", "1,2,3");
    try expectSaid(page, "(() => { let which; const b = document.createElement('button'); b.onclick = e => which = e.which; b.click(); return which; })()", "1");
    // An event of no mouse has what it is given (UIEventInit).
    try expectSaid(page, "[new UIEvent('x').which, new UIEvent('x', { which: 7 }).which, new FocusEvent('focus').which].join()", "0,7,0");
}

test "which of a mouse's event that a page makes is its button and one" {
    try helpers.onFreshThread(eventsOfAPage);
}

fn element(page: helpers.Page, selector: []const u8) !*runtime.Instance {
    const context = page.browser.current_context orelse return error.NoPage;
    const document = context.document_instance orelse return error.NoDocument;
    return (try dom.selector_matching.querySelector(document, selector)) orelse error.NoElement;
}

/// Each event of the user's at #a or #b, as "type:which".
const listen =
    \\document.body.innerHTML = '<div id=a>a</div><div id=b>b</div>';
    \\window.seen = [];
    \\window.said = () => seen.splice(0).join(' ');
    \\for (const type of ['pointerdown', 'mousedown', 'pointerup', 'mouseup', 'click', 'auxclick', 'dblclick', 'contextmenu', 'pointermove', 'mousemove', 'mouseover', 'mouseout', 'mouseenter', 'mouseleave', 'wheel'])
    \\  for (const e of [a, b]) e.addEventListener(type, e => seen.push(type + ':' + e.which));
;

fn eventsOfAUser() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(listen);
    const a = try element(page, "#a");
    const b = try element(page, "#b");
    var pointer: user_input.Pointer = .{};
    // No button is down: 0.
    user_input.pointerMove(&pointer, a, .{});
    try expectSaid(page, "said()", "mouseover:0 mouseenter:0 pointermove:0 mousemove:0");
    _ = user_input.wheel(&pointer, a, .{ .x = 0, .y = 1 }, .{});
    try expectSaid(page, "said()", "wheel:0");
    // The button that is pressed and released; between the two, the one that is down.
    pointer.click_count = 2;
    user_input.pointerDown(&pointer, 0, .{});
    try expectSaid(page, "said()", "pointerdown:1 mousedown:1");
    _ = user_input.wheel(&pointer, a, .{ .x = 0, .y = 1 }, .{});
    try expectSaid(page, "said()", "wheel:1");
    user_input.pointerUp(&pointer, 0, .{});
    try expectSaid(page, "said()", "pointerup:1 mouseup:1 click:1 dblclick:1");
    pointer.click_count = 1;
    inline for (.{ .{ 0, "1" }, .{ 1, "2" }, .{ 2, "3" } }) |case| {
        const button, const which = case;
        user_input.pointerMove(&pointer, a, .{});
        user_input.pointerDown(&pointer, button, .{});
        try page.run("said()");
        user_input.pointerMove(&pointer, b, .{});
        try expectSaid(page, "said()", "mouseout:" ++ which ++ " mouseleave:" ++ which ++ " mouseover:" ++ which ++ " mouseenter:" ++ which ++ " pointermove:0 mousemove:" ++ which);
        user_input.pointerUp(&pointer, button, .{});
        try expectSaid(page, "said()", "pointerup:" ++ which ++ " mouseup:" ++ which);
    }
    user_input.pointerDown(&pointer, 1, .{});
    user_input.pointerUp(&pointer, 1, .{});
    try expectSaid(page, "said()", "pointerdown:2 mousedown:2 pointerup:2 mouseup:2 auxclick:2");
    // The left one of two that are down, and the one that changes for the event of its change.
    user_input.pointerDown(&pointer, 2, .{});
    user_input.pointerDown(&pointer, 0, .{});
    try page.run("said()");
    user_input.pointerMove(&pointer, a, .{});
    try expectSaid(page, "said().split(' ').pop()", "mousemove:1");
    user_input.pointerUp(&pointer, 0, .{});
    try expectSaid(page, "said().split(' ').filter(s => s.startsWith('mouse')).join(' ')", "mouseup:1");
    user_input.pointerMove(&pointer, b, .{});
    try expectSaid(page, "said().split(' ').pop()", "mousemove:3");
    user_input.pointerUp(&pointer, 2, .{});
}

test "which of the user's mouse is the button that is pressed or released, and in a move the one that is down, or 0" {
    try helpers.onFreshThread(eventsOfAUser);
}

fn aKeyThatAPageMakes() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try expectSaid(page, "[{}, { keyCode: 13 }, { which: 13 }, { which: 13, keyCode: 13 }, { which: 97, keyCode: 65 }, { charCode: 97, keyCode: 97 }].map(i => new KeyboardEvent('keydown', i).which).join()", "0,13,13,13,97,97");
}

test "which of a key's event that a page makes with keyCode alone is that" {
    try helpers.onFreshThread(aKeyThatAPageMakes);
}
