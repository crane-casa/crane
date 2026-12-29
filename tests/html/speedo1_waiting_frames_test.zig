//! A document in which no script runs has no JavaScript realm of the engine's (GitHub #1981): a frame with a picture or an advertisement, a page that is text.
//! In 43 recorded pages 450 of 682 documents in frames had none.
//!
//! - Guarded: contexts are made for the documents in which a script runs, and for no other, whatever became of these on the way: parsed, loaded, shown, navigated, left.
//! - Guarded: whoever reaches into such a document finds everything as it was, and what it finds is one object each time.
//! - Guarded: the events that others hear of it come as before.

const std = @import("std");
const testing = std.testing;
const engine = @import("engine");
const Browser = @import("browser").Browser;

fn contexts() !i64 {
    const counters = try engine.diagnosticCounters(testing.allocator);
    defer testing.allocator.free(counters);
    for (counters) |c| if (std.mem.eql(u8, c.name, "window_contexts_made")) return c.value;
    return error.CounterMissing;
}

fn load(browser: *Browser, html: []const u8) !void {
    try browser.current_context.?.loadHTML(html, .{ .base_url = "https://example.test/" });
    _ = try browser.runEventLoopUntilIdle(60_000);
}

fn expectSaid(browser: *Browser, expected: []const u8, script: []const u8) !void {
    const said = try browser.current_context.?.evaluateScriptToString(script, testing.allocator);
    defer testing.allocator.free(said);
    try testing.expectEqualStrings(expected, said);
}

test "a page without a script has no context" {
    const browser = try Browser.init(testing.allocator, .{});
    defer browser.deinit();
    try load(browser, "<!doctype html><title>A</title><style>p { color: red }</style><p>text <a href=b>link</a><img alt=x><form><input name=n></form><details><summary>s</summary>d</details>");
    try testing.expectEqual(0, try contexts());
    try load(browser, "<!doctype html><title>B</title><p>the next one");
    try testing.expectEqual(0, try contexts());
    try expectSaid(browser, "B, the next one, complete", "[document.title, document.body.textContent, document.readyState].join(', ')");
    try testing.expectEqual(1, try contexts());
}

test "a frame has a context when a script runs in it, and not before" {
    const browser = try Browser.init(testing.allocator, .{});
    defer browser.deinit();
    try load(browser,
        \\<!doctype html><script>said = []; addEventListener('message', (e) => said.push(e.data));</script>
        \\<iframe></iframe><iframe srcdoc='<p id=p>one<img alt=x>'></iframe><iframe src='data:text/html,<p>two'></iframe>
        \\<iframe srcdoc='<p>three<script>parent.postMessage("three", "*")</script>'></iframe>
    );
    try expectSaid(browser, "three", "said.join()");
    // The page's and the fourth frame's.
    try testing.expectEqual(2, try contexts());
}

test "the load of a frame without a script is heard by who listens to it" {
    const browser = try Browser.init(testing.allocator, .{});
    defer browser.deinit();
    try load(browser,
        \\<!doctype html><script>loads = 0;</script><iframe onload="loads++" srcdoc="<p>one"></iframe><iframe onload="loads++" src="data:text/html,<p>two"></iframe>
    );
    try expectSaid(browser, "2", "String(loads)");
    try testing.expectEqual(1, try contexts());
}

test "who reaches into a frame that had no script finds it as it is, the same each time" {
    const browser = try Browser.init(testing.allocator, .{});
    defer browser.deinit();
    try load(browser, "<!doctype html><script>1</script><iframe name=f srcdoc='<title>T</title><p id=p>one'></iframe>");
    try testing.expectEqual(1, try contexts());
    try expectSaid(browser, "T, one, complete, true, true, true, true",
        \\(() => { const f = document.querySelector('iframe'), d = f.contentDocument, w = f.contentWindow, p = d.getElementById('p'); p.mine = d;
        \\  return [d.title, p.textContent, d.readyState, w === frames[0] && w === window.f, w.document === d && d.defaultView === w,
        \\    p instanceof w.HTMLParagraphElement && !(p instanceof HTMLParagraphElement), w.p === p && f.contentDocument.getElementById('p').mine === d].join(', '); })()
    );
    try testing.expectEqual(2, try contexts());
    engine.requestGarbageCollection(browser.getAgent().?);
    try expectSaid(browser, "true", "String(frames[0].p.mine === frames[0].document)");
}

test "a frame that goes on to another page and is taken away had no context, and leaves nothing" {
    const browser = try Browser.init(testing.allocator, .{});
    defer browser.deinit();
    try load(browser, "<!doctype html><iframe srcdoc='<p>one'></iframe><script>const f = document.querySelector('iframe'); next = () => { f.srcdoc = '<p>next'; }; gone = () => f.remove();</script>");
    try browser.current_context.?.runScript("next()");
    _ = try browser.runEventLoopUntilIdle(60_000);
    try testing.expectEqual(1, try contexts());
    try browser.current_context.?.runScript("gone()");
    _ = try browser.runEventLoopUntilIdle(60_000);
    try testing.expectEqual(1, try contexts());
}

test "what a document without a script shows and does is as in any other, and needs no context" {
    const browser = try Browser.init(testing.allocator, .{});
    defer browser.deinit();
    try load(browser,
        \\<!doctype html><title>A</title><link rel=stylesheet href="data:text/css,p { color: rgb(1, 2, 3) }"><style>b:hover { left: 9px }</style>
        \\<p>text</p><b>bold</b><img src="data:image/gif;base64,R0lGODlhAQABAAAAACw="><img src="data:image/png,broken"><details open><summary>s</summary>d</details>
        \\<dialog open>q</dialog><input autofocus><select><option>1</select><textarea>t</textarea><video controls></video><object data="data:text/html,<p>o"></object>
        \\<svg><circle r=3><animate attributeName=r to=9 dur=1s /></circle></svg><p id=t popover>pop</p><table><tr><td>1</table><meta http-equiv=content-language content=de>
    );
    try testing.expectEqual(0, try contexts());
    try expectSaid(browser, "rgb(1, 2, 3), complete, true, INPUT, 2", "[getComputedStyle(document.querySelector('p')).color, document.readyState, document.querySelector('details').open, document.activeElement.tagName, String(document.querySelectorAll('img').length)].join(', ')");
    try testing.expectEqual(1, try contexts());
}

test "a page without a script is left, comes back and is left again" {
    const browser = try Browser.init(testing.allocator, .{});
    defer browser.deinit();
    for ([_][]const u8{ "<!doctype html><title>1</title><p>a<iframe srcdoc='<p>in'></iframe>", "<!doctype html><title>2</title><p>b", "<!doctype html><title>3</title><script>3</script>", "<!doctype html><title>4</title><p>d" }, 0..) |html, i| {
        var url: [40]u8 = undefined;
        try browser.current_context.?.loadHTML(html, .{ .base_url = try std.fmt.bufPrint(&url, "https://example.test/{d}", .{i}) });
        _ = try browser.runEventLoopUntilIdle(60_000);
    }
    try testing.expectEqual(1, try contexts());
    try expectSaid(browser, "4", "document.title");
    try testing.expectEqual(2, try contexts());
}
