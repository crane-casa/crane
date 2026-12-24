//! /performance/ on Linux: the published series from round 14L on
//! (docs/performance.md, "The Linux series"; the user's approval of
//! 2026-12-10 8:26 PM ET of lane icount1's proposal). Every engine is timed
//! on one Linux server, instructions first (the user-space instructions the
//! engine's whole process set retired between a workload's marks, which
//! carry between hosts and under load where time does not - lesson
//! testing-instruction-counts-carry-between-hosts-time-does-not.md), wall
//! time and memory beside them.
//!
//! The page leads with the answer and keeps everything else behind a
//! summary (the user, 2026-12-19, GitHub #646: "Focus on the important
//! things people will give a fuck about"): words removed, never a number.
//!
//!   1. Crane against each browser: the geometric means, one table;
//!   2. progress since round 0: rounds 0-14 of the archived macOS series
//!      (wall time) chained at round 14L into the Linux series
//!      (instructions), two full-width charts, each era a band; the round
//!      notes and the gap to each browser behind summaries;
//!   3. what changed this round: Crane against the console beside it, and
//!      the biggest wins and regressions (`biggestChanges`); every
//!      workload's tables behind a summary;
//!   4. Safari's weekly section, measured on a Mac, its ratios only;
//!   5. how it is measured, behind a summary.
//!
//! The archived macOS series keeps its own page (`renderArchive`: the page
//! report.zig writes, under macos/).

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const html = @import("site_html");
const journal = @import("journal.zig");
const stats = @import("stats.zig");
const report = @import("report.zig");
const chart = @import("chart.zig");
const card = @import("card.zig");

const W = *Io.Writer;
const EngineName = journal.EngineName;
const Model = report.Model;
const Cell = report.Cell;

/// The browsers of the Linux series: Safari runs on macOS only, in its own
/// weekly section.
pub const linux_browsers = [_]EngineName{ .chrome, .firefox, .lightpanda, .ladybird };

/// The label of a change of the program Crane is timed as (GitHub #549).
pub const programBreakLabel = report.programBreakLabel;

/// A Linux round's label: "14L".
pub fn label(arena: Allocator, round: u32) ![]const u8 {
    return std.fmt.allocPrint(arena, "{d}L", .{round});
}

/// A round's note: written by hand for round 14L (`linux_round_notes`), by
/// the daily job for each daily round (the first-parent merges between its
/// main and the one before: its NOTE.txt beside the journal).
pub const Note = struct { round: u32, note: []const u8 };

pub const linux_round_notes = [_]Note{
    .{ .round = 14, .note = "The first Linux round: main 9e612343f1, round 14's own commit, timed on Linux beside the same browser releases as round 14 (Chrome 160.0.8195.19, Firefox 162.0, Lightpanda's 2026-12-10 nightly and Ladybird Alpha 2026.50.0, each its Linux build); Safari runs on macOS only and has its own weekly section. From here on the series reads instructions first: one console's instruction counts agree between two identical servers to about 0.1% at the median and its ratio to another build carries between instruction sets, while its wall time moved 2% between the servers and tens of percent under load. Crane's ratios to the browsers do not carry from macOS to Linux row by row (8-12% at the median), so this round starts a series of its own, chained to round 14's value. A byte copy of Crane's console ran beside it: the run's own A/A." },
};

/// A daily round's note.txt (the daily job writes it beside the round's
/// journal): `round=<n>` on its first line, the note after it.
pub fn parseNote(text: []const u8) ?Note {
    const nl = std.mem.indexOfScalar(u8, text, '\n') orelse text.len;
    const first = std.mem.trim(u8, text[0..nl], " \t\r");
    if (!std.mem.startsWith(u8, first, "round=")) return null;
    const round = std.fmt.parseInt(u32, first["round=".len..], 10) catch return null;
    const rest = std.mem.trim(u8, if (nl < text.len) text[nl + 1 ..] else "", " \t\r\n");
    if (rest.len == 0) return null;
    return .{ .round = round, .note = rest };
}

/// The note of `round`: a hand-written one first, else the daily job's.
pub fn noteOf(round: u32, generated: []const Note) ?[]const u8 {
    for (linux_round_notes) |n| if (n.round == round and n.note.len > 0) return n.note;
    for (generated) |n| if (n.round == round) return n.note;
    return null;
}

pub const Inputs = struct {
    /// The Linux series: round 14L on.
    linux: *const Model,
    /// The archived macOS series (rounds 0-14), for the chained progress.
    archive: ?*const Model = null,
    /// Safari's weekly windows.
    safari: ?*const Model = null,
    /// The daily rounds' generated notes.
    notes: []const Note = &.{},
    /// Where the archive's page is, from this page.
    archive_href: []const u8 = "macos/",
};

/// The headline for one browser: Crane's instructions, time, steady memory
/// and peak as geometric means over the workloads every browser ran.
pub fn headline(arena: Allocator, m: *const Model, round: u32, browser: EngineName) !report.Versus {
    const common = try report.commonWorkloads(arena, m, round);
    return report.compareOver(arena, m, round, .crane, browser, common);
}

/// One point of the chained progress.
pub const ChainPoint = struct {
    /// "Round 3" or "Round 14L".
    label: []const u8,
    short: []const u8,
    round: u32,
    linux: bool,
    date: []const u8,
    commit: []const u8,
    /// Crane's work as a share of round 0's: wall time through round 14,
    /// then round 14's value carried by the Linux rounds' instructions over
    /// round 14L's.
    work: ?f64,
    /// The same for the steady footprint.
    memory: ?f64,
};

fn craneCommit(m: *const Model, round: u32) []const u8 {
    for (m.cells) |c| if (c.round == round and c.engine == .crane and c.kind != .gc_bench) return c.version;
    return "";
}

/// The archive's rounds, then the Linux rounds chained at the first of them.
pub fn chained(arena: Allocator, archive: ?*const Model, linux: *const Model) ![]const ChainPoint {
    var out: std.ArrayList(ChainPoint) = .empty;
    var anchor_work: ?f64 = 1.0;
    var anchor_memory: ?f64 = 1.0;
    if (archive) |mac| {
        for (try report.progress(arena, mac)) |p| {
            try out.append(arena, .{
                .label = try std.fmt.allocPrint(arena, "Round {d}", .{p.round}),
                .short = try std.fmt.allocPrint(arena, "{d}", .{p.round}),
                .round = p.round,
                .linux = false,
                .date = p.date,
                .commit = p.commit,
                .work = p.since.time_ratio,
                .memory = p.since.memory_ratio,
            });
        }
        if (out.items.len > 0) {
            anchor_work = out.items[out.items.len - 1].work;
            anchor_memory = out.items[out.items.len - 1].memory;
        }
    }
    var first: ?u32 = null;
    for (linux.rounds) |r| {
        if (!report.hasEngine(linux, r, .crane)) continue;
        if (first == null) first = r;
        const v = try report.compareRounds(arena, linux, r, .crane, first.?, .crane);
        const short = try label(arena, r);
        try out.append(arena, .{
            .label = try std.fmt.allocPrint(arena, "Round {s}", .{short}),
            .short = short,
            .round = r,
            .linux = true,
            .date = report.dateOf(linux, r, .crane),
            .commit = craneCommit(linux, r),
            .work = if (anchor_work) |aw| (if (v.instr_ratio) |x| aw * x else null) else null,
            .memory = if (anchor_memory) |am| (if (v.memory_ratio) |x| am * x else null) else null,
        });
    }
    return out.items;
}

/// A Linux point on the tables: its round and its date.
pub const Dated = struct { round: u32, date: []const u8 };

/// Whether an ISO date is a Sunday (1970-01-01, day 0, was a Thursday).
pub fn isSunday(date: []const u8) bool {
    const day = chart.dayOf(date) orelse return false;
    return @mod(day + 4, 7) == 0;
}

/// The rounds the tables show (the integrator, 2026-12-10, [ruling
/// linperf1-1]): the first (the series' start), every round of the last
/// seven days up to the latest, and every Sunday's before them. In order.
pub fn tableRounds(arena: Allocator, points: []const Dated) ![]const u32 {
    var out: std.ArrayList(u32) = .empty;
    var latest: ?i64 = null;
    for (points) |p| if (chart.dayOf(p.date)) |d| {
        latest = if (latest) |l| @max(l, d) else d;
    };
    for (points, 0..) |p, i| {
        const recent = if (chart.dayOf(p.date)) |d| (if (latest) |l| l - d < 7 else false) else false;
        if (i == 0 or recent or isSunday(p.date)) try out.append(arena, p.round);
    }
    return out.items;
}

/// A round's own Crane against Crane: `crane_control` beside `crane` in one
/// window - a byte copy of the measured console (the run's own A/A, round
/// 14L) or the console of the day before (a daily round's control).
pub const SelfCheck = struct {
    /// True when the control is the same bytes as Crane (an A/A).
    same_binary: bool,
    control_version: []const u8,
    /// The file name of each one's binary: the control is the retired
    /// console (`repl`) where Crane is the crane in the first round after
    /// GitHub #549 - the change of instrument, measured with the day's change.
    crane_program: []const u8 = "crane",
    control_program: []const u8 = "crane",
    /// The control over Crane, geometric means over the headline's workloads.
    versus: report.Versus,
    /// The headline workload whose instruction ratio is furthest from 1, and it.
    worst_workload: []const u8 = "",
    worst_instr: ?f64 = null,
};

