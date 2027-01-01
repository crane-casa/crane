//! The Performance domain on page sessions (lane cdph, P4; design 1.4 "A" and 3.11):
//! enabled per session, as Puppeteer asks of each page, and getMetrics, which its
//! `page.metrics()` sends (GitHub #1001).
//!
//! Blink's InspectorPerformanceAgent (third_party/blink/renderer/core/inspector/
//! inspector_performance_agent.cc, Chrome 160.0.8195.19; BSD-3, reproduced, not copied):
//! the names, their order, their units, and that there are none while the domain is
//! disabled. The counts are the renderer's, as Blink's instance counters are, and the
//! durations are since the domain was enabled. The scripts, the style and the layouts are
//! those of the page's own tasks and updates of the rendering: what a client evaluates,
//! and what that asks for, is in the time of its commands. A metric of Chrome's that Crane
//! does not measure is not there - nothing is said to be 0 that nobody counted.

const std = @import("std");
const runtime = @import("runtime");
const engine = @import("engine");
const dom = @import("dom");
const BrowserSide = @import("../browser_side.zig").BrowserSide;
const PageSession = @import("../page_session.zig").PageSession;
const frames = @import("../frames.zig");
const protocol = @import("../protocol/root.zig");
const Perf = protocol.Performance;
const Totals = dom.frame_timing.Totals;

/// Per-session state of the domain.
pub const State = struct {
    enabled: bool = false,
    /// What had run when it was enabled.
    before: Totals = .{},
};

pub fn enable(session: *PageSession, params: Perf.enable.Params) !Perf.enable.Result {
    // Crane measures the time that passes, not the thread's.
    if ((params.timeDomain orelse .timeTicks) != .timeTicks) return session.fail(if (session.states.Performance.enabled) "Cannot change time domain while performance metrics collection is enabled." else "Thread time is not supported on this platform.");
    start(session);
    return .{};
}

fn start(session: *PageSession) void {
    const state = &session.states.Performance;
    if (state.enabled) return;
    state.* = .{ .enabled = true, .before = dom.frame_timing.totalsOf(session.browser.?.scope) };
}

pub fn disable(session: *PageSession, params: Perf.disable.Params) !Perf.disable.Result {
    _ = params;
    session.states.Performance.enabled = false;
    return .{};
}

pub fn getMetrics(session: *PageSession, _: Perf.getMetrics.Params) !Perf.getMetrics.Result {
    return .{ .metrics = if (session.states.Performance.enabled) try metricsOf(session, session.arena.?) else &.{} };
}

/// The Browser's `console.timeStamp()` listener: a session that has the domain enabled is told the tab's metrics, with the label for a
/// title (InspectorPerformanceAgent::ConsoleTimeStamp).
pub fn listener(side: *BrowserSide) dom.console_stamps.Listener {
    return .{ .context = side, .wants = wants, .stamped = stamped };
}

fn wants(context: *anyopaque, window: *runtime.Instance) bool {
    const side: *BrowserSide = @ptrCast(@alignCast(context));
    const tab = (dom.browser_state.browsingContextOf(window) orelse return false).getTop().id;
    if (side.recorderOf(.time_stamp) != null) return true;
    return for (side.sessions.items) |session| {
        if (session.tab == tab and session.states.Performance.enabled) break true;
    } else false;
}

