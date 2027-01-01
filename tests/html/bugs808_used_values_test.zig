//! What getComputedStyle() answers for a property whose resolved value is its used value (CSSOM 9; GitHub #710): the width and height,
//! the margins and the paddings of an element that has a box, and the insets of a positioned one, in px and from the layout. The
//! computed value where there is no box. The values are those of Chrome 159; Firefox 161 and Safari 27.3 have the same but where a line
//! says otherwise.
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

/// read(markup, names, pseudo): what the style of `#t` in `markup` says of each of `names`, in a positioned box 400 by 200 in it, with a
/// padding of 10 and 20 and a border of 5.
const script =
    \\document.body.style = 'margin:0;font:10px/12px monospace';
    \\globalThis.sets = { flow: 'width height margin-top margin-right margin-bottom margin-left padding-top padding-right padding-bottom padding-left', sides: 'top right bottom left' };
    \\globalThis.read = (markup, names, pseudo) => {
    \\  document.body.innerHTML = '<div style="position:relative;width:400px;height:200px;padding:10px 20px;border:5px solid">' + markup + '</div>';
    \\  const style = getComputedStyle(document.getElementById('t'), pseudo);
    \\  return names.split(' ').flatMap(name => (sets[name] ?? name).split(' ')).map(name => style.getPropertyValue(name)).join(' | ');
    \\};
;

/// `#t`'s markup, the properties read, and what they say.
const Case = struct { []const u8, []const u8, []const u8 };

/// Every case at once, so that one failure shows them all.
fn expectValues(cases: []const Case, pseudo: []const u8) !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(script);
    var expected: std.ArrayList(u8) = .empty;
    defer expected.deinit(testing.allocator);
    var source: std.ArrayList(u8) = .empty;
    defer source.deinit(testing.allocator);
    try source.appendSlice(testing.allocator, "[");
    for (cases) |case| {
        try expected.print(testing.allocator, "{s} {s}: {s}\n", .{ case[0], case[1], case[2] });
        try source.print(testing.allocator, "[`{s}`,`{s}`],", .{ case[0], case[1] });
    }
    try source.print(testing.allocator, "].map(c => c[0] + ' ' + c[1] + ': ' + read(c[0], c[1], {s}) + '\\n').join('')", .{pseudo});
    const got = try page.evaluate(source.items);
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(expected.items, got);
}

