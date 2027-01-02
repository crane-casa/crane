//! CSS Scroll Snap 1: where a scroll container comes to rest (GitHub #1656). dom.style.scroll_snaps has what in a document snaps and what it snaps to; the boxes are
//! asked of the renderer each time that something is to snap, so nothing here has to be kept up with a layout.
//!
//! - Whoever scrolls a box asks first where a scroll that would end somewhere comes to rest (`restingPlace`), and scrolls there: the scrolls of Crane are made at once,
//!   so a page hears one `scroll` and one `scrollend`, both of the place where the box rests. A finger that is on the page still scrolls freely (`dom.scroll_events
//!   .isHeld`), and the box snaps when it lifts (`letGo`).
//! - A layout moves what was snapped, so each question of where something is, or of how far it is scrolled, begins with a look whether there was one (`settle`): the box
//!   goes with what it was snapped to (4.1.3). So does a box that was never looked at: it rests on its first item as the page opens.
//!
//! The specification leaves the choice of a snap position to the browser (6: "intentionally left mostly undefined"). What the three do, and this does:
//!
//! - An absolute scroll takes the nearest one. With `proximity` it stays where it would end if none is within a third of the snapport (Blink's kProximityRatio; Gecko
//!   has 200px, WebKit three tenths).
//! - A relative one with an end - scrollBy(), a wheel, a page - takes the nearest to its end that lies in its direction, and none behind the first one whose
//!   `scroll-snap-stop` says `always`. Gecko does so for a wheel. Chrome has a turn of the wheel end where it is nearest: one notch over sections as high as the window
//!   leaves the page where it was, and what is behind the first one is never seen by who turns the wheel once and looks (an agent), which 6.2 rules out: "user agents must ensure
//!   that a user can escape a snap position, regardless of the scroll method".
//! - One without an end - an arrow key - takes the next one in its direction.
//! - Each axis has its own (`both`), or both have one box's (`pair`). A position is one only where its box is in view on the other axis (5.2.1).

const std = @import("std");
const runtime = @import("runtime");
const platform = @import("platform");
const interfaces = @import("interfaces");
const css = @import("css");
const dom = @import("dom");
const focus = @import("focus.zig");
const platform_state = @import("platform_state.zig");
const scrolling = @import("scrolling.zig");

const Allocator = std.mem.Allocator;
const Instance = runtime.Instance;
const Point = platform.Point;
const LayoutNode = platform.LayoutNode;
const layout_source = dom.layout_source;
const ScrollSnaps = dom.style.scroll_snaps.ScrollSnaps;
const Container = dom.style.scroll_snaps.Container;
const whatItIsIn = dom.style.engine.whatItIsIn;

/// What a scroll means to do (6.1).
pub const How = enum {
    /// Absolute: to a place, wherever it comes from.
    to,
    /// Relative, with a direction and an end.
    by,
    /// The same by a page: "eligible snap positions that require scrolling less than or equal to the size of the optimal viewing region should be selected before
    /// any farther away".
    page,
    /// Relative, with a direction alone.
    step,
};

/// What is no more than this from one another is at one place: the sums of a layout differ by less.
const hair = 1.0 / 32.0;

/// The horizontal and the vertical axis.
pub const Axis = u1;
const axes = [2]Axis{ 0, 1 };

const Pair = [2]f64;

fn pairOf(point: Point) Pair {
    return .{ point.x, point.y };
}

/// Where `box`, an element or a document for its page, comes to rest whose scroll goes from `from` and would end at `natural`. That is `natural` for one that
/// does not snap. The caller scrolls it there.
pub fn restingPlace(box: *Instance, from: Point, natural: Point, how: How) Point {
    if (platform.capabilities.layout == .unsupported) return natural;
    const document = documentOf(box) orelse return natural;
    if (!(dom.refcount.documentCounts(document) orelse return natural).may_snap) return natural;
    const snaps = dom.style.engine.scrollSnaps(document) orelse return natural;
    if (snaps.is_settling or snaps.containers.count() == 0) return natural;
    const element = if (box == document) (rootOf(document) orelse return natural) else box;
    const id = layout_source.idOf(element, .none);
    if (!snaps.containers.contains(id.id)) return natural;
    if (dom.scroll_events.isHeld(document, box)) return natural;
    snaps.is_settling = true;
    defer snaps.is_settling = false;
    var arena: std.heap.ArenaAllocator = .init(document.ctx.allocator);
    defer arena.deinit();
    var look = Look.of(document, snaps, arena.allocator()) orelse return natural;
    return look.rest(id, pairOf(from), pairOf(natural), how) catch natural;
}

/// The finger has lifted that scrolled `box`, an element or a document for its page: it comes to rest.
pub fn letGo(box: *Instance) void {
    if (platform.capabilities.layout == .unsupported) return;
    const document = documentOf(box) orelse return;
    if (box == document) {
        const at = @import("layout_reads.zig").viewportScrollPosition(document) orelse return;
        const window = (interfaces.Document.get_defaultView(document) catch null) orelse return;
        const to = restingPlace(box, at, at, .to);
        if (!std.meta.eql(to, at)) dom.window_globals.performScroll(window, to.x, to.y, .user, .instant);
    } else {
        const at = @import("layout_reads.zig").scrollPosition(box);
        _ = scrolling.scrollElement(box, at.x, at.y);
    }
}

