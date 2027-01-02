//! /performance/: the Linux series' page (docs/performance.md, "The Linux
//! series"), from round 14L on, in plain numbers as bar charts: no percentage
//! and no ratio of Crane to another browser (the user, 2026-12-23, GitHub
//! #1057). Every engine is timed on one Linux server.
//!
//!   1. Four charts: wall time, memory, instructions and CPU cycles, the
//!      browsers in one fixed order (`shown`). Time, instructions and cycles
//!      are one repeat of each test that all of them finished, added up;
//!      memory is the page in the middle.
//!      Under them JetStream 3 and MotionMark (`writeSuite`, GitHub #1174, #2015), and
//!      before those Speedometer 3.1 (`writeSpeedometer`, GitHub #1173): its
//!      score, and the script's part of its time apart from the part that ends
//!      once the page is drawn.
//!   2. One switch between the four measures - radio inputs and `:has()`, no
//!      script - over what follows it: the kinds of work, Crane day by day,
//!      where Crane is behind Chrome or Firefox, and every test. All four are
//!      in the HTML.
//!   3. What changed since the build that ran beside Crane (`biggestChanges`).
//!   4. The latest week on a Mac, where Safari runs, beside Crane and the
//!      other major browsers that ran there.
//!   5. How it is measured, what a browser did not finish, versions and flags.
//!
//! **Crane is measured against every major browser, never against one alone**
//! (the user, 2026-12-26, GitHub #1639): where the page says that Crane is
//! behind, it asks Chrome and Firefox (`majors`) in each test, and says of each
//! of them how often it is behind too. Safari runs on macOS only: the page's top
//! says so, and the Mac's section has the same count for it. A test walks over
//! the whole page for a sentence that names Chrome without Firefox.
//!
//! **Where a browser's figures come from.** A daily round runs Crane on every
//! test, and another browser only where something has moved that its figure
//! rests on (standing.zig, GitHub #1162). So each figure of a browser is of
//! the newest round that ran its test (`Rows.standing`), and the page says
//! which where that is not the day's own.
//!
//! The page's rules and its script are page/style.css and page/script.js, its
//! picture is card.zig's, and the plain words for single tests are words.zig's.
//! The archived macOS series keeps its own page (`renderArchive`: the page
//! report.zig writes, under macos/).

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const html = @import("site_html");
const window_common = @import("window_common");
const journal = @import("journal.zig");
const stats = @import("stats.zig");
const report = @import("report.zig");
const chart = @import("chart.zig");
const card = @import("card.zig");
const suite = @import("suite.zig");
const words = @import("words.zig");
const standing = @import("standing.zig");
const speedometer = @import("speedometer.zig");
const suites = @import("suites.zig");
const counted_bar = @import("counted_bar");

const W = *Io.Writer;
const EngineName = journal.EngineName;
const Model = report.Model;
const Cell = report.Cell;

/// The browsers of the page, in its one order. Safari runs on macOS only, in
/// a section of its own.
pub const shown = [_]EngineName{ .crane, .chrome, .firefox, .ladybird, .lightpanda };

/// The major browsers that run on Linux. The page asks both wherever it says
/// how Crane compares, and their latest values are the lines across its days.
/// Safari, the third, is measured on a Mac (`writeMac`).
const majors = [_]EngineName{ .chrome, .firefox };

/// The page's four measures, in its order.
pub const Measure = enum {
    time,
    memory,
    instructions,
    cycles,

    /// The switch's value for it, and its panels' `data-m` (page/style.css
    /// shows the panels of the one that is checked).
    pub fn key(m: Measure) []const u8 {
        return switch (m) {
            .time => "t",
            .memory => "m",
            .instructions => "i",
            .cycles => "c",
        };
    }

    /// Its name on the switch.
    fn name(m: Measure) []const u8 {
        return switch (m) {
            .time => "Wall time",
            .memory => "Memory",
            .instructions => "Instructions",
            .cycles => "CPU cycles",
        };
    }

    /// The heading of its chart.
    fn title(m: Measure) []const u8 {
        return if (m == .memory) "Memory used" else m.name();
    }

    /// What follows a count of it in words, where its unit is no name of its own.
    fn noun(m: Measure) []const u8 {
        return switch (m) {
            .instructions => " instructions",
            .cycles => " cycles",
            .time, .memory => "",
        };
    }
};

const measures = std.enums.values(Measure);

/// One repeat of a test in `c`, in the measure's own unit (ms, bytes, counts):
/// the median repeat's wall time, or the run's instructions or cycles over its
/// repeats, each the median over the runs; memory is the footprint when the
/// test ends (the journal's `footprint_end`), not the settled one that cost
/// pairs read. Null where the test has no such figure - a page left alone has
/// no time - or it is nothing at all.
fn figure(c: *const Cell, m: Measure) ?f64 {
    if (c.ok == 0 or startMadeLonger(c)) return null;
    const v: f64 = switch (m) {
        .time => c.time_ms orelse return null,
        .memory => @floatFromInt(c.footprint orelse return null),
        .instructions => c.instr_per_sample orelse return null,
        .cycles => c.cycles_per_sample orelse return null,
    };
    return if (v > 0) v else null;
}

/// The rounds of the Linux series whose runner held the rows of all rounds
/// before while it started the browsers (GitHub #2711). A start is a fork of the
/// runner, which copies the page tables of what it holds: each start of each
/// browser was 20 ms longer in round 28L, 40 in 35L, and nothing says how much of
/// one. Round 33L timed every browser on every page, for which it read no rows.
/// From 36L on the runner gives them back first (runner.zig `Before`).
const rounds_of_longer_starts = [_]u32{ 28, 29, 30, 31, 32, 34, 35 };

fn startMadeLonger(c: *const Cell) bool {
    // The weeks on a Mac have rounds of their own.
    if (c.kind != .startup or std.mem.startsWith(u8, c.host.os, "macOS")) return false;
    return std.mem.indexOfScalar(u32, &rounds_of_longer_starts, c.round) != null;
}

/// How many calls one repeat of the test makes: `figure` over it is one
/// call's. Memory is the page's, however many calls it made.
fn calls(c: *const Cell, m: Measure) f64 {
    return if (m == .memory or c.ops == 0) 1 else @floatFromInt(c.ops);
}

/// One call of a test in `cell`; null where it has no figure of it.
fn oneCall(cell: ?*const Cell, m: Measure) ?f64 {
    const c = cell orelse return null;
    return (figure(c, m) orelse return null) / calls(c, m);
}

/// The least of them that are there.
fn leastOf(values: []const ?f64) ?f64 {
    var least: ?f64 = null;
    for (values) |value| if (value) |v| {
        least = @min(least orelse v, v);
    };
    return least;
}

/// A kind of work: a heading, and the groups of the suite in it (a test's
/// name up to its dot).
pub const Kind = struct { name: []const u8, groups: []const []const u8 };

pub const kinds = [_]Kind{
    .{ .name = "Changing the page", .groups = &.{"dom"} },
    .{ .name = "Finding elements", .groups = &.{"query"} },
    .{ .name = "Style and layout", .groups = &.{ "style", "layout" } },
    .{ .name = "Events and observers", .groups = &.{ "events", "observers", "signals" } },
    .{ .name = "Timers and errors", .groups = &.{ "timers", "exceptions" } },
    .{ .name = "Network and streams", .groups = &.{ "fetch", "xhr", "streams", "blob" } },
    .{ .name = "URLs, text and JSON", .groups = &.{ "url", "encoding", "json" } },
    .{ .name = "Images and canvases", .groups = &.{ "images", "canvas" } },
    .{ .name = "Loading pages", .groups = &.{ "parser", "load", "frames", "startup" } },
    // Lightpanda runs none of these, so no such test is in the charts yet: a
    // kind shows from its first test that every browser finished.
    .{ .name = "Storage and workers", .groups = &.{ "storage", "workers" } },
};

/// The groups that are no kind of work: the harness's own cost, memory rows
/// (a page's own, an idle page's, a chain's), and the tools of Crane's MCP
/// server, which no other browser has.
pub const kindless = [_][]const u8{ "overhead", "page", "memory", "a11y", "dump" };

fn groupOf(workload: []const u8) []const u8 {
    return workload[0 .. std.mem.indexOfScalar(u8, workload, '.') orelse workload.len];
}

fn inKind(kind: Kind, workload: []const u8) bool {
    return listHas(kind.groups, groupOf(workload));
}

fn listHas(list: []const []const u8, name: []const u8) bool {
    for (list) |x| if (std.mem.eql(u8, x, name)) return true;
    return false;
}

/// The groups of `s` that neither `kinds` nor `kindless` names: their tests
/// would count in the four charts and in no kind (`perf_bench check-suite`).
pub fn unplaced(arena: Allocator, s: suite.Suite) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    for (s.pages) |p| for (p.workloads) |w| {
        const group = groupOf(w);
        const placed = listHas(&kindless, group) or for (kinds) |k| {
            if (listHas(k.groups, group)) break true;
        } else false;
        if (!placed and !listHas(out.items, group)) try out.append(arena, group);
    };
    return out.items;
}

/// An engine's rows, by test.
const Tests = std.StringHashMapUnmanaged(*const Cell);

/// The model's rows by round, engine and test. The page asks for each of them
/// many times; a walk over all of the series' cells for each (`Model.current`)
/// would cost the square of its rounds.
const Rows = struct {
    m: *const Model,
    of: std.AutoHashMapUnmanaged(Owner, Tests) = .empty,

    const Owner = struct { round: u32, engine: EngineName };

    fn init(arena: Allocator, m: *const Model) !Rows {
        var r: Rows = .{ .m = m };
        for (m.cells) |*c| {
            if (c.kind == .gc_bench) continue;
            const owner = try r.of.getOrPut(arena, .{ .round = c.round, .engine = c.engine });
            if (!owner.found_existing) owner.value_ptr.* = .empty;
            const row = try owner.value_ptr.getOrPut(arena, c.workload);
            // An engine updated within a round: its newest version's row (`Model.current`).
            if (!row.found_existing or std.mem.order(u8, c.latest_time, row.value_ptr.*.latest_time) == .gt) row.value_ptr.* = c;
        }
        return r;
    }

    fn timed(r: *const Rows, round: u32, engine: EngineName) bool {
        return r.of.contains(.{ .round = round, .engine = engine });
    }

    fn get(r: *const Rows, round: u32, engine: EngineName, workload: []const u8) ?*const Cell {
        const rows = r.of.getPtr(.{ .round = round, .engine = engine }) orelse return null;
        return rows.get(workload);
    }

    /// The Crane of round `a` as it ran once more beside that of `b`; null
    /// where another build ran there, or none.
    fn again(r: *const Rows, a: u32, b: u32, workload: []const u8) ?*const Cell {
        const then = r.get(a, .crane, workload) orelse return null;
        const c = r.get(b, .crane_control, workload) orelse return null;
        return if (std.mem.eql(u8, c.engine_info.binary_sha256, then.engine_info.binary_sha256)) c else null;
    }

    /// The rows of `engine` that stand in `round`: Crane's are the round's
    /// own; a browser's, for each test of the round, its newest one up to it.
    /// Not one of another version than the browser's newest, of another
    /// machine, or of the test as it was before a change: the run would have
    /// made those again, and a round that could not says nothing of them.
    fn standing(r: *const Rows, arena: Allocator, round: u32, engine: EngineName) !Tests {
        const own: Tests = r.of.get(.{ .round = round, .engine = engine }) orelse .empty;
        if (engine.isCrane()) return own;
        var newest: Tests = .empty;
        var latest: ?*const Cell = null;
        for (r.m.rounds) |q| {
            if (q > round) break;
            const rows = r.of.getPtr(.{ .round = q, .engine = engine }) orelse continue;
            var it = rows.valueIterator();
            while (it.next()) |c| {
                try newest.put(arena, c.*.workload, c.*);
                if (latest == null or c.*.round > latest.?.round or std.mem.order(u8, c.*.latest_time, latest.?.latest_time) == .gt) latest = c.*;
            }
        }
        const ours = r.of.getPtr(.{ .round = round, .engine = .crane });
        var out: Tests = .empty;
        var it = newest.valueIterator();
        while (it.next()) |c| {
            if (c.*.round != round) {
                if (!std.mem.eql(u8, c.*.version, latest.?.version)) continue;
                if (ours) |tests| if (!comparable(c.*, tests.get(c.*.workload) orelse continue)) continue;
            }
            try out.put(arena, c.*.workload, c.*);
        }
        return out;
    }
};

/// Whether an earlier row of a browser is of the machine and of the test that
/// Crane ran today: a file that both pages were served is the same, and the
/// settings are. A row from before the rows said so is taken as it is.
fn comparable(theirs: *const Cell, ours: *const Cell) bool {
    if (!standing.sameMachine(&theirs.host, &ours.host)) return false;
    const then = theirs.inputs orelse return true;
    const now = ours.inputs orelse return true;
    if (!std.mem.eql(u8, theirs.page, ours.page) or !std.mem.eql(u8, theirs.settings orelse "", ours.settings orelse "")) return false;
    return sameFiles(then, now);
}

/// Whether each file that both pages were served is the same one.
fn sameFiles(a: []const journal.Input, b: []const journal.Input) bool {
    for (a) |x| for (b) |y| if (std.mem.eql(u8, x.file, y.file) and !std.mem.eql(u8, x.sha, y.sha)) return false;
    return true;
}

/// Whether a test's page or what it was asked to do is another in `now` than
/// in `then`, two rounds of Crane. Rows from before they said what they rest
/// on show it by their calls alone. How the runner reads its figures is no
/// part of it (`code=`, runner.zig `settingsOf`): that changes no page.
fn pageMoved(then: *const Cell, now: *const Cell) bool {
    if (then.ops != now.ops) return true;
    const a = then.inputs orelse return false;
    const b = now.inputs orelse return false;
    return !std.mem.eql(u8, then.page, now.page) or !std.mem.eql(u8, askedOf(then), askedOf(now)) or !sameFiles(a, b);
}

fn askedOf(c: *const Cell) []const u8 {
    const settings = c.settings orelse return "";
    return settings[0 .. std.mem.indexOf(u8, settings, " code=") orelse settings.len];
}

/// How far a build's figure on a changed page may be from its own on the page
/// before for the two to be the same work: in instructions a call, of which
/// the tests beside a changed one read 0.996 to 1.003 and the changed ones 0.81,
/// 1.09 and 4.05 (rounds 14L to 35L); in memory, where the same page reads 0.95
/// to 1.05 in nine rounds of ten.
const alike_instructions = 0.03;
const alike_memory = 0.10;

/// Whether a test does the same with each of its calls in round `b` as in `a`,
/// the round before it (GitHub #2711). Where its page changed, one program was
/// run on both pages: the Crane of `a`, which runs again beside that of `b`.
/// What it takes for a call says whether the calls are alike. Without it
/// nobody knows, and the two are not.
fn alike(rows: *const Rows, a: u32, b: u32, m: Measure, t: []const u8) bool {
    const then = rows.get(a, .crane, t) orelse return false;
    const now = rows.get(b, .crane, t) orelse return false;
    if (!pageMoved(then, now)) return true;
    const again = rows.again(a, b, t) orelse return false;
    const by: Measure = if (m == .memory) .memory else .instructions;
    const was = oneCall(then, by) orelse return false;
    const is = oneCall(again, by) orelse return false;
    return @abs(is - was) <= was * @as(f64, if (m == .memory) alike_memory else alike_instructions);
}

/// The US Eastern day of a journal's UTC time ("2026-12-23T23:42:06Z"), as
/// days since 1970-01-01: a round that ends in the evening is that day's, not
/// the next one's (AGENTS.md, "Times are US Eastern").
fn easternDay(time: []const u8) ?i64 {
    const day = chart.dayOf(time) orelse return null;
    if (time.len < 13) return day;
    const hour = std.fmt.parseInt(i64, time[11..13], 10) catch return day;
    const utc = day * std.time.s_per_day + hour * 3600;
    return @divFloor(utc + window_common.easternOffsetHours(utc) * 3600, std.time.s_per_day);
}

const Civil = struct {
    y: u32,
    /// 1 to 12.
    m: u8,
    d: u8,

    fn of(day: i64) Civil {
        const e: std.time.epoch.EpochDay = .{ .day = @intCast(@max(day, 0)) };
        const yd = e.calculateYearDay();
        const md = yd.calculateMonthDay();
        return .{ .y = yd.year, .m = md.month.numeric(), .d = @as(u8, md.day_index) + 1 };
    }
};

/// "December 12", with `year` "December 12, 2026".
fn dayText(arena: Allocator, day: i64, year: bool) ![]const u8 {
    const c = Civil.of(day);
    if (!year) return std.fmt.allocPrint(arena, "{s} {d}", .{ html.months[c.m - 1], c.d });
    return std.fmt.allocPrint(arena, "{s} {d}, {d}", .{ html.months[c.m - 1], c.d, c.y });
}

/// At the bar of an earlier Crane: "Crane Dec 28", which has one line there.
fn craneOfDay(arena: Allocator, time: []const u8) ![]const u8 {
    const c = Civil.of(easternDay(time) orelse 0);
    return std.fmt.allocPrint(arena, "Crane {s} {d}", .{ html.months[c.m - 1][0..3], c.d });
}

fn isoText(arena: Allocator, day: i64) ![]const u8 {
    const c = Civil.of(day);
    return std.fmt.allocPrint(arena, "{d}-{d:0>2}-{d:0>2}", .{ c.y, c.m, c.d });
}

/// The day a round's rows of `engine` ended.
fn roundDay(m: *const Model, round: u32, engine: EngineName) i64 {
    var latest: []const u8 = "";
    for (m.cells) |c| if (c.round == round and c.engine == engine and std.mem.order(u8, c.latest_time, latest) == .gt) {
        latest = c.latest_time;
    };
    return easternDay(latest) orelse 0;
}

/// A Linux round's label: "14L".
pub fn label(arena: Allocator, round: u32) ![]const u8 {
    return std.fmt.allocPrint(arena, "{d}L", .{round});
}

/// What a round says of itself, that its figures do not say: why it is not
/// shown, or what was left out of it (GitHub #1503). It stands in the round's
/// directory, in `file`, whether the round has a journal there or not.
pub const Remark = struct {
    round: u32,
    /// US Eastern, in days since 1970-01-01.
    day: i64,
    /// For a reader who knows nothing of how the rounds are made.
    text: []const u8,

    pub const file = "remark.txt";

    /// The day on the first line ("2026-12-25"), what is to be said below it.
    pub fn parse(arena: Allocator, round: u32, bytes: []const u8) error{ NoDay, NoText, OutOfMemory }!Remark {
        const end = std.mem.indexOfScalar(u8, bytes, '\n') orelse bytes.len;
        const date = std.mem.trimEnd(u8, bytes[0..end], " \r");
        const day = chart.dayOf(date) orelse return error.NoDay;
        // Nothing else on that line, and a day that the calendar has.
        if (!std.mem.eql(u8, date, try isoText(arena, day))) return error.NoDay;
        var text: std.ArrayList(u8) = .empty;
        var it = std.mem.tokenizeAny(u8, bytes[end..], " \t\r\n");
        while (it.next()) |word| try text.print(arena, "{s}{s}", .{ if (text.items.len == 0) "" else " ", word });
        if (text.items.len == 0) return error.NoText;
        return .{ .round = round, .day = day, .text = text.items };
    }
};

/// Speedometer's files: those of the Linux machine of the rounds, and those of
/// the Mac, where Safari runs.
pub const Speedometer = struct {
    linux: []const speedometer.Line = &.{},
    macos: []const speedometer.Line = &.{},
};

/// The files of JetStream 3 or of MotionMark, likewise.
pub const Suite = struct {
    linux: []const suites.Line = &.{},
    macos: []const suites.Line = &.{},
};

pub const Inputs = struct {
    /// The Linux series: round 14L on.
    linux: *const Model,
    /// What rounds of it say of themselves.
    remarks: []const Remark = &.{},
    /// The weeks on a Mac, where Safari runs.
    safari: ?*const Model = null,
    /// What the latest of them says of itself, below the browsers that ran.
    week_words: ?[]const u8 = null,
    /// Speedometer 3.1's figures, every round's (GitHub #1173).
    speedometer: Speedometer = .{},
    /// JetStream 3's (GitHub #1174), and those of MotionMark's tests (GitHub #2015).
    jetstream: Suite = .{},
    motionmark: Suite = .{},
    /// Where the archive's page is, from this page.
    archive_href: []const u8 = "macos/",
};

/// What every section reads: one round of the series, its browsers' rows as
/// they stand, and the tests they share.
const Page = struct {
    arena: Allocator,
    rows: Rows,
    round: u32,
    /// `shown`'s browsers that finished a test. One that finished none is left
    /// out of the charts and named under "Tests that a browser did not finish":
    /// a broken browser does not empty the page of the others.
    engines: []const EngineName,
    /// Each engine's rows as they stand (`Rows.standing`).
    stood: std.EnumArray(EngineName, Tests),
    /// Every test of the round, by name.
    tests: []const []const u8,
    /// The tests that all of `engines` finished, for each measure.
    common: std.EnumArray(Measure, []const []const u8),

    fn init(arena: Allocator, m: *const Model, round: u32) !Page {
        var p: Page = .{ .arena = arena, .rows = try .init(arena, m), .round = round, .engines = &.{}, .stood = .initFill(.empty), .tests = &.{}, .common = .initFill(&.{}) };
        var names: std.StringArrayHashMapUnmanaged(void) = .empty;
        var engines: std.ArrayList(EngineName) = .empty;
        for (shown) |e| {
            p.stood.set(e, try p.rows.standing(arena, round, e));
            var finished = false;
            var it = p.stood.getPtr(e).iterator();
            while (it.next()) |row| {
                try names.put(arena, row.key_ptr.*, {});
                if (row.value_ptr.*.ok > 0) finished = true;
            }
            if (finished) try engines.append(arena, e);
        }
        const tests = try arena.dupe([]const u8, names.keys());
        std.mem.sort([]const u8, tests, {}, struct {
            fn less(_: void, a: []const u8, b: []const u8) bool {
                return std.mem.lessThan(u8, a, b);
            }
        }.less);
        p.tests = tests;
        p.engines = engines.items;
        for (measures) |k| {
            var all: std.ArrayList([]const u8) = .empty;
            for (p.tests) |t| {
                const by_all = for (p.engines) |e| {
                    if (p.value(k, e, t) == null) break false;
                } else p.engines.len > 0;
                if (by_all) try all.append(arena, t);
            }
            p.common.set(k, all.items);
        }
        return p;
    }

    fn cell(p: *const Page, engine: EngineName, workload: []const u8) ?*const Cell {
        return p.stood.getPtrConst(engine).get(workload);
    }

    /// A row of its that ran, or any: what says which build it is and how it
    /// was started. A test that it was left out of has no flags.
    fn anyCell(p: *const Page, engine: EngineName) ?*const Cell {
        var any: ?*const Cell = null;
        for (p.tests) |t| if (p.cell(engine, t)) |c| {
            if (c.ok > 0) return c;
            any = any orelse c;
        };
        return any;
    }

    fn value(p: *const Page, m: Measure, engine: EngineName, workload: []const u8) ?f64 {
        return figure(p.cell(engine, workload) orelse return null, m);
    }

    /// `engine`'s figure over `set`, whose every test it finished: the sum,
    /// and for memory the median, the page in the middle.
    fn total(p: *const Page, m: Measure, engine: EngineName, set: []const []const u8) !f64 {
        const values = try p.arena.alloc(f64, set.len);
        for (set, values) |t, *v| v.* = p.value(m, engine, t) orelse 0;
        return whole(p.arena, m, values);
    }

    /// Whether `round` has a start of Crane that its runner made longer.
    fn startsLonger(p: *const Page, round: u32) bool {
        const rows = p.rows.of.getPtr(.{ .round = round, .engine = .crane }) orelse return false;
        var it = rows.valueIterator();
        while (it.next()) |c| if (startMadeLonger(c.*)) return true;
        return false;
    }

    fn shows(p: *const Page, engine: EngineName) bool {
        return std.mem.indexOfScalar(EngineName, p.engines, engine) != null;
    }

    /// "Crane build d7333c983ce", "Chrome 160.0.8195.19", and the rounds of
    /// its rows of `set` where they are not this one.
    fn named(p: *const Page, engine: EngineName, set: []const []const u8) ![]const u8 {
        const version = if (p.anyCell(engine)) |c| c.version else "";
        return std.fmt.allocPrint(p.arena, "{s}{s} {s}{s}", .{ engine.label(), if (engine == .crane) " build" else "", version, try p.fromText(engine, set) });
    }

    /// ", round 27L", ", rounds 27L and 29L", ", rounds 27L to 33L": of which
    /// rounds `engine`'s rows of `set` are; nothing where all are of this one.
    fn fromText(p: *const Page, engine: EngineName, set: []const []const u8) ![]const u8 {
        var rounds: std.ArrayList(u32) = .empty;
        for (set) |t| if (p.cell(engine, t)) |c| {
            if (std.mem.indexOfScalar(u32, rounds.items, c.round) == null) try rounds.append(p.arena, c.round);
        };
        std.mem.sort(u32, rounds.items, {}, std.sort.asc(u32));
        const n = rounds.items.len;
        if (n == 0 or (n == 1 and rounds.items[0] == p.round)) return "";
        if (n == 1) return std.fmt.allocPrint(p.arena, ", round {d}L", .{rounds.items[0]});
        return std.fmt.allocPrint(p.arena, ", rounds {d}L {s} {d}L", .{ rounds.items[0], if (n == 2) "and" else "to", rounds.items[n - 1] });
    }

    /// "Chrome, Firefox and Ladybird".
    fn list(p: *const Page, engines: []const EngineName) ![]const u8 {
        var out: Io.Writer.Allocating = .init(p.arena);
        for (engines, 0..) |e, i| {
            if (i > 0) try out.writer.writeAll(if (i + 1 == engines.len) " and " else ", ");
            try out.writer.writeAll(e.label());
        }
        return out.written();
    }
};

fn whole(arena: Allocator, m: Measure, values: []const f64) !f64 {
    if (m == .memory) return (try stats.median(arena, values)) orelse 0;
    // What each addition rounds off is added at the end (Neumaier's sum): the
    // order of the tests does not show in a last digit.
    var sum: f64 = 0;
    var lost: f64 = 0;
    for (values) |v| {
        const next = sum + v;
        lost += if (@abs(sum) >= @abs(v)) (sum - next) + v else (v - next) + sum;
        sum = next;
    }
    return sum + lost;
}

// ---------------------------------------------------------------------------
// Numbers

const powers = [_]u128{ 1, 10, 100, 1000, 10_000, 100_000, 1_000_000, 10_000_000, 100_000_000, 1_000_000_000 };

/// `x` times ten to the `decimals`, as the nearest whole number, a tie as the
/// even one: from the exact value of `x`, as printf rounds. (`{d:.2}` rounds
/// the shortest digits that name `x`, a tie always up.)
fn rounded(x: f64, decimals: usize) u128 {
    const bits: u64 = @bitCast(@max(x, 0));
    const exponent = @as(i32, @intCast(bits >> 52)) - 1075;
    // Nothing on the page is near either end: 1e-300 of a unit is none, and no figure has 30 digits.
    if (exponent < -126) return 0;
    const n = ((@as(u128, 1) << 52) | (bits & ((1 << 52) - 1))) * powers[decimals];
    if (exponent >= 0) return n << @intCast(@min(exponent, 60));
    const shift: u7 = @intCast(-exponent);
    const down = n >> shift;
    const rest = n - (down << shift);
    const half = @as(u128, 1) << (shift - 1);
    return if (rest > half or (rest == half and down % 2 == 1)) down + 1 else down;
}

/// `x` with `decimals` places and a comma between the thousands: "4,143.21". A number above zero never reads as none: one
/// below one has the places that its first digit needs, "0.3", "0.004" (GitHub #1161).
fn num(w: W, x: f64, decimals: u2) !void {
    var places: usize = decimals;
    if (x > 0) {
        var digit = x * @as(f64, @floatFromInt(powers[places]));
        while (digit < 1 and places + 1 < powers.len) : (places += 1) digit *= 10;
    }
    const n = rounded(x, places);
    var buf: [48]u8 = undefined;
    const before = std.fmt.bufPrint(&buf, "{d}", .{n / powers[places]}) catch unreachable;
    for (before, 0..) |d, i| {
        if (i > 0 and (before.len - i) % 3 == 0) try w.writeByte(',');
        try w.writeByte(d);
    }
    if (places > 0) try w.print(".{d:0>[1]}", .{ n % powers[places], places });
}

/// `x` in as many places as say its size: "136", "24.3", "1.82", "0.004".
fn sized(w: W, x: f64) !void {
    try num(w, x, if (x >= 100) 0 else if (x >= 10) 1 else if (x >= 0.1) 2 else 3);
}

/// A total beside its bar: "4.14 s", "36.0 MB", "24.3" (billions, with the
/// word where `big`: a chart that stands alone). Times are in seconds in a
/// chart whose longest bar, `top`, is two of them or more.
fn totalText(arena: Allocator, m: Measure, v: f64, top: f64, big: bool) ![]const u8 {
    var out: Io.Writer.Allocating = .init(arena);
    const w = &out.writer;
    switch (m) {
        .time => if (big or top >= 2000) {
            try num(w, v / 1000, 2);
            try w.writeAll(" s");
        } else {
            try num(w, v, if (v >= 10) 0 else 1);
            try w.writeAll(" ms");
        },
        .memory => {
            const mb = v / 1e6;
            try num(w, mb, if (mb >= 100) 0 else 1);
            try w.writeAll(" MB");
        },
        .instructions, .cycles => {
            try sized(w, v / 1e9);
            if (big) try w.writeAll(" billion");
        },
    }
    return out.written();
}

/// The same total to its last digit, for a bar's own tooltip.
fn exactText(arena: Allocator, m: Measure, v: f64) ![]const u8 {
    var out: Io.Writer.Allocating = .init(arena);
    try num(&out.writer, v, if (m == .time) 2 else 0);
    try out.writer.writeAll(switch (m) {
        .time => " ms",
        .memory => " bytes",
        .instructions, .cycles => m.noun(),
    });
    return out.written();
}

/// The unit of one call's figures, one for a whole pair or row: what its
/// figure is multiplied by, its name (none for a plain count), its places.
const Unit = struct {
    scale: f64,
    name: []const u8,
    decimals: u2,

    /// The unit that reads best between the least and the most of a row.
    fn of(m: Measure, least: f64, most: f64) Unit {
        switch (m) {
            .time => {
                const ns = most * 1e6;
                if (ns < 1e4) return .{ .scale = 1e6, .name = "ns", .decimals = 0 };
                if (ns < 1e7) return .{ .scale = 1e3, .name = "µs", .decimals = if (ns >= 1e5) 0 else 1 };
                return .{ .scale = 1, .name = "ms", .decimals = if (most >= 100) 0 else 1 };
            },
            .memory => return .{ .scale = 1e-6, .name = "MB", .decimals = if (most >= 1e8) 0 else 1 },
            .instructions, .cycles => {
                if (most < 1e7 or (most < 1e8 and least < most / 100)) return .{ .scale = 1, .name = "", .decimals = 0 };
                return .{ .scale = 1e-6, .name = "million", .decimals = if (most >= 1e8) 0 else 1 };
            },
        }
    }

    /// A table's cell: its number alone, a small one with a place more.
    fn write(u: Unit, w: W, v: f64) !void {
        const x = v * u.scale;
        const small = x < 10 and !std.mem.eql(u8, u.name, "ns") and u.name.len > 0;
        try num(w, x, if (u.decimals == 0 and small) 1 else u.decimals);
    }

    /// A bar's number with its unit: "1,162 ns", "27,984", "59.9 million".
    fn text(u: Unit, arena: Allocator, v: f64) ![]const u8 {
        var out: Io.Writer.Allocating = .init(arena);
        try num(&out.writer, v * u.scale, u.decimals);
        if (u.name.len > 0) try out.writer.print(" {s}", .{u.name});
        return out.written();
    }
};

