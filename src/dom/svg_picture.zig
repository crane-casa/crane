//! A drawing, painted into a display list (SVG 2 3, 8.2, 13; GitHub #717): its shapes with their fills and strokes, in the order of the tree, each group seen through its clip path, its
//! opacity and its filters. Where everything is, svg_geometry.zig knows, as it does for a pointer.

const std = @import("std");
const css = @import("css");
const infra = @import("infra");
const platform = @import("platform");
const runtime = @import("runtime");
const box_paint = @import("box_paint.zig");
const box_picture = @import("box_picture");
const canvas_path = @import("canvas_path.zig");
const character_data = @import("character_data.zig");
const element_data = @import("element_data.zig");
const image_sources = @import("image_sources.zig");
const interfaces = @import("interfaces");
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
const joining = @import("glyphs").joining;
const svg_fragments = @import("svg_fragments.zig");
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
    /// The opacity of the elements in a text that its letters are in now (`lettersOf`).
    seen_through: f64 = 1,
    /// The clipPath elements that the walk is in.
    clips: std.ArrayList(*NodeBase) = .empty,
    /// What is drawn is a clip path's: its shapes are black, and have no strokes.
    as_clip: bool = false,

    /// Where the coordinates are that what comes now is in: those of the whole, by all that was opened (`move`).
    moved: Matrix = .identity,
    /// What `context-fill` and `context-stroke` are of.
    context: ?*const Context = null,

    /// One element that others are in, and what there was before it was opened.
    const Around = struct { level: Drawing.Level, opened: u32, is_masked: bool = false, moved: Matrix = .identity, context: ?*const Context = null };

    /// "The context element" (SVG 2 13.2): for what a marker shows the shape that has the marker, and for what a `use` shows that. Its own paint may be one of `outer`'s.
    const Context = struct { node: *NodeBase, outer: ?*const Context, moved: Matrix };

    /// All of the drawing, where its content box is.
    pub fn paint(self: *Painter) Error!void {
        const drawing = self.drawing;
        const to = self.to;
        const place = drawing.place;
        if (place.width <= 0 or place.height <= 0 or !drawing.showsAnything(drawing.svg)) return;
        const clip = try drawing.clipOf(drawing.svg, place);
        if (clip) |own| try to.add(.clip_rect, .{ .shape = .{ .rect = listed(own) } });
        try self.move(Matrix.identity.translate(place.x, place.y).multiply(try magnified(drawing.svg)).multiply(try drawing.own(drawing.svg, .svg)));
        try self.inside(drawing.svg, .svg);
        try to.pop();
        if (clip != null) try to.pop();
    }

    /// "The document's magnification and panning transform" (5.13.2), `currentScale` and `currentTranslate`, of a page that is a drawing. (Chrome 160 and Safari 27.3 take the second for one in HTML too.)
    fn magnified(svg: *NodeBase) Error!Matrix {
        if (svg.parent_node == null or svg.parent_node.?.node_type != NodeBase.DOCUMENT_NODE) return .identity;
        const element = svg.instance();
        const scale = interfaces.SVGSVGElement.get_currentScale(element) catch 1;
        const point = interfaces.SVGSVGElement.get_currentTranslate(element) catch return error.OutOfMemory;
        const x = interfaces.SVGPoint.get_x(point) catch 0;
        const y = interfaces.SVGPoint.get_y(point) catch 0;
        return Matrix.identity.translate(x, y).scale(scale, scale);
    }

    /// What is in `node`, each one in its order.
    fn inside(self: *Painter, outermost: *NodeBase, outermost_kind: svg_geometry.Kind) Error!void {
        return self.walk(outermost, outermost_kind, null);
    }

    /// `node` itself, wherever it is and whatever is around it, as `use` shows it: an feImage of it. (Filters may be in one another so, and one in itself.)
    pub fn alone(self: *Painter, node: *NodeBase) Error!void {
        if (self.patterns >= dl.max_pattern_level) return;
        self.patterns += 1;
        defer self.patterns -= 1;
        return self.walk(node, self.drawing.kindOf(node), node);
    }

    /// All in `outermost`, or `only` alone.
    fn walk(self: *Painter, outermost: *NodeBase, outermost_kind: svg_geometry.Kind, only: ?*NodeBase) Error!void {
        var single = only;
        const drawing = self.drawing;
        const to = self.to;
        var levels: std.ArrayList(Around) = .empty;
        try levels.append(self.scratch, .{ .level = .{ .node = outermost, .kind = outermost_kind, .matrix = .identity }, .opened = 0, .moved = self.moved, .context = self.context });
        while (levels.items.len != 0) {
            const top = &levels.items[levels.items.len - 1];
            const next = if (levels.items.len == 1 and only != null) one: {
                defer single = null;
                break :one single;
            } else try drawing.nextDrawn(&top.level, .first_last);
            const child = next orelse {
                const done = levels.pop().?;
                if (done.is_masked) try self.cutByMask(done.level.node);
                for (0..done.opened) |_| try to.pop();
                self.moved, self.context = .{ done.moved, done.context };
                continue;
            };
            const kind = drawing.kindOf(child);
            const held = (try self.styleOf(child)) orelse continue;
            defer held.release();
            if (only != null and held.style.display().box == .none) continue;
            const own = try drawing.ownWith(child, kind, held.style);
            if (own.invert() == null) continue;
            // (What a filter puts there is seen of nothing that has no shape.)
            if (held.style.get(.filter) == .filter and try self.isNothing(child, kind)) continue;
            var opened: u32 = 0;
            const moved = self.moved;
            if (!own.isIdentity()) {
                try self.move(own);
                opened += 1;
            }
            var is_masked = false;
            if (held.style.display().box != .contents) {
                opened += try self.group(child, kind, held.style, own);
                is_masked = held.style.get(.mask_image) != .keyword or self.sheetOfClip(child, held.style.get(.clip_path)) != null;
            }
            if (kind.hasChildren() and (kind != .svg and kind != .symbol or drawing.showsAnything(child))) {
                // (A list has no more than so many in one another, and nobody sees what is deeper.)
                if (levels.items.len < 512) {
                    try levels.append(self.scratch, .{ .level = .{ .node = child, .kind = kind, .matrix = .identity }, .opened = opened, .is_masked = is_masked, .moved = moved, .context = self.context });
                    if (kind == .use) try self.enter(child);
                    continue;
                }
            } else if (!kind.hasChildren() and (held.style.keyword(.visibility) == .visible or kind == .text)) try self.shape(child, kind, held.style);
            if (is_masked) try self.cutByMask(child);
            for (0..opened) |_| try to.pop();
            self.moved = moved;
        }
    }

    /// `node` is the context element of what comes.
    fn enter(self: *Painter, node: *NodeBase) Error!void {
        const context = try self.scratch.create(Context);
        context.* = .{ .node = node, .outer = self.context, .moved = self.moved };
        self.context = context;
    }

    /// Whether `node` is a shape that is not rendered: "a computed value of zero for either dimension disables rendering of the element" (SVG 2 10), and so does a path or a row of points without any.
    fn isNothing(self: *Painter, node: *NodeBase, kind: svg_geometry.Kind) Error!bool {
        if (kind.hasChildren() or kind == .text or kind == .span) return false;
        const box = ((try self.drawing.bounds(node, .identity, .{})) orelse return true).rect();
        return switch (kind) {
            .rect, .circle, .ellipse, .image => box.width <= 0 or box.height <= 0,
            else => box.width <= 0 and box.height <= 0,
        };
    }

    fn move(self: *Painter, m: Matrix) Error!void {
        self.moved = self.moved.multiply(m);
        try self.to.add(.transform, .{ .a = number(m.a), .b = number(m.b), .c = number(m.c), .d = number(m.d), .e = number(m.e), .f = number(m.f) });
    }

    /// What `node` and all in it are seen through: how many commands were opened.
    fn group(self: *Painter, node: *NodeBase, kind: svg_geometry.Kind, style: *const ComputedStyle, own: Matrix) Error!u32 {
        _ = own;
        const drawing = self.drawing;
        const to = self.to;
        var opened: u32 = 0;
        // 8.2: one with a viewport of its own shows nothing beyond it.
        if (kind.hasViewport()) seen: {
            const size = try drawing.sizeOf(node);
            const seen_in = try drawing.clipOf(node, .{ .width = size[0], .height = size[1] }) orelse break :seen;
            const back = try drawing.viewBoxInverse(node, size);
            var path: canvas_path.Path = .{};
            const build: canvas_path.Builder = .{ .allocator = self.scratch, .path = &path, .transform = back };
            try build.rect(seen_in.x, seen_in.y, seen_in.width, seen_in.height);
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
        } else if (clip != .keyword and self.sheetOfClip(node, clip) == null) if (try self.clipElement(node, clip, .{ .node = node })) {
            opened += 1;
        };
        const of: OfOne = .{ .painter = self, .node = node };
        var it: box_picture.Asked = .{ .style = style, .box = .of(.{}), .to = to, .scratch = self.scratch, .filters = .{ .context = &of, .find = OfOne.find } };
        if (clip != .keyword and clip != .shape and self.sheetOfClip(node, clip) != null) it.cut = .{ .context = &of, .draw = OfOne.nothing };
        return opened + try it.group();
    }

    /// What a whole file is seen through, whose svg element is a box where `at` is (its `opacity`, its `filter`): how many commands were opened.
    pub fn groupOfFile(self: *Painter, style: *const ComputedStyle, at: dl.Rect) Error!u32 {
        const of: OfOne = .{ .painter = self, .node = self.drawing.svg };
        const it: box_picture.Asked = .{ .style = style, .box = .of(at), .to = self.to, .scratch = self.scratch, .filters = .{ .context = &of, .find = OfOne.find } };
        return it.group();
    }

    /// The `filter` elements that one element's style names.
    const OfOne = struct {
        painter: *Painter,
        node: *NodeBase,

        /// (`group` only opens.)
        fn nothing(_: *const anyopaque, _: *dl.Builder) box_picture.Error!void {}

        fn find(context: ?*const anyopaque, reference: *const css.style_values.Value, is_tainted: bool, to: *dl.Builder) box_picture.Error!?dl.Filter {
            const self: *const OfOne = @ptrCast(@alignCast(context.?));
            return self.made(reference, is_tainted, to) catch |err| return if (err == error.TooLarge) error.TooLarge else error.OutOfMemory;
        }

        fn made(self: *const OfOne, reference: *const css.style_values.Value, is_tainted: bool, to: *dl.Builder) Error!?dl.Filter {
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
                .writer = self.painter.writer,
                .elements = .{ .context = self.painter, .draw = drawElement },
                .source_is_tainted = is_tainted,
            }, filter);
        }

        /// svg_filter.zig `Elements`.
        fn drawElement(context: *const anyopaque, element: *NodeBase, to: *dl.Builder) Error!void {
            const painter: *Painter = @ptrCast(@alignCast(@constCast(context)));
            const around = painter.to;
            painter.to = to;
            defer painter.to = around;
            return painter.alone(element);
        }
    };

    /// What the masks of `node` leave of it, whose group is open (Masking 1 7).
    ///
    /// Its boxes are those of an element that no layout places: `border-box` is around its strokes, `fill-box` is not (7.6; `border-box` is the stroke's box in Masking's later text and in Chrome 160,
    /// Firefox 162 and Safari 27.3).
    fn cutByMask(self: *Painter, node: *NodeBase) Error!void {
        const drawing = self.drawing;
        const held = (try drawing.styleOf(node)) orelse return;
        defer held.release();
        const inner = if (try drawing.bounds(node, .identity, .{})) |own| own.rect() else Rect{};
        const outer = if (try drawing.bounds(node, .identity, .{ .stroke = true })) |own| own.rect() else inner;
        const masked: Masked = .{ .painter = self, .node = node, .box = inner, .viewport = try drawing.viewportAround(node) };
        var box: box_picture.Box = .of(listed(outer));
        box.paddings = .{ inner.y - outer.y, outer.x + outer.width - inner.x - inner.width, outer.y + outer.height - inner.y - inner.height, inner.x - outer.x };
        var it: box_picture.Asked = .{ .style = held.style, .box = box, .to = self.to, .scratch = self.scratch, .masks = .{ .context = &masked, .find = Masked.find, .draw = Masked.draw }, .pictures = .{ .context = @constCast(&masked), .find = Masked.findPicture, .draw = Masked.drawPicture, .choose = Masked.chooseImage }, .is_drawn = true, .view_box = .of(0, 0, @floatCast(masked.viewport[0]), @floatCast(masked.viewport[1])) };
        var cut: ClipSheet = undefined;
        if (self.sheetOfClip(node, held.style.get(.clip_path))) |clip| {
            cut = .{ .painter = self, .clip = clip, .clipped = .{ .node = node } };
            it.cut = cut.cut();
        }
        try it.endGroup();
    }

    /// Whom a mask is for.
    pub const Masked = struct {
        painter: *Painter,
        node: *NodeBase,
        /// Its own box, and the viewport that it is in, for the lengths of the mask.
        box: Rect,
        viewport: [2]f64,

        pub fn find(context: ?*const anyopaque, url: *const css.style_values.ResourceUrl) ?box_picture.Masks.Mask {
            const self: *const Masked = @ptrCast(@alignCast(context.?));
            // (A mask may name itself: as deep as patterns go.)
            if (self.painter.patterns >= dl.max_pattern_level) return null;
            return maskOf(self.node, url);
        }

        fn chooseImage(context: ?*anyopaque, set: *const css.image_values.Set) ?*const css.image_values.Candidate {
            const self: *const Masked = @ptrCast(@alignCast(context.?));
            return @import("style/resource_loading.zig").chosenOf(self.node.documentInstance() orelse return null, set);
        }

        fn findPicture(context: ?*anyopaque, url: *const css.style_values.ResourceUrl, to: *dl.Builder) box_picture.Error!?box_picture.Picture {
            const self: *const Masked = @ptrCast(@alignCast(context.?));
            return (self.painter.picturing orelse return null).pictureAt(self.node.instance(), url, to);
        }

        fn drawPicture(context: ?*anyopaque, file: *const anyopaque, to: *dl.Builder, at: dl.Rect) box_picture.Error!void {
            const self: *const Masked = @ptrCast(@alignCast(context.?));
            const painter = self.painter;
            return painter.picturing.?.drawFile(@ptrCast(@alignCast(file)), painter.drawing.allocator, painter.scratch, painter.writer, to, at);
        }

        pub fn draw(context: ?*const anyopaque, element: *const anyopaque, _: *dl.Builder) box_picture.Error!void {
            const self: *const Masked = @ptrCast(@alignCast(context.?));
            return self.painter.maskContents(@ptrCast(@alignCast(@constCast(element))), self.box, self.viewport) catch |err| return if (err == error.TooLarge) error.TooLarge else error.OutOfMemory;
        }
    };

    /// The `mask` element that `url` names in a style of `node`.
    pub fn maskOf(node: *NodeBase, url: *const css.style_values.ResourceUrl) ?box_picture.Masks.Mask {
        const mask = Drawing.elementOf(node, url, .mask) orelse return null;
        const held = (@import("style/engine.zig").computedStyle(mask.instance(), null) catch return null) orelse return null;
        defer held.release();
        const type_of = held.style.get(.mask_type);
        return .{ .element = mask, .by_alpha = type_of == .image_keyword and type_of.image_keyword == .alpha };
    }

    /// What is in the `mask` element `mask` for an element with `box`, where it says (Masking 1 9.1).
    pub fn maskContents(self: *Painter, mask: *NodeBase, box: Rect, viewport: [2]f64) Error!void {
        const to = self.to;
        const element = mask.instance();
        const chain = [_]*NodeBase{mask};
        const by_box = !std.mem.eql(u8, svg_reflection.text(element, "maskUnits", .animated) orelse "", "userSpaceOnUse");
        const contents_by_box = std.mem.eql(u8, svg_reflection.text(element, "maskContentUnits", .animated) orelse "", "objectBoundingBox");
        const size = if (by_box) [2]f64{ 1, 1 } else viewport;
        var area: Rect = .{
            .x = try self.lengthIn(&chain, "x", by_box, size[0], -0.1),
            .y = try self.lengthIn(&chain, "y", by_box, size[1], -0.1),
            .width = try self.lengthIn(&chain, "width", by_box, size[0], 1.2),
            .height = try self.lengthIn(&chain, "height", by_box, size[1], 1.2),
        };
        if (by_box) area = .{ .x = box.x + area.x * box.width, .y = box.y + area.y * box.height, .width = area.width * box.width, .height = area.height * box.height };
        if (!(area.width > 0 and area.height > 0)) return;
        try to.add(.clip_rect, .{ .shape = .{ .rect = listed(area) } });
        const moved = self.moved;
        defer self.moved = moved;
        if (contents_by_box) try self.move(Matrix.identity.translate(box.x, box.y).scale(box.width, box.height));
        self.patterns += 1;
        defer self.patterns -= 1;
        try self.inside(mask, .container);
        if (contents_by_box) try to.pop();
        try to.pop();
    }

    /// The clipPath element that `value`, of `node`'s style, names, if its children are not one outline together: a text is in it, or something with a clip path of its own, or it has one itself.
    pub fn sheetOfClip(self: *Painter, node: *NodeBase, value: css.style_values.Value) ?*NodeBase {
        if (value == .keyword or value == .shape) return null;
        const clip = Drawing.referenced(node, value, .clip_path) orelse return null;
        if (self.isIn(clip)) return null;
        return if (self.isManifold(clip) catch false) clip else null;
    }

    fn isManifold(self: *Painter, clip: *NodeBase) Error!bool {
        const drawing = self.drawing;
        if (try self.isClipped(clip)) return true;
        var child = clip.firstChild();
        var count: usize = 0;
        var has_holes = false;
        while (child) |one| : (child = one.next_sibling) {
            const drawn = (try drawing.clipChild(one)) orelse continue;
            if (drawing.kindOf(drawn) == .text or try self.isClipped(one) or one != drawn and try self.isClipped(drawn)) return true;
            const held = (try drawing.styleOf(drawn)) orelse continue;
            defer held.release();
            count += 1;
            has_holes = has_holes or held.style.keyword(.clip_rule) == .evenodd;
        }
        // (Each has its own rule, and the hole of one is where another one is.)
        return has_holes and count > 1;
    }

    /// Whether the walk is in the clipPath element `clip` already: "a reference to ... itself ... is an error" (Masking 1 6), and that one is as if it were not there.
    fn isIn(self: *const Painter, clip: *NodeBase) bool {
        return std.mem.indexOfScalar(*NodeBase, self.clips.items, clip) != null;
    }

    fn isClipped(self: *Painter, node: *NodeBase) Error!bool {
        const held = (try self.drawing.styleOf(node)) orelse return false;
        defer held.release();
        return held.style.get(.clip_path) != .keyword;
    }

    /// Such a one, on a sheet of its own: what is drawn on it is what is inside.
    pub const ClipSheet = struct {
        painter: *Painter,
        clip: *NodeBase,
        clipped: Drawing.Clipped,

        pub fn cut(self: *const ClipSheet) box_picture.Cut {
            return .{ .context = self, .draw = draw };
        }

        fn draw(context: *const anyopaque, _: *dl.Builder) box_picture.Error!void {
            const self: *const ClipSheet = @ptrCast(@alignCast(context));
            return self.painter.clipContents(self.clip, self.clipped, 0) catch |err| return if (err == error.TooLarge) error.TooLarge else error.OutOfMemory;
        }
    };

    /// What is inside the clipPath element `clip`, in black: each child with its `clip-rule`, within its own clip path, and all of that within the element's own (Masking 1 6.1).
    fn clipContents(self: *Painter, clip: *NodeBase, clipped: Drawing.Clipped, depth: u8) Error!void {
        const drawing = self.drawing;
        const to = self.to;
        if (depth == 8) return;
        try self.clips.append(self.scratch, clip);
        defer _ = self.clips.pop();
        const matrix = (try drawing.clipMatrix(clipped, clip)) orelse return;
        const own = (try drawing.styleOf(clip)) orelse return;
        defer own.release();
        const around = try self.clipAround(clip, own.style.get(.clip_path), clipped);
        try self.move(Matrix.identity.translate(self.corner[0], self.corner[1]).multiply(matrix));
        const before = .{ self.as_clip, self.in_marker };
        self.as_clip = true;
        self.in_marker = true;
        defer self.as_clip, self.in_marker = before;
        const corner = self.corner;
        self.corner = .{ 0, 0 };
        var child = clip.firstChild();
        while (child) |one| : (child = one.next_sibling) {
            const drawn = (try drawing.clipChild(one)) orelse continue;
            const held = (try drawing.styleOf(drawn)) orelse continue;
            defer held.release();
            if (held.style.keyword(.visibility) != .visible) continue;
            const kind = drawing.kindOf(drawn);
            try self.move(try drawing.childMatrix(one, drawn));
            const theirs = try self.clipAround(drawn, held.style.get(.clip_path), .{ .node = drawn });
            try self.shape(drawn, kind, held.style);
            try self.endClip(theirs, .{ .node = drawn }, depth);
            try to.pop();
        }
        self.corner = corner;
        try to.pop();
        try self.endClip(around, clipped, depth);
    }

    const Opened = struct { count: u32 = 0, sheet: ?*NodeBase = null };

    /// Begins the clip path `value` of `node`'s style around what comes, for `clipped`; `endClip` ends it.
    fn clipAround(self: *Painter, node: *NodeBase, value: css.style_values.Value, clipped: Drawing.Clipped) Error!Opened {
        if (value == .keyword) return .{};
        if (value == .shape) {
            var path: canvas_path.Path = .{};
            defer path.deinit(self.drawing.allocator);
            const rule = try self.drawing.basicShape(clipped, value.shape, &path);
            try self.to.add(.clip_path, .{ .path = try box_paint.pathOf(self.to, path.commands.items), .rule = if (rule == .evenodd) .evenodd else .nonzero });
            return .{ .count = 1 };
        }
        if (self.sheetOfClip(node, value)) |sheet| {
            try self.to.add(.layer, .{ .bounds = .of(-1e6, -1e6, 2e6, 2e6) });
            return .{ .count = 1, .sheet = sheet };
        }
        return .{ .count = @intFromBool(try self.clipElement(node, value, clipped)) };
    }

    fn endClip(self: *Painter, opened: Opened, clipped: Drawing.Clipped, depth: u8) Error!void {
        if (opened.sheet) |clip| {
            try self.to.add(.layer, .{ .bounds = .of(-1e6, -1e6, 2e6, 2e6), .mode = .destination_in });
            try self.clipContents(clip, clipped, depth + 1);
            try self.to.pop();
        }
        for (0..opened.count) |_| try self.to.pop();
    }

    /// A clip by the clipPath element that `value` names (CSS Masking 1 6), as one path: false where it names none. (`sheetOfClip` is for those that are more.)
    pub fn clipElement(self: *Painter, node: *NodeBase, value: css.style_values.Value, clipped: Drawing.Clipped) Error!bool {
        const drawing = self.drawing;
        const clip = Drawing.referenced(node, value, .clip_path) orelse return false;
        if (self.isIn(clip)) return false;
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
        if (kind == .image) return if (self.as_clip) {} else self.picture(node, style);
        // (What is in a foreignObject are boxes of the layout's.)
        if (!kind.isShape()) return;
        var room: canvas_path.Path = .{};
        defer room.deinit(drawing.allocator);
        const commands = (try drawing.commandsOf(node, kind, style, &room)) orelse return;
        for (paintOrder(style)) |part| switch (part) {
            // "line elements are never filled" (10.5).
            .fill => if (kind != .line) if (try self.paintOf(node, style, .fill, .fill_opacity)) |with| {
                const path = try box_paint.pathOf(self.to, commands);
                const rule = if (self.as_clip) style.keyword(.clip_rule) else style.keyword(.fill_rule);
                try self.to.add(.fill_path, .{ .path = path, .rule = if (rule == .evenodd) .evenodd else .nonzero, .paint = with });
            },
            .stroke => try self.stroke(node, style, commands),
            .markers => if (!self.in_marker) try self.markers(node, kind, style),
        };
    }

    const Part = enum { fill, stroke, markers };

    /// 13.8: "paint-order: normal: the element is painted with the standard order of painting operations: the fill is painted first, then its stroke and finally its markers", and those that are named come
    /// before the others.
    fn paintOrder(style: *const ComputedStyle) [3]Part {
        const value = style.get(.paint_order);
        var names = std.mem.tokenizeScalar(u8, switch (value) {
            .keyword => |keyword| keyword.name(),
            .text => |text| text.bytes,
            else => "",
        }, ' ');
        var out: [3]Part = undefined;
        var count: usize = 0;
        while (names.next()) |name| if (std.meta.stringToEnum(Part, name)) |part| {
            out[count] = part;
            count += 1;
            if (count == out.len) return out;
        };
        const named = count;
        for (std.enums.values(Part)) |part| if (std.mem.indexOfScalar(Part, out[0..named], part) == null) {
            out[count] = part;
            count += 1;
        };
        return out;
    }

    /// The markers of a shape (13.7).
    fn markers(self: *Painter, node: *NodeBase, kind: svg_geometry.Kind, style: *const ComputedStyle) Error!void {
        const drawing = self.drawing;
        const all = try drawing.markersOf(node, kind, style);
        defer drawing.allocator.free(all);
        self.in_marker = true;
        defer self.in_marker = false;
        const before = .{ self.moved, self.context };
        defer self.moved, self.context = before;
        if (all.len != 0) try self.enter(node);
        for (all) |*marker| {
            // (8.6: a `viewBox` with a width or a height of zero.)
            if (!drawing.showsAnything(marker.element)) continue;
            self.moved = before[0];
            try self.move(marker.placed);
            const clip = try drawing.clipOf(marker.element, .{ .width = marker.size[0], .height = marker.size[1] });
            if (clip) |own| try self.to.add(.clip_rect, .{ .shape = .{ .rect = listed(own) } });
            try self.move(marker.view);
            try self.inside(marker.element, .container);
            try self.to.pop();
            if (clip != null) try self.to.pop();
            try self.to.pop();
        }
    }

    /// An `image` element (12.3): its picture in the rectangle that it has, as its `preserveAspectRatio` says.
    fn picture(self: *Painter, node: *NodeBase, style: *const ComputedStyle) Error!void {
        const picturing = self.picturing orelse return;
        const element = node.instance();
        const image = image_sources.svgPicture(element) orelse try picturing.broughtBy(element) orelse return;
        const document = node.documentInstance() orelse return;
        const before = .{ picturing.as_stored, picturing.is_dark };
        picturing.as_stored, picturing.is_dark = .{ style.keyword(.image_orientation) == .none, style.flags.used_color_scheme == .dark };
        defer picturing.as_stored, picturing.is_dark = before;
        const own = try picturing.imageOf(element, image, document, self.to) orelse return;
        const around = (try self.drawing.bounds(node, .identity, .{ .fill = true })) orelse return;
        const box: Rect = .{ .x = around.left, .y = around.top, .width = around.right - around.left, .height = around.bottom - around.top };
        if (!(box.width > 0 and box.height > 0)) return;
        const width, const height = box_paint.Picturing.sizeFor(&own, .{ box.width, box.height });
        if (!(width > 0 and height > 0)) return;
        const ratio = svg_reflection.preserveAspectRatio(element, .animated);
        const by = Drawing.fitted(ratio, .{ .x = 0, .y = 0, .width = width, .height = height }, box.width, box.height);
        const is_cut = ratio.meet_or_slice == .slice and ratio.@"align" != .none and style.keyword(.overflow_x) != .visible;
        if (is_cut) try self.to.add(.clip_rect, .{ .shape = .{ .rect = listed(box) } });
        switch (own.what) {
            .pixels => |pixels| {
                const at: dl.Rect = .{ .x = number(box.x + by.e), .y = number(box.y + by.f), .width = number(width * by.a), .height = number(height * by.d) };
                try self.to.add(.image, .{ .image = pixels.image, .source = .of(0, 0, @floatCast(width), @floatCast(height)), .target = at, .sampling = box_picture.images.samplingOf(style) });
            },
            // (With `none` it is as large as its own ratio has it, and stretched: its root's `preserveAspectRatio` has no say in that, 12.3.)
            .drawing => |file| {
                try self.move(Matrix.identity.translate(box.x + by.e, box.y + by.f).scale(by.a, by.d));
                try picturing.drawFile(@ptrCast(@alignCast(file)), self.drawing.allocator, self.scratch, self.writer, self.to, .of(0, 0, number(width), number(height)));
                try self.to.pop();
            },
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

    /// How much is seen of what is in `element`, one of a text's, by the `opacity` of that and of those around it in the text. (APPROXIMATION: each letter is so by itself, and its edge apart from its
    /// inside, where a group is one picture.)
    fn opacityIn(self: *Painter, element: *NodeBase) Error!f64 {
        var out: f64 = 1;
        var at = element;
        while (self.drawing.kindOf(at) != .text) : (at = svg_fragments.elementAbove(at) orelse return out) {
            const held = (try self.drawing.styleOf(at)) orelse continue;
            defer held.release();
            out *= std.math.clamp(try box_picture.lengths.number(self.scratch, held.style.get(.opacity)) orelse 1, 0, 1);
        }
        return out;
    }

    /// The style that `node` is painted with.
    fn styleOf(self: *Painter, node: *NodeBase) Error!?@import("style/engine.zig").HeldStyle {
        const held = (try self.drawing.styleOf(node)) orelse return null;
        if (self.picturing) |picturing| if (picturing.seen) |*seen| return try seen.of(node.instance(), null, held);
        return held;
    }

    fn lettersOf(self: *Painter, writer: *const platform.LetterWriter, text: *const svg_text.Text, run: *const svg_text.Text.Run, first: usize, end: usize) Error!void {
        const held = (try self.styleOf(run.element)) orelse return;
        defer held.release();
        const style = held.style;
        if (style.keyword(.visibility) != .visible) return;
        self.seen_through = if (self.as_clip) 1 else try self.opacityIn(run.element);
        defer self.seen_through = 1;
        var ink: platform.LetterWriter.Ink = .{ .fill = try self.paintOf(run.element, style, .fill, .fill_opacity) orelse .of(dl.Color.black.withAlpha(0)), .stroke_first = strokeIsFirst(style) };
        if (try self.paintOf(run.element, style, .stroke, .stroke_opacity)) |with| if (try self.drawing.lineOf(run.element, style)) |line| {
            ink.stroke = with;
            ink.stroke_width = line.width;
        };
        const data = character_data.dataOf(run.node.registeredInstance() orelse return) orelse return;
        const transform = style.textTransform();
        // (All of the text: which letters begin a word is to be seen in that alone.)
        var shown: shown_text.Shown = .{};
        if (!transform.isNone()) try shown.of(self.scratch, data, transform, selector_matching.languageOf(run.element), .{});
        const all = try self.scratch.alloc(platform.LetterWriter.PlacedLetter, end - first);
        var count: usize = 0;
        for (first..end) |i| {
            const letter = &text.letters[i];
            if (letter.hidden) continue;
            var own = data[text.from[i].first..text.from[i].end];
            // (White space that is kept is a space: svg_geometry.zig `addText`.)
            if (own.len == 1 and std.ascii.isWhitespace(own[0])) continue;
            if (!transform.isNone()) {
                const starts = shown.starts.items;
                own = if (starts.len == 0) shown.text.items[text.from[i].first..text.from[i].end] else shown.text.items[starts[text.from[i].first]..starts[text.from[i].end]];
            }
            const turn = letter.rotation(text.mode);
            const way = std.math.degreesToRadians(turn);
            // From where its place is, with its own up as up: its baseline, and one that stands upright in a vertical line has that in its middle.
            const down = if (letter.upright) (letter.advance + letter.longer * (run.ascent - run.descent)) / 2 else run.drop;
            const across = if (letter.upright) (run.ascent - run.descent) / 2 - run.drop - run.size / 2 else 0;
            all[count] = .{ .text = .from(own), .x = letter.x + across * @cos(way) - down * @sin(way), .y = letter.y + across * @sin(way) + down * @cos(way), .turn = turn, .wider = if (letter.upright) 1 else letter.longer, .taller = if (letter.upright) letter.longer else 1 };
            if (letter.goesLeft() and !letter.upright) {
                all[count].goes_left = true;
                all[count].x += letter.advance * @cos(way);
                all[count].y += letter.advance * @sin(way);
            }
            if (joining.isJoining(firstOf(own))) {
                if (i != 0) all[count].before = joinedTo(text, i - 1);
                if (i + 1 < text.letters.len) all[count].behind = joinedTo(text, i + 1);
            }
            count += 1;
        }
        if (count == 0) return;
        const asked = layout_source.textStyle(self.drawing.svg, style);
        if (!self.as_clip and style.get(.text_shadow) == .text_shadow) try self.shadows(writer, &asked, all[0..count], &ink, style);
        if (!writer.write(writer.context, &asked, all.ptr, @intCast(count), &ink)) return error.OutOfMemory;
    }

    /// The character that letter `i` of a text begins with, for one beside it that may be joined to it.
    fn joinedTo(text: *const svg_text.Text, i: usize) u21 {
        const from = &text.from[i];
        const data = character_data.dataOf(text.runs[from.run].node.registeredInstance() orelse return 0) orelse return 0;
        return if (from.end <= data.len) firstOf(data[from.first..from.end]) else 0;
    }

    fn firstOf(shown: []const u8) u21 {
        var characters = infra.wtf8.codePoints(shown);
        return characters.next() orelse 0;
    }

    /// The shadows of `letters`, the last one under the others (CSS Text Decoration 4 4.1): each of what is painted of them, their insides or their edges or both.
    noinline fn shadows(self: *Painter, writer: *const platform.LetterWriter, asked: *const platform.LayoutStyle, letters_: []const platform.LetterWriter.PlacedLetter, ink: *const platform.LetterWriter.Ink, style: *const ComputedStyle) Error!void {
        const all = style.get(.text_shadow).text_shadow.items;
        var i = all.len;
        while (i > 0) {
            i -= 1;
            const shadow = &all[i];
            var numbers_: [3]f64 = @splat(0);
            for (shadow.lengths[0..shadow.count], numbers_[0..shadow.count]) |length, *to| to.* = try box_picture.lengths.of(self.scratch, length, 0) orelse 0;
            const color = if (shadow.color) |own| try box_picture.color.within(self.scratch, style, own) else box_picture.color.used(style, .color);
            if (color.alpha == 0) continue;
            var under = ink.*;
            const none: dl.Color = dl.Color.black.withAlpha(0);
            under.fill = .of(if (ink.fill.kind == .color and ink.fill.color.alpha == 0) none else color);
            under.stroke = .of(color);
            const blurs = numbers_[2] > 0;
            if (blurs) {
                const sigma = number(numbers_[2] / 2);
                try self.to.add(.layer, .{ .bounds = .of(-1e6, -1e6, 2e6, 2e6), .filters = try self.to.filtersOf(&.{.{ .kind = .blur, .numbers = @as([2]f32, .{ sigma, sigma }) ++ @as([18]f32, @splat(0)) }}) });
            }
            try self.move(Matrix.identity.translate(numbers_[0], numbers_[1]));
            if (!writer.write(writer.context, asked, letters_.ptr, @intCast(letters_.len), &under)) return error.OutOfMemory;
            try self.to.pop();
            if (blurs) try self.to.pop();
        }
    }

    fn strokeIsFirst(style: *const ComputedStyle) bool {
        const order = paintOrder(style);
        return std.mem.indexOfScalar(Part, &order, .stroke).? < std.mem.indexOfScalar(Part, &order, .fill).?;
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
        if (self.as_clip) return if (which == .fill) .of(.black) else null;
        const given = try box_picture.lengths.number(self.scratch, style.get(opacity)) orelse 1;
        const alpha: f32 = @floatCast(std.math.clamp(given, 0, 1) * self.seen_through);
        return if (alpha == 0) null else self.paintWith(node, style, which, alpha, .identity);
    }

    /// The same without the opacity that it says itself. `space`: the coordinates of `node`, in those that what is painted has.
    fn paintWith(self: *Painter, node: *NodeBase, style: *const ComputedStyle, which: Longhand, alpha: f32, space: Matrix) Error!?dl.Paint {
        const value = style.get(which);
        switch (value) {
            .keyword => |keyword| switch (keyword) {
                .none => return null,
                .context_fill, .context_stroke => return self.paintOfContext(if (keyword == .context_fill) .fill else .stroke, alpha),
                else => {},
            },
            .paint, .text => {
                if (Drawing.referenced(node, if (value == .paint) value.paint.url else value, .paint)) |element| switch (try self.server(node, element, alpha, space)) {
                    .paint => |paint_| return paint_,
                    .nothing => return null,
                    .invalid => {},
                };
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

    /// "The same paint as" the fill or the stroke of the context element: a gradient or a pattern has "the same coordinate space" as there, so that it goes on through all of the markers of a
    /// shape. Nothing where there is none.
    fn paintOfContext(self: *Painter, which: Longhand, alpha: f32) Error!?dl.Paint {
        const context = self.context orelse return null;
        const back = self.moved.invert() orelse return null;
        const held = (try self.drawing.styleOf(context.node)) orelse return null;
        defer held.release();
        self.context = context.outer;
        defer self.context = context;
        return self.paintWith(context.node, held.style, which, alpha, back.multiply(context.moved));
    }

    /// What a paint server comes to: `invalid` where the colour behind it in the property is taken, "if the paint server is not valid" (13.2). So Chrome 160 and Safari 27.3 take it for a pattern
    /// with nothing in it or no size, for a box without one and for a matrix that has no inverse; Firefox 162 not for the last of these. A gradient with no stops is `none` in all three (14.2.4).
    const Served = union(enum) { paint: dl.Paint, nothing, invalid };

    /// A gradient of the drawing for what `node` has (14.2), or a pattern.
    fn server(self: *Painter, node: *NodeBase, element: *NodeBase, alpha: f32, space: Matrix) Error!Served {
        const drawing = self.drawing;
        const name = (element_data.ofNode(element) orelse return .invalid).name;
        if (name.is(.svg, "pattern")) return self.pattern(node, element, alpha, space);
        const is_linear = name.is(.svg, "linearGradient");
        if (!is_linear and !name.is(.svg, "radialGradient")) return .invalid;
        const chain = try self.templates(element);
        // 14.2.4: "this element has no defined gradient stops, and the referenced element does".
        var stops = try self.stopsOf(chain);
        if (stops.len == 0) return .nothing;
        const last = stops[stops.len - 1].color;
        const alone_: Served = .{ .paint = .of(last.withAlpha(last.alpha * alpha)) };
        const by_box = !std.mem.eql(u8, textIn(chain, "gradientUnits") orelse "", "userSpaceOnUse");
        var matrix: Matrix = .identity;
        var size: [2]f64 = .{ 1, 1 };
        if (by_box) {
            const box = ((try drawing.bounds(node, .identity, .{})) orelse return .invalid).rect();
            // 8.11: "when the geometry of the applicable element has no width or no height ... the given effect ... will be ignored".
            if (!(box.width > 0 and box.height > 0)) return .invalid;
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
        if (matrix.invert() == null) return .invalid;
        if (stops.len == 1) return alone_;
        if (try drawing.styleOf(element)) |held| {
            defer held.release();
            if (held.style.keyword(.color_interpolation) == .linearrgb) stops = try box_picture.gradients.byLight(self.scratch, stops);
        }
        matrix = space.multiply(matrix);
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
            if (x1 == x2 and y1 == y2) return alone_;
            return .{ .paint = try self.to.gradient(.{ .kind = .linear, .spread = how, .from = .{ .x = number(x1), .y = number(y1) }, .to = .{ .x = number(x2), .y = number(y2) }, .premultiplied = .no, .matrix = m }, stops, alpha) };
        }
        const cx = try self.lengthIn(chain, "cx", by_box, size[0], 0.5);
        const cy = try self.lengthIn(chain, "cy", by_box, size[1], 0.5);
        const r = try self.lengthIn(chain, "r", by_box, diagonal, 0.5);
        // "A value of zero will cause the area to be painted as a single color using the color and opacity of the last gradient stop."
        if (!(r > 0)) return alone_;
        // "If attribute fx is not specified, fx will coincide with the presentational value of cx".
        const fx = if (textIn(chain, "fx") != null) try self.lengthIn(chain, "fx", by_box, size[0], 0) else cx;
        const fy = if (textIn(chain, "fy") != null) try self.lengthIn(chain, "fy", by_box, size[1], 0) else cy;
        const fr = try self.lengthIn(chain, "fr", by_box, diagonal, 0);
        // (Two circles that are one have the first colour in them and the last one around: Chrome, Firefox and Safari. A canvas paints nothing then.)
        const is_one = fx == cx and fy == cy and fr == r;
        return .{ .paint = try self.to.gradient(.{
            .kind = .radial,
            .spread = how,
            .from = .{ .x = number(fx), .y = number(fy) },
            .to = .{ .x = number(cx), .y = number(cy) },
            .from_radius = number(@max(0, fr) * @as(f64, if (is_one) 1 - 1e-5 else 1)),
            .to_radius = number(r),
            .premultiplied = .no,
            .matrix = m,
        }, stops, alpha) };
    }

    /// A `pattern` (14.3): its contents as a tile, of the first of its chain that has any.
    fn pattern(self: *Painter, node: *NodeBase, element: *NodeBase, alpha: f32, space: Matrix) Error!Served {
        const drawing = self.drawing;
        if (self.patterns >= dl.max_pattern_level) return .nothing;
        const chain = try self.templates(element);
        const holder = for (chain) |one| {
            if (one.firstElementChild() != null) break one;
        } else return .invalid;
        const by_box = !std.mem.eql(u8, textIn(chain, "patternUnits") orelse "", "userSpaceOnUse");
        const contents_by_box = std.mem.eql(u8, textIn(chain, "patternContentUnits") orelse "", "objectBoundingBox");
        const size = try drawing.viewportAround(node);
        var box: Rect = .{};
        if (by_box or contents_by_box) {
            box = ((try drawing.bounds(node, .identity, .{})) orelse return .invalid).rect();
            if (!(box.width > 0 and box.height > 0)) return .invalid;
        }
        var tile: Rect = .{
            .x = try self.lengthIn(chain, "x", by_box, size[0], 0),
            .y = try self.lengthIn(chain, "y", by_box, size[1], 0),
            .width = try self.lengthIn(chain, "width", by_box, size[0], 0),
            .height = try self.lengthIn(chain, "height", by_box, size[1], 0),
        };
        if (by_box) tile = .{ .x = box.x + tile.x * box.width, .y = box.y + tile.y * box.height, .width = tile.width * box.width, .height = tile.height * box.height };
        // "A value of zero disables rendering of the element (i.e., no paint is applied)."
        if (!(tile.width > 0 and tile.height > 0)) return .invalid;
        // (So does one of zero in its `viewBox`, 8.6.)
        for (chain) |one| if (svg_reflection.text(one.instance(), "viewBox", .animated) != null) {
            if (!drawing.showsAnything(one)) return .invalid;
            break;
        };
        var matrix: Matrix = .identity;
        for (chain) |one| {
            const held = (try drawing.styleOf(one)) orelse continue;
            defer held.release();
            if (!css.used_transform.transforms(held.style)) continue;
            matrix = try drawing.withOwnTransform(one, matrix, size);
            break;
        }
        if (matrix.invert() == null) return .invalid;
        matrix = space.multiply(matrix);
        const to = self.to;
        try to.beginPattern();
        self.patterns += 1;
        defer self.patterns -= 1;
        const before = .{ self.moved, self.context };
        defer self.moved, self.context = before;
        self.context = null;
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
        return .{ .paint = try to.endPattern(.{
            .tile = listed(tile),
            .step = .{ .x = number(tile.width), .y = number(tile.height) },
            .matrix = .{ .a = number(matrix.a), .b = number(matrix.b), .c = number(matrix.c), .d = number(matrix.d), .e = number(matrix.e), .f = number(matrix.f) },
        }, alpha) };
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
            // (By the box too: an inch is 96 boxes wide.)
            return svg_lengths.toUserUnits64(length, .{ .element = one.instance() });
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
