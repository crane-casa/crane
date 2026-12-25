//! Boxes beside floats, held to a browser as flex_test.zig's are: where Chrome 160
//! and Firefox 162 both have them.

const test_page = @import("test_page.zig");

test "a box that is as wide as its contents has room for its floats and for what stands beside them (CSS 2 9.5, 10.3.5)" {
    try test_page.expectBrowser(&.{
        .{
            .what = "float and a flex container",
            .page =
            \\<div t=c style="float:left"><div t=f style="float:left">AAA BB C</div><div t=a style="display:flex">BBB CCC</div></div>
            ,
            .browser = "c=0,0,150,10 | f=0,0,80,10 | a=80,0,70,10",
        },
        .{
            .what = "float and a flex container that is narrow",
            .page =
            \\<div t=o style="width:20px"><div t=c style="float:left"><div t=f style="float:left">AAA BB C</div><div t=a style="display:flex">BBB CCC</div></div></div>
            ,
            .browser = "o=0,0,20,0 | c=0,0,30,30 | f=0,0,30,30 | a=30,0,0,20",
        },
        .{
            .what = "float and a block",
            .page =
            \\<div t=c style="float:left"><div t=f style="float:left">AAA BB C</div><div t=a>BBB CCC</div></div>
            ,
            .browser = "c=0,0,80,20 | f=0,0,80,10 | a=0,0,80,20",
        },
        .{
            .what = "float and a flow-root",
            .page =
            \\<div t=c style="float:left"><div t=f style="float:left">AAA BB C</div><div t=a style="overflow:hidden">BBB CCC</div></div>
            ,
            .browser = "c=0,0,150,10 | f=0,0,80,10 | a=80,0,70,10",
        },
        .{
            .what = "float right and a flow-root",
            .page =
            \\<div t=c style="float:left"><div t=f style="float:right">AAA BB C</div><div t=a style="overflow:hidden">BBB CCC</div></div>
            ,
            .browser = "c=0,0,150,10 | f=70,0,80,10 | a=0,0,70,10",
        },
        .{
            .what = "float left and right and a flow-root",
            .page =
            \\<div t=c style="float:left"><div t=f style="float:left">AAA</div><div t=g style="float:right">GG</div><div t=a style="overflow:hidden">BBB CCC</div></div>
            ,
            .browser = "c=0,0,120,10 | f=0,0,30,10 | g=100,0,20,10 | a=30,0,70,10",
        },
        .{
            .what = "two floats and blocks",
            .page =
            \\<div t=c style="float:left"><div t=f style="float:left">AAA</div><div t=g style="float:left">GG</div><div t=a>BBB</div></div>
            ,
            .browser = "c=0,0,50,20 | f=0,0,30,10 | g=30,0,20,10 | a=0,0,50,20",
        },
        .{
            .what = "float, block, float, block",
            .page =
            \\<div t=c style="float:left"><div t=f style="float:left">AAA</div><div t=a>BB</div><div t=g style="float:left">GGG</div><div t=b>BB</div></div>
            ,
            .browser = "c=0,0,30,40 | f=0,0,30,10 | a=0,0,30,20 | g=0,20,30,10 | b=0,20,30,20",
        },
        .{
            .what = "float, a flow-root that clears",
            .page =
            \\<div t=c style="float:left"><div t=f style="float:left">AAA BB C</div><div t=a style="overflow:hidden;clear:both">BBB CCC</div></div>
            ,
            .browser = "c=0,0,80,20 | f=0,0,80,10 | a=0,10,80,10",
        },
    });
}

