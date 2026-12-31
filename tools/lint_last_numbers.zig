//! lint-last-numbers: no float is held to the float of the largest number of a wide integer (GitHub #2321).
//!
//! `@floatFromInt(std.math.maxInt(i64))` as an f64 is 2^63: one more than an i64 holds, for an f64 has 53 bits and rounds up. So a clamp to it lets 2^63 through, and `@intFromFloat` behind it ends the process, a
//! release build as well. The same goes for u64, usize, isize and what is wider; the largest i32 and u32 are f64s as they are.
//!
//! What is flagged, in src/**/*.zig through std.zig.Tokenizer (so comments and string literals never are): `@floatFromInt(maxInt(T))` with such a T, however `maxInt` is reached. Half of it, `maxInt(i64) / 2`, is not.
//!
//! What to write: `std.math.lossyCast(i64, number)`, which gives the largest one for what is larger and 0 for what is no number, or a comparison with the power of two itself, `number >= 0x1p63`.
//!
//! Not a ratchet: there is no baseline and no marker.
//!
//!   zig build lint-last-numbers      (part of `zig build test`)

const std = @import("std");
const stdout_stream = @import("stdout_stream.zig");

/// The tree held to the rule.
const scanned_root = "src";

/// The integers whose largest number is no f64.
const wide = [_][]const u8{ "i64", "u64", "usize", "isize", "i128", "u128", "c_long", "c_ulong", "c_longlong", "c_ulonglong" };

pub const Use = struct {
    line: usize,
    column: usize,
    /// The integer, a part of the source.
    name: []const u8,
};

/// Every such number in `source`.
pub fn uses(gpa: std.mem.Allocator, source: [:0]const u8) !std.ArrayList(Use) {
    var found: std.ArrayList(Use) = .empty;
    errdefer found.deinit(gpa);
    var tokenizer = std.zig.Tokenizer.init(source);
    // How far `@floatFromInt ( <names and dots> maxInt ( T ) )` is read.
    var step: enum { none, builtin, open, path, max, inner, closed } = .none;
    var begin: usize = 0;
    var name: []const u8 = "";
    while (true) {
        const token = tokenizer.next();
        if (token.tag == .eof) break;
        const text = source[token.loc.start..token.loc.end];
        if (token.tag == .builtin and std.mem.eql(u8, text, "@floatFromInt")) {
            step = .builtin;
            begin = token.loc.start;
            continue;
        }
        step = switch (step) {
            .none => .none,
            .builtin => if (token.tag == .l_paren) .open else .none,
            .open, .path => if (token.tag == .identifier and std.mem.eql(u8, text, "maxInt")) .max else if (token.tag == .identifier or token.tag == .period) .path else .none,
            .max => if (token.tag == .l_paren) .inner else .none,
            .inner => if (token.tag == .identifier and isWide(text)) inner: {
                name = text;
                break :inner .inner;
            } else if (token.tag == .r_paren and name.len != 0) .closed else .none,
            .closed => closed: {
                if (token.tag == .r_paren) {
                    const line_start = if (std.mem.lastIndexOfScalar(u8, source[0..begin], '\n')) |newline| newline + 1 else 0;
                    try found.append(gpa, .{ .line = std.mem.count(u8, source[0..line_start], "\n") + 1, .column = begin - line_start + 1, .name = name });
                }
                break :closed .none;
            },
        };
        if (step == .none) name = "";
    }
    return found;
}

fn isWide(name: []const u8) bool {
    return for (wide) |one| {
        if (std.mem.eql(u8, one, name)) break true;
    } else false;
}

