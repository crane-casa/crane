//! What one launch of one engine on one page produced: the page's marks,
//! each with the reading of the engine's process set taken when it arrived,
//! turned into journal records. Engine-free, so its rules are tested with
//! made-up marks and readings (the runner feeds it real ones).
//!
//! The harness's marks (tests/perf/harness.js):
//!   loaded  the page's load event; `load_ms` from its time origin
//!   begin   a timed workload's samples start
//!   end     ... and end: `ops` per sample, `wall_ms` per sample, and
//!           `warmup`: the untimed runs before the begin mark and their
//!           time (`runs`, `ms`), held to the run's floor (`warmup_min_runs`,
//!           `warmup_min_ms`: a row whose page fell short fails, naming both)
//!   step    a chain's document loaded: `step`, `load_ms`
//!   error   a workload threw (`unsupported`: it needs what the engine lacks)
//!   log     a line for the run's log
//!   done    the page has finished
//!   collected  a memory-only pass run with --collected (a lane's cost
//!           pair): after a workload's settled mark the page asked for a
//!           full collection (`gc`: how, as for before) and stayed idle for
//!           the settle time again; the reading is what the workload keeps
//!           once its garbage is gone (`footprint_collected`, cost.zig)
//!   before  a retained page's objects are about to be made: the reading is
//!           the footprint before them (`gc`: the collection the page asked
//!           for first - "TestUtils.gc", "gc" or "none"; `js_heap`: the JS
//!           heap the engine told the page, when it does)
//!   after   ... and have been made and kept: `ops` of them, `wall_ms` the
//!           one sample of making them, `gc` and `js_heap` as for before
//!   mcp     an `mcp` page's run (GitHub #557): the runner calls MCP tool
//!           `tool` with `arguments` `ops` times before it answers - never
//!           a reading, and never this collector's (runner.zig `Live.onMcp`;
//!           a failure comes back as `mcpFailed`)
//! A timed record's CPU, instructions and cycles are the process set's between its
//! begin and end readings; its memory, the footprints at both and the peak
//! the 50 ms sampler saw between them - and, where the host keeps one, the
//! kernel's high-water mark over the same span (`footprint_peak_hw`: the
//! runner starts each process's interval again at the begin mark and sets
//! `hw_armed`; [ruling tools3-2]).

const std = @import("std");
const Allocator = std.mem.Allocator;
const journal = @import("journal.zig");
const suite = @import("suite.zig");
const proc = @import("proc.zig");

pub const Mark = struct {
    token: []const u8 = "",
    type: []const u8,
    workload: []const u8 = "",
    ops: u64 = 0,
    wall_ms: []const f64 = &.{},
    load_ms: ?f64 = null,
    step: u32 = 0,
    message: []const u8 = "",
    unsupported: bool = false,
    /// before, after: the collection the page asked for before the reading.
    gc: []const u8 = "",
    /// before, after: the engine's JS heap as the page read it, bytes.
    js_heap: ?f64 = null,
    /// end: the warm-up the page ran before its begin mark (harness.js:
    /// `runs` untimed runs, `ms` from the first's start to the last's end).
    warmup: ?MarkWarmup = null,
    /// end: the page ran each run as a task of its own and emptied its loop
    /// before both marks (`journal.Record.own_tasks`).
    own_tasks: ?bool = null,
    /// mcp (an `mcp` page's run, harness.js `perf.mcp`): the MCP tool the
    /// runner calls `ops` times, and its arguments, a JSON object's text.
    tool: []const u8 = "",
    arguments: []const u8 = "",
};

pub const MarkWarmup = struct {
    runs: u32 = 0,
    ms: f64 = 0,
};

/// Whether a before or after mark's page could ask the engine for a full
/// collection (`TestUtils.gc()`, or `gc()` where the engine exposes it).
pub fn forcedGc(gc: []const u8) bool {
    return gc.len > 0 and !std.mem.eql(u8, gc, "none");
}

pub fn parseMark(arena: Allocator, body: []const u8) !Mark {
    return std.json.parseFromSliceLeaky(Mark, arena, body, .{ .ignore_unknown_fields = true });
}

/// The fields every record of a launch shares.
pub const Base = struct {
    round: u32,
    time: []const u8,
    host: journal.Host,
    engine: journal.Engine,
    page: []const u8,
    run: u32,
};

/// How a launch ended, for the workloads it left without a record.
pub const Ending = union(enum) {
    /// The page said done.
    done,
    /// The time ran out.
    timeout: u32,
    /// The engine's process ended first (its exit, as text).
    exited: []const u8,
    /// The engine could not be driven to the page (the protocol's error).
    driver: []const u8,
    /// The runner was told to stop.
    stopped,
};

const Pending = struct {
    workload: []const u8,
    begin: proc.Reading,
    footprint_start: u64,
    peak: u64,
    /// The same of `Reading.held`; null when the begin mark's did not say.
    held_peak: ?u64,
    /// The set's high-water interval was started again at this begin mark:
    /// the end reading's `peakInterval` is this workload's.
    hw: bool = false,
};

/// 0 in a record whose launch could not count the thread that runs the page: its two figures are not there.
pub const main_thread_counted = "main_thread_counted";
/// In a record whose instructions and cycles are only a part of what the launch retired: the part of its threads' time on a CPU that was counted
/// (`proc.Delta.countedShare`), where it is under `proc.whole_count`.
pub const counted_share = "counted_share";

/// What a launch's records do not know, as a line for whoever reads the run: null when they know everything.
pub fn uncounted(arena: Allocator, records: []const journal.Record) Allocator.Error!?[]const u8 {
    var no_main: usize = 0;
    var least: f64 = 1;
    var parts: usize = 0;
    for (records) |r| for (r.counters) |c| {
        if (std.mem.eql(u8, c.name, main_thread_counted) and c.value == 0) no_main += 1;
        if (std.mem.eql(u8, c.name, counted_share)) {
            parts += 1;
            least = @min(least, c.value);
        }
    };
    if (no_main == 0 and parts == 0) return null;
    var out: std.ArrayList(u8) = .empty;
    if (no_main > 0) try out.print(arena, "NOT COUNTED: the page's thread in {d} of {d} records", .{ no_main, records.len });
    if (parts > 0) try out.print(arena, "{s}COUNTED IN PART: {d} of {d} records, the least {d:.0} % of the time on a CPU", .{ if (no_main > 0) "; " else "", parts, records.len, least * 100 });
    try out.appendSlice(arena, " (no hardware counter was free: does something else count here?)");
    return out.items;
}

/// A record's named counters from a launch's counts (#692; lane icount1's
/// main thread before it): the main thread's instructions where it was
/// counted, and where the launch has its own counters (Linux) - the main
/// thread's cycles, the branch and level-1 data cache misses, the OS's
/// waiting figures (the time on a CPU, context switches, page faults, user
/// and system CPU apart) and the share of their enabled time the hardware
/// counters ran (1: none multiplexed). A host without them (macOS) writes
/// none, so its lines are what they were.
pub fn launchCounters(arena: Allocator, d: proc.Delta) Allocator.Error![]const journal.Counter {
    var out: std.ArrayList(journal.Counter) = .empty;
    const f = struct {
        fn of(v: u64) f64 {
            return @floatFromInt(v);
        }
    }.of;
    // A thread that no counter counted has no figures, and least of all a 0 (GitHub #2212).
    if (d.main_uncounted) {
        try out.append(arena, .{ .name = main_thread_counted, .value = 0 });
    } else if (d.main_instructions > 0) try out.append(arena, .{ .name = "main_thread_instructions", .value = f(d.main_instructions) });
    if (d.counted) {
        if (!d.main_uncounted) try out.append(arena, .{ .name = "main_thread_cycles", .value = f(d.main_cycles) });
        if (d.countedShare()) |share| if (share < proc.whole_count) try out.append(arena, .{ .name = counted_share, .value = @round(share * 1e4) / 1e4 });
        try out.appendSlice(arena, &.{
            // 1: the main_thread_* counters are the page's thread's (Crane's
            // Browser thread), 0: the process's first thread's (a browser).
            .{ .name = "page_thread", .value = if (d.page_thread) 1 else 0 },
            .{ .name = "branch_misses", .value = f(d.branch_misses) },
            .{ .name = "l1d_misses", .value = f(d.l1d_misses) },
            .{ .name = "task_clock_ms", .value = journal.roundUs(f(d.task_clock_ns) / 1e6) },
            .{ .name = "page_faults", .value = f(d.page_faults) },
            .{ .name = "user_ms", .value = journal.roundUs(f(d.user_ns) / 1e6) },
            .{ .name = "system_ms", .value = journal.roundUs(f(d.system_ns) / 1e6) },
        });
        // Named by where it came from: the launch's own counter, or /proc's
        // live threads where the host refused the kernel event. Left out when
        // a thread that ended made /proc's sum fall: 0 would say that no
        // thread left a CPU.
        if (d.context_switches) |n| try out.append(arena, .{ .name = if (d.context_switches_counted) "context_switches" else "context_switches_proc", .value = f(n) });
        if (d.hw_enabled_ns > 0) try out.append(arena, .{ .name = "pmu_running_share", .value = @round(f(d.hw_running_ns) / f(d.hw_enabled_ns) * 1e4) / 1e4 });
    }
    return out.items;
}

