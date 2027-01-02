//! The page's own fonts among a style's (protocol `LayoutStyle.fonts`; GitHub #514): one `Face` for all fonts of the style's list, as text_metrics.zig measures with
//! one. A character has the advance of the first font that has it, a page's own or an installed one, in the order of the list, and two characters stand closer
//! where one font has both and says so, or shows both as one glyph. A font of symbols shows a whole word as one (`unitsOfWord`). The lines are as high as in the first font that is for a space (CSS Fonts 4 5.1, "first available font").
//!
//! It is made when a text is measured in the style first, and kept with the fonts (`LayoutFonts.made`). What most text is - the letters and digits of ASCII - is
//! put into the same tables that an installed face has, so that a word is read as fast. The others are found by pages of 256 characters, each filled when
//! the first one of it is met: a page in Chinese has its font in a hundred files with a hundred ranges each, and asks for a few thousand characters.

const std = @import("std");
const invariant = @import("invariant");
const platform = @import("platform");
const text_metrics = @import("text_metrics.zig");
const trims = @import("trims.zig");
const emoji = @import("emoji.zig");
const machine_fonts = @import("machine_fonts.zig");
const font_kerning = @import("font_kerning.zig");
const joining = @import("glyphs").joining;

const Allocator = std.mem.Allocator;
const Face = text_metrics.Face;
const LayoutFonts = platform.LayoutFonts;
const units_per_em = text_metrics.units_per_em;

/// A font of the list.
pub const Font = union(enum) {
    page: *const platform.LayoutFace,
    installed: Installed,

    /// `scale`: how large its letters are drawn beside the font size (`LayoutFace.scale`).
    pub const Installed = struct { face: *const Face, scale: f32 = 1 };

    pub fn scale(self: Font) f32 {
        return switch (self) {
            .page => |face| face.scale,
            .installed => |its| its.scale,
        };
    }
};

/// The characters `number * 256` and on.
const Page = struct {
    units: [256]u16,
    /// Whose each is, by its place in `PageFonts.list`; that of nobody's is `nobody`.
    owners: [256]u8 = @splat(nobody),

    /// Among `units`: that of a character which no font of the list has, and the machine's may; it is asked when a text has it.
    const later = 0xFFFF;
};

const nobody = 0xFF;

