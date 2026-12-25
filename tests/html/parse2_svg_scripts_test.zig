//! A script of a drawing is prepared as an HTML script is, with its `href` for the `src` (SVG 2 15.9 "following prepare the script element",
//! HTML 13.2.6.5; GitHub #1196). It had an algorithm of its own, which knew no module, no `async` and no `defer`, asked an HTML script's
//! `language`, and waited for no style sheet.
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");
const http = @import("module1_http_server.zig");
const loop_settle = @import("loop_settle.zig");
const Browser = @import("browser").Browser;

const quiet_head = "<!doctype html><script>var log = []; addEventListener('load', () => log.push('load'));</script><body>";
const head = "<!doctype html><script>var log = []; document.addEventListener('DOMContentLoaded', () => log.push('parsed')); addEventListener('load', () => log.push('load'));</script><body>";
const next = "<script>log.push('next')</script>";
const script_type = "text/javascript";
const html_type = "text/html";

/// Each page, and what its log says at the end.
const pages = [_]struct { path: []const u8, body: []const u8, log: []const u8, type: []const u8 = html_type }{
    .{ .path = "/inline-module", .body = head ++ "<svg><script type=module>log.push('module ' + (import.meta.url === document.URL) + ' ' + document.readyState + ' ' + document.currentScript)</script></svg>" ++ next, .log = "next,module true interactive null,parsed,load" },
    .{ .path = "/module", .body = head ++ "<svg><script type=module href=/module.js onload=\"log.push('its load')\"></script></svg>" ++ next, .log = "next,dependency,module.js,its load,parsed,load" },
    .{ .path = "/module-xlink", .body = head ++ "<svg><script type=module xlink:href=/dependency.js></script></svg>" ++ next, .log = "next,dependency,parsed,load" },
    .{ .path = "/defer", .body = head ++ "<svg><script defer href=/classic.js></script></svg>" ++ next, .log = "next,classic script,parsed,load" },
    .{ .path = "/blocking", .body = head ++ "<svg><script href=/classic.js></script></svg>" ++ next, .log = "classic script,next,parsed,load" },
    .{ .path = "/sheet", .body = head ++ "<link rel=stylesheet href=/sheet.css><svg><script>log.push(getComputedStyle(document.body).position)</script></svg>" ++ next, .log = "fixed,next,parsed,load" },
    .{ .path = "/language", .body = head ++ "<svg><script language=javascript1.9>log.push('language')</script><script for=window event=onclick>log.push('for')</script><script nomodule>log.push('nomodule')</script></svg>" ++ next, .log = "language,for,nomodule,next,parsed,load" },
    .{ .path = "/none", .body = head ++ "<svg><script href=/nothing.js onerror=\"log.push('error')\"></script><script type=module href=/nothing.js onerror=\"log.push('no module')\"></script></svg>" ++ next, .log = "error,next,no module,parsed,load" },
    .{ .path = "/written", .body = head ++ "<svg><script><![CDATA[document.write('<script href=/classic.js><\\/script><script>log.push(\"written\")<\\/script>'); log.push('writer')]]></script></svg>" ++ next, .log = "writer,classic script,written,next,parsed,load" },
    // A module that a script made runs when it has come, before the page is parsed or after.
    .{ .path = "/inserted", .body = quiet_head ++ "<svg></svg><script>const add = (text, type) => { const s = document.createElementNS('http://www.w3.org/2000/svg', 'script'); s.setAttribute('type', type); s.textContent = text; document.querySelector('svg').append(s); };" ++
        "add(\"log.push('module')\", 'module'); add(\"log.push('classic')\", ''); add(\"log.push('data')\", 'text/plain'); log.push('adder')</script>", .log = "classic,adder,module,load" },
    .{ .path = "/moved", .body = head ++ "<iframe></iframe><iframe></iframe><script>const [a, b] = Array.from(frames); a.document.open(); a.document.write('<svg><script id=moved>'); b.document.body.append(a.document.getElementById('moved'));" ++
        "a.document.write('parent.log.push(\"moved\")<\\/script><script>parent.log.push(\"stays\")<\\/script></svg>'); a.document.close()</script>", .log = "stays,parsed,load" },
    .{ .path = "/drawing", .type = "image/svg+xml", .body = "<svg xmlns='http://www.w3.org/2000/svg'><script>var log = []; document.addEventListener('DOMContentLoaded', () => log.push('parsed')); addEventListener('load', () => log.push('load'));</script>" ++
        "<script type='module' href='/module.js'/><script defer='' href='/classic.js'/><script>log.push('next')</script></svg>", .log = "next,dependency,module.js,classic script,parsed,load" },
};
const files = [_]http.Route{
    .{ .path = "/module.js", .content_type = script_type, .body = "import './dependency.js'; log.push(import.meta.url.slice(-9));" },
    .{ .path = "/dependency.js", .content_type = script_type, .body = "log.push('dependency')" },
    .{ .path = "/classic.js", .content_type = script_type, .body = "log.push('classic ' + document.currentScript.localName)" },
    .{ .path = "/sheet.css", .content_type = "text/css", .body = "body { position: fixed }" },
};
const routes = made: {
    var all: [pages.len + files.len]http.Route = undefined;
    for (pages, all[0..pages.len]) |page, *route| route.* = .{ .path = page.path, .content_type = page.type, .body = page.body };
    @memcpy(all[pages.len..], &files);
    break :made all;
};

fn everyPage() !void {
    const server = try http.Server.start(testing.allocator, &routes);
    defer server.stop();
    var buffer: [64]u8 = undefined;
    const proxy = try server.proxyUrl(&buffer);
    const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "", .proxy = .{ .manual = .{ .http = proxy, .no_proxy = "" } } });
    defer browser.deinit();
    var failed = false;
    for (pages) |page| {
        const url = try std.mem.concat(testing.allocator, u8, &.{ "http://drawing.test", page.path });
        defer testing.allocator.free(url);
        try browser.navigate(url, .window);
        try loop_settle.settle(browser);
        const log = try browser.current_context.?.evaluateScriptToString("log.join()", testing.allocator);
        defer testing.allocator.free(log);
        if (std.mem.eql(u8, log, page.log)) continue;
        failed = true;
        std.debug.print("{s}:\n  want {s}\n  got  {s}\n", .{ page.path, page.log, log });
    }
    if (failed) return error.TestUnexpectedResult;
}

test "the scripts of a drawing run where an HTML page's do: modules, deferred ones, those that a style sheet holds back (GitHub #1196)" {
    try helpers.onFreshThread(everyPage);
}
