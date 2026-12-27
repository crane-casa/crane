//! `text-box-trim` and `text-box-edge` (CSS Inline 3 6) against the browsers. The letters are Ahem's, of 20 px on lines of 60: 16 px above the baseline, which
//! is as high as a capital and as an x is too, and 4 below it. Of 100 pages Chrome 160.0.8195.19 and Firefox 162.0 have the same boxes on 88, Chrome and
//! Safari 27.3 on 82, Firefox and Safari on 76. The numbers are Chrome's but where a test says whose they are.

const test_page = @import("test_page.zig");

test "the edges of a font: what `text-box-edge` names, above the first line and below the last one (CSS Inline 3 6.2, 6.3)" {
    // (Firefox 162 for `alphabetic` alone, which Chrome 160 and Safari 27.3 do not take.)
    try test_page.expectPieces(&.{
        .{
            .what = "both edges, auto",
            .page =
            \\<div t=o style="height:10px"></div><div t=a style="font-size:20px;line-height:60px;text-box-trim:trim-both;text-box-edge:auto">X<br>X</div><div t=u style="height:10px"></div>
            ,
            .browser = "o=0,0,400,10 | a=0,10,400,80 | u=0,90,400,10",
        },
        .{
            .what = "both edges, text",
            .page =
            \\<div t=o style="height:10px"></div><div t=a style="font-size:20px;line-height:60px;text-box-trim:trim-both;text-box-edge:text">X<br>X</div><div t=u style="height:10px"></div>
            ,
            .browser = "o=0,0,400,10 | a=0,10,400,80 | u=0,90,400,10",
        },
        .{
            .what = "both edges, ex alphabetic",
            .page =
            \\<div t=o style="height:10px"></div><div t=a style="font-size:20px;line-height:60px;text-box-trim:trim-both;text-box-edge:ex alphabetic">X<br>X</div><div t=u style="height:10px"></div>
            ,
            .browser = "o=0,0,400,10 | a=0,10,400,76 | u=0,86,400,10",
        },
        .{
            .what = "both edges, text alphabetic",
            .page =
            \\<div t=o style="height:10px"></div><div t=a style="font-size:20px;line-height:60px;text-box-trim:trim-both;text-box-edge:text alphabetic">X<br>X</div><div t=u style="height:10px"></div>
            ,
            .browser = "o=0,0,400,10 | a=0,10,400,76 | u=0,86,400,10",
        },
        .{
            .what = "both edges, cap text",
            .page =
            \\<div t=o style="height:10px"></div><div t=a style="font-size:20px;line-height:60px;text-box-trim:trim-both;text-box-edge:cap text">X<br>X</div><div t=u style="height:10px"></div>
            ,
            .browser = "o=0,0,400,10 | a=0,10,400,80 | u=0,90,400,10",
        },
        .{
            .what = "both edges, cap",
            .page =
            \\<div t=o style="height:10px"></div><div t=a style="font-size:20px;line-height:60px;text-box-trim:trim-both;text-box-edge:cap">X<br>X</div><div t=u style="height:10px"></div>
            ,
            .browser = "o=0,0,400,10 | a=0,10,400,80 | u=0,90,400,10",
        },
        .{
            .what = "both edges, ex",
            .page =
            \\<div t=o style="height:10px"></div><div t=a style="font-size:20px;line-height:60px;text-box-trim:trim-both;text-box-edge:ex">X<br>X</div><div t=u style="height:10px"></div>
            ,
            .browser = "o=0,0,400,10 | a=0,10,400,80 | u=0,90,400,10",
        },
        .{
            .what = "both edges, alphabetic",
            .page =
            \\<div t=o style="height:10px"></div><div t=a style="font-size:20px;line-height:60px;text-box-trim:trim-both;text-box-edge:alphabetic">X<br>X</div><div t=u style="height:10px"></div>
            ,
            .browser = "o=0,0,400,10 | a=0,10,400,76 | u=0,86,400,10",
        },
        .{
            .what = "both edges, cap alphabetic",
            .page =
            \\<div t=o style="height:10px"></div><div t=a style="font-size:20px;line-height:60px;text-box-trim:trim-both;text-box-edge:cap alphabetic">X<br>X</div><div t=u style="height:10px"></div>
            ,
            .browser = "o=0,0,400,10 | a=0,10,400,76 | u=0,86,400,10",
        },
        .{
            .what = "none",
            .page =
            \\<div t=o style="height:10px"></div><div t=a style="font-size:20px;line-height:60px;text-box-trim:none;text-box-edge:text alphabetic">X<br>X</div><div t=u style="height:10px"></div>
            ,
            .browser = "o=0,0,400,10 | a=0,10,400,120 | u=0,130,400,10",
        },
        .{
            .what = "trim-start",
            .page =
            \\<div t=o style="height:10px"></div><div t=a style="font-size:20px;line-height:60px;text-box-trim:trim-start;text-box-edge:text alphabetic">X<br>X</div><div t=u style="height:10px"></div>
            ,
            .browser = "o=0,0,400,10 | a=0,10,400,100 | u=0,110,400,10",
        },
        .{
            .what = "trim-end",
            .page =
            \\<div t=o style="height:10px"></div><div t=a style="font-size:20px;line-height:60px;text-box-trim:trim-end;text-box-edge:text alphabetic">X<br>X</div><div t=u style="height:10px"></div>
            ,
            .browser = "o=0,0,400,10 | a=0,10,400,96 | u=0,106,400,10",
        },
        .{
            .what = "one line",
            .page =
            \\<div t=o style="height:10px"></div><div t=a style="font-size:20px;line-height:60px;text-box-trim:trim-both;">X</div><div t=u style="height:10px"></div>
            ,
            .browser = "o=0,0,400,10 | a=0,10,400,20 | u=0,30,400,10",
        },
    });
}