/// Check every file under `dir`'s src/; print each use to `out`. How many there are.
pub fn check(io: std.Io, gpa: std.mem.Allocator, dir: std.Io.Dir, out: *std.Io.Writer) !usize {
    var count: usize = 0;
    var root = dir.openDir(io, scanned_root, .{ .iterate = true }) catch |err| switch (err) {
        error.FileNotFound => return 0,
        else => return err,
    };
    defer root.close(io);
    var walker = try root.walk(gpa);
    defer walker.deinit();
    while (try walker.next(io)) |entry| {
        if (entry.kind != .file or !std.mem.endsWith(u8, entry.path, ".zig") or std.mem.indexOf(u8, entry.path, ".zig-cache") != null) continue;
        const source = try root.readFileAllocOptions(io, entry.path, gpa, .limited(64 << 20), .of(u8), 0);
        defer gpa.free(source);
        var found = try uses(gpa, source);
        defer found.deinit(gpa);
        count += found.items.len;
        for (found.items) |use| {
            try out.print("{s}/{s}:{d}:{d}: error: the f64 of the largest {s} is one more than it, and what is held to that does not fit: std.math.lossyCast({s}, number), or a comparison with the power of two\n", .{ scanned_root, entry.path, use.line, use.column, use.name, use.name });
        }
    }
    return count;
}

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    var stdout_buf: [4096]u8 = undefined;
    var stdout_writer = stdout_stream.writer(io, &stdout_buf);
    const out = &stdout_writer.interface;
    defer out.flush() catch {};
    const count = try check(io, init.gpa, std.Io.Dir.cwd(), out);
    if (count > 0) {
        try out.print("\nlint-last-numbers: {d} float(s) in src/ held to one more than an integer has (tools/lint_last_numbers.zig).\n", .{count});
        try out.flush();
        std.process.exit(1);
    }
    try out.print("lint-last-numbers: no float in src/ is held to one more than an integer has.\n", .{});
}

// ============================================================================
// Tests
// ============================================================================

const testing = std.testing;

fn expectUses(source: [:0]const u8, expected: []const Use) !void {
    var found = try uses(testing.allocator, source);
    defer found.deinit(testing.allocator);
    try testing.expectEqual(expected.len, found.items.len);
    for (expected, found.items) |want, got| {
        try testing.expectEqual(want.line, got.line);
        try testing.expectEqual(want.column, got.column);
        try testing.expectEqualStrings(want.name, got.name);
    }
}

test "the f64 of the largest number of a wide integer is found, however it is reached" {
    try expectUses(
        \\fn millis(ms: f64) i64 {
        \\    const limit: f64 = @floatFromInt(std.math.maxInt(i64));
        \\    if (ms > @as(f64, @floatFromInt(maxInt(u64)))) return 0;
        \\    return @intFromFloat(@min(ms, @as(f64, @floatFromInt(math.maxInt(usize)))));
        \\}
    , &.{
        .{ .line = 2, .column = 24, .name = "i64" },
        .{ .line = 3, .column = 23, .name = "u64" },
        .{ .line = 4, .column = 44, .name = "usize" },
    });
}

test "a half of it, a narrow integer's, the smallest one, comments and strings are not found" {
    try expectUses(
        \\// @floatFromInt(std.math.maxInt(i64)) in a comment
        \\const text = "@floatFromInt(std.math.maxInt(i64))";
        \\const half: f64 = @floatFromInt(std.math.maxInt(i64) / 2);
        \\const narrow: f64 = @floatFromInt(std.math.maxInt(u32));
        \\const least: f64 = @floatFromInt(std.math.minInt(i64));
        \\const least_of: f64 = @floatFromInt(@min(count, std.math.maxInt(u64)));
        \\const other: f64 = @floatFromInt(count);
        \\const whole = std.math.maxInt(i64);
    , &.{});
}

test "check names each under src/ with its place" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const io = testing.io;
    try tmp.dir.createDirPath(io, "src/dom");
    try tmp.dir.writeFile(io, .{ .sub_path = "src/dom/time.zig", .data = "const most: f64 = @floatFromInt(std.math.maxInt(i64));\n" });
    var buf: [4096]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    try testing.expectEqual(1, try check(io, testing.allocator, tmp.dir, &w));
    try testing.expect(std.mem.indexOf(u8, w.buffered(), "src/dom/time.zig:1:19: error: the f64 of the largest i64 is one more than it") != null);
}
