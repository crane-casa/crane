//! `perf_bench daily-check`: the daily Linux round's checks (GitHub #692;
//! docs/performance.md, "The daily round's checks"). The round is a window
//! drained for it on one Linux server: today's main (`crane`) beside the
//! last round's console (`crane_control`) and a frozen anchor console where
//! one is pinned (`crane_base`), with the browsers. Today against the last
//! round reads:
//! - the speed tripwire on every row at the quiet bars (tripwire.zig);
//! - the 10%-trimmed geometric means of the rows' cycles and of their wall
//!   time, each at most 1.01;
//! - the untrimmed wall-time geometric mean of each waiting subsystem, at
//!   most 1.03: a wait confined to one subsystem disappears in a suite-wide
//!   mean, and in a trimmed one entirely (the research's replay: win456's
//!   cookie and storage rows, 1.037 in their group, 1.014 pooled). `xhr`'s
//!   one row is read with `fetch`: a group needs two rows or more;
//! - the host's fingerprint against the last round's (`sameHost`): a host
//!   that changed is a bridge - today and the last round's console are timed
//!   in this one window, so the series goes on by ratios taken within it, and
//!   the page says on which day the machine changed.
//! Against the anchor it prints the trimmed means for the long view and
//! judges nothing; nor does it judge how the browsers' own figures moved
//! where nothing they rest on had (standing.zig `drift`), which the week's
//! round over every page shows. Engine-free and file-free: records in, text out.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const journal = @import("journal.zig");
const counted_bar = @import("counted_bar");
const cost = @import("cost.zig");
const fences = @import("fences.zig");
const tripwire = @import("tripwire.zig");
const stats = @import("stats.zig");
const standing = @import("standing.zig");

/// A waiting subsystem: the workload groups read together.
pub const Group = struct { name: []const u8, prefixes: []const []const u8 };

pub const waiting_groups = [_]Group{
    .{ .name = "fetch + xhr", .prefixes = &.{ "fetch.", "xhr." } },
    .{ .name = "storage", .prefixes = &.{"storage."} },
    .{ .name = "workers", .prefixes = &.{"workers."} },
    .{ .name = "frames", .prefixes = &.{"frames."} },
    .{ .name = "load", .prefixes = &.{"load."} },
    .{ .name = "timers", .prefixes = &.{"timers."} },
};

/// A group is read with this many rows or more.
pub const group_min_rows = 2;
/// A group's untrimmed wall geomean over this alerts.
pub const group_bar = 1.03;
/// The trimmed cycles and wall geomeans' bar.
pub const trimmed_bar = tripwire.suite_bar_daily;

pub const GroupReading = struct { name: []const u8, rows: usize, geomean: ?f64, over: bool };

pub const Result = struct {
    tripped_rows: usize,
    trimmed_cycles: ?f64,
    trimmed_wall: ?f64,
    groups: []const GroupReading,
    host_changed: bool,
    alerts: []const []const u8,

    pub fn alert(r: Result) bool {
        return r.alerts.len > 0;
    }
};

fn inGroup(g: Group, workload: []const u8) bool {
    for (g.prefixes) |p| if (std.mem.startsWith(u8, workload, p)) return true;
    return false;
}

/// Whether two fingerprints are of one host as it was: every part the same, and
/// the memory, the last of them, as standing.zig `sameMemory` has it.
fn sameHost(now: []const u8, before: []const u8) bool {
    if (std.mem.eql(u8, now, before)) return true;
    const key = " mem_kb=";
    const a = std.mem.lastIndexOf(u8, now, key) orelse return false;
    const b = std.mem.lastIndexOf(u8, before, key) orelse return false;
    if (!std.mem.eql(u8, now[0..a], before[0..b])) return false;
    const now_kb = std.fmt.parseInt(u64, now[a + key.len ..], 10) catch return false;
    const before_kb = std.fmt.parseInt(u64, before[b + key.len ..], 10) catch return false;
    return standing.sameMemory(now_kb, before_kb);
}

