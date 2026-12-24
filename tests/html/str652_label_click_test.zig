//! What a click on a label gives its control (GitHub #998): the focus, and then a
//! click that is the user's where the label's is, at the same place, with the same
//! keys, of the same pointer. The control had a click of nobody's at 0,0, and the
//! focus from the press on, whatever button was pressed.
//!
//! The rows are Chrome for Testing 160.0.8195.19's, asked over CDP. Firefox 162 sends
//! the same clicks, but none for a click with a modifier key
//! (wpt-results/lanes/str652/998-evidence/labels.txt, labels2.txt).

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const html = @import("html");
const helpers = @import("edges_node_holders_helpers.zig");

const user_input = html.user_input;
const Weak = user_input.Weak;

fn byId(page: helpers.Page, id: []const u8) !*runtime.Instance {
    const document = page.browser.current_context.?.document_instance.?;
    return (try interfaces.Document.call_getElementById(document, runtime.DOMString.initInterned(id))) orelse error.NoElement;
}

/// The labels stand one above the other, 40 px each, and their controls beside them.
const setup =
    \\document.body.innerHTML = `<style>* { margin: 0; padding: 0; border: 0 } #labels > * { position: absolute; left: 0; width: 100px; height: 40px } #controls { position: absolute; left: 200px; top: 0 }</style>
    \\<div id=labels><label id=lcheck for=check style="top: 0">check</label> <label id=ltext for=text style="top: 50px">text</label> <label id=loff for=off style="top: 100px">off</label>
    \\<label id=lwrap style="top: 150px"><b id=bold style="display: block; height: 20px">bold</b><input type=checkbox id=wrapped></label> <label id=lnone style="top: 200px">none</label>
    \\<div id=outer tabindex=-1 style="top: 250px"><label id=lin for=check style="display: block; height: 40px">inside</label></div> <label id=ltab for=check tabindex=0 style="top: 300px">tab</label></div>
    \\<div id=controls><input type=checkbox id=check><input id=text><input type=checkbox id=off disabled></div>`;
    \\globalThis.said = [];
    \\const say = e => {
    \\  let s = e.type + ' ' + e.target.id;
    \\  if (e instanceof PointerEvent) s += ' ' + e.clientX + ',' + e.clientY + ' d' + e.detail + ' ' + (e.pointerType || 'no type') + ' ' + e.pointerId;
    \\  for (const key of ['ctrl', 'shift', 'alt', 'meta']) if (e[key + 'Key']) s += ' ' + key;
    \\  if (!e.isTrusted) s += ' untrusted';
    \\  if (e.type === 'click' && !(e.bubbles && e.cancelable && e.composed && e.view === window && e.button === 0 && e.buttons === 0)) s += ' and not as a click is';
    \\  if (e.isTrusted && e.type === 'click' && (e.screenX - screenX !== e.clientX || e.screenY - screenY - outerHeight + innerHeight !== e.clientY)) s += ' at another place on the screen';
    \\  said.push(s);
    \\};
    \\for (const type of ['mousedown', 'focus', 'blur', 'click', 'auxclick', 'input', 'change']) addEventListener(type, say, true);
    \\globalThis.heard = () => { const all = said.splice(0).join('\n'); document.activeElement.blur(); said.length = 0; return all; };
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

