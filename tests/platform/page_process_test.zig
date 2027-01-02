//! A process for a page (platform protocol 6.13, GitHub #691): started, spoken to, and ended
//! in every way that a process ends, by the platform's operations alone.

const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const give_up = @import("give_up");
const platform = @import("platform");
const fixture = @import("page_process_fixture").program;

fn start(what: []const u8) !platform.PageProcess {
    return platform.startPageProcess(&.{ .program = .from(fixture), .arguments = .from(&.{platform.Str.from(what)}) });
}

fn say(channel: platform.PageChannel, bytes: []const u8) !void {
    try testing.expectEqual(bytes.len, try platform.pageChannelWrite(channel, .from(bytes), .empty, true));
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
    var few: [64]u8 = undefined;
    try openInOne(&few);
    // Nor what nobody marked as the browser's alone.
    var unmarked: [8]std.c.fd_t = undefined;
    for (&unmarked) |*fd| fd.* = std.c.dup(@intCast(other.channel.handle));
    defer for (unmarked) |fd| {
        _ = std.c.close(fd);
    };
    var many: [64]u8 = undefined;
    try openInOne(&many);
    try testing.expectEqualStrings(&few, &many);
    try testing.expectEqualStrings("1111", few[0..4]);
    // (macOS: libmalloc opens one for itself where a test's environment has MallocScribble.)
    const most: usize = if (builtin.os.tag.isDarwin()) 5 else 4;
    try testing.expect(std.mem.count(u8, &few, "1") <= most);
}

/// Which descriptors a page's process has open, a byte for each.
fn openInOne(open: *[64]u8) !void {
    const process = try start("open");
    defer platform.pageChannelClose(process.channel);
    defer _ = platform.waitPageProcess(process.id);
    try testing.expectEqual(open.len, (try readAll(process.channel, open)).len);
}

test "who asks all of the browser's processes to end is answered by the browser: a page's process goes on until its channel closes" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    const process = try start("echo");
    defer platform.pageChannelClose(process.channel);
    // It has said something, so its start is over.
    var buffer: [8]u8 = undefined;
    try say(process.channel, "up");
    try testing.expectEqual(2, try platform.pageChannelRead(process.channel, buffer[0..2]));
    // Ctrl-C and Ctrl-\ in a terminal, a terminal that goes away, a service manager.
    for ([_]std.c.SIG{ .INT, .QUIT, .HUP, .TERM }) |signal| try testing.expectEqual(0, std.c.kill(@intCast(process.id), signal));
    try say(process.channel, "here");
    try testing.expectEqualStrings("here", try readAll(process.channel, buffer[0..4]));
    platform.pageChannelShutdown(process.channel);
    try testing.expectEqual(platform.PageProcessEnd{ .how = .exited, .code = 7 }, platform.waitPageProcess(process.id));
}

test "a browser's process whose pages are others gives back what any of its threads has freed, at the end of the heap too" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    // (macOS gives nothing back when it is asked: kit/posix `releaseFreeMemory`. The thread checker has an allocator of its own.)
    if (builtin.os.tag != .linux or !builtin.abi.isGnu() or builtin.sanitize_thread) return error.SkipZigTest;
    const process = try start("freed");
    defer platform.pageChannelClose(process.channel);
    defer _ = platform.waitPageProcess(process.id);
    var held: [1]u8 = undefined;
    try testing.expectEqual(1, (try readAll(process.channel, &held)).len);
    errdefer std.debug.print("{d} MB of 19 are held\n", .{held[0]});
    try testing.expect(held[0] <= 2);
}

test "where memory is out, Linux ends a page's process before the browser's" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    const process = try start("score");
    defer platform.pageChannelClose(process.channel);
    defer _ = platform.waitPageProcess(process.id);
    var buffer: [16]u8 = undefined;
    const said = std.mem.trim(u8, try readAll(process.channel, &buffer), "\n");
    // Never less than what the test's own process says, which the page's began with.
    try testing.expect(try std.fmt.parseInt(i32, said, 10) >= 300);
}