pub const PageFonts = struct {
    allocator: Allocator,
    arena: std.heap.ArenaAllocator,
    face: Face,
    kerning: font_kerning.Kerning = .{},
    /// In the list's order; the last one is an installed font, in which what no font before it has is shown.
    list: []const Font,
    /// Of each of them that is an installed font, or that a rule's `local()` names, what that has between two letters: a font file of ours says nothing of it.
    known_pairs: []const ?*const font_kerning.Kerning = &.{},
    /// The pages of Unicode's planes, each when one of its characters was met. (A letter in Chinese is mostly of another page than the one before it.)
    planes: [17]?*[256]?*Page = @splat(null),
    /// Which of the list has the space, whose lines are those of a text.
    primary: u8 = 0,
    /// Those of the list as faces, once their lines are asked for (`faceOfOwner`).
    alone: []?*const Face = &.{},
    /// Whether a font of the list has a glyph for a whole word (`unitsOfWord`).
    has_words: bool = false,
    /// Whether a font of the list has fractions, which its style asks for (fractions.zig).
    has_fractions: bool = false,
    /// The face with its letters shown in another way, once that was asked for.
    shown_faces: std.EnumArray(Face.How, ?*const Face) = .initFill(null),
    /// The same fonts where each is as large as `font-size-adjust` has it, by what that measures them, once that was asked for.
    adjusted: std.EnumArray(platform.LayoutFontMeasure, ?*PageFonts) = .initFill(null),

    pub fn shown(self: *PageFonts, how: Face.How) Allocator.Error!*const Face {
        if (self.shown_faces.get(how)) |known| return known;
        const made = try self.arena.allocator().create(Face);
        made.* = .shown(&self.face, how);
        self.shown_faces.set(how, made);
        return made;
    }

    /// Whether the font that `character` is shown in has small capitals of its own, which its advances are of then.
    pub fn hasSmallCapitals(self: *PageFonts, character: u21) bool {
        const font = self.fontOf(character);
        return font == .page and font.page.has_small_capitals;
    }

    /// The face of the fonts of `style`, which has some of the page's own; null without memory for it.
    pub fn faceOf(fonts: *LayoutFonts, style: *const platform.LayoutStyle) ?*const Face {
        if (fonts.made == null) {
            const self = make(fonts, style, null) catch return null;
            fonts.made = self;
            fonts.free_made = free;
        }
        const self: *PageFonts = @ptrCast(@alignCast(fonts.made.?));
        if (style.font_size_adjust >= 0) {
            const own = self.adjusted.getPtr(style.font_size_adjust_by);
            if (own.* == null) own.* = make(fonts, style, style.font_size_adjust_by) catch return &self.face;
            return &own.*.?.face;
        }
        return &self.face;
    }

    fn free(made: *anyopaque) void {
        const self: *PageFonts = @ptrCast(@alignCast(made));
        for (&self.adjusted.values) |own| if (own) |its| free(its);
        const allocator = self.allocator;
        self.arena.deinit();
        allocator.destroy(self);
    }

    fn make(fonts: *LayoutFonts, style: *const platform.LayoutStyle, adjusted: ?platform.LayoutFontMeasure) Allocator.Error!*PageFonts {
        const allocator = fonts.allocator;
        const self = try allocator.create(PageFonts);
        errdefer allocator.destroy(self);
        self.* = .{ .allocator = allocator, .arena = .init(allocator), .face = undefined, .list = &.{} };
        errdefer self.arena.deinit();
        const arena = self.arena.allocator();
        const cut: text_metrics.Cut = .of(style);
        // The installed ones that the list names before a font of the page's own, and the one that it ends with.
        var list: std.ArrayList(Font) = .empty;
        var names = std.mem.splitScalar(u8, style.family(), ',');
        var behind: u8 = 0;
        for (fonts.faces) |*face| {
            while (behind < face.behind) : (behind += 1) if (text_metrics.named(names.next() orelse break)) |installed| try list.append(arena, .{ .installed = .{ .face = installed.face(cut) } });
            if (list.items.len == nobody - 1) break;
            try list.append(arena, .{ .page = face });
        }
        try list.append(arena, .{ .installed = .{ .face = text_metrics.faceFor(names.rest(), style.font_generic, cut) } });
        self.list = list.items;
        const known_pairs = try arena.alloc(?*const font_kerning.Kerning, self.list.len);
        for (known_pairs, self.list) |*known, font| known.* = switch (font) {
            .installed => |its| its.face.kerning,
            .page => |face| if (text_metrics.faceCalled(face.local_name)) |its| its.kerning else null,
        };
        self.known_pairs = known_pairs;
        for (fonts.faces) |*face| if (face.advances.ligatures.words.len != 0 and (face.ligatures or face.advances.ligatures.are_required)) {
            self.has_words = true;
        };
        for (fonts.faces) |*face| if (face.advances.has_fractions) {
            self.has_fractions = true;
        };
        const primary = for (list.items, 0..) |font, i| {
            if (font == .installed or font.page.isFor(' ')) break i;
        } else invariant.fail(@src(), "the list ends with an installed font");
        self.primary = @intCast(primary);
        // CSS Fonts 5 3.4: "each font" has the size in which its own measure is what the property says: `Font.size` is that of the primary one.
        if (adjusted) |by| {
            const wanted = measured(list.items[primary], by);
            for (list.items, 0..) |*font, i| {
                const times: f32 = @floatCast(wanted / measured(font.*, by));
                if (i != primary and std.math.isFinite(times)) font.* = try inSize(arena, font.*, times);
            }
        }
        self.face = faceWithLines(list.items[primary]);
        self.face.page = self;
        self.face.square = false;
        const first = try self.pageOf(0);
        for (&self.face.advances, first.units[0x20..]) |*own, units| own.* = units;
        self.face.letters = @splat(0);
        for (0..0x80) |byte| if (std.ascii.isAlphanumeric(@intCast(byte))) {
            // (A digit is then as wide as what stands around it makes it.)
            if (!self.has_fractions or !std.ascii.isDigit(@intCast(byte))) self.face.letters[byte] = first.units[byte];
        };
        try self.pairAscii(arena, first);
        self.face.kerning = &self.kerning;
        return self;
    }

    /// What `font-size-adjust` measures `font` by, in 1/2048 em.
    fn measured(font: Font, by: platform.LayoutFontMeasure) f64 {
        return switch (font) {
            .installed => |its| its.face.measure(by),
            .page => |face| switch (by) {
                .ex_height => face.x_height * units_per_em,
                .cap_height => face.cap_height * units_per_em,
                .ch_width => @floatFromInt(scaled(face.scale, face.advances.of('0') orelse units_per_em / 2)),
                .ic_width, .ic_height => units_per_em,
            },
        };
    }

    /// `font` with all of it so many times as large.
    fn inSize(arena: Allocator, font: Font, times: f32) Allocator.Error!Font {
        switch (font) {
            .installed => |its| return .{ .installed = .{ .face = its.face, .scale = its.scale * times } },
            .page => |face| {
                const own = try arena.create(platform.LayoutFace);
                own.* = face.*;
                inline for (.{ "scale", "ascent", "descent", "line_gap", "x_height", "cap_height", "alphabetic" }) |length| @field(own, length) *= times;
                inline for (.{ "hanging", "ideographic", "ideographic_over", "ideographic_ink_over", "ideographic_ink_under", "mathematical" }) |length| if (@field(own, length)) |*its| {
                    its.* *= times;
                };
                return .{ .page = own };
            },
        }
    }

    /// The face of one font of a list, with what its lines are made of, and no letters where it is one of the page's own.
    fn faceWithLines(font: Font) Face {
        return switch (font) {
            .installed => |installed| its: {
                var out = installed.face.*;
                if (installed.scale == 1) break :its out;
                inline for (.{ "ascent", "descent", "line_gap", "x_height", "cap_height", "alphabetic", "average" }) |length| @field(out, length) *= installed.scale;
                inline for (.{ "hanging", "ideographic", "ideographic_over", "ideographic_ink_over", "ideographic_ink_under", "mathematical", "widest" }) |length| if (@field(out, length)) |*own| {
                    own.* *= installed.scale;
                };
                break :its out;
            },
            .page => |face| .{
                .ascent = inUnits(face.ascent),
                .descent = inUnits(face.descent),
                .line_gap = inUnits(face.line_gap),
                .x_height = face.x_height * units_per_em,
                .cap_height = face.cap_height * units_per_em,
                .hanging = if (face.hanging) |its| its * units_per_em else null,
                .ideographic = if (face.ideographic) |its| its * units_per_em else null,
                .ideographic_over = if (face.ideographic_over) |its| its * units_per_em else null,
                .ideographic_ink_over = if (face.ideographic_ink_over) |its| its * units_per_em else null,
                .ideographic_ink_under = if (face.ideographic_ink_under) |its| its * units_per_em else null,
                .mathematical = if (face.mathematical) |its| its * units_per_em else null,
                .alphabetic = face.alphabetic * units_per_em,
                .average = face.advances.average * face.scale,
                .widest = if (face.advances.widest) |widest| widest * face.scale else null,
                .advances = undefined,
            },
        };
    }

    /// The fonts beside the first one that `text` has letters of, each once, into `out`: a line with it is as high as theirs too where nothing says how high (`line-height: normal`).
    pub noinline fn othersIn(self: *PageFonts, text: []const u8, out: *[4]*const Face) []const *const Face {
        var count: usize = 0;
        const first = self.pageOf(0) catch return &.{};
        var at: usize = 0;
        while (at < text.len) {
            const character = text_metrics.decoded(text, &at);
            const owner = if (character < 0x80) first.owners[character] else owner: {
                if (text_metrics.isZeroWidth(character)) continue;
                const page = self.pageOf(@intCast(character >> 8)) catch continue;
                break :owner page.owners[character & 0xFF];
            };
            // (What none of them has is shown in a font of the machine, where that has it: `fill` says that it is of the last one.)
            const face = if (owner == self.list.len - 1 and machine_fonts.isAskedFor(self.ending(), character)) machine_fonts.linesOf(self.ending(), character) orelse continue else of_list: {
                if (owner == self.primary or owner == nobody or character <= ' ') continue;
                break :of_list self.faceOfOwner(owner) catch continue;
            };
            if (std.mem.indexOfScalar(*const Face, out[0..count], face) != null) continue;
            if (face.ascent <= self.face.ascent and face.descent <= self.face.descent and face.line_gap <= self.face.line_gap) continue;
            out[count] = face;
            count += 1;
            if (count == out.len) break;
        }
        return out[0..count];
    }

    fn faceOfOwner(self: *PageFonts, owner: u8) Allocator.Error!*const Face {
        const arena = self.arena.allocator();
        if (self.alone.len == 0) {
            self.alone = try arena.alloc(?*const Face, self.list.len);
            @memset(self.alone, null);
        }
        if (self.alone[owner]) |known| return known;
        const made = try arena.create(Face);
        made.* = faceWithLines(self.list[owner]);
        self.alone[owner] = made;
        return made;
    }

    /// The pairs of two characters of ASCII, into the tables that a word is read by.
    fn pairAscii(self: *PageFonts, arena: Allocator, first: *const Page) Allocator.Error!void {
        self.kerning = .{ .page = self };
        var rows: std.ArrayList(u16) = .empty;
        var ends: std.ArrayList([2]u64) = .empty;
        var seconds: std.ArrayList(u16) = .empty;
        var units: std.ArrayList(i16) = .empty;
        try rows.append(arena, 0);
        for (0x20..0x7F) |begins| {
            const owner = first.owners[begins];
            if (owner == nobody) continue;
            // (Most letters end no pair with it.)
            var follow: std.StaticBitSet(0x80) = .empty;
            var between_: [0x80]i16 = undefined;
            if (self.known_pairs[owner]) |known| {
                for (0x20..0x7F) |second| {
                    between_[second] = known.between(@intCast(begins), @intCast(second));
                    if (between_[second] != 0) follow.set(second);
                }
            } else {
                const face = self.list[owner].page;
                const pairs = face.advances.pairs.of(@intCast(begins));
                for (pairs.seconds, 0..) |second, i| {
                    if (second >= 0x80) break;
                    follow.set(second);
                    between_[second] = pairs.unitsAt(i);
                }
                if (face.ligatures) for (face.advances.ligatures.pairsOf(@intCast(begins))) |pair| {
                    const second = pair.letters & 0xFFFF;
                    if (second >= 0x80) break;
                    follow.set(second);
                    between_[second] = pair.units;
                };
            }
            const scale = self.list[owner].scale();
            if (scale != 1) for (&between_, 0..) |*one, second| if (follow.isSet(second)) {
                one.* = scaledBetween(scale, one.*);
            };
            var row: [2]u64 = @splat(0);
            var each = follow.iterator(.{});
            while (each.next()) |follows| {
                if (follows < 0x20 or follows == 0x7F or first.owners[follows] != owner or between_[follows] == 0) continue;
                row[follows >> 6] |= @as(u64, 1) << @intCast(follows & 63);
                try seconds.append(arena, @intCast(follows));
                try units.append(arena, between_[follows]);
            }
            if (row[0] | row[1] == 0) continue;
            try ends.append(arena, row);
            try rows.append(arena, @intCast(seconds.items.len));
            self.kerning.ascii[begins] = @intCast(ends.items.len);
        }
        self.kerning.starts = rows.items;
        self.kerning.ascii_ends = ends.items;
        self.kerning.seconds = seconds.items;
        self.kerning.units = units.items;
    }

    /// The advance of `character`, in 1/2048 em.
    pub fn unitsOf(self: *PageFonts, character: u21) u16 {
        const last = self.list[self.list.len - 1].installed;
        const page = self.pageOf(@intCast(character >> 8)) catch return text_metrics.unitsOf(last.face, character);
        const own = &page.units[character & 0xFF];
        if (own.* == Page.later) own.* = @min(scaled(last.scale, text_metrics.unitsOf(last.face, character)), Page.later - 1);
        return own.*;
    }

    /// What the font of both `first` and `second` has between them.
    pub noinline fn between(self: *PageFonts, first: u21, second: u21) i16 {
        // (0: no letter came before. A text of ideographs asks at each of them.)
        const end = platform.FontPairs.end;
        if (first == 0 or first >= end or second >= end) return 0;
        const page = self.pageOf(@intCast(first >> 8)) catch return 0;
        const owner = page.owners[first & 0xFF];
        const other = self.pageOf(@intCast(second >> 8)) catch return 0;
        const asSpace = font_kerning.Kerning.asSpace;
        return self.ofOne(owner, other.owners[second & 0xFF], asSpace(first), asSpace(second));
    }

    /// How much more than an em `character` takes of a line that goes down where it stands upright on it: less than nothing where its style asks its font for that.
    pub noinline fn standsIn(self: *PageFonts, character: u21) i16 {
        const font = self.fontOf(character);
        if (font != .page or font.page.advances.stands.len == 0) return 0;
        return if (platform.FontHalf.in(font.page.advances.stands, character)) |own| scaledBetween(font.scale(), own.narrows) else 0;
    }

    /// What the font that shows `character` takes away of it where it is a mark with an empty half (trims.zig).
    pub noinline fn halfOf(self: *PageFonts, character: u21, on: trims.On) ?platform.FontHalf {
        const font = self.fontOf(character);
        var half = switch (font) {
            .installed => |its| text_metrics.halfOf(its.face, character, on),
            .page => |face| if (platform.FontHalf.in(if (on.down) face.advances.halves_down else face.advances.halves, character)) |own| own.* else null,
        } orelse return null;
        half.moves, half.narrows = .{ scaledBetween(font.scale(), half.moves), scaledBetween(font.scale(), half.narrows) };
        return half;
    }

    /// How wide `word` is, in 1/2048 em, where the font that has its letters shows it as one glyph: "arrow_forward" in a font of symbols is an arrow. Null for any
    /// other word. (A word that only begins with one that has a glyph - "arrows" - counts letter by letter here, and is the glyph and an "s" in a browser.)
    pub noinline fn unitsOfWord(self: *PageFonts, word: []const u8) ?u16 {
        if (word.len < 3 or word.len > platform.FontLigatures.most_letters) return null;
        const first = self.pageOf(0) catch return null;
        const owner = first.owners[word[0]];
        if (owner == nobody or self.list[owner] != .page) return null;
        const face = self.list[owner].page;
        const ligatures = &face.advances.ligatures;
        if (ligatures.words.len == 0 or !face.ligatures and !ligatures.are_required) return null;
        for (word) |letter| if (letter >= 0x80 or first.owners[letter] != owner) return null;
        return scaled(face.scale, ligatures.ofWord(word) orelse return null);
    }

    fn ofOne(self: *const PageFonts, owner: u8, other: u8, first: u21, second: u21) i16 {
        if (owner != other or owner == nobody) return 0;
        if (self.known_pairs[owner]) |known| return scaledBetween(self.list[owner].scale(), known.between(first, second));
        return scaledBetween(self.list[owner].scale(), switch (self.list[owner]) {
            .installed => 0,
            .page => |face| (if (face.ligatures) face.advances.ligatures.between(first, second) else null) orelse face.advances.pairs.between(first, second),
        });
    }

    /// How much wider the text is for `second`, which is joined to `first` in the font of both (glyphs/joining.zig `wider`). The joiner is of any font: it stands for a letter on another line or in
    /// another element.
    pub noinline fn joined(self: *PageFonts, is_joined: bool, first: u21, second: u21) i16 {
        const page = self.pageOf(@intCast(first >> 8)) catch return 0;
        const other = self.pageOf(@intCast(second >> 8)) catch return 0;
        const owner = if (first == joining.joiner) other.owners[second & 0xFF] else page.owners[first & 0xFF];
        if (owner == nobody or second != joining.joiner and owner != other.owners[second & 0xFF]) return 0;
        return scaledBetween(self.list[owner].scale(), switch (self.list[owner]) {
            .installed => |installed| installed.face.widerBy(is_joined, first, second),
            .page => |face| joining.wider(face.advances.joins.letters, &face.advances.joins.lam_alef, is_joined, first, second),
        });
    }

    /// Whether a font of the list has rules for a script whose letters are joined: words of it are asked of `syllables`, a width for each character.
    pub fn joinsByRules(self: *const PageFonts) bool {
        return for (self.list) |*font| {
            if (font.* == .page and font.page.advances.syllables != null and font.page.advances.joins.letters.len != 0) break true;
        } else false;
    }

    /// How wide `alef` is by itself, and behind `lam`, which is joined to a letter before it where `is_joined`, by the rules of their font; null where it has none.
    pub noinline fn alefBehind(self: *PageFonts, is_joined: bool, lam: u21, alef: u21) ?struct { alone: i32, behind: i32 } {
        if (!self.joinsByRules()) return null;
        var each: [3]i32 = undefined;
        if (self.syllables(&.{alef}, &each) != 1) return null;
        const alone = each[0];
        const characters = [_]u21{ joining.joiner, lam, alef };
        const asked = characters[@intFromBool(!is_joined)..];
        if (self.syllables(asked, &each) != asked.len) return null;
        return .{ .alone = std.math.clamp(alone, 0, std.math.maxInt(i16)), .behind = std.math.clamp(each[asked.len - 1], 0, std.math.maxInt(i16)) };
    }

    /// How wide each syllable of `characters` is in the font that has all of them, into `each`: how many they are, and 0 where it has no rules for them or none has all (syllabic.zig).
    pub noinline fn syllables(self: *PageFonts, characters: []const u21, each: []i32) usize {
        var owner: u8 = nobody;
        for (characters) |character| {
            if (text_metrics.isIgnorable(character)) continue;
            const own = (self.pageOf(@intCast(character >> 8)) catch return 0).owners[character & 0xFF];
            if (owner != nobody and own != owner) return 0;
            owner = own;
        }
        // (What no font of the page's has is the last one's, which asks the machine.)
        const font = self.list[if (owner == nobody) self.list.len - 1 else owner];
        const count = switch (font) {
            .page => |face| if (face.advances.syllables) |its| its.widths(its.context, characters, each) else 0,
            .installed => |its| machine_fonts.syllables(its.face, characters, each),
        };
        if (font.scale() != 1) for (each[0..count]) |*own| {
            // (Bounded, as `scaled` has it for a letter.)
            own.* = std.math.lossyCast(i32, @round(@as(f32, @floatFromInt(own.*)) * font.scale()));
        };
        return count;
    }

    /// In which font of the page's own the characters `all` of an emoji are shown, which are more than one.
    pub const Emoji = union(enum) {
        /// In that of the first of them, as that character is by itself: the others say how it is to look, and it does.
        alone,
        /// In this one, as one letter where it has one.
        page: *const platform.LayoutFace,
        /// In none.
        none,
    };

    /// CSS Fonts 4 5.3: a selector says whether the emoji is to be a picture in colours, and a font that has it so goes before one that has it otherwise, wherever the two are in the list. Chrome 160 and
    /// Firefox 162; Safari 27.3 takes the first that has the character. (APPROXIMATION: a font with letters in colours has all of its emoji so.)
    pub fn ofEmoji(self: *PageFonts, all: []const u21) Emoji {
        const wanted: enum { picture, text, any } = switch (all[1]) {
            emoji.as_picture => .picture,
            emoji.as_text => .text,
            else => .any,
        };
        const is_one = all.len == 2 and wanted != .any;
        const first = self.fontOf(all[0]);
        if (first == .page and isIn(first.page, all) and (wanted == .any or first.page.has_colours == (wanted == .picture))) return if (is_one) .alone else .{ .page = first.page };
        if (wanted != .any) for (self.list) |font| {
            if (font == .page and font.page.has_colours == (wanted == .picture) and isIn(font.page, all)) return .{ .page = font.page };
        };
        // (Those of the machine are in colours: none of the page's is for such a one.)
        if (wanted == .picture or first != .page or !isIn(first.page, all)) return .none;
        return if (is_one) .alone else .{ .page = first.page };
    }

    /// Whether `face` has each of `all`, but what nobody sees.
    fn isIn(face: *const platform.LayoutFace, all: []const u21) bool {
        for (all) |character| if (!text_metrics.isIgnorable(character) and (!face.isFor(character) or face.advances.of(character) == null)) return false;
        return true;
    }

    /// The advance of `character` in `face`, one of the list's, in 1/2048 em.
    pub fn unitsIn(face: *const platform.LayoutFace, character: u21) u16 {
        return scaled(face.scale, face.advances.of(character) orelse 0);
    }

    /// The installed font that the list ends with.
    pub fn ending(self: *const PageFonts) *const Face {
        return self.list[self.list.len - 1].installed.face;
    }

    /// The font that `character` is shown in: the last one of the list where none has it.
    pub fn fontOf(self: *PageFonts, character: u21) Font {
        const last = self.list[self.list.len - 1];
        const page = self.pageOf(@intCast(character >> 8)) catch return last;
        const owner = page.owners[character & 0xFF];
        return if (owner == nobody) last else self.list[owner];
    }

    fn pageOf(self: *PageFonts, number: u16) Allocator.Error!*Page {
        if (self.planes[number >> 8]) |plane| if (plane[number & 0xFF]) |page| return page;
        return self.makePage(number);
    }

    noinline fn makePage(self: *PageFonts, number: u16) Allocator.Error!*Page {
        const arena = self.arena.allocator();
        const plane = self.planes[number >> 8] orelse plane: {
            const made = try arena.create([256]?*Page);
            made.* = @splat(null);
            self.planes[number >> 8] = made;
            break :plane made;
        };
        const page = try arena.create(Page);
        self.fill(page, number);
        plane[number & 0xFF] = page;
        return page;
    }

    fn fill(self: *const PageFonts, page: *Page, number: u16) void {
        page.* = .{ .units = undefined };
        const first = @as(u32, number) << 8;
        for (self.list, 0..) |font, owner| switch (font) {
            .page => |face| for (face.ranges) |range| {
                if (range.first > first + 0xFF or range.last < first) continue;
                for (@max(range.first, first)..@min(range.last, first + 0xFF) + 1) |character| {
                    const at = character - first;
                    if (page.owners[at] != nobody) continue;
                    const units = face.advances.of(@intCast(character)) orelse continue;
                    page.owners[at] = @intCast(owner);
                    page.units[at] = scaled(face.scale, units);
                }
            },
            .installed => |installed| for (&page.owners, &page.units, first..) |*its, *units, character| {
                if (its.* != nobody) continue;
                // The last one shows what nobody has.
                const is_its = text_metrics.hasCharacter(installed.face, @intCast(character));
                if (owner != self.list.len - 1 and !is_its) continue;
                its.* = @intCast(owner);
                units.* = if (is_its) scaled(installed.scale, text_metrics.unitsOf(installed.face, @intCast(character))) else Page.later;
            },
        };
        // What nobody sees and what stands over the letter before it advances nothing, whatever its glyph is wide (HarfBuzz zeroes both), and a space that does not
        // break is a space (Blink).
        for (&page.units, first..) |*units, character| if (text_metrics.isZeroWidth(@intCast(character))) {
            units.* = 0;
        };
        // (But one that is of a font before that of the space, whose range names it, is that font's.)
        if (number == 0 and page.owners[0xA0] >= page.owners[' ']) {
            page.units[0xA0] = page.units[' '];
            page.owners[0xA0] = page.owners[' '];
        }
        // (A hyphen where no line ends is one like any other: the first font that has either shows it, as HarfBuzz has it.)
        if (number == 0x20 and page.owners[0x10] != nobody and page.owners[0x11] > page.owners[0x10]) {
            page.units[0x11] = page.units[0x10];
            page.owners[0x11] = page.owners[0x10];
        }
    }
};

