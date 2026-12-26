//! An operation of the Cache API is there until its last step is through (GitHub #1812). Every answer that add() and addAll() ask for holds the operation, and
//! the one that came last let go of it before the step that puts them into the cache.
//!
//! Guarded: what add() and addAll() keep of answers of several kinds, alone and beside one another, in each order; and that an answer that cannot be kept
//! refuses them all.
const std = @import("std");
const give_up = @import("give_up");
const hc1 = @import("hc1_http_server.zig");
const Browser = @import("browser").Browser;

const testing = std.testing;

const page =
    \\<!doctype html><script>
    \\(async () => {
    \\  const said = [];
    \\  for (const list of [['none'], ['none?1', 'none?2'], ['none', 'some'], ['some', 'none'], ['empty'], ['some'], ['none', 'missing'], ['missing', 'none']]) {
    \\    const cache = await caches.open(list.join()), ways = list.length === 1 ? [() => cache.add(list[0]), () => cache.addAll(list)] : [() => cache.addAll(list)];
    \\    for (const way of ways) {
    \\      const how = await way().then(() => 'kept', (e) => e.name), kept = [];
    \\      for (const name of list) { const answer = await cache.match(name); kept.push(answer ? answer.status + '[' + await answer.text() + ']' : 'no'); }
    \\      said.push(list + ' ' + how + ' ' + kept);
    \\      for (const key of await cache.keys()) await cache.delete(key);
    \\    }
    \\  }
    \\  globalThis.told = said.join('\n');
    \\})().catch((e) => { globalThis.told = 'threw ' + e; });
    \\</script>
;

const routes = [_]hc1.Route{
    .{ .path = "/page.html", .body = page, .content_type = "text/html" },
    .{ .path = "/none", .status = "204 No Content" },
    .{ .path = "/none?1", .status = "204 No Content" },
    .{ .path = "/none?2", .status = "204 No Content" },
    .{ .path = "/some", .body = "some" },
    .{ .path = "/empty" },
};

test "bst598 cache operation: add() and addAll() put every answer into the cache, whatever came last" {
    const server = try hc1.Server.start(testing.allocator, &routes);
    defer server.stop();
    var buffer: [64]u8 = undefined;
    const proxy = try server.proxyUrl(&buffer);
    const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "", .proxy = .{ .manual = .{ .http = proxy, .no_proxy = "" } } });
    defer browser.deinit();
    try browser.navigate("http://localhost/page.html", .window);
    const waiting = give_up.Deadline.default();
    while (true) {
        const told = if (browser.current_context) |context| try context.evaluateScriptToString("globalThis.told || ''", testing.allocator) else try testing.allocator.dupe(u8, "");
        defer testing.allocator.free(told);
        if (told.len != 0 or waiting.expired()) return testing.expectEqualStrings(
            \\none kept 204[]
            \\none kept 204[]
            \\none?1,none?2 kept 204[],204[]
            \\none,some kept 204[],200[some]
            \\some,none kept 200[some],204[]
            \\empty kept 200[]
            \\empty kept 200[]
            \\some kept 200[some]
            \\some kept 200[some]
            \\none,missing TypeError no,no
            \\missing,none TypeError no,no
        , told);
        _ = try browser.runEventLoopBlocking(20);
    }
}
