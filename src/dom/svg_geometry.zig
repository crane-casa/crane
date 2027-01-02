//! Where the elements of a drawing are (SVG 2): the matrix from an element's coordinates to its viewport's and to the page's (4.4.2), the
//! box around what it draws (8.10 "Bounding boxes"), and what is at a point (15.6 `pointer-events`; GitHub #1096, #721).
//!
//! The layout gives the outermost svg element its box, as it does an image; of what is in the drawing it knows nothing. That is arithmetic
//! over the computed style and the attributes, and it is here: `transform` and its kin (css.used_transform), `viewBox` and
//! `preserveAspectRatio`, and each shape's outline (canvas_path, which has HTML's canvas' paths, their insides and their strokes).
//!
//! About 250 cases were asked of Chrome 160, Firefox 162 and Safari 27.3 on 2026-12-24. They agree on nearly all; where they do not, the
//! place says what each does and why this one was taken.
//!
//! The letters of a `text` element are the renderer's to measure (`Host.measureText`), and svg_text.zig says where each one is. `getBBox()`
//! and a pointer take each as a box, its glyph cell: 8.10 has the em box for it, and 15.6 "character cells".
//!
//! A read finds all of this anew, and the browsers' layout keeps it: Blink's LayoutSVGModelObject its matrix and its boxes, WebKit's
//! RenderSVGShape and Gecko's SVGGeometryFrame theirs, each told what changed. Here the drawing that is read twice with nothing changed
//! between is kept with all that its reads find (`Drawing.begin`, `Memo`), until any style or any attribute of the document changes.
//!
//! No script runs in a read. The shadow tree of a `use` element that waits for its task is made at once when a read comes to it, as Blink
//! makes it at the style update that such a read asks for.

const std = @import("std");
const builtin = @import("builtin");
const css = @import("css");
const invariant = @import("invariant");
const runtime = @import("runtime");
const NodeBase = @import("node_base.zig").NodeBase;
const available_images = @import("style/available_images.zig");
const bidi = @import("glyphs").bidi;
const canvas_path = @import("canvas_path.zig");
const document_animations = @import("smil/document_animations.zig");
const motion = @import("smil/motion.zig");
const character_data = @import("character_data.zig");
const clip_shapes = @import("clip_shapes.zig");
const document_internals = @import("document_internals.zig");
const element_data = @import("element_data.zig");
const image_sources = @import("image_sources.zig");
const instance_bridge = @import("instance_bridge.zig");
const layout_source = @import("layout_source.zig");
const path_length = @import("path_length.zig");
const path_overlap = @import("path_overlap.zig");
const platform = @import("platform");
const shown_text = @import("shown_text.zig");
const style_engine = @import("style/engine.zig");
const svg_fragments = @import("svg_fragments.zig");
const svg_lengths = @import("svg_lengths.zig");
const svg_reflection = @import("svg_reflection.zig");
const svg_resources = @import("style/svg_resources.zig");
const svg_text = @import("svg_text.zig");
const svg_conditions = @import("svg_conditions.zig");
const svg_use_shadow = @import("svg_use_shadow.zig");
const svg_view = @import("svg_view.zig");
const svg_values = @import("svg_values.zig");
const tree_ordered_map = @import("tree_ordered_map.zig");

const Allocator = std.mem.Allocator;
const ComputedStyle = css.computed_style.ComputedStyle;
const Error = Allocator.Error;
const NodeReader = element_data.NodeReader;
const Path = canvas_path.Path;
const Point = canvas_path.Point;
const Value = css.style_values.Value;

/// [a b c d e f]: (x, y) goes to (a x + c y + e, b x + d y + f). `m.multiply(n)` does `n` first.
pub const Matrix = canvas_path.Transform;

pub const Rect = struct { x: f64 = 0, y: f64 = 0, width: f64 = 0, height: f64 = 0 };

/// What a bounding box is of (SVGBoundingBoxOptions).
pub const Parts = struct {
    fill: bool = true,
    stroke: bool = false,
    markers: bool = false,
    clipped: bool = false,
};

/// Whose elements a hit test asks for: a pointer's, or every one, for a debugger.
pub const Targets = enum { pointer, all };

/// Whether the clipPath element that `value` names, the `clip-path` of the CSS box of `element`, leaves `p` of the box to be seen (CSS Masking 1 5.1, 6;
/// GitHub #1339). `p` is from the corner of its border box, where its coordinates begin, and `objectBoundingBox` is that box, `size` large (Chrome,
/// Firefox). True where the value names none.
pub fn clipPathHas(allocator: Allocator, element: *NodeBase, value: Value, size: struct { width: f64, height: f64 }, p: Point) Allocator.Error!bool {
    const clip = Drawing.referenced(element, value, .clip_path) orelse return true;
    const drawing = (try Drawing.beginAlone(allocator, outermostOf(clip) orelse return true, &@import("html").layout_reads.drawing_host)) orelse return true;
    defer drawing.end();
    const box: Drawing.Clipped = .{ .box = .{ size.width, size.height } };
    if (!try drawing.clipHas(clip, box, p, 0)) return false;
    var around: Bounds = .{};
    try drawing.boundsInClip(clip, box, .identity, &around, 0);
    return around.isBeforeEnd(p);
}

/// Whether the outline `commands` of a CSS box's clip path leaves `p` to be seen. What is on the outline is, but where that ends, on the right and at the
/// bottom, as a box has its own edges: the pixel there is outside (Chrome and Firefox; of an element of a drawing the last edges count too).
pub fn outlineLeaves(allocator: Allocator, commands: []const canvas_path.Command, rule: canvas_path.FillRule, p: Point) Allocator.Error!bool {
    var around: Bounds = .{};
    around.path(commands);
    return around.isBeforeEnd(p) and try canvas_path.contains(allocator, commands, p, rule);
}

/// For the layout, which asks while it lays a drawing out: nobody measures its letters.
const no_page: Host = .{ .measureText = &measuresNothing };

fn measuresNothing(_: *runtime.Instance, _: *const platform.LayoutStyle, _: []const u8, _: []f64) ?platform.TextMeasure {
    return null;
}

/// What a drawing asks of the page that it is on.
pub const Host = struct {
    /// platform.measureText for the Browser of `svg`.
    measureText: *const fn (svg: *runtime.Instance, style: *const platform.LayoutStyle, text: []const u8, advances: []f64) ?platform.TextMeasure,
};

/// A box by its sides. `Bounds` below is one that may still be of nothing.
pub const Box = struct {
    left: f64,
    top: f64,
    right: f64,
    bottom: f64,

    const everywhere: Box = .{ .left = -std.math.inf(f64), .top = -std.math.inf(f64), .right = std.math.inf(f64), .bottom = std.math.inf(f64) };

    fn ofRect(r: Rect) Box {
        return .{ .left = r.x, .top = r.y, .right = r.x + r.width, .bottom = r.y + r.height };
    }

    /// The box of a rectangle that a page made: one of a negative size has its corner at the other end, and one of no size is a point, as small as
    /// can be.
    fn between(r: Rect) Box {
        const least = 1e-4;
        var out: Box = .{ .left = @min(r.x, r.x + r.width), .top = @min(r.y, r.y + r.height), .right = @max(r.x, r.x + r.width), .bottom = @max(r.y, r.y + r.height) };
        if (out.right - out.left < least) out.right = out.left + least;
        if (out.bottom - out.top < least) out.bottom = out.top + least;
        return out;
    }

    pub fn rect(self: Box) Rect {
        return .{ .x = self.left, .y = self.top, .width = self.right - self.left, .height = self.bottom - self.top };
    }

    fn has(self: Box, p: Point) bool {
        return p.x >= self.left and p.x <= self.right and p.y >= self.top and p.y <= self.bottom;
    }

    /// What both have; null when that is nothing.
    fn within(self: Box, other: Box) ?Box {
        const both: Box = .{ .left = @max(self.left, other.left), .top = @max(self.top, other.top), .right = @min(self.right, other.right), .bottom = @min(self.bottom, other.bottom) };
        return if (both.left <= both.right and both.top <= both.bottom) both else null;
    }
};

/// The smallest box around the points that came so far.
const Bounds = struct {
    box: ?Box = null,

    /// Whether `p` is before the right side and the bottom, whatever the last digits of those came to.
    fn isBeforeEnd(self: *const Bounds, p: Point) bool {
        const box = self.box orelse return false;
        return p.x < box.right - 1e-6 and p.y < box.bottom - 1e-6;
    }

    fn point(self: *Bounds, p: Point) void {
        if (!std.math.isFinite(p.x) or !std.math.isFinite(p.y)) return;
        const box = self.box orelse {
            self.box = .{ .left = p.x, .top = p.y, .right = p.x, .bottom = p.y };
            return;
        };
        self.box = .{ .left = @min(box.left, p.x), .top = @min(box.top, p.y), .right = @max(box.right, p.x), .bottom = @max(box.bottom, p.y) };
    }

    fn add(self: *Bounds, box: ?Box) void {
        const other = box orelse return;
        self.point(.{ .x = other.left, .y = other.top });
        self.point(.{ .x = other.right, .y = other.bottom });
    }

    /// The corners of `box`, each where `m` puts it.
    fn mapped(self: *Bounds, box: Box, m: Matrix) void {
        for ([_]f64{ box.left, box.right }) |x| for ([_]f64{ box.top, box.bottom }) |y| self.point(m.apply(.{ .x = x, .y = y }));
    }

    /// The circle of `radius` around `at`, where `m` puts it.
    fn circle(self: *Bounds, at: Point, radius: f64, m: Matrix) void {
        const middle = m.apply(at);
        const x = radius * std.math.hypot(m.a, m.c);
        const y = radius * std.math.hypot(m.b, m.d);
        self.point(.{ .x = middle.x - x, .y = middle.y - y });
        self.point(.{ .x = middle.x + x, .y = middle.y + y });
    }

    /// A path, exactly: a curve reaches as far as it does, not as its control points do (8.10). A subpath that is only a point counts when
    /// the path is nothing else.
    fn path(self: *Bounds, commands: []const canvas_path.Command) void {
        var at: Point = .{ .x = 0, .y = 0 };
        var waiting = false;
        var drawn = false;
        for (commands) |command| switch (command) {
            .move => |p| {
                at = p;
                waiting = true;
            },
            .close => {},
            else => {
                if (waiting) self.point(at);
                waiting = false;
                drawn = true;
                switch (command) {
                    .line => {},
                    .quad => |q| inline for (.{ "x", "y" }) |axis| {
                        const p0 = @field(at, axis);
                        const p1 = @field(q[0], axis);
                        const p2 = @field(q[1], axis);
                        const turn = p0 - 2 * p1 + p2;
                        if (turn != 0) self.along(command, at, (p0 - p1) / turn);
                    },
                    .cubic => |c| inline for (.{ "x", "y" }) |axis| {
                        const p0 = @field(at, axis);
                        const p1 = @field(c[0], axis);
                        const p2 = @field(c[1], axis);
                        const p3 = @field(c[2], axis);
                        // The derivative, a t^2 + b t + c, times a third.
                        const qa = p3 - 3 * p2 + 3 * p1 - p0;
                        const qb = 2 * (p2 - 2 * p1 + p0);
                        const qc = p1 - p0;
                        if (qa == 0) {
                            if (qb != 0) self.along(command, at, -qc / qb);
                        } else {
                            const inner = qb * qb - 4 * qa * qc;
                            if (inner >= 0) for ([_]f64{ -1, 1 }) |sign| self.along(command, at, (-qb + sign * @sqrt(inner)) / (2 * qa));
                        }
                    },
                    .arc => |arc| {
                        self.point(arc.startPoint());
                        // Its ellipse is furthest across at the angle atan2(c, a) and across from it, and down at atan2(d, b).
                        const t = arc.transform;
                        for ([_]f64{ std.math.atan2(t.c, t.a), std.math.atan2(t.d, t.b) }) |angle| for ([_]f64{ 0, std.math.pi }) |half| {
                            const from = if (arc.sweep < 0) arc.start + arc.sweep else arc.start;
                            const into = @mod(angle + half - from, 2 * std.math.pi);
                            if (into <= @abs(arc.sweep)) self.point(arc.pointAt(from + into));
                        };
                    },
                    .move, .close => {},
                }
                at = endOf(command) orelse at;
                self.point(at);
            },
        };
        if (!drawn and waiting) self.point(at);
    }

    /// The point of a curve from `at` at `t`, when that is on it.
    fn along(self: *Bounds, command: canvas_path.Command, at: Point, t: f64) void {
        if (!(t > 0 and t < 1)) return;
        const u = 1 - t;
        self.point(switch (command) {
            .quad => |q| .{ .x = u * u * at.x + 2 * u * t * q[0].x + t * t * q[1].x, .y = u * u * at.y + 2 * u * t * q[0].y + t * t * q[1].y },
            .cubic => |c| .{
                .x = u * u * u * at.x + 3 * u * u * t * c[0].x + 3 * u * t * t * c[1].x + t * t * t * c[2].x,
                .y = u * u * u * at.y + 3 * u * u * t * c[0].y + 3 * u * t * t * c[1].y + t * t * t * c[2].y,
            },
            else => return,
        });
    }
};

fn endOf(command: canvas_path.Command) ?Point {
    return canvas_path.lastPointIn(&.{command});
}

/// What an SVG element is to its drawing.
pub const Kind = enum {
    /// Nothing that is drawn: `defs`, a gradient, a `title`, an element of no name that SVG has.
    none,
    container,
    @"switch",
    use,
    svg,
    symbol,
    circle,
    ellipse,
    line,
    path,
    polygon,
    polyline,
    rect,
    foreign_object,
    image,
    text,
    /// A part of a text: a `tspan`, a `textPath`, and an `a` in a text.
    span,

    const names = std.StaticStringMap(Kind).initComptime(.{
        .{ "a", .container },
        .{ "g", .container },
        .{ "switch", .@"switch" },
        .{ "use", .use },
        .{ "svg", .svg },
        .{ "symbol", .symbol },
        .{ "circle", .circle },
        .{ "ellipse", .ellipse },
        .{ "line", .line },
        .{ "path", .path },
        .{ "polygon", .polygon },
        .{ "polyline", .polyline },
        .{ "rect", .rect },
        .{ "foreignObject", .foreign_object },
        .{ "image", .image },
        .{ "text", .text },
        .{ "tspan", .span },
        .{ "textPath", .span },
    });

    pub fn hasChildren(self: Kind) bool {
        return switch (self) {
            .container, .@"switch", .use, .svg, .symbol => true,
            else => false,
        };
    }

    pub fn hasViewport(self: Kind) bool {
        return self == .svg or self == .symbol;
    }

    fn isText(self: Kind) bool {
        return self == .text or self == .span;
    }

    /// SVG 2 10.1, "shape element".
    pub fn isShape(self: Kind) bool {
        return switch (self) {
            .circle, .ellipse, .line, .path, .polygon, .polyline, .rect => true,
            else => false,
        };
    }
};

/// What `node` is to the drawing that it is in.
fn kindIn(reader: NodeReader, node: *const NodeBase) Kind {
    if (node.node_type != NodeBase.ELEMENT_NODE) return .none;
    const name = reader.viewOf(node).name;
    if (name.namespace != .svg) return .none;
    const kind = Kind.names.get(name.local_name) orelse return .none;
    return if (kind == .container and std.mem.eql(u8, name.local_name, "a") and textAround(reader, node) != null) .span else kind;
}

/// The `text` element that `node` is in, with nothing but parts of a text between them.
fn textAround(reader: NodeReader, node: *const NodeBase) ?*NodeBase {
    var at = node.parent_node;
    while (at) |parent| : (at = parent.parent_node) {
        if (parent.node_type != NodeBase.ELEMENT_NODE) return null;
        const name = reader.viewOf(parent).name;
        if (name.namespace != .svg) return null;
        switch (Kind.names.get(name.local_name) orelse return null) {
            .text => return parent,
            .span => {},
            else => if (!std.mem.eql(u8, name.local_name, "a")) return null,
        }
    }
    return null;
}

/// Whether `node` is a part of the text that `holder`, a `text` element or a part of one, holds. A `textPath` in a `tspan` is none (11.8.1:
/// it is no text content child element of that; so in all three browsers).
fn isPartOf(reader: NodeReader, node: *const NodeBase, holder: *const NodeBase) bool {
    if (kindIn(reader, node) != .span) return false;
    if (!std.mem.eql(u8, reader.viewOf(node).name.local_name, "textPath")) return true;
    const around = reader.viewOf(holder).name.local_name;
    return std.mem.eql(u8, around, "text") or std.mem.eql(u8, around, "a");
}

/// Whether SVG draws such an element at all: of the symbols, one "that is instanced by a use element", and not the one that it is an
/// instance of (5.5).
fn mayBeDrawn(node: *const NodeBase, kind: Kind) bool {
    return kind != .none and (kind != .symbol or useOf(node) != null);
}

/// Whether `node`, which is `kind`, is among what `holder`, the element around it, draws. `asks_languages` as in `svg_conditions.hold`.
fn holds(reader: NodeReader, holder: *NodeBase, node: *const NodeBase, kind: Kind, asks_languages: *bool) bool {
    return switch (kindIn(reader, holder)) {
        .container, .svg, .symbol => kind != .span,
        // Its instances, and none of its own children.
        .use => node.parent_node != holder,
        .@"switch" => kind != .span and svg_conditions.chosenOf(holder, asks_languages) == node,
        .text, .span => isPartOf(reader, node, holder),
        else => false,
    };
}

/// Whether the drawings that `element` is in draw it, whatever its style and those around it say (style.engine `isRenderedForFocus` has those): what is in a
/// `defs`, a `clipPath` or a gradient, a `symbol` itself, a `title` and what a condition or a `switch` leaves out are drawn nowhere, however they are styled
/// (SVG 2 3.2, "never-rendered element"; 5.6), nor is HTML in a `foreignObject` there. An element in no drawing is held by none.
///
/// Blink and Gecko ask the box: one below a LayoutSVGHiddenContainer takes no focus, nor a frame that has NS_FRAME_IS_NONDISPLAY. Here it is the tree that says
/// so, and says it only of an element that is asked about.
///
/// HTML that a script put into a drawing with no `foreignObject` around it, which no browser draws, is not looked for in a document that never had one: that
/// would be a walk for each element of a page.
pub fn isDrawable(element: *NodeBase) bool {
    const reader = NodeReader.of(runtime.BrowserScope.ofInstance(element.instance())) orelse return true;
    var asks_languages = false;
    var at = element;
    while (true) {
        const view = reader.viewOf(at);
        const is_svg = view.name.namespace == .svg;
        if (!is_svg) if (at.getNodeDocument()) |document| if (!document.documentBits().foreign_objects_seen) return true;
        const kind = if (is_svg) kindIn(reader, at) else .none;
        if (is_svg and !(mayBeDrawn(at, kind) and svg_conditions.hold(view, at.instance(), &asks_languages))) return false;
        var holder = style_engine.whatItIsIn(at) orelse return !is_svg or kind == .svg;
        while (holder.node_type != NodeBase.ELEMENT_NODE) holder = style_engine.whatItIsIn(holder) orelse return !is_svg or kind == .svg;
        const held = switch (kindIn(reader, holder)) {
            // What begins there is none of the drawing around it (8.8).
            .foreign_object => !is_svg or kind == .svg,
            else => if (reader.viewOf(holder).name.namespace != .svg) !is_svg or kind == .svg else is_svg and holds(reader, holder, at, kind, &asks_languages),
        };
        if (!held) return false;
        at = holder;
    }
}

/// What `node` is for "find the non-container graphics elements" (SVG 2 5.13.2): one that holds others, one that is drawn by itself - a `use`
/// element too, which is in the lists of what a rectangle has - or neither.
pub fn roleOf(node: *const NodeBase) enum { container, graphics, other } {
    if (node.node_type != NodeBase.ELEMENT_NODE) return .other;
    const name = element_data.ofElement(node).name;
    if (name.namespace != .svg) return .other;
    return switch (Kind.names.get(name.local_name) orelse return .other) {
        .container, .@"switch", .svg => .container,
        .use, .circle, .ellipse, .line, .path, .polygon, .polyline, .rect, .foreign_object, .image, .text => .graphics,
        .none, .symbol, .span => .other,
    };
}

/// The outermost svg element of the drawing that `element` is in: itself for one. Null for an element that is in none.
pub fn outermostOf(element: *NodeBase) ?*NodeBase {
    var svg = svg_fragments.ownerSvg(element) orelse {
        const reader = NodeReader.of(runtime.BrowserScope.ofInstance(element.instance())) orelse return null;
        const name = reader.viewOf(element).name;
        return if (name.namespace == .svg and std.mem.eql(u8, name.local_name, "svg")) element else null;
    };
    while (svg_fragments.ownerSvg(svg)) |around| svg = around;
    return svg;
}