test "a height that a trimmed box says stays as it is, and its lines begin at the letters (CSS Inline 3 6.2)" {
    try test_page.expectPieces(&.{
        .{
            .what = "as high as it says",
            .page =
            \\<div t=o style="height:10px"></div><div t=a style="font-size:20px;line-height:60px;text-box-trim:trim-both;height:50px">X</div><div t=u style="height:10px"></div>
            ,
            .browser = "o=0,0,400,10 | a=0,10,400,50 | u=0,60,400,10",
        },
        .{
            .what = "at the least",
            .page =
            \\<div t=o style="height:10px"></div><div t=a style="font-size:20px;line-height:60px;text-box-trim:trim-both;min-height:50px">X</div><div t=u style="height:10px"></div>
            ,
            .browser = "o=0,0,400,10 | a=0,10,400,50 | u=0,60,400,10",
        },
        .{
            .what = "at the most",
            .page =
            \\<div t=o style="height:10px"></div><div t=a style="font-size:20px;line-height:60px;text-box-trim:trim-both;max-height:10px">X</div><div t=u style="height:10px"></div>
            ,
            .browser = "o=0,0,400,10 | a=0,10,400,10 | u=0,20,400,10",
        },
        .{
            .what = "at the end of its height",
            .page =
            \\<div t=o style="height:10px"></div><div t=a style="font-size:20px;line-height:60px;text-box-trim:trim-both;height:50px;align-content:end"><span t=s>X</span></div><div t=u style="height:10px"></div>
            ,
            .browser = "o=0,0,400,10 | a=0,10,400,50 | s=0,40,20,20 | u=0,60,400,10",
        },
        .{
            .what = "with a padding of its own",
            .page =
            \\<div t=o style="height:10px"></div><div t=a style="font-size:20px;line-height:60px;text-box-trim:trim-both;padding:3px 0 5px">X</div><div t=u style="height:10px"></div>
            ,
            .browser = "o=0,0,400,10 | a=0,10,400,28 | u=0,38,400,10",
        },
        .{
            .what = "scrolled",
            .page =
            \\<div t=o style="height:10px"></div><div t=a style="font-size:20px;line-height:60px;text-box-trim:trim-both;overflow:auto;height:30px">X<br>X</div><div t=u style="height:10px"></div>
            ,
            .browser = "o=0,0,400,10 | a=0,10,400,30 | u=0,40,400,10",
        },
    });
}

