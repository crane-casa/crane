//! A compiler that stays between two builds (GitHub #1453).
//!
//! Zig takes up a change of the source where its last analysis ended (`-fincremental`),
//! but only for as long as its process lives: one line in a program of 190,000 functions
//! is a second of work then, and a minute or two from nothing. A build ends its processes.
//! So the first build that asks leaves one behind, for exactly the arguments that it has;
//! the next one finds it by a socket whose name is made of them (where the build itself put a
//! module of the program is no part of the name: settled.zig).
//!
//! What it holds is what the analysis of one program holds, about 3 GB. So it ends when
//! nobody asked for `idle`, when the machine has less than `least_memory` left, and when
//! more than `most` stay in one directory: the one that was asked last the longest ago.
//!
//! The connection: the client sends one letter. After `update` come the compiler's own
//! messages for one update (std.zig.Server), the last of which is a list of its errors,
//! empty or not. The compiler's file stays as it is until the client hangs up. When the
//! compiler ends in the middle of it, so does the connection, and this process.
//!
//! What the compiler gives that way is the program that it gives from nothing, but for
//! what it numbers in the order in which it meets it: names.zig says how the parts are the
//! same all the same. Two things are not in them. It numbers a program's errors so, and
//! it marks functions that no instrumentation should count, 13,000 where there are 17: a
//! program with the thread checker is always made from nothing.
//!
//! And it keeps constants of a type that has another layout now, as they were (layouts.zig). After
//! an edit that may have given a type another one it begins from nothing, and that is said. So it does
//! after one in the middle of its work, when nobody knows which text it read.

const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const Server = std.zig.Server;
const Client = std.zig.Client;
const main = @import("main.zig");
const layouts_of = @import("layouts.zig");
const Layouts = layouts_of.Layouts;
const Found = layouts_of.Found;

const idle = 20 * std.time.ns_per_min;
const least_memory = 4 << 30;
/// The programs of one test directory, nine of `tests/html`, and the one that writes the engine's startup
/// data, and room for a few more: with fewer places than programs each of them ends another one's compiler.
const most = 16;

pub const Request = enum(u8) { update = 'u', end = 'e' };

/// A message to the client before the compiler's own, with a line for who waits: the compiler begins
/// from nothing.
pub const begins_anew: Server.Message.Tag = @fromBackingInt(0x57a75);

/// Where one that stays is found, and what it needs.
pub const Place = struct {
    /// All that lies there of it begins so.
    base: []const u8,
    socket: []const u8,
    /// The compiler's file, before any of LLVM's passes.
    whole: []const u8,
    arguments: []const u8,

    pub fn of(arena: Allocator, directory: []const u8, name: []const u8) !Place {
        const base = try std.fs.path.join(arena, &.{ directory, name[0..@min(name.len, 16)] });
        return .{
            .base = base,
            .socket = try std.mem.concat(arena, u8, &.{ base, ".socket" }),
            .whole = try std.mem.concat(arena, u8, &.{ base, ".bc" }),
            .arguments = try std.mem.concat(arena, u8, &.{ base, ".arguments" }),
        };
    }
};

/// What a compiler that stays is asked by: the stream on which it says what one update made.
pub const Asked = struct {
    stream: Io.net.Stream,
    /// It was begun for this question, and has nothing from an earlier one.
    is_new: bool,
};

/// Asks the compiler at `place` for one update. Begins one that runs `argv` where there is none;
/// `tool`: this program. Null when none can be had.
pub fn ask(arena: Allocator, io: Io, place: Place, tool: []const u8, argv: []const []const u8, text: []const u8) !?Asked {
    try Io.Dir.cwd().createDirPath(io, std.fs.path.dirname(place.socket) orelse ".");
    if (connect(io, place.socket)) |stream| {
        // `makeRoom` goes by that. (It may end at this moment, and its file with it.)
        Io.Dir.cwd().setTimestampsNow(io, place.socket, .{}) catch |err| if (err != error.FileNotFound) return err;
        return .{ .stream = stream, .is_new = false };
    }
    // One that was ended from outside leaves its socket.
    try drop(io, place.socket);
    try Io.Dir.cwd().writeFile(io, .{ .sub_path = place.arguments, .data = text });
    var words: std.ArrayList([]const u8) = .empty;
    try words.appendSlice(arena, &.{ tool, "stay", place.socket, "--", argv[0], argv[1], place.arguments });
    // It reads the compiler's sources too, and the compiler names them from these.
    for ([_][]const u8{ "--zig-lib-dir", "--cache-dir", "--global-cache-dir", "--build-root" }) |flag| if (main.directoryOf(argv, flag)) |path| try words.appendSlice(arena, &.{ flag, path });
    _ = try std.process.spawn(io, .{
        .argv = words.items,
        // Nothing of the build's: it waits for whoever holds its pipes.
        .stdin = .ignore,
        .stdout = .ignore,
        .stderr = .ignore,
        // Nor does it end with it.
        .pgid = 0,
    });
    for (0..500) |_| {
        if (connect(io, place.socket)) |stream| return .{ .stream = stream, .is_new = true };
        try io.sleep(.fromMilliseconds(10), .awake);
    }
    return null;
}

