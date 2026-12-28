//! While a client has the Runtime domain enabled, V8 asks for the line of each Error that a page makes, and of every function on the stack.
//! A function that was compiled without a table of its positions is parsed a second time then, whole, to get one: 7.5 of 100 of all that the
//! page's thread did until `load` on 43 recorded pages. An agent whose errors are asked for keeps the positions from the first compile.
//!
//! What can be seen of it here: the first Error made in a long function makes the heap no larger by that function's table.

const std = @import("std");
const testing = std.testing;
const engine = @import("engine");

const rounds_lib = @import("handle_rounds.zig");

const supported = engine.capabilities.inspector_protocol != .unsupported;

/// A session of the inspector over one realm, which hears nothing.
const Session = struct {
    page: rounds_lib.Page = undefined,
    inspector: *engine.InspectorSession = undefined,
    answered: usize = 0,

    fn start(self: *Session) !void {
        try self.page.start("https://sites2-positions.test");
        errdefer self.page.end();
        self.inspector = try engine.inspectorConnect(self.page.agent, 1, .{ .context = self, .send = receive });
        errdefer engine.inspectorDisconnect(self.inspector);
        _ = try engine.inspectorContextCreated(&.{ .realm = self.page.realm, .group = 1, .origin = "https://sites2-positions.test", .aux_data = "{\"isDefault\":true}", .is_default = true });
    }

    fn end(self: *Session) void {
        engine.inspectorDisconnect(self.inspector);
        self.page.end();
    }

    fn receive(context: ?*anyopaque, message: []const u8) void {
        const self: *Session = @ptrCast(@alignCast(context.?));
        if (std.mem.startsWith(u8, message, "{\"id\":")) self.answered += 1;
    }

    fn ask(self: *Session, method: []const u8, params: []const u8) !void {
        const command = try std.fmt.allocPrint(testing.allocator, "{{\"id\":7,\"method\":\"{s}\",\"params\":{s}}}", .{ method, params });
        defer testing.allocator.free(command);
        const before = self.answered;
        engine.inspectorDispatch(self.inspector, command);
        try testing.expectEqual(before + 1, self.answered);
    }

    fn run(self: *Session, expression: []const u8) !void {
        const params = try std.fmt.allocPrint(testing.allocator, "{{\"expression\":{f}}}", .{std.json.fmt(expression, .{})});
        defer testing.allocator.free(params);
        try self.ask("Runtime.evaluate", params);
    }

    /// How much larger the heap is once `expression` has run.
    fn grownBy(self: *Session, expression: []const u8) !isize {
        const before = engine.heapStatistics(self.page.agent).used;
        try self.run(expression);
        return @as(isize, @intCast(engine.heapStatistics(self.page.agent).used)) - @as(isize, @intCast(before));
    }

    /// A function of 20,000 calls, compiled and run once: the table of its positions is tens of kilobytes.
    fn declare(self: *Session, name: []const u8) !void {
        const text = try std.fmt.allocPrint(testing.allocator, "globalThis.{s} = new Function('fails', 'let a = 0; const one = (x) => x + 1;' + 'a = one(a);\\n'.repeat(20000) + 'if (fails) new Error(a); return a'); {s}(false)", .{ name, name });
        defer testing.allocator.free(text);
        try self.run(text);
    }
};

test "an Error made while a client has Runtime enabled has no function's positions collected anew" {
    if (!supported) return error.SkipZigTest;
    var session: Session = .{};
    try session.start();
    defer session.end();
    const each = 3;
    for (0..each) |i| try session.declare(&.{ 'e', '0' + @as(u8, @intCast(i)) });
    try session.ask("Runtime.enable", "{}");
    for (0..each) |i| try session.declare(&.{ 'l', '0' + @as(u8, @intCast(i)) });
    // What an Error and the evaluation of so short a script take themselves, of a function that is no longer than it.
    try session.run("globalThis.short = (fails) => { if (fails) new Error(1); }; short(false); short(true)");
    // Functions that were compiled before and since. The heap grows by half a megabyte at once now and then, for what comes next (seen once in 15 runs): of three
    // functions alike the least counts, and one that collects its positions anew grows by them each time.
    for ("el") |kind| {
        var least: isize = std.math.maxInt(isize);
        for (0..each) |i| least = @min(least, try session.grownBy(&.{ kind, '0' + @as(u8, @intCast(i)), '(', 't', 'r', 'u', 'e', ')' }));
        errdefer std.debug.print("{c}: the heap has grown by {d} bytes\n", .{ kind, least });
        try testing.expect(least < 10_000);
    }
}
