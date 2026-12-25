//! What `min-content`, `max-content` and `fit-content` say of the least and of the largest
//! height of a box, held to a browser as flex_test.zig's pages are.

const test_page = @import("test_page.zig");

test "a least and a largest height that the contents say are what the box would be of itself (CSS Sizing 3 3.2, \"equivalent to its automatic size\"; Chrome 160. Firefox 162 has no limit there)" {
    try test_page.expectBrowser(&.{
        .{
            .what = "max-height: min-content",
            .page =
            \\<div t=a style="height:100px;max-height:min-content">AA</div>
            ,
            .browser = "a=0,0,400,10",
        },
        .{
            .what = "max-height: max-content",
            .page =
            \\<div t=a style="height:100px;max-height:max-content">AA</div>
            ,
            .browser = "a=0,0,400,10",
        },
        .{
            .what = "max-height: fit-content",
            .page =
            \\<div t=a style="height:100px;max-height:fit-content">AA</div>
            ,
            .browser = "a=0,0,400,10",
        },
        .{
            .what = "min-height: min-content",
            .page =
            \\<div t=a style="height:5px;min-height:min-content">AA</div>
            ,
            .browser = "a=0,0,400,10",
        },
        .{
            .what = "min-height: max-content",
            .page =
            \\<div t=a style="height:5px;min-height:max-content">AA</div>
            ,
            .browser = "a=0,0,400,10",
        },
        .{
            .what = "min-height: fit-content",
            .page =
            \\<div t=a style="height:5px;min-height:fit-content">AA</div>
            ,
            .browser = "a=0,0,400,10",
        },
        .{
            .what = "with a padding and a border",
            .page =
            \\<div t=a style="height:5px;min-height:fit-content;padding:3px;border:1px solid">AA</div>
            ,
            .browser = "a=0,0,400,18",
        },
        .{
            .what = "with those in its height",
            .page =
            \\<div t=a style="height:5px;min-height:fit-content;padding:3px;border:1px solid;box-sizing:border-box">AA</div>
            ,
            .browser = "a=0,0,400,18",
        },
        .{
            .what = "min-height over max-height",
            .page =
            \\<div t=a style="min-height:fit-content;max-height:5px">AA</div>
            ,
            .browser = "a=0,0,400,10",
        },
        .{
            .what = "a percentage in it is of its height without",
            .page =
            \\<div t=a style="height:100px;max-height:min-content"><div t=b style="height:50%">AA</div></div>
            ,
            .browser = "a=0,0,400,50 | b=0,0,400,50",
        },
        .{
            .what = "a percentage and a block",
            .page =
            \\<div t=a style="height:5px;min-height:fit-content"><div t=b style="height:100%">AA AA</div><div t=c>B</div></div>
            ,
            .browser = "a=0,0,400,15 | b=0,0,400,5 | c=0,5,400,10",
        },
        .{
            .what = "stretched in a row, max-height",
            .page =
            \\<div style="display:flex;height:100px"><div t=a style="max-height:min-content">AA</div></div>
            ,
            .browser = "a=0,0,20,10",
        },
        .{
            .what = "item of a row with a height, max-height",
            .page =
            \\<div style="display:flex;height:100px"><div t=a style="height:50px;max-height:min-content">AA</div></div>
            ,
            .browser = "a=0,0,20,10",
        },
        .{
            .what = "stretched in a row, min-height",
            .page =
            \\<div style="display:flex;height:5px"><div t=a style="min-height:min-content">AA</div></div>
            ,
            .browser = "a=0,0,20,10",
        },
        .{
            .what = "item of a row with a height, min-height",
            .page =
            \\<div style="display:flex;height:5px"><div t=a style="height:2px;min-height:min-content">AA</div></div>
            ,
            .browser = "a=0,0,20,10",
        },
        .{
            .what = "it makes the line, min-height",
            .page =
            \\<div t=f style="display:flex"><div t=a style="height:2px;min-height:min-content">AA</div></div>
            ,
            .browser = "f=0,0,400,10 | a=0,0,20,10",
        },
        .{
            .what = "it makes the line, max-height",
            .page =
            \\<div t=f style="display:flex"><div t=a style="height:50px;max-height:min-content">AA</div></div>
            ,
            .browser = "f=0,0,400,10 | a=0,0,20,10",
        },
        .{
            .what = "stretched to the line, max-height",
            .page =
            \\<div t=f style="display:flex"><div t=a style="max-height:min-content">AA</div><div t=b style="height:30px">AA</div></div>
            ,
            .browser = "f=0,0,400,30 | a=0,0,20,10 | b=20,0,20,30",
        },
        .{
            .what = "a column, max-height",
            .page =
            \\<div t=f style="display:flex;flex-direction:column;height:50px;max-height:min-content"><div t=a style="flex:1">AA</div></div>
            ,
            .browser = "f=0,0,400,10 | a=0,0,400,10",
        },
        .{
            .what = "a column, min-height",
            .page =
            \\<div t=f style="display:flex;flex-direction:column;height:5px;min-height:min-content"><div t=a style="flex:1">AA</div><div t=b>B</div></div>
            ,
            .browser = "f=0,0,400,20 | a=0,0,400,10 | b=0,10,400,10",
        },
        .{
            .what = "absolute between two insets, max-height",
            .page =
            \\<div style="position:relative;height:100px"><div t=a style="position:absolute;top:0;bottom:0;max-height:min-content">AA</div></div>
            ,
            .browser = "a=0,0,20,10",
        },
        .{
            .what = "absolute with a height, max-height",
            .page =
            \\<div style="position:relative;height:100px"><div t=a style="position:absolute;height:50px;max-height:min-content">AA</div></div>
            ,
            .browser = "a=0,0,20,10",
        },
        .{
            .what = "absolute between two insets, min-height",
            .page =
            \\<div style="position:relative;height:5px"><div t=a style="position:absolute;top:0;bottom:0;min-height:min-content">AA</div></div>
            ,
            .browser = "a=0,0,20,10",
        },
        .{
            .what = "the same with two lines",
            .page =
            \\<div style="position:relative;height:5px"><div t=a style="position:absolute;top:0;bottom:0;min-height:fit-content">AA<br>B</div></div>
            ,
            .browser = "a=0,0,20,20",
        },
        .{
            .what = "a float",
            .page =
            \\<div t=a style="float:left;height:5px;min-height:fit-content">AA<br>B</div>
            ,
            .browser = "a=0,0,20,20",
        },
        .{
            .what = "an inline-block",
            .page =
            \\<div t=a style="display:inline-block;height:5px;min-height:fit-content">AA<br>B</div>
            ,
            .browser = "a=0,0,20,20",
        },
        .{
            .what = "a scroll container",
            .page =
            \\<div t=a style="height:5px;min-height:fit-content;overflow:hidden">AA<br>B</div>
            ,
            .browser = "a=0,0,400,20",
        },
        .{
            .what = "a margin in it, max-height",
            .page =
            \\<div t=a style="height:20px;max-height:min-content"><div style="margin:5px">A</div></div>
            ,
            .browser = "a=0,0,400,10",
        },
        .{
            .what = "a margin in it, min-height",
            .page =
            \\<div t=a style="height:2px;min-height:min-content"><div style="margin:5px">A</div></div>
            ,
            .browser = "a=0,0,400,10",
        },
        .{
            .what = "a float that sticks out of it",
            .page =
            \\<div t=a style="height:2px;min-height:min-content"><div style="float:left;height:30px">A</div>B</div>
            ,
            .browser = "a=0,0,400,10",
        },
        .{
            .what = "a float in a scroll container",
            .page =
            \\<div t=a style="height:2px;min-height:min-content;overflow:hidden"><div style="float:left;height:30px">A</div>B</div>
            ,
            .browser = "a=0,0,400,30",
        },
        .{
            .what = "a button",
            .page =
            \\<button t=a style="height:2px;min-height:min-content;font:10px/1 Ahem;padding:0;border:0">AA</button>
            ,
            .browser = "a=0,0,20,10",
        },
        .{
            .what = "a picture stretched in a row, max-height",
            .page =
            \\<div style="display:flex;height:100px"><canvas t=a width=20 height=20 style="max-height:min-content"></canvas></div>
            ,
            .browser = "a=0,0,20,20",
        },
        .{
            .what = "a picture stretched in a row, min-height",
            .page =
            \\<div style="display:flex;height:10px"><canvas t=a width=20 height=20 style="min-height:min-content"></canvas></div>
            ,
            .browser = "a=0,0,20,20",
        },
        .{
            .what = "an absolute picture",
            .page =
            \\<div style="position:relative;height:100px"><canvas t=a width=20 height=20 style="position:absolute;height:100%;max-height:min-content"></canvas></div>
            ,
            .browser = "a=0,0,20,20",
        },
    });
}

