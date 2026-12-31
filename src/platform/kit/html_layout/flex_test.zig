//! Flex layout held to a browser: each case is a page (test_page.zig), and where
//! Chrome 160 has its boxes. Firefox 162 has them there too, but where a case
//! says so. What a layout after a change does is incremental_test.zig's.

const std = @import("std");
const platform = @import("platform");
const test_page = @import("test_page.zig");

const testing = std.testing;

test "the items of a row stand beside one another, each as wide as what it holds, and grow or shrink to the row's width (CSS Flexbox 1 9.2, 9.3, 9.7)" {
    try test_page.expectBrowser(&.{
        .{
            .what = "items as wide as their texts",
            .page =
            \\<div t=c style="display:flex;"><div t=a style="">AAA</div><div t=b style="">BB</div></div>
            ,
            .browser = "c=0,0,400,10 | a=0,0,30,10 | b=30,0,20,10",
        },
        .{
            .what = "one with a width, a margin and a padding",
            .page =
            \\<div t=c style="display:flex;"><div t=a style="width:50px;margin:5px 7px;padding:3px">A</div><div t=b style="border:2px solid">BB</div></div>
            ,
            .browser = "c=0,0,400,26 | a=7,5,56,16 | b=70,0,24,26",
        },
        .{
            .what = "a flex factor takes the free space",
            .page =
            \\<div t=c style="display:flex;"><div t=a style="flex:1">A</div><div t=b style="width:100px">B</div></div>
            ,
            .browser = "c=0,0,400,10 | a=0,0,300,10 | b=300,0,100,10",
        },
        .{
            .what = "factors share it by their ratio, from a basis of 0",
            .page =
            \\<div t=c style="display:flex;"><div t=a style="flex:1">AAA</div><div t=b style="flex:3">B</div></div>
            ,
            .browser = "c=0,0,400,10 | a=0,0,100,10 | b=100,0,300,10",
        },
        .{
            .what = "factors share what the contents leave, from a basis of auto",
            .page =
            \\<div t=c style="display:flex;"><div t=a style="flex:1 1 auto">AAA</div><div t=b style="flex:3 1 auto">B</div></div>
            ,
            .browser = "c=0,0,400,10 | a=0,0,120,10 | b=120,0,280,10",
        },
        .{
            .what = "a sum of factors below 1 leaves some of it",
            .page =
            \\<div t=c style="display:flex;"><div t=a style="flex:0.25 0 100px">A</div><div t=b style="flex:0.5 0 100px">B</div></div>
            ,
            .browser = "c=0,0,400,10 | a=0,0,150,10 | b=150,0,200,10",
        },
        .{
            .what = "one that grows past its largest width is frozen there",
            .page =
            \\<div t=c style="display:flex;"><div t=a style="flex:1;max-width:50px">A</div><div t=b style="flex:1">B</div><div t=d style="flex:2">D</div></div>
            ,
            .browser = "c=0,0,400,10 | a=0,0,50,10 | b=50,0,116.672,10 | d=166.672,0,233.328,10",
        },
        .{
            .what = "one that is held above its share by its least width",
            .page =
            \\<div t=c style="display:flex;"><div t=a style="flex:1;min-width:300px">A</div><div t=b style="flex:1">B</div><div t=d style="flex:1">D</div></div>
            ,
            .browser = "c=0,0,400,10 | a=0,0,300,10 | b=300,0,50,10 | d=350,0,50,10",
        },
        .{
            .what = "two that are held, one from above and one from below",
            .page =
            \\<div t=c style="display:flex;"><div t=a style="flex:1;min-width:250px">A</div><div t=b style="flex:1;max-width:20px">B</div><div t=d style="flex:1">D</div></div>
            ,
            .browser = "c=0,0,400,10 | a=0,0,250,10 | b=250,0,20,10 | d=270,0,130,10",
        },
        .{
            .what = "a basis in px",
            .page =
            \\<div t=c style="display:flex;"><div t=a style="flex:1 1 200px">A</div><div t=b style="flex:1 1 100px">B</div></div>
            ,
            .browser = "c=0,0,400,10 | a=0,0,250,10 | b=250,0,150,10",
        },
        .{
            .what = "a basis in percent",
            .page =
            \\<div t=c style="display:flex;"><div t=a style="flex:0 0 25%">A</div><div t=b style="flex:0 0 50%">B</div></div>
            ,
            .browser = "c=0,0,400,10 | a=0,0,100,10 | b=100,0,200,10",
        },
        .{
            .what = "a basis wins over a width",
            .page =
            \\<div t=c style="display:flex;"><div t=a style="width:300px;flex-basis:50px">A</div><div t=b style="width:80px;flex-basis:auto">B</div></div>
            ,
            .browser = "c=0,0,400,10 | a=0,0,50,10 | b=50,0,80,10",
        },
        .{
            .what = "a basis of content is what it holds, whatever its width says",
            .page =
            \\<div t=c style="display:flex;"><div t=a style="width:300px;flex-basis:content">AAA</div><div t=b style="">B</div></div>
            ,
            .browser = "c=0,0,400,10 | a=0,0,30,10 | b=30,0,10,10",
        },
        .{
            .what = "a basis of max-content and of min-content",
            .page =
            \\<div t=c style="display:flex;"><div t=a style="flex-basis:max-content">AA BB</div><div t=b style="flex-basis:min-content">AA BBB</div></div>
            ,
            .browser = "c=0,0,400,20 | a=0,0,50,20 | b=50,0,30,20",
        },
        .{
            .what = "box-sizing: border-box in the basis",
            .page =
            \\<div t=c style="display:flex;"><div t=a style="flex:0 0 100px;padding:0 10px;box-sizing:border-box">A</div><div t=b style="flex:0 0 100px;padding:0 10px">B</div></div>
            ,
            .browser = "c=0,0,400,10 | a=0,0,100,10 | b=100,0,120,10",
        },
        .{
            .what = "a basis below the padding of a border box",
            .page =
            \\<div t=c style="display:flex;"><div t=a style="flex:0 0 5px;padding:0 10px;box-sizing:border-box">A</div><div t=b style="flex:1">B</div></div>
            ,
            .browser = "c=0,0,400,10 | a=0,0,30,10 | b=30,0,370,10",
        },
        .{
            .what = "shrinking is by the base sizes",
            .page =
            \\<div t=c style="display:flex;width:300px"><div t=a style="flex:0 1 200px">A</div><div t=b style="flex:0 1 400px">B</div></div>
            ,
            .browser = "c=0,0,300,10 | a=0,0,100,10 | b=100,0,200,10",
        },
        .{
            .what = "shrinking by factors",
            .page =
            \\<div t=c style="display:flex;width:300px"><div t=a style="flex:0 1 200px">A</div><div t=b style="flex:0 3 200px">B</div></div>
            ,
            .browser = "c=0,0,300,10 | a=0,0,175,10 | b=175,0,125,10",
        },
        .{
            .what = "a factor of 0 does not shrink",
            .page =
            \\<div t=c style="display:flex;width:300px"><div t=a style="flex:0 0 200px">A</div><div t=b style="flex:0 1 200px">B</div></div>
            ,
            .browser = "c=0,0,300,10 | a=0,0,200,10 | b=200,0,100,10",
        },
        .{
            .what = "a sum of shrink factors below 1 leaves an overflow",
            .page =
            \\<div t=c style="display:flex;width:300px"><div t=a style="flex:0 0.2 200px">A</div><div t=b style="flex:0 0.3 200px">B</div></div>
            ,
            .browser = "c=0,0,300,10 | a=0,0,180,10 | b=180,0,170,10",
        },
        .{
            .what = "paddings do not shrink",
            .page =
            \\<div t=c style="display:flex;width:200px"><div t=a style="width:150px;padding:0 20px">A</div><div t=b style="width:150px">B</div></div>
            ,
            .browser = "c=0,0,200,10 | a=0,0,120,10 | b=120,0,80,10",
        },
        .{
            .what = "nothing to shrink to: an overflow",
            .page =
            \\<div t=c style="display:flex;width:50px"><div t=a style="flex:none;width:40px">A</div><div t=b style="flex:none;width:40px">B</div></div>
            ,
            .browser = "c=0,0,50,10 | a=0,0,40,10 | b=40,0,40,10",
        },
        .{
            .what = "a gap between items",
            .page =
            \\<div t=c style="display:flex;gap:10px"><div t=a style="flex:1">A</div><div t=b style="flex:1">B</div><div t=d style="flex:1">D</div></div>
            ,
            .browser = "c=0,0,400,10 | a=0,0,126.656,10 | b=136.656,0,126.672,10 | d=273.328,0,126.672,10",
        },
        .{
            .what = "a gap in percent",
            .page =
            \\<div t=c style="display:flex;column-gap:10%"><div t=a style="">AA</div><div t=b style="">BB</div></div>
            ,
            .browser = "c=0,0,400,10 | a=0,0,20,10 | b=60,0,20,10",
        },
        .{
            .what = "a container with a frame of its own",
            .page =
            \\<div t=c style="display:flex;width:200px;padding:5px;border:3px solid"><div t=a style="flex:1">A</div><div t=b style="flex:1">B</div></div>
            ,
            .browser = "c=0,0,216,26 | a=8,8,100,10 | b=108,8,100,10",
        },
        .{
            .what = "a negative margin",
            .page =
            \\<div t=c style="display:flex;"><div t=a style="width:100px;margin-right:-20px">A</div><div t=b style="flex:1">B</div></div>
            ,
            .browser = "c=0,0,400,10 | a=0,0,100,10 | b=80,0,320,10",
        },
        .{
            .what = "percentages in an item are of the container",
            .page =
            \\<div t=c style="display:flex;width:200px"><div t=a style="width:50%;padding:0 5%;margin-left:10%">A</div><div t=b style="">B</div></div>
            ,
            .browser = "c=0,0,200,10 | a=20,0,120,10 | b=140,0,10,10",
        },
        .{
            .what = "no items",
            .page =
            \\<div t=c style="display:flex;"></div><div t=n style="">N</div>
            ,
            .browser = "c=0,0,400,0 | n=0,0,400,10",
        },
        .{
            .what = "no items and a height",
            .page =
            \\<div t=c style="display:flex;height:30px"></div><div t=n style="">N</div>
            ,
            .browser = "c=0,0,400,30 | n=0,30,400,10",
        },
    });
}

test "an item is not pressed below its longest word, but for one that scrolls or that says so (CSS Flexbox 1 4.5)" {
    try test_page.expectBrowser(&.{
        .{
            .what = "a long word holds its item",
            .page =
            \\<div t=c style="display:flex;width:100px"><div t=a style="flex:1">AAAAAAAA BB</div><div t=b style="flex:1">CC DD</div></div>
            ,
            .browser = "c=0,0,100,20 | a=0,0,80,20 | b=80,0,20,20",
        },
        .{
            .what = "a scroll container has no such least width",
            .page =
            \\<div t=c style="display:flex;width:100px"><div t=a style="flex:1;overflow:hidden">AAAAAAAA BB</div><div t=b style="flex:1">CC DD</div></div>
            ,
            .browser = "c=0,0,100,20 | a=0,0,50,20 | b=50,0,50,20",
        },
        .{
            // Firefox 162: in Chrome an item with `contain: size` shrinks to nothing.
            .what = "one whose contents count for a size that it says has that",
            .page =
            \\<div t=c style="display:flex;width:100px"><div t=a style="flex:1;contain:size;contain-intrinsic-width:150px;height:10px"></div><div t=b style="flex:1">B</div></div>
            ,
            .browser = "c=0,0,100,10 | a=0,0,150,10 | b=150,0,10,10",
        },
        .{
            .what = "so across alone (in Chrome too)",
            .page =
            \\<div t=c style="display:flex;width:100px"><div t=a style="flex:1;contain:inline-size;contain-intrinsic-width:150px;height:10px"></div><div t=b style="flex:1">B</div></div>
            ,
            .browser = "c=0,0,100,10 | a=0,0,150,10 | b=150,0,10,10",
        },
        .{
            .what = "one whose contents count for nothing has none",
            .page =
            \\<div t=c style="display:flex;width:100px"><div t=a style="flex:1;contain:size;height:10px">AAAAAAAAAAAA</div><div t=b style="flex:1">B</div></div>
            ,
            .browser = "c=0,0,100,10 | a=0,0,50,10 | b=50,0,50,10",
        },
        .{
            // Firefox 162: in Chrome the first is 50 px high.
            .what = "in a column, that it says for its height",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;height:100px"><div t=a style="flex:1;contain:size;contain-intrinsic-height:150px"></div><div t=b style="flex:1">B</div></div>
            ,
            .browser = "c=0,0,400,100 | a=0,0,400,150 | b=0,150,400,10",
        },
        .{
            .what = "overflow: clip has it",
            .page =
            \\<div t=c style="display:flex;width:100px"><div t=a style="flex:1;overflow:clip">AAAAAAAA BB</div><div t=b style="flex:1">CC DD</div></div>
            ,
            .browser = "c=0,0,100,20 | a=0,0,80,20 | b=80,0,20,20",
        },
        .{
            .what = "min-width: 0",
            .page =
            \\<div t=c style="display:flex;width:100px"><div t=a style="flex:1;min-width:0">AAAAAAAA BB</div><div t=b style="flex:1">CC DD</div></div>
            ,
            .browser = "c=0,0,100,20 | a=0,0,50,20 | b=50,0,50,20",
        },
        .{
            .what = "a width that is less than the longest word",
            .page =
            \\<div t=c style="display:flex;width:100px"><div t=a style="width:60px">AAAAAAAA</div><div t=b style="width:90px">CC</div></div>
            ,
            .browser = "c=0,0,100,10 | a=0,0,60,10 | b=60,0,40,10",
        },
        .{
            .what = "a width that is more than it",
            .page =
            \\<div t=c style="display:flex;width:100px"><div t=a style="width:200px">AAAA</div><div t=b style="width:90px">CC</div></div>
            ,
            .browser = "c=0,0,100,10 | a=0,0,68.969,10 | b=68.969,0,31.031,10",
        },
        .{
            .what = "a largest width holds the least one",
            .page =
            \\<div t=c style="display:flex;width:100px"><div t=a style="flex:1;max-width:30px">AAAAAAAA</div><div t=b style="flex:1">CC</div></div>
            ,
            .browser = "c=0,0,100,10 | a=0,0,30,10 | b=30,0,70,10",
        },
        .{
            .what = "texts wrap once they are pressed",
            .page =
            \\<div t=c style="display:flex;width:100px"><div t=a style="">AAA BBB CCC</div><div t=b style="">DDD EEE</div></div>
            ,
            .browser = "c=0,0,100,30 | a=0,0,61.109,30 | b=61.109,0,38.891,30",
        },
        .{
            .what = "a flex container in one, with items that cannot shrink",
            .page =
            \\<div t=c style="display:flex;width:100px"><div t=a style="display:flex"><div t=x style="flex:none;width:60px">X</div><div t=y style="flex:none;width:30px">Y</div></div><div t=b style="width:50px">BB</div></div>
            ,
            .browser = "c=0,0,100,10 | a=0,0,90,10 | x=0,0,60,10 | y=60,0,30,10 | b=90,0,20,10",
        },
        .{
            .what = "a flex container in one, with items that can",
            .page =
            \\<div t=c style="display:flex;width:100px"><div t=a style="display:flex"><div t=x style="width:60px">X</div><div t=y style="width:60px">Y</div></div><div t=b style="width:50px">BB</div></div>
            ,
            .browser = "c=0,0,100,10 | a=0,0,120,10 | x=0,0,60,10 | y=60,0,60,10 | b=120,0,20,10",
        },
        .{
            .what = "a block with a width in it",
            .page =
            \\<div t=c style="display:flex;width:100px"><div t=a style="flex:1"><div t=x style="width:80px">X</div></div><div t=b style="flex:1">BB</div></div>
            ,
            .browser = "c=0,0,100,10 | a=0,0,80,10 | x=0,0,80,10 | b=80,0,20,10",
        },
        .{
            .what = "min-width: min-content and max-content",
            .page =
            \\<div t=c style="display:flex;width:100px"><div t=a style="flex:0 1 0px;min-width:min-content">AAA BB</div><div t=b style="flex:0 1 0px;min-width:max-content">CC D</div></div>
            ,
            .browser = "c=0,0,100,20 | a=0,0,30,20 | b=30,0,40,20",
        },
        .{
            .what = "a picture",
            .page =
            \\<div t=c style="display:flex;width:100px"><canvas t=a width=80 height=40></canvas><div t=b style="width:80px">B</div></div>
            ,
            .browser = "c=0,0,100,40 | a=0,0,80,40 | b=80,0,20,40",
        },
        .{
            .what = "a picture with a width",
            .page =
            \\<div t=c style="display:flex;width:100px"><canvas t=a width=80 height=40 style="width:60px"></canvas><div t=b style="width:80px">B</div></div>
            ,
            .browser = "c=0,0,100,30 | a=0,0,60,30 | b=60,0,40,30",
        },
    });
}

test "items go on on another line where one is full; the lines share the room across by align-content (CSS Flexbox 1 9.3, 9.4, 9.6)" {
    try test_page.expectBrowser(&.{
        .{
            .what = "three to a line",
            .page =
            \\<div t=c style="display:flex;flex-wrap:wrap;width:100px"><div t=a style="width:30px">X</div><div t=b style="width:30px">X</div><div t=d style="width:30px">X</div><div t=e style="width:30px">X</div><div t=f style="width:30px">X</div></div>
            ,
            .browser = "c=0,0,100,20 | a=0,0,30,10 | b=30,0,30,10 | d=60,0,30,10 | e=0,10,30,10 | f=30,10,30,10",
        },
        .{
            .what = "one that is wider than a line has one alone",
            .page =
            \\<div t=c style="display:flex;flex-wrap:wrap;width:100px"><div t=a style="width:30px">A</div><div t=b style="flex:none;width:150px">B</div><div t=d style="width:30px">D</div></div>
            ,
            .browser = "c=0,0,100,30 | a=0,0,30,10 | b=0,10,150,10 | d=0,20,30,10",
        },
        .{
            .what = "the gap counts",
            .page =
            \\<div t=c style="display:flex;flex-wrap:wrap;width:100px;gap:5px 10px"><div t=a style="width:45px">A</div><div t=b style="width:45px">B</div><div t=d style="width:46px">D</div></div>
            ,
            .browser = "c=0,0,100,25 | a=0,0,45,10 | b=55,0,45,10 | d=0,15,46,10",
        },
        .{
            .what = "a line is as full as it can be",
            .page =
            \\<div t=c style="display:flex;flex-wrap:wrap;width:100px"><div t=a style="width:50px">A</div><div t=b style="width:50px">B</div><div t=d style="width:0px"></div><div t=e style="width:1px">E</div></div>
            ,
            .browser = "c=0,0,100,20 | a=0,0,50,10 | b=50,0,50,10 | d=100,0,0,10 | e=0,10,1,10",
        },
        .{
            .what = "each line flexes for itself",
            .page =
            \\<div t=c style="display:flex;flex-wrap:wrap;width:100px"><div t=a style="flex:1 0 60px">A</div><div t=b style="flex:1 0 60px">B</div><div t=d style="flex:1 0 20px">D</div></div>
            ,
            .browser = "c=0,0,100,20 | a=0,0,100,10 | b=0,10,70,10 | d=70,10,30,10",
        },
        .{
            .what = "lines are as high as what they hold",
            .page =
            \\<div t=c style="display:flex;flex-wrap:wrap;width:100px"><div t=a style="width:60px;height:20px">A</div><div t=b style="width:60px;height:30px">B</div><div t=d style="width:30px">D</div></div>
            ,
            .browser = "c=0,0,100,50 | a=0,0,60,20 | b=0,20,60,30 | d=60,20,30,30",
        },
        .{
            .what = "the lines are stretched to a height",
            .page =
            \\<div t=c style="display:flex;flex-wrap:wrap;width:100px;height:100px"><div t=a style="width:60px">A</div><div t=b style="width:60px;height:30px">B</div><div t=d style="width:30px">D</div></div>
            ,
            .browser = "c=0,0,100,100 | a=0,0,60,40 | b=0,40,60,30 | d=60,40,30,60",
        },
        .{
            .what = "align-content: flex-start",
            .page =
            \\<div t=c style="display:flex;flex-wrap:wrap;width:100px;height:100px;align-content:flex-start"><div t=a style="width:60px">A</div><div t=b style="width:60px">B</div></div>
            ,
            .browser = "c=0,0,100,100 | a=0,0,60,10 | b=0,10,60,10",
        },
        .{
            .what = "align-content: flex-end",
            .page =
            \\<div t=c style="display:flex;flex-wrap:wrap;width:100px;height:100px;align-content:flex-end"><div t=a style="width:60px">A</div><div t=b style="width:60px">B</div></div>
            ,
            .browser = "c=0,0,100,100 | a=0,80,60,10 | b=0,90,60,10",
        },
        .{
            .what = "align-content: center",
            .page =
            \\<div t=c style="display:flex;flex-wrap:wrap;width:100px;height:100px;align-content:center"><div t=a style="width:60px">A</div><div t=b style="width:60px">B</div></div>
            ,
            .browser = "c=0,0,100,100 | a=0,40,60,10 | b=0,50,60,10",
        },
        .{
            .what = "align-content: space-between",
            .page =
            \\<div t=c style="display:flex;flex-wrap:wrap;width:100px;height:100px;align-content:space-between"><div t=a style="width:60px">A</div><div t=b style="width:60px">B</div><div t=d style="width:60px">D</div></div>
            ,
            .browser = "c=0,0,100,100 | a=0,0,60,10 | b=0,45,60,10 | d=0,90,60,10",
        },
        .{
            .what = "align-content: space-around",
            .page =
            \\<div t=c style="display:flex;flex-wrap:wrap;width:100px;height:100px;align-content:space-around"><div t=a style="width:60px">A</div><div t=b style="width:60px">B</div></div>
            ,
            .browser = "c=0,0,100,100 | a=0,20,60,10 | b=0,70,60,10",
        },
        .{
            .what = "align-content: space-evenly",
            .page =
            \\<div t=c style="display:flex;flex-wrap:wrap;width:100px;height:100px;align-content:space-evenly"><div t=a style="width:60px">A</div><div t=b style="width:60px">B</div></div>
            ,
            .browser = "c=0,0,100,100 | a=0,26.656,60,10 | b=0,63.328,60,10",
        },
        .{
            .what = "align-content where the lines overflow: center",
            .page =
            \\<div t=c style="display:flex;flex-wrap:wrap;width:100px;height:10px;align-content:center"><div t=a style="width:60px">A</div><div t=b style="width:60px">B</div></div>
            ,
            .browser = "c=0,0,100,10 | a=0,-5,60,10 | b=0,5,60,10",
        },
        .{
            .what = "align-content where the lines overflow: space-around",
            .page =
            \\<div t=c style="display:flex;flex-wrap:wrap;width:100px;height:10px;align-content:space-around"><div t=a style="width:60px">A</div><div t=b style="width:60px">B</div></div>
            ,
            .browser = "c=0,0,100,10 | a=0,0,60,10 | b=0,10,60,10",
        },
        .{
            .what = "align-content where the lines overflow: end",
            .page =
            \\<div t=c style="display:flex;flex-wrap:wrap;width:100px;height:10px;align-content:flex-end"><div t=a style="width:60px">A</div><div t=b style="width:60px">B</div></div>
            ,
            .browser = "c=0,0,100,10 | a=0,-10,60,10 | b=0,0,60,10",
        },
        .{
            .what = "align-content: safe end where they overflow",
            .page =
            \\<div t=c style="display:flex;flex-wrap:wrap;width:100px;height:10px;align-content:safe end"><div t=a style="width:60px">A</div><div t=b style="width:60px">B</div></div>
            ,
            .browser = "c=0,0,100,10 | a=0,0,60,10 | b=0,10,60,10",
        },
        .{
            .what = "one line of a container that wraps is not its height",
            .page =
            \\<div t=c style="display:flex;flex-wrap:wrap;width:100px;height:100px;align-content:center"><div t=a style="width:60px">A</div></div>
            ,
            .browser = "c=0,0,100,100 | a=0,45,60,10",
        },
        .{
            .what = "one line of one that does not wrap is",
            .page =
            \\<div t=c style="display:flex;width:100px;height:100px;align-content:center"><div t=a style="width:60px">A</div></div>
            ,
            .browser = "c=0,0,100,100 | a=0,0,60,100",
        },
        .{
            .what = "a least height stretches the lines too",
            .page =
            \\<div t=c style="display:flex;flex-wrap:wrap;width:100px;min-height:60px"><div t=a style="width:60px">A</div><div t=b style="width:60px">B</div></div>
            ,
            .browser = "c=0,0,100,60 | a=0,0,60,30 | b=0,30,60,30",
        },
        .{
            .what = "wrap-reverse",
            .page =
            \\<div t=c style="display:flex;flex-wrap:wrap-reverse;width:100px"><div t=a style="width:60px;height:20px">A</div><div t=b style="width:60px;height:30px">B</div><div t=d style="width:30px">D</div></div>
            ,
            .browser = "c=0,0,100,50 | a=0,30,60,20 | b=0,0,60,30 | d=60,0,30,30",
        },
        .{
            .what = "wrap-reverse in a height",
            .page =
            \\<div t=c style="display:flex;flex-wrap:wrap-reverse;width:100px;height:100px;align-content:flex-start"><div t=a style="width:60px;height:20px">A</div><div t=b style="width:60px;height:30px">B</div></div>
            ,
            .browser = "c=0,0,100,100 | a=0,80,60,20 | b=0,50,60,30",
        },
        .{
            .what = "wrap-reverse and align-content: start",
            .page =
            \\<div t=c style="display:flex;flex-wrap:wrap-reverse;width:100px;height:100px;align-content:start"><div t=a style="width:60px;height:20px">A</div><div t=b style="width:60px;height:30px">B</div></div>
            ,
            .browser = "c=0,0,100,100 | a=0,30,60,20 | b=0,0,60,30",
        },
        .{
            .what = "a gap between lines, in percent of a height",
            .page =
            \\<div t=c style="display:flex;flex-wrap:wrap;width:100px;height:100px;row-gap:10%;align-content:flex-start"><div t=a style="width:60px">A</div><div t=b style="width:60px">B</div></div>
            ,
            .browser = "c=0,0,100,100 | a=0,0,60,10 | b=0,20,60,10",
        },
        .{
            .what = "a gap in percent of no height is none",
            .page =
            \\<div t=c style="display:flex;flex-wrap:wrap;width:100px;row-gap:10%"><div t=a style="width:60px">A</div><div t=b style="width:60px">B</div></div>
            ,
            .browser = "c=0,0,100,20 | a=0,0,60,10 | b=0,10,60,10",
        },
    });
}

