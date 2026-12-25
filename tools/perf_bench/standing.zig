//! Which of a browser's figures stand, and which a round has to make again
//! (GitHub #1162).
//!
//! A browser's figures for a page are as good as on the day they were made
//! while nothing has moved that they rest on: the browser (its version, its
//! binary, its flags), the machine, the files that the page was served, and
//! the settings of the run, the code that measures it among them. A row says
//! all of that of itself (journal.zig `Record`), so a round asks the rounds
//! before it, and runs a browser again on the pages where one of these moved
//! and on no other. A machine that drifts moves none of them: once a week a
//! browser runs on every page.
//!
//! Crane's own builds are not asked. A round is about them, and each of them
//! runs on every page. Nor is a page that a browser never runs (`--skip`, an
//! `mcp` page): the runner says so in rows of the round itself.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const window_common = @import("window_common");
const journal = @import("journal.zig");
const chart = @import("chart.zig");
const report = @import("report.zig");
const stats = @import("stats.zig");

/// After so many days a browser runs on every page again, changed or not.
pub const full_days = 7;

/// Why a browser runs a page again.
pub const Why = enum {
    /// It has no figure of the page, or one from before rows said what they rest on.
    unmeasured,
    browser,
    machine,
    settings,
    files,
    /// Nothing moved, and the oldest of its figures is a week old.
    week,

    pub fn text(why: Why) []const u8 {
        return switch (why) {
            .unmeasured => "no figure yet",
            .browser => "the browser changed",
            .machine => "the machine changed",
            .settings => "the settings or the measuring changed",
            .files => "the page changed",
            .week => "the weekly round",
        };
    }
};

/// A browser as this round would start it.
pub const Browser = struct {
    name: journal.EngineName,
    version: []const u8,
    binary_sha256: []const u8,
    flags: []const []const u8,
};

/// The files below tests/perf as they are now, each by its digest
/// (`journal.Input`); null for one that is gone.
pub const Files = struct {
    ctx: *anyopaque,
    digest: *const fn (ctx: *anyopaque, file: []const u8) ?[]const u8,
};

/// What a round of today rests on.
pub const Today = struct {
    round: u32,
    /// US Eastern, in days since 1970-01-01.
    day: i64,
    host: journal.Host,
    /// The suite's pages, each with the run's settings as its rows say them.
    pages: []const Page,
    browsers: []const Browser,
    files: Files,
    /// The pages that a browser never runs.
    left_out: []const LeftOut = &.{},

    pub const Page = struct { page: []const u8, settings: []const u8 };
    pub const LeftOut = struct { browser: journal.EngineName, page: []const u8 };

    fn leavesOut(t: *const Today, browser: journal.EngineName, page: []const u8) bool {
        for (t.left_out) |l| if (l.browser == browser and std.mem.eql(u8, l.page, page)) return true;
        return false;
    }
};

/// A page of a browser: the round its newest figures are of (null: it has
/// none), and why they do not stand (null: they do).
pub const Verdict = struct { page: []const u8, round: ?u32, why: ?Why };

pub const Plan = struct {
    browser: journal.EngineName,
    pages: []const Verdict,

    /// How many pages it runs again.
    pub fn again(p: *const Plan) usize {
        var n: usize = 0;
        for (p.pages) |v| if (v.why != null) {
            n += 1;
        };
        return n;
    }
};

/// The plan of each of `today`'s browsers, over the rows of the rounds before.
pub fn plan(arena: Allocator, records: []const journal.Record, today: *const Today) ![]const Plan {
    // A page's newest row of each browser. The rows of one round say the same of what they rest on, but for a launch that
    // ended before the page had asked for all of it.
    var newest: std.StringHashMapUnmanaged(std.EnumArray(journal.EngineName, ?*const journal.Record)) = .empty;
    for (records) |*r| {
        if (r.engine.name.isCrane() or r.round >= today.round) continue;
        const page = try newest.getOrPut(arena, r.page);
        if (!page.found_existing) page.value_ptr.* = .initFill(null);
        const held = page.value_ptr.getPtr(r.engine.name);
        if (held.*) |h| if (r.round < h.round or (r.round == h.round and served(r) <= served(h))) continue;
        held.* = r;
    }
    const plans = try arena.alloc(Plan, today.browsers.len);
    for (today.browsers, plans) |*b, *p| {
        var pages: std.ArrayList(Verdict) = .empty;
        var oldest = today.day;
        for (today.pages) |*page| {
            if (today.leavesOut(b.name, page.page)) continue;
            const r = if (newest.getPtr(page.page)) |of| of.get(b.name) else null;
            const why = if (r) |x| whyAgain(x, b, page, today) else Why.unmeasured;
            if (why == null) oldest = @min(oldest, easternDay(r.?.time) orelse today.day);
            try pages.append(arena, .{ .page = page.page, .round = if (r) |x| x.round else null, .why = why });
        }
        if (today.day - oldest >= full_days) for (pages.items) |*v| {
            if (v.why == null) v.why = .week;
        };
        p.* = .{ .browser = b.name, .pages = pages.items };
    }
    return plans;
}

