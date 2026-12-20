//! The speed tripwire's per-row fences (GitHub #692; docs/performance.md,
//! "The speed tripwire"): for each row, each regime (a quiet host, or one
//! beside the builds) and each figure (cycles, wall time), the history of
//! |tip / base - 1| over the pairs whose work did not change, and the fence
//! it gives - Q3 + 3 IQR, rustc-perf's significance threshold
//! (rust-lang/rustc-perf, site/src/comparison.rs, the IQR-based threshold
//! over a benchmark's history) - held between a floor and a cap.
//!
//! The store is a committed file, tests/perf/fences.tsv ([ruling
//! perfm692-1]): every window reads the fences of the tree it times, a
//! verdict is reproduced from that tree, and the two servers read the same
//! file. merge_gate holds it as gate data: a lane's diff may not change it.
//! Its update (`perf_bench fences update`) takes each window in once,
//! refusing one it has, and writes the same bytes from the same inputs.
//!
//! The format, `crane-fences/1`:
//!   # crane-fences/1 ...                    comment lines, kept as the first
//!   window<TAB><id>                         each window taken in, sorted
//!   <regime><TAB><figure><TAB><workload><TAB><v>,<v>,...
//!                                           |r - 1| samples, oldest first,
//!                                           the newest `max_samples` kept;
//!                                           lines sorted by regime, figure,
//!                                           workload
//! Engine-free and file-free: text in, text out.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const tripwire = @import("tripwire.zig");

pub const format_line = "# crane-fences/1: the speed tripwire's per-row history of |tip / base - 1| (GitHub #692; docs/performance.md \"The speed tripwire\"). Written by perf_bench fences update; never by hand.";

/// Where the window ran (final.md: quiet when its default pass started and
/// ended at a load under 3; beside the builds otherwise).
pub const Regime = enum {
    quiet,
    loaded,

    /// The load a window's default pass read at its start and end, the
    /// larger: quiet under `quiet_load`.
    pub fn ofLoad(load: f64) Regime {
        return if (load < quiet_load) .quiet else .loaded;
    }
};

/// The load under which a window is quiet (the research's split).
pub const quiet_load = 3.0;

pub const Figure = enum { cycles, wall };

/// A row needs this many samples in a regime before its own fence is read;
/// with fewer, the cap stands (final.md: "no history yet: the cap").
pub const min_samples = 8;
/// The newest samples a key keeps: the fence follows a row whose variance
/// changed (final.md: recalibrate as windows accumulate). The kept windows
/// of 2026-12-20 hold at most 53 a key.
pub const max_samples = 60;

/// The floors and caps of a regime (final.md, point 3): a fence is never
/// under the floor nor over the cap.
pub fn floorOf(r: Regime) f64 {
    return switch (r) {
        .quiet => 0.05,
        .loaded => 0.10,
    };
}

pub fn capOf(r: Regime) f64 {
    return switch (r) {
        .quiet => 0.15,
        .loaded => 0.20,
    };
}

pub const Key = struct {
    regime: Regime,
    figure: Figure,
    workload: []const u8,

    fn lessThan(_: void, a: Key, b: Key) bool {
        if (a.regime != b.regime) return @backingInt(a.regime) < @backingInt(b.regime);
        if (a.figure != b.figure) return @backingInt(a.figure) < @backingInt(b.figure);
        return std.mem.lessThan(u8, a.workload, b.workload);
    }
};

pub const Line = struct {
    key: Key,
    samples: std.ArrayList(f64) = .empty,
};

pub const Store = struct {
    windows: std.ArrayList([]const u8) = .empty,
    lines: std.ArrayList(Line) = .empty,

    pub fn hasWindow(s: *const Store, id: []const u8) bool {
        for (s.windows.items) |w| if (std.mem.eql(u8, w, id)) return true;
        return false;
    }

    pub fn find(s: *const Store, key: Key) ?*const Line {
        for (s.lines.items) |*l| {
            if (l.key.regime == key.regime and l.key.figure == key.figure and std.mem.eql(u8, l.key.workload, key.workload)) return l;
        }
        return null;
    }

    fn findMut(s: *Store, key: Key) ?*Line {
        for (s.lines.items) |*l| {
            if (l.key.regime == key.regime and l.key.figure == key.figure and std.mem.eql(u8, l.key.workload, key.workload)) return l;
        }
        return null;
    }

    /// The fence of `key` (`Fence`).
    pub fn fence(s: *const Store, gpa: Allocator, key: Key) Allocator.Error!Fence {
        const line = s.find(key) orelse return .{ .excess = capOf(key.regime), .samples = 0 };
        return fenceOf(gpa, key.regime, line.samples.items);
    }
};

