//! The letters of a text, written into a display list with its lines and its shadows (GitHub #717): for the texts of a page (paint.zig), for those of a drawing in it (`platform.LetterWriter`), and for a
//! canvas's (protocol 6.10 `textGlyphs`). Which letter stands where is the layout's to know (page_text.zig `Drawn`, letters.zig); here each gets its glyph, in the page's font or in the built-in one
//! that has it, and its marks their places.

const std = @import("std");
const dropping = @import("dropping");
const platform = @import("platform");
const glyphs = @import("glyphs");
const invariant = @import("invariant");
const sorting = @import("sorting");
const page_text = @import("page_text.zig");
const math_letters = @import("math_letters.zig");
const Sign = @import("math_fonts.zig").Sign;
const text_metrics = @import("text_metrics.zig");
const page_fonts = @import("page_fonts.zig");
const upright = @import("upright.zig");
const capitals = @import("capitals.zig");
const emoji = @import("emoji.zig");
const machine_fonts = @import("machine_fonts.zig");
const syllabic = @import("syllabic.zig");
const fractions = @import("fractions.zig");
const mirrored = @import("mirrored.zig").mirrored;
const inline_layout = @import("inline.zig");
const TextLine = inline_layout.TextLine;

const dl = platform.display_list;
const Allocator = std.mem.Allocator;
const Rect = platform.Rect;
const Error = error{ OutOfMemory, TooLarge };

