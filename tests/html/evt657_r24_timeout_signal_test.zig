//! Lane evt657 round 24 (GitHub #947): what keeps the signal of `AbortSignal.timeout()`.
//!
//! DOM 3.2, timeout(milliseconds) step 3: "For the duration of this timeout, if signal has any event listeners registered for its
//! abort event, there must be a strong reference from global to signal." It was held from the start, whoever listened, by a hold
//! taken before it had a wrapper: so a page that gives each of its requests a timeout kept every signal, its timer and what hung
//! from it until the time was over, and the wrapper of each was made the long way. 12,000 instructions a call, where Chrome 160
//! takes 4,100.
//!
//! The first test drops signals that nothing waits for. The others keep nothing of a signal but what is to happen when its time is
//! over: a listener, an algorithm, a signal that follows it - with something to do itself, or in script's hands - and look after
//! the collections that it is still there, or that it is heard.

const std = @import("std");
const testing = std.testing;
const engine = @import("engine");
const browser_mod = @import("browser");
const helpers = @import("edges_node_holders_helpers.zig");
const give_up = @import("give_up");

/// Live slab slots of `browser` whose interface is AbortSignal.
fn liveSignals(browser: *browser_mod.Browser) usize {
    var count: usize = 0;
    var live_slots = browser.scope.slab.iterateLive();
    while (live_slots.next()) |instance| {
        if (std.mem.eql(u8, instance.vtable.name, "AbortSignal")) count += 1;
    }
    return count;
}

/// The timers that wait in the page's window for a signal's time.
fn waiting(browser: *browser_mod.Browser) !usize {
    return engine.mainRealmOf(browser.getRealm() orelse return error.NoRealm).objects(.timeout_steps).items.len;
}

/// What script let go of is found dead, and gone.
fn collect(page: helpers.Page) !void {
    for (0..3) |_| {
        try page.run("collectNow();");
        try page.turn();
    }
}

/// How many of a hundred that `make` leaves may still be named by an old word of the stack.
const may_stay = 8;

fn nobodyWaits() !void {
    const page = try helpers.Page.open();
    defer page.close();
    for ([_][]const u8{
        "AbortSignal.timeout(1e8)",
        "AbortSignal.timeout(1e8).aborted",
        // Listened to no more.
        "((signal) => { signal.addEventListener('abort', f); signal.removeEventListener('abort', f); })(AbortSignal.timeout(1e8))",
        "((signal) => { signal.onabort = f; signal.onabort = null; })(AbortSignal.timeout(1e8))",
        // For something else.
        "AbortSignal.timeout(1e8).addEventListener('ping', f)",
        // The one that follows it is dropped as well, and has nothing to do.
        "AbortSignal.any([AbortSignal.timeout(1e8)])",
    }) |make| {
        const signals = liveSignals(page.browser);
        const timers = try waiting(page.browser);
        const source = try std.fmt.allocPrint(testing.allocator, "globalThis.f ??= () => {{}}; (() => {{ for (let i = 0; i < 100; i++) {s}; }})();", .{make});
        defer testing.allocator.free(source);
        try page.run(source);
        try testing.expect(try waiting(page.browser) >= timers + 100);
        try collect(page);
        errdefer std.debug.print("{s}: {d} signals of 100 are left, and {d} timers\n", .{ make, liveSignals(page.browser) - signals, (waiting(page.browser) catch 0) - timers });
        try testing.expect(liveSignals(page.browser) <= signals + may_stay);
        try testing.expect(try waiting(page.browser) <= timers + may_stay);
    }
}

test "evt657 r24: a timeout signal that nothing waits for goes with script's last reference, and its timer with it" {
    try helpers.onFreshThread(nobodyWaits);
}

fn somebodyWaits() !void {
    const page = try helpers.Page.open();
    defer page.close();
    const Case = struct { make: []const u8, signals: usize = 100 };
    for ([_]Case{
        .{ .make = "AbortSignal.timeout(1e8).addEventListener('abort', () => {})" },
        .{ .make = "AbortSignal.timeout(1e8).onabort = () => {}" },
        // The listener goes when the time is over: an abort algorithm.
        .{ .make = "document.body.addEventListener('ping', () => {}, { signal: AbortSignal.timeout(1e8) })" },
        // One that follows it has something to do, or script has it.
        .{ .make = "AbortSignal.any([AbortSignal.timeout(1e8)]).onabort = () => {}", .signals = 200 },
        .{ .make = "AbortSignal.any([AbortSignal.any([AbortSignal.timeout(1e8)])]).onabort = () => {}", .signals = 200 },
        .{ .make = "kept.push(AbortSignal.any([AbortSignal.timeout(1e8), new AbortController().signal]))", .signals = 200 },
        .{ .make = "kept.push(new Request('about:blank', { signal: AbortSignal.timeout(1e8) }))", .signals = 200 },
    }) |case| {
        const signals = liveSignals(page.browser);
        const timers = try waiting(page.browser);
        const source = try std.fmt.allocPrint(testing.allocator, "globalThis.kept ??= []; (() => {{ for (let i = 0; i < 100; i++) {s}; }})();", .{case.make});
        defer testing.allocator.free(source);
        try page.run(source);
        try collect(page);
        errdefer std.debug.print("{s}: {d} signals and {d} timers\n", .{ case.make, liveSignals(page.browser) - signals, (waiting(page.browser) catch 0) - timers });
        try testing.expect(liveSignals(page.browser) >= signals + case.signals);
        try testing.expectEqual(timers + 100, try waiting(page.browser));
        // What script had goes before the next count begins.
        try page.run("kept.length = 0;");
        try collect(page);
    }
}

