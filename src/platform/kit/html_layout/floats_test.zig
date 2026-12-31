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

test "a float before a box with a border or a padding above its contents stands where that box begins, whatever is in it (CSS 2 8.3.1, 9.5)" {
    // (Safari 27.3 says the same. A random page found it: the lines of a padded box beside a picture that floats were moved aside where the
    // picture had ended, by as much as its padding.)
    try test_page.expectBrowser(&.{
        .{
            .what = "an empty block in the next one, which has padding above it",
            .page =
            \\<div t=c style="display:flow-root"><div t=o><div t=f style="float:left;width:20px;height:20px"></div><div t=a style="padding-top:10px"><div t=e></div></div></div></div>
            ,
            .browser = "c=0,0,400,20 | o=0,0,400,10 | f=0,0,20,20 | a=0,0,400,10 | e=0,10,400,0",
        },
        .{
            .what = "or a border",
            .page =
            \\<div t=c style="display:flow-root"><div t=o><div t=f style="float:left;width:20px;height:20px"></div><div t=a style="border-top:10px solid"><div t=e></div></div></div></div>
            ,
            .browser = "c=0,0,400,20 | o=0,0,400,10 | f=0,0,20,20 | a=0,0,400,10 | e=0,10,400,0",
        },
        .{
            .what = "two of them, one in the other",
            .page =
            \\<div t=c style="display:flow-root"><div t=o><div t=f style="float:left;width:20px;height:20px"></div><div t=a style="padding-top:4px"><div t=b style="padding-top:6px"><div t=e></div></div></div></div></div>
            ,
            .browser = "c=0,0,400,20 | o=0,0,400,10 | f=0,0,20,20 | a=0,0,400,10 | b=0,4,400,6 | e=0,10,400,0",
        },
        .{
            .what = "a line below the float is not beside it",
            .page =
            \\<div t=c style="width:50px"><div t=o><div t=f style="float:left;width:20px;height:20px"></div><div t=a style="padding-top:10px"><div></div></div></div><div t=p><span t=x>AAA</span> <span t=y>AAA</span></div></div>
            ,
            .browser = "c=0,0,50,30 | o=0,0,50,10 | f=0,0,20,20 | a=0,0,50,10 | p=0,10,50,20 | x=20,10,30,10 | y=0,20,30,10",
        },
        .{
            .what = "margins above the two are one, and the float is below them",
            .page =
            \\<div t=c style="display:flow-root"><div t=o style="margin-top:7px"><div t=f style="float:left;width:20px;height:20px"></div><div t=a style="margin-top:12px;padding-top:10px"><div t=e></div></div></div></div>
            ,
            .browser = "c=0,0,400,32 | o=0,12,400,10 | f=0,12,20,20 | a=0,12,400,10 | e=0,22,400,0",
        },
        .{
            .what = "a margin in the padded one moves nothing above it",
            .page =
            \\<div t=c style="display:flow-root"><div t=o><div t=f style="float:left;width:20px;height:30px"></div><div t=a style="padding-top:10px"><div t=e style="margin-top:5px;height:3px"></div></div></div></div>
            ,
            .browser = "c=0,0,400,30 | o=0,0,400,18 | f=0,0,20,30 | a=0,0,400,18 | e=0,15,400,3",
        },
        .{
            .what = "a float in the padded one begins below the padding, beside the first",
            .page =
            \\<div t=c style="display:flow-root"><div t=o><div t=f style="float:left;width:20px;height:20px"></div><div t=a style="padding-top:10px"><div t=e></div><div t=g style="float:left;width:20px;height:20px"></div></div></div></div>
            ,
            .browser = "c=0,0,400,30 | o=0,0,400,10 | f=0,0,20,20 | a=0,0,400,10 | e=0,10,400,0 | g=20,10,20,20",
        },
        .{
            .what = "one that clears stands below the float",
            .page =
            \\<div t=c style="display:flow-root"><div t=o><div t=f style="float:left;width:20px;height:20px"></div><div t=a style="padding-top:10px"><div t=e></div></div></div><div t=k style="clear:left;height:5px"></div></div>
            ,
            .browser = "c=0,0,400,25 | o=0,0,400,10 | f=0,0,20,20 | a=0,0,400,10 | e=0,10,400,0 | k=0,20,400,5",
        },
        .{
            .what = "without the padding its margin moves the float",
            .page =
            \\<div t=c style="display:flow-root"><div t=o><div t=f style="float:left;width:20px;height:20px"></div><div t=a><div t=e style="margin-top:9px;height:3px"></div></div></div></div>
            ,
            .browser = "c=0,0,400,29 | o=0,9,400,3 | f=0,9,20,20 | a=0,9,400,3 | e=0,9,400,3",
        },
        .{
            .what = "a paragraph in the padded box has two lines beside the float, and the others below it",
            .page =
            \\<div t=o style="width:60px"><div><div t=f style="float:left;width:20px;height:30px"></div><div style="padding-top:10px"><div><span t=a>AAA</span> <span t=b>AAA</span> <span t=c>AAA</span> <span t=d>AAA</span></div></div></div></div>
            ,
            .browser = "o=0,0,60,50 | f=0,0,20,30 | a=20,10,30,10 | b=20,20,30,10 | c=0,30,30,10 | d=0,40,30,10",
        },
        .{
            .what = "and so with a margin of its own",
            .page =
            \\<div t=o style="width:60px"><div><div t=f style="float:left;width:20px;height:30px"></div><div style="padding-top:10px"><div style="margin-top:5px"><span t=a>AAA</span> <span t=b>AAA</span> <span t=c>AAA</span> <span t=d>AAA</span></div></div></div></div>
            ,
            .browser = "o=0,0,60,55 | f=0,0,20,30 | a=20,15,30,10 | b=20,25,30,10 | c=0,35,30,10 | d=0,45,30,10",
        },
        .{
            .what = "a word before a block in the padded one",
            .page =
            \\<div t=o style="width:60px"><div><div t=f style="float:left;width:20px;height:30px"></div><div style="padding-top:10px"><span t=a>AAA</span><div><span t=b>AAA</span> <span t=c>AAA</span></div></div></div></div>
            ,
            .browser = "o=0,0,60,40 | f=0,0,20,30 | a=20,10,30,10 | b=20,20,30,10 | c=0,30,30,10",
        },
        .{
            .what = "a block in an inline box in the padded one",
            .page =
            \\<div t=o style="width:60px"><div><div t=f style="float:left;width:20px;height:30px"></div><div style="padding-top:10px"><span><div><span t=a>AAA</span> <span t=b>AAA</span> <span t=c>AAA</span></div></span></div></div></div>
            ,
            .browser = "o=0,0,60,40 | f=0,0,20,30 | a=20,10,30,10 | b=20,20,30,10 | c=0,30,30,10",
        },
        .{
            .what = "a float at each side",
            .page =
            \\<div t=c style="display:flow-root"><div t=o><div t=f style="float:left;width:20px;height:20px"></div><div t=g style="float:right;width:30px;height:12px"></div><div t=a style="padding-top:10px"><div t=e></div></div></div></div>
            ,
            .browser = "c=0,0,400,20 | o=0,0,400,10 | f=0,0,20,20 | g=370,0,30,12 | a=0,0,400,10 | e=0,10,400,0",
        },
        .{
            .what = "the float is in a block with nothing else",
            .page =
            \\<div t=c style="display:flow-root"><div t=o><div t=n><div t=f style="float:left;width:20px;height:20px"></div></div><div t=a style="padding-top:10px"><div t=e style="margin-top:4px"></div></div></div></div>
            ,
            .browser = "c=0,0,400,20 | o=0,0,400,10 | n=0,0,400,0 | f=0,0,20,20 | a=0,0,400,10 | e=0,14,400,0",
        },
        .{
            .what = "a block with nothing but a margin between the two",
            .page =
            \\<div t=c style="display:flow-root"><div t=o><div t=f style="float:left;width:20px;height:20px"></div><div t=m style="margin-top:6px"></div><div t=a style="padding-top:10px"><div t=e></div></div></div></div>
            ,
            .browser = "c=0,0,400,26 | o=0,6,400,10 | f=0,6,20,20 | m=0,6,400,0 | a=0,6,400,10 | e=0,16,400,0",
        },
        .{
            .what = "the padded one is in a block with a margin of its own",
            .page =
            \\<div t=c style="display:flow-root"><div t=o><div t=f style="float:left;width:20px;height:20px"></div><div t=n style="margin-top:3px"><div t=a style="margin-top:8px;padding-top:10px"><div t=e style="margin-top:4px;height:1px"></div></div></div></div></div>
            ,
            .browser = "c=0,0,400,28 | o=0,8,400,15 | f=0,8,20,20 | n=0,8,400,15 | a=0,8,400,15 | e=0,22,400,1",
        },
        .{
            .what = "a margin that is less than nothing",
            .page =
            \\<div t=c style="display:flow-root"><div t=o style="margin-top:9px"><div t=f style="float:left;width:20px;height:20px"></div><div t=a style="margin-top:-4px;padding-top:10px"><div t=e></div></div></div></div>
            ,
            .browser = "c=0,0,400,25 | o=0,5,400,10 | f=0,5,20,20 | a=0,5,400,10 | e=0,15,400,0",
        },
        .{
            .what = "the padded one clears, and stands below the float",
            .page =
            \\<div t=c style="display:flow-root"><div t=o><div t=f style="float:left;width:20px;height:20px"></div><div t=a style="clear:left;padding-top:10px"><div t=e></div></div></div></div>
            ,
            .browser = "c=0,0,400,30 | o=0,0,400,30 | f=0,0,20,20 | a=0,20,400,10 | e=0,30,400,0",
        },
        .{
            .what = "it clears the other side, where there is none",
            .page =
            \\<div t=c style="display:flow-root"><div t=o><div t=f style="float:left;width:20px;height:20px"></div><div t=a style="clear:right;padding-top:10px"><div t=e></div></div></div></div>
            ,
            .browser = "c=0,0,400,20 | o=0,0,400,10 | f=0,0,20,20 | a=0,0,400,10 | e=0,10,400,0",
        },
        .{
            .what = "one that clears is in the padded one",
            .page =
            \\<div t=c style="display:flow-root"><div t=o><div t=f style="float:left;width:20px;height:20px"></div><div t=a style="padding-top:10px"><div t=e style="clear:left;height:3px"></div></div></div></div>
            ,
            .browser = "c=0,0,400,23 | o=0,0,400,23 | f=0,0,20,20 | a=0,0,400,23 | e=0,20,400,3",
        },
        .{
            .what = "what makes a context of its own is in the padded one, and stands beside the float",
            .page =
            \\<div t=c style="display:flow-root"><div t=o><div t=f style="float:left;width:20px;height:25px"></div><div t=a style="padding-top:10px"><div t=e style="overflow:hidden;height:5px"></div><div t=g style="overflow:hidden;height:15px"></div><div t=k style="overflow:hidden;height:5px"></div></div></div></div>
            ,
            .browser = "c=0,0,400,35 | o=0,0,400,35 | f=0,0,20,25 | a=0,0,400,35 | e=20,10,380,5 | g=20,15,380,15 | k=0,30,400,5",
        },
    });
}

