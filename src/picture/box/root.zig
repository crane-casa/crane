//! What is to be seen of a box, from its style: its shadows, backgrounds, borders and outline, and what is in it as a group is seen through - written into a display list
//! (GitHub #717). (CSS Backgrounds 3, Borders 4, Images 4, UI 4, Filter Effects 1, Compositing 1.)
//!
//! It knows computed styles (src/css) and where a box is, and no document: whose style it is, which element has the background of the page and what picture is behind an
//! address is the caller's to know (src/dom/box_paint.zig; `Pictures`). So it compiles and is tested in seconds, as the other parts of a picture are.
//!
//! All of it is asked for when a picture is made, and nothing is kept.

const std = @import("std");
const css = @import("css");
const dl = @import("display_list");
const shapes = @import("shapes.zig");
const borders = @import("borders.zig");
const backgrounds = @import("backgrounds.zig");
pub const cutsBackground = backgrounds.cutsBackground;
pub const gradients = @import("gradients.zig");
pub const images = @import("images.zig");
pub const effects = @import("effects.zig");
const shadows = @import("shadows.zig");

const Allocator = std.mem.Allocator;
const ComputedStyle = css.computed_style.ComputedStyle;

pub const Error = error{ OutOfMemory, TooLarge };
pub const Box = shapes.Box;
pub const Sides = shapes.Sides;
pub const Pictures = images.Pictures;
pub const Picture = images.Picture;
pub const Image = images.Image;
pub const Natural = images.Image.Natural;
pub const color = @import("colors.zig");
pub const lengths = @import("lengths.zig");
/// What a browser draws where the page leaves the look of a control to it, and before a list item.
pub const controls = @import("controls.zig");
pub const missing = @import("missing.zig");
pub const gap_rules = @import("gap_rules.zig");
/// The strokes of borders, outlines and lines under a text.
pub const lines = @import("lines.zig");

/// The `filter` elements that a style names (Filter Effects 1 5).
pub const Filters = struct {
    context: ?*const anyopaque = null,
    /// What the element behind `reference` does; null: it names none.
    find: *const fn (context: ?*const anyopaque, reference: *const css.style_values.Value, is_tainted: bool, to: *dl.Builder) Error!?dl.Filter,

    pub const none: Filters = .{ .find = noFilter };

    fn noFilter(_: ?*const anyopaque, _: *const css.style_values.Value, _: bool, _: *dl.Builder) Error!?dl.Filter {
        return null;
    }
};

/// The filters of `style`, for who has no box: a canvas's (HTML 4.12.5.1.20), with the `elements` that it names. They are in the list of `to`.
pub fn filtersOf(style: *const ComputedStyle, to: *dl.Builder, scratch: Allocator, elements: Filters) Error!dl.Range {
    const asked: Asked = .{ .style = style, .box = .of(.{}), .to = to, .scratch = scratch, .filters = elements };
    return effects.filtersOf(&asked, style.get(.filter));
}

/// The `mask` elements that a style names (Masking 1 9), of which a layer of a mask can be made.
pub const Masks = struct {
    context: ?*const anyopaque = null,
    /// The element behind an address; null: it is none, and the address may be a picture's.
    find: *const fn (context: ?*const anyopaque, url: *const css.style_values.ResourceUrl) ?Mask,
    /// Draws what is in it, for the box that is asked about.
    draw: *const fn (context: ?*const anyopaque, element: *const anyopaque, to: *dl.Builder) Error!void,

    pub const Mask = struct { element: *const anyopaque, by_alpha: bool };
    pub const none: Masks = .{ .find = noMask, .draw = noContents };

    fn noMask(_: ?*const anyopaque, _: *const css.style_values.ResourceUrl) ?Mask {
        return null;
    }
    fn noContents(_: ?*const anyopaque, _: *const anyopaque, _: *dl.Builder) Error!void {}
};

/// A clip path of which no outline can be made, for a text is in it, say, or another clip path (Masking 1 6): what it draws is what stays.
pub const Cut = struct {
    context: *const anyopaque,
    draw: *const fn (context: *const anyopaque, to: *dl.Builder) Error!void,
};

