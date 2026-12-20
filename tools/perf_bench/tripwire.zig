//! The speed tripwire (GitHub #692; docs/performance.md, "The speed
//! tripwire"; the method of tmp/research/perf-method/final.md, agreed by
//! the research of 2026-12-20 and approved by the user).
//!
//! Instructions stay the gate: they are the one per-row figure steady enough
//! on a shared pool (about .5% between identical runs beside the builds,
//! against about 5.6% for cycles and wall time). But they cannot see code
//! that does fewer, slower instructions - cache and branch misses,
//! contention, allocation, faults, waiting - and two merged changes ran
//! 15-41% slower at the same or fewer instructions (match1, abort1). So in
//! the same job, on every row the instruction gate passes, cycles and wall
//! time are read against bars wide enough for the host's noise, and a row
//! over them TRIPS. A trip fails nothing by itself: it names the pages a
//! short drained window confirms (`perf_bench window --verdict=confirm`).
//!
//! The rule, per row, at `min_launches` or more a side:
//! - the statistic: Mann-Whitney U, the launch pairs (tip, base) with the
//!   tip not the slower (ties half), at most 1/7 of the pairs (7 of 49 at
//!   seven a side; Cliff's delta at least 5/7);
//! - code moved (the instructions' medians changed more than 1%): cycles
//!   over 1.05 on a quiet host, 1.10 beside the builds - a change that moves
//!   code moves its layout too, so its row's own history does not apply;
//! - work unchanged: cycles over the row's own fence (fences.zig: Q3 + 3 IQR
//!   of its history, between the floor and the cap of the regime);
//! - wall time, on a row whose base sample is `wall_min_base_ms` or more
//!   (the page clock ticks every 125 us: one tick is 5% at 2.5 ms): over its
//!   own wall fence, in both tiers, as the replay that agreed the rule read
//!   it;
//! - the suite: the 10%-trimmed geometric mean of the rows' cycles ratios
//!   over `suite_bar_job` (a whole-suite pass: `suite_min_rows` rows or
//!   more) - which sends every page to the confirm.
//! Engine-free and file-free.

const std = @import("std");
const Allocator = std.mem.Allocator;
const fences = @import("fences.zig");

pub const Regime = fences.Regime;
pub const Figure = fences.Figure;

/// A row is read with this many ok launches a side or more.
pub const min_launches = 5;
/// The share of launch pairs the tip may be the faster in (U / (n m)).
pub const u_share_num = 1;
pub const u_share_den = 7;
/// Instructions moved by more than this: the code-moved tier.
pub const code_moved = 0.01;
/// Wall time is read only on rows whose base sample is this long or more.
pub const wall_min_base_ms = 2.5;
/// The suite: the share trimmed at each end, and the bars.
pub const suite_trim = 0.10;
pub const suite_bar_job = 1.015;
pub const suite_bar_daily = 1.01;
/// A pass is a suite with this many rows or more (the research's whole-suite
/// windows).
pub const suite_min_rows = 50;

/// The code-moved tier's cycles bar, as an excess over 1.
pub fn movedBar(r: Regime) f64 {
    return switch (r) {
        .quiet => 0.05,
        .loaded => 0.10,
    };
}

/// U: the launch pairs in which the tip is not the slower (ties count a
/// half), doubled so that it is a whole number; and the pairs.
pub const U = struct {
    twice: u64,
    pairs: u64,

    pub fn value(u: U) f64 {
        return @as(f64, @floatFromInt(u.twice)) / 2;
    }

    /// At most 1/7 of the pairs: 2U * 7 <= 2 * pairs.
    pub fn ordered(u: U) bool {
        return u.pairs > 0 and u.twice * u_share_den <= 2 * u.pairs * u_share_num;
    }
};

pub fn mannWhitney(tip: []const f64, base: []const f64) U {
    var twice: u64 = 0;
    for (tip) |t| for (base) |b| {
        if (t < b) twice += 2 else if (t == b) twice += 1;
    };
    return .{ .twice = twice, .pairs = @as(u64, tip.len) * base.len };
}

