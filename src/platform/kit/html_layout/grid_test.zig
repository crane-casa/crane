//! Grid layout (grid.zig) against the browsers: the boxes that each page has in Chrome
//! 160.0.8195.19, asked with getBoundingClientRect. Firefox 162.0 has the same, but for the
//! two tests that say who differs; Safari 27.3 has them on five of six pages. (Where it does
//! not: columns that it does not size again once the rows are, `fit-content()` tracks under an
//! item over several, drawings without a size, and boxes to tick, which it does not stretch.)

const std = @import("std");
const platform = @import("platform");
const test_page = @import("test_page.zig");
const TestTree = @import("test_tree.zig").TestTree;

const testing = std.testing;

test "the tracks of a grid have the size that it says, share what is free by their factors, and are as large as their items need where nothing says it (CSS Grid 2 7.2, 12)" {
    try test_page.expectBrowser(&.{
        .{
            .what = "columns of a size, and a row more for what has no place",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:100px 50px"><div t=a>A</div><div t=b>B</div><div t=c>C</div></div>
            ,
            .browser = "g=0,0,400,20 | a=0,0,100,10 | b=100,0,50,10 | c=0,10,100,10",
        },
        .{
            .what = "`fr` shares the width",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:1fr 2fr"><div t=a>A</div><div t=b>B</div></div>
            ,
            .browser = "g=0,0,400,10 | a=0,0,133.33,10 | b=133.33,0,266.67,10",
        },
        .{
            .what = "... with gaps",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:1fr 1fr 1fr;gap:10px"><div t=a>A</div><div t=b>B</div><div t=c>C</div><div t=d>D</div></div>
            ,
            .browser = "g=0,0,400,30 | a=0,0,126.66,10 | b=136.66,0,126.67,10 | c=273.33,0,126.66,10 | d=0,20,126.66,10",
        },
        .{
            .what = "`auto` columns are as wide as their contents, and share the rest evenly",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:auto auto"><div t=a>AAAA</div><div t=b>BB</div></div>
            ,
            .browser = "g=0,0,400,10 | a=0,0,210,10 | b=210,0,190,10",
        },
        .{
            .what = "the least and the most of the contents, and `auto`",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:min-content max-content auto"><div t=a>AA AAA</div><div t=b>BB BBB</div><div t=c>CC</div></div>
            ,
            .browser = "g=0,0,400,20 | a=0,0,30,20 | b=30,0,60,20 | c=90,0,310,20",
        },
        .{
            .what = "`minmax()` and a percentage",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:minmax(50px,1fr) minmax(100px,200px) 20%"><div t=a>A</div><div t=b>B</div><div t=c>C</div></div>
            ,
            .browser = "g=0,0,400,10 | a=0,0,120,10 | b=120,0,200,10 | c=320,0,80,10",
        },
        .{
            .what = "`fit-content()`",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:fit-content(60px) fit-content(200px) 1fr"><div t=a>AAAA AAAA AAAA</div><div t=b>BB BBB</div><div t=c>C</div></div>
            ,
            .browser = "g=0,0,400,30 | a=0,0,60,30 | b=60,0,60,30 | c=120,0,280,30",
        },
        .{
            .what = "`repeat()` of a list",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:repeat(3,50px 10px)"><div t=a>A</div><div t=b>B</div><div t=c>C</div><div t=d>D</div></div>
            ,
            .browser = "g=0,0,400,10 | a=0,0,50,10 | b=50,0,10,10 | c=60,0,50,10 | d=110,0,10,10",
        },
        .{
            .what = "`auto-fill` has as many as fit",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:repeat(auto-fill,90px)"><div t=a>A</div><div t=b>B</div><div t=c>C</div><div t=d>D</div><div t=e>E</div></div>
            ,
            .browser = "g=0,0,400,20 | a=0,0,90,10 | b=90,0,90,10 | c=180,0,90,10 | d=270,0,90,10 | e=0,10,90,10",
        },
        .{
            .what = "... of a width that has a least one, with gaps",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:repeat(auto-fill,minmax(90px,1fr));gap:10px"><div t=a>A</div><div t=b>B</div><div t=c>C</div><div t=d>D</div><div t=e>E</div></div>
            ,
            .browser = "g=0,0,400,30 | a=0,0,92.5,10 | b=102.5,0,92.5,10 | c=205,0,92.5,10 | d=307.5,0,92.5,10 | e=0,20,92.5,10",
        },
        .{
            .what = "`auto-fit` drops the empty ones",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:repeat(auto-fit,minmax(90px,1fr));gap:10px"><div t=a>A</div><div t=b>B</div></div>
            ,
            .browser = "g=0,0,400,10 | a=0,0,195,10 | b=205,0,195,10",
        },
        .{
            .what = "... and centres what is left",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:repeat(auto-fit,90px);justify-content:center"><div t=a>A</div><div t=b>B</div></div>
            ,
            .browser = "g=0,0,400,10 | a=110,0,90,10 | b=200,0,90,10",
        },
        .{
            .what = "... or puts it at both ends, with no gap where a column was",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:repeat(auto-fit,90px);justify-content:space-between;gap:5px"><div t=a>A</div><div t=b>B</div></div>
            ,
            .browser = "g=0,0,400,10 | a=0,0,90,10 | b=310,0,90,10",
        },
        .{
            .what = "an item over a column of a size and an `fr`",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:100px 1fr"><div t=a style="grid-column:1 / 3">AAAA</div><div t=b>B</div><div t=c>C</div></div>
            ,
            .browser = "g=0,0,400,20 | a=0,0,400,10 | b=0,10,100,10 | c=100,10,300,10",
        },
        .{
            .what = "`auto` beside an `fr`",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:auto 1fr"><div t=a>AAAAAA BB</div><div t=b>B BBBB</div></div>
            ,
            .browser = "g=0,0,400,10 | a=0,0,90,10 | b=90,0,310,10",
        },
        .{
            .what = "an `fr` is no narrower than its longest word",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:1fr 1fr;width:60px"><div t=a>AAAAAA</div><div t=b>B</div></div>
            ,
            .browser = "g=0,0,60,10 | a=0,0,60,10 | b=60,0,10,10",
        },
        .{
            .what = "... but for `minmax(0,1fr)`",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:minmax(0,1fr) minmax(0,1fr);width:60px"><div t=a>AAAAAA</div><div t=b>B</div></div>
            ,
            .browser = "g=0,0,60,10 | a=0,0,30,10 | b=30,0,30,10",
        },
        .{
            .what = "factors that come to less than 1 leave some",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:.3fr .2fr"><div t=a>A</div><div t=b>B</div></div>
            ,
            .browser = "g=0,0,400,10 | a=0,0,120,10 | b=120,0,80,10",
        },
        .{
            .what = "... and so they do in a grid as wide as its contents",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:.3fr .2fr;float:left"><div t=a>AAAA</div><div t=b>BB</div></div>
            ,
            .browser = "g=0,0,60,10 | a=0,0,40,10 | b=40,0,20,10",
        },
        .{
            .what = "an `fr` in a grid as wide as its contents",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:1fr 2fr;float:left"><div t=a>AAAA</div><div t=b>BB</div></div>
            ,
            .browser = "g=0,0,120,10 | a=0,0,40,10 | b=40,0,80,10",
        },
        .{
            .what = "`auto` there",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:auto auto;float:left"><div t=a>AAAA AA</div><div t=b>BB BB</div></div>
            ,
            .browser = "g=0,0,120,10 | a=0,0,70,10 | b=70,0,50,10",
        },
        .{
            .what = "a percentage there is of the width that it makes",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:20% 1fr;float:left"><div t=a>AAAA</div><div t=b>BBBB BB</div></div>
            ,
            .browser = "g=0,0,110,10 | a=0,0,22,10 | b=22,0,88,10",
        },
        .{
            .what = "`minmax(auto,30px)` there",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:minmax(auto,30px) 1fr;float:left"><div t=a>AAAA BB</div><div t=b>BB</div></div>
            ,
            .browser = "g=0,0,50,20 | a=0,0,30,20 | b=30,0,20,20",
        },
        .{
            .what = "`fit-content()` where there is little room",
            .page =
            \\<div style="width:50px"><div t=g style="display:grid;grid-template-columns:fit-content(40px) auto;float:left"><div t=a>AAAA BB</div><div t=b>BB CC DD</div></div></div>
            ,
            .browser = "g=0,0,60,30 | a=0,0,40,30 | b=40,0,20,30",
        },
        .{
            .what = "`auto-fill` with no width to fill is one",
            .page =
            \\<div t=g style="display:inline-grid;grid-template-columns:repeat(auto-fill,50px)"><div t=a>A</div><div t=b>B</div></div>
            ,
            .browser = "g=0,0,50,20 | a=0,0,50,10 | b=0,10,50,10",
        },
        .{
            .what = "... a largest width is one to fill",
            .page =
            \\<div t=g style="display:inline-grid;grid-template-columns:repeat(auto-fill,50px);max-width:120px"><div t=a>A</div><div t=b>B</div></div>
            ,
            .browser = "g=0,0,100,10 | a=0,0,50,10 | b=50,0,50,10",
        },
        .{
            .what = "... and so is a least one, past its end",
            .page =
            \\<div t=g style="display:inline-grid;grid-template-columns:repeat(auto-fill,50px);min-width:120px"><div t=a>A</div><div t=b>B</div></div>
            ,
            .browser = "g=0,0,150,10 | a=0,0,50,10 | b=50,0,50,10",
        },
        .{
            .what = "`auto-fill` of a percentage",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:repeat(auto-fill,30%)"><div t=a>A</div><div t=b>B</div><div t=c>C</div><div t=d>D</div></div>
            ,
            .browser = "g=0,0,400,20 | a=0,0,120,10 | b=120,0,120,10 | c=240,0,120,10 | d=0,10,120,10",
        },
        .{
            .what = "... of `minmax()` counts the largest",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:repeat(auto-fill,minmax(30px,90px))"><div t=a>A</div><div t=b>B</div><div t=c>C</div><div t=d>D</div><div t=e>E</div></div>
            ,
            .browser = "g=0,0,400,20 | a=0,0,90,10 | b=90,0,90,10 | c=180,0,90,10 | d=270,0,90,10 | e=0,10,90,10",
        },
        .{
            .what = "the implicit columns take turns with their sizes",
            .page =
            \\<div t=g style="display:grid;grid-auto-columns:30px 40px;grid-auto-flow:column"><div t=a>A</div><div t=b>B</div><div t=c>C</div></div>
            ,
            .browser = "g=0,0,400,10 | a=0,0,30,10 | b=30,0,40,10 | c=70,0,30,10",
        },
        .{
            .what = "... and before the first one from the last",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:50px;grid-auto-columns:30px 40px"><div t=a style="grid-column:4">A</div><div t=b style="grid-column:-4">B</div><div t=c style="grid-column:3">C</div><div t=d style="grid-column:-3">D</div></div>
            ,
            .browser = "g=0,0,400,30 | a=190,0,30,10 | b=0,10,30,10 | c=150,10,40,10 | d=30,20,40,10",
        },
        .{
            .what = "an `auto` column is no wider than the box",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:auto;width:50px"><div t=a>AAAAAAAA BB</div></div>
            ,
            .browser = "g=0,0,50,20 | a=0,0,80,20",
        },
        .{
            .what = "two that have too little room",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:auto auto;width:100px"><div t=a>AAAA AAAA AAAA</div><div t=b>BB BB</div></div>
            ,
            .browser = "g=0,0,100,30 | a=0,0,60,30 | b=60,0,40,30",
        },
        .{
            .what = "... and enough",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:auto auto;width:200px"><div t=a>AAAA AAAA AAAA</div><div t=b>BB BB</div></div>
            ,
            .browser = "g=0,0,200,10 | a=0,0,145,10 | b=145,0,55,10",
        },
        .{
            .what = "an `fr` between them",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:auto 1fr auto;width:200px"><div t=a>AAAA AAAA AAAA</div><div t=b>BB BB</div><div t=c>CC CC CC</div></div>
            ,
            .browser = "g=0,0,200,20 | a=0,0,100,20 | b=100,0,20,20 | c=120,0,80,20",
        },
        .{
            .what = "`minmax()` of words",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:minmax(min-content,50px) minmax(20px,max-content);justify-content:start"><div t=a>AAAA AAAA AAAA</div><div t=b>BB BB</div></div>
            ,
            .browser = "g=0,0,400,30 | a=0,0,50,30 | b=50,0,50,30",
        },
        .{
            .what = "`minmax(max-content,1fr)`",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:minmax(max-content,1fr) 1fr;width:100px"><div t=a>AAAA AAA</div><div t=b>BB BB</div></div>
            ,
            .browser = "g=0,0,100,20 | a=0,0,80,20 | b=80,0,20,20",
        },
        .{
            .what = "two items in one area",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:100px"><div t=a style="grid-row:1;grid-column:1;height:30px">A</div><div t=b style="grid-row:1;grid-column:1">B</div></div>
            ,
            .browser = "g=0,0,400,30 | a=0,0,100,30 | b=0,0,100,30",
        },
        .{
            .what = "an empty grid",
            .page =
            \\<div t=g style="display:grid"></div>
            ,
            .browser = "g=0,0,400,0",
        },
        .{
            .what = "... with a template",
            .page =
            \\<div t=g style="display:grid;grid-template-rows:20px 30px;grid-template-columns:40px"></div>
            ,
            .browser = "g=0,0,400,50",
        },
        .{
            .what = "... inline",
            .page =
            \\<div t=g style="display:inline-grid;grid-template-rows:20px 30px;grid-template-columns:40px 1fr;gap:5px"></div>
            ,
            .browser = "g=0,0,45,55",
        },
        .{
            .what = "a width in percent in `min-content`",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:min-content"><div t=a style="width:50%">AAAA BB</div></div>
            ,
            .browser = "g=0,0,400,20 | a=0,0,20,20",
        },
        .{
            .what = "a least width in percent",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:auto;justify-content:start"><div t=a style="min-width:50%">AAAA BB</div></div>
            ,
            .browser = "g=0,0,400,10 | a=0,0,70,10",
        },
        .{
            .what = "margins and paddings in percent",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:auto;justify-content:start"><div t=a style="margin:0 10%;padding:0 5%">AAAA BB</div></div>
            ,
            .browser = "g=0,0,400,20 | a=7,0,56,20",
        },
        .{
            .what = "a largest width",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:auto;justify-content:start"><div t=a style="max-width:50px">AAAA BB CC</div></div>
            ,
            .browser = "g=0,0,400,20 | a=0,0,50,20",
        },
        .{
            .what = "words that are wider than the columns",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:50px 50px"><div t=a>AAAAAAA</div><div t=b style="grid-column:span 2">AAAAAAA AAAAAAA</div></div>
            ,
            .browser = "g=0,0,400,30 | a=0,0,50,10 | b=0,10,100,20",
        },
        .{
            .what = "a width in percent in a grid as wide as its contents",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:auto 50px;float:left"><div t=a style="width:50%">AAAA BBB</div><div t=b style="">A</div></div>
            ,
            .browser = "g=0,0,130,20 | a=0,0,40,20 | b=80,0,50,20",
        },
        .{
            .what = "... a least one",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:auto 50px;float:left"><div t=a style="min-width:50%">AAAA BBB</div><div t=b style="">A</div></div>
            ,
            .browser = "g=0,0,130,10 | a=0,0,80,10 | b=80,0,50,10",
        },
        .{
            .what = "... a largest one",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:auto 50px;float:left"><div t=a style="max-width:50%">AAAA BBB</div><div t=b style="">A</div></div>
            ,
            .browser = "g=0,0,130,20 | a=0,0,40,20 | b=80,0,50,20",
        },
        .{
            .what = "a width in percent in little room",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:auto 50px;width:80px"><div t=a style="width:50%">AAAA BBB</div><div t=b style="">A</div></div>
            ,
            .browser = "g=0,0,80,20 | a=0,0,20,20 | b=40,0,50,20",
        },
        .{
            .what = "... a least one",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:auto 50px;width:80px"><div t=a style="min-width:50%">AAAA BBB</div><div t=b style="">A</div></div>
            ,
            .browser = "g=0,0,80,20 | a=0,0,30,20 | b=30,0,50,20",
        },
        .{
            .what = "... a largest one",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:auto 50px;width:80px"><div t=a style="max-width:50%">AAAA BBB</div><div t=b style="">A</div></div>
            ,
            .browser = "g=0,0,80,20 | a=0,0,20,20 | b=40,0,50,20",
        },
        .{
            .what = "a width that is larger than the column's largest",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:minmax(auto,20px) 50px;width:80px"><div t=a style="width:35px">AAAA BBB</div><div t=b style="">A</div></div>
            ,
            .browser = "g=0,0,80,20 | a=0,0,35,20 | b=35,0,50,20",
        },
        .{
            .what = "paddings that are",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:minmax(auto,20px) 50px;width:80px"><div t=a style="padding:0 15px">AAAA BBB</div><div t=b style="">A</div></div>
            ,
            .browser = "g=0,0,80,20 | a=0,0,30,20 | b=30,0,50,20",
        },
        .{
            .what = "a picture that is",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:minmax(auto,20px) 50px;width:80px"><canvas t=a width=40 height=20 style=""></canvas><div t=b style="">A</div></div>
            ,
            .browser = "g=0,0,80,20 | a=0,0,40,20 | b=20,0,50,20",
        },
        .{
            .what = "a picture with a width in percent may be pressed to nothing",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:auto 50px;width:80px"><canvas t=a width=40 height=20 style="width:100%"></canvas><div t=b style="">A</div></div>
            ,
            .browser = "g=0,0,80,15 | a=0,0,30,15 | b=30,0,50,15",
        },
    });
}

test "what an item over several tracks needs is shared out among them (CSS Grid 2 12.5)" {
    try test_page.expectBrowser(&.{
        .{
            .what = "two `auto` columns share what an item over both needs besides",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:auto auto;justify-content:start"><div t=a>AA</div><div t=b>B</div><div t=c style="grid-column:span 2">CCCCCCCCCC</div></div>
            ,
            .browser = "g=0,0,400,20 | a=0,0,55,10 | b=55,0,45,10 | c=0,10,100,10",
        },
        .{
            .what = "... with a gap, and one that has no part in it",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:auto auto auto;justify-content:start;gap:10px"><div t=a>AA</div><div t=b>B</div><div t=x>X</div><div t=c style="grid-column:span 2">CCCCCCCCCC</div></div>
            ,
            .browser = "g=0,0,400,30 | a=0,0,50,10 | b=60,0,40,10 | x=110,0,10,10 | c=0,20,100,10",
        },
        .{
            .what = "the least of a word goes to one, the rest to the other",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:min-content max-content;justify-content:start"><div t=c style="grid-column:span 2">CCC CCCCC CC</div></div>
            ,
            .browser = "g=0,0,400,10 | c=0,0,120,10",
        },
        .{
            .what = "a column of a size takes none",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:50px auto;justify-content:start"><div t=c style="grid-column:span 2">CCC CCCCC CC</div></div>
            ,
            .browser = "g=0,0,400,10 | c=0,0,120,10",
        },
        .{
            .what = "columns up to their largest sizes, and past those evenly",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:minmax(auto,50px) minmax(auto,100px);justify-content:start"><div t=a>A</div><div t=b>B</div><div t=c style="grid-column:span 2">CCCCCCCCCCCCCCCCCCCC</div></div>
            ,
            .browser = "g=0,0,400,20 | a=0,0,50,10 | b=50,0,100,10 | c=0,10,150,10",
        },
        .{
            .what = "one that has a largest size and one that has none",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:minmax(auto,50px) auto;justify-content:start"><div t=a>A</div><div t=b>B</div><div t=c style="grid-column:span 2">CCCCCCCCCCCCCCCCCCCC</div></div>
            ,
            .browser = "g=0,0,400,20 | a=0,0,50,10 | b=50,0,150,10 | c=0,10,200,10",
        },
        .{
            .what = "a column of a size that could grow is not asked first",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:minmax(10px,50px) minmax(auto,100px);justify-content:start"><div t=c style="grid-column:span 2">CCCCCCCCCCCCCCCCCCCC</div></div>
            ,
            .browser = "g=0,0,400,10 | c=0,0,190,10",
        },
        .{
            .what = "`minmax(min-content,max-content)`",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:minmax(10px,50px) minmax(min-content,max-content);justify-content:start"><div t=c style="grid-column:span 2">CCCCCCCCCC CC</div></div>
            ,
            .browser = "g=0,0,400,10 | c=0,0,140,10",
        },
        .{
            .what = "`fr` columns are not asked by an item over both",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:1fr 2fr;width:90px"><div t=c style="grid-column:span 2">CCCCCCCCCCCC</div></div>
            ,
            .browser = "g=0,0,90,10 | c=0,0,90,10",
        },
        .{
            .what = "nor is one beside an `auto` column",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:auto 1fr;width:90px"><div t=a>AA</div><div t=b>B</div><div t=c style="grid-column:span 2">CCCCCCCCCCCC</div></div>
            ,
            .browser = "g=0,0,90,20 | a=0,0,20,10 | b=20,0,70,10 | c=0,10,90,10",
        },
        .{
            .what = "items over two and over three",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:auto auto auto;float:left"><div t=a>AA</div><div t=b>B</div><div t=x>X</div><div t=c style="grid-column:span 3">CC CC CC CC</div><div t=d style="grid-column:span 2">DDDDDDDDD</div></div>
            ,
            .browser = "g=0,0,110,30 | a=0,0,53.33,10 | b=53.33,0,43.33,10 | x=96.66,0,13.34,10 | c=0,10,110,10 | d=0,20,96.66,10",
        },
        .{
            .what = "`fit-content()` among them",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:fit-content(30px) auto;float:left"><div t=a>AA AAA</div><div t=b>B</div><div t=c style="grid-column:span 2">CCC CCCC CCC</div></div>
            ,
            .browser = "g=0,0,120,30 | a=0,0,30,20 | b=30,0,90,20 | c=0,20,120,10",
        },
        .{
            .what = "an item that scrolls in `fit-content()`",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:40px;grid-auto-columns:fit-content(60px);justify-items:right;justify-content:start"><div t=a style="grid-column:2;grid-row:1;min-width:40px;margin:0 5px;overflow:auto">AA BB</div></div>
            ,
            .browser = "g=0,0,400,10 | a=45,0,50,10",
        },
        .{
            .what = "... which an item over it makes larger",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:fit-content(60px) auto;justify-content:start"><div t=a style="overflow:auto">AAAA BBBB</div><div t=b style="grid-column:span 2;width:90px">A</div></div>
            ,
            .browser = "g=0,0,400,30 | a=0,0,60,20 | b=0,20,90,10",
        },
        .{
            .what = "a factor below 1: its part of what there is once the height is known",
            .page =
            \\<div t=g style="display:grid;grid-template-rows:.5fr max-content;gap:5px"><div t=a style="grid-row:span 2;width:20px"><div t=c style="height:180px"></div></div><div t=b style="height:10px;grid-row:2;grid-column:2">A</div></div>
            ,
            .browser = "g=0,0,400,97.5 | a=0,0,20,56.25 | c=0,0,20,180 | b=207.5,46.25,192.5,10",
        },
        .{
            .what = "... with a percentage of that in the item",
            .page =
            \\<div t=g style="display:grid;grid-template-rows:.5fr max-content;gap:5px"><div t=a style="grid-row:span 2;width:20px"><div t=c style="height:100%">A</div><div t=d style="height:150px"></div></div><div t=b style="height:10px;grid-row:2;grid-column:2">A</div></div>
            ,
            .browser = "g=0,0,400,87.5 | a=0,0,20,51.25 | c=0,0,20,51.25 | d=0,51.25,20,150 | b=207.5,41.25,192.5,10",
        },
        .{
            .what = "two of a half",
            .page =
            \\<div t=g style="display:grid;grid-template-rows:.5fr .5fr"><div t=a style="height:30px">A</div><div t=b style="height:10px">A</div></div>
            ,
            .browser = "g=0,0,400,45 | a=0,0,400,30 | b=0,30,400,10",
        },
        .{
            .what = "a word over `fit-content()` and `auto`: both grow, however large the first is",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:fit-content(30px) auto;justify-content:start"><div t=a style="">A</div><div t=b style="">B</div><div t=c style="grid-column:span 2">CCCCCCCCCCCC</div></div>
            ,
            .browser = "g=0,0,400,20 | a=0,0,60,10 | b=60,0,60,10 | c=0,10,120,10",
        },
        .{
            .what = "... over two of `fit-content()`",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:fit-content(60px) fit-content(60px);justify-content:start"><div t=a style="">AAAAA</div><div t=b style="">BBB</div><div t=c style="grid-column:span 2">CCCCCCCCCCCCCCCCCC</div></div>
            ,
            .browser = "g=0,0,400,20 | a=0,0,100,10 | b=100,0,80,10 | c=0,10,180,10",
        },
        .{
            .what = "... over one and `max-content`",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:fit-content(60px) max-content;justify-content:start"><div t=a style="">AAAAA</div><div t=b style="">BBB</div><div t=c style="grid-column:span 2">CCCCCCCCCCCCCCCCCC</div></div>
            ,
            .browser = "g=0,0,400,20 | a=0,0,100,10 | b=100,0,80,10 | c=0,10,180,10",
        },
        .{
            .what = "... but not one that has a largest size",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:fit-content(60px) minmax(auto,50px);justify-content:start"><div t=a style="">AAAAA</div><div t=b style="">BBB</div><div t=c style="grid-column:span 2">CCCCCCCCCCCCCCCCCC</div></div>
            ,
            .browser = "g=0,0,400,20 | a=0,0,130,10 | b=130,0,50,10 | c=0,10,180,10",
        },
        .{
            .what = "what may wrap is not wider than the `fit-content()`",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:fit-content(60px) auto;float:left"><div t=a style="">A</div><div t=b style="">B</div><div t=c style="grid-column:span 2">CCC CC CCCC CC</div></div>
            ,
            .browser = "g=0,0,140,20 | a=0,0,60,10 | b=60,0,80,10 | c=0,10,140,10",
        },
        .{
            .what = "... two of them",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:fit-content(60px) fit-content(40px);justify-content:start"><div t=a style="">A</div><div t=b style="">B</div><div t=c style="grid-column:span 2">CCC CC CCCC CC CCC</div></div>
            ,
            .browser = "g=0,0,400,40 | a=0,0,60,10 | b=60,0,40,10 | c=0,10,100,30",
        },
    });
}