fn testsText(arena: Allocator, n: usize) ![]const u8 {
    return if (n == 1) "1 test" else std.fmt.allocPrint(arena, "{d} tests", .{n});
}

/// A small count in words, as a sentence has it.
fn countWord(arena: Allocator, n: usize) ![]const u8 {
    const names = [_][]const u8{ "none", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten" };
    return if (n < names.len) names[n] else std.fmt.allocPrint(arena, "{d}", .{n});
}

// ---------------------------------------------------------------------------
// Charts

const Bar = struct {
    who: []const u8,
    /// Null for one that has no figure: a word and no bar.
    value: ?f64,
    /// Its number, beside it, or why it has none.
    text: []const u8,
    /// What a pointer on it reads: who, "|", the exact number.
    tip: []const u8,
    /// Crane's own bar: blue, its name and number bold.
    ours: bool = false,
};

fn writeBars(w: W, bars: []const Bar) !void {
    var top: f64 = 0;
    for (bars) |b| top = @max(top, b.value orelse 0);
    try w.writeAll("<ol class=\"bars\">");
    for (bars) |b| {
        try w.print("<li{s} data-tip=\"", .{if (b.ours) " class=\"us\"" else ""});
        try html.text(w, b.tip);
        try w.writeAll("\"><span class=\"who\">");
        try html.text(w, b.who);
        try w.writeAll("</span><span class=\"track\">");
        if (b.value) |v| try w.print("<span class=\"bar\" style=\"--v:{d:.4}\"></span>", .{if (top > 0) v / top else 0});
        try w.print("<span class=\"num\">{s}</span></span></li>", .{b.text});
    }
    try w.writeAll("</ol>");
}

/// A figure's heading and, after it, its note (`code`: a test's name).
fn openFigure(w: W, class: []const u8, level: u8, title: []const u8, note: []const u8, code: enum { none, title, note }) !void {
    try w.print("<figure class=\"{s}\"><figcaption><h{d}>{s}", .{ class, level, if (code == .title) "<code>" else "" });
    try html.text(w, title);
    try w.print("{s}</h{d}>", .{ if (code == .title) "</code>" else "", level });
    if (note.len > 0) {
        try w.print("<p>{s}", .{if (code == .note) "<code>" else ""});
        try html.text(w, note);
        try w.print("{s}</p>", .{if (code == .note) "</code>" else ""});
    }
    try w.writeAll("</figcaption>");
}

/// A total of each of the page's browsers over `set`, as a chart.
fn writeTotals(w: W, p: *const Page, m: Measure, set: []const []const u8, big: bool) !void {
    const values = try p.arena.alloc(f64, p.engines.len);
    var top: f64 = 0;
    for (p.engines, values) |e, *v| {
        v.* = try p.total(m, e, set);
        top = @max(top, v.*);
    }
    const bars = try p.arena.alloc(Bar, p.engines.len);
    for (p.engines, values, bars) |e, v, *b| b.* = .{
        .who = e.label(),
        .value = v,
        .text = try totalText(p.arena, m, v, top, big),
        .tip = try std.fmt.allocPrint(p.arena, "{s}|{s}", .{ try p.named(e, set), try exactText(p.arena, m, v) }),
        .ours = e == .crane,
    };
    try writeBars(w, bars);
}

/// One side of a call: who, what a pointer reads after its name (the round of
/// its figure), and the figure, or why there is none.
const Side = struct { who: []const u8, from: []const u8 = "", value: ?f64, none: []const u8 = "", ours: bool = false };

/// One call of a test on each side, in one unit, under its plain words.
fn writeCall(w: W, arena: Allocator, level: u8, m: Measure, workload: []const u8, sides: []const Side) !void {
    if (try words.of(arena, workload)) |plain| try openFigure(w, "pair", level, plain, workload, .note) else try openFigure(w, "pair", level, workload, "", .title);
    var least = std.math.inf(f64);
    var most: f64 = 0;
    for (sides) |side| if (side.value) |v| {
        least = @min(least, v);
        most = @max(most, v);
    };
    const u: Unit = .of(m, least, most);
    const bars = try arena.alloc(Bar, sides.len);
    for (sides, bars) |side, *b| {
        const text = if (side.value) |v| try u.text(arena, v) else side.none;
        b.* = .{ .who = side.who, .value = side.value, .text = text, .tip = try std.fmt.allocPrint(arena, "{s}{s}|{s}{s}", .{ side.who, side.from, text, if (side.value == null) "" else m.noun() }), .ours = side.ours };
    }
    try writeBars(w, bars);
    try w.writeAll("</figure>\n");
}

/// Crane beside other browsers, over the tests that it and one of them at
/// least has a figure of: how often each is behind another, and where Crane is.
const Beside = struct {
    /// Crane first.
    who: []const EngineName,
    tests: usize = 0,
    /// In how many of `tests` each of `who` costs more than another of them.
    behind: []usize,
    /// Crane's, the widest first.
    gaps: []const Gap = &.{},

    const Gap = struct {
        workload: []const u8,
        /// One call in each of `who`.
        values: []const ?f64,
        /// Crane's over the best of the others.
        ratio: f64,

        fn wider(_: void, a: Gap, b: Gap) bool {
            return a.ratio > b.ratio;
        }
    };

    fn init(arena: Allocator, m: Measure, who: []const EngineName, tests: []const []const u8, rows: *const std.EnumArray(EngineName, Tests)) !Beside {
        var b: Beside = .{ .who = who, .behind = try arena.alloc(usize, who.len) };
        @memset(b.behind, 0);
        var gaps: std.ArrayList(Gap) = .empty;
        for (tests) |t| {
            const values = try arena.alloc(?f64, who.len);
            for (who, values) |e, *v| v.* = oneCall(rows.getPtrConst(e).get(t), m);
            const ours = values[0] orelse continue;
            const best = leastOf(values[1..]) orelse continue;
            b.tests += 1;
            for (values, b.behind) |value, *n| if (value) |v| if (v > @min(ours, best)) {
                n.* += 1;
            };
            if (ours > best) try gaps.append(arena, .{ .workload = t, .values = values, .ratio = ours / best });
        }
        std.mem.sort(Gap, gaps.items, {}, Gap.wider);
        b.gaps = gaps.items;
        return b;
    }
};

/// A section's four panels, of which the switch shows one.
fn writePanels(w: W, p: *const Page, comptime writeOne: fn (W, *const Page, Measure) anyerror!void) !void {
    for (measures) |m| {
        try w.print("<div class=\"panel\" data-m=\"{s}\">\n", .{m.key()});
        try writeOne(w, p, m);
        try w.writeAll("</div>\n");
    }
}

/// What a panel says of a measure this round has no figures of.
const no_figures = "<p class=\"cap\">Not measured in this round.</p>\n";

// ---------------------------------------------------------------------------
// The sections

/// 1. The four charts.
fn writeLeads(w: W, p: *const Page) !void {
    try w.writeAll("<section id=\"headline\" class=\"leads\" aria-label=\"Crane beside the other browsers\">\n");
    for (measures) |m| {
        const set = p.common.get(m);
        if (set.len == 0) continue;
        const note = if (m == .memory) try std.fmt.allocPrint(p.arena, "by a typical page, the middle one of {d}", .{set.len}) else try std.fmt.allocPrint(p.arena, "to run {s} once", .{try testsText(p.arena, set.len)});
        try openFigure(w, "big", 2, m.title(), note, .none);
        try writeTotals(w, p, m, set, true);
        try w.writeAll("</figure>\n");
    }
    try w.writeAll("</section>\n");
}

/// 1b. Speedometer 3.1 (GitHub #1173): the score that the benchmark works out,
/// and the milliseconds behind it, the script's part and the part that ends
/// once the page is drawn apart: nobody asks Crane for a picture there. On the Linux machine of
/// the rounds, and on the Mac where Safari runs.
fn writeSpeedometer(w: W, p: *const Page, in: *const Speedometer) !void {
    const arena = p.arena;
    const linux = try speedometer.Shown.of(arena, in.linux, &majors);
    const mac = try speedometer.Shown.of(arena, in.macos, &(majors ++ [_]EngineName{.safari}));
    if (linux == null and mac == null) return;
    try w.writeAll("<section id=\"speedometer\"><h2>Speedometer 3.1</h2>\n<p class=\"cap\">The benchmark that the makers of Chrome, Firefox and Safari agree on. Crane paints only when asked for a picture, and nobody asks here; the others paint each frame. So compare the script&rsquo;s part.</p>\n");
    if (linux) |*s| try writeSpeed(w, arena, s, false);
    if (mac) |*s| try writeSpeed(w, arena, s, true);
    try w.writeAll("</section>\n");
}

/// Of one machine: the score, the two parts added up over the tests that all of
/// them finished, and every test.
fn writeSpeed(w: W, arena: Allocator, s: *const speedometer.Shown, on_mac: bool) !void {
    const who = try std.mem.concat(arena, *const speedometer.Line, &.{ &.{s.now}, s.others });
    if (on_mac) try w.writeAll("<h3>On a Mac, with Safari</h3>\n");
    try w.writeAll("<div class=\"areas\">\n");

    var bars: std.ArrayList(Bar) = .empty;
    try bars.append(arena, try scoreBar(arena, s.now, s.now.engine.name.label(), true));
    if (s.before) |b| try bars.append(arena, try scoreBar(arena, b, if (on_mac) try craneOfDay(arena, b.time) else try std.fmt.allocPrint(arena, "Crane {s}", .{try label(arena, b.round)}), false));
    for (s.others) |l| try bars.append(arena, try scoreBar(arena, l, l.engine.name.label(), false));
    try openFigure(w, "area", if (on_mac) 4 else 3, "Score", "a longer bar is better", .none);
    try writeBars(w, bars.items);
    try w.writeAll("</figure>\n");

    const parts = [_]speedometer.Part{ .script, .drawing };
    for (parts) |part| {
        const sums = try arena.alloc(f64, who.len);
        @memset(sums, 0);
        const one = try arena.alloc(f64, who.len);
        var n: usize = 0;
        for (s.now.tests) |t| {
            const by_all = for (who, one) |l, *v| {
                const theirs = l.find(t.name) orelse break false;
                v.* = try theirs.middle(arena, part) orelse break false;
            } else true;
            if (!by_all) continue;
            n += 1;
            for (sums, one) |*sum, v| sum.* += v;
        }
        if (n == 0) continue;
        try openFigure(w, "area", if (on_mac) 4 else 3, partTitle(part), try std.fmt.allocPrint(arena, "{s} once", .{try testsText(arena, n)}), .none);
        const part_bars = try arena.alloc(Bar, who.len);
        for (who, sums, part_bars) |l, v, *b| {
            const text = try milliseconds(arena, v);
            b.* = .{ .who = l.engine.name.label(), .value = v, .text = try std.fmt.allocPrint(arena, "{s} ms", .{text}), .tip = try std.fmt.allocPrint(arena, "{s} {s}|{s} ms", .{ l.engine.name.label(), l.engine.version, text }), .ours = l == s.now };
        }
        try writeBars(w, part_bars);
        try w.writeAll("</figure>\n");
    }
    try w.writeAll("</div>\n<p class=\"cap\">");
    if (on_mac) {
        try html.text(w, s.now.host.cpu);
        try w.print(", {s}: ", .{try dayText(arena, easternDay(s.now.time) orelse 0, true)});
    }
    for (who, 0..) |l, i| {
        if (i > 0) try w.writeAll(if (i + 1 == who.len) " and " else ", ");
        try w.print("{s} {s}", .{ l.engine.name.label(), if (l == s.now) "<code>" else "" });
        try html.text(w, l.engine.version);
        if (l == s.now) try w.writeAll("</code>");
    }
    try w.print(" ran each test {d} times; a number is the middle one.", .{s.now.iterations});
    var older: std.ArrayList([]const u8) = .empty;
    var round: u32 = 0;
    if (!on_mac) for (s.others) |l| if (l.round != s.now.round) {
        try older.append(arena, l.engine.name.label());
        round = @max(round, l.round);
    };
    if (older.items.len > 0) try w.print(" The figures of {s} are of round {d}L.", .{ try std.mem.join(arena, " and ", older.items), round });
    try w.writeAll(" The benchmark is <code>");
    try html.text(w, s.now.benchmark.commit[0..@min(12, s.now.benchmark.commit.len)]);
    try w.writeAll("</code>.</p>\n");
    for (who) |l| if (l.web_view) try w.print("<p class=\"cap\">{s}&rsquo;s figures are those of its engine in a web view of the system.</p>\n", .{l.engine.name.label()});
    try w.writeAll("<div class=\"table-wrap\"><table class=\"listing tests\"><thead><tr><th scope=\"col\">Test, milliseconds</th>");
    for (parts) |part| for (who) |l| try w.print("<th scope=\"col\">{s}<br><small>{s}</small></th>", .{ l.engine.name.label(), partWord(part) });
    try w.writeAll("</tr></thead><tbody>\n");
    const row = try arena.alloc(?f64, who.len);
    for (s.now.tests) |t| {
        try w.writeAll("<tr><th scope=\"row\"><code>");
        try html.text(w, t.name);
        try w.writeAll("</code></th>");
        for (parts) |part| {
            var most: f64 = 0;
            for (who, row) |l, *v| {
                v.* = if (l.find(t.name)) |one| try one.middle(arena, part) else null;
                most = @max(most, v.* orelse 0);
            }
            for (who, row) |l, value| if (value) |v| {
                try w.print("<td class=\"v{s}\" style=\"--v:{d:.3}\">{s}</td>", .{ if (l == s.now) " us" else "", if (most > 0) v / most else 0, try milliseconds(arena, v) });
            } else try w.print("<td class=\"na\">{s}</td>", .{if (l.find(t.name)) |one| if (one.message != null) "another page" else "not finished" else "not finished"});
        }
        try w.writeAll("</tr>\n");
    }
    try w.writeAll("</tbody></table></div>\n");
}

/// 1c and 1d. JetStream 3 (GitHub #1174): one score for each browser, and its programs one by one. MotionMark (GitHub #2015): a score for each of its tests that ran.
fn writeSuite(w: W, p: *const Page, comptime kind: suites.Suite, in: *const Suite) !void {
    const arena = p.arena;
    const linux = try suites.Shown.of(arena, in.linux, &majors);
    const mac = try suites.Shown.of(arena, in.macos, &(majors ++ [_]EngineName{.safari}));
    if (linux == null and mac == null) return;
    try w.writeAll(switch (kind) {
        .jetstream => "<section id=\"jetstream\"><h2>JetStream 3</h2>\n<p class=\"cap\">JavaScript and WebAssembly alone: 77 programs that compute and draw nothing. The benchmark is by the makers of Safari, Chrome and Firefox.</p>\n<p class=\"cap\">",
        .motionmark => "<section id=\"motionmark\"><h2>MotionMark 1.3.2</h2>\n<p class=\"cap\">How much a page can draw in time for each frame. Of its eight tests only Images is run, in every browser: it works on the pixels of a canvas.</p>\n<p class=\"cap\">Crane paints anything else only when asked for the picture, and nobody asks here: its figure in the other seven would be of work left out. Crane draws with the processor.</p>\n",
    });
    if (kind == .jetstream) {
        try w.writeAll("Crane and Chrome run the same JavaScript engine, V8");
        if ((if (linux) |s| s else mac.?).now.engine.v8) |v8| {
            try w.writeAll(" (Crane&rsquo;s is ");
            try html.text(w, std.mem.sliceTo(v8, ' '));
            try w.writeAll(")");
        }
        try w.writeAll(", so between these two it shows how the engine is built and set up.</p>\n");
    }
    if (linux) |*s| try writeSuiteOf(w, arena, kind, s, false);
    if (mac) |*s| try writeSuiteOf(w, arena, kind, s, true);
    try w.writeAll("</section>\n");
}

fn writeSuiteOf(w: W, arena: Allocator, comptime kind: suites.Suite, s: *const suites.Shown, on_mac: bool) !void {
    const who = try std.mem.concat(arena, *const suites.Line, &.{ &.{s.now}, s.others });
    if (on_mac) try w.writeAll("<h3>On a Mac, with Safari</h3>\n");
    try w.writeAll("<div class=\"areas\">\n");
    // JetStream's one score, or a figure for each test.
    for (if (kind == .jetstream) &[_]suites.Test{.{ .name = "Score", .score = s.now.score }} else s.now.tests) |t| {
        if (t.score == null) continue;
        const one: ?[]const u8 = if (kind == .jetstream) null else t.name;
        var bars: std.ArrayList(Bar) = .empty;
        try suiteBar(arena, &bars, s.now, one, s.now.engine.name.label(), true);
        if (s.before) |b| try suiteBar(arena, &bars, b, one, if (on_mac) try craneOfDay(arena, b.time) else try std.fmt.allocPrint(arena, "Crane {s}", .{try label(arena, b.round)}), false);
        for (s.others) |l| try suiteBar(arena, &bars, l, one, l.engine.name.label(), false);
        try openFigure(w, "area", if (on_mac) 4 else 3, t.name, "a longer bar is better", .none);
        try writeBars(w, bars.items);
        try w.writeAll("</figure>\n");
    }
    try w.writeAll("</div>\n<p class=\"cap\">");
    if (on_mac) {
        try html.text(w, s.now.host.cpu);
        try w.print(", {s}: ", .{try dayText(arena, easternDay(s.now.time) orelse 0, true)});
    }
    for (who, 0..) |l, i| {
        if (i > 0) try w.writeAll(if (i + 1 == who.len) " and " else ", ");
        try w.print("{s} {s}", .{ l.engine.name.label(), if (l == s.now) "<code>" else "" });
        try html.text(w, l.engine.version);
        if (l == s.now) try w.writeAll("</code>");
    }
    try w.writeAll(". A number is the average of its runs. The benchmark is <code>");
    try html.text(w, s.now.benchmark.commit[0..@min(12, s.now.benchmark.commit.len)]);
    try w.writeAll("</code>.</p>\n");
    for (who) |l| if (l.web_view) try w.print("<p class=\"cap\">{s}&rsquo;s figures are those of its engine in a web view of the system.</p>\n", .{l.engine.name.label()});
    if (kind == .motionmark) return;
    try w.writeAll("<div class=\"table-wrap\"><table class=\"listing tests\"><thead><tr><th scope=\"col\">Program, score</th>");
    for (who) |l| try w.print("<th scope=\"col\">{s}</th>", .{l.engine.name.label()});
    try w.writeAll("</tr></thead><tbody>\n");
    for (s.now.tests) |t| {
        try w.writeAll("<tr><th scope=\"row\"><code>");
        try html.text(w, t.name);
        try w.writeAll("</code></th>");
        var most: f64 = 0;
        for (who) |l| if (l.find(t.name)) |one| {
            most = @max(most, one.score orelse 0);
        };
        for (who) |l| if (if (l.find(t.name)) |one| one.score else null) |v| {
            try w.print("<td class=\"v{s}\" style=\"--v:{d:.3}\">{s}</td>", .{ if (l == s.now) " us" else "", if (most > 0) v / most else 0, try milliseconds(arena, v) });
        } else try w.writeAll("<td class=\"na\">not finished</td>");
        try w.writeAll("</tr>\n");
    }
    try w.writeAll("</tbody></table></div>\n");
}

/// `l`'s bar: of its own score, or of the one of `name`'s test. None for a browser that did not run it.
fn suiteBar(arena: Allocator, bars: *std.ArrayList(Bar), l: *const suites.Line, name: ?[]const u8, who: []const u8, ours: bool) !void {
    const v = (if (name) |one| if (l.find(one)) |t| t.score else null else l.score) orelse return;
    const text = if (v >= 1000) try milliseconds(arena, v) else try std.fmt.allocPrint(arena, "{d:.1}", .{v});
    try bars.append(arena, .{ .who = who, .value = v, .text = text, .tip = try std.fmt.allocPrint(arena, "{s} {s}|{s}", .{ l.engine.name.label(), l.engine.version, text }), .ours = ours });
}

fn scoreBar(arena: Allocator, l: *const speedometer.Line, who: []const u8, ours: bool) !Bar {
    const v = l.score.?;
    return .{ .who = who, .value = v.value, .text = try std.fmt.allocPrint(arena, "{d:.1}", .{v.value}), .tip = try std.fmt.allocPrint(arena, "{s} {s}|{d:.2}, give or take {d:.2}", .{ l.engine.name.label(), l.engine.version, v.value, v.delta }), .ours = ours };
}

fn partTitle(part: speedometer.Part) []const u8 {
    return switch (part) {
        .script => "Script",
        .drawing => "Until the page is drawn",
    };
}

fn partWord(part: speedometer.Part) []const u8 {
    return switch (part) {
        .script => "script",
        .drawing => "until drawn",
    };
}

/// "256", "46.0", "4.60".
fn milliseconds(arena: Allocator, v: f64) ![]const u8 {
    var out: Io.Writer.Allocating = .init(arena);
    try sized(&out.writer, v);
    return out.written();
}

fn writeSwitch(w: W) !void {
    try w.writeAll("<div class=\"pick\"><fieldset><legend>Measure</legend>");
    for (measures, 0..) |m, i| try w.print("<label><input type=\"radio\" name=\"measure\" value=\"{s}\"{s}>{s}</label>", .{ m.key(), if (i == 0) " checked" else "", m.name() });
    try w.writeAll("</fieldset></div>\n");
}

/// 2a. By kind of work.
fn writeKinds(w: W, p: *const Page, m: Measure) anyerror!void {
    if (p.common.get(m).len == 0) return w.writeAll(no_figures);
    try w.print("<p class=\"cap\">{s} Each chart has its own scale.</p>\n<div class=\"areas\">\n", .{switch (m) {
        .time => "Time, added up over the tests of each kind.",
        .memory => "Memory of the middle page of each kind.",
        .instructions => "Billions of instructions, added up over the tests of each kind.",
        .cycles => "Billions of CPU cycles, added up over the tests of each kind.",
    }});
    for (kinds) |kind| {
        var set: std.ArrayList([]const u8) = .empty;
        for (p.common.get(m)) |t| if (inKind(kind, t)) try set.append(p.arena, t);
        if (set.items.len == 0) continue;
        try openFigure(w, "area", 3, kind.name, try testsText(p.arena, set.items.len), .none);
        try writeTotals(w, p, m, set.items, false);
        try w.writeAll("</figure>\n");
    }
    try w.writeAll("</div>\n");
}

/// At most this many days are on the chart: the last ones, up to the latest
/// round's. The chart moves with the series.
pub const days_shown = 12;

/// Crane day by day: the rounds of the series over the tests every one of
/// them has had, each of them with the same work in every round (GitHub #2711).
const Series = struct {
    /// In order.
    rounds: []const Round,
    /// The tests that each measure's figures are over.
    tests: std.EnumArray(Measure, []const []const u8),
    /// Those that every round has had as well, and that did something else in
    /// one of them: in no figure.
    left: std.EnumArray(Measure, []const []const u8),
    /// Those of `tests` whose page makes more or fewer calls than in an earlier
    /// round: each round's figure is brought to the latest's (`at`).
    brought: []const []const u8 = &.{},
    /// `majors`' latest values over the same tests; null for a browser that is not on the page.
    levels: std.EnumArray(Measure, [majors.len]?f64),

    const Round = struct { round: u32, day: i64, host: *const journal.Host, crane: std.EnumArray(Measure, f64) };

    fn init(p: *const Page) !Series {
        var rounds: std.ArrayList(Round) = .empty;
        for (p.rows.m.rounds) |r| {
            if (r > p.round) continue;
            const rows = p.rows.of.getPtr(.{ .round = r, .engine = .crane }) orelse continue;
            // A round in which Crane finished nothing would take every test out of the series.
            var it = rows.valueIterator();
            const ran = while (it.next()) |c| {
                if (c.*.ok > 0) break c.*;
            } else continue;
            try rounds.append(p.arena, .{ .round = r, .day = roundDay(p.rows.m, r, .crane), .host = &ran.host, .crane = .initFill(0) });
        }
        var s: Series = .{ .rounds = rounds.items, .tests = .initFill(&.{}), .left = .initFill(&.{}), .levels = .initFill(@splat(null)) };
        if (rounds.items.len == 0) return s;
        for (measures) |m| {
            var set: std.ArrayList([]const u8) = .empty;
            var left: std.ArrayList([]const u8) = .empty;
            for (p.tests) |t| if (inEveryRound(p, rounds.items, m, t)) {
                try (if (sameWork(p, rounds.items, m, t)) &set else &left).append(p.arena, t);
            };
            s.tests.set(m, set.items);
            s.left.set(m, left.items);
            if (set.items.len == 0) continue;
            const values = try p.arena.alloc(f64, set.items.len);
            for (rounds.items) |*r| {
                for (set.items, values) |t, *v| v.* = s.at(p, m, t, p.rows.get(r.round, .crane, t).?).?;
                r.crane.set(m, try whole(p.arena, m, values));
            }
            var levels: [majors.len]?f64 = @splat(null);
            for (majors, &levels) |e, *v| if (p.shows(e)) {
                v.* = try p.total(m, e, set.items);
            };
            s.levels.set(m, levels);
        }
        var brought: std.ArrayList([]const u8) = .empty;
        for (s.tests.get(.instructions)) |t| for (rounds.items) |r| {
            if (p.rows.get(r.round, .crane, t).?.ops == p.rows.get(s.latest(), .crane, t).?.ops) continue;
            try brought.append(p.arena, t);
            break;
        };
        s.brought = brought.items;
        return s;
    }

    fn latest(s: *const Series) u32 {
        return s.rounds[s.rounds.len - 1].round;
    }

    /// What `cell`, a row of the test `t`, takes for as many calls as the
    /// latest round's Crane made.
    fn at(s: *const Series, p: *const Page, m: Measure, t: []const u8, cell: *const Cell) ?f64 {
        const now = p.rows.get(s.latest(), .crane, t) orelse return null;
        const v = figure(cell, m) orelse return null;
        // Not by way of one call, where there is nothing to bring: the sum has the figure's own last digits.
        return if (calls(cell, m) == calls(now, m)) v else v / calls(cell, m) * calls(now, m);
    }

    /// Whether the test did the same in each round as in the one before, and a
    /// level's row makes the calls of the latest.
    fn sameWork(p: *const Page, rounds: []const Round, m: Measure, t: []const u8) bool {
        for (rounds[0 .. rounds.len - 1], rounds[1..]) |a, b| if (!alike(&p.rows, a.round, b.round, m, t)) return false;
        const now = p.rows.get(rounds[rounds.len - 1].round, .crane, t).?;
        for (majors) |e| if (p.shows(e)) if (calls(p.cell(e, t).?, m) != calls(now, m)) return false;
        return true;
    }

    /// Whether every round has the test's figure: Crane's in each of them, and
    /// a level's in each that ran it there - a round runs a browser on a few
    /// tests, or on none.
    fn inEveryRound(p: *const Page, rounds: []const Round, m: Measure, t: []const u8) bool {
        for (majors) |e| if (p.shows(e) and p.value(m, e, t) == null) return false;
        for (rounds) |r| {
            if (figure(p.rows.get(r.round, .crane, t) orelse return false, m) == null) return false;
            for (majors) |e| if (p.shows(e)) if (p.rows.get(r.round, e, t)) |c| {
                if (figure(c, m) == null) return false;
            };
        }
        return true;
    }

    /// The chart's days: one slot for each from the first day shown to the
    /// last, with that day's last round, or null for a day that had none.
    fn slots(s: *const Series, arena: Allocator) ![]const ?*const Round {
        var last: i64 = std.math.minInt(i64);
        for (s.rounds) |r| last = @max(last, r.day);
        const out = try arena.alloc(?*const Round, days_shown);
        @memset(out, null);
        for (s.rounds) |*r| if (last - r.day < days_shown) {
            out[@intCast(days_shown - 1 - (last - r.day))] = r;
        };
        // The first day on the chart has a round.
        var first: usize = 0;
        while (first < out.len and out[first] == null) first += 1;
        return out[first..];
    }
};

/// The unit of the days' figures: what a figure is divided by, and its name.
fn dayUnit(m: Measure) struct { f64, []const u8 } {
    return switch (m) {
        .time => .{ 1000, "s" },
        .memory => .{ 1e6, "MB" },
        .instructions, .cycles => .{ 1e9, "billion" },
    };
}

fn dayNum(w: W, m: Measure, v: f64) !void {
    try num(w, v / dayUnit(m)[0], if (m == .time) 2 else 1);
}

/// Two level lines' names stand on each other when their lines are nearer
/// than this share of the chart's height.
const label_height = 0.08;

/// 2b. Crane day by day.
fn writeDays(w: W, p: *const Page, s: *const Series, m: Measure) !void {
    const n = s.tests.get(m).len;
    if (n == 0) return w.writeAll(no_figures);
    const slots = try s.slots(p.arena);
    const at = s.levels.get(m);
    var top: f64 = 0;
    for (slots) |slot| if (slot) |r| {
        top = @max(top, r.crane.get(m));
    };
    for (at) |v| top = @max(top, v orelse 0);
    if (top <= 0) return w.writeAll(no_figures);
    const latest = s.rounds[s.rounds.len - 1];
    const first = s.rounds[0];

    try w.writeAll("<p class=\"cap\">");
    const tests = if (n == 1) "one test" else try testsText(p.arena, n);
    switch (m) {
        .time => try w.print("Seconds to run the {s} that every round has had.", .{tests}),
        .memory => if (n == 1) try w.writeAll("Megabytes of a typical page, over the one page that every round has had.") else try w.print("Megabytes of a typical page, over the {d} pages that every round has had.", .{n}),
        .instructions => try w.print("Billions of instructions for the {s} that every round has had.", .{tests}),
        .cycles => try w.print("Billions of CPU cycles for the {s} that every round has had.", .{tests}),
    }
    switch (s.left.get(m).len) {
        0 => {},
        1 => try w.writeAll(" One more is left out: what its page does was changed between two rounds."),
        else => |left| try w.print(" {d} more are left out: what their pages do was changed between two rounds.", .{left}),
    }
    if (m == .time) for (s.rounds) |r| if (p.startsLonger(r.round)) {
        try w.writeAll(" The start of the browser is not in it: on some days the measuring program added up to 40 ms to it.");
        break;
    };
    // Where the series began, while a bar for it would reach over the chart.
    if (first.day < slots[0].?.day and first.crane.get(m) > top) {
        try w.print(" On {s} it was ", .{try dayText(p.arena, first.day, Civil.of(first.day).y != Civil.of(latest.day).y)});
        try dayNum(w, m, first.crane.get(m));
        try w.writeByte('.');
    }
    try writeNotCrane(w, p, s, slots);
    // A change of the build is not the work of what landed that day.
    if (dayFrom(s, report.countedFrom(p.rows.m))) |day| if (day > slots[0].?.day) try w.print(" Since {s} Crane is built with a count of how often each part of its code runs, so that day&rsquo;s step is the build&rsquo;s, not one change&rsquo;s.", .{try dayText(p.arena, day, false)});
    try w.print("</p>\n<div class=\"days\" style=\"--slots:{d}\"><div class=\"plot\">", .{slots.len});

    // The levels, and how far each one's name has to move off the other's.
    var lift: [majors.len]f64 = @splat(0);
    if (at[0]) |a| if (at[1]) |b| {
        const apart = @abs(a - b) / top;
        if (apart < label_height) {
            const up: usize = if (a >= b) 0 else 1;
            lift[up] = (label_height - apart) / 2;
            lift[1 - up] = -(label_height - apart) / 2;
        }
    };
    for (majors, at, lift) |e, v, up| if (v) |x| {
        try w.print("<div class=\"level\" style=\"--y:{d:.4}", .{x / top});
        if (up != 0) try w.print(";--lift:{d:.4}", .{up});
        try w.print("\"><span>{s} <b>", .{e.label()});
        const shown_as = x / dayUnit(m)[0];
        try num(w, shown_as, if (shown_as >= 100) 0 else if (m == .time) 2 else 1);
        try w.writeAll("</b></span></div>");
    };

    try w.writeAll("<ol class=\"cols\">");
    const start = slots[0].?.day;
    for (slots, 0..) |slot, i| {
        const r = slot orelse {
            try w.writeAll("<li class=\"col none\"></li>");
            continue;
        };
        const v = r.crane.get(m);
        var out: Io.Writer.Allocating = .init(p.arena);
        try dayNum(&out.writer, m, v);
        const text = out.written();
        try w.print("<li class=\"col{s}{s}\" style=\"--y:{d:.4}\" data-tip=\"{s}, round {d}L|{s} {s}\"><span class=\"num\">{s}</span><span class=\"stick\"></span></li>", .{ if (r.round == latest.round) " now" else "", if (i == 0 or i + 1 == slots.len) " end" else "", v / top, try dayText(p.arena, r.day, false), r.round, text, dayUnit(m)[1], text });
    }
    try w.writeAll("</ol></div><ol class=\"names\">");
    for (slots, 0..) |slot, i| {
        const class = if (slot == null) " class=\"none\"" else if (i == 0 or i + 1 == slots.len) " class=\"end\"" else "";
        try w.print("<li{s}>{d}</li>", .{ class, Civil.of(start + @as(i64, @intCast(i))).d });
    }
    try w.print("</ol><p class=\"month\">{s}</p></div>\n", .{try monthsText(p.arena, start, start + @as(i64, @intCast(slots.len)) - 1)});
    // The latest day's step is for everybody, those before it for who asks.
    var earlier: Io.Writer.Allocating = .init(p.arena);
    var then = slots[0].?;
    for (slots[1..]) |slot| if (slot) |r| {
        try writeStep(if (r.round == latest.round) w else &earlier.writer, p, s, m, then, r);
        then = r;
    };
    if (earlier.written().len > 0) try w.print("<details class=\"more\"><summary>What made the steps before</summary>\n{s}</details>\n", .{earlier.written()});
}

/// A day is explained when its figure is this much of the day's before away from it.
const step_told = 0.03;
/// So many of the tests that made the step are named.
const step_tests = 3;

/// What made a day's step from `a`, the day before on the chart, to `b`
/// (GitHub #2711): the tests that did most of it, and how much of it the older
/// build shows as well, which was not changed. Nothing where the step is small.
fn writeStep(w: W, p: *const Page, s: *const Series, m: Measure, a: *const Series.Round, b: *const Series.Round) !void {
    const was = a.crane.get(m);
    const is = b.crane.get(m);
    const step = is - was;
    if (@abs(step) <= was * step_told) return;
    const Part = struct {
        workload: []const u8,
        was: f64,
        is: f64,

        fn more(_: void, x: @This(), y: @This()) bool {
            return @abs(x.is - x.was) > @abs(y.is - y.was);
        }
    };
    var parts: std.ArrayList(Part) = .empty;
    for (s.tests.get(m)) |t| {
        const part: Part = .{ .workload = t, .was = s.at(p, m, t, p.rows.get(a.round, .crane, t).?).?, .is = s.at(p, m, t, p.rows.get(b.round, .crane, t).?).? };
        if ((part.is - part.was) * step > 0) try parts.append(p.arena, part);
    }
    std.mem.sort(Part, parts.items, {}, Part.more);
    const day = try dayText(p.arena, b.day, false);
    const unit = dayUnit(m)[1];
    try w.print("<p class=\"cap step\"><b>{s}:</b> from ", .{day});
    try dayNum(w, m, was);
    try w.print(" {s} to ", .{unit});
    try dayNum(w, m, is);
    try w.print(" {s}. {s}: ", .{ unit, if (m == .memory) "The pages that moved most" else "Most of it" });
    const named = parts.items[0..@min(step_tests, parts.items.len)];
    for (named, 0..) |part, i| {
        try w.writeAll(if (i == 0) "" else if (i + 1 == named.len) " and " else ", ");
        if (try words.of(p.arena, part.workload)) |plain| {
            try w.writeAll("<span data-tip=\"");
            try html.text(w, plain);
            try w.writeAll("\"><code>");
            try html.text(w, part.workload);
            try w.writeAll("</code></span>");
        } else {
            try w.writeAll("<code>");
            try html.text(w, part.workload);
            try w.writeAll("</code>");
        }
        const u: Unit = .of(m, @min(part.was, part.is), @max(part.was, part.is));
        try w.writeAll(" (");
        try u.write(w, part.was);
        try w.writeAll(" to ");
        try u.write(w, part.is);
        try w.print("{s}{s})", .{ if (u.name.len > 0) " " else "", u.name });
    }
    try w.writeByte('.');
    if (try withoutCrane(p, s, m, a, b)) |own| {
        var said: Io.Writer.Allocating = .init(p.arena);
        try dayNum(&said.writer, m, @abs(own.step));
        // A figure above zero never reads as none (`num`): a step under the day's last digit is none here.
        const none = @abs(own.step) / dayUnit(m)[0] < @as(f64, if (m == .time) 0.005 else 0.05);
        const verb = if (m == .memory) "held" else "took";
        if (own.rounds == 1) try w.print(" The build of {s}, run again on {s}, {s} ", .{ try dayText(p.arena, a.day, false), day, verb }) else try w.print(" The builds since {s}, each run again beside the next, {s} ", .{ try dayText(p.arena, a.day, false), verb });
        const its = if (own.rounds == 1) "its" else "their";
        if (none) {
            try w.print("what {s} {s} on {s} own day: the step is Crane&rsquo;s.", .{ if (own.rounds == 1) "it" else "they", verb, its });
        } else {
            try w.print("{s} {s} {s} than on {s} own day: that much is not Crane&rsquo;s.", .{ said.written(), unit, if (own.step > 0) "more" else "less", its });
        }
    }
    try w.writeAll("</p>\n");
}

/// What the step between two days is without any change of Crane: each round's
/// build as it ran again beside the next round's, against its own day, over the
/// rounds from `a` to `b`. Null where one of them did not run again. A test
/// that the older build did not finish there counts as unmoved.
fn withoutCrane(p: *const Page, s: *const Series, m: Measure, a: *const Series.Round, b: *const Series.Round) !?struct { step: f64, rounds: usize } {
    var step: f64 = 0;
    var n: usize = 0;
    const set = s.tests.get(m);
    for (s.rounds[0 .. s.rounds.len - 1], s.rounds[1..]) |*then, *now| {
        if (then.round < a.round or now.round > b.round) continue;
        const values = try p.arena.alloc(f64, set.len);
        var ran = false;
        for (set, values) |t, *v| {
            const own = p.rows.get(then.round, .crane, t).?;
            const again = if (p.rows.again(then.round, now.round, t)) |c| s.at(p, m, t, c) else null;
            if (again != null) ran = true;
            v.* = again orelse s.at(p, m, t, own).?;
        }
        if (!ran) return null;
        step += try whole(p.arena, m, values) - then.crane.get(m);
        n += 1;
    }
    return .{ .step = step, .rounds = n };
}

/// The months the days are of: "December 2026", "November to December 2026",
/// "December 2026 to January 2027".
fn monthsText(arena: Allocator, from: i64, to: i64) ![]const u8 {
    const a = Civil.of(from);
    const b = Civil.of(to);
    const last = html.months[b.m - 1];
    if (a.y != b.y) return std.fmt.allocPrint(arena, "{s} {d} to {s} {d}", .{ html.months[a.m - 1], a.y, last, b.y });
    if (a.m != b.m) return std.fmt.allocPrint(arena, "{s} to {s} {d}", .{ html.months[a.m - 1], last, b.y });
    return std.fmt.allocPrint(arena, "{s} {d}", .{ last, b.y });
}

/// The day of the round `from`, from which on something of the series is
/// another than before: that each repeat of a test is a task of its own and is
/// counted with its own clean-up (`report.ownTasksFrom`, GitHub #762), or that
/// Crane is built with a counted profile (`report.countedFrom`, GitHub #790).
/// Null where the series has no such change.
fn dayFrom(s: *const Series, from: ?u32) ?i64 {
    const round = from orelse return null;
    for (s.rounds) |r| if (r.round == round) return r.day;
    return null;
}

/// What else than Crane made a step between two days of the chart: another
/// machine, or another way of measuring. A sentence for the caption, or nothing.
fn writeNotCrane(w: W, p: *const Page, s: *const Series, slots: []const ?*const Series.Round) !void {
    var days: std.ArrayList(i64) = .empty;
    var before = slots[0].?;
    for (slots[1..]) |slot| if (slot) |r| {
        if (!standing.sameMachine(before.host, r.host)) try days.append(p.arena, r.day);
        before = r;
    };
    const n = days.items.len;
    const measured = if (dayFrom(s, report.ownTasksFrom(p.rows.m))) |day| if (day > slots[0].?.day) day else null else null;
    if (n == 0 and measured == null) return;
    var on: std.ArrayList(u8) = .empty;
    for (days.items, 0..) |day, i| try on.print(p.arena, "{s}{s}", .{ if (i == 0) "" else if (i + 1 == n) " and " else ", ", try dayText(p.arena, day, false) });
    var steps = n;
    if (measured) |day| {
        const text = try dayText(p.arena, day, false);
        if (n == 1 and days.items[0] == day) {
            try w.print(" On {s} the machine and the way of measuring changed", .{text});
        } else {
            steps += 1;
            if (n == 0) try w.print(" On {s} the way of measuring changed", .{text}) else try w.print(" On {s} the machine changed and on {s} the way of measuring", .{ on.items, text });
        }
    } else try w.print(" On {s} the machine changed", .{on.items});
    try w.writeAll(if (steps == 1) ", so that day&rsquo;s step is not all Crane&rsquo;s." else ", so those days&rsquo; steps are not all Crane&rsquo;s.");
}

/// What of the machine `a` is not so of `b`, for a reader; never its name.
fn unlike(arena: Allocator, a: *const journal.Host, b: *const journal.Host) ![]const u8 {
    var parts: std.ArrayList([]const u8) = .empty;
    if (!std.mem.eql(u8, a.cpu, b.cpu)) try parts.append(arena, a.cpu);
    if (a.cores != b.cores) try parts.append(arena, try std.fmt.allocPrint(arena, "{d} cores", .{a.cores}));
    if (!std.mem.eql(u8, a.os, b.os)) try parts.append(arena, a.os);
    if (!standing.sameMemory(a.memory_bytes, b.memory_bytes)) try parts.append(arena, try std.fmt.allocPrint(arena, "{d:.1} GB of memory", .{@as(f64, @floatFromInt(a.memory_bytes)) / 1e9}));
    if (a.tuning != null and b.tuning != null) {
        var own = std.mem.splitScalar(u8, a.tuning.?, ' ');
        while (own.next()) |part| {
            var others = std.mem.splitScalar(u8, b.tuning.?, ' ');
            const same = while (others.next()) |o| {
                if (std.mem.eql(u8, o, part)) break true;
            } else false;
            if (!same) try parts.append(arena, part);
        }
    }
    return std.mem.join(arena, ", ", parts.items);
}

/// Every round in numbers, the newest first, behind its summary.
fn writeRounds(w: W, p: *const Page, s: *const Series, remarks: []const Remark, archive_href: []const u8) !void {
    try w.writeAll("<details class=\"more\" id=\"rounds\"><summary>Every round in numbers</summary>\n<div class=\"table-wrap\"><table class=\"listing\"><thead><tr><th scope=\"col\">Round</th><th scope=\"col\">Date</th><th scope=\"col\" class=\"n\">Wall time, s</th><th scope=\"col\" class=\"n\">Memory, MB</th><th scope=\"col\" class=\"n\">Instructions, billion</th><th scope=\"col\" class=\"n\">CPU cycles, billion</th></tr></thead><tbody>\n");
    var i = s.rounds.len;
    while (i > 0) {
        i -= 1;
        const r = s.rounds[i];
        try w.print("<tr><th scope=\"row\">{d}L</th><td>{s}</td>", .{ r.round, try isoText(p.arena, r.day) });
        for (measures) |m| {
            try w.writeAll("<td class=\"n\">");
            if (s.tests.get(m).len > 0) try dayNum(w, m, r.crane.get(m)) else try w.writeAll("&ndash;");
            try w.writeAll("</td>");
        }
        try w.writeAll("</tr>\n");
    }
    try w.print("</tbody></table></div>\n<p class=\"cap\">Crane alone, on the same tests in each round. Rounds 0 to 14 ran on a Mac and are <a href=\"{s}\">archived</a>.</p>", .{archive_href});
    for ([_]struct { []const u8, []const []const u8 }{
        .{ "Left out, because the same build of Crane does more or less work on the page of today than on the one before: ", s.left.get(.instructions) },
        .{ "Counted in every round with as many calls as the page makes today: ", s.brought },
    }) |line| if (line[1].len > 0) {
        try w.print("\n<p class=\"cap\">{s}", .{line[0]});
        for (line[1], 0..) |t, j| {
            try w.writeAll(if (j == 0) "<code>" else ", <code>");
            try html.text(w, t);
            try w.writeAll("</code>");
        }
        try w.writeAll(".</p>");
    };
    i = 1;
    while (i < s.rounds.len) : (i += 1) {
        const then = s.rounds[i - 1].host;
        const now = s.rounds[i].host;
        if (standing.sameMachine(then, now)) continue;
        try w.print("\n<p class=\"cap\">Before round {d}L the machine changed", .{s.rounds[i].round});
        const was = try unlike(p.arena, then, now);
        const is = try unlike(p.arena, now, then);
        if (was.len + is.len == 0) try w.writeAll(" to another of the same kind");
        for ([_][2][]const u8{ .{ " from ", was }, .{ " to ", is } }) |side| if (side[1].len > 0) {
            try w.writeAll(side[0]);
            try html.text(w, side[1]);
        };
        try w.writeAll(".</p>");
    }
    if (dayFrom(s, report.ownTasksFrom(p.rows.m)) != null) try w.print("\n<p class=\"cap\">From round {d}L on, each repeat of a test is counted with its own clean-up, and no longer with a part of the warm-up&rsquo;s: a change in the way of measuring, not in Crane.</p>", .{report.ownTasksFrom(p.rows.m).?});
    if (dayFrom(s, report.countedFrom(p.rows.m)) != null) try w.print("\n<p class=\"cap\">From round {d}L on, Crane is built with a counted profile: its compiler is told how often each part of its code runs while pages do what pages do. None of the pages that were counted is a test here.</p>", .{report.countedFrom(p.rows.m).?});
    for (s.rounds) |r| if (countedOf(p, r.round)) |share| if (share < counted_bar.least_percent)
        try w.print("\n<p class=\"cap\">Round {d}L: {d} of each 100 counts that its Crane was built with fitted its code. The compiler could not use the others.</p>", .{ r.round, whole100(share) });
    for (remarks) |r| {
        const is_shown = for (s.rounds) |x| {
            if (x.round == r.round) break true;
        } else false;
        const day = try dayText(p.arena, r.day, false);
        if (is_shown) try w.print("\n<p class=\"cap\">{s}, round {d}L: ", .{ day, r.round }) else try w.print("\n<p class=\"cap\">{s}: round {d}L is not shown. ", .{ day, r.round });
        try html.text(w, r.text);
        try w.writeAll("</p>");
    }
    try w.writeAll("</details>\n");
}

/// How many of Crane's widest gaps are listed.
pub const gaps_listed = 8;

/// What a side that is behind does, after its name.
fn costsMore(m: Measure) []const u8 {
    return switch (m) {
        .time => "is slower",
        .memory => "uses more memory",
        .instructions => "runs more instructions",
        .cycles => "takes more CPU cycles",
    };
}

/// A chart of how often each of them is behind another of them.
fn writeOften(w: W, arena: Allocator, m: Measure, b: *const Beside) !void {
    const others = b.who.len - 1;
    const title = try std.fmt.allocPrint(arena, "{s} than {s}{s}", .{
        switch (m) {
            .time => "Slower",
            .memory => "More memory",
            .instructions => "More instructions",
            .cycles => "More CPU cycles",
        },
        if (others == 1) "the other" else "one of the other ",
        if (others == 1) "" else try countWord(arena, others),
    });
    const tests = try testsText(arena, b.tests);
    try openFigure(w, "area", 3, title, try std.fmt.allocPrint(arena, "in how many of {s}", .{tests}), .none);
    const bars = try arena.alloc(Bar, b.who.len);
    for (b.who, b.behind, bars) |e, n, *bar| bar.* = .{
        .who = e.label(),
        .value = @floatFromInt(n),
        .text = try std.fmt.allocPrint(arena, "{d}", .{n}),
        .tip = try std.fmt.allocPrint(arena, "{s}|{d} of {s}", .{ e.label(), n, tests }),
        .ours = e == .crane,
    };
    try writeBars(w, bars);
    try w.writeAll("</figure>\n");
}

/// 2c. Where Crane is behind Chrome or Firefox. A chart of how often each of
/// the three is behind one of the other two, and Crane's widest gaps to the
/// better of the two, with all three in each.
fn writeBehind(w: W, p: *const Page, m: Measure) anyerror!void {
    var who: std.ArrayList(EngineName) = .empty;
    try who.append(p.arena, .crane);
    for (majors) |e| if (p.shows(e)) try who.append(p.arena, e);
    const others = who.items[1..];
    try w.print("<h2>Where Crane {s} than {s}</h2>\n", .{ costsMore(m), if (others.len == 1) others[0].label() else comptime majors[0].label() ++ " or " ++ majors[1].label() });
    const b: Beside = try .init(p.arena, m, who.items, p.tests, &p.stood);
    if (b.tests == 0) return w.writeAll(no_figures);

    try w.writeAll("<div class=\"areas four\">\n");
    try writeOften(w, p.arena, m, &b);
    try w.writeAll("</div>\n");
    if (b.gaps.len == 0) return;

    const to = if (others.len == 1) others[0].label() else "the better of the two";
    const one = if (m == .memory) "the page of that test" else "one call";
    if (b.gaps.len > gaps_listed)
        try w.print("<p class=\"cap\">Crane&rsquo;s {s} widest gaps to {s}, each for {s}.</p>\n", .{ try countWord(p.arena, gaps_listed), to, one })
    else
        try w.print("<p class=\"cap\">Each of Crane&rsquo;s gaps to {s}, for {s}.</p>\n", .{ to, one });
    try w.writeAll("<div class=\"pairs\">\n");
    const sides = try p.arena.alloc(Side, who.items.len);
    for (b.gaps[0..@min(b.gaps.len, gaps_listed)]) |g| {
        for (who.items, g.values, sides) |e, v, *side| side.* = .{
            .who = e.label(),
            .from = if (v == null) "" else try p.fromText(e, &.{g.workload}),
            .value = v,
            .none = if (v == null) why(p.cell(e, g.workload), m) else "",
            .ours = e == .crane,
        };
        try writeCall(w, p.arena, 3, m, g.workload, sides);
    }
    try w.writeAll("</div>\n");
}

/// Why a browser has no figure of a test, in words. "Too short": the clock its
/// page reads did not move during a repeat (Crane's moves in steps of 125 us).
fn why(cell: ?*const Cell, m: Measure) []const u8 {
    const c = cell orelse return "not run";
    if (startMadeLonger(c)) return "not comparable";
    if (c.ok > 0) return if (m == .time and c.time_ms != null) "too short" else "no result";
    return switch (c.failure orelse return "no result") {
        .ok => "no result",
        .unsupported => "not run",
        .timeout => "timed out",
        .crash => "crashed",
        .@"error" => "failed",
    };
}

/// The round that most of `engine`'s figures in a table are of.
fn mostlyOf(p: *const Page, m: Measure, engine: EngineName) !u32 {
    var counts: std.AutoArrayHashMapUnmanaged(u32, usize) = .empty;
    for (p.tests) |t| if (p.value(m, engine, t) != null) {
        const n = try counts.getOrPutValue(p.arena, p.cell(engine, t).?.round, 0);
        n.value_ptr.* += 1;
    };
    var best = p.round;
    var most: usize = 0;
    for (counts.keys(), counts.values()) |round, n| if (n > most or (n == most and round > best)) {
        best = round;
        most = n;
    };
    return best;
}

/// 2d. Every test: a row each, the browsers' figures of one call in one unit,
/// a bar in each cell. The tests that every browser finished come first. A
/// column says of which round most of its figures are where that is not this
/// one, and a figure of another round says its own.
fn writeTests(w: W, p: *const Page, m: Measure) anyerror!void {
    const Line = struct { workload: []const u8, missing: usize };
    var rows: std.ArrayList(Line) = .empty;
    for (p.tests) |t| {
        var missing: usize = 0;
        for (p.engines) |e| if (p.value(m, e, t) == null) {
            missing += 1;
        };
        if (missing < p.engines.len) try rows.append(p.arena, .{ .workload = t, .missing = missing });
    }
    if (rows.items.len == 0) return w.writeAll(no_figures);
    // Stable: the names stay in order among rows that miss as many.
    std.mem.sort(Line, rows.items, {}, struct {
        fn less(_: void, a: Line, b: Line) bool {
            return a.missing < b.missing;
        }
    }.less);
    const mostly = try p.arena.alloc(u32, p.engines.len);
    var another: ?u32 = null;
    for (p.engines, mostly) |e, *round| {
        round.* = try mostlyOf(p, m, e);
        for (rows.items) |row| if (p.value(m, e, row.workload) != null) {
            const own = p.cell(e, row.workload).?.round;
            if (own != p.round) another = @max(another orelse own, own);
        };
    }
    try w.print("<p class=\"cap\">{s} The bars compare the browsers within a row.", .{switch (m) {
        .time => "Time of one call.",
        .memory => "Memory held when the test ends.",
        .instructions => "Instructions of one call.",
        .cycles => "CPU cycles of one call.",
    }});
    if (another) |round| try w.print(" A small {d}L beside a name or a number is the round it was measured in.", .{round});
    try w.writeAll("</p>\n<div class=\"table-wrap\"><table class=\"listing tests\"><thead><tr><th scope=\"col\">Test</th><th scope=\"col\">Unit</th>");
    for (p.engines, mostly) |e, round| {
        try w.print("<th scope=\"col\">{s}", .{e.label()});
        if (round != p.round) try w.print(" <small>{d}L</small>", .{round});
        try w.writeAll("</th>");
    }
    try w.writeAll("</tr></thead><tbody>\n");
    const values = try p.arena.alloc(?f64, p.engines.len);
    for (rows.items) |row| {
        var least = std.math.inf(f64);
        var most: f64 = 0;
        for (p.engines, values) |e, *v| {
            v.* = if (p.value(m, e, row.workload)) |x| x / calls(p.cell(e, row.workload).?, m) else null;
            if (v.*) |x| {
                least = @min(least, x);
                most = @max(most, x);
            }
        }
        const u: Unit = .of(m, least, most);
        // How far behind the better of the major browsers Crane is, for the script's own filter and its order.
        try w.writeAll("<tr");
        var theirs: [majors.len]?f64 = undefined;
        for (majors, &theirs) |e, *v| v.* = oneCall(p.cell(e, row.workload), m);
        if (oneCall(p.cell(.crane, row.workload), m)) |ours| if (leastOf(&theirs)) |best| try w.print(" data-gap=\"{d:.4}\"", .{ours / best});
        // Its plain words, for a pointer and for the script's filter.
        try w.writeAll("><th scope=\"row\"");
        if (try words.of(p.arena, row.workload)) |plain| {
            try w.writeAll(" data-tip=\"");
            try html.text(w, row.workload);
            try w.writeByte('|');
            try html.text(w, plain);
            try w.writeByte('"');
        }
        try w.writeAll("><code>");
        try html.text(w, row.workload);
        try w.print("</code></th><td class=\"u\">{s}</td>", .{u.name});
        for (p.engines, values, mostly) |e, value, round| {
            const v = value orelse {
                try w.print("<td class=\"na\">{s}</td>", .{why(p.cell(e, row.workload), m)});
                continue;
            };
            try w.print("<td class=\"v{s}\" style=\"--v:{d:.3}\">", .{ if (e == .crane) " us" else "", v / most });
            try u.write(w, v);
            const own = p.cell(e, row.workload).?.round;
            if (own != round) try w.print(" <small>{d}L</small>", .{own});
            try w.writeAll("</td>");
        }
        try w.writeAll("</tr>\n");
    }
    try w.writeAll("</tbody></table></div>\n");
}

/// One test whose instructions moved between the build that ran beside Crane
/// and Crane, as the numbers of one call.
pub const Change = struct {
    workload: []const u8,
    before: f64,
    now: f64,

    fn ratio(c: Change) f64 {
        return c.now / c.before;
    }

    fn less(_: void, a: Change, b: Change) bool {
        return a.ratio() < b.ratio();
    }

    fn more(_: void, a: Change, b: Change) bool {
        return a.ratio() > b.ratio();
    }
};

/// The tests that moved most this round, each way (`biggestChanges`).
pub const Changes = struct {
    wins: []const Change,
    losses: []const Change,
};

/// How many of each `biggestChanges` lists.
pub const changes_listed = 4;
/// A test is listed only when it moved this much (a share of the control's figure) ...
pub const change_min = 0.01;
/// ... and each side's run retired at least this many instructions: the harness's own
/// mark-to-mark floor (overhead.empty) is about 1.44 M, so it stays under a tenth of the figure.
pub const change_floor_instructions = 15_000_000;

/// The tests whose instructions moved most between Crane and the control that ran beside it (the
/// build before): both sides finished on the same page with the same ops, a headline workload,
/// neither side's runs spread over 10% (`report.noisy_spread`), each side's run at least
/// `change_floor_instructions`, and a move of `change_min` or more; the most first.
pub fn biggestChanges(arena: Allocator, m: *const Model, round: u32) !Changes {
    var wins: std.ArrayList(Change) = .empty;
    var losses: std.ArrayList(Change) = .empty;
    for (try m.workloads(arena, round)) |wl| {
        if (!report.inHeadline(wl)) continue;
        const c = m.current(round, .crane, wl) orelse continue;
        const k = m.current(round, .crane_control, wl) orelse continue;
        if (c.kind == .gc_bench or c.ok == 0 or k.ok == 0 or c.ops != k.ops) continue;
        const steady = for ([_]*const Cell{ c, k }) |cell| {
            const r = report.rangeOf(cell, .instructions) orelse break false;
            if (r.noisy()) break false;
            if ((cell.instructions orelse 0) < change_floor_instructions) break false;
        } else true;
        if (!steady) continue;
        const change: Change = .{
            .workload = wl,
            .before = (figure(k, .instructions) orelse continue) / calls(k, .instructions),
            .now = (figure(c, .instructions) orelse continue) / calls(c, .instructions),
        };
        if (@abs(change.ratio() - 1) < change_min) continue;
        try (if (change.ratio() < 1) &wins else &losses).append(arena, change);
    }
    std.mem.sort(Change, wins.items, {}, Change.less);
    std.mem.sort(Change, losses.items, {}, Change.more);
    return .{ .wins = wins.items[0..@min(changes_listed, wins.items.len)], .losses = losses.items[0..@min(changes_listed, losses.items.len)] };
}

/// Round `round`'s own cell of a build of Crane, any test's: what says which build ran.
fn buildOf(m: *const Model, round: u32, engine: EngineName) ?*const Cell {
    for (m.cells) |*c| if (c.round == round and c.engine == engine and c.kind != .gc_bench) return c;
    return null;
}

/// The round before `before` that timed `commit` as Crane. The build that runs beside Crane is
/// mostly the last round's, but not always: round 26L's was built two days after round 25L's.
fn roundOfBuild(m: *const Model, commit: []const u8, before: u32) ?u32 {
    var found: ?u32 = null;
    for (m.rounds) |r| if (r < before) if (buildOf(m, r, .crane)) |c| if (std.mem.eql(u8, c.version, commit)) {
        found = r;
    };
    return found;
}

/// 3. What changed since the build that ran beside this round's: named by its round where a round
/// timed it, else by its commit. Nothing where none ran beside it, or a copy of itself.
fn writeChanges(w: W, arena: Allocator, m: *const Model, round: u32) !void {
    const crane = buildOf(m, round, .crane) orelse return;
    const control = buildOf(m, round, .crane_control) orelse return;
    if (std.mem.eql(u8, crane.engine_info.binary_sha256, control.engine_info.binary_sha256)) return;
    var before: []const u8 = "Before";
    if (roundOfBuild(m, control.version, round)) |r| {
        before = try label(arena, r);
        try w.print("<section id=\"this-round\"><h2>What changed since round {s}</h2>\n<p class=\"cap\">Instructions of one call, both builds measured side by side.</p>\n", .{before});
    } else {
        try w.writeAll("<section id=\"this-round\"><h2>What changed since the build before</h2>\n<p class=\"cap\">Instructions of one call. Build <code>");
        try html.text(w, control.version);
        try w.writeAll("</code> was measured side by side with this one.</p>\n");
    }
    const ch = try biggestChanges(arena, m, round);
    try w.writeAll("<div class=\"changes\">");
    for ([_]struct { []const u8, []const Change }{ .{ "Biggest wins", ch.wins }, .{ "Biggest losses", ch.losses } }) |side| {
        try w.print("<div><h3>{s}</h3>", .{side[0]});
        if (side[1].len == 0) try w.writeAll("<p class=\"cap\">None.</p>");
        for (side[1]) |c| try writeCall(w, arena, 4, .instructions, c.workload, &.{ .{ .who = before, .value = c.before }, .{ .who = "Now", .value = c.now, .ours = true } });
        try w.writeAll("</div>");
    }
    try w.writeAll("</div>\n</section>\n");
}

/// The latest week on a Mac that measured Safari and, beside it, Crane.
const Week = struct {
    m: *const Model,
    round: u32,
    /// Those that ran there: Crane, the major browsers of the page, Safari.
    who: []const EngineName,
    tests: []const []const u8,
    rows: std.EnumArray(EngineName, Tests),

    fn of(arena: Allocator, safari: ?*const Model) !?Week {
        const m = safari orelse return null;
        const rows: Rows = try .init(arena, m);
        var latest: ?u32 = null;
        for (m.rounds) |r| if (rows.timed(r, .safari) and rows.timed(r, .crane)) {
            latest = r;
        };
        const round = latest orelse return null;
        var week: Week = .{ .m = m, .round = round, .who = &.{}, .tests = try m.workloads(arena, round), .rows = .initFill(.empty) };
        var who: std.ArrayList(EngineName) = .empty;
        for ([_]EngineName{.crane} ++ majors ++ [_]EngineName{.safari}) |e| if (rows.timed(round, e)) {
            try who.append(arena, e);
            for (week.tests) |t| if (rows.get(round, e, t)) |c| try week.rows.getPtr(e).put(arena, t, c);
        };
        week.who = who.items;
        return week;
    }

    fn day(week: *const Week) i64 {
        return roundDay(week.m, week.round, .safari);
    }

    /// Of Safari's tests whose clock the journal has, those of which macOS made
    /// every run on the slow cores: it puts a page there whose window nobody can
    /// see, and Safari has no headless mode. Its times and cycles then say how
    /// slow those cores are, and not what the page costs in Safari. A run here
    /// and there is left out by itself (`report.BuildOptions`).
    const Slow = struct {
        tests: usize = 0,
        of: usize = 0,

        /// More than one in twenty: a short test now and then is timed while
        /// the clock still rises, in every browser.
        fn tooMany(s: Slow) bool {
            return s.tests * 20 > s.of;
        }
    };

    fn slowTests(week: *const Week) Slow {
        var n: Slow = .{};
        var it = week.rows.getPtrConst(.safari).valueIterator();
        while (it.next()) |c| {
            const all_slow = c.*.slow_runs > 0 and c.*.slow_runs == c.*.ok;
            if (!all_slow and c.*.clock_ghz == null) continue;
            n.of += 1;
            if (all_slow) n.tests += 1;
        }
        return n;
    }

    const Heaviest = struct { workload: []const u8, ms: f64, of_ms: f64 };

    /// The test that makes up more than a quarter of `e`'s total time over the
    /// tests that all who ran there finished: such a total is one test's as much
    /// as it is the browser's. Null where there is none, and where the tests are
    /// so few that one of them is bound to be.
    fn heaviest(week: *const Week, e: EngineName) ?Heaviest {
        var most: Heaviest = .{ .workload = "", .ms = 0, .of_ms = 0 };
        var n: usize = 0;
        for (week.tests) |t| {
            for (week.who) |other| {
                if (figure(week.rows.getPtrConst(other).get(t) orelse break, .time) == null) break;
            } else {
                const ms = figure(week.rows.getPtrConst(e).get(t).?, .time).?;
                n += 1;
                most.of_ms += ms;
                if (ms > most.ms) {
                    most.workload = t;
                    most.ms = ms;
                }
            }
        }
        return if (n >= 20 and most.ms * 4 > most.of_ms) most else null;
    }

    /// "1 of Crane's 6 and 2 of Safari's 9": the runs that were left out, of
    /// those each browser made. Null where there were none.
    fn slowRuns(week: *const Week, arena: Allocator) !?[]const u8 {
        var parts: std.ArrayList([]const u8) = .empty;
        for (week.who) |e| {
            var slow: usize = 0;
            var all: usize = 0;
            var it = week.rows.getPtrConst(e).valueIterator();
            while (it.next()) |c| {
                slow += c.*.slow_runs;
                all += c.*.ok;
            }
            if (slow > 0) try parts.append(arena, try std.fmt.allocPrint(arena, "{d} of {s}&rsquo;s {d}", .{ slow, e.label(), all }));
        }
        var text: std.ArrayList(u8) = .empty;
        for (parts.items, 0..) |part, i| try text.print(arena, "{s}{s}", .{ if (i == 0) "" else if (i + 1 == parts.items.len) " and " else ", ", part });
        return if (parts.items.len == 0) null else text.items;
    }
};

/// Over the four charts: why the third major browser is not in them, and where it is.
fn writeNoSafari(w: W, p: *const Page, week: ?*const Week) !void {
    try w.writeAll("<p class=\"cap\">Safari runs only on macOS, so it is not measured in this round.");
    if (week) |x| try w.print(" <a href=\"#safari\">Safari beside {s} on a Mac, {s}</a>", .{ try p.list(x.who[0 .. x.who.len - 1]), try dayText(p.arena, x.day(), true) });
    try w.writeAll("</p>\n");
}

/// 4. The week on a Mac: of each measure the total over the tests that all who
/// ran there finished, and beside it how often each is behind another. Its Crane
/// is that day's, which the page says where it is not this round's. No times and
/// no cycles of a week in which macOS slowed Safari's pages down (`slowTests`).
fn writeMac(w: W, p: *const Page, week: *const Week, says: ?[]const u8) !void {
    const arena = p.arena;
    try w.print("<section id=\"safari\"><h2>On a Mac, with Safari</h2>\n<p class=\"cap\">Safari runs only on macOS, so a Mac runs the tests once a week: {s}, ", .{try dayText(arena, week.day(), true)});
    for (week.who, 0..) |e, i| {
        if (i > 0) try w.writeAll(if (i + 1 == week.who.len) " and " else ", ");
        try w.print("{s} {s}", .{ e.label(), if (e == .crane) "<code>" else "" });
        try html.text(w, buildOf(week.m, week.round, e).?.version);
        if (e == .crane) try w.writeAll("</code>");
    }
    const cpu = buildOf(week.m, week.round, .safari).?.host.cpu;
    try w.print(" on {s} ", .{if (std.mem.startsWith(u8, cpu, "A")) "an" else "a"});
    try html.text(w, cpu);
    try w.writeByte('.');
    const now = buildOf(p.rows.m, p.round, .crane);
    if (now == null or !std.mem.eql(u8, now.?.version, buildOf(week.m, week.round, .crane).?.version)) {
        try w.print(" Crane has changed since {s}.", .{try dayText(arena, week.day(), Civil.of(week.day()).y != Civil.of(roundDay(p.rows.m, p.round, .crane)).y)});
    }
    if (says) |text| {
        try w.writeByte(' ');
        try html.text(w, text);
    }
    const slow = week.slowTests();
    if (!slow.tooMany()) for (week.who) |e| if (week.heaviest(e)) |one| {
        try w.writeAll(" One test, <code>");
        try html.text(w, one.workload);
        try w.print("</code>, is {d:.2} of {s}&rsquo;s {d:.2} seconds.", .{ one.ms / 1000, e.label(), one.of_ms / 1000 });
    };
    if (slow.tooMany()) try w.print(" Safari&rsquo;s times and cycles are left out: macOS ran {d} of its {d} tests on the slow cores, because its window was not visible. They are being measured again.", .{ slow.tests, slow.of }) else if (try week.slowRuns(arena)) |runs| try w.print(" Left out of the times and cycles are runs that the Mac made at under 3 GHz: {s}.", .{runs});
    if (buildOf(week.m, week.round, .safari).?.engine_info.stand_in) |of| {
        try w.writeAll("</p>\n<p class=\"cap\">Safari&rsquo;s times, cycles and instructions are those of its engine in a web view of the system, with the slowing of hidden pages off; Chrome and Firefox run headless. Safari&rsquo;s memory is that of the whole browser.");
        try w.print(" Over {d} tests the web view took {d:.2} of Safari&rsquo;s own time, {d:.2} of its instructions and {d:.2} of its cycles, for Safari&rsquo;s own program is not in it.", .{ of.tests, of.time, of.instructions, of.cycles });
    }
    try w.writeAll("</p>\n<div class=\"areas four\">\n");
    const values = try arena.alloc(std.ArrayList(f64), week.who.len);
    const one = try arena.alloc(f64, week.who.len);
    const totals = try arena.alloc(f64, week.who.len);
    const bars = try arena.alloc(Bar, week.who.len);
    for (measures) |k| {
        if (slow.tooMany() and (k == .time or k == .cycles)) continue;
        @memset(values, .empty);
        for (week.tests) |t| {
            const by_all = for (week.who, one) |e, *v| {
                v.* = figure(week.rows.getPtrConst(e).get(t) orelse break false, k) orelse break false;
            } else true;
            if (by_all) for (values, one) |*list, v| try list.append(arena, v);
        }
        const n = values[0].items.len;
        if (n == 0) continue;
        var top: f64 = 0;
        for (values, totals) |list, *total| {
            total.* = try whole(arena, k, list.items);
            top = @max(top, total.*);
        }
        try openFigure(w, "area", 3, k.title(), if (k == .memory) try std.fmt.allocPrint(arena, "middle of {d} pages", .{n}) else try testsText(arena, n), .none);
        for (week.who, totals, bars) |e, v, *b| b.* = .{
            .who = e.label(),
            .value = v,
            .text = try totalText(arena, k, v, top, true),
            .tip = try std.fmt.allocPrint(arena, "{s}|{s}", .{ e.label(), try exactText(arena, k, v) }),
            .ours = e == .crane,
        };
        try writeBars(w, bars);
        try w.writeAll("</figure>\n");
        try writeOften(w, arena, k, &try Beside.init(arena, k, week.who, week.tests, &week.rows));
    }
    try w.writeAll("</div>\n</section>\n");
}

/// Whether `c`'s engine was started with `flag`.
fn hasFlag(c: *const Cell, flag: []const u8) bool {
    return listHas(c.engine_info.flags, flag);
}

/// "once", "twice", "three times".
fn timesText(arena: Allocator, n: usize) ![]const u8 {
    return if (n == 1) "once" else if (n == 2) "twice" else std.fmt.allocPrint(arena, "{s} times", .{try countWord(arena, n)});
}

/// How often a test ran: as often in each browser, or in Crane and in the others, where these are not as many. A round of
/// Crane alone takes more runs than the one from which the others' rows stand. Nor has each test of one round as many:
/// what ran beside other work is left out of it (GitHub #1503). A run that failed is one: it has its row in the journal.
/// So has a test that a browser does not have, once a run of the round, and that is none.
fn runsText(p: *const Page) ![]const u8 {
    const Runs = struct {
        least: usize = std.math.maxInt(usize),
        most: usize = 0,

        fn text(r: @This(), arena: Allocator) ![]const u8 {
            if (r.least >= r.most) return timesText(arena, r.most);
            return std.fmt.allocPrint(arena, "{s} to {s} times", .{ try countWord(arena, r.least), try countWord(arena, r.most) });
        }
    };
    var crane: Runs = .{};
    var theirs: Runs = .{};
    var others: usize = 0;
    for (shown) |e| {
        const runs = if (e == .crane) &crane else &theirs;
        var ran = false;
        for (p.tests) |t| if (p.cell(e, t)) |c| {
            if (c.ok == 0 and (c.failure orelse .ok) == .unsupported) continue;
            runs.least = @min(runs.least, c.runs);
            runs.most = @max(runs.most, c.runs);
            ran = true;
        };
        if (ran and e != .crane) others += 1;
    }
    if (others == 0) return std.fmt.allocPrint(p.arena, "Crane runs every test {s}", .{try crane.text(p.arena)});
    if (std.meta.eql(crane, theirs)) return std.fmt.allocPrint(p.arena, "Each browser runs every test {s}", .{try crane.text(p.arena)});
    return std.fmt.allocPrint(p.arena, "Crane runs every test {s}, the other browser{s} {s},", .{ try crane.text(p.arena), if (others == 1) "" else "s", try theirs.text(p.arena) });
}

/// Whether some figure here is of an even number of runs: there is no middle
/// one of these, and `stats.median` takes the value half way between the two.
fn evenRuns(p: *const Page) bool {
    for (shown) |e| for (p.tests) |t| if (p.cell(e, t)) |c| {
        if (c.ok > 0 and c.ok % 2 == 0) return true;
    };
    return false;
}

/// From which rounds the other browsers' figures are, where not all of them
/// are of this one: how many tests of each, the browsers that agree together.
fn writeFrom(w: W, p: *const Page) !void {
    const Share = struct { round: u32, tests: usize };
    const share = struct {
        fn older(_: void, a: Share, b: Share) bool {
            return a.round < b.round;
        }
    };
    var shares: std.EnumArray(EngineName, []const Share) = .initFill(&.{});
    var earlier = false;
    for (p.engines) |e| {
        if (e == .crane) continue;
        var list: std.ArrayList(Share) = .empty;
        for (p.tests) |t| if (p.cell(e, t)) |c| {
            if (c.ok == 0) continue;
            if (c.round != p.round) earlier = true;
            const s = for (list.items) |*s| {
                if (s.round == c.round) break s;
            } else blk: {
                try list.append(p.arena, .{ .round = c.round, .tests = 0 });
                break :blk &list.items[list.items.len - 1];
            };
            s.tests += 1;
        };
        std.mem.sort(Share, list.items, {}, share.older);
        shares.set(e, list.items);
    }
    if (!earlier) return;
    try w.writeAll("<li>Crane runs every test in every round. Another browser runs a test again when the test, the browser or the machine has changed, and all of them once a week.");
    var said: std.EnumSet(EngineName) = .empty;
    for (p.engines) |e| {
        if (e == .crane or said.contains(e)) continue;
        const own = shares.get(e);
        var together: std.ArrayList(EngineName) = .empty;
        for (p.engines) |o| {
            if (o == .crane or shares.get(o).len != own.len) continue;
            const agree = for (own, shares.get(o)) |a, b| {
                if (a.round != b.round or (own.len > 1 and a.tests != b.tests)) break false;
            } else true;
            if (!agree) continue;
            try together.append(p.arena, o);
            said.insert(o);
        }
        try w.print(" {s}: ", .{try p.list(together.items)});
        for (own, 0..) |s, i| {
            if (own.len == 1) try w.writeAll("every test") else if (i == 0) try w.writeAll(try testsText(p.arena, s.tests)) else try w.print(", {d}", .{s.tests});
            if (s.round == p.round) try w.writeAll(" from this round") else try w.print(" from round {d}L ({s})", .{ s.round, try dayText(p.arena, roundDay(p.rows.m, s.round, e), true) });
        }
        try w.writeByte('.');
    }
    try w.writeAll("</li>\n");
}

/// How much of its counted profile a round's Crane could use, in percent; null
/// where its rows do not say.
fn countedOf(p: *const Page, round: u32) ?f64 {
    return (buildOf(p.rows.m, round, .crane) orelse return null).engine_info.counted;
}

/// A share as whole ones of a hundred, never more than there is.
fn whole100(share: f64) u8 {
    return @intFromFloat(@floor(std.math.clamp(share, 0, 100)));
}

/// 5. How it is measured.
fn writeMethod(w: W, p: *const Page) !void {
    const arena = p.arena;
    try w.writeAll("<section id=\"method\"><h2>How it is measured</h2>\n<ul class=\"facts\">\n");
    if (buildOf(p.rows.m, p.round, .crane)) |c| {
        try w.print("<li>{s} on one idle machine: ", .{try runsText(p)});
        try html.text(w, c.host.cpu);
        try w.print(", {d} cores, ", .{c.host.cores});
        try html.text(w, c.host.os);
        try w.print(". A bar shows the middle run{s}.</li>\n", .{if (evenRuns(p)) ", or the value half way between the middle two" else ""});
    }
    const all = if (p.engines.len > 2) try std.fmt.allocPrint(arena, "all {s} browsers", .{try countWord(arena, p.engines.len)}) else "both browsers";
    try w.print("<li><strong>Wall time</strong>, <strong>instructions</strong> and <strong>CPU cycles</strong> add up the tests that {s} finished. Every process of a browser counts.</li>\n<li><strong>Memory</strong> is what all processes of the browser hold when the test ends, shared program files left out.</li>\n", .{all});
    try writeFrom(w, p);
    if (p.startsLonger(p.round)) try w.writeAll("<li>The start of a browser is in no sum of this round: the measuring program made it up to 40 ms longer.</li>\n");
    if (countedOf(p, p.round)) |share| try w.print("<li>Crane is built with a count of how often each part of its code runs: {d} of each 100 counts fitted this round&rsquo;s.</li>\n", .{whole100(share)});
    if (p.shows(.lightpanda)) try w.writeAll("<li>Lightpanda decodes no images and lays nothing out. Its short bars there are work that it leaves out.</li>\n");
    if (p.anyCell(.chrome)) |c| if (hasFlag(c, "--no-sandbox")) try w.writeAll("<li>Chrome runs with <code>--no-sandbox</code>, because the machine lets no other program make the namespaces that its sandbox needs. Firefox needs no such flag.</li>\n");
    try w.writeAll("</ul>\n");

    var any = false;
    for (shown) |e| {
        var left: usize = 0;
        for (p.tests) |t| {
            const c = p.cell(e, t) orelse continue;
            if (c.ok > 0) continue;
            if (!any) try w.writeAll("<details class=\"more\" id=\"left-out\"><summary>Tests that a browser did not finish</summary>\n<ul class=\"facts\">\n");
            any = true;
            if (left == 0) try w.print("<li><strong>{s}</strong>: ", .{e.label()}) else try w.writeAll(", ");
            left += 1;
            try w.writeAll("<code>");
            try html.text(w, t);
            try w.print("</code> {s}", .{why(c, .time)});
        }
        if (left > 0) try w.writeAll("</li>\n");
    }
    if (any) try w.writeAll("</ul></details>\n");

    try w.writeAll("<details class=\"more\" id=\"engine-list\"><summary>Versions, binaries and flags</summary>\n<h3>The engines</h3>\n");
    try report.writeEngineTable(w, arena, p.rows.m, "L");
    try w.writeAll("</details>\n<p class=\"cap\">The tests are in <code>tests/perf/</code>, the method in <code>docs/performance.md</code>.</p>\n</section>\n");
}

/// A total of the first two charts where the page is quoted, in its head and
/// on its picture: "4.14 s", "36 MB".
fn quoted(arena: Allocator, m: Measure, v: f64) ![]const u8 {
    var out: Io.Writer.Allocating = .init(arena);
    if (m == .time) try num(&out.writer, v / 1000, 2) else try num(&out.writer, v / 1e6, 0);
    try out.writer.writeAll(if (m == .time) " s" else " MB");
    return out.written();
}

/// "Crane 4.14 s, Chrome 7.43 s, ...".
fn totalsText(p: *const Page, m: Measure) ![]const u8 {
    var out: Io.Writer.Allocating = .init(p.arena);
    for (p.engines, 0..) |e, i| try out.writer.print("{s}{s} {s}", .{ if (i > 0) ", " else "", e.label(), try quoted(p.arena, m, try p.total(m, e, p.common.get(m))) });
    return out.written();
}

/// What the page says of itself where it is linked: the four charts' first two, in numbers.
fn describe(p: *const Page, round_label: []const u8) ![]const u8 {
    var others: std.ArrayList(EngineName) = .empty;
    for (p.engines) |e| if (e != .crane) try others.append(p.arena, e);
    const beside = if (others.items.len > 0) try std.fmt.allocPrint(p.arena, "Crane beside {s} in plain numbers.", .{try p.list(others.items)}) else "Crane in plain numbers.";
    return std.fmt.allocPrint(p.arena, "{s} {s} {s} {s}. A typical page takes {s}. Round {s}, on Linux, where Safari does not run; lower is better.", .{ beside, try testsText(p.arena, p.common.get(.time).len), if (p.common.get(.time).len == 1) "takes" else "take", try totalsText(p, .time), try totalsText(p, .memory), round_label });
}

/// What the picture shows, for a reader who does not see it.
fn pictureText(p: *const Page) ![]const u8 {
    return std.fmt.allocPrint(p.arena, "Two bar charts. Wall time of {s}: {s}. Memory of a typical page: {s}.", .{ try testsText(p.arena, p.common.get(.time).len), try totalsText(p, .time), try totalsText(p, .memory) });
}

const style = @embedFile("page/style.css");
const script = @embedFile("page/script.js");

fn writeMeta(w: W, attribute: []const u8, name: []const u8, parts: []const []const u8) !void {
    try w.print("<meta {s}=\"{s}\" content=\"", .{ attribute, name });
    for (parts) |s| try html.text(w, s);
    try w.writeAll("\">\n");
}

fn writeHead(w: W, title: []const u8, description: []const u8, picture_text: []const u8, o: report.Options, card_ref: []const u8) !void {
    const url = [_][]const u8{ o.site_url, o.page_path };
    const picture = [_][]const u8{ o.site_url, o.page_path, card_ref };
    try w.writeAll("<!doctype html>\n<html lang=\"en\">\n<head>\n<meta charset=\"utf-8\">\n<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">\n<title>");
    try html.text(w, title);
    try w.writeAll("</title>\n");
    try writeMeta(w, "name", "description", &.{description});
    try writeMeta(w, "name", "color-scheme", &.{"light dark"});
    try w.print("<link rel=\"stylesheet\" href=\"{s}site.css\">\n<link rel=\"icon\" href=\"data:,\">\n<link rel=\"canonical\" href=\"", .{o.assets});
    for (url) |s| try html.text(w, s);
    try w.writeAll("\">\n");
    try writeMeta(w, "property", "og:type", &.{"website"});
    try writeMeta(w, "property", "og:site_name", &.{"Crane"});
    try writeMeta(w, "property", "og:title", &.{title});
    try writeMeta(w, "property", "og:description", &.{description});
    try writeMeta(w, "property", "og:url", &url);
    try writeMeta(w, "property", "og:image", &picture);
    try writeMeta(w, "property", "og:image:type", &.{"image/png"});
    try writeMeta(w, "property", "og:image:width", &.{std.fmt.comptimePrint("{d}", .{card.width})});
    try writeMeta(w, "property", "og:image:height", &.{std.fmt.comptimePrint("{d}", .{card.height})});
    try writeMeta(w, "property", "og:image:alt", &.{picture_text});
    try writeMeta(w, "name", "twitter:card", &.{"summary_large_image"});
    try writeMeta(w, "name", "twitter:title", &.{title});
    try writeMeta(w, "name", "twitter:description", &.{description});
    try writeMeta(w, "name", "twitter:image", &picture);
    try writeMeta(w, "name", "twitter:image:alt", &.{picture_text});
    try w.writeAll("<style>\n" ++ style ++ "</style>\n</head>\n<body>\n<main class=\"doc perf\" id=\"main\">\n");
}

/// The Linux page and its picture.
pub fn render(arena: Allocator, in: Inputs, o: report.Options) !report.Output {
    const m = in.linux;
    const p: Page = try .init(arena, m, m.latest_round);
    const round_label = try label(arena, p.round);

    var bars: card.Bars = .{ .round = round_label, .tests = if (p.common.get(.time).len > 0) try testsText(arena, p.common.get(.time).len) else "" };
    for ([_]Measure{ .time, .memory }, [_]*[shown.len]?card.Bar{ &bars.time, &bars.memory }) |k, row| for (shown, row) |e, *bar| if (p.shows(e) and p.common.get(k).len > 0) {
        const v = try p.total(k, e, p.common.get(k));
        bar.* = .{ .value = v, .text = try quoted(arena, k, v) };
    };
    const png = try card.renderBars(arena, bars);
    const card_ref = try std.fmt.allocPrint(arena, "card.png?v={x:0>8}", .{@as(u32, @truncate(std.hash.Wyhash.hash(0, png)))});

    var out: Io.Writer.Allocating = .init(arena);
    const w = &out.writer;
    try writeHead(w, try std.fmt.allocPrint(arena, "Crane performance: round {s}", .{round_label}), try describe(&p, round_label), try pictureText(&p), o, card_ref);
    try w.print("<header class=\"head\">\n<h1>Crane <span class=\"h1-rest\">Performance</span></h1>\n<p class=\"subtitle\">Round {s} &middot; {s} &middot; Linux &middot; shorter bars are better &middot; <a href=\"{s}\">WPT results</a></p>\n</header>\n", .{ round_label, try isoText(arena, roundDay(m, p.round, .crane)), o.assets });
    const week: ?Week = try .of(arena, in.safari);
    try writeNoSafari(w, &p, if (week) |*x| x else null);
    try writeLeads(w, &p);
    try writeSpeedometer(w, &p, &in.speedometer);
    try writeSuite(w, &p, .jetstream, &in.jetstream);
    try writeSuite(w, &p, .motionmark, &in.motionmark);
    try w.writeAll("<div class=\"by-measure\">\n");
    try writeSwitch(w);
    try w.writeAll("<section id=\"kinds\"><h2>By kind of work</h2>\n");
    try writePanels(w, &p, writeKinds);
    try w.writeAll("</section>\n<section id=\"progress\"><h2>Crane day by day</h2>\n");
    const series: Series = try .init(&p);
    for (measures) |k| {
        try w.print("<div class=\"panel\" data-m=\"{s}\">\n", .{k.key()});
        try writeDays(w, &p, &series, k);
        try w.writeAll("</div>\n");
    }
    try writeRounds(w, &p, &series, in.remarks, in.archive_href);
    try w.writeAll("</section>\n<section id=\"behind\">\n");
    try writePanels(w, &p, writeBehind);
    try w.writeAll("</section>\n<section id=\"round\"><h2>Every test</h2>\n<div class=\"toolbar\" id=\"test-tools\" hidden><input type=\"search\" class=\"filter\" id=\"test-filter\" placeholder=\"Find a test, such as query\" aria-label=\"Find a test\"><label><input type=\"checkbox\" id=\"test-behind\"> Only where Crane is behind Chrome or Firefox</label><p class=\"shown\" id=\"test-count\" role=\"status\"></p></div>\n");
    try writePanels(w, &p, writeTests);
    try w.writeAll("</section>\n</div>\n");
    try writeChanges(w, arena, m, p.round);
    if (week) |*x| try writeMac(w, &p, x, in.week_words);
    try writeMethod(w, &p);
    try w.writeAll("<footer class=\"foot\"><p>Written by <code>tools/perf_bench</code> from the benchmark journals.</p></footer>\n</main>\n<div class=\"tip\" id=\"tip\" hidden></div>\n<script>\n" ++ script ++ "</script>\n");
    try w.print("<script src=\"{s}site.js\" defer></script>\n</body>\n</html>\n", .{o.assets});
    return .{ .index_html = out.written(), .card_png = png };
}

/// The archived macOS series' page (macos/index.html): report.zig's page of
/// rounds 0-14, under a banner that names it the archive and links back.
pub fn renderArchive(arena: Allocator, archive: *const Model, o: report.Options) !report.Output {
    var opts = o;
    opts.assets = "../../";
    opts.page_path = "performance/macos/";
    const page = try report.render(arena, archive, opts);
    const banner = "</header>\n<p class=\"banner\" id=\"archive\">Archived: the macOS wall-time series, rounds 0-14, measured on one Mac in wall time. The series goes on from round 14L on Linux, read in instructions: <a href=\"../\">the live page</a>. Safari&rsquo;s times and cycles in it are too high: macOS ran more than a quarter of its tests on the slow cores in round 13, because its window was not visible. The rounds before it have no clock to tell by.</p>\n";
    const at = std.mem.indexOf(u8, page.index_html, "</header>\n") orelse return page;
    const html_out = try std.mem.concat(arena, u8, &.{ page.index_html[0..at], banner, page.index_html[at + "</header>\n".len ..] });
    return .{ .index_html = html_out, .card_png = page.card_png };
}

/// A round's own Crane against Crane, for the report's log (main.zig): the
/// control beside it - a byte copy of the measured build (the run's own A/A,
/// round 14L) or the build before (a daily round's).
pub const SelfCheck = struct {
    /// True when the control is the same bytes as Crane (an A/A).
    same_binary: bool,
    control_version: []const u8,
    /// The control over Crane, geometric means over the headline's workloads.
    versus: report.Versus,
    /// The headline workload whose instruction ratio is furthest from 1, and it.
    worst_workload: []const u8 = "",
    worst_instr: ?f64 = null,
};

pub fn selfCheck(arena: Allocator, m: *const Model, round: u32) !?SelfCheck {
    const cr = buildOf(m, round, .crane) orelse return null;
    const ct = buildOf(m, round, .crane_control) orelse return null;
    var out: SelfCheck = .{
        .same_binary = std.mem.eql(u8, cr.engine_info.binary_sha256, ct.engine_info.binary_sha256),
        .control_version = ct.version,
        .versus = try report.compareRounds(arena, m, round, .crane_control, round, .crane),
    };
    for (try m.workloads(arena, round)) |w| {
        if (!report.inHeadline(w)) continue;
        const a = m.current(round, .crane_control, w) orelse continue;
        const b = m.current(round, .crane, w) orelse continue;
        const x = a.instructionFigure() orelse continue;
        const y = b.instructionFigure() orelse continue;
        if (y <= 0) continue;
        const r = x / y;
        if (out.worst_instr == null or @abs(r - 1) > @abs(out.worst_instr.? - 1)) {
            out.worst_instr = r;
            out.worst_workload = w;
        }
    }
    return out;
}

// ---------------------------------------------------------------------------

const testing = std.testing;

const linux_host: journal.Host = .{ .name = "srvq", .os = "Ubuntu 26.04.1 LTS (Linux 7.0.0-44-generic)", .arch = "x86_64", .cpu = "AMD RYZEN AI MAX+ 395 w/ Radeon 8060S", .cores = 32, .memory_bytes = 131736465408 };
const mac_host: journal.Host = .{ .name = "mac", .os = "macOS 26.1 (25B78)", .arch = "aarch64", .cpu = "Apple M4 Pro", .cores = 14, .memory_bytes = 68719476736 };
const sha_a = "abababababababababababababababababababababababababababababababab";
const sha_b = "cdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcd";

fn engineOf(name: EngineName, version: []const u8, sha: []const u8) journal.Engine {
    const crane = name.isCrane();
    return .{
        .name = name,
        .version = version,
        .build = if (crane) "release: -Dwpt-runner-release -Dcpu=baseline" else "stable",
        .commit = if (crane) version else null,
        .optimize = if (crane) "root ReleaseSafe" else null,
        .target_cpu = if (crane) "x86_64" else null,
        .v8 = if (crane) "15.7.112.43 static" else null,
        .binary = "/b/x",
        .binary_sha256 = sha,
        .flags = if (name == .chrome) &.{ "--headless=new", "--no-sandbox" } else &.{},
    };
}

const Row = struct {
    round: u32,
    name: EngineName,
    version: []const u8 = "v",
    sha: []const u8 = sha_a,
    workload: []const u8 = "dom.a",
    kind: journal.Kind = .timed,
    run: u32 = 0,
    ms: f64 = 10,
    /// The row's samples; null for two of `ms`.
    samples: ?[]const f64 = null,
    ops: u64 = 1000,
    instr: ?u64 = 1_000_000,
    cycles: ?u64 = null,
    /// The CPU time of its samples; null for `ms`.
    cpu_ms: ?f64 = null,
    steady: u64 = 100,
    /// The footprint when the test ends; null for the steady one.
    end: ?u64 = null,
    peak: u64 = 120,
    processes: u32 = 1,
    time: []const u8 = "2026-12-10T18:00:00Z",
    host: journal.Host = linux_host,
    status: journal.Status = .ok,
    own_tasks: ?bool = null,
    page: []const u8 = "workloads/x.html",
    inputs: ?[]const journal.Input = null,
    settings: ?[]const u8 = null,
};

fn rec(a: Allocator, r: Row) !journal.Record {
    return .{
        .format = journal.format_name,
        .round = r.round,
        .time = r.time,
        .host = r.host,
        .engine = engineOf(r.name, r.version, r.sha),
        .page = r.page,
        .workload = r.workload,
        .kind = r.kind,
        .run = r.run,
        .status = r.status,
        .message = if (r.status == .ok) null else "the page gave no result in 600 s",
        .ops = r.ops,
        .own_tasks = r.own_tasks,
        .inputs = r.inputs,
        .settings = r.settings,
        .wall_ms = if (r.samples) |s| try a.dupe(f64, s) else try a.dupe(f64, &.{ r.ms, r.ms }),
        .cpu_ms = r.cpu_ms orelse r.ms,
        .instructions = r.instr,
        .cycles = r.cycles,
        .memory = .{ .footprint_start = r.steady, .footprint_end = r.end orelse r.steady, .footprint_peak = @max(r.peak, r.end orelse 0), .resident_end = 0, .processes = r.processes, .footprint_settled = r.steady },
    };
}

/// Round 14L: Crane 9e612343f15, its byte copy as the control, Chrome and
/// Firefox; two workloads, three runs each.
fn round14L(a: Allocator) ![]journal.Record {
    var out: std.ArrayList(journal.Record) = .empty;
    for ([_][]const u8{ "dom.a", "dom.b" }) |w| for (0..3) |i| {
        const run: u32 = @intCast(i);
        try out.append(a, try rec(a, .{ .round = 14, .name = .crane, .version = "9e612343f15", .workload = w, .run = run, .ms = 20, .instr = 4_000_000, .cycles = 2_000_000, .steady = 50, .peak = 60 }));
        try out.append(a, try rec(a, .{ .round = 14, .name = .crane_control, .version = "9e612343f15", .workload = w, .run = run, .ms = 20, .instr = 4_040_000, .steady = 50, .peak = 60 }));
        // Chrome's instructions spread 20% on dom.b: noisy there.
        const chrome_instr: u64 = if (std.mem.eql(u8, w, "dom.b")) 1_800_000 + 200_000 * @as(u64, run) else 2_000_000;
        try out.append(a, try rec(a, .{ .round = 14, .name = .chrome, .version = "160.0.8195.19", .workload = w, .run = run, .ms = 10, .instr = chrome_instr, .cycles = 1_000_000, .steady = 500, .peak = 700, .processes = 9 }));
        try out.append(a, try rec(a, .{ .round = 14, .name = .firefox, .version = "162.0", .workload = w, .run = run, .ms = 8, .instr = 1_000_000, .cycles = 400_000, .steady = 1000, .peak = 1200, .processes = 7 }));
    };
    return out.items;
}

fn has(page: []const u8, text: []const u8) bool {
    return std.mem.indexOf(u8, page, text) != null;
}

test "a Linux round's label" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    try testing.expectEqualStrings("14L", try label(arena.allocator(), 14));
}

test "the run's own Crane A/A: a byte copy of the measured console, its ratios to Crane and its furthest row" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const m = try report.build(a, try round14L(a));
    const sc = (try selfCheck(a, &m, 14)).?;
    try testing.expect(sc.same_binary);
    try testing.expectEqualStrings("9e612343f15", sc.control_version);
    try testing.expectApproxEqAbs(@as(f64, 1.01), sc.versus.instr_ratio.?, 1e-9);
    try testing.expectApproxEqAbs(@as(f64, 1.0), sc.versus.time_ratio.?, 1e-9);
    try testing.expectApproxEqAbs(@as(f64, 1.01), sc.worst_instr.?, 1e-9);
    // A daily round's control: another binary.
    var day: std.ArrayList(journal.Record) = .empty;
    try day.append(a, try rec(a, .{ .round = 15, .name = .crane, .version = "aaaaaaaaaaa", .instr = 3_000_000 }));
    try day.append(a, try rec(a, .{ .round = 15, .name = .crane_control, .version = "9e612343f15", .sha = sha_b, .instr = 4_000_000 }));
    const dm = try report.build(a, day.items);
    const ds = (try selfCheck(a, &dm, 15)).?;
    try testing.expect(!ds.same_binary);
    try testing.expectApproxEqAbs(@as(f64, 4.0 / 3.0), ds.versus.instr_ratio.?, 1e-9);
    // No control: none.
    var none: std.ArrayList(journal.Record) = .empty;
    try none.append(a, try rec(a, .{ .round = 15, .name = .crane }));
    const nm = try report.build(a, none.items);
    try testing.expectEqual(@as(?SelfCheck, null), try selfCheck(a, &nm, 15));
}