/// A length of a font size of 1 px in 1/2048 em.
fn inUnits(length: f64) f64 {
    return std.math.clamp(length * units_per_em, 0, 65535);
}

fn scaledBetween(scale: f32, units: i16) i16 {
    if (scale == 1) return units;
    return @intFromFloat(@round(std.math.clamp(@as(f32, @floatFromInt(units)) * scale, -32768, 32767)));
}

fn scaled(scale: f32, units: u16) u16 {
    if (scale == 1) return units;
    return @intFromFloat(@round(std.math.clamp(@as(f32, @floatFromInt(units)) * scale, 0, Page.later - 1)));
}

// ---------------------------------------------------------------------------

const testing = std.testing;

/// Fonts whose advances are one number each, of the characters `from` to `to`.
pub const TestFonts = struct {
    fonts: LayoutFonts,
    faces: [3]platform.LayoutFace = undefined,
    advances: [3]platform.FontAdvances = undefined,
    pages: [3][1][256]u16 = undefined,

    const functions: LayoutFonts.Functions = .{ .retain = ignore, .release = ignore };

    fn ignore(_: *LayoutFonts) void {}

    const Of = struct { units: u16, from: u8 = 0, to: u8 = 0xFF, scale: f32 = 1, behind: u8 = 0, ranges: []const platform.LayoutFace.Range = &.{.{ .first = 0, .last = 0x10FFFF }}, pairs: platform.FontPairs = .{}, ligatures: platform.FontLigatures = .{}, takes: bool = true, has_colours: bool = false, tops: []const u16 = &.{1}, syllables: ?platform.FontSyllables = null, halves: []const platform.FontHalf = &.{} };

    pub fn init(self: *TestFonts, of: []const Of) void {
        for (of, 0..) |one, i| {
            for (&self.pages[i][0], 0..) |*units, character| units.* = if (character >= one.from and character <= one.to) one.units else platform.FontAdvances.absent;
            self.advances[i] = .{ .tops = one.tops, .pages = &self.pages[i], .average = 900, .widest = 3000, .pairs = one.pairs, .ligatures = one.ligatures, .syllables = one.syllables, .halves = one.halves, .halves_down = one.halves };
            self.faces[i] = .{ .advances = &self.advances[i], .scale = one.scale, .ascent = one.scale, .descent = 0.25 * one.scale, .line_gap = 0, .x_height = 0.5, .cap_height = 0.7, .ranges = one.ranges, .behind = one.behind, .has_colours = one.has_colours, .font = &self.pages[i], .ligatures = one.takes };
        }
        self.fonts = .{ .faces = self.faces[0..of.len], .functions = &functions, .allocator = testing.allocator };
    }

    pub fn deinit(self: *TestFonts) void {
        if (self.fonts.free_made) |its| its(self.fonts.made.?);
    }

    fn style(self: *TestFonts, families: []const u8) platform.LayoutStyle {
        var out: platform.LayoutStyle = .{ .font_size = 2048, .font_generic = .sans_serif, .fonts = &self.fonts };
        @memcpy(out.font_family[0..families.len], families);
        out.font_family_len = @intCast(families.len);
        return out;
    }
};

