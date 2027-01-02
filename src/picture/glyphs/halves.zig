//! The marks of Chinese and Japanese of which one half is empty, and how a font takes that half away (`GPOS` `halt`, `vhal` on a line that goes down): what `text-spacing-trim` is made of (CSS Text 4, 8.5: "The UA
//! may use the OpenType `halt` and `vhal` features if implemented by a font").
//!
//! The font says too which half it is, by how far it moves the mark: a bracket that opens to where the line begins by all that it is narrower, one that closes not at all, and a dot in the middle by half of it. So a
//! colon and a full stop are what they are in the font's letters for the text's language ("The UA may rely on ... font information to determine this categorization", 8.5.2).

const std = @import("std");
const Adjustments = @import("adjustments.zig").Adjustments;
const Substitutes = @import("substitutes.zig").Substitutes;
const Feature = @import("substitutes.zig").Feature;
const isOff = @import("substitutes.zig").isOff;
const Allocator = std.mem.Allocator;

/// Full-width opening, closing and middle dot punctuation, colons and dots (8.5.2). (But for U+00B7, which Latin letters have too: it is one for the mark beside it, and as wide as it is.)
const ranges = [_][2]u16{
    .{ 0x2018, 0x2019 }, .{ 0x201C, 0x201D }, .{ 0x2027, 0x2027 }, .{ 0x3001, 0x3002 }, .{ 0x3008, 0x3011 }, .{ 0x3014, 0x301B }, .{ 0x301D, 0x301F }, .{ 0x30FB, 0x30FB },
    .{ 0xFF08, 0xFF09 }, .{ 0xFF0C, 0xFF0C }, .{ 0xFF0E, 0xFF0E }, .{ 0xFF1A, 0xFF1B }, .{ 0xFF3B, 0xFF3B }, .{ 0xFF3D, 0xFF3D }, .{ 0xFF5B, 0xFF5B }, .{ 0xFF5D, 0xFF5D },
    .{ 0xFF5F, 0xFF60 },
};

/// One of them in a font, in its units.
pub const Half = struct {
    character: u16,
    /// How far it is moved towards the end of its line (less than nothing: to the beginning), and how much wider it is then (less than nothing).
    moves: i32,
    narrows: i32,
};

/// Those of a font, along its lines or down them, by their characters; the caller frees them. None where it says nothing of it, and none where a style says itself how wide these marks are (`asked`): with a feature
/// of its own for that they are no full-width ones any more.
///
/// `reader.glyphOf(character)`: 0 for one that the font has not got.
pub fn of(allocator: Allocator, tables: struct { gsub: []const u8, gpos: []const u8, gdef: []const u8 }, asked: []const Feature, goes_down: bool, reader: anytype) Allocator.Error![]Half {
    const given: []const *const [4]u8 = if (goes_down) &.{ "vhal", "vpal", "pwid", "hwid" } else &.{ "halt", "palt", "pwid", "hwid" };
    for (given) |name| for (asked) |*feature| {
        if (std.mem.eql(u8, &feature.tag, name) and !isOff(asked, name)) return &.{};
    };
    var own: Adjustments = try .of(allocator, tables.gpos, tables.gdef, &.{.{ .tag = given[0].*, .value = 1 }});
    defer own.deinit(allocator);
    if (own.lookups.len == 0) return &.{};
    var standing: Substitutes = if (goes_down) Substitutes.standingIn(allocator, tables.gsub, asked) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.BadFont => .{},
    } else .{};
    defer standing.deinit(allocator);
    var all: std.ArrayList(Half) = .empty;
    errdefer all.deinit(allocator);
    for (ranges) |range| for (range[0]..@as(usize, range[1]) + 1) |character| {
        const glyph = reader.glyphOf(@as(u21, @intCast(character)));
        if (glyph == 0) continue;
        const move = own.moveOf(standing.instead(glyph), null);
        const moves, const narrows = if (goes_down) .{ -move.y, move.down } else .{ move.x, move.advance };
        if (narrows < 0) try all.append(allocator, .{ .character = @intCast(character), .moves = moves, .narrows = narrows });
    };
    return all.toOwnedSlice(allocator);
}

/// Whether `character` is a mark that may have an empty half: one of `ranges`.
pub fn mayBe(character: u21) bool {
    return switch (character) {
        0x2018, 0x2019, 0x201C, 0x201D, 0x2027, 0x3001, 0x3002, 0x3008...0x3011, 0x3014...0x301B, 0x301D...0x301F, 0x30FB => true,
        0xFF08, 0xFF09, 0xFF0C, 0xFF0E, 0xFF1A, 0xFF1B, 0xFF3B, 0xFF3D, 0xFF5B, 0xFF5D, 0xFF5F, 0xFF60 => true,
        else => false,
    };
}

test "the marks with an empty half are in their order, and no letter is one" {
    for (ranges[1..], ranges[0 .. ranges.len - 1]) |range, before| try std.testing.expect(range[0] > before[1] and range[1] >= range[0]);
    for (0..0x11000) |character| try std.testing.expectEqual(for (ranges) |range| {
        if (character >= range[0] and character <= range[1]) break true;
    } else false, mayBe(@intCast(character)));
    for ([_]u21{ 'a', '(', 0x3000, 0x3012, 0x3042, 0x6C34, 0xFF01, 0x1F600 }) |character| try std.testing.expect(!mayBe(character));
}