pub const Collector = struct {
    arena: Allocator,
    base: Base,
    page: suite.Page,
    records: std.ArrayList(journal.Record) = .empty,
    log: std.ArrayList(u8) = .empty,
    /// Launch to the page's load mark (the first, for a chain).
    launch_ms: ?f64 = null,
    loaded_reading: ?proc.Reading = null,
    done: bool = false,
    /// How many load marks came (an instances row waits for each).
    loads: usize = 0,
    pending: ?*Pending = null,
    /// The most the sampler saw over the whole launch.
    peak_run: u64 = 0,
    /// The same of the most the set can hold (`Reading.held`).
    held_run: u64 = 0,
    chain_wall: std.ArrayList(f64) = .empty,
    chain_series: std.ArrayList(u64) = .empty,
    /// A chain's readings at its first step mark and at its latest (#692).
    chain_first: ?*proc.Reading = null,
    chain_last: ?*proc.Reading = null,
    /// Workloads the page reported an error for: name -> (message, unsupported).
    failed: std.StringArrayHashMapUnmanaged(Failure) = .empty,
    /// An `mcp` page's workloads whose MCP calls failed (runner.zig
    /// `Live.onMcp`): name -> why. Its timed record, at the end mark, is an
    /// error saying so: the instructions it read are not the tool's.
    mcp_failures: std.StringArrayHashMapUnmanaged([]const u8) = .empty,
    /// A retained page's before mark, until its after mark.
    before: ?Before = null,
    /// The reading of the page's last collected mark, while no workload has
    /// begun since: the page's own row is then read after a collection too.
    last_collected: ?u64 = null,
    /// Set by the runner for the begin mark it hands over when it started
    /// every process's high-water interval again right after that mark's
    /// reading (proc.resetPeak).
    hw_armed: bool = false,
    /// The warm-up floor the run asked a timed page for (the URL's `warmup`
    /// and `warmup_ms`: runner.zig `warmupFloorFor`); 0 and 0 for any other
    /// page. A timed row whose page did not honour it fails, naming both.
    warmup_min_runs: u32 = 0,
    warmup_min_ms: u32 = 0,

    const Before = struct { gc: []const u8, js_heap: ?f64 };

    const Failure = struct { message: []const u8, unsupported: bool };

    fn record(self: *Collector, workload: []const u8, kind: journal.Kind) journal.Record {
        return .{
            .format = journal.format_name,
            .round = self.base.round,
            .time = self.base.time,
            .host = self.base.host,
            .engine = self.base.engine,
            .page = self.base.page,
            .workload = workload,
            .kind = kind,
            .run = self.base.run,
            .status = .ok,
            .launch_ms = self.launch_ms,
        };
    }

    /// What the sampler read between two marks.
    pub fn noteSample(self: *Collector, reading: *const proc.Reading) void {
        self.notePeak(reading.footprint());
        const held = reading.held() orelse return;
        self.held_run = @max(self.held_run, held);
        if (self.pending) |p| if (p.held_peak) |*peak| {
            peak.* = @max(peak.*, held);
        };
    }

    /// The most the set can hold (journal.zig `Held`), at a workload's end or
    /// a page's done mark and over the span `peak` was gathered in; null when
    /// the host does not say.
    fn heldOf(reading: *const proc.Reading, peak: ?u64, footprint_peak: u64) ?journal.Held {
        const end = reading.held() orelse return null;
        return .{ .end = end, .peak = @max(peak orelse return null, @max(end, footprint_peak)) };
    }

    /// A footprint the sampler read.
    pub fn notePeak(self: *Collector, footprint: u64) void {
        if (footprint > self.peak_run) self.peak_run = footprint;
        if (self.pending) |p| if (footprint > p.peak) {
            p.peak = footprint;
        };
    }

    fn listed(self: *const Collector, workload: []const u8) bool {
        for (self.page.workloads) |w| if (std.mem.eql(u8, w, workload)) return true;
        return false;
    }

    fn hasRecord(self: *const Collector, workload: []const u8) bool {
        for (self.records.items) |r| if (std.mem.eql(u8, r.workload, workload)) return true;
        return false;
    }

    /// One mark, `at_ms` after launch, with the reading taken when it came.
    pub fn onMark(self: *Collector, mark: Mark, at_ms: f64, reading: *const proc.Reading) !void {
        const footprint = reading.footprint();
        self.noteSample(reading);
        const t = mark.type;
        if (std.mem.eql(u8, t, "loaded")) {
            self.loads += 1;
            if (self.launch_ms == null) {
                self.launch_ms = at_ms;
                self.loaded_reading = reading.*;
            }
        } else if (std.mem.eql(u8, t, "begin")) {
            self.last_collected = null;
            if (!self.listed(mark.workload)) return self.note("begin of an unlisted workload: {s}", .{mark.workload});
            const p = try self.arena.create(Pending);
            p.* = .{ .workload = try self.arena.dupe(u8, mark.workload), .begin = reading.*, .footprint_start = footprint, .peak = footprint, .held_peak = reading.held(), .hw = self.hw_armed };
            self.hw_armed = false;
            self.pending = p;
        } else if (std.mem.eql(u8, t, "end")) {
            const p = self.pending orelse return self.note("end without begin: {s}", .{mark.workload});
            if (!std.mem.eql(u8, p.workload, mark.workload)) return self.note("end of {s} while {s} ran", .{ mark.workload, p.workload });
            self.pending = null;
            const delta = reading.since(&p.begin);
            var r = self.record(p.workload, .timed);
            r.ops = mark.ops;
            r.wall_ms = try self.arena.dupe(f64, mark.wall_ms);
            try self.setCounts(&r, delta);
            if (mark.warmup) |wu| r.warmup = .{
                .min_runs = self.warmup_min_runs,
                .min_ms = @floatFromInt(self.warmup_min_ms),
                .runs = wu.runs,
                .ms = wu.ms,
            };
            r.own_tasks = mark.own_tasks;
            const sampled = @max(p.peak, @max(footprint, p.footprint_start));
            const marked = if (p.hw) highWater(reading.peakInterval(), sampled) else null;
            r.memory = .{
                .footprint_start = p.footprint_start,
                .footprint_end = footprint,
                .footprint_peak = sampled,
                .resident_end = reading.resident(),
                .processes = @intCast(reading.count),
                .footprint_peak_hw = marked,
                .held = heldOf(reading, p.held_peak, marked orelse sampled),
            };
            if (r.wall_ms.len == 0 or r.ops == 0) {
                r.status = .@"error";
                r.message = "the end mark carried no samples";
            } else if (self.mcp_failures.get(p.workload)) |failure| {
                r.status = .@"error";
                r.message = failure;
            } else if (try self.warmupShortfall(p.workload, mark.warmup)) |why_not| {
                // Timed before the clock was up, or by a harness that knows
                // no floor: not a sample of the method the run asked for.
                r.status = .@"error";
                r.message = why_not;
                r.warmup = null;
            }
            try self.records.append(self.arena, r);
        } else if (std.mem.eql(u8, t, "before")) {
            if (self.page.kind != .retained or !self.listed(mark.workload)) return self.note("before of a workload that is not this retained page's: {s}", .{mark.workload});
            const p = try self.arena.create(Pending);
            p.* = .{ .workload = try self.arena.dupe(u8, mark.workload), .begin = reading.*, .footprint_start = footprint, .peak = footprint, .held_peak = reading.held() };
            self.pending = p;
            self.before = .{ .gc = try self.arena.dupe(u8, mark.gc), .js_heap = mark.js_heap };
        } else if (std.mem.eql(u8, t, "after")) {
            const p = self.pending orelse return self.note("after without before: {s}", .{mark.workload});
            const b = self.before orelse return self.note("after without before: {s}", .{mark.workload});
            if (!std.mem.eql(u8, p.workload, mark.workload)) return self.note("after of {s} while {s} ran", .{ mark.workload, p.workload });
            self.pending = null;
            self.before = null;
            var r = self.record(p.workload, .retained);
            r.ops = mark.ops;
            r.wall_ms = try self.arena.dupe(f64, mark.wall_ms);
            r.memory = .{
                .footprint_start = p.footprint_start,
                .footprint_end = footprint,
                .footprint_peak = @max(p.peak, @max(footprint, p.footprint_start)),
                .resident_end = reading.resident(),
                .processes = @intCast(reading.count),
            };
            // Both readings came after a collection only if the page could
            // ask for one both times.
            var counters: std.ArrayList(journal.Counter) = .empty;
            try counters.append(self.arena, .{ .name = "forced_gc", .value = if (forcedGc(b.gc) and forcedGc(mark.gc)) 1 else 0 });
            // The idle time before each reading (the suite's, on the page's URL).
            try counters.append(self.arena, .{ .name = "settle_ms", .value = @floatFromInt(self.page.settle_ms) });
            if (b.js_heap) |before_heap| if (mark.js_heap) |after_heap| {
                try counters.append(self.arena, .{ .name = "js_heap_before", .value = before_heap });
                try counters.append(self.arena, .{ .name = "js_heap_after", .value = after_heap });
            };
            r.counters = counters.items;
            if (r.wall_ms.len != 1 or r.ops == 0) {
                r.status = .@"error";
                r.message = "the after mark carried no count or no sample";
            }
            try self.records.append(self.arena, r);
        } else if (std.mem.eql(u8, t, "step")) {
            if (self.launch_ms == null) self.launch_ms = at_ms;
            // A chain is counted from its first document's step mark to its
            // last's (#692): the loads after the first, each a navigation,
            // its parse, its scripts and its load event - never the
            // engine's start-up, which has its own row.
            if (self.chain_first == null) {
                const first = try self.arena.create(proc.Reading);
                first.* = reading.*;
                self.chain_first = first;
            } else {
                const last = self.chain_last orelse try self.arena.create(proc.Reading);
                last.* = reading.*;
                self.chain_last = last;
            }
            try self.chain_wall.append(self.arena, mark.load_ms orelse 0);
            try self.chain_series.append(self.arena, footprint);
        } else if (std.mem.eql(u8, t, "error")) {
            if (self.pending) |p| if (std.mem.eql(u8, p.workload, mark.workload)) {
                self.pending = null;
            };
            try self.failed.put(self.arena, try self.arena.dupe(u8, mark.workload), .{
                .message = try self.arena.dupe(u8, if (mark.message.len > 0) mark.message else "(no message)"),
                .unsupported = mark.unsupported,
            });
        } else if (std.mem.eql(u8, t, "log")) {
            try self.note("page: {s}", .{mark.message});
        } else if (std.mem.eql(u8, t, "settled")) {
            // The last record of this workload: its steady footprint.
            var i = self.records.items.len;
            while (i > 0) {
                i -= 1;
                const r = &self.records.items[i];
                if (!std.mem.eql(u8, r.workload, mark.workload)) continue;
                if (r.memory) |*m| {
                    m.footprint_settled = footprint;
                    if (m.held) |*h| h.settled = reading.held();
                }
                break;
            }
        } else if (std.mem.eql(u8, t, "collected")) {
            // An engine whose page cannot ask for a collection read nothing
            // new: the figure is only ever one taken after a collection.
            if (!forcedGc(mark.gc)) return self.note("collected mark of {s} without a collection ({s}): not recorded", .{ mark.workload, if (mark.gc.len > 0) mark.gc else "none" });
            // The last record of this workload: what it keeps, collected.
            var i = self.records.items.len;
            while (i > 0) {
                i -= 1;
                const r = &self.records.items[i];
                if (!std.mem.eql(u8, r.workload, mark.workload)) continue;
                if (r.memory) |*m| {
                    m.footprint_collected = footprint;
                    if (m.held) |*h| h.collected = reading.held();
                    self.last_collected = footprint;
                }
                break;
            }
        } else if (std.mem.eql(u8, t, "done")) {
            self.done = true;
            if (self.page.kind == .timed) try self.pageRow(reading);
        } else {
            try self.note("unknown mark type: {s}", .{t});
        }
    }

    /// A record's counts between two readings: CPU, instructions and cycles,
    /// and where the launch counts them (Linux), its other figures as named
    /// counters (`launchCounters`).
    fn setCounts(self: *Collector, r: *journal.Record, delta: proc.Delta) !void {
        r.cpu_ms = delta.cpuMs();
        r.instructions = if (delta.instructions > 0) delta.instructions else null;
        r.cycles = if (delta.cycles > 0) delta.cycles else null;
        r.counters = try launchCounters(self.arena, delta);
    }

    /// The high-water figure: the kernel's mark, never below a footprint
    /// the runner itself read over the same span (`sampled`: the samples
    /// and the marks' readings). The mark can read a little under the begin
    /// mark's reading - the interval starts again just after that reading,
    /// and a workload that only frees after it never reaches it again
    /// (queue 81's probe, 2026-11-30: dom.getter-loop's mark 0.2-0.6% under
    /// its begin reading in every launch).
    fn highWater(mark: ?u64, sampled: u64) ?u64 {
        const m = mark orelse return null;
        return @max(m, sampled);
    }

    /// Why a timed row's warm-up falls short of the floor the run asked
    /// for, naming the row, the floor and what the page ran; null when it
    /// does not (or the run asked for no floor in time).
    fn warmupShortfall(self: *Collector, workload: []const u8, warmup: ?MarkWarmup) !?[]const u8 {
        const wu = warmup orelse {
            // A harness from before the floor in time reports none: its
            // row stands only where the run asked for no such floor.
            if (self.warmup_min_ms == 0) return null;
            return try std.fmt.allocPrint(self.arena, "{s}: the page reported no warm-up; the run asked for at least {d} runs and {d} ms", .{ workload, self.warmup_min_runs, self.warmup_min_ms });
        };
        if (wu.runs >= self.warmup_min_runs and wu.ms >= @as(f64, @floatFromInt(self.warmup_min_ms))) return null;
        return try std.fmt.allocPrint(self.arena, "{s}: the page warmed up for {d} runs in {d:.1} ms, under the floor the run asked for (at least {d} runs and {d} ms)", .{ workload, wu.runs, wu.ms, self.warmup_min_runs, self.warmup_min_ms });
    }

    /// The runner's MCP calls for `workload` failed: `failure`, in the log
    /// and on its record. The first failure is the one kept.
    pub fn mcpFailed(self: *Collector, workload: []const u8, failure: []const u8) !void {
        try self.note("mcp: {s}: {s}", .{ workload, failure });
        if (self.mcp_failures.contains(workload)) return;
        try self.mcp_failures.put(self.arena, try self.arena.dupe(u8, workload), try self.arena.dupe(u8, failure));
    }

    fn note(self: *Collector, comptime fmt: []const u8, args: anytype) !void {
        try self.log.print(self.arena, fmt ++ "\n", args);
    }

    /// The idle row (and the startup row beside it): the footprint `settled`
    /// read after the page was left alone.
    pub fn idle(self: *Collector, settled: *const proc.Reading) !void {
        const workload = self.page.workloads[0];
        const loaded = self.loaded_reading orelse return;
        var r = self.record(workload, .idle);
        const end = settled.footprint();
        self.noteSample(settled);
        const marked = highWater(settled.peakLifetime(), @max(self.peak_run, @max(end, loaded.footprint())));
        r.memory = .{
            .footprint_start = loaded.footprint(),
            .footprint_end = end,
            .footprint_peak = @max(self.peak_run, @max(end, loaded.footprint())),
            .resident_end = settled.resident(),
            .processes = @intCast(settled.count),
            // The launch's: each process's mark since it started.
            .footprint_peak_hw = marked,
            .held = heldOf(settled, self.held_run, marked orelse self.peak_run),
        };
        try self.records.append(self.arena, r);
        try self.startup(workload);
    }

    /// A timed page's own memory row, "page.<file stem>": from its load mark
    /// to its done mark (taken after the settle time, so steady), and the
    /// most the sampler saw over the launch.
    fn pageRow(self: *Collector, done: *const proc.Reading) !void {
        const loaded = self.loaded_reading orelse return;
        const stem = std.fs.path.stem(self.base.page);
        var r = self.record(try std.fmt.allocPrint(self.arena, "page.{s}", .{stem}), .idle);
        const end = done.footprint();
        const marked = highWater(done.peakLifetime(), @max(self.peak_run, @max(end, loaded.footprint())));
        r.memory = .{
            .footprint_start = loaded.footprint(),
            .footprint_end = end,
            .footprint_peak = @max(self.peak_run, @max(end, loaded.footprint())),
            .resident_end = done.resident(),
            .processes = @intCast(done.count),
            .footprint_peak_hw = marked,
            .footprint_settled = end,
            // In a collected pass the done mark follows the last workload's
            // collection with nothing run since: the page's row is collected
            // too, read at this mark like its settled figure.
            .footprint_collected = if (self.last_collected != null) end else null,
        };
        if (heldOf(done, self.held_run, marked orelse self.peak_run)) |held| {
            r.memory.?.held = .{ .end = held.end, .peak = held.peak, .settled = held.end, .collected = if (self.last_collected != null) held.end else null };
        }
        // What the whole launch retired, marks or none: where a collection
        // lands inside one row's marks in some launches and between two rows
        // in the others, this stands still (cost.zig, GitHub #783).
        if (done.launchInstructions() > 0)
            r.counters = try self.arena.dupe(journal.Counter, &.{.{ .name = journal.launch_instructions, .value = @floatFromInt(done.launchInstructions()) }});
        try self.records.append(self.arena, r);
    }

    /// "startup.<name>": launch to the page's load mark, one sample.
    fn startup(self: *Collector, workload: []const u8) !void {
        const ms = self.launch_ms orelse return;
        const dot = std.mem.indexOfScalar(u8, workload, '.').?;
        var r = self.record(try std.fmt.allocPrint(self.arena, "startup.{s}", .{workload[dot + 1 ..]}), .startup);
        r.wall_ms = try self.arena.dupe(f64, &.{ms});
        try self.records.append(self.arena, r);
    }

    /// The instances row: the footprint with 1, 2, ... k running.
    pub fn instances(self: *Collector, series: []const u64, settled: *const proc.Reading) !void {
        var r = self.record(self.page.workloads[0], .instances);
        r.series = try self.arena.dupe(u64, series);
        const end = if (series.len > 0) series[series.len - 1] else 0;
        r.memory = .{
            .footprint_start = if (series.len > 0) series[0] else 0,
            .footprint_end = end,
            .footprint_peak = @max(self.peak_run, end),
            .resident_end = settled.resident(),
            .processes = @intCast(settled.count),
        };
        try self.records.append(self.arena, r);
    }

    /// The records for every listed workload once the launch is over: what
    /// the marks made, and for each workload without one, a record that says
    /// why.
    pub fn finish(self: *Collector, ending: Ending) ![]const journal.Record {
        if (self.page.kind == .chain and self.chain_wall.items.len > 0) {
            const workload = self.page.workloads[0];
            var r = self.record(workload, .chain);
            r.wall_ms = self.chain_wall.items;
            r.series = self.chain_series.items;
            const first = self.chain_series.items[0];
            const last = self.chain_series.items[self.chain_series.items.len - 1];
            r.memory = .{
                .footprint_start = first,
                .footprint_end = last,
                .footprint_peak = @max(self.peak_run, @max(first, last)),
                .resident_end = 0,
                .processes = 0,
            };
            r.ops = 1;
            if (self.chain_first) |from| if (self.chain_last) |to| try self.setCounts(&r, to.since(from));
            if (self.chain_wall.items.len < self.page.steps) {
                r.status = statusOf(ending);
                r.message = try self.why(ending, workload);
            }
            try self.records.append(self.arena, r);
        }
        for (self.page.workloads) |w| {
            if (self.hasRecord(w)) continue;
            var r = self.record(w, switch (self.page.kind) {
                .timed => .timed,
                .chain => .chain,
                .idle => .idle,
                .instances => .instances,
                .retained => .retained,
            });
            if (self.failed.get(w)) |f| {
                r.status = if (f.unsupported) .unsupported else .@"error";
                r.message = f.message;
            } else {
                r.status = statusOf(ending);
                r.message = try self.why(ending, w);
                if (ending == .done) r.status = .@"error";
            }
            try self.records.append(self.arena, r);
        }
        return self.records.items;
    }

    fn statusOf(ending: Ending) journal.Status {
        return switch (ending) {
            .done => .@"error",
            .timeout, .stopped => .timeout,
            .exited => .crash,
            .driver => .@"error",
        };
    }

    fn why(self: *Collector, ending: Ending, workload: []const u8) ![]const u8 {
        return switch (ending) {
            .done => std.fmt.allocPrint(self.arena, "the page finished without a result for {s}", .{workload}),
            .timeout => |s| std.fmt.allocPrint(self.arena, "no result in {d} s", .{s}),
            .exited => |e| std.fmt.allocPrint(self.arena, "the engine exited before the workload ended: {s}", .{e}),
            .driver => |e| std.fmt.allocPrint(self.arena, "the engine could not be driven to the page: {s}", .{e}),
            .stopped => "the run was stopped (STOP file)",
        };
    }
};