test "justify-content shares the free space between the items, or behind them (CSS Flexbox 1 8.2, CSS Align 3 5)" {
    try test_page.expectBrowser(&.{
        .{
            .what = "justify-content: flex-start",
            .page =
            \\<div t=c style="display:flex;justify-content:flex-start;"><div t=a style="width:50px">A</div><div t=b style="width:100px">B</div><div t=d style="width:30px">D</div></div>
            ,
            .browser = "c=0,0,400,10 | a=0,0,50,10 | b=50,0,100,10 | d=150,0,30,10",
        },
        .{
            .what = "justify-content: flex-end",
            .page =
            \\<div t=c style="display:flex;justify-content:flex-end;"><div t=a style="width:50px">A</div><div t=b style="width:100px">B</div><div t=d style="width:30px">D</div></div>
            ,
            .browser = "c=0,0,400,10 | a=220,0,50,10 | b=270,0,100,10 | d=370,0,30,10",
        },
        .{
            .what = "justify-content: center",
            .page =
            \\<div t=c style="display:flex;justify-content:center;"><div t=a style="width:50px">A</div><div t=b style="width:100px">B</div><div t=d style="width:30px">D</div></div>
            ,
            .browser = "c=0,0,400,10 | a=110,0,50,10 | b=160,0,100,10 | d=260,0,30,10",
        },
        .{
            .what = "justify-content: space-between",
            .page =
            \\<div t=c style="display:flex;justify-content:space-between;"><div t=a style="width:50px">A</div><div t=b style="width:100px">B</div><div t=d style="width:30px">D</div></div>
            ,
            .browser = "c=0,0,400,10 | a=0,0,50,10 | b=160,0,100,10 | d=370,0,30,10",
        },
        .{
            .what = "justify-content: space-around",
            .page =
            \\<div t=c style="display:flex;justify-content:space-around;"><div t=a style="width:50px">A</div><div t=b style="width:100px">B</div><div t=d style="width:30px">D</div></div>
            ,
            .browser = "c=0,0,400,10 | a=36.656,0,50,10 | b=159.984,0,100,10 | d=333.328,0,30,10",
        },
        .{
            .what = "justify-content: space-evenly",
            .page =
            \\<div t=c style="display:flex;justify-content:space-evenly;"><div t=a style="width:50px">A</div><div t=b style="width:100px">B</div><div t=d style="width:30px">D</div></div>
            ,
            .browser = "c=0,0,400,10 | a=55,0,50,10 | b=160,0,100,10 | d=315,0,30,10",
        },
        .{
            .what = "justify-content: start",
            .page =
            \\<div t=c style="display:flex;justify-content:start;"><div t=a style="width:50px">A</div><div t=b style="width:100px">B</div><div t=d style="width:30px">D</div></div>
            ,
            .browser = "c=0,0,400,10 | a=0,0,50,10 | b=50,0,100,10 | d=150,0,30,10",
        },
        .{
            .what = "justify-content: end",
            .page =
            \\<div t=c style="display:flex;justify-content:end;"><div t=a style="width:50px">A</div><div t=b style="width:100px">B</div><div t=d style="width:30px">D</div></div>
            ,
            .browser = "c=0,0,400,10 | a=220,0,50,10 | b=270,0,100,10 | d=370,0,30,10",
        },
        .{
            .what = "justify-content: left",
            .page =
            \\<div t=c style="display:flex;justify-content:left;"><div t=a style="width:50px">A</div><div t=b style="width:100px">B</div><div t=d style="width:30px">D</div></div>
            ,
            .browser = "c=0,0,400,10 | a=0,0,50,10 | b=50,0,100,10 | d=150,0,30,10",
        },
        .{
            .what = "justify-content: right",
            .page =
            \\<div t=c style="display:flex;justify-content:right;"><div t=a style="width:50px">A</div><div t=b style="width:100px">B</div><div t=d style="width:30px">D</div></div>
            ,
            .browser = "c=0,0,400,10 | a=220,0,50,10 | b=270,0,100,10 | d=370,0,30,10",
        },
        .{
            .what = "justify-content: normal",
            .page =
            \\<div t=c style="display:flex;justify-content:normal;"><div t=a style="width:50px">A</div><div t=b style="width:100px">B</div><div t=d style="width:30px">D</div></div>
            ,
            .browser = "c=0,0,400,10 | a=0,0,50,10 | b=50,0,100,10 | d=150,0,30,10",
        },
        .{
            .what = "justify-content: stretch",
            .page =
            \\<div t=c style="display:flex;justify-content:stretch;"><div t=a style="width:50px">A</div><div t=b style="width:100px">B</div><div t=d style="width:30px">D</div></div>
            ,
            .browser = "c=0,0,400,10 | a=0,0,50,10 | b=50,0,100,10 | d=150,0,30,10",
        },
        .{
            .what = "justify-content: space-between, with a gap",
            .page =
            \\<div t=c style="display:flex;justify-content:space-between;gap:10px"><div t=a style="width:50px">A</div><div t=b style="width:100px">B</div><div t=d style="width:30px">D</div></div>
            ,
            .browser = "c=0,0,400,10 | a=0,0,50,10 | b=160,0,100,10 | d=370,0,30,10",
        },
        .{
            .what = "justify-content: center, with a gap",
            .page =
            \\<div t=c style="display:flex;justify-content:center;gap:10px"><div t=a style="width:50px">A</div><div t=b style="width:100px">B</div><div t=d style="width:30px">D</div></div>
            ,
            .browser = "c=0,0,400,10 | a=100,0,50,10 | b=160,0,100,10 | d=270,0,30,10",
        },
        .{
            .what = "an overflow: flex-end",
            .page =
            \\<div t=c style="display:flex;width:60px;justify-content:flex-end"><div t=a style="flex:none;width:50px">A</div><div t=b style="flex:none;width:50px">B</div></div>
            ,
            .browser = "c=0,0,60,10 | a=-40,0,50,10 | b=10,0,50,10",
        },
        .{
            .what = "an overflow: center",
            .page =
            \\<div t=c style="display:flex;width:60px;justify-content:center"><div t=a style="flex:none;width:50px">A</div><div t=b style="flex:none;width:50px">B</div></div>
            ,
            .browser = "c=0,0,60,10 | a=-20,0,50,10 | b=30,0,50,10",
        },
        .{
            .what = "an overflow: space-between",
            .page =
            \\<div t=c style="display:flex;width:60px;justify-content:space-between"><div t=a style="flex:none;width:50px">A</div><div t=b style="flex:none;width:50px">B</div></div>
            ,
            .browser = "c=0,0,60,10 | a=0,0,50,10 | b=50,0,50,10",
        },
        .{
            .what = "an overflow: space-around",
            .page =
            \\<div t=c style="display:flex;width:60px;justify-content:space-around"><div t=a style="flex:none;width:50px">A</div><div t=b style="flex:none;width:50px">B</div></div>
            ,
            .browser = "c=0,0,60,10 | a=0,0,50,10 | b=50,0,50,10",
        },
        .{
            .what = "an overflow: space-evenly",
            .page =
            \\<div t=c style="display:flex;width:60px;justify-content:space-evenly"><div t=a style="flex:none;width:50px">A</div><div t=b style="flex:none;width:50px">B</div></div>
            ,
            .browser = "c=0,0,60,10 | a=0,0,50,10 | b=50,0,50,10",
        },
        .{
            .what = "an overflow: safe center",
            .page =
            \\<div t=c style="display:flex;width:60px;justify-content:safe center"><div t=a style="flex:none;width:50px">A</div><div t=b style="flex:none;width:50px">B</div></div>
            ,
            .browser = "c=0,0,60,10 | a=0,0,50,10 | b=50,0,50,10",
        },
        .{
            .what = "an overflow: safe flex-end",
            .page =
            \\<div t=c style="display:flex;width:60px;justify-content:safe flex-end"><div t=a style="flex:none;width:50px">A</div><div t=b style="flex:none;width:50px">B</div></div>
            ,
            .browser = "c=0,0,60,10 | a=0,0,50,10 | b=50,0,50,10",
        },
        .{
            .what = "row-reverse: flex-start",
            .page =
            \\<div t=c style="display:flex;justify-content:flex-start;flex-direction:row-reverse"><div t=a style="width:50px">A</div><div t=b style="width:100px">B</div><div t=d style="width:30px">D</div></div>
            ,
            .browser = "c=0,0,400,10 | a=350,0,50,10 | b=250,0,100,10 | d=220,0,30,10",
        },
        .{
            .what = "row-reverse: flex-end",
            .page =
            \\<div t=c style="display:flex;justify-content:flex-end;flex-direction:row-reverse"><div t=a style="width:50px">A</div><div t=b style="width:100px">B</div><div t=d style="width:30px">D</div></div>
            ,
            .browser = "c=0,0,400,10 | a=130,0,50,10 | b=30,0,100,10 | d=0,0,30,10",
        },
        .{
            .what = "row-reverse: start",
            .page =
            \\<div t=c style="display:flex;justify-content:start;flex-direction:row-reverse"><div t=a style="width:50px">A</div><div t=b style="width:100px">B</div><div t=d style="width:30px">D</div></div>
            ,
            .browser = "c=0,0,400,10 | a=130,0,50,10 | b=30,0,100,10 | d=0,0,30,10",
        },
        .{
            .what = "row-reverse: end",
            .page =
            \\<div t=c style="display:flex;justify-content:end;flex-direction:row-reverse"><div t=a style="width:50px">A</div><div t=b style="width:100px">B</div><div t=d style="width:30px">D</div></div>
            ,
            .browser = "c=0,0,400,10 | a=350,0,50,10 | b=250,0,100,10 | d=220,0,30,10",
        },
        .{
            .what = "row-reverse: left",
            .page =
            \\<div t=c style="display:flex;justify-content:left;flex-direction:row-reverse"><div t=a style="width:50px">A</div><div t=b style="width:100px">B</div><div t=d style="width:30px">D</div></div>
            ,
            .browser = "c=0,0,400,10 | a=130,0,50,10 | b=30,0,100,10 | d=0,0,30,10",
        },
        .{
            .what = "row-reverse: right",
            .page =
            \\<div t=c style="display:flex;justify-content:right;flex-direction:row-reverse"><div t=a style="width:50px">A</div><div t=b style="width:100px">B</div><div t=d style="width:30px">D</div></div>
            ,
            .browser = "c=0,0,400,10 | a=350,0,50,10 | b=250,0,100,10 | d=220,0,30,10",
        },
        .{
            .what = "row-reverse: space-between",
            .page =
            \\<div t=c style="display:flex;justify-content:space-between;flex-direction:row-reverse"><div t=a style="width:50px">A</div><div t=b style="width:100px">B</div><div t=d style="width:30px">D</div></div>
            ,
            .browser = "c=0,0,400,10 | a=350,0,50,10 | b=140,0,100,10 | d=0,0,30,10",
        },
        .{
            .what = "row-reverse: center",
            .page =
            \\<div t=c style="display:flex;justify-content:center;flex-direction:row-reverse"><div t=a style="width:50px">A</div><div t=b style="width:100px">B</div><div t=d style="width:30px">D</div></div>
            ,
            .browser = "c=0,0,400,10 | a=240,0,50,10 | b=140,0,100,10 | d=110,0,30,10",
        },
        .{
            .what = "row-reverse, an overflow: flex-start",
            .page =
            \\<div t=c style="display:flex;width:60px;flex-direction:row-reverse;justify-content:flex-start"><div t=a style="flex:none;width:50px">A</div><div t=b style="flex:none;width:50px">B</div></div>
            ,
            .browser = "c=0,0,60,10 | a=10,0,50,10 | b=-40,0,50,10",
        },
        .{
            .what = "row-reverse, an overflow: space-between",
            .page =
            \\<div t=c style="display:flex;width:60px;flex-direction:row-reverse;justify-content:space-between"><div t=a style="flex:none;width:50px">A</div><div t=b style="flex:none;width:50px">B</div></div>
            ,
            .browser = "c=0,0,60,10 | a=10,0,50,10 | b=-40,0,50,10",
        },
        .{
            .what = "row-reverse, an overflow: space-around",
            .page =
            \\<div t=c style="display:flex;width:60px;flex-direction:row-reverse;justify-content:space-around"><div t=a style="flex:none;width:50px">A</div><div t=b style="flex:none;width:50px">B</div></div>
            ,
            .browser = "c=0,0,60,10 | a=50,0,50,10 | b=0,0,50,10",
        },
        .{
            .what = "row-reverse, an overflow: safe flex-end",
            .page =
            \\<div t=c style="display:flex;width:60px;flex-direction:row-reverse;justify-content:safe flex-end"><div t=a style="flex:none;width:50px">A</div><div t=b style="flex:none;width:50px">B</div></div>
            ,
            .browser = "c=0,0,60,10 | a=50,0,50,10 | b=0,0,50,10",
        },
        .{
            .what = "right to left: flex-start",
            .page =
            \\<div t=c style="display:flex;justify-content:flex-start;direction:rtl"><div t=a style="width:50px">A</div><div t=b style="width:100px">B</div><div t=d style="width:30px">D</div></div>
            ,
            .browser = "c=0,0,400,10 | a=350,0,50,10 | b=250,0,100,10 | d=220,0,30,10",
        },
        .{
            .what = "right to left: flex-end",
            .page =
            \\<div t=c style="display:flex;justify-content:flex-end;direction:rtl"><div t=a style="width:50px">A</div><div t=b style="width:100px">B</div><div t=d style="width:30px">D</div></div>
            ,
            .browser = "c=0,0,400,10 | a=130,0,50,10 | b=30,0,100,10 | d=0,0,30,10",
        },
        .{
            .what = "right to left: start",
            .page =
            \\<div t=c style="display:flex;justify-content:start;direction:rtl"><div t=a style="width:50px">A</div><div t=b style="width:100px">B</div><div t=d style="width:30px">D</div></div>
            ,
            .browser = "c=0,0,400,10 | a=350,0,50,10 | b=250,0,100,10 | d=220,0,30,10",
        },
        .{
            .what = "right to left: left",
            .page =
            \\<div t=c style="display:flex;justify-content:left;direction:rtl"><div t=a style="width:50px">A</div><div t=b style="width:100px">B</div><div t=d style="width:30px">D</div></div>
            ,
            .browser = "c=0,0,400,10 | a=130,0,50,10 | b=30,0,100,10 | d=0,0,30,10",
        },
        .{
            .what = "right to left: right",
            .page =
            \\<div t=c style="display:flex;justify-content:right;direction:rtl"><div t=a style="width:50px">A</div><div t=b style="width:100px">B</div><div t=d style="width:30px">D</div></div>
            ,
            .browser = "c=0,0,400,10 | a=350,0,50,10 | b=250,0,100,10 | d=220,0,30,10",
        },
        .{
            .what = "right to left: center",
            .page =
            \\<div t=c style="display:flex;justify-content:center;direction:rtl"><div t=a style="width:50px">A</div><div t=b style="width:100px">B</div><div t=d style="width:30px">D</div></div>
            ,
            .browser = "c=0,0,400,10 | a=240,0,50,10 | b=140,0,100,10 | d=110,0,30,10",
        },
        .{
            .what = "right to left and reversed: flex-start",
            .page =
            \\<div t=c style="display:flex;justify-content:flex-start;direction:rtl;flex-direction:row-reverse"><div t=a style="width:50px">A</div><div t=b style="width:100px">B</div><div t=d style="width:30px">D</div></div>
            ,
            .browser = "c=0,0,400,10 | a=0,0,50,10 | b=50,0,100,10 | d=150,0,30,10",
        },
        .{
            .what = "right to left and reversed: flex-end",
            .page =
            \\<div t=c style="display:flex;justify-content:flex-end;direction:rtl;flex-direction:row-reverse"><div t=a style="width:50px">A</div><div t=b style="width:100px">B</div><div t=d style="width:30px">D</div></div>
            ,
            .browser = "c=0,0,400,10 | a=220,0,50,10 | b=270,0,100,10 | d=370,0,30,10",
        },
        .{
            .what = "right to left and reversed: start",
            .page =
            \\<div t=c style="display:flex;justify-content:start;direction:rtl;flex-direction:row-reverse"><div t=a style="width:50px">A</div><div t=b style="width:100px">B</div><div t=d style="width:30px">D</div></div>
            ,
            .browser = "c=0,0,400,10 | a=220,0,50,10 | b=270,0,100,10 | d=370,0,30,10",
        },
        .{
            .what = "right to left and reversed: left",
            .page =
            \\<div t=c style="display:flex;justify-content:left;direction:rtl;flex-direction:row-reverse"><div t=a style="width:50px">A</div><div t=b style="width:100px">B</div><div t=d style="width:30px">D</div></div>
            ,
            .browser = "c=0,0,400,10 | a=0,0,50,10 | b=50,0,100,10 | d=150,0,30,10",
        },
        .{
            .what = "one item: space-between",
            .page =
            \\<div t=c style="display:flex;justify-content:space-between"><div t=a style="width:50px">A</div></div>
            ,
            .browser = "c=0,0,400,10 | a=0,0,50,10",
        },
        .{
            .what = "one item: space-around",
            .page =
            \\<div t=c style="display:flex;justify-content:space-around"><div t=a style="width:50px">A</div></div>
            ,
            .browser = "c=0,0,400,10 | a=175,0,50,10",
        },
        .{
            .what = "auto margins take it all",
            .page =
            \\<div t=c style="display:flex;justify-content:center"><div t=a style="width:50px">A</div><div t=b style="width:50px;margin-left:auto">B</div></div>
            ,
            .browser = "c=0,0,400,10 | a=0,0,50,10 | b=350,0,50,10",
        },
        .{
            .what = "auto margins share it",
            .page =
            \\<div t=c style="display:flex;"><div t=a style="width:50px;margin:0 auto">A</div><div t=b style="width:50px;margin-left:auto">B</div></div>
            ,
            .browser = "c=0,0,400,10 | a=100,0,50,10 | b=350,0,50,10",
        },
        .{
            .what = "auto margins take nothing of an overflow",
            .page =
            \\<div t=c style="display:flex;width:60px;justify-content:flex-end"><div t=a style="flex:none;width:50px;margin:auto">A</div><div t=b style="flex:none;width:50px">B</div></div>
            ,
            .browser = "c=0,0,60,10 | a=-40,0,50,10 | b=10,0,50,10",
        },
    });
}

test "align-items and align-self place an item across its line, and stretch the one that has no height (CSS Flexbox 1 8.3, 9.4, 9.6)" {
    try test_page.expectBrowser(&.{
        .{
            .what = "align-items: stretch",
            .page =
            \\<div t=c style="display:flex;height:50px;align-items:stretch;"><div t=a style="width:50px;">A</div><div t=b style="width:50px;height:20px">B</div><div t=d style="width:50px;margin:3px 0 4px">D</div></div>
            ,
            .browser = "c=0,0,400,50 | a=0,0,50,50 | b=50,0,50,20 | d=100,3,50,43",
        },
        .{
            .what = "align-items: normal",
            .page =
            \\<div t=c style="display:flex;height:50px;align-items:normal;"><div t=a style="width:50px;">A</div><div t=b style="width:50px;height:20px">B</div><div t=d style="width:50px;margin:3px 0 4px">D</div></div>
            ,
            .browser = "c=0,0,400,50 | a=0,0,50,50 | b=50,0,50,20 | d=100,3,50,43",
        },
        .{
            .what = "align-items: flex-start",
            .page =
            \\<div t=c style="display:flex;height:50px;align-items:flex-start;"><div t=a style="width:50px;">A</div><div t=b style="width:50px;height:20px">B</div><div t=d style="width:50px;margin:3px 0 4px">D</div></div>
            ,
            .browser = "c=0,0,400,50 | a=0,0,50,10 | b=50,0,50,20 | d=100,3,50,10",
        },
        .{
            .what = "align-items: flex-end",
            .page =
            \\<div t=c style="display:flex;height:50px;align-items:flex-end;"><div t=a style="width:50px;">A</div><div t=b style="width:50px;height:20px">B</div><div t=d style="width:50px;margin:3px 0 4px">D</div></div>
            ,
            .browser = "c=0,0,400,50 | a=0,40,50,10 | b=50,30,50,20 | d=100,36,50,10",
        },
        .{
            .what = "align-items: center",
            .page =
            \\<div t=c style="display:flex;height:50px;align-items:center;"><div t=a style="width:50px;">A</div><div t=b style="width:50px;height:20px">B</div><div t=d style="width:50px;margin:3px 0 4px">D</div></div>
            ,
            .browser = "c=0,0,400,50 | a=0,20,50,10 | b=50,15,50,20 | d=100,19.5,50,10",
        },
        .{
            .what = "align-items: start",
            .page =
            \\<div t=c style="display:flex;height:50px;align-items:start;"><div t=a style="width:50px;">A</div><div t=b style="width:50px;height:20px">B</div><div t=d style="width:50px;margin:3px 0 4px">D</div></div>
            ,
            .browser = "c=0,0,400,50 | a=0,0,50,10 | b=50,0,50,20 | d=100,3,50,10",
        },
        .{
            .what = "align-items: end",
            .page =
            \\<div t=c style="display:flex;height:50px;align-items:end;"><div t=a style="width:50px;">A</div><div t=b style="width:50px;height:20px">B</div><div t=d style="width:50px;margin:3px 0 4px">D</div></div>
            ,
            .browser = "c=0,0,400,50 | a=0,40,50,10 | b=50,30,50,20 | d=100,36,50,10",
        },
        .{
            .what = "align-items: self-start",
            .page =
            \\<div t=c style="display:flex;height:50px;align-items:self-start;"><div t=a style="width:50px;">A</div><div t=b style="width:50px;height:20px">B</div><div t=d style="width:50px;margin:3px 0 4px">D</div></div>
            ,
            .browser = "c=0,0,400,50 | a=0,0,50,10 | b=50,0,50,20 | d=100,3,50,10",
        },
        .{
            .what = "align-items: self-end",
            .page =
            \\<div t=c style="display:flex;height:50px;align-items:self-end;"><div t=a style="width:50px;">A</div><div t=b style="width:50px;height:20px">B</div><div t=d style="width:50px;margin:3px 0 4px">D</div></div>
            ,
            .browser = "c=0,0,400,50 | a=0,40,50,10 | b=50,30,50,20 | d=100,36,50,10",
        },
        .{
            .what = "wrap-reverse, align-items: stretch",
            .page =
            \\<div t=c style="display:flex;height:50px;align-items:stretch;flex-wrap:wrap-reverse"><div t=a style="width:50px;">A</div><div t=b style="width:50px;height:20px">B</div><div t=d style="width:50px;margin:3px 0 4px">D</div></div>
            ,
            .browser = "c=0,0,400,50 | a=0,0,50,50 | b=50,30,50,20 | d=100,3,50,43",
        },
        .{
            .what = "wrap-reverse, align-items: flex-start",
            .page =
            \\<div t=c style="display:flex;height:50px;align-items:flex-start;flex-wrap:wrap-reverse"><div t=a style="width:50px;">A</div><div t=b style="width:50px;height:20px">B</div><div t=d style="width:50px;margin:3px 0 4px">D</div></div>
            ,
            .browser = "c=0,0,400,50 | a=0,40,50,10 | b=50,30,50,20 | d=100,36,50,10",
        },
        .{
            .what = "wrap-reverse, align-items: flex-end",
            .page =
            \\<div t=c style="display:flex;height:50px;align-items:flex-end;flex-wrap:wrap-reverse"><div t=a style="width:50px;">A</div><div t=b style="width:50px;height:20px">B</div><div t=d style="width:50px;margin:3px 0 4px">D</div></div>
            ,
            .browser = "c=0,0,400,50 | a=0,0,50,10 | b=50,0,50,20 | d=100,3,50,10",
        },
        .{
            .what = "wrap-reverse, align-items: start",
            .page =
            \\<div t=c style="display:flex;height:50px;align-items:start;flex-wrap:wrap-reverse"><div t=a style="width:50px;">A</div><div t=b style="width:50px;height:20px">B</div><div t=d style="width:50px;margin:3px 0 4px">D</div></div>
            ,
            .browser = "c=0,0,400,50 | a=0,0,50,10 | b=50,0,50,20 | d=100,3,50,10",
        },
        .{
            .what = "wrap-reverse, align-items: end",
            .page =
            \\<div t=c style="display:flex;height:50px;align-items:end;flex-wrap:wrap-reverse"><div t=a style="width:50px;">A</div><div t=b style="width:50px;height:20px">B</div><div t=d style="width:50px;margin:3px 0 4px">D</div></div>
            ,
            .browser = "c=0,0,400,50 | a=0,40,50,10 | b=50,30,50,20 | d=100,36,50,10",
        },
        .{
            .what = "wrap-reverse, align-items: center",
            .page =
            \\<div t=c style="display:flex;height:50px;align-items:center;flex-wrap:wrap-reverse"><div t=a style="width:50px;">A</div><div t=b style="width:50px;height:20px">B</div><div t=d style="width:50px;margin:3px 0 4px">D</div></div>
            ,
            .browser = "c=0,0,400,50 | a=0,20,50,10 | b=50,15,50,20 | d=100,19.5,50,10",
        },
        .{
            .what = "without a height: stretch",
            .page =
            \\<div t=c style="display:flex;align-items:stretch"><div t=a style="width:50px">A</div><div t=b style="width:50px;height:30px">B</div></div>
            ,
            .browser = "c=0,0,400,30 | a=0,0,50,30 | b=50,0,50,30",
        },
        .{
            .what = "without a height: flex-end",
            .page =
            \\<div t=c style="display:flex;align-items:flex-end"><div t=a style="width:50px">A</div><div t=b style="width:50px;height:30px">B</div></div>
            ,
            .browser = "c=0,0,400,30 | a=0,20,50,10 | b=50,0,50,30",
        },
        .{
            .what = "without a height: center",
            .page =
            \\<div t=c style="display:flex;align-items:center"><div t=a style="width:50px">A</div><div t=b style="width:50px;height:30px">B</div></div>
            ,
            .browser = "c=0,0,400,30 | a=0,10,50,10 | b=50,0,50,30",
        },
        .{
            .what = "align-self wins",
            .page =
            \\<div t=c style="display:flex;height:50px;align-items:center"><div t=a style="align-self:flex-end">A</div><div t=b style="align-self:stretch">B</div><div t=d style="align-self:auto">D</div><div t=e style="align-self:start">E</div></div>
            ,
            .browser = "c=0,0,400,50 | a=0,40,10,10 | b=10,0,10,50 | d=20,20,10,10 | e=30,0,10,10",
        },
        .{
            .what = "stretched between a least and a largest height",
            .page =
            \\<div t=c style="display:flex;height:50px"><div t=a style="max-height:20px">A</div><div t=b style="min-height:70px">B</div></div>
            ,
            .browser = "c=0,0,400,50 | a=0,0,10,20 | b=10,0,10,70",
        },
        .{
            .what = "a stretched border box",
            .page =
            \\<div t=c style="display:flex;height:50px"><div t=a style="padding:5px;border:1px solid;margin:2px">A</div></div>
            ,
            .browser = "c=0,0,400,50 | a=2,2,22,46",
        },
        .{
            .what = "auto margins are not stretched",
            .page =
            \\<div t=c style="display:flex;height:50px"><div t=a style="margin:auto 0">A</div><div t=b style="margin-top:auto">B</div><div t=d style="margin-bottom:auto">D</div></div>
            ,
            .browser = "c=0,0,400,50 | a=0,20,10,10 | b=10,40,10,10 | d=20,0,10,10",
        },
        .{
            .what = "auto margins and an overflow",
            .page =
            \\<div t=c style="display:flex;height:20px"><div t=a style="margin:auto 0;height:30px">A</div><div t=b style="margin-top:auto;height:30px">B</div></div>
            ,
            .browser = "c=0,0,400,20 | a=0,0,10,30 | b=10,0,10,30",
        },
        .{
            .what = "an overflow: center and flex-end",
            .page =
            \\<div t=c style="display:flex;height:20px"><div t=a style="align-self:center;height:30px">A</div><div t=b style="align-self:flex-end;height:30px">B</div><div t=d style="align-self:safe center;height:30px">D</div></div>
            ,
            .browser = "c=0,0,400,20 | a=0,-5,10,30 | b=10,-10,10,30 | d=20,0,10,30",
        },
        .{
            .what = "a percentage of no height is not stretched",
            .page =
            \\<div t=c style="display:flex;"><div t=a style="height:50%">A</div><div t=b style="height:30px">B</div></div>
            ,
            .browser = "c=0,0,400,30 | a=0,0,10,10 | b=10,0,10,30",
        },
        .{
            .what = "a percentage of a height",
            .page =
            \\<div t=c style="display:flex;height:50px"><div t=a style="height:50%">A</div><div t=b style="height:30px">B</div></div>
            ,
            .browser = "c=0,0,400,50 | a=0,0,10,25 | b=10,0,10,30",
        },
        .{
            .what = "lines of their own",
            .page =
            \\<div t=c style="display:flex;flex-wrap:wrap;width:100px"><div t=a style="width:60px">A</div><div t=b style="width:40px;height:30px">B</div><div t=d style="width:60px;align-self:flex-end">D</div><div t=e style="width:40px;height:20px">E</div></div>
            ,
            .browser = "c=0,0,100,50 | a=0,0,60,30 | b=60,0,40,30 | d=0,40,60,10 | e=60,30,40,20",
        },
    });
}

test "items that are aligned by their baselines stand on one, and the container has one of its own (CSS Flexbox 1 8.3, 8.5)" {
    try test_page.expectBrowser(&.{
        .{
            .what = "the first lines are on one line",
            .page =
            \\<div t=c style="display:flex;align-items:baseline"><div t=a style="font-size:10px;">X</div><div t=b style="font-size:20px;">X</div><div t=d style="font-size:10px;margin-top:7px">X</div></div>
            ,
            .browser = "c=0,0,400,20 | a=0,8,10,10 | b=10,0,20,20 | d=30,8,10,10",
        },
        .{
            .what = "in a height",
            .page =
            \\<div t=c style="display:flex;align-items:baseline;height:50px"><div t=a style="font-size:10px;">X</div><div t=b style="font-size:20px;">X</div></div>
            ,
            .browser = "c=0,0,400,50 | a=0,8,10,10 | b=10,0,20,20",
        },
        .{
            .what = "one of two lines",
            .page =
            \\<div t=c style="display:flex;align-items:baseline"><div t=a style="width:20px">AA BB</div><div t=b style="font-size:20px;">X</div></div>
            ,
            .browser = "c=0,0,400,28 | a=0,8,20,20 | b=20,0,20,20",
        },
        .{
            .what = "by the last lines",
            .page =
            \\<div t=c style="display:flex;align-items:last baseline"><div t=a style="width:20px">AA BB</div><div t=b style="font-size:20px;">X</div></div>
            ,
            .browser = "c=0,0,400,22 | a=0,0,20,20 | b=20,2,20,20",
        },
        .{
            .what = "the last lines in a height",
            .page =
            \\<div t=c style="display:flex;align-items:last baseline;height:60px"><div t=a style="width:20px">AA BB</div><div t=b style="font-size:20px;">X</div></div>
            ,
            .browser = "c=0,0,400,60 | a=0,38,20,20 | b=20,40,20,20",
        },
        .{
            .what = "one without a line stands on its bottom edge",
            .page =
            \\<div t=c style="display:flex;align-items:baseline"><div t=a style="width:20px;height:25px;margin-bottom:5px"></div><div t=b style="font-size:10px;">X</div></div>
            ,
            .browser = "c=0,0,400,30 | a=0,0,20,25 | b=20,17,10,10",
        },
        .{
            .what = "some of them",
            .page =
            \\<div t=c style="display:flex;align-items:baseline"><div t=a style="font-size:10px;">X</div><div t=b style="font-size:20px;">X</div><div t=d style="align-self:flex-end;height:40px">D</div></div>
            ,
            .browser = "c=0,0,400,40 | a=0,8,10,10 | b=10,0,20,20 | d=30,0,10,40",
        },
        .{
            .what = "wrap-reverse",
            .page =
            \\<div t=c style="display:flex;align-items:baseline;flex-wrap:wrap-reverse;height:50px"><div t=a style="font-size:10px;">X</div><div t=b style="font-size:20px;">X</div></div>
            ,
            .browser = "c=0,0,400,50 | a=0,38,10,10 | b=10,30,20,20",
        },
        .{
            .what = "auto margins are out of it",
            .page =
            \\<div t=c style="display:flex;align-items:baseline;height:50px"><div t=a style="font-size:20px;">X</div><div t=b style="font-size:10px;margin-top:auto">X</div></div>
            ,
            .browser = "c=0,0,400,50 | a=0,0,20,20 | b=20,40,10,10",
        },
        .{
            .what = "in a column they stand at the start",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;align-items:baseline"><div t=a style="font-size:10px;">X</div><div t=b style="font-size:20px;margin-left:5px">X</div></div>
            ,
            .browser = "c=0,0,400,30 | a=5,0,10,10 | b=5,10,20,20",
        },
        .{
            .what = "an inline container is on its line by its first item",
            .page =
            \\XX<div t=c style="display:inline-flex;height:40px;align-items:center"><div t=a style="font-size:10px;">X</div><div t=b style="font-size:20px;">X</div></div><span t=s>Y</span>
            ,
            .browser = "c=20,0,30,40 | a=20,15,10,10 | b=30,10,20,20 | s=50,15,10,10",
        },
        .{
            .what = "an inline container by the items that share a baseline",
            .page =
            \\XX<div t=c style="display:inline-flex;height:40px;align-items:flex-end"><div t=a style="font-size:10px;">X</div><div t=b style="font-size:20px;align-self:baseline">X</div></div><span t=s>Y</span>
            ,
            .browser = "c=20,0,30,40 | a=20,30,10,10 | b=30,0,20,20 | s=50,8,10,10",
        },
        .{
            .what = "an inline container without items",
            .page =
            \\XX<div t=c style="display:inline-flex;height:40px;width:10px"></div><span t=s>Y</span>
            ,
            .browser = "c=20,0,10,40 | s=30,32,10,10",
        },
        .{
            .what = "an inline container whose first item has no line",
            .page =
            \\XX<div t=c style="display:inline-flex"><div t=a style="width:10px;height:25px"></div><div t=b style="font-size:10px;">X</div></div><span t=s>Y</span>
            ,
            .browser = "c=20,0,20,25 | a=20,0,10,25 | b=30,0,10,25 | s=40,17,10,10",
        },
        .{
            .what = "an inline column",
            .page =
            \\XX<div t=c style="display:inline-flex;flex-direction:column"><div t=a style="font-size:10px;">X</div><div t=b style="font-size:20px;">X</div></div><span t=s>Y</span>
            ,
            .browser = "c=20,0,20,30 | a=20,0,20,10 | b=20,10,20,20 | s=40,0,10,10",
        },
        .{
            .what = "an inline container that goes on on a second line",
            .page =
            \\XX<div t=c style="display:inline-flex;flex-wrap:wrap;width:30px"><div t=a style="font-size:20px;">X</div><div t=b style="font-size:10px;">YY</div></div><span t=s>Y</span>
            ,
            .browser = "c=20,0,30,30 | a=20,0,20,20 | b=20,20,20,10 | s=50,8,10,10",
        },
        .{
            .what = "a reversed one",
            .page =
            \\XX<div t=c style="display:inline-flex;flex-direction:row-reverse;align-items:flex-start"><div t=a style="font-size:20px;">X</div><div t=b style="font-size:10px;">X</div></div><span t=s>Y</span>
            ,
            .browser = "c=20,0,30,20 | a=30,0,20,20 | b=20,0,10,10 | s=50,0,10,10",
        },
        .{
            .what = "a container in a container",
            .page =
            \\<div t=c style="display:flex;align-items:baseline"><div t=a style="display:flex;padding-top:9px"><div t=x style="font-size:10px;">X</div></div><div t=b style="font-size:20px;">X</div></div>
            ,
            .browser = "c=0,0,400,21 | a=0,0,10,19 | x=0,9,10,10 | b=10,1,20,20",
        },
    });
}

