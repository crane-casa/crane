//! The body of a response as Network.getResponseBody tells it (GitHub #1345): text in the encoding that the response, its document or its
//! style sheet names, and base64 where it has bytes that are none of it. Asked of Chrome 160: wpt-results/lanes/cmds1/evidence/bodies/
//! bodies-chrome160.txt.

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

/// "Привет" in windows-1251 and "こんにちは" in Shift_JIS.
const hello = "Привет";
const ru = "\xcf\xf0\xe8\xe2\xe5\xf2";
const ja = "\x82\xb1\x82\xf1\x82\xc9\x82\xbf\x82\xcd";

fn typed(comptime content_type: []const u8) []const u8 {
    return "Content-Type: " ++ content_type ++ "\r\n";
}

const pages = [_]events.Page{
    .{ "/p", "<!doctype html><title>p</title>", "" },
    .{ "/ru", "<title>t</title>" ++ ru, typed("text/html; charset=windows-1251") },
    .{ "/ru-meta", "<meta charset=windows-1251>" ++ ru, "" },
    .{ "/ja", ja, typed("text/html; charset=Shift_JIS") },
    .{ "/bad", "a\xffb", typed("text/html; charset=utf-8") },
    .{ "/svg", "<?xml version=\"1.0\" encoding=\"windows-1251\"?><svg xmlns=\"http://www.w3.org/2000/svg\"><title>" ++ ru ++ "</title></svg>", typed("image/svg+xml") },
    .{ "/ru-page", "<script src=/ru.js></script><link rel=stylesheet href=/ru.css><link rel=stylesheet href=/named.css><script src=/bad.js></script>" ++
        "<script src=/ja.js charset=Shift_JIS></script><script src=/utf8.js></script><script type=module src=/module.js></script>" ++
        "<link rel=stylesheet href=/ja.css charset=Shift_JIS><link rel=stylesheet href=/importer.css>", typed("text/html; charset=windows-1251") },
    .{ "/ru.js", "ru = \"" ++ ru ++ "\"", typed("text/javascript") },
    .{ "/bad.js", "bad = \"\xff\"", typed("text/javascript; charset=utf-8") },
    .{ "/ru.css", "p::after { content: \"" ++ ru ++ "\" }", typed("text/css") },
    .{ "/named.css", "@charset \"Shift_JIS\"; p::after { content: \"" ++ ja ++ "\" }", typed("text/css") },
    .{ "/ja.js", "ja = \"" ++ ja ++ "\"", typed("text/javascript") },
    .{ "/utf8.js", "utf8 = \"" ++ hello ++ "\"", typed("text/javascript") },
    .{ "/module.js", "module = \"" ++ hello ++ "\"", typed("text/javascript") },
    .{ "/ja.css", "q::after { content: \"" ++ ja ++ "\" }", typed("text/css") },
    .{ "/importer.css", "@charset \"Shift_JIS\"; @import \"/imported.css\";", typed("text/css") },
    .{ "/imported.css", "s::after { content: \"" ++ ja ++ "\" }", typed("text/css") },
    .{ "/ru.json", "{\"a\":\"" ++ ru ++ "\"}", typed("application/json; charset=windows-1251") },
    .{ "/bad.json", "{\"a\":\"\xff\"}", typed("application/json") },
    .{ "/plain", "a\xffb", typed("text/plain") },
    .{ "/unknown", "a\xffb", typed("text/plain; charset=nothing") },
    .{ "/utf8", hello, typed("text/plain") },
    .{ "/utf16", "\x1f\x04\x40\x04", typed("text/plain; charset=utf-16le") },
    .{ "/bom", "\xef\xbb\xbfab", typed("text/plain") },
    .{ "/binary", "\x80\xc3\x28\xff\x41", typed("application/javascript") },
    .{ "/octet", "plain", typed("application/octet-stream") },
};

/// Who asks for the body: the tab goes there, a page in windows-1251 loads it, or script does.
const By = enum { document, page, fetch, xhr };
const Told = union(enum) { text: []const u8, base64: []const u8 };
const Case = struct { By, []const u8, Told };