test "the first line and the last one may be in blocks in the box, with no border and no padding between (CSS Inline 3 6.2)" {
    // (Firefox 162 trims nothing through a box that holds its floats.)
    try test_page.expectPieces(&.{
        .{
            .what = "in a block in it",
            .page =
            \\<div t=o style="height:10px"></div><div t=a style="font-size:20px;line-height:60px;text-box-trim:trim-both;"><div t=b style="">X<br>X</div></div><div t=u style="height:10px"></div>
            ,
            .browser = "o=0,0,400,10 | a=0,10,400,80 | b=0,10,400,80 | u=0,90,400,10",
        },
        .{
            .what = "in the first and in the last of three",
            .page =
            \\<div t=o style="height:10px"></div><div t=a style="font-size:20px;line-height:60px;text-box-trim:trim-both;"><div t=b style="">X</div><div t=c style="">X</div><div t=d style="">X</div></div><div t=u style="height:10px"></div>
            ,
            .browser = "o=0,0,400,10 | a=0,10,400,140 | b=0,10,400,40 | c=0,50,400,60 | d=0,110,400,40 | u=0,150,400,10",
        },
        .{
            .what = "the edge is that of the block that the line is in",
            .page =
            \\<div t=o style="height:10px"></div><div t=a style="font-size:20px;line-height:60px;text-box-trim:trim-both;text-box-edge:ex alphabetic"><div t=b style="text-box-edge:text">X</div><div t=c style="">X</div></div><div t=u style="height:10px"></div>
            ,
            .browser = "o=0,0,400,10 | a=0,10,400,76 | b=0,10,400,40 | c=0,50,400,36 | u=0,86,400,10",
        },
        .{
            .what = "nor of the one that asks",
            .page =
            \\<div t=o style="height:10px"></div><div t=a style="font-size:20px;line-height:60px;text-box-trim:trim-both;"><div t=b style="text-box-edge:text alphabetic">X</div></div><div t=u style="height:10px"></div>
            ,
            .browser = "o=0,0,400,10 | a=0,10,400,16 | b=0,10,400,16 | u=0,26,400,10",
        },
        .{
            .what = "a border above the line stops it",
            .page =
            \\<div t=o style="height:10px"></div><div t=a style="font-size:20px;line-height:60px;text-box-trim:trim-both;"><div t=b style="border-top:2px solid">X</div><div t=c style="border-top:2px solid">X</div></div><div t=u style="height:10px"></div>
            ,
            .browser = "o=0,0,400,10 | a=0,10,400,104 | b=0,10,400,62 | c=0,72,400,42 | u=0,114,400,10",
        },
        .{
            .what = "and one below",
            .page =
            \\<div t=o style="height:10px"></div><div t=a style="font-size:20px;line-height:60px;text-box-trim:trim-both;"><div t=b style="border-bottom:2px solid">X</div><div t=c style="border-bottom:2px solid">X</div></div><div t=u style="height:10px"></div>
            ,
            .browser = "o=0,0,400,10 | a=0,10,400,104 | b=0,10,400,42 | c=0,52,400,62 | u=0,114,400,10",
        },
        .{
            .what = "and a padding",
            .page =
            \\<div t=o style="height:10px"></div><div t=a style="font-size:20px;line-height:60px;text-box-trim:trim-both;"><div t=b style="padding:2px 0">X</div></div><div t=u style="height:10px"></div>
            ,
            .browser = "o=0,0,400,10 | a=0,10,400,64 | b=0,10,400,64 | u=0,74,400,10",
        },
        .{
            .what = "a margin does not",
            .page =
            \\<div t=o style="height:10px"></div><div t=a style="font-size:20px;line-height:60px;text-box-trim:trim-both;"><div t=b style="margin:4px 0">X</div></div><div t=u style="height:10px"></div>
            ,
            .browser = "o=0,0,400,10 | a=0,14,400,20 | b=0,14,400,20 | u=0,38,400,10",
        },
        .{
            .what = "a first block with nothing in it",
            .page =
            \\<div t=o style="height:10px"></div><div t=a style="font-size:20px;line-height:60px;text-box-trim:trim-both;"><div t=n style=""></div><div t=b style="">X</div><div t=m style=""></div></div><div t=u style="height:10px"></div>
            ,
            .browser = "o=0,0,400,10 | a=0,10,400,60 | n=0,10,400,0 | b=0,10,400,60 | m=0,70,400,0 | u=0,70,400,10",
        },
        .{
            .what = "a first block with a height",
            .page =
            \\<div t=o style="height:10px"></div><div t=a style="font-size:20px;line-height:60px;text-box-trim:trim-both;"><div t=n style="height:5px"></div><div t=b style="">X</div><div t=m style="height:5px"></div></div><div t=u style="height:10px"></div>
            ,
            .browser = "o=0,0,400,10 | a=0,10,400,70 | n=0,10,400,5 | b=0,15,400,60 | m=0,75,400,5 | u=0,80,400,10",
        },
        .{
            .what = "the first is positioned",
            .page =
            \\<div t=o style="height:10px"></div><div t=a style="font-size:20px;line-height:60px;text-box-trim:trim-both;"><div t=p style="position:absolute;width:5px;height:5px"></div><div t=b style="">X</div><div t=q style="position:absolute;width:5px;height:5px"></div></div><div t=u style="height:10px"></div>
            ,
            .browser = "o=0,0,400,10 | a=0,10,400,20 | p=0,10,5,5 | b=0,10,400,20 | q=0,30,5,5 | u=0,30,400,10",
        },
        .{
            .what = "the first is a float",
            .page =
            \\<div t=o style="height:10px"></div><div t=a style="font-size:20px;line-height:60px;text-box-trim:trim-both;"><div t=p style="float:left;width:5px;height:5px"></div><div t=b style="">X</div><div t=q style="float:left;width:5px;height:5px"></div></div><div t=u style="height:10px"></div>
            ,
            .browser = "o=0,0,400,10 | a=0,10,400,20 | p=0,10,5,5 | b=0,10,400,20 | q=0,30,5,5 | u=0,30,400,10",
        },
        .{
            .what = "a line of the block before a block in it",
            .page =
            \\<div t=o style="height:10px"></div><div t=a style="font-size:20px;line-height:60px;text-box-trim:trim-both;">X<div t=b style="">X</div>X</div><div t=u style="height:10px"></div>
            ,
            .browser = "o=0,0,400,10 | a=0,10,400,140 | b=0,50,400,60 | u=0,150,400,10",
        },
        .{
            .what = "a block that holds its floats",
            .page =
            \\<div t=o style="height:10px"></div><div t=a style="font-size:20px;line-height:60px;text-box-trim:trim-both;"><div t=b style="display:flow-root">X</div></div><div t=u style="height:10px"></div>
            ,
            .browser = "o=0,0,400,10 | a=0,10,400,20 | b=0,10,400,20 | u=0,30,400,10",
        },
        .{
            .what = "a block that scrolls",
            .page =
            \\<div t=o style="height:10px"></div><div t=a style="font-size:20px;line-height:60px;text-box-trim:trim-both;"><div t=b style="overflow:hidden">X</div></div><div t=u style="height:10px"></div>
            ,
            .browser = "o=0,0,400,10 | a=0,10,400,20 | b=0,10,400,20 | u=0,30,400,10",
        },
        .{
            .what = "a negative margin above the first",
            .page =
            \\<div t=o style="height:10px"></div><div t=a style="font-size:20px;line-height:60px;text-box-trim:trim-both;"><div t=b style="margin-top:-5px">X</div></div><div t=u style="height:10px"></div>
            ,
            .browser = "o=0,0,400,10 | a=0,5,400,20 | b=0,5,400,20 | u=0,25,400,10",
        },
        .{
            .what = "two in one another that ask",
            .page =
            \\<div t=o style="height:10px"></div><div t=a style="font-size:20px;line-height:60px;text-box-trim:trim-start;text-box-edge:text alphabetic"><div t=b style="text-box-trim:trim-end">X<br>X</div><div t=c style="">X</div></div><div t=u style="height:10px"></div>
            ,
            .browser = "o=0,0,400,10 | a=0,10,400,136 | b=0,10,400,76 | c=0,86,400,60 | u=0,146,400,10",
        },
    });
}

