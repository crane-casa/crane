//! The program that tests/platform/page_process_test.zig starts as a page's
//! process (platform protocol 6.13): it takes the channel as a page's process does, and
//! does with it what its first argument says.

const std = @import("std");
const platform = @import("platform");
const c = std.c;

extern "c" fn pause() c_int;

fn say(channel: platform.PageChannel, bytes: []const u8) !void {
    if (try platform.pageChannelWrite(channel, .from(bytes), .empty, true) != bytes.len) return error.CutShort;
}

fn pauseForGood() void {
    while (true) _ = pause();
}

extern "c" fn pthread_kill(thread: c.pthread_t, signal: c_int) c_int;

/// Whether another thread of this process finds the calling one, as whoever sends it a signal has to: 0, or the
/// system's error. (Signal 0 is none.)
fn isFound() !c_int {
    const Asking = struct {
        thread: c.pthread_t,
        answer: c_int = undefined,

        fn run(self: *@This()) void {
            self.answer = pthread_kill(self.thread, 0);
        }
    };
    var asking: Asking = .{ .thread = c.pthread_self() };
    (try std.Thread.spawn(.{}, Asking.run, .{&asking})).join();
    return asking.answer;
}

/// What comes goes back, until the other end closes.
fn echo(channel: platform.PageChannel) u8 {
    var buffer: [64 * 1024]u8 = undefined;
    while (true) {
        const got = platform.pageChannelRead(channel, &buffer) catch return 8;
        if (got == 0) return 7;
        say(channel, buffer[0..got]) catch return 8;
    }
}

/// A browser that another program drives: which descriptors it has, and `word` on stderr; then what comes on its pipe goes back on it, until that ends.
fn driven(word: []const u8) !u8 {
    const pipe = try platform.devtoolsOpenInheritedPipe(3, 4);
    var open: [64]u8 = undefined;
    for (&open, 0..) |*byte, fd| byte.* = if (c.fcntl(@intCast(fd), c.F.GETFD, @as(c_int, 0)) >= 0) '1' else '0';
    try platform.devtoolsWrite(pipe.write, .from(&open));
    std.debug.print("{s}", .{word});
    var buffer: [4096]u8 = undefined;
    while (true) {
        const got = try platform.devtoolsRead(pipe.read, &buffer);
        if (got == 0) return 7;
        try platform.devtoolsWrite(pipe.write, .from(buffer[0..got]));
    }
}

/// Ten megabytes and nine, used and given back. The C library has the first block of such a length in a mapping of its own; once that one
/// has gone the next ones of its length are a heap's, and these two are the end of it.
fn freeMuch() void {
    for ([_][2]usize{ .{ 10 << 20, 0 }, .{ 10 << 20, 9 << 20 } }) |lengths| {
        var blocks: [2]?[*]u8 = @splat(null);
        for (lengths, &blocks) |length, *block| if (length != 0) {
            block.* = @ptrCast(c.malloc(length) orelse continue);
            var at: usize = 0;
            while (at < length) : (at += 4096) @as(*volatile u8, &block.*.?[at]).* = 1;
        };
        c.free(blocks[1]);
        c.free(blocks[0]);
    }
}

