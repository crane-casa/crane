//! lint-client-numbers: a number that a client says ends no browser (GitHub
//! #1860).
//!
//! A client of the DevTools protocol, of the MCP server or of WebDriver says
//! any number: `1e308` where a width is asked for. `@intFromFloat`, and
//! `@intCast` of an integer that is wider than what it becomes, end a safe
//! build at one that their type has no room for, and the release crane is one.
//! `std.math.lossyCast` stops at the type's ends instead, as Chrome's
//! `base::saturated_cast` does, and what must be refused is refused where it is
//! read: src/devtools/params.zig, src/webdriver/input.zig.
//!
//! What is flagged, in src/devtools/ and src/webdriver/ through
//! std.zig.Tokenizer (so comments and string literals never are):
//! - `@intFromFloat`, wherever it is;
//! - `@intCast` of what has a name `params` in it: a command's parameters;
//! - `parseFromValue` and `parseFromValueLeaky` outside of
//!   src/devtools/params.zig, whose readers hold an integer of the protocol to
//!   32 bits.
//!
//! Not a ratchet: there is no baseline and no marker.
//!
//!   zig build lint-client-numbers      (part of `zig build test`)

const std = @import("std");
const stdout_stream = @import("stdout_stream.zig");

/// The trees held to the rule.
const scanned_roots = [_][]const u8{ "src/devtools", "src/webdriver" };

/// What reads the parameters for all.
const reader = "src/devtools/params.zig";

pub const What = enum {
    from_float,
    cast_of_parameters,
    own_reading,

    fn text(self: What) []const u8 {
        return switch (self) {
            .from_float => "@intFromFloat ends the browser at a number that its type has no room for - use std.math.lossyCast",
            .cast_of_parameters => "@intCast of a client's parameter ends the browser at a number that its type has no room for - use std.math.lossyCast",
            .own_reading => "a command's parameters are read with src/devtools/params.zig, which holds an integer of the protocol to 32 bits",
        };
    }
};

/// One of them: its 1-based line and column.
pub const Use = struct { line: usize, column: usize, what: What };

/// Every one in `source`, the file at `path`.
pub fn uses(gpa: std.mem.Allocator, path: []const u8, source: [:0]const u8) !std.ArrayList(Use) {
    var found: std.ArrayList(Use) = .empty;
    errdefer found.deinit(gpa);
    const reads = std.mem.eql(u8, path, reader);
    var tokenizer = std.zig.Tokenizer.init(source);
    while (true) {
        const token = tokenizer.next();
        const what: What = switch (token.tag) {
            .eof => return found,
            .builtin => if (std.mem.eql(u8, textOf(source, token), "@intFromFloat"))
                .from_float
            else if (std.mem.eql(u8, textOf(source, token), "@intCast") and namesParameters(source, tokenizer))
                .cast_of_parameters
            else
                continue,
            .identifier => if (!reads and (std.mem.eql(u8, textOf(source, token), "parseFromValue") or std.mem.eql(u8, textOf(source, token), "parseFromValueLeaky"))) .own_reading else continue,
            else => continue,
        };
        const line_start = if (std.mem.lastIndexOfScalar(u8, source[0..token.loc.start], '\n')) |nl| nl + 1 else 0;
        try found.append(gpa, .{ .line = std.mem.count(u8, source[0..line_start], "\n") + 1, .column = token.loc.start - line_start + 1, .what = what });
    }
}

fn textOf(source: [:0]const u8, token: std.zig.Token) []const u8 {
    return source[token.loc.start..token.loc.end];
}

/// Whether the arguments of the builtin that `after` comes next to have the name `params` in them.
fn namesParameters(source: [:0]const u8, after: std.zig.Tokenizer) bool {
    var tokenizer = after;
    var depth: usize = 0;
    while (true) {
        const token = tokenizer.next();
        switch (token.tag) {
            .eof => return false,
            .l_paren => depth += 1,
            .r_paren => {
                depth -|= 1;
                if (depth == 0) return false;
            },
            .identifier => if (std.mem.eql(u8, textOf(source, token), "params")) return true,
            else => {},
        }
    }
}

