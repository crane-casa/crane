//! What the tests of refused uploads share (GitHub #1590): a Browser's
//! network and two of its pages, the server that refuses uploads
//! (refused_upload_server.zig), and curl's memory, which the tests watch
//! (curl_memory.zig).

const std = @import("std");
const testing = std.testing;
const clock = @import("clock");
const give_up = @import("give_up");
const network = @import("fetch").network;
const NetworkRequest = network.NetworkRequest;
const NetworkResponse = network.NetworkResponse;
const NetworkError = network.NetworkError;
const CurlMemory = @import("curl_memory.zig").CurlMemory;
pub const server_file = @import("refused_upload_server.zig");
pub const Server = server_file.Server;
pub const Page = network.NetworkScheduler;

/// Whether this build has what the tests need: HTTP/2, and the trust store
/// that takes the test server's root.
pub const runs = @import("platform_options").http2 and @import("kit_curl_share").trust.enabled;

/// What a page hears of its request.
pub const Outcome = struct {
    calls: usize = 0,
    status: u16 = 0,
    body_len: usize = 0,
    version: ?network.HttpVersion = null,
    err: ?NetworkError = null,

    pub fn record(context: ?*anyopaque, result: NetworkError!NetworkResponse) void {
        const self: *Outcome = @ptrCast(@alignCast(context.?));
        self.calls += 1;
        var response = result catch |err| {
            self.err = err;
            return;
        };
        defer response.deinit();
        self.status = response.status;
        self.body_len = if (response.body) |body| body.len else 0;
        self.version = response.http_version;
    }

    pub fn arrived(self: *const Outcome) bool {
        return self.calls != 0;
    }

    pub fn allArrived(outcomes: []const Outcome) bool {
        for (outcomes) |*outcome| if (!outcome.arrived()) return false;
        return true;
    }

    pub fn expectOk(self: *const Outcome) !void {
        if (self.err) |err| std.debug.print("a request failed: {s}\n", .{@errorName(err)});
        try testing.expectEqual(@as(usize, 1), self.calls);
        try testing.expectEqual(@as(u16, 200), self.status);
    }
};

pub const Setup = struct {
    memory: CurlMemory,
    server: *Server,
    context: network.NetworkContext,
    /// The page that uploads.
    page: Page,
    /// Another page of the Browser, with requests of its own on the same
    /// connection.
    other: Page,

    pub fn init(self: *Setup, options: server_file.Options) !void {
        try self.memory.start();
        errdefer _ = self.memory.end();
        try network.globalInit();
        errdefer network.globalCleanup();
        self.server = try Server.start(testing.allocator, options);
        errdefer self.server.deinit();
        self.context = network.NetworkContext.init(testing.allocator);
        errdefer self.context.deinit();
        try self.context.configure(.{ .ca_bundle_path = server_file.root_pem });
        self.page = Page.init(testing.allocator);
        self.other = Page.init(testing.allocator);
    }

    pub fn deinit(self: *Setup) void {
        _ = self.close();
    }

    /// The Browser's end, and that curl has given back all it had.
    pub fn finish(self: *Setup) !void {
        try testing.expectEqual(@as(usize, 0), self.close());
    }

    fn close(self: *Setup) usize {
        self.page.deinit();
        self.other.deinit();
        self.context.deinit();
        self.server.deinit();
        network.globalCleanup();
        return self.memory.end();
    }

    pub fn get(self: *Setup, page: *Page, path: []const u8, outcome: *Outcome) !*Page.Job {
        return self.send(page, "GET", path, null, outcome);
    }

    pub fn upload(self: *Setup, page: *Page, path: []const u8, body: []const u8, outcome: *Outcome) !*Page.Job {
        return self.send(page, "POST", path, body, outcome);
    }

    /// A request as Fetch makes one: HTTP/2 where the handshake chooses it.
    fn send(self: *Setup, page: *Page, method: []const u8, path: []const u8, body: ?[]const u8, outcome: *Outcome) !*Page.Job {
        var url_buf: [160]u8 = undefined;
        const request: NetworkRequest = .{
            .url = try self.server.url(&url_buf, path),
            .method = method,
            .headers = if (body != null) &.{.{ .name = "content-type", .value = "text/plain" }} else &.{},
            .body = body,
            .http_version = .http_2,
            .network = &self.context,
            .cert_options = self.context.certOptions(),
            .priority = .{},
        };
        return page.start(testing.allocator, &request, Outcome.record, outcome);
    }

    /// Both pages take what arrives until `reached`.
    pub fn until(self: *Setup, what: []const u8, context: anytype, comptime reached: fn (@TypeOf(context)) bool) !void {
        const deadline = give_up.Deadline.default();
        while (!reached(context)) {
            try deadline.check(what);
            _ = self.page.pump();
            _ = self.other.pump();
            clock.sleep(std.time.ns_per_ms);
        }
    }

    /// The network thread sleeps: in one of a few looks it takes at most
    /// `most` turns, one for each wait. A look is at least 300 ms, and a
    /// thread that does not sleep turns in any slice of it that it is given.
    /// What was still on its way as a look began may wake it, so there is a
    /// second look and a third.
    pub fn expectAsleep(self: *Setup, most: u64, when: []const u8) !void {
        const thread = self.context.networkThread().?;
        var turns: [3]u64 = undefined;
        for (&turns) |*taken| {
            const before = thread.turns.load(.acquire);
            clock.sleep(300 * std.time.ns_per_ms);
            taken.* = thread.turns.load(.acquire) - before;
            if (taken.* <= most) return;
        }
        std.debug.print("the network thread turned {any} times in three looks {s}\n", .{ turns, when });
        return error.TheNetworkThreadDoesNotSleep;
    }

    /// Whatever could go out has. Three times in a row the network thread is
    /// woken, takes that one turn and sleeps again: one with more to do goes
    /// on turning, and one that the system holds back takes no turn at all.
    pub fn untilAsleep(self: *Setup, when: []const u8) !void {
        const thread = self.context.networkThread().?;
        const deadline = give_up.Deadline.default();
        var asleep: usize = 0;
        while (asleep < 3) {
            try deadline.check(when);
            const before = thread.turns.load(.acquire);
            thread.poke();
            while (thread.turns.load(.acquire) == before) {
                try deadline.check(when);
                clock.sleep(std.time.ns_per_ms);
            }
            clock.sleep(20 * std.time.ns_per_ms);
            asleep = if (thread.turns.load(.acquire) == before + 1) asleep + 1 else 0;
        }
    }

    /// The upload of `path` was taken once, whole, over the version that its
    /// refusal asks for.
    pub fn expectTaken(self: *Setup, path: []const u8, body: []const u8) !void {
        const taken = self.server.takenUpload(path) orelse return error.UploadNotTaken;
        try testing.expectEqualStrings("POST", taken.method());
        try testing.expectEqual(body.len, taken.received);
        try testing.expectEqual(std.hash.Wyhash.hash(0, body), taken.digest());
        switch (self.server.options.reason) {
            .refused_stream => try testing.expect(taken.stream != 0),
            .http_1_1_required => try testing.expectEqual(@as(i32, 0), taken.stream),
        }
    }
};
