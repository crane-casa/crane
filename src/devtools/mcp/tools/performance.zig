//! MCP tools that record what a page does and say what it was busy with (GitHub #415): `performance_start_trace`, `performance_stop_trace` and
//! `performance_analyze_insight`. When a trace begins and ends, and the words of a call that comes at the wrong time, follow
//! chrome-devtools-mcp's src/tools/performance.ts (tag chrome-devtools-mcp-v1.17.0, BSD-3-Clause; THIRD_PARTY_NOTICES.md); the trace is that of
//! Crane's Tracing domain, and what is said of it `trace_report.zig`'s. Crane never asks Google's CrUX API how a page is elsewhere.

const std = @import("std");
const registry = @import("../tools.zig");
const Context = registry.Context;
const Tool = registry.Tool;
const session_mod = @import("../session.zig");
const Session = session_mod.Session;
const Page = session_mod.Page;
const Response = @import("../response.zig").Response;
const trace_report = @import("../trace_report.zig");
const pages = @import("pages.zig");

pub const list = [_]Tool{
    .{ .name = "performance_analyze_insight", .page_tool = true, .blocked_by_dialog = false, .run = analyzeInsight },
    .{ .name = "performance_start_trace", .page_tool = true, .blocked_by_dialog = true, .files = &.{.{ .name = "filePath" }}, .run = startTrace },
    .{ .name = "performance_stop_trace", .page_tool = true, .blocked_by_dialog = true, .files = &.{.{ .name = "filePath" }}, .run = stopTrace },
};

/// What DevTools' Performance panel records without anything switched on: its "TracingDefaultCategories", and the samples of the scripts.
const start_params =
    \\{"transferMode":"ReturnAsStream","traceConfig":{"excludedCategories":["*"],"includedCategories":["blink.console","blink.user_timing","devtools.timeline","disabled-by-default-devtools.timeline","disabled-by-default-v8.cpu_profiler","loading","latencyInfo","v8.execute"]}}
;

fn startTrace(ctx: *Context, args: std.json.ObjectMap, page: ?*Page, response: *Response) anyerror!void {
    const target = page.?;
    const session = ctx.session;
    if (session.recording != null) return response.line("Error: a performance trace is already running. Use performance_stop_trace to stop it. Only one trace can be running at any given time.", .{});
    const reload = registry.boolArg(args, "reload") orelse true;
    const url = try ctx.arena.dupe(u8, target.url);
    const timeout = session_mod.Emulation.defaultNavigationTimeoutMs(target.emulation.network_conditions, target.emulation.cpu_throttling_rate);
    session.recording = .{ .page = target.id };
    // (The page may be gone by then, and the trace with it.)
    errdefer if (isOurs(session, target)) {
        if (session.client.call("Tracing.end", "{}", target.session_id, session_mod.command_timeout_ms)) |answer| {
            var its = answer;
            its.deinit();
        } else |_| {}
        session.forgetRecording();
    };
    // What the page still does is no part of its load.
    if (reload) try pages.goto(ctx, target, "about:blank", timeout);
    try ask(ctx, target, "Tracing.start", start_params);
    if (reload) {
        const is_cold = (registry.boolArg(args, "ignoreCache") orelse false) and target.network_mocks.overrides.items.len == 0;
        if (is_cold) try ask(ctx, target, "Network.setCacheDisabled", "{\"cacheDisabled\":true}");
        defer if (is_cold) ask(ctx, target, "Network.setCacheDisabled", "{\"cacheDisabled\":false}") catch {
            ctx.failure = null;
        };
        try pages.goto(ctx, target, url, timeout);
    }
    if (!(registry.boolArg(args, "autoStop") orelse true)) return response.line("The performance trace is being recorded. Use performance_stop_trace to stop it.", .{});
    const Gone = struct {
        session: *Session,
        page: *Page,
        fn done(self: @This()) bool {
            return !isOurs(self.session, self.page) or self.page.crashed;
        }
    };
    _ = try waitQuietly(session, session.trace_rest_ms, Gone{ .session = session, .page = target }, Gone.done);
    if (!isOurs(session, target)) return ctx.fail("The performance trace has ended with its page, or another client has stopped it.", .{});
    return stop(ctx, target, registry.stringArg(args, "filePath"), response);
}

/// `Session.waitUntil`, of what is not expected to come.
fn waitQuietly(session: *Session, most_ms: u32, context: anytype, comptime done: fn (@TypeOf(context)) bool) !bool {
    const given_up = if (@import("builtin").is_test) session.given_up_waits else {};
    defer if (@import("builtin").is_test) {
        session.given_up_waits = given_up;
    };
    return session.waitUntil(most_ms, context, done);
}

fn isOurs(session: *const Session, page: *const Page) bool {
    return if (session.recording) |*its| its.page == page.id else false;
}

fn ask(ctx: *Context, page: *Page, comptime method: []const u8, params: []const u8) !void {
    var answer = try ctx.session.client.call(method, params, page.session_id, session_mod.command_timeout_ms);
    defer answer.deinit();
    if (answer.errorMessage()) |message| return ctx.fail("Protocol error (" ++ method ++ "): {s}", .{message});
}

fn stopTrace(ctx: *Context, args: std.json.ObjectMap, page: ?*Page, response: *Response) anyerror!void {
    const session = ctx.session;
    const recording = session.recording orelse return response.line("Error: no active performance trace recording to stop.", .{});
    if (recording.page != page.?.id) {
        const how = if (session.page_id_routing)
            try std.fmt.allocPrint(ctx.arena, "Pass pageId: {d} to performance_stop_trace to stop it.", .{recording.page})
        else
            try std.fmt.allocPrint(ctx.arena, "Select page {d} with select_page first, then call performance_stop_trace.", .{recording.page});
        return response.line("Error: the active performance trace is running on page {d}, not on page {d}. {s}", .{ recording.page, page.?.id, how });
    }
    return stop(ctx, page.?, registry.stringArg(args, "filePath"), response);
}

