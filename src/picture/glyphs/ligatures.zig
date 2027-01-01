//! One letter for several: "fi", and in a font of symbols "arrow_forward" (`GSUB`, lookup type 4; OpenType 1.9.1). Read are the features that a text has without asking,
//! `rlig`, `liga` and `clig` (CSS Fonts 4 7.1), of the script that kit/sfnt/ligatures.zig reads the widths of, so that what is drawn is what was measured.

const std = @import("std");
const bytes = @import("bytes.zig");
const Allocator = std.mem.Allocator;
const Error = bytes.Error || Allocator.Error;
const u16At = bytes.u16At;
const u32At = bytes.u32At;
const Feature = @import("substitutes.zig").Feature;
const isOff = @import("substitutes.zig").isOff;
const languageIn = @import("substitutes.zig").languageIn;

pub const Ligature = struct { glyph: u16, count: usize };

pub const Ligatures = struct {
    /// Those of type 4 of the lookups, in the order that they are applied in.
    subtables: []const []const u8 = &.{},

    /// (No text font has more than ten.)
    const most = 256;

    /// `asked`: the features that a style says something of (substitutes.zig).
    pub fn of(allocator: Allocator, gsub: []const u8, asked: []const Feature) Error!Ligatures {
        return ofScript(allocator, gsub, asked, "latn");
    }

    pub fn ofScript(allocator: Allocator, gsub: []const u8, asked: []const Feature, script: *const [4]u8) Error!Ligatures {
        var lookups: [most]u16 = undefined;
        var count: usize = 0;
        const language = try languageFor(gsub, script, languageIn(asked)) orelse return .{};
        const features = try bytes.from(gsub, try u16At(gsub, 6));
        for (0..@as(usize, try u16At(language, 4)) + 1) |i| {
            // The one that a language cannot do without, and then the others.
            const which = if (i == 0) try u16At(language, 2) else try u16At(language, 4 + 2 * i);
            if (which == 0xFFFF) continue;
            const record = try bytes.some(features, 2 + 6 * @as(usize, which), 6);
            const name = record[0..4];
            const is_plain = std.mem.eql(u8, name, "liga") or std.mem.eql(u8, name, "clig");
            const is_ours = std.mem.eql(u8, name, "rlig") or (is_plain and !isOff(asked, name)) or for (asked) |*feature| {
                if (std.mem.eql(u8, &feature.tag, name)) break feature.value != 0 and !isOff(asked, name);
            } else false;
            if (!is_ours) continue;
            const its = try bytes.from(features, try u16At(record, 4));
            for (0..try u16At(its, 2)) |j| {
                const number = try u16At(its, 4 + 2 * j);
                if (std.mem.indexOfScalar(u16, lookups[0..count], number) != null) continue;
                if (count == most) return error.BadFont;
                // (They are applied by their numbers, whichever feature each is of.)
                var at = count;
                while (at != 0 and lookups[at - 1] > number) : (at -= 1) lookups[at] = lookups[at - 1];
                lookups[at] = number;
                count += 1;
            }
        }
        var all: std.ArrayList([]const u8) = .empty;
        errdefer all.deinit(allocator);
        const list = try bytes.from(gsub, try u16At(gsub, 8));
        for (lookups[0..count]) |number| {
            const lookup = try bytes.from(list, try u16At(list, 2 + 2 * @as(usize, number)));
            const kind = try u16At(lookup, 0);
            for (0..try u16At(lookup, 4)) |i| {
                var data = try bytes.from(lookup, try u16At(lookup, 6 + 2 * i));
                var own = kind;
                // (Type 7 says no more than where the subtable is: farther away than 16 bits say.)
                if (kind == 7) {
                    own = try u16At(data, 2);
                    data = try bytes.from(data, try u32At(data, 4));
                }
                if (own != 4) continue;
                if (all.items.len == most) return error.BadFont;
                try all.append(allocator, data);
            }
        }
        return .{ .subtables = try all.toOwnedSlice(allocator) };
    }

    pub fn deinit(self: *Ligatures, allocator: Allocator) void {
        allocator.free(self.subtables);
        self.* = undefined;
    }

    /// The script's own, or what the font has for every one.
    pub fn languageOf(gsub: []const u8, wanted: *const [4]u8) bytes.Error!?[]const u8 {
        return languageFor(gsub, wanted, null);
    }

    /// ... for a text in `its`, a language by its tag, where the script has rules of their own for that, and those for any else.
    pub fn languageFor(gsub: []const u8, wanted: *const [4]u8, its: ?[4]u8) bytes.Error!?[]const u8 {
        const scripts = try bytes.from(gsub, try u16At(gsub, 4));
        var own: ?usize = null;
        var other: ?usize = null;
        for (0..try u16At(scripts, 0)) |i| {
            const record = try bytes.some(scripts, 2 + 6 * i, 6);
            const at = try u16At(record, 4);
            if (std.mem.eql(u8, record[0..4], wanted)) own = at;
            if (std.mem.eql(u8, record[0..4], "DFLT") or (other == null and std.mem.eql(u8, record[0..4], "dflt"))) other = at;
        }
        const script = try bytes.from(scripts, own orelse other orelse return null);
        var at = try u16At(script, 0);
        if (its) |*language| for (0..try u16At(script, 2)) |i| {
            const record = try bytes.some(script, 4 + 6 * i, 6);
            if (std.mem.eql(u8, record[0..4], language)) at = try u16At(record, 4);
        };
        return if (at == 0) null else try bytes.from(script, at);
    }

    pub fn hasScript(gsub: []const u8, wanted: *const [4]u8) bytes.Error!bool {
        const scripts = try bytes.from(gsub, try u16At(gsub, 4));
        for (0..try u16At(scripts, 0)) |i| if (std.mem.eql(u8, (try bytes.some(scripts, 2 + 6 * i, 6))[0..4], wanted)) return true;
        return false;
    }

    /// Whether a text may have one for `letter` and what is behind it.
    pub fn mayBegin(self: *const Ligatures, letter: u16) bool {
        for (self.subtables) |data| {
            const table = bytes.from(data, u16At(data, 2) catch continue) catch continue;
            if ((covered(table, letter) catch null) != null) return true;
        }
        return false;
    }

    /// What the text that begins with `letters` has for the first of them and those behind it.
    pub fn begins(self: *const Ligatures, letters: []const u16) ?Ligature {
        if (letters.len < 2) return null;
        for (self.subtables) |data| if (inSubtable(data, letters) catch null) |found| return found;
        return null;
    }

    fn inSubtable(data: []const u8, letters: []const u16) bytes.Error!?Ligature {
        const place = try covered(try bytes.from(data, try u16At(data, 2)), letters[0]) orelse return null;
        if (place >= try u16At(data, 4)) return null;
        const set = try bytes.from(data, try u16At(data, 6 + 2 * place));
        for (0..try u16At(set, 0)) |i| {
            const ligature = try bytes.from(set, try u16At(set, 2 + 2 * i));
            const count: usize = try u16At(ligature, 2);
            if (count < 2 or count > letters.len) continue;
            const others = try bytes.some(ligature, 4, 2 * (count - 1));
            const is_it = for (letters[1..count], 0..) |letter, k| {
                if (letter != try u16At(others, 2 * k)) break false;
            } else true;
            if (is_it) return .{ .glyph = try u16At(ligature, 0), .count = count };
        }
        return null;
    }

    /// The place of a letter in a coverage table.
    pub fn covered(table: []const u8, letter: u16) bytes.Error!?usize {
        const is_runs = switch (try u16At(table, 0)) {
            1 => false,
            2 => true,
            else => return error.BadFont,
        };
        const size: usize = if (is_runs) 6 else 2;
        var least: usize = 0;
        var most_: usize = try u16At(table, 2);
        while (least < most_) {
            const middle = (least + most_) / 2;
            if (try u16At(table, 4 + size * middle + (size / 3)) < letter) least = middle + 1 else most_ = middle;
        }
        if (least == try u16At(table, 2)) return null;
        const first = try u16At(table, 4 + size * least);
        if (!is_runs) return if (first == letter) least else null;
        return if (first > letter) null else @as(usize, try u16At(table, 8 + size * least)) + letter - first;
    }
};