test "the archive's page: the macOS series under its banner, the site's assets two levels up" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var mac: std.ArrayList(journal.Record) = .empty;
    try mac.append(a, try rec(a, .{ .round = 0, .name = .crane, .version = "9b0f1b1f382", .ms = 100, .host = mac_host, .time = "2026-11-05T18:00:00Z" }));
    try mac.append(a, try rec(a, .{ .round = 0, .name = .chrome, .version = "157", .ms = 10, .host = mac_host, .time = "2026-11-05T18:00:00Z" }));
    const archive = try report.build(a, mac.items);
    const out = try renderArchive(a, &archive, .{});
    const page = out.index_html;
    try testing.expect(has(page, "id=\"archive\""));
    try testing.expect(has(page, "the macOS wall-time series"));
    try testing.expect(has(page, "href=\"../\""));
    try testing.expect(has(page, "href=\"../../site.css\""));
    // Its Safari ran on the Mac's slow cores in part, as in the week on a Mac.
    try expectSays(try textOf(a, page), "Safari\u{2019}s times and cycles in it are too high: macOS ran more than a quarter of its tests on the slow cores in round 13, because its window was not visible.");
    try testing.expect(out.card_png.len > 0);
}

test "this round's biggest changes: Crane against the build beside it, the most first, four at most, the noisy, the tiny and the still left out" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const m = try changesRound(a, "1515aaaaaaa");
    const ch = try biggestChanges(a, &m, 16);
    try testing.expectEqual(@as(usize, changes_listed), ch.wins.len);
    try testing.expectEqualStrings("dom.win-a", ch.wins[0].workload);
    try testing.expectApproxEqAbs(@as(f64, 100_000), ch.wins[0].before, 1e-6);
    try testing.expectApproxEqAbs(@as(f64, 10_000), ch.wins[0].now, 1e-6);
    try testing.expectEqualStrings("dom.win-d", ch.wins[3].workload);
    try testing.expectEqual(@as(usize, 1), ch.losses.len);
    try testing.expectEqualStrings("dom.reg", ch.losses[0].workload);
    for ([_][]const Change{ ch.wins, ch.losses }) |list| for (list) |c| for ([_][]const u8{ "dom.still", "dom.tiny", "dom.noisy", "dom.win-e" }) |left_out| try testing.expect(!std.mem.eql(u8, c.workload, left_out));
}

