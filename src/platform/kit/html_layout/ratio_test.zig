//! Boxes with an aspect ratio, held to a browser as flex_test.zig's are: where
//! Chrome 160 and Firefox 162 both have them.

const test_page = @import("test_page.zig");

test "the least and the largest size of a box with an aspect ratio count on its other axis, where that has no size of its own (CSS Sizing 4 4.4)" {
    try test_page.expectBrowser(&.{
        .{
            .what = "block, max-height",
            .page =
            \\<div t=a style="aspect-ratio:1;max-height:50px">AA</div>
            ,
            .browser = "a=0,0,50,50",
        },
        .{
            .what = "block, min-height",
            .page =
            \\<div t=a style="aspect-ratio:1;min-height:500px">AA</div>
            ,
            .browser = "a=0,0,500,500",
        },
        .{
            .what = "block, max-height, width",
            .page =
            \\<div t=a style="aspect-ratio:1;max-height:50px;width:100px">AA</div>
            ,
            .browser = "a=0,0,100,50",
        },
        .{
            .what = "float, max-height",
            .page =
            \\<div t=a style="float:left;aspect-ratio:1;max-height:50px">AAAAAAAA</div>
            ,
            .browser = "a=0,0,50,50",
        },
        .{
            .what = "float, max-height, words",
            .page =
            \\<div t=a style="float:left;aspect-ratio:1;max-height:50px">AAAA BBBB CCCC</div>
            ,
            .browser = "a=0,0,50,50",
        },
        .{
            .what = "float, min-height",
            .page =
            \\<div t=a style="float:left;aspect-ratio:1;min-height:50px">AA</div>
            ,
            .browser = "a=0,0,50,50",
        },
        .{
            .what = "float, min-height, max-width",
            .page =
            \\<div t=a style="float:left;aspect-ratio:1;min-height:50px;max-width:30px">AA</div>
            ,
            .browser = "a=0,0,30,50",
        },
        .{
            .what = "float, max-height, min-width",
            .page =
            \\<div t=a style="float:left;aspect-ratio:1;max-height:50px;min-width:70px">AAAAAAAA</div>
            ,
            .browser = "a=0,0,70,50",
        },
        .{
            .what = "float, min over max",
            .page =
            \\<div t=a style="float:left;aspect-ratio:1/2;min-height:50px;max-height:0px">AAAAAAAA</div>
            ,
            .browser = "a=0,0,25,50",
        },
        .{
            .what = "float, width max-content, max-height",
            .page =
            \\<div t=a style="float:left;aspect-ratio:1;max-height:50px;width:max-content">AAAA BBBB CCCC</div>
            ,
            .browser = "a=0,0,50,50",
        },
        .{
            .what = "block, width max-content, max-height",
            .page =
            \\<div t=a style="aspect-ratio:1;max-height:50px;width:max-content">AAAA BBBB CCCC</div>
            ,
            .browser = "a=0,0,50,50",
        },
        .{
            .what = "abs, max-height",
            .page =
            \\<div t=a style="position:absolute;aspect-ratio:1;max-height:50px">AAAA BBBB CCCC</div>
            ,
            .browser = "a=0,0,50,50",
        },
        .{
            .what = "abs, left right, max-height",
            .page =
            \\<div t=a style="position:absolute;left:0;right:0;aspect-ratio:1;max-height:50px">AAAA BBBB CCCC</div>
            ,
            .browser = "a=0,0,50,50",
        },
        .{
            .what = "abs, top bottom",
            .page =
            \\<div t=a style="position:absolute;top:0;bottom:0;aspect-ratio:1">AA</div>
            ,
            .in = "height:100px",
            .browser = "a=0,0,100,100",
        },
        .{
            .what = "abs, top bottom, min-height",
            .page =
            \\<div t=a style="position:absolute;top:20%;bottom:10px;aspect-ratio:1;min-height:75%">AAAA BBBB</div>
            ,
            .in = "height:100px",
            .browser = "a=0,20,75,75",
        },
        .{
            .what = "float, height min-content",
            .page =
            \\<div t=a style="float:left;aspect-ratio:1;height:min-content">AAAAA</div>
            ,
            .browser = "a=0,0,50,50",
        },
        .{
            .what = "block, height max-content",
            .page =
            \\<div t=a style="aspect-ratio:1;height:max-content;width:60px">AAAAA</div>
            ,
            .browser = "a=0,0,60,60",
        },
        .{
            .what = "block, height fit-content",
            .page =
            \\<div t=a style="aspect-ratio:1;height:fit-content;width:60px">AAAAA</div>
            ,
            .browser = "a=0,0,60,60",
        },
        .{
            .what = "float around, max-height",
            .page =
            \\<div t=o style="float:left"><div t=a style="aspect-ratio:1;max-height:50px">AAAA BBBB CCCC</div></div>
            ,
            .browser = "o=0,0,50,50 | a=0,0,50,50",
        },
        .{
            .what = "float around, min-height",
            .page =
            \\<div t=o style="float:left"><div t=a style="aspect-ratio:1;min-height:50px">AA</div></div>
            ,
            .browser = "o=0,0,50,50 | a=0,0,50,50",
        },
        .{
            .what = "box-sizing, float, max-height",
            .page =
            \\<div t=a style="float:left;aspect-ratio:1;max-height:50px;padding:5px;box-sizing:border-box">AAAA BBBB CCCC</div>
            ,
            .browser = "a=0,0,50,50",
        },
        .{
            .what = "content box, float, max-height",
            .page =
            \\<div t=a style="float:left;aspect-ratio:1;max-height:50px;padding:5px">AAAA BBBB CCCC</div>
            ,
            .browser = "a=0,0,60,60",
        },
        .{
            .what = "scroll, float, max-height",
            .page =
            \\<div t=a style="float:left;aspect-ratio:1;max-height:50px;overflow:hidden">AAAAAAAA</div>
            ,
            .browser = "a=0,0,50,50",
        },
    });
}

