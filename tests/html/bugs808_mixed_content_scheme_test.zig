//! Mixed Content 4.3: only a page whose origin's scheme is https restricts
//! mixed content (GitHub #328, [ruling bugs808-4]). A page of
//! http://localhost, which is potentially trustworthy too, was refused every
//! plain http image, script, frame and fetch from another host.
const std = @import("std");
const browser_mod = @import("browser");
const helpers = @import("edges_node_holders_helpers.zig");
const http = @import("hc1_http_server.zig");
const loop_settle = @import("loop_settle.zig");
const testing = std.testing;

const plain_requests =
    \\new Image().src = 'http://other.test/image.png';
    \\document.head.append(Object.assign(document.createElement('script'), { src: 'http://other.test/script.js' }));
    \\document.body.append(Object.assign(document.createElement('iframe'), { src: 'http://other.test/frame.html' }));
    \\fetch('http://other.test/data.txt', { mode: 'no-cors' }).catch(() => {});
;
// Each worker ends itself: a page with a worker has a loop that never goes idle.
const worker_request = "fetch('http://other.test/worker.txt', { mode: 'no-cors' }).catch(() => {}).finally(() => close());";
const data_worker_request = "new Worker(`data:text/javascript,fetch('http://other.test/data-worker.txt', { mode: 'no-cors' }).catch(() => {}).finally(() => close())`)";

const routes = [_]http.Route{
    .{ .path = "/image.png", .content_type = "image/png", .body = "not a picture" },
    .{ .path = "/script.js", .content_type = "text/javascript", .body = "0" },
    .{ .path = "/frame.html", .content_type = "text/html", .body = "<p>frame</p>" },
    .{ .path = "/data.txt", .content_type = "text/plain", .body = "data" },
    .{ .path = "/worker.txt", .content_type = "text/plain", .body = "data" },
    .{ .path = "/data-worker.txt", .content_type = "text/plain", .body = "data" },
    // The pages' own.
    .{ .path = "/inner.html", .content_type = "text/html", .body = "<!doctype html><body><script>" ++ plain_requests ++ "</script></body>" },
    .{ .path = "/worker.js", .content_type = "text/javascript", .body = worker_request },
};

/// Runs `script` in a page at `url`, and says when the requests of `expected` are not the ones that got through to other hosts.
/// Every host is the test's server, as the Browser's proxy.
fn expectLoads(url: []const u8, script: []const u8, expected: []const []const u8) !void {
    const server = try http.Server.start(testing.allocator, &routes);
    defer server.stop();
    var proxy_buf: [64]u8 = undefined;
    const proxy = try server.proxyUrl(&proxy_buf);
    const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "", .proxy = .{ .manual = .{ .http = proxy, .https = proxy, .no_proxy = "" } } });
    defer browser.deinit();
    try browser.navigate("about:blank", .window);
    const page = browser.current_context orelse return error.NoPage;
    try page.loadHTML("<!doctype html><body></body>", .{ .base_url = url });
    try page.runScript(script);
    try loop_settle.settle(browser);
    var wrong = false;
    for (routes) |route| {
        const wanted = for (expected) |path| {
            if (std.mem.eql(u8, path, route.path)) break true;
        } else false;
        if ((server.count(route.path) != 0) == wanted) continue;
        std.debug.print("{s}: {s} was {s}\n", .{ url, route.path, if (wanted) "refused" else "loaded" });
        wrong = true;
    }
    if (wrong) return error.WrongRequests;
}

const all_four = [_][]const u8{ "/image.png", "/script.js", "/frame.html", "/data.txt" };

fn plainPages() !void {
    for ([_][]const u8{ "http://localhost/page.html", "http://127.0.0.1:8000/page.html", "http://plain.test/page.html", "file:///page.html" }) |url|
        try expectLoads(url, plain_requests, &all_four);
}

test "a page of http://localhost loads plain http images, scripts, frames and fetches from other hosts" {
    try helpers.onFreshThread(plainPages);
}

fn localWorkers() !void {
    // A worker of the page's own origin, and one of no origin, which follows the page that made it.
    try expectLoads("http://localhost/page.html", "new Worker('/worker.js');" ++ data_worker_request, &.{ "/worker.js", "/worker.txt", "/data-worker.txt" });
}

test "a worker that a page of http://localhost makes follows the page" {
    try helpers.onFreshThread(localWorkers);
}

fn securePages() !void {
    try expectLoads("https://secure.test/page.html", plain_requests ++ data_worker_request, &.{});
    // The loopback address's page may load in the https one, and is held to its rule.
    try expectLoads("https://secure.test/page.html", "document.body.append(Object.assign(document.createElement('iframe'), { src: 'http://127.0.0.1/inner.html' }));", &.{"/inner.html"});
}

test "an https page is still refused them, and so are its worker and a page of http://127.0.0.1 inside it" {
    try helpers.onFreshThread(securePages);
}
