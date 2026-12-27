//! The style sheets of an SVG picture (GitHub #1566). The library that draws these pictures took a declaration for an attribute, whatever its name was, and so a
//! class whose style names the class was read for ever, and the browser ended. Crane reads the styles itself now, and gives each element what CSS gives it: the
//! answers here are those of Chrome 159, Firefox 161 and Safari 27.3, which were asked for each of these drawings.

const std = @import("std");
const platform = @import("platform");
const checks = @import("img171_picture_checks.zig");
const testing = std.testing;

const svg: checks.Format = .{ .mime = "image/svg+xml", .dir = "", .extension = "svg" };
const head = "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"20\" height=\"20\">";
const lime: [4]u8 = .{ 0, 255, 0, 255 };
const black: [4]u8 = .{ 0, 0, 0, 255 };

/// The color of the picture's middle, where a square stands.
fn color(text: []const u8) ![4]u8 {
    const image = try svg.decode(testing.allocator, text, checks.limits);
    defer image.free(testing.allocator);
    try testing.expectEqual(platform.ImageDecodeStatus.complete, image.status);
    try testing.expectEqual([2]u32{ 20, 20 }, [2]u32{ image.width, image.height });
    return image.pixels.slice()[(10 * 20 + 10) * 4 ..][0..4].*;
}

fn expectColor(content: []const u8, is: [4]u8) !void {
    const text = try std.mem.concat(testing.allocator, u8, &.{ head, content, "</svg>" });
    defer testing.allocator.free(text);
    errdefer std.debug.print("{s}\n", .{content[0..@min(content.len, 300)]});
    try testing.expectEqual(is, try color(text));
}

/// A square that covers the picture, with these attributes.
fn square(comptime with: []const u8) []const u8 {
    return "<rect width=\"20\" height=\"20\" " ++ with ++ "/>";
}

/// On a thread whose stack is a thirtieth of a browser's: how deep a reader calls itself is no choice of the picture's.
fn onSmallStack(comptime function: anytype, arguments: anytype) !void {
    var result: @typeInfo(@TypeOf(function)).@"fn".return_type.? = {};
    const run = struct {
        fn run(to: *@TypeOf(result), with: @TypeOf(arguments)) void {
            to.* = @call(.auto, function, with);
        }
    }.run;
    (try std.Thread.spawn(.{ .stack_size = 512 << 10 }, run, .{ &result, arguments })).join();
    return result;
}

test "a class whose style names a class is read once, and a declaration that is no property says nothing" {
    for (comptime [_][]const u8{
        "<style>.a{class:a;fill:lime}</style><g class=\"a\">" ++ square("") ++ "</g>",
        "<style>.a{fill:lime;style:class:a}</style><g class=\"a\">" ++ square("") ++ "</g>",
        "<style>.a{class:b;fill:lime}.b{class:a;fill:red}</style><g class=\"a\">" ++ square("") ++ "</g>",
        "<style>.a{class:a;fill:lime}</style><g style=\"class:a\"><g fill=\"lime\">" ++ square("") ++ "</g></g>",
        square("style=\"style:fill:red;fill:lime;d:M0 0\""),
    }) |content| try onSmallStack(expectColor, .{ content, lime });
}

test "classes that name each other in a long row are as many styles of their own" {
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(testing.allocator);
    try text.appendSlice(testing.allocator, "<style>");
    for (0..50_000) |i| try text.print(testing.allocator, ".c{d}{{class:c{d}}}", .{ i, i + 1 });
    try text.appendSlice(testing.allocator, ".c50000{fill:lime}</style><g class=\"c0\">" ++ comptime square("") ++ "</g>");
    try onSmallStack(expectColor, .{ text.items, black });
}

/// Whatever becomes of the picture: it is read to its end, or left.
fn readAnyway(text: []const u8) !void {
    const image = svg.decode(testing.allocator, text, checks.limits) catch |err| return testing.expectEqual(error.Corrupt, err);
    image.free(testing.allocator);
}

