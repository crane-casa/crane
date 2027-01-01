//! The rows of a list box, a select with `multiple` or a `size` above 1 (HTML 15.5.16; GitHub #1403): each option is a box as high as its
//! label, the options of a group are below its own label, and the select shows as many of the highest of them as its `size` says and scrolls the rest.
//! The numbers are Chrome 160's. Firefox 162 has the same boxes with a padding of 2px 4px around an option, a border of 2px and a padding of 1px above
//! and below the rows; in Safari 27.3 every row is as high as a line of the select's font, whatever the page says of an option. All three have the
//! rows at the same places otherwise, but for an option that is not displayed, which has a row in Safari.

const std = @import("std");
const platform = @import("platform");
const test_page = @import("test_page.zig");
const TestTree = @import("test_tree.zig").TestTree;
const testing = std.testing;

test "each option of a list box is a row, and it is as high as its size says (HTML 15.5.16)" {
    try test_page.expectPieces(&.{
        .{
            .what = "three rows, three options",
            .page =
            \\<select t="s" size="3" style="font:inherit;width:120px"><option t="a">one</option><option t="b">two</option><option t="c">three</option></select>
            ,
            .browser = "s=0,0,120,41 | a=1,1,118,13 | b=1,14,118,13 | c=1,27,118,13",
        },
        .{
            .what = "more options than rows",
            .page =
            \\<select t="s" size="2" style="font:inherit;width:120px"><option t="a">one</option><option t="b">two</option><option t="c">three</option><option t="d">four</option></select>
            ,
            .browser = "s=0,0,120,28 | a=1,1,118,13 | b=1,14,118,13 | c=1,27,118,13 | d=1,40,118,13",
        },
        .{
            .what = "fewer",
            .page =
            \\<select t="s" size="5" style="font:inherit;width:120px"><option t="a">one</option></select>
            ,
            .browser = "s=0,0,120,67 | a=1,1,118,13",
        },
        .{
            .what = "multiple has four rows",
            .page =
            \\<select t="s" multiple="multiple" style="font:inherit;width:120px"><option t="a">one</option><option t="b">two</option></select>
            ,
            .browser = "s=0,0,120,54 | a=1,1,118,13 | b=1,14,118,13",
        },
        .{
            .what = "... and one with a size of 1 is a button with a popup (Chrome; in Firefox and Safari it is a list box of one row)",
            .page =
            \\<select t="s" multiple="multiple" size="1" style="font:inherit;width:120px;border:1px solid;box-sizing:border-box"><option t="a">one</option><option t="b">two</option></select>
            ,
            .browser = "s=0,0,120,14 | a= | b=",
        },
        .{
            .what = "no option",
            .page =
            \\<select t="s" size="3" style="font:inherit;width:120px"></select>
            ,
            .browser = "s=0,0,120,35",
        },
        .{
            .what = "an empty option",
            .page =
            \\<select t="s" size="3" style="font:inherit;width:120px"><option t="a">one</option><option t="b"></option><option t="c">three</option></select>
            ,
            .browser = "s=0,0,120,41 | a=1,1,118,13 | b=1,14,118,13 | c=1,27,118,13",
        },
        .{
            .what = "a label that is an attribute",
            .page =
            \\<select t="s" size="3" style="font:inherit;width:120px"><option t="a" label="other">one</option><option t="b" label="">two</option></select>
            ,
            .browser = "s=0,0,120,41 | a=1,1,118,13 | b=1,14,118,13",
        },
        .{
            .what = "a group",
            .page =
            \\<select t="s" size="6" style="font:inherit;width:120px"><optgroup t="g" label="group"><option t="a">one</option><option t="b">two</option></optgroup><option t="c">three</option></select>
            ,
            .browser = "s=0,0,120,80 | g=1,1,118,39 | a=1,14,118,13 | b=1,27,118,13 | c=1,40,118,13",
        },
        .{
            .what = "two groups, one with nothing in it",
            .page =
            \\<select t="s" size="6" style="font:inherit;width:120px"><optgroup t="g" label="group"></optgroup><optgroup t="h" label="other"><option t="a">one</option></optgroup></select>
            ,
            .browser = "s=0,0,120,80 | g=1,1,118,13 | h=1,14,118,26 | a=1,27,118,13",
        },
        .{
            .what = "a group with no label",
            .page =
            \\<select t="s" size="4" style="font:inherit;width:120px"><optgroup t="g"><option t="a">one</option></optgroup><option t="b">two</option></select>
            ,
            .browser = "s=0,0,120,54 | g=1,1,118,26 | a=1,14,118,13 | b=1,27,118,13",
        },
        .{
            .what = "an option that is not displayed",
            .page =
            \\<select t="s" size="3" style="font:inherit;width:120px"><option t="a">one</option><option t="b" style="display:none">two</option><option t="c">three</option></select>
            ,
            .browser = "s=0,0,120,41 | a=1,1,118,13 | b= | c=1,14,118,13",
        },
        .{
            .what = "all of them are not",
            .page =
            \\<select t="s" size="3" style="font:inherit;width:120px"><option t="a" style="display:none">one</option></select>
            ,
            .browser = "s=0,0,120,35 | a=",
        },
    });
}