const testing = std.testing;

fn fakeReading(pid: i32, cpu_ns: u64, footprint: u64) proc.Reading {
    var r: proc.Reading = .{};
    r.usages[0] = .{ .pid = pid, .cpu_ns = cpu_ns, .instructions = cpu_ns * 3, .cycles = cpu_ns * 4, .footprint = footprint, .resident = footprint * 2 };
    r.count = 1;
    return r;
}

const test_base: Base = .{
    .round = 0,
    .time = "2026-11-05T18:00:00Z",
    .host = .{ .name = "h", .os = "macOS", .arch = "aarch64", .cpu = "M", .cores = 8, .memory_bytes = 1 },
    .engine = .{ .name = .chrome, .version = "157", .build = "stable", .binary = "c", .binary_sha256 = "abababababababababababababababababababababababababababababababab", .flags = &.{} },
    .page = "workloads/attributes.html",
    .run = 1,
};

test "timed: begin and end make one record, with the CPU and memory between them" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var c: Collector = .{ .arena = a, .base = test_base, .page = .{ .page = "p.html", .kind = .timed, .workloads = &.{ "dom.a", "dom.b" } } };
    try c.onMark(.{ .type = "loaded", .load_ms = 20 }, 300, &fakeReading(9, 1_000_000, 100));
    try c.onMark(.{ .type = "begin", .workload = "dom.a" }, 310, &fakeReading(9, 2_000_000, 150));
    c.notePeak(400);
    try c.onMark(.{ .type = "end", .workload = "dom.a", .ops = 1000, .wall_ms = &.{ 5.0, 6.0 } }, 330, &fakeReading(9, 12_000_000, 200));
    try c.onMark(.{ .type = "error", .workload = "dom.b", .message = "TypeError: x", .unsupported = true }, 331, &fakeReading(9, 12_000_000, 200));
    try c.onMark(.{ .type = "done" }, 332, &fakeReading(9, 12_000_000, 200));
    try testing.expect(c.done);
    const records = try c.finish(.done);
    // dom.a, the page's own row (made at done), dom.b's failure.
    try testing.expectEqual(@as(usize, 3), records.len);
    try testing.expectEqualStrings("page.attributes", records[1].workload);
    const r = records[0];
    try journal.validate(r);
    try testing.expectEqualStrings("dom.a", r.workload);
    try testing.expectEqual(@as(?f64, 10), r.cpu_ms);
    try testing.expectEqual(@as(?u64, 30_000_000), r.instructions);
    try testing.expectEqual(@as(?u64, 40_000_000), r.cycles);
    try testing.expectEqual(@as(u64, 150), r.memory.?.footprint_start);
    try testing.expectEqual(@as(u64, 200), r.memory.?.footprint_end);
    try testing.expectEqual(@as(u64, 400), r.memory.?.footprint_peak);
    try testing.expectEqual(@as(?f64, 300), r.launch_ms);
    try testing.expectEqual(journal.Status.unsupported, records[2].status);
    try testing.expectEqualStrings("TypeError: x", records[2].message.?);
    try journal.validate(records[2]);
}

