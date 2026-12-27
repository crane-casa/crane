//! contextmenu (GitHub #996): a page asks for its own menu by it, and Crane sent none.
//!
//! What sends it, and to what, is Chrome for Testing 160.0.8195.19's and Firefox 162.0's,
//! asked over CDP and BiDi on Linux and on a Mac (wpt-results/lanes/str652/996-evidence/
//! labels-macos.txt, popmenu.txt; 998-evidence/labels.txt, labels2.txt), but where a test
//! says that it is not.

const std = @import("std");
const testing = std.testing;
const builtin = @import("builtin");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const html = @import("html");
const helpers = @import("edges_node_holders_helpers.zig");

const user_input = html.user_input;
const Weak = user_input.Weak;
const on_mac = builtin.os.tag == .macos;

fn documentOf(page: helpers.Page) *runtime.Instance {
    return page.browser.current_context.?.document_instance.?;
}

fn byId(page: helpers.Page, id: []const u8) !*runtime.Instance {
    return (try interfaces.Document.call_getElementById(documentOf(page), runtime.DOMString.initInterned(id))) orelse error.NoElement;
}

const setup =
    \\document.body.innerHTML = `<style>* { margin: 0; padding: 0; border: 0 } body > * { position: absolute; left: 0; width: 100px; height: 40px }
    \\#pop, #dialog { position: fixed; inset: auto; left: 200px; top: 0 }</style>
    \\<div id=plain style="top: 0">plain</div> <input id=field style="top: 50px"> <button id=off disabled style="top: 100px">off</button> <div id=other style="top: 150px">other</div>
    \\<div id=pop popover>pop</div><dialog id=dialog closedby=any>dialog</dialog>`;
    \\globalThis.said = [];
    \\globalThis.record = (w, before = '') => {
    \\  const say = e => {
    \\    let s = before + e.type + ' ' + (e.target.id || e.target.nodeName);
    \\    if (e.clientX !== undefined) s += ' ' + e.clientX + ',' + e.clientY + ' b' + e.button + '/' + e.buttons + ' d' + e.detail;
    \\    if (e.pointerType !== undefined) s += ' ' + (e.pointerType || 'no type') + ' ' + e.pointerId;
    \\    for (const key of ['ctrl', 'shift', 'alt', 'meta']) if (e[key + 'Key']) s += ' ' + key;
    \\    if (!e.isTrusted) s += ' untrusted';
    \\    if (e.type === 'contextmenu' && !(e.bubbles && e.cancelable && e.composed && e.view === w && e.relatedTarget === null)) s += ' and not as a contextmenu is';
    \\    if (/^(click|auxclick|contextmenu)$/.test(e.type) && !(e.width === 1 && e.height === 1 && e.pressure === 0 && !e.isPrimary)) s += ' with what is a pointer event\'s own';
    \\    said.push(s);
    \\  };
    \\  for (const type of ['pointerdown', 'mousedown', 'focus', 'contextmenu', 'pointerup', 'mouseup', 'click', 'auxclick', 'keydown', 'keyup']) w.addEventListener(type, say, true);
    \\};
    \\record(window);
    \\globalThis.heard = () => said.splice(0).join('\n');
;

fn expectHeard(page: helpers.Page, expected: []const u8) !void {
    const got = try page.evaluate("heard()");
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(expected, got);
}

/// Press and let go of `button` on `id`, 5 px right of its centre and 4 px below it.
fn click(page: helpers.Page, pointer: *user_input.Pointer, id: []const u8, button: u3, modifiers: user_input.Modifiers) !void {
    const element = try byId(page, id);
    pointer.place(.{ .origin = Weak.of(element), .x = 5, .y = 4 });
    user_input.pointerMove(pointer, element, modifiers);
    user_input.pointerDown(pointer, button, modifiers);
    user_input.pointerUp(pointer, button, modifiers);
}

