//! What the tests of requests that a client holds share (cmds1_request_headers_test.zig, cmds1_preflight_test.zig;
//! GitHub #1303, #1304, #1305): a tab over a site that has two origins, and the requests of it that wait for their client.

const std = @import("std");
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;
const platform = @import("platform");
const eql = std.ascii.eqlIgnoreCase;

/// Whether each page has a process of its own (`Client.fx.own_processes`; GitHub #691): a client is told the same in both forms.
pub const forms: []const bool = if (platform.capabilities.page_processes == .unsupported) &.{false} else &.{ false, true };

pub const Header = struct { name: []const u8, value: []const u8 };

/// A Fetch.enable pattern.
pub const Pattern = struct { urlPattern: []const u8, requestStage: ?[]const u8 = null };

/// A tab at `/p` of `pages`, whose client holds the requests that `holds` match and hears of all.
pub const Client = struct {
    pages: []const events.Page,
    holds: []const Pattern,
    fx: events.Fixture = .{},
    tab: Tab = undefined,
    /// The other origin of the site.
    other: []const u8 = "",
    /// The log's length as the last request began, or was held.
    from: usize = 0,

    pub fn start(self: *Client) !void {
        try self.fx.start(.{}, self.pages);
        errdefer self.fx.stop();
        self.tab = .first(&self.fx);
        self.other = try self.tab.format("http://localhost:{d}", .{self.fx.site.listener.port()});
        _ = try self.tab.ok("Network.enable", .{});
        try self.tab.go("/p");
        try self.hold();
    }

    pub fn stop(self: *Client) void {
        self.fx.stop();
    }

    pub fn arena(self: *Client) std.mem.Allocator {
        return self.fx.arena_state.allocator();
    }

    pub fn hold(self: *Client) !void {
        _ = try self.tab.ok("Fetch.enable", .{ .patterns = self.holds });
    }

    /// Ask for what `expression` comes to, and go on: `Tab.end` waits for it. Its requests are the next that are held.
    pub fn begin(self: *Client, expression: []const u8) !i64 {
        self.from = self.fx.rec.log.items.len;
        return self.tab.begin(expression);
    }

    /// The next request that is held.
    pub fn held(self: *Client) !Held {
        const at = try self.fx.rec.awaitEvent("Fetch.requestPaused", self.tab.session, self.from, &.{});
        self.from = at + 1;
        const paused = cdp.at(self.fx.rec.at(at), "params").?;
        return .{ .tab = self.tab, .id = cdp.stringAt(paused, "requestId").?, .headers = cdp.at(paused, "request.headers").?, .paused = paused };
    }

    /// What `expression`, a request's answer, comes to when nobody holds the request.
    pub fn plain(self: *Client, expression: []const u8) ![]const u8 {
        _ = try self.tab.ok("Fetch.disable", .{});
        const head = try self.tab.says(expression);
        try self.hold();
        return head;
    }
};

/// A request that waits for its client.
pub const Held = struct {
    tab: Tab,
    id: []const u8,
    headers: std.json.Value,
    /// The whole of what the client was told.
    paused: std.json.Value,

    /// The headers that the client was told, but `without`, and then `more`.
    pub fn told(self: Held, without: []const []const u8, more: []const Header) ![]const Header {
        const arena = self.tab.fx.arena_state.allocator();
        var list: std.ArrayList(Header) = .empty;
        var it = self.headers.object.iterator();
        next: while (it.next()) |header| {
            for (without) |name| if (eql(name, header.key_ptr.*)) continue :next;
            try list.append(arena, .{ .name = header.key_ptr.*, .value = header.value_ptr.string });
        }
        try list.appendSlice(arena, more);
        return list.items;
    }

    /// It goes on, with `headers` in place of its own where they are given.
    pub fn letGo(self: Held, headers: ?[]const Header) !void {
        _ = try self.tab.ok("Fetch.continueRequest", .{ .requestId = self.id, .headers = headers });
    }

    /// Its client answers it.
    pub fn answer(self: Held, status: u16, headers: []const Header, body: []const u8) !void {
        const arena = self.tab.fx.arena_state.allocator();
        const text = try arena.alloc(u8, std.base64.standard.Encoder.calcSize(body.len));
        _ = try self.tab.ok("Fetch.fulfillRequest", .{ .requestId = self.id, .responseCode = status, .responseHeaders = headers, .body = std.base64.standard.Encoder.encode(text, body) });
    }
};