/// The alignment by which the scroll container `around` - null: the page of `node`'s document - is to snap to `node`, which somebody goes to (6.2: "the user agent must
/// snap to one of that element's snap positions if its nearest scroll container is a scroll snap container"), on each axis where it has one. `anyway`: where the
/// container does not snap too ("the user agent may also do this even when the scroll container has scroll-snap-type: none", which Firefox and Safari do for the target
/// of a fragment).
pub fn alignmentIn(node: *Instance, around: ?*Instance, anyway: bool) [2]?scrolling.Align {
    if (!isElement(node)) return .{ null, null };
    const document = documentOf(node) orelse return .{ null, null };
    if (!anyway and !(dom.refcount.documentCounts(document) orelse return .{ null, null }).may_snap) return .{ null, null };
    const held = (dom.style.computedStyle(node, null) catch return .{ null, null }) orelse return .{ null, null };
    defer held.release();
    if (held.style.get(.scroll_snap_align).isKeyword(.none)) return .{ null, null };
    const element = around orelse rootOf(document) orelse return .{ null, null };
    const its = (dom.style.computedStyle(element, null) catch return .{ null, null }) orelse return .{ null, null };
    defer its.release();
    const kind: Kind = .of(its.style);
    var out: [2]?scrolling.Align = .{ null, null };
    for (axes) |a| if (anyway or kind.snaps[a]) {
        out[a] = alignOn(held.style, its.style, a, false);
    };
    return out;
}

/// Whether the page of `document` snaps: its position is asked for by who has nothing else of its layout to ask.
pub fn pageSnaps(document: *Instance) bool {
    const root = rootOf(document) orelse return false;
    return snapsItself(root);
}

/// Whether `element` snaps, if it scrolls.
pub fn snapsItself(element: *Instance) bool {
    const held = (dom.style.computedStyle(element, null) catch return false) orelse return false;
    defer held.release();
    return !held.style.get(.scroll_snap_type).isKeyword(.none);
}

/// Whether `document` has a scroll container that snaps, as far as a layout has met one: it is snapped anew in each update of the rendering after a layout too.
pub fn isSnapped(document: *Instance) bool {
    if (platform.capabilities.layout == .unsupported) return false;
    if (!(dom.refcount.documentCounts(document) orelse return false).may_snap) return false;
    const snaps = dom.style.engine.scrollSnaps(document) orelse return false;
    return snaps.containers.count() != 0;
}

/// Somebody asks where something in `document` is, or how far it is scrolled, and a declaration in it has a box snap: if there was a layout since they were asked
/// last, its scroll containers are snapped anew (4.1.3). They hear of it as of any scroll.
pub fn settle(document: *Instance) void {
    if (platform.capabilities.layout == .unsupported) return;
    const snaps = dom.style.engine.scrollSnaps(document) orelse return;
    if (snaps.is_settling) return;
    const browser = platform_state.of(document.ctx) orelse return;
    const id = layout_source.nodeId(document);
    // The layout reads the styles, which say what snaps.
    var layout = platform.currentLayout(browser, id);
    if (layout == 0) {
        platform.forceLayout(browser, id);
        layout = platform.currentLayout(browser, id);
    }
    if (snaps.containers.count() == 0) return;
    const tree = dom.refcount.treeVersion(document) orelse 0;
    if (layout != 0) if (snaps.settled) |last| if (std.meta.eql(last, ScrollSnaps.Moment{ .layout = layout, .tree = if (snaps.any_moved) tree else 0 })) return;
    snaps.is_settling = true;
    defer snaps.is_settling = false;
    var arena: std.heap.ArenaAllocator = .init(document.ctx.allocator);
    defer arena.deinit();
    var look = Look.of(document, snaps, arena.allocator()) orelse return;
    // (What reads a style may make a container one no more: each is found by its number.)
    const all = arena.allocator().dupe(u64, snaps.containers.keys()) catch return;
    snaps.any_moved = false;
    for (all) |container| look.stay(.{ .id = container }) catch {};
    snaps.settled = .{ .layout = layout, .tree = if (snaps.any_moved) tree else 0 };
    // (The next change is looked at too, where nobody reads it: dom.update_the_rendering `look`.)
    dom.refcount.watchRendering(document, true);
}

/// From where to where on one axis.
const Span = struct {
    from: f64,
    to: f64,

    fn length(self: Span) f64 {
        return self.to - self.from;
    }
};

/// What `scroll-snap-type` says (4.1), on the physical axes.
const Kind = struct {
    snaps: [2]bool = .{ false, false },
    /// Both axes have one box's position.
    pair: bool = false,
    mandatory: bool = false,

    fn of(style: *const css.computed_style.ComputedStyle) Kind {
        const value = style.get(.scroll_snap_type);
        const axis: css.style_values.Keyword, const mandatory = switch (value) {
            .keyword => |keyword| .{ keyword, false },
            .box_keywords => |both| .{ both.first, both.second == .mandatory },
            else => return .{},
        };
        const down = isHorizontal(style);
        return .{
            .snaps = switch (axis) {
                .x => .{ true, false },
                .y => .{ false, true },
                .block => .{ !down, down },
                .@"inline" => .{ down, !down },
                .both, .pair => .{ true, true },
                else => .{ false, false },
            },
            .pair = axis == .pair,
            .mandatory = mandatory,
        };
    }
};