fn served(r: *const journal.Record) usize {
    return if (r.inputs) |inputs| inputs.len else 0;
}

/// What of `r` is not as it was, for a browser that would run its page now;
/// null where nothing moved. A test that the browser failed is no reason: it
/// would fail again, and a timeout costs ten minutes.
fn whyAgain(r: *const journal.Record, b: *const Browser, page: *const Today.Page, today: *const Today) ?Why {
    const inputs = r.inputs orelse return .unmeasured;
    const settings = r.settings orelse return .unmeasured;
    if (!std.mem.eql(u8, r.engine.version, b.version) or !std.mem.eql(u8, r.engine.binary_sha256, b.binary_sha256) or !sameList(r.engine.flags, b.flags)) return .browser;
    if (!sameMachine(&r.host, &today.host)) return .machine;
    if (!std.mem.eql(u8, settings, page.settings)) return .settings;
    // A launch that ended before the page was asked for measured nothing.
    const asked = for (inputs) |in| {
        if (std.mem.eql(u8, in.file, page.page)) break true;
    } else false;
    if (!asked) return .unmeasured;
    for (inputs) |in| {
        const now = today.files.digest(today.files.ctx, in.file) orelse return .files;
        if (!std.mem.eql(u8, now, in.sha)) return .files;
    }
    return null;
}

fn sameList(a: []const []const u8, b: []const []const u8) bool {
    if (a.len != b.len) return false;
    for (a, b) |x, y| if (!std.mem.eql(u8, x, y)) return false;
    return true;
}

/// Whether two hosts are one machine as it was. A row from before the
/// machine's tuning was recorded says nothing of it.
pub fn sameMachine(a: *const journal.Host, b: *const journal.Host) bool {
    for ([_][2][]const u8{ .{ a.name, b.name }, .{ a.os, b.os }, .{ a.arch, b.arch }, .{ a.cpu, b.cpu } }) |pair| {
        if (!std.mem.eql(u8, pair[0], pair[1])) return false;
    }
    if (a.tuning) |x| if (b.tuning) |y| if (!std.mem.eql(u8, x, y)) return false;
    return a.cores == b.cores and sameMemory(a.memory_bytes, b.memory_bytes);
}

/// Whether two amounts are one machine's memory. What a kernel leaves for use
/// is a few MB more or less after each start.
pub fn sameMemory(a: u64, b: u64) bool {
    return @max(a, b) - @min(a, b) <= a / 100;
}

/// How many runs a round makes: `runs`, or fewer, `least` at least, where it
/// would make more than `launches` launches (0: no limit). A day on which
/// every browser runs on every page has three times the launches of one of
/// Crane alone.
pub fn runsOf(runs: u32, least: u32, launches: u32, a_run: usize) u32 {
    if (launches == 0 or a_run == 0) return runs;
    return @max(@as(u32, @intCast(@min(launches / a_run, runs))), @min(least, runs));
}

/// As many pages of one reason are named; more are counted.
const named_pages = 6;

