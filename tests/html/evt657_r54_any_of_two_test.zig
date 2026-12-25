//! Lane evt657 round 54 (GitHub #1179): `AbortSignal.any([a, b])`, a request's time limit beside the button that cancels it.
//!
//! A signal that follows one other had the other in its own block, and one that follows two had them in a block of its own, whose
//! signal then ended through every level of its interface when a collection found it dead: 5,300 instructions where one source takes
//! 2,560, and Chrome 160 takes 2,980 for two.
//!
//! The first tests count blocks and ends. The last one holds signals of any number of sources to what DOM 3.3 says of them, beside a
//! model in script, with collections between: which are aborted, by whom, with what reason, and who hears of it in what order; and that
//! one which only its sources keep is there for as long as they can abort it and somebody listens, and no longer.

const h = @import("refcount_holders_helpers.zig");
const std = h.std;
const testing = h.testing;
const engine = @import("engine");

fn blocksNow(page: h.Page) !usize {
    const stats = (page.browser.scope.existingHeapEngine() orelse return error.NoEngine).stats();
    return stats.node.live_blocks + stats.satellite.live_blocks + stats.objects.live_blocks + stats.general_objects.live_blocks + stats.bytes.live_blocks;
}

/// How many blocks more the heap holds for a thousand of what `maker` makes, which the page keeps.
fn keptPerThousand(page: h.Page, comptime maker: []const u8) !usize {
    try page.run("globalThis.keep = []; globalThis.make = (n) => { for (let i = 0; i < n; i++) keep.push(" ++ maker ++ "); }; make(3000); keep.length = 0;");
    for (0..2) |_| try page.collect();
    try page.run("make(100)");
    const before = try blocksNow(page);
    try page.run("make(1000)");
    const after = try blocksNow(page);
    try page.run("keep.length = 0");
    return after -| before;
}

const pair = "const a = new AbortController().signal, b = new AbortController().signal;";

fn noBlock() !void {
    const page = try h.Page.open();
    defer page.close();
    const apart = try keptPerThousand(page, "(() => { " ++ pair ++ " return [a, b, AbortSignal.abort(1), AbortSignal.abort(2)]; })()");
    const following = try keptPerThousand(page, "(() => { " ++ pair ++ " return [a, b, AbortSignal.any([a, b]), AbortSignal.any([b, a])]; })()");
    errdefer std.debug.print("a thousand pairs with two signals each: {d} blocks where those follow them, {d} where not\n", .{ following, apart });
    try testing.expect(following <= apart + 50);
}

test "evt657 r54: a signal that follows two others, and one that two follow, keep no list in a block of its own" {
    try h.onFreshThread(noBlock);
}

fn plainEnds() !usize {
    const counters = try engine.diagnosticCounters(testing.allocator);
    defer testing.allocator.free(counters);
    for (counters) |counter| if (std.mem.eql(u8, counter.name, "plain_object_ends")) return @intCast(counter.value);
    return error.CounterMissing;
}

const Dropped = struct { what: []const u8, script: []const u8, ends: usize };

const rounds = 1000;

const dropped = [_]Dropped{
    .{ .what = "of two that stay", .script = "AbortSignal.any(two);", .ends = 1 },
    .{ .what = "of five that stay", .script = "AbortSignal.any(five);", .ends = 1 },
    .{ .what = "of one that follows five", .script = "AbortSignal.any([follower]);", .ends = 1 },
    .{ .what = "of two that go with it", .script = pair ++ " AbortSignal.any([a, b]);", .ends = 3 },
    .{ .what = "ten of one that goes with them", .script = "const a = new AbortController().signal; for (let k = 0; k < 10; k++) AbortSignal.any([a, two[0]]);", .ends = 11 },
};