pub fn main(init: std.process.Init) !u8 {
    // (Nobody starts it then.)
    if (comptime platform.capabilities.page_processes == .unsupported) return 1;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const what: []const u8 = if (args.len > 1) args[1] else "";
    if (std.mem.eql(u8, what, "driven")) return driven(args[2]);
    const inherited = try platform.inheritedPageChannel();
    const channel = inherited.channel;
    if (std.mem.eql(u8, what, "echo")) return echo(channel);
    if (comptime platform.capabilities.page_process_copies != .unsupported) if (std.mem.eql(u8, what, "copied") or std.mem.eql(u8, what, "busy")) {
        // Each copy says how many there were before it, whether its threads find the first of them, and then what is
        // said to it. A busy one has a thread that it does not speak of.
        if (std.mem.eql(u8, what, "busy")) (try std.Thread.spawn(.{}, pauseForGood, .{})).detach();
        var before: u8 = '0';
        while (platform.waitForPageCopy(inherited.copier)) |its| : (before += 1) {
            if (platform.copyThisProcess(inherited.copier, its, 1) catch |err| return if (err == error.Busy) 6 else 9) {
                try say(channel, &.{ before, if (try isFound() == 0) 'y' else 'n' });
                return echo(channel);
            }
            platform.pageChannelClose(its);
        } else |_| return 5;
    };
    if (comptime platform.capabilities.page_process_copies != .unsupported) if (std.mem.eql(u8, what, "wordless")) {
        // It is asked for a copy, and ends.
        _ = platform.waitForPageCopy(inherited.copier) catch return 5;
        return 4;
    };
    if (std.mem.eql(u8, what, "freed")) {
        // How many megabytes a browser's process whose pages are others still holds of what another thread has freed.
        platform.initializeBeforeThreadCreation();
        try platform.initializePlatform(&.{ .without_pages = true });
        const before = platform.residentMemory().?.resident_bytes;
        (try std.Thread.spawn(.{}, freeMuch, .{})).join();
        _ = platform.releaseFreeMemory(.idle);
        const held = platform.residentMemory().?.resident_bytes -| before;
        try say(channel, &.{@intCast(@min(held >> 20, 255))});
        return 0;
    }
    if (std.mem.eql(u8, what, "abort")) c.abort();
    if (std.mem.eql(u8, what, "open")) {
        // Which descriptors are open, a byte for each.
        var open: [64]u8 = undefined;
        for (&open, 0..) |*byte, fd| byte.* = if (c.fcntl(@intCast(fd), c.F.GETFD, @as(c_int, 0)) >= 0) '1' else '0';
        try say(channel, &open);
        return 0;
    }
    if (std.mem.eql(u8, what, "score")) {
        // What it says to Linux's memory killer.
        const fd = c.open("/proc/self/oom_score_adj", .{ .ACCMODE = .RDONLY });
        var buffer: [16]u8 = undefined;
        const got = c.read(fd, &buffer, buffer.len);
        if (got > 0) try say(channel, buffer[0..@intCast(got)]);
        return 0;
    }
    if (std.mem.eql(u8, what, "name")) {
        // Linux: what a list of processes has of it.
        const fd = c.open("/proc/self/comm", .{ .ACCMODE = .RDONLY });
        var buffer: [16]u8 = undefined;
        const got = c.read(fd, &buffer, buffer.len);
        if (got > 0) try say(channel, buffer[0..@intCast(got)]);
        try say(channel, args[0]);
        return 0;
    }
    if (std.mem.eql(u8, what, "surroundings")) {
        // Two settings that it finds: one of every program's, and one of a page's process on macOS.
        for ([_][*:0]const u8{ "PATH", "MallocSpaceEfficient" }) |name| {
            try say(channel, if (c.getenv(name)) |value| std.mem.span(value) else "none");
            try say(channel, "\n");
        }
        return 0;
    }
    if (std.mem.eql(u8, what, "again")) {
        // Told to, it starts one of its own program, as a browser does, and says what that one answers.
        const held = platform.holdOwnProgram();
        defer platform.letOwnProgramGo(held);
        try say(channel, "up");
        var buffer: [4]u8 = undefined;
        if (try platform.pageChannelRead(channel, &buffer) == 0) return 8;
        const own = platform.startPageProcess(&.{ .own = held, .arguments = .from(&.{platform.Str.from("echo")}) }) catch |err| {
            try say(channel, @errorName(err));
            return 9;
        };
        try say(own.channel, "same");
        const got = try platform.pageChannelRead(own.channel, &buffer);
        platform.pageChannelClose(own.channel);
        _ = platform.waitPageProcess(own.id);
        try say(channel, if (got == 0) "another" else buffer[0..got]);
        return 0;
    }
    if (std.mem.eql(u8, what, "sleep")) {
        try say(channel, "up");
        // It reads nothing and ends by nothing of its own.
        while (true) _ = pause();
    }
    return 3;
}
