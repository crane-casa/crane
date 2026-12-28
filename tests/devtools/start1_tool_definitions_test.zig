//! A server of the Model Context Protocol that waits for its first client: what
//! it says of its tools is made when a client asks for it (GitHub #1868).

const std = @import("std");
const testing = std.testing;
const mcp = @import("devtools").mcp;
const Harness = @import("mcp1_harness.zig").Harness;

/// Counts the bytes that are asked of `child`, by whichever thread.
const Counted = struct {
    child: std.mem.Allocator,
    bytes: std.atomic.Value(usize) = .init(0),

    fn allocator(self: *Counted) std.mem.Allocator {
        return .{ .ptr = self, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    fn alloc(context: *anyopaque, len: usize, alignment: std.mem.Alignment, from: usize) ?[*]u8 {
        const self: *Counted = @ptrCast(@alignCast(context));
        _ = self.bytes.fetchAdd(len, .monotonic);
        return self.child.rawAlloc(len, alignment, from);
    }

    fn resize(context: *anyopaque, memory: []u8, alignment: std.mem.Alignment, len: usize, from: usize) bool {
        const self: *Counted = @ptrCast(@alignCast(context));
        _ = self.bytes.fetchAdd(len -| memory.len, .monotonic);
        return self.child.rawResize(memory, alignment, len, from);
    }

    fn remap(context: *anyopaque, memory: []u8, alignment: std.mem.Alignment, len: usize, from: usize) ?[*]u8 {
        const self: *Counted = @ptrCast(@alignCast(context));
        _ = self.bytes.fetchAdd(len -| memory.len, .monotonic);
        return self.child.rawRemap(memory, alignment, len, from);
    }

    fn free(context: *anyopaque, memory: []u8, alignment: std.mem.Alignment, from: usize) void {
        const self: *Counted = @ptrCast(@alignCast(context));
        self.child.rawFree(memory, alignment, from);
    }
};

test "a server that no client has asked for its tools has not read their definitions" {
    var h: Harness = .{};
    try h.start();
    defer h.stop();

    var counted: Counted = .{ .child = h.gpa.allocator() };
    const server = try mcp.server.McpServer.createWith(counted.allocator(), h.server, .{});
    defer server.destroy();
    // The definitions are ninety kilobytes of JSON, and several times that once
    // they are parsed.
    const asked = counted.bytes.load(.monotonic);
    testing.expect(asked < 48 * 1024) catch |err| {
        std.debug.print("{d} bytes\n", .{asked});
        return err;
    };

    // The first client's list is whole, and its calls are checked by it.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const listed = (try server.handle(arena.allocator(), "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/list\",\"params\":{}}")).?;
    try testing.expect(std.mem.indexOf(u8, listed, "\"name\":\"evaluate_script\"") != null);
    const refused = (try server.handle(arena.allocator(), "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/call\",\"params\":{\"name\":\"select_page\",\"arguments\":{\"pageId\":\"one\"}}}")).?;
    try testing.expect(std.mem.indexOf(u8, refused, "Invalid arguments for tool select_page") != null);
}
