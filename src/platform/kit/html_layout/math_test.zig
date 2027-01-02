//! Formulas (MathML Core 3): what stands where. The text is Ahem's at 10 px: each letter is a square that goes 8 px over the baseline and 2 px under it.

const std = @import("std");
const testing = std.testing;
const test_page = @import("test_page.zig");

test "a token is as high as its letters, wherever a line would have them, and a row has its parts by one baseline (3.2.1.1, 3.3.1.2)" {
    try test_page.expectBrowser(&.{
        .{
            .what = "a formula on a line of its own",
            .page =
            \\<math t=m><mi t=a>x</mi><mn t=b>12</mn></math>
            ,
            .browser = "m=0,0,30,10 | a=0,0,10,10 | b=10,0,20,10",
        },
        .{
            .what = "a line that is higher than the letters",
            .page =
            \\<math t=m style="line-height:3"><mi t=a>x</mi></math>
            ,
            .browser = "m=0,0,10,10 | a=0,0,10,10",
        },
        .{
            .what = "letters of two sizes",
            .page =
            \\<math t=m><mi t=a>x</mi><mi t=b style="font-size:20px">x</mi><mi t=c>x</mi></math>
            ,
            .browser = "m=0,0,40,20 | a=0,8,10,10 | b=10,0,20,20 | c=30,8,10,10",
        },
        .{
            .what = "rows in rows",
            .page =
            \\<math t=m><mrow t=a><mi>x</mi><mrow t=b><mi>x</mi><mi t=c>xx</mi></mrow></mrow><mn t=d>1</mn></math>
            ,
            .browser = "m=0,0,50,10 | a=0,0,40,10 | b=10,0,30,10 | c=20,0,20,10 | d=40,0,10,10",
        },
        .{
            .what = "nothing in it",
            .page =
            \\<math t=m><mi t=a></mi><mrow t=b></mrow></math>
            ,
            .browser = "m=0,8,0,0 | a=0,8,0,0 | b=0,8,0,0",
        },
        .{
            .what = "white space between the parts",
            .page = "<math t=m>\n  <mi t=a>x</mi>\n  <mi t=b> x </mi>\n</math>",
            .browser = "m=0,0,20,10 | a=0,0,10,10 | b=10,0,10,10",
        },
    });
}

test "text and HTML right in a row stand in it" {
    try test_page.expectBrowser(&.{
        .{
            .what = "a text",
            .page =
            \\<math t=m><mi t=a>x</mi>xx<mi t=b>x</mi></math>
            ,
            .browser = "m=0,0,40,10 | a=0,0,10,10 | b=30,0,10,10",
        },
        .{
            .what = "a block without a baseline, and one with lines",
            .page =
            \\<math t=m><div t=a style="width:20px;height:30px"></div><mi t=b>x</mi><div t=c>AA</div></math>
            ,
            .browser = "m=0,0,50,32 | a=0,0,20,30 | b=20,22,10,10 | c=30,22,20,10",
        },
        .{
            .what = "what floats does not",
            .page =
            \\<math t=m><mi t=a>x</mi><div t=b style="float:right;width:20px;height:5px"></div></math>
            ,
            .browser = "m=0,0,30,10 | a=0,0,10,10 | b=10,3,20,5",
        },
        .{
            .what = "blocks in a token",
            .page =
            \\<math t=m><mtext t=a><div>A</div><div t=b>A</div></mtext><mi t=c>x</mi></math>
            ,
            .browser = "m=0,0,20,20 | a=0,0,10,20 | b=0,10,10,10 | c=10,0,10,10",
        },
    });
}