test "so do those of an item of a flex container: on what it takes along its line, and across it as large as it came out (CSS Sizing 4 4.4, CSS Flexbox 1 4.5, 9.2, 9.4)" {
    try test_page.expectBrowser(&.{
        .{
            .what = "row, max-height",
            .page =
            \\<div t=c style="display:flex"><div t=a style="aspect-ratio:1;max-height:50px">AAAA BBBB CCCC</div></div>
            ,
            .browser = "c=0,0,400,50 | a=0,0,50,50",
        },
        .{
            .what = "row, max-height, long word",
            .page =
            \\<div t=c style="display:flex"><div t=a style="aspect-ratio:1;max-height:50px">AAAAAAAA</div></div>
            ,
            .browser = "c=0,0,400,50 | a=0,0,50,50",
        },
        .{
            .what = "row, min-height",
            .page =
            \\<div t=c style="display:flex"><div t=a style="aspect-ratio:1;min-height:50px">AA</div></div>
            ,
            .browser = "c=0,0,400,50 | a=0,0,50,50",
        },
        .{
            .what = "row, max-height, stretched",
            .page =
            \\<div t=c style="display:flex;height:80px"><div t=a style="aspect-ratio:1;max-height:50px">AAAA BBBB CCCC</div></div>
            ,
            .browser = "c=0,0,400,80 | a=0,0,50,50",
        },
        .{
            .what = "row, min over max",
            .page =
            \\<div t=c style="display:flex"><div t=a style="aspect-ratio:1/2;min-height:50px;max-height:0px">AAAA BBBB CCCC</div><div t=b>B</div></div>
            ,
            .browser = "c=0,0,400,50 | a=0,0,25,50 | b=25,0,10,50",
        },
        .{
            .what = "row, basis min-content, min-height",
            .page =
            \\<div t=c style="display:flex"><div t=a style="flex-basis:min-content;aspect-ratio:1;min-height:10px">AAAA BBBB CCCC</div></div>
            ,
            .browser = "c=0,0,400,40 | a=0,0,40,40",
        },
        .{
            .what = "row, basis content, max-height",
            .page =
            \\<div t=c style="display:flex"><div t=a style="flex-basis:content;aspect-ratio:1;max-height:30px;width:80px">AAAA BBBB CCCC</div></div>
            ,
            .browser = "c=0,0,400,30 | a=0,0,30,30",
        },
        .{
            .what = "row, width, height min-content",
            .page =
            \\<div t=c style="display:flex"><div t=a style="aspect-ratio:1;width:40px;height:min-content">A</div></div>
            ,
            .browser = "c=0,0,400,40 | a=0,0,40,40",
        },
        .{
            .what = "row, grow, max-height",
            .page =
            \\<div t=c style="display:flex"><div t=a style="flex:1;aspect-ratio:1;max-height:50px">AAAA BBBB CCCC</div></div>
            ,
            .browser = "c=0,0,400,50 | a=0,0,400,50",
        },
        .{
            .what = "row, shrinks, max-height",
            .page =
            \\<div t=c style="display:flex;width:30px"><div t=a style="aspect-ratio:1;max-height:50px">AAAA BBBB CCCC</div><div t=b>BB</div></div>
            ,
            .browser = "c=0,0,30,40 | a=0,0,40,40 | b=40,0,20,40",
        },
        .{
            .what = "row, height, shrinks",
            .page =
            \\<div t=c style="display:flex;width:30px"><div t=a style="aspect-ratio:1;height:50px">A</div></div>
            ,
            .browser = "c=0,0,30,50 | a=0,0,50,50",
        },
        .{
            .what = "row, height, max-height",
            .page =
            \\<div t=c style="display:flex"><div t=a style="aspect-ratio:1;height:50px;max-height:20px">A</div></div>
            ,
            .browser = "c=0,0,400,20 | a=0,0,20,20",
        },
        .{
            .what = "row, float around, max-height",
            .page =
            \\<div t=c style="display:flex;float:left"><div t=a style="aspect-ratio:1;max-height:50px">AAAA BBBB CCCC</div></div>
            ,
            .browser = "c=0,0,50,50 | a=0,0,50,50",
        },
        .{
            .what = "column, max-width",
            .page =
            \\<div t=c style="display:flex;flex-direction:column"><div t=a style="aspect-ratio:1/2;max-width:10px">AAAA BBBB CCCC DDDD</div></div>
            ,
            .browser = "c=0,0,400,20 | a=0,0,10,20",
        },
        .{
            .what = "column, max-width, wrap",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;flex-wrap:wrap"><div t=a style="aspect-ratio:1/2;max-width:10px">AAAA BBBB CCCC DDDD</div></div>
            ,
            .browser = "c=0,0,400,20 | a=0,0,10,20",
        },
        .{
            .what = "column, min-width",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;align-items:flex-start"><div t=a style="aspect-ratio:1/2;min-width:50px">A</div></div>
            ,
            .browser = "c=0,0,400,100 | a=0,0,50,100",
        },
        .{
            .what = "column, grow",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;height:100px;align-items:flex-start"><div t=a style="aspect-ratio:2/1;flex-grow:0.5">AAAA BBBB</div></div>
            ,
            .browser = "c=0,0,400,100 | a=0,0,145,72.5",
        },
        .{
            .what = "column, grow, wrap",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;height:100px;flex-wrap:wrap;align-content:flex-start"><div t=a style="aspect-ratio:2/1;flex-grow:0.5">AAAA BBBB</div></div>
            ,
            .browser = "c=0,0,400,100 | a=0,0,145,72.5",
        },
        .{
            .what = "column, stretched",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;width:100px"><div t=a style="aspect-ratio:2/1">AAAA BBBB</div></div>
            ,
            .browser = "c=0,0,100,50 | a=0,0,100,50",
        },
        .{
            .what = "column, stretched, shrinks",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;width:100px;height:30px"><div t=a style="aspect-ratio:2/1">AAAA BBBB</div></div>
            ,
            .browser = "c=0,0,100,30 | a=0,0,100,50",
        },
        .{
            .what = "column, start",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;width:100px;align-items:flex-start"><div t=a style="aspect-ratio:2/1">AAAA BBBB CCCC</div></div>
            ,
            .browser = "c=0,0,100,50 | a=0,0,100,50",
        },
        .{
            .what = "column, start, max-height",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;width:100px;align-items:flex-start"><div t=a style="aspect-ratio:2/1;max-height:20px">AAAA BBBB CCCC</div></div>
            ,
            .browser = "c=0,0,100,20 | a=0,0,40,20",
        },
        .{
            .what = "column, max-content width, stretch",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;width:200px"><div t=a style="aspect-ratio:1;max-width:max-content;flex:auto;border:5px solid">AA BB</div></div>
            ,
            .browser = "c=0,0,200,60 | a=0,0,60,60",
        },
        .{
            .what = "column, height, stretch",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;width:200px"><div t=a style="aspect-ratio:2/1;height:80px;margin-left:auto">AA</div></div>
            ,
            .browser = "c=0,0,200,80 | a=40,0,160,80",
        },
        .{
            .what = "column, basis, shrinks",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;height:40px"><div t=a style="aspect-ratio:2/1;flex:0 1 100px;align-self:center">AA</div></div>
            ,
            .browser = "c=0,0,400,40 | a=160,0,80,40",
        },
    });
}

