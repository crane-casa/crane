//! What was drawn on a 2D context's bitmap since somebody last looked at its pixels: a list, which becomes pixels when `getImageData`, `toDataURL`, another canvas or a picture of
//! the page asks for them (`OutputBitmap.painted`). Most of what a page draws nobody ever looks at here, where there is no screen, and a chart that is drawn again for each
//! answer begins with a `clearRect` of everything: that forgets the list, and what was on it costs no more than being kept.
//!
//! An entry has how it is drawn as it was then (`Look`): the matrix, the clip, the colour. What the next one has alike it has once.
//!
//! The list has a bound (`most_ops` and the others beside it): when it is as long as that, it is painted.
//!
//! The painting itself is the raster's (src/picture/raster). What HTML says around it is here (4.12.5.1.21, the drawing model): a shadow under what throws it, the operator between
//! the two of them and what is there, the clip around all of it.

const std = @import("std");
const Allocator = std.mem.Allocator;
const dl = @import("display_list");
const raster = @import("raster");
const enums = @import("enums");
const invariant = @import("invariant");
const dropping = @import("dropping");
const glyphs = @import("glyphs");
const box_picture = @import("box_picture");
const platform = @import("platform");
const canvas_2d = @import("canvas_2d.zig");
const canvas_colors = @import("canvas_colors.zig");
const canvas_path = @import("canvas_path.zig");
const image_sources = @import("image_sources.zig");
const layout_source = @import("layout_source.zig");
const svg_filter = @import("svg_filter.zig");
const Clip = canvas_2d.Clip;
const Color = canvas_2d.Color;
const Context2D = canvas_2d.Context2D;
const KeptDrawing = @import("kept_drawing.zig").KeptDrawing;
const OutputBitmap = image_sources.OutputBitmap;
const Transform = canvas_path.Transform;

const Kind = enum(u8) {
    /// `what` is a path, in the canvas's own pixels.
    fill,
    /// `what` is a path, in them or in the matrix's own coordinates (`Line.is_own_space`).
    stroke,
    /// `what` is where four numbers are: a rectangle under the look's matrix.
    fill_rect,
    clear_rect,
    /// `what` is one of `texts`.
    fill_text,
    stroke_text,
    /// `what` is one of `images`.
    image,
};

/// A picture that is held by the list, the part of it and the rectangle under the look's matrix.
const KeptImage = struct { of: image_sources.Later, from: dl.Rect, on: dl.Rect };

const Op = struct {
    kind: Kind,
    rule: enum(u8) { nonzero, evenodd } = .nonzero,
    look: u32,
    /// Of `lines`, for a stroke, one of a text too.
    line: u32 = 0,
    what: u32,
};

/// A fill's or a stroke's colours.
const Paint = union(enum) { color: Color, gradient: u32, pattern: u32 };

const Shadow = struct {
    x: f64 = 0,
    y: f64 = 0,
    blur: f64 = 0,
    color: Color = .transparent_black,
};

/// What holds for an entry besides its shape.
const Look = struct {
    transform: Transform,
    /// Held by the list.
    clip: ?*Clip,
    paint: Paint,
    alpha: f64,
    /// Of `canvas_2d.operators`.
    operator: u8,
    /// Of no colour where there is none.
    shadow: Shadow,
    /// Of `filters`; and the list that their steps are in, where `filter` elements are among them: one of `lists`.
    filters: dl.Range = .{},
    list: ?*const dl.List = null,
    /// Of a pattern: whether its picture is made larger smoothly (`imageSmoothingEnabled`).
    is_smooth: bool = true,
};

const Line = struct {
    width: f32,
    miter_limit: f32,
    cap: dl.Cap,
    join: dl.Join,
    dash_offset: f32,
    /// Of `numbers`.
    dashes: dl.Range,
    /// The path is in the coordinates that the line is in, under the look's matrix; else in the canvas's pixels, which the matrix leads back from.
    is_own_space: bool,
};

/// A text to be drawn, in the style that its context measures it in.
pub const Text = struct {
    browser: *platform.BrowserPlatform,
    /// As it is shown: with spaces for all white space (`html.canvas_text`).
    shown: []const u8,
    x: f64,
    y: f64,
    /// "If maxWidth was provided", a number above 0.
    max_width: ?f64,
    anchor: Anchor,
};

/// Which point of a text stands where it is drawn (4.12.5.1.5, the text preparation algorithm, step 10), its direction taken into account.
pub const Anchor = struct {
    across: enum { left, center, right },
    down: enums.CanvasTextBaseline,

    /// How far it is from where the text begins, and how high over the alphabetic baseline.
    pub fn of(self: Anchor, font_size: f64, measured: *const platform.TextInk) canvas_path.Point {
        const em_descent = font_size - measured.em_ascent;
        return .{
            .x = switch (self.across) {
                .left => 0,
                .center => measured.width / 2,
                .right => measured.width,
            },
            .y = switch (self.down) {
                ._alphabetic_ => 0,
                ._top_ => measured.em_ascent,
                ._hanging_ => measured.hanging,
                ._middle_ => (measured.em_ascent - em_descent) / 2,
                ._ideographic_ => measured.ideographic,
                ._bottom_ => -em_descent,
            },
        };
    }
};

const KeptText = struct {
    /// Held by the list.
    style: *canvas_2d.TextStyle,
    /// Its `shown` is `len` bytes of the list's `letters`, from `start` on.
    text: Text,
    start: u32,
    len: u32,
};

const Pattern = struct { image: *PatternImage, repeats: [2]bool, matrix: dl.Matrix };

/// `dl.Verb` and one more.
const Verb = enum(u8) {
    move = @backingInt(dl.Verb.move),
    line = @backingInt(dl.Verb.line),
    quad = @backingInt(dl.Verb.quad),
    cubic = @backingInt(dl.Verb.cubic),
    close = @backingInt(dl.Verb.close),
    /// Eight numbers: the six of the matrix, the angle that it begins at and how far it goes.
    arc,
};

/// The picture of a CanvasPattern, as it was when that was made: the pattern's own, and that of each list that has it. OWNED by its references.
pub const PatternImage = struct {
    allocator: Allocator,
    references: usize = 1,
    width: u32,
    height: u32,
    pixels: []u8,
    is_multiplied: bool,
    space: canvas_colors.Space,

    /// Null for one of nothing: a pattern of it paints nothing.
    pub fn copyOf(allocator: Allocator, source: image_sources.ImageSource) Allocator.Error!?*PatternImage {
        if (source.pixels.len == 0) return null;
        const self = try allocator.create(PatternImage);
        errdefer allocator.destroy(self);
        self.* = .{ .allocator = allocator, .width = source.width, .height = source.height, .pixels = try allocator.dupe(u8, source.pixels), .is_multiplied = source.alpha == .premultiplied, .space = source.space };
        return self;
    }

    pub fn retain(self: *PatternImage) *PatternImage {
        self.references += 1;
        return self;
    }

    pub fn release(self: *PatternImage) void {
        self.references -= 1;
        if (self.references != 0) return;
        self.allocator.free(self.pixels);
        self.allocator.destroy(self);
    }
};

