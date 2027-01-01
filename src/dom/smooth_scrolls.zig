//! The smooth scrolls that go on (CSSOM View 1, 3.1 "perform a scroll" and "smooth scroll"; CSS Overflow 3, `scroll-behavior`; GitHub #1406): a box that is told to go
//! somewhere smoothly is moved a part of the way in each update of the rendering, before its scroll steps, until it is there. So a page hears a `scroll` in each frame
//! and one `scrollend` after the last, and reads the old place right after its call, as in the three browsers.
//!
//! "In a user-agent-defined fashion over a user-agent-defined amount of time": 1 ms a pixel and no more than 200 ms, along the curve of `ease`, as Safari 27.3 has it. Chrome
//! 160 takes sqrt(pixels) / 60 s and no more than 1.5 s, Firefox 162 a spring of 0.2 to 1 s. The shortest of the three, for whoever scrolls waits for the end: a test, an agent
//! that is to click what comes into view. With `prefers-reduced-motion: reduce` there is no smooth scroll, as in Firefox (docs/deviations.md).
//!
//! Every other scroll of the box ends it where it is ("abort any ongoing smooth scroll for box"). A layout does not: what comes above what is seen moves the rest of the way
//! along, and where there is less of it, it stops at the end.
//!
//! The list is the tab's, beside its animations (browser/rendering.zig `Frames`), and ends with the tab's page: so do the promises that wait.

const std = @import("std");
const Allocator = std.mem.Allocator;
const invariant = @import("invariant");
const runtime = @import("runtime");
const platform = @import("platform");
const engine = @import("engine");
const interfaces = @import("interfaces");
const same_object = @import("same_object.zig");
const scroll_events = @import("scroll_events.zig");
const scroll_promises = @import("scroll_promises.zig");
const update_the_rendering = @import("update_the_rendering.zig");
const easing = @import("animations/easing.zig");

const Instance = runtime.Instance;
const Link = same_object.Link;
const Point = platform.Point;

/// What the caller says of the way there (ScrollOptions `behavior`).
pub const Behavior = enum {
    /// As the style of the box says.
    auto,
    instant,
    smooth,

    pub fn of(given: ?@import("enums").ScrollBehavior) Behavior {
        return switch (given orelse return .auto) {
            ._auto_ => .auto,
            ._instant_ => .instant,
            ._smooth_ => .smooth,
        };
    }
};

const ns_a_px = std.time.ns_per_ms;
const most_ns = 200 * std.time.ns_per_ms;
const curve: easing.Function = .{ .cubic = .{ 0.25, 0.1, 0.25, 1 } };

/// One box on its way.
const Running = struct {
    document: Link,
    /// An element of it; null for its viewport.
    element: ?Link,
    from: Point,
    to: Point,
    /// Where it was put last.
    at: Point,
    begun_ns: i64,
    takes_ns: i64,
    /// The call of a page's that it is of (`openCall`); 0 for any other.
    call: u32,

    fn isLive(self: *const Running) bool {
        return self.document.isLive() and if (self.element) |element| element.isLive() else true;
    }

    fn isOf(self: *const Running, document: *Instance, element: ?*Instance) bool {
        return self.isLive() and self.document.instance == document and (if (self.element) |own| own.instance else null) == element;
    }

    fn placeAt(self: *const Running, now_ns: i64) Point {
        const part = @as(f64, @floatFromInt(@max(0, now_ns - self.begun_ns))) / @as(f64, @floatFromInt(self.takes_ns));
        if (part >= 1) return self.to;
        const way = easing.evaluateFunction(curve, part, false);
        return .{ .x = self.from.x + (self.to.x - self.from.x) * way, .y = self.from.y + (self.to.y - self.from.y) * way };
    }

    fn isOver(self: *const Running, now_ns: i64) bool {
        return now_ns - self.begun_ns >= self.takes_ns;
    }
};

/// A promise that waits for all that its call began. Its hold has an address, so each is a block of its own.
const Waiting = struct {
    call: u32,
    interrupted: bool = false,
    promise: scroll_promises.Held,
};