test "what the contents of a box with an aspect ratio take is what the ratio makes of its height, where that is known (CSS Sizing 4 4.2)" {
    try test_page.expectBrowser(&.{
        .{
            .what = "float, ratio, height, width max-content",
            .page =
            \\<div t=a style="float:left;aspect-ratio:1/2;height:120px;width:max-content">AA</div>
            ,
            .browser = "a=0,0,60,120",
        },
        .{
            .what = "float, ratio, height, width min-content",
            .page =
            \\<div t=a style="float:left;aspect-ratio:1/2;height:120px;width:min-content">AA BBBBBBBB</div>
            ,
            .browser = "a=0,0,80,120",
        },
        .{
            .what = "float, ratio, height, width fit-content",
            .page =
            \\<div t=a style="float:left;aspect-ratio:1/2;height:120px;width:fit-content">AA</div>
            ,
            .browser = "a=0,0,60,120",
        },
        .{
            .what = "float, ratio, height, min-width fit-content",
            .page =
            \\<div t=a style="float:left;aspect-ratio:1/2;height:120px;min-width:fit-content">AAAA BBBB CCCC</div>
            ,
            .browser = "a=0,0,60,120",
        },
        .{
            .what = "float, ratio, height, min-width min-content",
            .page =
            \\<div t=a style="float:left;aspect-ratio:1/2;height:120px;min-width:min-content">AAAAAAAA</div>
            ,
            .browser = "a=0,0,60,120",
        },
        .{
            .what = "float, ratio, height, max-width min-content",
            .page =
            \\<div t=a style="float:left;aspect-ratio:1/2;height:120px;max-width:min-content">AA BB</div>
            ,
            .browser = "a=0,0,60,120",
        },
        .{
            .what = "float, ratio, width 30, min-width max-content",
            .page =
            \\<div t=a style="float:left;aspect-ratio:1/2;height:120px;width:30px;min-width:max-content">AA BB</div>
            ,
            .browser = "a=0,0,60,120",
        },
        .{
            .what = "block, ratio, height, width max-content",
            .page =
            \\<div t=a style="aspect-ratio:1/2;height:120px;width:max-content">AA</div>
            ,
            .browser = "a=0,0,60,120",
        },
        .{
            .what = "float, ratio, no height, min-width max-content",
            .page =
            \\<div t=a style="float:left;aspect-ratio:1/2;width:10px;min-width:max-content">AA BB</div>
            ,
            .browser = "a=0,0,50,100",
        },
        .{
            .what = "float, ratio, min-height, width max-content",
            .page =
            \\<div t=a style="float:left;aspect-ratio:1/2;min-height:120px;width:max-content">AA BB</div>
            ,
            .browser = "a=0,0,60,120",
        },
        .{
            .what = "float, ratio, height, overflow, min-width min-content",
            .page =
            \\<div t=a style="float:left;aspect-ratio:1/2;height:120px;min-width:min-content;overflow:hidden">AAAAAAAA</div>
            ,
            .browser = "a=0,0,60,120",
        },
        .{
            .what = "float around, ratio, height, width max-content",
            .page =
            \\<div t=o style="float:left"><div t=a style="aspect-ratio:1/2;height:120px;width:max-content">AA</div></div>
            ,
            .browser = "o=0,0,60,120 | a=0,0,60,120",
        },
        .{
            .what = "float around, ratio, height, min-width fit-content",
            .page =
            \\<div t=o style="float:left"><div t=a style="aspect-ratio:1/2;height:120px;min-width:fit-content">AAAA BBBB CCCC</div></div>
            ,
            .browser = "o=0,0,60,120 | a=0,0,60,120",
        },
        .{
            .what = "row, ratio, height, basis content",
            .page =
            \\<div t=c style="display:flex"><div t=a style="aspect-ratio:1/2;height:120px;flex-basis:content">AA</div></div>
            ,
            .browser = "c=0,0,400,120 | a=0,0,60,120",
        },
        .{
            .what = "row, ratio, height, basis min-content",
            .page =
            \\<div t=c style="display:flex"><div t=a style="aspect-ratio:1/2;height:120px;flex-basis:min-content">AA</div></div>
            ,
            .browser = "c=0,0,400,120 | a=0,0,60,120",
        },
        .{
            .what = "row, ratio, height, min-width max-content",
            .page =
            \\<div t=c style="display:flex"><div t=a style="aspect-ratio:1/2;height:120px;flex-basis:10px;min-width:max-content">AAAAAAAA</div></div>
            ,
            .browser = "c=0,0,400,120 | a=0,0,60,120",
        },
        .{
            .what = "column, ratio, height, min-width fit-content",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;align-items:flex-start"><div t=a style="aspect-ratio:1/2;height:120px;min-width:fit-content">AAAAAAAA</div></div>
            ,
            .browser = "c=0,0,400,120 | a=0,0,60,120",
        },
    });
}

