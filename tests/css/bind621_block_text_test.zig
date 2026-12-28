//! Lane bind621 (GitHub #1042, #1080): what stands in a style rule's block, found by its marks where it stands (src/css/block_text.zig), is what its tokens
//! say, and so is where a block ends whose declarations are read some other time.
const std = @import("std");
const testing = std.testing;
const css = @import("css");
const BlockText = css.block_text.BlockText;
const Tokens = css.rules.Tokens;

/// Go through the block that `text` begins with, both ways, as far as the marks say what is there. How many declarations they said, and whether they
/// came to its end.
fn compare(text: []const u8) !struct { usize, bool } {
    const a = testing.allocator;
    var inside: BlockText = .{ .text = text };
    var tokens: Tokens = .init(a, text);
    var at: usize = 0;
    var count: usize = 0;
    while (true) {
        const found = inside.next();
        if (found == .unknown) return .{ count, false };
        var item = while (true) {
            const next = try tokens.blockItem(at, 1);
            if (next != .nothing) break next;
            at = tokens.end();
        };
        defer item.free(a);
        switch (found) {
            .declaration => |written| {
                if (item != .declaration) return error.NoDeclaration;
                try testing.expect(std.ascii.eqlIgnoreCase(written.name, item.declaration.name));
                try testing.expectEqual(item.declaration.important, written.important);
                // (A value with a var() in it is kept as it was written.)
                const expected = try css.rules.serializeComponentValues(a, item.declaration.value);
                defer a.free(expected);
                const value = try css.rules.serializeComponentValues(a, written.value);
                defer a.free(value);
                try testing.expectEqualStrings(expected, value);
                at = tokens.end();
                try testing.expectEqual(css.block_text.afterSpace(text, at, true), css.block_text.afterSpace(text, inside.at, true));
                count += 1;
            },
            // (The tokens say what becomes of it.)
            .rule, .at_rule => {
                try testing.expect(found == .at_rule or item != .declaration);
                return .{ count, false };
            },
            .end => {
                try testing.expect(item == .end);
                try testing.expect(text[inside.at] == '}');
                try testing.expectEqual(inside.at + 1, tokens.end());
                return .{ count, true };
            },
            .unknown => return error.Unreachable,
        }
    }
}

test "the marks of a block say what its tokens do" {
    for ([_]struct { usize, bool, []const u8 }{
        .{ 2, true, "color:red;top:0}" },
        .{ 3, true, " color : red ; TOP:0 !important;-webkit-x: 1px  2px } .b{left:0}" },
        .{ 2, true, "transform:translate(1px,calc((2px + 3px) * 4)) rotate(3deg);width:calc(100% - var(--a, 1px))}" },
        .{ 3, true, "background:url(a;b.png) no-repeat,url( 'c}d' );content:\"}\\\"; '(\";quotes:'\\27' \"'\"}" },
        .{ 2, true, "grid-area:[a b] 1/2;grid:[a(b)c] auto}" },
        .{ 1, true, ";;;/* ; } */color:red;;/* { */;}" },
        .{ 2, true, "color:red;nothing;;1x:2;top:0;*zoom:1;}" },
        .{ 1, true, "a|b:1;c:d|e;}" },
        .{ 0, true, "}" },
        .{ 3, true, "a:1;a-long-name-of-a-property-that-is-none:a value that is longer than two groups of sixteen bytes, and more;b:0}" },
        .{ 1, true, "filter:drop-shadow(0 0 1px rgba(0,0,0,.5)) drop-shadow(0 0 1px rgba(0,0,0,.5)) drop-shadow(0 0 1px rgba(0,0,0,.5))}" },
        // The tokens have to say.
        .{ 1, false, "color:red;top:0" },
        .{ 1, false, "color:red;top:1px\\9;left:0}" },
        .{ 1, false, "color:red;top:/* */0;left:0}" },
        .{ 1, false, "color:red;content:'a\n';left:0}" },
        .{ 1, false, "color:red;width:calc(1px;left:0}" },
        .{ 1, false, "color:red;width:[1px);left:0}" },
        .{ 1, false, "color:red;width:1px);left:0}" },
        .{ 1, false, "color:red;--x:{a:b};left:0}" },
        .{ 1, false, "color:red;caf\u{e9}:1;left:0}" },
        .{ 1, false, "color:red;c\\6flor:blue;left:0}" },
        .{ 1, false, "color:red;\\74op:0;left:0}" },
        .{ 1, false, "color:red;-\\77 ebkit-transform:none;left:0}" },
        .{ 1, false, "color:red;\u{e9}:1;left:0}" },
        .{ 1, false, "color:red;top:0 !ie;left:0}" },
        .{ 1, false, "color:red;background:url(a b);left:0}" },
        .{ 1, false, "color:red;/* top:0}" },
        // A rule in it.
        .{ 1, false, "color:red;a:hover{top:0}left:0}" },
        .{ 1, false, "color:red;&.a{top:0}}" },
        .{ 1, false, "color:red;{}top:0}" },
        .{ 1, false, "color:red;@media all{top:0}}" },
    }) |row| for (0..34) |before| {
        errdefer std.debug.print("{s}, {d} behind the start\n", .{ row[2], before });
        const space: [34]u8 = @splat(' ');
        const text = try std.mem.concat(testing.allocator, u8, &.{ space[0..before], row[2] });
        defer testing.allocator.free(text);
        const count, const ended = try compare(text);
        try testing.expectEqual(row[0], count);
        try testing.expectEqual(row[1], ended);
    };
}