fn byTheUser() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(setup);
    var mouse: user_input.Pointer = .{};
    const cases = [_]struct { []const u8, u3, user_input.Modifiers, []const u8 }{
        .{
            "lcheck", 0, .{},
            \\mousedown lcheck
            \\click lcheck 55,24 d1 mouse 1
            \\focus check
            \\click check 55,24 d1 mouse 1
            \\input check
            \\change check
        },
        .{
            // Not Control: with it the first button asks for a menu on a Mac (#996).
            "ltext", 0, .{ .shift = true, .alt = true },
            \\mousedown ltext shift alt
            \\click ltext 55,74 d1 mouse 1 shift alt
            \\focus text
            \\click text 55,74 d1 mouse 1 shift alt
        },
        // The element in the label that is pressed is not its control.
        .{
            "bold", 0, .{ .alt = true },
            \\mousedown bold alt
            \\click bold 55,164 d1 mouse 1 alt
            \\focus wrapped
            \\click wrapped 55,164 d1 mouse 1 alt
            \\input wrapped
            \\change wrapped
        },
        // A disabled control gets neither, and a label of nothing gives nothing.
        .{ "loff", 0, .{}, "mousedown loff\nclick loff 55,124 d1 mouse 1" },
        .{ "lnone", 0, .{}, "mousedown lnone\nclick lnone 55,224 d1 mouse 1" },
        // No other button is a click, and its press moves no focus to the control.
        .{ "lcheck", 1, .{}, "mousedown lcheck\nauxclick lcheck 55,24 d1 mouse 1" },
        .{ "lcheck", 2, .{}, "mousedown lcheck\nauxclick lcheck 55,24 d1 mouse 1" },
        // What is around the label has the focus from the press on, where it can.
        .{
            "lin", 0, .{},
            \\mousedown lin
            \\focus outer
            \\click lin 55,274 d1 mouse 1
            \\blur outer
            \\focus check
            \\click check 55,274 d1 mouse 1
            \\input check
            \\change check
        },
        .{
            "ltab", 0, .{},
            \\mousedown ltab
            \\focus ltab
            \\click ltab 55,324 d1 mouse 1
            \\blur ltab
            \\focus check
            \\click check 55,324 d1 mouse 1
            \\input check
            \\change check
        },
    };
    for (cases) |case| {
        errdefer std.debug.print("a click of button {d} on {s}\n", .{ case[1], case[0] });
        try click(page, &mouse, case[0], case[1], case[2]);
        try expectHeard(page, case[3]);
    }
    // The second click of two.
    mouse.click_count = 2;
    try click(page, &mouse, "lcheck", 0, .{});
    mouse.click_count = 1;
    try expectHeard(page,
        \\mousedown lcheck
        \\click lcheck 55,24 d2 mouse 1
        \\focus check
        \\click check 55,24 d2 mouse 1
        \\input check
        \\change check
    );
}

test "the user's click on a label gives its control the focus, and a click of the user's at the same place" {
    try helpers.onFreshThread(byTheUser);
}

fn ofTheFieldInUse() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(setup);
    try page.run("text.focus()");
    var keyboard: user_input.Keyboard = .{};
    const document = page.browser.current_context.?.document_instance.?;
    const key: user_input.Key = .{ .key = "a", .code = "KeyA", .key_code = 65, .text = "a" };
    user_input.keyDown(&keyboard, document, key, .{});
    user_input.keyUp(&keyboard, document, key, .{});
    try page.run("said.length = 0");
    var mouse: user_input.Pointer = .{};
    try click(page, &mouse, "ltext", 0, .{});
    try expectHeard(page,
        \\mousedown ltext
        \\change text
        \\blur text
        \\click ltext 55,74 d1 mouse 1
        \\focus text
        \\click text 55,74 d1 mouse 1
    );
}

test "a press on the label of the field in use takes the focus from it, and the click gives it back" {
    try helpers.onFreshThread(ofTheFieldInUse);
}

fn byAFinger() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(setup);
    const label = try byId(page, "lcheck");
    var finger: user_input.Pointer = .{ .pointer_id = 7, .pointer_type = .touch };
    finger.touch_hit = Weak.of(label);
    finger.place(.{ .origin = Weak.of(label), .x = 5, .y = 4 });
    finger.touch_change = .pressed;
    user_input.touchFrame(&.{&finger}, .{});
    finger.touch_change = .released;
    user_input.touchFrame(&.{&finger}, .{});
    try expectHeard(page,
        \\mousedown lcheck
        \\click lcheck 55,24 d1 touch 7
        \\focus check
        \\click check 55,24 d1 touch 7
        \\input check
        \\change check
    );
}

test "a tap on a label gives its control the finger's click" {
    try helpers.onFreshThread(byAFinger);
}

