//! A process for a page (platform protocol 6.13, GitHub #691): started, spoken to, and ended
//! in every way that a process ends, by the platform's operations alone.

const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const fixture = @import("page_process_fixture").program;

fn start(what: []const u8) !platform.PageProcess {
    return platform.startPageProcess(&.{ .program = .from(fixture), .arguments = .from(&.{platform.Str.from(what)}) });
}

/// Until the other end closes.
fn readAll(channel: platform.PageChannel, buffer: []u8) ![]u8 {
    var have: usize = 0;
    while (have < buffer.len) {
        const got = try platform.pageChannelRead(channel, buffer[have..]);
        if (got == 0) break;
        have += got;
    }
    return buffer[0..have];
}

test "what is said to a page's process comes back, a megabyte of it, and its exit status is known" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    const process = try start("echo");
    defer platform.pageChannelClose(process.channel);
    const said = try testing.allocator.alloc(u8, 1 << 20);
    defer testing.allocator.free(said);
    for (said, 0..) |*byte, i| byte.* = @truncate(i *% 31);
    const Sayer = struct {
        fn say(channel: platform.PageChannel, bytes: []const u8, taken: *usize) void {
            taken.* = platform.pageChannelWrite(channel, .from(bytes[0..16]), .from(bytes[16..]), true) catch 0;
        }
    };
    var taken: usize = 0;
    const sayer: std.Thread = try .spawn(.{}, Sayer.say, .{ process.channel, said, &taken });
    const heard = try testing.allocator.alloc(u8, said.len);
    defer testing.allocator.free(heard);
    try testing.expectEqualSlices(u8, said, try readAll(process.channel, heard));
    sayer.join();
    try testing.expectEqual(said.len, taken);
    // It ends when this end does.
    platform.pageChannelShutdown(process.channel);
    try testing.expectEqual(platform.PageProcessEnd{ .how = .exited, .code = 7 }, platform.waitPageProcess(process.id));
}

test "a page's process that is killed, that aborts or that exits: the channel says it, and then the system says how" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    var buffer: [16]u8 = undefined;
    {
        const process = try start("sleep");
        defer platform.pageChannelClose(process.channel);
        try testing.expectEqual(2, try platform.pageChannelRead(process.channel, buffer[0..2]));
        platform.killPageProcess(process.id);
        try testing.expectEqual(0, try platform.pageChannelRead(process.channel, &buffer));
        try testing.expectEqual(platform.PageProcessEnd{ .how = .signaled, .code = @intCast(@backingInt(std.c.SIG.KILL)) }, platform.waitPageProcess(process.id));
        // Nobody hears it any more, and nobody is ended by a signal for saying it.
        const said = platform.pageChannelWrite(process.channel, .from("to whom?"), .empty, true);
        try testing.expect(if (said) |_| false else |_| true);
    }
    {
        const process = try start("abort");
        defer platform.pageChannelClose(process.channel);
        try testing.expectEqual(0, try platform.pageChannelRead(process.channel, &buffer));
        try testing.expectEqual(platform.PageProcessEnd{ .how = .signaled, .code = @intCast(@backingInt(std.c.SIG.ABRT)) }, platform.waitPageProcess(process.id));
    }
    {
        const process = try start("");
        defer platform.pageChannelClose(process.channel);
        try testing.expectEqual(0, try platform.pageChannelRead(process.channel, &buffer));
        try testing.expectEqual(platform.PageProcessEnd{ .how = .exited, .code = 3 }, platform.waitPageProcess(process.id));
    }
}

test "a page's process has its three and its channel open, and nothing else of the browser's" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    // Another page's channel, which this one must not hold open.
    const other = try start("sleep");
    defer platform.pageChannelClose(other.channel);
    defer _ = platform.waitPageProcess(other.id);
    defer platform.killPageProcess(other.id);
    const process = try start("open");
    defer platform.pageChannelClose(process.channel);
    var buffer: [64]u8 = undefined;
    const none: [60]u8 = @splat('0');
    try testing.expectEqualStrings("1111" ++ none, try readAll(process.channel, &buffer));
    _ = platform.waitPageProcess(process.id);
}

test "a program that is not there is an error, and starts nothing" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    try testing.expectError(error.NotFound, platform.startPageProcess(&.{ .program = .from("/nowhere/at/all") }));
}

test "a write that does not wait takes what there is room for" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    const ends = try platform.newPageChannelPair();
    defer for (ends) |end| platform.pageChannelClose(end);
    const much = try testing.allocator.alloc(u8, 8 << 20);
    defer testing.allocator.free(much);
    @memset(much, 'x');
    var taken: usize = 0;
    while (true) {
        const now = try platform.pageChannelWrite(ends[0], .from(much[0..100]), .from(much[100..]), false);
        if (now == 0) break;
        taken += now;
        try testing.expect(taken < much.len);
    }
    try testing.expect(taken > 0);
    var heard: usize = 0;
    while (heard < taken) heard += try platform.pageChannelRead(ends[1], much);
    try testing.expectEqual(taken, heard);
    try testing.expect(try platform.pageChannelWrite(ends[0], .from("room again"), .empty, false) == 10);
}
