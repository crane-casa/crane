//! The fonts of the machine, for a character that neither the page's own fonts nor the built-in ones have (platform protocol `fallbackFont`; CSS Fonts 4 5.2 step 7; GitHub #2048): how wide it is in one.
//! Which font it is drawn in, text_writer.zig asks by the same question.
//!
//! A text is measured letter by letter, on any thread, and its font says so much the same thing each time: what was answered is kept in tables that are read without a lock, by 256 characters.
//!
//! An ideograph is an em wide in every font (`text_metrics.unitsPast`), so it needs no table, and the font may go by the language of its text, which the measure does not know.

const std = @import("std");
const glyphs = @import("glyphs");
const builtin = @import("builtin");
const platform = @import("platform");
const text_metrics = @import("text_metrics.zig");

const Face = text_metrics.Face;
const is_there = platform.capabilities.font_fallback != .unsupported;
/// (A test brings its own: `of_test`.)
const asks = is_there or builtin.is_test;

/// The answers for one kind of text: `rows[plane][page][character]`, in 1/2048 em.
const Table = struct {
    planes: [17]std.atomic.Value(?*Plane) = @splat(.init(null)),

    const Plane = [256]std.atomic.Value(?*Page);
    const Page = [256]std.atomic.Value(u16);

    /// Nobody asked yet, and no font has it.
    const unasked = 0xFFFF;
    const nobody = 0xFFFE;
};

// process-wide: what the machine's fonts answered, the same for every page and thread: each entry is written once, by whoever asks first, with what anybody would write
var tables: [4]Table = @splat(.{});

/// How much further a letter that is joined (glyphs/joining.zig) takes the line on than by itself, for being joined to the one behind it, and to the one before it; in 1/2048 em.
const Joined = packed struct(u32) {
    after: i16 = 0,
    before: i16 = 0,

    const unasked: u32 = 0x7FFF7FFF;
};

const Joins = [0x300]std.atomic.Value(u32);

// process-wide: the same of the letters U+0600 to U+08FF, by the kinds of `tables`
var joins: [4]std.atomic.Value(?*Joins) = @splat(.init(null));

// process-wide: the fonts that such letters were asked of, open, behind their lock: there are as many as kinds of texts, and they stay as long as the process
var shaped: struct { mutex: std.Io.Mutex = .init, fonts: std.ArrayList(*Shaped) = .empty } = .{};

const Shaped = struct { key: u64, which: u32, font: glyphs.Font, forms: glyphs.joining.Forms };

/// How wide `character` is in the font of the machine that a text in `face`, a built-in one without it, has for it, in 1/2048 em; null where there is none.
pub fn unitsOf(face: *const Face, character: u21) ?u16 {
    if (!asks) return null;
    const table = &tables[@as(usize, @intFromBool(face.is_bold)) * 2 + @intFromBool(face.has_serifs)];
    const entry = entryOf(table, character) orelse return ask(face, character);
    const known = entry.load(.monotonic);
    if (known == Table.nobody) return null;
    if (known != Table.unasked) return known;
    const found = ask(face, character);
    entry.store(found orelse Table.nobody, .monotonic);
    return found;
}

noinline fn ask(face: *const Face, character: u21) ?u16 {
    var font: platform.FallbackFont = .{};
    if (!find(&requestOf(face, character), &font)) return null;
    return @intFromFloat(std.math.clamp(@round(font.advance * text_metrics.units_per_em), 0, Table.nobody - 1));
}

/// By how much two letters that are beside one another in a text in `face`, `before` and `after`, are wider together than by themselves, for they are joined: 0 where they are not, or no font of the
/// machine has them. (Each letter has its part of it from either side, for a letter alone does not know both: one that is joined on both is as wide as its shape to a few units of the font. Where the
/// letters are drawn, each is where the one before it ends: text_writer.zig `placeRow`.)
pub noinline fn joined(face: *const Face, before: u21, after: u21) i16 {
    if (!asks or !glyphs.joining.isJoining(before) or !glyphs.joining.joins(before, after)) return 0;
    if (before == lam) if (alefs(after)) if (togetherIn(face, before, after)) |apart| return apart;
    return partOf(face, before).after +| partOf(face, after).before;
}

const lam = 0x644;

fn alefs(character: u21) bool {
    return switch (character) {
        0x622, 0x623, 0x625, 0x627, 0x671...0x673, 0x675 => true,
        else => false,
    };
}

fn partOf(face: *const Face, character: u21) Joined {
    const table = made(Joins, &joins[@as(usize, @intFromBool(face.is_bold)) * 2 + @intFromBool(face.has_serifs)], .init(Joined.unasked)) orelse return .{};
    const entry = &table[character - 0x600];
    const known = entry.load(.monotonic);
    if (known != Joined.unasked) return @bitCast(known);
    const found = askJoined(face, character) orelse Joined{};
    entry.store(@bitCast(found), .monotonic);
    return found;
}

fn askJoined(face: *const Face, character: u21) ?Joined {
    const its = shapedFor(face, character) orelse return null;
    const glyph = its.font.glyphOf(character);
    var wide: [4]f32 = undefined;
    for (&wide, std.enums.values(glyphs.joining.Form)) |*own, form| own.* = its.font.advanceOf(its.forms.shaped(glyph, form)) * @as(f32, text_metrics.units_per_em);
    const isolated, const final, const initial, const medial = wide;
    // (One that is joined to the one before it alone has no shape in the middle.)
    const to_after = glyphs.joining.joins(character, tatweel);
    const to_before = glyphs.joining.joins(tatweel, character);
    const both = to_after and to_before;
    return .{
        .after = if (!to_after) 0 else units(if (both) (initial - isolated + medial - final) / 2 else initial - isolated),
        .before = if (!to_before) 0 else units(if (both) (final - isolated + medial - initial) / 2 else final - isolated),
    };
}