pub const Writer = struct {
    to: *dl.Builder,
    /// What is made for the text that is written now.
    scratch: Allocator,
    /// The fonts, and what is known of them. Freed when the list is made.
    kept: Allocator,
    files: *Files,
    /// Who has the files of the page's fonts (LayoutSource.fontFile).
    font_file: @FieldType(platform.LayoutSource, "fontFile") = null,
    font_context: ?*anyopaque = null,
    /// The fonts of the list, by the page's font that they are.
    fonts: std.AutoArrayHashMapUnmanaged(*const platform.LayoutFace, ?*const Font) = .empty,
    /// Those that have the same letters are one, by their masks' key.
    fonts_by_key: std.AutoArrayHashMapUnmanaged(u64, *const Font) = .empty,
    built_in: [glyphs.builtin.count]?Font = @splat(null),
    /// Those of the machine, by the letter and what its text is like; null for one that none has.
    of_machine: std.AutoHashMapUnmanaged(u64, ?*const Font) = .empty,
    /// The shapes of those that have letters which are joined.
    forms: std.AutoHashMapUnmanaged(*const Font, glyphs.joining.Forms) = .empty,
    /// What they have for the scripts of India.
    words: std.AutoHashMapUnmanaged(*const Font, *glyphs.words.Words) = .empty,
    /// The text that is written now, and what it is taken for where nobody says its language (`languageByLetters`).
    shown: []const u8 = "",
    /// The letters that stand right before it and behind it, in other elements of its line, of the same font: "text shaping must not be broken across inline box boundaries when there is no effective
    /// change in formatting" (CSS Text 3 7.3). 0: none.
    beside: [3]u21 = .{ 0, 0, 0 },
    guess: []const u8 = "zh-Hans",
    has_guessed: bool = false,
    /// Where the last run of letters of a script of India begins that was put of it (`placeSyllables`).
    shaped_from: ?[*]const u8 = null,
    /// The pictures of the list that are letters, by font and letter; null for one that nobody could read.
    pictures: std.AutoHashMapUnmanaged(struct { u32, u16 }, ?u32) = .empty,
    /// Of one line that goes on under some letters, and of one letter.
    gaps: std.ArrayList([2]f64) = .empty,
    outline: glyphs.Outline = .{},
    /// The line of the text whose lines are drawn alone (`writeLinesUnder`).
    only_row: ?usize = null,
    /// The colour of the shadow that the lines are drawn for (`shadowsOf`).
    shade: ?dl.Color = null,
    /// How many spaces were in the text that was written last, which had nothing else, and on which baseline (`placeLetters`).
    between: struct { u16, f64 } = .{ 0, 0 },
    /// Letters without a colour are in the list too, for who reads what is on a sheet of paper: the words of a scanned page lie over its picture so, and those that a background is seen through.
    has_unseen: bool = false,
    /// Of the page's fonts that have letters on lines that go down: those that stand there in the place of others.
    standing: std.AutoArrayHashMapUnmanaged(*const Font, glyphs.Substitutes) = .empty,
    /// What is drawn in the place of the letters of the text that is written now: an operator of a formula that was made larger.
    sign: ?*const Sign = null,
    /// How the lines lie on the page whose letters are written now, for who turns the list with them (paint.zig `alongLines`): from left to right, or down or up it.
    lies: enum { level, down, up } = .level,
    /// A font of the list: `index`. A page's own is bolder or leans where the style says so and it has no such letters.
    const Font = struct {
        index: u32,
        file: glyphs.Font,
        drawing: Drawing,
        /// A page's font may have something to see for U+0020.
        shows_spaces: bool = false,
        /// Of one of the machine's: what it is by itself.
        weight: u16 = 400,
        leans: bool = false,
        /// What the style of a page's text asks of it, which `file` has where it goes letter by letter.
        asked: []const glyphs.Feature = &.{},
    };

    /// `text` with its lines and its shadows, as `look` has it.
    pub fn write(self: *Writer, text: *page_text.Drawn, font: *const text_metrics.Font, style: *const platform.LayoutStyle, look: *const platform.TextLook) Error!void {
        const placed = try self.placeLetters(text, font, style, look);
        if (look.part_count != 0) return self.writeParts(.all, &.{}, text, placed, font, style, look);
        return self.writePlaced(text.lines, placed, font, style, look);
    }

    /// The text's own lines under its letters. `row`: of this line of it alone, whose background covers them (paint.zig `writeMarked`).
    pub fn writeLinesUnder(self: *Writer, row: ?usize, text: *const page_text.Drawn, placed: []const Placed, font: *const text_metrics.Font, style: *const platform.LayoutStyle, look: *const platform.TextLook) Error!void {
        const is_turned = style.direction == .rtl;
        try self.shadowsOf(look, text.lines, placed, &.{}, font, is_turned);
        self.only_row = row;
        defer self.only_row = null;
        return self.linesOf(look, text.lines, placed, font, is_turned, false);
    }

    /// Which of a text with parts is written: what hangs over into a part (`hangingOf`) comes before the backgrounds of the parts, with the lines under the text, and all else behind them.
    pub const Share = enum { hanging, others, all };

    /// A background of a part of the text: from where to where on line `row` of that.
    pub const Background = struct { rect: dl.Rect, color: dl.Color, row: usize, from: f64, to: f64 };

    /// Which letters are in no part and go over the edge of a background, or throw a shadow, which may fall on any; null where none does.
    pub fn hangingOf(self: *Writer, text: *const page_text.Drawn, placed: []const Placed, look: *const platform.TextLook, backgrounds: []const Background) Error!?[]const bool {
        const out = try self.scratch.alloc(bool, placed.len);
        var any = false;
        var at: usize = 0;
        for (placed, out) |*letter, *hangs| {
            at = offsetOf(text, letter, at);
            hangs.* = partAt(look, at) == null and (look.shadow_count != 0 or try self.goesOver(letter, look.stroke / 2, backgrounds));
            any = any or hangs.*;
        }
        return if (any) out else null;
    }

    fn goesOver(self: *Writer, letter: *const Placed, stroke: f64, backgrounds: []const Background) Error!bool {
        // (An upright letter of a line that goes down stands in the middle of its place.)
        if (letter.is_upright) return false;
        const far = 2 * letter.size + stroke;
        for (backgrounds) |*own| {
            // (Most are far from any: their outlines are not asked for.)
            if (own.row != letter.line or letter.x + far < own.from or letter.x - far > own.to) continue;
            const box = try self.boxOf(letter) orelse return false;
            if (box[2] + stroke > own.from + hair and box[0] - stroke < own.to - hair) return true;
        }
        return false;
    }

    /// Less than can be seen of a letter that hangs over.
    const hair = 1.0 / 64.0;

    /// Where in the text `letter` is, `before` that of the one before it: a hyphen at the end of a line, or a "…", is with what is before it.
    fn offsetOf(text: *const page_text.Drawn, letter: *const Placed, before: usize) usize {
        const from = @intFromPtr(letter.shown.ptr) -% @intFromPtr(text.text.shown.ptr);
        return if (from < text.text.shown.len) text.text.ownOffset(from) else before;
    }

    fn partAt(look: *const platform.TextLook, at: usize) ?usize {
        return for (look.parts.?[0..look.part_count], 0..) |*part, k| {
            if (at >= part.from and at < part.to) break k;
        } else null;
    }

    /// A text with parts in another look: each has its letters, on what the painter has put there before (paint.zig `highlighted`). The text's own lines go on under all of it, and through it over all, and
    /// those of a part lie on them (CSS Pseudo-Elements 4 3.6; Chrome 160, Firefox 162 and Safari 27.3).
    pub noinline fn writeParts(self: *Writer, share: Share, hanging: []const bool, text: *const page_text.Drawn, placed: []const Placed, font: *const text_metrics.Font, style: *const platform.LayoutStyle, look: *const platform.TextLook) Error!void {
        const parts = look.parts.?[0..look.part_count];
        var own: std.ArrayList(Placed) = .empty;
        const is_turned = style.direction == .rtl;
        // (Of the lines alone: the letters have theirs in the look that each is in.)
        if (share != .others) try self.writeLinesUnder(null, text, placed, font, style, look);
        for (0..if (share == .hanging) 1 else parts.len + 1) |n| {
            // (First what is in no part.)
            const i = if (n == 0) parts.len else n - 1;
            dropping.all(&own);
            var at: usize = 0;
            for (placed, 0..) |*letter, k| {
                at = offsetOf(text, letter, at);
                if (partAt(look, at) orelse parts.len != i) continue;
                if (n == 0 and share != .all and hanging[k] != (share == .hanging)) continue;
                try own.append(self.scratch, letter.*);
            }
            if (i == parts.len) {
                const letters = try self.scratch.dupe(Placed, own.items);
                try self.shadowsOf(look, &.{}, letters, letters, font, is_turned);
                try self.lettersOf(letters, font, style, look);
                continue;
            }
            // (The lines of the part are where its background is.)
            const rows = try self.scratch.dupe(TextLine, text.lines);
            for (rows) |*row| {
                const from, const to = .{ @max(parts[i].from, row.first), @min(parts[i].to, row.last) };
                const edges = if (from < to) text.edgesOn(row, from, to) else [2]f64{ 0, 0 };
                row.left = edges[0];
                row.right = edges[1];
            }
            const letters = try self.scratch.dupe(Placed, own.items);
            try self.writePlaced(rows, letters, font, style, &parts[i].look);
        }
        if (share != .hanging) try self.linesOf(look, text.lines, placed, font, is_turned, true);
    }

    fn writePlaced(self: *Writer, rows: []const TextLine, placed: []const Placed, font: *const text_metrics.Font, style: *const platform.LayoutStyle, look: *const platform.TextLook) Error!void {
        const is_turned = style.direction == .rtl;
        try self.shadowsOf(look, rows, placed, placed, font, is_turned);
        try self.linesOf(look, rows, placed, font, is_turned, false);
        try self.lettersOf(placed, font, style, look);
        // CSS Text Decoration 3 2.1: "line-through ... drawn over text", and the others below it.
        try self.linesOf(look, rows, placed, font, is_turned, true);
    }

    /// CSS Text Decoration 4 4: the shadows of `letters` and of the lines at them on `rows`, "drawn behind the text itself", the last one first. `placed`: the letters that those lines go around.
    fn shadowsOf(self: *Writer, look: *const platform.TextLook, rows: []const TextLine, placed: []const Placed, letters: []const Placed, font: *const text_metrics.Font, is_turned: bool) Error!void {
        const shadows = look.shadows orelse return;
        const has_lines = rows.len != 0 and look.line_count != 0;
        if (letters.len == 0 and !has_lines) return;
        var i = look.shadow_count;
        while (i != 0) {
            i -= 1;
            const shadow = &shadows[i];
            if (shadow.color.alpha == 0) continue;
            const blurs = shadow.blur > 0;
            if (blurs) {
                const sigma = number(shadow.blur / 2);
                try self.to.add(.layer, .{ .bounds = everywhere, .filters = try self.to.filtersOf(&.{.{ .kind = .blur, .numbers = .{ sigma, sigma } ++ @as([18]f32, @splat(0)) }}) });
            }
            try self.shadeLetters(letters, &.{ .fill = .of(shadow.color) }, .{ .x = shadow.x, .y = shadow.y });
            if (has_lines) {
                self.shade = shadow.color;
                defer self.shade = null;
                try self.to.add(.transform, .translation(number(shadow.x), number(shadow.y)));
                for ([_]bool{ false, true }) |through| try self.linesOf(look, rows, placed, font, is_turned, through);
                try self.to.pop();
            }
            if (blurs) try self.to.pop();
        }
    }

    /// The letters alone, with the marks at them.
    fn lettersOf(self: *Writer, placed: []const Placed, font: *const text_metrics.Font, style: *const platform.LayoutStyle, look: *const platform.TextLook) Error!void {
        if (look.color.alpha != 0 or look.stroke > 0 or self.has_unseen) try self.drawLetters(placed, &inkOf(look), .{});
        if (look.emphasis != 0 and look.emphasis_color.alpha != 0) try self.emphasize(placed, font, style, look);
    }

    /// CSS Text Decoration 4 3: a mark over each letter, or under it, in the middle and outside of what the font takes of the line: half as large as the letter is. (The line has room for them: inline.zig `metricsOf`.)
    fn emphasize(self: *Writer, placed: []const Placed, font: *const text_metrics.Font, style: *const platform.LayoutStyle, look: *const platform.TextLook) Error!void {
        const mark: u21 = @intCast(@min(look.emphasis, 0x10FFFF));
        var bytes: [4]u8 = undefined;
        const shown = bytes[0 .. std.unicode.utf8Encode(mark, &bytes) catch return];
        var half = font.*;
        half.size /= 2;
        half.letter_spacing = 0;
        half.word_spacing = 0;
        const row = [1]page_text.Drawn.Letter{.{ .character = mark, .x = 0, .y = 0, .shown = shown, .begins_line = false }};
        var one_mark: std.ArrayList(Placed) = .empty;
        try self.placeRow(&row, 0, &half, style, look, &one_mark);
        if (one_mark.items.len == 0) return;
        const wide = half.width(shown);
        const up, const below = inline_layout.marksOf(font.*, look.emphasis);
        const down = if (look.emphasis_under) font.descent() + up else -font.ascent() - below;
        const ink: Ink = .{ .fill = .of(look.emphasis_color) };
        var run: Run = .{ .writer = self, .ink = &ink };
        for (placed) |*letter| {
            if (isPunctuation(letter.character)) continue;
            const own = if (letter.font) |of_it| (if (letter.shown.len != 0) font.width(letter.shown) - font.letter_spacing else of_it.file.advanceOf(letter.id) * letter.size) else letter.size;
            for (one_mark.items) |*each| {
                var here = each.*;
                here.line = letter.line;
                // (It is no character of the text.)
                here.shown = "";
                here.spaces, here.spaces_behind = .{ 0, 0 };
                const along = letter.along + (own - wide) / 2;
                const level = letter.level + down;
                // (One that stands upright is where the page has it: `Placed.is_upright`.)
                try run.addPlaced(&here, if (here.is_upright) .{ .x = -level, .y = along } else .{ .x = along, .y = level });
            }
        }
        try run.end();
    }

    /// Those that have no mark: "word separators or other characters belonging to the Unicode separator classes ... punctuation characters", but signs that are read as words, and control codes and
    /// what is no character (3.1).
    fn isPunctuation(character: u21) bool {
        if (character & 0xFFFE == 0xFFFE) return true;
        return switch (character) {
            0...0x20, 0x7F...0xA0, 0xAD, 0x600...0x605, 0x61C, 0x6DD, 0x70F, 0x890...0x891, 0x8E2, 0x1680, 0x180E, 0x2000...0x200F, 0x2028...0x202F, 0x205F...0x206F, 0x3000 => true,
            0xD800...0xDFFF, 0xFDD0...0xFDEF, 0xFEFF, 0xFFF0...0xFFFB, 0x110BD, 0x110CD, 0x13430...0x1343F, 0x1BCA0...0x1BCA3, 0x1D173...0x1D17A, 0xE0000...0xE007F => true,
            '!', '"', '\'', '(', ')', '*', ',', '-', '.', '/', ':', ';', '?', '[', '\\', ']', '_', '{', '}', 0xA1, 0xAB, 0xB7, 0xBB, 0xBF => true,
            0x2010...0x2027, 0x2030...0x205E, 0x3001...0x3003, 0x3008...0x3011, 0x3014...0x301F, 0xFF01, 0xFF08, 0xFF09, 0xFF0C, 0xFF0E, 0xFF1A, 0xFF1B, 0xFF1F => true,
            else => false,
        };
    }

    /// Where a group's contents are: anywhere.
    const everywhere: dl.Rect = .of(-1e6, -1e6, 2e6, 2e6);

    /// A letter where it stands.
    const Placed = struct {
        /// Null for one of Ahem's, which are squares.
        font: ?*const Font,
        drawing: Drawing = .{ .index = 0 },
        id: u16 = 0,
        size: f64,
        x: f64,
        y: f64,
        character: u21,
        shown: []const u8,
        /// Of the text's lines.
        line: usize,
        /// Where it begins on that, and how far down that is there.
        along: f64,
        level: f64,
        /// It stands upright on a line that goes down: `x` and `y` are as the page has them, and not as the line has.
        is_upright: bool = false,
        /// Which colours it has, where its font has palettes; null: those of the first one.
        palette: ?*const platform.LayoutPalette = null,
        /// ... and that font's family.
        family: []const u8 = "",
        /// How many spaces are before it in the text, and behind the last one: nobody draws those, but who copies the text wants them.
        spaces: u16 = 0,
        spaces_behind: u16 = 0,

        fn setPalette(self: *Placed, look: *const platform.TextLook, face: *const platform.LayoutFace) void {
            self.palette = paletteOf(look, face);
            self.family = face.family;
        }
    };

    /// What `look` says of the colours of a font of the page's.
    fn paletteOf(look: *const platform.TextLook, face: *const platform.LayoutFace) ?*const platform.LayoutPalette {
        return paletteAmong((look.palettes orelse return null)[0..look.palette_count], face.family);
    }

    fn paletteAmong(all: []const platform.LayoutPalette, family: []const u8) ?*const platform.LayoutPalette {
        for (all) |*own| if (own.family.len == 0 or std.ascii.eqlIgnoreCase(own.family.slice(), family)) return own;
        return null;
    }

    /// What a letter is moved by on a line that goes by its middle (`Font.central`), where its place says where that is: a line that goes down with letters of Han in it (CSS Writing Modes 4 4.3).
    const Middle = struct {
        ascent: f64,
        descent: f64,
        centre: f64,
        style: *const platform.LayoutStyle,

        fn of(font: *const text_metrics.Font, style: *const platform.LayoutStyle) ?Middle {
            if (!font.central) return null;
            var own = font.*;
            own.central = false;
            return .{ .ascent = own.ascent(), .descent = own.descent(), .centre = own.centre(), .style = style };
        }

        fn isUprightThere(self: *const Middle, character: u21) bool {
            return self.style.letters == .upright or upright.isUpright(character);
        }

        /// One that is turned has its own middle there.
        fn turn(self: *const Middle, placed: *Placed) void {
            placed.y += self.centre;
        }

        /// One that is not has the middle of what it is wide there, and of what the font is high in the middle of its room on the line. (APPROXIMATION: what a font says itself of where its
        /// letters stand on such a line, `vhea`, `vmtx` and `VORG`, is not read.)
        fn stand(self: *const Middle, placed: *Placed, wide: f64, room: f64) void {
            placed.is_upright = true;
            placed.x = -placed.level - wide / 2;
            placed.y = placed.along + (room + self.ascent - self.descent) / 2;
        }
    };

    /// Every letter of the text that somebody has one for.
    pub fn placeLetters(self: *Writer, text: *page_text.Drawn, font: *const text_metrics.Font, style: *const platform.LayoutStyle, look: *const platform.TextLook) Error![]const Placed {
        if (self.sign) |sign| return self.placeSign(sign, text.lines, text.text.shown, font, style);
        var all: std.ArrayList(Placed) = .empty;
        var row: std.ArrayList(page_text.Drawn.Letter) = .empty;
        var line: usize = 0;
        self.shown = text.text.shown;
        self.has_guessed = false;
        self.shaped_from = null;
        if (text.lines.len != 0) if (text.lines[0].under) |under| {
            self.shown = under.text.shown;
        };
        if (font.face.page != null) switch (Owner.of(font.face, ' ')) {
            .page => |own| text.shows_spaces = if (try self.pageFont(own)) |its| its.shows_spaces else false,
            .installed => {},
        };
        while (true) {
            const letter = text.next();
            if (letter == null or letter.?.begins_line) {
                const count = all.items.len;
                try self.placeRow(row.items, line, font, style, look, &all);
                if (all.items.len != count) all.items[all.items.len - 1].spaces_behind = text.last_spaces;
                dropping.all(&row);
                line = text.line;
            }
            try row.append(self.scratch, letter orelse break);
        }
        // A text may be spaces and nothing else, between two boxes on a line: they are before what stands there next.
        const between, const down = self.between;
        self.between[0] = 0;
        if (all.items.len == 0) {
            if (text.last_spaces != 0) self.between = .{ text.last_spaces, text.lines[text.lines.len - 1].top + text.lines[text.lines.len - 1].baseline };
        } else if (between != 0 and @abs(all.items[0].level - down) < 0.5) all.items[0].spaces +|= between;
        if (look.wait_count != 0) leaveOut(&all, font.face, style, look.waits.?[0..look.wait_count]);
        return all.items;
    }

    /// Takes the letters out of `all` that nobody sees yet (`TextLook.waits`).
    noinline fn leaveOut(all: *std.ArrayList(Placed), face: *const text_metrics.Face, style: *const platform.LayoutStyle, waits: []const platform.TextWait) void {
        var kept: usize = 0;
        // (A syllable, or a letter with marks, may be several shapes: the first says what it is, and the others go with that one.)
        var character: u21 = 0;
        for (all.items) |letter| {
            if (letter.character != 0) character = letter.character;
            const its = placeAmong(style, .of(face, character));
            const is_waited = for (waits) |*wait| {
                if (character >= wait.first and character <= wait.last and its >= wait.before) break true;
            } else false;
            if (is_waited) continue;
            all.items[kept] = letter;
            kept += 1;
        }
        dropping.from(&all, kept);
    }

    /// Which of the style's own faces `owner` is; behind them all, for an installed font.
    fn placeAmong(style: *const platform.LayoutStyle, owner: Owner) usize {
        const all = if (style.fonts) |fonts| fonts.faces else return 0;
        if (owner == .page) for (all, 0..) |*face, i| if (face.font == owner.page.font) return i;
        return all.len;
    }

    /// The letter that `font` has in the place of `glyph` on a line that goes down.
    noinline fn standingOf(self: *Writer, font: *const Font, glyph: u16) Error!u16 {
        const entry = try self.standing.getOrPut(self.kept, font);
        if (!entry.found_existing) {
            entry.value_ptr.* = .{};
            entry.value_ptr.* = try font.file.standing(self.kept, font.asked);
        }
        const other = entry.value_ptr.instead(glyph);
        return if (other < font.file.glyph_count) other else glyph;
    }

    /// `row` with the marks on each letter of Arabic in the order in which they are put onto it: by their combining classes, and before all others those that change the letter (Unicode's UTR #53,
    /// "Arabic Mark Rendering"), whichever way they are written.
    fn marksInOrder(self: *Writer, row: []const page_text.Drawn.Letter) Error![]const page_text.Drawn.Letter {
        const marks = glyphs.arabic_marks;
        var out: ?[]page_text.Drawn.Letter = null;
        var from: usize = 0;
        while (from < row.len) {
            var end = from;
            while (end < row.len and marks.classOf(row[end].character) != 0) end += 1;
            const start = from;
            from = @max(end, from + 1);
            if (end < start + 2) continue;
            const own = out orelse try self.scratch.dupe(page_text.Drawn.Letter, row);
            out = own;
            sorting.stable(page_text.Drawn.Letter, own[start..end], {}, struct {
                fn isBefore(_: void, a: page_text.Drawn.Letter, b: page_text.Drawn.Letter) bool {
                    return marks.placeOf(a.character) < marks.placeOf(b.character);
                }
            }.isBefore);
        }
        return out orelse row;
    }

    /// The letters of a line, which stand in it as the text has them. Several that a page's font has one for are one (page_fonts.zig `unitsOfWord`, `ofOne`).
    fn placeRow(self: *Writer, given: []const page_text.Drawn.Letter, line: usize, font: *const text_metrics.Font, style: *const platform.LayoutStyle, look: *const platform.TextLook, all: *std.ArrayList(Placed)) Error!void {
        const row = try self.marksInOrder(given);
        // Of the letter that marks stand on, with those that do already.
        var base: ?[4]f64 = null;
        // That letter among `all`.
        var under: ?usize = null;
        const middle: ?Middle = .of(font, style);
        // Of other spaces than U+0020, which no font has a letter for.
        var blanks: u16 = 0;
        // Where the last letter ends, where it is joined to the next one.
        var joined_at: ?f64 = null;
        // Where the last letter ends, where that is a part of an emoji which goes on behind it (`emojiAt`): the row has each character of one as if it stood by itself.
        var part_at: ?f64 = null;
        var i: usize = 0;
        while (i < row.len) {
            if (if (glyphs.syllables.isOne(row[i].character)) try self.placeSyllables(row[i..], line, font, style, look, blanks, all) else if (glyphs.joining.isJoining(row[i].character) and font.face.page != null) try self.placeJoined(given[i..], line, font, style, look, blanks, all) else if (fractions.isIn(font.face, row[i].character)) try self.placeFraction(row[i..], line, font, style, look, blanks, all) else null) |count| {
                i += count;
                blanks = 0;
                base, under, joined_at = .{ null, null, null };
                continue;
            }
            var own_letter = row[i];
            const first = &own_letter;
            i += 1;
            const begins_at = part_at;
            part_at = null;
            if (begins_at) |x| if (!first.goes_left) {
                first.x = x;
            };
            // (A letter and the marks behind it that the font has one letter for: text_metrics.zig `oneFor`.)
            while (i < row.len and row[i].character >= 0x300 and glyphs.compositions.mayEnd(row[i].character) and isBeside(first, &row[i])) : (i += 1) {
                first.character = text_metrics.oneFor(font.face, first.character, row[i].character) orelse break;
                first.shown.len += row[i].shown.len;
            }
            const is_one = first.shown.len != row[i - 1].shown.len;
            // A small capital that the font has none for is a capital in a smaller size (capitals.zig).
            var owner: Owner = .of(font.face, first.character);
            var character = first.character;
            var size = font.size;
            if (font.face.base != null) if (capitals.shownAs(font.face.how.capitals(), character)) |capital| if (owner != .page or !owner.page.has_small_capitals) {
                character = capital;
                owner = .of(font.face, capital);
                size *= capitals.scale;
            };
            if (owner == .installed and owner.installed.face.square) {
                try all.append(self.scratch, .{ .font = null, .size = font.size * owner.scale(), .x = first.x, .y = first.y, .character = first.character, .shown = first.shown, .line = line, .along = first.x, .level = first.y, .spaces = first.spaces });
                if (middle) |own| own.turn(&all.items[all.items.len - 1]);
                continue;
            }
            const may_be_emoji = if (first.character < 0x80) i < row.len and emoji.isKey(first.character) and (row[i].character > 0x80 or !isBeside(first, &row[i])) else emoji.hasTwoLooks(first.character) or emoji.isRegion(first.character);
            if (may_be_emoji) if (try self.emojiAt(first, owner, font)) |found| {
                const end = first.shown.ptr + found.length;
                while (i < row.len and @intFromPtr(row[i].shown.ptr) > @intFromPtr(first.shown.ptr) and @intFromPtr(row[i].shown.ptr) < @intFromPtr(end)) i += 1;
                const wide = found.font.file.advanceOf(found.shown.glyph) * font.size * found.scale + font.letter_spacing;
                if (begins_at) |x| if (first.goes_left) {
                    first.x = x - wide;
                };
                if (found.goes_on) part_at = if (first.goes_left) first.x else first.x + wide;
                var placed: Placed = .{ .font = found.font, .drawing = .{ .index = found.font.index }, .id = found.shown.glyph, .size = font.size * found.scale, .x = first.x, .y = first.y, .character = first.character, .shown = first.shown.ptr[0..found.length], .line = line, .along = first.x, .level = first.y, .spaces = first.spaces +| blanks };
                blanks = 0;
                if (found.face) |face| placed.setPalette(look, face);
                if (middle) |own| own.stand(&placed, found.font.file.advanceOf(found.shown.glyph) * placed.size, font.advance(first.character));
                try all.append(self.scratch, placed);
                if (found.shown.other) |*other| {
                    const em = placed.size / found.font.file.units_per_em;
                    placed.id = other.glyph;
                    placed.x += other.x * em;
                    placed.y -= other.y * em;
                    placed.shown = placed.shown[placed.shown.len..];
                    placed.spaces = 0;
                    try all.append(self.scratch, placed);
                }
                base = null;
                under = null;
                joined_at = null;
                continue;
            };
            const its, var glyph = try self.glyphOf(owner, style, look, character) orelse {
                if (character == 0xA0 or character >= 0x2000 and character <= 0x200A or character == 0x3000) blanks +|= first.spaces +| 1;
                continue;
            };
            var x = first.x;
            var shown = first.shown;
            // (The frame for a letter that no font has is joined to nothing.)
            if (glyph != 0 and glyphs.joining.isJoining(character) and !glyphs.joining.isTransparent(character) and font.face.how != .upright) if (try self.shapeOf(its.font, row, i - 1, glyph)) |shape| {
                if (shape.glyph == 0) {
                    base, under, joined_at = .{ null, null, null };
                    continue;
                }
                // It begins where the one ends that it is joined to: the line knows how wide a run of them is, and where each begins in that by its width alone.
                const file = &its.font.file;
                const drawn = size * owner.scale();
                const begins = joined_at orelse if (first.goes_left) first.x + file.advanceOf(glyph) * drawn else first.x;
                const wide = file.advanceOf(shape.glyph) * drawn;
                x = if (first.goes_left) begins - wide else begins;
                joined_at = if (!shape.to_after) null else if (first.goes_left) x else begins + wide;
                glyph = shape.glyph;
                for (row[i..][0 .. shape.count - 1]) |*other| shown.len += other.shown.len;
                i += shape.count - 1;
            };
            const stands: Stands = .of(first.character);
            // (A mark stands as the letter does that it is on.)
            var is_upright = if (middle) |own| if (stands != .no and i > 1 and all.items.len != 0) all.items[all.items.len - 1].is_upright else own.isUprightThere(first.character) else false;
            if (middle != null and owner == .page and stands == .no) {
                const other = try self.standingOf(its.font, glyph);
                if (other != glyph and upright.mayStand(first.character)) is_upright = true;
                if (is_upright) glyph = other;
            }
            if (owner == .page and !is_one and !is_upright and size == font.size and !glyphs.joining.isJoining(character)) if (joinedOf(owner.page, its, row[i - 1 ..], font.face, glyph)) |joined| {
                glyph = joined.glyph;
                // (Where the line runs to the left, the last one is where they begin.)
                for (row[i..][0 .. joined.count - 1]) |*other| {
                    x = @min(x, other.x);
                    shown.len += other.shown.len;
                }
                i += joined.count - 1;
            };
            var placed: Placed = .{ .font = its.font, .drawing = its.drawing, .id = glyph, .size = size * owner.scale(), .x = x, .y = first.y, .character = first.character, .shown = shown, .line = line, .along = x, .level = first.y, .spaces = first.spaces +| blanks };
            if (owner == .page and its.font.file.has_colours) placed.setPalette(look, owner.page);
            blanks = 0;
            if (middle) |own| if (is_upright) {
                // (A feature that makes less room for it below it moves it up: "vhal", "vpal". It stands in the middle of what it has without that.)
                const move = if (owner == .page) self.moveOf(its.font, glyph) else glyphs.Adjustments.Move{};
                const em = placed.size / its.font.file.units_per_em;
                own.stand(&placed, its.font.file.advanceOf(glyph) * placed.size, font.advance(first.character) - @as(f64, @floatFromInt(move.down)) * em);
                placed.y -= @as(f64, @floatFromInt(move.y)) * em;
            } else own.turn(&placed);
            if (owner == .page and !is_upright and its.font.file.adjustments.lookups.len != 0) {
                // (Its room on the line is as wide as the feature makes it: kit/sfnt/letters.zig.)
                const move = self.moveOf(its.font, glyph);
                const em = placed.size / its.font.file.units_per_em;
                placed.x += @as(f64, @floatFromInt(move.x)) * em;
                placed.y -= @as(f64, @floatFromInt(move.y)) * em;
            }
            const is_mark = stands != .no or page_text.Drawn.isMark(first.character);
            const follows = is_mark and all.items.len != 0 and i > 1 and isBeside(&row[i - 2], first);
            if (stands == .no) base = null;
            if (!follows) under = null else if (under == null) under = all.items.len - 1;
            if (follows and base == null and stands == .above) dotless(&all.items[all.items.len - 1]);
            if (follows and middle == null and self.standAsSaid(all.items, under.?, &placed)) {
                // (Another one that the font says nothing of is over it.)
                if (base) |*box| if (try self.boxOf(&placed)) |own| {
                    box.* = .{ box[0], @min(box[1], own[1]), box[2], @max(box[3], own[3]) };
                };
            } else if (follows and stands != .no) {
                if (base == null) {
                    base = try self.boxOf(&all.items[all.items.len - 1]);
                }
                if (base) |*box| try self.standOn(box, &placed, stands);
            }
            try all.append(self.scratch, placed);
        }
    }

    /// How far the features that a page's text asks for move `glyph`.
    fn moveOf(_: *const Writer, font: *const Font, glyph: u16) glyphs.Adjustments.Move {
        if (font.file.adjustments.lookups.len == 0) return .{};
        const moved = font.file.movedMarks();
        return font.file.adjustments.moveOf(glyph, if (moved) |*by| by else null);
    }

    /// What the rules of its font make of words.
    fn wordsOf(self: *Writer, font: *const Font) Error!*glyphs.words.Words {
        if (self.words.get(font)) |known| return known;
        const made = try self.kept.create(glyphs.words.Words);
        made.* = .{ .tables = .of(&font.file) };
        made.tables.asked = font.asked;
        try self.words.put(self.kept, font, made);
        return made;
    }

    /// The letters that `row` begins with are of a script of India: puts what their font has for the syllables that they are in their word (syllabic.zig), which the layout has measured so, and says how many of
    /// `row` those are. Null where the font has no rules for them, or the line begins within a syllable, or each of its letters has a place of its own: they are put one by one.
    noinline fn placeSyllables(self: *Writer, row: []const page_text.Drawn.Letter, line: usize, font: *const text_metrics.Font, style: *const platform.LayoutStyle, look: *const platform.TextLook, blanks: u16, all: *std.ArrayList(Placed)) Error!?usize {
        const middle: ?Middle = .of(font, style);
        if (row[0].goes_left or font.face.how == .upright) return null;
        if (middle) |own| if (own.isUprightThere(row[0].character)) return null;
        const whole = self.textAround(row[0].shown);
        const start = @intFromPtr(row[0].shown.ptr) - @intFromPtr(whole.ptr);
        const known = if (self.shaped_from) |from| (if (@intFromPtr(from) >= @intFromPtr(whole.ptr) and @intFromPtr(from) <= @intFromPtr(row[0].shown.ptr)) @intFromPtr(from) - @intFromPtr(whole.ptr) else 0) else 0;
        const run = syllabic.runAround(whole, start, known);
        self.shaped_from = whole.ptr + run.from;
        const owner: Owner = .of(font.face, run.characters[0]);
        // (Of the machine's fonts the one that is measured by: machine_fonts.zig `syllables`.)
        const script = glyphs.syllables.scriptOf(run.characters[0]) orelse return null;
        const its, _ = try self.glyphOf(owner, style, look, if (owner == .page) run.characters[0] else glyphs.syllables.letterOf(script)) orelse return null;
        for (run.all()) |character| {
            if (text_metrics.isIgnorable(character)) continue;
            if (its.font.file.glyphOf(character) == 0) return null;
            if (owner == .page and !std.meta.eql(owner, Owner.of(font.face, character))) return null;
        }
        const words = try self.wordsOf(its.font);
        const reader: glyphs.words.Reader = .{ .font = &its.font.file };
        const shaper = try words.shaperOf(self.kept, reader, run.characters[0]) orelse return null;
        var buffer: glyphs.syllables.Buffer = .{};
        shaper.shape(reader, run.all(), true, &buffer);

        const size = font.size * owner.scale();
        const em = size / its.font.file.units_per_em;
        var taken: usize = 0;
        var items = buffer.all();
        var each = run.each();
        while (each.next()) |own| {
            const count = for (items, 0..) |*item, i| {
                if (item.syllable != own.number) break i;
            } else items.len;
            defer items = items[count..];
            if (own.from < start) {
                if (own.end > start) return null;
                continue;
            }
            // (The rest is on another line.)
            if (taken == row.len or row[taken].shown.ptr != whole.ptr + own.from) break;
            const letter = &row[taken];
            while (taken < row.len and @intFromPtr(row[taken].shown.ptr) >= @intFromPtr(whole.ptr) + own.from and @intFromPtr(row[taken].shown.ptr) < @intFromPtr(whole.ptr) + own.end) taken += 1;
            var pen: f64 = 0;
            // (What the font has made one with the syllable before it is seen there.)
            if (count == 0 and all.items.len != 0) all.items[all.items.len - 1].shown.len += own.end - own.from;
            for (items[0..count], 0..) |*item, i| {
                const x = letter.x + (pen + @as(f64, @floatFromInt(item.x))) * em;
                pen += @floatFromInt(item.advance);
                // The first one is all of the syllable for who reads the text, and the others are no characters.
                var placed: Placed = .{ .font = its.font, .drawing = its.drawing, .id = item.glyph, .size = size, .x = x, .y = letter.y - @as(f64, @floatFromInt(item.y)) * em, .character = if (i == 0) letter.character else 0, .shown = if (i == 0) whole[own.from..own.end] else "", .line = line, .along = x, .level = letter.y };
                if (i == 0) placed.spaces = letter.spaces +| if (own.from == start) blanks else 0;
                if (owner == .page and its.font.file.has_colours) placed.setPalette(look, owner.page);
                if (middle) |turned| turned.turn(&placed);
                try all.append(self.scratch, placed);
            }
        }
        return if (taken == 0) null else taken;
    }

    /// The digits and strokes that `row` begins with are a fraction, or a part of one on this line (fractions.zig), which the layout has measured so: puts the glyphs that their font has for them, and says how many of
    /// `row` those are. Null where it has none: they are put one by one.
    noinline fn placeFraction(self: *Writer, row: []const page_text.Drawn.Letter, line: usize, font: *const text_metrics.Font, style: *const platform.LayoutStyle, look: *const platform.TextLook, blanks: u16, all: *std.ArrayList(Placed)) Error!?usize {
        const middle: ?Middle = .of(font, style);
        if (row[0].goes_left) return null;
        if (middle) |own| if (own.isUprightThere(row[0].character)) return null;
        const whole = self.textAround(row[0].shown);
        const start = @intFromPtr(row[0].shown.ptr) - @intFromPtr(whole.ptr);
        const run = fractions.runAround(font.face, whole, start) orelse return null;
        const owner: Owner = .of(font.face, row[0].character);
        if (owner != .page) return null;
        const its, _ = try self.glyphOf(owner, style, look, row[0].character) orelse return null;
        const shaper = try (try self.wordsOf(its.font)).fractionsOf(self.kept) orelse return null;
        const reader: glyphs.words.Reader = .{ .font = &its.font.file };
        var buffer: glyphs.fractions.Buffer = .{};
        shaper.shape(reader, run.all(), &buffer);
        // Which letter of `row` each character is: those before the first one are on another line.
        var places: [glyphs.fractions.most]?usize = @splat(null);
        var at = run.from;
        var taken: usize = 0;
        for (run.all(), 0..) |character, i| {
            if (taken != row.len and row[taken].shown.ptr == whole.ptr + at) {
                places[i] = taken;
                taken += 1;
            }
            at += std.unicode.utf8CodepointSequenceLength(character) catch 1;
        }
        const size = font.size * owner.scale();
        const em = size / its.font.file.units_per_em;
        const items = buffer.all();
        for (items, 0..) |*item, i| {
            const place = places[item.syllable] orelse continue;
            const letter = &row[place];
            // Of several that are one glyph it has the text of all.
            const end = if (i + 1 == items.len) taken else if (places[items[i + 1].syllable]) |next| @max(next, place) else taken;
            var shown = letter.shown;
            for (row[place + 1 .. @max(end, place + 1)]) |*other| shown.len += other.shown.len;
            var placed: Placed = .{ .font = its.font, .drawing = its.drawing, .id = item.glyph, .size = size, .x = letter.x + @as(f64, @floatFromInt(item.x)) * em, .y = letter.y - @as(f64, @floatFromInt(item.y)) * em, .character = letter.character, .shown = shown, .line = line, .along = letter.x, .level = letter.y, .spaces = letter.spaces +| if (place == 0) blanks else 0 };
            if (its.font.file.has_colours) placed.setPalette(look, owner.page);
            if (middle) |turned| turned.turn(&placed);
            try all.append(self.scratch, placed);
        }
        return if (taken == 0) null else taken;
    }

    /// The letters that `row` begins with are joined by the rules of a font of the page's own (syllabic.zig `Joined`), which the layout has measured so: puts the glyphs that it has for them, and says how many of `row`
    /// those are. Null where the font has no such rules, or the line stands upright or turned there: they are put one by one.
    noinline fn placeJoined(self: *Writer, row: []const page_text.Drawn.Letter, line: usize, font: *const text_metrics.Font, style: *const platform.LayoutStyle, look: *const platform.TextLook, blanks: u16, all: *std.ArrayList(Placed)) Error!?usize {
        const middle: ?Middle = .of(font, style);
        if (font.face.how == .upright) return null;
        if (middle) |own| if (own.isUprightThere(row[0].character)) return null;
        const whole = self.textAround(row[0].shown);
        const is_own = whole.ptr == self.shown.ptr;
        const at = @intFromPtr(row[0].shown.ptr) - @intFromPtr(whole.ptr);
        // As many as stand beside one another on this line, and the letters beyond them.
        var count: usize = 0;
        var end = at;
        while (count < row.len and row[count].goes_left == row[0].goes_left) : (count += 1) {
            const from = @intFromPtr(row[count].shown.ptr) - @intFromPtr(whole.ptr);
            if (from != end or !syllabic.Joined.isAmong(row[count].character)) break;
            end = from + row[count].shown.len;
        }
        const run = syllabic.Joined.at(font.face, whole, at, end, if (is_own) self.beside[2] else 0, if (at != 0) self.letterBefore(whole, at) else if (is_own) self.beside[0] else 0, if (end < whole.len) self.letterBehind(whole, end) else if (is_own) self.beside[1] else 0) orelse return null;
        const owner: Owner = .of(font.face, row[0].character);
        if (owner != .page) return null;
        const its, _ = try self.glyphOf(owner, style, look, row[0].character) orelse return null;
        const words = try self.wordsOf(its.font);
        const reader: glyphs.words.Reader = .{ .font = &its.font.file };
        const shaper = try words.joinedOf(self.kept, row[0].character) orelse return null;
        var buffer: glyphs.arabic.Buffer = .{};
        // A lam and an alef over the edge of an element are asked for together: the font may have one glyph for both, which is drawn with the lam (`oneOf`).
        var asked: [run.characters.len]u21 = undefined;
        const all_asked = asked[0..run.asked().len];
        @memcpy(all_asked, run.asked());
        const first_own = @intFromBool(run.begins);
        const joining = glyphs.joining;
        if (is_own and run.begins and run.from == 0 and self.beside[0] == joining.lam and isAlef(all_asked[1])) all_asked[0] = joining.lam;
        if (is_own and run.ends and run.end == whole.len and isAlef(self.beside[1]) and run.last()[0] == joining.lam) all_asked[run.count] = self.beside[1];
        shaper.shape(reader, all_asked, &buffer);
        // (What is of the letter beyond is drawn there. An alef that is one with the lam before it has nothing here, and its part of the line.)
        var kept = buffer.len;
        var is_with_lam = all_asked[0] == joining.lam and run.begins;
        while (kept != 0) {
            kept -= 1;
            const of = buffer.items[kept].syllable;
            if (of == first_own) is_with_lam = false;
            if (of < first_own or of >= run.count) buffer.remove(kept);
        }
        const behind_alef = if (is_with_lam) @as(f64, @floatFromInt(run.each[first_own])) * font.size / text_metrics.units_per_em else 0;

        const size = font.size * owner.scale();
        const em = size / its.font.file.units_per_em;
        // Which letter of `row` each character is.
        var places: [glyphs.arabic.most]usize = @splat(0);
        var last: usize = 0;
        var there = run.from;
        for (run.characters[@intFromBool(run.begins)..run.count], @intFromBool(run.begins)..) |character, i| {
            while (last + 1 < count and @intFromPtr(row[last + 1].shown.ptr) - @intFromPtr(whole.ptr) <= there) last += 1;
            places[i] = last;
            there += std.unicode.utf8CodepointSequenceLength(character) catch 1;
        }
        // The line knows where the first one begins. Where it runs to the left that is at the right, and `x` is as far from there as the letter is wide by itself (page_text.zig `Drawn.next`), however wide it is in its word.
        const begins = if (row[0].goes_left) row[0].x + font.width(row[0].shown) else row[0].x;
        var pen: f64 = 0;
        if (!row[0].goes_left) for (buffer.all()) |*item| {
            pen += @floatFromInt(item.advance);
        };
        const right = (if (row[0].goes_left) begins else begins + behind_alef + pen * em) - behind_alef;
        // A number of these scripts runs to the right, in whatever it stands (UAX 9, "Arabic Number"; GitHub #2497).
        const is_number = !row[0].goes_left and for (run.characters[first_own..run.count]) |character| {
            if (std.mem.indexOfScalar(u8, "LRDTC", joining.typeOf(character)) != null) break false;
        } else true;
        pen = 0;
        var before: ?usize = null;
        // The last one of `all` that a letter of the text is told with.
        var named: ?usize = null;
        for (buffer.all()) |*item| {
            pen += @floatFromInt(item.advance);
            const place = places[@min(item.syllable, run.count - 1)];
            const letter = &row[place];
            const is_first = before != place;
            before = place;
            var placed: Placed = .{ .font = its.font, .drawing = its.drawing, .id = item.glyph, .size = size, .x = if (is_number) begins + (@as(f64, @floatFromInt(item.x - item.advance)) + pen) * em else right + (@as(f64, @floatFromInt(item.x)) - pen) * em, .y = letter.y - @as(f64, @floatFromInt(item.y)) * em, .character = if (is_first) letter.character else 0, .shown = if (is_first) letter.shown else letter.shown[0..0], .line = line, .along = letter.x, .level = letter.y };
            if (is_first) placed.spaces = letter.spaces +| if (place == 0) blanks else 0;
            if (its.font.file.has_colours) placed.setPalette(look, owner.page);
            if (middle) |turned| turned.turn(&placed);
            // (Letters that are one glyph with the one before them are told with it, for who reads the text.)
            if (is_first) {
                if (named) |other| if (all.items[other].shown.ptr + all.items[other].shown.len != letter.shown.ptr and @intFromPtr(letter.shown.ptr) > @intFromPtr(all.items[other].shown.ptr)) {
                    all.items[other].shown.len = @intFromPtr(letter.shown.ptr) - @intFromPtr(all.items[other].shown.ptr);
                };
                named = all.items.len;
            }
            try all.append(self.scratch, placed);
        }
        if (named) |other| {
            const own = &all.items[other].shown;
            const ends = @intFromPtr(whole.ptr) + run.end;
            if (@intFromPtr(own.ptr) + own.len < ends) own.len = ends - @intFromPtr(own.ptr);
        }
        return last + 1;
    }

    fn letterBefore(_: *const Writer, whole: []const u8, at: usize) u21 {
        var from = at;
        while (from != 0) {
            from -= 1;
            while (from != 0 and whole[from] & 0xC0 == 0x80) from -= 1;
            var end = from;
            const character = text_metrics.decoded(whole, &end);
            if (!glyphs.joining.isTransparent(character)) return character;
        }
        return 0;
    }

    fn letterBehind(_: *const Writer, whole: []const u8, at: usize) u21 {
        var end = at;
        while (end < whole.len) {
            const character = text_metrics.decoded(whole, &end);
            if (!glyphs.joining.isTransparent(character)) return character;
        }
        return 0;
    }

    /// `goes_on`: other parts of the emoji are behind it.
    const Found = struct { font: *const Font, shown: emoji.Shown, scale: f64 = 1, length: usize, goes_on: bool = false, face: ?*const platform.LayoutFace = null };

    /// The one letter for the emoji that `first` begins in its text (emoji.zig), whose first character `owner` has, or for as much of it as the font has one for (text_metrics.zig `unitsOfParts`); null where
    /// nothing of it is in colours.
    noinline fn emojiAt(self: *Writer, first: *const page_text.Drawn.Letter, owner: Owner, font: *const text_metrics.Font) Error!?Found {
        var sequence: emoji.Sequence = .{};
        const whole = self.textAround(first.shown);
        const begins = @intFromPtr(first.shown.ptr) - @intFromPtr(whole.ptr);
        // Where each of its characters ends, from `begins` on.
        var lengths: [emoji.Sequence.most]usize = undefined;
        lengths[0] = first.shown.len;
        var end = begins + first.shown.len;
        while (end < whole.len) {
            if (!sequence.takes(first.character, text_metrics.decoded(whole, &end))) break;
            lengths[sequence.count - 1] = end - begins;
        }
        if (sequence.count == 0) return self.emojiOf(&.{first.character}, lengths[0], owner, font);
        const all = sequence.slice();
        var count = all.len;
        while (count != 0) : (count -= 1) {
            if (try self.emojiOf(all[0..count], lengths[count - 1], owner, font)) |found| {
                var part = found;
                part.goes_on = count != all.len;
                return part;
            }
            // (The text says that it is a letter.)
            if (count == 2 and all[1] == emoji.as_text) return null;
        }
        return null;
    }

    /// The one letter for the characters `written` of an emoji, which are `length` bytes of its text.
    fn emojiOf(self: *Writer, written: []const u21, length: usize, owner: Owner, font: *const text_metrics.Font) Error!?Found {
        var room: [3]u21 = undefined;
        const all = emoji.said(font.face.how.emojis(), written, &room);
        if (font.face.page) |page| if (all.len == 1) {
            // (As any other letter of a font of the page's own.)
            if (owner == .page) return null;
        } else switch (page.ofEmoji(all)) {
            .alone => return null,
            .page => |own| {
                const its = try self.pageFont(own) orelse return null;
                const shown = emoji.glyphOf(&its.file, all) orelse if (all.len == 2) emoji.Shown{ .glyph = its.file.glyphOf(all[0]) } else return null;
                return .{ .font = its, .shown = shown, .scale = own.scale, .length = length, .face = own };
            },
            .none => {},
        };
        if (!emoji.isInColours(all)) return null;
        const its = try self.emojiFont(all[0]) orelse return null;
        return .{ .font = its, .shown = emoji.glyphOf(&its.file, all) orelse return null, .length = length };
    }

    /// The number in the list of the picture `file`, which `font` has for `glyph`; null where it is none.
    noinline fn pictureOfLetter(self: *Writer, font: *const Font, glyph: u16, file: []const u8) Error!?u32 {
        const entry = try self.pictures.getOrPut(self.kept, .{ font.index, glyph });
        if (entry.found_existing) return entry.value_ptr.*;
        entry.value_ptr.* = null;
        if (comptime platform.capabilities.image_decoding == .unsupported) return null;
        const most = glyphs.coloured.most_pixels;
        const keeping = try self.to.keeping();
        // (Its bytes are as strange as the rest of the font.)
        const its = platform.decodeImage(keeping, .from("image/png"), .from(file), .{ .max_dimension = most, .max_pixels = most * most }) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return null,
        };
        const pixels = its.pixels.slice();
        if (pixels.len < @as(usize, its.width) * its.height * 4 or pixels.len == 0) return null;
        const own = try self.to.picture(.{ .width = its.width, .height = its.height, .pixels = pixels });
        self.pictures.getPtr(.{ font.index, glyph }).?.* = own;
        return own;
    }

    /// The font of the machine that has `character` in colours.
    fn emojiFont(self: *Writer, character: u21) Error!?*const Font {
        const known = try self.of_machine.getOrPut(self.kept, @as(u64, character) | 1 << 63);
        if (known.found_existing) return known.value_ptr.*;
        known.value_ptr.* = null;
        const own = try self.openMachineFont(&.{ .character = character, .in_colours = true });
        self.of_machine.getPtr(@as(u64, character) | 1 << 63).?.* = own;
        return own;
    }

    /// The text that `shown` is in. (A letter that somebody writes by itself is in none.)
    fn textAround(self: *const Writer, shown: []const u8) []const u8 {
        const from = @intFromPtr(shown.ptr);
        return if (from >= @intFromPtr(self.shown.ptr) and from < @intFromPtr(self.shown.ptr) + self.shown.len) self.shown else shown;
    }

    /// An "i" gives up its dot for what stands over it, and a "j".
    fn dotless(letter: *Placed) void {
        const plain: u21 = switch (letter.character) {
            'i' => 0x131,
            'j' => 0x237,
            else => return,
        };
        const font = letter.font orelse return;
        const other = font.file.glyphOf(plain);
        if (other != 0) letter.id = other;
    }

    /// Puts `mark`, which comes behind all of `letters`, where its font says that it stands: on the mark before it, or on letter `under`. False: the font says nothing of it.
    fn standAsSaid(_: *const Writer, letters: []const Placed, under: usize, mark: *Placed) bool {
        const font = mark.font orelse return false;
        const gpos = font.file.table("GPOS") catch return false;
        const last = letters.len - 1;
        const moved = font.file.movedMarks();
        for ([_]usize{ last, under }, [_]glyphs.marks.On{ .mark, .letter }) |at, on| {
            const base = &letters[at];
            if (on == .mark and last == under or base.font != font) continue;
            const place = glyphs.marks.placeOf(gpos, base.id, mark.id, on, if (moved) |*its| its else null) orelse continue;
            const em = mark.size / font.file.units_per_em;
            mark.x = base.x + place[0] * em;
            mark.y = base.y - place[1] * em;
            return true;
        }
        return false;
    }

    const Shape = struct { glyph: u16, count: usize, to_after: bool };

    /// How letter `at` of `row` looks in `font`, whose letter `glyph` it is by itself: joined to those beside it, marks aside (glyphs/joining.zig), or one with those behind it.
    noinline fn shapeOf(self: *Writer, font: *const Font, row: []const page_text.Drawn.Letter, at: usize, glyph: u16) Error!?Shape {
        const joining = glyphs.joining;
        const entry = try self.forms.getOrPut(self.kept, font);
        if (!entry.found_existing) {
            entry.value_ptr.* = .{};
            entry.value_ptr.* = try .of(self.kept, &font.file);
        }
        const forms = entry.value_ptr;
        const form = self.formOf(row, at);
        if (self.isBesideOne(font, forms, &row[at], glyph)) return .{ .glyph = 0, .count = 1, .to_after = false };
        var ids: [6]u16 = undefined;
        ids[0] = forms.shaped(glyph, form);
        var count: usize = 1;
        while (count < ids.len and at + count < row.len and isBeside(&row[at + count - 1], &row[at + count]) and joining.isJoining(row[at + count].character)) : (count += 1) {
            const other = font.file.glyphOf(row[at + count].character);
            if (other == 0) break;
            ids[count] = forms.shaped(other, self.formOf(row, at + count));
        }
        if (count == 1 and row[at].character == joining.lam and self.endsText(&row[at])) if (oneOf(font, forms, ids[0], self.beside[1])) |one| return .{ .glyph = one, .count = 1, .to_after = false };
        if (forms.together(ids[0..count])) |one| if (one.glyph < font.file.glyph_count) {
            const last = self.formOf(row, at + one.count - 1);
            return .{ .glyph = one.glyph, .count = one.count, .to_after = last == .initial or last == .medial };
        };
        return .{ .glyph = if (ids[0] < font.file.glyph_count) ids[0] else glyph, .count = 1, .to_after = form == .initial or form == .medial };
    }

    /// The letter that a lam, in the shape `lam`, and `alef` are together, null for two: of an alef in the next element all of it is drawn with the lam (inline.zig `widerAt`), and nothing with the alef.
    fn oneOf(font: *const Font, forms: *const glyphs.joining.Forms, lam: u16, alef: u21) ?u16 {
        if (!isAlef(alef)) return null;
        const one = forms.together(&.{ lam, forms.shaped(font.file.glyphOf(alef), .final) }) orelse return null;
        return if (one.count == 2 and one.glyph < font.file.glyph_count) one.glyph else null;
    }

    fn isAlef(character: u21) bool {
        return std.mem.indexOfScalar(u21, &glyphs.joining.alefs, character) != null;
    }

    fn endsText(self: *const Writer, letter: *const page_text.Drawn.Letter) bool {
        return letter.shown.ptr + letter.shown.len == self.shown.ptr + self.shown.len;
    }

    /// Whether `letter`, whose glyph is `glyph`, is an alef that is one letter with the lam before it, in another element.
    fn isBesideOne(self: *const Writer, font: *const Font, forms: *const glyphs.joining.Forms, letter: *const page_text.Drawn.Letter, glyph: u16) bool {
        const joining = glyphs.joining;
        if (self.beside[0] != joining.lam or letter.shown.ptr != self.shown.ptr or glyph == 0) return false;
        const lam = font.file.glyphOf(joining.lam);
        return for ([_]joining.Form{ .initial, .medial }) |form| {
            if (oneOf(font, forms, forms.shaped(lam, form), letter.character) != null) break true;
        } else false;
    }

    /// Whether `b` is behind `a` in the text.
    fn isBeside(a: *const page_text.Drawn.Letter, b: *const page_text.Drawn.Letter) bool {
        if (a.shown.ptr + a.shown.len == b.shown.ptr) return true;
        // (Marks on one letter that were put in order: `marksInOrder`.)
        const marks = glyphs.arabic_marks;
        const near = @intFromPtr(a.shown.ptr) -| @intFromPtr(b.shown.ptr) < 64 and @intFromPtr(b.shown.ptr) -| @intFromPtr(a.shown.ptr) < 64;
        return near and (marks.classOf(a.character) != 0 or marks.classOf(b.character) != 0);
    }

    /// The shape of letter `at` of `row`, by the nearest characters on both sides of it in its text that are no marks: also by those that nothing is seen of (U+200D, U+200C), and by one on the next line
    /// ("shaped as if the word was not broken", CSS Text 3 5.6).
    fn formOf(self: *const Writer, row: []const page_text.Drawn.Letter, at: usize) glyphs.joining.Form {
        const joining = glyphs.joining;
        const own = row[at].character;
        const whole = self.textAround(row[at].shown);
        const begins = @intFromPtr(row[at].shown.ptr) - @intFromPtr(whole.ptr);
        var from = begins;
        const before = while (from != 0) {
            from -= 1;
            while (from != 0 and whole[from] & 0xC0 == 0x80) from -= 1;
            var end = from;
            const character = text_metrics.decoded(whole, &end);
            if (!joining.isTransparent(character)) break character;
        } else if (whole.ptr == self.shown.ptr) self.beside[0] else 0;
        var end = begins;
        _ = text_metrics.decoded(whole, &end);
        const after = while (end < whole.len) {
            const character = text_metrics.decoded(whole, &end);
            if (!joining.isTransparent(character)) break character;
        } else if (whole.ptr == self.shown.ptr) self.beside[1] else 0;
        return .of(joining.joins(before, own), joining.joins(own, after));
    }

    /// Where a mark stands that is a character of its own, "e" and U+0301 for "é" (Unicode's combining classes 230, 220 and 202, and those that go through).
    const Stands = enum {
        no,
        above,
        below,
        /// In the middle, as high as its font has it.
        through,

        fn of(character: u21) Stands {
            return switch (character) {
                0x300...0x314, 0x33D...0x344, 0x346, 0x34A...0x34C, 0x350...0x352, 0x357, 0x35B, 0x363...0x36F, 0x1AB0...0x1AB4, 0x1DC0...0x1DC1, 0x20D0...0x20D1, 0x20D4...0x20D7, 0x20DB, 0x20DC, 0x20E1, 0x20E7, 0x20E9, 0x20F0 => .above,
                0x316...0x319, 0x31C...0x320, 0x323...0x326, 0x329...0x333, 0x339...0x33C, 0x347...0x349, 0x34D...0x34E, 0x353...0x356, 0x20E8, 0x20EC...0x20EF => .below,
                // (And what goes around a letter.)
                0x327, 0x328, 0x334...0x338, 0x591...0x5C7, 0x20D2, 0x20D3, 0x20D8...0x20DA, 0x20DD...0x20E0, 0x20E2...0x20E6, 0x20EA, 0x20EB => .through,
                // Arabic's vowels and other marks (Unicode's combining classes 27 to 35, 220 and 230), for a font that has no places for them (`GPOS`, `mark`).
                0x64B, 0x64C, 0x64E, 0x64F, 0x651...0x654, 0x657...0x65B, 0x65D, 0x65E, 0x670, 0x610...0x61A => .above,
                0x64D, 0x650, 0x655, 0x656, 0x65C, 0x65F => .below,
                // (Those of the other scripts have a place of their own beside each letter, which only the font knows: they are where it draws them by themselves.)
                else => .no,
            };
        }
    };

    /// What a letter covers: its left, upper, right and lower edge; null for one with nothing to see.
    fn boxOf(self: *Writer, letter: *const Placed) Error!?[4]f64 {
        const font = letter.font orelse return null;
        self.outline.clear();
        try font.file.outline(self.kept, letter.id, number(letter.size), .{ .slant = letter.drawing.slant }, &self.outline);
        const box = self.outline.bounds() orelse return null;
        return .{ letter.x + box.least.x, letter.y + box.least.y, letter.x + box.most.x, letter.y + box.most.y };
    }

    /// Puts `mark` over or under the middle of what is in `base`, which it is a part of then: for a font that says nothing of it, by the rule of
    /// HarfBuzz's `position_mark` (src/hb-ot-shape-fallback.cc at 58eaae731, under HarfBuzz's own notice, THIRD_PARTY_NOTICES.md): a sixteenth of an em between the two, and one that has more stays where
    /// it is.
    fn standOn(self: *Writer, base: *[4]f64, mark: *Placed, stands: Stands) Error!void {
        const own = try self.boxOf(mark) orelse return;
        const across = (base[0] + base[2] - own[0] - own[2]) / 2;
        const gap = mark.size / 16;
        const down = switch (stands) {
            .above => @min(0, base[1] - gap - own[3]),
            .below => @max(0, base[3] + gap - own[1]),
            else => 0,
        };
        mark.x += across;
        mark.y += down;
        base.* = .{ base[0], @min(base[1], own[1] + down), base[2], @max(base[3], own[3] + down) };
    }

    /// The one glyph that `face` has for the first letters of `row` together, whose first one's is `glyph`.
    fn joinedOf(face: *const platform.LayoutFace, its: Glyph, row: []const page_text.Drawn.Letter, own: *const text_metrics.Face, glyph: u16) ?glyphs.Ligature {
        if (!face.ligatures and !face.advances.ligatures.are_required or row.len < 2) return null;
        const file = &its.font.file;
        if (!file.ligatures.mayBegin(glyph)) return null;
        var ids: [platform.FontLigatures.most_letters]u16 = undefined;
        ids[0] = glyph;
        var count: usize = 1;
        for (row[1..], row[0 .. row.len - 1]) |*letter, *before| {
            if (count == ids.len) break;
            // (A space between them, which nobody draws, or another font.)
            if (letter.shown.ptr != before.shown.ptr + before.shown.len) break;
            const owner: Owner = .of(own, letter.character);
            if (owner != .page or owner.page != face) break;
            ids[count] = file.glyphOf(letter.character);
            count += 1;
        }
        return file.ligatureOf(ids[0..count]);
    }

    /// `by` is as the page has it.
    pub fn drawLetters(self: *Writer, placed: []const Placed, ink: *const Ink, by: platform.Point) Error!void {
        return self.runOf(.{ .writer = self, .ink = ink }, placed, by);
    }

    /// Those of a shadow: all in its colour.
    fn shadeLetters(self: *Writer, placed: []const Placed, ink: *const Ink, by: platform.Point) Error!void {
        return self.runOf(.{ .writer = self, .ink = ink, .is_shadow = true }, placed, by);
    }

    fn runOf(self: *Writer, empty: Run, placed: []const Placed, by: platform.Point) Error!void {
        var run = empty;
        const along: platform.Point = switch (self.lies) {
            .level => by,
            .down => .{ .x = by.y, .y = -by.x },
            .up => .{ .x = -by.y, .y = by.x },
        };
        for (placed) |*letter| try run.addPlaced(letter, if (letter.is_upright) by else along);
        try run.end();
    }

    /// Where the font of the first of the letters has the upper edge of its line under them, below the baseline, and how thick that is (`post`), in em; null where it says nothing.
    fn underlineOf(placed: []const Placed) ?[2]f64 {
        const file = for (placed) |*letter| {
            if (letter.font) |its| break &its.file;
        } else return null;
        const post = file.table("post") catch return null;
        if (post.len < 12) return null;
        const place = @as(f64, @floatFromInt(std.mem.readInt(i16, post[8..10], .big))) + file.metricDelta("undo");
        const thick = @as(f64, @floatFromInt(std.mem.readInt(i16, post[10..12], .big))) + file.metricDelta("unds");
        return if (thick > 0) .{ -place / file.units_per_em, thick / file.units_per_em } else null;
    }

    /// The lines under, over and through the text, on each line of it from its beginning to its end.
    fn linesOf(self: *Writer, look: *const platform.TextLook, rows: []const TextLine, placed: []const Placed, font: *const text_metrics.Font, is_turned: bool, through: bool) Error!void {
        const all = look.lines orelse return;
        for (all[0..look.line_count]) |*line| {
            if ((line.where == .through) != through or line.color.alpha == 0) continue;
            // 2.4: "auto: the user agent chooses an appropriate thickness". Whole pixels of a tenth of the letters' size, as in Chrome 160: 1 for 18 px, 2 for 28, 4 for 48. Safari 27.3
            // has a sixteenth and what there is more (2, 2 and 3), and Firefox 162 what the font says (1, 1 and 2).
            const usual = @max(1, @floor(line.font_size / 10 + 1e-6));
            const by_font = if (line.place_by_font or line.thickness_by_font) underlineOf(placed) else null;
            const thick = if (line.thickness_by_font and by_font != null) @max(1, by_font.?[1] * line.font_size) else if (std.math.isNan(line.thickness)) usual else @max(1, line.thickness);
            const ascent = if (std.math.isNan(line.ascent)) font.ascent() else line.ascent;
            const descent = if (std.math.isNan(line.descent)) font.descent() else line.descent;
            var behind: usize = 0;
            for (rows, 0..) |*row, i| {
                while (behind < placed.len and placed[behind].line < i) behind += 1;
                if (self.only_row) |only| if (only != i) continue;
                // (4 2.8: not where it was cut, at the end of a line, but where the element begins and ends.)
                const long = row.right - row.left;
                const at_start = if (i == 0 or line.clones) line.inset[0] + line.inset_percent[0] * long / 100 else 0;
                const at_end = if (i + 1 == rows.len or line.clones) line.inset[1] + line.inset_percent[1] * long / 100 else 0;
                const from = row.left + if (is_turned) at_end else at_start;
                const until = row.right - if (is_turned) at_start else at_end;
                if (until <= from) continue;
                const baseline = row.top + row.baseline + line.below;
                const top = @round(if (line.is_across) (if (line.where == .under) baseline - ascent - thick - (if (std.math.isNan(line.offset)) 0 else line.offset) else baseline + descent) else switch (line.where) {
                    // As far below the baseline as half of it is thick, with what whole pixels leave of it, and a pixel at least. (A line that goes by its middle has none that it could be near to.)
                    .under => if (line.place_by_font and by_font != null) baseline + by_font.?[0] * line.font_size + if (std.math.isNan(line.offset)) 0 else line.offset else baseline + if (line.is_below or font.central) descent + if (std.math.isNan(line.offset)) 0 else line.offset else if (std.math.isNan(line.offset)) @max(1, @ceil((if (std.math.isNan(line.thickness) and !line.thickness_by_font) line.font_size / 10 else thick) / 2)) else line.offset,
                    // (One that is thicker than usual grows upwards.)
                    .over => baseline - ascent - @max(0, thick - usual) - if (line.style == .double) thick else 0,
                    .through => baseline - (if (font.central) 0 else ascent / 3) - thick / 2,
                    _ => continue,
                });
                // CSS Text Decoration 4 2.8 `text-decoration-skip-ink`: a gap on each side of a letter as wide as the line is thick (Blink's and WebKit's; Gecko has a pixel at least).
                dropping.all(&self.gaps);
                if (!through and look.gaps != .none) {
                    const high = switch (line.style) {
                        .double => 3 * thick,
                        .wavy => 4 * thick,
                        else => thick,
                    };
                    for (placed[behind..]) |*letter| {
                        if (letter.line != i) break;
                        if (letter.is_upright or look.gaps == .letters and isIdeograph(letter.character)) continue;
                        const gap = try self.crossing(letter, top, top + high) orelse continue;
                        try self.gaps.append(self.kept, .{ gap[0] - thick, gap[1] + thick });
                    }
                }
                try self.drawBetween(line, from, until, top, thick);
            }
        }
    }

    /// Those of the scripts whose letters fill their squares: a line under them goes through nearly all.
    fn isIdeograph(character: u21) bool {
        return switch (character) {
            0x2E80...0x9FFF, 0xA960...0xA97F, 0xAC00...0xD7FF, 0xF900...0xFAFF, 0xFF00...0xFFEF, 0x20000...0x3FFFF => true,
            else => false,
        };
    }

    /// From where to where the outline of a letter is between `top` and `bottom`; null where it is not.
    fn crossing(self: *Writer, letter: *const Placed, top: f64, bottom: f64) Error!?[2]f64 {
        const font = letter.font orelse return if (letter.y + 0.2 * letter.size > top and letter.y - 0.8 * letter.size < bottom) .{ letter.x, letter.x + letter.size } else null;
        self.outline.clear();
        try font.file.outline(self.kept, letter.id, number(letter.size), .{ .slant = letter.drawing.slant, .embolden = letter.drawing.embolden }, &self.outline);
        const between = self.outline.between(number(top - @round(letter.y)), number(bottom - @round(letter.y))) orelse return null;
        return .{ letter.x + between[0], letter.x + between[1] };
    }

    /// `line` without its gaps.
    fn drawBetween(self: *Writer, line: *const platform.TextLine, from: f64, until: f64, top: f64, thick: f64) Error!void {
        const gaps = self.gaps.items;
        if (gaps.len == 0) return self.draw(line, from, until, top, thick);
        sorting.unstable([2]f64, gaps, {}, struct {
            fn before(_: void, a: [2]f64, b: [2]f64) bool {
                return a[0] < b[0];
            }
        }.before);
        // One of dots, dashes or waves goes on behind a gap as if there were none.
        const is_even = switch (line.style) {
            .dotted, .dashed, .wavy => false,
            else => true,
        };
        if (!is_even) try self.to.beginPath();
        var any = false;
        var x = from;
        for (0..gaps.len + 1) |i| {
            const stop = if (i == gaps.len) until else @min(until, gaps[i][0]);
            defer if (i < gaps.len) {
                x = @max(x, gaps[i][1]);
            };
            // (Less than a dot between two letters is none.)
            if (stop - x < @min(1, thick)) continue;
            any = true;
            if (is_even) {
                try self.draw(line, x, stop, top, thick);
                continue;
            }
            const high = 6 * thick;
            try self.to.moveTo(number(x), number(top - high));
            for ([3][2]f64{ .{ stop, top - high }, .{ stop, top + high }, .{ x, top + high } }) |corner| try self.to.lineTo(number(corner[0]), number(corner[1]));
            try self.to.close();
        }
        if (is_even) return;
        const path = try self.to.endPath();
        if (!any) return;
        try self.to.add(.clip_path, .{ .path = path });
        try self.draw(line, from, until, top, thick);
        try self.to.pop();
    }

    fn draw(self: *Writer, like: *const platform.TextLine, from: f64, until: f64, top: f64, thick: f64) Error!void {
        const to = self.to;
        const paint: dl.Paint = .of(self.shade orelse like.color);
        switch (like.style) {
            .double => for ([2]f64{ top, top + 2 * thick }) |y| try to.add(.fill_rect, .{ .rect = rectOf(.{ .x = from, .y = y, .width = until - from, .height = thick }), .paint = paint }),
            .dotted, .dashed => {
                const is_dotted = like.style == .dotted;
                try to.beginPath();
                try to.moveTo(number(from + if (is_dotted) thick / 2 else 0), number(top + thick / 2));
                try to.lineTo(number(until), number(top + thick / 2));
                try to.add(.stroke_path, .{
                    .path = try to.endPath(),
                    .paint = paint,
                    .width = number(thick),
                    .cap = if (is_dotted) .round else .butt,
                    .dashes = try to.numbersOf(if (is_dotted) &.{ 0, number(2 * thick) } else &.{ number(3 * thick), number(2 * thick) }),
                });
            },
            .wavy => {
                // A wave is as long as six lines are thick, and as high as three: so it is in Chrome 160. (Of 20 px letters: 6 px; Firefox 162 has 3, Safari 27.3 4, whose waves are
                // hard to tell from a line at a glance.)
                const step = 3 * thick;
                const high = 1.1 * thick;
                const middle = top + high + thick / 2;
                try to.beginPath();
                try to.moveTo(number(from), number(middle));
                var x = from;
                var up = false;
                while (x < until) : (up = !up) {
                    const y = middle + if (up) -2 * high else 2 * high;
                    try to.quadTo(.{ .x = number(x + step / 2), .y = number(y) }, .{ .x = number(x + step), .y = number(middle) });
                    x += step;
                }
                const path = try to.endPath();
                try to.add(.clip_rect, .{ .shape = .{ .rect = rectOf(.{ .x = from, .y = top - 4 * thick, .width = until - from, .height = 12 * thick }) }, .edges = .exact });
                try to.add(.stroke_path, .{ .path = path, .paint = paint, .width = number(thick) });
                try to.pop();
            },
            else => try to.add(.fill_rect, .{ .rect = rectOf(.{ .x = from, .y = top, .width = until - from, .height = thick }), .paint = paint }),
        }
    }

    /// In which font a character is shown that is measured in `face`: one of the page's, or a built-in face of text_metrics.zig.
    const Owner = union(enum) {
        page: *const platform.LayoutFace,
        installed: page_fonts.Font.Installed,

        fn of(face: *const text_metrics.Face, character: u21) Owner {
            const fonts = face.page orelse return .{ .installed = .{ .face = face.base orelse face } };
            return switch (fonts.fontOf(character)) {
                .page => |own| .{ .page = own },
                .installed => |installed| .{ .installed = installed },
            };
        }

        /// How large its letters are drawn beside the font size.
        fn scale(self: Owner) f32 {
            return switch (self) {
                .page => |face| face.scale,
                .installed => |its| its.scale,
            };
        }
    };

    const Glyph = struct { font: *const Font, drawing: Drawing };

    /// The letter for `character`; null where nobody has one to draw.
    fn glyphOf(self: *Writer, owner: Owner, style: *const platform.LayoutStyle, look: *const platform.TextLook, character: u21) Error!?struct { Glyph, u16 } {
        switch (owner) {
            .page => |face| {
                const its = try self.pageFont(face) orelse return null;
                var drawing = its.drawing;
                if (!look.may_embolden) drawing.embolden = 0;
                if (!look.may_lean) drawing.slant = 0;
                const glyph = its.file.glyphOf(character);
                // (page_fonts.zig `fill`.)
                return .{ .{ .font = its, .drawing = drawing }, if (glyph == 0 and character == 0x2011) its.file.glyphOf(0x2010) else glyph };
            },
            .installed => |installed| {
                const face = installed.face;
                // (Nobody sees a space, which a font may have as a letter without a line, or not at all: that of ideographs is in no font here.)
                if (text_metrics.coveredBy(face, character) == null) return null;
                var drawing = BuiltIn.of(face, style);
                if (!look.may_embolden) drawing.embolden = 0;
                if (!look.may_lean) drawing.slant = 0;
                // (Those of the first one that has it: the layout has its width from the same two then.)
                for ([3]glyphs.builtin.Face{ drawing.face, .dejavu_sans, .serif }) |one_of_them| {
                    const its = try self.builtInFont(one_of_them);
                    const glyph = its.file.glyphOf(character);
                    if (glyph != 0) return .{ .{ .font = its, .drawing = .{ .index = its.index, .slant = drawing.slant, .embolden = drawing.embolden } }, glyph };
                }
                const of_formula = math_letters.of(character);
                // (A bold or a slanted letter of a formula is the one that our own bold or slanted face has.)
                if (of_formula) |*letter| if (letter.is_alike) return self.glyphOf(.{ .installed = .{ .face = text_metrics.faceOfPlain(face, letter), .scale = installed.scale } }, style, look, letter.letter);
                if (try self.machineFont(face, style, look, character)) |found| {
                    // (A key in colours is none for a digit that is a letter of the text: `emojiAt` has the two as one, or they are not to be.)
                    return if (character == emoji.key_cap and found[0].font.file.has_colours) null else found;
                }
                if (of_formula) |*letter| return self.glyphOf(.{ .installed = .{ .face = text_metrics.faceOfPlain(face, letter), .scale = installed.scale } }, style, look, letter.letter);
                // The frame that a font has for what it has not, so that somebody sees that there is a letter: all three browsers have one.
                machine_fonts.tellNone(&self.files.told, character);
                const its = try self.builtInFont(.dejavu_sans);
                return .{ .{ .font = its, .drawing = .{ .index = its.index } }, 0 };
            },
        }
    }

    /// The letter for `character` in a font of the machine, the one that a text in `face` was measured in where that is wide as it likes (machine_fonts.zig); null where there is none.
    noinline fn machineFont(self: *Writer, face: *const text_metrics.Face, style: *const platform.LayoutStyle, look: *const platform.TextLook, character: u21) Error!?struct { Glyph, u16 } {
        var request = machine_fonts.requestOf(face, character);
        request.leans = style.font_italic;
        request.language = if (look.language.len != 0) look.language else .from(self.languageByLetters());
        // (The letters of a page are few beside those that it has of them.)
        var hash: std.hash.Wyhash = .init(character);
        hash.update(request.language.slice());
        hash.update(&.{ @intFromBool(face.is_bold), @intFromBool(face.has_serifs), @intFromBool(request.leans), @intFromBool(face.is_fixed) });
        const known = try self.of_machine.getOrPut(self.kept, hash.final());
        if (!known.found_existing) known.value_ptr.* = null;
        const its = known.value_ptr.* orelse its: {
            if (known.found_existing) return null;
            const own = (try self.openMachineFont(&request)) orelse return null;
            known.value_ptr.* = own;
            break :its own;
        };
        const glyph = its.file.glyphOf(character);
        if (glyph == 0) return null;
        return .{ .{ .font = its, .drawing = .{
            .index = its.index,
            .slant = if (request.leans and look.may_lean and !its.leans) BuiltIn.lean else 0,
            .embolden = if (face.is_bold and look.may_embolden and its.weight < 600) BuiltIn.bolder else 0,
        } }, glyph };
    }

    fn openMachineFont(self: *Writer, request: *const platform.FallbackRequest) Error!?*const Font {
        var answer: platform.FallbackFont = .{};
        if (!machine_fonts.find(request, &answer)) return null;
        const key = answer.key +% @as(u64, answer.which) *% 0x9E3779B97F4A7C15;
        const same = try self.fonts_by_key.getOrPut(self.kept, key);
        if (same.found_existing) return same.value_ptr.*;
        errdefer _ = self.fonts_by_key.swapRemove(key);
        const file = glyphs.Font.open(self.kept, answer.data.slice(), answer.which, &.{}) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.BadFont => {
                _ = self.fonts_by_key.swapRemove(key);
                return null;
            },
        };
        const font = try self.kept.create(Font);
        const index = try self.to.font(.{ .data = answer.data.slice(), .face = answer.which, .key = answer.key }, &.{});
        font.* = .{ .index = index, .file = file, .drawing = .{ .index = index }, .weight = answer.weight, .leans = answer.leans };
        self.fonts_by_key.getPtr(key).?.* = font;
        return font;
    }

    /// The language that a text without one is taken for, by its letters: kana are Japanese and Hangul is Korean. What has ideographs alone is as the last text was that had one of those, and
    /// Chinese before that.
    fn languageByLetters(self: *Writer) []const u8 {
        if (self.has_guessed) return self.guess;
        self.has_guessed = true;
        var at: usize = 0;
        while (at < self.shown.len) switch (text_metrics.decoded(self.shown, &at)) {
            0x3040...0x30FF, 0x31F0...0x31FF => {
                self.guess = "ja";
                break;
            },
            0x1100...0x11FF, 0x3130...0x318F, 0xAC00...0xD7FF => {
                self.guess = "ko";
                break;
            },
            else => {},
        };
        return self.guess;
    }

    /// A font of the list, and what is done to its letters.
    const Drawing = struct { index: u32, slant: f32 = 0, embolden: f32 = 0 };

    /// Which built-in font has the letters of a face that the layout measures in.
    const BuiltIn = struct {
        face: glyphs.builtin.Face,
        slant: f32 = 0,
        embolden: f32 = 0,

        fn of(face: *const text_metrics.Face, style: *const platform.LayoutStyle) BuiltIn {
            const own: glyphs.builtin.Face = for (installed) |pair| {
                if (pair[0] == face) break pair[1];
            } else .serif;
            // (The two for code have no bold ones here, and neither they nor DejaVu's have any that lean.)
            const leans = switch (own) {
                .serif_italic, .serif_bold_italic, .sans_italic, .sans_bold_italic => true,
                else => false,
            };
            return .{
                .face = own,
                .slant = if (style.font_italic and !leans) lean else 0,
                .embolden = if (text_metrics.Cut.isBold(style.font_weight) and (own == .mono or own == .dejavu_sans_mono)) bolder else 0,
            };
        }

        /// 14 degrees (CSS Fonts 4 2.4: "a default oblique angle").
        const lean = 0.25;

        /// How much wider a letter is made on each side, in em: Skia's outline is a 24th of it wider in all at the size of a text.
        const bolder = 1.0 / 48.0;

        const installed = [_]struct { *const text_metrics.Face, glyphs.builtin.Face }{
            .{ &text_metrics.liberation_serif, .serif },
            .{ &text_metrics.liberation_serif_bold, .serif_bold },
            .{ &text_metrics.liberation_serif_italic, .serif_italic },
            .{ &text_metrics.liberation_serif_bold_italic, .serif_bold_italic },
            .{ &text_metrics.liberation_sans, .sans },
            .{ &text_metrics.liberation_sans_bold, .sans_bold },
            .{ &text_metrics.liberation_sans_italic, .sans_italic },
            .{ &text_metrics.liberation_sans_bold_italic, .sans_bold_italic },
            .{ &text_metrics.liberation_mono, .mono },
            .{ &text_metrics.dejavu_serif, .dejavu_serif },
            .{ &text_metrics.dejavu_serif_bold, .dejavu_serif_bold },
            .{ &text_metrics.dejavu_sans, .dejavu_sans },
            .{ &text_metrics.dejavu_sans_bold, .dejavu_sans_bold },
            .{ &text_metrics.dejavu_sans_mono, .dejavu_sans_mono },
        };
    };

    fn builtInFont(self: *Writer, face: glyphs.builtin.Face) Error!*const Font {
        const own = &self.built_in[@backingInt(face)];
        if (own.*) |*font| return font;
        const data = try self.files.of(face);
        const file = glyphs.Font.open(self.kept, data, 0, &.{}) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            // (They are Crane's own.)
            error.BadFont => invariant.fail(@src(), "a built-in font does not open"),
        };
        const index = try self.to.font(.{ .data = data, .key = 1 + @as(u64, @backingInt(face)) }, &.{});
        own.* = .{ .index = index, .file = file, .drawing = .{ .index = index } };
        return &own.*.?;
    }

    /// The page's font as the list has it, which it has once for each place on its axes; null for one whose letters nobody can draw.
    fn pageFont(self: *Writer, face: *const platform.LayoutFace) Error!?*const Font {
        const entry = try self.fonts.getOrPut(self.kept, face);
        if (entry.found_existing) return entry.value_ptr.*;
        entry.value_ptr.* = null;
        const ask_file = self.font_file orelse return null;
        var file: platform.FontFile = .{ .data = "" };
        if (!ask_file(self.font_context, face.font, &file)) return null;
        const axes = try self.axesOf(&face.axes);
        var own = glyphs.Font.open(self.kept, file.data, file.face, axes) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.BadFont => return null,
        };
        const features = try self.kept.alloc(glyphs.Feature, face.features.len);
        for (features, face.features) |*feature, of_it| feature.* = .{ .tag = std.mem.toBytes(std.mem.nativeToBig(u32, of_it.tag)), .value = of_it.value };
        try own.ask(self.kept, features);
        const is_moved = !own.place.isOwn();
        const key = if (is_moved) std.hash.Wyhash.hash(file.key, std.mem.sliceAsBytes(own.place.at[0..own.place.count])) | 1 << 63 else file.key;
        // (The axis has made them so where the font has it.)
        const drawing: Drawing = .{
            .index = undefined,
            .embolden = if (face.wants_bold and !(face.axes.weight >= 600 and own.hasAxis("wght"))) BuiltIn.bolder else 0,
            .slant = if (face.wants_lean != 0 and !(own.hasAxis("slnt") and face.axes.slant != 0) and !(own.hasAxis("ital") and face.axes.italic)) number(@tan(std.math.degreesToRadians(face.wants_lean))) else 0,
        };
        const font = try self.kept.create(Font);
        font.* = .{ .index = 0, .file = own, .drawing = drawing, .asked = features };
        self.outline.clear();
        try own.outline(self.kept, own.glyphOf(' '), 16, .{}, &self.outline);
        font.shows_spaces = self.outline.points.items.len != 0;
        const same = try self.fonts_by_key.getOrPut(self.kept, key);
        if (same.found_existing) font.index = same.value_ptr.*.index else {
            same.value_ptr.* = font;
            font.index = try self.to.font(.{ .data = file.data, .face = file.face, .key = key }, if (is_moved) axes else &.{});
        }
        font.drawing.index = font.index;
        self.fonts.getPtr(face).?.* = font;
        return font;
    }

    /// The settings by the axes' names, as kit/sfnt/variation.zig `placeOf` has them.
    fn axesOf(self: *const Writer, axes: *const platform.FontAxes) Error![]const dl.Axis {
        var all: std.ArrayList(dl.Axis) = .empty;
        try all.appendSlice(self.kept, &.{
            .{ .tag = "wght".*, .value = axes.weight },
            .{ .tag = "wdth".*, .value = axes.width },
            .{ .tag = "slnt".*, .value = -axes.slant },
            .{ .tag = "ital".*, .value = if (axes.italic) 1 else 0 },
        });
        if (axes.size) |size| try all.append(self.kept, .{ .tag = "opsz".*, .value = size });
        for (axes.settings) |setting| try all.append(self.kept, .{ .tag = std.mem.toBytes(std.mem.nativeToBig(u32, setting.tag)), .value = setting.value });
        return all.items;
    }

    /// Protocol 6.9 textGlyphs: the letters of one line that begins at 0, 0, filled, or their edge.
    pub fn oneLine(self: *Writer, style: *const platform.LayoutStyle, text: []const u8, paint: dl.Paint, outline: f32) Error!void {
        // Its white space is as it is to be shown (letters.zig `ink`).
        var own = style.*;
        own.white_space_collapse = .preserve;
        own.text_wrap_mode = .nowrap;
        const font: text_metrics.Font = .of(&own);
        var letters: page_text.Drawn = try .writtenBothWays(text, &own, 0, 0, own.direction == .rtl, self.scratch);
        const ink: Ink = if (outline > 0) .{ .fill = .of(.{ .alpha = 0 }), .stroke = paint, .stroke_width = outline } else .{ .fill = paint };
        try self.drawLetters(try self.placeLetters(&letters, &font, &own, &.{}), &ink, .{});
    }

    /// How far the letters of a text go over the baseline and under it, null for one that shows none; and the letter that it is, where it is one and no more.
    pub const Covered = struct {
        over: ?f64 = null,
        under: f64 = 0,
        one: ?One = null,

        pub const One = struct {
            file: *const glyphs.Font,
            id: u16,
            size: f64,

            /// What its font says of formulas.
            pub fn math(self: *const One) ?glyphs.math.Math {
                return .of(self.file);
            }
        };
    };

    /// `Covered` of `text` in `style`, all of it on one line. Nothing is drawn.
    pub fn covers(self: *Writer, style: *const platform.LayoutStyle, text: []const u8) Error!Covered {
        var own = style.*;
        own.white_space_collapse = .preserve;
        own.text_wrap_mode = .nowrap;
        own.letters = .along_lines;
        const font: text_metrics.Font = .of(&own);
        var letters: page_text.Drawn = try .writtenBothWays(text, &own, 0, 0, own.direction == .rtl, self.scratch);
        const placed = try self.placeLetters(&letters, &font, &own, &.{});
        var out: Covered = .{ .under = -std.math.inf(f64) };
        if (placed.len == 1) if (placed[0].font) |its| {
            out.one = .{ .file = &its.file, .id = placed[0].id, .size = placed[0].size };
        };
        for (placed) |*letter| {
            const highest, const lowest = try self.reachOf(letter, &font) orelse continue;
            out.over = if (out.over) |over| @max(over, highest) else highest;
            out.under = @max(out.under, lowest);
        }
        return out;
    }

    /// The font that the text of `style` is in first, whatever letters it has not got (MathML Core 5.1, "the first available font"): Crane's for formulas where that is what the style asks for. Null for
    /// one whose letters are squares, or that nobody has the file of.
    pub fn firstOf(self: *Writer, style: *const platform.LayoutStyle) Error!?Covered.One {
        const font: text_metrics.Font = .of(style);
        switch (Owner.of(font.face, ' ')) {
            .page => |face| {
                const its = try self.pageFont(face) orelse return null;
                return .{ .file = &its.file, .id = 0, .size = font.size * face.scale };
            },
            .installed => |installed| {
                if (installed.face.square) return null;
                const file = if (text_metrics.asksForMath(style)) try self.signsOf() else &(try self.builtInFont(BuiltIn.of(installed.face, style).face)).file;
                return .{ .file = file, .id = 0, .size = font.size };
            },
        }
    }

    /// The font that Crane has for formulas.
    pub fn signsOf(self: *Writer) Error!*const glyphs.Font {
        return &(try self.builtInFont(.math)).file;
    }

    /// `sign` of a formula whose style is `style`, which begins at `at` on its baseline.
    pub fn writeSign(self: *Writer, sign: *const Sign, style: *const platform.LayoutStyle, at: platform.Point, look: *const platform.TextLook) Error!void {
        const font: text_metrics.Font = .of(style);
        const line: TextLine = .{ .first = 0, .last = 0, .left = at.x, .right = at.x + sign.width, .top = at.y, .height = 0, .baseline = 0 };
        var encoded: [4]u8 = undefined;
        const shown = try self.scratch.dupe(u8, encoded[0 .. std.unicode.utf8Encode(sign.character, &encoded) catch return]);
        try self.writePlaced((&line)[0..1], try self.placeSign(sign, (&line)[0..1], shown, &font, style), &font, style, look);
    }

    /// The pieces of the sign that stands in the place of the text `shown`, whose line is `rows`.
    noinline fn placeSign(self: *Writer, sign: *const Sign, rows: []const TextLine, shown: []const u8, font: *const text_metrics.Font, style: *const platform.LayoutStyle) Error![]const Placed {
        if (rows.len == 0) return &.{};
        const line = &rows[0];
        const its, const drawing = switch (sign.from) {
            .signs => .{ try self.builtInFont(.math), Drawing{ .index = (try self.builtInFont(.math)).index } },
            .own => found: {
                const found = try self.glyphOf(.of(font.face, sign.character), style, &.{}, sign.character) orelse return &.{};
                break :found .{ found[0].font, found[0].drawing };
            },
        };
        const all = try self.scratch.alloc(Placed, sign.pieces.len);
        const x = line.left + sign.from_text[0];
        const y = line.top + line.baseline + sign.from_text[1];
        // (Who copies the text has the character once: the last piece says it, and the others stand before the same character as that.)
        for (all, sign.pieces, 0..) |*placed, *piece, i| placed.* = .{
            .font = its,
            .drawing = drawing,
            .id = piece.glyph,
            .size = sign.size,
            .x = x + piece.x,
            .y = y + piece.y,
            .character = sign.character,
            .shown = if (i + 1 == all.len) std.mem.trim(u8, shown, " \t\n\r\x0c") else "",
            .line = 0,
            .along = 0,
            .level = y,
        };
        return all;
    }

    /// How far `letter` goes over the line's baseline, and under it; null for one that nobody sees.
    fn reachOf(self: *Writer, letter: *const Placed, font: *const text_metrics.Font) Error!?[2]f64 {
        if (letter.font) |its| {
            self.outline.clear();
            try its.file.outline(self.kept, letter.id, number(letter.size), .{ .slant = letter.drawing.slant, .embolden = letter.drawing.embolden }, &self.outline);
            if (self.outline.extent()) |own| return .{ -letter.y - own.least.y, letter.y + own.most.y };
            // (A letter that is a picture is about as high as its square.)
            return if (its.file.has_colours) .{ 0.8 * letter.size - letter.y, 0.2 * letter.size + letter.y } else null;
        }
        const own = text_metrics.coveredBy(font.face, letter.character) orelse return null;
        const scale = letter.size / text_metrics.units_per_em;
        return .{ own[3] * scale - letter.y, letter.y - own[1] * scale };
    }

    /// `platform.LetterWriter`, for a drawing in the page.
    pub fn writeLetters(context: *anyopaque, style: *const platform.LayoutStyle, all: [*]const platform.LetterWriter.PlacedLetter, count: u32, ink: *const Ink) callconv(.c) bool {
        const self: *Writer = @ptrCast(@alignCast(context));
        self.writeEach(style, all[0..count], ink) catch return false;
        return true;
    }

    fn writeEach(self: *Writer, style: *const platform.LayoutStyle, all: []const platform.LetterWriter.PlacedLetter, ink: *const Ink) Error!void {
        const font: text_metrics.Font = .of(style);
        var run: Run = .{ .writer = self, .ink = ink };
        for (all) |*letter| {
            const shown = letter.text.slice();
            self.shown = shown;
            self.shaped_from = null;
            self.has_guessed = false;
            self.beside = .{ @intCast(@min(letter.before, 0x10FFFF)), @intCast(@min(letter.behind, 0x10FFFF)), 0 };
            defer self.beside = .{ 0, 0, 0 };
            const turns = letter.turn != 0 or letter.wider != 1 or letter.taller != 1;
            if (turns) {
                try run.end();
                try self.to.add(.transform, turnedAt(letter));
            }
            const x = (if (turns) 0 else letter.x) - if (letter.goes_left) font.width(shown) else 0;
            const y = if (turns) 0 else letter.y;
            // (A mark stands where the letter before it ends, and goes from there to where the font has it on that.)
            var row: std.ArrayList(page_text.Drawn.Letter) = .empty;
            var at: usize = 0;
            var width: f64 = 0;
            while (at < shown.len) {
                const from = at;
                const character = text_metrics.decoded(shown, &at);
                try row.append(self.scratch, .{ .character = if (letter.goes_left) mirrored(character) else character, .x = x + width, .y = y, .shown = shown[from..at], .begins_line = false, .goes_left = letter.goes_left });
                width += font.width(shown[from..at]);
            }
            var placed: std.ArrayList(Placed) = .empty;
            try self.placeRow(row.items, 0, &font, style, &.{}, &placed);
            for (placed.items) |*one_of_them| try run.addPlaced(one_of_them, .{});
            if (turns) {
                try run.end();
                try self.to.pop();
            }
        }
        try run.end();
    }

    fn turnedAt(letter: *const platform.LetterWriter.PlacedLetter) dl.Matrix {
        const way = std.math.degreesToRadians(letter.turn);
        const c = @cos(way);
        const s = @sin(way);
        return .{ .a = number(c * letter.wider), .b = number(s * letter.wider), .c = number(-s * letter.taller), .d = number(c * letter.taller), .e = number(letter.x), .f = number(letter.y) };
    }

    const Ink = platform.LetterWriter.Ink;

    fn inkOf(look: *const platform.TextLook) Ink {
        return .{ .fill = .of(look.color), .stroke_width = look.stroke, .stroke = .of(look.stroke_color) };
    }

    /// Letters beside one another that are one command: of one font, on one line.
    const Run = struct {
        writer: *Writer,
        ink: *const Ink,
        /// The letters are in `ink` whatever colours their font has them in.
        is_shadow: bool = false,
        size: f64 = 0,
        line: usize = 0,
        is_upright: bool = false,
        font: Drawing = .{ .index = 0 },
        letters: std.ArrayList(dl.Builder.Glyph) = .empty,
        text: std.ArrayList(u8) = .empty,

        fn addPlaced(self: *Run, letter: *const Placed, by: platform.Point) Error!void {
            const x = letter.x + by.x;
            const y = letter.y + by.y;
            if (letter.font) |its| {
                if (its.file.has_colours) if (try self.inColours(letter, x, y)) return;
                return self.add(letter, .{ .id = letter.id, .x = number(x), .y = number(y) });
            }
            try self.end();
            if (self.ink.fill.color.alpha == 0) return;
            try self.writer.to.add(.fill_rect, .{ .rect = rectOf(.{ .x = x, .y = y - 0.8 * letter.size, .width = letter.size, .height = letter.size }), .paint = self.ink.fill });
        }

        fn numberOf(palettes: *const glyphs.coloured.Palettes, asked: ?*const platform.LayoutPalette) u16 {
            const palette = asked orelse return 0;
            return switch (palette.base) {
                .light => palettes.forGround(false) orelse 0,
                .dark => palettes.forGround(true) orelse 0,
                // 9.2.2: "If the font doesn't have a palette by that number, ... a value of 0" counts.
                else => if (palette.number < palettes.count) palette.number else 0,
            };
        }

        /// The colours of a letter by their numbers (`glyphs.painted.Colours`).
        const OwnColours = struct {
            palettes: ?glyphs.coloured.Palettes,
            palette: ?*const platform.LayoutPalette,
            family: []const u8,
            text: dl.Color,

            fn of(context: *const anyopaque, number_: u16) ?dl.Color {
                const own: *const OwnColours = @ptrCast(@alignCast(context));
                return if (number_ == glyphs.coloured.Layer.of_text) own.text else own.colourOf(own.palette, number_);
            }

            fn colourOf(own: *const OwnColours, asked: ?*const platform.LayoutPalette, number_: u16) ?dl.Color {
                const mix = (if (asked) |palette| palette.mix else null) orelse {
                    if (overridden(asked, number_)) |colour| return colour;
                    const all = &(own.palettes orelse return null);
                    return all.colourOf(numberOf(all, asked), number_);
                };
                // CSS Fonts 4 9.1: "for each palette color index, between the matching color indices of the list of palettes", each with what the ones before it have made.
                var made: ?dl.Color = null;
                var weight: f64 = 0;
                for (mix.parts[0..mix.part_count]) |*part| {
                    const its = own.colourOf(paletteAmong(part.palettes[0..part.palette_count], own.family), number_) orelse continue;
                    weight += part.weight;
                    made = if (made) |before| mix.blend(mix.context, before, its, if (weight == 0) 0 else part.weight / weight) else its;
                }
                const all = made orelse return null;
                return all.withAlpha(all.alpha * mix.alpha);
            }
        };

        /// 9.2.3: the last one that is said of a colour counts.
        fn overridden(asked: ?*const platform.LayoutPalette, number_: u16) ?dl.Color {
            const palette = asked orelse return null;
            const colours = palette.colours orelse return null;
            var i = palette.colour_count;
            while (i != 0) {
                i -= 1;
                if (colours[i].number == number_) return colours[i].color;
            }
            return null;
        }

        /// Draws `letter` in the colours that its font has it in (glyphs/coloured.zig); false where that has none.
        noinline fn inColours(self: *Run, letter: *const Placed, x: f64, y: f64) Error!bool {
            const writer = self.writer;
            const to = writer.to;
            const font = letter.font.?;
            const file = &font.file;
            const is_painted = glyphs.painted.has(file, letter.id);
            const layers = if (is_painted) null else glyphs.coloured.layersOf(file, letter.id);
            const picture = if (is_painted) null else if (layers == null) glyphs.coloured.pictureOf(file, letter.id, number(2 * letter.size)) orelse return false else null;
            try self.end();
            const alpha = self.ink.fill.color.alpha;
            if (alpha == 0 and (self.is_shadow or !writer.has_unseen)) return true;
            if (letter.is_upright) try to.add(.transform, .{ .a = 0, .b = -1, .c = 1, .d = 0, .e = 0, .f = 0 });
            // The letter of the text, which nobody sees: whoever reads the list finds it, and a PDF has it as one of its text, with the spaces around it.
            try self.text.appendNTimes(writer.scratch, ' ', letter.spaces);
            try self.text.appendSlice(writer.scratch, letter.shown);
            try self.text.appendNTimes(writer.scratch, ' ', letter.spaces_behind);
            defer dropping.all(&self.text);
            var at: dl.Builder.Glyph = .{ .id = letter.id, .x = number(x), .y = number(y), .text = letter.spaces };
            var run: dl.GlyphRun = .{ .font = font.index, .size = number(letter.size), .glyphs = try to.glyphsOf(&.{at}), .text = try to.textOf(self.text.items), .paint = .of(dl.Color.black.withAlpha(0)) };
            if (!self.is_shadow) try to.add(.glyphs, run);
            if (alpha == 0) {
                if (letter.is_upright) try to.pop();
                return true;
            }
            // A shadow has the letter's alpha, and its own colour.
            const shade = self.ink.fill.color;
            const silhouette: dl.Filter = .{ .kind = .color_matrix, .numbers = .{ 0, 0, 0, 0, shade.red, 0, 0, 0, 0, shade.green, 0, 0, 0, 0, shade.blue, 0, 0, 0, alpha, 0 } };
            const colours: OwnColours = .{ .palettes = .of(file), .palette = letter.palette, .family = letter.family, .text = shade.withAlpha(1) };
            if (is_painted) {
                const is_apart = self.is_shadow or alpha < 1;
                if (is_apart) try to.add(.layer, .{ .bounds = everywhere, .opacity = if (self.is_shadow) 1 else alpha, .filters = if (self.is_shadow) try to.filtersOf(&.{silhouette}) else .{} });
                _ = try glyphs.painted.write(writer.scratch, file, letter.id, number(letter.size), .{ .x = number(x), .y = number(y) }, .{ .context = &colours, .of = OwnColours.of }, to);
                if (is_apart) try to.pop();
            } else if (picture) |its| {
                if (try writer.pictureOfLetter(font, letter.id, its.file)) |found| {
                    if (self.is_shadow) try to.add(.layer, .{ .bounds = everywhere, .filters = try to.filtersOf(&.{silhouette}) });
                    const size = to.images.items[found];
                    try to.add(.image, .{
                        .image = found,
                        .source = .of(0, 0, @floatFromInt(size.width), @floatFromInt(size.height)),
                        .target = rectOf(.{ .x = x + its.left * letter.size, .y = y - its.top * letter.size, .width = its.width * letter.size, .height = its.height * letter.size }),
                        .edges = .exact,
                        .opacity = if (self.is_shadow) 1 else alpha,
                    });
                    if (self.is_shadow) try to.pop();
                }
            } else {
                var each = layers.?;
                run.text = try to.textOf("");
                at.text = 0;
                while (each.next()) |layer| {
                    if (layer.glyph >= file.glyph_count) continue;
                    run.paint = self.ink.fill;
                    if (!self.is_shadow and layer.colour != glyphs.coloured.Layer.of_text) {
                        const colour = colours.colourOf(letter.palette, layer.colour) orelse continue;
                        run.paint = .of(colour.withAlpha(colour.alpha * alpha));
                    }
                    var one = at;
                    one.id = layer.glyph;
                    run.glyphs = try to.glyphsOf(&.{one});
                    try to.add(.glyphs, run);
                }
            }
            if (letter.is_upright) try to.pop();
            return true;
        }

        fn add(self: *Run, letter: *const Placed, glyph: dl.Builder.Glyph) Error!void {
            if (self.letters.items.len != 0 and (!std.meta.eql(letter.drawing, self.font) or letter.size != self.size or letter.line != self.line or letter.is_upright != self.is_upright)) try self.end();
            self.font = letter.drawing;
            self.size = letter.size;
            self.line = letter.line;
            self.is_upright = letter.is_upright;
            var own = glyph;
            try self.text.appendNTimes(self.writer.scratch, ' ', letter.spaces);
            own.text = @intCast(self.text.items.len);
            try self.letters.append(self.writer.scratch, own);
            try self.text.appendSlice(self.writer.scratch, letter.shown);
            try self.text.appendNTimes(self.writer.scratch, ' ', letter.spaces_behind);
        }

        fn end(self: *Run) Error!void {
            defer {
                dropping.all(&self.letters);
                dropping.all(&self.text);
            }
            if (self.letters.items.len == 0) return;
            const to = self.writer.to;
            const run: dl.GlyphRun = .{
                .font = self.font.index,
                .slant = self.font.slant,
                .embolden = self.font.embolden,
                .size = number(self.size),
                .glyphs = try to.glyphsOf(self.letters.items),
                .text = try to.textOf(self.text.items),
                .paint = self.ink.fill,
            };
            var edge = run;
            edge.outline = number(self.ink.stroke_width);
            edge.paint = self.ink.stroke;
            const has_edge = edge.outline > 0 and edge.paint.color.alpha != 0;
            if (self.is_upright) try to.add(.transform, .{ .a = 0, .b = -1, .c = 1, .d = 0, .e = 0, .f = 0 });
            if (has_edge and self.ink.stroke_first) try to.add(.glyphs, edge);
            if (run.paint.color.alpha != 0 or self.writer.has_unseen and !self.is_shadow and !has_edge) try to.add(.glyphs, run);
            if (has_edge and !self.ink.stroke_first) try to.add(.glyphs, edge);
            if (self.is_upright) try to.pop();
        }
    };
};