/// The file that the program with the arguments `argv` begins at: a test program's name is `test`.
pub fn rootOf(argv: []const []const u8) []const u8 {
    return for (argv) |a| {
        if (std.mem.startsWith(u8, a, "-Mroot=")) break a["-Mroot=".len..];
    } else "a program";
}

/// The compiler at `place` ended by itself, in the middle of the program with the arguments `argv`.
/// Who waits for the program gets it all the same: this is for who counts how often it happens, a
/// line each in the file `ended` beside the sockets.
pub fn noteEnd(arena: Allocator, io: Io, place: Place, argv: []const []const u8, asked: Asked) !void {
    const path = try std.fs.path.join(arena, &.{ std.fs.path.dirname(place.socket) orelse ".", "ended" });
    const before = Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(1 << 20)) catch |err| if (err == error.FileNotFound) "" else return err;
    try Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = try std.fmt.allocPrint(arena, "{s}{s} {s}, {s}\n", .{ before, std.fs.path.basename(place.base), rootOf(argv), if (asked.is_new) "from nothing" else "at an edit" }) });
}

/// The system takes a hundred letters for the path of a socket, and a cache may lie deeper than that.
/// So it is named from the directory that it is in, which is this process's own for that moment. It
/// has one thread then.
const Beside = struct {
    before: Io.Dir,

    fn enter(io: Io, socket: []const u8) !struct { Beside, Io.net.UnixAddress } {
        const before = try Io.Dir.cwd().openDir(io, ".", .{});
        errdefer before.close(io);
        const directory = try Io.Dir.cwd().openDir(io, std.fs.path.dirname(socket) orelse ".", .{});
        defer directory.close(io);
        const address: Io.net.UnixAddress = try .init(std.fs.path.basename(socket));
        try std.process.setCurrentDir(io, directory);
        return .{ .{ .before = before }, address };
    }

    fn leave(self: Beside, io: Io) void {
        std.process.setCurrentDir(io, self.before) catch |err| std.debug.panic("llvm_parts: no way back to the directory it was in: {t}", .{err});
        self.before.close(io);
    }
};

fn open(io: Io, socket: []const u8) !Io.net.Stream {
    const beside, const address = try Beside.enter(io, socket);
    defer beside.leave(io);
    return address.connect(io);
}

fn connect(io: Io, socket: []const u8) ?Io.net.Stream {
    const stream = open(io, socket) catch return null;
    if (send(io, stream, .update)) return stream;
    stream.close(io);
    return null;
}

fn send(io: Io, stream: Io.net.Stream, request: Request) bool {
    var writer = stream.writer(io, &.{});
    writer.interface.writeByte(@backingInt(request)) catch return false;
    return true;
}

/// Asks the one at `socket` to end.
pub fn finish(io: Io, socket: []const u8) void {
    const stream = open(io, socket) catch return drop(io, socket) catch {};
    _ = send(io, stream, .end);
    stream.close(io);
}

fn drop(io: Io, path: []const u8) !void {
    Io.Dir.cwd().deleteFile(io, path) catch |err| if (err != error.FileNotFound) return err;
}

/// What the watcher and the server know of each other.
const Shared = struct {
    busy: std.atomic.Value(bool) = .init(false),
    /// When somebody asked last, in the clock that does not stand still.
    asked: std.atomic.Value(i64),
};