fn stop(ctx: *Context, page: *Page, path: ?[]const u8, response: *Response) !void {
    const session = ctx.session;
    defer if (isOurs(session, page)) session.forgetRecording();
    // A task is in the trace once it is over: the one that runs now, which may be the longest of all, has some time for that.
    if (session.client.call("Runtime.evaluate", "{\"expression\":\"0\"}", page.session_id, last_task_ms)) |answer| {
        var its = answer;
        its.deinit();
    } else |err| if (err != error.Timeout and err != error.DialogOpen) return err;
    if (!try end(session, page)) return ctx.fail("The performance trace did not end in time.", .{});
    if (!isOurs(session, page)) return ctx.fail("The performance trace has ended with its page.", .{});
    const is_whole = session.recording.?.is_whole;
    const trace = try streamOf(ctx, page, try ctx.arena.dupe(u8, session.recording.?.stream.items));
    if (path) |named| {
        const is_small = std.mem.endsWith(u8, named, ".gz");
        const saved = session.paths.saveFile(ctx.arena, if (is_small) try zipped(ctx.arena, trace) else trace, named, if (is_small) ".gz" else ".json") catch |err| switch (err) {
            error.Denied => return ctx.fail("{s}", .{session.paths.message}),
            error.OutOfMemory => return error.OutOfMemory,
        };
        try response.line("The raw trace data was saved to {s}.", .{saved});
    }
    var report = trace_report.Report.of(session.allocator, trace, .{ .frame = page.mainFrameId(), .url = page.url }, .{ .cpu = page.emulation.cpu_throttling_rate, .network = page.emulation.network_conditions }) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.NoTrace => return ctx.fail("The performance trace has nothing of the page.", .{}),
    };
    report.is_whole = is_whole;
    if (session.traced) |*before| before.deinit();
    session.traced = report;
    try response.line("The performance trace has been stopped.", .{});
    var out: std.Io.Writer.Allocating = .init(ctx.arena);
    try session.traced.?.summary(ctx.arena, &out.writer);
    try response.lines.append(ctx.arena, std.mem.trimEnd(u8, out.written(), "\n"));
}

const last_task_ms = 5000;

/// The recording is over, and `Session.recording` has its stream; false: it is not, after all.
fn end(session: *Session, page: *Page) !bool {
    var answer = try session.client.call("Tracing.end", "{}", page.session_id, session_mod.command_timeout_ms);
    defer answer.deinit();
    if (answer.errorMessage() != null) return false;
    const Over = struct {
        session: *Session,
        page: *Page,
        fn done(self: @This()) bool {
            return if (self.session.recording) |*its| its.page != self.page.id or its.is_over else true;
        }
    };
    return session.waitUntil(session_mod.command_timeout_ms, Over{ .session = session, .page = page }, Over.done);
}

/// `page` is about to be closed by an agent: its trace, if it has one, goes first, for the browser records one at a time.
pub fn pageCloses(session: *Session, page: *Page) !void {
    if (!isOurs(session, page)) return;
    _ = end(session, page) catch |err| if (err == error.OutOfMemory) return err;
    if (isOurs(session, page)) session.forgetRecording();
}

/// All that the stream `handle` has.
fn streamOf(ctx: *Context, page: *Page, handle: []const u8) ![]const u8 {
    if (handle.len == 0) return ctx.fail("The performance trace has nothing of the page.", .{});
    var out: std.ArrayList(u8) = .empty;
    const params = try std.fmt.allocPrint(ctx.arena, "{{\"handle\":{f},\"size\":{d}}}", .{ std.json.fmt(handle, .{}), 1 << 20 });
    while (true) {
        var answer = try ctx.session.client.call("IO.read", params, page.session_id, session_mod.command_timeout_ms);
        defer answer.deinit();
        if (answer.errorMessage()) |message| return ctx.fail("Protocol error (IO.read): {s}", .{message});
        const result = (answer.result() orelse return error.NoResult).object;
        try out.appendSlice(ctx.arena, session_mod.str(result.get("data")));
        const eof = result.get("eof") orelse break;
        if (eof != .bool or eof.bool) break;
    }
    try ask(ctx, page, "IO.close", try std.fmt.allocPrint(ctx.arena, "{{\"handle\":{f}}}", .{std.json.fmt(handle, .{})}));
    return out.items;
}

fn zipped(arena: std.mem.Allocator, bytes: []const u8) ![]const u8 {
    const flate = std.compress.flate;
    var out: std.Io.Writer.Allocating = try .initCapacity(arena, 1 << 16);
    const compress = try arena.create(flate.Compress);
    compress.* = try .init(&out.writer, try arena.alloc(u8, flate.max_window_len), .gzip, .default);
    try compress.writer.writeAll(bytes);
    try compress.finish();
    return out.written();
}

fn analyzeInsight(ctx: *Context, args: std.json.ObjectMap, _: ?*Page, response: *Response) anyerror!void {
    const report = if (ctx.session.traced) |*its| its else return response.line("No recorded traces found. Record a performance trace so you have Insights to analyze.", .{});
    var out: std.Io.Writer.Allocating = .init(ctx.arena);
    try report.insight(ctx.arena, registry.stringArg(args, "insightSetId") orelse "", registry.stringArg(args, "insightName") orelse "", &out.writer);
    try response.lines.append(ctx.arena, std.mem.trimEnd(u8, out.written(), "\n"));
}