/// The plan as the round's log says it, a line a browser.
pub fn write(w: *Io.Writer, plans: []const Plan) Io.Writer.Error!void {
    for (plans) |*p| {
        const again = p.again();
        try w.print("{s}: ", .{p.browser.label()});
        if (again == 0) {
            try w.writeAll("no page again.");
        } else {
            if (again == p.pages.len) try w.writeAll("every page again:") else try w.print("{d} of {d} pages again:", .{ again, p.pages.len });
            // Each reason once, where its first page is.
            var first = true;
            for (p.pages, 0..) |v, i| {
                const why = v.why orelse continue;
                const said = for (p.pages[0..i]) |before| {
                    if (before.why == why) break true;
                } else false;
                if (said) continue;
                try w.print("{s} {s}", .{ if (first) "" else ";", why.text() });
                first = false;
                var n: usize = 0;
                for (p.pages) |x| if (x.why == why) {
                    n += 1;
                };
                if (n == p.pages.len) continue;
                if (n > named_pages) {
                    try w.print(" ({d} pages)", .{n});
                    continue;
                }
                var sep: []const u8 = " (";
                for (p.pages) |x| if (x.why == why) {
                    try w.print("{s}{s}", .{ sep, x.page });
                    sep = ", ";
                };
                try w.writeByte(')');
            }
            try w.writeByte('.');
        }
        if (again < p.pages.len) {
            try w.print(" {d} stand:", .{p.pages.len - again});
            // Each round once, the oldest first.
            var after: ?u32 = null;
            while (true) {
                var round: ?u32 = null;
                for (p.pages) |v| if (v.why == null and (after == null or v.round.? > after.?)) {
                    round = @min(round orelse v.round.?, v.round.?);
                };
                const r = round orelse break;
                var n: usize = 0;
                for (p.pages) |v| if (v.why == null and v.round.? == r) {
                    n += 1;
                };
                try w.print("{s} {d} from round {d}", .{ if (after == null) "" else ",", n, r });
                after = r;
            }
            try w.writeByte('.');
        }
        try w.writeByte('\n');
    }
}

/// What a browser's figures did in a round where nothing that they rest on
/// had moved: the round's over the ones that stood before it, as geometric
/// means over `tests`. That is the machine's drift, for the week's round.
pub const Drift = struct {
    browser: journal.EngineName,
    /// The oldest round among those it is held against.
    since: u32,
    tests: usize,
    instructions: ?f64,
    cycles: ?f64,
    time: ?f64,
};

/// Each browser's drift in `round`; none of one that ran only what had moved.
pub fn drift(arena: Allocator, m: *const report.Model, round: u32) ![]const Drift {
    var out: std.ArrayList(Drift) = .empty;
    for (std.enums.values(journal.EngineName)) |browser| {
        if (browser.isCrane()) continue;
        var ratios: [3]std.ArrayList(f64) = @splat(.empty);
        var since = round;
        var tests: usize = 0;
        for (m.cells) |*now| {
            if (now.round != round or now.engine != browser or now.ok == 0) continue;
            var before: ?*const report.Cell = null;
            for (m.cells) |*c| {
                if (c.engine != browser or c.round >= round or !std.mem.eql(u8, c.workload, now.workload)) continue;
                if (before == null or c.round > before.?.round) before = c;
            }
            const was = before orelse continue;
            if (was.ok == 0 or !unmoved(was, now)) continue;
            tests += 1;
            since = @min(since, was.round);
            for (&ratios, [_][2]?f64{
                .{ now.instr_per_sample, was.instr_per_sample },
                .{ now.cycles_per_sample, was.cycles_per_sample },
                .{ now.time_ms, was.time_ms },
            }) |*list, pair| {
                const x = pair[0] orelse continue;
                const y = pair[1] orelse continue;
                if (x > 0 and y > 0) try list.append(arena, x / y);
            }
        }
        if (tests == 0) continue;
        try out.append(arena, .{
            .browser = browser,
            .since = since,
            .tests = tests,
            .instructions = stats.geometricMean(ratios[0].items),
            .cycles = stats.geometricMean(ratios[1].items),
            .time = stats.geometricMean(ratios[2].items),
        });
    }
    return out.items;
}

/// Whether two rows of a browser rest on the same.
fn unmoved(a: *const report.Cell, b: *const report.Cell) bool {
    const x = a.inputs orelse return false;
    const y = b.inputs orelse return false;
    if (!std.mem.eql(u8, a.version, b.version) or !std.mem.eql(u8, a.engine_info.binary_sha256, b.engine_info.binary_sha256)) return false;
    if (!sameList(a.engine_info.flags, b.engine_info.flags) or !sameMachine(&a.host, &b.host)) return false;
    if (!std.mem.eql(u8, a.settings orelse return false, b.settings orelse return false) or x.len != y.len) return false;
    for (x) |in| {
        const same = for (y) |other| {
            if (std.mem.eql(u8, in.file, other.file)) break std.mem.eql(u8, in.sha, other.sha);
        } else false;
        if (!same) return false;
    }
    return true;
}