/// The drawing that a document keeps (`Drawing.begin`), in its rare data.
pub const Kept = struct {
    /// The outermost svg element that was read last, and the version of the document's tree then.
    asked: ?*const NodeBase = null,
    version: u64 = 0,
    drawing: ?*Drawing = null,

    /// The drawing at `place`, if what it says is of `epoch`, and of the document's tree at `version` where it says something of a text:
    /// the characters of a text are in no style.
    fn standing(self: *Kept, epoch: u32, version: u64, place: Rect) ?*Drawing {
        const drawing = self.drawing.?;
        const memo = drawing.memo.?;
        if (memo.epoch != epoch or memo.version != version and memo.texts.count() != 0) return null;
        memo.version = version;
        drawing.place = place;
        return drawing;
    }

    /// Let go of the drawing of `document`, if something changed that one of its reads depends on: a frame asks (update_the_rendering
    /// `styleAndLayout`), so that it does not stay until script reads one again. A document that keeps none answers by one load.
    pub fn sweep(document: *runtime.Instance) void {
        const state = document_internals.getInternal(document) orelse return;
        const rare = state.rareData() orelse return;
        const drawing = rare.drawing.drawing orelse return;
        if (drawing.readers != 0) return;
        const memo = drawing.memo.?;
        // In another tree than the one that it was read in the svg element may be gone.
        if (state.refcounts.version.tree == memo.version) if (drawing.svg.registeredInstance()) |element| {
            if (style_engine.provenEpoch(element) catch null) |epoch| if (epoch == memo.epoch) return;
        };
        rare.drawing.deinit();
    }

    pub fn deinit(self: *Kept) void {
        const drawing = self.drawing orelse return;
        self.drawing = null;
        const memo = drawing.memo.?;
        drawing.memo = null;
        memo.deinit();
        drawing.allocator.destroy(memo);
        drawing.end();
    }
};

/// What the reads of a drawing found: true for as long as no style, no attribute and no text of the document changes, and the svg element is
/// as large.
const Memo = struct {
    /// What `epoch` calls that time (style.engine.provenEpoch), and the version of the document's tree in it.
    epoch: u32,
    version: u64,
    allocator: Allocator,
    /// The outlines, the lengths and the list.
    arena: std.heap.ArenaAllocator,
    /// The elements whose style was read: it is the one that they have.
    styled: std.AutoHashMapUnmanaged(*const NodeBase, void) = .empty,
    places: std.AutoHashMapUnmanaged(*const NodeBase, ?Placed) = .empty,
    viewports: std.AutoHashMapUnmanaged(*const NodeBase, Matrix) = .empty,
    bounds: std.AutoHashMapUnmanaged(Asked, ?Box) = .empty,
    outlines: std.AutoHashMapUnmanaged(*const NodeBase, ?[]const canvas_path.Command) = .empty,
    measured: std.AutoHashMapUnmanaged(*const NodeBase, path_length.Measured) = .empty,
    texts: Texts = .empty,
    items: ?[]const Item = null,

    const Asked = struct { node: *const NodeBase, parts: Parts, placed: bool };

    /// By their `text` elements, and by whether a transform waits for them (`Drawing.finding`).
    const Texts = std.AutoHashMapUnmanaged(TextAsked, *const svg_text.Text);
    const TextAsked = struct { *const NodeBase, bool };

    /// Nothing is known any more. (What was handed out stays until the end.)
    fn forget(self: *Memo) void {
        self.styled.clearRetainingCapacity();
        self.places.clearRetainingCapacity();
        self.viewports.clearRetainingCapacity();
        self.bounds.clearRetainingCapacity();
        self.outlines.clearRetainingCapacity();
        self.measured.clearRetainingCapacity();
        self.texts.clearRetainingCapacity();
        self.items = null;
    }

    fn deinit(self: *Memo) void {
        self.styled.deinit(self.allocator);
        self.places.deinit(self.allocator);
        self.viewports.deinit(self.allocator);
        self.bounds.deinit(self.allocator);
        self.outlines.deinit(self.allocator);
        self.measured.deinit(self.allocator);
        self.texts.deinit(self.allocator);
        self.arena.deinit();
    }
};

/// Where an element that is shown is: from its coordinates to the content box of the outermost svg element. One whose `display` is `contents`
/// has no place itself, and what is in it has this one.
const Placed = struct { matrix: Matrix, stripped: bool };

/// What a hit test may find, in the order that it asks: a shape, or a container that is hit by its box.
const Item = struct {
    node: *NodeBase,
    kind: Kind,
    matrix: Matrix,
    /// No point outside of this box is a hit, in the coordinates of the outermost svg element's content box.
    reach: Box,
    /// The element, or one around it, does not show all of itself.
    clipped: bool,
};