test "a row is as high as the highest option, or label of a group" {
    try test_page.expectPieces(&.{
        .{
            .what = "a row is as high as the highest option",
            .page =
            \\<select t="s" size="2" style="font:inherit;width:120px"><option t="a" style="padding:5px 2px">one</option><option t="b">two</option><option t="c">three</option></select>
            ,
            .browser = "s=0,0,120,46 | a=1,1,118,22 | b=1,23,118,13 | c=1,36,118,13",
        },
        .{
            .what = "... with a height",
            .page =
            \\<select t="s" size="2" style="font:inherit;width:120px"><option t="a">one</option><option t="b" style="height:40px">two</option><option t="c">three</option></select>
            ,
            .browser = "s=0,0,120,84 | a=1,1,118,13 | b=1,14,118,41 | c=1,55,118,13",
        },
        .{
            .what = "... with a larger font",
            .page =
            \\<select t="s" size="2" style="font:inherit;width:120px"><option t="a" style="font-size:20px">one</option><option t="b">two</option><option t="c" style="font-size:5px">three</option></select>
            ,
            .browser = "s=0,0,120,52 | a=1,1,118,25 | b=1,26,118,13 | c=1,39,118,7",
        },
        .{
            .what = "all with a smaller one",
            .page =
            \\<select t="s" size="3" style="font:inherit;width:120px"><option t="a" style="font-size:5px">one</option><option t="b" style="font-size:5px">two</option></select>
            ,
            .browser = "s=0,0,120,23 | a=1,1,118,7 | b=1,8,118,7",
        },
        .{
            .what = "margins are in no row, and between them",
            .page =
            \\<select t="s" size="2" style="font:inherit;width:120px"><option t="a" style="margin:20px 0">one</option><option t="b" style="margin:10px 0">two</option></select>
            ,
            .browser = "s=0,0,120,28 | a=1,21,118,13 | b=1,54,118,13",
        },
        .{
            .what = "the label of a group with a larger font",
            .page =
            \\<select t="s" size="2" style="font:inherit;width:120px"><optgroup t="g" label="group" style="font-size:20px"><option t="a" style="font-size:10px">one</option></optgroup></select>
            ,
            .browser = "s=0,0,120,52 | g=1,1,118,38 | a=1,26,118,13",
        },
    });
}

test "what else is in a list box: boxes around options, text, positioned boxes" {
    try test_page.expectPieces(&.{
        .{
            .what = "a box of its own around an option",
            .page =
            \\<select t="s" size="4" style="font:inherit;width:120px"><div t="x"><option t="a">one</option></div><div t="y" style="padding:3px"><option t="b">two</option></div><option t="c">three</option></select>
            ,
            .browser = "s=0,0,120,54 | x=1,1,118,13 | a=1,1,118,13 | y=1,14,118,19 | b=4,17,112,13 | c=1,33,118,13",
        },
        .{
            .what = "text in it, and in a box in it",
            .page =
            \\<select t="s" size="4" style="font:inherit;width:120px">text<option t="a">one</option><div t="x">text<option t="b">two</option></div></select>
            ,
            .browser = "s=0,0,120,54 | a=1,1,118,13 | x=1,14,118,23 | b=1,24,118,13",
        },
        .{
            .what = "options of other kinds of box",
            .page =
            \\<select t="s" size="3" style="font:inherit;width:120px"><option t="a" style="display:inline-block">one</option><option t="b" style="display:inline-block">two</option><option t="c">three</option></select>
            ,
            .browser = "s=0,0,120,41 | a=1,1,34,13 | b=35,1,34,13 | c=1,14,118,13",
        },
        .{
            .what = "a positioned box in it",
            .page =
            \\<select t="s" size="2" style="font:inherit;width:120px;position:relative"><option t="a">one</option><div t="p" style="position:absolute;top:5px;left:6px;width:7px;height:8px"></div><option t="b">two</option></select>
            ,
            .browser = "s=0,0,120,28 | a=1,1,118,13 | p=7,6,7,8 | b=1,14,118,13",
        },
    });
}

