//! What the devtools side of a Browser writes into a trace while a client records one (dom.trace; GitHub #415), on the Browser's
//! thread: the milestones of its pages' loads and what becomes of their requests. The page's own work - its tasks, scripts, styles,
//! layouts and marks - is written where it is done.
//!
//! Chrome tells the moments of a load as they come (blink's DocumentLoadTiming and DocumentTiming); here they are told once the
//! document has them, each at its own moment, which is what "R" says in the trace.

const std = @import("std");
const runtime = @import("runtime");
const dom = @import("dom");
const platform = @import("platform");
const interfaces = @import("interfaces");
const fetch = @import("fetch");
const html = @import("html");
const frames = @import("frames.zig");
const host_bridge = @import("host_bridge.zig");
const NodeIds = @import("node_ids.zig").NodeIds;
const network_events = @import("network_events.zig");
const json_rpc = @import("json_rpc.zig");
const BrowserSide = @import("browser_side.zig").BrowserSide;
const trace_pictures = @import("trace_pictures.zig");

const Allocator = std.mem.Allocator;
const BrowsingContext = html.window.browsing_context.BrowsingContext;
const InternalRequest = fetch.internal.InternalRequest;
const Recorder = dom.trace.Recorder;
const LoadMoment = dom.trace.LoadMoment;

fn on(side: *const BrowserSide, kind: dom.trace.Kind) ?*Recorder {
    return dom.trace.on((side.browser orelse return null).scope, kind);
}

fn nowNs() i64 {
    return @intCast(platform.monotonicNow().ns);
}

// ----------------------------------------------------------------------------
// Loads
// ----------------------------------------------------------------------------

/// Behind the other hearers' own bookkeeping, which knows the document's loader.
pub fn onMilestone(side: *BrowserSide, milestone: *const host_bridge.Milestone) void {
    const browser = side.browser orelse return;
    if (browser.scope.trace.load(.acquire) == null) return;
    switch (milestone.event) {
        .started => if (on(side, .frame_started_loading)) |recorder| recorder.mark(.{ .frame_started_loading = .{ .frame = milestone.navigable_id } }, nowNs()),
        .committed => |c| {
            trace_pictures.look(side, milestone.navigable_id);
            if (c.kind != .initialization) committed(side, frameOf(side, milestone.navigable_id) orelse return, c.url);
        },
        .dom_content_loaded => {
            const bc = frameOf(side, milestone.navigable_id) orelse return;
            moments(side, bc, &.{ .dom_loading, .dom_interactive, .dom_content_loaded_event_start, .dom_content_loaded_event_end });
            if (on(side, .mark_dom_content)) |recorder| recorder.mark(.{ .mark_dom_content = .{ .frame = bc.id, .page = bc.getTop().id } }, nowNs());
        },
        .load => {
            const bc = frameOf(side, milestone.navigable_id) orelse return;
            moments(side, bc, &.{ .dom_complete, .load_event_start, .load_event_end });
            if (on(side, .mark_load)) |recorder| recorder.mark(.{ .mark_load = .{ .frame = bc.id, .page = bc.getTop().id } }, nowNs());
        },
        .painted => |painted| {
            const bc = frameOf(side, milestone.navigable_id) orelse return;
            const navigation = if (frames.of(browser)) |known| known.loaderOf(bc) else 0;
            switch (painted.what) {
                .first => if (on(side, .first_paint)) |recorder| recorder.mark(.{ .first_paint = .{ .frame = bc.id, .navigation = navigation } }, painted.at_ns),
                .contentful => if (on(side, .first_contentful_paint)) |recorder| recorder.mark(.{ .first_contentful_paint = .{ .frame = bc.id, .navigation = navigation } }, painted.at_ns),
            }
        },
        .largest_painted => |painted| if (on(side, .largest_contentful_paint)) |recorder| {
            const bc = frameOf(side, milestone.navigable_id) orelse return;
            const element: *runtime.Instance = @ptrCast(@alignCast(painted.element));
            const ids = browser.scope.of(NodeIds) catch return;
            var name = interfaces.Node.get_nodeName(element) catch return;
            defer name.deinit(element.ctx.allocator);
            recorder.mark(.{ .largest_contentful_paint = .{
                .frame = bc.id,
                .navigation = if (frames.of(browser)) |known| known.loaderOf(bc) else 0,
                .is_main = bc.parent == null,
                .node = ids.idOf(element) catch return,
                .name = name.asSlice(),
                .size = painted.size,
                .index = painted.index,
                .is_picture = painted.is_picture,
            } }, painted.at_ns);
        },
        .navigable_destroyed => if (on(side, .frame_deleted)) |recorder| recorder.mark(.{ .frame_deleted = .{ .frame = milestone.navigable_id } }, nowNs()),
        else => {},
    }
}