test "one call's numbers: the unit that reads best, one for the whole row, and a comma between the thousands" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cases = [_]struct { Measure, f64, f64, []const u8, []const u8 }{
        // The time of a call, in ms.
        .{ .time, 0.000125, 0.001162, "125 ns", "1,162 ns" },
        .{ .time, 0.0051, 0.0148, "5.1 µs", "14.8 µs" },
        .{ .time, 0.0044, 0.368, "4 µs", "368 µs" },
        .{ .time, 2.12, 19.33, "2.1 ms", "19.3 ms" },
        .{ .time, 12.7, 690.04, "13 ms", "690 ms" },
        .{ .memory, 5_455_872, 17_300_000, "5.5 MB", "17.3 MB" },
        .{ .memory, 373_000_000, 1_830_000_000, "373 MB", "1,830 MB" },
        .{ .instructions, 3454, 27_984, "3,454", "27,984" },
        // Far apart: the small one keeps its digits.
        .{ .instructions, 14_115, 18_420_396, "14,115", "18,420,396" },
        .{ .instructions, 5_500_000, 59_900_000, "5.5 million", "59.9 million" },
        .{ .cycles, 39_000_000, 203_000_000, "39 million", "203 million" },
    };
    for (cases) |c| {
        const u: Unit = .of(c[0], c[1], c[2]);
        try testing.expectEqualStrings(c[3], try u.text(a, c[1]));
        try testing.expectEqualStrings(c[4], try u.text(a, c[2]));
    }
    // In a table, where the unit stands apart, a small number keeps a place more.
    var out: Io.Writer.Allocating = .init(a);
    try Unit.of(.time, 0.0044, 0.368).write(&out.writer, 0.0044);
    try testing.expectEqualStrings("4.4", out.written());
}

