//! lint-inline: a new `inline fn` says why it must be one (GitHub #1813).
//!
//! A call of an `inline fn` is no call: the compiler analyses the function's
//! body at each place that calls it, makes its code there and describes it to
//! a debugger there. It does so in a Debug build too, where nobody gains speed
//! by it, and in a function that is generic over an interface's members one
//! such call is thousands (docs/lessons/architecture-an-inline-function-is-
//! paid-for-at-every-call-of-a-debug-build.md). A function that is inline for
//! its speed alone is `fn f(...) callconv(hot) T` (src/base/invariant.zig):
//! inline in a release, a plain function in a Debug build.
//!
//! `inline fn` is for the rest: a function whose caller must know its result,
//! or an argument, at compile time; one whose answer decides what is compiled;
//! one that takes the caller's `@src()` or `@returnAddress()`. Such a one has
//! a line `// inline: <why>` among the comment lines directly above it.
//!
//! And so has one that stands in very many functions of a release, even for its
//! speed alone. With `callconv(hot)` it is a call in each of them until LLVM copies
//! it, and to the counted profile each is another function than the one that was
//! counted. One such change, in the read that nearly every impl begins with, took
//! the counts that fit from 97 to 73 percent (GitHub #2043), and nothing fails for
//! it: `zig build crane-release` says the figure ("percent of the counts").
//!
//! What is counted, for each file of src/: every `inline fn`, and every
//! function with `callconv(.@"inline")`, that has no such line (through
//! std.zig.Tokenizer: a comment or a string is none). Not scanned: the
//! generated layers of src/webidl/, and the two protocols, whose operations
//! are inline by their design and are counted by that word
//! (src/runtime/engine_protocol.zig, src/platform/protocol.zig).
//!
//! A ratchet: a file with more than tools/inline_baseline.txt has for it fails.
//! `-- --update` records lower counts and refuses a rise; `-- --list` prints
//! every place. `zig build check-inlined-calls` counts what the calls come to.
//!
//!   zig build lint-inline      (one of `zig build lints`)

const std = @import("std");
const stdout_stream = @import("stdout_stream.zig");
const Allocator = std.mem.Allocator;

const baseline_path = "tools/inline_baseline.txt";
const baseline_header =
    \\# `inline fn` without a reason, for each file of src/: `count path`
    \\# (tools/lint_inline.zig, GitHub #1813). A new one is `callconv(hot)`
    \\# (src/base/invariant.zig) when it is inline for its speed alone, and has a
    \\# line `// inline: <why>` directly above when it must be inline. A ratchet:
    \\# never edit it by hand. After making some plain, lower it with
    \\#   zig build lint-inline -- --update
    \\
;

/// The marker of a function that must be inline, in the comment above it.
pub const marker = "// inline:";

/// Whether `path` (from the repo root, `/`-separated) is held to the rule.
pub fn isScanned(path: []const u8) bool {
    if (!std.mem.startsWith(u8, path, "src/") or !std.mem.endsWith(u8, path, ".zig")) return false;
    for ([_][]const u8{ "src/runtime/engine_protocol.zig", "src/platform/protocol.zig" }) |protocol| if (std.mem.eql(u8, path, protocol)) return false;
    const webidl = "src/webidl/";
    if (!std.mem.startsWith(u8, path, webidl)) return true;
    const layer = std.mem.sliceTo(path[webidl.len..], '/');
    for ([_][]const u8{ "interfaces", "typedefs", "dictionaries", "callbacks", "mixins", "namespaces", "enums" }) |generated| if (std.mem.eql(u8, layer, generated)) return false;
    return true;
}

/// The 1-based lines of `source` that begin an inline function with no reason.
pub fn unexplained(gpa: Allocator, source: [:0]const u8) !std.ArrayList(usize) {
    var found: std.ArrayList(usize) = .empty;
    errdefer found.deinit(gpa);
    var tokenizer = std.zig.Tokenizer.init(source);
    // The last four tokens: `callconv` `(` `.` and the name; the last function's place.
    var last: [3]std.zig.Token.Tag = @splat(.eof);
    var function: ?usize = null;
    var line: usize = 1;
    var line_start: usize = 0;
    while (true) {
        const token = tokenizer.next();
        if (token.tag == .eof) return found;
        while (std.mem.indexOfScalarPos(u8, source[0..token.loc.start], line_start, '\n')) |end| {
            line += 1;
            line_start = end + 1;
        }
        if (token.tag == .keyword_fn) {
            function = line;
            if (last[2] == .keyword_inline and !explained(source, line_start)) try found.append(gpa, line);
        }
        const named = std.mem.eql(u8, source[token.loc.start..token.loc.end], "@\"inline\"");
        if (named and std.mem.eql(std.zig.Token.Tag, &last, &.{ .keyword_callconv, .l_paren, .period })) {
            // Its signature may have several lines: the reason stands above the first.
            const at = function orelse line;
            if (!explained(source, startOf(source, at)) and (found.items.len == 0 or found.items[found.items.len - 1] != at)) try found.append(gpa, at);
        }
        last = .{ last[1], last[2], token.tag };
    }
}

/// Where the 1-based `line` begins.
fn startOf(source: []const u8, line: usize) usize {
    var at: usize = 0;
    for (1..line) |_| at = (std.mem.indexOfScalarPos(u8, source, at, '\n') orelse return source.len) + 1;
    return at;
}