test "an mcp page: a workload whose MCP calls failed is an error naming why; the one beside it stands" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var c: Collector = .{ .arena = a, .base = test_base, .page = .{ .page = "workloads/dump.html", .kind = .timed, .mcp = true, .workloads = &.{ "dump.a", "dump.b" } } };
    try c.onMark(.{ .type = "loaded", .load_ms = 20 }, 300, &fakeReading(9, 1_000_000, 100));
    try c.onMark(.{ .type = "begin", .workload = "dump.a" }, 310, &fakeReading(9, 2_000_000, 150));
    try c.mcpFailed("dump.a", "get_page_markdown: Unauthorized");
    try c.mcpFailed("dump.a", "get_page_markdown: ConnectionRefused");
    try c.onMark(.{ .type = "end", .workload = "dump.a", .ops = 4, .wall_ms = &.{ 5.0, 6.0 } }, 330, &fakeReading(9, 12_000_000, 200));
    try c.onMark(.{ .type = "begin", .workload = "dump.b" }, 340, &fakeReading(9, 12_000_000, 200));
    try c.onMark(.{ .type = "end", .workload = "dump.b", .ops = 4, .wall_ms = &.{ 5.0, 6.0 } }, 350, &fakeReading(9, 22_000_000, 200));
    const records = try c.finish(.done);
    try testing.expectEqualStrings("dump.a", records[0].workload);
    try testing.expectEqual(journal.Status.@"error", records[0].status);
    // The first failure is the one kept; both are in the log.
    try testing.expectEqualStrings("get_page_markdown: Unauthorized", records[0].message.?);
    try testing.expect(std.mem.indexOf(u8, c.log.items, "mcp: dump.a: get_page_markdown: ConnectionRefused") != null);
    try testing.expectEqualStrings("dump.b", records[1].workload);
    try testing.expectEqual(journal.Status.ok, records[1].status);
    try testing.expectEqual(@as(?u64, 30_000_000), records[1].instructions);
}

test "a host that counts neither instructions nor cycles (Linux): the record leaves both out" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var c: Collector = .{ .arena = a, .base = test_base, .page = .{ .page = "p.html", .kind = .timed, .workloads = &.{"dom.a"} } };
    var begin = fakeReading(9, 2_000_000, 150);
    begin.usages[0].instructions = 0;
    begin.usages[0].cycles = 0;
    var end = fakeReading(9, 12_000_000, 200);
    end.usages[0].instructions = 0;
    end.usages[0].cycles = 0;
    try c.onMark(.{ .type = "loaded", .load_ms = 20 }, 300, &begin);
    try c.onMark(.{ .type = "begin", .workload = "dom.a" }, 310, &begin);
    try c.onMark(.{ .type = "end", .workload = "dom.a", .ops = 1000, .wall_ms = &.{5.0} }, 330, &end);
    const r = c.records.items[0];
    try testing.expectEqual(@as(?f64, 10), r.cpu_ms);
    try testing.expectEqual(@as(?u64, null), r.instructions);
    try testing.expectEqual(@as(?u64, null), r.cycles);
}

test "a host that counts through the launch's counters (Linux, lane icount1): the record carries their instructions and cycles, and the main thread's as a counter" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var c: Collector = .{ .arena = a, .base = test_base, .page = .{ .page = "p.html", .kind = .timed, .workloads = &.{"dom.a"} } };
    var begin = fakeReading(9, 2_000_000, 150);
    begin.usages[0].instructions = 0;
    begin.usages[0].cycles = 0;
    begin.counted = .{ .instructions = 1_000_000, .cycles = 2_000_000, .main_instructions = 700_000 };
    var end = fakeReading(9, 12_000_000, 200);
    end.usages[0].instructions = 0;
    end.usages[0].cycles = 0;
    end.counted = .{ .instructions = 41_000_000, .cycles = 62_000_000, .main_instructions = 30_700_000 };
    try c.onMark(.{ .type = "loaded", .load_ms = 20 }, 300, &begin);
    try c.onMark(.{ .type = "begin", .workload = "dom.a" }, 310, &begin);
    try c.onMark(.{ .type = "end", .workload = "dom.a", .ops = 1000, .wall_ms = &.{5.0} }, 330, &end);
    const r = c.records.items[0];
    try journal.validate(r);
    try testing.expectEqual(@as(?u64, 40_000_000), r.instructions);
    try testing.expectEqual(@as(?u64, 60_000_000), r.cycles);
    try testing.expectEqualStrings("main_thread_instructions", r.counters[0].name);
    try testing.expectEqual(@as(f64, 30_000_000), r.counters[0].value);
}

fn counterOf(r: journal.Record, name: []const u8) ?f64 {
    for (r.counters) |c| if (std.mem.eql(u8, c.name, name)) return c.value;
    return null;
}

/// A Linux reading: the launch's counters `counted`, and one process's
/// /proc figures.
fn linuxReading(cpu_ns: u64, user_ns: u64, faults: u64, switches: u64, counted: proc.LaunchCounts) proc.Reading {
    var r = fakeReading(9, cpu_ns, 200);
    r.usages[0].instructions = 0;
    r.usages[0].cycles = 0;
    r.usages[0].user_ns = user_ns;
    r.usages[0].system_ns = cpu_ns - user_ns;
    r.usages[0].page_faults = faults;
    r.counted = counted;
    r.counted.context_switches = switches;
    return r;
}

