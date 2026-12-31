//! lint-dropping: a list lets go of its items through src/base/dropping.zig
//! (GitHub #1124).
//!
//! std's `clearRetainingCapacity` and `shrinkRetainingCapacity` write 0xAA over
//! what they drop, in every safe build, the release crane among them. That is a
//! guard, and it stays. But they call `memset` for a list that is empty already
//! too, to write 0 bytes: nearly half of what the fill cost in a count of
//! Speedometer 3.1, in some ten places that empty a list before each use, once for
//! each element, box or line. `dropping.all` and `dropping.from` look first.
//!
//! Which place is hot is not to be seen in it. So every call of std's two is
//! counted, for each file of src/ (through std.zig.Tokenizer: a comment or a
//! string is none):
//! - in `counted`, the files where a count of cycles found such calls, none is
//!   allowed, and no baseline can allow one;
//! - in every other file a ratchet holds them: more than tools/dropping_baseline.txt
//!   has for it fails, and so does the first in a file that is not there. `-- --update`
//!   records lower counts and refuses a rise; `-- --list` prints every place.
//!
//! A method of that name of a type of Crane's own, or of a map, is counted with
//! them: the call does not say what it is of. `dropping.all` takes those too.
//!
//!   zig build lint-dropping      (one of `zig build lints`)

const std = @import("std");
const stdout_stream = @import("stdout_stream.zig");
const Allocator = std.mem.Allocator;

const baseline_path = "tools/dropping_baseline.txt";
const baseline_header =
    \\# Calls of `clearRetainingCapacity` and `shrinkRetainingCapacity`, for each file
    \\# of src/: `count path` (tools/lint_dropping.zig, GitHub #1124). A new one is
    \\# `dropping.all(&list)` or `dropping.from(&list, n)` (src/base/dropping.zig). A
    \\# ratchet: never edit it by hand. After changing some, lower it with
    \\#   zig build lint-dropping -- --update
    \\
;

/// Where a count of cycles found lists emptied that were empty: Speedometer 3.1,
/// all twenty tests, December 30, 2026. A place that a later count finds is added.
const counted = [_][]const u8{
    "src/css/declarations.zig",
    "src/dom/animations/effect_stack.zig",
    "src/dom/animations/registry.zig",
    "src/dom/canvas_drawing.zig",
    "src/dom/frame_timing.zig",
    "src/dom/layout_source.zig",
    "src/dom/shown_text.zig",
    "src/dom/style/element_style.zig",
    "src/dom/style/engine.zig",
    "src/html/parser/fast_fragment.zig",
    "src/html/parser/tree_builder.zig",
    "src/platform/kit/html_layout/block.zig",
    "src/platform/kit/html_layout/inline.zig",
    "src/platform/kit/html_layout/root.zig",
    "src/runtime/dead_storage.zig",
    "src/runtime/engines/v8/node_wrappers.zig",
};

/// The names that are counted, behind a `.` and before a `(`.
const names = [_][]const u8{ "clearRetainingCapacity", "shrinkRetainingCapacity" };

/// Whether `path` (from the repo root, `/`-separated) is held to the rule: all of
/// src/ but the helper, the build-time generator and its stubs.
pub fn isScanned(path: []const u8) bool {
    if (!std.mem.startsWith(u8, path, "src/") or !std.mem.endsWith(u8, path, ".zig")) return false;
    for ([_][]const u8{ "src/base/dropping.zig", "src/webidl/codegen/", "src/webidl/impls_tmp/" }) |not| if (std.mem.startsWith(u8, path, not)) return false;
    return true;
}

fn isCounted(path: []const u8) bool {
    for (counted) |one| if (std.mem.eql(u8, one, path)) return true;
    return false;
}

/// How many calls `path` may have.
fn allowedIn(path: []const u8, baseline: *const Counts) usize {
    return if (isCounted(path)) 0 else baseline.get(path) orelse 0;
}

/// The 1-based lines of `source` that call one of `names`, one for each call.
pub fn calls(gpa: Allocator, source: [:0]const u8) !std.ArrayList(usize) {
    var found: std.ArrayList(usize) = .empty;
    errdefer found.deinit(gpa);
    var tokenizer = std.zig.Tokenizer.init(source);
    var line: usize = 1;
    var line_start: usize = 0;
    // Whether the last token is one of the names, and the one before it a `.`.
    var named = false;
    var last: std.zig.Token.Tag = .eof;
    while (true) {
        const token = tokenizer.next();
        if (token.tag == .eof) return found;
        while (std.mem.indexOfScalarPos(u8, source[0..token.loc.start], line_start, '\n')) |end| {
            line += 1;
            line_start = end + 1;
        }
        if (named and token.tag == .l_paren) try found.append(gpa, line);
        named = false;
        if (token.tag == .identifier and last == .period) {
            for (names) |name| named = named or std.mem.eql(u8, name, source[token.loc.start..token.loc.end]);
        }
        last = token.tag;
    }
}