/// The US Eastern day of a row's time.
pub fn easternDay(time: []const u8) ?i64 {
    const day = chart.dayOf(time) orelse return null;
    if (time.len < 13) return day;
    const hour = std.fmt.parseInt(i64, time[11..13], 10) catch return day;
    const utc = day * std.time.s_per_day + hour * 3600;
    return @divFloor(utc + window_common.easternOffsetHours(utc) * 3600, std.time.s_per_day);
}

const testing = std.testing;

const sha_a = "abababababababababababababababababababababababababababababababab";
const sha_b = "cdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcd";
const linux: journal.Host = .{ .name = "h", .os = "Ubuntu 26.04.1 LTS (Linux 7.0.0-48-generic)", .arch = "x86_64", .cpu = "AMD", .cores = 32, .memory_bytes = 131_736_432_640, .tuning = "microcode=0xb700037 smt=1 governor=powersave boost=1" };
const flags = [_][]const u8{ "--headless=new", "--user-data-dir=<profile>" };
const chrome: Browser = .{ .name = .chrome, .version = "160", .binary_sha256 = sha_a, .flags = &flags };
const firefox: Browser = .{ .name = .firefox, .version = "162", .binary_sha256 = sha_a, .flags = &flags };

/// A made-up tree: each file's digest is its name's, but for the ones that
/// `changed` names.
const Tree = struct {
    changed: []const []const u8 = &.{},
    gone: []const []const u8 = &.{},

    fn digest(ctx: *anyopaque, file: []const u8) ?[]const u8 {
        const t: *const Tree = @ptrCast(@alignCast(ctx));
        for (t.gone) |g| if (std.mem.eql(u8, g, file)) return null;
        for (t.changed) |c| if (std.mem.eql(u8, c, file)) return "ffffffffffffffff";
        return "0000000000000000";
    }

    fn files(t: *Tree) Files {
        return .{ .ctx = t, .digest = digest };
    }
};

const three = [_]Today.Page{ .{ .page = "one.html", .settings = "s" }, .{ .page = "two.html", .settings = "s" }, .{ .page = "three.html", .settings = "s" } };

/// A browser's row of a page in a round of a December day, a run of each test.
fn row(round: u32, comptime day: []const u8, b: Browser, page: []const u8) journal.Record {
    return .{
        .format = journal.format_name,
        .round = round,
        .time = "2026-12-" ++ day ++ "T10:00:00Z",
        .host = linux,
        .engine = .{ .name = b.name, .version = b.version, .build = "b", .binary = "/b", .binary_sha256 = b.binary_sha256, .flags = b.flags },
        .page = page,
        .workload = "t.a",
        .kind = .timed,
        .run = 0,
        .status = .ok,
        .inputs = switch (page[1]) {
            // Each page, the harness, and a script that two of them share.
            'n' => &.{ .{ .file = "one.html", .sha = "0000000000000000" }, .{ .file = "harness.js", .sha = "0000000000000000" } },
            'w' => &.{ .{ .file = "two.html", .sha = "0000000000000000" }, .{ .file = "harness.js", .sha = "0000000000000000" }, .{ .file = "shared.js", .sha = "0000000000000000" } },
            else => &.{ .{ .file = "three.html", .sha = "0000000000000000" }, .{ .file = "harness.js", .sha = "0000000000000000" }, .{ .file = "shared.js", .sha = "0000000000000000" } },
        },
        .settings = "s",
    };
}

fn december(day: i64) i64 {
    return easternDay("2026-12-01T12:00:00Z").? + day - 1;
}

/// Both browsers on all three pages in round 27, on December 24.
fn everyPage() [6]journal.Record {
    var out: [6]journal.Record = undefined;
    for ([_]Browser{ chrome, firefox }, 0..) |b, i| for (three, 0..) |p, k| {
        out[3 * i + k] = row(27, "24", b, p.page);
    };
    return out;
}