fn byTheSecondButton() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(setup);
    var mouse: user_input.Pointer = .{};
    const Case = struct { before: []const u8 = "", on: []const u8, modifiers: user_input.Modifiers = .{}, hears: []const u8 };
    for ([_]Case{
        .{
            .on = "field",
            .modifiers = .{ .alt = true },
            .hears =
            \\pointerdown field 55,74 b2/2 d0 mouse 1 alt
            \\mousedown field 55,74 b2/2 d1 alt
            \\focus field
            \\contextmenu field 55,74 b2/2 d0 mouse 1 alt
            \\pointerup field 55,74 b2/0 d0 mouse 1 alt
            \\mouseup field 55,74 b2/0 d1 alt
            \\auxclick field 55,74 b2/0 d1 mouse 1 alt
            ,
        },
        // "Calling preventDefault during a pointer event MUST NOT have an effect on
        // whether click, auxclick, or contextmenu are fired or not" (Pointer Events 4, 10).
        .{
            .before = "addEventListener('pointerdown', e => e.preventDefault(), { once: true })",
            .on = "plain",
            .hears =
            \\pointerdown plain 55,24 b2/2 d0 mouse 1
            \\contextmenu plain 55,24 b2/2 d0 mouse 1
            \\pointerup plain 55,24 b2/0 d0 mouse 1
            \\auxclick plain 55,24 b2/0 d1 mouse 1
            ,
        },
        .{
            .before = "addEventListener('mousedown', e => e.preventDefault(), { once: true })",
            .on = "plain",
            .hears =
            \\pointerdown plain 55,24 b2/2 d0 mouse 1
            \\mousedown plain 55,24 b2/2 d1
            \\contextmenu plain 55,24 b2/2 d0 mouse 1
            \\pointerup plain 55,24 b2/0 d0 mouse 1
            \\mouseup plain 55,24 b2/0 d1
            \\auxclick plain 55,24 b2/0 d1 mouse 1
            ,
        },
        // It is no click, so a disabled control does not hold it back, nor the auxclick
        // behind it (HTML 4.10.18.5; Chrome 160 and WebKit 27.2. Firefox 162 sends such a
        // control neither). The press itself is held back in all three (GitHub #1721).
        .{
            .on = "off",
            .hears =
            \\pointerdown off 55,124 b2/2 d0 mouse 1
            \\contextmenu off 55,124 b2/2 d0 mouse 1
            \\pointerup off 55,124 b2/0 d0 mouse 1
            \\auxclick off 55,124 b2/0 d1 mouse 1
            ,
        },
        // "If event is a contextmenu event ... then let target be the target of userEvent",
        // the pointerdown (Pointer Events 4, 3.3.12.3; Firefox. Chrome sends it to the
        // element that has captured the pointer since).
        .{
            .before = "plain.addEventListener('pointerdown', e => other.setPointerCapture(e.pointerId), { once: true })",
            .on = "plain",
            .hears =
            \\pointerdown plain 55,24 b2/2 d0 mouse 1
            \\mousedown plain 55,24 b2/2 d1
            \\contextmenu plain 55,24 b2/2 d0 mouse 1
            \\pointerup other 55,24 b2/0 d0 mouse 1
            \\mouseup other 55,24 b2/0 d1
            \\auxclick other 55,24 b2/0 d1 mouse 1
            ,
        },
    }) |case| {
        errdefer std.debug.print("{s} on {s}\n", .{ case.before, case.on });
        if (case.before.len != 0) try page.run(case.before);
        try click(page, &mouse, case.on, 2, case.modifiers);
        try expectHeard(page, case.hears);
    }
}

test "the second button asks for the menu of what it is pressed on, once the press is heard" {
    try helpers.onFreshThread(byTheSecondButton);
}

fn besideTheFirstButton() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(setup);
    const plain = try byId(page, "plain");
    var mouse: user_input.Pointer = .{};
    mouse.place(.{ .origin = Weak.of(plain), .x = 5, .y = 4 });
    user_input.pointerMove(&mouse, plain, .{});
    user_input.pointerDown(&mouse, 0, .{});
    try page.run("heard()");
    user_input.pointerDown(&mouse, 2, .{});
    try expectHeard(page,
        \\mousedown plain 55,24 b2/3 d1
        \\contextmenu plain 55,24 b2/3 d0 mouse 1
    );
}

test "the second button asks for a menu while the first is down" {
    try helpers.onFreshThread(besideTheFirstButton);
}