test "and that is no more than its ratio makes of its width, or than its containment leaves (Chrome 160 and Firefox 162)" {
    try test_page.expectBrowser(&.{
        .{
            .what = "min-height is more",
            .page =
            \\<div t=a style="max-height:min-content;min-height:50px">AA</div>
            ,
            .browser = "a=0,0,400,50",
        },
        .{
            .what = "a percentage of a height that is less",
            .page =
            \\<div t=a style="height:5px;min-height:fit-content"><div t=b style="height:50%">AA</div></div>
            ,
            .browser = "a=0,0,400,5 | b=0,0,400,2.5",
        },
        .{
            .what = "a row as high as its line",
            .page =
            \\<div t=f style="display:flex;height:5px;min-height:min-content"><div t=a>AA</div></div>
            ,
            .browser = "f=0,0,400,5 | a=0,0,20,5",
        },
        .{
            .what = "a row higher than its items",
            .page =
            \\<div t=f style="display:flex;height:50px;max-height:min-content"><div t=a>AA</div></div>
            ,
            .browser = "f=0,0,400,50 | a=0,0,20,50",
        },
        .{
            .what = "a ratio, max-height",
            .page =
            \\<div t=a style="aspect-ratio:2/1;width:100px;max-height:min-content">AA</div>
            ,
            .browser = "a=0,0,100,50",
        },
        .{
            .what = "a ratio, min-height",
            .page =
            \\<div t=a style="aspect-ratio:2/1;width:10px;min-height:min-content">AA<br>BB</div>
            ,
            .browser = "a=0,0,10,5",
        },
        .{
            .what = "a ratio and a height",
            .page =
            \\<div t=a style="aspect-ratio:2/1;height:100px;max-height:min-content">AA</div>
            ,
            .browser = "a=0,0,200,100",
        },
        .{
            .what = "contain: size",
            .page =
            \\<div t=a style="height:5px;min-height:fit-content;contain:size">AA<br>B</div>
            ,
            .browser = "a=0,0,400,5",
        },
    });
}