test "#692: a Linux timed record carries the six counters and the OS's waiting counters, every one named; the PMU's running share says no counter was multiplexed" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var c: Collector = .{ .arena = a, .base = test_base, .page = .{ .page = "p.html", .kind = .timed, .workloads = &.{"dom.a"} } };
    const begin = linuxReading(20_000_000, 15_000_000, 1000, 50, .{ .instructions = 1_000_000, .cycles = 2_000_000, .main_instructions = 700_000, .main_cycles = 1_500_000, .branch_misses = 100, .l1d_misses = 2_000, .task_clock_ns = 3_000_000, .hw_enabled_ns = 6_000, .hw_running_ns = 6_000 });
    const end = linuxReading(50_000_000, 40_000_000, 1300, 62, .{ .instructions = 41_000_000, .cycles = 62_000_000, .main_instructions = 30_700_000, .main_cycles = 51_500_000, .branch_misses = 9_100, .l1d_misses = 402_000, .task_clock_ns = 33_250_000, .hw_enabled_ns = 186_000, .hw_running_ns = 186_000 });
    try c.onMark(.{ .type = "loaded", .load_ms = 20 }, 300, &begin);
    try c.onMark(.{ .type = "begin", .workload = "dom.a" }, 310, &begin);
    try c.onMark(.{ .type = "end", .workload = "dom.a", .ops = 1000, .wall_ms = &.{5.0} }, 330, &end);
    const r = c.records.items[0];
    try journal.validate(r);
    try testing.expectEqual(@as(?u64, 40_000_000), r.instructions);
    try testing.expectEqual(@as(?u64, 60_000_000), r.cycles);
    try testing.expectEqual(@as(?f64, 30_000_000), counterOf(r, "main_thread_instructions"));
    try testing.expectEqual(@as(?f64, 50_000_000), counterOf(r, "main_thread_cycles"));
    // Not found by name here: the process's first thread's, said so.
    try testing.expectEqual(@as(?f64, 0), counterOf(r, "page_thread"));
    try testing.expectEqual(@as(?f64, 9_000), counterOf(r, "branch_misses"));
    try testing.expectEqual(@as(?f64, 400_000), counterOf(r, "l1d_misses"));
    try testing.expectEqual(@as(?f64, 30.25), counterOf(r, "task_clock_ms"));
    // /proc's, the launch counting none: named so.
    try testing.expectEqual(@as(?f64, null), counterOf(r, "context_switches"));
    try testing.expectEqual(@as(?f64, 12), counterOf(r, "context_switches_proc"));
    try testing.expectEqual(@as(?f64, 300), counterOf(r, "page_faults"));
    try testing.expectEqual(@as(?f64, 25), counterOf(r, "user_ms"));
    try testing.expectEqual(@as(?f64, 5), counterOf(r, "system_ms"));
    try testing.expectEqual(@as(?f64, 1), counterOf(r, "pmu_running_share"));
    // A multiplexed counter shows as a share under 1.
    var d = end.since(&begin);
    d.hw_running_ns = d.hw_enabled_ns * 5 / 6;
    // The launch's own switch counter: named plainly.
    var counted = d;
    counted.context_switches_counted = true;
    try testing.expect(counterOf(.{ .format = "", .round = 0, .time = "", .host = test_base.host, .engine = test_base.engine, .page = "", .workload = "", .kind = .timed, .run = 0, .status = .ok, .counters = try launchCounters(a, counted) }, "context_switches") != null);
    try testing.expectEqual(@as(?f64, 0.8333), counterOf(.{ .format = "", .round = 0, .time = "", .host = test_base.host, .engine = test_base.engine, .page = "", .workload = "", .kind = .timed, .run = 0, .status = .ok, .counters = try launchCounters(a, d) }, "pmu_running_share"));
}

test "a launch whose main thread no hardware counter was free for says so, and has no 0 for it (GitHub #2212)" {
    const counting = @import("perf_event_linux.zig");
    if (!counting.supported) return error.SkipZigTest;
    // Instructions and cycles are pinned, and a pinned counter that finds no register of the processor's counts nothing from then on. This thread
    // holds all of them but three, and what it starts has its counters too: the launch finds room for its own two, and for one of its main thread's.
    var held: [16]counting.Counter = undefined;
    var n: usize = 0;
    defer for (held[0..n]) |c| c.close();
    while (n < held.len) {
        held[n] = counting.Counter.open(.instructions, 0, true) catch return error.SkipZigTest;
        if (held[n].read() == null) {
            held[n].close();
            break;
        }
        n += 1;
    }
    if (n < 3 or n == held.len) return error.SkipZigTest;
    for (0..3) |_| {
        n -= 1;
        held[n].close();
    }

    var launch: counting.Launch = .{};
    defer launch.finish();
    // Its only thread waits until the counters are there, and then works.
    var child = try counting.spawn(&launch, testing.io, .{
        .argv = &.{ "/bin/sh", "-c", "read x; i=0; while [ $i -lt 20000 ]; do i=$((i+1)); done" },
        .stdin = .pipe,
        .stdout = .ignore,
        .stderr = .ignore,
    });
    child.stdin.?.close(testing.io);
    child.stdin = null;
    _ = try child.wait(testing.io);
    const counts = launch.counts();
    errdefer std.debug.print("the launch's counts: {any}\n", .{counts});
    try testing.expect(counts.instructions > 10_000_000);

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const before: proc.Reading = linuxReading(0, 0, 0, 0, .{});
    const after: proc.Reading = linuxReading(0, 0, 0, 0, counts);
    var said = false;
    for (try launchCounters(arena.allocator(), after.since(&before))) |c| {
        try testing.expect(!std.mem.eql(u8, c.name, "main_thread_instructions") and !std.mem.eql(u8, c.name, "main_thread_cycles"));
        if (std.mem.eql(u8, c.name, "main_thread_counted")) said = c.value == 0;
    }
    try testing.expect(said);
}

test "a record of a launch that was counted in part says which part, and the run says both in a line (GitHub #2212)" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const before = linuxReading(0, 0, 0, 0, .{ .instructions = 1, .main_instructions = 1, .main_cycles = 1, .task_clock_ns = 1_000, .whole_running_ns = 2_000, .hw_enabled_ns = 1 });
    var counts: proc.LaunchCounts = .{ .instructions = 60_001, .cycles = 90_000, .main_instructions = 40_001, .main_cycles = 50_001, .task_clock_ns = 101_000, .whole_running_ns = 202_000, .hw_enabled_ns = 9 };
    var records: [2]journal.Record = @splat(.{ .format = "", .round = 0, .time = "", .host = test_base.host, .engine = test_base.engine, .page = "", .workload = "", .kind = .timed, .run = 0, .status = .ok });
    // All of the threads' time, and all but a hundredth of it: whole.
    for ([_]u64{ 202_000, 200_000 }) |running| {
        counts.whole_running_ns = running;
        const after = linuxReading(0, 0, 0, 0, counts);
        records[0].counters = try launchCounters(arena, after.since(&before));
        try testing.expectEqual(@as(?f64, null), counterOf(records[0], counted_share));
        try testing.expectEqual(@as(?f64, 50_000), counterOf(records[0], "main_thread_cycles"));
        try testing.expectEqual(@as(?[]const u8, null), try uncounted(arena, &records));
    }
    // One thread's counters found no register for two fifths of the time.
    counts.whole_running_ns = 122_000;
    counts.main_uncounted = true;
    const after = linuxReading(0, 0, 0, 0, counts);
    records[1].counters = try launchCounters(arena, after.since(&before));
    try testing.expectEqual(@as(?f64, 0.6), counterOf(records[1], counted_share));
    try testing.expectEqual(@as(?f64, 0), counterOf(records[1], main_thread_counted));
    try testing.expectEqual(@as(?f64, null), counterOf(records[1], "main_thread_instructions"));
    try testing.expectEqualStrings("NOT COUNTED: the page's thread in 1 of 2 records; COUNTED IN PART: 1 of 2 records, the least 60 % of the time on a CPU (no hardware counter was free: does something else count here?)", (try uncounted(arena, &records)).?);
}

test "#806: a record says nothing of the context switches when a thread that ended left /proc's sum lower than it was" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var c: Collector = .{ .arena = a, .base = test_base, .page = .{ .page = "p.html", .kind = .timed, .workloads = &.{"dom.a"} } };
    try c.onMark(.{ .type = "begin", .workload = "dom.a" }, 310, &linuxReading(20_000_000, 15_000_000, 1000, 50, .{ .instructions = 1_000_000 }));
    try c.onMark(.{ .type = "end", .workload = "dom.a", .ops = 1000, .wall_ms = &.{5.0} }, 330, &linuxReading(50_000_000, 40_000_000, 1300, 31, .{ .instructions = 41_000_000 }));
    const r = c.records.items[0];
    try journal.validate(r);
    try testing.expectEqual(@as(?f64, null), counterOf(r, "context_switches_proc"));
    try testing.expectEqual(@as(?f64, null), counterOf(r, "context_switches"));
    // The figures beside it are what they are.
    try testing.expectEqual(@as(?f64, 300), counterOf(r, "page_faults"));
}

test "#692: a macOS timed record's counters are what they were - none of the launch's" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var c: Collector = .{ .arena = a, .base = test_base, .page = .{ .page = "p.html", .kind = .timed, .workloads = &.{"dom.a"} } };
    try c.onMark(.{ .type = "begin", .workload = "dom.a" }, 310, &fakeReading(9, 2_000_000, 150));
    try c.onMark(.{ .type = "end", .workload = "dom.a", .ops = 1000, .wall_ms = &.{5.0} }, 330, &fakeReading(9, 12_000_000, 200));
    try testing.expectEqual(@as(usize, 0), c.records.items[0].counters.len);
}