test "a float whose margin box has no height takes nothing from the line that it comes in, whose word stays where it is (CSS 2 9.5)" {
    // (Asked of Safari 27.3 too, as in the random pages: tools/random_pages.zig.)
    try test_page.expectBrowser(&.{
        .{
            .what = "in a word that fills the line",
            .page =
            \\<div t=o style="width:100px">AAA BBBB<div t=f style="float:left;width:5px"></div>BB</div>
            ,
            .browser = "o=0,0,100,10 | f=0,0,5,0",
        },
        .{
            .what = "none by the margin above it",
            .page =
            \\<div t=o style="width:100px">AAA BBBB<div t=f style="float:left;width:5px;height:10px;margin:-10px 0 0"></div>BB</div>
            ,
            .browser = "o=0,0,100,10 | f=0,-10,5,10",
        },
        .{
            .what = "none by the margin below it",
            .page =
            \\<div t=o style="width:100px">AAA BBBB<div t=f style="float:left;width:5px;height:10px;margin:0 0 -10px"></div>BB</div>
            ,
            .browser = "o=0,0,100,10 | f=0,0,5,10",
        },
        .{
            .what = "at the right",
            .page =
            \\<div t=o style="width:100px">AAA BBBB<div t=f style="float:right;width:5px"></div>BB</div>
            ,
            .browser = "o=0,0,100,10 | f=95,0,5,0",
        },
        .{
            .what = "two",
            .page =
            \\<div t=o style="width:100px">AAA BBB<div t=f style="float:left;width:5px"></div>B<div t=g style="float:left;width:5px"></div>BB</div>
            ,
            .browser = "o=0,0,100,10 | f=0,0,5,0 | g=0,0,5,0",
        },
    });
}