pub fn selfCheck(arena: Allocator, m: *const Model, round: u32) !?SelfCheck {
    var crane: ?*const Cell = null;
    var control: ?*const Cell = null;
    for (m.cells) |*c| {
        if (c.round != round or c.kind == .gc_bench) continue;
        if (c.engine == .crane and crane == null) crane = c;
        if (c.engine == .crane_control and control == null) control = c;
    }
    const cr = crane orelse return null;
    const ct = control orelse return null;
    var out: SelfCheck = .{
        .same_binary = std.mem.eql(u8, cr.engine_info.binary_sha256, ct.engine_info.binary_sha256),
        .control_version = ct.version,
        .crane_program = std.fs.path.basename(cr.engine_info.binary),
        .control_program = std.fs.path.basename(ct.engine_info.binary),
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

/// Safari's weekly window: Crane's macOS console against Safari on a Mac.
pub const SafariWeek = struct {
    date: []const u8,
    os: []const u8,
    cpu: []const u8,
    cores: u32,
    safari: []const u8,
    crane: []const u8,
    versus: report.Versus,
};

/// The latest Safari window of `m`; null when it has none.
pub fn safariWeek(arena: Allocator, m: *const Model) !?SafariWeek {
    var round: ?u32 = null;
    for (m.rounds) |r| if (report.hasEngine(m, r, .safari) and report.hasEngine(m, r, .crane)) {
        round = r;
    };
    const r = round orelse return null;
    const sc = for (m.cells) |c| {
        if (c.round == r and c.engine == .safari) break c;
    } else return null;
    return .{
        .date = report.dateOf(m, r, .safari),
        .os = sc.host.os,
        .cpu = sc.host.cpu,
        .cores = sc.host.cores,
        .safari = sc.version,
        .crane = craneCommit(m, r),
        .versus = try report.compareOver(arena, m, r, .crane, .safari, null),
    };
}

// ---------------------------------------------------------------------------
// Writing

const extra_style =
    \\<style>
    \\.perf .banner { max-width: var(--measure); padding: 0.7rem 0.9rem; border-left: 3px solid var(--trend); background: var(--paper-2, transparent); font: 400 0.95rem/1.45 var(--sans); }
    \\.perf td.na { color: var(--ink-2); }
    \\.perf .left-out { max-width: var(--measure); font: 400 0.88rem/1.45 var(--sans); color: var(--ink-2); }
    \\.perf td.noisy { font-style: italic; }
    \\.perf td.noisy::after { content: " noisy"; font-size: 0.72rem; color: var(--ink-2); }
    \\.perf .range { display: block; font-size: 0.75rem; color: var(--ink-2); }
    \\.perf .fairness, .perf .host-line { max-width: var(--measure); font: 400 0.9rem/1.45 var(--sans); color: var(--ink-2); }
    \\.perf .lead { max-width: var(--measure); font: 400 1rem/1.5 var(--sans); }
    \\.perf details.more { margin: 0.9rem 0; }
    \\.perf details.more > summary { cursor: pointer; font: 600 0.92rem/1.4 var(--sans); color: var(--ink); }
    \\.perf .notes details { margin: 0.25rem 0; }
    \\.perf .notes summary { cursor: pointer; font: 400 0.9rem/1.4 var(--sans); }
    \\.perf .notes p { max-width: var(--measure); font: 400 0.85rem/1.5 var(--sans); color: var(--ink-2); }
    \\.perf .facts { max-width: var(--measure); padding-left: 1.2rem; font: 400 0.9rem/1.5 var(--sans); }
    \\.perf .changes { display: grid; grid-template-columns: repeat(auto-fit, minmax(17rem, 1fr)); gap: 0 2rem; max-width: 60rem; }
    \\.perf .changes h3 { margin: 0.8rem 0 0.3rem; font: 600 0.95rem/1.3 var(--sans); }
    \\.perf .changes ol { margin: 0; padding-left: 1.2rem; font: 400 0.9rem/1.5 var(--sans); }
    \\.perf .changes code { overflow-wrap: anywhere; }
    \\.perf .changes .d { font-weight: 600; white-space: nowrap; }
    \\.perf .changes .good { color: var(--pass, #2e7d32); }
    \\.perf .changes .bad { color: var(--fail, #b3261e); }
    \\</style>
    \\
;

fn writeRatio(w: W, r: ?f64) !void {
    if (r) |x| try w.print("{d:.2}&times;", .{x}) else try w.writeAll("&ndash;");
}

fn writePct(w: W, r: ?f64) !void {
    if (r) |x| try w.print("{d}%", .{report.percent(x)}) else try w.writeAll("&ndash;");
}

/// A figure in its unit.
fn writeFigure(w: W, f: report.Figure, v: ?f64) !void {
    const x = v orelse return w.writeAll("&ndash;");
    switch (f) {
        .instructions => if (x >= 1e9) try w.print("{d:.2} G", .{x / 1e9}) else if (x >= 1e6) try w.print("{d:.2} M", .{x / 1e6}) else if (x >= 1e3) try w.print("{d:.1} k", .{x / 1e3}) else try w.print("{d:.0}", .{x}),
        .time => try report.writeTime(w, x),
        .steady, .peak => try report.writeBytes(w, x),
    }
}

fn figureTitle(f: report.Figure) []const u8 {
    return switch (f) {
        .instructions => "Instructions",
        .time => "Wall time",
        .steady => "Steady memory",
        .peak => "Peak memory",
    };
}

fn browsersIn(m: *const Model, round: u32, out: *[linux_browsers.len]EngineName) usize {
    var n: usize = 0;
    for (linux_browsers) |b| if (m.standing(round, b) != null) {
        out[n] = b;
        n += 1;
    };
    return n;
}

fn hostLine(m: *const Model, round: u32) ?journal.Host {
    for (m.cells) |c| if (c.round == round and c.engine == .crane) return c.host;
    return null;
}

fn writeHead(w: W, arena: Allocator, title: []const u8, description: []const u8, o: report.Options, card_ref: []const u8) !void {
    _ = arena;
    try w.writeAll("<!doctype html>\n<html lang=\"en\">\n<head>\n<meta charset=\"utf-8\">\n<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">\n<title>");
    try html.text(w, title);
    try w.writeAll("</title>\n<meta name=\"description\" content=\"");
    try html.text(w, description);
    try w.writeAll("\">\n<meta name=\"color-scheme\" content=\"light dark\">\n");
    try w.print("<link rel=\"stylesheet\" href=\"{s}site.css\">\n<link rel=\"icon\" href=\"data:,\">\n", .{o.assets});
    try w.writeAll("<link rel=\"canonical\" href=\"");
    try html.text(w, o.site_url);
    try html.text(w, o.page_path);
    try w.writeAll("\">\n<meta property=\"og:type\" content=\"website\">\n<meta property=\"og:site_name\" content=\"Crane\">\n<meta property=\"og:title\" content=\"");
    try html.text(w, title);
    try w.writeAll("\">\n<meta property=\"og:description\" content=\"");
    try html.text(w, description);
    try w.writeAll("\">\n<meta property=\"og:url\" content=\"");
    try html.text(w, o.site_url);
    try html.text(w, o.page_path);
    try w.writeAll("\">\n<meta property=\"og:image\" content=\"");
    try html.text(w, o.site_url);
    try html.text(w, o.page_path);
    try html.text(w, card_ref);
    try w.writeAll("\">\n<meta property=\"og:image:type\" content=\"image/png\">\n<meta property=\"og:image:width\" content=\"1200\">\n<meta property=\"og:image:height\" content=\"630\">\n<meta property=\"og:image:alt\" content=\"Crane's instructions and memory as a percentage of Chrome's, Firefox's, Lightpanda's and Ladybird's, on Linux.\">\n<meta name=\"twitter:card\" content=\"summary_large_image\">\n<meta name=\"twitter:title\" content=\"");
    try html.text(w, title);
    try w.writeAll("\">\n<meta name=\"twitter:description\" content=\"");
    try html.text(w, description);
    try w.writeAll("\">\n<meta name=\"twitter:image\" content=\"");
    try html.text(w, o.site_url);
    try html.text(w, o.page_path);
    try html.text(w, card_ref);
    try w.writeAll("\">\n");
    try w.writeAll(report.style);
    try w.writeAll(extra_style);
    try w.writeAll("</head>\n<body>\n<main class=\"doc perf\" id=\"main\">\n");
}

fn describe(arena: Allocator, round_label: []const u8, vs: []const report.Versus) ![]const u8 {
    var out: Io.Writer.Allocating = .init(arena);
    const w = &out.writer;
    try w.print("Crane performance, round {s}, on Linux: ", .{round_label});
    var any = false;
    for (vs) |v| {
        // Wall time first (GitHub #692).
        const r = v.time_ratio orelse continue;
        if (any) try w.writeAll("; ");
        any = true;
        try w.print("{d}% of {s}'s wall time", .{ report.percent(r), v.browser.label() });
        if (v.memory_ratio) |mr| try w.print(" and {d}% of its memory", .{report.percent(mr)});
    }
    if (!any) try w.writeAll("no browser comparison yet");
    try w.writeAll(" (geometric means over the workloads every browser ran; lower is better for Crane). Crane is a headless web platform engine in Zig.");
    return out.written();
}

/// The headline's columns, in the order the browser comparison reads them (GitHub #692).
pub const headline_columns = [_][]const u8{ "Wall time", "Steady memory", "Peak memory", "Cycles", "Instructions", "Instructions per cycle" };

/// "Crane against each browser": one line, the table, and the rows the means leave out behind a
/// summary.
fn writeHeadline(w: W, arena: Allocator, m: *const Model, round: u32, vs: []const report.Versus) !void {
    const common = try report.commonWorkloads(arena, m, round);
    try w.print("<section id=\"headline\"><h2>Crane against each browser</h2>\n<p class=\"lead\">Crane&rsquo;s figure as a percentage of each browser&rsquo;s, over the {d} workloads they all ran: under 100% Crane uses less.</p>\n", .{common.len});
    // GitHub #692: what a page waits for first - wall time on a drained
    // host - and memory; then the CPU's work in cycles; then instructions
    // and instructions per cycle. Instructions summed over a multi-process
    // browser's set count work it does in parallel that the page never
    // waits for (round 14L: Crane against Chrome read 1.96x in
    // instructions, 1.62x in cycles, 2.07x in wall time).
    try w.writeAll("<div class=\"table-wrap versus-wrap\"><table class=\"listing versus\"><thead><tr><th scope=\"col\">Browser</th>");
    for (headline_columns) |c| try w.print("<th scope=\"col\" class=\"n\">{s}</th>", .{c});
    try w.writeAll("<th scope=\"col\" class=\"n\">Workloads</th></tr></thead><tbody>\n");
    for (vs) |v| {
        if (v.instr_n == 0 and v.time_n == 0 and v.memory_n == 0) continue;
        try w.print("<tr><th scope=\"row\">{s} ", .{v.browser.label()});
        try html.text(w, v.version orelse "");
        try w.writeAll("</th>");
        const cells = [_]struct { []const u8, ?f64 }{ .{ headline_columns[0], v.time_ratio }, .{ headline_columns[1], v.memory_ratio }, .{ headline_columns[2], v.peak_ratio }, .{ headline_columns[3], v.cycles_ratio }, .{ headline_columns[4], v.instr_ratio }, .{ headline_columns[5], v.ipc_ratio } };
        for (cells) |c| {
            try w.print("<td class=\"n\" data-label=\"{s}\">", .{c[0]});
            try writePct(w, c[1]);
            try w.writeAll("</td>");
        }
        try w.print("<td class=\"n\" data-label=\"Workloads\">{d}</td></tr>\n", .{v.instr_n});
    }
    try w.writeAll("</tbody></table></div>\n<p class=\"chart-note\">Wall time on a host drained for the round, and memory, first: what a page waits for and holds. Then cycles, the CPU&rsquo;s work, and instructions; instructions per cycle is Crane&rsquo;s over the browser&rsquo;s, where over 100% Crane does more in each cycle. Every ratio is taken within this one round&rsquo;s window.</p>\n");
    try writeLeftOut(w, arena, m, round);
    try w.writeAll("</section>\n");
}

/// The eras of the chained progress (`chart.Era`): the archive's macOS wall time, the Linux
/// series from its first round, and each change of the program Crane is timed as (GitHub #549).
fn erasOf(arena: Allocator, pts: []const ChainPoint, changes: []const report.ProgramChange) ![]const chart.Era {
    var eras: std.ArrayList(chart.Era) = .empty;
    if (pts.len > 0 and !pts[0].linux) try eras.append(arena, .{ .start = 0, .name = "macOS · wall time" });
    for (pts, 0..) |p, i| if (p.linux) {
        try eras.append(arena, .{ .start = i, .name = "Linux · instructions" });
        break;
    };
    for (changes) |c| for (pts, 0..) |p, i| if (p.linux and p.round == c.round and i > 0) {
        try eras.append(arena, .{ .start = i, .name = try std.fmt.allocPrint(arena, "timed as {s}", .{c.to}) });
    };
    if (eras.items.len > 0) eras.items[0].start = 0;
    return eras.items;
}

/// A chart's line above it: the latest value, the best and the change since the round before.
fn writeTrendStat(w: W, what: []const u8, pts: []const ChainPoint, values: []const ?f64) !void {
    var last: ?usize = null;
    var prev: ?usize = null;
    var best: ?usize = null;
    for (values, 0..) |v, i| if (v) |x| {
        prev = last;
        last = i;
        if (best == null or x <= values[best.?].?) best = i;
    };
    const li = last orelse return;
    var buf: [16]u8 = undefined;
    try w.print("<p class=\"trend-stat\"><strong>{s}</strong> <span class=\"now\">{s}</span> of round 0", .{ what, chart.valueText(&buf, values[li].?) });
    if (best) |bi| if (bi != li) {
        try w.print(" <span class=\"sep\">&middot;</span> best {s} (", .{chart.valueText(&buf, values[bi].?)});
        try html.text(w, pts[bi].short);
        try w.writeAll(")");
    };
    if (prev) |pi| {
        const ch = values[li].? / values[pi].? - 1;
        try w.print(" <span class=\"sep\">&middot;</span> {s}{d:.1}% vs ", .{ if (ch < 0) "&minus;" else "+", @abs(ch) * 100 });
        try html.text(w, pts[pi].short);
    }
    try w.writeAll("</p>");
}

/// "Progress since round 0": the two charts, full width, one line on the eras, and the round
/// notes, the change of program's note and the gap to each browser behind summaries.
fn writeProgress(w: W, arena: Allocator, in: Inputs) !void {
    const pts = try chained(arena, in.archive, in.linux);
    if (pts.len == 0) return;
    const changes = try report.programChanges(arena, in.linux);
    const eras = try erasOf(arena, pts, changes);
    var cpoints: std.ArrayList(chart.Point) = .empty;
    for (pts) |p| try cpoints.append(arena, .{ .label = p.label, .short = p.short, .date = p.date, .commit = p.commit });
    try w.writeAll("<section id=\"progress\"><h2>Progress since round 0</h2>\n<p class=\"lead\">Crane&rsquo;s own work and memory as a share of round 0&rsquo;s: lower is better.</p>\n<div class=\"trend-stack\">\n");
    for ([_]bool{ true, false }) |work| {
        var values: std.ArrayList(?f64) = .empty;
        var titles: std.ArrayList([]const u8) = .empty;
        for (pts) |p| {
            const v = if (work) p.work else p.memory;
            try values.append(arena, v);
            try titles.append(arena, if (v) |x| try std.fmt.allocPrint(arena, "{s}, {s}, Crane {s}: {d:.1}% of round 0's {s}", .{ p.label, p.date, p.commit, x * 100, if (work) (if (p.linux) "work (instructions, chained)" else "time") else "memory" }) else "");
        }
        try w.print("<figure class=\"chart trend\" id=\"trend-{s}\">", .{if (work) "work" else "memory"});
        try writeTrendStat(w, if (work) "Work" else "Memory", pts, values.items);
        try w.writeAll("<div class=\"trend-svgs\">");
        const aria = try std.fmt.allocPrint(arena, "Crane's {s} as a share of round 0's, from {s} to {s}; macOS wall time through round 14, Linux instructions from round 14L; lower is better. The figures are in the round notes below.", .{ if (work) "work" else "memory", pts[0].label, pts[pts.len - 1].label });
        try chart.trendCharts(arena, w, cpoints.items, .{ .aria = aria, .values = values.items, .titles = titles.items, .eras = eras });
        try w.writeAll("</div></figure>\n");
    }
    try w.writeAll("</div>\n");
    if (in.archive != null) try w.print("<p class=\"chart-note\">Each shaded band is one way of measuring: rounds 0&ndash;14 are macOS wall time (<a href=\"{s}\">archived</a>); from 14L, Linux instructions chained to round 14.</p>\n", .{in.archive_href});
    for (changes) |c| {
        try w.print("<details class=\"more\"><summary>What changed at {d}L: timed as <code>", .{c.round});
        try html.text(w, c.to);
        try w.writeAll("</code></summary>");
        try report.writeProgramNotes(w, &.{c}, "L", &report.instrument_steps);
        try w.writeAll("</details>\n");
    }
    // The round notes: the tables' rounds, the newest first.
    var dated: std.ArrayList(Dated) = .empty;
    for (pts) |p| if (p.linux) try dated.append(arena, .{ .round = p.round, .date = p.date });
    const shown = try tableRounds(arena, dated.items);
    try w.print("<details class=\"more\" id=\"round-notes\"><summary>Round notes ({d} rounds)</summary><div class=\"notes\">\n", .{shown.len});
    var k = pts.len;
    while (k > 0) {
        k -= 1;
        const p = pts[k];
        if (!p.linux or std.mem.indexOfScalar(u32, shown, p.round) == null) continue;
        try w.writeAll("<details><summary><strong>");
        try html.text(w, p.short);
        try w.writeAll("</strong> &middot; ");
        try html.text(w, p.date);
        try w.writeAll(" &middot; work ");
        if (p.work) |x| try w.print("{d:.1}%", .{x * 100}) else try w.writeAll("&ndash;");
        try w.writeAll(" &middot; memory ");
        if (p.memory) |x| try w.print("{d:.1}%", .{x * 100}) else try w.writeAll("&ndash;");
        try w.writeAll(" &middot; <code>");
        try html.text(w, p.commit);
        try w.writeAll("</code></summary><p>");
        if (noteOf(p.round, in.notes)) |note| try html.text(w, note) else try w.writeAll("No note.");
        try w.writeAll("</p></details>\n");
    }
    try w.print("</div><p class=\"chart-note\">Rounds 0&ndash;14 and their notes: <a href=\"{s}\">the archived macOS series</a>.</p></details>\n", .{in.archive_href});
    // The gap to the browsers over the same rounds.
    try w.writeAll("<details class=\"more\" id=\"gap\"><summary>The gap to each browser, round by round</summary>\n<div class=\"table-wrap gap-wrap\"><table class=\"listing gap\"><thead><tr><th scope=\"col\">Browser</th>");
    for (shown) |r| try w.print("<th scope=\"col\" class=\"n\">{d}L</th>", .{r});
    try w.writeAll("</tr></thead><tbody>\n");
    for (linux_browsers) |b| {
        var any = false;
        for (shown) |r| if (in.linux.standing(r, b) != null) {
            any = true;
        };
        if (!any) continue;
        try w.print("<tr><th scope=\"row\">{s}</th>", .{b.label()});
        for (shown) |r| {
            const v = try headline(arena, in.linux, r, b);
            try w.print("<td class=\"n\" data-label=\"{d}L\">", .{r});
            try writeRatio(w, v.instr_ratio);
            try w.writeAll(" / ");
            try writeRatio(w, v.memory_ratio);
            try w.writeAll("</td>");
        }
        try w.writeAll("</tr>\n");
    }
    try w.writeAll("</tbody></table></div>\n<p class=\"chart-note\">Each cell: Crane&rsquo;s instructions / memory as a multiple of the browser&rsquo;s (the headline&rsquo;s geometric means); lower is better.</p></details>\n</section>\n");
}

/// One row's change this round: Crane's instructions over its control's, side by side.
pub const Change = struct { workload: []const u8, ratio: f64 };

/// The rows that moved most this round, each way (`biggestChanges`).
pub const Changes = struct {
    wins: []const Change,
    regressions: []const Change,
};

/// How many of each `biggestChanges` lists.
pub const changes_listed = 5;
/// A row is listed only when it moved this much (a share of the control's figure) ...
pub const change_min = 0.01;
/// ... and each side's run retired at least this many instructions: the harness's own
/// mark-to-mark floor (overhead.empty) is about 1.44 M, so it stays under a tenth of the figure.
pub const change_floor_instructions = 15_000_000;

/// The rows whose instructions moved most between Crane and the control that ran beside it (the
/// console of the round before): both sides ok on the same page with the same ops, a headline
/// workload, neither side's runs spread over 10% (`report.noisy_spread`), each side's run at
/// least `change_floor_instructions`, and a move of `change_min` or more; the most first.
pub fn biggestChanges(arena: Allocator, m: *const Model, round: u32) !Changes {
    var wins: std.ArrayList(Change) = .empty;
    var regs: std.ArrayList(Change) = .empty;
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
        const x = c.instructionFigure() orelse continue;
        const y = k.instructionFigure() orelse continue;
        if (y <= 0) continue;
        const ratio = x / y;
        if (@abs(ratio - 1) < change_min) continue;
        try (if (ratio < 1) &wins else &regs).append(arena, .{ .workload = wl, .ratio = ratio });
    }
    const Order = struct {
        fn less(_: void, a: Change, b: Change) bool {
            return a.ratio < b.ratio;
        }
        fn more(_: void, a: Change, b: Change) bool {
            return a.ratio > b.ratio;
        }
    };
    std.mem.sort(Change, wins.items, {}, Order.less);
    std.mem.sort(Change, regs.items, {}, Order.more);
    return .{ .wins = wins.items[0..@min(changes_listed, wins.items.len)], .regressions = regs.items[0..@min(changes_listed, regs.items.len)] };
}

/// A change as a reader reads it: "317&times; less work", "&minus;7.4%", "+21.4%", "2.5&times; the work".
fn writeChange(w: W, ratio: f64) !void {
    if (ratio <= 0.5) {
        const x = 1 / ratio;
        return if (x >= 10) w.print("{d:.0}&times; less work", .{x}) else w.print("{d:.1}&times; less work", .{x});
    }
    if (ratio >= 2) return w.print("{d:.1}&times; the work", .{ratio});
    if (ratio < 1) return w.print("&minus;{d:.1}%", .{(1 - ratio) * 100});
    try w.print("+{d:.1}%", .{(ratio - 1) * 100});
}

fn writeChangeList(w: W, title: []const u8, class: []const u8, list: []const Change) !void {
    try w.print("<div><h3>{s}</h3>", .{title});
    if (list.len == 0) return w.writeAll("<p class=\"chart-note\">None moved 1% or more.</p></div>");
    try w.writeAll("<ol>");
    for (list) |c| {
        try w.writeAll("<li><code>");
        try html.text(w, c.workload);
        try w.print("</code> <span class=\"d {s}\">", .{class});
        try writeChange(w, c.ratio);
        try w.writeAll("</span></li>");
    }
    try w.writeAll("</ol></div>");
}

/// The Linux round whose Crane is `commit`, for naming a control by its round ("22L").
fn roundOfCommit(m: *const Model, commit: []const u8) ?u32 {
    var found: ?u32 = null;
    for (m.rounds) |r| if (std.mem.eql(u8, craneCommit(m, r), commit)) {
        found = r;
    };
    return found;
}

/// The workloads the chained progress follows in `round`: the headline's that Crane ran both in
/// it and in the series' first round.
fn progressSet(arena: Allocator, m: *const Model, round: u32, first: u32) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    for (try m.workloads(arena, round)) |wl| {
        if (!report.inHeadline(wl)) continue;
        const c = m.current(round, .crane, wl) orelse continue;
        if (c.kind == .gc_bench or m.current(first, .crane, wl) == null) continue;
        try out.append(arena, wl);
    }
    return out.items;
}

/// "What changed this round": Crane against the console that ran beside it - one line, the
/// biggest wins and regressions - and every workload's table behind a summary.
fn writeThisRound(w: W, arena: Allocator, m: *const Model, round: u32) !void {
    try w.writeAll("<section id=\"this-round\"><h2>What changed this round</h2>\n");
    const sc_opt = try selfCheck(arena, m, round);
    if (sc_opt) |sc| {
        if (sc.same_binary) {
            try w.writeAll("<p class=\"lead\">A byte copy of this round&rsquo;s build ran beside it: the run&rsquo;s own A/A, so the figures below are its noise.</p>\n");
        } else if (sc.versus.instr_ratio) |control_over| {
            const r = 1 / control_over;
            try w.print("<p class=\"lead\"><strong>{d:.0}% {s} work</strong> than ", .{ @abs(1 - r) * 100, if (r < 1) "less" else "more" });
            if (roundOfCommit(m, sc.control_version)) |cr| try w.print("{d}L&rsquo;s build", .{cr}) else {
                try w.writeAll("the build <code>");
                try html.text(w, sc.control_version);
                try w.writeAll("</code>");
            }
            try w.print(" (all {d} workloads", .{sc.versus.instr_n});
            const first = m.rounds[0];
            if (first != round) {
                const set = try progressSet(arena, m, round, first);
                const on = try report.compareOver(arena, m, round, .crane, .crane_control, set);
                if (on.instr_ratio) |x| try w.print("; {d:.1}% {s} on the {d} the chart follows", .{ @abs(1 - x) * 100, if (x < 1) "less" else "more", on.instr_n });
            }
            try w.writeAll(").</p>\n");
        }
        const ch = try biggestChanges(arena, m, round);
        try w.writeAll("<div class=\"changes\">");
        try writeChangeList(w, "Biggest wins", "good", ch.wins);
        try writeChangeList(w, "Biggest regressions", "bad", ch.regressions);
        try w.print("</div>\n<p class=\"chart-note\">Instructions, measured side by side. Listed: rows that moved 1% or more, whose runs spread under 10% and retire {d} M instructions or more.</p>\n", .{change_floor_instructions / 1_000_000});
    }
    try w.writeAll("<details class=\"more\" id=\"round\"><summary>Every workload, every engine</summary>\n");
    if (sc_opt) |sc| try writeSelfCheckLine(w, sc);
    try writeRoundTables(w, arena, m, round);
    try w.writeAll("</details>\n</section>\n");
}

/// Crane against the console beside it, every figure: what the lead and the lists summarise.
fn writeSelfCheckLine(w: W, sc: SelfCheck) !void {
    try w.writeAll("<p class=\"chart-note\">");
    if (sc.same_binary) {
        try w.writeAll("Beside Crane ran a byte copy of the measured console. ");
    } else {
        try w.writeAll("Beside Crane ran the console of the round before, <code>");
        try html.text(w, sc.control_version);
        try w.writeAll("</code>");
        if (!std.mem.eql(u8, sc.crane_program, sc.control_program)) {
            try w.writeAll(": the retired console, <code>");
            try html.text(w, sc.control_program);
            try w.writeAll("</code>, where Crane is timed as <code>");
            try html.text(w, sc.crane_program);
            try w.writeAll("</code> (GitHub #549), so the change of instrument is in these figures too");
        }
        try w.writeAll(". ");
    }
    try w.print("The {s} over Crane: instructions ", .{if (sc.same_binary) "copy" else "earlier console"});
    try writeRatio(w, sc.versus.instr_ratio);
    try w.writeAll(", wall time ");
    try writeRatio(w, sc.versus.time_ratio);
    try w.writeAll(", steady memory ");
    try writeRatio(w, sc.versus.memory_ratio);
    try w.writeAll(", peak ");
    try writeRatio(w, sc.versus.peak_ratio);
    try w.print(" ({d} workloads)", .{sc.versus.instr_n});
    if (sc.worst_instr) |x| {
        try w.writeAll("; furthest from 1.00 in instructions: <code>");
        try html.text(w, sc.worst_workload);
        try w.print("</code>, {d:.3}&times;", .{x});
    }
    try w.writeAll(".</p>\n");
}

fn writeRoundTables(w: W, arena: Allocator, m: *const Model, round: u32) !void {
    var bs: [linux_browsers.len]EngineName = undefined;
    const nb = browsersIn(m, round, &bs);
    try w.writeAll("<p class=\"chart-note\">Each engine&rsquo;s median of its runs; under each ratio, its range over the browser&rsquo;s runs; <em>noisy</em>: the browser&rsquo;s runs spread over 10%.</p>\n");
    inline for (.{ report.Figure.instructions, report.Figure.time, report.Figure.steady, report.Figure.peak }) |f| {
        try w.print("<details><summary>{s}</summary>\n<div class=\"table-wrap\"><table class=\"listing\"><thead><tr><th scope=\"col\">Workload</th><th scope=\"col\" class=\"n\">Crane</th>", .{figureTitle(f)});
        for (bs[0..nb]) |b| try w.print("<th scope=\"col\" class=\"n\">{s}</th><th scope=\"col\" class=\"n\">Crane / {s}</th>", .{ b.label(), b.label() });
        try w.writeAll("</tr></thead><tbody>\n");
        for (try m.workloads(arena, round)) |wl| {
            const c = m.current(round, .crane, wl) orelse continue;
            if (c.kind == .gc_bench) continue;
            const cf = report.figureOf4(c, f);
            try w.writeAll("<tr><th scope=\"row\"><code>");
            try html.text(w, wl);
            try w.writeAll("</code></th>");
            try writeFigureCell(w, f, c);
            for (bs[0..nb]) |b| {
                const bc = m.rowsFor(round, b, wl);
                const bf = if (bc) |x| report.figureOf4(x, f) else null;
                try writeFigureCell(w, f, bc);
                // The ratio: a grey dash where either side has no figure.
                const x = cf orelse {
                    try w.writeAll("<td class=\"na\">&ndash;</td>");
                    continue;
                };
                const y = bf orelse {
                    try w.writeAll("<td class=\"na\">&ndash;</td>");
                    continue;
                };
                if (y <= 0) {
                    try w.writeAll("<td class=\"na\">&ndash;</td>");
                    continue;
                }
                const range = if (bc) |bcell| report.rangeOf(bcell, f) else null;
                const noisy = if (range) |r| r.noisy() else false;
                if (noisy) try w.print("<td class=\"noisy\" title=\"{s}'s runs spread {d:.0}% of their median\">", .{ b.label(), range.?.spread() * 100 }) else try w.writeAll("<td class=\"n\">");
                try writeRatio(w, x / y);
                if (range) |r| if (r.lo > 0 and r.hi > 0) try w.print("<span class=\"range\">{d:.2}-{d:.2}</span>", .{ x / r.hi, x / r.lo });
                try w.writeAll("</td>");
            }
            try w.writeAll("</tr>\n");
        }
        try w.writeAll("</tbody></table></div></details>\n");
    }
    try w.writeAll("</section>\n");
}

/// A figure's cell (the results-site rules): the figure; a failure red, with its
/// status and the message in its title; a row not run (unsupported, or left out by
/// `perf_bench run --skip`) grey; a grey dash where there is no row or no figure.
fn writeFigureCell(w: W, f: report.Figure, cell: ?*const Cell) !void {
    const c = cell orelse return w.writeAll("<td class=\"na\">&ndash;</td>");
    if (c.ok == 0) {
        const st = c.failure orelse return w.writeAll("<td class=\"na\">&ndash;</td>");
        switch (st) {
            .ok => return w.writeAll("<td class=\"na\">&ndash;</td>"),
            .unsupported => return w.writeAll("<td class=\"na\">not run</td>"),
            else => {
                try w.writeAll("<td class=\"fail\" title=\"");
                try html.text(w, c.message orelse "");
                try w.print("\">{t}</td>", .{st});
                return;
            },
        }
    }
    const v = report.figureOf4(c, f) orelse return w.writeAll("<td class=\"na\">&ndash;</td>");
    try w.writeAll("<td class=\"n\">");
    try writeFigure(w, f, v);
    try w.writeAll("</td>");
}

/// The headline's set, workload by workload: each browser's rows that failed or were not run,
/// which its means leave out rather than count - one line per browser, behind a summary.
fn writeLeftOut(w: W, arena: Allocator, m: *const Model, round: u32) !void {
    const common = try report.commonWorkloads(arena, m, round);
    var any = false;
    for (linux_browsers) |b| {
        var items: std.ArrayList([]const u8) = .empty;
        for (common) |wl| {
            const c = m.rowsFor(round, b, wl) orelse continue;
            if (c.ok > 0) continue;
            const what = if (c.failure) |st| (if (st == .unsupported) "not run" else @tagName(st)) else "no result";
            try items.append(arena, try std.fmt.allocPrint(arena, "{s} {s}", .{ wl, what }));
        }
        if (items.items.len == 0) continue;
        if (!any) try w.writeAll("<details class=\"more\" id=\"left-out\"><summary>Rows left out of the means</summary>\n<p class=\"chart-note\">A browser&rsquo;s rows that failed or were not run are left out of its means, not counted.</p><ul class=\"facts\">");
        any = true;
        try w.print("<li>{s} {d}: ", .{ b.label(), items.items.len });
        for (items.items, 0..) |it, i| {
            if (i > 0) try w.writeAll(", ");
            try html.text(w, it);
        }
        try w.writeAll("</li>");
    }
    if (any) try w.writeAll("</ul></details>\n");
}

fn writeSafari(w: W, arena: Allocator, safari: ?*const Model) !void {
    const m = safari orelse return;
    const wk = (try safariWeek(arena, m)) orelse return;
    try w.writeAll("<section id=\"safari\"><h2>Safari, weekly on a Mac</h2>\n<p class=\"lead\">Safari runs only on macOS, so it is measured once a week on a Mac: ");
    try html.text(w, wk.date);
    try w.writeAll(", Safari ");
    try html.text(w, wk.safari);
    try w.writeAll(" beside Crane <code>");
    try html.text(w, wk.crane);
    try w.writeAll("</code>.</p>\n<div class=\"table-wrap versus-wrap\"><table class=\"listing versus\"><thead><tr><th scope=\"col\">Against</th><th scope=\"col\" class=\"n\">Wall time</th><th scope=\"col\" class=\"n\">Instructions</th><th scope=\"col\" class=\"n\">Steady memory</th><th scope=\"col\" class=\"n\">Peak memory</th><th scope=\"col\" class=\"n\">Workloads</th></tr></thead><tbody>\n<tr><th scope=\"row\">Safari ");
    try html.text(w, wk.safari);
    try w.writeAll("</th>");
    const cells = [_]struct { []const u8, ?f64 }{ .{ "Wall time", wk.versus.time_ratio }, .{ "Instructions", wk.versus.instr_ratio }, .{ "Steady memory", wk.versus.memory_ratio }, .{ "Peak memory", wk.versus.peak_ratio } };
    for (cells) |c| {
        try w.print("<td class=\"n\" data-label=\"{s}\">", .{c[0]});
        try writePct(w, c[1]);
        try w.writeAll("</td>");
    }
    try w.print("<td class=\"n\" data-label=\"Workloads\">{d}</td></tr>\n</tbody></table></div>\n<p class=\"chart-note\">", .{wk.versus.time_n});
    try html.text(w, wk.cpu);
    try w.print(", {d} cores, ", .{wk.cores});
    try html.text(w, wk.os);
    try w.writeAll(": ratios on that Mac, not comparable with the Linux rows. On macOS the instructions are each process&rsquo;s own count, the kernel&rsquo;s work for it included, and Safari&rsquo;s WebKit processes are its set.");
    // The Mac's Crane rows change program as the Linux rows do (GitHub #549, [ruling norepl1-5]).
    for (try report.programChanges(arena, m)) |c| {
        try w.writeAll(" From the week of ");
        try html.text(w, report.dateOf(m, c.round, .crane));
        try w.writeAll(" Crane is timed on the Mac as <code>");
        try html.text(w, c.to);
        try w.writeAll("</code>, where the weeks before it timed <code>");
        try html.text(w, c.from);
        try w.writeAll("</code> (GitHub #549).");
    }
    try w.writeAll("</p>\n</section>\n");
}

/// "How this is measured", behind its summary: what each figure counts, the runs, the host, the
/// series' change of method, why the chart and "this round" can differ, and the engines.
fn writeMethod(w: W, arena: Allocator, m: *const Model, round: u32, archive_href: []const u8) !void {
    try w.writeAll("<section id=\"method\"><details class=\"more\"><summary>How this is measured</summary>\n<ul class=\"facts\">\n");
    try w.writeAll("<li><strong>Instructions</strong>, the first measure: those every process and thread of the engine retired in user space between a workload&rsquo;s marks, each launch counted from before its fork. They carry between hosts and under load where time does not.</li>\n");
    try w.writeAll("<li><strong>Wall time</strong>: the Linux clock, the median sample.</li>\n<li><strong>Memory</strong>: the anonymous memory (RssAnon + VmSwap) of all the engine&rsquo;s processes, summed, once the page is idle (steady) and at most (peak). Processes at a workload&rsquo;s end, the median over its rows: ");
    var first = true;
    for ([_]EngineName{ .crane, .chrome, .firefox, .lightpanda, .ladybird }) |e| {
        var counts: std.ArrayList(u64) = .empty;
        for (m.cells) |c| if (c.round == round and c.engine == e and c.kind != .gc_bench) if (c.processes) |p| try counts.append(arena, p);
        const med = (try stats.medianU64(arena, counts.items)) orelse continue;
        if (!first) try w.writeAll("; ");
        first = false;
        try w.print("{s}: {d} process{s}", .{ e.label(), med, if (med == 1) "" else "es" });
    }
    try w.writeAll(".</li>\n");
    const crane_is = if (std.mem.eql(u8, report.craneProgram(m, m.latest_round) orelse "repl", "crane")) "its own binary, the release <code>crane</code> (ReleaseSafe)" else "its release console (ReleaseSafe)";
    try w.print("<li><strong>Runs</strong>: the same pages from <code>tests/perf/</code> in every engine, headless, each run launched fresh with a fresh profile, in alternating order, five runs a round. A row&rsquo;s figure is the median of its runs; the headline&rsquo;s are geometric means. Crane is {s} for the published Linux CPU, <code>-Dcpu=baseline</code>.</li>\n", .{crane_is});
    if (hostLine(m, round)) |h| {
        try w.writeAll("<li><strong>Host</strong>: ");
        try html.text(w, h.cpu);
        try w.print(", {d} cores, ", .{h.cores});
        try html.text(w, h.os);
        try w.print(", {d} GB, every engine on the same host.", .{h.memory_bytes / (1 << 30)});
        var no_sandbox = false;
        for (m.cells) |c| if (c.round == round and c.engine == .chrome) for (c.engine_info.flags) |f| if (std.mem.eql(u8, f, "--no-sandbox")) {
            no_sandbox = true;
        };
        if (no_sandbox) try w.writeAll(" Chrome runs with <code>--no-sandbox</code>: the host lets no unprofiled program make the namespaces its sandbox needs; its process model is the same.");
        try w.writeAll("</li>\n");
    }
    try w.print("</ul>\n<p class=\"chart-note\">Since round 14L (2026-12-10) the series is measured on Linux and read in instructions ({s}); rounds 0&ndash;14, macOS wall time, are <a href=\"{s}\">archived</a>, and Safari, macOS only, has its weekly section. The progress chart follows the workloads round 14L ran, chained to round 14; &ldquo;What changed this round&rdquo; compares every workload, side by side with the round before&rsquo;s build, so the two can differ. The method: <code>docs/performance.md</code>.</p>\n", .{ "method change: macOS wall time -&gt; Linux instructions", archive_href });
    try report.writeEngines(w, arena, m);
    try w.writeAll("</details></section>\n");
}

/// The Linux page and its card.
pub fn render(arena: Allocator, in: Inputs, o: report.Options) !report.Output {
    const m = in.linux;
    const round = m.latest_round;
    const round_label = try label(arena, round);
    var vs: std.ArrayList(report.Versus) = .empty;
    for (linux_browsers) |b| try vs.append(arena, try headline(arena, m, round, b));
    // The card: the headline's instructions and memory, Linux's four browsers.
    var figures: card.Figures = .{ .round = round, .common = (try report.commonWorkloads(arena, m, round)).len, .linux = true };
    for (vs.items, 0..) |v, slot| {
        figures.time[slot] = if (v.instr_ratio) |r| report.percent(r) else null;
        figures.memory[slot] = if (v.memory_ratio) |r| report.percent(r) else null;
    }
    // The progress line: the chained work and memory since round 0, where the
    // archive gives a round 0.
    if (in.archive != null) {
        const pts = try chained(arena, in.archive, m);
        if (pts.len > 1) {
            const last = pts[pts.len - 1];
            figures.since_time = if (last.work) |x| report.percent(x) else null;
            figures.since_memory = if (last.memory) |x| report.percent(x) else null;
        }
    }
    const png = try card.render(arena, figures);
    const card_ref = try std.fmt.allocPrint(arena, "card.png?v={x:0>8}", .{@as(u32, @truncate(std.hash.Wyhash.hash(0, png)))});

    var out: Io.Writer.Allocating = .init(arena);
    const w = &out.writer;
    const title = try std.fmt.allocPrint(arena, "Crane performance: round {s}", .{round_label});
    try writeHead(w, arena, title, try describe(arena, round_label, vs.items), o, card_ref);
    try w.writeAll("<header class=\"head\">\n<h1>Crane <span class=\"h1-rest\">Performance</span></h1>\n");
    try w.print("<p class=\"subtitle\">Round {s} &middot; ", .{round_label});
    try html.text(w, report.dateOf(m, round, .crane));
    try w.print(" &middot; Linux &middot; lower is better &middot; <a href=\"{s}\">WPT results</a></p>\n</header>\n", .{o.assets});
    try writeHeadline(w, arena, m, round, vs.items);
    try writeProgress(w, arena, in);
    try writeThisRound(w, arena, m, round);
    try writeSafari(w, arena, in.safari);
    try writeMethod(w, arena, m, round, in.archive_href);
    try w.writeAll("<footer class=\"foot\"><p>Written by <code>tools/perf_bench</code> from the benchmark journals (docs/performance.md).</p></footer>\n</main>\n");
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
    const banner = "</header>\n<p class=\"banner\" id=\"archive\">Archived: the macOS wall-time series, rounds 0-14, measured on one Mac in wall time. The series goes on from round 14L on Linux, read in instructions: <a href=\"../\">the live page</a>.</p>\n";
    const at = std.mem.indexOf(u8, page.index_html, "</header>\n") orelse return page;
    const html_out = try std.mem.concat(arena, u8, &.{ page.index_html[0..at], banner, page.index_html[at + "</header>\n".len ..] });
    return .{ .index_html = html_out, .card_png = page.card_png };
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
    steady: u64 = 100,
    /// The footprint when the test ends; null for the steady one.
    end: ?u64 = null,
    peak: u64 = 120,
    processes: u32 = 1,
    time: []const u8 = "2026-12-10T18:00:00Z",
    host: journal.Host = linux_host,
    status: journal.Status = .ok,
    own_tasks: ?bool = null,
};

fn rec(a: Allocator, r: Row) !journal.Record {
    return .{
        .format = journal.format_name,
        .round = r.round,
        .time = r.time,
        .host = r.host,
        .engine = engineOf(r.name, r.version, r.sha),
        .page = "workloads/x.html",
        .workload = r.workload,
        .kind = r.kind,
        .run = r.run,
        .status = r.status,
        .message = if (r.status == .ok) null else "the page gave no result in 600 s",
        .ops = r.ops,
        .own_tasks = r.own_tasks,
        .wall_ms = if (r.samples) |s| try a.dupe(f64, s) else try a.dupe(f64, &.{ r.ms, r.ms }),
        .cpu_ms = r.ms,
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

test "a Linux round's label" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    try testing.expectEqualStrings("14L", try label(arena.allocator(), 14));
}

test "the Linux headline: wall time, steady memory and peak, cycles, instructions and instructions per cycle, each a geometric mean over the workloads every browser ran" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const m = try report.build(a, try round14L(a));
    const chrome = try headline(a, &m, 14, .chrome);
    // dom.a 4.0/2.0 = 2, dom.b 4.0/2.0 (Chrome's median run) = 2.
    try testing.expectApproxEqAbs(@as(f64, 2.0), chrome.instr_ratio.?, 1e-9);
    try testing.expectEqual(@as(usize, 2), chrome.instr_n);
    try testing.expectApproxEqAbs(@as(f64, 2.0), chrome.time_ratio.?, 1e-9);
    try testing.expectApproxEqAbs(@as(f64, 0.1), chrome.memory_ratio.?, 1e-9);
    try testing.expectApproxEqAbs(@as(f64, 60.0 / 700.0), chrome.peak_ratio.?, 1e-9);
    try testing.expectEqualStrings("160.0.8195.19", chrome.version.?);
    const firefox = try headline(a, &m, 14, .firefox);
    try testing.expectApproxEqAbs(@as(f64, 4.0), firefox.instr_ratio.?, 1e-9);
    try testing.expectApproxEqAbs(@as(f64, 2.5), firefox.time_ratio.?, 1e-9);
    // GitHub #692: cycles, and instructions per cycle (Crane's over the
    // browser's): Chrome 2.0 in cycles and 2.0 in instructions - the same
    // work per cycle; Firefox 5.0 in cycles, 4.0 in instructions - Crane
    // does 0.8 of Firefox's work per cycle.
    try testing.expectApproxEqAbs(@as(f64, 2.0), chrome.cycles_ratio.?, 1e-9);
    try testing.expectApproxEqAbs(@as(f64, 1.0), chrome.ipc_ratio.?, 1e-9);
    try testing.expectApproxEqAbs(@as(f64, 5.0), firefox.cycles_ratio.?, 1e-9);
    try testing.expectApproxEqAbs(@as(f64, 0.8), firefox.ipc_ratio.?, 1e-9);
    // No Safari on Linux.
    const safari = try headline(a, &m, 14, .safari);
    try testing.expectEqual(@as(?f64, null), safari.instr_ratio);
    try testing.expectEqual(@as(usize, 0), safari.instr_n);
}

test "a Linux round's note: round 14L's is written by hand; a daily round's is the daily job's" {
    const generated = [_]Note{.{ .round = 15, .note = "Merges: a, b." }};
    const n14 = noteOf(14, &generated).?;
    try testing.expect(std.mem.indexOf(u8, n14, "9e612343f") != null);
    try testing.expectEqualStrings("Merges: a, b.", noteOf(15, &generated).?);
    try testing.expectEqual(@as(?[]const u8, null), noteOf(16, &generated));
}

test "a daily round's note.txt: round=<n>, then the note" {
    const n = parseNote("round=15\nMerges since 14L: a; b.\n").?;
    try testing.expectEqual(@as(u32, 15), n.round);
    try testing.expectEqualStrings("Merges since 14L: a; b.", n.note);
    try testing.expectEqual(@as(?Note, null), parseNote("15\nx"));
    try testing.expectEqual(@as(?Note, null), parseNote("round=x\ny"));
    try testing.expectEqual(@as(?Note, null), parseNote("round=15\n"));
}

test "the tables' rounds: the series' first, the last seven days, and every Sunday before them" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expect(isSunday("2026-12-13"));
    try testing.expect(isSunday("2026-12-20"));
    try testing.expect(!isSunday("2026-12-10"));
    try testing.expect(!isSunday("not a date"));
    // 14L on Thursday 2026-12-10, then one round a day to 35L on Thursday 2026-12-31.
    var points: std.ArrayList(Dated) = .empty;
    for (14..36) |r| try points.append(a, .{ .round = @intCast(r), .date = try std.fmt.allocPrint(a, "2026-12-{d:0>2}", .{r - 4}) });
    const shown = try tableRounds(a, points.items);
    try testing.expectEqualSlices(u32, &.{ 14, 17, 24, 29, 30, 31, 32, 33, 34, 35 }, shown);
    // A short series: everything.
    const short = try tableRounds(a, points.items[0..3]);
    try testing.expectEqualSlices(u32, &.{ 14, 15, 16 }, short);
}

test "the chained progress: the archive's rounds against round 0 in time, then the Linux rounds carried from round 14's value by their instructions over round 14L's" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var mac: std.ArrayList(journal.Record) = .empty;
    // Round 0: 100 ms, 400 B; round 14: 40 ms, 200 B (one workload).
    try mac.append(a, try rec(a, .{ .round = 0, .name = .crane, .version = "9b0f1b1f382", .ms = 100, .steady = 400, .host = mac_host, .time = "2026-11-05T18:00:00Z" }));
    try mac.append(a, try rec(a, .{ .round = 14, .name = .crane, .version = "9e612343f15", .ms = 40, .steady = 200, .host = mac_host, .time = "2026-12-10T17:00:00Z" }));
    var lin: std.ArrayList(journal.Record) = .empty;
    // 14L: 4 M instructions, 50 B; 15L: 3 M (0.75), 55 B (1.1).
    try lin.append(a, try rec(a, .{ .round = 14, .name = .crane, .version = "9e612343f15", .instr = 4_000_000, .steady = 50 }));
    try lin.append(a, try rec(a, .{ .round = 15, .name = .crane, .version = "aaaaaaaaaaa", .instr = 3_000_000, .steady = 55, .time = "2026-12-11T09:00:00Z" }));
    const archive = try report.build(a, mac.items);
    const linux = try report.build(a, lin.items);
    const pts = try chained(a, &archive, &linux);
    try testing.expectEqual(@as(usize, 4), pts.len);
    try testing.expectEqualStrings("Round 0", pts[0].label);
    try testing.expect(!pts[0].linux);
    try testing.expectApproxEqAbs(@as(f64, 1.0), pts[0].work.?, 1e-9);
    try testing.expectApproxEqAbs(@as(f64, 0.4), pts[1].work.?, 1e-9);
    try testing.expectApproxEqAbs(@as(f64, 0.5), pts[1].memory.?, 1e-9);
    try testing.expectEqualStrings("Round 14L", pts[2].label);
    try testing.expectEqualStrings("14L", pts[2].short);
    try testing.expect(pts[2].linux);
    try testing.expectApproxEqAbs(@as(f64, 0.4), pts[2].work.?, 1e-9);
    try testing.expectApproxEqAbs(@as(f64, 0.5), pts[2].memory.?, 1e-9);
    try testing.expectApproxEqAbs(@as(f64, 0.3), pts[3].work.?, 1e-9);
    try testing.expectApproxEqAbs(@as(f64, 0.55), pts[3].memory.?, 1e-9);
    try testing.expectEqualStrings("2026-12-11", pts[3].date);
    try testing.expectEqualStrings("aaaaaaaaaaa", pts[3].commit);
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

test "Safari's week: its date, the Mac, Safari's version, Crane's commit and Crane's ratios to Safari" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var recs: std.ArrayList(journal.Record) = .empty;
    for (0..3) |i| {
        const run: u32 = @intCast(i);
        try recs.append(a, try rec(a, .{ .round = 1, .name = .crane, .version = "bbbbbbbbbbb", .run = run, .ms = 30, .instr = 6_000_000, .steady = 60, .host = mac_host, .time = "2026-12-13T10:00:00Z" }));
        try recs.append(a, try rec(a, .{ .round = 1, .name = .safari, .version = "27.2", .run = run, .ms = 10, .instr = 2_000_000, .steady = 600, .host = mac_host, .time = "2026-12-13T10:00:00Z" }));
    }
    const m = try report.build(a, recs.items);
    const wk = (try safariWeek(a, &m)).?;
    try testing.expectEqualStrings("2026-12-13", wk.date);
    try testing.expectEqualStrings("macOS 26.1 (25B78)", wk.os);
    try testing.expectEqualStrings("Apple M4 Pro", wk.cpu);
    try testing.expectEqualStrings("27.2", wk.safari);
    try testing.expectEqualStrings("bbbbbbbbbbb", wk.crane);
    try testing.expectApproxEqAbs(@as(f64, 3.0), wk.versus.time_ratio.?, 1e-9);
    try testing.expectApproxEqAbs(@as(f64, 3.0), wk.versus.instr_ratio.?, 1e-9);
    try testing.expectApproxEqAbs(@as(f64, 0.1), wk.versus.memory_ratio.?, 1e-9);
    const empty = try report.build(a, &.{});
    try testing.expectEqual(@as(?SafariWeek, null), try safariWeek(a, &empty));
}

fn has(page: []const u8, text: []const u8) bool {
    return std.mem.indexOf(u8, page, text) != null;
}

test "the Linux page: the headline in wall time first, the method change and the archive, the fairness and host lines, ranges and noisy rows, the A/A, Safari's week apart" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const linux = try report.build(a, try round14L(a));
    var mac: std.ArrayList(journal.Record) = .empty;
    try mac.append(a, try rec(a, .{ .round = 0, .name = .crane, .version = "9b0f1b1f382", .ms = 100, .host = mac_host, .time = "2026-11-05T18:00:00Z" }));
    try mac.append(a, try rec(a, .{ .round = 14, .name = .crane, .version = "9e612343f15", .ms = 40, .host = mac_host, .time = "2026-12-10T17:00:00Z" }));
    const archive = try report.build(a, mac.items);
    var srecs: std.ArrayList(journal.Record) = .empty;
    try srecs.append(a, try rec(a, .{ .round = 1, .name = .crane, .version = "bbbbbbbbbbb", .ms = 30, .host = mac_host, .time = "2026-12-13T10:00:00Z" }));
    try srecs.append(a, try rec(a, .{ .round = 1, .name = .safari, .version = "27.2", .ms = 10, .host = mac_host, .time = "2026-12-13T10:00:00Z" }));
    const safari = try report.build(a, srecs.items);
    const out = try render(a, .{ .linux = &linux, .archive = &archive, .safari = &safari }, .{});
    const page = out.index_html;
    try testing.expect(std.mem.startsWith(u8, page, "<!doctype html>"));
    try testing.expect(has(page, "<title>Crane performance: round 14L</title>"));
    // The headline (GitHub #692): wall time and memory first, then cycles,
    // then instructions and instructions per cycle; every Linux browser, no
    // Safari column.
    try testing.expect(has(page, "id=\"headline\""));
    const hl = page[std.mem.indexOf(u8, page, "id=\"headline\"").?..];
    var at: usize = 0;
    for ([_][]const u8{ ">Wall time</th>", ">Steady memory</th>", ">Peak memory</th>", ">Cycles</th>", ">Instructions</th>", ">Instructions per cycle</th>" }) |col| {
        const i = std.mem.indexOf(u8, hl, col) orelse return error.TestUnexpectedResult;
        try testing.expect(i > at);
        at = i;
    }
    try testing.expect(has(page, "Chrome 160.0.8195.19"));
    try testing.expect(has(page, "Firefox 162.0"));
    // The method change, and the archive's link.
    try testing.expect(has(page, "method change: macOS wall time -&gt; Linux instructions"));
    try testing.expect(has(page, "href=\"macos/\""));
    // How it is measured: what is counted, each engine's processes; the host: the CPU, never the host's name.
    try testing.expect(has(page, "id=\"method\""));
    try testing.expect(has(page, "user space"));
    try testing.expect(has(page, "Chrome: 9 processes"));
    try testing.expect(has(page, "Firefox: 7 processes"));
    try testing.expect(has(page, "Crane: 1 process"));
    try testing.expect(has(page, "--no-sandbox"));
    try testing.expect(has(page, "AMD RYZEN AI MAX+ 395 w/ Radeon 8060S, 32 cores, Ubuntu 26.04.1 LTS (Linux 7.0.0-44-generic)"));
    try testing.expect(!has(page, "srvq"));
    // The round's rows: a ratio with the browser's run range; Chrome's dom.b noisy, dom.a not.
    try testing.expect(has(page, "id=\"round\""));
    try testing.expect(has(page, "class=\"noisy\""));
    try testing.expectEqual(@as(usize, 1), std.mem.count(u8, page, "class=\"noisy\""));
    // The run's own A/A, labelled.
    try testing.expect(has(page, "id=\"this-round\""));
    try testing.expect(has(page, "a byte copy of the measured console"));
    // Safari's week, under its banner, apart from the Linux rows.
    try testing.expect(has(page, "id=\"safari\""));
    try testing.expect(has(page, "not comparable with the Linux rows"));
    try testing.expect(has(page, "Safari 27.2"));
    try testing.expect(std.mem.indexOf(u8, page, "id=\"safari\"").? > std.mem.indexOf(u8, page, "id=\"round\"").?);
    // The progress: both series, chained, each era a band.
    try testing.expect(has(page, "id=\"progress\""));
    try testing.expect(has(page, "<rect class=\"era\""));
    try testing.expect(has(page, "Round 14L"));
    try testing.expect(out.card_png.len > 0);
}

test "the change of program on the Linux page: a second break in the progress, its note with the step, and the round's Crane against the day before's console says so (GitHub #549)" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var recs: std.ArrayList(journal.Record) = .empty;
    // 14L and 15L timed the retired console; 16L the crane, beside 15L's console as its control.
    for ([_]u32{ 14, 15, 16 }) |round| for ([_][]const u8{ "dom.a", "dom.b" }) |w| {
        const time = try std.fmt.allocPrint(a, "2026-12-{d}T09:00:00Z", .{round - 4});
        const version = try std.fmt.allocPrint(a, "{d}{d}{d}{d}aaaaaaa", .{ round, round, round, round });
        var crane = try rec(a, .{ .round = round, .name = .crane, .version = version, .workload = w, .time = time, .instr = 4_000_000 });
        crane.engine.binary = if (round == 16) try std.fmt.allocPrint(a, "/bins/main-{s}/crane", .{version}) else try std.fmt.allocPrint(a, "/bins/main-{s}/repl", .{version});
        try recs.append(a, crane);
        if (round == 16) {
            var control = try rec(a, .{ .round = round, .name = .crane_control, .version = "1515aaaaaaa", .sha = sha_b, .workload = w, .time = time, .instr = 3_900_000 });
            control.engine.binary = "/bins/main-1515aaaaaaa/repl";
            try recs.append(a, control);
        }
        try recs.append(a, try rec(a, .{ .round = round, .name = .chrome, .version = "160.0.8195.19", .workload = w, .time = time, .instr = 2_000_000 }));
    };
    const linux = try report.build(a, recs.items);
    var mac: std.ArrayList(journal.Record) = .empty;
    try mac.append(a, try rec(a, .{ .round = 0, .name = .crane, .version = "9b0f1b1f382", .ms = 100, .host = mac_host, .time = "2026-11-05T18:00:00Z" }));
    try mac.append(a, try rec(a, .{ .round = 14, .name = .crane, .version = "1414aaaaaaa", .ms = 40, .host = mac_host, .time = "2026-12-10T17:00:00Z" }));
    const archive = try report.build(a, mac.items);
    const page = (try render(a, .{ .linux = &linux, .archive = &archive }, .{})).index_html;
    // Three eras on each progress chart, at each of its widths: the archive's, the Linux series' from
    // 14L and the program's from 16L.
    try testing.expectEqual(@as(usize, 2 * chart.widths.len), std.mem.count(u8, page, ">Linux · instructions</text>"));
    try testing.expectEqual(@as(usize, 2 * chart.widths.len), std.mem.count(u8, page, ">timed as crane</text>"));
    // The note under the charts, once.
    try testing.expectEqual(@as(usize, 1), std.mem.count(u8, page, "From round 16L Crane is timed as <code>crane</code>"));
    // The round's Crane against Crane: the control is the retired console.
    try testing.expect(has(page, "id=\"this-round\""));
    try testing.expect(has(page, "the retired console, <code>repl</code>"));
    // The method names the program the latest round timed.
    try testing.expect(has(page, "Crane is its own binary, the release <code>crane</code> (ReleaseSafe)"));
    // One program throughout: no second break, no note.
    const before = try report.build(a, recs.items[0 .. recs.items.len / 3 * 2]);
    const plain = (try render(a, .{ .linux = &before, .archive = &archive }, .{})).index_html;
    try testing.expectEqual(@as(usize, 2 * chart.widths.len), std.mem.count(u8, plain, ">Linux · instructions</text>"));
    try testing.expect(!has(plain, "timed as crane"));
    try testing.expect(!has(plain, "Crane is timed as <code>"));
}

test "the change of program on Safari's week and in the method: the Mac's Crane rows carry it too (GitHub #549, [ruling norepl1-5])" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const linux = try report.build(a, try round14L(a));
    var srecs: std.ArrayList(journal.Record) = .empty;
    // Week 1 timed the retired console beside Safari; week 2 the crane.
    for ([_]u32{ 1, 2 }) |week| {
        const time = if (week == 1) "2026-12-13T10:00:00Z" else "2026-12-20T10:00:00Z";
        var crane = try rec(a, .{ .round = week, .name = .crane, .version = if (week == 1) "bbbbbbbbbbb" else "ccccccccccc", .ms = 30, .host = mac_host, .time = time });
        crane.engine.binary = if (week == 1) "/w/week-1/console/repl" else "/w/week-2/console/crane";
        try srecs.append(a, crane);
        try srecs.append(a, try rec(a, .{ .round = week, .name = .safari, .version = "27.2", .ms = 10, .host = mac_host, .time = time }));
    }
    const safari = try report.build(a, srecs.items);
    const page = (try render(a, .{ .linux = &linux, .safari = &safari }, .{})).index_html;
    const at = std.mem.indexOf(u8, page, "id=\"safari\"").?;
    const end = std.mem.indexOfPos(u8, page, at, "</section>").?;
    const section = page[at..end];
    try testing.expect(std.mem.indexOf(u8, section, "From the week of 2026-12-20 Crane is timed on the Mac as <code>crane</code>, where the weeks before it timed <code>repl</code>") != null);
    try testing.expect(std.mem.indexOf(u8, section, "GitHub #549") != null);
    // One program throughout: no note.
    const one = try report.build(a, srecs.items[0..2]);
    const plain = (try render(a, .{ .linux = &linux, .safari = &one }, .{})).index_html;
    try testing.expect(!has(plain, "Crane is timed on the Mac as"));
    // The method names the program the latest round timed: round 14L's was the retired console.
    try testing.expect(has(plain, "Crane is its release console (ReleaseSafe)"));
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
    try testing.expect(out.card_png.len > 0);
}

