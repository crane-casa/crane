//! tools/release/build_output.zig: what builds that run at the same time
//! write, each kept apart, and a failed one's in the run's log in one piece.

const std = @import("std");
const testing = std.testing;
const Io = std.Io;
const phases = @import("release_phases");
const output = phases.output;
const give_up = @import("give_up");

/// A directory of the test's own, and paths in it.
const Dir = struct {
    tmp: testing.TmpDir,
    arena: std.heap.ArenaAllocator,

    fn init() Dir {
        return .{ .tmp = testing.tmpDir(.{}), .arena = .init(testing.allocator) };
    }
    fn deinit(d: *Dir) void {
        d.arena.deinit();
        d.tmp.cleanup();
    }
    fn path(d: *Dir, name: []const u8) ![]const u8 {
        const a = d.arena.allocator();
        return std.fs.path.join(a, &.{ try d.tmp.dir.realPathFileAlloc(testing.io, ".", a), name });
    }
};

test "all that a build and its children write is in one file, in the order in which they wrote it" {
    var d: Dir = .init();
    defer d.deinit();
    const path = try d.path("build.log");
    const ended = try output.into(d.arena.allocator(), testing.io, .{
        .argv = &.{ "/bin/sh", "-c", "echo one; echo two >&2; (echo three); /bin/sh -c 'echo four >&2'; exit 3" },
        .path = path,
    });
    try testing.expectEqual(std.process.Child.Term{ .exited = 3 }, ended.term);
    try testing.expectEqualStrings("one\ntwo\nthree\nfour\n", ended.text);
    try testing.expectEqualStrings(ended.text, try Io.Dir.cwd().readFileAlloc(testing.io, path, d.arena.allocator(), .unlimited));
    try testing.expect(ended.largest_mb != null);
}

/// A build that ends when the file `go` is there.
const Waiting = struct {
    d: *Dir,
    command: []const u8 = "while [ ! -e go ]; do sleep 0.02; done; echo gone",
    pid: std.atomic.Value(i64) = .init(0),
    together_mb: std.atomic.Value(u64) = .init(0),
    ended: ?output.Ended = null,

    fn run(w: *Waiting) void {
        const a = w.d.arena.allocator();
        w.ended = output.into(a, testing.io, .{
            .argv = &.{ "/bin/sh", "-c", w.command },
            .cwd = w.d.path(".") catch return,
            .path = w.d.path("build.log") catch return,
            .pid = &w.pid,
            .together_mb = &w.together_mb,
            .look_again = .fromMilliseconds(5),
        }) catch null;
    }
};

test "a build is known by its process while it runs, and what that holds can be asked" {
    var d: Dir = .init();
    defer d.deinit();
    var w: Waiting = .{ .d = &d };
    const thread = try std.Thread.spawn(.{}, Waiting.run, .{&w});
    const pid = pid: {
        // Whatever this finds, the build ends and the thread with it.
        defer {
            d.tmp.dir.writeFile(testing.io, .{ .sub_path = "go", .data = "" }) catch {};
            thread.join();
        }
        const waiting: give_up.Deadline = .start(give_up.floor_ms);
        while (waiting.on("the build's process")) : (testing.io.sleep(.fromMilliseconds(1), .awake) catch {}) {
            if (w.pid.load(.acquire) != 0) break;
        }
        const pid = w.pid.load(.acquire);
        var held: [1]u64 = undefined;
        _ = try phases.memory.now(testing.allocator, testing.io, &.{pid}, &held);
        break :pid pid;
    };
    try testing.expect(pid > 0);
    try testing.expectEqual(@as(i64, 0), w.pid.load(.acquire));
    try testing.expectEqualStrings("gone\n", w.ended.?.text);
}

/// Two programs of which the first has 32 MB until the file `go` is there: it has read them, and
/// nobody takes them from it before that.
const has_32_mb = "dd if=/dev/zero bs=33554432 count=1 2>/dev/null | (while [ ! -e go ]; do sleep 0.02; done; cat > /dev/null; echo gone)";

test "what a build takes of the host is what all of its processes hold together, and no one of them alone" {
    var d: Dir = .init();
    defer d.deinit();
    var w: Waiting = .{ .d = &d, .command = has_32_mb ++ " & " ++ has_32_mb ++ " & " ++ has_32_mb ++ " & wait" };
    const thread = try std.Thread.spawn(.{}, Waiting.run, .{&w});
    {
        defer {
            d.tmp.dir.writeFile(testing.io, .{ .sub_path = "go", .data = "" }) catch {};
            thread.join();
        }
        const waiting: give_up.Deadline = .start(give_up.floor_ms);
        while (waiting.on("three programs that have 32 MB each")) : (testing.io.sleep(.fromMilliseconds(1), .awake) catch {}) {
            if (w.together_mb.load(.acquire) >= 3 * 32) break;
        }
    }
    const ended = w.ended.?;
    try testing.expectEqualStrings("gone\ngone\ngone\n", ended.text);
    try testing.expect(ended.together_mb >= 3 * 32);
    try testing.expect(ended.largest_mb.? < 3 * 32);
}