test "margins, borders and paddings are around each part, and no margin is one with another (3.1.2)" {
    try test_page.expectBrowser(&.{
        .{
            .what = "all three, of a token",
            .page =
            \\<math t=m><mi t=a>x</mi><mi t=b style="margin:1px 2px 3px 4px;border:5px solid;padding:6px 7px 8px 9px">x</mi></math>
            ,
            .browser = "m=0,0,52,38 | a=0,12,10,10 | b=14,1,36,34",
        },
        .{
            .what = "margins in one another",
            .page =
            \\<math t=m><mrow t=a style="margin:5px"><mrow t=b style="margin:5px"><mi>x</mi></mrow></mrow></math>
            ,
            .browser = "m=0,0,30,30 | a=5,5,20,20 | b=10,10,10,10",
        },
        .{
            .what = "a size of its own",
            .page =
            \\<math t=m><mrow t=a style="width:50px;height:40px"><mi t=b>x</mi></mrow><mi t=c>x</mi></math>
            ,
            .browser = "m=0,0,60,40 | a=0,0,50,40 | b=0,0,10,10 | c=50,0,10,10",
        },
        .{
            .what = "a least width and a largest one",
            .page =
            \\<math t=m><mrow t=a style="min-width:30px"><mi t=b>x</mi></mrow><mrow t=c style="max-width:5px"><mi t=d>x</mi></mrow></math>
            ,
            .browser = "m=0,0,35,10 | a=0,0,30,10 | b=0,0,10,10 | c=30,0,5,10 | d=30,0,10,10",
        },
    });
}

test "a formula of a block is in the middle of it, and one that goes from right to left the other way round" {
    try test_page.expectBrowser(&.{
        .{
            .what = "display block",
            .page =
            \\<math t=m display=block><mi t=a>x</mi><mi t=b>x</mi></math>
            ,
            .browser = "m=0,0,400,10 | a=190,0,10,10 | b=200,0,10,10",
        },
        .{
            .what = "wider than there is room",
            .page =
            \\<math t=m display=block style="width:10px"><mi t=a>xx</mi></math>
            ,
            .browser = "m=0,0,10,10 | a=0,0,20,10",
        },
        .{
            .what = "right to left",
            .page =
            \\<math t=m dir=rtl><mi t=a>x</mi><mi t=b style="margin-left:5px">xx</mi></math>
            ,
            .browser = "m=0,0,35,10 | a=25,0,10,10 | b=5,0,20,10",
        },
        .{
            .what = "right to left and wider than it is",
            .page =
            \\<math t=m><mrow dir=rtl t=a style="width:10px;margin-left:30px"><mi t=b>xx</mi></mrow></math>
            ,
            .browser = "m=0,0,40,10 | a=30,0,10,10 | b=20,0,20,10",
        },
    });
}

test "an mspace is as large as it says, and an mpadded says where its contents stand in it (3.2.5, 3.3.6)" {
    try test_page.expectBrowser(&.{
        .{
            .what = "space",
            .page =
            \\<math t=m><mi t=a>x</mi><mspace t=b width=20px height=15px depth=5px></mspace></math>
            ,
            .browser = "m=0,0,30,20 | a=0,7,10,10 | b=10,0,20,20",
        },
        .{
            .what = "space with a border",
            .page =
            \\<math t=m><mi t=a>x</mi><mspace t=b width=20px height=15px style="border:1px solid"></mspace></math>
            ,
            .browser = "m=0,0,32,18 | a=0,8,10,10 | b=10,0,22,17",
        },
        .{
            .what = "what is in a space has no box",
            .page =
            \\<math t=m><mspace t=b width=20px height=15px><mi t=a>x</mi></mspace></math>
            ,
            .browser = "m=0,0,20,15 | b=0,0,20,15 | a=0,0,0,0",
        },
        .{
            .what = "padded, nothing said",
            .page =
            \\<math t=m><mpadded t=a><mi t=b>x</mi><mi>x</mi></mpadded></math>
            ,
            .browser = "m=0,0,20,10 | a=0,0,20,10 | b=0,0,10,10",
        },
        .{
            .what = "padded, all said",
            .page =
            \\<math t=m><mpadded t=a width=50px height=30px depth=20px lspace=5px voffset=10px><mi t=b>x</mi></mpadded><mi t=c>x</mi></math>
            ,
            .browser = "m=0,0,60,50 | a=0,0,50,50 | b=5,12,10,10 | c=50,22,10,10",
        },
        .{
            .what = "padded from the right, and lower than the line",
            .page =
            \\<math t=m><mpadded t=a dir=rtl width=50px lspace=5px voffset=-3px><mi t=b>x</mi></mpadded></math>
            ,
            .browser = "m=0,0,50,10 | a=0,0,50,10 | b=35,3,10,10",
        },
    });
}