test "the height of a list box, and what is left of it" {
    try test_page.expectPieces(&.{
        .{
            .what = "a height",
            .page =
            \\<select t="s" size="2" style="font:inherit;width:120px;height:70px"><option t="a">one</option><option t="b">two</option><option t="c">three</option></select>
            ,
            .browser = "s=0,0,120,70 | a=1,1,118,13 | b=1,14,118,13 | c=1,27,118,13",
        },
        .{
            .what = "a height with less room",
            .page =
            \\<select t="s" size="5" style="font:inherit;width:120px;height:20px"><option t="a">one</option><option t="b">two</option><option t="c">three</option></select>
            ,
            .browser = "s=0,0,120,20 | a=1,1,118,13 | b=1,14,118,13 | c=1,27,118,13",
        },
        .{
            .what = "a least height",
            .page =
            \\<select t="s" size="2" style="font:inherit;width:120px;min-height:60px"><option t="a">one</option><option t="b">two</option><option t="c">three</option></select>
            ,
            .browser = "s=0,0,120,60 | a=1,1,118,13 | b=1,14,118,13 | c=1,27,118,13",
        },
        .{
            .what = "a largest height",
            .page =
            \\<select t="s" size="5" style="font:inherit;width:120px;max-height:30px"><option t="a">one</option><option t="b">two</option><option t="c">three</option></select>
            ,
            .browser = "s=0,0,120,30 | a=1,1,118,13 | b=1,14,118,13 | c=1,27,118,13",
        },
        .{
            .what = "a padding and a border",
            .page =
            \\<select t="s" size="2" style="font:inherit;width:120px;padding:5px 7px;border:3px solid"><option t="a">one</option><option t="b">two</option><option t="c">three</option></select>
            ,
            .browser = "s=0,0,120,42 | a=10,8,100,13 | b=10,21,100,13 | c=10,34,100,13",
        },
        .{
            .what = "content-box",
            .page =
            \\<select t="s" size="2" style="font:inherit;width:120px;box-sizing:content-box;padding:5px"><option t="a">one</option><option t="b">two</option><option t="c">three</option></select>
            ,
            .browser = "s=0,0,132,38 | a=6,6,120,13 | b=6,19,120,13 | c=6,32,120,13",
        },
        .{
            .what = "as wide as a part of its place",
            .page =
            \\<select t="s" size="2" style="font:inherit;width:50%"><option t="a">one</option><option t="b">two</option><option t="c">three</option></select>
            ,
            .browser = "s=0,0,200,28 | a=1,1,198,13 | b=1,14,198,13 | c=1,27,198,13",
        },
        .{
            .what = "a block",
            .page =
            \\<select t="s" size="2" style="font:inherit;display:block;width:auto;width:300px"><option t="a">one</option><option t="b">two</option><option t="c">three</option></select>
            ,
            .browser = "s=0,0,300,28 | a=1,1,298,13 | b=1,14,298,13 | c=1,27,298,13",
        },
        .{
            .what = "a flex container is a list box all the same",
            .page =
            \\<select t="s" size="3" style="font:inherit;width:120px;display:flex"><option t="a">one</option><option t="b">two</option><option t="c">three</option></select>
            ,
            .browser = "s=0,0,120,41 | a=1,1,118,13 | b=1,14,118,13 | c=1,27,118,13",
        },
        .{
            .what = "a grid",
            .page =
            \\<select t="s" size="3" style="font:inherit;width:120px;display:grid"><option t="a">one</option><option t="b">two</option><option t="c">three</option></select>
            ,
            .browser = "s=0,0,120,41 | a=1,1,118,13 | b=1,14,118,13 | c=1,27,118,13",
        },
    });
}