test "a script's rules for a language are that one's, and those for any where it has none" {
    // `latn` with the feature 0 for any language and none for Turkish.
    const words = [_]u16{ 1, 0, 10, 42, 42, 1, 'l' << 8 | 'a', 't' << 8 | 'n', 8, 10, 1, 'T' << 8 | 'R', 'K' << 8 | ' ', 18, 0, 0xFFFF, 1, 0, 0, 0xFFFF, 0 };
    var gsub: [2 * words.len]u8 = undefined;
    for (words, 0..) |word, i| std.mem.writeInt(u16, gsub[2 * i ..][0..2], word, .big);
    for ([_]struct { ?[4]u8, u16 }{ .{ null, 1 }, .{ "TRK ".*, 0 }, .{ "SRB ".*, 1 } }) |row| {
        const language = (try Ligatures.languageFor(&gsub, "latn", row[0])).?;
        try std.testing.expectEqual(row[1], try u16At(language, 4));
    }
    try std.testing.expectEqual(null, try Ligatures.languageFor(&gsub, "cyrl", "TRK ".*));
    const features = [_]Feature{ .{ .tag = "smcp".*, .value = 1 }, .{ .tag = @splat(0), .value = std.mem.readInt(u32, "TRK ", .big) } };
    try std.testing.expectEqualStrings("TRK ", &languageIn(&features).?);
    try std.testing.expectEqual(null, languageIn(features[0..1]));
}
