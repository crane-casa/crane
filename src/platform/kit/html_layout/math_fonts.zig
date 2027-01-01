//! What the fonts say of a formula (MathML Core 5, specs/w3c/mathml-core.md): what the letters of a token cover, the lengths that its parts stand apart by, and the signs that are made as large as
//! what they stand beside.
//!
//! A page's own font with a `MATH` table says all of it. Of the fonts that Crane has itself one is for formulas (glyphs/builtin.zig `math`): it has the signs that grow, and its lengths are
//! those of `font-family: math`, which the elements of a formula have from the browser's style sheet (5.1 asks for "the first available font", and that is the one which this name stands for).
//! It also gives the signs that a font without the table has none of (5.3.2: "User Agents may use their own internal constructions as a fallback such as the one suggested in B.4").
//! Any other font has the lengths that 5.1 has in the place of one that is not said.

const std = @import("std");
const platform = @import("platform");
const glyphs = @import("glyphs");
const block = @import("block.zig");
const text_metrics = @import("text_metrics.zig");
const text_writer = @import("text_writer.zig");

const Allocator = std.mem.Allocator;
const LayoutStyle = platform.LayoutStyle;
const Writer = text_writer.Writer;
const Constant = glyphs.math.Constant;

pub const Axis = glyphs.math.Axis;

/// Those that were asked in the pass that is running, as the painter has them (text_writer.zig): what a letter covers is measured in the font that draws it.
pub const Fonts = struct {
    arena: std.heap.ArenaAllocator,
    /// What the writer numbers its fonts in. Nothing is drawn.
    to: platform.display_list.Builder,
    own_files: ?text_writer.Files,
    writer: Writer,

    /// What the letters of a long page take is let go of when it is so much.
    pub const most = 4 * 1024 * 1024;

    pub fn create(ctx: *const block.Context) Allocator.Error!*Fonts {
        const self = try ctx.allocator.create(Fonts);
        self.* = .{ .arena = .init(ctx.allocator), .to = undefined, .own_files = if (ctx.tree.font_files == null) .{ .allocator = ctx.allocator } else null, .writer = undefined };
        const scratch = self.arena.allocator();
        self.to = .init(scratch);
        self.writer = .{
            .to = &self.to,
            .scratch = scratch,
            .kept = scratch,
            .files = ctx.tree.font_files orelse &self.own_files.?,
            .font_file = ctx.reader.source.fontFile,
            .font_context = ctx.reader.source.context,
        };
        return self;
    }

    pub fn deinit(self: *Fonts, allocator: Allocator) void {
        if (self.own_files) |*files| files.deinit();
        self.arena.deinit();
        allocator.destroy(self);
    }

    /// What the letters of `text` in `style` cover. (A formula with more fonts than a list has room for is one without what these say.)
    pub fn covers(self: *Fonts, style: *const LayoutStyle, text: []const u8) Allocator.Error!Writer.Covered {
        return self.writer.covers(style, text) catch |err| switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            error.TooLarge => .{},
        };
    }

    /// 5.1 for an element of `style`.
    pub fn lengthsOf(self: *Fonts, style: *const LayoutStyle) Allocator.Error!Lengths {
        const font: text_metrics.Font = .of(style);
        var out: Lengths = .{ .em = font.size, .x_height = font.xHeight() };
        const first = (self.writer.firstOf(style) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.TooLarge => null,
        }) orelse return out;
        out.scale = first.size / first.file.units_per_em;
        out.math = first.math();
        if (out.math != null) return out;
        out.scale = font.size / first.file.units_per_em;
        if (wordOf(first.file, "post", 10)) |thick| out.rule = thick * out.scale;
        if (wordOf(first.file, "OS/2", 16)) |down| out.sub = down * out.scale;
        if (wordOf(first.file, "OS/2", 24)) |up| out.super = up * out.scale;
        return out;
    }

    fn wordOf(file: *const glyphs.Font, tag: *const [4]u8, at: usize) ?f64 {
        const table = file.table(tag) catch return null;
        return if (table.len < at + 2) null else @floatFromInt(std.mem.readInt(i16, table[at..][0..2], .big));
    }

    /// `character`, the sign that `one` draws in `style` (null where no font of ours does), and what it grows with along `axis`; null where nothing has that (5.3.2, step 1).
    pub fn growing(self: *Fonts, style: *const LayoutStyle, one: ?Writer.Covered.One, character: u21, axis: Axis) Allocator.Error!?Growing {
        const shown = if (style.direction == .rtl) @import("mirrored.zig").mirrored(character) else character;
        const has_no_pair = style.direction == .rtl and shown == character;
        if (one) |own| if (own.math()) |math| {
            // (Of the other characters the glyph is the one that a text from right to left shows already.)
            const glyph = if (has_no_pair) try own.file.mirrored(self.writer.scratch, own.id) else own.id;
            for ([_]u16{ glyph, if (combining(shown) != shown) own.file.glyphOf(combining(shown)) else 0 }) |asked| if (asked != 0) if (math.construction(asked, axis)) |made|
                return .{ .fonts = self, .file = own.file, .math = math, .glyph = asked, .made = made, .axis = axis, .size = own.size, .from = .own };
            // (One that is made for formulas and has nothing for this sign has said so: the sign is as large as it is, and none of another font beside its others. But no root is without its sign.)
            if (character != root) return null;
        };
        const its = (self.writer.signsOf() catch return error.OutOfMemory);
        const math = glyphs.math.Math.of(its) orelse return null;
        for ([_]u21{ shown, combining(shown) }) |asked| {
            const glyph = its.glyphOf(asked);
            if (glyph == 0) continue;
            const made = math.construction(glyph, axis) orelse continue;
            return .{ .fonts = self, .file = its, .math = math, .glyph = glyph, .made = made, .axis = axis, .size = text_metrics.Font.of(style).size, .from = .signs, .is_mirrored = has_no_pair and character == root };
        }
        return null;
    }

    /// The one sign of our own font that has to be another from right to left and has neither a pair nor a glyph for that.
    const root = 0x221A;

    /// Of the accents that stand by themselves the one that stands on a letter (B.3, "Combining Character Equivalences"), which is the one that fonts have larger ones of.
    fn combining(character: u21) u21 {
        return switch (character) {
            '^', 0x2C6 => 0x302,
            '~', 0x2DC => 0x303,
            0xAF, 0x2C9, 0x332 => 0x305,
            0x2C7 => 0x30C,
            else => character,
        };
    }
};

