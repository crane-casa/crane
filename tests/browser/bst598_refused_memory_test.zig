//! A page that asks for a buffer or a picture that is larger than what there is hears of it, a RangeError, and goes on; so does its worker (GitHub #1941).
//!
//! The page had its RangeError, caught it, and was gone when its script ended: the engine's last resort before it gives a buffer up looked like a full heap
//! (tests/v8/bst598_refused_memory_test.zig has each kind of memory, and the heaps that are full).

const std = @import("std");
const testing = std.testing;
const BrowserHost = @import("browser").BrowserHost;
const Browser = @import("browser").Browser;
const give_up = @import("give_up");
const mb = 1024 * 1024;

/// What is asked for a hundred times each, when there are as many buffers as there can be: how often it was refused.
const asks =
    \\const kept = []; let refused = 0, given = 0; try { for (;;) kept.push(new ArrayBuffer(2 ** 30)); } catch {}
    \\for (const ask of [() => new ArrayBuffer(2 ** 34), () => new ImageData(46341, 46341), () => new ArrayBuffer(2 ** 30)])
    \\  for (let i = 0; i < 100; i++) try { ask(); given++; } catch (error) { if (error.name === 'RangeError') refused++; }
;

test "a page and its worker are refused memory three hundred times, and both go on" {
    const host = try BrowserHost.start(testing.allocator, .{ .js_memory_limit = 48 * mb });
    defer host.stop();
    const tabs = try host.listTabs(testing.allocator);
    defer Browser.freeTabs(testing.allocator, tabs);
    const said = try host.evaluate(testing.allocator, tabs[0].id,
        \\(async () => {
    ++ "\n" ++ asks ++
        \\
        \\  globalThis.kept = null; kept.length = 0;
        \\  const worker = globalThis.worker = new Worker(URL.createObjectURL(new Blob([`
    ++ "\n" ++ asks ++
        \\
        \\    kept.length = 0; postMessage(refused + ' refused, ' + given + ' given'); onmessage = (event) => postMessage(event.data * 2);`])));
        \\  const next = () => new Promise((resolve, reject) => { worker.onmessage = (event) => resolve(event.data); worker.onerror = () => reject(new Error('the worker ended')); });
        \\  const first = await next(); const answer = next(); worker.postMessage(21);
        \\  return 'the page: ' + refused + ' refused, ' + given + ' given; its worker: ' + first + ', and answers ' + await answer;
        \\})()
    , .{ .await_promise = true }, give_up.hostCall(4 * give_up.default_ms));
    defer said.deinit(testing.allocator);
    try testing.expectEqualStrings("{\"type\":\"string\",\"value\":\"the page: 300 refused, 0 given; its worker: 300 refused, 0 given, and answers 42\"}", said.json);
    // A page that was killed is gone when the script has ended, not before.
    const after = try host.evaluate(testing.allocator, tabs[0].id, "document.title = 'the page goes on'; document.title", .{}, give_up.hostCall(give_up.default_ms));
    defer after.deinit(testing.allocator);
    try testing.expectEqualStrings("{\"type\":\"string\",\"value\":\"the page goes on\"}", after.json);
    try testing.expectEqual(@as(?Browser.CrashReason, null), host.crashReason());
}
