//! A page of a server that takes every request and answers none (unanswered_listener.zig): what a page asks for is on its way until the test ends it.

const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const runtime = @import("runtime");
const give_up = @import("give_up");
const helpers = @import("edges_node_holders_helpers.zig");
const Unanswered = @import("unanswered_listener.zig").Unanswered;

pub const Site = struct {
    server: Unanswered = undefined,
    page: helpers.Page = undefined,
    answers: bool = true,

    /// A new tab shows `html`, whose addresses are the server's.
    pub fn start(self: *Site, html: []const u8) !void {
        try self.server.open();
        errdefer self.server.close();
        self.page = try .open();
        errdefer self.page.close();
        var address: [64]u8 = undefined;
        try self.page.browser.current_context.?.loadHTML(html, .{ .base_url = try std.fmt.bufPrint(&address, "{s}/page", .{try self.server.origin()}) });
    }

    /// The tab first, whose fetches end with it.
    pub fn stop(self: *Site) void {
        self.page.close();
        if (self.answers) self.server.close();
    }

    /// The server is gone: all that it has not answered fails.
    pub fn fail(self: *Site) void {
        self.answers = false;
        self.server.close();
    }

    pub fn document(self: *Site) *runtime.Instance {
        return self.page.browser.current_context.?.document_instance.?;
    }

    /// The document's part of a frame that finds its styles.
    pub fn frame(self: *Site) void {
        dom.update_the_rendering.styleAndLayout(self.document(), .{ .timestamp_ns = 0 });
    }

    /// How many requests are on their way.
    pub fn asked(self: *Site) usize {
        return self.page.browser.agent_host.fetches.inFlight();
    }

    pub fn expect(self: *Site, expected: []const u8, source: []const u8) !void {
        const got = try self.page.evaluate(source);
        defer testing.allocator.free(got);
        errdefer std.debug.print("{s}\n", .{source});
        try testing.expectEqualStrings(expected, got);
    }

    pub fn until(self: *Site, source: []const u8) !void {
        const waiting: give_up.Deadline = .default();
        while (waiting.on(source)) {
            _ = try self.page.browser.runEventLoopBlocking(5);
            const got = try self.page.evaluate(source);
            defer testing.allocator.free(got);
            if (std.mem.eql(u8, got, "true")) return;
        }
        return error.NeverSo;
    }

    /// Every task that is queued now has run, and those that they queued: a timer that is set now comes behind them.
    pub fn tasksRun(self: *Site) !void {
        try self.page.run("globalThis.timers = 0; setTimeout(() => setTimeout(() => timers++))");
        try self.until("timers == 1");
    }
};