/// A row's fence: the excess over 1 it may read (the threshold is
/// 1 + `excess`), and how many samples it came from (under `min_samples`:
/// the cap).
pub const Fence = struct {
    excess: f64,
    samples: usize,

    pub fn fromHistory(f: Fence) bool {
        return f.samples >= min_samples;
    }
};

/// The `p` quantile of `sorted`, interpolated linearly between the two
/// nearest ranks (numpy's default, as the research computed it).
pub fn quantile(sorted: []const f64, p: f64) f64 {
    const k = @as(f64, @floatFromInt(sorted.len - 1)) * p;
    const a: usize = @intFromFloat(@floor(k));
    const b: usize = @intFromFloat(@ceil(k));
    return sorted[a] + (sorted[b] - sorted[a]) * (k - @as(f64, @floatFromInt(a)));
}

/// Q3 + 3 IQR of `samples`, held between the regime's floor and cap; the cap
/// below `min_samples`.
pub fn fenceOf(gpa: Allocator, regime: Regime, samples: []const f64) Allocator.Error!Fence {
    if (samples.len < min_samples) return .{ .excess = capOf(regime), .samples = samples.len };
    const sorted = try gpa.dupe(f64, samples);
    defer gpa.free(sorted);
    std.mem.sort(f64, sorted, {}, std.sort.asc(f64));
    const q1 = quantile(sorted, 0.25);
    const q3 = quantile(sorted, 0.75);
    const raw = q3 + 3 * (q3 - q1);
    return .{ .excess = @min(@max(raw, floorOf(regime)), capOf(regime)), .samples = samples.len };
}

pub const ParseError = error{ BadFormat, BadLine, OutOfMemory };

/// The store `text` holds. Strings point into `text` or `arena`.
pub fn parse(arena: Allocator, text: []const u8) ParseError!Store {
    var s: Store = .{};
    var it = std.mem.splitScalar(u8, text, '\n');
    var first = true;
    while (it.next()) |raw| {
        const line = std.mem.trimEnd(u8, raw, "\r");
        if (first) {
            first = false;
            if (!std.mem.startsWith(u8, line, "# crane-fences/1")) return error.BadFormat;
            continue;
        }
        if (line.len == 0 or line[0] == '#') continue;
        var f = std.mem.splitScalar(u8, line, '\t');
        const a = f.next() orelse return error.BadLine;
        if (std.mem.eql(u8, a, "window")) {
            const id = f.next() orelse return error.BadLine;
            if (id.len == 0 or f.next() != null) return error.BadLine;
            try s.windows.append(arena, id);
            continue;
        }
        const regime = std.meta.stringToEnum(Regime, a) orelse return error.BadLine;
        const figure = std.meta.stringToEnum(Figure, f.next() orelse return error.BadLine) orelse return error.BadLine;
        const workload = f.next() orelse return error.BadLine;
        const values = f.next() orelse return error.BadLine;
        if (workload.len == 0 or f.next() != null) return error.BadLine;
        var l: Line = .{ .key = .{ .regime = regime, .figure = figure, .workload = workload } };
        var vs = std.mem.splitScalar(u8, values, ',');
        while (vs.next()) |v| {
            const x = std.fmt.parseFloat(f64, v) catch return error.BadLine;
            if (!std.math.isFinite(x) or x < 0) return error.BadLine;
            try l.samples.append(arena, x);
        }
        try s.lines.append(arena, l);
    }
    if (first) return error.BadFormat;
    return s;
}

