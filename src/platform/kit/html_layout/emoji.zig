//! Emoji (UTS #51): one letter that is several characters - a family, a flag, a hand of some colour -, and which of its two looks a character has that has both, a letter of a text or a picture in
//! colours. A font has such a letter as a ligature of what it has for the characters (`GSUB` `ccmp`; OpenType 1.9.1).

const std = @import("std");
const glyphs = @import("glyphs");
const invariant = @import("invariant");
const hot = invariant.hot;
const platform = @import("platform");
const line_break_classes = @import("line_break_classes.zig");

const Emojis = platform.LayoutStyle.Emojis;

/// How a text says of the character before it which of its looks that has (Unicode's variation selectors 15 and 16).
pub const as_text = 0xFE0E;
pub const as_picture = 0xFE0F;

pub fn isSelector(cp: u21) bool {
    return cp == as_text or cp == as_picture;
}

const joiner = 0x200D;
pub const key_cap = 0x20E3;

/// The characters of an emoji as they come, the first one with them.
pub const Sequence = struct {
    /// (Unicode's own have ten at the most.)
    pub const most = 16;

    all: [most]u21 = @splat(0),
    count: u8 = 0,

    /// Whether `cp` goes on with the emoji that is here, or where none is with that which `before` begins (0: nothing is before it).
    pub fn takes(self: *Sequence, before: u21, cp: u21) bool {
        if (self.count == 0) {
            if (before == 0) return false;
            self.all[0] = before;
        }
        const count = @max(self.count, 1);
        if (count == most) return false;
        const first = self.all[0];
        const last = self.all[count - 1];
        const goes_on = switch (cp) {
            as_text, as_picture => isPicture(last) or isKey(last) or last == 0xA9 or last == 0xAE or (last >= 0x203C and last <= 0x2139),
            joiner => last != joiner and (isPicture(last) or (last == as_picture and !isKey(first))),
            key_cap => isKey(first) and (count == 1 or (count == 2 and last == as_picture)),
            // "emoji flag sequence: a sequence of two Regional Indicator characters" (1.4.5).
            0x1F1E6...0x1F1FF => count == 1 and isRegion(first),
            // A skin tone, behind who may have one.
            0x1F3FB...0x1F3FF => last == joiner or mayHaveTone(last) or (last == as_picture and count >= 2 and mayHaveTone(self.all[count - 2])),
            // The flags of parts of a country, whose letters nobody sees.
            0xE0020...0xE007F => first == 0x1F3F4 and last != 0xE007F and last != joiner,
            else => last == joiner and isPicture(cp),
        };
        if (!goes_on) return false;
        self.all[count] = cp;
        self.count = count + 1;
        return true;
    }

    pub fn slice(self: *const Sequence) []const u21 {
        return self.all[0..self.count];
    }
};

/// Whether `cp` may go on with an emoji, whatever is before it. (A text's measure asks this of each character that is no letter of Latin.)
pub fn mayGoOn(cp: u21) callconv(hot) bool {
    return cp == joiner or cp == key_cap or (cp >= as_text and (cp <= as_picture or cp >= 0x1F1E6));
}

/// Whether `cp` is shown as a letter or as a picture, whichever is asked for. (Of those that are letters of Latin 1, the digits, "#", "*", U+00A9 and U+00AE, a selector behind them alone says so: APPROXIMATION. By CSS Fonts 4, and in
/// Chrome 160, `font-variant-emoji: emoji` makes a picture of each digit of a text. And of the signs that a font for emoji has not got, nothing comes of it.)
pub fn hasTwoLooks(cp: u21) bool {
    return isPicture(cp) or (cp >= 0x203C and cp <= 0x2139 and cp != key_cap) or switch (cp) {
        0x3030, 0x303D, 0x3297, 0x3299 => true,
        else => false,
    };
}