/// The checks of today's pass against the last round's (`pass`: `crane`
/// against `crane_control`), written to `w`.
pub fn check(arena: Allocator, w: *Io.Writer, pass: *const cost.Pass, store: *const fences.Store, fingerprint: ?[]const u8, previous_fingerprint: ?[]const u8, anchor: ?*const cost.Pass, drifts: []const standing.Drift) !Result {
    var alerts: std.ArrayList([]const u8) = .empty;
    const trip: cost.TripwireOptions = .{ .regime = .quiet, .store = store, .suite_bar = trimmed_bar, .all_rows = true };
    const rows = try cost.tripwireStats(arena, pass, .{ .tripwire = trip });
    const res = try tripwire.judge(arena, rows, .quiet, store, trimmed_bar);
    try w.print("DAILY CHECKS (GitHub #692): today's main {s} against the last round's console {s}, on a host drained for the round - the quiet bars\n", .{ pass.tip_version, pass.base_version });
    // 1. Per row.
    try w.print("  per-row tripwire: {d} rows tripped\n", .{res.trippedRows()});
    for (rows, res.verdicts) |s, v| if (v == .tripped) {
        inline for (.{ v.tripped.cycles, v.tripped.wall }) |maybe| if (maybe) |t| {
            try w.print("    TRIPPED  {s}  {t} {d:.3} over {d:.3} (U {d}/{d})  {s}\n", .{ s.workload, t.figure, t.ratio, t.threshold, t.u.value(), t.u.pairs, s.page });
        };
    };
    if (res.trippedRows() > 0) try alerts.append(arena, try std.fmt.allocPrint(arena, "{d} rows over the quiet bars", .{res.trippedRows()}));
    // 2. The trimmed means.
    var cyc: std.ArrayList(f64) = .empty;
    var wall: std.ArrayList(f64) = .empty;
    for (rows) |s| {
        if (s.cycles) |c| try cyc.append(arena, c);
        if (s.wall) |x| try wall.append(arena, x);
    }
    const tc = try tripwire.trimmedGeomean(arena, cyc.items, tripwire.suite_trim);
    const tw = try tripwire.trimmedGeomean(arena, wall.items, tripwire.suite_trim);
    try w.writeAll("  trimmed geomeans (10% each end):");
    inline for (.{ .{ "cycles", tc, cyc.items.len }, .{ "wall", tw, wall.items.len } }) |m| {
        if (m[1]) |g| {
            const over = g > trimmed_bar;
            try w.print(" {s} {d:.4} over {d} rows{s};", .{ m[0], g, m[2], if (over) " - OVER" else "" });
            if (over) try alerts.append(arena, try std.fmt.allocPrint(arena, "the trimmed {s} geomean {d:.4} over {d:.2}", .{ m[0], g, trimmed_bar }));
        } else try w.print(" {s} not measured;", .{m[0]});
    }
    try w.print(" the bar {d:.3}\n", .{trimmed_bar});
    // 3. The waiting subsystems.
    var groups: std.ArrayList(GroupReading) = .empty;
    try w.print("  waiting subsystems (untrimmed wall geomeans, at most {d:.3}; {d} rows or more a group):", .{ group_bar, group_min_rows });
    for (waiting_groups) |g| {
        var ratios: std.ArrayList(f64) = .empty;
        for (rows) |s| if (inGroup(g, s.workload)) if (s.wall) |x| try ratios.append(arena, x);
        const gm = if (ratios.items.len >= group_min_rows) stats.geometricMean(ratios.items) else null;
        const over = if (gm) |x| x > group_bar else false;
        try groups.append(arena, .{ .name = g.name, .rows = ratios.items.len, .geomean = gm, .over = over });
        if (gm) |x| try w.print(" {s} {d:.4} ({d}){s};", .{ g.name, x, ratios.items.len, if (over) " - OVER" else "" }) else try w.print(" {s} not read ({d} rows);", .{ g.name, ratios.items.len });
        if (over) try alerts.append(arena, try std.fmt.allocPrint(arena, "{s} waits {d:.4} in wall time", .{ g.name, gm.? }));
    }
    try w.writeByte('\n');
    // 4. The host.
    var changed = false;
    if (fingerprint) |fp| {
        const now = std.mem.trim(u8, fp, " \t\r\n");
        if (previous_fingerprint) |prev| {
            changed = !sameHost(now, std.mem.trim(u8, prev, " \t\r\n"));
            if (changed) {
                try w.print("  host: CHANGED since the last round - a bridge: today and the last round's console are timed in this one window, so the series goes on by ratios taken within it (the page says on which day the machine changed)\n    was: {s}\n    now: {s}\n", .{ std.mem.trim(u8, prev, " \t\r\n"), now });
            } else try w.print("  host: as the last round ({s})\n", .{now});
        } else try w.print("  host: {s} (no fingerprint of the last round to compare)\n", .{now});
    }
    // 5. How much of its counted profile today's build could use. A function that has changed since the counting is
    // compiled as if it never ran much, so slow rows are the profile's until a build with a fresh one has them too
    // (GitHub #1703). It is no alert by itself: the build that is timed is the one that ships.
    var aged: []const u8 = "";
    if (pass.tip_counted) |share| {
        try w.print("  counted profile: this build could use {d:.1} percent of it", .{share});
        if (share < counted_bar.least_percent) {
            try w.print(", less than {d}: a slow row may be the profile's and no change's. Record it again and time the two builds before a change is looked for", .{counted_bar.least_percent});
            aged = try std.fmt.allocPrint(arena, "; the counted profile fits {d:.1} percent, less than {d}", .{ share, counted_bar.least_percent });
        }
        try w.writeByte('\n');
    }
    // 6. The anchor, for the long view.
    if (anchor) |ap| {
        const arows = try cost.tripwireStats(arena, ap, .{ .tripwire = trip });
        var ac: std.ArrayList(f64) = .empty;
        var aw: std.ArrayList(f64) = .empty;
        for (arows) |s| {
            if (s.cycles) |c| try ac.append(arena, c);
            if (s.wall) |x| try aw.append(arena, x);
        }
        try w.print("  against the anchor {s} (the long view, judged by nothing): trimmed cycles ", .{ap.base_version});
        if (try tripwire.trimmedGeomean(arena, ac.items, tripwire.suite_trim)) |g| try w.print("{d:.4}", .{g}) else try w.writeAll("not measured");
        try w.writeAll(", trimmed wall ");
        if (try tripwire.trimmedGeomean(arena, aw.items, tripwire.suite_trim)) |g| try w.print("{d:.4}", .{g}) else try w.writeAll("not measured");
        try w.writeByte('\n');
    }
    // 7. The browsers beside themselves.
    for (drifts) |d| {
        try w.print("  {s} beside its own figures since round {d}, where nothing they rest on has moved (judged by nothing):", .{ d.browser.label(), d.since });
        for ([_]struct { []const u8, ?f64 }{ .{ "instructions", d.instructions }, .{ "cycles", d.cycles }, .{ "wall", d.time } }) |part| {
            if (part[1]) |x| try w.print(" {s} {d:.4},", .{ part[0], x });
        }
        try w.print(" over {d} tests\n", .{d.tests});
    }
    if (alerts.items.len == 0) {
        try w.print("DAILY CHECK: within{s}\n", .{aged});
    } else try w.print("DAILY CHECK: ALERT - {s}{s}\n", .{ try std.mem.join(arena, "; ", alerts.items), aged });
    return .{ .tripped_rows = res.trippedRows(), .trimmed_cycles = tc, .trimmed_wall = tw, .groups = groups.items, .host_changed = changed, .alerts = alerts.items };
}