test "what stands in itself ten thousand times does not make the reader call itself as often" {
    const Nest = struct { before: []const u8, open: []const u8, middle: []const u8, close: []const u8, after: []const u8 };
    for ([_]Nest{
        // Groups, elements that are not SVG's, what is not drawn, and the words of a document type.
        .{ .before = head, .open = "<g>", .middle = "", .close = "</g>", .after = "</svg>" },
        .{ .before = head, .open = "<x xmlns=\"y\">", .middle = "", .close = "</x>", .after = "</svg>" },
        .{ .before = head, .open = "<mask>", .middle = "", .close = "</mask>", .after = "</svg>" },
        .{ .before = "<!DOCTYPE svg [<!ELEMENT a ", .open = "(", .middle = "a", .close = ")", .after = ">]>" ++ head ++ "</svg>" },
        .{ .before = head ++ "<style>", .open = ".a{", .middle = "", .close = "}", .after = "</style></svg>" },
        .{ .before = head ++ "<g transform=\"", .open = "scale(", .middle = "1", .close = ")", .after = "\"/></svg>" },
        .{ .before = head ++ "<g style=\"", .open = "style:", .middle = "fill:red", .close = "", .after = "\"/></svg>" },
        .{ .before = head ++ "<g fill=\"", .open = "rgb(", .middle = "1", .close = ")", .after = "\"/></svg>" },
    }) |nest| {
        var text: std.ArrayList(u8) = .empty;
        defer text.deinit(testing.allocator);
        errdefer std.debug.print("{s} in itself\n", .{nest.open});
        try text.appendSlice(testing.allocator, nest.before);
        for (0..10_000) |_| try text.appendSlice(testing.allocator, nest.open);
        try text.appendSlice(testing.allocator, nest.middle);
        for (0..10_000) |_| try text.appendSlice(testing.allocator, nest.close);
        try text.appendSlice(testing.allocator, nest.after);
        try onSmallStack(readAnyway, .{text.items});
    }
    // An entity that is another one, that is another one: in the text, and in an attribute.
    inline for (.{ "&e10000;", "<g id=\"&e10000;\"/>" }) |use| {
        var text: std.ArrayList(u8) = .empty;
        defer text.deinit(testing.allocator);
        try text.appendSlice(testing.allocator, "<!DOCTYPE svg [<!ENTITY e0 \"x\">");
        for (1..10_001) |i| try text.print(testing.allocator, "<!ENTITY e{d} \"&e{d};\">", .{ i, i - 1 });
        try text.appendSlice(testing.allocator, "]>" ++ head ++ use ++ "</svg>");
        try onSmallStack(readAnyway, .{text.items});
    }
}

test "of all that an element has for a property CSS says what it is given" {
    for (comptime [_][]const u8{
        // Of two rules the later one, whatever the order of the names.
        "<style>.a{fill:red}.a{fill:lime}</style>" ++ square("class=\"a\""),
        "<style>.a{fill:red}.b{fill:lime}</style>" ++ square("class=\"b a\""),
        "<style>.a{fill:red;fill:lime}</style>" ++ square("class=\"a\""),
        "<style>.a{fill:red}</style><style>.a{fill:lime}</style>" ++ square("class=\"a\""),
        "<style>.a,.b{fill:red}.b{fill:lime}.c{stroke:red}</style>" ++ square("class=\"b\""),
        "<style>.a,.b{fill:lime}.b{fill:red}</style>" ++ square("class=\"a\""),
        // An attribute stands before every rule, and the element's own style behind them.
        "<style>.a{fill:lime}</style>" ++ square("class=\"a\" fill=\"red\""),
        "<style>.a{fill:lime}</style>" ++ square("fill=\"red\" class=\"a\""),
        "<style>.a{fill:red}</style>" ++ square("style=\"fill:lime\" class=\"a\""),
        square("style=\"fill:lime\" fill=\"red\""),
        // What is important stands behind that.
        "<style>.a{fill:lime!important}.a{fill:red}</style>" ++ square("class=\"a\" style=\"fill:red\""),
        "<style>.a{fill:lime ! IMPORTANT ;}</style>" ++ square("class=\"a\" style=\"fill:red\""),
        "<style>.a{fill:red!important}</style>" ++ square("class=\"a\" style=\"fill:lime!important\""),
        "<style>.a{fill:lime}.a{fill:red!imported}</style>" ++ square("class=\"a\""),
        // A sheet holds for what stands before it.
        square("class=\"a\" fill=\"red\"") ++ "<style>.a{fill:lime}</style>",
        // Property names have no case, class names do.
        "<style>.a{FILL:lime}.A{fill:red}</style>" ++ square("class=\"a\""),
    }) |content| try expectColor(content, lime);
}