fn frameOf(side: *BrowserSide, navigable: u64) ?*BrowsingContext {
    const navigables = dom.browser_state.existingNavigablesIn(side.browser.?.scope) orelse return null;
    return navigables.byId(navigable);
}

fn committed(side: *BrowserSide, bc: *BrowsingContext, url: []const u8) void {
    const realm = frames.mainRealmOf(bc) orelse return;
    const now = nowNs();
    const loader = if (frames.of(side.browser.?)) |known| known.loaderOf(bc) else 0;
    if (on(side, .navigation_start)) |recorder| {
        recorder.mark(.{ .navigation_start = .{ .frame = bc.id, .navigation = loader, .url = url, .is_main = bc.parent == null } }, dom.trace.momentOf(realm, 0) orelse now);
    }
    moments(side, bc, &.{ .unload_event_start, .unload_event_end, .fetch_start });
    if (on(side, .commit_load)) |recorder| recorder.mark(.{ .commit_load = .{ .frame = bc.id, .page = bc.getTop().id, .name = bc.target_name, .url = url } }, now);
    frameShows(side, bc, url);
}

/// The frame's document is of `url`.
fn frameShows(side: *BrowserSide, bc: *BrowsingContext, url: []const u8) void {
    const recorder = on(side, .frame_committed) orelse return;
    const origin = if (frames.documentOf(bc)) |document| dom.document_origin.shareable(document) catch null else null;
    const is_opaque = if (origin) |its| std.mem.eql(u8, its.serialized orelse "null", "null") else true;
    recorder.mark(.{ .frame_committed = .{ .frame = bc.id, .parent = if (bc.parent) |parent| parent.id else 0, .name = bc.target_name, .url = url, .is_opaque = is_opaque } }, nowNs());
}

/// Those of `list` that the document of `bc` has.
fn moments(side: *BrowserSide, bc: *BrowsingContext, list: []const LoadMoment) void {
    const recorder = on(side, .load_moment) orelse return;
    const realm = frames.mainRealmOf(bc) orelse return;
    for (list) |what| {
        const ms = momentMs(realm, what) orelse continue;
        recorder.mark(.{ .load_moment = .{ .frame = bc.id, .what = what } }, dom.trace.momentOf(realm, ms) orelse continue);
    }
}

/// When `what` was in the document of `realm`'s window, in its own time; null: it has not been.
fn momentMs(realm: runtime.Context, what: LoadMoment) ?f64 {
    const load = dom.performance_timeline.loadTimingOf(realm) orelse return null;
    const ms = switch (what) {
        .fetch_start => if (dom.performance_timeline.navigationEntryOf(realm)) |entry| interfaces.PerformanceResourceTiming.get_fetchStart(entry) catch 0 else 0,
        .response_end => if (dom.performance_timeline.navigationEntryOf(realm)) |entry| interfaces.PerformanceResourceTiming.get_responseEnd(entry) catch 0 else 0,
        inline else => |tag| @field(load, @tagName(tag)),
    };
    return if (ms == 0) null else ms;
}

/// The frames that the tabs have as a client begins to record: DevTools takes a frame for the page's own only where somebody has
/// said whose it is.
pub const FramesTask = struct {
    side: *BrowserSide,

    pub fn post(side: *BrowserSide) void {
        const task = side.allocator.create(FramesTask) catch return;
        task.* = .{ .side = side.retain() };
        _ = host_bridge.postSessionMessage(side.host, task, run, drop);
    }

    fn run(context: ?*anyopaque, browser: *host_bridge.Browser) void {
        const task: *FramesTask = @ptrCast(@alignCast(context.?));
        defer drop(context);
        if (task.side.uninstalled or task.side.browser == null) return;
        const tabs = host_bridge.listTabs(browser, task.side.allocator) catch return;
        defer host_bridge.freeTabs(task.side.allocator, tabs);
        for (tabs) |tab| framesIn(task.side, frameOf(task.side, tab.id) orelse continue);
    }

    /// The frames in `bc`'s document, and in theirs.
    fn framesIn(side: *BrowserSide, bc: *BrowsingContext) void {
        const document = frames.documentOf(bc) orelse return;
        var children = dom.navigables.childNavigablesInAllTreesOf(document, side.allocator);
        defer children.deinit(side.allocator);
        for (children.items) |child| {
            const inner = frames.documentOf(child.browsing_context) orelse continue;
            const url = interfaces.Document.get_URL(inner) catch continue;
            defer inner.ctx.allocator.free(url);
            frameShows(side, child.browsing_context, url);
            framesIn(side, child.browsing_context);
        }
    }

    fn drop(context: ?*anyopaque) void {
        const task: *FramesTask = @ptrCast(@alignCast(context.?));
        const side = task.side;
        side.allocator.destroy(task);
        side.release();
    }
};

