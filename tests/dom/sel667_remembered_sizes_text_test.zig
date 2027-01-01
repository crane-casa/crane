//! Whether a sheet's text may have an element remember how large it was, `contain-intrinsic-size: auto …` (GitHub #1397), or skip its contents while nobody sees it,
//! `content-visibility: auto` (GitHub #1396), or say where else a box may stand, `position-try-fallbacks` (GitHub #2410): asked of every sheet that comes to a document, so that one that says nothing of either costs no more than the look.
const std = @import("std");
const testing = std.testing;
const css = @import("dom").style.css;
const SheetRecord = @import("dom").style.SheetRecord;
const sheet_says = @import("dom").style.sheet_says;

test "a text with a contain-intrinsic-* or a content-visibility that says auto, or may, or with a position-try, has something remembered; one with a length alone does not" {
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
        .{ true, "position-try-fallbacks:flip-block" },
        .{ true, "a{color:red;Position-TRY : most-width --a}" },
        .{ false, "a{position:absolute;position-area:top;position-anchor:--try;content:\"try\"}" },
    }) |row| {
        errdefer std.debug.print("{s}\n", .{row[1]});
        try testing.expectEqual(row[0], css.block_text.says(row[1], .{ .remembers = true }).remembers);
        // Wherever it stands in the bytes that are looked at together.
        var room: [160]u8 = undefined;
        for (1..17) |before| {
            @memset(room[0..before], ' ');
            @memcpy(room[before..][0..row[1].len], row[1]);
            try testing.expectEqual(row[0], css.block_text.says(room[0 .. before + row[1].len], .{ .animates = true, .remembers = true }).remembers);
        }
    }
}

test "a rule whose declarations stay in the sheet's text says of a size remembered what it says once it is read, and so does its sheet (GitHub #1834)" {
    for ([_]struct { bool, []const u8 }{
        .{ true, "contain-intrinsic-size:auto 5px" },
        .{ true, "color:red;margin:0 1px;Contain-Intrinsic-Block-Size : AUTO none;top:0" },
        .{ true, "contain-intrinsic-width:var(--w)" },
        .{ true, "content-visibility:auto" },
        .{ true, "color:red;margin:0 1px;CONTENT-Visibility :\tAUTO;top:0" },
        .{ false, "content-visibility:hidden;margin:auto" },
        .{ true, "position-try-fallbacks:flip-block" },
        .{ true, "color:red;margin:0 1px;POSITION-Try : most-width --a;top:0" },
        .{ false, "position:absolute;position-area:top;position-anchor:--try" },
        .{ false, "backface-visibility:hidden;margin:auto;border-vertical:auto" },
        .{ false, "contain-intrinsic-size:5px;margin:auto" },
        .{ false, "color:red;background-color:blue;contain:strict" },
        .{ false, "font-family:'contain-intrinsic-size:auto 5px'" },
    }) |row| for (0..17) |before| {
        errdefer std.debug.print("{s}, {d} behind the brace\n", .{ row[1], before });
        var text: std.ArrayList(u8) = .empty;
        defer text.deinit(testing.allocator);
        const space: [16]u8 = @splat(' ');
        for (0..30) |i| try text.print(testing.allocator, ".a{d}{{color:rgb(1,2,3);padding:1px 2px}}\n", .{i});
        try text.print(testing.allocator, ".x{{{s}{s}}}\n.y{{top:0}}", .{ space[0..before], row[1] });
        const sheet = try SheetRecord.create(testing.allocator, text.items, .{});
        defer sheet.unref();
        const rules = try sheet.rulesWith(.{ .allocator = testing.allocator });
        const rule = rules.items[30];
        try testing.expect(rule.blockPlace().?.kind.unread);
        try testing.expectEqual(row[0], sheet_says.ofRule(rule, .all).remembers);
        try testing.expectEqual(row[0], sheet.says(.{ .remembers = true }).remembers);
        // (The sheet's own answer is of its rules and no more of its text.)
        try testing.expectEqual(!row[0], sheet.unsaid.remembers);
        _ = try rule.block();
        try testing.expect(!rule.blockPlace().?.kind.unread);
        try testing.expectEqual(row[0], sheet_says.ofRule(rule, .all).remembers);
    };
}