test "the round's tables: a failed cell red with its status, a row not run grey, a missing row a grey dash" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var recs: std.ArrayList(journal.Record) = .empty;
    for (0..2) |i| {
        const run: u32 = @intCast(i);
        for ([_][]const u8{ "dom.a", "dom.b", "dom.c" }) |w| try recs.append(a, try rec(a, .{ .round = 14, .name = .crane, .version = "9e612343f15", .workload = w, .run = run }));
        try recs.append(a, try rec(a, .{ .round = 14, .name = .chrome, .version = "160", .workload = "dom.a", .run = run }));
        try recs.append(a, try rec(a, .{ .round = 14, .name = .chrome, .version = "160", .workload = "dom.b", .run = run, .status = .timeout }));
        try recs.append(a, try rec(a, .{ .round = 14, .name = .chrome, .version = "160", .workload = "dom.c", .run = run, .status = .unsupported }));
        try recs.append(a, try rec(a, .{ .round = 14, .name = .firefox, .version = "162", .workload = "dom.a", .run = run }));
    }
    const m = try report.build(a, recs.items);
    const out = try render(a, .{ .linux = &m }, .{});
    const page = out.index_html;
    const round = page[std.mem.indexOf(u8, page, "id=\"round\"").?..std.mem.indexOf(u8, page, "id=\"engines\"").?];
    // Chrome's timed-out row: red, its status, the message in its title - in each of the four tables.
    try testing.expectEqual(@as(usize, 4), std.mem.count(u8, round, "<td class=\"fail\" title=\"the page gave no result in 600 s\">timeout</td>"));
    // Its unsupported row: grey, not run.
    try testing.expectEqual(@as(usize, 4), std.mem.count(u8, round, "<td class=\"na\">not run</td>"));
    // Firefox has no dom.b or dom.c row: a grey dash for its figure and for the ratio beside each, and the ratios
    // beside Chrome's failed and unsupported rows are grey dashes too.
    try testing.expectEqual(@as(usize, 4 * (2 + 2 + 2)), std.mem.count(u8, round, "<td class=\"na\">&ndash;</td>"));
    try testing.expect(std.mem.indexOf(u8, round, "<td class=\"n\">&ndash;</td>") == null);
}

