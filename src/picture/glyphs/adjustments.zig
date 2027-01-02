//! How far a feature that a style asks for moves a letter by itself, and how much wider it makes it (`GPOS`, lookup type 1; OpenType 1.9.1, "Single adjustment positioning subtable"): "palt", by which a bracket of
//! Japanese takes half an em, "halt", "cpsp". What stands between two letters is kit/sfnt/pairs.zig's, and a mark's place marks.zig's.
//!
//! What a text is measured with (kit/sfnt/letters.zig) and where its letters are drawn (html_layout/text_writer.zig) are asked of the same.

const std = @import("std");
const bytes = @import("bytes.zig");
const rules = @import("rules.zig");
const Feature = @import("substitutes.zig").Feature;
const isOff = @import("substitutes.zig").isOff;
const languageIn = @import("substitutes.zig").languageIn;
const goDown = @import("substitutes.zig").goDown;
const Ligatures = @import("ligatures.zig").Ligatures;
const Moved = @import("marks.zig").Moved;
const Allocator = std.mem.Allocator;
const u16At = bytes.u16At;
const testing = std.testing;

pub const Adjustments = struct {
    /// `GPOS` and `GDEF`, borrowed.
    gpos: []const u8 = &.{},
    gdef: []const u8 = &.{},
    /// Those of type 1, by their numbers.
    lookups: []const u16 = &.{},

    const most = 64;
    /// A font may have them for one script and not for another, and a letter that one of them moves is of that script: of each the lookups are read.
    const scripts = [_]*const [4]u8{ "latn", "hani", "kana" };

    /// In the font's units, to the right and up; `advance`: how much wider it is, and `down` the same on a line that goes down (where less is less than nothing too).
    pub const Move = struct { x: i32 = 0, y: i32 = 0, advance: i32 = 0, down: i32 = 0 };

    /// None of a font that says of them what cannot be. `asked`: what a style says; without a word of it nothing is read.
    pub fn of(allocator: Allocator, gpos: []const u8, gdef: []const u8, asked: []const Feature) Allocator.Error!Adjustments {
        var numbers: [most]u16 = undefined;
        const count = lookupsOf(gpos, asked, &numbers) catch return .{};
        if (count == 0) return .{};
        return .{ .gpos = gpos, .gdef = gdef, .lookups = try allocator.dupe(u16, numbers[0..count]) };
    }

    pub fn deinit(self: *Adjustments, allocator: Allocator) void {
        allocator.free(self.lookups);
        self.* = undefined;
    }

    fn lookupsOf(gpos: []const u8, asked: []const Feature, out: *[most]u16) bytes.Error!usize {
        var count: usize = 0;
        for (asked) |*feature| {
            if (feature.value == 0 or isOff(asked, &feature.tag) or goDown(asked) and isAlongLines(&feature.tag)) continue;
            const features = try bytes.from(gpos, try u16At(gpos, 6));
            for (scripts) |script| {
                const language = try Ligatures.languageFor(gpos, script, languageIn(asked)) orelse continue;
                for (0..try u16At(language, 4)) |i| {
                    const record = try bytes.some(features, 2 + 6 * @as(usize, try u16At(language, 6 + 2 * i)), 6);
                    if (!std.mem.eql(u8, record[0..4], &feature.tag)) continue;
                    const its = try bytes.from(features, try u16At(record, 4));
                    for (0..try u16At(its, 2)) |j| {
                        const number = try u16At(its, 4 + 2 * j);
                        if (std.mem.indexOfScalar(u16, out[0..count], number) != null or !try isOfOne(gpos, number)) continue;
                        if (count == most) return error.BadFont;
                        var at = count;
                        while (at != 0 and out[at - 1] > number) : (at -= 1) out[at] = out[at - 1];
                        out[at] = number;
                        count += 1;
                    }
                }
            }
        }
        return count;
    }

    /// Whether it is for letters that stand beside one another, and another feature does the same for those that stand below one another ("vhal", "vpal").
    fn isAlongLines(name: *const [4]u8) bool {
        return std.mem.eql(u8, name, "halt") or std.mem.eql(u8, name, "palt");
    }

    /// Whether lookup `number` moves letters one by one: it is of type 1, or of type 9 with such behind it.
    fn isOfOne(gpos: []const u8, number: u16) bytes.Error!bool {
        const list = try bytes.from(gpos, try u16At(gpos, 8));
        if (number >= try u16At(list, 0)) return error.BadFont;
        const lookup = try bytes.from(list, try u16At(list, 2 + 2 * @as(usize, number)));
        const kind = try u16At(lookup, 0);
        if (kind != 9 or try u16At(lookup, 4) == 0) return kind == 1;
        return try u16At(lookup, @as(usize, try u16At(lookup, 6)) + 2) == 1;
    }

    /// What they make of `glyph`. `moved`: where a variable font stands.
    pub fn moveOf(self: *const Adjustments, glyph: u16, moved: ?*const Moved) Move {
        if (self.lookups.len == 0) return .{};
        const own: rules.Rules = .{ .table = self.gpos, .classes = .{ .gdef = self.gdef }, .kind = .places, .moved = moved };
        var buffer: rules.Buffer = .{};
        buffer.append(.{ .glyph = glyph });
        own.classes.tell(&buffer.items[0]);
        for (self.lookups) |number| own.apply(.{ .number = number, .mask = rules.everywhere, .past_joiners = true }, &buffer);
        const item = &buffer.items[0];
        return .{ .x = item.x, .y = item.y, .advance = item.advance, .down = item.down };
    }
};