test "nothing is trimmed through a flex container, a grid container or a table, but in their items and cells (CSS Inline 3 6.2)" {
    // (Firefox 162 trims the lines of an item for a box around the container; Chrome 160 and Safari 27.3 do not.)
    try test_page.expectPieces(&.{
        .{
            .what = "a flex container in it",
            .page =
            \\<div t=o style="height:10px"></div><div t=a style="font-size:20px;line-height:60px;text-box-trim:trim-both;"><div t=b style="display:flex"><div t=i style="">X</div></div></div><div t=u style="height:10px"></div>
            ,
            .browser = "o=0,0,400,10 | a=0,10,400,60 | b=0,10,400,60 | i=0,10,20,60 | u=0,70,400,10",
        },
        .{
            .what = "a flex container",
            .page =
            \\<div t=o style="height:10px"></div><div t=a style="font-size:20px;line-height:60px;text-box-trim:trim-both;display:flex"><div t=i style="">X</div></div><div t=u style="height:10px"></div>
            ,
            .browser = "o=0,0,400,10 | a=0,10,400,60 | i=0,10,20,60 | u=0,70,400,10",
        },
        .{
            .what = "an item",
            .page =
            \\<div t=o style="height:10px"></div><div t=a style="font-size:20px;line-height:60px;display:flex"><div t=i style="text-box-trim:trim-both;">X</div><div t=j style="">X</div></div><div t=u style="height:10px"></div>
            ,
            .browser = "o=0,0,400,10 | a=0,10,400,60 | i=0,10,20,60 | j=20,10,20,60 | u=0,70,400,10",
        },
        .{
            .what = "an item of a grid",
            .page =
            \\<div t=o style="height:10px"></div><div t=a style="font-size:20px;line-height:60px;display:grid"><div t=i style="text-box-trim:trim-both;">X</div><div t=j style="">X</div></div><div t=u style="height:10px"></div>
            ,
            .browser = "o=0,0,400,10 | a=0,10,400,80 | i=0,10,400,20 | j=0,30,400,60 | u=0,90,400,10",
        },
        .{
            .what = "an inline-block",
            .page =
            \\<div t=o style="height:10px"></div><div t=a style="font-size:20px;line-height:60px;">X<span t=i style="display:inline-block;text-box-trim:trim-both;">X</span></div><div t=u style="height:10px"></div>
            ,
            .browser = "o=0,0,400,10 | a=0,10,400,60 | i=20,30,20,20 | u=0,70,400,10",
        },
        .{
            .what = "in an inline-block",
            .page =
            \\<div t=o style="height:10px"></div><div t=a style="font-size:20px;line-height:60px;text-box-trim:trim-both;"><span t=i style="display:inline-block">X</span></div><div t=u style="height:10px"></div>
            ,
            .browser = "o=0,0,400,10 | a=0,10,400,20 | i=0,-10,20,60 | u=0,30,400,10",
        },
        .{
            .what = "a positioned box",
            .page =
            \\<div t=a style="position:absolute;font-size:20px;line-height:60px;text-box-trim:trim-both;">X</div>
            ,
            .browser = "a=0,0,20,20",
        },
        .{
            .what = "a float",
            .page =
            \\<div t=o style="height:10px"></div><div t=a style="float:left;font-size:20px;line-height:60px;text-box-trim:trim-both;">X</div><div t=u style="height:10px"></div>
            ,
            .browser = "o=0,0,400,10 | a=0,10,20,20 | u=0,10,400,10",
        },
    });
}

test "a line with something else on it is trimmed to the letters of the block that it is in, and what is on it stays (CSS Inline 3 6.2)" {
    // (In Safari 27.3 a line that is lower than its letters is not made higher, and what stands at the top of a line begins where the letters do.)
    try test_page.expectPieces(&.{
        .{
            .what = "a line lower than its letters",
            .page =
            \\<div t=o style="height:10px"></div><div t=a style="font-size:20px;line-height:10px;text-box-trim:trim-both;"><span t=s>X</span><br>X</div><div t=u style="height:10px"></div>
            ,
            .browser = "o=0,0,400,10 | a=0,10,400,30 | s=0,10,20,20 | u=0,40,400,10",
        },
        .{
            .what = "of no height",
            .page =
            \\<div t=o style="height:10px"></div><div t=a style="font-size:20px;line-height:0;text-box-trim:trim-both;"><span t=s>X</span></div><div t=u style="height:10px"></div>
            ,
            .browser = "o=0,0,400,10 | a=0,10,400,20 | s=0,10,20,20 | u=0,30,400,10",
        },
        .{
            .what = "larger letters on the line",
            .page =
            \\<div t=o style="height:10px"></div><div t=a style="font-size:20px;line-height:60px;text-box-trim:trim-both;">X<span t=s style="font-size:80px;line-height:80px">X</span></div><div t=u style="height:10px"></div>
            ,
            .browser = "o=0,0,400,10 | a=0,10,400,20 | s=20,-38,80,80 | u=0,30,400,10",
        },
        .{
            .what = "a picture on the line",
            .page =
            \\<div t=o style="height:10px"></div><div t=a style="font-size:20px;line-height:60px;text-box-trim:trim-both;">X<span t=s style="display:inline-block;width:10px;height:70px"></span></div><div t=u style="height:10px"></div>
            ,
            .browser = "o=0,0,400,10 | a=0,10,400,20 | s=20,-44,10,70 | u=0,30,400,10",
        },
        .{
            .what = "at the bottom of the line",
            .page =
            \\<div t=o style="height:10px"></div><div t=a style="font-size:20px;line-height:60px;text-box-trim:trim-both;">X<span t=s style="display:inline-block;width:10px;height:70px;vertical-align:bottom"></span></div><div t=u style="height:10px"></div>
            ,
            .browser = "o=0,0,400,10 | a=0,10,400,20 | s=20,-20,10,70 | u=0,30,400,10",
        },
        .{
            .what = "at the top of the line",
            .page =
            \\<div t=o style="height:10px"></div><div t=a style="font-size:20px;line-height:60px;text-box-trim:trim-both;">X<span t=s style="display:inline-block;width:10px;height:70px;vertical-align:top"></span></div><div t=u style="height:10px"></div>
            ,
            .browser = "o=0,0,400,10 | a=0,10,400,20 | s=20,-10,10,70 | u=0,30,400,10",
        },
        .{
            .what = "low at the top of the line",
            .page =
            \\<div t=o style="height:10px"></div><div t=a style="font-size:20px;line-height:60px;text-box-trim:trim-both;">X<span t=s style="display:inline-block;width:10px;height:5px;vertical-align:top"></span><span t=r style="display:inline-block;width:10px;height:5px;vertical-align:bottom"></span></div><div t=u style="height:10px"></div>
            ,
            .browser = "o=0,0,400,10 | a=0,10,400,20 | s=20,-10,10,5 | r=30,45,10,5 | u=0,30,400,10",
        },
        .{
            .what = "a last line with nothing on it",
            .page =
            \\<div t=o style="height:10px"></div><div t=a style="font-size:20px;line-height:60px;text-box-trim:trim-both;">X<br><span t=s></span></div><div t=u style="height:10px"></div>
            ,
            .browser = "o=0,0,400,10 | a=0,10,400,20 | s=0,30,0,0 | u=0,30,400,10",
        },
        .{
            .what = "nothing in it",
            .page =
            \\<div t=o style="height:10px"></div><div t=a style="font-size:20px;line-height:60px;text-box-trim:trim-both;"></div><div t=u style="height:10px"></div>
            ,
            .browser = "o=0,0,400,10 | a=0,10,400,0 | u=0,10,400,10",
        },
    });
}

