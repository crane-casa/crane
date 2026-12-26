//! lint-code-points: a string of script's is read with infra.wtf8, not with
//! std.unicode, as a ratchet.
//!
//! Script's strings are 16-bit units, and any of them may be half of a
//! surrogate pair, which no UTF-8 can hold: Crane keeps a string as WTF-8.
//! `std.unicode.Utf8Iterator.nextCodepoint` is for text that is valid UTF-8,
//! and ends the process at such a half, a release build as well. So one line
//! of a page, `document.body.bgColor = '\ud800'`, closed the browser (GitHub
//! #1761). The other readers there answer an error, for which each caller had
//! an answer of its own: another direction, a length in bytes, a font family
//! that is not itself. `infra.wtf8.codePoints` gives the half as the code point
//! that it is and ends at no bytes; `codePointLength`, `firstCodePoints`,
//! `codeUnits`, `codeUnitLength` and `order` say what is mostly asked.
//!
//! What is flagged, in src/**/*.zig through std.zig.Tokenizer (so comments and
//! string literals never are): one of the names below read through a namespace
//! called `unicode` - `std.unicode.Utf8View`, `@import("std").unicode.utf8Decode`,
//! `unicode.Wtf8View` after `const unicode = std.unicode` - called or not, so an
//! alias of one is found where it is made.
//!
//! Exempt: a use with a `// utf-8: <why>` line directly above it. The text is
//! valid UTF-8 there whatever a page or a server does, or what is no UTF-8 is
//! exactly what is asked. Say why.
//!
//! Not scanned: src/infra/wtf8.zig, which is what reads instead;
//! src/webidl/codegen/, the build-time WebIDL generator; src/webidl/impls_tmp/,
//! codegen's stubs for hand merging, not built.
//!
//! A ratchet: tools/code_points_baseline.txt records how many uses each file
//! has, `path count`. One more fails; the baseline only goes down:
//!
//!   zig build lint-code-points                  (part of `zig build test`)
//!   zig build lint-code-points -- --list        every use, with its line
//!   zig build lint-code-points -- --update      record fewer

const std = @import("std");
const stdout_stream = @import("stdout_stream.zig");

/// The tree held to the rule.
const scanned_root = "src";

/// Files and directories of src/ that are not held to it, each with its reason
/// above.
const exempt_prefixes = [_][]const u8{
    "src/infra/wtf8.zig",
    "src/webidl/codegen/",
    "src/webidl/impls_tmp/",
};

/// std.unicode's readers of a text's characters.
const readers = [_][]const u8{
    "Utf8View",
    "Utf8Iterator",
    "Wtf8View",
    "Wtf8Iterator",
    "utf8Decode",
    "utf8Decode2",
    "utf8Decode3",
    "utf8Decode4",
    "wtf8Decode",
    "utf8CountCodepoints",
};

pub const baseline_path = "tools/code_points_baseline.txt";

/// The marker that exempts the uses on the line below it.
pub const marker = "// utf-8:";

/// Whether `path` (from the repo root, `/`-separated) is held to the rule.
pub fn isScanned(path: []const u8) bool {
    if (!std.mem.endsWith(u8, path, ".zig")) return false;
    if (!std.mem.startsWith(u8, path, scanned_root ++ "/")) return false;
    if (std.mem.indexOf(u8, path, ".zig-cache/") != null) return false;
    for (exempt_prefixes) |prefix| if (std.mem.startsWith(u8, path, prefix)) return false;
    return true;
}

/// One use of a reader: its 1-based line, its name (a part of the source), and
/// whether a marker line exempts it.
pub const Use = struct {
    line: usize,
    name: []const u8,
    marked: bool,
};