/// What the engine says of its own work begins, or ends (BrowserHost.engine_trace), on the Browser's thread, and beside whatever script runs on
/// there or stands in a dialog.
pub const EngineTask = struct {
    side: *BrowserSide,
    /// Which recording it is for.
    recording: u64,
    begins: bool,
    /// Of one that begins.
    pictures: ?trace_pictures.Pictures,
    has_run: bool = false,

    pub fn post(side: *BrowserSide, recording: u64, begins: bool, pictures: ?trace_pictures.Pictures) void {
        const task = side.allocator.create(EngineTask) catch return if (!begins) side.tracer.stopFor(recording);
        task.* = .{ .side = side.retain(), .recording = recording, .begins = begins, .pictures = pictures };
        _ = host_bridge.postSessionMessageBesideDialogs(side.host, task, run, drop, host_bridge.always);
    }

    fn run(context: ?*anyopaque, browser: *host_bridge.Browser) void {
        const task: *EngineTask = @ptrCast(@alignCast(context.?));
        defer drop(context);
        const side = task.side;
        if (side.uninstalled or side.browser == null) return;
        task.has_run = true;
        if (task.begins) {
            if (task.pictures) |pictures| trace_pictures.begin(side, browser, pictures);
            return side.host.engine_trace.begin(browser, &side.tracer);
        }
        trace_pictures.end(side);
        side.host.engine_trace.end(browser, .{ .context = side, .recording = task.recording, .run = isOver });
    }

    fn isOver(context: *anyopaque, recording: u64) void {
        const side: *BrowserSide = @ptrCast(@alignCast(context));
        side.tracer.stopFor(recording);
    }

    fn drop(context: ?*anyopaque) void {
        const task: *EngineTask = @ptrCast(@alignCast(context.?));
        const side = task.side;
        // There is no Browser to ask: nothing more comes.
        if (!task.begins and !task.has_run) side.tracer.stopFor(task.recording);
        side.allocator.destroy(task);
        side.release();
    }
};

// ----------------------------------------------------------------------------
// Requests
// ----------------------------------------------------------------------------

/// `request`, which the observer has numbered `id`, starts, or goes on where it was sent to.
pub fn requestStarts(side: *BrowserSide, request: *const InternalRequest, id: u64, frame: u64) void {
    const now = nowNs();
    if (request.navigation_id != 0) if (on(side, .resource_will_send)) |recorder| recorder.mark(.{ .resource_will_send = .{ .request = id } }, now);
    if (on(side, .resource_send)) |recorder| recorder.mark(.{ .resource_send = .{
        .request = id,
        .frame = frame,
        .url = request.currentUrl(),
        .method = request.method,
        .type = @tagName(network_events.resourceTypeOf(request)),
        .priority = @tagName(network_events.priorityOf(request)),
    } }, now);
}

pub fn wantsResponse(side: *const BrowserSide) bool {
    return on(side, .resource_response) != null;
}

pub fn responded(side: *BrowserSide, id: u64, frame: u64, head: *const network_events.Head) void {
    const recorder = on(side, .resource_response) orelse return;
    const response = head.toResponse();
    var headers: json_rpc.Compiled = .{ .allocator = side.allocator };
    defer headers.deinit();
    writeHeaders(&headers, &head.headers) catch return;
    var timing: json_rpc.Compiled = .{ .allocator = side.allocator };
    defer timing.deinit();
    if (response.timing) |its| timing.write(its) catch return;
    recorder.mark(.{ .resource_response = .{
        .request = id,
        .frame = frame,
        .status = head.status,
        .mime_type = head.mime_type,
        .protocol = response.protocol orelse "",
        .head_size = std.math.lossyCast(u32, response.encodedDataLength),
        .connection = std.math.lossyCast(i64, response.connectionId),
        .reused = response.connectionReused,
        .from_cache = response.fromDiskCache orelse false,
        .from_worker = response.fromServiceWorker orelse false,
        .received_ms = head.received,
        .headers = headers.out.items,
        .timing = timing.out.items,
    } }, nowNs());
}

fn writeHeaders(out: *json_rpc.Compiled, headers: *const std.json.ObjectMap) Allocator.Error!void {
    try out.byte('[');
    for (headers.keys(), headers.values(), 0..) |name, value, i| {
        if (i != 0) try out.byte(',');
        try out.write(.{ .name = name, .value = value.string });
    }
    try out.byte(']');
}

pub fn received(side: *BrowserSide, id: u64, frame: u64, length: u64) void {
    const recorder = on(side, .resource_data) orelse return;
    recorder.mark(.{ .resource_data = .{ .request = id, .frame = frame, .length = length } }, nowNs());
}

/// `encoded`: the bytes that came over the network for it; `decoded`: those of its body.
pub fn finished(side: *BrowserSide, id: u64, failed: bool, encoded: u64, decoded: u64) void {
    const recorder = on(side, .resource_finish) orelse return;
    recorder.mark(.{ .resource_finish = .{ .request = id, .failed = failed, .encoded = encoded, .decoded = decoded } }, nowNs());
}
