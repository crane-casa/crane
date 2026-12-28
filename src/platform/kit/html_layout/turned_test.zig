//! Boxes whose lines do not run as those around them (turn.zig, turned.zig), as Web Platform Tests have them: each page is the one that the case names.

const test_page = @import("test_page.zig");

test "a table whose lines go down is as high as its columns need, a cell's lines are no longer than its largest height, and a scroller whose lines go down has no baseline for those across (GitHub #1431)" {
    try test_page.expectBrowser(&.{
        // row-progression-slr-023 and table-column-order-slr-007 of css-writing-modes: 60, 40 and 40 px of letters in 100 px.
        .{ .what = "a height less than the columns need", .page = "<table t=t style=\"border-spacing:0;border:20px solid blue;height:140px;writing-mode:sideways-lr;font-size:20px;line-height:20px\"><tbody><tr><td t=a style=\"padding:0\">AAA x x</td><td t=b style=\"padding:0\">BB C D EE</td><td t=c style=\"padding:0\">FF x G JJ</td></tr></tbody></table>", .browser = "t=0,0,120,180 | a=20,100,80,60 | b=20,60,80,40 | c=20,20,80,40" },
        // table-cell-002.
        .{ .what = "a largest height of a cell", .page = "<table style=\"border-spacing:0\"><tbody><tr><td t=a style=\"padding:0;max-height:100px;font-size:50px;line-height:50px;writing-mode:vertical-rl\">xx xx</td></tr></tbody></table>", .browser = "a=0,0,100,100" },
        // baseline-with-orthogonal-flow-001: both stand by the line of their own letters.
        .{ .what = "a scroller of other lines at the end", .page = "aaa <div t=b style=\"display:inline-block\">bbb<div style=\"writing-mode:vertical-rl\">vvv</div></div> <div t=c style=\"display:inline-block\">ccc<div style=\"writing-mode:vertical-rl;overflow:hidden\">ooo</div></div>", .browser = "b=40,0,30,40 | c=80,0,30,40" },
    });
}