const Counts = std.array_hash_map.String(usize);

fn parseBaseline(arena: Allocator, text: []const u8) !Counts {
    var counts: Counts = .empty;
    var lines = std.mem.tokenizeScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (line[0] == '#') continue;
        const count, const path = std.mem.cutScalar(u8, line, ' ') orelse return error.Malformed;
        const n = std.fmt.parseInt(usize, count, 10) catch return error.Malformed;
        if (n == 0 or (try counts.getOrPut(arena, path)).found_existing) return error.Malformed;
        counts.getPtr(path).?.* = n;
    }
    return counts;
}

fn formatBaseline(arena: Allocator, counts: *Counts) ![]const u8 {
    const ByPath = struct {
        paths: []const []const u8,
        pub fn lessThan(self: @This(), a: usize, b: usize) bool {
            return std.mem.lessThan(u8, self.paths[a], self.paths[b]);
        }
    };
    counts.sort(ByPath{ .paths = counts.keys() });
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(arena, baseline_header);
    for (counts.keys(), counts.values()) |path, n| if (n > 0) try out.print(arena, "{d} {s}\n", .{ n, path });
    return out.items;
}

/// The files with more than the baseline has for them, and how many are left below it.
fn compare(arena: Allocator, counts: *const Counts, baseline: *const Counts) !struct { over: []const []const u8, paid: usize } {
    var over: std.ArrayList([]const u8) = .empty;
    var paid: usize = 0;
    for (counts.keys(), counts.values()) |path, n| if (n > allowedIn(path, baseline)) try over.append(arena, path);
    for (baseline.keys(), baseline.values()) |path, n| paid += n -| (counts.get(path) orelse 0);
    return .{ .over = over.items, .paid = paid };
}

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const io = init.io;
    var buffer: [4096]u8 = undefined;
    var stdout = stdout_stream.writer(io, &buffer);
    const out = &stdout.interface;
    var update = false;
    var list = false;
    var args = try init.minimal.args.iterateAllocator(arena);
    _ = args.next();
    while (args.next()) |a| {
        if (std.mem.eql(u8, a, "--update")) update = true else if (std.mem.eql(u8, a, "--list")) list = true else {
            std.debug.print("usage: zig build lint-dropping -- [--update | --list]\n", .{});
            std.process.exit(2);
        }
    }
    const cwd = std.Io.Dir.cwd();
    var counts: Counts = .empty;
    var places: std.array_hash_map.String([]const usize) = .empty;
    var total: usize = 0;
    var src = try cwd.openDir(io, "src", .{ .iterate = true });
    defer src.close(io);
    var walker = try src.walk(arena);
    while (try walker.next(io)) |entry| {
        if (entry.kind != .file) continue;
        const path = try std.fmt.allocPrint(arena, "src/{s}", .{entry.path});
        std.mem.replaceScalar(u8, path, '\\', '/');
        if (!isScanned(path)) continue;
        const source = try cwd.readFileAllocOptions(io, path, arena, .limited(64 << 20), .of(u8), 0);
        const lines = try calls(arena, source);
        if (lines.items.len == 0) continue;
        total += lines.items.len;
        try counts.put(arena, path, lines.items.len);
        try places.put(arena, path, lines.items);
        if (list) for (lines.items) |line| try out.print("{s}:{d}\n", .{ path, line });
    }
    if (list) return out.flush();
    const text: ?[]const u8 = cwd.readFileAlloc(io, baseline_path, arena, .limited(1 << 20)) catch |err| if (err == error.FileNotFound) null else return err;
    const baseline = parseBaseline(arena, text orelse "") catch {
        std.debug.print("lint-dropping: {s} is malformed: every line is `count path`, a path once and its count above 0\n", .{baseline_path});
        std.process.exit(1);
    };
    const result = try compare(arena, &counts, &baseline);
    if (result.over.len > 0 and !(update and text == null)) {
        for (result.over) |path| {
            const allowed = allowedIn(path, &baseline);
            std.debug.print("{s}: {d} calls of std's two, and {d} are allowed. They are at line", .{ path, counts.get(path).?, allowed });
            for (places.get(path).?, 0..) |line, i| std.debug.print("{s} {d}", .{ if (i == 0) "" else ",", line });
            std.debug.print("\n", .{});
        }
        std.debug.print(
            \\lint-dropping: `list.clearRetainingCapacity()` is `dropping.all(&list)` and `list.shrinkRetainingCapacity(n)` is
            \\`dropping.from(&list, n)` (`const dropping = @import("dropping");`, src/base/dropping.zig, which every module of src/ has).
            \\They do the same where there is something to drop, and nothing where there is not: std's own then call memset for 0 bytes.
            \\A map goes through `dropping.all` too, which asks it as before.
            \\
        , .{});
        std.process.exit(1);
    }
    if (update) {
        try cwd.writeFile(io, .{ .sub_path = baseline_path, .data = try formatBaseline(arena, &counts) });
        try out.print("lint-dropping: {s}: {d} calls in {d} files\n", .{ baseline_path, total, counts.count() });
    } else {
        try out.print("lint-dropping: {d} calls of std's two in {d} files, none above the baseline\n", .{ total, counts.count() });
        if (result.paid > 0) try out.print("lint-dropping: {d} fewer than the baseline has: record it with `zig build lint-dropping -- --update`\n", .{result.paid});
    }
    return out.flush();
}

