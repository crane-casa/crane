//! Long Tasks: a task that keeps the event loop for 50 ms or more is told to the windows of its page, with whose script it ran.
//!
//! Spec: https://w3c.github.io/longtasks/#sec-report-long-tasks (specs/w3c/longtasks.md, 4.1)
//!
//! WHEN. HTML 8.1.7.3 step 4.4 has the start and the end of each task of the event loop. They are the ones that Long Animation Frames has
//! taken (dom.frame_timing), so that no task costs a reading of the clock for this: where a task's time is recorded, where an update of
//! the rendering has its own, and where the one script ends that a timer's task is while a frame is open, whose time nobody else keeps
//! (dom.script_timing `finishThePendingScript`). A task shorter than the threshold is a compare there, and nothing here.
//!
//! ONCE. Long Animation Frames has a span of its own for a script and for an event's listeners that run in the middle of a task of
//! another frame's document, one for each root of a page's origins. To a page they are one task: while the time of a whole one is taken
//! (`Current.timed`), what ends inside it is a part, of which nobody is told by itself, and the task's end tells of all of it.
//!
//! WHERE ONE ENDS. "The end" of a document queues its DOMContentLoaded and its load, and "completely finish loading" the load event of the
//! frame that it is in, each a task of its own. The browsers run them as the parser stops, and so does Crane (Document.zig
//! `lifecycleFinishLoading`, which has why). To a page they are what the standard has: a long script of a frame's is the frame's task,
//! and not one of two windows because the page above hears of the frame's load in the same go (`another`).
//!
//! WHOSE. The specification keeps the settings objects of the scripts that a task ran in a set, and asks it for one of three answers: no
//! script's, one window's, or more than one's. That is what an agent has (`Current`), noted where a script entry point is made.
//!
//! TO WHOM. Every window of the page that the task is a document's of. The specification begins with "top-level browsing contexts", those
//! of the event loop, and lets a user agent leave out realms (step 5): Blink tells a task to the frames of its own page alone
//! (core/frame/performance_monitor.cc, PerformanceMonitor::UpdateTaskShouldBeReported), for what another page's script does is no
//! business of a popup's. Gecko and WebKit have no Long Tasks.
//!
//! STATED DEVIATION. For a culprit that is a descendant of another origin, `attribution` says which of the observer's own frames it is
//! in: the outermost one of another origin, which is the last that the observer could see anyway. The specification has the culprit's
//! own container, whose `id`, `name` and `src` are another origin's document's when frames are nested. Blink does as Crane does (core/
//! timing/window_performance.cc, WindowPerformance::SanitizedAttribution: "report the last cross-origin (from observer) frame").

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const agent_hosts = @import("agent_hosts.zig");
const frame_timing = @import("frame_timing.zig");
const navigable_container = @import("navigable_container.zig");
const navigables = @import("navigables.zig");
const performance_timeline = @import("performance_timeline.zig");
const same_object = @import("same_object.zig");

const Instance = runtime.Instance;

/// "The long tasks threshold of 50 ms."
pub const threshold_ms: f64 = 50;

/// A span below this cannot have 50 ms between its two moments once they are coarse, whose grid is 125 us at most
/// (src/hr_time/coarsen.zig); and one above the second has, on every grid.
const shortest_ns: i64 = 49 * std.time.ns_per_ms;
const surely_long_ns: i64 = 51 * std.time.ns_per_ms;

/// What an agent knows of the task that its event loop is at, as far as a report asks.
pub const Current = struct {
    /// The windows whose script ran in it so far: none, one, or more.
    first: ?same_object.Link = null,
    several: bool = false,
    /// Its time is taken as a whole, by the event loop, by an update of the rendering, or as an input event's.
    timed: bool = false,
    /// When it began, on the Browser's clock, where `timed`.
    since: i64 = 0,
    /// It has been told of. (An update of the rendering ends once for each document that it renders.)
    told: bool = false,

    /// A script entry point of `window`'s was made.
    pub inline fn note(self: *Current, window: *Instance) void {
        if (self.first) |first| {
            if (first.instance == window) return;
            // (Of a task that nobody ended, for its document was gone.)
            if (first.isLive()) {
                self.several = true;
                return;
            }
        }
        self.first = .to(window);
    }
};

