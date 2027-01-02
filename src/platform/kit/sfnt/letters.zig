//! What a text is measured with that is set in a font of the page's own (protocol `FontLetters`; GitHub #514): how far each character that the face has
//! takes the line on, and what the face has between two of them, at the weight, the width and the size that a style asks a variable font for.
//!
//! It is read once, with the font (root.zig `decode`), and the file is a stranger's. `cmap`, `hhea` and `hmtx` are those that tables.zig has checked. The
//! others - `fvar`, `avar`, `HVAR`, `GPOS`, `kern` - are checked by no sanitizer (OTS hands them to HarfBuzz as they are): each number is read within its
//! table or not at all, and a table that says something else than it can counts as not there. The font has its advances then, and no more. What one face can
//! cost has an end: `most_page_bytes` here, and as much in each of the others (variation.zig, pairs.zig, ligatures.zig).
//!
//! Left out: what a letter looks like beside others (`GSUB`, but for the ligatures: ligatures.zig), a mark's place over its letter, and the variation of the
//! ligatures and of the lines' metrics.
//! (HarfBuzz, by which Blink, Gecko and WebKit's ports shape a text, does all of that; Crane draws nothing, and measures.)

const std = @import("std");
const platform = @import("platform");
const sorting = @import("sorting");
const bytes = @import("bytes.zig");
const sfnt = @import("sfnt.zig");
const tables = @import("tables.zig");
const pairs = @import("pairs.zig");
const ligatures = @import("ligatures.zig");
const lookups = @import("lookups.zig");
const glyphs = @import("glyphs");
const joining = glyphs.joining;
const substitutes = @import("substitutes.zig");
const Variation = @import("variation.zig").Variation;

const Allocator = std.mem.Allocator;
const Advances = platform.FontAdvances;
const Pairs = platform.FontPairs;
const tag = bytes.tag;
const u16At = bytes.u16At;
const i16At = bytes.i16At;
const u32At = bytes.u32At;

/// Of the pages of one instance: as many as a face of all of Unicode's first two planes takes, whose pages of ideographs are mostly one.
pub const most_page_bytes = 256 << 10;
/// How many instances of one face are kept. A style that asks for one more gets the last.
const most_instances = 32;

const units_per_em = 2048;

const Error = error{ Corrupt, OutOfMemory };