test "floats on a trimmed line, and beside it (CSS Inline 3 6.2, CSS 2 9.5)" {
    // (A float that is met on the first line begins where the letters do: "a floating box's outer top may not be higher than the top of its containing block", CSS 2 9.5.1 rule 4.
    // So in Safari 27.3; in Chrome 160 and Firefox 162 it is as far above the box as the line went before: p=0,-10,10,5.)
    try test_page.expectPieces(&.{
        .{
            .what = "a float met on the first line",
            .page =
            \\<div t=o style="height:10px"></div><div t=a style="font-size:20px;line-height:60px;text-box-trim:trim-both;"><div t=p style="float:left;width:10px;height:5px"></div>X<br>X<div t=q style="float:left;width:10px;height:5px"></div></div><div t=u style="height:10px"></div>
            ,
            .browser = "o=0,0,400,10 | a=0,10,400,80 | p=0,10,10,5 | q=0,50,10,5 | u=0,90,400,10",
        },
        .{
            .what = "a float met behind the letters",
            .page =
            \\<div t=o style="height:10px"></div><div t=a style="font-size:20px;line-height:60px;text-box-trim:trim-both;">X<div t=p style="float:left;width:10px;height:5px"></div><br>X<br><div t=q style="float:left;width:10px;height:5px"></div></div><div t=u style="height:10px"></div>
            ,
            .browser = "o=0,0,400,10 | a=0,10,400,80 | p=0,10,10,5 | q=0,90,10,5 | u=0,90,400,10",
        },
        .{
            .what = "a float above",
            .page =
            \\<div t=o style="height:10px"></div><div t=p style="float:left;width:10px;height:15px"></div><div t=a style="font-size:20px;line-height:60px;text-box-trim:trim-both;"><span t=s>X</span><br><span t=r>X</span></div><div t=u style="height:10px"></div>
            ,
            .browser = "o=0,0,400,10 | p=0,10,10,15 | a=0,10,400,80 | s=10,10,20,20 | r=0,70,20,20 | u=0,90,400,10",
        },
        .{
            .what = "floats alone",
            .page =
            \\<div t=o style="height:10px"></div><div t=a style="font-size:20px;line-height:60px;text-box-trim:trim-both;"><div t=p style="float:left;width:10px;height:5px"></div></div><div t=u style="height:10px"></div>
            ,
            .browser = "o=0,0,400,10 | a=0,10,400,0 | p=0,10,10,5 | u=0,10,400,10",
        },
        .{
            .what = "cleared by a line break",
            .page =
            \\<div t=o style="height:10px"></div><div t=p style="float:left;width:10px;height:95px"></div><div t=a style="font-size:20px;line-height:60px;text-box-trim:trim-both;">X<br style="clear:both"></div><div t=u style="height:10px"></div>
            ,
            .browser = "o=0,0,400,10 | p=0,10,10,95 | a=0,10,400,95 | u=0,105,400,10",
        },
    });
}

test "a block in an inline box is the first or the last thing of the box around it as any other (CSS Inline 3 6.2, CSS 2 9.2.1.1)" {
    // (Firefox 162. In Chrome 160 an inline box has one rectangle for two blocks in it; Safari 27.3 trims one of the two lines where a block is among them.)
    try test_page.expectPieces(&.{
        .{
            .what = "a block in an inline box",
            .page =
            \\<div t=o style="height:10px"></div><div t=a style="font-size:20px;line-height:60px;text-box-trim:trim-both;"><span t=s><div t=b>X<br>X</div></span></div><div t=u style="height:10px"></div>
            ,
            .browser = "o=0,0,400,10 | a=0,10,400,80 | s=0,10,0,0 + 0,10,400,80 + 0,90,0,0 | b=0,10,400,80 | u=0,90,400,10",
        },
        .{
            .what = "with a line behind it",
            .page =
            \\<div t=o style="height:10px"></div><div t=a style="font-size:20px;line-height:60px;text-box-trim:trim-both;"><span t=s><div t=b>X<br>X</div></span>X</div><div t=u style="height:10px"></div>
            ,
            .browser = "o=0,0,400,10 | a=0,10,400,140 | s=0,10,0,0 + 0,10,400,100 + 0,130,0,20 | b=0,10,400,100 | u=0,150,400,10",
        },
        .{
            .what = "with a line before it",
            .page =
            \\<div t=o style="height:10px"></div><div t=a style="font-size:20px;line-height:60px;text-box-trim:trim-both;">X<span t=s><div t=b>X<br>X</div></span></div><div t=u style="height:10px"></div>
            ,
            .browser = "o=0,0,400,10 | a=0,10,400,140 | s=20,10,0,20 + 0,50,400,100 + 0,150,0,0 | b=0,50,400,100 | u=0,150,400,10",
        },
        .{
            .what = "two of them",
            .page =
            \\<div t=o style="height:10px"></div><div t=a style="font-size:20px;line-height:60px;text-box-trim:trim-both;"><span t=s><div t=b>X</div><div t=c>X</div></span></div><div t=u style="height:10px"></div>
            ,
            .browser = "o=0,0,400,10 | a=0,10,400,80 | s=0,10,0,0 + 0,10,400,40 + 0,50,400,40 + 0,90,0,0 | b=0,10,400,40 | c=0,50,400,40 | u=0,90,400,10",
        },
    });
}

