//! `perf_bench count`: the instructions a change adds or takes away, row by
//! row, between two consoles a lane built for itself - two COUNTING CONSOLES
//! (journal.zig `counting_console`, GitHub #805) or two release consoles,
//! never one of each. A lane runs it many times a day: it needs no quiet
//! host, it takes pages side by side, and it judges nothing. What a change
//! costs the crane that ships is the cost pair's to say (`perf_bench window`).
//!
//! A row is `moved` when no launch of one side retired as many instructions
//! as any launch of the other: every launch of the tip above every one of the
//! base, or below. A row whose sides overlap may still have changed; its two
//! spreads say how much of a change it could hide.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const testing = std.testing;

const journal = @import("journal.zig");
const engines = @import("engines.zig");
const stats = @import("stats.zig");

/// One console's launches of a row, by the instructions each retired.
pub const Side = struct {
    median: u64,
    least: u64,
    most: u64,
    launches: usize,

    /// How far apart its launches are, of the least.
    pub fn spread(s: Side) f64 {
        if (s.least == 0) return 0;
        return float(s.most - s.least) / float(s.least);
    }
};

pub const Row = struct {
    workload: []const u8,
    base: Side,
    tip: Side,

    pub fn ratio(r: Row) f64 {
        return float(r.tip.median) / float(@max(1, r.base.median));
    }

    pub fn moved(r: Row) bool {
        return r.tip.least > r.base.most or r.tip.most < r.base.least;
    }

    fn below(_: void, a: Row, b: Row) bool {
        if (a.ratio() != b.ratio()) return a.ratio() < b.ratio();
        return std.mem.lessThan(u8, a.workload, b.workload);
    }
};

fn float(n: u64) f64 {
    return @floatFromInt(n);
}

/// Every workload both consoles counted, the least ratio first.
pub fn rows(arena: Allocator, records: []const journal.Record) Allocator.Error![]const Row {
    const Counts = struct { base: std.ArrayList(u64) = .empty, tip: std.ArrayList(u64) = .empty };
    var by_workload: std.StringArrayHashMapUnmanaged(Counts) = .empty;
    for (records) |r| {
        if (r.status != .ok) continue;
        const n = r.instructions orelse continue;
        const entry = try by_workload.getOrPutValue(arena, r.workload, .{});
        switch (r.engine.name) {
            .crane_base => try entry.value_ptr.base.append(arena, n),
            .crane => try entry.value_ptr.tip.append(arena, n),
            else => {},
        }
    }
    var out: std.ArrayList(Row) = .empty;
    for (by_workload.keys(), by_workload.values()) |workload, counts| {
        const base = try sideOf(arena, counts.base.items) orelse continue;
        const tip = try sideOf(arena, counts.tip.items) orelse continue;
        try out.append(arena, .{ .workload = workload, .base = base, .tip = tip });
    }
    std.mem.sort(Row, out.items, {}, Row.below);
    return out.items;
}

fn sideOf(arena: Allocator, counts: []const u64) Allocator.Error!?Side {
    const median = try stats.medianU64(arena, counts) orelse return null;
    return .{ .median = median, .least = std.mem.min(u64, counts), .most = std.mem.max(u64, counts), .launches = counts.len };
}

/// The geometric mean of every row's ratio; null for no row.
pub fn geomean(arena: Allocator, all: []const Row) Allocator.Error!?f64 {
    const ratios = try arena.alloc(f64, all.len);
    for (all, ratios) |r, *x| x.* = r.ratio();
    return stats.geometricMean(ratios);
}

const heading = "row\tbase\ttip\ttip/base\tbase spread\ttip spread\tmoved\n";

/// Every row, tab-separated: <out>/count.tsv.
pub fn writeTsv(w: *Io.Writer, all: []const Row) Io.Writer.Error!void {
    try w.writeAll(heading);
    for (all) |r| try writeRow(w, r);
}

fn writeRow(w: *Io.Writer, r: Row) Io.Writer.Error!void {
    try w.print("{s}\t{d}\t{d}\t{d:.4}\t{d:.4}\t{d:.4}\t{s}\n", .{ r.workload, r.base.median, r.tip.median, r.ratio(), r.base.spread(), r.tip.spread(), if (r.moved()) "moved" else "-" });
}

