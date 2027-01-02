//! The fonts of the machine, for a character that neither the page's own fonts nor the built-in ones have (platform protocol `fallbackFont`; CSS Fonts 4 5.2 step 7; GitHub #2048): how wide it is in one.
//! Which font it is drawn in, text_writer.zig asks by the same question.
//!
//! A text is measured letter by letter, on any thread, and its font says so much the same thing each time: what was answered is kept in tables that are read without a lock, by 256 characters.
//!
//! An ideograph is an em wide in every font (`text_metrics.unitsPast`), so it needs no table, and the font may go by the language of its text, which the measure does not know.

const std = @import("std");
const math_letters = @import("math_letters.zig");
const glyphs = @import("glyphs");
const builtin = @import("builtin");
const emoji = @import("emoji.zig");
const font_advances = @import("font_advances.zig");
const platform = @import("platform");
const text_metrics = @import("text_metrics.zig");
const trims = @import("trims.zig");

const Face = text_metrics.Face;
const is_there = platform.capabilities.font_fallback != .unsupported;
/// (A test brings its own: `of_test`.)
const asks = is_there or builtin.is_test;

/// The answers for one kind of text, by the plane, the page and the character.
fn Table(comptime Answer: type) type {
    return struct {
        planes: [17]std.atomic.Value(?*Plane) = @splat(.init(null)),

        const Plane = [256]std.atomic.Value(?*Page);
        const Page = [256]std.atomic.Value(Answer);

        /// Nobody asked yet, and no font has it.
        const unasked = std.math.maxInt(Answer);
        const nobody = unasked - 1;

        /// Null without memory for the table.
        fn entryOf(self: *@This(), character: u21) ?*std.atomic.Value(Answer) {
            const plane = made(Plane, &self.planes[character >> 16], .init(null)) orelse return null;
            const page = made(Page, &plane[character >> 8 & 0xFF], .init(unasked)) orelse return null;
            return &page[character & 0xFF];
        }

        fn forget(self: *@This()) void {
            const allocator = std.heap.c_allocator;
            for (&self.planes) |*place| if (place.swap(null, .acquire)) |plane| {
                for (plane) |*page| if (page.load(.acquire)) |own| allocator.destroy(own);
                allocator.destroy(plane);
            };
        }
    };
}

/// How wide, in 1/2048 em; and which of `Machine.lines`.
const Widths = Table(u16);
const Whose = Table(u8);

/// All that is known of them.
const Machine = struct {
    /// What they answered: each entry is written once, by whoever asks first, with what anybody would write.
    tables: [pictures + 1]Widths = @splat(.{}),
    /// Whose lines a line with the character has room for, by the same kinds, and those fonts: each has its place for as long as the process runs.
    whose: [pictures + 1]Whose = @splat(.{}),
    lines: [Whose.nobody]std.atomic.Value(?*Lines) = @splat(.init(null)),
    line_count: usize = 0,
    /// How much wider the letters of Arabic, Syriac and N'Ko are where they are joined, by the kinds of `tables` and by `probes`: made once, by whoever meets one first.
    joins: [kinds][probes.len]std.atomic.Value(?*glyphs.joining.Widths) = @splat(@splat(.init(null))),
    /// Of what comes, and of a new place among `lines`.
    mutex: std.Io.Mutex = .init,
    /// The fonts that something was asked of beside how wide a letter is, open: there are as many as kinds of texts, and they stay as long as the process.
    fonts: std.ArrayList(*Shaped) = .empty,
    emoji: Joined = .empty,
    /// By the kinds of `tables` and the scripts of glyphs/syllables.zig, the one of them whose rules a word has.
    of_words: [kinds][glyphs.syllables.script_count]union(enum) { unasked, none, some: *Shaped } = @splat(@splat(.unasked)),
    /// By the kinds of `tables` and the language: of the font that has the marks of Chinese and Japanese, made once, by whoever meets one first.
    halves: [kinds][std.enums.values(platform.LayoutHan).len]std.atomic.Value(?*Halves) = @splat(@splat(.init(null))),
    /// A test's own fonts, while it runs.
    of_test: if (builtin.is_test) ?OfTest else void = if (builtin.is_test) null else {},

    const OfTest = struct { data: []const u8 = "", find: *const fn (data: []const u8, request: *const platform.FallbackRequest, out: *platform.FallbackFont) bool };
};

// process-wide: the fonts of the machine are the same for every page and thread, and so is what they say of a letter
var machine: Machine = .{};

/// How many kinds of texts there are (`kindOf`), and after them in `tables`: emoji, which look the same in every text.
const kinds = 8;
const pictures = kinds;

/// The emoji of several characters that somebody asked for, by a hash of those, and how wide the one letter for them is; -1 where there is none. Behind the lock.
const Joined = std.AutoHashMapUnmanaged(u64, i32);

/// A letter of each script that no font of it is without: which font has all of them.
const probes = [_]u21{ 0x628, 0x712, 0x7CC };

/// A font of the machine as far as a line is concerned: how high it is, and nothing of its letters.
const Lines = struct { key: u64, which: u32, face: Face };

/// The marks with an empty half that a font of the machine can take away, along a line and down one.
const Halves = [2][]const platform.FontHalf;

const Shaped = struct { key: u64, which: u32, font: glyphs.Font, forms: glyphs.joining.Forms, words: glyphs.words.Words = .{} };

