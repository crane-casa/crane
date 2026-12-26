//! What the MCP server keeps of the bodies that a page reads (GitHub #1473). A
//! browser that a person starts has the server with it whether a client ever comes
//! or not. With URL rules it is attached to the pages from the start on, for they
//! have to hold (GitHub #1509): until a client has said a word the page's requests
//! are listed for it, and none of their bytes are kept. With a client they are, and
//! take what they are long, and not the room that they grew in.

const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const devtools = @import("devtools");
const give_up = @import("give_up");
const mcp = devtools.mcp;

const LeakChecked = @import("root").poisoning.DebugAllocator(.{ .thread_safe = true });

/// An allocator that knows how much of its memory is held now, whatever the thread.
const Counted = struct {
    child: std.mem.Allocator,
    held: std.atomic.Value(usize) = .init(0),

    fn allocator(self: *Counted) std.mem.Allocator {
        return .{ .ptr = self, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    fn alloc(context: *anyopaque, len: usize, alignment: std.mem.Alignment, return_address: usize) ?[*]u8 {
        const self: *Counted = @ptrCast(@alignCast(context));
        const memory = self.child.rawAlloc(len, alignment, return_address) orelse return null;
        _ = self.held.fetchAdd(len, .monotonic);
        return memory;
    }

    fn resize(context: *anyopaque, memory: []u8, alignment: std.mem.Alignment, len: usize, return_address: usize) bool {
        const self: *Counted = @ptrCast(@alignCast(context));
        if (!self.child.rawResize(memory, alignment, len, return_address)) return false;
        _ = self.held.fetchAdd(len -% memory.len, .monotonic);
        return true;
    }

    fn remap(context: *anyopaque, memory: []u8, alignment: std.mem.Alignment, len: usize, return_address: usize) ?[*]u8 {
        const self: *Counted = @ptrCast(@alignCast(context));
        const moved = self.child.rawRemap(memory, alignment, len, return_address) orelse return null;
        _ = self.held.fetchAdd(len -% memory.len, .monotonic);
        return moved;
    }

    fn free(context: *anyopaque, memory: []u8, alignment: std.mem.Alignment, return_address: usize) void {
        const self: *Counted = @ptrCast(@alignCast(context));
        self.child.rawFree(memory, alignment, return_address);
        _ = self.held.fetchSub(memory.len, .monotonic);
    }
};

const bodies = 20;
const each = 1 << 20;

/// A page reads `bodies` bodies of `each` bytes, and says so.
const read_js = std.fmt.comptimePrint(
    \\(async () => {{
    \\  globalThis.bytes ??= new Uint8Array({d});
    \\  const url = URL.createObjectURL(new Blob([bytes]));
    \\  let read = 0;
    \\  for (let i = 0; i < {d}; i++) read += (await (await fetch(url)).arrayBuffer()).byteLength;
    \\  URL.revokeObjectURL(url);
    \\  globalThis.all = (globalThis.all ?? 0) + read;
    \\}})(); 0
, .{ each, bodies });

const Watched = struct {
    counted: Counted,
    host: *browser_mod.BrowserHost,
    server: *devtools.Server,
    mcp_server: *mcp.server.McpServer,
    tab: u64,
    arena: std.heap.ArenaAllocator,

    /// What `source` comes to in the page, as WebDriver BiDi has it.
    fn evaluate(self: *Watched, source: []const u8) ![]const u8 {
        const answer = try self.host.evaluate(self.arena.allocator(), self.tab, source, .{}, give_up.hostCall(give_up.default_ms));
        return answer.json;
    }

    /// The page reads its bodies, `times` in all until now.
    fn reads(self: *Watched, times: usize) !void {
        _ = try self.evaluate(read_js);
        const want = try std.fmt.allocPrint(self.arena.allocator(), "{{\"type\":\"number\",\"value\":{d}}}", .{times * bodies * each});
        const waiting: give_up.Deadline = .default();
        while (waiting.on("the page to read its bodies")) {
            if (std.mem.eql(u8, try self.evaluate("globalThis.all ?? 0"), want)) return;
            // What came of them reaches the server's side, as between two calls.
            self.mcp_server.watcher.acquire();
            defer self.mcp_server.watcher.release();
            _ = try self.mcp_server.session.client.pump(10 * std.time.ns_per_ms);
        }
        std.debug.print("{s} bytes are read\n", .{try self.evaluate("globalThis.all ?? 0")});
        return error.NeverRead;
    }

    /// A client's request, and the text of its answer.
    fn asks(self: *Watched, method: []const u8, params: []const u8) ![]const u8 {
        const a = self.arena.allocator();
        const message = try std.fmt.allocPrint(a, "{{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"{s}\",\"params\":{s}}}", .{ method, params });
        return (try self.mcp_server.handle(a, message)) orelse return error.NoAnswer;
    }

    /// What is held once the page's garbage has gone.
    fn heldNow(self: *Watched) !usize {
        self.mcp_server.watcher.acquire();
        defer self.mcp_server.watcher.release();
        const session = self.mcp_server.session;
        var answer = try session.client.call("HeapProfiler.collectGarbage", "{}", session.pages.items[0].session_id, give_up.default_ms);
        answer.deinit();
        return self.counted.held.load(.monotonic);
    }

    /// How much is held over `before`, once that is no more than `most`.
    fn holdsNoMoreThan(self: *Watched, before: usize, most: usize) !usize {
        const waiting: give_up.Deadline = .default();
        while (true) {
            const now = try self.heldNow() -| before;
            if (now <= most) return now;
            if (!waiting.on("the bodies to go")) {
                std.debug.print("{d} bytes are held, {d} at most were to be\n", .{ now, most });
                return error.HoldsTooMuch;
            }
            self.mcp_server.watcher.acquire();
            defer self.mcp_server.watcher.release();
            _ = try self.mcp_server.session.client.pump(10 * std.time.ns_per_ms);
        }
    }
};

fn expectSays(answer: []const u8, words: []const u8, wanted: bool) !void {
    if ((std.mem.indexOf(u8, answer, words) != null) == wanted) return;
    std.debug.print("{s}\n", .{answer[0..@min(answer.len, 600)]});
    return error.SaysOtherwise;
}

test "a page's bodies are kept once an MCP client has come, in no more than their bytes, and its requests from the start" {
    var checked: LeakChecked = .init;
    defer testing.expect(checked.deinit() == .ok) catch @panic("leak");
    var it: Watched = undefined;
    it.counted = .{ .child = checked.allocator() };
    const allocator = it.counted.allocator();
    it.arena = .init(testing.allocator);
    defer it.arena.deinit();
    it.host = try browser_mod.BrowserHost.start(allocator, .{});
    defer it.host.stop();
    it.server = try devtools.Server.start(allocator, .{ .default_host = it.host });
    defer it.server.stop();
    it.mcp_server = try mcp.server.McpServer.createWith(allocator, it.server, .{ .blocked_url_patterns = &.{"*://nowhere.test:*/*"} });
    defer it.mcp_server.destroy();
    const tabs = try it.host.listTabs(it.arena.allocator());
    it.tab = tabs[0].id;
    it.arena.allocator().free(try it.host.navigate(it.arena.allocator(), it.tab, "data:text/html,<title>reads</title>", .{ .wait = .complete, .timeout_ms = give_up.hostCall(give_up.default_ms) }));

    // Nobody has come: nothing of 20 MiB is held.
    const start = try it.heldNow();
    try it.reads(1);
    _ = try it.holdsNoMoreThan(start, bodies * each / 10);

    // One comes, and hears of what the page asked for before; of its bytes, that
    // they are not there.
    _ = try it.asks("initialize", "{\"protocolVersion\":\"2025-11-25\",\"capabilities\":{},\"clientInfo\":{\"name\":\"test\",\"version\":\"1\"}}");
    const listed = try it.asks("tools/call", "{\"name\":\"list_network_requests\",\"arguments\":{\"pageId\":1,\"pageSize\":100}}");
    try testing.expectEqual(@as(usize, bodies), std.mem.count(u8, listed, " GET blob:"));
    const old = try it.asks("tools/call", "{\"name\":\"get_network_request\",\"arguments\":{\"pageId\":1,\"reqid\":2}}");
    try expectSays(old, "<not available anymore>", true);

    // From now on they are kept, and are as large as they are.
    const before = try it.heldNow();
    try it.reads(2);
    const held = try it.holdsNoMoreThan(before, bodies * each * 11 / 10);
    // (Of what was held before a little may have gone since.)
    if (held < bodies * each * 19 / 20) {
        std.debug.print("{d} bytes are held of {d}\n", .{ held, bodies * each });
        return error.NotKept;
    }
    const last = try std.fmt.allocPrint(it.arena.allocator(), "{{\"name\":\"get_network_request\",\"arguments\":{{\"pageId\":1,\"reqid\":{d}}}}}", .{2 * bodies});
    try expectSays(try it.asks("tools/call", last), "not available", false);
}