test "a style sheet is read as CSS is" {
    for (comptime [_][]const u8{
        "<style>/* .a{fill:red} */.a{/**/fill/**/:/**/lime/**/}/* .a{fill:red}</style>" ++ square("class=\"a\""),
        "<style><![CDATA[ .b { fill : lime ; } ]]></style>" ++ square("class=\"b\""),
        "<style>@import url(a.css);@charset \"x\";.a{fill:lime}</style>" ++ square("class=\"a\""),
        "<style>.a{fill:lime}@media (prefers-color-scheme:dark){.a{fill:red}.a{fill:red}}</style>" ++ square("class=\"a\""),
        "<style>@media print{.a{fill:red}.a{fill:red}}.a{fill:lime}</style>" ++ square("class=\"a\""),
        "<style>.a{fill:lime}</style><style media=\"print\">.a{fill:red}</style>" ++ square("class=\"a\""),
        "<style media=\"screen\" type=\"text/css\">.a{fill:lime}</style>" ++ square("class=\"a\""),
        "<style type=\"\">.a{fill:lime}</style><style type=\"text/x\">.a{fill:red}</style>" ++ square("class=\"a\""),
        "<style>.a:hover,.a.b,.a[x],#a,.a::before{fill:red}.a{fill:lime}</style>" ++ square("class=\"a\""),
        "<style>.a{fill:lime</style>" ++ square("class=\"a\""),
        "<style>.a{;;fill;:red;fill:;fill:lime;}</style>" ++ square("class=\"\t a\n\""),
        "<style>.a{fill:lime}</style><mask><style>.a{fill:red}.a{fill:lime}</style></mask>" ++ square("class=\"a\""),
    }) |content| try expectColor(content, lime);
    // Forty classes of one rule.
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(testing.allocator);
    try text.appendSlice(testing.allocator, "<style>");
    for (0..40) |i| try text.print(testing.allocator, "{s}.c{d}", .{ if (i == 0) "" else ",", i });
    try text.appendSlice(testing.allocator, "{fill:lime}</style>" ++ comptime square("class=\"c39\""));
    try expectColor(text.items, lime);
}

/// The rules of W3C's test of ancestors, children and neighbours in a style sheet (SVG 1.1, styling-css-03-b), where each of six shapes is to be green, and
/// red says what went wrong. Here green is lime.
const w3c = "<style>.mummy {fill:lime} .mummy rect {fill:red} .mummy > .thischild {fill:lime} .child {fill:red} .gap > .thischild {fill:lime} " ++
    ".daddy {fill:red} .daddy > .tertius {fill:lime} .primus + .secundus {fill:lime} .daddy :first-child {fill:lime}</style>";

test "the six shapes of W3C's test of ancestors, children and neighbours are green" {
    const circle = "<circle cx=\"10\" cy=\"10\" r=\"10\"/>";
    for (comptime [_][]const u8{
        w3c ++ "<g class=\"mummy\">" ++ square("class=\"thischild\"") ++ "</g>",
        w3c ++ "<g class=\"mummy\"><rect class=\"thischild\"/>" ++ circle ++ "</g>",
        w3c ++ "<g class=\"mummy\"><rect class=\"thischild\"/><circle/><g class=\"child\"><g class=\"generation gap\">" ++ square("class=\"thischild\"") ++ "</g></g></g>",
        w3c ++ "<g class=\"daddy\"><circle class=\"primus\" cx=\"10\" cy=\"10\" r=\"10\"/></g>",
        w3c ++ "<g class=\"daddy\"><circle class=\"primus\"/>" ++ square("class=\"secundus\"") ++ "</g>",
        w3c ++ "<g class=\"daddy\"><circle class=\"primus\"/><rect class=\"secundus\"/><path class=\"tertius\" d=\"M0 0h20v20h-20z\"/></g>",
    }) |content| try expectColor(content, lime);
}