test "the size, margins and paddings of a box are used values in px (CSSOM 9; GitHub #710)" {
    try expectValues(&.{
        .{ "<div id=t></div>", "flow", "400px | 0px | 0px | 0px | 0px | 0px | 0px | 0px | 0px | 0px" },
        .{ "<div id=t style='width:50%;height:10%;margin:10% 5%;padding:5% 10%'></div>", "flow", "200px | 20px | 40px | 20px | 40px | 20px | 20px | 40px | 20px | 40px" },
        .{ "<div id=t style='box-sizing:border-box;width:100px;height:50px;padding:5px;border:3px solid'></div>", "width height", "100px | 50px" },
        .{ "<div id=t style='box-sizing:border-box;padding:5px;border:3px solid'><p style='margin:0;height:7px'></p></div>", "width height", "400px | 23px" },
        .{ "<div id=t style='padding:5px;border:3px solid'><p style='margin:0;height:7px'></p></div>", "width height", "384px | 7px" },
        .{ "<div id=t style='width:50px;min-width:200px;height:100px;max-height:30px'></div>", "width height", "200px | 30px" },
        .{ "<div id=t style='width:100px;margin:auto'></div>", "flow", "100px | 0px | 0px | 150px | 0px | 150px | 0px | 0px | 0px | 0px" },
        .{ "<div id=t style='width:100px;margin-left:auto;margin-right:10%'></div>", "flow", "100px | 0px | 0px | 40px | 0px | 260px | 0px | 0px | 0px | 0px" },
        .{ "<div id=t style='width:100px;margin:0 7px'></div>", "flow", "100px | 0px | 0px | 7px | 0px | 7px | 0px | 0px | 0px | 0px" },
        .{ "<div id=t style='width:100px;margin:0 10%'></div>", "flow", "100px | 0px | 0px | 40px | 0px | 40px | 0px | 0px | 0px | 0px" },
        .{ "<div id=t style='float:left;margin:10%;padding:1%'>abc</div>", "height margin-left margin-right padding-top", "12px | 40px | 40px | 4px" },
        .{ "<span id=t style='display:inline-block;width:10%;height:5px;margin:10% auto;padding:5% 10%'></span>", "flow", "40px | 5px | 40px | 0px | 40px | 0px | 20px | 40px | 20px | 40px" },
        .{ "<img id=t width=30 height=20 style='margin:10%'>", "flow", "30px | 20px | 40px | 40px | 40px | 40px | 0px | 0px | 0px | 0px" },
        .{ "<img id=t width=300 height=200 style='max-width:10%'>", "width height", "40px | 200px" },
        .{ "<input id=t style='width:10%'>", "width", "40px" },
        // Of the block around an anonymous box, and around an inline box that holds a block (GitHub #979).
        .{ "<div style='height:100px'>x<img id=t style='height:50%;width:10px'><p></p></div>", "height", "50px" },
        .{ "<div style='height:100px'><span><div id=t style='height:50%'></div></span></div>", "height", "50px" },
        .{ "<div id=t style='width:10%;height:20px;transform:scale(2)'></div>", "width height", "40px | 20px" },
        .{ "<div id=t style='width:calc(50% + 7px);margin-left:calc(1% - 9px)'></div>", "width margin-left", "207px | -5px" },
        .{ "<div id=t style='width:33.333%;margin-left:7.77%'></div>", "width margin-left", "133.328px | 31.0781px" },
        .{ "<div id=t style='width:50%;height:20px;margin:10%;padding:1%'></div>", "inline-size block-size margin-inline-start margin-block-end padding-inline-end padding-block-start", "200px | 20px | 40px | 40px | 4px | 4px" },
        .{ "<table id=t style='width:50%;margin:auto'><tr><td>a</table>", "width margin-left", "200px | 100px" },
        .{ "<div id=t style='top:10%;left:25%'></div>", "sides", "10% | auto | auto | 25%" },
    }, "null");
}

test "the insets of a positioned box are used values, against the padding box, the content box or the scroller they are measured in" {
    try expectValues(&.{
        .{ "<div id=t style='position:relative;top:10%;left:25%'></div>", "sides", "20px | -100px | -20px | 100px" },
        .{ "<div id=t style='position:relative;bottom:10%;right:25%'></div>", "sides", "-20px | 100px | 20px | -100px" },
        .{ "<div id=t style='position:relative;top:10%;left:25%;bottom:50%;right:7px'></div>", "sides", "20px | 7px | 100px | 100px" },
        .{ "<div id=t style='position:relative'></div>", "sides", "0px | 0px | 0px | 0px" },
        .{ "<div><div id=t style='position:relative;top:10%;height:20px'></div></div>", "sides", "0px | 0px | 0px | 0px" },
        .{ "<div id=t style='position:absolute;top:10%;left:25%;width:10px;height:10px'></div>", "sides", "22px | 320px | 188px | 110px" },
        .{ "<div id=t style='position:absolute;top:10%;left:25%;width:10px;height:10px;margin:5%'></div>", "sides flow", "22px | 276px | 144px | 110px | 10px | 10px | 22px | 22px | 22px | 22px | 0px | 0px | 0px | 0px" },
        .{ "<div id=t style='position:absolute'></div>", "sides", "10px | 420px | 210px | 20px" },
        .{ "<div id=t style='position:absolute;inset:10% 5%'></div>", "sides width height", "22px | 22px | 22px | 22px | 396px | 176px" },
        .{ "<div id=t style='position:absolute;inset:10% 5%;width:10px;height:10px'></div>", "sides", "22px | 22px | 22px | 22px" },
        .{ "<div id=t style='position:absolute;inset:0;width:100px;height:50px;margin:auto'></div>", "sides margin-top margin-left margin-right", "0px | 0px | 0px | 0px | 85px | 170px | 170px" },
        .{ "<span id=t style='position:relative;top:50%;left:75%'>X</span>", "sides", "100px | -300px | -100px | 300px" },
        .{ "<div style='overflow:hidden;width:200px;height:100px;padding:10px'><div id=t style='position:sticky;top:10%;left:25%'></div></div>", "sides", "10px | auto | auto | 50px" },
        .{ "<div id=t style='position:sticky;left:auto;right:7px'></div>", "sides", "auto | 7px | auto | auto" },
    }, "null");
}