/// How wide `character` is in the font of the machine that a text in `face`, a built-in one without it, has for it, in 1/2048 em; null where there is none.
pub fn unitsOf(face: *const Face, character: u21) ?u16 {
    if (!asks) return null;
    const table = &machine.tables[kindOf(face)];
    const entry = table.entryOf(character) orelse return ask(face, character);
    const known = entry.load(.monotonic);
    if (known == Widths.nobody) return null;
    if (known != Widths.unasked) return known;
    const found = ask(face, character);
    entry.store(found orelse Widths.nobody, .monotonic);
    return found;
}

noinline fn ask(face: *const Face, character: u21) ?u16 {
    var font: platform.FallbackFont = .{};
    if (!find(&requestOf(face, character), &font)) return null;
    return unitsIn(font.advance);
}

/// How wide `character`, an emoji, is as a picture in the font of the machine that has those; null where there is none.
pub noinline fn unitsOfPicture(character: u21) ?u16 {
    if (!asks) return null;
    const entry = machine.tables[pictures].entryOf(character) orelse return askPicture(character);
    const known = entry.load(.monotonic);
    if (known == Widths.nobody) return null;
    if (known != Widths.unasked) return known;
    const found = askPicture(character);
    entry.store(found orelse Widths.nobody, .monotonic);
    return found;
}

fn askPicture(character: u21) ?u16 {
    var font: platform.FallbackFont = .{};
    return if (find(&.{ .character = character, .in_colours = true }, &font)) unitsIn(font.advance) else null;
}

fn unitsIn(advance: f32) u16 {
    return @intFromFloat(std.math.clamp(@round(advance * text_metrics.units_per_em), 0, Widths.nobody - 1));
}

/// Whether a text in `face`, a built-in one, asks the machine for `character`.
pub fn isAskedFor(face: *const Face, character: u21) bool {
    if (!asks or character <= 0xFF or face.square) return false;
    if (emoji.isPictureAlone(character)) return true;
    if (math_letters.of(character)) |letter| if (letter.is_alike) return false;
    return !text_metrics.isZeroWidth(character) and font_advances.of(face.past, face.instead, character) == null;
}

/// The machine's fonts that `text`, in `face`, has letters of, each once, into `out`: a line with it is as high as theirs too where nothing says how high (`line-height: normal`; CSS 2 10.8.1).
/// (APPROXIMATION: the font that has a text's ideographs goes by its language, which nobody says here: they are as high as those of a text that has none.)
pub noinline fn othersIn(face: *const Face, text: []const u8, out: *[4]*const Face) []const *const Face {
    if (!asks) return &.{};
    var count: usize = 0;
    var at: usize = 0;
    while (at < text.len) {
        if (text[at] < 0x80) {
            at += 1;
            continue;
        }
        const character = text_metrics.decoded(text, &at);
        if (!isAskedFor(face, character)) continue;
        const its = linesOf(face, character) orelse continue;
        if (its.ascent <= face.ascent and its.descent <= face.descent and its.line_gap <= face.line_gap) continue;
        if (std.mem.indexOfScalar(*const Face, out[0..count], its) != null) continue;
        out[count] = its;
        count += 1;
        if (count == out.len) break;
    }
    return out[0..count];
}

/// The font of the machine that has `character` for a text in `face`; null where there is none.
pub fn linesOf(face: *const Face, character: u21) ?*const Face {
    const is_picture = emoji.isPictureAlone(character);
    // A font with one ideograph has those of its page, and one with one kana has all.
    const one: u21 = switch (character) {
        0x3040...0x30FF => 0x3042,
        // (The letters of Korean are in the fonts of its syllables.)
        0x3131...0x318E => 0xAC00,
        0x2E80...0x303F, 0x3100...0x3130, 0x318F...0xA4CF => 0x4E00,
        else => character,
    };
    const table = &machine.whose[if (is_picture) pictures else kindOf(face)];
    const entry = table.entryOf(one) orelse return null;
    var known = entry.load(.monotonic);
    if (known == Whose.unasked) {
        known = askWhose(if (is_picture) .{ .character = one, .in_colours = true } else requestOf(face, one));
        entry.store(known, .monotonic);
    }
    return if (known == Whose.nobody) null else &machine.lines[known].load(.acquire).?.face;
}

noinline fn askWhose(request: platform.FallbackRequest) u8 {
    var font: platform.FallbackFont = .{};
    if (!find(&request, &font)) return Whose.nobody;
    std.Io.Threaded.mutexLockUncancelable(&machine.mutex);
    defer std.Io.Threaded.mutexUnlock(&machine.mutex);
    for (machine.lines[0..machine.line_count], 0..) |*place, i| {
        const own = place.load(.monotonic).?;
        if (own.key == font.key and own.which == font.which) return @intCast(i);
    }
    // (No page has letters of more fonts than there are places.)
    if (machine.line_count == machine.lines.len) return Whose.nobody;
    const own = std.heap.c_allocator.create(Lines) catch return Whose.nobody;
    own.* = .{ .key = font.key, .which = font.which, .face = .ofLines(font.ascent, font.descent, font.line_gap) };
    machine.lines[machine.line_count].store(own, .release);
    machine.line_count += 1;
    return @intCast(machine.line_count - 1);
}

/// Which of the kinds of texts one in `face` is.
fn kindOf(face: *const Face) usize {
    return @as(usize, @intFromBool(face.is_fixed)) * 4 + @as(usize, @intFromBool(face.is_bold)) * 2 + @intFromBool(face.has_serifs);
}