/// Whether the lines of `style` go across.
pub fn isHorizontal(style: *const css.computed_style.ComputedStyle) bool {
    return style.keyword(.writing_mode) == .horizontal_tb;
}

/// Whether the axis `a` begins at the right or at the bottom for `style`.
pub fn beginsAtEnd(style: *const css.computed_style.ComputedStyle, a: Axis) bool {
    const rtl = style.keyword(.direction) == .rtl;
    return switch (style.keyword(.writing_mode)) {
        .vertical_rl, .sideways_rl => a == 0 or rtl,
        .vertical_lr => a == 1 and rtl,
        .sideways_lr => a == 1 and !rtl,
        else => a == 0 and rtl,
    };
}

/// `scroll-snap-align` of `area` on the axis `a` in a container with the style `container` (5.2), null for `none`. "Start and end alignments are resolved with respect
/// to the writing mode of the snap container for that axis unless the scroll snap area is larger than the snapport, in which case they are resolved with respect to
/// the writing mode of the box itself."
fn alignOn(area: *const css.computed_style.ComputedStyle, container: *const css.computed_style.ComputedStyle, a: Axis, larger: bool) ?scrolling.Align {
    const value = area.get(.scroll_snap_align);
    const along: css.style_values.Keyword, const across: css.style_values.Keyword = switch (value) {
        .keyword => |keyword| .{ keyword, keyword },
        .box_keywords => |both| .{ both.first, both.second orelse both.first },
        else => return null,
    };
    const says = if ((a == 1) == isHorizontal(container)) along else across;
    const turned = beginsAtEnd(if (larger) area else container, a);
    return switch (says) {
        .start => if (turned) .end else .start,
        .end => if (turned) .start else .end,
        .center => .center,
        else => null,
    };
}

/// A scroll container that snaps, as it is now.
const Box = struct {
    id: LayoutNode,
    /// Its own, or the document's for the page.
    scrolled: LayoutNode,
    is_page: bool,
    kind: Kind,
    /// The axis on which its lines are one below the other.
    block: Axis,
    /// The snapport, from the corner of its border box, or of the window.
    port: [2]Span,
    at: Pair,
    range: [2]Span,

    fn clamped(self: *const Box, to: Pair) Pair {
        return .{ std.math.clamp(to[0], self.range[0].from, self.range[0].to), std.math.clamp(to[1], self.range[1].from, self.range[1].to) };
    }

    /// How far a snap position is that `proximity` still has a scroll go to.
    fn near(self: *const Box, a: Axis) f64 {
        return if (self.kind.mandatory) std.math.inf(f64) else self.port[a].length() / 3;
    }
};

/// A snap area of a `Box`, as it is now.
const Area = struct {
    id: u64,
    node: *Instance,
    /// Where it is in what the box scrolls, its margins included, as far as the box begins at its corner when it is not scrolled.
    span: [2]Span,
    /// The snap position on each axis, clamped to what the box can reach (5.2.3); null where it is aligned with none.
    to: [2]?f64,
    /// `scroll-snap-stop: always`.
    stops: bool,

    /// Whether something of it is in the snapport when that is at `at` on the axis `a` (5.2.1), and not alone at its edge, but for one that has no size at all. Null: that axis is not known yet.
    fn isSeen(self: *const Area, box: *const Box, a: Axis, at: ?f64) bool {
        const position = at orelse return true;
        const over: f64 = if (self.span[a].length() > hair) hair else -hair;
        return self.span[a].from <= position + box.port[a].to - over and self.span[a].to >= position + box.port[a].from + over;
    }

    /// Between which positions it covers the snapport (5.2.2), null for one that is no larger.
    fn covers(self: *const Area, box: *const Box, a: Axis) ?Span {
        if (self.to[a] == null or self.span[a].length() < box.port[a].length()) return null;
        return .{ .from = @max(self.span[a].from - box.port[a].from, box.range[a].from), .to = @min(self.span[a].to - box.port[a].to, box.range[a].to) };
    }

    /// Whether the box, at `position`, is snapped to it on the axis `a`, if it is seen.
    fn isAligned(self: *const Area, box: *const Box, a: Axis, position: f64) bool {
        const to = self.to[a] orelse return false;
        if (@abs(to - position) <= hair) return true;
        const over = self.covers(box, a) orelse return false;
        return position >= over.from - hair and position <= over.to + hair;
    }
};

/// A scroll on one axis.
const Way = struct {
    from: f64,
    to: f64,
    how: How,

    /// 0 where it goes nowhere on this axis: any place is as good as in an absolute scroll.
    fn direction(self: Way) f64 {
        if (self.how == .to or self.to == self.from) return 0;
        return std.math.sign(self.to - self.from);
    }

    /// From where the nearest is looked for.
    fn base(self: Way) f64 {
        return if (self.how == .step) self.from else self.to;
    }
};