test "where a list box stands: on a line, floated, between insets, as an item" {
    try test_page.expectPieces(&.{
        .{
            .what = "on a line, its bottom at that of the text",
            .page =
            \\<span t="u">x</span><select t="s" size="2" style="font:inherit;width:120px"><option t="a">one</option><option t="b">two</option><option t="c">three</option></select><span t="v">x</span>
            ,
            .browser = "u=0,18,10,10 | s=10,0,120,28 | a=11,1,118,13 | b=11,14,118,13 | c=11,27,118,13 | v=130,18,10,10",
        },
        .{
            .what = "on a line, its bottom on the baseline",
            .page =
            \\<span t="u">x</span><select t="s" size="2" style="font:inherit;width:120px;vertical-align:baseline"><option t="a">one</option><option t="b">two</option><option t="c">three</option></select><span t="v">x</span>
            ,
            .browser = "u=0,20,10,10 | s=10,0,120,28 | a=11,1,118,13 | b=11,14,118,13 | c=11,27,118,13 | v=130,20,10,10",
        },
        .{
            .what = "floated",
            .page =
            \\<select t="s" size="2" style="font:inherit;width:120px;float:right"><option t="a">one</option><option t="b">two</option><option t="c">three</option></select>
            ,
            .browser = "s=280,0,120,28 | a=281,1,118,13 | b=281,14,118,13 | c=281,27,118,13",
        },
        .{
            .what = "between insets",
            .page =
            \\<div style="position:relative;height:100px"><select t="s" size="2" style="font:inherit;position:absolute;top:10px;bottom:10px;left:20px;width:120px"><option t="a">one</option><option t="b">two</option><option t="c">three</option></select></div>
            ,
            .browser = "s=20,10,120,80 | a=21,11,118,13 | b=21,24,118,13 | c=21,37,118,13",
        },
        .{
            .what = "an item of a flex container",
            .page =
            \\<div style="display:flex"><select t="s" size="2" style="font:inherit;width:120px"><option t="a">one</option><option t="b">two</option><option t="c">three</option></select><div t="k" style="width:50px"></div></div>
            ,
            .browser = "s=0,0,120,28 | a=1,1,118,13 | b=1,14,118,13 | c=1,27,118,13 | k=120,0,50,28",
        },
        .{
            .what = "an item that is stretched",
            .page =
            \\<div style="display:flex;height:80px"><select t="s" size="2" style="font:inherit;width:120px"><option t="a">one</option><option t="b">two</option><option t="c">three</option></select></div>
            ,
            .browser = "s=0,0,120,80 | a=1,1,118,13 | b=1,14,118,13 | c=1,27,118,13",
        },
        .{
            .what = "an item in a column that has no room",
            .page =
            \\<div style="display:flex;flex-direction:column;height:20px"><select t="s" size="4" style="font:inherit;width:120px"><option t="a">one</option><option t="b">two</option><option t="c">three</option></select><div t="k" style="height:10px"></div></div>
            ,
            .browser = "s=0,0,120,17.094 | a=1,1,118,13 | b=1,14,118,13 | c=1,27,118,13 | k=0,17.094,400,2.906",
        },
        .{
            .what = "an item of a grid",
            .page =
            \\<div style="display:grid;grid-template-columns:150px"><select t="s" size="2" style="font:inherit;width:auto"><option t="a">one</option><option t="b">two</option><option t="c">three</option></select></div>
            ,
            .browser = "s=0,0,150,28 | a=1,1,148,13 | b=1,14,148,13 | c=1,27,148,13",
        },
        .{
            .what = "two of them, and a box below",
            .page =
            \\<select t="1s" size="2" style="font:inherit;width:120px"><option t="1a">one</option><option t="1b">two</option><option t="1c">three</option></select><select t="2s" size="3" style="font:inherit;width:120px"><option t="2a">one</option><option t="2b">two</option><option t="2c">three</option></select><div t="z" style="height:5px"></div>
            ,
            .browser = "1s=0,13,120,28 | 1a=1,14,118,13 | 1b=1,27,118,13 | 1c=1,40,118,13 | 2s=120,0,120,41 | 2a=121,1,118,13 | 2b=121,14,118,13 | 2c=121,27,118,13 | z=0,41,400,5",
        },
    });
}

