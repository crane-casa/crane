//! A Browser whose pages run no script makes nothing of the engine's: not only no realm (start3_page_without_script_test.zig), but no agent to have one
//! in (GitHub #1981). The engine's half of the Browser's agent is made with the first realm that gets its context.
//!
//! - Guarded: a Browser that is made, loads pages without a script, with frames, styles, forms and pictures in them, rests and ends has made none.
//! - Guarded: the first script has it made, once, and finds everything of a page that came before it; so do a host's evaluation and a worker's page.
//! - Guarded: what a host does to an agent at any time - ask for memory back, kill it, interrupt it from another thread, end it - is right for one that waits.
//! - Guarded: collections, more than one, before the engine comes and behind it, take nothing of what a page has.
//! - Guarded: two Browsers on one thread wait for themselves, in whichever order their engines come and they end.

const std = @import("std");
const testing = std.testing;
const engine = @import("engine");
const Browser = @import("browser").Browser;

/// How many agents of the engine's own (V8: isolates) the process has made.
fn agents() !i64 {
    return counter("engine_agents_made");
}

fn contexts() !i64 {
    return counter("window_contexts_made");
}

fn counter(name: []const u8) !i64 {
    const counters = try engine.diagnosticCounters(testing.allocator);
    defer testing.allocator.free(counters);
    for (counters) |c| if (std.mem.eql(u8, c.name, name)) return c.value;
    return error.CounterMissing;
}

fn load(browser: *Browser, html: []const u8) !void {
    const page = try std.mem.concat(testing.allocator, u8, &.{ "<!doctype html><title>t</title><link rel=icon href='data:,'>", html });
    defer testing.allocator.free(page);
    try browser.current_context.?.loadHTML(page, .{ .base_url = "https://example.test/" });
    _ = try browser.runEventLoopUntilIdle(60_000);
}

fn expectSaid(browser: *Browser, expression: []const u8, want: []const u8) !void {
    const said = try browser.current_context.?.evaluateScriptToString(expression, testing.allocator);
    defer testing.allocator.free(said);
    try testing.expectEqualStrings(want, said);
}

test "a Browser that loads pages without a script and ends has made no agent of the engine's" {
    const before = try agents();
    {
        const browser = try Browser.init(testing.allocator, .{});
        defer browser.deinit();
        try testing.expectEqual(before, try agents());
        try load(browser, "<p>one<p>two");
        try load(browser,
            \\<link rel=stylesheet href="data:text/css,p%7Bcolor:red%7D"><style>h1 { color: blue }</style>
            \\<h1>one</h1><img alt=a src="data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7">
            \\<form action=/a><input name=a value=1 autofocus><select name=b><option>1<option selected>2</select><textarea>x</textarea></form>
            \\<details open><summary>s</summary>d</details><dialog open>x</dialog><video controls></video>
            \\<iframe srcdoc='<p>two'></iframe><iframe></iframe><iframe src="data:text/html,<p>three"></iframe>
        );
        try browser.navigate("about:blank", .window);
        _ = try browser.runEventLoopUntilIdle(60_000);
    }
    try testing.expectEqual(before, try agents());
}

test "the first script has it made, once, and finds the page" {
    const before = try agents();
    const browser = try Browser.init(testing.allocator, .{});
    defer browser.deinit();
    try load(browser, "<p>one");
    try testing.expectEqual(before, try agents());
    try load(browser,
        \\<style>p { color: rgb(1, 2, 3) }</style><p id=p>one<iframe srcdoc='<p>two'></iframe>
        \\<script>said = getComputedStyle(p).color + ' ' + document.styleSheets.length + ' ' + document.readyState + ' ' + frames.length</script>
    );
    try testing.expectEqual(before + 1, try agents());
    try testing.expectEqual(1, try contexts());
    try expectSaid(browser, "said + ' ' + frames[0].document.body.textContent", "rgb(1, 2, 3) 1 loading 1 two");
    try load(browser, "<p>three<script>said = 3</script>");
    try expectSaid(browser, "String(said)", "3");
    try testing.expectEqual(before + 1, try agents());
}

test "a host's evaluation has it made, for a page that is there" {
    const before = try agents();
    const browser = try Browser.init(testing.allocator, .{});
    defer browser.deinit();
    try load(browser, "<p>one<iframe srcdoc='<p>two'></iframe>");
    try testing.expectEqual(before, try agents());
    try expectSaid(browser, "document.querySelector('p').textContent + frames[0].document.querySelector('p').textContent + (globalThis === window)", "onetwotrue");
    try testing.expectEqual(before + 1, try agents());
    // What it queues runs as in any other agent.
    try expectSaid(browser, "globalThis.order = ''; Promise.resolve().then(() => order += 'a'); queueMicrotask(() => order += 'b'); setTimeout(() => order += 'c'); ''", "");
    _ = try browser.runEventLoopUntilIdle(60_000);
    try expectSaid(browser, "order", "abc");
}

