//! Columns (columns.zig, column_breaks.zig) against the browsers: the client rectangles that each page has, one for each column that a box is in. The three are
//! far from one another here. Of these 1,043 pages Chrome 160.0.8195.19, Firefox 162.0 and Safari 27.3 have the same boxes on 290 (within a pixel: the two last
//! make balanced columns whole pixels high, where the text says "equally"), Chrome and Firefox on 223 more, Chrome and Safari on 121, Firefox and Safari
//! on 102. The numbers are Chrome's but for 18 pages, which say whose they are. Where Chrome is alone with them it is with the text: `orphans` and `widows` are
//! 2 where a page says nothing (Firefox has neither, Safari looks at them where they are said), a break may be asked for and unwanted at the items of a flex
//! container and a grid and at the rows of a table (CSS Flexbox 1 10, CSS Grid 2 13, CSS Tables 3 6.1; Firefox and Safari know none of these there), and no
//! column ends in the margin above the first box in one (CSS Fragmentation 3 4.1).

const std = @import("std");
const platform = @import("platform");
const test_page = @import("test_page.zig");
const TestTree = @import("test_tree.zig").TestTree;
const testing = std.testing;

test "a container has as many columns as its style says, as wide as its width leaves them (CSS Multicol 1 3.1 to 3.4)" {
    // Of 14 pages the three are alike on 14.
    try test_page.expectPieces(&.{
        .{
            .what = "the page of the issue",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2;height:60px;column-fill:auto"><div t=a style="height:50px"></div><div t=b style="height:50px"></div></div>
            ,
            .browser = "c=0,0,220,60 | a=0,0,100,50 | b=0,50,100,10 + 120,0,100,40",
        },
        .{
            .what = "three, balanced",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:3;column-gap:10px;width:320px"><div t=a style="height:20px"></div><div t=b style="height:20px"></div><div t=d style="height:20px"></div></div>
            ,
            .browser = "c=0,0,320,20 | a=0,0,100,20 | b=110,0,100,20 | d=220,0,100,20",
        },
        .{
            .what = "by width",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;column-width:60px"><div t=a style="height:20px"></div><div t=b style="height:20px"></div><div t=d style="height:20px"></div></div>
            ,
            .browser = "c=0,0,220,20 | a=0,0,60,20 | b=80,0,60,20 | d=160,0,60,20",
        },
        .{
            .what = "by width and count",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:60px 2"><div t=a style="height:20px"></div><div t=b style="height:20px"></div><div t=d style="height:20px"></div></div>
            ,
            .browser = "c=0,0,220,30 | a=0,0,100,20 | b=0,20,100,10 + 120,0,100,10 | d=120,10,100,20",
        },
        .{
            .what = "by a width that is too wide",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;column-width:500px"><div t=a style="height:20px"></div><div t=b style="height:20px"></div></div>
            ,
            .browser = "c=0,0,220,40 | a=0,0,220,20 | b=0,20,220,20",
        },
        .{
            .what = "the normal gap",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2;column-gap:normal"><div t=a style="height:20px"></div><div t=b style="height:20px"></div></div>
            ,
            .browser = "c=0,0,220,20 | a=0,0,105,20 | b=115,0,105,20",
        },
        .{
            .what = "a gap in percent",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2;column-gap:10%"><div t=a style="height:20px"></div><div t=b style="height:20px"></div></div>
            ,
            .browser = "c=0,0,220,20 | a=0,0,99,20 | b=121,0,99,20",
        },
        .{
            .what = "gaps that leave no room",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:4;column-gap:100px"><div t=a style="height:20px"></div><div t=b style="height:20px"></div></div>
            ,
            .browser = "c=0,0,220,10 | a=0,0,0,10 + 100,0,0,10 | b=200,0,0,10 + 300,0,0,10",
        },
        .{
            .what = "one column",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:1"><div t=a style="height:20px"></div><div t=b style="height:20px"></div></div>
            ,
            .browser = "c=0,0,220,40 | a=0,0,220,20 | b=0,20,220,20",
        },
        .{
            .what = "more columns than boxes",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:4;width:460px"><div t=a style="height:20px"></div><div t=b style="height:20px"></div></div>
            ,
            .browser = "c=0,0,460,10 | a=0,0,100,10 + 120,0,100,10 | b=240,0,100,10 + 360,0,100,10",
        },
        .{
            .what = "with a frame",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2;border:3px solid;padding:5px 7px"><div t=a style="height:20px"></div><div t=b style="height:20px"></div></div>
            ,
            .browser = "c=0,0,240,36 | a=10,8,100,20 | b=130,8,100,20",
        },
        .{
            .what = "from right to left",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2;height:60px;column-fill:auto;direction:rtl"><div t=a style="height:50px"></div><div t=b style="height:50px"></div></div>
            ,
            .browser = "c=0,0,220,60 | a=120,0,100,50 | b=120,50,100,10 + 0,0,100,40",
        },
        .{
            .what = "nothing in it",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2"></div>
            ,
            .browser = "c=0,0,220,0",
        },
        .{
            .what = "white space alone",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2"> </div>
            ,
            .browser = "c=0,0,220,0",
        },
    });
}

test "the columns are as high as the container, or about as high as each other (CSS Multicol 1 7.1)" {
    // Of 15 pages the three are alike on 12; Chrome and Firefox on 3 more.
    try test_page.expectPieces(&.{
        .{
            .what = "one box",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2"><div t=a style="height:20px"></div></div>
            ,
            .browser = "c=0,0,220,10 | a=0,0,100,10 + 120,0,100,10",
        },
        .{
            .what = "one more than fits evenly",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2"><div t=a style="height:20px"></div><div t=b style="height:20px"></div><div t=d style="height:20px"></div></div>
            ,
            .browser = "c=0,0,220,30 | a=0,0,100,20 | b=0,20,100,10 + 120,0,100,10 | d=120,10,100,20",
        },
        .{
            .what = "one box is parted",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2"><div t=a style="height:50px"></div></div>
            ,
            .browser = "c=0,0,220,25 | a=0,0,100,25 + 120,0,100,25",
        },
        .{
            .what = "an odd one is parted",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2"><div t=a style="height:33px"></div><div t=b style="height:20px"></div></div>
            ,
            .browser = "c=0,0,220,26.5 | a=0,0,100,26.5 + 120,0,100,6.5 | b=120,6.5,100,20",
        },
        .{
            .what = "a height, balanced",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2;height:100px"><div t=a style="height:50px"></div><div t=b style="height:50px"></div><div t=d style="height:20px"></div></div>
            ,
            .browser = "c=0,0,220,100 | a=0,0,100,50 | b=0,50,100,10 + 120,0,100,40 | d=120,40,100,20",
        },
        .{
            .what = "a height, balanced, too much",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2;height:50px"><div t=a style="height:50px"></div><div t=b style="height:50px"></div><div t=d style="height:40px"></div></div>
            ,
            .browser = "c=0,0,220,50 | a=0,0,100,50 | b=120,0,100,50 | d=240,0,100,40",
        },
        .{
            .what = "a height, filled, little in it",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2;height:60px;column-fill:auto"><div t=a style="height:50px"></div></div>
            ,
            .browser = "c=0,0,220,60 | a=0,0,100,50",
        },
        .{
            .what = "a height, filled, too much",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2;height:60px;column-fill:auto"><div t=a style="height:50px"></div><div t=b style="height:50px"></div><div t=d style="height:50px"></div></div>
            ,
            .browser = "c=0,0,220,60 | a=0,0,100,50 | b=0,50,100,10 + 120,0,100,40 | d=120,40,100,20 + 240,0,100,30",
        },
        .{
            .what = "a largest height",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2;max-height:60px;column-fill:auto"><div t=a style="height:50px"></div><div t=b style="height:50px"></div></div>
            ,
            .browser = "c=0,0,220,60 | a=0,0,100,50 | b=0,50,100,10 + 120,0,100,40",
        },
        .{
            .what = "a largest height, balanced",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2;max-height:100px"><div t=a style="height:50px"></div><div t=b style="height:50px"></div></div>
            ,
            .browser = "c=0,0,220,50 | a=0,0,100,50 | b=120,0,100,50",
        },
        .{
            .what = "a largest height, too much",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2;max-height:30px"><div t=a style="height:50px"></div><div t=b style="height:50px"></div></div>
            ,
            .browser = "c=0,0,220,30 | a=0,0,100,30 + 120,0,100,20 | b=120,20,100,10 + 240,0,100,30 + 360,0,100,10",
        },
        .{
            .what = "a least height",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2;min-height:100px"><div t=a style="height:50px"></div><div t=b style="height:50px"></div></div>
            ,
            .browser = "c=0,0,220,100 | a=0,0,100,50 | b=120,0,100,50",
        },
        .{
            .what = "filled without a height",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2;column-fill:auto"><div t=a style="height:50px"></div><div t=b style="height:50px"></div></div>
            ,
            .browser = "c=0,0,220,100 | a=0,0,100,50 | b=0,50,100,50",
        },
        .{
            .what = "a height of a border box",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2;height:60px;column-fill:auto;box-sizing:border-box;border:5px solid"><div t=a style="height:50px"></div><div t=b style="height:50px"></div></div>
            ,
            .browser = "c=0,0,220,60 | a=5,5,95,50 | b=120,5,95,50",
        },
        .{
            .what = "no height",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2;height:0;column-fill:auto"><div t=a style="height:10px"></div><div t=b style="height:10px"></div></div>
            ,
            .browser = "c=0,0,220,0 | a=0,0,100,1 + 120,0,100,1 + 240,0,100,1 + 360,0,100,1 + 480,0,100,1 + 600,0,100,1 + 720,0,100,1 + 840,0,100,1 + 960,0,100,1 + 1080,0,100,1 | b=1200,0,100,1 + 1320,0,100,1 + 1440,0,100,1 + 1560,0,100,1 + 1680,0,100,1 + 1800,0,100,1 + 1920,0,100,1 + 2040,0,100,1 + 2160,0,100,1 + 2280,0,100,1",
        },
    });
}

test "a column ends between two lines, with enough of them on both sides (CSS Fragmentation 3 3.3)" {
    // Of 33 pages the three are alike on 12; Chrome and Firefox on 2 more, Chrome and Safari on 12, Firefox and Safari on 6.
    try test_page.expectPieces(&.{
        .{
            .what = "lines",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2"><div t=a>a0<br>a1<br>a2<br>a3</div></div>
            ,
            .browser = "c=0,0,220,40 | a=0,0,100,40 + 120,0,100,40",
        },
        .{
            .what = "five lines",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2"><div t=a>a0<br>a1<br>a2<br>a3<br>a4</div></div>
            ,
            .browser = "c=0,0,220,60 | a=0,0,100,60 + 120,0,100,40",
        },
        .{
            .what = "three lines",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2"><div t=a>a0<br>a1<br>a2</div></div>
            ,
            .browser = "c=0,0,220,40 | a=0,0,100,40 + 120,0,100,20",
        },
        .{
            .what = "three lines, no orphans",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2"><div t=a style="orphans:1;widows:1">a0<br>a1<br>a2</div></div>
            ,
            .browser = "c=0,0,220,40 | a=0,0,100,40 + 120,0,100,20",
        },
        .{
            .what = "lines of two",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2"><div t=a>a0<br>a1<br>a2</div><div t=b>b0<br>b1<br>b2</div></div>
            ,
            .browser = "c=0,0,220,60 | a=0,0,100,60 | b=120,0,100,60",
        },
        .{
            .what = "lines of two, alone",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2"><div t=a style="orphans:1;widows:1">a0<br>a1<br>a2</div><div t=b style="orphans:1;widows:1">b0<br>b1<br>b2</div></div>
            ,
            .browser = "c=0,0,220,60 | a=0,0,100,60 | b=120,0,100,60",
        },
        .{
            .what = "lines, filled",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2;height:50px;column-fill:auto"><div t=a>a0<br>a1<br>a2<br>a3</div></div>
            ,
            .browser = "c=0,0,220,50 | a=0,0,100,50 + 120,0,100,40",
        },
        .{
            .what = "lines, filled, one alone",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2;height:70px;column-fill:auto"><div t=a>a0<br>a1<br>a2<br>a3</div></div>
            ,
            .browser = "c=0,0,220,70 | a=0,0,100,70 + 120,0,100,40",
        },
        .{
            .what = "three widows",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2;height:70px;column-fill:auto"><div t=a style="widows:3">a0<br>a1<br>a2<br>a3<br>a4</div></div>
            ,
            .browser = "c=0,0,220,70 | a=0,0,100,70 + 120,0,100,60",
        },
        .{
            .what = "three orphans",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2;height:50px;column-fill:auto"><div t=b style="height:10px"></div><div t=a style="orphans:3">a0<br>a1<br>a2<br>a3<br>a4</div></div>
            ,
            .browser = "c=0,0,220,50 | b=0,0,100,10 | a=120,0,100,50 + 240,0,100,50 + 360,0,100,20",
        },
        .{
            .what = "lines right in it",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2">aa<br>bb<br><b t=x>cc</b><br>dd</div>
            ,
            .browser = "c=0,0,220,40 | x=120,5,20,10",
        },
        .{
            .what = "a word on each line",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2"><b t=x>aaaaaaaaa bbbbbbbbb ccccccccc ddddddddd</b></div>
            ,
            .browser = "c=0,0,220,40 | x=0,5,90,10 + 0,25,90,10 + 120,5,90,10 + 120,25,90,10",
        },
        .{
            .what = "lines that are too high",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2;height:15px;column-fill:auto"><div t=a>a0<br>a1<br>a2</div></div>
            ,
            .browser = "c=0,0,220,15 | a=0,0,100,20 + 120,0,100,20 + 240,0,100,20",
        },
        .{
            .what = "text in three columns",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:3;width:340px"><div t=p>aaaa bbbb cccc dddd eeee ffff gggg hhhh iiii jjjj kkkk llll mmmm nnnn oooo</div></div>
            ,
            .browser = "c=0,0,340,60 | p=0,0,100,60 + 120,0,100,60 + 240,0,100,40",
        },
        .{
            .what = "two lines in two columns stand together",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:2;column-gap:15px"><div t=a>A<br>A</div></div>
            ,
            .browser = "c=0,0,400,40 | a=0,0,192.5,40",
        },
        .{
            .what = "three in four columns, two of them together",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:4;column-gap:15px"><div t=a>A<br>A<br>A</div></div>
            ,
            .browser = "c=0,0,400,40 | a=0,0,88.75,40 + 103.75,0,88.75,20",
        },
        .{
            .what = "four in four columns: two and two",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:4;column-gap:15px"><div t=a>A<br>A<br>A<br>A</div></div>
            ,
            .browser = "c=0,0,400,40 | a=0,0,88.75,40 + 103.75,0,88.75,40",
        },
        .{
            .what = "five in four columns",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:4;column-gap:15px"><div t=a>A<br>A<br>A<br>A<br>A</div></div>
            ,
            .browser = "c=0,0,400,40 | a=0,0,88.75,40 + 103.75,0,88.75,40 + 207.5,0,88.75,20",
        },
        .{
            .what = "seven in three",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:15px"><div t=a>A<br>A<br>A<br>A<br>A<br>A<br>A</div></div>
            ,
            .browser = "c=0,0,400,60 | a=0,0,123.328,60 + 138.328,0,123.328,60 + 276.672,0,123.328,40",
        },
        .{
            .what = "three alone, where they may be",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:15px"><div t=a style="orphans:1;widows:1">A<br>A<br>A</div></div>
            ,
            .browser = "c=0,0,400,20 | a=0,0,123.328,20 + 138.328,0,123.328,20 + 276.672,0,123.328,20",
        },
        .{
            .what = "two widows",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:15px"><div t=a style="orphans:1;widows:2">A<br>A<br>A</div></div>
            ,
            .browser = "c=0,0,400,40 | a=0,0,123.328,40 + 138.328,0,123.328,40",
        },
        .{
            .what = "three widows",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:15px"><div t=a style="orphans:1;widows:3">A<br>A<br>A</div></div>
            ,
            .browser = "c=0,0,400,40 | a=0,0,123.328,40 + 138.328,0,123.328,40",
        },
        .{
            .what = "four lines with three widows",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:15px"><div t=a style="orphans:1;widows:3">A<br>A<br>A<br>A</div></div>
            ,
            .browser = "c=0,0,400,60 | a=0,0,123.328,60 + 138.328,0,123.328,60",
        },
        .{
            .what = "five with three",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:15px"><div t=a style="orphans:1;widows:3">A<br>A<br>A<br>A<br>A</div></div>
            ,
            .browser = "c=0,0,400,60 | a=0,0,123.328,60 + 138.328,0,123.328,60",
        },
        .{
            .what = "two orphans and three widows",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:15px"><div t=a style="orphans:2;widows:3">A<br>A<br>A<br>A<br>A</div></div>
            ,
            .browser = "c=0,0,400,60 | a=0,0,123.328,60 + 138.328,0,123.328,60",
        },
        .{
            .what = "three orphans",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:15px"><div t=a style="orphans:3;widows:1">A<br>A<br>A<br>A</div></div>
            ,
            .browser = "c=0,0,400,60 | a=0,0,123.328,60 + 138.328,0,123.328,20",
        },
        .{
            .what = "three of both",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:15px"><div t=a style="orphans:3;widows:3">A<br>A<br>A<br>A<br>A</div></div>
            ,
            .browser = "c=0,0,400,60 | a=0,0,123.328,60 + 138.328,0,123.328,40",
        },
        .{
            .what = "four widows of five lines in a column that has room for three",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:1;height:60px"><div t=a style="orphans:2;widows:4">A<br>A<br>A<br>A<br>A</div></div>
            ,
            .browser = "c=0,0,400,60 | a=0,0,400,60 + 410,0,400,60",
        },
        .{
            .what = "one orphan and four widows",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:60px"><div t=a style="orphans:1;widows:4">A<br>A<br>A<br>A<br>A</div></div>
            ,
            .browser = "c=0,0,320,60 | a=0,0,100,60 + 110,0,100,60 + 220,0,100,20",
        },
        .{
            .what = "five widows",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:2;column-gap:10px;width:210px;height:60px"><div t=a style="orphans:2;widows:5">A<br>A<br>A<br>A<br>A<br>A</div></div>
            ,
            .browser = "c=0,0,210,60 | a=0,0,100,60 + 110,0,100,60 + 220,0,100,20",
        },
        .{
            .what = "three of both, and room for four",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:80px"><div t=a style="orphans:3;widows:3">A<br>A<br>A<br>A<br>A</div></div>
            ,
            .browser = "c=0,0,320,80 | a=0,0,100,60 + 110,0,100,40",
        },
        .{
            .what = "widows of a block that begins with the column",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:60px"><div t=a style="height:55px"></div><div t=b style="widows:4">AA<br>BBB<br>A<br>B<br>A</div><div t=d style="height:27px"></div></div>
            ,
            .browser = "c=0,0,320,60 | a=0,0,100,55 | b=110,0,100,60 + 220,0,100,40 | d=220,40,100,20 + 330,0,100,7",
        },
        .{
            .what = "... and of one that is the first",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:60px;column-fill:auto"><div t=b style="widows:4">AA<br>BBB<br>A<br>B<br>A</div><div t=d style="break-inside:avoid;height:27px"></div></div>
            ,
            .browser = "c=0,0,320,60 | b=0,0,100,60 + 110,0,100,60 | d=220,0,100,27",
        },
    });
}

test "a box goes on in the next column, with its border and its padding at its ends (CSS Fragmentation 3 4.1, 5)" {
    // Of 42 pages the three are alike on 10; Chrome and Firefox on 16 more, Chrome and Safari on 2, Firefox and Safari on 3.
    try test_page.expectPieces(&.{
        .{
            .what = "a box around",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2;height:60px;column-fill:auto"><div t=o><div t=a style="height:50px"></div><div t=b style="height:50px"></div></div></div>
            ,
            .browser = "c=0,0,220,60 | o=0,0,100,60 + 120,0,100,40 | a=0,0,100,50 | b=0,50,100,10 + 120,0,100,40",
        },
        .{
            .what = "a box around, lines",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2;height:60px;column-fill:auto"><div t=o><div t=a>a0<br>a1</div><div t=b>b0<br>b1</div></div></div>
            ,
            .browser = "c=0,0,220,60 | o=0,0,100,60 + 120,0,100,40 | a=0,0,100,40 | b=120,0,100,40",
        },
        .{
            .what = "a frame that is parted",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2;height:60px;column-fill:auto"><div t=o style="border:4px solid;padding:3px"><div t=a style="height:40px"></div><div t=b style="height:40px"></div></div></div>
            ,
            .browser = "c=0,0,220,60 | o=0,0,100,60 + 120,0,100,34 | a=7,7,86,40 | b=7,47,86,13 + 127,0,86,27",
        },
        .{
            .what = "a frame around lines",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2;height:60px;column-fill:auto"><div t=o style="border:4px solid;padding:3px"><div t=a>a0<br>a1<br>a2<br>a3</div></div></div>
            ,
            .browser = "c=0,0,220,60 | o=0,0,100,60 + 120,0,100,47 | a=7,7,86,53 + 127,0,86,40",
        },
        .{
            .what = "a border at the break",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2;height:60px;column-fill:auto"><div t=a style="height:55px"></div><div t=o style="border:10px solid"><div t=b style="height:20px"></div></div></div>
            ,
            .browser = "c=0,0,220,60 | a=0,0,100,55 | o=120,0,100,40 | b=130,10,80,20",
        },
        .{
            .what = "a padding at the end",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2;height:60px;column-fill:auto"><div t=o style="padding-bottom:30px"><div t=a style="height:50px"></div></div><div t=b style="height:10px"></div></div>
            ,
            .browser = "c=0,0,220,60 | o=0,0,100,50 + 120,0,100,30 | a=0,0,100,50 | b=120,30,100,10",
        },
        .{
            .what = "over three columns",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:3;width:340px;height:40px;column-fill:auto"><div t=a style="height:30px"></div><div t=b style="height:80px"></div></div>
            ,
            .browser = "c=0,0,340,40 | a=0,0,100,30 | b=0,30,100,10 + 120,0,100,40 + 240,0,100,30",
        },
        .{
            .what = "one in one in one",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2;height:60px;column-fill:auto"><div t=o><div t=q><div t=a style="height:30px"></div><div t=r><div t=b style="height:50px"></div></div></div></div><div t=d style="height:10px"></div></div>
            ,
            .browser = "c=0,0,220,60 | o=0,0,100,60 + 120,0,100,20 | q=0,0,100,60 + 120,0,100,20 | a=0,0,100,30 | r=0,30,100,30 + 120,0,100,20 | b=0,30,100,30 + 120,0,100,20 | d=120,20,100,10",
        },
        .{
            .what = "a height that is less",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2;height:60px;column-fill:auto"><div t=o style="height:40px"><div t=a style="height:50px"></div><div t=b style="height:30px"></div></div><div t=d style="height:10px"></div></div>
            ,
            .browser = "c=0,0,220,60 | o=0,0,100,40 + 120,0,100,0 | a=0,0,100,50 | b=0,50,100,10 + 120,0,100,20 | d=0,40,100,10",
        },
        .{
            .what = "a padding that does not fit below a box that began here: the box goes along",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:60px;column-fill:auto"><div t=x style="height:20px"></div><div t=o style="padding-bottom:30px"><div t=a style="height:20px"></div></div></div>
            ,
            .browser = "c=0,0,320,60 | x=0,0,100,20 | o=110,0,100,50 | a=110,0,100,20",
        },
        .{
            .what = "a border below",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:60px;column-fill:auto"><div t=x style="height:20px"></div><div t=o style="border-bottom:30px solid"><div t=a style="height:20px"></div></div></div>
            ,
            .browser = "c=0,0,320,60 | x=0,0,100,20 | o=110,0,100,50 | a=110,0,100,20",
        },
        .{
            .what = "below a line",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:60px;column-fill:auto"><div t=x style="height:20px"></div><div t=o style="padding-bottom:30px">A</div></div>
            ,
            .browser = "c=0,0,320,60 | x=0,0,100,20 | o=110,0,100,50",
        },
        .{
            .what = "below a height: the padding alone",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:60px;column-fill:auto"><div t=x style="height:20px"></div><div t=o style="height:20px;padding-bottom:30px"></div></div>
            ,
            .browser = "c=0,0,320,60 | x=0,0,100,20 | o=0,20,100,20 + 110,0,100,30",
        },
        .{
            .what = "in the first box of the column",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:60px;column-fill:auto"><div t=o style="padding-bottom:30px;break-inside:avoid"><div t=a style="height:40px"></div></div></div>
            ,
            .browser = "c=0,0,320,60 | o=0,0,100,40 + 110,0,100,30 | a=0,0,100,40",
        },
        .{
            .what = "in a box in it",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:60px;column-fill:auto"><div t=x style="height:20px"></div><div t=o style=""><div t=q style="padding-bottom:30px"><div t=a style="height:20px"></div></div><div t=z style="height:10px"></div></div></div>
            ,
            .browser = "c=0,0,320,60 | x=0,0,100,20 | o=110,0,100,60 | q=110,0,100,50 | a=110,0,100,20 | z=110,50,100,10",
        },
        .{
            .what = "a padding that is higher than a column",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:60px;column-fill:auto"><div t=x style="height:20px"></div><div t=o style="padding-bottom:70px"><div t=a style="height:20px"></div></div></div>
            ,
            .browser = "c=0,0,320,60 | x=0,0,100,20 | o=110,0,100,20 + 220,0,100,70 | a=110,0,100,20",
        },
        .{
            .what = "a box with nothing in it stands at the very end",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:60px;column-fill:auto"><div t=x style="height:60px"></div><div t=o style="height:0px"></div><div t=z style="height:10px"></div></div>
            ,
            .browser = "c=0,0,320,60 | x=0,0,100,60 | o=0,60,100,0 | z=110,0,100,10",
        },
        .{
            .what = "one with something in it does not",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:60px;column-fill:auto"><div t=x style="height:60px"></div><div t=o style=""><div t=a style="height:0px"></div><div t=d style="height:10px"></div></div><div t=z style="height:10px"></div></div>
            ,
            .browser = "c=0,0,320,60 | x=0,0,100,60 | o=110,0,100,10 | a=110,0,100,0 | d=110,0,100,10 | z=110,10,100,10",
        },
        .{
            .what = "a border that ends with the column goes along with what is in it",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:60px;column-fill:auto"><div t=x style="height:50px"></div><div t=o style="border-top:10px solid"><div t=a style="height:30px"></div></div><div t=z style="height:10px"></div></div>
            ,
            .browser = "c=0,0,320,60 | x=0,0,100,50 | o=110,0,100,40 | a=110,10,100,30 | z=110,40,100,10",
        },
        .{
            .what = "a border, and a box that does not fit",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:60px;column-fill:auto"><div t=x style="height:50px"></div><div t=o style="border-top:5px solid"><div t=a style="height:30px;overflow:hidden"></div></div><div t=z style="height:10px"></div></div>
            ,
            .browser = "c=0,0,320,60 | x=0,0,100,50 | o=110,0,100,35 | a=110,5,100,30 | z=110,35,100,10",
        },
        .{
            .what = "the first box, and one in it that no column has room for",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:60px;column-fill:auto"><div t=o style="border-top:5px solid"><div t=a style="height:80px;overflow:hidden"></div></div><div t=z style="height:10px"></div></div>
            ,
            .browser = "c=0,0,320,60 | o=0,0,100,60 + 110,0,100,80 | a=110,0,100,80 | z=220,0,100,10",
        },
        .{
            .what = "an empty box with a padding at the very end",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:60px;column-fill:auto"><div t=x style="height:60px"></div><div t=o style="padding-bottom:10px"></div><div t=z style="height:10px"></div></div>
            ,
            .browser = "c=0,0,320,60 | x=0,0,100,60 | o=110,0,100,10 | z=110,10,100,10",
        },
        .{
            .what = "... and with some room left",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:60px;column-fill:auto"><div t=x style="height:55px"></div><div t=o style="padding-bottom:10px"></div><div t=z style="height:10px"></div></div>
            ,
            .browser = "c=0,0,320,60 | x=0,0,100,55 | o=110,0,100,10 | z=110,10,100,10",
        },
        .{
            .what = "a border that ends with the column, above a height",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:60px;column-fill:auto"><div t=x style="height:50px"></div><div t=o style="height:30px;border-top:10px solid"></div><div t=z style="height:10px"></div></div>
            ,
            .browser = "c=0,0,320,60 | x=0,0,100,50 | o=0,50,100,10 + 110,0,100,30 | z=110,30,100,10",
        },
        .{
            .what = "... of a box that is not to be parted",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:60px;column-fill:auto"><div t=x style="height:50px"></div><div t=o style="height:30px;border-top:10px solid;break-inside:avoid"></div><div t=z style="height:10px"></div></div>
            ,
            .browser = "c=0,0,320,60 | x=0,0,100,50 | o=110,0,100,40 | z=110,40,100,10",
        },
        .{
            .what = "a border that has no room",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:60px;column-fill:auto"><div t=x style="height:55px"></div><div t=o style="height:30px;border-top:10px solid"></div><div t=z style="height:10px"></div></div>
            ,
            .browser = "c=0,0,320,60 | x=0,0,100,55 | o=110,0,100,40 | z=110,40,100,10",
        },
        .{
            .what = "a border that is higher than a column",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:60px;column-fill:auto"><div t=o style="height:30px;border-top:70px solid"></div><div t=z style="height:10px"></div></div>
            ,
            .browser = "c=0,0,320,60 | o=0,0,100,70 + 110,0,100,30 | z=110,30,100,10",
        },
        .{
            .what = "two lines in a height go along with it",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:60px;column-fill:auto"><div t=x style="height:40px"></div><div t=o style="height:40px">A<br>A</div></div>
            ,
            .browser = "c=0,0,320,60 | x=0,0,100,40 | o=110,0,100,40",
        },
        .{
            .what = "a height that is parted above what does not fit in it",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:60px;column-fill:auto"><div t=x style="height:50px"></div><div t=o style="height:40px"><div t=a style="height:10px"></div><div t=d style="height:20px;overflow:hidden"></div></div></div>
            ,
            .browser = "c=0,0,320,60 | x=0,0,100,50 | o=0,50,100,10 + 110,0,100,30 | a=0,50,100,10 | d=110,0,100,20",
        },
        .{
            .what = "what sticks out of a height goes on in columns of its own",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:60px;column-fill:auto"><div t=x style="height:40px"></div><div t=o style="height:30px"><div t=a style="height:10px"></div><div t=d style="height:20px;overflow:hidden"></div><div t=e style="height:50px"></div></div></div>
            ,
            .browser = "c=0,0,320,60 | x=0,0,100,40 | o=0,40,100,20 + 110,0,100,10 + 220,0,100,0 | a=0,40,100,10 | d=110,0,100,20 | e=110,20,100,40 + 220,0,100,10",
        },
        .{
            .what = "a least height",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:60px;column-fill:auto"><div t=x style="height:40px"></div><div t=o style="min-height:40px"><div t=a style="height:30px;overflow:hidden"></div></div></div>
            ,
            .browser = "c=0,0,320,60 | x=0,0,100,40 | o=110,0,100,40 | a=110,0,100,30",
        },
        .{
            .what = "a least height that what is pushed fills",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:60px;column-fill:auto"><div t=x style="height:40px"></div><div t=o style="min-height:40px"><div t=a style="height:10px"></div><div t=d style="height:20px;overflow:hidden"></div></div></div>
            ,
            .browser = "c=0,0,320,60 | x=0,0,100,40 | o=0,40,100,20 + 110,0,100,20 | a=0,40,100,10 | d=110,0,100,20",
        },
        .{
            .what = "a largest height",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:60px;column-fill:auto"><div t=x style="height:40px"></div><div t=o style="max-height:20px"><div t=a style="height:10px"></div><div t=d style="height:20px;overflow:hidden"></div><div t=e style="height:50px"></div></div><div t=z style="height:10px"></div></div>
            ,
            .browser = "c=0,0,320,60 | x=0,0,100,40 | o=0,40,100,20 + 110,0,100,0 + 220,0,100,0 | a=0,40,100,10 | d=110,0,100,20 | e=110,20,100,40 + 220,0,100,10 | z=110,0,100,10",
        },
        .{
            .what = "the border below two lines has no room: the second goes along with it",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:4;column-gap:15px;height:73px;column-fill:auto"><div t=d style="overflow:hidden;height:30px"></div><div t=e style="border:3px solid">AA<br>BB</div></div>
            ,
            .browser = "c=0,0,400,73 | d=0,0,88.75,30 | e=0,30,88.75,43 + 103.75,0,88.75,23",
        },
        .{
            .what = "... in a box",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:4;column-gap:15px;height:73px;column-fill:auto"><div t=b><div t=d style="overflow:hidden;height:30px"></div><div t=e style="border:3px solid">AA<br>BB</div></div></div>
            ,
            .browser = "c=0,0,400,73 | b=0,0,88.75,73 + 103.75,0,88.75,23 | d=0,0,88.75,30 | e=0,30,88.75,43 + 103.75,0,88.75,23",
        },
        .{
            .what = "... and none of the two where the second has none itself",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:4;column-gap:15px;height:72px;column-fill:auto"><div t=b><div t=d style="overflow:hidden;height:30px"></div><div t=e style="border:3px solid">AA<br>BB</div></div></div>
            ,
            .browser = "c=0,0,400,72 | b=0,0,88.75,72 + 103.75,0,88.75,46 | d=0,0,88.75,30 | e=103.75,0,88.75,46",
        },
        .{
            .what = "the border of the first box has no room below its margin",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:21px;column-fill:auto"><div t=a style="height:80px;margin-top:20px;border:3px solid"></div></div>
            ,
            .browser = "c=0,0,320,21 | a=110,0,100,21 + 220,0,100,21 + 330,0,100,21 + 440,0,100,20 + 550,0,100,3",
        },
        .{
            .what = "a line has none there: the box begins above it",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:30px;column-fill:auto"><div t=a style="margin-top:20px">A<br>A<br>A</div></div>
            ,
            .browser = "c=0,0,320,30 | a=0,20,100,10 + 110,0,100,30 + 220,0,100,30 + 330,0,100,20",
        },
        .{
            .what = "... with a border",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:30px;column-fill:auto"><div t=a style="margin-top:20px;border:3px solid">A<br>A<br>A</div></div>
            ,
            .browser = "c=0,0,320,30 | a=0,20,100,10 + 110,0,100,30 + 220,0,100,30 + 330,0,100,23",
        },
        .{
            .what = "a box in it that is not parted has none",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:30px;column-fill:auto"><div t=a style="margin-top:20px;border:3px solid"><div t=b style="height:20px;overflow:hidden"></div></div></div>
            ,
            .browser = "c=0,0,320,30 | a=0,20,100,10 + 110,0,100,23 | b=113,0,94,20",
        },
        .{
            .what = "the padding above a line fills the column",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:30px;column-fill:auto"><div t=a style="padding-top:20px">A<br>A<br>A</div></div>
            ,
            .browser = "c=0,0,320,30 | a=0,0,100,30 + 110,0,100,30 + 220,0,100,30 + 330,0,100,20",
        },
        .{
            .what = "a margin in a box that went along",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:41px;column-fill:auto"><div t=x style="height:20px"></div><div t=o style="padding-top:1px"><div t=a style="height:80px;margin-top:19px;border:3px solid"></div></div></div>
            ,
            .browser = "c=0,0,320,41 | x=0,0,100,20 | o=110,0,100,41 + 220,0,100,41 + 330,0,100,24 | a=110,20,100,21 + 220,0,100,41 + 330,0,100,24",
        },
    });
}

test "a column ends at the best place in it, and of two at the last one (CSS Fragmentation 3 4.3, 4.4)" {
    // Of 27 pages the three are alike on 3; Chrome and Firefox on 5 more, Firefox and Safari on 1.
    try test_page.expectPieces(&.{
        .{
            .what = "the padding below two boxes has no room: the second goes along",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;column-fill:auto;height:55px"><div t=a style="padding-bottom:10px"><div t=p style="height:30px"></div><div t=q style="height:20px"></div></div></div>
            ,
            .browser = "c=0,0,320,55 | a=0,0,100,55 + 110,0,100,30 | p=0,0,100,30 | q=110,0,100,20",
        },
        .{
            .what = "the same in a box in it",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;column-fill:auto;height:55px"><div t=a style="padding-bottom:10px"><div t=o style=""><div t=p style="height:30px"></div><div t=q style="height:20px"></div></div></div></div>
            ,
            .browser = "c=0,0,320,55 | a=0,0,100,55 + 110,0,100,30 | o=0,0,100,55 + 110,0,100,20 | p=0,0,100,30 | q=110,0,100,20",
        },
        .{
            .what = "though none is wanted between them",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;column-fill:auto;height:55px"><div t=a style="padding-bottom:10px"><div t=p style="height:30px"></div><div t=q style="height:20px;break-before:avoid"></div></div></div>
            ,
            .browser = "c=0,0,320,55 | a=0,0,100,55 + 110,0,100,30 | p=0,0,100,30 | q=110,0,100,20",
        },
        .{
            .what = "below one box: the padding alone",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;column-fill:auto;height:55px"><div t=a style="padding-bottom:10px"><div t=p style="height:50px"></div></div></div>
            ,
            .browser = "c=0,0,320,55 | a=0,0,100,50 + 110,0,100,10 | p=0,0,100,50",
        },
        .{
            .what = "a margin above the padding",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;column-fill:auto;height:55px"><div t=a style="padding-bottom:10px"><div t=p style="height:30px"></div><div t=q style="height:10px;margin-bottom:10px"></div></div></div>
            ,
            .browser = "c=0,0,320,55 | a=0,0,100,55 + 110,0,100,30 | p=0,0,100,30 | q=110,0,100,10",
        },
        .{
            .what = "below two lines",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;column-fill:auto;height:45px"><div t=a style="padding-bottom:10px"><div t=b style="">A<br>A</div></div></div>
            ,
            .browser = "c=0,0,320,45 | a=0,0,100,45 + 110,0,100,30 | b=0,0,100,45 + 110,0,100,20",
        },
        .{
            .what = "below five lines",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;column-fill:auto;height:105px"><div t=a style="padding-bottom:10px"><div t=b style="">A<br>A<br>A<br>A<br>A</div></div></div>
            ,
            .browser = "c=0,0,320,105 | a=0,0,100,105 + 110,0,100,50 | b=0,0,100,105 + 110,0,100,40",
        },
        .{
            .what = "below lines that began in another column",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;column-fill:auto;height:105px"><div t=a style="padding-bottom:10px"><div t=b style="">A<br>A<br>A<br>A<br>A<br>A<br>A<br>A<br>A<br>A</div></div></div>
            ,
            .browser = "c=0,0,320,105 | a=0,0,100,105 + 110,0,100,100 + 220,0,100,10 | b=0,0,100,105 + 110,0,100,100",
        },
        .{
            .what = "its own two lines",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;column-fill:auto;height:45px"><div t=a style="padding-bottom:10px">A<br>A</div></div>
            ,
            .browser = "c=0,0,320,45 | a=0,0,100,45 + 110,0,100,30",
        },
        .{
            .what = "its own lines, which began in another column",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;column-fill:auto;height:105px"><div t=a style="padding-bottom:10px">A<br>A<br>A<br>A<br>A<br>A<br>A<br>A<br>A<br>A</div></div>
            ,
            .browser = "c=0,0,320,105 | a=0,0,100,105 + 110,0,100,105 + 220,0,100,50",
        },
        .{
            .what = "three orphans and three widows cannot be had",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;column-fill:auto;height:105px"><div t=a style="padding-bottom:10px;orphans:3;widows:3">A<br>A<br>A<br>A<br>A</div></div>
            ,
            .browser = "c=0,0,320,105 | a=0,0,100,105 + 110,0,100,30",
        },
        .{
            .what = "the box goes on where one in it ends",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;column-fill:auto;height:55px"><div t=x style="height:10px"></div><div t=a style="padding-bottom:10px"><div t=p style="height:20px"></div><div t=q style="height:20px"></div></div></div>
            ,
            .browser = "c=0,0,320,55 | x=0,0,100,10 | a=0,10,100,45 + 110,0,100,30 | p=0,10,100,20 | q=110,0,100,20",
        },
        .{
            .what = "no break after two lines: one is made between them",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;column-fill:auto;height:45px"><div t=e style="break-after:avoid">A<br>A</div><div t=f style="height:30px;overflow:hidden"></div></div>
            ,
            .browser = "c=0,0,320,45 | e=0,0,100,45 + 110,0,100,20 | f=220,0,100,30",
        },
        .{
            .what = "... after three",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;column-fill:auto;height:65px"><div t=e style="break-after:avoid">A<br>A<br>A</div><div t=f style="height:30px;overflow:hidden"></div></div>
            ,
            .browser = "c=0,0,320,65 | e=0,0,100,65 + 110,0,100,20 | f=110,20,100,30",
        },
        .{
            .what = "... after four",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;column-fill:auto;height:85px"><div t=e style="break-after:avoid">A<br>A<br>A<br>A</div><div t=f style="height:30px;overflow:hidden"></div></div>
            ,
            .browser = "c=0,0,320,85 | e=0,0,100,85 + 110,0,100,40 | f=110,40,100,30",
        },
        .{
            .what = "... in a box",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;column-fill:auto;height:45px"><div t=o style="break-after:avoid"><div t=e style="">A<br>A</div></div><div t=f style="height:30px;overflow:hidden"></div></div>
            ,
            .browser = "c=0,0,320,45 | o=0,0,100,45 + 110,0,100,20 | e=0,0,100,45 + 110,0,100,20 | f=220,0,100,30",
        },
        .{
            .what = "... after lines that began in another column",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;column-fill:auto;height:45px"><div t=e style="break-after:avoid">A<br>A<br>A<br>A<br>A</div><div t=f style="height:30px;overflow:hidden"></div></div>
            ,
            .browser = "c=0,0,320,45 | e=0,0,100,45 + 110,0,100,45 + 220,0,100,20 | f=330,0,100,30",
        },
        .{
            .what = "... after one",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;column-fill:auto;height:25px"><div t=e style="break-after:avoid">A</div><div t=f style="height:30px;overflow:hidden"></div></div>
            ,
            .browser = "c=0,0,320,25 | e=0,0,100,20 | f=110,0,100,30",
        },
        .{
            .what = "below boxes that began in another column",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;column-fill:auto;height:55px"><div t=a style="padding-bottom:20px"><div t=p style="height:40px;overflow:hidden"></div><div t=q style="height:20px;overflow:hidden"></div><div t=r style="height:20px;overflow:hidden"></div></div></div>
            ,
            .browser = "c=0,0,320,55 | a=0,0,100,55 + 110,0,100,55 + 220,0,100,40 | p=0,0,100,40 | q=110,0,100,20 | r=220,0,100,20",
        },
        .{
            .what = "no break after a box that began in another column",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;column-fill:auto;height:55px"><div t=o style="break-after:avoid"><div t=p style="height:40px;overflow:hidden"></div><div t=q style="height:20px;overflow:hidden"></div><div t=r style="height:20px;overflow:hidden"></div></div><div t=z style="height:30px;overflow:hidden"></div></div>
            ,
            .browser = "c=0,0,320,55 | o=0,0,100,55 + 110,0,100,40 | p=0,0,100,40 | q=110,0,100,20 | r=110,20,100,20 | z=220,0,100,30",
        },
        .{
            .what = "below a box in it that did",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;column-fill:auto;height:55px"><div t=a style="padding-bottom:20px"><div t=o style=""><div t=p style="height:40px;overflow:hidden"></div><div t=q style="height:20px;overflow:hidden"></div><div t=r style="height:20px;overflow:hidden"></div></div></div></div>
            ,
            .browser = "c=0,0,320,55 | a=0,0,100,55 + 110,0,100,40 + 220,0,100,20 | o=0,0,100,55 + 110,0,100,40 | p=0,0,100,40 | q=110,0,100,20 | r=110,20,100,20",
        },
        .{
            .what = "one that a box across has parted",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;column-fill:auto;height:65px"><div t=o style="break-after:avoid"><div t=s style="height:10px;column-span:all"></div><div t=q style="height:20px;overflow:hidden"></div><div t=r style="height:20px;overflow:hidden"></div></div><div t=z style="height:30px;overflow:hidden"></div></div>
            ,
            .browser = "c=0,0,320,65 | o=0,0,100,0 + 0,10,100,40 | s=0,0,320,10 | q=0,10,100,20 | r=0,30,100,20 | z=110,10,100,30",
        },
        .{
            .what = "a box in one that began in another column",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;column-fill:auto;height:55px"><div t=o style="break-after:avoid"><div t=p style="height:40px;overflow:hidden"></div><div t=q style=""><div t=x style="height:20px;overflow:hidden"></div><div t=y style="height:20px;overflow:hidden"></div></div></div><div t=z style="height:30px;overflow:hidden"></div></div>
            ,
            .browser = "c=0,0,320,55 | o=0,0,100,55 + 110,0,100,40 | p=0,0,100,40 | q=110,0,100,40 | x=110,0,100,20 | y=110,20,100,20 | z=220,0,100,30",
        },
        .{
            .what = "not in a box below a margin",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:60px;column-fill:auto"><div t=x style="height:30px"></div><div t=o style="height:50px;break-inside:avoid;margin-top:20px"></div><div t=z style="height:10px"></div></div>
            ,
            .browser = "c=0,0,320,60 | x=0,0,100,30 | o=110,0,100,50 | z=110,50,100,10",
        },
        .{
            .what = "not between three boxes, the last of which may be parted",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:60px;column-fill:auto"><div t=x style="height:30px"></div><div t=o style="height:50px;break-inside:avoid"></div><div t=y style="height:5px;break-before:avoid"></div><div t=z style="height:30px;break-before:avoid"></div></div>
            ,
            .browser = "c=0,0,320,60 | x=0,0,100,30 | o=110,0,100,50 | y=110,50,100,5 | z=110,55,100,5 + 220,0,100,25",
        },
        .{
            .what = "not before one that has no room: before the one above it",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:60px;column-fill:auto"><div t=w style="height:40px"></div><div t=x style="">A</div><div t=z style="height:30px;break-before:avoid"></div></div>
            ,
            .browser = "c=0,0,320,60 | w=0,0,100,40 | x=110,0,100,20 | z=110,20,100,30",
        },
        .{
            .what = "in one that may be parted, where none is wanted before it",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:60px;column-fill:auto"><div t=w style="height:10px"></div><div t=x style="break-inside:avoid"><div t=a style="height:20px"></div><div t=b style="height:20px"></div></div><div t=z style="height:30px;break-before:avoid"></div></div>
            ,
            .browser = "c=0,0,320,60 | w=0,0,100,10 | x=0,10,100,40 | a=0,10,100,20 | b=0,30,100,20 | z=0,50,100,10 + 110,0,100,20",
        },
    });
}

test "balanced columns are higher where one would end where it should not (CSS Multicol 1 7.1)" {
    // Of 19 pages the three are alike on 1; Chrome and Firefox on 9 more.
    try test_page.expectPieces(&.{
        .{
            .what = "a margin at the top that is higher than the column would be",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:5;column-gap:15px"><div t=a style="margin-top:20px;height:10px"></div></div>
            ,
            .browser = "c=0,0,400,30 | a=0,20,68,10",
        },
        .{
            .what = "... and a higher box",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:5;column-gap:15px"><div t=a style="margin-top:20px;height:40px"></div></div>
            ,
            .browser = "c=0,0,400,24 | a=0,20,68,4 + 83,0,68,24 + 166,0,68,12",
        },
        .{
            .what = "a higher margin",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:5;column-gap:15px"><div t=a style="margin-top:30px;height:50px"></div></div>
            ,
            .browser = "c=0,0,400,32 | a=0,30,68,2 + 83,0,68,32 + 166,0,68,16",
        },
        .{
            .what = "a box that is not to be parted, which a box across has parted",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px"><div t=f style="break-inside:avoid"><div t=s style="height:10px;column-span:all"></div><div t=h style="height:60px"></div></div></div>
            ,
            .browser = "c=0,0,320,30 | f=0,0,100,0 + 0,10,100,20 + 110,10,100,20 + 220,10,100,20 | s=0,0,320,10 | h=0,10,100,20 + 110,10,100,20 + 220,10,100,20",
        },
        .{
            .what = "one that is higher than there is room for",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:40px"><div t=f style="break-inside:avoid"><div t=h style="height:100px"></div></div></div>
            ,
            .browser = "c=0,0,320,40 | f=0,0,100,40 + 110,0,100,40 + 220,0,100,20 | h=0,0,100,40 + 110,0,100,40 + 220,0,100,20",
        },
        .{
            .what = "... among others",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:60px"><div t=a style="height:10px"></div><div t=f style="break-inside:avoid"><div t=h style="height:100px"></div></div><div t=z style="height:30px"></div></div>
            ,
            .browser = "c=0,0,320,60 | a=0,0,100,10 | f=110,0,100,60 + 220,0,100,40 | h=110,0,100,60 + 220,0,100,40 | z=220,40,100,20 + 330,0,100,10",
        },
        .{
            .what = "the columns are as high as a padding",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px"><div t=a style="height:5px;padding:10px"></div></div>
            ,
            .browser = "c=0,0,320,10 | a=0,0,100,10 + 110,0,100,5 + 220,0,100,10",
        },
        .{
            .what = "... and as a border",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px"><div t=a style="border-bottom:20px solid"><div t=p style="height:10px"></div></div></div>
            ,
            .browser = "c=0,0,320,30 | a=0,0,100,30 | p=0,0,100,10",
        },
        .{
            .what = "what is below a height lacks something too",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:5;column-gap:10px;width:320px"><div t=a style="height:10px"></div><div t=b style="height:85px"></div><div t=d style="height:50px;border:14px solid"></div></div>
            ,
            .browser = "c=0,0,320,43.391 | a=0,0,56,10 | b=0,10,56,33.391 + 66,0,56,43.391 + 132,0,56,8.219 | d=132,8.219,56,35.172 + 198,0,56,42.828",
        },
        .{
            .what = "... in the third of four columns",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:4;column-gap:10px;width:320px"><div t=a style="height:30px"></div><div t=b style="height:50px;border:7px solid"></div><div t=d style="height:50px;border:7px solid"></div><div t=e style="height:40px"></div></div>
            ,
            .browser = "c=0,0,320,54.5 | a=0,0,72.5,30 | b=0,30,72.5,24.5 + 82.5,0,72.5,39.5 | d=82.5,39.5,72.5,15 + 165,0,72.5,49 | e=165,49,72.5,5.5 + 247.5,0,72.5,34.5",
        },
        .{
            .what = "the line below a margin",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:2;column-gap:20px;width:220px"><div t=a style="height:60px;overflow:hidden"></div><div t=b style="height:50px;overflow:hidden"></div><div t=h style="margin-top:15px;">A</div></div>
            ,
            .browser = "c=0,0,220,85 | a=0,0,100,60 | b=120,0,100,50 | h=120,65,100,20",
        },
        .{
            .what = "... in a border",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:2;column-gap:20px;width:220px"><div t=a style="height:60px;overflow:hidden"></div><div t=b style="height:50px;overflow:hidden"></div><div t=h style="margin-top:15px;border:3px solid">A</div></div>
            ,
            .browser = "c=0,0,220,91 | a=0,0,100,60 | b=120,0,100,50 | h=120,65,100,26",
        },
        .{
            .what = "two lines in a border",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:2;column-gap:20px;width:220px"><div t=a style="height:60px;overflow:hidden"></div><div t=b style="height:50px;overflow:hidden"></div><div t=h style="margin-top:15px;border:3px solid">A<br>A</div></div>
            ,
            .browser = "c=0,0,220,110 | a=0,0,100,60 | b=0,60,100,50 | h=120,0,100,46",
        },
        .{
            .what = "a height in a border",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:2;column-gap:20px;width:220px"><div t=a style="height:60px;overflow:hidden"></div><div t=b style="height:50px;overflow:hidden"></div><div t=h style="margin-top:15px;height:20px;border:3px solid"></div></div>
            ,
            .browser = "c=0,0,220,91 | a=0,0,100,60 | b=120,0,100,50 | h=120,65,100,26",
        },
        .{
            .what = "a line in two borders",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:2;column-gap:20px;width:220px"><div t=a style="height:60px;overflow:hidden"></div><div t=b style="height:50px;overflow:hidden"></div><div t=h style="margin-top:15px;border:3px solid"><div t=k style="border:2px solid">A</div></div></div>
            ,
            .browser = "c=0,0,220,95 | a=0,0,100,60 | b=120,0,100,50 | h=120,65,100,30 | k=123,68,94,24",
        },
        .{
            .what = "a row of items in a border",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:2;column-gap:20px;width:220px"><div t=a style="height:60px;overflow:hidden"></div><div t=b style="height:50px;overflow:hidden"></div><div t=h style="margin-top:15px;border:3px solid;display:flex"><div t=k style="height:20px;overflow:hidden;width:10px"></div><div t=l style="height:10px;width:10px"></div></div></div>
            ,
            .browser = "c=0,0,220,91 | a=0,0,100,60 | b=120,0,100,50 | h=120,65,100,26 | k=123,68,10,20 | l=133,68,10,10",
        },
        .{
            .what = "lines of the second box go along with its border",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:4;column-gap:15px;padding:1px"><div t=a style="height:40px"></div><div t=b style="margin-top:20px"><div t=d style="overflow:hidden;height:30px"></div><div t=e style="border:3px solid;position:relative">AA<br>BB</div><div t=f style="margin-top:10px;padding:5px;widows:2;line-height:15px">AA<br>BBB<br>AAAA</div></div><div t=g style="height:20px"></div><div t=h style="orphans:1;line-height:25px">A</div></div>
            ,
            .browser = "c=0,0,400,75 | a=1,1,88.25,40 | b=104.25,1,88.25,73 + 207.5,1,88.25,73 + 310.75,1,88.25,20 | d=104.25,1,88.25,30 | e=104.25,31,88.25,43 + 207.5,1,88.25,23 | f=207.5,34,88.25,40 + 310.75,1,88.25,20 | g=310.75,21,88.25,20 | h=310.75,41,88.25,25",
        },
        .{
            .what = "lines below a margin",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:4;column-gap:15px"><div t=a style="margin-top:15px">A<br>A<br>A<br>A</div></div>
            ,
            .browser = "c=0,0,400,55 | a=0,15,88.75,40 + 103.75,0,88.75,40",
        },
        .{
            .what = "a height without a padding",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:4;column-gap:15px"><div t=a style="margin-top:15px;height:10px"></div></div>
            ,
            .browser = "c=0,0,400,20 | a=0,15,88.75,5 + 103.75,0,88.75,5",
        },
    });
}

test "what each column lacks: a height with what is below it, a line, a border (CSS Multicol 1 7.1)" {
    // Of 18 pages the three are alike on none; Chrome and Firefox on 2 more.
    try test_page.expectPieces(&.{
        .{
            .what = "as found",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:4;column-gap:0px"><div t=a style="height:65px"></div><table t=b style="border-spacing:2px;margin-top:15px"><tbody t=d><tr t=e><td t=f style="padding:0"><div t=g style="height:25px"></div></td></tr><tr t=i><td t=j style="padding:0">A<br>A<br>A</td><td t=k style="padding:0">A<br>A<br>A<br>A<br>A</td></tr><tr t=l><td t=m style="padding:0"><div t=n style="height:15px"></div></td><td t=o style="padding:0"><div t=p style="height:45px"></div></td></tr></tbody></table><div t=q style="padding:5px;height:45px;margin-top:5px"></div></div>
            ,
            .browser = "c=0,0,400,89 | a=0,0,100,65 | b=0,80,26,9 + 100,0,26,89 + 200,0,26,89 | d=2,82,22,7 + 102,0,22,89 + 202,0,22,87 | e=2,82,22,7 + 102,0,22,18 | f=2,82,10,7 + 102,0,10,18 | g=2,82,10,7 + 102,0,10,18 | i=102,20,22,69 + 202,0,22,40 | j=102,20,10,69 + 202,0,10,40 | k=114,20,10,69 + 214,0,10,40 | l=202,42,22,45 | m=202,42,10,45 | n=202,57,10,15 | o=214,42,10,45 | p=214,42,10,45 | q=300,0,100,55",
        },
        .{
            .what = "q without padding, 55 high",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:4;column-gap:0px"><div t=a style="height:65px"></div><table t=b style="border-spacing:2px;margin-top:15px"><tbody t=d><tr t=e><td t=f style="padding:0"><div t=g style="height:25px"></div></td></tr><tr t=i><td t=j style="padding:0">A<br>A<br>A</td><td t=k style="padding:0">A<br>A<br>A<br>A<br>A</td></tr><tr t=l><td t=m style="padding:0"><div t=n style="height:15px"></div></td><td t=o style="padding:0"><div t=p style="height:45px"></div></td></tr></tbody></table><div t=q style="height:55px;margin-top:5px"></div></div>
            ,
            .browser = "c=0,0,400,89 | a=0,0,100,65 | b=0,80,26,9 + 100,0,26,89 + 200,0,26,89 | d=2,82,22,7 + 102,0,22,89 + 202,0,22,87 | e=2,82,22,7 + 102,0,22,18 | f=2,82,10,7 + 102,0,10,18 | g=2,82,10,7 + 102,0,10,18 | i=102,20,22,69 + 202,0,22,40 | j=102,20,10,69 + 202,0,10,40 | k=114,20,10,69 + 214,0,10,40 | l=202,42,22,45 | m=202,42,10,45 | n=202,57,10,15 | o=214,42,10,45 | p=214,42,10,45 | q=300,0,100,55",
        },
        .{
            .what = "k of three lines",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:4;column-gap:0px"><div t=a style="height:65px"></div><table t=b style="border-spacing:2px;margin-top:15px"><tbody t=d><tr t=e><td t=f style="padding:0"><div t=g style="height:25px"></div></td></tr><tr t=i><td t=j style="padding:0">A<br>A<br>A</td><td t=k style="padding:0">A<br>A<br>A</td></tr><tr t=l><td t=m style="padding:0"><div t=n style="height:15px"></div></td><td t=o style="padding:0"><div t=p style="height:45px"></div></td></tr></tbody></table><div t=q style="padding:5px;height:45px;margin-top:5px"></div></div>
            ,
            .browser = "c=0,0,400,69.5 | a=0,0,100,65 | b=100,0,26,69.5 + 200,0,26,69 | d=102,2,22,67.5 + 202,0,22,67 | e=102,2,22,25 | f=102,2,10,25 | g=102,2,10,25 | i=102,29,22,40.5 + 202,0,22,20 | j=102,29,10,40.5 + 202,0,10,20 | k=114,29,10,40.5 + 214,0,10,20 | l=202,22,22,45 | m=202,22,10,45 | n=202,37,10,15 | o=214,22,10,45 | p=214,22,10,45 | q=300,0,100,55",
        },
        .{
            .what = "a flex row",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:4;column-gap:0px"><div t=a style="height:65px"></div><div t=b style="margin-top:15px"><div t=e style="height:29px"></div><div t=i style="display:flex"><div t=j>A<br>A<br>A</div><div t=k>A<br>A<br>A<br>A<br>A</div></div><div t=l style="height:49px"></div></div><div t=q style="padding:5px;height:45px;margin-top:5px"></div></div>
            ,
            .browser = "c=0,0,400,89 | a=0,0,100,65 | b=0,80,100,9 + 100,0,100,89 + 200,0,100,89 | e=0,80,100,9 + 100,0,100,20 | i=100,20,100,69 + 200,0,100,40 | j=100,20,10,69 + 200,0,10,40 | k=110,20,10,69 + 210,0,10,40 | l=200,40,100,49 | q=300,0,100,55",
        },
        .{
            .what = "a flex row, j of two lines",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:4;column-gap:0px"><div t=a style="height:65px"></div><div t=b style="margin-top:15px"><div t=e style="height:29px"></div><div t=i style="display:flex"><div t=j>A<br>A</div><div t=k>A<br>A<br>A<br>A<br>A</div></div><div t=l style="height:49px"></div></div><div t=q style="padding:5px;height:45px;margin-top:5px"></div></div>
            ,
            .browser = "c=0,0,400,89 | a=0,0,100,65 | b=0,80,100,9 + 100,0,100,89 + 200,0,100,89 | e=0,80,100,9 + 100,0,100,20 | i=100,20,100,69 + 200,0,100,40 | j=100,20,10,69 + 200,0,10,40 | k=110,20,10,69 + 210,0,10,40 | l=200,40,100,49 | q=300,0,100,55",
        },
        .{
            .what = "a block of three lines",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:4;column-gap:0px"><div t=a style="height:65px"></div><div t=b style="margin-top:15px"><div t=e style="height:29px"></div><div t=j>A<br>A<br>A</div><div t=l style="height:89px"></div></div><div t=q style="padding:5px;height:45px;margin-top:5px"></div></div>
            ,
            .browser = "c=0,0,400,89 | a=0,0,100,65 | b=0,80,100,9 + 100,0,100,89 + 200,0,100,80 | e=0,80,100,9 + 100,0,100,20 | j=100,20,100,60 | l=100,80,100,9 + 200,0,100,80 | q=300,0,100,55",
        },
        .{
            .what = "a block of five lines",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:4;column-gap:0px"><div t=a style="height:65px"></div><div t=b style="margin-top:15px"><div t=e style="height:29px"></div><div t=j>A<br>A<br>A<br>A<br>A</div><div t=l style="height:49px"></div></div><div t=q style="padding:5px;height:45px;margin-top:5px"></div></div>
            ,
            .browser = "c=0,0,400,89 | a=0,0,100,65 | b=0,80,100,9 + 100,0,100,89 + 200,0,100,89 | e=0,80,100,9 + 100,0,100,20 | j=100,20,100,69 + 200,0,100,40 | l=200,40,100,49 | q=300,0,100,55",
        },
        .{
            .what = "a block of five lines, q without padding",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:4;column-gap:0px"><div t=a style="height:65px"></div><div t=b style="margin-top:15px"><div t=e style="height:29px"></div><div t=j>A<br>A<br>A<br>A<br>A</div><div t=l style="height:49px"></div></div><div t=q style="height:55px;margin-top:5px"></div></div>
            ,
            .browser = "c=0,0,400,89 | a=0,0,100,65 | b=0,80,100,9 + 100,0,100,89 + 200,0,100,89 | e=0,80,100,9 + 100,0,100,20 | j=100,20,100,69 + 200,0,100,40 | l=200,40,100,49 | q=300,0,100,55",
        },
        .{
            .what = "three columns, 50 50 and 60 with a padding",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:0px;"><div t=a style="height:50px;overflow:hidden"></div><div t=b style="height:50px;overflow:hidden"></div><div t=q style="padding:5px;height:60px"></div></div>
            ,
            .browser = "c=0,0,400,63.328 | a=0,0,133.328,50 | b=133.328,0,133.328,50 | q=133.328,50,133.328,13.328 + 266.672,0,133.328,56.672",
        },
        .{
            .what = "three columns, 50 50 and 70 with a padding",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:0px;"><div t=a style="height:50px;overflow:hidden"></div><div t=b style="height:50px;overflow:hidden"></div><div t=q style="padding:5px;height:70px"></div></div>
            ,
            .browser = "c=0,0,400,70 | a=0,0,133.328,50 | b=133.328,0,133.328,50 | q=133.328,50,133.328,20 + 266.672,0,133.328,60",
        },
        .{
            .what = "three columns, 50 50 and 90 with a padding",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:0px;"><div t=a style="height:50px;overflow:hidden"></div><div t=b style="height:50px;overflow:hidden"></div><div t=q style="padding:5px;height:90px"></div></div>
            ,
            .browser = "c=0,0,400,83.328 | a=0,0,133.328,50 | b=133.328,0,133.328,50 | q=133.328,50,133.328,33.328 + 266.672,0,133.328,66.672",
        },
        .{
            .what = "three columns, 50 50 and 70 with a border below",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:0px;"><div t=a style="height:50px;overflow:hidden"></div><div t=b style="height:50px;overflow:hidden"></div><div t=q style="border-bottom:7px solid;height:70px"></div></div>
            ,
            .browser = "c=0,0,400,68 | a=0,0,133.328,50 | b=133.328,0,133.328,50 | q=133.328,50,133.328,18 + 266.672,0,133.328,59",
        },
        .{
            .what = "three columns, 50 50 and 60 with a padding above",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:0px;"><div t=a style="height:50px;overflow:hidden"></div><div t=b style="height:50px;overflow:hidden"></div><div t=q style="padding-top:7px;height:60px"></div></div>
            ,
            .browser = "c=0,0,400,67 | a=0,0,133.328,50 | b=133.328,0,133.328,50 | q=133.328,50,133.328,17 + 266.672,0,133.328,50",
        },
        .{
            .what = "three columns, 50 50 and 60 in a box with a padding below",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:0px;"><div t=a style="height:50px;overflow:hidden"></div><div t=b style="height:50px;overflow:hidden"></div><div t=p style="padding-bottom:7px"><div t=q style="height:60px"></div></div></div>
            ,
            .browser = "c=0,0,400,61.328 | a=0,0,133.328,50 | b=133.328,0,133.328,50 | p=133.328,50,133.328,11.328 + 266.672,0,133.328,55.672 | q=133.328,50,133.328,11.328 + 266.672,0,133.328,48.672",
        },
        .{
            .what = "three columns, 50 50 and 70 in a box with a padding below",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:0px;"><div t=a style="height:50px;overflow:hidden"></div><div t=b style="height:50px;overflow:hidden"></div><div t=p style="padding-bottom:7px"><div t=q style="height:70px"></div></div></div>
            ,
            .browser = "c=0,0,400,66 | a=0,0,133.328,50 | b=133.328,0,133.328,50 | p=133.328,50,133.328,16 + 266.672,0,133.328,61 | q=133.328,50,133.328,16 + 266.672,0,133.328,54",
        },
        .{
            .what = "three columns, 50 50 and 70 with a padding, a box behind",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:0px;"><div t=a style="height:50px;overflow:hidden"></div><div t=b style="height:50px;overflow:hidden"></div><div t=q style="padding:5px;height:70px"></div><div t=z style="height:20px;overflow:hidden"></div></div>
            ,
            .browser = "c=0,0,400,83.328 | a=0,0,133.328,50 | b=133.328,0,133.328,50 | q=133.328,50,133.328,33.328 + 266.672,0,133.328,46.672 | z=266.672,46.672,133.328,20",
        },
        .{
            .what = "three columns, 50 50 and 70 with a least height, a line and a padding",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:0px;"><div t=a style="height:50px;overflow:hidden"></div><div t=b style="height:50px;overflow:hidden"></div><div t=q style="min-height:70px;padding:5px">A</div></div>
            ,
            .browser = "c=0,0,400,75 | a=0,0,133.328,50 | b=133.328,0,133.328,50 | q=133.328,50,133.328,25 + 266.672,0,133.328,55",
        },
        .{
            .what = "three columns, 50 50 and a height of 60, a line and a padding",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:0px;"><div t=a style="height:50px;overflow:hidden"></div><div t=b style="height:50px;overflow:hidden"></div><div t=q style="height:60px;padding:5px">A</div></div>
            ,
            .browser = "c=0,0,400,70 | a=0,0,133.328,50 | b=133.328,0,133.328,50 | q=266.672,0,133.328,70",
        },
    });
}

test "margins at a break are gone, but behind one that is asked for (CSS Fragmentation 3 5.2)" {
    // Of 21 pages the three are alike on 6; Chrome and Firefox on 1 more, Chrome and Safari on 4, Firefox and Safari on 8.
    try test_page.expectPieces(&.{
        .{
            .what = "margins between",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2"><div t=a style="height:20px"></div><div t=b style="height:20px;margin-top:10px"></div><div t=d style="height:20px;margin-top:10px"></div><div t=e style="height:20px;margin-top:10px"></div></div>
            ,
            .browser = "c=0,0,220,55 | a=0,0,100,20 | b=0,30,100,20 | d=120,0,100,20 | e=120,30,100,20",
        },
        .{
            .what = "a margin at the break",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2;height:60px;column-fill:auto"><div t=a style="height:50px"></div><div t=b style="height:20px;margin-top:30px"></div></div>
            ,
            .browser = "c=0,0,220,60 | a=0,0,100,50 | b=120,0,100,20",
        },
        .{
            .what = "a margin that reaches the end",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2;height:60px;column-fill:auto"><div t=a style="height:50px;margin-bottom:10px"></div><div t=b style="height:20px;margin-top:5px"></div></div>
            ,
            .browser = "c=0,0,220,60 | a=0,0,100,50 | b=120,0,100,20",
        },
        .{
            .what = "the first margin",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2"><div t=a style="height:20px;margin-top:10px"></div><div t=b style="height:20px"></div></div>
            ,
            .browser = "c=0,0,220,25 | a=0,10,100,15 + 120,0,100,5 | b=120,5,100,20",
        },
        .{
            .what = "the last margin",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2"><div t=a style="height:20px"></div><div t=b style="height:20px;margin-bottom:10px"></div></div>
            ,
            .browser = "c=0,0,220,25 | a=0,0,100,20 | b=0,20,100,5 + 120,0,100,15",
        },
        .{
            .what = "paragraphs",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2"><div t=a style="margin:20px 0">a0<br>a1</div><div t=b style="margin:20px 0">b0<br>b1</div><div t=d style="margin:20px 0">d0<br>d1</div></div>
            ,
            .browser = "c=0,0,220,100 | a=0,20,100,40 | b=120,0,100,40 | d=120,60,100,40",
        },
        .{
            .what = "a margin through a box",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2;height:60px;column-fill:auto"><div t=a style="height:50px"></div><div t=o><div t=b style="height:20px;margin-top:30px"></div></div></div>
            ,
            .browser = "c=0,0,220,60 | a=0,0,100,50 | o=120,0,100,20 | b=120,0,100,20",
        },
        .{
            .what = "a negative margin",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2;height:60px;column-fill:auto"><div t=a style="height:50px"></div><div t=b style="height:30px;margin-top:-10px"></div></div>
            ,
            .browser = "c=0,0,220,60 | a=0,0,100,50 | b=0,40,100,20 + 120,0,100,10",
        },
        .{
            .what = "a margin that is cut off",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:60px;column-fill:auto"><div t=x style="height:50px"></div><div t=o style="height:20px;margin-top:20px"></div><div t=z style="height:10px"></div></div>
            ,
            .browser = "c=0,0,320,60 | x=0,0,100,50 | o=110,0,100,20 | z=110,20,100,10",
        },
        .{
            .what = "one that an empty box is in",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:60px;column-fill:auto"><div t=x style="height:50px;margin-bottom:20px"></div><div t=o style="height:0px"></div><div t=z style="height:10px"></div></div>
            ,
            .browser = "c=0,0,320,60 | x=0,0,100,50 | o=110,0,100,0 | z=110,0,100,10",
        },
        .{
            .what = "the margin above a break that is asked for ends with the column (Firefox; 50 in Chrome and Safari)",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:2;column-gap:20px;width:220px"><div t=a style="height:30px;margin-bottom:20px"></div><div t=d style="height:10px;break-before:column"></div></div>
            ,
            .browser = "c=0,0,220,30 | a=0,0,100,30 | d=120,0,100,10",
        },
        .{
            .what = "... in a box that goes on (all three)",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:2;column-gap:20px;width:220px"><div t=o style=""><div t=a style="height:30px;margin-bottom:20px"></div><div t=d style="height:10px;break-before:column"></div></div></div>
            ,
            .browser = "c=0,0,220,30 | o=0,0,100,30 + 120,0,100,10 | a=0,0,100,30 | d=120,0,100,10",
        },
        .{
            .what = "... of the last box in one, which asks for it (Firefox and Safari; 50 in Chrome)",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:2;column-gap:20px;width:220px"><div t=o style=""><div t=a style="height:30px;margin-bottom:20px;break-after:column"></div></div><div t=d style="height:10px"></div></div>
            ,
            .browser = "c=0,0,220,30 | o=0,0,100,30 | a=0,0,100,30 | d=120,0,100,10",
        },
        .{
            .what = "margins on both sides: the one below is kept (Chrome; neither Firefox nor Safari keeps it)",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:2;column-gap:20px;width:220px"><div t=a style="height:30px;margin-bottom:20px"></div><div t=d style="height:10px;break-before:column;margin-top:10px"></div></div>
            ,
            .browser = "c=0,0,220,30 | a=0,0,100,30 | d=120,10,100,10",
        },
        .{
            .what = "the columns are not higher for it (Firefox and Safari; 95 in Chrome)",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px"><div t=a style="height:75px;margin-bottom:20px;break-after:column"></div><div t=d style="padding:1px">A<br>A<br>A<br>A<br>A<br>A<br>A</div></div>
            ,
            .browser = "c=0,0,320,81 | a=0,0,100,75 | d=110,0,100,81 + 220,0,100,61",
        },
        .{
            .what = "one behind it is kept where the box below has room (Chrome; neither Firefox nor Safari keeps it)",
            .in = "line-height:12px",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:60px;column-fill:auto"><p t=p style="margin:0">ccc</p><div t=u style="margin:10px 0;break-inside:avoid;break-before:column">AA<br>AA<br>AA<br>AA</div></div>
            ,
            .browser = "c=0,0,300,60 | p=0,0,100,12 | u=100,10,100,48",
        },
        .{
            .what = "... and goes where it has none: no box that is to be kept together is parted for it (Firefox and Safari; Chrome parts it)",
            .in = "line-height:12px",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:60px;column-fill:auto"><p t=p style="margin:0">ccc</p><div t=u style="margin:10px 0;break-inside:avoid;break-before:column;height:60px"></div></div>
            ,
            .browser = "c=0,0,300,60 | p=0,0,100,12 | u=100,0,100,60",
        },
        .{
            .what = "... with a box in it",
            .in = "line-height:12px",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:60px;column-fill:auto"><p t=p style="margin:0">ccc</p><div t=u style="margin:10px 0;break-inside:avoid;break-before:column"><div t=l style="height:60px"></div></div></div>
            ,
            .browser = "c=0,0,300,60 | p=0,0,100,12 | u=100,0,100,60 | l=100,0,100,60",
        },
        .{
            .what = "... with lines in it",
            .in = "line-height:12px",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:60px;column-fill:auto"><p t=p style="margin:0">ccc</p><div t=u style="margin:10px 0;break-inside:avoid;break-before:column">AA<br>AA<br>AA<br>AA<br>AA</div></div>
            ,
            .browser = "c=0,0,300,60 | p=0,0,100,12 | u=100,0,100,60",
        },
        .{
            .what = "... with something below it (Firefox)",
            .in = "line-height:12px",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:60px;column-fill:auto"><p t=p style="margin:0">ccc</p><div t=u style="margin:10px 0;break-inside:avoid;break-before:column">AA<br>AA<br>AA<br>AA<br>AA</div><div t=z style="height:20px"></div></div>
            ,
            .browser = "c=0,0,300,60 | p=0,0,100,12 | u=100,0,100,60 | z=200,0,100,20",
        },
        .{
            .what = "... and no column is left empty for it (Firefox and Safari; in Chrome one is)",
            .in = "line-height:12px",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:60px;column-fill:auto"><p t=p style="margin:0">ccc</p><div t=u style="margin:10px 0;break-before:column;height:60px;overflow:hidden"></div></div>
            ,
            .browser = "c=0,0,300,60 | p=0,0,100,12 | u=100,0,100,60",
        },
    });
}

test "breaks that are asked for, and those that are not wanted (CSS Fragmentation 3 3.1, 3.2)" {
    // Of 17 pages the three are alike on 8; Chrome and Firefox on 2 more, Chrome and Safari on 4.
    try test_page.expectPieces(&.{
        .{
            .what = "before",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2;height:60px;column-fill:auto"><div t=a style="height:10px"></div><div t=b style="height:10px;break-before:column"></div><div t=d style="height:10px"></div></div>
            ,
            .browser = "c=0,0,220,60 | a=0,0,100,10 | b=120,0,100,10 | d=120,10,100,10",
        },
        .{
            .what = "after",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2;height:60px;column-fill:auto"><div t=a style="height:10px;break-after:column"></div><div t=b style="height:10px"></div></div>
            ,
            .browser = "c=0,0,220,60 | a=0,0,100,10 | b=120,0,100,10",
        },
        .{
            .what = "before, with a margin",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2;height:60px;column-fill:auto"><div t=a style="height:10px"></div><div t=b style="height:10px;break-before:column;margin-top:10px"></div></div>
            ,
            .browser = "c=0,0,220,60 | a=0,0,100,10 | b=120,10,100,10",
        },
        .{
            .what = "before, balanced",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2"><div t=a style="height:10px"></div><div t=b style="height:30px;break-before:column"></div><div t=d style="height:30px"></div></div>
            ,
            .browser = "c=0,0,220,60 | a=0,0,100,10 | b=120,0,100,30 | d=120,30,100,30",
        },
        .{
            .what = "before twice",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2"><div t=a style="height:10px"></div><div t=b style="height:10px;break-before:column"></div><div t=d style="height:30px;break-before:column"></div></div>
            ,
            .browser = "c=0,0,220,30 | a=0,0,100,10 | b=120,0,100,10 | d=240,0,100,30",
        },
        .{
            .what = "before three times, balanced",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:3;width:340px"><div t=a style="height:40px"></div><div t=b style="height:10px;break-before:column"></div><div t=d style="height:30px"></div></div>
            ,
            .browser = "c=0,0,340,40 | a=0,0,100,40 | b=120,0,100,10 | d=120,10,100,30",
        },
        .{
            .what = "before the first",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2;height:60px;column-fill:auto"><div t=a style="height:10px;break-before:column"></div><div t=b style="height:10px"></div></div>
            ,
            .browser = "c=0,0,220,60 | a=0,0,100,10 | b=0,10,100,10",
        },
        .{
            .what = "before the first in a box",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2;height:60px;column-fill:auto"><div t=a style="height:10px"></div><div t=o><div t=b style="height:10px;break-before:column"></div></div></div>
            ,
            .browser = "c=0,0,220,60 | a=0,0,100,10 | o=120,0,100,10 | b=120,0,100,10",
        },
        .{
            .what = "not in it",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2"><div t=a style="height:20px"></div><div t=b style="height:40px;break-inside:avoid"></div><div t=d style="height:20px"></div></div>
            ,
            .browser = "c=0,0,220,60 | a=0,0,100,20 | b=0,20,100,40 | d=120,0,100,20",
        },
        .{
            .what = "not in it, filled",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2;height:60px;column-fill:auto"><div t=a style="height:40px"></div><div t=b style="height:40px;break-inside:avoid"></div><div t=d style="height:10px"></div></div>
            ,
            .browser = "c=0,0,220,60 | a=0,0,100,40 | b=120,0,100,40 | d=120,40,100,10",
        },
        .{
            .what = "not in it, and it is too high",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2;height:60px;column-fill:auto"><div t=a style="height:40px"></div><div t=b style="height:80px;break-inside:avoid"></div><div t=d style="height:10px"></div></div>
            ,
            .browser = "c=0,0,220,60 | a=0,0,100,40 | b=120,0,100,60 + 240,0,100,20 | d=240,20,100,10",
        },
        .{
            .what = "not in lines",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2;height:60px;column-fill:auto"><div t=a style="height:30px"></div><div t=b style="break-inside:avoid">b0<br>b1</div></div>
            ,
            .browser = "c=0,0,220,60 | a=0,0,100,30 | b=120,0,100,40",
        },
        .{
            .what = "not in a column of it",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2;height:60px;column-fill:auto"><div t=a style="height:40px"></div><div t=b style="height:40px;break-inside:avoid-column"></div></div>
            ,
            .browser = "c=0,0,220,60 | a=0,0,100,40 | b=120,0,100,40",
        },
        .{
            .what = "not in a page of it",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2;height:60px;column-fill:auto"><div t=a style="height:40px"></div><div t=b style="height:40px;break-inside:avoid-page"></div></div>
            ,
            .browser = "c=0,0,220,60 | a=0,0,100,40 | b=0,40,100,20 + 120,0,100,20",
        },
        .{
            .what = "not after",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2;height:60px;column-fill:auto"><div t=a style="height:20px"></div><div t=b style="height:35px;break-after:avoid"></div><div t=d style="height:20px"></div></div>
            ,
            .browser = "c=0,0,220,60 | a=0,0,100,20 | b=0,20,100,35 | d=0,55,100,5 + 120,0,100,15",
        },
        .{
            .what = "not before",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2;height:60px;column-fill:auto"><div t=a style="height:20px"></div><div t=b style="height:35px"></div><div t=d style="height:20px;break-before:avoid"></div></div>
            ,
            .browser = "c=0,0,220,60 | a=0,0,100,20 | b=0,20,100,35 | d=0,55,100,5 + 120,0,100,15",
        },
        .{
            .what = "a list of cards",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:3;width:340px"><div t=a style="height:30px;break-inside:avoid;margin-bottom:10px"></div><div t=b style="height:50px;break-inside:avoid;margin-bottom:10px"></div><div t=d style="height:20px;break-inside:avoid;margin-bottom:10px"></div><div t=e style="height:40px;break-inside:avoid;margin-bottom:10px"></div><div t=f style="height:60px;break-inside:avoid;margin-bottom:10px"></div><div t=g style="height:10px;break-inside:avoid;margin-bottom:10px"></div></div>
            ,
            .browser = "c=0,0,340,90 | a=0,0,100,30 | b=0,40,100,50 | d=120,0,100,20 | e=120,30,100,40 | f=240,0,100,60 | g=240,70,100,10",
        },
    });
}

test "what is not parted, and what stands beside something else (CSS Fragmentation 3 4.1)" {
    // Of 33 pages the three are alike on 12; Chrome and Firefox on 12 more, Chrome and Safari on 2, Firefox and Safari on 2.
    try test_page.expectPieces(&.{
        .{
            .what = "an image",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2;height:60px;column-fill:auto"><div t=a style="height:40px"></div><img t=b style="width:30px;height:40px;display:block"><div t=d style="height:10px"></div></div>
            ,
            .browser = "c=0,0,220,60 | a=0,0,100,40 | b=120,0,30,40 | d=120,40,100,10",
        },
        .{
            .what = "an image on a line",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2;height:60px;column-fill:auto"><div t=a style="height:40px"></div><div t=p><img t=b style="width:30px;height:40px;vertical-align:top"></div><div t=d style="height:10px"></div></div>
            ,
            .browser = "c=0,0,220,60 | a=0,0,100,40 | p=120,0,100,40 | b=120,0,30,40 | d=120,40,100,10",
        },
        .{
            .what = "an inline-block",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2;height:60px;column-fill:auto"><div t=a style="height:40px"></div><div t=p><b t=b style="display:inline-block;width:30px;height:40px"></b></div></div>
            ,
            .browser = "c=0,0,220,60 | a=0,0,100,40 | p=120,0,100,47 | b=120,0,30,40",
        },
        .{
            .what = "an image that is too high",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2;height:60px;column-fill:auto"><img t=b style="width:30px;height:90px;display:block"><div t=d style="height:10px"></div></div>
            ,
            .browser = "c=0,0,220,60 | b=0,0,30,90 | d=120,0,100,10",
        },
        .{
            .what = "what scrolls",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2;height:60px;column-fill:auto"><div t=a style="height:40px"></div><div t=b style="height:40px;overflow:auto"><div style="height:80px"></div></div></div>
            ,
            .browser = "c=0,0,220,60 | a=0,0,100,40 | b=120,0,100,40",
        },
        .{
            .what = "what hides",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2;height:60px;column-fill:auto"><div t=a style="height:40px"></div><div t=b style="height:40px;overflow:hidden"></div></div>
            ,
            .browser = "c=0,0,220,60 | a=0,0,100,40 | b=120,0,100,40",
        },
        .{
            .what = "what hides, with no height",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2;height:60px;column-fill:auto"><div t=a style="height:40px"></div><div t=b style="overflow:hidden"><div t=d style="height:40px"></div></div></div>
            ,
            .browser = "c=0,0,220,60 | a=0,0,100,40 | b=120,0,100,40 | d=120,0,100,40",
        },
        .{
            .what = "what clips",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2;height:60px;column-fill:auto"><div t=a style="height:40px"></div><div t=b style="height:40px;overflow:clip"></div></div>
            ,
            .browser = "c=0,0,220,60 | a=0,0,100,40 | b=0,40,100,20 + 120,0,100,20",
        },
        .{
            .what = "a flex container",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2;height:60px;column-fill:auto"><div t=a style="height:40px"></div><div t=b style="display:flex"><div t=d style="height:40px;width:20px"></div><div t=e style="height:30px;width:20px"></div></div><div t=f style="height:10px"></div></div>
            ,
            .browser = "c=0,0,220,60 | a=0,0,100,40 | b=0,40,100,20 + 120,0,100,20 | d=0,40,20,20 + 120,0,20,20 | e=20,40,20,20 + 140,0,20,10 | f=120,20,100,10",
        },
        .{
            .what = "a wrapping flex container",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2;height:60px;column-fill:auto"><div t=a style="height:40px"></div><div t=b style="display:flex;flex-wrap:wrap"><div t=d style="height:15px;width:60px"></div><div t=e style="height:15px;width:60px"></div></div><div t=f style="height:10px"></div></div>
            ,
            .browser = "c=0,0,220,60 | a=0,0,100,40 | b=0,40,100,20 + 120,0,100,10 | d=0,40,60,15 | e=0,55,60,5 + 120,0,60,10 | f=120,10,100,10",
        },
        .{
            .what = "a flex column",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2;height:60px;column-fill:auto"><div t=a style="height:40px"></div><div t=b style="display:flex;flex-direction:column"><div t=d style="height:15px"></div><div t=e style="height:15px"></div></div><div t=f style="height:10px"></div></div>
            ,
            .browser = "c=0,0,220,60 | a=0,0,100,40 | b=0,40,100,20 + 120,0,100,10 | d=0,40,100,15 | e=0,55,100,5 + 120,0,100,10 | f=120,10,100,10",
        },
        .{
            .what = "a list",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2"><div t=u style="margin:0;padding:0 0 0 20px"><div t=a>a</div><div t=b>b</div><div t=d>d</div><div t=e>e</div></div></div>
            ,
            .browser = "c=0,0,220,40 | u=0,0,100,40 + 120,0,100,40 | a=20,0,80,20 | b=20,20,80,20 | d=140,0,80,20 | e=140,20,80,20",
        },
        .{
            .what = "an item that has no room: the row goes along",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:60px;column-fill:auto"><div t=x style="height:40px"></div><div t=f style="display:flex"><div t=a style="height:40px;overflow:hidden;width:20px"></div><div t=b style="height:10px;width:20px"></div></div></div>
            ,
            .browser = "c=0,0,320,60 | x=0,0,100,40 | f=110,0,100,40 | a=110,0,20,40 | b=130,0,20,10",
        },
        .{
            .what = "the second line of a row",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:60px;column-fill:auto"><div t=f style="display:flex;flex-wrap:wrap"><div t=a style="height:40px;overflow:hidden;width:60px"></div><div t=b style="height:40px;overflow:hidden;width:60px"></div><div t=d style="height:10px;width:20px"></div></div></div>
            ,
            .browser = "c=0,0,320,60 | f=0,0,100,60 + 110,0,100,40 | a=0,0,60,40 | b=110,0,60,40 | d=170,0,20,10",
        },
        .{
            .what = "the lines of an item",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:60px;column-fill:auto"><div t=x style="height:40px"></div><div t=f style="display:flex"><div t=a style="width:20px">A<br>A<br>A</div><div t=b style="width:20px">B</div></div></div>
            ,
            .browser = "c=0,0,320,60 | x=0,0,100,40 | f=110,0,100,60 | a=110,0,20,60 | b=130,0,20,60",
        },
        .{
            .what = "each item goes on by itself",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:60px;column-fill:auto"><div t=f style="display:flex"><div t=x style="height:40px;width:20px"></div><div t=g style="width:60px"><div t=a style="height:40px"></div><div t=b style="height:40px;overflow:hidden"></div></div></div></div>
            ,
            .browser = "c=0,0,320,60 | f=0,0,100,60 + 110,0,100,40 | x=0,0,20,40 | g=20,0,60,60 + 130,0,60,40 | a=20,0,60,40 | b=130,0,60,40",
        },
        .{
            .what = "a column of items",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:60px;column-fill:auto"><div t=x style="height:40px"></div><div t=f style="display:flex;flex-direction:column"><div t=a style="height:40px;overflow:hidden"></div><div t=b style="height:40px;overflow:hidden"></div></div></div>
            ,
            .browser = "c=0,0,320,60 | x=0,0,100,40 | f=110,0,100,60 + 220,0,100,40 | a=110,0,100,40 | b=220,0,100,40",
        },
        .{
            .what = "a grid",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:60px;column-fill:auto"><div t=x style="height:40px"></div><div t=f style="display:grid;grid-template-columns:50px 50px"><div t=a style="height:40px;overflow:hidden"></div><div t=b style="height:10px"></div><div t=d style="height:10px"></div><div t=e style="height:20px"></div></div></div>
            ,
            .browser = "c=0,0,320,60 | x=0,0,100,40 | f=110,0,100,60 | a=110,0,50,40 | b=160,0,50,10 | d=110,40,50,10 | e=160,40,50,20",
        },
        .{
            .what = "items in a height",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:60px;column-fill:auto"><div t=x style="height:40px"></div><div t=f style="height:30px;display:flex"><div t=a style="width:20px">A<br>A</div><div t=b style="height:10px;width:20px"></div></div></div>
            ,
            .browser = "c=0,0,320,60 | x=0,0,100,40 | f=110,0,100,30 | a=110,0,20,30 | b=130,0,20,10",
        },
        .{
            .what = "the margin of an item that goes to the next column",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;column-fill:auto;height:60px"><div t=f style="display:flex;flex-direction:column"><div t=a style="height:40px"></div><div t=b style="height:30px;margin-top:15px;overflow:hidden"></div></div></div>
            ,
            .browser = "c=0,0,320,60 | f=0,0,100,60 + 110,0,100,30 | a=0,0,100,40 | b=110,0,100,30",
        },
        .{
            .what = "... and of one that begins there",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;column-fill:auto;height:60px"><div t=f style="display:flex;flex-direction:column"><div t=a style="height:50px"></div><div t=b style="height:30px;margin-top:15px"></div></div></div>
            ,
            .browser = "c=0,0,320,60 | f=0,0,100,60 + 110,0,100,35 | a=0,0,100,50 | b=110,5,100,30",
        },
        .{
            .what = "an item of a grid keeps its margin there",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;column-fill:auto;height:60px"><div t=f style="display:grid"><div t=a style="height:50px"></div><div t=b style="height:30px;margin-top:15px"></div></div></div>
            ,
            .browser = "c=0,0,320,60 | f=0,0,100,60 + 110,0,100,45 | a=0,0,100,50 | b=110,15,100,30",
        },
        .{
            .what = "an item is as high as its row, which a break has made higher",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;column-fill:auto;height:60px"><div t=f style="display:flex"><div t=a style="width:40px">A</div><div t=b style="width:40px"><div t=k style="height:40px"></div><div t=l style="height:40px;overflow:hidden"></div></div></div><div t=z style="height:30px"></div></div>
            ,
            .browser = "c=0,0,320,60 | f=0,0,100,60 + 110,0,100,40 | a=0,0,40,60 + 110,0,40,40 | b=40,0,40,60 + 150,0,40,40 | k=40,0,40,40 | l=150,0,40,40 | z=110,40,100,20 + 220,0,100,10",
        },
        .{
            .what = "the margin above the first item leaves a place for a break",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;column-fill:auto;height:60px"><div t=x style="height:50px"></div><div t=f style="display:flex;flex-direction:column"><div t=a style="height:30px;margin-top:5px;overflow:hidden"></div><div t=b style="height:30px"></div></div></div>
            ,
            .browser = "c=0,0,320,60 | x=0,0,100,50 | f=0,50,100,10 + 110,0,100,60 | a=110,0,100,30 | b=110,30,100,30",
        },
        .{
            .what = "the gap between two items",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;column-fill:auto;height:60px"><div t=f style="display:flex;flex-direction:column;row-gap:15px"><div t=a style="height:50px"></div><div t=b style="height:30px"></div></div></div>
            ,
            .browser = "c=0,0,320,60 | f=0,0,100,60 + 110,0,100,30 | a=0,0,100,50 | b=110,0,100,30",
        },
        .{
            .what = "the margin below an item is in its row",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;column-fill:auto;height:60px"><div t=f style="display:flex"><div t=a style="height:30px;width:40px;margin-bottom:15px"></div><div t=b style="height:20px;width:40px"></div></div><div t=z style="height:30px"></div></div>
            ,
            .browser = "c=0,0,320,60 | f=0,0,100,45 | a=0,0,40,30 | b=40,0,40,20 | z=0,45,100,15 + 110,0,100,15",
        },
        .{
            .what = "... in the next column too",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;column-fill:auto;height:60px"><div t=f style="display:flex"><div t=a style="height:70px;width:40px;margin-bottom:15px"></div><div t=b style="height:20px;width:40px"></div></div><div t=z style="height:30px"></div></div>
            ,
            .browser = "c=0,0,320,60 | f=0,0,100,60 + 110,0,100,25 | a=0,0,40,60 + 110,0,40,10 | b=40,0,40,20 | z=110,25,100,30",
        },
        .{
            .what = "the rows of a grid",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;column-fill:auto;height:60px"><div t=f style="display:grid;grid-template-columns:50px 50px"><div t=a style="height:40px"></div><div t=b style="height:30px"></div><div t=d style="height:30px;overflow:hidden"></div><div t=e style="height:10px"></div></div></div>
            ,
            .browser = "c=0,0,320,60 | f=0,0,100,60 + 110,0,100,30 | a=0,0,50,40 | b=50,0,50,30 | d=110,0,50,30 | e=160,0,50,10",
        },
        .{
            .what = "lines in the second row",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;column-fill:auto;height:60px"><div t=f style="display:grid;grid-template-columns:50px 50px"><div t=a style="height:40px"></div><div t=b style="height:30px"></div><div t=d style="">A<br>A<br>A</div><div t=e style="height:10px"></div></div></div>
            ,
            .browser = "c=0,0,320,60 | f=0,0,100,60 + 110,0,100,60 | a=0,0,50,40 | b=50,0,50,30 | d=110,0,50,60 | e=160,0,50,10",
        },
        .{
            .what = "items that are as high as their row",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;column-fill:auto;height:60px"><div t=f style="display:flex"><div t=a style="width:40px">A</div><div t=b style="height:90px;width:40px"></div></div><div t=z style="height:30px"></div></div>
            ,
            .browser = "c=0,0,320,60 | f=0,0,100,60 + 110,0,100,30 | a=0,0,40,60 + 110,0,40,30 | b=40,0,40,60 + 150,0,40,30 | z=110,30,100,30",
        },
        .{
            .what = "an item in the middle",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;column-fill:auto;height:60px"><div t=x style="height:40px"></div><div t=f style="height:60px;display:flex;flex-direction:column;justify-content:center"><div t=a style="height:20px"></div></div></div>
            ,
            .browser = "c=0,0,320,60 | x=0,0,100,40 | f=0,40,100,20 + 110,0,100,40 | a=110,0,100,20",
        },
        .{
            .what = "items in another order",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;column-fill:auto;height:60px"><div t=f style="display:flex;flex-direction:column"><div t=a style="height:30px;order:2"></div><div t=b style="height:50px"></div></div></div>
            ,
            .browser = "c=0,0,320,60 | f=0,0,100,60 + 110,0,100,20 | a=0,50,100,10 + 110,0,100,20 | b=0,0,100,50",
        },
        .{
            .what = "a break that an item asks for",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;column-fill:auto;height:60px"><div t=f style="display:flex;flex-direction:column"><div t=a style="height:30px"></div><div t=b style="height:10px;break-before:column"></div></div></div>
            ,
            .browser = "c=0,0,320,60 | f=0,0,100,60 + 110,0,100,10 | a=0,0,100,30 | b=110,0,100,10",
        },
    });
}

test "floats and positioned boxes in columns" {
    // Of 40 pages the three are alike on 17; Chrome and Firefox on 13 more, Chrome and Safari on 3, Firefox and Safari on 5.
    try test_page.expectPieces(&.{
        .{
            .what = "a float",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2;height:60px;column-fill:auto"><div t=a style="height:40px"></div><div t=f style="height:40px;float:left;width:30px"></div><div t=b style="height:40px"></div></div>
            ,
            .browser = "c=0,0,220,60 | a=0,0,100,40 | f=0,40,30,20 + 120,0,30,20 | b=0,40,100,20 + 120,0,100,20",
        },
        .{
            .what = "a float beside lines",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2;height:60px;column-fill:auto"><div t=f style="height:50px;float:left;width:30px"></div><div t=a>a0<br>a1<br>a2<br>a3</div></div>
            ,
            .browser = "c=0,0,220,60 | f=0,0,30,50 | a=0,0,100,60 + 120,0,100,40",
        },
        .{
            // (WPT css/CSS2/floats-clear/floats-clear-multicol-000: so in all three.)
            .what = "a line that is cleared of a float",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2;height:60px;column-fill:auto"><div t=f style="height:90px;float:left;width:30px"></div><div t=a style="border-bottom:1px solid"><br style="clear:both"></div></div>
            ,
            .browser = "c=0,0,220,60 | f=0,0,30,60 + 120,0,30,30 | a=0,0,100,60 + 120,0,100,31",
        },
        .{
            .what = "a positioned box",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2;height:60px;column-fill:auto"><div t=a style="height:40px"></div><div t=p style="height:40px;position:absolute;width:30px"></div><div t=b style="height:40px"></div></div>
            ,
            .browser = "c=0,0,220,60 | a=0,0,100,40 | p=0,40,30,40 | b=0,40,100,20 + 120,0,100,20",
        },
        .{
            .what = "a positioned box in a relative one",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2;height:60px;column-fill:auto"><div t=a style="height:40px"></div><div t=o style="position:relative"><div t=b style="height:40px"></div><div t=p style="height:10px;position:absolute;width:30px;bottom:5px;right:0"></div></div></div>
            ,
            .browser = "c=0,0,220,60 | a=0,0,100,40 | o=0,40,100,20 + 120,0,100,20 | b=0,40,100,20 + 120,0,100,20 | p=190,5,30,10",
        },
        .{
            .what = "a positioned box in a relative container",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2;height:60px;column-fill:auto;position:relative"><div t=a style="height:40px"></div><div t=p style="height:10px;position:absolute;width:30px;bottom:5px;right:0"></div><div t=b style="height:40px"></div></div>
            ,
            .browser = "c=0,0,220,60 | a=0,0,100,40 | p=190,45,30,10 | b=0,40,100,20 + 120,0,100,20",
        },
        .{
            .what = "moved",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2;height:60px;column-fill:auto"><div t=a style="height:50px"></div><div t=b style="height:20px;position:relative;left:5px;top:7px"></div></div>
            ,
            .browser = "c=0,0,220,60 | a=0,0,100,50 | b=5,57,100,10 + 125,7,100,10",
        },
        .{
            .what = "a box that holds a float",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:60px;column-fill:auto"><div t=x style="height:40px"></div><div t=o style="display:flow-root"><div t=f style="height:30px;float:left;width:20px"></div>A</div></div>
            ,
            .browser = "c=0,0,320,60 | x=0,0,100,40 | o=0,40,100,20 + 110,0,100,10 | f=0,40,20,20 + 110,0,20,10",
        },
        .{
            .what = "... which goes to the next column",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:60px;column-fill:auto"><div t=x style="height:40px"></div><div t=o style="display:flow-root"><div t=f style="height:30px;float:left;width:20px;overflow:hidden"></div>A</div></div>
            ,
            .browser = "c=0,0,320,60 | x=0,0,100,40 | o=0,40,100,20 + 110,0,100,30 | f=110,0,20,30",
        },
        .{
            .what = "... and is higher than what is beside it",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:60px;column-fill:auto"><div t=x style="height:40px"></div><div t=o style="display:flow-root"><div t=f style="height:50px;float:left;width:20px"></div>A</div><div t=z style="height:10px"></div></div>
            ,
            .browser = "c=0,0,320,60 | x=0,0,100,40 | o=0,40,100,20 + 110,0,100,30 | f=0,40,20,20 + 110,0,20,30 | z=110,30,100,10",
        },
        .{
            .what = "a float that goes to the next column alone",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:60px;column-fill:auto"><div t=x style="height:40px"></div><div t=f style="height:30px;float:left;width:20px;overflow:hidden"></div><div t=o style="height:10px"></div><div t=z style="height:30px"></div></div>
            ,
            .browser = "c=0,0,320,60 | x=0,0,100,40 | f=110,0,20,30 | o=0,40,100,10 | z=0,50,100,10 + 110,0,100,20",
        },
        .{
            .what = "one that is parted",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:60px;column-fill:auto"><div t=x style="height:40px"></div><div t=f style="height:30px;float:left;width:20px"></div><div t=o style="height:10px"></div><div t=z style="height:30px"></div></div>
            ,
            .browser = "c=0,0,320,60 | x=0,0,100,40 | f=0,40,20,20 + 110,0,20,10 | o=0,40,100,10 | z=0,50,100,10 + 110,0,100,20",
        },
        .{
            .what = "one beside a line that goes along",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:60px;column-fill:auto"><div t=x style="height:40px"></div><div t=o style="">A<br><div t=f style="height:30px;float:left;width:20px;overflow:hidden"></div>B<br>C</div></div>
            ,
            .browser = "c=0,0,320,60 | x=0,0,100,40 | o=110,0,100,60 | f=110,20,20,30",
        },
        .{
            .what = "what is below a float",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:60px;column-fill:auto"><div t=x style="height:40px"></div><div t=f style="height:90px;float:left;width:20px"></div><div t=o style="height:10px"></div><div t=z style="clear:both">ZZ</div></div>
            ,
            .browser = "c=0,0,320,60 | x=0,0,100,40 | f=0,40,20,20 + 110,0,20,60 + 220,0,20,10 | o=0,40,100,10 | z=220,10,100,20",
        },
        .{
            .what = "a float above a box that goes along",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:60px;column-fill:auto"><div t=x style="height:50px"></div><div t=p style="height:20px;float:left;width:10px"></div><div t=z style="height:40px;overflow:hidden"></div></div>
            ,
            .browser = "c=0,0,320,60 | x=0,0,100,50 | p=0,50,10,10 + 110,0,10,10 | z=120,0,90,40",
        },
        .{
            .what = "the margin above a float is kept",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:60px;column-fill:auto"><div t=x style="height:50px"></div><div t=p style="height:20px;float:left;width:10px;margin-top:15px"></div><div t=z style="height:40px"></div></div>
            ,
            .browser = "c=0,0,320,60 | x=0,0,100,50 | p=110,15,10,20 | z=0,50,100,10 + 110,0,100,30",
        },
        .{
            .what = "one above the first line of a box",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:60px;column-fill:auto"><div t=x style="height:50px"></div><div t=o style=""><div t=p style="height:20px;float:left;width:10px;overflow:hidden"></div>A<br>A</div></div>
            ,
            .browser = "c=0,0,320,60 | x=0,0,100,50 | o=110,0,100,40 | p=110,0,10,20",
        },
        .{
            .what = "one in the middle of some lines",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:60px;column-fill:auto">A<br>A<br><div t=p style="height:20px;float:left;width:10px"></div>A<br>A</div>
            ,
            .browser = "c=0,0,320,60 | p=110,0,10,20",
        },
        .{
            .what = "floats below one another",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:60px;column-fill:auto"><div t=o style=""><div t=p style="height:100px;float:left;width:10px"></div><div t=q style="height:30px;float:left;width:20px"></div><div t=r style="height:30px;clear:left;float:left;width:20px"></div>A<br>A</div></div>
            ,
            .browser = "c=0,0,320,60 | o=0,0,100,40 + 110,0,100,0 + 220,0,100,0 | p=0,0,10,60 + 110,0,10,40 | q=10,0,20,30 | r=110,40,20,20 + 220,0,20,10",
        },
        .{
            .what = "the margin below a float makes the column higher",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;column-fill:auto"><div t=a style="float:left;width:50px;height:50px;margin-top:5px;margin-bottom:20px"></div></div>
            ,
            .browser = "c=0,0,320,75 | a=0,5,50,50",
        },
        .{
            .what = "... and balanced ones",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:4;column-gap:0px;width:400px"><div t=a style="float:left;width:15px;height:30px;margin-bottom:10px"></div></div>
            ,
            .browser = "c=0,0,400,10 | a=0,0,15,10 + 100,0,15,10 + 200,0,15,10",
        },
        .{
            .what = "a float below the margin that a column ends in is at the top of the next",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:60px;column-fill:auto"><div t=x style="height:55px;margin-bottom:15px"></div><div t=a style="float:left;width:20px;height:30px"></div><div t=z style="height:20px"></div></div>
            ,
            .browser = "c=0,0,320,60 | x=0,0,100,55 | a=110,0,20,30 | z=110,0,100,20",
        },
        .{
            .what = "a float whose margin has no room stays, and the margin ends with the column (Firefox and Safari; Chrome moves it)",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:60px;column-fill:auto"><div t=x style="height:30px"></div><div t=a style="float:left;width:20px;height:20px;margin-bottom:15px"></div><div t=z style="height:20px"></div></div>
            ,
            .browser = "c=0,0,320,60 | x=0,0,100,30 | a=0,30,20,20 | z=0,30,100,20",
        },
        .{
            .what = "... with a line in it",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:60px;column-fill:auto"><div t=x style="height:30px"></div><div t=a style="float:left;margin-bottom:15px">A</div><div t=z style="height:20px"></div></div>
            ,
            .browser = "c=0,0,320,60 | x=0,0,100,30 | a=0,30,10,20 | z=0,30,100,20",
        },
        .{
            .what = "... but not one that is to be kept together: all of it goes to the next column (all three)",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:60px;column-fill:auto"><div t=x style="height:30px"></div><div t=a style="float:left;width:20px;height:20px;margin-bottom:15px;break-inside:avoid"></div><div t=z style="height:20px"></div></div>
            ,
            .browser = "c=0,0,320,60 | x=0,0,100,30 | a=110,0,20,20 | z=0,30,100,20",
        },
        .{
            .what = "nor one that is parted",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:60px;column-fill:auto"><div t=x style="height:30px"></div><div t=a style="float:left;width:20px;height:80px;margin-bottom:15px"></div><div t=z style="height:20px"></div></div>
            ,
            .browser = "c=0,0,320,60 | x=0,0,100,30 | a=0,30,20,30 + 110,0,20,50 | z=0,30,100,20",
        },
        .{
            .what = "a line that has no room beside a float is below it, and a column may end above the line",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:60px;column-fill:auto"><div t=x style="height:25px"></div><div t=a style="float:right;width:80px;height:20px"></div><div t=p style="border:1px solid">AAA<br>AAA</div></div>
            ,
            .browser = "c=0,0,320,60 | x=0,0,100,25 | a=20,25,80,20 | p=0,25,100,35 + 110,0,100,41",
        },
        .{
            .what = "a float below another one, whose margin ends with the column",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:60px;column-fill:auto"><div t=a style="float:right;width:60px;height:55px;margin-bottom:10px"></div><div t=b style="float:left;width:60px;height:20px"></div></div>
            ,
            .browser = "c=0,0,320,60 | a=40,0,60,55 | b=110,0,60,20",
        },
        .{
            .what = "a float whose margin above ends with the column begins there",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:30px;column-fill:auto"><div t=a style="float:left;width:20px;height:40px;margin-top:30px"></div></div>
            ,
            .browser = "c=0,0,320,30 | a=0,30,20,0 + 110,0,20,30 + 220,0,20,10",
        },
        .{
            .what = "the box around a float that goes on alone goes on too",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:60px;column-fill:auto"><div t=x style="height:40px"></div><div t=o><div t=y style="height:20px"></div><div t=a style="float:left;width:20px;height:30px"></div></div></div>
            ,
            .browser = "c=0,0,320,60 | x=0,0,100,40 | o=0,40,100,20 + 110,0,100,0 | y=0,40,100,20 | a=110,0,20,30",
        },
        .{
            .what = "the padding below a box whose float goes on goes there too",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:60px;column-fill:auto"><div t=o style="padding:5px"><div t=a style="float:left;width:20px;height:70px"></div><div t=y style="height:50px"></div><div t=z style="height:0px"></div></div></div>
            ,
            .browser = "c=0,0,320,60 | o=0,0,100,60 + 110,0,100,0 | a=5,5,20,55 + 115,0,20,15 | y=5,5,90,50 | z=5,55,90,0",
        },
        .{
            .what = "what is below a float that went on is below its last piece",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:60px;column-fill:auto"><div t=a style="float:left;width:20px;height:80px"></div><div t=x style="height:30px"></div><div t=z style="height:20px;clear:left"></div></div>
            ,
            .browser = "c=0,0,320,60 | a=0,0,20,60 + 110,0,20,20 | x=0,0,100,30 | z=110,20,100,20",
        },
        .{
            .what = "a break before a float is as good as any",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:4;column-gap:0px;width:400px"><div t=a style="height:80px"></div><div t=b><div t=d style="float:right;width:55px;height:70px;margin-top:10px;margin-bottom:20px;border:1px solid"></div></div></div>
            ,
            .browser = "c=0,0,400,45.5 | a=0,0,100,45.5 + 100,0,100,34.5 | b=100,34.5,100,0 + 200,0,100,0 + 300,0,100,0 | d=143,44.5,57,1 + 243,0,57,45.5 + 343,0,57,25.5",
        },
        .{
            .what = "a positioned box is where it was met",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:60px;column-fill:auto"><div t=x style="height:60px"></div><div t=p style="height:10px;position:absolute;width:10px"></div><div t=z style="height:10px"></div></div>
            ,
            .browser = "c=0,0,320,60 | x=0,0,100,60 | p=0,60,10,10 | z=110,0,100,10",
        },
        .{
            .what = "... above a box that goes along",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:60px;column-fill:auto"><div t=x style="height:50px"></div><div t=p style="height:10px;position:absolute;width:10px"></div><div t=z style="height:40px;overflow:hidden"></div></div>
            ,
            .browser = "c=0,0,320,60 | x=0,0,100,50 | p=0,50,10,10 | z=110,0,100,40",
        },
        .{
            .what = "... in a box that goes along",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:60px;column-fill:auto"><div t=x style="height:50px"></div><div t=o style=""><div t=p style="height:10px;position:absolute;width:10px"></div><div t=z style="height:40px;overflow:hidden"></div></div></div>
            ,
            .browser = "c=0,0,320,60 | x=0,0,100,50 | o=110,0,100,40 | p=110,0,10,10 | z=110,0,100,40",
        },
        .{
            .what = "one that is placed by a box in the columns",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:60px;column-fill:auto"><div t=x style="height:60px"></div><div t=o style="position:relative"><div t=p style="height:10px;position:absolute;width:10px;top:0"></div><div t=z style="height:40px"></div></div></div>
            ,
            .browser = "c=0,0,320,60 | x=0,0,100,60 | o=110,0,100,40 | p=110,0,10,10 | z=110,0,100,40",
        },
        .{
            .what = "... by the bottom of it",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:60px;column-fill:auto"><div t=x style="height:60px"></div><div t=o style="position:relative"><div t=p style="height:10px;position:absolute;width:10px;bottom:0"></div><div t=z style="height:90px"></div></div></div>
            ,
            .browser = "c=0,0,320,60 | x=0,0,100,60 | o=110,0,100,60 + 220,0,100,30 | p=220,20,10,10 | z=110,0,100,60 + 220,0,100,30",
        },
        .{
            .what = "... in its second column",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:60px;column-fill:auto"><div t=x style="height:50px"></div><div t=o style="position:relative"><div t=p style="height:10px;position:absolute;width:10px;top:20px"></div><div t=z style="height:90px"></div></div></div>
            ,
            .browser = "c=0,0,320,60 | x=0,0,100,50 | o=0,50,100,10 + 110,0,100,60 + 220,0,100,20 | p=110,10,10,10 | z=0,50,100,10 + 110,0,100,60 + 220,0,100,20",
        },
        .{
            .what = "one that is placed by something around them is not parted",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:60px;column-fill:auto"><div t=x style="height:50px"></div><div t=p style="height:70px;position:absolute;width:10px"></div><div t=z style="height:90px"></div></div>
            ,
            .browser = "c=0,0,320,60 | x=0,0,100,50 | p=0,50,10,70 | z=0,50,100,10 + 110,0,100,60 + 220,0,100,20",
        },
        .{
            .what = "... nor is one that they are around",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:60px;column-fill:auto;position:relative"><div t=x style="height:50px"></div><div t=p style="height:70px;position:absolute;width:10px;top:20px"></div><div t=z style="height:90px"></div></div>
            ,
            .browser = "c=0,0,320,60 | x=0,0,100,50 | p=0,20,10,70 | z=0,50,100,10 + 110,0,100,60 + 220,0,100,20",
        },
    });
}

test "floats and the breaks that are asked for, and their margins in balanced columns" {
    // Of 38 pages the three are alike on 12; Chrome and Firefox on 3 more, Chrome and Safari on 10, Firefox and Safari on 1.
    try test_page.expectPieces(&.{
        .{
            .what = "a break after a box, then a float",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:100px;column-fill:auto"><div t=a style="height:20px;break-after:column"></div><div t=f style="float:left;width:30px;height:30px;"></div><div t=z style="height:40px;"></div></div>
            ,
            .browser = "c=0,0,320,100 | a=0,0,100,20 | f=110,0,30,30 | z=110,0,100,40",
        },
        .{
            .what = "a break after a box, then a float with a margin",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:100px;column-fill:auto"><div t=a style="height:20px;break-after:column"></div><div t=f style="float:left;width:30px;height:30px;margin-top:15px"></div><div t=z style="height:40px;"></div></div>
            ,
            .browser = "c=0,0,320,100 | a=0,0,100,20 | f=110,15,30,30 | z=110,0,100,40",
        },
        .{
            .what = "a float, then a break before a box",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:100px;column-fill:auto"><div t=a style="height:20px;"></div><div t=f style="float:left;width:30px;height:30px;"></div><div t=z style="height:40px;break-before:column"></div></div>
            ,
            .browser = "c=0,0,320,100 | a=0,0,100,20 | f=0,20,30,30 | z=110,0,100,40",
        },
        .{
            .what = "a float that asks for a break before",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:100px;column-fill:auto"><div t=a style="height:20px;"></div><div t=f style="float:left;width:30px;height:30px;break-before:column"></div><div t=z style="height:40px;"></div></div>
            ,
            .browser = "c=0,0,320,100 | a=0,0,100,20 | f=0,20,30,30 | z=0,20,100,40",
        },
        .{
            .what = "a float that asks for a break after",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:100px;column-fill:auto"><div t=a style="height:20px;"></div><div t=f style="float:left;width:30px;height:30px;break-after:column"></div><div t=z style="height:40px;"></div></div>
            ,
            .browser = "c=0,0,320,100 | a=0,0,100,20 | f=0,20,30,30 | z=0,20,100,40",
        },
        .{
            .what = "a break after a box, then a float, a break before the next",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:100px;column-fill:auto"><div t=a style="height:20px;break-after:column"></div><div t=f style="float:left;width:30px;height:30px;"></div><div t=z style="height:40px;break-before:column"></div></div>
            ,
            .browser = "c=0,0,320,100 | a=0,0,100,20 | f=110,0,30,30 | z=110,0,100,40",
        },
        .{
            .what = "a break after a box, then two floats",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:100px;column-fill:auto"><div t=a style="height:20px;break-after:column"></div><div t=f style="float:left;width:30px;height:30px;"></div><div t=g style="float:left;width:30px;height:50px;"></div><div t=z style="height:40px;"></div></div>
            ,
            .browser = "c=0,0,320,100 | a=0,0,100,20 | f=110,0,30,30 | g=140,0,30,50 | z=110,0,100,40",
        },
        .{
            .what = "a break after a box, then a positioned box",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:100px;column-fill:auto"><div t=a style="height:20px;break-after:column"></div><div t=p style="position:absolute;width:10px;height:10px"></div><div t=z style="height:40px;"></div></div>
            ,
            .browser = "c=0,0,320,100 | a=0,0,100,20 | p=110,0,10,10 | z=110,0,100,40",
        },
        .{
            .what = "a break after a box, then a float, balanced",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;"><div t=a style="height:20px;break-after:column"></div><div t=f style="float:left;width:30px;height:30px;"></div><div t=z style="height:40px;"></div></div>
            ,
            .browser = "c=0,0,320,20 | a=0,0,100,20 | f=110,0,30,20 + 220,0,30,10 | z=110,0,100,20 + 220,0,100,20",
        },
        .{
            .what = "a float that avoids a break inside",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto"><div t=a style="height:30px;"></div><div t=f style="float:left;width:30px;height:40px;break-inside:avoid"></div><div t=z style="height:60px;"></div></div>
            ,
            .browser = "c=0,0,320,50 | a=0,0,100,30 | f=110,0,30,40 | z=0,30,100,20 + 110,0,100,40",
        },
        .{
            .what = "a float that is in a box behind a break",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:100px;column-fill:auto"><div t=a style="height:20px;break-after:column"></div><div t=o><div t=f style="float:left;width:30px;height:30px;"></div><div t=z style="height:40px;"></div></div></div>
            ,
            .browser = "c=0,0,320,100 | a=0,0,100,20 | o=110,0,100,40 | f=110,0,30,30 | z=110,0,100,40",
        },
        .{
            .what = "a float at the end, a break after the box around it",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:100px;column-fill:auto"><div t=o style="break-after:column"><div t=a style="height:20px;"></div><div t=f style="float:left;width:30px;height:30px;"></div></div><div t=z style="height:40px;"></div></div>
            ,
            .browser = "c=0,0,320,100 | o=0,0,100,20 | a=0,0,100,20 | f=0,20,30,30 | z=110,0,100,40",
        },
        .{
            .what = "a float after the box that is last",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:100px;column-fill:auto"><div t=a style="height:20px;break-after:column"></div><div t=f style="float:left;width:30px;height:30px;"></div></div>
            ,
            .browser = "c=0,0,320,100 | a=0,0,100,20 | f=110,0,30,30",
        },
        .{
            .what = "a float with a margin above, 100+20",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:4;column-gap:0px"><div t=f style="float:left;width:30px;height:100px;margin-top:20px;margin-bottom:0px;"></div></div>
            ,
            .browser = "c=0,0,400,30 | f=0,20,30,10 + 100,0,30,30 + 200,0,30,30 + 300,0,30,30",
        },
        .{
            .what = "behind a box of 40",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:4;column-gap:0px"><div t=m style="height:40px"></div><div t=f style="float:left;width:30px;height:100px;margin-top:20px;margin-bottom:0px;"></div></div>
            ,
            .browser = "c=0,0,400,40 | m=0,0,100,40 | f=100,20,30,20 + 200,0,30,40 + 300,0,30,40",
        },
        .{
            .what = "behind a box of 40, margin below",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:4;column-gap:0px"><div t=m style="height:40px"></div><div t=f style="float:left;width:30px;height:100px;margin-top:0px;margin-bottom:20px;"></div></div>
            ,
            .browser = "c=0,0,400,40 | m=0,0,100,40 | f=100,0,30,40 + 200,0,30,40 + 300,0,30,20",
        },
        .{
            .what = "in a box behind a box of 40",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:4;column-gap:0px"><div t=m style="height:40px"></div><div t=o><div t=f style="float:left;width:30px;height:100px;margin-top:20px;margin-bottom:0px;"></div></div></div>
            ,
            .browser = "c=0,0,400,40 | m=0,0,100,40 | o=0,40,100,0 + 100,0,100,0 + 200,0,100,0 + 300,0,100,0 | f=100,20,30,20 + 200,0,30,40 + 300,0,30,40",
        },
        .{
            .what = "behind a box of 40 in a box",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:4;column-gap:0px"><div t=o><div t=m style="height:40px"></div><div t=f style="float:left;width:30px;height:100px;margin-top:20px;margin-bottom:0px;"></div></div></div>
            ,
            .browser = "c=0,0,400,40 | o=0,0,100,40 + 100,0,100,0 + 200,0,100,0 + 300,0,100,0 | m=0,0,100,40 | f=100,20,30,20 + 200,0,30,40 + 300,0,30,40",
        },
        .{
            .what = "in a box with a border",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:4;column-gap:0px"><div t=o style="border:1px solid"><div t=f style="float:left;width:30px;height:100px;margin-top:20px;margin-bottom:0px;"></div></div></div>
            ,
            .browser = "c=0,0,400,30.25 | o=0,0,100,2 + 100,0,100,0 + 200,0,100,0 + 300,0,100,0 | f=1,21,30,9.25 + 101,0,30,30.25 + 201,0,30,30.25 + 301,0,30,30.25",
        },
        .{
            .what = "in a flow root behind a box of 40",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:4;column-gap:0px"><div t=o style="display:flow-root"><div t=m style="height:40px"></div><div t=f style="float:left;width:30px;height:100px;margin-top:20px;margin-bottom:0px;"></div></div></div>
            ,
            .browser = "c=0,0,400,40 | o=0,0,100,40 + 100,0,100,40 + 200,0,100,40 + 300,0,100,40 | m=0,0,100,40 | f=100,20,30,20 + 200,0,30,40 + 300,0,30,40",
        },
        .{
            .what = "behind a box of 40, before a box of 20",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:4;column-gap:0px"><div t=m style="height:40px"></div><div t=f style="float:left;width:30px;height:100px;margin-top:20px;margin-bottom:0px;"></div><div t=z style="height:20px"></div></div>
            ,
            .browser = "c=0,0,400,40 | m=0,0,100,40 | f=100,20,30,20 + 200,0,30,40 + 300,0,30,40 | z=100,0,100,20",
        },
        .{
            .what = "two floats",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:4;column-gap:0px"><div t=f style="float:left;width:30px;height:100px;margin-top:20px;margin-bottom:0px;"></div><div t=g style="float:left;width:30px;height:60px;margin-top:40px;margin-bottom:0px;"></div></div>
            ,
            .browser = "c=0,0,400,30 | f=0,20,30,10 + 100,0,30,30 + 200,0,30,30 + 300,0,30,30 | g=30,40,30,0 + 130,0,30,30 + 230,0,30,30",
        },
        .{
            .what = "a wide float below another",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:4;column-gap:0px"><div t=f style="float:left;width:30px;height:60px;margin-top:20px;margin-bottom:0px;"></div><div t=g style="float:left;width:30px;height:60px;margin-top:20px;margin-bottom:0px;width:90px"></div></div>
            ,
            .browser = "c=0,0,400,40 | f=0,20,30,20 + 100,0,30,40 | g=200,20,90,20 + 300,0,90,40",
        },
        .{
            .what = "margins on both sides",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:4;column-gap:0px"><div t=m style="height:40px"></div><div t=f style="float:left;width:30px;height:100px;margin-top:20px;margin-bottom:30px;"></div></div>
            ,
            .browser = "c=0,0,400,47.5 | m=0,0,100,40 | f=100,20,30,27.5 + 200,0,30,47.5 + 300,0,30,25",
        },
        .{
            .what = "a float that holds lines",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:4;column-gap:0px"><div t=m style="height:40px"></div><div t=f style="float:left;margin-top:20px">A<br>A<br>A<br>A<br>A</div></div>
            ,
            .browser = "c=0,0,400,60 | m=0,0,100,40 | f=100,20,10,40 + 200,0,10,60",
        },
        .{
            .what = "a float with a padding",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:4;column-gap:0px"><div t=m style="height:40px"></div><div t=f style="float:left;width:30px;height:100px;margin-top:20px;margin-bottom:0px;padding-top:10px"></div></div>
            ,
            .browser = "c=0,0,400,45 | m=0,0,100,40 | f=100,20,30,25 + 200,0,30,45 + 300,0,30,40",
        },
        .{
            .what = "m35! f10+20 z0",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:2;column-gap:0px"><div t=m style="height:35px;overflow:hidden"></div><div t=f style="float:left;width:30px;height:10px;margin-top:20px"></div></div>
            ,
            .browser = "c=0,0,400,35 | m=0,0,200,35 | f=200,20,30,10",
        },
        .{
            .what = "m35! f10+20! z40 (Firefox; 42.5 in Chrome, for which the margin counts twice, and 38 in Safari, which cuts it)",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:2;column-gap:0px"><div t=m style="height:35px;overflow:hidden"></div><div t=f style="float:left;width:30px;height:10px;margin-top:20px;overflow:hidden"></div><div t=z style="height:40px"></div></div>
            ,
            .browser = "c=0,0,400,37.5 | m=0,0,200,35 | f=200,20,30,10 | z=0,35,200,2.5 + 200,0,200,37.5",
        },
        .{
            .what = "m35! f10+20 z40",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:2;column-gap:0px"><div t=m style="height:35px;overflow:hidden"></div><div t=f style="float:left;width:30px;height:10px;margin-top:20px"></div><div t=z style="height:40px"></div></div>
            ,
            .browser = "c=0,0,400,37.5 | m=0,0,200,35 | f=200,20,30,10 | z=0,35,200,2.5 + 200,0,200,37.5",
        },
        .{
            .what = "m35! f20+20! z0 (Firefox; 47.5 in Chrome)",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:2;column-gap:0px"><div t=m style="height:35px;overflow:hidden"></div><div t=f style="float:left;width:30px;height:20px;margin-top:20px;overflow:hidden"></div></div>
            ,
            .browser = "c=0,0,400,40 | m=0,0,200,35 | f=200,20,30,20",
        },
        .{
            .what = "m35! f10+0! z0",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:2;column-gap:0px"><div t=m style="height:35px;overflow:hidden"></div><div t=f style="float:left;width:30px;height:10px;margin-top:0px;overflow:hidden"></div></div>
            ,
            .browser = "c=0,0,400,35 | m=0,0,200,35 | f=200,0,30,10",
        },
        .{
            .what = "m35! f10+0! z60",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:2;column-gap:0px"><div t=m style="height:35px;overflow:hidden"></div><div t=f style="float:left;width:30px;height:10px;margin-top:0px;overflow:hidden"></div><div t=z style="height:60px"></div></div>
            ,
            .browser = "c=0,0,400,47.5 | m=0,0,200,35 | f=0,35,30,10 | z=0,35,200,12.5 + 200,0,200,47.5",
        },
        .{
            .what = "m35! f30+0 z40",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:2;column-gap:0px"><div t=m style="height:35px;overflow:hidden"></div><div t=f style="float:left;width:30px;height:30px;margin-top:0px"></div><div t=z style="height:40px"></div></div>
            ,
            .browser = "c=0,0,400,37.5 | m=0,0,200,35 | f=0,35,30,2.5 + 200,0,30,27.5 | z=0,35,200,2.5 + 200,0,200,37.5",
        },
        .{
            .what = "m35! f10+30! z0 (Firefox; 52.5 in Chrome)",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:2;column-gap:0px"><div t=m style="height:35px;overflow:hidden"></div><div t=f style="float:left;width:30px;height:10px;margin-top:30px;overflow:hidden"></div></div>
            ,
            .browser = "c=0,0,400,40 | m=0,0,200,35 | f=200,30,30,10",
        },
        .{
            .what = "m35 f10+20 z0",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:2;column-gap:0px"><div t=m style="height:35px"></div><div t=f style="float:left;width:30px;height:10px;margin-top:20px"></div></div>
            ,
            .browser = "c=0,0,400,32.5 | m=0,0,200,32.5 + 200,0,200,2.5 | f=200,22.5,30,10",
        },
        .{
            .what = "m35 f20+20 z0",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:2;column-gap:0px"><div t=m style="height:35px"></div><div t=f style="float:left;width:30px;height:20px;margin-top:20px"></div></div>
            ,
            .browser = "c=0,0,400,40 | m=0,0,200,35 | f=200,20,30,20",
        },
        .{
            .what = "m35 f10+0! z0",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:2;column-gap:0px"><div t=m style="height:35px"></div><div t=f style="float:left;width:30px;height:10px;margin-top:0px;overflow:hidden"></div></div>
            ,
            .browser = "c=0,0,400,22.5 | m=0,0,200,22.5 + 200,0,200,12.5 | f=200,12.5,30,10",
        },
        .{
            .what = "m35 f10+30 z0",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:2;column-gap:0px"><div t=m style="height:35px"></div><div t=f style="float:left;width:30px;height:10px;margin-top:30px"></div></div>
            ,
            .browser = "c=0,0,400,40 | m=0,0,200,35 | f=200,30,30,10",
        },
    });
}

test "rows of items ask for breaks as blocks do, for the container too (CSS Flexbox 1 10, CSS Fragmentation 3 3.1)" {
    // Of 28 pages the three are alike on 4; Chrome and Safari on 3 more, Firefox and Safari on 18.
    try test_page.expectPieces(&.{
        .{
            .what = "flex row: the first item asks for a break before",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:100px;column-fill:auto"><div t=a style="height:20px;"></div><div t=f style="display:flex;"><div t=p style="height:20px;width:10px;break-before:column"></div><div t=q style="height:20px;width:10px;"></div><div t=r style="height:20px;width:10px;"></div><div t=s style="height:20px;width:10px;"></div></div></div>
            ,
            .browser = "c=0,0,320,100 | a=0,0,100,20 | f=110,0,100,20 | p=110,0,10,20 | q=120,0,10,20 | r=130,0,10,20 | s=140,0,10,20",
        },
        .{
            .what = "flex row: the second item asks for a break before",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:100px;column-fill:auto"><div t=a style="height:20px;"></div><div t=f style="display:flex;"><div t=p style="height:20px;width:10px;"></div><div t=q style="height:20px;width:10px;break-before:column"></div><div t=r style="height:20px;width:10px;"></div><div t=s style="height:20px;width:10px;"></div></div></div>
            ,
            .browser = "c=0,0,320,100 | a=0,0,100,20 | f=110,0,100,20 | p=110,0,10,20 | q=120,0,10,20 | r=130,0,10,20 | s=140,0,10,20",
        },
        .{
            .what = "flex row: the fourth item asks for a break before",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:100px;column-fill:auto"><div t=a style="height:20px;"></div><div t=f style="display:flex;"><div t=p style="height:20px;width:10px;"></div><div t=q style="height:20px;width:10px;"></div><div t=r style="height:20px;width:10px;"></div><div t=s style="height:20px;width:10px;break-before:column"></div></div></div>
            ,
            .browser = "c=0,0,320,100 | a=0,0,100,20 | f=110,0,100,20 | p=110,0,10,20 | q=120,0,10,20 | r=130,0,10,20 | s=140,0,10,20",
        },
        .{
            .what = "flex row: the first item asks for a break after",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:100px;column-fill:auto"><div t=a style="height:20px;"></div><div t=f style="display:flex;"><div t=p style="height:20px;width:10px;break-after:column"></div><div t=q style="height:20px;width:10px;"></div><div t=r style="height:20px;width:10px;"></div><div t=s style="height:20px;width:10px;"></div></div><div t=z style="height:10px;"></div></div>
            ,
            .browser = "c=0,0,320,100 | a=0,0,100,20 | f=0,20,100,20 | p=0,20,10,20 | q=10,20,10,20 | r=20,20,10,20 | s=30,20,10,20 | z=110,0,100,10",
        },
        .{
            .what = "flex row: the last item asks for a break after",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:100px;column-fill:auto"><div t=a style="height:20px;"></div><div t=f style="display:flex;"><div t=p style="height:20px;width:10px;"></div><div t=q style="height:20px;width:10px;"></div><div t=r style="height:20px;width:10px;"></div><div t=s style="height:20px;width:10px;break-after:column"></div></div><div t=z style="height:10px;"></div></div>
            ,
            .browser = "c=0,0,320,100 | a=0,0,100,20 | f=0,20,100,20 | p=0,20,10,20 | q=10,20,10,20 | r=20,20,10,20 | s=30,20,10,20 | z=110,0,100,10",
        },
        .{
            .what = "flex row: a block in the first item asks for a break before",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:100px;column-fill:auto"><div t=a style="height:20px;"></div><div t=f style="display:flex;"><div t=p style="width:10px"><div t=x style="height:20px;break-before:column"></div></div><div t=q style="height:20px;width:10px;"></div><div t=r style="height:20px;width:10px;"></div><div t=s style="height:20px;width:10px;"></div></div></div>
            ,
            .browser = "c=0,0,320,100 | a=0,0,100,20 | f=110,0,100,20 | p=110,0,10,20 | x=110,0,10,20 | q=120,0,10,20 | r=130,0,10,20 | s=140,0,10,20",
        },
        .{
            .what = "flex row: the container asks for a break before",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:100px;column-fill:auto"><div t=a style="height:20px;"></div><div t=f style="display:flex;break-before:column"><div t=p style="height:20px;width:10px;"></div><div t=q style="height:20px;width:10px;"></div></div></div>
            ,
            .browser = "c=0,0,320,100 | a=0,0,100,20 | f=110,0,100,20 | p=110,0,10,20 | q=120,0,10,20",
        },
        .{
            .what = "flex row: the first item avoids a break before",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto"><div t=a style="height:30px;"></div><div t=f style="display:flex;"><div t=p style="height:25px;width:10px;break-before:avoid;overflow:hidden"></div><div t=q style="height:25px;width:10px;overflow:hidden"></div></div></div>
            ,
            .browser = "c=0,0,320,50 | a=0,0,100,30 | f=110,0,100,25 | p=110,0,10,25 | q=120,0,10,25",
        },
        .{
            .what = "flex rows: the second item asks for a break before",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:100px;column-fill:auto"><div t=a style="height:20px;"></div><div t=f style="display:flex;flex-wrap:wrap;width:20px;"><div t=p style="height:20px;width:10px;"></div><div t=q style="height:20px;width:10px;break-before:column"></div><div t=r style="height:20px;width:10px;"></div><div t=s style="height:20px;width:10px;"></div></div></div>
            ,
            .browser = "c=0,0,320,100 | a=0,0,100,20 | f=110,0,20,40 | p=110,0,10,20 | q=120,0,10,20 | r=110,20,10,20 | s=120,20,10,20",
        },
        .{
            .what = "flex rows: the third item asks for a break before",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:100px;column-fill:auto"><div t=a style="height:20px;"></div><div t=f style="display:flex;flex-wrap:wrap;width:20px;"><div t=p style="height:20px;width:10px;"></div><div t=q style="height:20px;width:10px;"></div><div t=r style="height:20px;width:10px;break-before:column"></div><div t=s style="height:20px;width:10px;"></div></div></div>
            ,
            .browser = "c=0,0,320,100 | a=0,0,100,20 | f=0,20,20,80 + 110,0,20,20 | p=0,20,10,20 | q=10,20,10,20 | r=110,0,10,20 | s=120,0,10,20",
        },
        .{
            .what = "flex rows: the fourth item asks for a break before",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:100px;column-fill:auto"><div t=a style="height:20px;"></div><div t=f style="display:flex;flex-wrap:wrap;width:20px;"><div t=p style="height:20px;width:10px;"></div><div t=q style="height:20px;width:10px;"></div><div t=r style="height:20px;width:10px;"></div><div t=s style="height:20px;width:10px;break-before:column"></div></div></div>
            ,
            .browser = "c=0,0,320,100 | a=0,0,100,20 | f=0,20,20,80 + 110,0,20,20 | p=0,20,10,20 | q=10,20,10,20 | r=110,0,10,20 | s=120,0,10,20",
        },
        .{
            .what = "flex rows: the first item asks for a break after",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:100px;column-fill:auto"><div t=a style="height:20px;"></div><div t=f style="display:flex;flex-wrap:wrap;width:20px;"><div t=p style="height:20px;width:10px;break-after:column"></div><div t=q style="height:20px;width:10px;"></div><div t=r style="height:20px;width:10px;"></div><div t=s style="height:20px;width:10px;"></div></div><div t=z style="height:10px;"></div></div>
            ,
            .browser = "c=0,0,320,100 | a=0,0,100,20 | f=0,20,20,80 + 110,0,20,20 | p=0,20,10,20 | q=10,20,10,20 | r=110,0,10,20 | s=120,0,10,20 | z=110,20,100,10",
        },
        .{
            .what = "flex rows: the second item asks for a break after",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:100px;column-fill:auto"><div t=a style="height:20px;"></div><div t=f style="display:flex;flex-wrap:wrap;width:20px;"><div t=p style="height:20px;width:10px;"></div><div t=q style="height:20px;width:10px;break-after:column"></div><div t=r style="height:20px;width:10px;"></div><div t=s style="height:20px;width:10px;"></div></div><div t=z style="height:10px;"></div></div>
            ,
            .browser = "c=0,0,320,100 | a=0,0,100,20 | f=0,20,20,80 + 110,0,20,20 | p=0,20,10,20 | q=10,20,10,20 | r=110,0,10,20 | s=120,0,10,20 | z=110,20,100,10",
        },
        .{
            .what = "flex rows: the last item asks for a break after",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:100px;column-fill:auto"><div t=a style="height:20px;"></div><div t=f style="display:flex;flex-wrap:wrap;width:20px;"><div t=p style="height:20px;width:10px;"></div><div t=q style="height:20px;width:10px;"></div><div t=r style="height:20px;width:10px;"></div><div t=s style="height:20px;width:10px;break-after:column"></div></div><div t=z style="height:10px;"></div></div>
            ,
            .browser = "c=0,0,320,100 | a=0,0,100,20 | f=0,20,20,40 | p=0,20,10,20 | q=10,20,10,20 | r=0,40,10,20 | s=10,40,10,20 | z=110,0,100,10",
        },
        .{
            .what = "flex rows: a block in the first item asks for a break before",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:100px;column-fill:auto"><div t=a style="height:20px;"></div><div t=f style="display:flex;flex-wrap:wrap;width:20px;"><div t=p style="width:10px"><div t=x style="height:20px;break-before:column"></div></div><div t=q style="height:20px;width:10px;"></div><div t=r style="height:20px;width:10px;"></div><div t=s style="height:20px;width:10px;"></div></div></div>
            ,
            .browser = "c=0,0,320,100 | a=0,0,100,20 | f=110,0,20,40 | p=110,0,10,20 | x=110,0,10,20 | q=120,0,10,20 | r=110,20,10,20 | s=120,20,10,20",
        },
        .{
            .what = "flex rows: the first item avoids a break before",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto"><div t=a style="height:30px;"></div><div t=f style="display:flex;flex-wrap:wrap;width:20px;"><div t=p style="height:25px;width:10px;break-before:avoid;overflow:hidden"></div><div t=q style="height:25px;width:10px;overflow:hidden"></div></div></div>
            ,
            .browser = "c=0,0,320,50 | a=0,0,100,30 | f=110,0,20,25 | p=110,0,10,25 | q=120,0,10,25",
        },
        .{
            .what = "flex column: the second item asks for a break before",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:100px;column-fill:auto"><div t=a style="height:20px;"></div><div t=f style="display:flex;flex-direction:column;"><div t=p style="height:20px;width:10px;"></div><div t=q style="height:20px;width:10px;break-before:column"></div><div t=r style="height:20px;width:10px;"></div><div t=s style="height:20px;width:10px;"></div></div></div>
            ,
            .browser = "c=0,0,320,100 | a=0,0,100,20 | f=0,20,100,80 + 110,0,100,60 | p=0,20,10,20 | q=110,0,10,20 | r=110,20,10,20 | s=110,40,10,20",
        },
        .{
            .what = "flex column: the first item asks for a break after",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:100px;column-fill:auto"><div t=a style="height:20px;"></div><div t=f style="display:flex;flex-direction:column;"><div t=p style="height:20px;width:10px;break-after:column"></div><div t=q style="height:20px;width:10px;"></div><div t=r style="height:20px;width:10px;"></div><div t=s style="height:20px;width:10px;"></div></div><div t=z style="height:10px;"></div></div>
            ,
            .browser = "c=0,0,320,100 | a=0,0,100,20 | f=0,20,100,80 + 110,0,100,60 | p=0,20,10,20 | q=110,0,10,20 | r=110,20,10,20 | s=110,40,10,20 | z=110,60,100,10",
        },
        .{
            .what = "flex column: the last item asks for a break after",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:100px;column-fill:auto"><div t=a style="height:20px;"></div><div t=f style="display:flex;flex-direction:column;"><div t=p style="height:20px;width:10px;"></div><div t=q style="height:20px;width:10px;"></div><div t=r style="height:20px;width:10px;"></div><div t=s style="height:20px;width:10px;break-after:column"></div></div><div t=z style="height:10px;"></div></div>
            ,
            .browser = "c=0,0,320,100 | a=0,0,100,20 | f=0,20,100,80 | p=0,20,10,20 | q=0,40,10,20 | r=0,60,10,20 | s=0,80,10,20 | z=110,0,100,10",
        },
        .{
            .what = "flex column: a block in the first item asks for a break before",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:100px;column-fill:auto"><div t=a style="height:20px;"></div><div t=f style="display:flex;flex-direction:column;"><div t=p style="width:10px"><div t=x style="height:20px;break-before:column"></div></div><div t=q style="height:20px;width:10px;"></div><div t=r style="height:20px;width:10px;"></div><div t=s style="height:20px;width:10px;"></div></div></div>
            ,
            .browser = "c=0,0,320,100 | a=0,0,100,20 | f=110,0,100,80 | p=110,0,10,20 | x=110,0,10,20 | q=110,20,10,20 | r=110,40,10,20 | s=110,60,10,20",
        },
        .{
            .what = "flex column: the second row avoids a break before",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto"><div t=a style="height:10px;"></div><div t=f style="display:flex;flex-direction:column;"><div t=p style="height:20px;width:10px;"></div><div t=q style="height:20px;width:10px;"></div><div t=r style="height:25px;width:10px;break-before:avoid;overflow:hidden"></div><div t=s style="height:25px;width:10px;overflow:hidden"></div></div></div>
            ,
            .browser = "c=0,0,320,50 | a=0,0,100,10 | f=0,10,100,40 + 110,0,100,50 + 220,0,100,25 | p=0,10,10,20 | q=110,0,10,20 | r=110,20,10,25 | s=220,0,10,25",
        },
        .{
            .what = "flex column: the first row avoids a break after",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto"><div t=a style="height:10px;"></div><div t=f style="display:flex;flex-direction:column;"><div t=p style="height:20px;width:10px;break-after:avoid"></div><div t=q style="height:20px;width:10px;"></div><div t=r style="height:25px;width:10px;overflow:hidden"></div><div t=s style="height:25px;width:10px;overflow:hidden"></div></div></div>
            ,
            .browser = "c=0,0,320,50 | a=0,0,100,10 | f=0,10,100,40 + 110,0,100,50 | p=0,10,10,20 | q=0,30,10,20 | r=110,0,10,25 | s=110,25,10,25",
        },
        .{
            .what = "grid: the first item asks for a break before",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:100px;column-fill:auto"><div t=a style="height:20px;"></div><div t=f style="display:grid;grid-template-columns:10px 10px;justify-content:start;"><div t=p style="height:20px;width:10px;break-before:column"></div><div t=q style="height:20px;width:10px;"></div><div t=r style="height:20px;width:10px;"></div><div t=s style="height:20px;width:10px;"></div></div></div>
            ,
            .browser = "c=0,0,320,100 | a=0,0,100,20 | f=110,0,100,40 | p=110,0,10,20 | q=120,0,10,20 | r=110,20,10,20 | s=120,20,10,20",
        },
        .{
            .what = "grid: the third item asks for a break before",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:100px;column-fill:auto"><div t=a style="height:20px;"></div><div t=f style="display:grid;grid-template-columns:10px 10px;justify-content:start;"><div t=p style="height:20px;width:10px;"></div><div t=q style="height:20px;width:10px;"></div><div t=r style="height:20px;width:10px;break-before:column"></div><div t=s style="height:20px;width:10px;"></div></div></div>
            ,
            .browser = "c=0,0,320,100 | a=0,0,100,20 | f=0,20,100,80 + 110,0,100,20 | p=0,20,10,20 | q=10,20,10,20 | r=110,0,10,20 | s=120,0,10,20",
        },
        .{
            .what = "grid: the second item asks for a break after",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:100px;column-fill:auto"><div t=a style="height:20px;"></div><div t=f style="display:grid;grid-template-columns:10px 10px;justify-content:start;"><div t=p style="height:20px;width:10px;"></div><div t=q style="height:20px;width:10px;break-after:column"></div><div t=r style="height:20px;width:10px;"></div><div t=s style="height:20px;width:10px;"></div></div><div t=z style="height:10px;"></div></div>
            ,
            .browser = "c=0,0,320,100 | a=0,0,100,20 | f=0,20,100,80 + 110,0,100,20 | p=0,20,10,20 | q=10,20,10,20 | r=110,0,10,20 | s=120,0,10,20 | z=110,20,100,10",
        },
        .{
            .what = "grid: the last item asks for a break after",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:100px;column-fill:auto"><div t=a style="height:20px;"></div><div t=f style="display:grid;grid-template-columns:10px 10px;justify-content:start;"><div t=p style="height:20px;width:10px;"></div><div t=q style="height:20px;width:10px;"></div><div t=r style="height:20px;width:10px;"></div><div t=s style="height:20px;width:10px;break-after:column"></div></div><div t=z style="height:10px;"></div></div>
            ,
            .browser = "c=0,0,320,100 | a=0,0,100,20 | f=0,20,100,40 | p=0,20,10,20 | q=10,20,10,20 | r=0,40,10,20 | s=10,40,10,20 | z=110,0,100,10",
        },
        .{
            .what = "grid: a block in the first item asks for a break before",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:100px;column-fill:auto"><div t=a style="height:20px;"></div><div t=f style="display:grid;grid-template-columns:10px 10px;justify-content:start;"><div t=p style="width:10px"><div t=x style="height:20px;break-before:column"></div></div><div t=q style="height:20px;width:10px;"></div><div t=r style="height:20px;width:10px;"></div><div t=s style="height:20px;width:10px;"></div></div></div>
            ,
            .browser = "c=0,0,320,100 | a=0,0,100,20 | f=110,0,100,40 | p=110,0,10,20 | x=110,0,10,20 | q=120,0,10,20 | r=110,20,10,20 | s=120,20,10,20",
        },
        .{
            .what = "grid: the container asks for a break before",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:100px;column-fill:auto"><div t=a style="height:20px;"></div><div t=f style="display:grid;grid-template-columns:10px 10px;justify-content:start;break-before:column"><div t=p style="height:20px;width:10px;"></div><div t=q style="height:20px;width:10px;"></div></div></div>
            ,
            .browser = "c=0,0,320,100 | a=0,0,100,20 | f=110,0,100,20 | p=110,0,10,20 | q=120,0,10,20",
        },
    });
}

test "what is in a box stands in its middle, or at its end, where no column parts it (CSS Align 3 5.1)" {
    // Of 8 pages the three are alike on 6; Chrome and Firefox on 2 more.
    try test_page.expectPieces(&.{
        .{
            .what = "a block of 30 behind another, center, H50",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto"><div t=z style="height:10px"></div><div t=a style="height:40px;align-content:center"><span t=A>A</span></div></div>
            ,
            .browser = "c=0,0,320,50 | z=0,0,100,10 | a=0,10,100,40 | A=0,25,10,10",
        },
        .{
            .what = "a block of 30 behind another, end, H50",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto"><div t=z style="height:10px"></div><div t=a style="height:40px;align-content:end"><span t=A>A</span></div></div>
            ,
            .browser = "c=0,0,320,50 | z=0,0,100,10 | a=0,10,100,40 | A=0,35,10,10",
        },
        .{
            .what = "a block of 30 behind another, unsafe center, H50",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto"><div t=z style="height:10px"></div><div t=a style="height:40px;align-content:unsafe center"><span t=A>A</span></div></div>
            ,
            .browser = "c=0,0,320,50 | z=0,0,100,10 | a=0,10,100,40 | A=0,25,10,10",
        },
        .{
            .what = "a block of 30 behind another, unsafe end, H50",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto"><div t=z style="height:10px"></div><div t=a style="height:40px;align-content:unsafe end"><span t=A>A</span></div></div>
            ,
            .browser = "c=0,0,320,50 | z=0,0,100,10 | a=0,10,100,40 | A=0,35,10,10",
        },
        .{
            .what = "a block of 30 behind another, space-between, H50",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto"><div t=z style="height:10px"></div><div t=a style="height:40px;align-content:space-between"><span t=A>A</span></div></div>
            ,
            .browser = "c=0,0,320,50 | z=0,0,100,10 | a=0,10,100,40 | A=0,15,10,10",
        },
        .{
            .what = "an item of 90 in a row, space-between, H50",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto"><div t=f style="display:flex;height:90px"><div t=a style="align-content:space-between"><span t=A>A</span></div></div></div>
            ,
            .browser = "c=0,0,320,50 | f=0,0,100,50 + 110,0,100,40 | a=0,0,10,50 + 110,0,10,40 | A=0,5,10,10",
        },
        .{
            .what = "a flex container of 90, centred items, H50",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto"><div t=f style="display:flex;height:90px;align-items:center"><div t=a><span t=A>A</span></div></div></div>
            ,
            .browser = "c=0,0,320,50 | f=0,0,100,50 + 110,0,100,40 | a=110,0,10,20 | A=110,5,10,10",
        },
        .{
            .what = "a flex column of 90, centred items, H50",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto"><div t=f style="display:flex;flex-direction:column;height:90px;justify-content:center"><div t=a><span t=A>A</span></div></div></div>
            ,
            .browser = "c=0,0,320,50 | f=0,0,100,50 + 110,0,100,40 | a=110,0,100,20 | A=110,5,10,10",
        },
    });
}

test "a box across the columns: they end above it, and others begin below it (CSS Multicol 1 6)" {
    // Of 21 pages the three are alike on 1; Chrome and Firefox on 15 more.
    try test_page.expectPieces(&.{
        .{
            .what = "one across first",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2"><div t=s style="height:10px;column-span:all"></div><div t=a style="height:20px"></div><div t=b style="height:20px"></div></div>
            ,
            .browser = "c=0,0,220,30 | s=0,0,220,10 | a=0,10,100,20 | b=120,10,100,20",
        },
        .{
            .what = "one across last",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2"><div t=a style="height:20px"></div><div t=b style="height:20px"></div><div t=s style="height:10px;column-span:all"></div></div>
            ,
            .browser = "c=0,0,220,30 | a=0,0,100,20 | b=120,0,100,20 | s=0,20,220,10",
        },
        .{
            .what = "one across",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2"><div t=a style="height:20px"></div><div t=b style="height:20px"></div><div t=s style="height:10px;column-span:all"></div><div t=d style="height:20px"></div><div t=e style="height:20px"></div></div>
            ,
            .browser = "c=0,0,220,50 | a=0,0,100,20 | b=120,0,100,20 | s=0,20,220,10 | d=0,30,100,20 | e=120,30,100,20",
        },
        .{
            .what = "one across, not even",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2"><div t=a style="height:30px"></div><div t=s style="height:10px;column-span:all"></div><div t=d style="height:15px"></div></div>
            ,
            .browser = "c=0,0,220,32.5 | a=0,0,100,15 + 120,0,100,15 | s=0,15,220,10 | d=0,25,100,7.5 + 120,25,100,7.5",
        },
        .{
            .what = "two across",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2"><div t=a style="height:20px"></div><div t=s style="height:10px;column-span:all;margin:8px 0"></div><div t=t style="height:10px;column-span:all;margin:5px 0"></div><div t=d style="height:20px"></div></div>
            ,
            .browser = "c=0,0,220,61 | a=0,0,100,10 + 120,0,100,10 | s=0,18,220,10 | t=0,36,220,10 | d=0,51,100,10 + 120,51,100,10",
        },
        .{
            .what = "one across in a box",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2"><div t=o><div t=a style="height:20px"></div><div t=s style="height:10px;column-span:all"></div><div t=d style="height:20px"></div></div></div>
            ,
            .browser = "c=0,0,220,30 | o=0,0,100,10 + 120,0,100,10 + 0,20,100,10 + 120,20,100,10 | a=0,0,100,10 + 120,0,100,10 | s=0,10,220,10 | d=0,20,100,10 + 120,20,100,10",
        },
        .{
            .what = "one across in a frame",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2"><div t=o style="border:4px solid;padding:3px"><div t=a style="height:20px"></div><div t=s style="height:10px;column-span:all"></div><div t=d style="height:20px"></div></div></div>
            ,
            .browser = "c=0,0,220,37 | o=0,0,100,13.5 + 120,0,100,13.5 + 0,23.5,100,13.5 + 120,23.5,100,13.5 | a=7,7,86,6.5 + 127,0,86,13.5 | s=0,13.5,220,10 | d=7,23.5,86,13.5 + 127,23.5,86,6.5",
        },
        .{
            .what = "one across with a margin",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2"><div t=a style="height:20px;margin-bottom:10px"></div><div t=s style="height:10px;column-span:all;margin:5px 10px"></div><div t=d style="height:20px;margin-top:10px"></div></div>
            ,
            .browser = "c=0,0,220,50 | a=0,0,100,15 + 120,0,100,5 | s=10,20,200,10 | d=0,45,100,5 + 120,35,100,15",
        },
        .{
            .what = "one across, filled",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2;height:60px;column-fill:auto"><div t=a style="height:20px"></div><div t=s style="height:10px;column-span:all"></div><div t=d style="height:50px"></div></div>
            ,
            .browser = "c=0,0,220,60 | a=0,0,100,10 + 120,0,100,10 | s=0,10,220,10 | d=0,20,100,40 + 120,20,100,10",
        },
        .{
            .what = "one across with a width",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2"><div t=a style="height:20px"></div><div t=s style="height:10px;column-span:all;width:50%;margin:auto"></div><div t=d style="height:20px"></div></div>
            ,
            .browser = "c=0,0,220,30 | a=0,0,100,10 + 120,0,100,10 | s=55,10,110,10 | d=0,20,100,10 + 120,20,100,10",
        },
        .{
            .what = "a heading across",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2"><div t=a>a0<br>a1<br>a2</div><div t=s style="column-span:all">aaaaaaaaaaaaaaa bbbbbb</div><div t=b>b0<br>b1<br>b2</div></div>
            ,
            .browser = "c=0,0,220,100 | a=0,0,100,40 + 120,0,100,20 | s=0,40,220,20 | b=0,60,100,40 + 120,60,100,20",
        },
        .{
            .what = "across in what holds",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2"><div t=o style="overflow:hidden"><div t=a style="height:20px"></div><div t=s style="height:10px;column-span:all"></div></div></div>
            ,
            .browser = "c=0,0,220,30 | o=0,0,100,30 | a=0,0,100,20 | s=0,20,100,10",
        },
        .{
            .what = "one in a box that is not to be parted",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px"><div t=f style="break-inside:avoid"><div t=g style="height:30px"></div><div t=s style="height:10px;column-span:all"></div><div t=h style="height:60px"></div></div></div>
            ,
            .browser = "c=0,0,320,60 | f=0,0,100,30 + 0,40,100,20 + 110,40,100,20 + 220,40,100,20 | g=0,0,100,30 | s=0,30,320,10 | h=0,40,100,20 + 110,40,100,20 + 220,40,100,20",
        },
        .{
            .what = "one in the first box of the first box",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px"><div t=f style="break-inside:avoid"><div t=g style=""><div t=s style="height:10px;column-span:all"></div><div t=h style="height:60px"></div></div></div></div>
            ,
            .browser = "c=0,0,320,30 | f=0,0,100,0 + 0,10,100,20 + 110,10,100,20 + 220,10,100,20 | g=0,0,100,0 + 0,10,100,20 + 110,10,100,20 + 220,10,100,20 | s=0,0,320,10 | h=0,10,100,20 + 110,10,100,20 + 220,10,100,20",
        },
        .{
            .what = "one in a box with a height of its own",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:2;column-gap:20px;width:220px"><div t=a style="height:60px"><div t=b style="height:20px;column-span:all"></div><div t=d style="height:30px"></div></div><div t=e style="height:20px"></div></div>
            ,
            .browser = "c=0,0,220,60 | a=0,0,100,0 + 0,20,100,40 + 120,20,100,20 | b=0,0,220,20 | d=0,20,100,30 | e=120,40,100,20",
        },
        .{
            .what = "... in its middle",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:2;column-gap:20px;width:220px"><div t=a style="height:60px"><div t=x style="height:20px"></div><div t=b style="height:20px;column-span:all"></div><div t=d style="height:30px"></div></div><div t=e style="height:20px"></div></div>
            ,
            .browser = "c=0,0,220,60 | a=0,0,100,10 + 120,0,100,10 + 0,30,100,30 + 120,30,100,10 | x=0,0,100,10 + 120,0,100,10 | b=0,10,220,20 | d=0,30,100,30 | e=120,40,100,20",
        },
        .{
            .what = "... at its end",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:2;column-gap:20px;width:220px"><div t=a style="height:100px"><div t=x style="height:20px"></div><div t=b style="height:20px;column-span:all"></div></div><div t=e style="height:20px"></div></div>
            ,
            .browser = "c=0,0,220,80 | a=0,0,100,10 + 120,0,100,10 + 0,30,100,50 + 120,30,100,30 | x=0,0,100,10 + 120,0,100,10 | b=0,10,220,20 | e=120,60,100,20",
        },
        .{
            .what = "... with borders",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:2;column-gap:20px;width:220px"><div t=a style="height:60px;border:3px solid"><div t=x style="height:20px"></div><div t=b style="height:20px;column-span:all"></div><div t=d style="height:30px"></div></div><div t=e style="height:20px"></div></div>
            ,
            .browser = "c=0,0,220,63 | a=0,0,100,11.5 + 120,0,100,11.5 + 0,31.5,100,31.5 + 120,31.5,100,11.5 | x=3,3,94,8.5 + 123,0,94,11.5 | b=0,11.5,220,20 | d=3,31.5,94,30 | e=120,43,100,20",
        },
        .{
            .what = "in one with a least height",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:2;column-gap:20px;width:220px"><div t=a style="min-height:100px"><div t=x style="height:20px"></div><div t=b style="height:20px;column-span:all"></div><div t=d style="height:30px"></div></div><div t=e style="height:20px"></div></div>
            ,
            .browser = "c=0,0,220,80 | a=0,0,100,10 + 120,0,100,10 + 0,30,100,50 + 120,30,100,30 | x=0,0,100,10 + 120,0,100,10 | b=0,10,220,20 | d=0,30,100,30 | e=120,60,100,20",
        },
        .{
            .what = "none in an item",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:2;column-gap:20px;width:220px"><div t=a style="display:flex"><div t=x style="width:40px"><div t=b style="height:20px;column-span:all"></div><div t=d style="height:30px"></div></div></div><div t=e style="height:20px"></div></div>
            ,
            .browser = "c=0,0,220,35 | a=0,0,100,35 + 120,0,100,15 | x=0,0,40,35 + 120,0,40,15 | b=0,0,40,20 | d=0,20,40,15 + 120,0,40,15 | e=120,15,100,20",
        },
        .{
            .what = "none in a float",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:2;column-gap:20px;width:220px"><div t=a style="float:left;width:40px"><div t=b style="height:20px;column-span:all"></div><div t=d style="height:30px"></div></div><div t=e style="height:20px"></div></div>
            ,
            .browser = "c=0,0,220,25 | a=0,0,40,25 + 120,0,40,25 | b=0,0,40,20 | d=0,20,40,5 + 120,0,40,25 | e=0,0,100,20",
        },
    });
}

// What `column-height` and `column-wrap` ask for. Chrome 160 has both; Firefox 162 and Safari 27.3 know neither.
test "columns of a height, and lines of them below one another (css-multicol-2 3, 4.2, 4.4)" {
    try test_page.expectPieces(&.{
        .{
            .what = "lines of two columns, below one another",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:2;column-fill:auto;width:100px;gap:0px;column-height:50px;column-wrap:wrap"><div t=a style="height:200px"></div></div>
            ,
            .browser = "c=0,0,100,100 | a=0,0,50,50 + 50,0,50,50 + 0,50,50,50 + 50,50,50,50",
        },
        .{
            .what = "the gap between two lines",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:2;column-fill:auto;width:100px;row-gap:10px;column-gap:20px;column-height:45px;column-wrap:wrap"><div t=a style="height:180px"></div></div>
            ,
            .browser = "c=0,0,100,100 | a=0,0,40,45 + 60,0,40,45 + 0,55,40,45 + 60,55,40,45",
        },
        .{
            .what = "no more than one column in each",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:100px;column-height:40px;column-wrap:wrap;gap:20px"><div t=a style="height:80px"></div></div>
            ,
            .browser = "c=0,0,100,100 | a=0,0,100,40 + 0,60,100,40",
        },
        .{
            .what = "as high as the container, for want of another height",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:2;column-fill:auto;width:100px;height:30px;row-gap:5px;column-gap:0px;column-wrap:wrap"><div t=a style="height:180px"></div></div>
            ,
            .browser = "c=0,0,100,30 | a=0,0,50,30 + 50,0,50,30 + 0,35,50,30 + 50,35,50,30 + 0,70,50,30 + 50,70,50,30",
        },
        .{
            .what = "the last line is as high as the others, and what is in it as high in each column",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:2;width:100px;gap:0px;column-height:25px;column-wrap:wrap"><div t=a style="height:160px"></div></div>
            ,
            .browser = "c=0,0,100,100 | a=0,0,50,25 + 50,0,50,25 + 0,25,50,25 + 50,25,50,25 + 0,50,50,25 + 50,50,50,25 + 0,75,50,5 + 50,75,50,5",
        },
        .{
            .what = "boxes across them, one with no room in the line",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:2;width:100px;row-gap:10px;column-gap:0px;column-height:20px;column-wrap:wrap"><div t=a style="height:10px"></div><div t=s style="column-span:all;height:5px"></div><div t=b style="height:30px"></div><div t=u style="column-span:all;height:15px"></div><div t=v style="column-span:all;height:15px"></div><div t=d style="height:30px"></div></div>
            ,
            .browser = "c=0,0,100,110 | a=0,0,50,5 + 50,0,50,5 | s=0,5,100,5 | b=0,10,50,10 + 50,10,50,10 + 0,30,50,5 + 50,30,50,5 | u=0,35,100,15 | v=0,60,100,15 | d=0,75,50,5 + 50,75,50,5 + 0,90,50,10 + 50,90,50,10",
        },
        .{
            .what = "a box across that is higher than a line goes over the gap",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:2;width:100px;row-gap:10px;column-gap:0px;column-height:20px;column-wrap:wrap"><div t=a style="height:20px"></div><div t=s style="column-span:all;height:25px"></div><div t=b style="height:60px"></div></div>
            ,
            .browser = "c=0,0,100,110 | a=0,0,50,10 + 50,0,50,10 | s=0,30,100,25 | b=0,60,50,20 + 50,60,50,20 + 0,90,50,10 + 50,90,50,10",
        },
        .{
            .what = "columns that have a height, and no lines",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:2;column-fill:auto;width:50px;height:400px;gap:0px;column-height:100px;column-wrap:nowrap"><div t=a style="height:400px"></div></div>
            ,
            .browser = "c=0,0,50,400 | a=0,0,25,100 + 25,0,25,100 + 50,0,25,100 + 75,0,25,100",
        },
        .{
            .what = "in the columns of another container: a line that has no room in one begins in the next, without the gap",
            .in = "line-height:20px",
            .page =
            \\<div t=o style="columns:2;column-fill:auto;width:100px;height:100px;gap:0px"><div t=c style="columns:2;column-fill:auto;column-height:25px;column-wrap:wrap;row-gap:10px;column-gap:0px"><div t=a style="height:300px"></div></div></div>
            ,
            .browser = "o=0,0,100,100 | c=0,0,50,100 + 50,0,50,95 | a=0,0,25,25 + 25,0,25,25 + 0,35,25,25 + 25,35,25,25 + 0,70,25,25 + 25,70,25,25 + 50,0,25,25 + 75,0,25,25 + 50,35,25,25 + 75,35,25,25 + 50,70,25,25 + 75,70,25,25",
        },
    });
}

test "a percentage of the height of a box across the columns is of what the container has between two insets (CSS Multicol 1 6, CSS Position 3 4)" {
    // (The three browsers are alike.)
    try test_page.expectBrowser(&.{
        .{
            .what = "with a margin that is a percentage of the width",
            .in = "height:300px",
            .page =
            \\<div t=a style="position:absolute;top:0;bottom:0;left:0;width:200px;margin-bottom:10%"><div t=c style="columns:2;column-gap:0;column-fill:auto;height:100%"><div t=s style="column-span:all;height:50%"></div></div></div>
            ,
            .browser = "a=0,0,200,260 | c=0,0,200,260 | s=0,0,200,130",
        },
        .{
            .what = "with a padding too",
            .in = "height:300px",
            .page =
            \\<div t=a style="position:absolute;top:0;bottom:0;left:0;width:200px;margin-bottom:10%;padding-top:5%"><div t=c style="columns:2;column-gap:0;column-fill:auto;height:100%"><div t=s style="column-span:all;height:50%"></div></div></div>
            ,
            .browser = "a=0,0,200,260 | c=0,20,200,240 | s=0,20,200,120",
        },
    });
    // (Chrome and Safari. Firefox has no such height for a box across.)
    try test_page.expectBrowser(&.{.{
        .what = "one that is stretched",
        .page =
        \\<div t=c style="columns:2;column-gap:0;column-fill:auto;width:200px;height:100px"><div t=s style="column-span:all;height:stretch">A</div></div>
        ,
        .browser = "c=0,0,200,100 | s=0,0,200,100",
    }});
}

test "a container of columns in what is around it (CSS Multicol 1 2, CSS Sizing 3 5)" {
    // Of 8 pages the three are alike on 5; Chrome and Firefox on 1 more, Firefox and Safari on 1.
    try test_page.expectPieces(&.{
        .{
            .what = "columns in columns",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2;height:60px;column-fill:auto"><div t=a style="height:20px"></div><div t=k style="width:220px;column-gap:20px;width:auto;columns:2;column-gap:10px"><div t=b style="height:20px"></div><div t=d style="height:20px"></div></div><div t=e style="height:40px"></div></div>
            ,
            .browser = "c=0,0,220,60 | a=0,0,100,20 | k=0,20,100,20 | b=0,20,45,20 | d=55,20,45,20 | e=0,40,100,20 + 120,0,100,20",
        },
        .{
            .what = "as wide as its contents",
            .in = "line-height:20px",
            .page =
            \\<div t=o style="display:inline-block"><div t=c style="width:220px;column-gap:20px;columns:2;width:auto"><b t=b>aaaa</b></div></div>
            ,
            .browser = "o=0,0,100,20 | c=0,0,100,20 | b=0,5,40,10",
        },
        .{
            .what = "as wide as its columns",
            .in = "line-height:20px",
            .page =
            \\<div t=o style="float:left"><div t=c style="width:220px;column-gap:20px;columns:3 50px;width:auto;column-gap:10px"><b t=b>aaaa bb</b></div></div>
            ,
            .browser = "o=0,0,230,20 | c=0,0,230,20 | b=0,5,70,10",
        },
        .{
            .what = "as an item",
            .in = "line-height:20px",
            .page =
            \\<div t=o style="display:flex;width:400px"><div t=c style="width:220px;column-gap:20px;columns:2;width:auto;flex:1"><div t=a style="height:20px"></div><div t=b style="height:20px"></div></div><div t=p>xx</div></div>
            ,
            .browser = "o=0,0,400,20 | c=0,0,380,20 | a=0,0,180,20 | b=200,0,180,20 | p=380,0,20,20",
        },
        .{
            .what = "an item of a row",
            .in = "line-height:20px",
            .page =
            \\<div t=o style="display:flex;width:400px"><div t=c style="width:220px;column-gap:20px;columns:2"><div t=a style="height:20px"></div><div t=b style="height:20px"></div></div><div t=h style="height:60px;width:10px"></div></div>
            ,
            .browser = "o=0,0,400,60 | c=0,0,220,60 | a=0,0,100,20 | b=120,0,100,20 | h=220,0,10,60",
        },
        .{
            .what = "on a line",
            .in = "line-height:20px",
            .page =
            \\<div t=o>x<div t=c style="width:220px;column-gap:20px;display:inline-block;columns:2"><div t=a>a0<br>a1<br>a2<br>a3</div></div><b t=y>y</b></div>
            ,
            .browser = "o=0,0,400,40 | c=10,0,220,40 | a=10,0,100,40 + 130,0,100,40 | y=230,25,10,10",
        },
        .{
            .what = "what comes after",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2"><div t=a style="height:20px"></div><div t=b style="height:20px"></div></div><div t=z style="height:10px"></div>
            ,
            .browser = "c=0,0,220,20 | a=0,0,100,20 | b=120,0,100,20 | z=0,20,400,10",
        },
        .{
            .what = "a flex container has none",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="width:220px;column-gap:20px;columns:2;display:flex"><div t=a style="height:20px;width:20px"></div><div t=b style="height:20px;width:20px"></div></div>
            ,
            .browser = "c=0,0,220,20 | a=0,0,20,20 | b=40,0,20,20",
        },
    });
}

test "a heading goes along with what is below it (CSS Fragmentation 3 3.1, 4.4)" {
    // Of 18 pages the three are alike on none; Firefox and Safari on 8 more.
    try test_page.expectPieces(&.{
        .{
            .what = "c2 h1 p1 m0/0 t0",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:2;column-gap:0"><div t=h style="margin:0px 0 0px;line-height:28px;break-after:avoid">A</div><div t=p style="margin:0px 0 0">A</div></div>
            ,
            .browser = "c=0,0,400,48 | h=0,0,200,28 | p=0,28,200,20",
        },
        .{
            .what = "c2 h1 p1 m8/16 t0",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:2;column-gap:0"><div t=h style="margin:0px 0 8px;line-height:28px;break-after:avoid">A</div><div t=p style="margin:16px 0 0">A</div></div>
            ,
            .browser = "c=0,0,400,64 | h=0,0,200,28 | p=0,44,200,20",
        },
        .{
            .what = "c2 h1 p1 m0/30 t24",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:2;column-gap:0"><div t=h style="margin:24px 0 0px;line-height:28px;break-after:avoid">A</div><div t=p style="margin:30px 0 0">A</div></div>
            ,
            .browser = "c=0,0,400,102 | h=0,24,200,28 | p=0,82,200,20",
        },
        .{
            .what = "c2 h1 p2 m0/0 t0",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:2;column-gap:0"><div t=h style="margin:0px 0 0px;line-height:28px;break-after:avoid">A</div><div t=p style="margin:0px 0 0">A<br>B</div></div>
            ,
            .browser = "c=0,0,400,68 | h=0,0,200,28 | p=0,28,200,40",
        },
        .{
            .what = "c2 h1 p2 m8/16 t24",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:2;column-gap:0"><div t=h style="margin:24px 0 8px;line-height:28px;break-after:avoid">A</div><div t=p style="margin:16px 0 0">A<br>B</div></div>
            ,
            .browser = "c=0,0,400,108 | h=0,24,200,28 | p=0,68,200,40",
        },
        .{
            .what = "c2 h2 p1 m0/0 t0",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:2;column-gap:0"><div t=h style="margin:0px 0 0px;line-height:28px;break-after:avoid">A<br>B</div><div t=p style="margin:0px 0 0">A</div></div>
            ,
            .browser = "c=0,0,400,56 | h=0,0,200,56 + 200,0,200,28 | p=200,28,200,20",
        },
        .{
            .what = "c2 h2 p1 m8/16 t0",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:2;column-gap:0"><div t=h style="margin:0px 0 8px;line-height:28px;break-after:avoid">A<br>B</div><div t=p style="margin:16px 0 0">A</div></div>
            ,
            .browser = "c=0,0,400,64 | h=0,0,200,64 + 200,0,200,28 | p=200,44,200,20",
        },
        .{
            .what = "c2 h2 p2 m0/0 t0",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:2;column-gap:0"><div t=h style="margin:0px 0 0px;line-height:28px;break-after:avoid">A<br>B</div><div t=p style="margin:0px 0 0">A<br>B</div></div>
            ,
            .browser = "c=0,0,400,68 | h=0,0,200,68 + 200,0,200,28 | p=200,28,200,40",
        },
        .{
            .what = "c2 h2 p2 m8/16 t24",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:2;column-gap:0"><div t=h style="margin:24px 0 8px;line-height:28px;break-after:avoid">A<br>B</div><div t=p style="margin:16px 0 0">A<br>B</div></div>
            ,
            .browser = "c=0,0,400,84 | h=0,24,200,60 + 200,0,200,28 | p=200,44,200,40",
        },
        .{
            .what = "c2 h2 p2 m0/30 t24",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:2;column-gap:0"><div t=h style="margin:24px 0 0px;line-height:28px;break-after:avoid">A<br>B</div><div t=p style="margin:30px 0 0">A<br>B</div></div>
            ,
            .browser = "c=0,0,400,98 | h=0,24,200,74 + 200,0,200,28 | p=200,58,200,40",
        },
        .{
            .what = "c2 h3 p2 m8/16 t0",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:2;column-gap:0"><div t=h style="margin:0px 0 8px;line-height:28px;break-after:avoid">A<br>B<br>A</div><div t=p style="margin:16px 0 0">A<br>B</div></div>
            ,
            .browser = "c=0,0,400,84 | h=0,0,200,84 + 200,0,200,28 | p=200,44,200,40",
        },
        .{
            .what = "c3 h1 p1 m8/16 t0",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:0"><div t=h style="margin:0px 0 8px;line-height:28px;break-after:avoid">A</div><div t=p style="margin:16px 0 0">A</div></div>
            ,
            .browser = "c=0,0,400,64 | h=0,0,133.328,28 | p=0,44,133.328,20",
        },
        .{
            .what = "c3 h2 p1 m0/0 t0",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:0"><div t=h style="margin:0px 0 0px;line-height:28px;break-after:avoid">A<br>B</div><div t=p style="margin:0px 0 0">A</div></div>
            ,
            .browser = "c=0,0,400,56 | h=0,0,133.328,56 + 133.328,0,133.328,28 | p=133.328,28,133.328,20",
        },
        .{
            .what = "c3 h2 p1 m8/16 t0",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:0"><div t=h style="margin:0px 0 8px;line-height:28px;break-after:avoid">A<br>B</div><div t=p style="margin:16px 0 0">A</div></div>
            ,
            .browser = "c=0,0,400,64 | h=0,0,133.328,64 + 133.328,0,133.328,28 | p=133.328,44,133.328,20",
        },
        .{
            .what = "c3 h2 p2 m0/0 t0",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:0"><div t=h style="margin:0px 0 0px;line-height:28px;break-after:avoid">A<br>B</div><div t=p style="margin:0px 0 0">A<br>B</div></div>
            ,
            .browser = "c=0,0,400,68 | h=0,0,133.328,68 + 133.328,0,133.328,28 | p=133.328,28,133.328,40",
        },
        .{
            .what = "c3 h2 p2 m8/16 t24",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:0"><div t=h style="margin:24px 0 8px;line-height:28px;break-after:avoid">A<br>B</div><div t=p style="margin:16px 0 0">A<br>B</div></div>
            ,
            .browser = "c=0,0,400,84 | h=0,24,133.328,60 + 133.328,0,133.328,28 | p=133.328,44,133.328,40",
        },
        .{
            .what = "c3 h2 p4 m0/0 t0",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:0"><div t=h style="margin:0px 0 0px;line-height:28px;break-after:avoid">A<br>B</div><div t=p style="margin:0px 0 0">A<br>B<br>A<br>B</div></div>
            ,
            .browser = "c=0,0,400,68 | h=0,0,133.328,68 + 133.328,0,133.328,28 | p=133.328,28,133.328,40 + 266.672,0,133.328,40",
        },
        .{
            .what = "c3 h3 p2 m8/16 t0",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:0"><div t=h style="margin:0px 0 8px;line-height:28px;break-after:avoid">A<br>B<br>A</div><div t=p style="margin:16px 0 0">A<br>B</div></div>
            ,
            .browser = "c=0,0,400,84 | h=0,0,133.328,84 + 133.328,0,133.328,28 | p=133.328,44,133.328,40",
        },
    });
}

test "what sticks out below items, and what is cut off below a margin" {
    // Of 14 pages the three are alike on none; Chrome and Firefox on 13 more.
    try test_page.expectPieces(&.{
        .{
            .what = "an item with a margin below,",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:4;column-gap:0px;"><div t=a style="display:flex"><div t=b style="height:40px;overflow:hidden;margin-bottom:10px;width:10px"></div></div></div>
            ,
            .browser = "c=0,0,400,40 | a=0,0,100,50 | b=0,0,10,40",
        },
        .{
            .what = "a flow root with a margin at its end,",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:4;column-gap:0px;"><div t=a style="display:flow-root"><div t=b style="height:40px;overflow:hidden;margin-bottom:10px"></div></div></div>
            ,
            .browser = "c=0,0,400,40 | a=0,0,100,40 | b=0,0,100,40",
        },
        .{
            .what = "an item with a margin below, min-height:60px",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:4;column-gap:0px;min-height:60px"><div t=a style="display:flex"><div t=b style="height:40px;overflow:hidden;margin-bottom:10px;width:10px"></div></div></div>
            ,
            .browser = "c=0,0,400,60 | a=0,0,100,50 | b=0,0,10,40",
        },
        .{
            .what = "a flow root with a margin at its end, min-height:60px",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:4;column-gap:0px;min-height:60px"><div t=a style="display:flow-root"><div t=b style="height:40px;overflow:hidden;margin-bottom:10px"></div></div></div>
            ,
            .browser = "c=0,0,400,60 | a=0,0,100,40 | b=0,0,100,40",
        },
        .{
            .what = "an item with a margin below, height:60px",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:4;column-gap:0px;height:60px"><div t=a style="display:flex"><div t=b style="height:40px;overflow:hidden;margin-bottom:10px;width:10px"></div></div></div>
            ,
            .browser = "c=0,0,400,60 | a=0,0,100,50 | b=0,0,10,40",
        },
        .{
            .what = "a flow root with a margin at its end, height:60px",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:4;column-gap:0px;height:60px"><div t=a style="display:flow-root"><div t=b style="height:40px;overflow:hidden;margin-bottom:10px"></div></div></div>
            ,
            .browser = "c=0,0,400,60 | a=0,0,100,40 | b=0,0,100,40",
        },
        .{
            .what = "an item with a margin below, column-fill:auto",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:4;column-gap:0px;column-fill:auto"><div t=a style="display:flex"><div t=b style="height:40px;overflow:hidden;margin-bottom:10px;width:10px"></div></div></div>
            ,
            .browser = "c=0,0,400,50 | a=0,0,100,50 | b=0,0,10,40",
        },
        .{
            .what = "a flow root with a margin at its end, column-fill:auto",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:4;column-gap:0px;column-fill:auto"><div t=a style="display:flow-root"><div t=b style="height:40px;overflow:hidden;margin-bottom:10px"></div></div></div>
            ,
            .browser = "c=0,0,400,50 | a=0,0,100,50 | b=0,0,100,40",
        },
        .{
            .what = "an item with a margin below, column-fill:auto;height:45px",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:4;column-gap:0px;column-fill:auto;height:45px"><div t=a style="display:flex"><div t=b style="height:40px;overflow:hidden;margin-bottom:10px;width:10px"></div></div></div>
            ,
            .browser = "c=0,0,400,45 | a=0,0,100,50 | b=0,0,10,40",
        },
        .{
            .what = "a flow root with a margin at its end, column-fill:auto;height:45px",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:4;column-gap:0px;column-fill:auto;height:45px"><div t=a style="display:flow-root"><div t=b style="height:40px;overflow:hidden;margin-bottom:10px"></div></div></div>
            ,
            .browser = "c=0,0,400,45 | a=0,0,100,45 | b=0,0,100,40",
        },
        .{
            .what = "an item with a margin below in a padding",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:4;column-gap:0px;"><div t=a style="display:flex;padding-bottom:5px"><div t=b style="height:40px;overflow:hidden;margin-bottom:10px;width:10px"></div></div></div>
            ,
            .browser = "c=0,0,400,55 | a=0,0,100,55 | b=0,0,10,40",
        },
        .{
            .what = "a flow root with a margin and a padding",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:4;column-gap:0px;"><div t=a style="display:flow-root;padding-bottom:5px"><div t=b style="height:40px;overflow:hidden;margin-bottom:10px"></div></div></div>
            ,
            .browser = "c=0,0,400,55 | a=0,0,100,55 | b=0,0,100,40",
        },
        .{
            .what = "a flow root with a margin, a box behind",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:4;column-gap:0px;"><div t=a style="display:flow-root"><div t=b style="height:40px;overflow:hidden;margin-bottom:10px"></div></div><div t=z style="height:20px;overflow:hidden;"></div></div>
            ,
            .browser = "c=0,0,400,40 | a=0,0,100,40 | b=0,0,100,40 | z=100,0,100,20",
        },
        .{
            .what = "a flow root with a margin, a box behind, 45",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:4;column-gap:0px;height:45px;column-fill:auto"><div t=a style="display:flow-root"><div t=b style="height:40px;overflow:hidden;margin-bottom:10px"></div></div><div t=z style="height:20px;overflow:hidden;"></div></div>
            ,
            .browser = "c=0,0,400,45 | a=0,0,100,45 | b=0,0,100,40 | z=100,0,100,20",
        },
    });
}

test "cards that keep together, as a page has them" {
    // Of 15 pages the three are alike on 2; Chrome and Firefox on 6 more, Firefox and Safari on 2.
    try test_page.expectPieces(&.{
        .{
            .what = "cards, 3",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:2;column-gap:0;height:400px;column-fill:auto"><div t=n3 style="margin-bottom:8px;padding:8px;break-inside:avoid;border:1px solid"><div t=n1 style="height:150px;overflow:hidden"></div><div t=n2>AAAAAAAAA<br>BBBBBBBB<br>AAAAAAA</div></div><div t=n6 style="margin-bottom:20px;padding:0px;break-inside:avoid;border:1px solid"><div t=n4 style="height:90px;overflow:hidden"></div><div t=n5>AAAAA<br>BBBBBBBBB</div></div><div t=n13 style="margin-bottom:20px;padding:8px;break-inside:avoid;border:1px solid"><div t=n7 style="height:150px;overflow:hidden"></div><div t=n8 style="margin:8px 0;line-height:24px">AAAAA</div><div t=n9>AAAAAA</div><div t=n10 style="display:flex;margin-top:8px"><div t=n11 style="width:30px;height:16px"></div><div t=n12 style="width:30px;height:16px"></div></div></div><div t=n16 style="margin-bottom:8px;padding:0px;break-inside:avoid"><div t=n14 style="margin:8px 0;line-height:24px">AAAAAAA</div><div t=n15>AAAAA</div></div><div t=n22 style="margin-bottom:16px;padding:12px;break-inside:avoid;border:1px solid"><div t=n17 style="margin:8px 0;line-height:24px">AAAAAAAAA</div><div t=n18>AAA<br>BBBBBBB<br>AAAAAAAA</div><div t=n19 style="display:flex;margin-top:8px"><div t=n20 style="width:30px;height:16px"></div><div t=n21 style="width:30px;height:16px"></div></div></div><div t=n26 style="margin-bottom:16px;padding:0px"><div t=n23 style="height:150px;overflow:hidden"></div><div t=n24 style="margin:8px 0;line-height:24px">AAAA<br>BBBBBBBB</div><div t=n25>AAAA<br>BBBBBBBB</div></div><div t=n32 style="margin-bottom:16px;padding:8px"><div t=n27 style="margin:8px 0;line-height:24px">AAAAA<br>BBB</div><div t=n28>AAAAAAAA<br>BBBBB</div><div t=n29 style="display:flex;margin-top:8px"><div t=n30 style="width:30px;height:16px"></div><div t=n31 style="width:30px;height:16px"></div></div></div><div t=n39 style="margin-bottom:8px;padding:8px;break-inside:avoid;border:1px solid"><div t=n33 style="height:150px;overflow:hidden"></div><div t=n34 style="margin:8px 0;line-height:24px">AAAAAAA<br>BBBBBB</div><div t=n35>AAAAA</div><div t=n36 style="display:flex;margin-top:8px"><div t=n37 style="width:30px;height:16px"></div><div t=n38 style="width:30px;height:16px"></div></div></div><div t=n46 style="margin-bottom:20px;padding:12px;border:1px solid"><div t=n40 style="height:90px;overflow:hidden"></div><div t=n41 style="margin:8px 0;line-height:24px">AAAA<br>BBBB</div><div t=n42>AAA<br>BBBBBBBBB<br>AAAAA</div><div t=n43 style="display:flex;margin-top:8px"><div t=n44 style="width:30px;height:16px"></div><div t=n45 style="width:30px;height:16px"></div></div></div><div t=n49 style="margin-bottom:16px;padding:0px;break-inside:avoid"><div t=n47 style="margin:8px 0;line-height:24px">AAA<br>BBBBB</div><div t=n48>AAAAA<br>BBBBBBBBB</div></div><div t=n55 style="margin-bottom:16px;padding:0px;break-inside:avoid"><div t=n50 style="margin:8px 0;line-height:24px">AAAA</div><div t=n51>AAAAAAAAA</div><div t=n52 style="display:flex;margin-top:8px"><div t=n53 style="width:30px;height:16px"></div><div t=n54 style="width:30px;height:16px"></div></div></div></div><div t=y>Y</div>
            ,
            .browser = "c=0,0,400,400 | n3=0,0,200,228 | n1=9,9,182,150 | n2=9,159,182,60 | n6=0,236,200,132 | n4=1,237,198,90 | n5=1,327,198,40 | n13=200,0,200,252 | n7=209,9,182,150 | n8=209,167,182,24 | n9=209,199,182,20 | n10=209,227,182,16 | n11=209,227,30,16 | n12=239,227,30,16 | n16=200,272,200,52 | n14=200,272,200,24 | n15=200,304,200,20 | n22=400,0,200,150 | n17=413,21,174,24 | n18=413,53,174,60 | n19=413,121,174,16 | n20=413,121,30,16 | n21=443,121,30,16 | n26=400,166,200,234 + 600,0,200,40 | n23=400,166,200,150 | n24=400,324,200,48 | n25=600,0,200,40 | n32=600,56,200,144 | n27=608,72,184,48 | n28=608,128,184,40 | n29=608,176,184,16 | n30=608,176,30,16 | n31=638,176,30,16 | n39=800,0,200,276 | n33=809,9,182,150 | n34=809,167,182,48 | n35=809,223,182,20 | n36=809,251,182,16 | n37=809,251,30,16 | n38=839,251,30,16 | n46=800,284,200,116 + 1000,0,200,153 | n40=813,297,174,90 | n41=1013,0,174,48 | n42=1013,56,174,60 | n43=1013,124,174,16 | n44=1013,124,30,16 | n45=1043,124,30,16 | n49=1000,173,200,96 | n47=1000,173,200,48 | n48=1000,229,200,40 | n55=1000,285,200,76 | n50=1000,285,200,24 | n51=1000,317,200,20 | n52=1000,345,200,16 | n53=1000,345,30,16 | n54=1030,345,30,16 | y=0,400,400,20",
        },
        .{
            .what = "cards, 14",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:4 90px;column-gap:0"><div t=n7 style="margin-bottom:20px;padding:8px"><div t=n1 style="height:90px;overflow:hidden"></div><div t=n2 style="margin:8px 0;line-height:24px">AAAAAAAAA<br>BBBB</div><div t=n3>AAAAAAAAA</div><div t=n4 style="display:flex;margin-top:8px"><div t=n5 style="width:30px;height:16px"></div><div t=n6 style="width:30px;height:16px"></div></div></div><div t=n11 style="margin-bottom:20px;padding:8px;break-inside:avoid"><div t=n8 style="height:60px;overflow:hidden"></div><div t=n9 style="margin:8px 0;line-height:24px">AAAAAA<br>BBBBB</div><div t=n10>AAAAAAAAA<br>BBBBBBBBB<br>AAAAA</div></div><div t=n14 style="margin-bottom:20px;padding:0px;break-inside:avoid"><div t=n12 style="height:60px;overflow:hidden"></div><div t=n13>AAAAAAA<br>BBBBBBBB</div></div><div t=n21 style="margin-bottom:16px;padding:12px;break-inside:avoid"><div t=n15 style="height:90px;overflow:hidden"></div><div t=n16 style="margin:8px 0;line-height:24px">AAAAAA</div><div t=n17>AAAA<br>BBB<br>AAAA<br>BBBBB<br>AAAAA<br>BBBBBBBB</div><div t=n18 style="display:flex;margin-top:8px"><div t=n19 style="width:30px;height:16px"></div><div t=n20 style="width:30px;height:16px"></div></div></div><div t=n24 style="margin-bottom:20px;padding:8px;break-inside:avoid;border:1px solid"><div t=n22 style="margin:8px 0;line-height:24px">AAAAAA</div><div t=n23>AAAAAA<br>BBBBBBB<br>AAA<br>BBBBBBB</div></div><div t=n31 style="margin-bottom:16px;padding:0px;break-inside:avoid;border:1px solid"><div t=n25 style="height:60px;overflow:hidden"></div><div t=n26 style="margin:8px 0;line-height:24px">AAAAAA</div><div t=n27>AAAAAAAA<br>BBBBBBB<br>AAAAAAAAA<br>BBBBBBBBB</div><div t=n28 style="display:flex;margin-top:8px"><div t=n29 style="width:30px;height:16px"></div><div t=n30 style="width:30px;height:16px"></div></div></div><div t=n34 style="margin-bottom:8px;padding:0px"><div t=n32 style="margin:8px 0;line-height:24px">AAAAAAAAA<br>BBBBBBBB</div><div t=n33>AAAAAAAA<br>BBBBBBBBB<br>AAAA<br>BBBBBBB<br>AAAAAAAA<br>BBBBBB</div></div><div t=n40 style="margin-bottom:20px;padding:0px"><div t=n35 style="margin:8px 0;line-height:24px">AAA</div><div t=n36>AAAAAAA<br>BBBB<br>AAAA<br>BBBBBB<br>AAAAAAA</div><div t=n37 style="display:flex;margin-top:8px"><div t=n38 style="width:30px;height:16px"></div><div t=n39 style="width:30px;height:16px"></div></div></div><div t=n43 style="margin-bottom:8px;padding:8px;break-inside:avoid;border:1px solid"><div t=n41 style="margin:8px 0;line-height:24px">AAAA</div><div t=n42>AAAAAAAAA<br>BBBBBB<br>AAA<br>BBBBBBB</div></div><div t=n46 style="margin-bottom:16px;padding:0px;break-inside:avoid"><div t=n44 style="height:90px;overflow:hidden"></div><div t=n45>AAAAAAAAA</div></div><div t=n48 style="margin-bottom:16px;padding:12px;break-inside:avoid"><div t=n47>AAAAAAAAA<br>BBBBBBB<br>AAAAAAAA</div></div></div><div t=y>Y</div>
            ,
            .browser = "c=0,0,400,554 | n7=0,0,100,214 | n1=8,8,84,90 | n2=8,106,84,48 | n3=8,162,84,20 | n4=8,190,84,16 | n5=8,190,30,16 | n6=38,190,30,16 | n11=0,234,100,200 | n8=8,242,84,60 | n9=8,310,84,48 | n10=8,366,84,60 | n14=0,454,100,100 | n12=0,454,100,60 | n13=0,514,100,40 | n21=100,0,100,298 | n15=112,12,76,90 | n16=112,110,76,24 | n17=112,142,76,120 | n18=112,270,76,16 | n19=112,270,30,16 | n20=142,270,30,16 | n24=100,314,100,138 | n22=109,331,82,24 | n23=109,363,82,80 | n31=200,0,100,206 | n25=201,1,98,60 | n26=201,69,98,24 | n27=201,101,98,80 | n28=201,189,98,16 | n29=201,189,30,16 | n30=231,189,30,16 | n34=200,222,100,176 | n32=200,222,100,48 | n33=200,278,100,120 | n40=200,406,100,148 + 300,0,100,8 | n35=200,406,100,24 | n36=200,438,100,100 | n37=200,546,100,8 + 300,0,100,8 | n38=200,546,30,8 + 300,0,30,8 | n39=230,546,30,8 + 330,0,30,8 | n43=300,28,100,138 | n41=309,45,82,24 | n42=309,77,82,80 | n46=300,174,100,110 | n44=300,174,100,90 | n45=300,264,100,20 | n48=300,300,100,84 | n47=312,312,76,60 | y=0,554,400,20",
        },
        .{
            .what = "cards, 27",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:4 90px;column-gap:0"><div t=n6 style="margin-bottom:8px;padding:0px;break-inside:avoid"><div t=n1 style="height:120px;overflow:hidden"></div><div t=n2>AAAAAAAA<br>BBBBB<br>AAAAAAA</div><div t=n3 style="display:flex;margin-top:8px"><div t=n4 style="width:30px;height:16px"></div><div t=n5 style="width:30px;height:16px"></div></div></div><div t=n9 style="margin-bottom:16px;padding:8px"><div t=n7 style="height:90px;overflow:hidden"></div><div t=n8>AAAAA</div></div><div t=n11 style="margin-bottom:8px;padding:0px"><div t=n10>AAAAA</div></div><div t=n14 style="margin-bottom:20px;padding:0px;break-inside:avoid;border:1px solid"><div t=n12 style="height:60px;overflow:hidden"></div><div t=n13>AAAAAAAAA<br>BBBB<br>AAAAAAAA</div></div><div t=n18 style="margin-bottom:20px;padding:12px;break-inside:avoid;border:1px solid"><div t=n15 style="height:90px;overflow:hidden"></div><div t=n16 style="margin:8px 0;line-height:24px">AAAAAAAA<br>BBBBBBBBB</div><div t=n17>AAAAAA<br>BBB<br>AAAAAAA<br>BBBB<br>AAAAAA</div></div><div t=n21 style="margin-bottom:8px;padding:0px;break-inside:avoid;border:1px solid"><div t=n19 style="margin:8px 0;line-height:24px">AAAAA<br>BBBBB</div><div t=n20>AAAAA<br>BBB<br>AAA</div></div><div t=n25 style="margin-bottom:20px;padding:8px;break-inside:avoid;border:1px solid"><div t=n22 style="height:120px;overflow:hidden"></div><div t=n23 style="margin:8px 0;line-height:24px">AAAA</div><div t=n24>AAAA</div></div><div t=n31 style="margin-bottom:8px;padding:12px;break-inside:avoid"><div t=n26 style="margin:8px 0;line-height:24px">AAAAAAA</div><div t=n27>AAAAAAAAA<br>BBBBBB</div><div t=n28 style="display:flex;margin-top:8px"><div t=n29 style="width:30px;height:16px"></div><div t=n30 style="width:30px;height:16px"></div></div></div><div t=n37 style="margin-bottom:20px;padding:0px;break-inside:avoid;border:1px solid"><div t=n32 style="margin:8px 0;line-height:24px">AAAAAAA</div><div t=n33>AAAAA<br>BBBB<br>AAAAAA<br>BBB<br>AAAAAAA</div><div t=n34 style="display:flex;margin-top:8px"><div t=n35 style="width:30px;height:16px"></div><div t=n36 style="width:30px;height:16px"></div></div></div><div t=n43 style="margin-bottom:16px;padding:12px;break-inside:avoid;border:1px solid"><div t=n38 style="margin:8px 0;line-height:24px">AAAA</div><div t=n39>AAAAAAA<br>BBBBBB<br>AAAA<br>BBBBBBB</div><div t=n40 style="display:flex;margin-top:8px"><div t=n41 style="width:30px;height:16px"></div><div t=n42 style="width:30px;height:16px"></div></div></div><div t=n47 style="margin-bottom:8px;padding:12px;break-inside:avoid;border:1px solid"><div t=n44 style="height:150px;overflow:hidden"></div><div t=n45 style="margin:8px 0;line-height:24px">AAAAAAAA<br>BBBBBBBBB</div><div t=n46>AAAAAA<br>BBBBBBBBB<br>AAAAAAA<br>BBBBBBBBB<br>AAA</div></div></div><div t=y>Y</div>
            ,
            .browser = "c=0,0,400,526 | n6=0,0,100,204 | n1=0,0,100,120 | n2=0,120,100,60 | n3=0,188,100,16 | n4=0,188,30,16 | n5=30,188,30,16 | n9=0,212,100,126 | n7=8,220,84,90 | n8=8,310,84,20 | n11=0,354,100,20 | n10=0,354,100,20 | n14=0,382,100,122 | n12=1,383,98,60 | n13=1,443,98,60 | n18=100,0,100,280 | n15=113,13,74,90 | n16=113,111,74,48 | n17=113,167,74,100 | n21=100,300,100,126 | n19=101,309,98,48 | n20=101,365,98,60 | n25=200,0,100,198 | n22=209,9,82,120 | n23=209,137,82,24 | n24=209,169,82,20 | n31=200,218,100,128 | n26=212,238,76,24 | n27=212,270,76,40 | n28=212,318,76,16 | n29=212,318,30,16 | n30=242,318,30,16 | n37=200,354,100,166 | n32=201,363,98,24 | n33=201,395,98,100 | n34=201,503,98,16 | n35=201,503,30,16 | n36=231,503,30,16 | n43=300,0,100,170 | n38=313,21,74,24 | n39=313,53,74,80 | n40=313,141,74,16 | n41=313,141,30,16 | n42=343,141,30,16 | n47=300,186,100,340 | n44=313,199,74,150 | n45=313,357,74,48 | n46=313,413,74,100 | y=0,526,400,20",
        },
        .{
            .what = "cards, 41",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:120px;column-gap:16px"><div t=n3 style="margin-bottom:20px;padding:8px;break-inside:avoid;border:1px solid"><div t=n1 style="margin:8px 0;line-height:24px">AAA</div><div t=n2>AAAAAAAAA<br>BBBBBB</div></div><div t=n6 style="margin-bottom:8px;padding:8px;break-inside:avoid"><div t=n4 style="margin:8px 0;line-height:24px">AAAA</div><div t=n5>AAAA<br>BBBBBBB<br>AAAAAAAA<br>BBBBBBBB</div></div><div t=n9 style="margin-bottom:8px;padding:0px;break-inside:avoid"><div t=n7 style="margin:8px 0;line-height:24px">AAAAAAA</div><div t=n8>AAAAA<br>BBBBB<br>AAA</div></div><div t=n11 style="margin-bottom:20px;padding:0px;break-inside:avoid;border:1px solid"><div t=n10>AAAAAAAA<br>BBBB<br>AAAAAA</div></div><div t=n18 style="margin-bottom:16px;padding:8px;break-inside:avoid"><div t=n12 style="height:120px;overflow:hidden"></div><div t=n13 style="margin:8px 0;line-height:24px">AAAAAAAA</div><div t=n14>AAAAAA</div><div t=n15 style="display:flex;margin-top:8px"><div t=n16 style="width:30px;height:16px"></div><div t=n17 style="width:30px;height:16px"></div></div></div><div t=n24 style="margin-bottom:8px;padding:0px;break-inside:avoid;border:1px solid"><div t=n19 style="margin:8px 0;line-height:24px">AAAAAAAA</div><div t=n20>AAAAAAAAA<br>BBBBBBBB<br>AAAAAAA<br>BBBBBB</div><div t=n21 style="display:flex;margin-top:8px"><div t=n22 style="width:30px;height:16px"></div><div t=n23 style="width:30px;height:16px"></div></div></div></div><div t=y>Y</div>
            ,
            .browser = "c=0,0,400,354 | n3=0,0,122.656,98 | n1=9,17,104.656,24 | n2=9,49,104.656,40 | n6=0,118,122.656,136 | n4=8,134,106.656,24 | n5=8,166,106.656,80 | n9=0,262,122.656,92 | n7=0,262,122.656,24 | n8=0,294,122.656,60 | n11=138.672,0,122.656,62 | n10=139.672,1,120.656,60 | n18=138.672,82,122.656,220 | n12=146.672,90,106.656,120 | n13=146.672,218,106.656,24 | n14=146.672,250,106.656,20 | n15=146.672,278,106.656,16 | n16=146.672,278,30,16 | n17=176.672,278,30,16 | n24=277.328,0,122.656,146 | n19=278.328,9,120.656,24 | n20=278.328,41,120.656,80 | n21=278.328,129,120.656,16 | n22=278.328,129,30,16 | n23=308.328,129,30,16 | y=0,354,400,20",
        },
        .{
            .what = "cards, 58",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:120px;column-gap:16px"><div t=n3 style="margin-bottom:8px;padding:0px;break-inside:avoid"><div t=n1 style="margin:8px 0;line-height:24px">AAAAAAAAA</div><div t=n2>AAAAAA<br>BBBBBBBB</div></div><div t=n8 style="margin-bottom:16px;padding:12px;break-inside:avoid;border:1px solid"><div t=n4>AAA<br>BBB</div><div t=n5 style="display:flex;margin-top:8px"><div t=n6 style="width:30px;height:16px"></div><div t=n7 style="width:30px;height:16px"></div></div></div></div><div t=y>Y</div>
            ,
            .browser = "c=0,0,400,90 | n3=0,8,122.656,72 | n1=0,8,122.656,24 | n2=0,40,122.656,40 | n8=138.672,0,122.656,90 | n4=151.672,13,96.656,40 | n5=151.672,61,96.656,16 | n6=151.672,61,30,16 | n7=181.672,61,30,16 | y=0,90,400,20",
        },
        .{
            .what = "cards, 76",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:4 90px;column-gap:0"><div t=n2 style="margin-bottom:20px;padding:12px;border:1px solid"><div t=n1>AAAAA<br>BBBBBBB<br>AAAA<br>BBBBBBBB<br>AAA</div></div><div t=n4 style="margin-bottom:20px;padding:0px"><div t=n3>AAAAAAAAA<br>BBBBBBB<br>AAAAAA<br>BBBBBB<br>AAAAAA<br>BBBBB</div></div><div t=n8 style="margin-bottom:8px;padding:12px;break-inside:avoid"><div t=n5 style="height:120px;overflow:hidden"></div><div t=n6 style="margin:8px 0;line-height:24px">AAAAAAA</div><div t=n7>AAAA<br>BBBBBBBBB<br>AAAAAAAAA</div></div><div t=n12 style="margin-bottom:20px;padding:8px;break-inside:avoid;border:1px solid"><div t=n9 style="height:120px;overflow:hidden"></div><div t=n10 style="margin:8px 0;line-height:24px">AAAAAAAA<br>BBB</div><div t=n11>AAAAA</div></div><div t=n15 style="margin-bottom:16px;padding:8px;break-inside:avoid"><div t=n13 style="height:150px;overflow:hidden"></div><div t=n14>AAA<br>BBBBBBB</div></div><div t=n19 style="margin-bottom:8px;padding:0px;break-inside:avoid;border:1px solid"><div t=n16 style="height:60px;overflow:hidden"></div><div t=n17 style="margin:8px 0;line-height:24px">AAAAAAAAA<br>BBBBB</div><div t=n18>AAAAAAAAA</div></div></div><div t=y>Y</div>
            ,
            .browser = "c=0,0,400,368 | n2=0,0,100,126 | n1=13,13,74,100 | n4=0,146,100,120 | n3=0,146,100,120 | n8=100,0,100,244 | n5=112,12,76,120 | n6=112,140,76,24 | n7=112,172,76,60 | n12=200,0,100,222 | n9=209,9,82,120 | n10=209,137,82,48 | n11=209,193,82,20 | n15=300,0,100,206 | n13=308,8,84,150 | n14=308,158,84,40 | n19=300,222,100,146 | n16=301,223,98,60 | n17=301,291,98,48 | n18=301,347,98,20 | y=0,368,400,20",
        },
        .{
            .what = "cards, 93",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:4 90px;column-gap:0;height:300px"><div t=n7 style="margin-bottom:16px;padding:0px;border:1px solid"><div t=n1 style="height:120px;overflow:hidden"></div><div t=n2 style="margin:8px 0;line-height:24px">AAAAAA<br>BBBBBB</div><div t=n3>AAAAAAAAA<br>BBBBBBB<br>AAAAAA<br>BBBBBBBBB</div><div t=n4 style="display:flex;margin-top:8px"><div t=n5 style="width:30px;height:16px"></div><div t=n6 style="width:30px;height:16px"></div></div></div><div t=n10 style="margin-bottom:16px;padding:8px;break-inside:avoid"><div t=n8 style="margin:8px 0;line-height:24px">AAAAAAAA<br>BBBBBB</div><div t=n9>AAAA<br>BBBBBBBB</div></div><div t=n12 style="margin-bottom:16px;padding:12px;break-inside:avoid"><div t=n11>AAAAA</div></div><div t=n19 style="margin-bottom:20px;padding:12px;break-inside:avoid;border:1px solid"><div t=n13 style="height:120px;overflow:hidden"></div><div t=n14 style="margin:8px 0;line-height:24px">AAAAA</div><div t=n15>AAAA<br>BBBBB</div><div t=n16 style="display:flex;margin-top:8px"><div t=n17 style="width:30px;height:16px"></div><div t=n18 style="width:30px;height:16px"></div></div></div></div><div t=y>Y</div>
            ,
            .browser = "c=0,0,400,300 | n7=0,0,100,250 + 100,0,100,65 | n1=1,1,98,120 | n2=1,129,98,48 | n3=1,185,98,65 + 101,0,98,40 | n4=101,48,98,16 | n5=101,48,30,16 | n6=131,48,30,16 | n10=100,81,100,120 | n8=108,97,84,48 | n9=108,153,84,40 | n12=200,0,100,44 | n11=212,12,76,20 | n19=300,0,100,250 | n13=313,13,74,120 | n14=313,141,74,24 | n15=313,173,74,40 | n16=313,221,74,16 | n17=313,221,30,16 | n18=343,221,30,16 | y=0,300,400,20",
        },
        .{
            .what = "cards, 111",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:120px;column-gap:0;height:300px;column-fill:auto"><div t=n2 style="margin-bottom:20px;padding:8px;break-inside:avoid"><div t=n1>AAAA<br>BBBBBB<br>AAA<br>BBBBBB</div></div><div t=n6 style="margin-bottom:16px;padding:12px;break-inside:avoid;border:1px solid"><div t=n3 style="height:150px;overflow:hidden"></div><div t=n4 style="margin:8px 0;line-height:24px">AAA<br>BBBBBBBBB</div><div t=n5>AAAAAA</div></div><div t=n9 style="margin-bottom:20px;padding:8px;break-inside:avoid;border:1px solid"><div t=n7 style="margin:8px 0;line-height:24px">AAAAAAAA<br>BBBBBBBB</div><div t=n8>AAAAAAAA<br>BBBBBBBBB<br>AAAA<br>BBBBBBB</div></div></div><div t=y>Y</div>
            ,
            .browser = "c=0,0,400,300 | n2=0,0,133.328,96 | n1=8,8,117.328,80 | n6=133.328,0,133.328,260 | n3=146.328,13,107.328,150 | n4=146.328,171,107.328,48 | n5=146.328,227,107.328,20 | n9=266.672,0,133.328,162 | n7=275.672,17,115.328,48 | n8=275.672,73,115.328,80 | y=0,300,400,20",
        },
        .{
            .what = "cards, 134",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:120px;column-gap:0"><div t=n2 style="margin-bottom:16px;padding:12px;break-inside:avoid"><div t=n1>AAAAAAAA<br>BBB<br>AAAAAAA<br>BBBBBBB</div></div><div t=n4 style="margin-bottom:8px;padding:0px;break-inside:avoid;border:1px solid"><div t=n3>AAAAAA<br>BBBBBBBBB<br>AAAAA</div></div><div t=n7 style="margin-bottom:16px;padding:12px;break-inside:avoid"><div t=n5 style="margin:8px 0;line-height:24px">AAAAAAAAA<br>BBBBBBB</div><div t=n6>AAAAAAA<br>BBBBBBBB<br>AAAAAAA<br>BBBBBBBB<br>AAAAAAAAA</div></div><div t=n10 style="margin-bottom:8px;padding:8px;border:1px solid"><div t=n8 style="margin:8px 0;line-height:24px">AAA</div><div t=n9>AAAAAA<br>BBBB</div></div></div><div t=y>Y</div>
            ,
            .browser = "c=0,0,400,188 | n2=0,0,133.328,104 | n1=12,12,109.328,80 | n4=0,120,133.328,62 | n3=1,121,131.328,60 | n7=133.328,0,133.328,188 | n5=145.328,20,109.328,48 | n6=145.328,76,109.328,100 | n10=266.672,0,133.328,98 | n8=275.672,17,115.328,24 | n9=275.672,49,115.328,40 | y=0,188,400,20",
        },
        .{
            .what = "cards, 152",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:2;column-gap:20px;height:200px;column-fill:auto"><div t=n3 style="margin-bottom:8px;padding:8px;break-inside:avoid;border:1px solid"><div t=n1 style="margin:8px 0;line-height:24px">AAAAAAA</div><div t=n2>AAAAAAAAA<br>BBBBBB<br>AAA</div></div><div t=n6 style="margin-bottom:16px;padding:12px;break-inside:avoid;border:1px solid"><div t=n4 style="margin:8px 0;line-height:24px">AAAAA<br>BBBBBBB</div><div t=n5>AAAA</div></div><div t=n12 style="margin-bottom:8px;padding:8px;break-inside:avoid"><div t=n7 style="margin:8px 0;line-height:24px">AAAAA</div><div t=n8>AAAAAAA<br>BBBBBB<br>AAAAAAAA<br>BBBBBBBB</div><div t=n9 style="display:flex;margin-top:8px"><div t=n10 style="width:30px;height:16px"></div><div t=n11 style="width:30px;height:16px"></div></div></div><div t=n16 style="margin-bottom:8px;padding:0px;break-inside:avoid;border:1px solid"><div t=n13 style="height:60px;overflow:hidden"></div><div t=n14 style="margin:8px 0;line-height:24px">AAAAA</div><div t=n15>AAAAAAAAA<br>BBB<br>AAAAA<br>BBBB</div></div><div t=n19 style="margin-bottom:8px;padding:12px"><div t=n17 style="margin:8px 0;line-height:24px">AAAAAAAA</div><div t=n18>AAAAAAAAA<br>BBB<br>AAA<br>BBBBBBBBB<br>AAAAAAAA<br>BBBBBBB</div></div><div t=n22 style="margin-bottom:16px;padding:8px;break-inside:avoid;border:1px solid"><div t=n20 style="height:60px;overflow:hidden"></div><div t=n21>AAA<br>BBBB<br>AAA<br>BBB</div></div><div t=n25 style="margin-bottom:20px;padding:0px"><div t=n23 style="height:90px;overflow:hidden"></div><div t=n24>AAA<br>BBBBBB<br>AAAAAAA<br>BBB<br>AAAAAAA<br>BBBBB</div></div><div t=n29 style="margin-bottom:20px;padding:12px"><div t=n26 style="height:150px;overflow:hidden"></div><div t=n27 style="margin:8px 0;line-height:24px">AAAAAAAA</div><div t=n28>AAA<br>BBBBBBBB<br>AAAAAAAAA<br>BBBBBBB<br>AAAAAAAA</div></div><div t=n35 style="margin-bottom:20px;padding:8px;break-inside:avoid;border:1px solid"><div t=n30 style="height:60px;overflow:hidden"></div><div t=n31>AAAAAA<br>BBBBBBB<br>AAAAAA<br>BBBBBB<br>AAA<br>BBBBB</div><div t=n32 style="display:flex;margin-top:8px"><div t=n33 style="width:30px;height:16px"></div><div t=n34 style="width:30px;height:16px"></div></div></div></div><div t=y>Y</div>
            ,
            .browser = "c=0,0,400,200 | n3=0,0,190,118 | n1=9,17,172,24 | n2=9,49,172,60 | n6=210,0,190,110 | n4=223,21,164,48 | n5=223,77,164,20 | n12=420,0,190,160 | n7=428,16,174,24 | n8=428,48,174,80 | n9=428,136,174,16 | n10=428,136,30,16 | n11=458,136,30,16 | n16=630,0,190,182 | n13=631,1,188,60 | n14=631,69,188,24 | n15=631,101,188,80 | n19=840,0,190,184 | n17=852,20,166,24 | n18=852,52,166,120 | n22=1050,0,190,158 | n20=1059,9,172,60 | n21=1059,69,172,80 | n25=1260,0,190,200 + 1470,0,190,40 | n23=1260,0,190,90 | n24=1260,90,190,110 + 1470,0,190,40 | n29=1680,0,190,200 + 1890,0,190,112 | n26=1692,12,166,150 | n27=1692,170,166,24 | n28=1902,0,166,100 | n35=2100,0,190,200 + 2310,0,190,22 | n30=2109,9,172,60 | n31=2109,69,172,120 | n32=2109,197,172,3 + 2319,0,172,13 | n33=2109,197,30,3 + 2319,0,30,13 | n34=2139,197,30,3 + 2349,0,30,13 | y=0,200,400,20",
        },
        .{
            .what = "cards, 170",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:4 90px;column-gap:16px"><div t=n4 style="margin-bottom:8px;padding:8px;break-inside:avoid;border:1px solid"><div t=n1 style="height:150px;overflow:hidden"></div><div t=n2 style="margin:8px 0;line-height:24px">AAAAAAA<br>BBBBBBB</div><div t=n3>AAAA<br>BBBBBBB<br>AAAAAAAAA<br>BBB<br>AAAAAAAA</div></div><div t=n8 style="margin-bottom:8px;padding:12px;break-inside:avoid;border:1px solid"><div t=n5 style="height:120px;overflow:hidden"></div><div t=n6 style="margin:8px 0;line-height:24px">AAAA<br>BBBB</div><div t=n7>AAAAA</div></div></div><div t=y>Y</div>
            ,
            .browser = "c=0,0,400,332 | n4=0,0,122.656,332 | n1=9,9,104.656,150 | n2=9,167,104.656,48 | n3=9,223,104.656,100 | n8=138.672,0,122.656,230 | n5=151.672,13,96.656,120 | n6=151.672,141,96.656,48 | n7=151.672,197,96.656,20 | y=0,332,400,20",
        },
        .{
            .what = "cards, 201",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:120px;column-gap:16px"><div t=n6 style="margin-bottom:20px;padding:12px;break-inside:avoid"><div t=n1 style="margin:8px 0;line-height:24px">AAAAAAAAA<br>BBBBBB</div><div t=n2>AAAAAAAA<br>BBB<br>AAAAAAAA</div><div t=n3 style="display:flex;margin-top:8px"><div t=n4 style="width:30px;height:16px"></div><div t=n5 style="width:30px;height:16px"></div></div></div><div t=n9 style="margin-bottom:16px;padding:0px;break-inside:avoid"><div t=n7 style="margin:8px 0;line-height:24px">AAA</div><div t=n8>AAAAAAAAA<br>BBBBBB<br>AAAA<br>BBBBB</div></div></div><div t=y>Y</div>
            ,
            .browser = "c=0,0,400,172 | n6=0,0,122.656,172 | n1=12,20,98.656,48 | n2=12,76,98.656,60 | n3=12,144,98.656,16 | n4=12,144,30,16 | n5=42,144,30,16 | n9=138.672,0,122.656,112 | n7=138.672,0,122.656,24 | n8=138.672,32,122.656,80 | y=0,172,400,20",
        },
        .{
            .what = "cards, 226",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:2;column-gap:20px"><div t=n7 style="margin-bottom:16px;padding:0px;break-inside:avoid;border:1px solid"><div t=n1 style="height:60px;overflow:hidden"></div><div t=n2 style="margin:8px 0;line-height:24px">AAAAAAAA<br>BBBBBB</div><div t=n3>AAAAA<br>BBBBBBB<br>AAAAAA<br>BBBBBBBB<br>AAAAA<br>BBBBBBBBB</div><div t=n4 style="display:flex;margin-top:8px"><div t=n5 style="width:30px;height:16px"></div><div t=n6 style="width:30px;height:16px"></div></div></div><div t=n11 style="margin-bottom:16px;padding:12px"><div t=n8 style="height:150px;overflow:hidden"></div><div t=n9 style="margin:8px 0;line-height:24px">AAAAA<br>BBBBBBBBB</div><div t=n10>AAAAAAA<br>BBBB<br>AAAAAAA</div></div><div t=n14 style="margin-bottom:16px;padding:8px;break-inside:avoid"><div t=n12 style="margin:8px 0;line-height:24px">AAAAAAAAA<br>BBBBBBB</div><div t=n13>AAAAAA<br>BBBBBBBBB</div></div><div t=n18 style="margin-bottom:8px;padding:0px;border:1px solid"><div t=n15 style="height:120px;overflow:hidden"></div><div t=n16 style="margin:8px 0;line-height:24px">AAAAAAAA</div><div t=n17>AAA</div></div><div t=n23 style="margin-bottom:20px;padding:0px"><div t=n19>AAAA<br>BBBBBBBBB</div><div t=n20 style="display:flex;margin-top:8px"><div t=n21 style="width:30px;height:16px"></div><div t=n22 style="width:30px;height:16px"></div></div></div><div t=n27 style="margin-bottom:16px;padding:0px;break-inside:avoid"><div t=n24 style="height:120px;overflow:hidden"></div><div t=n25 style="margin:8px 0;line-height:24px">AAAAAAAA</div><div t=n26>AAAAA<br>BBBB</div></div><div t=n30 style="margin-bottom:16px;padding:0px;break-inside:avoid;border:1px solid"><div t=n28 style="margin:8px 0;line-height:24px">AAAAAAA</div><div t=n29>AAA<br>BBBBBB</div></div><div t=n33 style="margin-bottom:16px;padding:12px;border:1px solid"><div t=n31 style="margin:8px 0;line-height:24px">AAAAAAAAA<br>BBBBB</div><div t=n32>AAA<br>BBBBBBBBB</div></div><div t=n39 style="margin-bottom:8px;padding:8px;break-inside:avoid"><div t=n34 style="margin:8px 0;line-height:24px">AAAAAAAAA<br>BBBBBBBB</div><div t=n35>AAAA<br>BBBBBBBB<br>AAAA<br>BBB<br>AAAAAAAA</div><div t=n36 style="display:flex;margin-top:8px"><div t=n37 style="width:30px;height:16px"></div><div t=n38 style="width:30px;height:16px"></div></div></div><div t=n45 style="margin-bottom:16px;padding:12px;break-inside:avoid;border:1px solid"><div t=n40 style="margin:8px 0;line-height:24px">AAAAAAA</div><div t=n41>AAAAAAAA</div><div t=n42 style="display:flex;margin-top:8px"><div t=n43 style="width:30px;height:16px"></div><div t=n44 style="width:30px;height:16px"></div></div></div></div><div t=y>Y</div>
            ,
            .browser = "c=0,0,400,904 | n7=0,0,190,270 | n1=1,1,188,60 | n2=1,69,188,48 | n3=1,125,188,120 | n4=1,253,188,16 | n5=1,253,30,16 | n6=31,253,30,16 | n11=0,286,190,298 | n8=12,298,166,150 | n9=12,456,166,48 | n10=12,512,166,60 | n14=0,600,190,120 | n12=8,616,174,48 | n13=8,672,174,40 | n18=0,736,190,168 + 210,0,190,21 | n15=1,737,188,120 | n16=1,865,188,24 | n17=211,0,188,20 | n23=210,29,190,64 | n19=210,29,190,40 | n20=210,77,190,16 | n21=210,77,30,16 | n22=240,77,30,16 | n27=210,113,190,200 | n24=210,113,190,120 | n25=210,241,190,24 | n26=210,273,190,40 | n30=210,329,190,82 | n28=211,338,188,24 | n29=211,370,188,40 | n33=210,427,190,130 | n31=223,448,164,48 | n32=223,504,164,40 | n39=210,573,190,204 | n34=218,589,174,48 | n35=218,645,174,100 | n36=218,753,174,16 | n37=218,753,30,16 | n38=248,753,30,16 | n45=210,785,190,110 | n40=223,806,164,24 | n41=223,838,164,20 | n42=223,866,164,16 | n43=223,866,30,16 | n44=253,866,30,16 | y=0,904,400,20",
        },
        .{
            .what = "cards, 251",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:4 90px;column-gap:0"><div t=n6 style="margin-bottom:20px;padding:12px;break-inside:avoid"><div t=n1 style="margin:8px 0;line-height:24px">AAAAAAAA<br>BBBB</div><div t=n2>AAAAAAAA</div><div t=n3 style="display:flex;margin-top:8px"><div t=n4 style="width:30px;height:16px"></div><div t=n5 style="width:30px;height:16px"></div></div></div><div t=n10 style="margin-bottom:20px;padding:8px;break-inside:avoid;border:1px solid"><div t=n7 style="height:60px;overflow:hidden"></div><div t=n8 style="margin:8px 0;line-height:24px">AAAA</div><div t=n9>AAAAA<br>BBBBBBB<br>AAAAAA<br>BBBBB</div></div><div t=n13 style="margin-bottom:20px;padding:8px;break-inside:avoid"><div t=n11 style="height:90px;overflow:hidden"></div><div t=n12>AAAAAAAAA<br>BBBBBBBB<br>AAAAAA</div></div><div t=n16 style="margin-bottom:8px;padding:8px;break-inside:avoid;border:1px solid"><div t=n14 style="margin:8px 0;line-height:24px">AAAAAA<br>BBB</div><div t=n15>AAAAAAAA<br>BBBBB</div></div><div t=n22 style="margin-bottom:20px;padding:0px;break-inside:avoid;border:1px solid"><div t=n17 style="margin:8px 0;line-height:24px">AAAAAAAAA</div><div t=n18>AAAAAAA<br>BBB<br>AAA<br>BBB</div><div t=n19 style="display:flex;margin-top:8px"><div t=n20 style="width:30px;height:16px"></div><div t=n21 style="width:30px;height:16px"></div></div></div></div><div t=y>Y</div>
            ,
            .browser = "c=0,0,400,276 | n6=0,0,100,132 | n1=12,20,76,48 | n2=12,76,76,20 | n3=12,104,76,16 | n4=12,104,30,16 | n5=42,104,30,16 | n10=100,0,100,198 | n7=109,9,82,60 | n8=109,77,82,24 | n9=109,109,82,80 | n13=200,0,100,166 | n11=208,8,84,90 | n12=208,98,84,60 | n16=300,0,100,122 | n14=309,17,82,48 | n15=309,73,82,40 | n22=300,130,100,146 | n17=301,139,98,24 | n18=301,171,98,80 | n19=301,259,98,16 | n20=301,259,30,16 | n21=331,259,30,16 | y=0,276,400,20",
        },
        .{
            .what = "cards, 283",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:120px;column-gap:16px"><div t=n2 style="margin-bottom:8px;padding:12px;break-inside:avoid;border:1px solid"><div t=n1>AAAAA<br>BBBBBBBB<br>AAAAAA<br>BBBBB<br>AAA<br>BBBBBBBB</div></div><div t=n6 style="margin-bottom:16px;padding:8px;break-inside:avoid"><div t=n3 style="height:90px;overflow:hidden"></div><div t=n4 style="margin:8px 0;line-height:24px">AAA<br>BBBBBBBBB</div><div t=n5>AAAAAA<br>BBB<br>AAAAAAA<br>BBBBB<br>AAAAAAA</div></div><div t=n9 style="margin-bottom:16px;padding:8px;break-inside:avoid"><div t=n7 style="margin:8px 0;line-height:24px">AAAAAAAAA<br>BBBBB</div><div t=n8>AAAAAAAAA<br>BBBBBBBB<br>AAAA<br>BBBBBBBBB</div></div></div><div t=y>Y</div>
            ,
            .browser = "c=0,0,400,270 | n2=0,0,122.656,146 | n1=13,13,96.656,120 | n6=138.672,0,122.656,270 | n3=146.672,8,106.656,90 | n4=146.672,106,106.656,48 | n5=146.672,162,106.656,100 | n9=277.328,0,122.656,160 | n7=285.328,16,106.656,48 | n8=285.328,72,106.656,80 | y=0,270,400,20",
        },
    });
}

test "an article in columns: headings, paragraphs, lists, quotes, floats and a title across" {
    // Of 20 pages the three are alike on 1; Chrome and Firefox on 1 more, Chrome and Safari on 1, Firefox and Safari on 2.
    try test_page.expectPieces(&.{
        .{
            .what = "an article, 1",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:4 90px;column-gap:20px"><div t=n1 style="margin:16px 0">AAAAAAA<br>BBBBB<br>AAA<br>BBBBBBBBB<br>AAA<br>BBBBB<br>AAAAAA<br>BBBBB</div><div t=n2 style="margin:16px 0">AAAAAAA<br>BBBB<br>AAAAAAA<br>BBBB<br>AAAA<br>BBBB<br>AAA</div><div t=n3 style="margin:16px 0;height:60px;overflow:hidden"></div><div t=n4 style="margin:24px 0 8px;line-height:28px;break-after:avoid">AAAAAAA<br>BBBBBBBB</div><div t=n5 style="margin:16px 0">AAAAAAAAA<br>BBBBBB<br>AAAAAAAA<br>BBBBBBB<br>AAAAAAAAA<br>BBBBB<br>AAAAAAAAA<br>BBBBBBB</div><div t=n6 style="margin:16px;padding:8px;border-left:3px solid">AAAA<br>BBBBBBBBB<br>AAAAAA<br>BBBBBBBB<br>AAAAAAAA</div><div t=n7 style="margin:16px 0">AAAAAA<br>BBBBB<br>AAAAAA<br>BBBBBBB</div><div t=n8 style="margin:16px 0">AAAAAAAA<br>BBBBBB<br>AAAAAA<br>BBBBB<br>AAAAAAA<br>BBBBBBBB</div><div t=n9 style="margin:16px 0">AAAAAA<br>BBBBBBBB<br>AAAA<br>BBBBB<br>AAAAAAAAA<br>BBBBBBBB<br>AAAAAAAAA<br>BBBB</div><div t=n10 style="margin:16px 0">AAAAAAAAA<br>BBBBBB<br>AAAAA<br>BBBBB<br>AAAAAAAAA</div></div><div t=y>Y</div>
            ,
            .browser = "c=0,0,400,460 | n1=0,16,120,160 | n2=0,192,120,140 | n3=0,348,120,60 | n4=140,0,120,56 | n5=140,72,120,160 | n6=156,248,88,116 | n7=140,380,120,80 | n8=280,0,120,120 | n9=280,136,120,160 | n10=280,312,120,100 | y=0,460,400,20",
        },
        .{
            .what = "an article, 9",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:20px"><div t=n1 style="margin:16px 0">AAAAAA<br>BBBB<br>AAAA<br>BBBBBB<br>AAAAAAA</div><div t=n2 style="margin:16px 0;padding-left:20px"><div t=n3 style="margin-bottom:4px">AAAAAAA</div><div t=n4 style="margin-bottom:4px">AAA</div><div t=n5 style="margin-bottom:4px">AAAA<br>BBBBBBB</div><div t=n6 style="margin-bottom:4px">AAAAAAAAA</div><div t=n7 style="margin-bottom:4px">AAA<br>BBBBBBBBB</div></div><div t=n8 style="margin:24px 0 8px;line-height:28px;break-after:avoid">AAAA</div><div t=n9 style="margin:16px 0">AAAA<br>BBBBBBBB<br>AAAAAAAA<br>BBBBBBBB<br>AAAAA<br>BBBBBB<br>AAAA</div><div t=n10 style="margin:16px 0">AAAA<br>BBBBBBB</div><div t=n11 style="margin:16px 0">AAA<br>BBBBB<br>AAAAAAA<br>BBBB<br>AAAAAAAA<br>BBBBBBB<br>AAAAA</div><div t=n12 style="margin:16px 0;height:60px;overflow:hidden"></div><div t=n13 style="margin:16px 0">AAAAAA<br>BBBBBBBBB<br>AAAAA<br>BBBBBBBBB</div></div><div t=y>Y</div>
            ,
            .browser = "c=0,0,400,298.672 | n1=0,16,120,100 | n2=0,132,120,156 | n3=20,132,100,20 | n4=20,156,100,20 | n5=20,180,100,40 | n6=20,224,100,20 | n7=20,248,100,40 | n8=140,0,120,28 | n9=140,44,120,140 | n10=140,200,120,40 | n11=140,256,120,42.672 + 280,0,120,100 | n12=280,116,120,60 | n13=280,192,120,80 | y=0,298.672,400,20",
        },
        .{
            .what = "an article, 22",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:20px;height:200px"><div t=n15 style="column-span:all;margin:16px 0;line-height:30px">AAAAAAAA</div><div t=n1 style="margin:24px 0 8px;line-height:28px;break-after:avoid">AAAA<br>BBBBBBB</div><div t=n2 style="margin:24px 0 8px;line-height:28px;break-after:avoid">AAAAAAAA</div><div t=n3 style="margin:16px 0;padding-left:20px"><div t=n4 style="margin-bottom:4px">AAAAAAAA</div><div t=n5 style="margin-bottom:4px">AAAAAA</div></div><div t=n6 style="margin:16px 0">AAAAA</div><div t=n7 style="margin:16px 0">AAAAAA<br>BBB<br>AAAAAAA<br>BBBBB<br>AAAAAAAAA</div><div t=n8 style="margin:16px;padding:8px;border-left:3px solid">AAAAAAA<br>BBBBB</div><div t=n9 style="margin:24px 0 8px;line-height:28px;break-after:avoid">AAAAA<br>BBBBBBBBB</div><div t=n10 style="margin:16px 0">AAAAAAAAA<br>BBBBBB<br>AAAAA<br>BBBBBBB<br>AAAAAAA</div><div t=n11 style="margin:16px 0">AAA</div><div t=n12 style="margin:16px;padding:8px;border-left:3px solid">AAAAA<br>BBBBBBBB</div><div t=n13 style="margin:16px 0">AAAAAAAAA</div><div t=n14 style="margin:16px 0">AAAAAA<br>BBBBBB<br>AAAA<br>BBBBBBBBB<br>AAAA<br>BBBB<br>AAAAAAA</div></div><div t=y>Y</div>
            ,
            .browser = "c=0,0,400,200 | n15=0,16,400,30 | n1=0,86,120,114 + 140,62,120,28 | n2=140,114,120,28 | n3=140,158,120,42 + 280,62,120,20 | n4=160,158,100,20 | n5=300,62,100,20 | n6=280,98,120,20 | n7=280,134,120,66 + 420,62,120,40 | n8=436,118,88,56 | n9=560,62,120,56 | n10=560,134,120,66 + 700,62,120,40 | n11=700,118,120,20 | n12=856,62,88,56 | n13=840,134,120,20 | n14=980,62,120,138 + 1120,62,120,40 | y=0,200,400,20",
        },
        .{
            .what = "an article, 38",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:4 90px;column-gap:16px"><div t=n1 style="margin:16px 0">AAAAAAAA<br>BBBB<br>AAAAAAA<br>BBBBBBBBB</div><div t=n2 style="margin:16px 0">AAAAA<br>BBBBBB</div><div t=n3 style="margin:16px 0">AAAA<br>BBBBBB<br>AAAAA<br>BBB</div><div t=n4 style="margin:24px 0 8px;line-height:28px;break-after:avoid">AAAAAAAA<br>BBBBB</div><div t=n5 style="margin:16px 0;padding-left:20px"><div t=n6 style="margin-bottom:4px">AAAAAAAAA</div><div t=n7 style="margin-bottom:4px">AAA<br>BBBBBB</div><div t=n8 style="margin-bottom:4px">AAAAAAA</div><div t=n9 style="margin-bottom:4px">AAAAA<br>BBBBBBB</div></div><div t=n10 style="float:left;width:40px;height:40px;margin:4px 8px 4px 0"></div><div t=n11 style="margin:16px 0">AAAAAA<br>BBBBBBBB<br>AAAAAAAAA<br>BBB<br>AAAAAAA<br>BBBB<br>AAAAAAAA</div><div t=n12 style="margin:16px 0">AAA<br>BBBBBB<br>AAA</div></div><div t=y>Y</div>
            ,
            .browser = "c=0,0,400,250.672 | n1=0,16,122.656,80 | n2=0,112,122.656,40 | n3=0,168,122.656,80 | n4=138.672,0,122.656,56 | n5=138.672,72,122.656,132 | n6=158.672,72,102.656,20 | n7=158.672,96,102.656,40 | n8=158.672,140,102.656,20 | n9=158.672,164,102.656,40 | n10=138.672,224,40,26.672 + 277.328,0,40,13.328 | n11=277.328,0,122.656,140 | n12=277.328,156,122.656,60 | y=0,250.672,400,20",
        },
        .{
            .what = "an article, 52",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:2;column-gap:16px"><div t=n1 style="float:left;width:40px;height:40px;margin:4px 8px 4px 0"></div><div t=n2 style="margin:16px 0">AAAAAAAAA<br>BBBBBB<br>AAAAAAAA<br>BBBBBBBB</div><div t=n3 style="margin:16px 0;height:60px;overflow:hidden"></div><div t=n4 style="margin:16px 0">AAAAA<br>BBBBBBBB</div><div t=n5 style="margin:16px 0;height:90px;overflow:hidden"></div><div t=n6 style="margin:16px 0">AAAAAAAAA<br>BBBBB<br>AAAA<br>BBBBBB<br>AAAAAAAAA<br>BBBBBBBB</div></div><div t=y>Y</div>
            ,
            .browser = "c=0,0,400,243 | n1=0,4,40,40 | n2=0,16,192,80 | n3=0,112,192,60 | n4=0,188,192,40 | n5=208,0,192,90 | n6=208,106,192,120 | y=0,243,400,20",
        },
        .{
            .what = "an article, 67",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:20px"><div t=n1 style="margin:24px 0 8px;line-height:28px;break-after:avoid">AAAAAAAA</div><div t=n2 style="margin:16px 0;height:60px;overflow:hidden"></div><div t=n3 style="margin:16px;padding:8px;border-left:3px solid">AAA<br>BBB<br>AAAAAA<br>BBBBBBBB</div></div><div t=y>Y</div>
            ,
            .browser = "c=0,0,400,128 | n1=0,24,120,28 | n2=0,68,120,60 | n3=156,0,88,96 | y=0,128,400,20",
        },
        .{
            .what = "an article, 76",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:120px;column-gap:16px"><div t=n1 style="margin:16px 0">AAAA<br>BBBBBBBBB</div><div t=n2 style="margin:24px 0 8px;line-height:28px;break-after:avoid">AAAAAAAA</div><div t=n3 style="float:left;width:40px;height:40px;margin:4px 8px 4px 0"></div><div t=n4 style="margin:16px 0">AAAAAAAA<br>BBBBBBBB<br>AAAAAAAA<br>BBB<br>AAAAA<br>BBBBBBBBB</div></div><div t=y>Y</div>
            ,
            .browser = "c=0,0,400,124 | n1=0,16,122.656,40 | n2=138.672,0,122.656,28 | n3=138.672,40,40,40 | n4=138.672,44,122.656,80 + 277.328,0,122.656,80 | y=0,124,400,20",
        },
        .{
            .what = "an article, 89",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:16px"><div t=n1 style="margin:16px 0">AAAAA<br>BBBBBB<br>AAAAAAAA<br>BBB<br>AAAAAAAAA<br>BBBBBB<br>AAAAAAA<br>BBB</div><div t=n2 style="margin:16px 0;height:60px;overflow:hidden"></div><div t=n3 style="margin:16px 0">AAAAAAA<br>BBB<br>AAAA<br>BBBBBBB<br>AAAAAAAAA</div><div t=n4 style="margin:16px 0;padding-left:20px"><div t=n5 style="margin-bottom:4px">AAAAA<br>BBBBBB</div><div t=n6 style="margin-bottom:4px">AAAAA<br>BBBBBBBBB</div></div><div t=n7 style="margin:16px 0">AAAA<br>BBBBBBBBB<br>AAAAAA<br>BBBBBB<br>AAAAAA</div><div t=n8 style="margin:16px 0">AAAAAAA<br>BBBB<br>AAAAAAAA<br>BBBBBBB</div><div t=n9 style="margin:16px 0">AAAA</div><div t=n10 style="float:left;width:40px;height:40px;margin:4px 8px 4px 0"></div><div t=n11 style="margin:16px 0">AAAAA<br>BBB<br>AAAAA<br>BBBBBBBB<br>AAAAAAA</div></div><div t=y>Y</div>
            ,
            .browser = "c=0,0,400,288 | n1=0,16,122.656,160 | n2=0,192,122.656,60 | n3=138.672,0,122.656,100 | n4=138.672,116,122.656,84 | n5=158.672,116,102.656,40 | n6=158.672,160,102.656,40 | n7=138.672,216,122.656,72 + 277.328,0,122.656,40 | n8=277.328,56,122.656,80 | n9=277.328,152,122.656,20 | n10=277.328,192,40,40 | n11=277.328,188,122.656,100 | y=0,288,400,20",
        },
        .{
            .what = "an article, 104",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:2;column-gap:0"><div t=n1 style="margin:16px 0">AAAAAA<br>BBBBBBBB<br>AAAAAAAAA<br>BBBBBBBB<br>AAAAA<br>BBBBBB<br>AAA<br>BBBBB</div><div t=n2 style="margin:16px 0">AAAA<br>BBBB<br>AAAAAAAA</div><div t=n3 style="margin:16px;padding:8px;border-left:3px solid">AAAAAAAAA<br>BBBB<br>AAA<br>BBB<br>AAAAA</div><div t=n4 style="margin:16px 0">AAAAAA<br>BBB<br>AAAAAAAAA<br>BBBBBBBBB<br>AAAAAA</div><div t=n5 style="margin:16px 0">AAAAAAA<br>BBBBBBBB<br>AAAAAAAAA<br>BBBBBBBBB<br>AAAAAA</div><div t=n6 style="margin:16px 0">AAAAA<br>BBBBBBB<br>AAAAAAA<br>BBBB</div><div t=n7 style="margin:16px 0">AAAAAAA<br>BBBBBBBBB<br>AAAAAA<br>BBB<br>AAAAAAAA</div><div t=n8 style="margin:16px 0">AAAAAAAA<br>BBBBBBB<br>AAA<br>BBBBB<br>AAAAAAAAA<br>BBB<br>AAAAAAA</div></div><div t=y>Y</div>
            ,
            .browser = "c=0,0,400,500 | n1=0,16,200,160 | n2=0,192,200,60 | n3=16,268,168,116 | n4=0,400,200,100 | n5=200,0,200,100 | n6=200,116,200,80 | n7=200,212,200,100 | n8=200,328,200,140 | y=0,500,400,20",
        },
        .{
            .what = "an article, 120",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:4 90px;column-gap:20px"><div t=n9 style="column-span:all;margin:16px 0;line-height:30px">AAAAA</div><div t=n1 style="margin:16px 0;height:90px;overflow:hidden"></div><div t=n2 style="margin:16px 0;padding-left:20px"><div t=n3 style="margin-bottom:4px">AAAAAA<br>BBBBBBB</div><div t=n4 style="margin-bottom:4px">AAAAAAA<br>BBBBB</div><div t=n5 style="margin-bottom:4px">AAAAA<br>BBBB</div><div t=n6 style="margin-bottom:4px">AAAAAAAA</div></div><div t=n7 style="margin:16px 0">AAAAAAAA<br>BBBBBBBBB<br>AAAAA<br>BBB</div><div t=n8 style="margin:24px 0 8px;line-height:28px;break-after:avoid">AAAAAAA<br>BBB</div></div><div t=y>Y</div>
            ,
            .browser = "c=0,0,400,222 | n9=0,16,400,30 | n1=0,78,120,90 | n2=140,62,120,152 | n3=160,62,100,40 | n4=160,106,100,40 | n5=160,150,100,40 | n6=160,194,100,20 | n7=280,62,120,80 | n8=280,166,120,56 | y=0,222,400,20",
        },
        .{
            .what = "an article, 139",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:4 90px;column-gap:16px"><div t=n1 style="margin:16px 0;height:120px;overflow:hidden"></div><div t=n2 style="margin:16px 0">AAAAAAAA<br>BBBBBBBBB<br>AAAAAAA<br>BBB<br>AAAAA</div><div t=n3 style="margin:16px 0">AAAAAAA<br>BBBBB</div><div t=n4 style="margin:16px 0">AAAAAAAA<br>BBBBBBBBB<br>AAA<br>BBBBBBBB<br>AAAAAAAAA<br>BBBBB<br>AAAAAA<br>BBBBBBBBB</div><div t=n5 style="margin:24px 0 8px;line-height:28px;break-after:avoid">AAAAA</div><div t=n6 style="margin:16px 0">AAAAAA<br>BBBBBBBBB<br>AAAAA<br>BBBBBBBB<br>AAAAAAAA<br>BBBBBBBBB<br>AAA</div><div t=n7 style="margin:16px 0">AAAAA<br>BBBBBBB<br>AAAAAAAA<br>BBBBBBBBB<br>AAAAAAA<br>BBBBBBBB<br>AAAAAA</div></div><div t=y>Y</div>
            ,
            .browser = "c=0,0,400,308 | n1=0,16,122.656,120 | n2=0,152,122.656,100 | n3=0,268,122.656,40 | n4=138.672,0,122.656,160 | n5=138.672,184,122.656,28 | n6=138.672,228,122.656,80 + 277.328,0,122.656,60 | n7=277.328,76,122.656,140 | y=0,308,400,20",
        },
        .{
            .what = "an article, 161",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:120px;column-gap:0"><div t=n1 style="margin:24px 0 8px;line-height:28px;break-after:avoid">AAAA<br>BBBBB</div><div t=n2 style="margin:16px 0">AAAAAAAAA<br>BBBBBBBBB</div></div><div t=y>Y</div>
            ,
            .browser = "c=0,0,400,84 | n1=0,24,133.328,60 + 133.328,0,133.328,28 | n2=133.328,44,133.328,40 | y=0,84,400,20",
        },
        .{
            .what = "an article, 163",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:16px"><div t=n1 style="margin:24px 0 8px;line-height:28px;break-after:avoid">AAA<br>BBBBB</div><div t=n2 style="margin:16px;padding:8px;border-left:3px solid">AAAA<br>BBBB</div></div><div t=y>Y</div>
            ,
            .browser = "c=0,0,400,92 | n1=0,24,122.656,68 + 138.672,0,122.656,28 | n2=154.672,44,90.656,48 + 293.328,0,90.656,28 | y=0,92,400,20",
        },
        .{
            .what = "an article, 187",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:2;column-gap:20px"><div t=n1 style="margin:16px 0">AAAAAAAAA<br>BBBBBB<br>AAAAA<br>BBB</div><div t=n2 style="margin:24px 0 8px;line-height:28px;break-after:avoid">AAA<br>BBBBB</div><div t=n3 style="margin:16px 0">AAAA<br>BBBBBBB<br>AAAAA</div><div t=n4 style="margin:16px 0">AAAAA<br>BBBBBBBBB<br>AAAA<br>BBBBBBB<br>AAAAAAA<br>BBBBBB<br>AAAAAAA</div><div t=n5 style="margin:16px 0">AAAAAAAAA<br>BBB<br>AAAAAAAAA<br>BBB<br>AAAAAAA<br>BBBB<br>AAAAAAAAA</div><div t=n6 style="margin:16px 0;height:60px;overflow:hidden"></div><div t=n7 style="margin:16px 0">AAAAAAA<br>BBBBBBBBB<br>AAA<br>BBBBB<br>AAAAA<br>BBBBBBB</div><div t=n8 style="margin:16px 0">AAAAAAAA<br>BBBBBB<br>AAAAAAAA<br>BBB<br>AAAAAAAAA<br>BBBBBBB<br>AAAAAAA</div></div><div t=y>Y</div>
            ,
            .browser = "c=0,0,400,474 | n1=0,16,190,80 | n2=0,120,190,56 | n3=0,192,190,60 | n4=0,268,190,140 | n5=0,424,190,50 + 210,0,190,100 | n6=210,116,190,60 | n7=210,192,190,120 | n8=210,328,190,140 | y=0,474,400,20",
        },
        .{
            .what = "an article, 210",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:0"><div t=n1 style="margin:16px 0">AAAA</div><div t=n2 style="margin:16px 0;height:120px;overflow:hidden"></div><div t=n3 style="margin:16px 0">AAA<br>BBBBB<br>AAAAAA<br>BBBBB<br>AAAAAA</div><div t=n4 style="margin:24px 0 8px;line-height:28px;break-after:avoid">AAAAAAA</div><div t=n5 style="margin:16px 0">AAAA<br>BBBBB<br>AAAAAA<br>BBBBB<br>AAAAAA</div><div t=n6 style="margin:24px 0 8px;line-height:28px;break-after:avoid">AAAA<br>BBB</div><div t=n7 style="margin:16px 0">AAAAAAAAA</div></div><div t=y>Y</div>
            ,
            .browser = "c=0,0,400,208 | n1=0,16,133.328,20 | n2=0,52,133.328,120 | n3=133.328,0,133.328,100 | n4=133.328,124,133.328,28 | n5=133.328,168,133.328,40 + 266.672,0,133.328,60 | n6=266.672,84,133.328,56 | n7=266.672,156,133.328,20 | y=0,208,400,20",
        },
        .{
            .what = "an article, 224",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:120px;column-gap:16px"><div t=n8 style="column-span:all;margin:16px 0;line-height:30px">AAA</div><div t=n1 style="margin:16px 0">AAAA<br>BBBBBBB<br>AAAAAAAAA<br>BBBBBB<br>AAAAA</div><div t=n2 style="margin:16px 0">AAA<br>BBBBB</div><div t=n3 style="float:left;width:40px;height:40px;margin:4px 8px 4px 0"></div><div t=n4 style="margin:16px 0">AAAA<br>BBBBBBBB<br>AAAAAAAA</div><div t=n5 style="margin:16px 0">AAA<br>BBBBBBB<br>AAAAA<br>BBBBBB<br>AAAAA<br>BBBBBBBBB</div><div t=n6 style="margin:16px 0">AAAAAAAAA<br>BBBBBBBBB<br>AAAAAAAAA<br>BBBB</div><div t=n7 style="margin:16px;padding:8px;border-left:3px solid">AAAAAAA<br>BBBBBBB</div></div><div t=y>Y</div>
            ,
            .browser = "c=0,0,400,270 | n8=0,16,400,30 | n1=0,78,122.656,100 | n2=0,194,122.656,40 | n3=0,254,40,16 + 138.672,62,40,24 | n4=138.672,62,122.656,68 | n5=138.672,146,122.656,120 | n6=277.328,62,122.656,80 | n7=293.328,158,90.656,56 | y=0,270,400,20",
        },
        .{
            .what = "an article, 228",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:4 90px;column-gap:16px"><div t=n1 style="margin:16px;padding:8px;border-left:3px solid">AAAAAAA<br>BBBBBB<br>AAAA</div><div t=n2 style="margin:16px 0">AAAAA<br>BBBBBB<br>AAAAAAA</div><div t=n3 style="float:left;width:40px;height:40px;margin:4px 8px 4px 0"></div><div t=n4 style="margin:16px 0">AAAAAAA<br>BBBBBB<br>AAAAAAAA</div><div t=n5 style="float:left;width:40px;height:40px;margin:4px 8px 4px 0"></div><div t=n6 style="margin:16px 0">AAAA<br>BBBBBBBBB<br>AAAAAAAA<br>BBBBBBBBB<br>AAAAAAA<br>BBBBB<br>AAAA</div><div t=n7 style="margin:16px 0">AAAA<br>BBBBBB<br>AAA<br>BBBBBBB<br>AAAAAA<br>BBBBB<br>AAAAA</div><div t=n8 style="margin:16px 0">AAAAAAA</div><div t=n9 style="margin:16px 0">AAAAAAAA<br>BBBBBBB<br>AAAAAAA<br>BBBBBB<br>AAAAA<br>BBBBB<br>AAAAAAA</div><div t=n10 style="margin:16px 0;height:60px;overflow:hidden"></div></div><div t=y>Y</div>
            ,
            .browser = "c=0,0,400,300 | n1=16,16,90.656,76 | n2=0,108,122.656,60 | n3=0,188,40,40 | n4=0,184,122.656,68 | n5=0,272,40,28 + 138.672,0,40,12 | n6=138.672,0,122.656,140 | n7=138.672,156,122.656,140 | n8=277.328,0,122.656,20 | n9=277.328,36,122.656,140 | n10=277.328,192,122.656,60 | y=0,300,400,20",
        },
        .{
            .what = "an article, 233",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:20px"><div t=n1 style="margin:16px 0">AAAA<br>BBBBBBBBB<br>AAAAAA<br>BBBBBB<br>AAAAAA<br>BBBBB</div><div t=n2 style="margin:16px 0">AAAAAAAAA<br>BBBBBB</div><div t=n3 style="margin:16px 0">AAAAA<br>BBBBBBBB<br>AAAAAA<br>BBB</div><div t=n4 style="float:left;width:40px;height:40px;margin:4px 8px 4px 0"></div><div t=n5 style="margin:16px 0">AAAAAA<br>BBBBBBBBB<br>AAAAAAAAA<br>BBB<br>AAAAAAAA</div><div t=n6 style="margin:16px 0">AAAAAAAAA<br>BBB<br>AAAAA<br>BBBBBBBBB</div><div t=n7 style="margin:16px;padding:8px;border-left:3px solid">AAAAAAA<br>BBBBB</div><div t=n8 style="margin:16px 0;height:60px;overflow:hidden"></div><div t=n9 style="margin:16px 0;height:90px;overflow:hidden"></div><div t=n10 style="float:left;width:40px;height:40px;margin:4px 8px 4px 0"></div><div t=n11 style="margin:16px 0">AAAAAAA<br>BBBBBBBB<br>AAAAAAAA<br>BBBB<br>AAAAA<br>BBBBBBB<br>AAAAAAA</div></div><div t=y>Y</div>
            ,
            .browser = "c=0,0,400,346 | n1=0,16,120,120 | n2=0,152,120,40 | n3=0,208,120,80 | n4=0,308,40,38 + 140,0,40,2 | n5=140,0,120,100 | n6=140,116,120,80 | n7=156,212,88,56 | n8=140,284,120,60 | n9=280,0,120,90 | n10=280,110,40,40 | n11=280,106,120,168 | y=0,346,400,20",
        },
        .{
            .what = "an article, 262",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:120px;column-gap:16px"><div t=n1 style="margin:16px 0">AAAAAAAAA<br>BBB<br>AAAAAAA</div><div t=n2 style="margin:24px 0 8px;line-height:28px;break-after:avoid">AAAA<br>BBBBBBBBB</div></div><div t=y>Y</div>
            ,
            .browser = "c=0,0,400,56 | n1=0,16,122.656,40 + 138.672,0,122.656,20 | n2=277.328,0,122.656,56 | y=0,56,400,20",
        },
        .{
            .what = "an article, 289",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:2;column-gap:16px"><div t=n1 style="margin:24px 0 8px;line-height:28px;break-after:avoid">AAAAAAAA<br>BBB</div><div t=n2 style="margin:16px 0">AAAAAAA</div></div><div t=y>Y</div>
            ,
            .browser = "c=0,0,400,80 | n1=0,24,192,56 + 208,0,192,28 | n2=208,44,192,20 | y=0,80,400,20",
        },
    });
}

test "a fixed box in a positioned one stands there also where the columns above a box across them hold another one (CSS Fragmentation 3 5.5; CSS Multicol 1 6; GitHub #2443)" {
    // (Asked on December 31, 2026: Chrome 159, Firefox 162 and Safari 27.3 alike.)
    try test_page.expectPieces(&.{
        .{
            .what = "below the box across",
            .in = "",
            .page =
            \\<div t=m style="columns:3;column-gap:0;width:300px"><div style="position:relative;height:30px"><div><div t=b style="position:absolute;top:0;width:10px;height:10px"></div></div></div><div t=s style="column-span:all;height:20px"></div>
            \\<div t=q style="position:relative;height:30px"><div t=o style="position:absolute;top:4px;left:3px;width:10px;height:10px"><div t=f style="position:fixed;width:5px;height:5px"></div></div></div></div>
            ,
            .browser = "m=0,0,300,40 | b=0,0,10,10 | s=0,10,300,20 | q=0,30,100,10 + 100,30,100,10 + 200,30,100,10 | o=3,34,10,6 + 103,30,10,4 | f=3,34,5,5",
        },
    });
}

test "what is not to be parted sticks out, and what is cut off is not parted (CSS Fragmentation 3 4.1, CSS Overflow 4 3)" {
    // Of 28 pages the three are alike on 12; Chrome and Firefox on 7 more, Chrome and Safari on 4, Firefox and Safari on 1.
    try test_page.expectPieces(&.{
        .{
            .what = "a box that is higher than the one it is in",
            .in = "",
            .page =
            \\<div t=m style="width:400px;height:400px;columns:3"><div t=c style="width:100px;height:100px"><div t=g style="width:100px;height:300px"></div></div></div>
            ,
            .browser = "m=0,0,400,400 | c=0,0,100,100 + 136.672,0,100,0 + 273.328,0,100,0 | g=0,0,100,100 + 136.672,0,100,100 + 273.328,0,100,100",
        },
        .{
            .what = "a box across the columns with nothing in it, in a box with a height",
            .in = "",
            .page =
            \\<div t=m style="columns:2"><div t=c style="height:100px;width:0px"><div t=s style="column-span:all"></div></div></div>
            ,
            .browser = "m=0,0,400,50 | c=0,0,0,0 + 0,0,0,50 + 205,0,0,50 | s=0,0,400,0",
        },
        .{
            .what = "breaks asked for in a box with no height",
            .in = "",
            .page =
            \\<div t=m style="columns:4;width:400px"><div t=p style="height:0"><div t=a style="height:20px"></div><div t=b style="break-before:column;height:10px"></div><div t=c style="break-before:column;height:10px"></div><div t=s style="column-span:all;height:10px"></div></div><div t=d style="height:320px"></div></div>
            ,
            .browser = "m=0,0,400,100 | p=0,0,92.5,0 + 102.5,0,92.5,0 + 205,0,92.5,0 + 307.5,0,92.5,0 + 0,20,92.5,0 | a=0,0,92.5,10 + 102.5,0,92.5,10 | b=205,0,92.5,10 | c=307.5,0,92.5,10 | s=0,10,400,10 | d=0,20,92.5,80 + 102.5,20,92.5,80 + 205,20,92.5,80 + 307.5,20,92.5,80",
        },
        .{
            .what = "the spacing below the last row of a table",
            .in = "",
            .page =
            \\<div t=m style="columns:2;width:200px"><div t=a style="display:table;border-spacing:1px"><div t=b style="display:table-cell;width:30px"><br><br><br><br><br></div></div></div>
            ,
            .browser = "m=0,0,200,30 | a=0,0,32,30 + 105,0,32,30 | b=1,1,30,29 + 106,0,30,30",
        },
        .{
            .what = "the words of an inline box in three columns",
            .in = "",
            .page =
            \\<div t=m style="position:absolute;left:100px;top:50px;columns:3;column-gap:10px;width:290px;font-size:20px;orphans:1;widows:1"><div t=a style="height:20px"></div><span t=b>XXXX XXXX XXXX XXXX</span></div>
            ,
            .browser = "m=100,50,290,40 | a=100,50,90,20 | b=100,70,80,20 + 200,50,80,20 + 200,70,80,20 + 300,50,80,20",
        },
        .{
            .what = "a hundred columns, with gaps of 1.01",
            .in = "",
            .page =
            \\<div t=m style="columns:100;column-fill:auto;column-gap:1.01px;width:500px;height:1px"><div t=a style="height:99px"></div><div t=b style="margin-left:auto;width:0;height:1px"></div></div>
            ,
            .browser = "m=0,0,500,1 | a=0,0,4,1 + 5.016,0,4,1 + 10.016,0,4,1 + 15.031,0,4,1 + 20.047,0,4,1 + 25.047,0,4,1 + 30.063,0,4,1 + 35.078,0,4,1 + 40.078,0,4,1 + 45.094,0,4,1 + 50.109,0,4,1 + 55.109,0,4,1 + 60.125,0,4,1 + 65.125,0,4,1 + 70.141,0,4,1 + 75.156,0,4,1 + 80.156,0,4,1 + 85.172,0,4,1 + 90.188,0,4,1 + 95.188,0,4,1 + 100.203,0,4,1 + 105.219,0,4,1 + 110.219,0,4,1 + 115.234,0,4,1 + 120.25,0,4,1 + 125.25,0,4,1 + 130.266,0,4,1 + 135.281,0,4,1 + 140.281,0,4,1 + 145.297,0,4,1 + 150.313,0,4,1 + 155.313,0,4,1 + 160.328,0,4,1 + 165.328,0,4,1 + 170.344,0,4,1 + 175.359,0,4,1 + 180.359,0,4,1 + 185.375,0,4,1 + 190.391,0,4,1 + 195.391,0,4,1 + 200.406,0,4,1 + 205.422,0,4,1 + 210.422,0,4,1 + 215.438,0,4,1 + 220.453,0,4,1 + 225.453,0,4,1 + 230.469,0,4,1 + 235.484,0,4,1 + 240.484,0,4,1 + 245.5,0,4,1 + 250.516,0,4,1 + 255.516,0,4,1 + 260.531,0,4,1 + 265.531,0,4,1 + 270.547,0,4,1 + 275.563,0,4,1 + 280.563,0,4,1 + 285.578,0,4,1 + 290.594,0,4,1 + 295.594,0,4,1 + 300.609,0,4,1 + 305.625,0,4,1 + 310.625,0,4,1 + 315.641,0,4,1 + 320.656,0,4,1 + 325.656,0,4,1 + 330.672,0,4,1 + 335.688,0,4,1 + 340.688,0,4,1 + 345.703,0,4,1 + 350.719,0,4,1 + 355.719,0,4,1 + 360.734,0,4,1 + 365.734,0,4,1 + 370.75,0,4,1 + 375.766,0,4,1 + 380.766,0,4,1 + 385.781,0,4,1 + 390.797,0,4,1 + 395.797,0,4,1 + 400.813,0,4,1 + 405.828,0,4,1 + 410.828,0,4,1 + 415.844,0,4,1 + 420.859,0,4,1 + 425.859,0,4,1 + 430.875,0,4,1 + 435.891,0,4,1 + 440.891,0,4,1 + 445.906,0,4,1 + 450.922,0,4,1 + 455.922,0,4,1 + 460.938,0,4,1 + 465.938,0,4,1 + 470.953,0,4,1 + 475.969,0,4,1 + 480.969,0,4,1 + 485.984,0,4,1 + 491,0,4,1 | b=500,0,0,1",
        },
        .{
            .what = "a break behind a block in an inline box",
            .in = "",
            .page =
            \\<div t=m style="columns:3;column-fill:auto;height:100px;width:300px;column-gap:0"><span t=a><div t=b style="height:20px;break-after:column"></div></span><span t=c><div t=d style="height:20px"></div></span><span t=e>X<div t=f style="height:20px;break-before:column"></div>X</span></div>
            ,
            .browser = "m=0,0,300,100 | a=0,0,0,0 + 0,0,100,20 + 100,0,0,0 | b=0,0,100,20 | c=100,0,0,0 + 100,0,100,20 + 100,20,0,10 | d=100,0,100,20 | e=100,20,10,10 + 200,0,100,20 + 200,20,10,10 | f=200,0,100,20",
        },
        .{
            .what = "a break before one, at the front of a box",
            .in = "",
            .page =
            \\<div t=m style="columns:3;column-fill:auto;height:100px;width:300px;column-gap:0"><div t=z style="height:10px"></div><div t=y><span t=a><div t=b style="height:20px;break-before:column"></div></span></div><div t=x style="height:10px"></div></div>
            ,
            .browser = "m=0,0,300,100 | z=0,0,100,10 | y=100,0,100,20 | a=100,0,0,0 + 100,0,100,20 + 100,20,0,0 | b=100,0,100,20 | x=100,20,100,10",
        },
        .{
            .what = "a link around a block",
            .in = "",
            .page =
            \\<div t=m style="columns:2;column-fill:auto;height:50px;width:200px;column-gap:0;orphans:1;widows:1"><span t=a><div t=b style="height:30px"></div></span><span t=c>X<div t=d style="height:40px;padding:5px"><p t=e style="margin:0">X<br>X<br>X</p></div>X</span></div>
            ,
            .browser = "m=0,0,200,50 | a=0,0,0,0 + 0,0,100,30 + 0,30,0,10 | b=0,0,100,30 | c=0,30,10,10 + 100,0,100,50 + 200,0,10,10 | d=100,0,100,50 | e=105,5,90,30",
        },
        .{
            .what = "a picture that sticks out of a column makes the box around it that much higher there",
            .in = "",
            .page =
            \\<div t=m style="columns:3;column-fill:auto;height:50px;width:300px;column-gap:0"><div t=a style="height:120px"><canvas t=c width=20 height=70 style="display:block"></canvas></div><div t=b style="height:10px"></div></div>
            ,
            .browser = "m=0,0,300,50 | a=0,0,100,70 + 100,0,100,50 | c=0,0,20,70 | b=200,0,100,10",
        },
        .{
            .what = "a picture that has no room, in a box whose height has",
            .in = "",
            .page =
            \\<div t=m style="columns:3;column-fill:auto;height:50px;width:300px;column-gap:0"><div t=z style="height:20px"></div><div t=a style="height:20px"><canvas t=c width=20 height=40 style="display:block"></canvas></div><div t=b style="height:10px"></div></div>
            ,
            .browser = "m=0,0,300,50 | z=0,0,100,20 | a=0,20,100,20 | c=0,20,20,40 | b=0,40,100,10",
        },
        .{
            .what = "the same, in a box that is as high as it",
            .in = "",
            .page =
            \\<div t=m style="columns:3;column-fill:auto;height:50px;width:300px;column-gap:0"><div t=z style="height:20px"></div><div t=a><canvas t=c width=20 height=40 style="display:block"></canvas></div><div t=b style="height:10px"></div></div>
            ,
            .browser = "m=0,0,300,50 | z=0,0,100,20 | a=100,0,100,40 | c=100,0,20,40 | b=100,40,100,10",
        },
        .{
            .what = "a line that has no room, in a box whose height has",
            .in = "",
            .page =
            \\<div t=m style="columns:3;column-fill:auto;height:50px;width:300px;column-gap:0;line-height:40px"><div t=z style="height:20px"></div><div t=a style="height:20px"><span t=s>X</span></div><div t=b style="height:10px"></div></div>
            ,
            .browser = "m=0,0,300,50 | z=0,0,100,20 | a=0,20,100,20 | s=0,35,10,10 | b=0,40,100,10",
        },
        .{
            .what = "what is cut off below a box is not parted",
            .in = "",
            .page =
            \\<div t=m style="columns:3;column-fill:auto;height:50px;width:300px;column-gap:0"><div t=z style="height:20px"></div><div t=a style="height:20px;overflow:clip"><div t=c style="height:200px"></div></div><div t=b style="height:10px"></div></div>
            ,
            .browser = "m=0,0,300,50 | z=0,0,100,20 | a=0,20,100,20 | c=0,20,100,200 | b=0,40,100,10",
        },
        .{
            .what = "what is cut off below a box that is parted",
            .in = "",
            .page =
            \\<div t=m style="columns:3;column-fill:auto;height:50px;width:300px;column-gap:0"><div t=z style="height:20px"></div><div t=a style="height:50px;overflow:clip"><div t=c style="height:200px"></div></div><div t=b style="height:10px"></div></div>
            ,
            .browser = "m=0,0,300,50 | z=0,0,100,20 | a=0,20,100,30 + 100,0,100,20 | c=0,20,100,30 + 100,0,100,170 | b=100,20,100,10",
        },
        .{
            .what = "a box with a largest height grows with a break in it",
            .in = "",
            .page =
            \\<div t=m style="columns:3;column-fill:auto;height:50px;width:300px;column-gap:0"><div t=z style="height:20px"></div><div t=a style="max-height:80px"><div t=c style="height:20px;break-inside:avoid"></div><div t=d style="height:40px;break-inside:avoid"></div></div><div t=b style="height:10px"></div></div>
            ,
            .browser = "m=0,0,300,50 | z=0,0,100,20 | a=0,20,100,30 + 100,0,100,40 | c=0,20,100,20 | d=100,0,100,40 | b=100,40,100,10",
        },
        .{
            .what = "... and no further than that",
            .in = "",
            .page =
            \\<div t=m style="columns:3;column-fill:auto;height:50px;width:300px;column-gap:0"><div t=z style="height:20px"></div><div t=a style="max-height:60px"><div t=c style="height:20px;break-inside:avoid"></div><div t=d style="height:40px;break-inside:avoid"></div></div><div t=b style="height:10px"></div></div>
            ,
            .browser = "m=0,0,300,50 | z=0,0,100,20 | a=0,20,100,30 + 100,0,100,30 | c=0,20,100,20 | d=100,0,100,40 | b=100,30,100,10",
        },
        .{
            .what = "... with a box across the columns in it",
            .in = "",
            .page =
            \\<div t=m style="columns:2;width:200px;column-gap:0"><div t=a style="max-height:60px"><div t=c style="height:40px"></div><div t=h style="column-span:all;height:10px"></div><div t=d style="height:60px"></div></div><div t=b style="height:10px"></div></div>
            ,
            .browser = "m=0,0,200,60 | a=0,0,100,20 + 100,0,100,20 + 0,30,100,20 + 100,30,100,0 | c=0,0,100,20 + 100,0,100,20 | h=0,20,200,10 | d=0,30,100,30 + 100,30,100,30 | b=0,50,100,10",
        },
        .{
            .what = "the lines of a flex container that go down",
            .in = "",
            .page =
            \\<div t=m style="columns:3;column-fill:auto;height:50px;width:300px;column-gap:0"><div t=f style="display:flex;flex-direction:column;flex-wrap:wrap;height:80px"><div t=a style="height:30px;width:20px"></div><div t=b style="height:40px;width:20px"></div><div t=c style="height:60px;width:20px"></div><div t=d style="height:15px;width:20px"></div></div></div>
            ,
            .browser = "m=0,0,300,50 | f=0,0,100,50 + 100,0,100,30 | a=0,0,20,30 | b=0,30,20,20 + 100,0,20,20 | c=50,0,20,50 + 150,0,20,10 | d=150,10,20,15",
        },
        .{
            .what = "... from below",
            .in = "",
            .page =
            \\<div t=m style="columns:3;column-fill:auto;height:50px;width:300px;column-gap:0"><div t=f style="display:flex;flex-direction:column-reverse;flex-wrap:wrap;height:80px"><div t=a style="height:30px;width:20px"></div><div t=b style="height:40px;width:20px"></div><div t=c style="height:60px;width:20px"></div><div t=d style="height:15px;width:20px"></div></div></div>
            ,
            .browser = "m=0,0,300,50 | f=0,0,100,50 + 100,0,100,30 | a=100,0,20,30 | b=0,10,20,40 | c=50,20,20,30 + 150,0,20,30 | d=50,5,20,15",
        },
        .{
            .what = "items at the end of a box that goes on",
            .in = "",
            .page =
            \\<div t=m style="columns:3;column-fill:auto;height:50px;width:300px;column-gap:0"><div t=f style="display:flex;flex-direction:column;justify-content:flex-end;height:120px"><div t=a style="height:30px;width:20px"></div><div t=b style="height:20px;width:20px"></div></div></div>
            ,
            .browser = "m=0,0,300,50 | f=0,0,100,50 + 100,0,100,50 + 200,0,100,20 | a=100,20,20,30 | b=200,0,20,20",
        },
        .{
            .what = "a height below what sticks out of it",
            .in = "",
            .page =
            \\<div t=m style="columns:3;column-fill:auto;height:50px;width:300px;column-gap:0"><div t=a style="height:30px"><div t=c style="height:140px"></div></div><div t=b style="height:40px"></div></div>
            ,
            .browser = "m=0,0,300,50 | a=0,0,100,30 + 100,0,100,0 + 200,0,100,0 | c=0,0,100,50 + 100,0,100,50 + 200,0,100,40 | b=0,30,100,20 + 100,0,100,20",
        },
        .{
            .what = "what is below a float that has no room, at the front of a box",
            .in = "",
            .page =
            \\<div t=m style="columns:3;column-fill:auto;height:50px;width:300px;column-gap:0"><div t=z style="height:20px"></div><div t=f style="float:left;width:100px;height:30px"></div><div t=a><div t=c style="clear:both;height:20px"></div></div></div>
            ,
            .browser = "m=0,0,300,50 | z=0,0,100,20 | f=0,20,100,30 | a=0,20,100,30 + 100,0,100,20 | c=100,0,100,20",
        },
        .{
            .what = "a float of no height at the end of a column",
            .in = "",
            .page =
            \\<div t=m style="columns:3;column-fill:auto;height:50px;width:300px;column-gap:0"><div t=z style="height:50px"></div><div t=f style="float:left;width:10px;height:0"></div><div t=b style="height:10px"></div></div>
            ,
            .browser = "m=0,0,300,50 | z=0,0,100,50 | f=0,50,10,0 | b=100,0,100,10",
        },
        .{
            .what = "an area of a grid goes on with what is beside it",
            .in = "",
            .page =
            \\<div t=m style="columns:3;column-fill:auto;height:50px;width:300px;column-gap:0"><div t=g style="display:grid;grid-template-columns:20px 20px;row-gap:10px"><div t=a style="height:40px"></div><div t=b></div><div t=c style="height:30px"></div><div t=d></div></div></div>
            ,
            .browser = "m=0,0,300,50 | g=0,0,100,50 + 100,0,100,30 | a=0,0,20,40 | b=20,0,20,40 | c=100,0,20,30 | d=120,0,20,30",
        },
        .{
            .what = "the rows of a grid with nothing in the last",
            .in = "",
            .page =
            \\<div t=m style="columns:3;column-fill:auto;height:50px;width:300px;column-gap:0"><div t=g style="display:grid;grid-template-rows:30px 40px 50px"><div t=a></div></div><div t=b style="height:10px"></div></div>
            ,
            .browser = "m=0,0,300,50 | g=0,0,100,50 + 100,0,100,50 + 200,0,100,20 | a=0,0,100,30 | b=200,20,100,10",
        },
        .{
            .what = "a scroller is not parted",
            .in = "",
            .page =
            \\<div t=m style="columns:3;column-fill:auto;height:50px;width:300px;column-gap:0"><div t=z style="height:20px"></div><div t=a style="height:40px;overflow:auto"><div t=c style="height:100px"></div></div><div t=b style="height:10px"></div></div>
            ,
            .browser = "m=0,0,300,50 | z=0,0,100,20 | a=100,0,100,40 | c=100,0,100,100 | b=100,40,100,10",
        },
        .{
            .what = "a last line with nothing on it is none that is kept with others",
            .in = "",
            .page =
            \\<div t=m style="columns:3;column-fill:auto;height:50px;width:300px;column-gap:0;orphans:1;widows:3"><div t=z style="height:20px"></div><div t=a>X<br>X<br>X<br>X<br><div t=f style="float:left;width:10px;height:10px"></div></div></div>
            ,
            .browser = "m=0,0,300,50 | z=0,0,100,20 | a=0,20,100,30 + 100,0,100,30 | f=100,30,10,10",
        },
    });
}

test "a positioned box goes on in the next column with what holds it (CSS Fragmentation 3 5.5)" {
    // Of 32 pages the three are alike on 12; Chrome and Firefox on 8 more, Chrome and Safari on 9.
    try test_page.expectPieces(&.{
        .{
            .what = "over a card",
            .in = "",
            .page =
            \\<div t=m style="columns:2;column-fill:auto;height:50px;width:200px;column-gap:0"><div t=z style="height:30px"></div><div t=c style="position:relative;height:40px"><i t=o style="position:absolute;top:0;right:0;bottom:0;left:0"></i></div></div>
            ,
            .browser = "m=0,0,200,50 | z=0,0,100,30 | c=0,30,100,20 + 100,0,100,20 | o=0,30,100,20 + 100,0,100,20",
        },
        .{
            .what = "over a card that has a padding, and a text",
            .in = "",
            .page =
            \\<div t=m style="columns:2;column-fill:auto;height:50px;width:200px;column-gap:10px;orphans:1;widows:1"><div t=z style="height:20px"></div><div t=c style="position:relative;padding:5px">X<br>X<br>X<br>X<i t=o style="position:absolute;top:0;right:0;bottom:0;left:0"></i></div></div>
            ,
            .browser = "m=0,0,200,50 | z=0,0,95,20 | c=0,20,95,30 + 105,0,95,25 | o=0,20,95,30 + 105,0,95,25",
        },
        .{
            .what = "at the right and the bottom",
            .in = "",
            .page =
            \\<div t=m style="columns:2;column-fill:auto;height:50px;width:200px;column-gap:0"><div t=z style="height:30px"></div><div t=c style="position:relative;height:40px"><i t=o style="position:absolute;right:2px;bottom:3px;width:10px;height:10px"></i></div></div>
            ,
            .browser = "m=0,0,200,50 | z=0,0,100,30 | c=0,30,100,20 + 100,0,100,20 | o=188,7,10,10",
        },
        .{
            .what = "where it is met",
            .in = "",
            .page =
            \\<div t=m style="columns:2;column-fill:auto;height:50px;width:200px;column-gap:0"><div t=c style="position:relative"><div t=a style="height:60px"></div><i t=o style="position:absolute;width:10px;height:60px"></i><div t=b style="height:20px"></div></div></div>
            ,
            .browser = "m=0,0,200,50 | c=0,0,100,50 + 100,0,100,30 | a=0,0,100,50 + 100,0,100,10 | o=100,10,10,40 + 200,0,10,20 | b=100,10,100,20",
        },
        .{
            .what = "past the end of the last column",
            .in = "",
            .page =
            \\<div t=m style="columns:2;column-fill:auto;height:50px;width:200px;column-gap:0"><div t=c style="position:relative;height:30px"><div t=o style="position:absolute;top:10px;width:10px"><p t=p style="margin:0;height:60px"></p><p t=q style="margin:0;height:70px"></p></div></div></div>
            ,
            .browser = "m=0,0,200,50 | c=0,0,100,30 | o=0,10,10,40 + 100,0,10,50 + 200,0,10,40 | p=0,10,10,40 + 100,0,10,20 | q=100,20,10,30 + 200,0,10,40",
        },
        .{
            .what = "in one another",
            .in = "",
            .page =
            \\<div t=m style="columns:2;column-fill:auto;height:50px;width:200px;column-gap:0"><div t=c style="position:relative;height:30px"><div t=o style="position:absolute;top:10px;width:50px;height:80px"><div t=p style="position:absolute;bottom:5px;right:5px;width:10px;height:20px"></div></div></div></div>
            ,
            .browser = "m=0,0,200,50 | c=0,0,100,30 | o=0,10,50,40 + 100,0,50,40 | p=135,15,10,20",
        },
        .{
            .what = "a picture stays",
            .in = "",
            .page =
            \\<div t=m style="columns:2;column-fill:auto;height:50px;width:200px;column-gap:0"><div t=c style="position:relative;height:80px"><canvas t=o width=20 height=30 style="position:absolute;top:30px"></canvas></div></div>
            ,
            .browser = "m=0,0,200,50 | c=0,0,100,50 + 100,0,100,30 | o=0,30,20,30",
        },
        .{
            .what = "in a box beside another",
            .in = "",
            .page =
            \\<div t=m style="columns:2;column-fill:auto;height:50px;width:200px;column-gap:0"><div t=z style="height:30px"></div><div t=f style="display:flex"><div t=c style="position:relative;width:40px;height:40px"><i t=o style="position:absolute;top:10px;right:0;bottom:0;left:0"></i></div><div t=d style="width:20px;height:60px"></div></div></div>
            ,
            .browser = "m=0,0,200,50 | z=0,0,100,30 | f=0,30,100,20 + 100,0,100,40 | c=0,30,40,20 + 100,0,40,20 | o=0,40,40,10 + 100,0,40,20 | d=40,30,20,20 + 140,0,20,40",
        },
        .{
            .what = "in an inline box",
            .in = "",
            .page =
            \\<div t=m style="columns:2;column-fill:auto;height:50px;width:200px;column-gap:0;orphans:1;widows:1"><div t=z style="height:30px"></div>X<br><span t=s style="position:relative">X<i t=o style="position:absolute;top:5px;left:5px;width:10px;height:30px"></i></span><br>X</div>
            ,
            .browser = "m=0,0,200,50 | z=0,0,100,30 | s=0,40,10,10 | o=5,45,10,5 + 105,0,10,25",
        },
        .{
            .what = "moved holder",
            .in = "",
            .page =
            \\<div t=m style="columns:2;column-fill:auto;height:50px;width:200px;column-gap:0"><div t=z style="height:30px"></div><div t=c style="position:relative;top:15px;left:7px;height:40px"><i t=o style="position:absolute;top:0;right:0;bottom:0;left:0"></i></div></div>
            ,
            .browser = "m=0,0,200,50 | z=0,0,100,30 | c=7,45,100,20 + 107,15,100,20 | o=7,45,100,20 + 107,15,100,20",
        },
        .{
            .what = "moved holder, moved up",
            .in = "",
            .page =
            \\<div t=m style="columns:2;column-fill:auto;height:50px;width:200px;column-gap:0"><div t=z style="height:60px"></div><div t=c style="position:relative;top:-25px;height:20px"><i t=o style="position:absolute;top:0;left:0;width:10px;height:35px"></i></div></div>
            ,
            .browser = "m=0,0,200,50 | z=0,0,100,50 + 100,0,100,10 | c=100,-15,100,20 | o=100,-15,10,35",
        },
        .{
            .what = "moved boxes around it",
            .in = "",
            .page =
            \\<div t=m style="columns:2;column-fill:auto;height:50px;width:200px;column-gap:0"><div t=z style="height:30px"></div><div t=b style="position:relative;top:12px"><div t=c style="position:relative;left:5px;height:40px"><i t=o style="position:absolute;top:10px;left:0;width:10px;height:30px"></i></div></div></div>
            ,
            .browser = "m=0,0,200,50 | z=0,0,100,30 | b=0,42,100,20 + 100,12,100,20 | c=5,42,100,20 + 105,12,100,20 | o=5,52,10,10 + 105,12,10,20",
        },
        .{
            .what = "in a moved inline box",
            .in = "",
            .page =
            \\<div t=m style="columns:2;column-fill:auto;height:50px;width:200px;column-gap:0;orphans:1;widows:1"><div t=z style="height:30px"></div>X<br><span t=s style="position:relative;top:15px">X<i t=o style="position:absolute;top:5px;left:5px;width:10px;height:30px"></i></span><br>X</div>
            ,
            .browser = "m=0,0,200,50 | z=0,0,100,30 | s=0,55,10,10 | o=5,60,10,5 + 105,15,10,25",
        },
        .{
            .what = "met in a moved box",
            .in = "",
            .page =
            \\<div t=m style="columns:2;column-fill:auto;height:50px;width:200px;column-gap:0"><div t=z style="height:20px"></div><div t=c style="position:relative;top:15px"><div t=a style="height:10px"></div><i t=o style="position:absolute;width:10px;height:35px"></i></div></div>
            ,
            .browser = "m=0,0,200,50 | z=0,0,100,20 | c=0,35,100,10 | a=0,35,100,10 | o=0,45,10,20 + 100,15,10,15",
        },
        .{
            .what = "above its holder",
            .in = "",
            .page =
            \\<div t=m style="columns:3;column-fill:auto;height:50px;width:300px;column-gap:0"><div t=z style="height:60px"></div><div t=c style="position:relative;height:20px"><i t=o style="position:absolute;top:-30px;left:0;width:10px;height:40px"></i></div></div>
            ,
            .browser = "m=0,0,300,50 | z=0,0,100,50 + 100,0,100,10 | c=100,10,100,20 | o=0,30,10,20 + 100,0,10,20",
        },
        .{
            .what = "above its holder, two columns",
            .in = "",
            .page =
            \\<div t=m style="columns:3;column-fill:auto;height:50px;width:300px;column-gap:0"><div t=z style="height:110px"></div><div t=c style="position:relative;height:20px"><i t=o style="position:absolute;top:-85px;left:0;width:10px;height:100px"></i></div></div>
            ,
            .browser = "m=0,0,300,50 | z=0,0,100,50 + 100,0,100,50 + 200,0,100,10 | c=200,10,100,20 | o=0,25,10,25 + 100,0,10,50 + 200,0,10,25",
        },
        .{
            .what = "above its holder in the first column",
            .in = "",
            .page =
            \\<div t=m style="columns:3;column-fill:auto;height:50px;width:300px;column-gap:0"><div t=z style="height:10px"></div><div t=c style="position:relative;height:20px"><i t=o style="position:absolute;top:-30px;left:0;width:10px;height:90px"></i></div></div>
            ,
            .browser = "m=0,0,300,50 | z=0,0,100,10 | c=0,10,100,20 | o=0,-20,10,70 + 100,0,10,20",
        },
        .{
            .what = "from the bottom, higher than its holder",
            .in = "",
            .page =
            \\<div t=m style="columns:3;column-fill:auto;height:50px;width:300px;column-gap:0"><div t=z style="height:60px"></div><div t=c style="position:relative;height:20px"><i t=o style="position:absolute;bottom:0;left:0;width:10px;height:40px"></i></div></div>
            ,
            .browser = "m=0,0,300,50 | z=0,0,100,50 + 100,0,100,10 | c=100,10,100,20 | o=0,40,10,10 + 100,0,10,30",
        },
        .{
            .what = "from the bottom, below its holder",
            .in = "",
            .page =
            \\<div t=m style="columns:3;column-fill:auto;height:50px;width:300px;column-gap:0"><div t=z style="height:30px"></div><div t=c style="position:relative;height:10px"><i t=o style="position:absolute;bottom:-40px;left:0;width:10px;height:20px"></i></div></div>
            ,
            .browser = "m=0,0,300,50 | z=0,0,100,30 | c=0,30,100,10 | o=100,10,10,20",
        },
        .{
            .what = "auto fill without a height",
            .in = "",
            .page =
            \\<div t=m style="columns:2;column-fill:auto;width:200px;column-gap:0"><div t=c style="position:relative;height:50px"><i t=o style="position:absolute;top:0;left:0;width:10px;height:120px"></i></div></div>
            ,
            .browser = "m=0,0,200,120 | c=0,0,100,50 | o=0,0,10,120",
        },
        .{
            .what = "auto fill with a largest height",
            .in = "",
            .page =
            \\<div t=m style="columns:2;column-fill:auto;max-height:80px;width:200px;column-gap:0"><div t=c style="position:relative;height:50px"><i t=o style="position:absolute;top:0;left:0;width:10px;height:120px"></i></div></div>
            ,
            .browser = "m=0,0,200,80 | c=0,0,100,50 | o=0,0,10,80 + 100,0,10,40",
        },
        .{
            .what = "clipped by its holder",
            .in = "",
            .page =
            \\<div t=m style="columns:2;column-fill:auto;height:50px;width:200px;column-gap:0"><div t=z style="height:20px"></div><div t=c style="position:relative;height:50px;overflow:clip"><i t=o style="position:absolute;top:10px;left:0;width:10px;height:300px"></i></div></div>
            ,
            .browser = "m=0,0,200,50 | z=0,0,100,20 | c=0,20,100,30 + 100,0,100,20 | o=0,30,10,20 + 100,0,10,280",
        },
        .{
            .what = "clipped by its holder in one column",
            .in = "",
            .page =
            \\<div t=m style="columns:2;column-fill:auto;height:50px;width:200px;column-gap:0"><div t=z style="height:20px"></div><div t=c style="position:relative;height:20px;overflow:clip"><i t=o style="position:absolute;top:10px;left:0;width:10px;height:300px"></i></div></div>
            ,
            .browser = "m=0,0,200,50 | z=0,0,100,20 | c=0,20,100,20 | o=0,30,10,300",
        },
        .{
            .what = "in a container in a column",
            .in = "",
            .page =
            \\<div t=m style="columns:2;column-fill:auto;height:50px;width:200px;column-gap:0"><div t=i style="columns:2;column-gap:0"><div t=a style="height:150px;position:relative"><i t=p style="position:absolute;top:20px;width:10px;height:60px"></i></div></div></div>
            ,
            .browser = "m=0,0,200,50 | i=0,0,100,50 + 100,0,100,25 | a=0,0,50,50 + 50,0,50,50 + 100,0,50,25 + 150,0,50,25 | p=0,20,10,30 + 50,0,10,30",
        },
        .{
            .what = "past the end of a container in a column",
            .in = "",
            .page =
            \\<div t=m style="columns:2;column-fill:auto;height:50px;width:200px;column-gap:0"><div t=i style="columns:2;column-gap:0"><div t=a style="height:80px;position:relative"><i t=p style="position:absolute;top:60px;width:10px;height:60px"></i></div></div></div>
            ,
            .browser = "m=0,0,200,50 | i=0,0,100,50 | a=0,0,50,50 + 50,0,50,30 | p=50,10,10,40 + 100,0,10,20",
        },
        .{
            .what = "nothing but it, auto fill",
            .in = "",
            .page =
            \\<div t=m style="columns:2;column-fill:auto;height:50px;width:200px;column-gap:0"><div t=c style="position:relative"><i t=o style="position:absolute;top:0;left:0;width:10px;height:120px"></i></div></div>
            ,
            .browser = "m=0,0,200,50 | c=0,0,100,0 | o=0,0,10,50 + 100,0,10,50 + 200,0,10,20",
        },
        .{
            .what = "nothing but it, balanced",
            .in = "",
            .page =
            \\<div t=m style="columns:2;width:200px;column-gap:0"><div t=c style="position:relative"><i t=o style="position:absolute;top:0;left:0;width:10px;height:120px"></i></div></div>
            ,
            .browser = "m=0,0,200,60 | c=0,0,100,0 | o=0,0,10,60 + 100,0,10,60",
        },
        .{
            .what = "higher than the columns, balanced",
            .in = "",
            .page =
            \\<div t=m style="columns:2;width:200px;column-gap:0"><div t=a style="height:40px"></div><div t=c style="position:relative;height:40px"><i t=o style="position:absolute;top:0;left:0;width:10px;height:120px"></i></div></div>
            ,
            .browser = "m=0,0,200,80 | a=0,0,100,40 | c=0,40,100,40 | o=0,40,10,40 + 100,0,10,80",
        },
        .{
            .what = "within the columns, balanced",
            .in = "",
            .page =
            \\<div t=m style="columns:2;width:200px;column-gap:0"><div t=a style="height:60px"></div><div t=c style="position:relative;height:60px"><i t=o style="position:absolute;top:10px;left:0;width:10px;height:20px"></i></div></div>
            ,
            .browser = "m=0,0,200,60 | a=0,0,100,60 | c=100,0,100,60 | o=100,10,10,20",
        },
        .{
            .what = "a menu below an item, balanced",
            .in = "",
            .page =
            \\<div t=m style="columns:3;width:300px;column-gap:0"><div t=a style="height:20px"></div><div t=b style="height:20px"></div><div t=c style="position:relative;height:20px;break-inside:avoid"><div t=o style="position:absolute;top:100%;left:0;width:50px"><p t=p style="margin:0;height:20px"></p><p t=q style="margin:0;height:20px"></p></div></div><div t=d style="height:20px"></div><div t=e style="height:20px"></div><div t=f style="height:20px"></div></div>
            ,
            .browser = "m=0,0,300,60 | a=0,0,100,20 | b=0,20,100,20 | c=0,40,100,20 | o=100,0,50,40 | p=100,0,50,20 | q=100,20,50,20 | d=100,0,100,20 | e=100,20,100,20 | f=100,40,100,20",
        },
        .{
            .what = "held by the container in a column",
            .in = "",
            .page =
            \\<div t=m style="columns:2;column-fill:auto;height:50px;width:200px;column-gap:0"><div t=z style="height:20px"></div><div t=i style="columns:2;column-gap:0;position:relative"><div t=a style="height:80px"></div><i t=p style="position:absolute;top:10px;left:0;width:10px;height:40px"></i></div></div>
            ,
            .browser = "m=0,0,200,50 | z=0,0,100,20 | i=0,20,100,30 + 100,0,100,10 | a=0,20,50,30 + 50,20,50,30 + 100,0,50,10 + 150,0,50,10 | p=0,30,10,20 + 100,0,10,20",
        },
        .{
            .what = "above and below a heading",
            .in = "",
            .page =
            \\<div t=m style="columns:2;width:200px;column-gap:0"><div t=c style="position:relative"><div t=a style="height:40px"></div><div t=h style="column-span:all;height:10px"></div><div t=b style="height:40px"></div><i t=o style="position:absolute;top:10px;left:0;width:10px;height:50px"></i></div></div>
            ,
            .browser = "m=0,0,200,60 | c=0,0,100,20 + 100,0,100,20 + 0,30,100,30 + 100,30,100,10 | a=0,0,100,20 + 100,0,100,20 | h=0,20,200,10 | b=0,30,100,30 + 100,30,100,10 | o=0,10,10,10 + 100,0,10,20 + 0,30,10,20",
        },
    });
}

test "containers in one another in a positioned box in columns, in the headings across of these: each has its own columns (CSS Fragmentation 3 2.2, CSS Multicol 1 6)" {
    // (Chrome 160 and Firefox 162; Safari 27.3 the same, with a grid that is wider.)
    try test_page.expectPieces(&.{
        .{
            .what = "with nothing else in the columns around",
            .page =
            \\<div style="columns:2;column-gap:0"><div t=g style="position:absolute;display:grid"><div t=o style="columns:3;column-gap:0"><div t=q style="column-span:all"><div t=i style="columns:3;column-gap:0"><span t=x>XXXX</span><div t=s style="column-span:all;height:20px"></div></div></div></div></div></div>
            ,
            .browser = "g=0,0,120,30 | o=0,0,120,30 | q=0,0,120,30 | i=0,0,120,30 | x=0,0,40,10 | s=0,10,120,20",
        },
        .{
            .what = "... with something that is parted",
            .page =
            \\<div style="columns:2;column-gap:0"><div t=g style="position:absolute;display:grid"><div t=o style="columns:3;column-gap:0"><div t=q style="column-span:all"><div t=i style="columns:3;column-gap:0"><span t=x>XXXX</span><div t=s style="column-span:all;height:20px"></div></div></div></div></div><div style="height:40px"></div></div>
            ,
            .browser = "g=0,0,120,30 | o=0,0,120,30 | q=0,0,120,30 | i=0,0,120,30 | x=0,0,40,10 | s=0,10,120,20",
        },
    });
}

test "a positioned box in a heading across goes on with that in the columns of the container around this one (CSS Fragmentation 3 2.2, 5.5; CSS Multicol 1 6)" {
    // Of 13 pages the three are alike on 11; Chrome and Firefox on 2 more.
    try test_page.expectPieces(&.{
        .{
            .what = "a positioned box in a heading across that goes on",
            .in = "",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;height:100px;column-fill:auto"><div style="height:40px"></div><div t=i style="columns:2;column-gap:0"><div t=h style="column-span:all;height:160px;position:relative"><div t=p style="position:absolute;width:20px;height:160px"></div></div></div></div>
            ,
            .browser = "c=0,0,200,100 | i=0,40,100,60 + 100,0,100,100 | h=0,40,100,60 + 100,0,100,100 | p=0,40,20,60 + 100,0,20,100",
        },
        .{
            .what = "... from its top to its bottom",
            .in = "",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;height:100px;column-fill:auto"><div style="height:40px"></div><div t=i style="columns:2;column-gap:0"><div t=h style="column-span:all;height:160px;position:relative"><div t=p style="position:absolute;width:20px;top:0;bottom:0"></div></div></div></div>
            ,
            .browser = "c=0,0,200,100 | i=0,40,100,60 + 100,0,100,100 | h=0,40,100,60 + 100,0,100,100 | p=0,40,20,60 + 100,0,20,100",
        },
        .{
            .what = "... below its top",
            .in = "",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;height:100px;column-fill:auto"><div style="height:40px"></div><div t=i style="columns:2;column-gap:0"><div t=h style="column-span:all;height:160px;position:relative"><div t=p style="position:absolute;width:20px;top:70px;height:20px"></div></div></div></div>
            ,
            .browser = "c=0,0,200,100 | i=0,40,100,60 + 100,0,100,100 | h=0,40,100,60 + 100,0,100,100 | p=100,10,20,20",
        },
        .{
            .what = "... from its bottom",
            .in = "",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;height:100px;column-fill:auto"><div style="height:40px"></div><div t=i style="columns:2;column-gap:0"><div t=h style="column-span:all;height:160px;position:relative"><div t=p style="position:absolute;width:20px;bottom:10px;height:110px;right:5px"></div></div></div></div>
            ,
            .browser = "c=0,0,200,100 | i=0,40,100,60 + 100,0,100,100 | h=0,40,100,60 + 100,0,100,100 | p=75,80,20,20 + 175,0,20,90",
        },
        .{
            .what = "... in a box in it",
            .in = "",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;height:100px;column-fill:auto"><div style="height:40px"></div><div t=i style="columns:2;column-gap:0"><div t=h style="column-span:all;height:160px;"><div style="height:40px"></div><div t=a style="height:120px;position:relative"><div t=p style="position:absolute;width:20px;height:120px"></div></div></div></div></div>
            ,
            .browser = "c=0,0,200,100 | i=0,40,100,60 + 100,0,100,100 | h=0,40,100,60 + 100,0,100,100 | a=0,80,100,20 + 100,0,100,100 | p=0,80,20,20 + 100,0,20,100",
        },
        .{
            .what = "... in a box in it, from its top to its bottom",
            .in = "",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;height:100px;column-fill:auto"><div style="height:40px"></div><div t=i style="columns:2;column-gap:0"><div t=h style="column-span:all;height:160px;"><div style="height:40px"></div><div t=a style="height:120px;position:relative"><div t=p style="position:absolute;width:20px;top:0;bottom:0"></div></div></div></div></div>
            ,
            .browser = "c=0,0,200,100 | i=0,40,100,60 + 100,0,100,100 | h=0,40,100,60 + 100,0,100,100 | a=0,80,100,20 + 100,0,100,100 | p=0,80,20,20 + 100,0,20,100",
        },
        .{
            .what = "... where it was met",
            .in = "",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;height:100px;column-fill:auto"><div style="height:40px"></div><div t=i style="columns:2;column-gap:0"><div t=h style="column-span:all;height:160px;position:relative"><div style="height:90px"></div><div t=p style="position:absolute;width:20px;height:20px"></div><div style="height:10px"></div></div></div></div>
            ,
            .browser = "c=0,0,200,100 | i=0,40,100,60 + 100,0,100,100 | h=0,40,100,60 + 100,0,100,100 | p=100,30,20,20",
        },
        .{
            .what = "... where it was met, in a box in it",
            .in = "",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;height:100px;column-fill:auto"><div style="height:40px"></div><div t=i style="columns:2;column-gap:0"><div t=h style="column-span:all;height:160px;"><div t=a style="position:relative"><div style="height:50px"></div><div t=p style="position:absolute;width:20px;height:20px"></div><div style="height:50px"></div></div></div></div></div>
            ,
            .browser = "c=0,0,200,100 | i=0,40,100,60 + 100,0,100,100 | h=0,40,100,60 + 100,0,100,100 | a=0,40,100,60 + 100,0,100,40 | p=0,90,20,10 + 100,0,20,10",
        },
        .{
            .what = "... in a heading that has a margin at its left",
            .in = "",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;height:100px;column-fill:auto"><div style="height:40px"></div><div t=i style="columns:2;column-gap:0"><div t=h style="column-span:all;height:160px;position:relative;margin-left:30px"><div t=p style="position:absolute;width:20px;top:0;height:160px"></div></div></div></div>
            ,
            .browser = "c=0,0,200,100 | i=0,40,100,60 + 100,0,100,100 | h=30,40,70,60 + 130,0,70,100 | p=30,40,20,60 + 130,0,20,100",
        },
        .{
            .what = "... with one in it",
            .in = "",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;height:100px;column-fill:auto"><div style="height:40px"></div><div t=i style="columns:2;column-gap:0"><div t=h style="column-span:all;height:160px;position:relative"><div t=p style="position:absolute;width:20px;top:0;height:160px"><div t=q style="position:absolute;top:50px;left:3px;width:5px;height:30px"></div></div></div></div></div>
            ,
            .browser = "c=0,0,200,100 | i=0,40,100,60 + 100,0,100,100 | h=0,40,100,60 + 100,0,100,100 | p=0,40,20,60 + 100,0,20,100 | q=3,90,5,10 + 103,0,5,20",
        },
        .{
            .what = "... below something in columns",
            .in = "",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;height:100px;column-fill:auto"><div style="height:40px"></div><div t=i style="columns:2;column-gap:0"><div t=x style="height:20px"></div><div t=h style="column-span:all;height:160px;position:relative"><div t=p style="position:absolute;width:20px;top:0;height:160px"></div></div></div></div>
            ,
            .browser = "c=0,0,200,100 | i=0,40,100,60 + 100,0,100,100 + 200,0,100,10 | x=0,40,50,10 + 50,40,50,10 | h=0,50,100,50 + 100,0,100,100 + 200,0,100,10 | p=0,50,20,50 + 100,0,20,100 + 200,0,20,10",
        },
        .{
            .what = "... in a heading that is in one column",
            .in = "",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;height:100px;column-fill:auto"><div style="height:40px"></div><div t=i style="columns:2;column-gap:0"><div t=h style="column-span:all;height:30px;position:relative"><div t=p style="position:absolute;width:20px;top:5px;height:40px"></div></div></div></div>
            ,
            .browser = "c=0,0,200,100 | i=0,40,100,30 | h=0,40,100,30 | p=0,45,20,40",
        },
        .{
            .what = "... in one that begins in the next column",
            .in = "",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;height:50px;column-fill:auto"><div style="height:40px"></div><div t=i style="columns:2;column-gap:0"><div t=x style="height:100px"></div><div t=h style="column-span:all;height:30px;position:relative"><div t=p style="position:absolute;width:20px;top:5px;height:10px"></div></div></div></div>
            ,
            .browser = "c=0,0,200,50 | i=0,40,100,10 + 100,0,100,50 + 200,0,100,20 | x=0,40,50,10 + 50,40,50,10 + 100,0,50,40 + 150,0,50,40 | h=100,40,100,10 + 200,0,100,20 | p=100,45,20,5 + 200,0,20,5",
        },
    });
}

test "balanced columns are as high as the positioned boxes in them ask for" {
    // Of 16 pages the three are alike on 3; Chrome and Firefox on 5 more, Chrome and Safari on 2, Firefox and Safari on 1.
    try test_page.expectPieces(&.{
        .{
            .what = "kept together, with more in it than its height",
            .in = "",
            .page =
            \\<div t=m style="columns:3;width:300px;column-gap:0"><div t=a style="height:20px"></div><div t=b style="height:20px"></div><div t=c style="height:20px;break-inside:avoid"><div t=o style="height:50px;width:20px"></div></div><div t=d style="height:20px"></div><div t=e style="height:20px"></div><div t=f style="height:20px"></div></div>
            ,
            .browser = "m=0,0,300,50 | a=0,0,100,20 | b=0,20,100,20 | c=100,0,100,20 | o=100,0,20,50 | d=100,20,100,20 | e=100,40,100,10 + 200,0,100,10 | f=200,10,100,20",
        },
        .{
            .what = "a picture that is placed in its box",
            .in = "",
            .page =
            \\<div t=m style="columns:2;width:200px;column-gap:0"><div t=a style="height:40px;position:relative"><canvas t=o width=20 height=40 style="position:absolute;top:0;left:0"></canvas></div><div t=b style="height:10px"></div></div>
            ,
            .browser = "m=0,0,200,40 | a=0,0,100,40 | o=0,0,20,40 | b=100,0,100,10",
        },
        .{
            .what = "a picture that is placed below its box",
            .in = "",
            .page =
            \\<div t=m style="columns:2;width:200px;column-gap:0"><div t=a style="height:40px;position:relative"><canvas t=o width=20 height=30 style="position:absolute;top:100%;left:0"></canvas></div><div t=b style="height:10px"></div><div t=c style="height:40px"></div></div>
            ,
            .browser = "m=0,0,200,70 | a=0,0,100,40 | o=0,40,20,30 | b=0,40,100,10 | c=0,50,100,20 + 100,0,100,20",
        },
        .{
            .what = "a picture that is placed at the end of the first column",
            .in = "",
            .page =
            \\<div t=m style="columns:2;width:200px;column-gap:0"><div t=a style="height:40px;position:relative"><canvas t=o width=20 height=20 style="position:absolute;top:30px;left:0"></canvas></div><div t=b style="height:40px"></div></div>
            ,
            .browser = "m=0,0,200,50 | a=0,0,100,40 | o=0,30,20,20 | b=0,40,100,10 + 100,0,100,30",
        },
        .{
            .what = "lines in a card with a menu that is not seen",
            .in = "",
            .page =
            \\<div t=m style="columns:2;width:200px;column-gap:0"><div t=a style="position:relative;break-inside:avoid">X<br>X<div t=o style="position:absolute;top:100%;left:0;visibility:hidden"><p t=p style="margin:0">X</p><p t=q style="margin:0">X</p></div></div><div t=b style="position:relative;break-inside:avoid">X<br>X</div><div t=c style="position:relative;break-inside:avoid">X<br>X</div></div>
            ,
            .browser = "m=0,0,200,40 | a=0,0,100,20 | o=0,20,10,20 | p=0,20,10,10 | q=0,30,10,10 | b=0,20,100,20 | c=100,0,100,20",
        },
        .{
            .what = "lines in a card with a menu, and no word on breaks",
            .in = "",
            .page =
            \\<div t=m style="columns:2;width:200px;column-gap:0"><div t=a style="position:relative">X<br>X<div t=o style="position:absolute;top:100%;left:0;margin:0;padding:0"><p t=p style="margin:0">X</p><p t=q style="margin:0">X</p></div></div><div t=b style="position:relative">X<br>X</div><div t=c style="position:relative">X<br>X</div></div>
            ,
            .browser = "m=0,0,200,40 | a=0,0,100,20 | o=0,20,10,20 | p=0,20,10,10 | q=0,30,10,10 | b=0,20,100,20 | c=100,0,100,20",
        },
        .{
            .what = "a menu of the last card",
            .in = "",
            .page =
            \\<div t=m style="columns:2;width:200px;column-gap:0"><div t=a style="position:relative">X<br>X</div><div t=b style="position:relative">X<br>X<div t=o style="position:absolute;top:100%;left:0;margin:0;padding:0"><p t=p style="margin:0">X</p><p t=q style="margin:0">X</p><p t=r style="margin:0">X</p></div></div></div>
            ,
            .browser = "m=0,0,200,40 | a=0,0,100,20 | b=0,20,100,20 | o=100,0,10,30 | p=100,0,10,10 | q=100,10,10,10 | r=100,20,10,10",
        },
        .{
            .what = "a menu of the last card, kept together",
            .in = "",
            .page =
            \\<div t=m style="columns:2;width:200px;column-gap:0"><div t=a style="position:relative;break-inside:avoid">X<br>X</div><div t=b style="position:relative;break-inside:avoid">X<br>X<div t=o style="position:absolute;top:100%;left:0;margin:0;padding:0"><p t=p style="margin:0">X</p><p t=q style="margin:0">X</p><p t=r style="margin:0">X</p></div></div></div>
            ,
            .browser = "m=0,0,200,50 | a=0,0,100,20 | b=0,20,100,20 | o=0,40,10,10 + 100,0,10,20 | p=0,40,10,10 | q=100,0,10,10 | r=100,10,10,10",
        },
        .{
            .what = "overlays that fill their cards",
            .in = "",
            .page =
            \\<div t=m style="columns:3;width:300px;column-gap:0"><div t=a style="position:relative;break-inside:avoid;height:30px"><i t=o style="position:absolute;inset:0"></i></div><div t=b style="position:relative;break-inside:avoid;height:50px"><i t=p style="position:absolute;inset:0"></i></div><div t=c style="position:relative;break-inside:avoid;height:20px"><i t=q style="position:absolute;inset:0"></i></div><div t=d style="position:relative;height:40px"><i t=r style="position:absolute;inset:0"></i></div></div>
            ,
            .browser = "m=0,0,300,60 | a=0,0,100,30 | o=0,0,100,30 | b=100,0,100,50 | p=100,0,100,50 | c=200,0,100,20 | q=200,0,100,20 | d=200,20,100,40 | r=200,20,100,40",
        },
        .{
            .what = "in one another",
            .in = "",
            .page =
            \\<div t=m style="columns:2;width:200px;column-gap:0"><div t=a style="position:relative;height:30px"><div t=o style="position:absolute;top:20px;left:0;width:50px;height:10px"><div t=p style="position:absolute;top:5px;left:5px;width:10px;height:70px"></div></div></div><div t=b style="height:30px"></div></div>
            ,
            .browser = "m=0,0,200,47.5 | a=0,0,100,30 | o=0,20,50,10 | p=5,25,10,22.5 + 105,0,10,47.5 | b=0,30,100,17.5 + 100,0,100,12.5",
        },
        .{
            .what = "a break asked for in it",
            .in = "",
            .page =
            \\<div t=m style="columns:2;width:200px;column-gap:0"><div t=a style="position:relative;height:30px"><div t=o style="position:absolute;top:0;left:0;width:50px"><p t=p style="margin:0;height:10px"></p><p t=q style="margin:0;height:20px;break-before:column"></p></div></div><div t=b style="height:30px"></div></div>
            ,
            .browser = "m=0,0,200,30 | a=0,0,100,30 | o=0,0,50,30 + 100,0,50,20 | p=0,0,50,10 | q=100,0,50,20 | b=100,0,100,30",
        },
        .{
            .what = "met before a heading, held around it",
            .in = "",
            .page =
            \\<div t=m style="columns:2;width:200px;column-gap:0"><div t=c style="position:relative"><i t=o style="position:absolute;top:10px;left:0;width:10px;height:50px"></i><div t=a style="height:40px"></div><div t=h style="column-span:all;height:10px"></div><div t=b style="height:40px"></div></div></div>
            ,
            .browser = "m=0,0,200,60 | c=0,0,100,30 + 100,0,100,10 + 0,40,100,20 + 100,40,100,20 | o=0,10,10,20 + 100,0,10,30 | a=0,0,100,30 + 100,0,100,10 | h=0,30,200,10 | b=0,40,100,20 + 100,40,100,20",
        },
        .{
            .what = "below a heading",
            .in = "",
            .page =
            \\<div t=m style="columns:2;width:200px;column-gap:0"><div t=a style="height:40px"></div><div t=h style="column-span:all;height:10px"></div><div t=b style="height:40px;position:relative"><i t=o style="position:absolute;top:10px;left:0;width:10px;height:90px"></i></div></div>
            ,
            .browser = "m=0,0,200,80 | a=0,0,100,20 + 100,0,100,20 | h=0,20,200,10 | b=0,30,100,40 | o=0,40,10,40 + 100,30,10,50",
        },
        .{
            .what = "above a heading",
            .in = "",
            .page =
            \\<div t=m style="columns:2;width:200px;column-gap:0"><div t=b style="height:40px;position:relative"><i t=o style="position:absolute;top:10px;left:0;width:10px;height:90px"></i></div><div t=h style="column-span:all;height:10px"></div><div t=a style="height:40px"></div></div>
            ,
            .browser = "m=0,0,200,80 | b=0,0,100,40 | o=0,10,10,40 + 100,0,10,50 | h=0,50,200,10 | a=0,60,100,20 + 100,60,100,20",
        },
        .{
            .what = "an overlay on a card that is parted",
            .in = "",
            .page =
            \\<div t=m style="columns:2;width:200px;column-gap:0"><div t=a style="height:20px"></div><div t=b style="height:60px;position:relative;padding:3px"><i t=o style="position:absolute;inset:2px"></i></div></div>
            ,
            .browser = "m=0,0,200,43 | a=0,0,100,20 | b=0,20,100,23 + 100,0,100,43 | o=2,22,96,21 + 102,0,96,41",
        },
        .{
            .what = "in an inline box in columns",
            .in = "",
            .page =
            \\<div t=m style="columns:2;width:200px;column-gap:0">X<br>X<br><span t=s style="position:relative">X<i t=o style="position:absolute;top:5px;left:5px;width:10px;height:50px"></i></span><br>X</div>
            ,
            .browser = "m=0,0,200,40 | s=0,20,10,10 | o=5,25,10,15 + 105,0,10,35",
        },
    });
}

test "a container in a column of another one goes on in the next one of these (CSS Fragmentation 3 2.2)" {
    // Of 32 pages the three are alike on 7; Chrome and Firefox on 12 more, Chrome and Safari on 5.
    try test_page.expectPieces(&.{
        .{
            .what = "in one column of the other",
            .in = "",
            .page =
            \\<div t=m style="columns:2;column-fill:auto;height:50px;width:200px;column-gap:0"><div t=i style="columns:2;column-gap:0"><div t=a style="height:40px"></div></div></div>
            ,
            .browser = "m=0,0,200,50 | i=0,0,100,20 | a=0,0,50,20 + 50,0,50,20",
        },
        .{
            .what = "in two",
            .in = "",
            .page =
            \\<div t=m style="columns:2;column-fill:auto;height:50px;width:200px;column-gap:0"><div t=z style="height:20px"></div><div t=i style="columns:2;column-gap:0"><div t=a style="height:100px"></div></div><div t=y style="height:10px"></div></div>
            ,
            .browser = "m=0,0,200,50 | z=0,0,100,20 | i=0,20,100,30 + 100,0,100,20 | a=0,20,50,30 + 50,20,50,30 + 100,0,50,20 + 150,0,50,20 | y=100,20,100,10",
        },
        .{
            .what = "in two, with a border",
            .in = "",
            .page =
            \\<div t=m style="columns:2;column-fill:auto;height:50px;width:200px;column-gap:0"><div t=z style="height:20px"></div><div t=i style="columns:2;column-gap:0;border:5px solid;padding:2px"><div t=a style="height:80px"></div></div><div t=y style="height:10px"></div></div>
            ,
            .browser = "m=0,0,200,50 | z=0,0,100,20 | i=0,20,100,30 + 100,0,100,24 | a=7,27,43,23 + 50,27,43,23 + 107,0,43,17 + 150,0,43,17 | y=100,24,100,10",
        },
        .{
            .what = "in three, lines",
            .in = "",
            .page =
            \\<div t=m style="columns:3;column-fill:auto;height:50px;width:300px;column-gap:0;orphans:1;widows:1"><div t=z style="height:20px"></div><div t=i style="columns:2;column-gap:0">X<br>X<br>X<br>X<br>X<br>X<br>X<br>X<br>X<br>X<br>X<br>X<br>X<br>X<br>X<br><span t=s>X</span><br>X<br>X</div><div t=y style="height:10px"></div></div>
            ,
            .browser = "m=0,0,300,50 | z=0,0,100,20 | i=0,20,100,30 + 100,0,100,50 + 200,0,100,10 | s=150,40,10,10 | y=200,10,100,10",
        },
        .{
            .what = "balanced around it",
            .in = "",
            .page =
            \\<div t=m style="columns:2;width:200px;column-gap:0"><div t=i style="columns:2;column-gap:0"><div t=a style="height:100px"></div></div></div>
            ,
            .browser = "m=0,0,200,25 | i=0,0,100,25 + 100,0,100,25 | a=0,0,50,25 + 50,0,50,25 + 100,0,50,25 + 150,0,50,25",
        },
        .{
            .what = "balanced around it, with more",
            .in = "",
            .page =
            \\<div t=m style="columns:2;width:200px;column-gap:0"><div t=z style="height:30px"></div><div t=i style="columns:2;column-gap:0"><div t=a style="height:100px"></div></div><div t=y style="height:40px"></div></div>
            ,
            .browser = "m=0,0,200,60 | z=0,0,100,30 | i=0,30,100,30 + 100,0,100,20 | a=0,30,50,30 + 50,30,50,30 + 100,0,50,20 + 150,0,50,20 | y=100,20,100,40",
        },
        .{
            .what = "of a height",
            .in = "",
            .page =
            \\<div t=m style="columns:2;column-fill:auto;height:50px;width:200px;column-gap:0"><div t=i style="columns:2;column-gap:0;height:80px"><div t=a style="height:100px"></div></div></div>
            ,
            .browser = "m=0,0,200,50 | i=0,0,100,50 + 100,0,100,30 | a=0,0,50,50 + 50,0,50,50",
        },
        .{
            .what = "of a height, one after the other",
            .in = "",
            .page =
            \\<div t=m style="columns:2;column-fill:auto;height:50px;width:200px;column-gap:0"><div t=i style="columns:2;column-gap:0;height:80px;column-fill:auto"><div t=a style="height:100px"></div></div></div>
            ,
            .browser = "m=0,0,200,50 | i=0,0,100,50 + 100,0,100,30 | a=0,0,50,50 + 50,0,50,50",
        },
        .{
            .what = "with a heading across",
            .in = "",
            .page =
            \\<div t=m style="columns:3;column-fill:auto;height:50px;width:300px;column-gap:0"><div t=z style="height:20px"></div><div t=i style="columns:2;column-gap:0"><div t=a style="height:80px"></div><div t=h style="column-span:all;height:10px"></div><div t=b style="height:60px"></div></div></div>
            ,
            .browser = "m=0,0,300,50 | z=0,0,100,20 | i=0,20,100,30 + 100,0,100,50 | a=0,20,50,30 + 50,20,50,30 + 100,0,50,10 + 150,0,50,10 | h=100,10,100,10 | b=100,20,50,30 + 150,20,50,30",
        },
        .{
            .what = "no room for its first line",
            .in = "",
            .page =
            \\<div t=m style="columns:2;column-fill:auto;height:50px;width:200px;column-gap:0"><div t=z style="height:45px"></div><div t=i style="columns:2;column-gap:0">X<br>X<br>X<br>X</div></div>
            ,
            .browser = "m=0,0,200,50 | z=0,0,100,45 | i=100,0,100,20",
        },
        .{
            .what = "a float in it",
            .in = "",
            .page =
            \\<div t=m style="columns:2;column-fill:auto;height:50px;width:200px;column-gap:0"><div t=i style="columns:2;column-gap:0"><div t=f style="float:left;width:10px;height:120px"></div><div t=a style="height:20px"></div></div></div>
            ,
            .browser = "m=0,0,200,50 | i=0,0,100,50 + 100,0,100,10 | f=0,0,10,50 + 50,0,10,50 + 100,0,10,10 + 150,0,10,10 | a=0,0,50,20",
        },
        .{
            .what = "in one another, thrice",
            .in = "",
            .page =
            \\<div t=m style="columns:2;column-fill:auto;height:50px;width:200px;column-gap:0"><div t=i style="columns:2;column-gap:0"><div t=j style="columns:2;column-gap:0"><div t=a style="height:300px"></div></div></div></div>
            ,
            .browser = "m=0,0,200,50 | i=0,0,100,50 + 100,0,100,25 | j=0,0,50,50 + 50,0,50,50 + 100,0,50,25 + 150,0,50,25 | a=0,0,25,50 + 25,0,25,50 + 50,0,25,50 + 75,0,25,50 + 100,0,25,25 + 125,0,25,25 + 150,0,25,25 + 175,0,25,25",
        },
        .{
            .what = "not to be parted",
            .in = "",
            .page =
            \\<div t=m style="columns:2;column-fill:auto;height:50px;width:200px;column-gap:0"><div t=z style="height:20px"></div><div t=i style="columns:2;column-gap:0;break-inside:avoid"><div t=a style="height:80px"></div></div></div>
            ,
            .browser = "m=0,0,200,50 | z=0,0,100,20 | i=100,0,100,40 | a=100,0,50,40 + 150,0,50,40",
        },
        .{
            .what = "a break in it",
            .in = "",
            .page =
            \\<div t=m style="columns:3;column-fill:auto;height:50px;width:300px;column-gap:0"><div t=i style="columns:2;column-gap:0"><div t=a style="height:10px"></div><div t=b style="height:10px;break-before:column"></div><div t=c style="height:10px;break-before:column"></div></div></div>
            ,
            .browser = "m=0,0,300,50 | i=0,0,100,50 + 100,0,100,5 | a=0,0,50,10 | b=50,0,50,10 | c=100,0,50,5 + 150,0,50,5",
        },
        .{
            .what = "a positioned box in it",
            .in = "",
            .page =
            \\<div t=m style="columns:2;column-fill:auto;height:50px;width:200px;column-gap:0"><div t=i style="columns:2;column-gap:0"><div t=a style="height:150px;position:relative"><i t=p style="position:absolute;top:60px;width:10px;height:60px"></i></div></div></div>
            ,
            .browser = "m=0,0,200,50 | i=0,0,100,50 + 100,0,100,25 | a=0,0,50,50 + 50,0,50,50 + 100,0,50,25 + 150,0,50,25 | p=50,10,10,40 + 100,0,10,20",
        },
        .{
            .what = "past an inner container, narrower than its column",
            .in = "",
            .page =
            \\<div t=m style="columns:3;column-fill:auto;height:50px;width:320px;column-gap:10px"><div t=i style="columns:2;column-gap:4px;width:64px"><div t=a style="height:80px;position:relative"><i t=p style="position:absolute;top:20px;width:10px;height:260px"></i></div></div></div>
            ,
            .browser = "m=0,0,320,50 | i=0,0,64,50 | a=0,0,30,50 + 34,0,30,30 | p=0,20,10,30 + 34,0,10,50 + 68,0,10,50 + 102,0,10,50 + 136,0,10,50 + 170,0,10,30",
        },
        .{
            .what = "past an inner container that begins lower",
            .in = "",
            .page =
            \\<div t=m style="columns:3;column-fill:auto;height:50px;width:320px;column-gap:10px"><div t=z style="height:20px"></div><div t=i style="columns:2;column-gap:4px;width:64px"><div t=a style="height:40px;position:relative"><i t=p style="position:absolute;top:10px;width:10px;height:200px"></i></div></div></div>
            ,
            .browser = "m=0,0,320,50 | z=0,0,100,20 | i=0,20,64,30 | a=0,20,30,30 + 34,20,30,10 | p=0,30,10,20 + 34,20,10,30 + 68,20,10,30 + 102,20,10,30 + 136,20,10,30 + 170,20,10,30 + 204,20,10,30",
        },
        .{
            .what = "past an inner container in two columns",
            .in = "",
            .page =
            \\<div t=m style="columns:3;column-fill:auto;height:50px;width:320px;column-gap:10px"><div t=z style="height:20px"></div><div t=i style="columns:2;column-gap:4px;width:64px"><div t=a style="height:90px;position:relative"><i t=p style="position:absolute;top:10px;width:10px;height:300px"></i></div></div></div>
            ,
            .browser = "m=0,0,320,50 | z=0,0,100,20 | i=0,20,64,30 + 110,0,64,15 | a=0,20,30,30 + 34,20,30,30 + 110,0,30,15 + 144,0,30,15 | p=0,30,10,20 + 34,20,10,30 + 110,0,10,15 + 144,0,10,15 + 178,0,10,15 + 212,0,10,15 + 246,0,10,15 + 280,0,10,15 + 314,0,10,15 + 348,0,10,15 + 382,0,10,15 + 416,0,10,15 + 450,0,10,15 + 484,0,10,15 + 518,0,10,15 + 552,0,10,15 + 586,0,10,15 + 620,0,10,15 + 654,0,10,10",
        },
        .{
            .what = "past an inner container with a height of its own",
            .in = "",
            .page =
            \\<div t=m style="columns:3;column-fill:auto;height:50px;width:320px;column-gap:10px"><div t=i style="columns:2;column-gap:4px;width:64px;height:30px"><div t=a style="height:40px;position:relative"><i t=p style="position:absolute;top:10px;width:10px;height:200px"></i></div></div></div>
            ,
            .browser = "m=0,0,320,50 | i=0,0,64,30 | a=0,0,30,30 + 34,0,30,10 | p=0,10,10,20 + 34,0,10,30 + 68,0,10,30 + 102,0,10,30 + 136,0,10,30 + 170,0,10,30 + 204,0,10,30",
        },
        .{
            .what = "past an inner container with a height of its own in two",
            .in = "",
            .page =
            \\<div t=m style="columns:3;column-fill:auto;height:50px;width:320px;column-gap:10px"><div t=i style="columns:2;column-gap:4px;width:64px;height:70px"><div t=a style="height:130px;position:relative"><i t=p style="position:absolute;top:10px;width:10px;height:300px"></i></div></div></div>
            ,
            .browser = "m=0,0,320,50 | i=0,0,64,50 + 110,0,64,20 | a=0,0,30,50 + 34,0,30,50 + 110,0,30,15 + 144,0,30,15 | p=0,10,10,40 + 34,0,10,50 + 110,0,10,15 + 144,0,10,15 + 178,0,10,15 + 212,0,10,15 + 246,0,10,15 + 280,0,10,15 + 314,0,10,15 + 348,0,10,15 + 382,0,10,15 + 416,0,10,15 + 450,0,10,15 + 484,0,10,15 + 518,0,10,15 + 552,0,10,15",
        },
        .{
            .what = "held by the inner container itself",
            .in = "",
            .page =
            \\<div t=m style="columns:3;column-fill:auto;height:50px;width:320px;column-gap:10px"><div t=z style="height:20px"></div><div t=i style="columns:2;column-gap:4px;width:64px;position:relative"><div t=a style="height:40px"></div><i t=p style="position:absolute;top:10px;left:3px;width:10px;height:120px"></i></div></div>
            ,
            .browser = "m=0,0,320,50 | z=0,0,100,20 | i=0,20,64,20 | a=0,20,30,20 + 34,20,30,20 | p=3,30,10,20 + 113,0,10,50 + 223,0,10,50",
        },
        .{
            .what = "held by the inner container itself, met",
            .in = "",
            .page =
            \\<div t=m style="columns:3;column-fill:auto;height:50px;width:320px;column-gap:10px"><div t=z style="height:20px"></div><div t=i style="columns:2;column-gap:4px;width:64px;position:relative"><div t=a style="height:40px"></div><i t=p style="position:absolute;width:10px;height:120px"></i></div></div>
            ,
            .browser = "m=0,0,320,50 | z=0,0,100,20 | i=0,20,64,20 | a=0,20,30,20 + 34,20,30,20 | p=34,40,10,10 + 144,0,10,50 + 254,0,10,50 + 364,0,10,10",
        },
        .{
            .what = "held by the outer container, met in the inner",
            .in = "",
            .page =
            \\<div t=m style="columns:3;column-fill:auto;height:50px;width:320px;column-gap:10px;position:relative"><div t=z style="height:20px"></div><div t=i style="columns:2;column-gap:4px;width:64px"><div t=a style="height:40px"></div><i t=p style="position:absolute;width:10px;height:120px"></i></div></div>
            ,
            .browser = "m=0,0,320,50 | z=0,0,100,20 | i=0,20,64,20 | a=0,20,30,20 + 34,20,30,20 | p=34,40,10,120",
        },
        .{
            .what = "held by a box in the outer container, met in the inner",
            .in = "",
            .page =
            \\<div t=m style="columns:3;column-fill:auto;height:50px;width:320px;column-gap:10px"><div t=r style="position:relative"><div t=z style="height:20px"></div><div t=i style="columns:2;column-gap:4px;width:64px"><div t=a style="height:40px"></div><i t=p style="position:absolute;width:10px;height:120px"></i></div></div></div>
            ,
            .browser = "m=0,0,320,50 | r=0,0,100,40 | z=0,0,100,20 | i=0,20,64,20 | a=0,20,30,20 + 34,20,30,20 | p=34,40,10,10 + 144,0,10,50 + 254,0,10,50 + 364,0,10,10",
        },
        .{
            .what = "held by a box in the outer container, placed",
            .in = "",
            .page =
            \\<div t=m style="columns:3;column-fill:auto;height:50px;width:320px;column-gap:10px"><div t=r style="position:relative"><div t=z style="height:20px"></div><div t=i style="columns:2;column-gap:4px;width:64px"><div t=a style="height:40px"></div><i t=p style="position:absolute;top:30px;left:3px;width:10px;height:120px"></i></div></div></div>
            ,
            .browser = "m=0,0,320,50 | r=0,0,100,40 | z=0,0,100,20 | i=0,20,64,20 | a=0,20,30,20 + 34,20,30,20 | p=3,30,10,20 + 113,0,10,50 + 223,0,10,50",
        },
        .{
            .what = "inner container that is positioned",
            .in = "",
            .page =
            \\<div t=m style="columns:3;column-fill:auto;height:50px;width:320px;column-gap:10px"><div t=r style="position:relative;height:40px"><div t=i style="columns:2;column-gap:4px;width:64px;position:absolute;top:20px;left:5px"><div t=a style="height:90px"></div></div></div></div>
            ,
            .browser = "m=0,0,320,50 | r=0,0,100,40 | i=5,20,64,30 + 115,0,64,15 | a=5,20,30,30 + 39,20,30,30 + 115,0,30,15 + 149,0,30,15",
        },
        .{
            .what = "inner container that is positioned, a box in it past the end",
            .in = "",
            .page =
            \\<div t=m style="columns:3;column-fill:auto;height:50px;width:320px;column-gap:10px"><div t=r style="position:relative;height:40px"><div t=i style="columns:2;column-gap:4px;width:64px;position:absolute;top:20px;left:5px"><div t=a style="height:40px;position:relative"><i t=p style="position:absolute;top:10px;left:3px;width:10px;height:120px"></i></div></div></div></div>
            ,
            .browser = "m=0,0,320,50 | r=0,0,100,40 | i=5,20,64,30 | a=5,20,30,30 + 39,20,30,10 | p=8,30,10,20 + 42,20,10,30 + 76,20,10,30 + 110,20,10,30 + 144,20,10,10",
        },
        .{
            .what = "in three",
            .in = "",
            .page =
            \\<div t=m style="columns:3;column-fill:auto;height:50px;width:320px;column-gap:10px"><div t=i style="columns:2;column-gap:4px;width:84px"><div t=j style="columns:2;column-gap:2px;width:30px"><div t=a style="height:40px;position:relative"><i t=p style="position:absolute;top:10px;left:3px;width:10px;height:300px"></i></div></div></div></div>
            ,
            .browser = "m=0,0,320,50 | i=0,0,84,50 | j=0,0,30,50 | a=0,0,14,40 | p=3,10,10,40 + 19,0,10,50 + 35,0,10,50 + 51,0,10,50 + 67,0,10,50 + 83,0,10,50 + 99,0,10,10",
        },
        .{
            .what = "fixed in a container",
            .in = "",
            .page =
            \\<div t=m style="columns:2;column-fill:auto;height:50px;width:200px;column-gap:0"><div t=z style="height:70px"></div><div t=c style="position:relative"><i t=o style="position:fixed;width:10px;height:120px"></i></div></div>
            ,
            .browser = "m=0,0,200,50 | z=0,0,100,50 + 100,0,100,20 | c=100,20,100,0 | o=100,20,10,120",
        },
        .{
            .what = "fixed in a transformed box in a container",
            .in = "",
            .page =
            \\<div t=m style="columns:2;column-fill:auto;height:50px;width:200px;column-gap:0"><div t=z style="height:30px"></div><div t=c style="transform:translate(0,0);height:40px"><i t=o style="position:fixed;top:10px;left:4px;width:10px;height:60px"></i></div></div>
            ,
            .browser = "m=0,0,200,50 | z=0,0,100,30 | c=0,30,100,20 + 100,0,100,20 | o=4,40,10,10 + 104,0,10,50",
        },
        .{
            .what = "a heading across an inner container that has no room",
            .in = "",
            .page =
            \\<div t=m style="columns:2;column-fill:auto;height:50px;width:200px;column-gap:0"><div t=i style="columns:2;column-gap:0"><div t=a style="height:80px"></div><div t=h style="column-span:all;height:30px"></div><div t=b style="height:20px"></div></div></div>
            ,
            .browser = "m=0,0,200,50 | i=0,0,100,50 + 100,0,100,30 | a=0,0,50,40 + 50,0,50,40 | h=0,40,100,10 + 100,0,100,20 | b=100,20,50,10 + 150,20,50,10",
        },
        .{
            .what = "the same, a heading of two lines",
            .in = "",
            .page =
            \\<div t=m style="columns:2;column-fill:auto;height:50px;width:200px;column-gap:0;orphans:1;widows:1"><div t=i style="columns:2;column-gap:0"><div t=a style="height:80px"></div><div t=h style="column-span:all">X<br><span t=s>X</span></div><div t=b style="height:20px"></div></div></div>
            ,
            .browser = "m=0,0,200,50 | i=0,0,100,50 + 100,0,100,20 | a=0,0,50,40 + 50,0,50,40 | h=0,40,100,10 + 100,0,100,10 | s=100,0,10,10 | b=100,10,50,10 + 150,10,50,10",
        },
    });
}

test "columns in columns are shared out alike, and lines that stand alone in one make the outer ones no higher (CSS Multicol 1 7.1)" {
    // Of 30 pages the three are alike on 5; Chrome and Firefox on 16 more.
    try test_page.expectPieces(&.{
        .{
            .what = "2 lines",
            .in = "line-height:12px",
            .page =
            \\<div t=c style="columns:2;column-gap:0"><div t=l style="columns:2;column-gap:0">A<br>A</div></div>
            ,
            .browser = "c=0,0,400,12 | l=0,0,200,12",
        },
        .{
            .what = "3 lines",
            .in = "line-height:12px",
            .page =
            \\<div t=c style="columns:2;column-gap:0"><div t=l style="columns:2;column-gap:0">A<br>A<br>A</div></div>
            ,
            .browser = "c=0,0,400,12 | l=0,0,200,12 + 200,0,200,12",
        },
        .{
            .what = "4 lines",
            .in = "line-height:12px",
            .page =
            \\<div t=c style="columns:2;column-gap:0"><div t=l style="columns:2;column-gap:0">A<br>A<br>A<br>A</div></div>
            ,
            .browser = "c=0,0,400,12 | l=0,0,200,12 + 200,0,200,12",
        },
        .{
            .what = "6 lines",
            .in = "line-height:12px",
            .page =
            \\<div t=c style="columns:2;column-gap:0"><div t=l style="columns:2;column-gap:0">A<br>A<br>A<br>A<br>A<br>A</div></div>
            ,
            .browser = "c=0,0,400,24 | l=0,0,200,24 + 200,0,200,24",
        },
        .{
            .what = "6 lines, three in two",
            .in = "line-height:12px",
            .page =
            \\<div t=c style="columns:2;column-gap:0"><div t=l style="columns:3;column-gap:0">A<br>A<br>A<br>A<br>A<br>A</div></div>
            ,
            .browser = "c=0,0,400,12 | l=0,0,200,12 + 200,0,200,12",
        },
        .{
            .what = "6 lines, two in three",
            .in = "line-height:12px",
            .page =
            \\<div t=c style="columns:3;column-gap:0"><div t=l style="columns:2;column-gap:0">A<br>A<br>A<br>A<br>A<br>A</div></div>
            ,
            .browser = "c=0,0,400,12 | l=0,0,133.328,12 + 133.328,0,133.328,12 + 266.672,0,133.328,12",
        },
        .{
            .what = "two boxes, not to be parted",
            .in = "line-height:12px",
            .page =
            \\<div t=c style="columns:2;column-gap:0"><div t=l style="columns:2;column-gap:0"><div t=a style="height:24px;break-inside:avoid"></div><div t=b style="height:24px;break-inside:avoid"></div></div></div>
            ,
            .browser = "c=0,0,400,24 | l=0,0,200,24 | a=0,0,100,24 | b=100,0,100,24",
        },
        .{
            .what = "no break after the first",
            .in = "line-height:12px",
            .page =
            \\<div t=c style="columns:2;column-gap:0"><div t=l style="columns:2;column-gap:0"><div t=a style="height:12px;break-after:avoid"></div><div t=b style="height:12px;"></div><div t=d style="height:12px;"></div><div t=e style="height:12px;"></div></div></div>
            ,
            .browser = "c=0,0,400,12 | l=0,0,200,12 + 200,0,200,12 | a=0,0,100,12 | b=100,0,100,12 | d=200,0,100,12 | e=300,0,100,12",
        },
        .{
            .what = "no break after the second",
            .in = "line-height:12px",
            .page =
            \\<div t=c style="columns:2;column-gap:0"><div t=l style="columns:2;column-gap:0"><div t=a style="height:12px;"></div><div t=b style="height:12px;break-after:avoid"></div><div t=d style="height:12px;"></div><div t=e style="height:12px;"></div></div></div>
            ,
            .browser = "c=0,0,400,18 | l=0,0,200,18 + 200,0,200,6 | a=0,0,100,12 | b=0,12,100,6 + 100,0,100,6 | d=100,6,100,12 | e=200,0,100,6 + 300,0,100,6",
        },
        .{
            .what = "lines in a border",
            .in = "line-height:12px",
            .page =
            \\<div t=c style="columns:2;column-gap:0"><div t=l style="columns:2;column-gap:0"><div t=a style="border:2px solid">A<br>A<br>A<br>A</div></div></div>
            ,
            .browser = "c=0,0,400,14 | l=0,0,200,14 + 200,0,200,14 | a=0,0,100,14 + 100,0,100,14 + 200,0,100,14 + 300,0,100,14",
        },
        .{
            .what = "a padding",
            .in = "line-height:12px",
            .page =
            \\<div t=c style="columns:2;column-gap:0"><div t=l style="columns:2;column-gap:0"><div t=a style="padding:6px 0"><div t=b style="height:24px;"></div></div></div></div>
            ,
            .browser = "c=0,0,400,9 | l=0,0,200,9 + 200,0,200,9 | a=0,0,100,9 + 100,0,100,9 + 200,0,100,9 + 300,0,100,9 | b=0,6,100,3 + 100,0,100,9 + 200,0,100,9 + 300,0,100,3",
        },
        .{
            .what = "one inner column, 2 lines",
            .in = "line-height:12px",
            .page =
            \\<div t=c style="columns:2;column-gap:0"><div t=l style="columns:1;column-gap:0">A<br>A</div></div>
            ,
            .browser = "c=0,0,400,12 | l=0,0,200,12 + 200,0,200,12",
        },
        .{
            .what = "one inner column, 3 lines",
            .in = "line-height:12px",
            .page =
            \\<div t=c style="columns:2;column-gap:0"><div t=l style="columns:1;column-gap:0">A<br>A<br>A</div></div>
            ,
            .browser = "c=0,0,400,24 | l=0,0,200,24 + 200,0,200,12",
        },
        .{
            .what = "one inner column, 5 lines",
            .in = "line-height:12px",
            .page =
            \\<div t=c style="columns:2;column-gap:0"><div t=l style="columns:1;column-gap:0">A<br>A<br>A<br>A<br>A</div></div>
            ,
            .browser = "c=0,0,400,36 | l=0,0,200,36 + 200,0,200,24",
        },
        .{
            .what = "one inner column, a block of 2 lines",
            .in = "line-height:12px",
            .page =
            \\<div t=c style="columns:2;column-gap:0"><div t=l style="columns:1;column-gap:0"><div t=a style="">A<br>A</div></div></div>
            ,
            .browser = "c=0,0,400,12 | l=0,0,200,12 + 200,0,200,12 | a=0,0,200,12 + 200,0,200,12",
        },
        .{
            .what = "two inner columns, a block of 4 lines",
            .in = "line-height:12px",
            .page =
            \\<div t=c style="columns:2;column-gap:0"><div t=l style="columns:2;column-gap:0"><div t=a style="">A<br>A<br>A<br>A</div></div></div>
            ,
            .browser = "c=0,0,400,12 | l=0,0,200,12 + 200,0,200,12 | a=0,0,100,12 + 100,0,100,12 + 200,0,100,12 + 300,0,100,12",
        },
        .{
            .what = "... in a height",
            .in = "line-height:12px",
            .page =
            \\<div t=c style="columns:2;height:12px;column-fill:auto;column-gap:0"><div t=l style="columns:2;column-gap:0"><div t=a style="">A<br>A<br>A</div></div></div>
            ,
            .browser = "c=0,0,400,12 | l=0,0,200,12 + 200,0,200,12 | a=0,0,100,12 + 100,0,100,12 + 200,0,100,12",
        },
        .{
            .what = "... in a height",
            .in = "line-height:12px",
            .page =
            \\<div t=c style="columns:2;height:12px;column-fill:auto;column-gap:0"><div t=l style="columns:2;column-gap:0"><div t=a style="">A<br>A<br>A<br>A<br>A</div></div></div>
            ,
            .browser = "c=0,0,400,12 | l=0,0,200,12 + 200,0,200,12 + 400,0,200,12 | a=0,0,100,12 + 100,0,100,12 + 200,0,100,12 + 300,0,100,12 + 400,0,100,12",
        },
        .{
            .what = "two of a height, a block of 4 lines",
            .in = "line-height:12px",
            .page =
            \\<div t=c style="columns:2;column-gap:0"><div t=l style="columns:2;height:12px;column-fill:auto;column-gap:0"><div t=a style="">A<br>A<br>A<br>A</div></div></div>
            ,
            .browser = "c=0,0,400,12 | l=0,0,200,12 | a=0,0,100,12 + 100,0,100,12 + 200,0,100,12 + 300,0,100,12",
        },
        .{
            .what = "one line and three",
            .in = "line-height:12px",
            .page =
            \\<div t=c style="columns:2;column-gap:0"><div t=l style="columns:2;column-gap:0"><div t=a style="">A</div><div t=b style="">A<br>A<br>A</div></div></div>
            ,
            .browser = "c=0,0,400,18 | l=0,0,200,18 + 200,0,200,18 | a=0,0,100,12 | b=100,0,100,18 + 200,0,100,18 + 300,0,100,12",
        },
        .{
            .what = "three and one",
            .in = "line-height:12px",
            .page =
            \\<div t=c style="columns:2;column-gap:0"><div t=l style="columns:2;column-gap:0"><div t=a style="">A<br>A<br>A</div><div t=b style="">A</div></div></div>
            ,
            .browser = "c=0,0,400,12 | l=0,0,200,12 + 200,0,200,12 | a=0,0,100,12 + 100,0,100,12 + 200,0,100,12 | b=300,0,100,12",
        },
        .{
            .what = "no break after the first two",
            .in = "line-height:12px",
            .page =
            \\<div t=c style="columns:2;column-gap:0"><div t=l style="columns:2;column-gap:0"><div t=a style="break-after:avoid">A<br>A</div><div t=b style="">A<br>A</div></div></div>
            ,
            .browser = "c=0,0,400,24 | l=0,0,200,24 + 200,0,200,12 | a=0,0,100,24 + 100,0,100,12 | b=100,12,100,12 + 200,0,100,12",
        },
        .{
            .what = "no break after the first one",
            .in = "line-height:12px",
            .page =
            \\<div t=c style="columns:2;column-gap:0"><div t=l style="columns:2;column-gap:0"><div t=a style="break-after:avoid">A</div><div t=b style="">A<br>A<br>A</div></div></div>
            ,
            .browser = "c=0,0,400,18 | l=0,0,200,18 + 200,0,200,18 | a=0,0,100,12 | b=100,0,100,18 + 200,0,100,18 + 300,0,100,12",
        },
        .{
            .what = "no break after one of four, 24",
            .in = "line-height:12px",
            .page =
            \\<div t=c style="columns:2;column-gap:0"><div t=l style="columns:2;column-gap:0"><div t=a style="">A</div><div t=b style="break-after:avoid">A</div><div t=d style="">A</div><div t=e style="">A</div></div></div>
            ,
            .browser = "c=0,0,400,18 | l=0,0,200,18 + 200,0,200,12 | a=0,0,100,12 | b=100,0,100,12 | d=200,0,100,12 | e=300,0,100,12",
        },
        .{
            .what = "no break after one of four, 25",
            .in = "line-height:12px",
            .page =
            \\<div t=c style="columns:2;column-gap:0"><div t=l style="columns:2;column-gap:0"><div t=a style="">A</div><div t=b style="">A</div><div t=d style="break-after:avoid">A</div><div t=e style="">A</div></div></div>
            ,
            .browser = "c=0,0,400,12 | l=0,0,200,12 + 200,0,200,12 | a=0,0,100,12 | b=100,0,100,12 | d=200,0,100,12 | e=300,0,100,12",
        },
        .{
            .what = "below something",
            .in = "line-height:12px",
            .page =
            \\<div t=c style="columns:2;column-gap:0"><div t=z style="height:12px"></div><div t=l style="columns:2;column-gap:0"><div t=a style="">A<br>A<br>A<br>A</div></div></div>
            ,
            .browser = "c=0,0,400,24 | z=0,0,200,12 | l=200,0,200,24 | a=200,0,100,24 + 300,0,100,24",
        },
        .{
            .what = "above something",
            .in = "line-height:12px",
            .page =
            \\<div t=c style="columns:2;column-gap:0"><div t=l style="columns:2;column-gap:0"><div t=a style="">A<br>A<br>A<br>A</div></div><div t=z style="height:12px"></div></div>
            ,
            .browser = "c=0,0,400,24 | l=0,0,200,24 | a=0,0,100,24 + 100,0,100,24 | z=200,0,200,12",
        },
        .{
            .what = "three in three",
            .in = "line-height:12px",
            .page =
            \\<div t=c style="columns:3;column-gap:0"><div t=l style="columns:3;column-gap:0"><div t=a style="">A<br>A<br>A<br>A<br>A<br>A</div></div></div>
            ,
            .browser = "c=0,0,400,12 | l=0,0,133.328,12 + 133.328,0,133.328,12 | a=0,0,44.438,12 + 44.438,0,44.438,12 + 88.891,0,44.438,12 + 133.328,0,44.438,12 + 177.766,0,44.438,12 + 222.219,0,44.438,12",
        },
        .{
            .what = "three in three",
            .in = "line-height:12px",
            .page =
            \\<div t=c style="columns:3;column-gap:0"><div t=l style="columns:3;column-gap:0"><div t=a style="">A<br>A<br>A<br>A<br>A<br>A<br>A<br>A<br>A</div></div></div>
            ,
            .browser = "c=0,0,400,12 | l=0,0,133.328,12 + 133.328,0,133.328,12 + 266.672,0,133.328,12 | a=0,0,44.438,12 + 44.438,0,44.438,12 + 88.891,0,44.438,12 + 133.328,0,44.438,12 + 177.766,0,44.438,12 + 222.219,0,44.438,12 + 266.672,0,44.438,12 + 311.109,0,44.438,12 + 355.563,0,44.438,12",
        },
        .{
            .what = "three in three",
            .in = "line-height:12px",
            .page =
            \\<div t=c style="columns:3;column-gap:0"><div t=l style="columns:3;column-gap:0"><div t=a style="">A<br>A<br>A<br>A<br>A<br>A<br>A<br>A<br>A<br>A<br>A<br>A</div></div></div>
            ,
            .browser = "c=0,0,400,24 | l=0,0,133.328,24 + 133.328,0,133.328,24 | a=0,0,44.438,24 + 44.438,0,44.438,24 + 88.891,0,44.438,24 + 133.328,0,44.438,24 + 177.766,0,44.438,24 + 222.219,0,44.438,24",
        },
    });
}

/// How often something in the columns of `html` is looked at for where these end.
fn workOf(html: []const u8) !u64 {
    var page = try test_page.Page.init(html, "");
    defer page.deinit();
    _ = try page.rect(page.node("c"));
    return page.layout.documents.get(TestTree.document.id).?.tree.column_work;
}

test "a column that has no room for its first thing ends behind that, wherever it would rather end (GitHub #1372)" {
    const page =
        \\<div t=c style="columns:2;column-gap:0;column-fill:auto;height:5px;width:50px"><span><div t=a style="margin-top:3px">XX</div><div t=b>XX XX</div></span></div>
    ;
    // Chrome's. (Firefox does not part a line's box here, and Safari parts the lines.) Each column began with the empty line before the first block, and ended
    // above that again, some thousand times.
    try test_page.expectPieces(&.{.{
        .what = "a margin above the first of two blocks in an inline box",
        .page = page,
        .browser = "c=0,0,50,5 | a=0,3,25,2 + 25,0,25,10 | b=50,0,25,10 + 75,0,25,10",
    }});
    const work = try workOf(page);
    testing.expect(work < 100) catch |err| {
        std.debug.print("looked at {d} things\n", .{work});
        return err;
    };
}

test "the legend of a fieldset in several columns is with its first piece, wherever that begins (HTML 15.3.12; GitHub #1372, #1432)" {
    // Chrome 160's. Firefox 162 and Safari 27.3 have the same but on the third page, where they part the legend: 10 at the end of the first column, and 10 in the next.
    try test_page.expectPieces(&.{
        .{
            .what = "below a margin, in the first of three columns",
            .page =
            \\<div t=c style="columns:2;column-gap:10px;column-fill:auto;height:60px;width:320px"><fieldset t=f style="border:0;padding:0;margin:10px 0 0;min-width:0;height:130px"><legend t=l style="padding:0;height:20px">AA</legend><div t=d style="height:20px"></div></fieldset></div>
            ,
            .browser = "c=0,0,320,60 | f=0,10,155,50 + 165,0,155,60 + 330,0,155,20 | l=0,10,20,20 | d=0,30,155,20",
        },
        .{
            .what = "below something, in the first of three",
            .page =
            \\<div t=c style="columns:2;column-gap:10px;column-fill:auto;height:60px;width:320px"><div style="height:35px"></div><fieldset t=f style="border:0;padding:0;margin:0;min-width:0;height:130px"><legend t=l style="padding:0;height:20px">AA</legend><div t=d style="height:20px"></div></fieldset></div>
            ,
            .browser = "c=0,0,320,60 | f=0,35,155,25 + 165,0,155,60 + 330,0,155,45 | l=0,35,20,20 | d=0,55,155,5 + 165,0,155,15",
        },
        .{
            .what = "with no room for the legend at the end of a column",
            .page =
            \\<div t=c style="columns:2;column-gap:10px;column-fill:auto;height:60px;width:320px"><div style="height:50px"></div><fieldset t=f style="border:0;padding:0;margin:0;min-width:0;height:130px"><legend t=l style="padding:0;height:20px">AA</legend><div t=d style="height:20px"></div></fieldset></div>
            ,
            .browser = "c=0,0,320,60 | f=165,0,155,60 + 330,0,155,60 + 495,0,155,10 | l=165,0,20,20 | d=165,20,155,20",
        },
        .{
            .what = "as high as what is in it",
            .page =
            \\<div t=c style="columns:2;column-gap:10px;column-fill:auto;height:60px;width:320px"><div style="height:25px"></div><fieldset t=f style="border:0;padding:0;margin:0;min-width:0;"><legend t=l style="padding:0;height:20px">AA</legend><div t=d style="height:100px"></div></fieldset></div>
            ,
            .browser = "c=0,0,320,60 | f=0,25,155,35 + 165,0,155,60 + 330,0,155,25 | l=0,25,20,20 | d=0,45,155,15 + 165,0,155,60 + 330,0,155,25",
        },
    });
}

test "columns are no higher than the ratio of their container makes that, and go on to the side (CSS Sizing 4 4.3, CSS Multicol 1 8.2; GitHub #1372)" {
    // The three browsers, but for the last page: Firefox 162 has the container as high as the thing in it, 50. (Chrome 160 and Safari 27.3 as here.)
    try test_page.expectPieces(&.{
        .{
            .what = "as high as its ratio says, which is less than its contents balanced",
            .page =
            \\<div t=c style="width:120px;aspect-ratio:2;columns:3;column-gap:10px">XX<br>XX<br>XX<br>XX<br>XX<br>XX<br>XX<br>XX<br>XX<br>XX</div>
            ,
            .browser = "c=0,0,120,60",
        },
        .{
            .what = "and no higher than 40",
            .page =
            \\<div t=c style="width:120px;aspect-ratio:2;max-height:40px;columns:3;column-gap:10px">XX<br>XX<br>XX<br>XX<br>XX<br>XX<br>XX<br>XX<br>XX<br>XX</div>
            ,
            .browser = "c=0,0,120,40",
        },
        .{
            .what = "and no lower than 50",
            .page =
            \\<div t=c style="width:120px;aspect-ratio:2;min-height:50px;columns:3;column-gap:10px">XX<br>XX<br>XX<br>XX<br>XX<br>XX<br>XX<br>XX<br>XX<br>XX</div>
            ,
            .browser = "c=0,0,120,60",
        },
        .{
            .what = "filled one after the other",
            .page =
            \\<div t=c style="width:120px;aspect-ratio:4;column-fill:auto;columns:3;column-gap:10px">XX<br>XX<br>XX<br>XX<br>XX<br>XX<br>XX<br>XX<br>XX<br>XX</div>
            ,
            .browser = "c=0,0,120,30",
        },
        .{
            .what = "higher than it takes, filled",
            .page =
            \\<div t=c style="width:120px;aspect-ratio:1;column-fill:auto;columns:3;column-gap:10px">XX<br>XX<br>XX<br>XX<br>XX<br>XX<br>XX<br>XX<br>XX<br>XX</div>
            ,
            .browser = "c=0,0,120,120",
        },
        .{
            .what = "higher than it takes, balanced",
            .page =
            \\<div t=c style="width:120px;aspect-ratio:1;columns:3;column-gap:10px">XX<br>XX<br>XX<br>XX<br>XX<br>XX<br>XX<br>XX<br>XX<br>XX</div>
            ,
            .browser = "c=0,0,120,120",
        },
        .{
            .what = "a thing in it that is higher",
            .page =
            \\<div t=c style="width:120px;aspect-ratio:4;columns:3;column-gap:10px"><div t=a style="height:50px;contain:size"></div><div t=b style="height:20px"></div></div>
            ,
            .browser = "c=0,0,120,30 | a=0,0,33.328,50 | b=43.328,0,33.328,20",
        },
    });
}

test "a list item with columns has no line for its marker, whatever is in it that is out of the flow (GitHub #1372)" {
    // The three browsers.
    try test_page.expectPieces(&.{
        .{
            .what = "a list item with a positioned block alone",
            .page =
            \\<div t=i style="display:list-item;margin-left:40px;columns:2"><div t=p style="position:absolute;width:20px;height:10px"></div></div>
            ,
            .browser = "i=40,0,360,0 | p=40,0,20,10",
        },
        .{
            .what = "a list item with a positioned picture alone",
            .page =
            \\<div t=i style="display:list-item;margin-left:40px;columns:2"><canvas t=p width=20 height=10 style="position:absolute"></canvas></div>
            ,
            .browser = "i=40,0,360,0 | p=40,0,20,10",
        },
        .{
            .what = "a list item with nothing",
            .page =
            \\<div t=i style="display:list-item;margin-left:40px;columns:2"></div>
            ,
            .browser = "i=40,0,360,0",
        },
    });
}

test "what holds a float ends below it in columns, also where the float sticks out of a box that no column parts (CSS 2 10.6.7; GitHub #1372)" {
    // Chrome 160. Firefox 162 and Safari 27.3 have the end below the float too, but part the two lines above it, for they know no `orphans` and `widows` here.
    try test_page.expectPieces(&.{
        .{
            .what = "a flex item that ends with a float in a box of no height that no column parts",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;column-fill:auto;height:30px;width:200px"><div style="height:13px"></div><div t=f style="display:flex"><div t=e></div><div t=i><p t=p style="margin:0">XX<br>XX</p><div t=d style="contain:size"><div t=g style="float:left;width:5px;height:10px"></div></div></div></div></div>
            ,
            .browser = "c=0,0,200,30 | f=70,0,60,30 | e=70,0,0,30 | i=70,0,20,30 | p=70,0,20,20 | d=70,20,20,0 | g=70,20,5,10",
        },
        .{
            .what = "an item of a grid",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;column-fill:auto;height:30px;width:200px"><div style="height:13px"></div><div t=f style="display:grid;grid-template-columns:20px 30px"><div t=e></div><div t=i><p t=p style="margin:0">XX<br>XX</p><div t=d style="contain:size"><div t=g style="float:left;width:5px;height:10px"></div></div></div></div></div>
            ,
            .browser = "c=0,0,200,30 | f=70,0,60,30 | e=70,0,20,30 | i=90,0,30,30 | p=90,0,30,20 | d=90,20,30,0 | g=90,20,5,10",
        },
        .{
            .what = "a block with a formatting context",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;column-fill:auto;height:30px;width:200px"><div style="height:13px"></div><div t=f style=""><div t=e></div><div t=i style="display:flow-root"><p t=p style="margin:0">XX<br>XX</p><div t=d style="contain:size"><div t=g style="float:left;width:5px;height:10px"></div></div></div></div></div>
            ,
            .browser = "c=0,0,200,30 | f=0,13,60,17 + 70,0,60,30 | e=0,13,60,0 | i=70,0,60,30 | p=70,0,60,20 | d=70,20,60,0 | g=70,20,5,10",
        },
        .{
            .what = "balanced",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:200px"><div t=i style="display:flow-root"><p t=p style="margin:0">XX<br>XX<br>XX<br>XX</p><div t=d style="contain:size"><div t=g style="float:left;width:5px;height:10px"></div></div></div></div>
            ,
            .browser = "c=0,0,200,20 | i=0,0,60,20 + 70,0,60,30 | p=0,0,60,20 + 70,0,60,20 | d=70,20,60,0 | g=70,20,5,10",
        },
        .{
            .what = "with a frame and a height",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;column-fill:auto;height:30px;width:200px"><div style="height:13px"></div><div t=f style=""><div t=e></div><div t=i style="display:flow-root"><p t=p style="margin:0">XX<br>XX</p><div t=d style="contain:size;padding:1px;height:3px"><div t=g style="float:left;width:5px;height:10px"></div></div></div></div></div>
            ,
            .browser = "c=0,0,200,30 | f=0,13,60,17 + 70,0,60,31 | e=0,13,60,0 | i=70,0,60,31 | p=70,0,60,20 | d=70,20,60,5 | g=71,21,5,10",
        },
        .{
            .what = "one box further in",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;column-fill:auto;height:30px;width:200px"><div style="height:13px"></div><div t=f style=""><div t=e></div><div t=i style="display:flow-root"><p t=p style="margin:0">XX<br>XX</p><div t=d style="contain:size"><div><div t=g style="float:left;width:5px;height:10px"></div></div></div></div></div></div>
            ,
            .browser = "c=0,0,200,30 | f=0,13,60,17 + 70,0,60,30 | e=0,13,60,0 | i=70,0,60,30 | p=70,0,60,20 | d=70,20,60,0 | g=70,20,5,10",
        },
    });
}

test "a container of columns is never less than 0 high, however far up a box across them goes (CSS Multicol 1 6.1; GitHub #1372)" {
    // Chrome 160, and Safari 27.3 but for a piece without a height more on the page with a block of 4 above. Firefox 162 begins the row below the box at the top of the container, not at the end of
    // that box: it is 2 and 10 high with the blocks of 4 and 20 below, and 2 with the one above. All else is as here.
    try test_page.expectPieces(&.{
        .{
            .what = "a box across with nothing in it, 5 up",
            .page =
            \\<div style="line-height:20px;width:320px"><div t=c style="columns:2;column-gap:10px"><div t=a style="margin-top:-5px;column-span:all"></div></div></div>
            ,
            .browser = "c=0,0,320,0 | a=0,-5,320,0",
        },
        .{
            .what = "3 high, 5 up",
            .page =
            \\<div style="line-height:20px;width:320px"><div t=c style="columns:2;column-gap:10px"><div t=a style="margin-top:-5px;column-span:all;height:3px"></div></div></div>
            ,
            .browser = "c=0,0,320,0 | a=0,-5,320,3",
        },
        .{
            .what = "8 high, 5 up",
            .page =
            \\<div style="line-height:20px;width:320px"><div t=c style="columns:2;column-gap:10px"><div t=a style="margin-top:-5px;column-span:all;height:8px"></div></div></div>
            ,
            .browser = "c=0,0,320,3 | a=0,-5,320,8",
        },
        .{
            .what = "and a block of 4 below",
            .page =
            \\<div style="line-height:20px;width:320px"><div t=c style="columns:2;column-gap:10px"><div t=a style="margin-top:-5px;column-span:all"></div><p t=p style="margin:0;height:4px"></p></div></div>
            ,
            .browser = "c=0,0,320,0 | a=0,-5,320,0 | p=0,-5,155,2 + 165,-5,155,2",
        },
        .{
            .what = "and a block of 20 below",
            .page =
            \\<div style="line-height:20px;width:320px"><div t=c style="columns:2;column-gap:10px"><div t=a style="margin-top:-5px;column-span:all"></div><p t=p style="margin:0;height:20px"></p></div></div>
            ,
            .browser = "c=0,0,320,5 | a=0,-5,320,0 | p=0,-5,155,10 + 165,-5,155,10",
        },
        .{
            .what = "behind a block of 4",
            .page =
            \\<div style="line-height:20px;width:320px"><div t=c style="columns:2;column-gap:10px"><p t=p style="margin:0;height:4px"></p><div t=a style="margin-top:-5px;column-span:all"></div></div></div>
            ,
            .browser = "c=0,0,320,0 | p=0,0,155,2 + 165,0,155,2 | a=0,-3,320,0",
        },
        .{
            .what = "5 less below it",
            .page =
            \\<div style="line-height:20px;width:320px"><div t=c style="columns:2;column-gap:10px"><div t=a style="margin-bottom:-5px;column-span:all"></div></div></div>
            ,
            .browser = "c=0,0,320,0 | a=0,0,320,0",
        },
        .{
            .what = "the container has a border",
            .page =
            \\<div style="line-height:20px;width:320px"><div t=c style="columns:2;column-gap:10px;border:1px solid"><div t=a style="margin-top:-5px;column-span:all"></div></div></div>
            ,
            .browser = "c=0,0,320,2 | a=1,-4,318,0",
        },
        .{
            .what = "with a block below the container",
            .page =
            \\<div style="line-height:20px;width:320px"><div style="border:1px solid"><div t=c style="columns:2;column-gap:10px"><div t=a style="margin-top:-5px;column-span:all"></div></div><p t=p style="margin:0;height:4px"></p></div></div>
            ,
            .browser = "c=1,1,318,0 | a=1,-4,318,0 | p=1,1,318,4",
        },
        .{
            .what = "two of them",
            .page =
            \\<div style="line-height:20px;width:320px"><div t=c style="columns:2;column-gap:10px"><div t=a style="margin-top:-5px;column-span:all"></div><div t=b style="margin-top:-5px;column-span:all"></div></div></div>
            ,
            .browser = "c=0,0,320,0 | a=0,-5,320,0 | b=0,-10,320,0",
        },
        .{
            .what = "min-height 3",
            .page =
            \\<div style="line-height:20px;width:320px"><div t=c style="columns:2;column-gap:10px;min-height:3px"><div t=a style="margin-top:-5px;column-span:all"></div></div></div>
            ,
            .browser = "c=0,0,320,3 | a=0,-5,320,0",
        },
    });
}

test "a container that goes on in a hundred columns of another one is not filled again for each of them (GitHub #1372)" {
    // Of 9 pages of a container that goes on in many low columns of another one the three browsers are alike on none; Chrome and Firefox on 2.
    const work = try workOf(
        \\<div t=c style="columns:2;column-gap:0;column-fill:auto;width:200px;height:1px"><div style="columns:2;column-gap:0"><div style="columns:2;column-gap:0;height:100px"><div style="height:100px"></div></div></div></div>
    );
    testing.expect(work < 1_000) catch |err| {
        std.debug.print("looked at {d} things\n", .{work});
        return err;
    };
    // (Things that are higher than the columns are in fewer of them than their height says.) Chrome's:
    try test_page.expectPieces(&.{
        .{
            .what = "five lines of 30 in columns of 10",
            .page =
            \\<div t=c style="columns:2;column-gap:0;column-fill:auto;width:200px;height:10px"><div t=i style="columns:2;column-gap:0"><div t=a style="font-size:30px;line-height:30px;width:30px">X</div><div t=b style="font-size:30px;line-height:30px;width:30px">X</div><div t=d style="font-size:30px;line-height:30px;width:30px">X</div><div t=e style="font-size:30px;line-height:30px;width:30px">X</div><div t=f style="font-size:30px;line-height:30px;width:30px">X</div></div></div>
            ,
            .browser = "c=0,0,200,10 | i=0,0,100,10 + 100,0,100,10 + 200,0,100,10 | a=0,0,30,30 | b=50,0,30,30 | d=100,0,30,30 | e=150,0,30,30 | f=200,0,30,30",
        },
        .{
            .what = "five things of 25 that are not parted in columns of 10",
            .page =
            \\<div t=c style="columns:2;column-gap:0;column-fill:auto;width:200px;height:10px"><div t=i style="columns:2;column-gap:0"><div t=a style="height:25px;contain:size"></div><div t=b style="height:25px;contain:size"></div><div t=d style="height:25px;contain:size"></div><div t=e style="height:25px;contain:size"></div><div t=f style="height:25px;contain:size"></div></div></div>
            ,
            .browser = "c=0,0,200,10 | i=0,0,100,10 + 100,0,100,10 + 200,0,100,10 | a=0,0,50,25 | b=50,0,50,25 | d=100,0,50,25 | e=150,0,50,25 | f=200,0,50,25",
        },
        .{
            .what = "62 of a container in one in one, in columns of 5",
            .page =
            \\<div t=c style="columns:2;column-gap:0;column-fill:auto;width:400px;height:5px"><div t=i style="columns:2;column-gap:0"><div t=j style="columns:2;column-gap:0"><div t=a style="height:62px;"></div></div></div></div>
            ,
            .browser = "c=0,0,400,5 | i=0,0,200,5 + 200,0,200,5 + 400,0,200,5 + 600,0,200,0.5 | j=0,0,100,5 + 100,0,100,5 + 200,0,100,5 + 300,0,100,5 + 400,0,100,5 + 500,0,100,5 + 600,0,100,1 | a=0,0,50,5 + 50,0,50,5 + 100,0,50,5 + 150,0,50,5 + 200,0,50,5 + 250,0,50,5 + 300,0,50,5 + 350,0,50,5 + 400,0,50,5 + 450,0,50,5 + 500,0,50,5 + 550,0,50,5 + 600,0,50,1 + 650,0,50,1",
        },
        .{
            .what = "a block of 30 and five lines of 20 of one in one in one, in columns of 5",
            .page =
            \\<div t=c style="columns:2;column-gap:0;column-fill:auto;width:400px;height:5px"><div t=i style="columns:2;column-gap:0"><div t=j style="columns:2;column-gap:0"><div t=a style="height:30px;"></div><div t=b style="font-size:20px;line-height:20px;width:20px">X</div><div t=d style="font-size:20px;line-height:20px;width:20px">X</div><div t=e style="font-size:20px;line-height:20px;width:20px">X</div><div t=f style="font-size:20px;line-height:20px;width:20px">X</div><div t=g style="font-size:20px;line-height:20px;width:20px">X</div></div></div></div>
            ,
            .browser = "c=0,0,400,5 | i=0,0,200,5 + 200,0,200,5 + 400,0,200,5 | j=0,0,100,5 + 100,0,100,5 + 200,0,100,5 + 300,0,100,5 + 400,0,100,5 + 500,0,100,5 | a=0,0,50,5 + 50,0,50,5 + 100,0,50,5 + 150,0,50,5 + 200,0,50,5 + 250,0,50,5 | b=300,0,20,20 | d=350,0,20,20 | e=400,0,20,20 | f=450,0,20,20 | g=500,0,20,20",
        },
        .{
            .what = "seven things with a break behind each",
            .page =
            \\<div t=c style="columns:2;column-gap:0;column-fill:auto;width:200px;height:10px"><div t=i style="columns:2;column-gap:0"><div t=a style="height:4px;break-after:column"></div><div t=b style="height:4px;break-after:column"></div><div t=d style="height:4px;break-after:column"></div><div t=e style="height:4px;break-after:column"></div><div t=f style="height:4px;break-after:column"></div><div t=g style="height:4px;break-after:column"></div><div t=h style="height:4px;break-after:column"></div></div></div>
            ,
            .browser = "c=0,0,200,10 | i=0,0,100,10 + 100,0,100,10 + 200,0,100,10 + 300,0,100,2 | a=0,0,50,4 | b=50,0,50,4 | d=100,0,50,4 | e=150,0,50,4 | f=200,0,50,4 | g=250,0,50,4 | h=300,0,50,2 + 350,0,50,2",
        },
    });
}

test "a thing that sticks out of a column is so much of the height of what it is in (CSS Fragmentation 3 4.4)" {
    // Of 19 pages the three are alike on 1; Chrome and Firefox on 3 more, Firefox and Safari on 3.
    try test_page.expectPieces(&.{
        .{
            .what = "no height, lines",
            .in = "",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:0"><p t=a style="margin:0">A<br>B<br>C<br>D</p></div>
            ,
            .browser = "c=0,0,320,0 | a=0,0,100,10 + 110,0,100,10 + 220,0,100,10 + 330,0,100,10",
        },
        .{
            .what = "no height, a height",
            .in = "",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:0"><p t=a style="margin:0;height:20px"></p><p t=b style="margin:0;height:5px"></p></div>
            ,
            .browser = "c=0,0,320,0 | a=0,0,100,1 + 110,0,100,1 + 220,0,100,1 + 330,0,100,1 + 440,0,100,1 + 550,0,100,1 + 660,0,100,1 + 770,0,100,1 + 880,0,100,1 + 990,0,100,1 + 1100,0,100,1 + 1210,0,100,1 + 1320,0,100,1 + 1430,0,100,1 + 1540,0,100,1 + 1650,0,100,1 + 1760,0,100,1 + 1870,0,100,1 + 1980,0,100,1 + 2090,0,100,1 | b=2200,0,100,1 + 2310,0,100,1 + 2420,0,100,1 + 2530,0,100,1 + 2640,0,100,1",
        },
        .{
            .what = "no height, a padding",
            .in = "",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:0"><p t=a style="margin:0;padding:7px">A<br>B</p></div>
            ,
            .browser = "c=0,0,320,0 | a=0,0,100,7 + 110,0,100,10 + 220,0,100,10 + 330,0,100,7",
        },
        .{
            .what = "no height, a padding and a height",
            .in = "",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:0"><p t=a style="margin:0;padding:7px;height:20px">A<br>B</p></div>
            ,
            .browser = "c=0,0,320,0 | a=0,0,100,7 + 110,0,100,10 + 220,0,100,10 + 330,0,100,7",
        },
        .{
            .what = "no height, items",
            .in = "",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:0"><div t=a style="display:flex"><p t=b style="margin:0">A<br>B</p></div></div>
            ,
            .browser = "c=0,0,320,0 | a=0,0,100,10 + 110,0,100,10 | b=0,0,10,10 + 110,0,10,10",
        },
        .{
            .what = "no height, items with a padding",
            .in = "",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:0"><div t=a style="display:flex"><p t=b style="margin:0;padding:7px">A<br>B</p></div></div>
            ,
            .browser = "c=0,0,320,0 | a=0,0,100,7 + 110,0,100,10 + 220,0,100,10 + 330,0,100,7 | b=0,0,24,7 + 110,0,24,10 + 220,0,24,10 + 330,0,24,7",
        },
        .{
            .what = "the same in the middle",
            .in = "",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:0"><div t=a style="display:flex;align-items:center"><p t=b style="margin:0;padding:7px">A<br>B</p></div></div>
            ,
            .browser = "c=0,0,320,0 | a=0,0,100,7 + 110,0,100,10 + 220,0,100,10 + 330,0,100,7 | b=0,0,24,7 + 110,0,24,10 + 220,0,24,10 + 330,0,24,7",
        },
        .{
            .what = "a row in a row",
            .in = "",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:0"><div t=a style="display:flex;align-items:center"><div t=b style="display:flex;padding:7px"><p t=d style="margin:0">A<br>B</p></div></div></div>
            ,
            .browser = "c=0,0,320,0 | a=0,0,100,7 + 110,0,100,10 + 220,0,100,10 + 330,0,100,7 | b=0,0,24,7 + 110,0,24,10 + 220,0,24,10 + 330,0,24,7 | d=117,0,10,10 + 227,0,10,10",
        },
        .{
            .what = "the same, one line",
            .in = "",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:0"><div t=a style="display:flex;align-items:center"><div t=b style="display:flex;padding:7px"><p t=d style="margin:0">A</p></div></div></div>
            ,
            .browser = "c=0,0,320,0 | a=0,0,100,7 + 110,0,100,10 + 220,0,100,7 | b=0,0,24,7 + 110,0,24,10 + 220,0,24,7 | d=117,0,10,10",
        },
        .{
            .what = "a menu",
            .in = "",
            .page =
            \\<div t=c style="columns:5;column-gap:14px;width:0;height:0;padding:5px 0;overflow:hidden;font-size:10px;line-height:20px"><div t=a style="display:flex;align-items:center;position:relative"><div t=b style="display:flex;padding:7px 14px;flex-grow:1"><p t=d style="margin:0">AAA BBB</p></div></div><div t=e style="display:flex;align-items:center;position:relative"><div t=f style="display:flex;padding:7px 14px;flex-grow:1"><p t=g style="margin:0">AAA</p></div></div></div>
            ,
            .browser = "c=0,0,0,10 | a=0,5,0,7 + 14,5,0,20 + 28,5,0,20 + 42,5,0,7 | b=0,5,58,7 + 14,5,58,20 + 28,5,58,20 + 42,5,58,7 | d=28,5,30,20 + 42,5,30,20 | e=56,5,0,7 + 70,5,0,20 + 84,5,0,7 | f=56,5,58,7 + 70,5,58,20 + 84,5,58,7 | g=84,5,30,20",
        },
        .{
            .what = "a menu that is a pixel high",
            .in = "",
            .page =
            \\<div t=c style="columns:5;column-gap:14px;width:0;height:1px;padding:5px 0;overflow:hidden;font-size:10px;line-height:20px"><div t=a style="display:flex;align-items:center;position:relative"><div t=b style="display:flex;padding:7px 14px;flex-grow:1"><p t=d style="margin:0">AAA BBB</p></div></div></div>
            ,
            .browser = "c=0,0,0,11 | a=0,5,0,7 + 14,5,0,20 + 28,5,0,20 + 42,5,0,7 | b=0,5,58,7 + 14,5,58,20 + 28,5,58,20 + 42,5,58,7 | d=28,5,30,20 + 42,5,30,20",
        },
        .{
            .what = "a border",
            .in = "",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:0"><p t=a style="margin:0;border:7px solid"></p></div>
            ,
            .browser = "c=0,0,320,0 | a=0,0,100,7 + 110,0,100,7",
        },
        .{
            .what = "a menu that is ten pixels high",
            .in = "",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:10px;column-fill:auto"><div t=a style="display:flex;align-items:center"><div t=b style="display:flex;padding:7px"><p t=d style="margin:0;line-height:20px">A<br>B</p></div></div></div>
            ,
            .browser = "c=0,0,320,10 | a=0,0,100,10 + 110,0,100,20 + 220,0,100,20 + 330,0,100,7 | b=0,0,24,10 + 110,0,24,20 + 220,0,24,20 + 330,0,24,7 | d=7,7,10,3 + 117,0,10,20 + 227,0,10,20",
        },
        .{
            .what = "items with a height, in columns that are lower than a line",
            .in = "",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:10px;column-fill:auto"><div t=a style="display:flex;align-items:center"><div t=b style="padding:7px"><p t=d style="margin:0;line-height:20px">A<br>B</p></div></div></div>
            ,
            .browser = "c=0,0,320,10 | a=0,0,100,10 + 110,0,100,20 + 220,0,100,20 + 330,0,100,7 | b=0,0,24,10 + 110,0,24,20 + 220,0,24,20 + 330,0,24,7 | d=7,7,10,3 + 117,0,10,20 + 227,0,10,20",
        },
        .{
            .what = "lines that stick out, and one more column of the height",
            .in = "",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:6px;column-fill:auto"><div t=a style="min-height:35px">A<br>B</div><div t=b style="height:4px"></div></div>
            ,
            .browser = "c=0,0,320,6 | a=0,0,100,10 + 110,0,100,10 + 220,0,100,6 + 330,0,100,6 + 440,0,100,3 | b=440,3,100,3 + 550,0,100,1",
        },
        .{
            .what = "... in a box that says how high it is",
            .in = "",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:6px;column-fill:auto"><div t=a style="height:35px">A<br>B</div><div t=b style="height:4px"></div></div>
            ,
            .browser = "c=0,0,320,6 | a=0,0,100,10 + 110,0,100,10 + 220,0,100,6 + 330,0,100,6 + 440,0,100,3 | b=440,3,100,3 + 550,0,100,1",
        },
        .{
            .what = "... in two of them",
            .in = "",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:6px;column-fill:auto"><div t=a style="min-height:35px"><div t=d style="min-height:24px">A<br>B</div>C</div><div t=b style="height:4px"></div></div>
            ,
            .browser = "c=0,0,320,6 | a=0,0,100,10 + 110,0,100,10 + 220,0,100,6 + 330,0,100,10 | d=0,0,100,10 + 110,0,100,10 + 220,0,100,4 | b=440,0,100,4",
        },
        .{
            .what = "a box with a heading across, and lines that stick out",
            .in = "",
            .page =
            \\<div t=c style="columns:2;column-gap:10px;width:210px;height:6px"><div t=a style="height:60px">A<br>B<h2 t=h style="column-span:all;margin:0;height:5px"></h2>C</div></div>
            ,
            .browser = "c=0,0,210,6 | a=0,0,100,10 + 110,0,100,10 + 0,11,100,10 + 110,11,100,1 + 220,11,100,1 + 330,11,100,1 + 440,11,100,1 + 550,11,100,1 + 660,11,100,1 + 770,11,100,1 + 880,11,100,1 + 990,11,100,1 + 1100,11,100,1 + 1210,11,100,1 + 1320,11,100,1 + 1430,11,100,1 + 1540,11,100,1 + 1650,11,100,1 + 1760,11,100,1 + 1870,11,100,1 + 1980,11,100,1 + 2090,11,100,1 + 2200,11,100,1 + 2310,11,100,1 + 2420,11,100,1 + 2530,11,100,1 + 2640,11,100,1 + 2750,11,100,1 + 2860,11,100,1 + 2970,11,100,1 + 3080,11,100,1 + 3190,11,100,1 + 3300,11,100,1 | h=0,6,210,5",
        },
        .{
            .what = "a grid",
            .in = "",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:6px;column-fill:auto"><div t=a style="display:grid"><p t=d style="margin:0">A<br>B</p><p t=e style="margin:0">C</p></div><div t=b style="height:4px"></div></div>
            ,
            .browser = "c=0,0,320,6 | a=0,0,100,10 + 110,0,100,10 + 220,0,100,10 | d=0,0,100,10 + 110,0,100,10 | e=220,0,100,10 | b=330,0,100,4",
        },
    });
}

test "containers in one another: what has no room in the first column of the inner one, and pages of all kinds (CSS Fragmentation 3 2.2)" {
    // Of 40 pages the three are alike on 4; Chrome and Firefox on 19 more.
    try test_page.expectPieces(&.{
        .{
            .what = "one box that is not to be parted, in two containers",
            .in = "",
            .page =
            \\<div t=o style="columns:2;column-gap:0;width:200px"><div t=n style="columns:2;column-gap:0;border-top:3px solid"><div t=x style="height:97px;overflow:hidden"></div></div></div>
            ,
            .browser = "o=0,0,200,100 | n=0,0,100,100 | x=0,3,50,97",
        },
        .{
            .what = "the same with no border",
            .in = "",
            .page =
            \\<div t=o style="columns:2;column-gap:0;width:200px"><div t=n style="columns:2;column-gap:0"><div t=x style="height:97px;overflow:hidden"></div></div></div>
            ,
            .browser = "o=0,0,200,97 | n=0,0,100,97 | x=0,0,50,97",
        },
        .{
            .what = "the same below something",
            .in = "",
            .page =
            \\<div t=o style="columns:2;column-gap:0;width:200px"><div t=a style="height:20px"></div><div t=n style="columns:2;column-gap:0;border-top:3px solid"><div t=x style="height:97px;overflow:hidden"></div></div></div>
            ,
            .browser = "o=0,0,200,100 | a=0,0,100,20 | n=100,0,100,100 | x=100,3,50,97",
        },
        .{
            .what = "a line that is high",
            .in = "",
            .page =
            \\<div t=o style="columns:2;column-gap:0;width:200px"><div t=n style="columns:2;column-gap:0;border-top:3px solid;line-height:97px">A</div></div>
            ,
            .browser = "o=0,0,200,100 | n=0,0,100,100",
        },
        .{
            .what = "a container in another one, 0",
            .in = "",
            .page =
            \\<div t=o style="width:200px;columns:2;column-gap:0;"><div t=n style="columns:2;column-gap:10px;column-fill:auto;border-bottom:3px solid;"><div t=a style="">A<br>A<br>A<br>A<br>A<br>A<br>A<br>A<br>A</div><div t=b style="height:12px;border-top:3px solid;"></div><div t=d style="height:37px;overflow:hidden;"></div><div t=e style="height:27px;overflow:hidden;border-top:7px solid;"></div><div t=f style="height:12px;"></div></div><div t=g style="height:97px;overflow:hidden;margin-bottom:15px;"></div><div t=h style="orphans:3;">A<br>A<br>A<br>A<br>A<br>A<br>A<br>A<br>A</div></div><div t=Y style="height:1px"></div>
            ,
            .browser = "o=0,0,200,202 | n=0,0,100,191 | a=0,0,45,90 | b=0,90,45,15 | d=0,105,45,37 | e=0,142,45,34 | f=0,176,45,12 | g=100,0,100,97 | h=100,112,100,90 | Y=0,202,400,1",
        },
        .{
            .what = "a container in another one, 16",
            .in = "",
            .page =
            \\<div t=o style="width:330px;columns:2;column-gap:0;column-fill:auto;"><div t=a style="height:55px;break-inside:avoid;"></div><div t=b style="orphans:3;">A<br>A<br>A</div><div t=n style="columns:2;column-gap:0;column-fill:auto;"><div t=d style="height:55px;break-inside:avoid;border-top:3px solid;"></div><div t=e style="orphans:3;border-bottom:3px solid;">A<br>A<br>A<br>A<br>A<br>A<br>A<br>A<br>A</div><h2 t=H style="column-span:all;margin:0;height:5px"></h2></div><div t=f style="height:5px;padding-top:2px;"></div></div><div t=Y style="height:1px"></div>
            ,
            .browser = "o=0,0,330,185 | a=0,0,165,55 | b=0,55,165,30 | n=0,85,165,93 | d=0,85,82.5,58 | e=0,143,82.5,30 + 82.5,85,82.5,63 | H=0,173,165,5 | f=0,178,165,7 | Y=0,185,400,1",
        },
        .{
            .what = "a container in another one, 30",
            .in = "",
            .page =
            \\<div t=o style="width:330px;columns:2;column-gap:10px;column-fill:auto;margin-bottom:8px;"><div t=n style="columns:2;column-gap:0;margin-top:8px;"><div t=a style="">A<br>A<br>A<br>A<br>A<br>A<br>A<br>A<br>A</div></div><div t=b style="height:13px;overflow:hidden;"></div><div t=d style="height:13px;overflow:hidden;"></div></div><div t=Y style="height:1px"></div>
            ,
            .browser = "o=0,0,330,84 | n=0,8,160,50 | a=0,8,80,50 + 80,8,80,40 | b=0,58,160,13 | d=0,71,160,13 | Y=0,92,400,1",
        },
        .{
            .what = "a container in another one, 41",
            .in = "",
            .page =
            \\<div t=o style="width:200px;columns:2;column-gap:10px;"><div t=B style="margin-bottom:15px;"><div t=n style="columns:2;column-gap:0;height:20px;"><div t=a style="line-height:20px;padding-bottom:2px;">A<br>A<br>A<br>A<br>A<br>A</div><div t=b style="height:5px;"></div><div t=d style="break-after:avoid;height:10px"></div></div><div t=e style="height:47px;overflow:hidden;"></div></div></div><div t=Y style="height:1px"></div>
            ,
            .browser = "o=0,0,200,47 | B=0,0,95,47 + 105,0,95,47 | n=0,0,95,20 | a=0,0,47.5,20 + 47.5,0,47.5,20 + 95,0,47.5,20 + 142.5,0,47.5,20 + 190,0,47.5,20 + 237.5,0,47.5,20 + 285,0,47.5,2 | b=285,2,47.5,5 | d=285,7,47.5,10 | e=105,0,95,47 | Y=0,47,400,1",
        },
        .{
            .what = "a container in another one, 57",
            .in = "",
            .page =
            \\<div t=o style="width:200px;columns:2;column-gap:0;height:150px;column-fill:auto;"><div t=a style="height:27px;overflow:hidden;margin-bottom:8px;"></div><div t=n style="columns:3;column-gap:10px;"><div t=b style="height:27px;overflow:hidden;"></div><div t=d style="height:97px;overflow:hidden;"></div><div t=e style="widows:1;orphans:1;border-top:3px solid;padding-bottom:2px;">A</div></div></div><div t=Y style="height:1px"></div>
            ,
            .browser = "o=0,0,200,150 | a=0,0,100,27 | n=0,35,100,97 | b=0,35,26.656,27 | d=36.672,35,26.656,97 | e=73.328,35,26.656,15 | Y=0,150,400,1",
        },
        .{
            .what = "a container in another one, 72",
            .in = "",
            .page =
            \\<div t=o style="width:200px;columns:2;column-gap:0;"><div t=a style="orphans:3;">A<br>A<br>A<br>A</div><div t=b style="height:13px;overflow:hidden;margin-bottom:15px;"></div><div t=B style=""><div t=n style="columns:2;column-gap:0;height:20px;"><div t=d style="height:12px;"></div><div t=e style="height:97px;overflow:hidden;"></div></div></div><div t=f style="height:13px;overflow:hidden;"></div><div t=g style="break-after:avoid;height:40px"></div></div><div t=Y style="height:1px"></div>
            ,
            .browser = "o=0,0,200,97 | a=0,0,100,40 | b=0,40,100,13 | B=0,68,100,20 | n=0,68,100,20 | d=0,68,50,12 | e=50,68,50,97 | f=100,0,100,13 | g=100,13,100,40 | Y=0,97,400,1",
        },
        .{
            .what = "a container in another one, 89",
            .in = "",
            .page =
            \\<div t=o style="width:330px;columns:2;column-gap:0;height:40px;border-bottom:7px solid;"><div t=B style="padding-top:5px;"><div t=n style="columns:2;column-gap:10px;column-fill:auto;border-bottom:1px solid;padding-bottom:9px;"><div t=a style="height:13px;overflow:hidden;"></div><div t=b style="orphans:3;border-top:3px solid;padding-bottom:2px;margin-top:8px;">A<br>A</div><div t=d style="height:37px;overflow:hidden;border-top:1px solid;"></div><div t=e style="height:30px;border-bottom:7px solid;"></div><h2 t=H style="column-span:all;margin:0;height:20px"></h2></div></div><div t=f style="line-height:20px;padding-top:5px;">A<br>A</div></div><div t=Y style="height:1px"></div>
            ,
            .browser = "o=0,0,330,47 | B=0,0,165,40 + 165,0,165,40 + 330,0,165,28 | n=0,5,165,35 + 165,0,165,40 + 330,0,165,28 | a=0,5,77.5,13 | b=87.5,5,77.5,25 | d=165,0,77.5,38 | e=252.5,0,77.5,37 | H=165,38,165,2 + 330,0,165,18 | f=495,0,165,40 + 660,0,165,20 | Y=0,47,400,1",
        },
        .{
            .what = "a container in another one, 105",
            .in = "",
            .page =
            \\<div t=o style="width:330px;columns:2;column-gap:0;height:60px;"><div t=a style="line-height:20px;">A<br>A</div><div t=b style="line-height:20px;border-bottom:1px solid;">A<br>A<br>A<br>A<br>A<br>A<br>A<br>A<br>A</div><div t=B style="border-bottom:1px solid;"><div t=n style="columns:2;column-gap:0;height:45px;column-fill:auto;padding-bottom:9px;margin-bottom:8px;"><div t=d style="break-after:avoid;height:40px"></div><div t=e style="height:80px;border-top:1px solid;"></div><div t=f style="height:12px;"></div><div t=g style="height:80px;border-bottom:7px solid;margin-top:4px;"></div><div t=h style="break-before:column;height:10px"></div></div></div><div t=i style="height:37px;overflow:hidden;"></div></div><div t=Y style="height:1px"></div>
            ,
            .browser = "o=0,0,330,60 | a=0,0,165,40 | b=165,0,165,60 + 330,0,165,60 + 495,0,165,60 + 660,0,165,21 | B=660,21,165,39 + 825,0,165,24 | n=660,21,165,39 + 825,0,165,15 | d=660,21,82.5,39 + 742.5,21,82.5,1 | e=742.5,22,82.5,38 + 825,0,82.5,6 + 907.5,0,82.5,6 + 990,0,82.5,6 + 1072.5,0,82.5,6 + 1155,0,82.5,6 + 1237.5,0,82.5,6 + 1320,0,82.5,6 + 1402.5,0,82.5,1 | f=1402.5,1,82.5,5 + 1485,0,82.5,6 + 1567.5,0,82.5,1 | g=1567.5,5,82.5,1 + 1650,0,82.5,6 + 1732.5,0,82.5,6 + 1815,0,82.5,6 + 1897.5,0,82.5,6 + 1980,0,82.5,6 + 2062.5,0,82.5,6 + 2145,0,82.5,6 + 2227.5,0,82.5,6 + 2310,0,82.5,6 + 2392.5,0,82.5,6 + 2475,0,82.5,6 + 2557.5,0,82.5,6 + 2640,0,82.5,6 + 2722.5,0,82.5,1 + 2805,0,82.5,7 | h=2887.5,0,82.5,6 + 2970,0,82.5,4 | i=990,0,165,37 | Y=0,60,400,1",
        },
        .{
            .what = "a container in another one, 119",
            .in = "",
            .page =
            \\<div t=o style="width:200px;columns:2;column-gap:10px;padding-bottom:2px;"><div t=n style="columns:2;column-gap:0;"><div t=a style="height:55px;"></div><div t=b style="orphans:3;margin-bottom:8px;">A</div></div><div t=d style="height:97px;overflow:hidden;padding-top:5px;margin-bottom:15px;"></div><div t=e style="break-before:avoid;height:25px"></div></div><div t=Y style="height:1px"></div>
            ,
            .browser = "o=0,0,200,144 | n=0,0,95,36.5 | a=0,0,47.5,36.5 + 47.5,0,47.5,18.5 | b=47.5,18.5,47.5,10 | d=105,0,95,102 | e=105,117,95,25 | Y=0,144,400,1",
        },
        .{
            .what = "a container in another one, 135",
            .in = "",
            .page =
            \\<div t=o style="width:330px;columns:2;column-gap:0;height:60px;"><div t=B style="border-bottom:7px solid;padding-top:2px;margin-bottom:15px;"><div t=n style="columns:2;column-gap:0;"><div t=a style="height:130px;border-top:3px solid;"></div></div><div t=b style="">A<br>A<br>A<br>A<br>A<br>A<br>A<br>A<br>A</div></div></div><div t=Y style="height:1px"></div>
            ,
            .browser = "o=0,0,330,60 | B=0,0,165,60 + 165,0,165,60 + 330,0,165,47 | n=0,2,165,58 + 165,0,165,8.5 | a=0,2,82.5,58 + 82.5,2,82.5,58 + 165,0,82.5,8.5 + 247.5,0,82.5,8.5 | b=165,8.5,165,51.5 + 330,0,165,40 | Y=0,60,400,1",
        },
        .{
            .what = "a container in another one, 148",
            .in = "",
            .page =
            \\<div t=o style="width:330px;columns:2;column-gap:0;"><div t=a style="height:7px;overflow:hidden;border-top:1px solid;"></div><div t=n style="columns:2;column-gap:0;"><div t=b style="height:12px;break-inside:avoid;"></div></div><div t=d style="break-after:avoid;height:25px"></div></div><div t=Y style="height:1px"></div>
            ,
            .browser = "o=0,0,330,22.5 | a=0,0,165,8 | n=0,8,165,12 | b=0,8,82.5,12 | d=0,20,165,2.5 + 165,0,165,22.5 | Y=0,22.5,400,1",
        },
        .{
            .what = "a container in another one, 160",
            .in = "",
            .page =
            \\<div t=o style="width:330px;columns:2;column-gap:10px;"><div t=n style="columns:2;column-gap:10px;border-bottom:7px solid;"><div t=a style="height:47px;overflow:hidden;"></div></div><div t=b style="line-height:20px;">A<br>A<br>A</div><div t=d style="widows:1;orphans:1;">A<br>A<br>A<br>A</div></div><div t=Y style="height:1px"></div>
            ,
            .browser = "o=0,0,330,94 | n=0,0,160,54 | a=0,0,75,47 | b=0,54,160,40 + 170,0,160,20 | d=170,20,160,40 | Y=0,94,400,1",
        },
        .{
            .what = "a container in another one, 176",
            .in = "",
            .page =
            \\<div t=o style="width:330px;columns:2;column-gap:10px;column-fill:auto;"><div t=a style="margin-top:15px;">A<br>A<br>A<br>A<br>A<br>A<br>A<br>A<br>A</div><div t=B style="border-bottom:7px solid;"><div t=n style="columns:2;column-gap:10px;"><div t=b style="break-after:column;height:25px"></div><div t=d style="height:47px;overflow:hidden;padding-top:2px;margin-top:8px;"></div><div t=e style="break-after:avoid;height:40px"></div></div><div t=f style="height:30px;padding-bottom:9px;"></div></div></div><div t=Y style="height:1px"></div>
            ,
            .browser = "o=0,0,330,248 | a=0,15,160,90 | B=0,105,160,143 | n=0,105,160,97 | b=0,105,75,25 | d=85,113,75,49 | e=85,162,75,40 | f=0,202,160,39 | Y=0,248,400,1",
        },
        .{
            .what = "a container in another one, 193",
            .in = "",
            .page =
            \\<div t=o style="width:200px;columns:3;column-gap:10px;height:150px;column-fill:auto;"><div t=n style="columns:2;column-gap:10px;height:90px;column-fill:auto;"><div t=a style="height:97px;overflow:hidden;border-bottom:3px solid;"></div><div t=b style="break-before:column;height:10px"></div><div t=d style="height:55px;break-inside:avoid;"></div><div t=e style="orphans:3;padding-bottom:9px;">A<br>A</div></div><div t=f style="padding-top:9px;">A</div><div t=g style="orphans:3;border-top:1px solid;">A<br>A<br>A</div></div><div t=Y style="height:1px"></div>
            ,
            .browser = "o=0,0,200,150 | n=0,0,60,90 | a=0,0,25,100 | b=35,0,25,10 | d=35,10,25,55 | e=35,65,25,25 + 70,0,25,19 | f=0,90,60,19 | g=0,109,60,31 | Y=0,150,400,1",
        },
        .{
            .what = "a container in another one, 205",
            .in = "",
            .page =
            \\<div t=o style="width:200px;columns:2;column-gap:0;height:150px;"><div t=n style="columns:2;column-gap:0;"><div t=a style="height:55px;break-inside:avoid;"></div><div t=b style="height:12px;break-inside:avoid;"></div></div><div t=d style="height:80px;"></div><div t=e style="height:97px;overflow:hidden;border-bottom:1px solid;"></div></div><div t=Y style="height:1px"></div>
            ,
            .browser = "o=0,0,200,150 | n=0,0,100,55 | a=0,0,50,55 | b=50,0,50,12 | d=0,55,100,61.5 + 100,0,100,18.5 | e=100,18.5,100,98 | Y=0,150,400,1",
        },
        .{
            .what = "a container in another one, 221",
            .in = "",
            .page =
            \\<div t=o style="width:330px;columns:2;column-gap:0;"><div t=a style="height:13px;overflow:hidden;"></div><div t=n style="columns:3;column-gap:10px;column-fill:auto;border-top:3px solid;"><div t=b style="height:12px;border-bottom:3px solid;"></div><div t=d style="line-height:20px;padding-bottom:9px;">A<br>A<br>A</div><div t=e style="height:37px;overflow:hidden;margin-bottom:4px;"></div><div t=f style="height:55px;border-bottom:7px solid;padding-bottom:5px;"></div><div t=g style="widows:1;orphans:1;border-top:7px solid;">A<br>A<br>A<br>A<br>A<br>A<br>A<br>A<br>A</div></div><div t=h style="height:97px;overflow:hidden;"></div><div t=i style="line-height:20px;border-top:7px solid;padding-bottom:2px;">A<br>A</div></div><div t=Y style="height:1px"></div>
            ,
            .browser = "o=0,0,330,146 | a=0,0,165,13 | n=0,13,165,133 | b=0,16,48.328,15 | d=0,31,48.328,69 | e=0,100,48.328,37 | f=0,141,48.328,5 + 58.328,16,48.328,62 | g=58.328,78,48.328,68 + 116.672,16,48.328,30 | h=165,0,165,97 | i=165,97,165,49 | Y=0,146,400,1",
        },
        .{
            .what = "a container in another one, 238",
            .in = "",
            .page =
            \\<div t=o style="width:330px;columns:2;column-gap:0;margin-top:15px;"><div t=a style="widows:1;orphans:1;border-top:7px solid;">A<br>A<br>A<br>A<br>A<br>A<br>A<br>A<br>A</div><div t=B style="border-top:1px solid;padding-bottom:5px;"><div t=n style="columns:2;column-gap:10px;height:160px;padding-top:9px;"><div t=b style="widows:1;orphans:1;margin-top:15px;">A<br>A<br>A<br>A<br>A<br>A<br>A<br>A<br>A</div><div t=d style="">A</div><div t=e style="height:7px;overflow:hidden;"></div><div t=f style="height:5px;"></div><div t=g style="height:37px;overflow:hidden;padding-bottom:9px;"></div></div><div t=h style="height:30px;break-inside:avoid;"></div></div><div t=i style="">A<br>A<br>A<br>A<br>A<br>A</div><div t=j style="line-height:20px;border-top:1px solid;">A<br>A<br>A<br>A</div></div><div t=Y style="height:1px"></div>
            ,
            .browser = "o=0,0,330,221.5 | a=0,0,165,97 | B=0,97,165,124.5 + 165,0,165,80.5 | n=0,98,165,123.5 + 165,0,165,45.5 | b=0,122,77.5,73 + 87.5,107,77.5,20 | d=87.5,127,77.5,10 | e=87.5,137,77.5,7 | f=87.5,144,77.5,5 | g=87.5,149,77.5,46 | h=165,45.5,165,30 | i=165,80.5,165,60 | j=165,140.5,165,81 | Y=0,221.5,400,1",
        },
        .{
            .what = "a container in another one, 259",
            .in = "",
            .page =
            \\<div t=o style="width:200px;columns:3;column-gap:0;height:60px;"><div t=n style="columns:3;column-gap:0;height:160px;column-fill:auto;padding-bottom:9px;"><div t=a style="height:80px;border-top:7px solid;"></div><div t=b style="widows:1;orphans:1;">A</div><div t=d style="height:12px;break-inside:avoid;"></div><div t=e style="line-height:20px;">A<br>A<br>A</div><div t=f style="">A<br>A<br>A</div></div><div t=g style="height:37px;overflow:hidden;margin-top:4px;"></div></div><div t=Y style="height:1px"></div>
            ,
            .browser = "o=0,0,200,60 | n=0,0,66.656,60 + 66.672,0,66.656,60 + 133.328,0,66.656,49 | a=0,0,22.219,60 + 22.219,0,22.219,27 | b=22.219,27,22.219,10 | d=22.219,37,22.219,12 | e=44.438,0,22.219,60 | f=66.672,0,22.219,30 | g=200,0,66.656,37 | Y=0,60,400,1",
        },
        .{
            .what = "a container in another one, 274",
            .in = "",
            .page =
            \\<div t=o style="width:200px;columns:2;column-gap:0;height:40px;column-fill:auto;border-top:1px solid;"><div t=a style="height:30px;"></div><div t=B style="border-top:3px solid;margin-top:15px;"><div t=n style="columns:2;column-gap:0;column-fill:auto;"><div t=b style="height:47px;overflow:hidden;margin-top:15px;"></div></div><div t=d style="orphans:3;padding-top:2px;margin-bottom:8px;">A<br>A<br>A</div></div></div><div t=Y style="height:1px"></div>
            ,
            .browser = "o=0,0,200,41 | a=0,1,100,30 | B=100,1,100,40 + 200,1,100,40 + 300,1,100,32 | n=200,1,100,40 | b=250,1,50,47 | d=300,1,100,32 | Y=0,41,400,1",
        },
        .{
            .what = "a container in another one, 286",
            .in = "",
            .page =
            \\<div t=o style="width:330px;columns:2;column-gap:0;"><div t=a style="height:30px;border-bottom:1px solid;padding-top:2px;margin-bottom:8px;"></div><div t=B style="border-bottom:7px solid;"><div t=n style="columns:2;column-gap:0;"><div t=b style="line-height:20px;margin-top:8px;">A<br>A<br>A<br>A</div><div t=d style="line-height:20px;border-top:7px solid;margin-top:15px;">A<br>A<br>A<br>A</div><div t=e style="height:27px;overflow:hidden;padding-top:2px;"></div></div></div><div t=f style="orphans:3;border-bottom:3px solid;padding-bottom:5px;margin-top:8px;">A<br>A</div></div><div t=Y style="height:1px"></div>
            ,
            .browser = "o=0,0,330,112 | a=0,0,165,33 | B=0,41,165,71 + 165,0,165,76 | n=0,41,165,71 + 165,0,165,69 | b=0,49,82.5,63 + 82.5,41,82.5,40 | d=165,0,82.5,69 + 247.5,0,82.5,40 | e=247.5,40,82.5,29 | f=165,84,165,28 | Y=0,112,400,1",
        },
        .{
            .what = "a container in another one, 302",
            .in = "",
            .page =
            \\<div t=o style="width:330px;columns:2;column-gap:10px;"><div t=a style="line-height:20px;margin-bottom:15px;">A<br>A</div><div t=b style="height:55px;margin-top:15px;"></div><div t=n style="columns:2;column-gap:0;"><div t=d style="">A<br>A<br>A<br>A</div></div><div t=e style="break-after:column;height:40px"></div></div><div t=Y style="height:1px"></div>
            ,
            .browser = "o=0,0,330,85 | a=0,0,160,40 | b=0,55,160,30 + 170,0,160,25 | n=170,25,160,20 | d=170,25,80,20 + 250,25,80,20 | e=170,45,160,40 | Y=0,85,400,1",
        },
        .{
            .what = "a container in another one, 314",
            .in = "",
            .page =
            \\<div t=o style="width:330px;columns:2;column-gap:0;height:100px;"><div t=a style="height:7px;overflow:hidden;"></div><div t=b style="break-before:avoid;height:10px"></div><div t=B style="border-top:1px solid;margin-bottom:15px;"><div t=n style="columns:2;column-gap:0;height:160px;padding-top:9px;margin-bottom:4px;"><div t=d style="height:27px;overflow:hidden;padding-top:2px;"></div></div><div t=e style="height:80px;margin-top:15px;"></div></div></div><div t=Y style="height:1px"></div>
            ,
            .browser = "o=0,0,330,100 | a=0,0,165,7 | b=0,7,165,10 | B=0,17,165,83 + 165,0,165,100 + 330,0,165,80 | n=0,18,165,82 + 165,0,165,87 | d=0,27,82.5,29 | e=330,0,165,80 | Y=0,100,400,1",
        },
        .{
            .what = "a container in another one, 326",
            .in = "",
            .page =
            \\<div t=o style="width:330px;columns:3;column-gap:10px;height:150px;column-fill:auto;"><div t=a style="orphans:3;">A</div><div t=n style="columns:2;column-gap:10px;border-top:3px solid;margin-bottom:15px;"><div t=b style="height:97px;overflow:hidden;"></div><div t=d style="height:12px;break-inside:avoid;margin-bottom:8px;"></div></div><div t=e style="">A<br>A<br>A<br>A</div><div t=f style="height:47px;overflow:hidden;"></div></div><div t=Y style="height:1px"></div>
            ,
            .browser = "o=0,0,330,150 | a=0,0,103.328,10 | n=0,10,103.328,100 | b=0,13,46.656,97 | d=56.672,13,46.656,12 | e=0,125,103.328,25 + 113.328,0,103.328,20 | f=113.328,20,103.328,47 | Y=0,150,400,1",
        },
        .{
            .what = "a container in another one, 341",
            .in = "",
            .page =
            \\<div t=o style="width:330px;columns:2;column-gap:10px;height:150px;"><div t=a style="height:97px;overflow:hidden;padding-top:2px;"></div><div t=b style="height:97px;overflow:hidden;border-bottom:3px solid;"></div><div t=n style="columns:2;column-gap:0;height:160px;column-fill:auto;"><div t=d style="height:55px;break-inside:avoid;"></div></div><div t=e style="height:5px;border-top:3px solid;"></div></div><div t=Y style="height:1px"></div>
            ,
            .browser = "o=0,0,330,150 | a=0,0,160,99 | b=170,0,160,100 | n=340,0,160,150 + 510,0,160,10 | d=340,0,80,55 | e=510,10,160,8 | Y=0,150,400,1",
        },
        .{
            .what = "a container in another one, 359",
            .in = "",
            .page =
            \\<div t=o style="width:200px;columns:3;column-gap:0;height:150px;"><div t=a style="height:97px;overflow:hidden;border-bottom:7px solid;"></div><div t=n style="columns:2;column-gap:10px;padding-bottom:5px;"><div t=b style="height:47px;overflow:hidden;padding-bottom:2px;"></div><div t=d style="height:80px;border-top:3px solid;"></div><div t=e style="height:97px;overflow:hidden;"></div><div t=f style="height:13px;overflow:hidden;"></div></div></div><div t=Y style="height:1px"></div>
            ,
            .browser = "o=0,0,200,150 | a=0,0,66.656,104 | n=66.672,0,66.656,104 + 133.328,0,66.656,102 | b=66.672,0,28.328,49 | d=66.672,49,28.328,55 + 105,0,28.328,28 | e=133.328,0,28.328,97 | f=171.656,0,28.328,13 | Y=0,150,400,1",
        },
        .{
            .what = "a container in another one, 375",
            .in = "",
            .page =
            \\<div t=o style="width:330px;columns:2;column-gap:10px;height:40px;"><div t=a style="height:12px;"></div><div t=b style="border-top:3px solid;padding-top:2px;margin-top:15px;">A<br>A<br>A<br>A<br>A<br>A</div><div t=n style="columns:2;column-gap:0;height:20px;column-fill:auto;margin-bottom:4px;"><div t=d style="break-after:avoid;height:40px"></div><div t=e style="height:13px;overflow:hidden;"></div></div><div t=f style="orphans:3;border-bottom:1px solid;">A<br>A</div><div t=g style="break-before:avoid;height:10px"></div></div><div t=Y style="height:1px"></div>
            ,
            .browser = "o=0,0,330,40 | a=0,0,160,12 | b=170,0,160,40 + 340,0,160,30 | n=340,30,160,10 + 510,0,160,10 | d=340,30,80,10 + 420,30,80,10 + 510,0,80,10 + 590,0,80,10 | e=670,0,80,13 | f=510,14,160,21 | g=510,35,160,5 + 680,0,160,5 | Y=0,40,400,1",
        },
        .{
            .what = "a container in another one, 387",
            .in = "",
            .page =
            \\<div t=o style="width:200px;columns:2;column-gap:0;height:150px;column-fill:auto;"><div t=B style="border-top:1px solid;"><div t=n style="columns:2;column-gap:0;column-fill:auto;"><div t=a style="widows:1;orphans:1;border-bottom:1px solid;padding-top:5px;margin-top:4px;">A</div></div></div></div><div t=Y style="height:1px"></div>
            ,
            .browser = "o=0,0,200,150 | B=0,0,100,21 | n=0,1,100,20 | a=0,5,50,16 | Y=0,150,400,1",
        },
        .{
            .what = "a container in another one, 400",
            .in = "",
            .page =
            \\<div t=o style="width:200px;columns:2;column-gap:10px;height:60px;"><div t=a style="height:55px;break-inside:avoid;"></div><div t=n style="columns:2;column-gap:10px;height:45px;padding-top:5px;"><div t=b style="break-before:avoid;height:25px"></div><div t=d style="padding-top:2px;margin-top:15px;">A<br>A</div><div t=e style="height:80px;padding-bottom:2px;margin-bottom:15px;"></div><div t=f style="line-height:20px;">A</div><div t=g style="height:13px;overflow:hidden;padding-bottom:5px;"></div></div><div t=h style="height:97px;overflow:hidden;"></div></div><div t=Y style="height:1px"></div>
            ,
            .browser = "o=0,0,200,60 | a=0,0,95,55 | n=105,0,95,50 | b=105,5,42.5,25 | d=157.5,5,42.5,22 | e=157.5,27,42.5,23 + 210,5,42.5,45 + 262.5,5,42.5,14 | f=315,5,42.5,20 | g=315,25,42.5,18 | h=210,0,95,97 | Y=0,60,400,1",
        },
        .{
            .what = "a container in another one, 415",
            .in = "",
            .page =
            \\<div t=o style="width:330px;columns:3;column-gap:10px;height:100px;column-fill:auto;border-bottom:1px solid;"><div t=a style="height:30px;"></div><div t=b style="orphans:3;padding-bottom:9px;">A<br>A<br>A<br>A</div><div t=n style="columns:3;column-gap:10px;column-fill:auto;padding-bottom:9px;"><div t=d style="line-height:20px;padding-bottom:5px;">A<br>A<br>A<br>A</div><div t=e style="height:47px;overflow:hidden;"></div><div t=f style="height:27px;overflow:hidden;"></div><div t=g style="border-bottom:3px solid;">A<br>A</div></div></div><div t=Y style="height:1px"></div>
            ,
            .browser = "o=0,0,330,101 | a=0,0,103.328,30 | b=0,30,103.328,49 | n=113.328,0,103.328,100 + 226.672,0,103.328,9 | d=113.328,0,27.766,85 | e=151.109,0,27.766,47 | f=151.109,47,27.766,27 | g=151.109,74,27.766,23 | Y=0,101,400,1",
        },
        .{
            .what = "a container in another one, 428",
            .in = "",
            .page =
            \\<div t=o style="width:200px;columns:2;column-gap:0;column-fill:auto;border-bottom:3px solid;margin-top:8px;"><div t=a style="height:12px;break-inside:avoid;"></div><div t=n style="columns:2;column-gap:10px;padding-bottom:2px;margin-bottom:15px;"><div t=b style="height:12px;break-inside:avoid;"></div><div t=d style="height:55px;padding-bottom:9px;"></div><div t=e style="height:5px;border-top:7px solid;"></div></div></div><div t=Y style="height:1px"></div>
            ,
            .browser = "o=0,0,200,76 | a=0,0,100,12 | n=0,12,100,46 | b=0,12,45,12 | d=0,24,45,32 + 55,12,45,32 | e=55,44,45,12 | Y=0,76,400,1",
        },
        .{
            .what = "a container in another one, 447",
            .in = "",
            .page =
            \\<div t=o style="width:200px;columns:2;column-gap:0;"><div t=a style="height:97px;overflow:hidden;padding-bottom:2px;"></div><div t=B style="margin-top:4px;"><div t=n style="columns:3;column-gap:0;padding-bottom:5px;"><div t=b style="height:80px;"></div><div t=d style="">A<br>A<br>A<br>A<br>A<br>A</div></div></div><div t=e style="">A<br>A<br>A</div></div><div t=Y style="height:1px"></div>
            ,
            .browser = "o=0,0,200,99 | a=0,0,100,99 | B=100,0,100,55 | n=100,0,100,55 | b=100,0,33.328,50 + 133.328,0,33.328,30 | d=133.328,30,33.328,20 + 166.672,0,33.328,40 | e=100,55,100,30 | Y=0,99,400,1",
        },
        .{
            .what = "a container in another one, 458",
            .in = "",
            .page =
            \\<div t=o style="width:200px;columns:3;column-gap:0;column-fill:auto;"><div t=n style="columns:2;column-gap:0;"><div t=a style="height:97px;overflow:hidden;"></div></div><div t=b style="break-before:avoid;height:40px"></div></div><div t=Y style="height:1px"></div>
            ,
            .browser = "o=0,0,200,137 | n=0,0,66.656,97 | a=0,0,33.328,97 | b=0,97,66.656,40 | Y=0,137,400,1",
        },
        .{
            .what = "a container in another one, 470",
            .in = "",
            .page =
            \\<div t=o style="width:200px;columns:3;column-gap:0;"><div t=B style="border-top:7px solid;padding-bottom:9px;margin-bottom:4px;"><div t=n style="columns:2;column-gap:10px;padding-top:2px;"><div t=a style="height:130px;margin-top:8px;"></div><div t=b style="line-height:20px;border-top:7px solid;">A<br>A</div><div t=d style="height:30px;break-inside:avoid;border-top:1px solid;margin-bottom:8px;"></div><div t=e style="height:37px;overflow:hidden;"></div></div><div t=f style="padding-bottom:9px;">A</div></div><div t=g style="padding-top:9px;">A<br>A</div><div t=h style="height:55px;break-inside:avoid;"></div></div><div t=Y style="height:1px"></div>
            ,
            .browser = "o=0,0,200,104 | B=0,0,66.656,104 + 66.672,0,66.656,66 | n=0,7,66.656,97 + 66.672,0,66.656,38 | a=0,17,28.328,87 + 38.328,9,28.328,43 | b=38.328,52,28.328,47 | d=66.672,0,28.328,31 | e=105,0,28.328,37 | f=66.672,38,66.656,19 | g=66.672,70,66.656,29 | h=133.328,0,66.656,55 | Y=0,104,400,1",
        },
        .{
            .what = "a container in another one, 486",
            .in = "",
            .page =
            \\<div t=o style="width:200px;columns:2;column-gap:10px;"><div t=a style="height:12px;break-inside:avoid;padding-top:9px;"></div><div t=b style="margin-bottom:4px;">A<br>A<br>A<br>A<br>A<br>A<br>A<br>A<br>A</div><div t=n style="columns:3;column-gap:10px;margin-top:8px;"><div t=d style="height:55px;break-inside:avoid;"></div><div t=e style="widows:1;orphans:1;border-bottom:1px solid;">A<br>A<br>A<br>A<br>A<br>A</div></div><div t=f style="border-bottom:7px solid;">A<br>A</div><div t=g style="padding-top:9px;margin-bottom:15px;">A<br>A</div></div><div t=Y style="height:1px"></div>
            ,
            .browser = "o=0,0,200,122.5 | a=0,0,95,21 | b=0,21,95,90 | n=105,0,95,55 | d=105,0,25,55 | e=140,0,25,55 + 175,0,25,11 | f=105,55,95,27 | g=105,82,95,29 | Y=0,122.5,400,1",
        },
        .{
            .what = "a container in another one, 499",
            .in = "",
            .page =
            \\<div t=o style="width:330px;columns:3;column-gap:0;column-fill:auto;"><div t=a style="line-height:20px;padding-bottom:5px;margin-bottom:15px;">A<br>A<br>A<br>A</div><div t=B style="border-bottom:1px solid;margin-bottom:4px;"><div t=n style="columns:2;column-gap:0;padding-top:2px;"><div t=b style="height:37px;overflow:hidden;"></div><div t=d style="height:130px;padding-bottom:2px;"></div><div t=e style="height:55px;"></div><div t=f style="height:47px;overflow:hidden;"></div><div t=g style="height:30px;margin-bottom:4px;"></div></div><div t=h style="height:12px;border-top:3px solid;"></div></div><div t=i style="orphans:3;padding-bottom:2px;">A</div></div><div t=Y style="height:1px"></div>
            ,
            .browser = "o=0,0,330,286.5 | a=0,0,110,85 | B=0,100,110,170.5 | n=0,100,110,154.5 | b=0,102,55,37 | d=0,139,55,115.5 + 55,102,55,16.5 | e=55,118.5,55,55 | f=55,173.5,55,47 | g=55,220.5,55,30 | h=0,254.5,110,15 | i=0,274.5,110,12 | Y=0,286.5,400,1",
        },
        .{
            .what = "a container in another one, 514",
            .in = "",
            .page =
            \\<div t=o style="width:200px;columns:2;column-gap:0;"><div t=n style="columns:2;column-gap:0;"><div t=a style="line-height:20px;">A<br>A<br>A<br>A</div></div><div t=b style="margin-top:15px;">A<br>A</div><div t=d style="height:97px;overflow:hidden;padding-top:2px;"></div></div><div t=Y style="height:1px"></div>
            ,
            .browser = "o=0,0,200,99 | n=0,0,100,40 | a=0,0,50,40 + 50,0,50,40 | b=0,55,100,20 | d=100,0,100,99 | Y=0,99,400,1",
        },
    });
}

test "what an alignment leaves below what is in an item is no margin of that" {
    // Of 6 pages the three are alike on 3; Chrome and Safari on 1 more, Firefox and Safari on 2.
    try test_page.expectPieces(&.{
        .{
            .what = "an item in the middle of a row, which goes on",
            .in = "",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;height:60px;column-fill:auto"><div t=g style="display:flex"><div t=a style="display:flex;align-items:center"><span t=s>A<br>A<br>A<br>A</span></div><div t=b style="height:80px;width:20px"></div></div></div>
            ,
            .browser = "c=0,0,200,60 | g=0,0,100,60 + 100,0,100,20 | a=0,0,10,60 + 100,0,10,20 | s=0,20,10,40 | b=10,0,20,60 + 110,0,20,20",
        },
        .{
            .what = "the same with a padding",
            .in = "",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;height:60px;column-fill:auto"><div t=g style="display:flex"><div t=a style="display:flex;align-items:center;padding:4px"><span t=s>A<br>A<br>A<br>A</span></div><div t=b style="height:80px;width:20px"></div></div></div>
            ,
            .browser = "c=0,0,200,60 | g=0,0,100,60 + 100,0,100,20 | a=0,0,18,60 + 100,0,18,20 | s=4,20,10,40 | b=18,0,20,60 + 118,0,20,20",
        },
        .{
            .what = "the same, three lines",
            .in = "",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;height:60px;column-fill:auto"><div t=g style="display:flex"><div t=a style="display:flex;align-items:center;padding:4px"><span t=s>A<br>A<br>A</span></div><div t=b style="height:80px;width:20px"></div></div></div>
            ,
            .browser = "c=0,0,200,60 | g=0,0,100,60 + 100,0,100,20 | a=0,0,18,60 + 100,0,18,20 | s=4,25,10,30 | b=18,0,20,60 + 118,0,20,20",
        },
        .{
            .what = "the same, five lines",
            .in = "",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;height:60px;column-fill:auto"><div t=g style="display:flex"><div t=a style="display:flex;align-items:center;padding:4px"><span t=s>A<br>A<br>A<br>A<br>A</span></div><div t=b style="height:80px;width:20px"></div></div></div>
            ,
            .browser = "c=0,0,200,60 | g=0,0,100,60 + 100,0,100,24 | a=0,0,18,60 + 100,0,18,24 | s=4,15,10,45 + 104,0,10,20 | b=18,0,20,60 + 118,0,20,20",
        },
        .{
            .what = "at its end",
            .in = "",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;height:60px;column-fill:auto"><div t=g style="display:flex"><div t=a style="display:flex;align-items:flex-end;padding:4px"><span t=s>A<br>A<br>A<br>A</span></div><div t=b style="height:80px;width:20px"></div></div></div>
            ,
            .browser = "c=0,0,200,60 | g=0,0,100,60 + 100,0,100,24 | a=0,0,18,60 + 100,0,18,24 | s=4,36,10,24 + 104,0,10,20 | b=18,0,20,60 + 118,0,20,20",
        },
        .{
            .what = "two rows in the other",
            .in = "",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;height:60px;column-fill:auto"><div t=g style="display:flex"><div t=a style="display:flex;align-items:center;padding:4px"><span t=s>A<br>A<br>A<br>A</span></div><div t=b><div t=d style="height:42px;width:20px"></div><div t=e style="height:42px;width:20px;break-inside:avoid"></div></div></div><div t=f style="height:10px"></div></div>
            ,
            .browser = "c=0,0,200,60 | g=0,0,100,60 + 100,0,100,42 | a=0,0,18,60 + 100,0,18,42 | s=4,22,10,38 + 104,0,10,20 | b=18,0,20,60 + 118,0,20,42 | d=18,0,20,42 | e=118,0,20,42 | f=100,42,100,10",
        },
    });
}

test "what saved pages of the web have in columns: the notes of an article, the lists of a footer, a wall of pictures, terms and what they mean" {
    // Of 5 pages the three are alike on 2; Chrome and Firefox on 3 more.
    try test_page.expectPieces(&.{
        .{
            .what = "the notes of an article",
            .in = "",
            .page =
            \\<div t=c style="column-width:120px;column-gap:16px;margin-top:3px;line-height:15px"><div t=l style="padding-left:20px"><div t=n0 style="break-inside:avoid;margin-bottom:2px"><span t=u0>A</span> <span t=r0>AAAAA AAA AAAAAAA</span></div><div t=n1 style="break-inside:avoid;margin-bottom:2px"><span t=u1>A</span> <span t=r1>AAAA</span></div><div t=n2 style="break-inside:avoid;margin-bottom:2px"><span t=u2>A</span> <span t=r2>AAAAAA AA AAAAAAAA AAA AAAAA AAAA</span></div><div t=n3 style="break-inside:avoid;margin-bottom:2px"><span t=u3>A</span> <span t=r3>AAA AAA</span></div><div t=n4 style="break-inside:avoid;margin-bottom:2px"><span t=u4>A</span> <span t=r4>AAAAAAA AAAAA AA AAAAAA AAAA AAAAAAAA AAA</span></div><div t=n5 style="break-inside:avoid;margin-bottom:2px"><span t=u5>A</span> <span t=r5>AA AAAAAAAAA AAAA</span></div><div t=n6 style="break-inside:avoid;margin-bottom:2px"><span t=u6>A</span> <span t=r6>AAAAA</span></div><div t=n7 style="break-inside:avoid;margin-bottom:2px"><span t=u7>A</span> <span t=r7>AAAAAA AAAAAA AAAAAA AAAAAA</span></div><div t=n8 style="break-inside:avoid;margin-bottom:2px"><span t=u8>A</span> <span t=r8>AAAA AA</span></div><div t=n9 style="break-inside:avoid;margin-bottom:2px"><span t=u9>A</span> <span t=r9>AAAAAAAA AAA AAAAA AAAAAAA AA</span></div><div t=n10 style="break-inside:avoid;margin-bottom:2px"><span t=u10>A</span> <span t=r10>AAA</span></div><div t=n11 style="break-inside:avoid;margin-bottom:2px"><span t=u11>A</span> <span t=r11>AAAAA AAAA AAAAAA</span></div><div t=n12 style="break-inside:avoid;margin-bottom:2px"><span t=u12>A</span> <span t=r12>AAAAAAAAA AA AAA</span></div></div></div><div t=y style="height:3px"></div>
            ,
            .browser = "c=0,0,400,216 | l=0,0,122.656,216 + 138.672,0,122.656,216 + 277.328,0,122.656,173 | n0=20,0,102.656,45 | u0=20,2.5,10,10 | r0=40,2.5,50,10 + 20,17.5,30,10 + 20,32.5,70,10 | n1=20,47,102.656,15 | u1=20,49.5,10,10 | r1=40,49.5,40,10 | n2=20,64,102.656,75 | u2=20,66.5,10,10 | r2=40,66.5,60,10 + 20,81.5,20,10 + 20,96.5,80,10 + 20,111.5,90,10 + 20,126.5,40,10 | n3=20,141,102.656,15 | u3=20,143.5,10,10 | r3=40,143.5,70,10 | n4=158.672,0,102.656,90 | u4=158.672,2.5,10,10 | r4=178.672,2.5,70,10 + 158.672,17.5,80,10 + 158.672,32.5,60,10 + 158.672,47.5,40,10 + 158.672,62.5,80,10 + 158.672,77.5,30,10 | n5=158.672,92,102.656,45 | u5=158.672,94.5,10,10 | r5=178.672,94.5,20,10 + 158.672,109.5,90,10 + 158.672,124.5,40,10 | n6=158.672,139,102.656,15 | u6=158.672,141.5,10,10 | r6=178.672,141.5,50,10 | n7=158.672,156,102.656,60 | u7=158.672,158.5,10,10 | r7=178.672,158.5,60,10 + 158.672,173.5,60,10 + 158.672,188.5,60,10 + 158.672,203.5,60,10 | n8=297.328,0,102.656,15 | u8=297.328,2.5,10,10 | r8=317.328,2.5,70,10 | n9=297.328,17,102.656,45 | u9=297.328,19.5,10,10 | r9=317.328,19.5,80,10 + 297.328,34.5,90,10 + 297.328,49.5,100,10 | n10=297.328,64,102.656,15 | u10=297.328,66.5,10,10 | r10=317.328,66.5,30,10 | n11=297.328,81,102.656,45 | u11=297.328,83.5,10,10 | r11=317.328,83.5,50,10 + 297.328,98.5,40,10 + 297.328,113.5,60,10 | n12=297.328,128,102.656,45 | u12=297.328,130.5,10,10 | r12=297.328,145.5,90,10 + 297.328,160.5,60,10 | y=0,216,400,3",
        },
        .{
            .what = "the lists of a footer",
            .in = "",
            .page =
            \\<div t=c style="columns:3;column-gap:20px;line-height:16px"><div t=s0 style="break-inside:avoid;margin-bottom:12px"><div t=h0 style="margin-bottom:6px;break-after:avoid">AAAAAA</div><div t=i0_0 style="margin:2px 0"><span t=a0_0 style="display:inline-block;padding:3px 0">AAA</span></div><div t=i0_1 style="margin:2px 0"><span t=a0_1 style="display:inline-block;padding:3px 0">AAAAA</span></div><div t=i0_2 style="margin:2px 0"><span t=a0_2 style="display:inline-block;padding:3px 0">AAAA AAAA</span></div></div><div t=s1 style="break-inside:avoid;margin-bottom:12px"><div t=h1 style="margin-bottom:6px;break-after:avoid">AAAA</div><div t=i1_0 style="margin:2px 0"><span t=a1_0 style="display:inline-block;padding:3px 0">AAAAA</span></div><div t=i1_1 style="margin:2px 0"><span t=a1_1 style="display:inline-block;padding:3px 0">AA</span></div></div><div t=s2 style="break-inside:avoid;margin-bottom:12px"><div t=h2 style="margin-bottom:6px;break-after:avoid">AAAAAAA AA</div><div t=i2_0 style="margin:2px 0"><span t=a2_0 style="display:inline-block;padding:3px 0">AAA</span></div><div t=i2_1 style="margin:2px 0"><span t=a2_1 style="display:inline-block;padding:3px 0">AAAAAA</span></div><div t=i2_2 style="margin:2px 0"><span t=a2_2 style="display:inline-block;padding:3px 0">AAAA</span></div><div t=i2_3 style="margin:2px 0"><span t=a2_3 style="display:inline-block;padding:3px 0">AAAAA</span></div><div t=i2_4 style="margin:2px 0"><span t=a2_4 style="display:inline-block;padding:3px 0">AAAAAAAA AAAA</span></div></div><div t=s3 style="break-inside:avoid;margin-bottom:12px"><div t=h3 style="margin-bottom:6px;break-after:avoid">AAAAA</div><div t=i3_0 style="margin:2px 0"><span t=a3_0 style="display:inline-block;padding:3px 0">AAA</span></div></div><div t=s4 style="break-inside:avoid;margin-bottom:12px"><div t=h4 style="margin-bottom:6px;break-after:avoid">AAA</div><div t=i4_0 style="margin:2px 0"><span t=a4_0 style="display:inline-block;padding:3px 0">AAAA</span></div><div t=i4_1 style="margin:2px 0"><span t=a4_1 style="display:inline-block;padding:3px 0">AAAA</span></div><div t=i4_2 style="margin:2px 0"><span t=a4_2 style="display:inline-block;padding:3px 0">AA AAAAAAA</span></div></div></div><div t=y style="height:3px"></div>
            ,
            .browser = "c=0,0,400,172 | s0=0,0,120,92 | h0=0,0,120,16 | i0_0=0,22,120,22 | a0_0=0,22,30,22 | i0_1=0,46,120,22 | a0_1=0,46,50,22 | i0_2=0,70,120,22 | a0_2=0,70,90,22 | s1=0,104,120,68 | h1=0,104,120,16 | i1_0=0,126,120,22 | a1_0=0,126,50,22 | i1_1=0,150,120,22 | a1_1=0,150,20,22 | s2=140,0,120,156 | h2=140,0,120,16 | i2_0=140,22,120,22 | a2_0=140,22,30,22 | i2_1=140,46,120,22 | a2_1=140,46,60,22 | i2_2=140,70,120,22 | a2_2=140,70,40,22 | i2_3=140,94,120,22 | a2_3=140,94,50,22 | i2_4=140,118,120,38 | a2_4=140,118,120,38 | s3=280,0,120,44 | h3=280,0,120,16 | i3_0=280,22,120,22 | a3_0=280,22,30,22 | s4=280,56,120,92 | h4=280,56,120,16 | i4_0=280,78,120,22 | a4_0=280,78,40,22 | i4_1=280,102,120,22 | a4_1=280,102,40,22 | i4_2=280,126,120,22 | a4_2=280,126,100,22 | y=0,172,400,3",
        },
        .{
            .what = "a wall of pictures",
            .in = "",
            .page =
            \\<div t=c style="columns:3;column-gap:8px"><div t=f0 style="break-inside:avoid;margin:0 0 8px"><canvas t=p0 width=120 height=80 style="display:block;width:100%"></canvas><div t=k0 style="padding:4px 2px">AAAA</div></div><div t=f1 style="break-inside:avoid;margin:0 0 8px"><canvas t=p1 width=120 height=120 style="display:block;width:100%"></canvas></div><div t=f2 style="break-inside:avoid;margin:0 0 8px"><canvas t=p2 width=120 height=60 style="display:block;width:100%"></canvas><div t=k2 style="padding:4px 2px">AAAAAA AAAAA</div></div><div t=f3 style="break-inside:avoid;margin:0 0 8px"><canvas t=p3 width=120 height=150 style="display:block;width:100%"></canvas><div t=k3 style="padding:4px 2px">AAA</div></div><div t=f4 style="break-inside:avoid;margin:0 0 8px"><canvas t=p4 width=120 height=90 style="display:block;width:100%"></canvas></div><div t=f5 style="break-inside:avoid;margin:0 0 8px"><canvas t=p5 width=120 height=70 style="display:block;width:100%"></canvas><div t=k5 style="padding:4px 2px">AAAAA AA AAAAAA</div></div><div t=f6 style="break-inside:avoid;margin:0 0 8px"><canvas t=p6 width=120 height=110 style="display:block;width:100%"></canvas></div><div t=f7 style="break-inside:avoid;margin:0 0 8px"><canvas t=p7 width=120 height=40 style="display:block;width:100%"></canvas><div t=k7 style="padding:4px 2px">AAAA</div></div></div><div t=y style="height:3px"></div>
            ,
            .browser = "c=0,0,400,329.328 | f0=0,0,128,103.328 | p0=0,0,128,85.328 | k0=0,85.328,128,18 | f1=0,111.328,128,128 | p1=0,111.328,128,128 | f2=0,247.328,128,82 | p2=0,247.328,128,64 | k2=0,311.328,128,18 | f3=136,0,128,178 | p3=136,0,128,160 | k3=136,160,128,18 | f4=136,186,128,96 | p4=136,186,128,96 | f5=272,0,128,102.656 | p5=272,0,128,74.656 | k5=272,74.656,128,28 | f6=272,110.656,128,117.328 | p6=272,110.656,128,117.328 | f7=272,235.984,128,60.656 | p7=272,235.984,128,42.656 | k7=272,278.641,128,18 | y=0,329.328,400,3",
        },
        .{
            .what = "terms and what they mean",
            .in = "",
            .page =
            \\<div t=c style="columns:2;column-gap:24px;line-height:14px"><div t=d0 style="break-after:avoid;margin-top:8px">AAAAA</div><div t=m0 style="margin-left:16px;orphans:2;widows:2">AAA AAAAAA AAAA AAAAAAA AA AAAAA AAAAAAAA</div><div t=d1 style="break-after:avoid;margin-top:8px">AAAAAAA</div><div t=m1 style="margin-left:16px;orphans:2;widows:2">AAAA AAAA</div><div t=d2 style="break-after:avoid;margin-top:8px">AAA AAAA</div><div t=m2 style="margin-left:16px;orphans:2;widows:2">AAAAAA AAA AAAAA AAAAAAA AAAA AAAAAAAA AA AAAAAA AAA AAAAAAAAA</div><div t=d3 style="break-after:avoid;margin-top:8px">AAAAAA</div><div t=m3 style="margin-left:16px;orphans:2;widows:2">AAAAA</div><div t=d4 style="break-after:avoid;margin-top:8px">AAAA</div><div t=m4 style="margin-left:16px;orphans:2;widows:2">AAAAAAA AAAAA AAAAAA AAA AAAA AAAAAAAA AAAAA</div><div t=d5 style="break-after:avoid;margin-top:8px">AAAAAAAA</div><div t=m5 style="margin-left:16px;orphans:2;widows:2">AA AAAAAA AAAA</div></div><div t=y style="height:3px"></div>
            ,
            .browser = "c=0,0,400,164 | d0=0,8,188,14 | m0=16,22,172,42 | d1=0,72,188,14 | m1=16,86,172,14 | d2=0,108,188,14 | m2=16,122,172,42 + 228,0,172,28 | d3=212,36,188,14 | m3=228,50,172,14 | d4=212,72,188,14 | m4=228,86,172,42 | d5=212,136,188,14 | m5=228,150,172,14 | y=0,164,400,3",
        },
        .{
            .what = "an article with a title across, a picture beside its text and a list",
            .in = "",
            .page =
            \\<div t=c style="columns:2;column-gap:20px;line-height:14px"><h2 t=h style="column-span:all;margin:0 0 10px;line-height:20px">AAAA AAAAAA</h2><p t=p0 style="margin:0 0 10px">AAAAA AAAAAAA AAA AAAAAA AAAA AAAAAAAA AA AAAAA AAAAAA AAAAAAA AAA AAAA AAAAAAAAA AA AAAAA AAAAAA</p><canvas t=g width=60 height=50 style="float:left;margin:0 8px 4px 0"></canvas><p t=p1 style="margin:0 0 10px">AAA AAAA AAAAAA AA AAAAAAA AAAAA AAA AAAAAAAA AAAA AAAAAA AAAAA AA AAAAAAA AAA AAAA AAAAAA AAAAA</p><div t=l style="padding-left:20px;margin-bottom:10px"><div t=l1>AAAA AAAAA AAA AAAAAA</div><div t=l2>AAAAAAA AA AAAAA</div></div><p t=p2 style="margin:0;orphans:3;widows:3">AAAAAA AAA AAAAAAAA AAAA AAAAA AAAAAAA AA AAAAAA AAAA AAA AAAAAAAAA AAAAA AAAA AAAAAA</p></div><div t=y style="height:3px"></div>
            ,
            .browser = "c=0,0,400,204 | h=0,0,400,20 | p0=0,30,190,84 | g=0,124,60,50 | p1=0,124,190,80 + 210,30,190,42 | l=210,82,190,42 | l1=230,82,170,28 | l2=230,110,170,14 | p2=210,134,190,70 | y=0,204,400,3",
        },
    });
}

test "no early break is taken in an item in a row, and lists of links as menus have them (CSS Fragmentation 3 4.3)" {
    // Of 36 pages the three are alike on 8; Chrome and Firefox on 8 more, Chrome and Safari on 5, Firefox and Safari on 3.
    try test_page.expectPieces(&.{
        .{
            .what = "a link that is a row, its text on two lines",
            .in = "",
            .page =
            \\<div style="width:320px"><div t=c style="columns:3;column-gap:0;line-height:16px"><div t=a style="display:flex;padding:4px 6px">AAAA</div><div t=b style="display:flex;padding:4px 6px">AA AAA AAAA AA</div></div></div>
            ,
            .browser = "c=0,0,320,40 | a=0,0,106.656,24 | b=106.672,0,106.656,40",
        },
        .{
            .what = "the same, one of them",
            .in = "",
            .page =
            \\<div style="width:320px"><div t=c style="columns:3;column-gap:0;line-height:16px"><div t=b style="display:flex;padding:4px 6px">AA AAA AAAA AA</div></div></div>
            ,
            .browser = "c=0,0,320,40 | b=0,0,106.656,40",
        },
        .{
            .what = "the same in a box",
            .in = "",
            .page =
            \\<div style="width:320px"><div t=c style="columns:3;column-gap:0;line-height:16px"><div t=a style="display:flex;padding:4px 6px"><span t=d>AAAA</span></div><div t=b style="display:flex;padding:4px 6px"><span t=e>AA AAA AAAA AA</span></div></div></div>
            ,
            .browser = "c=0,0,320,40 | a=0,0,106.656,24 | d=6,4,40,16 | b=106.672,0,106.656,40 | e=112.672,4,94.656,32",
        },
        .{
            .what = "a block instead",
            .in = "",
            .page =
            \\<div style="width:320px"><div t=c style="columns:3;column-gap:0;line-height:16px"><div t=a style="padding:4px 6px">AAAA</div><div t=b style="padding:4px 6px">AA AAA AAAA AA</div></div></div>
            ,
            .browser = "c=0,0,320,36 | a=0,0,106.656,24 | b=106.672,0,106.656,36 + 213.328,0,106.656,20",
        },
        .{
            .what = "no padding",
            .in = "",
            .page =
            \\<div style="width:320px"><div t=c style="columns:3;column-gap:0;line-height:16px"><div t=a style="display:flex">AAAA</div><div t=b style="display:flex">AA AAA AAAA AA</div></div></div>
            ,
            .browser = "c=0,0,320,32 | a=0,0,106.656,16 | b=106.672,0,106.656,32",
        },
        .{
            .what = "a padding below",
            .in = "",
            .page =
            \\<div style="width:320px"><div t=c style="columns:3;column-gap:0;line-height:16px"><div t=a style="display:flex;padding-bottom:8px">AAAA</div><div t=b style="display:flex;padding-bottom:8px">AA AAA AAAA AA</div></div></div>
            ,
            .browser = "c=0,0,320,40 | a=0,0,106.656,24 | b=106.672,0,106.656,40",
        },
        .{
            .what = "a menu, 11",
            .in = "",
            .page =
            \\<div style="width:390px"><div t=e1 style="columns:5;column-gap:10px;padding:0 12px;line-height:20px;"><div t=e2 style="break-inside:avoid;"><div t=e3><div t=e4 style=""><span t=e5 style="padding:3px;">AA AAA AAAA AA</span></div><div t=e6 style=""><span t=e7 style="padding:3px;">A</span></div><div t=e8 style=""><span t=e9 style="padding:3px;">AAAAA AAA</span></div></div></div><div t=e10 style=""><div t=e11><div t=e12 style=""><span t=e13 style="padding:3px;">AAA AA AA</span></div></div></div><div t=e14 style="break-inside:avoid;"><div t=e15><div t=e16 style=""><span t=e17 style="padding:3px;">AAA</span></div><div t=e18 style=""><span t=e19 style="padding:3px;">AAA</span></div><div t=e20 style=""><span t=e21 style="padding:3px;">AAAA</span></div><div t=e22 style=""><span t=e23 style="padding:3px;">AAAA</span></div><div t=e24 style=""><span t=e25 style="padding:3px;">AAAAA AAA</span></div></div></div><div t=e26 style="break-inside:avoid;margin-bottom:10px;"><div t=e27><div t=e28 style=""><span t=e29 style="padding:3px;">AA</span></div><div t=e30 style=""><span t=e31 style="padding:3px;">AA AA</span></div></div></div></div></div><div t=Y style="height:1px"></div>
            ,
            .browser = "e1=0,0,390,120 | e2=12,0,65.188,120 | e3=12,0,65.188,120 | e4=12,0,65.188,60 | e5=12,2,63,16 + 12,22,40,16 + 12,42,23,16 | e6=12,60,65.188,20 | e7=12,62,16,16 | e8=12,80,65.188,40 | e9=12,82,53,16 + 12,102,33,16 | e10=87.203,0,65.188,40 | e11=87.203,0,65.188,40 | e12=87.203,0,65.188,40 | e13=87.203,2,63,16 + 87.203,22,23,16 | e14=162.406,0,65.188,120 | e15=162.406,0,65.188,120 | e16=162.406,0,65.188,20 | e17=162.406,2,36,16 | e18=162.406,20,65.188,20 | e19=162.406,22,36,16 | e20=162.406,40,65.188,20 | e21=162.406,42,46,16 | e22=162.406,60,65.188,20 | e23=162.406,62,46,16 | e24=162.406,80,65.188,40 | e25=162.406,82,53,16 + 162.406,102,33,16 | e26=237.594,0,65.188,40 | e27=237.594,0,65.188,40 | e28=237.594,0,65.188,20 | e29=237.594,2,26,16 | e30=237.594,20,65.188,20 | e31=237.594,22,56,16 | Y=0,120,400,1",
        },
        .{
            .what = "a menu, 18",
            .in = "",
            .page =
            \\<div style="width:400px"><div t=e1 style="columns:3;column-gap:0;padding:0 12px;"><div t=e3 style=""><span t=e4 style="display:block;"><span t=e2>AAAA</span></span></div><div t=e6 style=""><span t=e7 style="display:block;"><span t=e5>AA AA</span></span></div><div t=e9 style=""><span t=e10 style="display:block;"><span t=e8>AAAAA AAA</span></span><div t=e11 style="padding-left:12px"><div t=e13 style=""><span t=e14 style="display:block;"><span t=e12>AA AA</span></span></div><div t=e16 style=""><span t=e17 style="display:block;"><span t=e15>AA AA</span></span></div><div t=e19 style=""><span t=e20 style="display:block;"><span t=e18>A</span></span></div></div></div><div t=e22 style=""><span t=e23 style="display:block;"><span t=e21>AAA</span></span><div t=e24 style="padding-left:6px"><div t=e26 style=""><span t=e27 style="display:block;"><span t=e25>AAAAA AAA</span></span></div><div t=e29 style=""><span t=e30 style="display:block;"><span t=e28>AA AA</span></span></div><div t=e32 style=""><span t=e33 style="display:block;"><span t=e31>AAAAA AAA</span></span></div></div></div></div></div><div t=Y style="height:1px"></div>
            ,
            .browser = "e1=0,0,400,40 | e3=12,0,125.328,10 | e4=12,0,125.328,10 | e2=12,0,40,10 | e6=12,10,125.328,10 | e7=12,10,125.328,10 | e5=12,10,50,10 | e9=12,20,125.328,20 + 137.328,0,125.328,20 | e10=12,20,125.328,10 | e8=12,20,90,10 | e11=12,30,125.328,10 + 137.328,0,125.328,20 | e13=24,30,113.328,10 | e14=24,30,113.328,10 | e12=24,30,50,10 | e16=149.328,0,113.328,10 | e17=149.328,0,113.328,10 | e15=149.328,0,50,10 | e19=149.328,10,113.328,10 | e20=149.328,10,113.328,10 | e18=149.328,10,10,10 | e22=137.328,20,125.328,20 + 262.672,0,125.328,20 | e23=137.328,20,125.328,10 | e21=137.328,20,30,10 | e24=137.328,30,125.328,10 + 262.672,0,125.328,20 | e26=143.328,30,119.328,10 | e27=143.328,30,119.328,10 | e25=143.328,30,90,10 | e29=268.672,0,119.328,10 | e30=268.672,0,119.328,10 | e28=268.672,0,50,10 | e32=268.672,10,119.328,10 | e33=268.672,10,119.328,10 | e31=268.672,10,90,10 | Y=0,40,400,1",
        },
        .{
            .what = "a menu, 30",
            .in = "",
            .page =
            \\<div style="width:320px"><div t=e1 style="columns:3;column-gap:32px;max-height:150px;"><div t=e3 style="break-inside:avoid;"><span t=e4 style="display:inline-block;padding:2px;"><span t=e2>AAA</span></span></div><div t=e6 style="break-inside:avoid;"><span t=e7 style="display:inline-block;padding:2px;"><span t=e5>AAA</span></span></div><div t=e9 style="break-inside:avoid;"><span t=e10 style="display:inline-block;padding:2px;"><span t=e8>AA</span></span></div><div t=e12 style="break-inside:avoid;"><span t=e13 style="display:inline-block;padding:2px;"><span t=e11>AAA</span></span></div><div t=e15 style="break-inside:avoid;"><span t=e16 style="display:inline-block;padding:2px;"><span t=e14>AA AA</span></span></div><div t=e18 style="break-inside:avoid;"><span t=e19 style="display:inline-block;padding:2px;"><span t=e17>AA AAA AAAA AA</span></span></div><div t=e21 style="break-inside:avoid;"><span t=e22 style="display:inline-block;padding:2px;"><span t=e20>AAA AA AA</span></span></div><div t=e24 style="break-inside:avoid;"><span t=e25 style="display:inline-block;padding:2px;"><span t=e23>AAA AA AA</span></span></div><div t=e27 style="break-inside:avoid;"><span t=e28 style="display:inline-block;padding:2px;"><span t=e26>AAAA</span></span></div></div></div><div t=Y style="height:1px"></div>
            ,
            .browser = "e1=0,0,320,62 | e3=0,0,85.328,14 | e4=0,0,34,14 | e2=2,2,30,10 | e6=0,14,85.328,14 | e7=0,14,34,14 | e5=2,16,30,10 | e9=0,28,85.328,14 | e10=0,28,24,14 | e8=2,30,20,10 | e12=0,42,85.328,14 | e13=0,42,34,14 | e11=2,44,30,10 | e15=117.328,0,85.328,14 | e16=117.328,0,54,14 | e14=119.328,2,50,10 | e18=117.328,14,85.328,24 | e19=117.328,14,85.328,24 | e17=119.328,16,60,10 + 119.328,26,70,10 | e21=117.328,38,85.328,24 | e22=117.328,38,85.328,24 | e20=119.328,40,60,10 + 119.328,50,20,10 | e24=234.672,0,85.328,24 | e25=234.672,0,85.328,24 | e23=236.672,2,60,10 + 236.672,12,20,10 | e27=234.672,24,85.328,14 | e28=234.672,24,44,14 | e26=236.672,26,40,10 | Y=0,62,400,1",
        },
        .{
            .what = "a menu, 31",
            .in = "",
            .page =
            \\<div style="width:320px"><div t=e1 style="columns:3;column-gap:32px;column-fill:auto;"><div t=e2 style="overflow:hidden;"><span t=e3 style="">AAAAA AAA</span></div><div t=e4 style="overflow:hidden;"><span t=e5 style="">AAAAA AAA</span></div><div t=e6 style="overflow:hidden;"><span t=e7 style="">AAAA</span></div><div t=e8 style="overflow:hidden;"><span t=e9 style="">AAA AA AA</span></div><div t=e10 style="overflow:hidden;"><span t=e11 style="">AAAAA AAA</span></div><div t=e12 style="overflow:hidden;"><span t=e13 style="">AAAAA AAA</span></div><div t=e14 style="overflow:hidden;"><span t=e15 style="">AA AAA AAAA AA</span></div><div t=e16 style="overflow:hidden;"><span t=e17 style="">A</span></div><div t=e18 style="overflow:hidden;"><span t=e19 style="">AA</span></div><div t=e20 style="overflow:hidden;"><span t=e21 style="">AA AAA AAAA AA</span></div><div t=e22 style="overflow:hidden;"><span t=e23 style="">A</span></div><div t=e24 style="overflow:hidden;"><span t=e25 style="">A</span></div><div t=e26 style="overflow:hidden;"><span t=e27 style="">A</span></div><div t=e28 style="overflow:hidden;"><span t=e29 style="">AA</span></div></div></div><div t=Y style="height:1px"></div>
            ,
            .browser = "e1=0,0,320,210 | e2=0,0,85.328,20 | e3=0,0,50,10 + 0,10,30,10 | e4=0,20,85.328,20 | e5=0,20,50,10 + 0,30,30,10 | e6=0,40,85.328,10 | e7=0,40,40,10 | e8=0,50,85.328,20 | e9=0,50,60,10 + 0,60,20,10 | e10=0,70,85.328,20 | e11=0,70,50,10 + 0,80,30,10 | e12=0,90,85.328,20 | e13=0,90,50,10 + 0,100,30,10 | e14=0,110,85.328,20 | e15=0,110,60,10 + 0,120,70,10 | e16=0,130,85.328,10 | e17=0,130,10,10 | e18=0,140,85.328,10 | e19=0,140,20,10 | e20=0,150,85.328,20 | e21=0,150,60,10 + 0,160,70,10 | e22=0,170,85.328,10 | e23=0,170,10,10 | e24=0,180,85.328,10 | e25=0,180,10,10 | e26=0,190,85.328,10 | e27=0,190,10,10 | e28=0,200,85.328,10 | e29=0,200,20,10 | Y=0,210,400,1",
        },
        .{
            .what = "a menu, 32",
            .in = "",
            .page =
            \\<div style="width:400px"><div t=e1 style="columns:120px;column-gap:20px;line-height:1.5;"><div t=e2 style="margin-bottom:12px;"><div t=e3 style="margin:0 0 4px;break-after:avoid;">AAAA</div><div t=e4><div t=e5 style="display:inline-block;width:100%;"><span t=e6 style="display:block;padding:3px 6px;">A</span></div><div t=e7 style="display:inline-block;width:100%;"><span t=e8 style="display:block;padding:3px 6px;">AAAAA AAA</span></div><div t=e9 style="display:inline-block;width:100%;"><span t=e10 style="display:block;padding:3px 6px;">AAAAA AAA</span></div><div t=e11 style="display:inline-block;width:100%;"><span t=e12 style="display:block;padding:3px 6px;">AAAAA AAA</span></div><div t=e13 style="display:inline-block;width:100%;"><span t=e14 style="display:block;padding:3px 6px;">AAA AA AA</span></div><div t=e15 style="display:inline-block;width:100%;"><span t=e16 style="display:block;padding:3px 6px;">AAAA</span></div></div></div><div t=e17 style="margin-bottom:12px;"><div t=e18 style="margin:0 0 4px;">AAA</div><div t=e19><div t=e20 style="display:inline-block;width:100%;"><span t=e21 style="display:block;padding:3px 6px;">AAA AA AA</span></div></div></div></div></div><div t=Y style="height:1px"></div>
            ,
            .browser = "e1=0,0,400,82 | e2=0,0,120,82 + 140,0,120,63 | e3=0,0,120,15 | e4=0,19,120,63 + 140,0,120,63 | e5=0,19,120,21 | e6=0,19,120,21 | e7=0,40,120,21 | e8=0,40,120,21 | e9=0,61,120,21 | e10=0,61,120,21 | e11=140,0,120,21 | e12=140,0,120,21 | e13=140,21,120,21 | e14=140,21,120,21 | e15=140,42,120,21 | e16=140,42,120,21 | e17=280,0,120,40 | e18=280,0,120,15 | e19=280,19,120,21 | e20=280,19,120,21 | e21=280,19,120,21 | Y=0,82,400,1",
        },
        .{
            .what = "a menu, 34",
            .in = "",
            .page =
            \\<div style="width:320px"><div t=e1 style="columns:5;column-gap:32px;line-height:1.5;"><div t=e2 style=""><span t=e3 style="">A</span></div><div t=e4 style=""><span t=e5 style="">AA AA</span></div><div t=e6 style=""><span t=e7 style="">AAAAA AAA</span></div><div t=e8 style=""><span t=e9 style="">AAA</span></div><div t=e10 style=""><span t=e11 style="">AAA</span></div><div t=e12 style=""><span t=e13 style="">AAA AA AA</span></div><div t=e14 style=""><span t=e15 style="">AA AA</span></div><div t=e16 style=""><span t=e17 style="">AA</span></div></div></div><div t=Y style="height:1px"></div>
            ,
            .browser = "e1=0,0,320,45 | e2=0,0,38.391,15 | e3=0,2.5,10,10 | e4=0,15,38.391,30 | e5=0,17.5,20,10 + 0,32.5,20,10 | e6=70.406,0,38.391,30 | e7=70.406,2.5,50,10 + 70.406,17.5,30,10 | e8=70.406,30,38.391,15 | e9=70.406,32.5,30,10 | e10=140.797,0,38.391,15 | e11=140.797,2.5,30,10 | e12=140.797,15,38.391,30 + 211.203,0,38.391,15 | e13=140.797,17.5,30,10 + 140.797,32.5,20,10 + 211.203,2.5,20,10 | e14=211.203,15,38.391,30 | e15=211.203,17.5,20,10 + 211.203,32.5,20,10 | e16=281.594,0,38.391,15 | e17=281.594,2.5,20,10 | Y=0,45,400,1",
        },
        .{
            .what = "a menu, 35",
            .in = "",
            .page =
            \\<div style="width:390px"><div t=e1 style="columns:3;column-gap:32px;line-height:20px;"><div t=e2 style="break-inside:avoid;margin-bottom:10px;"><div t=e3 style="margin:0 0 0px;">A</div><div t=e4><div t=e6 style="display:flex;align-items:center;position:relative;"><span t=e7 style=""><span t=e5>AAAA</span></span></div></div></div><div t=e8 style="break-inside:avoid;margin-bottom:10px;"><div t=e9 style="margin:0 0 4px;break-after:avoid;">AAA</div><div t=e10><div t=e12 style="display:flex;align-items:center;position:relative;"><span t=e13 style=""><span t=e11>AAA</span></span></div><div t=e15 style="display:flex;align-items:center;position:relative;"><span t=e16 style=""><span t=e14>AAA AA AA</span></span></div><div t=e18 style="display:flex;align-items:center;position:relative;"><span t=e19 style=""><span t=e17>AA AAA AAAA AA</span></span></div><div t=e21 style="display:flex;align-items:center;position:relative;"><span t=e22 style=""><span t=e20>AAAAA AAA</span></span></div><div t=e24 style="display:flex;align-items:center;position:relative;"><span t=e25 style=""><span t=e23>AAA</span></span></div></div></div></div></div><div t=Y style="height:1px"></div>
            ,
            .browser = "e1=0,0,390,144 | e2=0,0,108.656,40 | e3=0,0,108.656,20 | e4=0,20,108.656,20 | e6=0,20,108.656,20 | e7=0,20,40,20 | e5=0,25,40,10 | e8=140.672,0,108.656,144 | e9=140.672,0,108.656,20 | e10=140.672,24,108.656,120 | e12=140.672,24,108.656,20 | e13=140.672,24,30,20 | e11=140.672,29,30,10 | e15=140.672,44,108.656,20 | e16=140.672,44,90,20 | e14=140.672,49,90,10 | e18=140.672,64,108.656,40 | e19=140.672,64,108.656,40 | e17=140.672,69,60,10 + 140.672,89,70,10 | e21=140.672,104,108.656,20 | e22=140.672,104,90,20 | e20=140.672,109,90,10 | e24=140.672,124,108.656,20 | e25=140.672,124,30,20 | e23=140.672,129,30,10 | Y=0,144,400,1",
        },
        .{
            .what = "a menu, 47",
            .in = "",
            .page =
            \\<div style="width:200px"><div t=e1 style="columns:5;column-gap:0;height:60px;padding:8px;overflow:hidden;"><div t=e2 style=""><div t=e3><div t=e4 style="display:flex;"><span t=e5 style="">AA AA</span></div></div></div><div t=e6 style="margin-bottom:12px;"><div t=e7><div t=e8 style="display:flex;"><span t=e9 style="">AAAA</span></div><div t=e10 style="display:flex;"><span t=e11 style="">AAAAA AAA</span></div><div t=e12 style="display:flex;"><span t=e13 style="">AA AA</span></div><div t=e14 style="display:flex;"><span t=e15 style="">A</span></div><div t=e16 style="display:flex;"><span t=e17 style="">AAAA</span></div><div t=e18 style="display:flex;"><span t=e19 style="">AA AA</span></div></div></div></div></div><div t=Y style="height:1px"></div>
            ,
            .browser = "e1=0,0,200,76 | e2=8,8,36.797,20 | e3=8,8,36.797,20 | e4=8,8,36.797,20 | e5=8,8,36.797,20 | e6=8,28,36.797,10 + 44.797,8,36.797,30 + 81.594,8,36.797,30 + 118.406,8,36.797,30 | e7=8,28,36.797,10 + 44.797,8,36.797,30 + 81.594,8,36.797,30 + 118.406,8,36.797,30 | e8=8,28,36.797,10 | e9=8,28,40,10 | e10=44.797,8,36.797,20 | e11=44.797,8,50,20 | e12=81.594,8,36.797,20 | e13=81.594,8,36.797,20 | e14=81.594,28,36.797,10 | e15=81.594,28,10,10 | e16=118.406,8,36.797,10 | e17=118.406,8,40,10 | e18=118.406,18,36.797,20 | e19=118.406,18,36.797,20 | Y=0,76,400,1",
        },
        .{
            .what = "a menu, 99",
            .in = "",
            .page =
            \\<div style="width:320px"><div t=e1 style="columns:5;column-gap:0;max-height:60px;column-fill:auto;line-height:20px;"><div t=e2 style="position:relative;margin-bottom:4px;"><span t=e3 style="display:block;">AA</span><div t=e4 style="padding-left:12px"><div t=e5 style="position:relative;margin-bottom:4px;"><span t=e6 style="display:block;">AAA AA AA</span></div><div t=e7 style="position:relative;margin-bottom:4px;"><span t=e8 style="display:block;">AA AA</span></div></div></div><div t=e9 style="position:relative;margin-bottom:4px;"><span t=e10 style="display:block;">AA</span></div><div t=e11 style="position:relative;margin-bottom:4px;"><span t=e12 style="display:block;">AA</span></div><div t=e13 style="position:relative;margin-bottom:4px;"><span t=e14 style="display:block;">AAA AA AA</span></div><div t=e15 style="position:relative;margin-bottom:4px;"><span t=e16 style="display:block;">AA</span></div><div t=e17 style="position:relative;margin-bottom:4px;"><span t=e18 style="display:block;">AA AA</span></div></div></div><div t=Y style="height:1px"></div>
            ,
            .browser = "e1=0,0,320,60 | e2=0,0,64,60 + 64,0,64,20 | e3=0,0,64,20 | e4=0,20,64,40 + 64,0,64,20 | e5=12,20,52,40 | e6=12,20,52,40 | e7=76,0,52,20 | e8=76,0,52,20 | e9=64,24,64,20 | e10=64,24,64,20 | e11=128,0,64,20 | e12=128,0,64,20 | e13=192,0,64,40 | e14=192,0,64,40 | e15=256,0,64,20 | e16=256,0,64,20 | e17=256,24,64,20 | e18=256,24,64,20 | Y=0,60,400,1",
        },
        .{
            .what = "a menu, 103",
            .in = "",
            .page =
            \\<div style="width:320px"><div t=e1 style="columns:3;column-gap:20px;height:150px;padding:8px;line-height:16px;"><div t=e3 style=""><span t=e4 style="display:block;padding:3px 6px;"><span t=e2>AAA AA AA</span></span></div><div t=e6 style=""><span t=e7 style="display:block;padding:3px 6px;"><span t=e5>AA AA</span></span></div><div t=e9 style=""><span t=e10 style="display:block;padding:3px 6px;"><span t=e8>A</span></span></div><div t=e12 style=""><span t=e13 style="display:block;padding:3px 6px;"><span t=e11>AA AA</span></span></div><div t=e15 style=""><span t=e16 style="display:block;padding:3px 6px;"><span t=e14>AAAA</span></span></div><div t=e18 style=""><span t=e19 style="display:block;padding:3px 6px;"><span t=e17>AAAA</span></span></div></div></div><div t=Y style="height:1px"></div>
            ,
            .browser = "e1=0,0,320,166 | e3=8,8,88,38 | e4=8,8,88,38 | e2=14,14,60,10 + 14,30,20,10 | e6=8,46,88,22 | e7=8,46,88,22 | e5=14,52,50,10 | e9=116,8,88,22 | e10=116,8,88,22 | e8=122,14,10,10 | e12=116,30,88,22 | e13=116,30,88,22 | e11=122,36,50,10 | e15=224,8,88,22 | e16=224,8,88,22 | e14=230,14,40,10 | e18=224,30,88,22 | e19=224,30,88,22 | e17=230,36,40,10 | Y=0,166,400,1",
        },
        .{
            .what = "a menu, 116",
            .in = "",
            .page =
            \\<div style="width:400px"><div t=e1 style="columns:5;column-gap:10px;"><div t=e2 style="break-inside:avoid;margin-bottom:10px;"><div t=e3><div t=e4 style="border-bottom:1px solid;"><span t=e5 style="display:inline-block;padding:2px;">AAA AA AA</span></div><div t=e6 style="border-bottom:1px solid;"><span t=e7 style="display:inline-block;padding:2px;">AA</span></div></div></div><div t=e8 style="margin-bottom:12px;"><div t=e9><div t=e10 style="border-bottom:1px solid;"><span t=e11 style="display:inline-block;padding:2px;">AAAA</span></div><div t=e12 style="border-bottom:1px solid;"><span t=e13 style="display:inline-block;padding:2px;">AAAAA AAA</span></div></div></div><div t=e14 style="margin-bottom:12px;"><div t=e15><div t=e16 style="border-bottom:1px solid;"><span t=e17 style="display:inline-block;padding:2px;">A</span></div></div></div><div t=e18 style=""><div t=e19><div t=e20 style="border-bottom:1px solid;"><span t=e21 style="display:inline-block;padding:2px;">AAA</span></div><div t=e22 style="border-bottom:1px solid;"><span t=e23 style="display:inline-block;padding:2px;">A</span></div><div t=e24 style="border-bottom:1px solid;"><span t=e25 style="display:inline-block;padding:2px;">AAA AA AA</span></div></div></div><div t=e26 style="break-inside:avoid;"><div t=e27><div t=e28 style="border-bottom:1px solid;"><span t=e29 style="display:inline-block;padding:2px;">A</span></div></div></div></div></div><div t=Y style="height:1px"></div>
            ,
            .browser = "e1=0,0,400,40 | e2=0,0,72,40 | e3=0,0,72,40 | e4=0,0,72,25 | e5=0,0,72,24 | e6=0,25,72,15 | e7=0,25,24,14 | e8=82,0,72,40 | e9=82,0,72,40 | e10=82,0,72,15 | e11=82,0,44,14 | e12=82,15,72,25 | e13=82,15,72,24 | e14=164,0,72,15 | e15=164,0,72,15 | e16=164,0,72,15 | e17=164,0,14,14 | e18=246,0,72,40 + 328,0,72,25 | e19=246,0,72,40 + 328,0,72,25 | e20=246,0,72,15 | e21=246,0,34,14 | e22=246,15,72,15 | e23=246,15,14,14 | e24=328,0,72,25 | e25=328,0,72,24 | e26=328,25,72,15 | e27=328,25,72,15 | e28=328,25,72,15 | e29=328,25,14,14 | Y=0,40,400,1",
        },
        .{
            .what = "a menu, 138",
            .in = "",
            .page =
            \\<div style="width:400px"><div t=e1 style="columns:4;column-gap:10px;"><div t=e2 style="break-inside:avoid;margin:3px 0;"><span t=e3 style="padding:3px;">AAAA</span></div><div t=e4 style="break-inside:avoid;margin:3px 0;"><span t=e5 style="padding:3px;">AAA</span></div><div t=e6 style="break-inside:avoid;margin:3px 0;"><span t=e7 style="padding:3px;">AAA</span></div><div t=e8 style="break-inside:avoid;margin:3px 0;"><span t=e9 style="padding:3px;">AAAAA AAA</span></div><div t=e10 style="break-inside:avoid;margin:3px 0;"><span t=e11 style="padding:3px;">A</span></div><div t=e12 style="break-inside:avoid;margin:3px 0;"><span t=e13 style="padding:3px;">A</span></div><div t=e14 style="break-inside:avoid;margin:3px 0;"><span t=e15 style="padding:3px;">A</span></div><div t=e16 style="break-inside:avoid;margin:3px 0;"><span t=e17 style="padding:3px;">AA AAA AAAA AA</span></div></div></div><div t=Y style="height:1px"></div>
            ,
            .browser = "e1=0,0,400,33 | e2=0,3,92.5,10 | e3=0,0,46,16 | e4=0,16,92.5,10 | e5=0,13,36,16 | e6=102.5,0,92.5,10 | e7=102.5,-3,36,16 | e8=102.5,13,92.5,20 | e9=102.5,10,53,16 + 102.5,20,33,16 | e10=205,0,92.5,10 | e11=205,-3,16,16 | e12=205,13,92.5,10 | e13=205,10,16,16 | e14=307.5,0,92.5,10 | e15=307.5,-3,16,16 | e16=307.5,13,92.5,20 | e17=307.5,10,63,16 + 307.5,20,73,16 | Y=0,33,400,1",
        },
        .{
            .what = "a menu, 139",
            .in = "",
            .page =
            \\<div style="width:400px"><div t=e1 style="columns:3;column-gap:32px;line-height:16px;"><div t=e2 style=""><div t=e3><div t=e4 style="overflow:hidden;"><span t=e5 style="display:block;padding:3px 6px;">AA AAA AAAA AA</span></div><div t=e6 style="overflow:hidden;"><span t=e7 style="display:block;padding:3px 6px;">AA AA</span></div><div t=e8 style="overflow:hidden;"><span t=e9 style="display:block;padding:3px 6px;">AA</span></div><div t=e10 style="overflow:hidden;"><span t=e11 style="display:block;padding:3px 6px;">AA AAA AAAA AA</span></div><div t=e12 style="overflow:hidden;"><span t=e13 style="display:block;padding:3px 6px;">AA</span></div></div></div><div t=e14 style="break-inside:avoid;margin-bottom:10px;"><div t=e15><div t=e16 style="overflow:hidden;"><span t=e17 style="display:block;padding:3px 6px;">AAA</span></div><div t=e18 style="overflow:hidden;"><span t=e19 style="display:block;padding:3px 6px;">AA</span></div><div t=e20 style="overflow:hidden;"><span t=e21 style="display:block;padding:3px 6px;">AAA AA AA</span></div><div t=e22 style="overflow:hidden;"><span t=e23 style="display:block;padding:3px 6px;">AAAAA AAA</span></div><div t=e24 style="overflow:hidden;"><span t=e25 style="display:block;padding:3px 6px;">AA AA</span></div></div></div></div></div><div t=Y style="height:1px"></div>
            ,
            .browser = "e1=0,0,400,110 | e2=0,0,112,110 + 144,0,112,60 | e3=0,0,112,110 + 144,0,112,60 | e4=0,0,112,38 | e5=0,0,112,38 | e6=0,38,112,22 | e7=0,38,112,22 | e8=0,60,112,22 | e9=0,60,112,22 | e10=144,0,112,38 | e11=144,0,112,38 | e12=144,38,112,22 | e13=144,38,112,22 | e14=288,0,112,110 | e15=288,0,112,110 | e16=288,0,112,22 | e17=288,0,112,22 | e18=288,22,112,22 | e19=288,22,112,22 | e20=288,44,112,22 | e21=288,44,112,22 | e22=288,66,112,22 | e23=288,66,112,22 | e24=288,88,112,22 | e25=288,88,112,22 | Y=0,110,400,1",
        },
        .{
            .what = "a menu, 143",
            .in = "",
            .page =
            \\<div style="width:320px"><div t=e1 style="columns:4;column-gap:32px;line-height:1.5;"><div t=e3 style="display:flex;align-items:center;position:relative;padding:4px 0 4px 8px;"><span t=e4 style="display:inline-block;padding:2px;"><span t=e2>A</span></span></div><div t=e6 style="display:flex;align-items:center;position:relative;padding:4px 0 4px 8px;"><span t=e7 style="display:inline-block;padding:2px;"><span t=e5>AA AAA AAAA AA</span></span></div><div t=e9 style="display:flex;align-items:center;position:relative;padding:4px 0 4px 8px;"><span t=e10 style="display:inline-block;padding:2px;"><span t=e8>AAA AA AA</span></span></div><div t=e12 style="display:flex;align-items:center;position:relative;padding:4px 0 4px 8px;"><span t=e13 style="display:inline-block;padding:2px;"><span t=e11>AAA</span></span></div></div></div><div t=Y style="height:1px"></div>
            ,
            .browser = "e1=0,0,320,63 | e3=0,0,56,27 | e4=8,4,14,19 | e2=10,8.5,10,10 | e6=0,27,56,36 + 88,0,56,36 | e7=8,31,48,32 + 96,0,48,32 | e5=10,35.5,20,10 + 10,50.5,30,10 + 98,2.5,40,10 + 98,17.5,20,10 | e9=176,0,56,57 | e10=184,4,48,49 | e8=186,8.5,30,10 + 186,23.5,20,10 + 186,38.5,20,10 | e12=264,0,56,27 | e13=272,4,34,19 | e11=274,8.5,30,10 | Y=0,63,400,1",
        },
        .{
            .what = "a menu, 179",
            .in = "",
            .page =
            \\<div style="width:390px"><div t=e1 style="column-width:90px;column-gap:0;"><div t=e2 style="display:inline-block;width:100%;border-bottom:1px solid;"><span t=e3 style="padding:3px;">AAA</span></div><div t=e4 style="display:inline-block;width:100%;border-bottom:1px solid;"><span t=e5 style="padding:3px;">AA AAA AAAA AA</span></div><div t=e6 style="display:inline-block;width:100%;border-bottom:1px solid;"><span t=e7 style="padding:3px;">AA AA</span></div><div t=e8 style="display:inline-block;width:100%;border-bottom:1px solid;"><span t=e9 style="padding:3px;">AAAA</span></div><div t=e10 style="display:inline-block;width:100%;border-bottom:1px solid;"><span t=e11 style="padding:3px;">AAA</span></div><div t=e12 style="display:inline-block;width:100%;border-bottom:1px solid;"><span t=e13 style="padding:3px;">AAAA</span></div></div></div><div t=Y style="height:1px"></div>
            ,
            .browser = "e1=0,0,390,32 | e2=0,0,97.5,11 | e3=0,-3,36,16 | e4=0,11,97.5,21 | e5=0,8,63,16 + 0,18,73,16 | e6=97.5,0,97.5,11 | e7=97.5,-3,56,16 | e8=97.5,11,97.5,11 | e9=97.5,8,46,16 | e10=195,0,97.5,11 | e11=195,-3,36,16 | e12=195,11,97.5,11 | e13=195,8,46,16 | Y=0,32,400,1",
        },
        .{
            .what = "a menu, 205",
            .in = "",
            .page =
            \\<div style="width:400px"><div t=e1 style="columns:3;column-gap:32px;max-height:60px;line-height:20px;"><div t=e2 style="break-inside:avoid;margin-bottom:10px;"><div t=e3><div t=e4 style="break-inside:avoid;"><span t=e5 style="display:flex;flex-grow:1;padding:7px 5px;">A</span></div></div></div><div t=e6 style="margin-bottom:12px;"><div t=e7><div t=e8 style="break-inside:avoid;"><span t=e9 style="display:flex;flex-grow:1;padding:7px 5px;">AAAAA AAA</span></div><div t=e10 style="break-inside:avoid;"><span t=e11 style="display:flex;flex-grow:1;padding:7px 5px;">AA AAA AAAA AA</span></div><div t=e12 style="break-inside:avoid;"><span t=e13 style="display:flex;flex-grow:1;padding:7px 5px;">AAAA</span></div></div></div><div t=e14 style=""><div t=e15><div t=e16 style="break-inside:avoid;"><span t=e17 style="display:flex;flex-grow:1;padding:7px 5px;">AAA</span></div><div t=e18 style="break-inside:avoid;"><span t=e19 style="display:flex;flex-grow:1;padding:7px 5px;">A</span></div><div t=e20 style="break-inside:avoid;"><span t=e21 style="display:flex;flex-grow:1;padding:7px 5px;">AA</span></div></div></div></div></div><div t=Y style="height:1px"></div>
            ,
            .browser = "e1=0,0,400,60 | e2=0,0,112,34 | e3=0,0,112,34 | e4=0,0,112,34 | e5=0,0,112,34 | e6=144,0,112,60 + 288,0,112,60 + 432,0,112,34 | e7=144,0,112,60 + 288,0,112,60 + 432,0,112,34 | e8=144,0,112,34 | e9=144,0,112,34 | e10=288,0,112,54 | e11=288,0,112,54 | e12=432,0,112,34 | e13=432,0,112,34 | e14=576,0,112,60 + 720,0,112,60 + 864,0,112,34 | e15=576,0,112,60 + 720,0,112,60 + 864,0,112,34 | e16=576,0,112,34 | e17=576,0,112,34 | e18=720,0,112,34 | e19=720,0,112,34 | e20=864,0,112,34 | e21=864,0,112,34 | Y=0,60,400,1",
        },
        .{
            .what = "a menu, 210",
            .in = "",
            .page =
            \\<div style="width:320px"><div t=e1 style="column-width:90px;column-gap:0;height:0px;line-height:20px;"><div t=e3 style="border-bottom:1px solid;"><span t=e4 style="display:inline-block;padding:2px;"><span t=e2>AAA AA AA</span></span></div><div t=e6 style="border-bottom:1px solid;"><span t=e7 style="display:inline-block;padding:2px;"><span t=e5>AAA AA AA</span></span></div><div t=e9 style="border-bottom:1px solid;"><span t=e10 style="display:inline-block;padding:2px;"><span t=e8>AAAA</span></span></div><div t=e12 style="border-bottom:1px solid;"><span t=e13 style="display:inline-block;padding:2px;"><span t=e11>AAAA</span></span></div><div t=e15 style="border-bottom:1px solid;"><span t=e16 style="display:inline-block;padding:2px;"><span t=e14>AA AA</span></span></div><div t=e18 style="border-bottom:1px solid;"><span t=e19 style="display:inline-block;padding:2px;"><span t=e17>AAA AA AA</span></span></div><div t=e21 style="border-bottom:1px solid;"><span t=e22 style="display:inline-block;padding:2px;"><span t=e20>AA</span></span></div><div t=e24 style="border-bottom:1px solid;"><span t=e25 style="display:inline-block;padding:2px;"><span t=e23>AAA AA AA</span></span></div></div></div><div t=Y style="height:1px"></div>
            ,
            .browser = "e1=0,0,320,0 | e3=0,0,106.656,24 + 106.672,0,106.656,1 | e4=0,0,94,24 | e2=2,7,90,10 | e6=213.328,0,106.656,24 + 320,0,106.656,1 | e7=213.328,0,94,24 | e5=215.328,7,90,10 | e9=426.672,0,106.656,24 + 533.328,0,106.656,1 | e10=426.672,0,44,24 | e8=428.672,7,40,10 | e12=640,0,106.656,24 + 746.672,0,106.656,1 | e13=640,0,44,24 | e11=642,7,40,10 | e15=853.328,0,106.656,24 + 960,0,106.656,1 | e16=853.328,0,54,24 | e14=855.328,7,50,10 | e18=1066.672,0,106.656,24 + 1173.328,0,106.656,1 | e19=1066.672,0,94,24 | e17=1068.672,7,90,10 | e21=1280,0,106.656,24 + 1386.672,0,106.656,1 | e22=1280,0,24,24 | e20=1282,7,20,10 | e24=1493.328,0,106.656,24 + 1600,0,106.656,1 | e25=1493.328,0,94,24 | e23=1495.328,7,90,10 | Y=0,0,400,1",
        },
        .{
            .what = "a menu, 288",
            .in = "",
            .page =
            \\<div style="width:200px"><div t=e1 style="columns:4;column-gap:10px;"><div t=e3 style="overflow:hidden;padding:2px 0;"><span t=e4 style="display:block;padding:3px 6px;"><span t=e2>AA</span></span></div><div t=e6 style="overflow:hidden;padding:2px 0;"><span t=e7 style="display:block;padding:3px 6px;"><span t=e5>AAA</span></span></div><div t=e9 style="overflow:hidden;padding:2px 0;"><span t=e10 style="display:block;padding:3px 6px;"><span t=e8>AAA</span></span></div><div t=e12 style="overflow:hidden;padding:2px 0;"><span t=e13 style="display:block;padding:3px 6px;"><span t=e11>AA</span></span></div><div t=e15 style="overflow:hidden;padding:2px 0;"><span t=e16 style="display:block;padding:3px 6px;"><span t=e14>AAA AA AA</span></span></div><div t=e18 style="overflow:hidden;padding:2px 0;"><span t=e19 style="display:block;padding:3px 6px;"><span t=e17>A</span></span></div><div t=e21 style="overflow:hidden;padding:2px 0;"><span t=e22 style="display:block;padding:3px 6px;"><span t=e20>AAA</span></span></div></div></div><div t=Y style="height:1px"></div>
            ,
            .browser = "e1=0,0,200,40 | e3=0,0,42.5,20 | e4=0,2,42.5,16 | e2=6,5,20,10 | e6=0,20,42.5,20 | e7=0,22,42.5,16 | e5=6,25,30,10 | e9=52.5,0,42.5,20 | e10=52.5,2,42.5,16 | e8=58.5,5,30,10 | e12=52.5,20,42.5,20 | e13=52.5,22,42.5,16 | e11=58.5,25,20,10 | e15=105,0,42.5,40 | e16=105,2,42.5,36 | e14=111,5,30,10 + 111,15,20,10 + 111,25,20,10 | e18=157.5,0,42.5,20 | e19=157.5,2,42.5,16 | e17=163.5,5,10,10 | e21=157.5,20,42.5,20 | e22=157.5,22,42.5,16 | e20=163.5,25,30,10 | Y=0,40,400,1",
        },
        .{
            .what = "a menu, 318",
            .in = "",
            .page =
            \\<div style="width:200px"><div t=e1 style="columns:4;column-gap:32px;height:90px;padding:8px;line-height:1.5;"><div t=e2 style=""><span t=e3 style="display:flex;flex-grow:1;padding:7px 5px;">A</span></div><div t=e4 style=""><span t=e5 style="display:flex;flex-grow:1;padding:7px 5px;">A</span></div><div t=e6 style=""><span t=e7 style="display:flex;flex-grow:1;padding:7px 5px;">AA AAA AAAA AA</span></div></div></div><div t=Y style="height:1px"></div>
            ,
            .browser = "e1=0,0,200,106 | e2=8,8,22,29 | e3=8,8,22,29 | e4=62,8,22,29 | e5=62,8,22,29 | e6=116,8,22,37 + 170,8,22,37 | e7=116,8,22,37 + 170,8,22,37 | Y=0,106,400,1",
        },
        .{
            .what = "a menu, 324",
            .in = "",
            .page =
            \\<div style="width:400px"><div t=e1 style="columns:4;column-gap:32px;padding:0 12px;line-height:16px;"><div t=e3 style="display:flex;padding:2px 0;"><span t=e4 style="display:block;"><span t=e2>AAAAA AAA</span></span></div><div t=e6 style="display:flex;padding:2px 0;"><span t=e7 style="display:block;"><span t=e5>AA AAA AAAA AA</span></span><div t=e8 style="padding-left:12px"><div t=e10 style="display:flex;padding:2px 0;"><span t=e11 style="display:block;"><span t=e9>AAAA</span></span></div></div></div><div t=e13 style="display:flex;padding:2px 0;"><span t=e14 style="display:block;"><span t=e12>AA AAA AAAA AA</span></span></div><div t=e16 style="display:flex;padding:2px 0;"><span t=e17 style="display:block;"><span t=e15>AA</span></span></div></div></div><div t=Y style="height:1px"></div>
            ,
            .browser = "e1=0,0,400,56 | e3=12,0,70,36 | e4=12,2,70,32 | e2=12,5,50,10 + 12,21,30,10 | e6=114,0,70,56 + 216,0,70,34 | e7=114,2,40,54 + 216,0,40,32 | e5=114,5,20,10 + 114,21,30,10 + 216,3,40,10 + 216,19,20,10 | e8=154,2,52,54 + 256,0,52,32 | e10=166,2,40,20 | e11=166,4,40,16 | e9=166,7,40,10 | e13=318,0,70,36 | e14=318,2,70,32 | e12=318,5,60,10 + 318,21,70,10 | e16=318,36,70,20 | e17=318,38,20,16 | e15=318,41,20,10 | Y=0,56,400,1",
        },
        .{
            .what = "a menu, 335",
            .in = "",
            .page =
            \\<div style="width:320px"><div t=e1 style="columns:3;column-gap:10px;line-height:1.5;"><div t=e3 style="display:flex;border-bottom:1px solid;"><span t=e4 style=""><i t=e2 style="display:inline-block;width:8px;height:12px;margin-right:4px"></i>AA AAA AAAA AA</span><div t=e5 style="padding-left:6px"><div t=e7 style="display:flex;border-bottom:1px solid;"><span t=e8 style=""><i t=e6 style="display:inline-block;width:8px;height:12px;margin-right:4px"></i>AA AA</span></div><div t=e10 style="display:flex;border-bottom:1px solid;"><span t=e11 style=""><i t=e9 style="display:inline-block;width:8px;height:12px;margin-right:4px"></i>AAA AA AA</span></div></div></div><div t=e13 style="display:flex;border-bottom:1px solid;"><span t=e14 style=""><i t=e12 style="display:inline-block;width:8px;height:12px;margin-right:4px"></i>AAAAA AAA</span></div><div t=e16 style="display:flex;border-bottom:1px solid;"><span t=e17 style=""><i t=e15 style="display:inline-block;width:8px;height:12px;margin-right:4px"></i>AAA</span></div><div t=e19 style="display:flex;border-bottom:1px solid;"><span t=e20 style=""><i t=e18 style="display:inline-block;width:8px;height:12px;margin-right:4px"></i>AA</span></div><div t=e22 style="display:flex;border-bottom:1px solid;"><span t=e23 style=""><i t=e21 style="display:inline-block;width:8px;height:12px;margin-right:4px"></i>AAA</span></div></div></div><div t=Y style="height:1px"></div>
            ,
            .browser = "e1=0,0,320,64.5 | e3=0,0,100,64.5 + 110,0,100,32 | e4=0,0,56.25,64.5 + 110,0,56.25,31 | e2=0,0,8,12 | e5=56.25,0,43.75,64.5 + 166.25,0,43.75,31 | e7=62.25,0,37.75,32.5 | e8=62.25,0,37.75,31.5 | e6=62.25,0,8,12 | e10=62.25,32.5,37.75,32 + 172.25,0,37.75,31 | e11=62.25,32.5,37.75,32 + 172.25,0,37.75,30 | e9=62.25,32.5,8,12 | e13=110,32,100,32.5 | e14=110,32,100,31.5 | e12=110,32,8,12 | e16=220,0,100,17.5 | e17=220,0,42,16.5 | e15=220,0,8,12 | e19=220,17.5,100,17.5 | e20=220,17.5,32,16.5 | e18=220,17.5,8,12 | e22=220,35,100,17.5 | e23=220,35,42,16.5 | e21=220,35,8,12 | Y=0,64.5,400,1",
        },
        .{
            .what = "a menu, 360",
            .in = "",
            .page =
            \\<div style="width:390px"><div t=e1 style="columns:5;column-gap:10px;"><div t=e3 style="display:flex;"><span t=e4 style=""><span t=e2>AA AAA AAAA AA</span></span></div><div t=e6 style="display:flex;"><span t=e7 style=""><span t=e5>AAAAA AAA</span></span></div><div t=e9 style="display:flex;"><span t=e10 style=""><span t=e8>AAA</span></span></div><div t=e12 style="display:flex;"><span t=e13 style=""><span t=e11>AAAA</span></span></div><div t=e15 style="display:flex;"><span t=e16 style=""><span t=e14>AA</span></span></div><div t=e18 style="display:flex;"><span t=e19 style=""><span t=e17>A</span></span></div><div t=e21 style="display:flex;"><span t=e22 style=""><span t=e20>AA</span></span></div><div t=e24 style="display:flex;"><span t=e25 style=""><span t=e23>AAAA</span></span></div><div t=e27 style="display:flex;"><span t=e28 style=""><span t=e26>AAAAA AAA</span></span></div><div t=e30 style="display:flex;"><span t=e31 style=""><span t=e29>AA AAA AAAA AA</span></span></div><div t=e33 style="display:flex;"><span t=e34 style=""><span t=e32>AA AAA AAAA AA</span></span></div><div t=e36 style="display:flex;"><span t=e37 style=""><span t=e35>AA AA</span></span></div><div t=e39 style="display:flex;"><span t=e40 style=""><span t=e38>AAA AA AA</span></span></div><div t=e42 style="display:flex;"><span t=e43 style=""><span t=e41>A</span></span></div><div t=e45 style="display:flex;"><span t=e46 style=""><span t=e44>A</span></span></div></div></div><div t=Y style="height:1px"></div>
            ,
            .browser = "e1=0,0,390,50 | e3=0,0,70,20 | e4=0,0,70,20 | e2=0,0,60,10 + 0,10,70,10 | e6=0,20,70,20 | e7=0,20,70,20 | e5=0,20,50,10 + 0,30,30,10 | e9=0,40,70,10 | e10=0,40,30,10 | e8=0,40,30,10 | e12=80,0,70,10 | e13=80,0,40,10 | e11=80,0,40,10 | e15=80,10,70,10 | e16=80,10,20,10 | e14=80,10,20,10 | e18=80,20,70,10 | e19=80,20,10,10 | e17=80,20,10,10 | e21=80,30,70,10 | e22=80,30,20,10 | e20=80,30,20,10 | e24=80,40,70,10 | e25=80,40,40,10 | e23=80,40,40,10 | e27=160,0,70,20 | e28=160,0,70,20 | e26=160,0,50,10 + 160,10,30,10 | e30=160,20,70,20 | e31=160,20,70,20 | e29=160,20,60,10 + 160,30,70,10 | e33=240,0,70,20 | e34=240,0,70,20 | e32=240,0,60,10 + 240,10,70,10 | e36=240,20,70,10 | e37=240,20,50,10 | e35=240,20,50,10 | e39=240,30,70,20 | e40=240,30,70,20 | e38=240,30,60,10 + 240,40,20,10 | e42=320,0,70,10 | e43=320,0,10,10 | e41=320,0,10,10 | e45=320,10,70,10 | e46=320,10,10,10 | e44=320,10,10,10 | Y=0,50,400,1",
        },
        .{
            .what = "a menu, 430",
            .in = "",
            .page =
            \\<div style="width:400px"><div t=e1 style="column-width:90px;column-gap:20px;padding:0 12px;line-height:20px;"><div t=e2 style="display:inline-block;width:100%;border-bottom:1px solid;"><span t=e3 style="">AAA AA AA</span></div><div t=e4 style="display:inline-block;width:100%;border-bottom:1px solid;"><span t=e5 style="">AAA</span></div><div t=e6 style="display:inline-block;width:100%;border-bottom:1px solid;"><span t=e7 style="">AA AA</span></div><div t=e8 style="display:inline-block;width:100%;border-bottom:1px solid;"><span t=e9 style="">AA AAA AAAA AA</span></div><div t=e10 style="display:inline-block;width:100%;border-bottom:1px solid;"><span t=e11 style="">AA AAA AAAA AA</span></div></div></div><div t=Y style="height:1px"></div>
            ,
            .browser = "e1=0,0,400,62 | e2=12,0,112,21 | e3=12,5,90,10 | e4=12,21,112,21 | e5=12,26,30,10 | e6=144,0,112,21 | e7=144,5,50,10 | e8=144,21,112,41 | e9=144,26,110,10 + 144,46,20,10 | e10=276,0,112,41 | e11=276,5,110,10 + 276,25,20,10 | Y=0,62,400,1",
        },
        .{
            .what = "a menu, 570",
            .in = "",
            .page =
            \\<div style="width:320px"><div t=e1 style="columns:3;column-gap:32px;line-height:1.5;"><div t=e3 style="display:flex;margin-top:6px;"><span t=e4 style="display:block;"><span t=e2>A</span></span></div><div t=e6 style="display:flex;margin-top:6px;"><span t=e7 style="display:block;"><span t=e5>AAA</span></span></div><div t=e9 style="display:flex;margin-top:6px;"><span t=e10 style="display:block;"><span t=e8>A</span></span></div><div t=e12 style="display:flex;margin-top:6px;"><span t=e13 style="display:block;"><span t=e11>AAAA</span></span></div><div t=e15 style="display:flex;margin-top:6px;"><span t=e16 style="display:block;"><span t=e14>AAAAA AAA</span></span></div><div t=e18 style="display:flex;margin-top:6px;"><span t=e19 style="display:block;"><span t=e17>AAA</span></span></div></div></div><div t=Y style="height:1px"></div>
            ,
            .browser = "e1=0,0,320,51 | e3=0,6,85.328,15 | e4=0,6,10,15 | e2=0,8.5,10,10 | e6=0,27,85.328,15 | e7=0,27,30,15 | e5=0,29.5,30,10 | e9=117.328,0,85.328,15 | e10=117.328,0,10,15 | e8=117.328,2.5,10,10 | e12=117.328,21,85.328,15 | e13=117.328,21,40,15 | e11=117.328,23.5,40,10 | e15=234.672,0,85.328,30 | e16=234.672,0,85.328,30 | e14=234.672,2.5,50,10 + 234.672,17.5,30,10 | e18=234.672,36,85.328,15 | e19=234.672,36,30,15 | e17=234.672,38.5,30,10 | Y=0,51,400,1",
        },
        .{
            .what = "a menu, 634",
            .in = "",
            .page =
            \\<div style="width:400px"><div t=e1 style="columns:2;column-gap:20px;padding:5px 0;line-height:1.5;"><div t=e2 style="display:flex;margin-bottom:4px;"><span t=e3 style="display:block;">AAAAA AAA</span><div t=e4 style="padding-left:12px"><div t=e5 style="display:flex;margin-bottom:4px;"><span t=e6 style="display:block;">AAAAA AAA</span></div><div t=e7 style="display:flex;margin-bottom:4px;"><span t=e8 style="display:block;">A</span></div><div t=e9 style="display:flex;margin-bottom:4px;"><span t=e10 style="display:block;">AA AA</span></div></div></div><div t=e11 style="display:flex;margin-bottom:4px;"><span t=e12 style="display:block;">AAAA</span></div></div></div><div t=Y style="height:1px"></div>
            ,
            .browser = "e1=0,0,400,59 | e2=0,5,190,49 + 210,5,190,23 | e3=0,5,89,49 + 210,5,89,23 | e4=89,5,101,49 + 299,5,101,23 | e5=101,5,89,30 | e6=101,5,89,30 | e7=101,39,89,15 | e8=101,39,10,15 | e9=311,5,89,15 | e10=311,5,50,15 | e11=210,32,190,15 | e12=210,32,40,15 | Y=0,59,400,1",
        },
        .{
            .what = "a menu, 678",
            .in = "",
            .page =
            \\<div style="width:390px"><div t=e1 style="columns:5;column-gap:20px;max-height:60px;line-height:16px;"><div t=e2 style=""><div t=e3 style="margin:0 0 0px;">A</div><div t=e4><div t=e5 style="display:flex;padding:2px 0;"><span t=e6 style="display:block;padding:3px 6px;">AAAAA AAA</span></div><div t=e7 style="display:flex;padding:2px 0;"><span t=e8 style="display:block;padding:3px 6px;">AA AAA AAAA AA</span></div><div t=e9 style="display:flex;padding:2px 0;"><span t=e10 style="display:block;padding:3px 6px;">AAAAA AAA</span></div><div t=e11 style="display:flex;padding:2px 0;"><span t=e12 style="display:block;padding:3px 6px;">AA AA</span></div><div t=e13 style="display:flex;padding:2px 0;"><span t=e14 style="display:block;padding:3px 6px;">AAAA</span></div></div></div><div t=e15 style="break-inside:avoid;margin-bottom:10px;"><div t=e16 style="margin:0 0 0px;">A</div><div t=e17><div t=e18 style="display:flex;padding:2px 0;"><span t=e19 style="display:block;padding:3px 6px;">AA AA</span></div><div t=e20 style="display:flex;padding:2px 0;"><span t=e21 style="display:block;padding:3px 6px;">A</span></div><div t=e22 style="display:flex;padding:2px 0;"><span t=e23 style="display:block;padding:3px 6px;">AA AA</span></div></div></div><div t=e24 style=""><div t=e25 style="margin:0 0 8px;">AA</div><div t=e26><div t=e27 style="display:flex;padding:2px 0;"><span t=e28 style="display:block;padding:3px 6px;">A</span></div></div></div></div></div><div t=Y style="height:1px"></div>
            ,
            .browser = "e1=0,0,390,60 | e2=0,0,62,60 + 82,0,62,60 + 164,0,62,60 + 246,0,62,60 + 328,0,62,52 | e3=0,0,62,16 | e4=0,16,62,44 + 82,0,62,60 + 164,0,62,60 + 246,0,62,60 + 328,0,62,52 | e5=0,16,62,42 | e6=0,18,62,38 | e7=82,0,62,60 + 164,0,62,37 | e8=82,2,62,58 + 164,0,62,35 | e9=246,0,62,42 | e10=246,2,62,38 | e11=328,0,62,26 | e12=328,2,62,22 | e13=328,26,62,26 | e14=328,28,52,22 | e15=410,0,62,60 + 492,0,62,52 | e16=410,0,62,16 | e17=410,16,62,44 + 492,0,62,52 | e18=410,16,62,26 | e19=410,18,62,22 | e20=492,0,62,26 | e21=492,2,22,22 | e22=492,26,62,26 | e23=492,28,62,22 | e24=574,0,62,50 | e25=574,0,62,16 | e26=574,24,62,26 | e27=574,24,62,26 | e28=574,26,22,22 | Y=0,60,400,1",
        },
        .{
            .what = "a menu, 682",
            .in = "",
            .page =
            \\<div style="width:320px"><div t=e1 style="columns:5;column-gap:32px;height:0px;padding:8px;line-height:16px;"><div t=e2 style="break-inside:avoid;"><span t=e3 style="display:block;">AA AA</span></div><div t=e4 style="break-inside:avoid;"><span t=e5 style="display:block;">AA</span></div><div t=e6 style="break-inside:avoid;"><span t=e7 style="display:block;">AA AA</span></div><div t=e8 style="break-inside:avoid;"><span t=e9 style="display:block;">A</span></div><div t=e10 style="break-inside:avoid;"><span t=e11 style="display:block;">AA AA</span></div><div t=e12 style="break-inside:avoid;"><span t=e13 style="display:block;">AAA</span></div><div t=e14 style="break-inside:avoid;"><span t=e15 style="display:block;">AAA</span></div><div t=e16 style="break-inside:avoid;"><span t=e17 style="display:block;">AAA AA AA</span></div><div t=e18 style="break-inside:avoid;"><span t=e19 style="display:block;">AAAA</span></div></div></div><div t=Y style="height:1px"></div>
            ,
            .browser = "e1=0,0,320,16 | e2=8,8,35.188,16 + 75.203,8,35.188,16 | e3=8,8,35.188,16 + 75.203,8,35.188,16 | e4=142.406,8,35.188,16 | e5=142.406,8,35.188,16 | e6=209.594,8,35.188,16 + 276.797,8,35.188,16 | e7=209.594,8,35.188,16 + 276.797,8,35.188,16 | e8=344,8,35.188,16 | e9=344,8,35.188,16 | e10=411.203,8,35.188,16 + 478.406,8,35.188,16 | e11=411.203,8,35.188,16 + 478.406,8,35.188,16 | e12=545.594,8,35.188,16 | e13=545.594,8,35.188,16 | e14=612.797,8,35.188,16 | e15=612.797,8,35.188,16 | e16=680,8,35.188,16 + 747.203,8,35.188,16 + 814.406,8,35.188,16 | e17=680,8,35.188,16 + 747.203,8,35.188,16 + 814.406,8,35.188,16 | e18=881.594,8,35.188,16 | e19=881.594,8,35.188,16 | Y=0,16,400,1",
        },
        .{
            .what = "a menu, 691",
            .in = "",
            .page =
            \\<div style="width:390px"><div t=e1 style="columns:4;column-gap:0;height:150px;line-height:1.5;"><div t=e2 style="margin-bottom:12px;"><div t=e3 style="margin:0 0 4px;break-after:avoid;">AAAAA AAA</div><div t=e4><div t=e6 style="display:flex;border-bottom:1px solid;"><span t=e7 style="display:flex;align-items:center;padding:4px 6px;"><i t=e5 style="display:inline-block;width:8px;height:8px;margin-right:4px"></i>AA AAA AAAA AA</span></div><div t=e9 style="display:flex;border-bottom:1px solid;"><span t=e10 style="display:flex;align-items:center;padding:4px 6px;"><i t=e8 style="display:inline-block;width:8px;height:12px;margin-right:4px"></i>A</span></div></div></div><div t=e11 style="margin-bottom:12px;"><div t=e12 style="margin:0 0 0px;">AAA AA AA</div><div t=e13><div t=e15 style="display:flex;border-bottom:1px solid;"><span t=e16 style="display:flex;align-items:center;padding:4px 6px;"><i t=e14 style="display:inline-block;width:8px;height:8px;margin-right:4px"></i>AAA</span></div><div t=e18 style="display:flex;border-bottom:1px solid;"><span t=e19 style="display:flex;align-items:center;padding:4px 6px;"><i t=e17 style="display:inline-block;width:8px;height:8px;margin-right:4px"></i>AAA</span></div></div></div></div></div><div t=Y style="height:1px"></div>
            ,
            .browser = "e1=0,0,390,150 | e2=0,0,97.5,58 + 97.5,0,97.5,24 | e3=0,0,97.5,15 | e4=0,19,97.5,39 + 97.5,0,97.5,24 | e6=0,19,97.5,39 | e7=0,19,97.5,38 | e5=6,34,4.406,8 | e9=97.5,0,97.5,24 | e10=97.5,0,34,23 | e8=103.5,5.5,8,12 | e11=97.5,36,97.5,22 + 195,0,97.5,48 | e12=97.5,36,97.5,15 | e13=195,0,97.5,48 | e15=195,0,97.5,24 | e16=195,0,54,23 | e14=201,7.5,8,8 | e18=195,24,97.5,24 | e19=195,24,54,23 | e17=201,31.5,8,8 | Y=0,150,400,1",
        },
        .{
            .what = "a menu, 719",
            .in = "",
            .page =
            \\<div style="width:200px"><div t=e1 style="columns:4;column-gap:10px;"><div t=e2 style="display:flex;margin-bottom:4px;"><span t=e3 style="display:block;padding:3px 6px;">AA</span></div><div t=e4 style="display:flex;margin-bottom:4px;"><span t=e5 style="display:block;padding:3px 6px;">AA</span></div><div t=e6 style="display:flex;margin-bottom:4px;"><span t=e7 style="display:block;padding:3px 6px;">AAAAA AAA</span></div><div t=e8 style="display:flex;margin-bottom:4px;"><span t=e9 style="display:block;padding:3px 6px;">AA</span></div><div t=e10 style="display:flex;margin-bottom:4px;"><span t=e11 style="display:block;padding:3px 6px;">AA</span></div><div t=e12 style="display:flex;margin-bottom:4px;"><span t=e13 style="display:block;padding:3px 6px;">AAA AA AA</span></div><div t=e14 style="display:flex;margin-bottom:4px;"><span t=e15 style="display:block;padding:3px 6px;">A</span></div><div t=e16 style="display:flex;margin-bottom:4px;"><span t=e17 style="display:block;padding:3px 6px;">AAA</span></div><div t=e18 style="display:flex;margin-bottom:4px;"><span t=e19 style="display:block;padding:3px 6px;">AA</span></div><div t=e20 style="display:flex;margin-bottom:4px;"><span t=e21 style="display:block;padding:3px 6px;">AAAA</span></div></div></div><div t=Y style="height:1px"></div>
            ,
            .browser = "e1=0,0,200,63 | e2=0,0,42.5,16 | e3=0,0,32,16 | e4=0,20,42.5,16 | e5=0,20,32,16 | e6=0,40,42.5,23 + 52.5,0,42.5,13 | e7=0,40,62,23 + 52.5,0,62,13 | e8=52.5,17,42.5,16 | e9=52.5,17,32,16 | e10=52.5,37,42.5,16 | e11=52.5,37,32,16 | e12=105,0,42.5,36 | e13=105,0,42.5,36 | e14=105,40,42.5,16 | e15=105,40,22,16 | e16=157.5,0,42.5,16 | e17=157.5,0,42,16 | e18=157.5,20,42.5,16 | e19=157.5,20,32,16 | e20=157.5,40,42.5,16 | e21=157.5,40,52,16 | Y=0,63,400,1",
        },
        .{
            .what = "a menu, 764",
            .in = "",
            .page =
            \\<div style="width:320px"><div t=e1 style="columns:4;column-gap:20px;"><div t=e3 style="display:flex;padding:2px 0;"><span t=e4 style="display:inline-block;padding:2px;"><span t=e2>AAA AA AA</span></span></div><div t=e6 style="display:flex;padding:2px 0;"><span t=e7 style="display:inline-block;padding:2px;"><span t=e5>AA</span></span></div><div t=e9 style="display:flex;padding:2px 0;"><span t=e10 style="display:inline-block;padding:2px;"><span t=e8>AA AAA AAAA AA</span></span></div></div></div><div t=Y style="height:1px"></div>
            ,
            .browser = "e1=0,0,320,28 | e3=0,0,65,28 | e4=0,2,65,24 | e2=2,4,60,10 + 2,14,20,10 | e6=85,0,65,18 | e7=85,2,24,14 | e5=87,4,20,10 | e9=170,0,65,28 + 255,0,65,14 | e10=170,2,65,26 + 255,0,65,12 | e8=172,4,60,10 + 172,14,40,10 + 257,0,20,10 | Y=0,28,400,1",
        },
    });
}

test "an item on a line of a flex container goes on alone where it begins below that, and the rows of a grid are its areas (CSS Flexbox 1 10, CSS Grid 2 12)" {
    // Of 13 pages the three are alike on 2; Chrome and Firefox on 8 more, Firefox and Safari on 1.
    try test_page.expectPieces(&.{
        .{
            .what = "an item with a margin in a second line",
            .in = "",
            .page =
            \\<div t=m style="columns:3;column-fill:auto;height:60px;width:300px;column-gap:0"><div t=f style="display:flex;flex-wrap:wrap"><div t=a style="height:40px;width:80px"></div><div t=b style="height:30px;width:40px;margin-top:15px;overflow:hidden"></div><div t=d style="height:10px;width:40px"></div></div></div>
            ,
            .browser = "m=0,0,300,60 | f=0,0,100,60 + 100,0,100,30 | a=0,0,80,40 | b=100,0,40,30 | d=40,40,40,10",
        },
        .{
            .what = "an item with no margin in a second line",
            .in = "",
            .page =
            \\<div t=m style="columns:3;column-fill:auto;height:60px;width:300px;column-gap:0"><div t=f style="display:flex;flex-wrap:wrap"><div t=a style="height:40px;width:80px"></div><div t=b style="height:30px;width:40px;overflow:hidden"></div><div t=d style="height:10px;width:40px"></div></div></div>
            ,
            .browser = "m=0,0,300,60 | f=0,0,100,60 + 100,0,100,30 | a=0,0,80,40 | b=100,0,40,30 | d=140,0,40,10",
        },
        .{
            .what = "an item with a margin in the first line, below a box",
            .in = "",
            .page =
            \\<div t=m style="columns:3;column-fill:auto;height:60px;width:300px;column-gap:0"><div t=z style="height:30px"></div><div t=f style="display:flex"><div t=b style="height:30px;width:40px;margin-top:15px;overflow:hidden"></div><div t=d style="height:10px;width:40px"></div></div></div>
            ,
            .browser = "m=0,0,300,60 | z=0,0,100,30 | f=0,30,100,30 + 100,0,100,30 | b=100,0,40,30 | d=40,30,40,10",
        },
        .{
            .what = "an item at the end of a line, below a box",
            .in = "",
            .page =
            \\<div t=m style="columns:3;column-fill:auto;height:60px;width:300px;column-gap:0"><div t=z style="height:30px"></div><div t=f style="display:flex;height:50px"><div t=b style="height:20px;width:40px;align-self:flex-end;overflow:hidden"></div><div t=d style="height:10px;width:40px"></div></div></div>
            ,
            .browser = "m=0,0,300,60 | z=0,0,100,30 | f=0,30,100,30 + 100,0,100,20 | b=100,0,40,20 | d=40,30,40,10",
        },
        .{
            .what = "an item in the middle of a line, below a box",
            .in = "",
            .page =
            \\<div t=m style="columns:3;column-fill:auto;height:60px;width:300px;column-gap:0"><div t=z style="height:30px"></div><div t=f style="display:flex;align-items:center"><div t=b style="height:20px;width:40px;overflow:hidden"></div><div t=d style="height:50px;width:40px"></div></div></div>
            ,
            .browser = "m=0,0,300,60 | z=0,0,100,30 | f=0,30,100,30 + 100,0,100,20 | b=100,0,40,20 | d=40,30,40,30 + 140,0,40,20",
        },
        .{
            .what = "an item of a grid with a margin",
            .in = "",
            .page =
            \\<div t=m style="columns:3;column-fill:auto;height:60px;width:300px;column-gap:0"><div t=z style="height:30px"></div><div t=f style="display:grid;grid-template-columns:40px 40px"><div t=b style="height:20px;margin-top:15px;overflow:hidden"></div><div t=d style="height:10px"></div></div></div>
            ,
            .browser = "m=0,0,300,60 | z=0,0,100,30 | f=100,0,100,35 | b=100,15,40,20 | d=140,0,40,10",
        },
        .{
            .what = "an item of a grid at the end of its area",
            .in = "",
            .page =
            \\<div t=m style="columns:3;column-fill:auto;height:60px;width:300px;column-gap:0"><div t=z style="height:30px"></div><div t=f style="display:grid;grid-template-columns:40px 40px"><div t=b style="height:20px;align-self:end;overflow:hidden"></div><div t=d style="height:50px"></div></div></div>
            ,
            .browser = "m=0,0,300,60 | z=0,0,100,30 | f=100,0,100,50 | b=100,30,40,20 | d=140,0,40,50",
        },
        .{
            .what = "an item with a margin that is to be kept together",
            .in = "",
            .page =
            \\<div t=m style="columns:3;column-fill:auto;height:60px;width:300px;column-gap:0"><div t=z style="height:30px"></div><div t=f style="display:flex"><div t=b style="width:40px;margin-top:15px;break-inside:avoid"><div t=p style="height:10px"></div><div t=q style="height:10px"></div></div><div t=d style="height:10px;width:40px"></div></div></div>
            ,
            .browser = "m=0,0,300,60 | z=0,0,100,30 | f=0,30,100,30 + 100,0,100,20 | b=100,0,40,20 | p=100,0,40,10 | q=100,10,40,10 | d=40,30,40,10",
        },
        .{
            .what = "two items with margins",
            .in = "",
            .page =
            \\<div t=m style="columns:3;column-fill:auto;height:60px;width:300px;column-gap:0"><div t=z style="height:30px"></div><div t=f style="display:flex"><div t=b style="height:30px;width:40px;margin-top:15px;overflow:hidden"></div><div t=d style="height:10px;width:40px;margin-top:5px"></div></div></div>
            ,
            .browser = "m=0,0,300,60 | z=0,0,100,30 | f=0,30,100,30 + 100,0,100,30 | b=100,0,40,30 | d=40,35,40,10",
        },
        .{
            .what = "a second line, all with margins",
            .in = "",
            .page =
            \\<div t=m style="columns:3;column-fill:auto;height:60px;width:300px;column-gap:0"><div t=f style="display:flex;flex-wrap:wrap"><div t=a style="height:40px;width:80px"></div><div t=b style="height:30px;width:40px;margin-top:15px;overflow:hidden"></div><div t=d style="height:10px;width:40px;margin-top:5px"></div></div></div>
            ,
            .browser = "m=0,0,300,60 | f=0,0,100,60 + 100,0,100,30 | a=0,0,80,40 | b=100,0,40,30 | d=40,45,40,10",
        },
        .{
            .what = "two lines that overlap",
            .in = "",
            .page =
            \\<div t=m style="columns:3;column-fill:auto;height:60px;width:300px;column-gap:0"><div t=f style="display:flex;flex-wrap:wrap;align-items:flex-start"><div t=a style="height:50px;width:40px"></div><div t=b style="height:20px;width:40px"></div><div t=c style="height:30px;width:40px;margin-top:-10px"></div><div t=d style="height:30px;width:40px"></div></div></div>
            ,
            .browser = "m=0,0,300,60 | f=0,0,100,60 + 100,0,100,20 | a=0,0,40,50 | b=40,0,40,20 | c=0,40,40,20 + 100,0,40,10 | d=40,50,40,10 + 140,0,40,20",
        },
        .{
            .what = "lines from below",
            .in = "",
            .page =
            \\<div t=m style="columns:3;column-fill:auto;height:60px;width:300px;column-gap:0"><div t=f style="display:flex;flex-wrap:wrap-reverse"><div t=a style="height:40px;width:80px"></div><div t=b style="height:30px;width:40px;margin-top:15px;overflow:hidden"></div><div t=d style="height:10px;width:40px"></div></div></div>
            ,
            .browser = "m=0,0,300,60 | f=0,0,100,60 + 100,0,100,25 | a=0,45,80,15 + 100,0,80,25 | b=0,15,40,30 | d=40,35,40,10",
        },
        .{
            .what = "lines from the right",
            .in = "",
            .page =
            \\<div t=m style="columns:3;column-fill:auto;height:60px;width:300px;column-gap:0"><div t=f style="display:flex;flex-wrap:wrap;flex-direction:row-reverse"><div t=a style="height:40px;width:60px"></div><div t=b style="height:30px;width:60px;margin-top:15px;overflow:hidden"></div><div t=d style="height:10px;width:40px"></div></div></div>
            ,
            .browser = "m=0,0,300,60 | f=0,0,100,60 + 100,0,100,30 | a=40,0,60,40 | b=140,0,60,30 | d=0,40,40,10",
        },
    });
}

test "a list item, an editing host and a box in an inline box that have no line of their own (CSS Lists 3 3.5, CSS 2 9.2.1.1)" {
    // Of 19 pages the three are alike on 16; Chrome and Firefox on 2 more, Firefox and Safari on 1.
    try test_page.expectPieces(&.{
        .{
            .what = "a list item with nothing in it",
            .in = "",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px"><div t=a style="display:list-item"></div></div>
            ,
            .browser = "c=0,0,200,10 | a=0,0,100,10",
        },
        .{
            .what = "three of them",
            .in = "",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px"><div t=a style="display:list-item"></div><div t=b style="display:list-item"></div><div t=d style="display:list-item"></div></div>
            ,
            .browser = "c=0,0,200,20 | a=0,0,100,10 | b=0,10,100,10 | d=100,0,100,10",
        },
        .{
            .what = "with a height at the least",
            .in = "",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px"><div t=a style="display:list-item;min-height:30px"></div><div t=b style="display:list-item"></div></div>
            ,
            .browser = "c=0,0,200,20 | a=0,0,100,20 + 100,0,100,10 | b=100,10,100,10",
        },
        .{
            .what = "with nothing but a positioned box",
            .in = "",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px"><div t=a style="display:list-item;position:relative"><i t=p style="position:absolute;height:5px;width:5px"></i></div><div t=b style="display:list-item"></div><div t=d style="display:list-item"></div></div>
            ,
            .browser = "c=0,0,200,20 | a=0,0,100,10 | p=0,0,5,5 | b=0,10,100,10 | d=100,0,100,10",
        },
        .{
            .what = "with a float alone",
            .in = "",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px"><div t=a style="display:list-item"><i t=p style="float:left;height:15px;width:5px"></i></div><div t=b style="display:list-item"></div><div t=d style="display:list-item"></div></div>
            ,
            .browser = "c=0,0,200,20 | a=0,0,100,10 | p=0,0,5,15 | b=0,10,100,10 | d=100,0,100,10",
        },
        .{
            .what = "at the end of a column that has room for a half of it",
            .in = "",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;height:15px;column-fill:auto"><div t=z style="height:10px"></div><div t=a style="display:list-item"></div><div t=b style="display:list-item"></div></div>
            ,
            .browser = "c=0,0,200,15 | z=0,0,100,10 | a=100,0,100,10 | b=200,0,100,10",
        },
        .{
            .what = "a list in a list",
            .in = "",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px"><div t=a style="display:list-item"><div t=u style="padding-left:10px"><div t=b style="display:list-item"></div><div t=d style="display:list-item">AA</div></div></div></div>
            ,
            .browser = "c=0,0,200,10 | a=0,0,100,10 + 100,0,100,10 | u=0,0,100,10 + 100,0,100,10 | b=10,0,90,10 | d=110,0,90,10",
        },
        .{
            .what = "an empty list item has the line of its marker",
            .in = "line-height:20px",
            .page =
            \\<div t=u><div t=a style="display:list-item"></div><div t=b style="display:list-item">B</div></div>
            ,
            .browser = "u=0,0,400,40 | a=0,0,400,20 | b=0,20,400,20",
        },
        .{
            .what = "... but not one that is a container of columns",
            .in = "line-height:20px",
            .page =
            \\<div t=u><div t=a style="display:list-item;columns:2"></div><div t=b style="display:list-item">B</div></div>
            ,
            .browser = "u=0,0,400,20 | a=0,0,400,0 | b=0,0,400,20",
        },
        .{
            .what = "... by the width of these",
            .in = "line-height:20px",
            .page =
            \\<div t=u><div t=a style="display:list-item;column-width:50px"></div><div t=b style="display:list-item">B</div></div>
            ,
            .browser = "u=0,0,400,20 | a=0,0,400,0 | b=0,0,400,20",
        },
        .{
            .what = "... with an empty box in it",
            .in = "line-height:20px",
            .page =
            \\<div t=u><div t=a style="display:list-item;columns:2"><div t=d></div></div><div t=b style="display:list-item">B</div></div>
            ,
            .browser = "u=0,0,400,20 | a=0,0,400,0 | d=0,0,195,0 | b=0,0,400,20",
        },
        .{
            .what = "... with a line in it",
            .in = "line-height:20px",
            .page =
            \\<div t=u><div t=a style="display:list-item;columns:2"><div t=d>D</div></div><div t=b style="display:list-item">B</div></div>
            ,
            .browser = "u=0,0,400,40 | a=0,0,400,20 | d=0,0,195,20 | b=0,20,400,20",
        },
        .{
            .what = "an empty list item in columns",
            .in = "line-height:20px",
            .page =
            \\<div t=o style="columns:2;column-gap:0"><div t=u><div t=a style="display:list-item"></div><div t=b style="display:list-item">B</div></div></div>
            ,
            .browser = "o=0,0,400,20 | u=0,0,200,20 + 200,0,200,20 | a=0,0,200,20 | b=200,0,200,20",
        },
        .{
            .what = "one in another",
            .in = "",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;height:20px;column-fill:auto"><span t=s><div t=a style="height:20px"></div><b t=u><div t=b></div></b><b t=v><div t=d style="height:20px"></div></b></span></div>
            ,
            .browser = "c=0,0,200,20 | s=0,0,0,0 + 0,0,100,20 + 0,20,0,0 + 0,20,100,0 + 0,20,0,0 + 100,0,100,20 + 100,20,0,0 | a=0,0,100,20 | u=0,20,0,0 + 0,20,100,0 + 0,20,0,0 | b=0,20,100,0 | v=0,20,0,0 + 100,0,100,20 + 100,20,0,0 | d=100,0,100,20",
        },
        .{
            .what = "a block with no height at the end of a column, in an inline box of its own",
            .in = "",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;height:20px;column-fill:auto"><span t=s><div t=a style="height:20px"></div></span><span t=u><div t=b></div></span><span t=v><div t=d style="height:20px"></div></span></div>
            ,
            .browser = "c=0,0,200,20 | s=0,0,0,0 + 0,0,100,20 + 0,20,0,0 | a=0,0,100,20 | u=0,20,0,0 + 0,20,100,0 + 0,20,0,0 | b=0,20,100,0 | v=0,20,0,0 + 100,0,100,20 + 100,20,0,0 | d=100,0,100,20",
        },
        .{
            .what = "lines behind a block in a block",
            .in = "",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;height:50px;column-fill:auto"><div t=a><div t=d><div t=e>A<br>A</div>A<br>A</div>A<br>A<br>A<br>A</div></div>
            ,
            .browser = "c=0,0,200,50 | a=0,0,100,50 + 100,0,100,40 | d=0,0,100,40 | e=0,0,100,20",
        },
        .{
            .what = "the lines behind a block in an inline box are lines of their own, and a break may be above them",
            .in = "line-height:12px",
            .page =
            \\<div t=c style="columns:3 90px;column-gap:10px;width:640px"><span><section t=s><div t=d style="height:12px"></div></section>uuuu vvvv wwww xxxx yyyy zzzz l m n o p q r s t</span></div>
            ,
            .browser = "c=0,0,640,24 | s=0,0,206.656,12 | d=0,0,206.656,12",
        },
        .{
            .what = "... behind lines",
            .in = "line-height:12px",
            .page =
            \\<div t=c style="columns:3 90px;column-gap:10px;width:640px"><span><section t=s style="columns:2">AA</section>uuuu vvvv wwww xxxx yyyy zzzz l m n o p q r s t</span></div>
            ,
            .browser = "c=0,0,640,24 | s=0,0,206.656,12",
        },
        .{
            .what = "... in a box",
            .in = "line-height:12px",
            .page =
            \\<div t=c style="columns:3 90px;column-gap:10px;width:640px"><span><section t=s style="">AA</section>uuuu vvvv wwww xxxx yyyy zzzz l m n o p q r s t</span></div>
            ,
            .browser = "c=0,0,640,24 | s=0,0,206.656,12",
        },
    });
}

test "the lines of a box are counted together, with a block in an inline box between them as one of them (CSS Fragmentation 3 3.3, CSS 2 9.2.1.1)" {
    // Of 38 pages the three are alike on 31; Firefox and Safari on 7 more.
    try test_page.expectPieces(&.{
        .{
            .what = "four lines, an empty block, 1 lines",
            .in = "line-height:12px",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:60px;column-fill:auto"><span><b t=n1>A</b><br><b t=n2>A</b><br><b t=n3>A</b><br><b t=n4>A</b><div t=a style="height:0"></div><b t=n5>A</b></span></div>
            ,
            .browser = "c=0,0,300,60 | n1=0,1,10,10 | n2=0,13,10,10 | n3=0,25,10,10 | n4=0,37,10,10 | a=0,48,100,0 | n5=0,49,10,10",
        },
        .{
            .what = "four lines, an empty block, 3 lines",
            .in = "line-height:12px",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:60px;column-fill:auto"><span><b t=n1>A</b><br><b t=n2>A</b><br><b t=n3>A</b><br><b t=n4>A</b><div t=a style="height:0"></div><b t=n5>A</b><br><b t=n6>A</b><br><b t=n7>A</b></span></div>
            ,
            .browser = "c=0,0,300,60 | n1=0,1,10,10 | n2=0,13,10,10 | n3=0,25,10,10 | n4=0,37,10,10 | a=0,48,100,0 | n5=0,49,10,10 | n6=100,1,10,10 | n7=100,13,10,10",
        },
        .{
            .what = "four lines, an empty block, 5 lines",
            .in = "line-height:12px",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:60px;column-fill:auto"><span><b t=n1>A</b><br><b t=n2>A</b><br><b t=n3>A</b><br><b t=n4>A</b><div t=a style="height:0"></div><b t=n5>A</b><br><b t=n6>A</b><br><b t=n7>A</b><br><b t=n8>A</b><br><b t=n9>A</b></span></div>
            ,
            .browser = "c=0,0,300,60 | n1=0,1,10,10 | n2=0,13,10,10 | n3=0,25,10,10 | n4=0,37,10,10 | a=0,48,100,0 | n5=0,49,10,10 | n6=100,1,10,10 | n7=100,13,10,10 | n8=100,25,10,10 | n9=100,37,10,10",
        },
        .{
            .what = "three lines, a block, 1 lines",
            .in = "line-height:12px",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:60px;column-fill:auto"><span><b t=n1>A</b><br><b t=n2>A</b><br><b t=n3>A</b><div t=a style="height:12px"></div><b t=n4>A</b></span></div>
            ,
            .browser = "c=0,0,300,60 | n1=0,1,10,10 | n2=0,13,10,10 | n3=0,25,10,10 | a=0,36,100,12 | n4=0,49,10,10",
        },
        .{
            .what = "three lines, a block, 2 lines",
            .in = "line-height:12px",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:60px;column-fill:auto"><span><b t=n1>A</b><br><b t=n2>A</b><br><b t=n3>A</b><div t=a style="height:12px"></div><b t=n4>A</b><br><b t=n5>A</b></span></div>
            ,
            .browser = "c=0,0,300,60 | n1=0,1,10,10 | n2=0,13,10,10 | n3=0,25,10,10 | a=0,36,100,12 | n4=100,1,10,10 | n5=100,13,10,10",
        },
        .{
            .what = "three lines, a block, 3 lines",
            .in = "line-height:12px",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:60px;column-fill:auto"><span><b t=n1>A</b><br><b t=n2>A</b><br><b t=n3>A</b><div t=a style="height:12px"></div><b t=n4>A</b><br><b t=n5>A</b><br><b t=n6>A</b></span></div>
            ,
            .browser = "c=0,0,300,60 | n1=0,1,10,10 | n2=0,13,10,10 | n3=0,25,10,10 | a=0,36,100,12 | n4=0,49,10,10 | n5=100,1,10,10 | n6=100,13,10,10",
        },
        .{
            .what = "three lines, a block, 5 lines",
            .in = "line-height:12px",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:60px;column-fill:auto"><span><b t=n1>A</b><br><b t=n2>A</b><br><b t=n3>A</b><div t=a style="height:12px"></div><b t=n4>A</b><br><b t=n5>A</b><br><b t=n6>A</b><br><b t=n7>A</b><br><b t=n8>A</b></span></div>
            ,
            .browser = "c=0,0,300,60 | n1=0,1,10,10 | n2=0,13,10,10 | n3=0,25,10,10 | a=0,36,100,12 | n4=0,49,10,10 | n5=100,1,10,10 | n6=100,13,10,10 | n7=100,25,10,10 | n8=100,37,10,10",
        },
        .{
            .what = "a block, 1 lines",
            .in = "line-height:12px",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:60px;column-fill:auto"><span><div t=a style="height:48px"></div><b t=n1>A</b></span></div>
            ,
            .browser = "c=0,0,300,60 | a=0,0,100,48 | n1=0,49,10,10",
        },
        .{
            .what = "a block, 2 lines",
            .in = "line-height:12px",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:60px;column-fill:auto"><span><div t=a style="height:48px"></div><b t=n1>A</b><br><b t=n2>A</b></span></div>
            ,
            .browser = "c=0,0,300,60 | a=0,0,100,48 | n1=0,49,10,10 | n2=100,1,10,10",
        },
        .{
            .what = "a block, 2 lines, room for two",
            .in = "line-height:12px",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:60px;column-fill:auto"><span><div t=a style="height:36px"></div><b t=n1>A</b><br><b t=n2>A</b></span></div>
            ,
            .browser = "c=0,0,300,60 | a=0,0,100,36 | n1=0,37,10,10 | n2=0,49,10,10",
        },
        .{
            .what = "2 lines, a block with no room",
            .in = "line-height:12px",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:36px;column-fill:auto"><span><b t=n1>A</b><br><b t=n2>A</b><div t=a style="height:24px"></div></span></div>
            ,
            .browser = "c=0,0,300,36 | n1=0,1,10,10 | n2=0,13,10,10 | a=0,24,100,12 + 100,0,100,12",
        },
        .{
            .what = "3 lines, a block with no room",
            .in = "line-height:12px",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:48px;column-fill:auto"><span><b t=n1>A</b><br><b t=n2>A</b><br><b t=n3>A</b><div t=a style="height:24px"></div></span></div>
            ,
            .browser = "c=0,0,300,48 | n1=0,1,10,10 | n2=0,13,10,10 | n3=0,25,10,10 | a=0,36,100,12 + 100,0,100,12",
        },
        .{
            .what = "two blocks among lines (Firefox and Safari; Chrome has one line fewer in the first column, though there are enough on both sides)",
            .in = "line-height:12px",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:60px;column-fill:auto"><span><b t=n1>A</b><br><b t=n2>A</b><div t=a style="height:12px"></div><b t=n3>A</b><br><b t=n4>A</b><div t=b style="height:12px"></div><b t=n5>A</b><br><b t=n6>A</b><br><b t=n7>A</b></span></div>
            ,
            .browser = "c=0,0,300,60 | n1=0,1,10,10 | n2=0,13,10,10 | a=0,24,100,12 | n3=0,37,10,10 | n4=0,49,10,10 | b=100,0,100,12 | n5=100,13,10,10 | n6=100,25,10,10 | n7=100,37,10,10",
        },
        .{
            .what = "the block has a line",
            .in = "line-height:12px",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:60px;column-fill:auto"><span><b t=n1>A</b><br><b t=n2>A</b><br><b t=n3>A</b><div t=a style="height:12px"><b t=n4>A</b></div><b t=n5>A</b><br><b t=n6>A</b></span></div>
            ,
            .browser = "c=0,0,300,60 | n1=0,1,10,10 | n2=0,13,10,10 | n3=0,25,10,10 | a=0,36,100,12 | n4=0,37,10,10 | n5=100,1,10,10 | n6=100,13,10,10",
        },
        .{
            .what = "the block has three lines",
            .in = "line-height:12px",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:60px;column-fill:auto"><span><b t=n1>A</b><br><b t=n2>A</b><br><b t=n3>A</b><div t=a><b t=n4>A</b><br><b t=n5>A</b><br><b t=n6>A</b></div><b t=n7>A</b><br><b t=n8>A</b></span></div>
            ,
            .browser = "c=0,0,300,60 | n1=0,1,10,10 | n2=0,13,10,10 | n3=0,25,10,10 | a=0,36,100,24 + 100,0,100,12 | n4=0,37,10,10 | n5=0,49,10,10 | n6=100,1,10,10 | n7=100,13,10,10 | n8=100,25,10,10",
        },
        .{
            .what = "a caption of two lines below a box, room for one of them",
            .in = "line-height:12px",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:60px;column-fill:auto"><div t=x style="height:36px"></div><span><div t=a style="height:12px"></div><b t=n1>A</b><br><b t=n2>A</b></span></div>
            ,
            .browser = "c=0,0,300,60 | x=0,0,100,36 | a=0,36,100,12 | n1=0,49,10,10 | n2=100,1,10,10",
        },
        .{
            .what = "a caption of three lines",
            .in = "line-height:12px",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:60px;column-fill:auto"><div t=x style="height:36px"></div><span><div t=a style="height:12px"></div><b t=n1>A</b><br><b t=n2>A</b><br><b t=n3>A</b></span></div>
            ,
            .browser = "c=0,0,300,60 | x=0,0,100,36 | a=0,36,100,12 | n1=0,49,10,10 | n2=100,1,10,10 | n3=100,13,10,10",
        },
        .{
            .what = "a caption of three lines, room for two",
            .in = "line-height:12px",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:60px;column-fill:auto"><div t=x style="height:24px"></div><span><div t=a style="height:12px"></div><b t=n1>A</b><br><b t=n2>A</b><br><b t=n3>A</b></span></div>
            ,
            .browser = "c=0,0,300,60 | x=0,0,100,24 | a=0,24,100,12 | n1=0,37,10,10 | n2=100,1,10,10 | n3=100,13,10,10",
        },
        .{
            .what = "a caption of two lines, room for none",
            .in = "line-height:12px",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:60px;column-fill:auto"><div t=x style="height:48px"></div><span><div t=a style="height:12px"></div><b t=n1>A</b><br><b t=n2>A</b></span></div>
            ,
            .browser = "c=0,0,300,60 | x=0,0,100,48 | a=100,0,100,12 | n1=100,13,10,10 | n2=100,25,10,10",
        },
        .{
            .what = "four lines, an empty container of columns, two lines",
            .in = "line-height:12px",
            .page =
            \\<div t=c style="columns:4;column-gap:10px;width:640px;height:60px;column-fill:auto"><span><b t=n1>A</b><br><b t=n2>A</b><br><b t=n3>A</b><br><b t=n4>A</b><div t=a style="column-width:300px"></div><b t=n5>A</b><br><b t=n6>A</b></span></div>
            ,
            .browser = "c=0,0,640,60 | n1=0,1,10,10 | n2=0,13,10,10 | n3=0,25,10,10 | n4=0,37,10,10 | a=0,48,152.5,0 | n5=162.5,1,10,10 | n6=162.5,13,10,10",
        },
        .{
            .what = "... three lines",
            .in = "line-height:12px",
            .page =
            \\<div t=c style="columns:4;column-gap:10px;width:640px;height:60px;column-fill:auto"><span><b t=n1>A</b><br><b t=n2>A</b><br><b t=n3>A</b><br><b t=n4>A</b><div t=a style="column-width:300px"></div><b t=n5>A</b><br><b t=n6>A</b><br><b t=n7>A</b></span></div>
            ,
            .browser = "c=0,0,640,60 | n1=0,1,10,10 | n2=0,13,10,10 | n3=0,25,10,10 | n4=0,37,10,10 | a=0,48,152.5,0 | n5=0,49,10,10 | n6=162.5,1,10,10 | n7=162.5,13,10,10",
        },
        .{
            .what = "... with a box in it",
            .in = "line-height:12px",
            .page =
            \\<div t=c style="columns:4;column-gap:10px;width:640px;height:60px;column-fill:auto"><span><b t=n1>A</b><br><b t=n2>A</b><br><b t=n3>A</b><br><b t=n4>A</b><div t=a style="column-width:300px"><section t=s></section></div><b t=n5>A</b><br><b t=n6>A</b><br><b t=n7>A</b></span></div>
            ,
            .browser = "c=0,0,640,60 | n1=0,1,10,10 | n2=0,13,10,10 | n3=0,25,10,10 | n4=0,37,10,10 | a=0,48,152.5,0 | s=0,48,152.5,0 | n5=0,49,10,10 | n6=162.5,1,10,10 | n7=162.5,13,10,10",
        },
        .{
            .what = "... a formatting context",
            .in = "line-height:12px",
            .page =
            \\<div t=c style="columns:4;column-gap:10px;width:640px;height:60px;column-fill:auto"><span><b t=n1>A</b><br><b t=n2>A</b><br><b t=n3>A</b><br><b t=n4>A</b><div t=a style="display:flow-root"></div><b t=n5>A</b><br><b t=n6>A</b><br><b t=n7>A</b></span></div>
            ,
            .browser = "c=0,0,640,60 | n1=0,1,10,10 | n2=0,13,10,10 | n3=0,25,10,10 | n4=0,37,10,10 | a=0,48,152.5,0 | n5=0,49,10,10 | n6=162.5,1,10,10 | n7=162.5,13,10,10",
        },
        .{
            .what = "... a block",
            .in = "line-height:12px",
            .page =
            \\<div t=c style="columns:4;column-gap:10px;width:640px;height:60px;column-fill:auto"><span><b t=n1>A</b><br><b t=n2>A</b><br><b t=n3>A</b><br><b t=n4>A</b><div t=a style=""></div><b t=n5>A</b><br><b t=n6>A</b><br><b t=n7>A</b></span></div>
            ,
            .browser = "c=0,0,640,60 | n1=0,1,10,10 | n2=0,13,10,10 | n3=0,25,10,10 | n4=0,37,10,10 | a=0,48,152.5,0 | n5=0,49,10,10 | n6=162.5,1,10,10 | n7=162.5,13,10,10",
        },
        .{
            .what = "... and lines of another height",
            .in = "line-height:12px",
            .page =
            \\<div t=c style="columns:4;column-gap:10px;width:640px;height:60px;column-fill:auto"><b><b t=n1>A</b><br><b t=n2>A</b><br><b t=n3>A</b><br><b t=n4>A</b><div t=a style="column-width:300px;box-sizing:border-box"><section t=s></section></div><b t=n5>A</b><br><b t=n6>A</b></b><b style="line-height:15px"><b t=n7>A</b><br><b t=n8>A</b><br><b t=n9>A</b></b></div>
            ,
            .browser = "c=0,0,640,60 | n1=0,1,10,10 | n2=0,13,10,10 | n3=0,25,10,10 | n4=0,37,10,10 | a=0,48,152.5,0 | s=0,48,152.5,0 | n5=0,49,10,10 | n6=162.5,2.5,10,10 | n7=172.5,2.5,10,10 | n8=162.5,17.5,10,10 | n9=162.5,32.5,10,10",
        },
        .{
            .what = "... behind a block",
            .in = "line-height:12px",
            .page =
            \\<div t=c style="columns:4;column-gap:10px;width:640px;height:60px;column-fill:auto"><b><b t=n1>A</b><br><b t=n2>A</b><br><b t=n3>A</b><br><b t=n4>A</b><div t=a></div><b t=n5>A</b><br><b t=n6>A</b> </b><b style="line-height:15px"><span><b t=n7>A</b><br><b t=n8>A</b><br><b t=n9>A</b></span></b></div>
            ,
            .browser = "c=0,0,640,60 | n1=0,1,10,10 | n2=0,13,10,10 | n3=0,25,10,10 | n4=0,37,10,10 | a=0,48,152.5,0 | n5=0,49,10,10 | n6=162.5,2.5,10,10 | n7=182.5,2.5,10,10 | n8=162.5,17.5,10,10 | n9=162.5,32.5,10,10",
        },
        .{
            .what = "... with another block",
            .in = "line-height:12px",
            .page =
            \\<div t=c style="columns:4;column-gap:10px;width:640px;height:60px;column-fill:auto"><b><b t=n1>A</b><br><b t=n2>A</b><br><b t=n3>A</b><br><b t=n4>A</b><div t=a></div><b t=n5>A</b><br><b t=n6>A</b> </b><b style="line-height:15px"><span><p t=p style="margin:5px"></p><b t=n7>A</b><br><b t=n8>A</b><br><b t=n9>A</b></span></b></div>
            ,
            .browser = "c=0,0,640,60 | n1=0,1,10,10 | n2=0,13,10,10 | n3=0,25,10,10 | n4=0,37,10,10 | a=0,48,152.5,0 | n5=0,49,10,10 | n6=162.5,2.5,10,10 | p=167.5,20,142.5,0 | n7=162.5,22.5,10,10 | n8=325,2.5,10,10 | n9=325,17.5,10,10",
        },
        .{
            .what = "lines, an empty paragraph with margins, lines",
            .in = "line-height:12px",
            .page =
            \\<div t=c style="columns:4;column-gap:10px;width:640px;height:60px;column-fill:auto"><b><b t=n1>A</b><br><b t=n2>A</b> </b><b style="line-height:15px"><span><p t=p style="margin:5px"></p><b t=n3>A</b><br><b t=n4>A</b><br><b t=n5>A</b><br><b t=n6>A</b><br><b t=n7>A</b></span></b></div>
            ,
            .browser = "c=0,0,640,60 | n1=0,1,10,10 | n2=0,14.5,10,10 | p=5,32,142.5,0 | n3=0,34.5,10,10 | n4=162.5,2.5,10,10 | n5=162.5,17.5,10,10 | n6=162.5,32.5,10,10 | n7=162.5,47.5,10,10",
        },
        .{
            .what = "an empty block at the front, 2 lines, 36 above",
            .in = "line-height:12px",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:60px;column-fill:auto"><div t=x style="height:36px"></div><span><div t=a style="height:0"></div><b t=m2>A</b><br><b t=m3>A</b></span></div>
            ,
            .browser = "c=0,0,300,60 | x=0,0,100,36 | a=0,36,100,0 | m2=0,37,10,10 | m3=0,49,10,10",
        },
        .{
            .what = "an empty block at the front, 2 lines, 48 above",
            .in = "line-height:12px",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:60px;column-fill:auto"><div t=x style="height:48px"></div><span><div t=a style="height:0"></div><b t=m8>A</b><br><b t=m9>A</b></span></div>
            ,
            .browser = "c=0,0,300,60 | x=0,0,100,48 | a=100,0,100,0 | m8=100,1,10,10 | m9=100,13,10,10",
        },
        .{
            .what = "one line, an empty block, 2 lines",
            .in = "line-height:12px",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:60px;column-fill:auto"><div t=x style="height:36px"></div><span><b t=m15>A</b><div t=a style="height:0"></div><b t=m16>A</b><br><b t=m17>A</b></span></div>
            ,
            .browser = "c=0,0,300,60 | x=0,0,100,36 | m15=0,37,10,10 | a=0,48,100,0 | m16=0,49,10,10 | m17=100,1,10,10",
        },
        .{
            .what = "one line, a block, 2 lines",
            .in = "line-height:12px",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:60px;column-fill:auto"><div t=x style="height:36px"></div><span><b t=m24>A</b><div t=a style="height:12px"></div><b t=m25>A</b><br><b t=m26>A</b></span></div>
            ,
            .browser = "c=0,0,300,60 | x=0,0,100,36 | m24=0,37,10,10 | a=0,48,100,12 | m25=100,1,10,10 | m26=100,13,10,10",
        },
        .{
            .what = "1 lines, a block that asks for no break before it",
            .in = "line-height:12px",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:60px;column-fill:auto"><div t=x style="height:24px"></div><span><b t=m31>A</b><div t=a style="height:12px;break-before:avoid"></div><b t=m32>A</b></span></div>
            ,
            .browser = "c=0,0,300,60 | x=0,0,100,24 | m31=0,25,10,10 | a=0,36,100,12 | m32=0,49,10,10",
        },
        .{
            .what = "2 lines, a block that asks for no break before it: they go along with it (Chrome parts them there, and for Firefox and Safari one line is enough below it)",
            .in = "line-height:12px",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:60px;column-fill:auto"><div t=x style="height:24px"></div><span><b t=m33>A</b><br><b t=m34>A</b><div t=a style="height:12px;break-before:avoid"></div><b t=m35>A</b></span></div>
            ,
            .browser = "c=0,0,300,60 | x=0,0,100,24 | m33=100,1,10,10 | m34=100,13,10,10 | a=100,24,100,12 | m35=100,37,10,10",
        },
        .{
            .what = "3 lines, a block that asks for no break before it",
            .in = "line-height:12px",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:60px;column-fill:auto"><div t=x style="height:24px"></div><span><b t=m36>A</b><br><b t=m37>A</b><br><b t=m38>A</b><div t=a style="height:12px;break-before:avoid"></div><b t=m39>A</b></span></div>
            ,
            .browser = "c=0,0,300,60 | x=0,0,100,24 | m36=0,25,10,10 | m37=0,37,10,10 | m38=100,1,10,10 | a=100,12,100,12 | m39=100,25,10,10",
        },
        .{
            .what = "the same with no room for it",
            .in = "line-height:12px",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:60px;column-fill:auto"><div t=x style="height:24px"></div><span><b t=m40>A</b><br><b t=m41>A</b><div t=a style="height:24px;break-before:avoid"></div><b t=m42>A</b><br><b t=m43>A</b></span></div>
            ,
            .browser = "c=0,0,300,60 | x=0,0,100,24 | m40=0,25,10,10 | m41=0,37,10,10 | a=0,48,100,12 + 100,0,100,12 | m42=100,13,10,10 | m43=100,25,10,10",
        },
        .{
            .what = "the same, three lines",
            .in = "line-height:12px",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:60px;column-fill:auto"><div t=x style="height:24px"></div><span><b t=m44>A</b><br><b t=m45>A</b><br><b t=m46>A</b><div t=a style="height:24px;break-before:avoid"></div><b t=m47>A</b><br><b t=m48>A</b></span></div>
            ,
            .browser = "c=0,0,300,60 | x=0,0,100,24 | m44=0,25,10,10 | m45=0,37,10,10 | m46=100,1,10,10 | a=100,12,100,24 | m47=100,37,10,10 | m48=100,49,10,10",
        },
        .{
            .what = "no inline box: blocks and lines",
            .in = "line-height:12px",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:60px;column-fill:auto"><div t=o><b t=m49>A</b><br><b t=m50>A</b><br><b t=m51>A</b><div t=a style="height:12px"></div><b t=m52>A</b><br><b t=m53>A</b><br><b t=m54>A</b></div></div>
            ,
            .browser = "c=0,0,300,60 | o=0,0,100,60 + 100,0,100,36 | m49=0,1,10,10 | m50=0,13,10,10 | m51=0,25,10,10 | a=0,36,100,12 | m52=100,1,10,10 | m53=100,13,10,10 | m54=100,25,10,10",
        },
    });
}

test "what has no room beside a float is below it, and the column may end between the two (CSS Fragmentation 3 4.1, CSS 2 9.5)" {
    // Of 12 pages the three are alike on 3; Chrome and Firefox on 4 more, Chrome and Safari on 3.
    try test_page.expectPieces(&.{
        .{
            .what = "a formatting context that has no room beside a float, nothing above",
            .in = "",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:60px;column-fill:auto"><div t=o><div t=f style="float:left;width:50%;height:10px"></div><div t=b style="height:40px;width:60px;overflow:hidden"></div></div></div>
            ,
            .browser = "c=0,0,300,60 | o=0,0,100,50 | f=0,0,50,10 | b=0,10,60,40",
        },
        .{
            .what = "... behind a block, nothing above",
            .in = "",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:60px;column-fill:auto"><div t=o><div t=y style="height:5px"></div><div t=f style="float:left;width:50%;height:10px"></div><div t=b style="height:40px;width:60px;overflow:hidden"></div></div></div>
            ,
            .browser = "c=0,0,300,60 | o=0,0,100,55 | y=0,0,100,5 | f=0,5,50,10 | b=0,15,60,40",
        },
        .{
            .what = "a formatting context that is not to be parted below a float as wide as the column, in a box, 30 above",
            .in = "",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:60px;column-fill:auto"><div t=x style="height:30px"></div><div t=o><div t=f style="float:left;width:100%;height:5px"></div><div t=b style="height:40px;break-inside:avoid;display:flow-root"></div></div></div>
            ,
            .browser = "c=0,0,300,60 | x=0,0,100,30 | o=100,0,100,40 | f=100,0,100,5 | b=200,0,0,40",
        },
        .{
            .what = "... that scrolls below a float as wide as the column, in a box, 30 above",
            .in = "",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:60px;column-fill:auto"><div t=x style="height:30px"></div><div t=o><div t=f style="float:left;width:100%;height:5px"></div><div t=b style="height:40px;overflow:hidden"></div></div></div>
            ,
            .browser = "c=0,0,300,60 | x=0,0,100,30 | o=100,0,100,40 | f=100,0,100,5 | b=200,0,0,40",
        },
        .{
            .what = "a formatting context that has no room beside a float, 30 above",
            .in = "",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:60px;column-fill:auto"><div t=x style="height:30px"></div><div t=o><div t=f style="float:left;width:50%;height:10px"></div><div t=b style="height:40px;width:60px;overflow:hidden"></div></div></div>
            ,
            .browser = "c=0,0,300,60 | x=0,0,100,30 | o=0,30,100,30 + 100,0,100,40 | f=0,30,50,10 | b=100,0,60,40",
        },
        .{
            .what = "... behind a block, 30 above",
            .in = "",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:60px;column-fill:auto"><div t=x style="height:30px"></div><div t=o><div t=y style="height:5px"></div><div t=f style="float:left;width:50%;height:10px"></div><div t=b style="height:40px;width:60px;overflow:hidden"></div></div></div>
            ,
            .browser = "c=0,0,300,60 | x=0,0,100,30 | o=0,30,100,30 + 100,0,100,40 | y=0,30,100,5 | f=0,35,50,10 | b=100,0,60,40",
        },
        .{
            .what = "a formatting context that is not to be parted below a float as wide as the column, in a box, 50 above",
            .in = "",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:60px;column-fill:auto"><div t=x style="height:50px"></div><div t=o><div t=f style="float:left;width:100%;height:5px"></div><div t=b style="height:40px;break-inside:avoid;display:flow-root"></div></div></div>
            ,
            .browser = "c=0,0,300,60 | x=0,0,100,50 | o=100,0,100,40 | f=100,0,100,5 | b=200,0,0,40",
        },
        .{
            .what = "a table below a float as wide as the column, in a box, 50 above",
            .in = "",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:60px;column-fill:auto"><div t=x style="height:50px"></div><div t=o><div t=f style="float:left;width:100%;height:5px"></div><table t=b style="width:100px;border-spacing:0"><tr><td style="height:40px;padding:0"></td></tr></table></div></div>
            ,
            .browser = "c=0,0,300,60 | x=0,0,100,50 | o=0,50,100,10 + 100,0,100,35 | f=0,50,100,5 | b=0,55,100,5 + 100,0,100,35",
        },
        .{
            .what = "a block that clears below a float as wide as the column, in a box, 50 above",
            .in = "",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:60px;column-fill:auto"><div t=x style="height:50px"></div><div t=o><div t=f style="float:left;width:100%;height:5px"></div><div t=b style="height:40px;break-inside:avoid;clear:both"></div></div></div>
            ,
            .browser = "c=0,0,300,60 | x=0,0,100,50 | o=0,50,100,10 + 100,0,100,40 | f=0,50,100,5 | b=100,0,100,40",
        },
        .{
            .what = "a float that goes on, and one below it",
            .in = "",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:60px;column-fill:auto"><div t=x style="height:50px"></div><div t=o><div t=f style="float:left;width:100%;height:30px"></div><div t=b style="height:40px;overflow:hidden"></div></div></div>
            ,
            .browser = "c=0,0,300,60 | x=0,0,100,50 | o=100,0,100,40 | f=100,0,100,30 | b=200,0,0,40",
        },
        .{
            .what = "a float that goes to the next column whole",
            .in = "",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:60px;column-fill:auto"><div t=x style="height:50px"></div><div t=o><div t=f style="float:left;width:100%;height:30px;overflow:hidden"></div><div t=b style="height:20px;overflow:hidden"></div></div></div>
            ,
            .browser = "c=0,0,300,60 | x=0,0,100,50 | o=100,0,100,20 | f=100,0,100,30 | b=200,0,0,20",
        },
        .{
            .what = "balanced",
            .in = "",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px"><div t=o><div t=f style="float:left;width:100%;height:5px"></div><div t=b style="height:40px;overflow:hidden"></div><div t=d style="height:40px;overflow:hidden"></div></div></div>
            ,
            .browser = "c=0,0,300,40 | o=0,0,100,40 + 100,0,100,40 | f=0,0,100,5 | b=100,0,0,40 | d=100,0,100,40",
        },
    });
}

test "a box is as high in columns as its ratio makes it, and margins that are one count once (CSS Sizing 4 4, CSS Multicol 1 6.1)" {
    // Of 18 pages the three are alike on 12; Chrome and Firefox on 2 more.
    try test_page.expectPieces(&.{
        .{
            .what = "a box as high as its ratio says, with a picture over all of it",
            .in = "",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px"><div t=a style="aspect-ratio:2;position:relative"><i t=b style="position:absolute;inset:0"></i></div></div>
            ,
            .browser = "c=0,0,200,25 | a=0,0,100,25 + 100,0,100,25 | b=0,0,100,25 + 100,0,100,25",
        },
        .{
            .what = "three of them, none to be parted: a gallery",
            .in = "",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px"><div t=a style="aspect-ratio:2;position:relative;break-inside:avoid"><i t=b style="position:absolute;inset:0"></i></div><div t=d style="aspect-ratio:2;position:relative;break-inside:avoid"><i t=e style="position:absolute;inset:0"></i></div><div t=f style="aspect-ratio:2;position:relative;break-inside:avoid"><i t=g style="position:absolute;inset:0"></i></div></div>
            ,
            .browser = "c=0,0,200,100 | a=0,0,100,50 | b=0,0,100,50 | d=0,50,100,50 | e=0,50,100,50 | f=100,0,100,50 | g=100,0,100,50",
        },
        .{
            .what = "and with margins below",
            .in = "",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px"><div t=a style="aspect-ratio:2;position:relative;break-inside:avoid;margin-bottom:10px"><i t=b style="position:absolute;inset:0"></i></div><div t=d style="aspect-ratio:2;position:relative;break-inside:avoid;margin-bottom:10px"><i t=e style="position:absolute;inset:0"></i></div><div t=f style="aspect-ratio:2;position:relative;break-inside:avoid;margin-bottom:10px"><i t=g style="position:absolute;inset:0"></i></div><div t=h style="aspect-ratio:2;position:relative;break-inside:avoid;margin-bottom:10px"><i t=k style="position:absolute;inset:0"></i></div></div>
            ,
            .browser = "c=0,0,200,120 | a=0,0,100,50 | b=0,0,100,50 | d=0,60,100,50 | e=0,60,100,50 | f=100,0,100,50 | g=100,0,100,50 | h=100,60,100,50 | k=100,60,100,50",
        },
        .{
            .what = "with a line in each",
            .in = "",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px"><div t=a style="aspect-ratio:2">A</div><div t=b style="aspect-ratio:2">A</div><div t=d style="aspect-ratio:2">A</div></div>
            ,
            .browser = "c=0,0,200,75 | a=0,0,100,50 | b=0,50,100,25 + 100,0,100,25 | d=100,25,100,50",
        },
        .{
            .what = "contents that are higher than the ratio says",
            .in = "",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px"><div t=a style="aspect-ratio:4">A<br>A<br>A<br>A</div><div t=b style="height:10px"></div></div>
            ,
            .browser = "c=0,0,200,30 | a=0,0,100,30 + 100,0,100,20 | b=100,20,100,10",
        },
        .{
            .what = "the same, which may be less high than those",
            .in = "",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px"><div t=a style="aspect-ratio:4;min-height:0">A<br>A<br>A<br>A</div><div t=b style="height:10px"></div></div>
            ,
            .browser = "c=0,0,200,20 | a=0,0,100,20 + 100,0,100,5 | b=100,5,100,10",
        },
        .{
            .what = "padding, and a box that is as wide as its border",
            .in = "",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px"><div t=a style="aspect-ratio:2;padding:5px;box-sizing:border-box">A</div><div t=b style="aspect-ratio:2;padding:5px">A</div></div>
            ,
            .browser = "c=0,0,200,55 | a=0,0,100,50 | b=100,0,100,55",
        },
        .{
            .what = "no higher than the largest height",
            .in = "",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px"><div t=a style="aspect-ratio:1;max-height:60px">A</div><div t=b style="aspect-ratio:1;min-height:120px">A</div></div>
            ,
            .browser = "c=0,0,200,90 | a=0,0,60,60 | b=0,60,120,30 + 100,0,120,90",
        },
        .{
            .what = "columns of a height",
            .in = "",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:200px;height:40px;column-fill:auto"><div t=a style="aspect-ratio:1;position:relative"><i t=b style="position:absolute;inset:0"></i></div><div t=d style="height:20px"></div></div>
            ,
            .browser = "c=0,0,200,40 | a=0,0,66.656,40 + 66.672,0,66.656,26.656 | b=0,0,66.656,40 + 66.672,0,66.656,26.656 | d=66.672,26.656,66.656,13.344 + 133.328,0,66.656,6.656",
        },
        .{
            .what = "a flex container with a ratio",
            .in = "",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px"><div t=a style="aspect-ratio:2;display:flex;align-items:center"><div t=b style="height:10px;width:10px"></div></div><div t=d style="aspect-ratio:2;display:grid"><div t=e style="height:10px;width:10px"></div></div></div>
            ,
            .browser = "c=0,0,200,50 | a=0,0,100,50 | b=0,20,10,10 | d=100,0,100,50 | e=100,0,10,10",
        },
        .{
            .what = "a box in it as high as it is",
            .in = "",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px"><div t=a style="aspect-ratio:2"><div t=b style="height:100%"></div></div><div t=d style="height:20px"></div></div>
            ,
            .browser = "c=0,0,200,35 | a=0,0,100,35 + 100,0,100,15 | b=0,0,100,35 + 100,0,100,15 | d=100,15,100,20",
        },
        .{
            .what = "a card: a picture with a ratio, and words below it",
            .in = "",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px"><div t=a style="break-inside:avoid;margin-bottom:8px"><div t=b style="aspect-ratio:2;position:relative"><i t=d style="position:absolute;inset:0"></i></div><div t=e>AA AAA</div></div><div t=f style="break-inside:avoid;margin-bottom:8px"><div t=g style="aspect-ratio:2;position:relative"><i t=h style="position:absolute;inset:0"></i></div><div t=k>AA AAA</div></div><div t=l style="break-inside:avoid;margin-bottom:8px"><div t=m style="aspect-ratio:2;position:relative"><i t=n style="position:absolute;inset:0"></i></div><div t=o>AA AAA</div></div></div>
            ,
            .browser = "c=0,0,200,128 | a=0,0,100,60 | b=0,0,100,50 | d=0,0,100,50 | e=0,50,100,10 | f=0,68,100,60 | g=0,68,100,50 | h=0,68,100,50 | k=0,118,100,10 | l=100,0,100,60 | m=100,0,100,50 | n=100,0,100,50 | o=100,50,100,10",
        },
        .{
            .what = "an empty paragraph before a break that is asked for",
            .in = "",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px"><div t=a style="margin:10px 0"></div><div t=b style="break-before:column;height:10px"></div></div>
            ,
            .browser = "c=0,0,200,10 | a=0,10,100,0 | b=100,0,100,10",
        },
        .{
            .what = "one behind something",
            .in = "",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px"><div t=d style="height:20px"></div><div t=a style="margin:10px 0"></div><div t=b style="break-before:column;height:10px"></div></div>
            ,
            .browser = "c=0,0,200,30 | d=0,0,100,20 | a=0,30,100,0 | b=100,0,100,10",
        },
        .{
            .what = "two",
            .in = "",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px"><div t=d style="height:20px"></div><div t=a style="margin:10px 0"></div><div t=e style="margin:15px 0"></div><div t=b style="break-before:column;height:10px"></div></div>
            ,
            .browser = "c=0,0,200,35 | d=0,0,100,20 | a=0,30,100,0 | e=0,35,100,0 | b=100,0,100,10",
        },
        .{
            .what = "a heading across, in no columns: what is in it and around it has margins of its own",
            .in = "",
            .page =
            \\<div t=c style="width:200px"><div t=a style="column-span:all;margin:10px 0"></div><div t=b style="margin:10px 0"></div>A</div>
            ,
            .browser = "c=0,0,200,20 | a=0,0,200,0 | b=0,10,200,0",
        },
        .{
            .what = "the same with contents that have margins",
            .in = "",
            .page =
            \\<div t=c style="width:200px"><div t=a style="column-span:all"><div t=d style="margin:10px 0">A</div></div><div t=b style="margin:5px 0">A</div></div>
            ,
            .browser = "c=0,0,200,45 | a=0,0,200,30 | d=0,10,200,10 | b=0,35,200,10",
        },
        .{
            .what = "beside a float",
            .in = "",
            .page =
            \\<div t=c style="width:200px"><div t=f style="float:left;width:50px;height:30px"></div><div t=a style="column-span:all;height:10px"></div>A</div>
            ,
            .browser = "c=0,0,200,20 | f=0,0,50,30 | a=50,0,150,10",
        },
    });
}

test "a break that is asked for in a box with nothing in it, and a heading across that has no room (CSS Fragmentation 3 4.3, CSS Multicol 1 6)" {
    // Of 28 pages the three are alike on 14; Chrome and Firefox on 3 more, Chrome and Safari on 3, Firefox and Safari on 5.
    try test_page.expectPieces(&.{
        .{
            .what = "empty boxes, a break before the second",
            .in = "",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:100px;column-fill:auto"><div t=a></div><div t=b style="break-before:column"></div></div>
            ,
            .browser = "c=0,0,300,100 | a=0,0,100,0 | b=100,0,100,0",
        },
        .{
            .what = "in a box",
            .in = "",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:100px;column-fill:auto"><div t=w><div t=a></div><div t=b style="break-before:column"></div></div></div>
            ,
            .browser = "c=0,0,300,100 | w=0,0,100,0 | a=0,0,100,0 | b=0,0,100,0",
        },
        .{
            .what = "in a box with a height",
            .in = "",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:100px;column-fill:auto"><div t=w style="height:180px"><div t=a></div><div t=b style="break-before:column"></div></div></div>
            ,
            .browser = "c=0,0,300,100 | w=0,0,100,100 + 100,0,100,80 | a=0,0,100,0 | b=0,0,100,0",
        },
        .{
            .what = "in a box with a border",
            .in = "",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:100px;column-fill:auto"><div t=w style="border:1px solid"><div t=a></div><div t=b style="break-before:column"></div></div></div>
            ,
            .browser = "c=0,0,300,100 | w=0,0,100,100 + 100,0,100,1 | a=1,1,98,0 | b=101,0,98,0",
        },
        .{
            .what = "in a box with padding above",
            .in = "",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:100px;column-fill:auto"><div t=w style="padding-top:5px"><div t=a></div><div t=b style="break-before:column"></div></div></div>
            ,
            .browser = "c=0,0,300,100 | w=0,0,100,100 + 100,0,100,0 | a=0,5,100,0 | b=100,0,100,0",
        },
        .{
            .what = "in a formatting context of its own",
            .in = "",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:100px;column-fill:auto"><div t=w style="display:flow-root"><div t=a></div><div t=b style="break-before:column"></div></div></div>
            ,
            .browser = "c=0,0,300,100 | w=0,0,100,100 + 100,0,100,0 | a=0,0,100,0 | b=100,0,100,0",
        },
        .{
            .what = "the second with a height",
            .in = "",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:100px;column-fill:auto"><div t=w><div t=a></div><div t=b style="break-before:column;height:10px"></div></div></div>
            ,
            .browser = "c=0,0,300,100 | w=0,0,100,100 + 100,0,100,10 | a=0,0,100,0 | b=100,0,100,10",
        },
        .{
            .what = "the second with a height, directly in the columns",
            .in = "",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:100px;column-fill:auto"><div t=a></div><div t=b style="break-before:column;height:10px"></div></div>
            ,
            .browser = "c=0,0,300,100 | a=0,0,100,0 | b=100,0,100,10",
        },
        .{
            .what = "with something after them",
            .in = "",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:100px;column-fill:auto"><div t=w><div t=a></div><div t=b style="break-before:column"></div><div t=d style="height:10px"></div></div></div>
            ,
            .browser = "c=0,0,300,100 | w=0,0,100,10 | a=0,0,100,0 | b=0,0,100,0 | d=0,0,100,10",
        },
        .{
            .what = "something behind the box",
            .in = "",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:100px;column-fill:auto"><div t=w><div t=a></div><div t=b style="break-before:column"></div></div><div t=d style="height:10px"></div></div>
            ,
            .browser = "c=0,0,300,100 | w=0,0,100,0 | a=0,0,100,0 | b=0,0,100,0 | d=0,0,100,10",
        },
        .{
            .what = "something before it",
            .in = "",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:100px;column-fill:auto"><div t=d style="height:10px"></div><div t=w><div t=a></div><div t=b style="break-before:column"></div></div></div>
            ,
            .browser = "c=0,0,300,100 | d=0,0,100,10 | w=0,10,100,0 | a=0,10,100,0 | b=0,10,100,0",
        },
        .{
            .what = "three of them",
            .in = "",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:100px;column-fill:auto"><div t=w><div t=a style="break-before:column"></div><div t=b style="break-before:column"></div><div t=d style="break-before:column"></div></div></div>
            ,
            .browser = "c=0,0,300,100 | w=0,0,100,0 | a=0,0,100,0 | b=0,0,100,0 | d=0,0,100,0",
        },
        .{
            .what = "three with a height each",
            .in = "",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:100px;column-fill:auto"><div t=w><div t=a style="break-before:column;height:5px"></div><div t=b style="break-before:column;height:5px"></div><div t=d style="break-before:column;height:5px"></div></div></div>
            ,
            .browser = "c=0,0,300,100 | w=0,0,100,100 + 100,0,100,100 + 200,0,100,5 | a=0,0,100,5 | b=100,0,100,5 | d=200,0,100,5",
        },
        .{
            .what = "an empty one with margins before the second",
            .in = "",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:100px;column-fill:auto"><div t=w><div t=a style="margin:10px 0"></div><div t=b style="break-before:column;height:10px"></div></div></div>
            ,
            .browser = "c=0,0,300,100 | w=0,10,100,90 + 100,0,100,10 | a=0,10,100,0 | b=100,0,100,10",
        },
        .{
            .what = "a break behind the first",
            .in = "",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:100px;column-fill:auto"><div t=w><div t=a style="break-after:column"></div><div t=b></div></div></div>
            ,
            .browser = "c=0,0,300,100 | w=0,0,100,0 | a=0,0,100,0 | b=0,0,100,0",
        },
        .{
            .what = "a break behind the first, the second with a height",
            .in = "",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:100px;column-fill:auto"><div t=w><div t=a style="break-after:column"></div><div t=b style="height:10px"></div></div></div>
            ,
            .browser = "c=0,0,300,100 | w=0,0,100,100 + 100,0,100,10 | a=0,0,100,0 | b=100,0,100,10",
        },
        .{
            .what = "balanced, empty",
            .in = "",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;"><div t=w><div t=a></div><div t=b style="break-before:column"></div></div></div>
            ,
            .browser = "c=0,0,300,0 | w=0,0,100,0 | a=0,0,100,0 | b=0,0,100,0",
        },
        .{
            .what = "balanced, the second with a height",
            .in = "",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;"><div t=w><div t=a></div><div t=b style="break-before:column;height:10px"></div></div></div>
            ,
            .browser = "c=0,0,300,5 | w=0,0,100,5 + 100,0,100,5 + 200,0,100,5 | a=0,0,100,0 | b=100,0,100,5 + 200,0,100,5",
        },
        .{
            .what = "the first with a line",
            .in = "",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:100px;column-fill:auto"><div t=w><div t=a>A</div><div t=b style="break-before:column"></div></div></div>
            ,
            .browser = "c=0,0,300,100 | w=0,0,100,100 + 100,0,100,0 | a=0,0,100,10 | b=100,0,100,0",
        },
        .{
            .what = "a least height, and margins in the box",
            .in = "",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:100px;column-fill:auto"><div t=w style="min-height:20px;padding:5px"><div t=a style="height:30px;margin-bottom:10px"></div></div><div t=b style="height:10px"></div></div>
            ,
            .browser = "c=0,0,300,100 | w=0,0,100,50 | a=5,5,90,30 | b=0,50,100,10",
        },
        .{
            .what = "the same with a height that is more",
            .in = "",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:100px;column-fill:auto"><div t=w style="min-height:50px;padding:5px"><div t=a style="height:30px;margin-bottom:10px"></div></div><div t=b style="height:10px"></div></div>
            ,
            .browser = "c=0,0,300,100 | w=0,0,100,60 | a=5,5,90,30 | b=0,60,100,10",
        },
        .{
            .what = "the same without padding",
            .in = "",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:100px;column-fill:auto"><div t=w style="min-height:20px"><div t=a style="height:30px;margin-bottom:10px"></div></div><div t=b style="height:10px"></div></div>
            ,
            .browser = "c=0,0,300,100 | w=0,0,100,30 | a=0,0,100,30 | b=0,40,100,10",
        },
        .{
            .what = "in a formatting context, and with a paragraph",
            .in = "",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:100px;column-fill:auto"><div t=w style="min-height:20px;display:flow-root"><p t=a style="margin:10px 0">A<br>A<br>A</p></div><div t=b style="height:10px"></div></div>
            ,
            .browser = "c=0,0,300,100 | w=0,0,100,50 | a=0,10,100,30 | b=0,50,100,10",
        },
        .{
            .what = "parted: a least height, padding and margins",
            .in = "",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:100px;column-fill:auto"><div t=w style="min-height:20px;padding:5px"><div t=a style="height:130px;margin-bottom:10px"></div></div><div t=b style="height:10px"></div></div>
            ,
            .browser = "c=0,0,300,100 | w=0,0,100,100 + 100,0,100,50 | a=5,5,90,95 + 105,0,90,35 | b=100,50,100,10",
        },
        .{
            .what = "a ratio with contents that go over it, exactly",
            .in = "",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:100px;column-fill:auto"><div t=w style="aspect-ratio:2;min-height:0"><div t=a style="height:40px;overflow:hidden"></div><div t=b style="height:80px;overflow:hidden"></div></div><div t=d style="height:10px"></div></div>
            ,
            .browser = "c=0,0,300,100 | w=0,0,100,50 + 100,0,100,0 | a=0,0,100,40 | b=100,0,100,80 | d=0,50,100,10",
        },
        .{
            .what = "a heading across with no room, in a container in a column",
            .in = "",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;height:50px;column-fill:auto"><div t=z style="height:50px"></div><div t=i style="columns:2;column-gap:0"><div t=a style="column-span:all;height:30px">A</div><div t=b style="height:10px"></div></div></div>
            ,
            .browser = "c=0,0,200,50 | z=0,0,100,50 | i=100,0,100,35 | a=100,0,100,30 | b=100,30,50,5 + 150,30,50,5",
        },
        .{
            .what = "the same with a little room",
            .in = "",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;height:50px;column-fill:auto"><div t=z style="height:45px"></div><div t=i style="columns:2;column-gap:0"><div t=a style="column-span:all;height:30px">A</div><div t=b style="height:10px"></div></div></div>
            ,
            .browser = "c=0,0,200,50 | z=0,0,100,45 | i=100,0,100,35 | a=100,0,100,30 | b=100,30,50,5 + 150,30,50,5",
        },
        .{
            .what = "and with nothing in the heading",
            .in = "",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;height:50px;column-fill:auto"><div t=z style="height:45px"></div><div t=i style="columns:2;column-gap:0"><div t=a style="column-span:all;height:30px"></div><div t=b style="height:10px"></div></div></div>
            ,
            .browser = "c=0,0,200,50 | z=0,0,100,45 | i=0,45,100,5 + 100,0,100,30 | a=0,45,100,5 + 100,0,100,25 | b=100,25,50,5 + 150,25,50,5",
        },
    });
}

test "a float or a positioned box before the first box of a column, and boxes that hold their floats (CSS 2 9.5, 10.6.7)" {
    // Of 23 pages the three are alike on 7; Chrome and Safari on 12 more, Firefox and Safari on 4.
    try test_page.expectPieces(&.{
        .{
            .what = "a float before the first box, which has no room",
            .in = "",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:100px;column-fill:auto"><div t=z style="height:50px"></div><div t=w><div t=f style="float:left;width:10px;height:5px"></div><div t=a style="height:60px;break-inside:avoid"></div></div></div>
            ,
            .browser = "c=0,0,300,100 | z=0,0,100,50 | w=100,0,100,60 | f=100,0,10,5 | a=100,0,100,60",
        },
        .{
            .what = "the same without a float",
            .in = "",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:100px;column-fill:auto"><div t=z style="height:50px"></div><div t=w><div t=a style="height:60px;break-inside:avoid"></div></div></div>
            ,
            .browser = "c=0,0,300,100 | z=0,0,100,50 | w=100,0,100,60 | a=100,0,100,60",
        },
        .{
            .what = "a float with no height",
            .in = "",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:100px;column-fill:auto"><div t=z style="height:50px"></div><div t=w><div t=f style="float:left;width:10px;height:0px"></div><div t=a style="height:60px;break-inside:avoid"></div></div></div>
            ,
            .browser = "c=0,0,300,100 | z=0,0,100,50 | w=100,0,100,60 | f=100,0,10,0 | a=100,0,100,60",
        },
        .{
            .what = "a float that is as high as the room",
            .in = "",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:100px;column-fill:auto"><div t=z style="height:50px"></div><div t=w><div t=f style="float:left;width:10px;height:50px"></div><div t=a style="height:60px;break-inside:avoid"></div></div></div>
            ,
            .browser = "c=0,0,300,100 | z=0,0,100,50 | w=100,0,100,60 | f=100,0,10,50 | a=100,0,100,60",
        },
        .{
            .what = "a float that is higher",
            .in = "",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:100px;column-fill:auto"><div t=z style="height:50px"></div><div t=w><div t=f style="float:left;width:10px;height:70px"></div><div t=a style="height:60px;break-inside:avoid"></div></div></div>
            ,
            .browser = "c=0,0,300,100 | z=0,0,100,50 | w=100,0,100,60 | f=100,0,10,70 | a=100,0,100,60",
        },
        .{
            .what = "a positioned box before the first one",
            .in = "",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:100px;column-fill:auto"><div t=z style="height:50px"></div><div t=w style="position:relative"><i t=p style="position:absolute;height:5px;width:5px"></i><div t=a style="height:60px;break-inside:avoid"></div></div></div>
            ,
            .browser = "c=0,0,300,100 | z=0,0,100,50 | w=100,0,100,60 | p=100,0,5,5 | a=100,0,100,60",
        },
        .{
            .what = "a float, then lines",
            .in = "",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:100px;column-fill:auto"><div t=z style="height:50px"></div><div t=w><div t=f style="float:left;width:10px;height:5px"></div><div t=a style="orphans:4;widows:4">A<br>A<br>A<br>A<br>A<br>A</div></div></div>
            ,
            .browser = "c=0,0,300,100 | z=0,0,100,50 | w=0,50,100,50 + 100,0,100,20 | f=0,50,10,5 | a=0,50,100,50 + 100,0,100,20",
        },
        .{
            .what = "a float beside lines, which have no room",
            .in = "",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:100px;column-fill:auto"><div t=z style="height:85px"></div><div t=w><div t=f style="float:left;width:10px;height:5px"></div>A<br>A<br>A</div></div>
            ,
            .browser = "c=0,0,300,100 | z=0,0,100,85 | w=100,0,100,30 | f=100,0,10,5",
        },
        .{
            .what = "clear, with a float before the first box",
            .in = "",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:100px;column-fill:auto"><div t=z style="height:50px"></div><div t=g style="float:left;height:30px;width:100px"></div><div t=w style="clear:both"><div t=f style="float:left;width:10px;height:5px"></div><div t=a style="height:60px;break-inside:avoid"></div></div></div>
            ,
            .browser = "c=0,0,300,100 | z=0,0,100,50 | g=0,50,100,30 | w=100,0,100,60 | f=100,0,10,5 | a=100,0,100,60",
        },
        .{
            .what = "clear, without one",
            .in = "",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:100px;column-fill:auto"><div t=z style="height:50px"></div><div t=g style="float:left;height:30px;width:100px"></div><div t=w style="clear:both"><div t=a style="height:60px;break-inside:avoid"></div></div></div>
            ,
            .browser = "c=0,0,300,100 | z=0,0,100,50 | g=0,50,100,30 | w=100,0,100,60 | a=100,0,100,60",
        },
        .{
            .what = "in a formatting context of its own",
            .in = "",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:100px;column-fill:auto"><div t=z style="height:50px"></div><div t=w style="display:flow-root"><div t=f style="float:left;width:10px;height:5px"></div><div t=a style="height:60px;break-inside:avoid"></div></div></div>
            ,
            .browser = "c=0,0,300,100 | z=0,0,100,50 | w=100,0,100,60 | f=100,0,10,5 | a=100,0,100,60",
        },
        .{
            .what = "a line beside a float",
            .in = "",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:100px;column-fill:auto"><div t=z style="height:50px"></div><div t=w style="border:1px solid"><div t=f style="float:left;width:10px;height:5px"></div><div t=a style="height:60px;break-inside:avoid"></div></div></div>
            ,
            .browser = "c=0,0,300,100 | z=0,0,100,50 | w=100,0,100,62 | f=101,1,10,5 | a=101,1,98,60",
        },
        .{
            .what = "an absolute box in a line, held by an inline box",
            .in = "",
            .page =
            \\<div t=c style="width:300px;font-size:20px">B <span t=s style="position:relative"><div t=a style="position:absolute;top:-10px;left:5px;width:25px;height:20px"></div> AA</span></div>
            ,
            .browser = "c=0,0,300,20 | s=40,0,40,20 | a=45,-10,25,20",
        },
        .{
            .what = "the same, narrow",
            .in = "",
            .page =
            \\<div t=c style="width:50px;font-size:20px">B <span t=s style="position:relative"><div t=a style="position:absolute;top:-10px;left:5px;width:25px;height:20px"></div> AA A</span></div>
            ,
            .browser = "c=0,0,50,60 | s=0,20,40,20 + 0,40,20,20 | a=5,10,25,20",
        },
        .{
            .what = "the same in columns",
            .in = "",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:100px;height:100px;column-fill:auto;font-size:20px"><div t=z style="height:60px"></div>B <span t=s style="position:relative"><div t=a style="position:absolute;top:-10px;left:5px;width:25px;height:20px"></div> AA A</span></div>
            ,
            .browser = "c=0,0,100,100 | z=0,0,50,60 | s=0,80,40,20 + 50,0,20,20 | a=5,70,25,20",
        },
        .{
            .what = "a box that holds its floats, and is as high as what is beside them",
            .in = "",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:100px;column-fill:auto"><div t=w style="display:flow-root"><div t=f style="float:left;width:10px;height:5px"></div><div t=a style="height:60px"></div></div><div t=z style="height:10px"></div></div>
            ,
            .browser = "c=0,0,300,100 | w=0,0,100,60 | f=0,0,10,5 | a=0,0,100,60 | z=0,60,100,10",
        },
        .{
            .what = "as high as the float",
            .in = "",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:100px;column-fill:auto"><div t=w style="display:flow-root"><div t=f style="float:left;width:10px;height:70px"></div><div t=a style="height:60px"></div></div><div t=z style="height:10px"></div></div>
            ,
            .browser = "c=0,0,300,100 | w=0,0,100,70 | f=0,0,10,70 | a=0,0,100,60 | z=0,70,100,10",
        },
        .{
            .what = "with lines",
            .in = "",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:100px;column-fill:auto"><div t=w style="display:flow-root"><div t=f style="float:left;width:10px;height:5px"></div>A<br>A<br>A<br>A</div><div t=z style="height:10px"></div></div>
            ,
            .browser = "c=0,0,300,100 | w=0,0,100,40 | f=0,0,10,5 | z=0,40,100,10",
        },
        .{
            .what = "parted, with lines",
            .in = "",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:100px;column-fill:auto"><div t=w style="display:flow-root"><div t=f style="float:left;width:10px;height:5px"></div>A<br>A<br>A<br>A<br>A<br>A<br>A<br>A<br>A<br>A<br>A<br>A</div><div t=z style="height:10px"></div></div>
            ,
            .browser = "c=0,0,300,100 | w=0,0,100,100 + 100,0,100,20 | f=0,0,10,5 | z=100,20,100,10",
        },
        .{
            .what = "balanced",
            .in = "",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;"><div t=w style="display:flow-root"><div t=f style="float:left;width:10px;height:5px"></div><div t=a style="height:60px"></div></div><div t=z style="height:10px"></div></div>
            ,
            .browser = "c=0,0,300,23.344 | w=0,0,100,23.344 + 100,0,100,23.344 + 200,0,100,13.313 | f=0,0,10,5 | a=0,0,100,23.344 + 100,0,100,23.344 + 200,0,100,13.313 | z=200,13.313,100,10",
        },
        .{
            .what = "a box that a break goes before",
            .in = "",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:100px;column-fill:auto"><div t=z style="height:50px"></div><div t=w style="display:flow-root"><div t=f style="float:left;width:10px;height:5px"></div><div t=a style="height:60px;break-inside:avoid"></div></div><div t=y style="height:10px"></div></div>
            ,
            .browser = "c=0,0,300,100 | z=0,0,100,50 | w=100,0,100,60 | f=100,0,10,5 | a=100,0,100,60 | y=100,60,100,10",
        },
        .{
            .what = "an item with a float",
            .in = "",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:100px;column-fill:auto"><div t=w style="display:flex"><div t=i><div t=f style="float:left;width:10px;height:5px"></div><div t=a style="height:60px;width:20px"></div></div></div><div t=z style="height:10px"></div></div>
            ,
            .browser = "c=0,0,300,100 | w=0,0,100,60 | i=0,0,20,60 | f=0,0,10,5 | a=0,0,20,60 | z=0,60,100,10",
        },
        .{
            .what = "a cell with one",
            .in = "",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:100px;column-fill:auto"><table t=w style="border-spacing:0"><tr><td t=i style="padding:0"><div t=f style="float:left;width:10px;height:5px"></div><div t=a style="height:60px;width:20px"></div></td></tr></table><div t=z style="height:10px"></div></div>
            ,
            .browser = "c=0,0,300,100 | w=0,0,20,60 | i=0,0,20,60 | f=0,0,10,5 | a=0,0,20,60 | z=0,60,100,10",
        },
    });
}

test "an item over two rows of a grid" {
    // (All three.)
    try test_page.expectPieces(&.{
        .{
            .what = "the same, higher",
            .in = "",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;height:50px;column-fill:auto"><div t=g style="display:grid;grid-template-columns:repeat(4,1fr)"><div t=a style="grid-row:1/span 2;grid-column:3/span 2"><div t=d><div t=e>A<br>A</div>A<br>A<br>A</div>A<br>A<br>A<br>A<br>A</div></div></div>
            ,
            .browser = "c=0,0,200,50 | g=0,0,100,50 + 100,0,100,50 | a=50,0,50,50 + 150,0,50,50 | d=50,0,50,50 | e=50,0,50,20",
        },
    });
}

test "the rows of a table go on in the next column (CSS Tables 3 6.1)" {
    // Of 42 pages the three are alike on none; Chrome and Firefox on 2 more, Chrome and Safari on 12.
    try test_page.expectPieces(&.{
        .{
            .what = "6 rows of a line, balanced",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;"><table t=T style="border-spacing:0;"><tr t=r0 style=""><td t=d0 style="padding:0;">A</td><td t=e0 style="padding:0;">A</td></tr><tr t=r1 style=""><td t=d1 style="padding:0;">A</td><td t=e1 style="padding:0;">A</td></tr><tr t=r2 style=""><td t=d2 style="padding:0;">A</td><td t=e2 style="padding:0;">A</td></tr><tr t=r3 style=""><td t=d3 style="padding:0;">A</td><td t=e3 style="padding:0;">A</td></tr><tr t=r4 style=""><td t=d4 style="padding:0;">A</td><td t=e4 style="padding:0;">A</td></tr><tr t=r5 style=""><td t=d5 style="padding:0;">A</td><td t=e5 style="padding:0;">A</td></tr></table></div>
            ,
            .browser = "c=0,0,320,40 | T=0,0,20,40 + 110,0,20,40 + 220,0,20,40 | r0=0,0,20,20 | d0=0,0,10,20 | e0=10,0,10,20 | r1=0,20,20,20 | d1=0,20,10,20 | e1=10,20,10,20 | r2=110,0,20,20 | d2=110,0,10,20 | e2=120,0,10,20 | r3=110,20,20,20 | d3=110,20,10,20 | e3=120,20,10,20 | r4=220,0,20,20 | d4=220,0,10,20 | e4=230,0,10,20 | r5=220,20,20,20 | d5=220,20,10,20 | e5=230,20,10,20",
        },
        .{
            .what = "7 rows of a line, balanced",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;"><table t=T style="border-spacing:0;"><tr t=r0 style=""><td t=d0 style="padding:0;">A</td><td t=e0 style="padding:0;">A</td></tr><tr t=r1 style=""><td t=d1 style="padding:0;">A</td><td t=e1 style="padding:0;">A</td></tr><tr t=r2 style=""><td t=d2 style="padding:0;">A</td><td t=e2 style="padding:0;">A</td></tr><tr t=r3 style=""><td t=d3 style="padding:0;">A</td><td t=e3 style="padding:0;">A</td></tr><tr t=r4 style=""><td t=d4 style="padding:0;">A</td><td t=e4 style="padding:0;">A</td></tr><tr t=r5 style=""><td t=d5 style="padding:0;">A</td><td t=e5 style="padding:0;">A</td></tr><tr t=r6 style=""><td t=d6 style="padding:0;">A</td><td t=e6 style="padding:0;">A</td></tr></table></div>
            ,
            .browser = "c=0,0,320,60 | T=0,0,20,60 + 110,0,20,60 + 220,0,20,20 | r0=0,0,20,20 | d0=0,0,10,20 | e0=10,0,10,20 | r1=0,20,20,20 | d1=0,20,10,20 | e1=10,20,10,20 | r2=0,40,20,20 | d2=0,40,10,20 | e2=10,40,10,20 | r3=110,0,20,20 | d3=110,0,10,20 | e3=120,0,10,20 | r4=110,20,20,20 | d4=110,20,10,20 | e4=120,20,10,20 | r5=110,40,20,20 | d5=110,40,10,20 | e5=120,40,10,20 | r6=220,0,20,20 | d6=220,0,10,20 | e6=230,0,10,20",
        },
        .{
            .what = "6 rows, H50 auto",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto"><table t=T style="border-spacing:0;"><tr t=r0 style=""><td t=d0 style="padding:0;">A</td><td t=e0 style="padding:0;">A</td></tr><tr t=r1 style=""><td t=d1 style="padding:0;">A</td><td t=e1 style="padding:0;">A</td></tr><tr t=r2 style=""><td t=d2 style="padding:0;">A</td><td t=e2 style="padding:0;">A</td></tr><tr t=r3 style=""><td t=d3 style="padding:0;">A</td><td t=e3 style="padding:0;">A</td></tr><tr t=r4 style=""><td t=d4 style="padding:0;">A</td><td t=e4 style="padding:0;">A</td></tr><tr t=r5 style=""><td t=d5 style="padding:0;">A</td><td t=e5 style="padding:0;">A</td></tr></table></div>
            ,
            .browser = "c=0,0,320,50 | T=0,0,20,50 + 110,0,20,50 + 220,0,20,40 | r0=0,0,20,20 | d0=0,0,10,20 | e0=10,0,10,20 | r1=0,20,20,20 | d1=0,20,10,20 | e1=10,20,10,20 | r2=110,0,20,20 | d2=110,0,10,20 | e2=120,0,10,20 | r3=110,20,20,20 | d3=110,20,10,20 | e3=120,20,10,20 | r4=220,0,20,20 | d4=220,0,10,20 | e4=230,0,10,20 | r5=220,20,20,20 | d5=220,20,10,20 | e5=230,20,10,20",
        },
        .{
            .what = "6 rows, spacing 4",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;"><table t=T style="border-spacing:0;border-spacing:4px"><tr t=r0 style=""><td t=d0 style="padding:0;">A</td><td t=e0 style="padding:0;">A</td></tr><tr t=r1 style=""><td t=d1 style="padding:0;">A</td><td t=e1 style="padding:0;">A</td></tr><tr t=r2 style=""><td t=d2 style="padding:0;">A</td><td t=e2 style="padding:0;">A</td></tr><tr t=r3 style=""><td t=d3 style="padding:0;">A</td><td t=e3 style="padding:0;">A</td></tr><tr t=r4 style=""><td t=d4 style="padding:0;">A</td><td t=e4 style="padding:0;">A</td></tr><tr t=r5 style=""><td t=d5 style="padding:0;">A</td><td t=e5 style="padding:0;">A</td></tr></table></div>
            ,
            .browser = "c=0,0,320,49.344 | T=0,0,32,49.344 + 110,0,32,49.344 + 220,0,32,48 | r0=4,4,24,20 | d0=4,4,10,20 | e0=18,4,10,20 | r1=4,28,24,20 | d1=4,28,10,20 | e1=18,28,10,20 | r2=114,0,24,20 | d2=114,0,10,20 | e2=128,0,10,20 | r3=114,24,24,20 | d3=114,24,10,20 | e3=128,24,10,20 | r4=224,0,24,20 | d4=224,0,10,20 | e4=238,0,10,20 | r5=224,24,24,20 | d5=224,24,10,20 | e5=238,24,10,20",
        },
        .{
            .what = "6 rows, spacing 4, H50 auto",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto"><table t=T style="border-spacing:0;border-spacing:4px"><tr t=r0 style=""><td t=d0 style="padding:0;">A</td><td t=e0 style="padding:0;">A</td></tr><tr t=r1 style=""><td t=d1 style="padding:0;">A</td><td t=e1 style="padding:0;">A</td></tr><tr t=r2 style=""><td t=d2 style="padding:0;">A</td><td t=e2 style="padding:0;">A</td></tr><tr t=r3 style=""><td t=d3 style="padding:0;">A</td><td t=e3 style="padding:0;">A</td></tr><tr t=r4 style=""><td t=d4 style="padding:0;">A</td><td t=e4 style="padding:0;">A</td></tr><tr t=r5 style=""><td t=d5 style="padding:0;">A</td><td t=e5 style="padding:0;">A</td></tr></table></div>
            ,
            .browser = "c=0,0,320,50 | T=0,0,32,50 + 110,0,32,50 + 220,0,32,48 | r0=4,4,24,20 | d0=4,4,10,20 | e0=18,4,10,20 | r1=4,28,24,20 | d1=4,28,10,20 | e1=18,28,10,20 | r2=114,0,24,20 | d2=114,0,10,20 | e2=128,0,10,20 | r3=114,24,24,20 | d3=114,24,10,20 | e3=128,24,10,20 | r4=224,0,24,20 | d4=224,0,10,20 | e4=238,0,10,20 | r5=224,24,24,20 | d5=224,24,10,20 | e5=238,24,10,20",
        },
        .{
            .what = "6 rows, borders 3 padding 5",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;"><table t=T style="border-spacing:0;border:3px solid;padding:5px"><tr t=r0 style=""><td t=d0 style="padding:0;">A</td><td t=e0 style="padding:0;">A</td></tr><tr t=r1 style=""><td t=d1 style="padding:0;">A</td><td t=e1 style="padding:0;">A</td></tr><tr t=r2 style=""><td t=d2 style="padding:0;">A</td><td t=e2 style="padding:0;">A</td></tr><tr t=r3 style=""><td t=d3 style="padding:0;">A</td><td t=e3 style="padding:0;">A</td></tr><tr t=r4 style=""><td t=d4 style="padding:0;">A</td><td t=e4 style="padding:0;">A</td></tr><tr t=r5 style=""><td t=d5 style="padding:0;">A</td><td t=e5 style="padding:0;">A</td></tr></table></div>
            ,
            .browser = "c=0,0,320,48 | T=0,0,36,48 + 110,0,36,48 + 220,0,36,48 | r0=8,8,20,20 | d0=8,8,10,20 | e0=18,8,10,20 | r1=8,28,20,20 | d1=8,28,10,20 | e1=18,28,10,20 | r2=118,0,20,20 | d2=118,0,10,20 | e2=128,0,10,20 | r3=118,20,20,20 | d3=118,20,10,20 | e3=128,20,10,20 | r4=228,0,20,20 | d4=228,0,10,20 | e4=238,0,10,20 | r5=228,20,20,20 | d5=228,20,10,20 | e5=238,20,10,20",
        },
        .{
            .what = "6 rows, borders 3, H50",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto"><table t=T style="border-spacing:0;border:3px solid;padding:5px"><tr t=r0 style=""><td t=d0 style="padding:0;">A</td><td t=e0 style="padding:0;">A</td></tr><tr t=r1 style=""><td t=d1 style="padding:0;">A</td><td t=e1 style="padding:0;">A</td></tr><tr t=r2 style=""><td t=d2 style="padding:0;">A</td><td t=e2 style="padding:0;">A</td></tr><tr t=r3 style=""><td t=d3 style="padding:0;">A</td><td t=e3 style="padding:0;">A</td></tr><tr t=r4 style=""><td t=d4 style="padding:0;">A</td><td t=e4 style="padding:0;">A</td></tr><tr t=r5 style=""><td t=d5 style="padding:0;">A</td><td t=e5 style="padding:0;">A</td></tr></table></div>
            ,
            .browser = "c=0,0,320,50 | T=0,0,36,50 + 110,0,36,50 + 220,0,36,48 | r0=8,8,20,20 | d0=8,8,10,20 | e0=18,8,10,20 | r1=8,28,20,20 | d1=8,28,10,20 | e1=18,28,10,20 | r2=118,0,20,20 | d2=118,0,10,20 | e2=128,0,10,20 | r3=118,20,20,20 | d3=118,20,10,20 | e3=128,20,10,20 | r4=228,0,20,20 | d4=228,0,10,20 | e4=238,0,10,20 | r5=228,20,20,20 | d5=228,20,10,20 | e5=238,20,10,20",
        },
        .{
            .what = "6 rows collapsed 2",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;"><table t=T style="border-spacing:0;border-collapse:collapse"><tr t=r0 style=""><td t=d0 style="padding:0;border:2px solid">A</td><td t=e0 style="padding:0;border:2px solid">A</td></tr><tr t=r1 style=""><td t=d1 style="padding:0;border:2px solid">A</td><td t=e1 style="padding:0;border:2px solid">A</td></tr><tr t=r2 style=""><td t=d2 style="padding:0;border:2px solid">A</td><td t=e2 style="padding:0;border:2px solid">A</td></tr><tr t=r3 style=""><td t=d3 style="padding:0;border:2px solid">A</td><td t=e3 style="padding:0;border:2px solid">A</td></tr><tr t=r4 style=""><td t=d4 style="padding:0;border:2px solid">A</td><td t=e4 style="padding:0;border:2px solid">A</td></tr><tr t=r5 style=""><td t=d5 style="padding:0;border:2px solid">A</td><td t=e5 style="padding:0;border:2px solid">A</td></tr></table></div>
            ,
            .browser = "c=0,0,320,45 | T=0,0,26,45 + 110,0,26,45 + 220,0,26,45 | r0=1,1,24,22 | d0=1,1,12,22 | e0=13,1,12,22 | r1=1,23,24,22 | d1=1,23,12,22 | e1=13,23,12,22 | r2=111,0,24,22 | d2=111,0,12,22 | e2=123,0,12,22 | r3=111,22,24,22 | d3=111,22,12,22 | e3=123,22,12,22 | r4=221,0,24,22 | d4=221,0,12,22 | e4=233,0,12,22 | r5=221,22,24,22 | d5=221,22,12,22 | e5=233,22,12,22",
        },
        .{
            .what = "6 rows collapsed 2, H50",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto"><table t=T style="border-spacing:0;border-collapse:collapse"><tr t=r0 style=""><td t=d0 style="padding:0;border:2px solid">A</td><td t=e0 style="padding:0;border:2px solid">A</td></tr><tr t=r1 style=""><td t=d1 style="padding:0;border:2px solid">A</td><td t=e1 style="padding:0;border:2px solid">A</td></tr><tr t=r2 style=""><td t=d2 style="padding:0;border:2px solid">A</td><td t=e2 style="padding:0;border:2px solid">A</td></tr><tr t=r3 style=""><td t=d3 style="padding:0;border:2px solid">A</td><td t=e3 style="padding:0;border:2px solid">A</td></tr><tr t=r4 style=""><td t=d4 style="padding:0;border:2px solid">A</td><td t=e4 style="padding:0;border:2px solid">A</td></tr><tr t=r5 style=""><td t=d5 style="padding:0;border:2px solid">A</td><td t=e5 style="padding:0;border:2px solid">A</td></tr></table></div>
            ,
            .browser = "c=0,0,320,50 | T=0,0,26,50 + 110,0,26,50 + 220,0,26,45 | r0=1,1,24,22 | d0=1,1,12,22 | e0=13,1,12,22 | r1=1,23,24,22 | d1=1,23,12,22 | e1=13,23,12,22 | r2=111,0,24,22 | d2=111,0,12,22 | e2=123,0,12,22 | r3=111,22,24,22 | d3=111,22,12,22 | e3=123,22,12,22 | r4=221,0,24,22 | d4=221,0,12,22 | e4=233,0,12,22 | r5=221,22,24,22 | d5=221,22,12,22 | e5=233,22,12,22",
        },
        .{
            .what = "one row, 6 lines beside 2",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;"><table t=T style="border-spacing:0;"><tr t=r style=""><td t=d style="padding:0;">A<br>A<br>A<br>A<br>A<br>A</td><td t=e style="padding:0;">A<br>A</td></tr></table></div>
            ,
            .browser = "c=0,0,320,40 | T=0,0,20,40 + 110,0,20,40 + 220,0,20,40 | r=0,0,20,40 + 110,0,20,40 + 220,0,20,40 | d=0,0,10,40 + 110,0,10,40 + 220,0,10,40 | e=10,0,10,40 + 120,0,10,40 + 230,0,10,40",
        },
        .{
            .what = "one row, top, H50",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto"><table t=T style="border-spacing:0;"><tr t=r style=""><td t=d style="padding:0;vertical-align:top">A<br>A<br>A<br>A<br>A<br>A</td><td t=e style="padding:0;vertical-align:top">A<br>A</td></tr></table></div>
            ,
            .browser = "c=0,0,320,50 | T=0,0,20,50 + 110,0,20,50 + 220,0,20,40 | r=0,0,20,50 + 110,0,20,50 + 220,0,20,40 | d=0,0,10,50 + 110,0,10,50 + 220,0,10,40 | e=10,0,10,50 + 120,0,10,50 + 230,0,10,40",
        },
        .{
            .what = "two rows of 3 lines and 1, H50",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto"><table t=T style="border-spacing:0;"><tr t=r style=""><td t=d style="padding:0;vertical-align:top">A<br>A<br>A</td><td t=e style="padding:0;vertical-align:top">A</td></tr><tr t=s style=""><td t=f style="padding:0;vertical-align:top">A<br>A<br>A</td><td t=g style="padding:0;vertical-align:top">A</td></tr></table></div>
            ,
            .browser = "c=0,0,320,50 | T=0,0,20,50 + 110,0,20,50 + 220,0,20,50 + 330,0,20,20 | r=0,0,20,50 + 110,0,20,20 | d=0,0,10,50 + 110,0,10,20 | e=10,0,10,50 + 120,0,10,20 | s=220,0,20,50 + 330,0,20,20 | f=220,0,10,50 + 330,0,10,20 | g=230,0,10,50 + 340,0,10,20",
        },
        .{
            .what = "two rows of 3 lines and 1 in padding, H50",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto"><table t=T style="border-spacing:0;"><tr t=r style=""><td t=d style="padding:0;vertical-align:top;padding:5px">A<br>A<br>A</td><td t=e style="padding:0;vertical-align:top;padding:5px">A</td></tr><tr t=s style=""><td t=f style="padding:0;vertical-align:top;padding:5px">A<br>A<br>A</td><td t=g style="padding:0;vertical-align:top;padding:5px">A</td></tr></table></div>
            ,
            .browser = "c=0,0,320,50 | T=0,0,40,50 + 110,0,40,50 + 220,0,40,50 + 330,0,40,25 | r=0,0,40,50 + 110,0,40,25 | d=0,0,20,50 + 110,0,20,25 | e=20,0,20,50 + 130,0,20,25 | s=220,0,40,50 + 330,0,40,25 | f=220,0,20,50 + 330,0,20,25 | g=240,0,20,50 + 350,0,20,25",
        },
        .{
            .what = "a block before, rows of 3 lines and 1, H50",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto"><div t=a style="height:30px"></div><table t=T style="border-spacing:0;"><tr t=r style=""><td t=d style="padding:0;vertical-align:top">A<br>A<br>A</td><td t=e style="padding:0;vertical-align:top">A</td></tr><tr t=s style=""><td t=f style="padding:0;vertical-align:top">A<br>A</td><td t=g style="padding:0;vertical-align:top">A<br>A<br>A</td></tr></table></div>
            ,
            .browser = "c=0,0,320,50 | a=0,0,100,30 | T=110,0,20,50 + 220,0,20,50 + 330,0,20,50 + 440,0,20,20 | r=110,0,20,50 + 220,0,20,20 | d=110,0,10,50 + 220,0,10,20 | e=120,0,10,50 + 230,0,10,20 | s=330,0,20,50 + 440,0,20,20 | f=330,0,10,50 + 440,0,10,20 | g=340,0,10,50 + 450,0,10,20",
        },
        .{
            .what = "head, body, foot, balanced",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;"><table t=T style="border-spacing:0;"><thead t=H style=""><tr t=x style=""><td t=h style="padding:0;">H</td></tr></thead><tbody t=B style=""><tr t=r0 style=""><td t=d0 style="padding:0;">A</td></tr><tr t=r1 style=""><td t=d1 style="padding:0;">A</td></tr><tr t=r2 style=""><td t=d2 style="padding:0;">A</td></tr><tr t=r3 style=""><td t=d3 style="padding:0;">A</td></tr><tr t=r4 style=""><td t=d4 style="padding:0;">A</td></tr></tbody><tfoot t=F style=""><tr t=y style=""><td t=f style="padding:0;">F</td></tr></tfoot></table></div>
            ,
            .browser = "c=0,0,320,60 | T=0,0,10,60 + 110,0,10,60 + 220,0,10,20 | H=0,0,10,20 | x=0,0,10,20 | h=0,0,10,20 | B=0,20,10,40 + 110,0,10,60 | r0=0,20,10,20 | d0=0,20,10,20 | r1=0,40,10,20 | d1=0,40,10,20 | r2=110,0,10,20 | d2=110,0,10,20 | r3=110,20,10,20 | d3=110,20,10,20 | r4=110,40,10,20 | d4=110,40,10,20 | F=220,0,10,20 | y=220,0,10,20 | f=220,0,10,20",
        },
        .{
            .what = "foot before the body, H50",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto"><table t=T style="border-spacing:0;"><tfoot t=F style=""><tr t=y style=""><td t=f style="padding:0;">F</td></tr></tfoot><thead t=H style=""><tr t=x style=""><td t=h style="padding:0;">H</td></tr></thead><tbody t=B style=""><tr t=r0 style=""><td t=d0 style="padding:0;">A</td></tr><tr t=r1 style=""><td t=d1 style="padding:0;">A</td></tr><tr t=r2 style=""><td t=d2 style="padding:0;">A</td></tr><tr t=r3 style=""><td t=d3 style="padding:0;">A</td></tr><tr t=r4 style=""><td t=d4 style="padding:0;">A</td></tr></tbody></table></div>
            ,
            .browser = "c=0,0,320,50 | T=0,0,10,50 + 110,0,10,50 + 220,0,10,50 + 330,0,10,20 | F=330,0,10,20 | y=330,0,10,20 | f=330,0,10,20 | H=0,0,10,20 | x=0,0,10,20 | h=0,0,10,20 | B=0,20,10,20 + 110,0,10,40 + 220,0,10,40 | r0=0,20,10,20 | d0=0,20,10,20 | r1=110,0,10,20 | d1=110,0,10,20 | r2=110,20,10,20 | d2=110,20,10,20 | r3=220,0,10,20 | d3=220,0,10,20 | r4=220,20,10,20 | d4=220,20,10,20",
        },
        .{
            .what = "two bodies with spacing, H60",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:60px;column-fill:auto"><table t=T style="border-spacing:0;border-spacing:6px"><tbody t=B style=""><tr t=r0 style=""><td t=d0 style="padding:0;">A</td></tr><tr t=r1 style=""><td t=d1 style="padding:0;">A</td></tr><tr t=r2 style=""><td t=d2 style="padding:0;">A</td></tr></tbody><tbody t=D style=""><tr t=r0 style=""><td t=d0 style="padding:0;">A</td></tr><tr t=r1 style=""><td t=d1 style="padding:0;">A</td></tr><tr t=r2 style=""><td t=d2 style="padding:0;">A</td></tr></tbody></table></div>
            ,
            .browser = "c=0,0,320,60 | T=0,0,22,60 + 110,0,22,60 + 220,0,22,52 | B=6,6,10,52 + 116,0,10,20 | r0=6,6,10,20 | d0=6,6,10,20 | r1=6,32,10,20 | d1=6,32,10,20 | r2=116,0,10,20 | d2=116,0,10,20 | D=116,26,10,26 + 226,0,10,46 | r0=116,26,10,20 | d0=116,26,10,20 | r1=226,0,10,20 | d1=226,0,10,20 | r2=226,26,10,20 | d2=226,26,10,20",
        },
        .{
            .what = "rows that are not parted, H50",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto"><table t=T style="border-spacing:0;"><tr t=r style="break-inside:avoid"><td t=d style="padding:0;">A<br>A</td></tr><tr t=s style="break-inside:avoid"><td t=e style="padding:0;">A<br>A</td></tr><tr t=u style="break-inside:avoid"><td t=f style="padding:0;">A<br>A</td></tr></table></div>
            ,
            .browser = "c=0,0,320,50 | T=0,0,10,50 + 110,0,10,50 + 220,0,10,40 | r=0,0,10,40 | d=0,0,10,40 | s=110,0,10,40 | e=110,0,10,40 | u=220,0,10,40 | f=220,0,10,40",
        },
        .{
            .what = "cells that are not parted, H50",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto"><table t=T style="border-spacing:0;"><tr t=r style=""><td t=d style="padding:0;break-inside:avoid">A<br>A</td></tr><tr t=s style=""><td t=e style="padding:0;break-inside:avoid">A<br>A</td></tr><tr t=u style=""><td t=f style="padding:0;break-inside:avoid">A<br>A</td></tr></table></div>
            ,
            .browser = "c=0,0,320,50 | T=0,0,10,50 + 110,0,10,50 + 220,0,10,40 | r=0,0,10,40 | d=0,0,10,40 | s=110,0,10,40 | e=110,0,10,40 | u=220,0,10,40 | f=220,0,10,40",
        },
        .{
            .what = "a group that is not parted, H50",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto"><table t=T style="border-spacing:0;"><tbody t=B style=""><tr t=r0 style=""><td t=d0 style="padding:0;">A</td></tr></tbody><tbody t=D style="break-inside:avoid"><tr t=r0 style=""><td t=d0 style="padding:0;">A</td></tr><tr t=r1 style=""><td t=d1 style="padding:0;">A</td></tr></tbody><tbody t=E style=""><tr t=r0 style=""><td t=d0 style="padding:0;">A</td></tr></tbody></table></div>
            ,
            .browser = "c=0,0,320,50 | T=0,0,10,50 + 110,0,10,50 + 220,0,10,20 | B=0,0,10,20 | r0=0,0,10,20 | d0=0,0,10,20 | D=110,0,10,40 | r0=110,0,10,20 | d0=110,0,10,20 | r1=110,20,10,20 | d1=110,20,10,20 | E=220,0,10,20 | r0=220,0,10,20 | d0=220,0,10,20",
        },
        .{
            .what = "a table that is not parted, H50",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto"><div t=a style="height:20px"></div><table t=T style="border-spacing:0;break-inside:avoid"><tr t=r0 style=""><td t=d0 style="padding:0;">A</td></tr><tr t=r1 style=""><td t=d1 style="padding:0;">A</td></tr></table></div>
            ,
            .browser = "c=0,0,320,50 | a=0,0,100,20 | T=110,0,10,40 | r0=110,0,10,20 | d0=110,0,10,20 | r1=110,20,10,20 | d1=110,20,10,20",
        },
        .{
            .what = "rows that stay together, H50",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto"><table t=T style="border-spacing:0;"><tr t=r style=""><td t=d style="padding:0;">A</td></tr><tr t=s style="break-after:avoid"><td t=e style="padding:0;">A</td></tr><tr t=u style=""><td t=f style="padding:0;">A</td></tr></table></div>
            ,
            .browser = "c=0,0,320,50 | T=0,0,10,50 + 110,0,10,40 | r=0,0,10,20 | d=0,0,10,20 | s=110,0,10,20 | e=110,0,10,20 | u=110,20,10,20 | f=110,20,10,20",
        },
        .{
            .what = "a table with a height, balanced",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;"><table t=T style="border-spacing:0;height:120px"><tr t=r0 style=""><td t=d0 style="padding:0;">A</td></tr><tr t=r1 style=""><td t=d1 style="padding:0;">A</td></tr><tr t=r2 style=""><td t=d2 style="padding:0;">A</td></tr></table></div>
            ,
            .browser = "c=0,0,320,40 | T=0,0,10,40 + 110,0,10,40 + 220,0,10,40 | r0=0,0,10,40 | d0=0,0,10,40 | r1=110,0,10,40 | d1=110,0,10,40 | r2=220,0,10,40 | d2=220,0,10,40",
        },
        .{
            .what = "a table with a height, H50",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto"><table t=T style="border-spacing:0;height:120px"><tr t=r0 style=""><td t=d0 style="padding:0;">A</td></tr><tr t=r1 style=""><td t=d1 style="padding:0;">A</td></tr><tr t=r2 style=""><td t=d2 style="padding:0;">A</td></tr></table></div>
            ,
            .browser = "c=0,0,320,50 | T=0,0,10,50 + 110,0,10,50 + 220,0,10,40 | r0=0,0,10,40 | d0=0,0,10,40 | r1=110,0,10,40 | d1=110,0,10,40 | r2=220,0,10,40 | d2=220,0,10,40",
        },
        .{
            .what = "a row with a height, H50",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto"><table t=T style="border-spacing:0;"><tr t=r style="height:70px"><td t=d style="padding:0;">A</td></tr><tr t=s style=""><td t=e style="padding:0;">A</td></tr></table></div>
            ,
            .browser = "c=0,0,320,50 | T=0,0,10,50 + 110,0,10,40 | r=0,0,10,50 + 110,0,10,20 | d=0,0,10,50 + 110,0,10,20 | s=110,20,10,20 | e=110,20,10,20",
        },
        .{
            .what = "a cell with a height, H50",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto"><table t=T style="border-spacing:0;"><tr t=r style=""><td t=d style="padding:0;height:70px">A</td><td t=e style="padding:0;">A</td></tr><tr t=s style=""><td t=f style="padding:0;">A</td><td t=g style="padding:0;">A</td></tr></table></div>
            ,
            .browser = "c=0,0,320,50 | T=0,0,20,50 + 110,0,20,40 | r=0,0,20,50 + 110,0,20,20 | d=0,0,10,50 + 110,0,10,20 | e=10,0,10,50 + 120,0,10,20 | s=110,20,20,20 | f=110,20,10,20 | g=120,20,10,20",
        },
        .{
            .what = "a cell with a height at the top, H50",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto"><table t=T style="border-spacing:0;"><tr t=r style=""><td t=d style="padding:0;height:70px;vertical-align:top">A</td><td t=e style="padding:0;vertical-align:top">A</td></tr><tr t=s style=""><td t=f style="padding:0;">A</td><td t=g style="padding:0;">A</td></tr></table></div>
            ,
            .browser = "c=0,0,320,50 | T=0,0,20,50 + 110,0,20,40 | r=0,0,20,50 + 110,0,20,20 | d=0,0,10,50 + 110,0,10,20 | e=10,0,10,50 + 120,0,10,20 | s=110,20,20,20 | f=110,20,10,20 | g=120,20,10,20",
        },
        .{
            .what = "a cell over two columns",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto"><table t=T style="border-spacing:0;"><tr t=r><td t=d colspan=2 style="padding:0">A</td></tr><tr t=r0 style=""><td t=d0 style="padding:0;">A</td><td t=e0 style="padding:0;">A</td></tr><tr t=r1 style=""><td t=d1 style="padding:0;">A</td><td t=e1 style="padding:0;">A</td></tr><tr t=r2 style=""><td t=d2 style="padding:0;">A</td><td t=e2 style="padding:0;">A</td></tr><tr t=r3 style=""><td t=d3 style="padding:0;">A</td><td t=e3 style="padding:0;">A</td></tr></table></div>
            ,
            .browser = "c=0,0,320,50 | T=0,0,20,50 + 110,0,20,50 + 220,0,20,20 | r=0,0,20,20 | d=0,0,20,20 | r0=0,20,20,20 | d0=0,20,10,20 | e0=10,20,10,20 | r1=110,0,20,20 | d1=110,0,10,20 | e1=120,0,10,20 | r2=110,20,20,20 | d2=110,20,10,20 | e2=120,20,10,20 | r3=220,0,20,20 | d3=220,0,10,20 | e3=230,0,10,20",
        },
        .{
            .what = "a caption of 3 lines, H50",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto"><table t=T style="border-spacing:0;"><caption t=C style="">C<br>C<br>C</caption><tr t=r0 style=""><td t=d0 style="padding:0;">A</td></tr><tr t=r1 style=""><td t=d1 style="padding:0;">A</td></tr><tr t=r2 style=""><td t=d2 style="padding:0;">A</td></tr></table></div>
            ,
            .browser = "c=0,0,320,50 | T=0,0,10,50 + 110,0,10,50 + 220,0,10,40 | C=0,0,10,50 + 110,0,10,20 | r0=110,20,10,20 | d0=110,20,10,20 | r1=220,0,10,20 | d1=220,0,10,20 | r2=220,20,10,20 | d2=220,20,10,20",
        },
        .{
            .what = "a table beside a block",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;"><div t=a style="height:30px"></div><table t=T style="border-spacing:0;"><tr t=r0 style=""><td t=d0 style="padding:0;">A</td></tr><tr t=r1 style=""><td t=d1 style="padding:0;">A</td></tr><tr t=r2 style=""><td t=d2 style="padding:0;">A</td></tr><tr t=r3 style=""><td t=d3 style="padding:0;">A</td></tr></table><div t=b style="height:30px"></div></div>
            ,
            .browser = "c=0,0,320,50 | a=0,0,100,30 | T=0,30,10,20 + 110,0,10,50 + 220,0,10,20 | r0=0,30,10,20 | d0=0,30,10,20 | r1=110,0,10,20 | d1=110,0,10,20 | r2=110,20,10,20 | d2=110,20,10,20 | r3=220,0,10,20 | d3=220,0,10,20 | b=220,20,100,30",
        },
        .{
            .what = "a table with margins, H50",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto"><div t=a style="height:30px"></div><table t=T style="border-spacing:0;margin:15px 5px"><tr t=r0 style=""><td t=d0 style="padding:0;">A</td></tr><tr t=r1 style=""><td t=d1 style="padding:0;">A</td></tr><tr t=r2 style=""><td t=d2 style="padding:0;">A</td></tr><tr t=r3 style=""><td t=d3 style="padding:0;">A</td></tr></table><div t=b style="height:30px"></div></div>
            ,
            .browser = "c=0,0,320,50 | a=0,0,100,30 | T=115,0,10,50 + 225,0,10,40 | r0=115,0,10,20 | d0=115,0,10,20 | r1=115,20,10,20 | d1=115,20,10,20 | r2=225,0,10,20 | d2=225,0,10,20 | r3=225,20,10,20 | d3=225,20,10,20 | b=330,0,100,30",
        },
        .{
            .what = "two tables, H50",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto"><table t=T style="border-spacing:0;"><tr t=r0 style=""><td t=d0 style="padding:0;">A</td></tr><tr t=r1 style=""><td t=d1 style="padding:0;">A</td></tr><tr t=r2 style=""><td t=d2 style="padding:0;">A</td></tr></table><table t=U style="border-spacing:0;"><tbody t=B style=""><tr t=z style=""><td t=k style="padding:0;">A</td></tr><tr t=w style=""><td t=l style="padding:0;">A</td></tr></tbody></table></div>
            ,
            .browser = "c=0,0,320,50 | T=0,0,10,50 + 110,0,10,20 | r0=0,0,10,20 | d0=0,0,10,20 | r1=0,20,10,20 | d1=0,20,10,20 | r2=110,0,10,20 | d2=110,0,10,20 | U=110,20,10,30 + 220,0,10,20 | B=110,20,10,20 + 220,0,10,20 | z=110,20,10,20 | k=110,20,10,20 | w=220,0,10,20 | l=220,0,10,20",
        },
        .{
            .what = "a table in a cell, H50",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto"><table t=T style="border-spacing:0;"><tr t=z style=""><td t=k style="padding:0;"><table t=U style="border-spacing:0;"><tr t=r0 style=""><td t=d0 style="padding:0;">A</td></tr><tr t=r1 style=""><td t=d1 style="padding:0;">A</td></tr><tr t=r2 style=""><td t=d2 style="padding:0;">A</td></tr><tr t=r3 style=""><td t=d3 style="padding:0;">A</td></tr></table></td><td t=l style="padding:0;vertical-align:top">A</td></tr></table></div>
            ,
            .browser = "c=0,0,320,50 | T=0,0,20,50 + 110,0,20,40 | z=0,0,20,50 + 110,0,20,40 | k=0,0,10,50 + 110,0,10,40 | U=0,0,10,50 + 110,0,10,40 | r0=0,0,10,20 | d0=0,0,10,20 | r1=0,20,10,20 | d1=0,20,10,20 | r2=110,0,10,20 | d2=110,0,10,20 | r3=110,20,10,20 | d3=110,20,10,20 | l=10,0,10,50 + 120,0,10,40",
        },
        .{
            .what = "blocks in a cell, H50",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto"><table t=T style="border-spacing:0;"><tr t=z style=""><td t=k style="padding:0;vertical-align:top"><div t=x style="height:30px"></div><div t=y style="height:30px"></div></td><td t=l style="padding:0;vertical-align:top"><div t=v style="height:80px"></div></td></tr></table></div>
            ,
            .browser = "c=0,0,320,50 | T=0,0,0,50 + 110,0,0,30 | z=0,0,0,50 + 110,0,0,30 | k=0,0,0,50 + 110,0,0,30 | x=0,0,0,30 | y=0,30,0,20 + 110,0,0,10 | l=0,0,0,50 + 110,0,0,30 | v=0,0,0,50 + 110,0,0,30",
        },
        .{
            .what = "blocks that stay whole in a cell, H50",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto"><table t=T style="border-spacing:0;"><tr t=z style=""><td t=k style="padding:0;vertical-align:top"><div t=x style="height:30px;overflow:hidden"></div><div t=y style="height:30px;overflow:hidden"></div></td><td t=l style="padding:0;vertical-align:top"><div t=v style="height:80px"></div></td></tr><tr t=w style=""><td t=m style="padding:0;">A</td></tr></table></div>
            ,
            .browser = "c=0,0,320,50 | T=0,0,10,50 + 110,0,10,50 | z=0,0,10,50 + 110,0,10,30 | k=0,0,10,50 + 110,0,10,30 | x=0,0,10,30 | y=110,0,10,30 | l=10,0,0,50 + 120,0,0,30 | v=10,0,0,50 + 120,0,0,30 | w=110,30,10,20 | m=110,30,10,20",
        },
        .{
            .what = "an inline table, H50",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto">B <table t=T style="border-spacing:0;display:inline-table"><tr t=r0 style=""><td t=d0 style="padding:0;">A</td></tr><tr t=r1 style=""><td t=d1 style="padding:0;">A</td></tr><tr t=r2 style=""><td t=d2 style="padding:0;">A</td></tr><tr t=r3 style=""><td t=d3 style="padding:0;">A</td></tr></table> B</div>
            ,
            .browser = "c=0,0,320,50 | T=20,0,10,80 | r0=20,0,10,20 | d0=20,0,10,20 | r1=20,20,10,20 | d1=20,20,10,20 | r2=20,40,10,20 | d2=20,40,10,20 | r3=20,60,10,20 | d3=20,60,10,20",
        },
        .{
            .what = "a floated table, H50",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto"><table t=T style="border-spacing:0;float:left"><tr t=r0 style=""><td t=d0 style="padding:0;">A</td></tr><tr t=r1 style=""><td t=d1 style="padding:0;">A</td></tr><tr t=r2 style=""><td t=d2 style="padding:0;">A</td></tr><tr t=r3 style=""><td t=d3 style="padding:0;">A</td></tr></table><div t=a>B<br>B<br>B<br>B</div></div>
            ,
            .browser = "c=0,0,320,50 | T=0,0,10,50 + 110,0,10,40 | r0=0,0,10,20 | d0=0,0,10,20 | r1=0,20,10,20 | d1=0,20,10,20 | r2=110,0,10,20 | d2=110,0,10,20 | r3=110,20,10,20 | d3=110,20,10,20 | a=0,0,100,50 + 110,0,100,40",
        },
        .{
            .what = "a table as wide as the column, H50",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto"><table t=T style="border-spacing:0;width:100%"><tr t=r0 style=""><td t=d0 style="padding:0;">A</td><td t=e0 style="padding:0;">A</td></tr><tr t=r1 style=""><td t=d1 style="padding:0;">A</td><td t=e1 style="padding:0;">A</td></tr><tr t=r2 style=""><td t=d2 style="padding:0;">A</td><td t=e2 style="padding:0;">A</td></tr><tr t=r3 style=""><td t=d3 style="padding:0;">A</td><td t=e3 style="padding:0;">A</td></tr></table></div>
            ,
            .browser = "c=0,0,320,50 | T=0,0,100,50 + 110,0,100,40 | r0=0,0,100,20 | d0=0,0,50,20 | e0=50,0,50,20 | r1=0,20,100,20 | d1=0,20,50,20 | e1=50,20,50,20 | r2=110,0,100,20 | d2=110,0,50,20 | e2=160,0,50,20 | r3=110,20,100,20 | d3=110,20,50,20 | e3=160,20,50,20",
        },
        .{
            .what = "a row across asks for all columns",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;"><table t=T style="border-spacing:0;"><tr t=z style=""><td t=k style="padding:0;"><div t=x style="column-span:all">A</div>B</td></tr><tr t=r0 style=""><td t=d0 style="padding:0;">A</td></tr><tr t=r1 style=""><td t=d1 style="padding:0;">A</td></tr></table></div>
            ,
            .browser = "c=0,0,320,40 | T=0,0,10,40 + 110,0,10,40 | z=0,0,10,40 | k=0,0,10,40 | x=0,0,10,20 | r0=110,0,10,20 | d0=110,0,10,20 | r1=110,20,10,20 | d1=110,20,10,20",
        },
        .{
            .what = "css rows without a table",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto"><div t=r style="display:table-row"><div t=d style="display:table-cell">A<br>A<br>A</div></div><div t=s style="display:table-row"><div t=e style="display:table-cell">A</div></div></div>
            ,
            .browser = "c=0,0,320,50 | r=0,0,10,50 + 110,0,10,20 | d=0,0,10,50 + 110,0,10,20 | s=110,20,10,20 | e=110,20,10,20",
        },
        .{
            .what = "cells in groups with spacing, H50",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto"><table t=T style="border-spacing:0;border-spacing:4px;border:2px solid;padding:3px"><tr t=r0 style=""><td t=d0 style="padding:0;">A</td></tr><tr t=r1 style=""><td t=d1 style="padding:0;">A</td></tr><tbody t=B style=""><tr t=r0 style=""><td t=d0 style="padding:0;">A</td></tr><tr t=r1 style=""><td t=d1 style="padding:0;">A</td></tr></tbody></table></div>
            ,
            .browser = "c=0,0,320,50 | T=0,0,28,50 + 110,0,28,50 + 220,0,28,29 | r0=9,9,10,20 | d0=9,9,10,20 | r1=119,0,10,20 | d1=119,0,10,20 | B=119,24,10,24 + 229,0,10,20 | r0=119,24,10,20 | d0=119,24,10,20 | r1=229,0,10,20 | d1=229,0,10,20",
        },
        .{
            .what = "an empty table with a height, H50",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto"><table t=T style="border-spacing:0;height:80px;width:20px"></table></div>
            ,
            .browser = "c=0,0,320,50 | T=0,0,20,50 + 110,0,20,30",
        },
    });
}

test "the header of a table is in each column that its rows go on in, and its footer in each but the last (CSS Tables 3 6.2)" {
    // (Chrome 160; Safari 27.3 passes its reference tests too, css/css-break/table/repeated-section. Firefox 162 has them again on paper alone.)
    try test_page.expectPieces(&.{
        .{
            .what = "a header is in each column again",
            .page =
            \\<div style="columns:4;column-fill:auto;column-gap:0;width:400px;height:100px"><table t=t style="border-spacing:0;width:100%"><thead style="break-inside:avoid"><tr><td style="padding:0"><div style="height:20px"></div></td></tr></thead><tbody><tr><td t=a style="padding:0"><div style="height:50px"></div></td></tr><tr><td t=b style="padding:0"><div style="height:120px"></div></td></tr></tbody></table></div>
            ,
            .browser = "t=0,0,100,100 + 100,0,100,100 + 200,0,100,30 | a=0,20,100,50 | b=0,70,100,30 + 100,20,100,80 + 200,20,100,10",
        },
        .{
            .what = "a footer, which is above the rows in the page",
            .page =
            \\<div style="columns:4;column-fill:auto;column-gap:0;width:400px;height:100px"><table t=t style="border-spacing:0;width:100%"><tfoot style="break-inside:avoid"><tr><td style="padding:0"><div style="height:20px"></div></td></tr></tfoot><tbody><tr><td t=a style="padding:0"><div style="height:50px"></div></td></tr><tr><td t=b style="padding:0"><div style="height:120px"></div></td></tr></tbody></table></div>
            ,
            .browser = "t=0,0,100,100 + 100,0,100,100 + 200,0,100,30 | a=0,0,100,50 | b=0,50,100,30 + 100,0,100,80 + 200,0,100,10",
        },
        .{
            .what = "both, with spacing between the rows",
            .page =
            \\<div style="columns:4;column-fill:auto;column-gap:0;width:400px;height:100px"><table t=t style="border-spacing:0 10px;width:100%"><thead style="break-inside:avoid"><tr><td style="padding:0"><div style="height:20px"></div></td></tr></thead><tfoot style="break-inside:avoid"><tr><td style="padding:0"><div style="height:10px"></div></td></tr></tfoot><tbody><tr><td t=a style="padding:0"><div style="height:30px"></div></td></tr><tr><td t=b style="padding:0"><div style="height:120px"></div></td></tr></tbody></table></div>
            ,
            .browser = "t=0,0,100,100 + 100,0,100,100 + 200,0,100,100 + 300,0,100,80 | a=0,40,100,30 | b=100,30,100,50 + 200,30,100,50 + 300,30,100,20",
        },
        .{
            .what = "one that is higher than a quarter of a column is there once",
            .page =
            \\<div style="columns:4;column-fill:auto;column-gap:0;width:400px;height:100px"><table t=t style="border-spacing:0;width:100%"><thead style="break-inside:avoid"><tr><td style="padding:0"><div style="height:26px"></div></td></tr></thead><tbody><tr><td t=a style="padding:0"><div style="height:50px"></div></td></tr><tr><td t=b style="padding:0"><div style="height:120px"></div></td></tr></tbody></table></div>
            ,
            .browser = "t=0,0,100,100 + 100,0,100,96 | a=0,26,100,50 | b=0,76,100,24 + 100,0,100,96",
        },
        .{
            .what = "and one that does not say that it is not to be parted",
            .page =
            \\<div style="columns:4;column-fill:auto;column-gap:0;width:400px;height:100px"><table t=t style="border-spacing:0;width:100%"><thead><tr><td style="padding:0"><div style="height:20px"></div></td></tr></thead><tbody><tr><td t=a style="padding:0"><div style="height:50px"></div></td></tr><tr><td t=b style="padding:0"><div style="height:120px"></div></td></tr></tbody></table></div>
            ,
            .browser = "t=0,0,100,100 + 100,0,100,90 | a=0,20,100,50 | b=0,70,100,30 + 100,0,100,90",
        },
        .{
            .what = "rows that are not to be parted, and a break that is asked for",
            .page =
            \\<div style="columns:4;column-fill:auto;column-gap:0;width:400px;height:100px"><table t=t style="border-spacing:0;width:100%"><thead style="break-inside:avoid"><tr><td style="padding:0"><div style="height:20px"></div></td></tr></thead><tbody><tr style="break-inside:avoid"><td t=a style="padding:0"><div style="height:50px"></div></td></tr><tr style="break-inside:avoid"><td t=b style="padding:0"><div style="height:50px"></div></td></tr><tr style="break-before:column"><td t=c style="padding:0"><div style="height:50px"></div></td></tr></tbody></table><div t=d style="height:5px"></div></div>
            ,
            .browser = "t=0,0,100,100 + 100,0,100,100 + 200,0,100,70 | a=0,20,100,50 | b=100,20,100,50 | c=200,20,100,50 | d=200,70,100,5",
        },
    });
}

test "what is in a cell that columns part stands at its top, and the cells beside it are as high as the row is there" {
    // Of 21 pages the three are alike on none; Chrome and Safari on 4 more.
    try test_page.expectPieces(&.{
        .{
            .what = "5 lines beside 1, top, H50",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto"><table t=T style="border-spacing:0;"><tr t=r style=""><td t=d  style="padding:0;vertical-align:top"><span t=D>A<br>A<br>A<br>A<br>A</span></td><td t=e  style="padding:0;vertical-align:top"><span t=E>A</span></td></tr></table></div>
            ,
            .browser = "c=0,0,320,50 | T=0,0,20,50 + 110,0,20,50 + 220,0,20,20 | r=0,0,20,50 + 110,0,20,50 + 220,0,20,20 | d=0,0,10,50 + 110,0,10,50 + 220,0,10,20 | D=0,5,10,10 + 0,25,10,10 + 110,5,10,10 + 110,25,10,10 + 220,5,10,10 | e=10,0,10,50 + 120,0,10,50 | E=10,5,10,10",
        },
        .{
            .what = "a row with a height of 60, a block before, top, H50",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto"><div t=a style="height:20px"></div><table t=T style="border-spacing:0;"><tr t=r style="height:60px"><td t=d  style="padding:0;vertical-align:top"><span t=D>A</span></td></tr></table></div>
            ,
            .browser = "c=0,0,320,50 | a=0,0,100,20 | T=0,20,10,30 + 110,0,10,30 | r=0,20,10,30 + 110,0,10,30 | d=0,20,10,30 + 110,0,10,30 | D=0,25,10,10",
        },
        .{
            .what = "5 lines beside 1, middle, H50",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto"><table t=T style="border-spacing:0;"><tr t=r style=""><td t=d  style="padding:0;vertical-align:top"><span t=D>A<br>A<br>A<br>A<br>A</span></td><td t=e  style="padding:0;vertical-align:middle"><span t=E>A</span></td></tr></table></div>
            ,
            .browser = "c=0,0,320,50 | T=0,0,20,50 + 110,0,20,50 + 220,0,20,20 | r=0,0,20,50 + 110,0,20,50 + 220,0,20,20 | d=0,0,10,50 + 110,0,10,50 + 220,0,10,20 | D=0,5,10,10 + 0,25,10,10 + 110,5,10,10 + 110,25,10,10 + 220,5,10,10 | e=10,0,10,50 + 120,0,10,50 | E=10,5,10,10",
        },
        .{
            .what = "5 lines beside 1, middle, both, H50",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto"><table t=T style="border-spacing:0;"><tr t=r style=""><td t=d  style="padding:0;vertical-align:middle"><span t=D>A<br>A<br>A<br>A<br>A</span></td><td t=e  style="padding:0;vertical-align:middle"><span t=E>A</span></td></tr></table></div>
            ,
            .browser = "c=0,0,320,50 | T=0,0,20,50 + 110,0,20,50 + 220,0,20,20 | r=0,0,20,50 + 110,0,20,50 + 220,0,20,20 | d=0,0,10,50 + 110,0,10,50 + 220,0,10,20 | D=0,5,10,10 + 0,25,10,10 + 110,5,10,10 + 110,25,10,10 + 220,5,10,10 | e=10,0,10,50 + 120,0,10,50 | E=10,5,10,10",
        },
        .{
            .what = "5 lines beside 3, middle, H50",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto"><table t=T style="border-spacing:0;"><tr t=r style=""><td t=d  style="padding:0;vertical-align:top"><span t=D>A<br>A<br>A<br>A<br>A</span></td><td t=e  style="padding:0;vertical-align:middle"><span t=E>A<br>A<br>A</span></td></tr></table></div>
            ,
            .browser = "c=0,0,320,50 | T=0,0,20,50 + 110,0,20,50 + 220,0,20,20 | r=0,0,20,50 + 110,0,20,50 + 220,0,20,20 | d=0,0,10,50 + 110,0,10,50 + 220,0,10,20 | D=0,5,10,10 + 0,25,10,10 + 110,5,10,10 + 110,25,10,10 + 220,5,10,10 | e=10,0,10,50 + 120,0,10,50 | E=10,5,10,10 + 10,25,10,10 + 120,5,10,10",
        },
        .{
            .what = "5 lines beside 1, bottom, H50",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto"><table t=T style="border-spacing:0;"><tr t=r style=""><td t=d  style="padding:0;vertical-align:top"><span t=D>A<br>A<br>A<br>A<br>A</span></td><td t=e  style="padding:0;vertical-align:bottom"><span t=E>A</span></td></tr></table></div>
            ,
            .browser = "c=0,0,320,50 | T=0,0,20,50 + 110,0,20,50 + 220,0,20,20 | r=0,0,20,50 + 110,0,20,50 + 220,0,20,20 | d=0,0,10,50 + 110,0,10,50 + 220,0,10,20 | D=0,5,10,10 + 0,25,10,10 + 110,5,10,10 + 110,25,10,10 + 220,5,10,10 | e=10,0,10,50 + 120,0,10,50 | E=10,5,10,10",
        },
        .{
            .what = "5 lines beside 1, bottom, both, H50",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto"><table t=T style="border-spacing:0;"><tr t=r style=""><td t=d  style="padding:0;vertical-align:bottom"><span t=D>A<br>A<br>A<br>A<br>A</span></td><td t=e  style="padding:0;vertical-align:bottom"><span t=E>A</span></td></tr></table></div>
            ,
            .browser = "c=0,0,320,50 | T=0,0,20,50 + 110,0,20,50 + 220,0,20,20 | r=0,0,20,50 + 110,0,20,50 + 220,0,20,20 | d=0,0,10,50 + 110,0,10,50 + 220,0,10,20 | D=0,5,10,10 + 0,25,10,10 + 110,5,10,10 + 110,25,10,10 + 220,5,10,10 | e=10,0,10,50 + 120,0,10,50 | E=10,5,10,10",
        },
        .{
            .what = "lines in a row that a break makes higher",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto"><table t=T style="border-spacing:0;"><tr t=r style=""><td t=d  style="padding:0;vertical-align:top"><span t=D>A<br>A<br>A<br>A</span></td><td t=e  style="padding:0;vertical-align:middle"><span t=E>A</span></td><td t=f  style="padding:0;vertical-align:bottom"><span t=F>A</span></td></tr><tr t=s style=""><td t=g  style="padding:0;"><span t=G>A</span></td></tr></table></div>
            ,
            .browser = "c=0,0,320,50 | T=0,0,30,50 + 110,0,30,50 + 220,0,30,20 | r=0,0,30,50 + 110,0,30,40 | d=0,0,10,50 + 110,0,10,40 | D=0,5,10,10 + 0,25,10,10 + 110,5,10,10 + 110,25,10,10 | e=10,0,10,50 + 120,0,10,40 | E=10,5,10,10 | f=20,0,10,50 + 130,0,10,40 | F=20,5,10,10 | s=220,0,30,20 | g=220,0,10,20 | G=220,5,10,10",
        },
        .{
            .what = "a row among others that a break makes higher",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto"><table t=T style="border-spacing:0;"><tr t=q style=""><td t=a  style="padding:0;"><span t=A>A</span></td></tr><tr t=r style=""><td t=d  style="padding:0;vertical-align:top"><span t=D>A<br>A</span></td><td t=e  style="padding:0;vertical-align:middle"><span t=E>A</span></td><td t=f  style="padding:0;vertical-align:bottom"><span t=F>A</span></td></tr><tr t=s style=""><td t=g  style="padding:0;"><span t=G>A</span></td></tr></table></div>
            ,
            .browser = "c=0,0,320,50 | T=0,0,30,50 + 110,0,30,50 + 220,0,30,20 | q=0,0,30,20 | a=0,0,10,20 | A=0,5,10,10 | r=110,0,30,40 | d=110,0,10,40 | D=110,5,10,10 + 110,25,10,10 | e=120,0,10,40 | E=120,15,10,10 | f=130,0,10,40 | F=130,25,10,10 | s=220,0,30,20 | g=220,0,10,20 | G=220,5,10,10",
        },
        .{
            .what = "a cell with its own padding and border",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto"><table t=T style="border-spacing:0;"><tr t=r style=""><td t=d  style="padding:0;vertical-align:top;border:2px solid;padding:4px"><span t=D>A<br>A<br>A</span></td><td t=e  style="padding:0;vertical-align:middle;border:2px solid;padding:4px"><span t=E>A</span></td></tr><tr t=s style=""><td t=g  style="padding:0;border:2px solid"><span t=G>A</span></td><td t=h  style="padding:0;"><span t=H>A</span></td></tr></table></div>
            ,
            .browser = "c=0,0,320,50 | T=0,0,44,50 + 110,0,44,50 | r=0,0,44,50 + 110,0,44,26 | d=0,0,22,50 + 110,0,22,26 | D=6,11,10,10 + 6,31,10,10 + 116,5,10,10 | e=22,0,22,50 + 132,0,22,26 | E=28,11,10,10 | s=110,26,44,24 | g=110,26,22,24 | G=112,33,10,10 | h=132,26,22,24 | H=132,33,10,10",
        },
        .{
            .what = "the table with a frame",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto"><table t=T style="border-spacing:0;border:3px solid;padding:4px;border-spacing:2px"><tr t=r style=""><td t=d  style="padding:0;vertical-align:top"><span t=D>A<br>A<br>A</span></td><td t=e  style="padding:0;vertical-align:top"><span t=E>A</span></td></tr><tr t=s style=""><td t=g  style="padding:0;"><span t=G>A</span></td><td t=h  style="padding:0;"><span t=H>A</span></td></tr></table></div>
            ,
            .browser = "c=0,0,320,50 | T=0,0,40,50 + 110,0,40,50 | r=9,9,22,41 + 119,0,22,20 | d=9,9,10,41 + 119,0,10,20 | D=9,14,10,10 + 9,34,10,10 + 119,5,10,10 | e=21,9,10,41 + 131,0,10,20 | E=21,14,10,10 | s=119,22,22,20 | g=119,22,10,20 | G=119,27,10,10 | h=131,22,10,20 | H=131,27,10,10",
        },
        .{
            .what = "the table with a frame, balanced",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;"><table t=T style="border-spacing:0;border:3px solid;padding:4px;border-spacing:2px"><tr t=r style=""><td t=d  style="padding:0;vertical-align:top"><span t=D>A<br>A<br>A</span></td><td t=e  style="padding:0;vertical-align:top"><span t=E>A</span></td></tr><tr t=s style=""><td t=g  style="padding:0;"><span t=G>A</span></td><td t=h  style="padding:0;"><span t=H>A</span></td></tr></table></div>
            ,
            .browser = "c=0,0,320,49 | T=0,0,40,49 + 110,0,40,49 | r=9,9,22,40 + 119,0,22,20 | d=9,9,10,40 + 119,0,10,20 | D=9,14,10,10 + 9,34,10,10 + 119,5,10,10 | e=21,9,10,40 + 131,0,10,20 | E=21,14,10,10 | s=119,22,22,20 | g=119,22,10,20 | G=119,27,10,10 | h=131,22,10,20 | H=131,27,10,10",
        },
        .{
            .what = "orphans in a cell",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto"><div t=a style="height:30px"></div><table t=T style="border-spacing:0;"><tr t=r style=""><td t=d  style="padding:0;vertical-align:top"><span t=D>A<br>A<br>A<br>A</span></td><td t=e  style="padding:0;vertical-align:top"><span t=E>A</span></td></tr></table></div>
            ,
            .browser = "c=0,0,320,50 | a=0,0,100,30 | T=110,0,20,50 + 220,0,20,40 | r=110,0,20,50 + 220,0,20,40 | d=110,0,10,50 + 220,0,10,40 | D=110,5,10,10 + 110,25,10,10 + 220,5,10,10 + 220,25,10,10 | e=120,0,10,50 + 230,0,10,40 | E=120,5,10,10",
        },
        .{
            .what = "no orphans in a cell",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto"><div t=a style="height:30px"></div><table t=T style="border-spacing:0;"><tr t=r style=""><td t=d  style="padding:0;vertical-align:top;orphans:1;widows:1"><span t=D>A<br>A<br>A<br>A</span></td><td t=e  style="padding:0;vertical-align:top"><span t=E>A</span></td></tr></table></div>
            ,
            .browser = "c=0,0,320,50 | a=0,0,100,30 | T=0,30,20,20 + 110,0,20,50 + 220,0,20,20 | r=0,30,20,20 + 110,0,20,50 + 220,0,20,20 | d=0,30,10,20 + 110,0,10,50 + 220,0,10,20 | D=0,35,10,10 + 110,5,10,10 + 110,25,10,10 + 220,5,10,10 | e=10,30,10,20 + 120,0,10,50 + 230,0,10,20 | E=10,35,10,10",
        },
        .{
            .what = "the second row has no room for a line",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:30px;column-fill:auto"><table t=T style="border-spacing:0;"><tr t=r style=""><td t=d  style="padding:0;"><span t=D>A</span></td><td t=e  style="padding:0;"><span t=E>A</span></td></tr><tr t=s style=""><td t=f  style="padding:0;"><span t=F>A</span></td><td t=g  style="padding:0;"><span t=G>A</span></td></tr></table></div>
            ,
            .browser = "c=0,0,320,30 | T=0,0,20,30 + 110,0,20,20 | r=0,0,20,20 | d=0,0,10,20 | D=0,5,10,10 | e=10,0,10,20 | E=10,5,10,10 | s=110,0,20,20 | f=110,0,10,20 | F=110,5,10,10 | g=120,0,10,20 | G=120,5,10,10",
        },
        .{
            .what = "an empty cell beside one that has no room",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:30px;column-fill:auto"><table t=T style="border-spacing:0;"><tr t=r style=""><td t=d  style="padding:0;"><span t=D>A</span></td><td t=e  style="padding:0;"><span t=E>A</span></td></tr><tr t=s style=""><td t=f  style="padding:0;"><span t=F>A</span></td><td t=g  style="padding:0;"></td></tr></table></div>
            ,
            .browser = "c=0,0,320,30 | T=0,0,20,30 + 110,0,20,20 | r=0,0,20,20 | d=0,0,10,20 | D=0,5,10,10 | e=10,0,10,20 | E=10,5,10,10 | s=110,0,20,20 | f=110,0,10,20 | F=110,5,10,10 | g=120,0,10,20",
        },
        .{
            .what = "a cell with a block without contents beside one",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:30px;column-fill:auto"><table t=T style="border-spacing:0;"><tr t=r style=""><td t=d  style="padding:0;"><span t=D>A</span></td><td t=e  style="padding:0;"><span t=E>A</span></td></tr><tr t=s style=""><td t=f  style="padding:0;"><span t=F>A</span></td><td t=g  style="padding:0;"><div t=v style="height:35px"></div></td></tr></table></div>
            ,
            .browser = "c=0,0,320,30 | T=0,0,20,30 + 110,0,20,30 + 220,0,20,5 | r=0,0,20,20 | d=0,0,10,20 | D=0,5,10,10 | e=10,0,10,20 | E=10,5,10,10 | s=110,0,20,30 + 220,0,20,5 | f=110,0,10,30 + 220,0,10,5 | F=110,5,10,10 | g=120,0,10,30 + 230,0,10,5 | v=120,0,10,30 + 230,0,10,5",
        },
        .{
            .what = "a cell whose block begins in the column",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:30px;column-fill:auto"><table t=T style="border-spacing:0;"><tr t=r style=""><td t=d  style="padding:0;"><span t=D>A</span></td><td t=e  style="padding:0;"><span t=E>A</span></td></tr><tr t=s style=""><td t=f  style="padding:0;vertical-align:top"><div t=w style="height:35px"></div></td><td t=g  style="padding:0;vertical-align:top"><div t=v style="height:15px"></div></td></tr></table></div>
            ,
            .browser = "c=0,0,320,30 | T=0,0,20,30 + 110,0,20,25 | r=0,0,20,20 | d=0,0,10,20 | D=0,5,10,10 | e=10,0,10,20 | E=10,5,10,10 | s=0,20,20,10 + 110,0,20,25 | f=0,20,10,10 + 110,0,10,25 | w=0,20,10,10 + 110,0,10,25 | g=10,20,10,10 + 120,0,10,25 | v=10,20,10,10 + 120,0,10,5",
        },
        .{
            .what = "a break asked for in a cell",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:100px;column-fill:auto"><table t=T style="border-spacing:0;"><tr t=r style=""><td t=d  style="padding:0;vertical-align:top"><div t=w style="height:15px"></div><div t=x style="height:15px;break-before:column"></div></td><td t=e  style="padding:0;vertical-align:top"><span t=E>A<br>A</span></td></tr><tr t=s style=""><td t=f  style="padding:0;"><span t=F>A</span></td><td t=g  style="padding:0;"><span t=G>A</span></td></tr></table></div>
            ,
            .browser = "c=0,0,320,100 | T=0,0,20,100 + 110,0,20,35 | r=0,0,20,100 + 110,0,20,15 | d=0,0,10,100 + 110,0,10,15 | w=0,0,10,15 | x=110,0,10,15 | e=10,0,10,100 | E=10,5,10,10 + 10,25,10,10 | s=110,15,20,20 | f=110,15,10,20 | F=110,20,10,10 | g=120,15,10,20 | G=120,20,10,10",
        },
        .{
            .what = "percentages in a cell",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto"><table t=T style="border-spacing:0;"><tr t=r style=""><td t=d  style="padding:0;height:80px"><div t=w style="height:50%">B</div></td><td t=e  style="padding:0;vertical-align:top"><span t=E>A</span></td></tr></table></div>
            ,
            .browser = "c=0,0,320,50 | T=0,0,20,50 + 110,0,20,30 | r=0,0,20,50 + 110,0,20,30 | d=0,0,10,50 + 110,0,10,30 | w=0,0,10,40 | e=10,0,10,50 + 120,0,10,30 | E=10,5,10,10",
        },
        .{
            .what = "three cells with text of 1 to 5 lines, balanced",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;"><table t=T style="border-spacing:0;"><tr t=r style=""><td t=d  style="padding:0;vertical-align:top"><span t=D>A<br>A<br>A<br>A<br>A</span></td><td t=e  style="padding:0;vertical-align:top"><span t=E>A<br>A<br>A</span></td><td t=f  style="padding:0;vertical-align:top"><span t=F>A</span></td></tr><tr t=s style=""><td t=g  style="padding:0;vertical-align:top"><span t=G>A</span></td><td t=h  style="padding:0;vertical-align:top"><span t=H>A<br>A<br>A<br>A</span></td><td t=i  style="padding:0;vertical-align:top"><span t=I>A<br>A</span></td></tr></table></div>
            ,
            .browser = "c=0,0,320,80 | T=0,0,30,80 + 110,0,30,80 + 220,0,30,40 | r=0,0,30,80 + 110,0,30,40 | d=0,0,10,80 + 110,0,10,40 | D=0,5,10,10 + 0,25,10,10 + 0,45,10,10 + 110,5,10,10 + 110,25,10,10 | e=10,0,10,80 + 120,0,10,40 | E=10,5,10,10 + 10,25,10,10 + 10,45,10,10 | f=20,0,10,80 + 130,0,10,40 | F=20,5,10,10 | s=110,40,30,40 + 220,0,30,40 | g=110,40,10,40 + 220,0,10,40 | G=110,45,10,10 | h=120,40,10,40 + 230,0,10,40 | H=120,45,10,10 + 120,65,10,10 + 230,5,10,10 + 230,25,10,10 | i=130,40,10,40 + 240,0,10,40 | I=130,45,10,10 + 130,65,10,10",
        },
    });
}

test "a cell over more rows than one ends where it does, and holds nothing up" {
    // Of 8 pages the three are alike on none.
    try test_page.expectPieces(&.{
        .{
            .what = "a cell over two rows, H50",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto"><table t=T style="border-spacing:0;"><tr t=r><td t=d rowspan=2 style="padding:0;vertical-align:top">A<br>A<br>A<br>A</td><td t=e style="padding:0;">A</td></tr><tr t=s style=""><td t=f style="padding:0;">A</td></tr><tr t=u style=""><td t=g style="padding:0;">A</td><td t=h style="padding:0;">A</td></tr></table></div>
            ,
            .browser = "c=0,0,320,50 | T=0,0,20,50 + 110,0,20,50 + 220,0,20,20 | r=0,0,20,40 + 110,0,20,0 | d=0,0,10,50 + 110,0,10,30 | e=10,0,10,40 | s=110,0,20,40 | f=120,0,10,40 | u=220,0,20,20 | g=220,0,10,20 | h=230,0,10,20",
        },
        .{
            .what = "a cell over three rows, H30",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:30px;column-fill:auto"><table t=T style="border-spacing:0;"><tr t=r><td t=d rowspan=3 style="padding:0">A</td><td t=e style="padding:0;">A</td></tr><tr t=s style=""><td t=f style="padding:0;">A</td></tr><tr t=u style=""><td t=g style="padding:0;">A</td></tr></table></div>
            ,
            .browser = "c=0,0,320,30 | T=0,0,20,30 + 110,0,20,30 + 220,0,20,20 | r=0,0,20,20 + 110,0,20,0 | d=0,0,10,30 + 110,0,10,30 | e=10,0,10,20 | s=110,0,20,20 | f=120,0,10,20 | u=220,0,20,20 | g=230,0,10,20",
        },
        .{
            .what = "a cell over three rows, balanced",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;"><table t=T style="border-spacing:0;"><tr t=r><td t=d rowspan=3 style="padding:0">A</td><td t=e style="padding:0;">A</td></tr><tr t=s style=""><td t=f style="padding:0;">A</td></tr><tr t=u style=""><td t=g style="padding:0;">A</td></tr></table></div>
            ,
            .browser = "c=0,0,320,20 | T=0,0,20,20 + 110,0,20,20 + 220,0,20,20 | r=0,0,20,20 + 110,0,20,0 + 220,0,20,0 | d=0,0,10,20 + 110,0,10,20 + 220,0,10,20 | e=10,0,10,20 | s=110,0,20,20 | f=120,0,10,20 | u=220,0,20,20 | g=230,0,10,20",
        },
        .{
            .what = "a tall cell over two rows, top, H50",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto"><table t=T style="border-spacing:0;"><tr t=r><td t=d rowspan=3 style="padding:0;vertical-align:top"><span t=D>A</span></td><td t=e  style="padding:0;"><span t=E>A</span></td></tr><tr t=s style=""><td t=f  style="padding:0;"><span t=F>A</span></td></tr><tr t=u style=""><td t=g  style="padding:0;"><span t=G>A</span></td></tr></table></div>
            ,
            .browser = "c=0,0,320,50 | T=0,0,20,50 + 110,0,20,20 | r=0,0,20,20 + 110,0,20,0 | d=0,0,10,50 + 110,0,10,10 | D=0,5,10,10 | e=10,0,10,20 | E=10,5,10,10 | s=0,20,20,20 | f=10,20,10,20 | F=10,25,10,10 | u=110,0,20,20 | g=120,0,10,20 | G=120,5,10,10",
        },
        .{
            .what = "a cell over two rows that is higher than both",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto"><table t=T style="border-spacing:0;"><tr t=r><td t=d rowspan=2 style="padding:0;vertical-align:top"><span t=D>A<br>A<br>A<br>A<br>A</span></td><td t=e  style="padding:0;"><span t=E>A</span></td></tr><tr t=s style=""><td t=f  style="padding:0;"><span t=F>A</span></td></tr><tr t=u style=""><td t=g  style="padding:0;"><span t=G>A</span></td><td t=h  style="padding:0;"><span t=H>A</span></td></tr></table></div>
            ,
            .browser = "c=0,0,320,50 | T=0,0,20,50 + 110,0,20,50 + 220,0,20,20 | r=0,0,20,50 + 110,0,20,0 + 220,0,20,0 | d=0,0,10,50 + 110,0,10,50 + 220,0,10,0 | D=0,5,10,10 + 0,25,10,10 + 110,5,10,10 + 110,25,10,10 + 220,5,10,10 | e=10,0,10,50 | E=10,20,10,10 | s=110,0,20,50 | f=120,0,10,50 | F=120,20,10,10 | u=220,0,20,20 | g=220,0,10,20 | G=220,5,10,10 | h=230,0,10,20 | H=230,5,10,10",
        },
        .{
            .what = "a cell over two rows and a group behind",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto"><table t=T style="border-spacing:0;"><tbody t=B><tr t=r><td t=d rowspan=2 style="padding:0;vertical-align:top"><span t=D>A<br>A<br>A<br>A<br>A</span></td><td t=e  style="padding:0;"><span t=E>A</span></td></tr><tr t=s style=""><td t=f  style="padding:0;"><span t=F>A</span></td></tr></tbody><tbody t=C><tr t=u style=""><td t=g  style="padding:0;"><span t=G>A</span></td><td t=h  style="padding:0;"><span t=H>A</span></td></tr></tbody></table></div>
            ,
            .browser = "c=0,0,320,50 | T=0,0,20,50 + 110,0,20,50 + 220,0,20,20 | B=0,0,20,50 + 110,0,20,50 + 220,0,20,0 | r=0,0,20,50 + 110,0,20,0 + 220,0,20,0 | d=0,0,10,50 + 110,0,10,50 + 220,0,10,0 | D=0,5,10,10 + 0,25,10,10 + 110,5,10,10 + 110,25,10,10 + 220,5,10,10 | e=10,0,10,50 | E=10,20,10,10 | s=110,0,20,50 | f=120,0,10,50 | F=120,20,10,10 | C=220,0,20,20 | u=220,0,20,20 | g=220,0,10,20 | G=220,5,10,10 | h=230,0,10,20 | H=230,5,10,10",
        },
        .{
            .what = "the last cell of a table over more rows",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:30px;column-fill:auto"><table t=T style="border-spacing:0;"><tr t=r><td t=d rowspan=2 style="padding:0;"><span t=D>A</span></td><td t=e  style="padding:0;"><span t=E>A</span></td></tr><tr t=s style=""><td t=f  style="padding:0;"><span t=F>A</span></td></tr></table><div t=z style="height:10px"></div></div>
            ,
            .browser = "c=0,0,320,30 | T=0,0,20,30 + 110,0,20,20 | r=0,0,20,20 + 110,0,20,0 | d=0,0,10,30 + 110,0,10,10 | D=0,5,10,10 | e=10,0,10,20 | E=10,5,10,10 | s=110,0,20,20 | f=120,0,10,20 | F=120,5,10,10 | z=110,20,100,10",
        },
        .{
            .what = "a tall cell in a frame",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:30px;column-fill:auto"><table t=T style="border-spacing:0;border:3px solid"><tr t=r><td t=d rowspan=2 style="padding:0;border:2px solid"><span t=D>A</span></td><td t=e  style="padding:0;"><span t=E>A</span></td></tr><tr t=s style=""><td t=f  style="padding:0;"><span t=F>A</span></td></tr></table><div t=z style="height:10px"></div></div>
            ,
            .browser = "c=0,0,320,30 | T=0,0,30,30 + 110,0,30,23 | r=3,3,24,20 + 113,0,24,0 | d=3,3,14,27 + 113,0,14,13 | D=5,10,10,10 | e=17,3,10,20 | E=17,8,10,10 | s=113,0,24,20 | f=127,0,10,20 | F=127,5,10,10 | z=110,23,100,7 + 220,0,100,3",
        },
    });
}

test "breaks before, in and after a table and its parts (CSS Fragmentation 3 3.1, 4.1)" {
    // Of 39 pages the three are alike on 1; Chrome and Safari on 6 more, Firefox and Safari on 11.
    try test_page.expectPieces(&.{
        .{
            .what = "a row that breaks before",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:100px;column-fill:auto"><table t=T style="border-spacing:0;"><tr t=r0 style=""><td t=d0 style="padding:0;">A</td></tr><tr t=r1 style=""><td t=d1 style="padding:0;">A</td></tr><tr t=z style="break-before:column"><td t=k style="padding:0;">A</td></tr><tr t=w style=""><td t=l style="padding:0;">A</td></tr></table></div>
            ,
            .browser = "c=0,0,320,100 | T=0,0,10,100 + 110,0,10,40 | r0=0,0,10,20 | d0=0,0,10,20 | r1=0,20,10,20 | d1=0,20,10,20 | z=110,0,10,20 | k=110,0,10,20 | w=110,20,10,20 | l=110,20,10,20",
        },
        .{
            .what = "a group that breaks before",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:100px;column-fill:auto"><table t=T style="border-spacing:0;"><tbody t=B style=""><tr t=r0 style=""><td t=d0 style="padding:0;">A</td></tr><tr t=r1 style=""><td t=d1 style="padding:0;">A</td></tr></tbody><tbody t=D style="break-before:column"><tr t=r0 style=""><td t=d0 style="padding:0;">A</td></tr><tr t=r1 style=""><td t=d1 style="padding:0;">A</td></tr></tbody></table></div>
            ,
            .browser = "c=0,0,320,100 | T=0,0,10,100 + 110,0,10,40 | B=0,0,10,40 | r0=0,0,10,20 | d0=0,0,10,20 | r1=0,20,10,20 | d1=0,20,10,20 | D=110,0,10,40 | r0=110,0,10,20 | d0=110,0,10,20 | r1=110,20,10,20 | d1=110,20,10,20",
        },
        .{
            .what = "a row that breaks after",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:100px;column-fill:auto"><table t=T style="border-spacing:0;"><tr t=z style="break-after:column"><td t=k style="padding:0;">A</td></tr><tr t=r0 style=""><td t=d0 style="padding:0;">A</td></tr><tr t=r1 style=""><td t=d1 style="padding:0;">A</td></tr></table></div>
            ,
            .browser = "c=0,0,320,100 | T=0,0,10,100 + 110,0,10,40 | z=0,0,10,20 | k=0,0,10,20 | r0=110,0,10,20 | d0=110,0,10,20 | r1=110,20,10,20 | d1=110,20,10,20",
        },
        .{
            .what = "rows whose groups avoid",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto"><div t=a style="height:20px"></div><table t=T style="border-spacing:0;"><thead t=H style="break-after:avoid"><tr t=x style=""><td t=h  style="padding:0;"><span t=X>A</span></td></tr></thead><tbody t=B><tr t=r style=""><td t=d  style="padding:0;"><span t=D>A</span></td></tr><tr t=s style=""><td t=e  style="padding:0;"><span t=E>A</span></td></tr></tbody></table></div>
            ,
            .browser = "c=0,0,320,50 | a=0,0,100,20 | T=110,0,10,50 + 220,0,10,20 | H=110,0,10,20 | x=110,0,10,20 | h=110,0,10,20 | X=110,5,10,10 | B=110,20,10,20 + 220,0,10,20 | r=110,20,10,20 | d=110,20,10,20 | D=110,25,10,10 | s=220,0,10,20 | e=220,0,10,20 | E=220,5,10,10",
        },
        .{
            .what = "spacing 10 above a row without room",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto"><div t=a style="height:25px"></div><table t=T style="border-spacing:0;border-spacing:10px"><tr t=r0 style=""><td t=d0  style="padding:0;">A</td></tr><tr t=r1 style=""><td t=d1  style="padding:0;">A</td></tr></table></div>
            ,
            .browser = "c=0,0,320,50 | a=0,0,100,25 | T=110,0,30,50 + 220,0,30,30 | r0=120,10,10,20 | d0=120,10,10,20 | r1=230,0,10,20 | d1=230,0,10,20",
        },
        .{
            .what = "no spacing and a border above a row without room",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto"><div t=a style="height:25px"></div><table t=T style="border-spacing:0;border:6px solid"><tr t=r0 style=""><td t=d0  style="padding:0;">A</td></tr><tr t=r1 style=""><td t=d1  style="padding:0;">A</td></tr></table></div>
            ,
            .browser = "c=0,0,320,50 | a=0,0,100,25 | T=110,0,22,50 + 220,0,22,26 | r0=116,6,10,20 | d0=116,6,10,20 | r1=226,0,10,20 | d1=226,0,10,20",
        },
        .{
            .what = "padding above a row without room",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto"><div t=a style="height:25px"></div><table t=T style="border-spacing:0;padding:10px"><tr t=r0 style=""><td t=d0  style="padding:0;">A</td></tr><tr t=r1 style=""><td t=d1  style="padding:0;">A</td></tr></table></div>
            ,
            .browser = "c=0,0,320,50 | a=0,0,100,25 | T=110,0,30,50 + 220,0,30,30 | r0=120,10,10,20 | d0=120,10,10,20 | r1=230,0,10,20 | d1=230,0,10,20",
        },
        .{
            .what = "spacing 10 at the first row, first in the column",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:25px;column-fill:auto"><table t=T style="border-spacing:0;border-spacing:10px"><tr t=r0 style=""><td t=d0  style="padding:0;">A</td></tr><tr t=r1 style=""><td t=d1  style="padding:0;">A</td></tr><tr t=r2 style=""><td t=d2  style="padding:0;">A</td></tr></table></div>
            ,
            .browser = "c=0,0,320,25 | T=0,0,30,25 + 110,0,30,25 + 220,0,30,25 + 330,0,30,25 | r0=10,10,10,15 + 120,0,10,20 | d0=10,10,10,15 + 120,0,10,20 | r1=230,0,10,20 | d1=230,0,10,20 | r2=340,0,10,20 | d2=340,0,10,20",
        },
        .{
            .what = "spacing 30, more than the column",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:25px;column-fill:auto"><table t=T style="border-spacing:0;border-spacing:30px"><tr t=r0 style=""><td t=d0  style="padding:0;">A</td></tr><tr t=r1 style=""><td t=d1  style="padding:0;">A</td></tr><tr t=r2 style=""><td t=d2  style="padding:0;">A</td></tr></table></div>
            ,
            .browser = "c=0,0,320,25 | T=0,0,70,25 + 110,0,70,25 + 220,0,70,25 + 330,0,70,25 | r0=140,0,10,20 | d0=140,0,10,20 | r1=250,0,10,20 | d1=250,0,10,20 | r2=360,0,10,20 | d2=360,0,10,20",
        },
        .{
            .what = "spacing behind the last row",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto"><table t=T style="border-spacing:0;border-spacing:5px"><tr t=r0 style=""><td t=d0  style="padding:0;">A</td></tr><tr t=r1 style=""><td t=d1  style="padding:0;">A</td></tr></table><div t=z style="height:10px"></div></div>
            ,
            .browser = "c=0,0,320,50 | T=0,0,20,50 | r0=5,5,10,20 | d0=5,5,10,20 | r1=5,30,10,20 | d1=5,30,10,20 | z=110,0,100,10",
        },
        .{
            .what = "spacing behind the last row that has no room",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:45px;column-fill:auto"><table t=T style="border-spacing:0;border-spacing:4px"><tr t=r0 style=""><td t=d0  style="padding:0;">A</td></tr><tr t=r1 style=""><td t=d1  style="padding:0;">A</td></tr></table><div t=z style="height:10px"></div></div>
            ,
            .browser = "c=0,0,320,45 | T=0,0,18,45 + 110,0,18,24 | r0=4,4,10,20 | d0=4,4,10,20 | r1=114,0,10,20 | d1=114,0,10,20 | z=110,24,100,10",
        },
        .{
            .what = "padding and border below without room",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:45px;column-fill:auto"><table t=T style="border-spacing:0;border:4px solid;padding:2px 0"><tr t=r0 style=""><td t=d0  style="padding:0;">A</td></tr><tr t=r1 style=""><td t=d1  style="padding:0;">A</td></tr></table><div t=z style="height:10px"></div></div>
            ,
            .browser = "c=0,0,320,45 | T=0,0,18,45 + 110,0,18,26 | r0=4,6,10,20 | d0=4,6,10,20 | r1=114,0,10,20 | d1=114,0,10,20 | z=110,26,100,10",
        },
        .{
            .what = "spacing and border below without room",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:45px;column-fill:auto"><table t=T style="border-spacing:0;border:4px solid;border-spacing:0 2px"><tr t=r0 style=""><td t=d0  style="padding:0;">A</td></tr><tr t=r1 style=""><td t=d1  style="padding:0;">A</td></tr></table><div t=z style="height:10px"></div></div>
            ,
            .browser = "c=0,0,320,45 | T=0,0,18,45 + 110,0,18,26 | r0=4,6,10,20 | d0=4,6,10,20 | r1=114,0,10,20 | d1=114,0,10,20 | z=110,26,100,10",
        },
        .{
            .what = "the bottom frame alone goes to the next column",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:44px;column-fill:auto"><table t=T style="border-spacing:0;border-bottom:8px solid"><tr t=r0 style=""><td t=d0  style="padding:0;">A</td></tr><tr t=r1 style=""><td t=d1  style="padding:0;">A</td></tr></table><div t=z style="height:10px"></div></div>
            ,
            .browser = "c=0,0,320,44 | T=0,0,10,44 + 110,0,10,28 | r0=0,0,10,20 | d0=0,0,10,20 | r1=110,0,10,20 | d1=110,0,10,20 | z=110,28,100,10",
        },
        .{
            .what = "groups with spacing: a break between two groups",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto"><table t=T style="border-spacing:0;border-spacing:3px"><tbody t=B style=""><tr t=r0 style=""><td t=d0  style="padding:0;">A</td></tr><tr t=r1 style=""><td t=d1  style="padding:0;">A</td></tr></tbody><tbody t=D style=""><tr t=r2 style=""><td t=d2  style="padding:0;">A</td></tr><tr t=r3 style=""><td t=d3  style="padding:0;">A</td></tr></tbody></table></div>
            ,
            .browser = "c=0,0,320,50 | T=0,0,16,50 + 110,0,16,46 | B=3,3,10,43 | r0=3,3,10,20 | d0=3,3,10,20 | r1=3,26,10,20 | d1=3,26,10,20 | D=113,0,10,43 | r2=113,0,10,20 | d2=113,0,10,20 | r3=113,23,10,20 | d3=113,23,10,20",
        },
        .{
            .what = "break-before on the first row",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:100px;column-fill:auto"><div t=a style="height:20px"></div><table t=T style="border-spacing:0;"><tr t=z style="break-before:column"><td t=k  style="padding:0;">A</td></tr><tr t=r0 style=""><td t=d0  style="padding:0;">A</td></tr></table></div>
            ,
            .browser = "c=0,0,320,100 | a=0,0,100,20 | T=110,0,10,40 | z=110,0,10,20 | k=110,0,10,20 | r0=110,20,10,20 | d0=110,20,10,20",
        },
        .{
            .what = "break-before on the first group",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:100px;column-fill:auto"><div t=a style="height:20px"></div><table t=T style="border-spacing:0;"><tbody t=B style="break-before:column"><tr t=r0 style=""><td t=d0  style="padding:0;">A</td></tr><tr t=r1 style=""><td t=d1  style="padding:0;">A</td></tr></tbody></table></div>
            ,
            .browser = "c=0,0,320,100 | a=0,0,100,20 | T=110,0,10,40 | B=110,0,10,40 | r0=110,0,10,20 | d0=110,0,10,20 | r1=110,20,10,20 | d1=110,20,10,20",
        },
        .{
            .what = "break-before on the first cell",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:100px;column-fill:auto"><div t=a style="height:20px"></div><table t=T style="border-spacing:0;"><tr t=z style=""><td t=k  style="padding:0;break-before:column">A</td></tr><tr t=r0 style=""><td t=d0  style="padding:0;">A</td></tr></table></div>
            ,
            .browser = "c=0,0,320,100 | a=0,0,100,20 | T=110,0,10,40 | z=110,0,10,20 | k=110,0,10,20 | r0=110,20,10,20 | d0=110,20,10,20",
        },
        .{
            .what = "break-before on the table",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:100px;column-fill:auto"><div t=a style="height:20px"></div><table t=T style="border-spacing:0;break-before:column"><tr t=r0 style=""><td t=d0  style="padding:0;">A</td></tr><tr t=r1 style=""><td t=d1  style="padding:0;">A</td></tr></table></div>
            ,
            .browser = "c=0,0,320,100 | a=0,0,100,20 | T=110,0,10,40 | r0=110,0,10,20 | d0=110,0,10,20 | r1=110,20,10,20 | d1=110,20,10,20",
        },
        .{
            .what = "break-after on the last row",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:100px;column-fill:auto"><table t=T style="border-spacing:0;"><tr t=r0 style=""><td t=d0  style="padding:0;">A</td></tr><tr t=z style="break-after:column"><td t=k  style="padding:0;">A</td></tr></table><div t=z style="height:20px"></div></div>
            ,
            .browser = "c=0,0,320,100 | T=0,0,10,40 | r0=0,0,10,20 | d0=0,0,10,20 | z=0,20,10,20 | k=0,20,10,20 | z=110,0,100,20",
        },
        .{
            .what = "break-after on the last group",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:100px;column-fill:auto"><table t=T style="border-spacing:0;"><tbody t=B style="break-after:column"><tr t=r0 style=""><td t=d0  style="padding:0;">A</td></tr><tr t=r1 style=""><td t=d1  style="padding:0;">A</td></tr></tbody></table><div t=z style="height:20px"></div></div>
            ,
            .browser = "c=0,0,320,100 | T=0,0,10,40 | B=0,0,10,40 | r0=0,0,10,20 | d0=0,0,10,20 | r1=0,20,10,20 | d1=0,20,10,20 | z=110,0,100,20",
        },
        .{
            .what = "break-after on the last row of the first group",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:100px;column-fill:auto"><table t=T style="border-spacing:0;"><tbody t=B style=""><tr t=r0 style=""><td t=d0  style="padding:0;">A</td></tr><tr t=r1 style=""><td t=d1  style="padding:0;">A</td></tr><tr t=y style="break-after:column"><td t=k  style="padding:0;">A</td></tr></tbody><tbody t=D style=""><tr t=r2 style=""><td t=d2  style="padding:0;">A</td></tr><tr t=r3 style=""><td t=d3  style="padding:0;">A</td></tr></tbody></table></div>
            ,
            .browser = "c=0,0,320,100 | T=0,0,10,100 + 110,0,10,40 | B=0,0,10,60 | r0=0,0,10,20 | d0=0,0,10,20 | r1=0,20,10,20 | d1=0,20,10,20 | y=0,40,10,20 | k=0,40,10,20 | D=110,0,10,40 | r2=110,0,10,20 | d2=110,0,10,20 | r3=110,20,10,20 | d3=110,20,10,20",
        },
        .{
            .what = "break-before on the first row of the second group",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:100px;column-fill:auto"><table t=T style="border-spacing:0;"><tbody t=B style=""><tr t=r0 style=""><td t=d0  style="padding:0;">A</td></tr><tr t=r1 style=""><td t=d1  style="padding:0;">A</td></tr></tbody><tbody t=D style=""><tr t=y style="break-before:column"><td t=k  style="padding:0;">A</td></tr><tr t=r2 style=""><td t=d2  style="padding:0;">A</td></tr><tr t=r3 style=""><td t=d3  style="padding:0;">A</td></tr></tbody></table></div>
            ,
            .browser = "c=0,0,320,100 | T=0,0,10,100 + 110,0,10,60 | B=0,0,10,40 | r0=0,0,10,20 | d0=0,0,10,20 | r1=0,20,10,20 | d1=0,20,10,20 | D=110,0,10,60 | y=110,0,10,20 | k=110,0,10,20 | r2=110,20,10,20 | d2=110,20,10,20 | r3=110,40,10,20 | d3=110,40,10,20",
        },
        .{
            .what = "break-after avoid on the first group",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto"><div t=a style="height:10px"></div><table t=T style="border-spacing:0;"><tbody t=B style="break-after:avoid"><tr t=r0 style=""><td t=d0  style="padding:0;">A</td></tr></tbody><tbody t=D style=""><tr t=r1 style=""><td t=d1  style="padding:0;">A</td></tr><tr t=r2 style=""><td t=d2  style="padding:0;">A</td></tr></tbody></table></div>
            ,
            .browser = "c=0,0,320,50 | a=0,0,100,10 | T=0,10,10,40 + 110,0,10,20 | B=0,10,10,20 | r0=0,10,10,20 | d0=0,10,10,20 | D=0,30,10,20 + 110,0,10,20 | r1=0,30,10,20 | d1=0,30,10,20 | r2=110,0,10,20 | d2=110,0,10,20",
        },
        .{
            .what = "break-before on a cell in the second row",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:100px;column-fill:auto"><table t=T style="border-spacing:0;"><tr t=r0 style=""><td t=d0  style="padding:0;">A</td></tr><tr t=z style=""><td t=k  style="padding:0;">A</td><td t=l  style="padding:0;break-before:column">A</td></tr><tr t=r1 style=""><td t=d1  style="padding:0;">A</td></tr></table></div>
            ,
            .browser = "c=0,0,320,100 | T=0,0,20,100 + 110,0,20,40 | r0=0,0,20,20 | d0=0,0,10,20 | z=110,0,20,20 | k=110,0,10,20 | l=120,0,10,20 | r1=110,20,20,20 | d1=110,20,10,20",
        },
        .{
            .what = "break-before on a block in the second row",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:100px;column-fill:auto"><table t=T style="border-spacing:0;"><tr t=r0 style=""><td t=d0  style="padding:0;">A</td></tr><tr t=z style=""><td t=k  style="padding:0;"><div t=m style="break-before:column">A</div></td></tr><tr t=r1 style=""><td t=d1  style="padding:0;">A</td></tr></table></div>
            ,
            .browser = "c=0,0,320,100 | T=0,0,10,100 + 110,0,10,40 | r0=0,0,10,20 | d0=0,0,10,20 | z=110,0,10,20 | k=110,0,10,20 | m=110,0,10,20 | r1=110,20,10,20 | d1=110,20,10,20",
        },
        .{
            .what = "a table that keeps together and does not fit",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto"><div t=a style="height:20px"></div><table t=T style="border-spacing:0;break-inside:avoid"><tr t=r0 style=""><td t=d0  style="padding:0;">A</td></tr><tr t=r1 style=""><td t=d1  style="padding:0;">A</td></tr><tr t=r2 style=""><td t=d2  style="padding:0;">A</td></tr><tr t=r3 style=""><td t=d3  style="padding:0;">A</td></tr></table></div>
            ,
            .browser = "c=0,0,320,50 | a=0,0,100,20 | T=110,0,10,50 + 220,0,10,40 | r0=110,0,10,20 | d0=110,0,10,20 | r1=110,20,10,20 | d1=110,20,10,20 | r2=220,0,10,20 | d2=220,0,10,20 | r3=220,20,10,20 | d3=220,20,10,20",
        },
        .{
            .what = "a row of 3 lines that keeps together, first",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:45px;column-fill:auto"><table t=T style="border-spacing:0;"><tr t=r style="break-inside:avoid"><td t=d  style="padding:0;"><span t=D>A<br>A<br>A</span></td></tr></table></div>
            ,
            .browser = "c=0,0,320,45 | T=0,0,10,45 + 110,0,10,20 | r=0,0,10,45 + 110,0,10,20 | d=0,0,10,45 + 110,0,10,20 | D=0,5,10,10 + 0,25,10,10 + 110,5,10,10",
        },
        .{
            .what = "a group that keeps together in a table that has more",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:60px;column-fill:auto"><table t=T style="border-spacing:0;"><tr t=r0 style=""><td t=d0  style="padding:0;">A</td></tr><tbody t=D style="break-inside:avoid"><tr t=r1 style=""><td t=d1  style="padding:0;">A</td></tr><tr t=r2 style=""><td t=d2  style="padding:0;">A</td></tr><tr t=r3 style=""><td t=d3  style="padding:0;">A</td></tr></tbody><tbody t=E style=""><tr t=r4 style=""><td t=d4  style="padding:0;">A</td></tr></tbody></table></div>
            ,
            .browser = "c=0,0,320,60 | T=0,0,10,60 + 110,0,10,60 + 220,0,10,20 | r0=0,0,10,20 | d0=0,0,10,20 | D=110,0,10,60 | r1=110,0,10,20 | d1=110,0,10,20 | r2=110,20,10,20 | d2=110,20,10,20 | r3=110,40,10,20 | d3=110,40,10,20 | E=220,0,10,20 | r4=220,0,10,20 | d4=220,0,10,20",
        },
        .{
            .what = "a flex container in a cell",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto"><table t=T style="border-spacing:0;"><tr t=z style=""><td t=k  style="padding:0;vertical-align:top"><div t=f style="display:flex"><div t=x style="height:70px;width:10px"></div><div t=y>A<br>A<br>A</div></div></td></tr><tr t=r0 style=""><td t=d0  style="padding:0;">A</td></tr></table></div>
            ,
            .browser = "c=0,0,320,50 | T=0,0,20,50 + 110,0,20,40 | z=0,0,20,50 + 110,0,20,20 | k=0,0,20,50 + 110,0,20,20 | f=0,0,20,50 + 110,0,20,20 | x=0,0,10,50 + 110,0,10,20 | y=10,0,10,50 + 120,0,10,20 | r0=110,20,20,20 | d0=110,20,20,20",
        },
        .{
            .what = "a table in a float in columns",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto"><div t=f style="float:left;width:30px"><table t=T style="border-spacing:0;"><tr t=r0 style=""><td t=d0  style="padding:0;">A</td></tr><tr t=r1 style=""><td t=d1  style="padding:0;">A</td></tr><tr t=r2 style=""><td t=d2  style="padding:0;">A</td></tr><tr t=r3 style=""><td t=d3  style="padding:0;">A</td></tr></table></div>B<br>B<br>B<br>B</div>
            ,
            .browser = "c=0,0,320,50 | f=0,0,30,50 + 110,0,30,40 | T=0,0,10,50 + 110,0,10,40 | r0=0,0,10,20 | d0=0,0,10,20 | r1=0,20,10,20 | d1=0,20,10,20 | r2=110,0,10,20 | d2=110,0,10,20 | r3=110,20,10,20 | d3=110,20,10,20",
        },
        .{
            .what = "a table in a block with padding",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto"><div t=f style="padding:8px"><table t=T style="border-spacing:0;"><tr t=r0 style=""><td t=d0  style="padding:0;">A</td></tr><tr t=r1 style=""><td t=d1  style="padding:0;">A</td></tr><tr t=r2 style=""><td t=d2  style="padding:0;">A</td></tr><tr t=r3 style=""><td t=d3  style="padding:0;">A</td></tr></table></div></div>
            ,
            .browser = "c=0,0,320,50 | f=0,0,100,50 + 110,0,100,48 | T=8,8,10,42 + 118,0,10,40 | r0=8,8,10,20 | d0=8,8,10,20 | r1=8,28,10,20 | d1=8,28,10,20 | r2=118,0,10,20 | d2=118,0,10,20 | r3=118,20,10,20 | d3=118,20,10,20",
        },
        .{
            .what = "a table as high as its container",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:80px;column-fill:auto"><div t=f style="height:120px"><table t=T style="border-spacing:0;height:100%"><tr t=r0 style=""><td t=d0  style="padding:0;">A</td></tr><tr t=r1 style=""><td t=d1  style="padding:0;">A</td></tr><tr t=r2 style=""><td t=d2  style="padding:0;">A</td></tr></table></div></div>
            ,
            .browser = "c=0,0,320,80 | f=0,0,100,80 + 110,0,100,40 | T=0,0,10,80 + 110,0,10,40 | r0=0,0,10,40 | d0=0,0,10,40 | r1=0,40,10,40 | d1=0,40,10,40 | r2=110,0,10,40 | d2=110,0,10,40",
        },
        .{
            .what = "cells of several heights, collapsed",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto"><table t=T style="border-spacing:0;border-collapse:collapse"><tr t=r style=""><td t=d  style="padding:0;border:4px solid"><span t=D>A<br>A<br>A</span></td><td t=e  style="padding:0;border:4px solid"><span t=E>A</span></td></tr><tr t=s style=""><td t=f  style="padding:0;border:4px solid"><span t=F>A</span></td><td t=g  style="padding:0;border:4px solid"><span t=G>A</span></td></tr></table></div>
            ,
            .browser = "c=0,0,320,50 | T=0,0,32,50 + 110,0,32,48 | r=2,2,28,48 + 112,0,28,22 | d=2,2,14,48 + 112,0,14,22 | D=4,9,10,10 + 4,29,10,10 + 114,5,10,10 | e=16,2,14,48 + 126,0,14,22 | E=18,9,10,10 | s=112,22,28,24 | f=112,22,14,24 | F=114,29,10,10 | g=126,22,14,24 | G=128,29,10,10",
        },
        .{
            .what = "an empty row with a height",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto"><table t=T style="border-spacing:0;"><tr t=r0 style=""><td t=d0  style="padding:0;">A</td></tr><tr t=z style="height:50px"></tr><tr t=r1 style=""><td t=d1  style="padding:0;">A</td></tr></table></div>
            ,
            .browser = "c=0,0,320,50 | T=0,0,10,50 + 110,0,10,40 | r0=0,0,10,20 | d0=0,0,10,20 | z=0,20,10,30 + 110,0,10,20 | r1=110,20,10,20 | d1=110,20,10,20",
        },
        .{
            .what = "a table that says break-inside avoid in a block that is parted",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;"><div t=a style="height:30px"></div><table t=T style="border-spacing:0;break-inside:avoid"><tr t=r0 style=""><td t=d0  style="padding:0;">A</td></tr><tr t=r1 style=""><td t=d1  style="padding:0;">A</td></tr></table><div t=z style="height:30px"></div></div>
            ,
            .browser = "c=0,0,320,40 | a=0,0,100,30 | T=110,0,10,40 | r0=110,0,10,20 | d0=110,0,10,20 | r1=110,20,10,20 | d1=110,20,10,20 | z=220,0,100,30",
        },
        .{
            .what = "direction rtl",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto;direction:rtl"><table t=T style="border-spacing:0;"><tr t=r0 style=""><td t=d0  style="padding:0;">A</td><td t=e0  style="padding:0;">A</td></tr><tr t=r1 style=""><td t=d1  style="padding:0;">A</td><td t=e1  style="padding:0;">A</td></tr><tr t=r2 style=""><td t=d2  style="padding:0;">A</td><td t=e2  style="padding:0;">A</td></tr><tr t=r3 style=""><td t=d3  style="padding:0;">A</td><td t=e3  style="padding:0;">A</td></tr></table></div>
            ,
            .browser = "c=0,0,320,50 | T=300,0,20,50 + 190,0,20,40 | r0=300,0,20,20 | d0=310,0,10,20 | e0=300,0,10,20 | r1=300,20,20,20 | d1=310,20,10,20 | e1=300,20,10,20 | r2=190,0,20,20 | d2=200,0,10,20 | e2=190,0,10,20 | r3=190,20,20,20 | d3=200,20,10,20 | e3=190,20,10,20",
        },
        .{
            .what = "relative cells",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto"><table t=T style="border-spacing:0;"><tr t=r style=""><td t=d  style="padding:0;position:relative;top:3px">A</td></tr><tr t=s style="position:relative;left:2px"><td t=e  style="padding:0;">A</td></tr><tr t=u style="position:relative;left:2px"><td t=f  style="padding:0;">A</td></tr></table></div>
            ,
            .browser = "c=0,0,320,50 | T=0,0,10,50 + 110,0,10,20 | r=0,0,10,20 | d=0,3,10,20 | s=2,20,10,20 | e=2,20,10,20 | u=112,0,10,20 | f=112,0,10,20",
        },
        .{
            .what = "a positioned box in a cell",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto"><table t=T style="border-spacing:0;"><tr t=r0 style=""><td t=d0  style="padding:0;">A</td></tr><tr t=r1 style=""><td t=d1  style="padding:0;">A</td></tr><tr t=s style=""><td t=e  style="padding:0;position:relative"><div t=p style="position:absolute;top:2px;left:3px;width:5px;height:5px"></div>A</td></tr></table></div>
            ,
            .browser = "c=0,0,320,50 | T=0,0,10,50 + 110,0,10,20 | r0=0,0,10,20 | d0=0,0,10,20 | r1=0,20,10,20 | d1=0,20,10,20 | s=110,0,10,20 | e=110,0,10,20 | p=113,2,5,5",
        },
    });
}

test "tables in an article, and lists of links" {
    // Of 15 pages the three are alike on 2; Chrome and Firefox on 3 more, Chrome and Safari on 1.
    try test_page.expectPieces(&.{
        .{
            .what = "a page, 4",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:120px;column-gap:16px"><div t=n1 style="margin:16px 0">AAAAAA</div><div t=n2 style="margin:16px 0;height:90px;overflow:hidden"></div><table t=n3 style="border-spacing:0;margin:16px 0;width:100%"><tr t=n4><td t=n5 style="padding:4px">AAA</td><td t=n6 style="padding:4px">AAAAAAAAA</td></tr><tr t=n7><td t=n8 style="padding:4px">AAAAAAA<br>BBBBB</td><td t=n9 style="padding:4px">AAAAAAAAA</td></tr><tr t=n10><td t=n11 style="padding:4px">AAAAAAAAA</td><td t=n12 style="padding:4px">AAA</td></tr><tr t=n13><td t=n14 style="padding:4px">AAA</td><td t=n15 style="padding:4px">AAAAAAAAA</td></tr><tr t=n16><td t=n17 style="padding:4px">AAAAAA</td><td t=n18 style="padding:4px">AAA</td></tr><tr t=n19><td t=n20 style="padding:4px">AAAAAAAA<br>BBB</td><td t=n21 style="padding:4px">AAAAAAA</td></tr><tr t=n22><td t=n23 style="padding:4px">AAAA<br>BBBBBBBB</td><td t=n24 style="padding:4px">AAAAAAA</td></tr><tr t=n25><td t=n26 style="padding:4px">AAA<br>BBBBBBB</td><td t=n27 style="padding:4px">AAAAA</td></tr></table><div t=n28 style="margin:16px 0;padding-left:20px"><div t=n29 style="margin-bottom:4px">AAAAAAAAA<br>BBBBBBBBB</div><div t=n30 style="margin-bottom:4px">AAAAA</div><div t=n31 style="margin-bottom:4px">AAAA</div><div t=n32 style="margin-bottom:4px">AAAAAAA</div><div t=n33 style="margin-bottom:4px">AAAA</div><div t=n34 style="margin-bottom:4px">AAAAAAAAA</div></div><div t=n35 style="margin:16px 0">AAAAAAAAA<br>BBB<br>AAAAAA</div><table t=n36 style="border-spacing:0;margin:16px 0;width:100%"><tr t=n37><td t=n38 style="padding:4px">AAAAAAAAA</td><td t=n39 style="padding:4px">AAAA</td></tr><tr t=n40><td t=n41 style="padding:4px">AAAAAAA<br>BBBBBBB</td><td t=n42 style="padding:4px">AAA</td></tr><tr t=n43><td t=n44 style="padding:4px">AAAAA<br>BBBBBBBBB</td><td t=n45 style="padding:4px">AAAAAAAAA</td></tr><tr t=n46><td t=n47 style="padding:4px">AAAAAAAAA</td><td t=n48 style="padding:4px">AAA</td></tr><tr t=n49><td t=n50 style="padding:4px">AAA</td><td t=n51 style="padding:4px">AAAAAA</td></tr><tr t=n52><td t=n53 style="padding:4px">AAAAAAAAA</td><td t=n54 style="padding:4px">AAAAAAA</td></tr><tr t=n55><td t=n56 style="padding:4px">AAAAA<br>BBBB</td><td t=n57 style="padding:4px">AAA</td></tr><tr t=n58><td t=n59 style="padding:4px">AAAAAA<br>BBBBBBBB</td><td t=n60 style="padding:4px">AAAAAAA</td></tr></table></div><div t=y>Y</div>
            ,
            .browser = "c=0,0,400,366 | n1=0,16,122.656,20 | n2=0,52,122.656,90 | n3=0,158,196,208 + 138.672,0,196,96 | n4=0,158,196,28 | n5=0,158,98,28 | n6=98,158,98,28 | n7=0,186,196,48 | n8=0,186,98,48 | n9=98,186,98,48 | n10=0,234,196,28 | n11=0,234,98,28 | n12=98,234,98,28 | n13=0,262,196,28 | n14=0,262,98,28 | n15=98,262,98,28 | n16=0,290,196,28 | n17=0,290,98,28 | n18=98,290,98,28 | n19=0,318,196,48 | n20=0,318,98,48 | n21=98,318,98,48 | n22=138.672,0,196,48 | n23=138.672,0,98,48 | n24=236.672,0,98,48 | n25=138.672,48,196,48 | n26=138.672,48,98,48 | n27=236.672,48,98,48 | n28=138.672,112,122.656,160 | n29=158.672,112,102.656,40 | n30=158.672,156,102.656,20 | n31=158.672,180,102.656,20 | n32=158.672,204,102.656,20 | n33=158.672,228,102.656,20 | n34=158.672,252,102.656,20 | n35=138.672,288,122.656,60 | n36=277.328,0,196,304 | n37=277.328,0,196,28 | n38=277.328,0,98,28 | n39=375.328,0,98,28 | n40=277.328,28,196,48 | n41=277.328,28,98,48 | n42=375.328,28,98,48 | n43=277.328,76,196,48 | n44=277.328,76,98,48 | n45=375.328,76,98,48 | n46=277.328,124,196,28 | n47=277.328,124,98,28 | n48=375.328,124,98,28 | n49=277.328,152,196,28 | n50=277.328,152,98,28 | n51=375.328,152,98,28 | n52=277.328,180,196,28 | n53=277.328,180,98,28 | n54=375.328,180,98,28 | n55=277.328,208,196,48 | n56=277.328,208,98,48 | n57=375.328,208,98,48 | n58=277.328,256,196,48 | n59=277.328,256,98,48 | n60=375.328,256,98,48 | y=0,366,400,20",
        },
        .{
            .what = "a page, 12",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:2;column-gap:0"><div t=n1 style="margin:24px 0 8px;line-height:28px;break-after:avoid">AAAAAA</div><div t=n2 style="margin:16px 0;height:120px;overflow:hidden"></div><div t=n3 style="margin:16px 0">AAAAAAAAA<br>BBBBBBB<br>AAAA<br>BBB</div><div t=n4 style="margin:16px 0">AAA<br>BBBBBBB<br>AAAAA<br>BBBBBBBB<br>AAAA<br>BBBB<br>AAAAAA<br>BBBBBBBBB</div><div t=n5 style="margin:24px 0 8px;line-height:28px;break-after:avoid">AAA</div><div t=n6 style="margin:16px;padding:8px;border-left:3px solid">AAAAAAA<br>BBB<br>AAAAAA</div><div t=n7 style="margin:16px 0">AAAAA<br>BBBBB<br>AAAAAAAAA<br>BBBBB<br>AAAAAAAA<br>BBBBBBBB</div><div t=n8 style="margin:24px 0 8px;line-height:28px;break-after:avoid">AAAAAAAA</div><div t=n9 style="margin:24px 0 8px;line-height:28px;break-after:avoid">AAAAAAAAA<br>BBBB</div><div t=n10 style="margin:16px 0">AAAAAA<br>BBBBBBBB<br>AAAAAAAAA<br>BBBB</div><div t=n11 style="margin:16px 0">AAAAAAAAA<br>BBB</div><div t=n12 style="float:left;width:40px;height:40px;margin:4px 8px 4px 0"></div><div t=n13 style="margin:16px 0">AAAAAAAA<br>BBBB<br>AAAAAA<br>BBBBBB</div></div><div t=y>Y</div>
            ,
            .browser = "c=0,0,400,576 | n1=0,24,200,28 | n2=0,68,200,120 | n3=0,204,200,80 | n4=0,300,200,160 | n5=0,484,200,28 | n6=16,528,168,48 + 216,0,168,28 | n7=200,44,200,120 | n8=200,188,200,28 | n9=200,240,200,56 | n10=200,312,200,80 | n11=200,408,200,40 | n12=200,468,40,40 | n13=200,464,200,80 | y=0,576,400,20",
        },
        .{
            .what = "a page, 33",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:2;column-gap:0"><div t=n37 style="column-span:all;margin:16px 0;line-height:30px">AAAA</div><div t=n1 style="margin:16px 0">AAAAAA<br>BBBBBB</div><div t=n2 style="margin:16px 0;padding-left:20px"><div t=n3 style="margin-bottom:4px">AAAAA<br>BBBBBBB</div><div t=n4 style="margin-bottom:4px">AAAAAAAAA<br>BBBBBBB</div><div t=n5 style="margin-bottom:4px">AAAAAA</div><div t=n6 style="margin-bottom:4px">AAAAA</div><div t=n7 style="margin-bottom:4px">AAAAAAAA<br>BBB</div><div t=n8 style="margin-bottom:4px">AAAAAA</div></div><div t=n9 style="margin:16px 0">AAAAAAAA<br>BBBBB<br>AAAAAAAAA<br>BBBBBBBB<br>AAAAAAAAA<br>BBBBBBB<br>AAAA</div><div t=n10 style="margin:16px 0;padding-left:20px"><div t=n11 style="margin-bottom:4px">AAA</div><div t=n12 style="margin-bottom:4px">AAAAAAAAA</div></div><div t=n13 style="margin:16px 0;padding-left:20px"><div t=n14 style="margin-bottom:4px">AAAA</div><div t=n15 style="margin-bottom:4px">AAA<br>BBB</div><div t=n16 style="margin-bottom:4px">AAAAAAA<br>BBBBBBB</div><div t=n17 style="margin-bottom:4px">AAAAAA</div><div t=n18 style="margin-bottom:4px">AAAAAAA<br>BBBBB</div><div t=n19 style="margin-bottom:4px">AAAAAA</div></div><div t=n20 style="float:left;width:40px;height:40px;margin:4px 8px 4px 0"></div><div t=n21 style="margin:16px 0">AAAAAAAAA<br>BBBB<br>AAAAAA<br>BBB<br>AAA<br>BBBBBBBBB</div><div t=n22 style="margin:16px 0;height:90px;overflow:hidden"></div><div t=n23 style="margin:16px 0;padding-left:20px"><div t=n24 style="margin-bottom:4px">AAAAAAAAA</div><div t=n25 style="margin-bottom:4px">AAAAAA<br>BBBBBB</div><div t=n26 style="margin-bottom:4px">AAAAAAAA<br>BBBBB</div><div t=n27 style="margin-bottom:4px">AAAAAAA</div><div t=n28 style="margin-bottom:4px">AAAAAA<br>BBBBBBB</div><div t=n29 style="margin-bottom:4px">AAAAAAA<br>BBBBBB</div></div><div t=n30 style="margin:24px 0 8px;line-height:28px;break-after:avoid">AAAAAAAA</div><div t=n31 style="margin:16px 0;padding-left:20px"><div t=n32 style="margin-bottom:4px">AAAAAAAA</div><div t=n33 style="margin-bottom:4px">AAAA</div><div t=n34 style="margin-bottom:4px">AAAAA<br>BBB</div></div><div t=n35 style="margin:16px;padding:8px;border-left:3px solid">AAAAAAAAA<br>BBBB</div><div t=n36 style="margin:16px 0">AAAAAAA</div></div><div t=y>Y</div>
            ,
            .browser = "c=0,0,400,793 | n37=0,16,400,30 | n1=0,78,200,40 | n2=0,134,200,200 | n3=20,134,180,40 | n4=20,178,180,40 | n5=20,222,180,20 | n6=20,246,180,20 | n7=20,270,180,40 | n8=20,314,180,20 | n9=0,350,200,140 | n10=0,506,200,44 | n11=20,506,180,20 | n12=20,530,180,20 | n13=0,566,200,200 | n14=20,566,180,20 | n15=20,590,180,40 | n16=20,634,180,40 | n17=20,678,180,20 | n18=20,702,180,40 | n19=20,746,180,20 | n20=0,786,40,7 + 200,62,40,33 | n21=200,62,200,120 | n22=200,198,200,90 | n23=200,304,200,220 | n24=220,304,180,20 | n25=220,328,180,40 | n26=220,372,180,40 | n27=220,416,180,20 | n28=220,440,180,40 | n29=220,484,180,40 | n30=200,548,200,28 | n31=200,592,200,88 | n32=220,592,180,20 | n33=220,616,180,20 | n34=220,640,180,40 | n35=216,696,168,56 | n36=200,768,200,20 | y=0,793,400,20",
        },
        .{
            .what = "a page, 47",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:2;column-gap:20px"><div t=n1 style="margin:16px 0">AAAAA</div><div t=n2 style="margin:16px 0">AAAAAAAAA</div><div t=n3 style="margin:24px 0 8px;line-height:28px;break-after:avoid">AAA<br>BBBB</div><div t=n4 style="margin:16px 0">AAAA<br>BBBBB<br>AAAAAAA<br>BBBBB<br>AAAAAAA<br>BBBBB<br>AAAAA<br>BBBBBB</div><div t=n5 style="margin:16px 0">AAAAAAAA<br>BBBBBBB<br>AAAAAAAA<br>BBBBBBB<br>AAAAAA<br>BBBB<br>AAAAAA</div><div t=n6 style="margin:16px 0">AAAAAA<br>BBBBBBBB<br>AAAAAAA<br>BBBBB<br>AAA<br>BBB<br>AAAAAA</div><div t=n7 style="margin:16px 0">AAA<br>BBB</div><div t=n8 style="margin:16px 0">AAAAAA<br>BBBBB<br>AAAAAAAAA<br>BBBBBBB<br>AAAAA<br>BBBBBBBBB</div></div><div t=y>Y</div>
            ,
            .browser = "c=0,0,400,424 | n1=0,16,190,20 | n2=0,52,190,20 | n3=0,96,190,56 | n4=0,168,190,160 | n5=0,344,190,80 + 210,0,190,60 | n6=210,76,190,140 | n7=210,232,190,40 | n8=210,288,190,120 | y=0,424,400,20",
        },
        .{
            .what = "a page, 71",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:4 90px;column-gap:0"><div t=n1 style="margin:16px 0">AAAAAAAAA<br>BBBBBBBBB<br>AAAA<br>BBBBB<br>AAAAAAAAA<br>BBBBBBB</div><div t=n2 style="margin:16px 0">AAA<br>BBBBB<br>AAA<br>BBBBBBB<br>AAAAAAA<br>BBBBBBB</div><div t=n3 style="margin:16px 0">AAAAAA<br>BBBBBBBB<br>AAAA<br>BBBB<br>AAAAA<br>BBBBBBB<br>AAAAA</div><table t=n4 style="border-spacing:0;margin:16px 0;width:100%"><tr t=n5><td t=n6 style="padding:4px">AAA</td><td t=n7 style="padding:4px">AAAAA</td></tr><tr t=n8><td t=n9 style="padding:4px">AAAAA<br>BBBBBBB</td><td t=n10 style="padding:4px">AAAAA</td></tr><tr t=n11><td t=n12 style="padding:4px">AAAAAAAAA</td><td t=n13 style="padding:4px">AAA</td></tr><tr t=n14><td t=n15 style="padding:4px">AAAAAAAAA</td><td t=n16 style="padding:4px">AAAAAAA</td></tr><tr t=n17><td t=n18 style="padding:4px">AAAAAAAA<br>BBBBBB</td><td t=n19 style="padding:4px">AAA</td></tr></table></div><div t=y>Y</div>
            ,
            .browser = "c=0,0,400,176 | n1=0,16,100,120 | n2=100,0,100,120 | n3=100,136,100,40 + 200,0,100,100 | n4=200,116,176,60 + 300,0,176,152 | n5=200,116,176,28 | n6=200,116,98,28 | n7=298,116,78,28 | n8=300,0,176,48 | n9=300,0,98,48 | n10=398,0,78,48 | n11=300,48,176,28 | n12=300,48,98,28 | n13=398,48,78,28 | n14=300,76,176,28 | n15=300,76,98,28 | n16=398,76,78,28 | n17=300,104,176,48 | n18=300,104,98,48 | n19=398,104,78,48 | y=0,176,400,20",
        },
        .{
            .what = "a page, 95",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:20px"><div t=n4 style="margin-bottom:20px;padding:8px;border:1px solid"><div t=n1 style="height:90px;overflow:hidden"></div><div t=n2 style="margin:8px 0;line-height:24px">AAAAAA<br>BBBBB</div><div t=n3>AAAAAAAAA<br>BBBBBB<br>AAAAAAAAA</div></div><div t=n8 style="margin-bottom:8px;padding:12px;break-inside:avoid"><div t=n5 style="height:150px;overflow:hidden"></div><div t=n6 style="margin:8px 0;line-height:24px">AAAAAAAA</div><div t=n7>AAAAAAA</div></div><div t=n15 style="margin-bottom:20px;padding:8px;border:1px solid"><div t=n9 style="height:120px;overflow:hidden"></div><div t=n10 style="margin:8px 0;line-height:24px">AAAA<br>BBBBBBB</div><div t=n11>AAAA<br>BBBBBBBBB</div><div t=n12 style="display:flex;margin-top:8px"><div t=n13 style="width:30px;height:16px"></div><div t=n14 style="width:30px;height:16px"></div></div></div><div t=n18 style="margin-bottom:8px;padding:0px;border:1px solid"><div t=n16 style="height:60px;overflow:hidden"></div><div t=n17>AAAA<br>BBBBBBBBB<br>AAA<br>BBBBBB</div></div><div t=n21 style="margin-bottom:8px;padding:8px"><div t=n19 style="height:150px;overflow:hidden"></div><div t=n20>AAAAA<br>BBBB<br>AAAAAAA<br>BBBBBBB<br>AAAA<br>BBBBBBB</div></div></div><div t=y>Y</div>
            ,
            .browser = "c=0,0,400,481 | n4=0,0,120,232 | n1=9,9,102,90 | n2=9,107,102,48 | n3=9,163,102,60 | n8=140,0,120,234 | n5=152,12,96,150 | n6=152,170,96,24 | n7=152,202,96,20 | n15=140,242,120,239 + 280,0,120,25 | n9=149,251,102,120 | n10=149,379,102,48 | n11=149,435,102,40 | n12=289,0,102,16 | n13=289,0,30,16 | n14=319,0,30,16 | n18=280,45,120,142 | n16=281,46,118,60 | n17=281,106,118,80 | n21=280,195,120,286 | n19=288,203,104,150 | n20=288,353,104,120 | y=0,481,400,20",
        },
        .{
            .what = "a page, 118",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:2;column-gap:16px"><div t=n3 style="margin-bottom:16px;padding:12px;break-inside:avoid"><div t=n1 style="margin:8px 0;line-height:24px">AAAAAAAA</div><div t=n2>AAAAAA<br>BBBBBBB<br>AAAAAAA<br>BBBBB<br>AAAA<br>BBBBB</div></div><div t=n7 style="margin-bottom:16px;padding:0px;break-inside:avoid;border:1px solid"><div t=n4 style="height:90px;overflow:hidden"></div><div t=n5 style="margin:8px 0;line-height:24px">AAAA<br>BBBB</div><div t=n6>AAAAA<br>BBBBBBB<br>AAAA<br>BBBBB</div></div><div t=n12 style="margin-bottom:8px;padding:12px;break-inside:avoid"><div t=n8>AAAA<br>BBBBB</div><div t=n9 style="display:flex;margin-top:8px"><div t=n10 style="width:30px;height:16px"></div><div t=n11 style="width:30px;height:16px"></div></div></div><div t=n17 style="margin-bottom:16px;padding:0px;break-inside:avoid"><div t=n13>AAAA<br>BBBBBB<br>AAAAAA<br>BBBB<br>AAAAA<br>BBB</div><div t=n14 style="display:flex;margin-top:8px"><div t=n15 style="width:30px;height:16px"></div><div t=n16 style="width:30px;height:16px"></div></div></div><div t=n20 style="margin-bottom:16px;padding:0px;break-inside:avoid"><div t=n18 style="height:150px;overflow:hidden"></div><div t=n19>AAAAAAA<br>BBBBBB<br>AAAAAAAA<br>BBBBBBBB<br>AAAAAAA</div></div></div><div t=y>Y</div>
            ,
            .browser = "c=0,0,400,506 | n3=0,0,192,184 | n1=12,20,168,24 | n2=12,52,168,120 | n7=0,200,192,236 | n4=1,201,190,90 | n5=1,299,190,48 | n6=1,355,190,80 | n12=208,0,192,88 | n8=220,12,168,40 | n9=220,60,168,16 | n10=220,60,30,16 | n11=250,60,30,16 | n17=208,96,192,144 | n13=208,96,192,120 | n14=208,224,192,16 | n15=208,224,30,16 | n16=238,224,30,16 | n20=208,256,192,250 | n18=208,256,192,150 | n19=208,406,192,100 | y=0,506,400,20",
        },
        .{
            .what = "a page, 144",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:120px;column-gap:16px"><div t=n1 style="">AAAAAAA</div><div t=n2 style="break-inside:avoid">AAAAAAA</div><div t=n3 style="padding:4px 0">AAAAAAA</div><div t=n4 style="">AAA</div><div t=n5 style="break-inside:avoid">AAAAAAAA</div><div t=n6 style="">AAAA</div><div t=n7 style="">AAAAAAAA</div><div t=n8 style="">AAAA</div><div t=n9 style="">AAAAAAAAA</div><div t=n10 style="padding:4px 0">AAAAAAA</div><div t=n11 style="">AAAAAA</div><div t=n12 style="margin-bottom:4px">AAAAAA</div><div t=n13 style="padding:4px 0">AAAAA</div><div t=n14 style="break-inside:avoid">AAAAA</div><div t=n15 style="margin-bottom:4px">AAAAAAA</div><div t=n16 style="padding:4px 0">AAAAAAA</div></div><div t=y>Y</div>
            ,
            .browser = "c=0,0,400,128 | n1=0,0,122.656,20 | n2=0,20,122.656,20 | n3=0,40,122.656,28 | n4=0,68,122.656,20 | n5=0,88,122.656,20 | n6=0,108,122.656,20 | n7=138.672,0,122.656,20 | n8=138.672,20,122.656,20 | n9=138.672,40,122.656,20 | n10=138.672,60,122.656,28 | n11=138.672,88,122.656,20 | n12=138.672,108,122.656,20 | n13=277.328,0,122.656,28 | n14=277.328,28,122.656,20 | n15=277.328,48,122.656,20 | n16=277.328,72,122.656,28 | y=0,128,400,20",
        },
        .{
            .what = "a page, 171",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:2;column-gap:20px;height:300px;column-fill:auto"><div t=n1 style="padding:4px 0">AAAAA</div><div t=n2 style="padding:4px 0">AAAAAAAAA</div><div t=n3 style="break-inside:avoid">AAAAAAA</div></div><div t=y>Y</div>
            ,
            .browser = "c=0,0,400,300 | n1=0,0,190,28 | n2=0,28,190,28 | n3=0,56,190,20 | y=0,300,400,20",
        },
        .{
            .what = "a page, 196",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:20px"><div t=n1 style="margin-bottom:4px">AAAAAAA</div><div t=n2 style="break-inside:avoid">AAAAAAAA</div><div t=n3 style="margin-bottom:4px">AAAAAAAA</div><div t=n4 style="">AAAAAAAA</div><div t=n5 style="break-inside:avoid">AAAA</div><div t=n6 style="">AAAAAAA</div><div t=n7 style="break-inside:avoid">AAAAAAAAA</div><div t=n8 style="break-inside:avoid">AAAAAAA</div><div t=n9 style="padding:4px 0">AAA</div><div t=n10 style="padding:4px 0">AAAAA</div><div t=n11 style="padding:4px 0">AAAAAAAAA</div><div t=n12 style="margin-bottom:4px">AAAAAAAAA</div><div t=n13 style="break-inside:avoid">AAA</div><div t=n14 style="">AAAAAAA</div><div t=n15 style="break-inside:avoid">AAAAAAAAA</div><div t=n16 style="padding:4px 0">AAAAA</div><div t=n17 style="margin-bottom:4px">AAAAAAAA</div><div t=n18 style="padding:4px 0">AAAAAAAAA</div><div t=n19 style="">AAAAAA</div><div t=n20 style="margin-bottom:4px">AAA</div></div><div t=y>Y</div>
            ,
            .browser = "c=0,0,400,160 | n1=0,0,120,20 | n2=0,24,120,20 | n3=0,44,120,20 | n4=0,68,120,20 | n5=0,88,120,20 | n6=0,108,120,20 | n7=0,128,120,20 | n8=140,0,120,20 | n9=140,20,120,28 | n10=140,48,120,28 | n11=140,76,120,28 | n12=140,104,120,20 | n13=140,128,120,20 | n14=280,0,120,20 | n15=280,20,120,20 | n16=280,40,120,28 | n17=280,68,120,20 | n18=280,92,120,28 | n19=280,120,120,20 | n20=280,140,120,20 | y=0,160,400,20",
        },
        .{
            .what = "a page, 222",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:2;column-gap:0"><div t=n2 style="margin-bottom:20px;padding:8px;break-inside:avoid"><div t=n1>AAAAAAAA<br>BBBBBBBB<br>AAA<br>BBBBB<br>AAAAAAA</div></div><div t=n5 style="margin-bottom:20px;padding:12px;break-inside:avoid;border:1px solid"><div t=n3 style="margin:8px 0;line-height:24px">AAA<br>BBB</div><div t=n4>AAAAA<br>BBBBBB<br>AAAAAA</div></div><div t=n12 style="margin-bottom:16px;padding:0px;break-inside:avoid"><div t=n6 style="height:60px;overflow:hidden"></div><div t=n7 style="margin:8px 0;line-height:24px">AAAA</div><div t=n8>AAAAAAAA<br>BBBBB<br>AAAAAAA<br>BBBBBBBB<br>AAAAAAAAA<br>BBBBBBBB</div><div t=n9 style="display:flex;margin-top:8px"><div t=n10 style="width:30px;height:16px"></div><div t=n11 style="width:30px;height:16px"></div></div></div><div t=n15 style="margin-bottom:20px;padding:12px;break-inside:avoid"><div t=n13 style="margin:8px 0;line-height:24px">AAAAAAA</div><div t=n14>AAA<br>BBBBBBB<br>AAAAAAA<br>BBBBB<br>AAA</div></div><div t=n19 style="margin-bottom:16px;padding:0px;break-inside:avoid;border:1px solid"><div t=n16 style="height:60px;overflow:hidden"></div><div t=n17 style="margin:8px 0;line-height:24px">AAAAAA<br>BBBBBBBB</div><div t=n18>AAAAAAAA<br>BBBBB<br>AAAAAAA<br>BBBBB<br>AAAA<br>BBBBBB</div></div><div t=n25 style="margin-bottom:8px;padding:0px;break-inside:avoid;border:1px solid"><div t=n20 style="margin:8px 0;line-height:24px">AAAAA<br>BBBBBBBBB</div><div t=n21>AAAAA</div><div t=n22 style="display:flex;margin-top:8px"><div t=n23 style="width:30px;height:16px"></div><div t=n24 style="width:30px;height:16px"></div></div></div><div t=n29 style="margin-bottom:16px;padding:12px"><div t=n26 style="height:150px;overflow:hidden"></div><div t=n27 style="margin:8px 0;line-height:24px">AAAAAAAAA<br>BBBBBB</div><div t=n28>AAAAA<br>BBB<br>AAAAAAAA</div></div><div t=n32 style="margin-bottom:20px;padding:0px;break-inside:avoid;border:1px solid"><div t=n30 style="margin:8px 0;line-height:24px">AAAAAA<br>BBBBBB</div><div t=n31>AAAAA<br>BBBB<br>AAAAA<br>BBBB<br>AAAAAAA</div></div></div><div t=y>Y</div>
            ,
            .browser = "c=0,0,400,860 | n2=0,0,200,116 | n1=8,8,184,100 | n5=0,136,200,150 | n3=13,157,174,48 | n4=13,213,174,60 | n12=0,306,200,244 | n6=0,306,200,60 | n7=0,374,200,24 | n8=0,406,200,120 | n9=0,534,200,16 | n10=0,534,30,16 | n11=30,534,30,16 | n15=0,566,200,164 | n13=12,586,176,24 | n14=12,618,176,100 | n19=200,0,200,246 | n16=201,1,198,60 | n17=201,69,198,48 | n18=201,125,198,120 | n25=200,262,200,110 | n20=201,271,198,48 | n21=201,327,198,20 | n22=201,355,198,16 | n23=201,355,30,16 | n24=231,355,30,16 | n29=200,380,200,298 | n26=212,392,176,150 | n27=212,550,176,48 | n28=212,606,176,60 | n32=200,694,200,166 | n30=201,703,198,48 | n31=201,759,198,100 | y=0,860,400,20",
        },
        .{
            .what = "a page, 236",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:4 90px;column-gap:20px"><div t=n1 style="float:left;width:40px;height:40px;margin:4px 8px 4px 0"></div><div t=n2 style="margin:16px 0">AAA<br>BBBBBBB<br>AAAAAAAAA<br>BBBBB</div><div t=n3 style="margin:16px 0">AAAAA<br>BBBBBB<br>AAAAAAAAA<br>BBB<br>AAAAAAAA<br>BBBBB<br>AAA</div><div t=n4 style="margin:16px 0">AAAA<br>BBBBBBB<br>AAAA<br>BBBBBBB</div><div t=n5 style="margin:16px 0">AAA<br>BBB</div><div t=n6 style="margin:16px 0">AAAAAAAA<br>BBBBBB<br>AAAAAA<br>BBB<br>AAAAAAAAA<br>BBBBBBB</div><table t=n7 style="border-spacing:0;margin:16px 0;width:100%"><tr t=n8><td t=n9 style="padding:4px">AAAAAAA<br>BBBBBBBBB</td><td t=n10 style="padding:4px">AAAAAAAAA</td></tr><tr t=n11><td t=n12 style="padding:4px">AAAAAAA<br>BBB</td><td t=n13 style="padding:4px">AAA</td></tr><tr t=n14><td t=n15 style="padding:4px">AAAA<br>BBBBBB</td><td t=n16 style="padding:4px">AAAAAAA</td></tr><tr t=n17><td t=n18 style="padding:4px">AAAAAA<br>BBBBBB</td><td t=n19 style="padding:4px">AAAAAAA</td></tr><tr t=n20><td t=n21 style="padding:4px">AAAAAAAA</td><td t=n22 style="padding:4px">AAAAA</td></tr><tr t=n23><td t=n24 style="padding:4px">AAAAAAAAA<br>BBBB</td><td t=n25 style="padding:4px">AAAAAA</td></tr><tr t=n26><td t=n27 style="padding:4px">AAAAAAAAA</td><td t=n28 style="padding:4px">AAAA</td></tr><tr t=n29><td t=n30 style="padding:4px">AAAAAAAA<br>BBBBBBBB</td><td t=n31 style="padding:4px">AAAAAA</td></tr><tr t=n32><td t=n33 style="padding:4px">AAAAA<br>BBBBBBB</td><td t=n34 style="padding:4px">AAAAAA</td></tr></table></div><div t=y>Y</div>
            ,
            .browser = "c=0,0,400,344 | n1=0,4,40,40 | n2=0,16,120,80 | n3=0,112,120,140 | n4=0,268,120,76 + 140,0,120,40 | n5=140,56,120,40 | n6=140,112,120,120 | n7=140,248,196,96 + 280,0,196,296 | n8=140,248,196,48 | n9=140,248,98,48 | n10=238,248,98,48 | n11=140,296,196,48 | n12=140,296,98,48 | n13=238,296,98,48 | n14=280,0,196,48 | n15=280,0,98,48 | n16=378,0,98,48 | n17=280,48,196,48 | n18=280,48,98,48 | n19=378,48,98,48 | n20=280,96,196,28 | n21=280,96,98,28 | n22=378,96,98,28 | n23=280,124,196,48 | n24=280,124,98,48 | n25=378,124,98,48 | n26=280,172,196,28 | n27=280,172,98,28 | n28=378,172,98,28 | n29=280,200,196,48 | n30=280,200,98,48 | n31=378,200,98,48 | n32=280,248,196,48 | n33=280,248,98,48 | n34=378,248,98,48 | y=0,344,400,20",
        },
        .{
            .what = "a page, 254",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:4 90px;column-gap:16px"><div t=n1 style="margin:24px 0 8px;line-height:28px;break-after:avoid">AAAAA<br>BBBBB</div><table t=n2 style="border-spacing:0;margin:16px 0;width:100%"><tr t=n3><td t=n4 style="padding:4px">AAAAAAAAA<br>BBBBBBB</td><td t=n5 style="padding:4px">AAAA</td></tr><tr t=n6><td t=n7 style="padding:4px">AAAAAA</td><td t=n8 style="padding:4px">AAAAAA</td></tr><tr t=n9><td t=n10 style="padding:4px">AAAAAAAAA<br>BBBBBBBB</td><td t=n11 style="padding:4px">AAA</td></tr><tr t=n12><td t=n13 style="padding:4px">AAAA</td><td t=n14 style="padding:4px">AAAAAAA</td></tr><tr t=n15><td t=n16 style="padding:4px">AAAAAA<br>BBBBBBBB</td><td t=n17 style="padding:4px">AAA</td></tr><tr t=n18><td t=n19 style="padding:4px">AAAAAAAAA</td><td t=n20 style="padding:4px">AAAAAA</td></tr></table></div><div t=y>Y</div>
            ,
            .browser = "c=0,0,400,144 | n1=0,24,122.656,56 | n2=0,96,176,48 + 138.672,0,176,144 + 277.328,0,176,76 | n3=0,96,176,48 | n4=0,96,98,48 | n5=98,96,78,48 | n6=138.672,0,176,28 | n7=138.672,0,98,28 | n8=236.672,0,78,28 | n9=138.672,28,176,48 | n10=138.672,28,98,48 | n11=236.672,28,78,48 | n12=138.672,76,176,28 | n13=138.672,76,98,28 | n14=236.672,76,78,28 | n15=277.328,0,176,48 | n16=277.328,0,98,48 | n17=375.328,0,78,48 | n18=277.328,48,176,28 | n19=277.328,48,98,28 | n20=375.328,48,78,28 | y=0,144,400,20",
        },
        .{
            .what = "a page, 265",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:4 90px;column-gap:16px"><div t=n1 style="margin:24px 0 8px;line-height:28px;break-after:avoid">AAAAAA<br>BBBBBBBBB</div><div t=n2 style="margin:16px 0">AAAAAAAA<br>BBBBBBBB<br>AAA</div></div><div t=y>Y</div>
            ,
            .browser = "c=0,0,400,84 | n1=0,24,122.656,60 + 138.672,0,122.656,28 | n2=138.672,44,122.656,40 + 277.328,0,122.656,20 | y=0,84,400,20",
        },
        .{
            .what = "a page, 288",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:120px;column-gap:20px"><div t=n3 style="margin-bottom:16px;padding:8px;break-inside:avoid"><div t=n1 style="height:150px;overflow:hidden"></div><div t=n2>AAAAAAA<br>BBB</div></div><div t=n10 style="margin-bottom:16px;padding:12px;break-inside:avoid;border:1px solid"><div t=n4 style="height:60px;overflow:hidden"></div><div t=n5 style="margin:8px 0;line-height:24px">AAAAAA<br>BBBBB</div><div t=n6>AAA<br>BBBB<br>AAA<br>BBBBBB</div><div t=n7 style="display:flex;margin-top:8px"><div t=n8 style="width:30px;height:16px"></div><div t=n9 style="width:30px;height:16px"></div></div></div><div t=n14 style="margin-bottom:8px;padding:12px;break-inside:avoid"><div t=n11 style="height:150px;overflow:hidden"></div><div t=n12 style="margin:8px 0;line-height:24px">AAAAA</div><div t=n13>AAAA<br>BBBBBB</div></div><div t=n17 style="margin-bottom:20px;padding:0px;break-inside:avoid"><div t=n15 style="margin:8px 0;line-height:24px">AAAAAA</div><div t=n16>AAAAAAA<br>BBBB<br>AAAAAAAA<br>BBBBBBB<br>AAAAAAA</div></div><div t=n22 style="margin-bottom:20px;padding:0px;break-inside:avoid;border:1px solid"><div t=n18>AAAAAAA<br>BBB<br>AAAA<br>BBBB</div><div t=n19 style="display:flex;margin-top:8px"><div t=n20 style="width:30px;height:16px"></div><div t=n21 style="width:30px;height:16px"></div></div></div><div t=n28 style="margin-bottom:20px;padding:8px"><div t=n23 style="margin:8px 0;line-height:24px">AAAAAAAA<br>BBBBBB</div><div t=n24>AAAAAAAAA<br>BBBBBBBBB<br>AAAAAAAAA<br>BBBBB<br>AAAA<br>BBBBBBBBB</div><div t=n25 style="display:flex;margin-top:8px"><div t=n26 style="width:30px;height:16px"></div><div t=n27 style="width:30px;height:16px"></div></div></div></div><div t=y>Y</div>
            ,
            .browser = "c=0,0,400,476 | n3=0,0,120,206 | n1=8,8,104,150 | n2=8,158,104,40 | n10=0,222,120,254 | n4=13,235,94,60 | n5=13,303,94,48 | n6=13,359,94,80 | n7=13,447,94,16 | n8=13,447,30,16 | n9=43,447,30,16 | n14=140,0,120,254 | n11=152,12,96,150 | n12=152,170,96,24 | n13=152,202,96,40 | n17=140,262,120,132 | n15=140,262,120,24 | n16=140,294,120,100 | n22=280,0,120,106 | n18=281,1,118,80 | n19=281,89,118,16 | n20=281,89,30,16 | n21=311,89,30,16 | n28=280,126,120,224 | n23=288,142,104,48 | n24=288,198,104,120 | n25=288,326,104,16 | n26=288,326,30,16 | n27=318,326,30,16 | y=0,476,400,20",
        },
    });
}

test "the captions of a table in columns, and its columns, which are as high as its rows" {
    // Of 13 pages the three are alike on none; Chrome and Safari on 1 more.
    try test_page.expectPieces(&.{
        .{
            .what = "a caption, balanced",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;"><table t=T style="border-spacing:0;"><caption t=C style="">C</caption><tr t=r0 style=""><td t=d0 style="padding:0;">A</td></tr><tr t=r1 style=""><td t=d1 style="padding:0;">A</td></tr><tr t=r2 style=""><td t=d2 style="padding:0;">A</td></tr><tr t=r3 style=""><td t=d3 style="padding:0;">A</td></tr><tr t=r4 style=""><td t=d4 style="padding:0;">A</td></tr></table></div>
            ,
            .browser = "c=0,0,320,40 | T=0,0,10,40 + 110,0,10,40 + 220,0,10,40 | C=0,0,10,20 | r0=0,20,10,20 | d0=0,20,10,20 | r1=110,0,10,20 | d1=110,0,10,20 | r2=110,20,10,20 | d2=110,20,10,20 | r3=220,0,10,20 | d3=220,0,10,20 | r4=220,20,10,20 | d4=220,20,10,20",
        },
        .{
            .what = "a caption, H50",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto"><table t=T style="border-spacing:0;"><caption t=C style="">C</caption><tr t=r0 style=""><td t=d0 style="padding:0;">A</td></tr><tr t=r1 style=""><td t=d1 style="padding:0;">A</td></tr><tr t=r2 style=""><td t=d2 style="padding:0;">A</td></tr><tr t=r3 style=""><td t=d3 style="padding:0;">A</td></tr><tr t=r4 style=""><td t=d4 style="padding:0;">A</td></tr></table></div>
            ,
            .browser = "c=0,0,320,50 | T=0,0,10,50 + 110,0,10,50 + 220,0,10,40 | C=0,0,10,20 | r0=0,20,10,20 | d0=0,20,10,20 | r1=110,0,10,20 | d1=110,0,10,20 | r2=110,20,10,20 | d2=110,20,10,20 | r3=220,0,10,20 | d3=220,0,10,20 | r4=220,20,10,20 | d4=220,20,10,20",
        },
        .{
            .what = "a caption below, H50",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto"><table t=T style="border-spacing:0;border:3px solid"><caption t=C style="caption-side:bottom">C</caption><tr t=r0 style=""><td t=d0 style="padding:0;">A</td></tr><tr t=r1 style=""><td t=d1 style="padding:0;">A</td></tr><tr t=r2 style=""><td t=d2 style="padding:0;">A</td></tr><tr t=r3 style=""><td t=d3 style="padding:0;">A</td></tr><tr t=r4 style=""><td t=d4 style="padding:0;">A</td></tr></table></div>
            ,
            .browser = "c=0,0,320,50 | T=0,0,16,50 + 110,0,16,50 + 220,0,16,43 | C=220,23,16,20 | r0=3,3,10,20 | d0=3,3,10,20 | r1=3,23,10,20 | d1=3,23,10,20 | r2=113,0,10,20 | d2=113,0,10,20 | r3=113,20,10,20 | d3=113,20,10,20 | r4=223,0,10,20 | d4=223,0,10,20",
        },
        .{
            .what = "columns that are elements",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto"><table t=T style="border-spacing:0;"><colgroup t=G><col t=H><col t=I></colgroup><col t=J><tr t=r0 style=""><td t=d0  style="padding:0;">A</td><td t=e0  style="padding:0;">A</td><td t=f0  style="padding:0;">A</td></tr><tr t=r1 style=""><td t=d1  style="padding:0;">A</td><td t=e1  style="padding:0;">A</td><td t=f1  style="padding:0;">A</td></tr><tr t=r2 style=""><td t=d2  style="padding:0;">A</td><td t=e2  style="padding:0;">A</td><td t=f2  style="padding:0;">A</td></tr><tr t=r3 style=""><td t=d3  style="padding:0;">A</td><td t=e3  style="padding:0;">A</td><td t=f3  style="padding:0;">A</td></tr><tr t=r4 style=""><td t=d4  style="padding:0;">A</td><td t=e4  style="padding:0;">A</td><td t=f4  style="padding:0;">A</td></tr></table></div>
            ,
            .browser = "c=0,0,320,50 | T=0,0,30,50 + 110,0,30,50 + 220,0,30,20 | G=0,0,20,40 + 110,0,20,40 + 220,0,20,20 | H=0,0,10,40 + 110,0,10,40 + 220,0,10,20 | I=10,0,10,40 + 120,0,10,40 + 230,0,10,20 | J=20,0,10,40 + 130,0,10,40 + 240,0,10,20 | r0=0,0,30,20 | d0=0,0,10,20 | e0=10,0,10,20 | f0=20,0,10,20 | r1=0,20,30,20 | d1=0,20,10,20 | e1=10,20,10,20 | f1=20,20,10,20 | r2=110,0,30,20 | d2=110,0,10,20 | e2=120,0,10,20 | f2=130,0,10,20 | r3=110,20,30,20 | d3=110,20,10,20 | e3=120,20,10,20 | f3=130,20,10,20 | r4=220,0,30,20 | d4=220,0,10,20 | e4=230,0,10,20 | f4=240,0,10,20",
        },
        .{
            .what = "columns that are elements, with spacing",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto"><table t=T style="border-spacing:0;border-spacing:5px;border:2px solid"><col t=H><col t=I><tr t=r0 style=""><td t=d0  style="padding:0;">A</td><td t=e0  style="padding:0;">A</td></tr><tr t=r1 style=""><td t=d1  style="padding:0;">A</td><td t=e1  style="padding:0;">A</td></tr><tr t=r2 style=""><td t=d2  style="padding:0;">A</td><td t=e2  style="padding:0;">A</td></tr><tr t=r3 style=""><td t=d3  style="padding:0;">A</td><td t=e3  style="padding:0;">A</td></tr><tr t=r4 style=""><td t=d4  style="padding:0;">A</td><td t=e4  style="padding:0;">A</td></tr></table></div>
            ,
            .browser = "c=0,0,320,50 | T=0,0,39,50 + 110,0,39,50 + 220,0,39,50 | H=7,7,10,25 + 117,0,10,50 + 227,0,10,45 | I=22,7,10,25 + 132,0,10,50 + 242,0,10,45 | r0=7,7,25,20 | d0=7,7,10,20 | e0=22,7,10,20 | r1=117,0,25,20 | d1=117,0,10,20 | e1=132,0,10,20 | r2=117,25,25,20 | d2=117,25,10,20 | e2=132,25,10,20 | r3=227,0,25,20 | d3=227,0,10,20 | e3=242,0,10,20 | r4=227,25,25,20 | d4=227,25,10,20 | e4=242,25,10,20",
        },
        .{
            .what = "break-before on a caption",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:100px;column-fill:auto"><div t=a style="height:20px"></div><table t=T style="border-spacing:0;"><caption t=C style="break-before:column">C</caption><tr t=r0 style=""><td t=d0  style="padding:0;">A</td></tr><tr t=r1 style=""><td t=d1  style="padding:0;">A</td></tr></table></div>
            ,
            .browser = "c=0,0,320,100 | a=0,0,100,20 | T=110,0,10,60 | C=110,0,10,20 | r0=110,20,10,20 | d0=110,20,10,20 | r1=110,40,10,20 | d1=110,40,10,20",
        },
        .{
            .what = "break-after on a caption",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:100px;column-fill:auto"><div t=a style="height:20px"></div><table t=T style="border-spacing:0;"><caption t=C style="break-after:column">C</caption><tr t=r0 style=""><td t=d0  style="padding:0;">A</td></tr><tr t=r1 style=""><td t=d1  style="padding:0;">A</td></tr></table></div>
            ,
            .browser = "c=0,0,320,100 | a=0,0,100,20 | T=0,20,10,20 + 110,0,10,40 | C=0,20,10,20 | r0=110,0,10,20 | d0=110,0,10,20 | r1=110,20,10,20 | d1=110,20,10,20",
        },
        .{
            .what = "break-after avoid on a caption",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto"><table t=T style="border-spacing:0;"><caption t=C style="break-after:avoid">C</caption><tr t=z style=""><td t=k  style="padding:0;"><span t=A>A<br>A</span></td></tr></table></div>
            ,
            .browser = "c=0,0,320,50 | T=0,0,10,50 + 110,0,10,20 | C=0,0,10,20 | z=0,20,10,30 + 110,0,10,20 | k=0,20,10,30 + 110,0,10,20 | A=0,25,10,10 + 110,5,10,10",
        },
        .{
            .what = "a caption that keeps together",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto"><div t=a style="height:20px"></div><table t=T style="border-spacing:0;"><caption t=C style="break-inside:avoid">C<br>C<br>C<br>C</caption><tr t=r0 style=""><td t=d0  style="padding:0;">A</td></tr><tr t=r1 style=""><td t=d1  style="padding:0;">A</td></tr></table></div>
            ,
            .browser = "c=0,0,320,50 | a=0,0,100,20 | T=110,0,10,50 + 220,0,10,40 + 330,0,10,40 | C=110,0,10,50 + 220,0,10,40 | r0=330,0,10,20 | d0=330,0,10,20 | r1=330,20,10,20 | d1=330,20,10,20",
        },
        .{
            .what = "two captions above",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto"><table t=T style="border-spacing:0;"><caption t=C style="">C</caption><caption t=E style="">E</caption><tr t=r0 style=""><td t=d0  style="padding:0;">A</td></tr><tr t=r1 style=""><td t=d1  style="padding:0;">A</td></tr><tr t=r2 style=""><td t=d2  style="padding:0;">A</td></tr></table></div>
            ,
            .browser = "c=0,0,320,50 | T=0,0,10,40 + 110,0,10,50 + 220,0,10,20 | C=0,0,10,20 | E=0,20,10,20 | r0=110,0,10,20 | d0=110,0,10,20 | r1=110,20,10,20 | d1=110,20,10,20 | r2=220,0,10,20 | d2=220,0,10,20",
        },
        .{
            .what = "a caption above and one below, frame",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto"><table t=T style="border-spacing:0;border:4px solid;padding:3px"><caption t=C style="">C</caption><caption t=E style="caption-side:bottom">E<br>E</caption><tr t=r0 style=""><td t=d0  style="padding:0;">A</td></tr><tr t=r1 style=""><td t=d1  style="padding:0;">A</td></tr><tr t=r2 style=""><td t=d2  style="padding:0;">A</td></tr></table></div>
            ,
            .browser = "c=0,0,320,50 | T=0,0,24,50 + 110,0,24,47 + 220,0,24,40 | C=0,0,24,20 | E=220,0,24,40 | r0=7,27,10,20 | d0=7,27,10,20 | r1=117,0,10,20 | d1=117,0,10,20 | r2=117,20,10,20 | d2=117,20,10,20",
        },
        .{
            .what = "a caption with a margin below",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:50px;column-fill:auto"><table t=T style="border-spacing:0;"><caption t=C style="margin-bottom:12px">C</caption><tr t=r0 style=""><td t=d0  style="padding:0;">A</td></tr><tr t=r1 style=""><td t=d1  style="padding:0;">A</td></tr><tr t=r2 style=""><td t=d2  style="padding:0;">A</td></tr></table></div>
            ,
            .browser = "c=0,0,320,50 | T=0,0,10,32 + 110,0,10,50 + 220,0,10,20 | C=0,0,10,20 | r0=110,0,10,20 | d0=110,0,10,20 | r1=110,20,10,20 | d1=110,20,10,20 | r2=220,0,10,20 | d2=220,0,10,20",
        },
        .{
            .what = "a caption with a margin above and below, no frame",
            .in = "line-height:20px",
            .page =
            \\<div t=c style="columns:3;column-gap:10px;width:320px;height:35px;column-fill:auto"><table t=T style="border-spacing:0;"><caption t=C style="margin:6px 0">C</caption><tr t=r0 style=""><td t=d0  style="padding:0;">A</td></tr><tr t=r1 style=""><td t=d1  style="padding:0;">A</td></tr><tr t=r2 style=""><td t=d2  style="padding:0;">A</td></tr></table></div>
            ,
            .browser = "c=0,0,320,35 | T=0,0,10,32 + 110,0,10,35 + 220,0,10,35 + 330,0,10,20 | C=0,6,10,20 | r0=110,0,10,20 | d0=110,0,10,20 | r1=220,0,10,20 | d1=220,0,10,20 | r2=330,0,10,20 | d2=330,0,10,20",
        },
    });
}

test "a box with an empty block in an inline box has no line that would be kept with what is below it (CSS Fragmentation 3 3.3, CSS 2 9.2.1.1)" {
    // (Chrome 160. Firefox 162 has a border in one column always; Safari 27.3 the first as here.)
    try test_page.expectPieces(&.{
        .{
            .what = "its border has no room in the column",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;column-fill:auto;height:10px"><div t=a style="border:10px solid"><span><div></div></span></div></div>
            ,
            .browser = "c=0,0,200,10 | a=0,0,100,10 + 100,0,100,10",
        },
        .{
            .what = "... below a box across",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;column-fill:auto;height:10px"><div t=s style="column-span:all;height:5px"></div><div t=a style="border:10px solid"><span><div></div></span></div></div>
            ,
            .browser = "c=0,0,200,10 | s=0,0,200,5 | a=0,5,100,10 + 100,5,100,10",
        },
        .{
            .what = "balanced",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px"><div t=a style="border:10px solid"><span><div></div></span></div></div>
            ,
            .browser = "c=0,0,200,20 | a=0,0,100,20",
        },
    });
}

test "what stands at the very end of a column, where the lengths above it add up to a hair more or less than that is high (CSS Fragmentation 3 5.5)" {
    // (In the browsers each length is a whole number of 64ths of a pixel, or of 60ths, and the two together are less than the column.)
    try test_page.expectPieces(&.{
        .{
            .what = "20.1 and 40.2 are more than 60.3: what has no height has room there all the same",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;column-fill:auto;height:60.3px"><div style="position:relative"><div style="height:20.1px"></div><div style="height:40.2px"></div><div t=a style="position:absolute;width:20px;height:0"></div></div></div>
            ,
            .browser = "c=0,0,200,60.3 | a=0,60.3,20,0",
        },
        .{
            .what = "... at the end of a row",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;column-fill:auto;height:60.3px"><div style="height:20.1px"></div><div style="display:flex;position:relative;height:40.2px;align-items:end"><div t=a style="position:absolute;width:20px;height:0"></div></div></div>
            ,
            .browser = "c=0,0,200,60.3 | a=0,60.3,20,0",
        },
        .{
            .what = "10.1 and 20.2 are less than 30.3: what has a height has no room there (in the browsers a 64th of a pixel of it has)",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;column-fill:auto;height:30.3px"><div style="position:relative"><div style="height:10.1px"></div><div style="height:20.2px"></div><div t=a style="position:absolute;width:20px;height:10px"></div></div></div>
            ,
            .browser = "c=0,0,200,30.3 | a=100,0,20,10",
        },
    });
}

test "a positioned box that was met in a container in the columns, and that this holds or a box around it, counts for how high they are (CSS Fragmentation 3 2.2, 5.5; CSS Multicol 1 7.1)" {
    // (Chrome 160. Firefox 162 has the box that holds it in each column that it goes on in; Safari 27.3 has some lines half a pixel or one lower.)
    try test_page.expectPieces(&.{
        .{
            .what = "a height",
            .page =
            \\<div t=m style="columns:2;column-gap:0;width:200px"><div t=c style="columns:1;column-gap:0;position:relative"><i t=p style="position:absolute;top:0;left:0;width:10px;height:40px"></i></div></div>
            ,
            .browser = "m=0,0,200,20 | c=0,0,100,0 | p=0,0,10,20 + 100,0,10,20",
        },
        .{
            .what = "a break in it that is asked for",
            .page =
            \\<div t=m style="columns:2;column-gap:0;width:200px"><div t=c style="columns:1;column-gap:0;position:relative"><div t=p style="position:absolute;width:30px"><div t=a style="break-after:column">AA</div><div t=b>BB</div></div></div></div>
            ,
            .browser = "m=0,0,200,10 | c=0,0,100,0 | p=0,0,30,10 + 100,0,30,10 | a=0,0,30,10 | b=100,0,30,10",
        },
        .{
            .what = "lines, below another one",
            .page =
            \\<div t=m style="columns:2;column-gap:0;width:200px"><div t=c style="columns:2;column-gap:0;position:relative">x<div t=p style="position:absolute;width:30px"><div t=a>AA</div><div t=b>BB</div></div></div></div>
            ,
            .browser = "m=0,0,200,20 | c=0,0,100,10 | p=0,10,30,10 + 100,0,30,10 | a=0,10,30,10 | b=100,0,30,10",
        },
        .{
            .what = "... in the second one that begins below a line",
            .page =
            \\<div t=m style="columns:2;column-gap:0;width:200px">x<div t=c style="columns:2;column-gap:0;position:relative"><div t=p style="position:absolute;width:30px"><div t=a>AA</div><div t=b>BB</div></div></div></div>
            ,
            .browser = "m=0,0,200,20 | c=0,10,100,0 | p=0,10,30,10 + 100,0,30,10 | a=0,10,30,10 | b=100,0,30,10",
        },
        .{
            .what = "higher than what is beside it",
            .page =
            \\<div t=m style="columns:2;column-gap:0;width:200px"><div t=z style="height:20px"></div><div t=c style="columns:2;column-gap:0;position:relative"><div t=y style="height:20px"></div><i t=p style="position:absolute;top:0;left:0;width:10px;height:60px"></i></div></div>
            ,
            .browser = "m=0,0,200,40 | z=0,0,100,20 | c=0,20,100,10 | y=0,20,50,10 + 50,20,50,10 | p=0,20,10,20 + 100,0,10,40",
        },
        .{
            .what = "a menu below it",
            .page =
            \\<div t=m style="columns:3;column-gap:0;width:300px"><div t=c style="columns:1;column-gap:0;position:relative"><div t=y style="height:30px"></div><i t=p style="position:absolute;top:100%;left:0;width:10px;height:30px"></i></div></div>
            ,
            .browser = "m=0,0,300,20 | c=0,0,100,20 + 100,0,100,10 | y=0,0,100,20 + 100,0,100,10 | p=100,10,10,10 + 200,0,10,20",
        },
        .{
            .what = "a box around the container holds it",
            .page =
            \\<div style="columns:2;column-gap:0;width:300px"><div t=h style="position:relative;width:100px"><div t=c style="columns:2;column-gap:0;width:100px">x<div t=p style="position:absolute;width:30px"><div t=a>AA</div><div t=b>BB</div></div></div></div></div>
            ,
            .browser = "h=0,0,100,10 | c=0,0,100,10 | p=0,10,30,10 + 150,0,30,10 | a=0,10,30,10 | b=150,0,30,10",
        },
        .{
            .what = "one in it, which that holds",
            .page =
            \\<div t=m style="columns:2;column-gap:0;width:200px"><div t=c style="columns:2;column-gap:0;position:relative"><div t=p style="position:absolute;width:30px"><div t=a style="position:relative">AA<div t=q style="position:absolute;top:0;left:30px;width:10px;height:50px"></div></div></div></div></div>
            ,
            .browser = "m=0,0,200,25 | c=0,0,100,0 | p=0,0,30,10 | a=0,0,30,10 | q=30,0,10,25 + 130,0,10,25",
        },
    });
}

test "a positioned box that nothing in the columns holds stands where its insets say, though the container that it is in begins further down (CSS Fragmentation 3 5.5)" {
    // (The three browsers are alike.)
    try test_page.expectPieces(&.{
        .{
            .what = "from the end of the page's box",
            .page =
            \\<div t=m style="columns:2;column-gap:0;column-fill:auto;height:60px;width:200px"><div style="height:10px"></div><div t=i style="columns:2;column-gap:0;column-fill:auto;height:60px"><div t=p style="position:absolute;bottom:10px;height:7px;width:8px"></div></div></div>
            ,
            .browser = "m=0,0,200,60 | i=0,10,100,50 + 100,0,100,10 | p=0,43,8,7",
        },
        .{
            .what = "from its top",
            .page =
            \\<div t=m style="columns:2;column-gap:0;column-fill:auto;height:60px;width:200px"><div style="height:10px"></div><div t=i style="columns:2;column-gap:0;column-fill:auto;height:60px"><div t=p style="position:absolute;top:5px;height:7px;width:8px"></div></div></div>
            ,
            .browser = "m=0,0,200,60 | i=0,10,100,50 + 100,0,100,10 | p=0,5,8,7",
        },
        .{
            .what = "from its left too",
            .page =
            \\<div t=m style="columns:2;column-gap:0;column-fill:auto;height:60px;width:200px"><div style="height:10px"></div><div t=i style="columns:2;column-gap:0;column-fill:auto;height:60px"><div t=p style="position:absolute;bottom:10px;left:3px;height:7px;width:8px"></div></div></div>
            ,
            .browser = "m=0,0,200,60 | i=0,10,100,50 + 100,0,100,10 | p=3,43,8,7",
        },
    });
}

test "a float that a margin has above the top of its column ends there with its margin below, not below the top (CSS 2 9.5, CSS Multicol 1 7.1)" {
    // (The three browsers are alike.)
    try test_page.expectPieces(&.{
        .{
            .what = "both margins come to nothing",
            .page =
            \\<div t=c style="width:120px;columns:2;column-gap:0"><div t=a style="float:left;width:9px;height:0;margin-top:-5px;margin-bottom:5px"></div></div>
            ,
            .browser = "c=0,0,120,0 | a=0,-5,9,0",
        },
        .{
            .what = "the one above is larger",
            .page =
            \\<div t=c style="width:120px;columns:2;column-gap:0"><div t=a style="float:left;width:9px;height:0;margin-top:-15px;margin-bottom:10px"></div></div>
            ,
            .browser = "c=0,0,120,0 | a=0,-15,9,0",
        },
        .{
            .what = "with a height, that is less than the margin above",
            .page =
            \\<div t=c style="width:120px;columns:2;column-gap:0"><div t=a style="float:left;width:9px;height:3px;margin-top:-5px;margin-bottom:2px"></div></div>
            ,
            .browser = "c=0,0,120,0 | a=0,-5,9,3",
        },
        .{
            .what = "the one below is larger, in one column",
            .page =
            \\<div t=c style="width:120px;columns:1;column-gap:0"><div t=a style="float:left;width:9px;height:0;margin-top:-5px;margin-bottom:10px"></div></div>
            ,
            .browser = "c=0,0,120,5 | a=0,-5,9,0",
        },
    });
}

test "a block with nothing in it, in an inline box, keeps to the line above it where the next one goes to another column (CSS Fragmentation 3 3.3, 4.4)" {
    // (The place before it is one between two lines, with too few of them on either side: no better than the one behind it, which is the last. The three
    // browsers are alike, but that Safari 27.3 has some lines half a pixel lower. In the last page Chrome 160 has it with two lines behind it.)
    try test_page.expectPieces(&.{
        .{
            .what = "a line above it",
            .page =
            \\<div t=m style="columns:2;column-gap:0;height:60px;width:200px;column-fill:auto"><b>kkkkkk <div t=a></div><canvas width=50 height=55></canvas></b></div>
            ,
            .browser = "m=0,0,200,60 | a=0,10,100,0",
        },
        .{
            .what = "in the second column",
            .page =
            \\<div t=m style="columns:2;column-gap:0;height:60px;width:200px;column-fill:auto"><b><div style="height:60px"></div>kkkkkk <div t=a></div><canvas width=50 height=55></canvas></b></div>
            ,
            .browser = "m=0,0,200,60 | a=100,10,100,0",
        },
        .{
            .what = "a container of columns",
            .page =
            \\<div t=m style="columns:2;column-gap:0;height:60px;width:200px;column-fill:auto"><b>kkkkkk <div t=a style="columns:4"></div><canvas width=50 height=55></canvas></b></div>
            ,
            .browser = "m=0,0,200,60 | a=0,10,100,0",
        },
        .{
            .what = "two of them",
            .page =
            \\<div t=m style="columns:2;column-gap:0;height:60px;width:200px;column-fill:auto"><b>kkkkkk <div></div><div t=a></div><canvas width=50 height=55></canvas></b></div>
            ,
            .browser = "m=0,0,200,60 | a=0,10,100,0",
        },
        .{
            .what = "with enough lines",
            .page =
            \\<div t=m style="columns:2;column-gap:0;height:60px;width:200px;column-fill:auto"><b><div style="height:40px"></div>kkkkkk kkkkkk <div t=a></div> kkkkkk</b></div>
            ,
            .browser = "m=0,0,200,60 | a=100,10,100,0",
        },
    });
}

test "blocks one behind the other in an inline box keep their places where the line behind them goes to the next column (CSS 2 9.2.1.1, CSS Fragmentation 3 4.1)" {
    // (That line is in an anonymous block of its own, and behind a block a column may end. The three browsers, but for the last two pages: with two lines
    // or more above the blocks Chrome 160 takes all of these along with the line. Firefox 162 and Safari 27.3 do not.)
    try test_page.expectPieces(&.{
        .{
            .what = "two, and a line above them",
            .page =
            \\<div t=m style="columns:3;column-gap:0;width:300px;height:34px;column-fill:auto"><b>kkkkkk<div t=k style="height:10px"></div><div t=l style="height:10px"></div>kkkkkk</b></div>
            ,
            .browser = "m=0,0,300,34 | k=0,10,100,10 | l=0,20,100,10",
        },
        .{
            .what = "three, with nothing above them",
            .page =
            \\<div t=m style="columns:3;column-gap:0;width:300px;height:34px;column-fill:auto"><b><div t=k style="height:10px"></div><div t=l style="height:10px"></div><div t=h style="height:10px"></div>kkkkkk</b></div>
            ,
            .browser = "m=0,0,300,34 | k=0,0,100,10 | l=0,10,100,10 | h=0,20,100,10",
        },
        .{
            .what = "an empty one between them",
            .page =
            \\<div t=m style="columns:3;column-gap:0;width:300px;height:34px;column-fill:auto"><b>kkkkkk<div t=k style="height:10px"></div><div></div><div t=l style="height:10px"></div>kkkkkk</b></div>
            ,
            .browser = "m=0,0,300,34 | k=0,10,100,10 | l=0,20,100,10",
        },
        .{
            .what = "one with margins alone below them",
            .page =
            \\<div t=m style="columns:3;column-gap:0;width:300px;height:39px;column-fill:auto"><b>kkkkkk<div t=k style="height:10px"></div><div t=l style="height:10px"></div><div t=e style="margin:5px 0"></div>kkkkkk</b></div>
            ,
            .browser = "m=0,0,300,39 | k=0,10,100,10 | l=0,20,100,10 | e=0,35,100,0",
        },
        .{
            .what = "two lines above them",
            .page =
            \\<div t=m style="columns:3;column-gap:0;width:300px;height:44px;column-fill:auto"><b>kkkkkk kkkkkk<div t=k style="height:10px"></div><div t=l style="height:10px"></div>kkkkkk</b></div>
            ,
            .browser = "m=0,0,300,44 | k=0,20,100,10 | l=0,30,100,10",
        },
        .{
            .what = "three lines, and three of them",
            .page =
            \\<div t=m style="columns:3;column-gap:0;width:300px;height:64px;column-fill:auto"><b>kkkkkk kkkkkk kkkkkk<div t=k style="height:10px"></div><div t=l style="height:10px"></div><div t=h style="height:10px"></div>kkkkkk</b></div>
            ,
            .browser = "m=0,0,300,64 | k=0,30,100,10 | l=0,40,100,10 | h=0,50,100,10",
        },
    });
}

test "lines that are no pixel high have a baseline, and their container has it (CSS 2 10.8.1, CSS Multicol 1 5; CSS Align 3 9.1)" {
    // (Chrome 160 and Firefox 162. In Safari 27.3 each of them stands on its bottom edge.)
    try test_page.expectPieces(&.{
        .{
            .what = "one line",
            .page =
            \\<div t=w>A<div t=c style="line-height:0;display:inline-block;width:50px;columns:2;column-gap:0;column-fill:auto;height:60px">X</div>B</div>
            ,
            .browser = "w=0,0,400,65 | c=10,5,50,60",
        },
        .{
            .what = "two",
            .page =
            \\<div t=w>A<div t=c style="line-height:0;display:inline-block;width:50px;columns:2;column-gap:0;column-fill:auto;height:60px">X<br>X</div>B</div>
            ,
            .browser = "w=0,0,400,65 | c=10,5,50,60",
        },
        .{
            .what = "in a block",
            .page =
            \\<div t=w>A<div t=c style="line-height:0;display:inline-block;width:50px;columns:2;column-gap:0;column-fill:auto;height:60px"><div>X</div></div>B</div>
            ,
            .browser = "w=0,0,400,65 | c=10,5,50,60",
        },
        .{
            .what = "behind something with a height",
            .page =
            \\<div t=w>A<div t=c style="line-height:0;display:inline-block;width:50px;columns:2;column-gap:0;column-fill:auto;height:60px"><div style="height:12px"></div>X</div>B</div>
            ,
            .browser = "w=0,0,400,60 | c=10,0,50,60",
        },
        .{
            .what = "balanced",
            .page =
            \\<div t=w>A<div t=c style="line-height:0;display:inline-block;width:50px;columns:2;column-gap:0;column-fill:auto;">X</div>B</div>
            ,
            .browser = "w=0,0,400,10 | c=10,5,50,0",
        },
    });
}

test "a break that is asked for in a positioned box counts nothing for the height that its columns are first given (CSS Multicol 1 7.1, CSS Fragmentation 3 5.5)" {
    // (Chrome 160: that is so much as all of the box takes in them. Firefox 162 the same but for the third, where it has the second break alone, and the
    // last, where it has none in one column. Safari 27.3 has the first and the second half a pixel higher, and none of these breaks.)
    try test_page.expectPieces(&.{
        .{
            .what = "below something with a height",
            .page =
            \\<div t=m style="columns:2;column-gap:0;width:200px"><div t=z style="height:10px"></div><div style="position:relative"><div t=p style="position:absolute;width:30px"><div t=a style="break-after:column">AA</div><div t=b>BB</div></div></div></div>
            ,
            .browser = "m=0,0,200,20 | z=0,0,100,10 | p=0,10,30,10 + 100,0,30,10 | a=0,10,30,10 | b=100,0,30,10",
        },
        .{
            .what = "below something in the box",
            .page =
            \\<div t=m style="columns:2;column-gap:0;width:200px"><div style="position:relative"><div t=p style="position:absolute;width:30px"><div t=y style="height:7px"></div><div t=a style="break-after:column">AA</div><div t=b>BB</div></div></div></div>
            ,
            .browser = "m=0,0,200,17 | p=0,0,30,17 + 100,0,30,10 | y=0,0,30,7 | a=0,7,30,10 | b=100,0,30,10",
        },
        .{
            .what = "two breaks",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;"><div t=o style="position:relative;"><div t=p style="position:absolute;width:30px;"><div t=a style="break-after:column">AA</div><div t=b style="break-after:column">BB</div><div t=e>CC</div></div></div></div>
            ,
            .browser = "c=0,0,200,15 | o=0,0,100,0 | p=0,0,30,15 + 100,0,30,15 + 200,0,30,10 | a=0,0,30,10 | b=100,0,30,10 | e=200,0,30,10",
        },
        .{
            .what = "in a box with a border, in one column",
            .page =
            \\<div t=c style="columns:1;column-gap:0;width:200px;"><div t=o style="position:relative;"><div t=p style="position:absolute;width:30px;"><div t=q style="border:1px solid"><div t=a style="break-after:column">AA</div><div t=b>BB</div></div></div></div></div>
            ,
            .browser = "c=0,0,200,22 | o=0,0,200,0 | p=0,0,30,22 + 200,0,30,11 | q=0,0,30,22 + 200,0,30,11 | a=1,1,28,10 | b=201,0,28,10",
        },
    });
}

test "a break that is asked for in a positioned box, where nothing in the columns has a height: what is above it has none either (CSS Fragmentation 3 3.1)" {
    // (Chrome 160 has a break there too, below a column that is 1px high; in Firefox 162 and Safari 27.3 the box is in one column.)
    try test_page.expectPieces(&.{.{
        .what = "two boxes with nothing in them",
        .page =
        \\<div t=m style="columns:2;column-gap:0;width:200px"><div style="position:relative"><div t=p style="position:absolute;width:30px"><div t=a style="break-after:column"></div><div t=b></div></div></div></div>
        ,
        .browser = "m=0,0,200,0 | p=0,0,30,0 + 100,0,30,0 | a=0,0,30,0 | b=100,0,30,0",
    }});
}

test "how large a box in columns says that it is, and how far it can be scrolled: what is in it counts one below the other (CSSOM View 1 6, 7; GitHub #1372)" {
    // scrollWidth, scrollHeight, clientWidth, clientHeight, offsetLeft, offsetTop, offsetWidth and offsetHeight of each box. Chrome 160 has these but where a
    // row says it. Firefox 162 has the same offsets, and how large the first piece of a box is for the first four. Safari 27.3 has the same first four, and
    // the size that the box has in one column for its offsetWidth and offsetHeight. (docs/deviations.md)
    const Row = struct { what: []const u8, page: []const u8, wanted: []const u8 };
    var failed: usize = 0;
    for ([_]Row{
        .{
            .what = "a box in two columns, and what is in it",
            .page =
            \\<div t=m style="columns:3;column-fill:auto;height:50px;width:300px;column-gap:0"><div t=z style="height:20px"></div><div t=a style="height:50px"><div t=b style="height:70px;width:40px"></div></div></div>
            ,
            .wanted = "m=300,50,300,50,0,0,300,50 | z=100,20,100,20,0,0,100,20 | a=100,70,100,50,0,20,200,50 | b=40,70,40,70,0,20,140,50",
        },
        .{
            .what = "one with a border and a padding",
            .page =
            \\<div t=m style="columns:3;column-fill:auto;height:50px;width:300px;column-gap:0"><div t=z style="height:20px"></div><div t=a style="height:50px;border:2px solid;padding:3px"><div t=b style="height:30px;width:140px"></div></div></div>
            ,
            .wanted = "m=300,50,300,50,0,0,300,50 | z=100,20,100,20,0,0,100,20 | a=143,56,96,56,0,20,200,50 | b=140,30,140,30,5,25,240,50",
        },
        .{
            .what = "the container, with more columns than it has room for",
            .page =
            \\<div t=m style="columns:3;column-fill:auto;height:50px;width:300px;column-gap:0"><div t=a style="height:220px"></div></div>
            ,
            .wanted = "m=500,50,300,50,0,0,300,50 | a=100,220,100,220,0,0,500,50",
        },
        .{
            .what = "... that scrolls",
            .page =
            \\<div t=m style="columns:3;column-fill:auto;height:50px;width:300px;column-gap:0;overflow:auto"><div t=a style="height:220px"></div></div>
            ,
            .wanted = "m=500,50,300,50,0,0,300,50 | a=100,220,100,220,0,0,500,50",
        },
        .{
            .what = "balanced",
            .page =
            \\<div t=m style="columns:2;width:200px;column-gap:0"><div t=a style="height:90px"><div t=b style="height:60px;width:20px"></div></div></div>
            ,
            .wanted = "m=200,45,200,45,0,0,200,45 | a=100,90,100,90,0,0,200,45 | b=20,60,20,60,0,0,120,45",
        },
        .{
            .what = "a container in a column of another one",
            .page =
            \\<div t=m style="columns:3;column-fill:auto;height:50px;width:300px;column-gap:0"><div t=z style="height:20px"></div><div t=i style="columns:2;column-gap:0"><div t=a style="height:90px"></div></div></div>
            ,
            .wanted = "m=300,50,300,50,0,0,300,50 | z=100,20,100,20,0,0,100,20 | i=100,45,100,45,0,20,200,50 | a=50,90,50,90,0,20,200,50",
        },
        .{
            .what = "a box that has ended, and what is in it goes on: no larger for that (all three)",
            .page =
            \\<div t=m style="columns:3;column-fill:auto;height:50px;width:300px;column-gap:0"><div t=a style="height:40px"><div t=b style="height:100px;width:20px"></div></div></div>
            ,
            .wanted = "m=300,50,300,50,0,0,300,50 | a=100,100,100,40,0,0,100,40 | b=20,100,20,100,0,0,120,50",
        },
        .{
            .what = "a menu below the last item of a column, which is in the next one: the item is no wider for it (all three), and as high with it as in Safari (20 in Chrome and Firefox)",
            .page =
            \\<div t=m style="columns:3;column-fill:auto;height:50px;width:300px;column-gap:0"><div t=z style="height:30px"></div><div t=a style="height:20px;position:relative"><div t=b style="height:40px;width:20px;position:absolute;top:20px"></div></div></div>
            ,
            .wanted = "m=300,50,300,50,0,0,300,50 | z=100,30,100,30,0,0,100,30 | a=100,60,100,20,0,30,100,20 | b=20,40,20,40,100,-30,20,40",
        },
        .{
            .what = "... with a box between the two",
            .page =
            \\<div t=m style="columns:3;column-fill:auto;height:50px;width:300px;column-gap:0"><div t=z style="height:30px"></div><div t=a style="height:20px;position:relative"><div t=y style="height:10px"><div t=b style="height:40px;width:20px;position:absolute;top:20px"></div></div></div></div>
            ,
            .wanted = "m=300,50,300,50,0,0,300,50 | z=100,30,100,30,0,0,100,30 | a=100,60,100,20,0,30,100,20 | y=100,10,100,10,0,0,100,10 | b=20,40,20,40,100,-30,20,40",
        },
        .{
            .what = "a heading across in a box: that is no larger for it (all three)",
            .page =
            \\<div t=m style="columns:3;width:300px;column-gap:0"><div t=a><div t=z style="height:30px"></div><div t=h style="column-span:all;height:40px"></div><div t=b style="height:30px"></div></div></div>
            ,
            .wanted = "m=300,60,300,60,0,0,300,60 | a=100,60,100,60,0,0,300,60 | z=100,30,100,30,0,0,300,10 | h=300,40,300,40,0,10,300,40 | b=100,30,100,30,0,50,300,10",
        },
        .{
            .what = "... that holds nothing else (offsetHeight 40 in Chrome)",
            .page =
            \\<div t=m style="columns:3;width:300px;column-gap:0"><div t=a><div t=h style="column-span:all;height:40px"></div></div></div>
            ,
            .wanted = "m=300,40,300,40,0,0,300,40 | a=100,0,100,0,0,0,100,0 | h=300,40,300,40,0,0,300,40",
        },
        .{
            .what = "an inline box around a block, whose lines are the container's own: that is no higher for how high they were in one column (all three)",
            .page =
            \\<div t=m style="columns:2;column-fill:auto;height:60px;width:200px;column-gap:0"><span>A<div t=b style="height:60px"></div>A</span></div>
            ,
            .wanted = "m=200,60,200,60,0,0,200,60 | b=100,60,100,60,0,20,200,60",
        },
        .{
            .what = "... and it scrolls",
            .page =
            \\<div t=m style="columns:2;column-fill:auto;height:60px;width:200px;column-gap:0;overflow:auto"><span>A<div t=b style="height:60px"></div>A</span></div>
            ,
            .wanted = "m=200,60,200,60,0,0,200,60",
        },
        .{
            .what = "... with a margin at the end",
            .page =
            \\<div t=m style="columns:2;column-fill:auto;height:60px;width:200px;column-gap:0;overflow:auto"><span>A<div t=b style="height:40px"></div>A</span><div style="height:10px;margin-bottom:90px"></div></div>
            ,
            .wanted = "m=200,60,200,60,0,0,200,60",
        },
        .{
            .what = "the last column is short of a line: the container is scrolled over all of it (all three)",
            .page =
            \\<div t=m style="columns:2;column-fill:auto;height:20px;width:220px;column-gap:20px;orphans:1;widows:1">A<br>A<br>A</div>
            ,
            .wanted = "m=340,20,220,20,0,0,220,20",
        },
        .{
            .what = "... and it scrolls (347 in Safari, which leaves out the padding at the end)",
            .page =
            \\<div t=m style="columns:2;column-fill:auto;height:20px;width:220px;column-gap:20px;orphans:1;widows:1;overflow:hidden;padding:0 7px">A<br>A<br>A</div>
            ,
            .wanted = "m=354,20,234,20,0,0,234,20",
        },
        .{
            .what = "... from right to left",
            .page =
            \\<div t=m style="columns:2;column-fill:auto;height:20px;width:220px;column-gap:20px;orphans:1;widows:1;overflow:hidden;direction:rtl">A<br>A<br>A</div>
            ,
            .wanted = "m=340,20,220,20,0,0,220,20",
        },
        .{
            .what = "... for a positioned box in the last one",
            .page =
            \\<div t=m style="columns:2;column-fill:auto;height:50px;width:200px;column-gap:0"><div t=r style="position:relative;height:30px"><div t=p style="position:absolute;top:0;height:110px;width:10px"></div></div></div>
            ,
            .wanted = "m=300,50,200,50,0,0,200,50 | r=100,110,100,30,0,0,100,30 | p=10,110,10,110,0,0,210,50",
        },
        .{
            .what = "the columns are full where a box is met that they do not hold: there is no other column for it",
            .page =
            \\<div t=m style="columns:2;column-gap:0;column-fill:auto;overflow:hidden;width:100px;height:20px"><div style="height:20px"></div><div style="height:20px"></div><div t=p style="position:absolute;left:0;top:0;width:5px;height:5px"></div></div>
            ,
            .wanted = "m=100,20,100,20,0,0,100,20",
        },
        .{
            .what = "nor where it stays where it was met",
            .page =
            \\<div t=m style="columns:2;column-gap:0;column-fill:auto;overflow:hidden;width:100px;height:20px"><div style="height:20px"></div><div style="height:20px"></div><div t=p style="position:absolute;width:5px;height:5px"></div></div>
            ,
            .wanted = "m=100,20,100,20,0,0,100,20",
        },
        .{
            .what = "nor below a break that is asked for (Chrome 160 has a column with nothing in it there: 150)",
            .page =
            \\<div t=m style="columns:2;column-gap:0;column-fill:auto;overflow:hidden;width:100px;height:20px"><div style="height:20px"></div><div style="height:20px;break-after:column"></div><div t=p style="position:absolute;left:0;top:0;width:5px;height:5px"></div></div>
            ,
            .wanted = "m=100,20,100,20,0,0,100,20",
        },
    }) |row| {
        var page = try test_page.Page.init(row.page, "line-height:20px");
        defer page.deinit();
        var boxes = std.mem.splitSequence(u8, row.wanted, " | ");
        while (boxes.next()) |own| {
            _ = try page.bounds(page.node(own[0..1]));
            const box = page.layout.layoutBox(TestTree.document, .{ .id = page.node(own[0..1]) }).?;
            var buffer: [128]u8 = undefined;
            const is = try std.fmt.bufPrint(&buffer, "{s}={d},{d},{d},{d},{d},{d},{d},{d}", .{ own[0..1], box.scroll_width, box.scroll_height, box.client.width, box.client.height, box.offset.x, box.offset.y, box.offset.width, box.offset.height });
            if (std.mem.eql(u8, is, own)) continue;
            failed += 1;
            std.debug.print("{s}\n  is     {s}\n  wanted {s}\n", .{ row.what, is, own });
        }
    }
    try testing.expectEqual(0, failed);
}

test "what a box in several columns clips is cut off in each of them (CSS Overflow 3 3.2, CSS Fragmentation 3 5.4; GitHub #1372)" {
    // Which element is at a point, one for each letter: 20px apart, from 10px on, in five lines at 5, 15, 25, 35 and 45px. (Chrome 160, Firefox 162 and Safari 27.3,
    // but where a row says another thing.)
    var failed: usize = 0;
    for ([_]struct { what: []const u8, page: []const u8, at: []const u8 }{
        .{
            .what = "what is below the end of a box in two columns is in neither",
            .page =
            \\<div t=m style="columns:3;column-fill:auto;height:50px;width:300px;column-gap:0"><div t=z style="height:20px"></div><div t=a style="height:50px;overflow:clip"><div t=c style="height:200px"></div></div><div t=b style="height:10px"></div></div>
            ,
            .at = "zzzzzcccccmmmmm zzzzzcccccmmmmm cccccbbbbbmmmmm cccccmmmmmmmmmm cccccmmmmmmmmmm",
        },
        .{
            .what = "what is beside each piece, and what is in it goes on in a third column",
            .page =
            \\<div t=m style="columns:3;column-fill:auto;height:50px;width:300px;column-gap:0"><div t=z style="height:20px"></div><div t=a style="height:50px;overflow-x:clip"><div t=c style="height:90px;width:130px"></div></div></div>
            ,
            .at = "zzzzzcccccccccc zzzzzcccccmmmmm ccccccccccmmmmm ccccccccccmmmmm ccccccccccmmmmm",
        },
        .{
            .what = "what is below it alone",
            .page =
            \\<div t=m style="columns:3;column-fill:auto;height:50px;width:300px;column-gap:0"><div t=z style="height:20px"></div><div t=a style="height:50px;overflow-y:clip"><div t=c style="height:200px;width:130px"></div></div><div t=b style="height:10px"></div></div>
            ,
            .at = "zzzzzccccccmmmm zzzzzccccccmmmm cccccbbbbbmmmmm ccccccmmmmmmmmm ccccccmmmmmmmmm",
        },
        .{
            .what = "by its padding edge: it has a border at its top and at its bottom, and none where a column ends",
            .page =
            \\<div t=m style="columns:3;column-fill:auto;height:50px;width:300px;column-gap:0"><div t=z style="height:20px"></div><div t=a style="height:42px;overflow:clip;border:4px solid"><div t=c style="height:200px;margin:-10px"></div></div></div>
            ,
            .at = "zzzzzcccccmmmmm zzzzzcccccmmmmm cccccmmmmmmmmmm cccccmmmmmmmmmm cccccmmmmmmmmmm",
        },
        .{
            .what = "by an edge of 8px around that (Chrome and Firefox; Safari knows no `overflow-clip-margin`)",
            .page =
            \\<div t=m style="columns:3;column-fill:auto;height:50px;width:300px;column-gap:0"><div t=z style="height:20px"></div><div t=a style="height:50px;overflow:clip;overflow-clip-margin:8px"><div t=c style="height:200px;width:130px;margin:0 -20px"></div></div></div>
            ,
            .at = "zzzzzcccccmmmmm zzzzzcccccmmmmm ccccccccccmmmmm cccccmmmmmmmmmm cccccmmmmmmmmmm",
        },
        .{
            .what = "by paint containment",
            .page =
            \\<div t=m style="columns:3;column-fill:auto;height:50px;width:300px;column-gap:0"><div t=z style="height:20px"></div><div t=a style="height:50px;contain:paint"><div t=c style="height:200px"></div></div><div t=b style="height:10px"></div></div>
            ,
            .at = "zzzzzcccccmmmmm zzzzzcccccmmmmm cccccbbbbbmmmmm cccccmmmmmmmmmm cccccmmmmmmmmmm",
        },
        .{
            .what = "a positioned box in it (Firefox and Safari; Chrome cuts it off nowhere behind the first column)",
            .page =
            \\<div t=m style="columns:3;column-fill:auto;height:50px;width:300px;column-gap:0"><div t=z style="height:20px"></div><div t=a style="height:50px;overflow:clip;position:relative"><div t=c style="height:20px"></div><div t=p style="position:absolute;top:10px;left:50px;height:90px;width:80px"></div></div></div>
            ,
            .at = "zzzzzaapppmmmmm zzzzzaapppmmmmm cccccmmmmmmmmmm ccpppmmmmmmmmmm aapppmmmmmmmmmm",
        },
        .{
            .what = "round corners, at its top and at its bottom",
            .page =
            \\<div t=m style="columns:3;column-fill:auto;height:50px;width:300px;column-gap:0"><div t=z style="height:20px"></div><div t=a style="height:50px;overflow:clip;border-radius:20px"><div t=c style="height:200px"></div></div></div>
            ,
            .at = "zzzzzcccccmmmmm zzzzzcccccmmmmm cccccmmmmmmmmmm cccccmmmmmmmmmm cccccmmmmmmmmmm",
        },
    }) |row| {
        var page = try test_page.Page.init(row.page, "");
        defer page.deinit();
        const from = try page.bounds(page.host);
        var is: std.ArrayList(u8) = .empty;
        defer is.deinit(testing.allocator);
        for (0..5) |line| {
            if (line != 0) try is.append(testing.allocator, ' ');
            for (0..15) |n| {
                const point: platform.Point = .{ .x = from.x + 10 + 20 * @as(f64, @floatFromInt(n)), .y = from.y + 5 + 10 * @as(f64, @floatFromInt(line)) };
                const hits = try page.layout.hitTest(TestTree.document, point, .all, testing.allocator);
                defer testing.allocator.free(hits);
                try is.append(testing.allocator, for ("zacbpm") |name| {
                    if (std.mem.indexOf(u8, row.page, &.{ 't', '=', name, ' ' }) != null and hits.len != 0 and hits[0].id == page.node(&.{name})) break name;
                } else '-');
            }
        }
        if (std.mem.eql(u8, is.items, row.at)) continue;
        failed += 1;
        std.debug.print("{s}\n  is     {s}\n  wanted {s}\n", .{ row.what, is.items, row.at });
    }
    try testing.expectEqual(0, failed);
}

test "a container of columns that is as wide as its contents has room for its columns when it has none, and under size containment (GitHub #1372)" {
    try test_page.expectBrowser(&.{
        .{
            .what = "no contents",
            .page =
            \\<div t=o style="float:left">
            \\<div t=a style="columns:60px 1"></div></div>
            ,
            .browser = "o=0,0,60,0 | a=0,0,60,0",
        },
        .{
            .what = "two of no contents",
            .page =
            \\<div t=o style="float:left">
            \\<div t=a style="columns:2 50px;column-gap:0"></div></div>
            ,
            .browser = "o=0,0,100,0 | a=0,0,100,0",
        },
        .{
            .what = "no box in it",
            .page =
            \\<div t=o style="float:left">
            \\<div t=a style="columns:3 50px;column-gap:10px"><b style="display:none">x</b></div></div>
            ,
            .browser = "o=0,0,170,0 | a=0,0,170,0",
        },
        .{
            .what = "a number alone",
            .page =
            \\<div t=o style="float:left">
            \\<div t=a style="columns:3;column-gap:10px"></div></div>
            ,
            .browser = "o=0,0,20,0 | a=0,0,20,0",
        },
        .{
            .what = "a width alone",
            .page =
            \\<div t=o style="float:left">
            \\<div t=a style="columns:50px;column-gap:10px"></div></div>
            ,
            .browser = "o=0,0,50,0 | a=0,0,50,0",
        },
        .{
            .what = "size containment",
            .page =
            \\<div t=o style="float:left">
            \\<div t=a style="columns:3 50px;column-gap:10px;contain:size">XXXXXXXXXXXX</div></div>
            ,
            .browser = "o=0,0,170,0 | a=0,0,170,0",
        },
        .{
            .what = "inline-size containment",
            .page =
            \\<div t=o style="float:left">
            \\<div t=a style="columns:3 50px;column-gap:10px;contain:inline-size">XXXXXXXXXXXX</div></div>
            ,
            .browser = "o=0,0,170,10 | a=0,0,170,10",
        },
        .{
            .what = "a number alone, size containment",
            .page =
            \\<div t=o style="float:left">
            \\<div t=a style="columns:3;column-gap:10px;contain:size">XXXXXXXXXXXX</div></div>
            ,
            .browser = "o=0,0,20,0 | a=0,0,20,0",
        },
        .{
            .what = "a size said",
            .page =
            \\<div t=o style="float:left">
            \\<div t=a style="columns:60px 1;contain:size;contain-intrinsic-width:100px;contain-intrinsic-height:50px">X</div></div>
            ,
            .browser = "o=0,0,100,50 | a=0,0,100,50",
        },
        .{
            .what = "a small size said",
            .page =
            \\<div t=o style="float:left">
            \\<div t=a style="columns:3 50px;column-gap:10px;contain:size;contain-intrinsic-width:20px;contain-intrinsic-height:50px">X</div></div>
            ,
            .browser = "o=0,0,20,50 | a=0,0,20,50",
        },
        .{
            .what = "an item",
            .page =
            \\<div t=o style="display:flex">
            \\<div t=a style="columns:3;min-width:0;column-gap:50px;contain:size;height:100px">
            \\<div style="width:1000px;height:1px"></div></div></div>
            ,
            .browser = "o=0,0,400,100 | a=0,0,100,100",
        },
        .{
            .what = "in a track of the least",
            .page =
            \\<div t=o style="display:grid;grid-template-columns:min-content auto">
            \\<div t=a style="columns:3 50px;column-gap:10px"></div>
            \\<div t=b>X</div></div>
            ,
            .browser = "o=0,0,400,10 | a=0,0,0,10 | b=0,0,400,10",
        },
        .{
            .what = "min-content, empty",
            .page =
            \\<div t=o style="float:left">
            \\<div t=a style="columns:3 50px;column-gap:10px;width:min-content"></div></div>
            ,
            .browser = "o=0,0,0,0 | a=0,0,0,0",
        },
        .{
            .what = "min-content, size containment",
            .page =
            \\<div t=o style="float:left">
            \\<div t=a style="columns:3 50px;column-gap:10px;width:min-content;contain:size">XXX</div></div>
            ,
            .browser = "o=0,0,0,0 | a=0,0,0,0",
        },
        .{
            .what = "a height",
            .page =
            \\<div t=o style="float:left">
            \\<div t=a style="columns:3 50px;column-gap:10px;height:20px"></div></div>
            ,
            .browser = "o=0,0,170,20 | a=0,0,170,20",
        },
    });
}

test "a box whose decoration is cloned has its border and its padding in each of its columns (CSS Fragmentation 3 5.4)" {
    // By the text; the web platform tests have the first, the second and the last as pictures (css-break, box-decoration-break-clone-001, -002, -015).
    try test_page.expectPieces(&.{
        .{
            .what = "a height that goes on",
            .page =
            \\<div t=c style="columns:2;column-gap:0;column-fill:auto;width:100px;height:100px"><div t=a style="padding:15px 0;box-decoration-break:clone"><div t=b style="height:140px"></div></div></div>
            ,
            .browser = "c=0,0,100,100 | a=0,0,50,100 + 50,0,50,100 | b=0,15,50,70 + 50,15,50,70",
        },
        .{
            .what = "a height of its own is that of its contents alone",
            .page =
            \\<div t=c style="columns:2;column-gap:0;column-fill:auto;width:100px;height:100px"><div t=a style="height:100px;padding:15px 0;box-decoration-break:clone"><div t=b style="height:155px"></div></div></div>
            ,
            .browser = "c=0,0,100,100 | a=0,0,50,100 + 50,0,50,60 | b=0,15,50,70 + 50,15,50,85",
        },
        .{
            .what = "one in the other",
            .page =
            \\<div t=c style="columns:2;column-gap:0;column-fill:auto;width:100px;height:100px"><div t=a style="padding:5px 0;box-decoration-break:clone"><div t=b style="padding:10px 0;box-decoration-break:clone"><div t=d style="height:140px"></div></div></div></div>
            ,
            .browser = "c=0,0,100,100 | a=0,0,50,100 + 50,0,50,100 | b=0,5,50,90 + 50,5,50,90 | d=0,15,50,70 + 50,15,50,70",
        },
        .{
            .what = "one that is not, in one that is",
            .page =
            \\<div t=c style="columns:2;column-gap:0;column-fill:auto;width:100px;height:100px"><div t=a style="padding:5px 0;box-decoration-break:clone"><div t=b style="padding:10px 0"><div t=d style="height:140px"></div></div></div></div>
            ,
            .browser = "c=0,0,100,100 | a=0,0,50,100 + 50,0,50,80 | b=0,5,50,90 + 50,5,50,70 | d=0,15,50,80 + 50,5,50,60",
        },
        .{
            .what = "blocks that keep whole",
            .page =
            \\<div t=c style="columns:2;column-gap:0;column-fill:auto;width:100px;height:100px"><div t=a style="padding:10px 0;box-decoration-break:clone"><div style="height:30px;break-inside:avoid"></div><div style="height:30px;break-inside:avoid"></div><div t=b style="height:30px;break-inside:avoid"></div></div></div>
            ,
            .browser = "c=0,0,100,100 | a=0,0,50,100 + 50,0,50,50 | b=50,10,50,30",
        },
        .{
            .what = "balanced",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:100px"><div t=a style="padding:10px 0;box-decoration-break:clone"><div style="height:40px;break-inside:avoid"></div><div t=b style="height:40px;break-inside:avoid"></div></div></div>
            ,
            .browser = "c=0,0,100,60 | a=0,0,50,60 + 50,0,50,60 | b=50,10,50,40",
        },
        .{
            .what = "a break that is asked for",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:100px"><div t=a style="padding:10px 0;box-decoration-break:clone"><div style="height:40px"></div><div t=b style="height:20px;break-before:column"></div></div></div>
            ,
            .browser = "c=0,0,100,60 | a=0,0,50,60 + 50,0,50,40 | b=50,10,50,20",
        },
        .{
            .what = "the items of a flex container",
            .page =
            \\<div t=c style="columns:4;column-gap:0;column-fill:auto;width:100px;height:100px"><div t=a style="display:flex;flex-direction:column;padding:10px 0;box-decoration-break:clone"><div t=b style="height:320px"></div></div></div>
            ,
            .browser = "c=0,0,100,100 | a=0,0,25,100 + 25,0,25,100 + 50,0,25,100 + 75,0,25,100 | b=0,10,25,80 + 25,10,25,80 + 50,10,25,80 + 75,10,25,80",
        },
    });
}

test "the first line in each column is trimmed, and the last one there, of a container that is trimmed (CSS Inline 3 6.2)" {
    // Lines of 20 px with 5 above and below the letters: three of them take 50.
    const lines = "<span t=a>XXXXX</span> <span t=b>XXXXX</span> <span t=d>XXXXX</span> <span t=e>XXXXX</span> <span t=f>XXXXX</span></div>";
    try test_page.expectPieces(&.{
        .{
            .what = "both",
            .in = "line-height:20px",
            .page = "<div t=c style=\"columns:2;column-gap:0;column-fill:auto;width:100px;height:50px;orphans:1;widows:1;text-box-trim:trim-both;text-box-edge:text\">" ++ lines,
            .browser = "c=0,0,100,50 | a=0,0,50,10 | b=0,20,50,10 | d=0,40,50,10 | e=50,0,50,10 | f=50,20,50,10",
        },
        .{
            .what = "none",
            .in = "line-height:20px",
            .page = "<div t=c style=\"columns:3;column-gap:0;column-fill:auto;width:150px;height:50px;orphans:1;widows:1\">" ++ lines,
            .browser = "c=0,0,150,50 | a=0,5,50,10 | b=0,25,50,10 | d=50,5,50,10 | e=50,25,50,10 | f=100,5,50,10",
        },
        .{
            .what = "a block in it that is a box of its own in each",
            .in = "line-height:20px",
            .page = "<div t=c style=\"columns:2;column-gap:0;column-fill:auto;width:100px;height:50px;orphans:1;widows:1\"><div style=\"text-box-trim:trim-both;text-box-edge:text;box-decoration-break:clone\">" ++ lines ++ "</div>",
            .browser = "c=0,0,100,50 | a=0,0,50,10 | b=0,20,50,10 | d=0,40,50,10 | e=50,0,50,10 | f=50,20,50,10",
        },
    });
}

test "a column ends where it does before a box that clips what is below a float (GitHub #1431)" {
    // `p` is Chrome 160, and `b` Firefox 162 and Safari 27.3. Firefox has a piece of `o` at the end of the first column too, and `p` as high as the second
    // one; Safari one piece of each. Chrome has `b` beside the float that it is to be below.
    try test_page.expectPieces(&.{
        .{
            .what = "in it, and behind it",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:100px;column-fill:auto"><div t=p><div t=f style="float:left;width:10px;height:250px"></div><div t=a style="height:100px"></div><div t=o style="overflow-y:clip;height:0"><div t=b style="clear:left;height:5px"></div></div></div></div>
            ,
            .browser = "c=0,0,300,100 | p=0,0,100,100 + 100,0,100,0 + 200,0,100,0 | f=0,0,10,100 + 100,0,10,100 + 200,0,10,50 | a=0,0,100,100 | o=100,0,100,0 + 200,0,100,0 | b=200,50,100,5",
        },
    });
}

test "a float below another one has the room of the column that it is in, and not that of the text beside them (GitHub #2411)" {
    // What a box clips is not parted behind the end of that: there it has all the room that it takes. (Chrome 160, Firefox 162 and Safari 27.3 the same.)
    try test_page.expectPieces(&.{
        .{
            .what = "below one that is not parted",
            .page =
            \\<div style="columns:3;column-gap:0;width:300px;height:100px;column-fill:auto"><div t=c style="height:150px;overflow-y:clip"><div t=w style="display:flow-root"><div t=a style="float:left;width:100px;height:300px"></div><div t=b style="float:left;width:100px;height:50px"></div></div></div></div>
            ,
            .browser = "c=0,0,100,100 + 100,0,100,50 | w=0,0,100,100 + 100,0,100,250 | a=0,0,100,100 + 100,0,100,200 | b=100,200,100,50",
        },
        .{
            .what = "with a block that ends in that column",
            .page =
            \\<div style="columns:3;column-gap:0;width:300px;height:100px;column-fill:auto"><div t=c style="height:150px;overflow-y:clip"><div t=w style="display:flow-root"><div t=a style="float:left;width:100px;height:300px"></div><div t=b style="float:left;width:100px;height:50px"></div><div t=n style="height:120px"></div></div></div></div>
            ,
            .browser = "c=0,0,100,100 + 100,0,100,50 | w=0,0,100,100 + 100,0,100,250 | a=0,0,100,100 + 100,0,100,200 | b=100,200,100,50 | n=0,0,100,100 + 100,0,100,20",
        },
    });
    // In a container in columns the later ones have more room than the first. (Chrome 160 and Firefox 162; Safari 27.3 has both containers in one another as if the outer one had no columns.)
    try test_page.expectPieces(&.{
        .{
            .what = "below one, in columns that are higher",
            .page =
            \\<div style="columns:2;column-gap:0;width:400px;height:100px;column-fill:auto"><div style="height:60px"></div><div style="columns:2;column-gap:0;column-fill:auto"><div t=a style="float:left;width:100px;height:150px"></div><div t=b style="float:left;width:100px;height:60px"></div></div></div>
            ,
            .browser = "a=0,60,100,40 + 100,60,100,40 + 200,0,100,70 | b=200,70,100,30 + 300,0,100,30",
        },
    });
}

test "a box that goes on as far as the floats in it is in each column down to the end of that (GitHub #2411, #2412)" {
    try test_page.expectPieces(&.{
        // (Chrome 160 and Firefox 162.)
        .{
            .what = "the later columns are higher",
            .page =
            \\<div style="columns:2;column-gap:0;width:400px;height:100px;column-fill:auto"><div style="height:60px"></div><div style="columns:2;column-gap:0;column-fill:auto"><div t=w style="display:flow-root"><div t=a style="float:left;width:100px;height:230px"></div></div></div></div>
            ,
            .browser = "w=0,60,100,40 + 100,60,100,40 + 200,0,100,100 + 300,0,100,50 | a=0,60,100,40 + 100,60,100,40 + 200,0,100,100 + 300,0,100,50",
        },
        // (Safari 27.3. Chrome 160 and Firefox 162 do not see the float outside in what is clipped, and have `b` right below `w` in its column.)
        .{
            .what = "a line in a box that clips is cleared of a float outside",
            .page =
            \\<div style="columns:3;column-gap:0;width:300px;height:100px;column-fill:auto"><div t=f style="float:left;width:10px;height:250px"></div><div t=a style="height:110px"></div><div style="overflow-y:clip;height:0"><div t=w>X<br style="clear:left"></div><div t=b style="height:5px"></div></div></div>
            ,
            .browser = "f=0,0,10,100 + 100,0,10,100 + 200,0,10,50 | a=0,0,100,100 + 100,0,100,10 | w=100,10,100,90 + 200,0,100,50 | b=200,50,100,5",
        },
    });
}

test "the margin above an item of a lane is gone where a column ends before it, and not where a break is asked for (CSS Fragmentation 3 5.2)" {
    // (WPT css/css-break/grid/grid-lanes/column-forced-breaks-margins.html.)
    try test_page.expectBrowser(&.{
        .{
            .what = "a column ends",
            .page =
            \\<div style="columns:2;column-gap:0;column-fill:auto;width:80px;height:100px"><div style="display:grid;grid-lanes:column;grid-template-columns:20px 20px"><div style="grid-column:1;height:90px"></div><div t=a style="grid-column:1;height:20px;margin-top:10px;break-inside:avoid"></div><div t=b style="grid-column:1;height:20px"></div></div></div>
            ,
            .browser = "a=40,0,20,20 | b=40,20,20,20",
        },
        .{
            .what = "a break is asked for",
            .page =
            \\<div style="columns:2;column-gap:0;column-fill:auto;width:80px;height:100px"><div style="display:grid;grid-lanes:column;grid-template-columns:20px 20px"><div style="grid-column:1;height:20px"></div><div t=a style="grid-column:1;height:20px;margin-top:10px;break-before:column"></div><div t=b style="grid-column:1;height:20px"></div></div></div>
            ,
            .browser = "a=40,10,20,20 | b=40,30,20,20",
        },
    });
}

test "a container in the last column that there may be, which has no end, ends there with what it holds, where a break is asked for in it (GitHub #2339)" {
    // (No browser was asked: how many columns there are at most is each one's own.)
    try test_page.expectPieces(&.{
        .{
            .what = "a break asked for in a box across it",
            .page =
            \\<div style="columns:2;column-gap:0;width:200px;height:1px;column-fill:auto"><div style="height:9998px"></div><div t=a style="columns:1"><div style="column-span:all"><div style="height:2px"></div><div t=x style="height:5px"></div><div t=b style="height:7px;break-before:column"></div></div></div></div>
            ,
            .browser = "a=999800,0,100,1 + 999900,0,100,1 + 1000000,0,100,12 | x=999900,1,100,0 + 1000000,0,100,5 | b=1000000,5,100,7",
        },
        .{
            .what = "a break asked for in its own columns",
            .page =
            \\<div style="columns:2;column-gap:0;width:200px;height:1px;column-fill:auto"><div style="height:9998px"></div><div t=a style="columns:1"><div style="height:2px"></div><div t=x style="height:5px"></div><div t=b style="height:7px;break-before:column"></div></div></div>
            ,
            .browser = "a=999800,0,100,1 + 999900,0,100,1 + 1000000,0,100,7 | x=1000000,0,100,5 | b=1000110,0,100,7",
        },
    });
}

test "the header or the footer of a table is said again in each column that the table is in, and in no other, whatever is behind the table" {
    const across = "<div style=\"column-span: all; height: 7px\"></div>";
    const header = "<div t=g style=\"display:table-header-group;break-inside:avoid\"><div style=\"display:table-row;\"><div style=\"display:table-cell;\"><div style=\"height:10px;width:30px\"></div></div></div></div><div style=\"display:table-row-group;\"><div style=\"display:table-row;\"><div style=\"display:table-cell;\"><div style=\"height:30px;width:30px\"></div></div></div><div style=\"display:table-row;\"><div style=\"display:table-cell;\"><div style=\"height:30px;width:30px\"></div></div></div><div style=\"display:table-row;\"><div style=\"display:table-cell;\"><div style=\"height:30px;width:30px\"></div></div></div><div style=\"display:table-row;\"><div style=\"display:table-cell;\"><div style=\"height:30px;width:30px\"></div></div></div></div>";
    const footer = "<div style=\"display:table-row-group;\"><div style=\"display:table-row;\"><div style=\"display:table-cell;\"><div style=\"height:30px;width:30px\"></div></div></div><div style=\"display:table-row;\"><div style=\"display:table-cell;\"><div style=\"height:30px;width:30px\"></div></div></div><div style=\"display:table-row;\"><div style=\"display:table-cell;\"><div style=\"height:30px;width:30px\"></div></div></div><div style=\"display:table-row;\"><div style=\"display:table-cell;\"><div style=\"height:30px;width:30px\"></div></div></div></div><div t=g style=\"display:table-footer-group;break-inside:avoid\"><div style=\"display:table-row;\"><div style=\"display:table-cell;\"><div style=\"height:10px;width:30px\"></div></div></div></div>";
    const Case = struct { style: []const u8 = "", table: []const u8, pieces: []const u8, again: []const platform.Point };
    // (`again`: from where it stands itself.)
    for ([_]Case{
        .{ .table = footer, .pieces = "g=120,60,30,10", .again = &.{.{ .x = -120 }} },
        .{ .table = header, .pieces = "g=0,0,30,10", .again = &.{.{ .x = 120 }} },
        .{ .style = "height: 60px; column-fill: auto", .table = footer, .pieces = "g=240,20,30,10", .again = &.{ .{ .x = -240, .y = 30 }, .{ .x = -120, .y = 30 } } },
        .{ .style = "height: 60px; column-fill: auto", .table = header, .pieces = "g=0,0,30,10", .again = &.{ .{ .x = 120 }, .{ .x = 240 } } },
    }) |case| for ([_][]const u8{ "", across, across ++ across, across ++ "<div style=\"height: 20px\"></div>" }) |behind| {
        const html = try std.mem.concat(testing.allocator, u8, &.{ "<div style=\"column-count: 2; column-gap: 20px; width: 220px; ", case.style, "\"><div style=\"display: table; border-spacing: 0\">", case.table, "</div>", behind, "</div>" });
        defer testing.allocator.free(html);
        errdefer std.debug.print("{s}\n", .{html});
        var page = try test_page.Page.init(html, "");
        defer page.deinit();
        var said: std.ArrayList(u8) = .empty;
        defer said.deinit(testing.allocator);
        errdefer std.debug.print("{s}\n", .{said.items});
        try testing.expect(!try page.differs(case.pieces, .pieces, &said));
        const tree = &page.layout.documents.get(TestTree.document.id).?.tree;
        try testing.expectEqual(1, tree.repeats.count());
        try testing.expectEqualSlices(platform.Point, case.again, tree.repeats.values()[0]);
    };
}

test "what sticks out of a heading across the columns of a container makes the columns around that higher (CSS Multicol 1 6 and 7.1, CSS Fragmentation 3 5, GitHub #1603)" {
    // Chrome 160. Safari 27.3 has the same columns and pieces, and Firefox 162 but for a last digit; it has a piece of no height of the heading and of its container in each column that something in them goes on in. That is so in
    // Chrome for what is in the flow alone, and in Safari for nothing. What sticks out of any other box that says how high it is counts as well, in all three and here. (A third of 100 px is 33.34 in Chrome, for it counts in 64ths.)
    // Where they differ: "one that is whole" Safari parts, as any scroll container, and the heading that clips; and a page with a heading in the outer container too has columns of 5 px above that in Safari, which puts the
    // pieces of the positioned box below it.
    try test_page.expectPieces(&.{
        .{
            .what = "its contents",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:400px"><div t=i style="columns:2;column-gap:0"><div t=h style="column-span:all;position:relative;height:10px"><div t=p style="height:100px;width:20px"></div></div></div></div>
            ,
            .browser = "c=0,0,400,50 | i=0,0,200,10 + 200,0,200,0 | h=0,0,200,10 + 200,0,200,0 | p=0,0,20,50 + 200,0,20,50",
        },
        .{
            .what = "below it 20 in columns",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:400px"><div t=i style="columns:2;column-gap:0"><div t=h style="column-span:all;position:relative;height:10px"><div t=p style="position:absolute;top:0;width:20px;"><div style="height:100px"></div></div></div><div t=x style="height:20px"></div></div></div>
            ,
            .browser = "c=0,0,400,50 | i=0,0,200,20 | h=0,0,200,10 | p=0,0,20,50 + 200,0,20,50 | x=0,10,100,10 + 100,10,100,10",
        },
        .{
            .what = "above it 20 in columns",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:400px"><div t=i style="columns:2;column-gap:0"><div t=x style="height:20px"></div><div t=h style="column-span:all;position:relative;height:10px"><div t=p style="position:absolute;top:0;width:20px;"><div style="height:100px"></div></div></div></div></div>
            ,
            .browser = "c=0,0,400,55 | i=0,0,200,20 | x=0,0,100,10 + 100,0,100,10 | h=0,10,200,10 | p=0,10,20,45 + 200,0,20,55",
        },
        .{
            .what = "above the container 30",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:400px"><div t=y style="height:30px"></div><div t=i style="columns:2;column-gap:0"><div t=h style="column-span:all;position:relative;height:10px"><div t=p style="position:absolute;top:0;width:20px;"><div style="height:100px"></div></div></div></div></div>
            ,
            .browser = "c=0,0,400,65 | y=0,0,200,30 | i=0,30,200,10 | h=0,30,200,10 | p=0,30,20,35 + 200,0,20,65",
        },
        .{
            .what = "below the container 30",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:400px"><div t=i style="columns:2;column-gap:0"><div t=h style="column-span:all;position:relative;height:10px"><div t=p style="position:absolute;top:0;width:20px;"><div style="height:100px"></div></div></div></div><div t=y style="height:30px"></div></div>
            ,
            .browser = "c=0,0,400,50 | i=0,0,200,10 | h=0,0,200,10 | p=0,0,20,50 + 200,0,20,50 | y=0,10,200,30",
        },
        .{
            .what = "three columns",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:600px"><div t=i style="columns:2;column-gap:0"><div t=h style="column-span:all;position:relative;height:10px"><div t=p style="position:absolute;top:0;width:20px;"><div style="height:100px"></div></div></div></div></div>
            ,
            .browser = "c=0,0,600,33.333 | i=0,0,200,10 | h=0,0,200,10 | p=0,0,20,33.333 + 200,0,20,33.333 + 400,0,20,33.333",
        },
        .{
            .what = "heading without a height, 40 in it",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:400px"><div t=i style="columns:2;column-gap:0"><div t=h style="column-span:all;position:relative"><div style="height:40px"></div><div t=p style="position:absolute;top:0;width:20px;"><div style="height:100px"></div></div></div></div></div>
            ,
            .browser = "c=0,0,400,50 | i=0,0,200,40 | h=0,0,200,40 | p=0,0,20,50 + 200,0,20,50",
        },
        .{
            .what = "positioned 50px down",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:400px"><div t=i style="columns:2;column-gap:0"><div t=h style="column-span:all;position:relative;height:10px"><div t=p style="position:absolute;top:0;width:20px;margin-top:50px"><div style="height:40px"></div></div></div></div></div>
            ,
            .browser = "c=0,0,400,45 | i=0,0,200,10 | h=0,0,200,10 | p=200,5,20,40",
        },
        .{
            .what = "positioned with a height",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:400px"><div t=i style="columns:2;column-gap:0"><div t=h style="column-span:all;position:relative;height:10px"><div t=p style="position:absolute;top:0;width:20px;height:100px"></div></div></div></div>
            ,
            .browser = "c=0,0,400,50 | i=0,0,200,10 | h=0,0,200,10 | p=0,0,20,50 + 200,0,20,50",
        },
        .{
            .what = "two headings",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:400px"><div t=i style="columns:2;column-gap:0"><div t=h style="column-span:all;position:relative;height:10px"><div t=p style="position:absolute;top:0;width:20px;"><div style="height:100px"></div></div></div><div t=j style="column-span:all;height:10px"></div></div></div>
            ,
            .browser = "c=0,0,400,50 | i=0,0,200,20 | h=0,0,200,10 | p=0,0,20,50 + 200,0,20,50 | j=0,10,200,10",
        },
        .{
            .what = "a holder in the heading",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:400px"><div t=i style="columns:2;column-gap:0"><div t=h style="column-span:all;height:10px"><div t=g style="position:relative;height:5px"><div t=p style="position:absolute;top:0;width:20px;"><div style="height:100px"></div></div></div></div></div></div>
            ,
            .browser = "c=0,0,400,50 | i=0,0,200,10 | h=0,0,200,10 | g=0,0,200,5 | p=0,0,20,50 + 200,0,20,50",
        },
        .{
            .what = "held by the inner container",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:400px"><div t=i style="columns:2;column-gap:0;position:relative"><div t=h style="column-span:all;height:10px"><div t=p style="position:absolute;top:0;width:20px;"><div style="height:100px"></div></div></div></div></div>
            ,
            .browser = "c=0,0,400,50 | i=0,0,200,10 | h=0,0,200,10 | p=0,0,20,50 + 200,0,20,50",
        },
        .{
            .what = "height 30, 100 positioned",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:400px;height:30px;column-fill:auto"><div t=i style="columns:2;column-gap:0"><div t=h style="column-span:all;position:relative;height:10px"><div t=p style="position:absolute;top:0;width:20px;"><div style="height:100px"></div></div></div></div></div>
            ,
            .browser = "c=0,0,400,30 | i=0,0,200,10 | h=0,0,200,10 | p=0,0,20,30 + 200,0,20,30 + 400,0,20,30 + 600,0,20,10",
        },
        .{
            .what = "height 30, four columns, 40 above",
            .page =
            \\<div t=c style="columns:4;column-gap:0;width:400px;height:30px;column-fill:auto"><div t=y style="height:40px"></div><div t=i style="columns:2;column-gap:0"><div t=h style="column-span:all;position:relative;height:10px"><div t=p style="position:absolute;top:0;width:20px;"><div style="height:70px"></div></div></div></div></div>
            ,
            .browser = "c=0,0,400,30 | y=0,0,100,30 + 100,0,100,10 | i=100,10,100,10 | h=100,10,100,10 | p=100,10,20,20 + 200,0,20,30 + 300,0,20,20",
        },
        .{
            .what = "height 100, heading 160, 190 positioned",
            .page =
            \\<div t=c style="columns:4;column-gap:0;width:400px;height:100px;column-fill:auto"><div style="height:40px"></div><div t=i style="columns:2;column-gap:0"><div t=h style="column-span:all;position:relative;height:160px"><div t=p style="position:absolute;top:0;width:20px;"><div style="height:290px"></div></div></div></div></div>
            ,
            .browser = "c=0,0,400,100 | i=0,40,100,60 + 100,0,100,100 | h=0,40,100,60 + 100,0,100,100 | p=0,40,20,60 + 100,0,20,100 + 200,0,20,100 + 300,0,20,30",
        },
        .{
            .what = "a gap of 20",
            .page =
            \\<div t=c style="columns:3;column-gap:20px;width:400px;height:40px;column-fill:auto"><div t=i style="columns:2;column-gap:0"><div t=h style="column-span:all;position:relative;height:10px"><div t=p style="position:absolute;top:0;width:20px;"><div style="height:100px"></div></div></div></div></div>
            ,
            .browser = "c=0,0,400,40 | i=0,0,120,10 | h=0,0,120,10 | p=0,0,20,40 + 140,0,20,40 + 280,0,20,20",
        },
        .{
            .what = "a border around the inner one",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:400px"><div t=i style="columns:2;column-gap:0;border:3px solid;padding:2px"><div t=h style="column-span:all;position:relative;height:10px"><div t=p style="position:absolute;top:0;width:20px;"><div style="height:100px"></div></div></div></div></div>
            ,
            .browser = "c=0,0,400,52.5 | i=0,0,200,20 | h=5,5,190,10 | p=5,5,20,47.5 + 205,0,20,52.5",
        },
        .{
            .what = "a border, sliced, fixed",
            .page =
            \\<div t=c style="columns:4;column-gap:0;width:400px;height:30px;column-fill:auto"><div t=i style="columns:2;column-gap:0;border:3px solid;padding:2px"><div t=h style="column-span:all;position:relative;height:10px"><div t=p style="position:absolute;top:0;width:20px;"><div style="height:70px"></div></div></div></div></div>
            ,
            .browser = "c=0,0,400,30 | i=0,0,100,20 | h=5,5,90,10 | p=5,5,20,25 + 105,0,20,30 + 205,0,20,15",
        },
        .{
            .what = "a margin at the left of the inner one",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:400px"><div t=i style="columns:2;column-gap:0;margin:0 0 0 20px"><div t=h style="column-span:all;position:relative;height:10px"><div t=p style="position:absolute;top:0;width:20px;"><div style="height:100px"></div></div></div></div></div>
            ,
            .browser = "c=0,0,400,50 | i=20,0,180,10 | h=20,0,180,10 | p=20,0,20,50 + 220,0,20,50",
        },
        .{
            .what = "bottom: 0",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:400px"><div t=i style="columns:2;column-gap:0"><div t=h style="column-span:all;position:relative;height:10px"><div t=p style="position:absolute;bottom:0;width:20px;height:100px"></div></div></div></div>
            ,
            .browser = "c=0,0,400,5 | i=0,0,200,5 + 200,0,200,5 | h=0,0,200,5 + 200,0,200,5 | p=0,-90,20,95 + 200,0,20,5",
        },
        .{
            .what = "top:100%",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:400px"><div t=i style="columns:2;column-gap:0"><div t=h style="column-span:all;position:relative;height:10px"><div t=p style="position:absolute;top:100%;width:20px;height:100px"></div></div></div></div>
            ,
            .browser = "c=0,0,400,55 | i=0,0,200,10 | h=0,0,200,10 | p=0,10,20,45 + 200,0,20,55",
        },
        .{
            .what = "lines in it",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:400px"><div t=i style="columns:2;column-gap:0"><div t=h style="column-span:all;position:relative;height:10px"><div t=p style="position:absolute;top:0;width:20px">A B C D E F</div></div></div></div>
            ,
            .browser = "c=0,0,400,30 | i=0,0,200,10 | h=0,0,200,10 | p=0,0,20,30 + 200,0,20,30",
        },
        .{
            .what = "one that is whole",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:400px"><div t=i style="columns:2;column-gap:0"><div t=h style="column-span:all;position:relative;height:10px"><div t=p style="position:absolute;top:0;width:20px;height:60px;overflow:hidden;break-inside:avoid"></div></div></div></div>
            ,
            .browser = "c=0,0,400,60 | i=0,0,200,10 | h=0,0,200,10 | p=0,0,20,60",
        },
        .{
            .what = "a heading that clips",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:400px"><div t=i style="columns:2;column-gap:0"><div t=h style="column-span:all;position:relative;height:10px;overflow:hidden"><div t=p style="position:absolute;top:0;width:20px;"><div style="height:100px"></div></div></div></div></div>
            ,
            .browser = "c=0,0,400,10 | i=0,0,200,10 | h=0,0,200,10 | p=0,0,20,100",
        },
        .{
            .what = "two positioned",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:400px"><div t=i style="columns:2;column-gap:0"><div t=h style="column-span:all;position:relative;height:10px"><div t=p style="position:absolute;top:0;width:20px;"><div style="height:100px"></div></div><div t=q style="position:absolute;top:0;left:50px;width:20px;height:60px"></div></div></div></div>
            ,
            .browser = "c=0,0,400,50 | i=0,0,200,10 | h=0,0,200,10 | p=0,0,20,50 + 200,0,20,50 | q=50,0,20,50 + 250,0,20,10",
        },
        .{
            .what = "one in the other",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:400px"><div t=i style="columns:2;column-gap:0"><div t=h style="column-span:all;position:relative;height:10px"><div t=p style="position:absolute;top:0;width:20px;height:20px"><div t=q style="position:absolute;top:0;width:10px;height:90px"></div></div></div></div></div>
            ,
            .browser = "c=0,0,400,45 | i=0,0,200,10 | h=0,0,200,10 | p=0,0,20,20 | q=0,0,10,45 + 200,0,10,45",
        },
        .{
            .what = "the page from right to left",
            .page =
            \\<div style="direction:rtl;width:400px"><div t=c style="columns:2;column-gap:0;width:400px"><div t=i style="columns:2;column-gap:0"><div t=h style="column-span:all;position:relative;height:10px"><div t=p style="position:absolute;top:0;width:20px;"><div style="height:100px"></div></div></div></div></div></div>
            ,
            .browser = "c=0,0,400,50 | i=200,0,200,10 | h=200,0,200,10 | p=380,0,20,50 + 180,0,20,50",
        },
        .{
            .what = "a heading in the outer one after it",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:400px"><div t=i style="columns:2;column-gap:0"><div t=h style="column-span:all;position:relative;height:10px"><div t=p style="position:absolute;top:0;width:20px;"><div style="height:100px"></div></div></div></div><div t=z style="column-span:all;height:10px"></div><div t=y style="height:20px"></div></div>
            ,
            .browser = "c=0,0,400,70 | i=0,0,200,10 | h=0,0,200,10 | p=0,0,20,50 + 200,0,20,50 | z=0,50,400,10 | y=0,60,200,10 + 200,60,200,10",
        },
    });
}

test "a column ends between the padding of a fieldset and its border, which are two boxes' (HTML 15.3.12, CSS Fragmentation 3 4.1, GitHub #1603)" {
    // Chrome 160, Firefox 162 and Safari 27.3 are alike wherever the padding has room in the column and nothing else could be parted. Of "two blocks" and "behind 5", where there is a better place before it, and of "a border of 5,
    // no padding" these are Chrome's: Firefox puts the border alone into the next column there, and Safari parts the padding, as it does that of any box.
    try test_page.expectPieces(&.{
        .{
            .what = "contents 5",
            .page =
            \\<div t=c style="columns:4;column-gap:0;column-fill:auto;height:40px;width:400px"><fieldset t=f style="margin:0;border:5px solid;padding:10px;"><div t=i style="height:5px;"></div></fieldset></div>
            ,
            .browser = "c=0,0,400,40 | f=0,0,100,35 | i=15,15,70,5",
        },
        .{
            .what = "contents 10",
            .page =
            \\<div t=c style="columns:4;column-gap:0;column-fill:auto;height:40px;width:400px"><fieldset t=f style="margin:0;border:5px solid;padding:10px;"><div t=i style="height:10px;"></div></fieldset></div>
            ,
            .browser = "c=0,0,400,40 | f=0,0,100,40 | i=15,15,70,10",
        },
        .{
            .what = "contents 15",
            .page =
            \\<div t=c style="columns:4;column-gap:0;column-fill:auto;height:40px;width:400px"><fieldset t=f style="margin:0;border:5px solid;padding:10px;"><div t=i style="height:15px;"></div></fieldset></div>
            ,
            .browser = "c=0,0,400,40 | f=0,0,100,40 + 100,0,100,5 | i=15,15,70,15",
        },
        .{
            .what = "contents 30",
            .page =
            \\<div t=c style="columns:4;column-gap:0;column-fill:auto;height:40px;width:400px"><fieldset t=f style="margin:0;border:5px solid;padding:10px;"><div t=i style="height:30px;"></div></fieldset></div>
            ,
            .browser = "c=0,0,400,40 | f=0,0,100,40 + 100,0,100,20 | i=15,15,70,25 + 115,0,70,5",
        },
        .{
            .what = "contents 15, text below",
            .page =
            \\<div t=c style="columns:4;column-gap:0;column-fill:auto;height:40px;width:400px"><fieldset t=f style="margin:0;border:5px solid;padding:10px;"><div t=i style="height:15px;"></div></fieldset><div t=y style="height:10px"></div></div>
            ,
            .browser = "c=0,0,400,40 | f=0,0,100,40 + 100,0,100,5 | i=15,15,70,15 | y=100,5,100,10",
        },
        .{
            .what = "a legend of 10",
            .page =
            \\<div t=c style="columns:4;column-gap:0;column-fill:auto;height:40px;width:400px"><fieldset t=f style="margin:0;border:5px solid;padding:10px;"><legend t=l style="height:10px;padding:0">a</legend><div t=i style="height:10px;"></div></fieldset></div>
            ,
            .browser = "c=0,0,400,40 | f=0,0,100,40 + 100,0,100,5 | l=15,0,10,10 | i=15,20,70,10",
        },
        .{
            .what = "not to be parted",
            .page =
            \\<div t=c style="columns:4;column-gap:0;column-fill:auto;height:40px;width:400px"><div t=y style="height:10px"></div><fieldset t=f style="margin:0;border:5px solid;padding:10px;break-inside:avoid"><div t=i style="height:5px;"></div></fieldset></div>
            ,
            .browser = "c=0,0,400,40 | y=0,0,100,10 | f=100,0,100,35 | i=115,15,70,5",
        },
        .{
            .what = "a margin at the end of the contents",
            .page =
            \\<div t=c style="columns:4;column-gap:0;column-fill:auto;height:40px;width:400px"><fieldset t=f style="margin:0;border:5px solid;padding:10px;"><div t=i style="height:10px;margin-bottom:5px"></div></fieldset></div>
            ,
            .browser = "c=0,0,400,40 | f=0,0,100,40 + 100,0,100,5 | i=15,15,70,10",
        },
        .{
            .what = "a border of 5, no padding",
            .page =
            \\<div t=c style="columns:4;column-gap:0;column-fill:auto;height:40px;width:400px"><fieldset t=f style="margin:0;border:5px solid;padding:10px;padding:0"><div t=i style="height:33px;"></div></fieldset></div>
            ,
            .browser = "c=0,0,400,40 | f=0,0,100,38 + 100,0,100,5 | i=5,5,90,33",
        },
        .{
            .what = "a div",
            .page =
            \\<div t=c style="columns:4;column-gap:0;column-fill:auto;height:40px;width:400px"><div t=f style="margin:0;border:5px solid;padding:10px;"><div t=i style="height:15px;"></div></div></div>
            ,
            .browser = "c=0,0,400,40 | f=0,0,100,30 + 100,0,100,15 | i=15,15,70,15",
        },
        .{
            .what = "two blocks",
            .page =
            \\<div t=c style="columns:4;column-gap:0;column-fill:auto;height:40px;width:400px"><fieldset t=f style="margin:0;border:5px solid;padding:10px;"><div t=i style="height:7px"></div><div t=j style="height:8px"></div></fieldset></div>
            ,
            .browser = "c=0,0,400,40 | f=0,0,100,40 + 100,0,100,23 | i=15,15,70,7 | j=115,0,70,8",
        },
        .{
            .what = "not to be parted, too high",
            .page =
            \\<div t=c style="columns:4;column-gap:0;column-fill:auto;height:40px;width:400px"><fieldset t=f style="margin:0;border:5px solid;padding:10px;break-inside:avoid"><div t=i style="height:15px;"></div></fieldset></div>
            ,
            .browser = "c=0,0,400,40 | f=0,0,100,40 + 100,0,100,5 | i=15,15,70,15",
        },
        .{
            .what = "behind 5",
            .page =
            \\<div t=c style="columns:4;column-gap:0;column-fill:auto;height:40px;width:400px"><div t=y style="height:5px"></div><fieldset t=f style="margin:0;border:5px solid;padding:10px;"><div t=i style="height:10px;"></div></fieldset></div>
            ,
            .browser = "c=0,0,400,40 | y=0,0,100,5 | f=100,0,100,40 | i=115,15,70,10",
        },
        .{
            .what = "balanced, two blocks",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:400px"><fieldset t=f style="margin:0;border:5px solid;padding:10px;"><div t=i style="height:30px"></div><div t=j style="height:30px"></div></fieldset></div>
            ,
            .browser = "c=0,0,400,45 | f=0,0,200,45 + 200,0,200,45 | i=15,15,170,30 | j=215,0,170,30",
        },
        .{
            .what = "a fieldset in it",
            .page =
            \\<div t=c style="columns:4;column-gap:0;column-fill:auto;height:40px;width:400px"><fieldset t=f style="margin:0;border:5px solid;padding:10px;"><fieldset t=g style="margin:0;border:2px solid;padding:3px"><div t=i style="height:5px"></div></fieldset></fieldset></div>
            ,
            .browser = "c=0,0,400,40 | f=0,0,100,40 + 100,0,100,5 | g=15,15,70,15 | i=20,20,60,5",
        },
        .{
            .what = "a min-height",
            .page =
            \\<div t=c style="columns:4;column-gap:0;column-fill:auto;height:40px;width:400px"><fieldset t=f style="margin:0;border:5px solid;padding:10px;min-height:45px;box-sizing:border-box"><div t=i style="height:5px;"></div></fieldset></div>
            ,
            .browser = "c=0,0,400,40 | f=0,0,100,40 + 100,0,100,5 | i=15,15,70,5",
        },
        .{
            .what = "a float in it",
            .page =
            \\<div t=c style="columns:4;column-gap:0;column-fill:auto;height:40px;width:400px"><fieldset t=f style="margin:0;border:5px solid;padding:10px;display:flow-root"><div t=i style="float:left;width:10px;height:15px"></div></fieldset></div>
            ,
            .browser = "c=0,0,400,40 | f=0,0,100,40 + 100,0,100,5 | i=15,15,10,15",
        },
        .{
            .what = "nothing in it, padding 20",
            .page =
            \\<div t=c style="columns:4;column-gap:0;column-fill:auto;height:40px;width:400px"><fieldset t=f style="margin:0;border:5px solid;padding:10px;padding:20px 10px 15px"></fieldset></div>
            ,
            .browser = "c=0,0,400,40 | f=0,0,100,40 + 100,0,100,5",
        },
    });
}

test "the columns of a fieldset with a height of 0 are as high as those of one without a height (HTML 15.3.12, GitHub #1603)" {
    // Chrome 160 takes a height of 0 for none there, and its numbers are these. Firefox 162 has them but for "30 in a fieldset, height 0", which is in thirty pieces of 1 px there, and Safari 27.3 but for the last one, which it has in three
    // pieces, and for a float that is no legend. In a `<div>` of no height the columns are 1 px high in Chrome, Firefox and Crane, and as high as without one in Safari.
    try test_page.expectPieces(&.{
        .{
            .what = "legend floats, no height",
            .page =
            \\<fieldset t=f style="margin:0 2px;border:2px solid;padding:3.5px 7.5px 6.25px;display:flow-root;columns:60px;column-gap:0;width:200px"><legend t=l style="padding:0 2px;float:left;border:5px solid"></legend></fieldset>
            ,
            .browser = "f=2,0,219,23.75 | l=11.5,5.5,14,10",
        },
        .{
            .what = "legend floats, height 0",
            .page =
            \\<fieldset t=f style="margin:0 2px;border:2px solid;padding:3.5px 7.5px 6.25px;display:flow-root;height:0;columns:60px;column-gap:0;width:200px"><legend t=l style="padding:0 2px;float:left;border:5px solid"></legend></fieldset>
            ,
            .browser = "f=2,0,219,13.75 | l=11.5,5.5,14,10",
        },
        .{
            .what = "a div floats, height 0",
            .page =
            \\<fieldset t=f style="margin:0 2px;border:2px solid;padding:3.5px 7.5px 6.25px;display:flow-root;height:0;columns:60px;column-gap:0;width:200px"><div t=l style="float:left;border:5px solid"></div></fieldset>
            ,
            .browser = "f=2,0,219,13.75 | l=11.5,5.5,10,10",
        },
        .{
            .what = "30 in a fieldset, height 0",
            .page =
            \\<fieldset t=f style="margin:0 2px;border:2px solid;padding:3.5px 7.5px 6.25px;display:flow-root;height:0;columns:60px;column-gap:0;width:200px"><div t=l style="height:30px"></div></fieldset>
            ,
            .browser = "f=2,0,219,13.75 | l=11.5,5.5,66.667,10 + 78.167,5.5,66.667,10 + 144.833,5.5,66.667,10",
        },
        .{
            .what = "30 in a fieldset, height 10",
            .page =
            \\<fieldset t=f style="margin:0 2px;border:2px solid;padding:3.5px 7.5px 6.25px;display:flow-root;height:10px;columns:60px;column-gap:0;width:200px"><div t=l style="height:30px"></div></fieldset>
            ,
            .browser = "f=2,0,219,23.75 | l=11.5,5.5,66.667,10 + 78.167,5.5,66.667,10 + 144.833,5.5,66.667,10",
        },
        .{
            .what = "fieldset in a fieldset, height 0",
            .page =
            \\<fieldset t=f style="margin:0 2px;border:2px solid;padding:3.5px 7.5px 6.25px;display:flow-root;height:0;columns:60px;column-gap:0;width:200px"><fieldset t=l style="margin:0 2px;border:2px solid;padding:3.5px 7.5px 6.25px;display:flow-root"></fieldset></fieldset>
            ,
            .browser = "f=2,0,219,13.75 | l=13.5,5.5,62.667,13.75",
        },
    });
}

test "what sticks out of a column in one item of a row is of the height of that, and the others go on for so much less (CSS Fragmentation 3 4.4, GitHub #1603)" {
    // Chrome 160, but for a piece of no height that the row and its other items have in the next column there: here these are as high as the row in the first one, as in Firefox 162. The `clientHeight` of the row, and of a table that has only that, is as high as the row is without columns in all three browsers: 30 and not 32. Safari 27.3 parts the cell with the padding, and the picture, at the end
    // of the column; Firefox 162 parts no table, and has what sticks out of a flex container twice, as it was here.
    try test_page.expectPieces(&.{
        .{
            .what = "alone",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:28px;column-fill:auto"><table t=t style="border-spacing:0"><tr t=r><td t=x style="padding:0;padding:15px"></td><td t=y style="padding:0;">A</td></tr></table></div>
            ,
            .browser = "c=0,0,300,28 | t=0,0,40,30 | r=0,0,40,30 | x=0,0,30,30 | y=30,0,10,30",
        },
        .{
            .what = "a row below",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:28px;column-fill:auto"><table t=t style="border-spacing:0"><tr t=r><td t=x style="padding:0;padding:15px"></td><td t=y style="padding:0;">A</td></tr><tr t=q><td t=z style="padding:0;">B</td><td t=w style="padding:0;">B</td></tr></table></div>
            ,
            .browser = "c=0,0,300,28 | t=0,0,40,30 + 100,0,40,10 | r=0,0,40,30 | x=0,0,30,30 | y=30,0,10,30 | q=100,0,40,10 | z=100,0,30,10 | w=130,0,10,10",
        },
        .{
            .what = "padding 20",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:28px;column-fill:auto"><table t=t style="border-spacing:0"><tr t=r><td t=x style="padding:0;padding:20px"></td><td t=y style="padding:0;">A</td></tr><tr t=q><td t=z style="padding:0;">B</td></tr></table></div>
            ,
            .browser = "c=0,0,300,28 | t=0,0,50,40 + 100,0,50,10 | r=0,0,50,40 | x=0,0,40,40 | y=40,0,10,40 | q=100,0,50,10 | z=100,0,40,10",
        },
        .{
            .what = "a picture of 30",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:28px;column-fill:auto"><table t=t style="border-spacing:0"><tr t=r><td t=x style="padding:0;"><canvas width=10 height=30 style="display:block"></canvas></td><td t=y style="padding:0;">A</td></tr><tr t=q><td t=z style="padding:0;">B</td></tr></table></div>
            ,
            .browser = "c=0,0,300,28 | t=0,0,20,30 + 100,0,20,10 | r=0,0,20,30 | x=0,0,10,30 | y=10,0,10,30 | q=100,0,20,10 | z=100,0,10,10",
        },
        .{
            .what = "a picture of 30, four lines",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:28px;column-fill:auto"><table t=t style="border-spacing:0"><tr t=r><td t=x style="padding:0;"><canvas width=10 height=30 style="display:block"></canvas></td><td t=y style="padding:0;">A<br>A<br>A<br>A</td></tr><tr t=q><td t=z style="padding:0;">B</td></tr></table></div>
            ,
            .browser = "c=0,0,300,28 | t=0,0,20,30 + 100,0,20,28 + 200,0,20,10 | r=0,0,20,30 + 100,0,20,20 | x=0,0,10,30 + 100,0,10,20 | y=10,0,10,28 + 110,0,10,20 | q=200,0,20,10 | z=200,0,10,10",
        },
        .{
            .what = "a height of 30",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:28px;column-fill:auto"><table t=t style="border-spacing:0"><tr t=r><td t=x style="padding:0;height:30px"></td><td t=y style="padding:0;">A</td></tr><tr t=q><td t=z style="padding:0;">B</td></tr></table></div>
            ,
            .browser = "c=0,0,300,28 | t=0,0,20,28 + 100,0,20,12 | r=0,0,20,28 + 100,0,20,2 | x=0,0,10,28 + 100,0,10,2 | y=10,0,10,28 + 110,0,10,2 | q=100,2,20,10 | z=100,2,10,10",
        },
        .{
            .what = "flex: a picture of 30",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:28px;column-fill:auto"><div t=r style="display:flex"><div t=x><canvas width=10 height=30 style="display:block"></canvas></div><div t=y>A</div></div><div t=z>B</div></div>
            ,
            .browser = "c=0,0,300,28 | r=0,0,100,30 | x=0,0,10,30 | y=10,0,10,30 | z=100,0,100,10",
        },
        .{
            .what = "grid: a picture of 30",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:28px;column-fill:auto"><div t=r style="display:grid;grid-template-columns:50px 50px"><div t=x><canvas width=10 height=30 style="display:block"></canvas></div><div t=y>A</div></div><div t=z>B</div></div>
            ,
            .browser = "c=0,0,300,28 | r=0,0,100,30 | x=0,0,50,30 | y=50,0,50,30 | z=100,0,100,10",
        },
    });
}

test "what is wider than its column lies over what is in the next one, in the order that CSS 2 has (CSS Multicol 1 3.5, GitHub #1603)" {
    // "Column boxes do not establish new stacking contexts." Chrome 160, Firefox 162 and Safari 27.3 paint one column after the other: the piece of `a` in the second column is over `b` there, and so at 75, 85, 145 and 155 a click is
    // on `a`. A float or an inline block in the place of `b` lies over it in Chrome and Firefox too, and a positioned one in all three.
    var page = try test_page.Page.init(
        \\<div t=c style="columns:3;column-gap:30px;width:180px;height:100px;column-fill:auto"><div t=a style="height:250px"><div style="height:30px"></div><div t=b style="width:180px;height:40px"></div></div></div>
    , "");
    defer page.deinit();
    const from = try page.bounds(page.host);
    for ([_]f64{ 10, 50, 60, 75, 85, 120, 145, 155 }) |x| {
        const hits = try page.layout.hitTest(TestTree.document, .{ .x = from.x + x, .y = from.y + 35 }, .all, testing.allocator);
        defer testing.allocator.free(hits);
        try testing.expectEqual(page.node("b"), hits[0].id);
    }
}

test "what keeps two lines together in columns (CSS Fragmentation 3 3.3, GitHub #1603)" {
    try test_page.expectPieces(&.{
        // `widows` is 2 where nobody says it, and so the second line is not alone. In Chrome 160, Firefox 162 and Safari 27.3 `f` is 10 px high, with a line in each of two columns. Chrome gives up `widows` where `orphans` is
        // less than that and there is no third line; the other two do not apply the initial value, and Safari has 20 px as well once `widows: 2` is written there.
        .{
            .what = "`orphans: 1` alone",
            .page =
            \\<div t=f style="columns:2;column-gap:0;width:100px;orphans:1">AAA BBB</div>
            ,
            .browser = "f=0,0,100,20",
        },
        // `s` has two lines in it, and the empty container above them is none, as no empty block is: so it goes to the third column with both. In the three browsers it begins in the second one, for Chrome counts the container as a
        // line, and Firefox and Safari ask for no two of them.
        .{
            .what = "an empty container of columns beside them",
            .page =
            \\<div t=c style="columns:4;column-gap:0;width:400px"><canvas width=1 height=20></canvas><div t=d><br><section t=s><span><div t=e style="columns:2"></div><br>kkkk</span><div></div>eeeee fff</section></div></div>
            ,
            .browser = "c=0,0,400,22 | d=100,0,100,22 + 200,0,100,22 + 300,0,100,10 | s=200,0,100,22 + 300,0,100,10 | e=200,0,100,0",
        },
    });
}

test "what has no room at the top of a column begins in the next one of the container around this one, if that is higher (CSS Fragmentation 3 2.2 and 4.4, GitHub #2694)" {
    // Chrome 160 has it so of a box, a picture and lines. Firefox 162 has it of the boxes that say `break-inside: avoid`: where the first one has no room either it goes on in the next column, with nothing in this one. A picture and a
    // line that have no room take all of the container along there, and three lines are parted. Safari 27.3 lets each of them stick out of its column, over what is there.
    try test_page.expectPieces(&.{
        .{
            .what = "a picture of 100",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;height:100px;column-fill:auto"><div t=y style="height:50px;"></div><div t=i style="columns:2;column-gap:0;"><div t=x style="height:50px;"></div><canvas t=z width=10 height=100 style="display:block"></canvas></div></div>
            ,
            .browser = "c=0,0,200,100 | y=0,0,100,50 | i=0,50,100,50 + 100,0,100,100 | x=0,50,50,50 | z=100,0,10,100",
        },
        .{
            .what = "a picture of 120",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:100px;column-fill:auto"><div t=y style="height:50px;"></div><div t=i style="columns:2;column-gap:0;"><div t=x style="height:50px;"></div><canvas t=z width=10 height=120 style="display:block"></canvas></div></div>
            ,
            .browser = "c=0,0,300,100 | y=0,0,100,50 | i=0,50,100,50 + 100,0,100,100 | x=0,50,50,50 | z=100,0,10,120",
        },
        .{
            .what = "whole, 120",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:100px;column-fill:auto"><div t=y style="height:50px;"></div><div t=i style="columns:2;column-gap:0;"><div t=x style="height:50px;"></div><div t=z style="height:120px;break-inside:avoid"></div></div></div>
            ,
            .browser = "c=0,0,300,100 | y=0,0,100,50 | i=0,50,100,50 + 100,0,100,100 | x=0,50,50,50 | z=100,0,50,100 + 150,0,50,20",
        },
        .{
            .what = "whole, 60, first",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;height:100px;column-fill:auto"><div t=y style="height:50px;"></div><div t=i style="columns:2;column-gap:0;"><div t=z style="height:60px;break-inside:avoid"></div><div t=x style="height:20px;"></div></div></div>
            ,
            .browser = "c=0,0,200,100 | y=0,0,100,50 | i=100,0,100,60 | z=100,0,50,60 | x=150,0,50,20",
        },
        .{
            .what = "whole, 60, after 20",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;height:100px;column-fill:auto"><div t=y style="height:50px;"></div><div t=i style="columns:2;column-gap:0;"><div t=x style="height:20px;"></div><div t=z style="height:60px;break-inside:avoid"></div></div></div>
            ,
            .browser = "c=0,0,200,100 | y=0,0,100,50 | i=0,50,100,50 + 100,0,100,60 | x=0,50,50,20 | z=100,0,50,60",
        },
        .{
            .what = "whole, 60, then 20",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;height:100px;column-fill:auto"><div t=y style="height:50px;"></div><div t=i style="columns:2;column-gap:0;"><div t=x style="height:50px;"></div><div t=z style="height:60px;break-inside:avoid"></div><div t=w style="height:20px;"></div></div></div>
            ,
            .browser = "c=0,0,200,100 | y=0,0,100,50 | i=0,50,100,50 + 100,0,100,60 | x=0,50,50,50 | z=100,0,50,60 | w=150,0,50,20",
        },
        .{
            .what = "three columns in it",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;height:100px;column-fill:auto"><div t=y style="height:50px;"></div><div t=i style="columns:3;column-gap:0"><div t=x style="height:50px;"></div><div t=z style="height:60px;break-inside:avoid"></div><div t=w style="height:20px;"></div></div></div>
            ,
            .browser = "c=0,0,200,100 | y=0,0,100,50 | i=0,50,100,50 + 100,0,100,60 | x=0,50,33.33,50 | z=100,0,33.33,60 | w=133.33,0,33.33,20",
        },
        .{
            .what = "lines of 30",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;height:100px;column-fill:auto"><div t=y style="height:50px;"></div><div t=i style="columns:2;column-gap:0;"><div t=x style="line-height:30px">A<br>B<br>C</div></div></div>
            ,
            .browser = "c=0,0,200,100 | y=0,0,100,50 | i=100,0,100,60 | x=100,0,50,60 + 150,0,50,30",
        },
        .{
            .what = "lines of 60",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;height:100px;column-fill:auto"><div t=y style="height:50px;"></div><div t=i style="columns:2;column-gap:0;"><div t=x style="height:50px"></div><div t=z style="line-height:60px">B</div></div></div>
            ,
            .browser = "c=0,0,200,100 | y=0,0,100,50 | i=0,50,100,50 + 100,0,100,60 | x=0,50,50,50 | z=100,0,50,60",
        },
        .{
            .what = "three lines kept",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;height:100px;column-fill:auto"><div t=y style="height:50px;"></div><div t=i style="columns:2;column-gap:0;"><div t=x style="height:50px"></div><div t=z style="line-height:20px;orphans:3">B<br>B<br>B</div></div></div>
            ,
            .browser = "c=0,0,200,100 | y=0,0,100,50 | i=0,50,100,50 + 100,0,100,60 | x=0,50,50,50 | z=100,0,50,60",
        },
        .{
            .what = "a flex container, whole",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;height:100px;column-fill:auto"><div t=y style="height:50px;"></div><div t=i style="columns:2;column-gap:0;"><div t=x style="height:50px;"></div><div t=z style="display:flex;break-inside:avoid"><div t=w style="height:60px;width:5px"></div></div></div></div>
            ,
            .browser = "c=0,0,200,100 | y=0,0,100,50 | i=0,50,100,50 + 100,0,100,60 | x=0,50,50,50 | z=100,0,50,60 | w=100,0,5,60",
        },
        .{
            .what = "balanced, 30 above",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;"><div t=y style="height:30px;"></div><div t=i style="columns:2;column-gap:0;"><div t=x style="height:40px;break-inside:avoid"></div><div t=z style="height:40px;break-inside:avoid"></div><div t=w style="height:40px;break-inside:avoid"></div></div></div>
            ,
            .browser = "c=0,0,200,70 | y=0,0,100,30 | i=0,30,100,40 + 100,0,100,40 | x=0,30,50,40 | z=50,30,50,40 | w=100,0,50,40",
        },
        .{
            .what = "balanced, no border",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;"><div t=i style="columns:2;column-gap:0;"><div t=x style="height:37px;break-inside:avoid"></div><div t=y style="height:47px;break-inside:avoid"></div><div t=z style="height:27px;break-inside:avoid"></div></div></div>
            ,
            .browser = "c=0,0,200,47 | i=0,0,100,47 + 100,0,100,27 | x=0,0,50,37 | y=50,0,50,47 | z=100,0,50,27",
        },
        .{
            .what = "balanced, a border",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;"><div t=i style="columns:2;column-gap:0;border-top:3px solid"><div t=x style="height:37px;break-inside:avoid"></div><div t=y style="height:47px;break-inside:avoid"></div><div t=z style="height:27px;break-inside:avoid"></div></div></div>
            ,
            .browser = "c=0,0,200,47 | i=0,0,100,47 + 100,0,100,47 | x=0,3,50,37 | y=100,0,50,47 | z=150,0,50,27",
        },
        .{
            .what = "balanced, a border, two",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;"><div t=i style="columns:2;column-gap:0;border-top:3px solid"><div t=x style="height:37px;break-inside:avoid"></div><div t=y style="height:47px;break-inside:avoid"></div></div></div>
            ,
            .browser = "c=0,0,200,47 | i=0,0,100,47 + 100,0,100,47 | x=0,3,50,37 | y=100,0,50,47",
        },
        .{
            .what = "balanced, a border, a picture",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;"><div t=i style="columns:2;column-gap:0;border-top:3px solid"><div t=x style="height:37px;break-inside:avoid"></div><canvas t=y width=10 height=47 style="display:block"></canvas><div t=z style="height:27px;break-inside:avoid"></div></div></div>
            ,
            .browser = "c=0,0,200,47 | i=0,0,100,47 + 100,0,100,47 | x=0,3,50,37 | y=100,0,10,47 | z=150,0,50,27",
        },
        .{
            .what = "balanced, a border of 20",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;"><div t=i style="columns:2;column-gap:0;border-top:20px solid"><div t=x style="height:37px;break-inside:avoid"></div><div t=y style="height:47px;break-inside:avoid"></div><div t=z style="height:27px;break-inside:avoid"></div></div></div>
            ,
            .browser = "c=0,0,200,57 | i=0,0,100,57 + 100,0,100,47 | x=0,20,50,37 | y=100,0,50,47 | z=150,0,50,27",
        },
        .{
            .what = "in a height of its own",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:100px;column-fill:auto"><div t=y style="height:50px;"></div><div t=i style="columns:2;column-gap:0;height:120px;column-fill:auto"><div t=x style="height:50px;"></div><div t=z style="height:60px;break-inside:avoid"></div></div></div>
            ,
            .browser = "c=0,0,300,100 | y=0,0,100,50 | i=0,50,100,50 + 100,0,100,70 | x=0,50,50,50 | z=100,0,50,60",
        },
        .{
            .what = "below it",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;height:100px;column-fill:auto"><div t=y style="height:50px;"></div><div t=i style="columns:2;column-gap:0;"><div t=x style="height:50px;"></div><div t=z style="height:60px;break-inside:avoid"></div></div><div t=w style="height:20px;"></div></div>
            ,
            .browser = "c=0,0,200,100 | y=0,0,100,50 | i=0,50,100,50 + 100,0,100,60 | x=0,50,50,50 | z=100,0,50,60 | w=100,60,100,20",
        },
        .{
            .what = "a next column that is no higher",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:300px;height:100px;column-fill:auto"><div t=i style="columns:2;column-gap:0;"><div t=x style="height:100px;"></div><div t=z style="height:120px;break-inside:avoid"></div></div></div>
            ,
            .browser = "c=0,0,300,100 | i=0,0,100,100 + 100,0,100,10 | x=0,0,50,100 | z=50,0,50,100 + 100,0,50,10 + 150,0,50,10",
        },
        .{
            .what = "a first thing that is higher than what the border leaves",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:360px;"><div t=i style="columns:2;column-gap:0;padding-top:5px"><div t=b1 style="height:15px;width:10px;overflow:hidden"></div><div t=b2 style="break-inside:avoid;border-top:3px solid"><div t=b3 style="border-top:3px solid;height:8px"></div></div></div><div t=b4 style="height:8px"></div></div>
            ,
            .browser = "c=0,0,360,20 | i=0,0,120,20 | b1=0,5,10,15 | b2=60,5,60,14 | b3=60,8,60,11 | b4=120,0,120,8",
        },
        .{
            .what = "behind a break that is asked for",
            .page =
            \\<div t=c style="columns:3;column-gap:0;width:360px;"><div t=i style="columns:2;column-gap:0;border-top:3px solid"><div t=b1 style="break-inside:avoid;height:24px"></div><div t=b2 style="break-inside:avoid;break-before:column;height:37px"></div></div></div>
            ,
            .browser = "c=0,0,360,37 | i=0,0,120,37 + 120,0,120,37 | b1=0,3,60,24 | b2=120,0,60,37",
        },
        .{
            .what = "lines after a parted one",
            .page =
            \\<div t=c style="columns:2;column-fill:auto;column-gap:0;width:200px;height:100px"><div t=y style="height:70px;contain:size"></div><div t=i style="break-before:avoid;columns:5;column-fill:auto;column-gap:0"><div t=x style="height:60px;break-inside:avoid"></div><div t=l style="line-height:30px">A<br>B<br>C</div></div><div t=e style="height:100px"></div></div>
            ,
            .browser = "c=0,0,200,100 | y=0,0,100,70 | i=0,70,100,30 | x=0,70,20,30 + 20,70,20,30 | l=40,70,20,30 + 60,70,20,30 + 80,70,20,30 | e=100,0,100,100",
        },
        .{
            .what = "a picture after a parted one",
            .page =
            \\<div t=c style="columns:2;column-fill:auto;column-gap:0;width:200px;height:100px"><div t=y style="height:70px;contain:size"></div><div t=i style="break-before:avoid;columns:5;column-fill:auto;column-gap:0"><div t=x style="height:60px;break-inside:avoid"></div><canvas t=z width=10 height=60 style="display:block"></canvas></div><div t=e style="height:100px"></div></div>
            ,
            .browser = "c=0,0,200,100 | y=0,0,100,70 | i=0,70,100,30 + 100,0,100,60 | x=0,70,20,30 + 20,70,20,30 | z=100,0,10,60 | e=100,60,100,40 + 200,0,100,60",
        },
        .{
            .what = "lines first, then whole",
            .page =
            \\<div t=c style="columns:2;column-fill:auto;column-gap:0;width:200px;height:100px"><div t=y style="height:70px;contain:size"></div><div t=i style="break-before:avoid;columns:5;column-fill:auto;column-gap:0"><div t=l style="line-height:30px">A<br>B<br>C</div><div t=z style="height:60px;break-inside:avoid"></div></div><div t=e style="height:100px"></div></div>
            ,
            .browser = "c=0,0,200,100 | y=0,0,100,70 | i=0,70,100,30 + 100,0,100,60 | l=0,70,20,30 + 20,70,20,30 + 40,70,20,30 | z=100,0,20,60 | e=100,60,100,40 + 200,0,100,60",
        },
        .{
            .what = "lines after a box that fits",
            .page =
            \\<div t=c style="columns:2;column-fill:auto;column-gap:0;width:200px;height:100px"><div t=y style="height:70px;contain:size"></div><div t=i style="break-before:avoid;columns:5;column-fill:auto;column-gap:0"><div t=x style="height:30px;break-inside:avoid"></div><div t=l style="line-height:30px">A<br>B<br>C</div></div><div t=e style="height:100px"></div></div>
            ,
            .browser = "c=0,0,200,100 | y=0,0,100,70 | i=0,70,100,30 + 100,0,100,90 | x=0,70,20,30 | l=100,0,20,90 | e=100,90,100,10 + 200,0,100,90",
        },
        // Chrome 160 parts `z` as well, once `x` is parted: 40,70,20,30 + 60,70,20,30. In Firefox 162 none of the two is, and the first column of `c` has nothing of them: 100,0,20,60 and 120,0,20,60. In Safari 27.3 none is either, and
        // both begin above the second column, over its edge: 100,-30,20,60 and 120,-30,20,60. Here `z` is whole, for there is another place for a break, before it (CSS Fragmentation 3 4.4).
        .{
            .what = "a whole box after a parted one",
            .page =
            \\<div t=c style="columns:2;column-fill:auto;column-gap:0;width:200px;height:100px"><div t=y style="height:70px;contain:size"></div><div t=i style="break-before:avoid;columns:5;column-fill:auto;column-gap:0"><div t=x style="height:60px;break-inside:avoid"></div><div t=z style="height:60px;break-inside:avoid"></div></div><div t=e style="height:100px"></div></div>
            ,
            .browser = "c=0,0,200,100 | y=0,0,100,70 | i=0,70,100,30 + 100,0,100,60 | x=0,70,20,30 + 20,70,20,30 | z=100,0,20,60 | e=100,60,100,40 + 200,0,100,60",
        },
        .{
            .what = "a fieldset with a height that has only a legend, as the last thing",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;height:100px;column-fill:auto"><div t=y style="height:50px"></div><div t=i style="columns:2;column-gap:0;height:50px;column-fill:auto"><div t=x style="height:50px"></div><fieldset t=z style="margin:0;border:0;padding:0;height:20px"><legend t=l style="padding:0">A</legend></fieldset></div></div>
            ,
            .browser = "c=0,0,200,100 | y=0,0,100,50 | i=0,50,100,50 | x=0,50,50,50 | z=50,50,50,20 | l=50,50,10,10",
        },
    });
}
