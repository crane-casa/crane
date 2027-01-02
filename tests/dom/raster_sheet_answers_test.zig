//! What a sheet says is asked of its rules once (`SheetRecord.says`; GitHub #2731). That no rule says it was kept, and that one does was not: a page with a `scroll-padding` far down in a long sheet had all
//! rules before it searched for each box that a frame looks at, which was most of each frame. And a sheet with an `@import` kept nothing of its own.
const std = @import("std");
const testing = std.testing;
const instruction_count = @import("instruction_count");
const SheetRecord = @import("dom").style.SheetRecord;

const options: @import("dom").style.css.properties.ParseOptions = .{ .allocator = testing.allocator };
const plain = ".a { color: red; margin: 1px; background: linear-gradient(red, blue) }\n";

fn ask(sheet: *SheetRecord, count: usize) !void {
    for (0..count) |_| std.mem.doNotOptimizeAway(sheet.says(.{ .scroll_sides = true }).scroll_sides);
}

test "a sheet is searched once for what a rule of it says, and for what none does, with an @import in it too" {
    for ([_]struct { []const u8, []const u8 }{
        .{ "", "" },
        .{ "", "html { scroll-padding-top: 4rem }" },
        .{ "@import url(other.css);\n", "" },
        .{ "@import url(other.css);\n", "html { scroll-padding-top: 4rem }" },
    }) |row| {
        var text: std.ArrayList(u8) = .empty;
        defer text.deinit(testing.allocator);
        try text.appendSlice(testing.allocator, row[0]);
        for (0..2000) |_| try text.appendSlice(testing.allocator, plain);
        try text.appendSlice(testing.allocator, row[1]);
        const sheet = try SheetRecord.create(testing.allocator, text.items, .{});
        defer sheet.unref();
        _ = try sheet.rulesWith(options);
        errdefer std.debug.print("{s} ... {s}\n", .{ row[0], row[1] });
        const first = try instruction_count.of(ask, .{ sheet, 1 });
        try testing.expectEqual(row[1].len != 0, sheet.says(.{ .scroll_sides = true }).scroll_sides);
        const hundred = try instruction_count.of(ask, .{ sheet, 100 });
        errdefer std.debug.print("the first time {d} instructions, and {d} for a hundred more\n", .{ first, hundred });
        try testing.expect(hundred < first / 2);
    }
}

test "what a sheet says follows its rules, and the sheets that it imports" {
    const sheet = try SheetRecord.create(testing.allocator, "@import url(a.css);\n.a { color: red }", .{});
    defer sheet.unref();
    _ = try sheet.rulesWith(options);
    const open: @TypeOf(sheet.unsaid) = .{ .scroll_sides = true, .snaps = true };
    try testing.expect(sheet.says(open).isNone());
    // One that comes later, and says it only then.
    const child = try SheetRecord.create(testing.allocator, ".b { color: blue }", .{});
    _ = try child.rulesWith(options);
    try sheet.attachImport(options, 0, child);
    try testing.expect(sheet.says(open).isNone());
    const list = try SheetRecord.create(testing.allocator, ".c { scroll-margin: 1px }", .{});
    defer list.unref();
    const rule = (try list.rulesWith(options)).items[0];
    rule.ref();
    try child.rules.?.append(testing.allocator, rule);
    child.ruleCame(rule);
    try testing.expectEqual(open.of(.{ .scroll_sides = true }), sheet.says(open));
    // Asked for both, and one of them had been said.
    try testing.expectEqual(open.of(.{ .scroll_sides = true }), sheet.says(open));
    // Other rules altogether.
    child.setRules(.empty, .{});
    try testing.expect(sheet.says(open).isNone());
}