/// What one row gives the tripwire.
pub const RowStats = struct {
    workload: []const u8,
    page: []const u8,
    n_tip: usize,
    n_base: usize,
    /// The tip's median over the base's; null where a side has none.
    instructions: ?f64,
    cycles: ?f64,
    wall: ?f64,
    u_cycles: U,
    u_wall: U,
    /// The base's median sample, ms.
    base_wall_ms: ?f64,
    /// Whether the instruction gate passed it (the cost verdict: not over,
    /// or cleared).
    gate_passed: bool,
};

pub const Tier = enum {
    /// Instructions moved more than 1%: the fixed bar.
    moved,
    /// Work unchanged: the row's own fence.
    fence,
};

/// Why a row tripped, on one figure.
pub const Trip = struct {
    figure: Figure,
    tier: Tier,
    ratio: f64,
    /// The threshold it read over (1 + excess).
    threshold: f64,
    u: U,
    /// The fence's samples (`fence` tier): under fences.min_samples, the cap.
    samples: usize = 0,
};

/// Why a row was not read.
pub const Skip = enum { gate_failed, few_launches, no_instructions, no_cycles };

pub const RowVerdict = union(enum) {
    skipped: Skip,
    within,
    /// One trip a figure at most: cycles first.
    tripped: struct { cycles: ?Trip, wall: ?Trip },
};

/// The tripwire's verdict on one row.
pub fn judgeRow(gpa: Allocator, s: RowStats, regime: Regime, store: *const fences.Store) Allocator.Error!RowVerdict {
    if (!s.gate_passed) return .{ .skipped = .gate_failed };
    if (s.n_tip < min_launches or s.n_base < min_launches) return .{ .skipped = .few_launches };
    const instr = s.instructions orelse return .{ .skipped = .no_instructions };
    const cyc = s.cycles orelse return .{ .skipped = .no_cycles };
    const moved = @abs(instr - 1) > code_moved;
    var cycles_trip: ?Trip = null;
    if (s.u_cycles.ordered()) {
        if (moved) {
            const bar = 1 + movedBar(regime);
            if (cyc > bar) cycles_trip = .{ .figure = .cycles, .tier = .moved, .ratio = cyc, .threshold = bar, .u = s.u_cycles };
        } else {
            const f = try store.fence(gpa, .{ .regime = regime, .figure = .cycles, .workload = s.workload });
            if (cyc > 1 + f.excess) cycles_trip = .{ .figure = .cycles, .tier = .fence, .ratio = cyc, .threshold = 1 + f.excess, .u = s.u_cycles, .samples = f.samples };
        }
    }
    var wall_trip: ?Trip = null;
    if (s.wall) |w| if (s.base_wall_ms) |b| if (b >= wall_min_base_ms and s.u_wall.ordered()) {
        const f = try store.fence(gpa, .{ .regime = regime, .figure = .wall, .workload = s.workload });
        if (w > 1 + f.excess) wall_trip = .{ .figure = .wall, .tier = if (moved) .moved else .fence, .ratio = w, .threshold = 1 + f.excess, .u = s.u_wall, .samples = f.samples };
    };
    if (cycles_trip == null and wall_trip == null) return .within;
    return .{ .tripped = .{ .cycles = cycles_trip, .wall = wall_trip } };
}

/// The trimmed geometric mean of `ratios`: `trim` of them dropped at each
/// end (rounded down), the rest's geometric mean. Null for none.
pub fn trimmedGeomean(gpa: Allocator, ratios: []const f64, trim: f64) Allocator.Error!?f64 {
    var kept: std.ArrayList(f64) = .empty;
    defer kept.deinit(gpa);
    for (ratios) |r| if (r > 0 and std.math.isFinite(r)) try kept.append(gpa, r);
    if (kept.items.len == 0) return null;
    std.mem.sort(f64, kept.items, {}, std.sort.asc(f64));
    const k: usize = @intFromFloat(@floor(@as(f64, @floatFromInt(kept.items.len)) * trim));
    const mid = kept.items[k .. kept.items.len - k];
    if (mid.len == 0) return null;
    var sum: f64 = 0;
    for (mid) |r| sum += @log(r);
    return @exp(sum / @as(f64, @floatFromInt(mid.len)));
}