test "a formula in a flex item, a float, a cell and a box of its contents' width is as wide as its parts" {
    try test_page.expectBrowser(&.{
        .{
            .what = "float",
            .page =
            \\<div t=m style="float:left"><math><mi>x</mi><mrow style="margin:0 5px"><mn>12</mn></mrow></math></div>
            ,
            .browser = "m=0,0,40,10",
        },
        .{
            .what = "flex",
            .page =
            \\<div style="display:flex"><math t=m><mi>x</mi><mspace width=5px></mspace><mi>x</mi></math><div t=a>A</div></div>
            ,
            .browser = "m=0,0,25,10 | a=25,0,10,10",
        },
        .{
            .what = "cell",
            .page =
            \\<table t=m><tr><td><math t=a><mpadded width=30px><mi>x</mi></mpadded></math></td></tr></table>
            ,
            .browser = "m=0,0,36,16 | a=3,3,30,10",
        },
        .{
            .what = "max-content",
            .page =
            \\<math t=m><mrow t=a style="width:max-content;padding:1px"><mi>x</mi><mi>xx</mi></mrow></math>
            ,
            .browser = "m=0,0,32,12 | a=0,0,32,12",
        },
    });
}

test "what is positioned in a formula takes no room, and begins where the contents do" {
    try test_page.expectBrowser(&.{
        .{
            .what = "absolute",
            .page =
            \\<math t=m style="padding:3px"><mi t=a>x</mi><mi t=b style="position:absolute">xx</mi><mi t=c>x</mi></math>
            ,
            .browser = "m=0,0,26,16 | a=3,3,10,10 | b=3,3,20,10 | c=13,3,10,10",
        },
        .{
            .what = "relative",
            .page =
            \\<math t=m><mi t=a style="position:relative;left:5px;top:5px">x</mi><mi t=b>x</mi></math>
            ,
            .browser = "m=0,0,20,10 | a=5,5,10,10 | b=10,0,10,10",
        },
    });
}

test "an operator has its spaces on both sides, by where it stands and by what its attributes say (3.2.4.2, 3.3.1.2)" {
    try test_page.expectBrowser(&.{
        .{
            .what = "between two",
            .page =
            \\<math t=m><mi t=a>x</mi><mo t=o>+</mo><mi t=b>x</mi></math>
            ,
            .browser = "m=0,0,34.438,10 | a=0,0,10,10 | o=12.219,0,10,10 | b=24.438,0,10,10",
        },
        .{
            .what = "before and behind",
            .page =
            \\<math t=m><mo t=o>+</mo><mi t=a>x</mi><mo t=p>!</mo></math>
            ,
            .browser = "m=0,0,30,10 | o=0,0,10,10 | a=10,0,10,10 | p=20,0,10,10",
        },
        .{
            .what = "what is space is a child as any other, but is not counted",
            .page =
            \\<math t=m><mspace width=5px></mspace><mtext t=a>x</mtext><mo t=o>+</mo><mi t=b>x</mi></math>
            ,
            .browser = "m=0,0,39.438,10 | a=5,0,10,10 | o=17.219,0,10,10 | b=29.438,0,10,10",
        },
        .{
            .what = "a row of one operator is one",
            .page =
            \\<math t=m><mi t=a>x</mi><mrow t=r><mspace width=5px></mspace><mo t=o>+</mo></mrow><mi t=b>x</mi></math>
            ,
            .browser = "m=0,0,39.438,10 | a=0,0,10,10 | r=12.219,0,15,10 | o=17.219,0,10,10 | b=29.438,0,10,10",
        },
        .{
            .what = "what the dictionary has not",
            .page =
            \\<math t=m><mi t=a>x</mi><mo t=o>xx</mo><mi t=b>x</mi></math>
            ,
            .browser = "m=0,0,45.547,10 | a=0,0,10,10 | o=12.766,0,20,10 | b=35.547,0,10,10",
        },
        .{
            .what = "by its attributes",
            .page =
            \\<math t=m><mi t=a>x</mi><mo t=o lspace=5px rspace=50%>+</mo><mi t=b>x</mi><mo t=p form=prefix>-</mo><mi t=c>x</mi></math>
            ,
            .browser = "m=0,0,56.109,10 | a=0,0,10,10 | o=15,0,10,10 | b=26.109,0,10,10 | p=36.109,0,10,10 | c=46.109,0,10,10",
        },
        .{
            .what = "right to left",
            .page =
            \\<math t=m dir=rtl><mi t=a>x</mi><mo t=o lspace=5px rspace=1px>+</mo><mi t=b>x</mi></math>
            ,
            .browser = "m=0,0,36,10 | a=26,0,10,10 | o=11,0,10,10 | b=0,0,10,10",
        },
        .{
            .what = "in a width of its contents",
            .page =
            \\<div t=m style="float:left"><math><mi>x</mi><mo>+</mo><mi>x</mi></math></div>
            ,
            .browser = "m=0,0,34.438,10",
        },
    });
}

