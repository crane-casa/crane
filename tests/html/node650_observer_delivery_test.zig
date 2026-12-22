//! node650 (GitHub #650; [ruling node650-21] 4): what script may do to an
//! observer while the observer's own step is delivering to it.
//!
//! The three observers keep the list they are handing to script
//! (`InternalState.delivering`), so that a collection that starts while the
//! list is being wrapped reaches what the unwrapped records and entries hold.
//! Script runs while that list is set, and it can:
//!
//! - disconnect the observer, which frees the block a MutationObserver's
//!   queue and node list are in (`Observing`) - so the list is not kept there;
//! - disconnect another observer that waits for its turn in the same notify;
//! - let go of every record or entry it was handed, and collect: their
//!   wrappers go, and the instances with them, while the list still names
//!   them. The list's own end (dom.callback_sequences.HandedObjects) frees by
//!   slab generation for that reason, and the collector's walk has to read
//!   the list as carefully.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const browser_mod = @import("browser");
const helpers = @import("edges_node_holders_helpers.zig");

/// Script's completion as a string, compared with `expected`.
fn expectScript(page: helpers.Page, expected: []const u8, source: []const u8) !void {
    const got = try page.evaluate(source);
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(expected, got);
}

fn disconnectedDuringDelivery() !void {
    const page = try helpers.Page.open();
    defer page.close();
    // DOM "notify mutation observers" step 6 goes through the observers in
    // creation order and reads each one's record queue when its turn comes
    // (6.1), so `second`, disconnected by `first`, has an empty queue and its
    // callback is not invoked (6.4), while `third` gets its records. The
    // records `first` was handed are its own: disconnect() empties the queue,
    // not the sequence.
    try page.run(
        \\globalThis.log = [];
        \\globalThis.el = document.createElement('div');
        \\globalThis.first = new MutationObserver((records) => {
        \\  if (log.length) { log.push('again ' + records.map(r => r.attributeName)); return; }
        \\  first.disconnect();
        \\  second.disconnect();
        \\  collectNow();
        \\  log.push('first ' + records.map(r => r.attributeName + ':' + r.oldValue + ':' + (r.target === el)));
        \\  log.push('left ' + first.takeRecords().length + second.takeRecords().length);
        \\  first.observe(el, { attributes: true });
        \\  el.setAttribute('data-late', '1');
        \\  collectNow();
        \\});
        \\globalThis.second = new MutationObserver((records) => log.push('second ' + records.length));
        \\globalThis.third = new MutationObserver((records) => log.push('third ' + records.map(r => r.attributeName)));
        \\first.observe(el, { attributes: true, attributeOldValue: true });
        \\second.observe(el, { attributes: true });
        \\third.observe(el, { attributeFilter: ['data-a'] });
        \\el.setAttribute('data-a', '1');
        \\el.setAttribute('data-a', '2');
    );
    try page.settle();
    try expectScript(page, "first data-a:null:true,data-a:1:true; left 00; third data-a,data-a; again data-late", "log.join('; ')");
}

test "node650: a callback disconnects its own observer and another one while its records are delivered" {
    try helpers.onFreshThread(disconnectedDuringDelivery);
}

/// `wrappedBytes()`: the adapter's figure of the instances behind live
/// wrappers that are no node's - it falls when a record's wrapper is
/// collected, so script can tell that its records are gone.
fn wrappedBytes(_: ?*anyopaque, _: []const runtime.JSValue) runtime.EngineError!runtime.JSValue {
    const counters = engine.diagnosticCounters(testing.allocator) catch return .undefined;
    defer testing.allocator.free(counters);
    for (counters) |counter| {
        if (std.mem.eql(u8, counter.name, "wrapped_instance_bytes_live")) return .{ .number = @floatFromInt(counter.value) };
    }
    return .undefined;
}