/// Who asks: for one box, or a piece of it.
pub const Asked = struct {
    style: *const ComputedStyle,
    box: Box,
    to: *dl.Builder,
    /// What the answer needs, and nobody frees by itself.
    scratch: Allocator,
    pictures: Pictures = .none,
    filters: Filters = .none,
    masks: Masks = .none,
    cut: ?Cut = null,
    /// It is a control of a form whose look the page leaves to the browser (`appearance: auto`).
    is_native: bool = false,
    is_disabled: bool = false,
    /// It is the root element's.
    is_root: bool = false,
    /// Its borders are drawn apart (`edge`).
    has_edges: bool = false,
    /// Its outer shadows are drawn apart (`shadow`).
    shadow_apart: bool = false,
    /// Where its borders are not seen: behind a legend.
    gap: dl.Rect = .{},
    /// It is no box, but an element in an SVG drawing.
    is_drawn: bool = false,
    /// The viewport that it is in then, from the origin of its coordinates: what `view-box` names (Masking 1 7.6). That of a box is its border box.
    view_box: ?dl.Rect = null,
    /// How many px of the page one of these is: a box that is zoomed is painted under a scale.
    zoom: f32 = 1,

    /// Outer shadows, backgrounds, inner shadows, borders (CSS Backgrounds 3 7.1, CSS 2.2 E.2). With `background` where it is not painted elsewhere (`canvas`).
    pub fn decorations(self: *const Asked, background: bool) Error!void {
        const is_cut = try self.box.cut(self.to);
        const own = try shapes.Shapes.of(self);
        if (!self.shadow_apart) try shadows.outer(self, &own);
        if (self.is_native and controls.hasOwnFrame(self)) {
            try controls.frame(self, self.is_disabled);
        } else {
            if (background) try backgrounds.box(self, &own);
            try shadows.inner(self, &own);
            if (self.has_edges) {
                if (is_cut) try self.to.pop();
                return;
            }
            const has_gap = self.gap.width > 0;
            if (has_gap) {
                try self.to.beginPath();
                for ([2]dl.Rect{ .of(-1e6, -1e6, 2e6, 2e6), self.gap }) |rect| try borders.addRound(self.to, &.{ .rect = rect });
                try self.to.add(.clip_path, .{ .path = try self.to.endPath(), .rule = .evenodd });
            }
            try borders.box(self, &own);
            if (has_gap) try self.to.pop();
        }
        if (is_cut) try self.to.pop();
    }

    /// Its outer shadows alone.
    pub fn shadow(self: *const Asked) Error!void {
        const is_cut = try self.box.cut(self.to);
        const own = try shapes.Shapes.of(self);
        try shadows.outer(self, &own);
        if (is_cut) try self.to.pop();
    }

    /// Its background alone.
    pub fn ownBackground(self: *const Asked) Error!void {
        const own = try shapes.Shapes.of(self);
        return backgrounds.box(self, &own);
    }

    /// The backgrounds that the letters of the box cut out (`background-clip: text`): two sheets are open then, and on the inner one the letters are to be drawn. No for a box without.
    pub fn throughLetters(self: *const Asked) Error!bool {
        if (!backgrounds.hasLetters(self)) return false;
        try self.to.add(.layer, .{ .bounds = self.box.whole });
        try backgrounds.throughLetters(self);
        try self.to.add(.layer, .{ .bounds = self.box.whole, .mode = .destination_in });
        return true;
    }

    /// One of its borders, in the strip that `box` is.
    pub fn side(self: *const Asked, which: u8) Error!void {
        return borders.strip(self, which);
    }

    /// The lines in the gaps between its items.
    pub fn rules(self: *const Asked, kind: gap_rules.Kind, gaps: []const gap_rules.Gap) Error!void {
        return gap_rules.draw(self, kind, gaps);
    }

    /// The background of the page, on all of `canvas`, placed by the root's box (CSS Backgrounds 3 2.11.1), which `box` is.
    pub fn canvas(self: *const Asked, all: dl.Rect) Error!void {
        return backgrounds.canvas(self, all);
    }

    pub fn outline(self: *const Asked) Error!void {
        return borders.outline(self);
    }

    /// How far from its box something is seen that it throws (`BoxToPaint.Part.reach`), in its own px: its shadows and those of its texts, its outline, and what its filter makes of all that is in it.
    /// Infinite where that is not said by lengths. `is_open`: what stands in it may be larger than it, where its style does not cut that off.
    pub fn farthest(self: *const Asked, is_open: bool) Error!f64 {
        const style = self.style;
        // (What is replaced may be larger than its box where that does not cut it off, and the image of a border, a line under a text and a filter of the page's own may be anywhere.)
        if (is_open and style.keyword(.overflow_x) == .visible or !style.get(.border_image_source).isKeyword(.none) or !style.get(.text_underline_offset).isKeyword(.auto)) return std.math.inf(f64);
        var out: f64 = 0;
        for ([_]css.properties.Longhand{ .box_shadow, .text_shadow }) |longhand| {
            const value = style.get(longhand);
            switch (value) {
                inline .box_shadow, .text_shadow => |own| for (own.items) |*one| {
                    out = @max(out, try self.shadowReach(one));
                },
                else => {},
            }
        }
        if (style.keyword(.outline_style) != .none) out = @max(out, (try lengths.of(self.scratch, style.get(.outline_width), 0) orelse 0) + @max(0, try lengths.of(self.scratch, style.get(.outline_offset), 0) orelse 0));
        out += @max(0, try lengths.of(self.scratch, style.get(._webkit_text_stroke_width), 0) orelse 0);
        const filter = style.get(.filter);
        // (One is made of what the one before it has made.)
        if (filter == .filter) for (filter.filter.items) |*item| {
            if (item.* == .reference) return std.math.inf(f64);
            out += switch (item.function.argument) {
                .shadow => |*one| try self.shadowReach(one),
                .scalar => |length| if (item.function.kind == .blur) 3 * @max(0, try lengths.of(self.scratch, length, 0) orelse 0) else 0,
                else => 0,
            };
        };
        return out;
    }

    /// (Of a `drop-shadow()` the third length is the deviation itself, of the others twice as much: three of them are as far as it is seen.)
    fn shadowReach(self: *const Asked, one: anytype) Error!f64 {
        var numbers: [4]f64 = @splat(0);
        for (one.lengths[0..one.count], numbers[0..one.count]) |length, *to| to.* = try lengths.of(self.scratch, length, 0) orelse 0;
        return @max(@abs(numbers[0]), @abs(numbers[1])) + 3 * @max(0, numbers[2]) + @max(0, numbers[3]);
    }

    /// What stands in a replaced element: `image` in its content box, as `object-fit` and `object-position` have it (Images 3 5.5, 5.6), and what is outside of that is cut off.
    ///
    /// `view`: the part of it that is seen as all of it (`object-view-box`, Images 5 3.1), of its natural size: that part has the place that all of it would have, and what is beside it in the
    /// picture is beside it there.
    ///
    pub fn object(self: *const Asked, image: Image, view: ?dl.Rect, reach: Reach) Error!void {
        const own = try shapes.Shapes.of(self);
        const area = own.content.rect;
        if (area.width <= 0 or area.height <= 0) return;
        const natural = image.natural();
        const place = if (view) |part| all: {
            const at = try self.placeOfObject(area, .{ .width = part.width, .height = part.height, .ratio = part.width / part.height });
            const scale = [2]f32{ at.width / part.width, at.height / part.height };
            break :all dl.Rect{ .x = at.x - part.x * scale[0], .y = at.y - part.y * scale[1], .width = @as(f32, @floatCast(natural.width.?)) * scale[0], .height = @as(f32, @floatCast(natural.height.?)) * scale[1] };
        } else try self.placeOfObject(area, natural);
        const limit = if (reach == .none) own.content else self.clipEdge(&own);
        const cut = limit.rect;
        const is_cut = (reach == .none or self.style.keyword(.overflow_x) != .visible or self.holdsPaint()) and (reach == .beyond or limit.isRound() or place.x < cut.x or place.y < cut.y or place.x + place.width > cut.x + cut.width + 0.01 or place.y + place.height > cut.y + cut.height + 0.01);
        if (is_cut) try limit.clip(self.to);
        // (A drawing is on whole pixels, as a picture of pixels is: an icon on a line of text is sharp then.)
        // (What is of the page is on them already, and would be drawn narrower here than it is there.)
        const snap = if (image == .picture and image.picture.what == .drawing and reach != .beyond) shapes.toPixels(place, self.zoom) else null;
        if (snap) |matrix| try self.to.add(.transform, matrix);
        try image.draw(self, place);
        if (snap != null) try self.to.pop();
        if (is_cut) try self.to.pop();
    }

    /// What is cut off of the picture in a replaced element.
    pub const Reach = enum {
        /// All that is outside of its content box.
        none,
        /// That, where `overflow` says so, which is `clip` in the browser's own rules for such elements (CSS Overflow 4 3.1), or paint containment.
        by_style,
        /// The same of a picture that has more to show than what is in its size: the one of a captured element, whose shadow reaches out of that (CSS View Transitions 1 7.7).
        beyond,
    };

    /// The "overflow clip edge" of a replaced element (CSS Overflow 4 3.2): with `overflow: clip` and with paint containment that of `overflow-clip-margin`, which is the one of the content box in the
    /// browser's own rules; with any other value the content box, and nothing beyond it.
    fn clipEdge(self: *const Asked, own: *const shapes.Shapes) shapes.Edge {
        const overflow = self.style.keyword(.overflow_x);
        const says = self.style.get(.overflow_clip_margin);
        if (overflow != .clip and overflow != .visible or says != .box_numeric) return own.content;
        const limit = switch (says.box_numeric.kind) {
            .clip_content => own.content,
            .clip_border => own.border,
            .clip_padding, .max_lines_auto => own.padding,
        };
        const by = says.box_numeric.number;
        return if (by == .literal and by.literal.unit == .px) shapes.around(limit, by.literal.value) else limit;
    }

    /// Nothing of what is in the box is seen outside of it (CSS Contain 2 3.4).
    fn holdsPaint(self: *const Asked) bool {
        const contain = self.style.get(.contain);
        return contain == .containment and contain.containment.paint;
    }

    /// Where in `area` something of such a size is.
    pub fn placeOfObject(self: *const Asked, area: dl.Rect, natural: Natural) Error!dl.Rect {
        const all = [2]f64{ area.width, area.height };
        const fit = self.style.keyword(.object_fit);
        const as_is = images.sizeOf(natural, null, null, all);
        const contained = if (images.ratioOf(natural)) |ratio| images.fitted(ratio, all, .contain) else all;
        const size: [2]f64 = switch (fit) {
            .contain => contained,
            .cover => if (images.ratioOf(natural)) |ratio| images.fitted(ratio, all, .cover) else all,
            .none => as_is,
            .scale_down => if (as_is[0] <= contained[0]) as_is else contained,
            else => all,
        };
        var at = [2]f64{ (all[0] - size[0]) / 2, (all[1] - size[1]) / 2 };
        const position = self.style.get(.object_position);
        if (position == .image_position and position.image_position.data == .computed) for (&at, &position.image_position.data.computed, 0..) |*to, *offset, axis| {
            to.* = try gradients.offsetOf(self, offset, all[axis] - size[axis]);
        };
        return .{ .x = @floatCast(area.x + at[0]), .y = @floatCast(area.y + at[1]), .width = @floatCast(size[0]), .height = @floatCast(size[1]) };
    }

    /// The edge that is so far inside of the border box, with its round corners.
    pub fn edge(self: *const Asked, by: *const Sides) Error!shapes.Edge {
        return shapes.within((try shapes.Shapes.of(self)).border, by.*);
    }

    /// What all that is in the box's stacking context is seen through: how many commands it opened. A clip path is the caller's.
    pub fn group(self: *const Asked) Error!u32 {
        return effects.open(self);
    }

    /// Before those are closed: what a clip path and a mask leave.
    pub fn endGroup(self: *const Asked) Error!void {
        for (0..try effects.close(self, false)) |_| try self.to.pop();
    }

    /// The same of a box in pieces: how many sheets are open for the masks of the pieces.
    pub fn endGroupOfPieces(self: *const Asked) Error!u32 {
        return effects.close(self, true);
    }

    /// The mask of this piece, on a sheet of its own.
    pub fn maskPiece(self: *const Asked) Error!void {
        try self.to.add(.layer, .{ .bounds = .of(-1e6, -1e6, 2e6, 2e6) });
        const is_cut = try self.box.cut(self.to);
        try backgrounds.mask(self);
        if (is_cut) try self.to.pop();
        try self.to.pop();
    }
};

test {
    _ = @import("box_test.zig");
}