test "a box with a formatting context of its own stands beside each float that it reaches down to, and not beside those at its top alone (CSS 2 9.5; GitHub #1819)" {
    // (Safari 27.3 says the same but where that is said. A sidebar of two floats beside a main column is made so.)
    try test_page.expectBrowser(&.{
        .{
            .what = "it reaches the lower one, which is wider",
            .page =
            \\<div t=c style="display:flow-root"><div t=f style="float:left;width:100px;height:20px"></div><div t=g style="float:left;clear:left;width:200px;height:50px"></div><div t=b style="overflow:hidden;height:40px"></div></div>
            ,
            .browser = "c=0,0,400,70 | f=0,0,100,20 | g=0,20,200,50 | b=200,0,200,40",
        },
        .{
            .what = "it ends where the lower one begins",
            .page =
            \\<div t=c style="display:flow-root"><div t=f style="float:left;width:100px;height:20px"></div><div t=g style="float:left;clear:left;width:200px;height:50px"></div><div t=b style="overflow:hidden;height:20px"></div></div>
            ,
            .browser = "c=0,0,400,70 | f=0,0,100,20 | g=0,20,200,50 | b=100,0,300,20",
        },
        .{
            .what = "it is one px higher than that",
            .page =
            \\<div t=c style="display:flow-root"><div t=f style="float:left;width:100px;height:20px"></div><div t=g style="float:left;clear:left;width:200px;height:50px"></div><div t=b style="overflow:hidden;height:21px"></div></div>
            ,
            .browser = "c=0,0,400,70 | f=0,0,100,20 | g=0,20,200,50 | b=200,0,200,21",
        },
        .{
            .what = "the lower one is narrower",
            .page =
            \\<div t=c style="display:flow-root"><div t=f style="float:left;width:200px;height:20px"></div><div t=g style="float:left;clear:left;width:100px;height:50px"></div><div t=b style="overflow:hidden;height:40px"></div></div>
            ,
            .browser = "c=0,0,400,70 | f=0,0,200,20 | g=0,20,100,50 | b=200,0,200,40",
        },
        .{
            .what = "its text makes it so high",
            .page =
            \\<div t=c style="display:flow-root"><div t=f style="float:left;width:100px;height:20px"></div><div t=g style="float:left;clear:left;width:200px;height:50px"></div><div t=b style="overflow:hidden;"><span>AAAA</span> <span>AAAA</span> <span>AAAA</span> <span>AAAA</span> <span>AAAA</span> <span>AAAA</span> <span>AAAA</span> <span>AAAA</span> <span>AAAA</span> <span>AAAA</span> <span>AAAA</span> <span>AAAA</span></div></div>
            ,
            .browser = "c=0,0,400,70 | f=0,0,100,20 | g=0,20,200,50 | b=100,0,300,20",
        },
        .{
            .what = "its text has room above the lower one, and none beside that",
            .page =
            \\<div t=c style="display:flow-root"><div t=f style="float:left;width:100px;height:30px"></div><div t=g style="float:left;clear:left;width:200px;height:50px"></div><div t=b style="overflow:hidden;">AAAA AAAA AAAA AAAA AAAA AAAA AAAA AAAA AAAA AAAA AAAA AAAA AAAA AAAA AAAA AAAA AAAA AAAA</div></div>
            ,
            .browser = "c=0,0,400,80 | f=0,0,100,30 | g=0,30,200,50 | b=100,0,300,30",
        },
        .{
            .what = "a width that has no room beside the lower one",
            .page =
            \\<div t=c style="display:flow-root"><div t=f style="float:left;width:100px;height:20px"></div><div t=g style="float:left;clear:left;width:300px;height:50px"></div><div t=b style="overflow:hidden;height:40px;width:200px"></div></div>
            ,
            .browser = "c=0,0,400,110 | f=0,0,100,20 | g=0,20,300,50 | b=0,70,200,40",
        },
        .{
            .what = "it is below them then, and beside a third one there",
            .page =
            \\<div t=c style="display:flow-root"><div t=f style="float:left;width:100px;height:20px"></div><div t=g style="float:left;clear:left;width:300px;height:50px"></div><div t=h style="float:left;clear:left;width:60px;height:50px"></div><div t=b style="overflow:hidden;height:40px;width:200px"></div></div>
            ,
            .browser = "c=0,0,400,120 | f=0,0,100,20 | g=0,20,300,50 | h=0,70,60,50 | b=60,70,200,40",
        },
        .{
            .what = "and that one has a wider one below it",
            .page =
            \\<div t=c style="display:flow-root"><div t=f style="float:left;width:100px;height:20px"></div><div t=g style="float:left;clear:left;width:300px;height:50px"></div><div t=h style="float:left;clear:left;width:60px;height:10px"></div><div t=k style="float:left;clear:left;width:250px;height:50px"></div><div t=b style="overflow:hidden;height:40px;width:200px"></div></div>
            ,
            .browser = "c=0,0,400,170 | f=0,0,100,20 | g=0,20,300,50 | h=0,70,60,10 | k=0,80,250,50 | b=0,130,200,40",
        },
        .{
            .what = "at the right side",
            .page =
            \\<div t=c style="display:flow-root"><div t=f style="float:right;width:100px;height:20px"></div><div t=g style="float:right;clear:right;width:200px;height:50px"></div><div t=b style="overflow:hidden;height:40px"></div></div>
            ,
            .browser = "c=0,0,400,70 | f=300,0,100,20 | g=200,20,200,50 | b=0,0,200,40",
        },
        // (Safari: 100,0,0,80.)
        .{
            .what = "one at each side, the right one begins lower",
            .page =
            \\<div t=c style="display:flow-root"><div t=f style="float:left;width:100px;height:60px"></div><div t=e style="float:left;clear:left;width:10px;height:0px"></div><div t=g style="float:right;width:350px;height:30px"></div><div t=b style="overflow:hidden;height:80px"></div></div>
            ,
            .browser = "c=0,0,400,140 | f=0,0,100,60 | e=0,60,10,0 | g=50,60,350,30 | b=0,60,50,80",
        },
        .{
            .what = "three steps",
            .page =
            \\<div t=c style="display:flow-root"><div t=f style="float:left;width:50px;height:20px"></div><div t=g style="float:left;clear:left;width:100px;height:20px"></div><div t=h style="float:left;clear:left;width:150px;height:50px"></div><div t=b style="overflow:hidden;height:70px"></div></div>
            ,
            .browser = "c=0,0,400,90 | f=0,0,50,20 | g=0,20,100,20 | h=0,40,150,50 | b=150,0,250,70",
        },
        .{
            .what = "margins of its own",
            .page =
            \\<div t=c style="display:flow-root"><div t=f style="float:left;width:100px;height:20px"></div><div t=g style="float:left;clear:left;width:200px;height:50px"></div><div t=b style="overflow:hidden;height:40px;margin:5px 7px"></div></div>
            ,
            .browser = "c=0,0,400,70 | f=0,0,100,20 | g=0,20,200,50 | b=200,5,193,40",
        },
        .{
            .what = "a margin that lies under the floats",
            .page =
            \\<div t=c style="display:flow-root"><div t=f style="float:left;width:100px;height:20px"></div><div t=g style="float:left;clear:left;width:200px;height:50px"></div><div t=b style="overflow:hidden;height:40px;margin-left:150px"></div></div>
            ,
            .browser = "c=0,0,400,70 | f=0,0,100,20 | g=0,20,200,50 | b=200,0,200,40",
        },
        .{
            .what = "a margin above it, in the first block of a page",
            .page =
            \\<div t=c style="display:flow-root"><div t=o><div t=f style="float:left;width:100px;height:20px"></div><div t=g style="float:left;clear:left;width:200px;height:50px"></div><div t=b style="overflow:hidden;height:20px;margin-top:12px"></div></div></div>
            ,
            .browser = "c=0,0,400,82 | o=0,12,400,20 | f=0,12,100,20 | g=0,32,200,50 | b=100,12,300,20",
        },
        .{
            .what = "in the middle of its room",
            .page =
            \\<div t=c style="display:flow-root"><div t=f style="float:left;width:100px;height:20px"></div><div t=g style="float:left;clear:left;width:200px;height:50px"></div><div t=b style="overflow:hidden;height:40px;width:50px;margin:0 auto"></div></div>
            ,
            .browser = "c=0,0,400,70 | f=0,0,100,20 | g=0,20,200,50 | b=275,0,50,40",
        },
        .{
            .what = "a flex container",
            .page =
            \\<div t=c style="display:flow-root"><div t=f style="float:left;width:100px;height:20px"></div><div t=g style="float:left;clear:left;width:200px;height:50px"></div><div t=b style="display:flex;height:40px"></div></div>
            ,
            .browser = "c=0,0,400,70 | f=0,0,100,20 | g=0,20,200,50 | b=200,0,200,40",
        },
        .{
            .what = "a grid, as high as what is in it",
            .page =
            \\<div t=c style="display:flow-root"><div t=f style="float:left;width:100px;height:20px"></div><div t=g style="float:left;clear:left;width:200px;height:50px"></div><div t=b style="display:grid"><div t=i style="height:40px"></div></div></div>
            ,
            .browser = "c=0,0,400,70 | f=0,0,100,20 | g=0,20,200,50 | b=200,0,200,40 | i=200,0,200,40",
        },
        .{
            .what = "a table",
            .page =
            \\<div t=c style="display:flow-root"><div t=f style="float:left;width:100px;height:20px"></div><div t=g style="float:left;clear:left;width:200px;height:50px"></div><div t=b style="display:table;width:150px"><div style="display:table-row"><div style="display:table-cell;height:40px"></div></div></div></div>
            ,
            .browser = "c=0,0,400,70 | f=0,0,100,20 | g=0,20,200,50 | b=200,0,150,40",
        },
        .{
            .what = "a table that has no room beside the lower one",
            .page =
            \\<div t=c style="display:flow-root"><div t=f style="float:left;width:100px;height:20px"></div><div t=g style="float:left;clear:left;width:200px;height:50px"></div><div t=b style="display:table;width:250px"><div style="display:table-row"><div style="display:table-cell;height:40px"></div></div></div></div>
            ,
            .browser = "c=0,0,400,110 | f=0,0,100,20 | g=0,20,200,50 | b=0,70,250,40",
        },
        // (Safari: 100,0,200,100.)
        .{
            .what = "a box with a ratio is lower where it is narrower",
            .page =
            \\<div t=c style="display:flow-root"><div t=f style="float:left;width:100px;height:140px"></div><div t=g style="float:left;clear:left;width:200px;height:50px"></div><div t=b style="overflow:hidden;aspect-ratio:2"></div></div>
            ,
            .browser = "c=0,0,400,190 | f=0,0,100,140 | g=0,140,200,50 | b=200,0,200,100",
        },
        .{
            .what = "what is behind it goes on below it",
            .page =
            \\<div t=c style="display:flow-root"><div t=f style="float:left;width:100px;height:20px"></div><div t=g style="float:left;clear:left;width:200px;height:50px"></div><div t=b style="overflow:hidden;height:40px"></div><div t=p style="height:5px"></div></div>
            ,
            .browser = "c=0,0,400,70 | f=0,0,100,20 | g=0,20,200,50 | b=200,0,200,40 | p=0,40,400,5",
        },
        .{
            .what = "another one below it is beside the lower one",
            .page =
            \\<div t=c style="display:flow-root"><div t=f style="float:left;width:100px;height:20px"></div><div t=g style="float:left;clear:left;width:200px;height:50px"></div><div t=b style="overflow:hidden;height:10px"></div><div t=d style="overflow:hidden;height:30px"></div></div>
            ,
            .browser = "c=0,0,400,70 | f=0,0,100,20 | g=0,20,200,50 | b=100,0,300,10 | d=200,10,200,30",
        },
        .{
            .what = "from right to left",
            .page =
            \\<div t=c style="display:flow-root;direction:rtl"><div t=f style="float:right;width:100px;height:20px"></div><div t=g style="float:right;clear:right;width:200px;height:50px"></div><div t=b style="overflow:hidden;height:40px;width:50px"></div></div>
            ,
            .browser = "c=0,0,400,70 | f=300,0,100,20 | g=200,20,200,50 | b=150,0,50,40",
        },
        .{
            .what = "the first one has no height, and a margin",
            .page =
            \\<div t=c style="display:flow-root"><div t=f style="float:left;width:100px;height:0px;margin-bottom:10px"></div><div t=g style="float:left;width:350px;height:50px"></div><div t=b style="overflow:hidden;height:40px"></div></div>
            ,
            .browser = "c=0,0,400,60 | f=0,0,100,0 | g=0,10,350,50 | b=350,0,50,40",
        },
        .{
            .what = "it is in a block, and the floats are not",
            .page =
            \\<div t=c style="display:flow-root"><div t=f style="float:left;width:100px;height:20px"></div><div t=g style="float:left;clear:left;width:200px;height:50px"></div><div t=n style="padding:5px"><div t=b style="overflow:hidden;height:40px"></div></div></div>
            ,
            .browser = "c=0,0,400,70 | f=0,0,100,20 | g=0,20,200,50 | n=0,0,400,50 | b=200,5,195,40",
        },
        .{
            .what = "it is in an inline box",
            .page =
            \\<div t=c style="display:flow-root"><div t=f style="float:left;width:100px;height:20px"></div><div t=g style="float:left;clear:left;width:200px;height:50px"></div><span><div t=b style="overflow:hidden;height:40px"></div></span></div>
            ,
            .browser = "c=0,0,400,70 | f=0,0,100,20 | g=0,20,200,50 | b=200,0,200,40",
        },
        .{
            .what = "a least height",
            .page =
            \\<div t=c style="display:flow-root"><div t=f style="float:left;width:100px;height:20px"></div><div t=g style="float:left;clear:left;width:200px;height:50px"></div><div t=b style="overflow:hidden;min-height:40px"></div></div>
            ,
            .browser = "c=0,0,400,70 | f=0,0,100,20 | g=0,20,200,50 | b=200,0,200,40",
        },
        .{
            .what = "its contents are higher beside the lower one",
            .page =
            \\<div t=c style="display:flow-root"><div t=f style="float:left;width:100px;height:20px"></div><div t=g style="float:left;clear:left;width:240px;height:200px"></div><div t=b style="overflow:hidden;"><span>AAAA</span> <span>AAAA</span> <span>AAAA</span> <span>AAAA</span> <span>AAAA</span> <span>AAAA</span> <span>AAAA</span> <span>AAAA</span> <span>AAAA</span> <span>AAAA</span> <span>AAAA</span> <span>AAAA</span></div></div>
            ,
            .browser = "c=0,0,400,220 | f=0,0,100,20 | g=0,20,240,200 | b=100,0,300,20",
        },
    });
}