test "a column flexes down: in a height its items share it, without one it is as high as they are (CSS Flexbox 1 9.2, 9.7, 9.8)" {
    try test_page.expectBrowser(&.{
        .{
            .what = "items below one another, as wide as the column",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;"><div t=a style="">A</div><div t=b style="height:20px">B</div></div>
            ,
            .browser = "c=0,0,400,30 | a=0,0,400,10 | b=0,10,400,20",
        },
        .{
            .what = "a factor in a height",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;height:100px"><div t=a style="flex:1">A</div><div t=b style="height:20px">B</div></div>
            ,
            .browser = "c=0,0,400,100 | a=0,0,400,80 | b=0,80,400,20",
        },
        .{
            .what = "a factor without a height",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;"><div t=a style="flex:1">A</div><div t=b style="height:20px">B</div></div>
            ,
            .browser = "c=0,0,400,30 | a=0,0,400,10 | b=0,10,400,20",
        },
        .{
            .what = "flex: 1 and a least height of the column",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;min-height:100px"><div t=a style="flex:1">A</div><div t=b style="height:20px">B</div></div>
            ,
            .browser = "c=0,0,400,100 | a=0,0,400,80 | b=0,80,400,20",
        },
        .{
            .what = "a least and a largest height",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;max-height:50px"><div t=a style="flex:0 1 40px">A</div><div t=b style="flex:0 1 40px">B</div></div>
            ,
            .browser = "c=0,0,400,50 | a=0,0,400,25 | b=0,25,400,25",
        },
        .{
            .what = "a basis in percent of no height is its content",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;"><div t=a style="flex:0 0 50%">A</div><div t=b style="height:20px">B</div></div>
            ,
            .browser = "c=0,0,400,30 | a=0,0,400,10 | b=0,10,400,20",
        },
        .{
            .what = "a basis in percent of a height",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;height:100px"><div t=a style="flex:0 0 50%">A</div><div t=b style="height:20px">B</div></div>
            ,
            .browser = "c=0,0,400,100 | a=0,0,400,50 | b=0,50,400,20",
        },
        .{
            .what = "a text holds its item",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;height:30px"><div t=a style="width:20px">AA BB CC</div><div t=b style="height:20px">B</div></div>
            ,
            .browser = "c=0,0,400,30 | a=0,0,20,30 | b=0,30,400,10",
        },
        .{
            .what = "a scroll container is pressed",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;height:30px"><div t=a style="width:20px;overflow:auto">AA BB CC</div><div t=b style="height:20px">B</div></div>
            ,
            .browser = "c=0,0,400,30 | a=0,0,20,18 | b=0,18,400,12",
        },
        .{
            .what = "an item with a height is pressed down to its text",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;height:30px"><div t=a style="height:40px">A</div><div t=b style="height:20px">B</div></div>
            ,
            .browser = "c=0,0,400,30 | a=0,0,400,20 | b=0,20,400,10",
        },
        .{
            .what = "align-items: flex-start, center and flex-end",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;align-items:flex-start"><div t=a style="">AAA</div><div t=b style="align-self:center">BB</div><div t=d style="align-self:flex-end">D</div></div>
            ,
            .browser = "c=0,0,400,30 | a=0,0,30,10 | b=190,10,20,10 | d=390,20,10,10",
        },
        .{
            .what = "a text that wraps, not stretched",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;width:50px;align-items:flex-start"><div t=a style="">AAA BBB</div><div t=b style="">B</div></div>
            ,
            .browser = "c=0,0,50,30 | a=0,0,50,20 | b=0,20,10,10",
        },
        .{
            .what = "a largest width and a stretch",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;"><div t=a style="max-width:100px">A</div><div t=b style="min-width:500px">B</div></div>
            ,
            .browser = "c=0,0,400,20 | a=0,0,100,10 | b=0,10,500,10",
        },
        .{
            .what = "auto margins across",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;"><div t=a style="margin:0 auto">AA</div><div t=b style="margin-left:auto">BB</div></div>
            ,
            .browser = "c=0,0,400,20 | a=190,0,20,10 | b=380,10,20,10",
        },
        .{
            .what = "auto margins down",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;height:100px"><div t=a style="">A</div><div t=b style="margin-top:auto">B</div></div>
            ,
            .browser = "c=0,0,400,100 | a=0,0,400,10 | b=0,90,400,10",
        },
        .{
            .what = "justify-content: center and space-between",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;height:100px;justify-content:center"><div t=a style="">A</div><div t=b style="">B</div></div>
            ,
            .browser = "c=0,0,400,100 | a=0,40,400,10 | b=0,50,400,10",
        },
        .{
            .what = "justify-content: space-between",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;height:100px;justify-content:space-between"><div t=a style="">A</div><div t=b style="">B</div><div t=d style="">D</div></div>
            ,
            .browser = "c=0,0,400,100 | a=0,0,400,10 | b=0,45,400,10 | d=0,90,400,10",
        },
        .{
            .what = "justify-content: right is as start",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;height:100px;justify-content:right"><div t=a style="">A</div></div>
            ,
            .browser = "c=0,0,400,100 | a=0,0,400,10",
        },
        .{
            .what = "a gap",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;row-gap:7px"><div t=a style="">A</div><div t=b style="">B</div></div>
            ,
            .browser = "c=0,0,400,27 | a=0,0,400,10 | b=0,17,400,10",
        },
        .{
            .what = "column-reverse",
            .page =
            \\<div t=c style="display:flex;flex-direction:column-reverse;"><div t=a style="">A</div><div t=b style="height:20px">B</div></div>
            ,
            .browser = "c=0,0,400,30 | a=0,20,400,10 | b=0,0,400,20",
        },
        .{
            .what = "column-reverse in a height",
            .page =
            \\<div t=c style="display:flex;flex-direction:column-reverse;height:100px"><div t=a style="">A</div><div t=b style="height:20px">B</div></div>
            ,
            .browser = "c=0,0,400,100 | a=0,90,400,10 | b=0,70,400,20",
        },
        .{
            .what = "column-reverse with an overflow",
            .page =
            \\<div t=c style="display:flex;flex-direction:column-reverse;height:20px"><div t=a style="flex:none;height:20px">A</div><div t=b style="flex:none;height:20px">B</div></div>
            ,
            .browser = "c=0,0,400,20 | a=0,0,400,20 | b=0,-20,400,20",
        },
        .{
            .what = "margins do not collapse",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;"><div t=a style="margin:10px 0">A</div><div t=b style="margin:10px 0">B</div></div>
            ,
            .browser = "c=0,0,400,60 | a=0,10,400,10 | b=0,40,400,10",
        },
        .{
            .what = "nor those of a block in an item",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;"><div t=a><div t=x style="margin:10px 0">X</div></div><div t=b style="">B</div></div>
            ,
            .browser = "c=0,0,400,40 | a=0,0,400,30 | x=0,10,400,10 | b=0,30,400,10",
        },
        .{
            .what = "a column that wraps in a height",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;height:50px;flex-wrap:wrap"><div t=a style="height:30px;width:40px">A</div><div t=b style="height:30px;width:50px">B</div><div t=d style="height:10px">D</div></div>
            ,
            .browser = "c=0,0,400,50 | a=0,0,40,30 | b=195,0,50,30 | d=195,30,205,10",
        },
        .{
            .what = "a column that wraps, its lines at the start",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;height:50px;flex-wrap:wrap;align-content:flex-start"><div t=a style="height:30px;width:40px">A</div><div t=b style="height:30px;width:50px">B</div><div t=d style="height:10px">D</div></div>
            ,
            .browser = "c=0,0,400,50 | a=0,0,40,30 | b=40,0,50,30 | d=40,30,50,10",
        },
        .{
            .what = "a column that wraps without a height has one line",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;flex-wrap:wrap"><div t=a style="height:30px;width:40px">A</div><div t=b style="height:30px;width:50px">B</div></div>
            ,
            .browser = "c=0,0,400,60 | a=0,0,40,30 | b=0,30,50,30",
        },
        .{
            .what = "a column that wraps at its largest height",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;max-height:50px;flex-wrap:wrap;align-content:flex-start"><div t=a style="height:30px;width:40px">A</div><div t=b style="height:30px;width:50px">B</div></div>
            ,
            .browser = "c=0,0,400,30 | a=0,0,40,30 | b=40,0,50,30",
        },
        .{
            .what = "a column right to left",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;direction:rtl;align-items:flex-start"><div t=a style="">AAA</div><div t=b style="width:50px">B</div></div>
            ,
            .browser = "c=0,0,400,20 | a=370,0,30,10 | b=350,10,50,10",
        },
        .{
            .what = "a column that wraps right to left",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;direction:rtl;height:50px;flex-wrap:wrap;align-content:flex-start"><div t=a style="height:30px;width:40px">A</div><div t=b style="height:30px;width:50px">B</div></div>
            ,
            .browser = "c=0,0,400,50 | a=360,0,40,30 | b=310,0,50,30",
        },
        .{
            .what = "a column that wraps in reverse",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;height:50px;flex-wrap:wrap-reverse;align-content:flex-start"><div t=a style="height:30px;width:40px">A</div><div t=b style="height:30px;width:50px">B</div></div>
            ,
            .browser = "c=0,0,400,50 | a=360,0,40,30 | b=310,0,50,30",
        },
    });
}

test "a percentage in an item is of the height that the container gives the item, where that is a definite one (CSS Flexbox 1 9.8)" {
    try test_page.expectBrowser(&.{
        .{
            .what = "in a stretched item of a container with a height",
            .page =
            \\<div t=c style="display:flex;height:50px"><div t=a><div t=p style="height:100%">P</div></div></div>
            ,
            .browser = "c=0,0,400,50 | a=0,0,10,50 | p=0,0,10,50",
        },
        .{
            .what = "in a stretched item of one without",
            .page =
            \\<div t=c style="display:flex;"><div t=a><div t=p style="height:100%">P</div></div><div t=b style="height:40px">B</div></div>
            ,
            .browser = "c=0,0,400,40 | a=0,0,10,40 | p=0,0,10,40 | b=10,0,10,40",
        },
        .{
            .what = "half of it",
            .page =
            \\<div t=c style="display:flex;"><div t=a><div t=p style="height:50%">P</div></div><div t=b style="height:40px">B</div></div>
            ,
            .browser = "c=0,0,400,40 | a=0,0,10,40 | p=0,0,10,20 | b=10,0,10,40",
        },
        .{
            .what = "in one that is not stretched",
            .page =
            \\<div t=c style="display:flex;align-items:flex-start"><div t=a><div t=p style="height:100%">P</div></div><div t=b style="height:40px">B</div></div>
            ,
            .browser = "c=0,0,400,40 | a=0,0,10,10 | p=0,0,10,10 | b=10,0,10,40",
        },
        .{
            .what = "in an item of a wrapping container",
            .page =
            \\<div t=c style="display:flex;flex-wrap:wrap"><div t=a><div t=p style="height:100%">P</div></div><div t=b style="height:40px">B</div></div>
            ,
            .browser = "c=0,0,400,40 | a=0,0,10,40 | p=0,0,10,40 | b=10,0,10,40",
        },
        .{
            .what = "in one held by its largest height",
            .page =
            \\<div t=c style="display:flex;height:50px"><div t=a style="max-height:30px"><div t=p style="height:100%">P</div></div></div>
            ,
            .browser = "c=0,0,400,50 | a=0,0,10,30 | p=0,0,10,30",
        },
        .{
            .what = "in a flexed item of a column with a height",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;height:100px"><div t=a style="flex:1"><div t=p style="height:100%">P</div></div><div t=b style="height:20px">B</div></div>
            ,
            .browser = "c=0,0,400,100 | a=0,0,400,80 | p=0,0,400,80 | b=0,80,400,20",
        },
        .{
            .what = "in a flexed item of a column without one",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;"><div t=a style="flex:1"><div t=p style="height:100%">P</div></div><div t=b style="height:20px">B</div></div>
            ,
            .browser = "c=0,0,400,30 | a=0,0,400,10 | p=0,0,400,10 | b=0,10,400,20",
        },
        .{
            .what = "in an item with a basis in px, of a column without a height",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;"><div t=a style="flex:0 0 40px"><div t=p style="height:100%">P</div></div></div>
            ,
            .browser = "c=0,0,400,40 | a=0,0,400,40 | p=0,0,400,40",
        },
        .{
            .what = "in an item of a column with a least height alone",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;min-height:100px"><div t=a style="flex:1"><div t=p style="height:100%">P</div></div></div>
            ,
            .browser = "c=0,0,400,100 | a=0,0,400,100 | p=0,0,400,10",
        },
        .{
            .what = "in an item with a height of a column",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;"><div t=a style="height:40px"><div t=p style="height:100%">P</div></div></div>
            ,
            .browser = "c=0,0,400,40 | a=0,0,400,40 | p=0,0,400,40",
        },
        .{
            .what = "two containers in one another",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;height:100px"><div t=a style="flex:1;display:flex"><div t=x><div t=p style="height:100%">P</div></div></div></div>
            ,
            .browser = "c=0,0,400,100 | a=0,0,400,100 | x=0,0,10,100 | p=0,0,10,100",
        },
        .{
            .what = "two containers in one another, without a height",
            .page =
            \\<div t=c style="display:flex;"><div t=a style="display:flex"><div t=x><div t=p style="height:100%">P</div></div></div><div t=b style="height:40px">B</div></div>
            ,
            .browser = "c=0,0,400,40 | a=0,0,10,40 | x=0,0,10,40 | p=0,0,10,40 | b=10,0,10,40",
        },
        .{
            .what = "a block between them",
            .page =
            \\<div t=c style="display:flex;height:50px"><div t=a><div t=x style="height:50%"><div t=p style="height:100%">P</div></div></div></div>
            ,
            .browser = "c=0,0,400,50 | a=0,0,10,50 | x=0,0,10,25 | p=0,0,10,25",
        },
        .{
            .what = "a picture that is as high as its item",
            .page =
            \\<div t=c style="display:flex;height:50px"><div t=a><canvas t=p width=20 height=20 style="height:100%"></canvas></div></div>
            ,
            .browser = "c=0,0,400,50 | a=0,0,50,50 | p=0,0,50,50",
        },
        .{
            .what = "a box with a scroll in it",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;height:100px"><div t=a style="height:20px">A</div><div t=b style="flex:1;overflow:auto"><div t=x style="height:200px">X</div></div></div>
            ,
            .browser = "c=0,0,400,100 | a=0,0,400,20 | b=0,20,400,80 | x=0,20,400,200",
        },
    });
}

test "what an item is: each element and each run of text, in the order that `order` has them, and nothing of what is positioned (CSS Flexbox 1 4, 4.1, 5.4)" {
    try test_page.expectBrowser(&.{
        .{
            .what = "texts beside elements",
            .page =
            \\<div t=c style="display:flex;">AA<div t=a style="">B</div>CCC <div t=b style="">D</div></div>
            ,
            .browser = "c=0,0,400,10 | a=20,0,10,10 | b=60,0,10,10",
        },
        .{
            .what = "white space alone is no item",
            .page =
            \\<div t=c style="display:flex;"> <div t=a style="">A</div> <div t=b style="">B</div> </div>
            ,
            .browser = "c=0,0,400,10 | a=0,0,10,10 | b=10,0,10,10",
        },
        .{
            .what = "nor where it is preserved",
            .page =
            \\<div t=c style="display:flex;white-space:pre">  <div t=a style="">A</div>  <div t=b style="">B</div></div>
            ,
            .browser = "c=0,0,400,10 | a=0,0,10,10 | b=10,0,10,10",
        },
        .{
            .what = "inline elements and floats are blocks",
            .page =
            \\<div t=c style="display:flex;"><span t=a style="width:50px;height:20px">A</span><div t=b style="float:right;width:30px">B</div><span t=d>D</span></div>
            ,
            .browser = "c=0,0,400,20 | a=0,0,50,20 | b=50,0,30,20 | d=80,0,10,20",
        },
        .{
            .what = "display: contents",
            .page =
            \\<div t=c style="display:flex;"><div style="display:contents"><div t=a style="">A</div><div t=b style="">B</div></div><div t=d style="">D</div></div>
            ,
            .browser = "c=0,0,400,10 | a=0,0,10,10 | b=10,0,10,10 | d=20,0,10,10",
        },
        .{
            .what = "order",
            .page =
            \\<div t=c style="display:flex;"><div t=a style="order:2">AAA</div><div t=b style="order:1">BB</div><div t=d style="">D</div><div t=e style="order:-1">EEEE</div></div>
            ,
            .browser = "c=0,0,400,10 | a=70,0,30,10 | b=50,0,20,10 | d=40,0,10,10 | e=0,0,40,10",
        },
        .{
            .what = "order in lines",
            .page =
            \\<div t=c style="display:flex;flex-wrap:wrap;width:50px"><div t=a style="order:1;width:30px">A</div><div t=b style="width:30px">B</div><div t=d style="width:20px">D</div></div>
            ,
            .browser = "c=0,0,50,20 | a=0,10,30,10 | b=0,0,30,10 | d=30,0,20,10",
        },
        .{
            .what = "a positioned child takes no place",
            .page =
            \\<div t=c style="display:flex;"><div t=a style="">A</div><div t=p style="position:absolute">PP</div><div t=b style="">B</div></div>
            ,
            .browser = "c=0,0,400,10 | a=0,0,10,10 | p=0,0,20,10 | b=10,0,10,10",
        },
        .{
            .what = "texts around a positioned child",
            .page =
            \\<div t=c style="display:flex;gap:10px">AA<div t=p style="position:absolute">PP</div>BB<div t=b style="">B</div></div>
            ,
            .browser = "c=0,0,400,10 | p=0,0,20,10 | b=60,0,10,10",
        },
        .{
            .what = "a relatively positioned item",
            .page =
            \\<div t=c style="display:flex;"><div t=a style="position:relative;left:5px;top:3px">A</div><div t=b style="">B</div></div>
            ,
            .browser = "c=0,0,400,10 | a=5,3,10,10 | b=10,0,10,10",
        },
        .{
            .what = "a table cell is a block",
            .page =
            \\<div t=c style="display:flex;"><div t=a style="display:table-cell">A</div><div t=b style="display:table-cell">B</div></div>
            ,
            .browser = "c=0,0,400,10 | a=0,0,10,10 | b=10,0,10,10",
        },
        .{
            .what = "a hidden item takes its place",
            .page =
            \\<div t=c style="display:flex;"><div t=a style="visibility:hidden">AA</div><div t=b style="">B</div></div>
            ,
            .browser = "c=0,0,400,10 | a=0,0,20,10 | b=20,0,10,10",
        },
        .{
            .what = "an item with display: none takes none",
            .page =
            \\<div t=c style="display:flex;gap:10px"><div t=a style="">A</div><div style="display:none">X</div><div t=b style="">B</div></div>
            ,
            .browser = "c=0,0,400,10 | a=0,0,10,10 | b=20,0,10,10",
        },
    });
}

test "an absolutely positioned child without insets stands where it would as the only item (CSS Flexbox 1 4.1)" {
    try test_page.expectBrowser(&.{
        .{
            .what = "justify-content: flex-start, align-items: flex-start",
            .page =
            \\<div t=c style="display:flex;height:60px;justify-content:flex-start;align-items:flex-start;"><div t=a style="width:50px">A</div><div t=p style="position:absolute;">PPP</div></div>
            ,
            .browser = "c=0,0,400,60 | a=0,0,50,10 | p=0,0,30,10",
        },
        .{
            .what = "justify-content: center, align-items: center",
            .page =
            \\<div t=c style="display:flex;height:60px;justify-content:center;align-items:center;"><div t=a style="width:50px">A</div><div t=p style="position:absolute;">PPP</div></div>
            ,
            .browser = "c=0,0,400,60 | a=175,25,50,10 | p=185,25,30,10",
        },
        .{
            .what = "justify-content: flex-end, align-items: flex-end",
            .page =
            \\<div t=c style="display:flex;height:60px;justify-content:flex-end;align-items:flex-end;"><div t=a style="width:50px">A</div><div t=p style="position:absolute;">PPP</div></div>
            ,
            .browser = "c=0,0,400,60 | a=350,50,50,10 | p=370,50,30,10",
        },
        .{
            .what = "justify-content: space-between, align-items: stretch",
            .page =
            \\<div t=c style="display:flex;height:60px;justify-content:space-between;align-items:stretch;"><div t=a style="width:50px">A</div><div t=p style="position:absolute;">PPP</div></div>
            ,
            .browser = "c=0,0,400,60 | a=0,0,50,60 | p=0,0,30,10",
        },
        .{
            .what = "justify-content: space-around, align-items: normal",
            .page =
            \\<div t=c style="display:flex;height:60px;justify-content:space-around;align-items:normal;"><div t=a style="width:50px">A</div><div t=p style="position:absolute;">PPP</div></div>
            ,
            .browser = "c=0,0,400,60 | a=175,0,50,60 | p=185,0,30,10",
        },
        .{
            .what = "justify-content: space-evenly, align-items: end",
            .page =
            \\<div t=c style="display:flex;height:60px;justify-content:space-evenly;align-items:end;"><div t=a style="width:50px">A</div><div t=p style="position:absolute;">PPP</div></div>
            ,
            .browser = "c=0,0,400,60 | a=175,50,50,10 | p=185,50,30,10",
        },
        .{
            .what = "justify-content: right, align-items: baseline",
            .page =
            \\<div t=c style="display:flex;height:60px;justify-content:right;align-items:baseline;"><div t=a style="width:50px">A</div><div t=p style="position:absolute;">PPP</div></div>
            ,
            .browser = "c=0,0,400,60 | a=350,0,50,10 | p=370,0,30,10",
        },
        .{
            .what = "row-reverse",
            .page =
            \\<div t=c style="display:flex;height:60px;justify-content:flex-start;align-items:flex-start;flex-direction:row-reverse"><div t=a style="width:50px">A</div><div t=p style="position:absolute;">PPP</div></div>
            ,
            .browser = "c=0,0,400,60 | a=350,0,50,10 | p=370,0,30,10",
        },
        .{
            .what = "row-reverse, flex-end",
            .page =
            \\<div t=c style="display:flex;height:60px;justify-content:flex-end;align-items:flex-start;flex-direction:row-reverse"><div t=a style="width:50px">A</div><div t=p style="position:absolute;">PPP</div></div>
            ,
            .browser = "c=0,0,400,60 | a=0,0,50,10 | p=0,0,30,10",
        },
        .{
            .what = "wrap-reverse",
            .page =
            \\<div t=c style="display:flex;height:60px;justify-content:flex-start;align-items:flex-start;flex-wrap:wrap-reverse"><div t=a style="width:50px">A</div><div t=p style="position:absolute;">PPP</div></div>
            ,
            .browser = "c=0,0,400,60 | a=0,50,50,10 | p=0,50,30,10",
        },
        .{
            .what = "wrap-reverse, stretch",
            .page =
            \\<div t=c style="display:flex;height:60px;justify-content:flex-start;align-items:stretch;flex-wrap:wrap-reverse"><div t=a style="width:50px">A</div><div t=p style="position:absolute;">PPP</div></div>
            ,
            .browser = "c=0,0,400,60 | a=0,0,50,60 | p=0,50,30,10",
        },
        .{
            .what = "a column",
            .page =
            \\<div t=c style="display:flex;height:60px;justify-content:center;align-items:flex-end;flex-direction:column"><div t=a style="width:50px">A</div><div t=p style="position:absolute;">PPP</div></div>
            ,
            .browser = "c=0,0,400,60 | a=350,25,50,10 | p=370,25,30,10",
        },
        .{
            .what = "a column in reverse",
            .page =
            \\<div t=c style="display:flex;height:60px;justify-content:flex-start;align-items:center;flex-direction:column-reverse"><div t=a style="width:50px">A</div><div t=p style="position:absolute;">PPP</div></div>
            ,
            .browser = "c=0,0,400,60 | a=175,50,50,10 | p=185,50,30,10",
        },
        .{
            .what = "right to left",
            .page =
            \\<div t=c style="display:flex;height:60px;justify-content:flex-start;align-items:flex-start;direction:rtl"><div t=a style="width:50px">A</div><div t=p style="position:absolute;">PPP</div></div>
            ,
            .browser = "c=0,0,400,60 | a=350,0,50,10 | p=370,0,30,10",
        },
        .{
            .what = "margins",
            .page =
            \\<div t=c style="display:flex;height:60px;justify-content:center;align-items:center;"><div t=a style="width:50px">A</div><div t=p style="position:absolute;margin:4px 6px 8px 10px">PPP</div></div>
            ,
            .browser = "c=0,0,400,60 | a=175,25,50,10 | p=187,23,30,10",
        },
        .{
            .what = "auto margins are none",
            .page =
            \\<div t=c style="display:flex;height:60px;justify-content:flex-end;align-items:flex-end;"><div t=a style="width:50px">A</div><div t=p style="position:absolute;margin:auto">PPP</div></div>
            ,
            .browser = "c=0,0,400,60 | a=350,50,50,10 | p=370,50,30,10",
        },
        .{
            .what = "align-self",
            .page =
            \\<div t=c style="display:flex;height:60px;justify-content:center;align-items:flex-start;"><div t=a style="width:50px">A</div><div t=p style="position:absolute;align-self:flex-end">PPP</div></div>
            ,
            .browser = "c=0,0,400,60 | a=175,0,50,10 | p=185,50,30,10",
        },
        .{
            .what = "one inset",
            .page =
            \\<div t=c style="display:flex;height:60px;justify-content:center;align-items:center;"><div t=a style="width:50px">A</div><div t=p style="position:absolute;left:7px">PPP</div></div>
            ,
            .browser = "c=0,0,400,60 | a=175,25,50,10 | p=7,25,30,10",
        },
        .{
            .what = "the other",
            .page =
            \\<div t=c style="display:flex;height:60px;justify-content:center;align-items:center;"><div t=a style="width:50px">A</div><div t=p style="position:absolute;top:7px">PPP</div></div>
            ,
            .browser = "c=0,0,400,60 | a=175,25,50,10 | p=185,7,30,10",
        },
        .{
            .what = "a long text has the room on both sides of the middle",
            .page =
            \\<div t=c style="display:flex;height:60px;justify-content:center;align-items:center;padding-left:200px"><div t=p style="position:absolute">AAAA BBBB CCCC DDDD EEEE FFFF GGGG HHHH IIII</div></div>
            ,
            .browser = "c=0,0,400,60 | p=200,15,200,30",
        },
        .{
            .what = "a container with a frame",
            .page =
            \\<div t=c style="display:flex;width:200px;height:60px;padding:5px;border:3px solid;justify-content:center;align-items:flex-end"><div t=p style="position:absolute">PPP</div></div>
            ,
            .browser = "c=0,0,216,76 | p=93,58,30,10",
        },
    });
}

