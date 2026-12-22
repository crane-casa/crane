//! Lane refcount5 (refcount step 5c): what a MutationObserver holds of the
//! nodes it reports.
//!
//! - Its RECORDS hold them, one counted reference each, while they wait, are
//!   delivered or are taken; the observer holds none beside them. WebKit's
//!   does - MutationObserver::m_pendingTargets, a
//!   HashSet<GCReachableRef<Node>> (Source/WebCore/dom/MutationObserver.cpp) -
//!   because nothing traces a waiting record there. Here the observer names
//!   its waiting records' nodes to the collector, as Blink's
//!   MutationObserver::Trace visits its records, so the set it had beside
//!   them went (GitHub #662); that the page's properties on a waiting
//!   record's nodes stay is tests/html/evt657_r8_mutation_records_test.zig's.
//! - Its NODE LIST and its TRANSIENT NODE SET hold none: DOM gives both as
//!   lists of weak references (dom.md, "Each MutationObserver object has
//!   these associated concepts"); a node's teardown takes itself off them.
//!
//! The mutations are made from native code through the interfaces, so no
//! script ends and no checkpoint delivers the record before the count is
//! read. Counts through dom.refcount.count: the wrapper's (1, a global keeps
//! the node; it adopted the node's born reference, lane refcount7) + the
//! holders'.
const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dom = @import("dom");
const h = @import("refcount_holders_helpers.zig");
const onFreshThread = h.onFreshThread;
const expectCount = h.expectCount;

fn instanceOf(base: *dom.NodeBase) *runtime.Instance {
    return @ptrCast(@alignCast(dom.instance_bridge.getInstance(base).?));
}

const setup =
    \\globalThis.host = document.createElement('div');
    \\globalThis.child = document.createElement('span');
    \\globalThis.delivered = [];
    \\globalThis.mo = new MutationObserver(records => delivered.push(...records));
    \\mo.observe(host, { childList: true });
    \\0;
;

fn targetUntilDelivery() !void {
    const page = try h.Page.open();
    defer page.close();
    try page.run(setup);
    const host = try page.node("host");
    const child = try page.node("child");
    try expectCount(1, host, "the target, before any record");
    _ = try interfaces.Node.call_appendChild(instanceOf(host), instanceOf(child));
    try expectCount(2, host, "the target: its record's reference");
    _ = try interfaces.Node.call_removeChild(instanceOf(host), instanceOf(child));
    try expectCount(3, host, "two records");
    // A script's end is a microtask checkpoint: the callback runs.
    try page.run("0;");
    try page.run("if (delivered.length !== 2) throw new Error('delivered ' + delivered.length); 0;");
    try expectCount(3, host, "delivered and kept by script: the two records' references");
    try page.run("delivered = null; 0;");
    try page.collect();
    try expectCount(1, host, "the target, after its records went");
}

test "a queued record holds its target once, and until script lets the delivered record go" {
    try onFreshThread(targetUntilDelivery);
}

fn targetOfTakenRecords() !void {
    const page = try h.Page.open();
    defer page.close();
    try page.run(setup);
    const host = try page.node("host");
    const child = try page.node("child");
    _ = try interfaces.Node.call_appendChild(instanceOf(host), instanceOf(child));
    try expectCount(2, host, "queued");
    try page.run("globalThis.taken = mo.takeRecords(); 0;");
    try expectCount(2, host, "taken: the record's reference");
    try page.run("if (taken.length !== 1 || delivered.length !== 0) throw new Error('taken ' + taken.length); taken = null; 0;");
    try page.collect();
    try expectCount(1, host, "after the taken record went");
}

test "a record takeRecords() hands out holds its target until it goes" {
    try onFreshThread(targetOfTakenRecords);
}

fn targetAtDisconnect() !void {
    const page = try h.Page.open();
    defer page.close();
    try page.run(setup);
    const host = try page.node("host");
    const child = try page.node("child");
    _ = try interfaces.Node.call_appendChild(instanceOf(host), instanceOf(child));
    try expectCount(2, host, "queued");
    // disconnect() empties the record queue: the record goes unwrapped, at
    // once.
    try page.run("mo.disconnect(); 0;");
    try expectCount(1, host, "disconnected");
    try page.run("if (delivered.length !== 0) throw new Error('delivered ' + delivered.length); 0;");
}

test "disconnect() lets the queued records' targets go at once" {
    try onFreshThread(targetAtDisconnect);
}

fn targetAtObserverTeardown() !void {
    const page = try h.Page.open();
    defer page.close();
    try page.run(setup);
    const host = try page.node("host");
    const child = try page.node("child");
    _ = try interfaces.Node.call_appendChild(instanceOf(host), instanceOf(child));
    try expectCount(2, host, "queued");
    // The page's end tears the observer down with a record still queued:
    // its target is released or forgotten, never released twice
    // (an underflow is an error log, which fails the test).
}

test "an observer torn down with records queued lets their targets go once" {
    try onFreshThread(targetAtObserverTeardown);
}

fn listsHoldNothing() !void {
    const page = try h.Page.open();
    defer page.close();
    try page.run(
        \\globalThis.host = document.createElement('div');
        \\globalThis.child = host.appendChild(document.createElement('span'));
        \\globalThis.mo = new MutationObserver(() => {});
        \\mo.observe(host, { attributes: true, subtree: true });
        \\mo.observe(child, { attributes: true });
        \\0;
    );
    const host = try page.node("host");
    const child = try page.node("child");
    try expectCount(1, host, "observed: the node list holds no reference");
    try expectCount(1, child, "observed: the node list holds no reference");
    // The removal gives the child a transient registered observer: the
    // observer's transient node set holds no reference either (no childList,
    // so no record names it).
    _ = try interfaces.Node.call_removeChild(instanceOf(host), instanceOf(child));
    try expectCount(1, child, "a transient registered observer's node");
    try page.run("mo.disconnect(); 0;");
    try expectCount(1, host, "disconnected");
    try expectCount(1, child, "disconnected");
}

test "a MutationObserver's node list and transient node set hold no reference" {
    try onFreshThread(listsHoldNothing);
}