test "a page's process has its program's name in the system's lists, and that it is a page's" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    const process = try start("name");
    defer platform.pageChannelClose(process.channel);
    defer _ = platform.waitPageProcess(process.id);
    var buffer: [4096]u8 = undefined;
    try testing.expectEqualStrings("page_proce-page\n" ++ fixture, try readAll(process.channel, &buffer));
}

test "a page's process has the browser's surroundings, and on macOS one pool of blocks for all processors" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    const process = try start("surroundings");
    defer platform.pageChannelClose(process.channel);
    defer _ = platform.waitPageProcess(process.id);
    var buffer: [16 * 1024]u8 = undefined;
    var said = std.mem.splitScalar(u8, try readAll(process.channel, &buffer), '\n');
    try testing.expectEqualStrings(if (std.c.getenv("PATH")) |path| std.mem.span(path) else "none", said.first());
    try testing.expectEqualStrings(if (builtin.os.tag.isDarwin()) "1" else "none", said.next().?);
}

/// `process` is told to start one of its own program, and says whether it did ("again"). Nothing of that is left.
fn expectAgain(process: platform.PageProcess) !void {
    {
        defer platform.pageChannelClose(process.channel);
        defer _ = platform.waitPageProcess(process.id);
        try say(process.channel, "go");
        var buffer: [32]u8 = undefined;
        try testing.expectEqualStrings("same", try readAll(process.channel, &buffer));
    }
    if (comptime !builtin.os.tag.isDarwin()) return;
    const user_temp_dir: c_int = 65537;
    var path: [1024]u8 = undefined;
    var folder = try std.Io.Dir.openDirAbsolute(testing.io, path[0 .. confstr(user_temp_dir, &path, path.len) - 1], .{ .iterate = true });
    defer folder.close(testing.io);
    var its: [32]u8 = undefined;
    const name = try std.fmt.bufPrint(&its, "crane-{d}-", .{process.id});
    var entries = folder.iterate();
    while (try entries.next(testing.io)) |entry| if (std.mem.startsWith(u8, entry.name, name)) return error.LeftBehind;
}

extern "c" fn confstr(name: c_int, buffer: ?[*]u8, size: usize) usize;

test "a browser that was updated while it runs starts its pages from the program that it is" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    const cwd = std.Io.Dir.cwd();
    const program = try cwd.realPathFileAlloc(testing.io, fixture, testing.allocator);
    defer testing.allocator.free(program);
    // The installer has a link to the version that is current, and deletes those before the last one. Others put
    // the new program in the place of the old one.
    for ([_]enum { another_is_current, replaced, deleted, deleted_with_its_folder }{ .another_is_current, .replaced, .deleted, .deleted_with_its_folder }) |what| {
        errdefer std.debug.print("its program was: {t}\n", .{what});
        var tmp = testing.tmpDir(.{});
        defer tmp.cleanup();
        const folder = try tmp.dir.realPathFileAlloc(testing.io, ".", testing.allocator);
        defer testing.allocator.free(folder);
        const own = try std.fs.path.join(testing.allocator, &.{ folder, "bin", "crane" });
        defer testing.allocator.free(own);
        if (what == .another_is_current) {
            try tmp.dir.createDir(testing.io, "bin", .default_dir);
            try tmp.dir.symLink(testing.io, program, "bin/crane", .{});
        } else try cwd.copyFile(fixture, tmp.dir, "bin/crane", testing.io, .{ .make_path = true });

        const process = try platform.startPageProcess(&.{ .program = .from(own), .arguments = .from(&.{platform.Str.from("again")}) });
        var up: [2]u8 = undefined;
        try testing.expectEqual(2, try platform.pageChannelRead(process.channel, &up));
        switch (what) {
            .another_is_current => {
                try tmp.dir.deleteFile(testing.io, "bin/crane");
                try tmp.dir.symLink(testing.io, "/usr/bin/false", "bin/crane", .{});
            },
            .replaced => {
                try cwd.copyFile("/usr/bin/false", tmp.dir, "bin/new", testing.io, .{});
                try tmp.dir.rename("bin/new", tmp.dir, "bin/crane", testing.io);
            },
            .deleted => try tmp.dir.deleteFile(testing.io, "bin/crane"),
            .deleted_with_its_folder => try tmp.dir.deleteTree(testing.io, "bin"),
        }
        try expectAgain(process);
    }
}