pub const Drawing = struct {
    allocator: Allocator,
    /// The colour space of the bitmap.
    space: canvas_colors.Space = .srgb,
    ops: std.ArrayList(Op) = .empty,
    looks: std.ArrayList(Look) = .empty,
    lines: std.ArrayList(Line) = .empty,
    paths: std.ArrayList(struct { verbs: dl.Range, numbers: dl.Range }) = .empty,
    verbs: std.ArrayList(Verb) = .empty,
    /// The points of paths, the sides of rectangles, dashes.
    numbers: std.ArrayList(f32) = .empty,
    gradients: std.ArrayList(dl.Gradient) = .empty,
    stops: std.ArrayList(dl.Stop) = .empty,
    patterns: std.ArrayList(Pattern) = .empty,
    texts: std.ArrayList(KeptText) = .empty,
    images: std.ArrayList(KeptImage) = .empty,
    letters: std.ArrayList(u8) = .empty,
    filters: std.ArrayList(dl.Filter) = .empty,
    /// The filter and the font that the last of them were made of, and which they are.
    filtered: std.ArrayList(u8) = .empty,
    last_filters: dl.Range = .{},
    /// The steps of the `filter` elements that were named, each time that they were others, and which filters the last ones were.
    last_named: dl.Range = .{},
    lists: std.ArrayList(*dl.Owned) = .empty,
    /// The pixels of patterns that those have.
    lent: std.ArrayList([]u8) = .empty,
    /// None of those has a colour that nobody may know (canvas_filters.zig).
    is_clean: bool = true,
    /// The last looks of a fill and of a stroke, which the next one mostly has too.
    last: [2]?u32 = @splat(null),
    /// Another one each time that the list is empty again, for a path that knows which it is on it (`canvas_path.Path.kept`).
    round: u32 = 1,

    // As much as a megabyte, or a little more.
    const most_ops = 1 << 14;
    const most_looks = 1 << 11;
    const most_numbers = 1 << 17;
    const most_letters = 1 << 17;
    const most_lists = 1 << 6;

    pub fn deinit(self: *Drawing) void {
        self.forget();
        inline for (.{ "ops", "looks", "lines", "paths", "verbs", "numbers", "gradients", "stops", "patterns", "texts", "images", "letters", "filters", "filtered", "lists", "lent" }) |name| @field(self, name).deinit(self.allocator);
        self.* = undefined;
    }

    /// Nothing is on it, and nothing of it was painted. (Its memory stays for what comes next.)
    pub fn forget(self: *Drawing) void {
        for (self.looks.items) |*look| if (look.clip) |clip| clip.release();
        for (self.patterns.items) |*pattern| pattern.image.release();
        for (self.texts.items) |*text| text.style.release();
        for (self.images.items) |*image| image.of.steps.release(image.of.image);
        for (self.lists.items) |list| {
            list.deinit();
            self.allocator.destroy(list);
        }
        for (self.lent.items) |lent| self.allocator.free(lent);
        self.is_clean = true;
        inline for (.{ "ops", "looks", "lines", "paths", "verbs", "numbers", "gradients", "stops", "patterns", "texts", "images", "letters", "filters", "filtered", "lists", "lent" }) |name| dropping.all(&@field(self, name));
        self.last = @splat(null);
        self.round +%= 1;
    }

    pub fn isEmpty(self: *const Drawing) bool {
        return self.ops.items.len == 0;
    }

    // What is drawn.

    /// The fill steps' painting (4.12.5.1.13), of the context's own path or of a Path2D's.
    pub fn fill(self: *Drawing, context: *const Context2D, path: *canvas_path.Path, space: enum { canvas, own }, rule: enums.CanvasFillRule) Allocator.Error!void {
        const look = try self.lookOf(context, .fill) orelse return;
        const what = try self.pathOf(path, space == .canvas, if (space == .own) &context.drawing.transform else null) orelse return;
        return self.add(.{ .kind = .fill, .rule = if (rule == ._evenodd_) .evenodd else .nonzero, .look = look, .what = what });
    }

    /// The stroke steps'.
    pub fn stroke(self: *Drawing, context: *const Context2D, path: *canvas_path.Path, space: enum { canvas, own }) Allocator.Error!void {
        if (context.drawing.transform.invert() == null) return;
        const look = try self.lookOf(context, .stroke) orelse return;
        const what = try self.pathOf(path, space == .canvas, null) orelse return;
        return self.add(.{ .kind = .stroke, .look = look, .line = try self.lineOf(context, space == .own), .what = what });
    }

    pub fn fillRect(self: *Drawing, context: *const Context2D, rect: [4]f64) Allocator.Error!void {
        // 4.12.5.1.14: "If either w or h are zero, then return."
        if (rect[2] == 0 or rect[3] == 0) return;
        const look = try self.lookOf(context, .fill) orelse return;
        return self.add(.{ .kind = .fill_rect, .look = look, .what = try self.numbersOf(&rect) });
    }

    pub fn clearRect(self: *Drawing, context: *const Context2D, rect: [4]f64) Allocator.Error!void {
        if (rect[2] == 0 or rect[3] == 0 or !context.drawing.transform.isFiniteMatrix()) return;
        // (Of the look only the matrix and the clip count.)
        const look = try self.keepLook(.fill, .{
            .transform = context.drawing.transform,
            .clip = context.drawing.clip,
            .paint = .{ .color = .black },
            .alpha = 1,
            .operator = canvas_2d.source_over,
            .shadow = .{},
        });
        return self.add(.{ .kind = .clear_rect, .look = look, .what = try self.numbersOf(&rect) });
    }

    pub fn drawText(self: *Drawing, context: *const Context2D, kind: canvas_2d.StyleKind, text: Text) Allocator.Error!void {
        if (kind == .stroke and context.drawing.transform.invert() == null) return;
        const look = try self.lookOf(context, kind) orelse return;
        const line = if (kind == .stroke) try self.lineOf(context, true) else 0;
        const start: u32 = @intCast(self.letters.items.len);
        try self.letters.appendSlice(self.allocator, text.shown);
        try self.texts.append(self.allocator, .{ .style = context.text_style.?, .text = text, .start = start, .len = @intCast(text.shown.len) });
        const kept = &self.texts.items[self.texts.items.len - 1];
        _ = kept.style.retain();
        kept.text.shown = "";
        return self.add(.{ .kind = if (kind == .fill) .fill_text else .stroke_text, .look = look, .line = line, .what = @intCast(self.texts.items.len - 1) });
    }

    /// drawImage()'s, of an element's picture: it is decoded if this is ever painted.
    pub fn drawImage(self: *Drawing, context: *const Context2D, of: image_sources.Later, from: [4]f64, on: [4]f64) Allocator.Error!void {
        const look = try self.imageLook(context) orelse return;
        try self.images.append(self.allocator, .{ .of = of, .from = rectOf(from), .on = rectOf(on) });
        _ = of.steps.retain(of.image);
        return self.add(.{ .kind = .image, .look = look, .what = @intCast(self.images.items.len - 1) });
    }

    /// Whether it has an SVG picture whose file is to be read when it is painted: that makes a document, which nobody may in the middle of a page's picture (box_paint.zig `Picturing.waitForCanvas`).
    pub fn waitsForFiles(self: *const Drawing) bool {
        return for (self.images.items) |*image| {
            if (image.of.waits()) break true;
        } else false;
    }

    /// Reads them.
    pub fn readFiles(self: *const Drawing) void {
        for (self.images.items) |*image| image.of.prepare();
    }

    /// How a picture is drawn now: in its own colours.
    fn imageLook(self: *Drawing, context: *const Context2D) Allocator.Error!?u32 {
        const drawing = &context.drawing;
        if (!drawing.transform.isFiniteMatrix()) return null;
        if (modes[drawing.composite_operator] == .normal and drawing.filter == null and drawing.global_alpha == 0) return null;
        const through = try self.filtersOf(context);
        return try self.keepLook(.fill, .{
            .transform = drawing.transform,
            .clip = drawing.clip,
            .paint = .{ .color = .black },
            .alpha = drawing.global_alpha,
            .operator = drawing.composite_operator,
            .shadow = shadowOf(drawing),
            .filters = through.filters,
            .list = through.list,
            .is_smooth = drawing.image_smoothing_enabled,
        });
    }

    fn rectOf(of: [4]f64) dl.Rect {
        return .of(number(of[0]), number(of[1]), number(of[2]), number(of[3]));
    }

    fn add(self: *Drawing, op: Op) Allocator.Error!void {
        try self.ops.append(self.allocator, op);
    }

    /// It is as long as it may be.
    pub fn isFull(self: *const Drawing) bool {
        return self.ops.items.len >= most_ops or self.looks.items.len >= most_looks or self.numbers.items.len >= most_numbers or self.letters.items.len >= most_letters or self.lists.items.len >= most_lists;
    }

    // What an entry names.

    /// Null: nothing would be seen of it.
    fn lookOf(self: *Drawing, context: *const Context2D, kind: canvas_2d.StyleKind) Allocator.Error!?u32 {
        const drawing = &context.drawing;
        if (!drawing.transform.isFiniteMatrix()) return null;
        const mode = modes[drawing.composite_operator];
        const paint: Paint = switch (if (kind == .fill) drawing.fill_style else drawing.stroke_style) {
            .color => |color| .{ .color = color },
            .gradient => |gradient| .{ .gradient = try self.gradientOf(gradient) orelse return null },
            .pattern => |pattern| .{ .pattern = try self.patternOf(pattern) orelse return null },
        };
        // What cannot be seen changes nothing, but with an operator that clears, or a filter that makes something of nothing.
        if (mode == .normal and drawing.filter == null and (drawing.global_alpha == 0 or (paint == .color and paint.color.a == 0))) return null;
        const through = try self.filtersOf(context);
        return try self.keepLook(kind, .{
            .transform = drawing.transform,
            .clip = drawing.clip,
            .paint = paint,
            .alpha = drawing.global_alpha,
            .operator = drawing.composite_operator,
            .shadow = shadowOf(drawing),
            .filters = through.filters,
            .list = through.list,
            .is_smooth = paint != .pattern or drawing.image_smoothing_enabled,
        });
    }

    const Through = struct { filters: dl.Range = .{}, list: ?*const dl.List = null };

    /// The context's filter (4.12.5.1.20): its lengths are the canvas's pixels, whatever the matrix is, and an `em` is of the context's font.
    fn filtersOf(self: *Drawing, context: *const Context2D) Allocator.Error!Through {
        const drawing = &context.drawing;
        const text = drawing.filter orelse return .{};
        const font = drawing.font orelse canvas_2d.DrawingState.initial_font;
        if (std.ascii.findIgnoreCase(text, "url(") != null) return self.elementsOf(context, text, font);
        return .{ .filters = try self.functionsOf(text, font) };
    }

    /// One that names `filter` elements: "If the value of the current filter is a string parseable as a <filter-value-list> with a reference to an SVG filter in the same document, and this SVG
    /// filter changes, then the changed filter is used for the next draw operation."
    fn elementsOf(self: *Drawing, context: *const Context2D, text: []const u8, font: []const u8) Allocator.Error!Through {
        const find = image_sources.installed().canvas_filters orelse return .{};
        const owner = context.owner orelse return .{};
        var arena: std.heap.ArenaAllocator = .init(self.allocator);
        defer arena.deinit();
        const style = try canvas_2d.styleOf(self.allocator, &.{ .{ "font", font }, .{ "filter", text } });
        defer style.destroy();
        var builder: dl.Builder = .init(self.allocator);
        defer builder.deinit();
        var paints: Paints = .{ .drawing = self, .context = context };
        const found = find(owner.instance, style, &.{
            .size = .{ @floatFromInt(context.bitmap.width), @floatFromInt(context.bitmap.height) },
            .is_clean = context.bitmap.origin_clean,
            .paints = .{ .context = &paints, .of = Paints.of },
        }, &builder, arena.allocator()) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.TooLarge => return .{},
        };
        if (!found.is_clean) self.is_clean = false;
        if (found.filters.len == 0) return .{};
        if (!paints.has_more) if (self.lists.getLastOrNull()) |last| if (isSame(&last.list.tables, &builder.tables)) return .{ .filters = self.last_named, .list = &last.list };
        const start: u32 = @intCast(self.filters.items.len);
        try self.filters.appendSlice(self.allocator, dl.some(builder.tables.filters.items, found.filters));
        try self.lists.ensureUnusedCapacity(self.allocator, 1);
        const list = try self.allocator.create(dl.Owned);
        errdefer self.allocator.destroy(list);
        list.* = builder.finish(.{ .x = 1, .y = 1 }) catch return error.OutOfMemory;
        self.lists.appendAssumeCapacity(list);
        self.last_named = .{ .start = start, .len = found.filters.len };
        return .{ .filters = self.last_named, .list = &list.list };
    }

    /// What `context` fills and strokes with, for a filter that asks for it (svg_filter.zig `Paints`): "the coordinate space of the paint server is the coordinate space defined for the filtered
    /// object", that of what is drawn.
    const Paints = struct {
        drawing: *Drawing,
        context: *const Context2D,
        /// A gradient or a pattern is in the list, which `isSame` does not look at.
        has_more: bool = false,

        fn of(asked: *const anyopaque, which: svg_filter.PaintOf, to: *dl.Builder) svg_filter.Error!?dl.Paint {
            const self: *Paints = @ptrCast(@alignCast(@constCast(asked)));
            const own = self.drawing;
            const state = &self.context.drawing;
            const matrix = listed(state.transform);
            switch (if (which == .fill) state.fill_style else state.stroke_style) {
                .color => |color| return .of(colorOf(color, 1, own.space)),
                .gradient => |gradient| {
                    const its = &own.gradients.items[try own.gradientOf(gradient) orelse return null];
                    self.has_more = true;
                    return try to.gradient(.{
                        .kind = its.kind,
                        .from = its.from,
                        .to = its.to,
                        .from_radius = its.from_radius,
                        .to_radius = its.to_radius,
                        .angle = its.angle,
                        .premultiplied = .no,
                        .matrix = matrix,
                    }, dl.some(own.stops.items, its.stops), 1);
                },
                .pattern => |pattern| {
                    const its = own.patterns.items[try own.patternOf(pattern) orelse return null];
                    self.has_more = true;
                    const size: [2]f32 = .{ @floatFromInt(its.image.width), @floatFromInt(its.image.height) };
                    const all: dl.Rect = .of(0, 0, size[0], size[1]);
                    const image = try to.picture(.{ .width = its.image.width, .height = its.image.height, .pixels = try own.lend(its.image) });
                    try to.beginPattern();
                    try to.add(.image, .{ .image = image, .source = all, .target = all, .sampling = if (state.image_smoothing_enabled) .smooth else .nearest });
                    return try to.endPattern(.{
                        .tile = all,
                        .step = .{ .x = if (its.repeats[0]) size[0] else 0, .y = if (its.repeats[1]) size[1] else 0 },
                        .matrix = matrix.multiply(its.matrix),
                    }, 1);
                },
            }
        }
    };

    /// The pixels of `image` as a list has them, in the canvas's colours and not multiplied with their alpha. As long as `lists`.
    fn lend(self: *Drawing, image: *const PatternImage) Allocator.Error![]const u8 {
        try self.lent.ensureUnusedCapacity(self.allocator, 1);
        const out = try self.allocator.dupe(u8, image.pixels);
        self.lent.appendAssumeCapacity(out);
        const all = image_sources.asPixels(out);
        if (canvas_colors.Converter.init(image.space, self.space)) |found| {
            var converter = found;
            converter.all(all, if (image.is_multiplied) .premultiplied else .straight);
        }
        if (image.is_multiplied) for (all) |*pixel| {
            for (pixel[0..3]) |*part| part.* = image_sources.unpremultiply(part.*, pixel[3]);
        };
        return out;
    }

    fn isSame(a: *const dl.Tables, b: anytype) bool {
        inline for (.{ "filters", "steps", "numbers" }) |name| if (!std.mem.eql(u8, std.mem.sliceAsBytes(@field(a, name)), std.mem.sliceAsBytes(@field(b, name).items))) return false;
        return true;
    }

    fn functionsOf(self: *Drawing, text: []const u8, font: []const u8) Allocator.Error!dl.Range {
        const known = self.filtered.items;
        if (known.len == text.len + font.len and std.mem.startsWith(u8, known, text) and std.mem.endsWith(u8, known, font)) return self.last_filters;
        var arena: std.heap.ArenaAllocator = .init(self.allocator);
        defer arena.deinit();
        const style = try canvas_2d.styleOf(self.allocator, &.{ .{ "font", font }, .{ "filter", text } });
        defer style.destroy();
        var builder: dl.Builder = .init(arena.allocator());
        const made = box_picture.filtersOf(style, &builder, arena.allocator(), .none) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.TooLarge => return .{},
        };
        const start: u32 = @intCast(self.filters.items.len);
        try self.filters.appendSlice(self.allocator, dl.some(builder.tables.filters.items, made));
        dropping.all(&self.filtered);
        try self.filtered.appendSlice(self.allocator, text);
        try self.filtered.appendSlice(self.allocator, font);
        self.last_filters = .{ .start = start, .len = made.len };
        return self.last_filters;
    }

    fn shadowOf(drawing: *const canvas_2d.DrawingState) Shadow {
        // 4.12.5.1.19: "Shadows are only drawn if the opacity component of the alpha component of the color of shadowColor is nonzero and either the shadowBlur is nonzero, or the
        // shadowOffsetX is nonzero, or the shadowOffsetY is nonzero."
        if (drawing.shadow_color.a == 0 or (drawing.shadow_blur == 0 and drawing.shadow_offset_x == 0 and drawing.shadow_offset_y == 0)) return .{};
        return .{ .x = drawing.shadow_offset_x, .y = drawing.shadow_offset_y, .blur = drawing.shadow_blur, .color = drawing.shadow_color };
    }

    fn keepLook(self: *Drawing, kind: canvas_2d.StyleKind, look: Look) Allocator.Error!u32 {
        const last = &self.last[@backingInt(kind)];
        if (last.*) |index| if (std.meta.eql(self.looks.items[index], look)) return index;
        try self.looks.append(self.allocator, look);
        if (look.clip) |clip| _ = clip.retain();
        last.* = @intCast(self.looks.items.len - 1);
        return last.*.?;
    }

    /// Null for one that paints nothing.
    fn gradientOf(self: *Drawing, of: *@import("runtime").Instance) Allocator.Error!?u32 {
        const given = image_sources.gradientOf(of) orelse return null;
        // "If there are no stops, then the gradient must paint nothing"; and so must one whose line has no length, or whose circles are one (4.12.5.1.10).
        if (given.stops.len == 0) return null;
        var own: dl.Gradient = .{ .kind = .linear, .premultiplied = .no, .stops = .{} };
        switch (given.geometry) {
            .linear => |l| {
                if (l.x0 == l.x1 and l.y0 == l.y1) return null;
                own.from = .{ .x = number(l.x0), .y = number(l.y0) };
                own.to = .{ .x = number(l.x1), .y = number(l.y1) };
            },
            .radial => |r| {
                if (r.x0 == r.x1 and r.y0 == r.y1 and r.r0 == r.r1) return null;
                own.kind = .radial;
                own.from = .{ .x = number(r.x0), .y = number(r.y0) };
                own.to = .{ .x = number(r.x1), .y = number(r.y1) };
                own.from_radius = number(r.r0);
                own.to_radius = number(r.r1);
            },
            .conic => |c| {
                own.kind = .conic;
                own.from = .{ .x = number(c.x), .y = number(c.y) };
                own.angle = number(@rem(c.start_angle, 2 * std.math.pi));
            },
        }
        const start: u32 = @intCast(self.stops.items.len);
        try self.stops.ensureUnusedCapacity(self.allocator, given.stops.len);
        for (given.stops) |stop| self.stops.appendAssumeCapacity(.{ .offset = @floatCast(stop.offset), .color = colorOf(stop.color, 1, self.space) });
        own.stops = .{ .start = start, .len = @intCast(given.stops.len) };
        if (self.gradients.getLastOrNull()) |last| {
            var same = own;
            same.stops = last.stops;
            if (std.meta.eql(same, last) and std.mem.eql(u8, std.mem.sliceAsBytes(dl.some(self.stops.items, last.stops)), std.mem.sliceAsBytes(self.stops.items[start..]))) {
                dropping.from(&self.stops, start);
                return @intCast(self.gradients.items.len - 1);
            }
        }
        try self.gradients.append(self.allocator, own);
        return @intCast(self.gradients.items.len - 1);
    }

    fn patternOf(self: *Drawing, of: *@import("runtime").Instance) Allocator.Error!?u32 {
        const given = image_sources.patternOf(of) orelse return null;
        const image = given.image orelse return null;
        const t = given.transform;
        const own: Pattern = .{
            .image = image,
            .repeats = .{ given.repetition == .repeat or given.repetition == .repeat_x, given.repetition == .repeat or given.repetition == .repeat_y },
            .matrix = .{ .a = number(t.a), .b = number(t.b), .c = number(t.c), .d = number(t.d), .e = number(t.e), .f = number(t.f) },
        };
        if (self.patterns.getLastOrNull()) |last| if (std.meta.eql(own, last)) return @intCast(self.patterns.items.len - 1);
        try self.patterns.append(self.allocator, own);
        _ = image.retain();
        return @intCast(self.patterns.items.len - 1);
    }

    fn lineOf(self: *Drawing, context: *const Context2D, is_own_space: bool) Allocator.Error!u32 {
        const drawing = &context.drawing;
        // "If the sum of the dashes is zero, the line is solid" (trace a path, step 4: a dash list of nothing but zeros).
        var length: f64 = 0;
        for (drawing.line_dash) |dash| length += dash;
        const dashes = if (length > 0) drawing.line_dash else &.{};
        var own: Line = .{
            .width = number(drawing.line_width),
            .miter_limit = number(drawing.miter_limit),
            .cap = switch (drawing.line_cap) {
                ._butt_ => .butt,
                ._round_ => .round,
                ._square_ => .square,
            },
            .join = switch (drawing.line_join) {
                ._miter_ => .miter,
                ._round_ => .round,
                ._bevel_ => .bevel,
            },
            .dash_offset = number(drawing.line_dash_offset),
            .dashes = .{},
            .is_own_space = is_own_space,
        };
        if (self.lines.getLastOrNull()) |last| {
            own.dashes = last.dashes;
            if (std.meta.eql(own, last) and last.dashes.len == dashes.len) {
                for (dl.some(self.numbers.items, last.dashes), dashes) |a, b| {
                    if (a != number(b)) break;
                } else return @intCast(self.lines.items.len - 1);
            }
        }
        own.dashes = .{ .start = try self.numbersOf(dashes), .len = @intCast(dashes.len) };
        try self.lines.append(self.allocator, own);
        return @intCast(self.lines.items.len - 1);
    }

    fn numbersOf(self: *Drawing, some: []const f64) Allocator.Error!u32 {
        const start: u32 = @intCast(self.numbers.items.len);
        try self.numbers.ensureUnusedCapacity(self.allocator, some.len);
        for (some) |one| self.numbers.appendAssumeCapacity(number(one));
        return start;
    }

    /// `path`, under `by` where that is given. The context's own path is there once for a fill and the stroke after it. Null: there is no line in it.
    fn pathOf(self: *Drawing, path: *canvas_path.Path, is_contexts: bool, by: ?*const Transform) Allocator.Error!?u32 {
        if (is_contexts) if (path.kept) |kept| if (kept.round == self.round) return kept.index;
        const commands = path.commands.items;
        for (commands) |command| {
            if (command != .move) break;
        } else return null;
        const verbs: u32 = @intCast(self.verbs.items.len);
        const numbers: u32 = @intCast(self.numbers.items.len);
        try written(self.allocator, commands, by, &self.verbs, &self.numbers);
        try self.paths.append(self.allocator, .{
            .verbs = .{ .start = verbs, .len = @intCast(self.verbs.items.len - verbs) },
            .numbers = .{ .start = numbers, .len = @intCast(self.numbers.items.len - numbers) },
        });
        const index: u32 = @intCast(self.paths.items.len - 1);
        if (is_contexts) path.kept = .{ .round = self.round, .index = index };
        return index;
    }

    /// The opaque colours of the list, in the bitmap's space: some of the pixels that are painted of it are none other.
    pub fn plainColors(self: *const Drawing, allocator: Allocator) Allocator.Error![][4]f32 {
        var colors: std.ArrayList([4]f32) = .empty;
        errdefer colors.deinit(allocator);
        for (self.looks.items) |*look| if (look.paint == .color and look.alpha == 1 and look.paint.color.a == 255) {
            try colors.append(allocator, channelsOf(look.paint.color, self.space) ++ .{1});
        };
        return colors.toOwnedSlice(allocator);
    }

    // Painting.

    /// All of it on the pixels of `bitmap`, and then nothing is on the list. So it is too when there is no memory for it.
    pub fn paintOn(self: *Drawing, bitmap: *OutputBitmap) Allocator.Error!void {
        defer self.forget();
        var painter: Painter = try .init(self.allocator, bitmap);
        defer painter.deinit();
        var writing: ?Writing = if (self.texts.items.len != 0) try .init(self.allocator, self) else null;
        defer if (writing) |*own| own.deinit();
        if (writing) |*own| {
            own.player = try .init(self.allocator, &own.list.list, &painter.canvas, &own.masks);
            painter.writing = own;
        }
        for (self.ops.items) |*op| {
            try painter.one(self, op);
            _ = painter.arena.reset(.retain_capacity);
        }
    }
};