/// How wide the one letter is that this font has for `all`, the characters of an emoji (emoji.zig); null where it has none for them.
pub noinline fn unitsOfEmoji(all: []const u21) ?u16 {
    if (!asks) return null;
    const key = std.hash.Wyhash.hash(all.len, std.mem.sliceAsBytes(all));
    std.Io.Threaded.mutexLockUncancelable(&machine.mutex);
    defer std.Io.Threaded.mutexUnlock(&machine.mutex);
    if (machine.emoji.get(key)) |known| return if (known < 0) null else @intCast(known);
    const found: ?u16 = found: {
        const its = opened(&.{ .character = all[0], .in_colours = true }) orelse break :found null;
        break :found unitsIn(its.font.advanceOf((emoji.glyphOf(&its.font, all) orelse break :found null).glyph));
    };
    // (A page may ask for as many as it likes.)
    if (machine.emoji.count() >= 16 * 1024) machine.emoji.clearRetainingCapacity();
    machine.emoji.put(std.heap.c_allocator, key, if (found) |units| units else -1) catch {};
    return found;
}

/// How much wider a text in `face` is for `after`, which is joined to `before` in it (glyphs/joining.zig `wider`), as the font of the machine has it that is for their script.
pub noinline fn joined(face: *const Face, is_joined: bool, before: u21, after: u21) i16 {
    if (!asks) return 0;
    const which: usize = switch (after) {
        0x700...0x74F => 1,
        0x7C0...0x7FF => 2,
        else => 0,
    };
    const place = &machine.joins[kindOf(face)][which];
    const widths = place.load(.acquire) orelse widths: {
        const allocator = std.heap.c_allocator;
        const own = allocator.create(glyphs.joining.Widths) catch return 0;
        own.* = if (shapedFor(face, probes[which])) |its| .of(Reader{ .font = &its.font }, &.of(Reader{ .font = &its.font }, &its.forms)) else .{};
        const other = place.cmpxchgStrong(null, own, .acq_rel, .acquire) orelse break :widths own;
        allocator.destroy(own);
        break :widths other.?;
    };
    return glyphs.joining.wider(&widths.letters, &widths.lam_alef, is_joined, before, after);
}

/// How wide each syllable of `characters`, a word of a script of India that begins with a letter of it, is in the font of the machine that a text in `face` has for that script (`syllables.letterOf`), into `each`, in
/// 1/2048 em: how many they are. 0 where there is none, or it has not got all of them, or no rules for them.
pub noinline fn syllables(face: *const Face, characters: []const u21, each: []i32) usize {
    if (!asks) return 0;
    std.Io.Threaded.mutexLockUncancelable(&machine.mutex);
    defer std.Io.Threaded.mutexUnlock(&machine.mutex);
    const script = glyphs.syllables.scriptOf(characters[0]) orelse return 0;
    const place = &machine.of_words[kindOf(face)][script];
    if (place.* == .unasked) place.* = if (opened(&requestOf(face, glyphs.syllables.letterOf(script)))) |its| .{ .some = its } else .none;
    const its = switch (place.*) {
        .unasked, .none => return 0,
        .some => |its| its,
    };
    const reader: glyphs.words.Reader = .{ .font = &its.font };
    for (characters) |character| if (reader.glyphOf(character) == 0 and !text_metrics.isIgnorable(character)) return 0;
    return its.words.widthsOf(std.heap.c_allocator, reader, @intFromFloat(its.font.units_per_em), characters, each);
}

const Reader = struct {
    font: *const glyphs.Font,

    pub fn glyphOf(self: Reader, character: u21) u16 {
        return self.font.glyphOf(character);
    }

    pub fn unitsOf(self: Reader, glyph: u16) i32 {
        return @intFromFloat(std.math.clamp(@round(self.font.advanceOf(glyph) * text_metrics.units_per_em), 0, 0xFFFF));
    }
};

/// What the font that a text in `face` has of the machine for its marks takes away of `character`; null for none.
pub noinline fn halfOf(face: *const Face, character: u21, on: trims.On) ?platform.FontHalf {
    if (!asks) return null;
    const place = &machine.halves[kindOf(face)][@backingInt(on.han)];
    const all = place.load(.acquire) orelse first: {
        const allocator = std.heap.c_allocator;
        const shaped = shapedIn(face, 0x300C, on.han.tag());
        const own = allocator.create(Halves) catch return null;
        own.* = if (shaped) |its| readHalves(allocator, &its.font) else @splat(&.{});
        if (place.cmpxchgStrong(null, own, .acq_rel, .acquire)) |other| {
            freeHalves(allocator, own);
            break :first other.?;
        }
        break :first own;
    };
    return if (platform.FontHalf.in(all[@intFromBool(on.down)], character)) |half| half.* else null;
}

fn readHalves(allocator: std.mem.Allocator, font: *const glyphs.Font) Halves {
    const none: []const u8 = &.{};
    var out: Halves = @splat(&.{});
    for (&out, [_]bool{ false, true }) |*own, down| {
        const found = glyphs.halves.of(allocator, .{ .gsub = font.table("GSUB") catch none, .gpos = font.table("GPOS") catch none, .gdef = font.table("GDEF") catch none }, &.{}, down, font) catch continue;
        defer allocator.free(found);
        const all = allocator.alloc(platform.FontHalf, found.len) catch continue;
        for (all, found) |*half, its| half.* = .{ .character = its.character, .moves = inEm(its.moves, font.units_per_em), .narrows = inEm(its.narrows, font.units_per_em) };
        own.* = all;
    }
    return out;
}

fn inEm(units: i32, units_per_em: f32) i16 {
    return std.math.lossyCast(i16, @as(f32, @floatFromInt(units)) * text_metrics.units_per_em / units_per_em);
}

