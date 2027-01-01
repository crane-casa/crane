//! What an agent is told of a trace that it has recorded (tools/performance.zig; GitHub #415). A trace is some thousands of records to look at in a
//! performance viewer; an agent reads text. So this has the questions that one has of a slow page answered: how each load went, what the page's thread
//! was busy with, which tasks held it up, which functions took the time, which layouts a script has forced, what was slow to come.
//!
//! chrome-devtools-mcp has Chrome's DevTools make its text (insights of its trace engine, which are of what is painted for the most part). The headings,
//! the "insight sets" - a part of the trace for each navigation - and that one asks for an insight by its name are as there
//! (src/processors/PerformanceTrace.ts at chrome-devtools-mcp-v1.17.0, BSD-3-Clause; THIRD_PARTY_NOTICES.md); what an insight says is Crane's own. `DocumentLatency` and `ForcedReflow` answer
//! what those of the same names do there. INP and CLS are not there: nobody uses the page, and Crane does not follow where its boxes go.

const std = @import("std");
const sorting = @import("sorting");

const Allocator = std.mem.Allocator;

/// A longer task holds up what the page's user does (Long Tasks API: 50 ms).
const long_task_us = 50 * std.time.us_per_ms;
/// How long a document may take to begin to come (Lighthouse's audit of the same name).
const slow_response_us = 600 * std.time.us_per_ms;
const most_rows = 20;

/// What the time of the page's thread has gone to.
const Work = enum {
    script,
    style,
    layout,
    parse,
    collection,
    other,

    fn words(self: Work) []const u8 {
        return switch (self) {
            .script => "scripts",
            .style => "styles",
            .layout => "layout",
            .parse => "parsing HTML",
            .collection => "garbage collection",
            .other => "other",
        };
    }
};

const Kind = enum {
    RunTask,
    EvaluateScript,
    @"v8.evaluateModule",
    @"v8.compile",
    @"v8.compileModule",
    FunctionCall,
    TimerFire,
    FireAnimationFrame,
    FireIdleCallback,
    EventDispatch,
    UpdateLayoutTree,
    Layout,
    ParseHTML,
    CommitLoad,
    MinorGC,
    MajorGC,

    fn work(self: Kind) Work {
        return switch (self) {
            .RunTask, .CommitLoad => .other,
            .UpdateLayoutTree => .style,
            .Layout => .layout,
            .ParseHTML => .parse,
            .MinorGC, .MajorGC => .collection,
            else => .script,
        };
    }
};

const Span = struct {
    from: i64,
    until: i64,
    kind: Kind,
    /// Of what it is, where the record says it: an address, a function, an event's type.
    what: []const u8 = "",
    /// What of it no span inside it has.
    own: i64 = 0,
    /// The task that it is in, or itself: a place among the spans.
    task: u32 = 0,
    /// The innermost script around it, as a place among the spans plus one. 0: none.
    script: u32 = 0,

    fn isBefore(_: void, a: Span, b: Span) bool {
        return if (a.from != b.from) a.from < b.from else a.until > b.until;
    }
};

const Request = struct {
    url: []const u8,
    type: []const u8 = "",
    priority: []const u8 = "",
    sent: i64,
    /// Null: it has not come to that.
    responded: ?i64 = null,
    ended: ?i64 = null,
    status: i64 = 0,
    size: f64 = 0,
    redirects: u32 = 0,
    from_cache: bool = false,
    failed: bool = false,
    /// Of the page itself, and not of a frame in it or of another tab.
    is_document: bool = false,

    fn took(self: *const Request) i64 {
        return (self.ended orelse self.responded orelse self.sent) - self.sent;
    }

    fn isLonger(_: void, a: Request, b: Request) bool {
        return a.took() > b.took();
    }
};

const Function = struct {
    name: []const u8,
    url: []const u8,
    /// From 1; 0 where nobody knows.
    line: i64,

    pub fn format(self: Function, out: *std.Io.Writer) std.Io.Writer.Error!void {
        try out.print("{s}()", .{if (self.name.len == 0) "(anonymous)" else self.name});
        if (self.url.len != 0) try out.print(" {s}:{d}", .{ self.url, self.line });
    }
};
const Sample = struct { from: i64, until: i64, function: u32 };

/// A part of the trace: from one navigation of the page to the next, or before the first.
const Set = struct {
    id: []const u8,
    url: []const u8,
    from: i64,
    until: i64,
    content_loaded: ?i64 = null,
    /// The first text or picture of the page was seen.
    painted: ?i64 = null,
    largest_painted: ?i64 = null,
    loaded: ?i64 = null,

    fn has(self: *const Set, at: i64) bool {
        return at >= self.from and at < self.until;
    }

    /// What was at work as the page went is of the page that came: the task that a navigation ends in shows it.
    fn hasEnd(self: *const Set, span: *const Span) bool {
        return self.has(@max(span.from, span.until - 1));
    }
};