test "a container that is as wide as what it holds: beside one another in a row, the widest in a column (CSS Flexbox 1 9.9)" {
    try test_page.expectBrowser(&.{
        .{
            .what = "a row",
            .page =
            \\<div t=c style="float:left;display:flex;"><div t=a style="">AAA</div><div t=b style="margin:0 5px">BB</div></div>
            ,
            .browser = "c=0,0,60,10 | a=0,0,30,10 | b=35,0,20,10",
        },
        .{
            .what = "a row with a gap",
            .page =
            \\<div t=c style="float:left;display:flex;gap:10px"><div t=a style="">AAA</div><div t=b style="">BB</div></div>
            ,
            .browser = "c=0,0,60,10 | a=0,0,30,10 | b=40,0,20,10",
        },
        .{
            // CSS Gaps 1 2.3 says none; so in Chrome and Firefox (flex.zig `begin`).
            .what = "a gap in percent is of the width that the contents made without it",
            .page =
            \\<div t=c style="float:left;display:flex;column-gap:10%"><div t=a style="">AAA</div><div t=b style="">BB</div></div>
            ,
            .browser = "c=0,0,50,10 | a=0,0,30,10 | b=35,0,20,10",
        },
        .{
            .what = "and the items shrink for it where they can",
            .page =
            \\<div t=o style="display:flex"><div t=c style="display:flex;column-gap:10%"><div t=a style="width:50px">AAA</div><div t=b style="width:50px">BB</div></div></div>
            ,
            .browser = "o=0,0,400,10 | c=0,0,100,10 | a=0,0,45,10 | b=55,0,45,10",
        },
        .{
            .what = "a gap in percent of a least height is none",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;min-height:100px;row-gap:10%"><div t=a style="">AAA</div><div t=b style="">BB</div></div>
            ,
            .browser = "c=0,0,400,100 | a=0,0,400,10 | b=0,10,400,10",
        },
        .{
            .what = "a row of factors",
            .page =
            \\<div t=c style="float:left;display:flex;"><div t=a style="flex:1">AAA</div><div t=b style="flex:1">B</div></div>
            ,
            .browser = "c=0,0,40,10 | a=0,0,30,10 | b=30,0,10,10",
        },
        .{
            .what = "a basis that an item cannot leave",
            .page =
            \\<div t=c style="float:left;display:flex;"><div t=a style="flex:0 0 50px">AAA</div><div t=b style="flex:0 0 10px">BBB</div></div>
            ,
            .browser = "c=0,0,80,10 | a=0,0,50,10 | b=50,0,30,10",
        },
        .{
            .what = "a basis that it can",
            .page =
            \\<div t=c style="float:left;display:flex;"><div t=a style="flex:0 1 50px">AAA</div><div t=b style="flex:1 0 10px">BBB</div></div>
            ,
            .browser = "c=0,0,60,10 | a=0,0,30,10 | b=30,0,30,10",
        },
        .{
            .what = "a basis of 0",
            .page =
            \\<div t=c style="float:left;display:flex;"><div t=a style="flex:0 0 0px">AAA</div><div t=b style="">BBB</div></div>
            ,
            .browser = "c=0,0,60,10 | a=0,0,30,10 | b=30,0,30,10",
        },
        .{
            .what = "percentages",
            .page =
            \\<div t=c style="float:left;display:flex;"><div t=a style="width:50%">AAA</div><div t=b style="">BBB</div></div>
            ,
            .browser = "c=0,0,60,10 | a=0,0,30,10 | b=30,0,30,10",
        },
        .{
            .what = "a row that wraps",
            .page =
            \\<div t=c style="float:left;display:flex;flex-wrap:wrap"><div t=a style="">AAA</div><div t=b style="">BBB</div></div>
            ,
            .browser = "c=0,0,60,10 | a=0,0,30,10 | b=30,0,30,10",
        },
        .{
            .what = "a row that wraps where there is no room",
            .page =
            \\<div style="width:50px"><div t=c style="float:left;display:flex;flex-wrap:wrap"><div t=a style="">AAA</div><div t=b style="">BBB</div></div></div>
            ,
            .browser = "c=0,0,50,20 | a=0,0,30,10 | b=0,10,30,10",
        },
        .{
            .what = "a row that does not, there",
            .page =
            \\<div style="width:50px"><div t=c style="float:left;display:flex;"><div t=a style="">AAA AA</div><div t=b style="">BBB B</div></div></div>
            ,
            .browser = "c=0,0,60,20 | a=0,0,30,20 | b=30,0,30,20",
        },
        .{
            .what = "min-content",
            .page =
            \\<div t=c style="display:flex;width:min-content"><div t=a style="">AAA AA</div><div t=b style="">BBB B</div></div>
            ,
            .browser = "c=0,0,60,20 | a=0,0,30,20 | b=30,0,30,20",
        },
        .{
            .what = "min-content of a row that wraps",
            .page =
            \\<div t=c style="display:flex;flex-wrap:wrap;width:min-content"><div t=a style="">AAA AA</div><div t=b style="">BBBB B</div></div>
            ,
            .browser = "c=0,0,40,40 | a=0,0,40,20 | b=0,20,40,20",
        },
        .{
            .what = "max-content",
            .page =
            \\<div t=c style="display:flex;width:max-content"><div t=a style="">AAA AA</div><div t=b style="">BBB B</div></div>
            ,
            .browser = "c=0,0,110,10 | a=0,0,60,10 | b=60,0,50,10",
        },
        .{
            .what = "a column",
            .page =
            \\<div t=c style="float:left;display:flex;flex-direction:column"><div t=a style="">AAA</div><div t=b style="margin:0 5px">BBBB</div></div>
            ,
            .browser = "c=0,0,50,20 | a=0,0,50,10 | b=5,10,40,10",
        },
        .{
            .what = "a column that wraps in a height",
            .page =
            \\<div t=c style="float:left;display:flex;flex-direction:column;flex-wrap:wrap;height:50px"><div t=a style="height:30px">AAA</div><div t=b style="height:30px">BBBB</div></div>
            ,
            .browser = "c=0,0,70,50 | a=0,0,30,30 | b=30,0,40,30",
        },
        .{
            .what = "least and largest widths",
            .page =
            \\<div t=c style="float:left;display:flex;"><div t=a style="min-width:50px">A</div><div t=b style="max-width:20px">BBBB</div></div>
            ,
            .browser = "c=0,0,70,10 | a=0,0,50,10 | b=50,0,20,10",
        },
        .{
            .what = "in one another",
            .page =
            \\<div t=c style="float:left;display:flex;"><div t=a style="display:flex"><div t=x style="">XX</div><div t=y style="">YYY</div></div><div t=b style="">B</div></div>
            ,
            .browser = "c=0,0,60,10 | a=0,0,50,10 | x=0,0,20,10 | y=20,0,30,10 | b=50,0,10,10",
        },
        .{
            .what = "an inline container",
            .page =
            \\XX<div t=c style="display:inline-flex"><div t=a style="">AAA</div><div t=b style="">BB</div></div>
            ,
            .browser = "c=20,0,50,10 | a=20,0,30,10 | b=50,0,20,10",
        },
        .{
            .what = "a scroll container as an item",
            .page =
            \\<div t=c style="float:left;display:flex;"><div t=a style="overflow:hidden">AAA</div><div t=b style="">B</div></div>
            ,
            .browser = "c=0,0,40,10 | a=0,0,30,10 | b=30,0,10,10",
        },
        .{
            .what = "an item with a frame",
            .page =
            \\<div t=c style="float:left;display:flex;"><div t=a style="padding:0 5px;border:1px solid">AAA</div><div t=b style="width:20px;box-sizing:border-box;padding:0 5px">B</div></div>
            ,
            .browser = "c=0,0,62,12 | a=0,0,42,12 | b=42,0,20,12",
        },
    });
}

test "an item with an aspect ratio has its size in one axis from the other (CSS Flexbox 1 9.2, 4.5, CSS Sizing 4)" {
    try test_page.expectBrowser(&.{
        .{
            .what = "its width from its height",
            .page =
            \\<div t=c style="display:flex;"><div t=a style="height:40px;aspect-ratio:2/1"></div><div t=b style="width:20px">B</div></div>
            ,
            .browser = "c=0,0,400,40 | a=0,0,80,40 | b=80,0,20,40",
        },
        .{
            .what = "its width from a stretched height",
            .page =
            \\<div t=c style="display:flex;height:50px"><div t=a style="aspect-ratio:2/1"></div><div t=b style="width:20px">B</div></div>
            ,
            .browser = "c=0,0,400,50 | a=0,0,100,50 | b=100,0,20,50",
        },
        .{
            .what = "its height from its width",
            .page =
            \\<div t=c style="display:flex;align-items:flex-start"><div t=a style="width:40px;aspect-ratio:2/1"></div><div t=b style="width:20px">B</div></div>
            ,
            .browser = "c=0,0,400,20 | a=0,0,40,20 | b=40,0,20,10",
        },
        .{
            .what = "its height from a flexed width",
            .page =
            \\<div t=c style="display:flex;align-items:flex-start"><div t=a style="flex:1;aspect-ratio:4/1"></div><div t=b style="width:200px">B</div></div>
            ,
            .browser = "c=0,0,400,50 | a=0,0,200,50 | b=200,0,200,10",
        },
        .{
            .what = "in a column, its height from the column's width",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;width:100px"><div t=a style="aspect-ratio:2/1"></div><div t=b style="height:20px">B</div></div>
            ,
            .browser = "c=0,0,100,70 | a=0,0,100,50 | b=0,50,100,20",
        },
        .{
            .what = "in a column at the start",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;width:100px;align-items:flex-start"><div t=a style="width:40px;aspect-ratio:2/1"></div><div t=b style="height:20px">B</div></div>
            ,
            .browser = "c=0,0,100,40 | a=0,0,40,20 | b=0,20,10,20",
        },
        .{
            .what = "a picture's height follows its width",
            .page =
            \\<div t=c style="display:flex;align-items:flex-start"><canvas t=a width=100 height=50 style="flex:1"></canvas><div t=b style="width:200px">B</div></div>
            ,
            .browser = "c=0,0,400,100 | a=0,0,200,100 | b=200,0,200,10",
        },
        .{
            .what = "a picture is stretched",
            .page =
            \\<div t=c style="display:flex;height:60px"><canvas t=a width=20 height=10></canvas><div t=b style="width:20px">B</div></div>
            ,
            .browser = "c=0,0,400,60 | a=0,0,120,60 | b=120,0,20,60",
        },
        .{
            .what = "a picture that is pressed",
            .page =
            \\<div t=c style="display:flex;width:100px;align-items:flex-start"><canvas t=a width=100 height=50></canvas><div t=b style="width:100px;flex:none">B</div></div>
            ,
            .browser = "c=0,0,100,50 | a=0,0,100,50 | b=100,0,100,10",
        },
        .{
            .what = "a picture with min-width: 0",
            .page =
            \\<div t=c style="display:flex;width:100px;align-items:flex-start"><canvas t=a width=100 height=50 style="min-width:0"></canvas><div t=b style="width:80px;flex:none">B</div></div>
            ,
            .browser = "c=0,0,100,10 | a=0,0,20,10 | b=20,0,80,10",
        },
        .{
            .what = "a picture with a height",
            .page =
            \\<div t=c style="display:flex;align-items:flex-start"><canvas t=a width=100 height=50 style="height:20px"></canvas><div t=b style="width:20px">B</div></div>
            ,
            .browser = "c=0,0,400,20 | a=0,0,40,20 | b=40,0,20,10",
        },
        .{
            .what = "a picture with a largest height",
            .page =
            \\<div t=c style="display:flex;align-items:flex-start"><canvas t=a width=100 height=50 style="max-height:20px"></canvas><div t=b style="width:20px">B</div></div>
            ,
            .browser = "c=0,0,400,20 | a=0,0,40,20 | b=40,0,20,10",
        },
        .{
            .what = "pictures in a column",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;width:60px;align-items:flex-start"><canvas t=a width=100 height=50 style="width:100%"></canvas><canvas t=b width=20 height=10></canvas></div>
            ,
            .browser = "c=0,0,60,40 | a=0,0,60,30 | b=0,30,20,10",
        },
        .{
            .what = "a stretched picture in a column",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;width:60px"><canvas t=a width=20 height=10></canvas></div>
            ,
            .browser = "c=0,0,60,30 | a=0,0,60,30",
        },
    });
}

test "the axes of a container are those of its writing mode (CSS Flexbox 1 2, 5.1)" {
    try test_page.expectBrowser(&.{
        .{
            .what = "vertical-rl: a row goes down",
            .page =
            \\<div t=c style="writing-mode:vertical-rl;display:flex;width:100px;height:100px"><div t=a style="writing-mode:horizontal-tb;width:30px;height:20px"></div><div t=b style="writing-mode:horizontal-tb;width:40px;height:30px"></div></div>
            ,
            .browser = "c=0,0,100,100 | a=70,0,30,20 | b=60,20,40,30",
        },
        .{
            .what = "vertical-lr: a row goes down",
            .page =
            \\<div t=c style="writing-mode:vertical-lr;display:flex;width:100px;height:100px"><div t=a style="writing-mode:horizontal-tb;width:30px;height:20px"></div><div t=b style="writing-mode:horizontal-tb;width:40px;height:30px"></div></div>
            ,
            .browser = "c=0,0,100,100 | a=0,0,30,20 | b=0,20,40,30",
        },
        .{
            .what = "vertical-rl: a column goes to the left",
            .page =
            \\<div t=c style="writing-mode:vertical-rl;display:flex;width:100px;height:100px;flex-direction:column"><div t=a style="writing-mode:horizontal-tb;width:30px;height:20px"></div><div t=b style="writing-mode:horizontal-tb;width:40px;height:30px"></div></div>
            ,
            .browser = "c=0,0,100,100 | a=70,0,30,20 | b=30,0,40,30",
        },
        .{
            .what = "vertical-lr: a column goes to the right",
            .page =
            \\<div t=c style="writing-mode:vertical-lr;display:flex;width:100px;height:100px;flex-direction:column"><div t=a style="writing-mode:horizontal-tb;width:30px;height:20px"></div><div t=b style="writing-mode:horizontal-tb;width:40px;height:30px"></div></div>
            ,
            .browser = "c=0,0,100,100 | a=0,0,30,20 | b=30,0,40,30",
        },
        .{
            .what = "vertical-rl: factors",
            .page =
            \\<div t=c style="writing-mode:vertical-rl;display:flex;width:100px;height:100px"><div t=a style="writing-mode:horizontal-tb;width:30px;flex:1"></div><div t=b style="writing-mode:horizontal-tb;width:40px;height:30px"></div></div>
            ,
            .browser = "c=0,0,100,100 | a=70,0,30,70 | b=60,70,40,30",
        },
        .{
            .what = "vertical-rl: flex-end across",
            .page =
            \\<div t=c style="writing-mode:vertical-rl;display:flex;width:100px;height:100px;align-items:flex-end"><div t=a style="writing-mode:horizontal-tb;width:30px;height:20px"></div><div t=b style="writing-mode:horizontal-tb;width:40px;height:30px"></div></div>
            ,
            .browser = "c=0,0,100,100 | a=0,0,30,20 | b=0,20,40,30",
        },
        .{
            .what = "vertical-lr: flex-end across and centred",
            .page =
            \\<div t=c style="writing-mode:vertical-lr;display:flex;width:100px;height:100px;align-items:flex-end;justify-content:center"><div t=a style="writing-mode:horizontal-tb;width:30px;height:20px"></div><div t=b style="writing-mode:horizontal-tb;width:40px;height:30px"></div></div>
            ,
            .browser = "c=0,0,100,100 | a=70,25,30,20 | b=60,45,40,30",
        },
        .{
            .what = "vertical-rl: right to left",
            .page =
            \\<div t=c style="writing-mode:vertical-rl;display:flex;direction:rtl;width:100px;height:100px"><div t=a style="writing-mode:horizontal-tb;width:30px;height:20px"></div><div t=b style="writing-mode:horizontal-tb;width:40px;height:30px"></div></div>
            ,
            .browser = "c=0,0,100,100 | a=70,80,30,20 | b=60,50,40,30",
        },
        .{
            .what = "vertical-rl: wraps to the left",
            .page =
            \\<div t=c style="writing-mode:vertical-rl;display:flex;width:100px;height:50px;flex-wrap:wrap;align-content:flex-start"><div t=a style="writing-mode:horizontal-tb;width:30px;height:30px"></div><div t=b style="writing-mode:horizontal-tb;width:40px;height:30px"></div></div>
            ,
            .browser = "c=0,0,100,50 | a=70,0,30,30 | b=30,0,40,30",
        },
        .{
            .what = "vertical-rl: a gap",
            .page =
            \\<div t=c style="writing-mode:vertical-rl;display:flex;width:100px;height:100px;gap:5px 7px"><div t=a style="writing-mode:horizontal-tb;width:30px;height:20px"></div><div t=b style="writing-mode:horizontal-tb;width:40px;height:30px"></div></div>
            ,
            .browser = "c=0,0,100,100 | a=70,0,30,20 | b=60,27,40,30",
        },
    });
}

test "what pages are made of: a bar, an application, cards, a picture beside its text, a box in the middle, a form" {
    try test_page.expectBrowser(&.{
        .{
            .what = "a bar",
            .page =
            \\<div t=c style="display:flex;align-items:center;justify-content:space-between;padding:10px"><div t=l style="">LOGO</div><div t=m style="display:flex;gap:10px"><div t=x style="">ONE</div><div t=y style="">TWO</div></div><div t=b style="padding:2px 6px">GO</div></div>
            ,
            .browser = "c=0,0,400,34 | l=10,12,40,10 | m=169,12,70,10 | x=169,12,30,10 | y=209,12,30,10 | b=358,10,32,14",
        },
        .{
            .what = "an application that fills a height",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;height:200px"><div t=h style="flex:none;padding:5px">HEAD</div><div t=m style="flex:1;display:flex;min-height:0"><div t=n style="width:80px;flex:none">NAV</div><div t=x style="flex:1;overflow:auto"><div t=y style="height:500px">LONG</div></div></div><div t=f style="flex:none">FOOT</div></div>
            ,
            .browser = "c=0,0,400,200 | h=0,0,400,20 | m=0,20,400,170 | n=0,20,80,170 | x=80,20,320,170 | y=80,20,320,500 | f=0,190,400,10",
        },
        .{
            .what = "cards",
            .page =
            \\<div t=c style="display:flex;flex-wrap:wrap;gap:10px"><div t=a style="flex:1 1 150px;display:flex;flex-direction:column"><div t=at style="">AA</div><div t=af style="margin-top:auto">F</div></div><div t=b style="flex:1 1 150px;display:flex;flex-direction:column"><div t=bt style="">AAAA BBBB CCCC DDDD EEEE</div><div t=bf style="margin-top:auto">F</div></div><div t=d style="flex:1 1 150px;display:flex;flex-direction:column"><div t=dt style="">AA</div><div t=df style="margin-top:auto">F</div></div></div>
            ,
            .browser = "c=0,0,400,60 | a=0,0,195,30 | at=0,0,195,10 | af=0,20,195,10 | b=205,0,195,30 | bt=205,0,195,20 | bf=205,20,195,10 | d=0,40,400,20 | dt=0,40,400,10 | df=0,50,400,10",
        },
        .{
            .what = "a picture beside its text",
            .page =
            \\<div t=c style="display:flex;gap:8px"><canvas t=i width=40 height=40 style="flex:none"></canvas><div t=x style="min-width:0"><div t=h style="">TITLE</div><div t=p style="">AAAA BBBB CCCC DDDD EEEE FFFF GGGG HHHH IIII</div></div></div>
            ,
            .browser = "c=0,0,400,40 | i=0,0,40,40 | x=48,0,352,40 | h=48,0,352,10 | p=48,10,352,20",
        },
        .{
            .what = "a box in the middle",
            .page =
            \\<div t=c style="display:flex;align-items:center;justify-content:center;min-height:150px"><div t=a style="max-width:200px;padding:10px"><div t=p style="">AAAA BBBB CCCC DDDD EEEE FFFF</div></div></div>
            ,
            .browser = "c=0,0,400,150 | a=90,55,220,40 | p=100,65,200,20",
        },
        .{
            .what = "a form",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;gap:6px;width:200px"><div t=a style="display:flex"><div t=x style="flex:1;height:20px"></div><div t=y style="padding:0 8px;height:20px">OK</div></div><div t=b style="align-self:flex-end">LINK</div></div>
            ,
            .browser = "c=0,0,200,36 | a=0,0,200,20 | x=0,0,164,20 | y=164,0,36,20 | b=160,26,40,10",
        },
    });
}

test "a height that is definite makes the width of a picture or of a box with a ratio, and with it that of what is as wide as its contents (CSS Sizing 3 5.2; CSS Sizing 4 5.1)" {
    try test_page.expectBrowser(&.{
        .{
            .what = "a picture in a float",
            .page =
            \\<div t=c style="float:left;height:50px"><canvas t=p width=20 height=20 style="height:100%"></canvas></div>
            ,
            .browser = "c=0,0,50,50 | p=0,0,50,50",
        },
        .{
            .what = "in an inline-block",
            .page =
            \\<div t=c style="display:inline-block;height:50px;padding:5px;box-sizing:border-box"><canvas t=p width=20 height=20 style="height:100%"></canvas></div>
            ,
            .browser = "c=0,0,50,50 | p=5,5,40,40",
        },
        .{
            .what = "a percentage of a percentage",
            .page =
            \\<div style="height:100px"><div t=c style="float:left;height:50%"><div t=d style="height:50%"><canvas t=p width=20 height=20 style="height:100%"></canvas></div></div></div>
            ,
            .browser = "c=0,0,25,50 | d=0,0,25,25 | p=0,0,25,25",
        },
        .{
            .what = "a height that is of no definite one",
            .page =
            \\<div t=c style="float:left"><div t=d style="height:100%"><canvas t=p width=20 height=20 style="height:100%"></canvas></div></div>
            ,
            .browser = "c=0,0,20,22 | d=0,0,20,22 | p=0,0,20,20",
        },
        .{
            .what = "a least and a largest height",
            .page =
            \\<div t=c style="float:left;height:50px;max-height:40px"><div t=d style="height:100%;min-height:30px"><canvas t=p width=20 height=20 style="height:100%"></canvas></div></div>
            ,
            .browser = "c=0,0,40,40 | d=0,0,40,40 | p=0,0,40,40",
        },
        .{
            .what = "one that is no higher than what it is in",
            .page =
            \\<div t=c style="float:left;height:10px"><canvas t=p width=20 height=20 style="max-height:100%"></canvas></div>
            ,
            .browser = "c=0,0,10,10 | p=0,0,10,10",
        },
        .{
            .what = "in an item of a row",
            .page =
            \\<div t=c style="display:flex;height:60px"><div t=a style="padding:5px"><canvas t=p width=20 height=20 style="height:100%"></canvas></div><div t=b style="">B</div></div>
            ,
            .browser = "c=0,0,400,60 | a=0,0,60,60 | p=5,5,50,50 | b=60,0,10,60",
        },
        .{
            .what = "in an item that has its own height",
            .page =
            \\<div t=c style="display:flex;height:60px"><div t=a style="height:50%"><canvas t=p width=20 height=20 style="height:100%"></canvas></div><div t=b style="">B</div></div>
            ,
            .browser = "c=0,0,400,60 | a=0,0,30,30 | p=0,0,30,30 | b=30,0,10,60",
        },
        .{
            .what = "in an item that is not stretched",
            .page =
            \\<div t=c style="display:flex;height:60px;align-items:center"><div t=a style=""><canvas t=p width=20 height=20 style="height:100%"></canvas></div><div t=b style="">B</div></div>
            ,
            .browser = "c=0,0,400,60 | a=0,19,20,22 | p=0,19,20,20 | b=20,25,10,10",
        },
        .{
            .what = "in an item of an item",
            .page =
            \\<div t=c style="display:flex;height:60px"><div t=a style="display:flex"><div t=d style=""><canvas t=p width=20 height=20 style="height:100%"></canvas></div></div><div t=b style="">B</div></div>
            ,
            .browser = "c=0,0,400,60 | a=0,0,60,60 | d=0,0,60,60 | p=0,0,60,60 | b=60,0,10,60",
        },
        .{
            .what = "in an item of a row in a block in one",
            .page =
            \\<div t=c style="display:flex;height:60px"><div t=a style=""><div t=e style="display:flex;height:50%"><div t=d style=""><canvas t=p width=20 height=20 style="height:100%"></canvas></div></div></div><div t=b style="">B</div></div>
            ,
            .browser = "c=0,0,400,60 | a=0,0,30,60 | e=0,0,30,30 | d=0,0,30,30 | p=0,0,30,30 | b=30,0,10,60",
        },
        .{
            .what = "in an item of a row that may have many lines",
            .page =
            \\<div t=c style="display:flex;flex-wrap:wrap;height:60px"><div t=a style=""><canvas t=p width=20 height=20 style="height:100%"></canvas></div><div t=b style="">B</div></div>
            ,
            .browser = "c=0,0,400,60 | a=0,0,20,60 | p=0,0,60,60 | b=20,0,10,60",
        },
        .{
            .what = "in an item of a column",
            .page =
            \\<div t=c style="display:inline-flex;flex-direction:column;height:60px"><div t=a style="height:50%"><canvas t=p width=20 height=20 style="height:100%"></canvas></div><div t=b style="flex:1"><canvas t=q width=20 height=20 style="height:100%"></canvas></div></div>
            ,
            .browser = "c=0,0,30,60 | a=0,0,30,30 | p=0,0,30,30 | b=0,30,30,30 | q=0,30,30,30",
        },
        .{
            .what = "a picture that is an item, in a container as wide as its contents",
            .page =
            \\<div t=c style="display:inline-flex;height:60px"><canvas t=p width=20 height=20 style=""></canvas><div t=b style="">B</div></div>
            ,
            .browser = "c=0,0,70,60 | p=0,0,60,60 | b=60,0,10,60",
        },
        .{
            .what = "a picture that is an item with a percentage",
            .page =
            \\<div t=c style="display:inline-flex;height:60px;align-items:center"><canvas t=p width=20 height=20 style="height:50%"></canvas><div t=b style="">B</div></div>
            ,
            .browser = "c=0,0,40,60 | p=0,15,30,30 | b=30,25,10,10",
        },
        .{
            .what = "a ratio and a height",
            .page =
            \\<div t=c style="float:left"><div t=a style="height:50px;aspect-ratio:2">A</div></div>
            ,
            .browser = "c=0,0,100,50 | a=0,0,100,50",
        },
        .{
            .what = "a ratio and a height, less than the contents take",
            .page =
            \\<div t=c style="float:left"><div t=a style="height:10px;aspect-ratio:2">AAAA</div></div>
            ,
            .browser = "c=0,0,40,10 | a=0,0,40,10",
        },
        .{
            .what = "a ratio and a percentage of a height",
            .page =
            \\<div t=c style="float:left;height:50px"><div t=a style="height:50%;aspect-ratio:2;padding:2px;box-sizing:border-box">A</div></div>
            ,
            .browser = "c=0,0,50,50 | a=0,0,50,25",
        },
        .{
            .what = "a ratio in a row that is as wide as its contents",
            .page =
            \\<div t=c style="display:inline-flex;height:50px"><div t=a style="aspect-ratio:1">A</div><div t=b style="">B</div></div>
            ,
            .browser = "c=0,0,60,50 | a=0,0,50,50 | b=50,0,10,50",
        },
        .{
            .what = "a ratio and a height in a row that is as wide as its contents",
            .page =
            \\<div t=c style="display:inline-flex"><div t=a style="height:40px;aspect-ratio:2">A</div><div t=b style="aspect-ratio:1;height:50%">B</div></div>
            ,
            .browser = "c=0,0,90,40 | a=0,0,80,40 | b=80,0,10,10",
        },
        .{
            .what = "a ratio in a column that is as wide as its contents",
            .page =
            \\<div t=c style="display:inline-flex;flex-direction:column"><div t=a style="height:40px;aspect-ratio:2">A</div><div t=b style="">B</div></div>
            ,
            .browser = "c=0,0,80,50 | a=0,0,80,40 | b=0,40,80,10",
        },
    });
}