/// A group with these attributes, and what stands in it.
fn group(comptime with: []const u8, comptime in: []const u8) []const u8 {
    return "<g " ++ with ++ ">" ++ in ++ "</g>";
}

const a = "class=\"a\"";
const b = "class=\"b\"";

test "a rule holds for what its whole selector asks for, wherever that stands" {
    for (comptime [_][]const u8{
        // What an element is: its name, any, its id, its classes, and several of them.
        "<style>rect{fill:lime}</style>" ++ square(""),
        "<style>*{fill:lime}</style>" ++ square("fill=\"red\""),
        "<style>svg{fill:lime}</style>" ++ square(""),
        "<style>g{fill:lime}</style>" ++ group("", square("")),
        "<style>#a{fill:lime}</style>" ++ square("id=\"a\""),
        "<style>.a.b{fill:lime}</style>" ++ square("class=\"b c a\""),
        "<style>rect.a#b{fill:lime}</style>" ++ square("id=\"b\" class=\"a\""),
        "<style>*.a{fill:lime}</style>" ++ square(a),
        "<style>RECT{fill:red}rect{fill:lime}Rect{fill:red}</style>" ++ square(""),
        "<style>.\xc3\xa9-1_x{fill:lime}</style>" ++ square("class=\"\xc3\xa9-1_x\""),
        // What it stands in, at any depth or right above it.
        "<style>.a .b{fill:lime}</style>" ++ group(a, group("", square(b))),
        "<style>.a>.b{fill:lime}</style>" ++ group(a, square(b)),
        "<style>svg > g\n>\trect{fill:lime}</style>" ++ group("", square("")),
        "<style>.a .b .c{fill:lime}</style>" ++ group(a, group(b, group("", square("class=\"c\"")))),
        // The nearest .b stands in no .a, and one farther up does.
        "<style>.a>.b .c{fill:lime}</style>" ++ group(a, group(b, group("", group(b, square("class=\"c\""))))),
        "<style>.a .a{fill:lime}</style>" ++ group(a, square(a)),
        // What stands before it, right before or at any distance, drawn or not.
        "<style>.a+.b{fill:lime}</style><g class=\"a\"/>" ++ square(b),
        "<style>.a + .b{fill:lime}</style><g class=\"a\"><g/></g>\ntext " ++ square(b),
        "<style>.a~.b{fill:lime}</style><g class=\"a\"/><g/><g/>" ++ square(b),
        "<style>title+rect{fill:lime}</style><title>x</title>" ++ square(""),
        "<style>z+rect{fill:lime}</style><y:z xmlns:y=\"y\"/>" ++ square(""),
        "<style>style+rect{fill:lime}</style>" ++ square(""),
        "<style>.a+g>.b{fill:lime}</style><g class=\"a\"/>" ++ group("", square(b)),
        "<style>.a~.b+.c rect{fill:lime}</style><g class=\"a\"/><g/><g class=\"b\"/>" ++ group("class=\"c\"", group("", square(""))),
        // The root, whose color is handed down as any other.
        "<style>:root{fill:lime}</style>" ++ square(""),
        "<style>:root{color:lime}</style>" ++ square("fill=\"currentColor\""),
        "<style>svg:root>rect{fill:lime}</style>" ++ square(""),
        // The first of those that stand in one.
        "<style>rect:first-child{fill:lime}</style>" ++ group("", "text" ++ square("")),
        "<style>.a :FIRST-CHILD{fill:lime}</style>" ++ group(a, square("")),
        "<style>g>:first-child~.b{fill:lime}</style>" ++ group("", "<g/><g/>" ++ square(b)),
        // Of several selectors any one will do.
        "<style>#x,.y z,.a>.b,circle{fill:lime}</style>" ++ group(a, square(b)),
        // The stops of a gradient, which stands where nothing is drawn.
        "<style>stop{stop-color:lime}</style><linearGradient id=\"g\"><stop/></linearGradient>" ++ square("fill=\"url(#g)\""),
        "<style>#g>stop:first-child{stop-color:lime}</style><defs><g><linearGradient id=\"g\"><stop/></linearGradient></g></defs>" ++ square("fill=\"url(#g)\""),
        "<style>defs linearGradient stop+stop{stop-color:lime}</style><defs><linearGradient id=\"g\"><stop stop-color=\"lime\"/><stop offset=\".1\"/></linearGradient></defs>" ++ square("fill=\"url(#g)\""),
    }) |content| try expectColor(content, lime);
}