fn freeHalves(allocator: std.mem.Allocator, own: *Halves) void {
    for (own) |all| allocator.free(all);
    allocator.destroy(own);
}

/// The font of the machine that has `character` for a text in `face`, open.
fn shapedFor(face: *const Face, character: u21) ?*const Shaped {
    return shapedIn(face, character, "");
}

fn shapedIn(face: *const Face, character: u21, language: []const u8) ?*const Shaped {
    std.Io.Threaded.mutexLockUncancelable(&machine.mutex);
    defer std.Io.Threaded.mutexUnlock(&machine.mutex);
    var request = requestOf(face, character);
    request.language = .from(language);
    return opened(&request);
}

/// The one for `request`. Under the lock.
fn opened(request: *const platform.FallbackRequest) ?*Shaped {
    var answer: platform.FallbackFont = .{};
    if (!find(request, &answer)) return null;
    for (machine.fonts.items) |own| if (own.key == answer.key and own.which == answer.which) return own;
    const allocator = std.heap.c_allocator;
    machine.fonts.ensureUnusedCapacity(allocator, 1) catch return null;
    const own = allocator.create(Shaped) catch return null;
    own.* = .{ .key = answer.key, .which = answer.which, .font = glyphs.Font.open(allocator, answer.data.slice(), answer.which, &.{}) catch {
        allocator.destroy(own);
        return null;
    }, .forms = .{} };
    own.forms = glyphs.joining.Forms.of(allocator, &own.font) catch .{};
    own.words.tables = .of(&own.font);
    machine.fonts.appendAssumeCapacity(own);
    return own;
}

/// The protocol's `fallbackFont`; false where the platform has not got it.
pub fn find(request: *const platform.FallbackRequest, out: *platform.FallbackFont) bool {
    if (builtin.is_test) if (machine.of_test) |own| return own.find(own.data, request, out);
    return if (is_there) platform.fallbackFont(request, out) else false;
}

/// What is asked for a character of a text in `face`.
pub fn requestOf(face: *const Face, character: u21) platform.FallbackRequest {
    return .{ .character = character, .weight = if (face.is_bold) 700 else 400, .has_serifs = face.has_serifs, .is_fixed = face.is_fixed };
}

/// What `place` points to, made by the first who asks. (It stays as long as the process.)
const Script = struct { first: u21, last: u21, name: []const u8 };

/// By which name somebody finds a font for a letter: Unicode's blocks, as many as a page is written in.
const scripts = [_]Script{
    .{ .first = 0x0530, .last = 0x058F, .name = "Armenian" },
    .{ .first = 0x0590, .last = 0x05FF, .name = "Hebrew" },
    .{ .first = 0x0600, .last = 0x06FF, .name = "Arabic" },
    .{ .first = 0x0700, .last = 0x074F, .name = "Syriac" },
    .{ .first = 0x0750, .last = 0x08FF, .name = "Arabic (extended)" },
    .{ .first = 0x0900, .last = 0x097F, .name = "Devanagari" },
    .{ .first = 0x0980, .last = 0x09FF, .name = "Bengali" },
    .{ .first = 0x0A00, .last = 0x0A7F, .name = "Gurmukhi" },
    .{ .first = 0x0A80, .last = 0x0AFF, .name = "Gujarati" },
    .{ .first = 0x0B00, .last = 0x0B7F, .name = "Odia" },
    .{ .first = 0x0B80, .last = 0x0BFF, .name = "Tamil" },
    .{ .first = 0x0C00, .last = 0x0C7F, .name = "Telugu" },
    .{ .first = 0x0C80, .last = 0x0CFF, .name = "Kannada" },
    .{ .first = 0x0D00, .last = 0x0D7F, .name = "Malayalam" },
    .{ .first = 0x0D80, .last = 0x0DFF, .name = "Sinhala" },
    .{ .first = 0x0E00, .last = 0x0E7F, .name = "Thai" },
    .{ .first = 0x0E80, .last = 0x0EFF, .name = "Lao" },
    .{ .first = 0x0F00, .last = 0x0FFF, .name = "Tibetan" },
    .{ .first = 0x1000, .last = 0x109F, .name = "Burmese" },
    .{ .first = 0x10A0, .last = 0x10FF, .name = "Georgian" },
    .{ .first = 0x1100, .last = 0x11FF, .name = "Korean" },
    .{ .first = 0x1200, .last = 0x139F, .name = "Ethiopic" },
    .{ .first = 0x13A0, .last = 0x13FF, .name = "Cherokee" },
    .{ .first = 0x1780, .last = 0x17FF, .name = "Khmer" },
    .{ .first = 0x1800, .last = 0x18AF, .name = "Mongolian" },
    .{ .first = 0x3000, .last = 0x30FF, .name = "Japanese" },
    .{ .first = 0x3100, .last = 0x312F, .name = "Bopomofo" },
    .{ .first = 0x3130, .last = 0x318F, .name = "Korean" },
    .{ .first = 0x31F0, .last = 0x31FF, .name = "Japanese" },
    .{ .first = 0x3200, .last = 0x9FFF, .name = "Chinese, Japanese and Korean ideographs" },
    .{ .first = 0xAC00, .last = 0xD7FF, .name = "Korean" },
    .{ .first = 0xF900, .last = 0xFAFF, .name = "Chinese, Japanese and Korean ideographs" },
    .{ .first = 0x1F000, .last = 0x1FFFF, .name = "emoji" },
    .{ .first = 0x20000, .last = 0x3FFFF, .name = "Chinese, Japanese and Korean ideographs" },
};

