//! node650 (GitHub #650; [ruling node650-8]): what a dropped MutationObserver
//! keeps, against what the collector is told it keeps.
//!
//! A MutationObserver that script drops is, almost always, one it
//! disconnected: while it observes, the node it is registered on keeps it
//! (its registered observer list is an edge the collector walks). Until
//! node650, disconnect() emptied the observer's node list and kept the list's
//! storage (`clearRetainingCapacity`): six weak node references, 144 bytes
//! plus the heap block's cost, about 198 bytes an observer measured on a page
//! that keeps 100,000 of them (Linux diagnosis console, 2026-12-21,
//! wpt-results/lanes/node650/diag/). V8 is told what an observer holds when
//! its wrapper is made, before observe() grows the list, so those bytes were
//! never in the figure that schedules its full collections: the perf suite's
//! observers.mutation-construct row held 1.49x its base's steady memory.
//!
//! DOM's disconnect() empties the node list; the storage serves nothing after
//! it. Gecko frees it (nsDOMMutationObserver::Disconnect: mReceivers.Clear(),
//! which is ClearAndRetainStorage then ShrinkCapacityToZero, xpcom/ds/nsTArray.h).
//! Blink and WebKit erase each registration from a hash set that shrinks to
//! its minimum table - on Oilpan, which V8 counts, in Blink's case.
//!
//! The counts are per object KEPT (the objects stay reachable, so nothing is
//! freed in between), measured as the difference between 100 and 1,100 kept
//! objects, so what the first calls set up once is not counted.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const helpers = @import("edges_node_holders_helpers.zig");

/// Every block, and every byte of those blocks, the Browser's heap holds
/// now, in every partition (what a free gave back, quarantined or cached,
/// is not held).
const Held = struct { blocks: usize, bytes: usize };

fn heldNow(page: helpers.Page) !Held {
    const heap_engine = page.browser.scope.existingHeapEngine() orelse return error.NoEngine;
    const s = heap_engine.stats();
    return .{
        .blocks = s.node.live_blocks + s.satellite.live_blocks + s.objects.live_blocks + s.general_objects.live_blocks + s.bytes.live_blocks,
        .bytes = s.node.live_bytes + s.satellite.live_bytes + s.objects.live_bytes + s.general_objects.live_bytes + s.bytes.live_bytes,
    };
}

/// What the engine's figure of the instances behind live non-node wrappers
/// reads now (the adapter's counter `wrapped_instance_bytes_live`: what V8
/// is told those instances hold, before what died since its last full
/// collection).
fn toldNow(page: helpers.Page) !i64 {
    const realm = page.browser.getRealm() orelse return error.NoRealm;
    const Probe = struct {
        value: ?i64 = null,
        fn read(data: ?*anyopaque) void {
            const probe: *@This() = @ptrCast(@alignCast(data.?));
            const counters = engine.diagnosticCounters(testing.allocator) catch return;
            defer testing.allocator.free(counters);
            for (counters) |counter| {
                if (std.mem.eql(u8, counter.name, "wrapped_instance_bytes_live")) probe.value = counter.value;
            }
        }
    };
    var probe: Probe = .{};
    try engine.runInRealm(realm, Probe.read, &probe);
    return probe.value orelse error.NoCounter;
}

/// Per object `maker` makes and the page keeps: heap blocks, heap bytes, and
/// the bytes V8 is told.
const PerObject = struct { blocks: f64, bytes: f64, told: f64 };

fn keptPerObject(page: helpers.Page, comptime maker: []const u8) !PerObject {
    try page.run("globalThis.keep = []; globalThis.make = (n) => { for (let i = 0; i < n; i++) keep.push(" ++ maker ++ "); };");
    // The realm's wrapper map grows by doubling and never shrinks: made and
    // collected first, 3,000 objects leave it room for the 1,100 counted,
    // so a doubling inside the count is not charged to them.
    try page.run("make(3000); keep.length = 0;");
    for (0..2) |_| {
        try page.run("collectNow();");
        try page.settle();
    }
    try page.run("make(100)");
    const held_before = try heldNow(page);
    const told_before = try toldNow(page);
    try page.run("make(1000)");
    const held_after = try heldNow(page);
    const told_after = try toldNow(page);
    try page.run("keep.length = 0");
    return .{
        .blocks = @as(f64, @floatFromInt(held_after.blocks -| held_before.blocks)) / 1000.0,
        .bytes = @as(f64, @floatFromInt(held_after.bytes -| held_before.bytes)) / 1000.0,
        .told = @as(f64, @floatFromInt(told_after - told_before)) / 1000.0,
    };
}

/// Script's completion as a string, compared with `expected`.
fn expectScript(page: helpers.Page, expected: []const u8, source: []const u8) !void {
    const got = try page.evaluate(source);
    defer testing.allocator.free(got);
    if (!std.mem.eql(u8, expected, got)) {
        std.debug.print("script: {s}\nexpected: {s}\ngot: {s}\n", .{ source, expected, got });
        return error.TestExpectedEqual;
    }
}

const setup_script =
    \\globalThis.f = () => {};
    \\globalThis.el = document.body.appendChild(document.createElement('div'));
    \\globalThis.parent = document.body.appendChild(document.createElement('section'));
    \\globalThis.child = parent.appendChild(document.createElement('p'));
    \\globalThis.cycled = () => { const o = new MutationObserver(f); o.observe(el, { attributes: true }); o.disconnect(); return o; };
    \\globalThis.cycledTwice = () => { const o = new MutationObserver(f); o.observe(el, { attributes: true }); o.observe(parent, { childList: true }); o.disconnect(); return o; };
    \\globalThis.withRecords = () => { const o = new MutationObserver(f); o.observe(el, { attributes: true }); el.setAttribute('data-n', 'x'); o.disconnect(); return o; };
    \\globalThis.withTransient = () => {
    \\  const o = new MutationObserver(f);
    \\  o.observe(parent, { childList: true, subtree: true });
    \\  parent.removeChild(child);
    \\  parent.appendChild(child);
    \\  o.disconnect();
    \\  return o;
    \\};
