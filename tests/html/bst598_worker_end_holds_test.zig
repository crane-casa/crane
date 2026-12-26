//! Lane bst598 (GitHub #1587): nothing of a worker runs after `terminate()`, whatever it was in.
//!
//! "Terminate a worker" (HTML 10.2.4) sets the closing flag and aborts the script that runs. The engine was asked for that once, and only for a worker that had
//! not closed itself. Two kinds went on for ever, on a processor of their own, and their browser never ended, since it waits for each worker's thread:
//!
//! - one that had called `close()` and did not come to its end;
//! - one in which native code met the request: a function that a stream calls, or one of the engine's own builtins that a stream runs. V8 throws the end that it
//!   was asked for once, there, and native code's next call clears it (PrepareForExecutionScope). Then the script around it went on. Chrome 160 ends each of them.
//!
//! - Counted: each worker counts its own turns in memory that it shares with the page, and comes to an end by itself after so many that it would have to run on
//!   for seconds. It is terminated when it is well under way, and its thread has to end before that.
const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const dom = @import("dom");
const html = @import("html");
const helpers = @import("edges_node_holders_helpers.zig");

const Page = helpers.Page;

/// The turns after which a worker ends by itself: ten seconds of the fastest here. The page is to be done with it long before, in a build under a checker too,
/// which slows the page down and not what the engine has compiled.
const enough = 2_000_000_000;

/// Each what a worker does as its script runs, for which `tick()` counts a turn and says whether it goes on (`tick(200)` one that takes as long as 200).
const scripts = [_]struct { name: []const u8, source: []const u8 }{
    .{ .name = "a loop", .source = "while (tick());" },
    .{ .name = "microtasks", .source = "(async () => { while (tick()) await null; })();" },
    .{ .name = "a loop after close()", .source = "close(); while (tick());" },
    .{ .name = "microtasks after close()", .source = "close(); (async () => { while (tick()) await null; })();" },
    // The function that is ended is the stream's `pull`, which is called from its microtasks, and takes nearly all of the time.
    .{ .name = "a stream beside microtasks", .source = "read(20000); (async () => { while (tick()) await null; })();" },
    .{ .name = "a stream beside microtasks, from an event", .source = "const { port1, port2 } = new MessageChannel(); port1.onmessage = () => { read(20000); (async () => { while (tick()) await null; })(); }; port2.postMessage(1);" },
    .{ .name = "five streams", .source = "for (let i = 0; i < 5; i++) read(20);" },
    .{ .name = "a stream beside microtasks after close()", .source = "close(); read(20000); (async () => { while (tick()) await null; })();" },
    // No function of script's is called here: what meets the request is a builtin of the engine's that native code runs, turn after turn.
    .{ .name = "a transform of nobody's", .source = "const { readable, writable } = new TransformStream(), w = writable.getWriter(), it = readable[Symbol.asyncIterator](); (async () => { while (tick(200)) { w.write(1); await it.next(); } })();" },
    .{ .name = "a loop of native calls", .source = "const r = new ReadableStream({ start(c) { c.close(); } }).getReader(); while (tick(200)) r.read();" },
    .{ .name = "a getter that native code reads", .source = "while (tick()) new Event('x', { get bubbles() { for (let i = 0; i < 2000; i++) tick(); return true; } });" },
};

const prelude = std.fmt.comptimePrint(
    \\const turns = new Int32Array(new WebAssembly.Memory({{ shared: true, initial: 1, maximum: 1 }}).buffer); postMessage(turns.buffer);
    \\const tick = (of = 1) => Atomics.add(turns, 0, of) < {d};
    \\const read = (each) => (async () => {{ for await (const c of new ReadableStream({{ pull(c) {{ for (let i = 0; i < each; i++) if (!tick()) return c.close(); c.enqueue(1); }} }})); }})();
    \\
, .{enough});

fn turnsOf(page: Page) !u64 {
    const said = try page.evaluate("String(Atomics.load(turns, 0))");
    defer testing.allocator.free(said);
    return std.fmt.parseInt(u64, said, 10);
}

fn endsWithTerminate() !void {
    const page = try Page.open();
    defer page.close();
    const context = page.browser.current_context.?;
    // Memory is shared with a worker in a group of documents that is isolated.
    (dom.browser_state.browsingContextOf(context.window_instance.?) orelse return error.NoBrowsingContext).cross_origin_isolation_mode = .concrete;
    var wrong: usize = 0;
    for (scripts) |script| {
        const start = try std.fmt.allocPrint(testing.allocator, "globalThis.turns = new Int32Array(1); globalThis.worker = new Worker(URL.createObjectURL(new Blob([`{s}{s}`]))); worker.onmessage = (e) => {{ turns = new Int32Array(e.data); }};", .{ prelude, script.source });
        defer testing.allocator.free(start);
        try page.run(start);
        const registry = html.WorkerRegistry.existingOf(page.browser.getRealm() orelse return error.NoRealm) orelse return error.NoWorkerRegistry;
        const begun: give_up.Deadline = .default();
        while (try turnsOf(page) < 20_000) {
            if (!begun.on("the worker's first turns")) return error.WorkerDoesNotRun;
            _ = try page.browser.runEventLoopBlocking(1);
        }
        try page.run("worker.terminate();");
        const ending: give_up.Deadline = .default();
        while (registry.count() != 0) {
            if (!ending.on("the end of the worker's thread")) return error.WorkerDidNotEnd;
            _ = try page.browser.runEventLoopBlocking(2);
        }
        const turns = try turnsOf(page);
        if (turns < enough) continue;
        std.debug.print("{s}: the worker ran on to its own end\n", .{script.name});
        wrong += 1;
    }
    try testing.expectEqual(@as(usize, 0), wrong);
}

test "bst598 worker end: nothing of a worker runs after terminate(), whatever microtask or callback it was in, and when it had closed itself" {
    try helpers.onFreshThread(endsWithTerminate);
}