/// A name for the letters like `character`, and which one of so many it is; null for those that have none here.
fn scriptOf(character: u21) ?struct { u6, []const u8 } {
    for (&scripts) |*own| if (character >= own.first and character <= own.last) {
        // (Two blocks of one name are said once.)
        for (&scripts, 0..) |*other, i| if (std.mem.eql(u8, other.name, own.name)) return .{ @intCast(i), own.name };
    };
    return null;
}

/// `character` is a frame in a picture: says so once for each script (GitHub #2048), of which `told` has those that were named, so that whoever makes pictures in a container without a font knows what they lack.
pub noinline fn tellNone(told: *std.atomic.Value(u64), character: u21) void {
    if (builtin.is_test) return;
    const bit, const name = scriptOf(character) orelse .{ @as(u6, 63), "" };
    if (told.fetchOr(@as(u64, 1) << bit, .monotonic) & @as(u64, 1) << bit != 0) return;
    const log = std.log.scoped(.fonts);
    if (name.len != 0) return log.warn("no font has the letters of {s}: a picture has frames in their place", .{name});
    log.warn("no font has U+{X:0>4}: a picture has a frame in its place", .{character});
}

fn made(comptime T: type, place: *std.atomic.Value(?*T), empty: @typeInfo(T).array.child) ?*T {
    if (place.load(.acquire)) |known| return known;
    const allocator = std.heap.c_allocator;
    const own = allocator.create(T) catch return null;
    own.* = @splat(empty);
    const other = place.cmpxchgStrong(null, own, .acq_rel, .acquire) orelse return own;
    allocator.destroy(own);
    return other;
}

/// For a test with fonts of its own (`of_test`): nothing was asked. No other thread measures a text.
fn forget() void {
    const allocator = std.heap.c_allocator;
    for (&machine.tables) |*table| table.forget();
    for (&machine.whose) |*table| table.forget();
    for (&machine.lines) |*place| if (place.swap(null, .acquire)) |own| allocator.destroy(own);
    machine.line_count = 0;
    for (&machine.joins) |*of_kind| for (of_kind) |*place| if (place.swap(null, .acquire)) |own| allocator.destroy(own);
    for (machine.fonts.items) |own| {
        own.words.deinit(allocator);
        own.forms.deinit(allocator);
        own.font.deinit(allocator);
        allocator.destroy(own);
    }
    machine.fonts.clearAndFree(allocator);
    for (&machine.halves) |*of_kind| for (of_kind) |*place| if (place.swap(null, .acquire)) |own| freeHalves(allocator, own);
    machine.emoji.clearAndFree(allocator);
    machine.of_words = @splat(@splat(.unasked));
}

test "a character that no built-in font has is as wide as in the machine's font, bold and with feet as its text, and as it was where there is none" {
    const testing = std.testing;
    forget();
    defer forget();
    const Own = struct {
        var asked: std.atomic.Value(u32) = .init(0);

        fn font(_: []const u8, request: *const platform.FallbackRequest, out: *platform.FallbackFont) bool {
            _ = asked.fetchAdd(1, .monotonic);
            if (request.character < 0xE00 or request.character > 0xE7F) return false;
            out.* = .{ .advance = if (request.weight == 700) 0.75 else if (request.has_serifs) 0.625 else 0.5 };
            return true;
        }

        fn none(_: []const u8, _: *const platform.FallbackRequest, _: *platform.FallbackFont) bool {
            return false;
        }
    };
    const width = struct {
        fn of(style: *const platform.LayoutStyle, text: []const u8) f64 {
            return text_metrics.Font.of(style).width(text);
        }
    }.of;
    var style: platform.LayoutStyle = .{ .font_size = 16, .font_generic = .sans_serif };
    // Ko kai, and a letter of Devanagari's.
    const thai = "\u{E01}";
    // (The machine that runs this may have one.)
    machine.of_test = .{ .find = Own.none };
    defer machine.of_test = null;
    const before = width(&style, thai);
    const other = width(&style, "\u{915}");
    try testing.expect(before != 8);
    forget();
    machine.of_test = .{ .find = Own.font };
    try testing.expectEqual(8, width(&style, thai));
    try testing.expectEqual(other, width(&style, "\u{915}"));
    const asked = Own.asked.load(.monotonic);
    try testing.expectEqual(16, width(&style, thai ++ thai));
    try testing.expectEqual(other, width(&style, "\u{915}"));
    try testing.expectEqual(asked, Own.asked.load(.monotonic));
    // What a built-in font has is never asked for: the widths of a page in Latin letters are the same on every machine.
    _ = width(&style, "Quizdeltagerne spiste jordb\u{E6}r, \u{415}\u{449}\u{451} \u{3B1}\u{3B2}\u{3B3}: 12 \u{20AC} \u{2192} \u{2026}");
    try testing.expectEqual(asked, Own.asked.load(.monotonic));
    // A mark on a letter takes no room, whatever the font says.
    try testing.expectEqual(8, width(&style, thai ++ "\u{E34}"));
    style.font_generic = .serif;
    try testing.expectEqual(10, width(&style, thai));
    style.font_weight = 700;
    try testing.expectEqual(12, width(&style, thai));
    forget();
    machine.of_test = .{ .find = Own.none };
    style = .{ .font_size = 16, .font_generic = .sans_serif };
    try testing.expectEqual(before, width(&style, thai));
}

