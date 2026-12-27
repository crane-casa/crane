//! GitHub #1597: a rule whose subject has several classes is filed under the one that the fewest rules are filed under. Tools that write style sheets put one class in
//! front of each rule, to tell left-to-right from right-to-left for one (`.dir.atm_gi_xjk4d9`), and every element of the page has it: filed under that one, all of the
//! rules were tried on every element. On airbnb.com, whose sheets have 10,083 of them, each event of the mouse took 0.65 s, and a click came when its button had gone.
const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const Contents = dom.style.sheet.Contents;
const ElementKeys = dom.style.sheet.ElementKeys;

const count = 1000;

/// A sheet of `count` rules, each `written` once with its number in the place of `#`.
fn sheetOf(comptime written: []const u8) !*Contents {
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(testing.allocator);
    for (0..count) |n| for (written) |byte| {
        if (byte == '#') try text.print(testing.allocator, "{d}", .{n}) else try text.append(testing.allocator, byte);
    };
    return Contents.parse(testing.allocator, text.items, .{});
}

/// How many of the rules are tried on an element with the classes `classes`: for itself, or for its `pseudo`.
fn tried(contents: *Contents, classes: []const u8, pseudo: ?[]const u8, quirks: bool) !usize {
    var out: std.ArrayList(u32) = .empty;
    defer out.deinit(testing.allocator);
    const element: ElementKeys = .{ .id = "", .class_name = classes, .local_name_lower = "div", .attribute_names = &.{} };
    try contents.collectCandidates(&element, pseudo, quirks, &out, testing.allocator);
    return out.items.len;
}

test "a rule of several classes is tried on the elements with the one that the fewest rules have" {
    inline for (.{ ".all.r#{color:red}", ".r#.all{color:red}", ".all.more.r#{color:red}", ".r#.all.more:hover{color:red}", "div.all.r#[title]{color:red}", ".p .all.r#{color:red}" }) |written| {
        const contents = try sheetOf(written);
        defer contents.destroy();
        const one = try tried(contents, "all more r7", null, false);
        if (one > 3) std.debug.print("{s}: {d} rules are tried\n", .{ written, one });
        try testing.expect(one >= 1 and one <= 3);
        // An element that has the class of all of them and no other.
        try testing.expect(try tried(contents, "all more", null, false) <= 2);
    }
}

test "so it is for the pseudo-elements that a rule makes" {
    inline for (.{ ".all.r#::before{content:''}", ".r#.all::after{content:''}" }, .{ "before", "after" }) |written, pseudo| {
        const contents = try sheetOf(written);
        defer contents.destroy();
        const one = try tried(contents, "all r7", pseudo, false);
        if (one > 3) std.debug.print("{s}: {d} rules are tried\n", .{ written, one });
        try testing.expect(one >= 1 and one <= 3);
        try testing.expect(try tried(contents, "all", pseudo, false) <= 2);
    }
}

test "each rule is still found on an element that has its classes, however they are written, in quirks mode too" {
    // In a sheet of few rules, whose classes nobody counts, and with a hundred rules of others behind them.
    try findsEach(0);
    try findsEach(100);
}

fn findsEach(others: usize) !void {
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(testing.allocator);
    try text.appendSlice(testing.allocator,
        \\.a.b { color: red }
        \\.b.a { color: red }
        \\.A.b { color: red }
        \\.a.a { color: red }
        \\.b { color: red }
        \\.a { color: red }
        \\#i.a.b { color: red }
        \\.a.b.c { color: red }
        \\
    );
    for (0..others) |_| try text.appendSlice(testing.allocator, ".x.y { color: red }\n");
    const contents = try Contents.parse(testing.allocator, text.items, .{ .quirks = true });
    defer contents.destroy();
    var out: std.ArrayList(u32) = .empty;
    defer out.deinit(testing.allocator);
    const element: ElementKeys = .{ .id = "i", .class_name = "a b c", .local_name_lower = "div", .attribute_names = &.{} };
    try contents.collectCandidates(&element, null, true, &out, testing.allocator);
    std.mem.sort(u32, out.items, {}, std.sort.asc(u32));
    try testing.expectEqualSlices(u32, &.{ 0, 1, 2, 3, 4, 5, 6, 7 }, out.items);
}
