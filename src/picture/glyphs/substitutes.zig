//! The letters that a style's features have in the place of others (`GSUB`, lookup types 1 and 3): kit/sfnt/substitutes.zig says of which, and has their widths; here it is which are drawn.

const std = @import("std");
const bytes = @import("bytes.zig");
const Ligatures = @import("ligatures.zig").Ligatures;
const Allocator = std.mem.Allocator;
const Error = bytes.Error || Allocator.Error;
const u16At = bytes.u16At;
const u32At = bytes.u32At;

/// 0: off. 1: on, or the first of several forms, and so on.
pub const Feature = struct { tag: [4]u8, value: u32 };

/// What a text has without asking, as kit/sfnt/substitutes.zig has it.
pub const by_themselves = [_]Feature{
    .{ .tag = "ccmp".*, .value = 1 }, .{ .tag = "locl".*, .value = 1 }, .{ .tag = "rlig".*, .value = 1 }, .{ .tag = "rclt".*, .value = 1 },
    .{ .tag = "liga".*, .value = 1 }, .{ .tag = "clig".*, .value = 1 }, .{ .tag = "calt".*, .value = 1 }, .{ .tag = "kern".*, .value = 1 },
    .{ .tag = "mark".*, .value = 1 }, .{ .tag = "mkmk".*, .value = 1 },
};
const most_features = 64;

/// Whether the last word of `features` on `tag` is no.
pub fn isOff(features: []const Feature, tag: *const [4]u8) bool {
    var i = features.len;
    while (i != 0) {
        i -= 1;
        if (std.mem.eql(u8, &features[i].tag, tag)) return features[i].value == 0;
    }
    return false;
}

/// The language whose rules a text has, by its tag, where `features` say one: kit/sfnt reads the widths by the same (platform.FontFeature.of_language).
pub fn languageIn(features: []const Feature) ?[4]u8 {
    for (features) |*feature| if (std.mem.eql(u8, &feature.tag, &.{ 0, 0, 0, 0 })) return std.mem.toBytes(std.mem.nativeToBig(u32, feature.value));
    return null;
}

/// Whether `features` are those of a text on lines that go down (platform.FontFeature.of_line_down).
pub fn goDown(features: []const Feature) bool {
    for (features) |*feature| if (std.mem.eql(u8, &feature.tag, &.{ 0, 0, 0, 1 })) return true;
    return false;
}