/// The built-in fonts as they are drawn from, each unpacked when it is asked for first: a Browser's, for as long as it is there (a list has slices of them).
///
/// A canvas in a worker writes its letters while the page is painted, so two threads may ask for one: the first that has it unpacked puts it there.
pub const Files = struct {
    allocator: Allocator,
    each: [glyphs.builtin.count]std.atomic.Value(?*const []const u8) = @splat(.init(null)),
    /// The scripts that somebody was told of who has no font for them: a line of text on standard error for each picture is one too many (machine_fonts.zig `tellNone`).
    told: std.atomic.Value(u64) = .init(0),

    pub fn deinit(self: *Files) void {
        for (&self.each) |*file| if (file.raw) |data| self.free(data);
    }

    fn free(self: *Files, data: *const []const u8) void {
        self.allocator.free(data.*);
        self.allocator.destroy(data);
    }

    fn of(self: *Files, face: glyphs.builtin.Face) Allocator.Error![]const u8 {
        const place = &self.each[@backingInt(face)];
        if (place.load(.acquire)) |data| return data.*;
        const made = try self.allocator.create([]const u8);
        errdefer self.allocator.destroy(made);
        made.* = try glyphs.builtin.data(self.allocator, face);
        const other = place.cmpxchgStrong(null, made, .acq_rel, .acquire) orelse return made.*;
        self.free(made);
        return other.?.*;
    }
};
/// A number that a list may have: none that is infinite.
pub fn number(n: f64) f32 {
    return @floatCast(std.math.clamp(if (std.math.isNan(n)) 0 else n, -1e9, 1e9));
}