/// The table a person reads: the suite's line, then the `most` moved rows at
/// each end (every moved row when they are no more).
pub fn writeTable(w: *Io.Writer, arena: Allocator, all: []const Row, most: usize) (Io.Writer.Error || Allocator.Error)!void {
    const mean = try geomean(arena, all) orelse return w.writeAll("count: no row both consoles counted\n");
    var changed: std.ArrayList(Row) = .empty;
    for (all) |r| if (r.moved()) try changed.append(arena, r);
    try w.print("count: {d} rows, instructions tip/base {d:.4} by their geometric mean; {d} rows moved\n", .{ all.len, mean, changed.items.len });
    if (changed.items.len == 0) return;
    try w.writeAll(heading);
    const items = changed.items;
    if (items.len <= 2 * most) {
        for (items) |r| try writeRow(w, r);
        return;
    }
    for (items[0..most]) |r| try writeRow(w, r);
    try w.print("... {d} more, all in count.tsv\n", .{items.len - 2 * most});
    for (items[items.len - most ..]) |r| try writeRow(w, r);
}

pub const PinTextError = error{ NoCommit, BadModes };

/// The pin of a console dir under `name`: its crane, as crane.modes and
/// BUILD_INFO say it was built.
pub fn pinText(arena: Allocator, name: engines.Name, dir: []const u8, modes: []const u8, build_info: []const u8, sha256: []const u8) (PinTextError || Allocator.Error)![]const u8 {
    const commit = token(build_info, "commit=") orelse return error.NoCommit;
    var optimize: ?[]const u8 = null;
    var target_cpu: ?[]const u8 = null;
    var lines = std.mem.tokenizeScalar(u8, modes, '\n');
    while (lines.next()) |line| {
        if (std.mem.startsWith(u8, line, "optimize=")) optimize = line;
        if (std.mem.startsWith(u8, line, "target_cpu=")) target_cpu = line;
    }
    const o = optimize orelse return error.BadModes;
    return std.fmt.allocPrint(arena, "name={t}\nversion={s}\ncommit={s}\nbuild={s}\n{s}\n{s}\nv8={s}\nbinary={s}/crane\nsha256={s}\n", .{
        name,
        commit[0..@min(10, commit.len)],
        commit,
        if (journal.isCountingConsole(o)) journal.counting_console else "release console",
        o,
        target_cpu orelse return error.BadModes,
        token(build_info, "v8=") orelse "unsaid",
        std.mem.trimEnd(u8, dir, "/"),
        sha256,
    });
}

/// `key`'s value among BUILD_INFO's words.
fn token(info: []const u8, key: []const u8) ?[]const u8 {
    var it = std.mem.tokenizeAny(u8, info, " \t\r\n");
    while (it.next()) |word| if (std.mem.cutPrefix(u8, word, key)) |v| if (v.len > 0) return v;
    return null;
}

fn sampleRecord(name: engines.Name, workload: []const u8, instructions: ?u64) journal.Record {
    return .{
        .format = "crane-perf/1",
        .round = 1,
        .time = "2026-12-22T00:00:00Z",
        .host = .{ .name = "linux-2", .os = "Linux", .arch = "x86_64", .cpu = "AMD", .cores = 32, .memory_bytes = 1 << 37 },
        .engine = .{ .name = name, .version = "a", .build = journal.counting_console, .binary = "crane", .binary_sha256 = "0", .flags = &.{} },
        .page = "workloads/a.html",
        .workload = workload,
        .kind = .timed,
        .run = 0,
        .status = .ok,
        .instructions = instructions,
    };
}