test "a line is beside each float that it reaches down to with what stands on it, and not beside those at its top alone (CSS 2 9.5; GitHub #1866)" {
    // (In a box of 400 px. Where the three browsers differ the case says so: how high the line itself is, and not what is on it, decides, and what has no
    // room beside all the floats that the line would reach with it begins the next one; what is before it stays where it has room.)
    try test_page.expectBrowser(&.{
        .{
            .what = "a picture that reaches the lower one, which is wider",
            .page =
            \\<div t=f style="float:left;width:100px;height:20px"></div><div t=g style="float:left;clear:left;width:200px;height:50px"></div><span t=p style="display:inline-block;width:150px;height:40px"></span>
            ,
            .browser = "f=0,0,100,20 | g=0,20,200,50 | p=200,0,150,40",
        },
        .{
            .what = "it ends above the lower one",
            .page =
            \\<div t=f style="float:left;width:100px;height:20px"></div><div t=g style="float:left;clear:left;width:200px;height:50px"></div><span t=p style="display:inline-block;width:150px;height:15px"></span>
            ,
            .browser = "f=0,0,100,20 | g=0,20,200,50 | p=100,0,150,15",
        },
        .{
            .what = "the line ends where the lower one begins: there are two px of letters below the picture",
            .page =
            \\<div t=f style="float:left;width:100px;height:20px"></div><div t=g style="float:left;clear:left;width:200px;height:50px"></div><span t=p style="display:inline-block;width:150px;height:18px"></span>
            ,
            .browser = "f=0,0,100,20 | g=0,20,200,50 | p=100,0,150,18",
        },
        // (Safari: p=100,0,150,20.)
        .{
            .what = "the picture ends there, and the line two px below",
            .page =
            \\<div t=f style="float:left;width:100px;height:20px"></div><div t=g style="float:left;clear:left;width:200px;height:50px"></div><span t=p style="display:inline-block;width:150px;height:20px"></span>
            ,
            .browser = "f=0,0,100,20 | g=0,20,200,50 | p=200,0,150,20",
        },
        .{
            .what = "a word, and the picture behind it",
            .page =
            \\<div t=f style="float:left;width:100px;height:20px"></div><div t=g style="float:left;clear:left;width:200px;height:50px"></div><span t=a>AA</span> <span t=p style="display:inline-block;width:100px;height:40px"></span>
            ,
            .browser = "f=0,0,100,20 | g=0,20,200,50 | a=200,32,20,10 | p=230,0,100,40",
        },
        .{
            .what = "a word behind the picture",
            .page =
            \\<div t=f style="float:left;width:100px;height:20px"></div><div t=g style="float:left;clear:left;width:200px;height:50px"></div><span t=p style="display:inline-block;width:100px;height:40px"></span> <span t=a>AAAAAA</span>
            ,
            .browser = "f=0,0,100,20 | g=0,20,200,50 | p=200,0,100,40 | a=310,32,60,10",
        },
        .{
            .what = "it has just the room that there is beside both",
            .page =
            \\<div t=f style="float:left;width:100px;height:20px"></div><div t=g style="float:left;clear:left;width:200px;height:50px"></div><span t=p style="display:inline-block;width:200px;height:40px"></span>
            ,
            .browser = "f=0,0,100,20 | g=0,20,200,50 | p=200,0,200,40",
        },
        .{
            .what = "it has no room beside the lower one, and is below both",
            .page =
            \\<div t=f style="float:left;width:100px;height:20px"></div><div t=g style="float:left;clear:left;width:200px;height:50px"></div><span t=p style="display:inline-block;width:250px;height:40px"></span>
            ,
            .browser = "f=0,0,100,20 | g=0,20,200,50 | p=0,70,250,40",
        },
        .{
            .what = "the same where the lines do not wrap",
            .page =
            \\<div t=f style="float:left;width:100px;height:20px"></div><div t=g style="float:left;clear:left;width:200px;height:50px"></div><span t=p style="display:inline-block;width:250px;height:40px"></span>
            ,
            .in = "white-space:nowrap",
            .browser = "f=0,0,100,20 | g=0,20,200,50 | p=200,0,250,40",
        },
        .{
            .what = "letters of 40 px",
            .page =
            \\<div t=f style="float:left;width:100px;height:20px"></div><div t=g style="float:left;clear:left;width:200px;height:50px"></div><span t=a style="font-size:40px">AAAA</span>
            ,
            .browser = "f=0,0,100,20 | g=0,20,200,50 | a=200,0,160,40",
        },
        .{
            .what = "a line height of 40 px",
            .page =
            \\<div t=f style="float:left;width:100px;height:20px"></div><div t=g style="float:left;clear:left;width:200px;height:50px"></div><span t=a style="line-height:40px">AAAA</span>
            ,
            .browser = "f=0,0,100,20 | g=0,20,200,50 | a=200,15,40,10",
        },
        // (Safari. Chrome and Firefox: a=200,0,170,10.)
        .{
            .what = "two words that have room beside both, and letters of 40 px behind them that have none",
            .page =
            \\<div t=f style="float:left;width:100px;height:20px"></div><div t=g style="float:left;clear:left;width:200px;height:50px"></div><span t=a>AAAAAAAA AAAAAAAA</span> <span t=b style="font-size:40px">AAA</span>
            ,
            .browser = "f=0,0,100,20 | g=0,20,200,50 | a=100,0,170,10 | b=200,10,120,40",
        },
        .{
            .what = "the same at the right side",
            .page =
            \\<div t=f style="float:left;width:100px;height:20px"></div><div t=g style="float:left;clear:left;width:200px;height:50px"></div><span t=a>AAAAAAAA AAAAAAAA</span> <span t=b style="font-size:40px">AAA</span>
            ,
            .in = "text-align:right",
            .browser = "f=0,0,100,20 | g=0,20,200,50 | a=230,0,170,10 | b=280,10,120,40",
        },
        // (Safari. Chrome and Firefox: a=215,0,170,10.)
        .{
            .what = "the same in the middle",
            .page =
            \\<div t=f style="float:left;width:100px;height:20px"></div><div t=g style="float:left;clear:left;width:200px;height:50px"></div><span t=a>AAAAAAAA AAAAAAAA</span> <span t=b style="font-size:40px">AAA</span>
            ,
            .in = "text-align:center",
            .browser = "f=0,0,100,20 | g=0,20,200,50 | a=165,0,170,10 | b=240,10,120,40",
        },
        // (Safari. Chrome and Firefox: a=0,102,250,10 | p=260,70,40,40.)
        .{
            .what = "a word that has room beside the first one alone, and a small picture behind it",
            .page =
            \\<div t=f style="float:left;width:100px;height:20px"></div><div t=g style="float:left;clear:left;width:200px;height:50px"></div><span t=a>AAAAAAAAAAAAAAAAAAAAAAAAA</span> <span t=p style="display:inline-block;width:40px;height:40px"></span>
            ,
            .browser = "f=0,0,100,20 | g=0,20,200,50 | a=100,0,250,10 | p=200,10,40,40",
        },
        .{
            .what = "and one behind the picture",
            .page =
            \\<div t=f style="float:left;width:100px;height:20px"></div><div t=g style="float:left;clear:left;width:200px;height:50px"></div><span t=p style="display:inline-block;width:40px;height:40px"></span> <span t=a>AAAAAAAAAAAAAAAAAAAAAAAAA</span>
            ,
            .browser = "f=0,0,100,20 | g=0,20,200,50 | p=200,0,40,40 | a=0,70,250,10",
        },
        .{
            .what = "words in front of the picture and behind it",
            .page =
            \\<div t=f style="float:left;width:100px;height:20px"></div><div t=g style="float:left;clear:left;width:200px;height:50px"></div><span t=a>AAAAA AAAAA</span> <span t=p style="display:inline-block;width:40px;height:40px"></span> <span t=b>AAAAA AAAAA</span>
            ,
            .browser = "f=0,0,100,20 | g=0,20,200,50 | a=200,32,110,10 | p=320,0,40,40 | b=200,42,110,10",
        },
        .{
            .what = "a box of three lines",
            .page =
            \\<div t=f style="float:left;width:100px;height:20px"></div><div t=g style="float:left;clear:left;width:200px;height:50px"></div><span t=p style="display:inline-block;width:150px">AAAAAAAAAAAA AAAAAAAAAAAA AAAAAAAAAAAA</span>
            ,
            .browser = "f=0,0,100,20 | g=0,20,200,50 | p=200,0,150,30",
        },
        .{
            .what = "at the right side",
            .page =
            \\<div t=f style="float:right;width:100px;height:20px"></div><div t=g style="float:right;clear:right;width:200px;height:50px"></div><span t=p style="display:inline-block;width:150px;height:40px"></span>
            ,
            .browser = "f=300,0,100,20 | g=200,20,200,50 | p=0,0,150,40",
        },
        .{
            .what = "it has no room there",
            .page =
            \\<div t=f style="float:right;width:100px;height:20px"></div><div t=g style="float:right;clear:right;width:200px;height:50px"></div><span t=p style="display:inline-block;width:250px;height:40px"></span>
            ,
            .browser = "f=300,0,100,20 | g=200,20,200,50 | p=0,70,250,40",
        },
        .{
            .what = "its line ends at them",
            .page =
            \\<div t=f style="float:right;width:100px;height:20px"></div><div t=g style="float:right;clear:right;width:200px;height:50px"></div><span t=p style="display:inline-block;width:150px;height:40px"></span>
            ,
            .in = "text-align:right",
            .browser = "f=300,0,100,20 | g=200,20,200,50 | p=50,0,150,40",
        },
        .{
            .what = "from right to left",
            .page =
            \\<div t=f style="float:left;width:100px;height:20px"></div><div t=g style="float:left;clear:left;width:200px;height:50px"></div><span t=p style="display:inline-block;width:150px;height:40px"></span>
            ,
            .in = "direction:rtl",
            .browser = "f=0,0,100,20 | g=0,20,200,50 | p=250,0,150,40",
        },
        .{
            .what = "from right to left, and no room",
            .page =
            \\<div t=f style="float:left;width:100px;height:20px"></div><div t=g style="float:left;clear:left;width:200px;height:50px"></div><span t=a>AA</span> <span t=p style="display:inline-block;width:250px;height:40px"></span>
            ,
            .in = "direction:rtl",
            .browser = "f=0,0,100,20 | g=0,20,200,50 | a=380,0,20,10 | p=150,70,250,40",
        },
        .{
            .what = "one at each side",
            .page =
            \\<div t=f style="float:left;width:100px;height:20px"></div><div t=g style="float:left;clear:left;width:150px;height:50px"></div><div t=h style="float:right;width:50px;height:30px"></div><div t=i style="float:right;clear:right;width:120px;height:50px"></div><span t=p style="display:inline-block;width:140px;height:40px"></span>
            ,
            .browser = "f=0,0,100,20 | g=0,20,150,50 | h=350,20,50,30 | i=280,50,120,50 | p=150,0,140,40",
        },
        .{
            .what = "three steps, of which it reaches two",
            .page =
            \\<div t=f style="float:left;width:50px;height:20px"></div><div t=g style="float:left;clear:left;width:100px;height:20px"></div><div t=h style="float:left;clear:left;width:200px;height:50px"></div><span t=p style="display:inline-block;width:150px;height:30px"></span>
            ,
            .browser = "f=0,0,50,20 | g=0,20,100,20 | h=0,40,200,50 | p=100,0,150,30",
        },
        .{
            .what = "three steps, and it reaches all",
            .page =
            \\<div t=f style="float:left;width:50px;height:20px"></div><div t=g style="float:left;clear:left;width:100px;height:20px"></div><div t=h style="float:left;clear:left;width:200px;height:50px"></div><span t=p style="display:inline-block;width:150px;height:45px"></span>
            ,
            .browser = "f=0,0,50,20 | g=0,20,100,20 | h=0,40,200,50 | p=200,0,150,45",
        },
        .{
            .what = "two pictures, and the second reaches the third float",
            .page =
            \\<div t=f style="float:left;width:50px;height:20px"></div><div t=g style="float:left;clear:left;width:100px;height:20px"></div><div t=h style="float:left;clear:left;width:200px;height:50px"></div><span t=p style="display:inline-block;width:50px;height:30px"></span> <span t=q style="display:inline-block;width:60px;height:50px"></span>
            ,
            .browser = "f=0,0,50,20 | g=0,20,100,20 | h=0,40,200,50 | p=200,20,50,30 | q=260,0,60,50",
        },
        // (Safari. Chrome and Firefox: p=200,0,50,30.)
        .{
            .what = "the second one has no room beside that",
            .page =
            \\<div t=f style="float:left;width:50px;height:20px"></div><div t=g style="float:left;clear:left;width:100px;height:20px"></div><div t=h style="float:left;clear:left;width:200px;height:50px"></div><span t=p style="display:inline-block;width:50px;height:30px"></span> <span t=q style="display:inline-block;width:180px;height:50px"></span>
            ,
            .browser = "f=0,0,50,20 | g=0,20,100,20 | h=0,40,200,50 | p=100,0,50,30 | q=200,32,180,50",
        },
        .{
            .what = "the line behind a line of text",
            .page =
            \\<div t=f style="float:left;width:100px;height:20px"></div><div t=g style="float:left;clear:left;width:200px;height:50px"></div><span t=a>AA</span><br><span t=b>AA</span> <span t=p style="display:inline-block;width:100px;height:40px"></span>
            ,
            .browser = "f=0,0,100,20 | g=0,20,200,50 | a=100,0,20,10 | b=200,42,20,10 | p=230,10,100,40",
        },
        .{
            .what = "an indent",
            .page =
            \\<div t=f style="float:left;width:100px;height:20px"></div><div t=g style="float:left;clear:left;width:200px;height:50px"></div><span t=p style="display:inline-block;width:150px;height:40px"></span>
            ,
            .in = "text-indent:30px",
            .browser = "f=0,0,100,20 | g=0,20,200,50 | p=230,0,150,40",
        },
        .{
            .what = "an indent that leaves no room",
            .page =
            \\<div t=f style="float:left;width:100px;height:20px"></div><div t=g style="float:left;clear:left;width:200px;height:50px"></div><span t=p style="display:inline-block;width:150px;height:40px"></span>
            ,
            .in = "text-indent:80px",
            .browser = "f=0,0,100,20 | g=0,20,200,50 | p=80,70,150,40",
        },
        // (Firefox and Safari. Chrome: p=100,0,100,40 | g=0,42,200,50 | a=210,32,20,10.)
        .{
            .what = "the lower one stands behind the picture in the text",
            .page =
            \\<div t=f style="float:left;width:100px;height:20px"></div><span t=p style="display:inline-block;width:100px;height:40px"></span><div t=g style="float:left;clear:left;width:200px;height:50px"></div> <span t=a>AA</span>
            ,
            .browser = "f=0,0,100,20 | p=200,0,100,40 | g=0,20,200,50 | a=310,32,20,10",
        },
        .{
            .what = "one behind the picture has no room beside the lower one",
            .page =
            \\<div t=f style="float:left;width:100px;height:20px"></div><div t=g style="float:left;clear:left;width:350px;height:50px"></div><span t=p style="display:inline-block;width:150px;height:40px"></span><div t=h style="float:left;width:50px;height:10px"></div> <span t=a>AA</span>
            ,
            .browser = "f=0,0,100,20 | g=0,20,350,50 | p=50,70,150,40 | h=0,70,50,10 | a=210,102,20,10",
        },
        // (Firefox and Safari. Chrome: h=350,42,50,50.)
        .{
            .what = "one at the right side behind a word, and a picture",
            .page =
            \\<div t=f style="float:left;width:100px;height:20px"></div><div t=g style="float:left;clear:left;width:200px;height:50px"></div><span t=a>AA</span><div t=h style="float:right;width:50px;height:50px"></div> <span t=p style="display:inline-block;width:100px;height:40px"></span>
            ,
            .browser = "f=0,0,100,20 | g=0,20,200,50 | a=200,32,20,10 | h=350,20,50,50 | p=230,0,100,40",
        },
        // (Safari. Firefox: a=200,0,20,10. Chrome: a=200,32,20,10 | h=350,42,50,50 | p=230,0,160,40.)
        .{
            .what = "and a picture that has no room",
            .page =
            \\<div t=f style="float:left;width:100px;height:20px"></div><div t=g style="float:left;clear:left;width:200px;height:50px"></div><span t=a>AA</span><div t=h style="float:right;width:50px;height:50px"></div> <span t=p style="display:inline-block;width:160px;height:40px"></span>
            ,
            .browser = "f=0,0,100,20 | g=0,20,200,50 | a=100,0,20,10 | h=350,20,50,50 | p=0,70,160,40",
        },
        .{
            .what = "a picture at the top of its line",
            .page =
            \\<div t=f style="float:left;width:100px;height:20px"></div><div t=g style="float:left;clear:left;width:200px;height:50px"></div><span t=a>AA</span> <span t=p style="display:inline-block;width:100px;height:40px;vertical-align:top"></span> <span t=b>AA</span>
            ,
            .browser = "f=0,0,100,20 | g=0,20,200,50 | a=200,0,20,10 | p=230,0,100,40 | b=340,0,20,10",
        },
        .{
            .what = "a picture with margins",
            .page =
            \\<div t=f style="float:left;width:100px;height:20px"></div><div t=g style="float:left;clear:left;width:200px;height:50px"></div><span t=p style="display:inline-block;width:150px;height:5px;margin:15px 0"></span>
            ,
            .browser = "f=0,0,100,20 | g=0,20,200,50 | p=200,15,150,5",
        },
        .{
            .what = "no room, with a margin",
            .page =
            \\<div t=f style="float:left;width:100px;height:20px"></div><div t=g style="float:left;clear:left;width:200px;height:50px"></div><span t=p style="display:inline-block;width:180px;height:5px;margin:15px 30px"></span>
            ,
            .browser = "f=0,0,100,20 | g=0,20,200,50 | p=30,85,180,5",
        },
        .{
            .what = "in a box with a border, open since the line before",
            .page =
            \\<div t=f style="float:left;width:100px;height:20px"></div><div t=g style="float:left;clear:left;width:200px;height:50px"></div><span t=a style="border:3px solid">AAAAAAAAAAAAAAAAAAAA <span t=p style="display:inline-block;width:150px;height:40px"></span> AA</span>
            ,
            .browser = "f=0,0,100,20 | g=0,20,200,50 | a=100,-3,283,58 | p=200,10,150,40",
        },
        .{
            .what = "in a block of its own",
            .page =
            \\<div t=f style="float:left;width:100px;height:20px"></div><div t=g style="float:left;clear:left;width:200px;height:50px"></div><div t=b><span t=a>AA</span> <span t=p style="display:inline-block;width:100px;height:40px"></span></div>
            ,
            .browser = "f=0,0,100,20 | g=0,20,200,50 | b=0,0,400,42 | a=200,32,20,10 | p=230,0,100,40",
        },
        .{
            .what = "and a line break that clears behind it",
            .page =
            \\<div t=f style="float:left;width:100px;height:20px"></div><div t=g style="float:left;clear:left;width:200px;height:50px"></div><span t=p style="display:inline-block;width:150px;height:40px"></span><br style="clear:both"><span t=a>AA</span>
            ,
            .browser = "f=0,0,100,20 | g=0,20,200,50 | p=200,0,150,40 | a=0,70,20,10",
        },
        .{
            .what = "the lower one begins above the end of the first",
            .page =
            \\<div t=f style="float:left;width:100px;height:60px"></div><div t=g style="float:right;width:250px;height:50px"></div><span t=p style="display:inline-block;width:40px;height:40px"></span>
            ,
            .browser = "f=0,0,100,60 | g=150,0,250,50 | p=100,0,40,40",
        },
        .{
            .what = "a picture alone on its line is as high as the line, and ends where the lower one begins",
            .page =
            \\<div t=f style="float:left;width:100px;height:20px"></div><div t=g style="float:left;clear:left;width:200px;height:50px"></div><span t=p style="display:inline-block;width:150px;height:20px"></span>
            ,
            .quirks = true,
            .browser = "f=0,0,100,20 | g=0,20,200,50 | p=100,0,150,20",
        },
        .{
            .what = "one px more",
            .page =
            \\<div t=f style="float:left;width:100px;height:20px"></div><div t=g style="float:left;clear:left;width:200px;height:50px"></div><span t=p style="display:inline-block;width:150px;height:21px"></span>
            ,
            .quirks = true,
            .browser = "f=0,0,100,20 | g=0,20,200,50 | p=200,0,150,21",
        },
        // (Safari: a=100,11,20,10 | p=130,0,100,19.)
        .{
            .what = "a word on the line",
            .page =
            \\<div t=f style="float:left;width:100px;height:20px"></div><div t=g style="float:left;clear:left;width:200px;height:50px"></div><span t=a>AA</span> <span t=p style="display:inline-block;width:100px;height:19px"></span>
            ,
            .quirks = true,
            .browser = "f=0,0,100,20 | g=0,20,200,50 | a=200,11,20,10 | p=230,0,100,19",
        },
        // (Safari: p=100,0,100,19 | a=210,11,20,10.)
        .{
            .what = "small letters behind it",
            .page =
            \\<div t=f style="float:left;width:100px;height:20px"></div><div t=g style="float:left;clear:left;width:200px;height:50px"></div><span t=p style="display:inline-block;width:100px;height:19px"></span> <span t=a>AA</span>
            ,
            .quirks = true,
            .browser = "f=0,0,100,20 | g=0,20,200,50 | p=200,0,100,19 | a=310,11,20,10",
        },
    });
}