test "an inline box is as high as its own `text-box-edge` says, and its line as high as before (CSS Inline 3 6.2)" {
    try test_page.expectPieces(&.{
        .{
            .what = "an inline box",
            .page =
            \\<div t=o style="height:10px"></div><div t=a style="font-size:20px;line-height:60px;"><span t=s style="text-box-trim:trim-both;text-box-edge:ex alphabetic">X</span></div><div t=u style="height:10px"></div>
            ,
            .browser = "o=0,0,400,10 | a=0,10,400,60 | s=0,30,20,16 | u=0,70,400,10",
        },
        .{
            .what = "an inline box with a border",
            .page =
            \\<div t=o style="height:10px"></div><div t=a style="font-size:20px;line-height:60px;"><span t=s style="text-box-trim:trim-end;text-box-edge:ex alphabetic;border:2px solid;padding:1px">X<b t=b>X</b></span></div><div t=u style="height:10px"></div>
            ,
            .browser = "o=0,0,400,10 | a=0,10,400,60 | s=0,27,46,22 | b=23,30,20,20 | u=0,70,400,10",
        },
    });
}

test "each column begins with a trimmed line and ends with one (CSS Inline 3 6.2)" {
    // (Chrome 160 and Firefox 162. Safari 27.3 trims the first line of the first column and the last one of the last.)
    try test_page.expectPieces(&.{
        .{
            .what = "four lines, 80 high",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;column-fill:auto;height:80px;font-size:20px;line-height:60px;orphans:1;widows:1;text-box-trim:trim-both;"><span t=a>X</span><br><span t=b>X</span><br><span t=c2>X</span><br><span t=d>X</span></div>
            ,
            .browser = "c=0,0,200,80 | a=0,0,20,20 | b=0,60,20,20 | c2=100,0,20,20 | d=100,60,20,20",
        },
        .{
            .what = "four lines, 100 high",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;column-fill:auto;height:100px;font-size:20px;line-height:60px;orphans:1;widows:1;text-box-trim:trim-both;"><span t=a>X</span><br><span t=b>X</span><br><span t=c2>X</span><br><span t=d>X</span></div>
            ,
            .browser = "c=0,0,200,100 | a=0,0,20,20 | b=0,60,20,20 | c2=100,0,20,20 | d=100,60,20,20",
        },
        .{
            .what = "four lines, 120 high",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;column-fill:auto;height:120px;font-size:20px;line-height:60px;orphans:1;widows:1;text-box-trim:trim-both;"><span t=a>X</span><br><span t=b>X</span><br><span t=c2>X</span><br><span t=d>X</span></div>
            ,
            .browser = "c=0,0,200,120 | a=0,0,20,20 | b=0,60,20,20 | c2=100,0,20,20 | d=100,60,20,20",
        },
        .{
            .what = "four lines, 140 high",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;column-fill:auto;height:140px;font-size:20px;line-height:60px;orphans:1;widows:1;text-box-trim:trim-both;"><span t=a>X</span><br><span t=b>X</span><br><span t=c2>X</span><br><span t=d>X</span></div>
            ,
            .browser = "c=0,0,200,140 | a=0,0,20,20 | b=0,60,20,20 | c2=0,120,20,20 | d=100,0,20,20",
        },
        .{
            .what = "four lines, 60 high",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;column-fill:auto;height:60px;font-size:20px;line-height:60px;orphans:1;widows:1;text-box-trim:trim-both;"><span t=a>X</span><br><span t=b>X</span><br><span t=c2>X</span><br><span t=d>X</span></div>
            ,
            .browser = "c=0,0,200,60 | a=0,0,20,20 | b=100,0,20,20 | c2=200,0,20,20 | d=300,0,20,20",
        },
        .{
            .what = "four lines, 30 high",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;column-fill:auto;height:30px;font-size:20px;line-height:60px;orphans:1;widows:1;text-box-trim:trim-both;"><span t=a>X</span><br><span t=b>X</span><br><span t=c2>X</span><br><span t=d>X</span></div>
            ,
            .browser = "c=0,0,200,30 | a=0,0,20,20 | b=100,0,20,20 | c2=200,0,20,20 | d=300,0,20,20",
        },
        .{
            .what = "balanced, 1 lines",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;font-size:20px;line-height:60px;orphans:1;widows:1;text-box-trim:trim-both;"><span t=a>X</span></div>
            ,
            .browser = "c=0,0,200,20 | a=0,0,20,20",
        },
        .{
            .what = "balanced, 2 lines",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;font-size:20px;line-height:60px;orphans:1;widows:1;text-box-trim:trim-both;"><span t=a>X</span><br><span t=b>X</span></div>
            ,
            .browser = "c=0,0,200,40 | a=0,0,20,20 | b=100,0,20,20",
        },
        .{
            .what = "balanced, 3 lines",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;font-size:20px;line-height:60px;orphans:1;widows:1;text-box-trim:trim-both;"><span t=a>X</span><br><span t=b>X</span><br><span t=c2>X</span></div>
            ,
            .browser = "c=0,0,200,80 | a=0,0,20,20 | b=0,60,20,20 | c2=100,0,20,20",
        },
        .{
            .what = "balanced, 5 lines",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;font-size:20px;line-height:60px;orphans:1;widows:1;text-box-trim:trim-both;"><span t=a>X</span><br><span t=b>X</span><br><span t=c2>X</span><br><span t=d>X</span><br><span t=e>X</span></div>
            ,
            .browser = "c=0,0,200,140 | a=0,0,20,20 | b=0,60,20,20 | c2=0,120,20,20 | d=100,0,20,20 | e=100,60,20,20",
        },
        .{
            .what = "80 high, trim-start",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;column-fill:auto;height:80px;font-size:20px;line-height:60px;orphans:1;widows:1;text-box-trim:trim-start"><span t=a>X</span><br><span t=b>X</span><br><span t=c2>X</span><br><span t=d>X</span></div>
            ,
            .browser = "c=0,0,200,80 | a=0,0,20,20 | b=100,0,20,20 | c2=200,0,20,20 | d=300,0,20,20",
        },
        .{
            .what = "80 high, trim-end",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;column-fill:auto;height:80px;font-size:20px;line-height:60px;orphans:1;widows:1;text-box-trim:trim-end"><span t=a>X</span><br><span t=b>X</span><br><span t=c2>X</span><br><span t=d>X</span></div>
            ,
            .browser = "c=0,0,200,80 | a=0,20,20,20 | b=100,20,20,20 | c2=200,20,20,20 | d=300,20,20,20",
        },
        .{
            .what = "in a block",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;column-fill:auto;height:80px;font-size:20px;line-height:60px;orphans:1;widows:1;text-box-trim:trim-both;"><div t=p><span t=a>X</span><br><span t=b>X</span><br><span t=c2>X</span><br><span t=d>X</span></div></div>
            ,
            .browser = "c=0,0,200,80 | p=0,0,100,80 + 100,0,100,80 | a=0,0,20,20 | b=0,60,20,20 | c2=100,0,20,20 | d=100,60,20,20",
        },
        .{
            .what = "in blocks",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;column-fill:auto;height:80px;font-size:20px;line-height:60px;orphans:1;widows:1;text-box-trim:trim-both;"><div t=p><span t=a>X</span><br><span t=b>X</span></div><div t=q><span t=c2>X</span><br><span t=d>X</span></div></div>
            ,
            .browser = "c=0,0,200,80 | p=0,0,100,80 | a=0,0,20,20 | b=0,60,20,20 | q=100,0,100,80 | c2=100,0,20,20 | d=100,60,20,20",
        },
        .{
            .what = "in blocks with a margin",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;column-fill:auto;height:80px;font-size:20px;line-height:60px;orphans:1;widows:1;text-box-trim:trim-both;"><div t=p style="margin:4px 0"><span t=a>X</span><br><span t=b>X</span></div><div t=q style="margin:4px 0"><span t=c2>X</span><br><span t=d>X</span></div></div>
            ,
            .browser = "c=0,0,200,80 | p=0,4,100,76 + 100,0,100,40 | a=0,4,20,20 | b=100,0,20,20 | q=200,0,100,80 | c2=200,0,20,20 | d=200,60,20,20",
        },
        .{
            .what = "the asking block is in the columns",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;column-fill:auto;height:120px;font-size:20px;line-height:60px;orphans:1;widows:1;"><div t=p style="text-box-trim:trim-both;"><span t=a>X</span><br><span t=b>X</span><br><span t=c2>X</span><br><span t=d>X</span></div></div>
            ,
            .browser = "c=0,0,200,120 | p=0,0,100,120 + 100,0,100,100 | a=0,0,20,20 | b=0,60,20,20 | c2=100,20,20,20 | d=100,80,20,20",
        },
        .{
            .what = "a float at the top of the second",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;column-fill:auto;height:80px;font-size:20px;line-height:60px;orphans:1;widows:1;text-box-trim:trim-both;"><span t=a>X</span><br><span t=b>X</span><br><div t=f style="float:left;width:10px;height:10px"></div><span t=c2>X</span></div>
            ,
            .browser = "c=0,0,200,80 | a=0,0,20,20 | b=0,60,20,20 | f=100,0,10,10 | c2=110,0,20,20",
        },
        .{
            .what = "a picture on a line",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;column-fill:auto;height:100px;font-size:20px;line-height:60px;orphans:1;widows:1;text-box-trim:trim-both;"><span t=a>X</span><br><span t=b>X</span><br><span t=i style="display:inline-block;width:10px;height:70px"></span><span t=c2>X</span></div>
            ,
            .browser = "c=0,0,200,100 | a=0,0,20,20 | b=0,60,20,20 | i=100,-54,10,70 | c2=110,0,20,20",
        },
        .{
            .what = "scrolling, a page each",
            .page =
            \\<div t=c style="columns:200px;column-gap:0;width:200px;height:80px;font-size:20px;line-height:60px;orphans:1;widows:1;text-box-trim:trim-both;"><span t=a>X</span><br><span t=b>X</span><br><span t=c2>X</span><br><span t=d>X</span><br><span t=e>X</span></div>
            ,
            .browser = "c=0,0,200,80 | a=0,0,20,20 | b=0,60,20,20 | c2=200,0,20,20 | d=200,60,20,20 | e=400,0,20,20",
        },
    });
}