test "a grid that is as wide as its contents: a percentage in it counts for nothing, and an item that may be pressed for no more than it may be (CSS Grid 2 5.2, 12.5)" {
    try test_page.expectBrowser(&.{
        .{
            .what = "as narrow as its contents may be: an item that scrolls counts for nothing",
            .page =
            \\<div t=g style="display:grid;width:min-content"><div t=a style="overflow:auto">AAA BB</div></div>
            ,
            .browser = "g=0,0,0,20 | a=0,0,0,20",
        },
        .{
            .what = "... nor does one with `min-width: 0`",
            .page =
            \\<div t=g style="display:grid;width:min-content"><div t=a style="min-width:0">AAA BB</div></div>
            ,
            .browser = "g=0,0,0,20 | a=0,0,0,20",
        },
        .{
            .what = "as wide as its contents may be, one that scrolls counts",
            .page =
            \\<div t=g style="display:grid;width:max-content"><div t=a style="overflow:auto">AAA BB</div></div>
            ,
            .browser = "g=0,0,60,10 | a=0,0,60,10",
        },
        .{
            .what = "... in little room",
            .page =
            \\<div style="width:10px"><div t=g style="display:grid;float:left"><div t=a style="overflow:auto">AAA BB</div></div></div>
            ,
            .browser = "g=0,0,10,20 | a=0,0,10,20",
        },
        .{
            .what = "`fr` columns with an item over both",
            .page =
            \\<div t=g style="display:grid;width:min-content;grid-template-columns:1fr 1fr"><div t=a style="grid-column:span 2">AAA BB</div></div>
            ,
            .browser = "g=0,0,0,20 | a=0,0,0,20",
        },
        .{
            .what = "... and one of a factor below 1 beside a column of a size",
            .page =
            \\<div t=g style="display:grid;width:max-content;grid-template-columns:20px .5fr auto .5fr"><div t=a style="grid-column:span 2">AAA BB</div></div>
            ,
            .browser = "g=0,0,60,20 | a=0,0,40,20",
        },
        .{
            .what = "... `1fr`",
            .page =
            \\<div t=g style="display:grid;width:max-content;grid-template-columns:20px 1fr auto"><div t=a style="grid-column:span 2">AAA BB</div></div>
            ,
            .browser = "g=0,0,60,10 | a=0,0,60,10",
        },
        .{
            .what = "no wider than the largest size of the column",
            .page =
            \\<div t=g style="display:grid;width:min-content;grid-template-columns:minmax(auto,20px)"><div t=a style="">AAA BB</div></div>
            ,
            .browser = "g=0,0,20,20 | a=0,0,20,20",
        },
        .{
            .what = "`min-content` asks one that scrolls too",
            .page =
            \\<div t=g style="display:grid;width:min-content;grid-template-columns:min-content"><div t=a style="overflow:hidden">AAA BB</div></div>
            ,
            .browser = "g=0,0,30,20 | a=0,0,30,20",
        },
        .{
            .what = "a gap in percent in a grid as wide as its contents",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:auto auto;gap:10%;float:left"><div t=a>AAA</div><div t=b>BB</div></div>
            ,
            .browser = "g=0,0,50,10 | a=0,0,30,10 | b=35,0,20,10",
        },
        .{
            .what = "`fit-content` as a width",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:auto;width:10px;justify-content:start"><div t=a style="width:fit-content;overflow:hidden">AA AA</div></div>
            ,
            .browser = "g=0,0,10,20 | a=0,0,20,20",
        },
        .{
            .what = "`min-content` as a width",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:auto;width:10px;justify-content:start"><div t=a style="width:min-content;overflow:hidden">AA AA</div></div>
            ,
            .browser = "g=0,0,10,20 | a=0,0,20,20",
        },
    });
}

test "the rows fill a height, or make one: a percentage of that, an `fr` and a stretched row are sized once it is known (CSS Grid 2 7.2.1, 12.6 to 12.8)" {
    try test_page.expectBrowser(&.{
        .{
            .what = "a row of a size and an `fr` in a height",
            .page =
            \\<div t=g style="display:grid;grid-template-rows:20px 1fr;height:100px"><div t=a>A</div><div t=b>B</div></div>
            ,
            .browser = "g=0,0,400,100 | a=0,0,400,20 | b=0,20,400,80",
        },
        .{
            .what = "`auto` rows fill a height",
            .page =
            \\<div t=g style="display:grid;grid-template-rows:auto auto;height:100px"><div t=a>A</div><div t=b>B<br>B</div></div>
            ,
            .browser = "g=0,0,400,100 | a=0,0,400,45 | b=0,45,400,55",
        },
        .{
            .what = "... those that nobody named too",
            .page =
            \\<div t=g style="display:grid;height:100px"><div t=a>A</div><div t=b>B<br>B</div></div>
            ,
            .browser = "g=0,0,400,100 | a=0,0,400,45 | b=0,45,400,55",
        },
        .{
            .what = "`fr` rows without a height are as high as the highest needs",
            .page =
            \\<div t=g style="display:grid;grid-template-rows:1fr 1fr"><div t=a>A</div><div t=b>B<br>B</div></div>
            ,
            .browser = "g=0,0,400,40 | a=0,0,400,20 | b=0,20,400,20",
        },
        .{
            .what = "... and fill a least one",
            .page =
            \\<div t=g style="display:grid;grid-template-rows:1fr 2fr;min-height:90px"><div t=a>A</div><div t=b>B<br>B</div></div>
            ,
            .browser = "g=0,0,400,90 | a=0,0,400,30 | b=0,30,400,60",
        },
        .{
            .what = "percentages of a height that they make",
            .page =
            \\<div t=g style="display:grid;grid-template-rows:50% 50%"><div t=a>A</div><div t=b>B<br>B</div></div>
            ,
            .browser = "g=0,0,400,30 | a=0,0,400,15 | b=0,15,400,15",
        },
        .{
            .what = "... with an `fr`",
            .page =
            \\<div t=g style="display:grid;grid-template-rows:30% 1fr"><div t=a>A</div><div t=b>B<br>B</div></div>
            ,
            .browser = "g=0,0,400,30 | a=0,0,400,9 | b=0,9,400,21",
        },
        .{
            .what = "a gap in percent of a height that the rows make",
            .page =
            \\<div t=g style="display:grid;row-gap:10%"><div t=a>A</div><div t=b>B<br>B</div></div>
            ,
            .browser = "g=0,0,400,30 | a=0,0,400,10 | b=0,13,400,20",
        },
        .{
            .what = "... and of one that is there",
            .page =
            \\<div t=g style="display:grid;row-gap:10%;height:100px"><div t=a>A</div><div t=b>B<br>B</div></div>
            ,
            .browser = "g=0,0,400,100 | a=0,0,400,40 | b=0,50,400,50",
        },
        .{
            .what = "`auto` rows fill a least height",
            .page =
            \\<div t=g style="display:grid;min-height:90px"><div t=a>A</div><div t=b>B<br>B</div></div>
            ,
            .browser = "g=0,0,400,90 | a=0,0,400,40 | b=0,40,400,50",
        },
        .{
            .what = "a largest height that is less than the rows",
            .page =
            \\<div t=g style="display:grid;max-height:20px"><div t=a>A</div><div t=b>B<br>B</div></div>
            ,
            .browser = "g=0,0,400,20 | a=0,0,400,10 | b=0,10,400,20",
        },
        .{
            .what = "... with an `fr` that may be nothing",
            .page =
            \\<div t=g style="display:grid;grid-template-rows:minmax(0,1fr) auto;max-height:25px"><div t=a>A<br>A</div><div t=b>B</div></div>
            ,
            .browser = "g=0,0,400,25 | a=0,0,400,15 | b=0,15,400,10",
        },
        .{
            .what = "the implicit rows take turns with their sizes",
            .page =
            \\<div t=g style="display:grid;grid-auto-rows:20px 30px"><div t=a>A</div><div t=b>B</div><div t=c>C</div></div>
            ,
            .browser = "g=0,0,400,70 | a=0,0,400,20 | b=0,20,400,30 | c=0,50,400,20",
        },
        .{
            .what = "implicit rows of an `fr`",
            .page =
            \\<div t=g style="display:grid;grid-auto-rows:1fr"><div t=a>A</div><div t=b>B<br>B</div><div t=c>C</div></div>
            ,
            .browser = "g=0,0,400,60 | a=0,0,400,20 | b=0,20,400,20 | c=0,40,400,20",
        },
        .{
            .what = "an item over two rows that needs no more",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:50px 50px"><div t=a style="grid-row:span 2">A</div><div t=b>B</div><div t=c>C<br>C</div></div>
            ,
            .browser = "g=0,0,400,30 | a=0,0,50,30 | b=50,0,50,10 | c=50,10,50,20",
        },
        .{
            .what = "... and one that does",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:50px 50px"><div t=a style="grid-row:span 2;height:60px">A</div><div t=b>B</div><div t=c>C<br>C</div></div>
            ,
            .browser = "g=0,0,400,60 | a=0,0,50,60 | b=50,0,50,25 | c=50,25,50,35",
        },
        .{
            .what = "`auto-fill` of rows, items down the columns",
            .page =
            \\<div t=g style="display:grid;grid-template-rows:repeat(auto-fill,20px);height:70px;grid-auto-flow:column"><div t=a>A</div><div t=b>B</div><div t=c>C</div><div t=d>D</div></div>
            ,
            .browser = "g=0,0,400,70 | a=0,0,200,20 | b=0,20,200,20 | c=0,40,200,20 | d=200,0,200,20",
        },
        .{
            .what = "... up to a largest height",
            .page =
            \\<div t=g style="display:grid;grid-template-rows:repeat(auto-fill,20px);max-height:70px;grid-auto-flow:column"><div t=a>A</div><div t=b>B</div><div t=c>C</div><div t=d>D</div></div>
            ,
            .browser = "g=0,0,400,60 | a=0,0,200,20 | b=0,20,200,20 | c=0,40,200,20 | d=200,0,200,20",
        },
        .{
            .what = "... or down to a least one",
            .page =
            \\<div t=g style="display:grid;grid-template-rows:repeat(auto-fill,20px);min-height:70px;grid-auto-flow:column"><div t=a>A</div><div t=b>B</div><div t=c>C</div><div t=d>D</div><div t=e>E</div></div>
            ,
            .browser = "g=0,0,400,80 | a=0,0,200,20 | b=0,20,200,20 | c=0,40,200,20 | d=0,60,200,20 | e=200,0,200,20",
        },
        .{
            .what = "a half of an `fr` and an `auto` row",
            .page =
            \\<div t=g style="display:grid;grid-template-rows:.5fr auto"><div t=a style="">A</div><div t=b style="height:30px;grid-row:1;grid-column:2">A</div><div t=c style="">A</div></div>
            ,
            .browser = "g=0,0,400,40 | a=0,0,200,30 | b=200,0,200,30 | c=0,30,200,10",
        },
        .{
            .what = "... with gaps",
            .page =
            \\<div t=g style="display:grid;grid-template-rows:max-content .5fr 100px .5fr 100px min-content;gap:3px 0"><div t=a style="height:40px">A</div><div t=b style="height:25px">A</div><div t=c style="height:14px;grid-row:6">A</div></div>
            ,
            .browser = "g=0,0,400,306.5 | a=0,0,400,40 | b=0,43,400,25 | c=0,286.25,400,14",
        },
        .{
            .what = "... and an item over two that scrolls",
            .page =
            \\<div t=g style="display:grid;grid-template-rows:max-content .5fr 100px .5fr 100px min-content;gap:3px 0"><div t=a style="height:40px">A</div><div t=b style="height:25px">A</div><div t=c style="height:14px;grid-row:6">A</div><div t=d style="grid-row:1 / span 2;overflow:auto;height:4px"></div></div>
            ,
            .browser = "g=0,0,400,266.5 | a=0,12.25,400,40 | b=0,115.25,400,25 | c=0,246.25,400,14 | d=0,0,400,4",
        },
        .{
            .what = "two halves",
            .page =
            \\<div t=g style="display:grid;grid-template-rows:.5fr .5fr"><div t=a style="height:40px">A</div><div t=b style="height:10px">A</div></div>
            ,
            .browser = "g=0,0,400,60 | a=0,0,400,40 | b=0,40,400,10",
        },
        .{
            .what = "2 and a half",
            .page =
            \\<div t=g style="display:grid;grid-template-rows:2fr .5fr"><div t=a style="height:40px">A</div><div t=b style="height:10px">A</div></div>
            ,
            .browser = "g=0,0,400,50 | a=0,0,400,40 | b=0,40,400,10",
        },
        .{
            .what = "an `auto` row before a half",
            .page =
            \\<div t=g style="display:grid;grid-template-rows:auto .5fr"><div t=a style="height:40px">A</div><div t=b style="height:10px">A</div></div>
            ,
            .browser = "g=0,0,400,50 | a=0,0,400,40 | b=0,40,400,10",
        },
        .{
            .what = "rows that a largest height cuts stay as they are",
            .page =
            \\<div t=g style="display:grid;grid-template-rows:minmax(auto,100px) auto;max-height:80px;align-content:start"><div t=a style="">A</div><div t=b style="">B</div></div>
            ,
            .browser = "g=0,0,400,80 | a=0,0,400,100 | b=0,100,400,10",
        },
        .{
            .what = "a row that has room to grow, in a least height",
            .page =
            \\<div t=g style="display:grid;grid-template-rows:minmax(20px,100px) auto;min-height:80px;align-content:start"><div t=a style="">A</div><div t=b style="">B</div></div>
            ,
            .browser = "g=0,0,400,110 | a=0,0,400,100 | b=0,100,400,10",
        },
        .{
            .what = "a box that scrolls is not cut by it",
            .page =
            \\<div t=g style="display:grid;max-height:20px"><div t=a style="overflow:hidden">A<br>A<br>A</div><div t=b style="">B</div></div>
            ,
            .browser = "g=0,0,400,20 | a=0,0,400,30 | b=0,30,400,10",
        },
        .{
            .what = "... but is by a height",
            .page =
            \\<div t=g style="display:grid;height:20px"><div t=a style="overflow:hidden">A<br>A<br>A</div><div t=b style="">B</div></div>
            ,
            .browser = "g=0,0,400,20 | a=0,0,400,10 | b=0,10,400,10",
        },
        .{
            .what = "`fr` rows are cut by it",
            .page =
            \\<div t=g style="display:grid;grid-template-rows:minmax(0,1fr) minmax(0,2fr);max-height:21px"><div t=a style="overflow:hidden">A<br>A<br>A</div><div t=b style="">B</div></div>
            ,
            .browser = "g=0,0,400,21 | a=0,0,400,7 | b=0,7,400,14",
        },
        .{
            .what = "... and fill a least height",
            .page =
            \\<div t=g style="display:grid;grid-template-rows:minmax(0,1fr) 10px;min-height:50px"><div t=a style="">A</div><div t=b style="">B</div></div>
            ,
            .browser = "g=0,0,400,50 | a=0,0,400,40 | b=0,40,400,10",
        },
        .{
            .what = "an `fr` and a gap in percent in a least height",
            .page =
            \\<div t=g style="display:grid;row-gap:10%;grid-template-rows:auto 1fr;min-height:100px"><div t=a style="">A<br>A<br>A</div><div t=b style="">B</div></div>
            ,
            .browser = "g=0,0,400,100 | a=0,0,400,30 | b=0,40,400,60",
        },
        .{
            .what = "`stretch` stretches nothing that is cut",
            .page =
            \\<div t=g style="display:grid;grid-template-rows:auto auto;max-height:30px;align-content:stretch"><div t=a style="min-height:0">A<br>A<br>A</div><div t=b style="">B</div></div>
            ,
            .browser = "g=0,0,400,30 | a=0,0,400,30 | b=0,30,400,10",
        },
        .{
            .what = "a least height in percent, in a height",
            .page =
            \\<div t=g style="display:grid;height:25px"><div t=a style="min-height:25%">A<br>A<br>A</div><div t=b style="">B</div></div>
            ,
            .browser = "g=0,0,400,25 | a=0,0,400,15 | b=0,15,400,10",
        },
        .{
            .what = "a largest one",
            .page =
            \\<div t=g style="display:grid;height:25px"><div t=a style="max-height:50%">A<br>A<br>A</div><div t=b style="">B</div></div>
            ,
            .browser = "g=0,0,400,25 | a=0,0,400,15 | b=0,30,400,10",
        },
        .{
            .what = "a height in percent",
            .page =
            \\<div t=g style="display:grid;height:25px"><div t=a style="height:50%">A<br>A<br>A</div><div t=b style="">B</div></div>
            ,
            .browser = "g=0,0,400,25 | a=0,0,400,15 | b=0,30,400,10",
        },
        .{
            .what = "... of a box that scrolls",
            .page =
            \\<div t=g style="display:grid;height:25px"><div t=a style="height:50%;overflow:hidden">A<br>A<br>A</div><div t=b style="">B</div></div>
            ,
            .browser = "g=0,0,400,25 | a=0,0,400,7.5 | b=0,15,400,10",
        },
        .{
            .what = "a least height in percent of a row that it makes",
            .page =
            \\<div t=g style="display:grid;"><div t=a style="min-height:50%">A<br>A<br>A</div><div t=b style="">B</div></div>
            ,
            .browser = "g=0,0,400,40 | a=0,0,400,30 | b=0,30,400,10",
        },
        .{
            .what = "rows at the start of a height",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:repeat(2,50px);height:100px;align-content:start"><div t=a>A</div><div t=b>B</div><div t=c>C</div></div>
            ,
            .browser = "g=0,0,400,100 | a=0,0,50,10 | b=50,0,50,10 | c=0,10,50,10",
        },
        .{
            .what = "a page with a head and a foot",
            .page =
            \\<div t=g style="display:grid;grid-template-rows:auto 1fr auto;height:200px"><div t=a>A</div><div t=b>B</div><div t=c>C</div></div>
            ,
            .browser = "g=0,0,400,200 | a=0,0,400,10 | b=0,10,400,180 | c=0,190,400,10",
        },
        .{
            .what = "... in a least height",
            .page =
            \\<div t=g style="display:grid;grid-template-rows:auto 1fr auto;min-height:200px"><div t=a>A</div><div t=b>B</div><div t=c>C</div></div>
            ,
            .browser = "g=0,0,400,200 | a=0,0,400,10 | b=0,10,400,180 | c=0,190,400,10",
        },
        .{
            .what = "a grid that scrolls",
            .page =
            \\<div t=g style="display:grid;overflow:auto;width:100px;height:50px;grid-template-columns:80px 80px;grid-auto-rows:40px;padding:5px"><div t=a>A</div><div t=b>B</div><div t=c>C</div></div>
            ,
            .browser = "g=0,0,110,60 | a=5,5,80,40 | b=85,5,80,40 | c=5,45,80,40",
        },
        .{
            .what = "`fit-content` as a height",
            .page =
            \\<div t=g style="display:grid;grid-template-rows:auto;height:10px;align-content:start"><div t=a style="height:fit-content;min-height:15px">A<br>A</div></div>
            ,
            .browser = "g=0,0,400,10 | a=0,0,400,20",
        },
    });
}

test "an item goes where its lines say, or to the next place that is free (CSS Grid 2 8.3, 8.5)" {
    try test_page.expectBrowser(&.{
        .{
            .what = "what has no place goes on after what has one",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:repeat(4,20px)"><div t=a style="grid-column:2">A</div><div t=b>B</div><div t=c>C</div><div t=d>D</div><div t=e>E</div></div>
            ,
            .browser = "g=0,0,400,20 | a=20,0,20,10 | b=40,0,20,10 | c=60,0,20,10 | d=0,10,20,10 | e=20,10,20,10",
        },
        .{
            .what = "... in the next row where its column is before that",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:repeat(4,20px)"><div t=a style="grid-column:3">A</div><div t=b style="grid-column:1">B</div><div t=c>C</div><div t=d style="grid-column:2">D</div></div>
            ,
            .browser = "g=0,0,400,30 | a=40,0,20,10 | b=0,10,20,10 | c=20,10,20,10 | d=20,20,20,10",
        },
        .{
            .what = "`dense` goes back to the holes",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:repeat(4,20px);grid-auto-flow:dense"><div t=a style="grid-column:3">A</div><div t=b style="grid-column:1">B</div><div t=c>C</div><div t=d style="grid-column:2">D</div><div t=e>E</div></div>
            ,
            .browser = "g=0,0,400,20 | a=40,0,20,10 | b=0,0,20,10 | c=20,0,20,10 | d=20,10,20,10 | e=60,0,20,10",
        },
        .{
            .what = "an item that does not fit goes to the next row",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:repeat(4,20px)"><div t=a style="grid-column:span 3">A</div><div t=b style="grid-column:span 2">B</div><div t=c>C</div><div t=d>D</div></div>
            ,
            .browser = "g=0,0,400,20 | a=0,0,60,10 | b=0,10,40,10 | c=40,10,20,10 | d=60,10,20,10",
        },
        .{
            .what = "... and `dense` fills the hole behind it",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:repeat(4,20px);grid-auto-flow:row dense"><div t=a style="grid-column:span 3">A</div><div t=b style="grid-column:span 2">B</div><div t=c>C</div><div t=d>D</div></div>
            ,
            .browser = "g=0,0,400,20 | a=0,0,60,10 | b=0,10,40,10 | c=60,0,20,10 | d=40,10,20,10",
        },
        .{
            .what = "items that say their row come first",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:repeat(4,20px)"><div t=a style="grid-row:2">A</div><div t=b style="grid-row:2">B</div><div t=c>C</div><div t=d style="grid-row:1">D</div></div>
            ,
            .browser = "g=0,0,400,20 | a=0,10,20,10 | b=20,10,20,10 | c=20,0,20,10 | d=0,0,20,10",
        },
        .{
            .what = "more of them than there are columns",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:repeat(2,20px);grid-auto-columns:10px"><div t=a style="grid-row:1">A</div><div t=b style="grid-row:1">B</div><div t=c style="grid-row:1">C</div><div t=d>D</div><div t=e>E</div></div>
            ,
            .browser = "g=0,0,400,20 | a=0,0,20,10 | b=20,0,20,10 | c=40,0,10,10 | d=0,10,20,10 | e=20,10,20,10",
        },
        .{
            .what = "a column before the first one",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:repeat(3,20px);grid-auto-columns:10px"><div t=a style="grid-column:-6">A</div><div t=b style="grid-row:1">B</div><div t=c>C</div><div t=d>D</div></div>
            ,
            .browser = "g=0,0,400,20 | a=0,10,10,10 | b=0,0,10,10 | c=10,10,10,10 | d=20,10,20,10",
        },
        .{
            .what = "items down the columns",
            .page =
            \\<div t=g style="display:grid;grid-template-rows:repeat(2,20px);grid-auto-flow:column;grid-auto-columns:30px"><div t=a>A</div><div t=b>B</div><div t=c>C</div><div t=d style="grid-row:span 2">D</div><div t=e>E</div></div>
            ,
            .browser = "g=0,0,400,40 | a=0,0,30,20 | b=0,20,30,20 | c=30,0,30,20 | d=60,0,30,40 | e=90,0,30,20",
        },
        .{
            .what = "an item over two rows is passed by",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:repeat(3,20px)"><div t=a style="grid-row:span 2">A</div><div t=b>B</div><div t=c>C</div><div t=d>D</div><div t=e>E</div></div>
            ,
            .browser = "g=0,0,400,20 | a=0,0,20,20 | b=20,0,20,10 | c=40,0,20,10 | d=20,10,20,10 | e=40,10,20,10",
        },
        .{
            .what = "lines counted from the end, spans, and lines the wrong way round",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:repeat(3,20px)"><div t=a style="grid-column:2 / span 2;grid-row:1">A</div><div t=b style="grid-column:span 2 / -1">B</div><div t=c style="grid-column:3 / 1">C</div><div t=d style="grid-column:2 / 2">D</div></div>
            ,
            .browser = "g=0,0,400,40 | a=20,0,40,10 | b=20,10,40,10 | c=0,20,40,10 | d=20,30,20,10",
        },
        .{
            .what = "columns behind the last one",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:repeat(3,20px);grid-auto-columns:10px"><div t=a style="grid-column:5 / 7">A</div><div t=b>B</div><div t=c>C</div><div t=d>D</div></div>
            ,
            .browser = "g=0,0,400,20 | a=70,0,20,10 | b=0,10,20,10 | c=20,10,20,10 | d=40,10,20,10",
        },
        .{
            .what = "an item over more columns than there are",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:repeat(3,20px);grid-auto-columns:10px"><div t=a style="grid-column:span 5">A</div><div t=b>B</div></div>
            ,
            .browser = "g=0,0,400,20 | a=0,0,80,10 | b=0,10,20,10",
        },
        .{
            .what = "`order`",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:repeat(3,20px)"><div t=a style="order:2">A</div><div t=b style="order:1">B</div><div t=c>C</div><div t=d style="order:-1">D</div></div>
            ,
            .browser = "g=0,0,400,20 | a=0,10,20,10 | b=40,0,20,10 | c=20,0,20,10 | d=0,0,20,10",
        },
    });
}

