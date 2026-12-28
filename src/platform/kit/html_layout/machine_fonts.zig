//! The fonts of the machine, for a character that neither the page's own fonts nor the built-in ones have (platform protocol `fallbackFont`; CSS Fonts 4 5.2 step 7; GitHub #2048): how wide it is in one.
//! Which font it is drawn in, text_writer.zig asks by the same question.
//!
//! A text is measured letter by letter, on any thread, and its font says so much the same thing each time: what was answered is kept in tables that are read without a lock, by 256 characters.
//!
//! An ideograph is an em wide in every font (`text_metrics.unitsPast`), so it needs no table, and the font may go by the language of its text, which the measure does not know.

const std = @import("std");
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
    // A mark on a letter takes no room, whatever the font says; and what a built-in font has is its own.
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