test "an item with an aspect ratio in a column that is as wide as its contents (CSS Sizing 4 4.2, CSS Flexbox 1 9.9.2)" {
    try test_page.expectBrowser(&.{
        .{
            .what = "column, ratio, height, stretch",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;width:200px"><div t=a style="aspect-ratio:1/2;height:120px">A</div></div>
            ,
            .browser = "c=0,0,200,120 | a=0,0,200,120",
        },
        .{
            .what = "column, ratio, height, stretch, min-width fit-content",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;width:200px"><div t=a style="aspect-ratio:1/2;height:120px;min-width:fit-content">A</div></div>
            ,
            .browser = "c=0,0,200,120 | a=0,0,200,120",
        },
        .{
            .what = "column, ratio, height, stretch, min-width max-content",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;width:200px"><div t=a style="aspect-ratio:1/2;height:120px;min-width:max-content">A</div></div>
            ,
            .browser = "c=0,0,200,120 | a=0,0,200,120",
        },
        .{
            .what = "column, ratio, height, stretch, min-width 10px",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;width:200px"><div t=a style="aspect-ratio:1/2;height:120px;min-width:10px">A</div></div>
            ,
            .browser = "c=0,0,200,120 | a=0,0,200,120",
        },
        .{
            .what = "column, no ratio, height, stretch, min-width fit-content",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;width:200px"><div t=a style="height:120px;min-width:fit-content">A</div></div>
            ,
            .browser = "c=0,0,200,120 | a=0,0,200,120",
        },
        .{
            .what = "column in a float, ratio, height, min-width fit-content",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;float:left"><div t=a style="aspect-ratio:1/2;height:120px;min-width:fit-content">A</div><div t=b style="width:70px">B</div></div>
            ,
            .browser = "c=0,0,70,130 | a=0,0,70,120 | b=0,120,70,10",
        },
        .{
            .what = "column in a float, ratio, height",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;float:left"><div t=a style="aspect-ratio:1/2;height:120px">A</div><div t=b style="width:70px">B</div></div>
            ,
            .browser = "c=0,0,70,130 | a=0,0,70,120 | b=0,120,70,10",
        },
        .{
            .what = "column in a float, ratio, a flex container",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;float:left"><div t=a style="aspect-ratio:1/2;height:120px;min-width:fit-content;display:flex">A</div><div t=b style="width:70px">B</div></div>
            ,
            .browser = "c=0,0,70,130 | a=0,0,70,120 | b=0,120,70,10",
        },
        .{
            .what = "column in a float, ratio, contents wider",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;float:left"><div t=a style="aspect-ratio:1/2;height:120px;min-width:fit-content;box-sizing:border-box"><div style="width:70px">X</div></div></div>
            ,
            .browser = "c=0,0,60,120 | a=0,0,60,120",
        },
        .{
            .what = "column in a float, ratio, contents wider, min 0",
            .page =
            \\<div t=c style="display:flex;flex-direction:column;float:left"><div t=a style="aspect-ratio:1/2;height:120px;min-width:0px"><div style="width:70px">X</div></div></div>
            ,
            .browser = "c=0,0,60,120 | a=0,0,60,120",
        },
        .{
            .what = "max-width fit-content, ratio, min-height",
            .page =
            \\<div t=c style="display:flex;flex-direction:column"><div t=a style="width:100px;max-width:fit-content;min-height:30px;padding:5px;aspect-ratio:2/1">AA BB</div></div>
            ,
            .browser = "c=0,0,400,40 | a=0,0,70,40",
        },
    });
}