test "a shorthand is made from its longhands' used values" {
    try expectValues(&.{
        .{ "<div id=t style='width:50%;margin:10% auto;padding:1% 2%;inset:1px 2%;position:relative'></div>", "margin padding inset margin-inline padding-block inset-block", "40px 92px | 4px 8px | 1px 8px | 92px | 4px | 1px" },
    }, "null");
}

test "with no box the computed value stands" {
    try expectValues(&.{
        .{ "<div id=t style='display:none;width:10%;margin:10%;padding:10%'></div>", "flow", "10% | auto | 10% | 10% | 10% | 10% | 10% | 10% | 10% | 10%" },
        .{ "<div id=t style='display:contents;width:10%;margin:10%;padding:10%'></div>", "flow", "10% | auto | 10% | 10% | 10% | 10% | 10% | 10% | 10% | 10%" },
        .{ "<div style='display:none'><div id=t style='width:10%;margin:10%;padding:10%'></div></div>", "flow", "10% | auto | 10% | 10% | 10% | 10% | 10% | 10% | 10% | 10%" },
    }, "null");
}

test "what is skipped has the values that it would have" {
    try expectValues(&.{
        .{ "<div style='content-visibility:hidden'><div id=t style='width:10%;margin:10%;padding:10%'></div></div>", "flow", "40px | 0px | 40px | 40px | 40px | 40px | 40px | 40px | 40px | 40px" },
        .{ "<details><summary>s</summary><div id=t style='width:10%;margin:10%;padding:10%'></div></details>", "flow", "40px | 0px | 40px | 40px | 40px | 40px | 40px | 40px | 40px | 40px" },
    }, "null");
}

// Firefox's: an inline box has a used margin and padding too. Chrome and Safari give the computed ones, so a percentage stays one.
test "an inline box has used margins and paddings, and its width and height do not apply" {
    try expectValues(&.{
        .{ "<span id=t style='width:10%;height:5px;margin:10% 5%;padding:5% 10%'>abc</span>", "flow", "10% | 5px | 40px | 20px | 40px | 20px | 20px | 40px | 20px | 40px" },
        .{ "<span id=t style='margin:auto'>abc</span>", "flow", "auto | auto | 0px | 0px | 0px | 0px | 0px | 0px | 0px | 0px" },
    }, "null");
}

test "a pseudo-element's box has used values, and one that has none its computed ones" {
    const block = "<style>#t::before{content:'x';display:block;width:50%;margin-left:10%}</style><div id=t style='width:200px'></div>";
    try expectValues(&.{.{ block, "width margin-left", "100px | 20px" }}, "'::before'");
    try expectValues(&.{.{ block, "width margin-left", "auto | 0px" }}, "'::after'");
}

test "a percentage height is of the block around an anonymous box and around an inline box (CSS 2 9.2.1.1)" {
    try expectValues(&.{
        .{ "<div>x<img id=t style='height:50%;width:10px'></div>", "height", "0px" },
        .{ "x<img id=t style='height:50%;width:10px'><p></p>", "height", "100px" },
        .{ "x<i id=t style='display:inline-block;height:50%'></i><p></p>", "height", "100px" },
        .{ "<span><b><div id=t style='height:50%'></div></b></span>", "height", "100px" },
        .{ "<span><div id=t style='position:relative;top:50%'></div></span>", "sides", "100px | 0px | -100px | 0px" },
    }, "null");
}