fn byAScript() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(setup);
    // An element's own click() is of no pointer: Pointer Events 4, 3.3.12.1.
    try page.run("lcheck.click()");
    try expectHeard(page,
        \\click lcheck 0,0 d0 no type -1 untrusted
        \\focus check
        \\click check 0,0 d0 no type -1 untrusted
        \\input check
        \\change check
    );
    // Its event is nobody's once the label's listeners have had it, and the collector may
    // have it before the control's click.
    try page.run("check.addEventListener('focus', () => collectNow(), { once: true }); lcheck.click()");
    try expectHeard(page,
        \\click lcheck 0,0 d0 no type -1 untrusted
        \\focus check
        \\click check 0,0 d0 no type -1 untrusted
        \\input check
        \\change check
    );
    try page.run("lcheck.dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true, clientX: 5, clientY: 6, ctrlKey: true, detail: 3 }))");
    try page.run("said[0] = 'the event'");
    try expectHeard(page,
        \\the event
        \\focus check
        \\click check 5,6 d0 no type -1 ctrl untrusted
        \\input check
        \\change check
    );
    try page.run("lcheck.dispatchEvent(new PointerEvent('click', { bubbles: true, cancelable: true, clientX: 5, clientY: 6, metaKey: true, detail: 3, pointerId: 9, pointerType: 'pen' }))");
    try page.run("said[0] = 'the event'");
    try expectHeard(page,
        \\the event
        \\focus check
        \\click check 5,6 d3 pen 9 meta untrusted
        \\input check
        \\change check
    );
}

test "a script's click on a label gives its control a script's click, with what the event says" {
    try helpers.onFreshThread(byAScript);
}

fn fromItsOwnListener() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(setup);
    try page.run("check.addEventListener('click', () => { lcheck.click(); check.click(); }, { once: true })");
    var mouse: user_input.Pointer = .{};
    try click(page, &mouse, "lcheck", 0, .{});
    try expectHeard(page,
        \\mousedown lcheck
        \\click lcheck 55,24 d1 mouse 1
        \\focus check
        \\click check 55,24 d1 mouse 1
        \\click lcheck 0,0 d0 no type -1 untrusted
        \\input check
        \\change check
    );
    try page.run("if (!check.checked) throw Error('the control was clicked more than once')");
}

test "a control whose click clicks its label, or itself, is clicked once" {
    try helpers.onFreshThread(fromItsOwnListener);
}

/// Chrome 160 and Firefox 162 focus the first field of the host. What a label is for
/// matters to its own focus() alone.
fn inATreeThatDelegates() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.body.innerHTML = '<div id=host></div><dialog id=dialog><label autofocus for=late>label</label><input id=early><input id=late></dialog>';
        \\dialog.showModal();
        \\if (document.activeElement !== early) throw Error('the dialog gives the focus to ' + document.activeElement.id);
        \\dialog.close();
        \\globalThis.root = host.attachShadow({ mode: 'open', delegatesFocus: true });
        \\root.innerHTML = '<label for=second style="display: block; height: 10px">label</label><p style="height: 10px">text</p><input id=first><input id=second>';
        \\host.focus();
        \\if (root.activeElement !== root.getElementById('first')) throw Error('the host gives the focus to ' + (root.activeElement && root.activeElement.id));
        \\host.blur();
        \\root.querySelector('label').focus();
        \\if (root.activeElement !== root.getElementById('second')) throw Error('the label gives the focus to ' + (root.activeElement && root.activeElement.id));
        \\host.blur();
    );
    const host = try byId(page, "host");
    var mouse: user_input.Pointer = .{};
    mouse.place(.{ .origin = Weak.of(host), .x = 0, .y = 0 });
    user_input.pointerMove(&mouse, host, .{});
    user_input.pointerDown(&mouse, 0, .{});
    user_input.pointerUp(&mouse, 0, .{});
    try page.run("if (root.activeElement !== root.getElementById('first')) throw Error('a press in the host gives the focus to ' + (root.activeElement && root.activeElement.id))");
}

test "a host that delegates its focus, and a dialog, give it to the first field, whatever a label before it is for" {
    try helpers.onFreshThread(inATreeThatDelegates);
}