/// The process that stays: `llvm_parts stay <socket> -- <zig> <build-exe|test> <file of the arguments>
/// <a directory of the compiler's>...`.
pub fn stay(arena: Allocator, io: Io, socket: []const u8, argv: []const []const u8) !void {
    var server = listening: {
        const beside, const address = try Beside.enter(io, socket);
        defer beside.leave(io);
        // Another client may have begun one at the same time: that one stays.
        break :listening address.listen(io, .{}) catch |err| return if (err == error.AddressInUse) {} else err;
    };
    defer server.deinit(io);
    try makeRoom(arena, io, socket);
    var shared: Shared = .{ .asked = .init(now(io)) };
    const watcher = try std.Thread.spawn(.{}, watch, .{ io, socket, &shared });
    watcher.detach();
    var compiler: ?std.process.Child = null;
    var layouts: Layouts = .{ .gpa = std.heap.smp_allocator };
    const written = [_]?[]const u8{ main.directoryOf(argv, "--global-cache-dir"), std.fs.path.dirname(socket) };
    var said: [1 << 16]u8 = undefined;
    var from: Io.File.Reader = undefined;
    while (true) {
        const stream = server.accept(io) catch continue;
        shared.busy.store(true, .release);
        var one: [1]u8 = undefined;
        var reader = stream.reader(io, &one);
        const request = reader.interface.takeByte() catch 0;
        if (request == @backingInt(Request.update)) {
            var once: std.heap.ArenaAllocator = .init(std.heap.smp_allocator);
            defer once.deinit();
            if (compiler) |*before| if (try layouts.changed(io)) |found| {
                before.kill(io);
                compiler = null;
                tell(once.allocator(), io, stream, found) catch {};
            };
            if (compiler == null) {
                compiler = try std.process.spawn(io, .{
                    .argv = &.{ argv[0], argv[1], try std.fmt.allocPrint(arena, "@{s}", .{argv[2]}) },
                    .stdin = .pipe,
                    .stdout = .pipe,
                    .stderr = .ignore,
                });
                from = compiler.?.stdout.?.readerStreaming(io, &said);
            }
            const since = try main.clock(once.allocator(), io, written[1] orelse ".");
            var to = compiler.?.stdin.?.writer(io, &.{});
            var buffer: [1 << 16]u8 = undefined;
            var client = stream.writer(io, &buffer);
            update(once.allocator(), io, .{ .to = &to.interface, .from = &from.interface }, &client.interface, argv, .{ .layouts = &layouts, .written = &written, .since = since }) catch break;
            // Until the client hangs up the compiler's file is his.
            _ = reader.interface.discardRemaining() catch {};
        }
        stream.close(io);
        if (request == @backingInt(Request.end)) break;
        shared.asked.store(now(io), .release);
        shared.busy.store(false, .release);
    }
    // The compiler ends with its input.
    try drop(io, socket);
    std.process.exit(0);
}

fn tell(arena: Allocator, io: Io, stream: Io.net.Stream, found: Found) !void {
    const text = if (found.line) |line|
        try std.fmt.allocPrint(arena, "{s}:{d}: this may have given a type another layout, and a compiler that stays keeps constants of the old one: the program is made from nothing", .{ found.path, line })
    else
        try std.fmt.allocPrint(arena, "{s} was saved in the middle of the last build, and nobody knows which text the compiler has: the program is made from nothing", .{found.path});
    var writer = stream.writer(io, &.{});
    try writer.interface.writeStruct(Server.Message.Header{ .tag = begins_anew, .bytes_len = @intCast(text.len) }, .little);
    try writer.interface.writeAll(text);
}

const Pipes = struct { to: *Io.Writer, from: *Io.Reader };

/// What `Layouts.learn` is told beside the files.
const Learner = struct { layouts: *Layouts, written: []const ?[]const u8, since: i96 };

/// One update. The compiler's messages go to `client` as long as somebody is there; they are read to the
/// last in any case.
fn update(arena: Allocator, io: Io, compiler: Pipes, client: *Io.Writer, argv: []const []const u8, learner: Learner) !void {
    try compiler.to.writeStruct(Client.Message.Header{ .tag = .update, .bytes_len = 0 }, .little);
    const from = compiler.from;
    var there = true;
    while (true) {
        const header = try from.takeStruct(Server.Message.Header, .little);
        if (there) {
            client.writeStruct(header, .little) catch {
                there = false;
            };
        }
        if (header.tag == .file_system_inputs) {
            const body = try from.readAlloc(arena, header.bytes_len);
            // Before who waits has the answer. What he saves from then on is another text than the compiler's.
            try learner.layouts.learn(io, try main.pathsOf(arena, body, argv), learner.written, learner.since);
            if (there) client.writeAll(body) catch {
                there = false;
            };
        } else if (there) {
            from.streamExact(client, header.bytes_len) catch |err| switch (err) {
                // How much of it was read cannot be told.
                error.WriteFailed => return error.ClientLeft,
                else => |e| return e,
            };
        } else try from.discardAll(header.bytes_len);
        if (header.tag == .error_bundle) break;
    }
    if (there) client.flush() catch {};
}