fn stamped(context: *anyopaque, window: *runtime.Instance, label: []const u8) void {
    const side: *BrowserSide = @ptrCast(@alignCast(context));
    const frame = dom.browser_state.browsingContextOf(window) orelse return;
    const tab = frame.getTop().id;
    if (side.recorderOf(.time_stamp)) |recorder| recorder.mark(.{ .time_stamp = .{ .frame = frame.id, .message = label } }, dom.trace.nowNs());
    var arena_state: std.heap.ArenaAllocator = .init(side.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    for (side.sessions.items) |session| {
        if (session.tab != tab or !session.states.Performance.enabled) continue;
        session.emit(Perf.metrics, .{ .metrics = metricsOf(session, arena) catch return, .title = label });
    }
}

/// What the domain knows of the tab, in `arena`.
fn metricsOf(session: *PageSession, arena: std.mem.Allocator) ![]const Perf.Metric {
    const state = &session.states.Performance;
    const scope = session.browser.?.scope;
    var out: Metrics = .{ .arena = arena };
    try out.add("Timestamp", frames.monotonicSeconds());
    var counts: Counts = .{};
    scope.slab.forEachLive(&counts, Counts.visit);
    try out.add("Documents", counts.documents);
    try out.add("Frames", if (dom.browser_state.existingNavigablesIn(scope)) |navigables| navigables.live.items.len else 0);
    try out.add("JSEventListeners", counts.listeners);
    try out.add("Nodes", counts.nodes);
    const now = dom.frame_timing.totalsOf(scope);
    try out.add("LayoutCount", now.layouts - state.before.layouts);
    try out.add("RecalcStyleCount", now.styles - state.before.styles);
    const spent: Spent = .{ .before = &state.before, .now = &now };
    try out.add("LayoutDuration", spent.on(.layout));
    try out.add("RecalcStyleDuration", spent.on(.style));
    try out.add("DevToolsCommandDuration", spent.on(.command));
    try out.add("ScriptDuration", spent.on(.script));
    const tasks = spent.on(.task) + spent.on(.command);
    try out.add("TaskDuration", tasks);
    try out.add("TaskOtherDuration", @max(0, tasks - spent.on(.layout) - spent.on(.style) - spent.on(.command) - spent.on(.script)));
    const realm = frames.mainRealmOf(frames.navigable(session, session.tab) orelse return out.list.items) orelse return out.list.items;
    if (realm.agent) |agent| {
        const heap = engine.heapStatistics(agent);
        try out.add("JSHeapUsedSize", heap.used);
        try out.add("JSHeapTotalSize", heap.total);
    }
    // Both moments on Timestamp's clock.
    const origin = originOf(realm) orelse return out.list.items;
    const loaded = if (dom.performance_timeline.loadTimingOf(realm)) |timing| timing.dom_content_loaded_event_start else 0;
    try out.add("DomContentLoaded", if (loaded != 0) origin + loaded / std.time.ms_per_s else 0);
    try out.add("NavigationStart", origin);
    return out.list.items;
}

/// The time origin of `realm`'s global, which is when the navigation that made its document
/// began, in seconds. Null for a Browser that has a clock of its own.
fn originOf(realm: runtime.Context) ?f64 {
    _ = dom.performance_timeline.now(realm);
    const origin = (realm.relative_clock orelse return null).on_process_clock orelse return null;
    return @as(f64, @floatFromInt(origin.*)) / std.time.ns_per_s;
}

/// What the renderer has spent between two moments, in seconds.
const Spent = struct {
    before: *const Totals,
    now: *const Totals,

    fn on(self: Spent, kind: Totals.Kind) f64 {
        return @as(f64, @floatFromInt(self.now.ns.get(kind) - self.before.ns.get(kind))) / std.time.ns_per_s;
    }
};

const Metrics = struct {
    arena: std.mem.Allocator,
    list: std.ArrayListUnmanaged(Perf.Metric) = .empty,

    fn add(self: *Metrics, name: []const u8, value: anytype) !void {
        const number: f64 = if (@TypeOf(value) == f64) value else @floatFromInt(value);
        try self.list.append(self.arena, .{ .name = name, .value = number });
    }
};

/// What the renderer has, detached or not, until it is collected.
const Counts = struct {
    documents: usize = 0,
    nodes: usize = 0,
    listeners: usize = 0,

    fn visit(self: *Counts, instance: *runtime.Instance) void {
        if (dom.instance_bridge.getNodeBase(instance)) |node| {
            self.nodes += 1;
            if (node.node_type == dom.NodeBase.DOCUMENT_NODE) self.documents += 1;
        }
        self.listeners += dom.event_listener_types.countListeners(instance);
    }
};

// ============================================================================
// What the browser keeps for the tab's next page (GH #420, #691; page_domains.Kept)
// ============================================================================

/// Whether the domain is enabled.
pub const Kept = struct { enabled: bool = false };

pub fn keep(session: *PageSession, _: std.mem.Allocator) std.mem.Allocator.Error!Kept {
    return .{ .enabled = session.states.Performance.enabled };
}

pub fn restore(session: *PageSession, kept: *const Kept) void {
    if (kept.enabled) start(session);
}