test "balanced columns with trimmed lines, and a box across the columns: those below it begin with no trimmed line, and those above it end with none (CSS Inline 3 6.2, CSS Multicol 1 7.1)" {
    // (Firefox 162. The columns of Chrome 160 are higher than what is in them there. In a page of Chrome's own tests a box across begins the columns anew.)
    try test_page.expectPieces(&.{
        .{
            .what = "balanced, 4 lines",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;font-size:20px;line-height:60px;orphans:1;widows:1;text-box-trim:trim-both;"><span t=a>X</span><br><span t=b>X</span><br><span t=c2>X</span><br><span t=d>X</span></div>
            ,
            .browser = "c=0,0,200,80 | a=0,0,20,20 | b=0,60,20,20 | c2=100,0,20,20 | d=100,60,20,20",
        },
        .{
            .what = "balanced, four, trim-start",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;font-size:20px;line-height:60px;orphans:1;widows:1;text-box-trim:trim-start"><span t=a>X</span><br><span t=b>X</span><br><span t=c2>X</span><br><span t=d>X</span></div>
            ,
            .browser = "c=0,0,200,100 | a=0,0,20,20 | b=0,60,20,20 | c2=100,0,20,20 | d=100,60,20,20",
        },
        .{
            .what = "balanced, four, trim-end",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;font-size:20px;line-height:60px;orphans:1;widows:1;text-box-trim:trim-end"><span t=a>X</span><br><span t=b>X</span><br><span t=c2>X</span><br><span t=d>X</span></div>
            ,
            .browser = "c=0,0,200,100 | a=0,20,20,20 | b=0,80,20,20 | c2=100,20,20,20 | d=100,80,20,20",
        },
        .{
            .what = "a heading across first",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;font-size:20px;line-height:60px;orphans:1;widows:1;text-box-trim:trim-both;"><div t=s style="column-span:all">X</div><span t=a>X</span><br><span t=b>X</span><br><span t=c2>X</span><br><span t=d>X</span></div>
            ,
            .browser = "c=0,0,200,140 | s=0,0,200,40 | a=0,60,20,20 | b=0,120,20,20 | c2=100,60,20,20 | d=100,120,20,20",
        },
        .{
            .what = "a heading across last",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;font-size:20px;line-height:60px;orphans:1;widows:1;text-box-trim:trim-both;"><span t=a>X</span><br><span t=b>X</span><br><span t=c2>X</span><br><span t=d>X</span><div t=s style="column-span:all">X</div></div>
            ,
            .browser = "c=0,0,200,140 | a=0,0,20,20 | b=0,60,20,20 | c2=100,0,20,20 | d=100,60,20,20 | s=0,100,200,40",
        },
        .{
            .what = "a heading across between",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;font-size:20px;line-height:60px;orphans:1;widows:1;text-box-trim:trim-both;"><div t=p><span t=a>X</span><br><span t=b>X</span><br><span t=c2>X</span><br><span t=d>X</span></div><div t=s style="column-span:all">X</div><div t=q><span t=e>X</span><br><span t=f>X</span><br><span t=g>X</span><br><span t=h>X</span></div></div>
            ,
            .browser = "c=0,0,200,260 | p=0,0,100,100 + 100,0,100,100 | a=0,0,20,20 | b=0,60,20,20 | c2=100,0,20,20 | d=100,60,20,20 | s=0,100,200,60 | q=0,160,100,100 + 100,160,100,100 | e=0,180,20,20 | f=0,240,20,20 | g=100,180,20,20 | h=100,240,20,20",
        },
        .{
            .what = "two headings across",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;font-size:20px;line-height:60px;orphans:1;widows:1;text-box-trim:trim-both;"><div t=s style="column-span:all">X</div><div t=p><span t=a>X</span><br><span t=b>X</span><br><span t=c2>X</span><br><span t=d>X</span></div><div t=r style="column-span:all">X</div></div>
            ,
            .browser = "c=0,0,200,200 | s=0,0,200,40 | p=0,40,100,120 + 100,40,100,120 | a=0,60,20,20 | b=0,120,20,20 | c2=100,60,20,20 | d=100,120,20,20 | r=0,160,200,40",
        },
    });
}

