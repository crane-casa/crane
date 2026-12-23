//! Lane ins653 (GitHub #653): a node that a DOM algorithm makes for itself and drops - the fragment "converting nodes into
//! a node" holds the nodes of `append(a, b)` in - is torn down there, and is never handed to the agent's teardown queue,
//! which would only be asked for it back.
const std = @import("std");
const testing = std.testing;
const engine = @import("engine");
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;

test "a node that its maker drops goes at once, and the teardown queue never hears of it" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    const queue = engine.deferredTeardownOf(fixture.browser.getAgent().?).?;
    try fixture.expectOk("globalThis.box = el.appendChild(doc.createElement('p')); globalThis.a = doc.createElement('b'); globalThis.b = doc.createElement('i'); 'ok'");
    const before = queue.books.queued;
    // Every one of these converts its nodes into one.
    try fixture.expectOk("box.append(a, b); box.prepend(b, a); box.replaceChildren(a, b); a.before(b, a); b.after(a, b); a.replaceWith(a, b); box.childNodes.length === 2 && a.nextSibling === b ? 'ok' : box.innerHTML");
    try testing.expectEqual(before, queue.books.queued);
    // The count counts: a tree script drops is the queue's. (A lone node goes with its wrapper, and never sees the queue:
    // DeferredTeardown.books.freed_lone.)
    try fixture.expectOk("box.append(doc.createElement('u')); box.lastChild.append('text'); box.lastChild.remove(); 'ok'");
    try fixture.collect();
    try testing.expect(queue.books.queued > before);
}
