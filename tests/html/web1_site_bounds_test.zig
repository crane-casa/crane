//! What a frame or a sheet of another site has of a page (GitHub #2582). (upstream: html/links/stylesheet/quirk-origin-check*.html, the-link-element/
//! link-style-quirks-crossorigin.html, html/cross-origin-embedder-policy/require-corp.https.html, the-iframe-element/sandbox-top-close.sub.window.js,
//! permissions/permissions-query-permissions-policy-attribute.https.sub.html)
const std = @import("std");
const browser_mod = @import("browser");
const helpers = @import("edges_node_holders_helpers.zig");
const http = @import("hc1_http_server.zig");
const loop_settle = @import("loop_settle.zig");
const testing = std.testing;

const isolated = "Cross-Origin-Embedder-Policy: require-corp\r\n";
const readable = "Access-Control-Allow-Origin: *\r\n";

// (The server is every host's: what a URL's host is, the page alone knows.)
const routes = [_]http.Route{
    .{ .path = "/quirks", .content_type = "text/html", .body = "<title>quirks</title><body>" },
    .{ .path = "/plain", .content_type = "text/plain", .body = "p { color: green }", .headers = readable },
    .{ .path = "/style.css", .content_type = "text/css", .body = "p { color: green }", .headers = readable },
    .{ .path = "/isolated", .content_type = "text/html", .body = "<!doctype html><title>isolated</title><body>", .headers = isolated },
    .{ .path = "/go", .status = "302 Found", .headers = "Location: http://page.localhost/isolated\r\n" },
    .{ .path = "/go-agreed", .status = "302 Found", .headers = "Location: http://page.localhost/isolated\r\nCross-Origin-Resource-Policy: cross-origin\r\n" },
    .{ .path = "/page", .content_type = "text/html", .body = "<!doctype html><title>page</title><body>" },
    .{ .path = "/asks", .content_type = "text/html", .body = "<!doctype html><script>(async () => { const said = []; for (const name of ['geolocation', 'clipboard-write', 'persistent-storage']) said.push((await navigator.permissions.query({ name })).state); parent.postMessage(said.join(), '*'); })()</script>" },
};

const Fixture = struct {
    server: *http.Server,
    proxy_buf: [64]u8 = undefined,
    browser: *browser_mod.Browser = undefined,

    fn open(self: *Fixture, url: []const u8) !void {
        self.* = .{ .server = try http.Server.start(testing.allocator, &routes) };
        errdefer self.server.stop();
        const proxy = try self.server.proxyUrl(&self.proxy_buf);
        self.browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "", .proxy = .{ .manual = .{ .http = proxy, .https = proxy, .no_proxy = "" } } });
        errdefer self.browser.deinit();
        try self.browser.navigate(url, .window);
        try loop_settle.settle(self.browser);
    }

    fn stop(self: *Fixture) void {
        self.browser.deinit();
        self.server.stop();
    }

    fn run(self: *Fixture, script: []const u8) !void {
        try (self.browser.current_context orelse return error.NoPage).runScript(script);
        try loop_settle.settle(self.browser);
    }

    fn expect(self: *Fixture, expected: []const u8, expression: []const u8) !void {
        const said = try (self.browser.current_context orelse return error.NoPage).evaluateScriptToString(expression, testing.allocator);
        defer testing.allocator.free(said);
        try testing.expectEqualStrings(expected, said);
    }
};

fn sheets() !void {
    var fixture: Fixture = undefined;
    try fixture.open("http://page.localhost/quirks");
    defer fixture.stop();
    try fixture.expect("BackCompat", "document.compatMode");
    try fixture.run(
        \\globalThis.heard = {};
        \\const add = (name, href, crossOrigin = null) => document.head.append(Object.assign(document.createElement('link'), { rel: 'stylesheet', crossOrigin, href, onload() { heard[name] = 'load' }, onerror() { heard[name] = 'error' } }));
        \\add('own', '/plain');
        \\add('own, asked as another', '/plain', 'anonymous');
        \\add('another', 'http://other.localhost/plain', 'anonymous');
        \\add('another, unread', 'http://other.localhost/plain');
        \\add('another, css', 'http://other.localhost/style.css', 'anonymous');
        \\add('data', 'data:text/plain,p { color: green }');
        \\add('data, css', 'data:text/css,p { color: green }');
        \\add('import', 'data:text/css,@import url("data:text/plain,p { color: green }");');
    );
    try fixture.expect("another, css: load; another, unread: error; another: error; data, css: load; data: error; import: error; own, asked as another: load; own: load", "Object.entries(heard).map(pair => pair.join(': ')).sort().join('; ')");
}

test "in quirks mode what is no style sheet by its type is one for its own site alone" {
    try helpers.onFreshThread(sheets);
}

fn redirects() !void {
    var fixture: Fixture = undefined;
    try fixture.open("http://page.localhost/isolated");
    defer fixture.stop();
    // (A frame that is refused shows a page of nobody's, which the page cannot look into.)
    try fixture.run(
        \\globalThis.add = (src) => { const frame = document.body.appendChild(document.createElement('iframe')); frame.src = src; return frame; };
        \\globalThis.frames_ = ['/isolated', 'http://other.localhost/go', 'http://other.localhost/go-agreed'].map(add);
    );
    try fixture.expect("isolated,refused,isolated", "frames_.map(frame => frame.contentDocument?.title ?? 'refused').join()");
}

test "a frame under an embedder policy shows what has agreed to it" {
    try helpers.onFreshThread(redirects);
}

fn closing() !void {
    var fixture: Fixture = undefined;
    try fixture.open("http://page.localhost/page");
    defer fixture.stop();
    for ([_][2][]const u8{ .{ "allow-scripts", "false" }, .{ "allow-scripts allow-same-origin", "false" }, .{ "allow-scripts allow-top-navigation", "true" } }) |case| {
        errdefer std.debug.print("{s}\n", .{case[0]});
        var buffer: [512]u8 = undefined;
        try fixture.run("globalThis.popup?.close(); globalThis.popup = open('about:blank')");
        try fixture.run(try std.fmt.bufPrint(&buffer, "popup.document.body.append(Object.assign(popup.document.createElement('iframe'), {{ sandbox: '{s}', srcdoc: '<script>top.close()<' + '/script>' }}))", .{case[0]}));
        try fixture.expect(case[1], "popup.closed");
    }
    try fixture.run("popup.close()");
}

test "a window that a script has opened stays or closes as its frames may ask" {
    try helpers.onFreshThread(closing);
}

fn asking() !void {
    var fixture: Fixture = undefined;
    try fixture.open("http://page.localhost/page");
    defer fixture.stop();
    for ([_][3][]const u8{
        .{ "/asks", "", "prompt,granted,prompt" },
        .{ "/asks", "geolocation 'none'", "denied,granted,prompt" },
        .{ "http://other.localhost/asks", "", "denied,denied,prompt" },
        .{ "http://other.localhost/asks", "geolocation; clipboard-write", "prompt,granted,prompt" },
    }) |case| {
        errdefer std.debug.print("{s} with {s}\n", .{ case[0], case[1] });
        var buffer: [512]u8 = undefined;
        try fixture.run(try std.fmt.bufPrint(&buffer, "globalThis.said = ''; onmessage = (event) => {{ said = event.data; }}; document.body.append(Object.assign(document.createElement('iframe'), {{ allow: \"{s}\", src: '{s}' }}))", .{ case[1], case[0] }));
        try fixture.expect(case[2], "said");
    }
}

test "a frame that may not use a feature is told that its permission is denied" {
    try helpers.onFreshThread(asking);
}