test "a character is as wide as in the first font of the list that is for it and has it" {
    const Font_ = text_metrics.Font;
    var fonts: TestFonts = undefined;
    // Small letters in one, as Google cuts a family up, and all of ASCII in another behind Arial.
    fonts.init(&.{ .{ .units = 1000, .ranges = &.{.{ .first = 'a', .last = 'z' }} }, .{ .units = 1500, .to = 0x7F, .behind = 1 } });
    defer fonts.deinit();
    const style = fonts.style("arial,times");
    const font: Font_ = .of(&style);
    const arial = Font_.of(&.{ .font_size = 2048, .font_generic = .sans_serif });
    try testing.expectEqual(2000, font.width("ab"));
    // Arial has the capitals, and is what the lines are as high as: the first font is not for a space.
    try testing.expectEqual(arial.width("AV"), font.width("AV"));
    try testing.expectEqual(arial.ascent(), font.ascent());
    try testing.expectEqual(arial.advance('\u{416}'), font.advance('\u{416}'));
    // Two fonts have nothing between them.
    try testing.expectEqual(arial.advance('A') + 1000, font.width("Av"));
    // The same face each time.
    try testing.expectEqual(font.face, Font_.of(&style).face);
}

test "an emoji that says how it is to look is in the first font that has it so (CSS Fonts 4 5.3)" {
    // (The copyright sign is one, by itself a letter.)
    const plain, const picture, const text = .{ "\u{A9}", "\u{A9}\u{FE0F}", "\u{A9}\u{FE0E}" };
    for ([_]bool{ false, true }) |is_first| {
        var fonts: TestFonts = undefined;
        fonts.init(&.{ .{ .units = if (is_first) 2500 else 1000, .has_colours = is_first }, .{ .units = if (is_first) 1000 else 2500, .has_colours = !is_first } });
        defer fonts.deinit();
        const style = fonts.style("");
        const font: text_metrics.Font = .of(&style);
        try testing.expectEqual(@as(f64, if (is_first) 2500 else 1000), font.width(plain));
        try testing.expectEqual(2500, font.width(picture));
        try testing.expectEqual(1000, font.width(text));
    }
}

