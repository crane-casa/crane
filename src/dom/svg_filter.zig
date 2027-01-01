//! A `filter` element as the steps that a display list has (Filter Effects 1 8, 9; GitHub #717): which primitive takes what of the ones before it, in which rectangle, with what numbers.
//! What each of them does to pixels is the raster's to know.

const std = @import("std");
const box_paint = @import("box_paint.zig");
const box_picture = @import("box_picture");
const css = @import("css");
const element_data = @import("element_data.zig");
const enumerations = @import("svg_enumerations.zig");
const layout_source = @import("layout_source.zig");
const platform = @import("platform");
const reflection = @import("svg_reflection.zig");
const style_engine = @import("style/engine.zig");
const svg_geometry = @import("svg_geometry.zig");
const svg_use_shadow = @import("svg_use_shadow.zig");
const svg_lengths = @import("svg_lengths.zig");
const svg_values = @import("svg_values.zig");
const NodeBase = @import("node_base.zig").NodeBase;

const Allocator = std.mem.Allocator;
const Drawing = svg_geometry.Drawing;
const Rect = svg_geometry.Rect;
const dl = platform.display_list;
const Step = dl.FilterStep;

pub const Error = box_paint.Error;

/// A list has no more steps in one filter than that. (Every browser has a limit of its own: Chrome 200, by the memory that they would take.)
const most_steps = 256;

pub const PaintOf = enum { fill, stroke };

/// What a filter is of.
pub const Filtered = struct {
    /// Whose styles the primitives have. `page`: as script reads them, for a canvas.
    styles: union(enum) { drawing: *Drawing, source: *layout_source.Source, page },
    /// Its bounding box, or its border box, in the coordinates of the list.
    box: Rect,
    /// Where 0, 0 of its own coordinates is in those: the corner of a CSS box.
    origin: [2]f64 = .{ 0, 0 },
    /// Of what a percentage is, across and down.
    viewport: [2]f64,
    to: *dl.Builder,
    scratch: Allocator,
    picturing: ?*box_paint.Picturing,
    /// Who has the letters of a picture that is a drawing.
    writer: ?*const platform.LetterWriter = null,
    /// Who draws an element of the document (9.15); where nobody does, an feImage of one has nothing.
    elements: ?Elements = null,
    /// Who knows what it is filled and stroked with (9.2, `FillPaint` and `StrokePaint`): a canvas's context. Where nobody does these are names that nothing has.
    ///
    /// DEPARTURE (docs/deviations.md): so they are of an SVG element, as in Chrome 160 and in Safari 27.3; Firefox 162 has its paints.
    paints: ?Paints = null,
    /// Set where a primitive has the colour of the text around it, which may be a link's that somebody has followed (15.1).
    is_tainted: ?*bool = null,
    /// What the filter is of has such a colour itself, by what is before it in the element's list, or something else in it that nobody may read.
    source_is_tainted: bool = false,

    /// `draw` puts `node` on `to`, its coordinates those of a drawing's.
    pub const Elements = struct { context: *const anyopaque, draw: *const fn (context: *const anyopaque, node: *NodeBase, to: *dl.Builder) Error!void };

    /// `of` is a paint of `to`, in the coordinates of the list; null: nothing is painted.
    pub const Paints = struct { context: *const anyopaque, of: *const fn (context: *const anyopaque, which: PaintOf, to: *dl.Builder) Error!?dl.Paint };

    fn styleOf(self: *const Filtered, node: *NodeBase) Error!?style_engine.HeldStyle {
        return switch (self.styles) {
            .drawing => |drawing| drawing.styleOf(node),
            .source => |source| source.readStyleOf(node.registeredInstance() orelse return null, null),
            // held-style: it is what the caller asks for, and releases
            .page => style_engine.computedStyle(node.registeredInstance() orelse return null, null),
        };
    }
};