/// It joins on both sides, and looks no other way.
const tatweel = 0x640;

fn units(length: f32) i16 {
    return @intFromFloat(std.math.clamp(@round(length), -16000, 16000));
}

/// A lam and an alef are one letter in every font of Arabic: how much wider that is than the two.
fn togetherIn(face: *const Face, before: u21, after: u21) ?i16 {
    const its = shapedFor(face, before) orelse return null;
    const pair = [2]u16{ its.font.glyphOf(before), its.font.glyphOf(after) };
    const one = its.forms.together(&.{ its.forms.shaped(pair[0], .initial), its.forms.shaped(pair[1], .final) }) orelse return null;
    return units((its.font.advanceOf(one.glyph) - its.font.advanceOf(pair[0]) - its.font.advanceOf(pair[1])) * @as(f32, text_metrics.units_per_em));
}

/// The font of the machine that has `character` for a text in `face`, open.
fn shapedFor(face: *const Face, character: u21) ?*const Shaped {
    var answer: platform.FallbackFont = .{};
    if (!find(&requestOf(face, character), &answer)) return null;
    std.Io.Threaded.mutexLockUncancelable(&shaped.mutex);
    defer std.Io.Threaded.mutexUnlock(&shaped.mutex);
    for (shaped.fonts.items) |own| if (own.key == answer.key and own.which == answer.which) return own;
    const allocator = std.heap.c_allocator;
    shaped.fonts.ensureUnusedCapacity(allocator, 1) catch return null;
    const own = allocator.create(Shaped) catch return null;
    own.* = .{ .key = answer.key, .which = answer.which, .font = glyphs.Font.open(allocator, answer.data.slice(), answer.which, &.{}) catch {
        allocator.destroy(own);
        return null;
    }, .forms = .{} };
    own.forms = glyphs.joining.Forms.of(allocator, &own.font) catch .{};
    shaped.fonts.appendAssumeCapacity(own);
    return own;
}

/// The protocol's `fallbackFont`; false where the platform has not got it.
pub fn find(request: *const platform.FallbackRequest, out: *platform.FallbackFont) bool {
    if (builtin.is_test) if (of_test) |own| return own(request, out);
    return if (is_there) platform.fallbackFont(request, out) else false;
}

// process-wide: a test build's own fonts of the machine, null but while that test runs; no other build has it
var of_test: ?*const fn (request: *const platform.FallbackRequest, out: *platform.FallbackFont) bool = null;

/// What is asked for a character of a text in `face`.
pub fn requestOf(face: *const Face, character: u21) platform.FallbackRequest {
    return .{ .character = character, .weight = if (face.is_bold) 700 else 400, .has_serifs = face.has_serifs };
}

/// Null without memory for the table.
fn entryOf(table: *Table, character: u21) ?*std.atomic.Value(u16) {
    const plane = made(Table.Plane, &table.planes[character >> 16], .init(null)) orelse return null;
    const page = made(Table.Page, &plane[character >> 8 & 0xFF], .init(Table.unasked)) orelse return null;
    return &page[character & 0xFF];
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

// process-wide: the scripts that somebody was told of, for a line of text on standard error for each picture is one too many
var told: std.atomic.Value(u64) = .init(0);

/// `character` is a frame in a picture: says so once for each script (GitHub #2048), so that whoever makes pictures in a container without a font knows what they lack.
pub noinline fn tellNone(character: u21) void {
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
    for (&tables) |*table| for (&table.planes) |*place| if (place.swap(null, .acquire)) |plane| {
        for (plane) |*page| if (page.load(.acquire)) |own| allocator.destroy(own);
        allocator.destroy(plane);
    };
    for (&joins) |*place| if (place.swap(null, .acquire)) |own| allocator.destroy(own);
    for (shaped.fonts.items) |own| {
        own.forms.deinit(allocator);
        own.font.deinit(allocator);
        allocator.destroy(own);
    }
    shaped.fonts.clearAndFree(allocator);
}

test "a character that no built-in font has is as wide as in the machine's font, bold and with feet as its text, and as it was where there is none" {
    const testing = std.testing;
    forget();
    defer forget();
    const Own = struct {
        var asked: std.atomic.Value(u32) = .init(0);

        fn font(request: *const platform.FallbackRequest, out: *platform.FallbackFont) bool {
            _ = asked.fetchAdd(1, .monotonic);
            if (request.character < 0xE00 or request.character > 0xE7F) return false;
            out.* = .{ .advance = if (request.weight == 700) 0.75 else if (request.has_serifs) 0.625 else 0.5 };
            return true;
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
    const before = width(&style, thai);
    const other = width(&style, "\u{915}");
    try testing.expect(before != 8);
    forget();
    of_test = Own.font;
    defer of_test = null;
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
    of_test = null;
    style = .{ .font_size = 16, .font_generic = .sans_serif };
    try testing.expectEqual(before, width(&style, thai));
}

test "each script has a name of its own" {
    const testing = std.testing;
    try testing.expectEqualStrings("Thai", scriptOf(0xE01).?[1]);
    try testing.expectEqual(scriptOf(0x4E00).?[0], scriptOf(0x20000).?[0]);
    try testing.expectEqual(null, scriptOf('a'));
    try testing.expect(scripts.len < 63);
    for (scripts[1..], scripts[0 .. scripts.len - 1]) |*own, *before| try testing.expect(own.first > before.last and own.last >= own.first);
}