test "size containment and an aspect ratio of a list box, and one from right to left (CSS Contain 2 3.2, CSS Sizing 4 4)" {
    try test_page.expectPieces(&.{
        .{
            .what = "size containment",
            .page =
            \\<select t="s" size="2" style="font:inherit;width:120px;contain:size"><option t="a">one</option><option t="b">two</option><option t="c">three</option></select>
            ,
            .browser = "s=0,0,120,24 | a=1,1,118,13 | b=1,14,118,13 | c=1,27,118,13",
        },
        .{
            .what = "... with a height that the page says",
            .page =
            \\<select t="s" size="2" style="font:inherit;width:120px;contain:size;contain-intrinsic-height:66px"><option t="a">one</option><option t="b">two</option><option t="c">three</option></select>
            ,
            .browser = "s=0,0,120,68 | a=1,1,118,13 | b=1,14,118,13 | c=1,27,118,13",
        },
        .{
            .what = "an aspect ratio",
            .page =
            \\<select t="s" size="2" style="font:inherit;width:120px;aspect-ratio:2"><option t="a">one</option><option t="b">two</option><option t="c">three</option></select>
            ,
            .browser = "s=0,0,120,60 | a=1,1,118,13 | b=1,14,118,13 | c=1,27,118,13",
        },
        .{
            .what = "right to left",
            .page =
            \\<select t="s" size="2" style="font:inherit;width:120px;direction:rtl"><option t="a">one</option><option t="b">two</option><option t="c">three</option></select>
            ,
            .browser = "s=0,0,120,28 | a=1,1,118,13 | b=1,14,118,13 | c=1,27,118,13",
        },
        .{
            .what = "right to left, in a group",
            .page =
            \\<select t="s" size="3" style="font:inherit;width:120px;direction:rtl"><optgroup t="g" label="group"><option t="a">one</option></optgroup></select>
            ,
            .browser = "s=0,0,120,41 | g=1,1,118,26 | a=1,14,118,13",
        },
    });
}

// (The browsers were asked with their scrollbars hidden. A list box has the 15 px of one in its width here, as Chrome has where it shows them, and its rows are as wide as the box.)