/// What an agent can ask for by name.
const Insight = enum {
    DocumentLatency,
    MainThread,
    LongTasks,
    Functions,
    ForcedReflow,
    Requests,

    fn words(self: Insight) []const u8 {
        return switch (self) {
            .DocumentLatency => "how long the page's document took to come",
            .MainThread => "what the page's thread was busy with",
            .LongTasks => "the tasks of more than 50 ms, with what was in them",
            .Functions => "the functions that took the most time by themselves",
            .ForcedReflow => "the styles and layouts that a script had made in its middle",
            .Requests => "the requests that took the longest",
        };
    }
};

/// A page: its main frame's id, and where it is.
pub const Page = struct { frame: []const u8, url: []const u8 };

pub const Throttling = struct { cpu: f64 = 1, network: ?[]const u8 = null };

pub const Report = struct {
    /// All that it holds.
    arena: std.heap.ArenaAllocator,
    url: []const u8 = "",
    first: i64 = 0,
    last: i64 = 0,
    throttling: Throttling = .{},
    sets: []const Set = &.{},
    /// Of the page's thread, in the order in which they began, the outer one first.
    spans: []const Span = &.{},
    requests: []const Request = &.{},
    functions: []const Function = &.{},
    samples: []const Sample = &.{},
    is_whole: bool = true,

    /// Of a trace as `Tracing` gives it, which is not kept. error.NoTrace: it is none, or has nothing of a page.
    /// `page`: whose it is; other tabs may be on the same thread.
    pub fn of(allocator: Allocator, trace: []const u8, page: Page, throttling: Throttling) error{ OutOfMemory, NoTrace }!Report {
        var self: Report = .{ .arena = .init(allocator) };
        errdefer self.arena.deinit();
        const arena = self.arena.allocator();
        self.url = try arena.dupe(u8, page.url);
        self.throttling = .{ .cpu = throttling.cpu, .network = if (throttling.network) |its| try arena.dupe(u8, its) else null };
        var reader: Reader = .{ .page = page.frame, .arena = arena, .scratch = .init(allocator) };
        defer reader.deinit(allocator);
        try reader.read(allocator, trace);
        try reader.finish(&self);
        return self;
    }

    pub fn deinit(self: *Report) void {
        self.arena.deinit();
    }

    /// The whole of it for an agent, a line of `out` each.
    pub fn summary(self: *const Report, arena: Allocator, out: *std.Io.Writer) !void {
        try out.print("## Summary of Performance trace findings:\nURL: {s}\nTrace bounds: {{min: {d}µs, max: {d}µs}}\nCPU throttling: ", .{ self.url, self.first, self.last });
        if (self.throttling.cpu > 1) try out.print("{d}x", .{self.throttling.cpu}) else try out.writeAll("none");
        try out.print("\nNetwork throttling: {s}\n", .{self.throttling.network orelse "none"});
        if (!self.is_whole) try out.writeAll("Some records are lost: the trace was as large as it may be, or a page's process ended.\n");
        try out.writeAll(
            \\
            \\# Available insight sets
            \\
            \\The following is a list of insight sets. An insight set covers a specific part of the trace, split by navigations. performance_analyze_insight has more of each insight, by the id of its set and its name. INP and CLS are not in it: nobody uses the page, and Crane does not follow where its boxes go.
            \\
        );
        for (self.sets) |*set| {
            try out.print("\n## insight set id: {s}\n\nURL: {s}\nBounds: {{min: {d}µs, max: {d}µs}}\nMetrics (lab / observed):\n", .{ set.id, set.url, set.from, set.until });
            const document = self.documentOf(set);
            if (document) |its| if (its.responded) |at| try out.print("  - TTFB: {f}\n", .{ms(at - set.from)});
            if (set.painted) |at| try out.print("  - First contentful paint: {f}\n", .{ms(at - set.from)});
            if (set.largest_painted) |at| try out.print("  - Largest contentful paint: {f}\n", .{ms(at - set.from)});
            if (set.content_loaded) |at| try out.print("  - DOMContentLoaded: {f}\n", .{ms(at - set.from)});
            if (set.loaded) |at| try out.print("  - Load: {f}\n", .{ms(at - set.from)});
            if (document == null and set.content_loaded == null and set.loaded == null) try out.writeAll("  - none: no page was loaded in it\n");
            try out.writeAll("Available insights:\n");
            for (std.enums.values(Insight)) |one| {
                const says = try self.inShort(arena, set, one) orelse continue;
                try out.print("  - insight name: {t}\n    description: {s}\n    in short: {s}\n", .{ one, one.words(), says });
            }
        }
    }

    /// More of one insight. What is wrong with the question is said in its place.
    pub fn insight(self: *const Report, arena: Allocator, set_id: []const u8, name: []const u8, out: *std.Io.Writer) !void {
        const set = for (self.sets) |*set| {
            if (std.mem.eql(u8, set.id, set_id)) break set;
        } else return out.writeAll("No Performance Insights for the given insight set id. Only use ids given in the \"Available insight sets\" list.");
        const its = std.meta.stringToEnum(Insight, name);
        const says = if (its) |one| try self.inShort(arena, set, one) else null;
        if (says == null) return out.print("No Insight with the name {s} found. Double check the name you provided is accurate and try again.", .{name});
        try out.print("## Insight: {s}\n\n{s}{s}: {s}\n\n", .{ name, &[_]u8{std.ascii.toUpper(its.?.words()[0])}, its.?.words()[1..], says.? });
        switch (its.?) {
            .DocumentLatency => try self.documentLatency(set, out),
            .MainThread => try self.mainThread(set, out),
            .LongTasks => try self.longTasks(arena, set, out),
            .Functions => try self.functionsOf(arena, set, out),
            .ForcedReflow => try self.forced(arena, set, out),
            .Requests => try self.requestsOf(arena, set, out),
        }
    }

    /// What there is of `insight` in `set`, in a line. Null: nothing.
    fn inShort(self: *const Report, arena: Allocator, set: *const Set, which: Insight) !?[]const u8 {
        switch (which) {
            .DocumentLatency => {
                const document = self.documentOf(set) orelse return null;
                const at = document.responded orelse return null;
                return try std.fmt.allocPrint(arena, "the first byte after {f}{s}", .{ ms(at - document.sent), if (at - document.sent > slow_response_us) ", which is slow" else "" });
            },
            .MainThread => {
                const all = self.worksOf(set);
                var busy: i64 = 0;
                for (std.enums.values(Work)) |work| busy += all.get(work);
                if (busy == 0) return null;
                return try std.fmt.allocPrint(arena, "busy for {f} of {f}, {f} of it with scripts", .{ ms(busy), ms(set.until - set.from), ms(all.get(.script)) });
            },
            .LongTasks => {
                var count: usize = 0;
                var longest: i64 = 0;
                for (self.spans) |*span| if (isLong(set, span)) {
                    count += 1;
                    longest = @max(longest, span.until - span.from);
                };
                return if (count == 0) null else try std.fmt.allocPrint(arena, "{d}, the longest of {f}", .{ count, ms(longest) });
            },
            .Functions => {
                const all = try self.timesOf(arena, set.from, set.until);
                if (all.len == 0) return null;
                return try std.fmt.allocPrint(arena, "{f} takes the most, {f}", .{ self.functions[all[0].function], ms(all[0].time) });
            },
            .ForcedReflow => {
                var count: usize = 0;
                var time: i64 = 0;
                for (self.spans) |*span| if (isForced(set, span)) {
                    count += 1;
                    time += span.own;
                };
                return if (count == 0) null else try std.fmt.allocPrint(arena, "{d}, {f} together", .{ count, ms(time) });
            },
            .Requests => {
                var count: usize = 0;
                var failed: usize = 0;
                for (self.requests) |*request| if (set.has(request.sent)) {
                    count += 1;
                    failed += @intFromBool(request.failed or request.status >= 400);
                };
                if (count == 0) return null;
                return if (failed == 0) try std.fmt.allocPrint(arena, "{d}", .{count}) else try std.fmt.allocPrint(arena, "{d}, {d} of them failed", .{ count, failed });
            },
        }
    }

    fn documentOf(self: *const Report, set: *const Set) ?*const Request {
        for (self.requests) |*request| if (set.has(request.sent) and request.is_document) return request;
        return null;
    }

    fn documentLatency(self: *const Report, set: *const Set, out: *std.Io.Writer) !void {
        const document = self.documentOf(set).?;
        try out.print("- URL: {s}\n- asked for {f} after the navigation began\n- redirects on the way: {d}\n- first byte: {f} after it was asked for\n", .{ document.url, ms(document.sent - set.from), document.redirects, ms(document.responded.? - document.sent) });
        if (document.ended) |at| try out.print("- last byte: {f} after the first; {d:.1} kB\n", .{ ms(at - document.responded.?), document.size / 1000 });
        if (document.from_cache) try out.writeAll("- it came from the cache\n");
    }

    fn worksOf(self: *const Report, set: *const Set) std.EnumArray(Work, i64) {
        var all: std.EnumArray(Work, i64) = .initFill(0);
        for (self.spans) |*span| if (set.hasEnd(span)) {
            all.getPtr(span.kind.work()).* += span.own;
        };
        return all;
    }

    fn mainThread(self: *const Report, set: *const Set, out: *std.Io.Writer) !void {
        const all = self.worksOf(set);
        for (std.enums.values(Work)) |work| if (all.get(work) != 0) try out.print("- {s}: {f}\n", .{ work.words(), ms(all.get(work)) });
    }

    fn isLong(set: *const Set, span: *const Span) bool {
        return span.kind == .RunTask and set.hasEnd(span) and span.until - span.from > long_task_us;
    }

    fn longTasks(self: *const Report, arena: Allocator, set: *const Set, out: *std.Io.Writer) !void {
        var rows: usize = 0;
        for (self.spans, 0..) |*task, at| if (isLong(set, task)) {
            rows += 1;
            if (rows > most_rows) return out.writeAll("and more after these\n");
            try out.print("- at {f}, for {f}\n", .{ ms(task.from - set.from), ms(task.until - task.from) });
            // What was in it, the longest first, and the functions beneath.
            var inside: std.ArrayList(Span) = .empty;
            for (self.spans[at + 1 ..]) |span| {
                if (span.task != at) break;
                if (span.kind != .FunctionCall and span.own >= std.time.us_per_ms) try inside.append(arena, span);
            }
            sorting.unstable(Span, inside.items, {}, struct {
                fn isLonger(_: void, a: Span, b: Span) bool {
                    return a.own > b.own;
                }
            }.isLonger);
            for (inside.items[0..@min(3, inside.items.len)]) |*span| try out.print("  - {t}{s}{s}: {f} by itself\n", .{ span.kind, if (span.what.len == 0) "" else " ", span.what, ms(span.own) });
            for (try self.timesOf(arena, task.from, task.until), 0..) |*time, i| {
                if (i == 3 or time.time < std.time.us_per_ms) break;
                try out.print("  - function {f}: {f}\n", .{ self.functions[time.function], ms(time.time) });
            }
        };
    }

    fn isForced(set: *const Set, span: *const Span) bool {
        return span.script != 0 and set.hasEnd(span) and (span.kind == .UpdateLayoutTree or span.kind == .Layout);
    }

    /// By the script that had them made.
    fn forced(self: *const Report, arena: Allocator, set: *const Set, out: *std.Io.Writer) !void {
        const By = struct { what: []const u8, kind: Kind, count: usize = 0, time: i64 = 0 };
        var all: std.StringArrayHashMapUnmanaged(By) = .empty;
        for (self.spans) |*span| if (isForced(set, span)) {
            const script = &self.spans[span.script - 1];
            const found = try all.getOrPut(arena, if (script.what.len == 0) @tagName(script.kind) else script.what);
            if (!found.found_existing) found.value_ptr.* = .{ .what = script.what, .kind = script.kind };
            found.value_ptr.count += 1;
            found.value_ptr.time += span.own;
        };
        sorting.unstable(By, all.values(), {}, struct {
            fn isLonger(_: void, a: By, b: By) bool {
                return a.time > b.time;
            }
        }.isLonger);
        for (all.values(), 0..) |*by, i| {
            if (i == most_rows) return out.writeAll("and more\n");
            try out.print("- {t}{s}{s}: {d}, {f}\n", .{ by.kind, if (by.what.len == 0) "" else " ", by.what, by.count, ms(by.time) });
        }
        try out.writeAll("\nA script that reads where something is (offsetWidth, getBoundingClientRect(), getComputedStyle()) after it has changed the page has the page laid out at once. Reads before changes, all of them together, need one layout.\n");
    }

    fn requestsOf(self: *const Report, arena: Allocator, set: *const Set, out: *std.Io.Writer) !void {
        var all: std.ArrayList(Request) = .empty;
        for (self.requests) |request| if (set.has(request.sent)) try all.append(arena, request);
        sorting.unstable(Request, all.items, {}, Request.isLonger);
        for (all.items, 0..) |*request, i| {
            if (i == most_rows) return out.print("and {d} more\n", .{all.items.len - i});
            try out.print("- {s}: {f}, asked for at {f}; ", .{ request.url, ms(request.took()), ms(request.sent - set.from) });
            if (request.responded) |at| {
                try out.print("status {d}, first byte after {f}, {d:.1} kB", .{ request.status, ms(at - request.sent), request.size / 1000 });
                if (request.from_cache) try out.writeAll(", from the cache");
            } else try out.writeAll(if (request.failed) "failed" else "no answer yet");
            try out.print("; {s}{s}{s}\n", .{ request.type, if (request.priority.len == 0) "" else ", priority ", request.priority });
        }
    }

    const Time = struct { function: u32, time: i64 };

    /// How long each function was where the samples stood, by itself, from `from` until `until`; the longest first, and none that is no function of the page's.
    fn timesOf(self: *const Report, arena: Allocator, from: i64, until: i64) ![]const Time {
        const all = try arena.alloc(i64, self.functions.len);
        @memset(all, 0);
        for (self.samples) |*sample| all[sample.function] += @max(0, @min(sample.until, until) - @max(sample.from, from));
        var out: std.ArrayList(Time) = .empty;
        for (all, 0..) |time, i| if (time != 0 and !isEngines(&self.functions[i])) try out.append(arena, .{ .function = @intCast(i), .time = time });
        sorting.unstable(Time, out.items, {}, struct {
            fn isLonger(_: void, a: Time, b: Time) bool {
                return if (a.time != b.time) a.time > b.time else a.function < b.function;
            }
        }.isLonger);
        return out.items;
    }

    /// "(idle)", "(program)", "(garbage collector)", "(root)".
    fn isEngines(function: *const Function) bool {
        return function.url.len == 0 and function.name.len != 0 and function.name[0] == '(';
    }

    fn functionsOf(self: *const Report, arena: Allocator, set: *const Set, out: *std.Io.Writer) !void {
        for (try self.timesOf(arena, set.from, set.until), 0..) |*time, i| {
            if (i == most_rows) return out.writeAll("and more\n");
            try out.print("- {f}: {f}\n", .{ self.functions[time.function], ms(time.time) });
        }
    }
};