fn expectPlan(p: Plan, expected: [3]?Why, rounds: [3]?u32) !void {
    try testing.expectEqual(expected.len, p.pages.len);
    for (p.pages, expected, rounds, three) |v, why, round, page| {
        try testing.expectEqualStrings(page.page, v.page);
        try testing.expectEqual(why, v.why);
        try testing.expectEqual(round, v.round);
    }
}

test "a browser runs again on the page that changed, on the pages of a script that changed, and on no other" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const records = everyPage();
    var tree: Tree = .{};
    var today: Today = .{ .round = 28, .day = december(25), .host = linux, .pages = &three, .browsers = &.{ chrome, firefox }, .files = tree.files() };
    // Nothing has moved: every figure stands.
    for (try plan(a, &records, &today)) |p| {
        try expectPlan(p, .{ null, null, null }, .{ 27, 27, 27 });
        try testing.expectEqual(@as(usize, 0), p.again());
    }
    tree.changed = &.{"two.html"};
    for (try plan(a, &records, &today)) |p| {
        try expectPlan(p, .{ null, .files, null }, .{ 27, 27, 27 });
        try testing.expectEqual(@as(usize, 1), p.again());
    }
    tree.changed = &.{"shared.js"};
    for (try plan(a, &records, &today)) |p| try expectPlan(p, .{ null, .files, .files }, .{ 27, 27, 27 });
    // The harness is in every page. A file that is gone is a change too.
    tree.changed = &.{"harness.js"};
    for (try plan(a, &records, &today)) |p| try expectPlan(p, .{ .files, .files, .files }, .{ 27, 27, 27 });
    tree = .{ .gone = &.{"one.html"} };
    for (try plan(a, &records, &today)) |p| try expectPlan(p, .{ .files, null, null }, .{ 27, 27, 27 });
}

test "a changed browser, another machine and other settings leave nothing standing; the browser beside it is not touched" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const records = everyPage();
    var tree: Tree = .{};
    const updated: Browser = .{ .name = .chrome, .version = "161", .binary_sha256 = sha_b, .flags = &flags };
    var today: Today = .{ .round = 28, .day = december(25), .host = linux, .pages = &three, .browsers = &.{ updated, firefox }, .files = tree.files() };
    const plans = try plan(a, &records, &today);
    try expectPlan(plans[0], .{ .browser, .browser, .browser }, .{ 27, 27, 27 });
    try expectPlan(plans[1], .{ null, null, null }, .{ 27, 27, 27 });
    // The same version from another binary, and the same binary with another flag.
    for ([_]Browser{ .{ .name = .chrome, .version = "160", .binary_sha256 = sha_b, .flags = &flags }, .{ .name = .chrome, .version = "160", .binary_sha256 = sha_a, .flags = flags[0..1] } }) |other| {
        today.browsers = &.{other};
        try expectPlan((try plan(a, &records, &today))[0], .{ .browser, .browser, .browser }, .{ 27, 27, 27 });
    }
    // Another kernel or another governor is another machine; a few pages of memory more after a start are not.
    today.browsers = &.{chrome};
    var moved = linux;
    moved.os = "Ubuntu 26.04.1 LTS (Linux 7.0.0-51-generic)";
    today.host = moved;
    try expectPlan((try plan(a, &records, &today))[0], .{ .machine, .machine, .machine }, .{ 27, 27, 27 });
    moved = linux;
    moved.tuning = "microcode=0xb700037 smt=1 governor=performance boost=1";
    today.host = moved;
    try expectPlan((try plan(a, &records, &today))[0], .{ .machine, .machine, .machine }, .{ 27, 27, 27 });
    moved = linux;
    moved.memory_bytes -= 5_963_776;
    today.host = moved;
    try expectPlan((try plan(a, &records, &today))[0], .{ null, null, null }, .{ 27, 27, 27 });
    // The run's settings, of one page.
    today.host = linux;
    today.pages = &.{ three[0], .{ .page = "two.html", .settings = "other" }, three[2] };
    try expectPlan((try plan(a, &records, &today))[0], .{ null, .settings, null }, .{ 27, 27, 27 });
}