/// A filter and those that its `href` names, one after the other: what it does not say itself it has from the next one, and its primitives where it has none (SVG 1.1 15.4). Filter Effects 1 has no
/// `href`; Chrome 160 and Safari 27.3 go by it still, and Firefox 162 does not: WPT svg/linking/reftests/href-filter-element.html.
const Templates = struct {
    all: [8]*NodeBase,
    count: usize = 0,

    fn of(scratch: Allocator, filter: *NodeBase) Error!Templates {
        var out: Templates = .{ .all = undefined };
        var at: ?*NodeBase = filter;
        while (at) |one| {
            const data = element_data.ofNode(one) orelse break;
            if (out.count == out.all.len or !data.name.is(.svg, "filter") or std.mem.indexOfScalar(*NodeBase, out.all[0..out.count], one) != null) break;
            out.all[out.count] = one;
            out.count += 1;
            at = try svg_use_shadow.targetInDocument(scratch, one.instance());
        }
        return out;
    }

    /// Who says `name`, or the first.
    fn saying(self: *const Templates, name: []const u8) *NodeBase {
        for (self.all[0..self.count]) |one| if (reflection.text(one.instance(), name, .animated) != null) return one;
        return self.all[0];
    }

    fn withPrimitives(self: *const Templates) *NodeBase {
        for (self.all[0..self.count]) |one| {
            var child = one.firstChild();
            while (child) |own| : (child = own.next_sibling) if (primitiveOf(own) != null) return one;
        }
        return self.all[0];
    }
};

fn primitiveOf(node: *NodeBase) ?Primitive {
    const name = (element_data.ofNode(node) orelse return null).name;
    return if (name.namespace == .svg) primitives.get(name.local_name) else null;
}

/// What `of` is seen through where its style names `filter`.
pub fn make(of: *const Filtered, filter: *NodeBase) Error!dl.Filter {
    const all: Templates = try .of(of.scratch, filter);
    var maker: Maker = .{
        .of = of,
        .region = undefined,
        .by_box = enumerations.valueOf(&enumerations.primitive_units, reflection.text(all.saying("primitiveUnits").instance(), "primitiveUnits", .animated)) == by_the_box,
    };
    const filter_by_box = enumerations.valueOf(&enumerations.filter_units, reflection.text(all.saying("filterUnits").instance(), "filterUnits", .animated)) == by_the_box;
    const own = reflection.lengths_of;
    maker.region = maker.placed(.{
        maker.lengthOf(all.saying("x"), &own.region_x, filter_by_box),
        maker.lengthOf(all.saying("y"), &own.region_y, filter_by_box),
        maker.lengthOf(all.saying("width"), &own.region_width, filter_by_box),
        maker.lengthOf(all.saying("height"), &own.region_height, filter_by_box),
    }, filter_by_box);
    // 8.1: "A negative or zero value disables the effect of the given filter": nothing is seen of what it is of.
    if (maker.region.width > 0 and maker.region.height > 0) {
        var child = all.withPrimitives().firstChild();
        while (child) |one| : (child = one.next_sibling) {
            const primitive = primitiveOf(one) orelse continue;
            if (maker.steps.items.len >= most_steps) break;
            try maker.add(one, primitive);
        }
    }
    // (One without a primitive leaves nothing, too.)
    if (maker.steps.items.len == 0) _ = try maker.step(.{ .op = .flood, .region = listed(maker.region) });
    var out: dl.Filter = .{ .kind = .steps };
    out.numbers[0..4].* = .{ number(maker.region.x), number(maker.region.y), number(@max(0, maker.region.width)), number(@max(0, maker.region.height)) };
    out.steps = try of.to.stepsOf(maker.steps.items);
    return out;
}

const by_the_box = 2;

const Primitive = enum { blend, color_matrix, component_transfer, composite, convolve_matrix, diffuse_lighting, displacement_map, drop_shadow, flood, gaussian_blur, image, merge, morphology, offset, specular_lighting, tile, turbulence };

const primitives = std.StaticStringMap(Primitive).initComptime(.{
    .{ "feBlend", .blend },
    .{ "feColorMatrix", .color_matrix },
    .{ "feComponentTransfer", .component_transfer },
    .{ "feComposite", .composite },
    .{ "feConvolveMatrix", .convolve_matrix },
    .{ "feDiffuseLighting", .diffuse_lighting },
    .{ "feDisplacementMap", .displacement_map },
    .{ "feDropShadow", .drop_shadow },
    .{ "feFlood", .flood },
    .{ "feGaussianBlur", .gaussian_blur },
    .{ "feImage", .image },
    .{ "feMerge", .merge },
    .{ "feMorphology", .morphology },
    .{ "feOffset", .offset },
    .{ "feSpecularLighting", .specular_lighting },
    .{ "feTile", .tile },
    .{ "feTurbulence", .turbulence },
});

/// What a primitive made: the last of its steps, and the rectangle that it has.
const Result = struct { name: []const u8, step: i32, area: Rect, is_tainted: bool = false };

