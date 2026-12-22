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
const interfaces = @import("interfaces");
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

// ============================================================================
// The three observer types ([ruling node650-16])
// ============================================================================

const siblings_script =
    \\globalThis.mo = () => new MutationObserver(f);
    \\globalThis.ro = () => new ResizeObserver(f);
    \\globalThis.io = () => new IntersectionObserver(f);
    \\globalThis.roCycled = () => { const o = ro(); o.observe(el); o.disconnect(); return o; };
    \\globalThis.roUnobserved = () => { const o = ro(); o.observe(el); o.unobserve(el); return o; };
    \\globalThis.roMany = () => { const o = ro(); o.observe(el); o.observe(parent); o.observe(child); o.disconnect(); return o; };
    \\globalThis.ioCycled = () => { const o = io(); o.observe(el); o.disconnect(); return o; };
    \\globalThis.ioUnobserved = () => { const o = io(); o.observe(el); o.unobserve(el); return o; };
    \\globalThis.ioMany = () => { const o = io(); o.observe(el); o.observe(parent); o.observe(child); o.disconnect(); return o; };
;

fn siblingsKeepWhatConstructedKeeps() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(setup_script);
    try page.run(siblings_script);
    const types = [_]struct { made: []const u8, finished: []const []const u8 }{
        .{ .made = "ro()", .finished = &.{ "roCycled()", "roUnobserved()", "roMany()" } },
        .{ .made = "io()", .finished = &.{ "ioCycled()", "ioUnobserved()", "ioMany()" } },
    };
    var over: usize = 0;
    inline for (types) |kind| {
        const constructed = try keptPerObject(page, kind.made);
        std.debug.print("node650: {s} keeps {d:.2} heap blocks, {d:.0} heap bytes; V8 is told {d:.0} B\n", .{ kind.made, constructed.blocks, constructed.bytes, constructed.told });
        inline for (kind.finished) |maker| {
            const got = try keptPerObject(page, maker);
            std.debug.print("node650: {s} keeps {d:.2} heap blocks, {d:.0} heap bytes; V8 is told {d:.0} B\n", .{ maker, got.blocks, got.bytes, got.told });
            if (got.blocks > constructed.blocks + 0.05 or got.bytes > constructed.bytes + 8.0) over += 1;
        }
    }
    try testing.expectEqual(@as(usize, 0), over);
}

test "node650: a ResizeObserver and an IntersectionObserver that observe nothing keep only what constructed ones keep" {
    try helpers.onFreshThread(siblingsKeepWhatConstructedKeeps);
}

fn idleMutationObserverIsSmall() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(setup_script);
    try page.run(siblings_script);
    // What only an observing observer uses - its node lists, its record
    // queue, its filters - is not kept by one that observes nothing: it
    // keeps a callback, as a ResizeObserver does.
    const mutation = try keptPerObject(page, "mo()");
    const resize = try keptPerObject(page, "ro()");
    std.debug.print("node650: an idle MutationObserver keeps {d:.0} heap bytes, an idle ResizeObserver {d:.0}\n", .{ mutation.bytes, resize.bytes });
    try testing.expect(mutation.bytes <= resize.bytes);
}

test "node650: a MutationObserver that observes nothing keeps no more than a ResizeObserver" {
    try helpers.onFreshThread(idleMutationObserverIsSmall);
}

fn internalStateIsInTheStateBlock() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(setup_script);
    try page.run(siblings_script);
    // What each constructed observer keeps on the heap is its generated State
    // and the cache's record of its wrapper: its internal state is inside the
    // State (runtime.OwnState), as an Event's is.
    const event = try keptPerObject(page, "new Event('x')");
    std.debug.print("node650: a constructed Event keeps {d:.2} heap blocks, {d:.0} heap bytes\n", .{ event.blocks, event.bytes });
    var over: usize = 0;
    inline for (.{ "mo()", "ro()", "io()" }) |maker| {
        const got = try keptPerObject(page, maker);
        std.debug.print("node650: {s} keeps {d:.2} heap blocks, {d:.0} heap bytes; V8 is told {d:.0} B\n", .{ maker, got.blocks, got.bytes, got.told });
        if (got.blocks > event.blocks + 0.05 or got.blocks > 2.1) over += 1;
        // V8 is told at least that.
        try testing.expect(got.told >= got.bytes);
    }
    try testing.expectEqual(@as(usize, 0), over);
    // An idle MutationObserver's whole State, its callback and its creation
    // index in it, is one 48-byte block.
    const State = interfaces.MutationObserver.State;
    std.debug.print("node650: a MutationObserver's State is {d} bytes, in a block of {d}\n", .{ @sizeOf(State), runtime.ArenaAllocator.heldBytes(@sizeOf(State), @alignOf(State)) });
    try testing.expect(runtime.ArenaAllocator.heldBytes(@sizeOf(State), @alignOf(State)) <= 48);
}