test "the letters of Korean are as wide as in the machine's font for them, by themselves as in a syllable, and as high, and an ideograph is an em wide" {
    const testing = std.testing;
    forget();
    defer forget();
    const Own = struct {
        fn font(_: []const u8, request: *const platform.FallbackRequest, out: *platform.FallbackFont) bool {
            const is_korean = request.character == 0xAC00 or request.character == 0xD55C or request.character == 0x3131;
            out.* = .{ .advance = if (is_korean) 0.875 else 0.75 };
            return true;
        }
    };
    machine.of_test = .{ .find = Own.font };
    defer machine.of_test = null;
    const style: platform.LayoutStyle = .{ .font_size = 16, .font_generic = .sans_serif };
    for ([_]struct { []const u8, f64 }{ .{ "\u{D55C}", 14 }, .{ "\u{3131}", 14 }, .{ "\u{6F22}", 16 }, .{ "\u{3042}", 16 }, .{ "\u{3001}", 16 }, .{ "\u{312D}", 16 } }) |row| {
        errdefer std.debug.print("{s}\n", .{row[0]});
        try testing.expectEqual(row[1], text_metrics.Font.of(&style).width(row[0]));
    }
}

/// For a test: `data` is the only font of the machine until `end`; one of emoji (glyphs/made_fonts.zig) for who asks for colours alone.
pub fn begin(data: []const u8) void {
    forget();
    machine.of_test = .{ .data = data, .find = struct {
        fn find(font: []const u8, request: *const platform.FallbackRequest, out: *platform.FallbackFont) bool {
            const facts = glyphs.facts.Facts.of(font, 0).?;
            const glyph = facts.characters.glyphOf(@intCast(request.character));
            const is_of_emoji = facts.characters.glyphOf(0x1F44D) != 0;
            if (glyph == 0 or is_of_emoji and !request.in_colours) return false;
            out.* = .{ .data = .from(font), .key = 1, .advance = facts.advanceOf(glyph) };
            return true;
        }
    }.find };
}

/// The same, with the answers of `find`.
pub fn beginWith(answer: *const fn (data: []const u8, request: *const platform.FallbackRequest, out: *platform.FallbackFont) bool) void {
    forget();
    machine.of_test = .{ .find = answer };
}

/// The same for a font that has emoji alone, whichever.
pub fn beginOfEmoji(data: []const u8) void {
    begin(data);
    machine.of_test.?.find = struct {
        fn find(font: []const u8, request: *const platform.FallbackRequest, out: *platform.FallbackFont) bool {
            const facts = glyphs.facts.Facts.of(font, 0).?;
            const glyph = facts.characters.glyphOf(@intCast(request.character));
            out.* = .{ .data = .from(font), .key = 1, .advance = facts.advanceOf(glyph) };
            return glyph != 0 and request.in_colours;
        }
    }.find;
}

pub fn end() void {
    machine.of_test = null;
    forget();
}

test "an emoji is as wide as the one letter that the machine's font has for all of its characters, and each of them by itself without such a letter" {
    const testing = std.testing;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const style: platform.LayoutStyle = .{ .font_size = 2048, .font_generic = .sans_serif };
    const width = struct {
        fn of(own: *const platform.LayoutStyle, text: []const u8) f64 {
            return text_metrics.Font.of(own).width(text);
        }
    }.of;
    const digit = width(&style, "1");
    const heart = width(&style, "\u{2764}");
    begin(try glyphs.made_fonts.emoji(arena.allocator(), &.{.{ "sbix", "" }}));
    defer end();
    for ([_]struct { []const u8, f64 }{
        .{ "\u{1F44D}", 1024 + 8 * 8 },
        .{ "\u{1F468}\u{200D}\u{1F469}", 1024 + 8 * 11 },
        .{ "\u{1F44D}\u{1F3FD}\u{1F44D}", 1024 + 8 * 12 + 1024 + 8 * 8 },
        .{ "\u{1F1E9}\u{1F1EA}", 1024 + 8 * 13 },
        .{ "1\u{FE0F}\u{20E3}", 1024 + 8 * 14 },
        // It has none for two women.
        .{ "\u{1F469}\u{200D}\u{1F469}", 2 * (1024 + 8 * 10) },
        // A woman, a man and a thumb are one, and the first two of them are not (GitHub #2087).
        .{ "\u{1F469}\u{200D}\u{1F468}", 1024 + 8 * 10 + 1024 + 8 * 9 },
        .{ "\u{1F469}\u{200D}\u{1F468}\u{200D}\u{1F44D}", 1024 + 8 * 15 },
        .{ "\u{1F469}\u{200D}\u{1F468}\u{200D}\u{1F44D}\u{1F44D}", 1024 + 8 * 15 + 1024 + 8 * 8 },
        // The longest that there is, from the left: a man with a woman, and one more woman; and a woman, and a man with a woman.
        .{ "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F469}", 1024 + 8 * 11 + 1024 + 8 * 10 },
        .{ "\u{1F469}\u{200D}\u{1F468}\u{200D}\u{1F469}", 1024 + 8 * 10 + 1024 + 8 * 11 },
        // A heart is a letter of the text, and a picture where the text says so; and a digit a digit.
        .{ "\u{2764}", heart },
        .{ "\u{2764}\u{FE0F}", 1024 + 8 * 4 },
        .{ "1", digit },
        .{ "a1", width(&style, "a") + digit },
    }) |row| {
        errdefer std.debug.print("{s}\n", .{row[0]});
        try testing.expectEqual(row[1], width(&style, row[0]));
    }
    // One spacing, behind all of it.
    var apart = style;
    apart.letter_spacing = 100;
    try testing.expectEqual(1024 + 8 * 11 + 100, width(&apart, "\u{1F468}\u{200D}\u{1F469}"));
    try testing.expectEqual(1024 + 8 * 15 + 100, width(&apart, "\u{1F469}\u{200D}\u{1F468}\u{200D}\u{1F44D}"));
    try testing.expectEqual(2 * (1024 + 100) + 8 * 21, width(&apart, "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F469}"));
}

