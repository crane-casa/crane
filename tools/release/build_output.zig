//! What the builds of a run write. Several run at the same time, and a line
//! says nothing when nobody knows whose it is: each writes into a file of its
//! own (`into`), and what a failed one wrote stands in the run's log in one
//! piece (`piece`), each line with its name. The macOS host's builds write to
//! the tool over there, and what that prints is handed on here as it comes
//! (`relay`), a piece still in one piece (`Pieces`). std only.

const std = @import("std");
const memory = @import("host_memory.zig");
const Io = std.Io;
const Allocator = std.mem.Allocator;

pub const Options = struct {
    argv: []const []const u8,
    cwd: ?[]const u8 = null,
    /// The file for all that it writes, which can be read while it runs.
    path: []const u8,
    /// Its process while it runs, else 0.
    pid: ?*std.atomic.Value(i64) = null,
    /// The most that all of its processes have held together until now, in MB.
    together_mb: ?*std.atomic.Value(u64) = null,
    /// How long after one look at what they hold comes the next.
    look_again: Io.Duration = .fromSeconds(1),
};

/// How a build ended, what its processes held of the host's memory, and all
/// that it wrote.
pub const Ended = struct {
    term: std.process.Child.Term,
    /// The most that they held together at any time: what the host has less
    /// while the build runs.
    together_mb: u64,
    /// What the largest one held at its peak. Null where the system does not say.
    largest_mb: ?u64,
    text: []const u8,
};

/// Runs a build. All that it and its children write, to either stream, goes
/// into the one file, in the order in which they write it.
pub fn into(arena: Allocator, io: Io, options: Options) !Ended {
    var child = child: {
        var file = try Io.Dir.cwd().createFile(io, options.path, .{ .truncate = true });
        defer file.close(io);
        break :child try std.process.spawn(io, .{
            .argv = options.argv,
            .cwd = if (options.cwd) |d| .{ .path = d } else .inherit,
            .stdin = .ignore,
            .stdout = .{ .file = file },
            .stderr = .{ .file = file },
            .request_resource_usage_statistics = true,
        });
    };
    if (options.pid) |pid| pid.store(child.id.?, .release);
    defer if (options.pid) |pid| pid.store(0, .release);
    var together: std.atomic.Value(u64) = .init(0);
    var watch: Watch = .{ .gpa = std.heap.smp_allocator, .io = io, .pid = child.id.?, .look_again = options.look_again, .most_mb = options.together_mb orelse &together };
    const watching: ?std.Thread = std.Thread.spawn(.{}, Watch.run, .{&watch}) catch null;
    const term = term: {
        defer if (watching) |thread| {
            watch.over.set(io);
            thread.join();
        };
        break :term try child.wait(io);
    };
    const largest_mb = if (child.resource_usage_statistics.getMaxRss()) |bytes| bytes >> 20 else null;
    return .{
        .term = term,
        // The largest one may have held its most between two looks.
        .together_mb = @max(watch.most_mb.load(.monotonic), largest_mb orelse 0),
        .largest_mb = largest_mb,
        .text = try Io.Dir.cwd().readFileAlloc(io, options.path, arena, .unlimited),
    };
}

/// Looks at what a build's processes hold together, for as long as it runs.
const Watch = struct {
    gpa: Allocator,
    io: Io,
    pid: i64,
    look_again: Io.Duration,
    most_mb: *std.atomic.Value(u64),
    over: Io.Event = .unset,

    fn run(w: *Watch) void {
        while (true) {
            var held: [1]u64 = .{0};
            // Where the host does not say, what the largest process held stands alone.
            memory.heldNow(w.gpa, w.io, &.{w.pid}, &held) catch {};
            _ = w.most_mb.fetchMax(held[0], .release);
            w.over.waitTimeout(w.io, .{ .duration = .{ .raw = w.look_again, .clock = .awake } }) catch |err| switch (err) {
                error.Timeout => continue,
                error.Canceled => {},
            };
            return;
        }
    }
};

/// The end of a piece's head, before the number of the lines under it: how the
/// other host knows that they belong together (`Pieces`).
const follows = " (lines that follow: ";