test "#692: a chain is counted from its first step mark to its last - the loads after the first, never the start-up" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var c: Collector = .{ .arena = a, .base = test_base, .page = .{ .page = "load/news.html", .kind = .chain, .steps = 3, .workloads = &.{"load.news"} } };
    try c.onMark(.{ .type = "step", .workload = "load.news", .step = 0, .load_ms = 40 }, 500, &linuxReading(100_000_000, 80_000_000, 5000, 40, .{ .instructions = 900_000_000, .cycles = 1_000_000_000, .main_instructions = 600_000_000, .main_cycles = 700_000_000, .task_clock_ns = 100_000_000, .hw_enabled_ns = 10, .hw_running_ns = 10 }));
    try c.onMark(.{ .type = "step", .workload = "load.news", .step = 1, .load_ms = 30 }, 550, &linuxReading(130_000_000, 100_000_000, 5600, 50, .{ .instructions = 1_000_000_000, .cycles = 1_150_000_000, .main_instructions = 670_000_000, .main_cycles = 800_000_000, .task_clock_ns = 130_000_000, .hw_enabled_ns = 20, .hw_running_ns = 20 }));
    try c.onMark(.{ .type = "step", .workload = "load.news", .step = 2, .load_ms = 31 }, 600, &linuxReading(160_000_000, 120_000_000, 6100, 61, .{ .instructions = 1_100_000_000, .cycles = 1_300_000_000, .main_instructions = 740_000_000, .main_cycles = 900_000_000, .task_clock_ns = 160_000_000, .hw_enabled_ns = 30, .hw_running_ns = 30 }));
    try c.onMark(.{ .type = "done" }, 601, &linuxReading(160_000_000, 120_000_000, 6100, 61, .{}));
    const records = try c.finish(.done);
    const r = records[0];
    try journal.validate(r);
    try testing.expectEqual(journal.Kind.chain, r.kind);
    // Steps 1 and 2: from the first step's reading to the last's.
    try testing.expectEqual(@as(?u64, 200_000_000), r.instructions);
    try testing.expectEqual(@as(?u64, 300_000_000), r.cycles);
    try testing.expectEqual(@as(?f64, 60), r.cpu_ms);
    try testing.expectEqual(@as(?f64, 140_000_000), counterOf(r, "main_thread_instructions"));
    try testing.expectEqual(@as(?f64, 60), counterOf(r, "task_clock_ms"));
    try testing.expectEqual(@as(?f64, 21), counterOf(r, "context_switches_proc"));
    try testing.expectEqual(@as(?f64, 1100), counterOf(r, "page_faults"));
    // A chain of one step has nothing counted between two marks.
    var d: Collector = .{ .arena = a, .base = test_base, .page = .{ .page = "load/news.html", .kind = .chain, .steps = 3, .workloads = &.{"load.news"} } };
    try d.onMark(.{ .type = "step", .workload = "load.news", .load_ms = 40 }, 500, &fakeReading(9, 0, 1000));
    const cut = try d.finish(.{ .timeout = 60 });
    try testing.expectEqual(@as(?u64, null), cut[0].instructions);
}

test "timed: the warm-up the page ran is recorded with the run's floor; a page that did not honour the floor fails the row, naming both" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var c: Collector = .{ .arena = a, .base = test_base, .page = .{ .page = "p.html", .kind = .timed, .workloads = &.{ "fetch.a", "fetch.b", "fetch.c" } }, .warmup_min_runs = 3, .warmup_min_ms = 200 };
    try c.onMark(.{ .type = "loaded", .load_ms = 20 }, 300, &fakeReading(9, 1_000_000, 100));
    // Honoured: 41 runs in 203.5 ms.
    try c.onMark(.{ .type = "begin", .workload = "fetch.a" }, 310, &fakeReading(9, 2_000_000, 150));
    try c.onMark(.{ .type = "end", .workload = "fetch.a", .ops = 3, .wall_ms = &.{3.2}, .warmup = .{ .runs = 41, .ms = 203.5 }, .own_tasks = true }, 330, &fakeReading(9, 12_000_000, 200));
    // Three runs, but not for 200 ms.
    try c.onMark(.{ .type = "begin", .workload = "fetch.b" }, 340, &fakeReading(9, 12_000_000, 200));
    try c.onMark(.{ .type = "end", .workload = "fetch.b", .ops = 3, .wall_ms = &.{4.1}, .warmup = .{ .runs = 3, .ms = 12.4 } }, 350, &fakeReading(9, 22_000_000, 200));
    // No warm-up reported at all: a harness older than the floor.
    try c.onMark(.{ .type = "begin", .workload = "fetch.c" }, 360, &fakeReading(9, 22_000_000, 200));
    try c.onMark(.{ .type = "end", .workload = "fetch.c", .ops = 3, .wall_ms = &.{4.0} }, 370, &fakeReading(9, 32_000_000, 200));
    const rs = c.records.items;
    try testing.expectEqual(@as(usize, 3), rs.len);
    try testing.expectEqual(journal.Status.ok, rs[0].status);
    try testing.expectEqual(journal.Warmup{ .min_runs = 3, .min_ms = 200, .runs = 41, .ms = 203.5 }, rs[0].warmup.?);
    // Whether its runs were tasks of their own is recorded as the page says it, and not at all where it does not.
    try testing.expectEqual(@as(?bool, true), rs[0].own_tasks);
    try testing.expectEqual(@as(?bool, null), rs[1].own_tasks);
    try journal.validate(rs[0]);
    try testing.expectEqual(journal.Status.@"error", rs[1].status);
    try testing.expectEqualStrings("fetch.b: the page warmed up for 3 runs in 12.4 ms, under the floor the run asked for (at least 3 runs and 200 ms)", rs[1].message.?);
    try journal.validate(rs[1]);
    try testing.expectEqual(journal.Status.@"error", rs[2].status);
    try testing.expectEqualStrings("fetch.c: the page reported no warm-up; the run asked for at least 3 runs and 200 ms", rs[2].message.?);
    try journal.validate(rs[2]);

    // A run that asked for no floor in time (`--warmup-ms=0`, perf_bench
    // check) takes a page's row with or without a warm-up.
    var plain: Collector = .{ .arena = a, .base = test_base, .page = .{ .page = "p.html", .kind = .timed, .workloads = &.{ "fetch.a", "fetch.b" } } };
    try plain.onMark(.{ .type = "begin", .workload = "fetch.a" }, 310, &fakeReading(9, 2_000_000, 150));
    try plain.onMark(.{ .type = "end", .workload = "fetch.a", .ops = 3, .wall_ms = &.{3.2} }, 330, &fakeReading(9, 12_000_000, 200));
    try plain.onMark(.{ .type = "begin", .workload = "fetch.b" }, 340, &fakeReading(9, 12_000_000, 200));
    try plain.onMark(.{ .type = "end", .workload = "fetch.b", .ops = 3, .wall_ms = &.{3.2}, .warmup = .{ .runs = 1, .ms = 3.3 } }, 350, &fakeReading(9, 22_000_000, 200));
    try testing.expectEqual(journal.Status.ok, plain.records.items[0].status);
    try testing.expectEqual(@as(?journal.Warmup, null), plain.records.items[0].warmup);
    try testing.expectEqual(journal.Warmup{ .min_runs = 0, .min_ms = 0, .runs = 1, .ms = 3.3 }, plain.records.items[1].warmup.?);
}

fn hwReading(pid: i32, footprint: u64, interval: u64, lifetime: u64) proc.Reading {
    var r = fakeReading(pid, 1, footprint);
    r.usages[0].peak_interval = interval;
    r.usages[0].peak_lifetime = lifetime;
    return r;
}

fn heldReading(pid: i32, footprint: u64, reusable: ?u64) proc.Reading {
    var r = fakeReading(pid, 1, footprint);
    r.usages[0].reusable = reusable;
    return r;
}

test "the most the processes can hold is read at every mark the footprint is read at, and its peak from every sample (GitHub #901)" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var c: Collector = .{ .arena = a, .base = test_base, .page = .{ .page = "p.html", .kind = .timed, .workloads = &.{ "dom.a", "dom.b" } } };
    try c.onMark(.{ .type = "loaded", .load_ms = 20 }, 300, &heldReading(9, 100, 10));
    try c.onMark(.{ .type = "begin", .workload = "dom.a" }, 310, &heldReading(9, 150, 0));
    // The footprint falls and the reusable pages grow: of the two samples the
    // first has the higher footprint, the second the most in all.
    c.noteSample(&heldReading(9, 400, 0));
    c.noteSample(&heldReading(9, 200, 260));
    // A sample while a process ends says nothing, and loses nothing.
    c.noteSample(&heldReading(9, 300, null));
    try c.onMark(.{ .type = "end", .workload = "dom.a", .ops = 1, .wall_ms = &.{1.0} }, 330, &heldReading(9, 200, 200));
    try c.onMark(.{ .type = "settled", .workload = "dom.a" }, 340, &heldReading(9, 180, 90));
    try c.onMark(.{ .type = "collected", .workload = "dom.a", .gc = "TestUtils.gc" }, 345, &heldReading(9, 170, 20));
    // A host that does not say at one of its marks: no figure, never a half one.
    try c.onMark(.{ .type = "begin", .workload = "dom.b" }, 350, &heldReading(9, 150, null));
    try c.onMark(.{ .type = "end", .workload = "dom.b", .ops = 1, .wall_ms = &.{1.0} }, 360, &heldReading(9, 160, 5));
    try c.onMark(.{ .type = "done" }, 370, &heldReading(9, 160, 30));
    const records = try c.finish(.done);
    const m = records[0].memory.?;
    try testing.expectEqual(@as(u64, 400), m.footprint_peak);
    try testing.expectEqual(@as(?journal.Held, .{ .end = 400, .peak = 460, .settled = 270, .collected = 190 }), m.held);
    try testing.expectEqualStrings("dom.b", records[1].workload);
    try testing.expectEqual(@as(?journal.Held, null), records[1].memory.?.held);
    // The page's own row: at the done mark, with the most of the whole launch.
    try testing.expectEqualStrings("page.attributes", records[2].workload);
    try testing.expectEqual(@as(u64, 190), records[2].memory.?.held.?.end);
    try testing.expectEqual(@as(u64, 460), records[2].memory.?.held.?.peak);
}