fn endPlainly() !void {
    const page = try h.Page.open();
    defer page.close();
    try page.run("globalThis.controllers = [1, 2, 3, 4, 5].map(() => new AbortController()); globalThis.five = controllers.map((c) => c.signal); globalThis.two = five.slice(0, 2); globalThis.follower = AbortSignal.any(five);");
    var failed = false;
    for (dropped) |case| {
        const source = try std.fmt.allocPrint(testing.allocator, "(function () {{ for (let i = 0; i < {d}; i++) {{ {s} }} }})(); TestUtils.gc();", .{ rounds, case.script });
        defer testing.allocator.free(source);
        try page.run(source);
        const before = try plainEnds();
        for (0..3) |_| try page.run(source);
        const ended = try plainEnds() - before;
        if (ended >= 3 * rounds * case.ends * 9 / 10) continue;
        std.debug.print("{s}: {d} of {d} ended plainly\n", .{ case.what, ended, 3 * rounds * case.ends });
        failed = true;
    }
    try testing.expect(!failed);
}

test "evt657 r54: a signal that nobody listens to ends with no destruction chain, however many it follows or follow it" {
    try h.onFreshThread(endPlainly);
}

/// DOM 3.3 beside a model of it. A signal is `{ of, follows, ... }` here: `follows`, the sources of its own (the sources of those it was
/// made from); `order`, who follows a source, as long as they are not aborted, in the order they came.
const beside =
    \\globalThis.wrong = [];
    \\let seed = 20261224;
    \\const below = (n) => { seed = (seed * 1103515245 + 12345) % 2147483648; return Math.floor(seed / 65536) % n; };
    \\const is = (what, got, want) => { if (got !== want && wrong.length < 5) wrong.push(what + ': ' + got + ' for ' + want); };
    \\globalThis.round = (collect) => {
    \\  const heard = [], sources = [], followers = [];
    \\  let made = 0;
    \\  const listen = (one) => { if (!one.of) return; const { id } = one, { of } = one; of.addEventListener('abort', (e) => { heard.push(id + ' ' + e.target.reason + (e.target.aborted ? '' : ' not aborted')); }); one.heard = true; };
    \\  for (let i = 0; i < 6; i++) { const controller = new AbortController(); sources.push({ id: 's' + i, controller, of: controller.signal, order: [], reason: null, heard: false }); if (below(2)) listen(sources[i]); }
    \\  const follow = () => {
    \\    // Of none, one, two, or up to seven: sources, some twice, and signals that follow others.
    \\    const from = [], count = [0, 1, 1, 2, 2, 2, 3, 7][below(8)];
    \\    for (let k = 0; k < count; k++) { const held = followers.filter((f) => f.of); from.push(below(3) || !held.length ? sources[below(sources.length)] : held[below(held.length)]); }
    \\    const one = { id: 'f' + made++, of: AbortSignal.any(from.map((f) => f.of)), follows: [], reason: null, heard: false };
    \\    const over = from.find((f) => f.reason);
    \\    if (over) one.reason = over.reason;
    \\    else for (const f of from) for (const s of f.follows ?? [f]) if (!one.follows.includes(s)) { one.follows.push(s); s.order.push(one); }
    \\    followers.push(one);
    \\    is(one.id + ' as it is made', one.of.aborted + ' ' + one.of.reason, !!one.reason + ' ' + (one.reason ?? undefined));
    \\    if (below(2)) listen(one);
    \\  };
    \\  const abort = (source) => {
    \\    heard.length = 0;
    \\    const reason = 'by ' + source.id, want = [];
    \\    if (!source.reason) {
    \\      const all = [source, ...source.order.filter((f) => !f.reason)];
    \\      for (const one of all) one.reason = reason;
    \\      for (const one of all) if (one.heard) want.push(one.id + ' ' + reason);
    \\    }
    \\    source.controller.abort(reason);
    \\    is('those who hear ' + reason, heard.join(), want.join());
    \\  };
    \\  for (let step = 0; step < 60; step++) {
    \\    const kind = below(10);
    \\    if (kind < 6) follow();
    \\    else if (kind < 8 && followers.length) {
    \\      // Script lets go of one: its sources alone keep it, if somebody listens.
    \\      followers[below(followers.length)].of = null;
    \\    } else if (kind === 8 && step > 20) abort(sources[below(sources.length)]);
    \\    else if (collect && kind === 9) TestUtils.gc();
    \\  }
    \\  for (const one of followers) if (one.of) is(one.id + ' at the end', one.of.aborted + ' ' + one.of.reason, !!one.reason + ' ' + (one.reason ?? undefined));
    \\  if (collect) TestUtils.gc();
    \\  for (const source of sources) abort(source);
    \\  for (const one of [...followers, ...sources]) if (one.of) is(one.id + ' when all are over', one.of.reason, one.reason ?? undefined);
    \\};