test "lines are called by name, by the name of an area and by the names that a repeat() gives (CSS Grid 2 7.3, 8.1, 8.3)" {
    try test_page.expectBrowser(&.{
        .{
            .what = "lines by name",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:[a] 10px [b] 20px [c] 30px [d]"><div t=a style="grid-column:b">A</div><div t=b style="grid-column:c / d">B</div><div t=c style="grid-column:a / c">C</div></div>
            ,
            .browser = "g=0,0,400,20 | a=10,0,20,10 | b=30,0,30,10 | c=0,10,30,10",
        },
        .{
            .what = "... by name and number, and spans to a name",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:repeat(3,[x] 10px [y] 20px)"><div t=a style="grid-column:x 2">A</div><div t=b style="grid-column:y -1">B</div><div t=c style="grid-column:x / y 3">C</div><div t=d style="grid-column:x 2 / span x">D</div><div t=e style="grid-column:span y / 5">E</div></div>
            ,
            .browser = "g=0,0,400,40 | a=30,0,10,10 | b=70,0,20,10 | c=0,10,70,10 | d=30,20,30,10 | e=40,30,20,10",
        },
        .{
            .what = "... past the last one that has it",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:repeat(3,[x] 10px [y] 20px);grid-auto-columns:5px"><div t=a style="grid-column:x 5">A</div><div t=b style="grid-column:y -5">B</div><div t=c style="grid-column:1 / span y 5">C</div><div t=d style="grid-column:span x 3 / 2">D</div></div>
            ,
            .browser = "g=0,0,400,30 | a=110,0,5,10 | b=0,10,5,10 | c=10,10,100,10 | d=0,20,20,10",
        },
        .{
            .what = "areas",
            .page =
            \\<div t=g style="display:grid;grid-template-areas:'h h h' 'n m m' 'f f f';grid-template-columns:20px 30px 40px"><div t=a style="grid-area:h">H</div><div t=b style="grid-area:n">N</div><div t=c style="grid-area:m">M</div><div t=d style="grid-area:f">F</div></div>
            ,
            .browser = "g=0,0,400,30 | a=0,0,90,10 | b=0,10,20,10 | c=20,10,70,10 | d=0,20,90,10",
        },
        .{
            .what = "the lines of an area, and an area that nothing is in",
            .page =
            \\<div t=g style="display:grid;grid-template-areas:'a . b' 'a . b';grid-template-columns:20px 30px 40px;grid-auto-rows:15px"><div t=a style="grid-area:a">H</div><div t=b style="grid-column:a-end / b-start">N</div><div t=c style="grid-area:b">M</div><div t=d style="grid-row:b">F</div><div t=e style="grid-column:b-start">E</div></div>
            ,
            .browser = "g=0,0,400,45 | a=0,0,20,30 | b=20,30,30,15 | c=50,0,40,30 | d=20,0,30,30 | e=50,30,40,15",
        },
        .{
            .what = "`foo` is `foo-start` first",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:[foo-start] 10px [foo] 20px [foo-end] 30px"><div t=a style="grid-column:foo">A</div><div t=b style="grid-column:foo / foo-end">B</div><div t=c style="grid-column-end:foo">C</div></div>
            ,
            .browser = "g=0,0,400,30 | a=0,0,30,10 | b=0,10,30,10 | c=10,20,20,10",
        },
        .{
            .what = "names in `auto-fill`",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:repeat(auto-fill,[c] 50px [d]) [e]"><div t=a style="grid-column:c 3">A</div><div t=b style="grid-column:d -1">B</div><div t=c style="grid-column:c / e">C</div></div>
            ,
            .browser = "g=0,0,400,20 | a=100,0,50,10 | b=400,0,10,10 | c=0,10,400,10",
        },
        .{
            .what = "names that no line has",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:repeat(3,20px)"><div t=a style="grid-column:nope">A</div><div t=b style="grid-column:nope 2">B</div><div t=c style="grid-column:span nope">C</div><div t=d style="grid-column:2 / span nope">D</div></div>
            ,
            .browser = "g=0,0,400,20 | a=166.66,0,116.67,10 | b=283.33,0,116.67,10 | c=0,10,20,10 | d=20,10,146.66,10",
        },
        .{
            .what = "an area makes a column that the template does not have",
            .page =
            \\<div t=g style="display:grid;grid-template-areas:'a b';grid-template-columns:30px"><div t=a style="grid-area:a">A</div><div t=b style="grid-area:b">B</div></div>
            ,
            .browser = "g=0,0,400,10 | a=0,0,30,10 | b=30,0,370,10",
        },
        .{
            .what = "areas and no template",
            .page =
            \\<div t=g style="display:grid;grid-template-areas:'a b' 'c c'"><div t=a style="grid-area:a">AAA</div><div t=b style="grid-area:b">B</div><div t=c style="grid-area:c">C</div></div>
            ,
            .browser = "g=0,0,400,20 | a=0,0,210,10 | b=210,0,190,10 | c=0,10,400,10",
        },
    });
}

test "the tracks are aligned in the box, and an item in its area (CSS Grid 2 11, CSS Align 3)" {
    try test_page.expectBrowser(&.{
        .{
            .what = "centred in its area",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:100px 100px;grid-template-rows:50px;justify-items:center;align-items:center"><div t=a>AA</div><div t=b>B</div></div>
            ,
            .browser = "g=0,0,400,50 | a=40,20,20,10 | b=145,20,10,10",
        },
        .{
            .what = "at the end, and one that says otherwise",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:100px 100px;grid-template-rows:50px;justify-items:end;align-items:end"><div t=a>AA</div><div t=b style="justify-self:start;align-self:start">B</div></div>
            ,
            .browser = "g=0,0,400,50 | a=80,40,20,10 | b=100,0,10,10",
        },
        .{
            .what = "automatic margins",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:100px 100px;grid-template-rows:50px"><div t=a style="margin:auto">AA</div><div t=b style="margin-left:auto;margin-top:auto">B</div></div>
            ,
            .browser = "g=0,0,400,50 | a=40,20,20,10 | b=190,40,10,10",
        },
        .{
            .what = "the grid centred",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:50px 50px;grid-template-rows:20px 20px;justify-content:center;align-content:center;height:100px"><div t=a>A</div><div t=b>B</div><div t=c>C</div><div t=d>D</div></div>
            ,
            .browser = "g=0,0,400,100 | a=150,30,50,20 | b=200,30,50,20 | c=150,50,50,20 | d=200,50,50,20",
        },
        .{
            .what = "`space-between` and `space-around`, and an item over the space",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:50px 50px;grid-template-rows:20px 20px;justify-content:space-between;align-content:space-around;height:100px"><div t=a>A</div><div t=b>B</div><div t=c style="grid-column:span 2">C</div></div>
            ,
            .browser = "g=0,0,400,100 | a=0,15,50,20 | b=350,15,50,20 | c=0,65,400,20",
        },
        .{
            .what = "`space-evenly` and the end, with gaps",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:50px 50px;grid-template-rows:20px 20px;justify-content:space-evenly;align-content:end;height:100px;gap:10px"><div t=a>A</div><div t=b>B</div><div t=c>C</div><div t=d>D</div></div>
            ,
            .browser = "g=0,0,400,100 | a=96.66,50,50,20 | b=253.31,50,50,20 | c=96.66,80,50,20 | d=253.31,80,50,20",
        },
        .{
            .what = "a grid that is wider than its box, centred",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:300px 300px;justify-content:center"><div t=a>A</div><div t=b>B</div></div>
            ,
            .browser = "g=0,0,400,10 | a=-100,0,300,10 | b=200,0,300,10",
        },
        .{
            .what = "... safely",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:300px 300px;justify-content:safe center"><div t=a>A</div><div t=b>B</div></div>
            ,
            .browser = "g=0,0,400,10 | a=0,0,300,10 | b=300,0,300,10",
        },
        .{
            .what = "... with `space-around`",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:300px 300px;justify-content:space-around"><div t=a>A</div><div t=b>B</div></div>
            ,
            .browser = "g=0,0,400,10 | a=0,0,300,10 | b=300,0,300,10",
        },
        .{
            .what = "an item that is larger than its area, centred",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:50px;grid-template-rows:20px;justify-items:center;align-items:center"><div t=a style="width:80px;height:40px">A</div></div>
            ,
            .browser = "g=0,0,400,20 | a=-15,-10,80,40",
        },
        .{
            .what = "... safely",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:50px;grid-template-rows:20px;justify-items:safe center;align-items:safe end"><div t=a style="width:80px;height:40px">A</div></div>
            ,
            .browser = "g=0,0,400,20 | a=0,0,80,40",
        },
        .{
            .what = "items on one baseline",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:100px 100px;align-items:baseline"><div t=a style="padding-top:20px">A</div><div t=b>B</div></div>
            ,
            .browser = "g=0,0,400,30 | a=0,0,100,30 | b=100,20,100,10",
        },
        .{
            .what = "... on their last ones",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:100px 100px;align-items:last baseline"><div t=a>A<br>A</div><div t=b>B</div></div>
            ,
            .browser = "g=0,0,400,20 | a=0,0,100,20 | b=100,10,100,10",
        },
        .{
            .what = "... with a margin, and one that stands at the end",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:100px 100px 100px;align-items:baseline"><div t=a style="font-size:20px">A</div><div t=b style="margin-top:5px">B</div><div t=c style="align-self:end;height:50px">C</div></div>
            ,
            .browser = "g=0,0,400,50 | a=0,0,100,20 | b=100,8,100,10 | c=200,0,100,50",
        },
        .{
            .what = "`justify-content: start` leaves `auto` columns as they are",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:auto auto;justify-content:start"><div t=a>AA</div><div t=b>B</div></div>
            ,
            .browser = "g=0,0,400,10 | a=0,0,20,10 | b=20,0,10,10",
        },
        .{
            .what = "`stretch` makes them larger",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:auto 50px auto;justify-content:stretch"><div t=a>AA</div><div t=b>B</div><div t=c>CCCC</div></div>
            ,
            .browser = "g=0,0,400,10 | a=0,0,165,10 | b=165,0,50,10 | c=215,0,185,10",
        },
        .{
            .what = "an item that is not stretched, one of `fit-content`, a largest and a least width",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:100px"><div t=a style="justify-self:start">AA BB</div><div t=b style="width:fit-content">AA BB CC DD EE FF</div><div t=c style="max-width:30px">C</div><div t=d style="min-width:120px">D</div></div>
            ,
            .browser = "g=0,0,400,50 | a=0,0,50,10 | b=0,10,100,20 | c=0,30,30,10 | d=0,40,120,10",
        },
        .{
            .what = "percentages are of the area, margins of its width",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:100px 100px;grid-template-rows:40px"><div t=a style="height:50%;width:50%">A</div><div t=b style="margin:10%;padding:5%">B</div></div>
            ,
            .browser = "g=0,0,400,40 | a=0,0,50,20 | b=110,10,80,20",
        },
    });
}

test "items on one baseline, and the one of the grid itself (CSS Grid 2 11.6, CSS Align 3 9)" {
    try test_page.expectBrowser(&.{
        .{
            .what = "an inline grid stands by its first row",
            .page =
            \\<div style="font-size:10px">X<div t=g style="display:inline-grid;grid-template-columns:20px 20px;padding:5px"><div t=a>A</div><div t=b>B</div><div t=c>C</div></div></div>
            ,
            .browser = "g=10,0,50,30 | a=15,5,20,10 | b=35,5,20,10 | c=15,15,20,10",
        },
        .{
            .what = "... by those that are aligned so in it",
            .page =
            \\<div>X<div t=g style="display:inline-grid;grid-template-columns:20px 20px"><div t=a style="padding-top:10px">A</div><div t=b style="align-self:baseline;padding-top:4px">B</div></div></div>
            ,
            .browser = "g=10,0,40,20 | a=10,0,20,20 | b=30,0,20,14",
        },
        .{
            .what = "... the first one with something in it",
            .page =
            \\<div>X<div t=g style="display:inline-grid;grid-template-columns:20px 20px;grid-template-rows:10px 20px"><div t=a style="grid-row:2">A</div></div></div>
            ,
            .browser = "g=10,0,40,30 | a=10,10,20,20",
        },
        .{
            .what = "a picture there",
            .page =
            \\<div>X<div t=g style="display:inline-grid;grid-template-columns:20px"><canvas t=a width=10 height=30></canvas><div t=b>B</div></div></div>
            ,
            .browser = "g=10,0,20,40 | a=10,0,10,30 | b=10,30,20,10",
        },
        .{
            .what = "the last row for who asks for that",
            .page =
            \\<div style="display:flex;align-items:last baseline"><div style="font-size:20px">X</div><div t=g style="display:grid;grid-template-columns:20px"><div t=a>A</div><div t=b>B</div></div></div>
            ,
            .browser = "g=20,0,20,20 | a=20,0,20,10 | b=20,10,20,10",
        },
        .{
            .what = "a box with no line and a height in percent is by no baseline",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:auto auto;align-items:last baseline;justify-content:start"><div t=a style="width:20px;height:10%"></div><div t=b style="height:50px">A</div></div>
            ,
            .browser = "g=0,0,400,50 | a=0,45,20,5 | b=20,0,10,50",
        },
        .{
            .what = "one with a line is",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:auto auto;align-items:baseline;justify-content:start"><div t=a style="width:20px;height:50%">A</div><div t=b style="padding-top:20px">A</div></div>
            ,
            .browser = "g=0,0,400,30 | a=0,20,20,15 | b=20,0,10,30",
        },
        .{
            .what = "... with a largest height in percent",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:auto auto;align-items:baseline;justify-content:start"><div t=a style="width:20px;max-height:50%">A</div><div t=b style="padding-top:20px">A</div></div>
            ,
            .browser = "g=0,0,400,30 | a=0,20,20,10 | b=20,0,10,30",
        },
        .{
            .what = "... and with a least one",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:auto auto;align-items:baseline;justify-content:start"><div t=a style="width:20px;min-height:50%">A</div><div t=b style="padding-top:20px">A</div></div>
            ,
            .browser = "g=0,0,400,30 | a=0,20,20,15 | b=20,0,10,30",
        },
        .{
            .what = "... in a row of a size",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:auto auto;align-items:baseline;justify-content:start;grid-template-rows:50px"><div t=a style="width:20px;height:50%">A</div><div t=b style="padding-top:20px">A</div></div>
            ,
            .browser = "g=0,0,400,50 | a=0,20,20,25 | b=20,0,10,30",
        },
        .{
            .what = "what is in it has a height in percent",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:auto auto;align-items:baseline;justify-content:start"><div t=a style=""><div t=c style="height:50%">A</div></div><div t=b style="padding-top:20px">A</div></div>
            ,
            .browser = "g=0,0,400,30 | a=0,20,10,10 | c=0,20,10,10 | b=10,0,10,30",
        },
        .{
            .what = "a box with no line stands on its bottom edge",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:auto auto;justify-content:start;align-items:baseline"><div t=a style="width:20px;height:10px"></div><div t=b style="padding-top:20px;padding-bottom:12px">A</div></div>
            ,
            .browser = "g=0,0,400,42 | a=0,18,20,10 | b=20,0,10,42",
        },
        .{
            .what = "... and so does a picture",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:auto auto;justify-content:start;align-items:baseline"><canvas t=a width=20 height=10 style=""></canvas><div t=b style="padding-top:20px;padding-bottom:12px">A</div></div>
            ,
            .browser = "g=0,0,400,42 | a=0,18,20,10 | b=20,0,10,42",
        },
        .{
            .what = "... but not one with a height in percent",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:auto auto;justify-content:start;align-items:baseline"><canvas t=a width=20 height=10 style="height:50%"></canvas><div t=b style="padding-top:20px;padding-bottom:12px">A</div></div>
            ,
            .browser = "g=0,0,400,42 | a=0,0,42,21 | b=42,0,10,42",
        },
        .{
            .what = "by the last line",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:auto auto;justify-content:start;align-items:last baseline"><div t=a style="width:20px;height:10px"></div><div t=b style="padding-top:20px;padding-bottom:12px">A</div></div>
            ,
            .browser = "g=0,0,400,42 | a=0,18,20,10 | b=20,0,10,42",
        },
        .{
            .what = "... in a row of a size",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:auto auto;justify-content:start;align-items:last baseline;grid-template-rows:60px"><div t=a style="width:20px;height:50%"></div><div t=b style="padding-top:20px;padding-bottom:12px">A</div></div>
            ,
            .browser = "g=0,0,400,60 | a=0,16,20,30 | b=20,18,10,42",
        },
    });
}

test "a subgrid has the tracks of the grid that it is in, and what is in it makes them as large as it needs (CSS Grid 2 9)" {
    // (Worked out from the text. Chrome 160, Firefox 162 and Safari 27.3 have subgrids; the reference tests of css/css-grid/subgrid compare them.)
    try test_page.expectBrowser(&.{
        .{
            .what = "the columns of the grid around, inside of its own edges",
            .page =
            \\<div t=g style="display:grid;justify-content:start;grid-template-columns:50px 100px 30px;column-gap:10px"><div t=s style="display:grid;grid-template-columns:subgrid;grid-column:2/4;padding-left:5px;border-right:3px solid"><div t=a style="height:10px"></div><div t=b style="height:10px"></div></div></div>
            ,
            .browser = "g=0,0,400,10 | s=60,0,140,10 | a=65,0,95,10 | b=170,0,27,10",
        },
        .{
            .what = "columns as wide as what is in it needs, with its edges",
            .page =
            \\<div t=g style="display:grid;justify-content:start;grid-template-columns:auto auto auto"><div t=s style="display:grid;grid-template-columns:subgrid;grid-column:1/3;padding-left:5px;margin-right:7px"><div t=a style="width:40px;height:10px"></div><div t=b style="width:70px;height:10px"></div></div><div t=c style="width:20px;height:10px"></div></div>
            ,
            .browser = "g=0,0,400,10 | s=0,0,115,10 | a=5,0,40,10 | b=45,0,70,10 | c=122,0,20,10",
        },
        .{
            .what = "rows of cards beside one another",
            .page =
            \\<div t=g style="display:grid;justify-content:start;grid-template-columns:100px 100px"><div t=s style="display:grid;grid-template-rows:subgrid;grid-row:span 2"><div t=a style="height:20px"></div><div t=b style=""></div></div><div t=u style="display:grid;grid-template-rows:subgrid;grid-row:span 2;padding-top:3px"><div t=c style="height:40px"></div><div t=d style="height:30px"></div></div></div>
            ,
            .browser = "g=0,0,400,73 | s=0,0,100,73 | a=0,0,100,20 | b=0,43,100,30 | u=100,0,100,73 | c=100,3,100,40 | d=100,43,100,30",
        },
        .{
            .what = "a gap of its own is in the middle of the other's",
            .page =
            \\<div t=g style="display:grid;justify-content:start;grid-template-columns:50px 50px;column-gap:20px"><div t=s style="display:grid;grid-template-columns:subgrid;grid-column:span 2;column-gap:10px"><div t=a style="height:10px"></div><div t=b style="height:10px"></div></div></div>
            ,
            .browser = "g=0,0,400,10 | s=0,0,120,10 | a=0,0,55,10 | b=65,0,55,10",
        },
        .{
            .what = "... and what is in it has so much more room",
            .page =
            \\<div t=g style="display:grid;justify-content:start;grid-template-columns:auto auto;column-gap:10px"><div t=s style="display:grid;grid-template-columns:subgrid;grid-column:span 2;column-gap:20px"><div t=a style="height:10px;width:30px"></div><div t=b style="height:10px;width:40px"></div></div></div>
            ,
            .browser = "g=0,0,400,10 | s=0,0,90,10 | a=0,0,30,10 | b=50,0,40,10",
        },
        .{
            .what = "the names of the lines around, and its own",
            .page =
            \\<div t=g style="display:grid;justify-content:start;grid-template-columns:20px [x] 30px [y] 40px [z] 50px"><div t=s style="display:grid;grid-template-columns:subgrid [m] [n];grid-column:2/5"><div t=a style="grid-column:y/z;height:10px"></div><div t=b style="grid-column:n;height:10px"></div><div t=c style="grid-column:m;height:10px;grid-row:1"></div></div></div>
            ,
            .browser = "g=0,0,400,20 | s=20,0,120,20 | a=50,0,40,10 | b=50,10,40,10 | c=20,0,30,10",
        },
        .{
            .what = "no tracks but those: what is placed beyond them is in the last",
            .page =
            \\<div t=g style="display:grid;justify-content:start;grid-template-columns:20px 30px"><div t=s style="display:grid;grid-template-columns:subgrid;grid-column:span 2"><div t=a style="grid-column:5;height:10px"></div><div t=b style="grid-column:1/9;height:10px"></div></div></div>
            ,
            .browser = "g=0,0,400,20 | s=0,0,50,20 | a=20,0,30,10 | b=0,10,50,10",
        },
        .{
            .what = "one in one",
            .page =
            \\<div t=g style="display:grid;justify-content:start;grid-template-columns:auto auto auto"><div t=s style="display:grid;grid-template-columns:subgrid;grid-column:span 3;padding-left:2px"><div t=u style="display:grid;grid-template-columns:subgrid;grid-column:2/4;padding-left:3px"><div t=a style="height:10px;width:30px"></div><div t=b style="height:10px;width:40px"></div></div></div><div t=c style="width:10px;height:10px"></div></div>
            ,
            .browser = "g=0,0,400,20 | s=0,0,83,10 | u=10,0,73,10 | a=13,0,30,10 | b=43,0,40,10 | c=0,10,10,10",
        },
        .{
            .what = "a size of its own is none, nor an alignment",
            .page =
            \\<div t=g style="display:grid;justify-content:start;grid-template-columns:50px 50px"><div t=s style="display:grid;grid-template-columns:subgrid;grid-column:span 2;width:10px;justify-self:end"><div t=a style="height:10px"></div></div></div>
            ,
            .browser = "g=0,0,400,10 | s=0,0,100,10 | a=0,0,50,10",
        },
    });
}