test "a table whose lines go down is no smaller than its columns and its rows need, whatever its insets, its sizes or its container say (WPT css-tables/absolute-tables-002, -005, css-align/abspos/table-align-self-stretch; GitHub #1431)" {
    try test_page.expectBrowser(&.{
        .{ .what = "002 cb 0 table 1", .in = "position:relative;height:200px;width:200px;", .page = "<table t=t style=\"position:absolute;width:50px;right:0px;writing-mode:vertical-lr\"><tbody><tr><td style=\"border:1px solid green;padding:1px;width:100px\"><div style=\"width:200px\"></div></td></tr></tbody></table>", .browser = "t=-8,0,208,8" },
        .{ .what = "stretch cont 0 item 0 big 0", .in = "position:relative;margin:20px;border:4px solid black;width:40px;height:40px;writing-mode:horizontal-tb;", .page = "<div t=t style=\"position:absolute;top:5px;right:5px;bottom:5px;left:5px;align-self:stretch;display:table;writing-mode:horizontal-tb\"><div style=\"width:10px;height:20px\"></div></div>", .browser = "t=9,9,10,30" },
        .{ .what = "stretch cont 0 item 0 big 1", .in = "position:relative;margin:20px;border:4px solid black;width:40px;height:40px;writing-mode:horizontal-tb;", .page = "<div t=t style=\"position:absolute;top:5px;right:5px;bottom:5px;left:5px;align-self:stretch;display:table;writing-mode:horizontal-tb\"><div style=\"width:50px;height:60px\"></div></div>", .browser = "t=9,4,50,60" },
        .{ .what = "stretch cont 0 item 1 big 0", .in = "position:relative;margin:20px;border:4px solid black;width:40px;height:40px;writing-mode:horizontal-tb;", .page = "<div t=t style=\"position:absolute;top:5px;right:5px;bottom:5px;left:5px;align-self:stretch;display:table;writing-mode:vertical-rl\"><div style=\"width:10px;height:20px\"></div></div>", .browser = "t=9,9,10,30" },
        .{ .what = "stretch cont 0 item 1 big 1", .in = "position:relative;margin:20px;border:4px solid black;width:40px;height:40px;writing-mode:horizontal-tb;", .page = "<div t=t style=\"position:absolute;top:5px;right:5px;bottom:5px;left:5px;align-self:stretch;display:table;writing-mode:vertical-rl\"><div style=\"width:50px;height:60px\"></div></div>", .browser = "t=9,4,50,60" },
        .{ .what = "stretch cont 1 item 0 big 0", .in = "position:relative;margin:20px;border:4px solid black;width:40px;height:40px;writing-mode:vertical-rl;", .page = "<div t=t style=\"position:absolute;top:5px;right:5px;bottom:5px;left:5px;align-self:stretch;display:table;writing-mode:horizontal-tb\"><div style=\"width:10px;height:20px\"></div></div>", .browser = "t=9,9,30,20" },
        .{ .what = "stretch cont 1 item 0 big 1", .in = "position:relative;margin:20px;border:4px solid black;width:40px;height:40px;writing-mode:vertical-rl;", .page = "<div t=t style=\"position:absolute;top:5px;right:5px;bottom:5px;left:5px;align-self:stretch;display:table;writing-mode:horizontal-tb\"><div style=\"width:50px;height:60px\"></div></div>", .browser = "t=-6,9,50,60" },
        .{ .what = "stretch cont 1 item 1 big 0", .in = "position:relative;margin:20px;border:4px solid black;width:40px;height:40px;writing-mode:vertical-rl;", .page = "<div t=t style=\"position:absolute;top:5px;right:5px;bottom:5px;left:5px;align-self:stretch;display:table;writing-mode:vertical-rl\"><div style=\"width:10px;height:20px\"></div></div>", .browser = "t=9,9,30,20" },
        .{ .what = "stretch cont 1 item 1 big 1", .in = "position:relative;margin:20px;border:4px solid black;width:40px;height:40px;writing-mode:vertical-rl;", .page = "<div t=t style=\"position:absolute;top:5px;right:5px;bottom:5px;left:5px;align-self:stretch;display:table;writing-mode:vertical-rl\"><div style=\"width:50px;height:60px\"></div></div>", .browser = "t=-6,9,50,60" },
        .{ .what = "005 cb 0 table 1", .in = "position:relative;height:200px;width:200px;", .page = "<table t=t style=\"position:absolute;height:50px;right:0px;writing-mode:vertical-lr\"><tbody><tr><td style=\"border:1px solid green;padding:1px;height:100px\"><div style=\"height:20px\"></div></td></tr></tbody></table>", .browser = "t=192,0,8,50" },
        .{ .what = "005 cb 1 table 1", .in = "position:relative;height:200px;width:200px;writing-mode:vertical-lr", .page = "<table t=t style=\"position:absolute;height:50px;right:0px;writing-mode:vertical-lr\"><tbody><tr><td style=\"border:1px solid green;padding:1px;height:100px\"><div style=\"height:20px\"></div></td></tr></tbody></table>", .browser = "t=192,0,8,50" },
    });
}