test "a browser that the system's loader was told to start starts its pages in the same way" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    // (The checker of threads starts the program a second time by itself, and finds the loader.)
    if (builtin.os.tag != .linux or builtin.sanitize_thread) return error.SkipZigTest;
    const standard = builtin.target.standardDynamicLinkerPath();
    const loader = standard.get() orelse return error.SkipZigTest;
    // Some bring a C library of their own along, and name it there.
    const Words = []const []const u8;
    for ([_]Words{ &.{fixture}, &.{ "--library-path", "/nowhere/at/all", fixture }, &.{ "--inhibit-cache", "--argv0", "crane", fixture } }) |words| {
        errdefer std.debug.print("{s} words before its own\n", .{words[0]});
        var arguments: [8]platform.Str = undefined;
        for (words, 0..) |word, i| arguments[i] = .from(word);
        arguments[words.len] = .from("again");
        const process = try platform.startPageProcess(&.{ .program = .from(loader), .arguments = .from(arguments[0 .. words.len + 1]) });
        var up: [2]u8 = undefined;
        try testing.expectEqual(2, try platform.pageChannelRead(process.channel, &up));
        try expectAgain(process);
    }
}

/// So many bytes of `stream`, or those until its end.
fn hear(stream: platform.DevtoolsStream, buffer: []u8) ![]u8 {
    var have: usize = 0;
    while (have < buffer.len) {
        const got = try platform.devtoolsRead(stream, buffer[have..]);
        if (got == 0) break;
        have += got;
    }
    return buffer[0..have];
}

test "a browser that this program drives has its pipe and its stderr here, and nothing else, and ends with its pipe" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    // (What another library left open for any program, as the launcher of the tests may, is open in this one too where the system starts it so.)
    var open: [64]u8 = undefined;
    for (&open, 0..) |*byte, fd| {
        const flags = std.c.fcntl(@intCast(fd), std.c.F.GETFD, @as(c_int, 0));
        byte.* = if (fd < 5 or builtin.os.tag == .linux and flags >= 0 and flags & std.c.FD_CLOEXEC == 0) '1' else '0';
    }
    // Two at a time: neither holds the other's pipe open.
    var both: [2]platform.DrivenBrowser = undefined;
    for (&both, [_][]const u8{ "one", "two" }) |*browser, word| browser.* = try platform.startDrivenBrowser(&.{ .program = .from(fixture), .arguments = .from(&.{ .from("driven"), .from(word) }) });
    for (both, [_][]const u8{ "one", "two" }) |browser, word| {
        defer for ([_]platform.DevtoolsStream{ browser.pipe.read, browser.errors }) |stream| platform.devtoolsClose(stream);
        var buffer: [64]u8 = undefined;
        const its = try hear(browser.pipe.read, &buffer);
        // (As above: libmalloc's own, which comes behind them.)
        if (builtin.os.tag.isDarwin() and its.len == open.len and its[5] == '1') its[5] = '0';
        try testing.expectEqualStrings(&open, its);
        try testing.expectEqualStrings(word, try hear(browser.errors, buffer[0..word.len]));
        try platform.devtoolsWrite(browser.pipe.write, .from("said"));
        try testing.expectEqualStrings("said", try hear(browser.pipe.read, buffer[0..4]));
        platform.devtoolsClose(browser.pipe.write);
        try testing.expectEqualStrings("", try hear(browser.pipe.read, &buffer));
        try testing.expectEqual(platform.PageProcessEnd{ .how = .exited, .code = 7 }, platform.waitPageProcess(browser.id));
    }
}

test "a program that is not there is an error, and starts nothing" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    try testing.expectError(error.NotFound, platform.startDrivenBrowser(&.{ .program = .from("no_such_program_lies_here") }));
    try testing.expectError(error.NotFound, platform.startPageProcess(&.{ .program = .from("/nowhere/at/all") }));
}

