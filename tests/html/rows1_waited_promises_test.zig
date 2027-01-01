//! The engine waits for a promise of the page's by a weak handle with a callback: a stream for what its source's `pull` answers, a request
//! for its body, a custom step for what a page gave it. The record of such a handle is where V8 has it, in the handle's own node (GitHub
//! #2448; v8_wrapper.cpp `releaseWeakArm`), and a handle can be given back at any time: by a script that cancels, by a frame that goes and a
//! worker that ends, in the middle of the collections that find some of the promises dead. A Debug build compares, at each release, what V8
//! answers with a table of its own, and stops the process where the two differ. Here are the pages that bring it all of these.
const h = @import("refcount_holders_helpers.zig");
const std = h.std;
const testing = h.testing;

fn weakRecords() !i64 {
    const counters = try h.engine.diagnosticCounters(testing.allocator);
    defer testing.allocator.free(counters);
    for (counters) |counter| if (std.mem.eql(u8, counter.name, "live_weak_callback_data")) return counter.value;
    return error.CounterMissing;
}

/// `waits(n)`: `n` streams and transforms, each of which waits for a promise, in a page or a worker. A third of the promises settle, a third
/// of the streams is cancelled, and the last third is dropped as it is. `garbage()` brings the engine's own collections.
const page_script =
    \\globalThis.garbage = () => { for (let i = 0; i < 3000; i++) globalThis.last = new Array(1024).fill(i); };
    \\globalThis.waits = (n) => {
    \\  const kept = [];
    \\  for (let i = 0; i < n; i++) {
    \\    let settle;
    \\    const promise = new Promise((resolve, reject) => { settle = i % 2 ? resolve : reject; });
    \\    const stream = i % 5 === 0
    \\      ? new ReadableStream({ type: 'bytes', pull: () => promise, cancel: () => new Promise(() => {}) })
    \\      : i % 5 === 1
    \\        ? new ReadableStream({ pull: () => promise }).pipeThrough(new TransformStream({ transform: () => new Promise(() => {}) }))
    \\        : new ReadableStream({ start: () => promise });
    \\    const read = i % 5 > 1 ? stream.getReader() : null;
    \\    read?.read().catch(() => {});
    \\    if (i % 3 !== 2) kept.push([i, stream, read, settle]);
    \\    if (i % 100 === 50) garbage();
    \\  }
    \\  return kept;
    \\};
    \\globalThis.letGo = (kept) => {
    \\  for (const [i, stream, read, settle] of kept) if (i % 3 === 0) settle(new Error('no')); else (read ?? stream).cancel().catch(() => {});
    \\};
    \\addEventListener('unhandledrejection', (e) => e.preventDefault());
;

fn byScript() !void {
    const page = try h.Page.open();
    defer page.close();
    try page.run(page_script);
    try page.run("letGo(waits(300)); globalThis.last = null;");
    for (0..3) |_| {
        _ = try page.browser.runEventLoopBlocking(20);
        try page.collect();
    }
    const before = try weakRecords();
    for (0..4) |round| {
        errdefer std.debug.print("round {d}\n", .{round});
        // Cancelled and settled in the same script as a collection, and after another; by a promise's job, and by a task.
        try page.run("{ const some = waits(300); garbage(); letGo(some.splice(0, 100)); TestUtils.gc(); letGo(some.splice(0, 50)); Promise.resolve().then(() => letGo(some.splice(0, 25))); setTimeout(() => { garbage(); letGo(some); }); } globalThis.last = null;");
        for (0..3) |_| {
            _ = try page.browser.runEventLoopBlocking(20);
            try page.collect();
        }
    }
    const left = try weakRecords() - before;
    errdefer std.debug.print("{d} records more than before\n", .{left});
    try testing.expect(left <= 32);
}

test "rows1: streams that a script cancels and settles while collections find the promises that they wait for dead" {
    try h.onFreshThread(byScript);
}

fn byTheEndOfAFrame() !void {
    const page = try h.Page.open();
    defer page.close();
    try page.run(page_script);
    for (0..6) |round| {
        errdefer std.debug.print("round {d}\n", .{round});
        var source: [512]u8 = undefined;
        // The frame goes at once, behind a collection, or with one under way; or it is navigated.
        try page.run(try std.fmt.bufPrint(&source,
            \\{{
            \\  const frame = document.body.appendChild(document.createElement('iframe')), w = frame.contentWindow;
            \\  w.TestUtils = TestUtils;
            \\  for (const name of ['garbage', 'waits', 'letGo']) w.eval('globalThis.' + name + ' = ' + globalThis[name]);
            \\  const some = w.waits(200);
            \\  if ({d} % 3 === 1) TestUtils.gc();
            \\  if ({d} % 3 === 2) {{ garbage(); w.letGo(some.splice(0, 60)); }}
            \\  if ({d} % 2) frame.remove(); else frame.src = 'data:text/html,next';
            \\  garbage(); letGo(some.splice(0, 20)); globalThis.rest = some;
            \\}}
        , .{ round, round, round }));
        _ = try page.browser.runEventLoopBlocking(20);
        try page.collect();
        try page.run("rest = null; for (const f of document.querySelectorAll('iframe')) f.remove();");
        try page.collect();
        _ = try page.browser.runEventLoopBlocking(20);
    }
}

test "rows1: a frame goes while its streams wait for promises, some of which a collection has just found dead" {
    try h.onFreshThread(byTheEndOfAFrame);
}

fn byTheEndOfAWorker() !void {
    const page = try h.Page.open();
    defer page.close();
    for (0..6) |round| {
        errdefer std.debug.print("round {d}\n", .{round});
        try page.run("globalThis.told = 0; globalThis.source = " ++ quoted ++ ";");
        var source: [512]u8 = undefined;
        // It is ended by its page in the middle of its work, or by itself.
        try page.run(try std.fmt.bufPrint(&source,
            \\{{
            \\  const own = source + '\n' + ({d} % 2 ? 'letGo(waits(150)); postMessage(1); waits(150); garbage(); close();' : 'const some = waits(150); garbage(); postMessage(1); for (;;) {{ letGo(waits(50)); }}');
            \\  globalThis.worker = new Worker(URL.createObjectURL(new Blob([own])));
            \\  worker.onmessage = () => {{ told++; if ({d} % 2 === 0) worker.terminate(); }};
            \\}}
        , .{ round, round }));
        const waiting: @import("give_up").Deadline = .default();
        while (!try told(page)) {
            if (!waiting.on("the worker's message")) return error.TheWorkerIsSilent;
            _ = try page.browser.runEventLoopBlocking(20);
        }
        try page.run("worker = null;");
        try page.collect();
    }
}

/// The page's script as a string of JavaScript's.
const quoted = blk: {
    @setEvalBranchQuota(100_000);
    var text: []const u8 = "`";
    for (page_script) |c| text = text ++ (if (c == '`' or c == '\\' or c == '$') "\\" else "") ++ [1]u8{c};
    break :blk text ++ "`";
};

fn told(page: h.Page) !bool {
    const context = page.browser.current_context orelse return error.NoPage;
    const text = try context.evaluateScriptToString("String(told)", testing.allocator);
    defer testing.allocator.free(text);
    return !std.mem.eql(u8, text, "0");
}

test "rows1: a worker ends while its streams wait for promises, some of which a collection has just found dead" {
    try h.onFreshThread(byTheEndOfAWorker);
}