/// The suite's reading: the trimmed cycles geomean of every row with cycles
/// on both sides, and whether it is a suite at all.
pub const Suite = struct {
    geomean: ?f64,
    rows: usize,
    tripped: bool,

    pub fn read(s: Suite) bool {
        return s.rows >= suite_min_rows and s.geomean != null;
    }
};

pub fn suiteOf(gpa: Allocator, stats: []const RowStats, bar: f64) Allocator.Error!Suite {
    var ratios: std.ArrayList(f64) = .empty;
    defer ratios.deinit(gpa);
    for (stats) |s| if (s.cycles) |c| try ratios.append(gpa, c);
    const g = try trimmedGeomean(gpa, ratios.items, suite_trim);
    const out: Suite = .{ .geomean = g, .rows = ratios.items.len, .tripped = false };
    return .{ .geomean = g, .rows = out.rows, .tripped = out.read() and g.? > bar };
}

/// A pass's tripwire: each row's verdict, the suite, and the pages to
/// confirm.
pub const Result = struct {
    rows: []const RowStats,
    verdicts: []const RowVerdict,
    suite: Suite,
    /// The pages of the tripped rows, once each, in the pass's order - or,
    /// when the suite tripped, every page of the pass.
    pages: []const []const u8,

    pub fn trippedRows(r: Result) usize {
        var n: usize = 0;
        for (r.verdicts) |v| if (v == .tripped) {
            n += 1;
        };
        return n;
    }

    pub fn tripped(r: Result) bool {
        return r.trippedRows() > 0 or r.suite.tripped;
    }
};

pub fn judge(arena: Allocator, stats: []const RowStats, regime: Regime, store: *const fences.Store, suite_bar: f64) Allocator.Error!Result {
    const verdicts = try arena.alloc(RowVerdict, stats.len);
    for (stats, verdicts) |s, *v| v.* = try judgeRow(arena, s, regime, store);
    const suite = try suiteOf(arena, stats, suite_bar);
    var pages: std.ArrayList([]const u8) = .empty;
    for (stats, verdicts) |s, v| {
        if (v != .tripped and !(suite.tripped and s.cycles != null)) continue;
        for (pages.items) |p| {
            if (std.mem.eql(u8, p, s.page)) break;
        } else try pages.append(arena, s.page);
    }
    return .{ .rows = stats, .verdicts = verdicts, .suite = suite, .pages = pages.items };
}

// ---------------------------------------------------------------------------

const testing = std.testing;

fn sevens(comptime base: f64, comptime step: f64) [7]f64 {
    var out: [7]f64 = undefined;
    for (&out, 0..) |*o, i| o.* = base + step * @as(f64, @floatFromInt(i));
    return out;
}

test "U: the pairs in which the tip is not the slower, ties a half; ordered at most 7 of 49" {
    const base = sevens(100, 1); // 100..106
    // The tip slower in every pair.
    const slow = sevens(110, 1);
    const none = mannWhitney(&slow, &base);
    try testing.expectEqual(@as(f64, 0), none.value());
    try testing.expectEqual(@as(u64, 49), none.pairs);
    try testing.expect(none.ordered());
    // Exactly 7 pairs with the tip faster: tip 99 once, the rest slower.
    const seven = [_]f64{ 99.5, 110, 111, 112, 113, 114, 115 };
    try testing.expectEqual(@as(f64, 7), mannWhitney(&seven, &base).value());
    try testing.expect(mannWhitney(&seven, &base).ordered());
    // 7.5: one tie more - not ordered.
    const tie = [_]f64{ 99.5, 106, 111, 112, 113, 114, 115 };
    try testing.expectEqual(@as(f64, 7.5), mannWhitney(&tie, &base).value());
    try testing.expect(!mannWhitney(&tie, &base).ordered());
    // 8 pairs: not ordered.
    const eight = [_]f64{ 99.5, 105.5, 111, 112, 113, 114, 115 };
    try testing.expectEqual(@as(f64, 8), mannWhitney(&eight, &base).value());
    try testing.expect(!mannWhitney(&eight, &base).ordered());
    // Five a side: at most 25/7, so 3.5 is ordered and 4 is not.
    const b5 = [_]f64{ 10, 11, 12, 13, 14 };
    try testing.expectEqual(@as(f64, 3), mannWhitney(&[_]f64{ 11.5, 20, 21, 22, 23 }, &b5).value());
    try testing.expect(mannWhitney(&[_]f64{ 11.5, 20, 21, 22, 23 }, &b5).ordered());
    try testing.expectEqual(@as(f64, 4), mannWhitney(&[_]f64{ 10.5, 20, 21, 22, 23 }, &b5).value());
    try testing.expect(!mannWhitney(&[_]f64{ 10.5, 20, 21, 22, 23 }, &b5).ordered());
}