test "a figure stands from the newest round that ran the page; one from before the rows said what they rest on does not" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tree: Tree = .{ .changed = &.{"two.html"} };
    // Round 28 ran two.html again, as it is now.
    var again = row(28, "25", chrome, "two.html");
    again.inputs = &.{ .{ .file = "two.html", .sha = "ffffffffffffffff" }, .{ .file = "harness.js", .sha = "0000000000000000" } };
    var today: Today = .{ .round = 29, .day = december(26), .host = linux, .pages = &three, .browsers = &.{chrome}, .files = tree.files() };
    const records = everyPage() ++ [_]journal.Record{again};
    try expectPlan((try plan(a, &records, &today))[0], .{ null, null, null }, .{ 27, 28, 27 });
    // A round's own rows are no round before it.
    today.round = 28;
    try expectPlan((try plan(a, &records, &today))[0], .{ null, .files, null }, .{ 27, 27, 27 });
    // Rows from before, a page that nobody ran, and a launch that ended before the page was asked for.
    today.round = 29;
    var before = everyPage();
    for (&before) |*r| {
        r.inputs = null;
        r.settings = null;
    }
    try expectPlan((try plan(a, &before, &today))[0], .{ .unmeasured, .unmeasured, .unmeasured }, .{ 27, 27, 27 });
    try expectPlan((try plan(a, records[0..1], &today))[0], .{ null, .unmeasured, .unmeasured }, .{ 27, null, null });
    var never = row(27, "24", chrome, "one.html");
    never.inputs = &.{};
    never.status = .crash;
    never.message = "the engine exited before the page finished";
    try expectPlan((try plan(a, &.{never}, &today))[0], .{ .unmeasured, .unmeasured, .unmeasured }, .{ 27, null, null });
}

test "a test that a browser failed stands as well: it would fail again, and a timeout costs ten minutes" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var tree: Tree = .{};
    var records = everyPage();
    records[1].status = .timeout;
    records[1].message = "no result in 600 s";
    const today: Today = .{ .round = 28, .day = december(25), .host = linux, .pages = &three, .browsers = &.{chrome}, .files = tree.files() };
    try expectPlan((try plan(arena.allocator(), &records, &today))[0], .{ null, null, null }, .{ 27, 27, 27 });
}

test "once a week every page: from the seventh day after its oldest figure on, and a week from there again" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tree: Tree = .{};
    // one.html and three.html are of December 24, two.html of the 28th.
    var records = everyPage() ++ [_]journal.Record{row(31, "28", chrome, "two.html")};
    var today: Today = .{ .round = 33, .day = december(30), .host = linux, .pages = &three, .browsers = &.{ chrome, firefox }, .files = tree.files() };
    for (try plan(a, &records, &today), [_]u32{ 31, 27 }) |p, two| try expectPlan(p, .{ null, null, null }, .{ 27, two, 27 });
    // The day counts, not the hour: a round that starts earlier in the morning than the week before is due as well.
    today.day = december(31);
    for (try plan(a, &records, &today), [_]u32{ 31, 27 }) |p, two| try expectPlan(p, .{ .week, .week, .week }, .{ 27, two, 27 });
    // A page that changed says so in that week too.
    tree.changed = &.{"two.html"};
    try expectPlan((try plan(a, &records, &today))[1], .{ .week, .files, .week }, .{ 27, 27, 27 });
    // After it nothing is older than that day.
    tree.changed = &.{};
    const full = [_]journal.Record{ row(33, "31", chrome, "one.html"), row(33, "31", chrome, "two.html"), row(33, "31", chrome, "three.html") };
    today = .{ .round = 34, .day = december(32), .host = linux, .pages = &three, .browsers = &.{chrome}, .files = tree.files() };
    try expectPlan((try plan(a, &(records ++ full), &today))[0], .{ null, null, null }, .{ 33, 33, 33 });
}

test "a page that a browser never runs is no page of its plan" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var tree: Tree = .{};
    const records = everyPage();
    const today: Today = .{ .round = 28, .day = december(25), .host = linux, .pages = &three, .browsers = &.{ chrome, firefox }, .files = tree.files(), .left_out = &.{.{ .browser = .firefox, .page = "two.html" }} };
    const plans = try plan(arena.allocator(), &records, &today);
    try expectPlan(plans[0], .{ null, null, null }, .{ 27, 27, 27 });
    try testing.expectEqual(@as(usize, 2), plans[1].pages.len);
    for (plans[1].pages, [_][]const u8{ "one.html", "three.html" }) |v, page| {
        try testing.expectEqualStrings(page, v.page);
        try testing.expectEqual(@as(?Why, null), v.why);
    }
}