test "the headline leaves a browser's failed and not-run rows out of its means, and says so under the table" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var recs: std.ArrayList(journal.Record) = .empty;
    for (0..2) |i| {
        const run: u32 = @intCast(i);
        for ([_][]const u8{ "dom.a", "dom.b", "dom.c" }) |w| {
            try recs.append(a, try rec(a, .{ .round = 14, .name = .crane, .version = "9e612343f15", .workload = w, .run = run, .instr = 2_000_000 }));
            try recs.append(a, try rec(a, .{ .round = 14, .name = .chrome, .version = "160", .workload = w, .run = run, .instr = 1_000_000 }));
        }
        try recs.append(a, try rec(a, .{ .round = 14, .name = .lightpanda, .version = "1.1.0", .workload = "dom.a", .run = run, .instr = 4_000_000 }));
        try recs.append(a, try rec(a, .{ .round = 14, .name = .lightpanda, .version = "1.1.0", .workload = "dom.b", .run = run, .status = .timeout }));
        try recs.append(a, try rec(a, .{ .round = 14, .name = .lightpanda, .version = "1.1.0", .workload = "dom.c", .run = run, .status = .unsupported }));
    }
    const m = try report.build(a, recs.items);
    // Lightpanda's mean is over dom.a alone: its failed and unsupported rows are not counted as anything.
    const lp = try headline(a, &m, 14, .lightpanda);
    try testing.expectEqual(@as(usize, 1), lp.instr_n);
    try testing.expectApproxEqAbs(@as(f64, 0.5), lp.instr_ratio.?, 1e-9);
    const ch = try headline(a, &m, 14, .chrome);
    try testing.expectEqual(@as(usize, 3), ch.instr_n);
    const page = (try render(a, .{ .linux = &m }, .{})).index_html;
    const head = page[std.mem.indexOf(u8, page, "id=\"headline\"").?..std.mem.indexOf(u8, page, "id=\"progress\"").?];
    // Behind its summary, one line per browser.
    try testing.expect(std.mem.indexOf(u8, head, "<details class=\"more\" id=\"left-out\"><summary>Rows left out of the means</summary>") != null);
    try testing.expect(std.mem.indexOf(u8, head, "<li>Lightpanda 2: dom.b timeout, dom.c not run</li>") != null);
}