/// The store as text: the format line, the windows sorted, the lines sorted
/// by key, each sample at five decimals. The same store writes the same
/// bytes.
pub fn write(w: *Io.Writer, gpa: Allocator, s: *const Store) !void {
    try w.writeAll(format_line);
    try w.writeByte('\n');
    const ids = try gpa.dupe([]const u8, s.windows.items);
    defer gpa.free(ids);
    std.mem.sort([]const u8, ids, {}, struct {
        fn f(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.lessThan(u8, a, b);
        }
    }.f);
    for (ids) |id| try w.print("window\t{s}\n", .{id});
    const keys = try gpa.alloc(Key, s.lines.items.len);
    defer gpa.free(keys);
    for (s.lines.items, keys) |l, *k| k.* = l.key;
    std.mem.sort(Key, keys, {}, Key.lessThan);
    for (keys) |k| {
        const l = s.find(k).?;
        try w.print("{t}\t{t}\t{s}\t", .{ k.regime, k.figure, k.workload });
        for (l.samples.items, 0..) |v, i| {
            if (i > 0) try w.writeByte(',');
            try w.print("{d:.5}", .{v});
        }
        try w.writeByte('\n');
    }
}

/// One sample a window gives a key.
pub const Sample = struct {
    figure: Figure,
    workload: []const u8,
    value: f64,
};

/// What one window gives the store: its id, its regime and its samples.
pub const WindowSamples = struct {
    id: []const u8,
    regime: Regime,
    samples: []const Sample,
};

pub const UpdateError = error{ AlreadyTaken, OutOfMemory };

/// `win`'s samples appended to their keys (new keys made), each key cut to
/// its newest `max_samples`, and its id recorded. A window the store has
/// already taken in is refused, and the store is left as it was.
pub fn update(arena: Allocator, s: *Store, win: WindowSamples) UpdateError!void {
    if (s.hasWindow(win.id)) return error.AlreadyTaken;
    try s.windows.append(arena, try arena.dupe(u8, win.id));
    for (win.samples) |sample| {
        const key: Key = .{ .regime = win.regime, .figure = sample.figure, .workload = sample.workload };
        const line = s.findMut(key) orelse blk: {
            try s.lines.append(arena, .{ .key = .{ .regime = key.regime, .figure = key.figure, .workload = try arena.dupe(u8, key.workload) } });
            break :blk &s.lines.items[s.lines.items.len - 1];
        };
        // Rounded as the file writes it: a store read back judges as the
        // store that was written.
        try line.samples.append(arena, @round(sample.value * 1e5) / 1e5);
        if (line.samples.items.len > max_samples) {
            const drop = line.samples.items.len - max_samples;
            std.mem.copyForwards(f64, line.samples.items[0..max_samples], line.samples.items[drop..]);
            line.samples.shrinkRetainingCapacity(max_samples);
        }
    }
}

/// A row gives its window's history a sample when its work did not change:
/// the instructions' medians within this of each other.
pub const unchanged_work = 0.005;

/// The samples a real pair's rows give (`tripwire.RowStats`): each row with
/// `tripwire.min_launches` or more a side whose instructions moved at most
/// `unchanged_work` gives |cycles - 1| and |wall - 1|, where it has them.
/// A byte-copy A/A or a two-build pair of one commit gives none: the caller
/// asks only for a pair of two commits.
pub fn samplesOf(arena: Allocator, stats: []const tripwire.RowStats) Allocator.Error![]const Sample {
    var out: std.ArrayList(Sample) = .empty;
    for (stats) |s| {
        if (s.n_tip < tripwire.min_launches or s.n_base < tripwire.min_launches) continue;
        const ri = s.instructions orelse continue;
        if (@abs(ri - 1) > unchanged_work) continue;
        if (s.cycles) |c| try out.append(arena, .{ .figure = .cycles, .workload = s.workload, .value = @abs(c - 1) });
        if (s.wall) |w| try out.append(arena, .{ .figure = .wall, .workload = s.workload, .value = @abs(w - 1) });
    }
    return out.items;
}