test "a subgrid whose lines cross those of the grid around has its rows along the columns there, or its columns along the rows (CSS Grid 2 9)" {
    // (Chrome 160, and Firefox 162 and Safari 27.3 but where it says so; the reference tests are css/css-grid/subgrid/orthogonal-writing-mode-*.html.)
    try test_page.expectBrowser(&.{
        .{
            .what = "its rows are the columns, and make them as wide as they need",
            .page =
            \\<div t=g style="display:grid;justify-content:start;grid-template-columns:auto auto"><div t=s style="display:grid;writing-mode:vertical-lr;grid-template-rows:subgrid;grid-column:span 2;padding-left:5px;border-right:3px solid"><div t=a style="width:30px;height:10px"></div><div t=b style="width:40px;height:10px"></div></div></div>
            ,
            .browser = "g=0,0,400,10 | s=0,0,78,10 | a=5,0,30,10 | b=35,0,40,10",
        },
        .{
            .what = "the first of its rows is at the right",
            .page =
            \\<div t=g style="display:grid;justify-content:start;grid-template-columns:auto auto"><div t=s style="display:grid;writing-mode:vertical-rl;grid-template-rows:subgrid;grid-column:span 2;padding-left:5px"><div t=a style="width:30px;height:10px"></div><div t=b style="width:40px;height:10px"></div></div></div>
            ,
            .browser = "g=0,0,400,10 | s=0,0,75,10 | a=45,0,30,10 | b=5,0,40,10",
        },
        .{
            .what = "its columns are the rows, and make them as high as they need (Safari 27.3 has the lower one 2 px further down)",
            .page =
            \\<div t=g style="display:grid;justify-content:start;grid-template-columns:100px;row-gap:4px"><div t=s style="display:grid;writing-mode:vertical-lr;grid-template-columns:subgrid;grid-row:span 2;padding-top:5px"><div t=a style="width:10px;height:30px"></div><div t=b style="width:10px;height:40px"></div></div></div>
            ,
            .browser = "g=0,0,400,79 | s=0,0,100,79 | a=0,5,10,30 | b=0,39,10,40",
        },
        .{
            .what = "beside a tall item and a subgrid whose lines go as those around, the rows are as high as each of the three needs",
            .page =
            \\<div t=g style="display:grid;justify-content:start;grid-template-columns:20px 50px 50px"><div t=c style="height:25px"></div><div t=s style="display:grid;writing-mode:vertical-rl;grid-template-columns:subgrid;grid-row:span 2"><div t=a style="width:10px;height:10px"></div><div t=b style="width:10px;height:40px"></div></div><div t=u style="display:grid;grid-template-rows:subgrid;grid-row:span 2"><div t=d style="height:30px"></div><div t=e></div></div></div>
            ,
            .browser = "g=0,0,400,70 | c=0,0,20,25 | s=20,0,50,70 | a=60,0,10,10 | b=60,30,10,40 | u=70,0,50,70 | d=70,0,50,30 | e=70,30,50,40",
        },
        .{
            .what = "the names of the columns are those of its rows",
            .page =
            \\<div t=g style="display:grid;justify-content:start;grid-template-columns:20px [x] 30px [y] 40px [z] 50px"><div t=s style="display:grid;writing-mode:vertical-rl;grid-template-rows:subgrid [m] [n];grid-column:2/5"><div t=a style="grid-row:z/y;height:10px"></div><div t=b style="grid-row:n;height:10px"></div></div></div>
            ,
            .browser = "g=0,0,400,20 | s=20,0,120,20 | a=50,0,40,10 | b=50,10,40,10",
        },
        .{
            .what = "one in one whose lines go across again (Firefox 162 and Safari 27.3 have other gaps there: 103 and 107 px in all)",
            .page =
            \\<div t=g style="display:grid;justify-content:start;grid-template-columns:auto auto auto;column-gap:10px"><div t=s style="display:grid;writing-mode:vertical-lr;grid-template-rows:subgrid;grid-column:span 3;row-gap:4px"><div t=u style="display:grid;writing-mode:horizontal-tb;grid-template-columns:subgrid;grid-row:2/4;padding-left:3px"><div t=a style="height:10px;width:30px"></div><div t=b style="height:10px;width:40px"></div></div></div><div t=c style="width:10px;height:10px"></div></div>
            ,
            .browser = "g=0,0,400,20 | s=0,0,94,10 | u=17,0,77,10 | a=20,0,30,10 | b=54,0,40,10 | c=0,10,10,10",
        },
    });
}

test "the sides in percent of a subgrid with other lines are of nothing while the columns are made as wide as they need, before a change and behind it (CSS Grid 2 9, CSS Sizing 3 5.2.1)" {
    // (Chrome 160, Firefox 162 and Safari 27.3. The column is 40 px long, and `s` 4 less.)
    for ([_][]const u8{ "margin-top", "margin-bottom" }) |side| {
        const html = try std.mem.concat(testing.allocator, u8, &.{
            "<div t=g style=\"display:grid;writing-mode:vertical-rl;grid-template-columns:auto auto;justify-content:start;align-content:start;width:100px;height:200px\">",
            "<div t=s style=\"writing-mode:horizontal-tb;display:grid;grid-template-rows:subgrid;",
            side,
            ":10%\"><div t=a style=\"width:20px;height:40px\"></div></div><div t=b style=\"width:10px;height:10px\"></div></div>",
        });
        defer testing.allocator.free(html);
        var page = try test_page.Page.init(html, "");
        defer page.deinit();
        const y: f64 = if (std.mem.eql(u8, side, "margin-top")) 4 else 0;
        for ([_]f64{ 20, 30, 20 }) |width| {
            page.tree.at(page.node("a")).style.width = platform.LayoutLength.fixed(width);
            _ = page.layout.invalidate(TestTree.document, .{ .id = page.node("a") }, .style, .none);
            try testing.expectEqual(platform.Rect{ .x = 100 - width, .y = y, .width = width, .height = 36 }, try page.rect(page.node("s")));
            try testing.expectEqual(platform.Rect{ .x = 90, .y = 40, .width = 10, .height = 10 }, try page.rect(page.node("b")));
        }
    }
}

test "a subgrid that answers how wide it is as it did before has told the grid around what it told it then (CSS Grid 2 9, GitHub #2551)" {
    // The rows of `s` are in the column of `g`, which goes down. How long that is, is asked for more than one height of its row, and the lines in `s` break in another way in each.
    for ([_][]const u8{ "margin:0 81px -20px 0", "margin:0" }) |margin| {
        const html = try std.mem.concat(testing.allocator, u8, &.{
            "<div style=\"float:left\"><div t=g style=\"display:grid;writing-mode:vertical-lr;width:20%\">",
            "<div t=s style=\"writing-mode:horizontal-tb;display:grid;grid-template-rows:subgrid;",
            margin,
            "\"><div t=a style=\"font-size:10px\">AA BBB C DD EE</div></div></div></div>",
        });
        defer testing.allocator.free(html);
        var page = try test_page.Page.init(html, "");
        defer page.deinit();
        for ([_]f64{ 10, 17, 10 }) |size| {
            var whole = try test_page.Page.init(html, "");
            defer whole.deinit();
            for ([_]*test_page.Page{ &page, &whole }) |one| {
                one.tree.at(one.node("a")).style.font_size = size;
                _ = one.layout.invalidate(TestTree.document, .{ .id = one.node("a") }, .style, .none);
            }
            for ([_][]const u8{ "g", "s", "a" }) |name| try testing.expectEqual(try whole.rect(whole.node(name)), try page.rect(page.node(name)));
        }
    }
}

test "an item that stands by its first line is on one with what does so in the first row of a subgrid beside it, which fills its area (CSS Grid 2 9, 11.6)" {
    // (Chrome 160 and Safari 27.3's WebKit. Firefox 162 lines up the items of the two grids apart: `a` stays where it is.)
    try test_page.expectBrowser(&.{
        .{
            .what = "a subgrid beside it, whose border, padding and margin move its line down",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:auto auto;justify-content:start;"><div t=a style="align-self:baseline">X</div><div t=b style="display:grid;grid-template-rows:subgrid;border:3px solid;margin-top:5px;padding-top:2px"><div t=c style="align-self:baseline">X</div></div></div>
            ,
            .browser = "g=0,0,400,23 | a=0,10,10,10 | b=10,5,16,18 | c=13,10,10,10",
        },
        .{
            .what = "the subgrid is first",
            .page =
            \\<div>X<div t=g style="display:inline-grid;grid-template-columns:auto auto"><div t=b style="display:grid;grid-template-rows:subgrid;padding-top:7px"><div t=c style="align-self:baseline">X</div></div><div t=a style="align-self:baseline">X</div></div></div>
            ,
            .browser = "g=10,0,20,17 | b=10,0,10,17 | c=10,7,10,10 | a=20,7,10,10",
        },
        .{
            .what = "said of the items of both",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:auto auto;justify-content:start;align-items:baseline"><div t=a>X</div><div t=b style="display:grid;grid-template-rows:subgrid;align-items:baseline;padding-top:7px"><div t=c>X</div></div></div>
            ,
            .browser = "g=0,0,400,17 | a=0,7,10,10 | b=10,0,10,17 | c=10,7,10,10",
        },
        .{
            .what = "nothing in it stands by its line: it does not itself, whatever is said of it",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:auto auto;justify-content:start;align-items:baseline"><div t=a>X</div><div t=b style="display:grid;grid-template-rows:subgrid;padding-top:7px"><div t=c>X</div></div></div>
            ,
            .browser = "g=0,0,400,17 | a=0,0,10,10 | b=10,0,10,17 | c=10,7,10,10",
        },
        .{
            .what = "one of two in its first row",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:auto auto;justify-content:start;"><div t=a style="align-self:baseline">X</div><div t=b style="display:grid;grid-template-rows:subgrid;padding-top:7px;grid-template-columns:auto auto"><div t=c>X</div><div t=d style="align-self:baseline;padding-top:4px">X</div></div></div>
            ,
            .browser = "g=0,0,400,21 | a=0,11,10,10 | b=10,0,20,21 | c=10,7,10,14 | d=20,7,10,14",
        },
        .{
            .what = "one in its second row is not in that of the first",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:auto auto;justify-content:start;grid-template-rows:20px 20px"><div t=a style="align-self:baseline">X</div><div t=b style="display:grid;grid-template-rows:subgrid;grid-row:span 2"><div style="grid-row:2;align-self:baseline;padding-top:5px">X</div></div><div t=e>X</div></div>
            ,
            .browser = "g=0,0,400,40 | a=0,0,10,10 | b=10,0,10,40 | e=0,20,10,20",
        },
        .{
            .what = "it fills its area, whatever is said of its place",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:auto auto;justify-content:start;grid-template-rows:60px"><div t=a style="align-self:baseline">X</div><div t=b style="display:grid;grid-template-rows:subgrid;align-self:end;padding-top:7px"><div t=c style="align-self:baseline">X</div></div></div>
            ,
            .browser = "g=0,0,400,60 | a=0,7,10,10 | b=10,0,10,60 | c=10,7,10,10",
        },
        .{
            .what = "... and of its height",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:auto auto;justify-content:start;grid-template-rows:60px"><div t=a style="align-self:baseline">X</div><div t=b style="display:grid;grid-template-rows:subgrid;height:30px;padding-top:7px"><div t=c style="align-self:baseline">X</div></div></div>
            ,
            .browser = "g=0,0,400,60 | a=0,7,10,10 | b=10,0,10,60 | c=10,7,10,10",
        },
        .{
            .what = "a grid that is no subgrid has lines of its own",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:auto auto;justify-content:start;"><div t=a style="align-self:baseline">X</div><div t=b style="display:grid;padding-top:7px"><div t=c style="align-self:baseline">X</div></div></div>
            ,
            .browser = "g=0,0,400,17 | a=0,0,10,10 | b=10,0,10,17 | c=10,7,10,10",
        },
        .{
            .what = "one in a row of the subgrid goes down with what is beside the subgrid (worked out from the text)",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:auto auto;justify-content:start;align-items:baseline"><div t=a style="padding-top:9px">X</div><div t=b style="display:grid;grid-template-rows:subgrid;align-items:baseline;grid-row:1/3;grid-column:2"><div t=c>X</div><div t=d>X</div></div><div t=e style="padding-top:5px">X</div></div>
            ,
            .browser = "g=0,0,400,34 | a=0,0,10,19 | b=10,0,10,34 | c=10,9,10,10 | d=10,24,10,10 | e=0,19,10,15",
        },
        .{
            .what = "a subgrid in a subgrid",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:auto auto;justify-content:start;"><div t=a style="align-self:baseline">X</div><div t=b style="display:grid;grid-template-rows:subgrid;padding-top:7px"><div t=c style="display:grid;grid-template-rows:subgrid;padding-top:4px"><div t=d style="align-self:baseline">X</div></div></div></div>
            ,
            .browser = "g=0,0,400,21 | a=0,11,10,10 | b=10,0,10,21 | c=10,7,10,14 | d=10,11,10,10",
        },
    });
}

test "what an item is, and how large where the grid does not say (CSS Grid 2 6)" {
    try test_page.expectBrowser(&.{
        .{
            .what = "... in both axes",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:100px 100px;grid-template-rows:60px"><canvas t=a width=40 height=20 style="align-self:stretch"></canvas><canvas t=b width=40 height=20 style="justify-self:stretch;align-self:stretch"></canvas></div>
            ,
            .browser = "g=0,0,400,60 | a=0,0,120,60 | b=100,0,100,60",
        },
        .{
            .what = "... with percentages",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:100px 100px"><canvas t=a width=40 height=20 style="width:100%"></canvas><canvas t=b width=200 height=20 style="max-width:100%"></canvas></div>
            ,
            .browser = "g=0,0,400,50 | a=0,0,100,50 | b=100,0,100,10",
        },
        .{
            .what = "... in an `fr` that it is wider than",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:1fr 1fr;width:100px"><canvas t=a width=200 height=20 style="max-width:100%"></canvas><div t=b>B</div></div>
            ,
            .browser = "g=0,0,100,10 | a=0,0,50,5 | b=50,0,50,10",
        },
        .{
            .what = "a box with an aspect ratio",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:100px 100px"><div t=a style="aspect-ratio:2/1">A</div><div t=b style="aspect-ratio:2/1;height:20px">B</div></div>
            ,
            .browser = "g=0,0,400,50 | a=0,0,100,50 | b=100,0,40,20",
        },
        .{
            .what = "an item that scrolls has no least width",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:1fr 1fr;width:100px"><div t=a style="overflow:hidden">AAAAAAAAAA</div><div t=b>B</div></div>
            ,
            .browser = "g=0,0,100,10 | a=0,0,50,10 | b=50,0,50,10",
        },
        .{
            .what = "... nor has one with `min-width: 0`",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:1fr 1fr;width:100px"><div t=a style="min-width:0">AAAAAAAAAA</div><div t=b>B</div></div>
            ,
            .browser = "g=0,0,100,10 | a=0,0,50,10 | b=50,0,50,10",
        },
        .{
            .what = "a width that the column does not take",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:1fr 1fr;width:100px"><div t=a style="width:80px">A</div><div t=b>B</div></div>
            ,
            .browser = "g=0,0,100,10 | a=0,0,80,10 | b=80,0,20,10",
        },
        .{
            .what = "a width in percent has no part in how wide the column is",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:auto 1fr;width:100px"><div t=a style="width:50%">AAAA</div><div t=b>B</div></div>
            ,
            .browser = "g=0,0,100,10 | a=0,0,20,10 | b=40,0,60,10",
        },
        .{
            .what = "a percentage of a height that the row makes",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:100px"><div t=a><div t=b style="height:100%">B</div></div></div>
            ,
            .browser = "g=0,0,400,10 | a=0,0,100,10 | b=0,0,100,10",
        },
        .{
            .what = "... that another item makes",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:100px 100px"><div t=a><div t=b style="height:100%">B</div></div><div t=c style="height:40px"></div></div>
            ,
            .browser = "g=0,0,400,40 | a=0,0,100,40 | b=0,0,100,40 | c=100,0,100,40",
        },
        .{
            .what = "runs of text are items",
            .page =
            \\<div t=g style="display:grid"><span t=a>AA</span>BB<b t=b>CC</b></div>
            ,
            .browser = "g=0,0,400,30 | a=0,0,400,10 | b=0,20,400,10",
        },
        .{
            .what = "a relative position, and a float that is none",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:100px 100px"><div t=a style="position:relative;left:5px;top:10%">A</div><div t=b style="float:left">B</div></div>
            ,
            .browser = "g=0,0,400,10 | a=5,1,100,10 | b=100,0,100,10",
        },
        .{
            .what = "a largest and a least height hold the width by the ratio",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:100px 100px"><div t=a style="aspect-ratio:2/1;max-height:20px"></div><div t=b style="aspect-ratio:2/1;min-height:80px"></div></div>
            ,
            .browser = "g=0,0,400,80 | a=0,0,40,20 | b=100,0,160,80",
        },
        .{
            .what = "... in percent",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:100px 100px;grid-template-rows:80px"><div t=a style="aspect-ratio:2/1;max-height:20%"></div><div t=b style="aspect-ratio:2/1;min-height:75%"></div></div>
            ,
            .browser = "g=0,0,400,80 | a=0,0,32,16 | b=100,0,120,60",
        },
        .{
            .what = "a height in percent makes the width",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:100px 100px;grid-template-rows:200px"><div t=a style="height:25%;overflow:auto;aspect-ratio:1/2"></div><div t=b style="height:25%;aspect-ratio:1/2"></div></div>
            ,
            .browser = "g=0,0,400,200 | a=0,0,25,50 | b=100,0,25,50",
        },
        .{
            .what = "... of a row that the box itself made",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:100px auto"><div t=a style="height:200px">A</div><div t=b style="height:25%;overflow:auto;aspect-ratio:1/2"></div></div>
            ,
            .browser = "g=0,0,400,600 | a=0,0,100,200 | b=100,0,75,150",
        },
        .{
            .what = "an aspect ratio and words",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:200px"><div t=a style="aspect-ratio:2/1;justify-self:center">AAAA AAAA</div></div>
            ,
            .browser = "g=0,0,400,45 | a=55,0,90,45",
        },
        .{
            .what = "... with a width of its own",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:200px;grid-template-rows:80px"><div t=a style="aspect-ratio:2/1;justify-self:start;width:100px">A</div></div>
            ,
            .browser = "g=0,0,400,80 | a=0,0,100,50",
        },
        .{
            .what = "a largest height and an aspect ratio at the start of a column",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:200px;grid-template-rows:60px"><div t=a style="aspect-ratio:1;justify-self:start;max-height:60px">AAAAAAAA</div></div>
            ,
            .browser = "g=0,0,400,60 | a=0,0,60,60",
        },
        .{
            .what = "... in one that is stretched",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:200px;grid-template-rows:60px"><div t=a style="aspect-ratio:1;max-height:40px">AAAAAAAA</div></div>
            ,
            .browser = "g=0,0,400,60 | a=0,0,40,40",
        },
        .{
            .what = "the least width of a box with an aspect ratio is its contents'",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:auto;justify-content:start;grid-template-rows:60px"><div t=a style="aspect-ratio:1;">AAAAAAAA</div></div>
            ,
            .browser = "g=0,0,400,60 | a=0,0,80,80",
        },
        .{
            .what = "... where the height is its own",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:200px"><div t=a style="aspect-ratio:1;justify-self:start;height:60px">AAAAAAAA</div></div>
            ,
            .browser = "g=0,0,400,60 | a=0,0,80,60",
        },
        .{
            .what = "... but for one that scrolls",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:auto;justify-content:start;grid-template-rows:60px"><div t=a style="aspect-ratio:1;overflow:hidden">AAAAAAAA</div></div>
            ,
            .browser = "g=0,0,400,60 | a=0,0,60,60",
        },
    });
}

