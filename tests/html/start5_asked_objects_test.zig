//! What a window keeps for its scripts is made for the one that asks (GitHub #1981). A page's script that never says `location` had one made all the same, with
//! the wrapper and the interface's template that a script sees of it.
//!
//! - Guarded: a page whose script reads `location` has one wrapper more than a page whose script does not; so has a page with a frame.
//! - Guarded: a Location that is made late knows what an early one was told: its window, its navigable, and the URL of its document.
//! - Guarded: a frame's document has its URL whether a Location was made there or not.

const std = @import("std");
const testing = std.testing;
const engine = @import("engine");
const Browser = @import("browser").Browser;

fn wrappers() !i64 {
    const counters = try engine.diagnosticCounters(testing.allocator);
    defer testing.allocator.free(counters);
    for (counters) |c| if (std.mem.eql(u8, c.name, "wrapper_cache_entries")) return c.value;
    return error.CounterMissing;
}

fn load(browser: *Browser, html: []const u8) !void {
    const page = try std.mem.concat(testing.allocator, u8, &.{ "<!doctype html><title>t</title><link rel=icon href='data:,'>", html });
    defer testing.allocator.free(page);
    try browser.current_context.?.loadHTML(page, .{ .base_url = "https://example.test/a" });
    _ = try browser.runEventLoopUntilIdle(60_000);
}

/// The wrappers that a Browser has with this one page.
fn wrappersOf(html: []const u8) !i64 {
    const browser = try Browser.init(testing.allocator, .{});
    defer browser.deinit();
    try load(browser, html);
    return wrappers();
}

fn expectSaid(browser: *Browser, expression: []const u8, want: []const u8) !void {
    const said = try browser.current_context.?.evaluateScriptToString(expression, testing.allocator);
    defer testing.allocator.free(said);
    try testing.expectEqualStrings(want, said);
}

test "a page whose script does not say location has none made" {
    const without = try wrappersOf("<p>one<script>window.a = 1</script>");
    const with = try wrappersOf("<p>one<script>window.a = window.location</script>");
    try testing.expectEqual(1, with - without);
}

test "nor has a frame whose script does not say it" {
    const without = try wrappersOf("<iframe srcdoc='<script>window.a = 1</script>'></iframe>");
    const with = try wrappersOf("<iframe srcdoc='<script>window.a = window.location</script>'></iframe>");
    try testing.expectEqual(1, with - without);
}

test "a frame's document has its URL, and a Location that is made late goes where it is sent" {
    const browser = try Browser.init(testing.allocator, .{});
    defer browser.deinit();
    try load(browser,
        \\<iframe id=f src="data:text/html,<p id=p>one<script>parent.postMessage(document.URL.slice(0, 15), '*')</script>"></iframe><iframe id=g></iframe>
        \\<script>said = []; onmessage = (e) => said.push(e.data)</script>
    );
    try expectSaid(browser, "said.join()", "data:text/html,");
    // Nobody has read one of the frame's or of this page's before.
    try expectSaid(browser, "g.contentWindow.location.href", "about:blank");
    try expectSaid(browser, "g.contentWindow.location = 'data:text/html,<script>parent.postMessage(\"two \" + location.href.length, \"*\")</script>'; 'sent'", "sent");
    _ = try browser.runEventLoopUntilIdle(60_000);
    try expectSaid(browser, "said.length + ' ' + said[1].slice(0, 4)", "2 two ");
    try expectSaid(browser, "location.href + ' ' + (location === document.location) + ' ' + (location === window.location)", "https://example.test/a true true");
    try expectSaid(browser, "location.hash = 'x'; location.href + ' ' + document.URL", "https://example.test/a#x https://example.test/a#x");
}