const Copy = struct {
    id: i64,
    channel: platform.PageChannel,

    fn of(copier: platform.PageChannel) !Copy {
        const ends = try platform.newPageChannelPair();
        defer platform.pageChannelClose(ends[1]);
        errdefer platform.pageChannelClose(ends[0]);
        return .{ .id = try platform.copyPageProcess(copier, ends[1]), .channel = ends[0] };
    }
};

fn startCopied(what: []const u8) !platform.PageProcess {
    return platform.startPageProcess(&.{ .program = .from(fixture), .arguments = .from(&.{platform.Str.from(what)}), .is_copied = true });
}

test "a process that is copied gives one as it is by then, with a channel of its own, whose end the browser hears" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    if (comptime platform.capabilities.page_process_copies == .unsupported) return testing.expectError(error.NotSupported, startCopied("copied"));
    const process = try startCopied("copied");
    defer platform.pageChannelClose(process.channel);
    defer platform.pageChannelClose(process.copier);
    var copies: [3]Copy = undefined;
    for (&copies, 0..) |*copy, before| {
        copy.* = try .of(process.copier);
        var buffer: [16]u8 = undefined;
        try testing.expectEqual(2, try platform.pageChannelRead(copy.channel, buffer[0..2]));
        try testing.expectEqual(@as(u8, @intCast('0' + before)), buffer[0]);
        // Its first thread has a number of its own, and the others send their signals to that.
        try testing.expectEqual('y', buffer[1]);
        for (copies[0..before]) |other| try testing.expect(other.id != copy.id);
    }
    // One is killed. The others go on, and end when nobody speaks to them any more: exit statuses of their own.
    platform.killPageProcess(copies[1].id);
    for (copies, 0..) |copy, i| {
        defer platform.pageChannelClose(copy.channel);
        var buffer: [16]u8 = undefined;
        if (i != 1) {
            try say(copy.channel, "still here");
            try testing.expectEqualStrings("still here", buffer[0..try platform.pageChannelRead(copy.channel, &buffer)]);
            platform.pageChannelShutdown(copy.channel);
        }
        try testing.expectEqual(platform.PageProcessEnd{ .how = if (i == 1) .signaled else .exited, .code = if (i == 1) 9 else 7 }, platform.waitPageProcess(copy.id));
    }
    // The one that is copied ends when nobody asks any more, and gives none then.
    platform.pageChannelShutdown(process.copier);
    try testing.expectEqual(platform.PageProcessEnd{ .how = .exited, .code = 5 }, platform.waitPageProcess(process.id));
    // (Nobody was asked, so nobody made one.)
    try testing.expectError(error.NotFound, Copy.of(process.copier));
}

test "a process with a thread that it does not know of is not copied, and who asked hears that it is busy" {
    if (comptime platform.capabilities.page_process_copies == .unsupported) return error.SkipZigTest;
    const process = try startCopied("busy");
    defer platform.pageChannelClose(process.channel);
    defer platform.pageChannelClose(process.copier);
    try testing.expectError(error.Busy, Copy.of(process.copier));
    try testing.expectEqual(platform.PageProcessEnd{ .how = .exited, .code = 6 }, platform.waitPageProcess(process.id));
}

/// Ends a process once it was asked for a copy: the word lies there, and it reads none (unix(7), SIOCOUTQ).
fn endOnceAsked(process: platform.PageProcess) void {
    const waiting: give_up.Deadline = .default();
    var unread: c_int = 0;
    while (unread == 0 and waiting.on("the word that asks for a copy")) _ = std.c.ioctl(@intCast(process.copier.handle), std.os.linux.T.IOCOUTQ, &unread);
    platform.killPageProcess(process.id);
}