test "memory asked back from an agent that waits is given without the engine" {
    const before = try agents();
    const browser = try Browser.init(testing.allocator, .{});
    defer browser.deinit();
    try load(browser, "<p>one");
    engine.notifyMemoryPressure(browser.agent.?, .moderate);
    engine.notifyMemoryPressure(browser.agent.?, .critical);
    engine.requestGarbageCollection(browser.agent.?);
    _ = try browser.runEventLoopUntilIdle(60_000);
    try testing.expectEqual(before, try agents());
    try testing.expect(!engine.hasRunningScript(browser.agent.?));
    try expectSaid(browser, "document.body.textContent", "one");
}

test "an agent that is killed while it waits runs no script" {
    const before = try agents();
    const browser = try Browser.init(testing.allocator, .{});
    defer browser.deinit();
    try load(browser, "<p>one");
    const killer = try std.Thread.spawn(.{}, struct {
        fn kill(agent: *engine.Agent) void {
            engine.killAgent(agent);
        }
    }.kill, .{browser.agent.?});
    killer.join();
    if (browser.current_context.?.evaluateScriptToString("document.title = 'ran'", testing.allocator)) |said| {
        testing.allocator.free(said);
        return error.ItRan;
    } else |_| {}
    try testing.expect(try agents() <= before + 1);
}

test "an interrupt that another thread asked of an agent that waits comes with its first script" {
    const browser = try Browser.init(testing.allocator, .{});
    defer browser.deinit();
    try load(browser, "<p>one");
    var came: std.atomic.Value(u32) = .init(0);
    const asker = try std.Thread.spawn(.{}, struct {
        fn ask(agent: *engine.Agent, count: *std.atomic.Value(u32)) void {
            engine.requestInterrupt(agent, come, count);
        }
        fn come(_: *engine.Agent, data: ?*anyopaque) callconv(.c) void {
            const count: *std.atomic.Value(u32) = @ptrCast(@alignCast(data.?));
            _ = count.fetchAdd(1, .monotonic);
        }
    }.ask, .{ browser.agent.?, &came });
    asker.join();
    try testing.expectEqual(0, came.load(.monotonic));
    try expectSaid(browser, "let n = 0; for (let i = 0; i < 1000; i++) n += i; String(n)", "499500");
    try testing.expectEqual(1, came.load(.monotonic));
}

test "two Browsers of one thread each wait for their own, and end in either order" {
    for ([_]bool{ false, true }) |first_ends_first| {
        const before = try agents();
        const one = try Browser.init(testing.allocator, .{});
        const two = try Browser.init(testing.allocator, .{});
        {
            errdefer {
                two.deinit();
                one.deinit();
            }
            try load(one, "<p>one");
            try load(two, "<p>two");
            try testing.expectEqual(before, try agents());
            // The one that was made last has its engine first.
            try expectSaid(two, "document.body.textContent", "two");
            try testing.expectEqual(before + 1, try agents());
            try load(one, "<p>one again");
            try testing.expectEqual(before + 1, try agents());
            try expectSaid(one, "document.body.textContent", "one again");
            try expectSaid(two, "document.body.textContent", "two");
            try testing.expectEqual(before + 2, try agents());
        }
        if (first_ends_first) {
            one.deinit();
            two.deinit();
        } else {
            two.deinit();
            one.deinit();
        }
    }
}

test "what was written down while the agent waited is there after collections, before its engine comes and behind it" {
    const browser = try Browser.init(testing.allocator, .{});
    defer browser.deinit();
    const before = try agents();
    try load(browser,
        \\<style>@font-face { font-family: f; src: url(data:font/woff2,x) } p { font-family: f }</style>
        \\<style>@font-face { font-family: g; src: url(data:font/woff2,x) } b { font-family: g }</style>
        \\<p id=p>one<b>two</b><iframe srcdoc='<p>three'></iframe>
    );
    for (0..3) |_| engine.requestGarbageCollection(browser.agent.?);
    try testing.expectEqual(before, try agents());
    const look = "[...document.fonts].map((f) => f.family).sort().join() + ' ' + document.styleSheets.length + ' ' + navigator.constructor.name + ' ' + location.href + ' ' + frames[0].document.body.textContent";
    const want = "f,g 2 Navigator https://example.test/ three";
    // Nothing of what the script reads is held by the script.
    try expectSaid(browser, "''", "");
    for (0..3) |_| {
        engine.requestGarbageCollection(browser.agent.?);
        _ = try browser.runEventLoopUntilIdle(60_000);
        try expectSaid(browser, look, want);
    }
    try testing.expectEqual(before + 1, try agents());
}