test "what `min-content` and its like say of the least or the largest width of a picture is the width that its height gives it (CSS Sizing 3 5.1)" {
    try test_page.expectBrowser(&.{
        .{
            .what = "max-width: min-content",
            .page =
            \\<canvas t=c width=40 height=20 style="width:200px;max-width:min-content;display:block"></canvas>
            ,
            .browser = "c=0,0,40,20",
        },
        .{
            .what = "max-width: max-content",
            .page =
            \\<canvas t=c width=40 height=20 style="width:200px;max-width:max-content;display:block"></canvas>
            ,
            .browser = "c=0,0,40,20",
        },
        .{
            .what = "max-width: fit-content",
            .page =
            \\<canvas t=c width=40 height=20 style="width:200px;max-width:fit-content;display:block"></canvas>
            ,
            .browser = "c=0,0,40,20",
        },
        .{
            .what = "max-width: fit-content, with a height",
            .page =
            \\<canvas t=c width=40 height=20 style="width:200px;max-width:fit-content;height:10px;display:block"></canvas>
            ,
            .browser = "c=0,0,20,10",
        },
        .{
            .what = "min-width: min-content",
            .page =
            \\<canvas t=c width=40 height=20 style="width:10px;min-width:min-content;display:block"></canvas>
            ,
            .browser = "c=0,0,40,20",
        },
        .{
            .what = "min-width: max-content, with a height",
            .page =
            \\<canvas t=c width=40 height=20 style="width:10px;min-width:max-content;height:50px;display:block"></canvas>
            ,
            .browser = "c=0,0,100,50",
        },
        .{
            .what = "max-width, box-sizing",
            .page =
            \\<canvas t=c width=40 height=20 style="width:200px;max-width:min-content;padding:5px;border:1px solid;box-sizing:border-box;display:block"></canvas>
            ,
            .browser = "c=0,0,52,32",
        },
        .{
            .what = "max-width, box-sizing, with a height",
            .page =
            \\<canvas t=c width=40 height=20 style="width:200px;max-width:min-content;height:32px;padding:5px;border:1px solid;box-sizing:border-box;display:block"></canvas>
            ,
            .browser = "c=0,0,52,32",
        },
        .{
            .what = "max-width, no width",
            .page =
            \\<canvas t=c width=40 height=20 style="max-width:min-content;height:30px;max-height:10px;display:block"></canvas>
            ,
            .browser = "c=0,0,20,10",
        },
        .{
            .what = "a frame, max-width",
            .page =
            \\<iframe t=c style="width:400px;max-width:min-content;border:0;display:block"></iframe>
            ,
            .browser = "c=0,0,300,150",
        },
        .{
            .what = "a frame, min-width",
            .page =
            \\<iframe t=c style="width:10px;min-width:max-content;border:0;display:block"></iframe>
            ,
            .browser = "c=0,0,300,150",
        },
        .{
            .what = "width: min-content",
            .page =
            \\<canvas t=c width=40 height=20 style="width:min-content;height:100px;display:block"></canvas>
            ,
            .browser = "c=0,0,200,100",
        },
        .{
            .what = "wider than what it is in",
            .page =
            \\<canvas t=c width=500 height=20 style="width:fit-content;display:block"></canvas>
            ,
            .browser = "c=0,0,500,20",
        },
        .{
            .what = "wider than what it is in, max-width",
            .page =
            \\<canvas t=c width=500 height=20 style="max-width:fit-content;display:block"></canvas>
            ,
            .browser = "c=0,0,500,20",
        },
        .{
            .what = "item of a row",
            .page =
            \\<div style="display:flex"><canvas t=c width=40 height=20 style="width:200px;max-width:min-content"></canvas></div>
            ,
            .browser = "c=0,0,40,20",
        },
        .{
            .what = "item of a row that grows",
            .page =
            \\<div style="display:flex"><canvas t=c width=40 height=20 style="flex:1;max-width:min-content"></canvas></div>
            ,
            .browser = "c=0,0,40,20",
        },
        .{
            .what = "item of a row that shrinks",
            .page =
            \\<div style="display:flex;width:30px"><canvas t=c width=40 height=20 style="flex:1;min-width:min-content"></canvas></div>
            ,
            .browser = "c=0,0,40,20",
        },
        .{
            .what = "item of a column",
            .page =
            \\<div style="display:flex;flex-direction:column"><canvas t=c width=40 height=20 style="width:200px;max-width:min-content"></canvas></div>
            ,
            .browser = "c=0,0,40,20",
        },
        .{
            .what = "item of a column that grows",
            .page =
            \\<div style="display:flex;flex-direction:column;height:100px"><canvas t=c width=40 height=20 style="flex:1;width:200px;max-width:min-content"></canvas></div>
            ,
            .browser = "c=0,0,200,100",
        },
        .{
            .what = "stretched in a column",
            .page =
            \\<div style="display:flex;flex-direction:column"><canvas t=c width=40 height=20 style="max-width:min-content"></canvas></div>
            ,
            .browser = "c=0,0,40,20",
        },
        .{
            .what = "item of a column, min-width",
            .page =
            \\<div style="display:flex;flex-direction:column"><canvas t=c width=40 height=20 style="min-width:max-content;width:10px"></canvas></div>
            ,
            .browser = "c=0,0,40,20",
        },
        .{
            .what = "in a float",
            .page =
            \\<div style="float:left" t=f><canvas t=c width=40 height=20 style="width:200px;max-width:min-content;display:block"></canvas></div>
            ,
            .browser = "f=0,0,40,20 | c=0,0,40,20",
        },
        .{
            .what = "in a float, in percent",
            .page =
            \\<div style="float:left" t=f><canvas t=c width=40 height=20 style="width:100%;max-width:min-content;display:block"></canvas></div>
            ,
            .browser = "f=0,0,40,20 | c=0,0,40,20",
        },
        .{
            .what = "absolute",
            .page =
            \\<div style="position:absolute;height:100px;width:200px"><canvas t=c width=40 height=20 style="width:200px;height:25%;max-width:fit-content;position:absolute"></canvas></div>
            ,
            .browser = "c=0,0,50,25",
        },
        .{
            .what = "absolute, between two insets",
            .page =
            \\<div style="position:absolute;height:100px;width:200px"><canvas t=c width=40 height=20 style="left:0;right:0;width:100%;max-width:max-content;position:absolute"></canvas></div>
            ,
            .browser = "c=0,0,40,20",
        },
        .{
            .what = "another ratio",
            .page =
            \\<canvas t=c width=40 height=20 style="width:200px;max-width:min-content;aspect-ratio:1/1;display:block"></canvas>
            ,
            .browser = "c=0,0,40,40",
        },
        .{
            .what = "another ratio, with a height",
            .page =
            \\<canvas t=c width=40 height=20 style="width:200px;max-width:min-content;aspect-ratio:1/1;height:50px;display:block"></canvas>
            ,
            .browser = "c=0,0,50,50",
        },
        .{
            .what = "item of a column with a basis, min-height",
            .page =
            \\<div style="display:flex;flex-direction:column"><canvas t=c width=40 height=40 style="flex:auto;width:60px;max-width:min-content;min-height:20px"></canvas></div>
            ,
            .browser = "c=0,0,40,40",
        },
        .{
            .what = "item of a column, in percent",
            .page =
            \\<div style="display:flex;flex-direction:column"><canvas t=c width=20 height=20 style="flex-basis:max-content;width:100%;max-width:fit-content;margin-right:auto"></canvas></div>
            ,
            .browser = "c=0,0,20,20",
        },
        .{
            .what = "item of a column, in percent, min-height",
            .page =
            \\<div style="display:flex;flex-direction:column"><canvas t=c width=20 height=20 style="flex-basis:max-content;width:100%;max-width:fit-content;min-height:50px"></canvas></div>
            ,
            .browser = "c=0,0,50,50",
        },
    });
}