/// The page's text outside every <details>: what a reader sees before opening anything.
fn visibleWords(page: []const u8) usize {
    const body = page[std.mem.indexOf(u8, page, "<body>").?..];
    var words: usize = 0;
    var depth: usize = 0;
    var in_tag = false;
    var in_word = false;
    var i: usize = 0;
    while (i < body.len) : (i += 1) {
        const rest = body[i..];
        // Inside a <details>, only its <summary> shows.
        if (std.mem.startsWith(u8, rest, "<details")) depth += 1;
        if (std.mem.startsWith(u8, rest, "</details>")) depth -= 1;
        for ([_][]const u8{ "<svg", "<style", "<script" }) |open| if (std.mem.startsWith(u8, rest, open)) {
            const close = std.mem.indexOfPos(u8, body, i, "</") orelse body.len;
            const end = std.mem.indexOfPos(u8, body, close, ">") orelse body.len;
            i = if (std.mem.eql(u8, open, "<svg")) (std.mem.indexOfPos(u8, body, i, "</svg>") orelse body.len) + 5 else end;
            in_word = false;
            break;
        };
        if (i >= body.len) break;
        const c = body[i];
        if (c == '<') {
            in_tag = true;
            in_word = false;
            continue;
        }
        if (c == '>') {
            in_tag = false;
            continue;
        }
        if (in_tag) continue;
        const shown = depth == 0 or (depth == 1 and summaryOpen(body, i));
        if (std.ascii.isWhitespace(c)) {
            in_word = false;
        } else if (!in_word and shown) {
            in_word = true;
            words += 1;
        }
    }
    return words;
}