test "a read answers for the page as it is now, and a style object is live" {
    const page = try helpers.Page.open();
    defer page.close();
    const got = try page.evaluate(
        \\(() => {
        \\  document.body.innerHTML = '<style>.wide{width:50%}</style><div id=a style="width:400px"><div id=t><p style="margin:0;height:7px"></p></div></div>';
        \\  const t = document.getElementById('t'), style = getComputedStyle(t), said = [];
        \\  const say = () => said.push(style.width + ' ' + style.height + ' ' + style.getPropertyValue('height'));
        \\  say();
        \\  t.className = 'wide'; say();
        \\  document.getElementById('a').style.width = '100px'; say();
        \\  t.append(t.firstChild.cloneNode()); say();
        \\  t.style.display = 'none'; say();
        \\  t.style.display = ''; say();
        \\  t.remove(); say();
        \\  return said.join('; ');
        \\})()
    );
    defer testing.allocator.free(got);
    try testing.expectEqualStrings("400px 7px 7px; 200px 7px 7px; 50px 7px 7px; 50px 14px 14px; 50% auto auto; 50px 14px 14px;   ", got);
}

test "a transform and its origins are of the box: a percentage in them is px" {
    // Chrome's, but that `transform-box` says which box: Firefox and Safari ask it, and Chrome takes the border box always.
    const box = "width:100px;height:50px;padding:5px;border:1px solid;";
    const all = "transform transform-origin perspective-origin";
    try expectValues(&.{
        .{ "<div id=t style='" ++ box ++ "'></div>", all, "none | 56px 31px | 56px 31px" },
        .{ "<div id=t style='" ++ box ++ "transform:translate(50%,10%);transform-origin:10% 20% 3px;perspective-origin:right 3px'></div>", all, "matrix(1, 0, 0, 1, 56, 6.2) | 11.2px 12.4px 3px | 112px 3px" },
        .{ "<div id=t style='" ++ box ++ "transform:translateX(50%) translateY(50%) translate3d(10%,10%,4px)'></div>", "transform -webkit-transform", "matrix3d(1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 67.2, 37.2, 4, 1) | matrix3d(1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 67.2, 37.2, 4, 1)" },
        .{ "<div id=t style='" ++ box ++ "transform:translate(calc(50% + 3px));transform-origin:calc(10% + 1px) calc(100% - 4px);perspective-origin:right 10% bottom 20%'></div>", all, "matrix(1, 0, 0, 1, 59, 0) | 12.2px 58px | 100.8px 49.6px" },
        .{ "<div id=t style='" ++ box ++ "transform-origin:right bottom;perspective-origin:left bottom'></div>", all, "none | 112px 62px | 0px 62px" },
        .{ "<div id=t style='" ++ box ++ "transform:rotate(90deg) translate(50%)'></div>", "transform", "matrix(0, 1, -1, 0, 0, 56)" },
        .{ "<div id=t style='" ++ box ++ "transform-box:content-box;transform:translate(50%,10%)'></div>", all, "matrix(1, 0, 0, 1, 50, 5) | 50px 25px | 50px 25px" },
        .{ "<div id=t style='" ++ box ++ "transform:translate(5px);transform-origin:1px 2px;perspective-origin:3px 4px'></div>", all, "matrix(1, 0, 0, 1, 5, 0) | 1px 2px | 3px 4px" },
        .{ "<div id=t style='width:0;height:0;transform:translate(50%,10%)'></div>", all, "matrix(1, 0, 0, 1, 0, 0) | 0px 0px | 0px 0px" },
        .{ "<span id=t style='transform:translate(50%,10%);transform-origin:10% 20%;perspective-origin:10% 20%'>abc</span>", all, "matrix(1, 0, 0, 1, 0, 0) | 0px 0px | 0px 0px" },
        .{ "<div id=t style='display:none;transform:translate(50%,10%);transform-origin:10% 20%;perspective-origin:10% 20%'></div>", all, "none | 10% 20% | 10% 20%" },
    }, "null");
}