test "a timed page's own row carries what its whole launch retired, where the host counts it (GitHub #783)" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var c: Collector = .{ .arena = a, .base = test_base, .page = .{ .page = "p.html", .kind = .timed, .workloads = &.{"dom.a"} } };
    try c.onMark(.{ .type = "loaded", .load_ms = 20 }, 300, &fakeReading(9, 100, 100));
    try c.onMark(.{ .type = "begin", .workload = "dom.a" }, 310, &fakeReading(9, 200, 100));
    try c.onMark(.{ .type = "end", .workload = "dom.a", .ops = 1, .wall_ms = &.{1.0} }, 330, &fakeReading(9, 300, 100));
    // This one process counts its own; Linux's launch counters are added.
    var done = fakeReading(9, 400, 100);
    done.counted.instructions = 5;
    try c.onMark(.{ .type = "done" }, 340, &done);
    const records = try c.finish(.done);
    try testing.expectEqual(@as(?u64, 300), records[0].instructions);
    try testing.expectEqual(@as(usize, 0), records[0].counters.len);
    try testing.expectEqual(@as(usize, 1), records[1].counters.len);
    try testing.expectEqualStrings("launch_instructions", records[1].counters[0].name);
    try testing.expectEqual(@as(f64, 1205), records[1].counters[0].value);
    // It is no row of its own: the page's row is a memory row, as before.
    try testing.expectEqual(@as(?u64, null), records[1].instructions);
}

test "the kernel's high-water mark: a workload's when its interval started at its begin mark, the launch's on the page's row ([ruling tools3-2])" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var c: Collector = .{ .arena = a, .base = test_base, .page = .{ .page = "p.html", .kind = .timed, .workloads = &.{ "dom.a", "dom.b", "dom.c" } } };
    try c.onMark(.{ .type = "loaded", .load_ms = 20 }, 300, &hwReading(9, 100, 100, 120));
    // dom.a: the runner started the interval at its begin mark. The sampler
    // saw 400 at most; the spike between two samples reached 690.
    c.hw_armed = true;
    try c.onMark(.{ .type = "begin", .workload = "dom.a" }, 310, &hwReading(9, 150, 150, 150));
    try testing.expect(!c.hw_armed);
    c.notePeak(400);
    try c.onMark(.{ .type = "end", .workload = "dom.a", .ops = 1, .wall_ms = &.{1.0} }, 330, &hwReading(9, 200, 690, 700));
    // dom.b: not armed (the host keeps no mark, or the reset failed): none.
    // (A mark under a reading the runner took is raised to it: see dom.c
    // below.)
    try c.onMark(.{ .type = "begin", .workload = "dom.b" }, 340, &hwReading(9, 150, 690, 700));
    try c.onMark(.{ .type = "end", .workload = "dom.b", .ops = 1, .wall_ms = &.{1.0} }, 350, &hwReading(9, 160, 690, 700));
    // dom.c: begun at 300; the interval started just after that reading and
    // the workload only freed, so its mark (250) is under the begin
    // reading: the figure is never below a footprint the runner read.
    c.hw_armed = true;
    try c.onMark(.{ .type = "begin", .workload = "dom.c" }, 352, &hwReading(9, 300, 690, 700));
    try c.onMark(.{ .type = "end", .workload = "dom.c", .ops = 1, .wall_ms = &.{1.0} }, 355, &hwReading(9, 200, 250, 700));
    try c.onMark(.{ .type = "done" }, 360, &hwReading(9, 160, 690, 700));
    const records = try c.finish(.done);
    try testing.expectEqual(@as(u64, 400), records[0].memory.?.footprint_peak);
    try testing.expectEqual(@as(?u64, 690), records[0].memory.?.footprint_peak_hw);
    try testing.expectEqual(@as(?u64, null), records[1].memory.?.footprint_peak_hw);
    try testing.expectEqualStrings("dom.c", records[2].workload);
    try testing.expectEqual(@as(?u64, 300), records[2].memory.?.footprint_peak_hw);
    // The page's row: the launch's mark (each process's since it started).
    try testing.expectEqualStrings("page.attributes", records[3].workload);
    try testing.expectEqual(@as(?u64, 700), records[3].memory.?.footprint_peak_hw);
    // A host that keeps none: no figure on any row.
    var d: Collector = .{ .arena = a, .base = test_base, .page = .{ .page = "p.html", .kind = .timed, .workloads = &.{"dom.a"} } };
    try d.onMark(.{ .type = "loaded", .load_ms = 20 }, 300, &fakeReading(9, 1, 100));
    d.hw_armed = true;
    try d.onMark(.{ .type = "begin", .workload = "dom.a" }, 310, &fakeReading(9, 1, 150));
    try d.onMark(.{ .type = "end", .workload = "dom.a", .ops = 1, .wall_ms = &.{1.0} }, 330, &fakeReading(9, 1, 200));
    try d.onMark(.{ .type = "done" }, 360, &fakeReading(9, 1, 160));
    for (try d.finish(.done)) |r| try testing.expectEqual(@as(?u64, null), r.memory.?.footprint_peak_hw);
}

test "a workload the page never ended is a timeout, or a crash when the engine exited" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var c: Collector = .{ .arena = a, .base = test_base, .page = .{ .page = "p.html", .kind = .timed, .workloads = &.{"dom.a"} } };
    try c.onMark(.{ .type = "begin", .workload = "dom.a" }, 1, &fakeReading(9, 0, 1));
    const t = try c.finish(.{ .timeout = 300 });
    try testing.expectEqual(journal.Status.timeout, t[0].status);
    try testing.expectEqualStrings("no result in 300 s", t[0].message.?);
    try journal.validate(t[0]);

    var d: Collector = .{ .arena = a, .base = test_base, .page = .{ .page = "p.html", .kind = .timed, .workloads = &.{"dom.a"} } };
    const e = try d.finish(.{ .exited = "signal SEGV" });
    try testing.expectEqual(journal.Status.crash, e[0].status);
    try journal.validate(e[0]);
}

test "a chain: one wall sample and one footprint per step" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var c: Collector = .{ .arena = a, .base = test_base, .page = .{ .page = "load/news.html", .kind = .chain, .steps = 3, .workloads = &.{"load.news"} } };
    try c.onMark(.{ .type = "step", .workload = "load.news", .step = 0, .load_ms = 40 }, 500, &fakeReading(9, 0, 1000));
    try c.onMark(.{ .type = "step", .workload = "load.news", .step = 1, .load_ms = 30 }, 550, &fakeReading(9, 0, 1100));
    try c.onMark(.{ .type = "step", .workload = "load.news", .step = 2, .load_ms = 31 }, 600, &fakeReading(9, 0, 1150));
    try c.onMark(.{ .type = "done" }, 601, &fakeReading(9, 0, 1150));
    const records = try c.finish(.done);
    try testing.expectEqual(@as(usize, 1), records.len);
    try journal.validate(records[0]);
    try testing.expectEqualSlices(f64, &.{ 40, 30, 31 }, records[0].wall_ms);
    try testing.expectEqualSlices(u64, &.{ 1000, 1100, 1150 }, records[0].series);
    try testing.expectEqual(@as(?f64, 500), records[0].launch_ms);

    // A chain cut short says why, and keeps the steps it has.
    var d: Collector = .{ .arena = a, .base = test_base, .page = .{ .page = "load/news.html", .kind = .chain, .steps = 3, .workloads = &.{"load.news"} } };
    try d.onMark(.{ .type = "step", .workload = "load.news", .load_ms = 40 }, 500, &fakeReading(9, 0, 1000));
    const cut = try d.finish(.{ .timeout = 60 });
    try testing.expectEqual(journal.Status.timeout, cut[0].status);
    try testing.expectEqual(@as(usize, 1), cut[0].wall_ms.len);
}

test "idle: the settled footprint, and the startup row beside it" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var c: Collector = .{ .arena = a, .base = test_base, .page = .{ .page = "memory/idle.html", .kind = .idle, .settle_ms = 3000, .workloads = &.{"memory.idle-page"} } };
    try c.onMark(.{ .type = "loaded", .load_ms = 5 }, 250, &fakeReading(9, 0, 5000));
    c.notePeak(9000);
    try c.idle(&fakeReading(9, 0, 6000));
    const records = try c.finish(.done);
    try testing.expectEqual(@as(usize, 2), records.len);
    try testing.expectEqualStrings("memory.idle-page", records[0].workload);
    try testing.expectEqual(@as(u64, 6000), records[0].memory.?.footprint_end);
    try testing.expectEqual(@as(u64, 9000), records[0].memory.?.footprint_peak);
    try testing.expectEqualStrings("startup.idle-page", records[1].workload);
    try testing.expectEqualSlices(f64, &.{250}, records[1].wall_ms);
    for (records) |r| try journal.validate(r);
}

test "steady memory: each workload's settled footprint, and the page's own row" {
    // The integrator (2026-11-05): Crane's footprint grows within a page, so
    // round 0 measures memory per workload and per page, steady and peak.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var c: Collector = .{ .arena = a, .base = test_base, .page = .{ .page = "workloads/attributes.html", .kind = .timed, .workloads = &.{"dom.a"} } };
    try c.onMark(.{ .type = "loaded", .load_ms = 20 }, 300, &fakeReading(9, 0, 100));
    try c.onMark(.{ .type = "begin", .workload = "dom.a" }, 310, &fakeReading(9, 0, 150));
    c.notePeak(900);
    try c.onMark(.{ .type = "end", .workload = "dom.a", .ops = 10, .wall_ms = &.{1.0} }, 320, &fakeReading(9, 1_000_000, 800));
    // After the workload's teardown and the settle time: what it kept.
    try c.onMark(.{ .type = "settled", .workload = "dom.a" }, 330, &fakeReading(9, 1_000_000, 600));
    try c.onMark(.{ .type = "done" }, 340, &fakeReading(9, 1_000_000, 500));
    const records = try c.finish(.done);
    try testing.expectEqual(@as(usize, 2), records.len);
    try testing.expectEqual(@as(?u64, 600), records[0].memory.?.footprint_settled);
    try testing.expectEqual(@as(u64, 800), records[0].memory.?.footprint_end);
    try testing.expectEqual(@as(u64, 900), records[0].memory.?.footprint_peak);
    // The page's row: loaded -> done (settled), and the whole launch's peak.
    const page = records[1];
    try testing.expectEqualStrings("page.attributes", page.workload);
    try testing.expectEqual(journal.Kind.idle, page.kind);
    try testing.expectEqual(@as(u64, 100), page.memory.?.footprint_start);
    try testing.expectEqual(@as(u64, 500), page.memory.?.footprint_end);
    try testing.expectEqual(@as(?u64, 500), page.memory.?.footprint_settled);
    try testing.expectEqual(@as(u64, 900), page.memory.?.footprint_peak);
    for (records) |r| try journal.validate(r);
}

