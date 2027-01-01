//! A display list: what is to be seen of a page, in the order that it is painted in, and nothing of how the page was made (GitHub #717).
//!
//! It stands between who knows the page and who makes something of it. The layout writes one from its boxes; the raster (src/picture/raster) makes pixels of
//! it, the PDF writer (src/picture/pdf) a document, and a host with a renderer of its own may take it and draw it with that. A 2D canvas's own drawing uses the
//! raster's parts without a list. So this module knows neither boxes nor styles, and needs `std` and `invariant` alone.
//!
//! WHAT IT IS. A list of commands, four bytes each: what is done, and which entry of that command's own table says with what (`Command`, `Tables`). Every
//! table has entries of one size without a pointer in them, so a list is written to a file, or to another process, as its tables one after the other (file.zig), and
//! is read back in place. What one entry has more or fewer of - the points of a path, the letters of a text - is a `Range` of a table of its own.
//! Pictures and fonts are the exception while a list is in one process: they are slices of whoever made the list, which lives as long as they do.
//!
//! WHAT IS TRUE OF EVERY LIST. `check` (check.zig) says whether a list is a good one, and a list that came from a file is always asked: who reads one after that
//! looks at no index twice. The builder (builder.zig) makes good ones alone.
//!
//! THE SPACE. The unit is the CSS pixel, y goes down, and 0, 0 is the corner of what the list is for (`List.size`): the window, or the whole page. How many
//! pixels a CSS pixel has is for who draws. Colours are sRGB (`Color`).
//!
//! WHAT GOES ON UNTIL IT ENDS. A transform, a clip and a layer hold for what comes after them until their `pop`; they stand in one another, as the pages' boxes do.
//!
//! The browsers have the same thing. Blink's is a PaintRecord of PaintOps beside property trees (cc/paint/paint_op.h, platform/graphics/paint/README.md), which
//! goes to the GPU process op by op (paint_op_writer.h); Gecko's a BuiltDisplayList of WebRender's, one array of bytes for the items and what they need
//! (webrender_api/src/display_list.rs); WebKit's a DisplayList of Items (platform/graphics/displaylists), whose items go to its GPU process one message
//! each. Here a transform or a clip is a command as in WebKit's and in Skia's, and no tree beside the list as in Blink's and Gecko's: those keep a picture and scroll it
//! by itself, and Crane draws a picture when it is asked for one. Tables of one size are Crane's: they are checked in one pass, and are what a page's process may
//! send without being trusted.

const std = @import("std");

pub const Builder = @import("builder.zig").Builder;
pub const Budget = @import("builder.zig").Budget;
pub const BuildError = @import("builder.zig").Error;
pub const Contour = @import("contour.zig").Contour;
pub const halfCorner = @import("contour.zig").halfCorner;
pub const Owned = @import("builder.zig").Owned;
pub const check = @import("check.zig").check;
pub const Bad = @import("check.zig").Bad;
pub const file = @import("file.zig");
/// The list as lines of text, for a person and for a test.
pub const write = @import("text.zig").write;
/// Ten lists made by hand, for the tests of who reads one.
pub const samples = @import("samples.zig");

pub const Point = extern struct { x: f32 = 0, y: f32 = 0 };

pub const Rect = extern struct {
    x: f32 = 0,
    y: f32 = 0,
    width: f32 = 0,
    height: f32 = 0,

    pub fn of(x: f32, y: f32, width: f32, height: f32) Rect {
        return .{ .x = x, .y = y, .width = width, .height = height };
    }
};

/// A rectangle whose corners are quarters of ellipses: the radii across and down of the top left one, the top right, the bottom right and the bottom left. Two of
/// one side are never longer together than the side is (CSS Backgrounds 3 5.5 is the sender's). Corners of another shape are paths.
pub const RoundRect = extern struct {
    rect: Rect = .{},
    radii: [4]Point = @splat(.{}),

    pub fn isRound(self: *const RoundRect) bool {
        for (self.radii) |r| if (r.x > 0 and r.y > 0) return true;
        return false;
    }
};