const Look = struct {
    allocator: Allocator,
    browser: *platform.BrowserPlatform,
    document: *Instance,
    snaps: *ScrollSnaps,
    /// The snap areas of each container, once one was asked for its own: they are where they are as long as this looks, for no scroll moves one into another box.
    held: ?std.AutoArrayHashMapUnmanaged(u64, std.ArrayList(u64)) = null,

    fn of(document: *Instance, snaps: *ScrollSnaps, allocator: Allocator) ?Look {
        return .{ .allocator = allocator, .browser = platform_state.of(document.ctx) orelse return null, .document = document, .snaps = snaps };
    }

    /// The scroll container of number `id`, null for one that is none now, or does not snap.
    fn boxOf(self: *const Look, id: LayoutNode) ?Box {
        const element = layout_source.nodeOf(self.document, id) orelse return null;
        const page = layout_source.nodeId(self.document);
        const is_page = element == rootOf(self.document);
        const held = (dom.style.computedStyle(element, null) catch return null) orelse return null;
        defer held.release();
        const kind: Kind = .of(held.style);
        if (!kind.snaps[0] and !kind.snaps[1]) return null;
        const scrolled = if (is_page) page else id;
        const client: platform.Rect = if (is_page) window: {
            const window = (interfaces.Document.get_defaultView(self.document) catch null) orelse return null;
            break :window .{ .width = @floatFromInt(interfaces.Window.get_innerWidth(window) catch 0), .height = @floatFromInt(interfaces.Window.get_innerHeight(window) catch 0) };
        } else own: {
            const box = platform.layoutBox(self.browser, page, id) orelse return null;
            if (!box.flags.scroll_container) return null;
            break :own box.client;
        };
        const port = scrolling.lessPadding(element, .{ .left = client.x, .top = client.y, .right = client.x + client.width, .bottom = client.y + client.height });
        // The renderer alone knows how far it goes, and in which direction: there and back, and no event tells of it.
        const at = platform.scrollPosition(self.browser, page, scrolled);
        defer platform.setScrollPosition(self.browser, page, scrolled, at, .instant);
        platform.setScrollPosition(self.browser, page, scrolled, .{ .x = -far, .y = -far }, .instant);
        const least = platform.scrollPosition(self.browser, page, scrolled);
        platform.setScrollPosition(self.browser, page, scrolled, .{ .x = far, .y = far }, .instant);
        const most = platform.scrollPosition(self.browser, page, scrolled);
        return .{
            .id = id,
            .scrolled = scrolled,
            .is_page = is_page,
            .kind = kind,
            .block = if (isHorizontal(held.style)) 1 else 0,
            .port = .{ .{ .from = port.left, .to = port.right }, .{ .from = port.top, .to = port.bottom } },
            .at = pairOf(at),
            .range = .{ .{ .from = least.x, .to = most.x }, .{ .from = least.y, .to = most.y } },
        };
    }

    /// Longer than any page.
    const far = 1e9;

    /// The scroll container of the box of `id`: "its nearest ancestor scroll container on its associated element's containing block chain" (4.1.2). The page's is the root element.
    /// Null for one that no scroll moves.
    fn aroundOf(self: *const Look, id: LayoutNode, node: *Instance) ?LayoutNode {
        const page = layout_source.nodeId(self.document);
        var at = id;
        while (platform.clipAround(self.browser, page, at, .none)) |clip| : (at = clip.node) if (clip.scroll_container) return clip.node;
        if (scrolling.inFixedBox(node)) return null;
        return layout_source.nodeId(rootOf(self.document));
    }

    /// The areas that are in the container `id`, by their numbers. All of the document's are looked at once for all containers: each container looked at all of them itself (GitHub #2736).
    fn heldBy(self: *Look, id: u64) Allocator.Error![]const u64 {
        if (self.held == null) {
            var held: std.AutoArrayHashMapUnmanaged(u64, std.ArrayList(u64)) = .empty;
            var gone: std.ArrayList(u64) = .empty;
            for (self.snaps.areas.keys()) |number| {
                const resolved = layout_source.resolve(self.document, .{ .id = number }) orelse {
                    try gone.append(self.allocator, number);
                    continue;
                };
                const node = dom.instance_bridge.getNodeBase(resolved.node) orelse continue;
                if (!node.is_connected or documentOf(resolved.node) != self.document) {
                    try gone.append(self.allocator, number);
                    continue;
                }
                const around = self.aroundOf(.{ .id = number }, resolved.node) orelse continue;
                const entry = try held.getOrPutValue(self.allocator, around.id, .empty);
                try entry.value_ptr.append(self.allocator, number);
            }
            for (gone.items) |number| self.snaps.forgetArea(number);
            self.held = held;
        }
        return if (self.held.?.get(id)) |list| list.items else &.{};
    }

    /// The snap areas of `box`, in no order.
    fn areasOf(self: *Look, box: *const Box) Allocator.Error![]Area {
        const page = layout_source.nodeId(self.document);
        const element = layout_source.nodeOf(self.document, box.id) orelse return &.{};
        const its = (dom.style.computedStyle(element, null) catch return &.{}) orelse return &.{};
        defer its.release();
        var out: std.ArrayList(Area) = .empty;
        for (try self.heldBy(box.id.id)) |number| {
            const id: LayoutNode = .{ .id = number };
            const resolved = layout_source.resolve(self.document, id) orelse continue;
            const rects = platform.clientRects(self.browser, page, id, self.allocator) catch return error.OutOfMemory;
            if (rects.len == 0) continue;
            const held = (dom.style.computedStyle(resolved.node, if (resolved.pseudo == .none) null else layout_source.pseudoName(resolved.pseudo)) catch return error.OutOfMemory) orelse continue;
            defer held.release();
            const kinds = held.style.get(.scroll_snap_align);
            if (kinds.isKeyword(.none)) continue;
            if (css.used_transform.transforms(held.style)) self.snaps.any_moved = true;
            // 5.1: "the scroll snap area is the axis-aligned bounding box of the border box, transformed, in the coordinate space of the scroll container".
            const seen = dom.client_rects.boundingRect(rects);
            const rect: platform.Rect = if (box.is_page) .{ .x = seen.x, .y = seen.y, .width = seen.width, .height = seen.height } else platform.mapRect(self.browser, page, box.id, .{ .x = seen.x, .y = seen.y, .width = seen.width, .height = seen.height }, .into) orelse continue;
            const margin = scrolling.sidesIn(held.style, if (held.style.flags.zoomed) dom.zoom.ofStyle(resolved.node, held.style, resolved.pseudo != .none) else 1, self.allocator, .margin, .{}) orelse scrolling.Area{ .left = 0, .top = 0, .right = 0, .bottom = 0 };
            var area: Area = .{
                .id = number,
                .node = resolved.node,
                .span = .{
                    .{ .from = box.at[0] + rect.x - margin.left, .to = box.at[0] + rect.x + rect.width + margin.right },
                    .{ .from = box.at[1] + rect.y - margin.top, .to = box.at[1] + rect.y + rect.height + margin.bottom },
                },
                .to = .{ null, null },
                .stops = held.style.keyword(.scroll_snap_stop) == .always,
            };
            for (axes) |a| if (box.kind.snaps[a]) {
                const span = area.span[a];
                const port = box.port[a];
                const to: f64 = switch (alignOn(held.style, its.style, a, span.length() > port.length() + hair) orelse continue) {
                    .start => span.from - port.from,
                    .end => span.to - port.to,
                    else => (span.from + span.to - port.from - port.to) / 2,
                };
                area.to[a] = std.math.clamp(to, box.range[a].from, box.range[a].to);
            };
            // "Snap areas that specify alignment in only a single axis are ignored" by `pair` (4.1.1).
            if (area.to[0] == null and area.to[1] == null or box.kind.pair and (area.to[0] == null or area.to[1] == null)) continue;
            try out.append(self.allocator, area);
        }
        return out.items;
    }

    /// Where the scroll of the container `id` from `from` to `natural` ends, which it is snapped to from then on.
    fn rest(self: *Look, id: LayoutNode, from: Pair, natural: Pair, how: How) Allocator.Error!Point {
        const as_asked: Point = .{ .x = natural[0], .y = natural[1] };
        const box = self.boxOf(id) orelse return as_asked;
        const areas = try self.areasOf(&box);
        if (areas.len == 0) return as_asked;
        const to = place(&box, areas, from, box.clamped(natural), how, .{ null, null }, .{ null, null });
        try self.note(&box, areas, to, .{ 0, 0 });
        return .{ .x = to[0], .y = to[1] };
    }

    /// There was a layout: the container `id` goes with what it was snapped to.
    fn stay(self: *Look, id: LayoutNode) Allocator.Error!void {
        const box = self.boxOf(id) orelse {
            const container = self.snaps.containers.getPtr(id.id) orelse return;
            container.to = .{ 0, 0 };
            for (&container.aligned) |*list| list.clearRetainingCapacity();
            if (layout_source.resolve(self.document, id) == null) self.snaps.forgetContainer(id.id);
            return;
        };
        const element = layout_source.nodeOf(self.document, id) orelse return;
        if (dom.scroll_events.isHeld(self.document, if (box.is_page) self.document else element)) return;
        const areas = try self.areasOf(&box);
        const container = self.snaps.containers.getPtr(id.id) orelse return;
        if (areas.len == 0) {
            container.to = .{ 0, 0 };
            for (&container.aligned) |*list| list.clearRetainingCapacity();
            return;
        }
        // 4.1.3: "If the scroll container was snapped before the content change and those same snap areas still exist, the scroll container must be re-snapped to those
        // same snap areas after the content change." One that was aligned with it and has the focus since, or is the target of the URL, is what it goes with now (WPT css/css-scroll-snap/
        // snap-after-relayout/resnap-to-focused.html); one that had it already when another was chosen is not.
        const special = self.specialIds();
        const is_news = !std.meta.eql(special, container.special);
        var goes: [2]?*const Area = .{ null, null };
        for (axes) |a| {
            const aligned = container.aligned[a].items;
            goes[a] = held: {
                if (is_news) for ([_]?*Instance{ focus.designatedAreaOf(self.document), dom.target_element.get(self.document) }) |one| if (one) |node| {
                    var found: ?*const Area = null;
                    for (areas) |*area| if (area.to[a] != null and std.mem.indexOfScalar(u64, aligned, area.id) != null and isIn(node, area.node)) {
                        if (found == null or isIn(area.node, found.?.node)) found = area;
                    };
                    if (found) |area| break :held area;
                };
                for (areas) |*area| if (area.id == container.to[a] and area.to[a] != null) break :held area;
                break :held null;
            };
        }
        if (box.kind.pair and goes[0] != goes[1]) goes = .{ null, null };
        var kept: [2]?f64 = .{ null, null };
        for (axes) |a| if (goes[a]) |area| {
            kept[a] = stayingAt(&box, area, a);
        };
        // "If it is not possible to snap to both (e.g. if snapping to one resulted in the other being offscreen), it must prefer the focused box, followed by the
        // targeted box, followed by the block axis if neither box is focused or targeted."
        if (goes[0]) |x| if (goes[1]) |y| if (!x.isSeen(&box, 1, kept[1].?) or !y.isSeen(&box, 0, kept[0].?)) {
            const other = 1 - self.preferred(element, x, y);
            goes[other] = null;
            kept[other] = null;
        };
        const to = place(&box, areas, box.at, box.at, .to, kept, goes);
        try self.note(&box, areas, to, .{ if (goes[0]) |area| area.id else 0, if (goes[1]) |area| area.id else 0 });
        if (@abs(to[0] - box.at[0]) <= hair and @abs(to[1] - box.at[1]) <= hair) return;
        const point: Point = .{ .x = to[0], .y = to[1] };
        if (!box.is_page) layout_source.markScrolled(self.document, element);
        platform.setScrollPosition(self.browser, layout_source.nodeId(self.document), box.scrolled, point, .instant);
        if (box.is_page) dom.scroll_events.queueViewportScroll(self.document) else dom.scroll_events.queueTargetScroll(self.document, element, true);
    }

    /// Where `area`, which the box is snapped to on the axis `a`, has it now. In one that covers the snapport it stays where it is.
    fn stayingAt(box: *const Box, area: *const Area, a: Axis) f64 {
        return if (area.isAligned(box, a, box.at[a])) box.at[a] else area.to[a].?;
    }

    /// Whose axis is kept of the two areas `x` and `y` that are not both in view.
    fn preferred(self: *const Look, container: *Instance, x: *const Area, y: *const Area) Axis {
        for ([_]?*Instance{ focus.designatedAreaOf(self.document), dom.target_element.get(self.document) }) |special| if (special) |node| {
            if (isIn(node, y.node)) return 1;
            if (isIn(node, x.node)) return 0;
        };
        const held = (dom.style.computedStyle(container, null) catch return 1) orelse return 1;
        defer held.release();
        return if (isHorizontal(held.style)) 1 else 0;
    }

    /// The focused element and the target of the URL, by their numbers; 0 for none.
    fn specialIds(self: *const Look) [2]u64 {
        var out: [2]u64 = .{ 0, 0 };
        for (&out, [_]?*Instance{ focus.designatedAreaOf(self.document), dom.target_element.get(self.document) }) |*id, one| {
            if (one) |node| id.* = layout_source.idOf(node, .none).id;
        }
        return out;
    }

    /// The container is at `at` now, and `kept` are the areas that it goes with, 0 where that is to be chosen of those that are aligned with it there (6.2.1).
    fn note(self: *const Look, box: *const Box, areas: []const Area, at: Pair, kept: [2]u64) Allocator.Error!void {
        const container = self.snaps.containers.getPtr(box.id.id) orelse return;
        container.special = self.specialIds();
        // Steps 2-3.
        var lists: [2]std.ArrayList(*const Area) = .{ .empty, .empty };
        for (axes) |a| {
            container.aligned[a].clearRetainingCapacity();
            if (!box.kind.snaps[a]) continue;
            for (areas) |*area| if (area.isAligned(box, a, at[a]) and area.isSeen(box, 1 - a, at[1 - a])) {
                try lists[a].append(self.allocator, area);
                try container.aligned[a].append(self.snaps.allocator, area.id);
            };
        }
        // Step 4.
        for (&lists) |*list| {
            for ([_]?*Instance{ focus.designatedAreaOf(self.document), dom.target_element.get(self.document) }) |special| if (special) |node| {
                if (only(list, node)) break;
            };
            var i = list.items.len;
            while (i > 0) {
                i -= 1;
                for (list.items) |other| if (other != list.items[i] and other.node != list.items[i].node and isIn(other.node, list.items[i].node)) {
                    _ = list.orderedRemove(i);
                    break;
                };
            }
        }
        // Step 5.
        const overlap = both: {
            for (lists[0].items) |x| if (std.mem.indexOfScalar(*const Area, lists[1].items, x) != null) break :both true;
            break :both false;
        };
        // Steps 6-7.
        for (axes) |a| {
            if (kept[a] != 0) {
                container.to[a] = kept[a];
                continue;
            }
            var first: ?*const Area = null;
            for (lists[a].items) |area| {
                if (overlap and std.mem.indexOfScalar(*const Area, lists[1 - a].items, area) == null) continue;
                if (first == null or isBefore(area.node, first.?.node)) first = area;
            }
            container.to[a] = if (first) |area| area.id else 0;
        }
    }

    /// Leaves in `list` those alone that `node` is, or is in, if there are any.
    fn only(list: *std.ArrayList(*const Area), node: *Instance) bool {
        var any = false;
        for (list.items) |area| any = any or isIn(node, area.node);
        if (!any) return false;
        var i = list.items.len;
        while (i > 0) {
            i -= 1;
            if (!isIn(node, list.items[i].node)) _ = list.orderedRemove(i);
        }
        return true;
    }
};