test "an item whose lines go down is as high as these want to be, at the least and at the most, in a column and in the rows of a grid (WPT css-flexbox/flex-basis-intrinsics-001, css-grid/alignment/grid-content-alignment-second-pass-001; GitHub #1431)" {
    try test_page.expectBrowser(&.{
        .{ .what = "basis column ortho min-content", .page = "<div style=\"display:flex;width:75px;height:75px;flex-flow:column\"><div t=t style=\"flex-shrink:0;min-width:0px;min-height:0px;writing-mode:vertical-rl;flex-basis:min-content\"><div style=\"float:left;width:50px;height:50px\"></div><div style=\"float:left;width:50px;height:50px\"></div></div></div>", .browser = "t=0,0,75,50" },
        .{ .what = "basis column ortho max-content", .page = "<div style=\"display:flex;width:75px;height:75px;flex-flow:column\"><div t=t style=\"flex-shrink:0;min-width:0px;min-height:0px;writing-mode:vertical-rl;flex-basis:max-content\"><div style=\"float:left;width:50px;height:50px\"></div><div style=\"float:left;width:50px;height:50px\"></div></div></div>", .browser = "t=0,0,75,100" },
        .{ .what = "basis column ortho fit-content", .page = "<div style=\"display:flex;width:75px;height:75px;flex-flow:column\"><div t=t style=\"flex-shrink:0;min-width:0px;min-height:0px;writing-mode:vertical-rl;flex-basis:fit-content\"><div style=\"float:left;width:50px;height:50px\"></div><div style=\"float:left;width:50px;height:50px\"></div></div></div>", .browser = "t=0,0,75,75" },
        .{ .what = "grid normal", .page = "<div style=\"display:grid;width:100px;height:50px;font-size:25px;line-height:25px;\"><div t=t style=\"grid-row:1;grid-column:1;writing-mode:vertical-lr\">XX X</div></div>", .browser = "t=0,0,100,50" },
        .{ .what = "grid stretch", .page = "<div style=\"display:grid;width:100px;height:50px;font-size:25px;line-height:25px;align-content:stretch;justify-content:stretch\"><div t=t style=\"grid-row:1;grid-column:1;writing-mode:vertical-lr\">XX X</div></div>", .browser = "t=0,0,100,50" },
        .{ .what = "grid start", .page = "<div style=\"display:grid;width:100px;height:50px;font-size:25px;line-height:25px;align-content:start;justify-content:start\"><div t=t style=\"grid-row:1;grid-column:1;writing-mode:vertical-lr\">XX X</div></div>", .browser = "t=0,0,50,50" },
        .{ .what = "grid center", .page = "<div style=\"display:grid;width:100px;height:50px;font-size:25px;line-height:25px;align-content:center;justify-content:center\"><div t=t style=\"grid-row:1;grid-column:1;writing-mode:vertical-lr\">XX X</div></div>", .browser = "t=25,0,50,50" },
        .{ .what = "grid end", .page = "<div style=\"display:grid;width:100px;height:50px;font-size:25px;line-height:25px;align-content:end;justify-content:end\"><div t=t style=\"grid-row:1;grid-column:1;writing-mode:vertical-lr\">XX X</div></div>", .browser = "t=50,0,50,50" },
        .{ .what = "grid space-between", .page = "<div style=\"display:grid;width:100px;height:50px;font-size:25px;line-height:25px;align-content:space-between;justify-content:space-between\"><div t=t style=\"grid-row:1;grid-column:1;writing-mode:vertical-lr\">XX X</div><div t=u style=\"grid-row:1;grid-column:2\">X</div></div>", .browser = "t=0,0,50,50 | u=75,0,25,50" },
        .{ .what = "grid space-evenly", .page = "<div style=\"display:grid;width:105px;height:50px;font-size:25px;line-height:25px;align-content:space-evenly;justify-content:space-evenly\"><div t=t style=\"grid-row:1;grid-column:1;writing-mode:vertical-lr\">XX X</div><div t=u style=\"grid-row:1;grid-column:2\">X</div></div>", .browser = "t=10,0,50,50 | u=70,0,25,50" },
        .{ .what = "grid space-around", .page = "<div style=\"display:grid;width:115px;height:50px;font-size:25px;line-height:25px;align-content:space-around;justify-content:space-around\"><div t=t style=\"grid-row:1;grid-column:1;writing-mode:vertical-lr\">XX X</div><div t=u style=\"grid-row:1;grid-column:2\">X</div></div>", .browser = "t=10,0,50,50 | u=80,0,25,50" },
    });
}