pub const Registry = struct {
    allocator: Allocator,
    running: std.ArrayList(Running) = .empty,
    waiting: std.ArrayList(*Waiting) = .empty,
    calls: u32 = 0,
    open_call: u32 = 0,

    pub fn init(allocator: Allocator) Registry {
        return .{ .allocator = allocator };
    }

    /// The page ends, before its realm.
    pub fn endPage(self: *Registry) void {
        self.running.clearAndFree(self.allocator);
        for (self.waiting.items) |one| self.letGo(one);
        self.waiting.clearAndFree(self.allocator);
    }

    pub fn deinit(self: *Registry) void {
        self.endPage();
    }

    /// The realm of a frame ends, and leaves the promises of its scrolls as they are.
    pub fn windowDestroyed(self: *Registry, realm: runtime.Context) void {
        var i = self.running.items.len;
        while (i > 0) {
            i -= 1;
            const one = self.running.items[i];
            if (!one.isLive() or one.document.instance.ctx == realm) _ = self.running.orderedRemove(i);
        }
        i = self.waiting.items.len;
        while (i > 0) {
            i -= 1;
            if (self.waiting.items[i].promise.realm == realm) self.letGo(self.waiting.orderedRemove(i));
        }
    }

    fn letGo(self: *Registry, one: *Waiting) void {
        one.promise.drop();
        self.allocator.destroy(one);
    }

    fn indexOf(self: *const Registry, document: *Instance, element: ?*Instance) ?usize {
        for (self.running.items, 0..) |*one, i| if (one.isOf(document, element)) return i;
        return null;
    }

    fn runs(self: *const Registry, call: u32) bool {
        for (self.running.items) |one| if (one.call == call) return true;
        return false;
    }

    /// The box at `index` goes no further.
    fn remove(self: *Registry, index: usize, interrupted: bool) void {
        const call = self.running.orderedRemove(index).call;
        if (call == 0) return;
        for (self.waiting.items, 0..) |one, i| if (one.call == call) {
            one.interrupted = one.interrupted or interrupted;
            if (self.runs(call)) return;
            _ = self.waiting.orderedRemove(i);
            one.promise.settle(one.interrupted);
            self.allocator.destroy(one);
            return;
        };
    }
};

fn registryOf(document: *Instance) ?*Registry {
    return update_the_rendering.smoothScrolls(document.ctx);
}

/// Whether `element`, or the page of `document`, goes smoothly where it is told to go with `behavior`. Its style is computed.
pub fn isWanted(document: *Instance, element: ?*Instance, behavior: Behavior) bool {
    if (platform.capabilities.layout == .unsupported) return false;
    switch (behavior) {
        .instant => return false,
        .smooth => {},
        // (The viewport has that of the root element, and not of the body: CSS Overflow 3 3.3.)
        .auto => {
            const styled = element orelse (interfaces.Document.get_documentElement(document) catch null) orelse return false;
            // (A page that scrolls a box again and again reads one style: it is the last one most often.)
            const held = (@import("style/engine.zig").scriptStyle(styled, null) catch return false) orelse return false;
            defer held.release();
            if (held.style.keyword(.scroll_behavior) != .smooth) return false;
        },
    }
    return @import("style/hooks.zig").mediaValues(document).prefers_reduced_motion != .reduce;
}

/// `element` of `document`, or its page, goes from `from`, where it is, to `to`, where it can be: in the frames that come. Whatever moved it before has ended (`end`).
/// False: there are no frames here, or no memory, and the caller puts it there at once.
pub fn begin(document: *Instance, element: ?*Instance, from: Point, to: Point) bool {
    const registry = registryOf(document) orelse return false;
    // (With the last refresh of the display, so that the next frame has gone a whole one.)
    const begun = update_the_rendering.latestRefresh(document.ctx) orelse return false;
    const px = @max(@abs(to.x - from.x), @abs(to.y - from.y));
    registry.running.append(registry.allocator, .{
        .document = .to(document),
        .element = if (element) |one| .to(one) else null,
        .from = from,
        .to = to,
        .at = from,
        .begun_ns = begun,
        .takes_ns = @max(1, std.math.lossyCast(i64, @min(px * ns_a_px, most_ns))),
        .call = registry.open_call,
    }) catch return false;
    update_the_rendering.requestFrame(document);
    return true;
}

/// Somebody else scrolls it, or is about to: it goes no further.
pub fn end(document: *Instance, element: ?*Instance) void {
    const registry = registryOf(document) orelse return;
    if (registry.running.items.len == 0) return;
    registry.remove(registry.indexOf(document, element) orelse return, true);
}

/// Where it is on its way to; null for one that is not.
pub fn goal(document: *Instance, element: ?*Instance) ?Point {
    const registry = registryOf(document) orelse return null;
    if (registry.running.items.len == 0) return null;
    return registry.running.items[registry.indexOf(document, element) orelse return null].to;
}