test "an item whose width is of its height: the columns are sized again once the rows are (CSS Grid 2 12.1)" {
    try test_page.expectBrowser(&.{
        .{
            .what = "a box with an aspect ratio is as wide as the height of its row makes it",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:min-content auto;grid-template-rows:80px;justify-content:start"><div t=a style="aspect-ratio:2/1">A</div><div t=b style="">A</div></div>
            ,
            .browser = "g=0,0,400,80 | a=0,0,160,80 | b=160,0,10,80",
        },
        .{
            .what = "... but not at the start of the row",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:min-content auto;grid-template-rows:80px;justify-content:start"><div t=a style="aspect-ratio:2/1;align-self:start">A</div><div t=b style="">A</div></div>
            ,
            .browser = "g=0,0,400,80 | a=0,0,10,10 | b=10,0,10,80",
        },
        .{
            .what = "... stretched",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:min-content auto;grid-template-rows:80px;justify-content:start"><div t=a style="aspect-ratio:2/1;align-self:stretch">A</div><div t=b style="">A</div></div>
            ,
            .browser = "g=0,0,400,80 | a=0,0,160,80 | b=160,0,10,80",
        },
        .{
            .what = "... in a row that has a largest height",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:min-content auto;grid-template-rows:minmax(10px,80px);justify-content:start"><div t=a style="aspect-ratio:2/1">A</div><div t=b style="">A</div></div>
            ,
            .browser = "g=0,0,400,80 | a=0,0,160,80 | b=160,0,10,80",
        },
        .{
            .what = "... in a row that is stretched",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:min-content auto;height:80px;justify-content:start"><div t=a style="aspect-ratio:2/1">A</div><div t=b style="">A</div></div>
            ,
            .browser = "g=0,0,400,80 | a=0,0,160,80 | b=160,0,10,80",
        },
        .{
            .what = "... in an `fr`",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:min-content auto;grid-template-rows:1fr;height:80px;justify-content:start"><div t=a style="aspect-ratio:2/1">A</div><div t=b style="">A</div></div>
            ,
            .browser = "g=0,0,400,80 | a=0,0,160,80 | b=160,0,10,80",
        },
        .{
            .what = "... in a row that another item makes",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:min-content auto;justify-content:start"><div t=a style="aspect-ratio:2/1">A</div><div t=b style="height:80px">A</div></div>
            ,
            .browser = "g=0,0,400,80 | a=0,0,160,80 | b=160,0,10,80",
        },
        .{
            .what = "... not at the start of that",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:min-content auto;justify-content:start"><div t=a style="aspect-ratio:2/1;align-self:start">A</div><div t=b style="height:80px">A</div></div>
            ,
            .browser = "g=0,0,400,80 | a=0,0,10,10 | b=10,0,10,80",
        },
        .{
            .what = "a picture that is as high as its row",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:auto auto;grid-template-rows:80px;justify-content:start"><canvas t=a width=40 height=20 style="height:100%"></canvas><div t=b style="">A</div></div>
            ,
            .browser = "g=0,0,400,80 | a=0,0,160,80 | b=160,0,10,80",
        },
        .{
            .what = "... which another item makes",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:auto auto;justify-content:start"><canvas t=a width=40 height=20 style="height:100%"></canvas><div t=b style="height:80px">A</div></div>
            ,
            .browser = "g=0,0,400,80 | a=0,0,160,80 | b=160,0,10,80",
        },
        .{
            .what = "a picture with a largest height in percent",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:auto auto;grid-template-rows:80px;justify-content:start"><canvas t=a width=40 height=20 style="max-height:10%"></canvas><div t=b style="">A</div></div>
            ,
            .browser = "g=0,0,400,80 | a=0,0,16,8 | b=16,0,10,80",
        },
        .{
            .what = "a picture in an item",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:auto auto;grid-template-rows:80px;justify-content:start"><div t=a style=""><canvas t=c width=40 height=20 style="height:100%"></canvas></div><div t=b style="">A</div></div>
            ,
            .browser = "g=0,0,400,80 | a=0,0,160,80 | c=0,0,160,80 | b=160,0,10,80",
        },
        .{
            .what = "... in a row that another item makes",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:auto auto;justify-content:start"><div t=a style=""><canvas t=c width=40 height=20 style="height:100%"></canvas></div><div t=b style="height:80px">A</div></div>
            ,
            .browser = "g=0,0,400,80 | a=0,0,160,80 | c=0,0,160,80 | b=160,0,10,80",
        },
        .{
            .what = "... in a row that is stretched",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:auto auto;height:80px;justify-content:start"><div t=a style=""><canvas t=c width=40 height=20 style="height:100%"></canvas></div><div t=b style="">A</div></div>
            ,
            .browser = "g=0,0,400,80 | a=0,0,160,80 | c=0,0,160,80 | b=160,0,10,80",
        },
        .{
            .what = "... over two rows",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:auto auto;grid-template-rows:30px 40px;gap:10px;justify-content:start"><div t=a style="grid-row:span 2"><canvas t=c width=40 height=20 style="height:100%"></canvas></div><div t=b style="">A</div></div>
            ,
            .browser = "g=0,0,400,80 | a=0,0,160,80 | c=0,0,160,80 | b=170,0,10,30",
        },
        .{
            .what = "... over one of a size and one that is stretched",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:auto auto;grid-template-rows:30px auto;gap:10px;justify-content:start;height:80px"><div t=a style="grid-row:span 2"><canvas t=c width=40 height=20 style="height:100%"></canvas></div><div t=b style="">A</div></div>
            ,
            .browser = "g=0,0,400,80 | a=0,0,160,80 | c=0,0,160,80 | b=170,0,10,30",
        },
        .{
            .what = "half as high as its row",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:auto auto;justify-content:start"><canvas t=a width=40 height=20 style="height:50%"></canvas><div t=b style="height:80px">A</div></div>
            ,
            .browser = "g=0,0,400,80 | a=0,0,80,40 | b=80,0,10,80",
        },
        .{
            .what = "an aspect ratio and half the height",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:auto auto;justify-content:start"><div t=a style="aspect-ratio:2/1;height:50%">A</div><div t=b style="height:80px">A</div></div>
            ,
            .browser = "g=0,0,400,80 | a=0,0,80,40 | b=80,0,10,80",
        },
        .{
            .what = "... in a grid as wide as its contents",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:auto auto;grid-template-rows:80px;float:left"><div t=a style="aspect-ratio:2/1;height:50%">A</div><div t=b style="">A</div></div>
            ,
            .browser = "g=0,0,90,80 | a=0,0,80,40 | b=80,0,10,80",
        },
        .{
            .what = "... whose rows another item makes",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:auto auto;float:left"><div t=a style="aspect-ratio:2/1;height:50%">A</div><div t=b style="height:80px">A</div></div>
            ,
            .browser = "g=0,0,90,80 | a=0,0,80,40 | b=80,0,10,80",
        },
        .{
            .what = "... and the whole height",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:auto auto;float:left"><div t=a style="aspect-ratio:2/1">A</div><div t=b style="height:80px">A</div></div>
            ,
            .browser = "g=0,0,170,80 | a=0,0,160,80 | b=160,0,10,80",
        },
        .{
            .what = "the rows are sized again after the columns, in the height that they made before",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:auto auto"><div t=a style="aspect-ratio:2/1">AAAAAAAA</div><div t=b style="">B</div><div t=c style="">C</div></div>
            ,
            .browser = "g=0,0,400,127.5 | a=0,0,312.5,156.25 | b=312.5,0,87.5,156.25 | c=0,156.25,312.5,10",
        },
        .{
            .what = "... so that there may be nothing left for one that scrolls",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:auto auto"><div t=a style="aspect-ratio:2/1">A</div><div t=b style="height:80px">B</div><div t=c style="overflow:hidden">C</div></div>
            ,
            .browser = "g=0,0,400,110 | a=0,0,295,147.5 | b=295,0,105,80 | c=0,147.5,295,0",
        },
        .{
            .what = "a column that goes on beside itself",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:fit-content(400px) auto;justify-content:start"><div t=a style="display:flex;flex-direction:column;flex-wrap:wrap;height:100%"><div t=c style="width:20px;height:50px"></div><div t=d style="width:20px;height:50px"></div></div><div t=b style="height:60px">A</div></div>
            ,
            .browser = "g=0,0,400,100 | a=0,0,20,100 | c=0,0,20,50 | d=0,50,20,50 | b=20,0,10,60",
        },
        .{
            .what = "beside an `fr`",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:auto 1fr;justify-content:start"><div t=a style="aspect-ratio:2/1">A</div><div t=b style="height:80px">A</div></div>
            ,
            .browser = "g=0,0,400,80 | a=0,0,160,80 | b=160,0,240,80",
        },
        .{
            .what = "a width in percent",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:min-content auto;justify-content:start"><div t=a style="aspect-ratio:2/1;width:50%">A</div><div t=b style="height:80px">A</div></div>
            ,
            .browser = "g=0,0,400,80 | a=0,0,80,40 | b=160,0,10,80",
        },
        .{
            .what = "a largest width in percent",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:min-content auto;justify-content:start"><div t=a style="aspect-ratio:2/1;max-width:20%">A</div><div t=b style="height:80px">A</div></div>
            ,
            .browser = "g=0,0,400,80 | a=0,0,32,16 | b=160,0,10,80",
        },
        .{
            .what = "a neighbour's height makes the column wide by the ratio",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:1fr 1fr"><div t=a style="aspect-ratio:2/1;width:100%">A</div><div t=b style="height:300px">A</div></div>
            ,
            .browser = "g=0,0,400,300 | a=0,0,600,300 | b=600,0,10,300",
        },
        .{
            .what = "a picture whose height is a part of the row that it makes",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:40px auto;grid-template-rows:auto 40px 25% 30px;justify-content:start"><div t=a style="">A</div><canvas t=c width=20 height=10 style="height:20%"></canvas></div>
            ,
            .browser = "g=0,0,400,80 | a=0,0,40,10 | c=40,0,4,2",
        },
        .{
            .what = "... of one that another item makes",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:40px auto;grid-template-rows:auto 40px 25% 30px;justify-content:start"><div t=a style="height:30px">A</div><canvas t=c width=20 height=10 style="height:20%"></canvas></div>
            ,
            .browser = "g=0,0,400,100 | a=0,0,40,30 | c=40,0,12,6",
        },
        .{
            .what = "a row in percent, of what the rows are without it",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:auto auto;grid-template-rows:25%;justify-content:start"><div t=a style="height:80px">A</div><div t=b style="aspect-ratio:2/1">A</div></div>
            ,
            .browser = "g=0,0,400,80 | a=0,0,10,80 | b=10,0,160,80",
        },
        .{
            .what = "a picture in a grid in a grid is as high as the outer row",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:auto auto;justify-content:start"><div t=g style="display:grid;grid-template-columns:auto auto"><canvas t=c width=40 height=20 style="height:100%"></canvas><div t=d style="">A</div></div><div t=b style="height:80px">A</div></div>
            ,
            .browser = "g=0,0,400,80 | g=0,0,170,80 | c=0,0,160,80 | d=160,0,10,80 | b=170,0,10,80",
        },
        .{
            .what = "... where both are as wide as their contents",
            .page =
            \\<div style="float:left" t=f><div t=g style="display:grid;grid-template-columns:auto auto;grid-template-rows:80px"><div t=h style="display:grid;grid-template-columns:auto auto"><canvas t=c width=40 height=20 style="height:100%"></canvas><div t=d style="">A</div></div><div t=b style="">A</div></div></div>
            ,
            .browser = "f=0,0,180,80 | g=0,0,180,80 | h=0,0,170,80 | c=0,0,160,80 | d=160,0,10,80 | b=170,0,10,80",
        },
        .{
            .what = "... in a row of boxes",
            .page =
            \\<div style="display:flex;height:80px" t=f><div t=h style="display:grid;grid-template-columns:auto"><canvas t=c width=40 height=20 style="height:100%"></canvas></div><div t=b style="">A</div></div>
            ,
            .browser = "f=0,0,400,80 | h=0,0,160,80 | c=0,0,160,80 | b=160,0,10,80",
        },
        .{
            .what = "a box with an aspect ratio there",
            .page =
            \\<div style="display:flex;height:80px" t=f><div t=h style="display:grid;grid-template-columns:auto"><div t=c style="aspect-ratio:2/1">A</div></div><div t=b style="">A</div></div>
            ,
            .browser = "f=0,0,400,80 | h=0,0,160,80 | c=0,0,160,80 | b=160,0,10,80",
        },
        .{
            .what = "a grid as wide as its contents, by the height of a row",
            .page =
            \\<div style="float:left" t=f><div t=g style="display:grid;grid-template-columns:auto auto"><div t=c style="aspect-ratio:2/1">A</div><div t=b style="height:80px">A</div></div></div>
            ,
            .browser = "f=0,0,170,80 | g=0,0,170,80 | c=0,0,160,80 | b=160,0,10,80",
        },
        .{
            .what = "... that has the height of what is around it",
            .page =
            \\<div style="float:left;height:80px" t=f><div t=g style="display:grid;grid-template-columns:auto auto;height:100%"><div t=c style="aspect-ratio:2/1">A</div><div t=b style="">A</div></div></div>
            ,
            .browser = "f=0,0,170,80 | g=0,0,170,80 | c=0,0,160,80 | b=160,0,10,80",
        },
        .{
            .what = "a row of boxes in a grid",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:auto auto;justify-content:start"><div t=a style="display:flex"><canvas t=c width=40 height=20 style="height:100%"></canvas><div t=d>D</div></div><div t=b style="height:80px">A</div></div>
            ,
            .browser = "g=0,0,400,80 | a=0,0,170,80 | c=0,0,160,80 | d=160,0,10,80 | b=170,0,10,80",
        },
        .{
            .what = "two grids and an aspect ratio",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:auto auto;justify-content:start"><div t=h style="display:grid;grid-template-columns:auto auto"><div t=c style="aspect-ratio:2/1">A</div><div t=d style="">A</div></div><div t=b style="height:80px">A</div></div>
            ,
            .browser = "g=0,0,400,80 | h=0,0,170,80 | c=0,0,160,80 | d=160,0,10,80 | b=170,0,10,80",
        },
        .{
            .what = "a gap in percent takes no part in it",
            .page =
            \\<div style="float:left" t=f><div t=g style="display:grid;grid-template-columns:auto auto;row-gap:10%"><div t=a style="height:50px">A</div><div t=b style="">A</div><div t=c style="aspect-ratio:2/1">A</div><div t=d style="height:80px">A</div></div></div>
            ,
            .browser = "f=0,0,170,130 | g=0,0,170,130 | a=0,0,160,50 | b=160,0,10,50 | c=0,63,160,80 | d=160,63,10,80",
        },
        .{
            .what = "at the start of the row the grid has no height to give",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:auto auto;justify-content:start;align-items:start"><div t=h style="display:grid;grid-template-columns:auto auto"><canvas t=c width=40 height=20 style="height:100%"></canvas><div t=d style="">A</div></div><div t=b style="height:80px">A</div></div>
            ,
            .browser = "g=0,0,400,80 | h=0,0,50,20 | c=0,0,40,20 | d=40,0,10,20 | b=50,0,10,80",
        },
    });
}

test "an absolutely positioned box in a grid: its area is its containing block (CSS Grid 2 10)" {
    try test_page.expectBrowser(&.{
        .{
            .what = "an area is the containing block",
            .page =
            \\<div t=g style="display:grid;position:relative;grid-template-columns:50px 60px 70px;grid-template-rows:20px 30px;padding:5px;border:1px solid"><div t=a style="position:absolute;grid-column:2;grid-row:2;top:0;left:0;right:0;bottom:0">A</div></div>
            ,
            .browser = "g=0,0,400,62 | a=56,26,343,35",
        },
        .{
            .what = "... down to the padding edges in the axis that says nothing",
            .page =
            \\<div t=g style="display:grid;position:relative;grid-template-columns:50px 60px 70px;grid-template-rows:20px 30px;padding:5px;border:1px solid"><div t=a style="position:absolute;grid-column:2;top:0;left:0;right:0;bottom:0">A</div></div>
            ,
            .browser = "g=0,0,400,62 | a=56,1,343,60",
        },
        .{
            .what = "from a line to the padding edge",
            .page =
            \\<div t=g style="display:grid;position:relative;grid-template-columns:50px 60px 70px;grid-template-rows:20px 30px;padding:5px;border:1px solid"><div t=a style="position:absolute;grid-column:3 / auto;top:0;left:0;right:0;bottom:0">A</div></div>
            ,
            .browser = "g=0,0,400,62 | a=116,1,283,60",
        },
        .{
            .what = "from the padding edge to a line",
            .page =
            \\<div t=g style="display:grid;position:relative;grid-template-columns:50px 60px 70px;grid-template-rows:20px 30px;padding:5px;border:1px solid"><div t=a style="position:absolute;grid-column:auto / 2;top:0;left:0;right:0;bottom:0">A</div></div>
            ,
            .browser = "g=0,0,400,62 | a=1,1,55,60",
        },
        .{
            .what = "a line that is not there",
            .page =
            \\<div t=g style="display:grid;position:relative;grid-template-columns:50px 60px 70px;grid-template-rows:20px 30px;padding:5px;border:1px solid"><div t=a style="position:absolute;grid-column:9;top:0;left:0;right:0;bottom:0">A</div></div>
            ,
            .browser = "g=0,0,400,62 | a=1,1,398,60",
        },
        .{
            .what = "gaps are in no area",
            .page =
            \\<div t=g style="display:grid;position:relative;grid-template-columns:50px 60px 70px;grid-template-rows:20px 30px;gap:10px"><div t=a style="position:absolute;grid-column:2 / 4;grid-row:2;top:0;left:0;right:0;bottom:0">A</div></div>
            ,
            .browser = "g=0,0,400,60 | a=60,30,140,30",
        },
        .{
            .what = "nor is the space between the columns",
            .page =
            \\<div t=g style="display:grid;position:relative;grid-template-columns:50px 60px 70px;grid-template-rows:20px 30px;justify-content:space-between"><div t=a style="position:absolute;grid-column:2 / 4;grid-row:2;top:0;left:0;right:0;bottom:0">A</div></div>
            ,
            .browser = "g=0,0,400,50 | a=160,20,240,30",
        },
        .{
            .what = "where it stands without insets",
            .page =
            \\<div t=g style="display:grid;position:relative;grid-template-columns:50px 60px 70px;grid-template-rows:20px 30px;padding:5px"><div t=a style="position:absolute;grid-column:2;grid-row:2">A</div></div>
            ,
            .browser = "g=0,0,400,60 | a=55,25,10,10",
        },
        .{
            .what = "... centred, at the end",
            .page =
            \\<div t=g style="display:grid;position:relative;grid-template-columns:50px 60px 70px;grid-template-rows:20px 30px;padding:5px"><div t=a style="position:absolute;grid-column:2;grid-row:2;justify-self:center;align-self:end">A</div></div>
            ,
            .browser = "g=0,0,400,60 | a=222.5,50,10,10",
        },
        .{
            .what = "in a grid that is not its containing block",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:50px 60px;grid-template-rows:20px 30px;padding:5px;justify-items:end;align-items:center"><div t=a style="position:absolute">A</div></div>
            ,
            .browser = "g=0,0,400,60 | a=385,25,10,10",
        },
        .{
            .what = "percentages are of the area",
            .page =
            \\<div t=g style="display:grid;position:relative;grid-template-columns:50px 60px;grid-template-rows:20px 30px;padding:5px"><div t=a style="position:absolute;width:50%;height:50%;grid-column:1;grid-row:1">A</div></div>
            ,
            .browser = "g=0,0,400,60 | a=5,5,197.5,27.5",
        },
        .{
            .what = "a box that is deeper in the grid",
            .page =
            \\<div t=g style="display:grid;position:relative;grid-template-columns:50px 60px;grid-template-rows:20px 30px;padding:5px"><div t=i><div t=a style="position:absolute;inset:0px;grid-column:2;grid-row:2">A</div></div></div>
            ,
            .browser = "g=0,0,400,60 | i=5,5,50,20 | a=55,25,345,35",
        },
        .{
            .what = "right to left",
            .page =
            \\<div t=g style="display:grid;position:relative;grid-template-columns:50px 60px;direction:rtl;height:50px"><div t=a style="position:absolute;inset:0px;grid-column:2;grid-row:1">A</div><div t=b>B</div></div>
            ,
            .browser = "g=0,0,400,50 | a=0,0,350,50 | b=350,0,50,50",
        },
        .{
            .what = "spans",
            .page =
            \\<div t=g style="display:grid;position:relative;grid-template-columns:50px 60px;grid-template-rows:20px"><div t=a style="position:absolute;inset:0px;grid-column:span 2;grid-row:1">A</div><div t=b style="position:absolute;inset:0px;grid-column:2 / span 3">A</div></div>
            ,
            .browser = "g=0,0,400,20 | a=0,0,400,20 | b=50,0,350,20",
        },
        .{
            .what = "nothing says where",
            .page =
            \\<div t=g style="display:grid;position:relative;grid-template-columns:50px 60px 70px;grid-template-rows:20px 30px;padding:5px;border:1px solid;"><div t=a style="position:absolute;">A</div></div>
            ,
            .browser = "g=0,0,400,62 | a=1,1,10,10",
        },
        .{
            .what = "aligned by the grid",
            .page =
            \\<div t=g style="display:grid;position:relative;grid-template-columns:50px 60px 70px;grid-template-rows:20px 30px;padding:5px;border:1px solid;justify-items:end;align-items:end"><div t=a style="position:absolute;">A</div></div>
            ,
            .browser = "g=0,0,400,62 | a=389,51,10,10",
        },
        .{
            .what = "aligned by itself",
            .page =
            \\<div t=g style="display:grid;position:relative;grid-template-columns:50px 60px 70px;grid-template-rows:20px 30px;padding:5px;border:1px solid;"><div t=a style="position:absolute;justify-self:center;align-self:center">A</div></div>
            ,
            .browser = "g=0,0,400,62 | a=195,26,10,10",
        },
        .{
            .what = "from the last line",
            .page =
            \\<div t=g style="display:grid;position:relative;grid-template-columns:50px 60px 70px;grid-template-rows:20px 30px;padding:5px;border:1px solid;"><div t=a style="position:absolute;grid-column:4">A</div></div>
            ,
            .browser = "g=0,0,400,62 | a=186,1,10,10",
        },
        .{
            .what = "from a line to itself",
            .page =
            \\<div t=g style="display:grid;position:relative;grid-template-columns:50px 60px 70px;grid-template-rows:20px 30px;padding:5px;border:1px solid;"><div t=a style="position:absolute;grid-column:1 / 1;left:0;right:0">A</div></div>
            ,
            .browser = "g=0,0,400,62 | a=6,1,50,10",
        },
        .{
            .what = "lines the wrong way round",
            .page =
            \\<div t=g style="display:grid;position:relative;grid-template-columns:50px 60px 70px;grid-template-rows:20px 30px;padding:5px;border:1px solid;"><div t=a style="position:absolute;grid-column:3 / 2;left:0;right:0">A</div></div>
            ,
            .browser = "g=0,0,400,62 | a=56,1,60,10",
        },
        .{
            .what = "... one counted from the end",
            .page =
            \\<div t=g style="display:grid;position:relative;grid-template-columns:50px 60px 70px;grid-template-rows:20px 30px;padding:5px;border:1px solid;"><div t=a style="position:absolute;grid-column:-1 / 2;left:0;right:0">A</div></div>
            ,
            .browser = "g=0,0,400,62 | a=56,1,130,10",
        },
        .{
            .what = "a span back",
            .page =
            \\<div t=g style="display:grid;position:relative;grid-template-columns:50px 60px 70px;grid-template-rows:20px 30px;padding:5px;border:1px solid;"><div t=a style="position:absolute;grid-column:span 2 / 3;left:0;right:0">A</div></div>
            ,
            .browser = "g=0,0,400,62 | a=6,1,110,10",
        },
        .{
            .what = "... past the first line",
            .page =
            \\<div t=g style="display:grid;position:relative;grid-template-columns:50px 60px 70px;grid-template-rows:20px 30px;padding:5px;border:1px solid;"><div t=a style="position:absolute;grid-column:span 5 / 3;left:0;right:0">A</div></div>
            ,
            .browser = "g=0,0,400,62 | a=1,1,115,10",
        },
        .{
            .what = "right to left, from a line on",
            .page =
            \\<div t=g style="display:grid;position:relative;grid-template-columns:50px 60px 70px;grid-template-rows:20px 30px;padding:5px;border:1px solid;direction:rtl;"><div t=a style="position:absolute;grid-column:2;left:0;right:0">A</div></div>
            ,
            .browser = "g=0,0,400,62 | a=1,1,343,10",
        },
        .{
            .what = "... between two",
            .page =
            \\<div t=g style="display:grid;position:relative;grid-template-columns:50px 60px 70px;grid-template-rows:20px 30px;padding:5px;border:1px solid;direction:rtl;"><div t=a style="position:absolute;grid-column:2 / 3">A</div></div>
            ,
            .browser = "g=0,0,400,62 | a=334,1,10,10",
        },
        .{
            .what = "where the grid is centred",
            .page =
            \\<div t=g style="display:grid;position:relative;grid-template-columns:50px 60px 70px;grid-template-rows:20px 30px;padding:5px;border:1px solid;justify-content:center;"><div t=a style="position:absolute;grid-column:2 / 3;grid-row:1 / 2;inset:0">A</div></div>
            ,
            .browser = "g=0,0,400,62 | a=160,6,60,20",
        },
        .{
            .what = "lines that items made",
            .page =
            \\<div t=g style="display:grid;position:relative;grid-template-columns:50px 60px 70px;grid-template-rows:20px 30px;padding:5px;border:1px solid;"><div t=b style="grid-column:6;width:10px">A</div><div t=a style="position:absolute;grid-column:5 / 7;left:0;right:0">A</div></div>
            ,
            .browser = "g=0,0,400,62 | b=318,6,10,20 | a=252,1,142,10",
        },
        .{
            .what = "names",
            .page =
            \\<div t=g style="display:grid;position:relative;grid-template-columns:[x] 50px [y] 60px [x] 70px [z]"><div t=a style="position:absolute;grid-column:x 2 / z;left:0;right:0">A</div><div t=b style="position:absolute;grid-column:nope;left:0;right:0">A</div><div t=c style="position:absolute;grid-column:x / span y;left:0;right:0">A</div></div>
            ,
            .browser = "g=0,0,400,0 | a=110,0,70,10 | b=0,0,400,10 | c=0,0,50,10",
        },
        .{
            .what = "as large as the area",
            .page =
            \\<div t=g style="display:grid;position:relative;grid-template-columns:50px 60px 70px;grid-template-rows:20px 30px;padding:5px;border:1px solid;"><div t=a style="position:absolute;grid-column:2 / 3;grid-row:2 / 3;width:100%;height:100%">A</div></div>
            ,
            .browser = "g=0,0,400,62 | a=56,26,60,30",
        },
        .{
            .what = "margins and insets in percent",
            .page =
            \\<div t=g style="display:grid;position:relative;grid-template-columns:50px 60px 70px;grid-template-rows:20px 30px;padding:5px;border:1px solid;"><div t=a style="position:absolute;grid-column:2 / 3;grid-row:2 / 3;width:50%;margin:10%;left:10%">A</div></div>
            ,
            .browser = "g=0,0,400,62 | a=68,32,30,10",
        },
        .{
            .what = "the contents of an item that stand where they are",
            .page =
            \\<div t=g style="display:grid;position:relative;grid-template-columns:50px 60px 70px;grid-template-rows:20px 30px;padding:5px;border:1px solid;"><div t=i style=""><div t=a style="position:absolute;grid-column:2 / 3;grid-row:2 / 3">AA AA AA</div></div></div>
            ,
            .browser = "g=0,0,400,62 | i=6,6,50,20 | a=6,6,80,10",
        },
        .{
            .what = "... no wider than there is room",
            .page =
            \\<div t=g style="display:grid;position:relative;grid-template-columns:50px 60px 70px;grid-template-rows:20px 30px;padding:5px;border:1px solid;"><div t=a style="position:absolute;grid-column:2 / 3;grid-row:2 / 3">AAA BB CC</div></div>
            ,
            .browser = "g=0,0,400,62 | a=56,26,60,20",
        },
        .{
            .what = "at the end of the area",
            .page =
            \\<div t=g style="display:grid;position:relative;grid-template-columns:50px 60px 70px;grid-template-rows:20px 30px;padding:5px;border:1px solid;"><div t=a style="position:absolute;grid-column:2 / 3;grid-row:2 / 3;justify-self:end;align-self:end">AAA</div></div>
            ,
            .browser = "g=0,0,400,62 | a=86,46,30,10",
        },
        .{
            .what = "between insets",
            .page =
            \\<div t=g style="display:grid;position:relative;grid-template-columns:50px 60px 70px;grid-template-rows:20px 30px;padding:5px;border:1px solid;align-items:end;"><div t=a style="position:absolute;grid-column:2 / 3;grid-row:2 / 3;left:0;top:0;right:0;bottom:0;width:10px;height:10px;justify-self:end">A</div></div>
            ,
            .browser = "g=0,0,400,62 | a=106,26,10,10",
        },
        .{
            .what = "in a row that an item made",
            .page =
            \\<div t=g style="display:grid;position:relative"><div t=b style="height:20px">A</div><div t=a style="position:absolute;grid-row:1 / 2;inset:0">A</div></div>
            ,
            .browser = "g=0,0,400,20 | b=0,0,400,20 | a=0,0,400,20",
        },
        .{
            .what = "in a row that is stretched",
            .page =
            \\<div t=g style="display:grid;position:relative;height:50px"><div t=b style="">A</div><div t=c style="">A</div><div t=a style="position:absolute;grid-row:2 / 3;inset:0">A</div></div>
            ,
            .browser = "g=0,0,400,50 | b=0,0,400,25 | c=0,25,400,25 | a=0,25,400,25",
        },
        .{
            .what = "whose containing block is around the grid",
            .page =
            \\<div style="position:relative;padding:3px" t=o><div t=g style="display:grid;grid-template-columns:50px 60px;padding:5px"><div t=a style="position:absolute;grid-column:2 / 3;left:0;right:0">A</div><div t=b style="">A</div></div></div>
            ,
            .browser = "o=0,0,400,26 | g=3,3,394,20 | a=0,8,400,10 | b=8,8,50,10",
        },
        .{
            .what = "a fixed one",
            .page =
            \\<div t=g style="display:grid;position:relative;grid-template-columns:50px 60px 70px;grid-template-rows:20px 30px;padding:5px;border:1px solid;"><div t=a style="position:fixed;grid-column:2 / 3;grid-row:2 / 3">A</div></div>
            ,
            .browser = "g=0,0,400,62 | a=6,6,10,10",
        },
        .{
            .what = "... that the grid holds",
            .page =
            \\<div t=g style="display:grid;position:relative;grid-template-columns:50px 60px 70px;grid-template-rows:20px 30px;padding:5px;border:1px solid;transform:translate(0,0);"><div t=a style="position:fixed;grid-column:2 / 3;grid-row:2 / 3;left:0;top:0">A</div></div>
            ,
            .browser = "g=0,0,400,62 | a=56,26,10,10",
        },
    });
}