/// Check every file under `dir`'s scanned trees; print each use to `out`. How
/// many there are.
pub fn check(io: std.Io, gpa: std.mem.Allocator, dir: std.Io.Dir, out: *std.Io.Writer) !usize {
    var count: usize = 0;
    for (scanned_roots) |scanned_root| {
        var root = dir.openDir(io, scanned_root, .{ .iterate = true }) catch |err| switch (err) {
            error.FileNotFound => continue,
            else => return err,
        };
        defer root.close(io);
        var walker = try root.walk(gpa);
        defer walker.deinit();
        while (try walker.next(io)) |entry| {
            if (entry.kind != .file or !std.mem.endsWith(u8, entry.path, ".zig")) continue;
            const path = try std.fmt.allocPrint(gpa, "{s}/{s}", .{ scanned_root, entry.path });
            defer gpa.free(path);
            std.mem.replaceScalar(u8, path, '\\', '/');
            const source = try dir.readFileAllocOptions(io, path, gpa, .limited(64 << 20), .of(u8), 0);
            defer gpa.free(source);
            var found = try uses(gpa, path, source);
            defer found.deinit(gpa);
            count += found.items.len;
            for (found.items) |use| try out.print("{s}:{d}:{d}: error: {s}\n", .{ path, use.line, use.column, use.what.text() });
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
        try out.print("\nlint-client-numbers: {d} number(s) of a client's that can end the browser (tools/lint_client_numbers.zig).\n", .{count});
        try out.flush();
        std.process.exit(1);
    }
    try out.print("lint-client-numbers: no number of a client's ends the browser in src/devtools/ and src/webdriver/.\n", .{});
}

// ============================================================================
// Tests
// ============================================================================

const testing = std.testing;

fn expectUses(path: []const u8, source: [:0]const u8, expected: []const Use) !void {
    var found = try uses(testing.allocator, path, source);
    defer found.deinit(testing.allocator);
    try testing.expectEqualSlices(Use, expected, found.items);
}

test "a conversion that ends the browser is found with its place" {
    try expectUses("src/devtools/domains/a.zig",
        \\const width: u32 = @intFromFloat(params.width);
        \\const height: u32 = @intCast(@max(params.height, 0));
        \\const from: usize = @intCast(if (params.from) |at| (at + 1) else 0);
        \\const P = std.json.parseFromValueLeaky(T, arena, value, .{});
    , &.{
        .{ .line = 1, .column = 20, .what = .from_float },
        .{ .line = 2, .column = 21, .what = .cast_of_parameters },
        .{ .line = 3, .column = 21, .what = .cast_of_parameters },
        .{ .line = 4, .column = 20, .what = .own_reading },
    });
}

test "what stops at the ends, a cast of what is no parameter, comments and strings are not found" {
    try expectUses("src/devtools/domains/a.zig",
        \\// @intFromFloat(params.width)
        \\const text = "@intCast(params.width)";
        \\const width = std.math.lossyCast(u32, params.width);
        \\const count: u32 = @intCast(list.len);
        \\const both = f(@intCast(at), params.width);
        \\const params = try params_reader.read(T, arena, value);
        \\const value = std.json.parseFromSliceLeaky(std.json.Value, arena, text, .{});
    , &.{});
    try expectUses(reader, "const params = try std.json.parseFromValueLeaky(T, arena, value, .{});", &.{});
}

test "check names each in both trees, and nowhere else" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const io = testing.io;
    for ([_][]const u8{ "src/devtools/domains", "src/webdriver", "src/html" }) |path| try tmp.dir.createDirPath(io, path);
    for ([_][]const u8{ "src/devtools/domains/a.zig", "src/webdriver/b.zig", "src/html/c.zig" }) |path| {
        try tmp.dir.writeFile(io, .{ .sub_path = path, .data = "\nconst a: u32 = @intFromFloat(b);\n" });
    }
    var buf: [4096]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    try testing.expectEqual(2, try check(io, testing.allocator, tmp.dir, &w));
    const text = w.buffered();
    try testing.expect(std.mem.indexOf(u8, text, "src/devtools/domains/a.zig:2:16: error: @intFromFloat ends the browser") != null);
    try testing.expect(std.mem.indexOf(u8, text, "src/webdriver/b.zig:2:16: error: ") != null);
    try testing.expect(std.mem.indexOf(u8, text, "src/html/") == null);
}