// ---------------------------------------------------------------------------

const testing = std.testing;

fn rec(a: Allocator, engine: journal.EngineName, workload: []const u8, run: u32, wall: f64, instr: u64, cycles: u64) !journal.Record {
    return .{
        .format = journal.format_name,
        .round = 15,
        .time = "2026-12-20T09:00:00Z",
        .host = .{ .name = "linux-1", .os = "Linux", .arch = "x86_64", .cpu = "AMD", .cores = 32, .memory_bytes = 1 },
        .engine = .{ .name = engine, .version = if (engine == .crane) "today" else if (engine == .crane_control) "yesterday" else "anchor", .build = "release", .commit = "c", .optimize = "o", .v8 = "v8", .binary = "/b/crane", .binary_sha256 = "abababababababababababababababababababababababababababababababab", .flags = &.{} },
        .page = "workloads/p.html",
        .workload = workload,
        .kind = .timed,
        .run = run,
        .status = .ok,
        .ops = 10,
        .wall_ms = try a.dupe(f64, &.{wall}),
        .cpu_ms = wall,
        .instructions = instr,
        .cycles = cycles,
        .memory = .{ .footprint_start = 1, .footprint_end = 1, .footprint_peak = 1, .resident_end = 1, .processes = 1 },
    };
}

/// A round: `rows` workloads, five launches a side; each row's tip wall and
/// cycles scaled by its factors.
const Row = struct { workload: []const u8, wall: f64 = 1, cycles: f64 = 1 };