test "node650: a constructed observer's internal state is in its State block" {
    try helpers.onFreshThread(internalStateIsInTheStateBlock);
}

/// Heap blocks per observer `maker` makes and the page keeps, whatever it
/// observes: counted right after the script that made them, so no rendering
/// step has run between.
fn blocksPerObserver(page: helpers.Page, comptime maker: []const u8) !f64 {
    try page.run("globalThis.keep = []; globalThis.make = (n) => { for (let i = 0; i < n; i++) keep.push(" ++ maker ++ "); };");
    try page.run("make(100)");
    const before = try heldNow(page);
    try page.run("make(1000)");
    const after = try heldNow(page);
    try page.run("for (const o of keep) o.disconnect(); keep.length = 0;");
    return @as(f64, @floatFromInt(after.blocks -| before.blocks)) / 1000.0;
}

fn firstObservationIsInPlace() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(setup_script);
    try page.run(siblings_script);
    try page.run(
        \\globalThis.observing = (o) => { o.observe(el); return o; };
        \\globalThis.observingThree = (o) => { o.observe(el); o.observe(parent); o.observe(child); return o; };
    );
    // An observer observes one element far more often than more: that one
    // costs no block of its own, on top of what the constructor made.
    const resize = try blocksPerObserver(page, "ro()");
    const resize_one = try blocksPerObserver(page, "observing(ro())");
    const resize_three = try blocksPerObserver(page, "observingThree(ro())");
    const intersection = try blocksPerObserver(page, "io()");
    const intersection_one = try blocksPerObserver(page, "observing(io())");
    const intersection_three = try blocksPerObserver(page, "observingThree(io())");
    std.debug.print("node650: heap blocks per observer, constructed / observing one / observing three: ResizeObserver {d:.2} / {d:.2} / {d:.2}, IntersectionObserver {d:.2} / {d:.2} / {d:.2}\n", .{ resize, resize_one, resize_three, intersection, intersection_one, intersection_three });
    var over: usize = 0;
    if (resize_one > resize + 0.05) over += 1;
    if (intersection_one > intersection + 0.05) over += 1;
    // The default threshold list, one 0, costs no block either: an
    // IntersectionObserver given no options makes what a ResizeObserver does.
    if (intersection > resize + 0.05) over += 1;
    // More than one share one block.
    if (resize_three > resize + 1.05) over += 1;
    if (intersection_three > intersection + 1.05) over += 1;
    try testing.expectEqual(@as(usize, 0), over);
}

test "node650: the first element an observer observes, and the default threshold, cost no heap block" {
    try helpers.onFreshThread(firstObservationIsInPlace);
}

fn firstRegistrationIsInTheObserversBlock() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(setup_script);
    try page.run(siblings_script);
    try page.run(
        \\globalThis.registered = (...nodes) => { const o = mo(); for (const node of nodes) o.observe(node, { attributes: true }); return o; };
    );
    // The first registration makes what an observer keeps while it observes, one block; a node's list keeps a block for
    // each registration beside that one, and an observer of more than one node a list of them.
    const idle = try blocksPerObserver(page, "registered()");
    const one = try blocksPerObserver(page, "registered(el)");
    const three = try blocksPerObserver(page, "registered(el, parent, child)");
    std.debug.print("node650: heap blocks per MutationObserver, idle / registered on one node / on three: {d:.2} / {d:.2} / {d:.2}\n", .{ idle, one, three });
    try testing.expect(one <= idle + 1.05);
    try testing.expect(three <= idle + 4.05);
}

test "node650: the first node a MutationObserver is registered on costs no block beside the one it observes with" {
    try helpers.onFreshThread(firstRegistrationIsInTheObserversBlock);
}

