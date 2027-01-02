//! lint-sorts: the standard library's sorts with a buffer stay out of src/
//! (GitHub #302).
//!
//! `std.mem.sort` (std.sort.block) declares a 512-item buffer as `undefined`
//! before it looks at the list's length, and `std.mem.sortUnstable`
//! (std.sort.pdq) a stack of ranges: a safe build, which the release crane is,
//! fills both with 0xAA on every call, for a list of one item too
//! (docs/lessons/performance-std-mem-sort-fills-512-elements-of-t-on-every-call-in-releasesafe.md).
//! src/base/sorting.zig sorts a short list by insertion instead. A longer one
//! goes to src/base/long_sort.zig, one sort for all lists (GitHub #2005), or to
//! `std.sort.pdq` where equal items may come in any order: `sorting.stable`,
//! `sorting.unstable` and `sorting.unstableContext` answer what the standard
//! sorts do, so no site has a reason to call them itself.
//!
//! What is flagged, in src/**/*.zig through std.zig.Tokenizer (so comments and
//! string literals never are): the names below read through the namespace that
//! holds them - `std.mem.sort`, `@import("std").sort.block`, `mem.sortUnstable`
//! after `const mem = std.mem` - called or not, so an alias of one is found
//! where it is made. std.sort's other functions (insertion, heap, the searches,
//! asc and desc) have no buffer and are free to use.
//!
//! Not scanned:
//! - src/base/sorting.zig, which is what calls them;
//! - src/webidl/codegen/: the build-time WebIDL generator (`zig build codegen`),
//!   never called at run time;
//! - src/webidl/impls_tmp/: codegen's stubs for hand merging, not built.
//!
//! Not a ratchet: there is no baseline and no marker.
//!
//!   zig build lint-sorts      (part of `zig build test`)

const std = @import("std");
const stdout_stream = @import("stdout_stream.zig");

/// The tree held to the rule.
const scanned_root = "src";

/// Files and directories of src/ that are not held to it, each with its reason
/// above.
const exempt_prefixes = [_][]const u8{
    "src/base/sorting.zig",
    "src/webidl/codegen/",
    "src/webidl/impls_tmp/",
};

/// The sorts with a buffer, by the namespace that holds each.
const buffered = [_]struct { namespace: []const u8, names: []const []const u8 }{
    .{ .namespace = "mem", .names = &.{ "sort", "sortUnstable", "sortContext", "sortUnstableContext" } },
    .{ .namespace = "sort", .names = &.{ "block", "pdq", "pdqContext" } },
};

/// Whether `path` (from the repo root, `/`-separated) is held to the rule.
pub fn isScanned(path: []const u8) bool {
    if (!std.mem.endsWith(u8, path, ".zig")) return false;
    if (!std.mem.startsWith(u8, path, scanned_root ++ "/")) return false;
    if (std.mem.indexOf(u8, path, ".zig-cache/") != null) return false;
    for (exempt_prefixes) |prefix| if (std.mem.startsWith(u8, path, prefix)) return false;
    return true;
}

/// One use of a buffered sort: its 1-based line and column, and what it names
/// (a part of the source).
pub const Use = struct {
    line: usize,
    column: usize,
    name: []const u8,
};

/// Every use of a buffered sort in `source`.
pub fn uses(gpa: std.mem.Allocator, source: [:0]const u8) !std.ArrayList(Use) {
    var found: std.ArrayList(Use) = .empty;
    errdefer found.deinit(gpa);
    var tokenizer = std.zig.Tokenizer.init(source);
    // The identifier before the last `.`, while that `.` is the last token.
    var namespace: ?std.zig.Token = null;
    var previous: ?std.zig.Token = null;
    while (true) {
        const token = tokenizer.next();
        if (token.tag == .eof) break;
        defer previous = token;
        if (token.tag == .period) {
            namespace = if (previous) |before| (if (before.tag == .identifier) before else null) else null;
            continue;
        }
        defer namespace = null;
        if (token.tag != .identifier) continue;
        const holder = namespace orelse continue;
        if (!isBuffered(source[holder.loc.start..holder.loc.end], source[token.loc.start..token.loc.end])) continue;
        const line_start = if (std.mem.lastIndexOfScalar(u8, source[0..holder.loc.start], '\n')) |nl| nl + 1 else 0;
        try found.append(gpa, .{
            .line = std.mem.count(u8, source[0..line_start], "\n") + 1,
            .column = holder.loc.start - line_start + 1,
            .name = source[holder.loc.start..token.loc.end],
        });
    }
    return found;
}

fn isBuffered(namespace: []const u8, name: []const u8) bool {
    for (buffered) |group| {
        if (!std.mem.eql(u8, group.namespace, namespace)) continue;
        for (group.names) |one| if (std.mem.eql(u8, one, name)) return true;
    }
    return false;
}

