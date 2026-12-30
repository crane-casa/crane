//! engine.wordsIn [words_of_languages] (GitHub #2239): where words begin in a text that has no spaces between them, by the dictionaries that V8 has for Intl.Segmenter. They are data of ICU's, which a new V8
//! may bring another version of: a word more or less here is that, and is looked at.

const std = @import("std");
const testing = std.testing;
const engine = @import("engine");
const region = @import("cmds1_tab_region.zig");

test "the words of Thai, Lao, Khmer and Burmese are found, and those of Tai Le are nobody's" {
    try region.onThread(struct {
        fn body() !void {
            // (ICU's data are there once an agent is.)
            const page = try region.Page.open();
            defer page.close();
            const words = engine.openLanguageWords() orelse return error.NoWords;
            defer engine.closeLanguageWords(words);
            const Case = struct { []const u8, []const u32 };
            for ([_]Case{
                .{ "ภาษาไทยเป็นภาษา", &.{ 12, 21, 33 } },
                .{ "ພາສາລາວ", &.{12} },
                .{ "ភាសាខ្មែរគឺជាភាសា", &.{ 27, 39 } },
                .{ "မြန်မာဘာသာစကားသည်", &.{ 30, 42 } },
                .{ "ก", &.{} },
                .{ "", &.{} },
            }) |case| {
                var out: [8]u32 = undefined;
                const count = engine.wordsIn(words, case[0], &out) orelse return error.Unknown;
                errdefer std.debug.print("{s}\n", .{case[0]});
                try testing.expectEqualSlices(u32, case[1], out[0..count]);
            }
            // As many as there is room for, and the count of all.
            var one: [1]u32 = undefined;
            try testing.expectEqual(3, engine.wordsIn(words, "ภาษาไทยเป็นภาษา", &one));
            try testing.expectEqual(12, one[0]);
            for ([_][]const u8{ "ᥖᥭᥖᥬ", "ᨲᩫ᩠ᩅ", "word" }) |text| try testing.expectEqual(null, engine.wordsIn(words, text, &one));
        }
    }.body);
}
