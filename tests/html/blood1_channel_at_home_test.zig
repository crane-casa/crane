//! A MessageChannel whose ports stay on their thread is nobody else's (GitHub #2402): its lock is not taken and its references are
//! counted without a locked instruction, and its dead ports end in rows with the other dead objects of the page. One whose port is
//! transferred takes its lock from the transfer on, before the other side has it.
const std = @import("std");
const testing = std.testing;
const builtin = @import("builtin");
const engine = @import("engine");
const interfaces = @import("interfaces");
const runtime = @import("runtime");
const give_up = @import("give_up");
const h = @import("edges_node_holders_helpers.zig");

/// How often the locks of the channels of the page's ports were taken.
fn locks(page: h.Page) !u64 {
    const realm = page.browser.getRealm() orelse return error.NoRealm;
    var sum: u64 = 0;
    for (realm.objects(.message_ports).items) |object| {
        const port: *runtime.Instance = @ptrCast(@alignCast(object));
        const end = port.getState(interfaces.MessagePort.State)._embedded.end orelse continue;
        if (comptime !@hasField(@TypeOf(end.channel.*), "locks")) return error.NobodyCountsThem;
        sum += end.channel.locks.load(.monotonic);
    }
    return sum;
}

fn turnUntil(page: h.Page, condition: []const u8) !void {
    const waiting: give_up.Deadline = .default();
    while (waiting.on(condition)) {
        _ = try page.browser.runEventLoopBlocking(5);
        const value = try page.evaluate(condition);
        defer testing.allocator.free(value);
        if (std.mem.eql(u8, value, "true")) return;
    }
    return error.ConditionNeverHeld;
}

fn atHome() !void {
    const page = try h.Page.open();
    defer page.close();
    try page.run(
        \\globalThis.heard = [];
        \\globalThis.kept = [];
        \\for (let i = 0; i < 10; i++) {
        \\  const c = new MessageChannel();
        \\  c.port1.onmessage = (e) => { heard.push(e.data); if (e.data < 20) c.port1.postMessage(e.data + 10); };
        \\  c.port2.onmessage = (e) => { heard.push(e.data); };
        \\  c.port2.postMessage(i); c.port1.postMessage({ i });
        \\  kept.push(c);
        \\}
    );
    try turnUntil(page, "heard.length === 30");
    try testing.expectEqual(@as(u64, 0), try locks(page));
    // One goes to a worker: its channel's lock is taken from there on, and no other's.
    try page.run(
        \\globalThis.answers = [];
        \\globalThis.worker = new Worker(URL.createObjectURL(new Blob(['onmessage = (e) => { const p = e.ports[0]; p.onmessage = (m) => p.postMessage(m.data * 2); p.postMessage("here"); }'])));
        \\globalThis.sent = new MessageChannel();
        \\sent.port1.onmessage = (e) => { answers.push(e.data); };
        \\for (let i = 0; i < 100; i++) sent.port1.postMessage(i);
        \\worker.postMessage(0, [sent.port2]);
        \\for (let i = 100; i < 200; i++) sent.port1.postMessage(i);
    );
    try turnUntil(page, "answers.length === 201");
    try page.run("const want = ['here', ...Array.from({ length: 200 }, (_, i) => 2 * i)].join(); if (answers.join() !== want) throw new Error(answers.join());");
    try testing.expect(try locks(page) >= 200);
    try page.run("sent.port1.close(); worker.terminate(); globalThis.sent = undefined; answers = []; heard = [];");
    // And one that comes back to the page, through a frame's realm.
    try page.run(
        \\const c = new MessageChannel(), d = new MessageChannel();
        \\d.port1.onmessage = (e) => { const p = e.ports[0]; p.onmessage = (m) => heard.push(m.data); globalThis.back = p; };
        \\d.port2.postMessage(0, [c.port2]);
        \\c.port1.postMessage('a'); c.port1.postMessage('b'); globalThis.front = c.port1;
    );
    try turnUntil(page, "heard.join() === 'a,b'");
}