/// One read of one drawing.
pub const Drawing = struct {
    allocator: Allocator,
    reader: NodeReader,
    /// The outermost svg element.
    svg: *NodeBase,
    /// Its content box on the page, in the coordinates of the page's viewport - or, with `seen`, from the corner of its border box.
    place: Rect,
    /// The `viewBox` of a picture that has none (`beginFile`).
    own_box: Rect = .{ .x = 0, .y = 0, .width = 0, .height = 0 },
    /// What the URL of its document says of its view.
    view: ?svg_view.View = null,
    /// From there to the viewport, where transforms of it or of the boxes around it move the drawing (CSS Transforms 1): who begins a read says
    /// so (html.layout_reads `drawingOf`).
    seen: ?Matrix = null,
    host: *const Host,
    /// The boxes that the transforms of elements turn around (`referenceBox`), where those are the elements' own: each is found once.
    boxes: std.AutoHashMapUnmanaged(*const NodeBase, css.used_transform.Reference) = .empty,
    /// While one of them is being found.
    finding: bool = false,
    /// What the computed styles of its elements are read through, made for the first one.
    styles: ?*Styles = null,
    /// What earlier reads found, of a drawing that its document keeps.
    memo: ?*Memo = null,
    /// How many reads of a kept drawing are going on.
    readers: u8 = 0,
    /// This read met something that changes with no change of a style or of an attribute: what it finds is not kept.
    unsettled: bool = false,
    /// The texts that no memo has: this read's own.
    texts: ?*OwnTexts = null,
    /// An `animateMotion` moves an element of the document (`motionOf`).
    moves: bool = false,

    const OwnTexts = struct { arena: std.heap.ArenaAllocator, known: Memo.Texts = .empty };

    /// One reader for all of them: it looks once at what every style depends on, and knows the elements above the one that it read last
    /// (style.engine.TreeStyleReader). No script runs in a read.
    const Styles = struct {
        reader: style_engine.TreeStyleReader,
        /// Null where the document is gone.
        scope: ?style_engine.ReadScope,
    };

    /// The drawing of `svg`, placed at `place`, for one read, which ends it (`end`). Null where its document is gone.
    ///
    /// The second read with nothing changed between the two makes it one that the document keeps: a page asks for the boxes of a hundred bars
    /// in a row, and for what is under the mouse at each of its moves. What is read once costs no more than the read.
    pub fn begin(allocator: Allocator, svg: *NodeBase, place: Rect, host: *const Host) Error!?*Drawing {
        if (try keptOf(svg, place, host)) |drawing| {
            drawing.readers += 1;
            return drawing;
        }
        return beginWith(allocator, of(allocator, svg, place, host));
    }

    /// `begin` where no layout places `svg`, in no document or not displayed, or where nobody has it at hand: as large as its `width` and `height` say, if they need no box.
    ///
    /// One that says neither and is displayed is 300 by 150, as an image that nobody says a size of (CSS Images 3 5.3): a `mask` in it whose parts are "100%" wide has them so (Chrome 160 and Firefox 162).
    pub fn beginAlone(allocator: Allocator, svg: *NodeBase, host: *const Host) Error!?*Drawing {
        const self = (try beginWith(allocator, of(allocator, svg, .{}, host))) orelse return null;
        errdefer self.end();
        if (self.kindOf(svg) == .svg) for ([_]*f64{ &self.place.width, &self.place.height }, [_][]const u8{ "width", "height" }, [_]css.properties.Longhand{ .width, .height }, [_]f64{ 300, 150 }) |side, name, longhand, natural| {
            side.* = (try self.attribute(svg, name, .{ .length = 0 })) orelse said: {
                const held = (try self.styleOf(svg)) orelse break :said 0;
                defer held.release();
                if (held.style.display().box == .none) break :said 0;
                const value = held.style.get(longhand);
                break :said switch (value) {
                    .length => |length| if (length.unit == .px) length.value else 0,
                    .keyword => |keyword| if (keyword == .auto) natural else 0,
                    else => 0,
                };
            };
        };
        return self;
    }

    /// `begin` for the layout, which asks while it lays `svg` out, with a content box as large as `size`: nothing of it is kept.
    pub fn beginInside(allocator: Allocator, svg: *NodeBase, size: [2]f64) Error!?*Drawing {
        return beginWith(allocator, of(allocator, svg, .{ .width = size[0], .height = size[1] }, &no_page));
    }

    /// `begin` for a picture of `svg`, the root of a file of its own, as large as `size`.
    ///
    /// `is_image`: it is a picture in a page, which is as large as its place says: one with a width and a height and no `viewBox` has one that is as large as these, and `none` for
    /// its `preserveAspectRatio`: it is stretched to its place. (No text says so, and Chrome, Firefox and
    /// Safari do it: SVGSVGElement::CurrentViewBoxRect, SVGSVGElement::GetViewBoxTransform with ShouldSynthesizeViewBox, RenderSVGViewportContainer; read for the rule. An `<object>` shows a document, which has
    /// none.)
    pub fn beginFile(allocator: Allocator, svg: *NodeBase, size: [2]f64, is_image: bool, host: *const Host) Error!?*Drawing {
        const drawing = try beginWith(allocator, of(allocator, svg, .{ .width = size[0], .height = size[1] }, host)) orelse return null;
        if (is_image) for ([2][]const u8{ "width", "height" }, [2]*f64{ &drawing.own_box.width, &drawing.own_box.height }) |name, side| {
            const length = drawing.lengthOf(svg, name) orelse continue;
            if (length.unit != .percentage) side.* = svg_lengths.toUserUnits64(length, .{ .element = svg.instance() });
        };
        return drawing;
    }

    /// The `viewBox` of svg element or symbol `node`; with no size where it has none.
    fn boxOfView(self: *const Drawing, node: *NodeBase) Rect {
        const box = svg_reflection.viewBox(node.instance(), .animated);
        const its: Rect = .{ .x = box.x, .y = box.y, .width = box.width, .height = box.height };
        if (node != self.svg) return its;
        const all = if (its.width > 0 and its.height > 0) its else self.own_box;
        const view = self.view orelse return all;
        const part = view.box orelse return all;
        if (!view.in_percent) return .{ .x = part.x, .y = part.y, .width = part.width, .height = part.height };
        // (Of what the root shows: all of its `viewBox`, or as many pixels as its place has.)
        const whole: Rect = if (all.width > 0 and all.height > 0) all else .{ .width = self.place.width, .height = self.place.height };
        return .{ .x = whole.x + whole.width * part.x / 100, .y = whole.y + whole.height * part.y / 100, .width = whole.width * part.width / 100, .height = whole.height * part.height / 100 };
    }

    fn hasViewBox(node: *NodeBase) bool {
        const box = svg_reflection.viewBox(node.instance(), .animated);
        return box.width > 0 and box.height > 0;
    }

    /// Whether anything is drawn of what is in `node`, an svg element: "a value of zero disables rendering of the element" (8.6).
    pub fn showsAnything(self: *const Drawing, node: *NodeBase) bool {
        if (node == self.svg) if (self.view) |view| if (view.box) |box| return box.width > 0 and box.height > 0;
        const box = svg_values.parseViewBox(svg_reflection.text(node.instance(), "viewBox", .animated) orelse return true) orelse return true;
        return box.width > 0 and box.height > 0;
    }

    fn beginWith(allocator: Allocator, made: ?Drawing) Error!?*Drawing {
        const drawing = try allocator.create(Drawing);
        drawing.* = made orelse {
            allocator.destroy(drawing);
            return null;
        };
        return drawing;
    }

    /// The read is over.
    pub fn end(self: *Drawing) void {
        if (self.memo != null) {
            self.readers -= 1;
            if (self.readers != 0) return;
            if (self.unsettled) self.boxes.clearRetainingCapacity();
            self.unsettled = false;
            self.dropOwnTexts();
            return self.closeStyles();
        }
        const allocator = self.allocator;
        self.closeStyles();
        self.dropOwnTexts();
        self.boxes.deinit(allocator);
        allocator.destroy(self);
    }

    fn dropOwnTexts(self: *Drawing) void {
        const texts = self.texts orelse return;
        self.texts = null;
        texts.arena.deinit();
        self.allocator.destroy(texts);
    }

    /// The drawing of `svg` that its document keeps, if it stands, or from now on; null for one that is read for the first time since a change.
    fn keptOf(svg: *NodeBase, place: Rect, host: *const Host) Error!?*Drawing {
        const document = (if (svg.documentIsLive()) svg.documentInstance() else null) orelse return null;
        const element = svg.registeredInstance() orelse return null;
        const state = document_internals.getInternal(document) orelse return null;
        const rare = try state.ensureRareData(document);
        const slot = &rare.drawing;
        const as_large = if (slot.drawing) |drawing| drawing.svg == svg and drawing.place.width == place.width and drawing.place.height == place.height else false;
        const version = state.refcounts.version.tree;
        if (as_large) if (try style_engine.provenEpoch(element)) |epoch| if (slot.standing(epoch, version, place)) |drawing| return drawing;
        // A read inside of another one leaves that its drawing.
        if (slot.drawing) |drawing| if (drawing.readers != 0) return null;
        if (slot.asked != svg or slot.version != version) {
            slot.asked = svg;
            slot.version = version;
            return null;
        }
        // An animated attribute has another value at another time, with nothing changed (SVG Animations 2).
        if (rare.smil.timelines.items.len != 0) return null;
        const epoch = (try epochOf(element)) orelse return null;
        // The proof had forgotten the svg element, for others that script read.
        if (as_large) if (slot.standing(epoch, version, place)) |drawing| return drawing;
        slot.deinit();
        const allocator = state.allocator;
        const drawing = (try beginWith(allocator, of(allocator, svg, place, host))) orelse return null;
        errdefer drawing.end();
        const memo = try allocator.create(Memo);
        memo.* = .{ .epoch = epoch, .version = version, .allocator = allocator, .arena = .init(allocator) };
        drawing.memo = memo;
        slot.drawing = drawing;
        return drawing;
    }

    /// The epoch that every style of the document stands in, which a read of `element` alone tells: the first of a document has no proof.
    fn epochOf(element: *runtime.Instance) Error!?u32 {
        for (0..3) |_| {
            if (try style_engine.provenEpoch(element)) |epoch| return epoch;
            const style = (try style_engine.computedStyle(element, null)) orelse return null;
            defer style.release();
        }
        return null;
    }

    /// The memo, if what is found now may go there.
    fn keeping(self: *const Drawing) ?*Memo {
        return if (self.unsettled) null else self.memo;
    }

    fn openStyles(self: *Drawing) Error!*Styles {
        const styles = try self.allocator.create(Styles);
        styles.reader = .init(self.allocator);
        const document = if (self.svg.documentIsLive()) self.svg.documentInstance() else null;
        styles.scope = if (document) |its| styles.reader.open(its) else null;
        self.styles = styles;
        return styles;
    }

    fn closeStyles(self: *Drawing) void {
        const styles = self.styles orelse return;
        self.styles = null;
        if (styles.scope) |scope| scope.close();
        styles.reader.deinit();
        self.allocator.destroy(styles);
    }

    fn of(allocator: Allocator, svg: *NodeBase, place: Rect, host: *const Host) ?Drawing {
        const reader = NodeReader.of(runtime.BrowserScope.ofInstance(svg.instance())) orelse return null;
        const document = if (svg.documentIsLive()) svg.documentInstance() else null;
        return .{
            .allocator = allocator,
            .reader = reader,
            .svg = svg,
            .place = place,
            .host = host,
            .view = .of(svg),
            .moves = if (document) |its| document_animations.hasMotions(its) else false,
        };
    }

    // ------------------------------------------------------------------------------------------------------------------------------------
    // What the callers ask
    // ------------------------------------------------------------------------------------------------------------------------------------

    /// getCTM() with `.viewport`, getScreenCTM() with `.page`.
    ///
    /// The outermost svg element's own getCTM() is its `viewBox`'s matrix, as in Chrome and Safari: SVG 2 has it go on to the document's
    /// viewport, which is what getScreenCTM() is for and no browser does; Firefox gives the identity.
    pub fn matrixOf(self: *Drawing, element: *NodeBase, scope: enum { viewport, page }) Error!Matrix {
        switch (scope) {
            .viewport => if (self.memo) |memo| if (memo.viewports.get(element)) |known| return known,
            .page => if (try self.placedOf(element)) |placed| return self.onPage(placed.matrix),
        }
        var matrix = try self.own(element, self.kindOf(element));
        var node = element;
        while (node != self.svg) {
            if (scope == .viewport and node != element and self.kindOf(node).hasViewport()) break;
            node = svg_fragments.elementAbove(node) orelse break;
            matrix = (try self.own(node, self.kindOf(node))).multiply(matrix);
        }
        if (scope == .page) return self.onPage(matrix);
        if (self.keeping()) |memo| try memo.viewports.put(memo.allocator, element, matrix);
        return matrix;
    }

    /// `matrix` to the content box of the outermost svg element, as one to the page.
    fn onPage(self: *const Drawing, matrix: Matrix) Matrix {
        const placed = Matrix.identity.translate(self.place.x, self.place.y).multiply(matrix);
        return if (self.seen) |seen| seen.multiply(placed) else placed;
    }

    /// getBBox(): the box of `parts` of `element`, in its own coordinates; null for one that has none, which is one of 0 by 0 at 0, 0.
    ///
    /// An element that is not displayed has a box as if it were (8.10), one of a `defs` or in a `g` that is not displayed: so in Chrome
    /// and Safari, while Firefox says nothing. One whose own `display` is none has none in all three, against the text, and so has a `use`
    /// element that shows nothing, which the text puts at its `x` and `y` (w3c/svgwg#1018 has been decided for that since).
    pub fn boxOf(self: *Drawing, element: *NodeBase, parts: Parts) Error!?Rect {
        const asked: Memo.Asked = .{ .node = element, .parts = parts, .placed = false };
        const known = if (self.memo) |memo| memo.bounds.get(asked) else null;
        if (builtin.mode != .debug) if (known) |box| return if (box) |its| its.rect() else null;
        const box = if (try self.standing(element, self.kindOf(element)) == .drawn) try self.bounds(element, .identity, parts) else null;
        if (known) |kept| invariant.assert(std.meta.eql(kept, box), @src());
        if (self.keeping()) |memo| try memo.bounds.put(memo.allocator, asked, box);
        return if (box) |its| its.rect() else null;
    }

    /// The one rectangle of getClientRects() (CSSOM View 6: "if the element has an associated SVG layout box return a DOMRectList object
    /// containing a single DOMRect object that describes the bounding box of the element as defined by the SVG specification, applying the
    /// transforms that apply to the element and its ancestors"); null for an element that has no such box.
    ///
    /// The box is the smallest around the turned shape, which Firefox gives as well; Chrome and Safari turn the shape's box, and give the
    /// box around that. The stroke is no part of it, which is Firefox's alone; it is asked for by an IntersectionObserver.
    ///
    /// What draws nothing is where it begins, "positioned at the point (0,0) for the purposes of calculating a bounding box", and a `use`
    /// element, whose `x` and `y` are a translation, at those (Chrome, Safari; Firefox: 0, 0).
    pub fn pageBoxOf(self: *Drawing, element: *NodeBase, parts: Parts) Error!?Rect {
        const placed = (try self.placedOf(element)) orelse return null;
        if (placed.stripped) return null;
        // Where the page turns it once more it is the box around the shape that is turned by both (Chrome, Safari), and not one around its box in the
        // drawing (Firefox).
        if (self.seen) |seen| if (seen.b != 0 or seen.c != 0) return (try self.boxUnder(element, self.onPage(placed.matrix), parts)).rect();
        const asked: Memo.Asked = .{ .node = element, .parts = parts, .placed = true };
        const known = if (self.memo) |memo| memo.bounds.get(asked) else null;
        if (builtin.mode != .debug) if (known) |box| return self.placedRect(box.?);
        const box = try self.boxUnder(element, placed.matrix, parts);
        if (known) |kept| invariant.assert(std.meta.eql(kept.?, box), @src());
        if (self.keeping()) |memo| try memo.bounds.put(memo.allocator, asked, box);
        return self.placedRect(box);
    }

    /// The box of `element` where `matrix` takes it, or the point there where it begins.
    fn boxUnder(self: *Drawing, element: *NodeBase, matrix: Matrix, parts: Parts) Error!Box {
        if (try self.bounds(element, matrix, parts)) |box| return box;
        const at = matrix.apply(if (self.kindOf(element) == .use) try self.placeIn(element) else .{ .x = 0, .y = 0 });
        return .{ .left = at.x, .top = at.y, .right = at.x, .bottom = at.y };
    }

    /// `box`, in the content box of the outermost svg element, on the page.
    fn placedRect(self: *const Drawing, box: Box) Rect {
        var out = box.rect();
        out.x += self.place.x;
        out.y += self.place.y;
        const seen = self.seen orelse return out;
        var around: Bounds = .{};
        around.mapped(.ofRect(out), seen);
        return if (around.box) |all| all.rect() else out;
    }

    /// Whether `element` is one of those that the drawing shows: each element up to the outermost svg element is displayed, and holds
    /// what is in it.
    pub fn isShown(self: *Drawing, element: *NodeBase) Error!bool {
        const placed = (try self.placedOf(element)) orelse return false;
        return !placed.stripped;
    }

    /// Where `element` is, null for one that is not shown (`isShown`). Found from the outside in, so that it is the same whether or not
    /// the place of what is around it was known.
    fn placedOf(self: *Drawing, element: *NodeBase) Error!?Placed {
        if (builtin.mode != .debug) if (self.memo) |memo| if (memo.places.get(element)) |known| return known;
        var inside: std.ArrayList(*NodeBase) = .empty;
        defer inside.deinit(self.allocator);
        var node = element;
        var around: ?Placed = .{ .matrix = .identity, .stripped = false };
        while (true) {
            if (self.memo) |memo| if (node != element) if (memo.places.get(node)) |known| {
                around = known;
                break;
            };
            try inside.append(self.allocator, node);
            if (node == self.svg) break;
            node = svg_fragments.elementAbove(node) orelse {
                around = null;
                break;
            };
        }
        while (inside.pop()) |one| {
            if (around) |outer| around = if (try self.stepOf(one)) |step| .{ .matrix = outer.matrix.multiply(step.matrix), .stripped = step.stripped } else null;
            const memo = self.keeping() orelse continue;
            const entry = try memo.places.getOrPut(memo.allocator, one);
            if (entry.found_existing) invariant.assert(std.meta.eql(entry.value_ptr.*, around), @src());
            entry.value_ptr.* = around;
        }
        return around;
    }

    /// What `node` adds to the place of what is around it: null where the drawing does not show it, or what holds it does not.
    fn stepOf(self: *Drawing, node: *NodeBase) Error!?Placed {
        const kind = self.kindOf(node);
        if (!mayBeDrawn(node, kind)) return null;
        if (node != self.svg) {
            const holder = svg_fragments.elementAbove(node) orelse return null;
            if (!holds(self.reader, holder, node, kind, &self.unsettled)) return null;
        }
        const held = (try self.styleOf(node)) orelse return null;
        defer held.release();
        const its = displayed(held.style, kind);
        if (its == .away or !self.conditionsHold(node)) return null;
        return .{ .matrix = try self.ownWith(node, kind, held.style), .stripped = its == .stripped };
    }

    /// What the nearest element around `element` in the drawing that hides anything of what is in it leaves to be seen, on the page: one with a
    /// clip path, or with a viewport that shows nothing beyond itself. The box around it, where it is no rectangle; one that ends before it
    /// begins where nothing is seen.
    pub fn clipAround(self: *Drawing, element: *NodeBase, within: ?*NodeBase) Error!?struct { node: *NodeBase, box: Box } {
        const everything: Box = .{ .left = -std.math.inf(f64), .top = -std.math.inf(f64), .right = std.math.inf(f64), .bottom = std.math.inf(f64) };
        var node = element;
        while (node != self.svg) {
            node = svg_fragments.elementAbove(node) orelse return null;
            if (node == within) return null;
            const kind = self.kindOf(node);
            const held = (try self.styleOf(node)) orelse return null;
            defer held.release();
            if (displayed(held.style, kind) != .drawn) continue;
            if (held.style.get(.clip_path) == .keyword and !(kind.hasViewport() and held.style.keyword(.overflow_x) != .visible)) continue;
            const box = (try self.clippedBox(node, kind, try self.matrixOf(node, .page), everything)) orelse Box{ .left = 0, .top = 0, .right = -1, .bottom = -1 };
            if (std.meta.eql(box, everything)) continue;
            return .{ .node = node, .box = box };
        }
        return null;
    }

    /// A foreignObject that the drawing shows (`foreignObjects`): how wide and how high it is, 0 where its `width` or its `height` is `auto` or no more than
    /// that, and what takes a point from its corner to the content box of the outermost svg element.
    pub const Foreign = struct { node: *NodeBase, width: f64, height: f64, matrix: Matrix };

    /// Every foreignObject element that the drawing shows, in the order that it paints them in, which is that of the tree, to `out`, a list of `allocator`'s.
    /// `Heard.foreign` is told of each one that is there, shown or not, and `Heard.children` of each element whose children were looked through for one. (What a
    /// `use` element shows has none: 5.6.2.)
    pub fn foreignObjects(self: *Drawing, allocator: Allocator, out: *std.ArrayList(Foreign), comptime Heard: type) Error!void {
        Heard.children(self.svg);
        var next = self.svg.firstChild();
        while (next) |node| {
            const kind = self.kindOf(node);
            if (kind == .foreign_object) {
                Heard.foreign(self.svg, node);
                if (try self.placedOf(node)) |placed| if (!placed.stripped) try out.append(allocator, try self.foreignOf(node, placed.matrix));
            }
            const into = switch (kind) {
                .container, .@"switch", .svg => inside: {
                    Heard.children(node);
                    break :inside node.firstChild();
                },
                else => null,
            };
            next = into orelse beside: {
                var at = node;
                while (at.next_sibling == null) {
                    at = at.parent_node orelse break :beside null;
                    if (at == self.svg) break :beside null;
                }
                break :beside at.next_sibling;
            };
        }
    }

    fn foreignOf(self: *Drawing, node: *NodeBase, matrix: Matrix) Error!Foreign {
        const held = try self.styleOf(node);
        defer if (held) |style| style.release();
        const style = if (held) |its| its.style else null;
        var around: Around = .{ .drawing = self, .node = node };
        const x = try self.propertyOf(node, style, .x, .{ .across = &around }) orelse 0;
        const y = try self.propertyOf(node, style, .y, .{ .down = &around }) orelse 0;
        return .{
            .node = node,
            .width = @max(0, try self.propertyOf(node, style, .width, .{ .across = &around }) orelse 0),
            .height = @max(0, try self.propertyOf(node, style, .height, .{ .down = &around }) orelse 0),
            .matrix = matrix.translate(x, y),
        };
    }

    /// The elements at (`x`, `y`) of the page, topmost first, appended to `out`, a list of `allocator`'s. The outermost svg element is not among them: the layout
    /// answers for its box. What a `use` element shows is the `use` element itself, once.
    pub fn elementsAt(self: *Drawing, allocator: Allocator, x: f64, y: f64, targets: Targets, out: *std.ArrayList(*NodeBase)) Error!void {
        // Where the drawing has what is seen there: it is looked for in the drawing, as if that stood where it was laid out.
        const outside = self.seen;
        self.seen = null;
        defer self.seen = outside;
        const at: Point = if (outside) |seen| (seen.invert() orelse return).apply(.{ .x = x, .y = y }) else .{ .x = x, .y = y };
        // An outermost svg element that clips does so at its content box. One that does not is asked where it has its box alone, which is
        // where the layout finds it (Chrome and Firefox find what is drawn outside of it too, Safari does not).
        if (try self.clipOf(self.svg, self.place)) |seen_in| if (!Box.ofRect(seen_in).has(at)) return;
        const first = out.items.len;
        if (self.memo != null) if (try self.itemsOf()) |items| {
            const its: Point = .{ .x = at.x - self.place.x, .y = at.y - self.place.y };
            for (items) |item| {
                if (!item.reach.has(its)) continue;
                if (item.clipped and !try self.isSeenAt(item.node, at)) continue;
                try self.hit(allocator, item.node, item.kind, self.onPage(item.matrix), at, targets, first, out);
            }
            if (builtin.mode != .debug) return;
            var again: std.ArrayList(*NodeBase) = .empty;
            defer again.deinit(self.allocator);
            try self.walkAt(self.allocator, at, targets, 0, &again);
            invariant.assert(std.mem.eql(*NodeBase, again.items, out.items[first..]), @src());
            return;
        };
        try self.walkAt(allocator, at, targets, first, out);
    }

    /// `elementsAt`, by a walk of the drawing from its last element back.
    fn walkAt(self: *Drawing, allocator: Allocator, at: Point, targets: Targets, first: usize, out: *std.ArrayList(*NodeBase)) Error!void {
        var levels: std.ArrayList(Level) = .empty;
        defer levels.deinit(self.allocator);
        try levels.append(self.allocator, .{ .node = self.svg, .kind = .svg, .matrix = try self.own(self.svg, .svg) });
        while (levels.items.len > 0) {
            const top = &levels.items[levels.items.len - 1];
            const child = (try self.nextDrawn(top, .last_first)) orelse {
                const done = levels.pop().?;
                if (done.node != self.svg) try self.hit(allocator, done.node, done.kind, self.onPage(done.matrix), at, targets, first, out);
                continue;
            };
            const kind = self.kindOf(child);
            const matrix = top.matrix.multiply(try self.own(child, kind));
            const own_point = (self.onPage(matrix).invert() orelse continue).apply(at);
            if (!try self.isUnclipped(child, kind, self.onPage(top.matrix), at, own_point, 0)) continue;
            if (kind.hasChildren()) {
                try levels.append(self.allocator, .{ .node = child, .kind = kind, .matrix = matrix });
            } else try self.hit(allocator, child, kind, self.onPage(matrix), at, targets, first, out);
        }
    }

    /// Append what of `node`, whose coordinates `matrix` takes to the page, is hit at `at`: a shape, a container by its box, and of a text
    /// the elements whose letters are there.
    fn hit(self: *Drawing, allocator: Allocator, node: *NodeBase, kind: Kind, matrix: Matrix, at: Point, targets: Targets, first: usize, out: *std.ArrayList(*NodeBase)) Error!void {
        const own_point = (matrix.invert() orelse return).apply(at);
        if (kind == .text) return self.hitText(allocator, node, own_point, targets, first, out);
        const is_hit = if (kind.hasChildren()) try self.boxTakes(node, kind, own_point) else try self.takes(node, kind, matrix, at, own_point, targets);
        if (is_hit) try found(allocator, node, first, out);
    }

    /// Whether `element` shows what it has at `at`, a point of the page, and each element around it.
    fn isSeenAt(self: *Drawing, element: *NodeBase, at: Point) Error!bool {
        var node = element;
        while (node != self.svg) {
            const holder = svg_fragments.elementAbove(node) orelse return false;
            const around = (try self.placedOf(holder)) orelse return false;
            const kind = self.kindOf(node);
            const own_point = (self.onPage(around.matrix.multiply(try self.own(node, kind))).invert() orelse return false).apply(at);
            if (!try self.isUnclipped(node, kind, self.onPage(around.matrix), at, own_point, 0)) return false;
            node = holder;
        }
        return true;
    }

    /// All that a hit test may find, in the order that `walkAt` asks; null where that is not known for longer than this read.
    fn itemsOf(self: *Drawing) Error!?[]const Item {
        const memo = self.memo.?;
        if (memo.items) |items| return items;
        var items: std.ArrayList(Item) = .empty;
        defer items.deinit(self.allocator);
        var levels: std.ArrayList(Level) = .empty;
        defer levels.deinit(self.allocator);
        try levels.append(self.allocator, .{ .node = self.svg, .kind = .svg, .matrix = try self.own(self.svg, .svg) });
        while (levels.items.len > 0) {
            const top = &levels.items[levels.items.len - 1];
            const child = (try self.nextDrawn(top, .last_first)) orelse {
                const done = levels.pop().?;
                if (done.node == self.svg) break;
                if (try self.reachOf(done.node, done.kind, done.matrix)) |reach|
                    try items.append(self.allocator, .{ .node = done.node, .kind = done.kind, .matrix = done.matrix, .reach = reach, .clipped = done.clipped });
                continue;
            };
            const kind = self.kindOf(child);
            const matrix = top.matrix.multiply(try self.own(child, kind));
            if (self.onPage(matrix).invert() == null) continue;
            const clipped = top.clipped or try self.isClipped(child, kind);
            if (kind.hasChildren()) {
                try levels.append(self.allocator, .{ .node = child, .kind = kind, .matrix = matrix, .clipped = clipped });
            } else if (try self.reachOf(child, kind, matrix)) |reach|
                try items.append(self.allocator, .{ .node = child, .kind = kind, .matrix = matrix, .reach = reach, .clipped = clipped });
        }
        if (self.unsettled) return null;
        memo.items = try memo.arena.allocator().dupe(Item, items.items);
        return memo.items;
    }

    /// Whether `isUnclipped` can say no for `node`.
    fn isClipped(self: *Drawing, node: *NodeBase, kind: Kind) Error!bool {
        const held = (try self.styleOf(node)) orelse return false;
        defer held.release();
        return held.style.get(.clip_path) != .keyword or kind.hasViewport() and held.style.keyword(.overflow_x) != .visible;
    }

    /// A box that every point at which `node` is hit is in, where `matrix` puts it; null for what is never hit. A container is by its box
    /// alone (`boxTakes`).
    fn reachOf(self: *Drawing, node: *NodeBase, kind: Kind, matrix: Matrix) Error!?Box {
        const held = (try self.styleOf(node)) orelse return null;
        defer held.release();
        const style = held.style;
        var all: Bounds = .{};
        if (style.keyword(.pointer_events) == .bounding_box) {
            all.mapped((try self.bounds(node, .identity, .{})) orelse return null, matrix);
        } else {
            if (kind.hasChildren()) return null;
            if (kind == .text) {
                var out = (try self.textBounds(node, matrix, .{})) orelse return null;
                // A pixel for what counts as on an edge.
                out = .{ .left = out.left - 1, .top = out.top - 1, .right = out.right + 1, .bottom = out.bottom + 1 };
                return out;
            }
            var room: Path = .{};
            defer room.deinit(self.allocator);
            var box: Bounds = .{};
            box.path((try self.commandsOf(node, kind, style, &room)) orelse return null);
            all.mapped(box.box orelse return null, matrix);
        }
        var out = all.box orelse return null;
        // What a stroke has beyond the line that it is along, at its corners, and a pixel for what counts as on an edge.
        var beyond: f64 = 1;
        if (try self.lineOf(node, style)) |stroke| {
            const longest = @max(if (stroke.join == .miter) stroke.miter_limit else 1, std.math.sqrt2);
            const scale = if (style.keyword(.vector_effect) == .non_scaling_stroke) 1 else std.math.hypot(std.math.hypot(matrix.a, matrix.b), std.math.hypot(matrix.c, matrix.d));
            beyond += stroke.width / 2 * longest * scale;
        }
        out.left -= beyond;
        out.top -= beyond;
        out.right += beyond;
        out.bottom += beyond;
        return out;
    }

    /// The elements of `svg`, the drawing's outermost one or one in it, of which some or all is within `rect`: the shapes, pictures and texts, in
    /// the order of the tree, and for what a `use` element shows that element (SVG 2 5.13.2, "find the intersecting or enclosed descendants").
    /// Appended to `out`, a list of `allocator`'s.
    ///
    /// The rectangle is one of the coordinates that `svg` itself is in, before its viewBox: pixels of the outermost one's content box. SVG 1.1 says so
    /// ("the values are in the initial coordinate system for the current svg element", 5.11.2), and Chrome and Safari have it so; SVG 2 says
    /// "the current svg element's coordinate system". Firefox has none of the four methods.
    ///
    /// "Let region be the shape in child's coordinate system that is sensitive to hit detection, taking into account the rules for
    /// interpreting child's pointer-events value." It is the shape itself, not the box around it: an outline that has no fill has nothing within a
    /// rectangle inside of it (as in Chrome 159; Safari takes the boxes). A side that both have is nothing that both have (Chrome counts it). Of
    /// what a clip path leaves it is the box, and a dashed line has no gaps here.
    pub fn elementsIn(self: *Drawing, allocator: Allocator, svg: *NodeBase, rect: Rect, part: Part, out: *std.ArrayList(*NodeBase)) Error!void {
        if (svg != self.svg and try self.placedOf(svg) == null) return;
        const first = out.items.len;
        const within = Box.between(rect);
        const from = try self.own(svg, .svg);
        var levels: std.ArrayList(Level) = .empty;
        defer levels.deinit(self.allocator);
        try levels.append(self.allocator, .{ .node = svg, .kind = .svg, .matrix = from, .seen = (try self.clippedBox(svg, .svg, from, .everywhere)) orelse return });
        while (levels.items.len > 0) {
            const top = &levels.items[levels.items.len - 1];
            const child = (try self.nextDrawn(top, .first_last)) orelse {
                _ = levels.pop();
                continue;
            };
            const kind = self.kindOf(child);
            const matrix = top.matrix.multiply(try self.own(child, kind));
            const seen = (try self.clippedBox(child, kind, matrix, top.seen)) orelse continue;
            if (kind.hasChildren()) {
                try levels.append(self.allocator, .{ .node = child, .kind = kind, .matrix = matrix, .seen = seen });
                continue;
            }
            if (!try self.isWithin(child, kind, matrix, within, seen, part)) continue;
            const element = shownAs(child) orelse continue;
            // (What a use element shows comes in one go.)
            if (out.items.len == first or out.items[out.items.len - 1] != element) try out.append(allocator, element);
        }
    }

    pub const Part = enum { some, all };

    /// Whether some or all of where `node` takes a pointer is in `rect`; both are in the coordinates that `matrix` takes its own to, and `seen` is the
    /// box of what is to be seen of it.
    fn isWithin(self: *Drawing, node: *NodeBase, kind: Kind, matrix: Matrix, rect: Box, seen: Box, part: Part) Error!bool {
        // What is left of the rectangle for it to be in. (Of what is left out nothing is outside of the rectangle either.)
        const left = rect.within(seen) orelse return false;
        const back = matrix.invert() orelse return false;
        var corners: path_overlap.Quad = .{ .{ .x = left.left, .y = left.top }, .{ .x = left.right, .y = left.top }, .{ .x = left.right, .y = left.bottom }, .{ .x = left.left, .y = left.bottom } };
        for (&corners) |*corner| corner.* = back.apply(corner.*);
        if (kind == .text) return self.isTextWithin(node, matrix, rect, seen, corners, part);

        const held = (try self.styleOf(node)) orelse return false;
        defer held.release();
        const style = held.style;
        var asked: Asked = .{ .fill = .any, .stroke = .no };
        const is_box = style.keyword(.pointer_events) == .bounding_box;
        if (!is_box) asked = Asked.of(style, .pointer) orelse return false;
        const is_filled = is_box or kind == .image or kind == .foreign_object or
            kind != .line and (asked.fill == .any or asked.fill == .painted and paints(node, style.get(.fill)));
        const stroke = if (is_box or kind == .image or kind == .foreign_object or asked.stroke == .no or asked.stroke == .painted and !paints(node, style.get(.stroke)))
            null
        else
            try self.lineOf(node, style);

        var room: Path = .{};
        defer room.deinit(self.allocator);
        const commands = (try self.commandsOf(node, kind, style, &room)) orelse return false;
        switch (part) {
            .all => {
                var box: Bounds = .{};
                if (stroke) |line| try self.strokeBounds(&box, node, style, commands, line, matrix);
                if (is_filled) {
                    var drawn: Path = .{};
                    defer drawn.deinit(self.allocator);
                    try drawn.appendTransformed(self.allocator, commands, matrix);
                    box.path(drawn.commands.items);
                }
                return isBoxWithin((box.box orelse return false).within(seen) orelse return false, rect);
            },
            .some => {
                const flattening = canvas_path.flatteningUnder(matrix);
                const rule: canvas_path.FillRule = if (style.keyword(.fill_rule) == .evenodd) .evenodd else .nonzero;
                if (is_filled and try path_overlap.fillIsIn(self.allocator, commands, rule, corners, flattening)) return true;
                const line = stroke orelse return false;
                if (style.keyword(.vector_effect) != .non_scaling_stroke) return path_overlap.strokeIsIn(self.allocator, commands, line.width, corners, flattening);
                // As wide on the page as it says: it is looked at there.
                const on_page = try self.matrixOf(node, .page);
                for (&corners) |*corner| corner.* = on_page.apply(corner.*);
                var drawn: Path = .{};
                defer drawn.deinit(self.allocator);
                try drawn.appendTransformed(self.allocator, commands, on_page);
                return path_overlap.strokeIsIn(self.allocator, drawn.commands.items, line.width, corners, .{});
            },
        }
    }

    /// `isWithin` of a text: of its letters' cells, those that take a pointer.
    fn isTextWithin(self: *Drawing, node: *NodeBase, matrix: Matrix, rect: Box, seen: Box, corners: path_overlap.Quad, part: Part) Error!bool {
        const text = try self.textOf(node);
        var run: ?*const svg_text.Text.Run = null;
        var takes_it = false;
        var box: Bounds = .{};
        for (text.letters, 0..) |letter, i| {
            if (letter.hidden) continue;
            if (run != text.runOf(i)) {
                run = text.runOf(i);
                takes_it = try self.letterTakes(run.?.element, .pointer);
            }
            if (!takes_it) continue;
            const its = text.cornersOf(i, 0);
            var cell: [4]canvas_path.Command = undefined;
            // (Its corners are the upper two and the lower two, each from the left.)
            for ([_]usize{ 0, 1, 3, 2 }, &cell, 0..) |corner, *command, at| {
                const point: Point = .{ .x = its[corner][0], .y = its[corner][1] };
                command.* = if (at == 0) .{ .move = point } else .{ .line = point };
                box.point(matrix.apply(point));
            }
            if (part == .some and try path_overlap.fillIsIn(self.allocator, &cell, .nonzero, corners, .{})) return true;
        }
        return part == .all and isBoxWithin((box.box orelse return false).within(seen) orelse return false, rect);
    }

    fn isBoxWithin(box: Box, around: Box) bool {
        return box.left >= around.left and box.top >= around.top and box.right <= around.right and box.bottom <= around.bottom;
    }

    /// The element of the document that shows `element`: itself, or for one that a `use` element shows that element.
    fn shownAs(element: *NodeBase) ?*NodeBase {
        var node = element;
        while (svg_use_shadow.useHostOfRoot(node.getRoot())) |use| node = instance_bridge.getNodeBase(use) orelse return null;
        return node;
    }

    fn found(allocator: Allocator, element: *NodeBase, first: usize, out: *std.ArrayList(*NodeBase)) Error!void {
        const node = shownAs(element) orelse return;
        if (std.mem.indexOfScalar(*NodeBase, out.items[first..], node) == null) try out.append(allocator, node);
    }

    // ------------------------------------------------------------------------------------------------------------------------------------
    // The tree of what is drawn
    // ------------------------------------------------------------------------------------------------------------------------------------

    /// One container that a walk is in. A walk has a list of these and no frame a level: a drawing is as deep as a page's script makes it.
    pub const Level = struct {
        node: *NodeBase,
        kind: Kind,
        /// From its coordinates to those that the walk is of.
        matrix: Matrix,
        /// The child that the walk came to last.
        child: ?*NodeBase = null,
        /// It, or an element around it, does not show all of itself (`itemsOf`).
        clipped: bool = false,
        box: Bounds = .{},
        /// What it and the elements around it leave to be seen, by its box (`elementsIn`).
        seen: Box = .everywhere,
    };

    pub fn kindOf(self: *const Drawing, node: *const NodeBase) Kind {
        return kindIn(self.reader, node);
    }

    /// The next child of `level` that is drawn, in the order that it is drawn or from the last one back.
    pub fn nextDrawn(self: *Drawing, level: *Level, comptime order: enum { first_last, last_first }) Error!?*NodeBase {
        while (true) {
            const child = switch (level.kind) {
                .use => if (level.child == null) try self.shownBy(level.node) else null,
                .@"switch" => if (level.child == null) svg_conditions.chosenOf(level.node, &self.unsettled) else null,
                else => switch (order) {
                    .first_last => if (level.child) |seen| seen.next_sibling else level.node.firstChild(),
                    .last_first => if (level.child) |seen| seen.previousSibling() else level.node.lastChild(),
                },
            } orelse return null;
            level.child = child;
            const kind = self.kindOf(child);
            // (A part of a text is drawn by its text alone.)
            if (kind != .span and try self.isDrawn(child, kind)) return child;
        }
    }

    /// What `display` makes of an element of a drawing (CSS Display 4 B, "Effects of display: contents on Unusual Elements").
    const Standing = enum {
        drawn,
        /// `contents`: the element does nothing to what is in it, which is drawn as if it stood in its place.
        stripped,
        /// Neither the element nor what is in it: `none`, and `contents` for one that is no container.
        away,
    };

    fn displayed(style: *const ComputedStyle, kind: Kind) Standing {
        return switch (style.display().box) {
            .none => .away,
            .contents => if (kind.hasChildren() or kind == .span) .stripped else .away,
            else => .drawn,
        };
    }

    /// What `node` is where what is around it is drawn: SVG draws it, it is displayed, and its conditions hold (5.6).
    fn standing(self: *Drawing, node: *NodeBase, kind: Kind) Error!Standing {
        if (!mayBeDrawn(node, kind)) return .away;
        const held = (try self.styleOf(node)) orelse return .away;
        defer held.release();
        return if (self.conditionsHold(node)) displayed(held.style, kind) else .away;
    }

    /// Whether `node`, or what is in it, is drawn there.
    fn isDrawn(self: *Drawing, node: *NodeBase, kind: Kind) Error!bool {
        return try self.standing(node, kind) != .away;
    }

    /// Whether what the conditional processing attributes of `node` ask holds.
    fn conditionsHold(self: *Drawing, node: *const NodeBase) bool {
        return svg_conditions.hold(self.reader.viewOf(node), node.instance(), &self.unsettled);
    }

    /// The computed style of `node`, HELD.
    pub fn styleOf(self: *Drawing, node: *NodeBase) Error!?style_engine.HeldStyle {
        if (self.memo) |memo| if (memo.styled.contains(node)) return style_engine.standingStyle(node);
        const styles = self.styles orelse try self.openStyles();
        const reader = if (styles.scope) |scope| scope.reader() else null;
        // held-style: it is what the caller asks for, and releases
        const held = (try if (reader) |its| its.computedStyle(node.instance()) else style_engine.computedStyle(node.instance(), null)) orelse return null;
        if (self.keeping()) |memo| {
            errdefer held.release();
            // One that is another at each read stands for nothing.
            if (try style_engine.standingStyle(node)) |standing_style| {
                standing_style.release();
                try memo.styled.put(memo.allocator, node, {});
            } else self.unsettled = true;
        }
        return held;
    }

    /// The root of what the `use` element `use` shows. A tree that is made only now changes the document, which no reader of styles outlives:
    /// a walk of somebody else's that asks from inside sees what is there now, as it does everywhere.
    fn shownBy(self: *Drawing, use: *NodeBase) Error!?*NodeBase {
        if (svg_use_shadow.waits(use)) {
            const styles = self.styles orelse try self.openStyles();
            if (styles.scope) |scope| if (scope.reader()) |reader| if (reader != &styles.reader) return svg_use_shadow.presentRootOf(use);
            self.closeStyles();
            if (self.memo) |memo| {
                memo.forget();
                self.unsettled = true;
            }
        }
        return svg_use_shadow.instanceRootOf(use);
    }

    // ------------------------------------------------------------------------------------------------------------------------------------
    // Coordinates
    // ------------------------------------------------------------------------------------------------------------------------------------

    /// From the coordinates of what is in `node` to those of what is around it: `transform` and its kin, and for an element with a viewport
    /// its place and its `viewBox` (8.2). The outermost svg element's is from its `viewBox` to its content box.
    pub fn own(self: *Drawing, node: *NodeBase, kind: Kind) Error!Matrix {
        const held = if (node == self.svg or kind == .none or kind == .span) null else try self.styleOf(node);
        defer if (held) |style| style.release();
        return self.ownWith(node, kind, if (held) |style| style.style else null);
    }

    /// `own` of an element whose computed style is `style`; null for one that has none.
    pub fn ownWith(self: *Drawing, node: *NodeBase, kind: Kind, style: ?*const ComputedStyle) Error!Matrix {
        if (node == self.svg) return self.viewBoxOf(node, self.place.width, self.place.height);
        var matrix: Matrix = .identity;
        // "The use element's x and y are a translation of its instance" (5.5).
        if (useOf(node)) |use| {
            const at = try self.placeIn(use);
            matrix = matrix.translate(at.x, at.y);
        } else if (kind == .symbol) return matrix;
        // What is in a text is where the text has it: no `transform` is for it.
        if (kind == .none or kind == .span) return matrix;
        if (self.moves) if (try self.motionOf(node)) |moved| {
            matrix = matrix.multiply(moved);
        };
        if (style) |computed| {
            if (displayed(computed, kind) == .stripped) return matrix;
            if (css.used_transform.transforms(computed)) {
                const box = try self.referenceBox(node, computed);
                if (try css.used_transform.matrixOf(self.allocator, computed, box, try self.offsetOf(node, computed, box))) |m| {
                    matrix = matrix.multiply(.{ .a = m[0], .b = m[1], .c = m[4], .d = m[5], .e = m[12], .f = m[13] });
                }
            }
        }
        if (!kind.hasViewport()) return matrix;
        const at = try self.placeIn(node);
        const size = try self.sizeOf(node);
        return matrix.translate(at.x, at.y).multiply(self.viewBoxOf(node, size[0], size[1]));
    }

    /// Where the `offset-path` of `node` has it (Motion Path 1): in the view box of the drawing, whichever box it names.
    fn offsetOf(self: *Drawing, node: *NodeBase, style: *const ComputedStyle, box: css.used_transform.Reference) Error!?css.used_transform.Offset {
        if (style.get(.offset_path) != .motion_path) return null;
        const size = try self.viewportAround(node);
        return @import("motion_path.zig").offsetOf(self.allocator, node, style, box, &.of(.{ .width = size[0], .height = size[1] }));
    }

    /// What the `animateMotion` elements that move `node` make of its place now: "a supplemental transformation matrix [...] applied on top of
    /// any transformations due to the target element's transform property" (SVG Animations 2 2.15). Null where none does.
    fn motionOf(self: *Drawing, node: *NodeBase) Error!?Matrix {
        const element = node.registeredInstance() orelse return null;
        const document = if (node.documentIsLive()) node.documentInstance() else null;
        const borrowed = document_animations.motionsOf(document orelse return null, element);
        if (borrowed.len == 0) return null;
        // A path may be found by a read of a style, which may look at the animations again.
        const layers = try self.allocator.dupe(document_animations.MotionLayer, borrowed);
        defer self.allocator.free(layers);
        const lengths: Lengths = .{ .element = element };
        var moved: ?Matrix = null;
        for (layers) |layer| {
            var attributes = document_animations.motionAttributes(layer) orelse continue;
            var room: Path = .{};
            defer room.deinit(self.allocator);
            attributes.path = try self.motionPath(layer.animation.instance, &room);
            if (try motion.matrixAt(self.allocator, attributes, lengths, layer.moment, moved orelse .identity)) |m| moved = m;
        }
        return moved;
    }

    /// A length of a motion's `values`, `from`, `to` or `by`, in the coordinates of the element that it moves.
    const Lengths = struct {
        element: *runtime.Instance,

        pub fn x(self: Lengths, length: svg_values.Length) f64 {
            return svg_lengths.toUserUnits64(length, .{ .element = self.element, .direction = .horizontal });
        }
        pub fn y(self: Lengths, length: svg_values.Length) f64 {
            return svg_lengths.toUserUnits64(length, .{ .element = self.element, .direction = .vertical });
        }
    };

    /// The path that `animation`, an `animateMotion`, goes along, if it is not one of points: the outline of the shape that an `mpath` in it
    /// names, displayed or not, or that of its `path`. BORROWED: the memo's, or what is in `room` now. An `mpath` that names no shape says
    /// nothing, as in Chrome.
    fn motionPath(self: *Drawing, animation: *runtime.Instance, room: *Path) Error!?[]const canvas_path.Command {
        const base = instance_bridge.getNodeBase(animation) orelse return null;
        var at = base.firstChild();
        while (at) |child| : (at = child.next_sibling) {
            if (child.node_type != NodeBase.ELEMENT_NODE) continue;
            const name = element_data.ofElement(child).name;
            if (name.namespace != .svg or !std.mem.eql(u8, name.local_name, "mpath")) continue;
            const target = (try svg_use_shadow.targetInDocument(self.allocator, child.instance())) orelse continue;
            if (!self.kindOf(target).isShape()) continue;
            return try self.outlineFor(target, room) orelse &.{};
        }
        const data = svg_reflection.baseText(animation, "path") orelse return null;
        try canvas_path.buildFromPathData(self.allocator, room, data);
        return room.commands.items;
    }

    /// The box that `transform-box` names (CSS Transforms 1 7), the nearest viewport's where nothing is written.
    ///
    /// A box of the element's own is around all that is in it, and what is in it may turn around boxes of its own. The innermost are found
    /// first, from a list, and each is kept: a page's script can make a drawing as deep as it likes, and two such boxes one in the other
    /// would have the inner one found twice, three of them four times.
    fn referenceBox(self: *Drawing, node: *NodeBase, style: *const ComputedStyle) Error!css.used_transform.Reference {
        if (ownBox(style) == null) {
            const size = try self.viewportAround(node);
            return .{ .width = size[0], .height = size[1] };
        }
        if (self.boxes.get(node)) |box| return box;
        const outer = self.finding;
        self.finding = true;
        defer self.finding = outer;
        var waiting: std.ArrayList(*NodeBase) = .empty;
        defer waiting.deinit(self.allocator);
        try self.turnedIn(node, &waiting);
        while (waiting.pop()) |one| {
            const held = (try self.styleOf(one)) orelse continue;
            defer held.release();
            const box = if (try self.bounds(one, .identity, ownBox(held.style) orelse continue)) |around| around.rect() else Rect{};
            try self.boxes.put(self.allocator, one, .{ .x = box.x, .y = box.y, .width = box.width, .height = box.height });
        }
        return self.boxes.get(node) orelse .{};
    }

    /// How wide and how high `referenceBox` is; null for an element that has no style.
    pub fn referenceSize(self: *Drawing, node: *NodeBase) Error!?[2]f64 {
        const held = (try self.styleOf(node)) orelse return null;
        defer held.release();
        const box = try self.referenceBox(node, held.style);
        return .{ box.width, box.height };
    }

    /// The parts of an element that `transform-box` has the box of, or null where it names the viewport's.
    fn ownBox(style: *const ComputedStyle) ?Parts {
        return switch (style.keyword(.transform_box)) {
            .fill_box, .content_box => .{},
            // (A stroke that does not scale is as wide as the transform makes it, which turns around the box: it counts for none. https://github.com/w3c/csswg-drafts/issues/9640)
            .stroke_box, .border_box => .{ .stroke = style.keyword(.vector_effect) != .non_scaling_stroke },
            else => null,
        };
    }

    /// `node`, and what is drawn in it and turns around a box of its own that is not found yet, each before what is in it.
    fn turnedIn(self: *Drawing, node: *NodeBase, out: *std.ArrayList(*NodeBase)) Error!void {
        try out.append(self.allocator, node);
        var levels: std.ArrayList(Level) = .empty;
        defer levels.deinit(self.allocator);
        const outermost = self.kindOf(node);
        if (outermost.hasChildren()) try levels.append(self.allocator, .{ .node = node, .kind = outermost, .matrix = .identity });
        while (levels.items.len > 0) {
            const child = (try self.nextDrawn(&levels.items[levels.items.len - 1], .first_last)) orelse {
                _ = levels.pop();
                continue;
            };
            // All that is in one that is found was found before it.
            if (self.boxes.contains(child)) continue;
            if (try self.styleOf(child)) |held| {
                defer held.release();
                if (css.used_transform.transforms(held.style) and ownBox(held.style) != null) try out.append(self.allocator, child);
            }
            const kind = self.kindOf(child);
            if (kind.hasChildren()) try levels.append(self.allocator, .{ .node = child, .kind = kind, .matrix = .identity });
        }
    }

    /// 8.2, "computing the equivalent transform of an SVG viewport", for a viewport of `width` and `height` that begins at 0, 0. The
    /// identity with no `viewBox`, or where one of the two has no size.
    pub fn viewBoxOf(self: *const Drawing, node: *NodeBase, width: f64, height: f64) Matrix {
        const view: svg_view.View = (if (node == self.svg) self.view else null) orelse .{};
        const box = self.boxOfView(node);
        // (`none` for the `viewBox` of a picture that has none of its own.)
        const is_own = node == self.svg and view.box == null and self.own_box.width > 0 and self.own_box.height > 0 and !hasViewBox(node);
        const matrix: Matrix = if (box.width > 0 and box.height > 0 and width > 0 and height > 0)
            fitted(view.ratio orelse if (is_own) .{ .@"align" = .none, .meet_or_slice = .meet } else svg_reflection.preserveAspectRatio(node.instance(), .animated), box, width, height)
        else
            .identity;
        return if (view.transform) |more| matrix.multiply(more) else matrix;
    }

    /// What puts `box` into a viewport of `width` and `height` as `ratio` says (8.6): none of the four sizes is 0.
    pub fn fitted(ratio: svg_values.PreserveAspectRatio, box: Rect, width: f64, height: f64) Matrix {
        var across = width / box.width;
        var down = height / box.height;
        const alignment = @tagName(ratio.@"align");
        if (ratio.@"align" != .none) {
            across = if (ratio.meet_or_slice == .slice) @max(across, down) else @min(across, down);
            down = across;
        }
        // xMidYMin: what the box leaves of the viewport goes to both sides, or to the far one with Max.
        const share: [2]f64 = if (ratio.@"align" == .none or ratio.@"align" == .unknown) .{ 0, 0 } else .{ shareOf(alignment[1..4]), shareOf(alignment[5..8]) };
        return Matrix.identity
            .translate((width - box.width * across) * share[0], (height - box.height * down) * share[1])
            .scale(across, down)
            .translate(-box.x, -box.y);
    }

    fn shareOf(part: []const u8) f64 {
        return switch (part[1]) {
            'i' => if (part[2] == 'd') 0.5 else 0,
            else => 1,
        };
    }

    /// The width and the height that a percentage in `node` is of: its viewport's, in the units of its `viewBox` where that has one (8.9).
    pub fn viewportAround(self: *Drawing, node: *NodeBase) Error![2]f64 {
        var holder = node;
        while (true) {
            holder = svg_fragments.elementAbove(holder) orelse return .{ self.place.width, self.place.height };
            const kind = self.kindOf(holder);
            if (kind == .svg or kind == .symbol and useOf(holder) != null) break;
        }
        const box = self.boxOfView(holder);
        if (box.width > 0 and box.height > 0) return .{ box.width, box.height };
        return self.sizeOf(holder);
    }

    /// The width and the height of the viewport that the svg element or the instanced symbol `node` makes, in the units around it. By its
    /// attributes: `svg { width: 24px }` in a sheet is for the outermost ones, and no browser takes it for one inside (SVG 2 7.2 has them
    /// be CSS properties of every svg element). What a `use` element says of its size goes before what its instance says (5.5.2).
    pub fn sizeOf(self: *Drawing, node: *NodeBase) Error![2]f64 {
        // Percentages of percentages: each is of the svg element around it, and all of them at the end of the content box.
        var size: [2]f64 = undefined;
        var share: [2]f64 = .{ 1, 1 };
        var known: [2]bool = .{ false, false };
        var at = node;
        while (true) {
            if (at == self.svg) {
                for (&size, [2]f64{ self.place.width, self.place.height }, known) |*side, whole, is_known| {
                    if (!is_known) side.* = whole;
                }
                break;
            }
            const use = useOf(at);
            for ([_][]const u8{ "width", "height" }, &size, &share, &known) |name, *side, *of_it, *is_known| {
                if (is_known.*) continue;
                const written = if (use) |u| self.lengthOf(u, name) orelse self.lengthOf(at, name) else self.lengthOf(at, name);
                const length: svg_values.Length = written orelse .{ .value = 100, .unit = .percentage };
                if (length.unit == .percentage) {
                    of_it.* *= length.value / 100;
                } else {
                    side.* = svg_lengths.toUserUnits64(length, .{ .element = at.instance() });
                    is_known.* = true;
                }
            }
            if (known[0] and known[1]) break;
            // The viewport around it, whose `viewBox` has the units.
            const holder = svg_fragments.ownerSvg(at) orelse {
                at = self.svg;
                continue;
            };
            const box = self.boxOfView(holder);
            if (box.width > 0 and box.height > 0) {
                for (&size, [2]f64{ box.width, box.height }, known) |*side, whole, is_known| {
                    if (!is_known) side.* = whole;
                }
                break;
            }
            at = holder;
        }
        return .{ @max(size[0] * share[0], 0), @max(size[1] * share[1], 0) };
    }

    // ------------------------------------------------------------------------------------------------------------------------------------
    // Lengths
    // ------------------------------------------------------------------------------------------------------------------------------------

    /// The attribute `name`, a length that is no CSS property where it is asked for, or null for none.
    fn lengthOf(self: *const Drawing, node: *NodeBase, name: []const u8) ?svg_values.Length {
        _ = self;
        return svg_values.parseLength(svg_reflection.text(node.instance(), name, .animated) orelse return null);
    }

    /// What a percentage is of: a length, or a side of the viewport around an element or its diagonal, which are looked for when a
    /// percentage asks. Most lengths of a drawing are none.
    pub const Whole = union(enum) {
        length: f64,
        across: *Around,
        down: *Around,
        diagonal: *Around,

        fn get(self: Whole) Error!f64 {
            return switch (self) {
                .length => |length| length,
                .across => |around| (try around.sides())[0],
                .down => |around| (try around.sides())[1],
                .diagonal => |around| diagonalOf(try around.sides()),
            };
        }
    };

    /// The viewport around `node` (`viewportAround`), found once.
    pub const Around = struct {
        drawing: *Drawing,
        node: *NodeBase,
        found: ?[2]f64 = null,

        fn sides(self: *Around) Error![2]f64 {
            if (self.found == null) self.found = try self.drawing.viewportAround(self.node);
            return self.found.?;
        }
    };

    /// `lengthOf` in the units of `node`, a percentage of `whole`.
    fn attribute(self: *const Drawing, node: *NodeBase, name: []const u8, whole: Whole) Error!?f64 {
        const length = self.lengthOf(node, name) orelse return null;
        if (length.unit == .percentage) return try whole.get() * length.value / 100;
        return svg_lengths.toUserUnits64(length, .{ .element = node.instance() });
    }

    /// `x` and `y` of `node`, 0 where they are not given.
    fn placeIn(self: *Drawing, node: *NodeBase) Error!Point {
        var around: Around = .{ .drawing = self, .node = node };
        return .{ .x = try self.attribute(node, "x", .{ .across = &around }) orelse 0, .y = try self.attribute(node, "y", .{ .down = &around }) orelse 0 };
    }

    /// A computed length in px, a percentage of `whole`; null for `auto`.
    fn used(self: *const Drawing, value: Value, whole: Whole) Error!?f64 {
        return switch (value) {
            .keyword => null,
            .number => |n| n,
            .length => |length| if (length.unit == .percent) length.value / 100 * try whole.get() else length.value,
            else => layout_source.usedLength(self.allocator, value, try whole.get()),
        };
    }

    /// What a percentage of a length that is neither across nor down is of: "the normalized diagonal" (8.9).
    fn diagonalOf(size: [2]f64) f64 {
        return @sqrt((size[0] * size[0] + size[1] * size[1]) / 2);
    }

    // ------------------------------------------------------------------------------------------------------------------------------------
    // Shapes
    // ------------------------------------------------------------------------------------------------------------------------------------

    /// The property `name` of a shape in px, a percentage of `whole`: as computed, or as the attribute has it for an element that has no
    /// style, in no document. Null for `auto`.
    fn propertyOf(self: *const Drawing, node: *NodeBase, style: ?*const ComputedStyle, comptime name: css.properties.Longhand, whole: Whole) Error!?f64 {
        return if (style) |computed| self.used(computed.get(name), whole) else self.attribute(node, @tagName(name), whole);
    }

    /// The outline of `node` in its own coordinates ("equivalent path", 9.4 and 10), into `path`; false where it is not rendered, such as a
    /// rectangle with no width.
    pub fn outline(self: *Drawing, node: *NodeBase, kind: Kind, style: ?*const ComputedStyle, path: *Path) Error!bool {
        var around: Around = .{ .drawing = self, .node = node };
        const build: canvas_path.Builder = .{ .allocator = self.allocator, .path = path };
        switch (kind) {
            .rect, .image, .foreign_object => {
                const width, const height = try self.usedSizeOf(node, kind, style, &around);
                if (!(width > 0 and height > 0)) return false;
                const x = try self.propertyOf(node, style, .x, .{ .across = &around }) orelse 0;
                const y = try self.propertyOf(node, style, .y, .{ .down = &around }) orelse 0;
                // 10.2: one radius that is not given is the other one, and neither is more than half of its side.
                const given: [2]?f64 = if (kind == .rect) .{ try self.propertyOf(node, style, .rx, .{ .across = &around }), try self.propertyOf(node, style, .ry, .{ .down = &around }) } else .{ null, null };
                const rx = @min(given[0] orelse given[1] orelse 0, width / 2);
                const ry = @min(given[1] orelse given[0] orelse 0, height / 2);
                if (rx > 0 and ry > 0) try build.roundRect(x, y, width, height, &.{.{ .x = rx, .y = ry }}) else try build.rect(x, y, width, height);
            },
            .circle, .ellipse => {
                const radii: [2]f64 = if (kind == .circle) of: {
                    const r = try self.propertyOf(node, style, .r, .{ .diagonal = &around }) orelse 0;
                    break :of .{ r, r };
                } else of: {
                    const rx = try self.propertyOf(node, style, .rx, .{ .across = &around });
                    const ry = try self.propertyOf(node, style, .ry, .{ .down = &around });
                    break :of .{ rx orelse ry orelse 0, ry orelse rx orelse 0 };
                };
                if (!(radii[0] > 0 and radii[1] > 0)) return false;
                build.ellipse(try self.propertyOf(node, style, .cx, .{ .across = &around }) orelse 0, try self.propertyOf(node, style, .cy, .{ .down = &around }) orelse 0, radii[0], radii[1], 0, 0, 2 * std.math.pi, false) catch |err| switch (err) {
                    error.OutOfMemory => return error.OutOfMemory,
                    // A radius below 0, which these are not.
                    error.IndexSizeError => return false,
                };
                try build.closePath();
            },
            .line => {
                try build.moveTo(try self.attribute(node, "x1", .{ .across = &around }) orelse 0, try self.attribute(node, "y1", .{ .down = &around }) orelse 0);
                try build.lineTo(try self.attribute(node, "x2", .{ .across = &around }) orelse 0, try self.attribute(node, "y2", .{ .down = &around }) orelse 0);
            },
            .polyline, .polygon => {
                const text = svg_reflection.text(node.instance(), "points", .animated) orelse return false;
                const points = (try svg_values.parsePoints(self.allocator, text)) orelse return false;
                defer self.allocator.free(points);
                if (points.len == 0) return false;
                for (points, 0..) |p, i| if (i == 0) try build.moveTo(p.x, p.y) else try build.lineTo(p.x, p.y);
                if (kind == .polygon) try build.closePath();
            },
            .path => {
                const data = if (style) |computed| of: {
                    const value = computed.get(.d);
                    if (value != .shape or value.shape.data != .path) return false;
                    break :of value.shape.data.path.text.bytes;
                } else svg_reflection.text(node.instance(), "d", .animated) orelse return false;
                try canvas_path.buildFromPathData(self.allocator, path, data);
            },
            else => return false,
        }
        return path.hasSubpaths();
    }

    /// The used width and height of `node`, a `rect`, an `image` or a `foreignObject` (7.8).
    fn usedSizeOf(self: *Drawing, node: *NodeBase, kind: Kind, style: ?*const ComputedStyle, around: *Around) Error![2]f64 {
        var size: [2]?f64 = .{ try self.propertyOf(node, style, .width, .{ .across = around }), try self.propertyOf(node, style, .height, .{ .down = around }) };
        if (kind == .image and (size[0] == null or size[1] == null)) {
            // The picture may come with nothing changed.
            self.unsettled = true;
            fitPicture(node, &size);
        }
        return .{ size[0] orelse 0, size[1] orelse 0 };
    }

    /// What getComputedStyle() has for the `width` and the `height` of `node`, whose style is `style`: the used ones of an element that these properties are for ("geometry properties", 7.1), a
    /// percentage as so many units and `auto` as what it comes to. Null for any other. (Chrome 160 and Safari 27.3; Firefox 162 has a percentage and `auto` as they are computed. An `svg` in the
    /// drawing has them so in all three, w3c/svgwg#1057.)
    pub fn resolvedSizeOf(self: *Drawing, node: *NodeBase, style: *const ComputedStyle) Error!?[2]f64 {
        const kind = self.kindOf(node);
        switch (kind) {
            .rect, .image, .foreign_object => {},
            else => return null,
        }
        var around: Around = .{ .drawing = self, .node = node };
        return try self.usedSizeOf(node, kind, style, &around);
    }

    /// `auto` for the width or the height of the image element `node` (7.8): as large as its picture, or as that says for the side that is
    /// given (12.2: "Computation of automatically-sized values follows the Default Sizing Algorithm"). It stays null while there is no picture.
    fn fitPicture(node: *NodeBase, size: *[2]?f64) void {
        const picture = image_sources.svgPictureSize(node.instance()) orelse broughtSize(node.instance()) orelse return;
        const width: f64 = @floatFromInt(picture.size[0]);
        const height: f64 = @floatFromInt(picture.size[1]);
        if (!(width > 0 and height > 0)) return;
        // (A drawing that has neither a size nor a ratio is 300 by 150 on each side that nobody says: CSS Images 3 5.3.)
        if (size[0]) |given| {
            size[1] = if (picture.has_ratio) given * height / width else height;
        } else if (size[1]) |given| {
            size[0] = if (picture.has_ratio) given * width / height else width;
        } else size.* = .{ width, height };
    }

    /// How large the picture is that `image` of a drawing that is a file brings with it: its document loads nothing (box_paint.zig `broughtBy`).
    fn broughtSize(image: *runtime.Instance) ?image_sources.PictureSize {
        const node = instance_bridge.getNodeBase(image) orelse return null;
        const document = document_internals.getInternal(node.documentInstance() orelse return null) orelse return null;
        if (document.default_view != null) return null;
        const picture = available_images.ofData(image.ctx.allocator, svg_resources.href(image) orelse return null) orelse return null;
        defer picture.release();
        return .of(picture);
    }

    /// The outline of `node` (`outline`), BORROWED: the memo's, or what is in `room` now. Null where it is not rendered.
    pub fn commandsOf(self: *Drawing, node: *NodeBase, kind: Kind, style: ?*const ComputedStyle, room: *Path) Error!?[]const canvas_path.Command {
        if (self.memo) |memo| if (memo.outlines.get(node)) |known| return known;
        const drawn: ?[]const canvas_path.Command = if (try self.outline(node, kind, style, room)) room.commands.items else null;
        const memo = self.keeping() orelse return drawn;
        const kept = if (drawn) |commands| try memo.arena.allocator().dupe(canvas_path.Command, commands) else null;
        try memo.outlines.put(memo.allocator, node, kept);
        return kept;
    }

    /// The length of `element` for getTotalLength() (4.4.3); null for one that is not rendered. Whether it is displayed does not matter, nor
    /// whether it is in a document (Firefox 162; Chrome and Safari know the outline of a `path` alone, there).
    pub fn outlineLength(self: *Drawing, element: *NodeBase) Error!?f64 {
        if (self.memo) |memo| if (memo.measured.get(element)) |known| return known.total;
        var room: Path = .{};
        defer room.deinit(self.allocator);
        const commands = (try self.outlineFor(element, &room)) orelse return null;
        return if (try self.measuredOf(element, commands)) |measured| measured.total else path_length.total(commands);
    }

    /// Where `distance` along `element` ends, for getPointAtLength() (4.4.3); null for an element that is not rendered.
    pub fn outlinePoint(self: *Drawing, element: *NodeBase, distance: f64) Error!?Point {
        if (self.memo) |memo| if (memo.measured.get(element)) |known| return known.pointAt(distance);
        var room: Path = .{};
        defer room.deinit(self.allocator);
        const commands = (try self.outlineFor(element, &room)) orelse return null;
        return if (try self.measuredOf(element, commands)) |measured| measured.pointAt(distance) else path_length.pointAt(commands, distance);
    }

    fn outlineFor(self: *Drawing, element: *NodeBase, room: *Path) Error!?[]const canvas_path.Command {
        const held = try self.styleOf(element);
        defer if (held) |style| style.release();
        return self.commandsOf(element, self.kindOf(element), if (held) |style| style.style else null, room);
    }

    /// `commands`, the memo's outline of `element`, with its lengths; null where nothing is kept.
    fn measuredOf(self: *Drawing, element: *NodeBase, commands: []const canvas_path.Command) Error!?path_length.Measured {
        const memo = self.keeping() orelse return null;
        const measured = try path_length.Measured.of(memo.arena.allocator(), commands);
        try memo.measured.put(memo.allocator, element, measured);
        return measured;
    }

    /// isPointInFill() (4.4.3): whether `p`, in `element`'s coordinates, is inside of its outline by its `fill-rule`, or on it. What it is
    /// filled with, what clips it and whether a pointer finds it do not matter.
    pub fn isInFill(self: *Drawing, element: *NodeBase, p: Point) Error!bool {
        const held = try self.styleOf(element);
        defer if (held) |style| style.release();
        var room: Path = .{};
        defer room.deinit(self.allocator);
        const commands = (try self.commandsOf(element, self.kindOf(element), if (held) |style| style.style else null, &room)) orelse return false;
        const evenodd = if (held) |style| style.style.keyword(.fill_rule) == .evenodd else std.mem.eql(u8, svg_reflection.baseText(element.instance(), "fill-rule") orelse "", "evenodd");
        const flattening = canvas_path.flatteningUnder(if (held == null) .identity else try self.matrixOf(element, .page));
        return canvas_path.isInside(self.allocator, commands, p, if (evenodd) .evenodd else .nonzero, flattening, flattening.tolerance);
    }

    /// isPointInStroke() (4.4.3): whether `p` is in the stroke that the properties of `element` make, painted or not (Safari asks for a
    /// `stroke`). An element in no document has none of them, so nothing is in its stroke, as in all three.
    pub fn isInStroke(self: *Drawing, element: *NodeBase, p: Point) Error!bool {
        const held = (try self.styleOf(element)) orelse return false;
        defer held.release();
        var room: Path = .{};
        defer room.deinit(self.allocator);
        const commands = (try self.commandsOf(element, self.kindOf(element), held.style, &room)) orelse return false;
        const matrix = try self.matrixOf(element, .page);
        return self.strokeHas(element, held.style, commands, matrix, matrix.apply(p), p);
    }

    /// The stroke of `node` in its own coordinates, but for its dashes; null where `stroke` is none or it has no width.
    fn strokeOf(self: *Drawing, node: *NodeBase, style: *const ComputedStyle) Error!?canvas_path.LineStyle {
        return if (paints(node, style.get(.stroke))) self.lineOf(node, style) else null;
    }

    /// `strokeOf`, painted or not.
    pub fn lineOf(self: *Drawing, node: *NodeBase, style: *const ComputedStyle) Error!?canvas_path.LineStyle {
        var around: Around = .{ .drawing = self, .node = node };
        const width = try self.strokeLength(style.get(.stroke_width), .{ .diagonal = &around });
        if (!(width > 0)) return null;
        return .{
            .width = width,
            .cap = switch (style.keyword(.stroke_linecap)) {
                .round => .round,
                .square => .square,
                else => .butt,
            },
            .join = switch (style.keyword(.stroke_linejoin)) {
                .round => .round,
                .bevel => .bevel,
                else => .miter,
            },
            .miter_limit = switch (style.get(.stroke_miterlimit)) {
                .number => |n| n,
                else => 4,
            },
        };
    }

    pub fn strokeLength(self: *const Drawing, value: Value, whole: Whole) Error!f64 {
        return switch (value) {
            .number => |n| n,
            else => try self.used(value, whole) orelse 0,
        };
    }

    /// Whether `paint` paints: "none" does not, and a reference to no paint server paints with its fallback, or with nothing when there is
    /// none (13.3).
    fn paints(node: *NodeBase, paint: Value) bool {
        return switch (paint) {
            .keyword => |k| k != .none,
            .paint => |reference| {
                if (referenced(node, reference.url, .paint) != null) return true;
                const fallback = reference.fallback orelse return false;
                return !fallback.isKeyword(.none);
            },
            .text => referenced(node, paint, .paint) != null,
            else => true,
        };
    }

    /// The element that the reference `value` of `node`'s style names, one that `kind` may name; null for none.
    pub fn referenced(node: *NodeBase, value: Value, kind: svg_resources.TargetKind) ?*NodeBase {
        for (value.resourceUrls()) |*url| if (elementOf(node, url, kind)) |target| return target;
        return null;
    }

    /// The element of `root`'s tree that `fragment` names, as it stands or percent-decoded (HTML 7.4.6.3, "find a potential indicated element").
    fn namedBy(root: *NodeBase, fragment: []const u8) ?*NodeBase {
        if (tree_ordered_map.firstInTree(root, fragment)) |element| return element;
        var decoded: [256]u8 = undefined;
        if (fragment.len > decoded.len or std.mem.indexOfScalar(u8, fragment, '%') == null) return null;
        @memcpy(decoded[0..fragment.len], fragment);
        return tree_ordered_map.firstInTree(root, std.Uri.percentDecodeInPlace(decoded[0..fragment.len]));
    }

    /// The element that `url` names in a style of `node`: in its own tree, or in the file that it is in, once that is there (SVG 2 16.1.7).
    pub fn elementOf(node: *NodeBase, url: *const css.style_values.ResourceUrl, kind: svg_resources.TargetKind) ?*NodeBase {
        const mark = std.mem.indexOfScalar(u8, url.url, '#') orelse return null;
        const document = if (node.documentIsLive()) node.documentInstance() else null;
        if (!url.local_fragment) if (document) |its| if (its.ctx.documentUrl()) |address| if (!svg_resources.sameDocument(url.url, address)) {
            return instance_bridge.getNodeBase(@import("style/resource_loading.zig").elementOf(its, url, kind) orelse return null);
        };
        // An instance's references are those of the element that it is an instance of (5.5.1).
        var root = node.getRoot();
        while (svg_use_shadow.useHostOfRoot(root)) |use| root = (instance_bridge.getNodeBase(use) orelse return null).getRoot();
        const target = namedBy(root, url.url[mark + 1 ..]) orelse return null;
        const name = (element_data.ofNode(target) orelse return null).name;
        return if (svg_resources.targetAllowed(if (name.namespace == .svg) svg_namespace else null, name.local_name, kind)) target else null;
    }

    const svg_namespace = "http://www.w3.org/2000/svg";

    // ------------------------------------------------------------------------------------------------------------------------------------
    // Bounding boxes (8.10)
    // ------------------------------------------------------------------------------------------------------------------------------------

    /// The box of `parts` of `element` in the coordinates that `matrix` takes its own to; null where it draws nothing.
    pub fn bounds(self: *Drawing, element: *NodeBase, matrix: Matrix, parts: Parts) Error!?Box {
        const kind = self.kindOf(element);
        if (!kind.hasChildren()) return self.shapeBounds(element, kind, matrix, parts);
        var levels: std.ArrayList(Level) = .empty;
        defer levels.deinit(self.allocator);
        try levels.append(self.allocator, .{ .node = element, .kind = kind, .matrix = matrix });
        while (true) {
            const top = &levels.items[levels.items.len - 1];
            if (try self.nextDrawn(top, .first_last)) |child| {
                const child_kind = self.kindOf(child);
                const child_matrix = top.matrix.multiply(try self.own(child, child_kind));
                if (child_kind.hasChildren()) {
                    try levels.append(self.allocator, .{ .node = child, .kind = child_kind, .matrix = child_matrix });
                } else top.box.add(try self.shapeBounds(child, child_kind, child_matrix, parts));
                continue;
            }
            const done = levels.pop().?;
            const box = if (parts.clipped) try self.clippedBox(done.node, done.kind, done.matrix, done.box.box) else done.box.box;
            if (levels.items.len == 0) return box;
            levels.items[levels.items.len - 1].box.add(box);
        }
    }

    fn shapeBounds(self: *Drawing, node: *NodeBase, kind: Kind, matrix: Matrix, parts: Parts) Error!?Box {
        const held = (try self.styleOf(node)) orelse return null;
        defer held.release();
        if (kind.isText()) {
            const box = try self.textBounds(node, matrix, parts);
            return if (parts.clipped and kind == .text) self.clippedBox(node, kind, matrix, box) else box;
        }
        var path: Path = .{};
        defer path.deinit(self.allocator);
        if (!try self.outline(node, kind, held.style, &path)) return null;
        var box: Bounds = .{};
        if (parts.stroke and kind != .image and kind != .foreign_object) if (try self.strokeOf(node, held.style)) |stroke| {
            try self.strokeBounds(&box, node, held.style, path.commands.items, stroke, matrix);
        };
        // What `fill`, `stroke` and `markers` say is not for these two (8.10).
        if (parts.fill or kind == .image or kind == .foreign_object) {
            path.transformBy(matrix);
            box.path(path.commands.items);
        }
        if (parts.markers) try self.markerBounds(&box, node, kind, held.style, matrix, parts);
        return if (parts.clipped) self.clippedBox(node, kind, matrix, box.box) else box.box;
    }

    /// The box around the stroke, whose dashes do not count (8.10): each piece's two sides, and what its joins and ends have beyond them.
    fn strokeBounds(self: *Drawing, box: *Bounds, node: *NodeBase, style: *const ComputedStyle, commands: []const canvas_path.Command, stroke: canvas_path.LineStyle, matrix: Matrix) Error!void {
        // A stroke that does not scale is as wide as it says on the page: it is drawn there. In a box that a transform turns around it is
        // one that does: how wide it is on the page is for that transform to say.
        const on_page = if (style.keyword(.vector_effect) == .non_scaling_stroke and !self.finding) try self.matrixOf(node, .page) else Matrix.identity;
        const back = matrix.multiply(on_page.invert() orelse return);
        var drawn: Path = .{};
        defer drawn.deinit(self.allocator);
        try drawn.appendTransformed(self.allocator, commands, on_page);
        try canvas_path.strokeExtent(self.allocator, drawn.commands.items, stroke, canvas_path.flatteningUnder(back), StrokeExtent{ .box = box, .matrix = back });
    }

    const StrokeExtent = struct {
        box: *Bounds,
        matrix: Matrix,

        pub fn point(self: StrokeExtent, p: Point) void {
            self.box.point(self.matrix.apply(p));
        }

        pub fn circle(self: StrokeExtent, at: Point, radius: f64) void {
            self.box.circle(at, radius, self.matrix);
        }
    };

    // ------------------------------------------------------------------------------------------------------------------------------------
    // Text (11)
    // ------------------------------------------------------------------------------------------------------------------------------------

    fn textAbove(self: *const Drawing, node: *const NodeBase) ?*NodeBase {
        return textAround(self.reader, node);
    }

    /// The shape whose outline the `textPath` element `node` names (11.8.2 `href`: "a path or a basic shape"); null for none.
    fn shapeNamedBy(self: *const Drawing, node: *const NodeBase) Error!?*NodeBase {
        const target = (try svg_use_shadow.targetInDocument(self.allocator, node.instance())) orelse return null;
        return switch (self.kindOf(target)) {
            .circle, .ellipse, .line, .path, .polygon, .polyline, .rect => target,
            else => null,
        };
    }

    /// The text of the `text` element `node`, set (11.5): there until the read is over.
    pub fn textOf(self: *Drawing, node: *NodeBase) Error!*const svg_text.Text {
        // In a box that a transform turns around it is measured with no place on the page (`TextCollector.scaleOf`).
        const asked: Memo.TextAsked = .{ node, self.finding };
        if (self.memo) |memo| if (memo.texts.get(asked)) |known| return known;
        if (self.texts) |its| if (its.known.get(asked)) |known| return known;
        var collector: TextCollector = .init(self);
        defer collector.deinit();
        try collector.collect(node);
        if (self.keeping()) |memo| {
            const made = try collector.finish(memo.arena.allocator());
            try memo.texts.put(memo.allocator, asked, made);
            return made;
        }
        const its = self.texts orelse made: {
            const its = try self.allocator.create(OwnTexts);
            its.* = .{ .arena = .init(self.allocator) };
            self.texts = its;
            break :made its;
        };
        const made = try collector.finish(its.arena.allocator());
        try its.known.put(its.arena.allocator(), asked, made);
        return made;
    }

    /// The letters of `element`, a `text` element or a part of one, for the DOM's methods (11.13.1): there until the read is over. Null for one
    /// that is no text, and for one that is not displayed.
    pub fn lettersOf(self: *Drawing, element: *NodeBase) Error!?svg_text.Letters {
        const text = switch (self.kindOf(element)) {
            .text => element,
            .span => self.textAbove(element) orelse return null,
            else => return null,
        };
        return (try self.textOf(text)).in(element);
    }

    /// The box around the letters of `node`, a `text` element or a part of one, in the coordinates that `matrix` takes its own to: each with its
    /// glyph cell, the box "of the glyph cells" (8.10), and with the stroke as wide around it. Null for none that is shown.
    fn textBounds(self: *Drawing, node: *NodeBase, matrix: Matrix, parts: Parts) Error!?Box {
        if (!parts.fill and !parts.stroke) return null;
        const its = (try self.lettersOf(node)) orelse return null;
        var box: Bounds = .{};
        var run: ?*const svg_text.Text.Run = null;
        var beyond: f64 = 0;
        for (its.first..its.end) |i| {
            if (its.text.letters[i].hidden) continue;
            if (parts.stroke and run != its.text.runOf(i)) {
                run = its.text.runOf(i);
                const held = (try self.styleOf(run.?.element)) orelse continue;
                defer held.release();
                beyond = if (try self.strokeOf(run.?.element, held.style)) |stroke| stroke.width / 2 else 0;
            }
            if (!parts.fill and beyond == 0) continue;
            for (its.text.cornersOf(i, beyond)) |corner| box.point(matrix.apply(.{ .x = corner[0], .y = corner[1] }));
        }
        return box.box;
    }

    /// Append the elements of the text `node` that take a pointer at `p`, a point in its coordinates: each whose own letter is there, "character
    /// cells" (15.6), the last one first. With `pointer-events: bounding-box` it is the text, wherever its box is (Chrome).
    fn hitText(self: *Drawing, allocator: Allocator, node: *NodeBase, p: Point, targets: Targets, first: usize, out: *std.ArrayList(*NodeBase)) Error!void {
        const text = try self.textOf(node);
        var run: ?*const svg_text.Text.Run = null;
        var takes_it = false;
        var i = text.letters.len;
        while (i > 0) {
            i -= 1;
            if (!text.isOn(i, p.x, p.y)) continue;
            if (run != text.runOf(i)) {
                run = text.runOf(i);
                takes_it = try self.letterTakes(run.?.element, targets);
            }
            if (takes_it) try found(allocator, run.?.element, first, out);
        }
        const held = (try self.styleOf(node)) orelse return;
        defer held.release();
        if (held.style.keyword(.pointer_events) != .bounding_box) return;
        const box = (try self.textBounds(node, .identity, .{})) orelse return;
        if (box.has(p)) try found(allocator, node, first, out);
    }

    /// Whether the letters of `element` take a pointer.
    fn letterTakes(self: *Drawing, element: *NodeBase, targets: Targets) Error!bool {
        const held = (try self.styleOf(element)) orelse return false;
        defer held.release();
        const asked = Asked.of(held.style, targets) orelse return false;
        return switch (asked.fill) {
            .any => true,
            .painted => paints(element, held.style.get(.fill)),
            .no => false,
        } or switch (asked.stroke) {
            .any => true,
            .painted => paints(element, held.style.get(.stroke)),
            .no => false,
        };
    }

    /// Whether a letter of the text `node` that is visible is at `p`: what a clip path leaves that has the text in it.
    fn isOnText(self: *Drawing, node: *NodeBase, p: Point) Error!bool {
        const text = try self.textOf(node);
        for (0..text.letters.len) |i| {
            if (!text.isOn(i, p.x, p.y)) continue;
            const held = (try self.styleOf(text.runOf(i).element)) orelse continue;
            defer held.release();
            if (held.style.keyword(.visibility) == .visible) return true;
        }
        return false;
    }

    /// The text that the Text node `node` is in, and where the drawing shows it; null for one that is in none, or in one that is not shown.
    fn shownTextOf(self: *Drawing, node: *NodeBase) Error!?struct { *const svg_text.Text, Matrix } {
        const holder = node.parent_node orelse return null;
        const text = if (self.kindOf(holder) == .text) holder else self.textAbove(holder) orelse return null;
        const placed = (try self.placedOf(text)) orelse return null;
        return .{ try self.textOf(text), placed.matrix };
    }

    /// Letters of a Text node that stand side by side: the smallest rectangle around them on the page, and which characters of the node's data
    /// they are, in bytes.
    pub const Stretch = struct { rect: Rect, first: usize, last: usize };

    /// Where the characters of the Text node `node` from `first` to `last`, in bytes of its data, are on the page: a rectangle for each stretch
    /// of letters that stand side by side, the smallest around them; one of no width where the two are one place (CSSOM View 9). With `apart`
    /// a stretch ends in front of a character that has no letter, too: a space that is collapsed (protocol 6.9 textBoxes). OWNED. None where the
    /// node is in no text that is shown.
    pub fn stretchesIn(self: *Drawing, allocator: Allocator, node: *NodeBase, first: usize, last: usize, apart: bool) Error![]Stretch {
        var out: std.ArrayList(Stretch) = .empty;
        errdefer out.deinit(allocator);
        const text, const matrix = (try self.shownTextOf(node)) orelse return out.toOwnedSlice(allocator);
        // The stretch that the walk is in, its first letter and its last one.
        var stretch: Bounds = .{};
        var start: usize = 0;
        var before: ?usize = null;
        for (text.from, 0..) |from, i| {
            if (text.runs[from.run].node != node or text.letters[i].hidden) continue;
            if (first == last) {
                // In front of the letter that begins there or has the place in it, or behind the last one.
                before = i;
                if (from.end <= first) continue;
                try out.append(allocator, .{ .rect = self.placedRect(sideOf(text, i, false, matrix) orelse break), .first = first, .last = last });
                return out.toOwnedSlice(allocator);
            }
            if (from.end <= first or from.first >= last) continue;
            if (before) |other| {
                if (!goesOn(text, other, i) or (apart and text.from[other].end != from.first)) {
                    if (stretch.box) |box| try out.append(allocator, .{ .rect = self.placedRect(box), .first = start, .last = text.from[other].end });
                    stretch = .{};
                    start = from.first;
                }
            } else start = from.first;
            before = i;
            for (text.cornersOf(i, 0)) |corner| stretch.point(matrix.apply(.{ .x = corner[0], .y = corner[1] }));
        }
        if (before) |i| {
            if (first == last) {
                if (sideOf(text, i, true, matrix)) |side| try out.append(allocator, .{ .rect = self.placedRect(side), .first = first, .last = last });
            } else if (stretch.box) |box| {
                try out.append(allocator, .{ .rect = self.placedRect(box), .first = start, .last = text.from[i].end });
            }
        }
        return out.toOwnedSlice(allocator);
    }

    /// Whether the letter `i` stands where the letter `before` ends, turned as that one is.
    fn goesOn(text: *const svg_text.Text, before: usize, i: usize) bool {
        const next = text.letters[i];
        const its_end = text.letters[before].endOf(text.mode);
        const its_start = next.startOf(text.mode);
        return before + 1 == i and next.turn == text.letters[before].turn and @abs(its_end[0] - its_start[0]) < 1e-6 and @abs(its_end[1] - its_start[1]) < 1e-6;
    }

    /// The box around a side of a letter's glyph cell, where a caret stands: before it, or behind it.
    fn sideOf(text: *const svg_text.Text, i: usize, is_behind: bool, matrix: Matrix) ?Box {
        var side: Bounds = .{};
        for (text.sideOf(i, is_behind)) |corner| side.point(matrix.apply(.{ .x = corner[0], .y = corner[1] }));
        return side.box;
    }

    /// A place between two letters of a text, for a caret.
    pub const TextPlace = struct {
        node: *NodeBase,
        /// In bytes of the node's data.
        offset: usize,
        caret: Rect,
        /// All of the text.
        line: Rect,
        /// Behind the last letter of the node.
        last: usize,
    };

    /// The one of `element`, a `text` element or a part of one, that is nearest to the point (`x`, `y`) of the page; null where it shows no
    /// letter.
    pub fn placeNear(self: *Drawing, element: *NodeBase, x: f64, y: f64) Error!?TextPlace {
        const its = (try self.lettersOf(element)) orelse return null;
        const text = its.text;
        const placed = (try self.placedOf(if (self.kindOf(element) == .text) element else self.textAbove(element).?)) orelse return null;
        const p = (self.onPage(placed.matrix).invert() orelse return null).apply(.{ .x = x, .y = y });
        var nearest: ?struct { usize, f64 } = null;
        for (its.first..its.end) |i| {
            if (text.letters[i].hidden) continue;
            const away = if (text.isOn(i, p.x, p.y)) -1 else text.distanceTo(i, p.x, p.y);
            if (nearest == null or away <= nearest.?[1]) nearest = .{ i, away };
        }
        const letter, _ = nearest orelse return null;
        const is_behind = text.isBehindMiddle(letter, p.x, p.y);
        const from = text.from[letter];
        var last = from.end;
        for (text.from) |other| {
            if (other.run == from.run) last = @max(last, other.end);
        }
        return .{
            .node = text.runs[from.run].node,
            .offset = if (is_behind) from.end else from.first,
            .caret = self.placedRect(sideOf(text, letter, is_behind, placed.matrix) orelse return null),
            .line = self.placedRect((try self.textBounds(element, placed.matrix, .{})) orelse return null),
            .last = last,
        };
    }

    // ------------------------------------------------------------------------------------------------------------------------------------
    // Clipping (CSS Masking 1)
    // ------------------------------------------------------------------------------------------------------------------------------------

    /// How deep clip paths may refer to one another: a page can write a circle of them.
    const clip_depth = 8;

    /// What a clip path is for: an element of the drawing, or a CSS box, so wide and so high, whose coordinates begin in its corner. That of a clipPath
    /// element is for the same as the element itself, in the coordinates of that and by its box, whatever `clipPathUnits` and `transform` the
    /// element has (Chrome, Firefox).
    pub const Clipped = union(enum) { node: *NodeBase, box: [2]f64 };

    /// Where what is in `node`, whose viewport is `place`, is seen: null for one that shows all of it, and endless on an axis on which it does.
    pub fn clipOf(self: *Drawing, node: *NodeBase, place: Rect) Error!?Rect {
        // (A page that is a drawing shows what is in its svg element and no more, though `overflow` of that is the window's: Chrome 160, Firefox 162 and Safari 27.3.)
        if (node == self.svg) if (node.parent_node) |around| if (around.node_type == NodeBase.DOCUMENT_NODE) return place;
        const held = (try self.styleOf(node)) orelse return null;
        defer held.release();
        return clipBy(held.style, place);
    }

    fn clipBy(style: *const ComputedStyle, place: Rect) ?Rect {
        const across = style.keyword(.overflow_x) != .visible;
        const down = style.keyword(.overflow_y) != .visible;
        if (!across and !down) return null;
        var out = place;
        if (!across) out.x, out.width = .{ -1e7, 2e7 };
        if (!down) out.y, out.height = .{ -1e7, 2e7 };
        return out;
    }

    /// Whether `node` shows anything at a point: `at` in the coordinates that `around` takes those around `node` to, `own_point` in its
    /// own.
    fn isUnclipped(self: *Drawing, node: *NodeBase, kind: Kind, around: Matrix, at: Point, own_point: Point, depth: u8) Error!bool {
        const held = (try self.styleOf(node)) orelse return true;
        defer held.release();
        if (displayed(held.style, kind) == .stripped) return true;
        if (kind.hasViewport()) {
            const size = try self.sizeOf(node);
            if (clipBy(held.style, .{ .width = size[0], .height = size[1] })) |seen_in| {
                const view = try self.viewBoxInverse(node, size);
                const placed = (around.multiply((try self.own(node, kind)).multiply(view)).invert() orelse return false).apply(at);
                if (!Box.ofRect(seen_in).has(placed)) return false;
            }
        }
        return self.isInClip(node, held.style, .{ .node = node }, own_point, depth);
    }

    /// From an element's viewport to its `viewBox`: what `own` has last, undone.
    pub fn viewBoxInverse(self: *Drawing, node: *NodeBase, size: [2]f64) Error!Matrix {
        return self.viewBoxOf(node, size[0], size[1]).invert() orelse .identity;
    }

    /// Whether the `clip-path` of `node`, whose style is `style`, leaves the point `p` of `clipped` to be seen, in the coordinates of that.
    fn isInClip(self: *Drawing, node: *NodeBase, style: *const ComputedStyle, clipped: Clipped, p: Point, depth: u8) Error!bool {
        const value = style.get(.clip_path);
        if (value == .keyword) return true;
        if (value == .shape) {
            var path: Path = .{};
            defer path.deinit(self.allocator);
            const rule = try self.basicShape(clipped, value.shape, &path);
            return canvas_path.contains(self.allocator, path.commands.items, p, rule);
        }
        // "A reference to an object that is not a clipPath element" clips nothing (5.1).
        const clip = referenced(node, value, .clip_path) orelse return true;
        if (depth == clip_depth) return false;
        return self.clipHas(clip, clipped, p, depth);
    }

    /// Whether the clipPath element `clip` leaves `p` of `clipped` to be seen.
    fn clipHas(self: *Drawing, clip: *NodeBase, clipped: Clipped, p: Point, depth: u8) Error!bool {
        const matrix = (try self.clipMatrix(clipped, clip)) orelse return false;
        const inner = (matrix.invert() orelse return false).apply(p);
        const clip_style = (try self.styleOf(clip)) orelse return false;
        defer clip_style.release();
        if (!try self.isInClip(clip, clip_style.style, clipped, p, depth + 1)) return false;
        var child = clip.firstChild();
        while (child) |one| : (child = one.next_sibling) {
            const drawn = (try self.clipChild(one)) orelse continue;
            if (one != drawn) if (try self.styleOf(one)) |use_style| {
                defer use_style.release();
                const at_use = ((try self.own(one, .use)).invert() orelse continue).apply(inner);
                if (!try self.isInClip(one, use_style.style, .{ .node = one }, at_use, depth + 1)) continue;
            };
            const own_point = ((try self.childMatrix(one, drawn)).invert() orelse continue).apply(inner);
            const held = (try self.styleOf(drawn)) orelse continue;
            defer held.release();
            const kind = self.kindOf(drawn);
            if (kind == .text) {
                if (!try self.isOnText(drawn, own_point)) continue;
            } else {
                if (held.style.keyword(.visibility) != .visible) continue;
                var path: Path = .{};
                defer path.deinit(self.allocator);
                if (!try self.outline(drawn, kind, held.style, &path)) continue;
                const rule: canvas_path.FillRule = if (held.style.keyword(.clip_rule) == .evenodd) .evenodd else .nonzero;
                if (!try canvas_path.contains(self.allocator, path.commands.items, own_point, rule)) continue;
            }
            if (try self.isInClip(drawn, held.style, .{ .node = drawn }, own_point, depth + 1)) return true;
        }
        return false;
    }

    /// The shape that the child `one` of a clipPath element is: itself, or the one that a `use` element shows (6.4: "shapes, text, or use
    /// elements that directly reference one"). Null for anything else, and for what is not displayed.
    pub fn clipChild(self: *Drawing, one: *NodeBase) Error!?*NodeBase {
        const kind = self.kindOf(one);
        if (!try self.isDrawn(one, kind)) return null;
        if (kind != .use) return if (kind.hasChildren() or kind == .span) null else one;
        const shown = (try self.shownBy(one)) orelse return null;
        const shown_kind = self.kindOf(shown);
        return if (shown_kind.hasChildren() or shown_kind == .span or !try self.isDrawn(shown, shown_kind)) null else shown;
    }

    /// From the coordinates of what `clipChild` gave to those of the clipPath element.
    pub fn childMatrix(self: *Drawing, one: *NodeBase, drawn: *NodeBase) Error!Matrix {
        const own_matrix = try self.own(one, self.kindOf(one));
        return if (one == drawn) own_matrix else own_matrix.multiply(try self.own(drawn, self.kindOf(drawn)));
    }

    /// From the coordinates of what is in the clipPath element `clip` to those of `clipped`, which it clips; null where its units are of a box
    /// that this has not.
    pub fn clipMatrix(self: *Drawing, clipped: Clipped, clip: *NodeBase) Error!?Matrix {
        const size = switch (clipped) {
            .node => |node| try self.viewportAround(node),
            .box => |size| size,
        };
        const units = svg_reflection.text(clip.instance(), "clipPathUnits", .animated) orelse "";
        if (std.mem.eql(u8, units, "objectBoundingBox")) {
            const box: Rect = switch (clipped) {
                .node => |node| ((try self.bounds(node, .identity, .{})) orelse return null).rect(),
                .box => .{ .x = 0, .y = 0, .width = size[0], .height = size[1] },
            };
            // Its own `transform` is of what this comes to, and not of the box (Chrome, Firefox).
            return (try self.withOwnTransform(clip, .identity, size)).translate(box.x, box.y).scale(box.width, box.height);
        }
        // The coordinates of a use element that a clip path is in are those of what it shows, moved by its x and y (Chrome, and
        // Firefox for a box; where a pointer is it finds nothing of such an element).
        const at: Point = if (clipped == .node and self.kindOf(clipped.node) == .use) try self.placeIn(clipped.node) else .{ .x = 0, .y = 0 };
        return try self.withOwnTransform(clip, Matrix.identity.translate(at.x, at.y), size);
    }

    /// `matrix`, to the coordinates that the clipPath element `clip` is in, with its own `transform` in them, the percentages of `size`.
    pub fn withOwnTransform(self: *Drawing, clip: *NodeBase, matrix: Matrix, size: [2]f64) Error!Matrix {
        const held = (try self.styleOf(clip)) orelse return matrix;
        defer held.release();
        const m = (try css.used_transform.matrixOf(self.allocator, held.style, .{ .width = size[0], .height = size[1] }, null)) orelse return matrix;
        return matrix.multiply(.{ .a = m[0], .b = m[1], .c = m[4], .d = m[5], .e = m[12], .f = m[13] });
    }

    /// `box`, of `node` in the coordinates that `matrix` takes its own to, without what its clip path and its viewport leave out.
    fn clippedBox(self: *Drawing, node: *NodeBase, kind: Kind, matrix: Matrix, box: ?Box) Error!?Box {
        var left = box orelse return null;
        const held = (try self.styleOf(node)) orelse return left;
        defer held.release();
        if (displayed(held.style, kind) == .stripped) return left;
        if (kind.hasViewport()) {
            const size = try self.sizeOf(node);
            if (clipBy(held.style, .{ .width = size[0], .height = size[1] })) |seen_in| {
                var view: Bounds = .{};
                view.mapped(.ofRect(seen_in), matrix.multiply(try self.viewBoxInverse(node, size)));
                left = left.within(view.box orelse return null) orelse return null;
            }
        }
        var clip: Bounds = .{};
        if (!try self.clipBounds(node, held.style, .{ .node = node }, matrix, &clip, 0)) return left;
        return left.within(clip.box orelse return null);
    }

    /// The box around what the `clip-path` of `node` leaves of `clipped`, whose coordinates `matrix` takes to those of `out`; false where it leaves all.
    fn clipBounds(self: *Drawing, node: *NodeBase, style: *const ComputedStyle, clipped: Clipped, matrix: Matrix, out: *Bounds, depth: u8) Error!bool {
        const value = style.get(.clip_path);
        if (value == .keyword) return false;
        if (value == .shape) {
            var path: Path = .{};
            defer path.deinit(self.allocator);
            _ = try self.basicShape(clipped, value.shape, &path);
            path.transformBy(matrix);
            out.path(path.commands.items);
            return true;
        }
        const clip = referenced(node, value, .clip_path) orelse return false;
        if (depth == clip_depth) return true;
        try self.boundsInClip(clip, clipped, matrix, out, depth);
        return true;
    }

    /// The box around what the clipPath element `clip` leaves of `clipped`, into `out`: `matrix` as `clipBounds` has it.
    fn boundsInClip(self: *Drawing, clip: *NodeBase, clipped: Clipped, matrix: Matrix, out: *Bounds, depth: u8) Error!void {
        const inner = matrix.multiply((try self.clipMatrix(clipped, clip)) orelse return);
        var all: Bounds = .{};
        var child = clip.firstChild();
        while (child) |one| : (child = one.next_sibling) {
            const drawn = (try self.clipChild(one)) orelse continue;
            const own_matrix = inner.multiply(try self.childMatrix(one, drawn));
            var box = (try self.shapeBounds(drawn, self.kindOf(drawn), own_matrix, .{})) orelse continue;
            const held = (try self.styleOf(drawn)) orelse continue;
            defer held.release();
            var own_clip: Bounds = .{};
            if (try self.clipBounds(drawn, held.style, .{ .node = drawn }, own_matrix, &own_clip, depth + 1)) box = box.within(own_clip.box orelse continue) orelse continue;
            if (one != drawn) if (try self.styleOf(one)) |use_style| {
                defer use_style.release();
                var use_clip: Bounds = .{};
                if (try self.clipBounds(one, use_style.style, .{ .node = one }, inner.multiply(try self.own(one, .use)), &use_clip, depth + 1)) box = box.within(use_clip.box orelse continue) orelse continue;
            };
            all.add(box);
        }
        const clip_style = (try self.styleOf(clip)) orelse return;
        defer clip_style.release();
        var of_clip: Bounds = .{};
        if (try self.clipBounds(clip, clip_style.style, clipped, matrix, &of_clip, depth + 1)) {
            const box = all.box orelse return;
            out.add(box.within(of_clip.box orelse return));
        } else out.add(all.box);
    }

    /// A basic shape of `clip-path` in the coordinates of `clipped`, into `path`, and its fill rule (CSS Shapes 1 3). Its reference box is the
    /// object bounding box unless it names another (CSS Masking 1 5.1: an SVG element's border box is its stroke box, which all three
    /// browsers take where a box is named and none where nothing is). (That of a clipPath element is in Chrome; Firefox has none there.)
    pub fn basicShape(self: *Drawing, clipped: Clipped, shape: *const css.shape_values.Shape, path: *Path) Error!canvas_path.FillRule {
        const node = switch (clipped) {
            .node => |node| node,
            .box => |size| return try clip_shapes.outline(self.allocator, shape, .{ .x = 0, .y = 0, .width = size[0], .height = size[1] }, path),
        };
        const box: Rect = if (shape.box == .view_box) of: {
            const size = try self.viewportAround(node);
            // `clipMatrix` says the same of a use element.
            const at: Point = if (self.kindOf(node) == .use) try self.placeIn(node) else .{ .x = 0, .y = 0 };
            break :of .{ .x = at.x, .y = at.y, .width = size[0], .height = size[1] };
        } else ((try self.bounds(node, .identity, .{ .stroke = shape.box == null or shape.box == .stroke_box or shape.box == .border_box })) orelse return .nonzero).rect();
        return try clip_shapes.outline(self.allocator, shape, .{ .x = box.x, .y = box.y, .width = box.width, .height = box.height }, path);
    }

    // ------------------------------------------------------------------------------------------------------------------------------------
    // Hits (15.6)
    // ------------------------------------------------------------------------------------------------------------------------------------

    /// What of an element takes a pointer, by its `pointer-events` (15.6).
    const Asked = struct {
        fill: Painted,
        stroke: Painted,

        const Painted = enum { no, painted, any };

        /// Null for one that takes none.
        fn of(style: *const ComputedStyle, targets: Targets) ?Asked {
            const visible = style.keyword(.visibility) == .visible;
            const is_asked: bool, const asked: Asked = switch (style.keyword(.pointer_events)) {
                .none => .{ visible and targets == .all, .{ .fill = .painted, .stroke = .painted } },
                // On an SVG element `auto` is visiblePainted.
                .auto, .visiblepainted => .{ visible, .{ .fill = .painted, .stroke = .painted } },
                .visiblefill => .{ visible, .{ .fill = .any, .stroke = .no } },
                .visiblestroke => .{ visible, .{ .fill = .no, .stroke = .any } },
                .visible => .{ visible, .{ .fill = .any, .stroke = .any } },
                .painted => .{ true, .{ .fill = .painted, .stroke = .painted } },
                .fill => .{ true, .{ .fill = .any, .stroke = .no } },
                .stroke => .{ true, .{ .fill = .no, .stroke = .any } },
                .all => .{ true, .{ .fill = .any, .stroke = .any } },
                else => return null,
            };
            return if (is_asked) asked else null;
        }
    };

    /// Whether the shape `node` is what a pointer at `at` is on: `at` is `own_point` in its coordinates, which `matrix` takes to the page.
    fn takes(self: *Drawing, node: *NodeBase, kind: Kind, matrix: Matrix, at: Point, own_point: Point, targets: Targets) Error!bool {
        const held = (try self.styleOf(node)) orelse return false;
        defer held.release();
        const style = held.style;
        if (style.keyword(.pointer_events) == .bounding_box) {
            const box = (try self.bounds(node, .identity, .{})) orelse return false;
            return box.has(own_point);
        }
        const asked = Asked.of(style, targets) orelse return false;
        var room: Path = .{};
        defer room.deinit(self.allocator);
        const commands = (try self.commandsOf(node, kind, style, &room)) orelse return false;
        // "Raster images" and what a foreignObject holds have neither fill nor stroke: any place in them.
        const flattening = canvas_path.flatteningUnder(matrix);
        if (kind == .image or kind == .foreign_object) return canvas_path.contains(self.allocator, commands, own_point, .nonzero);
        // "line elements are never filled" (10.5).
        if (kind != .line and (asked.fill == .any or asked.fill == .painted and paints(node, style.get(.fill)))) {
            const rule: canvas_path.FillRule = if (style.keyword(.fill_rule) == .evenodd) .evenodd else .nonzero;
            if (try canvas_path.isInside(self.allocator, commands, own_point, rule, flattening, flattening.tolerance)) return true;
        }
        // `stroke: none` has a stroke for the values that do not ask whether it is painted.
        if (asked.stroke == .no or asked.stroke == .painted and !paints(node, style.get(.stroke))) return false;
        return self.strokeHas(node, style, commands, matrix, at, own_point);
    }

    /// Whether the stroke of `node` along its outline `commands`, painted or not, is at the point: `at` on the page, `own_point` in its own
    /// coordinates, which `matrix` takes to the page's.
    fn strokeHas(self: *Drawing, node: *NodeBase, style: *const ComputedStyle, commands: []const canvas_path.Command, matrix: Matrix, at: Point, own_point: Point) Error!bool {
        var stroke = (try self.lineOf(node, style)) orelse return false;
        var around: Around = .{ .drawing = self, .node = node };
        var dashes: [16]f64 = undefined;
        const count = try self.dashesOf(style, .{ .diagonal = &around }, &dashes);
        stroke.dash = dashes[0..count];
        stroke.dash_offset = try self.strokeLength(style.get(.stroke_dashoffset), .{ .diagonal = &around });
        if (count > 0) dashesByAuthor(node, &stroke, dashes[0..count], path_length.total(commands));
        if (style.keyword(.vector_effect) != .non_scaling_stroke) {
            const flattening = canvas_path.flatteningUnder(matrix);
            // On the edge of a curve's stroke, which the lines that stand for the curve may be inside of.
            stroke.width += 2 * flattening.tolerance;
            return canvas_path.strokeContains(self.allocator, commands, own_point, stroke, flattening);
        }
        var drawn: Path = .{};
        defer drawn.deinit(self.allocator);
        try drawn.appendTransformed(self.allocator, commands, matrix);
        const flattening: canvas_path.Flattening = .{};
        stroke.width += 2 * flattening.tolerance;
        return canvas_path.strokeContains(self.allocator, drawn.commands.items, at, stroke, flattening);
    }

    /// `stroke-dasharray`, "if the list has an odd number of values, then it is repeated"; none for one that is longer than `room` has
    /// place for, whose gaps then count as painted.
    pub fn dashesOf(self: *const Drawing, style: *const ComputedStyle, whole: Whole, room: *[16]f64) Error!usize {
        const value = style.get(.stroke_dasharray);
        if (value != .text_values) return 0;
        const items = value.text_values.items;
        const count = if (items.len % 2 == 0) items.len else 2 * items.len;
        if (count > room.len) return 0;
        for (room[0..count], 0..) |*dash, i| dash.* = try self.strokeLength(items[i % items.len], whole);
        return count;
    }

    /// `pathLength` (9.6.1): "the author's computation of the total length of the path", which its dashes are measured by. `dashes` and
    /// `stroke.dash_offset` for a path that is `length` long in its own units. "A value of zero is valid and must be treated as a scaling
    /// factor of infinity": there are no dashes then, whatever the first one is (Chrome 160, Firefox 162).
    pub fn dashesByAuthor(node: *NodeBase, stroke: *canvas_path.LineStyle, dashes: []f64, length: f64) void {
        const given = svg_values.parseNumber(svg_reflection.text(node.instance(), "pathLength", .animated) orelse return) orelse return;
        if (given < 0) return;
        if (given == 0) {
            stroke.dash = &.{};
            return;
        }
        for (dashes) |*dash| dash.* *= length / given;
        stroke.dash_offset *= length / given;
    }

    /// `pointer-events: bounding-box` on a container: it is the target wherever its box is and nothing in it was (Chrome; Firefox and Safari
    /// know the value for no container, and SVG 2 has it for every element).
    fn boxTakes(self: *Drawing, node: *NodeBase, kind: Kind, own_point: Point) Error!bool {
        const held = (try self.styleOf(node)) orelse return false;
        defer held.release();
        if (held.style.keyword(.pointer_events) != .bounding_box or displayed(held.style, kind) != .drawn) return false;
        // Inherited, it is for what is in the element too: only the one that says it is asked.
        if (svg_fragments.elementAbove(node)) |around| if (try self.styleOf(around)) |outer| {
            defer outer.release();
            if (outer.style.keyword(.pointer_events) == .bounding_box) return false;
        };
        const box = (try self.bounds(node, .identity, .{})) orelse return false;
        return box.has(own_point);
    }

    // ------------------------------------------------------------------------------------------------------------------------------------
    // Markers (13.7)
    // ------------------------------------------------------------------------------------------------------------------------------------

    /// The boxes of the markers at the vertices of `node`, in the coordinates that `matrix` takes its own to.
    fn markerBounds(self: *Drawing, box: *Bounds, node: *NodeBase, kind: Kind, style: *const ComputedStyle, matrix: Matrix, parts: Parts) Error!void {
        const markers = try self.markersOf(node, kind, style);
        defer self.allocator.free(markers);
        for (markers) |*marker| {
            const placed = matrix.multiply(marker.placed);
            const inner = placed.multiply(marker.view);
            var of_marker: Bounds = .{};
            var child = marker.element.firstChild();
            while (child) |one| : (child = one.next_sibling) {
                const child_kind = self.kindOf(one);
                if (!try self.isDrawn(one, child_kind)) continue;
                // "true for fill, stroke and markers": a marker's own markers are none (13.7.1).
                of_marker.add(try self.bounds(one, inner.multiply(try self.own(one, child_kind)), .{ .stroke = true, .clipped = parts.clipped }));
            }
            const drawn = of_marker.box orelse continue;
            const seen_in = try self.clipOf(marker.element, .{ .width = marker.size[0], .height = marker.size[1] }) orelse {
                box.add(drawn);
                continue;
            };
            var tile: Bounds = .{};
            tile.mapped(.ofRect(seen_in), placed);
            box.add(drawn.within(tile.box orelse continue));
        }
    }

    /// A marker at one vertex.
    pub const PlacedMarker = struct {
        element: *NodeBase,
        /// What takes the coordinates of its tile, which begins at 0, 0, to those of the element that has it.
        placed: Matrix,
        /// ... and those of its contents to the tile's.
        view: Matrix,
        size: [2]f64,
    };

    /// The markers at the vertices of `node`, in the order in which they are drawn. The caller's to free.
    pub fn markersOf(self: *Drawing, node: *NodeBase, kind: Kind, style: *const ComputedStyle) Error![]const PlacedMarker {
        switch (kind) {
            .line, .path, .polygon, .polyline => {},
            else => return &.{},
        }
        const markers: [3]?*NodeBase = .{
            referenced(node, style.get(.marker_start), .marker),
            referenced(node, style.get(.marker_mid), .marker),
            referenced(node, style.get(.marker_end), .marker),
        };
        if (markers[0] == null and markers[1] == null and markers[2] == null) return &.{};
        var path: Path = .{};
        defer path.deinit(self.allocator);
        if (!try self.outline(node, kind, style, &path)) return &.{};
        const vertices = try canvas_path.verticesOf(self.allocator, path.commands.items);
        defer self.allocator.free(vertices);
        var around: Around = .{ .drawing = self, .node = node };
        var width = try self.strokeLength(style.get(.stroke_width), .{ .diagonal = &around });
        // (As wide on the page as it says, whatever is around it, and so is what goes by it.)
        if (style.keyword(.vector_effect) == .non_scaling_stroke) {
            const m = try self.matrixOf(node, .page);
            const by = @sqrt(@abs(m.a * m.d - m.b * m.c));
            if (by > 0) width /= by;
        }
        var out: std.ArrayList(PlacedMarker) = .empty;
        errdefer out.deinit(self.allocator);
        for (vertices, 0..) |vertex, i| {
            const marker = (if (i == 0) markers[0] else if (i + 1 == vertices.len) markers[2] else markers[1]) orelse continue;
            if (try self.placeMarker(marker, vertex, width, i == 0)) |placed| try out.append(self.allocator, placed);
        }
        return out.toOwnedSlice(self.allocator);
    }

    fn placeMarker(self: *Drawing, marker: *NodeBase, vertex: canvas_path.Corner, stroke_width: f64, is_start: bool) Error!?PlacedMarker {
        const element = marker.instance();
        const size: [2]f64 = .{ try self.attribute(marker, "markerWidth", .{ .length = self.place.width }) orelse 3, try self.attribute(marker, "markerHeight", .{ .length = self.place.height }) orelse 3 };
        if (!(size[0] > 0 and size[1] > 0)) return null;
        const orient = std.mem.trim(u8, svg_reflection.text(element, "orient", .animated) orelse "0", " \t\n\r\x0c");
        var angle = vertex.angle;
        if (std.mem.eql(u8, orient, "auto-start-reverse")) {
            if (is_start) angle += std.math.pi;
        } else if (!std.mem.eql(u8, orient, "auto")) {
            angle = if (svg_values.parseAngle(orient)) |given| std.math.degreesToRadians(@as(f64, given.inDegrees())) else 0;
        }
        var placed = Matrix.identity.translate(vertex.point.x, vertex.point.y).rotate(angle);
        const units = svg_reflection.text(element, "markerUnits", .animated) orelse "strokeWidth";
        if (!std.mem.eql(u8, units, "userSpaceOnUse")) placed = placed.scale(stroke_width, stroke_width);
        const view = self.viewBoxOf(marker, size[0], size[1]);
        const reference = view.apply(.{ .x = try self.attribute(marker, "refX", .{ .length = size[0] }) orelse 0, .y = try self.attribute(marker, "refY", .{ .length = size[1] }) orelse 0 });
        return .{ .element = marker, .placed = placed.translate(-reference.x, -reference.y), .view = view, .size = size };
    }
};