test "a list box is as wide as its widest row and a scrollbar" {
    try test_page.expectPieces(&.{
        .{
            .what = "as wide as the widest option",
            .page =
            \\<select t="s" size="3" style="font:inherit;"><option t="a">one</option><option t="b">two</option><option t="c">three</option></select>
            ,
            .browser = "s=0,0,71,41 | a=1,1,69,13 | b=1,14,69,13 | c=1,27,69,13",
        },
        .{
            .what = "... or label of a group",
            .page =
            \\<select t="s" size="3" style="font:inherit;"><optgroup t="g" label="a long group"><option t="a">one</option></optgroup></select>
            ,
            .browser = "s=0,0,141,41 | g=1,1,139,26 | a=1,14,139,13",
        },
        .{
            .what = "... or option of one",
            .page =
            \\<select t="s" size="3" style="font:inherit;"><optgroup t="g" label="x"><option t="a">a long one</option></optgroup></select>
            ,
            .browser = "s=0,0,139,41 | g=1,1,137,26 | a=1,14,137,13",
        },
        .{
            .what = "... or box in it",
            .page =
            \\<select t="s" size="3" style="font:inherit;"><div style="width:77px"></div><option t="a">one</option><option t="b">two</option><option t="c">three</option></select>
            ,
            .browser = "s=0,0,94,41 | a=1,1,92,13 | b=1,14,92,13 | c=1,27,92,13",
        },
        .{
            .what = "nothing in it",
            .page =
            \\<select t="s" size="3" style="font:inherit;"></select>
            ,
            .browser = "s=0,0,17,35",
        },
        .{
            .what = "an option that is not displayed counts for nothing",
            .page =
            \\<select t="s" size="3" style="font:inherit;"><option t="a">one</option><option t="b" style="display:none">a long one</option></select>
            ,
            .browser = "s=0,0,51,41 | a=1,1,49,13 | b=",
        },
        .{
            .what = "a label with many spaces",
            .page =
            \\<select t="s" size="3" style="font:inherit;"><option t="a" label="a     b"></option></select>
            ,
            .browser = "s=0,0,51,41 | a=1,1,49,13",
        },
        .{
            .what = "min-content",
            .page =
            \\<select t="s" size="3" style="font:inherit;width:min-content"><option t="a">a b c</option></select>
            ,
            .browser = "s=0,0,71,41 | a=1,1,69,13",
        },
        .{
            .what = "floated",
            .page =
            \\<select t="s" size="3" style="font:inherit;float:left"><option t="a">one</option><option t="b">two</option><option t="c">three</option></select>
            ,
            .browser = "s=0,0,71,41 | a=1,1,69,13 | b=1,14,69,13 | c=1,27,69,13",
        },
        .{
            .what = "a block, which fills nothing (as a button, and in all three browsers)",
            .page =
            \\<select t="s" size="3" style="font:inherit;display:block"><option t="a">one</option><option t="b">two</option><option t="c">three</option></select>
            ,
            .browser = "s=0,0,71,41 | a=1,1,69,13 | b=1,14,69,13 | c=1,27,69,13",
        },
        .{
            .what = "... in the middle",
            .page =
            \\<select t="s" size="3" style="font:inherit;display:block;margin:0 auto"><option t="a">one</option><option t="b">two</option><option t="c">three</option></select>
            ,
            .browser = "s=164.5,0,71,41 | a=165.5,1,69,13 | b=165.5,14,69,13 | c=165.5,27,69,13",
        },
        .{
            .what = "... that is no less wide than so",
            .page =
            \\<select t="s" size="3" style="font:inherit;display:block;min-width:150px"><option t="a">one</option><option t="b">two</option><option t="c">three</option></select>
            ,
            .browser = "s=0,0,150,41 | a=1,1,148,13 | b=1,14,148,13 | c=1,27,148,13",
        },
        .{
            .what = "a grid is a block then",
            .page =
            \\<select t="s" size="3" style="font:inherit;display:grid"><option t="a">one</option><option t="b">two</option><option t="c">three</option></select>
            ,
            .browser = "s=0,0,71,41 | a=1,1,69,13 | b=1,14,69,13 | c=1,27,69,13",
        },
        .{
            .what = "between two insets it fills",
            .page =
            \\<select t="s" size="3" style="font:inherit;position:absolute;left:0;right:0"><option t="a">one</option><option t="b">two</option><option t="c">three</option></select>
            ,
            .browser = "s=0,0,400,41 | a=1,1,398,13 | b=1,14,398,13 | c=1,27,398,13",
        },
        .{
            .what = "an item of a column is as wide as that",
            .page =
            \\<div style="display:flex;flex-direction:column"><select t="s" size="3" style="font:inherit"><option t="a">one</option><option t="b">two</option><option t="c">three</option></select></div>
            ,
            .browser = "s=0,0,400,41 | a=1,1,398,13 | b=1,14,398,13 | c=1,27,398,13",
        },
        .{
            .what = "and one in an area of a grid",
            .page =
            \\<div style="display:grid;grid-template-columns:200px 200px"><select t="s" size="3" style="font:inherit"><option t="a">one</option><option t="b">two</option><option t="c">three</option></select></div>
            ,
            .browser = "s=0,0,200,41 | a=1,1,198,13 | b=1,14,198,13 | c=1,27,198,13",
        },
        .{
            .what = "an item of a flex container",
            .page =
            \\<div style="display:flex"><select t="s" size="2" style="font:inherit;"><option t="a">one</option><option t="b">two</option><option t="c">three</option></select><div t="k" style="width:50px"></div></div>
            ,
            .browser = "s=0,0,71,28 | a=1,1,69,13 | b=1,14,69,13 | c=1,27,69,13 | k=71,0,50,28",
        },
        .{
            .what = "size containment",
            .page =
            \\<select t="s" size="2" style="font:inherit;contain:size"><option t="a">one</option><option t="b">two</option><option t="c">three</option></select>
            ,
            .browser = "s=0,0,17,24 | a=1,1,15,13 | b=1,14,15,13 | c=1,27,15,13",
        },
        .{
            .what = "... with a width that the page says",
            .page =
            \\<select t="s" size="2" style="font:inherit;contain:size;contain-intrinsic-width:55px"><option t="a">one</option><option t="b">two</option><option t="c">three</option></select>
            ,
            .browser = "s=0,0,57,24 | a=1,1,55,13 | b=1,14,55,13 | c=1,27,55,13",
        },
        .{
            .what = "a least width",
            .page =
            \\<select t="s" size="2" style="font:inherit;min-width:100px"><option t="a">one</option><option t="b">two</option><option t="c">three</option></select>
            ,
            .browser = "s=0,0,100,28 | a=1,1,98,13 | b=1,14,98,13 | c=1,27,98,13",
        },
        .{
            .what = "a largest width",
            .page =
            \\<select t="s" size="2" style="font:inherit;max-width:40px"><option t="a">one</option><option t="b">two</option><option t="c">three</option></select>
            ,
            .browser = "s=0,0,40,28 | a=1,1,38,13 | b=1,14,38,13 | c=1,27,38,13",
        },
    });
}