fn manyObservationsKeepTheirOrder() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(setup_script);
    try page.run(
        \\globalThis.log = [];
        \\globalThis.many = Array.from({ length: 9 }, (_, i) => { const e = document.body.appendChild(document.createElement('i')); e.id = 'n' + i; return e; });
        \\globalThis.ids = (list) => log.push(list.map((r) => r.target.id).join('+'));
        \\globalThis.watch = (Type) => {
        \\  const o = new Type(ids);
        \\  for (const e of many) o.observe(e);
        \\  o.unobserve(many[0]);
        \\  o.unobserve(many[4]);
        \\  o.unobserve(many[8]);
        \\  o.observe(many[0]);
        \\  return o;
        \\};
    );
    // Each target observed is delivered once, in the order they are
    // observed now: past the first entry, through a block that grew, with
    // the first, a middle and the last one taken out again.
    inline for (.{ "ResizeObserver", "IntersectionObserver" }) |name| {
        try page.run("globalThis.w = watch(" ++ name ++ ")");
        try page.settle();
        try expectScript(page, "n1+n2+n3+n5+n6+n7+n0", "log.splice(0).join(',')");
        // Down to nothing and up again: the list is as new.
        try page.run("for (const e of many) w.unobserve(e); w.observe(many[3]);");
        try page.settle();
        try expectScript(page, "n3", "log.splice(0).join(',')");
        try page.run("w.disconnect()");
    }
    // Thresholds: sorted, whole, the default one 0, an empty list one 0.
    try expectScript(page, "0,0.25,0.5,0.75,1|0|0|0.5",
        \\[[0.5, 1, 0.25, 0, 0.75], undefined, [], 0.5].map((t) => new IntersectionObserver(f, t === undefined ? {} : { threshold: t }).thresholds.join()).join('|')
    );
}

test "node650: an observer of many elements delivers them in the order they are observed, and thresholds read back sorted" {
    try helpers.onFreshThread(manyObservationsKeepTheirOrder);
}

// ============================================================================
// What V8 is told of the block an observing MutationObserver holds
// ============================================================================

/// The Browser's DOM memory: the figure V8 is given for what the page's
/// nodes and their registrations hold (runtime.BrowserScope.dom_memory).
fn domMemoryNow(page: helpers.Page) usize {
    return page.browser.scope.dom_memory.live;
}

fn toldFollowsTheBlock() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(setup_script);
    // Everything the nodes make once for a first registration and a first
    // attribute exists before the figure is read.
    try page.run(
        \\el.setAttribute('data-n', 'x');
        \\for (const n of [el, parent, child]) { const o = new MutationObserver(f); o.observe(n, { attributes: true }); o.disconnect(); }
        \\globalThis.o = new MutationObserver(f);
    );
    try page.settle();
    const idle = domMemoryNow(page);

    // The first observe() makes the block: its bytes and the node's
    // registration are told. A second node adds a registration, no block.
    try page.run("o.observe(el, { attributes: true })");
    const one = domMemoryNow(page);
    try page.run("o.observe(parent, { childList: true })");
    const two = domMemoryNow(page);
    try testing.expect(two > one);
    const registration = two - one;
    std.debug.print("node650: the first observe() tells V8 {d} B more, a second node {d} B\n", .{ one - idle, registration });
    // The block is at least the two list headers, the queue and the filters.
    try testing.expect(one - idle >= registration + 96);

    // Observing a node again replaces its options: nothing more is told.
    try page.run("o.observe(el, { attributes: true, attributeOldValue: true })");
    try testing.expectEqual(two, domMemoryNow(page));

    // disconnect() frees the block: the figure is back where it was, once.
    try page.run("o.disconnect()");
    try testing.expectEqual(idle, domMemoryNow(page));
    try page.run("o.disconnect(); o.takeRecords();");
    try testing.expectEqual(idle, domMemoryNow(page));

    // Each later observe() makes it again, each disconnect() frees it - with
    // a record in the queue and a filter kept, too.
    for (0..3) |_| {
        try page.run("o.observe(el, { attributes: true })");
        try testing.expectEqual(one, domMemoryNow(page));
        try page.run("o.disconnect(); o.observe(el, { attributes: true, attributeFilter: ['data-n'] }); el.setAttribute('data-n', 'x'); o.disconnect();");
        try testing.expectEqual(idle, domMemoryNow(page));
    }

    // An observe() that throws makes nothing that stays.
    try page.run("try { o.observe(el, {}); } catch (e) {} try { o.observe(el, { attributes: false, attributeFilter: [] }); } catch (e) {}");
    try testing.expectEqual(idle, domMemoryNow(page));

    // The last node it was registered on going away frees the block as
    // disconnect() does: the next observe() makes one again, told once.
    try page.run("(() => { const gone = document.createElement('b'); o.observe(gone, { attributes: true }); })()");
    for (0..2) |_| {
        try page.run("collectNow();");
        try page.settle();
    }
    const before = domMemoryNow(page);
    try page.run("o.observe(el, { attributes: true })");
    try testing.expectEqual(one - idle, domMemoryNow(page) - before);
    try page.run("o.disconnect()");
    try testing.expectEqual(before, domMemoryNow(page));
}