/// The letters of `face`, which `checked` describes; null where the face has no character.
pub fn read(allocator: Allocator, face: sfnt.Face, checked: tables.Checked, features: []const platform.FontFeature) error{OutOfMemory}!?*platform.FontLetters {
    const map = checked.cmap orelse return null;
    const self = try allocator.create(Letters);
    self.* = .{ .allocator = allocator, .arena = .init(allocator), .letters = .{ .context = self, .functions = &Letters.functions }, .units = checked.units_per_em };
    errdefer Letters.deinit(self);
    const arena = self.arena.allocator();
    self.average = i16At(face.find(tag("OS/2")) orelse &.{}, 2) catch 0;
    if (face.find(tag("head"))) |head| self.widest = @as(i32, i16At(head, 40) catch 0) - (i16At(head, 36) catch 0);
    self.zero = tables.glyphFor(checked, '0');
    const whole: Characters = .{ .map = map, .hmtx = checked.hmtx, .num_metrics = checked.hhea.num_metrics, .num_glyphs = checked.num_glyphs, .instead = try substitutes.read(arena, allocator, face, checked.num_glyphs, features) };
    self.letters.languages = try languagesOf(arena, face);
    self.adjustments = try adjustmentsOf(arena, face, features);
    self.language = platform.FontFeature.languageIn(features);
    self.goes_down = self.adjustments.lookups.len != 0 and platform.FontFeature.goDown(features);
    if (self.goes_down) if (face.find(tag("GSUB"))) |gsub| {
        self.gsub = if (face.find(tag("fvar")) != null) try arena.dupe(u8, gsub) else gsub;
    };
    if (face.find(tag("GPOS"))) |gpos| {
        const asked = try askedOf(arena, features);
        const none: []const u8 = &.{};
        for ([_]*[]const platform.FontHalf{ &self.halves, &self.halves_down }, [_]bool{ false, true }) |out, goes_down| {
            const found = try glyphs.halves.of(allocator, .{ .gsub = face.find(tag("GSUB")) orelse none, .gpos = gpos, .gdef = face.find(tag("GDEF")) orelse none }, asked, goes_down, Shown{ .characters = &whole });
            defer allocator.free(found);
            const own = try arena.alloc(platform.FontHalf, found.len);
            for (own, found) |*half, its| half.* = .{ .character = its.character, .moves = self.signed(its.moves), .narrows = self.signed(its.narrows) };
            out.* = own;
        }
    }
    self.letters.has_small_capitals = whole.instead != null and try substitutes.hasSmallCapitals(allocator, face, features);
    var few: Few = .{ .allocator = allocator };
    defer few.list.deinit(allocator);
    if (face.find(tag("GPOS")) != null or face.find(tag("kern")) != null or face.find(tag("GSUB")) != null) {
        try eachCharacter(&whole, &few, Few.take);
    }
    const variation: ?Variation = if (face.find(tag("fvar"))) |fvar| Variation.of(face, fvar) catch null else null;
    if (!isOff(features, tag("kern"))) self.kerning = try pairs.read(arena, allocator, face, self.units, checked.num_glyphs, few.list.items, if (variation) |*its| its.count else 0, platform.FontFeature.languageIn(features));
    self.ligatures = try ligatures.read(arena, allocator, face, checked.num_glyphs, few.list.items, whole.advances(self), features);
    if (map.glyphOf(checked.num_glyphs, 0x628) != null or map.glyphOf(checked.num_glyphs, 0x712) != null or map.glyphOf(checked.num_glyphs, 0x7CC) != null) if (face.find(tag("GSUB")) != null or face.find(tag("morx")) != null) {
        var forms: joining.Forms = try .ofTables(allocator, face.find(tag("GSUB")) orelse &.{}, face.find(tag("morx")) orelse &.{}, &whole);
        defer forms.deinit(allocator);
        const shapes = try arena.create(joining.Shapes);
        shapes.* = .of(&whole, &forms);
        self.shapes = shapes;
    };
    const has_syllables = if (face.find(tag("GSUB"))) |gsub| try self.keepWords(face, gsub, &whole, features) else false;
    if (variation) |*found| {
        // Another instance is made when a style asks for it: what that takes stays.
        var all: Glyphs = .{ .allocator = allocator, .seen = try .initEmpty(allocator, checked.num_glyphs) };
        defer all.deinit();
        if (found.hvar.len == 0) {
            try eachCharacter(&whole, &all, Glyphs.takeOf);
            if (self.shapes) |shapes| try shapes.each(&all);
            // (Which ones the rules for syllables lead to nobody knows before there is one.)
            if (has_syllables) for (1..checked.num_glyphs) |glyph| try all.take(@intCast(glyph));
        }
        self.letters.has_axes = true;
        self.variation = try found.keep(arena, allocator, face, checked, all.list.items);
        for (found.axes[0..found.count]) |axis| if (axis.tag == tag("opsz")) {
            self.letters.has_sizes = true;
        };
        if (!has_syllables) self.characters = try whole.kept(arena);
        return &self.letters;
    }
    _ = try self.make(whole, &.{});
    // (Its tables are the file's, which is not ours.)
    self.adjustments, self.gsub = .{ .{}, &.{} };
    return &self.letters;
}

/// `features` as the glyphs have them.
fn askedOf(arena: Allocator, features: []const platform.FontFeature) error{OutOfMemory}![]const glyphs.Feature {
    const out = try arena.alloc(glyphs.Feature, features.len);
    for (out, features) |*own, feature| own.* = .{ .tag = std.mem.toBytes(std.mem.nativeToBig(u32, feature.tag)), .value = feature.value };
    return out;
}