test "a box with a formatting context of its own, a table or a picture stands between the floats where it fits, and below them where it does not (CSS 2 9.5)" {
    try test_page.expectBrowser(&.{
        .{
            .what = "bfc, a width that fits",
            .page =
            \\<div t=f style="float:left;width:100px;height:30px"></div><div t=a style="overflow:hidden;width:200px;height:20px"></div>
            ,
            .browser = "f=0,0,100,30 | a=100,0,200,20",
        },
        .{
            .what = "bfc, a width that does not fit",
            .page =
            \\<div t=f style="float:left;width:100px;height:30px"></div><div t=a style="overflow:hidden;width:350px;height:20px"></div>
            ,
            .browser = "f=0,0,100,30 | a=0,30,350,20",
        },
        .{
            .what = "bfc, a width that does not fit between two",
            .page =
            \\<div t=f style="float:left;width:100px;height:30px"></div><div t=g style="float:right;width:100px;height:50px"></div><div t=a style="overflow:hidden;width:250px;height:20px"></div>
            ,
            .browser = "f=0,0,100,30 | g=300,0,100,50 | a=0,30,250,20",
        },
        .{
            .what = "bfc, a width that fits beside neither",
            .page =
            \\<div t=f style="float:left;width:100px;height:30px"></div><div t=g style="float:right;width:100px;height:50px"></div><div t=a style="overflow:hidden;width:350px;height:20px"></div>
            ,
            .browser = "f=0,0,100,30 | g=300,0,100,50 | a=0,50,350,20",
        },
        .{
            .what = "bfc, auto",
            .page =
            \\<div t=f style="float:left;width:100px;height:30px"></div><div t=g style="float:right;width:100px;height:50px"></div><div t=a style="overflow:hidden;height:20px"></div>
            ,
            .browser = "f=0,0,100,30 | g=300,0,100,50 | a=100,0,200,20",
        },
        .{
            .what = "bfc, auto, a word that does not fit",
            .page =
            \\<div t=f style="float:left;width:100px;height:30px"></div><div t=a style="overflow:hidden">AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA</div>
            ,
            .browser = "f=0,0,100,30 | a=100,0,300,10",
        },
        .{
            .what = "bfc, auto, min-width that does not fit",
            .page =
            \\<div t=f style="float:left;width:100px;height:30px"></div><div t=g style="float:right;width:100px;height:50px"></div><div t=a style="overflow:hidden;min-width:250px;height:20px"></div>
            ,
            .browser = "f=0,0,100,30 | g=300,0,100,50 | a=0,30,300,20",
        },
        .{
            .what = "bfc, percent width",
            .page =
            \\<div t=f style="float:left;width:100px;height:30px"></div><div t=a style="overflow:hidden;width:50%;height:20px"></div>
            ,
            .browser = "f=0,0,100,30 | a=100,0,200,20",
        },
        .{
            .what = "bfc, percent width that does not fit",
            .page =
            \\<div t=f style="float:left;width:100px;height:30px"></div><div t=a style="overflow:hidden;width:80%;height:20px"></div>
            ,
            .browser = "f=0,0,100,30 | a=0,30,320,20",
        },
        .{
            .what = "bfc, margins under the float",
            .page =
            \\<div t=f style="float:left;width:100px;height:30px"></div><div t=a style="overflow:hidden;margin:0 20px;height:20px"></div>
            ,
            .browser = "f=0,0,100,30 | a=100,0,280,20",
        },
        .{
            .what = "bfc, a margin past the float",
            .page =
            \\<div t=f style="float:left;width:100px;height:30px"></div><div t=a style="overflow:hidden;margin:0 20px 0 120px;height:20px"></div>
            ,
            .browser = "f=0,0,100,30 | a=120,0,260,20",
        },
        .{
            .what = "bfc, right margin under the right float",
            .page =
            \\<div t=g style="float:right;width:100px;height:50px"></div><div t=a style="overflow:hidden;margin:0 20px;height:20px"></div>
            ,
            .browser = "g=300,0,100,50 | a=20,0,280,20",
        },
        .{
            .what = "bfc, a width and margins",
            .page =
            \\<div t=f style="float:left;width:100px;height:30px"></div><div t=a style="overflow:hidden;margin:0 20px;width:200px;height:20px"></div>
            ,
            .browser = "f=0,0,100,30 | a=100,0,200,20",
        },
        .{
            .what = "bfc, a width that fits but for its margin",
            .page =
            \\<div t=f style="float:left;width:100px;height:30px"></div><div t=a style="overflow:hidden;margin:0 20px;width:290px;height:20px"></div>
            ,
            .browser = "f=0,0,100,30 | a=100,0,290,20",
        },
        .{
            .what = "bfc, centred by margins",
            .page =
            \\<div t=f style="float:left;width:100px;height:30px"></div><div t=a style="overflow:hidden;margin:0 auto;width:100px;height:20px"></div>
            ,
            .browser = "f=0,0,100,30 | a=200,0,100,20",
        },
        .{
            .what = "bfc, a padding that does not fit",
            .page =
            \\<div t=f style="float:left;width:100px;height:30px"></div><div t=g style="float:right;width:100px;height:50px"></div><div t=a style="overflow:hidden;padding:0 110px;height:20px"></div>
            ,
            .browser = "f=0,0,100,30 | g=300,0,100,50 | a=0,30,300,20",
        },
        .{
            .what = "bfc, percent padding",
            .page =
            \\<div t=f style="float:left;width:100px;height:30px"></div><div t=a style="overflow:hidden;padding:0 10%;height:20px"></div>
            ,
            .browser = "f=0,0,100,30 | a=100,0,300,20",
        },
        .{
            .what = "bfc, a margin above, does not fit",
            .page =
            \\<div t=f style="float:left;width:100px;height:30px"></div><div t=a style="overflow:hidden;margin-top:10px;width:350px;height:20px"></div><div t=b style="height:5px"></div>
            ,
            .browser = "f=0,0,100,30 | a=0,30,350,20 | b=0,50,400,5",
        },
        .{
            .what = "bfc, after a block, does not fit",
            .page =
            \\<div t=f style="float:left;width:100px;height:30px"></div><div t=x style="height:10px;margin-bottom:5px"></div><div t=a style="overflow:hidden;margin-top:10px;width:350px;height:20px"></div><div t=b style="height:5px"></div>
            ,
            .browser = "f=0,0,100,30 | x=0,0,400,10 | a=0,30,350,20 | b=0,50,400,5",
        },
        .{
            .what = "bfc, table that does not fit",
            .page =
            \\<div t=f style="float:left;width:100px;height:30px"></div><div t=g style="float:right;width:100px;height:50px"></div><div t=a style="display:table"><div style="width:250px;height:20px"></div></div>
            ,
            .browser = "f=0,0,100,30 | g=300,0,100,50 | a=0,30,250,20",
        },
        .{
            .what = "bfc, table that fits",
            .page =
            \\<div t=f style="float:left;width:100px;height:30px"></div><div t=g style="float:right;width:100px;height:50px"></div><div t=a style="display:table"><div style="width:150px;height:20px"></div></div>
            ,
            .browser = "f=0,0,100,30 | g=300,0,100,50 | a=100,0,150,20",
        },
        .{
            .what = "bfc, table with words",
            .page =
            \\<div t=f style="float:left;width:100px;height:30px"></div><div t=g style="float:right;width:100px;height:50px"></div><div t=a style="display:table">AAAAAAAAAA BBBBBBBBBB CCCCCCCCCC</div>
            ,
            .browser = "f=0,0,100,30 | g=300,0,100,50 | a=100,0,200,30",
        },
        .{
            .what = "bfc, flex container with items that do not fit",
            .page =
            \\<div t=f style="float:left;width:100px;height:30px"></div><div t=g style="float:right;width:100px;height:50px"></div><div t=a style="display:flex"><div t=x style="flex:none;width:250px;height:20px"></div></div>
            ,
            .browser = "f=0,0,100,30 | g=300,0,100,50 | a=100,0,200,20 | x=100,0,250,20",
        },
        .{
            .what = "bfc, rtl, auto",
            .page =
            \\<div t=f style="float:left;width:100px;height:30px"></div><div t=a style="overflow:hidden;height:20px"></div>
            ,
            .in = "direction:rtl",
            .browser = "f=0,0,100,30 | a=100,0,300,20",
        },
        .{
            .what = "bfc, rtl, width",
            .page =
            \\<div t=f style="float:left;width:100px;height:30px"></div><div t=a style="overflow:hidden;height:20px;width:200px"></div>
            ,
            .in = "direction:rtl",
            .browser = "f=0,0,100,30 | a=200,0,200,20",
        },
        .{
            .what = "bfc, rtl, width that does not fit",
            .page =
            \\<div t=f style="float:left;width:100px;height:30px"></div><div t=a style="overflow:hidden;height:20px;width:350px"></div>
            ,
            .in = "direction:rtl",
            .browser = "f=0,0,100,30 | a=50,30,350,20",
        },
        .{
            .what = "bfc, width max-content that does not fit",
            .page =
            \\<div t=f style="float:left;width:100px;height:30px"></div><div t=a style="overflow:hidden;width:max-content">AAAAAAAAAA BBBBBBBBBB CCCCCCCCCC</div>
            ,
            .browser = "f=0,0,100,30 | a=0,30,320,10",
        },
        .{
            .what = "replaced, a picture that does not fit",
            .page =
            \\<div t=f style="float:left;width:100px;height:30px"></div><canvas t=a width=350 height=20 style="display:block"></canvas>
            ,
            .browser = "f=0,0,100,30 | a=0,30,350,20",
        },
        .{
            .what = "replaced, a picture that fits",
            .page =
            \\<div t=f style="float:left;width:100px;height:30px"></div><canvas t=a width=250 height=20 style="display:block"></canvas>
            ,
            .browser = "f=0,0,100,30 | a=100,0,250,20",
        },
        .{
            .what = "bfc, max-width that lets it fit",
            .page =
            \\<div t=f style="float:left;width:100px;height:30px"></div><div t=a style="overflow:hidden;width:350px;max-width:200px;height:20px"></div>
            ,
            .browser = "f=0,0,100,30 | a=100,0,200,20",
        },
        .{
            .what = "bfc, taller than the float, auto",
            .page =
            \\<div t=f style="float:left;width:100px;height:30px"></div><div t=a style="overflow:hidden;height:60px"></div>
            ,
            .browser = "f=0,0,100,30 | a=100,0,300,60",
        },
        .{
            .what = "bfc, in a box beside the float",
            .page =
            \\<div t=f style="float:left;width:100px;height:30px"></div><div t=o style="padding-left:20px"><div t=a style="overflow:hidden;width:290px;height:20px"></div></div>
            ,
            .browser = "f=0,0,100,30 | o=0,0,400,20 | a=100,0,290,20",
        },
        .{
            // Chrome 160: in Firefox it is below the float.
            .what = "bfc, width fit-content",
            .page =
            \\<div t=f style="float:left;width:100px;height:30px"></div><div t=a style="overflow:hidden;width:fit-content">AAAAAAAAAA BBBBBBBBBB CCCCCCCCCC DDDDDDDDDD</div>
            ,
            .browser = "f=0,0,100,30 | a=100,0,300,20",
        },
    });
}