test "a part of a formula that is out of its flow stands in no row: an operator alone in it is one of its own, and not one that nobody says anything of (GitHub #2655)" {
    const alone = (try placesIn(1, "<div><math><mrow t=m><mo>{</mo></mrow></math></div>", .{"m"}))[0];
    for ([_][]const u8{ "position:absolute", "position:fixed" }) |style| {
        var buffer: [256]u8 = undefined;
        const own = (try placesIn(1, try std.fmt.bufPrint(&buffer, "<div><math><mi>x</mi><mrow t=m style=\"{s}\"><mo>{{</mo></mrow></math></div>", .{style}), .{"m"}))[0];
        try testing.expectEqual(alone.width, own.width);
        try testing.expectEqual(alone.height, own.height);
    }
}

test "an operator alone in a formula within a formula has the form of where that stands, as in any row (3.2.4.1, 3.2.4.2)" {
    // (Behind a letter a bar has no spaces, which a `<math>` would add once more; between two it has.)
    const in_row = (try placesIn(1, "<math t=m><mi>x</mi><mrow><mo>|</mo></mrow></math>", .{"m"}))[0];
    const in_formula = (try placesIn(1, "<math t=m><mi>x</mi><math><mo>|</mo></math></math>", .{"m"}))[0];
    try testing.expectEqual(in_row, in_formula);
}

test "a formula that is an arrow with something over it and nothing else has the spaces that its attributes say, and an operator that is bare or has a script those of the dictionary" {
    const row = struct {
        fn widthOf(markup: []const u8) !f64 {
            return (try placesIn(1, markup, .{"m"}))[0].width;
        }
    };
    const space = 2 * 2.7777777;
    try testing.expectApproxEqAbs(40, try row.widthOf("<math t=m><mover><mo stretchy=false>=</mo><mi>xxxx</mi></mover></math>"), 0.01);
    try testing.expectApproxEqAbs(40, try row.widthOf("<math t=m><mrow><msup><munder><mo stretchy=false>=</mo><mi>xxxx</mi></munder><mi></mi></msup></mrow></math>"), 1);
    try testing.expectApproxEqAbs(47, try row.widthOf("<math t=m><mover><mo stretchy=false lspace=3px rspace=4px>=</mo><mi>xxxx</mi></mover></math>"), 0.01);
    try testing.expectApproxEqAbs(50 + space, try row.widthOf("<math t=m><mi>x</mi><mover><mo stretchy=false>=</mo><mi>xxxx</mi></mover></math>"), 0.01);
    try testing.expectApproxEqAbs(10 + space, try row.widthOf("<math t=m><mo>=</mo></math>"), 0.01);
    try testing.expectApproxEqAbs(10 + space, try row.widthOf("<math t=m><mrow><mo>=</mo></mrow></math>"), 0.01);
    // (A script behind it takes some of the room itself.)
    try testing.expectApproxEqAbs(10 + space, try row.widthOf("<math t=m><msub><mo>=</mo><mspace></mspace></msub></math>"), 1);
}

test "parentheses are as high as what is between them, about the axis of the formula, and no lower than their letters (3.2.4.3, 3.3.1.1)" {
    var page = try test_page.Page.init(
        \\<math t=m><mo t=a>(</mo><mspace t=s width=10px height=60px depth=10px></mspace><mo t=b>)</mo><mrow t=r><mo t=c>[</mo><mi>x</mi><mo t=d stretchy=false>]</mo></mrow></math>
    , "");
    defer page.deinit();
    const a = try page.rect(page.node("a"));
    const s = try page.rect(page.node("s"));
    const b = try page.rect(page.node("b"));
    const c = try page.rect(page.node("c"));
    // They cover it, each of them as far over the axis, which is 4 px over the baseline (half of the height of an "x" in this font), as under it.
    try testing.expect(a.height >= 2 * (60 - 4) - 0.1 and a.height < 130);
    try testing.expectEqual(a.height, b.height);
    try testing.expect(a.y < s.y + 0.1 and a.y + a.height > s.y + s.height);
    const axis = s.y + 60 - 4;
    try testing.expectApproxEqAbs(axis, a.y + a.height / 2, 0.05);
    try testing.expect(a.width > 3 and a.width < 20);
    try testing.expectApproxEqAbs(a.width, s.x, 0.001);
    // What is in another row is no matter of theirs, and one that does not stretch is its text.
    try testing.expect(c.height >= 10 and c.height < 20);
    try testing.expectEqual(10, (try page.rect(page.node("d"))).height);
}