test "a grid in a grid, in a row of boxes and beside one" {
    try test_page.expectBrowser(&.{
        .{
            .what = "a grid in a grid, and a row beside it",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:1fr 1fr"><div t=a style="display:grid;grid-template-columns:1fr 1fr"><div t=b>B</div><div t=c>CCC</div></div><div t=d style="display:flex"><div t=e style="flex:1">E</div><div t=f>F</div></div></div>
            ,
            .browser = "g=0,0,400,10 | a=0,0,200,10 | b=0,0,100,10 | c=100,0,100,10 | d=200,0,200,10 | e=200,0,190,10 | f=390,0,10,10",
        },
        .{
            .what = "a grid in a row",
            .page =
            \\<div t=g style="display:flex"><div t=a style="display:grid;grid-template-columns:auto auto"><div t=b>BB</div><div t=c>CCC</div></div><div t=d style="flex:1">D</div></div>
            ,
            .browser = "g=0,0,400,10 | a=0,0,50,10 | b=0,0,20,10 | c=20,0,30,10 | d=50,0,350,10",
        },
        .{
            .what = "... that grows",
            .page =
            \\<div t=g style="display:flex;width:100px"><div t=a style="display:grid;grid-template-columns:1fr 1fr;flex:1"><div t=b>BB BB BB</div><div t=c>CCC</div></div><div t=d style="width:60px">D</div></div>
            ,
            .browser = "g=0,0,100,30 | a=0,0,50,30 | b=0,0,20,30 | c=20,0,30,30 | d=50,0,50,30",
        },
        .{
            .what = "a grid in a grid, both stretched",
            .page =
            \\<div t=g style="display:grid;height:100px"><div t=a style="display:grid"><div t=b>B</div><div t=c>C</div></div></div>
            ,
            .browser = "g=0,0,400,100 | a=0,0,400,100 | b=0,0,400,50 | c=0,50,400,50",
        },
        .{
            .what = "cards",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:repeat(auto-fit,minmax(100px,1fr));gap:20px"><div t=a style="display:flex;flex-direction:column"><canvas t=i width=40 height=20 style="width:100%"></canvas><div t=b style="flex:1">B BB BBB BBBB</div></div><div t=c style="display:flex;flex-direction:column"><canvas t=j width=40 height=20 style="width:100%"></canvas><div t=d style="flex:1">D</div></div></div>
            ,
            .browser = "g=0,0,400,105 | a=0,0,190,105 | i=0,0,190,95 | b=0,95,190,10 | c=210,0,190,105 | j=210,0,190,95 | d=210,95,190,10",
        },
    });
}

test "the axes of a grid are those of its writing mode" {
    try test_page.expectBrowser(&.{
        .{
            .what = "right to left",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:50px 60px;direction:rtl"><div t=a>A</div><div t=b>B</div><div t=c>C</div></div>
            ,
            .browser = "g=0,0,400,20 | a=350,0,50,10 | b=290,0,60,10 | c=350,10,50,10",
        },
        .{
            .what = "... at the end, with items at the start",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:50px 60px;direction:rtl;justify-content:end;justify-items:start"><div t=a>A</div><div t=b>B</div><div t=c style="justify-self:left">C</div><div t=d style="justify-self:self-end;direction:ltr">D</div></div>
            ,
            .browser = "g=0,0,400,20 | a=100,0,10,10 | b=50,0,10,10 | c=60,10,10,10 | d=50,10,10,10",
        },
        .{
            .what = "... spread, with margins",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:50px 60px;direction:rtl;justify-content:space-between;justify-items:end"><div t=a>A</div><div t=b>B</div><div t=c style="margin-left:auto">C</div></div>
            ,
            .browser = "g=0,0,400,20 | a=350,0,10,10 | b=0,0,10,10 | c=390,10,10,10",
        },
        .{
            .what = "... wider than its box",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:300px 300px;direction:rtl"><div t=a>A</div><div t=b>B</div></div>
            ,
            .browser = "g=0,0,400,10 | a=100,0,300,10 | b=-200,0,300,10",
        },
        .{
            .what = "written from the right down",
            .page =
            \\<div t=g style="display:grid;writing-mode:vertical-rl;grid-template-columns:20px 30px;grid-template-rows:40px 50px;width:100px;height:60px"><div t=a>A</div><div t=b>B</div><div t=c>C</div></div>
            ,
            .browser = "g=0,0,100,60 | a=60,0,40,20 | b=60,20,40,30 | c=10,0,50,20",
        },
        .{
            .what = "written from the left down",
            .page =
            \\<div t=g style="display:grid;writing-mode:vertical-lr;grid-template-columns:20px 30px;grid-template-rows:40px 50px;width:100px;height:60px;justify-items:end;align-items:center"><div t=a style="width:10px;height:5px"></div><div t=b style="width:10px;height:5px"></div><div t=c style="width:10px;height:5px"></div></div>
            ,
            .browser = "g=0,0,100,60 | a=15,15,10,5 | b=15,45,10,5 | c=60,15,10,5",
        },
        .{
            .what = "what a grid that is written from the right down scrolls to",
            .page =
            \\<div t=g style="display:grid;writing-mode:vertical-rl;overflow:auto;width:50px;height:40px;grid-template-columns:30px 30px;grid-template-rows:40px 40px"><div t=a style="">A</div><div t=b style="">A</div><div t=c style="">A</div></div>
            ,
            .browser = "g=0,0,50,40 | a=10,0,40,30 | b=10,30,40,30 | c=-30,0,40,30",
        },
        .{
            .what = "... and one that goes from right to left",
            .page =
            \\<div t=g style="display:grid;direction:rtl;overflow:auto;width:50px;height:40px;grid-template-columns:30px 30px;grid-template-rows:40px 40px"><div t=a style="">A</div><div t=b style="">A</div><div t=c style="">A</div></div>
            ,
            .browser = "g=0,0,50,40 | a=20,0,30,40 | b=-10,0,30,40 | c=20,40,30,40",
        },
    });
}

// By the text, and so in Firefox 162. Safari 27.3 has the same boxes in columns of a length, `auto` and `minmax(0, 1fr)`, and makes them as high as their row in
// those of `1fr` and `min-content`. Chrome 160 makes them as high as their row in every column, and as wide as the ratio makes that: 320px beside the neighbour
// of 180px, over which such a box lies and whose clicks it takes. The columns are as wide in all three.
test "a box with an aspect ratio that is not as wide as its column is as large as what is in it (CSS Grid 2 6.2; GitHub #1650)" {
    try test_page.expectBrowser(&.{
        .{
            .what = "with nothing in it there is nothing of it",
            .page =
            \\<div t=g style="display:grid;grid-template-rows:60px"><div t=a style="aspect-ratio:1;justify-self:start"></div></div>
            ,
            .browser = "g=0,0,400,60 | a=0,0,0,0",
        },
        .{
            .what = "at the start of its column it is as wide as its words, and as high as the ratio makes that",
            .page =
            \\<div t=g style="display:grid;grid-template-rows:60px"><div t=a style="aspect-ratio:1;justify-self:start">AA</div></div>
            ,
            .browser = "g=0,0,400,60 | a=0,0,20,20",
        },
        .{
            .what = "... but no lower than its words",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:200px;grid-template-rows:80px"><div t=a style="aspect-ratio:2/1;justify-self:start">A</div></div>
            ,
            .browser = "g=0,0,400,80 | a=0,0,10,10",
        },
        .{
            .what = "... in a row that it makes itself",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:200px"><div t=a style="aspect-ratio:2/1;justify-self:start">A</div></div>
            ,
            .browser = "g=0,0,400,10 | a=0,0,10,10",
        },
        .{
            .what = "... with a largest height",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:200px;grid-template-rows:80px"><div t=a style="aspect-ratio:2/1;justify-self:start;max-height:50px">A</div></div>
            ,
            .browser = "g=0,0,400,80 | a=0,0,10,10",
        },
        .{
            .what = "... higher than its row",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:200px;grid-template-rows:60px"><div t=a style="aspect-ratio:1;justify-self:start">AAAAAAAA</div></div>
            ,
            .browser = "g=0,0,400,60 | a=0,0,80,80",
        },
        .{
            .what = "... in a column that it makes",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:auto;justify-content:start;grid-template-rows:60px"><div t=a style="aspect-ratio:1;justify-self:start">AAAAAAAA</div></div>
            ,
            .browser = "g=0,0,400,60 | a=0,0,80,80",
        },
        .{
            .what = "... with a least width, which makes it higher than its row",
            .page =
            \\<div t=g style="display:grid;grid-template-rows:30px"><div t=a style="min-width:100px;margin-left:auto;aspect-ratio:2/1">A</div></div>
            ,
            .browser = "g=0,0,400,30 | a=300,0,100,50",
        },
        .{
            .what = "with automatic margins",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:200px;grid-template-rows:80px"><div t=a style="aspect-ratio:2/1;margin:0 auto">A</div></div>
            ,
            .browser = "g=0,0,400,80 | a=95,0,10,10",
        },
        .{
            .what = "squares in one row are as large as their words are long",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:repeat(3,100px);justify-items:center"><div t=a style="aspect-ratio:1">1</div><div t=b style="aspect-ratio:1">22</div><div t=c style="aspect-ratio:1">333</div></div>
            ,
            .browser = "g=0,0,400,30 | a=45,0,10,10 | b=140,0,20,20 | c=235,0,30,30",
        },
        .{
            .what = "beside a high neighbour it does not lie over that",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:200px 1fr"><div t=a style="aspect-ratio:16/9;justify-self:start">A</div><div t=b style="height:180px">B</div></div>
            ,
            .browser = "g=0,0,400,180 | a=0,0,10,10 | b=200,0,200,180",
        },
        .{
            .what = "a height in percent is one of its own, whatever is beside it",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:200px 1fr"><div t=a style="aspect-ratio:16/9;justify-self:start;height:100%">A</div><div t=b style="height:180px">B</div></div>
            ,
            .browser = "g=0,0,400,180 | a=0,0,320,180 | b=200,0,200,180",
        },
        .{
            .what = "the column that it is in is as wide as the height of its row makes it",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:min-content auto;justify-content:start"><div t=a style="aspect-ratio:2/1;justify-self:start">A</div><div t=b style="height:80px">A</div></div>
            ,
            .browser = "g=0,0,400,80 | a=0,0,10,10 | b=160,0,10,80",
        },
        .{
            .what = "... with automatic margins",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:auto auto;grid-template-rows:80px;justify-content:start"><div t=a style="aspect-ratio:2/1;margin:0 auto">A</div><div t=b style="">A</div></div>
            ,
            .browser = "g=0,0,400,80 | a=75,0,10,10 | b=160,0,10,80",
        },
        .{
            .what = "... and with nothing in it",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:auto 1fr"><div t=a style="aspect-ratio:1;justify-self:start"></div><div t=b style="height:60px">B</div></div>
            ,
            .browser = "g=0,0,400,60 | a=0,0,0,0 | b=60,0,340,60",
        },
    });
}

test "where Chrome 160, Firefox 162 and Safari 27.3 differ: these are Chrome's numbers, and what the text says of each" {
    try test_page.expectBrowser(&.{
        .{
            .what = "a box with an aspect ratio at the start of its column that says `align-self: stretch` is as high as its row, and its width is of that",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:min-content auto;justify-content:start"><div t=a style="aspect-ratio:2/1;justify-self:start;align-self:stretch">A</div><div t=b style="height:80px">A</div></div>
            ,
            .browser = "g=0,0,400,80 | a=0,0,160,80 | b=160,0,10,80",
        },
        .{
            .what = "a width that is stretched is held by no height (Firefox and Safari: 40 and 160px wide)",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:100px 100px;justify-items:stretch"><div t=a style="aspect-ratio:2/1;max-height:20px"></div><div t=b style="aspect-ratio:2/1;min-height:80px"></div></div>
            ,
            .browser = "g=0,0,400,80 | a=0,0,100,20 | b=100,0,100,80",
        },
        .{
            .what = "a column that is as wide as its longest word is no narrower for a largest height (Firefox and Safari: 40px)",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:auto auto;justify-content:start"><div t=a style="aspect-ratio:2/1;max-height:20px">AAAAAAAA</div><div t=b style="aspect-ratio:2/1;min-height:80px"></div></div>
            ,
            .browser = "g=0,0,400,80 | a=0,0,40,20 | b=80,0,160,80",
        },
        .{
            .what = "a picture that is as wide as its column makes a row as high as it is then (Firefox and Safari: 20px, and the picture lies over the next row or is pressed)",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:100px 100px"><canvas t=a width=40 height=20></canvas><canvas t=b width=40 height=20 style="justify-self:stretch"></canvas></div>
            ,
            .browser = "g=0,0,400,50 | a=0,0,40,20 | b=100,0,100,50",
        },
        .{
            .what = "a box with an aspect ratio that is stretched is as wide as its height makes it (Safari too; Firefox: 100px, and 10px)",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:100px 100px;grid-template-rows:80px"><div t=a style="aspect-ratio:2/1">A</div><div t=b style="aspect-ratio:2/1;align-self:stretch">B</div><div t=c style="aspect-ratio:2/1;align-self:stretch;justify-self:start">B</div></div>
            ,
            .browser = "g=0,0,400,90 | a=0,0,100,50 | b=100,0,160,80 | c=0,80,20,10",
        },
        .{
            .what = "a box with no line, half as high as a row of a size, by a baseline: its lower edge (Safari too; Firefox: its upper one)",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:auto auto;justify-content:start;align-items:baseline;grid-template-rows:50px"><div t=a style="width:20px;height:50%"></div><div t=b style="padding-top:20px;padding-bottom:12px">A</div></div>
            ,
            .browser = "g=0,0,400,50 | a=0,3,20,25 | b=20,0,10,42",
        },
        .{
            .what = "by the last line, with a height in percent: where the line is once the row has its height (Safari too, and so the next three; Firefox: where it was before)",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:auto auto;justify-content:start;align-items:last baseline"><div t=a style="width:20px;height:50%">A</div><div t=b style="padding-top:20px;padding-bottom:12px">A</div></div>
            ,
            .browser = "g=0,0,400,42 | a=0,20,20,21 | b=20,0,10,42",
        },
        .{
            .what = "... in a row of a size",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:auto auto;justify-content:start;align-items:last baseline;grid-template-rows:60px"><div t=a style="width:20px;height:50%">A</div><div t=b style="padding-top:20px;padding-bottom:12px">A</div></div>
            ,
            .browser = "g=0,0,400,60 | a=0,30,20,30 | b=20,10,10,42",
        },
        .{
            .what = "... with a least height in percent",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:auto auto;justify-content:start;align-items:last baseline"><div t=a style="width:20px;min-height:50%">A</div><div t=b style="padding-top:20px;padding-bottom:12px">A</div></div>
            ,
            .browser = "g=0,0,400,42 | a=0,20,20,21 | b=20,0,10,42",
        },
        .{
            .what = "a height of `stretch`, by a baseline",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:auto auto;align-items:baseline;justify-content:start"><div t=a style="width:20px;height:stretch">A</div><div t=b style="padding-top:20px">A</div></div>
            ,
            .browser = "g=0,0,400,30 | a=0,20,20,30 | b=20,0,10,30",
        },
        .{
            .what = "an item over two columns that scrolls counts for nothing",
            .page =
            \\<div t=g style="display:grid;width:min-content;grid-template-columns:auto auto"><div t=a style="grid-column:span 2;overflow:hidden">AAA BB</div><div t=b style="">A</div></div>
            ,
            .browser = "g=0,0,10,30 | a=0,0,10,20 | b=0,20,10,10",
        },
        .{
            .what = "a percentage of a height that is cut: of what is left",
            .page =
            \\<div t=g style="display:grid;grid-template-rows:50% auto;max-height:30px"><div t=a style="overflow:hidden">A<br>A<br>A</div><div t=b style="">B</div></div>
            ,
            .browser = "g=0,0,400,30 | a=0,0,400,15 | b=0,15,400,15",
        },
        .{
            .what = "... a gap",
            .page =
            \\<div t=g style="display:grid;row-gap:10%;max-height:30px"><div t=a style="overflow:hidden">A<br>A<br>A</div><div t=b style="">B</div></div>
            ,
            .browser = "g=0,0,400,30 | a=0,0,400,17 | b=0,20,400,10",
        },
        .{
            .what = "a box with an aspect ratio in a row of boxes in a grid",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:auto auto;justify-content:start"><div t=a style="display:flex"><div t=c style="aspect-ratio:2/1"></div><div t=d>D</div></div><div t=b style="height:80px">A</div></div>
            ,
            .browser = "g=0,0,400,80 | a=0,0,170,80 | c=0,0,160,80 | d=160,0,10,80 | b=170,0,10,80",
        },
        .{
            .what = "a span from no line",
            .page =
            \\<div t=g style="display:grid;position:relative;grid-template-columns:50px 60px 70px;grid-template-rows:20px 30px;padding:5px;border:1px solid;"><div t=a style="position:absolute;grid-column:auto / span 2;left:0;right:0">A</div></div>
            ,
            .browser = "g=0,0,400,62 | a=1,1,398,10",
        },
        .{
            .what = "a line of no column, the grid centred",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:repeat(auto-fit,50px);justify-content:center;position:relative;height:20px"><div t=a style="position:absolute;grid-column:1 / 2;left:0;right:0;top:0"></div></div>
            ,
            .browser = "g=0,0,400,20 | a=200,0,0,0",
        },
    });
}