;

fn asTheModel() !void {
    const page = try h.Page.open();
    defer page.close();
    try page.run(beside);
    try page.run("for (let i = 0; i < 40; i++) round(false);");
    for (0..4) |_| {
        try page.run("for (let i = 0; i < 10; i++) round(true);");
        _ = try page.browser.runEventLoopBlocking(20);
    }
    try page.run("if (wrong.length) throw new Error(wrong.join('; '));");
}

test "evt657 r54: signals of any number of sources are aborted, and heard, as the standard says, with collections between" {
    try h.onFreshThread(asTheModel);
}

fn noLonger() !void {
    const page = try h.Page.open();
    defer page.close();
    // `kept`: heard, of sources that stay. The others go: one that nobody listens to, one whose listener left, one whose sources went,
    // one that is aborted already.
    try page.run(
        \\globalThis.controllers = [new AbortController(), new AbortController(), new AbortController()];
        \\globalThis.refs = {};
        \\globalThis.told = [];
        \\(function () {
        \\  const stay = controllers.map((c) => c.signal), over = new AbortController(), gone = () => [new AbortController().signal, new AbortController().signal];
        \\  for (const n of [1, 2, 3]) {
        \\    const from = stay.slice(0, n), f = () => {};
        \\    const make = { kept: AbortSignal.any(from), unheard: AbortSignal.any(from), left: AbortSignal.any(from), orphan: AbortSignal.any(gone().slice(0, n)), over: AbortSignal.any([...from, over.signal]) };
        \\    for (const [name, signal] of Object.entries(make)) { refs[name + n] = new WeakRef(signal); if (name !== 'unheard') signal.addEventListener('abort', name === 'left' ? f : () => told.push(name + n)); }
        \\    make.left.removeEventListener('abort', f);
        \\  }
        \\  over.abort('at once');
        \\})();
    );
    // Whether a signal is there is asked in a task of its own: an ask keeps it to the end of the job.
    for (0..4) |_| try page.collect();
    const there = try page.browser.current_context.?.evaluateScriptToString("Object.keys(refs).filter((name) => refs[name].deref()).join() + '|' + told.join()", testing.allocator);
    defer testing.allocator.free(there);
    try testing.expectEqualStrings("kept1,kept2,kept3|over1,over2,over3", there);
    try page.run("told.length = 0; controllers[2].abort(3); controllers[0].abort(1);");
    const heard = try page.browser.current_context.?.evaluateScriptToString("told.join()", testing.allocator);
    defer testing.allocator.free(heard);
    try testing.expectEqualStrings("kept3,kept1,kept2", heard);
    for (0..4) |_| try page.collect();
    const left = try page.browser.current_context.?.evaluateScriptToString("Object.keys(refs).filter((name) => refs[name].deref()).join()", testing.allocator);
    defer testing.allocator.free(left);
    try testing.expectEqualStrings("", left);
}

test "evt657 r54: a signal that somebody listens to stays with its sources, and any other goes when script has let go of it" {
    try h.onFreshThread(noLonger);
}