/// Those of `features`. The tables of a font without axes are borrowed.
fn adjustmentsOf(arena: Allocator, face: sfnt.Face, features: []const platform.FontFeature) error{OutOfMemory}!glyphs.Adjustments {
    const table = face.find(tag("GPOS")) orelse return .{};
    if (features.len == 0) return .{};
    var own: glyphs.Adjustments = try .of(arena, table, face.find(tag("GDEF")) orelse &.{}, try askedOf(arena, features));
    if (own.lookups.len != 0 and face.find(tag("fvar")) != null) {
        own.gpos = try arena.dupe(u8, own.gpos);
        own.gdef = try arena.dupe(u8, own.gdef);
    }
    return own;
}

/// The glyph that a text shows for a character: with what its features and its language have in its place.
const Shown = struct {
    characters: *const Characters,

    pub fn glyphOf(self: Shown, character: u21) u16 {
        const glyph = self.characters.glyphOf(character);
        return if (self.characters.instead) |instead| instead[glyph] else glyph;
    }
};

/// Which glyph a character has, and how wide each is, as the font itself is drawn.
const Characters = struct {
    map: tables.Map,
    hmtx: []const u8,
    num_metrics: u16,
    num_glyphs: u16,
    /// By glyph the one that the features have in its place.
    instead: ?[]const u16 = null,

    pub fn glyphOf(self: *const Characters, character: u21) u16 {
        return self.map.glyphOf(self.num_glyphs, character) orelse 0;
    }

    /// Without the file.
    fn kept(self: *const Characters, arena: Allocator) error{OutOfMemory}!Characters {
        var out = self.*;
        out.hmtx = try arena.dupe(u8, self.hmtx);
        out.map.data = try arena.dupe(u8, self.map.data);
        return out;
    }

    /// By glyph, in 1/2048 em, as the font itself is drawn, with what the features of `letters` do to each.
    fn advances(self: *const Characters, letters: *const Letters) struct {
        characters: *const Characters,
        letters: *const Letters,

        pub fn of(its: @This(), glyph: u16) ?u16 {
            if (glyph >= its.characters.num_glyphs) return null;
            const own: i32 = tables.advance(its.characters.hmtx, its.characters.num_metrics, glyph);
            return its.letters.scaled(own +| its.letters.adjustments.moveOf(glyph, null).advance);
        }
    } {
        return .{ .characters = self, .letters = letters };
    }
};

/// The characters below the ideographs and the syllables of Korean, in their order: those that may make a pair, or be one glyph with others.
const Few = struct {
    allocator: Allocator,
    list: std.ArrayList(pairs.Character) = .empty,

    fn take(self: *Few, character: u21, glyph: u16) error{OutOfMemory}!void {
        if (character < Pairs.end) try self.list.append(self.allocator, .{ .character = @intCast(character), .glyph = glyph });
    }
};

/// The glyphs that the characters of a face have, each once.
const Glyphs = struct {
    allocator: Allocator,
    seen: std.DynamicBitSetUnmanaged,
    list: std.ArrayList(u16) = .empty,

    fn deinit(self: *Glyphs) void {
        self.seen.deinit(self.allocator);
        self.list.deinit(self.allocator);
    }

    fn takeOf(self: *Glyphs, _: u21, glyph: u16) error{OutOfMemory}!void {
        return self.take(glyph);
    }

    pub fn take(self: *Glyphs, glyph: u16) error{OutOfMemory}!void {
        // (A `GSUB` may name one that the font has not got.)
        if (glyph >= self.seen.bit_length or self.seen.isSet(glyph)) return;
        self.seen.set(glyph);
        try self.list.append(self.allocator, glyph);
    }
};

