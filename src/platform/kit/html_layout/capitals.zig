//! Small capitals that a font has none of (CSS Fonts 4 6.6, `font-synthesis-small-caps`): each is the capital of a letter, in seven tenths of the font size. That is how high the small letters of
//! most faces stand (940 of 1341 units in Liberation Serif), as those are that a designer draws. (Chrome 160 and Safari 27.3 take as much, Firefox 162 eight tenths.)
//!
//! Which capital a letter has is said here for the alphabets that have two kinds of letters and are common (Unicode 18.0, UnicodeData.txt, Simple_Uppercase_Mapping): Latin, Greek, Cyrillic and
//! Armenian. A letter of another one stays as it is.

const std = @import("std");
const platform = @import("platform");

const Capitals = platform.LayoutStyle.Capitals;

/// How large one is beside the letters around it.
pub const scale: f64 = 0.7;

/// The capital that `letter` is shown as, smaller, where `which` letters are; null for one that is shown as it is written.
pub fn shownAs(which: Capitals, letter: u21) ?u21 {
    if (which == .as_written) return null;
    if (letter < 0x80) return switch (letter) {
        'a'...'z' => if (which == .large) null else letter - 32,
        'A'...'Z' => if (which == .small) null else letter,
        else => null,
    };
    const capital = capitalOf(letter);
    if (capital != letter) return if (which == .large) null else capital;
    return if (which != .small and isCapital(letter)) letter else null;
}

/// Letters whose capitals are all as far before them (`by`), or each right before it: those that are capitals are the even ones then, or the odd ones.
const Run = struct { first: u21, last: u21, how: union(enum) { by: i32, after_even, after_odd } };

const runs = [_]Run{
    .{ .first = 0xB5, .last = 0xB5, .how = .{ .by = 0xB5 - 0x39C } },
    // (U+1E9E, which every newer font has: "SS" would be two letters for one.)
    .{ .first = 0xDF, .last = 0xDF, .how = .{ .by = 0xDF - 0x1E9E } },
    .{ .first = 0xE0, .last = 0xF6, .how = .{ .by = 32 } },
    .{ .first = 0xF8, .last = 0xFE, .how = .{ .by = 32 } },
    .{ .first = 0xFF, .last = 0xFF, .how = .{ .by = 0xFF - 0x178 } },
    .{ .first = 0x100, .last = 0x12F, .how = .after_even },
    .{ .first = 0x131, .last = 0x131, .how = .{ .by = 0x131 - 'I' } },
    .{ .first = 0x132, .last = 0x137, .how = .after_even },
    .{ .first = 0x139, .last = 0x148, .how = .after_odd },
    .{ .first = 0x14A, .last = 0x177, .how = .after_even },
    .{ .first = 0x179, .last = 0x17E, .how = .after_odd },
    .{ .first = 0x17F, .last = 0x17F, .how = .{ .by = 0x17F - 'S' } },
    .{ .first = 0x1CD, .last = 0x1DC, .how = .after_odd },
    .{ .first = 0x1DE, .last = 0x1EF, .how = .after_even },
    .{ .first = 0x1F8, .last = 0x21F, .how = .after_even },
    .{ .first = 0x222, .last = 0x233, .how = .after_even },
    .{ .first = 0x3AC, .last = 0x3AC, .how = .{ .by = 38 } },
    .{ .first = 0x3AD, .last = 0x3AF, .how = .{ .by = 37 } },
    .{ .first = 0x3B1, .last = 0x3C1, .how = .{ .by = 32 } },
    .{ .first = 0x3C2, .last = 0x3C2, .how = .{ .by = 31 } },
    .{ .first = 0x3C3, .last = 0x3CB, .how = .{ .by = 32 } },
    .{ .first = 0x3CC, .last = 0x3CC, .how = .{ .by = 64 } },
    .{ .first = 0x3CD, .last = 0x3CE, .how = .{ .by = 63 } },
    .{ .first = 0x430, .last = 0x44F, .how = .{ .by = 32 } },
    .{ .first = 0x450, .last = 0x45F, .how = .{ .by = 80 } },
    .{ .first = 0x460, .last = 0x481, .how = .after_even },
    .{ .first = 0x48A, .last = 0x4BF, .how = .after_even },
    .{ .first = 0x4C1, .last = 0x4CE, .how = .after_odd },
    .{ .first = 0x4CF, .last = 0x4CF, .how = .{ .by = 15 } },
    .{ .first = 0x4D0, .last = 0x52F, .how = .after_even },
    .{ .first = 0x561, .last = 0x586, .how = .{ .by = 48 } },
    .{ .first = 0x1E00, .last = 0x1E95, .how = .after_even },
    .{ .first = 0x1EA0, .last = 0x1EFF, .how = .after_even },
};

/// `letter` itself where it has none.
fn capitalOf(letter: u21) u21 {
    for (&runs) |*run| {
        if (letter < run.first) break;
        if (letter > run.last) continue;
        const before: i32 = switch (run.how) {
            .by => |by| by,
            .after_even => letter & 1,
            .after_odd => 1 - (letter & 1),
        };
        return @intCast(@as(i32, letter) - before);
    }
    return letter;
}

fn isCapital(letter: u21) bool {
    for (&runs) |*run| switch (run.how) {
        .by => |by| if (@as(i32, letter) + by >= run.first and @as(i32, letter) + by <= run.last) return true,
        .after_even => if (letter >= run.first and letter <= run.last) return letter & 1 == 0,
        .after_odd => if (letter >= run.first and letter <= run.last) return letter & 1 == 1,
    };
    return false;
}

test "the capital of a letter, and which letters are shown as one" {
    const Case = struct { u21, u21 };
    for ([_]Case{ .{ 'a', 'A' }, .{ 0xE9, 0xC9 }, .{ 0xF7, 0xF7 }, .{ 0xFF, 0x178 }, .{ 0x101, 0x100 }, .{ 0x142, 0x141 }, .{ 0x138, 0x138 }, .{ 0x17E, 0x17D }, .{ 0x3AC, 0x386 }, .{ 0x3C2, 0x3A3 }, .{ 0x3C9, 0x3A9 }, .{ 0x3CE, 0x38F }, .{ 0x44F, 0x42F }, .{ 0x451, 0x401 }, .{ 0x491, 0x490 }, .{ 0x4C2, 0x4C1 }, .{ 0x561, 0x531 }, .{ 0x1EA1, 0x1EA0 }, .{ 0x4E00, 0x4E00 }, .{ '1', '1' } }) |case| {
        const has_capital = case[0] != case[1];
        try std.testing.expectEqual(if (has_capital) case[1] else null, shownAs(.small, case[0]));
        try std.testing.expectEqual(if (has_capital) case[1] else null, shownAs(.all, case[0]));
        try std.testing.expectEqual(null, shownAs(.large, case[0]));
        try std.testing.expectEqual(null, shownAs(.as_written, case[0]));
        if (!has_capital) continue;
        // The capital itself is one where capitals are.
        try std.testing.expectEqual(null, shownAs(.small, case[1]));
        try std.testing.expectEqual(case[1], shownAs(.all, case[1]));
        try std.testing.expectEqual(case[1], shownAs(.large, case[1]));
    }
}