test "a collapsed item takes no room on its line, which stays as high as with it (CSS Flexbox 1 4.4, 9.4 step 4)" {
    // Firefox 162: in Chrome and Safari it is hidden, and has its room.
    try test_page.expectBrowser(&.{
        .{
            .what = "a row",
            .page =
            \\<div t=c style="display:flex"><div t=a style="width:50px;height:10px"></div><div t=b style="width:60px;height:40px;visibility:collapse"></div><div t=d style="width:70px;height:20px"></div></div>
            ,
            .browser = "c=0,0,400,40 | a=0,0,50,10 | b=50,0,0,40 | d=50,0,70,20",
        },
        .{
            .what = "no gap and no margin of its own is there",
            .page =
            \\<div t=c style="display:flex;gap:10px"><div t=a style="width:50px;height:10px"></div><div style="width:60px;height:40px;margin:5px;visibility:collapse"></div><div t=d style="width:70px;height:20px"></div></div>
            ,
            .browser = "c=0,0,400,50 | a=0,0,50,10 | d=60,0,70,20",
        },
        .{
            .what = "the lines are made without it",
            .page =
            \\<div t=c style="display:flex;flex-wrap:wrap;width:130px"><div t=a style="width:50px;height:10px"></div><div style="width:60px;height:40px;visibility:collapse"></div><div t=d style="width:70px;height:20px"></div><div t=e style="width:50px;height:15px"></div></div>
            ,
            .browser = "c=0,0,130,55 | a=0,0,50,10 | d=50,0,70,20 | e=0,40,50,15",
        },
        .{
            .what = "nor has it a gap where a line ends",
            .page =
            \\<div t=c style="display:flex;flex-wrap:wrap;width:130px;gap:10px"><div t=a style="width:50px;height:10px"></div><div style="width:60px;height:40px;visibility:collapse"></div><div t=d style="width:70px;height:20px"></div></div>
            ,
            .browser = "c=0,0,130,40 | a=0,0,50,10 | d=60,0,70,20",
        },
        .{
            .what = "alone in a row",
            .page =
            \\<div t=c style="display:flex"><div style="width:60px;height:40px;visibility:collapse"></div></div>
            ,
            .browser = "c=0,0,400,40",
        },
        .{
            .what = "alone in a column",
            .page =
            \\<div t=c style="display:flex;flex-direction:column"><div style="width:60px;height:40px;visibility:collapse"></div></div>
            ,
            .browser = "c=0,0,400,0",
        },
        .{
            .what = "a column",
            .page =
            \\<div t=c style="display:flex;flex-direction:column"><div t=a style="height:10px"></div><div style="height:40px;visibility:collapse"></div><div t=d style="height:20px"></div></div>
            ,
            .browser = "c=0,0,400,30 | a=0,0,400,10 | d=0,10,400,20",
        },
        .{
            .what = "a column as wide as what is in it",
            .page =
            \\<div t=c style="display:inline-flex;flex-direction:column"><div t=a style="width:50px;height:10px"></div><div style="width:90px;height:40px;visibility:collapse"></div><div t=d style="height:20px"></div></div>
            ,
            .browser = "c=0,0,50,30 | a=0,0,50,10 | d=0,10,50,20",
        },
        .{
            .what = "a row as wide as what is in it",
            .page =
            \\<div t=c style="display:inline-flex"><div t=a style="width:50px;height:10px"></div><div style="width:90px;height:40px;visibility:collapse"></div><div t=d style="width:20px;height:20px"></div></div>
            ,
            .browser = "c=0,0,70,40 | a=0,0,50,10 | d=50,0,20,20",
        },
        .{
            .what = "the space between the others",
            .page =
            \\<div t=c style="display:flex;width:200px;justify-content:space-between"><div t=a style="width:50px;height:10px"></div><div style="width:60px;height:40px;visibility:collapse"></div><div t=d style="width:70px;height:20px"></div></div>
            ,
            .browser = "c=0,0,200,40 | a=0,0,50,10 | d=130,0,70,20",
        },
        .{
            .what = "the others grow into its room",
            .page =
            \\<div t=c style="display:flex;width:200px"><div t=a style="flex:1;height:10px"></div><div style="flex:1;height:40px;visibility:collapse"></div><div t=d style="flex:1;height:20px"></div></div>
            ,
            .browser = "c=0,0,200,40 | a=0,0,100,10 | d=100,0,100,20",
        },
        .{
            .what = "in a row that has a height",
            .page =
            \\<div t=c style="display:flex;height:30px"><div t=a style="width:50px"></div><div style="width:60px;height:40px;visibility:collapse"></div><div t=d style="width:70px;"></div></div>
            ,
            .browser = "c=0,0,400,30 | a=0,0,50,30 | d=50,0,70,30",
        },
        .{
            .what = "the others stand in the middle of its line",
            .page =
            \\<div t=c style="display:flex;align-items:center"><div t=a style="width:50px;height:10px"></div><div style="width:60px;height:40px;visibility:collapse"></div><div t=d style="width:70px;height:20px"></div></div>
            ,
            .browser = "c=0,0,400,40 | a=0,15,50,10 | d=50,10,70,20",
        },
        .{
            // "As if they were display:none": Firefox has the baseline of the collapsed one.
            .what = "the first item that is not collapsed gives the row its baseline",
            .page =
            \\<div t=e style="display:flex;align-items:baseline"><div t=c style="display:flex"><div style="visibility:collapse;font-size:30px">B</div><div t=a style="">A</div></div><div t=d style="padding-top:40px">D</div></div>
            ,
            .browser = "e=0,0,400,70 | c=0,40,10,30 | a=0,40,10,30 | d=10,0,10,50",
        },
    });
}

test "a scroll container stands by a baseline that is on it, wherever its lines are (CSS Align 3 9)" {
    try test_page.expectBrowser(&.{
        .{
            .what = "row, baseline, a scroller whose text begins below it",
            .page =
            \\<div t=c style="display:flex;align-items:baseline"><div t=a style="overflow:hidden;width:30px;height:10px"><div style="height:30px"></div>A</div><div t=b>B</div></div>
            ,
            .browser = "c=0,0,400,12 | a=0,0,30,10 | b=30,2,10,10",
        },
        .{
            .what = "row, baseline, one that is not",
            .page =
            \\<div t=c style="display:flex;align-items:baseline"><div t=a style="width:30px;height:10px"><div style="height:30px"></div>A</div><div t=b>B</div></div>
            ,
            .browser = "c=0,0,400,40 | a=0,0,30,10 | b=30,30,10,10",
        },
        .{
            .what = "row, baseline, clip",
            .page =
            \\<div t=c style="display:flex;align-items:baseline"><div t=a style="overflow:clip;width:30px;height:10px"><div style="height:30px"></div>A</div><div t=b>B</div></div>
            ,
            .browser = "c=0,0,400,40 | a=0,0,30,10 | b=30,30,10,10",
        },
        .{
            .what = "row, last baseline, a scroller",
            .page =
            \\<div t=c style="display:flex;align-items:last baseline"><div t=a style="overflow:auto;width:30px;height:20px">AAA BBB CCC DDD</div><div t=b>B</div></div>
            ,
            .browser = "c=0,0,400,22 | a=0,0,30,20 | b=30,12,10,10",
        },
        .{
            .what = "row, last baseline, one that is not",
            .page =
            \\<div t=c style="display:flex;align-items:last baseline"><div t=a style="width:30px;height:20px">AAA BBB CCC DDD</div><div t=b>B</div></div>
            ,
            .browser = "c=0,0,400,40 | a=0,0,30,20 | b=30,30,10,10",
        },
        .{
            .what = "row, last baseline, a scroller with a margin and a frame",
            .page =
            \\<div t=c style="display:flex;align-items:last baseline"><div t=a style="overflow:auto;width:30px;height:20px;margin:3px;padding:2px;border:1px solid">AAA BBB CCC DDD</div><div t=b>B</div></div>
            ,
            .browser = "c=0,0,400,32 | a=3,3,36,26 | b=42,21,10,10",
        },
        .{
            .what = "row, last baseline, a scroller with room",
            .page =
            \\<div t=c style="display:flex;align-items:last baseline"><div t=a style="overflow:auto;width:30px;height:60px">AAA BBB</div><div t=b>B</div></div>
            ,
            .browser = "c=0,0,400,60 | a=0,0,30,60 | b=30,10,10,10",
        },
        .{
            .what = "row, baseline, scrolls across alone",
            .page =
            \\<div t=c style="display:flex;align-items:baseline"><div t=a style="overflow-x:hidden;overflow-y:clip;width:30px;height:10px"><div style="height:30px"></div>A</div><div t=b>B</div></div>
            ,
            .browser = "c=0,0,400,12 | a=0,0,30,10 | b=30,2,10,10",
        },
        .{
            .what = "row, baseline, a scroller in an item",
            .page =
            \\<div t=c style="display:flex;align-items:baseline"><div t=a style="width:30px"><div t=x style="overflow:hidden;height:10px"><div style="height:30px"></div>A</div></div><div t=b>B</div></div>
            ,
            .browser = "c=0,0,400,12 | a=0,0,30,10 | x=0,0,30,10 | b=30,2,10,10",
        },
        .{
            .what = "row, last baseline, a scroller in an item",
            .page =
            \\<div t=c style="display:flex;align-items:last baseline"><div t=a style="width:30px"><div t=x style="overflow:hidden;height:20px">AAA BBB CCC DDD</div></div><div t=b>B</div></div>
            ,
            .browser = "c=0,0,400,22 | a=0,0,30,20 | x=0,0,30,20 | b=30,12,10,10",
        },
        .{
            .what = "inline-flex that scrolls, first item out of it",
            .page =
            \\<span t=d>D</span><div t=c style="display:inline-flex;overflow:auto;width:30px;height:30px"><div t=a style="margin-top:-20px">A</div></div>
            ,
            .browser = "d=0,0,10,10 | c=10,8,30,30 | a=10,-12,10,50",
        },
        .{
            .what = "inline-flex that scrolls, first item below",
            .page =
            \\<span t=d>D</span><div t=c style="display:inline-flex;overflow:auto;width:30px;height:30px"><div t=a style="margin-top:50px">A</div></div>
            ,
            .browser = "d=0,22,10,10 | c=10,0,30,30 | a=10,50,10,0",
        },
        .{
            .what = "inline-flex, first item below",
            .page =
            \\<span t=d>D</span><div t=c style="display:inline-flex;width:30px;height:30px"><div t=a style="margin-top:50px">A</div></div>
            ,
            .browser = "d=0,50,10,10 | c=10,0,30,30 | a=10,50,10,0",
        },
        .{
            .what = "inline-flex, first item above",
            .page =
            \\<span t=d>D</span><div t=c style="display:inline-flex;width:30px;height:30px"><div t=a style="margin-top:-20px">A</div></div>
            ,
            .browser = "d=0,0,10,10 | c=10,20,30,30 | a=10,0,10,50",
        },
        .{
            .what = "an inline-block with a scroller in it",
            .page =
            \\<span t=d>D</span><div t=c style="display:inline-block;width:30px"><div t=x style="overflow:hidden;height:20px">AAA BBB CCC DDD</div></div>
            ,
            .browser = "d=0,12,10,10 | c=10,0,30,20 | x=10,0,30,20",
        },
        .{
            .what = "inline-block that scrolls",
            .page =
            \\<span t=d>D</span><div t=c style="display:inline-block;overflow:hidden;width:30px;height:20px">AAA BBB CCC DDD</div>
            ,
            .browser = "d=0,12,10,10 | c=10,0,30,20",
        },
        .{
            .what = "column, baseline, a scroller",
            .page =
            \\<div t=o style="display:flex;align-items:baseline"><div t=c style="display:flex;flex-direction:column"><div t=a style="overflow:hidden;width:30px;height:10px;flex:none"><div style="height:30px"></div>A</div></div><div t=b>B</div></div>
            ,
            .browser = "o=0,0,400,12 | c=0,0,30,10 | a=0,0,30,10 | b=30,2,10,10",
        },
    });
}

test "the items of a column that are aligned by a baseline have their left edges on one line (CSS Flexbox 1 8.3, CSS Align 3 9.3)" {
    try test_page.expectBrowser(&.{
        .{
            .what = "column, baseline",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;align-items:baseline"><div t=a>AAAA</div><div t=b style="margin-left:5px">B</div></div>
            ,
            .browser = "c=0,0,400,20 | a=5,0,40,10 | b=5,10,10,10",
        },
        .{
            .what = "column, baseline, rtl",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;align-items:baseline;direction:rtl"><div t=a>AAAA</div><div t=b style="margin-left:5px">B</div><div t=d style="margin-right:7px">D</div></div>
            ,
            .browser = "c=0,0,400,30 | a=360,0,40,10 | b=360,10,10,10 | d=360,20,10,10",
        },
        .{
            .what = "column, last baseline",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;align-items:last baseline"><div t=a>AAAA</div><div t=b style="margin-left:5px">B</div><div t=d style="margin-right:7px">D</div></div>
            ,
            .browser = "c=0,0,400,30 | a=360,0,40,10 | b=360,10,10,10 | d=360,20,10,10",
        },
        .{
            .what = "column, last baseline, rtl",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;align-items:last baseline;direction:rtl"><div t=a>AAAA</div><div t=b style="margin-left:5px">B</div><div t=d style="margin-right:7px">D</div></div>
            ,
            .browser = "c=0,0,400,30 | a=5,0,40,10 | b=5,10,10,10 | d=5,20,10,10",
        },
        .{
            .what = "column, baseline, wrap-reverse",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;flex-wrap:wrap-reverse;align-items:baseline"><div t=a>AAAA</div><div t=b style="margin-left:5px">B</div><div t=d style="margin-right:7px">D</div></div>
            ,
            .browser = "c=0,0,400,30 | a=360,0,40,10 | b=360,10,10,10 | d=360,20,10,10",
        },
        .{
            .what = "column, last baseline, wrap-reverse",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;flex-wrap:wrap-reverse;align-items:last baseline"><div t=a>AAAA</div><div t=b style="margin-left:5px">B</div><div t=d style="margin-right:7px">D</div></div>
            ,
            .browser = "c=0,0,400,30 | a=5,0,40,10 | b=5,10,10,10 | d=5,20,10,10",
        },
        .{
            .what = "column, one alone, last baseline",
            .page =
            \\<div t=c style="display:flex;flex-direction:column"><div t=a style="align-self:last baseline">AAAA</div><div t=b style="align-self:baseline;margin-left:5px">B</div><div t=d>D</div></div>
            ,
            .browser = "c=0,0,400,30 | a=360,0,40,10 | b=5,10,10,10 | d=0,20,400,10",
        },
    });
}

test "fit-content on the main axis is of the room that the line has for the item (CSS Sizing 3 5.1)" {
    try test_page.expectBrowser(&.{
        .{
            .what = "row, max-width fit-content",
            .page =
            \\<div t=c style="display:flex"><div t=a style="flex:2;max-width:fit-content;padding:2px 5px">AAAA BBBB CCCC DDDD</div><div t=b style="flex:1">B</div></div>
            ,
            .browser = "c=0,0,400,14 | a=0,0,200,14 | b=200,0,200,14",
        },
        .{
            .what = "row, min-width fit-content",
            .page =
            \\<div t=c style="display:flex;width:50px"><div t=a style="min-width:fit-content">AA BB</div><div t=b>BBBB</div></div>
            ,
            .browser = "c=0,0,50,10 | a=0,0,50,10 | b=50,0,40,10",
        },
        .{
            .what = "row, min-width fit-content, margin",
            .page =
            \\<div t=c style="display:flex;width:45px"><div t=a style="min-width:fit-content;margin:0 10px">AA BB</div><div t=b>B</div></div>
            ,
            .browser = "c=0,0,45,20 | a=10,0,25,20 | b=45,0,10,20",
        },
        .{
            .what = "row, basis fit-content",
            .page =
            \\<div t=c style="display:flex;width:45px"><div t=a style="flex:none;flex-basis:fit-content;margin:0 10px">AA BB</div><div t=b>B</div></div>
            ,
            .browser = "c=0,0,45,20 | a=10,0,25,20 | b=45,0,10,20",
        },
        .{
            // Firefox 162: in Chrome the container is 30 px wide.
            .what = "in a container as wide as its contents",
            .page =
            \\<div t=c style="display:flex;float:left"><div t=a style="min-width:fit-content;flex-basis:0px">AA BB</div><div t=b style="">B</div></div>
            ,
            .browser = "c=0,0,60,10 | a=0,0,50,10 | b=50,0,10,10",
        },
    });
}

test "a picture in a column is as wide as its height makes it once it has flexed (CSS Flexbox 1 9.4 step 7)" {
    try test_page.expectBrowser(&.{
        .{
            .what = "column, a picture shrinks",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;height:30px;align-items:flex-start"><canvas t=a width=40 height=20 style="flex:0 1 50px;min-height:0"></canvas><div t=b style="flex:none;height:10px">B</div></div>
            ,
            .browser = "c=0,0,400,30 | a=0,0,40,20 | b=0,20,10,10",
        },
        .{
            .what = "column, wrap, a picture grows",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;flex-wrap:wrap;height:60px;align-content:flex-start"><canvas t=a width=20 height=10 style="flex:1 1 100px"></canvas><div t=b>B</div></div>
            ,
            .browser = "c=0,0,400,60 | a=0,0,120,60 | b=120,0,10,10",
        },
        .{
            .what = "column, wrap, a picture of a height shrinks",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;flex-wrap:wrap;height:25px;align-content:flex-start"><canvas t=a width=10 height=40 style="height:120px"></canvas><div t=b>B</div></div>
            ,
            .browser = "c=0,0,400,25 | a=0,0,10,40 | b=10,0,10,10",
        },
        .{
            .what = "column, wrap, a picture grows, max-width",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;flex-wrap:wrap;height:60px;align-content:flex-start"><canvas t=a width=20 height=10 style="flex:1 1 100px;max-width:50px"></canvas><div t=b>B</div></div>
            ,
            .browser = "c=0,0,400,60 | a=0,0,50,60 | b=50,0,10,10",
        },
    });
}

test "an absolutely positioned child is aligned by no baseline: it stands at the start of the writing mode, or at its end (CSS Align 3 4.2)" {
    try test_page.expectBrowser(&.{
        .{
            .what = "abs in a row, wrap-reverse, baseline",
            .page =
            \\<div t=c style="display:flex;flex-wrap:wrap-reverse;align-items:baseline;height:50px"><div t=a style="position:absolute;width:10px;height:10px"></div></div>
            ,
            .browser = "c=0,0,400,50 | a=0,0,10,10",
        },
        .{
            .what = "abs in a row, wrap-reverse, last baseline",
            .page =
            \\<div t=c style="display:flex;flex-wrap:wrap-reverse;align-items:last baseline;height:50px"><div t=a style="position:absolute;width:10px;height:10px"></div></div>
            ,
            .browser = "c=0,0,400,50 | a=0,40,10,10",
        },
        .{
            .what = "abs in a row, baseline",
            .page =
            \\<div t=c style="display:flex;align-items:baseline;height:50px"><div t=a style="position:absolute;width:10px;height:10px"></div></div>
            ,
            .browser = "c=0,0,400,50 | a=0,0,10,10",
        },
        .{
            .what = "abs in a row, last baseline",
            .page =
            \\<div t=c style="display:flex;align-items:last baseline;height:50px"><div t=a style="position:absolute;width:10px;height:10px"></div></div>
            ,
            .browser = "c=0,0,400,50 | a=0,40,10,10",
        },
        .{
            .what = "abs in a column, rtl, baseline",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;align-items:baseline;direction:rtl"><div t=a style="position:absolute;width:10px;height:10px"></div></div>
            ,
            .browser = "c=0,0,400,0 | a=390,0,10,10",
        },
        .{
            .what = "abs in a column, rtl, last baseline",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;align-items:last baseline;direction:rtl"><div t=a style="position:absolute;width:10px;height:10px"></div></div>
            ,
            .browser = "c=0,0,400,0 | a=0,0,10,10",
        },
        .{
            .what = "abs in a column, wrap-reverse, baseline",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;flex-wrap:wrap-reverse;align-items:baseline"><div t=a style="position:absolute;width:10px;height:10px"></div></div>
            ,
            .browser = "c=0,0,400,0 | a=0,0,10,10",
        },
        .{
            .what = "abs in a row, wrap-reverse, stretch",
            .page =
            \\<div t=c style="display:flex;flex-wrap:wrap-reverse;height:50px"><div t=a style="position:absolute;width:10px;height:10px"></div></div>
            ,
            .browser = "c=0,0,400,50 | a=0,40,10,10",
        },
    });
}

test "the baseline of a container is the one that it is asked for, whichever its items are aligned by (CSS Flexbox 1 8.5)" {
    try test_page.expectBrowser(&.{
        .{
            .what = "row, last baseline, of a column whose item is aligned by its first",
            .page =
            \\<div t=c style="display:flex;align-items:last baseline"><div t=a style="display:flex;flex-direction:column"><div t=x style="width:20px;align-self:baseline">AA BB</div></div><div t=b>B</div></div>
            ,
            .browser = "c=0,0,400,20 | a=0,0,20,20 | x=0,0,20,20 | b=20,10,10,10",
        },
        .{
            .what = "row, baseline, of a column whose item is aligned by its last",
            .page =
            \\<div t=c style="display:flex;align-items:baseline"><div t=a style="display:flex;flex-direction:column"><div t=x style="width:20px;align-self:last baseline">AA BB</div></div><div t=b>B</div></div>
            ,
            .browser = "c=0,0,400,20 | a=0,0,20,20 | x=0,0,20,20 | b=20,0,10,10",
        },
        .{
            .what = "row, last baseline, of a row whose item is aligned by its first",
            .page =
            \\<div t=c style="display:flex;align-items:last baseline"><div t=a style="display:flex"><div t=x style="width:20px;align-self:baseline">AA BB</div></div><div t=b>B</div></div>
            ,
            .browser = "c=0,0,400,20 | a=0,0,20,20 | x=0,0,20,20 | b=20,0,10,10",
        },
        .{
            .what = "row, last baseline, of a row whose items are aligned by first and last",
            .page =
            \\<div t=c style="display:flex;align-items:last baseline"><div t=a style="display:flex"><div t=x style="width:20px;align-self:baseline">AA BB CC</div><div t=y style="width:20px;align-self:last baseline">AA BB</div></div><div t=b>B</div></div>
            ,
            .browser = "c=0,0,400,30 | a=0,0,40,30 | x=0,0,20,30 | y=20,10,20,20 | b=40,20,10,10",
        },
    });
}

test "an item of a column is as wide as its height makes it, itself or what is in it (CSS Flexbox 1 9.4 step 7)" {
    try test_page.expectBrowser(&.{
        .{
            .what = "column, wrap, a row in it with a picture that is stretched",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;flex-wrap:wrap;align-items:flex-start;align-content:flex-start;height:200px"><div t=a style="flex:0 0 100px;display:flex"><canvas t=x width=40 height=20></canvas></div><div t=b style="height:150px">B</div></div>
            ,
            .browser = "c=0,0,400,200 | a=0,0,200,100 | x=0,0,200,100 | b=200,0,10,150",
        },
        .{
            .what = "column, wrap-reverse, the same",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;flex-wrap:wrap-reverse;align-items:start"><div t=a style="flex:2 1 100px;overflow:auto;display:flex;height:10px"><canvas t=x width=40 height=20></canvas><div t=y style="width:300px">Y</div></div></div>
            ,
            .browser = "c=0,0,400,100 | a=-100,0,500,100 | x=-100,0,200,100 | y=100,0,300,100",
        },
        .{
            .what = "column, wrap, stretched picture, max-width fit-content",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;flex-wrap:wrap;height:25px"><canvas t=a width=10 height=40 style="height:120px;max-width:fit-content"></canvas><div t=b>B</div></div>
            ,
            .browser = "c=0,0,400,25 | a=0,0,10,40 | b=200,0,200,10",
        },
        .{
            .what = "column, stretched picture, max-width max-content",
            .page =
            \\<div t=c style="display:flex;flex-direction:column"><canvas t=a width=10 height=40 style="max-width:max-content"></canvas><div t=b>B</div></div>
            ,
            .browser = "c=0,0,400,50 | a=0,0,10,40 | b=0,40,400,10",
        },
    });
}

test "how narrow a container may be: a percentage in it counts for nothing, fit-content for the least, and a column goes on beside itself where its height ends (CSS Flexbox 1 9.9, CSS Sizing 3 5.2)" {
    try test_page.expectBrowser(&.{
        .{
            .what = "percentage width of a container of items",
            .page =
            \\<div t=o style="display:flex;width:20px;align-items:flex-start"><div t=c style=""><div t=a style="width:10%;display:flex;flex-direction:column"><div t=x style="width:150px">X</div></div></div></div>
            ,
            .browser = "o=0,0,20,10 | c=0,0,150,10 | a=0,0,15,10 | x=0,0,150,10",
        },
        .{
            .what = "percentage width of a block",
            .page =
            \\<div t=o style="display:flex;width:20px;align-items:flex-start"><div t=c style=""><div t=a style="width:10%"><div t=x style="width:150px">X</div></div></div></div>
            ,
            .browser = "o=0,0,20,10 | c=0,0,150,10 | a=0,0,15,10 | x=0,0,150,10",
        },
        .{
            .what = "percentage width of a block, float beside",
            .page =
            \\<div t=o style="float:left;width:20px"><div t=c style="float:left"><div t=f style="float:left;height:80px">AAA BB C</div><div t=a style="width:10%;display:flex;flex-direction:column"><div t=x style="width:150px">X</div></div></div></div>
            ,
            .browser = "o=0,0,20,80 | c=0,0,150,80 | f=0,0,80,80 | a=80,0,15,10 | x=80,0,150,10",
        },
        .{
            .what = "row that is pressed, min-width fit-content",
            .page =
            \\<div style="display:flex;flex-direction:column;width:10px"><div t=a style="display:flex;width:fit-content"><div t=x style="width:10px;min-width:fit-content">AAA BB C</div><div t=y>B</div></div></div>
            ,
            .browser = "a=0,0,40,20 | x=0,0,40,20 | y=40,0,10,20",
        },
        .{
            .what = "row that is pressed, basis fit-content",
            .page =
            \\<div style="display:flex;flex-direction:column;width:10px"><div t=a style="display:flex;width:fit-content"><div t=x style="flex:none;flex-basis:fit-content">AAA BB C</div><div t=y>B</div></div></div>
            ,
            .browser = "a=0,0,40,20 | x=0,0,40,20 | y=40,0,10,20",
        },
        .{
            .what = "row that is pressed, max-width fit-content",
            .page =
            \\<div style="display:flex;flex-direction:column;width:10px"><div t=a style="display:flex;width:fit-content"><div t=x style="flex:none;width:100px;max-width:fit-content">AAA BB C</div><div t=y>B</div></div></div>
            ,
            .browser = "a=0,0,90,10 | x=0,0,80,10 | y=80,0,10,10",
        },
        .{
            .what = "wrapping column with a least height in percent",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;width:fit-content;height:100px"><div t=a style="display:flex;flex-direction:column;flex-wrap:wrap;height:25px;min-height:100%;flex:none"><div t=x style="height:30px;width:50px"></div><div t=y style="height:30px;width:50px"></div></div></div>
            ,
            .browser = "c=0,0,50,100 | a=0,0,50,100 | x=0,0,50,30 | y=0,30,50,30",
        },
    });
}

test "a button is as wide as what it says, whatever its display is; a <button> that is a flex container lays its contents out so (HTML 15.5.3)" {
    try test_page.expectBrowser(&.{
        .{
            .what = "button, block",
            .page =
            \\<button t=c style="display:block;font:inherit;border:0px solid;padding:0px;margin:0px;text-align:left">AAA</button><div t=b>B</div>
            ,
            .browser = "c=0,0,30,10 | b=0,10,400,10",
        },
        .{
            .what = "button, flex",
            .page =
            \\<button t=c style="display:flex;font:inherit;border:0px solid;padding:0px;margin:0px;text-align:left"><span t=a>AAA</span><span t=b>BB</span></button>
            ,
            .browser = "c=0,0,50,10 | a=0,0,30,10 | b=30,0,20,10",
        },
        .{
            .what = "button, flex, wide",
            .page =
            \\<button t=c style="display:flex;font:inherit;border:0px solid;padding:0px;margin:0px;text-align:left;width:100px;height:40px"><span t=a>AAA</span><span t=b>BB</span></button>
            ,
            .browser = "c=0,0,100,40 | a=0,0,30,40 | b=30,0,20,40",
        },
        .{
            .what = "button, flex, wide, centred",
            .page =
            \\<button t=c style="display:flex;align-items:center;justify-content:center;gap:5px;font:inherit;border:0px solid;padding:0px;margin:0px;text-align:left;width:100px;height:40px"><span t=a>AAA</span><span t=b>BB</span></button>
            ,
            .browser = "c=0,0,100,40 | a=22.5,15,30,10 | b=57.5,15,20,10",
        },
        .{
            .what = "button, inline-flex",
            .page =
            \\<button t=c style="display:inline-flex;align-items:center;font:inherit;border:0px solid;padding:0px;margin:0px;text-align:left;height:40px"><span t=a>AAA</span><span t=b>BB</span></button>
            ,
            .browser = "c=0,0,50,40 | a=0,15,30,10 | b=30,15,20,10",
        },
        .{
            .what = "button, flex, nothing in it",
            .page =
            \\<button t=c style="display:flex;font:inherit;border:0px solid;padding:0px;margin:0px;text-align:left;padding-left:100px;column-gap:100px;height:100px"></button>
            ,
            .browser = "c=0,0,100,100",
        },
        .{
            .what = "button, block, half as wide",
            .page =
            \\<button t=c style="display:block;font:inherit;border:0px solid;padding:0px;margin:0px;text-align:left;width:50%">AAA</button>
            ,
            .browser = "c=0,0,200,10",
        },
        .{
            .what = "button, block, too long",
            .page =
            \\<div style="width:50px"><button t=c style="display:block;font:inherit;border:0px solid;padding:0px;margin:0px;text-align:left">AAA BBB CCC</button></div>
            ,
            .browser = "c=0,0,50,30",
        },
        .{
            .what = "button, block, auto margins",
            .page =
            \\<button t=c style="display:block;font:inherit;border:0px solid;padding:0px;margin:0px auto;text-align:left">AAA</button>
            ,
            .browser = "c=185,0,30,10",
        },
        .{
            .what = "button, float",
            .page =
            \\<button t=c style="float:left;font:inherit;border:0px solid;padding:0px;margin:0px;text-align:left">AAA</button>
            ,
            .browser = "c=0,0,30,10",
        },
        .{
            .what = "button, absolute, left and right",
            .page =
            \\<button t=c style="position:absolute;left:0px;right:0px;font:inherit;border:0px solid;padding:0px;margin:0px;text-align:left">AAA</button>
            ,
            .browser = "c=0,0,400,10",
        },
        .{
            .what = "button, in a column",
            .page =
            \\<div t=o style="display:flex;flex-direction:column"><button t=c style="font:inherit;border:0px solid;padding:0px;margin:0px;text-align:left">AAA</button></div>
            ,
            .browser = "o=0,0,400,10 | c=0,0,400,10",
        },
        .{
            .what = "button, in a column at the start",
            .page =
            \\<div t=o style="display:flex;flex-direction:column;align-items:flex-start"><button t=c style="font:inherit;border:0px solid;padding:0px;margin:0px;text-align:left">AAA</button></div>
            ,
            .browser = "o=0,0,400,10 | c=0,0,30,10",
        },
    });
}