test "a list box whose lines go down has its options beside one another, as many as it shows, and is as high as they are long (HTML 15.5.16; GitHub #1431)" {
    try test_page.expectBrowser(&.{
        // Letters of 10 px, a row of 12 with a px under it, 2 px beside each; the room of a scrollbar is 15, and the border 1.
        .{ .what = "across", .page = "<select t=s size=2><option t=a>XX</option><option t=b>XXX</option><option t=c>X</option></select>", .browser = "s=0,0,51,28 | a=1,1,49,13 | b=1,14,49,13 | c=1,27,49,13" },
        .{ .what = "down, from the right", .page = "<select t=s size=2 style=\"writing-mode:vertical-rl\"><option t=a>XX</option><option t=b>XXX</option><option t=c>X</option></select>", .browser = "s=0,0,28,51 | a=14,1,13,49 | b=1,1,13,49 | c=-12,1,13,49" },
        .{ .what = "down, from the left", .page = "<select t=s size=2 style=\"writing-mode:vertical-lr\"><option t=a>XX</option><option t=b>XXX</option><option t=c>X</option></select>", .browser = "s=0,0,28,51 | a=1,1,13,49 | b=14,1,13,49 | c=27,1,13,49" },
    });
}

test "a combined text is one letter of a line, whatever is in it (WPT css-writing-modes/text-combine-upright-layout-rules-001, -break-inside-001, -line-breaking-rules-001, tcy-white-space-processing-003; GitHub #1431)" {
    try test_page.expectBrowser(&.{
        .{ .what = "five letters among others", .page = "<div t=d style=\"writing-mode:vertical-rl;font-size:50px;line-height:50px;margin:10px\">AAA<br>A<span style=\"text-combine-upright:all\">12345</span><span t=i>A</span><br>AAA</div>", .browser = "d=10,0,150,150 | i=60,100,50,50" },
        .{ .what = "a space in it ends no line", .page = "<div t=d style=\"writing-mode:vertical-rl;font-size:10px;line-height:10px;height:30px\">XXXXX<span style=\"text-combine-upright:all\">X X</span><span t=i>XXXXX</span></div>", .browser = "d=0,0,10,30 | i=0,60,10,50" },
        .{ .what = "a space alone", .page = "<div style=\"writing-mode:vertical-rl;font-size:10px;line-height:10px\"><b t=b style=\"display:inline-block\">XXX<span style=\"text-combine-upright:all\"> </span>XX<span style=\"text-combine-upright:all\"> </span></b></div>", .browser = "b=0,0,10,70" },
        .{ .what = "a bracket before it goes with it", .page = "<div style=\"writing-mode:vertical-rl;font-size:10px;line-height:10px;height:20px\">\u{3042}<span t=a>\u{300C}</span><span t=b style=\"text-combine-upright:all\">12</span></div>", .browser = "a=0,0,10,10 | b=0,10,10,10" },
        .{ .what = "a line ends before it and behind it where it would among its letters", .page = "<div style=\"writing-mode:vertical-rl;font-size:10px;line-height:10px;height:10px\"><span t=a>\u{3042}</span><span t=b style=\"text-combine-upright:all\">12</span><span t=c>\u{3042}</span></div>", .browser = "a=20,0,10,10 | b=10,0,10,10 | c=0,0,10,10" },
    });
}

test "lines that go down are trimmed on the side that they come from and on the one that they go to, by the edges of their letters there (CSS Inline 3 6.2; GitHub #1431)" {
    // Letters of 20 px on lines of 60, 16 px over their baseline and 4 under it. Lines that go down go by the middle of that; what is over a letter is to the right, and in `vertical-lr` the lines come from the left.
    try test_page.expectBrowser(&.{
        .{ .what = "from the right, both, text", .page = "<div t=a style=\"display:inline-block;writing-mode:vertical-rl;font-size:20px;line-height:60px;text-box-trim:trim-both;text-box-edge:text\">X<br>X</div>", .browser = "a=0,0,80,20" },
        .{ .what = "from the right, both, cap alphabetic", .page = "<div t=a style=\"display:inline-block;writing-mode:vertical-rl;font-size:20px;line-height:60px;text-box-trim:trim-both;text-box-edge:cap alphabetic\">X<br><span t=b>X</span></div>", .browser = "a=0,0,76,20 | b=-4,0,20,20" },
        .{ .what = "from the left, the first side, cap alphabetic", .page = "<div t=a style=\"display:inline-block;writing-mode:vertical-lr;font-size:20px;line-height:60px;text-box-trim:trim-start;text-box-edge:cap alphabetic\"><span t=b>X</span><br>X</div>", .browser = "a=0,0,96,20 | b=-4,0,20,20" },
        .{ .what = "from the left, the last side, cap alphabetic", .page = "<div t=a style=\"display:inline-block;writing-mode:vertical-lr;font-size:20px;line-height:60px;text-box-trim:trim-end;text-box-edge:cap alphabetic\"><span t=b>X</span><br>X</div>", .browser = "a=0,0,100,20 | b=20,0,20,20" },
    });
}