test "an operator grows no further than its largest size, and not below its least" {
    for ([_]struct { []const u8, [2]f64 }{
        .{ "<math><mo t=a maxsize=30px>(</mo><mspace height=60px></mspace></math>", .{ 29, 40 } },
        .{ "<math><mo t=a minsize=50px>(</mo><mspace height=10px></mspace></math>", .{ 50, 60 } },
        .{ "<math><mo t=a minsize=50px>(</mo></math>", .{ 50, 60 } },
        .{ "<math><mo t=a>(</mo></math>", .{ 8, 12 } },
        .{ "<math><mo t=a symmetric=false>(</mo><mspace height=60px></mspace></math>", .{ 60, 70 } },
    }) |case| {
        var page = try test_page.Page.init(case[0], "");
        defer page.deinit();
        const height = (try page.rect(page.node("a"))).height;
        if (height < case[1][0] or height > case[1][1]) {
            std.debug.print("{s}: {d}\n", .{ case[0], height });
            return error.TestUnexpectedResult;
        }
    }
}

test "a sum is large where there is room for a formula, and no larger than its text in a line of it" {
    var page = try test_page.Page.init("<math t=m display=block><mo t=a>\u{2211}</mo><mo t=b largeop=false>\u{2211}</mo></math>", "");
    defer page.deinit();
    const a = try page.rect(page.node("a"));
    const b = try page.rect(page.node("b"));
    try testing.expect(a.height > 12 and a.height > b.height);
}

/// Where the boxes called `names` are, and the formula's, from the corner of that.
fn placesIn(comptime count: usize, markup: []const u8, names: [count][]const u8) ![count]@import("platform").Rect {
    var page = try test_page.Page.init(markup, "");
    defer page.deinit();
    const from = try page.rect(page.node("m"));
    var out: [count]@import("platform").Rect = undefined;
    for (&out, names) |*own, name| {
        own.* = try page.rect(page.node(name));
        own.x -= from.x;
        own.y -= from.y;
    }
    return out;
}

test "a fraction has its two parts in the middle of it, one over the axis and one under it, and three are a row (3.3.2)" {
    const own = try placesIn(3, "<math><mfrac t=m><mn t=a>1</mn><mn t=b>123</mn></mfrac></math>", .{ "m", "a", "b" });
    try testing.expectEqual(30, own[0].width);
    try testing.expectEqual(10, own[1].x);
    try testing.expectEqual(0, own[2].x);
    try testing.expect(own[1].y + own[1].height <= own[2].y);
    const wide = try placesIn(2, "<math><mfrac t=m style=\"width:50px\"><mn t=a>1</mn><mn>123</mn></mfrac></math>", .{ "m", "a" });
    try testing.expectEqual(20, wide[1].x);
    const row = try placesIn(3, "<math><mfrac t=m><mn t=a>1</mn><mn t=b>12</mn><mn>1</mn></mfrac></math>", .{ "m", "a", "b" });
    try testing.expectEqual(40, row[0].width);
    try testing.expectEqual(row[1].y, row[2].y);
}

test "a root has its sign before what is in it, as high as that, and its index before the sign (3.3.3)" {
    const low = try placesIn(2, "<math><msqrt t=m><mi t=a>x</mi><mi>x</mi></msqrt></math>", .{ "m", "a" });
    const high = try placesIn(2, "<math><msqrt t=m><mspace t=a width=20px height=60px></mspace></msqrt></math>", .{ "m", "a" });
    // The sign is wider than nothing, and there is room over the base for the bar.
    try testing.expect(low[1].x > 3 and low[1].x < 15 and low[1].y > 1);
    try testing.expectApproxEqAbs(low[0].width, low[1].x + 20, 0.001);
    try testing.expect(high[1].y > 1 and high[0].height >= 60);
    const index = try placesIn(3, "<math><mroot t=m><mi t=a>x</mi><mn t=b>3</mn></mroot></math>", .{ "m", "a", "b" });
    try testing.expect(index[2].x >= 0 and index[2].x < index[1].x and index[2].y < index[1].y);
    const rtl = try placesIn(2, "<math><msqrt t=m dir=rtl><mi t=a>x</mi></msqrt></math>", .{ "m", "a" });
    try testing.expectEqual(0, rtl[1].x);
}