const Maker = struct {
    of: *const Filtered,
    region: Rect,
    /// `primitiveUnits="objectBoundingBox"`.
    by_box: bool,
    steps: std.ArrayList(Step) = .empty,
    results: std.ArrayList(Result) = .empty,
    /// The steps that have the two paints, once something has asked for them.
    paints: [2]?i32 = @splat(null),

    fn step(self: *Maker, one: Step) Allocator.Error!i32 {
        try self.steps.append(self.of.scratch, one);
        return @intCast(self.steps.items.len - 1);
    }

    fn lengthOf(self: *const Maker, node: *NodeBase, descriptor: *const reflection.LengthAttribute, by_box: bool) f64 {
        const length = reflection.length(node.instance(), descriptor, .animated);
        // (Of the box a length is so many times its size as it has px: `1em` too.)
        if (by_box and length.unit != .percentage and length.unit != .number) return svg_lengths.toUserUnits64(length, .{ .element = node.instance() });
        if (length.unit == .percentage) return length.value / 100 * (if (by_box) 1 else switch (descriptor.direction) {
            .horizontal => self.of.viewport[0],
            else => self.of.viewport[1],
        });
        return if (by_box) length.value else svg_lengths.toUserUnits64(length, .{ .element = node.instance() });
    }

    /// A rectangle in the coordinates of the list.
    fn placed(self: *const Maker, four: [4]f64, by_box: bool) Rect {
        const box = &self.of.box;
        if (by_box) return .{ .x = box.x + four[0] * box.width, .y = box.y + four[1] * box.height, .width = four[2] * box.width, .height = four[3] * box.height };
        return .{ .x = self.of.origin[0] + four[0], .y = self.of.origin[1] + four[1], .width = four[2], .height = four[3] };
    }

    /// 9.3: what `in` names. "If no value is provided and this is the first filter primitive, then this filter primitive will use SourceGraphic as its input. If no value is provided and this is a subsequent filter primitive, then this filter
    /// primitive will use the result from the previous filter primitive as its input." So does a name that nothing has.
    fn input(self: *Maker, node: *NodeBase, attribute: []const u8) Error!Result {
        const text = std.mem.trim(u8, reflection.text(node.instance(), attribute, .animated) orelse "", " \t\n\r\x0c");
        const all = self.results.items;
        if (text.len != 0) {
            if (standard.get(text)) |its| return .{ .name = text, .step = its, .area = self.region, .is_tainted = self.of.source_is_tainted };
            if (self.of.paints != null) if (painted.get(text)) |which| return .{ .name = text, .step = try self.paintedWith(which), .area = self.region, .is_tainted = self.of.source_is_tainted };
            var i = all.len;
            while (i > 0) {
                i -= 1;
                if (std.mem.eql(u8, all[i].name, text)) return all[i];
            }
        }
        return if (all.len == 0) .{ .name = "", .step = Step.from_source, .area = self.region, .is_tainted = self.of.source_is_tainted } else all[all.len - 1];
    }

    const standard = std.StaticStringMap(i32).initComptime(.{
        .{ "SourceGraphic", Step.from_source },
        .{ "SourceAlpha", Step.from_alpha },
        // (What is behind it no browser gives.)
        .{ "BackgroundImage", Step.from_nothing },
        .{ "BackgroundAlpha", Step.from_nothing },
    });

    const painted = std.StaticStringMap(PaintOf).initComptime(.{ .{ "FillPaint", .fill }, .{ "StrokePaint", .stroke } });

    /// "The FillPaint image has conceptually infinite extent": all of the filter's rectangle, with that paint. The step is made once.
    ///
    /// So Chrome 160 and Firefox 162 have a canvas's; Safari 27.3 has no such filter there.
    fn paintedWith(self: *Maker, which: PaintOf) Error!i32 {
        const known = &self.paints[@backingInt(which)];
        if (known.*) |at| return at;
        const list = self.of.to;
        const paints = self.of.paints.?;
        var one: Step = .{ .op = .flood, .region = listed(self.region) };
        known.* = if (try paints.of(paints.context, which, list)) |paint| made: {
            if (paint.kind == .color) {
                one.numbers[0..4].* = .{ paint.color.red, paint.color.green, paint.color.blue, paint.color.alpha };
            } else {
                try list.beginPattern();
                try list.add(.fill_rect, .{ .rect = one.region, .paint = paint });
                self.drawnAs(try list.endPattern(.{ .tile = one.region }, 1), &one);
            }
            break :made try self.step(one);
        } else Step.from_nothing;
        return known.*.?;
    }

    /// 9.4, the rectangle of a primitive: "If x or y is not specified, the effect is as if a value of 0% were specified", of the union of what it takes, or of all where it takes what is given, or nothing.
    fn areaOf(self: *const Maker, node: *NodeBase, taken: []const Result) Rect {
        const element = node.instance();
        var out = self.region;
        for (taken, 0..) |*one, i| {
            if (one.step < 0) {
                out = self.region;
                break;
            }
            out = if (i == 0) one.area else both(&out, &one.area);
        }
        const own = reflection.lengths_of;
        const given = [_]*const reflection.LengthAttribute{ &own.primitive_x, &own.primitive_y, &own.primitive_width, &own.primitive_height };
        var four: [4]f64 = undefined;
        for (&four, given) |*to, descriptor| to.* = self.lengthOf(node, descriptor, self.by_box);
        const said = self.placed(four, self.by_box);
        // (What stands on its left edge keeps its right one where only that is said.)
        if (isSaid(element, "x")) out.x = said.x;
        if (isSaid(element, "y")) out.y = said.y;
        if (isSaid(element, "width")) out.width = said.width;
        if (isSaid(element, "height")) out.height = said.height;
        out.width = @max(0, out.width);
        out.height = @max(0, out.height);
        return out;
    }

    fn isSaid(element: anytype, name: []const u8) bool {
        return svg_values.parseLength(reflection.text(element, name, .animated) orelse return false) != null;
    }

    /// A length across, and one down, in `primitiveUnits`.
    fn across(self: *const Maker, n: f32) f32 {
        return if (self.by_box) number(n * self.of.box.width) else n;
    }

    fn down(self: *const Maker, n: f32) f32 {
        return if (self.by_box) number(n * self.of.box.height) else n;
    }

    /// One that has no direction: "sqrt((actual-width)**2 + (actual-height)**2)/sqrt(2)".
    fn along(self: *const Maker, n: f32) f32 {
        return if (self.by_box) number(n * std.math.hypot(self.of.box.width, self.of.box.height) / std.math.sqrt2) else n;
    }

    fn add(self: *Maker, node: *NodeBase, primitive: Primitive) Error!void {
        const element = node.instance();
        const held = (try self.of.styleOf(node)) orelse return;
        defer held.release();
        const light: dl.Light = if (held.style.keyword(.color_interpolation_filters) == .srgb) .srgb else .linear;
        // 15.1, the "tainted flag of a filter primitive": "the primitive's color is currentcolor", or that of one of those that it takes.
        var is_tainted = switch (primitive) {
            .flood, .drop_shadow => isOfText(held.style.get(.flood_color)),
            .diffuse_lighting, .specular_lighting => isOfText(held.style.get(.lighting_color)),
            else => false,
        };
        if (is_tainted) if (self.of.is_tainted) |to| {
            to.* = true;
        };
        const in = try self.input(node, "in");
        var one: Step = .{ .op = .flood, .in = in.step, .region = undefined, .light = light };
        const n = &one.numbers;
        var room: [2]Result = .{ in, in };
        var taken: []const Result = room[0..1];
        switch (primitive) {
            .blend => {
                const in2 = try self.input(node, "in2");
                room[1] = in2;
                taken = &room;
                one.op = .blend;
                one.in2 = in2.step;
                one.mode = blend_modes[enumerations.valueOf(&enumerations.fe_blend_mode, reflection.text(element, "mode", .animated)) - 1];
            },
            .color_matrix => {
                one.op = .color_matrix;
                n.* = try self.matrixOf(node);
            },
            .component_transfer => {
                one.op = .transfer;
                one.more = try self.functionsOf(node);
            },
            .composite => {
                const in2 = try self.input(node, "in2");
                room[1] = in2;
                taken = &room;
                one.in2 = in2.step;
                one.op = .blend;
                switch (enumerations.valueOf(&enumerations.fe_composite_operator, reflection.text(element, "operator", .animated))) {
                    2 => one.mode = .source_in,
                    3 => one.mode = .source_out,
                    4 => one.mode = .source_atop,
                    5 => one.mode = .xor,
                    6 => {
                        one.op = .arithmetic;
                        inline for (.{ "k1", "k2", "k3", "k4" }, 0..) |name, i| n[i] = reflection.number(element, &@field(reflection.fe_composite, name), .animated);
                    },
                    7 => one.mode = .plus_lighter,
                    else => {},
                }
            },
            .convolve_matrix => if (try self.kernelOf(node, n)) |kernel| {
                one.op = .convolve;
                one.more = kernel;
            } else {
                // (One that is wrong is as if it were not there.)
                one.op = .offset;
            },
            .diffuse_lighting, .specular_lighting => {
                const is_specular = primitive == .specular_lighting;
                one.op = .lighting;
                n[0] = if (is_specular) 1 else 0;
                n[1] = reflection.number(element, &reflection.lighting.surface_scale, .animated);
                n[2] = @max(0, reflection.number(element, if (is_specular) &reflection.lighting.specular_constant else &reflection.lighting.diffuse_constant, .animated));
                n[3] = std.math.clamp(reflection.number(element, &reflection.lighting.specular_exponent, .animated), 1, 128);
                const color = box_picture.color.used(held.style, .lighting_color);
                n[13..16].* = .{ color.red, color.green, color.blue };
                if (!self.lightOf(node, n)) {
                    n.* = @splat(0);
                    one.op = .flood;
                }
            },
            .displacement_map => {
                const in2 = try self.input(node, "in2");
                room[1] = in2;
                taken = &room;
                one.in2 = in2.step;
                // "If in2 references a tainted input, then the filter must act as a pass through filter": what somebody has visited could be told from where the pixels go.
                one.op = if (in2.is_tainted) .offset else .displacement;
                if (!in2.is_tainted) n[0] = self.along(reflection.number(element, &reflection.fe_displacement_map_scale, .animated));
                if (!in2.is_tainted) for ([_][]const u8{ "xChannelSelector", "yChannelSelector" }, n[1..3]) |name, *to| {
                    to.* = @floatFromInt(enumerations.valueOf(&enumerations.fe_channel_selector, reflection.text(element, name, .animated)) - 1);
                };
            },
            .drop_shadow => {
                // 9.12: a blur of its alpha, moved, in the colour, and what throws it on that.
                const own = reflection.fe_drop_shadow;
                const all = listed(self.region);
                const color = try self.floodOf(&held);
                var shadow: Step = .{ .op = .color_matrix, .in = in.step, .region = all };
                shadow.numbers = .{ 0, 0, 0, 0, color.red, 0, 0, 0, 0, color.green, 0, 0, 0, 0, color.blue, 0, 0, 0, color.alpha, 0 };
                var at = try self.step(shadow);
                at = try self.step(.{ .op = .blur, .in = at, .region = all, .numbers = two(self.across(@max(0, reflection.number(element, &own.std_deviation_x, .animated))), self.down(@max(0, reflection.number(element, &own.std_deviation_y, .animated)))) });
                at = try self.step(.{ .op = .offset, .in = at, .region = all, .numbers = two(self.across(reflection.number(element, &own.dx, .animated)), self.down(reflection.number(element, &own.dy, .animated))) });
                one.op = .blend;
                one.in2 = at;
            },
            .flood => {
                taken = &.{};
                const color = try self.floodOf(&held);
                n[0..4].* = .{ color.red, color.green, color.blue, color.alpha };
            },
            .gaussian_blur => {
                one.op = .blur;
                const own = reflection.fe_gaussian_blur;
                n[0] = self.across(@max(0, reflection.number(element, &own.std_deviation_x, .animated)));
                n[1] = self.down(@max(0, reflection.number(element, &own.std_deviation_y, .animated)));
            },
            .image => {
                taken = &.{};
                const area = self.areaOf(node, taken);
                try self.pictureOf(node, &area, &one);
            },
            .merge => {
                var all: std.ArrayList(Result) = .empty;
                var child = node.firstChild();
                while (child) |layer| : (child = layer.next_sibling) {
                    const name = (element_data.ofNode(layer) orelse continue).name;
                    if (name.is(.svg, "feMergeNode")) try all.append(self.of.scratch, try self.input(layer, "in"));
                }
                taken = all.items;
                if (taken.len > most_steps) taken = taken[0..most_steps];
                if (taken.len != 0) {
                    const area = listed(self.areaOf(node, taken));
                    var under: i32 = Step.from_nothing;
                    for (taken[0 .. taken.len - 1]) |*layer| under = try self.step(.{ .op = .blend, .in = layer.step, .in2 = under, .region = area, .light = light });
                    one.op = .blend;
                    one.in = taken[taken.len - 1].step;
                    one.in2 = under;
                }
            },
            .morphology => {
                one.op = .morphology;
                n[0] = self.across(@max(0, reflection.number(element, &reflection.fe_morphology.radius_x, .animated)));
                n[1] = self.down(@max(0, reflection.number(element, &reflection.fe_morphology.radius_y, .animated)));
                n[2] = if (enumerations.valueOf(&enumerations.fe_morphology_operator, reflection.text(element, "operator", .animated)) == 2) 1 else 0;
            },
            .offset => {
                one.op = .offset;
                n[0] = self.across(reflection.number(element, &reflection.fe_offset.dx, .animated));
                n[1] = self.down(reflection.number(element, &reflection.fe_offset.dy, .animated));
            },
            .tile => {
                // (It has all of the filter's rectangle, and not that of what it repeats.)
                taken = &.{};
                one.op = .tile;
                const tile = listed(in.area);
                n[0..4].* = .{ tile.x, tile.y, tile.width, tile.height };
            },
            .turbulence => {
                taken = &.{};
                one.op = .turbulence;
                const own = reflection.fe_turbulence;
                n[0] = @max(0, reflection.number(element, &own.base_frequency_x, .animated));
                n[1] = @max(0, reflection.number(element, &own.base_frequency_y, .animated));
                n[2] = @floatFromInt(std.math.clamp(reflection.integer(element, &own.num_octaves, .animated), 0, 24));
                n[3] = reflection.number(element, &own.seed, .animated);
                n[4] = if (enumerations.valueOf(&enumerations.fe_turbulence_type, reflection.text(element, "type", .animated)) == 1) 1 else 0;
                n[5] = if (enumerations.valueOf(&enumerations.fe_turbulence_stitch_tiles, reflection.text(element, "stitchTiles", .animated)) == 1) 1 else 0;
            },
        }
        const area = self.areaOf(node, taken);
        one.region = listed(area);
        for (taken) |*its| is_tainted = is_tainted or its.is_tainted;
        if (primitive == .tile) is_tainted = in.is_tainted;
        const at = try self.step(one);
        try self.results.append(self.of.scratch, .{ .name = std.mem.trim(u8, reflection.text(element, "result", .animated) orelse "", " \t\n\r\x0c"), .step = at, .area = area, .is_tainted = is_tainted });
    }

    const blend_modes = [_]dl.Mode{ .normal, .multiply, .screen, .darken, .lighten, .overlay, .color_dodge, .color_burn, .hard_light, .soft_light, .difference, .exclusion, .hue, .saturation, .color, .luminosity };

    fn isOfText(color: css.style_values.Value) bool {
        return color == .color and color.color.containsCurrentColor();
    }

    fn floodOf(self: *const Maker, held: *const style_engine.HeldStyle) Error!dl.Color {
        const color = box_picture.color.used(held.style, .flood_color);
        const opacity = try box_picture.lengths.number(self.of.scratch, held.style.get(.flood_opacity)) orelse 1;
        return color.withAlpha(color.alpha * @as(f32, @floatCast(std.math.clamp(opacity, 0, 1))));
    }

    fn numbersOf(self: *const Maker, node: *NodeBase, name: []const u8) Allocator.Error!?[]const f32 {
        const text = reflection.text(node.instance(), name, .animated) orelse return null;
        return svg_values.parseList(f32, self.of.scratch, text, svg_values.numberAt);
    }

    /// 9.6.
    fn matrixOf(self: *const Maker, node: *NodeBase) Allocator.Error![20]f32 {
        const as_it_is: [20]f32 = .{ 1, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 1, 0 };
        const values = try self.numbersOf(node, "values");
        switch (enumerations.valueOf(&enumerations.fe_color_matrix_type, reflection.text(node.instance(), "type", .animated))) {
            2 => {
                const all = values orelse return as_it_is;
                return if (all.len == 1) box_picture.effects.saturated(@max(0, all[0])) else as_it_is;
            },
            3 => {
                const all = values orelse return as_it_is;
                return if (all.len == 1) box_picture.effects.turned(all[0]) else as_it_is;
            },
            4 => return .{ 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0.2125, 0.7154, 0.0721, 0, 0 },
            else => {
                const all = values orelse return as_it_is;
                return if (all.len == 20) all[0..20].* else as_it_is;
            },
        }
    }

    /// 9.7: "If more than one transfer function of the same kind is specified, the last occurrence is to be used."
    fn functionsOf(self: *const Maker, node: *NodeBase) Error!dl.Range {
        const names = [4][]const u8{ "feFuncR", "feFuncG", "feFuncB", "feFuncA" };
        var last: [4]?*NodeBase = @splat(null);
        var child = node.firstChild();
        while (child) |one| : (child = one.next_sibling) {
            const name = (element_data.ofNode(one) orelse continue).name;
            for (names, &last) |its, *to| if (name.is(.svg, its)) {
                to.* = one;
            };
        }
        var out: std.ArrayList(f32) = .empty;
        const own = reflection.transfer_function;
        for (last) |found| {
            const function = found orelse {
                try out.appendSlice(self.of.scratch, &.{ 0, 0 });
                continue;
            };
            const element = function.instance();
            switch (enumerations.valueOf(&enumerations.fe_component_transfer_type, reflection.text(element, "type", .animated))) {
                2, 3 => |kind| {
                    const all = try self.numbersOf(function, "tableValues") orelse &.{};
                    const some = all[0..@min(all.len, 4096)];
                    try out.appendSlice(self.of.scratch, &.{ if (some.len == 0) 0 else @floatFromInt(kind - 1), @floatFromInt(some.len) });
                    try out.appendSlice(self.of.scratch, some);
                },
                4 => try out.appendSlice(self.of.scratch, &.{ 3, 2, reflection.number(element, &own.slope, .animated), reflection.number(element, &own.intercept, .animated) }),
                5 => try out.appendSlice(self.of.scratch, &.{ 4, 3, reflection.number(element, &own.amplitude, .animated), reflection.number(element, &own.exponent, .animated), reflection.number(element, &own.offset, .animated) }),
                else => try out.appendSlice(self.of.scratch, &.{ 0, 0 }),
            }
        }
        return self.of.to.numbersOf(out.items);
    }

    /// 9.9; null for one that is no kernel.
    fn kernelOf(self: *const Maker, node: *NodeBase, n: *[20]f32) Error!?dl.Range {
        const own = reflection.fe_convolve_matrix;
        const element = node.instance();
        const columns = reflection.integer(element, &own.order_x, .animated);
        const rows = reflection.integer(element, &own.order_y, .animated);
        if (columns < 1 or rows < 1 or columns > 64 or rows > 64) return null;
        const kernel = try self.numbersOf(node, "kernelMatrix") orelse return null;
        if (kernel.len != @as(usize, @intCast(columns)) * @as(usize, @intCast(rows))) return null;
        // "The default value is the sum of all values in kernelMatrix, with the exception that if the sum is zero, then the divisor is set to 1."
        var divisor = if (reflection.text(element, "divisor", .animated) != null) reflection.number(element, &own.divisor, .animated) else 0;
        if (divisor == 0) for (kernel) |weight| {
            divisor += weight;
        };
        if (divisor == 0) divisor = 1;
        const column = if (reflection.text(element, "targetX", .animated) != null) reflection.integer(element, &own.target_x, .animated) else @divFloor(columns, 2);
        const row = if (reflection.text(element, "targetY", .animated) != null) reflection.integer(element, &own.target_y, .animated) else @divFloor(rows, 2);
        if (column < 0 or column >= columns or row < 0 or row >= rows) return null;
        n[0..8].* = .{
            @floatFromInt(columns),
            @floatFromInt(rows),
            @floatFromInt(column),
            @floatFromInt(row),
            divisor,
            reflection.number(element, &own.bias, .animated),
            if (reflection.boolean(element, &own.preserve_alpha, .animated)) 1 else 0,
            @floatFromInt(enumerations.valueOf(&enumerations.fe_convolve_matrix_edge_mode, reflection.text(element, "edgeMode", .animated)) - 1),
        };
        return try self.of.to.numbersOf(kernel);
    }

    /// 9.10's light source: the first of its children that is one. No for none: there is no light then.
    fn lightOf(self: *const Maker, node: *NodeBase, n: *[20]f32) bool {
        const own = reflection.light_source;
        var child = node.firstChild();
        while (child) |one| : (child = one.next_sibling) {
            const name = (element_data.ofNode(one) orelse continue).name;
            const element = one.instance();
            if (name.is(.svg, "feDistantLight")) {
                const azimuth = std.math.degreesToRadians(reflection.number(element, &reflection.fe_distant_light.azimuth, .animated));
                const elevation = std.math.degreesToRadians(reflection.number(element, &reflection.fe_distant_light.elevation, .animated));
                n[5..8].* = .{ @cos(azimuth) * @cos(elevation), @sin(azimuth) * @cos(elevation), @sin(elevation) };
                return true;
            }
            const is_spot = name.is(.svg, "feSpotLight");
            if (!is_spot and !name.is(.svg, "fePointLight")) continue;
            n[4] = if (is_spot) 2 else 1;
            n[5..8].* = self.pointOf(element, &.{ &own.x, &own.y, &own.z });
            if (is_spot) {
                n[8..11].* = self.pointOf(element, &.{ &own.points_at_x, &own.points_at_y, &own.points_at_z });
                n[11] = @max(0, reflection.number(element, &own.specular_exponent, .animated));
                n[12] = if (reflection.text(element, "limitingConeAngle", .animated) != null) @cos(std.math.degreesToRadians(@abs(reflection.number(element, &own.limiting_cone_angle, .animated)))) else -2;
            }
            return true;
        }
        return false;
    }

    fn pointOf(self: *const Maker, element: anytype, three: *const [3]*const reflection.Number) [3]f32 {
        const x = reflection.number(element, three[0], .animated);
        const y = reflection.number(element, three[1], .animated);
        const z = reflection.number(element, three[2], .animated);
        const of = self.of;
        if (self.by_box) return .{ number(of.box.x + x * of.box.width), number(of.box.y + y * of.box.height), self.along(z) };
        return .{ number(of.origin[0] + x), number(of.origin[1] + y), z };
    }

    /// 9.15: a picture in the rectangle of the primitive, or an element of the document.
    ///
    /// DEPARTURE (docs/deviations.md): an element has its 0, 0 in the corner of that rectangle. By the text it is where `use` would have it, in the coordinates of what the filter is of; so it stands
    /// in Chrome 160 and Safari 27.3 (WPT css/filter-effects/feimage-element-ref-geometry), and Firefox 162 shows none.
    fn pictureOf(self: *const Maker, node: *NodeBase, area: *const Rect, to: *Step) Error!void {
        const element = node.instance();
        const of = self.of;
        const list = of.to;
        if (!(area.width > 0 and area.height > 0)) return;
        if (try svg_use_shadow.targetInDocument(of.scratch, element)) |target| {
            const elements = of.elements orelse return;
            if (element_data.ofNode(target)) |data| if (data.name.namespace != .svg) return;
            try list.beginPattern();
            try list.add(.transform, .translation(number(area.x), number(area.y)));
            try elements.draw(elements.context, target, list);
            try list.pop();
            return self.drawnAs(try list.endPattern(.{ .tile = listed(area.*) }, 1), to);
        }
        const picturing = of.picturing orelse return;
        const document = node.documentInstance() orelse return;
        const picture = try picturing.referencedAt(element, document, list) orelse return;
        const ratio = reflection.preserveAspectRatio(element, .animated);
        switch (picture.what) {
            .pixels => |own| {
                const width: f64 = @floatFromInt(own.width);
                const height: f64 = @floatFromInt(own.height);
                if (!(width > 0 and height > 0)) return;
                const by = Drawing.fitted(ratio, .{ .x = 0, .y = 0, .width = width, .height = height }, area.width, area.height);
                to.op = .image;
                to.numbers[0..5].* = .{ @floatFromInt(own.image), number(area.x + by.e), number(area.y + by.f), number(width * by.a), number(height * by.d) };
            },
            .drawing => |own| {
                const allocator = switch (of.styles) {
                    .drawing => |drawing| drawing.allocator,
                    .source => |source| source.allocator,
                    .page => return,
                };
                const size = box_paint.Picturing.sizeFor(&picture, .{ area.width, area.height });
                if (!(size[0] > 0 and size[1] > 0)) return;
                const by = Drawing.fitted(ratio, .{ .x = 0, .y = 0, .width = size[0], .height = size[1] }, area.width, area.height);
                try list.beginPattern();
                try list.add(.transform, .{ .a = number(by.a), .b = 0, .c = 0, .d = number(by.d), .e = number(area.x + by.e), .f = number(area.y + by.f) });
                try picturing.drawFile(@ptrCast(@alignCast(own)), allocator, of.scratch, of.writer, list, .of(0, 0, number(size[0]), number(size[1])));
                try list.pop();
                return self.drawnAs(try list.endPattern(.{ .tile = listed(area.*) }, 1), to);
            },
        }
    }

    fn drawnAs(self: *const Maker, paint: dl.Paint, to: *Step) void {
        to.op = .pattern;
        to.numbers[0] = self.of.to.drawn(&paint);
    }
};

fn both(a: *const Rect, b: *const Rect) Rect {
    const x = @min(a.x, b.x);
    const y = @min(a.y, b.y);
    return .{ .x = x, .y = y, .width = @max(a.x + a.width, b.x + b.width) - x, .height = @max(a.y + a.height, b.y + b.height) - y };
}

fn two(a: f32, b: f32) [20]f32 {
    return .{ a, b } ++ @as([18]f32, @splat(0));
}

fn listed(rect: Rect) dl.Rect {
    return .of(number(rect.x), number(rect.y), number(@max(0, rect.width)), number(@max(0, rect.height)));
}

fn number(n: f64) f32 {
    return @floatCast(std.math.clamp(if (std.math.isNan(n)) 0 else n, -1e9, 1e9));
}