/// Microseconds, as an agent reads them.
const Ms = struct {
    us: i64,

    pub fn format(self: Ms, out: *std.Io.Writer) std.Io.Writer.Error!void {
        try out.print("{d:.1} ms", .{@as(f64, @floatFromInt(self.us)) / std.time.us_per_ms});
    }
};

fn ms(us: i64) Ms {
    return .{ .us = us };
}

/// The records of the format that a report is made of, as far as it reads them.
const Record = struct {
    name: []const u8 = "",
    ph: []const u8 = "",
    pid: i64 = 0,
    tid: i64 = 0,
    ts: i64 = 0,
    dur: i64 = 0,
    args: Args = .{},

    const Args = struct { frame: []const u8 = "", data: Data = .{}, beginData: struct { url: []const u8 = "" } = .{} };

    const Data = struct {
        frame: []const u8 = "",
        url: []const u8 = "",
        functionName: []const u8 = "",
        type: []const u8 = "",
        lineNumber: i64 = 0,
        documentLoaderURL: []const u8 = "",
        requestId: []const u8 = "",
        resourceType: []const u8 = "",
        priority: []const u8 = "",
        statusCode: i64 = 0,
        fromCache: bool = false,
        didFail: bool = false,
        encodedDataLength: f64 = 0,
        startTime: f64 = 0,
        cpuProfile: struct { nodes: []const Node = &.{}, samples: []const i64 = &.{} } = .{},
        timeDeltas: []const i64 = &.{},
        endTime: f64 = 0,
    };

    const Node = struct { id: i64, callFrame: struct { functionName: []const u8 = "", url: []const u8 = "", lineNumber: i64 = -1 } };
};

