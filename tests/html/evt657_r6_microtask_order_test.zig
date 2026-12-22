//! The order of a page's microtasks, whoever queued them (lane evt657 round 6,
//! GitHub #658; [ruling evt657-40]). The host's microtasks share one microtask
//! of V8's while they are queued one after another, so what must hold is said
//! here as a whole: every microtask of an event loop runs first in, first out
//! (HTML 8.1.7.3), whatever kind it is - a function queueMicrotask() was
//! given, a script function of its realm or not, one that throws; a promise
//! job, an await's rest, a thenable's two; a mutation observer's delivery; the
//! host's own steps, an agent's and a realm's - and wherever it was queued
//! from.
//!
//! A mix is a tree of microtasks, each of which queues others. The same tree
//! is run twice, by the engine and by an array used as a queue, and the two
//! orders are compared: thousands of microtasks, in a page (its window
//! agent's queue) and in a worker (the engine's own).
//!
//! Where a run ends, and what an exception, an abort, a realm's end or the
//! agent's does in the middle of one: tests/v8/evt657_r6_microtask_run_test.zig.

const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const browser_mod = @import("browser");
const loop_settle = @import("loop_settle.zig");

const Browser = browser_mod.Browser;

const page_url = "http://evt657-r6.test/page.html";

/// A node of the tree is a number: what kind of microtask runs it and which
/// nodes that queues follow from the number alone, never from when it runs.
const mix_script =
    \\const hash = (x) => {
    \\  x = Math.imul(x ^ (x >>> 16), 0x45d9f3b);
    \\  x = Math.imul(x ^ (x >>> 16), 0x45d9f3b);
    \\  return (x ^ (x >>> 16)) >>> 0;
    \\};
    \\const generation = 0x100000000;
    \\const kinds = ['function', 'function', 'function', 'function', 'bound', 'throws', 'job', 'await', 'thenable'];
    \\// A window's only: the observer needs a node, the others the test's own functions.
    \\if (globalThis.window) kinds.push('observer', 'agent', 'native', 'realm');
    \\const kindOf = (node) => kinds[hash(node % generation) % kinds.length];
    \\const childrenOf = (node) => {
    \\  const seed = node % generation, age = Math.floor(node / generation);
    \\  if (age === 60) return [];
    \\  // None to three, one on average: long chains, and rows of one kind.
    \\  const count = [0, 0, 1, 1, 1, 1, 2, 3, 0, 1][hash(seed ^ 0x9e3779b9) % 10];
    \\  return Array.from({ length: count }, (_, i) => (age + 1) * generation + hash(seed + i + 1));
    \\};
    \\
    \\// What an array used as a queue runs.
    \\const model = (roots) => {
    \\  const order = [], queue = [];
    \\  let records = null;
    \\  const visit = (node) => { order.push(node); childrenOf(node).forEach(queueOne); };
    \\  const queueOne = (node) => {
    \\    switch (kindOf(node)) {
    \\      case 'throws': queue.push(() => { visit(node); order.push('error ' + node); }); break;
    \\      // The job that calls then(), and the reaction that settles.
    \\      case 'thenable': queue.push(() => queue.push(() => visit(node))); break;
    \\      // DOM "queue a mutation observer microtask": one for every record until it runs.
    \\      case 'observer':
    \\        if (records === null) {
    \\          records = [];
    \\          queue.push(() => { const taken = records; records = null; taken.forEach(visit); });
    \\        }
    \\        records.push(node);
    \\        break;
    \\      default: queue.push(() => visit(node));
    \\    }
    \\  };
    \\  roots.forEach(queueOne);
    \\  for (let i = 0; i < queue.length; i++) queue[i]();
    \\  return order;
    \\};
    \\
    \\const order = [];
    \\globalThis.visit = (node) => { order.push(node); childrenOf(node).forEach(queueOne); };
    \\let target = null;
    \\if (globalThis.window) {
    \\  target = document.createElement('p');
    \\  new MutationObserver((records) => records.forEach((record) => visit(Number(record.addedNodes[0].data)))).observe(target, { childList: true });
    \\}
    \\addEventListener('error', (event) => { order.push(event.error); event.preventDefault(); });
    \\const queueOne = (node) => {
    \\  switch (kindOf(node)) {
    \\    case 'function': queueMicrotask(() => visit(node)); break;
    \\    case 'bound': queueMicrotask(visit.bind(null, node)); break;
    \\    case 'throws': queueMicrotask(() => { visit(node); throw 'error ' + node; }); break;
    \\    case 'job': Promise.resolve().then(() => visit(node)); break;
    \\    case 'await': (async () => { await undefined; visit(node); })(); break;
    \\    case 'thenable': Promise.resolve({ then(settle) { settle(); } }).then(() => visit(node)); break;
    \\    case 'observer': target.append(document.createComment(String(node))); break;
    \\    case 'agent': queueAgentStep(node); break;
    \\    case 'native': queueNativeStep(node); break;
    \\    case 'realm': queueRealmStep(node); break;
    \\  }
    \\};
    \\let roots = [];
    \\globalThis.start = (seed) => {
    \\  roots = Array.from({ length: 12 }, (_, i) => hash(seed * 1000 + i));
    \\  order.length = 0;
    \\  roots.forEach(queueOne);
    \\};
    \\// How many ran, all in the model's order; or where the two part.
    \\globalThis.compare = () => {
    \\  const expected = model(roots);
    \\  const at = expected.findIndex((node, i) => node !== order[i]);
    \\  if (at === -1 && order.length === expected.length) return String(order.length);
    \\  const around = (list) => list.slice(Math.max(0, at - 3), at + 4).map((node) => typeof node === 'string' ? node : node + ' ' + kindOf(node)).join(', ');
    \\  return 'they part at ' + at + ' of ' + expected.length + '\n  a queue runs: ' + around(expected) + '\n  the engine ran: ' + around(order);
    \\};
