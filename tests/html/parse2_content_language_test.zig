//! What a response's `Content-Language` says is the language of its document where nothing in the document says another (HTML 3.2.6.2: "language
//! information from a higher-level protocol (such as HTTP), if any, must be used as the final fallback language").
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");
const http = @import("hc1_http_server.zig");
const loop_settle = @import("loop_settle.zig");
const Browser = @import("browser").Browser;

const said = "<script>const said = d => ['ko', 'ja', 'zh'].filter(l => d.documentElement.matches(':lang(' + l + ')')).join('+') || 'none'; addEventListener('load', () => { answer = said(document) + (self.frame ? ', a frame ' + said(frame.contentDocument) : '') })</script>";

/// Each page, its header, and what `:lang()` says of its root.
const pages = [_]struct { path: []const u8, header: []const u8, body: []const u8, want: []const u8, type: []const u8 = "text/html" }{
    .{ .path = "/one", .header = "Content-Language: ko\r\n", .body = "<!doctype html>" ++ said, .want = "ko" },
    // The first of several, as in all three browsers.
    .{ .path = "/several", .header = "Content-Language: ko , ja\r\nContent-Language: zh\r\n", .body = "<!doctype html>" ++ said, .want = "ko" },
    // The pragma, and the attribute, go before it.
    .{ .path = "/pragma", .header = "Content-Language: ko\r\n", .body = "<!doctype html><meta http-equiv=content-language content=zh>" ++ said, .want = "zh" },
    .{ .path = "/attribute", .header = "Content-Language: ko\r\n", .body = "<!doctype html><html lang=ja>" ++ said, .want = "ja" },
    .{ .path = "/unknown", .header = "Content-Language: ko\r\n", .body = "<!doctype html><html lang=''>" ++ said, .want = "none" },
    // Nothing of it is the next document's, nor another one's.
    .{ .path = "/none", .header = "", .body = "<!doctype html><iframe id=frame src=/one></iframe>" ++ said, .want = "none, a frame ko" },
    .{ .path = "/drawing", .header = "Content-Language: ja\r\n", .type = "image/svg+xml", .body = "<svg xmlns='http://www.w3.org/2000/svg'><script>answer = ['ko', 'ja'].filter(l => document.documentElement.matches(':lang(' + l + ')')).join('+')</script></svg>", .want = "ja" },
};
const routes = made: {
    var all: [pages.len]http.Route = undefined;
    for (pages, &all) |page, *route| route.* = .{ .path = page.path, .content_type = page.type, .body = page.body, .headers = page.header };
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
        const url = try std.mem.concat(testing.allocator, u8, &.{ "http://language.test", page.path });
        defer testing.allocator.free(url);
        try browser.navigate(url, .window);
        try loop_settle.settle(browser);
        const answer = try browser.current_context.?.evaluateScriptToString("answer", testing.allocator);
        defer testing.allocator.free(answer);
        if (std.mem.eql(u8, answer, page.want)) continue;
        failed = true;
        std.debug.print("{s}: want {s}, got {s}\n", .{ page.path, page.want, answer });
    }
    if (failed) return error.TestUnexpectedResult;
}

test "the language that a response's header says is its document's, where the document says none" {
    try helpers.onFreshThread(everyPage);
}