test "an item of a grid whose lines go down is as wide as its ratio makes of a height that is a part of its row, however it stands across (WPT css-grid/alignment/grid-item-aspect-ratio-justify-self-001; GitHub #1431)" {
    try test_page.expectBrowser(&.{
        .{ .what = "start", .page = "<div style=\"display:inline-grid;width:24px;height:32px\"><div t=t style=\"height:100%;aspect-ratio:1/2;writing-mode:vertical-rl;justify-self:start\"></div></div>", .browser = "t=0,0,16,32" },
        .{ .what = "end", .page = "<div style=\"display:inline-grid;width:24px;height:32px\"><div t=t style=\"height:100%;aspect-ratio:1/2;writing-mode:vertical-rl;justify-self:end\"></div></div>", .browser = "t=8,0,16,32" },
        .{ .what = "normal", .page = "<div style=\"display:inline-grid;width:24px;height:32px\"><div t=t style=\"height:100%;aspect-ratio:1/2;writing-mode:vertical-rl\"></div></div>", .browser = "t=0,0,24,48" },
        .{ .what = "stretch", .page = "<div style=\"display:inline-grid;width:24px;height:32px\"><div t=t style=\"height:100%;aspect-ratio:1/2;writing-mode:vertical-rl;justify-self:stretch\"></div></div>", .browser = "t=0,0,24,48" },
        .{ .what = "a table, start", .page = "<div style=\"display:inline-grid;width:24px;height:32px\"><div t=t style=\"display:table;height:100%;aspect-ratio:1/2;writing-mode:vertical-rl;justify-self:start\"></div></div>", .browser = "t=0,0,16,32" },
        .{ .what = "a table, end", .page = "<div style=\"display:inline-grid;width:24px;height:32px\"><div t=t style=\"display:table;height:100%;aspect-ratio:1/2;writing-mode:vertical-rl;justify-self:end\"></div></div>", .browser = "t=8,0,16,32" },
        .{ .what = "a table, normal", .page = "<div style=\"display:inline-grid;width:24px;height:32px\"><div t=t style=\"display:table;height:100%;aspect-ratio:1/2;writing-mode:vertical-rl\"></div></div>", .browser = "t=0,0,24,48" },
        .{ .what = "a table, stretch", .page = "<div style=\"display:inline-grid;width:24px;height:32px\"><div t=t style=\"display:table;height:100%;aspect-ratio:1/2;writing-mode:vertical-rl;justify-self:stretch\"></div></div>", .browser = "t=0,0,24,48" },
    });
}