/// What is in a `text` element on its way to be set: the letters of the characters that white space processing leaves, how wide each is, and
/// what the elements around them say of their places. The elements are gone through by a list and no frame a level, as in all walks here.
const TextCollector = struct {
    drawing: *Drawing,
    mode: svg_text.Mode = .horizontal,
    /// `scaleOf` the text element, once a letter was measured.
    scale: ?f64 = null,
    letters: std.ArrayList(svg_text.Letter) = .empty,
    from: std.ArrayList(svg_text.Text.From) = .empty,
    /// How many code units are before each of the letters.
    units: std.ArrayList(u32) = .empty,
    unit: u32 = 0,
    runs: std.ArrayList(svg_text.Text.Run) = .empty,
    spans: std.ArrayList(svg_text.Text.Span) = .empty,
    parts: std.ArrayList(svg_text.Part) = .empty,
    levels: std.ArrayList(Level) = .empty,
    /// The characters that each letter begins with, and what `unicode-bidi` stands for between them (CSS Writing Modes 4 2.4.3): of which letter each is, `none` for one of the latter.
    characters: std.ArrayList(bidi.Character) = .empty,
    letter_of: std.ArrayList(u32) = .empty,
    turns: bool = false,
    /// Of the text element: `unicode-bidi: plaintext`, and an override.
    is_plain: bool = false,
    overrides: bool = false,
    /// The lists of the attributes, and the paths.
    said: std.heap.ArenaAllocator,
    /// A space that may collapse does so with what the last character was: another such space, or the start of the text.
    after_space: bool = true,
    /// The last letter is such a space: where the text ends behind it, it is taken away.
    hangs: bool = false,

    /// An element that the walk is in.
    const Level = struct {
        node: *NodeBase,
        held: style_engine.HeldStyle,
        part: u32,
        /// Null for one that is stripped (`display: contents`).
        span: ?u32,
        /// How far its letters stand over the line (`baseline-shift`), and how large its font is.
        raise: f64,
        size: f64,
        child: ?*NodeBase = null,
    };

    fn init(drawing: *Drawing) TextCollector {
        return .{ .drawing = drawing, .said = .init(drawing.allocator) };
    }

    fn deinit(self: *TextCollector) void {
        const allocator = self.drawing.allocator;
        for (self.levels.items) |level| level.held.release();
        inline for (.{ "letters", "from", "units", "runs", "spans", "parts", "levels", "characters", "letter_of" }) |name| @field(self, name).deinit(allocator);
        self.said.deinit();
    }

    /// All of the `text` element `node`: nothing where it, or an element around it, is not displayed.
    fn collect(self: *TextCollector, node: *NodeBase) Error!void {
        var around = node;
        while (around != self.drawing.svg) {
            around = svg_fragments.elementAbove(around) orelse break;
            const held = (try self.drawing.styleOf(around)) orelse return;
            defer held.release();
            if (held.style.display().box == .none) return;
        }
        try self.enter(node, .text);
        while (self.levels.items.len > 0) {
            const level = &self.levels.items[self.levels.items.len - 1];
            const child = (if (level.child) |seen| seen.next_sibling else level.node.firstChild()) orelse {
                const done = self.levels.pop().?;
                defer done.held.release();
                if (self.levels.items.len != 0) try self.turn(done.held.style, .end);
                const end: u32 = @intCast(self.letters.items.len);
                self.parts.items[done.part].end = end;
                if (done.span) |span| self.spans.items[span].end = end;
                continue;
            };
            level.child = child;
            switch (child.node_type) {
                NodeBase.TEXT_NODE, NodeBase.CDATA_SECTION_NODE => try self.addText(level.*, child),
                // What is no part of a text is not rendered in it: a `title`, an element of a name that SVG has not (11.2, 5.10).
                NodeBase.ELEMENT_NODE => if (isPartOf(self.drawing.reader, child, level.node)) try self.enter(child, .span),
                else => {},
            }
        }
        if (!self.hangs) return;
        // "A sequence of collapsible spaces at the end of a line is removed" (CSS Text 3 4.1.2).
        _ = self.letters.pop();
        _ = self.from.pop();
        self.unit = self.units.pop().?;
        const end: u32 = @intCast(self.letters.items.len);
        inline for (.{ self.parts.items, self.spans.items }) |items| for (items) |*item| {
            item.first = @min(item.first, end);
            item.end = @min(item.end, end);
        };
    }

    /// The text of the letters that were collected, set, in memory of `arena`.
    fn finish(self: *TextCollector, arena: Allocator) Error!*const svg_text.Text {
        try self.setLevels();
        try svg_text.set(self.drawing.allocator, self.letters.items, self.parts.items, self.mode);
        try self.units.append(self.drawing.allocator, self.unit);
        const text = try arena.create(svg_text.Text);
        text.* = .{
            .mode = self.mode,
            .letters = try arena.dupe(svg_text.Letter, self.letters.items),
            .from = try arena.dupe(svg_text.Text.From, self.from.items),
            .units = try arena.dupe(u32, self.units.items),
            .runs = try arena.dupe(svg_text.Text.Run, self.runs.items),
            .spans = try arena.dupe(svg_text.Text.Span, self.spans.items),
        };
        return text;
    }

    /// Begin with what is in `node`, unless it is not displayed.
    fn enter(self: *TextCollector, node: *NodeBase, kind: Kind) Error!void {
        const allocator = self.drawing.allocator;
        try self.levels.ensureUnusedCapacity(allocator, 1);
        const held = (try self.drawing.styleOf(node)) orelse return;
        errdefer held.release();
        const stands = Drawing.displayed(held.style, kind);
        if (stands == .away or !self.drawing.conditionsHold(node)) return held.release();
        const around = self.levels.getLastOrNull();
        if (around == null) {
            self.mode = modeOf(held.style);
            self.is_plain = held.style.keyword(.unicode_bidi) == .plaintext;
            // (An override of the text element is of all that is in it.)
            if (held.style.keyword(.unicode_bidi) == .bidi_override or held.style.keyword(.unicode_bidi) == .isolate_override) self.overrides = true;
        }
        const size = lengthOf(held.style, .font_size);
        const first: u32 = @intCast(self.letters.items.len);
        var part: svg_text.Part = .{
            .first = first,
            .around = if (around) |its| its.part else 0,
            .anchor = switch (held.style.keyword(.text_anchor)) {
                .middle => .middle,
                .end => .end,
                else => .start,
            },
            .rtl = held.style.keyword(.direction) == .rtl,
        };
        // One that is stripped says nothing of what is in it, but what its style hands down.
        if (stands == .drawn) try self.read(node, kind, &part);
        try self.parts.append(allocator, part);
        if (stands == .drawn) try self.spans.append(allocator, .{ .element = node, .first = first, .end = first });
        self.levels.appendAssumeCapacity(.{
            .node = node,
            .held = held,
            .part = @intCast(self.parts.items.len - 1),
            .span = if (stands == .drawn) @intCast(self.spans.items.len - 1) else null,
            .raise = (if (around) |its| its.raise else 0) + try self.raiseOf(held.style, if (around) |its| its.size else size),
            .size = size,
        });
        if (around != null) try self.turn(held.style, .begin);
    }

    /// The controls that `unicode-bidi` stands for at an end of an element with `style`.
    fn turn(self: *TextCollector, style: *const ComputedStyle, at: enum { begin, end }) Error!void {
        const is_rtl = style.keyword(.direction) == .rtl;
        const controls: [2]bidi.Class, const count: usize = switch (style.keyword(.unicode_bidi)) {
            .embed => .{ .{ if (at == .end) .pdf else if (is_rtl) .rle else .lre, .bn }, 1 },
            .bidi_override => .{ .{ if (at == .end) .pdf else if (is_rtl) .rlo else .lro, .bn }, 1 },
            .isolate => .{ .{ if (at == .end) .pdi else if (is_rtl) .rli else .lri, .bn }, 1 },
            .isolate_override => .{ if (at == .end) .{ .pdf, .pdi } else if (is_rtl) .{ .fsi, .rlo } else .{ .fsi, .lro }, 2 },
            .plaintext => .{ .{ if (at == .end) .pdi else .fsi, .bn }, 1 },
            else => return,
        };
        self.turns = self.turns or is_rtl;
        for (controls[0..count]) |class| try self.say(.{ .class = class }, no_letter);
    }

    const no_letter = std.math.maxInt(u32);

    fn say(self: *TextCollector, character: bidi.Character, letter: u32) Error!void {
        try self.characters.append(self.drawing.allocator, character);
        try self.letter_of.append(self.drawing.allocator, letter);
    }

    /// Gives each letter its level (UAX #9): the text is one paragraph, whose direction is the text element's.
    fn setLevels(self: *TextCollector) Error!void {
        const part = &(if (self.parts.items.len == 0) return else self.parts.items[0]);
        if (!self.turns and !part.rtl) return;
        var scratch: std.heap.ArenaAllocator = .init(self.drawing.allocator);
        defer scratch.deinit();
        const levels = try scratch.allocator().alloc(bidi.Level, self.characters.items.len);
        const base: bidi.Level = if (self.is_plain) bidi.firstStrong(self.characters.items) orelse @intFromBool(part.rtl) else @intFromBool(part.rtl);
        try bidi.resolve(scratch.allocator(), self.characters.items, base, levels);
        for (self.letter_of.items, levels) |letter, its| if (letter < self.letters.items.len) {
            self.letters.items[letter].level = its;
        };
    }

    /// What the attributes of `node` say of its letters (11.2.1, 11.8.2).
    fn read(self: *TextCollector, node: *NodeBase, kind: Kind, part: *svg_text.Part) Error!void {
        const name = self.drawing.reader.viewOf(node).name.local_name;
        if (kind == .span and std.mem.eql(u8, name, "a")) return;
        var around: Drawing.Around = .{ .drawing = self.drawing, .node = node };
        if (std.mem.eql(u8, name, "textPath")) {
            part.on_path = try self.pathOf(node);
        } else {
            part.x = try self.lengths(node, "x", .{ .across = &around });
            part.y = try self.lengths(node, "y", .{ .down = &around });
            part.dx = try self.lengths(node, "dx", .{ .across = &around });
            part.dy = try self.lengths(node, "dy", .{ .down = &around });
            const text = svg_reflection.text(node.instance(), "rotate", .animated) orelse "";
            if (try svg_values.parseList(f32, self.said.allocator(), text, svg_values.numberAt)) |list| {
                const angles = try self.said.allocator().alloc(f64, list.len);
                for (angles, list) |*angle, given| angle.* = given;
                part.rotate = angles;
            }
        }
        const length = (try self.drawing.attribute(node, "textLength", .{ .across = &around })) orelse return;
        // A text as long as nothing would stand on one point; Chrome 160 leaves it as it is.
        if (!(length > 0)) return;
        part.length = length;
        part.stretches = std.mem.eql(u8, svg_reflection.text(node.instance(), "lengthAdjust", .animated) orelse "", "spacingAndGlyphs");
    }

    /// A list of lengths in the units of `node`; none for one that is not there or has an error.
    fn lengths(self: *TextCollector, node: *NodeBase, name: []const u8, whole: Drawing.Whole) Error![]const f64 {
        const arena = self.said.allocator();
        const text = svg_reflection.text(node.instance(), name, .animated) orelse return &.{};
        const list = (try svg_values.parseList(svg_values.Length, arena, text, svg_values.lengthAt)) orelse return &.{};
        const out = try arena.alloc(f64, list.len);
        for (out, list) |*value, length| value.* = if (length.unit == .percentage)
            try whole.get() * length.value / 100
        else
            svg_lengths.toUserUnits64(length, .{ .element = node.instance() });
        return out;
    }

    /// The path of the `textPath` element `node` (11.8.2): its `path` attribute, up to an error in it, or the outline of the shape that its
    /// `href` names, turned as that shape is.
    fn pathOf(self: *TextCollector, node: *NodeBase) Error!svg_text.OnPath {
        const arena = self.said.allocator();
        var path: Path = .{};
        var by_author: ?f64 = null;
        if (svg_reflection.text(node.instance(), "path", .animated)) |data| try canvas_path.buildFromPathData(arena, &path, data);
        if (path.commands.items.len == 0) {
            const target = (try self.drawing.shapeNamedBy(node)) orelse return .{ .path = null };
            var room: Path = .{};
            defer room.deinit(self.drawing.allocator);
            const commands = (try self.drawing.outlineFor(target, &room)) orelse return .{ .path = null };
            try path.appendTransformed(arena, commands, try self.drawing.own(target, self.drawing.kindOf(target)));
            if (svg_reflection.text(target.instance(), "pathLength", .animated)) |said| if (svg_values.parseNumber(said)) |given| {
                by_author = given;
            };
        }
        const way = try arena.create(Way);
        way.* = .{
            .measured = try path_length.Measured.of(arena, path.commands.items),
            .is_reversed = std.mem.eql(u8, svg_reflection.text(node.instance(), "side", .animated) orelse "", "right"),
        };
        const whole = way.measured.total;
        var offset: f64 = 0;
        if (self.drawing.lengthOf(node, "startOffset")) |length| {
            offset = (try self.drawing.attribute(node, "startOffset", .{ .length = whole })) orelse 0;
            // "The author's computation of the total length of the path" scales what is no percentage; 0 scales it infinitely, but for a 0 (9.6.1).
            if (length.unit != .percentage and offset != 0) if (by_author) |given| if (given >= 0) {
                offset = offset * whole / given;
                if (std.math.isNan(offset)) offset = 0;
            };
        }
        return .{ .path = .{ .context = way, .at = &Way.at, .length = whole, .closed = isClosed(path.commands.items) }, .offset = offset };
    }

    /// A path that letters stand on.
    const Way = struct {
        measured: path_length.Measured,
        /// `side="right"`: they go the other way, on its other side.
        is_reversed: bool,

        fn at(context: *const anyopaque, distance: f64) svg_text.Place {
            const self: *const Way = @ptrCast(@alignCast(context));
            const place = self.measured.placeAt(if (self.is_reversed) self.measured.total - distance else distance) orelse return .{};
            return .{ .x = place.point.x, .y = place.point.y, .angle = if (self.is_reversed) place.angle + 180 else place.angle };
        }
    };

    /// "A single closed subpath".
    fn isClosed(commands: []const canvas_path.Command) bool {
        var is_drawn = false;
        var is_closed = false;
        for (commands) |command| switch (command) {
            .move => if (is_drawn and !is_closed) return false,
            .close => is_closed = true,
            else => {
                if (is_closed) return false;
                is_drawn = true;
            },
        };
        return is_drawn and is_closed;
    }

    /// The letters of the Text node `node`, a child of `level`'s.
    fn addText(self: *TextCollector, level: Level, node: *NodeBase) Error!void {
        const allocator = self.drawing.allocator;
        const style = level.held.style;
        const data = character_data.dataOf(node.registeredInstance() orelse return) orelse return;
        // The characters that are left (CSS Text 3 4.1), and where each of their bytes is in the data. There is one line, so that a line break
        // that is preserved is a space, as with `preserve-spaces`, `xml:space="preserve"`.
        var shown: std.ArrayList(u8) = .empty;
        defer shown.deinit(allocator);
        var places: std.ArrayList(u32) = .empty;
        defer places.deinit(allocator);
        const spaces: enum { collapse, keep, discard } = switch (style.keyword(.white_space_collapse)) {
            .preserve, .preserve_spaces, .break_spaces => .keep,
            .discard => .discard,
            else => .collapse,
        };
        for (data, 0..) |byte, at| {
            const is_space = switch (byte) {
                ' ', '\t', '\n', '\r' => true,
                else => false,
            };
            if (is_space and (spaces == .discard or spaces == .collapse and self.after_space)) continue;
            try shown.append(allocator, if (is_space) ' ' else byte);
            try places.append(allocator, @intCast(at));
            self.after_space = is_space and spaces == .collapse;
            self.hangs = self.after_space;
        }
        const text = shown.items;
        if (text.len == 0) return;
        const advances = try allocator.alloc(f64, text.len);
        defer allocator.free(advances);
        var asked = layout_source.textStyle(self.drawing.svg, style);
        const scale = try self.scaleOf(style);
        asked.font_size *= scale;
        asked.letter_spacing *= scale;
        asked.word_spacing *= scale;
        const measured = (try self.measure(level.node, style, &asked, text, advances)) orelse {
            self.hangs = false;
            return;
        };
        const ascent = measured.ascent / scale;
        const descent = measured.descent / scale;
        try self.runs.append(allocator, .{
            .node = node,
            .element = level.node,
            .ascent = ascent,
            .descent = descent,
            .size = level.size,
            .drop = self.dropOf(style, ascent, descent, measured.x_height / scale),
        });
        var at: usize = 0;
        while (at < text.len) {
            var letter: svg_text.Letter = .{ .characters = 0, .advance = advances[at] / scale, .raise = level.raise };
            const start = at;
            var units: u32 = 0;
            var first_character: u21 = 0xFFFD;
            while (at < text.len and (at == start or std.math.isNan(advances[at]))) {
                const length = @min(std.unicode.utf8ByteSequenceLength(text[at]) catch 1, text.len - at);
                const character = std.unicode.utf8Decode(text[at..][0..length]) catch 0xFFFD;
                if (at == start) first_character = character;
                letter.characters += 1;
                units += if (character > 0xFFFF) 2 else 1;
                at += length;
            }
            if (self.mode == .vertical) {
                letter.upright = switch (style.keyword(.text_orientation)) {
                    .upright => true,
                    .sideways => false,
                    else => svg_text.standsUpright(first_character),
                };
                // The next one is as far under it as the letters are high (T1 has no vertical metrics: APPROXIMATION).
                if (letter.upright) letter.advance = level.size + lengthOf(style, .letter_spacing) + if (first_character == ' ' or first_character == 0xA0) lengthOf(style, .word_spacing) else 0;
            }
            self.turns = self.turns or bidi.turns(first_character);
            try self.say(if (self.overrides) .{ .class = if (self.parts.items[0].rtl) .r else .l } else .of(first_character), @intCast(self.letters.items.len));
            try self.letters.append(allocator, letter);
            try self.from.append(allocator, .{ .run = @intCast(self.runs.items.len - 1), .first = places.items[start], .end = places.items[at - 1] + 1 });
            try self.units.append(allocator, self.unit);
            self.unit += units;
        }
    }

    /// platform.measureText of what `text`, in `element`, shows under `text-transform`: `advances` is for the bytes of `text` itself.
    fn measure(self: *TextCollector, element: *NodeBase, style: *const ComputedStyle, asked: *const platform.LayoutStyle, text: []const u8, advances: []f64) Error!?platform.TextMeasure {
        const svg = self.drawing.svg.instance();
        const transform = style.textTransform();
        if (transform.isNone()) return self.drawing.host.measureText(svg, asked, text, advances);
        const allocator = self.drawing.allocator;
        var shown: shown_text.Shown = .{};
        defer shown.deinit(allocator);
        // (Each Text begins a word: APPROXIMATION.)
        try shown.of(allocator, text, transform, @import("selector_matching.zig").languageOf(element), .{});
        const starts = shown.starts.items;
        const theirs = try allocator.alloc(f64, shown.text.items.len);
        defer allocator.free(theirs);
        const measured = self.drawing.host.measureText(svg, asked, shown.text.items, theirs) orelse return null;
        // A letter is as wide as all that is shown for it. One that shows nothing belongs to the one before it (platform.measureText: NaN).
        @memset(advances, std.math.nan(f64));
        var at: usize = 0;
        while (at < text.len) {
            const next = @min(text.len, at + (std.unicode.utf8ByteSequenceLength(text[at]) catch 1));
            for (if (starts.len == 0) theirs[at..next] else theirs[starts[at]..starts[next]]) |width| if (!std.math.isNan(width)) {
                advances[at] = width + if (std.math.isNan(advances[at])) 0 else advances[at];
            };
            at = next;
        }
        return measured;
    }

    /// How much larger than in its own coordinates the text is on the page. Its letters are measured as large as they are there, for a renderer may
    /// have them in whole pixels (Blink's LayoutSVGInlineText::ComputeNewScaledFontForStyle, WebKit's RenderSVGInlineText the same; Gecko's
    /// SVGTextFrame keeps the size between 8 and 200). 1 with `text-rendering: geometricPrecision`, and in a box that a
    /// transform turns around: that has no place on the page yet.
    fn scaleOf(self: *TextCollector, style: *const ComputedStyle) Error!f64 {
        if (self.drawing.finding or style.keyword(.text_rendering) == .geometricprecision) return 1;
        if (self.scale) |known| return known;
        const m = try self.drawing.matrixOf(self.levels.items[0].node, .page);
        const scale = @sqrt((m.a * m.a + m.b * m.b + m.c * m.c + m.d * m.d) / 2);
        self.scale = if (scale > 0 and std.math.isFinite(scale)) scale else 1;
        return self.scale.?;
    }

    /// The way that the lines of a text go (CSS Writing Modes 4 3.1, and the values of SVG 1.1: 11.10.2.3).
    fn modeOf(style: *const ComputedStyle) svg_text.Mode {
        return switch (style.keyword(.writing_mode)) {
            .vertical_rl, .vertical_lr, .tb, .tb_rl => .vertical,
            .sideways_rl => .sideways_right,
            .sideways_lr => .sideways_left,
            else => .horizontal,
        };
    }

    /// How far under the point that `x` and `y` place the alphabetic baseline of a letter is (`dominant-baseline`, or what the element's own
    /// `alignment-baseline` says instead, as in Chrome and WebKit). A font of T1 has no baselines of its own but the alphabetic one: the
    /// others are where all three browsers have them for a font that says nothing of them.
    fn dropOf(self: *const TextCollector, style: *const ComputedStyle, ascent: f64, descent: f64, x_height: f64) f64 {
        const own = style.keyword(.alignment_baseline);
        return switch (if (own == .baseline) style.keyword(.dominant_baseline) else own) {
            .text_before_edge, .text_top => ascent,
            .text_after_edge, .text_bottom, .ideographic => -descent,
            .hanging => ascent * 0.8,
            .mathematical => ascent / 2,
            .middle => x_height / 2,
            .central => (ascent - descent) / 2,
            // "For compatibility" a vertical text of letters that stand upright or may do so stands on its middle.
            .auto => if (self.mode == .vertical and style.keyword(.text_orientation) != .sideways) (ascent - descent) / 2 else 0,
            else => 0,
        };
    }

    /// How far `baseline-shift` raises an element that is in one whose font is `size_around` large (CSS Inline 3 4.2.3): "one fifth", "one
    /// third" of that for `sub` and `super`. The values that ask for the line's box say nothing: there is none.
    fn raiseOf(self: *TextCollector, style: *const ComputedStyle, size_around: f64) Error!f64 {
        const value = style.get(.baseline_shift);
        return switch (value) {
            .keyword => |keyword| switch (keyword) {
                .super => size_around / 3,
                .sub => -size_around / 5,
                else => 0,
            },
            .length => |length| if (length.unit == .percent) length.value / 100 * self.lineHeightOf(style) else length.value,
            else => (try self.drawing.used(value, .{ .length = self.lineHeightOf(style) })) orelse 0,
        };
    }

    fn lineHeightOf(self: *TextCollector, style: *const ComputedStyle) f64 {
        return switch (style.get(.line_height)) {
            .number => |number| number * lengthOf(style, .font_size),
            .length => |length| length.value,
            // `normal`: as high as the font is, without the gap that it wants between two lines.
            else => {
                const asked = layout_source.textStyle(self.drawing.svg, style);
                const measured = self.drawing.host.measureText(self.drawing.svg.instance(), &asked, "", &.{}) orelse return 0;
                return measured.ascent + measured.descent;
            },
        };
    }

    /// A computed length that is one of px.
    fn lengthOf(style: *const ComputedStyle, comptime name: css.properties.Longhand) f64 {
        return switch (style.get(name)) {
            .length => |length| if (length.unit == .px) length.value else 0,
            .number => |number| number,
            else => 0,
        };
    }
};

/// The `use` element that `node` is the instance root of, or null.
fn useOf(node: *const NodeBase) ?*NodeBase {
    const root = node.parent_node orelse return null;
    if (root.node_type == NodeBase.ELEMENT_NODE) return null;
    return instance_bridge.getNodeBase(svg_use_shadow.useHostOfRoot(root) orelse return null);
}