pub fn rectOf(rect: Rect) dl.Rect {
    return .of(number(rect.x), number(rect.y), number(@max(0, rect.width)), number(@max(0, rect.height)));
}

test "the letters of a canvas's text stand where its measure has them, filled or as a line around them" {
    const allocator = std.testing.allocator;
    var files: Files = .{ .allocator = allocator };
    defer files.deinit();
    var arena: std.heap.ArenaAllocator = .init(allocator);
    defer arena.deinit();
    var to: dl.Builder = .init(allocator);
    defer to.deinit();
    var style: platform.LayoutStyle = .{ .font_size = 2048, .font_generic = .sans_serif, .letter_spacing = 10, .word_spacing = 100 };
    const red: dl.Paint = .of(.hex(0xff0000));
    var writer: Writer = .{ .to = &to, .scratch = arena.allocator(), .kept = arena.allocator(), .files = &files };
    try writer.oneLine(&style, "AV  g", red, 0);
    try writer.oneLine(&style, "A", red, 3);
    for ([_][]const u8{ " ", "\u{2003}", "\u{3000}" }) |space| try writer.oneLine(&style, space, red, 0);
    var made = try to.finish(.{ .x = 1, .y = 1 });
    defer made.deinit();
    const runs = made.list.tables.glyphs;
    try std.testing.expectEqual(2, runs.len);
    // Liberation Sans: an A and a V are 1366 wide each, and 152 nearer together; a space is 569, and here both are kept.
    const places = dl.some(made.list.tables.glyph_places, runs[0].glyphs);
    for ([_]f32{ 0, 1366 - 152 + 10, 2 * 1366 - 152 + 20 + 2 * (569 + 110) }, places) |x, place| try std.testing.expectEqual(dl.Point{ .x = x }, place);
    try std.testing.expectEqual(@import("letters.zig").ink(&style, "AV  g").width, places[2].x + 1139 + 10);
    try std.testing.expectEqualStrings("AV  g", made.list.textOf(runs[0].text));
    try std.testing.expectEqual([2]f32{ 0, 3 }, [2]f32{ runs[0].outline, runs[1].outline });
    for (runs) |*run| try std.testing.expectEqual(red, run.paint);
}