/// A colour of sRGB, not multiplied with its alpha. One that sRGB has not got (`color(display-p3 0 1 0)`) has numbers under 0 or over 1: who draws cuts them off.
pub const Color = extern struct {
    red: f32 = 0,
    green: f32 = 0,
    blue: f32 = 0,
    alpha: f32 = 1,

    pub const black: Color = .{};
    pub const white: Color = .{ .red = 1, .green = 1, .blue = 1 };

    /// `0xRRGGBB`, not see-through.
    pub fn hex(rgb: u24) Color {
        return .{ .red = part(rgb >> 16), .green = part(rgb >> 8), .blue = part(rgb) };
    }

    fn part(of: u24) f32 {
        return @as(f32, @floatFromInt(of & 0xFF)) / 255;
    }

    pub fn withAlpha(self: Color, alpha: f32) Color {
        var out = self;
        out.alpha = alpha;
        return out;
    }
};

/// x' = a x + c y + e and y' = b x + d y + f, as CSS's `matrix(a, b, c, d, e, f)`.
pub const Matrix = extern struct {
    a: f32 = 1,
    b: f32 = 0,
    c: f32 = 0,
    d: f32 = 1,
    e: f32 = 0,
    f: f32 = 0,

    pub const identity: Matrix = .{};

    pub fn translation(x: f32, y: f32) Matrix {
        return .{ .e = x, .f = y };
    }

    pub fn scaling(x: f32, y: f32) Matrix {
        return .{ .a = x, .d = y };
    }

    /// The one that does `inner` first and then `self`.
    pub fn multiply(self: Matrix, inner: Matrix) Matrix {
        return .{
            .a = self.a * inner.a + self.c * inner.b,
            .b = self.b * inner.a + self.d * inner.b,
            .c = self.a * inner.c + self.c * inner.d,
            .d = self.b * inner.c + self.d * inner.d,
            .e = self.a * inner.e + self.c * inner.f + self.e,
            .f = self.b * inner.e + self.d * inner.f + self.f,
        };
    }

    pub fn apply(self: Matrix, p: Point) Point {
        return .{ .x = self.a * p.x + self.c * p.y + self.e, .y = self.b * p.x + self.d * p.y + self.f };
    }

    /// Whether a rectangle is one still, with sides across and down: only then a box is put on whole pixels (`Edges`).
    pub fn keepsRectangles(self: Matrix) bool {
        return (self.b == 0 and self.c == 0) or (self.a == 0 and self.d == 0);
    }
};

/// Some entries of a table, one after the other.
pub const Range = extern struct { start: u32 = 0, len: u32 = 0 };

/// What is done. The first ones hold until their `pop`.
pub const Op = enum(u8) {
    /// What comes is seen through a matrix: that one first, then what is around it.
    transform,
    /// The same with a depth (a 3D transform that is no matrix of six numbers): nine numbers, row by row, for x, y and 1; the third one of the answer divides the others.
    projection,
    /// What comes is seen in a rectangle alone, which may have round corners.
    clip_rect,
    clip_path,
    /// What comes is drawn on a sheet of its own, which starts empty, and the sheet then on what is under it (`Layer`).
    layer,
    /// Ends the last of those that is open. Its index says nothing, and is 0.
    pop,

    fill_rect,
    fill_round_rect,
    /// What is between two rectangles with round corners: a border of one colour.
    fill_ring,
    fill_path,
    stroke_path,
    image,
    /// Letters of one font in one size and one colour.
    glyphs,
    /// The shadow of a box (CSS Backgrounds 3 7.1).
    shadow,

    /// Where something leads to: seen by nobody, for a document that can say it.
    link,
    /// A page that another process has: its own list is to be drawn there. Who has none draws nothing.
    frame,

    /// What a file has that no list has.
    _,

    /// Whether a `pop` ends it.
    pub fn holds(self: Op) bool {
        return switch (self) {
            .transform, .projection, .clip_rect, .clip_path, .layer => true,
            else => false,
        };
    }
};

pub const Command = packed struct(u32) {
    op: Op,
    /// Which entry of the table that is named as the op is.
    index: u24 = 0,
};

/// How the sides of a box meet the pixels.
pub const Edges = enum(u32) {
    /// Each side goes to the nearest whole pixel (half of one: down and right), so that two boxes that touch still do and no side is a grey line; a box of more than
    /// 1/16 px has a pixel at least. So it is with the boxes of a page, in every browser. Only where the matrix keeps rectangles; else as `exact`.
    snapped,
    /// Where they are: a pixel that is covered in part is painted in part. A rectangle of a canvas and of a drawing.
    exact,
    _,
};

pub const PaintKind = enum(u32) { color, gradient, pattern, _ };

