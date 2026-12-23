//! Lane evt657 round 12 (GitHub #657): a dispatch visits the targets of its
//! path that have a listener.
//!
//! Most targets on an event's path have none: of an element ten deep in a
//! page, two divs and the document, say. DOM 2.9 "dispatch" steps 6.13 and
//! 6.14 invoke every item of the path twice, and "invoke" does nothing for an
//! item whose target has no listener but steps 1 to 5, which set the event's
//! target and relatedTarget for a listener to read. So a target with no
//! listener list is passed by, and the event ends with what its last visit
//! would have set.
//!
//! The first test counts the visits (DispatchCounts, Debug builds). The others
//! pin what a pass that skips could get wrong: a listener that a callback adds
//! further along the path, and the target and relatedTarget of an event whose
//! last visits were skipped.

const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const dom = @import("dom");
const fixture = @import("evt657_page.zig");

const DispatchCounts = dom.event_listener_list.DispatchCounts;

/// `<target>.dispatchEvent(<event>)` calls `calls` listeners, and reads
/// `reads` listener lists for that.
fn expectVisits(page: *fixture.Page, comptime dispatch: []const u8, comptime calls: []const u8, reads: u64) !void {
    const reads_before = DispatchCounts.read(page.browser, .list_reads);
    const listless_before = DispatchCounts.read(page.browser, .listless_visits);
    try fixture.expect(page.realm, "n = 0; " ++ dispatch ++ "; String(n)", calls);
    if (builtin.mode != .debug) return;
    errdefer std.debug.print("dispatch: {s}\n", .{dispatch});
    try testing.expectEqual(listless_before, DispatchCounts.read(page.browser, .listless_visits));
    try testing.expectEqual(reads_before + reads, DispatchCounts.read(page.browser, .list_reads));
}

/// Ten divs in the body, `deep` the innermost: 14 items on its path, with the
/// body, the html element, the document and the window.
const deep_tree =
    \\globalThis.n = 0;
    \\globalThis.count = () => { n++; };
    \\globalThis.nodes = [];
    \\let node = document.body;
    \\for (let d = 0; d < 10; d++) nodes.push(node = node.appendChild(document.createElement('div')));
    \\globalThis.deep = node;
    \\globalThis.ping = (init) => new Event('ping', init);
    \\'ok'
;

test "evt657 r12: a dispatch visits the targets of its path that have a listener, and no other" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.ok(page.realm, deep_tree);
    // Nobody on the path has a listener: nothing is visited.
    try expectVisits(&page, "deep.dispatchEvent(ping({ bubbles: true }))", "0", 0);
    try expectVisits(&page, "deep.dispatchEvent(ping())", "0", 0);
    // One has: it is visited in each pass.
    try fixture.ok(page.realm, "nodes[4].addEventListener('ping', count); 'ok'");
    try expectVisits(&page, "deep.dispatchEvent(ping({ bubbles: true }))", "1", 2);
    // An event that does not bubble visits it in the capturing pass alone.
    try expectVisits(&page, "deep.dispatchEvent(ping())", "0", 1);
    // So is one with a listener of another type, and the window, which is no
    // node.
    try fixture.ok(page.realm, "document.body.addEventListener('pong', count); addEventListener('ping', count); 'ok'");
    try expectVisits(&page, "deep.dispatchEvent(ping({ bubbles: true }))", "2", 6);
    try expectVisits(&page, "deep.dispatchEvent(ping())", "0", 3);
}