test "an emoji is a letter or a picture as `font-variant-emoji` says, where the text does not (CSS Fonts 4 6.12)" {
    // U+2139 is a letter by itself, and U+2728 a picture.
    const tops = comptime tops: {
        var out: [0x28]u16 = @splat(0);
        out[0x21], out[0x27] = .{ 1, 1 };
        break :tops out;
    };
    const colours = 2500;
    const lines = 1000;
    for ([_]bool{ false, true }) |is_first| {
        var fonts: TestFonts = undefined;
        fonts.init(&.{ .{ .units = if (is_first) colours else lines, .has_colours = is_first, .tops = &tops }, .{ .units = if (is_first) lines else colours, .has_colours = !is_first, .tops = &tops } });
        defer fonts.deinit();
        var style = fonts.style("");
        for ([_]struct { platform.LayoutStyle.Emojis, f64, f64 }{
            .{ .normal, if (is_first) colours else lines, if (is_first) colours else lines },
            .{ .text, lines, lines },
            .{ .emoji, colours, colours },
            .{ .unicode, lines, colours },
        }) |row| {
            style.emojis, const letter, const picture = row;
            const font: text_metrics.Font = .of(&style);
            try testing.expectEqual(letter, font.width("\u{2139}"));
            try testing.expectEqual(picture, font.width("\u{2728}"));
            // The text's own word goes before the style's.
            try testing.expectEqual(lines, font.width("\u{2728}\u{FE0E}"));
            try testing.expectEqual(colours, font.width("\u{2139}\u{FE0F}"));
        }
    }
}

