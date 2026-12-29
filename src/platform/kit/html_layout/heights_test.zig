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
            \\<button t=a style="height:2px;min-height:min-content;font:inherit;padding:0;border:0">AA</button>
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

test "in a page with no doctype the height of a picture in percent is of the first box around it that has a height, and a least or a largest one beside it is too (Quirks Mode 3.5)" {
    // Both browsers lay the picture out so, but for a least or a largest height beside one in
    // percent: that is of the same box in Firefox 162, as a block's is in both, and of nothing
    // in Chrome 160. How wide it makes a float that it is in only Chrome knows: there the float
    // is as wide as the picture is, in Firefox as wide as it would be with no height.
    try test_page.expectBrowser(&.{
        .{
            .what = "of the box around the block that it is in",
            .page =
            \\<div style="height:100px"><div t=z><canvas t=x width=84 height=20 style="display:block;height:50%"></canvas></div></div>
            ,
            .quirks = true,
            .browser = "z=0,0,400,50 | x=0,0,210,50",
        },
        .{
            .what = "in a float: that is as wide as the picture is then",
            .page =
            \\<div style="height:100px"><div t=z style="float:left"><canvas t=x width=84 height=20 style="display:block;height:50%"></canvas></div></div>
            ,
            .quirks = true,
            .browser = "z=0,0,210,50 | x=0,0,210,50",
        },
        .{
            .what = "in an inline-block",
            .page =
            \\<div style="height:100px"><div t=z style="display:inline-block"><canvas t=x width=84 height=20 style="display:block;height:50%"></canvas></div></div>
            ,
            .quirks = true,
            .browser = "z=0,0,210,50 | x=0,0,210,50",
        },
        .{
            .what = "in a box as narrow as what is in it",
            .page =
            \\<div style="height:100px"><div t=z style="width:min-content"><canvas t=x width=84 height=20 style="display:block;height:50%"></canvas></div></div>
            ,
            .quirks = true,
            .browser = "z=0,0,210,50 | x=0,0,210,50",
        },
        .{
            .what = "not past a positioned box",
            .page =
            \\<div style="height:100px;position:relative"><div t=z style="position:absolute"><canvas t=x width=84 height=20 style="display:block;height:50%"></canvas></div></div>
            ,
            .quirks = true,
            .browser = "z=0,0,84,20 | x=0,0,84,20",
        },
        .{
            .what = "past two of them",
            .page =
            \\<div style="height:100px"><div t=y style="float:left"><div t=z><canvas t=x width=84 height=20 style="display:block;height:50%"></canvas></div></div></div>
            ,
            .quirks = true,
            .browser = "y=0,0,210,50 | z=0,0,210,50 | x=0,0,210,50",
        },
        .{
            .what = "a least height in percent is of nothing",
            .page =
            \\<div style="height:100px"><div t=z><canvas t=x width=84 height=20 style="display:block;min-height:50%"></canvas></div></div>
            ,
            .quirks = true,
            .browser = "z=0,0,400,20 | x=0,0,84,20",
        },
        .{
            .what = "nor is a largest one of anything",
            .page =
            \\<div style="height:100px"><div t=z><canvas t=x width=84 height=20 style="display:block;max-height:15%"></canvas></div></div>
            ,
            .quirks = true,
            .browser = "z=0,0,400,20 | x=0,0,84,20",
        },
        .{
            .what = "but beside a height in percent it is of the same as that, as a block's is",
            .page =
            \\<div style="height:100px"><div t=z><canvas t=x width=84 height=20 style="display:block;height:50%;max-height:30%"></canvas></div></div>
            ,
            .quirks = true,
            .browser = "z=0,0,400,30 | x=0,0,126,30",
        },
        .{
            .what = "and a least one",
            .page =
            \\<div style="height:100px"><div t=z><canvas t=x width=84 height=20 style="display:block;height:20%;min-height:30%"></canvas></div></div>
            ,
            .quirks = true,
            .browser = "z=0,0,400,30 | x=0,0,126,30",
        },
        .{
            .what = "with a largest one in pixels",
            .page =
            \\<div style="height:100px"><div t=z><canvas t=x width=84 height=20 style="display:block;height:50%;max-height:30px"></canvas></div></div>
            ,
            .quirks = true,
            .browser = "z=0,0,400,30 | x=0,0,126,30",
        },
        .{
            .what = "its paddings are a part of it",
            .page =
            \\<div style="height:100px"><div t=z><canvas t=x width=84 height=20 style="display:block;height:50%;box-sizing:border-box;padding:5px"></canvas></div></div>
            ,
            .quirks = true,
            .browser = "z=0,0,400,50 | x=0,0,178,50",
        },
        .{
            .what = "with a width",
            .page =
            \\<div style="height:100px"><div t=z><canvas t=x width=84 height=20 style="display:block;height:50%;width:60px"></canvas></div></div>
            ,
            .quirks = true,
            .browser = "z=0,0,400,50 | x=0,0,60,50",
        },
        .{
            .what = "a float",
            .page =
            \\<div style="height:100px"><div t=z><canvas t=x width=84 height=20 style="float:left;height:50%"></canvas></div></div>
            ,
            .quirks = true,
            .browser = "z=0,0,400,0 | x=0,0,210,50",
        },
        .{
            .what = "a frame",
            .page =
            \\<div style="height:100px"><div t=z><iframe t=x style="display:block;border:0;height:50%"></iframe></div></div>
            ,
            .quirks = true,
            .browser = "z=0,0,400,50 | x=0,0,300,50",
        },
        .{
            .what = "a frame in a float",
            .page =
            \\<div style="height:100px"><div t=z style="float:left"><iframe t=x style="display:block;border:0;height:50%"></iframe></div></div>
            ,
            .quirks = true,
            .browser = "z=0,0,300,50 | x=0,0,300,50",
        },
        .{
            .what = "a text field",
            .page =
            \\<div style="height:100px"><div t=z><input t=x style="display:block;border:0;padding:0;margin:0;width:50px;height:50%"></div></div>
            ,
            .quirks = true,
            .browser = "z=0,0,400,50 | x=0,0,50,50",
        },
    });
}