/// What a shape is filled with. The alpha of `color` is for the other two as well, whose colours are multiplied with it.
pub const Paint = extern struct {
    kind: PaintKind = .color,
    /// Of `gradients` or `patterns`.
    index: u32 = 0,
    color: Color = .black,

    pub fn of(color: Color) Paint {
        return .{ .color = color };
    }
};

pub const Projection = extern struct { m: [9]f32 };

pub const ClipRect = extern struct { shape: RoundRect, edges: Edges = .snapped };
pub const ClipPath = extern struct { path: u32, rule: FillRule = .nonzero };

/// How a colour is put on the one below: Compositing 1's blend modes over "source-over", and its operators, as a canvas names both in one list. Those from `clear`
/// on change what is under a sheet where the sheet is empty, too: within the clips around it.
pub const Mode = enum(u32) {
    normal,
    multiply,
    screen,
    overlay,
    darken,
    lighten,
    color_dodge,
    color_burn,
    hard_light,
    soft_light,
    difference,
    exclusion,
    hue,
    saturation,
    color,
    luminosity,
    plus_lighter,
    source_atop,
    destination_over,
    xor,
    clear,
    copy,
    source_in,
    source_out,
    destination_in,
    destination_out,
    destination_atop,
    _,
};

/// A sheet. A mask is two of them: one around the box and its mask, and in it, last, one with the mode `destination_in` that has the mask on it.
pub const Layer = extern struct {
    /// Nothing of it is outside: so large a sheet is enough. (Before its filters.)
    bounds: Rect,
    opacity: f32 = 1,
    mode: Mode = .normal,
    /// Of `filters`: done to the sheet, in their order, before it is put down.
    filters: Range = .{},
    /// `backdrop-filter` (Filter Effects 2 2): what is behind it, within `behind`, these filters done to that, is on the sheet before anything else is.
    backdrop_filters: Range = .{},
    /// What is around it is not looked at: beyond an edge a filter has the same picture again, as in a mirror.
    behind: RoundRect = .{},
    root: BackdropRoot = .is,

    /// What the backdrop filters in it see (Filter Effects 2 2.1): "all of the painted content between" them and the last root.
    pub const BackdropRoot = enum(u32) {
        /// Nothing beyond it.
        is,
        /// What is under it too (`isolation`).
        passes,
        /// Nothing beyond it, which is all that it is for: without a backdrop filter in the list nobody needs a sheet of it.
        alone,
        _,
    };
};

pub const FilterKind = enum(u32) {
    /// numbers: the standard deviation across, and down.
    blur,
    /// numbers: 20, four rows of five, for red, green, blue and alpha of the colour (not multiplied with its alpha) and 1.
    color_matrix,
    /// numbers: how far right, how far down, the standard deviation, 0, and the colour. The sheet stays over its shadow.
    drop_shadow,
    /// `steps`, a drawing's `filter` element (Filter Effects 1 9): what the last of them makes. numbers: the rectangle that there is of it.
    steps,
    _,
};

pub const Filter = extern struct {
    kind: FilterKind,
    numbers: [20]f32 = @splat(0),
    /// Of `steps`.
    steps: Range = .{},
};

/// One primitive of a `filter` element. Its lengths and its rectangle are in the coordinates that the layer is in.
pub const FilterStep = extern struct {
    op: StepOp,
    /// What it takes: one of the filter's steps before it, by its place among them, or one of the three.
    in: i32 = from_source,
    in2: i32 = from_source,
    /// Nothing of it is outside.
    region: Rect,
    numbers: [20]f32 = @splat(0),
    /// How a `blend` puts `in` on `in2`; of a `composite` one of those that are named for that.
    mode: Mode = .normal,
    /// It counts with linear light, and not with sRGB's numbers (`color-interpolation-filters`).
    light: Light = .srgb,
    /// Of `numbers`: more than there is room for above.
    more: Range = .{},

    pub const from_source: i32 = -1;
    /// Its alpha, on black.
    pub const from_alpha: i32 = -2;
    pub const from_nothing: i32 = -3;
};

pub const Light = enum(u32) { srgb, linear, _ };