test "a page's font is drawn larger by size-adjust, and says how high its lines are" {
    const Font_ = text_metrics.Font;
    var fonts: TestFonts = undefined;
    fonts.init(&.{.{ .units = 1000, .to = 0x7F, .scale = 1.5, .pairs = .{ .firsts = &.{ 'A', 0xC0 }, .rows = &.{ 0, 0 }, .starts = &.{ 0, 2 }, .seconds = &.{ 'V', 'W' }, .units = &.{ -200, -100 } } }});
    defer fonts.deinit();
    const style = fonts.style("");
    const font: Font_ = .of(&style);
    try testing.expectEqual(1500, font.advance('x'));
    try testing.expectEqual(2048 * 1.5, font.ascent());
    try testing.expectEqual(512 * 1.5, font.descent());
    try testing.expectEqual(1350, font.characterWidths(&style)[0]);
    // Its kerning too, in a word and between two letters alone; what it does not have is another font's.
    try testing.expectEqual(3000 - 300, font.width("AV"));
    try testing.expectEqual(4500 - 150 - 0, font.width("AWA"));
    try testing.expectEqual(-300, font.between('A', 'V'));
    try testing.expectEqual(0, font.between('V', 'A'));
    try testing.expectEqual(0, font.advance('\u{301}'));
    try testing.expectEqual(font.advance(' '), font.advance('\u{A0}'));
}