/// The picture of `markup`. Nothing of its page is painted but what the layout has itself: each letter as a square, or as one with `in_letters`.
fn pictureOf(markup: []const u8, in_letters: bool) !@import("platform").display_list.Owned {
    const TestTree = @import("test_tree.zig").TestTree;
    const platform = @import("platform");
    var page = try test_page.Page.init(markup, "");
    defer page.deinit();
    var source = page.tree.source();
    source.paint = struct {
        fn nothing(_: ?*anyopaque, _: platform.LayoutNode, _: *const platform.BoxToPaint, _: *platform.display_list.Builder) callconv(.c) i32 {
            return 0;
        }
    }.nothing;
    page.layout.setSource(source);
    if (in_letters) for (page.tree.nodes.items) |*node| {
        node.style.font_family_len = 0;
        node.style.font_generic = .serif;
    };
    var builder: platform.display_list.Builder = .init(testing.allocator);
    defer builder.deinit();
    try testing.expect(try page.layout.displayList(TestTree.document, .{ .width = 800, .height = 600 }, &builder));
    return builder.finish(.{ .x = 800, .y = 600 });
}

/// How often `what` is a word of the picture of `markup`.
fn paintedIn(markup: []const u8, what: []const u8) !usize {
    var list = try pictureOf(markup, false);
    defer list.deinit();
    var said: std.Io.Writer.Allocating = .init(testing.allocator);
    defer said.deinit();
    try @import("platform").display_list.write(&list.list, &said.writer);
    return std.mem.count(u8, said.written(), what);
}

/// What the letters of the picture of `markup` say, in the order of painting, a space between two that are drawn one by one; and how many pieces show all of a text together, in which every one says it.
fn saidIn(markup: []const u8, out: *std.Io.Writer) !usize {
    const dl = @import("platform").display_list;
    var list = try pictureOf(markup, true);
    defer list.deinit();
    var together: usize = 0;
    for (list.list.commandsOf(list.list.main)) |command| switch (list.list.item(command)) {
        .glyphs => |run| {
            try out.print("{s}{s}", .{ if (out.end == 0) "" else " ", list.list.textOf(run.text) });
            const starts = dl.some(list.list.tables.glyph_text, run.glyphs);
            if (starts.len > 1 and std.mem.allEqual(u32, starts, 0)) together += starts.len;
        },
        else => {},
    };
    return together;
}

test "who reads the letters as they were painted, as a PDF's readers do, has a root before what is in it, and a sign of several pieces as one character" {
    var buffer: [256]u8 = undefined;
    for ([_][2][]const u8{
        .{ "<div>a</div><math t=m display=block><mi>x</mi><msqrt><mi>y</mi></msqrt><mi>z</mi></math><div>b</div>", "a x \u{221A} y z b" },
        .{ "<div>a<math t=m><mi>x</mi><mroot><mi>y</mi><mn>3</mn></mroot><msqrt><msqrt><mi>z</mi></msqrt></msqrt></math>b</div>", "a x \u{221A} y 3 \u{221A} \u{221A} z b" },
    }) |one| {
        var out: std.Io.Writer = .fixed(&buffer);
        _ = try saidIn(one[0], &out);
        try testing.expectEqualStrings(one[1], out.buffered());
    }
    var out: std.Io.Writer = .fixed(&buffer);
    try testing.expect(try saidIn("<math t=m><mo>(</mo><mspace width=20px height=200px></mspace></math>", &out) > 2);
    try testing.expectEqualStrings("(", out.buffered());
}

test "a root is drawn with its sign and its bar, and from right to left the sign is the other way round (3.3.3.1)" {
    const base = "<mspace width=20px height=40px></mspace></msqrt></math>";
    try testing.expectEqual(1, try paintedIn("<math t=m><msqrt>" ++ base, "glyphs"));
    try testing.expectEqual(1, try paintedIn("<math t=m><msqrt>" ++ base, "fill_rect"));
    try testing.expectEqual(0, try paintedIn("<math t=m><msqrt>" ++ base, "transform"));
    try testing.expectEqual(1, try paintedIn("<math t=m><msqrt dir=rtl>" ++ base, "transform"));
}

