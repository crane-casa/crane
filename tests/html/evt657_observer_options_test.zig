//! Lane evt657 (GitHub #1185): `observer.observe({ entryTypes: [...], buffered: true })`.
//!
//! Performance Timeline 4.3 step 3 has a TypeError for any member beside `entryTypes`, and Crane threw it, where the page's script ended.
//! No browser does: `type` beside it is the one that they refuse, and `buffered` says nothing there, for the entries that were before are
//! an observer's of one type.

const h = @import("refcount_holders_helpers.zig");
const std = h.std;
const testing = h.testing;

fn eachWay() !void {
    const page = try h.Page.open();
    defer page.close();
    try page.run(
        \\globalThis.heard = {};
        \\globalThis.refused = [];
        \\performance.mark('before');
        \\const ways = {
        \\  'types, buffered': { entryTypes: ['mark'], buffered: true },
        \\  'types, not buffered': { entryTypes: ['mark'], buffered: false },
        \\  'types, a threshold': { entryTypes: ['mark'], durationThreshold: 16 },
        \\  'types alone': { entryTypes: ['mark'] },
        \\  'types that nobody has, buffered': { entryTypes: ['nothing'], buffered: true },
        \\  'one type, buffered': { type: 'mark', buffered: true },
        \\  'one type': { type: 'mark' },
        \\  'both': { entryTypes: ['mark'], type: 'mark' },
        \\  'both, buffered': { entryTypes: ['mark'], type: 'mark', buffered: true },
        \\  'neither': { buffered: true },
        \\};
        \\globalThis.observers = Object.entries(ways).map(([way, options]) => {
        \\  heard[way] = [];
        \\  const observer = new PerformanceObserver((list) => { heard[way].push(...list.getEntries().map((e) => e.name)); });
        \\  try { observer.observe(options); } catch (e) { refused.push(way + ' ' + e.name); }
        \\  return observer;
        \\});
        \\performance.mark('after');
    );
    _ = try page.browser.runEventLoopBlocking(20);
    const context = page.browser.current_context orelse return error.NoPage;
    const got = try context.evaluateScriptToString("Object.entries(heard).filter(([way]) => !refused.some((r) => r.startsWith(way + ' '))).map(([way, names]) => way + ': ' + names).join('; ') + ' | ' + refused.join('; ')", testing.allocator);
    defer testing.allocator.free(got);
    try testing.expectEqualStrings("types, buffered: after; types, not buffered: after; types, a threshold: after; types alone: after; types that nobody has, buffered: ; " ++
        "one type, buffered: before,after; one type: after | both TypeError; both, buffered TypeError; neither TypeError", got);
}

test "evt657 #1185: an observer of several types may say what it wants buffered, and hears of what comes from there" {
    try h.onFreshThread(eachWay);
}
