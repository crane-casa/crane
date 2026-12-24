//! Lane bind621 (GitHub #971): `CSS.supports('(display: grid)')`, the other way to ask what the property and the value are asked by themselves.
//!
//! - a condition that is one plain declaration, in parentheses or not, takes no memory of the heap;
//! - whatever the text, the answer is what the condition's own evaluation says, or that of the text in parentheses.
const std = @import("std");
const testing = std.testing;
const css = @import("css");
const supports = css.supports;

test "a condition of one plain declaration takes no memory of the heap" {
    for ([_]struct { []const u8, bool }{
        .{ "(display: grid)", true },
        .{ "display: grid", true },
        .{ " ( DISPLAY :grid ) ", true },
        .{ "(color: red !important)", true },
        .{ "(display: gird)", false },
        .{ "(--x: any thing)", true },
        .{ "(no-such-property: 1px)", false },
        .{ "(gap: 1px 2px)", true },
        .{ "(width: 10px 10px)", false },
    }) |row| {
        errdefer std.debug.print("{s}\n", .{row[0]});
        try testing.expectEqual(row[1], supports.supportsCondition(testing.failing_allocator, row[0], null, null));
    }
}

/// What the evaluation of the condition `asked` says, or of the text in parentheses.
fn evaluated(asked: []const u8) !bool {
    const wrapped = try std.fmt.allocPrint(testing.allocator, "({s})", .{asked});
    defer testing.allocator.free(wrapped);
    // (`evaluateTest` takes a declaration with no parentheses too, which begins with a name, as no condition does but `not`.)
    var tokens = css.Tokenizer.init(asked);
    var first = tokens.next();
    while (first.token_type == .whitespace) first = tokens.next();
    const declares = first.token_type == .ident and !first.isIdent("not");
    const alone = if (declares) false else supports.evaluateTest(testing.allocator, asked, false, null, null) catch false;
    return alone or supports.evaluateTest(testing.allocator, wrapped, false, null, null) catch false;
}

test "a comment before a condition is no part of it" {
    for ([_]struct { []const u8, bool }{
        // A block that the text's end closes is a <general-enclosed>, whose answer is false, and this is its negation.
        .{ "/**/not (!important{", true },
        .{ "(/**/not (!important{", true },
        .{ "/* a */ not (display: nope)", true },
        .{ "/**/not (display: grid)", false },
        .{ "/**/(display: grid)", true },
        .{ " /**/ /**/ (display: nope) or (display: grid)", true },
        .{ "/**/display: grid", true },
        .{ "/**/display: nope", false },
        .{ "display/**/: grid", true },
        .{ "(--x: a !important/**/)", true },
        .{ "(--x: a !important/**/", true },
    }) |row| {
        errdefer std.debug.print("`{s}`\n", .{row[0]});
        try testing.expectEqual(row[1], supports.supportsCondition(testing.allocator, row[0], null, null));
        try testing.expectEqual(row[1], try evaluated(row[0]));
    }
}

test "whatever the text, a condition's answer is its evaluation's" {
    const pieces = [_][]const u8{ "(", ")", "display", ":", " ", ": grid", "color: red", "(color:red)", "not ", " and ", " or ", "!important", ";", "--x:", "1px", "width", "Color", "(top: 1px)", "\n", "{", "}", "'", "var(--y)", "-", "not", "/**/", "\\" };
    var prng = std.Random.DefaultPrng.init(testing.random_seed);
    const random = prng.random();
    var yes: usize = 0;
    for (0..20_000) |_| {
        var text: std.ArrayList(u8) = .empty;
        defer text.deinit(testing.allocator);
        try text.append(testing.allocator, '(');
        for (0..random.uintLessThan(usize, 7)) |_| try text.appendSlice(testing.allocator, pieces[random.uintLessThan(usize, pieces.len)]);
        if (random.boolean()) try text.append(testing.allocator, ')');
        errdefer std.debug.print("`{s}`\n", .{text.items});
        for ([_][]const u8{ text.items, text.items[1..] }) |asked| {
            const said = supports.supportsCondition(testing.allocator, asked, null, null);
            try testing.expectEqual(try evaluated(asked), said);
            yes += @intFromBool(said);
        }
    }
    try testing.expect(yes > 200);
}