test "a rule does not hold where a part of its selector asks for something else" {
    for (comptime [_][]const u8{
        "<style>.b{fill:lime}.a .b{fill:red}</style>" ++ square(b),
        "<style>.b{fill:lime}.a>.b{fill:red}</style><g><g class=\"a\"/>" ++ square(b) ++ "</g>",
        "<style>.b{fill:lime}.a + .b{fill:red}</style>" ++ group(a, square(b)),
        "<style>.b{fill:lime}.a~.b{fill:red}</style>" ++ square("class=\"a b\""),
        "<style>.b{fill:lime}rect .b,#a>.b{fill:red}</style>" ++ square(b),
        "<style>.b{fill:lime}.a>.b{fill:red}</style>" ++ group(a, group("", square(b))),
        "<style>.b{fill:lime}.a+.b{fill:red}</style><g class=\"a\"/><g/>" ++ square(b),
        "<style>.b{fill:lime}.a~.b{fill:red}</style>" ++ square(b) ++ "<g class=\"a\"/>",
        "<style>.b{fill:lime}.a~.b{fill:red}</style><g><g class=\"a\"/></g>" ++ square(b),
        "<style>.a{fill:lime}.a.b,.a.a.b{fill:red}</style>" ++ square(a),
        "<style>.a{fill:lime}.a .a,.a+.a,.a~.a{fill:red}</style>" ++ square(a),
        "<style>rect{fill:lime}#a,#A,.x,g rect,circle{fill:red}</style>" ++ square("id=\"aa\""),
        "<style>rect{fill:lime}rect:first-child{fill:red}</style>" ++ group("", "<title/>" ++ square("")),
        "<style>rect{fill:lime}rect:root,:root :root,:root>:root rect{fill:red}</style><svg>" ++ square("") ++ "</svg>",
        "<style>.a{fill:lime}.a.b.c{fill:red}</style>" ++ square("class=\"b a\""),
        "<style>.a{fill:lime}.a .b .c{fill:red}</style>" ++ group(b, group("", square("class=\"a c\""))),
    }) |content| try expectColor(content, lime);
}

test "of two rules that hold the one that asks for more goes before the later one" {
    for (comptime [_][]const u8{
        // By ids, then by classes and what is like them, then by names (Selectors 4, 15).
        "<style>rect.a{fill:lime}.a{fill:red}</style>" ++ square(a),
        "<style>.a{fill:lime}rect,g rect,svg g rect{fill:red}</style>" ++ group("", square(a)),
        "<style>#a{fill:lime}.a.b.c{fill:red}</style>" ++ square("id=\"a\" class=\"a b c\""),
        "<style>g rect{fill:lime}rect{fill:red}</style>" ++ group("", square("")),
        "<style>.a{fill:lime}*{fill:red}</style>" ++ square(a),
        "<style>rect{fill:lime}*{fill:red}</style>" ++ square(""),
        "<style>:first-child{fill:lime}g rect{fill:red}</style>" ++ group("", square("")),
        "<style>.a .b{fill:lime}.b{fill:red}</style>" ++ group(a, square(b)),
        "<style>.a.a{fill:lime}.a{fill:red}</style>" ++ square(a),
        // Those that ask for as much: the later one, whichever way they ask.
        "<style>.b{fill:red}rect{fill:red}.a{fill:lime}</style>" ++ square("class=\"a b\""),
        "<style>.a .b{fill:red}.b.b{fill:lime}</style>" ++ group(a, square(b)),
        "<style>g>rect{fill:red}g rect{fill:lime}</style>" ++ group("", square("")),
        // One rule counts by the selector that holds, and of two by the one that asks for more.
        "<style>rect,#x{fill:red}.a{fill:lime}</style>" ++ square(a),
        "<style>rect,.a.a{fill:lime}.a{fill:red}</style>" ++ square(a),
        // What is important, and an element's own style, go before all of that.
        "<style>rect{fill:lime!important}#a{fill:red}</style>" ++ square("id=\"a\""),
        "<style>#a.a.a{fill:red}</style>" ++ square("id=\"a\" class=\"a\" style=\"fill:lime\""),
        "<style>*{fill:lime}</style>" ++ square("fill=\"red\""),
    }) |content| try expectColor(content, lime);
}