;

fn open(body: []const u8) !*Browser {
    const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "" });
    errdefer browser.deinit();
    try browser.navigateWithOptions(page_url, .window, .{ .skip_load = true });
    const page = browser.current_context orelse return error.NoPage;
    const source = try std.mem.concat(testing.allocator, u8, &.{ "<!doctype html><body><script>", body, "</script>" });
    defer testing.allocator.free(source);
    try page.loadHTML(source, .{ .base_url = page_url });
    try loop_settle.settle(browser);
    return browser;
}

/// `source`'s value in the page, as a string. Its clean up runs a microtask
/// checkpoint, to the end of every mix it started.
fn evaluate(browser: *Browser, source: []const u8) ![]u8 {
    const page = browser.current_context orelse return error.NoPage;
    return page.evaluateScriptToString(source, testing.allocator);
}

/// How many microtasks a mix ran, `answer` being compare()'s of it.
fn countOf(seed: usize, answer: []const u8) !usize {
    return std.fmt.parseInt(usize, answer, 10) catch {
        std.debug.print("mix {d}: {s}\n", .{ seed, answer });
        return error.NotAPlainQueuesOrder;
    };
}

/// The engine's Debug counter `name`, read in the page's realm.
fn counter(browser: *Browser, comptime name: []const u8) !i64 {
    const Read = struct {
        value: ?i64 = null,
        fn steps(data: ?*anyopaque) void {
            const read: *@This() = @ptrCast(@alignCast(data.?));
            const counters = engine.diagnosticCounters(testing.allocator) catch return;
            defer testing.allocator.free(counters);
            for (counters) |c| if (std.mem.eql(u8, c.name, name)) {
                read.value = c.value;
            };
        }
    };
    var read: Read = .{};
    try engine.runInRealm(browser.getRealm() orelse return error.NoPage, Read.steps, &read);
    return read.value orelse error.NoSuchCounter;
}