test "a grid container is scrolled to the end of its tracks and of what is in them, from where its first column and its first row begin (CSS Grid 2 5.3, CSS Overflow 3 2.2, 2.3; GitHub #512)" {
    const item = "<div style=\"width:120px;height:100px\"></div>";
    const margins = "<div style=\"margin:6px;width:40px;height:50px\"></div>";
    const placed = "<div style=\"position:absolute;left:-30px;top:-20px;width:5px;height:5px\"></div><div style=\"position:absolute;left:100px;top:90px;width:5px;height:5px\"></div>";
    const empty = "<div></div>";
    const low = "<div style=\"height:10px;align-self:start\"></div><div style=\"height:10px;align-self:start\"></div>";
    const wide = "<div style=\"width:100px;height:10px\"></div>";
    // Its scrollWidth and scrollHeight, and the least and the largest scrollLeft and
    // scrollTop, in Chrome 160 and in Firefox 162. Where the two differ they say so: the
    // margin of an item at the end of its line is in there for Firefox, as in the text ("the
    // margin areas of grid item ... boxes"), and not for Chrome; and of a box that lies
    // wholly where nothing scrolls to, Firefox counts the other axis, Chrome and Crane none.
    const Row = struct { style: []const u8, holds: []const u8, of: [6]f64, chrome: ?[6]f64 = null, firefox: ?[6]f64 = null };
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var failed: usize = 0;
    for ([_]Row{
        .{ .style = "", .holds = item, .of = .{ 120, 100, 0, 70, 0, 60 } },
        .{ .style = "padding:3px 5px 7px 11px", .holds = item, .of = .{ 136, 110, 0, 70, 0, 60 } },
        .{ .style = "grid-template-columns:70px 80px;grid-template-rows:60px 50px", .holds = "", .of = .{ 150, 110, 0, 100, 0, 70 } },
        .{ .style = "grid-template-columns:20px 20px", .holds = margins, .of = .{ 52, 62, 0, 2, 0, 22 }, .chrome = .{ 50, 62, 0, 0, 0, 22 } },
        .{ .style = "position:relative", .holds = placed, .of = .{ 105, 95, 0, 55, 0, 55 } },
        .{ .style = "direction:rtl", .holds = item, .of = .{ 120, 100, -70, 0, 0, 60 } },
        .{ .style = "padding:3px 5px 7px 11px;direction:rtl", .holds = item, .of = .{ 136, 110, -70, 0, 0, 60 } },
        .{ .style = "grid-template-columns:70px 80px;grid-template-rows:60px 50px;direction:rtl", .holds = "", .of = .{ 150, 110, -100, 0, 0, 70 } },
        .{ .style = "grid-template-columns:20px 20px;direction:rtl", .holds = margins, .of = .{ 52, 62, -2, 0, 0, 22 }, .chrome = .{ 50, 62, 0, 0, 0, 22 } },
        .{ .style = "position:relative;direction:rtl", .holds = placed, .of = .{ 50, 40, 0, 0, 0, 0 }, .firefox = .{ 80, 95, -30, 0, 0, 55 } },
        .{ .style = "writing-mode:vertical-rl", .holds = item, .of = .{ 120, 100, -70, 0, 0, 60 } },
        .{ .style = "padding:3px 5px 7px 11px;writing-mode:vertical-rl", .holds = item, .of = .{ 136, 110, -70, 0, 0, 60 } },
        .{ .style = "grid-template-columns:70px 80px;grid-template-rows:60px 50px;writing-mode:vertical-rl", .holds = "", .of = .{ 110, 150, -60, 0, 0, 110 } },
        .{ .style = "grid-template-columns:20px 20px;writing-mode:vertical-rl", .holds = margins, .of = .{ 52, 62, -2, 0, 0, 22 }, .chrome = .{ 52, 56, -2, 0, 0, 16 } },
        .{ .style = "position:relative;writing-mode:vertical-rl", .holds = placed, .of = .{ 50, 40, 0, 0, 0, 0 }, .firefox = .{ 80, 95, -30, 0, 0, 55 } },
        .{ .style = "writing-mode:vertical-lr", .holds = item, .of = .{ 120, 100, 0, 70, 0, 60 } },
        .{ .style = "padding:3px 5px 7px 11px;writing-mode:vertical-lr", .holds = item, .of = .{ 136, 110, 0, 70, 0, 60 } },
        .{ .style = "grid-template-columns:70px 80px;grid-template-rows:60px 50px;writing-mode:vertical-lr", .holds = "", .of = .{ 110, 150, 0, 60, 0, 110 } },
        .{ .style = "grid-template-columns:20px 20px;writing-mode:vertical-lr", .holds = margins, .of = .{ 52, 62, 0, 2, 0, 22 }, .chrome = .{ 52, 56, 0, 2, 0, 16 } },
        .{ .style = "position:relative;writing-mode:vertical-lr", .holds = placed, .of = .{ 105, 95, 0, 55, 0, 55 } },
        .{ .style = "writing-mode:vertical-rl;direction:rtl", .holds = item, .of = .{ 120, 100, -70, 0, -60, 0 } },
        .{ .style = "padding:3px 5px 7px 11px;writing-mode:vertical-rl;direction:rtl", .holds = item, .of = .{ 136, 110, -70, 0, -60, 0 } },
        .{ .style = "grid-template-columns:70px 80px;grid-template-rows:60px 50px;writing-mode:vertical-rl;direction:rtl", .holds = "", .of = .{ 110, 150, -60, 0, -110, 0 } },
        .{ .style = "grid-template-columns:20px 20px;writing-mode:vertical-rl;direction:rtl", .holds = margins, .of = .{ 52, 62, -2, 0, -22, 0 }, .chrome = .{ 52, 56, -2, 0, -16, 0 } },
        .{ .style = "position:relative;writing-mode:vertical-rl;direction:rtl", .holds = placed, .of = .{ 80, 60, -30, 0, -20, 0 } },
        .{ .style = "writing-mode:vertical-lr;direction:rtl", .holds = item, .of = .{ 120, 100, 0, 70, -60, 0 } },
        .{ .style = "padding:3px 5px 7px 11px;writing-mode:vertical-lr;direction:rtl", .holds = item, .of = .{ 136, 110, 0, 70, -60, 0 } },
        .{ .style = "grid-template-columns:70px 80px;grid-template-rows:60px 50px;writing-mode:vertical-lr;direction:rtl", .holds = "", .of = .{ 110, 150, 0, 60, -110, 0 } },
        .{ .style = "grid-template-columns:20px 20px;writing-mode:vertical-lr;direction:rtl", .holds = margins, .of = .{ 52, 62, 0, 2, -22, 0 }, .chrome = .{ 52, 56, 0, 2, -16, 0 } },
        .{ .style = "position:relative;writing-mode:vertical-lr;direction:rtl", .holds = placed, .of = .{ 50, 40, 0, 0, 0, 0 }, .firefox = .{ 105, 60, 0, 55, -20, 0 } },
        .{ .style = "justify-content:center;align-content:center;grid-template-columns:100px;grid-template-rows:90px", .holds = empty, .of = .{ 75, 65, 0, 25, 0, 25 } },
        .{ .style = "justify-content:end;align-content:end;grid-template-columns:100px;grid-template-rows:90px", .holds = empty, .of = .{ 50, 40, 0, 0, 0, 0 } },
        .{ .style = "padding:10px;grid-template-columns:100px;grid-auto-rows:30px", .holds = low, .of = .{ 120, 80, 0, 50, 0, 20 } },
        .{ .style = "grid-template-columns:30px;grid-template-rows:20px;justify-items:end", .holds = wide, .of = .{ 50, 40, 0, 0, 0, 0 } },
    }) |row| {
        const html = try std.fmt.allocPrint(arena.allocator(), "<div t=s style=\"display:grid;overflow:auto;width:50px;height:40px;{s}\">{s}</div>", .{ row.style, row.holds });
        var page = try test_page.Page.init(html, "");
        defer page.deinit();
        const node: platform.LayoutNode = .{ .id = page.node("s") };
        _ = try page.bounds(node.id);
        const box = page.layout.layoutBox(TestTree.document, node).?;
        var is: [6]f64 = .{ box.scroll_width, box.scroll_height, 0, 0, 0, 0 };
        for ([_]f64{ -1e6, 1e6 }, 0..) |to, end| {
            page.layout.setScrollPosition(TestTree.document, node, .{ .x = to, .y = to }, .instant);
            const at = page.layout.scrollPosition(TestTree.document, node);
            is[2 + end] = at.x;
            is[4 + end] = at.y;
        }
        if (std.mem.eql(f64, &is, &row.of)) continue;
        failed += 1;
        std.debug.print("{s}\n    is   {any}\n    want {any}\n", .{ html, is, row.of });
    }
    if (failed != 0) return error.TestUnexpectedResult;
}

test "as many repeated tracks as there is room for in the largest size of a grid that is as wide as what is in it, less the paddings that are a part of that (CSS Grid 2 7.2.3.2, CSS Sizing 3 3.3)" {
    // (Chrome 160 and Firefox 162.)
    try test_page.expectBrowser(&.{
        .{
            .what = "rows",
            .page =
            \\<div t=c style="float:left;display:grid;grid-template-rows:repeat(auto-fill,20px);grid-auto-flow:column;max-height:50px;box-sizing:border-box;padding:10px"><div t=a style="width:50px;height:20px"></div><div t=b style="width:50px;height:20px"></div><div t=d style="width:50px;height:20px"></div></div>
            ,
            .browser = "c=0,0,170,40 | a=10,10,50,20 | b=60,10,50,20 | d=110,10,50,20",
        },
        .{
            .what = "columns",
            .page =
            \\<div t=c style="float:left;display:grid;grid-template-columns:repeat(auto-fill,50px);max-width:120px;box-sizing:border-box;padding:5px"><div t=a style="width:50px;height:20px"></div><div t=b style="width:50px;height:20px"></div><div t=d style="width:50px;height:20px"></div></div>
            ,
            .browser = "c=0,0,110,50 | a=5,5,50,20 | b=55,5,50,20 | d=5,25,50,20",
        },
    });
}

test "as many repeated tracks as its limits have room for: the largest is no less than the least, and one in percent is of what the grid is in (CSS Grid 2 7.2.3.2, CSS 2 10.4, 10.7)" {
    // (Chrome 160 and Firefox 162.)
    try test_page.expectBrowser(&.{
        .{
            .what = "rows, with a least height that is more than the largest",
            .page =
            \\<div t=g style="display:grid;grid-template-rows:repeat(auto-fill,20px);grid-auto-flow:column;max-height:30px;min-height:70px"><div t=a>A</div><div t=b>B</div><div t=d>D</div><div t=e>E</div></div>
            ,
            .browser = "g=0,0,400,70 | a=0,0,200,20 | b=0,20,200,20 | d=0,40,200,20 | e=200,0,200,20",
        },
        .{
            .what = "... and gaps",
            .page =
            \\<div t=g style="display:grid;grid-template-rows:repeat(auto-fill,20px);grid-auto-flow:column;max-height:30px;min-height:70px;row-gap:5px"><div t=a>A</div><div t=b>B</div><div t=d>D</div><div t=e>E</div></div>
            ,
            .browser = "g=0,0,400,70 | a=0,0,200,20 | b=0,25,200,20 | d=0,50,200,20 | e=200,0,200,20",
        },
        .{
            .what = "... of which the least is in percent",
            .page =
            \\<div style="height:100px"><div t=g style="display:grid;grid-template-rows:repeat(auto-fill,20px);grid-auto-flow:column;min-height:50%;max-height:30px"><div t=a>A</div><div t=b>B</div><div t=d>D</div><div t=e>E</div></div></div>
            ,
            .browser = "g=0,0,400,50 | a=0,0,200,20 | b=0,20,200,20 | d=200,0,200,20 | e=200,20,200,20",
        },
        .{
            .what = "a largest height in percent",
            .page =
            \\<div style="height:100px"><div t=g style="display:grid;grid-template-rows:repeat(auto-fill,20px);grid-auto-flow:column;max-height:50%"><div t=a>A</div><div t=b>B</div><div t=d>D</div><div t=e>E</div></div></div>
            ,
            .browser = "g=0,0,400,40 | a=0,0,200,20 | b=0,20,200,20 | d=200,0,200,20 | e=200,20,200,20",
        },
        .{
            .what = "a least height in percent",
            .page =
            \\<div style="height:100px"><div t=g style="display:grid;grid-template-rows:repeat(auto-fill,20px);grid-auto-flow:column;min-height:50%"><div t=a>A</div><div t=b>B</div><div t=d>D</div><div t=e>E</div></div></div>
            ,
            .browser = "g=0,0,400,60 | a=0,0,200,20 | b=0,20,200,20 | d=0,40,200,20 | e=200,0,200,20",
        },
        .{
            .what = "... of nothing that is known",
            .page =
            \\<div t=g style="display:grid;grid-template-rows:repeat(auto-fill,20px);grid-auto-flow:column;max-height:50%"><div t=a>A</div><div t=b>B</div><div t=d>D</div><div t=e>E</div></div>
            ,
            .browser = "g=0,0,400,20 | a=0,0,100,20 | b=100,0,100,20 | d=200,0,100,20 | e=300,0,100,20",
        },
        .{
            .what = "a grid that floats, with a largest width in percent",
            .page =
            \\<div t=g style="float:left;display:grid;grid-template-columns:repeat(auto-fill,50px);max-width:50%"><div t=a>A</div><div t=b>B</div><div t=d>D</div><div t=e>E</div><div t=f>F</div></div>
            ,
            .browser = "g=0,0,200,20 | a=0,0,50,10 | b=50,0,50,10 | d=100,0,50,10 | e=150,0,50,10 | f=0,10,50,10",
        },
        .{
            .what = "... and one that is as wide as its contents",
            .page =
            \\<div t=g style="display:grid;width:min-content;grid-template-columns:repeat(auto-fill,50px);max-width:50%"><div t=a>A</div><div t=b>B</div><div t=d>D</div><div t=e>E</div><div t=f>F</div></div>
            ,
            .browser = "g=0,0,200,20 | a=0,0,50,10 | b=50,0,50,10 | d=100,0,50,10 | e=150,0,50,10 | f=0,10,50,10",
        },
        .{
            .what = "... in a box that floats",
            .page =
            \\<div t=o style="float:left"><div t=g style="display:grid;grid-template-columns:repeat(auto-fill,50px);max-width:50%"><div t=a>A</div><div t=b>B</div><div t=d>D</div><div t=e>E</div><div t=f>F</div></div></div>
            ,
            .browser = "o=0,0,50,50 | g=0,0,25,50 | a=0,0,50,10 | b=0,10,50,10 | d=0,20,50,10 | e=0,30,50,10 | f=0,40,50,10",
        },
        .{
            .what = "... in the area of another grid: its height",
            .page =
            \\<div t=o style="display:grid;height:100px;grid-template-columns:200px"><div t=g style="display:grid;align-self:start;grid-template-rows:repeat(auto-fill,20px);grid-auto-flow:column;max-height:50%"><div t=a>A</div><div t=b>B</div><div t=d>D</div><div t=e>E</div></div></div>
            ,
            .browser = "o=0,0,400,100 | g=0,0,200,40 | a=0,0,100,20 | b=0,20,100,20 | d=100,0,100,20 | e=100,20,100,20",
        },
        .{
            .what = "... and its width",
            .page =
            \\<div t=o style="display:grid;height:100px;grid-template-columns:200px"><div t=g style="display:grid;justify-self:start;grid-template-columns:repeat(auto-fill,50px);max-width:50%"><div t=a>A</div><div t=b>B</div><div t=d>D</div><div t=e>E</div></div></div>
            ,
            .browser = "o=0,0,400,100 | g=0,0,100,100 | a=0,0,50,50 | b=50,0,50,50 | d=0,50,50,50 | e=50,50,50,50",
        },
    });
}

test "what an item that is aligned by its baseline is moved by is a part of the least that it takes of a row (CSS Grid 2 12.5 step 1)" {
    // (Chrome 160. Firefox 162 has a row 100 px high in the second one, and 5 px more where the last lines are aligned. The two with a least height are
    // Firefox's: Chrome does not count there what the item is moved by, 30 and 60 px, and it goes past its row.)
    try test_page.expectBrowser(&.{
        .{
            .what = "a row that is to be 0 high at the most",
            .page =
            \\<div t=g style="display:grid;position:relative;font-size:0;height:0;width:0;grid-template-columns:50px 50px;align-items:baseline;grid-template-rows:minmax(auto,0px)"><div t=a style="padding-top:25px"><span style="display:inline-block;width:25px;height:25px;vertical-align:bottom"></span></div><div t=b style="padding-bottom:25px"><span style="display:inline-block;width:25px;height:25px;vertical-align:top"></span></div><div t=z style="position:absolute;left:0;right:0;top:0;bottom:0;grid-column:1/3;grid-row:1/2"></div></div>
            ,
            .browser = "g=0,0,0,0 | a=0,0,50,50 | b=50,50,50,50 | z=0,0,100,75",
        },
        .{
            .what = "60",
            .page =
            \\<div t=g style="display:grid;position:relative;font-size:0;height:0;width:0;grid-template-columns:50px 50px;align-items:baseline;grid-template-rows:minmax(auto,60px)"><div t=a style="padding-top:25px"><span style="display:inline-block;width:25px;height:25px;vertical-align:bottom"></span></div><div t=b style="padding-bottom:25px"><span style="display:inline-block;width:25px;height:25px;vertical-align:top"></span></div><div t=z style="position:absolute;left:0;right:0;top:0;bottom:0;grid-column:1/3;grid-row:1/2"></div></div>
            ,
            .browser = "g=0,0,0,0 | a=0,0,50,50 | b=50,50,50,50 | z=0,0,100,75",
        },
        .{
            .what = "as high as its items",
            .page =
            \\<div t=g style="display:grid;position:relative;font-size:0;height:0;width:0;grid-template-columns:50px 50px;align-items:baseline;grid-template-rows:auto"><div t=a style="padding-top:25px"><span style="display:inline-block;width:25px;height:25px;vertical-align:bottom"></span></div><div t=b style="padding-bottom:25px"><span style="display:inline-block;width:25px;height:25px;vertical-align:top"></span></div><div t=z style="position:absolute;left:0;right:0;top:0;bottom:0;grid-column:1/3;grid-row:1/2"></div></div>
            ,
            .browser = "g=0,0,0,0 | a=0,0,50,50 | b=50,50,50,50 | z=0,0,100,100",
        },
        .{
            .what = "margins",
            .page =
            \\<div t=g style="display:grid;position:relative;font-size:0;grid-template-columns:50px 50px;align-items:baseline;grid-template-rows:minmax(auto,30px)"><div t=a style="padding-top:25px"><span style="display:inline-block;width:25px;height:25px;vertical-align:bottom"></span></div><div t=b style="padding-bottom:25px;margin:3px 0 4px"><span style="display:inline-block;width:25px;height:25px;vertical-align:top"></span></div><div t=z style="position:absolute;left:0;right:0;top:0;bottom:0;grid-column:1/3;grid-row:1/2"></div></div>
            ,
            .browser = "g=0,0,400,79 | a=0,0,50,50 | b=50,50,50,50 | z=0,0,100,79",
        },
        .{
            .what = "the last baseline",
            .page =
            \\<div t=g style="display:grid;position:relative;font-size:0;grid-template-columns:50px 50px;align-items:last baseline;grid-template-rows:minmax(auto,30px)"><div t=a style="padding-top:25px"><span style="display:inline-block;width:25px;height:25px;vertical-align:bottom"></span></div><div t=b style="padding-bottom:25px;"><span style="display:inline-block;width:25px;height:25px;vertical-align:top"></span></div><div t=z style="position:absolute;left:0;right:0;top:0;bottom:0;grid-column:1/3;grid-row:1/2"></div></div>
            ,
            .browser = "g=0,0,400,75 | a=0,-25,50,50 | b=50,25,50,50 | z=0,0,100,75",
        },
        .{
            .what = "... and margins",
            .page =
            \\<div t=g style="display:grid;position:relative;font-size:0;grid-template-columns:50px 50px;align-items:last baseline;grid-template-rows:minmax(auto,30px)"><div t=a style="padding-top:25px"><span style="display:inline-block;width:25px;height:25px;vertical-align:bottom"></span></div><div t=b style="padding-bottom:25px;margin:3px 0 4px"><span style="display:inline-block;width:25px;height:25px;vertical-align:top"></span></div><div t=z style="position:absolute;left:0;right:0;top:0;bottom:0;grid-column:1/3;grid-row:1/2"></div></div>
            ,
            .browser = "g=0,0,400,79 | a=0,-25,50,50 | b=50,25,50,50 | z=0,0,100,79",
        },
        .{
            .what = "a least height of 0",
            .page =
            \\<div t=g style="display:grid;position:relative;font-size:0;grid-template-columns:50px 50px;align-items:baseline;grid-template-rows:minmax(auto,30px)"><div t=a style="padding-top:25px"><span style="display:inline-block;width:25px;height:25px;vertical-align:bottom"></span></div><div t=b style="padding-bottom:25px;min-height:0"><span style="display:inline-block;width:25px;height:25px;vertical-align:top"></span></div><div t=z style="position:absolute;left:0;right:0;top:0;bottom:0;grid-column:1/3;grid-row:1/2"></div></div>
            ,
            .browser = "g=0,0,400,75 | a=0,0,50,50 | b=50,50,50,50 | z=0,0,100,75",
        },
        .{
            .what = "a least height",
            .page =
            \\<div t=g style="display:grid;position:relative;font-size:0;grid-template-columns:50px 50px;align-items:baseline;grid-template-rows:minmax(auto,30px)"><div t=a style="padding-top:25px"><span style="display:inline-block;width:25px;height:25px;vertical-align:bottom"></span></div><div t=b style="padding-bottom:25px;min-height:60px;box-sizing:border-box"><span style="display:inline-block;width:25px;height:25px;vertical-align:top"></span></div><div t=z style="position:absolute;left:0;right:0;top:0;bottom:0;grid-column:1/3;grid-row:1/2"></div></div>
            ,
            .browser = "g=0,0,400,110 | a=0,0,50,50 | b=50,50,50,60 | z=0,0,100,110",
        },
    });
}

test "a grid that is as wide as what is in it and whose items go down its columns: as many of those as its rows make, which are as many as its height has room for (CSS Grid 2 5.2, 7.2.3.2)" {
    // (Chrome 160 and Firefox 162.)
    try test_page.expectBrowser(&.{
        .{
            .what = "a height of one that floats",
            .page =
            \\<div t=o style="height:100px"><div t=g style="display:grid;float:left;grid-template-rows:repeat(auto-fill,20px);grid-auto-flow:column;height:70px"><div t=a>A</div><div t=b>B</div><div t=d>D</div><div t=e>E</div><div t=f>F</div></div></div>
            ,
            .browser = "o=0,0,400,100 | g=0,0,20,70 | a=0,0,10,20 | b=0,20,10,20 | d=0,40,10,20 | e=10,0,10,20 | f=10,20,10,20",
        },
        .{
            .what = "a height of an inline one",
            .page =
            \\<div t=o style="height:100px"><div t=g style="display:inline-grid;grid-template-rows:repeat(auto-fill,20px);grid-auto-flow:column;height:70px"><div t=a>A</div><div t=b>B</div><div t=d>D</div><div t=e>E</div><div t=f>F</div></div></div>
            ,
            .browser = "o=0,0,400,100 | g=0,0,20,70 | a=0,0,10,20 | b=0,20,10,20 | d=0,40,10,20 | e=10,0,10,20 | f=10,20,10,20",
        },
        .{
            .what = "one with paddings in it of one that is absolutely positioned",
            .page =
            \\<div t=o style="height:100px"><div t=g style="display:grid;position:absolute;grid-template-rows:repeat(auto-fill,20px);grid-auto-flow:column;height:70px;box-sizing:border-box;padding:10px"><div t=a>A</div><div t=b>B</div><div t=d>D</div><div t=e>E</div><div t=f>F</div></div></div>
            ,
            .browser = "o=0,0,400,100 | g=0,0,50,70 | a=10,10,10,20 | b=10,30,10,20 | d=20,10,10,20 | e=20,30,10,20 | f=30,10,10,20",
        },
        .{
            .what = "a largest height of one that floats",
            .page =
            \\<div t=o style="height:100px"><div t=g style="display:grid;float:left;grid-template-rows:repeat(auto-fill,20px);grid-auto-flow:column;max-height:70px"><div t=a>A</div><div t=b>B</div><div t=d>D</div><div t=e>E</div><div t=f>F</div></div></div>
            ,
            .browser = "o=0,0,400,100 | g=0,0,20,60 | a=0,0,10,20 | b=0,20,10,20 | d=0,40,10,20 | e=10,0,10,20 | f=10,20,10,20",
        },
        .{
            .what = "a least height of an inline one",
            .page =
            \\<div t=o style="height:100px"><div t=g style="display:inline-grid;grid-template-rows:repeat(auto-fill,20px);grid-auto-flow:column;min-height:50px"><div t=a>A</div><div t=b>B</div><div t=d>D</div><div t=e>E</div><div t=f>F</div></div></div>
            ,
            .browser = "o=0,0,400,100 | g=0,0,20,60 | a=0,0,10,20 | b=0,20,10,20 | d=0,40,10,20 | e=10,0,10,20 | f=10,20,10,20",
        },
        .{
            .what = "a height in percent of one that floats",
            .page =
            \\<div t=o style="height:100px"><div t=g style="display:grid;float:left;grid-template-rows:repeat(auto-fill,20px);grid-auto-flow:column;height:50%"><div t=a>A</div><div t=b>B</div><div t=d>D</div><div t=e>E</div><div t=f>F</div></div></div>
            ,
            .browser = "o=0,0,400,100 | g=0,0,30,50 | a=0,0,10,20 | b=0,20,10,20 | d=10,0,10,20 | e=10,20,10,20 | f=20,0,10,20",
        },
        .{
            .what = "a height in percent of a stretched item",
            .page =
            \\<div t=o style="display:flex;height:100px"><div t=g style="display:grid;grid-template-rows:repeat(auto-fill,20px);grid-auto-flow:column;height:50%"><div t=a>A</div><div t=b>B</div><div t=d>D</div><div t=e>E</div><div t=f>F</div></div></div>
            ,
            .browser = "o=0,0,400,100 | g=0,0,30,50 | a=0,0,10,20 | b=0,20,10,20 | d=10,0,10,20 | e=10,20,10,20 | f=20,0,10,20",
        },
        .{
            .what = "a largest height in percent of one that floats",
            .page =
            \\<div t=o style="height:100px"><div t=g style="display:grid;float:left;grid-template-rows:repeat(auto-fill,20px);grid-auto-flow:column;max-height:50%"><div t=a>A</div><div t=b>B</div><div t=d>D</div><div t=e>E</div><div t=f>F</div></div></div>
            ,
            .browser = "o=0,0,400,100 | g=0,0,30,40 | a=0,0,10,20 | b=0,20,10,20 | d=10,0,10,20 | e=10,20,10,20 | f=20,0,10,20",
        },
        .{
            .what = "a largest height in percent of an item at the start of its line",
            .page =
            \\<div t=o style="display:flex;height:100px;align-items:flex-start"><div t=g style="display:grid;grid-template-rows:repeat(auto-fill,20px);grid-auto-flow:column;max-height:50%"><div t=a>A</div><div t=b>B</div><div t=d>D</div><div t=e>E</div><div t=f>F</div></div></div>
            ,
            .browser = "o=0,0,400,100 | g=0,0,30,40 | a=0,0,10,20 | b=0,20,10,20 | d=10,0,10,20 | e=10,20,10,20 | f=20,0,10,20",
        },
        .{
            .what = "a least height in percent of an inline one",
            .page =
            \\<div t=o style="height:100px"><div t=g style="display:inline-grid;grid-template-rows:repeat(auto-fill,20px);grid-auto-flow:column;min-height:50%"><div t=a>A</div><div t=b>B</div><div t=d>D</div><div t=e>E</div><div t=f>F</div></div></div>
            ,
            .browser = "o=0,0,400,100 | g=0,0,20,60 | a=0,0,10,20 | b=0,20,10,20 | d=0,40,10,20 | e=10,0,10,20 | f=10,20,10,20",
        },
        .{
            .what = "a least height in percent of one that floats",
            .page =
            \\<div t=o style="height:100px"><div t=g style="display:grid;float:left;grid-template-rows:repeat(auto-fill,20px);grid-auto-flow:column;min-height:50%"><div t=a>A</div><div t=b>B</div><div t=d>D</div><div t=e>E</div><div t=f>F</div></div></div>
            ,
            .browser = "o=0,0,400,100 | g=0,0,20,60 | a=0,0,10,20 | b=0,20,10,20 | d=0,40,10,20 | e=10,0,10,20 | f=10,20,10,20",
        },
        .{
            .what = "a height of one in a box that is as wide as its contents",
            .page =
            \\<div t=o style="float:left"><div t=p style="height:80px"><div t=g style="display:grid;grid-template-rows:repeat(auto-fill,20px);grid-auto-flow:column;height:70px"><div t=a>A</div><div t=b>B</div><div t=d>D</div><div t=e>E</div><div t=f>F</div></div></div></div>
            ,
            .browser = "o=0,0,20,80 | p=0,0,20,80 | g=0,0,20,70 | a=0,0,10,20 | b=0,20,10,20 | d=0,40,10,20 | e=10,0,10,20 | f=10,20,10,20",
        },
    });
}