test "an emoji is drawn in the colours of the machine's font, one letter for all of its characters, and is a letter of the text for who reads the list" {
    const allocator = std.testing.allocator;
    var files: Files = .{ .allocator = allocator };
    defer files.deinit();
    var arena: std.heap.ArenaAllocator = .init(allocator);
    defer arena.deinit();
    const made_fonts = glyphs.made_fonts;
    machine_fonts.begin(try made_fonts.emoji(arena.allocator(), &try made_fonts.layers(arena.allocator())));
    defer machine_fonts.end();
    var to: dl.Builder = .init(allocator);
    defer to.deinit();
    const style: platform.LayoutStyle = .{ .font_size = 2048, .font_generic = .sans_serif };
    const blue: dl.Paint = .of(.{ .blue = 1, .alpha = 0.5 });
    var writer: Writer = .{ .to = &to, .scratch = arena.allocator(), .kept = arena.allocator(), .files = &files };
    // Letter 8 has two layers, one of them in the text's colour; the one for it with a skin tone has none, and its outline is drawn.
    try writer.oneLine(&style, "a \u{1F44D}b\u{1F44D}\u{1F3FD}", blue, 0);
    var made = try to.finish(.{ .x = 1, .y = 1 });
    defer made.deinit();
    const list = &made.list;
    const runs = list.tables.glyphs;
    try std.testing.expectEqual(6, runs.len);
    const seen = [_]struct { []const u8, u16, ?dl.Color }{
        .{ "a", 0, blue.color },
        .{ " \u{1F44D}", 8, null },
        .{ "", 1, dl.Color.hex(0x00FF00).withAlpha(0.5 * 128.0 / 255.0) },
        .{ "", 2, blue.color },
        .{ "b", 0, blue.color },
        .{ "\u{1F44D}\u{1F3FD}", 12, blue.color },
    };
    const wide = 1024 + 8 * 8;
    // (A space is 569, and stands before the letter in the text.)
    const first = 1139 + 569;
    for (seen, runs, [_]f32{ 0, first, first, first, first + wide, first + 1139 + wide }, [_]u32{ 0, 1, 0, 0, 0, 0 }) |want, *run, x, start| {
        try std.testing.expectEqual(start, dl.some(list.tables.glyph_text, run.glyphs)[0]);
        try std.testing.expectEqualStrings(want[0], list.textOf(run.text));
        const ids = dl.some(list.tables.glyph_ids, run.glyphs);
        try std.testing.expectEqual(1, ids.len);
        if (want[1] != 0) try std.testing.expectEqual(want[1], ids[0]);
        try std.testing.expectEqual(x, dl.some(list.tables.glyph_places, run.glyphs)[0].x);
        if (want[2]) |colour| try std.testing.expectEqual(colour, run.paint.color) else try std.testing.expectEqual(0, run.paint.color.alpha);
    }
}