/// The lengths of 5.1, in px.
pub const Lengths = struct {
    math: ?glyphs.math.Math = null,
    /// Of a unit of the font.
    scale: f64 = 0,
    em: f64,
    x_height: f64,
    /// "Default rule thickness", and OS/2's `ySubscriptYOffset` and `ySuperscriptYOffset`.
    rule: f64 = 0,
    sub: f64 = 0,
    super: f64 = 0,

    pub fn of(self: *const Lengths, which: Constant) f64 {
        if (self.math) |*math| if (math.constant(which)) |own| return own * self.scale;
        return switch (which) {
            .axisHeight => self.x_height / 2,
            .accentBaseHeight => self.x_height,
            .subscriptShiftDown => self.sub,
            .subscriptTopMax, .superscriptBottomMaxWithSubscript => 0.8 * self.x_height,
            .superscriptShiftUp => self.super,
            .superscriptBottomMin => self.x_height / 4,
            .subSuperscriptGapMin => 4 * self.rule,
            .spaceAfterScript => self.em / 24,
            .stackGapMin, .fractionNumDisplayStyleGapMin, .fractionDenomDisplayStyleGapMin, .overbarVerticalGap, .underbarVerticalGap => 3 * self.rule,
            .stackDisplayStyleGapMin => 7 * self.rule,
            .fractionNumeratorGapMin, .fractionRuleThickness, .fractionDenominatorGapMin, .overbarExtraAscender, .underbarExtraDescender, .radicalRuleThickness, .radicalExtraAscender => self.rule,
            .radicalVerticalGap => 1.25 * self.rule,
            .radicalDisplayStyleVerticalGap => self.rule + self.x_height / 4,
            .radicalKernBeforeDegree => self.em * 5 / 18,
            .radicalKernAfterDegree => -self.em * 10 / 18,
            else => 0,
        };
    }

    pub fn degreeRaise(self: *const Lengths) f64 {
        return if (self.math) |*math| math.degreeRaise() orelse 0.6 else 0.6;
    }
};

/// A sign as it was made to fit, for as long as its box has it.
pub const Sign = struct {
    pieces: []const Piece,
    character: u21,
    size: f64,
    /// Of which font the glyphs are: of the one that shows the sign in the text, or Crane's own for formulas.
    from: From,
    /// It is drawn the other way round.
    is_mirrored: bool = false,
    width: f64,
    /// Over the baseline and under it.
    ink: [2]f64,
    italic: f64,
    /// From where the text in the box begins on its baseline to where this does.
    from_text: [2]f64 = .{ 0, 0 },

    pub const From = enum { own, signs };

    /// A glyph's origin, from that of the sign to the right and down.
    pub const Piece = struct { glyph: u16, x: f64, y: f64 };

    pub fn deinit(self: *Sign, allocator: Allocator) void {
        allocator.free(self.pieces);
        self.* = undefined;
    }

    fn lower(self: *Sign, by: f64) void {
        for (@constCast(self.pieces)) |*piece| piece.y += by;
        self.ink = .{ self.ink[0] - by, self.ink[1] + by };
    }

    /// Its middle stands `over` the baseline.
    pub fn centre(self: *Sign, over: f64) void {
        self.lower((self.ink[0] - self.ink[1]) / 2 - over);
    }
};