test "node650: V8 is told of an observing MutationObserver's block when it is made and again when it is freed, once each" {
    try helpers.onFreshThread(toldFollowsTheBlock);
}

// ============================================================================
// disconnect(), takeRecords(), observe() and unobserve() inside the callback
// ============================================================================

/// `log` collects what each delivery saw. Each case makes one observer whose
/// callback runs `inside` on its first delivery and then reads every record
/// (or entry) it was given again: what the call emptied is not what the
/// delivery is reading.
const callback_script =
    \\globalThis.log = [];
    \\globalThis.other = document.body.appendChild(document.createElement('aside'));
    \\globalThis.nameOf = (r) => (r.target ? r.target.nodeName : '?');
    \\globalThis.inCallback = (Type, start, inside) => {
    \\  let first = true;
    \\  const observer = new Type((list, self) => {
    \\    if (first) { first = false; inside(self, list); }
    \\    collectNow();
    \\    log.push(list.map(nameOf).join('+') + (self === observer ? '' : '!'));
    \\  });
    \\  start(observer);
    \\  return observer;
    \\};
    \\globalThis.touch = (n) => n.setAttribute('data-t', String(Math.random()));
    \\globalThis.moStart = (o) => { o.observe(el, { attributes: true }); touch(el); touch(el); };
    \\globalThis.roStart = (o) => { o.observe(el); };
    \\globalThis.ioStart = (o) => { o.observe(el); };
;

fn expectLog(page: helpers.Page, expected: []const u8) !void {
    try page.settle();
    try expectScript(page, expected, "log.splice(0).join(',')");
}