test "a feature that is asked for moves its letters, each by its lookups in their order, and one that is off none" {
    var room: std.heap.ArenaAllocator = .init(testing.allocator);
    defer room.deinit();
    var gpos: @import("made_fonts.zig").Bytes = .{ .arena = room.allocator() };
    // Where the scripts are, the features and the lookups.
    try gpos.int(u16, &.{ 1, 0, 10, 32, 60 });
    // Kana, with two features.
    try gpos.int(u16, &.{1});
    try gpos.put("kana");
    try gpos.int(u16, &.{ 8, 4, 0, 0, 0xFFFF, 2, 0, 1 });
    try testing.expectEqual(32, gpos.all.items.len);
    try gpos.int(u16, &.{2});
    try gpos.put("halt");
    try gpos.int(u16, &.{14});
    try gpos.put("palt");
    try gpos.int(u16, &.{ 20, 0, 1, 1, 0, 2, 0, 2 });
    // Lookup 0 moves the letters 5 and 6, each by its own; 1, behind an extension, both alike; and 2 is one of pairs.
    try testing.expectEqual(60, gpos.all.items.len);
    try gpos.int(u16, &.{ 3, 8, 40, 74 });
    try gpos.int(u16, &.{ 1, 0, 1, 8, 2, 16, 5, 2 });
    try gpos.int(i16, &.{ -100, -500, -20, -40 });
    try gpos.int(u16, &.{ 1, 2, 5, 6 });
    try testing.expectEqual(60 + 40, gpos.all.items.len);
    try gpos.int(u16, &.{ 9, 0, 1, 8, 1, 1 });
    try gpos.int(u32, &.{8});
    try gpos.int(u16, &.{ 1, 10, 5 });
    try gpos.int(i16, &.{ 7, -3 });
    try gpos.int(u16, &.{ 1, 2, 5, 6 });
    try testing.expectEqual(60 + 74, gpos.all.items.len);
    try gpos.int(u16, &.{ 2, 0, 0 });
    const all = gpos.all.items;
    const halt: Feature = .{ .tag = "halt".*, .value = 1 };
    const palt: Feature = .{ .tag = "palt".*, .value = 1 };
    const Row = struct { []const Feature, u16, Adjustments.Move };
    for ([_]Row{
        .{ &.{}, 5, .{} },
        .{ &.{palt}, 5, .{ .x = -100, .advance = -500 } },
        .{ &.{palt}, 6, .{ .x = -20, .advance = -40 } },
        .{ &.{palt}, 7, .{} },
        .{ &.{halt}, 6, .{ .x = 7, .advance = -3 } },
        .{ &.{ palt, halt }, 6, .{ .x = -13, .advance = -43 } },
        .{ &.{ palt, .{ .tag = "palt".*, .value = 0 } }, 5, .{} },
    }) |row| {
        const own: Adjustments = try .of(room.allocator(), all, &.{}, row[0]);
        try testing.expectEqual(row[2], own.moveOf(row[1], null));
    }
    // However it is cut off, it ends.
    for (0..all.len) |end| {
        const own: Adjustments = try .of(room.allocator(), all[0..end], &.{}, &.{ palt, halt });
        _ = own.moveOf(5, null);
    }
}
