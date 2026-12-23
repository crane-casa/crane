//! A value that script gives as a text outside any element - a FontFace's source, a
//! registered property's initial value, what CSSStyleValue.parse() takes - has the
//! base URL of the realm's document (GitHub #918): a url() in it that is relative is
//! an address beside that document. Each of them hands the document itself to the
//! parse, where a style attribute hands over its element.
const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const give_up = @import("give_up");
const hc1 = @import("hc1_http_server.zig");
const Browser = browser_mod.Browser;

const page =
    \\<!doctype html><body><p>text</p><iframe src="inner/frame.html"></iframe>
    \\<script>
    \\globalThis.said = [];
    \\const ask = (name, face, load) => load().then(() => said.push(name + ':ok'), (e) => said.push(name + ':' + e.name));
    \\const relative = new FontFace('relative', 'url(relative)'); ask('relative', relative, () => relative.load());
    \\const absolute = new FontFace('absolute', 'url(http://fonts.test/absolute)'); ask('absolute', absolute, () => absolute.load());
    \\const list = new FontFace('list', 'url("first") format("woff2"), url(second)'); ask('list', list, () => list.load());
    \\const added = new FontFace('added', 'url(added)'); document.fonts.add(added); ask('added', added, () => document.fonts.load('10px added'));
    \\onmessage = (event) => said.push(event.data);
    \\</script>
;

const frame =
    \\<!doctype html><script>
    \\const face = new FontFace('framed', 'url(framed)');
    \\face.load().then(() => parent.postMessage('framed:ok', '*'), (e) => parent.postMessage('framed:' + e.name, '*'));
    \\</script>
;

/// No answer is a font: each load() rejects once it has asked.
const routes = [_]hc1.Route{
    .{ .path = "/dir/page.html", .body = page, .content_type = "text/html" },
    .{ .path = "/dir/inner/frame.html", .body = frame, .content_type = "text/html" },
    .{ .path = "/dir/relative" },
    .{ .path = "/absolute" },
    .{ .path = "/dir/first" },
    .{ .path = "/dir/second" },
    .{ .path = "/dir/added" },
    .{ .path = "/dir/inner/framed" },
};

test "bst598 font source: a FontFace that script makes asks for each url() of its source, beside its document" {
    const server = try hc1.Server.start(testing.allocator, &routes);
    defer server.stop();
    var buffer: [64]u8 = undefined;
    const proxy = try server.proxyUrl(&buffer);
    const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "", .proxy = .{ .manual = .{ .http = proxy, .no_proxy = "" } } });
    defer browser.deinit();
    try browser.navigate("http://fonts.test/dir/page.html", .window);
    const waiting = give_up.Deadline.default();
    while (!waiting.expired()) {
        _ = try browser.runEventLoopBlocking(20);
        const context = browser.current_context orelse continue;
        const count = try context.evaluateScriptToString("typeof said === 'undefined' ? '' : String(said.length)", testing.allocator);
        defer testing.allocator.free(count);
        if (std.mem.eql(u8, count, "5")) break;
    }
    var wrong: usize = 0;
    for (routes[2..]) |route| if (server.count(route.path) != 1) {
        std.debug.print("{s} was asked for {d} times\n", .{ route.path, server.count(route.path) });
        wrong += 1;
    };
    const said = try browser.current_context.?.evaluateScriptToString("said.sort().join()", testing.allocator);
    defer testing.allocator.free(said);
    try testing.expectEqualStrings("absolute:NetworkError,added:NetworkError,framed:NetworkError,list:NetworkError,relative:NetworkError", said);
    try testing.expectEqual(@as(usize, 0), wrong);
}

test "bst598 font source: a registered property's initial value and a parsed CSSStyleValue have the document's base URL" {
    const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "" });
    defer browser.deinit();
    try browser.navigate("about:blank", .window);
    const context = browser.current_context orelse return error.NoPage;
    try context.loadHTML(
        \\<!doctype html><body><div id=e></div><script>globalThis.e = document.getElementById('e'); globalThis.map = e.attributeStyleMap;
        \\globalThis.shown = () => getComputedStyle(e).backgroundImage;</script>
    , .{ .base_url = "http://127.0.0.1:9/dir/page.html" });
    var wrong: usize = 0;
    for ([_][]const u8{
        "CSS.registerProperty({ name: '--registered', syntax: '<url>', inherits: false, initialValue: 'url(a.png)' }); getComputedStyle(e).getPropertyValue('--registered')",
        "map.set('background-image', CSSStyleValue.parse('background-image', 'url(a.png)')); shown()",
        "map.set('background-image', CSSStyleValue.parseAll('background-image', 'url(a.png)')[0]); shown()",
        "map.set('background-image', 'url(\"a.png\")'); shown()",
        "e.style.cssText = 'background-image: url(a.png)'; shown()",
        // Its base is what it was when the text was read.
        "const parsed = CSSStyleValue.parse('background-image', 'url(a.png)'); document.head.append(Object.assign(document.createElement('base'), { href: 'other/' })); map.set('background-image', parsed); shown()",
    }) |source| {
        const got = try context.evaluateScriptToString(source, testing.allocator);
        defer testing.allocator.free(got);
        if (std.mem.eql(u8, got, "url(\"http://127.0.0.1:9/dir/a.png\")")) continue;
        std.debug.print("{s}: {s}\n", .{ source, got });
        wrong += 1;
    }
    try testing.expectEqual(@as(usize, 0), wrong);
}