fn round(a: Allocator, rows: []const Row) ![]const journal.Record {
    var out: std.ArrayList(journal.Record) = .empty;
    for (rows) |row| {
        var run: u32 = 0;
        while (run < 5) : (run += 1) {
            const j = 1 + 0.001 * @as(f64, @floatFromInt(run));
            try out.append(a, try rec(a, .crane, row.workload, run, 10 * j * row.wall, 1_000_000, @intFromFloat(2e6 * j * row.cycles)));
            try out.append(a, try rec(a, .crane_control, row.workload, run, 10 * j, 1_000_000, @intFromFloat(2e6 * j)));
            try out.append(a, try rec(a, .crane_base, row.workload, run, 11 * j, 1_000_000, @intFromFloat(2.2e6 * j)));
        }
    }
    return out.items;
}

test "#692 daily: a quiet round reads within; a 4% wait on one three-row subsystem alerts there though no row trips and the suite's trimmed means read within" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var rows: std.ArrayList(Row) = .empty;
    var i: usize = 0;
    while (i < 60) : (i += 1) try rows.append(a, .{ .workload = try std.fmt.allocPrint(a, "dom.r{d}", .{i}) });
    try rows.appendSlice(a, &.{ .{ .workload = "fetch.a" }, .{ .workload = "xhr.a" }, .{ .workload = "storage.a" }, .{ .workload = "storage.b" }, .{ .workload = "storage.c" } });
    const store: fences.Store = .{};
    const calm = try cost.passOfEngines(a, try round(a, rows.items), .crane, .crane_control);
    var out: Io.Writer.Allocating = .init(a);
    const r0 = try check(a, &out.writer, &calm, &store, "linux-1 6.8.0 AMD", "linux-1 6.8.0 AMD", null, &.{});
    try testing.expect(!r0.alert());
    try testing.expect(std.mem.indexOf(u8, out.written(), "DAILY CHECK: within\n") != null);
    try testing.expect(std.mem.indexOf(u8, out.written(), "fetch + xhr 1.0000 (2)") != null);
    try testing.expect(std.mem.indexOf(u8, out.written(), "workers not read (0 rows)") != null);
    try testing.expect(std.mem.indexOf(u8, out.written(), "host: as the last round") != null);
    // storage waits 4%: under every row's floor (1.05), within the trimmed
    // means, over its group's 1.03.
    for (rows.items) |*r| if (std.mem.startsWith(u8, r.workload, "storage.")) {
        r.wall = 1.04;
    };
    const wait = try cost.passOfEngines(a, try round(a, rows.items), .crane, .crane_control);
    var out2: Io.Writer.Allocating = .init(a);
    const r1 = try check(a, &out2.writer, &wait, &store, null, null, null, &.{});
    try testing.expect(r1.alert());
    try testing.expectEqual(@as(usize, 0), r1.tripped_rows);
    try testing.expect(r1.trimmed_wall.? <= trimmed_bar);
    try testing.expect(std.mem.indexOf(u8, out2.written(), "storage 1.0400 (3) - OVER") != null);
    try testing.expect(std.mem.indexOf(u8, out2.written(), "DAILY CHECK: ALERT - storage waits 1.0400 in wall time\n") != null);
}

test "a restart leaves the host as it was: its memory moves by a few MB; a new kernel, another governor or less memory is a change, and the page says on which day (GitHub #1188)" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const store: fences.Store = .{};
    const pass = try cost.passOfEngines(a, try round(a, &.{ .{ .workload = "dom.a" }, .{ .workload = "dom.b" } }), .crane, .crane_control);
    const was = "host=h kernel=7.0.0-48-generic cpu=AMD RYZEN AI MAX+ 395 w/ Radeon 8060S microcode=0xb700037 smt=1 governor=powersave boost=1 nmi_watchdog=0 perf_event_paranoid=1 cpus=32 mem_kb=128643036\n";
    for ([_]struct { []const u8, []const u8, bool }{
        // The rounds on either side of a restart, 25L and 26L.
        .{ "mem_kb=128643036", "mem_kb=128648860", false },
        .{ "mem_kb=128643036", "mem_kb=125000000", true },
        .{ "7.0.0-48-generic", "7.0.0-51-generic", true },
        .{ "governor=powersave", "governor=performance", true },
    }) |c| {
        const now = try std.mem.replaceOwned(u8, a, was, c[0], c[1]);
        var out: Io.Writer.Allocating = .init(a);
        const r = try check(a, &out.writer, &pass, &store, now, was, null, &.{});
        try testing.expectEqual(c[2], r.host_changed);
        try testing.expect(std.mem.indexOf(u8, out.written(), if (c[2]) "taken within it (the page says on which day the machine changed)\n" else "host: as the last round (host=h kernel=") != null);
    }
}