/// Whether byte `i` of `body` is inside the <summary> of the innermost <details> it is in.
fn summaryOpen(body: []const u8, i: usize) bool {
    const s = std.mem.lastIndexOf(u8, body[0..i], "<summary>") orelse return false;
    const e = std.mem.lastIndexOf(u8, body[0..i], "</summary>");
    const d = std.mem.lastIndexOf(u8, body[0..i], "<details").?;
    return s > d and (e == null or e.? < s);
}

test "this round's biggest changes: Crane against the console beside it, the most first, five at most, the noisy, the tiny and the still left out" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const m = try changesRound(a, "1515aaaaaaa");
    const ch = try biggestChanges(a, &m, 16);
    try testing.expectEqual(@as(usize, changes_listed), ch.wins.len);
    try testing.expectEqualStrings("dom.win-a", ch.wins[0].workload);
    try testing.expectApproxEqAbs(@as(f64, 0.1), ch.wins[0].ratio, 1e-9);
    try testing.expectEqualStrings("dom.win-e", ch.wins[4].workload);
    try testing.expectEqual(@as(usize, 1), ch.regressions.len);
    try testing.expectEqualStrings("dom.reg", ch.regressions[0].workload);
    for ([_][]const Change{ ch.wins, ch.regressions }) |list| for (list) |c| {
        try testing.expect(!std.mem.eql(u8, c.workload, "dom.still"));
        try testing.expect(!std.mem.eql(u8, c.workload, "dom.tiny"));
        try testing.expect(!std.mem.eql(u8, c.workload, "dom.noisy"));
        try testing.expect(!std.mem.eql(u8, c.workload, "dom.win-f"));
    };
    // On the page: the lists, each change as a reader reads it, and the filter said once.
    const page = (try render(a, .{ .linux = &m }, .{})).index_html;
    try testing.expect(has(page, "<h3>Biggest wins</h3><ol><li><code>dom.win-a</code> <span class=\"d good\">10&times; less work</span></li>"));
    try testing.expect(has(page, "<code>dom.win-c</code> <span class=\"d good\">3.3&times; less work</span>"));
    try testing.expect(has(page, "<code>dom.win-e</code> <span class=\"d good\">2.0&times; less work</span>"));
    try testing.expect(has(page, "<h3>Biggest regressions</h3><ol><li><code>dom.reg</code> <span class=\"d bad\">+5.0%</span></li>"));
    try testing.expect(has(page, "retire 15 M instructions or more"));
}

