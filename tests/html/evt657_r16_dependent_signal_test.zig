//! Lane evt657 round 16 (GitHub #927): a signal that follows one other, `AbortSignal.any([signal])`, asks the heap for nothing
//! but itself.
//!
//! Each side had a list of the other in a block of its own, "source signals" and "dependent signals" (DOM 3.3). Most signals of
//! `any()` have a source or two, most sources one signal that follows them, and a block that comes and goes takes 1,700
//! instructions of the hardened heap: of the 23,800 of `AbortSignal.any([signal])`, 3,400 were those two. The first entry of
//! each list is in the signal now (infra.FirstInPlaceList). A third block held the list of its listeners, empty: a signal that
//! follows another hears of them (dom.event_listener_changes), and a list that is watched had a block for that.
//!
//! The first test counts the blocks of signals that a page keeps; the second has one signal followed by many, most of which
//! go, before it is aborted.

const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

/// The blocks that the Browser's heap holds now, in every partition.
fn blocksNow(page: helpers.Page) !usize {
    const stats = (page.browser.scope.existingHeapEngine() orelse return error.NoEngine).stats();
    return stats.node.live_blocks + stats.satellite.live_blocks + stats.objects.live_blocks + stats.general_objects.live_blocks + stats.bytes.live_blocks;
}

/// How many blocks more the heap holds for each thousand things that `maker` makes and the page keeps.
fn keptPerThousand(page: helpers.Page, comptime maker: []const u8) !usize {
    try page.run("globalThis.keep = []; globalThis.make = (n) => { for (let i = 0; i < n; i++) keep.push(" ++ maker ++ "); }; make(3000); keep.length = 0;");
    for (0..2) |_| {
        try page.run("collectNow();");
        try page.settle();
    }
    try page.run("make(100)");
    const before = try blocksNow(page);
    try page.run("make(1000)");
    const after = try blocksNow(page);
    try page.run("keep.length = 0");
    return after -| before;
}

fn followsWithNoBlock() !void {
    const page = try helpers.Page.open();
    defer page.close();
    const apart = try keptPerThousand(page, "(() => { const { signal } = new AbortController(); return [signal, AbortSignal.abort(1)]; })()");
    const following = try keptPerThousand(page, "(() => { const { signal } = new AbortController(); return [signal, AbortSignal.any([signal])]; })()");
    if (following > apart + 50) std.debug.print("a thousand signals that each follow another: {d} blocks, and that follow none {d}\n", .{ following, apart });
    try testing.expect(following <= apart + 50);
}

test "evt657 r16: a signal that follows one other, and that other, keep no list in a block of its own" {
    try helpers.onFreshThread(followsWithNoBlock);
}

fn followedByMany() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\globalThis.log = [];
        \\globalThis.source = new AbortController();
        \\globalThis.other = new AbortController();
        \\globalThis.follow = (n) => {
        \\  for (let i = 0; i < n; i++) {
        \\    const signal = i % 5 ? AbortSignal.any([source.signal]) : AbortSignal.any([source.signal, other.signal, source.signal]);
        \\    if (i % 7 === 0) signal.addEventListener('abort', (e) => log.push(i + (e.target.reason === 'over' ? '' : '!')));
        \\  }
        \\};
        \\// One that follows a follower follows what that one does.
        \\globalThis.second = AbortSignal.any([AbortSignal.any([source.signal, other.signal])]);
        \\second.onabort = () => log.push('second');
        \\follow(40);
    );
    for (0..3) |_| {
        try page.run("collectNow(); follow(0);");
        try page.settle();
    }
    try page.run("follow(15); other.abort('over'); log.push('|'); source.abort('over');");
    const got = try page.evaluate("log.join(' ')");
    defer testing.allocator.free(got);
    // Those of the other's that somebody listens to, in the order they were made, then the source's.
    try testing.expectEqualStrings("second 0 35 0 | 7 14 21 28 7 14", got);
}

test "evt657 r16: a signal that many follow is heard by those that listen, in order, once the others have gone" {
    try helpers.onFreshThread(followedByMany);
}
