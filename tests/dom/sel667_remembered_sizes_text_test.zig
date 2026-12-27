//! Whether a sheet's text may have an element remember how large it was, `contain-intrinsic-size: auto …` (GitHub #1397), or skip its contents while nobody sees it,
//! `content-visibility: auto` (GitHub #1396): asked of every sheet that comes to a document, so that one that says nothing of either costs no more than the look.
const std = @import("std");
const testing = std.testing;
const css = @import("dom").style.css;

test "a text with a contain-intrinsic-* or a content-visibility that says auto, or may, has a size remembered; one with a length alone does not" {
    for ([_]struct { bool, []const u8 }{
        .{ false, "" },
        .{ false, "a{color:red;overflow:auto;contain:size;inset:0;content:\"insert\"}" },
        .{ true, "contain-intrinsic-size:auto 0" },
        .{ true, "a{contain-intrinsic-size:auto 300px}" },
        .{ true, "@media all{.b{color:red;CONTAIN-Intrinsic-Block-Size : \tAUTO none}}" },
        .{ true, "a{contain-intrinsic-height:var(--height)}" },
        .{ true, "a{contain-intrinsic-width:/*;*/auto 1px}" },
        .{ true, "a{contain-intrinsic-width:\\61uto 1px}" },
        .{ false, "a{contain-intrinsic-size:300px 200px;overflow:auto}" },
        .{ false, "a{contain-intrinsic-size:none}b{margin:auto}" },
        .{ true, "a{contain-intrinsic-size:none}b{contain-intrinsic-inline-size:auto 5em" },
        .{ false, "contain-intrinsic" },
        .{ true, "content-visibility:auto" },
        .{ true, "a{color:red;Content-Visibility : AUTO}" },
        .{ true, "a{content-visibility:var(--v)}b{}" },
        .{ true, "a{content-visibility:hidden}b{content-visibility:auto}" },
        .{ false, "a{content-visibility:hidden;overflow:auto;visibility:visible}" },
        .{ false, "a{visibility:var(--v);backface-visibility:auto}" },
    }) |row| {
        errdefer std.debug.print("{s}\n", .{row[1]});
        try testing.expectEqual(row[0], css.block_text.mayRemember(row[1]));
        // Wherever it stands in the bytes that are looked at together.
        var room: [160]u8 = undefined;
        for (1..17) |before| {
            @memset(room[0..before], ' ');
            @memcpy(room[before..][0..row[1].len], row[1]);
            try testing.expectEqual(row[0], css.block_text.mayRemember(room[0 .. before + row[1].len]));
        }
    }
}