test "a figure above zero never reads as none: it has the places that its first digit needs" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cases = [_]struct { f64, u2, []const u8 }{
        .{ 0.254, 0, "0.3" }, .{ 0.62, 0, "0.6" },  .{ 0.96, 0, "1.0" },     .{ 0.0321, 1, "0.03" },    .{ 0.004, 2, "0.004" },
        .{ 0.2, 2, "0.20" },  .{ 0.05, 2, "0.05" }, .{ 0.0034, 1, "0.003" }, .{ 0.00031, 3, "0.0003" }, .{ 1.4, 0, "1" },
        .{ 0, 1, "0.0" },
    };
    for (cases) |c| {
        var out: Io.Writer.Allocating = .init(a);
        try num(&out.writer, c[0], c[1]);
        try testing.expectEqualStrings(c[2], out.written());
    }
    // On the page: a call that costs Chrome a quarter of a nanosecond, beside one that costs Lightpanda 254.
    var recs: std.ArrayList(journal.Record) = .empty;
    for ([_]struct { EngineName, f64, u64 }{ .{ .crane, 0.02, 30_000 }, .{ .chrome, 0.000254, 2 }, .{ .lightpanda, 0.254, 900_000_000 } }) |e| {
        try recs.append(a, try rec(a, .{ .round = 26, .name = e[0], .workload = "dom.document-named-miss", .ms = e[1], .instr = e[2] }));
    }
    const m = try report.build(a, recs.items);
    const page = (try render(a, .{ .linux = &m }, .{})).index_html;
    try expectSays(try textOf(a, try panelOf(try sectionOf(page, "round"), "t")), "dom.document-named-miss ns 20 0.3 254");
    try expectSays(try textOf(a, try panelOf(try sectionOf(page, "behind"), "t")), "Crane 20 ns Chrome 0.3 ns");
}

test "a number is rounded from its exact value, a tie to the even digit, and a sum does not depend on its order" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cases = [_]struct { f64, u2, []const u8 }{
        .{ 0, 0, "0" },                        .{ 0, 2, "0.00" },           .{ 576.5, 0, "576" },        .{ 577.5, 0, "578" },
        .{ 158.50001, 0, "159" },              .{ 0.004, 3, "0.004" },      .{ 0.0625, 3, "0.062" },     .{ 9.85, 1, "9.8" },
        .{ 1821.765, 2, "1,821.77" },          .{ 4143.21, 2, "4,143.21" }, .{ 999.999, 2, "1,000.00" }, .{ 90_016_781_065.4, 0, "90,016,781,065" },
        .{ 1e15, 0, "1,000,000,000,000,000" },
    };
    for (cases) |c| {
        var out: Io.Writer.Allocating = .init(a);
        try num(&out.writer, c[0], c[1]);
        try testing.expectEqualStrings(c[2], out.written());
    }
    try testing.expectEqual(@as(f64, 1e16 + 2), try whole(a, .time, &.{ 1e16, 1, 1 }));
    try testing.expectEqual(@as(f64, 1e16 + 2), try whole(a, .time, &.{ 1, 1e16, 1 }));
    // The page in the middle, and between two of them their mean.
    try testing.expectEqual(@as(f64, 25), try whole(a, .memory, &.{ 40, 10, 100, 5 }));
}

test "a day is a US Eastern one, and the days' months have their names, over a new year too" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // 11:59 PM and midnight in winter, 11 PM in summer.
    for ([_][2][]const u8{ .{ "2026-12-24T04:59:00Z", "2026-12-23" }, .{ "2026-12-24T05:00:00Z", "2026-12-24" }, .{ "2026-07-01T03:00:00Z", "2026-06-30" } }) |c| try testing.expectEqualStrings(c[1], try isoText(a, easternDay(c[0]).?));
    try testing.expectEqual(@as(?i64, null), easternDay("not a time"));
    const day = easternDay("2026-12-28T12:00:00Z").?;
    try testing.expectEqualStrings("December 28", try dayText(a, day, false));
    try testing.expectEqualStrings("December 28, 2026", try dayText(a, day, true));
    try testing.expectEqualStrings("December 2026", try monthsText(a, day, day + 3));
    try testing.expectEqualStrings("November to December 2026", try monthsText(a, day - 30, day));
    try testing.expectEqualStrings("December 2026 to January 2027", try monthsText(a, day, day + 11));
}

test "two browsers at nearly one value: their names move apart, half the way each, and their lines stay" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var recs: std.ArrayList(journal.Record) = .empty;
    for ([_]struct { EngineName, f64 }{ .{ .crane, 4000 }, .{ .chrome, 3000 }, .{ .firefox, 3080 } }) |e| try recs.append(a, try rec(a, .{ .round = 26, .name = e[0], .ms = e[1] }));
    const m = try report.build(a, recs.items);
    const time = try panelOf(try sectionOf((try render(a, .{ .linux = &m }, .{})).index_html, "progress"), "t");
    // 0.02 of the height apart, where names take 0.08.
    try testing.expect(has(time, "style=\"--y:0.7500;--lift:-0.0300\"><span>Chrome"));
    try testing.expect(has(time, "style=\"--y:0.7700;--lift:0.0300\"><span>Firefox"));
    // Far enough apart: each at its own line.
    const apart = try panelOf(try sectionOf((try render(a, .{ .linux = &(try report.build(a, (try seriesOf(a, &december)).items)) }, .{})).index_html, "progress"), "t");
    try testing.expect(!has(apart, "--lift"));
}

test "a browser that finished nothing leaves the page to the others, and is named" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var recs: std.ArrayList(journal.Record) = .empty;
    for (five[0..3], 1..) |browser, times| try addEngine(a, &recs, 26, "2026-12-23T18:50:00Z", .{ browser[0], browser[1] }, times, &three);
    for (three) |c| try recs.append(a, try rec(a, .{ .round = 26, .name = .ladybird, .version = "2026.50.0", .workload = c[0], .status = .@"error", .samples = &.{}, .instr = null }));
    const m = try report.build(a, recs.items);
    const out = try render(a, .{ .linux = &m }, .{});
    try expectSays(try textOf(a, try sectionOf(out.index_html, "headline")), "Wall time to run 3 tests once Crane 14.00 s Chrome 28.00 s Firefox 42.00 s Memory used");
    const method = try textOf(a, try sectionOf(out.index_html, "method"));
    try expectSays(method, "add up the tests that all three browsers finished.");
    try expectSays(method, "Ladybird : dom.a failed, dom.b failed, query.c failed");
    try testing.expect(!has(method, "Lightpanda decodes no images"));
    try testing.expect(std.mem.startsWith(u8, try metaOf(a, out.index_html, "name=\"description\""), "Crane beside Chrome and Firefox in plain numbers. 3 tests take Crane 14.00 s, Chrome 28.00 s, Firefox 42.00 s."));
}

test "every group of the suite is a kind of work or named as none: a new one is not left out in silence" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const s = try suite.parse(a,
        \\{"format":"crane-perf-suite/1","pages":[
        \\ {"page":"a.html","kind":"timed","workloads":["dom.a","overhead.empty","no-such-kind.a","no-such-kind.b"]},
        \\ {"page":"b.html","kind":"timed","workloads":["workers.start-stop"]}]}
    );
    const left = try unplaced(a, s);
    try testing.expectEqual(@as(usize, 1), left.len);
    try testing.expectEqualStrings("no-such-kind", left[0]);
    // A group is in one place.
    for (kinds, 0..) |k, i| for (k.groups) |g| {
        try testing.expect(!listHas(&kindless, g));
        for (kinds[0..i]) |other| try testing.expect(!listHas(other.groups, g));
    };
}

/// The site's classes that the page uses for what the site means by them: its
/// head, its tables, its filter and its foot.
const shared_classes = [_][]const u8{ "doc", "head", "h1-rest", "subtitle", "listing", "table-wrap", "n", "toolbar", "filter", "shown", "foot" };

test "no class of the page's own is one of the site's stylesheet: its rule would reach the bars" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // Every section there is: a control beside Crane, and Safari.
    const linux = try changesRound(a, "1515aaaaaaa");
    var week: std.ArrayList(journal.Record) = .empty;
    for ([_]EngineName{ .crane, .safari }) |e| try week.append(a, try rec(a, .{ .round = 1, .name = e, .host = mac_host }));
    const safari = try report.build(a, week.items);
    const page = (try render(a, .{ .linux = &linux, .safari = &safari, .speedometer = try speedometerOf(a) }, .{})).index_html;
    var at = std.mem.indexOf(u8, page, "<body>").?;
    var checked: usize = 0;
    while (std.mem.indexOfPos(u8, page, at, " class=\"")) |i| {
        const start = i + " class=\"".len;
        at = std.mem.indexOfScalarPos(u8, page, start, '"').?;
        var names = std.mem.tokenizeScalar(u8, page[start..at], ' ');
        while (names.next()) |name| {
            if (listHas(&shared_classes, name)) continue;
            checked += 1;
            var from: usize = 0;
            while (std.mem.indexOfPos(u8, html.site_css, from, name)) |k| {
                from = k + name.len;
                const whole_name = from == html.site_css.len or !(std.ascii.isAlphanumeric(html.site_css[from]) or html.site_css[from] == '-' or html.site_css[from] == '_');
                if (k > 0 and html.site_css[k - 1] == '.' and whole_name) {
                    std.debug.print("the site's stylesheet has a class .{s}\n", .{name});
                    return error.SiteClass;
                }
            }
        }
    }
    try testing.expect(checked > 100);
}
// ---------------------------------------------------------------------------
// The page in plain numbers (GitHub #1057), read as a reader reads it.

/// The five browsers' made-up versions, in the page's order.
const five = [_]struct { EngineName, []const u8 }{ .{ .crane, "d7333c983ce" }, .{ .chrome, "160.0.8195.19" }, .{ .firefox, "162.0" }, .{ .ladybird, "2026.50.0" }, .{ .lightpanda, "1.1.0" } };

/// What one repeat of a test costs Crane: ms, instructions, cycles, and the
/// bytes it holds when the test ends.
const Cost = struct { []const u8, f64, u64, u64, u64 };

const three = [_]Cost{
    .{ "dom.a", 2000, 1_000_000_000, 400_000_000, 10_000_000 },
    .{ "dom.b", 3000, 2_000_000_000, 800_000_000, 30_000_000 },
    .{ "query.c", 9000, 7_000_000_000, 3_000_000_000, 500_000_000 },
};

/// One engine's rows of a round, a run of two repeats each: each test at
/// `times` what it costs Crane, on a fast core of the Mac (`mac_clock`).
fn addEngine(a: Allocator, out: *std.ArrayList(journal.Record), round: u32, time: []const u8, browser: struct { EngineName, []const u8 }, times: u64, costs: []const Cost) !void {
    const by: f64 = @floatFromInt(times);
    for (costs) |c| try out.append(a, try rec(a, .{ .round = round, .time = time, .name = browser[0], .version = browser[1], .workload = c[0], .ms = c[1] * by, .instr = 2 * c[2] * times, .cycles = 2 * c[3] * times, .cpu_ms = cpuMs(2 * c[3] * times, mac_clock), .steady = c[4] * times, .peak = c[4] * times }));
}

/// The clocks at which a Mac's fast and slow cores run a page, GHz.
const mac_clock = 4.2;
const mac_slow_clock = 1.1;

/// The CPU time that `cycles` take at `ghz`.
fn cpuMs(cycles: u64, ghz: f64) f64 {
    return @as(f64, @floatFromInt(cycles)) / (ghz * 1e6);
}

/// A round of the five over `three`: Chrome costs two Cranes, Firefox three,
/// Ladybird four and Lightpanda five, and Lightpanda does not finish the last
/// test, the one that costs the most.
fn fiveBrowsers(a: Allocator, round: u32, time: []const u8) !std.ArrayList(journal.Record) {
    var out: std.ArrayList(journal.Record) = .empty;
    for (five, 1..) |browser, times| try addEngine(a, &out, round, time, .{ browser[0], browser[1] }, times, if (browser[0] == .lightpanda) three[0..2] else &three);
    try out.append(a, try rec(a, .{ .round = round, .time = time, .name = .lightpanda, .version = "1.1.0", .workload = "query.c", .status = .timeout, .samples = &.{}, .instr = null }));
    return out;
}

/// The section of `page` with this id, tags and all.
fn sectionOf(page: []const u8, comptime id: []const u8) ![]const u8 {
    const at = std.mem.indexOf(u8, page, "<section id=\"" ++ id ++ "\"") orelse return error.NoSuchSection;
    const end = std.mem.indexOfPos(u8, page, at, "</section>") orelse return error.NoSuchSection;
    return page[at..end];
}

/// The panel of one measure in a section.
fn panelOf(sec: []const u8, comptime key: []const u8) ![]const u8 {
    const at = std.mem.indexOf(u8, sec, "data-m=\"" ++ key ++ "\"") orelse return error.NoSuchPanel;
    const end = std.mem.indexOfPos(u8, sec, at + 1, "data-m=\"") orelse sec.len;
    return sec[at + "data-m=\"x\">".len .. end];
}

/// What a reader reads of a fragment: its text without its styles and scripts,
/// a tag as a space, its entities as what they stand for.
fn textOf(a: Allocator, fragment: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < fragment.len) {
        const rest = fragment[i..];
        var said: []const u8 = rest[0..1];
        if (rest[0] == '<') {
            const end = if (std.mem.startsWith(u8, rest, "<style")) "</style>" else if (std.mem.startsWith(u8, rest, "<script")) "</script>" else ">";
            i += (std.mem.indexOf(u8, rest, end) orelse rest.len - end.len) + end.len;
            said = " ";
        } else if (rest[0] == '&') {
            const entities = [_][2][]const u8{ .{ "&amp;", "&" }, .{ "&lt;", "<" }, .{ "&gt;", ">" }, .{ "&quot;", "\"" }, .{ "&#39;", "'" }, .{ "&middot;", "·" }, .{ "&rsquo;", "’" }, .{ "&ndash;", "–" }, .{ "&times;", "×" }, .{ "&minus;", "−" }, .{ "&micro;", "µ" }, .{ "&ldquo;", "“" }, .{ "&rdquo;", "”" } };
            const e = for (entities) |e| {
                if (std.mem.startsWith(u8, rest, e[0])) break e;
            } else return error.UnknownEntity;
            i += e[0].len;
            said = e[1];
        } else i += 1;
        const space = said.len == 1 and std.ascii.isWhitespace(said[0]);
        if (!space) try out.appendSlice(a, said) else if (out.items.len > 0 and out.items[out.items.len - 1] != ' ') try out.append(a, ' ');
    }
    return out.items;
}

fn expectSays(text: []const u8, expected: []const u8) !void {
    if (has(text, expected)) return;
    std.debug.print("not said: {s}\nin: {s}\n", .{ expected, text[0..@min(text.len, 1500)] });
    return error.NotSaid;
}

/// The content of the head's tag that starts with `tag`.
fn metaOf(a: Allocator, page: []const u8, comptime tag: []const u8) ![]const u8 {
    const at = (std.mem.indexOf(u8, page, "<meta " ++ tag ++ " content=\"") orelse return error.NoSuchTag) + ("<meta " ++ tag ++ " content=\"").len;
    return textOf(a, page[at .. std.mem.indexOfScalarPos(u8, page, at, '"') orelse return error.NoSuchTag]);
}

test "the performance page leads with four charts in plain numbers: one repeat of each test that all five browsers finished, added up, and the memory of the page in the middle" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const m = try report.build(a, (try fiveBrowsers(a, 26, "2026-12-23T18:50:00Z")).items);
    const page = (try render(a, .{ .linux = &m }, .{})).index_html;
    const leads = try textOf(a, try sectionOf(page, "headline"));
    // query.c, which Lightpanda did not finish, is in no sum: it would be the largest part of each.
    try expectSays(leads, "Wall time to run 2 tests once Crane 5.00 s Chrome 10.00 s Firefox 15.00 s Ladybird 20.00 s Lightpanda 25.00 s");
    try expectSays(leads, "Memory used by a typical page, the middle one of 2 Crane 20.0 MB Chrome 40.0 MB Firefox 60.0 MB Ladybird 80.0 MB Lightpanda 100 MB");
    try expectSays(leads, "Instructions to run 2 tests once Crane 3.00 billion Chrome 6.00 billion Firefox 9.00 billion Ladybird 12.0 billion Lightpanda 15.0 billion");
    try expectSays(leads, "CPU cycles to run 2 tests once Crane 1.20 billion Chrome 2.40 billion Firefox 3.60 billion Ladybird 4.80 billion Lightpanda 6.00 billion");
    // By kind of work: the same rule within a kind; a kind without a finished test is not there.
    const kinds_t = try textOf(a, try panelOf(try sectionOf(page, "kinds"), "t"));
    try expectSays(kinds_t, "Changing the page 2 tests Crane 5.00 s Chrome 10.00 s Firefox 15.00 s Ladybird 20.00 s Lightpanda 25.00 s");
    try testing.expect(!has(kinds_t, "Finding elements"));
}

test "a test's figure is its median repeat in its median run, a count is over that run's own repeats, and memory is read when the test ends" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var recs: std.ArrayList(journal.Record) = .empty;
    const runs = [_]struct { []const f64, u64, u64 }{
        .{ &.{ 1000, 100_000, 9000 }, 6_000_000_000, 40_000_000 },
        .{ &.{ 11_000, 11_000, 11_000, 11_000 }, 12_000_000_000, 50_000_000 },
        .{ &.{50_000}, 10_000_000_000, 90_000_000 },
    };
    for (runs, 0..) |r, i| for ([_]EngineName{ .crane, .chrome }) |name| {
        try recs.append(a, try rec(a, .{ .round = 26, .name = name, .run = @intCast(i), .samples = r[0], .instr = r[1], .cycles = r[1] / 2, .steady = 20_000_000, .end = r[2] }));
    };
    const m = try report.build(a, recs.items);
    const leads = try textOf(a, try sectionOf((try render(a, .{ .linux = &m }, .{})).index_html, "headline"));
    // The runs' medians are 9, 11 and 50 s; their instructions a repeat 2, 3 and 10 billion.
    try expectSays(leads, "Wall time to run 1 test once Crane 11.00 s Chrome 11.00 s");
    try expectSays(leads, "Instructions to run 1 test once Crane 3.00 billion Chrome 3.00 billion");
    try expectSays(leads, "CPU cycles to run 1 test once Crane 1.50 billion");
    // Not the 20 MB that are left once the page is idle.
    try expectSays(leads, "the middle one of 1 Crane 50.0 MB");
}

test "no percentage and no ratio of Crane to a browser on the page, in its head or its tooltips" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var recs = try fiveBrowsers(a, 26, "2026-12-23T18:50:00Z");
    try addEngine(a, &recs, 26, "2026-12-23T18:50:00Z", .{ .crane_control, "6d1c8ba7b60" }, 7, &three);
    const m = try report.build(a, recs.items);
    const page = (try render(a, .{ .linux = &m, .speedometer = try speedometerOf(a) }, .{})).index_html;
    const body = std.mem.indexOf(u8, page, "<body>") orelse return error.NoBody;
    const text = try textOf(a, page[body..]);
    for ([_][]const u8{ "%", "×", " times less", " times more", "a share of", "a multiple of" }) |ratio| if (has(text, ratio)) {
        std.debug.print("the page says \"{s}\"\n", .{ratio});
        return error.ARatio;
    };
    // The head's texts and each bar's tooltip.
    var at: usize = 0;
    for ([_][]const u8{ " content=\"", " data-tip=\"" }) |attribute| {
        at = 0;
        while (std.mem.indexOfPos(u8, page, at, attribute)) |i| {
            const start = i + attribute.len;
            at = std.mem.indexOfScalarPos(u8, page, start, '"') orelse page.len;
            if (has(page[start..at], "%") or has(page[start..at], "&times;")) return error.ARatio;
        }
    }
    try testing.expect(at > 0);
}

test "the page's head says what the first two charts say, and names and tells the picture, its address with its hash" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const m = try report.build(a, (try fiveBrowsers(a, 26, "2026-12-23T18:50:00Z")).items);
    const out = try render(a, .{ .linux = &m }, .{});
    const page = out.index_html;
    try testing.expect(has(page, "<title>Crane performance: round 26L</title>"));
    const time = "Crane 5.00 s, Chrome 10.00 s, Firefox 15.00 s, Ladybird 20.00 s, Lightpanda 25.00 s";
    const memory = "Crane 20 MB, Chrome 40 MB, Firefox 60 MB, Ladybird 80 MB, Lightpanda 100 MB";
    const description = "Crane beside Chrome, Firefox, Ladybird and Lightpanda in plain numbers. 2 tests take " ++ time ++ ". A typical page takes " ++ memory ++ ". Round 26L, on Linux, where Safari does not run; lower is better.";
    try testing.expectEqualStrings(description, try metaOf(a, page, "name=\"description\""));
    try testing.expectEqualStrings(description, try metaOf(a, page, "property=\"og:description\""));
    try testing.expectEqualStrings(description, try metaOf(a, page, "name=\"twitter:description\""));
    const picture = "Two bar charts. Wall time of 2 tests: " ++ time ++ ". Memory of a typical page: " ++ memory ++ ".";
    try testing.expectEqualStrings(picture, try metaOf(a, page, "property=\"og:image:alt\""));
    try testing.expectEqualStrings(picture, try metaOf(a, page, "name=\"twitter:image:alt\""));
    const address = try metaOf(a, page, "property=\"og:image\"");
    try testing.expect(std.mem.startsWith(u8, address, "https://crane-casa.github.io/crane/performance/card.png?v="));
    try testing.expectEqualStrings(address, try metaOf(a, page, "name=\"twitter:image\""));
    // Another picture, another address: a site that keeps the old one asks for the new.
    const other = try report.build(a, (try fiveBrowsers(a, 27, "2026-12-24T18:50:00Z")).items);
    try testing.expect(!std.mem.eql(u8, address, try metaOf(a, (try render(a, .{ .linux = &other }, .{})).index_html, "property=\"og:image\"")));
}

test "the switch: a radio input for each measure, the first one checked, and a panel for each of them in every section it is over" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const m = try report.build(a, (try fiveBrowsers(a, 26, "2026-12-23T18:50:00Z")).items);
    const page = (try render(a, .{ .linux = &m }, .{})).index_html;
    var values: std.ArrayList([]const u8) = .empty;
    var at: usize = 0;
    const input = "<input type=\"radio\" name=\"measure\" value=\"";
    while (std.mem.indexOfPos(u8, page, at, input)) |i| {
        at = i + input.len;
        try values.append(a, page[at..][0..1]);
    }
    try testing.expectEqual(@as(usize, 4), values.items.len);
    try testing.expectEqual(@as(usize, 1), std.mem.count(u8, page, " checked>"));
    for (values.items) |v| {
        const has_panel = try std.fmt.allocPrint(a, "<div class=\"panel\" data-m=\"{s}\">", .{v});
        inline for (.{ "kinds", "progress", "behind", "round" }) |id| try testing.expectEqual(@as(usize, 1), std.mem.count(u8, try sectionOf(page, id), has_panel));
        // The rule that shows the panels of the checked one.
        try testing.expect(has(page, try std.fmt.allocPrint(a, ".by-measure:has([value=\"{s}\"]:checked) [data-m=\"{s}\"]", .{ v, v })));
    }
}

/// A series over one test: a round's number, the time its rows ended, and what
/// one repeat took Crane, in ms. Chrome takes 3,600 ms and Firefox 2,700.
fn seriesOf(a: Allocator, rounds: []const struct { u32, []const u8, f64 }) !std.ArrayList(journal.Record) {
    var out: std.ArrayList(journal.Record) = .empty;
    for (rounds) |r| for ([_]struct { EngineName, []const u8, f64 }{ .{ .crane, "d7333c983ce", r[2] }, .{ .chrome, "160.0.8195.19", 3600 }, .{ .firefox, "162.0", 2700 } }) |e| {
        const ms = e[2];
        const count: u64 = @intFromFloat(ms * 1e7);
        try out.append(a, try rec(a, .{ .round = r[0], .time = r[1], .name = e[0], .version = e[1], .ms = ms, .instr = 2 * count, .cycles = count, .steady = 30_000_000, .peak = 30_000_000 }));
    };
    return out;
}

const december = [_]struct { u32, []const u8, f64 }{
    .{ 14, "2026-12-10T18:00:00Z", 20_690 }, .{ 15, "2026-12-12T10:00:00Z", 4180 }, .{ 16, "2026-12-13T10:00:00Z", 4200 }, .{ 17, "2026-12-14T10:00:00Z", 4250 },
    // Two rounds in a day: the later one is the day's.
    .{ 18, "2026-12-15T10:00:00Z", 4900 },   .{ 19, "2026-12-15T15:00:00Z", 4240 }, .{ 20, "2026-12-16T10:00:00Z", 4220 }, .{ 21, "2026-12-17T10:00:00Z", 4210 },
    .{ 22, "2026-12-18T10:00:00Z", 4720 },   .{ 23, "2026-12-19T10:00:00Z", 4300 }, .{ 24, "2026-12-20T10:00:00Z", 3960 }, .{ 25, "2026-12-21T10:00:00Z", 3810 },
    // The 23rd still, 8:10 PM ET: the next day only in UTC.
    .{ 26, "2026-12-24T01:10:00Z", 1620 },
};