test "a cell of a height has lines as long as that where they go down, and what is in one of other lines than its table stands by its own (CSS Align 3 5.1.1; GitHub #1431; as Chrome 160, Firefox 162 and Safari 27.3)" {
    try test_page.expectBrowser(&.{
        .{ .what = "a cell of a height, its lines as long", .page =
        \\<div t=a style="display: table-cell; height: 70px; writing-mode: vertical-rl">AA BBBB CC DD EE FF GG HH <b t=b>x</b></div>
        , .browser = "a=0,0,40,70 | b=0,60,10,10" },
        .{ .what = "a table's cell of a height", .page =
        \\<table style="border-spacing: 0"><tr><td t=a style="padding: 0; height: 70px; writing-mode: vertical-rl">AA BBBB CC DD EE FF GG HH <b t=b>x</b></td></tr></table>
        , .browser = "a=0,0,40,70 | b=0,60,10,10" },
        .{ .what = "cells of level lines in a table that goes down, at its top, in its middle and at its bottom", .page =
        \\<table t=t style="border-spacing: 0; writing-mode: vertical-lr"><tr><td t=a style="padding: 0; height: 20px; width: 40px; vertical-align: top; writing-mode: horizontal-tb"><b t=x>x</b></td><td t=b style="padding: 0; height: 20px; width: 40px; vertical-align: middle; writing-mode: horizontal-tb"><b t=y>x</b></td><td t=c style="padding: 0; height: 20px; width: 40px; vertical-align: bottom; writing-mode: horizontal-tb"><b t=z>x</b></td></tr></table>
        , .browser = "t=0,0,40,60 | a=0,0,40,20 | x=0,0,10,10 | b=0,20,40,20 | y=0,25,10,10 | c=0,40,40,20 | z=0,50,10,10" },
    });
}

