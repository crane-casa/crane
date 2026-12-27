//! A drawing, painted into a display list (SVG 2 3, 8.2, 13; GitHub #717): its shapes with their fills and strokes, in the order of the tree, each group seen through its clip path, its
//! opacity and its filters. Where everything is, svg_geometry.zig knows, as it does for a pointer.

const std = @import("std");
const css = @import("css");
const platform = @import("platform");
const runtime = @import("runtime");
const box_paint = @import("box_paint.zig");
const box_picture = @import("box_picture");
const canvas_path = @import("canvas_path.zig");
const character_data = @import("character_data.zig");
const element_data = @import("element_data.zig");
const image_sources = @import("image_sources.zig");
const layout_source = @import("layout_source.zig");
const path_length = @import("path_length.zig");
const selector_matching = @import("selector_matching.zig");
const shown_text = @import("shown_text.zig");
const svg_filter = @import("svg_filter.zig");
const svg_geometry = @import("svg_geometry.zig");
const svg_lengths = @import("svg_lengths.zig");
const svg_reflection = @import("svg_reflection.zig");
const svg_text = @import("svg_text.zig");
const svg_use_shadow = @import("svg_use_shadow.zig");
const svg_values = @import("svg_values.zig");
const NodeBase = @import("node_base.zig").NodeBase;

const Allocator = std.mem.Allocator;
const ComputedStyle = css.computed_style.ComputedStyle;
const Drawing = svg_geometry.Drawing;
const Longhand = css.properties.Longhand;
const Matrix = svg_geometry.Matrix;
const Rect = svg_geometry.Rect;
const dl = platform.display_list;

const Error = box_paint.Error;

