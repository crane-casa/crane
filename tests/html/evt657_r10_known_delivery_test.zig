//! Lane evt657 round 10 (GitHub #662): a mutation observer's callback is
//! invoked by the engine's short call for a callback its caller knows
//! (engine.CallbackFunction.script_function, .this_rooted).
//!
//! DOM "notify mutation observers" keeps each observer it notifies until its
//! callback has returned, and the callback is most often a script function of
//! the observer's own realm: so the call is handed the wrapper the observer
//! has, as `this` and as the second argument, and makes the Array of the
//! records itself, in the realm it has entered once. The first two tests
//! count the calls (Debug builds: the diagnostic counter
//! callback_known_calls); all of them pin what a delivery hands over,
//! whichever way it goes.

const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const helpers = @import("edges_node_holders_helpers.zig");

/// `knownCalls()` of the page: how many callbacks the short call has invoked.
fn knownCalls(_: ?*anyopaque, _: []const runtime.JSValue) runtime.EngineError!runtime.JSValue {
    const counters = engine.diagnosticCounters(testing.allocator) catch return .undefined;
    defer testing.allocator.free(counters);
    for (counters) |counter| {
        if (std.mem.eql(u8, counter.name, "callback_known_calls")) return .{ .number = @floatFromInt(counter.value) };
    }
    return .undefined;
}

const known_calls: runtime.BuiltinFunction = .{ .steps = knownCalls, .data = null };

fn open() !helpers.Page {
    const page = try helpers.Page.open();
    errdefer page.close();
    try engine.defineBuiltinFunction(page.browser.getRealm() orelse return error.NoRealm, "knownCalls", 0, &known_calls);
    try page.run("globalThis.log = []; globalThis.el = document.createElement('div');");
    return page;
}

/// Run `source`, whose observers are notified as the script ends, then
/// compare what they logged; `short` of the deliveries took the short call.
fn deliver(page: helpers.Page, comptime source: []const u8, expected: []const u8, comptime short: []const u8) !void {
    try page.run("globalThis.before = knownCalls(); " ++ source);
    try page.settle();
    const got = try page.evaluate("log.splice(0).join('|') + ' short ' + (knownCalls() - before)");
    defer testing.allocator.free(got);
    const wanted = try std.fmt.allocPrint(testing.allocator, "{s} short {s}", .{ expected, if (builtin.mode == .debug) short else "0" });
    defer testing.allocator.free(wanted);
    try testing.expectEqualStrings(wanted, got);
}

fn byTheShortCall() !void {
    const page = try open();
    defer page.close();
    try deliver(page,
        \\globalThis.mo = new MutationObserver(function (records, observer) {
        \\  log.push([this === mo, observer === mo, arguments.length, Array.isArray(records), Object.getPrototypeOf(records) === Array.prototype,
        \\    records.length, records.every((r) => r instanceof MutationRecord && r.target === el), records.map((r) => r.attributeName).join('')].join());
        \\});
        \\mo.observe(el, { attributes: true });
        \\el.setAttribute('a', '1');
    , "true,true,2,true,true,1,true,a", "1");
    // More records than the call holds in place, in their order.
    try deliver(page, "for (const n of 'abcdefghij') el.setAttribute(n, '2');", "true,true,2,true,true,10,true,abcdefghij", "1");
    // Two observers, each its own call.
    try deliver(page,
        \\const other = new MutationObserver((records, observer) => log.push([records.length, observer === other].join()));
        \\other.observe(el, { attributes: true });
        \\el.setAttribute('k', '3');
    , "true,true,2,true,true,1,true,k|1,true", "2");
}

test "evt657 r10: a script function of the observer's realm is handed its records by the short call" {
    try helpers.onFreshThread(byTheShortCall);
}

fn byTheGenericCall() !void {
    const page = try open();
    defer page.close();
    try deliver(page,
        \\const f = function (records) { log.push(this instanceof MutationObserver ? 'mo' : this.name, records.length); };
        \\for (const callback of [new Proxy(f, {}), f.bind({ name: 'bound' })]) new MutationObserver(callback).observe(el, { attributes: true });
        \\const frame = document.body.appendChild(document.createElement('iframe')).contentWindow;
        \\globalThis.framed = new MutationObserver(frame.Function('records', 'this.made = records;'));
        \\framed.observe(el, { attributes: true });
        \\el.setAttribute('a', '1');
    , "mo|1|bound|1", "0");
    // The frame's callback is handed an Array of the frame's.
    const got = try page.evaluate("[framed.made.length, framed.made[0].target === el, Object.getPrototypeOf(framed.made) === Array.prototype].join()");
    defer testing.allocator.free(got);
    try testing.expectEqualStrings("1,true,false", got);
}

test "evt657 r10: what is no script function of the observer's realm is handed its records by the generic call" {
    try helpers.onFreshThread(byTheGenericCall);
}

fn collectionsInside() !void {
    const page = try open();
    defer page.close();
    try deliver(page,
        \\new MutationObserver(function (records, observer) {
        \\  // Nothing but the notify has the observer once it lets the element go.
        \\  observer.disconnect();
        \\  collectNow();
        \\  this.mark = 'kept';
        \\  records[0].mark = 'record';
        \\  collectNow();
        \\  log.push(observer.mark, records[0].mark, records[1].attributeName, records.length);
        \\  records.length = 1;
        \\  collectNow();
        \\  log.push(records[0].mark, observer.takeRecords().length);
        \\}).observe(el, { attributes: true });
        \\el.setAttribute('a', '1');
        \\el.setAttribute('b', '1');
    , "kept|record|b|2|record|0", "1");
}

test "evt657 r10: a delivery's records and its observer outlast a collection inside the callback" {
    try helpers.onFreshThread(collectionsInside);
}

fn exceptionBetweenObservers() !void {
    const page = try open();
    defer page.close();
    try deliver(page,
        \\self.addEventListener('error', (e) => { log.push('error ' + e.error.message + (e.lineno > 0)); e.preventDefault(); });
        \\new MutationObserver(() => { Promise.resolve().then(() => log.push('micro')); log.push('first'); throw new Error('boom'); }).observe(el, { attributes: true });
        \\new MutationObserver(() => log.push('second')).observe(el, { attributes: true });
        \\Promise.resolve().then(() => log.push('before'));
        \\el.setAttribute('a', '1');
    , "before|first|error boomtrue|second|micro", "2");
}

test "evt657 r10: what a delivery's callback throws is reported, the next observer is notified, and microtasks wait for the checkpoint" {
    try helpers.onFreshThread(exceptionBetweenObservers);
}