test "a sign that grew is drawn once, and parentheses are as high as the table between them" {
    try testing.expectEqual(2, try paintedIn("<math t=m><mo>(</mo><mspace width=20px height=40px></mspace><mo>)</mo></math>", "glyphs"));
    const own = try placesIn(3, "<math t=m><mo t=a>(</mo><mtable t=b><mtr><mtd><mi>x</mi></mtd></mtr><mtr><mtd><mi>x</mi></mtd></mtr><mtr><mtd><mi>x</mi></mtd></mtr></mtable><mo t=c>)</mo></math>", .{ "a", "b", "c" });
    for ([_]usize{ 0, 2 }) |i| try testing.expect(own[i].height >= own[1].height - 0.01 and own[i].height < 1.3 * own[1].height);
}

test "operators that nothing but such stands beside are as high as one another, with the space that is beside one, and without what is over it" {
    const alone = try placesIn(1, "<math t=m><mo t=a>\u{2191}</mo></math>", .{"a"});
    const over = try placesIn(1, "<math t=m><mover><mo t=a>\u{2191}</mo><mspace width=5px height=50px></mspace></mover></math>", .{"a"});
    const beside = try placesIn(1, "<math t=m><mrow><mo t=a>\u{2191}</mo><mspace width=1px height=50px></mspace></mrow></math>", .{"a"});
    try testing.expectApproxEqAbs(alone[0].height, over[0].height, 0.01);
    try testing.expect(beside[0].height >= 50);
    const inside = try placesIn(1, "<math t=m><mrow><mspace width=1px></mspace><mrow><mover><mo t=a>\u{2191}</mo><mspace width=5px height=50px></mspace></mover></mrow></mrow></math>", .{"a"});
    try testing.expectApproxEqAbs(alone[0].height, inside[0].height, 0.01);
}

test "scripts stand behind their base, and over it and under it where they are its limits (3.4)" {
    const own = try placesIn(4, "<math><msubsup t=m><mi t=a>x</mi><mn t=b>1</mn><mn t=c>22</mn></msubsup></math>", .{ "m", "a", "b", "c" });
    for (own[2..]) |*script| try testing.expectEqual(10, script.x);
    try testing.expect(own[3].y < own[1].y and own[2].y > own[1].y and own[3].y + own[3].height <= own[2].y);
    const limits = try placesIn(4, "<math><munderover t=m><mi t=a>xx</mi><mn t=b>1</mn><mn t=c>2222</mn></munderover></math>", .{ "m", "a", "b", "c" });
    try testing.expectEqual(40, limits[0].width);
    try testing.expectEqual([3]f64{ 10, 15, 0 }, .{ limits[1].x, limits[2].x, limits[3].x });
    try testing.expect(limits[3].y + limits[3].height <= limits[1].y and limits[2].y >= limits[1].y + limits[1].height);
    // An arrow over a base is as wide as that.
    const arrow = try placesIn(3, "<math><mover t=m><mspace t=a width=80px height=10px></mspace><mo t=b>\u{2192}</mo></mover></math>", .{ "m", "a", "b" });
    try testing.expectApproxEqAbs(80, arrow[2].width, 2);
    // The limits of a sum that is in a line of text are its scripts.
    const moved = try placesIn(2, "<math><munder t=m><mo>\u{2211}</mo><mi t=b>x</mi></munder></math>", .{ "m", "b" });
    const shown = try placesIn(2, "<math display=block><munder t=m><mo>\u{2211}</mo><mi t=b>x</mi></munder></math>", .{ "m", "b" });
    try testing.expectApproxEqAbs(moved[0].width, moved[1].x + 10 + 0.4, 0.5);
    try testing.expect(shown[1].x + 10 < shown[0].width + 0.001 and shown[1].y > shown[0].height - 20);
}

