//! An event keeps the members of the dictionary its constructor was given
//! (dom.dictionary_event, GitHub #808): each attribute reads the value it was
//! initialized to, for as long as the event lives and no longer. One event of
//! each kind of member: nodes (SnapEvent), another platform object
//! (BufferedChangeEvent), a value of any type (PortalActivateEvent).
const std = @import("std");
const helpers = @import("edges_node_holders_helpers.zig");
const testing = std.testing;

fn expectEvaluates(page: helpers.Page, expected: []const u8, source: []const u8) !void {
    const text = try page.evaluate(source);
    defer testing.allocator.free(text);
    try testing.expectEqualStrings(expected, text);
}

fn attributesAreTheMembers() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\const p = document.createElement('p'), object = {}, symbol = Symbol(), ranges = () => document.createElement('video').buffered;
        \\const a = ranges(), b = ranges();
        \\const snap = new SnapEvent('scrollsnapchange', { bubbles: true, snapTargetBlock: document, snapTargetInline: p });
        \\const bare = new SnapEvent('scrollsnapchange'), nulls = new SnapEvent('x', { snapTargetBlock: null, snapTargetInline: undefined });
        \\const changed = new BufferedChangeEvent('bufferedchange', { cancelable: true, addedRanges: a, removedRanges: b });
        \\const data = value => new PortalActivateEvent('portalactivate', { data: value }).data;
        \\const facts = {
        \\  'type and flags': snap.type === 'scrollsnapchange' && snap.bubbles && !snap.cancelable && changed.cancelable && !changed.bubbles,
        \\  'nodes': snap.snapTargetBlock === document && snap.snapTargetInline === p,
        \\  'none given': bare.snapTargetBlock === null && bare.snapTargetInline === null && nulls.snapTargetBlock === null && nulls.snapTargetInline === null,
        \\  'ranges': changed.addedRanges === a && changed.removedRanges === b,
        \\  'any': data(object) === object && data(symbol) === symbol && data('text') === 'text' && data(7n) === 7n && data(-0.5) === -0.5 && data(true) === true && data(p) === p,
        \\  'any, none given': data(undefined) === null && data(null) === null && new PortalActivateEvent('x').data === null,
        \\};
        \\const refused = make => { try { make(); return false; } catch (error) { return error instanceof TypeError; } };
        \\facts['no node'] = refused(() => new SnapEvent('x', { snapTargetBlock: {} })) && refused(() => new SnapEvent('x', { snapTargetInline: window }));
        \\facts['no ranges'] = refused(() => new BufferedChangeEvent('x', { addedRanges: [] }));
        \\// w3c/media-source issue 370: the type of these attributes has no null.
        \\const none = new BufferedChangeEvent('x', { addedRanges: a });
        \\facts['ranges, none given'] = none.addedRanges === a && none.removedRanges instanceof TimeRanges && none.removedRanges.length === 0 && none.removedRanges === none.removedRanges;
        \\globalThis.report = Object.keys(facts).filter(name => !facts[name]).join('; ');
    );
    try expectEvaluates(page, "", "report");
}

test "a dictionary event's attributes are the members its constructor was given" {
    try helpers.onFreshThread(attributesAreTheMembers);
}

fn membersLiveWithTheEvent() !void {
    const page = try helpers.Page.open();
    defer page.close();
    // Only the events name their members, each of which carries a mark of the page's own.
    try page.run(
        \\globalThis.marked = (value, mark) => Object.assign(value, { mark });
        \\globalThis.ranges = mark => marked(document.createElement('video').buffered, mark);
        \\globalThis.events = [
        \\  new SnapEvent('x', { snapTargetBlock: marked(document.createElement('p'), 1), snapTargetInline: marked(document.createTextNode('t'), 2) }),
        \\  new BufferedChangeEvent('x', { addedRanges: ranges(3), removedRanges: ranges(4) }),
        \\  new PortalActivateEvent('x', { data: marked({}, 5) }),
        \\  new PortalActivateEvent('x', { data: marked(document.createElement('p'), 6) }),
        \\];
        \\globalThis.read = ([snap, changed, portal, node]) => [snap.snapTargetBlock, snap.snapTargetInline, changed.addedRanges, changed.removedRanges, portal.data, node.data].map(value => value && value.mark).join();
    );
    try page.turn();
    try page.run("collectNow()");
    try expectEvaluates(page, "1,2,3,4,5,6", "read(events)");
}

test "a dictionary event keeps its members through a collection" {
    try helpers.onFreshThread(membersLiveWithTheEvent);
}

fn cyclesAreCollected() !void {
    const page = try helpers.Page.open();
    defer page.close();
    // Each member names its event: a strong hold in either direction would keep the two for the realm's life.
    try page.run(
        \\globalThis.refs = [];
        \\for (const [make, member] of [
        \\  [value => new SnapEvent('x', { snapTargetBlock: value }), document.createElement('p')],
        \\  [value => new BufferedChangeEvent('x', { addedRanges: value }), document.createElement('video').buffered],
        \\  [value => new PortalActivateEvent('x', { data: value }), {}],
        \\  [value => new PortalActivateEvent('x', { data: value }), () => 0],
        \\]) {
        \\  member.event = make(member);
        \\  refs.push(new WeakRef(member), new WeakRef(member.event));
        \\}
    );
    try page.turn();
    try page.run("collectNow()");
    try expectEvaluates(page, "0 of 8 left", "refs.filter(ref => ref.deref()).length + ' of ' + refs.length + ' left'");
}

test "a dictionary event and a member that names it are collected together" {
    try helpers.onFreshThread(cyclesAreCollected);
}

fn nodesOfOtherDocuments() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\globalThis.marked = (value, mark) => Object.assign(value, { mark });
        \\const other = document.implementation.createHTMLDocument('other');
        \\const inOther = marked(other.createElement('p'), 1);
        \\other.body.append(inOther);
        \\const frame = document.createElement('iframe');
        \\document.body.append(frame);
        \\const inFrame = marked(frame.contentDocument.createElement('p'), 2);
        \\frame.contentDocument.body.append(inFrame);
        \\globalThis.first = new SnapEvent('x', { snapTargetBlock: inOther, snapTargetInline: inFrame });
        \\// Adopted by another document while the event lives: into it, and out of the event's own.
        \\const goes = marked(document.createElement('p'), 3), comes = marked(document.implementation.createHTMLDocument('third').createElement('p'), 4);
        \\document.body.append(goes);
        \\globalThis.second = new SnapEvent('x', { snapTargetBlock: goes, snapTargetInline: comes });
        \\const taker = document.implementation.createHTMLDocument('taker');
        \\taker.body.append(goes);
        \\document.adoptNode(comes);
        \\frame.remove();
        \\globalThis.read = event => [event.snapTargetBlock, event.snapTargetInline].map(node => node ? node.mark + ' ' + (node.ownerDocument === document ? 'here' : node.ownerDocument.title || 'untitled') + (node.isConnected ? ' connected' : '') : node).join();
    );
    try page.turn();
    try page.run("collectNow()");
    try expectEvaluates(page, "1 other connected,2 untitled connected", "read(first)");
    try expectEvaluates(page, "3 taker connected,4 here", "read(second)");
}

test "a dictionary event keeps a node of another document, and one adopted while the event lives" {
    try helpers.onFreshThread(nodesOfOtherDocuments);
}