/// What the letters have in the list that are filled with what the context says when they are painted: no colour that a font has for a part of an emoji.
const own_paint: dl.Color = .{ .red = -1, .green = -1, .blue = -1 };

/// The letters of all the texts of a drawing, for the time that it is painted.
const Writing = struct {
    list: dl.Owned,
    /// Which of the list's commands each text is.
    ranges: []dl.Range,
    masks: glyphs.Masks,
    /// For its fonts. It has this one's list and masks by their addresses.
    player: ?raster.Player = null,

    fn init(allocator: Allocator, drawing: *const Drawing) Allocator.Error!Writing {
        const ranges = try allocator.alloc(dl.Range, drawing.texts.items.len);
        errdefer allocator.free(ranges);
        var builder: dl.Builder = .init(allocator);
        defer builder.deinit();
        for (ranges, drawing.texts.items) |*range, *text| {
            const start = builder.commands.items.len;
            if (platform.capabilities.layout != .unsupported) {
                _ = platform.textGlyphs(text.text.browser, layout_source.fontFile, &text.style.style, drawing.letters.items[text.start..][0..text.len], .of(own_paint), 0, &builder) catch |err| switch (err) {
                    error.OutOfMemory => return error.OutOfMemory,
                    // One that no list has room for is not drawn.
                    else => {},
                };
            }
            range.* = .{ .start = @intCast(start), .len = @intCast(builder.commands.items.len - start) };
        }
        const list = builder.finish(.{ .x = 1, .y = 1 }) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            // (Nothing is drawn of texts that no list has.)
            error.TooLarge, error.BadList => return error.OutOfMemory,
        };
        for (ranges) |*range| range.start += list.list.main.start;
        return .{ .list = list, .ranges = ranges, .masks = .init(allocator, most_of_masks) };
    }

    fn deinit(self: *Writing) void {
        if (self.player) |*player| player.deinit();
        self.masks.deinit();
        self.list.allocator.free(self.ranges);
        self.list.deinit();
    }
};