test "a length without an end is the longest that a layout has, and what is no number is 0 (CSS Values 4 10.9)" {
    // 2^25 px, as in Chrome and Safari; Firefox stops at 17,895,697. (What is given as a length is answered as it is given.)
    try expectValues(&.{
        .{ "<div id=t style='width:calc(infinity * 1px);height:calc(infinity * 1px)'></div>", "width height", "33554432px | 33554432px" },
        .{ "<div id=t style='width:calc(infinity * 1%)'></div>", "width", "33554432px" },
        .{ "<div id=t style='width:calc(infinity * 1px + infinity * 1%)'></div>", "width", "33554432px" },
        .{ "<div id=t style='width:calc(infinity * 1px - infinity * 1%)'></div>", "width", "0px" },
        .{ "<div id=t style='width:calc(NaN * 1%);margin-left:calc(NaN * 1% + 3px)'></div>", "width margin-left", "0px | 0px" },
        .{ "<div id=t style='width:10px;margin-left:calc(-infinity * 1%)'></div>", "margin-left", "-33554432px" },
        .{ "<div id=t style='padding:calc(infinity * 1%) 0'></div>", "padding-top padding-bottom", "33554432px | 33554432px" },
        .{ "<div id=t style='position:absolute;left:calc(infinity * 1%);width:10px'></div>", "left", "33554432px" },
        // It takes no infinity: each of these grows by itself.
        .{ "<div style='width:100000%'><div style='width:100000%'><div style='width:100000%'><div id=t style='width:100000%'></div></div></div></div>", "width", "33554432px" },
        .{ "<div id=t style='height:10px;width:auto;aspect-ratio:1e300'></div>", "width", "33554432px" },
        // (A ratio that is infinite is none, CSS Values 4 5.7: 400px in Chrome 159 and Firefox 162, the longest length in Safari 27.3.)
        .{ "<div id=t style='height:10px;width:auto;aspect-ratio:1e300/1e-9'></div>", "width", "400px" },
        .{ "<div id=t style='line-height:1e308'>x</div>", "height", "33554432px" },
        .{ "<div id=t style='border-top:calc(infinity * 1px) solid;margin-top:calc(infinity * 1px);font-size:calc(infinity * 1px)'>x</div>", "width", "400px" },
    }, "null");
}

test "the insets do not apply to a column of a table (CSS Position 3 2)" {
    // Chrome's: Firefox and Safari have a used value there too.
    try expectValues(&.{
        .{ "<div id=t style='position:relative;bottom:3px;right:4px;display:table-column'></div>", "sides", "auto | 4px | 3px | auto" },
        .{ "<div id=t style='position:relative;bottom:10%;right:4%;display:table-column-group'></div>", "sides inset", "auto | 4% | 10% | auto | auto 4% 10% auto" },
        .{ "<div id=t style='position:relative;bottom:3px;right:4px;display:table-row'></div>", "sides", "-3px | 4px | 3px | -4px" },
    }, "null");
}

test "a length of a container's size is of its content box" {
    const container = "<section style='container-type:size;height:100px'>";
    try expectValues(&.{
        .{ container ++ "<div id=t style='width:10cqw;height:2cqh;margin:2cqw;padding:calc(1% + 1cqw);position:relative;left:3cqmin'></div></section>", "width height margin padding-left left", "40px | 2px | 8px | 8px | 3px" },
        // With no container around it is of the viewport.
        .{ "<div id=t style='width:calc(100cqw - 100svw + 5px)'></div>", "width", "5px" },
    }, "null");
}