const cases = [_]Case{
    .{ .document, "/ru", .{ .text = "<title>t</title>" ++ hello } },
    .{ .document, "/ru-meta", .{ .text = "<meta charset=windows-1251>" ++ hello } },
    .{ .document, "/ja", .{ .text = "こんにちは" } },
    .{ .document, "/bad", .{ .base64 = "Yf9i" } },
    .{ .document, "/svg", .{ .text = "<?xml version=\"1.0\" encoding=\"windows-1251\"?><svg xmlns=\"http://www.w3.org/2000/svg\"><title>" ++ hello ++ "</title></svg>" } },
    // What a page has decoded for itself is text whatever is in it, in the page's own encoding where it names none.
    .{ .page, "/ru.js", .{ .text = "ru = \"" ++ hello ++ "\"" } },
    .{ .page, "/ru.css", .{ .text = "p::after { content: \"" ++ hello ++ "\" }" } },
    .{ .page, "/named.css", .{ .text = "@charset \"Shift_JIS\"; p::after { content: \"こんにちは\" }" } },
    .{ .page, "/bad.js", .{ .text = "bad = \"\u{fffd}\"" } },
    // As its element says, as its importer was read, or in UTF-8 for a module; and as the page has it, where that is not what was meant.
    .{ .page, "/ja.js", .{ .text = "ja = \"こんにちは\"" } },
    .{ .page, "/ja.css", .{ .text = "q::after { content: \"こんにちは\" }" } },
    .{ .page, "/imported.css", .{ .text = "s::after { content: \"こんにちは\" }" } },
    .{ .page, "/module.js", .{ .text = "module = \"" ++ hello ++ "\"" } },
    .{ .page, "/utf8.js", .{ .text = "utf8 = \"РџСЂРёРІРµС‚\"" } },
    .{ .fetch, "/ru", .{ .text = "<title>t</title>" ++ hello } },
    .{ .fetch, "/ru-meta", .{ .text = "<meta charset=windows-1251>" ++ hello } },
    .{ .fetch, "/ja", .{ .text = "こんにちは" } },
    .{ .fetch, "/bad", .{ .base64 = "Yf9i" } },
    .{ .fetch, "/ru.json", .{ .text = "{\"a\":\"" ++ hello ++ "\"}" } },
    .{ .fetch, "/bad.json", .{ .base64 = "eyJhIjoi/yJ9" } },
    .{ .fetch, "/plain", .{ .text = "aÿb" } },
    .{ .fetch, "/unknown", .{ .text = "aÿb" } },
    // Valid UTF-8 is taken for that, and a style sheet's own word is heeded (Chrome tells windows-1252 for both).
    .{ .fetch, "/utf8", .{ .text = hello } },
    .{ .fetch, "/named.css", .{ .text = "@charset \"Shift_JIS\"; p::after { content: \"こんにちは\" }" } },
    .{ .fetch, "/utf16", .{ .text = "Пр" } },
    .{ .fetch, "/bom", .{ .text = "ab" } },
    .{ .fetch, "/binary", .{ .base64 = "gMMo/0E=" } },
    .{ .fetch, "/octet", .{ .base64 = "cGxhaW4=" } },
    .{ .xhr, "/ru.json", .{ .text = "{\"a\":\"" ++ hello ++ "\"}" } },
    .{ .xhr, "/bad.json", .{ .base64 = "eyJhIjoi/yJ9" } },
};

test "a body is told in its own encoding, and in base64 where it is no text of it" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const tab: Tab = .first(&fx);
    _ = try tab.ok("Network.enable", .{});
    for (cases) |case| {
        const by, const path, const expected = case;
        errdefer std.debug.print("{t} {s}\n", .{ by, path });
        if (by == .fetch or by == .xhr) try tab.go("/p");
        const from = fx.rec.log.items.len;
        switch (by) {
            .document => try tab.go(path),
            .page => try tab.go("/ru-page"),
            .fetch => _ = try tab.says(try tab.format("fetch('{s}').then(r => r.arrayBuffer()).then(String)", .{path})),
            .xhr => _ = try tab.says(try tab.format("new Promise(done => {{ const x = new XMLHttpRequest; x.open('GET', '{s}'); x.onload = () => done('done'); x.send() }})", .{path})),
        }
        const url = try tab.format("{s}{s}", .{ fx.origin, path });
        const received = fx.rec.at(try fx.rec.awaitEvent("Network.responseReceived", tab.session, from, &.{.{ .path = "params.response.url", .equals = url }}));
        const id = cdp.stringAt(received, "params.requestId").?;
        _ = try fx.rec.awaitEvent("Network.loadingFinished", tab.session, from, &.{.{ .path = "params.requestId", .equals = id }});
        const told = try tab.ok("Network.getResponseBody", .{ .requestId = id });
        switch (expected) {
            inline else => |body| try testing.expectEqualStrings(body, cdp.stringAt(told, "body").?),
        }
        try testing.expectEqual(expected == .base64, cdp.at(told, "base64Encoded").?.bool);
    }
}