/// The characters `all` of an emoji, or a single one, as if the text had the selector that `emojis` stands for (CSS Fonts 4 6.12: "as if each code point contributing to an emoji presentation sequence was
/// followed by U+FE0E", or U+FE0F). One that the text says itself stays. In `room`, where they are more than before.
pub fn said(emojis: Emojis, all: []const u21, room: *[3]u21) []const u21 {
    if (emojis == .normal or all.len > 2) return all;
    const is_key = all.len == 2 and all[1] == key_cap;
    if (!is_key and (all.len != 1 or !hasTwoLooks(all[0]))) return all;
    const as_it_is: u21 = if (!is_key and isPictureAlone(all[0])) as_picture else as_text;
    room.* = .{ all[0], switch (emojis) {
        .normal => invariant.fail(@src(), "asked of `normal`, which was answered above"),
        .text => as_text,
        .emoji => as_picture,
        .unicode => as_it_is,
    }, key_cap };
    return room[0 .. all.len + 1];
}

/// Unicode's Extended_Pictographic beside the few signs that are in no emoji of several, and the skin tones.
pub fn isPicture(cp: u21) bool {
    return (cp >= 0x2190 and cp < 0x2C00) or (cp >= 0x1F000 and cp < 0x20000 and !isRegion(cp));
}

pub fn isRegion(cp: u21) bool {
    return cp >= 0x1F1E6 and cp <= 0x1F1FF;
}

pub fn isKey(cp: u21) bool {
    return cp >= '0' and cp <= '9' or cp == '#' or cp == '*';
}

fn mayHaveTone(cp: u21) bool {
    const class = line_break_classes.of(cp).class;
    return class == .eb or class == .pl;
}

/// Whether `cp` by itself is a picture in colours: "Emoji_Presentation ... characters that should appear with an emoji presentation, rather than a text presentation, by default" (1.4.1).
pub fn isPictureAlone(cp: u21) bool {
    return cp >= 0x231A and (cp <= 0x2B55 or cp >= 0x1F004) and line_break_classes.of(cp).picture;
}

/// Whether the characters of `all` are seen in colours together.
pub fn isInColours(all: []const u21) bool {
    if (all.len == 1) return isPictureAlone(all[0]);
    return all[1] != as_text;
}

/// How a font shows an emoji: by one letter, or by two halves of a picture, the right one of which stands on the left one as a mark does, `x` and `y` of the font's units from it. (The couples of macOS's own font.) Both together are as wide as the left one.
pub const Shown = struct { glyph: u16, other: ?struct { glyph: u16, x: f32, y: f32 } = null };

/// What `font` has for all of these together; null where it has nothing.
pub fn glyphOf(font: *const glyphs.Font, all: []const u21) ?Shown {
    // (A font may have a letter for the selector and join that too, or none.)
    if (joined(font, all, true) orelse joined(font, all, false)) |glyph| return .{ .glyph = glyph };
    return joinedByApple(font, all);
}

fn joinedByApple(font: *const glyphs.Font, all: []const u21) ?Shown {
    var room: [Sequence.most]u16 = undefined;
    for (all, room[0..all.len]) |cp, *glyph| glyph.* = font.glyphOf(cp);
    const count = font.shownAs(room[0..all.len]);
    if (count == 0 or count > 2 or room[0] == 0) return null;
    if (count == 1) return .{ .glyph = room[0] };
    const place = glyphs.marks.placeOf(font.table("GPOS") catch return null, room[0], room[1], .letter, null) orelse return null;
    return .{ .glyph = room[0], .other = .{ .glyph = room[1], .x = place[0], .y = place[1] } };
}

fn joined(font: *const glyphs.Font, all: []const u21, with_selectors: bool) ?u16 {
    var room: [Sequence.most]u16 = undefined;
    var count: usize = 0;
    for (all) |cp| {
        const glyph = font.glyphOf(cp);
        if (cp == as_picture or cp == as_text) {
            if (!with_selectors) continue;
            if (glyph == 0) return null;
        } else if (glyph == 0) return null;
        room[count] = glyph;
        count += 1;
    }
    // Some join by twos: a hand with its colour, and that with what it does.
    while (count > 1) {
        for (0..count - 1) |i| {
            const one = font.ligatureOf(room[i..count]) orelse continue;
            room[i] = one.glyph;
            std.mem.copyForwards(u16, room[i + 1 ..], room[i + one.count .. count]);
            count -= one.count - 1;
            break;
        } else return null;
    }
    return if (count == 1) room[0] else null;
}

