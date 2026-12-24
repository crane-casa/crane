//! Where a test of navigations that meet runs its cases (GitHub #942, #954,
//! #955): a tab on a site of its own, or a frame of that tab.

const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const browser_mod = @import("browser");
const http = @import("module1_http_server.zig");

const Browser = browser_mod.Browser;

/// The site, reached through the server as the Browser's proxy.
pub const origin = "http://places.test";

/// A Browser on a site of its own, and where a case runs: the tab, or a frame of
/// it.
pub const Place = struct {
    server: *http.Server,
    browser: *Browser,
    /// The window that a case's scripts name `w`, as an expression in the tab.
    window: []const u8,

    /// `routes` are the site's; with `frame`, one of them is /framed.html, a page
    /// with one iframe.
    pub fn start(routes: []const http.Route, frame: bool) !Place {
        return startWith(routes, frame, .{});
    }

    /// `start`, in a Browser that is `config`'s but for its proxy.
    pub fn startWith(routes: []const http.Route, frame: bool, config: browser_mod.BrowserConfig) !Place {
        const server = try http.Server.start(testing.allocator, routes);
        errdefer server.stop();
        var proxy_buf: [64]u8 = undefined;
        var own = config;
        own.snapshot_path = "";
        own.proxy = .{ .manual = .{ .http = try server.proxyUrl(&proxy_buf), .no_proxy = "" } };
        const browser = try Browser.init(testing.allocator, own);
        errdefer browser.deinit();
        const self: Place = .{ .server = server, .browser = browser, .window = if (frame) "frames[0]" else "window" };
        if (frame) {
            try browser.navigate(origin ++ "/framed.html", .window);
            try self.until("document.readyState === 'complete'");
        }
        return self;
    }

    pub fn inFrame(self: Place) bool {
        return !std.mem.eql(u8, self.window, "window");
    }

    pub fn stop(self: Place) void {
        self.browser.deinit();
        self.server.stop();
    }

    /// `script`'s value, a string, with `w` the case's window. Caller frees.
    pub fn ask(self: Place, script: []const u8) ![]u8 {
        const page = self.browser.current_context orelse return error.NoPage;
        const whole = try std.fmt.allocPrint(testing.allocator, "(w => {s})({s})", .{ script, self.window });
        defer testing.allocator.free(whole);
        return page.evaluateScriptToString(whole, testing.allocator);
    }

    pub fn run(self: Place, script: []const u8) !void {
        const answer = try self.ask(script);
        testing.allocator.free(answer);
    }

    pub fn holds(self: Place, condition: []const u8) !bool {
        const answer = self.ask(condition) catch return false;
        defer testing.allocator.free(answer);
        return std.mem.eql(u8, answer, "true");
    }

    /// Turn the loop until `condition` holds, or fail.
    pub fn until(self: Place, condition: []const u8) !void {
        const waiting = give_up.Deadline.default();
        while (waiting.on(condition)) {
            if (try self.holds(condition)) return;
            _ = try self.browser.runEventLoopBlocking(10);
        }
        return error.NeverHappened;
    }

    /// Until `path` was asked for the `n`th time, or fail.
    pub fn untilAsked(self: Place, path: []const u8, n: u32) !void {
        const waiting = give_up.Deadline.default();
        while (waiting.on(path)) {
            if (self.server.count(path) >= n) return;
            _ = try self.browser.runEventLoopBlocking(10);
        }
        std.debug.print("{s} is asked for {d} times, not {d}\n", .{ path, self.server.count(path), n });
        return error.NeverAsked;
    }

    pub fn turns(self: Place, n: usize) !void {
        for (0..n) |_| _ = try self.browser.runEventLoopBlocking(10);
    }

    /// Load `path` in the case's window, whether it is there already or not.
    pub fn show(self: Place, path: []const u8) !void {
        if (!self.inFrame()) {
            const url = try std.fmt.allocPrint(testing.allocator, origin ++ "{s}", .{path});
            defer testing.allocator.free(url);
            try self.browser.navigate(url, .window);
        } else {
            const script = try std.fmt.allocPrint(testing.allocator, "(f => {{ if (w.location.href !== 'about:blank') w.before = true; f.removeAttribute('srcdoc'); f.src = '{s}' }})(document.querySelector('iframe'))", .{path});
            defer testing.allocator.free(script);
            try self.run(script);
        }
        const shown = try std.fmt.allocPrint(testing.allocator, "!w.before && w.location.pathname === '{s}' && w.document.readyState === 'complete'", .{path});
        defer testing.allocator.free(shown);
        try self.until(shown);
        // Out of the load event's task.
        try self.turns(1);
    }

    pub fn expect(self: Place, script: []const u8, expected: []const u8) !void {
        const answer = try self.ask(script);
        defer testing.allocator.free(answer);
        try testing.expectEqualStrings(expected, answer);
    }

    /// /held.html is asked for by a script, and waits for its answer.
    pub fn askForHeld(self: Place) !void {
        const before = self.server.count("/held.html");
        try self.run("w.eval(\"location.href = '/held.html', ''\")");
        const waiting = give_up.Deadline.default();
        while (waiting.on("/held.html to be asked for")) {
            if (self.server.count("/held.html") > before) return;
            _ = try self.browser.runEventLoopBlocking(10);
        }
        return error.NeverAsked;
    }
};