/// `count` records or entries reach `observer`'s callback in one delivery;
/// it lets all of them go and collects, twice, with new platform objects in
/// between, so freed slots are issued again. `observe` starts it.
fn letGoDuringDelivery(comptime observer: []const u8, comptime observe: []const u8) !void {
    const page = try helpers.Page.open();
    defer page.close();
    const realm = page.browser.getRealm() orelse return error.NoRealm;
    var figure: runtime.BuiltinFunction = .{ .steps = wrappedBytes, .data = null };
    try engine.defineBuiltinFunction(realm, "wrappedBytes", 0, &figure);
    try page.run(
        \\globalThis.log = [];
        \\globalThis.targets = [];
        \\for (let i = 0; i < 200; i++) {
        \\  const d = document.createElement('div');
        \\  d.style.width = '10px'; d.style.height = '10px';
        \\  document.body.appendChild(d);
        \\  targets.push(d);
        \\}
        \\globalThis.letGo = (list) => {
        \\  const n = list.length;
        \\  const before = wrappedBytes();
        \\  list.length = 0;
        \\  collectNow();
        \\  // Each held 200 bytes at the least: their wrappers are gone.
        \\  const gone = before - wrappedBytes() >= n * 200;
        \\  const others = [];
        \\  for (let i = 0; i < 2 * n; i++) others.push(new Event('x'));
        \\  collectNow();
        \\  log.push(n + ' ' + gone + ' ' + others.length);
        \\};
    );
    try page.run("globalThis.o = new " ++ observer ++ "(letGo); " ++ observe);
    try page.settle();
    try expectScript(page, "200 true 400", "log.join('; ')");
    // The observer still delivers, and its nodes are whole.
    try page.run("o.disconnect(); collectNow();");
    try page.settle();
    try expectScript(page, "200 10px", "targets.length + ' ' + targets[199].style.width");
}

fn mutationRecordsLetGo() !void {
    try letGoDuringDelivery("MutationObserver", "targets.forEach(t => o.observe(t, { attributes: true })); targets.forEach(t => t.setAttribute('data-a', '1'));");
}

test "node650: a MutationObserver's callback lets its records go and collects while they are delivered" {
    try helpers.onFreshThread(mutationRecordsLetGo);
}

fn resizeEntriesLetGo() !void {
    try letGoDuringDelivery("ResizeObserver", "targets.forEach(t => o.observe(t));");
}

test "node650: a ResizeObserver's callback lets its entries go and collects while they are delivered" {
    try helpers.onFreshThread(resizeEntriesLetGo);
}

fn intersectionEntriesLetGo() !void {
    try letGoDuringDelivery("IntersectionObserver", "targets.forEach(t => o.observe(t));");
}

test "node650: an IntersectionObserver's callback lets its entries go and collects while they are delivered" {
    try helpers.onFreshThread(intersectionEntriesLetGo);
}

/// Script's completion as a string in `realm`, compared with `expected`; a
/// reported error fails the test.
fn expectIn(realm: runtime.Context, expected: []const u8, source: []const u8) !void {
    const Reports = struct {
        fn report(_: ?*anyopaque, info: *const engine.ErrorInfo) void {
            std.debug.print("reported: {s}\n", .{info.message});
        }
    };
    const got = try engine.evaluateClassicScriptToString(realm, .{ .utf8 = source }, "", null, testing.allocator, .{ .report = Reports.report });
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(expected, got);
}

/// The observer and its callback are an isolated world's, so the only wrapper
/// a record ever has is that world's: no record of the page's realm marks its
/// instance as collected (wrapper_cache noteWrapperCollected), and the end of
/// the delivery frees it, with a finalizer still queued for the world's
/// wrapper. That finalizer must find the slot's generation gone.
fn worldRecordsLetGo() !void {
    const page = try helpers.Page.open();
    defer page.close();
    const realm = page.browser.getRealm() orelse return error.NoRealm;
    const world = try browser_mod.isolated_worlds.createIsolatedWorld(realm, 1, "__node650_delivery__", false);
    var figure: runtime.BuiltinFunction = .{ .steps = wrappedBytes, .data = null };
    try engine.defineBuiltinFunction(world, "wrappedBytes", 0, &figure);
    try expectIn(world, "ok",
        \\globalThis.log = [];
        \\globalThis.o = new MutationObserver((records) => {
        \\  const n = records.length;
        \\  const before = wrappedBytes();
        \\  records.length = 0;
        \\  TestUtils.gc();
        \\  const gone = before - wrappedBytes() >= n * 200;
        \\  const others = [];
        \\  for (let i = 0; i < 2 * n; i++) others.push(new Event('x'));
        \\  TestUtils.gc();
        \\  log.push(n + ' ' + gone + ' ' + others.length);
        \\});
        \\o.observe(document.body, { attributes: true });
        \\'ok'
    );
    try page.run("for (let i = 0; i < 200; i++) document.body.setAttribute('data-a', i);");
    try page.settle();
    try page.run("collectNow();");
    try page.settle();
    try expectIn(world, "200 true 400", "log.join('; ')");
    try expectIn(world, "ok", "o.disconnect(); 'ok'");
}

test "node650: an isolated world's callback lets its records go and collects while they are delivered" {
    try helpers.onFreshThread(worldRecordsLetGo);
}