pub const StepOp = enum(u32) {
    /// numbers: the standard deviation across, and down.
    blur,
    /// numbers: how far right, and how far down.
    offset,
    /// numbers: as FilterKind.color_matrix.
    color_matrix,
    /// numbers: the colour.
    flood,
    /// `in` on `in2`, by `mode`.
    blend,
    /// numbers: the four of `arithmetic`: k1 * in * in2 + k2 * in + k3 * in2 + k4.
    arithmetic,
    /// more: for red, green, blue and alpha, each: a kind (0: as it is, 1: a table, 2: a step function, 3: slope, intercept, 4: amplitude, exponent, offset), how many numbers follow, and those.
    transfer,
    /// numbers: how far across, how far down, 0 for `erode` or 1 for `dilate`.
    morphology,
    /// `in`, over and over: numbers: the rectangle of it that is repeated.
    tile,
    /// numbers: the base frequency across and down, how many octaves, the seed, 1 for `fractalNoise`, 1 for `stitch`.
    turbulence,
    /// `in` moved by `in2`. numbers: the scale, which channel is for x and which for y (0 to 3).
    displacement,
    /// numbers: columns, rows, the target's column and row, the divisor, the bias, 1 to keep alpha, what is beyond the edge (0 the edge's, 1 the other side's, 2 nothing). more: the kernel.
    convolve,
    /// numbers: 1 for specular light and 0 for diffuse, the surface's scale, the constant, the exponent, the kind of light (0 distant, 1 a point, 2 a spot), its x, y, z, where it points to x,
    /// y, z, the spot's exponent, the cosine of its cone or -2, and the colour. (The azimuth and the elevation of a distant one are x, y, z of its direction here.)
    lighting,
    /// Picture `numbers[0]` of the list, all of it in the rectangle of the next four numbers.
    image,
    /// Pattern `numbers[0]` of the list, once: what it draws, where it draws it.
    pattern,
    _,
};

pub const FillRect = extern struct { rect: Rect, paint: Paint, edges: Edges = .snapped };
pub const FillRoundRect = extern struct { shape: RoundRect, paint: Paint };
/// What is between two of them. The hole is inside of `outer` where both are on whole pixels: each of its sides is at the nearest one, but where it is one of `outer` it is that,
/// and it has no pixel at the least (`Edges.snapped`), since what is around it has all that there is.
pub const FillRing = extern struct { outer: RoundRect, inner: RoundRect, paint: Paint };

pub const FillRule = enum(u32) { nonzero, evenodd, _ };
pub const FillPath = extern struct { path: u32, rule: FillRule = .nonzero, paint: Paint };

pub const Cap = enum(u32) { butt, round, square, _ };
pub const Join = enum(u32) { miter, round, bevel, _ };

pub const StrokePath = extern struct {
    path: u32,
    paint: Paint,
    width: f32 = 1,
    cap: Cap = .butt,
    join: Join = .miter,
    miter_limit: f32 = 10,
    /// Of `numbers`: a dash, a gap, a dash and so on, an even count, and from how far into them the line begins. None: a line without gaps.
    dashes: Range = .{},
    dash_offset: f32 = 0,
};

/// What a segment of a path does, and how many points it has in `points`.
pub const Verb = enum(u8) {
    /// One: a new part begins there. Every part begins with one.
    move,
    line,
    /// Two: what the curve bends to, and its end.
    quad,
    /// Three.
    cubic,
    /// None: a line back to where the part began. What comes next is a `move`.
    close,
    _,

    pub fn points(self: Verb) u32 {
        return switch (self) {
            .move, .line => 1,
            .quad => 2,
            .cubic => 3,
            else => 0,
        };
    }
};

pub const Path = extern struct { verbs: Range, points: Range };

/// How a picture is made larger or smaller.
pub const Sampling = enum(u32) {
    /// Between its pixels, and with all of those that a pixel of the page has in it where it is made smaller: `image-rendering: auto` and `smooth`.
    smooth,
    /// The nearest one: `pixelated`, `crisp-edges`, and a canvas whose `imageSmoothingEnabled` is false.
    nearest,
    _,
};

pub const DrawImage = extern struct {
    /// Of `images`.
    image: u32,
    /// Which part of it, in its own pixels.
    source: Rect,
    /// And where that goes.
    target: Rect,
    sampling: Sampling = .smooth,
    edges: Edges = .snapped,
    opacity: f32 = 1,
};

