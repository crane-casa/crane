//! What the boxes around an element show of it: Intersection Observer 3.2.7,
//! "compute the intersection of a target element and the root", steps 2-4
//! (GitHub #640, #1021). An IntersectionObserver and lazy loading ask.
//!
//! Each box in its containing block chain that clips what is in it clips the
//! element, then the viewport of its page, and what is around the frame that the
//! page is in, up to the root.

const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dom = @import("dom");
const platform = @import("platform");
const focus = @import("focus.zig");
const layout_reads = @import("layout_reads.zig");
const pointer_point = @import("pointer_point.zig");

const Instance = runtime.Instance;
const Margins = dom.intersection_margin.Margins;

/// Edges, one past the other where there is nothing between them.
pub const Area = struct {
    left: f64,
    top: f64,
    right: f64,
    bottom: f64,

    pub fn of(box: platform.Rect) Area {
        return .{ .left = box.x, .top = box.y, .right = box.x + box.width, .bottom = box.y + box.height };
    }

    pub fn size(width: f64, height: f64) Area {
        return .{ .left = 0, .top = 0, .right = width, .bottom = height };
    }

    pub fn rect(self: Area) platform.Rect {
        return .{ .x = self.left, .y = self.top, .width = self.right - self.left, .height = self.bottom - self.top };
    }

    /// It with each side moved out by `margins`, whose percentages are of its
    /// size.
    pub fn grownBy(self: Area, margins: Margins) Area {
        const top, const right, const bottom, const left = dom.intersection_margin.resolve(margins, self.right - self.left, self.bottom - self.top);
        return self.movedOut(left, top, right, bottom);
    }

    /// Two sides that meet then are at one place, whatever the last digits of
    /// the sums are (intersection-observer/root-margin-rounding.html): a line is
    /// left of it, and not less than nothing.
    pub fn movedOut(self: Area, left: f64, top: f64, right: f64, bottom: f64) Area {
        var out: Area = .{ .left = self.left - left, .top = self.top - top, .right = self.right + right, .bottom = self.bottom + bottom };
        if (@abs(out.right - out.left) < last_digits) out.right = out.left;
        if (@abs(out.bottom - out.top) < last_digits) out.bottom = out.top;
        return out;
    }

    /// Far less than a browser can place a box by (1/64 px in Blink and WebKit).
    const last_digits = 1.0 / 1024.0;

    /// What it has in common with `other`, an edge or a corner alone too; null
    /// where they do not touch.
    pub fn within(self: Area, other: Area) ?Area {
        const both: Area = .{ .left = @max(self.left, other.left), .top = @max(self.top, other.top), .right = @min(self.right, other.right), .bottom = @min(self.bottom, other.bottom) };
        return if (both.right >= both.left and both.bottom >= both.top and other.right >= other.left and other.bottom >= other.top) both else null;
    }

    pub fn movedBy(self: Area, by: platform.Point) Area {
        return .{ .left = self.left + by.x, .top = self.top + by.y, .right = self.right + by.x, .bottom = self.bottom + by.y };
    }
};

/// Up to where: a box of the target's own page, its page, or the top-level one.
pub const Root = union(enum) {
    element: *Instance,
    page,
    top,
};

pub const Shown = struct {
    /// What is left of it, in the viewport coordinates of the root's page: not
    /// clipped to the root itself.
    area: Area,
    /// From the viewport of the target's page to the root's.
    origin: platform.Point,
};

/// What is shown of `area`, a part of `target` in the coordinates of its page's
/// viewport; null for nothing. A scroll container shows `margins` more of what is
/// in it ("apply scroll margin to a scrollport"), and so does a frame's viewport.
pub fn shownOf(target: *Instance, area: Area, root: Root, margins: Margins) ?Shown {
    var out: Shown = .{ .area = area, .origin = .{} };
    var at = target;
    for (0..frame_depth) |_| {
        while (layout_reads.clipAround(at, if (root == .element) root.element else null)) |clip| : (at = clip.element) {
            const shows: Area = .{ .left = clip.left, .top = clip.top, .right = clip.right, .bottom = clip.bottom };
            out.area = out.area.within(if (clip.scroll_container) shows.grownBy(margins) else shows) orelse return null;
        }
        if (root != .top) return out;
        const document = documentOf(at) orelse return null;
        const container = focus.containerOf(document) orelse return out;
        const width, const height = viewportOf(document) orelse return null;
        out.area = out.area.within(Area.size(width, height).grownBy(margins)) orelse return null;
        const inside = pointer_point.contentBoxOrigin(container) orelse return null;
        const origin: platform.Point = .{ .x = inside.x, .y = inside.y };
        out.area = out.area.movedBy(origin);
        out.origin = .{ .x = out.origin.x + origin.x, .y = out.origin.y + origin.y };
        at = container;
    }
    return null;
}

/// How deep frames go here, as in `focus.topLevelDocumentOf`.
const frame_depth = 64;

/// The size of `document`'s viewport; null for one with no Window.
pub fn viewportOf(document: *Instance) ?struct { f64, f64 } {
    const window = (interfaces.Document.get_defaultView(document) catch null) orelse return null;
    return .{ @floatFromInt(interfaces.Window.get_innerWidth(window) catch return null), @floatFromInt(interfaces.Window.get_innerHeight(window) catch return null) };
}

/// Whether `document`'s elements are "same-origin-domain targets": margins apply
/// to no others, whose page is not to learn where it is in another's (Intersection
/// Observer 2.2; [ruling lazy635-29]). One whose origin cannot be read counts as
/// such.
pub fn isOfTopOrigin(document: *Instance) bool {
    const top = focus.topLevelDocumentOf(document);
    if (top == document) return true;
    const own = dom.global_settings.liveGlobalOf(document.ctx) orelse return true;
    const top_global = dom.global_settings.liveGlobalOf(top.ctx) orelse return true;
    return dom.global_settings.sameOriginDomain(own, top_global);
}

fn documentOf(node: *Instance) ?*Instance {
    const base = dom.instance_bridge.getNodeBase(node) orelse return null;
    return if (base.documentIsLive()) base.documentInstance() else null;
}