test "an emoji that the machine's font has no one letter for is drawn as those that it has for parts of it, each where the measure has it (GitHub #2087)" {
    const allocator = std.testing.allocator;
    var files: Files = .{ .allocator = allocator };
    defer files.deinit();
    var arena: std.heap.ArenaAllocator = .init(allocator);
    defer arena.deinit();
    machine_fonts.begin(try glyphs.made_fonts.emoji(arena.allocator(), &try glyphs.made_fonts.layers(arena.allocator())));
    defer machine_fonts.end();
    const style: platform.LayoutStyle = .{ .font_size = 2048, .font_generic = .sans_serif };
    const man = "\u{1F468}";
    const woman = "\u{1F469}";
    const and_ = "\u{200D}";
    // The numbers of the letters, each 1024 wide and 8 more for each letter before it.
    for ([_]struct { []const u8, []const u16 }{
        .{ woman ++ and_ ++ man ++ and_ ++ "\u{1F44D}", &.{15} },
        .{ man ++ and_ ++ woman ++ and_ ++ woman, &.{ 11, 10 } },
        .{ woman ++ and_ ++ man ++ and_ ++ woman, &.{ 10, 11 } },
        .{ woman ++ and_ ++ woman, &.{ 10, 10 } },
    }) |row| {
        errdefer std.debug.print("{s}\n", .{row[0]});
        var to: dl.Builder = .init(allocator);
        defer to.deinit();
        var writer: Writer = .{ .to = &to, .scratch = arena.allocator(), .kept = arena.allocator(), .files = &files };
        try writer.oneLine(&style, row[0], .of(.black), 0);
        var made = try to.finish(.{ .x = 1, .y = 1 });
        defer made.deinit();
        const tables = &made.list.tables;
        var seen: usize = 0;
        var x: f32 = 0;
        for (tables.glyphs) |*run| for (dl.some(tables.glyph_ids, run.glyphs), dl.some(tables.glyph_places, run.glyphs)) |id, place| {
            // (Nothing is seen of a joiner.)
            if (id == 2) continue;
            try std.testing.expect(seen < row[1].len);
            try std.testing.expectEqual(row[1][seen], id);
            try std.testing.expectEqual(x, place.x);
            x += @floatFromInt(1024 + 8 * @as(u32, id));
            seen += 1;
        };
        try std.testing.expectEqual(row[1].len, seen);
        try std.testing.expectEqual(x, text_metrics.Font.of(&style).width(row[0]));
    }
}