/// A sign that can be made larger.
pub const Growing = struct {
    fonts: *Fonts,
    file: *const glyphs.Font,
    math: glyphs.math.Math,
    glyph: u16,
    made: glyphs.math.Construction,
    axis: Axis,
    size: f64,
    from: Sign.From,
    is_mirrored: bool = false,

    fn scale(self: *const Growing) f64 {
        return self.size / self.file.units_per_em;
    }

    fn advance(self: *const Growing, glyph: u16) f64 {
        return self.file.advanceOf(glyph) * self.size;
    }

    /// Over the baseline and under it.
    fn inkOf(self: *const Growing, glyph: u16) Allocator.Error![2]f64 {
        const writer = &self.fonts.writer;
        writer.outline.clear();
        try self.file.outline(writer.scratch, glyph, @floatCast(self.size), .{}, &writer.outline);
        const own = writer.outline.extent() orelse return .{ 0, 0 };
        return .{ -own.least.y, own.most.y };
    }

    /// How high it is as it stands.
    pub fn height(self: *const Growing) Allocator.Error!f64 {
        const own = try self.inkOf(self.glyph);
        return own[0] + own[1];
    }

    /// `constant` of its own font.
    pub fn length(self: *const Growing, constant: Constant) f64 {
        return (self.math.constant(constant) orelse return 0) * self.scale();
    }

    /// "The preferred inline size of a glyph stretched along the block axis" (5.3.2).
    pub fn widest(self: *const Growing) f64 {
        var out = self.advance(self.glyph);
        var n: usize = 0;
        while (self.made.variant(n)) |variant| : (n += 1) out = @max(out, self.advance(variant.glyph));
        if (self.made.assembly()) |assembly| for (0..assembly.count()) |i| {
            out = @max(out, self.advance(assembly.part(i).glyph));
        };
        return out;
    }

    /// "The algorithm to shape a stretchy glyph to inline (respectively block) dimension T" (5.3.2), steps 2 to 5.
    pub fn to(self: *const Growing, allocator: Allocator, character: u21, asked: f64) Allocator.Error!Sign {
        // (A sum of halves is a hair more than the whole, and no reason for the next larger one.)
        const target = asked - 1e-3;
        // 2.
        const own = try self.inkOf(self.glyph);
        const is_block = self.axis == .block;
        var last = self.glyph;
        // (With Crane's own signs the one of the text will do for what goes a tenth over it, as in TeX, whose `\delimiterfactor` is 901: else the parentheses around a y, which has a descender,
        // were larger than those around an x. 5.3.2 has the fonts' constructions go by the size alone, and leaves ours to us.)
        const enough = if (self.from == .signs and is_block) target * 0.901 else target;
        if ((if (is_block) own[0] + own[1] else self.advance(self.glyph)) >= enough) return self.single(allocator, character, last);
        // 3.
        var n: usize = 0;
        while (self.made.variant(n)) |variant| : (n += 1) {
            last = variant.glyph;
            if (variant.size * self.scale() >= target) return self.single(allocator, character, last);
        }
        // 4, and 5 where there is none.
        const assembly = self.made.assembly() orelse return self.single(allocator, character, last);
        return self.assembled(allocator, character, &assembly, asked);
    }

    fn single(self: *const Growing, allocator: Allocator, character: u21, glyph: u16) Allocator.Error!Sign {
        return .{
            .pieces = try allocator.dupe(Sign.Piece, &.{.{ .glyph = glyph, .x = 0, .y = 0 }}),
            .character = character,
            .size = self.size,
            .from = self.from,
            .is_mirrored = self.is_mirrored,
            .width = self.advance(glyph),
            .ink = try self.inkOf(glyph),
            .italic = (self.math.italicCorrection(glyph) orelse 0) * self.scale(),
        };
    }

    /// "The shaping of the glyph assembly" (5.3.1).
    fn assembled(self: *const Growing, allocator: Allocator, character: u21, assembly: *const glyphs.math.Assembly, target: f64) Allocator.Error!Sign {
        const unit = self.scale();
        const how = assembly.fit(@floatCast(@min(target / unit, 1e9)));
        const pieces = try allocator.alloc(Sign.Piece, how.pieces);
        errdefer allocator.free(pieces);
        const is_block = self.axis == .block;
        var out: Sign = .{ .pieces = pieces, .character = character, .size = self.size, .from = self.from, .is_mirrored = self.is_mirrored, .width = 0, .ink = .{ 0, 0 }, .italic = assembly.italic_correction * unit };
        var each = assembly.piecesOf(how);
        // (Most of them are one glyph.)
        var ink: struct { glyph: ?u16 = null, own: [2]f64 = .{ 0, 0 } } = .{};
        for (pieces) |*piece| {
            const next = each.next().?;
            if (ink.glyph != next.glyph) ink = .{ .glyph = next.glyph, .own = try self.inkOf(next.glyph) };
            const at = next.at * unit;
            // "so that its (left, bottom) coordinates are at position (x, y)", or its "(left, baseline)".
            piece.* = .{ .glyph = next.glyph, .x = if (is_block) 0 else at, .y = if (is_block) -at - ink.own[1] else 0 };
            if (is_block) out.width = @max(out.width, self.advance(next.glyph)) else for (&out.ink, ink.own) |*whole, own| {
                whole.* = @max(whole.*, own);
            }
        }
        if (is_block) out.ink[0] = how.size * unit else out.width = how.size * unit;
        return out;
    }
};