fn ofWhatIsGone() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(setup);
    try page.run("plain.addEventListener('mousedown', () => { plain.remove(); collectNow(); })");
    const plain = try byId(page, "plain");
    var mouse: user_input.Pointer = .{};
    mouse.place(.{ .origin = Weak.of(plain), .x = 5, .y = 4 });
    user_input.pointerMove(&mouse, plain, .{});
    user_input.pointerDown(&mouse, 2, .{});
    // The element that it was taken from: the place was the element's, so it says nothing
    // now. A client's is a point, and what is there hears of it, as in the browsers.
    const got = try page.evaluate("said.map(l => l.split(' ').slice(0, 2).join(' ')).join(', ')");
    defer testing.allocator.free(got);
    try testing.expectEqualStrings("pointerdown plain, mousedown plain, contextmenu BODY", got);
}

test "where a listener of the press takes the element away, what is under the mouse then is asked" {
    try helpers.onFreshThread(ofWhatIsGone);
}

fn byControlAndTheFirstButton() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(setup);
    var mouse: user_input.Pointer = .{};
    try click(page, &mouse, "plain", 0, .{ .ctrl = true });
    try expectHeard(page, if (on_mac)
        \\pointerdown plain 55,24 b0/1 d0 mouse 1 ctrl
        \\mousedown plain 55,24 b0/1 d1 ctrl
        \\contextmenu plain 55,24 b0/1 d0 mouse 1 ctrl
        \\pointerup plain 55,24 b0/0 d0 mouse 1 ctrl
        \\mouseup plain 55,24 b0/0 d1 ctrl
    else
        \\pointerdown plain 55,24 b0/1 d0 mouse 1 ctrl
        \\mousedown plain 55,24 b0/1 d1 ctrl
        \\pointerup plain 55,24 b0/0 d0 mouse 1 ctrl
        \\mouseup plain 55,24 b0/0 d1 ctrl
        \\click plain 55,24 b0/0 d1 mouse 1 ctrl
    );
}

test "Control and the first button ask for a menu on a Mac, and are a click elsewhere" {
    try helpers.onFreshThread(byControlAndTheFirstButton);
}

fn byAKey() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(setup);
    var keyboard: user_input.Keyboard = .{};
    const menu: user_input.Key = .{ .key = "ContextMenu", .code = "ContextMenu", .key_code = 93 };
    const f10: user_input.Key = .{ .key = "F10", .code = "F10", .key_code = 121 };
    const Case = struct { before: []const u8, key: user_input.Key, modifiers: user_input.Modifiers = .{}, hears: []const u8 };
    // No pointer sends it, so it has the pointerId and the pointerType of none (Pointer
    // Events 4, 3.3.12.1), where Chrome gives it the mouse's. Its place is the middle of the
    // element, and with no focus the corner of the page, as in Chrome, for a page puts its
    // menu there. It has no key pressed: Shift would ask for the browser's own menu.
    for ([_]Case{
        .{ .before = "field.focus()", .key = menu, .hears = "keydown field\ncontextmenu field 50,70 b-1/0 d0 no type -1\nkeyup field" },
        .{ .before = "field.focus()", .key = menu, .modifiers = .{ .ctrl = true }, .hears = "keydown field ctrl\nkeyup field ctrl" },
        .{ .before = "field.focus()", .key = f10, .hears = "keydown field\nkeyup field" },
        .{ .before = "field.focus()", .key = f10, .modifiers = .{ .shift = true }, .hears = if (on_mac) "keydown field shift\nkeyup field shift" else "keydown field shift\ncontextmenu field 50,70 b-1/0 d0 no type -1\nkeyup field shift" },
        .{ .before = "field.addEventListener('keydown', e => e.preventDefault(), { once: true })", .key = menu, .hears = "keydown field\nkeyup field" },
        .{ .before = "field.blur()", .key = menu, .hears = "keydown BODY\ncontextmenu plain 1,1 b-1/0 d0 no type -1\nkeyup BODY" },
    }) |case| {
        errdefer std.debug.print("{s}, then {s}\n", .{ case.before, case.key.key });
        try page.run(case.before);
        try page.run("heard()");
        user_input.keyDown(&keyboard, documentOf(page), case.key, case.modifiers);
        user_input.keyUp(&keyboard, documentOf(page), case.key, case.modifiers);
        try expectHeard(page, case.hears);
    }
}