test "a text of 100,000 letters asks the machine once for each letter that it has, and draws them from its file as that lies in memory (GitHub #2048)" {
    const allocator = std.testing.allocator;
    var files: Files = .{ .allocator = allocator };
    defer files.deinit();
    var arena: std.heap.ArenaAllocator = .init(allocator);
    defer arena.deinit();
    const Own = struct {
        var asked: u32 = 0;
        var data: []const u8 = "";

        fn find(_: []const u8, request: *const platform.FallbackRequest, out: *platform.FallbackFont) bool {
            asked += 1;
            const facts = glyphs.facts.Facts.of(data, 0).?;
            const glyph = facts.characters.glyphOf(@intCast(request.character));
            out.* = .{ .data = .from(data), .key = 1, .advance = facts.advanceOf(glyph) };
            return glyph != 0;
        }
    };
    Own.data = try glyphs.made_fonts.han(arena.allocator(), "Sample", 1 << 17);
    // (The test runs more than once in a process.)
    Own.asked = 0;
    machine_fonts.beginWith(Own.find);
    defer machine_fonts.end();
    var to: dl.Builder = .init(allocator);
    defer to.deinit();
    const style: platform.LayoutStyle = .{ .font_size = 16, .font_generic = .sans_serif };
    var writer: Writer = .{ .to = &to, .scratch = arena.allocator(), .kept = arena.allocator(), .files = &files };
    const pairs: [500][6]u8 = @splat("\u{6F22}\u{4E00}".*);
    const line: []const u8 = @ptrCast(&pairs);
    for (0..100) |_| try writer.oneLine(&style, line, .of(.black), 0);
    try std.testing.expectEqual(100 * 1000 * 16, 100 * text_metrics.Font.of(&style).width(line));
    try std.testing.expectEqual(2, Own.asked);
    var made = try to.finish(.{ .x = 1, .y = 1 });
    defer made.deinit();
    const tables = &made.list.tables;
    try std.testing.expectEqual(100 * 1000, tables.glyph_ids.len);
    var count: usize = 0;
    // (The others are Crane's own, which were asked first.)
    for (made.list.fonts) |*font| count += @intFromBool(font.data.ptr == Own.data.ptr);
    try std.testing.expectEqual(1, count);
}