/// The box around the letters of `text` as they are drawn in `style`, from where the text begins on the baseline to the right and down, in CSS px; none where nobody sees any, null
/// where nothing draws them. The page's own fonts are asked here; what the built-in ones cover is known without (platform.textInk).
pub fn inkOf(allocator: Allocator, browser: *platform.BrowserPlatform, style: *const platform.LayoutStyle, text: []const u8) Allocator.Error!?platform.Rect {
    if (platform.capabilities.layout == .unsupported) return null;
    var state: std.heap.ArenaAllocator = .init(allocator);
    defer state.deinit();
    const arena = state.allocator();
    var builder: dl.Builder = .init(arena);
    const is_drawn = platform.textGlyphs(browser, layout_source.fontFile, style, text, .of(.black), 0, &builder) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else null;
    if (!is_drawn) return null;
    const owned = builder.finish(.{ .x = 1, .y = 1 }) catch return error.OutOfMemory;
    const list = &owned.list;
    const fonts = try arena.alloc(?glyphs.Font, list.fonts.len);
    for (fonts, list.fonts) |*font, *of| font.* = glyphs.Font.open(arena, of.data, of.face, dl.some(list.tables.axes, of.axes)) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.BadFont => null,
    };
    var all: ?glyphs.Outline.Extent = null;
    // (Where a letter stands that is a drawing of others: it is as large as the box that it is cut off at.)
    var stands: ?dl.Point = null;
    var outline: glyphs.Outline = .{};
    for (list.commandsOf(list.main)) |command| switch (list.item(command)) {
        .glyphs => |run| {
            // (An emoji's own letter, beside what it is drawn as.)
            stands = null;
            if (run.paint.kind == .color and run.paint.color.alpha == 0) continue;
            const font = if (fonts[run.font]) |*its| its else continue;
            for (dl.some(list.tables.glyph_ids, run.glyphs), dl.some(list.tables.glyph_places, run.glyphs)) |id, place| {
                outline.clear();
                try font.outline(arena, id, run.size, .{ .slant = run.slant, .embolden = run.embolden }, &outline);
                const own = outline.extent() orelse continue;
                all = around(all, .{ .least = .{ .x = own.least.x + place.x, .y = own.least.y + place.y }, .most = .{ .x = own.most.x + place.x, .y = own.most.y + place.y } });
            }
        },
        .transform => |m| stands = stands orelse .{ .x = m.e, .y = m.f },
        .clip_rect => |clip| if (stands) |at| {
            const on = &clip.shape.rect;
            all = around(all, .{ .least = .{ .x = at.x + on.x, .y = at.y + on.y }, .most = .{ .x = at.x + on.x + on.width, .y = at.y + on.y + on.height } });
        },
        .image => |image| {
            const on = &image.target;
            all = around(all, .{ .least = .{ .x = on.x, .y = on.y }, .most = .{ .x = on.x + on.width, .y = on.y + on.height } });
        },
        else => {},
    };
    const found = all orelse return .{};
    return .{ .x = found.least.x, .y = found.least.y, .width = @as(f64, found.most.x) - found.least.x, .height = @as(f64, found.most.y) - found.least.y };
}