fn statsOf(workload: []const u8, instr: f64, cycles: f64, wall: f64, u_twice: u64, base_ms: f64) RowStats {
    return .{
        .workload = workload,
        .page = "workloads/p.html",
        .n_tip = 7,
        .n_base = 7,
        .instructions = instr,
        .cycles = cycles,
        .wall = wall,
        .u_cycles = .{ .twice = u_twice, .pairs = 49 },
        .u_wall = .{ .twice = u_twice, .pairs = 49 },
        .base_wall_ms = base_ms,
        .gate_passed = true,
    };
}

fn historyStore(a: Allocator, regime: Regime, figure: Figure, workload: []const u8, samples: []const f64) !fences.Store {
    var s: fences.Store = .{};
    for (samples, 0..) |v, i| {
        const id = try std.fmt.allocPrint(a, "w{d}", .{i});
        try fences.update(a, &s, .{ .id = id, .regime = regime, .samples = &.{.{ .figure = figure, .workload = workload, .value = v }} });
    }
    return s;
}

test "code moved: cycles over 1.05 on a quiet host, 1.10 beside the builds, with the launches ordered" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const empty: fences.Store = .{};
    // match1's dom.matches: instructions 0.938, cycles 1.227.
    const m = statsOf("dom.matches", 0.938, 1.227, 1.0, 0, 0.5);
    const v = try judgeRow(a, m, .loaded, &empty);
    try testing.expectEqual(Tier.moved, v.tripped.cycles.?.tier);
    try testing.expectApproxEqAbs(@as(f64, 1.10), v.tripped.cycles.?.threshold, 1e-12);
    // 1.08 with instructions moved: trips quiet, not beside the builds.
    const r = statsOf("dom.x", 1.02, 1.08, 1.0, 0, 0.5);
    try testing.expect((try judgeRow(a, r, .quiet, &empty)) == .tripped);
    try testing.expect((try judgeRow(a, r, .loaded, &empty)) == .within);
    // Just under the bar.
    try testing.expect((try judgeRow(a, statsOf("dom.x", 1.02, 1.049, 1.0, 0, 0.5), .quiet, &empty)) == .within);
    // Launches not ordered (U 8 of 49): no trip, however far.
    try testing.expect((try judgeRow(a, statsOf("dom.x", 1.02, 1.5, 1.0, 16, 0.5), .quiet, &empty)) == .within);
    // Instructions moved under 1%: not moved - the fence tier (here the cap).
    const edge = try judgeRow(a, statsOf("dom.x", 1.0099, 1.08, 1.0, 0, 0.5), .quiet, &empty);
    try testing.expect(edge == .within);
}