test "a table has the middle of its height on the axis of the formula, and the parts of a cell stand in a row (3.5)" {
    try test_page.expectBrowser(&.{
        .{
            .what = "a table of letters",
            .page =
            \\<math t=m><mi t=a>x</mi><mtable t=t><mtr><mtd t=c><mi t=b>x</mi><mi t=d>xx</mi></mtd><mtd t=e><mn t=f>1</mn></mtd></mtr><mtr><mtd t=g><mn t=h>1</mn></mtd><mtd t=i><mn t=j>333</mn></mtd></mtr></mtable></math>
            ,
            .browser = "m=0,0,86,36 | a=0,14,10,10 | t=10,0,76,36 | c=10,0,38,18 | b=14,4,10,10 | d=24,4,20,10 | e=48,0,38,18 | f=62,4,10,10 | g=10,18,38,18 | h=24,22,10,10 | i=48,18,38,18 | j=52,22,30,10",
        },
        .{
            .what = "a cell over two columns, and one over two rows",
            .page =
            \\<math t=m><mtable t=t><mtr><mtd t=a columnspan=2><mn>1</mn></mtd><mtd t=b rowspan=2><mn t=h>1</mn></mtd></mtr><mtr><mtd t=c><mn>22</mn></mtd><mtd t=d><mn>333</mn></mtd></mtr></mtable></math>
            ,
            .browser = "m=0,0,84,36 | t=0,0,84,36 | a=0,0,66,18 | b=66,0,18,36 | h=70,4,10,10 | c=0,18,28,18 | d=28,18,38,18",
        },
        .{
            .what = "a cell with a row that is higher",
            .page =
            \\<math t=m><mtable t=t><mtr><mtd t=a><mspace t=b width=10px height=30px depth=10px></mspace><mi t=c>x</mi></mtd><mtd t=d><mi t=e>x</mi></mtd></mtr></mtable><mi t=f>x</mi></math>
            ,
            .browser = "m=0,0,56,48 | t=0,0,46,48 | a=0,0,28,48 | b=4,4,10,40 | c=14,26,10,10 | d=28,0,18,48 | e=32,26,10,10 | f=46,20,10,10",
        },
    });
}

test "a slanted or a bold letter of a formula is as wide as that of the slanted or the bold face, and one that no font has is its plain letter" {
    const text_metrics = @import("text_metrics.zig");
    const face = &text_metrics.liberation_serif;
    for ([_]struct { u21, u21, *const text_metrics.Face }{
        .{ 0x1D465, 'x', &text_metrics.liberation_serif_italic },
        .{ 0x1D7CF, '1', &text_metrics.liberation_serif_bold },
        .{ 0x1D63D, 'B', &text_metrics.liberation_sans_bold_italic },
        .{ 0x1D6FC, 0x3B1, &text_metrics.liberation_serif_italic },
    }) |row| {
        try testing.expectEqual(text_metrics.unitsOf(row[2], row[1]), text_metrics.unitsOf(face, row[0]));
        try testing.expectEqual(text_metrics.coveredBy(row[2], row[1]), text_metrics.coveredBy(face, row[0]));
    }
    // Drawn in the same: no frame for what nobody has, which a letter of script, Fraktur or double-struck ones is here.
    const platform = @import("platform");
    const text_writer = @import("text_writer.zig");
    var files: text_writer.Files = .{ .allocator = testing.allocator };
    defer files.deinit();
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var to: platform.display_list.Builder = .init(testing.allocator);
    defer to.deinit();
    var writer: text_writer.Writer = .{ .to = &to, .scratch = arena.allocator(), .kept = arena.allocator(), .files = &files };
    const style: platform.LayoutStyle = .{ .font_generic = .serif, .font_size = 20 };
    for ([_][]const u8{ "\u{1D465}", "\u{1D49C}", "\u{1D504}", "\u{1D538}" }) |text| {
        const own = try writer.covers(&style, text);
        try testing.expect(own.one.?.id != 0 and own.over.? > 5);
    }
    // The font that says the lengths of a formula is the one for formulas where the style asks for `math` first.
    for ([_]struct { []const u8, bool }{ .{ "math", true }, .{ "Nobody's,math", true }, .{ "Times New Roman,math", false }, .{ "", false } }) |row| {
        var asked = style;
        asked.font_generic = .serif;
        @memcpy(asked.font_family[0..row[0].len], row[0]);
        asked.font_family_len = @intCast(row[0].len);
        try testing.expectEqual(row[1], (try writer.firstOf(&asked)).?.file == try writer.signsOf());
        // And no less once the list is settled, which is how each style comes here from a page.
        text_metrics.settleFamilies(&asked);
        try testing.expectEqual(row[1], (try writer.firstOf(&asked)).?.file == try writer.signsOf());
    }
}