/// One piece of the log: `head`, with how many lines follow it, and under it
/// the lines of `text`, each behind `each`, which says whose it is.
pub fn piece(gpa: Allocator, head: []const u8, each: []const u8, text: []const u8) Allocator.Error![]u8 {
    const under = std.mem.trimEnd(u8, text, "\r\n");
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try out.print(gpa, "{s}" ++ follows ++ "{d})\n", .{ head, if (under.len == 0) 0 else std.mem.countScalar(u8, under, '\n') + 1 });
    if (under.len > 0) {
        var lines = std.mem.splitScalar(u8, under, '\n');
        while (lines.next()) |line| try out.print(gpa, "{s}{s}{s}\n", .{ each, if (each.len > 0 and line.len > 0) " " else "", line });
    }
    return out.toOwnedSlice(gpa);
}

/// How many lines follow `line` in its piece.
fn linesUnder(line: []const u8) usize {
    if (!std.mem.endsWith(u8, line, ")")) return 0;
    const at = std.mem.lastIndexOf(u8, line, follows) orelse return 0;
    return std.fmt.parseUnsigned(usize, line[at + follows.len .. line.len - 1], 10) catch 0;
}

/// What another host's tool writes, cut at its own seams again: a line at a
/// time, and a head with the lines that follow it. Each is handed to
/// `sink.piece(text)` as soon as all of it is there.
pub const Pieces = struct {
    gpa: Allocator,
    /// What has come and is not handed on yet.
    kept: std.ArrayList(u8) = .empty,
    /// Where in it the first line begins whose end has not come.
    line: usize = 0,
    /// How many lines the piece at its beginning still lacks.
    missing: usize = 0,

    pub fn deinit(p: *Pieces) void {
        p.kept.deinit(p.gpa);
    }

    pub fn add(p: *Pieces, bytes: []const u8, sink: anytype) Allocator.Error!void {
        try p.kept.appendSlice(p.gpa, bytes);
        var handed: usize = 0;
        while (std.mem.findScalarPos(u8, p.kept.items, p.line, '\n')) |newline| {
            if (p.missing > 0) p.missing -= 1 else p.missing = linesUnder(p.kept.items[p.line..newline]);
            p.line = newline + 1;
            if (p.missing > 0) continue;
            sink.piece(p.kept.items[handed..p.line]);
            handed = p.line;
        }
        p.kept.replaceRangeAssumeCapacity(0, handed, "");
        p.line -= handed;
    }

    /// Nothing more comes: what is left is handed on as far as it is there.
    pub fn end(p: *Pieces, sink: anytype) Allocator.Error!void {
        if (p.kept.items.len == 0) return;
        if (p.kept.items[p.kept.items.len - 1] != '\n') try p.kept.append(p.gpa, '\n');
        sink.piece(p.kept.items);
        p.kept.clearRetainingCapacity();
        p.line = 0;
        p.missing = 0;
    }
};

/// Runs `argv` and hands on what it writes, piece by piece, as it comes. Its
/// two streams are kept apart, and each keeps its order.
pub fn relay(gpa: Allocator, io: Io, argv: []const []const u8, sink: anytype) !std.process.Child.Term {
    var child = try std.process.spawn(io, .{ .argv = argv, .stdin = .ignore, .stdout = .pipe, .stderr = .pipe });
    defer child.kill(io);
    var buffer: Io.File.MultiReader.Buffer(2) = undefined;
    var streams: Io.File.MultiReader = undefined;
    streams.init(gpa, io, buffer.toStreams(), &.{ child.stdout.?, child.stderr.? });
    defer streams.deinit();
    var pieces: [2]Pieces = .{ .{ .gpa = gpa }, .{ .gpa = gpa } };
    defer for (&pieces) |*p| p.deinit();
    var more = true;
    while (more) {
        streams.fill(4096, .none) catch |err| switch (err) {
            error.EndOfStream => more = false,
            else => |e| return e,
        };
        for (&pieces, 0..) |*p, i| {
            const stream = streams.reader(i);
            const came = stream.buffered();
            if (came.len == 0) continue;
            try p.add(came, sink);
            stream.toss(came.len);
        }
    }
    for (&pieces) |*p| try p.end(sink);
    try streams.checkAnyError();
    return child.wait(io);
}