test "a field, a box to tick and any other control is as large as its area, as an element is and no picture (CSS Grid 2 6.2)" {
    // (Chrome 160 and Firefox 162.)
    try test_page.expectBrowser(&.{
        .{
            .what = "a field",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:200px;grid-template-rows:80px"><input t=a style="margin:0;padding:0;border:0;width:auto;height:auto"></div>
            ,
            .browser = "g=0,0,400,80 | a=0,0,200,80",
        },
        .{
            .what = "a box to tick",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:200px;grid-template-rows:80px"><input t=a type=checkbox style="margin:0;padding:0;border:0;width:auto;height:auto"></div>
            ,
            .browser = "g=0,0,400,80 | a=0,0,200,80",
        },
        .{
            .what = "one of several",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:200px;grid-template-rows:80px"><input t=a type=radio style="margin:0;padding:0;border:0;width:auto;height:auto"></div>
            ,
            .browser = "g=0,0,400,80 | a=0,0,200,80",
        },
        .{
            .what = "a slider",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:200px;grid-template-rows:80px"><input t=a type=range style="margin:0;padding:0;border:0;width:auto;height:auto"></div>
            ,
            .browser = "g=0,0,400,80 | a=0,0,200,80",
        },
        .{
            .what = "a date",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:200px;grid-template-rows:80px"><input t=a type=date style="margin:0;padding:0;border:0;width:auto;height:auto"></div>
            ,
            .browser = "g=0,0,400,80 | a=0,0,200,80",
        },
        .{
            .what = "a file",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:200px;grid-template-rows:80px"><input t=a type=file style="margin:0;padding:0;border:0;width:auto;height:auto"></div>
            ,
            .browser = "g=0,0,400,80 | a=0,0,200,80",
        },
        .{
            .what = "a color",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:200px;grid-template-rows:80px"><input t=a type=color style="margin:0;padding:0;border:0;width:auto;height:auto"></div>
            ,
            .browser = "g=0,0,400,80 | a=0,0,200,80",
        },
        .{
            .what = "a button",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:200px;grid-template-rows:80px"><input t=a type=button value=B style="margin:0;padding:0;border:0;width:auto;height:auto"></div>
            ,
            .browser = "g=0,0,400,80 | a=0,0,200,80",
        },
        .{
            .what = "a text of several lines",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:200px;grid-template-rows:80px"><textarea t=a style="margin:0;padding:0;border:0;width:auto;height:auto"></textarea></div>
            ,
            .browser = "g=0,0,400,80 | a=0,0,200,80",
        },
        .{
            .what = "a list of choices",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:200px;grid-template-rows:80px"><select t=a style="margin:0;padding:0;border:0;width:auto;height:auto"></select></div>
            ,
            .browser = "g=0,0,400,80 | a=0,0,200,80",
        },
        .{
            .what = "a gauge",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:200px;grid-template-rows:80px"><meter t=a style="margin:0;padding:0;border:0;width:auto;height:auto"></meter></div>
            ,
            .browser = "g=0,0,400,80 | a=0,0,200,80",
        },
        .{
            .what = "how far it is",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:200px;grid-template-rows:80px"><progress t=a style="margin:0;padding:0;border:0;width:auto;height:auto"></progress></div>
            ,
            .browser = "g=0,0,400,80 | a=0,0,200,80",
        },
        .{
            .what = "a button element",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:200px;grid-template-rows:80px"><button t=a style="margin:0;padding:0;border:0;width:auto;height:auto"></button></div>
            ,
            .browser = "g=0,0,400,80 | a=0,0,200,80",
        },
        .{
            .what = "a field beside a higher item",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:1fr 1fr"><input t=a style="margin:0;padding:0;border:0;width:auto;height:auto;min-width:0"><div t=b style="height:50px"></div></div>
            ,
            .browser = "g=0,0,400,50 | a=0,0,200,50 | b=200,0,200,50",
        },
        .{
            .what = "... within its largest height, with margins",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:1fr 1fr"><input t=a style="margin:0;padding:0;border:0;width:auto;height:auto;min-width:0;margin:5px 10px;max-height:30px;box-sizing:border-box;padding:3px"><div t=b style="height:50px"></div></div>
            ,
            .browser = "g=0,0,400,50 | a=10,5,180,30 | b=200,0,200,50",
        },
        .{
            .what = "a field at the start of its area, within its least width",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:200px;grid-template-rows:80px"><input t=a style="margin:0;padding:0;border:0;width:auto;height:auto;justify-self:start;min-width:90px;width:0"></div>
            ,
            .browser = "g=0,0,400,80 | a=0,0,90,80",
        },
        .{
            .what = "a text of several lines there",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:200px;grid-template-rows:80px"><textarea t=a style="margin:0;padding:0;border:0;width:auto;height:auto;justify-self:start;min-width:90px;width:0"></textarea></div>
            ,
            .browser = "g=0,0,400,80 | a=0,0,90,80",
        },
    });
}

test "a drawing that has a ratio and no size is as wide as its area, and one that is stretched as high (CSS Grid 2 6.2, CSS 2 10.3.2)" {
    // (Chrome 160 and Firefox 162.)
    try test_page.expectBrowser(&.{
        .{
            .what = "as wide as its area",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:200px;grid-template-rows:80px"><svg t=a viewBox="0 0 40 20" style=""></svg><div t=b>B</div></div>
            ,
            .browser = "g=0,0,400,90 | a=0,0,200,100 | b=0,80,200,10",
        },
        .{
            .what = "... in the middle, past the edges",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:200px;grid-template-rows:80px"><svg t=a viewBox="0 0 40 20" style="justify-self:center;align-self:center"></svg><div t=b>B</div></div>
            ,
            .browser = "g=0,0,400,90 | a=0,-10,200,100 | b=0,80,200,10",
        },
        .{
            .what = "as high as it is",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:200px;grid-template-rows:80px"><svg t=a viewBox="0 0 40 20" style="align-self:stretch"></svg><div t=b>B</div></div>
            ,
            .browser = "g=0,0,400,90 | a=0,0,160,80 | b=0,80,200,10",
        },
        .{
            .what = "as wide and as high",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:200px;grid-template-rows:80px"><svg t=a viewBox="0 0 40 20" style="justify-self:stretch;align-self:stretch"></svg><div t=b>B</div></div>
            ,
            .browser = "g=0,0,400,90 | a=0,0,200,80 | b=0,80,200,10",
        },
        .{
            .what = "nothing in a column that it is to make",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:auto;justify-content:start"><svg t=a viewBox="0 0 40 20" style=""></svg><div t=b>B</div></div>
            ,
            .browser = "g=0,0,400,15 | a=0,0,10,5 | b=0,5,10,10",
        },
        .{
            .what = "half of a grid",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:1fr 1fr"><svg t=a viewBox="0 0 40 20" style=""></svg><div t=b>B</div></div>
            ,
            .browser = "g=0,0,400,100 | a=0,0,200,100 | b=200,0,200,100",
        },
        .{
            .what = "one with a width of its own",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:1fr 1fr"><svg t=a viewBox="0 0 40 20" width=60 style=""></svg><div t=b>B</div></div>
            ,
            .browser = "g=0,0,400,30 | a=0,0,60,30 | b=200,0,200,30",
        },
        .{
            .what = "... no wider than its area",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:1fr 1fr"><svg t=a viewBox="0 0 40 20" width=60 style="max-width:100%;height:auto"></svg><div t=b>B</div></div>
            ,
            .browser = "g=0,0,400,30 | a=0,0,60,30 | b=200,0,200,30",
        },
        .{
            .what = "a column as wide as the drawing says that it is",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:auto;justify-content:start"><svg t=a viewBox="0 0 40 20" width=60 style="width:100%"></svg><div t=b>B</div></div>
            ,
            .browser = "g=0,0,400,40 | a=0,0,60,30 | b=0,30,60,10",
        },
        .{
            .what = "a row that is no higher than the grid, since what is cut off may be less",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:repeat(2,minmax(0,1fr));grid-template-rows:auto 1fr;height:90px"><svg t=a viewBox="0 0 40 20" style=""></svg><div t=b>B</div></div>
            ,
            .browser = "g=0,0,400,90 | a=0,0,200,100 | b=200,0,200,90",
        },
    });
}

test "a grid that is a size container is no wider for what is in it, though a limit in percent says how many columns it has (CSS Contain 2 3.2, CSS Grid 2 7.2.3.2)" {
    // (Chrome 160 and Firefox 162.)
    try test_page.expectBrowser(&.{
        .{
            .what = "its width alone",
            .page =
            \\<div t=g style="display:grid;contain:inline-size;grid-template-columns:repeat(auto-fill,minmax(50px,auto));min-width:max-content;max-width:50%"><div t=a style="width:300px;height:10px"></div></div>
            ,
            .browser = "g=0,0,200,10 | a=0,0,300,10",
        },
        .{
            .what = "both of its sizes",
            .page =
            \\<div t=g style="display:grid;contain:size;grid-template-columns:repeat(auto-fill,minmax(50px,auto));min-width:max-content;max-width:50%"><div t=a style="width:300px;height:10px"></div></div>
            ,
            .browser = "g=0,0,200,0 | a=0,0,300,10",
        },
    });
}

test "an item whose size is `stretch` fills its area, and one in an area whose size nobody knows yet is as large as if nothing were said (CSS Sizing 4 4.2, CSS Grid 2 6.2)" {
    // (Chrome 160 and Safari 27.3; Firefox 162 knows no `stretch`.)
    try test_page.expectBrowser(&.{
        .{
            .what = "both sizes, in an area of a size",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:200px;grid-template-rows:80px"><div t=a style="width:stretch;height:stretch">AA BB</div><div t=b>B</div></div>
            ,
            .browser = "g=0,0,400,90 | a=0,0,200,80 | b=0,80,200,10",
        },
        .{
            .what = "... less its margins, its border and its padding",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:200px;grid-template-rows:80px"><div t=a style="height:stretch;margin:5px 10px;padding:3px;border:1px solid">AA BB</div><div t=b>B</div></div>
            ,
            .browser = "g=0,0,400,90 | a=10,5,180,70 | b=0,80,200,10",
        },
        .{
            .what = "... whatever `align-self` says",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:200px;grid-template-rows:80px"><div t=a style="align-self:start;height:stretch">AA BB</div><div t=b>B</div></div>
            ,
            .browser = "g=0,0,400,90 | a=0,0,200,80 | b=0,80,200,10",
        },
        .{
            .what = "no wider than the area",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:200px;grid-template-rows:80px"><div t=a style="width:300px;max-width:stretch">AA BB</div><div t=b>B</div></div>
            ,
            .browser = "g=0,0,400,90 | a=0,0,200,80 | b=0,80,200,10",
        },
        .{
            .what = "a picture that is as wide as the area, less its margins, and as high as its ratio says",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:200px;grid-template-rows:80px"><canvas t=a width=40 height=20 style="width:stretch;margin:5px 10px"></canvas><div t=b>B</div></div>
            ,
            .browser = "g=0,0,400,90 | a=10,5,180,90 | b=0,80,200,10",
        },
        .{
            .what = "a row that has its height from the item",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:1fr 1fr"><div t=a style="height:stretch;margin:5px 10px;padding:3px;border:1px solid">AA BB</div><div t=b>B</div></div>
            ,
            .browser = "g=0,0,400,28 | a=10,5,180,18 | b=200,0,200,28",
        },
        .{
            .what = "as a least size it is more than a largest one, as any other is",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:100px 100px 100px;grid-template-rows:42px"><div t=a style="min-height:stretch;max-height:10px">AA BB</div><div t=b style="min-width:stretch;max-width:10px;height:stretch;min-height:stretch;max-height:fit-content">AA BB</div><div t=c style="width:stretch;min-width:stretch;max-width:10px;margin:2px;padding:3px;border:1px solid">AA BB</div></div>
            ,
            .browser = "g=0,0,400,42 | a=0,0,100,42 | b=100,0,100,42 | c=202,2,96,38",
        },
        .{
            .what = "where nothing says how high the area is there is no largest height",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:auto;justify-content:start"><div t=a style="height:200px;max-height:stretch">AA BB</div><div t=b>B</div></div>
            ,
            .browser = "g=0,0,400,210 | a=0,0,50,200 | b=0,200,50,10",
        },
        .{
            .what = "at the top of a row that has its height from what is in it",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:minmax(0,1fr) auto;grid-template-rows:auto 1fr;height:120px"><div t=a style="align-self:start;height:stretch">AA BB</div><div t=b>B</div></div>
            ,
            .browser = "g=0,0,400,120 | a=0,0,390,10 | b=390,0,10,10",
        },
    });
}

test "an item that is as high as its area, as far as its contents let it be, and stands by its baseline: the row has a size, and how high the contents are is asked first (Refs #512, Refs #1395)" {
    // (Chrome 160, and Safari 27.3 but for the second, which it holds to its row, and the last, where both stand at the end of the row and the higher one
    // sticks out of it. Firefox 162 knows no `stretch`.)
    try test_page.expectBrowser(&.{
        .{
            .what = "higher than its row, by its contents",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:50px 50px;grid-template-rows:20px"><div t=a style="align-self:baseline;height:stretch;min-height:fit-content">AA BB CC DD EE FF</div><div t=b style="align-self:baseline;padding-top:8px">B</div></div>
            ,
            .browser = "g=0,0,400,20 | a=0,8,50,30 | b=50,0,50,18",
        },
        .{
            .what = "... that are called the least ones",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:50px 50px;grid-template-rows:20px"><div t=a style="align-self:baseline;height:stretch;min-height:min-content">AA BB CC DD EE FF</div><div t=b style="align-self:baseline;padding-top:8px">B</div></div>
            ,
            .browser = "g=0,0,400,20 | a=0,8,50,30 | b=50,0,50,18",
        },
        .{
            .what = "no higher than its contents",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:50px 50px;grid-template-rows:80px"><div t=a style="align-self:baseline;height:stretch;max-height:max-content">AA BB CC DD EE FF</div><div t=b style="align-self:baseline;padding-top:8px">B</div></div>
            ,
            .browser = "g=0,0,400,80 | a=0,8,50,30 | b=50,0,50,18",
        },
        .{
            .what = "by its last line, with margins, a border and a padding",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:50px 50px;grid-template-rows:80px"><div t=a style="align-self:last baseline;height:stretch;max-height:fit-content;margin:2px;padding:1px;border:1px solid">AA BB CC DD EE FF</div><div t=b style="align-self:last baseline;padding-bottom:8px">B</div></div>
            ,
            .browser = "g=0,0,400,80 | a=2,10,46,64 | b=50,62,50,18",
        },
        .{
            .what = "a picture no lower than it is of itself",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:50px 50px;grid-template-rows:80px"><canvas t=a width=40 height=100 style="align-self:last baseline;height:stretch;min-height:fit-content"></canvas><div t=b style="align-self:last baseline;padding-bottom:8px">B</div></div>
            ,
            .browser = "g=0,0,400,80 | a=0,-30,40,100 | b=50,62,50,18",
        },
        .{
            .what = "a picture no higher than it is of itself",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:50px 50px;grid-template-rows:80px"><canvas t=a width=40 height=20 style="align-self:last baseline;height:stretch;max-height:fit-content"></canvas><div t=b style="align-self:last baseline;padding-bottom:8px">B</div></div>
            ,
            .browser = "g=0,0,400,80 | a=0,50,40,20 | b=50,62,50,18",
        },
        .{
            .what = "... and one that is not aligned by a line",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:50px 50px;grid-template-rows:20px"><div t=a style="align-self:start;height:stretch;min-height:fit-content">AA BB CC DD EE FF</div><div t=b style="align-self:baseline;padding-top:8px">B</div></div>
            ,
            .browser = "g=0,0,400,20 | a=0,0,50,30 | b=50,0,50,18",
        },
        .{
            .what = "of any height",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:50px 50px;height:60px"><div t=a style="align-self:baseline;height:stretch">AA</div><div t=b style="align-self:baseline;padding-top:8px">B</div></div>
            ,
            .browser = "g=0,0,400,60 | a=0,8,50,60 | b=50,0,50,18",
        },
        .{
            .what = "... in a row that is as high as what is in it",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:50px 50px 50px"><div t=a style="align-self:baseline;height:stretch">AA</div><div t=b style="align-self:baseline;padding-top:8px">B</div><div t=c>X<br>X<br>X</div></div>
            ,
            .browser = "g=0,0,400,30 | a=0,8,50,30 | b=50,0,50,18 | c=100,0,50,30",
        },
        .{
            .what = "... by its last line",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:50px 50px 50px"><div t=a style="align-self:last baseline;height:stretch">AA</div><div t=b style="align-self:last baseline;padding-bottom:8px">B</div><div t=c>X<br>X<br>X</div></div>
            ,
            .browser = "g=0,0,400,30 | a=0,0,50,30 | b=50,0,50,18 | c=100,0,50,30",
        },
    });
}

test "a grid whose lines are vertical is as wide as its rows, where it does not say how wide it is (GitHub #1914)" {
    try test_page.expectBrowser(&.{
        .{
            .what = "a vertical grid, vertical-lr",
            .page =
            \\<div t=0 style="width:200px">
            \\<div t=g style="display:grid;writing-mode:vertical-lr;grid-template-rows:30px 20px;grid-template-columns:10px 40px">
            \\<div t=a style="width:10px;height:10px"></div>
            \\<div t=b style="width:10px;height:10px"></div>
            \\<div t=c style="width:10px;height:10px"></div></div></div>
            ,
            .browser = "0=0,0,200,50 | g=0,0,50,50 | a=0,0,10,10 | b=0,10,10,10 | c=30,0,10,10",
        },
        .{
            .what = "a vertical grid, vertical-rl",
            .page =
            \\<div t=0 style="width:200px">
            \\<div t=g style="display:grid;writing-mode:vertical-rl;grid-template-rows:30px 20px;grid-template-columns:10px 40px">
            \\<div t=a style="width:10px;height:10px"></div>
            \\<div t=b style="width:10px;height:10px"></div>
            \\<div t=c style="width:10px;height:10px"></div></div></div>
            ,
            .browser = "0=0,0,200,50 | g=0,0,50,50 | a=40,0,10,10 | b=40,10,10,10 | c=10,0,10,10",
        },
        .{
            .what = "tracks by their contents",
            .page =
            \\<div t=0 style="width:200px">
            \\<div t=g style="display:grid;writing-mode:vertical-lr;height:100px;grid-template-columns:1fr 1fr">
            \\<div t=a style="width:30px"></div>
            \\<div t=b style="width:10px"></div>
            \\<div t=c style="width:20px"></div></div></div>
            ,
            .browser = "0=0,0,200,100 | g=0,0,50,100 | a=0,0,30,50 | b=0,50,10,50 | c=30,0,20,50",
        },
        // (In Firefox 162 the automatic margins of the last one count for nothing.)
        .{
            .what = "with a frame, a width, margins",
            .page =
            \\<div t=0 style="width:200px">
            \\<div t=g style="display:grid;writing-mode:vertical-rl;height:100px;min-width:80px;padding:3px 5px;border:1px solid;grid-template-columns:1fr 1fr">
            \\<div t=a style="width:30px"></div>
            \\<div t=b style="width:10px"></div>
            \\<div t=c style="width:20px"></div></div>
            \\<div t=h style="display:grid;writing-mode:vertical-rl;width:100px;margin:0 auto">
            \\<div t=d style="width:30px;height:10px"></div></div>
            \\<div t=i style="display:grid;writing-mode:vertical-rl;margin:0 auto">
            \\<div t=e style="width:30px;height:10px"></div></div></div>
            ,
            .browser = "0=0,0,200,128 | g=0,0,92,108 | a=56,4,30,50 | b=76,54,10,50 | c=21,4,20,50 | h=50,108,100,10 | d=120,108,30,10 | i=85,118,30,10 | e=85,118,30,10",
        },
    });
}

test "an item that is no wider than `fit-content` is as wide in a grid as in any other container (CSS Sizing 3 2.1 and 5.2, GitHub #1674)" {
    // A page that was made for the three browsers looks different here: in Chrome 160, Firefox 162 and Safari 27.3 the item of the first page is 190 px wide, and sticks out of the grid by 70, where it is 120 here. In the block
    // and the flex container of the second one it is 120 in all three. That of the third one is 120 in Chrome, and 190 in Firefox and Safari. They ask it before its column has a width, and then `fit-content` is as wide as `max-content` there. By the specification the column is as wide as the item needs "if that
    // hypothetical float's containing block is zero-sized", where `fit-content` is as narrow as the longest word. So the column has the width of the grid, and the item stays in it.
    try test_page.expectBrowser(&.{
        .{
            .what = "as wide as its text",
            .page =
            \\<div t=g style="display:grid;width:120px"><div t=a style="width:max-content;max-width:fit-content">AAAA BBBB CCCC DDDD</div></div>
            ,
            .browser = "g=0,0,120,20 | a=0,0,120,20",
        },
        .{
            .what = "in a block and in a flex container",
            .page =
            \\<div t=g style="width:120px"><div t=a style="width:max-content;max-width:fit-content">AAAA BBBB CCCC DDDD</div></div><div t=h style="display:flex;width:120px"><div t=b style="width:max-content;max-width:fit-content">AAAA BBBB CCCC DDDD</div></div>
            ,
            .browser = "g=0,0,120,20 | a=0,0,120,20 | h=0,20,120,20 | b=0,20,120,20",
        },
        .{
            .what = "with a width of its own",
            .page =
            \\<div t=g style="display:grid;width:120px"><div t=a style="width:300px;max-width:fit-content">AAAA BBBB CCCC DDDD</div></div>
            ,
            .browser = "g=0,0,120,20 | a=0,0,120,20",
        },
    });
}

test "an item with an aspect ratio and a height in percent makes its row as high as its contents (CSS Sizing 3 5.2.1, CSS Sizing 4 4.3, GitHub #1674)" {
    // While the row has no height the percentage is `auto`, the ratio makes 50 px of the width, and a box with a ratio is no lower than its contents. The heights of the grid and of `a` in the browsers:
    //   55 px in it                      Chrome 160 and Safari 27.3: 50 and 37.5 (a height in percent has no such minimum there); Firefox 162: 55 and 41.25
    //   50 px and a margin of 5 in it    50 and 37.5 in all three, for two reasons: in Firefox a margin at the end of a box with a ratio is not counted
    //   the same without the percentage  Chrome and Safari: 55 and 55; Firefox: 50 and 50
    try test_page.expectBrowser(&.{
        .{
            .what = "a box of 55 px",
            .page =
            \\<div t=g style="display:grid;width:100px"><div t=a style="width:100px;height:75%;aspect-ratio:2/1"><div style="height:55px"></div></div></div>
            ,
            .browser = "g=0,0,100,55 | a=0,0,100,41.25",
        },
        .{
            .what = "a box of 50 px and a margin of 5",
            .page =
            \\<div t=g style="display:grid;width:100px"><div t=a style="width:100px;height:75%;aspect-ratio:2/1"><div style="height:50px;margin-bottom:5px"></div></div></div>
            ,
            .browser = "g=0,0,100,55 | a=0,0,100,41.25",
        },
        .{
            .what = "... and no height",
            .page =
            \\<div t=g style="display:grid;width:100px"><div t=a style="width:100px;aspect-ratio:2/1"><div style="height:50px;margin-bottom:5px"></div></div></div>
            ,
            .browser = "g=0,0,100,55 | a=0,0,100,55",
        },
    });
}
