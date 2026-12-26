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