/// A window's id: the first 16 hex digits of SHA-256 over its default pass's
/// journals - each file's path relative to the pass's directory, a NUL, then
/// its bytes, the files in sorted path order. Two copies of one window (an
/// evidence directory copied elsewhere) are one id.
pub const JournalFile = struct { path: []const u8, bytes: []const u8 };

pub fn windowId(files: []JournalFile) [16]u8 {
    std.mem.sort(JournalFile, files, {}, struct {
        fn f(_: void, a: JournalFile, b: JournalFile) bool {
            return std.mem.lessThan(u8, a.path, b.path);
        }
    }.f);
    var h = std.crypto.hash.sha2.Sha256.init(.{});
    for (files) |f| {
        h.update(f.path);
        h.update(&.{0});
        h.update(f.bytes);
    }
    var digest: [32]u8 = undefined;
    h.final(&digest);
    return std.fmt.bytesToHex(digest[0..8].*, .lower);
}

/// The larger of the loads a window's default pass read at its first start
/// and its last end (window.log's `-- D default pass START ... load <l>` and
/// `-- D END ... load <l>` lines); null when it read neither.
pub fn defaultLoadOf(log: []const u8) ?f64 {
    var start: ?f64 = null;
    var end: ?f64 = null;
    var it = std.mem.splitScalar(u8, log, '\n');
    while (it.next()) |line| {
        const at = std.mem.indexOf(u8, line, "-- D default pass START") orelse std.mem.indexOf(u8, line, "-- D END") orelse continue;
        const is_start = std.mem.startsWith(u8, line[at..], "-- D default pass START");
        const k = std.mem.lastIndexOf(u8, line, " load ") orelse continue;
        const rest = line[k + " load ".len ..];
        var n: usize = 0;
        while (n < rest.len and (std.ascii.isDigit(rest[n]) or rest[n] == '.')) n += 1;
        const v = std.fmt.parseFloat(f64, rest[0..n]) catch continue;
        if (is_start) {
            if (start == null) start = v;
        } else end = v;
    }
    if (start) |a| return if (end) |b| @max(a, b) else a;
    return end;
}

/// window.log's `WINDOW END <h>:<mm> <AM|PM> ET <yyyy-mm-dd>` as
/// "yyyy-mm-dd hh:mm" (24-hour), which sorts in time; null without one.
pub fn endStampOf(arena: Allocator, log: []const u8) Allocator.Error!?[]const u8 {
    var it = std.mem.splitScalar(u8, log, '\n');
    while (it.next()) |line| {
        if (!std.mem.startsWith(u8, line, "WINDOW END ")) continue;
        var f = std.mem.tokenizeScalar(u8, line["WINDOW END ".len..], ' ');
        const hm = f.next() orelse return null;
        const ap = f.next() orelse return null;
        _ = f.next(); // ET
        const day = f.next() orelse return null;
        const colon = std.mem.indexOfScalar(u8, hm, ':') orelse return null;
        var h = std.fmt.parseInt(u32, hm[0..colon], 10) catch return null;
        const m = std.fmt.parseInt(u32, hm[colon + 1 ..], 10) catch return null;
        if (std.mem.eql(u8, ap, "AM") and h == 12) h = 0;
        if (std.mem.eql(u8, ap, "PM") and h != 12) h += 12;
        if (day.len != 10) return null;
        return try std.fmt.allocPrint(arena, "{s} {d:0>2}:{d:0>2}", .{ day, h, m });
    }
    return null;
}

/// The tip's and the base's commits from a WINDOW file's `tip=<dir> <sha>`
/// and `base=<dir> <sha>` lines, and its `os=`.
pub const WindowFacts = struct {
    tip_commit: []const u8 = "",
    base_commit: []const u8 = "",
    os: []const u8 = "",
    /// `base_engine=`: the engine the tip is set against - `crane_base` for a
    /// window, `crane_control` for the daily round's (the last round's
    /// console).
    base_engine: []const u8 = "crane_base",

    /// Two builds of one commit, or one console against a copy of itself:
    /// a pair that gives no history (the commits' first nine digits, as the
    /// research compared them).
    pub fn samePair(f: WindowFacts) bool {
        if (f.tip_commit.len < 9 or f.base_commit.len < 9) return true;
        return std.mem.eql(u8, f.tip_commit[0..9], f.base_commit[0..9]);
    }
};

