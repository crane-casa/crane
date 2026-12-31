//! Thai, Lao, Khmer, Burmese and the scripts that are written like them have no spaces between their words, and a line ends between two words all the same (GitHub #2239): "the user agent must additionally
//! analyze the content of a run of such characters to detect word boundaries and treat each boundary as a soft wrap opportunity" (CSS Text 4 6.1.1.1, "Lexical Word Breaking"; UAX #14, LB1, class SA).
//!
//! Which words a language has the page's source knows (LayoutSource.wordsIn). Of one that nobody has words of, a line ends between any two letters: "it must assume a soft wrap opportunity between pairs of
//! typographic letter units in that writing system" (6.1.1.3, "Fallback Breaking"). Chrome 160 and Firefox 162 end no line there.
//!
//! The ranges are those of class SA in https://www.unicode.org/Public/18.0.0/ucd/LineBreak.txt (SHA256 ae8cf1970c73f3f1a12d77852df96c4b2b1723ca8b388e36bb5739250c6849de), with the code points between them that
//! are no characters. Copyright (c) 2026 Unicode, Inc. Unicode and the Unicode Logo are registered trademarks of Unicode, Inc. in the U.S. and other countries. For terms of use and license, see
//! https://www.unicode.org/terms_of_use.html

const std = @import("std");
const hot = @import("invariant").hot;
const classes = @import("line_break_classes.zig");
const text_metrics = @import("text_metrics.zig");
const Rules = @import("line_breaks.zig").Rules;
const Reader = @import("source.zig").Reader;
const Allocator = std.mem.Allocator;

pub const Script = enum { thai, lao, burmese, khmer, other };

/// Whether `cp` may be of one of them: nearly no letter that is asked about is.
pub fn mayBe(cp: u21) callconv(hot) bool {
    return cp >= 0xE01 and (cp < 0x1AAE or cp >= 0xA9E0 and cp < 0xAAE0 or cp >= 0x11700 and cp < 0x11747);
}

pub fn scriptOf(cp: u21) ?Script {
    return switch (cp) {
        0xE01...0xE3A, 0xE40...0xE4E => .thai,
        0xE81...0xEBD, 0xEC0...0xECE, 0xEDC...0xEDF => .lao,
        0x1000...0x103F, 0x1050...0x108F, 0x109A...0x109F, 0xA9E0...0xA9EF, 0xA9FA...0xA9FE, 0xAA60...0xAA7F => .burmese,
        0x1780...0x17D3, 0x17D7, 0x17DC...0x17DD => .khmer,
        // Tai Le, New Tai Lue, Tai Tham, Tai Viet and Ahom.
        0x1950...0x1974, 0x1980...0x19C9, 0x19DE...0x19DF, 0x1A20...0x1A7C, 0x1AA0...0x1AAD, 0xAA80...0xAAC2, 0xAADB...0xAADF, 0x11700...0x1172B, 0x1173A...0x1173B, 0x1173F...0x11746 => .other,
        else => null,
    };
}

/// The words of the run of such letters that a text is read through now.
pub const Words = struct {
    /// Where one begins that another is right before, in bytes of the text, going up; and which of them comes next.
    begins: std.ArrayList(u32) = .empty,
    next: usize = 0,
    /// The run, in the text.
    from: usize = 0,
    end: usize = 0,
    script: Script = .other,
    /// Somebody knows the words of its language.
    is_known: bool = false,
    /// The last word of a run that goes to the end of its text: what comes next in another element may go on with it, for a word goes through elements (CSS Text 3 5.5). (APPROXIMATION: the end of an
    /// element's text is parted before the next one is seen: a word that is another one by what follows it there is not found again.)
    tail: [96]u8 = undefined,
    tail_len: usize = 0,

    /// Another text is read from now on.
    pub fn begin(self: *Words) void {
        self.from = 0;
        self.end = 0;
    }

    /// All `len` bytes of it are read.
    pub fn finish(self: *Words, len: usize) void {
        if (self.end != len) self.tail_len = 0;
    }

    /// Whether a word begins with the letter at `at` of `text`, which is of `script`, and another is right before it. `before`: the letter before that, in another element too.
    /// Not under what has a line end between any two letters already; and under `keep-all`, which has none between two letters, only "where opportunities exist due to Lexical Word Breaking" (CSS Text 4
    /// 6.1, `keep-all`).
    pub fn beginsAt(self: *Words, reader: Reader, rules: Rules, script: Script, text: []const u8, at: usize, before: u21) Allocator.Error!bool {
        // "Lexical Word Breaking must not be performed", and each of them is "as if they had class AL" (`manual`, GitHub #2361).
        if (rules.words == .break_all or rules.words == .manual or rules.strictness == .anywhere) return false;
        if (at < self.from or at >= self.end) try self.read(reader, script, text, at, before);
        if (!self.is_known and rules.words == .keep_all) return false;
        while (self.next < self.begins.items.len and self.begins.items[self.next] < at) self.next += 1;
        return self.next < self.begins.items.len and self.begins.items[self.next] == at;
    }

    fn read(self: *Words, reader: Reader, script: Script, text: []const u8, at: usize, before: u21) Allocator.Error!void {
        var end = at;
        while (end < text.len) {
            var behind = end;
            const cp = text_metrics.decoded(text, &behind);
            if (scriptOf(cp) != script) switch (classes.of(cp).class) {
                .cm, .zwj => if (end == at) break,
                else => break,
            };
            end = behind;
        }
        end = @max(end, at + 1);
        const goes_on = at == 0 and self.tail_len != 0 and self.script == script and scriptOf(before) == script;
        const carried: usize = if (goes_on) self.tail_len else 0;
        const run = if (goes_on) try std.mem.concat(reader.scratch, u8, &.{ self.tail[0..carried], text[at..end] }) else text[at..end];
        self.* = .{ .begins = self.begins, .from = at, .end = end, .script = script };
        self.begins.clearRetainingCapacity();
        self.is_known = script != .other and try reader.wordsIn(run, &self.begins);
        if (!self.is_known) {
            self.begins.clearRetainingCapacity();
            var place: usize = 0;
            while (true) {
                place += text_metrics.letterLength(run[place..]);
                if (place >= run.len) break;
                try self.begins.append(reader.scratch, @intCast(place));
            }
        }
        const last = if (self.begins.items.len == 0) 0 else self.begins.items[self.begins.items.len - 1];
        if (end == text.len and run.len - last <= self.tail.len) {
            self.tail_len = run.len - last;
            @memcpy(self.tail[0..self.tail_len], run[last..]);
        }
        // (Those that begin in the text before are none of this one's.)
        var count: usize = 0;
        for (self.begins.items) |begins| if (begins >= carried) {
            self.begins.items[count] = @intCast(begins - carried + at);
            count += 1;
        };
        self.begins.items.len = count;
    }
};