;

fn disconnectedKeepsWhatConstructedKeeps() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(setup_script);
    const constructed = try keptPerObject(page, "new MutationObserver(f)");
    std.debug.print("node650: a constructed MutationObserver keeps {d:.2} heap blocks, {d:.0} heap bytes; V8 is told {d:.0} B\n", .{ constructed.blocks, constructed.bytes, constructed.told });
    const cases = [_]struct { name: []const u8, maker: []const u8 }{
        .{ .name = "observed and disconnected", .maker = "cycled()" },
        .{ .name = "observed on two nodes and disconnected", .maker = "cycledTwice()" },
        .{ .name = "disconnected with a record queued", .maker = "withRecords()" },
        .{ .name = "disconnected with a transient registration", .maker = "withTransient()" },
    };
    inline for (cases) |case| {
        const got = try keptPerObject(page, case.maker);
        std.debug.print("node650: a MutationObserver {s} keeps {d:.2} heap blocks, {d:.0} heap bytes; V8 is told {d:.0} B\n", .{ case.name, got.blocks, got.bytes, got.told });
        // disconnect() empties the node list, the transient node set and the
        // record queue: nothing of them is kept.
        try testing.expect(got.blocks <= constructed.blocks + 0.05);
        try testing.expect(got.bytes <= constructed.bytes + 8.0);
    }
}

test "node650: a disconnected MutationObserver keeps only the blocks a constructed one keeps" {
    try helpers.onFreshThread(disconnectedKeepsWhatConstructedKeeps);
}

fn toldCoversHeld() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(setup_script);
    // What V8 is told an object holds is at least every byte of the heap
    // blocks it keeps (lesson architecture-a-collector-told-a-tenth-of-an-
    // object-collects-a-tenth-as-often.md: told less, the collector waits).
    const shapes = [_][]const u8{ "new MutationObserver(f)", "cycled()", "cycledTwice()", "withRecords()", "withTransient()", "new Event('x', { bubbles: true })" };
    inline for (shapes) |maker| {
        const got = try keptPerObject(page, maker);
        std.debug.print("node650: {s} keeps {d:.0} heap bytes; V8 is told {d:.0} B\n", .{ maker, got.bytes, got.told });
        try testing.expect(got.told >= got.bytes);
    }
}

test "node650: what V8 is told a wrapped object holds covers the heap bytes it keeps" {
    try helpers.onFreshThread(toldCoversHeld);
}

fn observerStillWorksAfterDisconnect() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(setup_script);
    // observe() after disconnect() registers again and delivers (DOM 4.3.1:
    // disconnect empties the node list; observe appends to it).
    try page.run(
        \\globalThis.seen = [];
        \\globalThis.o1 = new MutationObserver((records) => { for (const r of records) seen.push(r.type + ':' + (r.attributeName || r.target.nodeName)); });
        \\o1.observe(el, { attributes: true });
        \\o1.disconnect();
        \\el.setAttribute('data-a', '1');
        \\o1.observe(el, { attributes: true, attributeFilter: ['data-b'] });
        \\el.setAttribute('data-a', '2');
        \\el.setAttribute('data-b', '1');
        \\for (const r of o1.takeRecords()) seen.push('taken:' + r.attributeName);
        \\o1.disconnect();
        \\o1.observe(parent, { childList: true, subtree: true });
        \\parent.removeChild(child);
        \\child.setAttribute('data-c', '1');
        \\parent.appendChild(child);
    );
    try page.settle();
    // disconnect() empties the record queue (DOM 4.3.1 disconnect step 2), so
    // the filtered attribute record is taken before it.
    try expectScript(page, "taken:data-b,childList:SECTION,childList:SECTION", "seen.join()");
    // takeRecords() after disconnect() is empty, and a record queued before
    // it is gone; observing again starts from an empty queue.
    try expectScript(page, "0,1",
        \\const o2 = new MutationObserver(() => {});
        \\o2.observe(el, { attributes: true });
        \\el.setAttribute('data-d', '1');
        \\o2.disconnect();
        \\const after = o2.takeRecords().length;
        \\o2.observe(el, { attributes: true });
        \\el.setAttribute('data-d', '2');
        \\[after, o2.takeRecords().length].join();
    );
    // A transient registration made after a disconnect and a new observe()
    // records the removed subtree's mutations until the next notify.
    try page.run(
        \\globalThis.seen3 = [];
        \\const o3 = new MutationObserver((records) => { for (const r of records) seen3.push(r.type + ':' + r.target.nodeName); });
        \\o3.observe(parent, { childList: true, subtree: true });
        \\o3.disconnect();
        \\o3.observe(parent, { childList: true, subtree: true, attributes: true });
        \\parent.removeChild(child);
        \\child.setAttribute('data-e', '1');
        \\parent.appendChild(child);
    );
    try page.settle();
    try expectScript(page, "childList:SECTION,attributes:P,childList:SECTION", "seen3.join()");
}

test "node650: a MutationObserver observes, records and delivers again after disconnect" {
    try helpers.onFreshThread(observerStillWorksAfterDisconnect);
}