const testing = std.testing;

test "a call of either is found, whatever it is of; a function's own name, a comment and a string are not" {
    var found = try calls(testing.allocator,
        \\fn f(self: *Self) void {
        \\    self.names.clearRetainingCapacity();
        \\    // self.names.clearRetainingCapacity();
        \\    self.names.shrinkRetainingCapacity(2);
        \\    if (a) self.x.clearRetainingCapacity() else self.y.clearRetainingCapacity();
        \\    dropping.all(&self.names);
        \\    const text = ".clearRetainingCapacity()";
        \\    self.names.clearAndFree(allocator);
        \\}
        \\pub fn clearRetainingCapacity(self: *Self) void {}
        \\
    );
    defer found.deinit(testing.allocator);
    try testing.expectEqualSlices(usize, &.{ 2, 4, 5, 5 }, found.items);
}

test "src/ is scanned, but for the helper and the build-time generator" {
    for ([_][]const u8{ "src/dom/refcount.zig", "src/webidl/impls/Element.zig", "src/base/sorting.zig" }) |path| try testing.expect(isScanned(path));
    for ([_][]const u8{ "src/base/dropping.zig", "src/webidl/codegen/writer.zig", "src/webidl/impls_tmp/A.zig", "src/dom/AGENTS.md", "tests/dom/a_test.zig", "tools/lint_dropping.zig" }) |path| try testing.expect(!isScanned(path));
}

test "a file that a count named may have none, whatever the baseline says" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var counts: Counts = .empty;
    try counts.put(arena, counted[0], 1);
    try counts.put(arena, "src/a.zig", 1);
    const result = try compare(arena, &counts, &counts);
    try testing.expectEqual(@as(usize, 1), result.over.len);
    try testing.expectEqualStrings(counted[0], result.over[0]);
}

test "the baseline: written in the paths' order, read back, a rise named and what is paid down counted" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var counts: Counts = .empty;
    try counts.put(arena, "src/b.zig", 2);
    try counts.put(arena, "src/a.zig", 7);
    const text = try formatBaseline(arena, &counts);
    try testing.expect(std.mem.endsWith(u8, text, "\n7 src/a.zig\n2 src/b.zig\n"));
    const read = try parseBaseline(arena, text);
    try testing.expectEqual(@as(?usize, 7), read.get("src/a.zig"));
    try testing.expectEqual(@as(usize, 0), (try compare(arena, &counts, &read)).over.len);
    try counts.put(arena, "src/a.zig", 5);
    try counts.put(arena, "src/b.zig", 3);
    try counts.put(arena, "src/new.zig", 1);
    const after = try compare(arena, &counts, &read);
    try testing.expectEqual(@as(usize, 2), after.over.len);
    try testing.expectEqualStrings("src/b.zig", after.over[0]);
    try testing.expectEqualStrings("src/new.zig", after.over[1]);
    try testing.expectEqual(@as(usize, 2), after.paid);
    for ([_][]const u8{ "7", "0 src/a.zig", "x src/a.zig", "1 src/a.zig\n2 src/a.zig" }) |bad| try testing.expectError(error.Malformed, parseBaseline(arena, bad));
}
