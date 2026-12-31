//! The guess of a text's encoding (src/encoding/guess.zig; GitHub #2355). What a page makes of it: tests/html/cmds1_guess_encoding_test.zig.
const std = @import("std");
const testing = std.testing;
const guess = @import("encoding").guess;

fn expectGuess(expected: ?[]const u8, bytes: []const u8, complete: bool, tld: ?[]const u8) !void {
    errdefer std.debug.print("of {x} below {?s}, {s}\n", .{ bytes, tld, if (complete) "whole" else "so far" });
    const got = guess.guess(bytes, complete, tld);
    if (expected) |name| {
        const said = if (got) |encoding| encoding.name else "-";
        // (The tables of the encodings have some names in small letters.)
        if (!std.ascii.eqlIgnoreCase(name, said)) try testing.expectEqualStrings(name, said);
    } else try testing.expect(got == null);
}

/// "Все люди рождаются свободными" in windows-1251.
const russian = "\xC2\xF1\xE5 \xEB\xFE\xE4\xE8 \xF0\xEE\xE6\xE4\xE0\xFE\xF2\xF1\xFF \xF1\xE2\xEE\xE1\xEE\xE4\xED\xFB\xEC\xE8";

test "it answers what chardetng answers" {
    // (Each line: the domain or "-", whether the text is whole, the answer of the original or "-" for ASCII and UTF-8, the text. Written by the original at
    // 4a53a99e0 for pieces of the Universal Declaration of Human Rights in 37 languages, whole, cut, mixed and broken, and for pairs of bytes.)
    var lines = std.mem.tokenizeScalar(u8, @embedFile("fixtures/chardetng-answers.txt"), '\n');
    var count: usize = 0;
    while (lines.next()) |line| : (count += 1) {
        var words = std.mem.tokenizeScalar(u8, line, ' ');
        const tld = words.next().?;
        const complete = std.mem.eql(u8, words.next().?, "whole");
        const answer = words.next().?;
        var room: [256]u8 = undefined;
        const bytes = try std.fmt.hexToBytes(&room, words.next().?);
        try expectGuess(if (std.mem.eql(u8, answer, "-")) null else answer, bytes, complete, if (std.mem.eql(u8, tld, "-")) null else tld);
    }
    try testing.expectEqual(600, count);
}

test "ASCII, UTF-8 and ISO-2022-JP have no answer" {
    try expectGuess(null, "", true, null);
    try expectGuess(null, "plain", true, "ru");
    try expectGuess(null, "caf\xC3\xA9", true, null);
    try expectGuess(null, "\xD0\xB0\xD0\xB1", true, "ru");
    // A character of UTF-8 that is cut off may still come; at the end of the text it is none.
    try expectGuess(null, "caf\xC3", false, null);
    try expectGuess("windows-1252", "caf\xE9", true, null);
    try expectGuess(null, "\x1B$BF|K\\8l$NJ8;z\x1B(B", true, "jp");
}

test "startsAsUtf8: a last character may be cut off, and only where more comes" {
    for ([_][]const u8{ "a\u{E9}", "a\u{800}", "a\u{FFFD}", "a\u{D7FF}", "a\u{E000}", "a\u{10000}", "a\u{FFFFF}", "a\u{10FFFF}" }) |text| {
        try testing.expect(guess.startsAsUtf8(text, true));
        for (1..text.len) |end| try testing.expect(guess.startsAsUtf8(text[0..end], false));
        for (2..text.len) |end| try testing.expect(!guess.startsAsUtf8(text[0..end], true));
    }
    // No end makes these a character: a surrogate, one past U+10FFFF, longer than it needs to be, a letter behind a lead.
    for ([_][]const u8{ "\xED\xA0", "\xF4\x90", "\xE0\x80", "\xF0\x80\x80", "\xC0", "\xF5", "\x80", "\xE2\x82a", "\xF0\x9F\x98\x80\xF8" }) |bytes|
        try testing.expect(!guess.startsAsUtf8(bytes, false));
}

test "no more is read than the window" {
    var page: [4 * guess.window]u8 = @splat(0xFF);
    @memset(page[0..1000], ' ');
    for (page[1000..][0..guess.window], 0..) |*byte, i| byte.* = russian[i % russian.len];
    // (0xFF is no byte of the text's: Greek and Hebrew are out with it, and a Russian "я" at each place makes a mess of the words.)
    try expectGuess("windows-1251", &page, true, null);
    @memset(page[1000 + guess.window ..], 0x81);
    try expectGuess("windows-1251", &page, true, null);
}
