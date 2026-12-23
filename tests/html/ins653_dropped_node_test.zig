//! Lane ins653 (GitHub #653): a node that a DOM algorithm makes for itself and drops - the fragment "converting nodes into
//! a node" holds the nodes of `append(a, b)` in - is torn down there, and is never handed to the agent's teardown queue,
//! which would only be asked for it back. A live range that was in one of the nodes is in that fragment afterwards ("remove"
//! step 4), and script asks the range for it: such a fragment lives for as long as the range is there.
const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const engine = @import("engine");
const give_up = @import("give_up");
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
    // The count counts: a tree script drops is the queue's when a node of it has more to end than its storage, here a
    // listener. (A lone node and a small tree go with their last wrapper, and never see the queue:
    // DeferredTeardown.books.freed_lone.)
    try fixture.expectOk("box.append(doc.createElement('u')); box.lastChild.append('text'); box.lastChild.onclick = () => {}; box.lastChild.remove(); 'ok'");
    try fixture.collect();
    try testing.expect(queue.books.queued > before);
}

/// Each member that puts several nodes into a fragment, on a `box` that has two children.
const members = [_][]const u8{
    "box.append(a, b)",
    "box.prepend(a, b)",
    "box.lastChild.before(a, b)",
    "box.firstChild.after(a, b)",
    "box.lastChild.replaceWith(a, b)",
    "box.replaceChildren(a, b)",
};

test "a range that was in one of several nodes is in the fragment they came in, which script can have from it" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk("globalThis.box = el.appendChild(doc.createElement('p')); globalThis.ranges = []; 'ok'");
    inline for (members) |member| try fixture.expectOk("box.replaceChildren(doc.createElement('u'), doc.createElement('u'));" ++
        "{ const a = doc.createElement('b'), b = doc.createElement('i'), range = doc.createRange(); a.append('text'); range.selectNodeContents(a); ranges.push(range); " ++ member ++ "; if (!a.isConnected) throw 0; } 'ok'");
    // What was freed in the meantime would be another node by now.
    try fixture.expectOk("for (let i = 0; i < 200; i++) doc.createDocumentFragment(); 'ok'");
    try fixture.collect();
    try fixture.expectOk(
        \\ranges.map((range) => {
        \\  const f = range.startContainer;
        \\  return f.nodeType === 11 && range.endContainer === f && range.collapsed && range.startOffset === 0 && !f.firstChild && !f.parentNode && f.ownerDocument === doc
        \\    && f.appendChild(doc.createElement('u')).parentNode === f;
        \\}).join() === 'true,true,true,true,true,true' ? 'ok' : 'another container'
    );
}

test "the fragment a range is in goes when the range has left it, or is gone" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    const scope = fixture.browser.scope;
    try fixture.expectOk("globalThis.box = el.appendChild(doc.createElement('p')); globalThis.away = doc.createRange(); 'ok'");
    try settle(&fixture);
    const live = dom.instance_bridge.entryCount(scope);
    // Nobody asks for the container: one range that goes elsewhere, and ranges that script drops.
    try fixture.expectOk("for (let i = 0; i < 50; i++) { const a = doc.createElement('b'), b = doc.createElement('i'); a.append('text'); away.selectNodeContents(a); box.append(a, b); away.selectNodeContents(doc.body); box.replaceChildren(); } 'ok'");
    try fixture.expectOk("for (let i = 0; i < 50; i++) { const a = doc.createElement('b'), b = doc.createElement('i'); a.append('text'); doc.createRange().selectNodeContents(a); box.append(a, b); box.replaceChildren(); } 'ok'");
    try settle(&fixture);
    try testing.expectEqual(live, dom.instance_bridge.entryCount(scope));
}

/// What script has dropped is collected, and the trees that leaves garbage are torn down.
fn settle(fixture: *Fixture) !void {
    const queue = engine.deferredTeardownOf(fixture.browser.getAgent().?).?;
    try fixture.collect();
    const deadline = give_up.Deadline.default();
    while (true) {
        _ = try fixture.browser.runEventLoopBlocking(20);
        if (queue.isEmpty()) return;
        if (deadline.expired()) return error.TestConditionNeverCame;
    }
}
