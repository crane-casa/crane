//! Lane bst598 (GitHub #1594): new_page of the MCP server with an isolated context, one of whose commands fails.
//!
//! new_page made a browser context, wrote its name and its id into the session's list, and then said where the context's downloads are saved. Where that command
//! failed, or got no answer, the name and the id were freed and the list kept them: the next call read freed memory, and the end of the session freed both again.
//!
//! - Guarded: each of the three commands that make such a page (Target.createBrowserContext, Browser._craneSaveDownloads, Target.createTarget) in three ways: it
//!   cannot be sent for want of memory; the connection has ended; it ends before the answer. The session frees each block once (the test's allocator checks), and
//!   where the connection goes on, no context is left behind and the next new_page with the same name works.
const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const devtools = @import("devtools");
const Harness = @import("mcp1_harness.zig").Harness;

const Way = enum { no_memory, not_sent, not_answered };

/// The session's allocator, which is where something happens to the command with the number `at`: `Client.send` takes the number, then makes its text, and frees
/// that once it is sent.
const Hook = struct {
    under: std.mem.Allocator,
    client: *devtools.mcp.client.Client,
    at: i64,
    way: Way,
    done: bool = false,

    fn allocator(self: *Hook) std.mem.Allocator {
        return .{ .ptr = self, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    /// Whether it is the turn of `way`, once.
    fn comes(self: *Hook, way: Way) bool {
        if (self.done or self.way != way or self.client.next_id != self.at + 1) return false;
        self.done = true;
        return true;
    }

    fn alloc(context: *anyopaque, len: usize, alignment: std.mem.Alignment, ra: usize) ?[*]u8 {
        const self: *Hook = @ptrCast(@alignCast(context));
        if (self.comes(.no_memory)) return null;
        if (self.comes(.not_sent)) self.client.link.closed = true;
        return self.under.rawAlloc(len, alignment, ra);
    }

    fn resize(context: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ra: usize) bool {
        const self: *Hook = @ptrCast(@alignCast(context));
        return self.under.rawResize(memory, alignment, new_len, ra);
    }

    fn remap(context: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ra: usize) ?[*]u8 {
        const self: *Hook = @ptrCast(@alignCast(context));
        return self.under.rawRemap(memory, alignment, new_len, ra);
    }

    fn free(context: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ra: usize) void {
        const self: *Hook = @ptrCast(@alignCast(context));
        if (self.comes(.not_answered)) self.client.link.closed = true;
        self.under.rawFree(memory, alignment, ra);
    }
};

const new_page = "{\"url\":\"about:blank\",\"isolatedContext\":\"own\"}";

/// How many browser contexts there are beside the default one. (The server's own thread takes what nobody waits for: it is kept from the answer.)
fn contexts(h: *Harness) !usize {
    defer h.letGo();
    var answer = try h.hold().client.call("Target.getBrowserContexts", "{}", "", give_up.default_ms);
    defer answer.deinit();
    return (answer.result() orelse return error.NoContexts).object.get("browserContextIds").?.array.items.len;
}

test "bst598 isolated context: whichever command of new_page fails, its context is freed once and closed, and its name can be used again" {
    for (0..3) |command| for (std.enums.values(Way)) |way| {
        errdefer std.debug.print("command {d} of new_page: {t}\n", .{ command, way });
        // (It frees what the session has, as this ends.)
        var hook: Hook = undefined;
        var h: Harness = .{};
        try h.start();
        defer h.stop();
        {
            const session = h.hold();
            defer h.letGo();
            // The first page is set up now, and the server's own thread has nothing to send any more. Nor has the tool, before it makes the context.
            try session.catchUp();
            hook = .{ .under = session.allocator, .client = &session.client, .at = session.client.next_id + @as(i64, @intCast(command)), .way = way };
            session.allocator = hook.allocator();
            session.client.allocator = hook.allocator();
        }
        if (h.tool("new_page", new_page)) |answer| try testing.expect(answer.is_error) else |_| {}
        try testing.expect(hook.done);
        if (way != .no_memory) continue;
        try testing.expectEqual(@as(usize, 0), try contexts(&h));
        const again = try h.tool("new_page", new_page);
        errdefer std.debug.print("{s}\n", .{again.text});
        try testing.expect(!again.is_error);
        try testing.expectEqual(@as(usize, 1), try contexts(&h));
    };
}
