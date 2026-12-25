//! What `Clear-Site-Data: "cache"` takes beside the stored answers of its origin (Clear Site Data 4.2.3; GitHub #1214): the permissions that
//! CORS preflights gave, by the origin that gave them and those that were given to it, and an answer that is still arriving, which its fetch
//! gets whole and nobody after it.
//!
//! Chrome 160 forgets the preflights of the page's own origin alone, Firefox 162 none; both ask again for an answer that was on its way
//! (wpt-results/lanes/parse2/evidence/clear-cache-preflights-chrome-firefox-crane.txt).
//!
//! The pages are on names below localhost, whose origins are trustworthy with http (4.2 step 1). The test's server is the Browser's proxy, and
//! counts what it is asked for: a preflight is one more request for the same path.
const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const helpers = @import("edges_node_holders_helpers.zig");
const http = @import("hc1_http_server.zig");
const loop_settle = @import("loop_settle.zig");
const Browser = @import("browser").Browser;

const allowed = "Access-Control-Allow-Origin: *\r\nAccess-Control-Allow-Headers: x-one\r\nAccess-Control-Max-Age: 600\r\n";
const routes = [_]http.Route{
    .{ .path = "/page", .content_type = "text/html", .body = "<!doctype html><script src=/steps.js></script><body>", .cache_control = "no-store" },
    .{ .path = "/steps.js", .content_type = "text/javascript", .cache_control = "no-store", .body = steps_script },
    .{ .path = "/api", .body = "data", .cache_control = "no-store", .headers = allowed },
    .{ .path = "/other", .body = "data", .cache_control = "no-store", .headers = allowed },
    .{ .path = "/clear", .body = "bye", .cache_control = "no-store", .headers = "Clear-Site-Data: \"cache\"\r\n" },
    .{ .path = "/kept", .body = "kept", .headers = "Clear-Site-Data: \"cache\"\r\n" },
    .{ .path = "/slow", .body = "slowslowslowslowslowslowslowslowslowslowslowslowslowslowslowslow", .trickle = true, .headers = "Access-Control-Allow-Origin: *\r\n" },
};

/// `ask(host)` needs a preflight, whose permission is good for ten minutes; `clear(host)` is a request with credentials for the header of that host.
const steps_script =
    \\const ask = async host => (await fetch(`http://${host}.localhost/${host}`, { headers: { 'x-one': '1' } })).text();
    \\const clear = host => fetch(`http://${host}.localhost/clear`, { mode: 'no-cors', credentials: 'include' });
    \\const run = steps => { globalThis.answer = 'pending'; steps().then(value => { answer = String(value); }, error => { answer = 'failed: ' + error; }); };
;

const Site = struct {
    server: *http.Server,
    browser: *Browser,
    proxy: [64]u8 = undefined,

    fn open(self: *Site) !void {
        self.server = try http.Server.start(testing.allocator, &routes);
        errdefer self.server.stop();
        const proxy = try self.server.proxyUrl(&self.proxy);
        self.browser = try Browser.init(testing.allocator, .{ .snapshot_path = "", .proxy = .{ .manual = .{ .http = proxy, .https = proxy, .no_proxy = "" } } });
        errdefer self.browser.deinit();
        try self.browser.navigate("http://shop.localhost/page", .window);
        try loop_settle.settle(self.browser);
    }

    fn close(self: *Site) void {
        self.browser.deinit();
        self.server.stop();
    }

    /// What `steps`, the body of an async function of the page, answers, and how often `path` has been asked for then.
    fn expect(self: *Site, steps: []const u8, want: []const u8, path: []const u8, asked: u32) !void {
        errdefer std.debug.print("{s}\n", .{steps});
        const context = self.browser.current_context orelse return error.NoPage;
        const source = try std.fmt.allocPrint(testing.allocator, "run(async () => {{ {s} }})", .{steps});
        defer testing.allocator.free(source);
        try context.runScript(source);
        // Not until the loop is idle: it is not while an answer is held back.
        const waiting: give_up.Deadline = .default();
        while (waiting.on("the steps to end")) {
            const answer = try context.evaluateScriptToString("answer", testing.allocator);
            defer testing.allocator.free(answer);
            if (std.mem.eql(u8, answer, "pending")) {
                _ = try self.browser.runEventLoopBlocking(10);
                continue;
            }
            try testing.expectEqualStrings(want, answer);
            break;
        } else return error.NeverEnded;
        try testing.expectEqual(asked, self.server.count(path));
    }
};

fn preflights() !void {
    var site: Site = undefined;
    try site.open();
    defer site.close();
    try site.expect("return ask('api')", "data", "/api", 2);
    try site.expect("return ask('api')", "data", "/api", 3);
    try site.expect("await ask('other'); return ask('other')", "data", "/other", 3);
    // The origin that gave the permission takes it back, and no other's goes with it.
    try site.expect("await clear('api'); return ask('api')", "data", "/api", 5);
    try site.expect("return ask('other')", "data", "/other", 4);
    // What the page's own origin was permitted, whoever permitted it.
    try site.expect("await clear('shop'); return ask('api')", "data", "/api", 7);
    try site.expect("return ask('other')", "data", "/other", 6);
    // An origin that has no part in it.
    try site.expect("await clear('third'); return ask('api')", "data", "/api", 8);
}

test "a response that clears the cache takes the permissions of preflights with it, of its origin alone (GitHub #1214)" {
    try helpers.onFreshThread(preflights);
}

fn arriving() !void {
    var site: Site = undefined;
    try site.open();
    defer site.close();
    // Its fetch gets it whole, and the next one asks again.
    try site.expect("globalThis.first = await fetch('/slow'); await clear('shop'); return first.status", "200", "/slow", 1);
    site.server.release();
    try site.expect("return (await first.text()).length", "64", "/slow", 1);
    try site.expect("return (await (await fetch('/slow')).text()).length", "64", "/slow", 2);
    // That one is stored, for nobody cleared as it came.
    try site.expect("return (await (await fetch('/slow')).text()).length", "64", "/slow", 2);
    // Nor does another origin's header take it, that comes while it arrives.
    site.server.rehold();
    try site.expect("await clear('shop'); globalThis.second = await fetch('/slow'); await clear('api'); return second.status", "200", "/slow", 3);
    site.server.release();
    try site.expect("return (await second.text()).length", "64", "/slow", 3);
    try site.expect("return (await (await fetch('/slow')).text()).length", "64", "/slow", 3);
    // The answer that has the header is stored after it, as its own Cache-Control says.
    try site.expect("await (await fetch('/kept')).text(); return (await fetch('/kept')).text()", "kept", "/kept", 1);
}

test "an answer that is on its way when its origin's cache is cleared is not stored (GitHub #1214)" {
    try helpers.onFreshThread(arriving);
}