/// Whether something in `document` is on its way.
pub fn anyIn(document: *Instance) bool {
    const registry = registryOf(document) orelse return false;
    for (registry.running.items) |*one| if (one.isLive() and one.document.instance == document) return true;
    return false;
}

/// The same of the whole tab that `document` is in.
pub fn anyInTab(document: *Instance) bool {
    const registry = registryOf(document) orelse return false;
    for (registry.running.items) |*one| if (one.isLive()) return true;
    return false;
}

/// A frame of `document`: each box of it goes to where it is at that time. Its `scroll` and its `scrollend` are those of the scroll steps that follow.
pub fn advance(document: *Instance, frame: update_the_rendering.Frame) void {
    const registry = registryOf(document) orelse return;
    var i: usize = 0;
    while (i < registry.running.items.len) {
        const one = registry.running.items[i];
        if (!one.isLive()) {
            registry.remove(i, true);
            continue;
        }
        if (one.document.instance != document) {
            i += 1;
            continue;
        }
        const element = if (one.element) |own| own.instance else null;
        const is_over = one.isOver(frame.timestamp_ns);
        // (A layout is made for it, which may run no script, and changes nothing of this list.)
        const now = moved(&registry.running.items[i], element, frame.timestamp_ns) orelse {
            // Its box is gone: nothing ends, for nothing of it is scrolled (Chrome and Safari; Firefox goes on).
            registry.remove(i, true);
            continue;
        };
        const target = element orelse document;
        if (now.x != one.at.x or now.y != one.at.y) scroll_events.noteStep(document, target);
        if (!is_over) {
            update_the_rendering.requestFrame(document);
            i += 1;
            continue;
        }
        scroll_events.noteEnd(document, target);
        registry.remove(i, false);
        // What it snaps to may have moved since it was told where that is.
        @import("html").scroll_snap.letGo(target);
    }
}

/// Moves `one` to where it is at `now_ns`. Where that is, or null where it has no box that scrolls.
fn moved(one: *Running, element: ?*Instance, now_ns: i64) ?Point {
    const reads = @import("html").layout_reads;
    const document = one.document.instance;
    if (element) |box| {
        const metrics = reads.layoutBox(box) orelse return null;
        if (!metrics.flags.scroll_container) return null;
    }
    const before = reads.positionOf(document, element) orelse return null;
    if (before.x != one.at.x or before.y != one.at.y) {
        // It has lost its place with its box, which is another one now.
        if (before.x == 0 and before.y == 0) return null;
        // A layout moved it, and nobody else did: along with what is seen, where it could be where it was put. Else there is less of it.
        const back = reads.putAt(document, element, one.at) orelse return null;
        if (back.x != before.x or back.y != before.y) {
            const by: Point = .{ .x = before.x - one.at.x, .y = before.y - one.at.y };
            one.from = .{ .x = one.from.x + by.x, .y = one.from.y + by.y };
            one.to = .{ .x = one.to.x + by.x, .y = one.to.y + by.y };
        }
    }
    one.at = reads.putAt(document, element, one.placeAt(now_ns)) orelse return null;
    return one.at;
}

// ============================================================================
// The promises
// ============================================================================

/// A page calls a method that scrolls, `this` a Window or an element: what it begins from here on is of this call, until `promiseOf`.
pub fn openCall(this: *Instance) u32 {
    const registry = registryOf(this) orelse return 0;
    registry.calls = @max(1, registry.calls +% 1);
    registry.open_call = registry.calls;
    return registry.calls;
}

/// What the method returns: the promise that is resolved once nothing of `call` goes on (CSSOM View 3.1, steps 3 to 7). OWNED by the caller.
pub fn promiseOf(this: *Instance, call: u32) !runtime.JSValue {
    const registry = registryOf(this) orelse return scroll_promises.settled(this);
    registry.open_call = 0;
    if (!registry.runs(call)) return scroll_promises.settled(this);
    try registry.waiting.ensureUnusedCapacity(registry.allocator, 1);
    const one = try registry.allocator.create(Waiting);
    errdefer registry.allocator.destroy(one);
    one.* = .{ .call = call, .promise = .{ .realm = this.ctx } };
    const result = try one.promise.make(this);
    registry.waiting.appendAssumeCapacity(one);
    return result;
}