const failed_head = "[3:10 AM ET] linux-arm64 library: FAILED after 3 min: exited with code 1. It wrote";
const failed_piece =
    \\[3:10 AM ET] linux-arm64 library: FAILED after 3 min: exited with code 1. It wrote (lines that follow: 3)
    \\linux-arm64 library: src/browser/root.zig:12:5: error: expected ';'
    \\linux-arm64 library:
    \\linux-arm64 library: Build Summary: 3/7 steps succeeded (1 failed)
    \\
;

test "a failed build's log is one piece: its head says how many lines follow, and each says whose it is" {
    const wrote = "src/browser/root.zig:12:5: error: expected ';'\n\nBuild Summary: 3/7 steps succeeded (1 failed)\n";
    const text = try output.piece(testing.allocator, failed_head, "linux-arm64 library:", wrote);
    defer testing.allocator.free(text);
    try testing.expectEqualStrings(failed_piece, text);
    const nothing = try output.piece(testing.allocator, failed_head, "linux-arm64 library:", "");
    defer testing.allocator.free(nothing);
    try testing.expectEqualStrings(failed_head ++ " (lines that follow: 0)\n", nothing);
}

/// What `Pieces` handed on, each piece apart.
const Handed = struct {
    a: std.mem.Allocator,
    pieces: std.ArrayList([]const u8) = .empty,

    pub fn piece(h: *Handed, text: []const u8) void {
        h.pieces.append(h.a, h.a.dupe(u8, text) catch @panic("OOM")) catch @panic("OOM");
    }
};

test "another host's lines are handed on one by one, and a failed build's log whole, however they arrive" {
    const before = "[3:09 AM ET] macos-x86_64 program: made in 21 min\n";
    const after = "[3:11 AM ET] macos-arm64: smoke: ran 42\n";
    const all = before ++ failed_piece ++ after;
    // In pieces of every size, so that each line and each number is once cut in two.
    for (1..all.len + 1) |size| {
        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena.deinit();
        var h: Handed = .{ .a = arena.allocator() };
        var p: output.Pieces = .{ .gpa = arena.allocator() };
        var at: usize = 0;
        while (at < all.len) : (at += size) try p.add(all[at..@min(at + size, all.len)], &h);
        try testing.expectEqual(@as(usize, 3), h.pieces.items.len);
        try testing.expectEqualStrings(before, h.pieces.items[0]);
        try testing.expectEqualStrings(failed_piece, h.pieces.items[1]);
        try testing.expectEqualStrings(after, h.pieces.items[2]);
        try p.end(&h);
        try testing.expectEqual(@as(usize, 3), h.pieces.items.len);
    }
}

test "what a lost connection cut off is handed on as far as it came" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var h: Handed = .{ .a = arena.allocator() };
    var p: output.Pieces = .{ .gpa = arena.allocator() };
    const cut = failed_piece[0 .. failed_piece.len - 20];
    try p.add(cut, &h);
    try testing.expectEqual(@as(usize, 0), h.pieces.items.len);
    try p.end(&h);
    try testing.expectEqual(@as(usize, 1), h.pieces.items.len);
    try testing.expectEqualStrings(cut ++ "\n", h.pieces.items[0]);
}

test "a command's two streams are handed on as they come, and its exit status answered" {
    var d: Dir = .init();
    defer d.deinit();
    const a = d.arena.allocator();
    try d.tmp.dir.writeFile(testing.io, .{ .sub_path = "piece", .data = failed_piece });
    var h: Handed = .{ .a = a };
    const term = try output.relay(testing.allocator, testing.io, &.{
        "/bin/sh", "-c", try std.fmt.allocPrint(a, "echo 'From https://example.invalid' >&2; cat '{s}'; printf 'no newline'; exit 7", .{try d.path("piece")}),
    }, &h);
    try testing.expectEqual(std.process.Child.Term{ .exited = 7 }, term);
    // The two streams are apart: each keeps its own order.
    var seen: [3]?usize = @splat(null);
    for (h.pieces.items, 0..) |p, i| {
        for ([_][]const u8{ "From https://example.invalid\n", failed_piece, "no newline\n" }, 0..) |want, w| if (std.mem.eql(u8, p, want)) {
            seen[w] = i;
        };
    }
    try testing.expectEqual(@as(usize, 3), h.pieces.items.len);
    try testing.expect(seen[0] != null and seen[1] != null and seen[2] != null);
    try testing.expect(seen[1].? < seen[2].?);
}