test "a line with a letter that only the machine has is as high as its font too, where nothing says how high it is (CSS 2 10.8.1)" {
    const testing = std.testing;
    const page_fonts = @import("page_fonts.zig");
    forget();
    defer end();
    // At 100px: letters of Thai 150 over the baseline and 50 under it, ideographs 100 and 40, and Arabic lower than any built-in font.
    machine.of_test = .{ .find = struct {
        fn find(_: []const u8, request: *const platform.FallbackRequest, out: *platform.FallbackFont) bool {
            out.* = switch (request.character) {
                0xE00...0xE7F => .{ .key = 1, .advance = 0.5, .ascent = 1.5, .descent = 0.5 },
                0x4E00 => .{ .key = 2, .advance = 1, .ascent = 1, .descent = 0.4 },
                0x600...0x6FF => .{ .key = 3, .advance = 0.5, .ascent = 0.5, .descent = 0.1 },
                0x1F44D => .{ .key = 4, .advance = 1, .ascent = 1.2, .descent = 0.4 },
                else => return false,
            };
            return true;
        }
    }.find };
    var page = try @import("test_page.zig").Page.init("<div t=latin>abc</div><div t=thai>\u{E01}</div><div t=han>\u{6F22}\u{5B57}</div><div t=arabic>\u{645}</div><div t=nobody>\u{915}</div>" ++
        "<div t=emoji>\u{1F44D}</div><div t=mixed>abc \u{E01} \u{6F22}</div><div t=inner>abc <b t=b>\u{E01}</b></div><div t=said>\u{E01}</div><div t=own>ab \u{E01}</div>", "");
    defer page.deinit();
    var fonts: page_fonts.TestFonts = undefined;
    // (The page's own has all of ASCII, 100 over the baseline and 25 under it.)
    fonts.init(&.{.{ .units = 1000, .to = 0x7F }});
    defer fonts.deinit();
    for (page.names.items) |named| {
        const style = &page.tree.at(named.node).style;
        style.font_family_len = 0;
        style.font_generic = .sans_serif;
        style.font_size = 100;
        style.line_height = if (std.mem.eql(u8, named.name, "said")) .{ .kind = .number, .value = 1 } else .{};
        if (std.mem.eql(u8, named.name, "own")) style.fonts = &fonts.fonts;
    }
    const latin = (try page.rect(page.node("latin"))).height;
    for ([_]struct { []const u8, f64 }{
        .{ "thai", 200 },
        .{ "han", 140 },
        .{ "arabic", latin },
        .{ "nobody", latin },
        .{ "emoji", 160 },
        .{ "mixed", 200 },
        .{ "inner", 200 },
        .{ "said", 100 },
        .{ "own", 200 },
    }) |row| {
        errdefer std.debug.print("{s}\n", .{row[0]});
        try testing.expectApproxEqAbs(row[1], (try page.rect(page.node(row[0]))).height, 0.02);
    }
}

test "each script has a name of its own" {
    const testing = std.testing;
    try testing.expectEqualStrings("Thai", scriptOf(0xE01).?[1]);
    try testing.expectEqual(scriptOf(0x4E00).?[0], scriptOf(0x20000).?[0]);
    try testing.expectEqual(null, scriptOf('a'));
    try testing.expect(scripts.len < 63);
    for (scripts[1..], scripts[0 .. scripts.len - 1]) |*own, *before| try testing.expect(own.first > before.last and own.last >= own.first);
}

test "a text of one width asks for a font of one width, whose letters are as wide joined as by themselves" {
    const testing = std.testing;
    forget();
    defer end();
    machine.of_test = .{ .find = struct {
        fn find(_: []const u8, request: *const platform.FallbackRequest, out: *platform.FallbackFont) bool {
            const is_fixed = if (@hasField(platform.FallbackRequest, "is_fixed")) request.is_fixed else false;
            out.* = .{ .key = @as(u64, 1) + @intFromBool(is_fixed), .advance = if (is_fixed) 0.602 else 0.5 };
            return true;
        }
    }.find };
    const beh = "\u{628}";
    for ([_]struct { []const u8, f64 }{ .{ "monospace", 0.602 }, .{ "courier new", 0.602 }, .{ "arial", 0.5 }, .{ "times", 0.5 } }) |row| {
        var style: platform.LayoutStyle = .{ .font_size = 1000 };
        if (std.mem.eql(u8, row[0], "monospace")) style.font_generic = .monospace else {
            @memcpy(style.font_family[0..row[0].len], row[0]);
            style.font_family_len = @intCast(row[0].len);
        }
        errdefer std.debug.print("{s}\n", .{row[0]});
        for ([_]u16{ 400, 700 }) |weight| {
            style.font_weight = weight;
            try testing.expectApproxEqAbs(2 * 1000 * row[1], text_metrics.Font.of(&style).width(beh ++ beh), 0.5);
        }
    }
}

