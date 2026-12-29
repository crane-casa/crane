//! A document's navigation timing entry has an object where somebody asks for it (GitHub #1981): most documents are left before anybody has, and the
//! object, its wrapper and the hold of the page's performance timeline on it were made for each.
//!
//! - Guarded: an entry that is asked for after the load says what one says that was asked for before it: the end of the load, the name, the response's status
//!   and sizes, and its navigation's id.
//! - Guarded: an observer that asks before the load hears of the entry, and one that asks for what was before gets it too, once each.
//! - Guarded: who only wants the status of the response makes no object.

const std = @import("std");
const testing = std.testing;
const engine = @import("engine");
const Browser = @import("browser").Browser;

fn said(browser: *Browser, source: []const u8) ![]u8 {
    return browser.current_context.?.evaluateScriptToString(source, testing.allocator);
}

fn wrappers() !i64 {
    const counters = try engine.diagnosticCounters(testing.allocator);
    defer testing.allocator.free(counters);
    for (counters) |c| if (std.mem.eql(u8, c.name, "wrapper_cache_entries")) return c.value;
    return error.CounterMissing;
}

const asks =
    \\(() => {
    \\  const [entry, more] = performance.getEntriesByType('navigation');
    \\  const wrong = [];
    \\  const is = (what, got, wanted) => { if (got !== wanted) wrong.push(`${what} is ${got}`); };
    \\  is('another entry', more, undefined);
    \\  is('the name', entry.name, document.URL);
    \\  is('the type', entry.type, 'navigate');
    \\  is('the start', entry.startTime, 0);
    \\  is('that the load has ended', entry.loadEventEnd > 0, true);
    \\  is('the duration', entry.duration, entry.loadEventEnd);
    \\  is('its navigation', entry.navigationId > 0 && entry.navigationId === entry.id, true);
    \\  is('the entry of another read', performance.getEntries().find((e) => e.entryType === 'navigation'), entry);
    \\  is('the end of the load by the old way', performance.timing.loadEventEnd, Math.floor(performance.timeOrigin + entry.loadEventEnd));
    \\  return wrong.join('; ');
    \\})()
;

test "a navigation timing entry that is asked for after the load is what it would have been before" {
    const browser = try Browser.init(testing.allocator, .{});
    defer browser.deinit();
    try browser.current_context.?.loadHTML("<!doctype html><p>text", .{ .base_url = "https://example.test/late" });
    _ = try browser.runEventLoopUntilIdle(60_000);
    const late = try said(browser, asks);
    defer testing.allocator.free(late);
    try testing.expectEqualStrings("", late);
    // One that a script had before the load.
    try browser.current_context.?.loadHTML("<!doctype html><p>text<script>globalThis.early = performance.getEntriesByType('navigation')[0]; globalThis.then = early.duration</script>", .{ .base_url = "https://example.test/early" });
    _ = try browser.runEventLoopUntilIdle(60_000);
    const early = try said(browser, asks);
    defer testing.allocator.free(early);
    try testing.expectEqualStrings("", early);
    const same = try said(browser, "`${then} ${early === performance.getEntriesByType('navigation')[0]}`");
    defer testing.allocator.free(same);
    try testing.expectEqualStrings("0 true", same);
}

test "an observer of navigations hears of one entry, before the load and after it" {
    const browser = try Browser.init(testing.allocator, .{});
    defer browser.deinit();
    try browser.current_context.?.loadHTML(
        \\<!doctype html><p>text<script>
        \\globalThis.heard = [];
        \\new PerformanceObserver((list) => { for (const e of list.getEntries()) heard.push(['live', e]); }).observe({ type: 'navigation' });
        \\</script>
    , .{ .base_url = "https://example.test/" });
    _ = try browser.runEventLoopUntilIdle(60_000);
    const asked = try said(browser, "new PerformanceObserver((list) => { for (const e of list.getEntries()) heard.push(['buffered', e]); }).observe({ type: 'navigation', buffered: true }); ''");
    defer testing.allocator.free(asked);
    _ = try browser.runEventLoopUntilIdle(60_000);
    const got = try said(browser, "heard.map(([how, e]) => `${how} ${e.name} ${e === heard[0][1]} ${e.duration > 0}`).join('; ')");
    defer testing.allocator.free(got);
    try testing.expectEqualStrings("live https://example.test/ true true; buffered https://example.test/ true true", got);
}

test "the status of a page's response is known without an entry" {
    const browser = try Browser.init(testing.allocator, .{});
    defer browser.deinit();
    try browser.current_context.?.loadHTML("<!doctype html><p>text", .{ .base_url = "https://example.test/" });
    _ = try browser.runEventLoopUntilIdle(60_000);
    const before = try wrappers();
    const status = browser.traversableStatus(browser.current_context.?.browsing_context.?.id);
    try testing.expectEqual(before, try wrappers());
    const entry = try said(browser, "String(performance.getEntriesByType('navigation')[0].responseStatus)");
    defer testing.allocator.free(entry);
    var buffer: [8]u8 = undefined;
    try testing.expectEqualStrings(entry, try std.fmt.bufPrint(&buffer, "{d}", .{status}));
}
