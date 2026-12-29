//! `text-box-trim` and `text-box-edge` (CSS Inline 3 6; GitHub #1495).

const std = @import("std");
const platform = @import("platform");
const test_page = @import("test_page.zig");
const text_metrics = @import("text_metrics.zig");

const testing = std.testing;

test "the first line of a block begins with its letters, and its last one ends with them, where text-box-trim says so (CSS Inline 3 6.2; GitHub #1495)" {
    // (In a box of 400 px. Where the three browsers differ the case says so; why each is chosen is at the code: inline.zig `trimmed`, block.zig `trimsInside`.)
    try test_page.expectBrowser(&.{
        .{
            .what = "both sides of a line",
            .page =
            \\<div t=a style="text-box-trim:trim-both"><span t=b>AA</span></div><div t=x>A</div>
            ,
            .in = "display:flow-root;line-height:30px",
            .browser = "a=0,0,400,10 | b=0,0,20,10 | x=0,10,400,30",
        },
        .{
            .what = "the start",
            .page =
            \\<div t=a style="text-box-trim:trim-start"><span t=b>AA</span></div><div t=x>A</div>
            ,
            .in = "display:flow-root;line-height:30px",
            .browser = "a=0,0,400,20 | b=0,0,20,10 | x=0,20,400,30",
        },
        .{
            .what = "the end",
            .page =
            \\<div t=a style="text-box-trim:trim-end"><span t=b>AA</span></div><div t=x>A</div>
            ,
            .in = "display:flow-root;line-height:30px",
            .browser = "a=0,0,400,20 | b=0,10,20,10 | x=0,20,400,30",
        },
        .{
            .what = "down to the baseline",
            .page =
            \\<div t=a style="text-box-trim:trim-both;text-box-edge:text alphabetic"><span t=b>AA</span></div><div t=x>A</div>
            ,
            .in = "display:flow-root;line-height:30px",
            .browser = "a=0,0,400,8 | b=0,0,20,10 | x=0,8,400,30",
        },
        .{
            .what = "two lines",
            .page =
            \\<div t=a style="text-box-trim:trim-both"><span t=b>AA<br>AA</span></div><div t=x>A</div>
            ,
            .in = "display:flow-root;line-height:30px",
            .browser = "a=0,0,400,40 | b=0,0,20,40 | x=0,40,400,30",
        },
        .{
            .what = "an own padding and a border are outside of that",
            .page =
            \\<div t=a style="text-box-trim:trim-both;padding:5px;border:2px solid"><span t=b>AA</span></div><div t=x>A</div>
            ,
            .in = "display:flow-root;line-height:30px",
            .browser = "a=0,0,400,24 | b=7,7,20,10 | x=0,24,400,30",
        },
        .{
            .what = "a height of its own",
            .page =
            \\<div t=a style="text-box-trim:trim-both;height:50px"><span t=b>AA</span></div><div t=x>A</div>
            ,
            .in = "display:flow-root;line-height:30px",
            .browser = "a=0,0,400,50 | b=0,0,20,10 | x=0,50,400,30",
        },
        .{
            .what = "nothing is in it",
            .page =
            \\<div t=a style="text-box-trim:trim-both"></div><div t=x>A</div>
            ,
            .in = "display:flow-root;line-height:30px",
            .browser = "a=0,0,400,0 | x=0,0,400,30",
        },
        // (Chrome and Firefox. Safari: a=0,0,400,4 | b=0,-3,20,10.)
        .{
            .what = "a line lower than its letters",
            .page =
            \\<div t=a style="text-box-trim:trim-both"><span t=b>AA</span></div><div t=x>A</div>
            ,
            .in = "display:flow-root;line-height:4px",
            .browser = "a=0,0,400,10 | b=0,0,20,10 | x=0,10,400,4",
        },
        // (Chrome and Firefox. Safari: a=0,0,400,4 | b=0,-3,20,10.)
        .{
            .what = "a line lower than its letters, down to the baseline",
            .page =
            \\<div t=a style="text-box-trim:trim-both;text-box-edge:text alphabetic"><span t=b>AA</span></div><div t=x>A</div>
            ,
            .in = "display:flow-root;line-height:4px",
            .browser = "a=0,0,400,8 | b=0,0,20,10 | x=0,8,400,4",
        },
        .{
            .what = "the first line is in the first child",
            .page =
            \\<div t=a style="text-box-trim:trim-start"><div t=b><span t=c>AA</span></div><div t=e><span t=f>AA</span></div></div><div t=x>A</div>
            ,
            .in = "display:flow-root;line-height:30px",
            .browser = "a=0,0,400,50 | b=0,0,400,20 | c=0,0,20,10 | e=0,20,400,30 | f=0,30,20,10 | x=0,50,400,30",
        },
        .{
            .what = "the last line is in the last child",
            .page =
            \\<div t=a style="text-box-trim:trim-end"><div t=b><span t=c>AA</span></div><div t=e><span t=f>AA</span></div></div><div t=x>A</div>
            ,
            .in = "display:flow-root;line-height:30px",
            .browser = "a=0,0,400,50 | b=0,0,400,30 | c=0,10,20,10 | e=0,30,400,20 | f=0,40,20,10 | x=0,50,400,30",
        },
        .{
            .what = "both, in one child of a child",
            .page =
            \\<div t=a style="text-box-trim:trim-both"><div t=b><div t=c><span t=e>AA</span></div></div></div><div t=x>A</div>
            ,
            .in = "display:flow-root;line-height:30px",
            .browser = "a=0,0,400,10 | b=0,0,400,10 | c=0,0,400,10 | e=0,0,20,10 | x=0,10,400,30",
        },
        // (Chrome and Firefox. Safari: a=0,0,400,11 | b=0,0,400,11 | c=0,1,20,10.)
        .{
            .what = "a padding above the line of the child",
            .page =
            \\<div t=a style="text-box-trim:trim-both"><div t=b style="padding-top:1px"><span t=c>AA</span></div></div><div t=x>A</div>
            ,
            .in = "display:flow-root;line-height:30px",
            .browser = "a=0,0,400,21 | b=0,0,400,21 | c=0,11,20,10 | x=0,21,400,30",
        },
        // (Chrome and Firefox. Safari: a=0,0,400,11 | b=0,0,400,11.)
        .{
            .what = "a border below the line of the child",
            .page =
            \\<div t=a style="text-box-trim:trim-both"><div t=b style="border-bottom:1px solid"><span t=c>AA</span></div></div><div t=x>A</div>
            ,
            .in = "display:flow-root;line-height:30px",
            .browser = "a=0,0,400,21 | b=0,0,400,21 | c=0,0,20,10 | x=0,21,400,30",
        },
        .{
            .what = "the child has another edge",
            .page =
            \\<div t=a style="text-box-trim:trim-both;text-box-edge:text"><div t=b style="text-box-edge:text alphabetic"><span t=c>AA</span></div></div><div t=x>A</div>
            ,
            .in = "display:flow-root;line-height:30px",
            .browser = "a=0,0,400,8 | b=0,0,400,8 | c=0,0,20,10 | x=0,8,400,30",
        },
        .{
            .what = "the child has larger letters",
            .page =
            \\<div t=a style="text-box-trim:trim-both;text-box-edge:text alphabetic"><div t=b style="font-size:20px"><span t=c>AA</span></div></div><div t=x>A</div>
            ,
            .in = "display:flow-root;line-height:30px",
            .browser = "a=0,0,400,16 | b=0,0,400,16 | c=0,0,40,20 | x=0,16,400,30",
        },
        .{
            .what = "the child has another line height",
            .page =
            \\<div t=a style="text-box-trim:trim-both"><div t=b style="line-height:50px"><span t=c>AA</span></div></div><div t=x>A</div>
            ,
            .in = "display:flow-root;line-height:30px",
            .browser = "a=0,0,400,10 | b=0,0,400,10 | c=0,0,20,10 | x=0,10,400,30",
        },
        // (Chrome and Firefox. Safari: e=0,10,400,20 | f=0,10,20,10.)
        .{
            .what = "parent and child ask for it",
            .page =
            \\<div t=a style="text-box-trim:trim-start"><div t=b style="text-box-trim:trim-both"><span t=c>AA</span></div><div t=e><span t=f>AA</span></div></div><div t=x>A</div>
            ,
            .in = "display:flow-root;line-height:30px",
            .browser = "a=0,0,400,40 | b=0,0,400,10 | c=0,0,20,10 | e=0,10,400,30 | f=0,20,20,10 | x=0,40,400,30",
        },
        .{
            .what = "the parent for the end, the child for the start",
            .page =
            \\<div t=a style="text-box-trim:trim-end"><div t=b style="text-box-trim:trim-start"><span t=c>AA</span></div></div><div t=x>A</div>
            ,
            .in = "display:flow-root;line-height:30px",
            .browser = "a=0,0,400,10 | b=0,0,400,10 | c=0,0,20,10 | x=0,10,400,30",
        },
        .{
            .what = "an empty child before the line",
            .page =
            \\<div t=a style="text-box-trim:trim-start"><div t=b></div><div t=c><span t=e>AA</span></div></div><div t=x>A</div>
            ,
            .in = "display:flow-root;line-height:30px",
            .browser = "a=0,0,400,30 | b=0,0,400,0 | c=0,0,400,30 | e=0,10,20,10 | x=0,30,400,30",
        },
        .{
            .what = "a child with a height and no line before it",
            .page =
            \\<div t=a style="text-box-trim:trim-start"><div t=b style="height:5px"></div><div t=c><span t=e>AA</span></div></div><div t=x>A</div>
            ,
            .in = "display:flow-root;line-height:30px",
            .browser = "a=0,0,400,35 | b=0,0,400,5 | c=0,5,400,30 | e=0,15,20,10 | x=0,35,400,30",
        },
        .{
            .what = "an empty child behind the line",
            .page =
            \\<div t=a style="text-box-trim:trim-end"><div t=c><span t=e>AA</span></div><div t=b></div></div><div t=x>A</div>
            ,
            .in = "display:flow-root;line-height:30px",
            .browser = "a=0,0,400,30 | c=0,0,400,30 | e=0,10,20,10 | b=0,30,400,0 | x=0,30,400,30",
        },
        .{
            .what = "a child with a height and no line behind it",
            .page =
            \\<div t=a style="text-box-trim:trim-end"><div t=c><span t=e>AA</span></div><div t=b style="height:5px"></div></div><div t=x>A</div>
            ,
            .in = "display:flow-root;line-height:30px",
            .browser = "a=0,0,400,35 | c=0,0,400,30 | e=0,10,20,10 | b=0,30,400,5 | x=0,35,400,30",
        },
        .{
            .what = "a float before the child",
            .page =
            \\<div t=a style="text-box-trim:trim-start"><div t=b style="float:left;width:20px;height:5px"></div><div t=c><span t=e>AA</span></div></div><div t=x>A</div>
            ,
            .in = "display:flow-root;line-height:30px",
            .browser = "a=0,0,400,20 | b=0,0,20,5 | c=0,0,400,20 | e=20,0,20,10 | x=0,20,400,30",
        },
        // (Chrome and Firefox. Safari: b=0,30,20,5.)
        .{
            .what = "a float behind the child",
            .page =
            \\<div t=a style="text-box-trim:trim-end"><div t=c><span t=e>AA</span></div><div t=b style="float:left;width:20px;height:5px"></div></div><div t=x>A</div>
            ,
            .in = "display:flow-root;line-height:30px",
            .browser = "a=0,0,400,20 | c=0,0,400,20 | e=0,10,20,10 | b=0,20,20,5 | x=0,20,400,30",
        },
        .{
            .what = "a positioned box before the child",
            .page =
            \\<div t=a style="text-box-trim:trim-start"><div t=b style="position:absolute;width:20px;height:5px"></div><div t=c><span t=e>AA</span></div></div><div t=x>A</div>
            ,
            .in = "display:flow-root;line-height:30px",
            .browser = "a=0,0,400,20 | b=0,0,20,5 | c=0,0,400,20 | e=0,0,20,10 | x=0,20,400,30",
        },
        // (Safari: "a floating box's outer top may not be higher than the top of its containing block", CSS 2 9.5.1 rule 4. Chrome and Firefox: b=0,-10,20,5.)
        .{
            .what = "a float in the first line",
            .page =
            \\<div t=a style="text-box-trim:trim-start"><div t=b style="float:left;width:20px;height:5px"></div><span t=e>AA</span></div><div t=x>A</div>
            ,
            .in = "display:flow-root;line-height:30px",
            .browser = "a=0,0,400,20 | b=0,0,20,5 | e=20,0,20,10 | x=0,20,400,30",
        },
        // (Safari. Chrome and Firefox: b=0,-10,20,5.)
        .{
            .what = "a float behind the first word",
            .page =
            \\<div t=a style="text-box-trim:trim-start"><span t=e>AA</span><div t=b style="float:left;width:20px;height:5px"></div><span t=f> AA</span></div><div t=x>A</div>
            ,
            .in = "display:flow-root;line-height:30px",
            .browser = "a=0,0,400,20 | e=20,0,20,10 | b=0,0,20,5 | f=40,0,30,10 | x=0,20,400,30",
        },
        // (Safari. Chrome and Firefox: b=0,-10,20,30 | c=0,0,20,10.)
        .{
            .what = "a float with a line of its own",
            .page =
            \\<div t=a style="text-box-trim:trim-both"><div t=b style="float:left"><span t=c>AA</span></div><span t=e>AA</span></div><div t=x>A</div>
            ,
            .in = "display:flow-root;line-height:30px",
            .browser = "a=0,0,400,10 | b=0,0,20,30 | c=0,10,20,10 | e=20,0,20,10 | x=0,10,400,30",
        },
        // (Chrome, and WPT css/css-inline/text-box-trim/new-fc-001.html. Firefox and Safari: a=0,0,400,30 | b=0,0,400,30 | c=0,10,20,10.)
        .{
            .what = "the child has a formatting context of its own",
            .page =
            \\<div t=a style="text-box-trim:trim-both"><div t=b style="display:flow-root"><span t=c>AA</span></div></div><div t=x>A</div>
            ,
            .in = "display:flow-root;line-height:30px",
            .browser = "a=0,0,400,10 | b=0,0,400,10 | c=0,0,20,10 | x=0,10,400,30",
        },
        // (Chrome and Firefox. Safari: a=0,0,400,30 | b=0,0,400,30 | c=0,10,20,10.)
        .{
            .what = "the child clips",
            .page =
            \\<div t=a style="text-box-trim:trim-both"><div t=b style="overflow:hidden"><span t=c>AA</span></div></div><div t=x>A</div>
            ,
            .in = "display:flow-root;line-height:30px",
            .browser = "a=0,0,400,10 | b=0,0,400,10 | c=0,0,20,10 | x=0,10,400,30",
        },
        // (Chrome and Safari. Firefox: a=0,0,400,10 | b=0,0,400,10 | c=0,0,20,10 | e=0,0,20,10.)
        .{
            .what = "the child is a flex container",
            .page =
            \\<div t=a style="text-box-trim:trim-both"><div t=b style="display:flex"><div t=c><span t=e>AA</span></div></div></div><div t=x>A</div>
            ,
            .in = "display:flow-root;line-height:30px",
            .browser = "a=0,0,400,30 | b=0,0,400,30 | c=0,0,20,30 | e=0,10,20,10 | x=0,30,400,30",
        },
        // (Chrome and Safari. Firefox: a=0,0,400,10 | b=0,0,400,10 | c=0,0,400,10 | e=0,0,20,10.)
        .{
            .what = "the child is a grid",
            .page =
            \\<div t=a style="text-box-trim:trim-both"><div t=b style="display:grid"><div t=c><span t=e>AA</span></div></div></div><div t=x>A</div>
            ,
            .in = "display:flow-root;line-height:30px",
            .browser = "a=0,0,400,30 | b=0,0,400,30 | c=0,0,400,30 | e=0,10,20,10 | x=0,30,400,30",
        },
        // (Chrome and Safari. Firefox: a=0,0,400,10 | b=0,0,20,10 | c=0,0,20,10 | e=0,0,20,10.)
        .{
            .what = "the child is a table",
            .page =
            \\<div t=a style="text-box-trim:trim-both"><table t=b style="border-spacing:0"><tbody><tr><td t=c style="padding:0"><span t=e>AA</span></td></tr></tbody></table></div><div t=x>A</div>
            ,
            .in = "display:flow-root;line-height:30px",
            .browser = "a=0,0,400,30 | b=0,0,20,30 | c=0,0,20,30 | e=0,10,20,10 | x=0,30,400,30",
        },
        .{
            .what = "it is a flex container itself",
            .page =
            \\<div t=a style="text-box-trim:trim-both;display:flex"><div t=c><span t=e>AA</span></div></div><div t=x>A</div>
            ,
            .in = "display:flow-root;line-height:30px",
            .browser = "a=0,0,400,30 | c=0,0,20,30 | e=0,10,20,10 | x=0,30,400,30",
        },
        .{
            .what = "it is a grid itself",
            .page =
            \\<div t=a style="text-box-trim:trim-both;display:grid"><div t=c><span t=e>AA</span></div></div><div t=x>A</div>
            ,
            .in = "display:flow-root;line-height:30px",
            .browser = "a=0,0,400,30 | c=0,0,400,30 | e=0,10,20,10 | x=0,30,400,30",
        },
        .{
            .what = "it is a flex item",
            .page =
            \\<div t=a style="display:flex;align-items:flex-start"><div t=b style="text-box-trim:trim-both"><span t=c>AA</span></div><div t=e><span t=f>AA</span></div></div><div t=x>A</div>
            ,
            .in = "display:flow-root;line-height:30px",
            .browser = "a=0,0,400,30 | b=0,0,20,10 | c=0,0,20,10 | e=20,0,20,30 | f=20,10,20,10 | x=0,30,400,30",
        },
        .{
            .what = "flex items on one baseline",
            .page =
            \\<div t=a style="display:flex;align-items:baseline"><div t=b style="text-box-trim:trim-both"><span t=c>AA</span></div><div t=e><span t=f>AA</span></div></div><div t=x>A</div>
            ,
            .in = "display:flow-root;line-height:30px",
            .browser = "a=0,0,400,30 | b=0,10,20,10 | c=0,10,20,10 | e=20,0,20,30 | f=20,10,20,10 | x=0,30,400,30",
        },
        .{
            .what = "it is a grid item",
            .page =
            \\<div t=a style="display:grid;align-items:start"><div t=b style="text-box-trim:trim-both"><span t=c>AA</span></div></div><div t=x>A</div>
            ,
            .in = "display:flow-root;line-height:30px",
            .browser = "a=0,0,400,10 | b=0,0,400,10 | c=0,0,20,10 | x=0,10,400,30",
        },
        // (Chrome and Safari. Firefox: a=0,0,20,30 | b=0,0,20,30 | c=0,10,20,10.)
        .{
            .what = "it is a cell",
            .page =
            \\<table t=a style="border-spacing:0"><tbody><tr><td t=b style="padding:0;text-box-trim:trim-both"><span t=c>AA</span></td></tr></tbody></table><div t=x>A</div>
            ,
            .in = "display:flow-root;line-height:30px",
            .browser = "a=0,0,20,10 | b=0,0,20,10 | c=0,0,20,10 | x=0,10,400,30",
        },
        .{
            .what = "it is an inline-block",
            .page =
            \\<div t=a><span t=b style="display:inline-block;text-box-trim:trim-both"><span t=c>AA</span></span><span t=e>AA</span></div><div t=x>A</div>
            ,
            .in = "display:flow-root;line-height:30px",
            .browser = "a=0,0,400,30 | b=0,10,20,10 | c=0,10,20,10 | e=20,10,20,10 | x=0,30,400,30",
        },
        .{
            .what = "it is a flow-root",
            .page =
            \\<div t=a style="text-box-trim:trim-both;display:flow-root"><div t=b><span t=c>AA</span></div></div><div t=x>A</div>
            ,
            .in = "display:flow-root;line-height:30px",
            .browser = "a=0,0,400,10 | b=0,0,400,10 | c=0,0,20,10 | x=0,10,400,30",
        },
        .{
            .what = "it scrolls",
            .page =
            \\<div t=a style="text-box-trim:trim-both;overflow:auto"><div t=b><span t=c>AA</span></div></div><div t=x>A</div>
            ,
            .in = "display:flow-root;line-height:30px",
            .browser = "a=0,0,400,10 | b=0,0,400,10 | c=0,0,20,10 | x=0,10,400,30",
        },
        .{
            .what = "it floats",
            .page =
            \\<div t=a style="text-box-trim:trim-both;float:left"><span t=c>AA</span></div><div t=x>A</div>
            ,
            .in = "display:flow-root;line-height:30px",
            .browser = "a=0,0,20,10 | c=0,0,20,10 | x=0,0,400,30",
        },
        .{
            .what = "it is positioned",
            .page =
            \\<div t=a style="text-box-trim:trim-both;position:absolute"><span t=c>AA</span></div><div t=x>A</div>
            ,
            .in = "display:flow-root;line-height:30px",
            .browser = "a=0,0,20,10 | c=0,0,20,10 | x=0,0,400,30",
        },
        .{
            .what = "an inline-block in the line is its own",
            .page =
            \\<div t=a style="text-box-trim:trim-both"><span t=b style="display:inline-block"><span t=c>AA</span></span></div><div t=x>A</div>
            ,
            .in = "display:flow-root;line-height:30px",
            .browser = "a=0,0,400,10 | b=0,-10,20,30 | c=0,0,20,10 | x=0,10,400,30",
        },
        .{
            .what = "a high picture on the line",
            .page =
            \\<div t=a style="text-box-trim:trim-both"><span t=b>AA</span><span t=p style="display:inline-block;width:20px;height:40px"></span></div><div t=x>A</div>
            ,
            .in = "display:flow-root;line-height:30px",
            .browser = "a=0,0,400,10 | b=0,0,20,10 | p=20,-32,20,40 | x=0,10,400,30",
        },
        .{
            .what = "a low picture on the line",
            .page =
            \\<div t=a style="text-box-trim:trim-both"><span t=b>AA</span><span t=p style="display:inline-block;width:20px;height:5px"></span></div><div t=x>A</div>
            ,
            .in = "display:flow-root;line-height:30px",
            .browser = "a=0,0,400,10 | b=0,0,20,10 | p=20,3,20,5 | x=0,10,400,30",
        },
        .{
            .what = "larger letters on the line",
            .page =
            \\<div t=a style="text-box-trim:trim-both"><span t=b>AA</span><span t=c style="font-size:20px">AA</span></div><div t=x>A</div>
            ,
            .in = "display:flow-root;line-height:30px",
            .browser = "a=0,0,400,10 | b=0,0,20,10 | c=20,-8,40,20 | x=0,10,400,30",
        },
        .{
            .what = "a line height on the line",
            .page =
            \\<div t=a style="text-box-trim:trim-both"><span t=b>AA</span><span t=c style="line-height:60px">AA</span></div><div t=x>A</div>
            ,
            .in = "display:flow-root;line-height:30px",
            .browser = "a=0,0,400,10 | b=0,0,20,10 | c=20,0,20,10 | x=0,10,400,30",
        },
        // (Chrome and Firefox. Safari: p=20,0,20,50.)
        .{
            .what = "a high picture at the top of the line",
            .page =
            \\<div t=a style="text-box-trim:trim-both"><span t=b>AA</span><span t=p style="display:inline-block;width:20px;height:50px;vertical-align:top"></span></div><div t=x>A</div>
            ,
            .in = "display:flow-root;line-height:30px",
            .browser = "a=0,0,400,10 | b=0,0,20,10 | p=20,-10,20,50 | x=0,10,400,30",
        },
        .{
            .what = "a high picture at the bottom of the line",
            .page =
            \\<div t=a style="text-box-trim:trim-both"><span t=b>AA</span><span t=p style="display:inline-block;width:20px;height:50px;vertical-align:bottom"></span></div><div t=x>A</div>
            ,
            .in = "display:flow-root;line-height:30px",
            .browser = "a=0,0,400,10 | b=0,0,20,10 | p=20,-30,20,50 | x=0,10,400,30",
        },
        // (Chrome and Firefox. Safari: p=20,0,20,5.)
        .{
            .what = "a low picture at the top of the line",
            .page =
            \\<div t=a style="text-box-trim:trim-both"><span t=b>AA</span><span t=p style="display:inline-block;width:20px;height:5px;vertical-align:top"></span></div><div t=x>A</div>
            ,
            .in = "display:flow-root;line-height:30px",
            .browser = "a=0,0,400,10 | b=0,0,20,10 | p=20,-10,20,5 | x=0,10,400,30",
        },
        .{
            .what = "a low picture at the bottom of the line",
            .page =
            \\<div t=a style="text-box-trim:trim-both"><span t=b>AA</span><span t=p style="display:inline-block;width:20px;height:5px;vertical-align:bottom"></span></div><div t=x>A</div>
            ,
            .in = "display:flow-root;line-height:30px",
            .browser = "a=0,0,400,10 | b=0,0,20,10 | p=20,15,20,5 | x=0,10,400,30",
        },
        .{
            .what = "a line break at the end",
            .page =
            \\<div t=a style="text-box-trim:trim-both"><span t=b>AA<br></span></div><div t=x>A</div>
            ,
            .in = "display:flow-root;line-height:30px",
            .browser = "a=0,0,400,10 | b=0,0,20,10 | x=0,10,400,30",
        },
        .{
            .what = "an empty line at the end",
            .page =
            \\<div t=a style="text-box-trim:trim-both"><span t=b>AA<br><br></span></div><div t=x>A</div>
            ,
            .in = "display:flow-root;line-height:30px",
            .browser = "a=0,0,400,40 | b=0,0,20,40 | x=0,40,400,30",
        },
        .{
            .what = "an empty box at the end",
            .page =
            \\<div t=a style="text-box-trim:trim-both"><span t=b>AA</span><br><span t=c></span></div><div t=x>A</div>
            ,
            .in = "display:flow-root;line-height:30px",
            .browser = "a=0,0,400,10 | b=0,0,20,10 | c=0,10,0,0 | x=0,10,400,30",
        },
        .{
            .what = "an inline box",
            .page =
            \\<div t=a><span t=b style="text-box-trim:trim-both">AA</span></div><div t=x>A</div>
            ,
            .in = "display:flow-root;line-height:30px",
            .browser = "a=0,0,400,30 | b=0,10,20,10 | x=0,30,400,30",
        },
        .{
            .what = "an inline box, down to the baseline",
            .page =
            \\<div t=a><span t=b style="text-box-trim:trim-both;text-box-edge:text alphabetic">AA</span></div><div t=x>A</div>
            ,
            .in = "display:flow-root;line-height:30px",
            .browser = "a=0,0,400,30 | b=0,10,20,8 | x=0,30,400,30",
        },
        .{
            .what = "an inline box at the start",
            .page =
            \\<div t=a><span t=b style="text-box-trim:trim-start;text-box-edge:text alphabetic">AA</span></div><div t=x>A</div>
            ,
            .in = "display:flow-root;line-height:30px",
            .browser = "a=0,0,400,30 | b=0,10,20,10 | x=0,30,400,30",
        },
        .{
            .what = "an inline box at the end with a border and a padding",
            .page =
            \\<div t=a><span t=b style="text-box-trim:trim-end;text-box-edge:text alphabetic;border:1px solid;padding:3px">AA</span></div><div t=x>A</div>
            ,
            .in = "display:flow-root;line-height:30px",
            .browser = "a=0,0,400,30 | b=0,6,28,16 | x=0,30,400,30",
        },
        .{
            .what = "an inline box in one",
            .page =
            \\<div t=a><span t=b style="text-box-trim:trim-both;text-box-edge:text alphabetic">AA<span t=c>AA</span></span></div><div t=x>A</div>
            ,
            .in = "display:flow-root;line-height:30px",
            .browser = "a=0,0,400,30 | b=0,10,40,8 | c=20,10,20,10 | x=0,30,400,30",
        },
        // (Chrome and Firefox. Safari: p=20,8,10,10.)
        .{
            .what = "an inline box and what stands below its letters",
            .page =
            \\<div t=a><span t=b style="text-box-trim:trim-both;text-box-edge:text alphabetic">AA<span t=p style="display:inline-block;width:10px;height:10px;vertical-align:text-bottom"></span></span></div><div t=x>A</div>
            ,
            .in = "display:flow-root;line-height:30px",
            .browser = "a=0,0,400,30 | b=0,10,30,8 | p=20,10,10,10 | x=0,30,400,30",
        },
        .{
            .what = "a block in an inline box at the start",
            .page =
            \\<div t=a style="text-box-trim:trim-start"><span t=b><div t=c><span t=e>AA</span></div>AA</span></div><div t=x>A</div>
            ,
            .in = "display:flow-root;line-height:30px",
            .browser = "a=0,0,400,50 | b=0,0,400,40 | c=0,0,400,20 | e=0,0,20,10 | x=0,50,400,30",
        },
        .{
            .what = "a block in an inline box at the end",
            .page =
            \\<div t=a style="text-box-trim:trim-end"><span t=b>AA<div t=c><span t=e>AA</span></div></span></div><div t=x>A</div>
            ,
            .in = "display:flow-root;line-height:30px",
            .browser = "a=0,0,400,50 | b=0,10,400,40 | c=0,30,400,20 | e=0,40,20,10 | x=0,50,400,30",
        },
        .{
            .what = "a block in an inline box behind the first line",
            .page =
            \\<div t=a style="text-box-trim:trim-start"><span t=b>AA<div t=c><span t=e>AA</span></div></span></div><div t=x>A</div>
            ,
            .in = "display:flow-root;line-height:30px",
            .browser = "a=0,0,400,50 | b=0,0,400,50 | c=0,20,400,30 | e=0,30,20,10 | x=0,50,400,30",
        },
        .{
            .what = "text before a block and behind it",
            .page =
            \\<div t=a style="text-box-trim:trim-both"><span t=b>AA</span><div t=c><span t=e>AA</span></div><span t=f>AA</span></div><div t=x>A</div>
            ,
            .in = "display:flow-root;line-height:30px",
            .browser = "a=0,0,400,70 | b=0,0,20,10 | c=0,20,400,30 | e=0,30,20,10 | f=0,60,20,10 | x=0,70,400,30",
        },
        .{
            .what = "a margin of the child",
            .page =
            \\<div t=a style="text-box-trim:trim-start"><div t=b style="margin-top:7px"><span t=c>AA</span></div></div><div t=x>A</div>
            ,
            .in = "display:flow-root;line-height:30px",
            .browser = "a=0,7,400,20 | b=0,7,400,20 | c=0,7,20,10 | x=0,27,400,30",
        },
        .{
            .what = "a margin of the last child",
            .page =
            \\<div t=a style="text-box-trim:trim-end"><div t=b style="margin-bottom:7px"><span t=c>AA</span></div></div><div t=x>A</div>
            ,
            .in = "display:flow-root;line-height:30px",
            .browser = "a=0,0,400,20 | b=0,0,400,20 | c=0,10,20,10 | x=0,27,400,30",
        },
        .{
            .what = "margins on both sides, and the line is between them",
            .page =
            \\<div t=a style="margin:3px 0;text-box-trim:trim-both"><div t=b style="margin:7px 0"><span t=c>AA</span></div></div><div t=x>A</div>
            ,
            .in = "display:flow-root;line-height:30px",
            .browser = "a=0,7,400,10 | b=0,7,400,10 | c=0,7,20,10 | x=0,24,400,30",
        },
        // (Firefox: "the first (or last) formatted lines of every column". Chrome and Safari: a=0,0,400,50.)
        .{
            .what = "two columns",
            .page =
            \\<div t=a style="text-box-trim:trim-both;columns:2;column-gap:0"><span t=b>AA<br>AA<br>AA<br>AA</span></div><div t=x>A</div>
            ,
            .in = "display:flow-root;line-height:30px",
            .browser = "a=0,0,400,40 | b=0,0,220,40 | x=0,40,400,30",
        },
        // (Firefox and Safari. Chrome: a=0,0,400,50 | b=0,0,400,50 | c=0,0,220,50.)
        .{
            .what = "two columns in it",
            .page =
            \\<div t=a style="text-box-trim:trim-both"><div t=b style="columns:2;column-gap:0"><span t=c>AA<br>AA<br>AA<br>AA</span></div></div><div t=x>A</div>
            ,
            .in = "display:flow-root;line-height:30px",
            .browser = "a=0,0,400,60 | b=0,0,400,60 | c=0,10,220,40 | x=0,60,400,30",
        },
        // (Firefox. Chrome: a=0,0,400,55. Safari: a=0,0,400,60.)
        .{
            .what = "two columns, of which the end is trimmed",
            .page =
            \\<div t=a style="text-box-trim:trim-end;columns:2;column-gap:0"><span t=b>AA<br>AA<br>AA<br>AA</span></div><div t=x>A</div>
            ,
            .in = "display:flow-root;line-height:30px",
            .browser = "a=0,0,400,50 | b=0,10,220,40 | x=0,50,400,30",
        },
        // (Chrome and Firefox. Safari: b=0,0,220,50.)
        .{
            .what = "two columns of a height",
            .page =
            \\<div t=a style="text-box-trim:trim-both;columns:2;column-gap:0;column-fill:auto;height:50px"><span t=b>AA<br>AA<br>AA<br>AA</span></div><div t=x>A</div>
            ,
            .in = "display:flow-root;line-height:30px",
            .browser = "a=0,0,400,50 | b=0,0,220,40 | x=0,50,400,30",
        },
        .{
            .what = "it is in a column",
            .page =
            \\<div t=a style="columns:2;column-gap:0"><div t=b style="text-box-trim:trim-both"><span t=c>AA<br>AA<br>AA<br>AA</span></div></div><div t=x>A</div>
            ,
            .in = "display:flow-root;line-height:30px",
            .browser = "a=0,0,400,50 | b=0,0,400,50 | c=0,0,220,50 | x=0,50,400,30",
        },
        .{
            .what = "from right to left",
            .page =
            \\<div t=a style="text-box-trim:trim-both"><span t=b>AA</span></div><div t=x>A</div>
            ,
            .in = "direction:rtl;display:flow-root;line-height:30px",
            .browser = "a=0,0,400,10 | b=380,0,20,10 | x=0,10,400,30",
        },
        .{
            .what = "both sides of a line",
            .page =
            \\<div t=a style="text-box-trim:trim-both"><span t=b>AA</span></div><div t=x>A</div>
            ,
            .in = "display:flow-root;line-height:30px",
            .quirks = true,
            .browser = "a=0,0,400,10 | b=0,0,20,10 | x=0,10,400,30",
        },
        // (Chrome and Firefox. Safari: a=0,0,400,5 | b=0,0,10,5.)
        .{
            .what = "letters in a smaller box",
            .page =
            \\<div t=a style="text-box-trim:trim-both"><span t=b style="font-size:5px;line-height:1">AA</span></div><div t=x>A</div>
            ,
            .in = "display:flow-root;line-height:30px",
            .quirks = true,
            .browser = "a=0,0,400,10 | b=0,4,10.016,5 | x=0,10,400,30",
        },
        // (Chrome and Firefox. Safari: a=0,0,400,8.)
        .{
            .what = "a picture alone",
            .page =
            \\<div t=a style="text-box-trim:trim-both"><span t=p style="display:inline-block;width:20px;height:20px"></span></div><div t=x>A</div>
            ,
            .in = "display:flow-root;line-height:30px",
            .quirks = true,
            .browser = "a=0,0,400,10 | p=0,-12,20,20 | x=0,10,400,30",
        },
        .{
            .what = "a picture alone, down to the baseline",
            .page =
            \\<div t=a style="text-box-trim:trim-both;text-box-edge:text alphabetic"><span t=p style="display:inline-block;width:20px;height:20px"></span></div><div t=x>A</div>
            ,
            .in = "display:flow-root;line-height:30px",
            .quirks = true,
            .browser = "a=0,0,400,8 | p=0,-12,20,20 | x=0,8,400,30",
        },
        // (Chrome and Firefox. Safari: a=0,0,400,3 | p=0,0,20,3.)
        .{
            .what = "a picture lower than the letters",
            .page =
            \\<div t=a style="text-box-trim:trim-both"><span t=p style="display:inline-block;width:20px;height:3px"></span></div><div t=x>A</div>
            ,
            .in = "display:flow-root;line-height:30px",
            .quirks = true,
            .browser = "a=0,0,400,10 | p=0,5,20,3 | x=0,10,400,30",
        },
    });
}