test "work unchanged: cycles over the row's own fence, never under the floor nor over the cap; a row with no history reads the cap" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // A steady history: the floor (1.05 quiet, 1.10 loaded).
    const steady = try historyStore(a, .quiet, .cycles, "dom.a", &.{ 0.001, 0.002, 0.003, 0.001, 0.002, 0.003, 0.001, 0.002 });
    try testing.expect((try judgeRow(a, statsOf("dom.a", 1.0, 1.06, 1.0, 0, 0.5), .quiet, &steady)) == .tripped);
    try testing.expect((try judgeRow(a, statsOf("dom.a", 1.0, 1.04, 1.0, 0, 0.5), .quiet, &steady)) == .within);
    // A noisy history: its fence, 1.0 + .06.
    const noisy = try historyStore(a, .quiet, .cycles, "dom.b", &.{ 0.02, 0.02, 0.02, 0.025, 0.025, 0.03, 0.03, 0.03, 0.02 });
    const v = try judgeRow(a, statsOf("dom.b", 1.0, 1.065, 1.0, 0, 0.5), .quiet, &noisy);
    try testing.expectApproxEqAbs(@as(f64, 1.06), v.tripped.cycles.?.threshold, 1e-9);
    try testing.expectEqual(@as(usize, 9), v.tripped.cycles.?.samples);
    try testing.expect((try judgeRow(a, statsOf("dom.b", 1.0, 1.055, 1.0, 0, 0.5), .quiet, &noisy)) == .within);
    // A history between floor and cap beside the builds: its fence, Q3 .0625
    // + 3 x IQR .035 = .1675.
    const between = try historyStore(a, .loaded, .cycles, "dom.d", &.{ 0.01, 0.02, 0.03, 0.04, 0.05, 0.06, 0.07, 0.30 });
    try testing.expect((try judgeRow(a, statsOf("dom.d", 1.0, 1.16, 1.0, 0, 0.5), .loaded, &between)) == .within);
    try testing.expect((try judgeRow(a, statsOf("dom.d", 1.0, 1.17, 1.0, 0, 0.5), .loaded, &between)) == .tripped);
    // A very noisy history: the cap (1.15 quiet, 1.20 loaded).
    const wild = try historyStore(a, .loaded, .cycles, "dom.c", &.{ 0, 0, 0, 0, 0.3, 0.3, 0.3, 0.3 });
    try testing.expect((try judgeRow(a, statsOf("dom.c", 1.0, 1.19, 1.0, 0, 0.5), .loaded, &wild)) == .within);
    try testing.expect((try judgeRow(a, statsOf("dom.c", 1.0, 1.21, 1.0, 0, 0.5), .loaded, &wild)) == .tripped);
    // A new row (no line, or seven samples): the cap.
    const empty: fences.Store = .{};
    try testing.expect((try judgeRow(a, statsOf("dom.new", 1.0, 1.14, 1.0, 0, 0.5), .quiet, &empty)) == .within);
    const nv = try judgeRow(a, statsOf("dom.new", 1.0, 1.16, 1.0, 0, 0.5), .quiet, &empty);
    try testing.expectApproxEqAbs(@as(f64, 1.15), nv.tripped.cycles.?.threshold, 1e-12);
    try testing.expectEqual(@as(usize, 0), nv.tripped.cycles.?.samples);
    // The regime's history only: a quiet history does not set a loaded fence.
    try testing.expect((try judgeRow(a, statsOf("dom.a", 1.0, 1.12, 1.0, 0, 0.5), .loaded, &steady)) == .within);
}

test "wall time: read only where the base sample is 2.5 ms or more, against its own fence" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const empty: fences.Store = .{};
    // abort1's agent rows: identical instructions, cycles 1.01, wall 1.25.
    const slow = statsOf("query.agent-by-role-large", 1.0, 1.01, 1.25, 0, 12.0);
    const v = try judgeRow(a, slow, .loaded, &empty);
    try testing.expectEqual(@as(?Trip, null), v.tripped.cycles);
    try testing.expectEqual(Figure.wall, v.tripped.wall.?.figure);
    // The same at a base sample of 2.4 ms: the clock's tick, not read.
    try testing.expect((try judgeRow(a, statsOf("x.y", 1.0, 1.01, 1.25, 0, 2.4), .loaded, &empty)) == .within);
    // At exactly 2.5 ms: read.
    try testing.expect((try judgeRow(a, statsOf("x.y", 1.0, 1.01, 1.25, 0, 2.5), .loaded, &empty)) == .tripped);
    // A code-moved row's wall reads its fence as well (the cap here).
    const mv = try judgeRow(a, statsOf("x.y", 1.05, 1.01, 1.18, 0, 5.0), .quiet, &empty);
    try testing.expectEqual(Tier.moved, mv.tripped.wall.?.tier);
    try testing.expectApproxEqAbs(@as(f64, 1.15), mv.tripped.wall.?.threshold, 1e-12);
}