const Letters = struct {
    allocator: Allocator,
    arena: std.heap.ArenaAllocator,
    letters: platform.FontLetters,
    units: u16,
    /// Of an average character and of the widest glyph, in the font's units; and the glyph of a zero.
    average: i32 = 0,
    widest: i32 = 0,
    zero: ?u16 = null,
    kerning: pairs.Kerning = .{},
    ligatures: platform.FontLigatures = .{},
    /// What the features that a style asks for do to a letter by itself: of a variable font for every instance, and of another one until its letters are read.
    adjustments: glyphs.Adjustments = .{},
    /// The text is on lines that go down, and what the features do on those to a letter that stands.
    goes_down: bool = false,
    /// The language whose rules the text has, by its tag; 0 for none.
    language: u32 = 0,
    /// Until its letters are read, or as long as it lives where it has axes: as `adjustments`.
    gsub: []const u8 = &.{},
    /// The marks that it can take the empty half of (glyphs/halves.zig). (APPROXIMATION: as the font is drawn itself, where axes move them.)
    halves: []const platform.FontHalf = &.{},
    halves_down: []const platform.FontHalf = &.{},
    /// The shapes of letters that are joined, where the font has some of Arabic, Syriac or N'Ko.
    shapes: ?*const joining.Shapes = null,
    /// Of a variable font: what an instance is made of.
    variation: ?Variation = null,
    characters: ?Characters = null,
    /// The rules of a font that has letters of a script of India, whose words are measured when a text has them (glyphs/words.zig).
    rules: ?glyphs.words.Tables = null,
    instances: std.ArrayList(Instance) = .empty,

    const Instance = struct { at: [Variation.most_axes]i16, advances: *Advances, words: ?*InstanceWords };

    const functions: platform.FontLetters.Functions = .{ .at = at, .deinit = deinit };

    /// A font whose rules are larger has its letters one behind the other. (Noto's largest, for Devanagari, has 180 KiB of them.)
    const most_rules = 2 << 20;

    /// Keeps what the words of the scripts of India, and of those whose letters are joined, are measured by, where `characters` has one of their letters and `gsub` a rule for it: whether it does.
    fn keepWords(self: *Letters, face: sfnt.Face, gsub: []const u8, characters: *const Characters, features: []const platform.FontFeature) error{OutOfMemory}!bool {
        const arena = self.arena.allocator();
        const asked = try askedOf(arena, features);
        const has_some = glyphs.fractions.areAsked(asked) or self.shapes != null or for (0..glyphs.syllables.script_count) |i| {
            if (characters.glyphOf(glyphs.syllables.letterOf(i)) != 0) break true;
        } else false;
        const none: []const u8 = &.{};
        const gpos, const gdef = .{ face.find(tag("GPOS")) orelse none, face.find(tag("GDEF")) orelse none };
        if (!has_some or gsub.len + gpos.len + gdef.len > most_rules) return false;
        self.rules = .{ .gsub = try arena.dupe(u8, gsub), .gpos = try arena.dupe(u8, gpos), .gdef = try arena.dupe(u8, gdef), .asked = asked };
        self.characters = try characters.kept(arena);
        return true;
    }

    /// The words of one instance.
    const InstanceWords = struct {
        of: *const Letters,
        characters: Characters,
        scalars: []const f32,
        place: glyphs.Place,
        words: glyphs.words.Words,

        pub fn glyphOf(self: *const InstanceWords, character: u21) u16 {
            const glyph = self.characters.glyphOf(character);
            return if (self.characters.instead) |instead| instead[glyph] else glyph;
        }

        pub fn ownGlyphOf(self: *const InstanceWords, character: u21) u16 {
            return self.characters.glyphOf(character);
        }

        pub fn advanceOf(self: *const InstanceWords, glyph: u16) i32 {
            if (glyph >= self.characters.num_glyphs) return 0;
            var steps: usize = 100_000;
            return self.of.unitsOf(&self.characters, self.scalars, glyph, &steps);
        }

        /// Protocol `FontSyllables`.
        fn widths(context: *anyopaque, characters: []const u21, each: []i32) usize {
            const self: *InstanceWords = @ptrCast(@alignCast(context));
            return self.words.widthsOf(self.of.allocator, @as(*const InstanceWords, self), self.of.units, characters, each);
        }
    };

    fn deinit(context: *anyopaque) void {
        const self: *Letters = @ptrCast(@alignCast(context));
        for (self.instances.items) |*instance| if (instance.words) |own| own.words.deinit(self.allocator);
        self.arena.deinit();
        self.instances.deinit(self.allocator);
        self.allocator.destroy(self);
    }

    /// In 1/2048 em, to either side.
    fn signed(self: *const Letters, units: i32) i16 {
        return std.math.lossyCast(i16, @divTrunc(@as(i64, units) * units_per_em, self.units));
    }

    /// In 1/2048 em.
    fn scaled(self: *const Letters, units: i32) u16 {
        return scaledTo(self.units, @max(units, 0));
    }

    /// How far `glyph` takes the line on where the axes stand as `scalars` say, in the font's units.
    fn unitsOf(self: *const Letters, characters: *const Characters, scalars: []const f32, glyph: u16, steps: *usize) i32 {
        const own: i32 = tables.advance(characters.hmtx, characters.num_metrics, glyph);
        return if (self.variation) |*variation| own + variation.advanceDelta(glyph, scalars, steps) else own;
    }

    /// What a text field counts, in 1/2048 em, where a zero is as wide as `zero` (protocol `FontAdvances.average`).
    fn ofFields(self: *const Letters, zero: ?i32) struct { f32, ?f32 } {
        const em: f32 = units_per_em / @as(f32, @floatFromInt(self.units));
        const average: f32, const widest: f32 = .{ @floatFromInt(@max(self.average, 0)), @floatFromInt(@max(self.widest, 0)) };
        if (zero) |units| {
            const wide: f32 = @floatFromInt(@max(units, 0));
            if (average > 1.7 * wide) return .{ wide * em, null };
        }
        return .{ average * em, widest * em };
    }

    /// The advances where the axes stand at `axes`.
    fn at(context: *anyopaque, axes: platform.FontAxes) error{OutOfMemory}!*const Advances {
        const self: *Letters = @ptrCast(@alignCast(context));
        const variation = if (self.variation) |*its| its else return self.instances.items[0].advances;
        const place = variation.placeOf(axes);
        for (self.instances.items) |*instance| if (std.mem.eql(i16, &instance.at, &place)) return instance.advances;
        if (self.instances.items.len == most_instances) return self.instances.items[most_instances - 1].advances;
        return self.make(self.characters.?, &place);
    }

    /// The instance at `place`, the axes' places between -1 and 1 in 1/16384; none where the font has no axis.
    fn make(self: *Letters, characters: Characters, place: []const i16) error{OutOfMemory}!*const Advances {
        try self.instances.ensureUnusedCapacity(self.allocator, 1);
        const arena = self.arena.allocator();
        const advances = try arena.create(Advances);
        advances.* = .{ .pairs = self.kerning.pairs, .ligatures = self.ligatures, .halves = self.halves, .halves_down = self.halves_down };
        const scalars: []f32 = if (self.variation) |*variation| try variation.scalars(self.allocator, place) else &.{};
        defer self.allocator.free(scalars);
        var steps: usize = Variation.most_steps;
        if (self.kerning.moves) |*moves| advances.pairs.moved = try moves.at(arena, self.allocator, place, &steps);
        var its_joins: ?*joining.Widths = null;
        if (self.shapes) |shapes| {
            const Reader = struct {
                of: *const Letters,
                characters: *const Characters,
                scalars: []const f32,
                steps: *usize,

                pub fn unitsOf(reader: @This(), glyph: u16) i32 {
                    if (glyph >= reader.characters.num_glyphs) return 0;
                    return reader.of.scaled(reader.of.unitsOf(reader.characters, reader.scalars, glyph, reader.steps));
                }
            };
            const widths = try arena.create(joining.Widths);
            widths.* = .of(Reader{ .of = self, .characters = &characters, .scalars = scalars, .steps = &steps }, shapes);
            its_joins = widths;
            advances.joins = .{ .letters = &widths.letters, .lam_alef = widths.lam_alef };
        }
        for (&advances.wide_quotes, [_]u21{ 0x2018, 0x201C }) |*is_wide, quote| {
            const glyph = (Shown{ .characters = &characters }).glyphOf(quote);
            is_wide.* = glyph != 0 and self.unitsOf(&characters, scalars, glyph, &steps) >= self.units;
        }
        advances.average, advances.widest = self.ofFields(if (self.zero) |glyph| self.unitsOf(&characters, scalars, glyph, &steps) else null);
        var pages: Pages = .{ .allocator = self.allocator };
        defer pages.deinit();
        const Taker = struct {
            of: *const Letters,
            characters: *const Characters,
            scalars: []const f32,
            steps: *usize,
            pages: *Pages,
            moved: ?*const glyphs.marks.Moved,
            standing: *const glyphs.Substitutes,
            stands: *std.ArrayList(platform.FontHalf),

            fn take(taker: *const @This(), character: u21, glyph: u16) error{OutOfMemory}!void {
                const down = if (taker.of.goes_down) taker.of.adjustments.moveOf(taker.standing.instead(glyph), taker.moved).down else 0;
                if (down != 0 and character <= 0xFFFF) try taker.stands.append(taker.of.allocator, .{ .character = @intCast(character), .moves = 0, .narrows = taker.of.signed(down) });
                const own = taker.of.unitsOf(taker.characters, taker.scalars, glyph, taker.steps) +| taker.of.adjustments.moveOf(glyph, taker.moved).advance +| down;
                // (A character is never told as not there: 0xFFFF is that.)
                try taker.pages.set(character, @min(taker.of.scaled(own), Advances.absent - 1));
            }
        };
        // On a line that goes down a letter that stands is moved as its form for such lines is.
        var standing: glyphs.Substitutes = if (self.goes_down) glyphs.Substitutes.standingIn(self.allocator, self.gsub, if (self.language != 0) &.{.{ .tag = @splat(0), .value = self.language }} else &.{}) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.BadFont => .{},
        } else .{};
        defer standing.deinit(self.allocator);
        var stands: glyphs.Place = .{ .count = if (self.variation) |*variation| variation.count else 0 };
        @memcpy(stands.at[0..place.len], place);
        const moved: ?glyphs.marks.Moved = if (self.adjustments.lookups.len == 0) null else .of(self.adjustments.gdef, &stands);
        var upright: std.ArrayList(platform.FontHalf) = .empty;
        defer upright.deinit(self.allocator);
        const taker: Taker = .{ .stands = &upright, .standing = &standing, .moved = if (moved) |*its| its else null, .of = self, .characters = &characters, .scalars = scalars, .steps = &steps, .pages = &pages };
        try eachCharacter(&characters, &taker, Taker.take);
        try pages.finish(arena, advances);
        // (A map of characters has them in their order, but one of a stranger's may not.)
        sorting.stable(platform.FontHalf, upright.items, {}, struct {
            fn before(_: void, a: platform.FontHalf, b: platform.FontHalf) bool {
                return a.character < b.character;
            }
        }.before);
        advances.stands = try arena.dupe(platform.FontHalf, upright.items);
        var instance: Instance = .{ .at = @splat(0), .advances = advances, .words = null };
        @memcpy(instance.at[0..place.len], place);
        if (self.rules) |*rules| {
            const words = try arena.create(InstanceWords);
            words.* = .{ .of = self, .characters = self.characters.?, .scalars = try arena.dupe(f32, scalars), .place = .{ .count = if (self.variation) |*variation| variation.count else 0 }, .words = .{ .tables = rules.* } };
            @memcpy(words.place.at[0..place.len], place);
            words.words.tables.moved = .of(rules.gdef, &words.place);
            instance.words = words;
            errdefer words.words.deinit(self.allocator);
            // What stands at the edge of an element, or of a line, is asked letter by letter: where the font's rules make more of one than another glyph the table has what they make of it.
            if (its_joins) |widths| if (try words.words.fillJoins(self.allocator, @as(*const InstanceWords, words), self.units, widths)) {
                advances.joins = .{ .letters = &widths.letters, .lam_alef = widths.lam_alef };
            };
            advances.syllables = .{ .context = words, .widths = InstanceWords.widths };
            advances.has_fractions = try words.words.fractionsOf(self.allocator) != null;
        }
        self.instances.appendAssumeCapacity(instance);
        return advances;
    }
};

