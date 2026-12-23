//! Where an element is and how large, answered as direct members (lane bst598, GitHub #968): `offsetWidth`, `clientHeight`,
//! `getBoundingClientRect()`, `getClientRects()` and the others read a box, run no script and make no object but their answer, so
//! the binding has nothing to set up for them (src/webidl/codegen/direct_members.zig).
//!
//! One thing they may have to do first is more than a read: a document that declares a transition brings its style up to date
//! (CSSOM View's reads are of the style of now), and that starts the transition. Such a read is the generic callback's.
const std = @import("std");
const testing = std.testing;
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;
const counts = bind621_page.counts;
const loopOf = bind621_page.loopOf;

/// Each member, of an element that has a box and of one that is in no document.
const reads = [_][]const u8{
    "if (el.offsetWidth > 0) k++;",
    "if (el.offsetHeight > 0) k++;",
    "if (el.offsetTop > 0) k++;",
    "if (el.offsetLeft === 8) k++;",
    "if (el.offsetParent === doc.body) k++;",
    "if (el.clientWidth > 0) k++;",
    "if (el.clientHeight > 0) k++;",
    "if (el.clientTop === 0) k++;",
    "if (el.clientLeft === 0) k++;",
    "if (el.scrollWidth > 0) k++;",
    "if (el.scrollHeight > 0) k++;",
    "if (el.getBoundingClientRect() !== null) k++;",
    "if (el.getClientRects() !== null) k++;",
    "if (inner.offsetWidth === 0) k++;",
    "if (inner.offsetParent === null) k++;",
    "if (inner.clientHeight === 0) k++;",
    "if (inner.scrollHeight === 0) k++;",
    "if (inner.getBoundingClientRect() !== null) k++;",
    "if (inner.getClientRects() !== null) k++;",
};

fn expectDirect(fixture: *Fixture) !void {
    inline for (reads) |body| {
        errdefer std.debug.print("member: {s}\n", .{body});
        const direct = try fixture.counter("direct_member_calls");
        const entries = try fixture.bindingEntries();
        try fixture.expectOk(comptime loopOf(body));
        try testing.expectEqual(@as(i64, 100), try fixture.counter("direct_member_calls") - direct);
        try testing.expectEqual(@as(u64, 0), try fixture.bindingEntries() - entries);
    }
}

test "a box is read with no bracket around the read, with a transition declared too while no style has moved" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    // The first wrapper of an interface in a realm is made the long way.
    try fixture.expectOk("doc.body.getBoundingClientRect(); doc.body.getClientRects(); 'ok'");
    try expectDirect(&fixture);
    try fixture.expectOk("doc.head.append(Object.assign(doc.createElement('style'), { textContent: '.fade { transition: opacity 10s }' })); el.offsetWidth > 0 ? 'ok' : 'no box'");
    try expectDirect(&fixture);
}

/// What a page does to start a transition from a style that it has just set: it reads a box.
const forced =
    \\(() => {
    \\  const bad = [], start = (what, read) => {
    \\    const box = doc.body.appendChild(doc.createElement('div')); box.textContent = 'a'; box.style.opacity = '1'; getComputedStyle(box).opacity;
    \\    box.style.transition = 'none'; box.style.opacity = '0'; read(box); box.style.transition = 'opacity 10s'; box.style.opacity = '1';
    \\    const n = box.getAnimations().length; box.remove(); if (n !== 1) bad.push(what + ' started ' + n);
    \\  };
    \\  for (const name of ['offsetWidth', 'offsetHeight', 'offsetTop', 'offsetLeft', 'offsetParent', 'clientWidth', 'clientHeight', 'clientTop', 'clientLeft', 'scrollWidth', 'scrollHeight']) start(name, (box) => box[name]);
    \\  for (const name of ['getBoundingClientRect', 'getClientRects']) start(name, (box) => box[name]());
    \\  start('nothing', () => { }); return bad.join() === 'nothing started 0' ? 'ok' : bad.join('; ');
    \\})()
;

test "a read of a box brings the style up to date first: a transition starts from the style that it was read with" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    for (0..2) |_| try fixture.expectOk(forced);
}

test "a box is where its page puts it, through every change and in a frame, and an element that has none has no size" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\(() => {
        \\  const bad = [], is = (what, got, want) => { if (got !== want) bad.push(what + ': ' + got + ' for ' + want); };
        \\  const frame = doc.body.appendChild(doc.createElement('iframe')), other = frame.contentDocument; frame.style.cssText = 'width: 300px; height: 100px; border: 0';
        \\  other.body.innerHTML = '<div id=in style="margin-left: 20px">in</div>'; const there = other.getElementById('in');
        \\  for (const width of [100, 250, 40]) {
        \\    el.style.cssText = `width: ${width}px; height: 30px; border: 3px solid; overflow: hidden`; const rect = el.getBoundingClientRect(), [first, ...more] = el.getClientRects();
        \\    is('offsetWidth', el.offsetWidth, width + 6); is('offsetHeight', el.offsetHeight, 36); is('clientWidth', el.clientWidth, width); is('clientHeight', el.clientHeight, 30);
        \\    is('clientTop', el.clientTop, 3); is('clientLeft', el.clientLeft, 3); is('offsetLeft', el.offsetLeft, 8); is('offsetTop', el.offsetTop, rect.top); is('scrollWidth', el.scrollWidth >= width, true);
        \\    is('the rect', rect.width, width + 6); is('of its kind', rect instanceof DOMRect && rect !== el.getBoundingClientRect(), true); is('the first', first.width, width + 6); is('no more', more.length, 0);
        \\    is('a list each time', el.getClientRects() !== el.getClientRects(), true); is('the last below', el.nextElementSibling.offsetTop > el.offsetTop + 30, true);
        \\  }
        \\  is('in the frame', there.offsetWidth, 300 - 16 - 20); is('of the frame', there.getBoundingClientRect() instanceof frame.contentWindow.DOMRect, true); is('its parent', there.offsetParent, other.body);
        \\  is('by another realm', Element.prototype.getClientRects.call(there).length, 1); is('left', Element.prototype.getBoundingClientRect.call(there).left, 28);
        \\  el.style.display = 'none'; is('none', el.offsetWidth + el.clientHeight + el.getClientRects().length + el.getBoundingClientRect().width, 0); is('none has no parent', el.offsetParent, null); el.style.cssText = '';
        \\  is('text', (() => { const was = el.offsetHeight; el.append('long '.repeat(2000)); return el.offsetHeight > 2 * was; })(), true);
        \\  frame.remove(); is('gone', there.offsetWidth + there.getClientRects().length + there.getBoundingClientRect().width, 0);
        \\  for (const get of [() => Object.getOwnPropertyDescriptor(HTMLElement.prototype, 'offsetWidth').get.call({}), () => Element.prototype.getClientRects.call(doc), () => Element.prototype.getBoundingClientRect()]) {
        \\    let threw = null; try { get(); } catch (e) { threw = e; } is('a stranger', threw instanceof TypeError, true);
        \\  }
        \\  return bad.length === 0 ? 'ok' : bad.join('; ');
        \\})()
    );
    try fixture.collect();
    try fixture.expectOk("el.getBoundingClientRect().height === el.offsetHeight && el.getClientRects()[0].width === el.offsetWidth ? 'ok' : 'after a collection'");
}