test "a float behind a space that collapses at the end of a line which does not wrap has the room of that space (CSS Text 3 4.1.2; Chrome 160, Firefox 162 and Safari 27.3)" {
    try test_page.expectBrowser(&.{
        .{ .what = "display:inline-block nowrap float:right X @", .page = "<div t=g style=\"position:relative;width:300px;height:200px;font-size:20px;line-height:1\"><div t=b style=\"display:inline-block;white-space:nowrap\">X <div t=e style=\"float:right;\"></div></div></div>", .browser = "g=0,0,300,200 | b=0,0,20,20 | e=20,0,0,0" },
        .{ .what = "display:inline-block nowrap float:right width:10px;height:10px; X @", .page = "<div t=g style=\"position:relative;width:300px;height:200px;font-size:20px;line-height:1\"><div t=b style=\"display:inline-block;white-space:nowrap\">X <div t=e style=\"float:right;width:10px;height:10px;\"></div></div></div>", .browser = "g=0,0,300,200 | b=0,0,30,20 | e=20,0,10,10" },
        .{ .what = "display:inline-block nowrap float:right width:20px;height:10px; X @", .page = "<div t=g style=\"position:relative;width:300px;height:200px;font-size:20px;line-height:1\"><div t=b style=\"display:inline-block;white-space:nowrap\">X <div t=e style=\"float:right;width:20px;height:10px;\"></div></div></div>", .browser = "g=0,0,300,200 | b=0,0,40,20 | e=20,0,20,10" },
        .{ .what = "display:inline-block nowrap float:left X @", .page = "<div t=g style=\"position:relative;width:300px;height:200px;font-size:20px;line-height:1\"><div t=b style=\"display:inline-block;white-space:nowrap\">X <div t=e style=\"float:left;\"></div></div></div>", .browser = "g=0,0,300,200 | b=0,0,20,20 | e=0,0,0,0" },
        .{ .what = "display:inline-block nowrap float:left width:10px;height:10px; X @", .page = "<div t=g style=\"position:relative;width:300px;height:200px;font-size:20px;line-height:1\"><div t=b style=\"display:inline-block;white-space:nowrap\">X <div t=e style=\"float:left;width:10px;height:10px;\"></div></div></div>", .browser = "g=0,0,300,200 | b=0,0,30,20 | e=0,0,10,10" },
        .{ .what = "display:inline-block nowrap float:left width:20px;height:10px; X @", .page = "<div t=g style=\"position:relative;width:300px;height:200px;font-size:20px;line-height:1\"><div t=b style=\"display:inline-block;white-space:nowrap\">X <div t=e style=\"float:left;width:20px;height:10px;\"></div></div></div>", .browser = "g=0,0,300,200 | b=0,0,40,20 | e=0,0,20,10" },
        .{ .what = "width:40px nowrap float:right width:20px;height:10px; X @", .page = "<div t=g style=\"position:relative;width:300px;height:200px;font-size:20px;line-height:1\"><div t=b style=\"width:40px;white-space:nowrap\">X <div t=e style=\"float:right;width:20px;height:10px;\"></div></div></div>", .browser = "g=0,0,300,200 | b=0,0,40,20 | e=20,0,20,10" },
        .{ .what = "width:30px nowrap float:right width:20px;height:10px; X @", .page = "<div t=g style=\"position:relative;width:300px;height:200px;font-size:20px;line-height:1\"><div t=b style=\"width:30px;white-space:nowrap\">X <div t=e style=\"float:right;width:20px;height:10px;\"></div></div></div>", .browser = "g=0,0,300,200 | b=0,0,30,20 | e=10,20,20,10" },
        .{ .what = "display:inline-block nowrap float:right width:10px;height:10px; X @ X", .page = "<div t=g style=\"position:relative;width:300px;height:200px;font-size:20px;line-height:1\"><div t=b style=\"display:inline-block;white-space:nowrap\">X <div t=e style=\"float:right;width:10px;height:10px;\"></div> X</div></div>", .browser = "g=0,0,300,200 | b=0,0,70,20 | e=60,0,10,10" },
        .{ .what = "display:inline-block nowrap float:right width:10px;height:10px; X@", .page = "<div t=g style=\"position:relative;width:300px;height:200px;font-size:20px;line-height:1\"><div t=b style=\"display:inline-block;white-space:nowrap\">X<div t=e style=\"float:right;width:10px;height:10px;\"></div></div></div>", .browser = "g=0,0,300,200 | b=0,0,30,20 | e=20,0,10,10" },
    });
}