/// The host's own microtasks of the mix, each of which calls the page's
/// `visit(node)`: queueAgentStep(node), queueNativeStep(node) and
/// queueRealmStep(node) of the page.
const Native = struct {
    realm: runtime.Context,
    visit: engine.CallbackFunction,
    failed: ?anyerror = null,
    functions: [3]runtime.BuiltinFunction = undefined,

    const One = struct { native: *Native, node: f64 };
    const realm_steps: engine.PromiseReactionSteps = .{ .fulfilled = fulfilled, .dropped = dropped };

    fn define(self: *Native) !void {
        const Queue = enum { agent, native, realm };
        inline for (.{ .{ "queueAgentStep", Queue.agent }, .{ "queueNativeStep", Queue.native }, .{ "queueRealmStep", Queue.realm } }, 0..) |named, i| {
            const queue_of = named[1];
            self.functions[i] = .{ .data = self, .steps = struct {
                fn steps(data: ?*anyopaque, args: []const runtime.JSValue) runtime.EngineError!runtime.JSValue {
                    const native: *Native = @ptrCast(@alignCast(data.?));
                    const one = try testing.allocator.create(One);
                    one.* = .{ .native = native, .node = args[0].asNumber() orelse -1 };
                    errdefer testing.allocator.destroy(one);
                    const queued = switch (queue_of) {
                        .agent => engine.queueAgentMicrotask(native.realm, run, one),
                        .native => engine.queueMicrotask(native.realm.agent.?, run, one),
                        .realm => engine.queueRealmMicrotask(native.realm, &realm_steps, one),
                    };
                    queued catch return error.OperationFailed;
                    return .undefined;
                }
            }.steps };
            try engine.defineBuiltinFunction(self.realm, named[0], 1, &self.functions[i]);
        }
    }

    fn run(data: ?*anyopaque) void {
        const one: *One = @ptrCast(@alignCast(data.?));
        const native = one.native;
        const node = one.node;
        testing.allocator.destroy(one);
        const completion = engine.invokeCallbackFunction(native.realm, "", &native.visit, .undefined, &.{.{ .number = node }}, .rethrow) catch |err| {
            native.failed = err;
            return;
        };
        switch (completion) {
            .normal => |value| value.release(),
            .throw => |thrown| {
                thrown.release();
                native.failed = error.VisitThrew;
            },
        }
    }

    fn fulfilled(data: ?*anyopaque, _: runtime.JSValue) void {
        run(data);
    }

    fn dropped(data: ?*anyopaque) void {
        const one: *One = @ptrCast(@alignCast(data.?));
        one.native.failed = error.Dropped;
        testing.allocator.destroy(one);
    }
};

const mixes = 24;

test "evt657 r6: every kind of microtask, each queueing others at random, runs in a plain queue's order in a page" {
    const browser = try open(mix_script);
    defer browser.deinit();
    const realm = browser.getRealm() orelse return error.NoPage;
    const visit = try browser.evaluateScript("visit");
    defer visit.release();
    var native: Native = .{ .realm = realm, .visit = .{ .function = visit, .context = realm } };
    try native.define();

    const queued_before = try counter(browser, "host_microtasks");
    const runs_before = try counter(browser, "host_microtask_runs");
    var ran: usize = 0;
    for (1..mixes + 1) |seed| {
        var source: [32]u8 = undefined;
        testing.allocator.free(try evaluate(browser, try std.fmt.bufPrint(&source, "start({d})", .{seed})));
        const answer = try evaluate(browser, "compare()");
        defer testing.allocator.free(answer);
        ran += try countOf(seed, answer);
        if (native.failed) |err| return err;
    }
    // Thousands, or the numbers above no longer make a mix.
    try testing.expect(ran > 5000);
    if (comptime builtin.mode != .debug) return;
    // And not each of the host's was one of V8's.
    const queued = try counter(browser, "host_microtasks") - queued_before;
    try testing.expect(queued > 2000);
    const runs = try counter(browser, "host_microtask_runs") - runs_before;
    if (runs * 10 >= queued * 9) {
        std.debug.print("{d} microtasks of the host's were {d} of V8's\n", .{ queued, runs });
        return error.NoRunsFormed;
    }
}

test "evt657 r6: every kind of microtask a worker has, each queueing others at random, runs in a plain queue's order" {
    const browser = try open(
        \\const queue = String.raw`
    ++ mix_script ++
        \\
        \\  onmessage = ({ data: seed }) => { if (seed) start(seed); else postMessage(compare()); };
        \\`;
        \\globalThis.answers = [];
        \\const worker = new Worker(URL.createObjectURL(new Blob([queue])));
        \\worker.onmessage = ({ data }) => { answers.push(data); if (answers.length === 24) worker.terminate(); };
        \\worker.onerror = (event) => { answers.push(event.message); worker.terminate(); };
        \\// A task to queue a mix, whose checkpoint runs it, and one to compare.
        \\for (let seed = 1; seed <= 24; seed++) { worker.postMessage(seed); worker.postMessage(0); }
    );
    defer browser.deinit();
    const answers = try evaluate(browser, "answers.join('|')");
    defer testing.allocator.free(answers);
    var ran: usize = 0;
    var seen: usize = 0;
    var each = std.mem.splitScalar(u8, answers, '|');
    while (each.next()) |answer| {
        seen += 1;
        ran += try countOf(seen, answer);
    }
    try testing.expectEqual(@as(usize, mixes), seen);
    try testing.expect(ran > 5000);
}