test "items of a grid whose lines go down stand by their last baselines down the page (WPT css-grid/alignment/grid-justify-baseline-003; GitHub #1431)" {
    // The first item's last baseline is 40 px below its top, and 40 px of its own padding and margin are below that: it stands lowest. The third's lines go down as those of the grid, and it stands by the middle of its border box. Chrome 160, Firefox 162 and Safari 27.3.
    try test_page.expectBrowser(&.{
        .{ .what = "last baseline", .page = "<div style=\"display:grid;grid-template-columns:120px;justify-items:last baseline;width:200px;line-height:0;writing-mode:vertical-lr\"><div t=a style=\"margin-bottom:20px;padding-bottom:20px;font-size:20px;writing-mode:horizontal-tb\"><span style=\"display:inline-block;width:20px;height:20px\"></span><br><span style=\"display:inline-block;width:20px;height:20px\"></span></div><div t=b style=\"font-size:30px;writing-mode:horizontal-tb\"><span style=\"display:inline-block;width:30px;height:30px\"></span><br><span style=\"display:inline-block;width:30px;height:30px\"></span></div><div t=c style=\"font-size:10px\"><span style=\"display:inline-block;width:10px;height:10px\"></span><br><span style=\"display:inline-block;width:10px;height:10px\"></span></div></div>", .browser = "a=0,40,63.333,60 | b=63.333,20,73.333,60 | c=136.667,75,63.333,10" },
        .{ .what = "last baseline, from the right", .page = "<div style=\"display:grid;grid-template-columns:120px;justify-items:last baseline;width:200px;line-height:0;writing-mode:vertical-rl\"><div t=a style=\"margin-bottom:20px;padding-bottom:20px;font-size:20px;writing-mode:horizontal-tb\"><span style=\"display:inline-block;width:20px;height:20px\"></span><br><span style=\"display:inline-block;width:20px;height:20px\"></span></div><div t=b style=\"font-size:30px;writing-mode:horizontal-tb\"><span style=\"display:inline-block;width:30px;height:30px\"></span><br><span style=\"display:inline-block;width:30px;height:30px\"></span></div><div t=c style=\"font-size:10px\"><span style=\"display:inline-block;width:10px;height:10px\"></span><br><span style=\"display:inline-block;width:10px;height:10px\"></span></div></div>", .browser = "a=136.667,40,63.333,60 | b=63.333,20,73.333,60 | c=0,75,63.333,10" },
    });
}

test "a table that stands absolutely between two insets is as long as they leave where it is to stretch along its container's lines, and no shorter than what is in it (WPT css-align/abspos/table-justify-self-stretch; GitHub #1431)" {
    // Chrome 160. (Firefox 162 and Safari 27.3 have it as wide as what is in it, whatever its alignment says.)
    const across = "position:relative;margin:20px;border:4px solid black;width:40px;height:40px;";
    const down = across ++ "writing-mode:vertical-rl;";
    const table = "<div t=t style=\"position:absolute;top:5px;right:5px;bottom:5px;left:5px;justify-self:stretch;display:table;";
    const small = "\"><div style=\"width:10px;height:20px\"></div></div>";
    const big = "\"><div style=\"width:50px;height:60px\"></div></div>";
    try test_page.expectBrowser(&.{
        .{ .what = "across in across", .in = across, .page = table ++ "writing-mode:horizontal-tb" ++ small, .browser = "t=9,9,30,20" },
        .{ .what = "across in across, too large", .in = across, .page = table ++ "writing-mode:horizontal-tb" ++ big, .browser = "t=4,9,50,60" },
        .{ .what = "down in across", .in = across, .page = table ++ "writing-mode:vertical-rl" ++ small, .browser = "t=9,9,30,20" },
        .{ .what = "down in across, too large", .in = across, .page = table ++ "writing-mode:vertical-rl" ++ big, .browser = "t=4,9,50,60" },
        .{ .what = "across in down", .in = down, .page = table ++ "writing-mode:horizontal-tb" ++ small, .browser = "t=29,9,10,30" },
        .{ .what = "across in down, too large", .in = down, .page = table ++ "writing-mode:horizontal-tb" ++ big, .browser = "t=-11,4,50,60" },
        .{ .what = "down in down", .in = down, .page = table ++ "writing-mode:vertical-rl" ++ small, .browser = "t=29,9,10,30" },
        .{ .what = "down in down, too large", .in = down, .page = table ++ "writing-mode:vertical-rl" ++ big, .browser = "t=-11,4,50,60" },
        .{ .what = "its caption is as wide", .in = across, .page = table ++ "\"><div style=\"display:table-caption;height:5px\" t=c></div><div style=\"width:10px;height:20px\"></div></div>", .browser = "t=9,9,30,25 | c=9,9,30,5" },
        .{ .what = "with margins, a border and paddings", .in = across, .page = table ++ "margin:1px 2px;border:1px solid;padding:3px" ++ small, .browser = "t=11,10,26,28" },
        .{ .what = "a table with a width of its own is not stretched", .in = across, .page = table ++ "width:12px" ++ small, .browser = "t=9,9,12,20" },
    });
}