test "a picture with a margin that has no room beside the floats before it, once it is known how high it is, leaves those where they were without that margin (CSS 2 9.5.2; Chrome 160, Firefox 162 and Safari 27.3)" {
    try test_page.expectBrowser(&.{
        .{ .what = "below a float as wide as all", .page = "<div t=g style=\"width:800px;display:flow-root\"><div t=r style=\"float:right;width:266px;height:125px\"></div><div t=w><div t=f style=\"float:left;width:100%;height:36px\"></div><canvas t=p style=\"display:block;width:50px;height:150px;margin-top:30px\"></canvas></div></div>", .browser = "g=0,0,800,311 | r=534,0,266,125 | w=0,0,800,311 | f=0,125,800,36 | p=0,161,50,150" },
        .{ .what = "the same with a margin at its side", .page = "<div t=g style=\"width:800px;display:flow-root\"><div t=r style=\"float:right;width:266px;height:60px\"></div><div t=w><div t=f style=\"float:left;width:100%;height:36px\"></div><canvas t=p style=\"display:block;width:50px;height:150px;margin-top:30px;margin-left:20px\"></canvas></div></div>", .browser = "g=0,0,800,246 | r=534,0,266,60 | w=0,0,800,246 | f=0,60,800,36 | p=20,96,50,150" },
        .{ .what = "beside the second float, below the first", .page = "<div t=g style=\"width:800px;display:flow-root\"><div t=r style=\"float:right;width:266px;height:60px\"></div><div t=w><div t=f style=\"float:left;width:700px;height:36px\"></div><canvas t=p style=\"display:block;width:50px;height:150px;margin-top:30px\"></canvas></div></div>", .browser = "g=0,0,800,210 | r=534,0,266,60 | w=0,0,800,210 | f=0,60,700,36 | p=700,60,50,150" },
        .{ .what = "a low one has room above it", .page = "<div t=g style=\"width:800px;display:flow-root\"><div t=r style=\"float:right;width:266px;height:125px\"></div><div t=w><div t=f style=\"float:left;width:700px;height:36px\"></div><canvas t=p style=\"display:block;width:50px;height:20px;margin-top:30px\"></canvas></div></div>", .browser = "g=0,0,800,161 | r=534,0,266,125 | w=0,30,800,20 | f=0,125,700,36 | p=0,30,50,20" },
        .{ .what = "beside both of them its margin moves the float too", .page = "<div t=g style=\"width:800px;display:flow-root\"><div t=r style=\"float:right;width:266px;height:60px\"></div><div t=w><div t=f style=\"float:left;width:50px;height:36px\"></div><canvas t=p style=\"display:block;width:50px;height:150px;margin-top:30px\"></canvas></div></div>", .browser = "g=0,0,800,180 | r=534,0,266,60 | w=0,30,800,150 | f=0,30,50,36 | p=50,30,50,150" },
        .{ .what = "a block with a formatting context of its own", .page = "<div t=g style=\"width:800px;display:flow-root\"><div t=r style=\"float:right;width:266px;height:125px\"></div><div t=w><div t=f style=\"float:left;width:100%;height:36px\"></div><div t=p style=\"display:flow-root;width:50px;height:150px;margin-top:30px\"></div></div></div>", .browser = "g=0,0,800,311 | r=534,0,266,125 | w=0,0,800,311 | f=0,125,800,36 | p=0,161,50,150" },
    });
}