/// Every use of a reader in `source`.
pub fn uses(gpa: std.mem.Allocator, source: [:0]const u8) !std.ArrayList(Use) {
    var found: std.ArrayList(Use) = .empty;
    errdefer found.deinit(gpa);
    var tokenizer = std.zig.Tokenizer.init(source);
    // The two tokens before this one, the nearer last.
    var before: [2]std.zig.Token = @splat(.{ .tag = .eof, .loc = .{ .start = 0, .end = 0 } });
    var line: usize = 1;
    var counted: usize = 0;
    while (true) {
        const token = tokenizer.next();
        if (token.tag == .eof) break;
        defer before = .{ before[1], token };
        if (token.tag != .identifier or before[1].tag != .period or before[0].tag != .identifier) continue;
        if (!std.mem.eql(u8, source[before[0].loc.start..before[0].loc.end], "unicode")) continue;
        const name = source[token.loc.start..token.loc.end];
        const known = for (readers) |reader| {
            if (std.mem.eql(u8, reader, name)) break true;
        } else false;
        if (!known) continue;
        line += std.mem.count(u8, source[counted..token.loc.start], "\n");
        counted = token.loc.start;
        const line_start = if (std.mem.lastIndexOfScalar(u8, source[0..token.loc.start], '\n')) |nl| nl + 1 else 0;
        try found.append(gpa, .{ .line = line, .name = name, .marked = markedAbove(source, line_start) });
    }
    return found;
}

/// Whether the line before the one starting at `line_start` is a marker with a
/// reason.
fn markedAbove(source: []const u8, line_start: usize) bool {
    if (line_start == 0) return false;
    const above_end = line_start - 1;
    const above_start = if (std.mem.lastIndexOfScalar(u8, source[0..above_end], '\n')) |nl| nl + 1 else 0;
    const above = std.mem.trim(u8, source[above_start..above_end], " \t\r");
    if (!std.mem.startsWith(u8, above, marker)) return false;
    return std.mem.trim(u8, above[marker.len..], " \t").len > 0;
}

// ============================================================================
// The baseline
// ============================================================================

/// How many unmarked uses each file has.
pub const Counts = std.StringHashMapUnmanaged(u64);

pub fn parseBaseline(arena: std.mem.Allocator, text: []const u8) !Counts {
    var counts: Counts = .empty;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0 or line[0] == '#') continue;
        const last_space = std.mem.lastIndexOfScalar(u8, line, ' ') orelse return error.BadBaseline;
        const count = std.fmt.parseInt(u64, line[last_space + 1 ..], 10) catch return error.BadBaseline;
        try counts.put(arena, try arena.dupe(u8, line[0..last_space]), count);
    }
    return counts;
}

const header =
    \\# Uses in src/ of std.unicode's readers of characters, by file: path count
    \\# (tools/lint_code_points.zig). A string of script's may hold half of a surrogate
    \\# pair, at which Utf8Iterator.nextCodepoint ends the process, a release build as
    \\# well (GitHub #1761). Read it with infra.wtf8.codePoints. A ratchet -
    \\# `zig build lint-code-points`, part of `zig build test`, fails on one more in a
    \\# file; after taking some away, `zig build lint-code-points -- --update`. Never
    \\# raise it by hand.
    \\
;

fn lessThan(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

pub fn formatBaseline(arena: std.mem.Allocator, counts: *const Counts) ![]u8 {
    var keys: std.ArrayList([]const u8) = .empty;
    var it = counts.keyIterator();
    while (it.next()) |key| try keys.append(arena, key.*);
    std.mem.sort([]const u8, keys.items, {}, lessThan);
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(arena, header);
    for (keys.items) |key| try out.print(arena, "{s} {d}\n", .{ key, counts.get(key).? });
    return out.items;
}

/// The files of `current` that `baseline` lacks or records fewer uses of.
pub fn regressions(arena: std.mem.Allocator, baseline: *const Counts, current: *const Counts) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    var it = current.iterator();
    while (it.next()) |entry| if (entry.value_ptr.* > (baseline.get(entry.key_ptr.*) orelse 0)) try out.append(arena, entry.key_ptr.*);
    std.mem.sort([]const u8, out.items, {}, lessThan);
    return out.items;
}

fn total(counts: *const Counts) u64 {
    var sum: u64 = 0;
    var it = counts.valueIterator();
    while (it.next()) |count| sum += count.*;
    return sum;
}

// ============================================================================
// The tool
// ============================================================================

const Site = struct { path: []const u8, use: Use };