test "a padding in a column stops what is trimmed at its top, and none goes on there from the column before (CSS Inline 3 6.2, CSS Fragmentation 3 5.4.1)" {
    // (The three have three answers for the first. By the text a box that goes on has no padding there, and one that begins has.)
    try test_page.expectPieces(&.{
        .{
            .what = "in blocks with a padding",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;column-fill:auto;height:80px;font-size:20px;line-height:60px;orphans:1;widows:1;text-box-trim:trim-both;"><div t=p style="padding:2px 0"><span t=a>X</span><br><span t=b>X</span></div><div t=q style="padding:2px 0"><span t=c2>X</span><br><span t=d>X</span></div></div>
            ,
            .browser = "c=0,0,200,80 | p=0,0,100,80 + 100,0,100,42 | a=0,22,20,20 | b=100,0,20,20 | q=200,0,100,80 + 300,0,100,42 | c2=200,22,20,20 | d=300,0,20,20",
        },
        .{
            .what = "a break asked for",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;column-fill:auto;height:80px;font-size:20px;line-height:60px;orphans:1;widows:1;text-box-trim:trim-both;"><div t=p><span t=a>X</span></div><div t=q style="break-before:column"><span t=b>X</span></div></div>
            ,
            .browser = "c=0,0,200,80 | p=0,0,100,40 | a=0,0,20,20 | q=100,0,100,20 | b=100,0,20,20",
        },
        .{
            .what = "a break asked for, a height above",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;column-fill:auto;height:80px;font-size:20px;line-height:60px;orphans:1;widows:1;text-box-trim:trim-both;"><div t=p><span t=a>X</span></div><div t=q style="break-before:column"><div style="height:5px"></div><span t=b>X</span></div></div>
            ,
            .browser = "c=0,0,200,80 | p=0,0,100,40 | a=0,0,20,20 | q=100,0,100,45 | b=100,25,20,20",
        },
    });
}