test "and of its height, the one that its width gives it; each within the limits of the other (Chrome 160, as WPT css-sizing/replaced-max-height-min-content.html has it. Firefox 162 lets a height have no such limit, and takes no other limit into account)" {
    try test_page.expectBrowser(&.{
        .{
            .what = "max-height: min-content",
            .page =
            \\<canvas t=c width=40 height=20 style="height:200px;max-height:min-content;display:block"></canvas>
            ,
            .browser = "c=0,0,40,20",
        },
        .{
            .what = "max-height: max-content",
            .page =
            \\<canvas t=c width=40 height=20 style="height:200px;max-height:max-content;display:block"></canvas>
            ,
            .browser = "c=0,0,40,20",
        },
        .{
            .what = "min-height: min-content",
            .page =
            \\<canvas t=c width=40 height=20 style="height:10px;min-height:min-content;display:block"></canvas>
            ,
            .browser = "c=0,0,40,20",
        },
        .{
            .what = "min-height: fit-content",
            .page =
            \\<canvas t=c width=40 height=20 style="height:10px;min-height:fit-content;display:block"></canvas>
            ,
            .browser = "c=0,0,40,20",
        },
        .{
            .what = "min-height, with a width",
            .page =
            \\<canvas t=c width=40 height=20 style="width:100px;height:10px;min-height:fit-content;display:block"></canvas>
            ,
            .browser = "c=0,0,100,50",
        },
        .{
            .what = "item of a row, max-height",
            .page =
            \\<div style="display:flex"><canvas t=c width=20 height=20 style="flex-basis:max-content;height:100px;max-height:fit-content"></canvas></div>
            ,
            .browser = "c=0,0,20,20",
        },
        .{
            .what = "item of a row, max-height, no basis",
            .page =
            \\<div style="display:flex"><canvas t=c width=20 height=20 style="height:100px;max-height:min-content"></canvas></div>
            ,
            .browser = "c=0,0,20,20",
        },
        .{
            .what = "min-width: fit-content, held by max-height",
            .page =
            \\<canvas t=c width=40 height=20 style="width:10px;min-width:fit-content;max-height:10px;display:block"></canvas>
            ,
            .browser = "c=0,0,20,10",
        },
        .{
            .what = "max-width: min-content, held by min-height",
            .page =
            \\<canvas t=c width=40 height=20 style="width:200px;max-width:min-content;min-height:30px;display:block"></canvas>
            ,
            .browser = "c=0,0,60,30",
        },
        .{
            .what = "max-width: min-content, with a height that max-height holds",
            .page =
            \\<canvas t=c width=40 height=20 style="width:100px;max-width:min-content;height:30px;max-height:10px;display:block"></canvas>
            ,
            .browser = "c=0,0,20,10",
        },
    });
}