pub fn windowFacts(text: []const u8) WindowFacts {
    var out: WindowFacts = .{};
    var it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |line| {
        const eq = std.mem.indexOfScalar(u8, line, '=') orelse continue;
        const key = line[0..eq];
        const value = line[eq + 1 ..];
        const last = if (std.mem.lastIndexOfScalar(u8, value, ' ')) |sp| value[sp + 1 ..] else value;
        if (std.mem.eql(u8, key, "tip")) out.tip_commit = last;
        if (std.mem.eql(u8, key, "base")) out.base_commit = last;
        if (std.mem.eql(u8, key, "os")) out.os = value;
        if (std.mem.eql(u8, key, "base_engine")) out.base_engine = value;
    }
    return out;
}

/// The replay fixture (tools/perf_bench/testdata/tripwire-replay.tsv.gz):
/// the kept Linux instruction windows of 2026-12-20 that the research
/// replayed, cut to each row's tripwire figures.
pub const ReplayWindow = struct {
    index: usize,
    load: ?f64,
    same_pair: bool,
    id: []const u8,
    end: []const u8,
    path: []const u8,
    rows: std.ArrayList(tripwire.RowStats) = .empty,
};

pub fn parseReplay(arena: Allocator, text: []const u8) ![]ReplayWindow {
    var wins: std.ArrayList(ReplayWindow) = .empty;
    var it = std.mem.splitScalar(u8, text, '\n');
    const num = struct {
        fn opt(x: []const u8) !?f64 {
            if (std.mem.eql(u8, x, "-")) return null;
            return try std.fmt.parseFloat(f64, x);
        }
    };
    while (it.next()) |line| {
        if (line.len == 0) continue;
        var f = std.mem.splitScalar(u8, line, '\t');
        const first = f.next().?;
        if (std.mem.eql(u8, first, "# window")) {
            const index = try std.fmt.parseInt(usize, f.next() orelse return error.BadLine, 10);
            if (index != wins.items.len) return error.BadLine;
            const load = try num.opt(f.next() orelse return error.BadLine);
            const same = std.mem.eql(u8, f.next() orelse return error.BadLine, "1");
            const id = f.next() orelse return error.BadLine;
            const end = f.next() orelse return error.BadLine;
            const path = f.next() orelse return error.BadLine;
            try wins.append(arena, .{ .index = index, .load = load, .same_pair = same, .id = id, .end = end, .path = path });
            continue;
        }
        if (first.len > 0 and first[0] == '#') continue;
        const index = try std.fmt.parseInt(usize, first, 10);
        if (index >= wins.items.len) return error.BadLine;
        var col: [12][]const u8 = undefined;
        for (&col) |*c| c.* = f.next() orelse return error.BadLine;
        const ri = try num.opt(col[4]);
        try wins.items[index].rows.append(arena, .{
            .workload = col[0],
            .page = col[1],
            .n_tip = try std.fmt.parseInt(usize, col[2], 10),
            .n_base = try std.fmt.parseInt(usize, col[3], 10),
            .instructions = ri,
            .cycles = try num.opt(col[5]),
            .wall = try num.opt(col[6]),
            .u_cycles = .{ .twice = try std.fmt.parseInt(u64, col[7], 10), .pairs = try std.fmt.parseInt(u64, col[8], 10) },
            .u_wall = .{ .twice = try std.fmt.parseInt(u64, col[9], 10), .pairs = try std.fmt.parseInt(u64, col[10], 10) },
            .base_wall_ms = try num.opt(col[11]),
            // The research's reading of the gate: the instructions' medians
            // at most the bar (the fixture keeps no verdict).
            .gate_passed = if (ri) |r| r <= 1.03 else true,
        });
    }
    return wins.items;
}