test "Crane day by day: the last twelve days at most, a day's last round, a blank slot for a day without one, the browsers' latest values across, and where the series began" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var recs = try seriesOf(a, &december);
    // A test that came with the last round is not one that every round has had.
    try addEngine(a, &recs, 26, "2026-12-24T01:10:00Z", .{ .crane, "d7333c983ce" }, 1, three[2..]);
    const m = try report.build(a, recs.items);
    const progress = try sectionOf((try render(a, .{ .linux = &m }, .{})).index_html, "progress");
    const time = try panelOf(progress, "t");
    try expectSays(try textOf(a, time), "Seconds to run the one test that every round has had. On December 10 it was 20.69. Chrome 3.60 Firefox 2.70 4.18 4.20 4.25 4.24 4.22 4.21 4.72 4.30 3.96 3.81 1.62 12 13 14 15 16 17 18 19 20 21 22 23 December 2026");
    try testing.expectEqual(@as(usize, 11), std.mem.count(u8, time, "class=\"stick\""));
    try testing.expectEqual(@as(usize, 1), std.mem.count(u8, time, "<li class=\"col none\"></li>"));
    try testing.expect(has(time, "<li class=\"none\">22</li>"));
    try testing.expect(has(time, "data-tip=\"December 15, round 19L|4.24 s\""));
    try testing.expect(has(time, "data-tip=\"December 23, round 26L|1.62 s\""));
    try testing.expect(!has(time, "18L"));
    // The first round's memory is no higher than the chart: nothing to say of it.
    try expectSays(try textOf(a, try panelOf(progress, "m")), "Megabytes of a typical page, over the one page that every round has had. Chrome 30.0 Firefox 30.0 30.0");
    try expectSays(try textOf(a, try panelOf(progress, "i")), "Billions of instructions for the one test that every round has had. On December 10 it was 206.9. Chrome 36.0 Firefox 27.0 41.8 42.0");
    // Every round, the newest first.
    try expectSays(try textOf(a, progress), "Every round in numbers Round Date Wall time, s Memory, MB Instructions, billion CPU cycles, billion 26L 2026-12-23 1.62 30.0 16.2 8.1 25L 2026-12-21 3.81");
    try expectSays(try textOf(a, progress), "18L 2026-12-15 4.90 30.0 49.0 24.5");
    try expectSays(try textOf(a, progress), "14L 2026-12-10 20.69 30.0 206.9 103.5");

    // One more day: the chart moves on, by the calendar.
    try recs.appendSlice(a, (try seriesOf(a, &.{.{ 27, "2026-12-24T10:00:00Z", 1500 }})).items);
    const next = try report.build(a, recs.items);
    const moved = try panelOf(try sectionOf((try render(a, .{ .linux = &next }, .{})).index_html, "progress"), "t");
    try expectSays(try textOf(a, moved), "4.20 4.25 4.24 4.22 4.21 4.72 4.30 3.96 3.81 1.62 1.50 13 14 15 16 17 18 19 20 21 22 23 24 December 2026");
    try testing.expect(!has(moved, "round 15L"));
}

/// A test on a day of the history: what one repeat of it takes that day's Crane and, beside it, the Crane of the round
/// before; how many calls it makes, and which page it is on.
const OfDay = struct {
    name: []const u8,
    ms: f64,
    /// What the Crane of the round before took on this day's page.
    before_ms: f64,
    ops: u64 = 1000,
    page: []const u8 = "1111111111111111",
    /// Millions of instructions a repeat, of both; null for the ms.
    instr: ?f64 = null,
    before_instr: ?f64 = null,
    mb: u64 = 30,
    before_mb: u64 = 30,
};

/// A digest made of one digit: a build of a day.
fn buildSha(comptime digit: u8) []const u8 {
    return &@as([64]u8, @splat(digit));
}

/// A round of the history: today's Crane, the one of the round before beside it, Chrome at twice and Firefox at three
/// times what Crane takes.
fn addDay(a: Allocator, out: *std.ArrayList(journal.Record), round: u32, time: []const u8, now: []const u8, before: []const u8, tests: []const OfDay) !void {
    for (tests) |t| {
        const page = try std.fmt.allocPrint(a, "workloads/{s}.html", .{t.name});
        const inputs = try a.dupe(journal.Input, &.{.{ .file = page, .sha = t.page }});
        const sides = [_]struct { EngineName, []const u8, f64, f64, u64 }{
            .{ .crane, now, t.ms, t.instr orelse t.ms, t.mb },
            .{ .crane_control, before, t.before_ms, t.before_instr orelse t.before_ms, t.before_mb },
            .{ .chrome, sha_b, 2 * t.ms, 2 * t.ms, 2 * t.mb },
            .{ .firefox, sha_b, 3 * t.ms, 3 * t.ms, 3 * t.mb },
        };
        for (sides) |s| {
            const count: u64 = @intFromFloat(@round(s[3] * 2e6));
            try out.append(a, try rec(a, .{ .round = round, .time = time, .name = s[0], .version = s[1][0..11], .sha = s[1], .workload = t.name, .page = page, .inputs = inputs, .settings = "timed iterations=10 code=1", .ops = t.ops, .ms = s[2], .instr = count, .cycles = count / 2, .steady = s[4] * 1_000_000, .peak = s[4] * 1_000_000 }));
        }
    }
}

test "the days of the history are the same work: a test whose page asks for more of the same calls counts with the latest's in each of them, and one whose page does something else is in none (GitHub #2711)" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var recs: std.ArrayList(journal.Record) = .empty;
    try addDay(a, &recs, 33, "2026-12-31T01:00:00Z", buildSha('3'), buildSha('2'), &.{
        .{ .name = "dom.a", .ms = 1000, .before_ms = 1000 },
        .{ .name = "dom.b", .ms = 500, .before_ms = 500 },
        .{ .name = "dom.c", .ms = 200, .before_ms = 200 },
        .{ .name = "dom.d", .ms = 400, .before_ms = 400 },
    });
    // dom.b's page makes three times the calls; dom.c's makes as many, and each does twice the work; dom.d's has
    // another test on it now, and what it does itself is what it did.
    const later = [_]OfDay{
        .{ .name = "dom.a", .ms = 1000, .before_ms = 1000 },
        .{ .name = "dom.b", .ms = 1500, .before_ms = 1500, .ops = 3000, .page = "2222222222222222" },
        .{ .name = "dom.c", .ms = 400, .before_ms = 400, .page = "2222222222222222", .before_mb = 60, .mb = 60 },
        .{ .name = "dom.d", .ms = 100, .before_ms = 400, .page = "2222222222222222" },
    };
    try addDay(a, &recs, 34, "2027-01-01T09:30:00Z", buildSha('4'), buildSha('3'), &later);
    const m = try report.build(a, recs.items);
    const progress = try sectionOf((try render(a, .{ .linux = &m }, .{})).index_html, "progress");
    const time = try textOf(a, try panelOf(progress, "t"));
    // December 30: 1,000 and three times 500 and 400; January 1: 1,000, 1,500 and the 100 that Crane made of it.
    try expectSays(time, "Seconds to run the 3 tests that every round has had. One more is left out: what its page does was changed between two rounds.");
    try expectSays(time, "2.90 2.60 30 31 1");
    // The levels are of the same tests.
    try expectSays(time, "Chrome 5.20 Firefox 7.80");
    try expectSays(try textOf(a, try panelOf(progress, "i")), "Billions of instructions for the 3 tests that every round has had. One more is left out:");
    try expectSays(try textOf(a, try panelOf(progress, "c")), "Billions of CPU cycles for the 3 tests that every round has had. One more is left out:");
    // Memory is the page's, and no number of calls makes one of it: what the same Crane holds at the end says whether it is the same page.
    try expectSays(try textOf(a, try panelOf(progress, "m")), "Megabytes of a typical page, over the 3 pages that every round has had. One more is left out:");
    // Which they are is behind the rounds.
    try expectSays(try textOf(a, progress), "34L 2027-01-01 2.60 30.0");
    try expectSays(try textOf(a, progress), "33L 2026-12-30 2.90 30.0");
    try expectSays(try textOf(a, progress), "Left out, because the same build of Crane does more or less work on the page of today than on the one before: dom.c .");
    try expectSays(try textOf(a, progress), "Counted in every round with as many calls as the page makes today: dom.b .");

    // A round whose older build is not the one of the round before says nothing of the page: what changed is left out.
    var unknown: std.ArrayList(journal.Record) = .empty;
    for (recs.items) |r| {
        var x = r;
        if (r.round == 34 and r.engine.name == .crane_control) x.engine.binary_sha256 = buildSha('9');
        try unknown.append(a, x);
    }
    const n = try report.build(a, unknown.items);
    try expectSays(try textOf(a, try panelOf(try sectionOf((try render(a, .{ .linux = &n }, .{})).index_html, "progress"), "t")), "Seconds to run the one test that every round has had. 3 more are left out: what their pages do was changed between two rounds.");
}

test "the start of a browser is in no figure of a round whose runner made it longer, and the page says so (GitHub #2711)" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const starts = struct {
        fn round(to: Allocator, n: u32, time: []const u8) !std.ArrayList(journal.Record) {
            var recs = try fiveBrowsers(to, n, time);
            for (five, 1..) |b, times| try recs.append(to, try rec(to, .{ .round = n, .time = time, .name = b[0], .version = b[1], .workload = "startup.idle-page", .kind = .startup, .samples = try to.dupe(f64, &.{50.0 * @as(f64, @floatFromInt(times))}), .instr = null, .ops = 0 }));
            return recs;
        }
    };
    var recs = try starts.round(a, 35, "2027-01-02T09:30:00Z");
    const m = try report.build(a, recs.items);
    const page = (try render(a, .{ .linux = &m }, .{})).index_html;
    try expectSays(try textOf(a, try sectionOf(page, "headline")), "Wall time to run 2 tests once Crane 5.00 s Chrome 10.00 s");
    const said = "The start of the browser is not in it: on some days the measuring program added up to 40 ms to it.";
    try expectSays(try textOf(a, try panelOf(try sectionOf(page, "progress"), "t")), "Seconds to run the 3 tests that every round has had. " ++ said);
    // A start has a time and nothing else.
    try testing.expect(!has(try textOf(a, try panelOf(try sectionOf(page, "progress"), "i")), "start of the browser"));
    try expectSays(try textOf(a, try sectionOf(page, "method")), "The start of a browser is in no sum of this round: the measuring program made it up to 40 ms longer.");

    // The next round's is as long as the browser makes it: it counts in that round's sums, and in the days' not as long as
    // one of them has none.
    try recs.appendSlice(a, (try starts.round(a, 36, "2027-01-03T09:30:00Z")).items);
    const n = try report.build(a, recs.items);
    const next = (try render(a, .{ .linux = &n }, .{})).index_html;
    try expectSays(try textOf(a, try sectionOf(next, "headline")), "Wall time to run 3 tests once Crane 5.05 s Chrome 10.10 s");
    try expectSays(try textOf(a, try panelOf(try sectionOf(next, "progress"), "t")), "Seconds to run the 3 tests that every round has had. " ++ said);
    try testing.expect(!has(try textOf(a, try sectionOf(next, "method")), "The start of a browser"));
}

test "a day whose line moves by more than three in a hundred: the three tests that did most of it, and what the build of the day before took again on that day (GitHub #2711)" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var recs: std.ArrayList(journal.Record) = .empty;
    try addDay(a, &recs, 33, "2026-12-31T01:00:00Z", buildSha('3'), buildSha('2'), &.{
        .{ .name = "dom.a", .ms = 1000, .before_ms = 1000 },
        .{ .name = "dom.b", .ms = 500, .before_ms = 500 },
        .{ .name = "dom.c", .ms = 400, .before_ms = 400 },
        .{ .name = "dom.d", .ms = 100, .before_ms = 100 },
        .{ .name = "dom.e", .ms = 50, .before_ms = 50 },
    });
    // January 1: 2,050 to 2,100 ms, less than three in a hundred.
    try addDay(a, &recs, 34, "2027-01-01T09:30:00Z", buildSha('4'), buildSha('3'), &.{
        .{ .name = "dom.a", .ms = 1050, .before_ms = 1000 },
        .{ .name = "dom.b", .ms = 500, .before_ms = 500 },
        .{ .name = "dom.c", .ms = 400, .before_ms = 400 },
        .{ .name = "dom.d", .ms = 100, .before_ms = 100 },
        .{ .name = "dom.e", .ms = 50, .before_ms = 50 },
    });
    // January 2: 2,100 to 2,700 ms. The build of January 1 takes 200 of them as well.
    try addDay(a, &recs, 35, "2027-01-02T09:30:00Z", buildSha('5'), buildSha('4'), &.{
        .{ .name = "dom.a", .ms = 1000, .before_ms = 1050, .instr = 1050, .before_instr = 1050 },
        .{ .name = "dom.b", .ms = 900, .before_ms = 700, .instr = 500, .before_instr = 500 },
        .{ .name = "dom.c", .ms = 420, .before_ms = 400, .instr = 400, .before_instr = 400 },
        .{ .name = "dom.d", .ms = 200, .before_ms = 100, .instr = 100, .before_instr = 100 },
        .{ .name = "dom.e", .ms = 180, .before_ms = 50, .instr = 50, .before_instr = 50 },
    });
    const m = try report.build(a, recs.items);
    const page = (try render(a, .{ .linux = &m }, .{})).index_html;
    const progress = try sectionOf(page, "progress");
    const time = try textOf(a, try panelOf(progress, "t"));
    try expectSays(time, "January 2: from 2.10 s to 2.70 s. Most of it: dom.b (500 to 900 ms), dom.e (50 to 180 ms) and dom.d (100 to 200 ms). The build of January 1, run again on January 2, took 0.20 s more than on its own day: that much is not Crane’s.");
    // The day that moved less is not explained, and neither is a measure that stood still.
    try testing.expect(!has(time, "January 1: from"));
    try testing.expect(!has(try textOf(a, try panelOf(progress, "i")), ": from"));
    try testing.expect(!has(try textOf(a, try panelOf(progress, "m")), ": from"));

    // A build that took the same again: all of it is Crane's.
    for (recs.items) |*r| if (r.round == 35 and r.engine.name == .crane_control and std.mem.eql(u8, r.workload, "dom.b")) {
        r.wall_ms = &.{ 500, 500 };
    };
    const same = try report.build(a, recs.items);
    const own = try textOf(a, try panelOf(try sectionOf((try render(a, .{ .linux = &same }, .{})).index_html, "progress"), "t"));
    try expectSays(own, "The build of January 1, run again on January 2, took what it took on its own day: the step is Crane’s.");

    // Without that build beside it nobody knows.
    for (recs.items) |*r| if (r.round == 35 and r.engine.name == .crane_control) {
        r.engine.binary_sha256 = buildSha('9');
    };
    const unknown = try report.build(a, recs.items);
    const open = try textOf(a, try panelOf(try sectionOf((try render(a, .{ .linux = &unknown }, .{})).index_html, "progress"), "t"));
    try expectSays(open, "and dom.d (100 to 200 ms).");
    try testing.expect(!has(open, "run again on"));
}

test "a round that timed only Crane: each browser's figures stand from the last round that timed it, and the page says when that was" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var recs = try fiveBrowsers(a, 26, "2026-12-23T18:50:00Z");
    // The next day's round: Crane alone, in half the time.
    const faster = [_]Cost{ .{ "dom.a", 1000, 500_000_000, 200_000_000, 10_000_000 }, .{ "dom.b", 1500, 1_000_000_000, 400_000_000, 30_000_000 }, .{ "query.c", 4500, 3_500_000_000, 1_500_000_000, 500_000_000 } };
    try addEngine(a, &recs, 27, "2026-12-24T10:00:00Z", .{ .crane, "0123456789a" }, 1, &faster);
    const m = try report.build(a, recs.items);
    const page = (try render(a, .{ .linux = &m }, .{})).index_html;
    try testing.expect(has(page, "<title>Crane performance: round 27L</title>"));
    try expectSays(try textOf(a, try sectionOf(page, "headline")), "Wall time to run 2 tests once Crane 2.50 s Chrome 10.00 s Firefox 15.00 s Ladybird 20.00 s Lightpanda 25.00 s");
    try expectSays(try textOf(a, try panelOf(try sectionOf(page, "progress"), "t")), "Chrome 28.00 Firefox 42.00 14.00 7.00 23 24 December 2026");
    try expectSays(try textOf(a, try sectionOf(page, "method")), "Crane runs every test in every round. Another browser runs a test again when the test, the browser or the machine has changed, and all of them once a week. Chrome, Firefox, Ladybird and Lightpanda: every test from round 26L (December 23, 2026).");
    try expectSays(try textOf(a, try sectionOf(page, "method")), "Lightpanda : query.c timed out");
    // A round that timed them all has nothing to say of that.
    try testing.expect(!has((try render(a, .{ .linux = &(try report.build(a, (try fiveBrowsers(a, 26, "2026-12-23T18:50:00Z")).items)) }, .{})).index_html, "it was measured in"));
    const all = try report.build(a, (try fiveBrowsers(a, 26, "2026-12-23T18:50:00Z")).items);
    const method = try textOf(a, try sectionOf((try render(a, .{ .linux = &all }, .{})).index_html, "method"));
    try testing.expect(!has(method, "in every round"));
    try testing.expect(!has(method, "from round"));
    try expectSays(method, "add up the tests that all five browsers finished.");
}

/// What each of `three`'s tests rests on in round 26, and in round 28, when dom.b's page is another one.
const before_28 = [_]journal.Input{ .{ .file = "workloads/b.html", .sha = "0000000000000000" }, .{ .file = "harness.js", .sha = "0000000000000000" } };
const from_28 = [_]journal.Input{ .{ .file = "workloads/b.html", .sha = "ffffffffffffffff" }, .{ .file = "harness.js", .sha = "0000000000000000" } };

/// Round 26L: the five browsers on `three`, each test on a page of its own. Round 27L: Crane alone. Round 28L: Crane on
/// all, and the others on dom.b alone, whose page has changed: there each takes half of what it took.
fn threeRounds(a: Allocator) !std.ArrayList(journal.Record) {
    var out: std.ArrayList(journal.Record) = .empty;
    for ([_]struct { u32, []const u8 }{ .{ 26, "2026-12-23T18:50:00Z" }, .{ 27, "2026-12-24T10:00:00Z" }, .{ 28, "2026-12-25T10:00:00Z" } }) |round| for (five, 1..) |b, times| for (three) |c| {
        const changed = std.mem.eql(u8, c[0], "dom.b");
        if (b[0] != .crane and (round[0] == 27 or (round[0] == 28 and !changed))) continue;
        const by: f64 = @floatFromInt(times);
        const half: u64 = if (round[0] == 28 and changed) 2 else 1;
        const inputs: []const journal.Input = if (!changed) &.{ .{ .file = "workloads/x.html", .sha = "0000000000000000" }, .{ .file = "harness.js", .sha = "0000000000000000" } } else if (round[0] == 28) &from_28 else &before_28;
        try out.append(a, try rec(a, .{
            .round = round[0],
            .time = round[1],
            .name = b[0],
            .version = b[1],
            .workload = c[0],
            .page = if (changed) "workloads/b.html" else "workloads/x.html",
            .ms = c[1] * by / @as(f64, @floatFromInt(half)),
            .instr = 2 * c[2] * times / half,
            .cycles = 2 * c[3] * times / half,
            .steady = c[4] * times,
            .peak = c[4] * times,
            .inputs = inputs,
            .settings = "s",
        }));
    };
    return out;
}

test "a browser's figures stand test by test: one that ran a changed page alone keeps its other figures, and each figure says its round where that is not the day's own" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var recs = try threeRounds(a);
    // The Crane of round 27L on the changed page of dom.b: its calls are what they were (GitHub #2711).
    try recs.append(a, try rec(a, .{ .round = 28, .time = "2026-12-25T10:00:00Z", .name = .crane_control, .version = "d7333c983ce", .workload = "dom.b", .page = "workloads/b.html", .ms = three[1][1], .instr = 2 * three[1][2], .cycles = 2 * three[1][3], .steady = three[1][4], .peak = three[1][4], .inputs = &from_28, .settings = "s" }));
    const m = try report.build(a, recs.items);
    const page = (try render(a, .{ .linux = &m }, .{})).index_html;
    try testing.expect(has(page, "<title>Crane performance: round 28L</title>"));
    // dom.a and query.c of round 26L, dom.b of round 28L.
    try expectSays(try textOf(a, try sectionOf(page, "headline")), "Wall time to run 3 tests once Crane 12.50 s Chrome 25.00 s Firefox 37.50 s Ladybird 50.00 s Lightpanda 62.50 s");
    // A column says the round that most of its figures are of, a figure of another round its own.
    const time = try textOf(a, try panelOf(try sectionOf(page, "round"), "t"));
    try expectSays(time, "Time of one call. The bars compare the browsers within a row. A small 26L beside a name or a number is the round it was measured in. Test Unit Crane Chrome 26L Firefox 26L Ladybird 26L Lightpanda 26L dom.a ms 2.0 4.0 6.0 8.0 10.0 dom.b µs 1,500 3,000 28L 4,500 28L 6,000 28L 7,500 28L query.c ms 9.0 18.0 27.0 36.0 45.0");
    // A bar says it to a pointer: a sum its rounds, one call its own.
    try testing.expect(has(try sectionOf(page, "headline"), "data-tip=\"Chrome 160.0.8195.19, rounds 26L and 28L|25,000.00 ms\""));
    try testing.expect(has(try sectionOf(page, "headline"), "data-tip=\"Crane build d7333c983ce|12,500.00 ms\""));
    // Finding elements is query.c alone.
    try testing.expect(has(try panelOf(try sectionOf(page, "kinds"), "t"), "data-tip=\"Chrome 160.0.8195.19, round 26L|18,000.00 ms\""));
    try expectSays(try textOf(a, try sectionOf(page, "method")), "Another browser runs a test again when the test, the browser or the machine has changed, and all of them once a week. Chrome, Firefox, Ladybird and Lightpanda: 2 tests from round 26L (December 23, 2026), 1 from this round.");
    // The browsers' lines across the days are over every test still, though round 28L timed them on one.
    try expectSays(try textOf(a, try panelOf(try sectionOf(page, "progress"), "t")), "Seconds to run the 3 tests that every round has had. Chrome 25.00 Firefox 37.50 14.00 14.00 12.50 23 24 25 December 2026");
}

test "how a browser was started is read from a test that it ran: one that it was left out of has no flags" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var recs = try fiveBrowsers(a, 26, "2026-12-23T18:50:00Z");
    var left_out = try rec(a, .{ .round = 26, .name = .chrome, .version = "160.0.8195.19", .workload = "a11y.snapshot-docs", .status = .unsupported, .samples = &.{}, .instr = null });
    left_out.engine.flags = &.{};
    try recs.append(a, left_out);
    const m = try report.build(a, recs.items);
    try expectSays(try textOf(a, try sectionOf((try render(a, .{ .linux = &m }, .{})).index_html, "method")), "Chrome runs with --no-sandbox ,");
}

test "one call beside Chrome's and Firefox's says of which round each is, and why one of them has none (GitHub #1639)" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var recs: std.ArrayList(journal.Record) = .empty;
    // Chrome is ahead of Crane on dom.a, where Firefox gives no result, and Firefox on dom.b, where Chrome is behind Crane.
    for ([_]struct { []const u8, f64, ?f64 }{ .{ "dom.a", 1, null }, .{ "dom.b", 4, 1 } }) |t| {
        try recs.append(a, try rec(a, .{ .round = 26, .name = .crane, .workload = t[0], .ms = 3 }));
        try recs.append(a, try rec(a, .{ .round = 26, .name = .chrome, .version = "160", .workload = t[0], .ms = t[1] }));
        try recs.append(a, try rec(a, if (t[2]) |ms| .{ .round = 26, .name = .firefox, .version = "162", .workload = t[0], .ms = ms } else .{ .round = 26, .name = .firefox, .version = "162", .workload = t[0], .status = .timeout, .samples = &.{}, .instr = null }));
    }
    const own = try report.build(a, recs.items);
    const same_day = try panelOf(try sectionOf((try render(a, .{ .linux = &own }, .{})).index_html, "behind"), "t");
    try expectSays(try textOf(a, same_day), "in how many of 2 tests Crane 2 Chrome 1 Firefox 0 Each of Crane’s gaps to the better of the two, for one call. dom.a Crane 3,000 ns Chrome 1,000 ns Firefox timed out dom.b Crane 3,000 ns Chrome 4,000 ns Firefox 1,000 ns");
    try testing.expect(has(same_day, "data-tip=\"Chrome|1,000 ns\""));
    try testing.expect(has(same_day, "data-tip=\"Firefox|timed out\""));
    // What has no figure has no bar: three count, two and three are calls.
    try testing.expectEqual(@as(usize, 3 + 2 + 3), std.mem.count(u8, same_day, "<span class=\"bar\""));
    // The next day runs Crane alone.
    for ([_][]const u8{ "dom.a", "dom.b" }) |workload| try recs.append(a, try rec(a, .{ .round = 27, .name = .crane, .version = "2", .workload = workload, .ms = 3 }));
    const m = try report.build(a, recs.items);
    const behind = try panelOf(try sectionOf((try render(a, .{ .linux = &m }, .{})).index_html, "behind"), "t");
    try testing.expect(has(behind, "data-tip=\"Crane|3,000 ns\""));
    try testing.expect(has(behind, "data-tip=\"Chrome, round 26L|1,000 ns\""));
    try testing.expect(has(behind, "data-tip=\"Firefox, round 26L|1,000 ns\""));
}

test "a figure of a page that has changed since, of another version, or of a test that is gone does not stand beside Crane's" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // Round 28L without the others' second look at dom.b: their figure is of the page as it was.
    var recs: std.ArrayList(journal.Record) = .empty;
    for ((try threeRounds(a)).items) |r| if (!(r.round == 28 and r.engine.name != .crane)) try recs.append(a, r);
    // And a test that only round 26L's suite had.
    for (five) |b| try recs.append(a, try rec(a, .{ .round = 26, .time = "2026-12-23T18:50:00Z", .name = b[0], .version = b[1], .workload = "dom.gone" }));
    const m = try report.build(a, recs.items);
    const page = (try render(a, .{ .linux = &m }, .{})).index_html;
    try expectSays(try textOf(a, try sectionOf(page, "headline")), "Wall time to run 2 tests once Crane 11.00 s Chrome 22.00 s");
    const time = try textOf(a, try panelOf(try sectionOf(page, "round"), "t"));
    try expectSays(time, "dom.b µs 1,500 not run not run not run not run");
    try testing.expect(!has(time, "dom.gone"));
    // Another Chrome in round 28L, on dom.b alone: what the one before did on the other pages is not its.
    const other = try threeRounds(a);
    for (other.items) |*r| if (r.round == 28 and r.engine.name == .chrome) {
        r.engine.version = "161.0.1";
    };
    const updated = try report.build(a, other.items);
    const after = try textOf(a, try panelOf(try sectionOf((try render(a, .{ .linux = &updated }, .{})).index_html, "round"), "t"));
    try expectSays(after, "dom.b µs 1,500 3,000 4,500 28L 6,000 28L 7,500 28L");
    try expectSays(after, "dom.a ms 2.0 not run 6.0 8.0 10.0");
    try expectSays(try textOf(a, try sectionOf((try render(a, .{ .linux = &updated }, .{})).index_html, "method")), "once a week. Chrome: every test from this round. Firefox, Ladybird and Lightpanda: 2 tests from round 26L (December 23, 2026), 1 from this round.");
}

test "how often each browser ran: one number for all of them, and Crane's own beside the others' where a round timed Crane alone" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var recs: std.ArrayList(journal.Record) = .empty;
    for (0..3) |run| for (five[0..4]) |b| try recs.append(a, try rec(a, .{ .round = 27, .name = b[0], .version = b[1], .run = @intCast(run) }));
    const all = try report.build(a, recs.items);
    try expectSays(try textOf(a, try sectionOf((try render(a, .{ .linux = &all }, .{})).index_html, "method")), "Each browser runs every test three times on one idle machine: AMD");
    // The next day no browser and no test has changed: Crane runs alone, and more often.
    for (0..5) |run| try recs.append(a, try rec(a, .{ .round = 28, .name = .crane, .version = "0123456789a", .run = @intCast(run), .time = "2026-12-25T10:00:00Z" }));
    const alone = try report.build(a, recs.items);
    const method = try textOf(a, try sectionOf((try render(a, .{ .linux = &alone }, .{})).index_html, "method"));
    try expectSays(method, "Crane runs every test five times, the other browsers three times, on one idle machine: AMD");
    try testing.expect(!has(method, "Each browser runs"));
    // A browser that came new the day after, and ran twice there.
    for (0..2) |run| for ([_]EngineName{ .crane, .lightpanda }) |name| try recs.append(a, try rec(a, .{ .round = 29, .name = name, .version = "1", .run = @intCast(run), .time = "2026-12-26T10:00:00Z" }));
    const mixed = try report.build(a, recs.items);
    try expectSays(try textOf(a, try sectionOf((try render(a, .{ .linux = &mixed }, .{})).index_html, "method")), "Crane runs every test twice, the other browsers two to three times, on one idle machine: AMD");
}

test "how often a test ran, where a round has fewer runs of some tests than of others: at least and at most (GitHub #1503)" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // The first run of dom.a was left out, in every browser.
    var recs: std.ArrayList(journal.Record) = .empty;
    for (0..3) |run| for (five[0..4]) |b| for ([_][]const u8{ "dom.a", "dom.b" }) |workload| {
        if (run == 0 and std.mem.eql(u8, workload, "dom.a")) continue;
        try recs.append(a, try rec(a, .{ .round = 28, .name = b[0], .version = b[1], .workload = workload, .run = @intCast(run) }));
    };
    const cut = try report.build(a, recs.items);
    try expectSays(try textOf(a, try sectionOf((try render(a, .{ .linux = &cut }, .{})).index_html, "method")), "Each browser runs every test two to three times on one idle machine: AMD");
    // The next day Crane runs alone, and the others' figures stand.
    for (0..5) |run| for ([_][]const u8{ "dom.a", "dom.b" }) |workload| try recs.append(a, try rec(a, .{ .round = 29, .name = .crane, .version = "0123456789a", .workload = workload, .run = @intCast(run), .time = "2026-12-26T10:00:00Z" }));
    const next = try report.build(a, recs.items);
    try expectSays(try textOf(a, try sectionOf((try render(a, .{ .linux = &next }, .{})).index_html, "method")), "Crane runs every test five times, the other browsers two to three times, on one idle machine: AMD");
}

test "how often a test ran: one that a browser does not have ran no times in it, however often the round says so (GitHub #1639)" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // Three runs of a round of all; the next day five of Crane alone, in which the others have a row each for a test that
    // is Crane's own.
    var recs: std.ArrayList(journal.Record) = .empty;
    for (0..3) |run| for (five[0..4]) |b| try recs.append(a, try rec(a, .{ .round = 28, .name = b[0], .version = b[1], .run = @intCast(run) }));
    for (0..5) |run| {
        const day = "2026-12-26T10:00:00Z";
        for ([_][]const u8{ "dom.a", "dump.links-docs" }) |workload| try recs.append(a, try rec(a, .{ .round = 29, .name = .crane, .version = "0123456789a", .workload = workload, .run = @intCast(run), .time = day }));
        for (five[1..4]) |b| try recs.append(a, try rec(a, .{ .round = 29, .name = b[0], .version = b[1], .workload = "dump.links-docs", .run = @intCast(run), .time = day, .status = .unsupported, .samples = &.{}, .instr = null }));
    }
    const m = try report.build(a, recs.items);
    const method = try textOf(a, try sectionOf((try render(a, .{ .linux = &m }, .{})).index_html, "method"));
    try expectSays(method, "Crane runs every test five times, the other browsers three times, on one idle machine: AMD");
    // One that failed did run.
    for (recs.items) |*r| if (r.engine.name == .firefox and r.round == 28 and r.run > 0) {
        r.status = .timeout;
    };
    const failed = try report.build(a, recs.items);
    try expectSays(try textOf(a, try sectionOf((try render(a, .{ .linux = &failed }, .{})).index_html, "method")), "Crane runs every test five times, the other browsers three times, on one idle machine: AMD");
}