pub const Substitutes = struct {
    /// Of all lookups, in the order that they are applied in.
    subtables: []const Subtable = &.{},

    const Subtable = struct { lookup: u16, data: []const u8, alternate: u32 };
    const most = 256;

    pub fn of(allocator: Allocator, gsub: []const u8, said: []const Feature) Error!Substitutes {
        var both: [by_themselves.len + most_features]Feature = undefined;
        @memcpy(both[0..by_themselves.len], &by_themselves);
        const said_count = @min(said.len, most_features);
        @memcpy(both[by_themselves.len..][0..said_count], said[0..said_count]);
        return ofAll(allocator, gsub, both[0 .. by_themselves.len + said_count], "latn");
    }

    /// Those that a letter has on a line that goes down where it stands upright (`vert`), by the rules for the language that `asked` says, if it says one: for traditional Chinese a colon stands as it does along a
    /// line, and for Japanese it lies.
    pub fn standingIn(allocator: Allocator, gsub: []const u8, asked: []const Feature) Error!Substitutes {
        const its = languageIn(asked) orelse return ofFeature(allocator, gsub, "vert");
        return ofAll(allocator, gsub, &.{ .{ .tag = "vert".*, .value = 1 }, .{ .tag = @splat(0), .value = std.mem.readInt(u32, &its, .big) } }, "latn");
    }

    /// Those of the one feature `tag`.
    pub fn ofFeature(allocator: Allocator, gsub: []const u8, tag: *const [4]u8) Error!Substitutes {
        return ofScript(allocator, gsub, tag, "latn");
    }

    /// ... for the letters of `script`.
    pub fn ofScript(allocator: Allocator, gsub: []const u8, tag: *const [4]u8, script: *const [4]u8) Error!Substitutes {
        return ofAll(allocator, gsub, &.{.{ .tag = tag.*, .value = 1 }}, script);
    }

    fn ofAll(allocator: Allocator, gsub: []const u8, features: []const Feature, script: *const [4]u8) Error!Substitutes {
        const Asked = struct { lookup: u16, value: u32 };
        var asked: [most]Asked = undefined;
        var count: usize = 0;
        const its_language = languageIn(features);
        const records = try bytes.from(gsub, try u16At(gsub, 6));
        for (features, 0..) |*feature, k| {
            const is_last = for (features[k + 1 ..]) |*later| {
                if (std.mem.eql(u8, &later.tag, &feature.tag)) break false;
            } else true;
            if (!is_last or feature.value == 0) continue;
            // (A letter of Cyrillic has the form that Serbian has for it, which Latin's rules know nothing of.)
            const is_by_language = its_language != null and std.mem.eql(u8, &feature.tag, "locl");
            for ([_]*const [4]u8{ script, "cyrl", "grek" }, 0..) |of_script, nth| {
                if (nth != 0 and !is_by_language) break;
                const language = try Ligatures.languageFor(gsub, of_script, its_language) orelse continue;
                for (0..@as(usize, try u16At(language, 4)) + 1) |i| {
                    const which = if (i == 0) try u16At(language, 2) else try u16At(language, 4 + 2 * i);
                    if (which == 0xFFFF) continue;
                    const record = try bytes.some(records, 2 + 6 * @as(usize, which), 6);
                    if (!std.mem.eql(u8, record[0..4], &feature.tag)) continue;
                    const its = try bytes.from(records, try u16At(record, 4));
                    for (0..try u16At(its, 2)) |j| {
                        const number = try u16At(its, 4 + 2 * j);
                        const known = for (asked[0..count]) |one| {
                            if (one.lookup == number) break true;
                        } else false;
                        if (known) continue;
                        if (count == most) return error.BadFont;
                        var at = count;
                        while (at != 0 and asked[at - 1].lookup > number) : (at -= 1) asked[at] = asked[at - 1];
                        asked[at] = .{ .lookup = number, .value = feature.value };
                        count += 1;
                    }
                }
            }
        }
        var all: std.ArrayList(Subtable) = .empty;
        errdefer all.deinit(allocator);
        const list = try bytes.from(gsub, try u16At(gsub, 8));
        for (asked[0..count]) |one| {
            const lookup = try bytes.from(list, try u16At(list, 2 + 2 * @as(usize, one.lookup)));
            const kind = try u16At(lookup, 0);
            for (0..try u16At(lookup, 4)) |i| {
                var data = try bytes.from(lookup, try u16At(lookup, 6 + 2 * i));
                var own = kind;
                if (kind == 7) {
                    own = try u16At(data, 2);
                    data = try bytes.from(data, try u32At(data, 4));
                }
                if (own != 1 and own != 3) continue;
                if (all.items.len == most) return error.BadFont;
                try all.append(allocator, .{ .lookup = one.lookup, .data = data, .alternate = if (own == 3) one.value else 0 });
            }
        }
        return .{ .subtables = try all.toOwnedSlice(allocator) };
    }

    pub fn deinit(self: *Substitutes, allocator: Allocator) void {
        allocator.free(self.subtables);
        self.* = undefined;
    }

    /// The letter in the place of `letter`.
    pub fn instead(self: *const Substitutes, letter: u16) u16 {
        var now = letter;
        var done: ?u16 = null;
        for (self.subtables) |*subtable| {
            // The first subtable of a lookup that is for a letter counts.
            if (done == subtable.lookup) continue;
            const other = (inSubtable(subtable, now) catch null) orelse continue;
            now = other;
            done = subtable.lookup;
        }
        return now;
    }

    fn inSubtable(subtable: *const Subtable, letter: u16) bytes.Error!?u16 {
        const data = subtable.data;
        const place = try Ligatures.covered(try bytes.from(data, try u16At(data, 2)), letter) orelse return null;
        if (subtable.alternate == 0) {
            if (try u16At(data, 0) == 1) return letter +% try u16At(data, 4);
            return if (place < try u16At(data, 4)) try u16At(data, 6 + 2 * place) else null;
        }
        if (place >= try u16At(data, 4)) return null;
        const set = try bytes.from(data, try u16At(data, 6 + 2 * place));
        return if (subtable.alternate <= try u16At(set, 0)) try u16At(set, 2 * @as(usize, subtable.alternate)) else null;
    }
};