/// Where a scroll of `box` from `from` to `end` comes to rest: on each axis that snaps at the best position of `areas` (6.2), and at `end` where there is none. `kept`:
/// where it is on an axis that is not asked, and `by` the areas that it is there for, which stay in view.
fn place(box: *const Box, areas: []const Area, from: Pair, end: Pair, how: How, kept: [2]?f64, by: [2]?*const Area) Pair {
    var to: Pair = .{ kept[0] orelse end[0], kept[1] orelse end[1] };
    const asked = [2]bool{ box.kind.snaps[0] and kept[0] == null, box.kind.snaps[1] and kept[1] == null };
    if (box.kind.pair) return if (asked[0] and asked[1]) placeOfPair(box, areas, from, end, how) else to;
    const ways = [2]Way{ .{ .from = from[0], .to = end[0], .how = how }, .{ .from = from[1], .to = end[1], .how = how } };
    var found: [2]?Found = .{ null, null };
    // "Choosing of a snap position in one axis can be influenced by snap positions in the other axis" (5.2.1): what is chosen has to be in view with what is. (Where both are asked for, one box that
    // is far away on both is a place to rest all the same: Chrome and Safari.)
    for (axes) |a| if (asked[a]) {
        found[a] = choose(box, areas, a, ways[a], if (asked[1 - a]) null else to[1 - a], if (by[1 - a]) |area| .{ .one = area } else .none);
    };
    if (found[0]) |x| if (found[1]) |y| if (!x.isSeen(box, 1, y.to) or !y.isSeen(box, 0, x.to)) {
        // The nearer one is kept, and of two that are as near that of the block axis (4.1.3 has it so); the other axis finds one that is in view with it.
        const away = [2]f64{ @abs(x.to - end[0]), @abs(y.to - end[1]) };
        const near: Axis = if (away[box.block] <= away[1 - box.block]) box.block else 1 - box.block;
        found[1 - near] = choose(box, areas, 1 - near, ways[1 - near], found[near].?.to, .any);
    };
    for (axes) |a| if (found[a]) |one| {
        to[a] = one.to;
    };
    return to;
}