fn scan(arena: std.mem.Allocator, io: std.Io, dir: std.Io.Dir, current: *Counts, sites: *std.ArrayList(Site)) !usize {
    var marked: usize = 0;
    var root = try dir.openDir(io, scanned_root, .{ .iterate = true });
    defer root.close(io);
    var walker = try root.walk(arena);
    defer walker.deinit();
    while (try walker.next(io)) |entry| {
        if (entry.kind != .file) continue;
        const path = try std.fmt.allocPrint(arena, "{s}/{s}", .{ scanned_root, entry.path });
        std.mem.replaceScalar(u8, path, '\\', '/');
        if (!isScanned(path)) continue;
        const source = try dir.readFileAllocOptions(io, path, arena, .limited(64 << 20), .of(u8), 0);
        for ((try uses(arena, source)).items) |use| {
            if (use.marked) {
                marked += 1;
                continue;
            }
            const count = try current.getOrPut(arena, path);
            count.value_ptr.* = if (count.found_existing) count.value_ptr.* + 1 else 1;
            try sites.append(arena, .{ .path = path, .use = use });
        }
    }
    return marked;
}

fn usage() noreturn {
    std.debug.print("usage: lint_code_points [--update | --list]\n", .{});
    std.process.exit(2);
}

pub fn main(init: std.process.Init) !void {
    var arena_state = std.heap.ArenaAllocator.init(init.gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const io = init.io;

    var update = false;
    var list = false;
    var args = try init.minimal.args.iterateAllocator(arena);
    defer args.deinit();
    _ = args.next();
    while (args.next()) |arg| {
        if (std.mem.eql(u8, arg, "--update")) update = true else if (std.mem.eql(u8, arg, "--list")) list = true else usage();
    }

    const cwd = std.Io.Dir.cwd();
    var current: Counts = .empty;
    var sites: std.ArrayList(Site) = .empty;
    const marked = try scan(arena, io, cwd, &current, &sites);

    var stdout_buf: [4096]u8 = undefined;
    var stdout_writer = stdout_stream.writer(io, &stdout_buf);
    const out = &stdout_writer.interface;
    defer out.flush() catch {};

    if (list) {
        for (sites.items) |site| try out.print("{s}:{d}: std.unicode.{s}\n", .{ site.path, site.use.line, site.use.name });
        return;
    }

    const baseline_text: ?[]const u8 = cwd.readFileAlloc(io, baseline_path, arena, .limited(16 << 20)) catch |err| switch (err) {
        error.FileNotFound => null,
        else => return err,
    };
    var baseline = if (baseline_text) |text| try parseBaseline(arena, text) else Counts.empty;
    const worse = try regressions(arena, &baseline, &current);

    if (update) {
        // The first record takes what there is; after it, only fewer.
        if (baseline_text != null and worse.len > 0) {
            for (worse) |path| try out.print("lint-code-points: refusing to record {s} ({d} uses, {d} before)\n", .{ path, current.get(path).?, baseline.get(path) orelse 0 });
            try out.flush();
            std.process.exit(1);
        }
        try cwd.writeFile(io, .{ .sub_path = baseline_path, .data = try formatBaseline(arena, &current) });
        try out.print("lint-code-points: recorded {d} use(s) in {d} file(s) in {s}\n", .{ total(&current), current.count(), baseline_path });
        return;
    }

    if (worse.len > 0) {
        for (worse) |path| for (sites.items) |site| if (std.mem.eql(u8, site.path, path)) {
            try out.print("{s}:{d}: error: std.unicode.{s} reads a character - a string of script's may hold half of a surrogate pair, which is no UTF-8: read it with infra.wtf8.codePoints, or say in a line above why it cannot be one (`{s} <why>`)\n", .{ site.path, site.use.line, site.use.name, marker });
        };
        for (worse) |path| try out.print("\nlint-code-points: {s} has {d}, and {s} records {d}", .{ path, current.get(path).?, baseline_path, baseline.get(path) orelse 0 });
        try out.writeByte('\n');
        try out.flush();
        std.process.exit(1);
    }
    try out.print("lint-code-points: {d} use(s) of std.unicode's readers in {d} file(s) of src/, none above the baseline ({d}); {d} with a reason.\n", .{ total(&current), current.count(), total(&baseline), marked });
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
        try testing.expectEqualStrings(want.name, got.name);
        try testing.expectEqual(want.marked, got.marked);
    }
}