test "a box whose lines go down is no shorter and no longer than its least and its largest height say by its contents (WPT html/rendering/non-replaced-elements/the-fieldset-and-legend-elements/min-inline-size; GitHub #1431)" {
    try test_page.expectBrowser(&.{
        .{ .what = "least, no height", .page = "<div t=t style=\"writing-mode:vertical-lr;width:0;height:0;min-height:min-content\"><div t=b style=\"width:100px;height:100px\"></div></div>", .browser = "t=0,0,0,100 | b=0,0,100,100" },
        .{ .what = "from the right", .page = "<div t=t style=\"writing-mode:vertical-rl;width:0;height:0;min-height:min-content\"><div t=b style=\"width:100px;height:100px\"></div></div>", .browser = "t=0,0,0,100 | b=-100,0,100,100" },
        .{ .what = "as wide as its contents, one word on a line", .page = "<div t=t style=\"writing-mode:vertical-lr;font-size:20px;line-height:1;height:10px;min-height:min-content;float:left\">XX XXX X</div>", .browser = "t=0,0,60,60" },
        .{ .what = "all of its words on one line", .page = "<div t=t style=\"writing-mode:vertical-lr;font-size:20px;line-height:1;height:10px;min-height:max-content;float:left\">XX XXX X</div>", .browser = "t=0,0,20,160" },
        .{ .what = "largest", .page = "<div t=t style=\"writing-mode:vertical-lr;font-size:20px;line-height:1;height:300px;max-height:max-content;float:left\">XX XXX X</div>", .browser = "t=0,0,20,160" },
        .{ .what = "largest, as the longest word", .page = "<div t=t style=\"writing-mode:vertical-lr;font-size:20px;line-height:1;height:300px;max-height:min-content;float:left\">XX XXX X</div>", .browser = "t=0,0,60,60" },
        .{ .what = "no height of its own", .page = "<div t=t style=\"writing-mode:vertical-lr;font-size:20px;line-height:1;max-height:min-content;float:left\">XX XXX X</div>", .browser = "t=0,0,60,60" },
        .{ .what = "with paddings and a border", .page = "<div t=t style=\"writing-mode:vertical-lr;font-size:20px;line-height:1;height:10px;min-height:min-content;padding:1px 2px;border:3px solid;float:left\">XX XXX X</div>", .browser = "t=0,0,70,68" },
        .{ .what = "with paddings and a border, all of it", .page = "<div t=t style=\"writing-mode:vertical-lr;font-size:20px;line-height:1;height:10px;min-height:min-content;padding:1px 2px;border:3px solid;box-sizing:border-box;float:left\">XX XXX X</div>", .browser = "t=0,0,70,68" },
        .{ .what = "as much as there is room for", .in = "height:100px;", .page = "<div t=t style=\"writing-mode:vertical-lr;font-size:20px;line-height:1;height:10px;min-height:fit-content;float:left\">XX XXX X</div>", .browser = "t=0,0,40,100" },
    });
}

test "an item whose width is a part of a column that is by its contents does not stand by its baseline there, though the room of the column is known (WPT css-grid/alignment/grid-self-baseline-not-applied-if-sizing-cyclic-dependency-001; GitHub #1431)" {
    const g = "<div style=\"display:inline-grid;grid-template-rows:auto 100px;grid-template-columns:minmax(0,1fr);justify-items:baseline\"><div t=a style=\"grid-column:1;grid-row:1;writing-mode:vertical-lr;width:50px;height:50px\"></div><div t=b style=\"grid-column:1;grid-row:2;writing-mode:vertical-lr;width:200%;height:50px\"></div><div t=c style=\"grid-column:2;grid-row:1/span 2;writing-mode:vertical-lr;width:25px;height:100%\"></div></div>";
    try test_page.expectBrowser(&.{
        .{ .what = "cyclic", .page = g, .browser = "a=0,0,50,50 | b=0,50,100,50 | c=50,0,25,150" },
    });
}