test "a control whose width is a percentage may be pressed to nothing; another item with one is held by its contents (CSS Flexbox 1 4.5, CSS Sizing 3 5.2.2)" {
    try test_page.expectBrowser(&.{
        .{
            .what = "input, 100% wide beside 200",
            .page =
            \\<div t=c style="display:flex;width:300px"><div style="flex:0 0 200px"></div><input t=a style="width:100%;height:10px;font:inherit;border:0px solid;padding:0px;margin:0px;text-align:left"></div>
            ,
            .browser = "c=0,0,300,10 | a=200,0,100,10",
        },
        .{
            .what = "input, more than 100% wide",
            .page =
            \\<div t=c style="display:flex;width:300px"><div style="flex:0 0 200px"></div><input t=a style="width:120%;height:10px;font:inherit;border:0px solid;padding:0px;margin:0px;text-align:left"></div>
            ,
            .browser = "c=0,0,300,10 | a=200,0,100,10",
        },
        .{
            .what = "input, max-width 100%",
            .page =
            \\<div t=c style="display:flex;width:100px"><div style="flex:0 0 50px"></div><input t=a style="max-width:100%;height:10px;font:inherit;border:0px solid;padding:0px;margin:0px;text-align:left"></div>
            ,
            .browser = "c=0,0,100,10 | a=50,0,100,10",
        },
        .{
            .what = "input, 80 px wide",
            .page =
            \\<div t=c style="display:flex;width:100px"><div style="flex:0 0 50px"></div><input t=a style="width:80px;height:10px;font:inherit;border:0px solid;padding:0px;margin:0px;text-align:left"></div>
            ,
            .browser = "c=0,0,100,10 | a=50,0,80,10",
        },
        .{
            .what = "input, 100% high",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;height:300px"><div style="flex:0 0 290px"></div><input t=a style="height:100%;width:50px;font:inherit;border:0px solid;padding:0px;margin:0px;text-align:left"></div>
            ,
            .browser = "c=0,0,400,300 | a=0,290,50,10",
        },
        .{
            .what = "select, 100% wide",
            .page =
            \\<div t=c style="display:flex;width:300px"><div style="flex:0 0 200px"></div><select t=a style="width:100%;height:10px;font:inherit;border:0px solid;padding:0px;margin:0px;text-align:left"></select></div>
            ,
            .browser = "c=0,0,300,10 | a=200,0,100,10",
        },
        .{
            .what = "textarea, 100% wide",
            .page =
            \\<div t=c style="display:flex;width:300px"><div style="flex:0 0 200px"></div><textarea t=a style="width:100%;height:10px;font:inherit;border:0px solid;padding:0px;margin:0px;text-align:left"></textarea></div>
            ,
            .browser = "c=0,0,300,10 | a=200,0,100,10",
        },
        .{
            .what = "row, a picture max-width 100%",
            .page =
            \\<div t=c style="display:flex;width:300px"><div style="flex:0 0 200px"></div><canvas t=a width=150 height=10 style="max-width:100%"></canvas></div>
            ,
            .browser = "c=0,0,300,10 | a=200,0,150,10",
        },
        .{
            .what = "row, a button 100% wide",
            .page =
            \\<div t=c style="display:flex;width:300px"><div style="flex:0 0 200px"></div><button t=a style="width:100%;border:0;padding:0;margin:0;font:inherit">AAAAAAAAAAAAAAA</button></div>
            ,
            .browser = "c=0,0,300,10 | a=200,0,150,10",
        },
        .{
            .what = "row, a box 100% wide",
            .page =
            \\<div t=c style="display:flex;width:300px"><div style="flex:0 0 200px"></div><div t=a style="width:100%">AAAAAAAAAAAAAAA</div></div>
            ,
            .browser = "c=0,0,300,10 | a=200,0,150,10",
        },
        .{
            .what = "row, item height stretch, picture in percent",
            .page =
            \\<div t=c style="display:flex;width:50px;height:50px"><div t=a style="height:stretch;min-width:0px"><canvas t=x width=5 height=5 style="display:block;height:100%"></canvas></div></div>
            ,
            .browser = "c=0,0,50,50 | a=0,0,50,50 | x=0,0,50,50",
        },
    });
}

test "an item that is written down stands on its bottom edge (CSS Flexbox 1 8.3, CSS Align 3 9.1)" {
    try test_page.expectBrowser(&.{
        .{
            .what = "row, baseline, an item that writes down",
            .page =
            \\<div t=c style="display:flex;align-items:baseline"><div t=a style="writing-mode:vertical-lr;width:20px;height:30px">A</div><div t=b style="padding-top:5px">B</div></div>
            ,
            .browser = "c=0,0,400,32 | a=0,0,20,30 | b=20,17,10,15",
        },
        .{
            .what = "row, last baseline, an item that writes down",
            .page =
            \\<div t=c style="display:flex;align-items:last baseline"><div t=a style="writing-mode:vertical-lr;width:20px;height:30px">A</div><div t=b style="padding-bottom:5px">B</div></div>
            ,
            .browser = "c=0,0,400,37 | a=0,0,20,30 | b=20,22,10,15",
        },
        .{
            // Chrome 160.
            .what = "the first item of a container on a line",
            .page =
            \\<span t=d>D</span><div t=c style="display:inline-flex"><div t=a style="writing-mode:vertical-lr;width:20px;height:30px">A</div><div t=b>B</div></div>
            ,
            .browser = "d=0,22,10,10 | c=10,0,30,30 | a=10,0,20,30 | b=30,0,10,30",
        },
    });
}

test "a size of `stretch` across a line is the line's (CSS Sizing 4 `stretch`; Chrome 160, Firefox 162 has it for widths alone, by another name)" {
    try test_page.expectBrowser(&.{
        .{
            .what = "the height of an item of a row, whatever aligns it",
            .page =
            \\<div t=c style="display:flex;height:50px;align-items:center"><div t=a style="height:stretch">A</div></div>
            ,
            .browser = "c=0,0,400,50 | a=0,0,10,50",
        },
        .{
            .what = "in a row that has none",
            .page =
            \\<div t=c style="display:flex;align-items:center"><div t=a style="height:stretch">A</div><div t=b style="height:40px">B</div></div>
            ,
            .browser = "c=0,0,400,40 | a=0,0,10,40 | b=10,0,10,40",
        },
        .{
            .what = "a percentage in it is of that",
            .page =
            \\<div t=c style="display:flex;width:50px;height:50px"><div t=a style="height:stretch;min-width:0px"><canvas t=x width=5 height=5 style="display:block;height:100%"></canvas></div></div>
            ,
            .browser = "c=0,0,50,50 | a=0,0,50,50 | x=0,0,50,50",
        },
        .{
            .what = "the width of an item of a column",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;align-items:flex-start"><div t=a style="width:stretch;margin:0px 5px">A</div></div>
            ,
            .browser = "c=0,0,400,10 | a=5,0,390,10",
        },
        .{
            .what = "a least height of it is more than a largest one, as any other is (Chrome 160 and Safari 27.3)",
            .page =
            \\<div t=c style="display:flex;height:42px"><div t=a style="min-height:stretch;max-height:10px">A</div><div t=b style="height:stretch;min-height:stretch;max-height:fit-content;margin:2px;padding:3px;border:1px solid">B</div><canvas t=d width=20 height=10 style="height:stretch;min-height:stretch;max-height:10px"></canvas></div>
            ,
            .browser = "c=0,0,400,42 | a=0,0,10,42 | b=12,2,18,38 | d=32,0,84,42",
        },
        .{
            .what = "... and a least width in a column",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;width:100px"><div t=a style="min-width:stretch;max-width:10px">A</div><div t=b style="width:stretch;min-width:stretch;max-width:fit-content">B</div></div>
            ,
            .browser = "c=0,0,100,20 | a=0,0,100,10 | b=0,10,100,10",
        },
        .{
            .what = "a least height of it goes through the ratio of a picture (all three)",
            .page =
            \\<div t=c style="display:flex;height:42px"><canvas t=d width=20 height=10 style="min-height:stretch;max-height:fit-content"></canvas></div>
            ,
            .browser = "c=0,0,400,42 | d=0,0,84,42",
        },
        .{
            .what = "... and through that of a box, whatever height that says (Chrome 160 and Safari 27.3)",
            .page =
            \\<div t=c style="display:flex;height:42px"><div t=d style="aspect-ratio:2;height:20px;min-height:stretch"></div></div>
            ,
            .browser = "c=0,0,400,42 | d=0,0,84,42",
        },
        .{
            .what = "... of a picture that is not stretched",
            .page =
            \\<div t=c style="display:flex;height:42px"><canvas t=d width=20 height=10 style="align-self:start;min-height:stretch"></canvas></div>
            ,
            .browser = "c=0,0,400,42 | d=0,0,84,42",
        },
        .{
            .what = "... of a box that is not",
            .page =
            \\<div t=c style="display:flex;height:42px"><div t=d style="aspect-ratio:2;align-self:start;min-height:stretch;max-height:10px"></div></div>
            ,
            .browser = "c=0,0,400,42 | d=0,0,84,42",
        },
        .{
            .what = "... and a least width, in a column",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;width:100px"><canvas t=d width=20 height=10 style="width:stretch;min-width:stretch;max-width:10px"></canvas></div>
            ,
            .browser = "c=0,0,100,50 | d=0,0,100,50",
        },
        .{
            .what = "... of a box",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;width:100px"><div t=d style="aspect-ratio:2;min-width:stretch;max-width:10px"></div></div>
            ,
            .browser = "c=0,0,100,50 | d=0,0,100,50",
        },
        .{
            .what = "along the line it is the container's, and the item shrinks",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;height:50px"><div t=a style="height:stretch">A</div><div t=b>B</div></div>
            ,
            .browser = "c=0,0,400,50 | a=0,0,400,40 | b=0,40,400,10",
        },
    });
}

test "what fills a line ends where the line ends, to the last digit (WPT css-flexbox/justify-content-rounding.html, main-axis-margin-rounding.html, align-content-rounding.html, align-content-stretch-rounding.html)" {
    for ([_][]const u8{
        "justify-content:space-between;width:",
        "width:",
        "flex-direction:column;justify-content:space-between;height:",
        "flex-wrap:wrap;width:5px;align-content:space-between;height:",
        "flex-wrap:wrap;width:5px;height:",
    }, [_][]const u8{ "width:5px;height:5px", "width:5px;height:5px;margin-left:auto", "width:5px;height:5px", "width:5px;height:5px", "width:5px;min-height:5px" }, [_]bool{ true, true, false, false, false }) |container, item, across| {
        for (0..10) |tenth| {
            const size = 40 + @as(f64, @floatFromInt(tenth)) / 10;
            var text: std.Io.Writer.Allocating = .init(testing.allocator);
            defer text.deinit();
            const out = &text.writer;
            try out.print("<div t=c style=\"display:flex;{s}{d}px\">", .{ container, size });
            for (0..7) |_| try out.print("<div style=\"{s}\"></div>", .{item});
            try out.print("<div t=z style=\"{s}\"></div></div>", .{item});
            var page = try test_page.Page.init(text.written(), "");
            defer page.deinit();
            const c = try page.bounds(page.node("c"));
            const z = try page.bounds(page.node("z"));
            if (across) try testing.expectEqual(c.x + c.width, z.x + z.width) else try testing.expectEqual(c.y + c.height, z.y + z.height);
        }
    }
}

test "in quirks mode a percentage is of the height that an item is stretched to, past the boxes between them that have none (Quirks Mode 3.5; WPT css-flexbox/percentage-size-quirks-002.html)" {
    try test_page.expectBrowser(&.{
        .{
            .what = "one wrapper",
            .page =
            \\<div style="height:100px"><div t=c style="display:flex"><div t=a><div t=p style="height:100%;min-height:10px;width:50px;display:inline-block;vertical-align:top"></div><div t=x style="height:50px;width:50px;display:inline-block;vertical-align:top"></div></div></div></div>
            ,
            .quirks = true,
            .browser = "c=0,0,400,50 | a=0,0,100,50 | p=0,0,50,50 | x=50,0,50,50",
        },
        .{
            .what = "three wrappers",
            .page =
            \\<div style="height:100px"><div t=c style="display:flex"><div t=a><div t=b><div t=d><div t=p style="height:100%;min-height:10px;width:50px;display:inline-block;vertical-align:top"></div><div t=x style="height:50px;width:50px;display:inline-block;vertical-align:top"></div></div></div></div></div></div>
            ,
            .quirks = true,
            .browser = "c=0,0,400,50 | a=0,0,100,50 | b=0,0,100,50 | d=0,0,100,50 | p=0,0,50,50 | x=50,0,50,50",
        },
        .{
            .what = "three wrappers, block",
            .page =
            \\<div style="height:100px"><div t=c style="display:flex"><div t=a><div t=b><div t=d><div t=p style="height:100%;min-height:10px;width:50px"></div><div t=x style="height:50px;width:50px"></div></div></div></div></div></div>
            ,
            .quirks = true,
            .browser = "c=0,0,400,60 | a=0,0,50,60 | b=0,0,50,110 | d=0,0,50,110 | p=0,0,50,60 | x=0,60,50,50",
        },
        .{
            .what = "not stretched",
            .page =
            \\<div style="height:100px"><div t=c style="display:flex;align-items:flex-start"><div t=a><div t=b><div t=p style="height:100%;min-height:10px;width:50px"></div><div t=x style="height:50px;width:50px"></div></div></div></div></div>
            ,
            .quirks = true,
            .browser = "c=0,0,400,60 | a=0,0,50,60 | b=0,0,50,60 | p=0,0,50,10 | x=0,10,50,50",
        },
        .{
            .what = "a container with a height",
            .page =
            \\<div t=c style="display:flex;height:100px"><div t=a><div t=b><div t=p style="height:100%;min-height:10px;width:50px"></div><div t=x style="height:50px;width:50px"></div></div></div></div>
            ,
            .quirks = true,
            .browser = "c=0,0,400,100 | a=0,0,50,100 | b=0,0,50,150 | p=0,0,50,100 | x=0,100,50,50",
        },
        .{
            .what = "no height around",
            .page =
            \\<div><div t=c style="display:flex"><div t=a><div t=b><div t=p style="height:100%;min-height:10px;width:50px"></div><div t=x style="height:50px;width:50px"></div></div></div></div></div>
            ,
            .quirks = true,
            .browser = "c=0,0,400,60 | a=0,0,50,60 | b=0,0,50,110 | p=0,0,50,60 | x=0,60,50,50",
        },
    });
}

test "in quirks mode a percentage past a block that has no height is of the item's, once that is known, and of nothing while it is measured (Quirks Mode 3.5)" {
    try test_page.expectBrowser(&.{
        .{
            .what = "a line and a block beside it",
            .page =
            \\<div style="display:flex;flex-direction:column;height:100px"><div t=i>AAA<b><div t=a style="height:50%">B</div></b></div></div>
            ,
            .quirks = true,
            .browser = "i=0,0,400,20 | a=0,10,400,10",
        },
        .{
            .what = "an item that grows",
            .page =
            \\<div style="display:flex;flex-direction:column;height:100px"><div t=i style="flex:1"><div t=m><div t=a style="height:50%">B</div></div></div></div>
            ,
            .quirks = true,
            .browser = "i=0,0,400,100 | m=0,0,400,50 | a=0,0,400,50",
        },
        .{
            .what = "a line in it",
            .page =
            \\<div style="display:flex;flex-direction:column;height:100px"><div t=i style="flex:1"><div t=m>A<div t=a style="height:50%">B</div></div></div></div>
            ,
            .quirks = true,
            .browser = "i=0,0,400,100 | m=0,0,400,60 | a=0,10,400,50",
        },
        .{
            .what = "an item as high as it is of itself",
            .page =
            \\<div style="display:flex;flex-direction:column;height:100px"><div t=i><div t=m><div t=a style="height:50%">BB BB</div></div></div></div>
            ,
            .quirks = true,
            .browser = "i=0,0,400,10 | m=0,0,400,5 | a=0,0,400,5",
        },
        .{
            .what = "an item with a height",
            .page =
            \\<div style="display:flex;flex-direction:column"><div t=i style="height:80px"><div t=m><div t=a style="height:50%">BB BB</div></div></div></div>
            ,
            .quirks = true,
            .browser = "i=0,0,400,80 | m=0,0,400,40 | a=0,0,400,40",
        },
        .{
            .what = "a column that has no height",
            .page =
            \\<div style="height:80px"><div style="display:flex;flex-direction:column"><div t=i><div t=m><div t=a style="height:50%">BB BB</div></div></div></div></div>
            ,
            .quirks = true,
            .browser = "i=0,0,400,10 | m=0,0,400,10 | a=0,0,400,10",
        },
        .{
            .what = "a row that has none",
            .page =
            \\<div style="height:80px"><div style="display:flex"><div t=i><div t=m><div t=a style="height:50%">BB BB</div></div></div></div></div>
            ,
            .quirks = true,
            .browser = "i=0,0,50,10 | m=0,0,50,5 | a=0,0,50,5",
        },
        .{
            .what = "a row that has one",
            .page =
            \\<div style="height:80px;display:flex"><div t=i><div t=m><div t=a style="height:50%">BB BB</div></div></div></div>
            ,
            .quirks = true,
            .browser = "i=0,0,50,80 | m=0,0,50,40 | a=0,0,50,40",
        },
        .{
            .what = "an item that does not flex",
            .page =
            \\<div style="display:flex;flex-direction:column;height:100px"><div t=i style="flex:none"><div t=m><div t=a style="height:50%"></div></div><div t=z style="height:30px"></div></div></div>
            ,
            .quirks = true,
            .browser = "i=0,0,400,30 | m=0,0,400,15 | a=0,0,400,15 | z=0,15,400,30",
        },
    });
}

test "a column that wraps goes on beside itself at its least height where its largest is less (CSS 2 10.7; GitHub #512)" {
    // (Chrome 160 and Firefox 162; how wide the second is, is Chrome's.)
    try test_page.expectBrowser(&.{
        .{
            .what = "in a block",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;flex-wrap:wrap;max-height:30px;min-height:60px"><div t=a style="width:50px;height:20px"></div><div style="width:50px;height:20px"></div><div t=b style="width:50px;height:20px"></div><div t=d style="width:50px;height:20px"></div></div>
            ,
            .browser = "c=0,0,400,60 | a=0,0,50,20 | b=0,40,50,20 | d=200,0,50,20",
        },
        .{
            .what = "as wide as what is in it",
            .page =
            \\<div t=c style="display:inline-flex;flex-direction:column;flex-wrap:wrap;max-height:30px;min-height:60px"><div t=a style="width:50px;height:20px"></div><div style="width:50px;height:20px"></div><div t=b style="width:50px;height:20px"></div><div t=d style="width:50px;height:20px"></div></div>
            ,
            .browser = "c=0,0,100,60 | a=0,0,50,20 | b=0,40,50,20 | d=50,0,50,20",
        },
        .{
            .what = "with its paddings in both heights",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;flex-wrap:wrap;max-height:30px;min-height:60px;box-sizing:border-box;padding:5px;float:left"><div t=a style="width:50px;height:20px"></div><div style="width:50px;height:20px"></div><div t=b style="width:50px;height:20px"></div><div t=d style="width:50px;height:20px"></div></div>
            ,
            .browser = "c=0,0,110,60 | a=5,5,50,20 | b=55,5,50,20 | d=55,25,50,20",
        },
    });
}

test "a column that wraps goes on beside itself where its largest height is, less the paddings and the borders that are a part of that, for who asks how wide it is too (CSS Sizing 3 3.3; GitHub #512)" {
    // (Chrome 160: Firefox 162 has its columns so, and is as wide as one of them.)
    try test_page.expectBrowser(&.{
        .{
            .what = "with paddings",
            .page =
            \\<div t=c style="display:inline-flex;flex-direction:column;flex-wrap:wrap;max-height:60px;box-sizing:border-box;padding:5px"><div t=a style="width:50px;height:20px"></div><div t=b style="width:50px;height:20px"></div><div t=d style="width:50px;height:20px"></div></div>
            ,
            .browser = "c=0,0,110,50 | a=5,5,50,20 | b=5,25,50,20 | d=55,5,50,20",
        },
        .{
            .what = "with borders",
            .page =
            \\<div t=c style="display:inline-flex;flex-direction:column;flex-wrap:wrap;max-height:60px;box-sizing:border-box;border:5px solid"><div t=a style="width:50px;height:20px"></div><div t=b style="width:50px;height:20px"></div><div t=d style="width:50px;height:20px"></div></div>
            ,
            .browser = "c=0,0,110,50 | a=5,5,50,20 | b=5,25,50,20 | d=55,5,50,20",
        },
        .{
            .what = "in a box that is as wide as it is",
            .page =
            \\<div t=o style="float:left"><div t=c style="display:flex;flex-direction:column;flex-wrap:wrap;max-height:60px;box-sizing:border-box;padding:5px"><div t=a style="width:50px;height:20px"></div><div t=b style="width:50px;height:20px"></div><div t=d style="width:50px;height:20px"></div></div></div>
            ,
            .browser = "o=0,0,110,50 | c=0,0,110,50 | a=5,5,50,20 | b=5,25,50,20 | d=55,5,50,20",
        },
    });
}

test "in a page with no doctype a picture in an item has its height in percent of the container, how wide the item is follows from that, and is asked again where the item gets a height (Quirks Mode 3.5; GitHub #512)" {
    // (Chrome 160. Firefox 162 has the pictures so, and the boxes around them as wide as with
    // no height.)
    try test_page.expectBrowser(&.{
        .{
            .what = "one that grows, in a column",
            .page =
            \\<div t=o style="display:flex;height:100px"><div t=b style="display:flex;flex-direction:column;align-items:flex-start"><div t=a style="flex:1"><canvas t=x width=84 height=20 style="display:block;height:50%"></canvas></div></div></div>
            ,
            .quirks = true,
            .browser = "o=0,0,400,100 | b=0,0,210,100 | a=0,0,210,100 | x=0,0,210,50",
        },
        .{
            .what = "with a block between",
            .page =
            \\<div t=o style="display:flex;height:100px"><div t=b style="display:flex;flex-direction:column;align-items:flex-start"><div t=a style="flex:1"><div t=z><canvas t=x width=84 height=20 style="display:block;height:50%"></canvas></div></div></div></div>
            ,
            .quirks = true,
            .browser = "o=0,0,400,100 | b=0,0,210,100 | a=0,0,210,100 | z=0,0,210,50 | x=0,0,210,50",
        },
        .{
            .what = "in a float",
            .page =
            \\<div t=f style="float:left"><div t=b style="display:flex;flex-direction:column;align-items:flex-start;height:100px"><div t=a style="flex:1"><canvas t=x width=84 height=20 style="display:block;height:50%"></canvas></div></div></div>
            ,
            .quirks = true,
            .browser = "f=0,0,210,100 | b=0,0,210,100 | a=0,0,210,100 | x=0,0,210,50",
        },
        .{
            .what = "in a row",
            .page =
            \\<div t=o style="display:flex;height:100px"><div t=b style="display:flex;flex-direction:row;align-items:flex-start"><div t=a style="flex:1"><canvas t=x width=84 height=20 style="display:block;height:50%"></canvas></div></div></div>
            ,
            .quirks = true,
            .browser = "o=0,0,400,100 | b=0,0,210,100 | a=0,0,210,50 | x=0,0,210,50",
        },
        .{
            .what = "in a row, with a block between",
            .page =
            \\<div t=o style="display:flex;height:100px"><div t=b style="display:flex;flex-direction:row;align-items:flex-start"><div t=a style="flex:1"><div t=z><canvas t=x width=84 height=20 style="display:block;height:50%"></canvas></div></div></div></div>
            ,
            .quirks = true,
            .browser = "o=0,0,400,100 | b=0,0,210,100 | a=0,0,210,50 | z=0,0,210,50 | x=0,0,210,50",
        },
        .{
            .what = "a least height in percent",
            .page =
            \\<div t=o style="display:flex;height:100px"><div t=b style="display:flex;flex-direction:column;align-items:flex-start"><div t=a style="flex:1"><canvas t=x width=84 height=20 style="display:block;min-height:50%"></canvas></div></div></div>
            ,
            .quirks = true,
            .browser = "o=0,0,400,100 | b=0,0,84,100 | a=0,0,210,100 | x=0,0,210,50",
        },
        .{
            .what = "a least height, with a block between",
            .page =
            \\<div t=o style="display:flex;height:100px"><div t=b style="display:flex;flex-direction:column;align-items:flex-start"><div t=a style="flex:1"><div t=z><canvas t=x width=84 height=20 style="display:block;min-height:50%"></canvas></div></div></div></div>
            ,
            .quirks = true,
            .browser = "o=0,0,400,100 | b=0,0,84,100 | a=0,0,84,100 | z=0,0,84,20 | x=0,0,84,20",
        },
        .{
            .what = "in a block in an item with a height",
            .page =
            \\<div t=o style="display:flex;height:100px"><div t=b style="display:flex;flex-direction:column;align-items:flex-start"><div t=a style="height:60px"><div t=z><canvas t=x width=84 height=20 style="display:block;height:50%"></canvas></div></div></div></div>
            ,
            .quirks = true,
            .browser = "o=0,0,400,100 | b=0,0,126,100 | a=0,0,126,60 | z=0,0,126,30 | x=0,0,126,30",
        },
        .{
            .what = "in an item with a least height",
            .page =
            \\<div t=o style="display:flex;height:100px"><div t=b style="display:flex;flex-direction:column;align-items:flex-start"><div t=a style="min-height:60px"><canvas t=x width=84 height=20 style="display:block;height:50%"></canvas></div></div></div>
            ,
            .quirks = true,
            .browser = "o=0,0,400,100 | b=0,0,210,100 | a=0,0,126,60 | x=0,0,126,30",
        },
        .{
            .what = "the same in a row",
            .page =
            \\<div t=o style="display:flex;height:100px"><div t=b style="display:flex;flex-direction:row;align-items:flex-start"><div t=a style="min-height:60px"><canvas t=x width=84 height=20 style="display:block;height:50%"></canvas></div></div></div>
            ,
            .quirks = true,
            .browser = "o=0,0,400,100 | b=0,0,210,100 | a=0,0,210,60 | x=0,0,210,50",
        },
    });
}

test "an item that says `height: stretch` stands by its first baseline, if it is aligned so (CSS Sizing 4 4.2, Refs #1395)" {
    // (Chrome 160, and Safari 27.3 but for the fourth, in which the item is as high as its own line there. Firefox 162 knows no `stretch`.)
    try test_page.expectBrowser(&.{
        .{
            .what = "no lower than its contents",
            .page =
            \\<div t=g style="display:flex;height:20px;width:100px"><div t=a style="align-self:baseline;width:50px;height:stretch;min-height:fit-content">AA BB CC DD EE FF</div><div t=b style="align-self:baseline;padding-top:8px">B</div></div>
            ,
            .browser = "g=0,0,100,20 | a=0,8,50,30 | b=50,0,10,18",
        },
        .{
            .what = "no higher than its contents",
            .page =
            \\<div t=g style="display:flex;height:80px;width:100px"><div t=a style="align-self:baseline;width:50px;height:stretch;max-height:fit-content">AA BB CC DD EE FF</div><div t=b style="align-self:baseline;padding-top:8px">B</div></div>
            ,
            .browser = "g=0,0,100,80 | a=0,8,50,30 | b=50,0,10,18",
        },
        .{
            .what = "as high as the container",
            .page =
            \\<div t=g style="display:flex;height:60px"><div t=a style="align-self:baseline;height:stretch">AA</div><div t=b style="align-self:baseline;padding-top:8px">B</div></div>
            ,
            .browser = "g=0,0,400,60 | a=0,8,20,60 | b=20,0,10,18",
        },
        .{
            .what = "as high as the line",
            .page =
            \\<div t=g style="display:flex"><div t=a style="align-self:baseline;height:stretch">AA</div><div t=b style="align-self:baseline;padding-top:8px">B</div><div t=c>X<br>X<br>X</div></div>
            ,
            .browser = "g=0,0,400,30 | a=0,8,20,30 | b=20,0,10,18 | c=30,0,10,30",
        },
        .{
            .what = "the one that says how high the line is",
            .page =
            \\<div t=g style="display:flex"><div t=a style="align-self:baseline;height:stretch;padding-top:12px">AA<br>AA</div><div t=b style="align-self:baseline;padding-top:8px">B</div></div>
            ,
            .browser = "g=0,0,400,32 | a=0,0,20,32 | b=20,4,10,18",
        },
        .{
            .what = "a picture, whose baseline is its bottom",
            .page =
            \\<div t=g style="display:flex;height:60px"><canvas t=a width=20 height=20 style="align-self:baseline;height:stretch"></canvas><div t=b style="align-self:baseline;padding-top:28px">B</div></div>
            ,
            .browser = "g=0,0,400,60 | a=0,0,60,60 | b=60,24,10,38",
        },
    });
}