fn scaledTo(units_of_font: u16, units: i32) u16 {
    if (units_of_font == units_per_em) return std.math.cast(u16, units) orelse std.math.maxInt(u16);
    const wide = @divFloor(@as(i64, units) * units_per_em * 2 + units_of_font, @as(i64, units_of_font) * 2);
    return std.math.cast(u16, wide) orelse std.math.maxInt(u16);
}

/// The languages that the rules of `face` know. (Of a font whose rules cannot be read, those before the place.)
fn languagesOf(arena: Allocator, face: sfnt.Face) error{OutOfMemory}![]const u32 {
    var all: std.ArrayList(u32) = .empty;
    for ([_]u32{ tag("GSUB"), tag("GPOS") }) |name| if (face.find(name)) |table| lookups.languagesOf(arena, table, &all) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Corrupt => {},
    };
    return all.items;
}

/// Whether `features` say no to what a text has without asking.
pub fn isOff(features: []const platform.FontFeature, name: u32) bool {
    var i = features.len;
    while (i != 0) {
        i -= 1;
        if (features[i].tag == name) return features[i].value == 0;
    }
    return false;
}

/// Gives `take` each character of the face and its glyph, in their order; `.notdef` is no glyph.
fn eachCharacter(characters: *const Characters, context: anytype, comptime take: fn (@TypeOf(context), u21, u16) error{OutOfMemory}!void) error{OutOfMemory}!void {
    const instead = characters.instead orelse return eachOfMap(characters, context, take);
    const Taker = struct {
        instead: []const u16,
        context: @TypeOf(context),

        fn other(self: *const @This(), character: u21, glyph: u16) error{OutOfMemory}!void {
            return take(self.context, character, self.instead[glyph]);
        }
    };
    const taker: Taker = .{ .instead = instead, .context = context };
    return eachOfMap(characters, &taker, Taker.other);
}