test "a row is moved when no launch of one side reaches the other's, and every row is in the mean" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var failed = sampleRecord(.crane, "dom.append", 9);
    failed.status = .timeout;
    const all = try rows(a, &.{
        // Less work, in every launch.
        sampleRecord(.crane_base, "dom.append", 1000),    sampleRecord(.crane, "dom.append", 800),
        sampleRecord(.crane_base, "dom.append", 1010),    sampleRecord(.crane, "dom.append", 810),
        sampleRecord(.crane_base, "dom.append", 1005),    sampleRecord(.crane, "dom.append", 805),
        failed,
        // Two levels, the medians on different ones: the sides overlap.
                                                  sampleRecord(.crane_base, "page.style", 100),
        sampleRecord(.crane, "page.style", 140),          sampleRecord(.crane_base, "page.style", 100),
        sampleRecord(.crane, "page.style", 140),          sampleRecord(.crane_base, "page.style", 140),
        sampleRecord(.crane, "page.style", 100),
        // One side alone, and a launch nothing counted.
                 sampleRecord(.crane, "only.tip", 7),
        sampleRecord(.crane_base, "never.counted", null), sampleRecord(.crane, "never.counted", null),
    });
    try testing.expectEqual(@as(usize, 2), all.len);
    try testing.expectEqualStrings("dom.append", all[0].workload);
    try testing.expectEqual(Side{ .median = 805, .least = 800, .most = 810, .launches = 3 }, all[0].tip);
    try testing.expect(all[0].moved());
    try testing.expectApproxEqAbs(@as(f64, 805.0 / 1005.0), all[0].ratio(), 1e-9);
    try testing.expectEqualStrings("page.style", all[1].workload);
    try testing.expect(!all[1].moved());
    try testing.expectApproxEqAbs(@as(f64, 0.4), all[1].base.spread(), 1e-9);
    try testing.expectApproxEqAbs(@sqrt(805.0 / 1005.0 * 1.4), (try geomean(a, all)).?, 1e-9);
}

test "the table names the rows that moved, both ends of a long list; the file has every row" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var many: [6]Row = undefined;
    for (&many, 0..) |*r, i| {
        const tip: u64 = 100 + 10 * (@as(u64, i) + 1);
        r.* = .{ .workload = try std.fmt.allocPrint(a, "row.{d}", .{i}), .base = .{ .median = 100, .least = 100, .most = 100, .launches = 1 }, .tip = .{ .median = tip, .least = tip, .most = tip, .launches = 1 } };
    }
    many[5].tip = many[5].base;
    var table: Io.Writer.Allocating = .init(a);
    try writeTable(&table.writer, a, &many, 2);
    const text = table.written();
    try testing.expect(std.mem.startsWith(u8, text, "count: 6 rows, instructions tip/base "));
    try testing.expect(std.mem.indexOf(u8, text, "; 5 rows moved\n") != null);
    for ([_][]const u8{ "row.0\t100\t110\t1.1000\t", "row.1\t", "... 1 more, all in count.tsv\n", "row.3\t", "row.4\t" }) |s| try testing.expect(std.mem.indexOf(u8, text, s) != null);
    try testing.expect(std.mem.indexOf(u8, text, "row.2\t") == null);
    try testing.expect(std.mem.indexOf(u8, text, "row.5\t") == null);
    var tsv: Io.Writer.Allocating = .init(a);
    try writeTsv(&tsv.writer, &many);
    try testing.expectEqual(@as(usize, 7), std.mem.count(u8, tsv.written(), "\n"));
    var none: Io.Writer.Allocating = .init(a);
    try writeTable(&none.writer, a, &.{}, 2);
    try testing.expectEqualStrings("count: no row both consoles counted\n", none.written());
}

test "a console dir's pin says which kind it is, and is read as one; without its commit there is none" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const release = "optimize=" ++ comptime engines.craneModes(.crane) ++ "\ntarget_cpu=x86_64+sse4_2\n";
    const counting = "optimize=" ++ engines.counting_modes_prefix ++ comptime engines.craneModes(.crane) ++ "\ntarget_cpu=x86_64+sse4_2\n";
    const sha = "6472fd2f6472fd2f6472fd2f6472fd2f6472fd2f6472fd2f6472fd2f6472fd2f";
    const info = "host=linux-2 kind=counting console v8=15.7.112.43 commit=635d7dfd6aabbcc\n";
    const base = try engines.parsePin(a, try pinText(a, .crane_base, "/bins/base/", counting, info, sha));
    try testing.expect(base.isCountingConsole());
    try testing.expectEqualStrings("/bins/base/crane", base.binary);
    try testing.expectEqualStrings("635d7dfd6a", base.version);
    try testing.expectEqualStrings("15.7.112.43", base.v8.?);
    const tip = try engines.parsePin(a, try pinText(a, .crane, "/bins/tip", release, "commit=95ad361b6 v8=15.7.112.43", sha));
    try testing.expect(!tip.isCountingConsole());
    try testing.expectError(error.PinCountingBesideRelease, engines.checkPinSet(&.{ base, tip }, .{}));
    try testing.expectError(error.NoCommit, pinText(a, .crane, "/bins/tip", release, "v8=15.7.112.43", sha));
    try testing.expectError(error.BadModes, pinText(a, .crane, "/bins/tip", "target_cpu=x86_64\n", info, sha));
}