test "the lines of a flex container are as long as one another, as many as they need or as it says (CSS Flexbox 2 5.2, 6.1, 9.7)" {
    // (Chrome 160, the only one that has them; the reference tests are css/css-flexbox/balance.)
    try test_page.expectBrowser(&.{
        .{
            .what = "seven, one that fills its line, and two: of two ways that are as good the first line has the most",
            .page =
            \\<div t=x style="display:flex;flex-wrap:balance;gap:10px;width:100px"><div t=a style="width:25px;height:5px;flex:none"></div><div t=b style="width:25px;height:5px;flex:none"></div><div t=c style="width:25px;height:5px;flex:none"></div><div t=d style="width:25px;height:5px;flex:none"></div><div t=e style="width:25px;height:5px;flex:none"></div><div t=f style="width:25px;height:5px;flex:none"></div><div t=g style="width:25px;height:5px;flex:none"></div><div t=h style="width:100px;height:5px;flex:none"></div><div t=i style="width:25px;height:5px;flex:none"></div><div t=j style="width:25px;height:5px;flex:none"></div></div>
            ,
            .browser = "x=0,0,100,65 | a=0,0,25,5 | b=35,0,25,5 | c=70,0,25,5 | d=0,15,25,5 | e=35,15,25,5 | f=0,30,25,5 | g=35,30,25,5 | h=0,45,100,5 | i=0,60,25,5 | j=35,60,25,5",
        },
        .{
            .what = "as many lines as it says, though one would hold them",
            .page =
            \\<div t=x style="display:flex;flex-wrap:balance;flex-line-count:4;gap:20px;width:400px"><div t=a style="width:20px;height:5px;flex:none"></div><div t=b style="width:20px;height:5px;flex:none"></div><div t=c style="width:20px;height:5px;flex:none"></div><div t=d style="width:20px;height:5px;flex:none"></div><div t=e style="width:20px;height:5px;flex:none"></div><div t=f style="width:20px;height:5px;flex:none"></div><div t=g style="width:20px;height:5px;flex:none"></div><div t=h style="width:20px;height:5px;flex:none"></div><div t=i style="width:20px;height:5px;flex:none"></div></div>
            ,
            .browser = "x=0,0,400,80 | a=0,0,20,5 | b=40,0,20,5 | c=80,0,20,5 | d=0,25,20,5 | e=40,25,20,5 | f=0,50,20,5 | g=40,50,20,5 | h=0,75,20,5 | i=40,75,20,5",
        },
        .{
            .what = "as wide as so many lines need",
            .page =
            \\<div t=x style="display:flex;width:max-content;flex-wrap:balance;flex-line-count:2;gap:20px"><div t=a style="width:100px;height:5px;flex:none"></div><div t=b style="width:30px;height:5px;flex:none"></div><div t=c style="width:30px;height:5px;flex:none"></div></div>
            ,
            .browser = "x=0,0,100,30 | a=0,0,100,5 | b=0,25,30,5 | c=50,25,30,5",
        },
        .{
            .what = "columns that are as many, as high as the higher one",
            .page =
            \\<div t=x style="display:flex;width:max-content;flex-direction:column;flex-wrap:balance;flex-line-count:2;gap:20px"><div t=a style="width:40px;height:40px;flex:none"></div><div t=b style="width:40px;height:40px;flex:none"></div><div t=c style="width:40px;height:40px;flex:none"></div></div>
            ,
            .browser = "x=0,0,100,100 | a=0,0,40,40 | b=0,60,40,40 | c=60,0,40,40",
        },
        .{
            .what = "an item of a column has a half of the room there is",
            .page =
            \\<div t=x style="display:flex;flex-direction:column;flex-wrap:balance;flex-line-count:2;gap:20px;width:220px"><div t=a style="line-height:0"><i style="display:inline-block;width:100px;height:50px"></i><i style="display:inline-block;width:100px;height:50px"></i></div><div t=b style="height:10px"></div></div>
            ,
            .browser = "x=0,0,220,100 | a=0,0,150,100 | b=170,0,50,10",
        },
        .{
            .what = "as many lines as they need, where they are not balanced",
            .page =
            \\<div t=x style="display:flex;flex-wrap:wrap;flex-line-count:9;gap:20px;width:100px"><div t=a style="width:20px;height:5px;flex:none"></div><div t=b style="width:20px;height:5px;flex:none"></div><div t=c style="width:20px;height:5px;flex:none"></div><div t=d style="width:20px;height:5px;flex:none"></div></div>
            ,
            .browser = "x=0,0,100,30 | a=0,0,20,5 | b=40,0,20,5 | c=80,0,20,5 | d=0,25,20,5",
        },
    });
}

test "an item that is stretched and held to its contents is no larger than those, in a container whose lines go down and stand from behind (Chrome 160, Firefox 162 and Safari 27.3; GitHub #1888)" {
    try test_page.expectBrowser(&.{
        .{ .what = "beside one with a flex basis", .page = "<div t=g style=\"font-size:10px;line-height:1;display:table;width:52px\"><div t=f style=\"display:flex;flex-wrap:wrap-reverse;writing-mode:vertical-rl;float:left;justify-content:center;overflow:hidden\">X<div t=i style=\"box-sizing:border-box;writing-mode:vertical-lr;flex-basis:17px;width:min-content;height:stretch;max-width:stretch\">Z</div><div t=a style=\"direction:rtl;width:stretch;height:stretch;min-height:4px;max-height:max-content;overflow:hidden\"><div t=e style=\"line-height:1\">XX XXX</div></div></div></div>", .browser = "g=0,0,52,80 | f=0,0,20,80 | i=0,36.5,10,17 | a=10,10,10,60 | e=10,10,10,60" },
        .{ .what = "behind one with a size", .page = "<div t=g style=\"font-size:10px;line-height:1;display:table;width:52px\"><div t=f style=\"display:flex;flex-wrap:wrap-reverse;writing-mode:vertical-rl;float:left;justify-content:center;overflow:hidden\">X<div t=i style=\"width:30px;height:60px\"></div><div t=a style=\"direction:rtl;width:stretch;height:stretch;min-height:4px;max-height:max-content;overflow:hidden\"><div t=e style=\"line-height:1\">XX XXX</div></div></div></div>", .browser = "g=0,0,52,130 | f=0,0,30,130 | i=0,10,30,60 | a=0,70,30,60 | e=20,70,10,60" },
        .{ .what = "alone, on one line", .page = "<div t=g style=\"font-size:10px;line-height:1;width:52px\"><div t=f style=\"display:flex;flex-wrap:nowrap;writing-mode:vertical-rl;float:left;justify-content:center;overflow:hidden\">X<div t=a style=\"height:stretch;max-height:max-content\"><div t=e style=\"line-height:1\">XX XXX</div></div></div></div>", .browser = "g=0,0,52,0 | f=0,0,10,70 | a=0,10,10,60 | e=0,10,10,60" },
    });
}

// Chrome 159. (Firefox 162 has the same but for `min-height: fit-content` in a line of 20 px, which is nothing there; in Safari 27.3 it is what the container has room for where the lines wrap, too: 10.)
test "`max-height: stretch` is as high as the line that an item is stretched to, whatever is in it (CSS Sizing 4 4.2)" {
    try test_page.expectBrowser(&.{
        .{ .what = "nowrap stretch, max stretch, min fit-content empty 20", .page = "<div style=\"display:flex;align-items:flex-start;flex-wrap:nowrap;height:20px;width:200px\"><div style=\"width:20px;height:44px\"></div><div t=i style=\"align-self:stretch;margin:3px 0 7px;width:20px;height:stretch;max-height:stretch;min-height:fit-content\"></div></div>", .browser = "i=20,3,20,10" },
        .{ .what = "nowrap stretch, max stretch, min fit-content empty auto", .page = "<div style=\"display:flex;align-items:flex-start;flex-wrap:nowrap;width:200px\"><div style=\"width:20px;height:44px\"></div><div t=i style=\"align-self:stretch;margin:3px 0 7px;width:20px;height:stretch;max-height:stretch;min-height:fit-content\"></div></div>", .browser = "i=20,3,20,34" },
        .{ .what = "nowrap stretch, max stretch, min fit-content half 20", .page = "<div style=\"display:flex;align-items:flex-start;flex-wrap:nowrap;height:20px;width:200px\"><div style=\"width:20px;height:44px\"></div><div t=i style=\"align-self:stretch;margin:3px 0 7px;width:20px;height:stretch;max-height:stretch;min-height:fit-content\"><div t=p style=\"width:5px;height:50%\"></div></div></div>", .browser = "i=20,3,20,10 | p=20,3,5,5" },
        .{ .what = "nowrap stretch, max stretch, min fit-content half auto", .page = "<div style=\"display:flex;align-items:flex-start;flex-wrap:nowrap;width:200px\"><div style=\"width:20px;height:44px\"></div><div t=i style=\"align-self:stretch;margin:3px 0 7px;width:20px;height:stretch;max-height:stretch;min-height:fit-content\"><div t=p style=\"width:5px;height:50%\"></div></div></div>", .browser = "i=20,3,20,34 | p=20,3,5,17" },
        .{ .what = "nowrap stretch, max stretch, min fit-content fixed 20", .page = "<div style=\"display:flex;align-items:flex-start;flex-wrap:nowrap;height:20px;width:200px\"><div style=\"width:20px;height:44px\"></div><div t=i style=\"align-self:stretch;margin:3px 0 7px;width:20px;height:stretch;max-height:stretch;min-height:fit-content\"><div style=\"width:5px;height:12px\"></div></div></div>", .browser = "i=20,3,20,12" },
        .{ .what = "nowrap stretch, max stretch, min fit-content fixed auto", .page = "<div style=\"display:flex;align-items:flex-start;flex-wrap:nowrap;width:200px\"><div style=\"width:20px;height:44px\"></div><div t=i style=\"align-self:stretch;margin:3px 0 7px;width:20px;height:stretch;max-height:stretch;min-height:fit-content\"><div style=\"width:5px;height:12px\"></div></div></div>", .browser = "i=20,3,20,34" },
        .{ .what = "nowrap stretch, max stretch empty 20", .page = "<div style=\"display:flex;align-items:flex-start;flex-wrap:nowrap;height:20px;width:200px\"><div style=\"width:20px;height:44px\"></div><div t=i style=\"align-self:stretch;margin:3px 0 7px;width:20px;height:stretch;max-height:stretch\"></div></div>", .browser = "i=20,3,20,10" },
        .{ .what = "nowrap stretch, max stretch empty auto", .page = "<div style=\"display:flex;align-items:flex-start;flex-wrap:nowrap;width:200px\"><div style=\"width:20px;height:44px\"></div><div t=i style=\"align-self:stretch;margin:3px 0 7px;width:20px;height:stretch;max-height:stretch\"></div></div>", .browser = "i=20,3,20,34" },
        .{ .what = "nowrap stretch, max stretch half 20", .page = "<div style=\"display:flex;align-items:flex-start;flex-wrap:nowrap;height:20px;width:200px\"><div style=\"width:20px;height:44px\"></div><div t=i style=\"align-self:stretch;margin:3px 0 7px;width:20px;height:stretch;max-height:stretch\"><div t=p style=\"width:5px;height:50%\"></div></div></div>", .browser = "i=20,3,20,10 | p=20,3,5,5" },
        .{ .what = "nowrap stretch, max stretch half auto", .page = "<div style=\"display:flex;align-items:flex-start;flex-wrap:nowrap;width:200px\"><div style=\"width:20px;height:44px\"></div><div t=i style=\"align-self:stretch;margin:3px 0 7px;width:20px;height:stretch;max-height:stretch\"><div t=p style=\"width:5px;height:50%\"></div></div></div>", .browser = "i=20,3,20,34 | p=20,3,5,17" },
        .{ .what = "nowrap stretch, max stretch fixed 20", .page = "<div style=\"display:flex;align-items:flex-start;flex-wrap:nowrap;height:20px;width:200px\"><div style=\"width:20px;height:44px\"></div><div t=i style=\"align-self:stretch;margin:3px 0 7px;width:20px;height:stretch;max-height:stretch\"><div style=\"width:5px;height:12px\"></div></div></div>", .browser = "i=20,3,20,10" },
        .{ .what = "nowrap stretch, max stretch fixed auto", .page = "<div style=\"display:flex;align-items:flex-start;flex-wrap:nowrap;width:200px\"><div style=\"width:20px;height:44px\"></div><div t=i style=\"align-self:stretch;margin:3px 0 7px;width:20px;height:stretch;max-height:stretch\"><div style=\"width:5px;height:12px\"></div></div></div>", .browser = "i=20,3,20,34" },
        .{ .what = "nowrap auto, max stretch, min fit-content empty 20", .page = "<div style=\"display:flex;align-items:flex-start;flex-wrap:nowrap;height:20px;width:200px\"><div style=\"width:20px;height:44px\"></div><div t=i style=\"align-self:stretch;margin:3px 0 7px;width:20px;max-height:stretch;min-height:fit-content\"></div></div>", .browser = "i=20,3,20,10" },
        .{ .what = "nowrap auto, max stretch, min fit-content empty auto", .page = "<div style=\"display:flex;align-items:flex-start;flex-wrap:nowrap;width:200px\"><div style=\"width:20px;height:44px\"></div><div t=i style=\"align-self:stretch;margin:3px 0 7px;width:20px;max-height:stretch;min-height:fit-content\"></div></div>", .browser = "i=20,3,20,34" },
        .{ .what = "nowrap auto, max stretch, min fit-content half 20", .page = "<div style=\"display:flex;align-items:flex-start;flex-wrap:nowrap;height:20px;width:200px\"><div style=\"width:20px;height:44px\"></div><div t=i style=\"align-self:stretch;margin:3px 0 7px;width:20px;max-height:stretch;min-height:fit-content\"><div t=p style=\"width:5px;height:50%\"></div></div></div>", .browser = "i=20,3,20,10 | p=20,3,5,5" },
        .{ .what = "nowrap auto, max stretch, min fit-content half auto", .page = "<div style=\"display:flex;align-items:flex-start;flex-wrap:nowrap;width:200px\"><div style=\"width:20px;height:44px\"></div><div t=i style=\"align-self:stretch;margin:3px 0 7px;width:20px;max-height:stretch;min-height:fit-content\"><div t=p style=\"width:5px;height:50%\"></div></div></div>", .browser = "i=20,3,20,34 | p=20,3,5,17" },
        .{ .what = "nowrap auto, max stretch, min fit-content fixed 20", .page = "<div style=\"display:flex;align-items:flex-start;flex-wrap:nowrap;height:20px;width:200px\"><div style=\"width:20px;height:44px\"></div><div t=i style=\"align-self:stretch;margin:3px 0 7px;width:20px;max-height:stretch;min-height:fit-content\"><div style=\"width:5px;height:12px\"></div></div></div>", .browser = "i=20,3,20,12" },
        .{ .what = "nowrap auto, max stretch, min fit-content fixed auto", .page = "<div style=\"display:flex;align-items:flex-start;flex-wrap:nowrap;width:200px\"><div style=\"width:20px;height:44px\"></div><div t=i style=\"align-self:stretch;margin:3px 0 7px;width:20px;max-height:stretch;min-height:fit-content\"><div style=\"width:5px;height:12px\"></div></div></div>", .browser = "i=20,3,20,34" },
        .{ .what = "nowrap auto, max stretch empty 20", .page = "<div style=\"display:flex;align-items:flex-start;flex-wrap:nowrap;height:20px;width:200px\"><div style=\"width:20px;height:44px\"></div><div t=i style=\"align-self:stretch;margin:3px 0 7px;width:20px;max-height:stretch\"></div></div>", .browser = "i=20,3,20,10" },
        .{ .what = "nowrap auto, max stretch empty auto", .page = "<div style=\"display:flex;align-items:flex-start;flex-wrap:nowrap;width:200px\"><div style=\"width:20px;height:44px\"></div><div t=i style=\"align-self:stretch;margin:3px 0 7px;width:20px;max-height:stretch\"></div></div>", .browser = "i=20,3,20,34" },
        .{ .what = "nowrap auto, max stretch half 20", .page = "<div style=\"display:flex;align-items:flex-start;flex-wrap:nowrap;height:20px;width:200px\"><div style=\"width:20px;height:44px\"></div><div t=i style=\"align-self:stretch;margin:3px 0 7px;width:20px;max-height:stretch\"><div t=p style=\"width:5px;height:50%\"></div></div></div>", .browser = "i=20,3,20,10 | p=20,3,5,5" },
        .{ .what = "nowrap auto, max stretch half auto", .page = "<div style=\"display:flex;align-items:flex-start;flex-wrap:nowrap;width:200px\"><div style=\"width:20px;height:44px\"></div><div t=i style=\"align-self:stretch;margin:3px 0 7px;width:20px;max-height:stretch\"><div t=p style=\"width:5px;height:50%\"></div></div></div>", .browser = "i=20,3,20,34 | p=20,3,5,17" },
        .{ .what = "nowrap auto, max stretch fixed 20", .page = "<div style=\"display:flex;align-items:flex-start;flex-wrap:nowrap;height:20px;width:200px\"><div style=\"width:20px;height:44px\"></div><div t=i style=\"align-self:stretch;margin:3px 0 7px;width:20px;max-height:stretch\"><div style=\"width:5px;height:12px\"></div></div></div>", .browser = "i=20,3,20,10" },
        .{ .what = "nowrap auto, max stretch fixed auto", .page = "<div style=\"display:flex;align-items:flex-start;flex-wrap:nowrap;width:200px\"><div style=\"width:20px;height:44px\"></div><div t=i style=\"align-self:stretch;margin:3px 0 7px;width:20px;max-height:stretch\"><div style=\"width:5px;height:12px\"></div></div></div>", .browser = "i=20,3,20,34" },
        .{ .what = "nowrap auto, max stretch, min min-content empty 20", .page = "<div style=\"display:flex;align-items:flex-start;flex-wrap:nowrap;height:20px;width:200px\"><div style=\"width:20px;height:44px\"></div><div t=i style=\"align-self:stretch;margin:3px 0 7px;width:20px;max-height:stretch;min-height:min-content\"></div></div>", .browser = "i=20,3,20,10" },
        .{ .what = "nowrap auto, max stretch, min min-content empty auto", .page = "<div style=\"display:flex;align-items:flex-start;flex-wrap:nowrap;width:200px\"><div style=\"width:20px;height:44px\"></div><div t=i style=\"align-self:stretch;margin:3px 0 7px;width:20px;max-height:stretch;min-height:min-content\"></div></div>", .browser = "i=20,3,20,34" },
        .{ .what = "nowrap auto, max stretch, min min-content half 20", .page = "<div style=\"display:flex;align-items:flex-start;flex-wrap:nowrap;height:20px;width:200px\"><div style=\"width:20px;height:44px\"></div><div t=i style=\"align-self:stretch;margin:3px 0 7px;width:20px;max-height:stretch;min-height:min-content\"><div t=p style=\"width:5px;height:50%\"></div></div></div>", .browser = "i=20,3,20,10 | p=20,3,5,5" },
        .{ .what = "nowrap auto, max stretch, min min-content half auto", .page = "<div style=\"display:flex;align-items:flex-start;flex-wrap:nowrap;width:200px\"><div style=\"width:20px;height:44px\"></div><div t=i style=\"align-self:stretch;margin:3px 0 7px;width:20px;max-height:stretch;min-height:min-content\"><div t=p style=\"width:5px;height:50%\"></div></div></div>", .browser = "i=20,3,20,34 | p=20,3,5,17" },
        .{ .what = "nowrap auto, max stretch, min min-content fixed 20", .page = "<div style=\"display:flex;align-items:flex-start;flex-wrap:nowrap;height:20px;width:200px\"><div style=\"width:20px;height:44px\"></div><div t=i style=\"align-self:stretch;margin:3px 0 7px;width:20px;max-height:stretch;min-height:min-content\"><div style=\"width:5px;height:12px\"></div></div></div>", .browser = "i=20,3,20,12" },
        .{ .what = "nowrap auto, max stretch, min min-content fixed auto", .page = "<div style=\"display:flex;align-items:flex-start;flex-wrap:nowrap;width:200px\"><div style=\"width:20px;height:44px\"></div><div t=i style=\"align-self:stretch;margin:3px 0 7px;width:20px;max-height:stretch;min-height:min-content\"><div style=\"width:5px;height:12px\"></div></div></div>", .browser = "i=20,3,20,34" },
        .{ .what = "wrap stretch, max stretch, min fit-content empty 20", .page = "<div style=\"display:flex;align-items:flex-start;flex-wrap:wrap;height:20px;width:200px\"><div style=\"width:20px;height:44px\"></div><div t=i style=\"align-self:stretch;margin:3px 0 7px;width:20px;height:stretch;max-height:stretch;min-height:fit-content\"></div></div>", .browser = "i=20,3,20,34" },
        .{ .what = "wrap stretch, max stretch, min fit-content empty auto", .page = "<div style=\"display:flex;align-items:flex-start;flex-wrap:wrap;width:200px\"><div style=\"width:20px;height:44px\"></div><div t=i style=\"align-self:stretch;margin:3px 0 7px;width:20px;height:stretch;max-height:stretch;min-height:fit-content\"></div></div>", .browser = "i=20,3,20,34" },
        .{ .what = "wrap stretch, max stretch, min fit-content half 20", .page = "<div style=\"display:flex;align-items:flex-start;flex-wrap:wrap;height:20px;width:200px\"><div style=\"width:20px;height:44px\"></div><div t=i style=\"align-self:stretch;margin:3px 0 7px;width:20px;height:stretch;max-height:stretch;min-height:fit-content\"><div t=p style=\"width:5px;height:50%\"></div></div></div>", .browser = "i=20,3,20,34 | p=20,3,5,17" },
        .{ .what = "wrap stretch, max stretch, min fit-content half auto", .page = "<div style=\"display:flex;align-items:flex-start;flex-wrap:wrap;width:200px\"><div style=\"width:20px;height:44px\"></div><div t=i style=\"align-self:stretch;margin:3px 0 7px;width:20px;height:stretch;max-height:stretch;min-height:fit-content\"><div t=p style=\"width:5px;height:50%\"></div></div></div>", .browser = "i=20,3,20,34 | p=20,3,5,17" },
        .{ .what = "wrap stretch, max stretch, min fit-content fixed 20", .page = "<div style=\"display:flex;align-items:flex-start;flex-wrap:wrap;height:20px;width:200px\"><div style=\"width:20px;height:44px\"></div><div t=i style=\"align-self:stretch;margin:3px 0 7px;width:20px;height:stretch;max-height:stretch;min-height:fit-content\"><div style=\"width:5px;height:12px\"></div></div></div>", .browser = "i=20,3,20,34" },
        .{ .what = "wrap stretch, max stretch, min fit-content fixed auto", .page = "<div style=\"display:flex;align-items:flex-start;flex-wrap:wrap;width:200px\"><div style=\"width:20px;height:44px\"></div><div t=i style=\"align-self:stretch;margin:3px 0 7px;width:20px;height:stretch;max-height:stretch;min-height:fit-content\"><div style=\"width:5px;height:12px\"></div></div></div>", .browser = "i=20,3,20,34" },
        .{ .what = "wrap stretch, max stretch empty 20", .page = "<div style=\"display:flex;align-items:flex-start;flex-wrap:wrap;height:20px;width:200px\"><div style=\"width:20px;height:44px\"></div><div t=i style=\"align-self:stretch;margin:3px 0 7px;width:20px;height:stretch;max-height:stretch\"></div></div>", .browser = "i=20,3,20,34" },
        .{ .what = "wrap stretch, max stretch empty auto", .page = "<div style=\"display:flex;align-items:flex-start;flex-wrap:wrap;width:200px\"><div style=\"width:20px;height:44px\"></div><div t=i style=\"align-self:stretch;margin:3px 0 7px;width:20px;height:stretch;max-height:stretch\"></div></div>", .browser = "i=20,3,20,34" },
        .{ .what = "wrap stretch, max stretch half 20", .page = "<div style=\"display:flex;align-items:flex-start;flex-wrap:wrap;height:20px;width:200px\"><div style=\"width:20px;height:44px\"></div><div t=i style=\"align-self:stretch;margin:3px 0 7px;width:20px;height:stretch;max-height:stretch\"><div t=p style=\"width:5px;height:50%\"></div></div></div>", .browser = "i=20,3,20,34 | p=20,3,5,17" },
        .{ .what = "wrap stretch, max stretch half auto", .page = "<div style=\"display:flex;align-items:flex-start;flex-wrap:wrap;width:200px\"><div style=\"width:20px;height:44px\"></div><div t=i style=\"align-self:stretch;margin:3px 0 7px;width:20px;height:stretch;max-height:stretch\"><div t=p style=\"width:5px;height:50%\"></div></div></div>", .browser = "i=20,3,20,34 | p=20,3,5,17" },
        .{ .what = "wrap stretch, max stretch fixed 20", .page = "<div style=\"display:flex;align-items:flex-start;flex-wrap:wrap;height:20px;width:200px\"><div style=\"width:20px;height:44px\"></div><div t=i style=\"align-self:stretch;margin:3px 0 7px;width:20px;height:stretch;max-height:stretch\"><div style=\"width:5px;height:12px\"></div></div></div>", .browser = "i=20,3,20,34" },
        .{ .what = "wrap stretch, max stretch fixed auto", .page = "<div style=\"display:flex;align-items:flex-start;flex-wrap:wrap;width:200px\"><div style=\"width:20px;height:44px\"></div><div t=i style=\"align-self:stretch;margin:3px 0 7px;width:20px;height:stretch;max-height:stretch\"><div style=\"width:5px;height:12px\"></div></div></div>", .browser = "i=20,3,20,34" },
        .{ .what = "wrap auto, max stretch, min fit-content empty 20", .page = "<div style=\"display:flex;align-items:flex-start;flex-wrap:wrap;height:20px;width:200px\"><div style=\"width:20px;height:44px\"></div><div t=i style=\"align-self:stretch;margin:3px 0 7px;width:20px;max-height:stretch;min-height:fit-content\"></div></div>", .browser = "i=20,3,20,34" },
        .{ .what = "wrap auto, max stretch, min fit-content empty auto", .page = "<div style=\"display:flex;align-items:flex-start;flex-wrap:wrap;width:200px\"><div style=\"width:20px;height:44px\"></div><div t=i style=\"align-self:stretch;margin:3px 0 7px;width:20px;max-height:stretch;min-height:fit-content\"></div></div>", .browser = "i=20,3,20,34" },
        .{ .what = "wrap auto, max stretch, min fit-content half 20", .page = "<div style=\"display:flex;align-items:flex-start;flex-wrap:wrap;height:20px;width:200px\"><div style=\"width:20px;height:44px\"></div><div t=i style=\"align-self:stretch;margin:3px 0 7px;width:20px;max-height:stretch;min-height:fit-content\"><div t=p style=\"width:5px;height:50%\"></div></div></div>", .browser = "i=20,3,20,34 | p=20,3,5,17" },
        .{ .what = "wrap auto, max stretch, min fit-content half auto", .page = "<div style=\"display:flex;align-items:flex-start;flex-wrap:wrap;width:200px\"><div style=\"width:20px;height:44px\"></div><div t=i style=\"align-self:stretch;margin:3px 0 7px;width:20px;max-height:stretch;min-height:fit-content\"><div t=p style=\"width:5px;height:50%\"></div></div></div>", .browser = "i=20,3,20,34 | p=20,3,5,17" },
        .{ .what = "wrap auto, max stretch, min fit-content fixed 20", .page = "<div style=\"display:flex;align-items:flex-start;flex-wrap:wrap;height:20px;width:200px\"><div style=\"width:20px;height:44px\"></div><div t=i style=\"align-self:stretch;margin:3px 0 7px;width:20px;max-height:stretch;min-height:fit-content\"><div style=\"width:5px;height:12px\"></div></div></div>", .browser = "i=20,3,20,34" },
        .{ .what = "wrap auto, max stretch, min fit-content fixed auto", .page = "<div style=\"display:flex;align-items:flex-start;flex-wrap:wrap;width:200px\"><div style=\"width:20px;height:44px\"></div><div t=i style=\"align-self:stretch;margin:3px 0 7px;width:20px;max-height:stretch;min-height:fit-content\"><div style=\"width:5px;height:12px\"></div></div></div>", .browser = "i=20,3,20,34" },
        .{ .what = "wrap auto, max stretch empty 20", .page = "<div style=\"display:flex;align-items:flex-start;flex-wrap:wrap;height:20px;width:200px\"><div style=\"width:20px;height:44px\"></div><div t=i style=\"align-self:stretch;margin:3px 0 7px;width:20px;max-height:stretch\"></div></div>", .browser = "i=20,3,20,34" },
        .{ .what = "wrap auto, max stretch empty auto", .page = "<div style=\"display:flex;align-items:flex-start;flex-wrap:wrap;width:200px\"><div style=\"width:20px;height:44px\"></div><div t=i style=\"align-self:stretch;margin:3px 0 7px;width:20px;max-height:stretch\"></div></div>", .browser = "i=20,3,20,34" },
        .{ .what = "wrap auto, max stretch half 20", .page = "<div style=\"display:flex;align-items:flex-start;flex-wrap:wrap;height:20px;width:200px\"><div style=\"width:20px;height:44px\"></div><div t=i style=\"align-self:stretch;margin:3px 0 7px;width:20px;max-height:stretch\"><div t=p style=\"width:5px;height:50%\"></div></div></div>", .browser = "i=20,3,20,34 | p=20,3,5,17" },
        .{ .what = "wrap auto, max stretch half auto", .page = "<div style=\"display:flex;align-items:flex-start;flex-wrap:wrap;width:200px\"><div style=\"width:20px;height:44px\"></div><div t=i style=\"align-self:stretch;margin:3px 0 7px;width:20px;max-height:stretch\"><div t=p style=\"width:5px;height:50%\"></div></div></div>", .browser = "i=20,3,20,34 | p=20,3,5,17" },
        .{ .what = "wrap auto, max stretch fixed 20", .page = "<div style=\"display:flex;align-items:flex-start;flex-wrap:wrap;height:20px;width:200px\"><div style=\"width:20px;height:44px\"></div><div t=i style=\"align-self:stretch;margin:3px 0 7px;width:20px;max-height:stretch\"><div style=\"width:5px;height:12px\"></div></div></div>", .browser = "i=20,3,20,34" },
        .{ .what = "wrap auto, max stretch fixed auto", .page = "<div style=\"display:flex;align-items:flex-start;flex-wrap:wrap;width:200px\"><div style=\"width:20px;height:44px\"></div><div t=i style=\"align-self:stretch;margin:3px 0 7px;width:20px;max-height:stretch\"><div style=\"width:5px;height:12px\"></div></div></div>", .browser = "i=20,3,20,34" },
        .{ .what = "wrap auto, max stretch, min min-content empty 20", .page = "<div style=\"display:flex;align-items:flex-start;flex-wrap:wrap;height:20px;width:200px\"><div style=\"width:20px;height:44px\"></div><div t=i style=\"align-self:stretch;margin:3px 0 7px;width:20px;max-height:stretch;min-height:min-content\"></div></div>", .browser = "i=20,3,20,34" },
        .{ .what = "wrap auto, max stretch, min min-content empty auto", .page = "<div style=\"display:flex;align-items:flex-start;flex-wrap:wrap;width:200px\"><div style=\"width:20px;height:44px\"></div><div t=i style=\"align-self:stretch;margin:3px 0 7px;width:20px;max-height:stretch;min-height:min-content\"></div></div>", .browser = "i=20,3,20,34" },
        .{ .what = "wrap auto, max stretch, min min-content half 20", .page = "<div style=\"display:flex;align-items:flex-start;flex-wrap:wrap;height:20px;width:200px\"><div style=\"width:20px;height:44px\"></div><div t=i style=\"align-self:stretch;margin:3px 0 7px;width:20px;max-height:stretch;min-height:min-content\"><div t=p style=\"width:5px;height:50%\"></div></div></div>", .browser = "i=20,3,20,34 | p=20,3,5,17" },
        .{ .what = "wrap auto, max stretch, min min-content half auto", .page = "<div style=\"display:flex;align-items:flex-start;flex-wrap:wrap;width:200px\"><div style=\"width:20px;height:44px\"></div><div t=i style=\"align-self:stretch;margin:3px 0 7px;width:20px;max-height:stretch;min-height:min-content\"><div t=p style=\"width:5px;height:50%\"></div></div></div>", .browser = "i=20,3,20,34 | p=20,3,5,17" },
        .{ .what = "wrap auto, max stretch, min min-content fixed 20", .page = "<div style=\"display:flex;align-items:flex-start;flex-wrap:wrap;height:20px;width:200px\"><div style=\"width:20px;height:44px\"></div><div t=i style=\"align-self:stretch;margin:3px 0 7px;width:20px;max-height:stretch;min-height:min-content\"><div style=\"width:5px;height:12px\"></div></div></div>", .browser = "i=20,3,20,34" },
        .{ .what = "wrap auto, max stretch, min min-content fixed auto", .page = "<div style=\"display:flex;align-items:flex-start;flex-wrap:wrap;width:200px\"><div style=\"width:20px;height:44px\"></div><div t=i style=\"align-self:stretch;margin:3px 0 7px;width:20px;max-height:stretch;min-height:min-content\"><div style=\"width:5px;height:12px\"></div></div></div>", .browser = "i=20,3,20,34" },
    });
}