const Found = struct {
    to: f64,
    /// By the one, or by none that counts for the other axis: all are in view.
    area: *const Area,

    fn isSeen(self: Found, box: *const Box, a: Axis, position: f64) bool {
        return self.area.isSeen(box, a, position);
    }
};

/// Whose place the other axis has, which has to stay in view: one that the box was snapped to, or any of those that are aligned with it there.
const Beside = union(enum) {
    none,
    one: *const Area,
    any,

    /// Whether it does when the box is at `to` on the axis `a`, and at `across` on the other.
    fn stays(self: Beside, box: *const Box, areas: []const Area, a: Axis, to: f64, across: ?f64) bool {
        switch (self) {
            .none => return true,
            .one => |area| return area.isSeen(box, a, to),
            .any => {
                for (areas) |*area| if (area.isAligned(box, 1 - a, across.?) and area.isSeen(box, a, to)) return true;
                return false;
            },
        }
    }
};

/// The snap position on the axis `a` at which a scroll `way` ends, while the other axis is at `across`, if that is known, for `beside`; null where it ends where it would.
fn choose(box: *const Box, areas: []const Area, a: Axis, way: Way, across: ?f64, beside: Beside) ?Found {
    const direction = way.direction();
    const found = nearest(box, areas, a, way, across, beside, direction, box.near(a), way.how == .page) orelse other: {
        // One page has none: the next one behind it.
        if (way.how == .page) if (nearest(box, areas, a, way, across, beside, direction, box.near(a), false)) |behind| break :other behind;
        // Nothing lies in this direction any more, and the box has to be snapped.
        if (direction == 0 or !box.kind.mandatory) return null;
        break :other nearest(box, areas, a, .{ .from = way.from, .to = way.to, .how = .to }, across, beside, 0, box.near(a), false) orelse return null;
    };
    // 5.3: "the scroll container must not pass over a snap position defined by this element ... it must instead snap to the first of this element's snap positions".
    if (direction == 0) return found;
    var first = found;
    for (areas) |*area| if (area.stops and area.isSeen(box, 1 - a, across)) {
        const to = area.to[a] orelse continue;
        if ((to - way.from) * direction > hair and (first.to - to) * direction > hair) first = .{ .to = to, .area = area };
    };
    return first;
}