test "font-size-adjust has each font of the list as large as its own measure asks, an installed one too" {
    const Font_ = text_metrics.Font;
    var fonts: TestFonts = undefined;
    // (The small letters of the first, whose the space is, are twice as high as those of the second.)
    fonts.init(&.{ .{ .units = 1000, .to = 'a' }, .{ .units = 1000, .from = 'b', .to = 'c' } });
    defer fonts.deinit();
    fonts.faces[0].x_height = 0.5;
    fonts.faces[1].x_height = 0.25;
    var style = fonts.style("");
    try testing.expectEqual(1000, Font_.of(&style).advance('b'));
    const installed = Font_.of(&style).advance('d');
    style.font_size_adjust = 0.5;
    const font: Font_ = .of(&style);
    try testing.expectEqual(2048, font.size);
    try testing.expectEqual(1000, font.advance('a'));
    try testing.expectEqual(2000, font.advance('b'));
    const sans: Font_ = .of(&.{ .font_size = 2048, .font_generic = .sans_serif, .font_size_adjust = 0.5 });
    try testing.expectApproxEqAbs(installed * sans.size / 2048, font.advance('d'), 1);
    style.font_size_adjust = -1;
    try testing.expectEqual(1000, Font_.of(&style).advance('b'));
}

test "letters that a font shows as one glyph are as wide as that, a pair of them and a whole word" {
    const Font_ = text_metrics.Font;
    const name = platform.FontLigatures.nameOf;
    const pairs: platform.FontPairs = .{ .firsts = &.{'f'}, .rows = &.{0}, .starts = &.{ 0, 2 }, .seconds = &.{ 'a', 'i' }, .units = &.{ -50, -10 } };
    var symbols: platform.FontLigatures = .{ .pairs = &.{ .{ .letters = 'f' << 16 | 'f', .units = -300 }, .{ .letters = 'f' << 16 | 'i', .units = -200 } }, .words = &.{ name("arrow_forward"), name("star") }, .advances = &.{ 1000, 1200 } };
    if (symbols.words[0] > symbols.words[1]) symbols = .{ .pairs = symbols.pairs, .words = &.{ name("star"), name("arrow_forward") }, .advances = &.{ 1200, 1000 } };
    for ([_]struct { takes: bool, required: bool }{ .{ .takes = true, .required = false }, .{ .takes = false, .required = false }, .{ .takes = false, .required = true } }) |case| {
        symbols.are_required = case.required;
        var fonts: TestFonts = undefined;
        fonts.init(&.{ .{ .units = 1000, .to = 'r', .pairs = pairs, .ligatures = symbols, .takes = case.takes }, .{ .units = 700, .from = 's', .to = 0x7F } });
        defer fonts.deinit();
        const style = fonts.style("");
        var font: Font_ = .of(&style);
        // (What they have between them by the kerning is in the one glyph.)
        try testing.expectEqual(@as(f64, if (case.takes) 4000 - 300 - 200 - 50 else 4000 - 10 - 50), font.width("ffi") + font.width("fa") - 1000);
        // The letters of one word are in two fonts here.
        try testing.expectEqual(700 * 2 + 1000 * 2, font.width("star"));
        fonts.deinit();
        fonts.init(&.{.{ .units = 1000, .to = 0x7F, .ligatures = symbols, .takes = case.takes }});
        font = .of(&style);
        const is_one = case.takes or case.required;
        try testing.expectEqual(@as(f64, if (is_one) 1000 else 13_000), font.width("arrow_forward"));
        try testing.expectEqual(@as(f64, if (is_one) 1200 + 1000 + 1000 else 18_000), font.width("star arrow_forward"));
        try testing.expectEqual(5000, font.width("stars"));
        font.letter_spacing = 10;
        try testing.expectEqual(@as(f64, if (is_one) 1210 else 4040), font.width("star"));
        // A caret has a place before the word and behind it.
        const edges = @import("letters.zig").Letters.of(&style, .same("a star"), 0, 6, 0);
        try testing.expectEqual(2000, edges.edgeAt(2));
        try testing.expectEqual(@as(f64, if (is_one) 3200 else 3000), edges.edgeAt(3));
        try testing.expectEqual(@as(f64, if (is_one) 3200 else 6000), edges.edgeAt(6));
    }
}

test "without memory for its tables a text is measured by the installed fonts" {
    try testing.checkAllAllocationFailures(testing.allocator, struct {
        fn run(allocator: Allocator) !void {
            var fonts: TestFonts = undefined;
            fonts.init(&.{.{ .units = 1000 }});
            fonts.fonts.allocator = allocator;
            defer fonts.deinit();
            const style = fonts.style("arial");
            const font: text_metrics.Font = .of(&style);
            const width = font.width("ab\u{416}");
            if (fonts.fonts.made == null) return error.OutOfMemory;
            _ = width;
            if (PageFonts.pageOf(@ptrCast(@alignCast(fonts.fonts.made.?)), 4)) |_| {} else |err| return err;
        }
    }.run, .{});
}