test "what a bar shows: the middle run, and of an even number of runs the value half way between the middle two (GitHub #1503)" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // The three runs of each test took 8, 2 and 4 ms an operation.
    var recs: std.ArrayList(journal.Record) = .empty;
    for ([_]f64{ 8000, 2000, 4000 }, 0..) |ms, run| for (five[0..2]) |b| for ([_][]const u8{ "dom.a", "dom.b" }) |workload| {
        try recs.append(a, try rec(a, .{ .round = 28, .name = b[0], .version = b[1], .workload = workload, .run = @intCast(run), .ms = ms }));
    };
    const all = try report.build(a, recs.items);
    const page = (try render(a, .{ .linux = &all }, .{})).index_html;
    try expectSays(try textOf(a, try panelOf(try sectionOf(page, "round"), "t")), "dom.a µs 4,000 4,000 dom.b µs 4,000 4,000");
    try expectSays(try textOf(a, try sectionOf(page, "method")), "A bar shows the middle run.");
    // The first run of dom.a is left out: 2 and 4 are left.
    var kept: std.ArrayList(journal.Record) = .empty;
    for (recs.items) |r| if (r.run != 0 or !std.mem.eql(u8, r.workload, "dom.a")) try kept.append(a, r);
    const cut = try report.build(a, kept.items);
    const after = (try render(a, .{ .linux = &cut }, .{})).index_html;
    try expectSays(try textOf(a, try panelOf(try sectionOf(after, "round"), "t")), "dom.a µs 3,000 3,000 dom.b µs 4,000 4,000");
    try expectSays(try textOf(a, try sectionOf(after, "method")), "A bar shows the middle run, or the value half way between the middle two.");
}

test "what a round says of itself: the day, and under it the words" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const r = try Remark.parse(a, 28, "2026-12-25\n\nOther tests ran on the same machine,\n  so nothing of it is shown.\n");
    try testing.expectEqual(@as(u32, 28), r.round);
    try testing.expectEqualStrings("2026-12-25", try isoText(a, r.day));
    try testing.expectEqualStrings("Other tests ran on the same machine, so nothing of it is shown.", r.text);
    for ([_][]const u8{ "", "Other tests ran.\n", "2026-13-25\nOther tests ran.\n", "2026-12-25 Other tests ran.\n" }) |bytes| {
        errdefer std.debug.print("of: {s}\n", .{bytes});
        try testing.expectError(error.NoDay, Remark.parse(a, 28, bytes));
    }
    try testing.expectError(error.NoText, Remark.parse(a, 28, "2026-12-25\n \n"));
}

test "the history has what a round says of itself: of one that is shown, and of a day that has none (GitHub #1503)" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const m = try report.build(a, (try seriesOf(a, &december)).items);
    const remarks = [_]Remark{
        .{ .round = 26, .day = easternDay("2026-12-24T01:10:00Z").?, .text = "Other tests ran beside 20 of the 82 pages, so one of three runs of these is left out." },
        .{ .round = 27, .day = easternDay("2026-12-24T17:00:00Z").?, .text = "The machine had <no> power." },
    };
    const page = (try render(a, .{ .linux = &m, .remarks = &remarks }, .{})).index_html;
    const progress = try sectionOf(page, "progress");
    const said = try textOf(a, progress[std.mem.indexOf(u8, progress, "Every round in numbers").?..]);
    try expectSays(said, "December 23, round 26L: Other tests ran beside 20 of the 82 pages, so one of three runs of these is left out.");
    try expectSays(said, "December 24: round 27L is not shown. The machine had <no> power.");
    try testing.expect(has(page, "had &lt;no&gt; power"));
    // It is still the page of the last round that has figures, and a series without remarks says none.
    try testing.expect(has(page, "<title>Crane performance: round 26L</title>"));
    try testing.expect(!has((try render(a, .{ .linux = &m }, .{})).index_html, "is not shown"));
}

test "a row of every test says its plain words to a pointer, and its name alone where it has none" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var recs: std.ArrayList(journal.Record) = .empty;
    for ([_][]const u8{ "query.xpath-id", "dom.no-such-test" }) |name| for (five[0..2]) |b| try recs.append(a, try rec(a, .{ .round = 27, .name = b[0], .version = b[1], .workload = name }));
    const m = try report.build(a, recs.items);
    const page = (try render(a, .{ .linux = &m }, .{})).index_html;
    inline for (.{ "t", "m", "i" }) |key| {
        const panel = try panelOf(try sectionOf(page, "round"), key);
        try testing.expect(has(panel, "<th scope=\"row\" data-tip=\"query.xpath-id|Finding an id by XPath\"><code>query.xpath-id</code></th>"));
        try testing.expect(has(panel, "<th scope=\"row\"><code>dom.no-such-test</code></th>"));
    }
}

test "every test: a row of one call's numbers in one unit, and in words why a browser has none; a test that only Crane ran counts nowhere else" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var recs = try fiveBrowsers(a, 26, "2026-12-23T18:50:00Z");
    // The tools of Crane's own MCP server: no other browser has them.
    try recs.append(a, try rec(a, .{ .round = 26, .name = .crane, .version = "d7333c983ce", .workload = "a11y.snapshot-docs", .ms = 7, .ops = 2, .instr = 80_000_000, .steady = 90_000_000, .peak = 90_000_000 }));
    for (five[1..]) |b| try recs.append(a, try rec(a, .{ .round = 26, .name = b[0], .version = b[1], .workload = "a11y.snapshot-docs", .status = .unsupported, .samples = &.{}, .instr = null }));
    // One that every browser finished but Crane.
    for (five, 1..) |b, times| try recs.append(a, try rec(a, .{ .round = 26, .name = b[0], .version = b[1], .workload = "url.reflect", .status = if (b[0] == .crane) .crash else .ok, .ms = @floatFromInt(times), .ops = 1000 }));
    // One that is over in Crane before its page's clock moves.
    for (five, 0..) |b, times| try recs.append(a, try rec(a, .{ .round = 26, .name = b[0], .version = b[1], .workload = "dom.quick", .ms = @floatFromInt(times), .ops = 1000 }));
    const m = try report.build(a, recs.items);
    const page = (try render(a, .{ .linux = &m }, .{})).index_html;
    const every = try sectionOf(page, "round");
    const time = try textOf(a, try panelOf(every, "t"));
    // A thousand calls a repeat. The tests that all finished come first, then by what is missing.
    try expectSays(time, "Test Unit Crane Chrome Firefox Ladybird Lightpanda dom.a ms 2.0 4.0 6.0 8.0 10.0 dom.b ms 3.0 6.0 9.0 12.0 15.0 dom.quick ns too short 1,000 2,000 3,000 4,000 query.c ms 9.0 18.0 27.0 36.0 timed out url.reflect ns crashed 2,000 3,000 4,000 5,000 a11y.snapshot-docs µs 3,500 not run not run not run not run");
    try testing.expect(has(try panelOf(every, "t"), "<td class=\"v us\" style=\"--v:1.000\">3,500</td>"));
    try expectSays(try textOf(a, try panelOf(every, "i")), "dom.a 1,000,000 2,000,000 3,000,000 4,000,000 5,000,000");
    // In no sum and in no comparison.
    try expectSays(try textOf(a, try sectionOf(page, "headline")), "Wall time to run 2 tests once Crane 5.00 s");
    try expectSays(try textOf(a, try panelOf(try sectionOf(page, "behind"), "t")), "Where Crane is slower than Chrome or Firefox Slower than one of the other two in how many of 3 tests Crane 0 Chrome 3 Firefox 3");
    const left = try textOf(a, try sectionOf(page, "method"));
    try expectSays(left, "Tests that a browser did not finish Crane : url.reflect crashed Chrome : a11y.snapshot-docs not run");
    try expectSays(left, "Lightpanda : a11y.snapshot-docs not run, query.c timed out");
}

test "where Crane is behind Chrome or Firefox: how often each of the three is behind another, and Crane's eight widest gaps to the better of the two, the widest first, with all three in one unit (GitHub #1639)" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var recs: std.ArrayList(journal.Record) = .empty;
    // Ten tests behind by 11, 10, ... 2 times, one as fast as Chrome, one ahead of both. Firefox takes twice what Chrome
    // takes, but on dom.g10: there it alone is ahead of Crane, and Chrome is the slowest.
    const names = [_][]const u8{ "signals.any", "dom.g10", "dom.g9", "dom.g8", "dom.g7", "dom.g6", "dom.g5", "dom.g4", "dom.g3", "dom.g2", "dom.even", "dom.ahead" };
    for (names, 0..) |name, i| {
        const crane: f64 = switch (i) {
            10 => 0.2,
            11 => 0.1,
            else => 0.2 * @as(f64, @floatFromInt(11 - i)),
        };
        try recs.append(a, try rec(a, .{ .round = 26, .name = .crane, .version = "d7333c983ce", .workload = name, .ms = crane }));
        try recs.append(a, try rec(a, .{ .round = 26, .name = .chrome, .version = "160.0.8195.19", .workload = name, .ms = if (i == 1) 4 else 0.2 }));
        try recs.append(a, try rec(a, .{ .round = 26, .name = .firefox, .version = "162.0", .workload = name, .ms = if (i == 1) 0.2 else 0.4 }));
    }
    const m = try report.build(a, recs.items);
    const page = (try render(a, .{ .linux = &m }, .{})).index_html;
    const behind = try sectionOf(page, "behind");
    const time = try panelOf(behind, "t");
    try expectSays(try textOf(a, time), "Where Crane is slower than Chrome or Firefox Slower than one of the other two in how many of 12 tests Crane 10 Chrome 2 Firefox 11 Crane’s eight widest gaps to the better of the two, each for one call. AbortSignal.any() of two signals signals.any Crane 2,200 ns Chrome 200 ns Firefox 400 ns dom.g10 Crane 2,000 ns Chrome 4,000 ns Firefox 200 ns dom.g9 Crane 1,800 ns");
    try testing.expectEqual(@as(usize, 8), std.mem.count(u8, time, "<figure class=\"pair\">"));
    try testing.expect(has(time, "data-tip=\"Chrome|2 of 12 tests\""));
    try testing.expect(has(time, "dom.g4"));
    try testing.expect(!has(time, "dom.g3"));
    // As many instructions and as much memory in all three: nobody is behind, and there is no list.
    try expectSays(try textOf(a, try panelOf(behind, "i")), "Where Crane runs more instructions than Chrome or Firefox More instructions than one of the other two in how many of 12 tests Crane 0 Chrome 0 Firefox 0");
    try expectSays(try textOf(a, try panelOf(behind, "m")), "Where Crane uses more memory than Chrome or Firefox More memory than one of the other two in how many of 12 tests Crane 0 Chrome 0 Firefox 0");
    try expectSays(try textOf(a, try panelOf(behind, "c")), "Where Crane takes more CPU cycles than Chrome or Firefox Not measured in this round.");
    inline for (.{ "m", "i", "c" }) |key| try testing.expectEqual(@as(usize, 0), std.mem.count(u8, try panelOf(behind, key), "<figure class=\"pair\">"));
    // The filter of the table and the order that it gives go by the better of the two as well.
    const every = try sectionOf(page, "round");
    try expectSays(try textOf(a, every), "Only where Crane is behind Chrome or Firefox");
    const table = try panelOf(every, "t");
    for ([_][2][]const u8{ .{ "signals.any", "11.0000" }, .{ "dom.g10", "10.0000" }, .{ "dom.even", "1.0000" }, .{ "dom.ahead", "0.5000" } }) |row| {
        const at = std.mem.indexOf(u8, table, try std.fmt.allocPrint(a, "<code>{s}</code>", .{row[0]})) orelse return error.NoSuchRow;
        const line = table[std.mem.lastIndexOf(u8, table[0..at], "<tr") orelse return error.NoSuchRow .. at];
        if (!std.mem.startsWith(u8, line, try std.fmt.allocPrint(a, "<tr data-gap=\"{s}\">", .{row[1]}))) {
            std.debug.print("{s}: {s}\n", .{ row[0], line });
            return error.AnotherGap;
        }
    }
}

/// The first piece of the page that names Chrome and not Firefox, or null: a heading, a sentence, an item, a label, a row,
/// a list of bars (which names each browser once), what stands between two of these, or a text of an attribute. What one
/// browser did not finish and how each was started are lists of each browser's own, and left out.
fn chromeAlone(a: Allocator, page: []const u8) !?[]const u8 {
    const blocks = [_][]const u8{ "title", "header", "section", "details", "summary", "figure", "table", "tr", "ul", "ol", "li", "h1", "h2", "h3", "h4", "p", "label", "legend", "footer", "body" };
    const own = [_][]const u8{ "<details class=\"more\" id=\"left-out\">", "<details class=\"more\" id=\"engine-list\">" };
    const said = [_][]const u8{ "content", "aria-label", "placeholder", "title", "alt", "data-tip" };
    var start: usize = 0;
    var i: usize = 0;
    // Inside a list of bars or a table's row: one piece, tips and all.
    var whole_of: ?[]const u8 = null;
    while (std.mem.indexOfScalarPos(u8, page, i, '<')) |at| {
        const end = std.mem.indexOfScalarPos(u8, page, at, '>') orelse page.len - 1;
        const tag = page[at .. end + 1];
        i = end + 1;
        const closes = std.mem.startsWith(u8, tag, "</");
        const from: usize = if (closes) 2 else 1;
        const name = tag[from .. std.mem.indexOfAnyPos(u8, tag, from, " >/") orelse tag.len];
        for ([_][2][]const u8{ .{ "script", "</script>" }, .{ "style", "</style>" } }) |code| if (!closes and std.mem.eql(u8, name, code[0])) {
            i = std.mem.indexOfPos(u8, page, i, code[1]) orelse page.len;
        };
        if (whole_of) |outer| {
            if (!closes or !std.mem.eql(u8, name, outer)) continue;
            whole_of = null;
        }
        const is_block = for (blocks) |b| {
            if (std.mem.eql(u8, b, name)) break true;
        } else false;
        if (is_block) {
            if (chromeOnly(try textOf(a, page[start..at]))) return page[start..at];
            start = i;
            for (own) |o| if (std.mem.startsWith(u8, page[at..], o)) {
                i = std.mem.indexOfPos(u8, page, at, "</details>") orelse page.len;
                start = i;
            };
            if (!closes and (std.mem.eql(u8, name, "tr") or std.mem.startsWith(u8, tag, "<ol class=\"bars\""))) {
                whole_of = name;
                continue;
            }
        }
        for (said) |attribute| {
            const key = try std.fmt.allocPrint(a, " {s}=\"", .{attribute});
            const value = (std.mem.indexOf(u8, tag, key) orelse continue) + key.len;
            const text = tag[value .. std.mem.indexOfScalarPos(u8, tag, value, '"') orelse continue];
            if (chromeOnly(text)) return text;
        }
    }
    return null;
}

fn chromeOnly(text: []const u8) bool {
    return has(text, "Chrome") and !has(text, "Firefox");
}

test "no heading, sentence, label or text of the head names Chrome without Firefox: Crane is measured against both, never against one (GitHub #1639)" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // The page with all that it can say: two rounds of the five, the first on another kernel; a day of Crane alone; a day
    // of Crane and one changed page, with the build before beside it, another way of measuring and a counted profile; tests
    // in which Crane is behind; a day's own words; and a week of Safari.
    var recs = try fiveBrowsers(a, 25, "2026-12-22T10:00:00Z");
    for (recs.items) |*r| r.host.os = "Ubuntu 26.04.1 LTS (Linux 7.0.0-40-generic)";
    try recs.appendSlice(a, (try threeRounds(a)).items);
    try addEngine(a, &recs, 28, "2026-12-25T10:00:00Z", .{ .crane_control, "6d1c8ba7b60" }, 7, &three);
    for ([_][5]f64{ .{ 5, 1, 2, 3, 4 }, .{ 5, 7, 2, 3, 4 }, .{ 5, 1, 9, 3, 4 } }, [_][]const u8{ "dom.x", "query.y", "style.z" }) |ms, workload| for (five, ms) |b, x| {
        try recs.append(a, try rec(a, .{ .round = 28, .time = "2026-12-25T10:00:00Z", .name = b[0], .version = b[1], .workload = workload, .ms = x, .instr = @intFromFloat(x * 1e6), .cycles = @intFromFloat(x * 5e5), .steady = @intFromFloat(x * 1e7), .peak = @intFromFloat(x * 1e7) }));
    };
    for (five[1..]) |b| try recs.append(a, try rec(a, .{ .round = 28, .time = "2026-12-25T10:00:00Z", .name = b[0], .version = b[1], .workload = "a11y.snapshot-docs", .status = .unsupported, .samples = &.{}, .instr = null }));
    for (recs.items) |*r| if (r.engine.name == .crane_control) {
        r.engine.binary_sha256 = sha_b;
    } else if (r.round >= 27 and r.engine.name == .crane) {
        r.own_tasks = true;
        if (r.round == 28) r.engine.optimize = "root ReleaseSafe, Crane modules ReleaseSafe, C libraries ReleaseSafe, sanitize_c trap, libc malloc, counted profile";
    };
    const linux = try report.build(a, recs.items);
    var week: std.ArrayList(journal.Record) = .empty;
    for ([_]EngineName{ .crane, .chrome, .firefox, .safari }, 1..) |e, times| try addEngine(a, &week, 1, "2026-12-20T10:00:00Z", .{ e, "27.2" }, times, &three);
    for (week.items) |*r| r.host = mac_host;
    const safari = try report.build(a, week.items);
    const remarks = [_]Remark{ .{ .round = 28, .day = easternDay("2026-12-25T17:00:00Z").?, .text = "Other tests ran on the same machine." }, .{ .round = 24, .day = easternDay("2026-12-20T17:00:00Z").?, .text = "The machine was off." } };
    const page = (try render(a, .{ .linux = &linux, .safari = &safari, .remarks = &remarks, .speedometer = try speedometerOf(a) }, .{})).index_html;
    // Each of its sentences that is not always there is.
    const text = try textOf(a, page);
    for ([_][]const u8{ "Before round 26L the machine changed", "From round 27L on, each repeat", "From round 28L on, Crane is built with a counted profile", "round 28L: Other tests ran", "round 24L is not shown", "What changed since", "On a Mac, with Safari", "Another browser runs a test again", "Chrome runs with --no-sandbox", "Tests that a browser did not finish" }) |sentence| try expectSays(text, sentence);
    for (measures) |m| try testing.expect(std.mem.count(u8, try panelOfMeasure(try sectionOf(page, "behind"), m), "<figure class=\"pair\">") > 0);
    if (try chromeAlone(a, page)) |piece| {
        std.debug.print("Chrome without Firefox: {s}\n", .{piece[0..@min(piece.len, 400)]});
        return error.ChromeAlone;
    }
    // What the walk over the page finds, each of its kinds.
    for ([_][]const u8{
        "<section><h2>Where Crane is slower than Chrome</h2><p>Firefox is another sentence.</p></section>",
        "<p>Firefox</p><li>as Chrome&rsquo;s is</li>",
        "<label><input type=\"checkbox\"> Only where Crane is behind Chrome</label>",
        "<div>Crane beside Chrome<p>and Firefox</p></div>",
        "<meta name=\"description\" content=\"Crane 5 s, Chrome 10 s\"><meta content=\"Firefox\">",
        "<ol class=\"bars\"><li>Crane</li><li>Chrome</li></ol><p>Firefox</p>",
        "<table><tr><th>Crane</th><th>Chrome</th></tr><tr><td>Firefox</td></tr></table>",
    }) |one| if (try chromeAlone(a, one) == null) {
        std.debug.print("not found: {s}\n", .{one});
        return error.NotFound;
    };
    try testing.expect(try chromeAlone(a, "<h2>Chrome or Firefox</h2><ol class=\"bars\"><li data-tip=\"Chrome|1\">Chrome</li><li>Firefox</li></ol><script>\"Chrome\"</script><tr><td>Chrome</td><td>Firefox</td></tr>") == null);
}

fn panelOfMeasure(sec: []const u8, m: Measure) ![]const u8 {
    return switch (m) {
        inline else => |k| panelOf(sec, comptime k.key()),
    };
}

test "what changed since the build before: one call's instructions before and now, four each way, and a round's name only for the build that round timed" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const m = try changesRound(a, "1515aaaaaaa");
    const page = (try render(a, .{ .linux = &m }, .{})).index_html;
    const changed = try textOf(a, try sectionOf(page, "this-round"));
    try expectSays(changed, "What changed since round 15L Instructions of one call, both builds measured side by side. Biggest wins dom.win-a 15L 100,000 Now 10,000 dom.win-b 15L 100,000 Now 20,000 dom.win-c 15L 100,000 Now 30,000 dom.win-d 15L 100,000 Now 40,000 Biggest losses dom.reg 15L 100,000 Now 105,000");
    // A build between the two rounds ran beside it: its numbers are not round 15L's.
    const other = try changesRound(a, "0123456789a");
    const between = try textOf(a, try sectionOf((try render(a, .{ .linux = &other }, .{})).index_html, "this-round"));
    try expectSays(between, "What changed since the build before Instructions of one call. Build 0123456789a was measured side by side with this one. Biggest wins dom.win-a Before 100,000 Now 10,000");
    try testing.expect(!has(between, "15L"));
    // A copy of the same build beside it, or none: nothing changed that it could show.
    const copy = try report.build(a, try round14L(a));
    try testing.expect(!has((try render(a, .{ .linux = &copy }, .{})).index_html, "id=\"this-round\""));
}

/// A made-up line of Speedometer's figures: two tests that ran four times,
/// `ms` their script's part, a tenth of it the part with the drawing.
fn speedLine(a: Allocator, round: u32, name: EngineName, version: []const u8, host: journal.Host, score: f64, ms: [2]f64) !speedometer.Line {
    const tests = try a.alloc(speedometer.Test, 2);
    for (tests, ms, [_][]const u8{ "TodoMVC-Vue", "Editor-TipTap" }) |*t, x, test_name| t.* = .{
        .name = test_name,
        .sync_ms = try a.dupe(f64, &.{ x + 90, x, x, x - 1 }),
        .async_ms = try a.dupe(f64, &.{ x / 10, x / 10, x / 10, 1000 }),
    };
    return .{
        .format = speedometer.format_name,
        .round = round,
        .time = "2026-12-28T10:10:00Z",
        .host = host,
        .engine = engineOf(name, version, sha_a),
        .benchmark = .{ .version = "3.1", .commit = "1386415be8fef2f6b6bbdbe1828872471c5d802a" },
        .iterations = 4,
        .status = .ok,
        .score = .{ .value = score, .delta = 0.3 },
        .tests = tests,
    };
}

/// Three rounds of it on Linux, of which the first ran Chrome and Firefox too, and a day on a Mac with Safari.
fn speedometerOf(a: Allocator) !Speedometer {
    return .{
        .linux = try a.dupe(speedometer.Line, &.{
            try speedLine(a, 26, .crane, "6d1c8ba7b60", linux_host, 15.21, .{ 48, 320 }),
            try speedLine(a, 26, .chrome, "160.0.8195.19", linux_host, 24.62, .{ 24, 98 }),
            try speedLine(a, 26, .firefox, "162.0", linux_host, 19.13, .{ 41, 119 }),
            try speedLine(a, 27, .crane, "7e2d9cb8c71", linux_host, 16.04, .{ 47, 300 }),
            try speedLine(a, 28, .crane, "8f3e0dc9d82", linux_host, 17.68, .{ 46, 210 }),
        }),
        .macos = try a.dupe(speedometer.Line, &.{
            try speedLine(a, 20261228, .crane, "8f3e0dc9d82", mac_host, 22.4, .{ 30, 150 }),
            try speedLine(a, 20261228, .chrome, "160.0.8195.19", mac_host, 41.3, .{ 12, 50 }),
            try speedLine(a, 20261228, .firefox, "162.0", mac_host, 33.7, .{ 20, 60 }),
            safari: {
                var line = try speedLine(a, 20261228, .safari, "27.3", mac_host, 45.9, .{ 11, 45 });
                line.web_view = true;
                break :safari line;
            },
        }),
    };
}

test "Speedometer 3.1: each browser's score beside the round before's Crane, the script's part and the part with the drawing apart, and a row for each test (GitHub #1173)" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const m = try report.build(a, (try fiveBrowsers(a, 28, "2026-12-28T10:00:00Z")).items);
    const page = (try render(a, .{ .linux = &m, .speedometer = .{ .linux = (try speedometerOf(a)).linux } }, .{})).index_html;
    const sec = try sectionOf(page, "speedometer");
    const text = try textOf(a, sec);
    try expectSays(text, "Speedometer 3.1");
    // Longer is better here alone, and Crane paints for who asks: both are said.
    try expectSays(text, "Score a longer bar is better Crane 17.7 Crane 27L 16.0 Chrome 24.6 Firefox 19.1");
    try expectSays(text, "Crane paints only when asked for a picture, and nobody asks here; the others paint each frame. So compare the script’s part.");
    // The middle of four iterations is half way between the middle two: 46 and 210 ms, 24 and 98, 41 and 119.
    try expectSays(text, "Script 2 tests once Crane 256 ms Chrome 122 ms Firefox 160 ms");
    try expectSays(text, "Until the page is drawn 2 tests once Crane 25.6 ms Chrome 12.2 ms Firefox 16.0 ms");
    try expectSays(text, "TodoMVC-Vue 46.0 24.0 41.0 4.60 2.40 4.10");
    try expectSays(text, "Editor-TipTap 210 98.0 119 21.0 9.80 11.9");
    // What ran, how often, and of which round the browsers' figures are.
    try expectSays(text, "Crane 8f3e0dc9d82 , Chrome 160.0.8195.19 and Firefox 162.0 ran each test 4 times; a number is the middle one.");
    try expectSays(text, "The figures of Chrome and Firefox are of round 26L.");
    try expectSays(text, "1386415be8fe");
    // Nothing of a Mac that has no figures, and no section without any.
    try testing.expect(!has(text, "Safari 27"));
    try testing.expect(!has((try render(a, .{ .linux = &m }, .{})).index_html, "Speedometer"));
}

test "Speedometer 3.1 on a Mac: the same browsers and Safari, on the day that the Mac ran them (GitHub #1173)" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const m = try report.build(a, (try fiveBrowsers(a, 28, "2026-12-28T10:00:00Z")).items);
    const speed = try speedometerOf(a);
    const text = try textOf(a, try sectionOf((try render(a, .{ .linux = &m, .speedometer = speed }, .{})).index_html, "speedometer"));
    try expectSays(text, "On a Mac, with Safari");
    try expectSays(text, "Apple M4 Pro, December 28, 2026: Crane 8f3e0dc9d82 , Chrome 160.0.8195.19, Firefox 162.0 and Safari 27.3 ran each test 4 times");
    try expectSays(text, "Score a longer bar is better Crane 22.4 Chrome 41.3 Firefox 33.7 Safari 45.9");
    try expectSays(text, "Script 2 tests once Crane 180 ms Chrome 62.0 ms Firefox 80.0 ms Safari 56.0 ms");
    try expectSays(text, "TodoMVC-Vue 30.0 12.0 20.0 11.0 3.00 1.20 2.00 1.10");
    // The Crane of the time before has its day at its bar, short enough for one line there.
    const twice = try std.mem.concat(a, speedometer.Line, &.{ &.{try speedLine(a, 20261227, .crane, "7e2d9cb8c71", mac_host, 20.1, .{ 33, 160 })}, speed.macos });
    for (twice[0..1]) |*l| l.time = "2026-12-27T20:00:00Z";
    try expectSays(try textOf(a, try sectionOf((try render(a, .{ .linux = &m, .speedometer = .{ .macos = twice } }, .{})).index_html, "speedometer")), "Crane 22.4 Crane Dec 27 20.1 Chrome 41.3");
    // Safari's own window cannot be timed on a Mac whose screen is locked: its engine ran in a view, and the page says so. Of a file that does not, it says nothing.
    const view = "Safari’s figures are those of its engine in a web view of the system.";
    try expectSays(text, view);
    const lines = try a.dupe(speedometer.Line, speed.macos);
    for (lines) |*l| l.web_view = false;
    try testing.expect(!has(try textOf(a, try sectionOf((try render(a, .{ .linux = &m, .speedometer = .{ .macos = lines } }, .{})).index_html, "speedometer")), "web view"));
}

fn suiteLine(a: Allocator, kind: suites.Suite, round: u32, name: EngineName, version: []const u8, host: journal.Host, score: f64) !suites.Line {
    return .{
        .format = suites.format_name,
        .suite = kind,
        .round = round,
        .time = "2026-12-28T10:10:00Z",
        .host = host,
        .engine = engineOf(name, version, sha_a),
        .web_view = name == .safari,
        .benchmark = .{ .version = "3.0", .commit = "06785cf861ac44855f168cbbe829278c2802e6de" },
        .status = .ok,
        .score = if (kind == .jetstream) score else null,
        .tests = try a.dupe(suites.Test, if (kind == .jetstream) &.{ .{ .name = "richards", .score = score * 4 }, .{ .name = "sync-fs", .score = if (name == .firefox) null else score } } else &.{ .{ .name = "Images", .score = score * 3 }, .{ .name = "Paths", .score = if (name == .firefox) null else score } }),
    };
}

/// Two rounds of it on Linux and a day on a Mac with Safari.
fn suiteOf(a: Allocator, kind: suites.Suite) !Suite {
    return .{
        .linux = try a.dupe(suites.Line, &.{
            try suiteLine(a, kind, 27, .crane, "7e2d9cb8c71", linux_host, 401.2),
            try suiteLine(a, kind, 27, .chrome, "160.0.8195.19", linux_host, 420.55),
            try suiteLine(a, kind, 28, .crane, "8f3e0dc9d82", linux_host, 431),
        }),
        .macos = try a.dupe(suites.Line, &.{
            try suiteLine(a, kind, 20261228, .crane, "8f3e0dc9d82", mac_host, 500.687),
            try suiteLine(a, kind, 20261228, .firefox, "162.0", mac_host, 317.069),
            try suiteLine(a, kind, 20261228, .safari, "27.3", mac_host, 521.1),
        }),
    };
}