/// Some letters. A letter is a number of the font's (0: the one for what it has not got) and stands with its origin, which is on the baseline, at a place of its own.
/// One text may show as fewer or more of them than it has characters, so `glyph_text` says for each at which byte of `text` begins what it shows: for who looks for a
/// word in a PDF, or copies it.
///
/// Where the matrix leaves lines level, the baseline is put on the nearest whole pixel (half of one: down), and each letter stays where it is across: else one line would be
/// sharp and the next one grey. So it is in every browser (Skia's `SkFont::setBaselineSnap`, Core Text's in WebKit, WebRender's `snap_glyph_offset`). And where it has them go straight down or up.
/// There a letter that is a block as wide as its advance (U+2588, every letter of Ahem) is drawn as a box (`Edges.snapped`), so that two of them beside one another touch.
pub const GlyphRun = extern struct {
    /// Of `fonts`.
    font: u32,
    /// CSS pixels to the em.
    size: f32,
    /// Of `glyph_ids`, `glyph_places` and `glyph_text`.
    glyphs: Range,
    /// Of `text`, UTF-8. Empty for a mark that is no text, as a list's bullet.
    text: Range = .{},
    paint: Paint,
    /// How much bolder the outline is made on each side, in em, where the font has no bold face; and by how much of its height it leans to the right, where it has no
    /// italic one (`font-synthesis`).
    embolden: f32 = 0,
    slant: f32 = 0,
    /// Only the outline is drawn, so wide, in px, around the letter's edge (`-webkit-text-stroke`, `strokeText`). 0: the letter is filled.
    outline: f32 = 0,
};

/// A shadow, blurred: outside the box where it falls from the box (`box-shadow`), in it where the box is a hole (`inset`).
pub const Shadow = extern struct {
    /// What throws it, moved and spread already: of an inset one the edge of the light.
    shape: RoundRect,
    /// The box itself, which is not painted on: an outer shadow is outside of it alone, and an inset one is in it alone.
    box: RoundRect,
    color: Color,
    /// The standard deviation, half of what CSS names.
    sigma: f32,
    inset: Truth = .no,
};

pub const Truth = enum(u32) { no, yes, _ };

pub const Link = extern struct {
    rect: Rect,
    /// Of `text`: an absolute URL, or `#` and a name of `List.places` for a place in the same document.
    target: Range,
};

pub const Frame = extern struct { rect: Rect, id: [2]u32 };

pub const GradientKind = enum(u32) {
    /// From `from` to `to`.
    linear,
    /// From the circle around `from` with the radius `from_radius` to the one around `to`. (An ellipse is a circle through `matrix`.)
    radial,
    /// Around `from`, once, with the clock, from `angle` on, which is in radians from the right.
    conic,
    _,
};

/// What is before the first stop and after the last.
pub const Spread = enum(u32) { pad, repeat, reflect, none, _ };

/// Colours that go over into one another in sRGB. A gradient in another space (`in oklch longer hue`) has as many stops as show it.
pub const Gradient = extern struct {
    kind: GradientKind,
    spread: Spread = .pad,
    from: Point = .{},
    to: Point = .{},
    from_radius: f32 = 0,
    to_radius: f32 = 0,
    angle: f32 = 0,
    /// Whether colours are multiplied with their alpha before they are mixed: CSS's are, a canvas's and SVG's are not.
    premultiplied: Truth = .yes,
    /// Of `stops`, one at least: in the order of their offsets, which are 0 to 1. Two at one offset are a hard edge.
    stops: Range,
    /// From the gradient's own space to that of what is filled.
    matrix: Matrix = .identity,
};

pub const Stop = extern struct { offset: f32, color: Color };

/// Something drawn over and over: a picture, a gradient or a drawing as a background, and a `pattern` element.
pub const Pattern = extern struct {
    /// Of `commands`: what one tile has on it, drawn where `tile` is. They are no part of the list's own (`List.main`), and use only patterns before this one.
    commands: Range,
    tile: Rect,
    /// From one tile to the next, across and down: `tile`'s size or more. 0: there is one alone.
    step: Point,
    /// From the tile's space to that of what is filled.
    matrix: Matrix = .identity,
    /// 1, and more by one than that of any pattern on the tile: how deep patterns stand in one another.
    level: u32 = 1,
};

/// A place that a link of the same document leads to.
pub const Place = extern struct { name: Range, at: Point };

/// How the bytes of a picture's file are named that a PDF may have as they are.
pub const Encoding = enum(u32) { none, jpeg, _ };