test "evt657 r24: a timeout signal that something waits for is kept, whatever script lets go of" {
    try helpers.onFreshThread(somebodyWaits);
}

fn heardInTime() !void {
    const page = try helpers.Page.open();
    defer page.close();
    // Each is let go of; what it says goes to `said`. A signal that script polls says it by itself.
    try page.run(
        \\globalThis.said = [];
        \\const say = (what) => (e) => { said.push(what + ':' + e.target.reason.name + ':' + e.isTrusted); };
        \\(() => {
        \\  AbortSignal.timeout(20).addEventListener('abort', say('listener'));
        \\  AbortSignal.timeout(20).onabort = say('handler');
        \\  AbortSignal.any([AbortSignal.timeout(20)]).onabort = say('follower');
        \\  const late = AbortSignal.timeout(20); const early = AbortSignal.any([late]); early.onabort = say('of two'); late.onabort = say('and its source');
        \\  globalThis.polled = AbortSignal.timeout(20);
        \\  globalThis.followed = AbortSignal.any([AbortSignal.timeout(20)]);
        \\  globalThis.pings = 0; document.body.addEventListener('ping', () => { pings++; }, { signal: AbortSignal.timeout(20) });
        \\  // A listener that lets go of the last thing that waits, in the steps themselves.
        \\  const once = AbortSignal.timeout(20); once.addEventListener('abort', function hear(e) { e.target.removeEventListener('abort', hear); say('once')(e); TestUtils.gc(); });
        \\})();
        \\TestUtils.gc(); TestUtils.gc();
    );
    const deadline: give_up.Deadline = .default();
    while (true) {
        _ = try page.browser.runEventLoopBlocking(20);
        const all = try page.evaluate("said.length >= 6 && polled.aborted && followed.aborted ? 'yes' : 'no'");
        defer testing.allocator.free(all);
        if (std.mem.eql(u8, all, "yes")) break;
        try deadline.check("the time of eight signals to be over");
        try page.run("TestUtils.gc();");
    }
    const said = try page.evaluate("said.sort().join(' ') + '|' + polled.reason.name + '|' + followed.reason.name + '|' + (polled.reason instanceof DOMException) + '|' + (document.body.dispatchEvent(new Event('ping')), pings)");
    defer testing.allocator.free(said);
    try testing.expectEqualStrings("and its source:TimeoutError:true follower:TimeoutError:true handler:TimeoutError:true listener:TimeoutError:true of two:TimeoutError:true once:TimeoutError:true|TimeoutError|TimeoutError|true|0", said);
    // Nothing of them waits any more, and they go.
    try testing.expectEqual(@as(usize, 0), try waiting(page.browser));
    try page.run("polled = followed = null;");
    try collect(page);
    try testing.expect(liveSignals(page.browser) <= may_stay);
}

test "evt657 r24: a timeout signal is heard when its time is over, by whoever waits for it, and goes then" {
    try helpers.onFreshThread(heardInTime);
}

/// One signal that a page gives all its requests is followed by many, which come and go: each that has something to do keeps it.
fn followedByMany() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\globalThis.heard = 0; globalThis.all = [];
        \\(() => {
        \\  const shared = AbortSignal.timeout(1e8);
        \\  for (let i = 0; i < 300; i++) { const own = AbortSignal.any([shared, new AbortController().signal]); own.hear = () => { heard++; }; own.addEventListener('abort', own.hear); if (i % 3 === 0) all.push(own); }
        \\})();
    );
    const signals = liveSignals(page.browser);
    try collect(page);
    // Every one listens, so each is kept by the shared one, and that by its timer.
    try testing.expectEqual(@as(usize, 1), try waiting(page.browser));
    try testing.expect(liveSignals(page.browser) >= 301);
    // Those that script has stop listening and go, with nothing lost of the others.
    try page.run("for (const own of all) own.removeEventListener('abort', own.hear); all.length = 0;");
    try collect(page);
    try testing.expectEqual(@as(usize, 1), try waiting(page.browser));
    try testing.expect(liveSignals(page.browser) <= signals - 100 + may_stay);
    try testing.expect(liveSignals(page.browser) >= 201);
}

test "evt657 r24: a timeout signal is kept as long as one of those that follow it has something to do" {
    try helpers.onFreshThread(followedByMany);
}