test "each of them is a letter or a mark where a line may end, and none of another script is one of them" {
    const testing = std.testing;
    for (0..0x12000) |i| {
        const cp: u21 = @intCast(i);
        if (scriptOf(cp) == null) continue;
        try testing.expect(mayBe(cp));
        try testing.expect(switch (classes.of(cp).class) {
            .al, .cm => true,
            else => false,
        });
    }
    for ([_]u21{ 'a', 0xE3F, 0xE4F, 0xE50, 0x1040, 0x17D8, 0x17E0, 0x19D0, 0x1A90, 0x4E00, 0xAC00, 0x1B05 }) |cp| try testing.expectEqual(null, scriptOf(cp));
}

test "a word that goes through two texts begins once, a long run has all of its words, and of a language that nobody knows each letter is one" {
    const testing = std.testing;
    const platform = @import("platform");
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    // Each word begins with a KO KAI (U+0E01).
    const Known = struct {
        asked: usize = 0,

        fn wordsIn(context: ?*anyopaque, text: platform.Str, out: [*]u32, capacity: u32) callconv(.c) u32 {
            const self: *@This() = @ptrCast(@alignCast(context.?));
            self.asked += 1;
            var count: u32 = 0;
            var at: usize = 3;
            while (at < text.slice().len) : (at += 3) if (std.mem.startsWith(u8, text.slice()[at..], "\u{E01}")) {
                if (count < capacity) out[count] = @intCast(at);
                count += 1;
            };
            return count;
        }
    };
    var known: Known = .{};
    var source: platform.LayoutSource = undefined;
    source.context = &known;
    source.wordsIn = Known.wordsIn;
    const reader: Reader = .{ .source = &source, .scratch = arena.allocator() };
    const begins = struct {
        fn of(words: *Words, its: Reader, rules: Rules, text: []const u8, before: u21) ![]const u8 {
            words.begin();
            var out: std.ArrayList(u8) = .empty;
            var last = before;
            var at: usize = 0;
            while (at < text.len) {
                var behind = at;
                const cp = text_metrics.decoded(text, &behind);
                if (scriptOf(cp)) |script| if (try words.beginsAt(its, rules, script, text, at, last)) try out.print(its.scratch, "{d} ", .{at});
                last = cp;
                at = behind;
            }
            words.finish(text.len);
            return out.items;
        }
    }.of;
    var words: Words = .{};
    try testing.expectEqualStrings("6 12 ", try begins(&words, reader, .{}, "กขกขก", 0));
    // The next text begins with a word, or goes on with the last one.
    try testing.expectEqualStrings("0 6 ", try begins(&words, reader, .{}, "กขก", 0xE01));
    try testing.expectEqualStrings("6 ", try begins(&words, reader, .{}, "ขขก", 0xE01));
    // Behind another letter it does not, and a run ends at it.
    try testing.expectEqualStrings("7 ", try begins(&words, reader, .{}, "กaกก", 'a'));
    try testing.expectEqualStrings("", try begins(&words, reader, .{ .words = .break_all }, "กกก", 0));
    try testing.expectEqualStrings("", try begins(&words, reader, .{ .words = .manual }, "กกก", 0));
    const long: [300]u8 = @bitCast(@as([100][3]u8, @splat("ก".*)));
    known.asked = 0;
    var count: usize = 0;
    words.begin();
    for (0..100) |i| count += @intFromBool(try words.beginsAt(reader, .{}, .thai, &long, 3 * i, 0));
    try testing.expectEqual(99, count);
    try testing.expectEqual(2, known.asked);
    source.wordsIn = null;
    words = .{};
    // (A tone stays on its letter.)
    try testing.expectEqualStrings("6 9 ", try begins(&words, reader, .{}, "ก\u{E48}กก", 0));
    try testing.expectEqualStrings("", try begins(&words, reader, .{ .words = .keep_all }, "กกก", 0));
}