test "an emoji that is two halves in the machine's font is as wide as one, and both are drawn (GitHub #2087)" {
    const allocator = std.testing.allocator;
    var files: Files = .{ .allocator = allocator };
    defer files.deinit();
    var arena: std.heap.ArenaAllocator = .init(allocator);
    defer arena.deinit();
    machine_fonts.beginOfEmoji(try glyphs.made_fonts.couple(arena.allocator()));
    defer machine_fonts.end();
    const style: platform.LayoutStyle = .{ .font_size = 2048, .font_generic = .sans_serif };
    const couple = "\u{1F469}\u{200D}\u{1F468}";
    try std.testing.expectEqual(1200, text_metrics.Font.of(&style).width(couple));
    var to: dl.Builder = .init(allocator);
    defer to.deinit();
    var writer: Writer = .{ .to = &to, .scratch = arena.allocator(), .kept = arena.allocator(), .files = &files };
    try writer.oneLine(&style, couple ++ "\u{1F468}", .of(.black), 0);
    var made = try to.finish(.{ .x = 1, .y = 1 });
    defer made.deinit();
    const tables = &made.list.tables;
    var seen: usize = 0;
    var text: std.ArrayList(u8) = .empty;
    for (tables.glyphs) |*run| {
        try text.appendSlice(arena.allocator(), made.list.textOf(run.text));
        for (dl.some(tables.glyph_ids, run.glyphs), dl.some(tables.glyph_places, run.glyphs)) |id, place| {
            const wanted = [_]struct { u16, f32 }{ .{ 4, 0 }, .{ 5, 100 }, .{ 2, 1200 } };
            try std.testing.expect(seen < wanted.len);
            try std.testing.expectEqual(wanted[seen], .{ id, place.x });
            seen += 1;
        }
    }
    try std.testing.expectEqual(3, seen);
    try std.testing.expectEqualStrings(couple ++ "\u{1F468}", text.items);
}

test "a frame is drawn for each letter that no font has, of a script whose letters are joined too (CSS Fonts 4 5.2 step 8, GitHub #2048)" {
    const allocator = std.testing.allocator;
    var files: Files = .{ .allocator = allocator };
    defer files.deinit();
    var arena: std.heap.ArenaAllocator = .init(allocator);
    defer arena.deinit();
    // (Whoever runs this may have fonts for them.)
    machine_fonts.begin(try glyphs.made_fonts.han(arena.allocator(), "Sample", 0));
    defer machine_fonts.end();
    const style: platform.LayoutStyle = .{ .font_size = 100, .font_generic = .sans_serif };
    // Thai; a beh, a meem and a dal; a lam and an alef, which are one letter in a font for them; Syriac; N'Ko.
    for ([_]struct { []const u8, usize }{ .{ "\u{E01}\u{E02}\u{E03}", 3 }, .{ "\u{628}\u{645}\u{62F}", 3 }, .{ "\u{644}\u{627}", 2 }, .{ "\u{712}\u{718}", 2 }, .{ "\u{7CC}\u{7DE}", 2 } }) |row| {
        errdefer std.debug.print("{s}\n", .{row[0]});
        var to: dl.Builder = .init(allocator);
        defer to.deinit();
        var writer: Writer = .{ .to = &to, .scratch = arena.allocator(), .kept = arena.allocator(), .files = &files };
        try writer.oneLine(&style, row[0], .of(.black), 0);
        var made = try to.finish(.{ .x = 1, .y = 1 });
        defer made.deinit();
        var frames: usize = 0;
        for (made.list.tables.glyph_ids) |id| frames += @intFromBool(id == 0);
        try std.testing.expectEqual(row[1], frames);
    }
}

test "a word of Hindi is drawn as the syllables that it was measured by, and is the text for who reads the list" {
    const allocator = std.testing.allocator;
    var files: Files = .{ .allocator = allocator };
    defer files.deinit();
    var arena: std.heap.ArenaAllocator = .init(allocator);
    defer arena.deinit();
    machine_fonts.begin(try glyphs.made_fonts.hindi(arena.allocator()));
    defer machine_fonts.end();
    var to: dl.Builder = .init(allocator);
    defer to.deinit();
    var style: platform.LayoutStyle = .{ .font_size = 2048, .font_generic = .sans_serif };
    var writer: Writer = .{ .to = &to, .scratch = arena.allocator(), .kept = arena.allocator(), .files = &files };
    const words = "\u{915}\u{94D}\u{937}\u{93F}\u{924}\u{947} \u{930}\u{94D}\u{924}";
    try writer.oneLine(&style, "a" ++ words, .of(.black), 0);
    var made = try to.finish(.{ .x = 1, .y = 1 });
    defer made.deinit();
    const list = &made.list;
    const runs = list.tables.glyphs;
    try std.testing.expectEqual(2, runs.len);
    try std.testing.expectEqualStrings("a", list.textOf(runs[0].text));
    try std.testing.expectEqualStrings(words, list.textOf(runs[1].text));
    // The sign of an I and a KSSA, 32 and 256 wide, and a TA, which is 4 and has an E over it; behind the space, 569, a TA with the hook of an R over it (made_fonts.zig `hindi`).
    const Hindi = glyphs.made_fonts.Hindi;
    const a = 1139;
    const ta = a + 32 + 256;
    const next = ta + 4 + 569;
    const ids = dl.some(list.tables.glyph_ids, runs[1].glyphs);
    const wanted = [_]struct { Hindi, f32, f32 }{ .{ .i, a, 0 }, .{ .kssa, a + 32, 0 }, .{ .ta, ta, 0 }, .{ .e, ta + 105, -703 }, .{ .ta, next, 0 }, .{ .hook, next + 105, -703 } };
    try std.testing.expectEqual(wanted.len, ids.len);
    for (wanted, ids, dl.some(list.tables.glyph_places, runs[1].glyphs)) |want, id, place| {
        errdefer std.debug.print("{t}\n", .{want[0]});
        try std.testing.expectEqual(@backingInt(want[0]), id);
        try std.testing.expectEqual(dl.Point{ .x = want[1], .y = want[2] }, place);
    }
    // As wide as that, however it is asked, and with room behind each letter.
    const letters = @import("letters.zig");
    var advances: [words.len]f64 = undefined;
    for ([_]f64{ 0, 10 }) |spacing| {
        style.letter_spacing = spacing;
        const wide = text_metrics.Font.of(&style).width(words);
        if (spacing == 0) try std.testing.expectEqual(next + 4 - a, wide);
        try std.testing.expectEqual(wide, letters.ink(&style, words).width);
        try std.testing.expectEqual(wide, letters.measure(&style, words, &advances).width);
        // A letter has the width of the syllable that begins with it.
        try std.testing.expect(advances[0] >= 32 + 256 + spacing);
    }
}

test "nothing of a syllable is seen while the font of its letters is on its way (GitHub #2468)" {
    const allocator = std.testing.allocator;
    var files: Files = .{ .allocator = allocator };
    defer files.deinit();
    var arena: std.heap.ArenaAllocator = .init(allocator);
    defer arena.deinit();
    machine_fonts.begin(try glyphs.made_fonts.hindi(arena.allocator()));
    defer machine_fonts.end();
    const style: platform.LayoutStyle = .{ .font_size = 2048, .font_generic = .sans_serif };
    const font: text_metrics.Font = .of(&style);
    // A KSSA with the sign of an I and a TA with an E over it are four shapes, of which two say what letter they are.
    for ([_]struct { []const platform.TextWait, []const u8 }{
        .{ &.{.{ .first = 0x900, .last = 0x97F }}, "ab" },
        // Of a font that has one letter alone its syllable goes, and no other.
        .{ &.{.{ .first = 0x924, .last = 0x924 }}, "a\u{915}\u{94D}\u{937}\u{93F}b" },
        .{ &.{.{ .first = 'a', .last = 'a' }}, "\u{915}\u{94D}\u{937}\u{93F}\u{924}\u{947}b" },
    }, [_]usize{ 2, 4, 5 }) |case, count| {
        var to: dl.Builder = .init(allocator);
        defer to.deinit();
        var writer: Writer = .{ .to = &to, .scratch = arena.allocator(), .kept = arena.allocator(), .files = &files };
        var text: page_text.Drawn = try .writtenBothWays("a\u{915}\u{94D}\u{937}\u{93F}\u{924}\u{947}b", &style, 0, 0, false, arena.allocator());
        try writer.write(&text, &font, &style, &.{ .waits = case[0].ptr, .wait_count = @intCast(case[0].len) });
        var made = try to.finish(.{ .x = 1, .y = 1 });
        defer made.deinit();
        const list = &made.list;
        var seen: std.ArrayList(u8) = .empty;
        var shapes: usize = 0;
        for (list.tables.glyphs) |*run| {
            try seen.appendSlice(arena.allocator(), list.textOf(run.text));
            shapes += dl.some(list.tables.glyph_ids, run.glyphs).len;
        }
        try std.testing.expectEqualStrings(case[1], seen.items);
        try std.testing.expectEqual(count, shapes);
    }
}