test "slow rows of a build that could use less than nine tenths of its counted profile: the check says so before anybody looks for a change (GitHub #1703)" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const store: fences.Store = .{};
    // The share, whether a row is slow, what the check says of the profile, and its last line.
    for ([_]struct { ?f64, bool, []const u8, []const u8 }{
        .{ 80.5, true, "  counted profile: this build could use 80.5 percent of it, less than 90: a slow row may be the profile's and no change's. Record it again and time the two builds before a change is looked for\n", "DAILY CHECK: ALERT - 1 rows over the quiet bars; the counted profile fits 80.5 percent, less than 90\n" },
        .{ 80.5, false, "  counted profile: this build could use 80.5 percent of it, less than 90", "DAILY CHECK: within; the counted profile fits 80.5 percent, less than 90\n" },
        .{ 97, true, "  counted profile: this build could use 97.0 percent of it\n", "DAILY CHECK: ALERT - 1 rows over the quiet bars\n" },
        .{ null, false, "", "DAILY CHECK: within\n" },
    }) |c| {
        // So many rows that the one slow one is none of the suite's trimmed means.
        var rows: [60]Row = undefined;
        for (&rows, 0..) |*row, i| row.* = .{ .workload = try std.fmt.allocPrint(a, "dom.r{d}", .{i}), .cycles = if (c[1] and i == 0) 1.2 else 1 };
        const records = try a.dupe(journal.Record, try round(a, &rows));
        // The last round's console had another share: today's is the one that counts.
        for (records) |*r| r.engine.counted = if (r.engine.name == .crane) c[0] else 99;
        const pass = try cost.passOfEngines(a, records, .crane, .crane_control);
        var out: Io.Writer.Allocating = .init(a);
        const r = try check(a, &out.writer, &pass, &store, null, null, null, &.{});
        try testing.expectEqual(c[1], r.alert());
        if (std.mem.indexOf(u8, out.written(), c[2]) == null or !std.mem.endsWith(u8, out.written(), c[3])) {
            std.debug.print("not as it should be:\n{s}", .{out.written()});
            return error.SaysAnother;
        }
        if (c[0] == null) try testing.expect(std.mem.indexOf(u8, out.written(), "counted profile") == null);
    }
}

test "#692 daily: a 2% shift over the whole suite alerts on the trimmed means; a row over the quiet bar trips; a changed host is a bridge; the anchor is read for the long view only" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var rows: std.ArrayList(Row) = .empty;
    var i: usize = 0;
    while (i < 60) : (i += 1) try rows.append(a, .{ .workload = try std.fmt.allocPrint(a, "dom.r{d}", .{i}), .cycles = 1.02, .wall = 1.02 });
    rows.items[0].cycles = 1.20;
    const store: fences.Store = .{};
    const records = try round(a, rows.items);
    const pass = try cost.passOfEngines(a, records, .crane, .crane_control);
    const anchor = try cost.passOfEngines(a, records, .crane, .crane_base);
    var out: Io.Writer.Allocating = .init(a);
    const r = try check(a, &out.writer, &pass, &store, "linux-1 6.8.1 AMD", "linux-1 6.8.0 AMD", &anchor, &.{
        .{ .browser = .chrome, .since = 27, .tests = 364, .instructions = 1.0021, .cycles = 1.0043, .time = 1.012 },
    });
    try testing.expect(std.mem.indexOf(u8, out.written(), "Chrome beside its own figures since round 27, where nothing they rest on has moved (judged by nothing): instructions 1.0021, cycles 1.0043, wall 1.0120, over 364 tests\n") != null);
    const text = out.written();
    try testing.expect(r.alert());
    try testing.expectEqual(@as(usize, 1), r.tripped_rows);
    try testing.expect(r.host_changed);
    try testing.expect(std.mem.indexOf(u8, text, "TRIPPED  dom.r0  cycles 1.200 over 1.150") != null);
    try testing.expect(std.mem.indexOf(u8, text, "cycles 1.0200 over 60 rows - OVER") != null);
    try testing.expect(std.mem.indexOf(u8, text, "host: CHANGED since the last round - a bridge") != null);
    try testing.expect(std.mem.indexOf(u8, text, "against the anchor anchor (the long view, judged by nothing)") != null);
    try testing.expect(std.mem.indexOf(u8, text, "DAILY CHECK: ALERT - 1 rows over the quiet bars; the trimmed cycles geomean 1.0200 over 1.01; the trimmed wall geomean 1.0200 over 1.01\n") != null);
}