/// Reads a trace, a record at a time: one may be of hundreds of megabytes.
const Reader = struct {
    /// The page's main frame. BORROWED.
    page: []const u8,
    /// The report's.
    arena: Allocator,
    /// One record's.
    scratch: std.heap.ArenaAllocator,
    spans: std.ArrayList(Of(Span)) = .empty,
    requests: std.StringArrayHashMapUnmanaged(Of(Request)) = .empty,
    sets: std.ArrayList(Of(Set)) = .empty,
    /// What the report keeps of texts, once.
    // tombstones: a report is made in one go, and what fails to go in is the only thing that comes out.
    texts: std.StringHashMapUnmanaged(void) = .empty,
    functions: std.ArrayList(Function) = .empty,
    /// The function of each node of the thread's profile, by its number.
    nodes: std.AutoHashMapUnmanaged(struct { Thread, i64 }, u32) = .empty,
    samples: std.ArrayList(Of(Sample)) = .empty,
    /// How far the samples of a thread have come, and in which function the last one was.
    stands: std.AutoHashMapUnmanaged(Thread, struct { at: i64, function: ?u32 = null }) = .empty,
    first: i64 = std.math.maxInt(i64),
    last: i64 = 0,
    is_whole: bool = true,

    const Thread = struct { process: i64, thread: i64 };

    fn Of(comptime T: type) type {
        return struct { thread: Thread, frame: []const u8 = "", it: T };
    }

    fn deinit(self: *Reader, allocator: Allocator) void {
        self.scratch.deinit();
        self.spans.deinit(allocator);
        self.sets.deinit(allocator);
        self.requests.deinit(allocator);
        self.texts.deinit(allocator);
        self.nodes.deinit(allocator);
        self.samples.deinit(allocator);
        self.stands.deinit(allocator);
    }

    fn read(self: *Reader, allocator: Allocator, trace: []const u8) error{ OutOfMemory, NoTrace }!void {
        var scanner: std.json.Scanner = .initCompleteInput(allocator, trace);
        defer scanner.deinit();
        self.readFrom(allocator, &scanner) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else error.NoTrace;
    }

    fn readFrom(self: *Reader, allocator: Allocator, scanner: *std.json.Scanner) !void {
        if (try scanner.next() != .object_begin) return error.NoTrace;
        while (true) {
            _ = self.scratch.reset(.retain_capacity);
            const key = switch (try scanner.nextAlloc(self.scratch.allocator(), .alloc_if_needed)) {
                .object_end => return,
                .string, .allocated_string => |text| text,
                else => return error.NoTrace,
            };
            if (!std.mem.eql(u8, key, "traceEvents")) {
                try scanner.skipValue();
                continue;
            }
            if (try scanner.next() != .array_begin) return error.NoTrace;
            while (try scanner.peekNextTokenType() != .array_end) {
                _ = self.scratch.reset(.retain_capacity);
                const record = try std.json.innerParse(Record, self.scratch.allocator(), scanner, .{ .ignore_unknown_fields = true, .allocate = .alloc_if_needed, .max_value_len = std.math.maxInt(usize) });
                try self.take(allocator, &record);
            }
            _ = try scanner.next();
        }
    }

    /// `text` for as long as the report, once.
    fn keep(self: *Reader, allocator: Allocator, text: []const u8) Allocator.Error![]const u8 {
        const found = try self.texts.getOrPut(allocator, text);
        if (!found.found_existing) {
            errdefer self.texts.removeByPtr(found.key_ptr);
            const kept = try self.arena.dupe(u8, text);
            // A page chooses what it is called: it is a word in a line here.
            for (kept) |*byte| if (std.ascii.isControl(byte.*)) {
                byte.* = ' ';
            };
            found.key_ptr.* = kept;
        }
        return found.key_ptr.*;
    }

    fn take(self: *Reader, allocator: Allocator, record: *const Record) Allocator.Error!void {
        const thread: Thread = .{ .process = record.pid, .thread = record.tid };
        const data = &record.args.data;
        if (record.ts != 0) {
            self.first = @min(self.first, record.ts);
            self.last = @max(self.last, record.ts + record.dur);
        }
        if (std.mem.eql(u8, record.ph, "X")) {
            const kind = std.meta.stringToEnum(Kind, record.name) orelse return;
            const what = if (kind == .EventDispatch) data.type else if (data.functionName.len != 0) data.functionName else if (data.url.len != 0) data.url else record.args.beginData.url;
            return self.spans.append(allocator, .{ .thread = thread, .it = .{ .from = record.ts, .until = record.ts + record.dur, .kind = kind, .what = try self.keep(allocator, what) } });
        }
        const Point = enum { navigationStart, firstContentfulPaint, @"largestContentfulPaint::Candidate", domContentLoadedEventEnd, loadEventEnd, ResourceSendRequest, ResourceReceiveResponse, ResourceFinish, Profile, ProfileChunk };
        switch (std.meta.stringToEnum(Point, record.name) orelse return) {
            .navigationStart => if (std.mem.eql(u8, record.args.frame, self.page)) try self.sets.append(allocator, .{
                .thread = thread,
                .frame = try self.keep(allocator, record.args.frame),
                .it = .{ .id = "", .url = try self.keep(allocator, data.documentLoaderURL), .from = record.ts, .until = 0 },
            }),
            .firstContentfulPaint => if (self.setOf(record.args.frame)) |set| {
                set.painted = record.ts;
            },
            // (The last of them is the largest.)
            .@"largestContentfulPaint::Candidate" => if (self.setOf(record.args.frame)) |set| {
                set.largest_painted = record.ts;
            },
            .domContentLoadedEventEnd => if (self.setOf(record.args.frame)) |set| {
                set.content_loaded = record.ts;
            },
            .loadEventEnd => if (self.setOf(record.args.frame)) |set| {
                set.loaded = record.ts;
            },
            .ResourceSendRequest => {
                const found = try self.requests.getOrPut(allocator, try self.keep(allocator, data.requestId));
                // (Sent on: the same request, to another address.)
                if (found.found_existing) {
                    found.value_ptr.it.redirects += 1;
                    found.value_ptr.it.url = try self.keep(allocator, data.url);
                } else found.value_ptr.* = .{ .thread = thread, .it = .{ .url = try self.keep(allocator, data.url), .type = try self.keep(allocator, data.resourceType), .priority = try self.keep(allocator, data.priority), .sent = record.ts, .is_document = std.mem.eql(u8, data.resourceType, "Document") and std.mem.eql(u8, data.frame, self.page) } };
            },
            .ResourceReceiveResponse => if (self.requests.getPtr(data.requestId)) |request| {
                request.it.responded = record.ts;
                request.it.status = data.statusCode;
                request.it.from_cache = data.fromCache;
            },
            .ResourceFinish => if (self.requests.getPtr(data.requestId)) |request| {
                request.it.ended = record.ts;
                request.it.failed = data.didFail;
                request.it.size = data.encodedDataLength;
            },
            .Profile => try self.stands.put(allocator, thread, .{ .at = std.math.lossyCast(i64, data.startTime) }),
            .ProfileChunk => try self.takeSamples(allocator, thread, data),
        }
    }

    fn setOf(self: *Reader, frame: []const u8) ?*Set {
        var i = self.sets.items.len;
        while (i != 0) {
            i -= 1;
            if (std.mem.eql(u8, self.sets.items[i].frame, frame)) return &self.sets.items[i].it;
        }
        return null;
    }

    fn takeSamples(self: *Reader, allocator: Allocator, thread: Thread, data: *const Record.Data) Allocator.Error!void {
        for (data.cpuProfile.nodes) |*node| {
            const frame = &node.callFrame;
            const function: Function = .{ .name = try self.keep(allocator, frame.functionName), .url = try self.keep(allocator, frame.url), .line = frame.lineNumber +| 1 };
            // (A function is a node in each of the ways that lead to it.)
            const at: u32 = for (self.functions.items, 0..) |*known, i| {
                if (known.line == function.line and known.name.ptr == function.name.ptr and known.url.ptr == function.url.ptr) break @intCast(i);
            } else at: {
                try self.functions.append(self.arena, function);
                break :at @intCast(self.functions.items.len - 1);
            };
            try self.nodes.put(allocator, .{ thread, node.id }, at);
        }
        const stand = self.stands.getPtr(thread) orelse return;
        for (data.cpuProfile.samples, 0..) |node, i| {
            if (i == data.timeDeltas.len) break;
            const until = stand.at +| data.timeDeltas[i];
            // Until the next sample the page is where the last one was.
            if (stand.function) |function| try self.samples.append(allocator, .{ .thread = thread, .it = .{ .from = stand.at, .until = until, .function = function } });
            stand.* = .{ .at = until, .function = self.nodes.get(.{ thread, node }) };
        }
    }

    /// The thread that a report is of: the one that the page was loaded on last, or that had the most to do.
    fn threadOf(self: *const Reader) ?Thread {
        if (self.sets.items.len != 0) return self.sets.items[self.sets.items.len - 1].thread;
        return if (self.spans.items.len != 0) self.spans.items[self.spans.items.len - 1].thread else null;
    }

    fn finish(self: *Reader, report: *Report) error{ OutOfMemory, NoTrace }!void {
        const thread = self.threadOf() orelse return error.NoTrace;
        report.first = self.first;
        report.last = self.last;
        report.functions = self.functions.items;
        report.samples = try self.those(Sample, self.samples.items, thread);
        report.requests = try self.those(Request, self.requests.values(), thread);
        const spans = try self.those(Span, self.spans.items, thread);
        try self.nest(spans);
        report.spans = spans;

        var sets: std.ArrayList(Set) = .empty;
        const navigations = try self.those(Set, self.sets.items, thread);
        // Before the first, if the page did something then.
        const begins = if (navigations.len == 0) self.last + 1 else navigations[0].from;
        if (navigations.len == 0 or (spans.len != 0 and spans[0].until <= begins)) try sets.append(self.arena, .{ .id = "NO_NAVIGATION", .url = report.url, .from = self.first, .until = begins });
        for (navigations, 0..) |*set, i| {
            set.id = try std.fmt.allocPrint(self.arena, "NAVIGATION_{d}", .{i + 1});
            set.until = if (i + 1 < navigations.len) navigations[i + 1].from else self.last + 1;
            try sets.append(self.arena, set.*);
        }
        report.sets = sets.items;
    }

    fn those(self: *const Reader, comptime T: type, all: []const Of(T), thread: Thread) Allocator.Error![]T {
        var out: std.ArrayList(T) = .empty;
        for (all) |*one| if (std.meta.eql(one.thread, thread)) try out.append(self.arena, one.it);
        return out.items;
    }

    /// Which is in which, and what each has by itself.
    fn nest(self: *Reader, spans: []Span) Allocator.Error!void {
        sorting.unstable(Span, spans, {}, Span.isBefore);
        // Those that are not over yet, the inner one last.
        var open: std.ArrayList(u32) = .empty;
        defer open.deinit(self.scratch.child_allocator);
        for (spans, 0..) |*span, i| {
            const at: u32 = @intCast(i);
            while (open.getLastOrNull()) |around| {
                if (spans[around].until > span.from) break;
                _ = open.pop();
            }
            span.task = at;
            if (open.getLastOrNull()) |parent| {
                const around = &spans[parent];
                // (No longer than what it is in, by the last digit of a clock.)
                span.until = @min(span.until, around.until);
                around.own -= span.until - span.from;
                span.task = around.task;
                span.script = if (around.kind.work() == .script) parent + 1 else around.script;
            }
            span.own = span.until - span.from;
            try open.append(self.scratch.child_allocator, at);
        }
    }
};

