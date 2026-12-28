//! A pipe between two realms, each of which ends first, and one whose page stands in the back/forward cache (GitHub #2051).
//!
//! What holds the objects of a pipe is the two streams at its ends, and those may be of two realms: a frame's stream piped into its parent's.
//! One of the two then goes while the other is in the middle of a write.
//! - What the page that is left still does with its half works, and does nothing to the half that is gone.
//! - What has begun ends, and what the frame's stream has queued is written: the frame's realm lives as long as the pipe reaches it (Firefox
//!   162 the same; Chrome 160 stops at the write that is open).
//! - Then all of it goes, the realm of the frame too.
//!
//! What becomes of a pipe whose sink was the frame's is not pinned: Chrome and Firefox cancel its source and fail, as the frame's write() can
//! no longer be called; Crane leaves it as it is.

const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const browser_mod = @import("browser");
const runtime = @import("runtime");
const engine = @import("engine");
const html = @import("html");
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
        .log = "a,b,on",
    },
    .{
        .name = "the destination is the frame's, and goes in the middle of a write",
        .begin =
        \\kept.s = new ReadableStream({ start(c) { kept.c = c; c.enqueue('a'); c.enqueue('b'); }, cancel(e) { log.push('canceled'); } });
        \\kept.s.pipeTo(frame.eval(`new WritableStream({ write(x) { parent.log.push(x); return new Promise((r) => { parent.kept.wrote = r; }); } })`))
        \\  .then(() => log.push('piped'), () => {});
        ,
        .steps = &.{ "out();", "kept.wrote();", "kept.c.enqueue('c'); kept.c.close();", "log.push('on');" },
        .log = "a,on",
    },
    .{
        .name = "the write takes the source's frame out itself",
        .begin =
        \\frame.eval(`new ReadableStream({ start(c) { c.enqueue('a'); c.enqueue('b'); } })`)
        \\  .pipeTo(new WritableStream({ write(x) { log.push(x); if (x === 'a') out(); } })).then(() => log.push('piped'), () => {});
        ,
        .steps = &.{"log.push('on');"},
        .log = "a,b,on",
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

/// The tab `id` of `browser`, and its page's realm.
const Tab = struct {
    browser: *browser_mod.Browser,
    context: *html.BrowsingContext,
    id: u64,

    fn open(browser: *browser_mod.Browser) !Tab {
        const id = try browser.createTab(.{});
        for (browser.tabs.items) |tab| if (tab.browsing_context) |context| if (context.id == id) return .{ .browser = browser, .context = context, .id = id };
        return error.NoTab;
    }

    fn evaluate(self: Tab, source: []const u8) ![]u8 {
        const window: *runtime.Instance = @ptrCast(@alignCast(self.context.getActiveWindow() orelse return error.NoWindow));
        return engine.evaluateClassicScriptToString(window.ctx, .{ .utf8 = source }, "", null, testing.allocator, .{ .report = ignore });
    }

    fn ignore(_: ?*anyopaque, _: *const engine.ErrorInfo) void {}

    fn run(self: Tab, source: []const u8) !void {
        testing.allocator.free(try self.evaluate(source));
    }

    fn until(self: Tab, condition: []const u8) !void {
        const waiting: give_up.Deadline = .default();
        while (waiting.on(condition)) {
            const answer = try self.evaluate(condition);
            defer testing.allocator.free(answer);
            if (std.mem.eql(u8, answer, "true")) return;
            _ = try self.browser.runEventLoopBlocking(5);
        }
        const log = try self.evaluate("location.pathname + ' ' + globalThis.log");
        defer testing.allocator.free(log);
        std.debug.print("never true: {s}; {s}\n", .{ condition, log });
        return error.ConditionNeverMet;
    }

    fn collect(self: Tab) !void {
        for (0..4) |_| {
            try self.run("TestUtils.gc(); TestUtils.gc();");
            _ = try self.browser.runEventLoopBlocking(10);
        }
    }
};

fn keptPage() !void {
    const server = try http.Server.start(testing.allocator, &routes);
    defer server.stop();
    var buffer: [64]u8 = undefined;
    const proxy = try server.proxyUrl(&buffer);
    const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "", .enable_test_utils = true, .proxy = .{ .manual = .{ .http = proxy, .no_proxy = "" } } });
    defer browser.deinit();
    const tab = try Tab.open(browser);
    try browser.navigateTraversable(tab.id, "http://parts.test/pipes.html");
    try tab.until("document.readyState === 'complete' && location.pathname === '/pipes.html' && log.join() === 'a'");
    try tab.collect();
    try browser.navigateTraversable(tab.id, "http://parts.test/other.html");
    try tab.until("document.readyState === 'complete' && location.pathname === '/other.html'");
    try testing.expectEqual(@as(usize, 1), (browser.scope.existing(browser_mod.back_forward_cache.BackForwardCache) orelse return error.NoCache).count());
    try tab.collect();
    try tab.run("history.back();");
    try tab.until("location.pathname === '/pipes.html' && log.includes('back')");
    try tab.collect();
    try tab.run("kept.wrote();");
    try tab.until("log.join() === 'a,back,b'");
    try tab.run("kept.wrote(); kept.c.close(); kept.r.read().then((x) => { log.push(x.value); return kept.r.read(); }).then((x) => log.push(x.done));");
    try tab.until("log.length === 6");
    try tab.collect();
    try tab.run("log.push(kept.d.readable.mine, kept.d.writable.locked); kept.q.view[0] = 7; kept.q.respond(1);");
    try tab.until("log.length === 9");
    const said = try tab.evaluate("log.slice(3).sort().join()");
    defer testing.allocator.free(said);
    try testing.expectEqualStrings("1,7,ab,false,piped,true", said);
}

test "a page in the back/forward cache keeps its pipes, and they go on when it is shown again" {
    try probe.onFreshThread(keptPage);
}