/// The store the replay's windows make, as `update` makes it from window
/// directories: each window once (a copy of one is skipped), oldest first by
/// its end, the real pairs' samples in the regime their load gives.
pub fn seedFromReplay(arena: Allocator, wins: []const ReplayWindow) !Store {
    const order = try arena.dupe(ReplayWindow, wins);
    std.mem.sort(ReplayWindow, order, {}, struct {
        fn f(_: void, a: ReplayWindow, b: ReplayWindow) bool {
            const o = std.mem.order(u8, a.end, b.end);
            if (o != .eq) return o == .lt;
            return std.mem.lessThan(u8, a.id, b.id);
        }
    }.f);
    var s: Store = .{};
    for (order) |w| {
        if (s.hasWindow(w.id)) continue;
        const load = w.load orelse continue;
        const samples = if (w.same_pair) &.{} else try samplesOf(arena, w.rows.items);
        try update(arena, &s, .{ .id = w.id, .regime = .ofLoad(load), .samples = samples });
    }
    return s;
}

// ---------------------------------------------------------------------------

const testing = std.testing;

fn textOf(gpa: Allocator, s: *const Store) ![]u8 {
    var out: Io.Writer.Allocating = .init(gpa);
    errdefer out.deinit();
    try write(&out.writer, gpa, s);
    return out.toOwnedSlice();
}

test "a fence: Q3 + 3 IQR of the history, held between the regime's floor and cap; under eight samples, the cap" {
    // 1..8 hundredths: q1 .0275, q3 .0625, IQR .035 -> .1675 - over the
    // quiet cap .15, under the loaded cap .20.
    const h = [_]f64{ 0.01, 0.02, 0.03, 0.04, 0.05, 0.06, 0.07, 0.08 };
    const q = try fenceOf(testing.allocator, .quiet, &h);
    try testing.expectApproxEqAbs(@as(f64, 0.15), q.excess, 1e-12);
    try testing.expect(q.fromHistory());
    const l = try fenceOf(testing.allocator, .loaded, &h);
    try testing.expectApproxEqAbs(@as(f64, 0.1675), l.excess, 1e-12);
    // A tight history reads the floor.
    const tight = [_]f64{ 0.001, 0.002, 0.001, 0.002, 0.001, 0.002, 0.001, 0.002 };
    try testing.expectApproxEqAbs(@as(f64, 0.05), (try fenceOf(testing.allocator, .quiet, &tight)).excess, 1e-12);
    try testing.expectApproxEqAbs(@as(f64, 0.10), (try fenceOf(testing.allocator, .loaded, &tight)).excess, 1e-12);
    // A history between floor and cap reads itself: q1 .02, q3 .03 -> .06.
    const mid = [_]f64{ 0.02, 0.02, 0.02, 0.025, 0.025, 0.03, 0.03, 0.03, 0.02 };
    const m = try fenceOf(testing.allocator, .quiet, &mid);
    try testing.expectApproxEqAbs(@as(f64, 0.06), m.excess, 1e-12);
    // Seven samples: a new row, at the cap.
    const seven = try fenceOf(testing.allocator, .quiet, h[0..7]);
    try testing.expectApproxEqAbs(@as(f64, 0.15), seven.excess, 1e-12);
    try testing.expect(!seven.fromHistory());
}

test "the quantile interpolates between ranks as the research computed it" {
    const xs = [_]f64{ 1, 2, 3, 4 };
    try testing.expectApproxEqAbs(@as(f64, 1.75), quantile(&xs, 0.25), 1e-12);
    try testing.expectApproxEqAbs(@as(f64, 3.25), quantile(&xs, 0.75), 1e-12);
    try testing.expectApproxEqAbs(@as(f64, 2.5), quantile(&xs, 0.5), 1e-12);
}