test "what a thread did is in what was around it, and a script has made its layouts" {
    const allocator = std.testing.allocator;
    const trace =
        \\{"metadata":{"a":[1]},"traceEvents":[
        \\{"name":"process_name","ph":"M","pid":7,"tid":2,"args":{"name":"Renderer"}},
        \\{"name":"RunTask","ph":"X","pid":7,"tid":1,"ts":900,"dur":1000,"args":{}},
        \\{"name":"navigationStart","ph":"R","pid":7,"tid":2,"ts":1000,"args":{"frame":"A","data":{"documentLoaderURL":"http://a/","isOutermostMainFrame":true}}},
        \\{"name":"navigationStart","ph":"R","pid":7,"tid":2,"ts":1100,"args":{"frame":"B","data":{"documentLoaderURL":"http://b/","isOutermostMainFrame":true}}},
        \\{"name":"ResourceSendRequest","ph":"I","pid":7,"tid":2,"ts":1500,"args":{"data":{"requestId":"1","frame":"A","url":"http://a/","resourceType":"Document","priority":"VeryHigh"}}},
        \\{"name":"ResourceReceiveResponse","ph":"I","pid":7,"tid":2,"ts":701500,"args":{"data":{"requestId":"1","statusCode":200,"headers":[{"name":"a","value":"b"}]}}},
        \\{"name":"ResourceFinish","ph":"I","pid":7,"tid":2,"ts":702500,"args":{"data":{"requestId":"1","encodedDataLength":2048,"didFail":false,"finishTime":null}}},
        \\{"name":"Layout","ph":"X","pid":7,"tid":2,"ts":720000,"dur":10000,"args":{"beginData":{"frame":"A"}}},
        \\{"name":"FunctionCall","ph":"X","pid":7,"tid":2,"ts":711000,"dur":60000,"args":{"data":{"functionName":"late","url":"http://a/s.js"}}},
        \\{"name":"RunTask","ph":"X","pid":7,"tid":2,"ts":710000,"dur":70000,"args":{}},
        \\{"name":"Layout","ph":"X","pid":7,"tid":2,"ts":772000,"dur":1000,"args":{}},
        \\{"name":"Profile","ph":"P","id":"0x1","pid":7,"tid":2,"ts":705000,"args":{"data":{"startTime":705000}}},
        \\{"name":"ProfileChunk","ph":"P","id":"0x1","pid":7,"tid":2,"ts":790000,"args":{"data":{"cpuProfile":{"nodes":[{"id":1,"callFrame":{"functionName":"(root)","scriptId":0}},{"id":2,"parent":1,"callFrame":{"functionName":"hot\n","url":"http://a/s.js","lineNumber":2,"scriptId":3}}],"samples":[1,2,2,1]},"timeDeltas":[1000,10000,20000,30000]}}},
        \\{"name":"firstContentfulPaint","ph":"R","pid":7,"tid":2,"ts":771000,"args":{"frame":"A","data":{"navigationId":"1"}}},
        \\{"name":"largestContentfulPaint::Candidate","ph":"R","pid":7,"tid":2,"ts":771000,"args":{"frame":"A","data":{"candidateIndex":1}}},
        \\{"name":"largestContentfulPaint::Candidate","ph":"R","pid":7,"tid":2,"ts":791000,"args":{"frame":"A","data":{"candidateIndex":2}}},
        \\{"name":"loadEventEnd","ph":"R","pid":7,"tid":2,"ts":801000,"args":{"frame":"A"}}
        \\]}
    ;
    var report: Report = try .of(allocator, trace, .{ .frame = "A", .url = "http://a/" }, .{ .cpu = 4 });
    defer report.deinit();
    var arena: std.heap.ArenaAllocator = .init(allocator);
    defer arena.deinit();
    var out: std.Io.Writer.Allocating = .init(arena.allocator());
    try report.summary(arena.allocator(), &out.writer);
    for ([_][]const u8{
        "CPU throttling: 4x",
        "## insight set id: NAVIGATION_1",
        "  - TTFB: 700.5 ms\n  - First contentful paint: 770.0 ms\n  - Largest contentful paint: 790.0 ms\n  - Load: 800.0 ms\n",
        "in short: the first byte after 700.0 ms, which is slow\n",
        "in short: busy for 70.0 ms of 800.0 ms, 50.0 ms of it with scripts\n",
        "in short: 1, the longest of 70.0 ms\n",
        "in short: hot () http://a/s.js:3 takes the most, 50.0 ms\n",
        "in short: 1, 10.0 ms together\n",
    }) |words| {
        errdefer std.debug.print("no {s} in {s}\n", .{ words, out.written() });
        try std.testing.expect(std.mem.indexOf(u8, out.written(), words) != null);
    }
    for ([_][2][]const u8{
        .{ "MainThread", "- scripts: 50.0 ms\n- layout: 11.0 ms\n- other: 9.0 ms\n" },
        .{ "LongTasks", "- at 709.0 ms, for 70.0 ms\n  - Layout: 10.0 ms by itself\n  - Layout: 1.0 ms by itself\n  - function hot () http://a/s.js:3: 50.0 ms\n" },
        .{ "ForcedReflow", "- FunctionCall late: 1, 10.0 ms\n" },
        .{ "Requests", "- http://a/: 701.0 ms, asked for at 0.5 ms; status 200, first byte after 700.0 ms, 2.0 kB; Document, priority VeryHigh\n" },
        .{ "Other", "No Insight with the name Other found." },
    }) |row| {
        var more: std.Io.Writer.Allocating = .init(arena.allocator());
        try report.insight(arena.allocator(), "NAVIGATION_1", row[0], &more.writer);
        errdefer std.debug.print("{s}\n", .{more.written()});
        try std.testing.expect(std.mem.indexOf(u8, more.written(), row[1]) != null);
    }
}

test "what is no trace has no report" {
    for ([_][]const u8{ "", "[]", "{}", "{\"traceEvents\":[]}", "{\"traceEvents\":[{\"name\":\"RunTask\",\"ph\":\"X\"", "{\"traceEvents\":[1]}" }) |text| {
        try std.testing.expectError(error.NoTrace, Report.of(std.testing.allocator, text, .{ .frame = "A", .url = "" }, .{}));
    }
}