test "the runs of a round: all of them while it is Crane's, fewer where the browsers are many, never under the least" {
    // 78 pages: two builds of Crane; with three pages of four browsers; with half of all; with all.
    for ([_][2]usize{ .{ 156, 5 }, .{ 168, 5 }, .{ 234, 4 }, .{ 312, 3 }, .{ 468, 3 } }) |c| try testing.expectEqual(@as(u32, @intCast(c[1])), runsOf(5, 3, 1000, c[0]));
    // No limit asked for, and none that would raise the runs.
    try testing.expectEqual(@as(u32, 5), runsOf(5, 3, 0, 468));
    try testing.expectEqual(@as(u32, 2), runsOf(2, 3, 1000, 468));
}

test "the round's log says of each browser which pages it runs again and why, and from when the others stand" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var out: Io.Writer.Allocating = .init(a);
    try write(&out.writer, &.{
        .{ .browser = .chrome, .pages = &.{ .{ .page = "one.html", .round = 27, .why = null }, .{ .page = "two.html", .round = 28, .why = .files }, .{ .page = "three.html", .round = null, .why = .unmeasured }, .{ .page = "four.html", .round = 28, .why = null }, .{ .page = "five.html", .round = 27, .why = null } } },
        .{ .browser = .firefox, .pages = &.{ .{ .page = "one.html", .round = 27, .why = null }, .{ .page = "two.html", .round = 27, .why = null } } },
        .{ .browser = .ladybird, .pages = &.{ .{ .page = "one.html", .round = 27, .why = .machine }, .{ .page = "two.html", .round = 27, .why = .machine } } },
        .{ .browser = .lightpanda, .pages = &.{ .{ .page = "one.html", .round = 27, .why = .week }, .{ .page = "two.html", .round = 27, .why = .week } } },
    });
    try testing.expectEqualStrings(
        \\Chrome: 2 of 5 pages again: the page changed (two.html); no figure yet (three.html). 3 stand: 2 from round 27, 1 from round 28.
        \\Firefox: no page again. 2 stand: 2 from round 27.
        \\Ladybird: every page again: the machine changed.
        \\Lightpanda: every page again: the weekly round.
        \\
    , out.written());
}

test "the week's round says how a browser's figures moved where nothing they rest on had: the machine's drift" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var records: std.ArrayList(journal.Record) = .empty;
    // Round 27: both browsers on three pages. Round 33: Chrome on all of them, a tenth more of everything, and Firefox on
    // two.html alone, which is another page by then.
    for (everyPage(), 0..) |r, i| {
        var x = r;
        x.workload = ([_][]const u8{ "t.a", "t.b", "t.c" })[i % 3];
        x.ops = 1;
        x.wall_ms = &.{ 10, 10 };
        x.cpu_ms = 10;
        x.instructions = 1_000_000;
        x.cycles = 400_000;
        try records.append(a, x);
        if (x.engine.name == .firefox and i % 3 != 1) continue;
        x.round = 33;
        x.time = "2026-12-31T10:00:00Z";
        x.wall_ms = &.{ 11, 11 };
        x.instructions = 1_100_000;
        x.cycles = 440_000;
        if (x.engine.name == .firefox) x.inputs = &.{ .{ .file = "two.html", .sha = "ffffffffffffffff" }, .{ .file = "harness.js", .sha = "0000000000000000" }, .{ .file = "shared.js", .sha = "0000000000000000" } };
        try records.append(a, x);
    }
    const m = try report.build(a, records.items);
    const drifts = try drift(a, &m, 33);
    try testing.expectEqual(@as(usize, 1), drifts.len);
    try testing.expectEqual(journal.EngineName.chrome, drifts[0].browser);
    try testing.expectEqual(@as(usize, 3), drifts[0].tests);
    try testing.expectEqual(@as(u32, 27), drifts[0].since);
    for ([_]?f64{ drifts[0].instructions, drifts[0].cycles, drifts[0].time }) |ratio| try testing.expectApproxEqAbs(@as(f64, 1.1), ratio.?, 1e-9);
    // The first round of a series has nothing before it.
    try testing.expectEqual(@as(usize, 0), (try drift(a, &m, 27)).len);
}