// (Chrome 159. Firefox 162 and Safari 27.3 have the same height for what is in it, and make nothing of `min-height: min-content`, so that the item is no higher than its other limit there.)
test "a stretched item that its contents hold on one side is as high for what is in it as its other limit lets it be (GitHub #2352)" {
    try test_page.expectBrowser(&.{
        .{ .what = "flex / block / min-height min-content;max-height 2px", .page = "<div style=\"display:flex;height:100px;width:200px\"><div t=i style=\"min-height:min-content;max-height:2px\"><div t=f style=\"height:20px;width:30px\"></div><div t=p style=\"height:50%;width:10px\"></div></div></div>", .browser = "i=0,0,30,21 | f=0,0,30,20 | p=0,20,10,1" },
        .{ .what = "flex / flex / min-height min-content;max-height 2px", .page = "<div style=\"display:flex;height:100px;width:200px\"><div t=i style=\"min-height:min-content;max-height:2px;display:flex;align-items:stretch\"><div t=f style=\"height:20px;width:30px\"></div><div t=p style=\"height:50%;width:10px\"></div><div t=s style=\"width:10px\"></div></div></div>", .browser = "i=0,0,50,20 | f=0,0,30,20 | p=30,0,10,1 | s=40,0,10,20" },
        .{ .what = "flex / grid / min-height min-content;max-height 2px", .page = "<div style=\"display:flex;height:100px;width:200px\"><div t=i style=\"min-height:min-content;max-height:2px;display:grid\"><div t=f style=\"height:20px;width:30px\"></div><div t=p style=\"height:50%;width:10px\"></div><div t=s style=\"width:10px\"></div></div></div>", .browser = "i=0,0,30,20 | f=0,0,30,20 | p=0,20,10,0 | s=0,20,10,0" },
        .{ .what = "flex / columns / min-height min-content;max-height 2px", .page = "<div style=\"display:flex;height:100px;width:200px\"><div t=i style=\"min-height:min-content;max-height:2px;columns:2;column-gap:0;width:60px\"><div t=f style=\"height:20px;width:30px\"></div><div t=p style=\"height:50%;width:10px\"></div></div></div>", .browser = "i=0,0,60,2 | f=0,0,300,2 | p=300,0,10,1" },
        .{ .what = "flex / block / min-height max-content;max-height 20%", .page = "<div style=\"display:flex;height:100px;width:200px\"><div t=i style=\"min-height:max-content;max-height:20%\"><div t=f style=\"height:20px;width:30px\"></div><div t=p style=\"height:50%;width:10px\"></div></div></div>", .browser = "i=0,0,30,30 | f=0,0,30,20 | p=0,20,10,10" },
        .{ .what = "flex / flex / min-height max-content;max-height 20%", .page = "<div style=\"display:flex;height:100px;width:200px\"><div t=i style=\"min-height:max-content;max-height:20%;display:flex;align-items:stretch\"><div t=f style=\"height:20px;width:30px\"></div><div t=p style=\"height:50%;width:10px\"></div><div t=s style=\"width:10px\"></div></div></div>", .browser = "i=0,0,50,20 | f=0,0,30,20 | p=30,0,10,10 | s=40,0,10,20" },
        .{ .what = "flex / grid / min-height max-content;max-height 20%", .page = "<div style=\"display:flex;height:100px;width:200px\"><div t=i style=\"min-height:max-content;max-height:20%;display:grid\"><div t=f style=\"height:20px;width:30px\"></div><div t=p style=\"height:50%;width:10px\"></div><div t=s style=\"width:10px\"></div></div></div>", .browser = "i=0,0,30,20 | f=0,0,30,20 | p=0,20,10,0 | s=0,20,10,0" },
        .{ .what = "flex / columns / min-height max-content;max-height 20%", .page = "<div style=\"display:flex;height:100px;width:200px\"><div t=i style=\"min-height:max-content;max-height:20%;columns:2;column-gap:0;width:60px\"><div t=f style=\"height:20px;width:30px\"></div><div t=p style=\"height:50%;width:10px\"></div></div></div>", .browser = "i=0,0,60,20 | f=0,0,60,15 | p=30,5,10,10" },
        .{ .what = "flex / block / max-height min-content;min-height 140px", .page = "<div style=\"display:flex;height:100px;width:200px\"><div t=i style=\"max-height:min-content;min-height:140px\"><div t=f style=\"height:20px;width:30px\"></div><div t=p style=\"height:50%;width:10px\"></div></div></div>", .browser = "i=0,0,30,140 | f=0,0,30,20 | p=0,20,10,70" },
        .{ .what = "flex / flex / max-height min-content;min-height 140px", .page = "<div style=\"display:flex;height:100px;width:200px\"><div t=i style=\"max-height:min-content;min-height:140px;display:flex;align-items:stretch\"><div t=f style=\"height:20px;width:30px\"></div><div t=p style=\"height:50%;width:10px\"></div><div t=s style=\"width:10px\"></div></div></div>", .browser = "i=0,0,50,140 | f=0,0,30,20 | p=30,0,10,70 | s=40,0,10,140" },
        .{ .what = "flex / grid / max-height min-content;min-height 140px", .page = "<div style=\"display:flex;height:100px;width:200px\"><div t=i style=\"max-height:min-content;min-height:140px;display:grid\"><div t=f style=\"height:20px;width:30px\"></div><div t=p style=\"height:50%;width:10px\"></div><div t=s style=\"width:10px\"></div></div></div>", .browser = "i=0,0,30,140 | f=0,0,30,20 | p=0,60,10,20 | s=0,100,10,40" },
        .{ .what = "flex / columns / max-height min-content;min-height 140px", .page = "<div style=\"display:flex;height:100px;width:200px\"><div t=i style=\"max-height:min-content;min-height:140px;columns:2;column-gap:0;width:60px\"><div t=f style=\"height:20px;width:30px\"></div><div t=p style=\"height:50%;width:10px\"></div></div></div>", .browser = "i=0,0,60,140 | f=0,0,30,20 | p=0,0,40,45" },
        .{ .what = "flex / ratio / max-height min-content;min-height 140px", .page = "<div style=\"display:flex;height:100px;width:200px\"><div t=i style=\"max-height:min-content;min-height:140px;aspect-ratio:1/1\"><div t=f style=\"height:20px;width:30px\"></div><div t=p style=\"height:50%;width:10px\"></div></div></div>", .browser = "i=0,0,140,140 | f=0,0,30,20 | p=0,20,10,70" },
        .{ .what = "flex / block / min-height min-content;max-height 40px;padding 5px;box-sizing border-box", .page = "<div style=\"display:flex;height:100px;width:200px\"><div t=i style=\"min-height:min-content;max-height:40px;padding:5px;box-sizing:border-box\"><div t=f style=\"height:20px;width:30px\"></div><div t=p style=\"height:50%;width:10px\"></div></div></div>", .browser = "i=0,0,40,45 | f=5,5,30,20 | p=5,25,10,15" },
        .{ .what = "flex / flex / min-height min-content;max-height 40px;padding 5px;box-sizing border-box", .page = "<div style=\"display:flex;height:100px;width:200px\"><div t=i style=\"min-height:min-content;max-height:40px;padding:5px;box-sizing:border-box;display:flex;align-items:stretch\"><div t=f style=\"height:20px;width:30px\"></div><div t=p style=\"height:50%;width:10px\"></div><div t=s style=\"width:10px\"></div></div></div>", .browser = "i=0,0,60,40 | f=5,5,30,20 | p=35,5,10,15 | s=45,5,10,30" },
        .{ .what = "flex / grid / min-height min-content;max-height 40px;padding 5px;box-sizing border-box", .page = "<div style=\"display:flex;height:100px;width:200px\"><div t=i style=\"min-height:min-content;max-height:40px;padding:5px;box-sizing:border-box;display:grid\"><div t=f style=\"height:20px;width:30px\"></div><div t=p style=\"height:50%;width:10px\"></div><div t=s style=\"width:10px\"></div></div></div>", .browser = "i=0,0,40,40 | f=5,5,30,20 | p=5,28.33,10,1.66 | s=5,31.66,10,3.34" },
        .{ .what = "flex / columns / min-height min-content;max-height 40px;padding 5px;box-sizing border-box", .page = "<div style=\"display:flex;height:100px;width:200px\"><div t=i style=\"min-height:min-content;max-height:40px;padding:5px;box-sizing:border-box;columns:2;column-gap:0;width:60px\"><div t=f style=\"height:20px;width:30px\"></div><div t=p style=\"height:50%;width:10px\"></div></div></div>", .browser = "i=0,0,60,40 | f=5,5,55,17.5 | p=30,7.5,10,15" },
        .{ .what = "grid / block / min-height min-content;max-height 2px", .page = "<div style=\"display:grid;grid-template-rows:100px;grid-template-columns:200px;width:200px\"><div t=i style=\"min-height:min-content;max-height:2px\"><div t=f style=\"height:20px;width:30px\"></div><div t=p style=\"height:50%;width:10px\"></div></div></div>", .browser = "i=0,0,200,21 | f=0,0,30,20 | p=0,20,10,1" },
        .{ .what = "grid / flex / min-height min-content;max-height 2px", .page = "<div style=\"display:grid;grid-template-rows:100px;grid-template-columns:200px;width:200px\"><div t=i style=\"min-height:min-content;max-height:2px;display:flex;align-items:stretch\"><div t=f style=\"height:20px;width:30px\"></div><div t=p style=\"height:50%;width:10px\"></div><div t=s style=\"width:10px\"></div></div></div>", .browser = "i=0,0,200,20 | f=0,0,30,20 | p=30,0,10,1 | s=40,0,10,20" },
        .{ .what = "grid / grid / min-height min-content;max-height 2px", .page = "<div style=\"display:grid;grid-template-rows:100px;grid-template-columns:200px;width:200px\"><div t=i style=\"min-height:min-content;max-height:2px;display:grid\"><div t=f style=\"height:20px;width:30px\"></div><div t=p style=\"height:50%;width:10px\"></div><div t=s style=\"width:10px\"></div></div></div>", .browser = "i=0,0,200,20 | f=0,0,30,20 | p=0,20,10,0 | s=0,20,10,0" },
        .{ .what = "grid / columns / min-height min-content;max-height 2px", .page = "<div style=\"display:grid;grid-template-rows:100px;grid-template-columns:200px;width:200px\"><div t=i style=\"min-height:min-content;max-height:2px;columns:2;column-gap:0;width:60px\"><div t=f style=\"height:20px;width:30px\"></div><div t=p style=\"height:50%;width:10px\"></div></div></div>", .browser = "i=0,0,60,2 | f=0,0,300,2 | p=300,0,10,1" },
        .{ .what = "grid / block / min-height max-content;max-height 20%", .page = "<div style=\"display:grid;grid-template-rows:100px;grid-template-columns:200px;width:200px\"><div t=i style=\"min-height:max-content;max-height:20%\"><div t=f style=\"height:20px;width:30px\"></div><div t=p style=\"height:50%;width:10px\"></div></div></div>", .browser = "i=0,0,200,30 | f=0,0,30,20 | p=0,20,10,10" },
        .{ .what = "grid / flex / min-height max-content;max-height 20%", .page = "<div style=\"display:grid;grid-template-rows:100px;grid-template-columns:200px;width:200px\"><div t=i style=\"min-height:max-content;max-height:20%;display:flex;align-items:stretch\"><div t=f style=\"height:20px;width:30px\"></div><div t=p style=\"height:50%;width:10px\"></div><div t=s style=\"width:10px\"></div></div></div>", .browser = "i=0,0,200,20 | f=0,0,30,20 | p=30,0,10,10 | s=40,0,10,20" },
        .{ .what = "grid / grid / min-height max-content;max-height 20%", .page = "<div style=\"display:grid;grid-template-rows:100px;grid-template-columns:200px;width:200px\"><div t=i style=\"min-height:max-content;max-height:20%;display:grid\"><div t=f style=\"height:20px;width:30px\"></div><div t=p style=\"height:50%;width:10px\"></div><div t=s style=\"width:10px\"></div></div></div>", .browser = "i=0,0,200,20 | f=0,0,30,20 | p=0,20,10,0 | s=0,20,10,0" },
        .{ .what = "grid / columns / min-height max-content;max-height 20%", .page = "<div style=\"display:grid;grid-template-rows:100px;grid-template-columns:200px;width:200px\"><div t=i style=\"min-height:max-content;max-height:20%;columns:2;column-gap:0;width:60px\"><div t=f style=\"height:20px;width:30px\"></div><div t=p style=\"height:50%;width:10px\"></div></div></div>", .browser = "i=0,0,60,20 | f=0,0,60,15 | p=30,5,10,10" },
        .{ .what = "grid / block / max-height min-content;min-height 140px", .page = "<div style=\"display:grid;grid-template-rows:100px;grid-template-columns:200px;width:200px\"><div t=i style=\"max-height:min-content;min-height:140px\"><div t=f style=\"height:20px;width:30px\"></div><div t=p style=\"height:50%;width:10px\"></div></div></div>", .browser = "i=0,0,200,140 | f=0,0,30,20 | p=0,20,10,70" },
        .{ .what = "grid / flex / max-height min-content;min-height 140px", .page = "<div style=\"display:grid;grid-template-rows:100px;grid-template-columns:200px;width:200px\"><div t=i style=\"max-height:min-content;min-height:140px;display:flex;align-items:stretch\"><div t=f style=\"height:20px;width:30px\"></div><div t=p style=\"height:50%;width:10px\"></div><div t=s style=\"width:10px\"></div></div></div>", .browser = "i=0,0,200,140 | f=0,0,30,20 | p=30,0,10,70 | s=40,0,10,140" },
        .{ .what = "grid / grid / max-height min-content;min-height 140px", .page = "<div style=\"display:grid;grid-template-rows:100px;grid-template-columns:200px;width:200px\"><div t=i style=\"max-height:min-content;min-height:140px;display:grid\"><div t=f style=\"height:20px;width:30px\"></div><div t=p style=\"height:50%;width:10px\"></div><div t=s style=\"width:10px\"></div></div></div>", .browser = "i=0,0,200,140 | f=0,0,30,20 | p=0,60,10,20 | s=0,100,10,40" },
        .{ .what = "grid / columns / max-height min-content;min-height 140px", .page = "<div style=\"display:grid;grid-template-rows:100px;grid-template-columns:200px;width:200px\"><div t=i style=\"max-height:min-content;min-height:140px;columns:2;column-gap:0;width:60px\"><div t=f style=\"height:20px;width:30px\"></div><div t=p style=\"height:50%;width:10px\"></div></div></div>", .browser = "i=0,0,60,140 | f=0,0,30,20 | p=0,0,40,45" },
        .{ .what = "grid / ratio / max-height min-content;min-height 140px", .page = "<div style=\"display:grid;grid-template-rows:100px;grid-template-columns:200px;width:200px\"><div t=i style=\"max-height:min-content;min-height:140px;aspect-ratio:1/1\"><div t=f style=\"height:20px;width:30px\"></div><div t=p style=\"height:50%;width:10px\"></div></div></div>", .browser = "i=0,0,200,200 | f=0,0,30,20 | p=0,20,10,100" },
        .{ .what = "grid / block / min-height min-content;max-height 40px;padding 5px;box-sizing border-box", .page = "<div style=\"display:grid;grid-template-rows:100px;grid-template-columns:200px;width:200px\"><div t=i style=\"min-height:min-content;max-height:40px;padding:5px;box-sizing:border-box\"><div t=f style=\"height:20px;width:30px\"></div><div t=p style=\"height:50%;width:10px\"></div></div></div>", .browser = "i=0,0,200,45 | f=5,5,30,20 | p=5,25,10,15" },
        .{ .what = "grid / flex / min-height min-content;max-height 40px;padding 5px;box-sizing border-box", .page = "<div style=\"display:grid;grid-template-rows:100px;grid-template-columns:200px;width:200px\"><div t=i style=\"min-height:min-content;max-height:40px;padding:5px;box-sizing:border-box;display:flex;align-items:stretch\"><div t=f style=\"height:20px;width:30px\"></div><div t=p style=\"height:50%;width:10px\"></div><div t=s style=\"width:10px\"></div></div></div>", .browser = "i=0,0,200,40 | f=5,5,30,20 | p=35,5,10,15 | s=45,5,10,30" },
        .{ .what = "grid / grid / min-height min-content;max-height 40px;padding 5px;box-sizing border-box", .page = "<div style=\"display:grid;grid-template-rows:100px;grid-template-columns:200px;width:200px\"><div t=i style=\"min-height:min-content;max-height:40px;padding:5px;box-sizing:border-box;display:grid\"><div t=f style=\"height:20px;width:30px\"></div><div t=p style=\"height:50%;width:10px\"></div><div t=s style=\"width:10px\"></div></div></div>", .browser = "i=0,0,200,40 | f=5,5,30,20 | p=5,28.33,10,1.66 | s=5,31.66,10,3.34" },
        .{ .what = "grid / columns / min-height min-content;max-height 40px;padding 5px;box-sizing border-box", .page = "<div style=\"display:grid;grid-template-rows:100px;grid-template-columns:200px;width:200px\"><div t=i style=\"min-height:min-content;max-height:40px;padding:5px;box-sizing:border-box;columns:2;column-gap:0;width:60px\"><div t=f style=\"height:20px;width:30px\"></div><div t=p style=\"height:50%;width:10px\"></div></div></div>", .browser = "i=0,0,60,40 | f=5,5,55,17.5 | p=30,7.5,10,15" },
        .{ .what = "wrap / block / min-height min-content;max-height 2px", .page = "<div style=\"display:flex;flex-wrap:wrap;height:100px;width:200px\"><div t=i style=\"min-height:min-content;max-height:2px\"><div t=f style=\"height:20px;width:30px\"></div><div t=p style=\"height:50%;width:10px\"></div></div></div>", .browser = "i=0,0,30,21 | f=0,0,30,20 | p=0,20,10,1" },
        .{ .what = "wrap / block / min-height max-content;max-height 20%", .page = "<div style=\"display:flex;flex-wrap:wrap;height:100px;width:200px\"><div t=i style=\"min-height:max-content;max-height:20%\"><div t=f style=\"height:20px;width:30px\"></div><div t=p style=\"height:50%;width:10px\"></div></div></div>", .browser = "i=0,0,30,30 | f=0,0,30,20 | p=0,20,10,10" },
    });
}

test "a flex container that is stretched, and is no lower than its contents, is as high as its items where they are higher than its line (GitHub #2352)" {
    try test_page.expectBrowser(&.{
        .{ .what = "flex / flex / min-height min-content", .page = "<div style=\"display:flex;height:100px;width:200px\"><div t=i style=\"min-height:min-content;display:flex;align-items:stretch\"><div t=f style=\"height:120px;width:30px\"></div><div t=p style=\"height:50%;width:10px\"></div><div t=s style=\"width:10px\"></div></div></div>", .browser = "i=0,0,50,120 | f=0,0,30,120 | p=30,0,10,50 | s=40,0,10,120" },
        .{ .what = "flex / grid / min-height min-content", .page = "<div style=\"display:flex;height:100px;width:200px\"><div t=i style=\"min-height:min-content;display:grid\"><div t=f style=\"height:120px;width:30px\"></div><div t=p style=\"height:50%;width:10px\"></div><div t=s style=\"width:10px\"></div></div></div>", .browser = "i=0,0,30,120 | f=0,0,30,120 | p=0,120,10,0 | s=0,120,10,0" },
        .{ .what = "flex / flex / min-height max-content;max-height 110px", .page = "<div style=\"display:flex;height:100px;width:200px\"><div t=i style=\"min-height:max-content;max-height:110px;display:flex;align-items:stretch\"><div t=f style=\"height:120px;width:30px\"></div><div t=p style=\"height:50%;width:10px\"></div><div t=s style=\"width:10px\"></div></div></div>", .browser = "i=0,0,50,120 | f=0,0,30,120 | p=30,0,10,50 | s=40,0,10,120" },
        .{ .what = "flex / grid / min-height max-content;max-height 110px", .page = "<div style=\"display:flex;height:100px;width:200px\"><div t=i style=\"min-height:max-content;max-height:110px;display:grid\"><div t=f style=\"height:120px;width:30px\"></div><div t=p style=\"height:50%;width:10px\"></div><div t=s style=\"width:10px\"></div></div></div>", .browser = "i=0,0,30,120 | f=0,0,30,120 | p=0,120,10,0 | s=0,120,10,0" },
        .{ .what = "flex / flex / max-height min-content", .page = "<div style=\"display:flex;height:100px;width:200px\"><div t=i style=\"max-height:min-content;display:flex;align-items:stretch\"><div t=f style=\"height:120px;width:30px\"></div><div t=p style=\"height:50%;width:10px\"></div><div t=s style=\"width:10px\"></div></div></div>", .browser = "i=0,0,50,100 | f=0,0,30,120 | p=30,0,10,50 | s=40,0,10,100" },
        .{ .what = "flex / grid / max-height min-content", .page = "<div style=\"display:flex;height:100px;width:200px\"><div t=i style=\"max-height:min-content;display:grid\"><div t=f style=\"height:120px;width:30px\"></div><div t=p style=\"height:50%;width:10px\"></div><div t=s style=\"width:10px\"></div></div></div>", .browser = "i=0,0,30,100 | f=0,0,30,120 | p=0,120,10,0 | s=0,120,10,0" },
        .{ .what = "flex / flex / max-height min-content;min-height min-content", .page = "<div style=\"display:flex;height:100px;width:200px\"><div t=i style=\"max-height:min-content;min-height:min-content;display:flex;align-items:stretch\"><div t=f style=\"height:120px;width:30px\"></div><div t=p style=\"height:50%;width:10px\"></div><div t=s style=\"width:10px\"></div></div></div>", .browser = "i=0,0,50,120 | f=0,0,30,120 | p=30,0,10,50 | s=40,0,10,120" },
        .{ .what = "flex / grid / max-height min-content;min-height min-content", .page = "<div style=\"display:flex;height:100px;width:200px\"><div t=i style=\"max-height:min-content;min-height:min-content;display:grid\"><div t=f style=\"height:120px;width:30px\"></div><div t=p style=\"height:50%;width:10px\"></div><div t=s style=\"width:10px\"></div></div></div>", .browser = "i=0,0,30,120 | f=0,0,30,120 | p=0,120,10,0 | s=0,120,10,0" },
        .{ .what = "grid / flex / min-height min-content", .page = "<div style=\"display:grid;grid-template-rows:100px;grid-template-columns:200px;width:200px\"><div t=i style=\"min-height:min-content;display:flex;align-items:stretch\"><div t=f style=\"height:120px;width:30px\"></div><div t=p style=\"height:50%;width:10px\"></div><div t=s style=\"width:10px\"></div></div></div>", .browser = "i=0,0,200,120 | f=0,0,30,120 | p=30,0,10,50 | s=40,0,10,120" },
        .{ .what = "grid / grid / min-height min-content", .page = "<div style=\"display:grid;grid-template-rows:100px;grid-template-columns:200px;width:200px\"><div t=i style=\"min-height:min-content;display:grid\"><div t=f style=\"height:120px;width:30px\"></div><div t=p style=\"height:50%;width:10px\"></div><div t=s style=\"width:10px\"></div></div></div>", .browser = "i=0,0,200,120 | f=0,0,30,120 | p=0,120,10,0 | s=0,120,10,0" },
        .{ .what = "grid / flex / min-height max-content;max-height 110px", .page = "<div style=\"display:grid;grid-template-rows:100px;grid-template-columns:200px;width:200px\"><div t=i style=\"min-height:max-content;max-height:110px;display:flex;align-items:stretch\"><div t=f style=\"height:120px;width:30px\"></div><div t=p style=\"height:50%;width:10px\"></div><div t=s style=\"width:10px\"></div></div></div>", .browser = "i=0,0,200,120 | f=0,0,30,120 | p=30,0,10,50 | s=40,0,10,120" },
        .{ .what = "grid / grid / min-height max-content;max-height 110px", .page = "<div style=\"display:grid;grid-template-rows:100px;grid-template-columns:200px;width:200px\"><div t=i style=\"min-height:max-content;max-height:110px;display:grid\"><div t=f style=\"height:120px;width:30px\"></div><div t=p style=\"height:50%;width:10px\"></div><div t=s style=\"width:10px\"></div></div></div>", .browser = "i=0,0,200,120 | f=0,0,30,120 | p=0,120,10,0 | s=0,120,10,0" },
        .{ .what = "grid / flex / max-height min-content", .page = "<div style=\"display:grid;grid-template-rows:100px;grid-template-columns:200px;width:200px\"><div t=i style=\"max-height:min-content;display:flex;align-items:stretch\"><div t=f style=\"height:120px;width:30px\"></div><div t=p style=\"height:50%;width:10px\"></div><div t=s style=\"width:10px\"></div></div></div>", .browser = "i=0,0,200,100 | f=0,0,30,120 | p=30,0,10,50 | s=40,0,10,100" },
        .{ .what = "grid / grid / max-height min-content", .page = "<div style=\"display:grid;grid-template-rows:100px;grid-template-columns:200px;width:200px\"><div t=i style=\"max-height:min-content;display:grid\"><div t=f style=\"height:120px;width:30px\"></div><div t=p style=\"height:50%;width:10px\"></div><div t=s style=\"width:10px\"></div></div></div>", .browser = "i=0,0,200,100 | f=0,0,30,120 | p=0,120,10,0 | s=0,120,10,0" },
        .{ .what = "grid / flex / max-height min-content;min-height min-content", .page = "<div style=\"display:grid;grid-template-rows:100px;grid-template-columns:200px;width:200px\"><div t=i style=\"max-height:min-content;min-height:min-content;display:flex;align-items:stretch\"><div t=f style=\"height:120px;width:30px\"></div><div t=p style=\"height:50%;width:10px\"></div><div t=s style=\"width:10px\"></div></div></div>", .browser = "i=0,0,200,120 | f=0,0,30,120 | p=30,0,10,50 | s=40,0,10,120" },
        .{ .what = "grid / grid / max-height min-content;min-height min-content", .page = "<div style=\"display:grid;grid-template-rows:100px;grid-template-columns:200px;width:200px\"><div t=i style=\"max-height:min-content;min-height:min-content;display:grid\"><div t=f style=\"height:120px;width:30px\"></div><div t=p style=\"height:50%;width:10px\"></div><div t=s style=\"width:10px\"></div></div></div>", .browser = "i=0,0,200,120 | f=0,0,30,120 | p=0,120,10,0 | s=0,120,10,0" },
    });
}
