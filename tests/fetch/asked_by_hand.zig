//! A page's request whose network is the test: each `.network` step of its fetch job is answered by hand, and each challenge by its user.

const std = @import("std");
const testing = std.testing;
const fetch = @import("fetch");
const network = fetch.network;
const FetchJob = fetch.algorithms.FetchJob;
const InternalRequest = fetch.internal.InternalRequest;
const NetworkContext = network.NetworkContext;
const NetworkResponse = network.NetworkResponse;

const allocator = testing.allocator;

const page_url = "http://shop.test/private/page";
pub const proxys_challenge: Answer = .{ .status = 407, .field = .{ "Proxy-Authenticate", "Basic realm=\"p\"" } };
pub const servers_challenge: Answer = .{ .status = 401, .field = .{ "WWW-Authenticate", "Basic realm=\"r\"" } };

pub const Answer = struct {
    status: u16,
    field: ?[2][]const u8 = null,

    fn response(self: Answer) !NetworkResponse {
        const headers = try allocator.alloc(NetworkResponse.Header, @intFromBool(self.field != null));
        if (self.field) |field| headers[0] = .{ .name = try allocator.dupe(u8, field[0]), .value = try allocator.dupe(u8, field[1]) };
        return .{
            .allocator = allocator,
            .status = self.status,
            .http_version = .http_1_1,
            .headers = headers,
            .body = null,
            .final_url = null,
            .total_time_ms = 0,
            .time_to_first_byte_ms = 0,
            .redirect_count = 0,
            .remote_ip = null,
            .remote_port = null,
        };
    }
};

/// One request of a page, whose user can be asked for a password.
pub const Asked = struct {
    request: *InternalRequest,
    job: *FetchJob,
    window: u8 = 0,

    pub fn begin(self: *Asked, context: *NetworkContext) !void {
        self.request = try .init(allocator, page_url);
        errdefer self.request.deinit();
        try self.request.setOrigin("http://shop.test");
        self.request.network = context;
        self.request.network_partition_key = try allocator.dupe(u8, "http://shop.test");
        self.request.mode = .navigate;
        self.request.destination = .document;
        self.request.credentials_mode = .include;
        self.request.cache_mode = .no_store;
        self.request.traversable_for_user_prompts = .{ .traversable = .{ .tab = 1, .window = &self.window } };
        self.job = try .create(allocator, self.request, false, .{});
        errdefer self.job.destroy();
        try testing.expect(try self.job.start() == .network);
    }

    pub fn end(self: *Asked) void {
        self.job.destroy();
        self.request.deinit();
    }

    pub fn answer(self: *Asked, with: Answer, next: @typeInfo(FetchJob.Step).@"union".tag_type.?) !void {
        try testing.expectEqual(next, std.meta.activeTag(try self.job.resumeNetwork(try with.response())));
    }

    /// The connection to its proxy fails, and it goes on to the next one.
    pub fn loseProxy(self: *Asked) !void {
        try testing.expect(try self.job.resumeNetwork(network.NetworkError.ConnectionRefused) == .network);
    }

    pub fn give(self: *Asked, username: []const u8, password: []const u8) !void {
        try testing.expect(try self.job.resumeAuth(.{ .provide = .{ .username = username, .password = password } }) == .network);
    }

    /// What the waiting request has as its field `name`; null: it has none.
    pub fn sends(self: *Asked, name: []const u8, expected: ?[]const u8) !void {
        const found: ?[]const u8 = for (self.job.pendingNetworkRequest().?.headers) |header| {
            if (std.ascii.eqlIgnoreCase(header.name, name)) break header.value;
        } else null;
        if (expected) |value| try testing.expectEqualStrings(value, found orelse return error.NotSent) else try testing.expectEqual(null, found);
    }
};