fn eachOfMap(characters: *const Characters, context: anytype, comptime take: fn (@TypeOf(context), u21, u16) error{OutOfMemory}!void) error{OutOfMemory}!void {
    const map = &characters.map;
    // (Of a symbol font each of the first ones may be the one from U+F000 on.)
    const least: u21 = if (map.is_of_symbols) 0x100 else 0;
    for (0..least) |character| if (map.glyphOf(characters.num_glyphs, @intCast(character))) |glyph| try take(context, @intCast(character), glyph);
    (if (map.format == 12) each12(map.data, characters.num_glyphs, context, take) else each4(map.data, least, characters.num_glyphs, context, take)) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        // (It was checked.)
        error.Corrupt => {},
    };
}

fn each4(data: []const u8, least: u21, num_glyphs: u16, context: anytype, comptime take: fn (@TypeOf(context), u21, u16) error{OutOfMemory}!void) Error!void {
    const segments: usize = try u16At(data, 6) >> 1;
    const starts = 14 + 2 * segments + 2;
    const deltas = starts + 2 * segments;
    const offsets = deltas + 2 * segments;
    for (0..segments) |i| {
        const last = try u16At(data, 14 + 2 * i);
        const first = try u16At(data, starts + 2 * i);
        const delta = try u16At(data, deltas + 2 * i);
        var offset = try u16At(data, offsets + 2 * i);
        if (offset & 1 != 0) offset = 0;
        if (first > last) continue;
        var character: u32 = @max(first, least);
        while (character <= last and character != 0xFFFF) : (character += 1) {
            const glyph: u16 = if (offset == 0) @as(u16, @intCast(character)) +% delta else glyph: {
                const own = try u16At(data, offsets + 2 * i + offset + 2 * (character - first));
                break :glyph if (own == 0) 0 else own +% delta;
            };
            if (glyph != 0 and glyph < num_glyphs) try take(context, @intCast(character), glyph);
        }
    }
}