test "the rows the tripwire does not read: over the instruction gate, under five launches, no instructions or no cycles" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const empty: fences.Store = .{};
    var s = statsOf("dom.a", 1.0, 1.5, 1.5, 0, 5);
    s.gate_passed = false;
    try testing.expectEqual(Skip.gate_failed, (try judgeRow(a, s, .quiet, &empty)).skipped);
    s = statsOf("dom.a", 1.0, 1.5, 1.5, 0, 5);
    s.n_base = 4;
    try testing.expectEqual(Skip.few_launches, (try judgeRow(a, s, .quiet, &empty)).skipped);
    s = statsOf("dom.a", 1.0, 1.5, 1.5, 0, 5);
    s.instructions = null;
    try testing.expectEqual(Skip.no_instructions, (try judgeRow(a, s, .quiet, &empty)).skipped);
    s = statsOf("dom.a", 1.0, 1.5, 1.5, 0, 5);
    s.cycles = null;
    try testing.expectEqual(Skip.no_cycles, (try judgeRow(a, s, .quiet, &empty)).skipped);
}

test "the suite: the 10%-trimmed cycles geomean over 1.015 trips and sends every page; under 50 rows it is no suite" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const empty: fences.Store = .{};
    // 100 rows at 1.02 but for ten wild ones each end: the trim drops them.
    var rows: [100]RowStats = undefined;
    for (&rows, 0..) |*r, i| {
        const c: f64 = if (i < 10) 0.5 else if (i >= 90) 3.0 else 1.02;
        r.* = statsOf("dom.a", 1.0, c, 1.0, 50, 0.5);
        r.page = if (i % 2 == 0) "workloads/even.html" else "workloads/odd.html";
    }
    const g = (try trimmedGeomean(a, &[_]f64{ 0.5, 1.02, 1.02, 1.02, 1.02, 1.02, 1.02, 1.02, 1.02, 3.0 }, 0.10)).?;
    try testing.expectApproxEqAbs(@as(f64, 1.02), g, 1e-12);
    const res = try judge(a, &rows, .loaded, &empty, suite_bar_job);
    try testing.expect(res.suite.tripped);
    try testing.expectEqual(@as(usize, 0), res.trippedRows());
    try testing.expectEqual(@as(usize, 2), res.pages.len);
    // Under 1.015 is within.
    for (rows[10..90]) |*r| r.cycles = 1.0149;
    try testing.expect(!(try judge(a, &rows, .loaded, &empty, suite_bar_job)).suite.tripped);
    // The daily bar, 1.01, reads the same pass over.
    try testing.expect((try judge(a, &rows, .quiet, &empty, suite_bar_daily)).suite.tripped);
    // 49 rows are no suite.
    const few = try judge(a, rows[0..49], .loaded, &empty, suite_bar_job);
    try testing.expect(!few.suite.read());
    try testing.expect(!few.suite.tripped);
}

test "a trip names its page once; rows within name none" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const empty: fences.Store = .{};
    var rows = [_]RowStats{
        statsOf("dom.matches", 0.938, 1.227, 1.0, 0, 0.5),
        statsOf("dom.query-selector-all", 0.994, 1.271, 1.0, 0, 0.5),
        statsOf("dom.other", 1.0, 1.0, 1.0, 49, 0.5),
    };
    rows[2].page = "workloads/other.html";
    const res = try judge(a, &rows, .loaded, &empty, suite_bar_job);
    try testing.expectEqual(@as(usize, 2), res.trippedRows());
    try testing.expectEqual(@as(usize, 1), res.pages.len);
    try testing.expectEqualStrings("workloads/p.html", res.pages[0]);
    try testing.expect(res.tripped());
}

/// The replay fixture, decompressed.
fn replayText(gpa: Allocator) ![]u8 {
    var in: std.Io.Reader = .fixed(@embedFile("testdata/tripwire-replay.tsv.gz"));
    var out: std.Io.Writer.Allocating = .init(gpa);
    errdefer out.deinit();
    var d: std.compress.flate.Decompress = .init(&in, .gzip, &.{});
    _ = try d.reader.streamRemaining(&out.writer);
    return out.toOwnedSlice();
}