pub const Image = struct {
    width: u32,
    height: u32,
    /// `width * height * 4` bytes, rows top down: red, green, blue, alpha, not multiplied with it.
    pixels: []const u8,
    /// Whether no pixel is see-through.
    is_opaque: bool = false,
    /// The file that `pixels` was read from, where a document may keep that.
    encoding: Encoding = .none,
    encoded: []const u8 = &.{},
};

/// A setting of a variable font.
pub const Axis = extern struct { tag: [4]u8, value: f32 };

pub const Font = struct {
    /// An OpenType file, or a collection of them. What a page sent has been through kit/sfnt.
    data: []const u8,
    /// Which one of a collection.
    face: u32 = 0,
    /// Of `axes`.
    axes: Range = .{},
    /// The same for the same file as long as the process runs, for who keeps glyphs from one list to the next. 0: nobody knows.
    key: u64 = 0,
};

/// The tables whose entries are the same in a file as here. A command's are named as the command is.
pub const Tables = struct {
    commands: []const Command = &.{},

    transform: []const Matrix = &.{},
    projection: []const Projection = &.{},
    clip_rect: []const ClipRect = &.{},
    clip_path: []const ClipPath = &.{},
    layer: []const Layer = &.{},
    fill_rect: []const FillRect = &.{},
    fill_round_rect: []const FillRoundRect = &.{},
    fill_ring: []const FillRing = &.{},
    fill_path: []const FillPath = &.{},
    stroke_path: []const StrokePath = &.{},
    image: []const DrawImage = &.{},
    glyphs: []const GlyphRun = &.{},
    shadow: []const Shadow = &.{},
    link: []const Link = &.{},
    frame: []const Frame = &.{},

    paths: []const Path = &.{},
    points: []const Point = &.{},
    gradients: []const Gradient = &.{},
    stops: []const Stop = &.{},
    patterns: []const Pattern = &.{},
    filters: []const Filter = &.{},
    steps: []const FilterStep = &.{},
    numbers: []const f32 = &.{},
    axes: []const Axis = &.{},
    places: []const Place = &.{},
    glyph_places: []const Point = &.{},
    glyph_text: []const u32 = &.{},
    glyph_ids: []const u16 = &.{},
    verbs: []const Verb = &.{},
    /// All that is text: UTF-8.
    text: []const u8 = &.{},
};

/// What a command says, with its entry.
pub const Item = union(enum) {
    transform: *const Matrix,
    projection: *const Projection,
    clip_rect: *const ClipRect,
    clip_path: *const ClipPath,
    layer: *const Layer,
    pop,
    fill_rect: *const FillRect,
    fill_round_rect: *const FillRoundRect,
    fill_ring: *const FillRing,
    fill_path: *const FillPath,
    stroke_path: *const StrokePath,
    image: *const DrawImage,
    glyphs: *const GlyphRun,
    shadow: *const Shadow,
    link: *const Link,
    frame: *const Frame,
};

/// How deep transforms, clips and layers may stand in one another, those of the patterns in use with them. (A page's boxes go no deeper than html_layout's do.)
pub const max_depth = 4096;
/// And how deep patterns may.
pub const max_pattern_level = 8;

pub const List = struct {
    /// How large what it is for is, in CSS pixels.
    size: Point,
    /// The commands of the picture. The others are the patterns'.
    main: Range = .{},
    tables: Tables = .{},
    images: []const Image = &.{},
    fonts: []const Font = &.{},
    /// Of `text`: what a document has as its title, and its language.
    title: Range = .{},
    language: Range = .{},

    pub fn commandsOf(self: *const List, range: Range) []const Command {
        return some(self.tables.commands, range);
    }

    /// The bytes of `range` in the list's text.
    pub fn textOf(self: *const List, range: Range) []const u8 {
        return some(self.tables.text, range);
    }

    /// What `command` says. Of a good list (`check`).
    pub fn item(self: *const List, command: Command) Item {
        switch (command.op) {
            .pop => return .pop,
            _ => @import("invariant").fail(@src(), "a list has no such command"),
            inline else => |op| return @unionInit(Item, @tagName(op), &@field(self.tables, @tagName(op))[command.index]),
        }
    }
};

/// The entries that `range` names.
pub fn some(table: anytype, range: Range) @TypeOf(table) {
    return table[range.start..][0..range.len];
}

test {
    _ = @import("builder.zig");
    _ = @import("check.zig");
    _ = @import("contour.zig");
    _ = @import("file.zig");
    _ = @import("text.zig");
    _ = @import("samples.zig");
}