test "what `stretch` says of a cell counts for nothing when the cell is asked how wide it is: its row has no height yet (CSS Tables 3 3.8; GitHub #512)" {
    // Chrome 160's, and Firefox 162 and Safari 27.3 have the same widths where the cell has no height; Safari does not ask for one that is a length either (0 and 0
    // for 40 and 240), and Firefox leaves `c` as high as the cell says.
    try test_page.expectBrowser(&.{
        .{
            .what = "its height",
            .page =
            \\<div t=t style="display:table;height:80px"><div t=d style="display:table-cell;height:stretch"><div t=c style="height:100%;aspect-ratio:2"></div></div></div>
            ,
            .browser = "t=0,0,0,80 | d=0,0,0,80 | c=0,0,160,80",
        },
        .{
            .what = "its height, beside a least one in pixels",
            .page =
            \\<div t=t style="display:table;height:80px"><div t=d style="display:table-cell;height:stretch;min-height:50px"><div t=c style="float:left;height:100%;aspect-ratio:2"></div></div></div>
            ,
            .browser = "t=0,0,0,80 | d=0,0,0,80 | c=0,0,160,80",
        },
        .{
            .what = "its least one",
            .page =
            \\<div t=t style="display:table;height:80px"><div t=d style="display:table-cell;height:20px;min-height:stretch"><div t=c style="height:100%;aspect-ratio:2"></div></div></div>
            ,
            .browser = "t=0,0,40,80 | d=0,0,40,80 | c=0,0,160,80",
        },
        .{
            .what = "its largest one",
            .page =
            \\<div t=t style="display:table;height:80px"><div t=d style="display:table-cell;height:120px;max-height:stretch"><div t=c style="float:left;height:100%;aspect-ratio:2"></div></div></div>
            ,
            .browser = "t=0,0,240,120 | d=0,0,240,120 | c=0,0,240,120",
        },
        .{
            .what = "in a table that a grid makes as high as its row",
            .page =
            \\<div t=g style="display:grid;grid-template-columns:20px;height:90px;width:200px"><div t=t style="display:table"><div t=d style="display:table-cell;height:20px;min-height:stretch"><div t=c style="float:left;height:100%;aspect-ratio:2"></div></div></div></div>
            ,
            .browser = "g=0,0,200,90 | t=0,0,40,90 | d=0,0,40,90 | c=0,0,180,90",
        },
        .{
            .what = "lengths do count",
            .page =
            \\<div t=t style="display:table;height:80px"><div t=d style="display:table-cell;height:20px;min-height:50px"><div t=c style="height:100%;aspect-ratio:2"></div></div></div>
            ,
            .browser = "t=0,0,100,80 | d=0,0,100,80 | c=0,0,160,80",
        },
    });
}

test "in a page with no doctype a percentage in the limits of a height goes past the blocks that have none of their own, as one in the height does (Chrome 160)" {
    try test_page.expectBrowser(&.{
        .{
            .what = "a least height, a largest one, and all three",
            .page =
            \\<div style="height:100px"><div t=z><div t=a style="min-height:50%"></div><div t=b style="max-height:10%"><div style="height:30px"></div></div><div t=c style="height:80%;max-height:20%;min-height:30%"></div></div></div>
            ,
            .quirks = true,
            .browser = "z=0,0,400,90 | a=0,0,400,50 | b=0,50,400,10 | c=0,60,400,30",
        },
        .{
            .what = "with one they are of nothing",
            .page =
            \\<div style="height:100px"><div t=z><div t=a style="min-height:50%"></div><div t=b style="max-height:10%"><div style="height:30px"></div></div></div></div>
            ,
            .browser = "z=0,0,400,30 | a=0,0,400,0 | b=0,0,400,30",
        },
    });
}