test "whatever is put together, the marks of a block say what its tokens do" {
    const pieces = [_][]const u8{ "color", "--x", "-", "a", "B-c", "width", ":", ":", ":", ":", ";", ";", ";", " ", " ", "(", ")", "(", ")", "[", "]", "{", "}", "'", "\"", "\\", "\\27", "/", "/*", "*/", "!", "!important", "url(", "url", "calc(", "var(", "red", "1px", "#fff", "@", "@media", "&", "|", ",", ".", "%", "\n", "\x00", "\u{e9}", "'a;b'", "\"c}d\"", "a value of some length", "                " };
    var random = std.Random.DefaultPrng.init(testing.random_seed);
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(testing.allocator);
    var said: usize = 0;
    var ended: usize = 0;
    for (0..30_000) |_| {
        text.clearRetainingCapacity();
        for (0..random.random().uintLessThan(usize, 5)) |_| {
            try text.appendSlice(testing.allocator, "margin:");
            for (0..random.random().uintLessThan(usize, 4)) |_| try text.appendSlice(testing.allocator, pieces[random.random().uintLessThan(usize, pieces.len)]);
            try text.append(testing.allocator, ';');
        }
        for (0..random.random().uintLessThan(usize, 6)) |_| try text.appendSlice(testing.allocator, pieces[random.random().uintLessThan(usize, pieces.len)]);
        try text.append(testing.allocator, '}');
        errdefer std.debug.print("{f}\n", .{std.json.fmt(text.items, .{})});
        const count, const whole = try compare(text.items);
        said += count;
        ended += @intFromBool(whole);
    }
    // Most of it is said with no token made.
    try testing.expect(said > 20_000 and ended > 5_000);
}

/// What the style engine asks of a value's tokens (dom/style/resource_loading.zig `tokensSay`): whether they name a resource, or, `given`, whether a
/// function of theirs may be given one too.
fn tokensNameResource(text: []const u8, given: bool) bool {
    var tokens = css.Tokenizer.init(text);
    while (true) {
        const token = tokens.next();
        switch (token.token_type) {
            .eof => return false,
            .url => return true,
            .function => for ([_][]const u8{ "url", "src", "image-set", "-webkit-image-set" }) |name| {
                if (css.tokenizer.nameEql(token.value, name)) return true;
            } else if (given and css.substitution.functionId(token.value) != null) return true,
            .at_keyword => if (css.tokenizer.nameEql(token.value, "font-face")) return true,
            else => {},
        }
    }
}