test "the key for it, and Shift and F10 but on a Mac, ask for the menu of what has the focus" {
    try helpers.onFreshThread(byAKey);
}

fn inAFrame() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(setup);
    try page.run(
        \\const frame = document.createElement('iframe');
        \\frame.id = 'frame';
        \\frame.style = 'left: 30px; top: 200px; width: 300px; height: 100px';
        \\frame.srcdoc = '<!doctype html><style>* { margin: 0; padding: 0; border: 0 } button { width: 50px; height: 20px }</style><button id=inner>inner</button>';
        \\document.body.append(frame);
    );
    try page.settle();
    try page.run("record(frame.contentWindow, 'in the frame ')");
    const frame = try byId(page, "frame");
    var mouse: user_input.Pointer = .{};
    // 10 px from the corner of the frame, whose middle is at 150,50.
    const at: user_input.Position = .{ .origin = Weak.of(frame), .x = -140, .y = -40 };
    mouse.place(at);
    user_input.pointerMove(&mouse, user_input.hitTest(frame, at.x, at.y), .{});
    user_input.pointerDown(&mouse, 2, .{});
    user_input.pointerUp(&mouse, 2, .{});
    var keyboard: user_input.Keyboard = .{};
    const menu: user_input.Key = .{ .key = "ContextMenu", .code = "ContextMenu", .key_code = 93 };
    user_input.keyDown(&keyboard, documentOf(page), menu, .{});
    user_input.keyUp(&keyboard, documentOf(page), menu, .{});
    const got = try page.evaluate("said.filter(l => /contextmenu/.test(l)).join('\\n')");
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(
        \\in the frame contextmenu inner 10,10 b2/2 d0 mouse 1
        \\in the frame contextmenu inner 25,10 b-1/0 d0 no type -1
    , got);
}

test "a page in a frame is asked for its own menu, at the place as it sees it" {
    try helpers.onFreshThread(inAFrame);
}

/// HTML's light dismiss runs for each pointerup (6.12.2, 4.11.5), and would take away the
/// menu that contextmenu has opened, as it does in Firefox 162. In Chrome 160 a press of the
/// first button alone dismisses anything (docs/deviations.md).
fn theMenuStays() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(setup);
    try page.run(
        \\globalThis.opens = null;
        \\addEventListener('contextmenu', e => { e.preventDefault(); if (opens) opens(); });
        \\globalThis.open = () => [pop, dialog].filter(e => e.matches(':popover-open') || e.open).map(e => e.id).join() || 'none';
        \\globalThis.close = () => { opens = null; if (pop.matches(':popover-open')) pop.hidePopover(); dialog.close(); };
    );
    var mouse: user_input.Pointer = .{};
    const Case = struct { before: []const u8, button: u3, leaves: []const u8 };
    for ([_]Case{
        .{ .before = "opens = () => pop.showPopover()", .button = 2, .leaves = "pop" },
        // Another row is asked for its menu while the first one's is open.
        .{ .before = "opens = () => pop.togglePopover(true); pop.showPopover()", .button = 2, .leaves = "pop" },
        .{ .before = "opens = () => dialog.show()", .button = 2, .leaves = "dialog" },
        .{ .before = "opens = () => dialog.showModal()", .button = 2, .leaves = "dialog" },
        .{ .before = "pop.showPopover()", .button = 1, .leaves = "pop" },
        .{ .before = "pop.showPopover()", .button = 0, .leaves = "none" },
        .{ .before = "dialog.show()", .button = 0, .leaves = "none" },
    }) |case| {
        errdefer std.debug.print("{s}, then button {d}\n", .{ case.before, case.button });
        try page.run("close()");
        try page.run(case.before);
        try click(page, &mouse, "other", case.button, .{});
        const got = try page.evaluate("open()");
        defer testing.allocator.free(got);
        try testing.expectEqualStrings(case.leaves, got);
    }
}

test "the menu that contextmenu opens is there when the button has gone up" {
    try helpers.onFreshThread(theMenuStays);
}
