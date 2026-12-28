//! A pipe between two realms, each of which ends first, and one whose page stands in the back/forward cache (GitHub #2051).
//!
//! What holds the objects of a pipe is the two streams at its ends, and those may be of two realms: a frame's stream piped into its parent's.
//! One of the two then goes while the other is in the middle of a write.
//! - What the page that is left still does with its half works, and does nothing to the half that is gone.
//! - What has begun ends: the sink's write settles.
//! - Then all of it goes, the realm of the frame too.
//!
//! What the pipe's promise says of a frame that is gone is not pinned but for this: it does not say that the pipe came to its end.

const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const browser_mod = @import("browser");
const http = @import("module1_http_server.zig");
const probe = @import("refcount_probe.zig");
const Page = probe.Page;

/// `source`, then collections and turns of the event loop.
fn step(page: Page, source: []const u8) !void {
    try page.run(source);
    try page.settle();
}

const Case = struct { name: []const u8, begin: []const u8, steps: []const []const u8, log: []const u8 };

/// `frame` is the window of a frame, `out()` takes the frame away. `kept` is the page's own.
const two_realms = [_]Case{
    .{
        .name = "the source is the frame's, and goes in the middle of a write",
        .begin =
        \\frame.eval(`new ReadableStream({ start(c) { c.enqueue('a'); c.enqueue('b'); }, cancel(e) { parent.log.push('canceled'); } })`)
        \\  .pipeTo(new WritableStream({ write(x) { log.push(x); return new Promise((r) => { kept.wrote = r; }); }, abort(e) { log.push('aborted'); }, close() { log.push('closed'); } }))
        \\  .then(() => log.push('piped'), () => {});
        ,
        .steps = &.{ "out();", "kept.wrote();", "log.push('on');" },
        .log = "a,on",
    },
    .{
        .name = "the destination is the frame's, and goes in the middle of a write",
        .begin =
        \\kept.s = new ReadableStream({ start(c) { kept.c = c; c.enqueue('a'); c.enqueue('b'); }, cancel(e) { log.push('canceled'); } });
        \\kept.s.pipeTo(frame.eval(`new WritableStream({ write(x) { parent.log.push(x); return new Promise((r) => { parent.kept.wrote = r; }); } })`))
        \\  .then(() => log.push('piped'), () => {});
        ,
        .steps = &.{ "out();", "kept.wrote();", "log.push(kept.s.locked); kept.c.enqueue('c'); kept.c.close();", "log.push('on');" },
        .log = "a,true,on",
    },
    .{
        .name = "the write takes the source's frame out itself",
        .begin =
        \\frame.eval(`new ReadableStream({ start(c) { c.enqueue('a'); c.enqueue('b'); } })`)
        \\  .pipeTo(new WritableStream({ write(x) { log.push(x); if (x === 'a') out(); } })).then(() => log.push('piped'), () => {});
        ,
        .steps = &.{"log.push('on');"},
        .log = "a,on",
    },
    .{
        .name = "a body of the page through a decoder of the frame",
        .begin =
        \\kept.b = new ReadableStream({ start(c) { kept.c = c; c.enqueue(new Uint8Array([97])); } });
        \\kept.r = kept.b.pipeThrough(frame.eval('new TextDecoderStream()')).getReader();
        \\kept.r.read().then((x) => log.push(x.value));
        ,
        .steps = &.{ "out();", "kept.c.enqueue(new Uint8Array([98])); kept.c.close();", "log.push(kept.b.locked); kept.r = null;", "log.push('on');" },
        .log = "a,true,on",
    },
    .{
        .name = "a body of the frame through a decoder of the page",
        .begin =
        \\kept.d = new TextDecoderStream(); kept.r = kept.d.readable.getReader();
        \\frame.eval(`new Response('ab').body`).pipeTo(kept.d.writable).catch(() => {});
        ,
        .steps = &.{ "out();", "kept.r.read().then((x) => log.push(x.value));", "log.push('on');" },
        .log = "ab,on",
    },
};

fn eachEnd() !void {
    var failed = false;
    for (two_realms) |case| {
        const page = try Page.open("");
        defer page.close();
        const round =
            \\globalThis.log = []; globalThis.kept = {};
            \\globalThis.element = document.createElement('iframe'); document.body.append(element); globalThis.frame = element.contentWindow;
            \\globalThis.out = () => { element.remove(); globalThis.element = globalThis.frame = null; };
        ;
        var last: usize = 0;
        for (0..4) |at| {
            try step(page, round);
            try step(page, case.begin);
            for (case.steps) |source| try step(page, source);
            const said = try page.evaluate("log.join()");
            defer testing.allocator.free(said);
            if (!std.mem.eql(u8, said, case.log)) {
                std.debug.print("{s}: said {s}, not {s}\n", .{ case.name, said, case.log });
                failed = true;
            }
            try step(page, "kept = null; log = null;");
            // The first rounds make what the page makes once.
            if (at == 1) last = page.grown();
            if (at == 3 and page.grown() > last + 8) {
                std.debug.print("{s}: {d} objects after two rounds, {d} after four\n", .{ case.name, last, page.grown() });
                failed = true;
            }
        }
    }
    if (failed) return error.TwoRealms;
}