pub const Painter = struct {
    drawing: *Drawing,
    to: *dl.Builder,
    /// Goes with the picture of the drawing.
    scratch: Allocator,
    /// Where the coordinates begin that a clip of a CSS box is in.
    corner: [2]f64 = .{ 0, 0 },
    /// Who has the fonts.
    writer: ?*const platform.LetterWriter = null,
    /// Who has the pictures.
    picturing: ?*box_paint.Picturing = null,
    /// How many patterns and masks the walk is in.
    patterns: u32 = 0,
    /// It is in a marker, whose own markers are none.
    in_marker: bool = false,

    /// One element that others are in.
    const Around = struct { level: Drawing.Level, opened: u32, mask: ?*NodeBase = null };

    /// All of the drawing, where its content box is.
    pub fn paint(self: *Painter) Error!void {
        const drawing = self.drawing;
        const to = self.to;
        const place = drawing.place;
        if (place.width <= 0 or place.height <= 0) return;
        const clips = try drawing.clipsItself(drawing.svg);
        if (clips) try to.add(.clip_rect, .{ .shape = .{ .rect = listed(place) } });
        try self.move(Matrix.identity.translate(place.x, place.y).multiply(try drawing.own(drawing.svg, .svg)));
        try self.inside(drawing.svg, .svg);
        try to.pop();
        if (clips) try to.pop();
    }

    /// What is in `node`, each one in its order.
    fn inside(self: *Painter, outermost: *NodeBase, outermost_kind: svg_geometry.Kind) Error!void {
        const drawing = self.drawing;
        const to = self.to;
        var levels: std.ArrayList(Around) = .empty;
        try levels.append(self.scratch, .{ .level = .{ .node = outermost, .kind = outermost_kind, .matrix = .identity }, .opened = 0 });
        while (levels.items.len != 0) {
            const top = &levels.items[levels.items.len - 1];
            const child = (try drawing.nextDrawn(&top.level, .first_last)) orelse {
                const done = levels.pop().?;
                if (done.mask) |mask| try self.cutBy(done.level.node, mask);
                for (0..done.opened) |_| try to.pop();
                continue;
            };
            const kind = drawing.kindOf(child);
            const held = (try drawing.styleOf(child)) orelse continue;
            defer held.release();
            const own = try drawing.ownWith(child, kind, held.style);
            if (own.invert() == null) continue;
            var opened: u32 = 0;
            if (!own.isIdentity()) {
                try self.move(own);
                opened += 1;
            }
            var mask: ?*NodeBase = null;
            if (held.style.display().box != .contents) {
                opened += try self.group(child, kind, held.style, own);
                if (self.patterns < dl.max_pattern_level) mask = Drawing.referenced(child, held.style.get(.mask_image), .mask);
            }
            if (kind.hasChildren()) {
                // (A list has no more than so many in one another, and nobody sees what is deeper.)
                if (levels.items.len < 512) {
                    try levels.append(self.scratch, .{ .level = .{ .node = child, .kind = kind, .matrix = .identity }, .opened = opened, .mask = mask });
                    continue;
                }
            } else if (held.style.keyword(.visibility) == .visible or kind == .text) try self.shape(child, kind, held.style);
            if (mask) |its| try self.cutBy(child, its);
            for (0..opened) |_| try to.pop();
        }
    }

    fn move(self: *Painter, m: Matrix) Error!void {
        try self.to.add(.transform, .{ .a = number(m.a), .b = number(m.b), .c = number(m.c), .d = number(m.d), .e = number(m.e), .f = number(m.f) });
    }

    /// What `node` and all in it are seen through: how many commands were opened.
    fn group(self: *Painter, node: *NodeBase, kind: svg_geometry.Kind, style: *const ComputedStyle, own: Matrix) Error!u32 {
        _ = own;
        const drawing = self.drawing;
        const to = self.to;
        var opened: u32 = 0;
        // 8.2: one with a viewport of its own shows nothing beyond it.
        if (kind.hasViewport() and style.keyword(.overflow_x) != .visible) {
            const size = try drawing.sizeOf(node);
            const back = try drawing.viewBoxInverse(node, size);
            var path: canvas_path.Path = .{};
            const build: canvas_path.Builder = .{ .allocator = self.scratch, .path = &path, .transform = back };
            try build.rect(0, 0, size[0], size[1]);
            try to.add(.clip_path, .{ .path = try box_paint.pathOf(to, path.commands.items) });
            opened += 1;
        }
        const clip = style.get(.clip_path);
        if (clip == .shape) {
            var path: canvas_path.Path = .{};
            defer path.deinit(drawing.allocator);
            const rule = try drawing.basicShape(.{ .node = node }, clip.shape, &path);
            try to.add(.clip_path, .{ .path = try box_paint.pathOf(to, path.commands.items), .rule = if (rule == .evenodd) .evenodd else .nonzero });
            opened += 1;
        } else if (clip != .keyword) if (try self.clipElement(node, clip, .{ .node = node })) {
            opened += 1;
        };
        const of: OfOne = .{ .painter = self, .node = node };
        const it: box_picture.Asked = .{ .style = style, .box = .of(.{}), .to = to, .scratch = self.scratch, .filters = .{ .context = &of, .find = OfOne.find } };
        return opened + try it.group();
    }

    /// The `filter` elements that one element's style names.
    const OfOne = struct {
        painter: *Painter,
        node: *NodeBase,

        fn find(context: ?*const anyopaque, reference: *const css.style_values.Value, to: *dl.Builder) box_picture.Error!?dl.Filter {
            const self: *const OfOne = @ptrCast(@alignCast(context.?));
            return self.made(reference, to) catch |err| return if (err == error.TooLarge) error.TooLarge else error.OutOfMemory;
        }

        fn made(self: *const OfOne, reference: *const css.style_values.Value, to: *dl.Builder) Error!?dl.Filter {
            const filter = Drawing.referenced(self.node, reference.*, .filter) orelse return null;
            const drawing = self.painter.drawing;
            const box: Rect = if (try drawing.bounds(self.node, .identity, .{})) |own| own.rect() else .{};
            return try svg_filter.make(&.{
                .styles = .{ .drawing = drawing },
                .box = box,
                .viewport = try drawing.viewportAround(self.node),
                .to = to,
                .scratch = self.painter.scratch,
                .picturing = self.painter.picturing,
            }, filter);
        }
    };

    /// What the `mask` element `mask` leaves of `node`, whose group is open (Masking 1 7): as much as its contents are light, where they are.
    fn cutBy(self: *Painter, node: *NodeBase, mask: *NodeBase) Error!void {
        const drawing = self.drawing;
        const to = self.to;
        const element = mask.instance();
        const box = ((try drawing.bounds(node, .identity, .{})) orelse return).rect();
        const chain = [_]*NodeBase{mask};
        const by_box = !std.mem.eql(u8, svg_reflection.text(element, "maskUnits", .animated) orelse "", "userSpaceOnUse");
        const contents_by_box = std.mem.eql(u8, svg_reflection.text(element, "maskContentUnits", .animated) orelse "", "objectBoundingBox");
        const size = if (by_box) [2]f64{ 1, 1 } else try drawing.viewportAround(node);
        var area: Rect = .{
            .x = try self.lengthIn(&chain, "x", by_box, size[0], -0.1),
            .y = try self.lengthIn(&chain, "y", by_box, size[1], -0.1),
            .width = try self.lengthIn(&chain, "width", by_box, size[0], 1.2),
            .height = try self.lengthIn(&chain, "height", by_box, size[1], 1.2),
        };
        if (by_box) area = .{ .x = box.x + area.x * box.width, .y = box.y + area.y * box.height, .width = area.width * box.width, .height = area.height * box.height };
        const held = (try drawing.styleOf(mask)) orelse return;
        defer held.release();
        const type_of = held.style.get(.mask_type);
        const by_alpha = type_of == .image_keyword and type_of.image_keyword == .alpha;
        // (On black, so that what is not there is as dark as black is: the matrix has only the colours then.)
        const everywhere: dl.Rect = .of(-1e6, -1e6, 2e6, 2e6);
        try to.add(.layer, .{ .bounds = everywhere, .mode = .destination_in, .filters = if (by_alpha) .{} else try to.filtersOf(&.{.{ .kind = .color_matrix, .numbers = .{ 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0.2125, 0.7154, 0.0721, 0, 0 } }}) });
        if (!by_alpha) try to.add(.fill_rect, .{ .rect = everywhere, .paint = .of(.black) });
        if (area.width > 0 and area.height > 0) {
            try to.add(.clip_rect, .{ .shape = .{ .rect = listed(area) } });
            if (contents_by_box) try self.move(Matrix.identity.translate(box.x, box.y).scale(box.width, box.height));
            // (A mask may name itself: as deep as patterns go.)
            self.patterns += 1;
            defer self.patterns -= 1;
            try self.inside(mask, .container);
            if (contents_by_box) try to.pop();
            try to.pop();
        }
        try to.pop();
    }

    /// A clip by the clipPath element that `value` names (CSS Masking 1 6), as one path: false where it names none.
    ///
    /// APPROXIMATION: its children are one outline together, so two that overlap with `clip-rule: evenodd` leave a hole, and a clip path of a clip path is not
    /// asked. (Most have one child.)
    pub fn clipElement(self: *Painter, node: *NodeBase, value: css.style_values.Value, clipped: Drawing.Clipped) Error!bool {
        const drawing = self.drawing;
        const clip = Drawing.referenced(node, value, .clip_path) orelse return false;
        var all: canvas_path.Path = .{};
        defer all.deinit(self.scratch);
        var rule: dl.FillRule = .nonzero;
        if (try drawing.clipMatrix(clipped, clip)) |own| {
            const matrix = Matrix.identity.translate(self.corner[0], self.corner[1]).multiply(own);
            var child = clip.firstChild();
            while (child) |one| : (child = one.next_sibling) {
                const drawn = (try drawing.clipChild(one)) orelse continue;
                const held = (try drawing.styleOf(drawn)) orelse continue;
                defer held.release();
                if (held.style.keyword(.visibility) != .visible) continue;
                var path: canvas_path.Path = .{};
                defer path.deinit(drawing.allocator);
                if (!try drawing.outline(drawn, drawing.kindOf(drawn), held.style, &path)) continue;
                if (held.style.keyword(.clip_rule) == .evenodd) rule = .evenodd;
                try all.appendTransformed(self.scratch, path.commands.items, matrix.multiply(try drawing.childMatrix(one, drawn)));
            }
        }
        try self.to.add(.clip_path, .{ .path = try box_paint.pathOf(self.to, all.commands.items), .rule = rule });
        return true;
    }

    fn shape(self: *Painter, node: *NodeBase, kind: svg_geometry.Kind, style: *const ComputedStyle) Error!void {
        const drawing = self.drawing;
        if (kind == .text) return self.letters(node);
        if (kind == .image) return self.picture(node, style);
        // (What is in a foreignObject are boxes of the layout's.)
        if (!kind.isShape()) return;
        var room: canvas_path.Path = .{};
        defer room.deinit(drawing.allocator);
        const commands = (try drawing.commandsOf(node, kind, style, &room)) orelse return;
        // 13.8: "paint-order: normal: the element is painted with the standard order of painting operations: the fill is painted first, then its stroke and finally its markers".
        const stroke_first = strokeIsFirst(style);
        if (stroke_first) try self.stroke(node, style, commands);
        // "line elements are never filled" (10.5).
        if (kind != .line) if (try self.paintOf(node, style, .fill, .fill_opacity)) |with| {
            const path = try box_paint.pathOf(self.to, commands);
            try self.to.add(.fill_path, .{ .path = path, .rule = if (style.keyword(.fill_rule) == .evenodd) .evenodd else .nonzero, .paint = with });
        };
        if (!stroke_first) try self.stroke(node, style, commands);
        if (!self.in_marker) try self.markers(node, kind, style);
    }

    /// The markers of a shape (13.7), over its stroke.
    fn markers(self: *Painter, node: *NodeBase, kind: svg_geometry.Kind, style: *const ComputedStyle) Error!void {
        const drawing = self.drawing;
        const all = try drawing.markersOf(node, kind, style);
        defer drawing.allocator.free(all);
        self.in_marker = true;
        defer self.in_marker = false;
        for (all) |*marker| {
            try self.move(marker.placed);
            const clips = try drawing.clipsItself(marker.element);
            if (clips) try self.to.add(.clip_rect, .{ .shape = .{ .rect = .of(0, 0, number(marker.size[0]), number(marker.size[1])) } });
            try self.move(marker.view);
            try self.inside(marker.element, .container);
            try self.to.pop();
            if (clips) try self.to.pop();
            try self.to.pop();
        }
    }

    /// An `image` element (12.3): its picture in the rectangle that it has, as its `preserveAspectRatio` says.
    fn picture(self: *Painter, node: *NodeBase, style: *const ComputedStyle) Error!void {
        const picturing = self.picturing orelse return;
        const element = node.instance();
        const image = image_sources.svgPicture(element) orelse try picturing.broughtBy(element) orelse return;
        const encoded = image.encoded orelse return;
        const around = (try self.drawing.bounds(node, .identity, .{ .fill = true })) orelse return;
        const box: Rect = .{ .x = around.left, .y = around.top, .width = around.right - around.left, .height = around.bottom - around.top };
        const width: f64 = @floatFromInt(image.width);
        const height: f64 = @floatFromInt(image.height);
        if (!(box.width > 0 and box.height > 0 and width > 0 and height > 0)) return;
        const ratio = svg_reflection.preserveAspectRatio(element, .animated);
        const by = Drawing.fitted(ratio, .{ .x = 0, .y = 0, .width = width, .height = height }, box.width, box.height);
        const at: dl.Rect = .{ .x = number(box.x + by.e), .y = number(box.y + by.f), .width = number(width * by.a), .height = number(height * by.d) };
        const is_cut = ratio.meet_or_slice == .slice and ratio.@"align" != .none and style.keyword(.overflow_x) != .visible;
        if (is_cut) try self.to.add(.clip_rect, .{ .shape = .{ .rect = listed(box) } });
        if (image.vector) {
            const document = node.documentInstance() orelse return;
            if (try picturing.drawingFile(encoded, document)) |file| try picturing.drawFile(file, self.drawing.allocator, self.scratch, self.writer, self.to, at);
        } else if (try picturing.decoded(encoded, self.to)) |index| {
            try self.to.add(.image, .{ .image = index, .source = .of(0, 0, @floatCast(width), @floatCast(height)), .target = at, .sampling = box_picture.images.samplingOf(style) });
        }
        if (is_cut) try self.to.pop();
    }

    /// A text (11.2): each letter where svg_text.zig has it, in the font and with the paint of the element that it is in.
    fn letters(self: *Painter, node: *NodeBase) Error!void {
        const writer = self.writer orelse return;
        const text = try self.drawing.textOf(node);
        var first: usize = 0;
        while (first < text.letters.len) {
            const run = text.runOf(first);
            var end = first + 1;
            while (end < text.letters.len and text.runOf(end) == run) end += 1;
            try self.lettersOf(writer, text, run, first, end);
            first = end;
        }
    }

    fn lettersOf(self: *Painter, writer: *const platform.LetterWriter, text: *const svg_text.Text, run: *const svg_text.Text.Run, first: usize, end: usize) Error!void {
        const held = (try self.drawing.styleOf(run.element)) orelse return;
        defer held.release();
        const style = held.style;
        if (style.keyword(.visibility) != .visible) return;
        var ink: platform.LetterWriter.Ink = .{ .fill = try self.paintOf(run.element, style, .fill, .fill_opacity) orelse .of(dl.Color.black.withAlpha(0)), .stroke_first = strokeIsFirst(style) };
        if (try self.paintOf(run.element, style, .stroke, .stroke_opacity)) |with| if (try self.drawing.lineOf(run.element, style)) |line| {
            ink.stroke = with;
            ink.stroke_width = line.width;
        };
        const data = character_data.dataOf(run.node.registeredInstance() orelse return) orelse return;
        const transform = style.textTransform();
        const all = try self.scratch.alloc(platform.LetterWriter.PlacedLetter, end - first);
        var count: usize = 0;
        for (first..end) |i| {
            const letter = &text.letters[i];
            if (letter.hidden) continue;
            var own = data[text.from[i].first..text.from[i].end];
            // (White space that is kept is a space: svg_geometry.zig `addText`.)
            if (own.len == 1 and std.ascii.isWhitespace(own[0])) continue;
            if (!transform.isNone()) {
                var shown: shown_text.Shown = .{};
                try shown.of(self.scratch, own, transform, selector_matching.languageOf(run.element), .{});
                own = shown.text.items;
            }
            const turn = letter.rotation(text.mode);
            const way = std.math.degreesToRadians(turn);
            // From where its place is, with its own up as up: its baseline, and one that stands upright in a vertical line has that in its middle.
            const down = if (letter.upright) (letter.advance + run.ascent - run.descent) / 2 else run.drop;
            const across = if (letter.upright) (run.ascent - run.descent) / 2 - run.drop - run.size / 2 else 0;
            all[count] = .{ .text = .from(own), .x = letter.x + across * @cos(way) - down * @sin(way), .y = letter.y + across * @sin(way) + down * @cos(way), .turn = turn };
            count += 1;
        }
        if (count == 0) return;
        const asked = layout_source.textStyle(self.drawing.svg, style);
        if (!writer.write(writer.context, &asked, all.ptr, @intCast(count), &ink)) return error.OutOfMemory;
    }

    fn strokeIsFirst(style: *const ComputedStyle) bool {
        const value = style.get(.paint_order);
        if (value == .decoration_keywords and value.decoration_keywords.count != 0) return value.decoration_keywords.items[0] == .stroke;
        return value == .keyword and value.keyword == .stroke;
    }

    fn stroke(self: *Painter, node: *NodeBase, style: *const ComputedStyle, commands: []const canvas_path.Command) Error!void {
        const drawing = self.drawing;
        const to = self.to;
        const with = try self.paintOf(node, style, .stroke, .stroke_opacity) orelse return;
        var line = (try drawing.lineOf(node, style)) orelse return;
        var around: Drawing.Around = .{ .drawing = drawing, .node = node };
        var dashes: [16]f64 = undefined;
        const count = try drawing.dashesOf(style, .{ .diagonal = &around }, &dashes);
        line.dash = dashes[0..count];
        line.dash_offset = try drawing.strokeLength(style.get(.stroke_dashoffset), .{ .diagonal = &around });
        if (count > 0) Drawing.dashesByAuthor(node, &line, dashes[0..count], path_length.total(commands));
        // 13.5.? `non-scaling-stroke`: as wide on the page as it says, whatever is around it.
        const is_fixed = style.keyword(.vector_effect) == .non_scaling_stroke;
        var drawn: canvas_path.Path = .{};
        defer drawn.deinit(self.scratch);
        if (is_fixed) {
            const on_page = try drawing.matrixOf(node, .page);
            try self.move(on_page.invert() orelse return);
            try drawn.appendTransformed(self.scratch, commands, on_page);
        }
        var sum: f64 = 0;
        for (line.dash) |dash| sum += dash;
        var numbers: [16]f32 = undefined;
        for (line.dash, numbers[0..line.dash.len]) |dash, *out| out.* = number(@max(0, dash));
        try to.add(.stroke_path, .{
            .path = try box_paint.pathOf(to, if (is_fixed) drawn.commands.items else commands),
            .paint = with,
            .width = number(line.width),
            .cap = switch (line.cap) {
                .round => .round,
                .square => .square,
                else => .butt,
            },
            .join = switch (line.join) {
                .round => .round,
                .bevel => .bevel,
                else => .miter,
            },
            .miter_limit = number(@max(1, line.miter_limit)),
            .dashes = if (sum > 0) try to.numbersOf(numbers[0..line.dash.len]) else .{},
            .dash_offset = number(line.dash_offset),
        });
        if (is_fixed) try to.pop();
    }

    /// What `fill` or `stroke` paint with (13.2); null: with nothing.
    fn paintOf(self: *Painter, node: *NodeBase, style: *const ComputedStyle, comptime which: Longhand, comptime opacity: Longhand) Error!?dl.Paint {
        const value = style.get(which);
        const given = try box_picture.lengths.number(self.scratch, style.get(opacity)) orelse 1;
        const alpha: f32 = @floatCast(std.math.clamp(given, 0, 1));
        if (alpha == 0) return null;
        switch (value) {
            .keyword => |keyword| if (keyword == .none) return null,
            .paint, .text => {
                if (Drawing.referenced(node, if (value == .paint) value.paint.url else value, .paint)) |element| {
                    if (try self.server(node, element, alpha)) |its| return its;
                    return null;
                }
                const fallback = (if (value == .paint) value.paint.fallback else null) orelse return null;
                if (fallback != .color) return null;
                const own = try box_picture.color.within(self.scratch, style, fallback.color);
                return if (own.alpha == 0) null else .of(own.withAlpha(own.alpha * alpha));
            },
            else => {},
        }
        const own = box_picture.color.used(style, which);
        return if (own.alpha == 0) null else .of(own.withAlpha(own.alpha * alpha));
    }

    /// A gradient of the drawing for what `node` has (14.2), or a pattern.
    fn server(self: *Painter, node: *NodeBase, element: *NodeBase, alpha: f32) Error!?dl.Paint {
        const drawing = self.drawing;
        const name = (element_data.ofNode(element) orelse return null).name;
        if (name.is(.svg, "pattern")) return self.pattern(node, element, alpha);
        const is_linear = name.is(.svg, "linearGradient");
        if (!is_linear and !name.is(.svg, "radialGradient")) return null;
        const chain = try self.templates(element);
        // 14.2.4: "this element has no defined gradient stops, and the referenced element does".
        const stops = try self.stopsOf(chain);
        if (stops.len == 0) return null;
        const last = stops[stops.len - 1].color;
        if (stops.len == 1) return .of(last.withAlpha(last.alpha * alpha));
        const by_box = !std.mem.eql(u8, textIn(chain, "gradientUnits") orelse "", "userSpaceOnUse");
        var matrix: Matrix = .identity;
        var size: [2]f64 = .{ 1, 1 };
        if (by_box) {
            const box = ((try drawing.bounds(node, .identity, .{})) orelse return null).rect();
            // 8.11: "when the geometry of the applicable element has no width or no height ... the given effect ... will be ignored".
            if (!(box.width > 0 and box.height > 0)) return null;
            matrix = Matrix.identity.translate(box.x, box.y).scale(box.width, box.height);
        } else size = try drawing.viewportAround(node);
        // (`gradientTransform` is how such an element writes its CSS `transform`: CSS Transforms 1 6.)
        for (chain) |one| {
            const held = (try drawing.styleOf(one)) orelse continue;
            defer held.release();
            if (!css.used_transform.transforms(held.style)) continue;
            matrix = try drawing.withOwnTransform(one, matrix, size);
            break;
        }
        const spread = textIn(chain, "spreadMethod") orelse "";
        const how: dl.Spread = if (std.mem.eql(u8, spread, "repeat")) .repeat else if (std.mem.eql(u8, spread, "reflect")) .reflect else .pad;
        const m: dl.Matrix = .{ .a = number(matrix.a), .b = number(matrix.b), .c = number(matrix.c), .d = number(matrix.d), .e = number(matrix.e), .f = number(matrix.f) };
        const diagonal = @sqrt((size[0] * size[0] + size[1] * size[1]) / 2);
        if (is_linear) {
            const x1 = try self.lengthIn(chain, "x1", by_box, size[0], 0);
            const y1 = try self.lengthIn(chain, "y1", by_box, size[1], 0);
            const x2 = try self.lengthIn(chain, "x2", by_box, size[0], 1);
            const y2 = try self.lengthIn(chain, "y2", by_box, size[1], 0);
            // "If x1 = x2 and y1 = y2, then the area to be painted will be painted as a single color using the color and opacity of the last gradient stop."
            if (x1 == x2 and y1 == y2) return .of(last.withAlpha(last.alpha * alpha));
            return try self.to.gradient(.{ .kind = .linear, .spread = how, .from = .{ .x = number(x1), .y = number(y1) }, .to = .{ .x = number(x2), .y = number(y2) }, .premultiplied = .no, .matrix = m }, stops, alpha);
        }
        const cx = try self.lengthIn(chain, "cx", by_box, size[0], 0.5);
        const cy = try self.lengthIn(chain, "cy", by_box, size[1], 0.5);
        const r = try self.lengthIn(chain, "r", by_box, diagonal, 0.5);
        // "A value of zero will cause the area to be painted as a single color using the color and opacity of the last gradient stop."
        if (!(r > 0)) return .of(last.withAlpha(last.alpha * alpha));
        // "If attribute fx is not specified, fx will coincide with the presentational value of cx".
        const fx = if (textIn(chain, "fx") != null) try self.lengthIn(chain, "fx", by_box, size[0], 0) else cx;
        const fy = if (textIn(chain, "fy") != null) try self.lengthIn(chain, "fy", by_box, size[1], 0) else cy;
        const fr = try self.lengthIn(chain, "fr", by_box, diagonal, 0);
        return try self.to.gradient(.{
            .kind = .radial,
            .spread = how,
            .from = .{ .x = number(fx), .y = number(fy) },
            .to = .{ .x = number(cx), .y = number(cy) },
            .from_radius = number(@max(0, fr)),
            .to_radius = number(r),
            .premultiplied = .no,
            .matrix = m,
        }, stops, alpha);
    }

    /// A `pattern` (14.3): its contents as a tile, of the first of its chain that has any.
    fn pattern(self: *Painter, node: *NodeBase, element: *NodeBase, alpha: f32) Error!?dl.Paint {
        const drawing = self.drawing;
        if (self.patterns >= dl.max_pattern_level) return null;
        const chain = try self.templates(element);
        const holder = for (chain) |one| {
            if (one.firstElementChild() != null) break one;
        } else return null;
        const by_box = !std.mem.eql(u8, textIn(chain, "patternUnits") orelse "", "userSpaceOnUse");
        const contents_by_box = std.mem.eql(u8, textIn(chain, "patternContentUnits") orelse "", "objectBoundingBox");
        const size = try drawing.viewportAround(node);
        var box: Rect = .{};
        if (by_box or contents_by_box) {
            box = ((try drawing.bounds(node, .identity, .{})) orelse return null).rect();
            if (!(box.width > 0 and box.height > 0)) return null;
        }
        var tile: Rect = .{
            .x = try self.lengthIn(chain, "x", by_box, size[0], 0),
            .y = try self.lengthIn(chain, "y", by_box, size[1], 0),
            .width = try self.lengthIn(chain, "width", by_box, size[0], 0),
            .height = try self.lengthIn(chain, "height", by_box, size[1], 0),
        };
        if (by_box) tile = .{ .x = box.x + tile.x * box.width, .y = box.y + tile.y * box.height, .width = tile.width * box.width, .height = tile.height * box.height };
        // "A value of zero disables rendering of the element (i.e., no paint is applied)."
        if (!(tile.width > 0 and tile.height > 0)) return null;
        var matrix: Matrix = .identity;
        for (chain) |one| {
            const held = (try drawing.styleOf(one)) orelse continue;
            defer held.release();
            if (!css.used_transform.transforms(held.style)) continue;
            matrix = try drawing.withOwnTransform(one, matrix, size);
            break;
        }
        const to = self.to;
        try to.beginPattern();
        self.patterns += 1;
        defer self.patterns -= 1;
        // Its contents have their 0, 0 where the tile begins (Chrome 160, Firefox 162 and Safari 27.3; the text has them where the page's is for `userSpaceOnUse`),
        // in the units of the `viewBox` where one of the chain has it, which goes before `patternContentUnits`.
        var own = Matrix.identity.translate(tile.x, tile.y);
        const viewed = for (chain) |one| {
            const view = svg_reflection.viewBox(one.instance(), .animated);
            if (view.width > 0 and view.height > 0) break one;
        } else null;
        if (viewed) |one| own = own.multiply(drawing.viewBoxOf(one, tile.width, tile.height)) else if (contents_by_box) own = own.scale(box.width, box.height);
        try self.move(own);
        try self.inside(holder, .container);
        try to.pop();
        return try to.endPattern(.{
            .tile = listed(tile),
            .step = .{ .x = number(tile.width), .y = number(tile.height) },
            .matrix = .{ .a = number(matrix.a), .b = number(matrix.b), .c = number(matrix.c), .d = number(matrix.d), .e = number(matrix.e), .f = number(matrix.f) },
        }, alpha);
    }

    /// `element`, and what its `href` names, and so on: who has what the ones before it do not say (14.2.1).
    fn templates(self: *Painter, element: *NodeBase) Error![]const *NodeBase {
        var out: std.ArrayList(*NodeBase) = .empty;
        var at: ?*NodeBase = element;
        while (at) |one| {
            if (std.mem.indexOfScalar(*NodeBase, out.items, one) != null or out.items.len == 32) break;
            try out.append(self.scratch, one);
            at = try svg_use_shadow.targetInDocument(self.scratch, one.instance());
        }
        return out.items;
    }

    fn textIn(chain: []const *NodeBase, name: []const u8) ?[]const u8 {
        for (chain) |one| if (svg_reflection.text(one.instance(), name, .animated)) |text| return text;
        return null;
    }

    /// A length of a gradient, a percentage of `whole` - of the box itself, by its box; `initial` is a part of that.
    fn lengthIn(self: *Painter, chain: []const *NodeBase, name: []const u8, by_box: bool, whole: f64, initial: f64) Error!f64 {
        _ = self;
        for (chain) |one| {
            const text = svg_reflection.text(one.instance(), name, .animated) orelse continue;
            const length = svg_values.parseLength(text) orelse break;
            if (length.unit == .percentage) return length.value / 100 * (if (by_box) 1 else whole);
            return if (by_box) length.value else svg_lengths.toUserUnits64(length, .{ .element = one.instance() });
        }
        return initial * whole;
    }

    fn stopsOf(self: *Painter, chain: []const *NodeBase) Error![]const dl.Stop {
        for (chain) |one| {
            var out: std.ArrayList(dl.Stop) = .empty;
            var least: f32 = 0;
            var child = one.firstChild();
            while (child) |stop| : (child = stop.next_sibling) {
                const data = element_data.ofNode(stop) orelse continue;
                if (!data.name.is(.svg, "stop")) continue;
                const held = (try self.drawing.styleOf(stop)) orelse continue;
                defer held.release();
                // "Each gradient offset value is required to be equal to or greater than the previous gradient stop's offset value. If a given gradient stop's offset value is not ..., then the
                // offset value is adjusted to be equal to the largest of all previous".
                least = @max(least, std.math.clamp(svg_reflection.number(stop.instance(), &svg_reflection.stop_offset, .animated), 0, 1));
                const color = box_picture.color.used(held.style, .stop_color);
                const opacity = try box_picture.lengths.number(self.scratch, held.style.get(.stop_opacity)) orelse 1;
                try out.append(self.scratch, .{ .offset = least, .color = color.withAlpha(color.alpha * @as(f32, @floatCast(std.math.clamp(opacity, 0, 1)))) });
            }
            if (out.items.len != 0) return out.items;
        }
        return &.{};
    }
};

fn listed(rect: Rect) dl.Rect {
    return .of(number(rect.x), number(rect.y), number(@max(0, rect.width)), number(@max(0, rect.height)));
}

fn number(n: f64) f32 {
    return @floatCast(std.math.clamp(if (std.math.isNan(n)) 0 else n, -1e9, 1e9));
}