fn now(io: Io) i64 {
    return @intCast(@divFloor(Io.Timestamp.now(io, .boot).nanoseconds, std.time.ns_per_s));
}

fn watch(io: Io, socket: []const u8, shared: *Shared) void {
    while (true) {
        io.sleep(.fromSeconds(5), .awake) catch {};
        if (shared.busy.load(.acquire)) continue;
        const unused = now(io) - shared.asked.load(.acquire) > idle / std.time.ns_per_s;
        if (!unused and memoryLeft(io) >= least_memory) continue;
        drop(io, socket) catch {};
        std.process.exit(0);
    }
}

/// How much more memory the system can give, where it says so.
fn memoryLeft(io: Io) u64 {
    if (builtin.os.tag != .linux) return std.math.maxInt(u64);
    var buffer: [4096]u8 = undefined;
    const text = Io.Dir.cwd().readFile(io, "/proc/meminfo", &buffer) catch return std.math.maxInt(u64);
    return availableIn(text) orelse std.math.maxInt(u64);
}

fn availableIn(text: []const u8) ?u64 {
    const key = "MemAvailable:";
    const at = std.mem.indexOf(u8, text, key) orelse return null;
    var words = std.mem.tokenizeAny(u8, text[at + key.len ..], " \n");
    return (std.fmt.parseInt(u64, words.next() orelse return null, 10) catch return null) * 1024;
}

/// Ends those beside `socket` that are too many, the longest unused first: a socket's file
/// is as old as the last question that its process was asked (`ask`).
fn makeRoom(arena: Allocator, io: Io, socket: []const u8) !void {
    const directory = std.fs.path.dirname(socket) orelse ".";
    var dir = try Io.Dir.cwd().openDir(io, directory, .{ .iterate = true });
    defer dir.close(io);
    const Other = struct { path: []const u8, since: i128 };
    var others: std.ArrayList(Other) = .empty;
    var it = dir.iterate();
    while (try it.next(io)) |entry| {
        if (!std.mem.endsWith(u8, entry.name, ".socket") or std.mem.eql(u8, entry.name, std.fs.path.basename(socket))) continue;
        const stat = dir.statFile(io, entry.name, .{}) catch continue;
        try others.append(arena, .{ .path = try std.fs.path.join(arena, &.{ directory, entry.name }), .since = stat.mtime.nanoseconds });
    }
    std.mem.sortUnstable(Other, others.items, {}, struct {
        fn before(_: void, a: Other, b: Other) bool {
            return a.since > b.since;
        }
    }.before);
    if (others.items.len < most) return;
    for (others.items[most - 1 ..]) |other| finish(io, other.path);
}

test "of those that stay the one that was asked last the longest ago ends, not the one that was begun first" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const directory = try tmp.dir.realPathFileAlloc(io, ".", arena);
    const first: Place = try .of(arena, directory, "first");
    var server = listening: {
        const beside, const address = try Beside.enter(io, first.socket);
        defer beside.leave(io);
        break :listening try address.listen(io, .{});
    };
    defer server.deinit(io);
    // As many as may stay, each begun a second after the one before it, and a day ago.
    const day_ago = std.Io.Clock.real.now(io).subDuration(.fromSeconds(24 * 60 * 60));
    for (0..most) |n| {
        const name = if (n == 0) "first.socket" else try std.fmt.allocPrint(arena, "{d}.socket", .{n});
        if (n > 0) try tmp.dir.writeFile(io, .{ .sub_path = name, .data = "" });
        try tmp.dir.setTimestamps(io, name, .{ .modify_timestamp = .{ .new = day_ago.addDuration(.fromSeconds(@intCast(n))) } });
    }
    const asked = (try ask(arena, io, first, "", &.{}, "")).?;
    defer asked.stream.close(io);
    try std.testing.expect(!asked.is_new);
    try makeRoom(arena, io, try std.fs.path.join(arena, &.{ directory, "another.socket" }));
    try tmp.dir.access(io, "first.socket", .{});
    try std.testing.expectError(error.FileNotFound, tmp.dir.access(io, "1.socket", .{}));
    try tmp.dir.access(io, "2.socket", .{});
}

