//! A worker that its page terminates while its heap is at its ceiling ends alone, never the browser (GitHub #1854).
//!
//! An agent's heap may grow to a ceiling, which a callback raises when the heap comes near it. The callback went at the beginning of the
//! agent's end, before the engine's last collections, and where one of them found the heap at its ceiling with nobody to raise it, V8
//! ended the process: "Reached heap limit". A worker that a page terminates in the middle of its growth is there often enough.

const std = @import("std");
const testing = std.testing;
const BrowserHost = @import("browser").BrowserHost;
const Browser = @import("browser").Browser;
const give_up = @import("give_up");
const mb = 1024 * 1024;

/// How many workers the page starts and terminates, one after another.
const workers = "60";

/// Workers run `script`, which keeps what it makes without end; the page terminates each a few milliseconds later than the one before.
fn terminated(comptime script: []const u8) !void {
    const host = try BrowserHost.start(testing.allocator, .{ .js_memory_limit = 48 * mb });
    defer host.stop();
    const tabs = try host.listTabs(testing.allocator);
    defer Browser.freeTabs(testing.allocator, tabs);
    const said = try host.evaluate(testing.allocator, tabs[0].id,
        \\(async () => {
        \\  const wait = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
        \\  for (let i = 0; i <
    ++ " " ++ workers ++
        \\; i++) {
        \\    const w = new Worker(URL.createObjectURL(new Blob(["postMessage('up');
    ++ " " ++ script ++
        \\"])));
        \\    await new Promise((resolve) => { w.onmessage = resolve; });
        \\    await wait(i % 30);
        \\    w.terminate();
        \\    await wait(5);
        \\  }
        \\  return 'the page runs on';
        \\})()
    , .{ .await_promise = true }, give_up.hostCall(4 * give_up.default_ms));
    defer said.deinit(testing.allocator);
    try testing.expectEqualStrings("{\"type\":\"string\",\"value\":\"the page runs on\"}", said.json);
}

test "a worker that is terminated while it fills its heap ends alone: arrays, and things of the platform" {
    try terminated("const keep = [], things = []; for (let i = 0;; i++) { keep.push(new Array(8192).fill(0)); if (i % 16 === 0) things.push(new MessageChannel(), new Blob(['x']), new AbortController()); }");
}

test "a worker that is terminated while it fills its heap ends alone: small arrays" {
    // (Not of 100 elements: V8 takes the check for interrupts out of such a loop, GitHub #1613, and nothing ends it then.)
    try terminated("const keep = []; for (;;) keep.push(new Array(8).fill(0));");
}
