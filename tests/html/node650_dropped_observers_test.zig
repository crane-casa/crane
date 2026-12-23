//! An observer script dropped while it observes still hears, and one it disconnected goes (GitHub #650, [ruling node650-56]).
//!
//! DOM 4.3 keeps a MutationObserver while a node lists it, Resize Observer 3.5 a ResizeObserver while it observes. Crane says
//! so to a FULL collection by what the walk traces from the node, and by a hold of the wrapper for a ResizeObserver; a YOUNG
//! one drops an unmodified wrapper nothing of script names, unless its reference says that it may not. These pin both
//! sides of that for both interfaces, with collections of one kind alone: whatever tells a young collection, and whenever it
//! does, an observer that observes is not dropped by it, and one that stopped is.
//!
//! tests/html is one executable: the engine may already be started.
const std = @import("std");
const testing = std.testing;
const bind621_page = @import("bind621_page.zig");
const loop_settle = @import("loop_settle.zig");
const Fixture = bind621_page.Fixture;

/// Objects that die young, each escaping into an array that is let go every thousand: a few scavenges.
const churn = "(() => { let keep = []; for (let i = 0; i < 700000; i++) { keep.push({ i }); if (keep.length > 1000) keep = []; } })(); 'ok'";

/// How many collections of each kind the agent has run.
const Collections = struct {
    young: i64,
    full: i64,

    fn now(fixture: *Fixture) !Collections {
        return .{ .young = try fixture.counter("minor_gc_count"), .full = try fixture.counter("full_gc_count") };
    }
};

/// One young collection: what it finds alive is young still.
fn aYoungOne(fixture: *Fixture) !void {
    const before = try Collections.now(fixture);
    for (0..200) |_| {
        try fixture.expectOk("(() => { let keep = []; for (let i = 0; i < 20000; i++) { keep.push({ i }); if (keep.length > 1000) keep = []; } })(); 'ok'");
        if ((try Collections.now(fixture)).young != before.young) break;
    } else return error.NoYoungCollection;
    try testing.expectEqual(before.young + 1, (try Collections.now(fixture)).young);
}

/// Two young collections or more. (A full one V8 starts meanwhile finds what they left.)
fn youngOnes(fixture: *Fixture) !void {
    const before = try Collections.now(fixture);
    // The job that made the objects is over: nothing of it is on the stack.
    for (0..20) |_| {
        try fixture.expectOk(churn);
        if ((try Collections.now(fixture)).young >= before.young + 2) break;
    } else return error.NoYoungCollection;
}

fn fullOnes(fixture: *Fixture) !void {
    const before = try Collections.now(fixture);
    try fixture.collect();
    try testing.expect((try Collections.now(fixture)).full > before.full);
}

const Kind = struct {
    name: []const u8,
    observe: []const u8,
    change: []const u8,
    /// Whether one that heard of a change hears of the next: with no renderer every size is 0 by 0 (docs/platform-protocol.md
    /// 6.9), and a ResizeObserver hears that of each target once.
    again: bool,
};

const kinds = [_]Kind{
    .{ .name = "MutationObserver", .observe = "o.observe(target, { attributes: true });", .change = "target.setAttribute('title', String(k));", .again = true },
    .{ .name = "ResizeObserver", .observe = "o.observe(target);", .change = "target.style.width = (100 + k) + 'px';", .again = false },
};

const setup =
    \\globalThis.target = document.body.appendChild(document.createElement('div')); target.style.width = '100px'; target.style.height = '20px';
    \\globalThis.k = 0; globalThis.heard = 0; globalThis.other = 0;
    \\'ok'
;

fn hears(comptime kind: Kind, comptime collect: fn (*Fixture) anyerror!void) !void {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(setup);
    for (1..4) |round| {
        // Three more that nothing names: one alone, one of two targets of which one goes, one that began again.
        try fixture.expectOk("(() => { const o = new " ++ kind.name ++ "(() => { heard++; }); " ++ kind.observe ++ " })();" ++
            "(() => { const o = new " ++ kind.name ++ "(() => { heard++; }); " ++ kind.observe ++ " { const target = document.createElement('p'); " ++ kind.observe ++ " } })();" ++
            "(() => { const o = new " ++ kind.name ++ "(() => { heard++; }); " ++ kind.observe ++ " o.disconnect(); " ++ kind.observe ++ " })(); 'ok'");
        // Before the loop turns, so before any of them has heard anything.
        try collect(&fixture);
        try fixture.expectOk("heard = 0; k++; " ++ kind.change ++ " 'ok'");
        try loop_settle.settle(fixture.browser);
        var want: [64]u8 = undefined;
        const hearing: usize = if (kind.again) 3 * round else 3;
        try fixture.expectOk(try std.fmt.bufPrint(&want, "heard === {d} ? 'ok' : 'heard by ' + heard", .{hearing}));
    }
}

fn goes(comptime kind: Kind, comptime collect: fn (*Fixture) anyerror!void) !void {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(setup);
    const round = "(() => { for (let i = 0; i < 300; i++) { const o = new " ++ kind.name ++ "(() => { other++; }); " ++ kind.observe ++ " o.disconnect(); } })(); 'ok'";
    // What the page keeps for them once is made.
    try fixture.expectOk(round);
    try collect(&fixture);
    try loop_settle.settle(fixture.browser);
    const before = try fixture.counter("wrapper_cache_entries");
    try fixture.expectOk(round);
    try collect(&fixture);
    try loop_settle.settle(fixture.browser);
    const left = try fixture.counter("wrapper_cache_entries") - before;
    errdefer std.debug.print("{s}: {d} of 300 left\n", .{ kind.name, left });
    try testing.expect(left <= 8);
    try fixture.expectOk("k++; " ++ kind.change ++ " 'ok'");
    try loop_settle.settle(fixture.browser);
    try fixture.expectOk("other === 0 ? 'ok' : 'heard ' + other");
}

test "an observer script dropped while it observes hears after young collections" {
    inline for (kinds) |kind| try hears(kind, youngOnes);
}

test "an observer script dropped while it observes hears after full collections" {
    inline for (kinds) |kind| try hears(kind, fullOnes);
}

test "an observer script disconnected and dropped goes with a young collection" {
    inline for (kinds) |kind| try goes(kind, youngOnes);
}

test "an observer script disconnected and dropped goes with a full collection" {
    inline for (kinds) |kind| try goes(kind, fullOnes);
}

/// Observing through a young collection and disconnected after it: what told that collection is taken back.
fn goesAfter(comptime kind: Kind) !void {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(setup);
    const before = try fixture.counter("wrapper_cache_entries");
    try fixture.expectOk("globalThis.held = Array.from({ length: 300 }, () => { const o = new " ++ kind.name ++ "(() => {}); " ++ kind.observe ++ " return o; }); 'ok'");
    try loop_settle.settle(fixture.browser);
    // Once, not twice: past its second an object is old, and a full collection's to find.
    try aYoungOne(&fixture);
    try fixture.expectOk("(() => { for (const o of held) o.disconnect(); held = null; })(); 'ok'");
    try youngOnes(&fixture);
    try youngOnes(&fixture);
    try loop_settle.settle(fixture.browser);
    const left = try fixture.counter("wrapper_cache_entries") - before;
    errdefer std.debug.print("{s}: {d} of 300 left\n", .{ kind.name, left });
    // The realm's own first wrappers of the round: its target, its style.
    try testing.expect(left <= 20);
}

test "an observer that observed through a young collection and was disconnected after it goes with a young one" {
    inline for (kinds) |kind| try goesAfter(kind);
}