test "each reader is found in code, whatever the namespace was imported by; none in a comment or a string" {
    try expectUses(
        \\const std = @import("std");
        \\// std.unicode.Utf8View in a comment
        \\const text = "std.unicode.utf8Decode";
        \\fn f(s: []const u8) !void {
        \\    var it = std.unicode.Utf8Iterator{ .bytes = s, .i = 0 };
        \\    const view = try @import("std").unicode.Utf8View.init(s);
        \\    const point = std.unicode.utf8Decode(s) catch 0;
        \\}
        \\const unicode = std.unicode;
        \\const Alias = unicode.Wtf8View;
    , &.{
        .{ .line = 5, .name = "Utf8Iterator", .marked = false },
        .{ .line = 6, .name = "Utf8View", .marked = false },
        .{ .line = 7, .name = "utf8Decode", .marked = false },
        .{ .line = 10, .name = "Wtf8View", .marked = false },
    });
}

test "what is no reader of std.unicode's is free: a length, a validation, an encoder, another module's function" {
    try expectUses(
        \\const a = std.unicode.utf8ByteSequenceLength(byte);
        \\const b = std.unicode.utf8ValidateSlice(bytes);
        \\const c = std.unicode.wtf8Encode(point, &buffer);
        \\const d = encoding.utf8Decode(allocator, bytes);
        \\const e = infra.wtf8.codePoints(bytes);
        \\const Utf8View = struct {};
    , &.{});
}

test "a marker with a reason directly above exempts; an empty one, or one further up, does not" {
    try expectUses(
        \\    // utf-8: a table of our own, checked as it is compiled.
        \\    var a = std.unicode.Utf8View.initUnchecked(row).iterator();
        \\    // utf-8:
        \\    var b = std.unicode.Utf8View.initUnchecked(row).iterator();
        \\    // utf-8: too far
        \\
        \\    var c = std.unicode.Utf8View.initUnchecked(row).iterator();
    , &.{
        .{ .line = 2, .name = "Utf8View", .marked = true },
        .{ .line = 4, .name = "Utf8View", .marked = false },
        .{ .line = 7, .name = "Utf8View", .marked = false },
    });
}

test "the baseline: one more use in a file regresses, fewer or the same do not" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var baseline = try parseBaseline(arena, "# header\nsrc/a.zig 2\nsrc/b.zig 3\nsrc/gone.zig 1\n");
    var current: Counts = .empty;
    try current.put(arena, "src/a.zig", 3);
    try current.put(arena, "src/b.zig", 1);
    try current.put(arena, "src/new.zig", 1);
    const worse = try regressions(arena, &baseline, &current);
    try testing.expectEqual(@as(usize, 2), worse.len);
    try testing.expectEqualStrings("src/a.zig", worse[0]);
    try testing.expectEqualStrings("src/new.zig", worse[1]);
    var again = try parseBaseline(arena, try formatBaseline(arena, &current));
    try testing.expectEqual(@as(u64, 5), total(&again));
    try testing.expectError(error.BadBaseline, parseBaseline(arena, "src/a.zig\n"));
}

test "src/ is scanned, but for what reads instead, the generator, its stubs and caches" {
    try testing.expect(isScanned("src/dom/style/font_hints.zig"));
    try testing.expect(isScanned("src/infra/bytes.zig"));
    try testing.expect(!isScanned("src/infra/wtf8.zig"));
    try testing.expect(!isScanned("src/webidl/codegen/generator.zig"));
    try testing.expect(!isScanned("src/webidl/impls_tmp/Node.zig"));
    try testing.expect(!isScanned("tests/html/x_test.zig"));
    try testing.expect(!isScanned("src/.zig-cache/o/x.zig"));
    try testing.expect(!isScanned("src/notes.md"));
}