test "a width that the contents hold holds the height that an aspect ratio makes of it, and the least height of an item too (CSS Flexbox 1 4.5)" {
    try test_page.expectBrowser(&.{
        .{
            .what = "item of a column at its start",
            .page =
            \\<div style="display:flex;flex-direction:column;align-items:flex-start"><div t=e style="aspect-ratio:2/1;width:100px;max-width:min-content"><div style="width:30px;height:100px"></div><div style="width:60px;height:10px"></div></div></div>
            ,
            .browser = "e=0,0,60,30",
        },
        .{
            .what = "item of a column that grows",
            .page =
            \\<div style="display:flex;flex-direction:column"><div t=e style="flex:1 0 auto;aspect-ratio:2/1;width:100px;max-width:min-content"><div style="width:30px;height:100px"></div><div style="width:60px;height:10px"></div></div></div>
            ,
            .browser = "e=0,0,60,30",
        },
        .{
            .what = "a column in a column",
            .page =
            \\<div style="display:flex;flex-direction:column"><div t=e style="flex:1 0 auto;aspect-ratio:2/1;width:100px;max-width:min-content;display:flex;flex-direction:column"><div style="width:30px;height:100px"></div><div style="width:60px;height:10px"></div></div></div>
            ,
            .browser = "e=0,0,60,30",
        },
        .{
            .what = "a column that wraps in a column",
            .page =
            \\<div style="display:flex;flex-direction:column"><div t=e style="flex:1 0 auto;aspect-ratio:2/1;width:100px;max-width:min-content;display:flex;flex-direction:column;flex-wrap:wrap"><div style="width:30px;height:100px"></div><div style="width:60px;height:10px"></div></div></div>
            ,
            .browser = "e=0,0,60,30",
        },
        .{
            .what = "words in a column that wraps",
            .page =
            \\<div style="display:flex;flex-direction:column"><div t=e3 style="flex:1 0 auto;box-sizing:border-box;aspect-ratio:2/1;display:flex;flex-direction:column;flex-wrap:wrap;align-items:baseline;align-content:flex-end;width:25%;max-width:min-content"><div t=e4 style="width:30px;min-height:100px;padding:0px"><div t=e5 style="width:25%">AAA BB C</div></div><div t=e6 style="flex:1 0 auto">AAAAAA BB AAAAA B</div></div></div>
            ,
            .browser = "e3=0,0,60,30 | e4=-30,0,30,100 | e5=-30,0,7.5,30 | e6=0,0,60,40",
        },
        .{
            .what = "a column that wraps, with boxes",
            .page =
            \\<div style="display:flex;flex-direction:column"><div t=e3 style="flex:1 0 auto;aspect-ratio:2/1;display:flex;flex-direction:column;flex-wrap:wrap;width:100px;max-width:min-content"><div t=e4 style="width:30px;height:100px"></div><div t=e6 style="width:60px;height:10px"></div></div></div>
            ,
            .browser = "e3=0,0,60,30 | e4=0,0,30,30 | e6=30,0,60,10",
        },
        .{
            .what = "the same with a length",
            .page =
            \\<div style="display:flex;flex-direction:column"><div t=e3 style="aspect-ratio:2/1;display:flex;flex-direction:column;flex-wrap:wrap;width:100px;max-width:60px"><div t=e4 style="width:30px;height:100px"></div><div t=e6 style="width:60px;height:10px"></div></div></div>
            ,
            .browser = "e3=0,0,60,30 | e4=0,0,30,30 | e6=30,0,60,10",
        },
        .{
            .what = "a column that wraps",
            .page =
            \\<div t=e style="aspect-ratio:2/1;width:100px;max-width:min-content;display:flex;flex-direction:column;flex-wrap:wrap"><div style="width:30px;height:100px"></div><div style="width:60px;height:10px"></div></div>
            ,
            .browser = "e=0,0,60,100",
        },
        .{
            .what = "a block",
            .page =
            \\<div t=e style="aspect-ratio:2/1;width:100px;max-width:min-content"><div style="width:30px;height:100px"></div><div style="width:60px;height:10px"></div></div>
            ,
            .browser = "e=0,0,60,110",
        },
        .{
            .what = "a block, min-height 0",
            .page =
            \\<div t=e style="aspect-ratio:2/1;width:100px;max-width:min-content;min-height:0"><div style="width:30px;height:100px"></div><div style="width:60px;height:10px"></div></div>
            ,
            .browser = "e=0,0,60,30",
        },
        .{
            .what = "a block, max-width: max-content",
            .page =
            \\<div t=e style="aspect-ratio:2/1;width:100px;max-width:max-content;min-height:0"><div style="width:30px;height:100px"></div><div style="width:60px;height:10px"></div></div>
            ,
            .browser = "e=0,0,60,30",
        },
        .{
            .what = "a block, min-width: min-content",
            .page =
            \\<div t=e style="aspect-ratio:2/1;width:10px;min-width:min-content;min-height:0"><div style="width:30px;height:100px"></div><div style="width:60px;height:10px"></div></div>
            ,
            .browser = "e=0,0,60,30",
        },
        .{
            .what = "a block with a height, min-width",
            .page =
            \\<div t=e style="aspect-ratio:2/1;height:10px;min-width:min-content;min-height:0"><div style="width:30px;height:100px"></div><div style="width:60px;height:10px"></div></div>
            ,
            .browser = "e=0,0,20,10",
        },
        .{
            .what = "a block with a height, max-width",
            .page =
            \\<div t=e style="aspect-ratio:2/1;height:100px;max-width:min-content;min-height:0"><div style="width:30px;height:100px"></div><div style="width:60px;height:10px"></div></div>
            ,
            .browser = "e=0,0,200,100",
        },
    });
}