test "the store: a window is taken in once, its samples appended oldest first, a key kept to its newest samples; a row with no line reads the cap" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var s: Store = .{};
    try testing.expectEqual(@as(f64, 0.20), (try s.fence(a, .{ .regime = .loaded, .figure = .cycles, .workload = "dom.a" })).excess);
    try update(a, &s, .{ .id = "w1", .regime = .quiet, .samples = &.{
        .{ .figure = .cycles, .workload = "dom.a", .value = 0.012344 },
        .{ .figure = .wall, .workload = "dom.a", .value = 0.02 },
    } });
    try testing.expectError(error.AlreadyTaken, update(a, &s, .{ .id = "w1", .regime = .quiet, .samples = &.{.{ .figure = .cycles, .workload = "dom.a", .value = 1 }} }));
    const line = s.find(.{ .regime = .quiet, .figure = .cycles, .workload = "dom.a" }).?;
    try testing.expectEqualSlices(f64, &.{0.01234}, line.samples.items);
    // The newest `max_samples` stay.
    var i: usize = 0;
    while (i < max_samples + 5) : (i += 1) {
        const id = try std.fmt.allocPrint(a, "n{d}", .{i});
        try update(a, &s, .{ .id = id, .regime = .quiet, .samples = &.{.{ .figure = .cycles, .workload = "dom.a", .value = @floatFromInt(i) }} });
    }
    const kept = s.find(.{ .regime = .quiet, .figure = .cycles, .workload = "dom.a" }).?.samples.items;
    try testing.expectEqual(@as(usize, max_samples), kept.len);
    try testing.expectEqual(@as(f64, 5), kept[0]);
    try testing.expectEqual(@as(f64, max_samples + 4), kept[kept.len - 1]);
}

test "the store's text: deterministic - one store, one set of bytes, whatever order it was built in - and it reads back as the store it was" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const w1: WindowSamples = .{ .id = "bbb", .regime = .loaded, .samples = &.{
        .{ .figure = .wall, .workload = "fetch.x", .value = 0.031 },
        .{ .figure = .cycles, .workload = "dom.b", .value = 0.004 },
    } };
    const w2: WindowSamples = .{ .id = "aaa", .regime = .quiet, .samples = &.{
        .{ .figure = .cycles, .workload = "dom.a", .value = 0.0125 },
    } };
    var s1: Store = .{};
    try update(a, &s1, w1);
    try update(a, &s1, w2);
    var s2: Store = .{};
    try update(a, &s2, w2);
    try update(a, &s2, w1);
    const t1 = try textOf(testing.allocator, &s1);
    defer testing.allocator.free(t1);
    const t2 = try textOf(testing.allocator, &s2);
    defer testing.allocator.free(t2);
    try testing.expectEqualStrings(t1, t2);
    try testing.expectEqualStrings(format_line ++ "\n" ++
        "window\taaa\nwindow\tbbb\n" ++
        "quiet\tcycles\tdom.a\t0.01250\n" ++
        "loaded\tcycles\tdom.b\t0.00400\n" ++
        "loaded\twall\tfetch.x\t0.03100\n", t1);
    const back = try parse(a, t1);
    const again = try textOf(testing.allocator, &back);
    defer testing.allocator.free(again);
    try testing.expectEqualStrings(t1, again);
    try testing.expect(back.hasWindow("bbb"));
    // Taking a window in again through the text is refused too.
    var b2 = back;
    try testing.expectError(error.AlreadyTaken, update(a, &b2, w1));
}

test "the store's text: a file that is not one is refused, naming nothing silently" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expectError(error.BadFormat, parse(a, ""));
    try testing.expectError(error.BadFormat, parse(a, "window\tx\n"));
    try testing.expectError(error.BadLine, parse(a, format_line ++ "\nhot\tcycles\tdom.a\t0.1\n"));
    try testing.expectError(error.BadLine, parse(a, format_line ++ "\nquiet\tcycles\tdom.a\t0.1,x\n"));
    try testing.expectError(error.BadLine, parse(a, format_line ++ "\nquiet\tcycles\tdom.a\t-0.1\n"));
    const ok = try parse(a, format_line ++ "\n");
    try testing.expectEqual(@as(usize, 0), ok.lines.items.len);
}