test "items of a grid stand by the edge of their box that is under vertical lines, where they have none and letters lie along them (WPT css-grid/alignment/self-baseline/grid-self-baseline-two-dimensional; GitHub #1431)" {
    // Chrome 160, Firefox 162 and Safari 27.3. (In `sideways-lr` it is Firefox: Chrome and Safari have the items stand by their upper edges there, which are the ends of lines that go up,
    // and Chrome the largest one 6 px above the grid.)
    const items = "<span t=a style=\"border-top:2px solid;border-right:5px solid;border-bottom:8px solid;border-left:4px solid;padding:6px 3px 7px 8px;margin:10px 6px 4px 12px;font-size:20px\">X</span><span t=b style=\"border-top:2px solid;border-right:5px solid;border-bottom:8px solid;border-left:4px solid;padding:6px 3px 7px 8px;margin:10px 6px 4px 12px;font-size:40px;padding-left:30px\">X</span><span t=c style=\"border-top:2px solid;border-right:5px solid;border-bottom:8px solid;border-left:4px solid;padding:6px 3px 7px 8px;margin:10px 6px 4px 12px;font-size:60px\">X</span><span t=d style=\"border-top:2px solid;border-right:5px solid;border-bottom:8px solid;border-left:4px solid;padding:6px 3px 7px 8px;margin:10px 6px 4px 12px;font-size:30px\">X</span>";
    try test_page.expectBrowser(&.{
        .{ .what = "across", .page = "<div style=\"display:grid;width:fit-content;align-items:baseline;justify-items:baseline;text-orientation:sideways;line-height:1;grid-template-columns:auto auto\">" ++ items ++ "</div>", .browser = "a=12,26,40,43 | b=110,10,82,63 | c=12,87,80,83 | d=110,111,50,53" },
        .{ .what = "down", .page = "<div style=\"display:grid;width:fit-content;align-items:baseline;justify-items:baseline;writing-mode:vertical-lr;text-orientation:sideways;line-height:1;grid-template-columns:auto auto\">" ++ items ++ "</div>", .browser = "a=38,50,40,43 | b=12,107,82,63 | c=112,10,80,83 | d=118,117,50,53" },
        .{ .what = "down rl", .page = "<div style=\"display:grid;width:fit-content;align-items:baseline;justify-items:baseline;writing-mode:vertical-rl;text-orientation:sideways;line-height:1;grid-template-columns:auto auto\">" ++ items ++ "</div>", .browser = "a=136,50,40,43 | b=110,107,82,63 | c=12,10,80,83 | d=18,117,50,53" },
        .{ .what = "across last", .page = "<div style=\"display:grid;width:fit-content;align-items:last baseline;justify-items:last baseline;text-orientation:sideways;line-height:1;grid-template-columns:auto auto\">" ++ items ++ "</div>", .browser = "a=12,26,40,43 | b=110,10,82,63 | c=12,87,80,83 | d=110,111,50,53" },
        .{ .what = "sideways-lr", .page = "<div style=\"display:grid;width:fit-content;align-items:baseline;justify-items:baseline;writing-mode:sideways-lr;text-orientation:sideways;line-height:1;grid-template-columns:auto auto\">" ++ items ++ "</div>", .browser = "a=50,127,40,43 | b=12,10,82,63 | c=112,87,80,83 | d=136,20,50,53" },
        .{ .what = "column flex", .page = "<div style=\"display:flex;flex-direction:column;width:200px;align-items:baseline;text-orientation:sideways;line-height:1\">" ++ items ++ "</div>", .browser = "a=12,10,40,43 | b=12,67,82,63 | c=12,144,80,83 | d=12,241,50,53" },
        .{ .what = "column flex down", .page = "<div style=\"display:flex;flex-direction:column;height:200px;align-items:baseline;writing-mode:vertical-lr;text-orientation:sideways;line-height:1;\">" ++ items ++ "</div>", .browser = "a=12,50,40,43 | b=70,30,82,63 | c=170,10,80,83 | d=268,40,50,53" },
    });
}