/// The agent's of `realm`; null for an agent that was made with no host. BORROWED: as long as the agent.
inline fn currentOf(realm: runtime.Context) ?*Current {
    const host = agent_hosts.ofOwnAgent(realm) orelse return null;
    return &host.script_timing.task;
}

/// A task of `document`'s begins, whose time is taken as a whole. Whoever takes it calls `over` for what this gives when the task is
/// over, whatever became of the document.
pub inline fn taskBegins(document: *Instance, start_ns: i64) ?*Current {
    const current = currentOf(document.ctx) orelse return null;
    current.* = .{ .timed = true, .since = start_ns };
    return current;
}

/// The same for an input event's, which may come in the middle of another task: then it is a part of that one, and null.
pub fn inputBegins(document: *Instance, start_ns: i64) ?*Current {
    const current = currentOf(document.ctx) orelse return null;
    return if (current.timed) null else taskBegins(document, start_ns);
}

/// What follows is a task of its own in the standard, "the end" of `document` or of the frame that it is in, and runs in the one at
/// hand (WHERE ONE ENDS, above). That one is told of here, where it was long already, and what follows begins now. One that was not
/// goes on: the event loop had nothing between the two, and was kept as long as both took.
///
/// In the middle of a script, whose document.close() loads the document, the task is the script's, and goes on behind it.
pub fn another(document: *Instance) void {
    const host = agent_hosts.ofOwnAgent(document.ctx) orelse return;
    const current = &host.script_timing.task;
    if (!current.timed or host.script_timing.len != 0) return;
    const now = frame_timing.nowNs(document);
    if (now - current.since < surely_long_ns) return;
    if (!current.told) report(document, current.*, current.since, now);
    current.* = .{ .timed = true, .since = now };
}

/// The task is over: what is noted from here is another one's.
pub inline fn over(current: ?*Current) void {
    if (current) |of| of.* = .{};
}

/// A task of `document`'s, or of its page's, whose time is taken as a whole has run from `start_ns` to `end_ns` on the Browser's clock:
/// "report long tasks" 4.1, whose step 1 is the caller's.
pub inline fn taskEnded(document: *Instance, start_ns: i64, end_ns: i64) void {
    // 2. "If end time minus start time is less than the long tasks threshold of 50 ms, abort these steps."
    if (end_ns - start_ns >= shortest_ns) {
        @branchHint(.unlikely);
        const current = currentOf(document.ctx) orelse return;
        // (`another` may have told of the first part of it.)
        const since = if (current.timed) current.since else start_ns;
        if (current.told or end_ns - since < shortest_ns) return;
        current.told = true;
        report(document, current.*, since, end_ns);
    }
}

/// A script of `document`'s page, or the listeners of an event of its, ran from `start_ns` to `end_ns`. Where no time is taken of a whole
/// task - a timer's, a posted one's that names no document - that is the task.
pub inline fn partEnded(document: *Instance, start_ns: i64, end_ns: i64) void {
    const current = currentOf(document.ctx) orelse return;
    if (current.timed) return;
    if (end_ns - start_ns >= shortest_ns) {
        @branchHint(.unlikely);
        report(document, current.*, start_ns, end_ns);
    }
    current.* = .{};
}

/// `name`, for one window that a task is told to.
pub const Name = enum {
    unknown,
    self,
    same_origin_ancestor,
    same_origin_descendant,
    same_origin,
    cross_origin_ancestor,
    cross_origin_descendant,
    cross_origin_unreachable,
    multiple_contexts,

    pub fn text(self: Name) []const u8 {
        return switch (self) {
            .unknown => "unknown",
            .self => "self",
            .same_origin_ancestor => "same-origin-ancestor",
            .same_origin_descendant => "same-origin-descendant",
            .same_origin => "same-origin",
            .cross_origin_ancestor => "cross-origin-ancestor",
            .cross_origin_descendant => "cross-origin-descendant",
            .cross_origin_unreachable => "cross-origin-unreachable",
            .multiple_contexts => "multiple-contexts",
        };
    }
};

/// `containerType`: what kind of element the culprit's frame is, or "window" where there is none.
pub const ContainerType = enum { window, iframe, frame, object, embed };

/// A long task as one window is told of it.
pub const Task = struct {
    name: Name,
    start_ns: i64,
    end_ns: i64,
    /// The frame that `attribution` tells of: the element, or null for none.
    container: ?*Instance,
};