test "a window's facts: its commits, its load and its end, as window.log and WINDOW write them" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const log =
        \\== perf_bench window ...
        \\-- D default pass START 9:31 PM ET: 7 runs x 224 workloads x 2 consoles, load 5.66
        \\-- D END 10:40 PM ET rc=0: 3136 records, load 4.12
        \\-- D default pass (runs 4-7) START 10:41 PM ET: 7 runs x 2 workloads x 2 consoles, load 1.01
        \\-- D END 10:44 PM ET rc=0: 28 records, load 0.92
        \\WINDOW END 9:42 PM ET 2026-12-18 -> /home/x: exit 0 (within)
    ;
    // The first start's load and the last end's.
    try testing.expectEqual(@as(?f64, 5.66), defaultLoadOf(log));
    try testing.expectEqual(@as(?f64, null), defaultLoadOf("nothing"));
    try testing.expectEqualStrings("2026-12-18 21:42", (try endStampOf(a, log)).?);
    try testing.expectEqualStrings("2026-12-19 00:05", (try endStampOf(a, "WINDOW END 12:05 AM ET 2026-12-19 -> x")).?);
    try testing.expectEqualStrings("2026-12-19 12:05", (try endStampOf(a, "WINDOW END 12:05 PM ET 2026-12-19 -> x")).?);
    const facts = windowFacts("tip=/h/w4-l-bins/tip-8d75e6bee 8d75e6bee0ddb364a4ac8d5b20124ba20f9b019f\nbase=/h/costbase/x 0cc39bda2a76e9a869a04612b8be3c1b7abcbe95\nos=linux\n");
    try testing.expectEqualStrings("8d75e6bee0ddb364a4ac8d5b20124ba20f9b019f", facts.tip_commit);
    try testing.expectEqualStrings("linux", facts.os);
    try testing.expect(!facts.samePair());
    try testing.expect(windowFacts("tip=/a 8d75e6bee0d\nbase=/b 8d75e6bee99\n").samePair());
    try testing.expectEqualStrings("crane_base", facts.base_engine);
    try testing.expectEqualStrings("crane_control", windowFacts("tip=/a 1\nbase=/b 2\nbase_engine=crane_control\n").base_engine);
}

test "a window's id: one id for two copies of its journals, whatever order they are listed in; another journal, another id" {
    var one = [_]JournalFile{ .{ .path = "journal.jsonl", .bytes = "a\n" }, .{ .path = "more/journal.jsonl", .bytes = "b\n" } };
    var two = [_]JournalFile{ .{ .path = "more/journal.jsonl", .bytes = "b\n" }, .{ .path = "journal.jsonl", .bytes = "a\n" } };
    const id1 = windowId(&one);
    try testing.expectEqualStrings(&id1, &windowId(&two));
    var other = [_]JournalFile{.{ .path = "journal.jsonl", .bytes = "a\n" }};
    try testing.expect(!std.mem.eql(u8, &id1, &windowId(&other)));
    // The research's cut computed it the same way (tmp/perfm692/cut.py):
    // sha256("journal.jsonl\0a\n")[0..8] in hex.
    var h: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash("journal.jsonl\x00a\n", &h, .{});
    const want = std.fmt.bytesToHex(h[0..8].*, .lower);
    try testing.expectEqualStrings(&want, &windowId(&other));
}

test "a pair's samples: unchanged work only, five launches a side, cycles and wall apart" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const base: tripwire.RowStats = .{ .workload = "dom.a", .page = "p", .n_tip = 7, .n_base = 7, .instructions = 1.004, .cycles = 0.97, .wall = 1.02, .u_cycles = .{ .twice = 40, .pairs = 49 }, .u_wall = .{ .twice = 40, .pairs = 49 }, .base_wall_ms = 3, .gate_passed = true };
    var moved = base;
    moved.workload = "dom.moved";
    moved.instructions = 1.006;
    var few = base;
    few.workload = "dom.few";
    few.n_base = 4;
    var no_wall = base;
    no_wall.workload = "dom.nowall";
    no_wall.wall = null;
    const got = try samplesOf(a, &.{ base, moved, few, no_wall });
    try testing.expectEqual(@as(usize, 3), got.len);
    try testing.expectEqual(Figure.cycles, got[0].figure);
    try testing.expectApproxEqAbs(@as(f64, 0.03), got[0].value, 1e-12);
    try testing.expectEqual(Figure.wall, got[1].figure);
    try testing.expectApproxEqAbs(@as(f64, 0.02), got[1].value, 1e-12);
    try testing.expectEqualStrings("dom.nowall", got[2].workload);
}