test "whatever is put together, a sheet's text says of the resources in it what its tokens do" {
    const pieces = [_][]const u8{ "url", "src", "image-set", "-webkit-", "var", "VAR", "env", "font-face", "a", "x-", "--", "-", "(", "(", "(", ")", "@", "@", "#", ".", ":", ";", "{", "}", " ", "\n", "'", "\"", "\\", "\\76 ar", "\\72 l", "\\66", "/", "/*", "*/", "<!--", "-->", "!", "1", "2e3", "\u{e9}", "\x00", "a long name of letters", "                " };
    var random = std.Random.DefaultPrng.init(testing.random_seed);
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(testing.allocator);
    var said: usize = 0;
    for (0..20_000) |_| {
        text.clearRetainingCapacity();
        for (0..random.random().uintLessThan(usize, 14)) |_| try text.appendSlice(testing.allocator, pieces[random.random().uintLessThan(usize, pieces.len)]);
        errdefer std.debug.print("{f}\n", .{std.json.fmt(text.items, .{})});
        // (A value that is not read for one names none.)
        if (!css.block_text.mayNameResource(text.items)) try testing.expect(!tokensNameResource(text.items, false));
        for ([_]bool{ false, true }) |given| {
            const known = css.block_text.namesResource(text.items, given) orelse continue;
            said += 1;
            try testing.expectEqual(tokensNameResource(text.items, given), known);
        }
    }
    // Most of them are said with no token made.
    try testing.expect(said > 10_000);
}

test "the declarations of a block read in one go are those that are read one by one, and those of its tokens" {
    const DeclarationBlock = css.declarations.DeclarationBlock;
    const names = [_][]const u8{ "color", "COLOR", "top", "left", "margin", "margin-top", "padding", "border", "border-top-color", "display", "opacity", "z-index", "background", "background-color", "width", "transform", "content", "transition", "font-family", "flex", "colour", "--x", "-webkit-transform", "all", "font", "border-radius" };
    const values = [_][]const u8{ "red", "RED", "0", "1px", "-1.5em", ".5", "+3px", "50%", "1.25", "#fff", "#0af8", "auto", "none", "block", "inherit", "initial", "bold", "1px solid red", "0 auto", "1px 2px 3px 4px", "var(--y)", "rgba(1,2,3,.5)", "calc(1px + 2%)", "translate(1px)", "'a;b}'", "\"\"", "1px\\9", "url(a.png)", "x", "1x", "1.", ".", "#", "+", "-", "", "red blue", "10px/2" };
    const ends = [_][]const u8{ ";", " ;", ";;", "; ", "\n;\n\t", " !important;", "!ie;", "/* c */;", ";/* c */" };
    var random = std.Random.DefaultPrng.init(testing.random_seed);
    const r = random.random();
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(testing.allocator);
    const options: css.properties.ParseOptions = .{ .allocator = testing.allocator };
    var whole: usize = 0;
    for (0..4_000) |_| {
        text.clearRetainingCapacity();
        for (0..r.uintLessThan(usize, 7)) |_| {
            try text.appendSlice(testing.allocator, names[r.uintLessThan(usize, names.len)]);
            try text.appendSlice(testing.allocator, if (r.boolean()) ":" else " : ");
            try text.appendSlice(testing.allocator, values[r.uintLessThan(usize, values.len)]);
            try text.appendSlice(testing.allocator, ends[r.uintLessThan(usize, ends.len)]);
        }
        const tail = [_][]const u8{ "}", "}", "}", " }", "color:red}", "a:hover{", "@media", "", "\\" };
        try text.appendSlice(testing.allocator, tail[r.uintLessThan(usize, tail.len)]);
        errdefer std.debug.print("{f}\n", .{std.json.fmt(text.items, .{})});

        var together: DeclarationBlock = .init(testing.allocator);
        defer together.deinit();
        var seen: DeclarationBlock.Seen = .empty;
        defer seen.deinit(testing.allocator);
        var inside: BlockText = .{ .text = text.items };
        const stop = try together.addTexts(options, &inside, &seen);

        var single: DeclarationBlock = .init(testing.allocator);
        defer single.deinit();
        var beside: BlockText = .{ .text = text.items };
        const last = while (true) switch (beside.next()) {
            .declaration => |written| try single.addWritten(options, written, null),
            else => |other| break other,
        };
        try testing.expectEqualStrings(@tagName(last), @tagName(stop));
        try testing.expectEqual(beside.at, inside.at);
        try testing.expectEqual(single.length(), together.length());
        try testing.expect(together.interchangeable(&single));
        try testing.expectEqual(single.kind, together.kind);
        var again: DeclarationBlock.Seen = .empty;
        defer again.deinit(testing.allocator);
        again.readAgain(&together);
        try testing.expectEqual(again.longhands, seen.longhands);
        if (stop != .end) continue;
        whole += 1;
        var tokens = try DeclarationBlock.parse(options, text.items[0..inside.at]);
        defer tokens.deinit();
        try testing.expect(together.interchangeable(&tokens));
    }
    try testing.expect(whole > 1_000);
}