/// The snap position nearest to the end of `way`, no farther from there than `limit`, in `direction` from where it began if that is not 0, and with `one_page` no farther
/// from there than the snapport is long.
fn nearest(box: *const Box, areas: []const Area, a: Axis, way: Way, across: ?f64, beside: Beside, direction: f64, limit: f64, one_page: bool) ?Found {
    var best: ?Found = null;
    var least = limit;
    for (areas) |*area| if (area.isSeen(box, 1 - a, across)) {
        const own = area.to[a] orelse continue;
        for ([_]?f64{ own, covering(box, areas, a, area, way.to, across) }) |maybe| {
            const to = maybe orelse continue;
            if (direction != 0 and (to - way.from) * direction <= hair) continue;
            if (one_page and @abs(to - way.from) > box.port[a].length() + hair) continue;
            const distance = @abs(to - way.base());
            if (best != null and distance >= least or distance > limit) continue;
            if (!beside.stays(box, areas, a, to, across)) continue;
            least = distance;
            best = .{ .to = to, .area = area };
        }
    };
    return best;
}

/// 5.2.2: the position nearest to `end` at which `area`, larger than the snapport, covers it, if that is a snap position: "the distance between the geometrically previous
/// and subsequent otherwise-valid snap positions in that axis is larger than size of the snapport".
fn covering(box: *const Box, areas: []const Area, a: Axis, area: *const Area, end: f64, across: ?f64) ?f64 {
    const over = area.covers(box, a) orelse return null;
    if (over.to < over.from) return null;
    const to = std.math.clamp(end, over.from, over.to);
    var before: f64 = -std.math.inf(f64);
    var behind: f64 = std.math.inf(f64);
    for (areas) |*other| if (other.isSeen(box, 1 - a, across)) {
        const its = other.to[a] orelse continue;
        if (its <= to) before = @max(before, its);
        if (its >= to) behind = @min(behind, its);
    };
    return if (behind - before > box.port[a].length()) to else null;
}

