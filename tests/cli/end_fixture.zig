//! A program that ends in order when a signal asks (tools/orderly_end.zig),
//! and says on stdout how far it is: bst598_end_signals_test.zig runs it.
//!
//!     end_fixture in-order
//!     end_fixture never
//!     end_fixture at-the-limit     never, with a limit of a second
//!     end_fixture past-a-hangup    in order, started to ignore SIGHUP

const std = @import("std");
const posix = std.posix;
const orderly_end = @import("orderly_end");

fn say(comptime fmt: []const u8, args: anytype) void {
    var bytes: [64]u8 = undefined;
    const line = std.fmt.bufPrint(&bytes, fmt, args) catch return;
    _ = std.c.write(1, line.ptr, line.len);
}

fn heard(_: ?*anyopaque) void {
    say("heard\n", .{});
}

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const how = args[1];
    // Whatever the test's own parent has done with it.
    const hangup = if (std.mem.eql(u8, how, "past-a-hangup")) posix.SIG.IGN else posix.SIG.DFL;
    posix.sigaction(.HUP, &.{ .handler = .{ .handler = hangup }, .mask = posix.sigemptyset(), .flags = 0 }, null);
    var end: orderly_end.OrderlyEnd = .{};
    if (std.mem.eql(u8, how, "at-the-limit")) end.limit_ms = std.time.ms_per_s;
    try end.begin();
    end.onSignal(.{ .run = heard });
    say("ready\n", .{});
    end.wait();
    say("asked by SIG{t}\n", .{end.signal().?});
    if (std.mem.eql(u8, how, "never") or std.mem.eql(u8, how, "at-the-limit")) {
        var nothing: [0]posix.pollfd = .{};
        while (true) _ = std.c.poll(&nothing, 0, -1);
    }
    end.deinit();
    say("ended in order\n", .{});
}