test "the replay (final.md, [ruling perfm692-1]): over the kept windows the research read, with the fences their history makes, 37 rows trip in 21 of 100 real windows - all six of match1's and all six of abort1's - and no byte-copy A/A row of 539" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const text = try replayText(a);
    const wins = try fences.parseReplay(a, text);
    try testing.expectEqual(@as(usize, 115), wins.len);
    // The store `perf_bench fences update` makes of these windows: the seed
    // of tests/perf/fences.tsv, in sample as the research read it.
    const store = try fences.seedFromReplay(a, wins);
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    var real_windows: usize = 0;
    var tripped_windows: usize = 0;
    var tripped_rows: usize = 0;
    var tripped_by_regime: [2]usize = .{ 0, 0 };
    var aa_rows: usize = 0;
    var aa_tripped: usize = 0;
    var match1: std.ArrayList([]const u8) = .empty;
    var abort1: std.ArrayList([]const u8) = .empty;
    // The one pair of two builds of one commit (lane norepl1): not a
    // byte copy, so not counted with the A/As.
    const two_build = "norepl1/superseded/b3b-8786685d9/step/window";
    for (wins) |w| {
        // A copy of a window read already (three retro copies), and a window
        // with no load to place it: skipped, as the research skipped them.
        if ((try seen.getOrPut(a, w.id)).found_existing) continue;
        const load = w.load orelse continue;
        const regime = Regime.ofLoad(load);
        const is_aa = w.same_pair and !std.mem.eql(u8, w.path, two_build);
        var any_read = false;
        var window_trips: usize = 0;
        for (w.rows.items) |r| {
            const v = try judgeRow(a, r, regime, &store);
            if (v == .skipped) continue;
            any_read = true;
            if (is_aa) aa_rows += 1;
            if (v != .tripped) continue;
            if (is_aa) {
                aa_tripped += 1;
            } else if (!w.same_pair) {
                window_trips += 1;
                tripped_by_regime[@backingInt(regime)] += 1;
                if (std.mem.eql(u8, w.path, "match1/evidence/superseded/linux-07983e7e8")) try match1.append(a, r.workload);
                if (std.mem.eql(u8, w.path, "abort1/evidence/linux-6c9fb9ebe")) try abort1.append(a, r.workload);
            }
        }
        if (w.same_pair or !any_read) continue;
        real_windows += 1;
        tripped_rows += window_trips;
        if (window_trips > 0) tripped_windows += 1;
    }
    try testing.expectEqual(@as(usize, 100), real_windows);
    try testing.expectEqual(@as(usize, 37), tripped_rows);
    try testing.expectEqual(@as(usize, 21), tripped_windows);
    // 20 on a quiet host, 17 beside the builds (r3_rule.py's split).
    try testing.expectEqual(@as(usize, 20), tripped_by_regime[@backingInt(Regime.quiet)]);
    try testing.expectEqual(@as(usize, 17), tripped_by_regime[@backingInt(Regime.loaded)]);
    try testing.expectEqual(@as(usize, 539), aa_rows);
    try testing.expectEqual(@as(usize, 0), aa_tripped);
    const sorted = struct {
        fn f(xs: [][]const u8) [][]const u8 {
            std.mem.sort([]const u8, xs, {}, struct {
                fn lt(_: void, x: []const u8, y: []const u8) bool {
                    return std.mem.lessThan(u8, x, y);
                }
            }.lt);
            return xs;
        }
    }.f;
    const want_match1 = [_][]const u8{ "dom.matches", "dom.query-selector-all", "query.qs-logical-large", "query.qsa-generated-large", "query.qsa-has-large", "query.qsa-has-small" };
    const want_abort1 = [_][]const u8{ "query.agent-aria-scan-large", "query.agent-aria-scan-small", "query.agent-by-role-large", "query.agent-by-role-small", "query.agent-interactive-large", "query.agent-interactive-small" };
    try testing.expectEqual(want_match1.len, match1.items.len);
    for (want_match1, sorted(match1.items)) |w, g| try testing.expectEqualStrings(w, g);
    try testing.expectEqual(want_abort1.len, abort1.items.len);
    for (want_abort1, sorted(abort1.items)) |w, g| try testing.expectEqualStrings(w, g);
}