test "JetStream 3 and MotionMark: a score for each browser, longer is better, with a row for each program of the one and a figure for each test of the other" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const m = try report.build(a, (try fiveBrowsers(a, 28, "2026-12-28T10:00:00Z")).items);
    const page = (try render(a, .{ .linux = &m, .jetstream = try suiteOf(a, .jetstream), .motionmark = try suiteOf(a, .motionmark) }, .{})).index_html;
    const jet = try textOf(a, try sectionOf(page, "jetstream"));
    // Two browsers with one engine are no comparison of engines, and the page says which engine it is.
    try expectSays(jet, "Crane and Chrome run the same JavaScript engine, V8 (Crane’s is 15.7.112.43), so between these two it shows how the engine is built and set up.");
    try expectSays(jet, "Score a longer bar is better Crane 431.0 Crane 27L 401.2 Chrome 420.6");
    try expectSays(jet, "Score a longer bar is better Crane 500.7 Firefox 317.1 Safari 521.1");
    try expectSays(jet, "Program, score Crane Firefox Safari richards 2,003 1,268 2,084 sync-fs 501 not finished 521");
    try expectSays(jet, "Apple M4 Pro, December 28, 2026: Crane 8f3e0dc9d82 , Firefox 162.0 and Safari 27.3. A number is the average of its runs. The benchmark is 06785cf861ac");
    try expectSays(jet, "Safari’s figures are those of its engine in a web view of the system.");
    const images = try textOf(a, try sectionOf(page, "motionmark"));
    try expectSays(images, "Of its eight tests only Images is run, in every browser: it works on the pixels of a canvas. Crane paints anything else only when asked for the picture, and nobody asks here: its figure in the other seven would be of work left out. Crane draws with the processor.");
    try expectSays(images, "Images a longer bar is better Crane 1,293 Crane 27L 1,204 Chrome 1,262 Paths a longer bar is better Crane 431.0 Crane 27L 401.2 Chrome 420.6");
    try expectSays(images, "Paths a longer bar is better Crane 500.7 Safari 521.1");
    try testing.expect(!has(images, "richards") and !has(images, "Program"));
    // No section without figures.
    const without = (try render(a, .{ .linux = &m }, .{})).index_html;
    try testing.expect(!has(without, "JetStream") and !has(without, "MotionMark"));
}

test "Speedometer 3.1: a test that a browser did not finish, or that made another page, is in no sum and says so in its row (GitHub #1173)" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const m = try report.build(a, (try fiveBrowsers(a, 28, "2026-12-28T10:00:00Z")).items);
    const speed = try speedometerOf(a);
    const lines = try a.dupe(speedometer.Line, speed.linux);
    const crane_tests = try a.dupe(speedometer.Test, lines[4].tests);
    crane_tests[0].message = "other elements than in Chrome and Firefox: [1], not [2]";
    lines[4].tests = crane_tests;
    lines[2].tests = lines[2].tests[0..1];
    const text = try textOf(a, try sectionOf((try render(a, .{ .linux = &m, .speedometer = .{ .linux = lines } }, .{})).index_html, "speedometer"));
    try expectSays(text, "TodoMVC-Vue another page 24.0 41.0 another page 2.40 4.10");
    try expectSays(text, "Editor-TipTap 210 98.0 not finished 21.0 9.80 not finished");
    // No test that all of them finished: no sums.
    try testing.expect(!has(text, "tests once"));
}

test "the week on a Mac, where Safari runs: the browsers that ran there in totals over the tests that all of them finished, and beside each total how often each is behind another (GitHub #1639)" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const linux = try report.build(a, (try fiveBrowsers(a, 26, "2026-12-23T18:50:00Z")).items);
    // Two weeks of Crane and Safari, which costs three Cranes and does not finish the last test.
    var recs: std.ArrayList(journal.Record) = .empty;
    for ([_]struct { u32, []const u8, u64 }{ .{ 1, "2026-12-13T10:00:00Z", 1 }, .{ 2, "2026-12-20T10:00:00Z", 2 } }) |week| {
        try addEngine(a, &recs, week[0], week[1], .{ .crane, "83955295f67" }, week[2], &three);
        try addEngine(a, &recs, week[0], week[1], .{ .safari, "27.2" }, 3 * week[2], three[0..2]);
    }
    for (recs.items) |*r| r.host = mac_host;
    const pair = try report.build(a, recs.items);
    const text = try textOf(a, try sectionOf((try render(a, .{ .linux = &linux, .safari = &pair }, .{})).index_html, "safari"));
    try expectSays(text, "On a Mac, with Safari Safari runs only on macOS, so a Mac runs the tests once a week: December 20, 2026, Crane 83955295f67 and Safari 27.2 on an Apple M4 Pro. Crane has changed since December 20. Wall time 2 tests Crane 10.00 s Safari 30.00 s Slower than the other in how many of 2 tests Crane 0 Safari 2 Memory used middle of 2 pages Crane 40.0 MB Safari 120 MB More memory than the other in how many of 2 tests Crane 0 Safari 2 Instructions 2 tests Crane 6.00 billion Safari 18.0 billion More instructions than the other in how many of 2 tests Crane 0 Safari 2 CPU cycles 2 tests Crane 2.40 billion Safari 7.20 billion More CPU cycles than the other in how many of 2 tests Crane 0 Safari 2");
    // Chrome and Firefox on the same Mac on the same day: all four alike. Safari is ahead of Crane on dom.a. The count has
    // the test that Safari did not finish, in which the others are behind Crane or not; the totals do not.
    try addEngine(a, &recs, 2, "2026-12-20T10:00:00Z", .{ .chrome, "160.0.8195.19" }, 4, &three);
    try addEngine(a, &recs, 2, "2026-12-20T10:00:00Z", .{ .firefox, "162.0" }, 8, &three);
    for (recs.items) |*r| {
        r.host = mac_host;
        if (r.round == 2 and r.engine.name == .safari and std.mem.eql(u8, r.workload, "dom.a")) r.wall_ms = &.{ 1000, 1000 };
    }
    const four = try report.build(a, recs.items);
    const page = (try render(a, .{ .linux = &linux, .safari = &four }, .{})).index_html;
    const all = try textOf(a, try sectionOf(page, "safari"));
    try expectSays(all, "December 20, 2026, Crane 83955295f67 , Chrome 160.0.8195.19, Firefox 162.0 and Safari 27.2 on an Apple M4 Pro.");
    try expectSays(all, "Wall time 2 tests Crane 10.00 s Chrome 20.00 s Firefox 40.00 s Safari 19.00 s Slower than one of the other three in how many of 3 tests Crane 1 Chrome 3 Firefox 3 Safari 1 Memory used");
    try expectSays(try textOf(a, page[std.mem.indexOf(u8, page, "<header").?..std.mem.indexOf(u8, page, "<section id=\"headline\"").?]), "Safari beside Crane, Chrome and Firefox on a Mac, December 20, 2026");
    // The Crane that the round measured too: nothing has changed since.
    for (recs.items) |*r| if (r.engine.name == .crane) {
        r.engine.version = "d7333c983ce";
    };
    const same = try report.build(a, recs.items);
    try testing.expect(!has((try render(a, .{ .linux = &linux, .safari = &same }, .{})).index_html, "has changed since"));
}

test "a week in which macOS ran Safari's tests on the slow cores has none of its times and cycles, and says why (GitHub #1639)" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const linux = try report.build(a, (try fiveBrowsers(a, 26, "2026-12-23T18:50:00Z")).items);
    var recs: std.ArrayList(journal.Record) = .empty;
    for ([_]EngineName{ .crane, .chrome, .firefox, .safari }, 1..) |e, times| try addEngine(a, &recs, 1, "2026-12-20T10:00:00Z", .{ e, "27.2" }, times, &three);
    for (recs.items) |*r| r.host = mac_host;
    const left_out = "Safari\u{2019}s times and cycles are left out: macOS ran";
    // All of them on the fast cores: every measure is there, and nothing is left out.
    const fast = try textOf(a, try sectionOf((try render(a, .{ .linux = &linux, .safari = &try report.buildWith(a, recs.items, .{ .leave_out_slow = true }) }, .{})).index_html, "safari"));
    try testing.expect(!has(fast, left_out));
    try expectSays(fast, "Wall time 3 tests Crane");
    try expectSays(fast, "CPU cycles 3 tests Crane");
    // One of its three on the slow ones: a time on those says nothing of Safari, nor of who is ahead of it.
    for (recs.items) |*r| if (r.engine.name == .safari and std.mem.eql(u8, r.workload, "dom.b")) {
        r.cpu_ms = cpuMs(r.cycles.?, mac_slow_clock);
    };
    const slow = try textOf(a, try sectionOf((try render(a, .{ .linux = &linux, .safari = &try report.buildWith(a, recs.items, .{ .leave_out_slow = true }) }, .{})).index_html, "safari"));
    try expectSays(slow, left_out ++ " 1 of its 3 tests on the slow cores, because its window was not visible. They are being measured again. Memory used middle of 3 pages Crane");
    try expectSays(slow, "Instructions 3 tests Crane 10.0 billion");
    for ([_][]const u8{ "Wall time", "Slower than", "CPU cycles" }) |gone| try testing.expect(!has(slow, gone));
}

test "a run that a Mac made on the slow cores is in no time and no count of cycles, whose browser it may be, and the page says how many there were (GitHub #1799)" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const linux = try report.build(a, (try fiveBrowsers(a, 26, "2026-12-23T18:50:00Z")).items);
    // Two runs of each test: in the second one the Mac's clock was slow for Crane in dom.a, and once for Safari in dom.b.
    var recs: std.ArrayList(journal.Record) = .empty;
    for (0..2) |run| for ([_]EngineName{ .crane, .safari }, 1..) |e, times| {
        const from = recs.items.len;
        try addEngine(a, &recs, 1, "2026-12-20T10:00:00Z", .{ e, "27.2" }, times, &three);
        for (recs.items[from..]) |*r| {
            r.host = mac_host;
            r.run = @intCast(run);
            if (run == 0 or !std.mem.eql(u8, r.workload, if (e == .crane) "dom.a" else "dom.b")) continue;
            r.cpu_ms = cpuMs(3 * r.cycles.?, mac_slow_clock);
            r.cycles = 3 * r.cycles.?;
            r.wall_ms = &.{ 90_000, 90_000 };
        }
    };
    const of = try report.buildWith(a, recs.items, .{ .leave_out_slow = true });
    const text = try textOf(a, try sectionOf((try render(a, .{ .linux = &linux, .safari = &of }, .{})).index_html, "safari"));
    try expectSays(text, "Left out of the times and cycles are runs that the Mac made at under 3 GHz: 1 of Crane\u{2019}s 6 and 1 of Safari\u{2019}s 6.");
    try expectSays(text, "Wall time 3 tests Crane 14.00 s Safari 28.00 s Slower than the other in how many of 3 tests Crane 0 Safari 3");
    try expectSays(text, "CPU cycles 3 tests Crane 4.20 billion Safari 8.40 billion");
    try expectSays(text, "Instructions 3 tests Crane 10.0 billion Safari 20.0 billion");
    // Without one there is nothing to say.
    for (recs.items) |*r| r.cpu_ms = cpuMs(r.cycles.?, mac_clock);
    const whole_week = try report.buildWith(a, recs.items, .{ .leave_out_slow = true });
    try testing.expect(!has(try textOf(a, try sectionOf((try render(a, .{ .linux = &linux, .safari = &whole_week }, .{})).index_html, "safari")), "under 3 GHz"));
}

test "a week in which a web view stood in for Safari says so, what it lacks, and how it did against Safari itself (GitHub #1799)" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const linux = try report.build(a, (try fiveBrowsers(a, 26, "2026-12-23T18:50:00Z")).items);
    var recs: std.ArrayList(journal.Record) = .empty;
    for ([_]EngineName{ .crane, .chrome, .firefox, .safari }, 1..) |e, times| try addEngine(a, &recs, 1, "2026-12-26T16:00:00Z", .{ e, if (e == .safari) "27.3 (22626.1.17.11.6)" else "160.0" }, times, &three);
    for (recs.items) |*r| r.host = mac_host;
    const itself = try textOf(a, try sectionOf((try render(a, .{ .linux = &linux, .safari = &try report.build(a, recs.items) }, .{})).index_html, "safari"));
    try testing.expect(!has(itself, "web view"));
    for (recs.items) |*r| if (r.engine.name == .safari) {
        r.engine.stand_in = .{ .tests = 24, .time = 1.01, .instructions = 0.99, .cycles = 0.96 };
    };
    const text = try textOf(a, try sectionOf((try render(a, .{ .linux = &linux, .safari = &try report.build(a, recs.items) }, .{})).index_html, "safari"));
    try expectSays(text, "Safari\u{2019}s times, cycles and instructions are those of its engine in a web view of the system, with the slowing of hidden pages off; Chrome and Firefox run headless. Safari\u{2019}s memory is that of the whole browser.");
    try expectSays(text, "Over 24 tests the web view took 1.01 of Safari\u{2019}s own time, 0.99 of its instructions and 0.96 of its cycles, for Safari\u{2019}s own program is not in it.");
}

test "the week on a Mac: its own words, and the one test that makes up more than a quarter of a browser's total time (GitHub #1799)" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const linux = try report.build(a, (try fiveBrowsers(a, 26, "2026-12-23T18:50:00Z")).items);
    // Twenty tests of 100 ms, and one that takes Safari 1 s and Crane 100 ms too.
    var recs: std.ArrayList(journal.Record) = .empty;
    for ([_]EngineName{ .crane, .safari }) |e| for (0..21) |i| try recs.append(a, try rec(a, .{
        .round = 1,
        .time = "2026-12-20T10:00:00Z",
        .name = e,
        .version = if (e == .safari) "27.2" else "d7333c983ce",
        .workload = if (i == 20) "style.toggle" else try std.fmt.allocPrint(a, "dom.t{d}", .{i}),
        .ms = if (i == 20 and e == .safari) 1000 else 100,
        .host = mac_host,
    }));
    const week = try report.build(a, recs.items);
    const text = try textOf(a, try sectionOf((try render(a, .{ .linux = &linux, .safari = &week, .week_words = "The Crane here is that night's." }, .{})).index_html, "safari"));
    try expectSays(text, "Safari 27.2 on an Apple M4 Pro. The Crane here is that night's. One test, style.toggle , is 1.00 of Safari\u{2019}s 3.00 seconds. Wall time 21 tests");
    // A quarter of the time is not more than that.
    for (recs.items) |*r| if (r.engine.name == .safari and std.mem.eql(u8, r.workload, "style.toggle")) {
        r.wall_ms = &.{ 660, 660 };
    };
    const even = try textOf(a, try sectionOf((try render(a, .{ .linux = &linux, .safari = &try report.build(a, recs.items) }, .{})).index_html, "safari"));
    try testing.expect(!has(even, "One test,"));
    try testing.expect(!has(even, "that night"));
}

test "Safari, which runs only on macOS, is named at the page's top and in its head as not measured in the round, with a link to its section where there is one (GitHub #1639)" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const linux = try report.build(a, (try fiveBrowsers(a, 26, "2026-12-23T18:50:00Z")).items);
    var week: std.ArrayList(journal.Record) = .empty;
    for ([_]EngineName{ .crane, .safari }) |e| try week.append(a, try rec(a, .{ .round = 1, .time = "2026-12-20T10:00:00Z", .name = e, .host = mac_host }));
    const safari = try report.build(a, week.items);
    for ([_]?*const Model{ &safari, null }) |of| {
        const page = (try render(a, .{ .linux = &linux, .safari = of }, .{})).index_html;
        // Over the four charts, which do not have it.
        const top = page[std.mem.indexOf(u8, page, "<header").?..std.mem.indexOf(u8, page, "<section id=\"headline\"").?];
        const line = "Safari runs only on macOS, so it is not measured in this round.";
        try expectSays(try textOf(a, top), if (of != null) line ++ " Safari beside Crane on a Mac, December 20, 2026" else line);
        try testing.expectEqual(of != null, has(top, "<a href=\"#safari\">"));
        try testing.expectEqual(of != null, has(page, "<section id=\"safari\">"));
        inline for (.{ "name=\"description\"", "property=\"og:description\"", "name=\"twitter:description\"" }) |tag| try expectSays(try metaOf(a, page, tag), "Round 26L, on Linux, where Safari does not run; lower is better.");
    }
}

test "the way of measuring changed between two days of the chart: the page says that this day's step is not all Crane's" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var recs = try seriesOf(a, &december);
    const after = try seriesOf(a, &.{.{ 27, "2026-12-24T10:00:00Z", 1500 }});
    for (after.items) |*r| r.own_tasks = true;
    try recs.appendSlice(a, after.items);
    const m = try report.build(a, recs.items);
    const progress = try sectionOf((try render(a, .{ .linux = &m }, .{})).index_html, "progress");
    inline for (.{ "t", "m", "i", "c" }) |key| try expectSays(try textOf(a, try panelOf(progress, key)), "On December 24 the way of measuring changed, so that day’s step is not all Crane’s.");
    try expectSays(try textOf(a, progress), "From round 27L on, each repeat of a test is counted with its own clean-up");
    // A series that has it throughout, or not at all, has no such step.
    const before = try report.build(a, (try seriesOf(a, &december)).items);
    try testing.expect(!has((try render(a, .{ .linux = &before }, .{})).index_html, "way of measuring"));
}

/// The days' section of a series, as a reader reads it.
fn daysOf(a: Allocator, recs: []const journal.Record) ![]const u8 {
    const m = try report.build(a, recs);
    return textOf(a, try sectionOf((try render(a, .{ .linux = &m }, .{})).index_html, "progress"));
}

test "the machine changed between two days of the chart: the page says on which, and behind the rounds what changed; a restart is no change (GitHub #1188)" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // A new kernel with round 22L, on the 18th; restarts with 20L and 25L, each of which moves the memory by a few MB; and
    // from 23L on the rows say how the CPU is set, which is no change of it.
    const tuning = "microcode=0xb700037 smt=1 governor=powersave boost=1";
    var recs = try seriesOf(a, &december);
    for (recs.items) |*r| {
        if (r.round >= 20 and r.round < 25) r.host.memory_bytes -= 5_963_776;
        if (r.round >= 22) r.host.os = "Ubuntu 26.04.1 LTS (Linux 7.0.0-48-generic)";
        if (r.round >= 23) r.host.tuning = tuning;
    }
    const m = try report.build(a, recs.items);
    const progress = try sectionOf((try render(a, .{ .linux = &m }, .{})).index_html, "progress");
    inline for (.{ "t", "m", "i", "c" }) |key| try expectSays(try textOf(a, try panelOf(progress, key)), "On December 18 the machine changed, so that day’s step is not all Crane’s.");
    const text = try textOf(a, progress);
    try expectSays(text, "Before round 22L the machine changed from Ubuntu 26.04.1 LTS (Linux 7.0.0-44-generic) to Ubuntu 26.04.1 LTS (Linux 7.0.0-48-generic).");
    try testing.expectEqual(@as(usize, 1), std.mem.count(u8, text, "Before round"));
    // And a new way of measuring on the 24th. Then without the new kernel, and with another governor on that same day.
    const after = try seriesOf(a, &.{.{ 27, "2026-12-24T10:00:00Z", 1500 }});
    for (after.items) |*r| {
        r.host = recs.items[recs.items.len - 1].host;
        r.own_tasks = true;
    }
    try recs.appendSlice(a, after.items);
    try expectSays(try daysOf(a, recs.items), "On December 18 the machine changed and on December 24 the way of measuring, so those days’ steps are not all Crane’s.");
    for (recs.items) |*r| {
        if (r.round >= 21) r.host.os = linux_host.os;
        if (r.round == 27) r.host.tuning = "microcode=0xb700037 smt=1 governor=performance boost=1";
    }
    const both = try daysOf(a, recs.items);
    try expectSays(both, "On December 24 the machine and the way of measuring changed, so that day’s step is not all Crane’s.");
    try expectSays(both, "Before round 27L the machine changed from governor=powersave to governor=performance.");
    // Another machine of the same kind on the 21st: two days with a change, and never its name.
    for (recs.items) |*r| if (r.round >= 25) {
        r.host.name = "srvr";
        r.own_tasks = null;
    };
    const two = try daysOf(a, recs.items);
    try expectSays(two, "On December 21 and December 24 the machine changed, so those days’ steps are not all Crane’s.");
    try expectSays(two, "Before round 25L the machine changed to another of the same kind.");
    try testing.expect(!has(two, "srv"));
    // A change before the chart's first day is behind the rounds alone, and a series on one machine says nothing of it.
    const early = try seriesOf(a, &december);
    for (early.items) |*r| if (r.round >= 15) {
        r.host.cpu = "AMD EPYC 9355P";
        r.host.cores = 64;
    };
    const old = try daysOf(a, early.items);
    try testing.expect(!has(old, "the machine changed, so"));
    try expectSays(old, "Before round 15L the machine changed from AMD RYZEN AI MAX+ 395 w/ Radeon 8060S, 32 cores to AMD EPYC 9355P, 64 cores.");
    try testing.expect(!has(try daysOf(a, (try seriesOf(a, &december)).items), "the machine changed"));
}

test "a browser's figure of another machine does not stand beside Crane's; one from before a restart does (GitHub #1188)" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // Round 26L runs all five. Round 27L runs Crane alone, on the machine after a restart, or with a new kernel.
    for ([_]struct { journal.Host, []const u8 }{
        .{ blk: {
            var h = linux_host;
            h.memory_bytes -= 5_963_776;
            break :blk h;
        }, "Test Unit Crane Chrome 26L Firefox 26L Ladybird 26L Lightpanda 26L dom.a ms 2.0 4.0 6.0 8.0 10.0" },
        .{ blk: {
            var h = linux_host;
            h.os = "Ubuntu 26.04.1 LTS (Linux 7.0.0-48-generic)";
            break :blk h;
        }, "Test Unit Crane dom.a" },
    }) |c| {
        var recs = try fiveBrowsers(a, 26, "2026-12-23T18:50:00Z");
        const before = recs.items.len;
        try addEngine(a, &recs, 27, "2026-12-24T10:00:00Z", .{ .crane, "74c6c1780a0" }, 1, &three);
        for (recs.items[before..]) |*r| r.host = c[0];
        const m = try report.build(a, recs.items);
        try expectSays(try textOf(a, try panelOf(try sectionOf((try render(a, .{ .linux = &m }, .{})).index_html, "round"), "t")), c[1]);
    }
}

test "the release got a counted profile between two days of the chart: the page says that this day's step is the build's" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var recs = try seriesOf(a, &december);
    const after = try seriesOf(a, &.{.{ 27, "2026-12-24T10:00:00Z", 1500 }});
    for (after.items) |*r| if (r.engine.name == .crane) {
        r.engine.optimize = "root ReleaseSafe, Crane modules ReleaseSafe, C libraries ReleaseSafe, sanitize_c trap, libc malloc, counted profile";
    };
    try recs.appendSlice(a, after.items);
    const m = try report.build(a, recs.items);
    const progress = try sectionOf((try render(a, .{ .linux = &m }, .{})).index_html, "progress");
    inline for (.{ "t", "m", "i", "c" }) |key| try expectSays(try textOf(a, try panelOf(progress, key)), "Since December 24 Crane is built with a count of how often each part of its code runs, so that day’s step is the build’s, not one change’s.");
    try expectSays(try textOf(a, progress), "From round 27L on, Crane is built with a counted profile");
    // A series that has one throughout, or not at all, has no such step.
    const before = try report.build(a, (try seriesOf(a, &december)).items);
    try testing.expect(!has((try render(a, .{ .linux = &before }, .{})).index_html, "each part of its code"));
}

test "how much of its counted profile each round's Crane could use: of an aged one the history says it, and of today's the method (GitHub #1703)" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var recs = try seriesOf(a, &december);
    try recs.appendSlice(a, (try seriesOf(a, &.{ .{ 27, "2026-12-24T10:00:00Z", 1500 }, .{ 28, "2026-12-25T10:00:00Z", 1400 }, .{ 29, "2026-12-26T10:00:00Z", 1450 }, .{ 30, "2026-12-27T10:00:00Z", 1390 } })).items);
    for (recs.items) |*r| if (r.engine.name == .crane) {
        if (r.round >= 28) r.engine.optimize = "root ReleaseSafe, Crane modules ReleaseSafe, C libraries ReleaseSafe, sanitize_c trap, libc malloc, counted profile";
        // Round 28L's journal is from before the rows said it.
        r.engine.counted = switch (r.round) {
            29 => 96.7,
            30 => 99.6,
            else => null,
        };
    };
    const m = try report.build(a, recs.items);
    const page = (try render(a, .{ .linux = &m }, .{})).index_html;
    const progress = try textOf(a, try sectionOf(page, "progress"));
    // Never more than there is: 96.7 is 96.
    try expectSays(progress, "Round 29L: 96 of each 100 counts that its Crane was built with fitted its code. The compiler could not use the others.");
    for ([_][]const u8{ "Round 28L: ", "Round 30L: ", "%" }) |not| try testing.expect(!has(progress, not));
    try expectSays(try textOf(a, try sectionOf(page, "method")), "Crane is built with a count of how often each part of its code runs: 99 of each 100 counts fitted this round’s.");
    // A series that says nothing of it.
    const before = try report.build(a, (try seriesOf(a, &december)).items);
    try testing.expect(!has((try render(a, .{ .linux = &before }, .{})).index_html, "of each 100 counts"));
}

test "the sections in their order, and how it is measured: the runs in words, the machine by its processor and never by its name or a path on it" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const linux = try changesRound(a, "1515aaaaaaa");
    var week: std.ArrayList(journal.Record) = .empty;
    for ([_]EngineName{ .crane, .safari }) |e| try week.append(a, try rec(a, .{ .round = 1, .name = e, .host = mac_host }));
    const safari = try report.build(a, week.items);
    const page = (try render(a, .{ .linux = &linux, .safari = &safari, .speedometer = try speedometerOf(a), .jetstream = try suiteOf(a, .jetstream), .motionmark = try suiteOf(a, .motionmark) }, .{})).index_html;
    var last: usize = 0;
    inline for (.{ "headline", "speedometer", "jetstream", "motionmark", "kinds", "progress", "behind", "round", "this-round", "safari", "method" }) |id| {
        const at = std.mem.indexOf(u8, page, "<section id=\"" ++ id ++ "\"") orelse return error.NoSuchSection;
        try testing.expect(at > last);
        last = at;
    }
    const method = try textOf(a, try sectionOf(page, "method"));
    try expectSays(method, "Each browser runs every test three times on one idle machine: AMD RYZEN AI MAX+ 395 w/ Radeon 8060S, 32 cores, Ubuntu 26.04.1 LTS (Linux 7.0.0-44-generic). A bar shows the middle run.");
    try expectSays(method, "add up the tests that both browsers finished.");
    try expectSays(method, "Chrome runs with --no-sandbox , because the machine lets no other program make the namespaces that its sandbox needs. Firefox needs no such flag.");
    // Behind the last summary, what each engine is and how it was started.
    try expectSays(method, "Chrome 160.0.8195.19 stable --headless=new --no-sandbox");
    for ([_][]const u8{ "srvq", "/b/x", "/home/" }) |private| try testing.expect(!has(page, private));
}

test "the page's own sentences are few and short: one line over each chart, no text that stands for a number" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const m = try report.build(a, (try fiveBrowsers(a, 26, "2026-12-23T18:50:00Z")).items);
    const page = (try render(a, .{ .linux = &m, .speedometer = try speedometerOf(a), .jetstream = try suiteOf(a, .jetstream), .motionmark = try suiteOf(a, .motionmark) }, .{})).index_html;
    var captions: usize = 0;
    var at: usize = 0;
    while (std.mem.indexOfPos(u8, page, at, "<p class=\"cap\">")) |i| {
        at = std.mem.indexOfPos(u8, page, i, "</p>") orelse page.len;
        const words_said = std.mem.count(u8, try textOf(a, page[i..at]), " ") + 1;
        if (words_said > 35) {
            std.debug.print("{d} words: {s}\n", .{ words_said, page[i..at] });
            return error.TooLong;
        }
        captions += 1;
    }
    // One in each panel of three sections, one under the rounds, one under the method and one on Safari over the charts.
    // Where Crane is behind, a chart says how often, and there is a line where there is a list: here it is nowhere behind.
    // Speedometer has four: what it is, what ran, what ran on the Mac, and in what Safari's engine ran there. So have JetStream and MotionMark,
    // and one more each: that two of the browsers have one engine, and what Crane would leave out in MotionMark's other tests.
    try testing.expectEqual(@as(usize, 3 * 4 + 3 + 3 * 4 + 2), captions);
    try testing.expect(!has(page, "<details open"));
}

test "the picture is the first two charts: five bars each, as long as their numbers, Crane's in blue" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const m = try report.build(a, (try fiveBrowsers(a, 26, "2026-12-23T18:50:00Z")).items);
    const png = @import("site_card").png;
    var img = try png.decode(a, (try render(a, .{ .linux = &m }, .{})).card_png);
    defer img.deinit(a);
    try testing.expectEqual(@as(u32, 1200), img.width);
    try testing.expectEqual(@as(u32, 630), img.height);
    const blue = [3]u8{ 0x2a, 0x78, 0xd6 };
    const grey = [3]u8{ 0x92, 0x9a, 0xa3 };
    // Both charts begin 134 px in; the longest bar is 232 px, and Crane's is a fifth of it.
    for ([_]u32{ 80 + 134, 630 + 134 }) |x| for (0..5) |i| {
        const y: u32 = @intCast(252 + 54 * i + 20);
        const long: u32 = @intCast(232 * (i + 1) / 5);
        const color = if (i == 0) blue else grey;
        try testing.expectEqualSlices(u8, &color, img.at(x + 3, y));
        try testing.expectEqualSlices(u8, &color, img.at(x + long - 3, y));
        try testing.expectEqualSlices(u8, &.{ 0xff, 0xff, 0xff }, img.at(x + long + 4, y));
    };
}

/// A round 15L and 16L page: 16L's Crane beside the build `control`, over rows built to test the
/// lists - six wins, a loss, and one row each that a filter drops.
fn changesRound(a: Allocator, control: []const u8) !Model {
    var recs: std.ArrayList(journal.Record) = .empty;
    const Case = struct { []const u8, u64, u64 };
    // Crane's and the control's instructions per run (two samples of 1000 ops each).
    const cases = [_]Case{
        .{ "dom.win-a", 20_000_000, 200_000_000 },
        .{ "dom.win-b", 40_000_000, 200_000_000 },
        .{ "dom.win-c", 60_000_000, 200_000_000 },
        .{ "dom.win-d", 80_000_000, 200_000_000 },
        .{ "dom.win-e", 100_000_000, 200_000_000 },
        .{ "dom.win-f", 120_000_000, 200_000_000 },
        .{ "dom.reg", 210_000_000, 200_000_000 },
        // Under 1%.
        .{ "dom.still", 201_000_000, 200_000_000 },
        // Under the floor: the harness's own share would be too big.
        .{ "dom.tiny", 1_000_000, 10_000_000 },
    };
    for ([_]u32{ 15, 16 }) |round| {
        const time = if (round == 15) "2026-12-11T09:00:00Z" else "2026-12-12T09:00:00Z";
        const crane_v: []const u8 = if (round == 15) "1515aaaaaaa" else "1616aaaaaaa";
        for (cases) |cs| for (0..3) |i| {
            const run: u32 = @intCast(i);
            try recs.append(a, try rec(a, .{ .round = round, .name = .crane, .version = crane_v, .workload = cs[0], .run = run, .instr = if (round == 15) cs[2] else cs[1], .time = time }));
            try recs.append(a, try rec(a, .{ .round = round, .name = .chrome, .version = "160.0.8195.19", .workload = cs[0], .run = run, .instr = 5_000_000, .time = time }));
            if (round == 16) try recs.append(a, try rec(a, .{ .round = 16, .name = .crane_control, .version = control, .sha = sha_b, .workload = cs[0], .run = run, .instr = cs[2], .time = time }));
        };
        // A row whose control spread 30% over its runs: noisy, dropped.
        for (0..3) |i| {
            const run: u32 = @intCast(i);
            try recs.append(a, try rec(a, .{ .round = round, .name = .crane, .version = crane_v, .workload = "dom.noisy", .run = run, .instr = 200_000_000, .time = time }));
            if (round == 16) try recs.append(a, try rec(a, .{ .round = 16, .name = .crane_control, .version = control, .sha = sha_b, .workload = "dom.noisy", .run = run, .instr = 300_000_000 + 90_000_000 * @as(u64, run), .time = time }));
        }
    }
    return report.build(a, recs.items);
}