/// `place` for `pair`: "in both of its axes together as a single 2D point belonging to a single snap area".
///
/// A scroll with a direction goes to the nearest that lies there, within an eighth of a turn to each side of it: one straight below the box is nearer than one to its right may be, and not where a scroll
/// to the right goes (Chrome 160, the one browser with `pair`, chooses by the angle too: WPT css/css-scroll-snap/scroll-snap-type-pair-007.html).
fn placeOfPair(box: *const Box, areas: []const Area, from: Pair, end: Pair, how: How) Pair {
    const way: Pair = .{ end[0] - from[0], end[1] - from[1] };
    const length = std.math.hypot(way[0], way[1]);
    const base = if (how == .step) from else end;
    // In its direction, ahead of where it began, and anywhere, for a box that has to be snapped.
    const least_cosines: []const ?f64 = if (how == .to or length <= hair) &.{null} else if (box.kind.mandatory) &.{ @sqrt(0.5), 0, null } else &.{ @sqrt(0.5), 0 };
    for (least_cosines) |least_cosine| {
        var best: ?Pair = null;
        var least = std.math.inf(f64);
        for (areas) |*area| {
            const to: Pair = .{ area.to[0].?, area.to[1].? };
            if (least_cosine) |cosine| {
                const gone: Pair = .{ to[0] - from[0], to[1] - from[1] };
                const far = std.math.hypot(gone[0], gone[1]);
                if (far <= hair or gone[0] * way[0] + gone[1] * way[1] <= @max(hair, cosine * far * length - hair)) continue;
            }
            if (@abs(to[0] - base[0]) > box.near(0) or @abs(to[1] - base[1]) > box.near(1)) continue;
            const distance = std.math.hypot(to[0] - base[0], to[1] - base[1]);
            if (distance >= least) continue;
            least = distance;
            best = to;
        }
        if (best) |to| return to;
    }
    return end;
}

/// Whether the box of `node` is in that of `around`, or is that: in the flat tree, where what a slot shows is in the slot.
fn isIn(node: *Instance, around: *Instance) bool {
    const outer = dom.instance_bridge.getNodeBase(around) orelse return false;
    var at = dom.instance_bridge.getNodeBase(node);
    while (at) |inner| : (at = whatItIsIn(inner)) if (inner == outer) return true;
    return false;
}

/// Whether the box of `a` comes before that of `b`, by the order of the flat tree: slots may show the children of a shadow host in another one than they have. A box is before what is in it.
/// (So Chrome 160 and Firefox 162 have it. Safari 27.3 follows the first one of the document: WPT css/css-scroll-snap/snap-after-relayout/multiple-aligned-targets/
/// prefer-first-in-flat-tree-order.html.)
pub fn isBefore(a: *Instance, b: *Instance) bool {
    var one = dom.instance_bridge.getNodeBase(a) orelse return false;
    var other = dom.instance_bridge.getNodeBase(b) orelse return false;
    if (one == other) return false;
    const depth = depthOf(one);
    const others = depthOf(other);
    for (others..@max(others, depth)) |_| one = whatItIsIn(one).?;
    for (depth..@max(others, depth)) |_| other = whatItIsIn(other).?;
    if (one == other) return depth < others;
    // Up to the two that are in the same one.
    const holder = while (true) {
        const around = whatItIsIn(one) orelse return false;
        const beside = whatItIsIn(other) orelse return false;
        if (around == beside) break around;
        one = around;
        other = beside;
    };
    if (dom.slot_helpers.slotState(holder)) |slot| for (slot.assigned_nodes.items) |shown| {
        if (shown.is(one)) return true;
        if (shown.is(other)) return false;
    };
    return dom.animations.css_animations.treeOrderLessThan(one.registeredInstance() orelse return false, other.registeredInstance() orelse return false) orelse false;
}

/// How many nodes `node` is in.
fn depthOf(node: *dom.NodeBase) usize {
    var out: usize = 0;
    var at = node;
    while (whatItIsIn(at)) |around| : (at = around) out += 1;
    return out;
}

fn isElement(node: *Instance) bool {
    const base = dom.instance_bridge.getNodeBase(node) orelse return false;
    return base.node_type == dom.NodeBase.ELEMENT_NODE;
}

fn rootOf(document: *Instance) ?*Instance {
    return interfaces.Document.get_documentElement(document) catch null;
}

/// The document of `node`, or itself.
fn documentOf(node: *Instance) ?*Instance {
    const base = dom.instance_bridge.getNodeBase(node) orelse return null;
    if (base.node_type == dom.NodeBase.DOCUMENT_NODE) return node;
    return if (base.documentIsLive()) base.documentInstance() else null;
}