/// A drawing to a line, behind the color of its square: names, classes, ids and rules put together by chance. Of 7,235 such drawings these are the few in which
/// each of 39 mistakes that a matcher can make, as to take the nearest neighbour alone, is seen five times or more. The browsers were asked for them too.
const by_chance = @embedFile("fixtures/drawing-rules.txt");

test "rules that were put together by chance give 73 squares the colors that browsers give them" {
    var lines = std.mem.tokenizeScalar(u8, by_chance, '\n');
    var count: usize = 0;
    while (lines.next()) |line| : (count += 1) {
        errdefer std.debug.print("{s}\n", .{line});
        var is = black;
        _ = try std.fmt.hexToBytes(is[0..3], line[0..6]);
        try testing.expectEqual(is, try color(line[7..]));
    }
    try testing.expectEqual(73, count);
}

test "a selector that is none makes its whole rule none, and one that is not read here is left out alone" {
    for (comptime [_][]const u8{
        "<style>.a{fill:lime}.a,{fill:red}</style>" ++ square(a),
        "<style>.a{fill:lime},.a{fill:red}</style>" ++ square(a),
        "<style>.a{fill:lime}.a,,.b{fill:red}</style>" ++ square(a),
        "<style>.a{fill:lime}.a,.1{fill:red}</style>" ++ square(a),
        "<style>.a{fill:lime}.a,.-1,.b{fill:red}</style>" ++ square(a),
        "<style>.a{fill:lime}.a,#{fill:red}</style>" ++ square(a),
        "<style>.a{fill:lime}.a,g>{fill:red}</style>" ++ square(a),
        "<style>.a{fill:lime}.a,>g{fill:red}</style>" ++ square(a),
        "<style>.a{fill:lime}.a,g>>g{fill:red}</style>" ++ square(a),
        "<style>.a{fill:lime}.a,.b*{fill:red}</style>" ++ square(a),
        "<style>.a{fill:lime}.a,g!{fill:red}</style>" ++ square(a),
        "<style>.a{fill:lime}.a,g . b{fill:red}</style>" ++ square(a),
        "<style>.a{fill:lime};.a{fill:red}</style>" ++ square(a),
        // (All that stands in a bracket is one selector's, and a comma in it too.)
        "<style>.a{fill:lime}.x:is(.b,.a,.c){fill:red}</style>" ++ square(a),
        "<style>.a{fill:lime}.x:not(:is(.b,.a,.c),.a){fill:red}</style>" ++ square(a),
        "<style>.a{fill:lime}[x=\",.a,\"]{fill:red}</style>" ++ square(a),
        "<style>.a{fill:red}[x=\"]\"],.a,.a:hover,.a::before{fill:lime}</style>" ++ square(a),
        // What once hid a sheet from browsers that knew none.
        "<style><![CDATA[<!-- .a{fill:lime} -->]]></style>" ++ square(a),
        "<style><![CDATA[<!--\n.a{fill:red}--> <!--.a{fill:lime}\n-->]]></style>" ++ square(a),
    }) |content| try expectColor(content, lime);
}

test "a style sheet is found in a file of any encoding, and behind any prefix" {
    try testing.expectEqual(lime, try color("<s:svg xmlns:s=\"http://www.w3.org/2000/svg\" width=\"20\" height=\"20\"><s:style>.a{fill:lime}</s:style><s:rect class=\"a\" width=\"20\" height=\"20\"/></s:svg>"));
    const narrow = "<?xml version=\"1.0\" encoding=\"utf-16\"?>" ++ head ++ "<style>.a{fill:lime}</style>" ++ comptime square("class=\"a\"") ++ "</svg>";
    inline for (.{ .little, .big }) |order| {
        var wide: [2 + 2 * narrow.len]u8 = undefined;
        std.mem.writeInt(u16, wide[0..2], 0xfeff, order);
        for (narrow, 1..) |byte, i| std.mem.writeInt(u16, wide[2 * i ..][0..2], byte, order);
        try testing.expectEqual(lime, try color(&wide));
    }
}