test "this round's lead: the change against the round before's build, over every workload and over the chart's" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var recs: std.ArrayList(journal.Record) = .empty;
    // 15L ran dom.a; 16L ran dom.a and dom.b, beside 15L's console: dom.a 0.8, dom.b 0.2.
    try recs.append(a, try rec(a, .{ .round = 15, .name = .crane, .version = "1515aaaaaaa", .workload = "dom.a", .instr = 20_000_000, .time = "2026-12-11T09:00:00Z" }));
    for ([_]struct { []const u8, u64 }{ .{ "dom.a", 16_000_000 }, .{ "dom.b", 4_000_000 } }) |row| {
        try recs.append(a, try rec(a, .{ .round = 16, .name = .crane, .version = "1616aaaaaaa", .workload = row[0], .instr = row[1], .time = "2026-12-12T09:00:00Z" }));
        try recs.append(a, try rec(a, .{ .round = 16, .name = .crane_control, .version = "1515aaaaaaa", .sha = sha_b, .workload = row[0], .instr = 20_000_000, .time = "2026-12-12T09:00:00Z" }));
    }
    const m = try report.build(a, recs.items);
    const page = (try render(a, .{ .linux = &m }, .{})).index_html;
    // sqrt(0.8 * 0.2) = 0.4: 60% less over both; 20% less over dom.a, the one 15L ran.
    try testing.expect(has(page, "<p class=\"lead\"><strong>60% less work</strong> than 15L&rsquo;s build (all 2 workloads; 20.0% less on the 1 the chart follows).</p>"));
    // The progress chart's line above it: the latest, the best and the change since the round before.
    try testing.expect(has(page, "<p class=\"trend-stat\"><strong>Work</strong> <span class=\"now\">80.0%</span> of round 0 <span class=\"sep\">&middot;</span> &minus;20.0% vs 15L</p>"));
}