test "a socket is found however deep its directory lies" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const deep = try std.fs.path.join(arena, &.{ try tmp.dir.realPathFileAlloc(io, ".", arena), &@as([80]u8, @splat('a')), &@as([80]u8, @splat('b')) });
    try Io.Dir.cwd().createDirPath(io, deep);
    const socket = try std.fs.path.join(arena, &.{ deep, "0123456789abcdef.socket" });
    const here = try std.process.currentPathAlloc(io, arena);
    try std.testing.expectEqual(null, connect(io, socket));
    var server = listening: {
        const beside, const address = try Beside.enter(io, socket);
        defer beside.leave(io);
        break :listening try address.listen(io, .{});
    };
    defer server.deinit(io);
    const client = connect(io, socket).?;
    defer client.close(io);
    const stream = try server.accept(io);
    defer stream.close(io);
    var one: [1]u8 = undefined;
    var reader = stream.reader(io, &one);
    try std.testing.expectEqual(@backingInt(Request.update), try reader.interface.takeByte());
    try std.testing.expectEqualStrings(here, try std.process.currentPathAlloc(io, arena));
}

test "what the machine has left is read from its own words, and nothing is said where they are others" {
    try std.testing.expectEqual(@as(?u64, 97_000 * 1024), availableIn("MemTotal:       128000 kB\nMemFree:         5000 kB\nMemAvailable:    97000 kB\n"));
    try std.testing.expectEqual(@as(?u64, null), availableIn("MemTotal: 1 kB\n"));
}

/// Two messages of a compiler. Between them somebody saves the file `name`.
const SavedBetween = struct {
    interface: Io.Reader,
    messages: [2][]const u8,
    given: usize = 0,
    directory: Io.Dir,
    name: []const u8,
    text: []const u8,

    fn stream(interface: *Io.Reader, to: *Io.Writer, limit: Io.Limit) Io.Reader.StreamError!usize {
        const self: *SavedBetween = @alignCast(@fieldParentPtr("interface", interface));
        if (self.given == self.messages.len) return error.EndOfStream;
        if (self.given == 1) self.directory.writeFile(std.testing.io, .{ .sub_path = self.name, .data = self.text }) catch return error.ReadFailed;
        const message = self.messages[self.given];
        std.debug.assert(limit.minInt(message.len) == message.len);
        try to.writeAll(message);
        self.given += 1;
        return message.len;
    }
};

test "the files are read before who waits has the answer, so what he saves then is compared with them" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const here = try tmp.dir.realPathFileAlloc(io, ".", arena);
    const text = "const One = struct { x: u8 };\n";
    try tmp.dir.writeFile(io, .{ .sub_path = "one.zig", .data = text });
    const saved = try main.clock(arena, io, here);
    const since = while (true) {
        const later = try main.clock(arena, io, here);
        if (later > saved) break later;
        try io.sleep(.fromMilliseconds(1), .awake);
    };
    // A path says first which directory it is relative to.
    const names = try std.mem.concat(arena, u8, &.{ &.{1 + @backingInt(Server.Message.PathPrefix.cwd)}, here, "/one.zig" });
    var messages: [2][]const u8 = undefined;
    for (&messages, [_]Server.Message.Tag{ .file_system_inputs, .error_bundle }, [_][]const u8{ names, &@as([8]u8, @splat(0)) }) |*message, tag, body| {
        var written: Io.Writer.Allocating = .init(arena);
        try written.writer.writeStruct(Server.Message.Header{ .tag = tag, .bytes_len = @intCast(body.len) }, .little);
        try written.writer.writeAll(body);
        message.* = written.written();
    }
    var buffer: [4096]u8 = undefined;
    var from: SavedBetween = .{
        .interface = .{ .vtable = &.{ .stream = SavedBetween.stream }, .buffer = &buffer, .seek = 0, .end = 0 },
        .messages = messages,
        .directory = tmp.dir,
        .name = "one.zig",
        .text = text ++ "// A line more.\n",
    };
    var to: Io.Writer.Allocating = .init(arena);
    var client: Io.Writer.Allocating = .init(arena);
    var layouts: Layouts = .{ .gpa = std.testing.allocator };
    defer layouts.deinit();
    try update(arena, io, .{ .to = &to.writer, .from = &from.interface }, &client.writer, &.{ "zig", "build-exe" }, .{ .layouts = &layouts, .written = &.{}, .since = since });
    try std.testing.expectEqualStrings(try std.mem.concat(arena, u8, &messages), client.written());
    try std.testing.expectEqual(null, try layouts.changed(io));
    try tmp.dir.writeFile(io, .{ .sub_path = "one.zig", .data = "const One = struct { x: u16 };\n" });
    try std.testing.expect(try layouts.changed(io) != null);
}