test "a word whose letters go by the rules of its script has the font of its own kind of text, whichever kind asked first" {
    const testing = std.testing;
    // Lao and Devanagari
    for ([_][2]u21{ .{ 0xE9E, 0xEB2 }, .{ 0x915, 0x93E } }) |word| for ([_][2][]const u8{ .{ "arial", "courier new" }, .{ "courier new", "arial" } }) |order| {
        forget();
        defer end();
        // How often one of each kind was asked for.
        var asked: [2]u8 = @splat(0);
        machine.of_test = .{ .data = &asked, .find = struct {
            fn find(data: []const u8, request: *const platform.FallbackRequest, _: *platform.FallbackFont) bool {
                const is_fixed = if (@hasField(platform.FallbackRequest, "is_fixed")) request.is_fixed else false;
                @constCast(data)[@intFromBool(is_fixed)] += 1;
                return false;
            }
        }.find };
        for (order) |name| {
            var style: platform.LayoutStyle = .{ .font_size = 1000 };
            @memcpy(style.font_family[0..name.len], name);
            style.font_family_len = @intCast(name.len);
            var each: [2]i32 = undefined;
            for (0..2) |_| try testing.expectEqual(0, syllables(text_metrics.Font.of(&style).face, &word, &each));
        }
        errdefer std.debug.print("U+{X}, {s} first\n", .{ word[0], order[0] });
        try testing.expectEqual([2]u8{ 1, 1 }, asked);
    };
}

test "letters that are joined over the end of a line are each as wide as they are seen (CSS Text 3 5.6)" {
    const testing = std.testing;
    const page_fonts = @import("page_fonts.zig");
    const beh = "\u{628}";
    var page = try @import("test_page.zig").Page.init("<div t=word style=\"width: 2200px\">" ++ beh ++ beh ++ beh ++ beh ++ "</div>", "");
    defer page.deinit();
    // A beh is 1,000 by itself, 600 where it begins a word, 900 in the middle and 1,200 at the end.
    var letters: [glyphs.joining.count][3]i16 = @splat(@splat(0));
    letters[0x28] = .{ -400, -300, 200 };
    var fonts: page_fonts.TestFonts = undefined;
    fonts.init(&.{.{ .units = 1000, .tops = &.{ 0, 0, 0, 0, 0, 0, 1 } }});
    defer fonts.deinit();
    fonts.advances[0].joins = .{ .letters = &letters };
    const node = page.node("word");
    const style = &page.tree.at(node).style;
    style.font_size = 2048;
    style.word_break = .break_all;
    style.fonts = &fonts.fonts;
    _ = try page.rect(node);
    const text: platform.LayoutNode = .{ .id = page.tree.at(node).children.items[0] };
    const lines = try page.layout.textRects(@import("test_tree.zig").TestTree.document, text, 0, 4 * beh.len, testing.allocator);
    defer testing.allocator.free(lines);
    try testing.expectEqual(2, lines.len);
    try testing.expectEqual([2]f64{ 600 + 900, 900 + 1200 }, .{ lines[0].width, lines[1].width });
    for ([_]f64{ 600, 900, 900, 1200 }, 0..) |wanted, i| {
        const own = try page.layout.textRects(@import("test_tree.zig").TestTree.document, text, i * beh.len, (i + 1) * beh.len, testing.allocator);
        defer testing.allocator.free(own);
        errdefer std.debug.print("letter {d}\n", .{i});
        try testing.expectEqual(1, own.len);
        try testing.expectEqual(wanted, own[0].width);
    }
}

test "a mark of a text in an installed font loses its empty half where the machine's font for the text's language says it has one, and nowhere else" {
    const testing = std.testing;
    forget();
    defer forget();
    const allocator = std.heap.c_allocator;
    // The font for Japanese says it of the two brackets, and that for Chinese of nothing.
    const halves = [_]platform.FontHalf{ .{ .character = 0x300C, .moves = -1024, .narrows = -1024 }, .{ .character = 0x300D, .moves = 0, .narrows = -1024 } };
    for (&machine.halves) |*of_kind| for (of_kind, std.enums.values(platform.LayoutHan)) |*place, han| {
        const own = try allocator.create(Halves);
        own.* = if (han == .japanese) .{ try allocator.dupe(platform.FontHalf, &halves), try allocator.dupe(platform.FontHalf, &halves) } else @splat(&.{});
        place.store(own, .release);
    };
    for ([_]struct { []const u8, []const f64 }{ .{ "ja", &.{ 100, 50, 100, 50, 100 } }, .{ "zh-Hans", &.{ 100, 100, 100, 100, 100 } }, .{ "en", &.{ 100, 100, 100, 100, 100 } } }) |row| {
        errdefer std.debug.print("{s}\n", .{row[0]});
        var page = try @import("test_page.zig").Page.init("<div t=word>\u{6F22}\u{300D}\u{300D}\u{300C}\u{6F22}</div>", "");
        defer page.deinit();
        const node = page.node("word");
        try page.tree.setAttribute(node, "lang", row[0]);
        const style = &page.tree.at(node).style;
        style.font_size, style.font_family_len, style.font_generic, style.fonts = .{ 100, 0, .sans_serif, null };
        style.text_wrap_mode = .nowrap;
        _ = try page.rect(node);
        const text: platform.LayoutNode = .{ .id = page.tree.at(node).children.items[0] };
        var all: f64 = 0;
        for (row[1], 0..) |wanted, i| {
            errdefer std.debug.print("letter {d}\n", .{i});
            const own = try page.layout.textRects(@import("test_tree.zig").TestTree.document, text, 3 * i, 3 * (i + 1), testing.allocator);
            defer testing.allocator.free(own);
            try testing.expectEqual(1, own.len);
            try testing.expectEqual(wanted, own[0].width);
            try testing.expectEqual(all, own[0].x - (try page.rect(node)).x);
            all += wanted;
        }
    }
}