/// Check every scanned file under `dir`'s src/; print each use to `out`. How
/// many there are.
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
        if (entry.kind != .file) continue;
        const path = try std.fmt.allocPrint(gpa, "{s}/{s}", .{ scanned_root, entry.path });
        defer gpa.free(path);
        std.mem.replaceScalar(u8, path, '\\', '/');
        if (!isScanned(path)) continue;
        const source = try dir.readFileAllocOptions(io, path, gpa, .limited(64 << 20), .of(u8), 0);
        defer gpa.free(source);
        var found = try uses(gpa, source);
        defer found.deinit(gpa);
        count += found.items.len;
        for (found.items) |use| {
            try out.print("{s}:{d}:{d}: error: {s} fills its buffer on every call of a safe build, whatever the list's length - use sorting.stable, sorting.unstable or sorting.unstableContext (src/base/sorting.zig), which answer the same\n", .{ path, use.line, use.column, use.name });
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
        try out.print("\nlint-sorts: {d} use(s) of a standard sort with a buffer in src/ (tools/lint_sorts.zig).\n", .{count});
        try out.flush();
        std.process.exit(1);
    }
    try out.print("lint-sorts: no use of a standard sort with a buffer in src/.\n", .{});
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

test "each buffered sort is found through its namespace, with its line and column" {
    try expectUses(
        \\const std = @import("std");
        \\fn f(items: []u32) void {
        \\    std.mem.sort(u32, items, {}, std.sort.asc(u32));
        \\    std.mem.sortUnstable(u32, items, {}, std.sort.desc(u32));
        \\    std.sort.block(u32, items, {}, std.sort.asc(u32));
        \\    std.sort.pdq(u32, items, {}, std.sort.asc(u32));
        \\    std.sort.pdqContext(0, items.len, Order{});
        \\}
    , &.{
        .{ .line = 3, .column = 9, .name = "mem.sort" },
        .{ .line = 4, .column = 9, .name = "mem.sortUnstable" },
        .{ .line = 5, .column = 9, .name = "sort.block" },
        .{ .line = 6, .column = 9, .name = "sort.pdq" },
        .{ .line = 7, .column = 9, .name = "sort.pdqContext" },
    });
}

test "an alias of a sort, or of the namespace it is in, is found" {
    try expectUses(
        \\const mem = std.mem;
        \\const order = std.sort.block;
        \\const a = @import("std").mem.sort;
        \\fn f(items: []u32) void {
        \\    mem.sort(u32, items, {}, less);
        \\}
    , &.{
        .{ .line = 2, .column = 19, .name = "sort.block" },
        .{ .line = 3, .column = 26, .name = "mem.sort" },
        .{ .line = 5, .column = 5, .name = "mem.sort" },
    });
}

test "the sorts and searches with no buffer, Crane's own, comments and strings are not found" {
    try expectUses(
        \\// std.mem.sort in a comment, std.sort.block too
        \\/// and in a doc comment: std.mem.sort
        \\const text = "std.mem.sort";
        \\fn f(items: []u32) void {
        \\    std.sort.insertion(u32, items, {}, std.sort.asc(u32));
        \\    std.sort.insertionContext(0, items.len, Order{});
        \\    std.sort.heap(u32, items, {}, std.sort.asc(u32));
        \\    _ = std.sort.isSorted(u32, items, {}, std.sort.asc(u32));
        \\    _ = std.sort.binarySearch(u32, items, 1, order);
        \\    sorting.stable(u32, items, {}, std.sort.asc(u32));
        \\    page.sort(u32, items);
        \\    list.block(items);
        \\    memory.sort(items);
        \\    _ = std.mem.order(u8, a, b);
        \\}
    , &.{});
}

test "src/ is scanned except the helper, the build-time generator and codegen's stubs" {
    try testing.expect(isScanned("src/dom/tree.zig"));
    try testing.expect(isScanned("src/platform/kit/html_layout/inline.zig"));
    try testing.expect(isScanned("src/webidl/impls/URLSearchParams.zig"));
    try testing.expect(isScanned("src/base/invariant.zig"));
    try testing.expect(!isScanned("src/base/sorting.zig"));
    try testing.expect(!isScanned("src/webidl/codegen/writer.zig"));
    try testing.expect(!isScanned("src/webidl/impls_tmp/EventTarget.zig"));
    try testing.expect(!isScanned("src/dom/notes.md"));
    try testing.expect(!isScanned("tools/lint_sorts.zig"));
    try testing.expect(!isScanned("tests/infra/sorting_test.zig"));
    try testing.expect(!isScanned("src/.zig-cache/o/x.zig"));
}

test "check names each use under src/ with its place, and skips the helper's" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const io = testing.io;
    try tmp.dir.createDirPath(io, "src/dom");
    try tmp.dir.createDirPath(io, "src/base");
    try tmp.dir.writeFile(io, .{ .sub_path = "src/dom/walk.zig", .data = "const std = @import(\"std\");\nfn f(items: []u8) void {\n    std.mem.sort(u8, items, {}, std.sort.asc(u8));\n}\n" });
    try tmp.dir.writeFile(io, .{ .sub_path = "src/base/sorting.zig", .data = "const block = std.sort.block;\n" });
    var buf: [4096]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    try testing.expectEqual(@as(usize, 1), try check(io, testing.allocator, tmp.dir, &w));
    const text = w.buffered();
    try testing.expect(std.mem.indexOf(u8, text, "src/dom/walk.zig:3:9: error: mem.sort fills its buffer on every call") != null);
    try testing.expect(std.mem.indexOf(u8, text, "sorting.zig:1") == null);
}