/// Whether one of the comment lines directly above the line at `line_start` is a marker
/// with a reason.
fn explained(source: []const u8, line_start: usize) bool {
    var start = line_start;
    while (start > 0) {
        const end = start - 1;
        start = if (std.mem.lastIndexOfScalar(u8, source[0..end], '\n')) |newline| newline + 1 else 0;
        const line = std.mem.trim(u8, source[start..end], " \t\r");
        if (!std.mem.startsWith(u8, line, "//")) return false;
        if (std.mem.startsWith(u8, line, marker) and std.mem.trim(u8, line[marker.len..], " \t").len > 0) return true;
    }
    return false;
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
    for (counts.keys(), counts.values()) |path, n| if (n > baseline.get(path) orelse 0) try over.append(arena, path);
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
            std.debug.print("usage: zig build lint-inline -- [--update | --list]\n", .{});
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
        const lines = try unexplained(arena, source);
        if (lines.items.len == 0) continue;
        total += lines.items.len;
        try counts.put(arena, path, lines.items.len);
        try places.put(arena, path, lines.items);
        if (list) for (lines.items) |line| try out.print("{s}:{d}\n", .{ path, line });
    }
    if (list) return out.flush();
    const text: ?[]const u8 = cwd.readFileAlloc(io, baseline_path, arena, .limited(1 << 20)) catch |err| if (err == error.FileNotFound) null else return err;
    const baseline = parseBaseline(arena, text orelse "") catch {
        std.debug.print("lint-inline: {s} is malformed: every line is `count path`, a path once and its count above 0\n", .{baseline_path});
        std.process.exit(1);
    };
    const result = try compare(arena, &counts, &baseline);
    if (result.over.len > 0 and !(update and text == null)) {
        for (result.over) |path| {
            const allowed = baseline.get(path) orelse 0;
            std.debug.print("{s}: {d} `inline fn` without a reason, and the baseline has {d}. They are at line", .{ path, counts.get(path).?, allowed });
            for (places.get(path).?, 0..) |line, i| std.debug.print("{s} {d}", .{ if (i == 0) "" else ",", line });
            std.debug.print("\n", .{});
        }
        std.debug.print(
            \\lint-inline: a function that is inline for its speed alone is `fn f(...) callconv(hot) T` (`const hot = invariant.hot;`,
            \\src/base/invariant.zig): inline in a release, plain in a Debug build. One that must be inline - its caller knows its
            \\result or an argument at compile time, or it takes the caller's @src() - says so directly above: "{s} <why>"
            \\One that very many functions of a release call says so too: as `hot` it makes each of them another function to the counted
            \\profile. After such a change look at what `zig build crane-release` says ("percent of the counts"): 90 and more, as before.
            \\
        , .{marker});
        std.process.exit(1);
    }
    if (update) {
        try cwd.writeFile(io, .{ .sub_path = baseline_path, .data = try formatBaseline(arena, &counts) });
        try out.print("lint-inline: {s}: {d} without a reason in {d} files\n", .{ baseline_path, total, counts.count() });
    } else {
        try out.print("lint-inline: {d} `inline fn` without a reason in {d} files, none above the baseline\n", .{ total, counts.count() });
        if (result.paid > 0) try out.print("lint-inline: {d} fewer than the baseline has: record it with `zig build lint-inline -- --update`\n", .{result.paid});
    }
    return out.flush();
}

const testing = std.testing;

test "an inline fn with no reason is found, one with a reason among the comment lines above it is not" {
    var found = try unexplained(testing.allocator,
        \\inline fn first() void {}
        \\/// What it does.
        \\// inline: the caller knows its answer at compile time
        \\pub inline fn second() bool {
        \\    return true;
        \\}
        \\// inline: said above its description
        \\/// What it does.
        \\inline fn third() void {}
        \\// inline:
        \\inline fn fourth() void {}
        \\// inline: of another function
        \\
        \\inline fn fifth() void {}
        \\// inline fn in a comment
        \\const text = "inline fn";
        \\fn sixth() void {
        \\    inline for (.{ 1, 2 }) |_| {}
        \\}
        \\noinline fn seventh() void {}
        \\fn eighth(
        \\    a: u8,
        \\) callconv(.@"inline") u8 {
        \\    return a;
        \\}
        \\// inline: takes @src()
        \\fn ninth() callconv(.@"inline") void {}
        \\const T = struct {
        \\    inline fn tenth() void {}
        \\};
        \\
    );
    defer found.deinit(testing.allocator);
    try testing.expectEqualSlices(usize, &.{ 1, 11, 14, 21, 29 }, found.items);
}

test "src/ is scanned, but for the generated layers and the protocols" {
    for ([_][]const u8{ "src/dom/refcount.zig", "src/webidl/impls/Element.zig", "src/webidl/root.zig", "src/runtime/engines/v8/young_nodes.zig" }) |path| try testing.expect(isScanned(path));
    for ([_][]const u8{ "src/webidl/interfaces/Element.zig", "src/webidl/enums/A.zig", "src/runtime/engine_protocol.zig", "src/platform/protocol.zig", "src/dom/AGENTS.md", "tests/dom/a_test.zig", "tools/lint_inline.zig" }) |path| try testing.expect(!isScanned(path));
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