test "evt657 r12: a listener a callback adds further along the path is heard, in either pass" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.ok(page.realm, deep_tree);
    // The document's capturing listener, the first of all, adds one to a div
    // the capturing pass has still to come to, one to a div the bubbling pass
    // comes to, one to the window, which only the bubbling pass has left, and
    // two that this dispatch never hears.
    try fixture.expect(page.realm,
        \\const log = [];
        \\const hear = (name) => (e) => log.push(name + e.eventPhase + (e.target === deep) + (e.currentTarget !== null));
        \\document.addEventListener('ping', () => {
        \\  log.push('first');
        \\  nodes[2].addEventListener('ping', hear('two'), true);
        \\  nodes[5].addEventListener('ping', hear('five'));
        \\  addEventListener('ping', hear('window'));
        \\  addEventListener('ping', hear('never'), true);
        \\  document.addEventListener('ping', hear('late'), true);
        \\}, { capture: true, once: true });
        \\deep.dispatchEvent(ping({ bubbles: true }));
        \\log.join(' ')
    , "first two1truetrue five3truetrue window3truetrue");
    // The last listener of the path goes from inside another: its target is
    // still visited, and calls nothing.
    try fixture.expect(page.realm,
        \\const seen = [];
        \\const outer = document.createElement('div');
        \\const inner = outer.appendChild(document.createElement('div'));
        \\const gone = () => seen.push('gone');
        \\outer.addEventListener('ping', gone);
        \\inner.addEventListener('ping', () => { seen.push('inner'); outer.removeEventListener('ping', gone); });
        \\inner.dispatchEvent(ping({ bubbles: true }));
        \\outer.addEventListener('ping', () => seen.push('again'));
        \\inner.dispatchEvent(ping({ bubbles: true }));
        \\seen.join(' ')
    , "inner inner again");
}

test "evt657 r12: an event ends with the target and relatedTarget of its last visit, whether anybody heard it or not" {
    var page = try fixture.Page.make();
    defer page.end();
    // Two hosts with a shadow tree each, one with a slot, and elements in and
    // around them: an event at each, from each, that bubbles or not and is
    // composed or not. Each ends as it does when every target listens.
    try fixture.ok(page.realm,
        \\const make = (id, parent) => { const el = parent.appendChild(document.createElement('div')); el.id = id; return el; };
        \\const wrap = make('wrap', document.body);
        \\const host = make('host', wrap);
        \\const light = make('light', host);
        \\const root = host.attachShadow({ mode: 'open' });
        \\const inner = make('inner', root);
        \\const slot = inner.appendChild(document.createElement('slot'));
        \\slot.id = 'slot';
        \\const host2 = make('host2', inner);
        \\const root2 = host2.attachShadow({ mode: 'closed' });
        \\const deepest = make('deepest', root2);
        \\const plain = make('plain', document.body);
        \\const loose = document.createElement('div');
        \\loose.id = 'loose';
        \\const all = [wrap, host, light, inner, slot, host2, deepest, plain, loose];
        \\const ends = () => {
        \\  const out = [];
        \\  for (const target of all) for (const relatedTarget of [null, ...all]) for (const bubbles of [true, false]) for (const composed of [true, false]) {
        \\    const event = new MouseEvent('ping', { bubbles, composed, relatedTarget });
        \\    target.dispatchEvent(event);
        \\    out.push([event.target && event.target.id, event.relatedTarget && event.relatedTarget.id, event.eventPhase, event.currentTarget].join());
        \\  }
        \\  return out;
        \\};
        \\const quiet = ends();
        \\for (const target of [...all, root, root2, document.body, document.documentElement, document, window]) {
        \\  target.addEventListener('ping', () => {});
        \\  target.addEventListener('ping', () => {}, true);
        \\}
        \\const heard = ends();
        \\const at = quiet.findIndex((end, i) => end !== heard[i]);
        \\at < 0 && quiet.length === 9 * 10 * 4 ? 'ok' : at + ': ' + quiet[at] + ' | ' + heard[at]
    );
}

test "evt657 r12: a click nobody hears runs its activation behaviour" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.expect(page.realm,
        \\const box = document.body.appendChild(document.createElement('input'));
        \\box.type = 'checkbox';
        \\const label = document.body.appendChild(document.createElement('label'));
        \\const text = label.appendChild(document.createElement('span'));
        \\const inside = label.appendChild(document.createElement('input'));
        \\inside.type = 'checkbox';
        \\const states = [];
        \\box.click(); states.push(box.checked);
        \\box.dispatchEvent(new MouseEvent('click', { cancelable: true })); states.push(box.checked);
        \\text.click(); states.push(inside.checked);
        \\states.join(' ')
    , "true false true");
}