test "a collected pass: each workload's footprint after a collection, and the page's own row; no other pass has the figure" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var streams_base = test_base;
    streams_base.page = "workloads/streams.html";
    var c: Collector = .{ .arena = a, .base = streams_base, .page = .{ .page = "workloads/streams.html", .kind = .timed, .workloads = &.{ "streams.a", "streams.b" } } };
    try c.onMark(.{ .type = "loaded", .load_ms = 20 }, 300, &fakeReading(9, 0, 100));
    try c.onMark(.{ .type = "begin", .workload = "streams.a" }, 310, &fakeReading(9, 0, 150));
    try c.onMark(.{ .type = "end", .workload = "streams.a", .ops = 10, .wall_ms = &.{1.0} }, 320, &fakeReading(9, 1_000_000, 800));
    // Half a second idle: the garbage may or may not be gone yet.
    try c.onMark(.{ .type = "settled", .workload = "streams.a" }, 830, &fakeReading(9, 1_000_000, 700));
    // After the collection the page asked for: what the workload keeps.
    try c.onMark(.{ .type = "collected", .workload = "streams.a", .gc = "TestUtils.gc" }, 1400, &fakeReading(9, 1_000_000, 400));
    try c.onMark(.{ .type = "begin", .workload = "streams.b" }, 1410, &fakeReading(9, 1_000_000, 400));
    try c.onMark(.{ .type = "end", .workload = "streams.b", .ops = 10, .wall_ms = &.{1.0} }, 1420, &fakeReading(9, 2_000_000, 900));
    try c.onMark(.{ .type = "settled", .workload = "streams.b" }, 1930, &fakeReading(9, 2_000_000, 850));
    try c.onMark(.{ .type = "collected", .workload = "streams.b", .gc = "TestUtils.gc" }, 2500, &fakeReading(9, 2_000_000, 450));
    try c.onMark(.{ .type = "done" }, 2510, &fakeReading(9, 2_000_000, 455));
    const records = try c.finish(.done);
    try testing.expectEqual(@as(usize, 3), records.len);
    try testing.expectEqual(@as(?u64, 700), records[0].memory.?.footprint_settled);
    try testing.expectEqual(@as(?u64, 400), records[0].memory.?.footprint_collected);
    try testing.expectEqual(@as(?u64, 850), records[1].memory.?.footprint_settled);
    try testing.expectEqual(@as(?u64, 450), records[1].memory.?.footprint_collected);
    // The page's row, read at the done mark, right after the last collection.
    try testing.expectEqualStrings("page.streams", records[2].workload);
    try testing.expectEqual(@as(?u64, 455), records[2].memory.?.footprint_collected);
    try testing.expectEqual(@as(?u64, 455), records[2].memory.?.footprint_settled);
    for (records) |r| try journal.validate(r);

    // An engine whose page cannot ask for a collection: the mark is noted,
    // and no figure is recorded as collected.
    var d: Collector = .{ .arena = a, .base = streams_base, .page = .{ .page = "workloads/streams.html", .kind = .timed, .workloads = &.{"streams.a"} } };
    try d.onMark(.{ .type = "loaded", .load_ms = 20 }, 300, &fakeReading(9, 0, 100));
    try d.onMark(.{ .type = "begin", .workload = "streams.a" }, 310, &fakeReading(9, 0, 150));
    try d.onMark(.{ .type = "end", .workload = "streams.a", .ops = 10, .wall_ms = &.{1.0} }, 320, &fakeReading(9, 1_000_000, 800));
    try d.onMark(.{ .type = "settled", .workload = "streams.a" }, 830, &fakeReading(9, 1_000_000, 700));
    try d.onMark(.{ .type = "collected", .workload = "streams.a", .gc = "none" }, 1400, &fakeReading(9, 1_000_000, 700));
    try d.onMark(.{ .type = "done" }, 1410, &fakeReading(9, 1_000_000, 700));
    const plain = try d.finish(.done);
    try testing.expectEqual(@as(?u64, null), plain[0].memory.?.footprint_collected);
    try testing.expectEqual(@as(?u64, null), plain[1].memory.?.footprint_collected);
    try testing.expect(std.mem.indexOf(u8, d.log.items, "collected mark of streams.a without a collection (none)") != null);
}

test "retained: the footprint before and after the objects, one record, no page or startup row" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const page: suite.Page = .{ .page = "memory/elements-detached-div.html", .kind = .retained, .count = 1000, .settle_ms = 3000, .workloads = &.{"elements.detached-div"} };
    var c: Collector = .{ .arena = a, .base = test_base, .page = page };
    try c.onMark(.{ .type = "loaded", .load_ms = 20 }, 300, &fakeReading(9, 0, 40_000));
    try c.onMark(.{ .type = "before", .workload = "elements.detached-div", .gc = "gc", .js_heap = 1_000_000 }, 3_400, &fakeReading(9, 0, 50_000));
    c.notePeak(400_000);
    try c.onMark(.{ .type = "after", .workload = "elements.detached-div", .ops = 1000, .wall_ms = &.{2.5}, .gc = "gc", .js_heap = 1_100_000 }, 6_500, &fakeReading(9, 0, 330_000));
    try c.onMark(.{ .type = "done" }, 6_600, &fakeReading(9, 0, 330_000));
    try testing.expect(c.done);
    const records = try c.finish(.done);
    try testing.expectEqual(@as(usize, 1), records.len);
    const r = records[0];
    try journal.validate(r);
    try testing.expectEqual(journal.Kind.retained, r.kind);
    try testing.expectEqual(@as(u64, 1000), r.ops);
    try testing.expectEqual(@as(u64, 50_000), r.memory.?.footprint_start);
    try testing.expectEqual(@as(u64, 330_000), r.memory.?.footprint_end);
    try testing.expectEqual(@as(u64, 400_000), r.memory.?.footprint_peak);
    try testing.expectEqualSlices(f64, &.{2.5}, r.wall_ms);
    try testing.expectEqual(@as(usize, 4), r.counters.len);
    try testing.expectEqualStrings("forced_gc", r.counters[0].name);
    try testing.expectEqual(@as(f64, 1), r.counters[0].value);
    try testing.expectEqualStrings("settle_ms", r.counters[1].name);
    try testing.expectEqual(@as(f64, 3000), r.counters[1].value);
    try testing.expectEqualStrings("js_heap_before", r.counters[2].name);
    try testing.expectEqual(@as(f64, 1_000_000), r.counters[2].value);
    try testing.expectEqual(@as(f64, 1_100_000), r.counters[3].value);
}

test "retained: an engine a page cannot ask to collect, one that reports no JS heap, and a case cut short" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const page: suite.Page = .{ .page = "memory/elements-text-node.html", .kind = .retained, .count = 10, .settle_ms = 100, .workloads = &.{"elements.text-node"} };
    var c: Collector = .{ .arena = a, .base = test_base, .page = page };
    try c.onMark(.{ .type = "before", .workload = "elements.text-node", .gc = "none" }, 1, &fakeReading(9, 0, 100));
    try c.onMark(.{ .type = "after", .workload = "elements.text-node", .ops = 10, .wall_ms = &.{0.1}, .gc = "none" }, 2, &fakeReading(9, 0, 90));
    const records = try c.finish(.done);
    try testing.expectEqual(@as(usize, 1), records.len);
    try journal.validate(records[0]);
    // No collection: said so, and no JS heap figures.
    try testing.expectEqual(@as(usize, 2), records[0].counters.len);
    try testing.expectEqual(@as(f64, 0), records[0].counters[0].value);
    // A footprint that fell is recorded as read (the report says what it means).
    try testing.expectEqual(@as(u64, 90), records[0].memory.?.footprint_end);
    try testing.expectEqual(@as(u64, 100), records[0].memory.?.footprint_peak);

    // An after without its before is noted, not recorded; the case then has no result.
    var d: Collector = .{ .arena = a, .base = test_base, .page = page };
    try d.onMark(.{ .type = "after", .workload = "elements.text-node", .ops = 10, .wall_ms = &.{0.1} }, 2, &fakeReading(9, 0, 90));
    try testing.expect(std.mem.indexOf(u8, d.log.items, "after without before") != null);
    const t = try d.finish(.{ .timeout = 120 });
    try testing.expectEqual(@as(usize, 1), t.len);
    try testing.expectEqual(journal.Kind.retained, t[0].kind);
    try testing.expectEqual(journal.Status.timeout, t[0].status);
    try journal.validate(t[0]);

    // A before mark on a page that is not a retained one is noted and ignored.
    var e: Collector = .{ .arena = a, .base = test_base, .page = .{ .page = "p.html", .kind = .timed, .workloads = &.{"dom.a"} } };
    try e.onMark(.{ .type = "before", .workload = "dom.a" }, 1, &fakeReading(9, 0, 1));
    try testing.expect(e.pending == null);
}

test "marks: a JSON body, unknown fields ignored" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const m = try parseMark(arena.allocator(), "{\"token\":\"t\",\"type\":\"end\",\"workload\":\"dom.a\",\"ops\":5,\"wall_ms\":[1.5,2],\"ua\":\"x\"}");
    try testing.expectEqualStrings("end", m.type);
    try testing.expectEqual(@as(u64, 5), m.ops);
    try testing.expectEqualSlices(f64, &.{ 1.5, 2 }, m.wall_ms);
}
