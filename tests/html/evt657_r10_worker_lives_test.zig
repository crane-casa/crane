//! The workers a page starts and ends leave nothing behind (GitHub #823).
//!
//! A worker's agent collects its heap as it ends only while a finalizer is
//! armed (v8_Isolate_RunLastFinalizers). So what its wrappers, its promise
//! reactions, its timers and its streams keep on Crane's side is let go by the
//! ends of its realms, or is armed still, and collected for. Each kind of life
//! here ends with something of its own under way; a page that has seen eight
//! more of them than another moment of its life keeps no more records, wrappers
//! or contexts than it did then, and the Browser's end frees everything
//! (std.testing.allocator).

const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const engine = @import("engine");
const browser_mod = @import("browser");
const loop_settle = @import("loop_settle.zig");
const onFreshThread = @import("edges_node_holders_helpers.zig").onFreshThread;

const page_url = "http://evt657-r10.test/page.html";

/// `lives(from, to)`: those workers, one after another; each answers one
/// message, and is terminated by the page or closes itself.
const library =
    \\<!doctype html><body><script>
    \\globalThis.log = [];
    \\const kinds = [
    \\  ["onmessage = (e) => postMessage(e.data);", {}],
    \\  ["onmessage = (e) => { postMessage(e.data); close(); };", {}],
    \\  // A promise nobody settles with a reaction on it, a timer, a stream's
    \\  // unfinished read, a channel with a message on its way, an observer.
    \\  [`new Promise(() => {}).then(() => {}); setTimeout(() => {}, 1e6);
    \\    self.reader = new ReadableStream({ pull: () => new Promise(() => {}) }).getReader(); reader.read().then(() => {});
    \\    self.channel = new MessageChannel(); channel.port1.onmessage = () => {}; channel.port2.postMessage(new Date(0));
    \\    self.signal = AbortSignal.any([new AbortController().signal, AbortSignal.timeout(1e6)]); signal.addEventListener('abort', () => {});
    \\    addEventListener('message', async (e) => { await 1; postMessage(e.data); });`, {}],
    \\  ["const { answer } = await import('data:text/javascript,export const answer = (e) => postMessage(e.data);'); onmessage = answer; postMessage('ready');", { type: 'module' }],
    \\];
    \\const urls = kinds.map(([source]) => URL.createObjectURL(new Blob([source], { type: 'text/javascript' })));
    \\const life = (i) => new Promise((done, failed) => {
    \\  const worker = new Worker(urls[i % kinds.length], kinds[i % kinds.length][1]);
    \\  worker.onerror = (e) => failed('worker ' + i + ': ' + e.message);
    \\  worker.onmessage = (e) => {
    \\    if (e.data === 'ready') return worker.postMessage(i);
    \\    if (e.data !== i) failed('worker ' + i + ' answered ' + e.data);
    \\    if (i % kinds.length !== 1) worker.terminate();
    \\    done();
    \\  };
    \\  if (!kinds[i % kinds.length][1].type) worker.postMessage(i);
    \\});
    \\globalThis.lives = async (from, to) => {
    \\  try { for (let i = from; i < to; i++) await life(i); log.push('lived ' + to); } catch (e) { log.push(String(e)); }
    \\};
    \\</script>
;

fn counter(name: []const u8) !i64 {
    const counters = try engine.diagnosticCounters(testing.allocator);
    defer testing.allocator.free(counters);
    for (counters) |one| {
        if (std.mem.eql(u8, one.name, name)) return @intCast(one.value);
    }
    return error.NoSuchCounter;
}

/// What the process keeps for its agents, whichever they are.
const Kept = struct {
    weak_records: i64,
    contexts: i64,
    wrappers: i64,
    node_wrappers: i64,

    fn now() !Kept {
        return .{
            .weak_records = try counter("live_weak_callback_data"),
            .contexts = try counter("live_context_globals"),
            .wrappers = try counter("wrapper_cache_entries"),
            .node_wrappers = try counter("node_wrappers"),
        };
    }
};

/// The page once every worker of `lives(from, to)` has ended its agent, its
/// own garbage collected.
fn after(browser: *browser_mod.Browser, comptime lives: []const u8, expected: []const u8) !Kept {
    const page = browser.current_context orelse return error.NoPage;
    try page.runScript("lives(" ++ lives ++ ");");
    try loop_settle.settle(browser);
    // A worker's thread ends its agent after the page let the worker go: a
    // net for one that never does, not a time anything is held to.
    const waiting: give_up.Deadline = .default();
    while (try counter("live_agents") != 1) {
        if (!waiting.on("the workers to end")) return error.AWorkerNeverEnded;
        _ = try browser.runEventLoopBlocking(5);
    }
    const got = try page.evaluateScriptToString("log.splice(0).join('; ')", testing.allocator);
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(expected, got);
    for (0..2) |_| {
        try page.runScript("TestUtils.gc();");
        try loop_settle.settle(browser);
    }
    return .now();
}

fn workersLives() !void {
    const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "", .enable_test_utils = true });
    defer browser.deinit();
    try browser.navigateWithOptions(page_url, .window, .{ .skip_load = true });
    const page = browser.current_context orelse return error.NoPage;
    try page.loadHTML(library, .{ .base_url = page_url });
    try loop_settle.settle(browser);
    // Each kind once: what a page makes once for its first workers is made.
    const few = try after(browser, "0, 4", "lived 4");
    const more = try after(browser, "4, 12", "lived 12");
    try testing.expectEqual(few, more);
}

test "evt657 r10: eight more workers started and ended leave a page no weak record, wrapper or context more" {
    try onFreshThread(workersLives);
}