test "the page leads with the answer: the sections in order, one short sentence each, the rest behind summaries, a few hundred words in view" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const linux = try report.build(a, try round14L(a));
    var mac: std.ArrayList(journal.Record) = .empty;
    try mac.append(a, try rec(a, .{ .round = 0, .name = .crane, .version = "9b0f1b1f382", .ms = 100, .host = mac_host, .time = "2026-11-05T18:00:00Z" }));
    try mac.append(a, try rec(a, .{ .round = 14, .name = .crane, .version = "9e612343f15", .ms = 40, .host = mac_host, .time = "2026-12-10T17:00:00Z" }));
    const archive = try report.build(a, mac.items);
    var srecs: std.ArrayList(journal.Record) = .empty;
    try srecs.append(a, try rec(a, .{ .round = 1, .name = .crane, .version = "bbbbbbbbbbb", .ms = 30, .host = mac_host, .time = "2026-12-13T10:00:00Z" }));
    try srecs.append(a, try rec(a, .{ .round = 1, .name = .safari, .version = "27.2", .ms = 10, .host = mac_host, .time = "2026-12-13T10:00:00Z" }));
    const safari = try report.build(a, srecs.items);
    const page = (try render(a, .{ .linux = &linux, .archive = &archive, .safari = &safari, .notes = &.{.{ .round = 14, .note = "x" }} }, .{})).index_html;
    // The answer first: against each browser, the progress, this round, Safari, then the method.
    var last: usize = 0;
    for ([_][]const u8{ "id=\"headline\"", "id=\"progress\"", "id=\"this-round\"", "id=\"safari\"", "id=\"method\"" }) |id| {
        const at = std.mem.indexOf(u8, page, id) orelse return error.TestUnexpectedResult;
        try testing.expect(at > last);
        last = at;
    }
    // Each section's lead: one sentence, under 30 words.
    var at: usize = 0;
    var leads: usize = 0;
    while (std.mem.indexOfPos(u8, page, at, "<p class=\"lead\">")) |i| {
        const end = std.mem.indexOfPos(u8, page, i, "</p>").?;
        const lead = page[i..end];
        try testing.expectEqual(@as(usize, 0), std.mem.count(u8, lead, ". "));
        try testing.expect(std.mem.count(u8, lead, " ") < 30);
        leads += 1;
        at = end;
    }
    try testing.expect(leads >= 4);
    // Behind summaries: the round notes, the gap, every workload's table and the method; none open.
    for ([_][]const u8{ "<details class=\"more\" id=\"round-notes\">", "<details class=\"more\" id=\"gap\">", "<details class=\"more\" id=\"round\">", "<section id=\"method\"><details class=\"more\">" }) |d| try testing.expect(has(page, d));
    try testing.expect(!has(page, "<details open"));
    // In view before anything is opened: a few hundred words.
    const words = visibleWords(page);
    if (words > 400) {
        std.debug.print("{d} words in view\n", .{words});
        return error.TestUnexpectedResult;
    }
    // Every number is still on the page: the round's note, the A/A's ratios, the gap's cells.
    try testing.expect(has(page, "<strong>14L</strong> &middot; 2026-12-10 &middot; work 40.0% &middot; memory"));
    try testing.expect(has(page, "The copy over Crane: instructions 1.01&times;"));
    try testing.expect(has(page, "<td class=\"n\" data-label=\"14L\">2.00&times; / "));
    // The readout's script, loaded once.
    try testing.expectEqual(@as(usize, 1), std.mem.count(u8, page, "site.js\" defer></script>"));
}

test "a change as a reader reads it: many times less, a share less, a share more, many times more" {
    var out: Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    for ([_]f64{ 0.00315, 0.3, 0.926, 1.214, 2.5 }) |r| {
        try writeChange(&out.writer, r);
        try out.writer.writeAll("|");
    }
    try testing.expectEqualStrings("317&times; less work|3.3&times; less work|&minus;7.4%|+21.4%|2.5&times; the work|", out.written());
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
/// `times` what it costs Crane.
fn addEngine(a: Allocator, out: *std.ArrayList(journal.Record), round: u32, time: []const u8, browser: struct { EngineName, []const u8 }, times: u64, costs: []const Cost) !void {
    const by: f64 = @floatFromInt(times);
    for (costs) |c| try out.append(a, try rec(a, .{ .round = round, .time = time, .name = browser[0], .version = browser[1], .workload = c[0], .ms = c[1] * by, .instr = 2 * c[2] * times, .cycles = 2 * c[3] * times, .steady = c[4] * times, .peak = c[4] * times }));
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
    const page = (try render(a, .{ .linux = &m }, .{})).index_html;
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
    const description = "Crane beside Chrome, Firefox, Ladybird and Lightpanda in plain numbers. 2 tests take " ++ time ++ ". A typical page takes " ++ memory ++ ". Round 26L, on Linux; lower is better.";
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
    try expectSays(try textOf(a, try sectionOf(page, "method")), "Crane is measured in every round, another browser when it or the tests changed: Chrome, Firefox, Ladybird and Lightpanda last on December 23, 2026.");
    try expectSays(try textOf(a, try sectionOf(page, "method")), "Lightpanda : query.c timed out");
    // A round that timed them all has nothing to say of that.
    const all = try report.build(a, (try fiveBrowsers(a, 26, "2026-12-23T18:50:00Z")).items);
    const method = try textOf(a, try sectionOf((try render(a, .{ .linux = &all }, .{})).index_html, "method"));
    try testing.expect(!has(method, "last on"));
    try expectSays(method, "add up the tests that all five browsers finished.");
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
    try expectSays(try textOf(a, try panelOf(try sectionOf(page, "behind"), "t")), "Where Crane is slower than Chrome None of 3 tests.");
    const left = try textOf(a, try sectionOf(page, "method"));
    try expectSays(left, "Tests that a browser did not finish Crane : url.reflect crashed Chrome : a11y.snapshot-docs not run");
    try expectSays(left, "Lightpanda : a11y.snapshot-docs not run, query.c timed out");
}

test "where Crane is behind Chrome: the eight widest gaps, the widest first, one call's numbers in one unit for both, a test's plain words over its name" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var recs: std.ArrayList(journal.Record) = .empty;
    // Ten tests behind by 11, 10, ... 2 times, one as fast, one ahead.
    const names = [_][]const u8{ "signals.any", "dom.g10", "dom.g9", "dom.g8", "dom.g7", "dom.g6", "dom.g5", "dom.g4", "dom.g3", "dom.g2", "dom.even", "dom.ahead" };
    for (names, 0..) |name, i| {
        const crane: f64 = switch (i) {
            10 => 0.2,
            11 => 0.1,
            else => 0.2 * @as(f64, @floatFromInt(11 - i)),
        };
        try recs.append(a, try rec(a, .{ .round = 26, .name = .crane, .version = "d7333c983ce", .workload = name, .ms = crane }));
        try recs.append(a, try rec(a, .{ .round = 26, .name = .chrome, .version = "160.0.8195.19", .workload = name, .ms = 0.2 }));
    }
    const m = try report.build(a, recs.items);
    const behind = try sectionOf((try render(a, .{ .linux = &m }, .{})).index_html, "behind");
    const time = try panelOf(behind, "t");
    try expectSays(try textOf(a, time), "Where Crane is slower than Chrome 10 of 12 tests. The eight widest gaps, each for one call. AbortSignal.any() of two signals signals.any Crane 2,200 ns Chrome 200 ns dom.g10 Crane 2,000 ns Chrome 200 ns dom.g9 Crane 1,800 ns");
    try testing.expectEqual(@as(usize, 8), std.mem.count(u8, time, "<figure class=\"pair\">"));
    try testing.expect(has(time, "dom.g4"));
    try testing.expect(!has(time, "dom.g3"));
    // As many instructions and as much memory in both.
    try expectSays(try textOf(a, try panelOf(behind, "i")), "Where Crane runs more instructions than Chrome None of 12 tests.");
    try expectSays(try textOf(a, try panelOf(behind, "m")), "Where Crane uses more memory than Chrome None of 12 tests.");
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

test "Safari's latest week in plain numbers beside that day's Crane, over the tests both finished" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const linux = try report.build(a, (try fiveBrowsers(a, 26, "2026-12-23T18:50:00Z")).items);
    var recs: std.ArrayList(journal.Record) = .empty;
    for ([_]struct { u32, []const u8, u64 }{ .{ 1, "2026-12-13T10:00:00Z", 1 }, .{ 2, "2026-12-20T10:00:00Z", 2 } }) |week| for ([_]struct { EngineName, []const u8, u64 }{ .{ .crane, "83955295f67", 1 }, .{ .safari, "27.2", 3 } }) |e| {
        for (three) |c| {
            // Safari does not finish the last test.
            if (e[0] == .safari and std.mem.eql(u8, c[0], "query.c")) continue;
            const times = week[2] * e[2];
            try recs.append(a, try rec(a, .{ .round = week[0], .time = week[1], .host = mac_host, .name = e[0], .version = e[1], .workload = c[0], .ms = c[1] * @as(f64, @floatFromInt(times)), .instr = 2 * c[2] * times, .cycles = 2 * c[3] * times, .steady = c[4] * times, .peak = c[4] * times }));
        }
    };
    const safari = try report.build(a, recs.items);
    const text = try textOf(a, try sectionOf((try render(a, .{ .linux = &linux, .safari = &safari }, .{})).index_html, "safari"));
    try expectSays(text, "Safari runs only on macOS, so it is measured on a Mac once a week: December 20, 2026, Safari 27.2 beside that day’s Crane ( 83955295f67 ) on an Apple M4 Pro.");
    try expectSays(text, "Wall time 2 tests Crane 10.00 s Safari 30.00 s Memory used middle of 2 pages Crane 40.0 MB Safari 120 MB Instructions 2 tests Crane 6.00 billion Safari 18.0 billion CPU cycles 2 tests Crane 2.40 billion Safari 7.20 billion");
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

test "the sections in their order, and how it is measured: the runs in words, the machine by its processor and never by its name or a path on it" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const linux = try changesRound(a, "1515aaaaaaa");
    var week: std.ArrayList(journal.Record) = .empty;
    for ([_]EngineName{ .crane, .safari }) |e| try week.append(a, try rec(a, .{ .round = 1, .name = e, .host = mac_host }));
    const safari = try report.build(a, week.items);
    const page = (try render(a, .{ .linux = &linux, .safari = &safari }, .{})).index_html;
    var last: usize = 0;
    inline for (.{ "headline", "kinds", "progress", "behind", "round", "this-round", "safari", "method" }) |id| {
        const at = std.mem.indexOf(u8, page, "<section id=\"" ++ id ++ "\"") orelse return error.NoSuchSection;
        try testing.expect(at > last);
        last = at;
    }
    const method = try textOf(a, try sectionOf(page, "method"));
    try expectSays(method, "Each browser runs every test three times on one idle machine: AMD RYZEN AI MAX+ 395 w/ Radeon 8060S, 32 cores, Ubuntu 26.04.1 LTS (Linux 7.0.0-44-generic). A bar shows the middle run.");
    try expectSays(method, "add up the tests that both browsers finished.");
    try expectSays(method, "Chrome runs with --no-sandbox , because the machine lets no other program make the namespaces that its sandbox needs.");
    // Behind the last summary, what each engine is and how it was started.
    try expectSays(method, "Chrome 160.0.8195.19 stable --headless=new --no-sandbox");
    for ([_][]const u8{ "srvq", "/b/x", "/home/" }) |private| try testing.expect(!has(page, private));
}

test "the page's own sentences are few and short: one line over each chart, no text that stands for a number" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const m = try report.build(a, (try fiveBrowsers(a, 26, "2026-12-23T18:50:00Z")).items);
    const page = (try render(a, .{ .linux = &m }, .{})).index_html;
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
    // One in each panel of the four sections, one under the rounds and one under the method.
    try testing.expectEqual(@as(usize, 4 * 4 + 2), captions);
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