fn around(all: ?glyphs.Outline.Extent, one: glyphs.Outline.Extent) glyphs.Outline.Extent {
    const a = all orelse return one;
    return .{ .least = .{ .x = @min(a.least.x, one.least.x), .y = @min(a.least.y, one.least.y) }, .most = .{ .x = @max(a.most.x, one.most.x), .y = @max(a.most.y, one.most.y) } };
}

/// What the masks of a drawing's letters may take.
const most_of_masks = 1 << 20;

/// Of a canvas's numbers, which can be of any size, one that a list has.
fn number(of: f64) f32 {
    if (std.math.isNan(of)) return 0;
    return @floatCast(std.math.clamp(of, -1e9, 1e9));
}

fn colorOf(color: Color, alpha: f64, space: canvas_colors.Space) dl.Color {
    const numbers = channelsOf(color, space);
    return .{
        .red = std.math.clamp(numbers[0], 0, 1),
        .green = std.math.clamp(numbers[1], 0, 1),
        .blue = std.math.clamp(numbers[2], 0, 1),
        .alpha = canvas_colors.numberOf(color.a) * @as(f32, @floatCast(alpha)),
    };
}

fn channelsOf(color: Color, space: canvas_colors.Space) [3]f32 {
    return canvas_colors.converted(.srgb, space, color.wide orelse .{ canvas_colors.numberOf(color.r), canvas_colors.numberOf(color.g), canvas_colors.numberOf(color.b) });
}

fn listed(t: Transform) dl.Matrix {
    return .{ .a = number(t.a), .b = number(t.b), .c = number(t.c), .d = number(t.d), .e = number(t.e), .f = number(t.f) };
}

fn matrixOf(t: Transform) raster.Matrix {
    return .{ .m = .{ t.a, t.c, t.e, t.b, t.d, t.f, 0, 0, 1 } };
}

/// The modes of `canvas_2d.operators`.
const modes = [_]dl.Mode{
    .clear,       .copy,             .normal,      .destination_over, .source_in,  .destination_in, .source_out, .destination_out,
    .source_atop, .destination_atop, .xor,         .plus_lighter,     .normal,     .multiply,       .screen,     .overlay,
    .darken,      .lighten,          .color_dodge, .color_burn,       .hard_light, .soft_light,     .difference, .exclusion,
    .hue,         .saturation,       .color,       .luminosity,
};

comptime {
    std.debug.assert(modes.len == canvas_2d.operators.len);
}

// Paths.