test "blood1 channel: a channel whose ports stay with their page takes no lock, and one that is transferred takes it" {
    if (builtin.mode != .debug) return error.SkipZigTest;
    try h.onFreshThread(atHome);
}

fn counterOf(name: []const u8) !usize {
    const counters = try engine.diagnosticCounters(testing.allocator);
    defer testing.allocator.free(counters);
    for (counters) |counter| if (std.mem.eql(u8, counter.name, name)) return @intCast(counter.value);
    return error.CounterMissing;
}

fn makeAndDrop(page: h.Page, source: []const u8) !void {
    try page.run(source);
    while (!page.browser.agent_host.deferred_teardown.isEmpty()) _ = try page.browser.runEventLoopBlocking(20);
}

fn endInRows() !void {
    const page = try h.Page.open();
    defer page.close();
    const source = "(function () { for (let i = 0; i < 3000; i++) { const { port1, port2 } = new MessageChannel(); if (port1 === port2) throw 1; } })(); TestUtils.gc();";
    // The first two make the storage that rows leave their objects in, and the count of what the page makes.
    for (0..2) |_| try makeAndDrop(page, source);
    const before = try counterOf("row_ends");
    for (0..3) |_| try makeAndDrop(page, source);
    const ended = (try counterOf("row_ends") - before) * 100 / (3 * 3 * 3000);
    errdefer std.debug.print("of a hundred objects {d} ended in a row\n", .{ended});
    try testing.expect(ended >= 80);
    // (All but a few that a register or the stack still names.)
    try testing.expect((page.browser.getRealm() orelse return error.NoRealm).objects(.message_ports).items.len < 20);
}

test "blood1 channel: the dead channels of a page and their ports end in rows" {
    if (builtin.mode != .debug) return error.SkipZigTest;
    try h.onFreshThread(endInRows);
}

fn endsOfEveryKind() !void {
    const page = try h.Page.open();
    defer page.close();
    // Channels that go whole beside some that have something to end or to say: a port that was started, a message that waits, one
    // port that the page keeps while its channel and the other one go, one that nobody read, one that was closed, sent on or heard.
    try page.run(
        \\globalThis.kept = []; globalThis.heard = 0; globalThis.sink = new MessageChannel(); sink.port1.onmessage = (e) => { if (e.ports[0]) kept.push([e.ports[0], -1]); };
        \\globalThis.turn = (i) => {
        \\  const c = new MessageChannel();
        \\  if (i % 7 === 0) return;
        \\  const { port1, port2 } = c;
        \\  if (i % 5 === 0) { port1.onmessage = () => { heard++; }; port2.postMessage(i); return; }
        \\  if (i % 11 === 0) port2.postMessage('nobody hears it');
        \\  if (i % 13 === 0) port1.close();
        \\  if (i % 17 === 0) port2.start();
        \\  if (i % 97 === 0) kept.push([port1, port2]);
        \\  if (i % 101 === 0) kept.push([port2, -2]);
        \\  if (i % 103 === 0) sink.port2.postMessage(0, [port2]);
        \\  if (i % 19 === 0) port1.addEventListener('message', turn);
        \\};
    );
    for (0..4) |round| {
        errdefer std.debug.print("round {d}\n", .{round});
        try makeAndDrop(page, "(function () { for (let i = 1; i <= 3000; i++) turn(i); })();");
        // Of 3,000 every fifth, but for every seventh of those.
        try turnUntil(page, "heard === 515");
        try makeAndDrop(page, "TestUtils.gc();");
        try page.run(
            \\for (const [a, b] of kept) if (!(a instanceof MessagePort) || (typeof b === 'object' && !(b instanceof MessagePort))) throw new Error('a kept port is another');
            \\heard = 0; kept = kept.slice(-20);
        );
    }
    // What the page keeps still works.
    try page.run("globalThis.last = new MessageChannel(); globalThis.told = ''; last.port1.onmessage = (e) => { told += e.data; }; for (const x of 'channel') last.port2.postMessage(x);");
    try turnUntil(page, "told === 'channel'");
}

test "blood1 channel: ports that have something to end or to say are not taken with those that have nothing" {
    try h.onFreshThread(endsOfEveryKind);
}
