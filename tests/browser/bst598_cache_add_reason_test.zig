//! cache.add() and cache.addAll() of a request whose signal is aborted reject with the reason that the page gave, whatever place of the call a full garbage
//! collection comes at (GitHub #1672).
//!
//! The steps make a Request of their own of each that they were given. It had a JavaScript object that nothing held: a collection in the middle of the call took
//! that, and the one of its signal with the reason, and the call rejected with undefined. (A Debug build ended there: it reads no value that was lost.)
const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const Browser = @import("browser").Browser;

const script =
    \\globalThis.answer = 'pending';
    \\(async () => {
    \\  const cache = await caches.open('a'), wrong = [], places = [];
    \\  const aborted = () => { const c = new AbortController(); c.abort({ mark: 1 }); return new Request('/x', { signal: c.signal }); };
    \\  for (const ask of [(r) => cache.add(r), (r) => cache.addAll([r]), (r) => cache.addAll([r, aborted()])]) for (let place = 1; ; place++) {
    \\    const request = aborted(); TestUtils.collectAt(place, true);
    \\    const promise = ask(request), left = TestUtils.collectAt(0, false);
    \\    try { await promise; wrong.push(place + ': no rejection'); } catch (e) { if (e?.mark !== 1) wrong.push(place + ': ' + String(e?.name ?? e)); }
    \\    if (left) { places.push(place - 1); break; }
    \\  }
    \\  if (!places.every((n) => n > 0)) return 'places: ' + places.join();
    \\  return wrong.join() || 'the reason, each time';
    \\})().then((said) => { answer = said; }, (e) => { answer = 'threw ' + e; });
    \\'ok'
;

fn evaluate(browser: *Browser, source: []const u8) ![]u8 {
    const ctx = browser.current_context orelse return error.NoContext;
    return ctx.evaluateScriptToString(source, testing.allocator);
}

test "cache.add() of an aborted request rejects with its reason, whatever place of the call a full collection comes at" {
    const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "", .enable_test_utils = true });
    defer browser.deinit();
    const ctx = browser.current_context orelse return error.NoContext;
    try ctx.loadHTML("<!DOCTYPE html><title>caches</title>", .{ .base_url = "https://example.test/" });
    testing.allocator.free(try evaluate(browser, script));
    const waiting: give_up.Deadline = .default();
    while (waiting.on("cache.add() is asked at each place")) {
        const answer = try evaluate(browser, "answer");
        defer testing.allocator.free(answer);
        if (!std.mem.eql(u8, answer, "pending")) return testing.expectEqualStrings("the reason, each time", answer);
        _ = try browser.runEventLoopBlocking(10);
    }
    return error.TimedOut;
}