test "a pipe between two realms outlives the one that ends, and goes" {
    try probe.onFreshThread(eachEnd);
}

const pipes =
    \\var log = [], kept = {};
    \\addEventListener('pageshow', (e) => { if (e.persisted) log.push('back'); });
    \\// The page's own source through a decoder into its own sink, a write open.
    \\new ReadableStream({ start(c) { kept.c = c; } }).pipeThrough(new TextDecoderStream())
    \\  .pipeTo(new WritableStream({ write(x) { log.push(x); return new Promise((r) => { kept.wrote = r; }); } })).then(() => log.push('piped'));
    \\kept.c.enqueue(new Uint8Array([97])); kept.c.enqueue(new Uint8Array([98]));
    \\// All of it the browser's but for the reader.
    \\kept.r = new Response('ab').body.pipeThrough(new TextDecoderStream()).getReader();
    \\// A side that nobody has asked for, one that has a property, and a request for bytes.
    \\kept.d = new TextDecoderStream(); kept.d.readable.mine = 1;
    \\new ReadableStream({ type: 'bytes', pull(c) { kept.q = c.byobRequest; } }).getReader({ mode: 'byob' }).read(new Uint8Array(1)).then((x) => log.push(x.value[0]));
;

const routes = [_]http.Route{
    .{ .path = "/pipes.html", .content_type = "text/html", .body = "<!doctype html><title>pipes</title><script>" ++ pipes ++ "</script>" },
    .{ .path = "/other.html", .content_type = "text/html", .body = "<!doctype html><title>other</title><script>addEventListener('pageshow', () => {});</script>" },
};

fn run(browser: *browser_mod.Browser, source: []const u8) !void {
    const page = browser.current_context orelse return error.NoPage;
    try page.runScript(source);
}

fn until(browser: *browser_mod.Browser, condition: []const u8) !void {
    const waiting: give_up.Deadline = .default();
    while (waiting.on(condition)) {
        const page = browser.current_context orelse return error.NoPage;
        const result = page.evaluateScriptToString(condition, testing.allocator) catch {
            _ = try browser.runEventLoopBlocking(5);
            continue;
        };
        defer testing.allocator.free(result);
        if (std.mem.eql(u8, result, "true")) return;
        _ = try browser.runEventLoopBlocking(5);
    }
    std.debug.print("never true: {s}\n", .{condition});
    return error.ConditionNeverMet;
}

fn collect(browser: *browser_mod.Browser) !void {
    for (0..4) |_| {
        try run(browser, "TestUtils.gc(); TestUtils.gc();");
        _ = try browser.runEventLoopBlocking(10);
    }
}

fn keptPage() !void {
    const server = try http.Server.start(testing.allocator, &routes);
    defer server.stop();
    var buffer: [64]u8 = undefined;
    const proxy = try server.proxyUrl(&buffer);
    const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "", .enable_test_utils = true, .proxy = .{ .manual = .{ .http = proxy, .no_proxy = "" } } });
    defer browser.deinit();
    try browser.navigate("http://parts.test/pipes.html", .window);
    try until(browser, "document.title === 'pipes' && log.join() === 'a'");
    try collect(browser);
    try browser.navigate("http://parts.test/other.html", .window);
    try until(browser, "document.title === 'other'");
    try collect(browser);
    try run(browser, "history.back();");
    try until(browser, "document.title === 'pipes' && log.includes('back')");
    try collect(browser);
    try run(browser, "kept.wrote();");
    try until(browser, "log.join() === 'a,back,b'");
    try run(browser, "kept.wrote(); kept.c.close(); kept.r.read().then((x) => { log.push(x.value); return kept.r.read(); }).then((x) => log.push(x.done));");
    try until(browser, "log.length === 6");
    try collect(browser);
    try run(browser, "log.push(kept.d.readable.mine, kept.d.writable.locked); kept.q.view[0] = 7; kept.q.respond(1);");
    try until(browser, "log.length === 9");
    const page = browser.current_context orelse return error.NoPage;
    const said = try page.evaluateScriptToString("log.slice(3).sort().join()", testing.allocator);
    defer testing.allocator.free(said);
    try testing.expectEqualStrings("1,7,ab,false,piped,true", said);
}

test "a page in the back/forward cache keeps its pipes, and they go on when it is shown again" {
    try probe.onFreshThread(keptPage);
}