/// `commands`, as verbs and their numbers.
fn written(allocator: Allocator, commands: []const canvas_path.Command, by: ?*const Transform, verbs: *std.ArrayList(Verb), numbers: *std.ArrayList(f32)) Allocator.Error!void {
    try verbs.ensureUnusedCapacity(allocator, commands.len);
    for (commands, 0..) |given, i| {
        // (`closePath` and `rect` begin a new part, in which there is mostly nothing.)
        if (given == .move and (i + 1 == commands.len or commands[i + 1] == .move)) continue;
        const command = if (by) |t| given.transformed(t.*) else given;
        try numbers.ensureUnusedCapacity(allocator, 8);
        switch (command) {
            .move, .line => |p| numbers.appendSliceAssumeCapacity(&.{ number(p.x), number(p.y) }),
            .quad => |points| for (points) |p| numbers.appendSliceAssumeCapacity(&.{ number(p.x), number(p.y) }),
            .cubic => |points| for (points) |p| numbers.appendSliceAssumeCapacity(&.{ number(p.x), number(p.y) }),
            .arc => |arc| {
                const t = arc.transform;
                numbers.appendSliceAssumeCapacity(&.{ number(t.a), number(t.b), number(t.c), number(t.d), number(t.e), number(t.f), number(arc.start), number(arc.sweep) });
            },
            .close => {},
        }
        verbs.appendAssumeCapacity(switch (command) {
            .move => .move,
            .line => .line,
            .quad => .quad,
            .cubic => .cubic,
            .arc => .arc,
            .close => .close,
        });
    }
}

/// Makes a path of the raster's of verbs and numbers.
const Reader = struct {
    arena: Allocator,
    by: Transform = .identity,
    /// For a line along the path, which has nothing where it does not move: "Remove any zero-length lines from path" and then "any subpaths [...] with no lines" (trace a path, 2 and 3).
    is_line: bool = false,
    verbs: std.ArrayList(dl.Verb) = .empty,
    points: std.ArrayList(dl.Point) = .empty,
    last: dl.Point = .{},
    first: dl.Point = .{},
    /// The part has begun, and has something.
    has_begun: bool = false,

    fn read(self: *Reader, verbs: []const Verb, numbers: []const f32) Allocator.Error!raster.Path {
        if (!self.is_line and std.mem.indexOfScalar(Verb, verbs, .arc) == null) return .{ .verbs = @ptrCast(verbs), .points = @ptrCast(numbers) };
        var at: usize = 0;
        for (verbs) |verb| switch (verb) {
            .move => {
                self.first = self.apply(numbers[at..][0..2]);
                self.last = self.first;
                self.has_begun = false;
                at += 2;
            },
            inline .line, .quad, .cubic => |segment| {
                const own = @field(dl.Verb, @tagName(segment));
                const count = comptime own.points();
                var points: [count]dl.Point = undefined;
                for (&points) |*point| {
                    point.* = self.apply(numbers[at..][0..2]);
                    at += 2;
                }
                try self.put(own, &points);
            },
            .arc => {
                try self.arc(numbers[at..][0..8]);
                at += 8;
            },
            .close => {
                if (self.has_begun) try self.verbs.append(self.arena, .close);
                // (What follows without a `move` of its own would begin here.)
                self.has_begun = false;
                self.last = self.first;
            },
        };
        return .{ .verbs = self.verbs.items, .points = self.points.items };
    }

    fn apply(self: *const Reader, two: *const [2]f32) dl.Point {
        const p = self.by.apply(.{ .x = two[0], .y = two[1] });
        return .{ .x = number(p.x), .y = number(p.y) };
    }

    fn put(self: *Reader, verb: dl.Verb, points: []const dl.Point) Allocator.Error!void {
        if (self.is_line) for (points) |point| {
            if (point.x != self.last.x or point.y != self.last.y) break;
        } else return;
        try self.points.ensureUnusedCapacity(self.arena, 4);
        try self.verbs.ensureUnusedCapacity(self.arena, 2);
        if (!self.has_begun) {
            self.verbs.appendAssumeCapacity(.move);
            self.points.appendAssumeCapacity(self.last);
            self.has_begun = true;
        }
        self.verbs.appendAssumeCapacity(verb);
        self.points.appendSliceAssumeCapacity(points);
        self.last = points[points.len - 1];
    }

    /// In curves of a quarter at most: such a one is off by 1/3,700 of the radius, and one of an eighth by 1/240,000.
    fn arc(self: *Reader, numbers: *const [8]f32) Allocator.Error!void {
        const own: Transform = .{ .a = numbers[0], .b = numbers[1], .c = numbers[2], .d = numbers[3], .e = numbers[4], .f = numbers[5] };
        const t = self.by.multiply(own);
        const radius = @max(@abs(t.a) + @abs(t.c), @abs(t.b) + @abs(t.d));
        const longest: f64 = if (radius < 90) std.math.pi / 2.0 else if (radius < 5000) std.math.pi / 4.0 else std.math.pi / 16.0;
        const sweep: f64 = numbers[7];
        const pieces = @max(1, @ceil(@abs(sweep) / longest - 1e-6));
        const step = sweep / pieces;
        const reach = 4.0 / 3.0 * @tan(step / 4);
        var angle: f64 = numbers[6];
        // (The straight line to its first point is a verb of its own, before it.)
        for (0..@intFromFloat(pieces)) |_| {
            const next = angle + step;
            const a: canvas_path.Point = .{ .x = @cos(angle), .y = @sin(angle) };
            const b: canvas_path.Point = .{ .x = @cos(next), .y = @sin(next) };
            var points: [3]dl.Point = undefined;
            for (&points, [_]canvas_path.Point{ .{ .x = a.x - reach * a.y, .y = a.y + reach * a.x }, .{ .x = b.x + reach * b.y, .y = b.y - reach * b.x }, b }) |*to, from| {
                const p = t.apply(from);
                to.* = .{ .x = number(p.x), .y = number(p.y) };
            }
            try self.put(.cubic, &points);
            angle = next;
        }
    }
};

