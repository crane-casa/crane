//! Lane evt657 round 41 (GitHub #947): the block that a dead element's listener was in is the next element's.
//!
//! An element with one listener has two blocks: its own, which a dead one leaves with its document for the next, and its listener
//! list's, which went to the heap and came from there: 500 of the 3,460 instructions of an element made, listened to and dropped.
//!
//! The first test makes and drops such elements as a page does, in one long loop with the collections that V8 thinks of itself, and
//! counts the blocks that the heap was asked for. The others hold the lists to what a page may see and to what may wait.

const h = @import("refcount_holders_helpers.zig");
const dom = @import("dom");
const give_up = @import("give_up");
const std = h.std;
const testing = h.testing;

const round_size = 15_000;
/// Garbage of the engine's own behind the nodes: V8 has its young collections by it, as it has by the nodes of a loop four times as long.
const garbage = "for (let i = 0; i < 2200; i++) globalThis.last = new Array(1000).fill(i);";

const Made = struct { what: []const u8, make: []const u8 };

const made = [_]Made{
    .{ .what = "a function", .make = "document.createElement('div').addEventListener('click', f);" },
    .{ .what = "an object", .make = "document.createElement('div').addEventListener('click', o);" },
    .{ .what = "an event handler", .make = "document.createElement('div').onclick = f;" },
    .{ .what = "a function that hears an event", .make = "const e = document.createElement('div'); e.addEventListener('ping', f); e.dispatchEvent(new Event('ping'));" },
};

fn satellitesMade(page: anytype) !usize {
    return (try page.browser.scope.heapEngine()).stats().satellite.total_allocations;
}

fn drain(page: anytype) !void {
    while (!page.browser.agent_host.deferred_teardown.isEmpty()) _ = try page.browser.runEventLoopBlocking(20);
}

fn askedOfTheHeap() !void {
    const page = try h.Page.open();
    defer page.close();
    try page.run("globalThis.f = () => {}; globalThis.o = { handleEvent() {} };");
    var failed = false;
    for (made) |case| {
        const source = try std.fmt.allocPrint(testing.allocator, "(function () {{ for (let i = 0; i < {d}; i++) {{ {s} }} }})(); {s}", .{ round_size, case.make, garbage });
        defer testing.allocator.free(source);
        // The first round makes what the counts begin with.
        try page.run(source);
        const before = try satellitesMade(page);
        try page.run(source);
        const asked = try satellitesMade(page) - before;
        // The newest wait - 128 KiB of them, 2,700 blocks - and the first ones after a collection come before its dead have ended.
        if (asked > round_size * 3 / 10) {
            std.debug.print("{s}: {d} of {d} blocks asked of the heap\n", .{ case.what, asked, round_size });
            failed = true;
        }
        try page.run("TestUtils.gc();");
        try drain(page);
    }
    try testing.expect(!failed);
}

test "evt657 r41: the block of an element's first listener is one that a dead element's was in" {
    try h.onFreshThread(askedOfTheHeap);
}

fn whatWaitsGoes() !void {
    const page = try h.Page.open();
    defer page.close();
    try page.run("globalThis.f = () => {}; globalThis.make = (n) => { for (let i = 0; i < n; i++) document.createElement('div').addEventListener('click', f); };");
    try page.run("make(9000); TestUtils.gc();");
    try drain(page);
    try page.run("make(9000); TestUtils.gc(); globalThis.kept = document.createElement('div'); kept.addEventListener('click', f);");
    try testing.expect(dom.listener_blocks.resting(page.browser.scope) > 5000);
    // The event loop has nothing to do: all of them go back to the heap.
    try drain(page);
    const waiting: give_up.Deadline = .default();
    while (dom.listener_blocks.resting(page.browser.scope) != 0) {
        if (!waiting.on("the event loop's idle turn")) return error.TheBlocksStay;
        _ = try page.browser.runEventLoopBlocking(20);
    }
}

test "evt657 r41: what waits of the listeners' blocks goes back to the heap when the page is at rest" {
    try h.onFreshThread(whatWaitsGoes);
}

fn eachItsOwn() !void {
    const page = try h.Page.open();
    defer page.close();
    // Elements with none, one, two and forty listeners, taken away again or not, and a node that is no element: each hears what is
    // its own, however often the blocks before went round.
    try page.run(
        \\globalThis.wrong = [];
        \\globalThis.round = (n) => {
        \\  let heard = [];
        \\  const hears = (id) => () => { heard.push(id); };
        \\  for (let i = 0; i < n; i++) {
        \\    const e = i % 7 === 0 ? document.createTextNode('t') : i % 11 === 0 ? document.createDocumentFragment() : document.createElement('div');
        \\    const own = [];
        \\    const count = i % 401 === 0 ? 40 : i % 5 === 0 ? 2 : i % 9 === 0 ? 0 : 1;
        \\    const gone = hears('gone');
        \\    if (i % 13 === 0) e.addEventListener('ping', gone);
        \\    for (let k = 0; k < count; k++) { own.push(i * 100 + k); e.addEventListener('ping', hears(i * 100 + k), { once: k === 1 }); }
        \\    if (i % 13 === 0) e.removeEventListener('ping', gone);
        \\    heard = [];
        \\    e.dispatchEvent(new Event('ping'));
        \\    if (heard.join() !== own.join()) wrong.push(i + ': ' + heard.join() + ' for ' + own.join());
        \\  }
        \\};
    );
    for (0..6) |_| {
        try page.run("round(9000);");
        try page.run("TestUtils.gc();");
    }
    try page.run("if (wrong.length) throw new Error(wrong.length + ' wrong: ' + wrong.slice(0, 3).join('; '));");
}

test "evt657 r41: an element whose listener's block was another's hears what is its own" {
    try h.onFreshThread(eachItsOwn);
}