test "the characters of an emoji go on with it, and no others" {
    const testing = std.testing;
    const Case = struct { []const u8, []const usize };
    // How many characters each letter of the text has.
    for ([_]Case{
        .{ "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}a", &.{ 5, 1 } },
        .{ "\u{1F1E9}\u{1F1EA}\u{1F1EB}\u{1F1F7}\u{1F1E9}", &.{ 2, 2, 1 } },
        .{ "\u{1F44D}\u{1F3FD}\u{1F44D}", &.{ 2, 1 } },
        .{ "\u{2764}\u{FE0F}\u{200D}\u{1F525}", &.{4} },
        .{ "1\u{FE0F}\u{20E3}2\u{20E3}3", &.{ 3, 2, 1 } },
        .{ "\u{1F3F4}\u{E0067}\u{E0062}\u{E0073}\u{E0063}\u{E0074}\u{E007F}\u{1F3F4}", &.{ 7, 1 } },
        .{ "\u{1F575}\u{1F3FB}\u{200D}\u{2640}\u{FE0F}", &.{5} },
        // A joiner between letters is none of an emoji's, nor is a skin tone behind one.
        .{ "a\u{200D}b", &.{ 1, 1, 1 } },
        .{ "a\u{1F3FB}", &.{ 1, 1 } },
    }) |case| {
        errdefer std.debug.print("{s}\n", .{case[0]});
        var sequence: Sequence = .{};
        var before: u21 = 0;
        var counts: std.ArrayList(usize) = .empty;
        defer counts.deinit(testing.allocator);
        // utf-8: a literal of this test
        var it = std.unicode.Utf8View.initUnchecked(case[0]).iterator();
        while (it.nextCodepoint()) |cp| {
            if (sequence.takes(before, cp)) {
                counts.items[counts.items.len - 1] += 1;
                continue;
            }
            sequence.count = 0;
            before = cp;
            try counts.append(testing.allocator, 1);
        }
        try testing.expectEqualSlices(usize, case[1], counts.items);
    }
    var room: [3]u21 = undefined;
    try testing.expectEqualSlices(u21, &.{ 0x2139, as_picture }, said(.emoji, &.{0x2139}, &room));
    try testing.expectEqualSlices(u21, &.{ 0x2139, as_text }, said(.unicode, &.{0x2139}, &room));
    try testing.expectEqualSlices(u21, &.{ 0x1FAE8, as_picture }, said(.unicode, &.{0x1FAE8}, &room));
    try testing.expectEqualSlices(u21, &.{ '3', as_picture, key_cap }, said(.emoji, &.{ '3', key_cap }, &room));
    try testing.expectEqualSlices(u21, &.{ '3', as_text, key_cap }, said(.unicode, &.{ '3', key_cap }, &room));
    // The frame around a key is no emoji by itself ("Emoji_Component"): behind a digit that is to be text nothing is in colours.
    try testing.expect(!hasTwoLooks(key_cap) and hasTwoLooks(0x2122));
    // What the text says itself, a letter that is no emoji, and one of several characters.
    for ([_][]const u21{ &.{ '5', as_text, key_cap }, &.{ 0x2764, as_text }, &.{'3'}, &.{'a'}, &.{ 0x1F44D, 0x1F3FD } }) |all| try testing.expectEqualSlices(u21, all, said(.emoji, all, &room));
    try testing.expectEqualSlices(u21, &.{0x2139}, said(.normal, &.{0x2139}, &room));
    for ([_]u21{ 0x1F600, 0x1F44D, 0x231A, 0x26A1 }) |cp| try testing.expect(isPictureAlone(cp));
    for ([_]u21{ 0x2764, 0x263A, '1', 0xA9, 0x4E00, 0x1F3F5 }) |cp| try testing.expect(!isPictureAlone(cp));
}