fn callsInsideTheCallback() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(setup_script);
    try page.run(callback_script);

    // MutationObserver. disconnect(): the records it was given stay whole,
    // and nothing is delivered after it.
    try page.run("globalThis.m = inCallback(MutationObserver, moStart, (o) => { o.disconnect(); touch(el); })");
    try expectLog(page, "DIV+DIV");
    try page.run("touch(el)");
    try expectLog(page, "");
    // It observes again afterwards.
    try page.run("m.observe(other, { attributes: true }); touch(other); touch(el);");
    try expectLog(page, "ASIDE");
    try page.run("m.disconnect()");
    // disconnect() then observe() inside the callback.
    try page.run("globalThis.m = inCallback(MutationObserver, moStart, (o) => { o.disconnect(); o.observe(other, { attributes: true, attributeFilter: ['data-t'] }); touch(other); })");
    try expectLog(page, "DIV+DIV,ASIDE");
    try page.run("m.disconnect()");
    // takeRecords(): records queued during the callback are taken, not
    // delivered again; the ones being delivered are not taken.
    try page.run("globalThis.m = inCallback(MutationObserver, moStart, (o) => { log.push('taken ' + o.takeRecords().length); touch(el); log.push('taken ' + o.takeRecords().map(nameOf).join('+')); })");
    try expectLog(page, "taken 0,taken DIV,DIV+DIV");
    // takeRecords() of an observer disconnected in the callback.
    try page.run("m.disconnect(); globalThis.m = inCallback(MutationObserver, moStart, (o) => { touch(el); o.disconnect(); log.push('taken ' + o.takeRecords().length); })");
    try expectLog(page, "taken 0,DIV+DIV");
    // observe(): another node, delivered next.
    try page.run("m.disconnect(); globalThis.m = inCallback(MutationObserver, moStart, (o) => { o.observe(other, { attributes: true }); touch(other); })");
    try expectLog(page, "DIV+DIV,ASIDE");
    try page.run("m.disconnect()");
    // Another observer's callback disconnects one whose turn is still to
    // come (observers are notified in the order they were made): its records
    // are gone, its block with them.
    try page.run(
        \\globalThis.m = inCallback(MutationObserver, moStart, () => late.disconnect());
        \\globalThis.late = new MutationObserver(() => log.push('late'));
        \\late.observe(other, { attributes: true }); touch(other);
    );
    try expectLog(page, "DIV+DIV");
    try page.run("m.disconnect()");

    // ResizeObserver: each observation reports once.
    try page.run("globalThis.r = inCallback(ResizeObserver, roStart, (o) => o.disconnect())");
    try expectLog(page, "DIV");
    try page.run("r.observe(other)");
    try expectLog(page, "ASIDE");
    try page.run("r.disconnect(); globalThis.r = inCallback(ResizeObserver, roStart, (o) => { o.disconnect(); o.observe(other); })");
    try expectLog(page, "DIV,ASIDE");
    try page.run("r.disconnect(); globalThis.r = inCallback(ResizeObserver, roStart, (o) => o.unobserve(el))");
    try expectLog(page, "DIV");
    try page.run("r.disconnect(); globalThis.r = inCallback(ResizeObserver, roStart, (o) => o.observe(other))");
    try expectLog(page, "DIV,ASIDE");
    try page.run("r.disconnect(); globalThis.r = inCallback(ResizeObserver, (o) => { o.observe(el); o.observe(other); o.observe(child); }, (o) => { for (const n of [el, other, child]) o.unobserve(n); })");
    try expectLog(page, "DIV+ASIDE+P");
    try page.run("r.disconnect()");

    // IntersectionObserver: each target's first notification.
    try page.run("globalThis.i = inCallback(IntersectionObserver, ioStart, (o) => o.disconnect())");
    try expectLog(page, "DIV");
    try page.run("i.observe(other)");
    try expectLog(page, "ASIDE");
    try page.run("i.disconnect(); globalThis.i = inCallback(IntersectionObserver, ioStart, (o) => { o.disconnect(); o.observe(other); })");
    try expectLog(page, "DIV,ASIDE");
    try page.run("i.disconnect(); globalThis.i = inCallback(IntersectionObserver, ioStart, (o) => { log.push('taken ' + o.takeRecords().length); o.unobserve(el); })");
    try expectLog(page, "taken 0,DIV");
    try page.run("i.disconnect(); globalThis.i = inCallback(IntersectionObserver, ioStart, (o) => o.observe(other))");
    try expectLog(page, "DIV,ASIDE");
    try page.run("i.disconnect()");
}

test "node650: disconnect, takeRecords, observe and unobserve inside an observer's own callback leave the delivery whole" {
    try helpers.onFreshThread(callsInsideTheCallback);
}

fn droppedDuringItsDelivery() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(setup_script);
    try page.run(callback_script);
    // Nothing but the delivery holds the observer: script's one reference is
    // cleared in the callback, it observes nothing from there on, and the
    // callback collects twice before it reads what it was given. The WeakRef
    // is made in a job before the delivery's: its target is held to the end
    // of the job that made it.
    const kinds = [_]struct { type: []const u8, start: []const u8, expected: []const u8 }{
        .{ .type = "MutationObserver", .start = "moStart", .expected = "DIV+DIV" },
        .{ .type = "ResizeObserver", .start = "roStart", .expected = "DIV" },
        .{ .type = "IntersectionObserver", .start = "ioStart", .expected = "DIV" },
    };
    inline for (kinds) |kind| {
        inline for (.{ "ref.disconnect();", "" }) |disconnects| {
            try page.run("globalThis.el = document.body.appendChild(document.createElement('div'));" ++
                "globalThis.ref = new " ++ kind.type ++ "((list) => {" ++ disconnects ++
                " ref = null; el.remove(); el = null;" ++
                " collectNow(); collectNow(); log.push(list.map(nameOf).join('+')); });" ++
                "globalThis.weak = new WeakRef(ref); 0;");
            try page.turn();
            try page.run(kind.start ++ "(ref)");
            try expectLog(page, kind.expected);
            for (0..3) |_| {
                try page.turn();
                try page.run("collectNow();");
                try page.settle();
            }
            // The delivery over, the observer goes.
            try expectScript(page, "gone", "weak.deref() === undefined ? 'gone' : 'kept'");
        }
    }
}

test "node650: an observer dropped during its own delivery is whole until its callback returns, and goes after" {
    try helpers.onFreshThread(droppedDuringItsDelivery);
}
