//! A page that asks for a buffer or a picture that is larger than what there is hears of it, a RangeError, and goes on; so does its worker (GitHub #1941).
//!
//! The page had its RangeError, caught it, and was gone when its script ended: the engine's last resort before it gives a buffer up looked like a full heap
//! (tests/v8/bst598_refused_memory_test.zig has each kind of memory, and the heaps that are full).
//!
//! And a page that keeps all the buffers it can get takes nothing from the other pages, nor from itself, that is not a buffer (GitHub #1955).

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

/// What the engine needs memory outside its heap for, beside the buffers of a page: the digits of a BigInt, the buffer of a typed array of a few bytes that it kept in its heap
/// so far, which a structured clone reads too, and the realm of a new document.
const small_things =
    \\(async () => {
    \\  const said = [String(2n ** 100n / 3n), new Uint8Array(8).buffer.byteLength, structuredClone(new Uint8Array([1, 2, 3])).join(''), crypto.getRandomValues(new Uint8Array(4)).length];
    \\  const frame = document.createElement('iframe'); document.documentElement.append(frame); said.push(frame.contentWindow.eval('7n ** 30n / 5n') + ''); frame.remove();
    \\  const channel = new MessageChannel(), heard = new Promise((resolve) => channel.port1.onmessage = (event) => resolve(event.data.length)); channel.port2.postMessage(new Uint8Array(5)); said.push(await heard); channel.port1.close();
    \\  return said.join(' ');
    \\})()
;
const small_things_said = "{\"type\":\"string\",\"value\":\"422550200076076467165567735125 8 123 4 4507868058138451617572649 5\"}";

test "a page that has all memory for buffers goes on, and so do the pages beside it" {
    const host = try BrowserHost.start(testing.allocator, .{ .js_memory_limit = 48 * mb });
    defer host.stop();
    const tabs = try host.listTabs(testing.allocator);
    defer Browser.freeTabs(testing.allocator, tabs);
    const taken = try host.evaluate(testing.allocator, tabs[0].id,
        \\globalThis.kept = []; for (const size of [2 ** 30, 2 ** 20, 2 ** 12, 64, 1]) try { for (;;) kept.push(new ArrayBuffer(size)); } catch {}
        \\String(kept.reduce((all, one) => all + one.byteLength, 0) > 7 * 2 ** 30)
    , .{}, give_up.hostCall(give_up.default_ms));
    defer taken.deinit(testing.allocator);
    try testing.expectEqualStrings("{\"type\":\"string\",\"value\":\"true\"}", taken.json);

    const itself = try host.evaluate(testing.allocator, tabs[0].id, small_things, .{ .await_promise = true }, give_up.hostCall(give_up.default_ms));
    defer itself.deinit(testing.allocator);
    try testing.expectEqualStrings(small_things_said, itself.json);

    // A page in another tab, and one in a Browser of its own that begins now.
    const tab = try host.createTab(.{});
    const beside = try host.evaluate(testing.allocator, tab, small_things, .{ .await_promise = true }, give_up.hostCall(give_up.default_ms));
    defer beside.deinit(testing.allocator);
    try testing.expectEqualStrings(small_things_said, beside.json);
    const other = try BrowserHost.start(testing.allocator, .{ .js_memory_limit = 48 * mb });
    defer other.stop();
    const other_tabs = try other.listTabs(testing.allocator);
    defer Browser.freeTabs(testing.allocator, other_tabs);
    const elsewhere = try other.evaluate(testing.allocator, other_tabs[0].id, small_things, .{ .await_promise = true }, give_up.hostCall(give_up.default_ms));
    defer elsewhere.deinit(testing.allocator);
    try testing.expectEqualStrings(small_things_said, elsewhere.json);
    try testing.expectEqual(@as(?Browser.CrashReason, null), host.crashReason());
}