test "who asks a process for a copy that ends without a word hears whether it had read that, and may have made one" {
    if (comptime platform.capabilities.page_process_copies == .unsupported) return error.SkipZigTest;
    for ([_]struct { []const u8, anyerror }{ .{ "sleep", error.NotFound }, .{ "wordless", error.Io } }) |one| {
        const process = try startCopied(one[0]);
        defer platform.pageChannelClose(process.channel);
        defer platform.pageChannelClose(process.copier);
        const reads = one[1] == error.Io;
        const ending: ?std.Thread = if (reads) null else try std.Thread.spawn(.{}, endOnceAsked, .{process});
        defer if (ending) |thread| thread.join();
        try testing.expectError(one[1], Copy.of(process.copier));
        try testing.expectEqual(platform.PageProcessEnd{ .how = if (reads) .exited else .signaled, .code = if (reads) 4 else 9 }, platform.waitPageProcess(process.id));
    }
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

test "who waits for room to write hears that his own end is over, though the other one was over before it" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    const ends = try platform.newPageChannelPair();
    defer platform.pageChannelClose(ends[0]);
    const much: [64 * 1024]u8 = @splat('x');
    while (try platform.pageChannelWrite(ends[0], .from(&much), .empty, false) != 0) {}
    const Writer = struct {
        end: platform.PageChannel,
        heard: ?platform.Error = null,
        is_over: std.atomic.Value(bool) = .init(false),

        fn run(self: *@This()) void {
            _ = platform.pageChannelWrite(self.end, .from("one more"), .empty, true) catch |err| {
                self.heard = err;
            };
            self.is_over.store(true, .release);
        }
    };
    var writer: Writer = .{ .end = ends[0] };
    const thread = try std.Thread.spawn(.{}, Writer.run, .{&writer});
    platform.pageChannelShutdown(ends[1]);
    platform.pageChannelShutdown(ends[0]);
    const waiting: give_up.Deadline = .default();
    const in_time = while (!writer.is_over.load(.acquire)) {
        if (!waiting.on("the write to end")) break false;
    } else true;
    // (That one's closing ends it in any case.)
    platform.pageChannelClose(ends[1]);
    thread.join();
    try testing.expect(in_time);
    // (Its type is said: Zig 0.17.1 finds an error and an optional one unequal, "expected error.Io, found error.Io".)
    try testing.expectEqual(@as(?platform.Error, error.Io), writer.heard);
}

/// A thread that waits for the other end, and how often it slept until something came. (Linux counts
/// that for each thread.)
const Waiting = struct {
    channel: platform.PageChannel,
    stands: std.atomic.Value(bool) = .init(false),
    slept: isize = 0,
    heard: usize = 0,

    fn run(self: *Waiting) void {
        var buffer: [16]u8 = undefined;
        const before = std.posix.getrusage(std.posix.rusage.THREAD).nvcsw;
        self.stands.store(true, .release);
        self.heard = platform.pageChannelRead(self.channel, &buffer) catch 0;
        self.slept = std.posix.getrusage(std.posix.rusage.THREAD).nvcsw - before;
    }
};

test "who waits for the other end is not woken each time that it takes what was said to it" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    // (On macOS a thread that waits in recv is woken for what comes alone: once for a thousand messages.)
    if (comptime builtin.os.tag != .linux) return error.SkipZigTest;
    const ends = try platform.newPageChannelPair();
    defer for (ends) |end| platform.pageChannelClose(end);
    var waiting: Waiting = .{ .channel = ends[0] };
    const thread: std.Thread = try .spawn(.{}, Waiting.run, .{&waiting});
    while (!waiting.stands.load(.acquire)) std.Thread.yield() catch {};
    var buffer: [32]u8 = undefined;
    for (0..1000) |_| {
        try say(ends[0], "to the other end");
        try testing.expectEqual(16, try platform.pageChannelRead(ends[1], &buffer));
        std.Thread.yield() catch {};
    }
    try say(ends[1], "now");
    thread.join();
    try testing.expectEqual(3, waiting.heard);
    // Once, and what little else a thread waits for.
    try testing.expect(waiting.slept <= 5);
}

test "there is room for a page's process: memory, and the processes that the system allows" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    const room = platform.pageProcessRoom();
    try testing.expect(room.memory > 256 << 20);
    try testing.expect(room.memory <= @as(u64, @intFromFloat(platform.deviceMemoryGiB() * (1 << 30))));
    try testing.expect(room.processes >= 16);
}