/// Draws on a bitmap, one entry after the other.
pub const Painter = struct {
    canvas: raster.Canvas,
    /// Goes with the entry.
    arena: std.heap.ArenaAllocator,
    /// Whose clip the canvas has.
    clip: ?*const Clip = null,
    bitmap: *OutputBitmap,
    /// The letters of what is painted, where it has any.
    writing: ?*Writing = null,

    /// Larger than any canvas, with any shadow.
    const everywhere: dl.Rect = .of(-1e6, -1e6, 2e6, 2e6);

    pub fn init(allocator: Allocator, bitmap: *OutputBitmap) Allocator.Error!Painter {
        const all: []align(1) raster.Pixel = std.mem.bytesAsSlice(raster.Pixel, bitmap.pixels);
        var out: Painter = .{ .canvas = try .init(allocator, .{ .pixels = all, .width = bitmap.width, .height = bitmap.height }), .arena = .init(allocator), .bitmap = bitmap };
        errdefer out.deinit();
        // What the clip ends with.
        try out.canvas.save();
        return out;
    }

    pub fn deinit(self: *Painter) void {
        self.canvas.deinit();
        self.arena.deinit();
    }

    fn setClip(self: *Painter, clip: ?*const Clip) Allocator.Error!void {
        if (clip == self.clip) return;
        const arena = self.arena.allocator();
        // Those of its paths that the canvas does not have, the last one first.
        var some: std.ArrayList(*const Clip) = .empty;
        var next = clip;
        while (next) |one_| : (next = one_.parent) {
            if (one_ == self.clip) break;
            try some.append(arena, one_);
        }
        if (next == null and self.clip != null) {
            try self.canvas.restore();
            try self.canvas.save();
        }
        self.clip = clip;
        self.canvas.setMatrix(&.identity);
        var i = some.items.len;
        while (i > 0) {
            i -= 1;
            var verbs: std.ArrayList(Verb) = .empty;
            var numbers: std.ArrayList(f32) = .empty;
            try written(arena, some.items[i].path.commands.items, null, &verbs, &numbers);
            var reader: Reader = .{ .arena = arena };
            try self.canvas.clipPath(try reader.read(verbs.items, numbers.items), if (some.items[i].rule == ._evenodd_) .evenodd else .nonzero);
        }
    }

    const Shape = union(enum) {
        /// In the canvas's pixels.
        path: struct { of: raster.Path, rule: dl.FillRule },
        // Under the look's matrix.
        rect: dl.Rect,
        line: struct { along: raster.Path, how: raster.Line },
        image: Image,
        /// An SVG picture: the part `from` of it.
        drawing: struct { of: *const KeptDrawing, from: dl.Rect, on: dl.Rect },
        /// Their matrix is one more, in the look's.
        letters: struct { commands: dl.Range, line: ?raster.Line, placed: Transform },
    };

    const Image = struct { source: raster.Source, target: dl.Rect, sampling: dl.Sampling };

    fn one(self: *Painter, drawing: *const Drawing, op: *const Op) Allocator.Error!void {
        const look = &drawing.looks.items[op.look];
        try self.setClip(look.clip);
        if (self.canvas.isAllClipped()) return;
        const numbers = drawing.numbers.items;
        const arena = self.arena.allocator();
        const shape: Shape = switch (op.kind) {
            .image => {
                const image = &drawing.images.items[op.what];
                image.of.prepare();
                if (image.of.image.drawing) |own| return self.putDrawing(look, own, &image.from, &image.on, dl.some(drawing.filters.items, look.filters));
                const source = image.of.source() orelse return;
                return self.putImage(look, &source, &image.from, &image.on, dl.some(drawing.filters.items, look.filters));
            },
            .fill_rect, .clear_rect => .{ .rect = .of(numbers[op.what], numbers[op.what + 1], numbers[op.what + 2], numbers[op.what + 3]) },
            .fill => blk: {
                const path = &drawing.paths.items[op.what];
                var reader: Reader = .{ .arena = arena };
                break :blk .{ .path = .{ .of = try reader.read(dl.some(drawing.verbs.items, path.verbs), dl.some(numbers, path.numbers)), .rule = if (op.rule == .evenodd) .evenodd else .nonzero } };
            },
            .fill_text, .stroke_text => .{ .letters = .{
                .commands = self.writing.?.ranges[op.what],
                .line = if (op.kind == .stroke_text) lineOf(drawing, &drawing.lines.items[op.line]) else null,
                .placed = placeOf(drawing, &drawing.texts.items[op.what]) orelse return,
            } },
            .stroke => blk: {
                const path = &drawing.paths.items[op.what];
                const line = &drawing.lines.items[op.line];
                // The line is traced in its own coordinates, where it is as wide as it says, and the matrix makes of it what it makes of everything.
                var reader: Reader = .{ .arena = arena, .is_line = true, .by = if (line.is_own_space) .identity else look.transform.invert() orelse return };
                break :blk .{ .line = .{
                    .along = try reader.read(dl.some(drawing.verbs.items, path.verbs), dl.some(numbers, path.numbers)),
                    .how = lineOf(drawing, line),
                } };
            },
        };
        if (shape == .letters and shape.letters.commands.len == 0) return;
        if (op.kind == .clear_rect) return self.clear(&shape.rect, &look.transform);
        return self.put(look, &shape, try self.paintOf(drawing, look, &shape) orelse return, dl.some(drawing.filters.items, look.filters));
    }

    fn lineOf(drawing: *const Drawing, line: *const Line) raster.Line {
        return .{ .width = line.width, .cap = line.cap, .join = line.join, .miter_limit = line.miter_limit, .dashes = dl.some(drawing.numbers.items, line.dashes), .dash_offset = line.dash_offset };
    }

    /// Where a text's letters stand, whose line begins at 0, 0. Null: they are not drawn.
    fn placeOf(drawing: *const Drawing, kept: *const KeptText) ?Transform {
        const text = &kept.text;
        if (platform.capabilities.layout == .unsupported) return null;
        const style = &kept.style.style;
        const measured = platform.textInk(text.browser, style, drawing.letters.items[kept.start..][0..kept.len]) orelse return null;
        // "If maxWidth was provided and the hypothetical width of the inline box [...] is greater than maxWidth CSS pixels, then change font to have a more condensed font [...] or a
        // smaller font": the letters, narrower.
        const narrower = if (text.max_width) |most| (if (measured.width > most) most / measured.width else 1) else 1;
        const anchor = text.anchor.of(style.font_size, &measured);
        return .{ .a = narrower, .e = text.x - narrower * anchor.x, .f = text.y + anchor.y };
    }

    /// `clearRect`: "Clear the pixels in pixels to a transparent black"; to an opaque one where a canvas has no other (4.12.5.1.2).
    fn clear(self: *Painter, rect: *const dl.Rect, transform: *const Transform) Allocator.Error!void {
        self.canvas.setMatrix(&matrixOf(transform.*));
        if (self.bitmap.is_opaque) return self.canvas.fillRect(rect, .exact, .{ .color = .black });
        return self.canvas.clearRect(rect);
    }

    /// The colours of `look`, for a canvas whose matrix is as `shape` has it.
    fn paintOf(self: *Painter, drawing: *const Drawing, look: *const Look, shape: *const Shape) Allocator.Error!?raster.Paint {
        const alpha: f32 = @floatCast(look.alpha);
        const t = look.transform;
        // "The gradient [...] must be painted [...] as described by the current transformation matrix": also where the path is in the canvas's pixels.
        const own_t: Transform = switch (shape.*) {
            .path => t,
            .letters => |*letters| letters.placed.invert() orelse return null,
            else => .identity,
        };
        const matrix = listed(own_t);
        switch (look.paint) {
            .color => |color| return .{ .color = colorOf(color, look.alpha, self.bitmap.space()) },
            .gradient => |index| {
                const own = try self.arena.allocator().create(dl.Gradient);
                own.* = drawing.gradients.items[index];
                own.matrix = matrix;
                return .{ .gradient = .{ .of = own, .stops = dl.some(drawing.stops.items, own.stops), .alpha = alpha } };
            },
            .pattern => |index| {
                const pattern = &drawing.patterns.items[index];
                const image = pattern.image;
                var pixels = image.pixels;
                if (canvas_colors.Converter.init(image.space, self.bitmap.space())) |found| {
                    var converter = found;
                    pixels = try self.arena.allocator().dupe(u8, pixels);
                    converter.all(image_sources.asPixels(pixels), if (image.is_multiplied) .premultiplied else .straight);
                }
                return .{ .picture = .{
                    .of = .{ .bytes = pixels, .width = image.width, .height = image.height, .is_multiplied = image.is_multiplied, .part = .of(0, 0, @floatFromInt(image.width), @floatFromInt(image.height)) },
                    .matrix = matrix.multiply(pattern.matrix),
                    .repeats = pattern.repeats,
                    .sampling = if (look.is_smooth) .smooth else .nearest,
                    .alpha = alpha,
                } };
            },
        }
    }

    /// `drawImage`'s painting, now: the part of `source` that `from` says on the rectangle `on`.
    pub fn drawImage(self: *Painter, context: *Context2D, source: *const image_sources.ImageSource, from: *const [4]f64, on: *const [4]f64) Allocator.Error!void {
        const own = &context.bitmap.drawing;
        const index = try own.imageLook(context) orelse return;
        const look = own.looks.items[index];
        try self.setClip(look.clip);
        if (!self.canvas.isAllClipped()) try self.putImage(&look, source, &Drawing.rectOf(from.*), &Drawing.rectOf(on.*), dl.some(own.filters.items, look.filters));
        if (!own.is_clean) context.bitmap.origin_clean = false;
        // (The list was painted before, and is as empty as it was.)
        own.forget();
    }

    fn putImage(self: *Painter, look: *const Look, given: *const image_sources.ImageSource, from: *const dl.Rect, on: *const dl.Rect, filters: []const dl.Filter) Allocator.Error!void {
        const source = try canvas_colors.inSpace(self.arena.allocator(), given.*, self.bitmap.space());
        const shape: Shape = .{ .image = .{
            .source = .{ .bytes = source.pixels, .width = source.width, .height = source.height, .is_multiplied = source.alpha == .premultiplied, .part = from.* },
            .target = on.*,
            .sampling = if (look.is_smooth) .smooth else .nearest,
        } };
        return self.put(look, &shape, null, filters);
    }

    fn putDrawing(self: *Painter, look: *const Look, drawing: *const KeptDrawing, from: *const dl.Rect, on: *const dl.Rect, filters: []const dl.Filter) Allocator.Error!void {
        const space = self.bitmap.space();
        if (space == .srgb) return self.put(look, &.{ .drawing = .{ .of = drawing, .from = from.*, .on = on.* } }, null, filters);
        // A list's colours are sRGB's: for a canvas in another space it is pixels first, as many as there are where it goes.
        const width = sideOf(on.width, look.transform.a, look.transform.b, self.bitmap.width);
        const height = sideOf(on.height, look.transform.c, look.transform.d, self.bitmap.height);
        const pixels = try drawing.pixels(self.arena.allocator(), from, width, height);
        const source: image_sources.ImageSource = .{ .width = width, .height = height, .pixels = pixels, .alpha = .premultiplied, .origin_clean = true };
        return self.putImage(look, &source, &.of(0, 0, @floatFromInt(width), @floatFromInt(height)), on, filters);
    }

    /// How many pixels so long a side has under a matrix that takes one unit of it to `x`, `y`: no more than twice as many as the canvas `has`.
    fn sideOf(long: f32, x: f64, y: f64, has: u32) u32 {
        return @intFromFloat(std.math.clamp(@ceil(long * std.math.hypot(x, y)), 1, 2 * @as(f64, @floatFromInt(@max(1, has)))));
    }

    /// The drawing model (4.12.5.1.21), from its second step on. `paint` is null for a picture, which has its own colours.
    fn put(self: *Painter, look: *const Look, shape: *const Shape, paint: ?raster.Paint, given: []const dl.Filter) Allocator.Error!void {
        const mode = modes[look.operator];
        const canvas = &self.canvas;
        // (Most filters have no gradient and no picture. What is drawn for one is the canvas's own memory.)
        const allocator = canvas.allocator;
        var masks: glyphs.Masks = .init(allocator, most_of_masks);
        defer masks.deinit();
        var player: ?raster.Player = if (look.list) |list| (if (list.tables.patterns.len != 0) try .init(allocator, list, canvas, &masks) else null) else null;
        defer if (player) |*own| own.deinit();
        const drawer = if (player) |*own| own.drawer() else null;
        if (look.shadow.color.a != 0) {
            // The shape again, further on: in the shadow's colour, as much of it as the shape has of its own; and blurred.
            const shadow = &look.shadow;
            const moved: Transform = .{ .e = shadow.x, .f = shadow.y };
            const color = colorOf(shadow.color, 1, self.bitmap.space());
            // "Render the shadow from image B", which is what the filter made of the shape.
            const filters = try self.arena.allocator().alloc(dl.Filter, given.len + 2);
            @memcpy(filters[0..given.len], given);
            var count = given.len;
            var dark = paint;
            if (paint != null and paint.? == .color and given.len == 0 and !self.hasColours(shape)) {
                dark = .{ .color = color.withAlpha(color.alpha * paint.?.color.alpha) };
            } else {
                filters[count] = .{ .kind = .color_matrix, .numbers = .{ 0, 0, 0, 0, color.red, 0, 0, 0, 0, color.green, 0, 0, 0, 0, color.blue, 0, 0, 0, color.alpha, 0 } };
                count += 1;
            }
            if (shadow.blur > 0) {
                // "Let sigma be the value of shadowBlur divided by 2."
                const sigma = number(shadow.blur / 2);
                filters[count] = .{ .kind = .blur, .numbers = .{ sigma, sigma } ++ @as([18]f32, @splat(0)) };
                count += 1;
            }
            const how: raster.Layer = .{ .bounds = everywhere, .mode = mode, .filters = filters[0..count], .list = look.list, .drawer = drawer };
            const is_direct = count == 0 and mode == .normal;
            canvas.setMatrix(&.identity);
            if (!is_direct) try canvas.beginLayer(&how);
            try self.draw(look, shape, dark, moved);
            if (!is_direct) try canvas.restore();
        }
        if (mode == .normal and given.len == 0) return self.draw(look, shape, paint, .identity);
        canvas.setMatrix(&.identity);
        try canvas.beginLayer(&.{ .bounds = everywhere, .mode = mode, .filters = given, .list = look.list, .drawer = drawer });
        try self.draw(look, shape, paint, .identity);
        try canvas.restore();
        if (self.bitmap.is_opaque) self.bitmap.close();
    }

    /// An emoji is among the letters, which has colours of its own, or is a picture.
    fn hasColours(self: *const Painter, shape: *const Shape) bool {
        if (shape.* != .letters) return false;
        const list = &self.writing.?.list.list;
        return for (list.commandsOf(shape.letters.commands)) |command| switch (list.item(command)) {
            .glyphs => |run| if (!std.meta.eql(run.paint.color, own_paint)) break true,
            else => break true,
        } else false;
    }

    fn draw(self: *Painter, look: *const Look, shape: *const Shape, paint: ?raster.Paint, moved: Transform) Allocator.Error!void {
        const canvas = &self.canvas;
        const own = if (shape.* == .path) moved else moved.multiply(look.transform);
        canvas.setMatrix(&matrixOf(if (shape.* == .letters) own.multiply(shape.letters.placed) else own));
        return switch (shape.*) {
            .path => |*path| canvas.fillPath(path.of, path.rule, paint.?),
            .rect => |*rect| canvas.fillRect(rect, .exact, paint.?),
            .line => |*line| canvas.strokePath(line.along, &line.how, paint.?),
            .image => |*its| canvas.drawImage(&its.source, &its.target, its.sampling, .exact, @floatCast(look.alpha)),
            .drawing => |*its| its.of.draw(canvas, &its.from, &its.on, @floatCast(look.alpha)),
            .letters => |*letters| {
                const writing = self.writing.?;
                const list = &writing.list.list;
                // Of what an emoji has its own colours for, this is how much there is of it.
                const alpha = switch (paint.?) {
                    .color => |color| color.alpha,
                    inline else => |other| other.alpha,
                };
                const commands = list.commandsOf(letters.commands);
                var i: usize = 0;
                while (i < commands.len) : (i += 1) switch (list.item(commands[i])) {
                    .image => |image| try canvas.drawImage(&.of(&list.images[image.image], image.source), &image.target, .smooth, .exact, alpha),
                    .glyphs => |run| {
                        const is_own = std.meta.eql(run.paint.color, own_paint);
                        if (!is_own and run.paint.color.alpha == 0) continue;
                        const font = try writing.player.?.fontOf(run.font) orelse continue;
                        try canvas.drawLetters(font, list.fonts[run.font].key, &writing.masks, &.{
                            .ids = dl.some(list.tables.glyph_ids, run.glyphs),
                            .places = dl.some(list.tables.glyph_places, run.glyphs),
                            .size = run.size,
                            .embolden = run.embolden,
                            .slant = run.slant,
                            .outline = if (letters.line) |*line| (if (is_own) @floatCast(line.width) else 0) else 0,
                            .line = if (letters.line) |*line| (if (is_own) line else null) else null,
                        }, if (is_own) paint.? else .{ .color = run.paint.color.withAlpha(run.paint.color.alpha * alpha) });
                    },
                    // A letter that is a drawing of others (glyphs/painted.zig): what it holds is behind it, up to its end.
                    else => if (commands[i].op.holds()) {
                        const first = i;
                        var open: usize = 1;
                        while (open != 0 and i + 1 < commands.len) {
                            i += 1;
                            if (commands[i].op.holds()) open += 1 else if (commands[i].op == .pop) open -= 1;
                        }
                        if (alpha < 1) try canvas.beginLayer(&.{ .bounds = everywhere, .opacity = alpha, .list = list });
                        try writing.player.?.play(.{ .start = letters.commands.start + @as(u32, @intCast(first)), .len = @intCast(i + 1 - first) });
                        if (alpha < 1) try canvas.restore();
                    },
                };
            },
        };
    }
};