test "a drawing whose ratio makes it higher or wider than a layout has is as high or as wide as that is, whichever of its limits the size comes from (GitHub #2340)" {
    // Crane's own longest length, 2^25 px. (Of a ratio that is 0 as a number of 32 bits nobody tells the layout: dom.layout_source `ratioOf`.)
    try test_page.expectBrowser(&.{
        .{
            .what = "by the style, a largest width",
            .page =
            \\<svg t=e style="display:block;aspect-ratio:0.000000000000000000000000000001;max-width:107px"></svg>
            ,
            .browser = "e=0,0,107,33554432",
        },
        .{
            .what = "by the viewBox, a largest width",
            .page =
            \\<svg t=e viewBox="0 0 1e-15 1e15" style="display:block;max-width:107px"></svg>
            ,
            .browser = "e=0,0,107,33554432",
        },
        .{
            .what = "by the viewBox, a largest height",
            .page =
            \\<svg t=e viewBox="0 0 1e15 1e-15" style="display:block;min-height:50px"></svg>
            ,
            .browser = "e=0,0,33554432,50",
        },
    });
}

test "what is as high as there is room for it has no height of a box farther out in quirks mode, as a percentage has (Quirks Mode 3.5, CSS Sizing 4 stretch, GitHub #2620)" {
    // (Firefox 162 has no `stretch` of a height, and the same boxes for its automatic one. Safari 27.3 was not asked.)
    for ([_]bool{ true, false }) |quirks| try test_page.expectBrowser(&.{
        .{
            .what = "as wide as its ratio makes it of a height that nothing around it has",
            .page =
            \\<div t=i style="width:327px;height:50px"><b t=b style="float:left"><i t=f style="display:block;float:right;height:stretch;aspect-ratio:2"></i></b></div>
            ,
            .quirks = quirks,
            .browser = "i=0,0,327,50 | b=0,0,0,0 | f=0,0,0,0",
        },
        .{
            .what = "as high",
            .page =
            \\<div t=i style="width:327px;height:50px"><div t=b><i t=f style="display:block;height:stretch;width:10px"></i></div></div>
            ,
            .quirks = quirks,
            .browser = "i=0,0,327,50 | b=0,0,327,0 | f=0,0,10,0",
        },
        .{
            .what = "a percentage",
            .page =
            \\<div t=i style="width:327px;height:50px"><div t=b><i t=f style="display:block;height:100%;width:10px"></i></div></div>
            ,
            .quirks = quirks,
            .browser = if (quirks) "i=0,0,327,50 | b=0,0,327,50 | f=0,0,10,50" else "i=0,0,327,50 | b=0,0,327,0 | f=0,0,10,0",
        },
    });
}