test "a box whose lines go down has them trimmed as any other, and nothing of them for a box around it whose lines lie across (CSS Inline 3 6.2)" {
    // (Ahem at 10 px in lines of 20: its letters go 8 px above the baseline and 2 below it, and their middle, by which such a line goes, is 3 above it.)
    try test_page.expectBrowser(&.{
        // (The tops of its letters, 5 px from the middle of the line, are at the side where the block ends, and their baseline, 3 px from it, is where it begins.)
        .{ .what = "the end of lines that go to the right", .page = "<div t=a style=\"writing-mode:vertical-lr;height:50px;line-height:20px;text-box-trim:trim-end;text-box-edge:cap alphabetic\">AA</div>", .browser = "a=0,0,15,50" },
        .{ .what = "their start", .page = "<div t=a style=\"writing-mode:vertical-lr;height:50px;line-height:20px;text-box-trim:trim-start;text-box-edge:cap alphabetic\">AA</div>", .browser = "a=0,0,13,50" },
        // (Chrome 160 makes b 10 px high.)
        .{ .what = "nor of lines that lie across", .page = "<div t=a style=\"writing-mode:vertical-lr;height:50px;width:fit-content;line-height:20px;text-box-trim:trim-both\"><div t=b style=\"writing-mode:horizontal-tb\">AA</div></div>", .browser = "a=0,0,20,50 | b=0,0,20,20" },
    });
}