noinline fn report(document: *Instance, task: Current, start_ns: i64, end_ns: i64) void {
    @branchHint(.cold);
    // Nobody reads the timeline of an agent that is killed (dom.frame_timing `queueLongAnimationFrameEntry`).
    if (frame_timing.agentKilled(document)) return;
    const window = (interfaces.Document.get_defaultView(document) catch null) orelse return;
    // "Process task's script evaluation environment settings object set to determine name and culpritSettings": what is the same for
    // every window.
    const several: ?Name = if (task.several) .multiple_contexts else if (task.first) |first| if (first.isLive()) null else .unknown else .unknown;
    tell(frame_timing.topWindowOf(window), several, if (task.first) |first| first.instance else null, start_ns, end_ns);
}

/// Step 6 for the window `destination`, and for those of the frames below it. Queueing an entry runs no script - the observers hear of it
/// in a task - so the frames stay what they are meanwhile.
fn tell(destination: *Instance, of_all: ?Name, culprit: ?*Instance, start_ns: i64, end_ns: i64) void {
    const document = (interfaces.Window.get_document(destination) catch null) orelse return;
    if (frame_timing.windowFullyActive(.to(destination))) {
        var task: Task = .{ .name = of_all orelse .unknown, .start_ns = start_ns, .end_ns = end_ns, .container = null };
        if (of_all == null) {
            const found = attribute(destination, culprit.?);
            task.name = found.name;
            if (found.told) |told| task.container = navigable_container.of(told);
        }
        queue(document, &task);
    }
    const allocator = destination.ctx.allocator;
    var children = navigables.childNavigablesInAllTreesOf(document, allocator);
    defer children.deinit(allocator);
    for (children.items) |child| {
        const inner: *Instance = @ptrCast(@alignCast(child.browsing_context.getActiveDocument() orelse continue));
        const window = (interfaces.Document.get_defaultView(inner) catch null) orelse continue;
        tell(window, of_all, culprit, start_ns, end_ns);
    }
}

const Attributed = struct {
    name: Name,
    /// The window whose container is told of, null for none.
    told: ?*Instance,
};

/// Step 6.3.3: how `destination` may know the window `culprit`.
fn attribute(destination: *Instance, culprit: *Instance) Attributed {
    // 7. "If culpritSettings is the same as destinationSettings, set name to "self"."
    if (culprit == destination) return .{ .name = .self, .told = culprit };
    const above = frame_timing.isAncestorWindow(culprit, destination);
    const below = !above and frame_timing.isAncestorWindow(destination, culprit);
    // 8. "Otherwise, if culpritSettings's origin and destinationOrigin are same origin."
    if (sameOrigin(destination, culprit)) return .{ .name = if (above) .same_origin_ancestor else if (below) .same_origin_descendant else .same_origin, .told = culprit };
    // 9. "Otherwise." An ancestor of another origin "is not reported because of security"; of a descendant, the deviation above.
    if (above) return .{ .name = .cross_origin_ancestor, .told = null };
    if (!below) return .{ .name = .cross_origin_unreachable, .told = null };
    var outermost = culprit;
    var at: ?*Instance = culprit;
    while (at) |window| : (at = frame_timing.parentWindowOf(window)) {
        if (window == destination) break;
        if (!sameOrigin(destination, window)) outermost = window;
    }
    return .{ .name = .cross_origin_descendant, .told = outermost };
}

fn sameOrigin(a: *Instance, b: *Instance) bool {
    const first = (interfaces.Window.get_document(a) catch null) orelse return false;
    const second = (interfaces.Window.get_document(b) catch null) orelse return false;
    return frame_timing.documentsSameOrigin(first, second);
}

/// Steps 6.5 and 6.6: the entry, and "queue the PerformanceEntry".
fn queue(document: *Instance, task: *const Task) void {
    const realm = document.ctx;
    if (!realm.hasEngine()) return;
    const timeline = performance_timeline.timelineOf(realm) orelse return;
    // The two moments as this window's clock has them: the entry's own duration is what is long, or not.
    if (frame_timing.relativeTimeMs(realm, task.end_ns) - frame_timing.relativeTimeMs(realm, task.start_ns) < threshold_ms) return;
    const entry = performance_timeline.createLongTask(realm, task) catch return;
    const generation = runtime.SlabAllocator.generationOf(entry);
    // One that no buffer and no observer kept is the caller's to free.
    defer entry.releaseIfUnwrapped(generation);
    performance_timeline.queueEntry(timeline, entry) catch {};
}