fn each12(data: []const u8, num_glyphs: u16, context: anytype, comptime take: fn (@TypeOf(context), u21, u16) error{OutOfMemory}!void) Error!void {
    for (0..try u32At(data, 12)) |i| {
        const first = try u32At(data, 16 + 12 * i);
        const last = @min(try u32At(data, 20 + 12 * i), 0x10FFFF);
        const glyph = try u32At(data, 24 + 12 * i);
        if (first > last) continue;
        for (first..last + 1) |character| {
            const its = glyph + (character - first);
            if (its != 0 and its < num_glyphs) try take(context, @intCast(character), @intCast(its));
        }
    }
}

/// The advances of 256 characters each, while they are found.
const Pages = struct {
    allocator: Allocator,
    /// By their number, the character's upper bits.
    open: std.AutoArrayHashMapUnmanaged(u16, *[256]u16) = .empty,
    /// The one that was written last.
    last: ?struct { u16, *[256]u16 } = null,

    fn deinit(self: *Pages) void {
        for (self.open.values()) |page| self.allocator.destroy(page);
        self.open.deinit(self.allocator);
    }

    fn set(self: *Pages, character: u21, advance: u16) error{OutOfMemory}!void {
        const number: u16 = @intCast(character >> 8);
        const page = if (self.last != null and self.last.?[0] == number) self.last.?[1] else page: {
            const entry = try self.open.getOrPut(self.allocator, number);
            if (!entry.found_existing) {
                errdefer _ = self.open.pop();
                entry.value_ptr.* = try self.allocator.create([256]u16);
                entry.value_ptr.*.* = @splat(Advances.absent);
            }
            self.last = .{ number, entry.value_ptr.* };
            break :page entry.value_ptr.*;
        };
        page[character & 0xFF] = advance;
    }

    /// Into `out`, each page once: a face of ideographs has a hundred that are the same.
    fn finish(self: *Pages, arena: Allocator, out: *Advances) error{OutOfMemory}!void {
        var highest: usize = 0;
        for (self.open.keys()) |number| highest = @max(highest, number);
        if (self.open.count() == 0) return;
        const tops = try arena.alloc(u16, highest + 1);
        @memset(tops, 0);
        var kept: std.ArrayList([256]u16) = .empty;
        defer kept.deinit(self.allocator);
        var known: std.AutoHashMapUnmanaged(u64, u16) = .empty;
        defer known.deinit(self.allocator);
        for (self.open.keys(), self.open.values()) |number, page| {
            const entry = try known.getOrPut(self.allocator, std.hash.Wyhash.hash(0, std.mem.asBytes(page)));
            if (!entry.found_existing) {
                // The characters beyond are those of another font.
                if ((kept.items.len + 1) * @sizeOf([256]u16) > most_page_bytes) {
                    _ = known.remove(entry.key_ptr.*);
                    continue;
                }
                try kept.append(self.allocator, page.*);
                entry.value_ptr.* = @intCast(kept.items.len);
            }
            tops[number] = entry.value_ptr.*;
        }
        out.tops = tops;
        out.pages = try arena.dupe([256]u16, kept.items);
    }
};
