//! A page for the lazy-loading tests whose frames need an http(s) URL:
//! Crane defers only http(s) frames, as Chrome does ([rulings lazy635-3,
//! lazy635-4]), so a srcdoc frame no longer stays lazy. The page is
//! http://lazy.test/page.html, served with its frame through a loopback
//! server (module1_http_server.zig) that the Browser reaches as its proxy -
//! no real network. Like edges_node_holders_helpers.zig's Page, its script
//! can collect (TestUtils.gc(), `collectNow()`).
const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const http = @import("module1_http_server.zig");

pub const page_url = "http://lazy.test/page.html";

/// The frame a lazy iframe loads: src = '/frame.html'.
pub const frame_markup = "<!doctype html><p id=p>lazy</p>";

const routes = [_]http.Route{
    .{ .path = "/frame.html", .content_type = "text/html", .body = frame_markup },
};

pub const Page = struct {
    server: *http.Server,
    browser: *browser_mod.Browser,
    proxy_buf: [64]u8 = undefined,

    pub fn open() !*Page {
        const self = try testing.allocator.create(Page);
        errdefer testing.allocator.destroy(self);
        self.server = try http.Server.start(testing.allocator, &routes);
        errdefer self.server.stop();
        const proxy = try self.server.proxyUrl(&self.proxy_buf);
        self.browser = try browser_mod.Browser.init(testing.allocator, .{
            .snapshot_path = "",
            .enable_test_utils = true,
            .proxy = .{ .manual = .{ .http = proxy, .no_proxy = "" } },
        });
        errdefer self.browser.deinit();
        try self.browser.navigateWithOptions(page_url, .window, .{ .skip_load = true });
        const context = self.browser.current_context orelse return error.NoPage;
        try context.loadHTML("<!doctype html><body></body>", .{ .base_url = page_url });
        try context.runScript(
            \\globalThis.collectNow = () => {
            \\  TestUtils.gc();
            \\  const churn = [];
            \\  for (let i = 0; i < 1000; i++) churn.push(document.createTextNode('churn'), document.createElement('i'), document.createElement('span'));
            \\  TestUtils.gc();
            \\  return churn.length;
            \\};
        );
        return self;
    }

    pub fn close(self: *Page) void {
        self.browser.deinit();
        self.server.stop();
        testing.allocator.destroy(self);
    }

    /// Run `source`; a thrown error fails the test.
    pub fn run(self: *Page, source: []const u8) !void {
        const context = self.browser.current_context orelse return error.NoPage;
        context.runScript(source) catch |err| {
            std.debug.print("script failed: {s}\n", .{source});
            return err;
        };
    }

    /// The completion of `source` as a string, OWNED by std.testing.allocator.
    pub fn evaluate(self: *Page, source: []const u8) ![]u8 {
        const context = self.browser.current_context orelse return error.NoPage;
        return context.evaluateScriptToString(source, testing.allocator);
    }

    /// Leave the job that made a WeakRef, so its target can be collected.
    pub fn turn(self: *Page) !void {
        _ = try self.browser.runEventLoopBlocking(20);
    }

    /// How many times the frame was requested.
    pub fn frameRequests(self: *Page) u32 {
        return self.server.count("/frame.html");
    }
};
