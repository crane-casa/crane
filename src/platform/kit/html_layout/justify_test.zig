//! Where a block stands across the box that it is in by `justify-self`, and how wide it is then (CSS Align 3 6.1.1), held to Chrome 160 as flex_test.zig's pages are.
//! Safari 27.3 answers the same but where a case says otherwise; Firefox 162 does not know the property of a block.

const test_page = @import("test_page.zig");

test "a block with `justify-self` is as wide as its contents, and stands in the room beside it where that says (CSS Align 3 6.1.1)" {
    try test_page.expectBrowser(&.{
        // (The last baseline is at the end, as in Safari 27.3: "safe self-end" (4.2); in Chrome 160 it is at the beginning.)
        .{
            .what = "a width of the contents, and the place",
            .page =
            \\<div t=0 style="width:200px">
            \\<div t=a style="justify-self:start;">XX</div>
            \\<div t=b style="justify-self:center;">XX</div>
            \\<div t=c style="justify-self:end;">XX</div>
            \\<div t=d style="justify-self:flex-end;">XX</div>
            \\<div t=e style="justify-self:self-start;">XX</div>
            \\<div t=f style="justify-self:self-end;">XX</div>
            \\<div t=g style="justify-self:left;">XX</div>
            \\<div t=h style="justify-self:right;">XX</div>
            \\<div t=i style="justify-self:stretch;">XX</div>
            \\<div t=j style="justify-self:baseline;">XX</div>
            \\<div t=k style="justify-self:last baseline;">XX</div>
            \\<div t=l style="justify-self:normal;">XX</div>
            \\<div t=m style="justify-self:auto;">XX</div></div>
            ,
            .browser = "0=0,0,200,130 | a=0,0,20,10 | b=90,10,20,10 | c=180,20,20,10 | d=180,30,20,10 | e=0,40,20,10 | f=180,50,20,10 | g=0,60,20,10 | h=180,70,20,10 | i=0,80,200,10 | j=0,90,20,10 | k=180,100,20,10 | l=0,110,200,10 | m=0,120,200,10",
        },
        // (As above.)
        .{
            .what = "from the right",
            .page =
            \\<div t=0 style="width:200px;direction:rtl">
            \\<div t=a style="justify-self:start;">XX</div>
            \\<div t=b style="justify-self:center;">XX</div>
            \\<div t=c style="justify-self:end;">XX</div>
            \\<div t=d style="justify-self:flex-end;">XX</div>
            \\<div t=e style="justify-self:self-start;">XX</div>
            \\<div t=f style="justify-self:self-end;">XX</div>
            \\<div t=g style="justify-self:left;">XX</div>
            \\<div t=h style="justify-self:right;">XX</div>
            \\<div t=i style="justify-self:stretch;">XX</div>
            \\<div t=j style="justify-self:baseline;">XX</div>
            \\<div t=k style="justify-self:last baseline;">XX</div>
            \\<div t=l style="justify-self:normal;">XX</div>
            \\<div t=m style="justify-self:auto;">XX</div></div>
            ,
            .browser = "0=0,0,200,130 | a=180,0,20,10 | b=90,10,20,10 | c=0,20,20,10 | d=0,30,20,10 | e=180,40,20,10 | f=0,50,20,10 | g=0,60,20,10 | h=180,70,20,10 | i=0,80,200,10 | j=180,90,20,10 | k=0,100,20,10 | l=0,110,200,10 | m=0,120,200,10",
        },
        .{
            .what = "a box from the right in one from the left",
            .page =
            \\<div t=0 style="width:200px">
            \\<div t=a style="justify-self:self-start;direction:rtl">XX</div>
            \\<div t=b style="justify-self:self-end;direction:rtl">XX</div>
            \\<div t=c style="justify-self:start;direction:rtl">XX</div>
            \\<div t=d style="justify-self:end;direction:rtl">XX</div></div>
            ,
            .browser = "0=0,0,200,40 | a=180,0,20,10 | b=0,10,20,10 | c=0,20,20,10 | d=180,30,20,10",
        },
        .{
            .what = "a box from the left in one from the right",
            .page =
            \\<div t=0 style="width:200px;direction:rtl">
            \\<div t=a style="justify-self:self-start;direction:ltr">XX</div>
            \\<div t=b style="justify-self:self-end;direction:ltr">XX</div>
            \\<div t=c style="justify-self:start;direction:ltr">XX</div>
            \\<div t=d style="justify-self:end;direction:ltr">XX</div></div>
            ,
            .browser = "0=0,0,200,40 | a=0,0,20,10 | b=180,10,20,10 | c=180,20,20,10 | d=0,30,20,10",
        },
        .{
            .what = "least and largest sizes, and sizes by name",
            .page =
            \\<div t=0 style="width:200px">
            \\<div t=a style="justify-self:center;min-width:50%">XX</div>
            \\<div t=b style="justify-self:center;max-width:15px">XX</div>
            \\<div t=d style="justify-self:end;width:50%">XX</div>
            \\<div t=e style="justify-self:end;min-width:max-content">XXXXX XXXXX XXXXX XXXXX XXXXX</div>
            \\<div t=f style="justify-self:end;width:min-content">XXXXX XXX</div>
            \\<div t=g style="justify-self:end;width:max-content">XXXXX XXX</div>
            \\<div t=h style="justify-self:end;width:stretch">XXXXX XXX</div>
            \\<div t=i style="justify-self:end;padding:0 5px;border:1px solid">XX</div>
            \\<div t=j style="justify-self:end;padding:0 5px;border:1px solid;box-sizing:border-box;width:60px">XX</div></div>
            ,
            .browser = "0=0,0,200,104 | a=50,0,100,10 | b=92.5,10,15,10 | d=100,20,100,10 | e=-90,30,290,10 | f=150,40,50,20 | g=110,60,90,10 | h=0,70,200,10 | i=168,80,32,12 | j=140,92,60,12",
        },
        .{
            .what = "what is in it",
            .page =
            \\<div t=0 style="width:200px">
            \\<div t=a style="justify-self:center">
            \\<div t=b style="width:50%">XXXX</div></div>
            \\<div t=d style="justify-self:end">
            \\<div t=e style="margin:0 10%">XXXX</div></div>
            \\<div t=f style="justify-self:end">
            \\<div t=g style="justify-self:end">XX</div>
            \\<div t=h>XXXXX</div></div></div>
            ,
            .browser = "0=0,0,200,40 | a=80,0,40,10 | b=80,0,20,10 | d=160,10,40,10 | e=164,10,32,10 | f=150,20,50,20 | g=180,20,20,10 | h=150,30,50,10",
        },
        .{
            .what = "in one as wide as its contents",
            .page =
            \\<div t=0 style="display:inline-block">
            \\<div t=a style="justify-self:end">XX</div>
            \\<div t=b>XXXXX</div>
            \\<div t=d style="justify-self:center;margin:0 10px">XXX</div></div>
            ,
            .browser = "0=0,0,50,30 | a=30,0,20,10 | b=0,10,50,10 | d=10,20,30,10",
        },
        .{
            .what = "a ratio",
            .page =
            \\<div t=0 style="width:200px">
            \\<div t=a style="justify-self:end;aspect-ratio:2;height:20px"></div>
            \\<div t=b style="justify-self:center;aspect-ratio:2">XX</div>
            \\<div t=d style="justify-self:center;aspect-ratio:2"></div>
            \\<div t=e style="justify-self:stretch;aspect-ratio:10">X</div>
            \\<div t=f style="justify-self:center;aspect-ratio:2;min-height:30px">XX</div></div>
            ,
            .browser = "0=0,0,200,80 | a=160,0,40,20 | b=90,20,20,10 | d=100,30,0,0 | e=0,30,200,20 | f=70,50,60,30",
        },
        .{
            .what = "other kinds of boxes",
            .page =
            \\<div t=0 style="width:200px;justify-items:center">
            \\<div t=a style="position:relative;left:10%">XX</div>
            \\<div t=b style="float:left">XX</div>
            \\<div t=d style="display:inline-block">XX</div>
            \\<div t=e style="display:flow-root">XX</div>
            \\<div t=f style="display:flex">
            \\<div>XX</div>
            \\<div>X</div></div>
            \\<div t=g style="display:grid;grid-template-columns:20px 30px">
            \\<div>X</div></div>
            \\<div t=h style="display:flex;width:100px">
            \\<div t=i>XX</div></div></div>
            ,
            .browser = "0=0,0,200,60 | a=110,0,20,10 | b=0,10,20,10 | d=20,10,20,10 | e=90,20,20,10 | f=85,30,30,10 | g=75,40,50,10 | h=50,50,100,10 | i=50,50,20,10",
        },
        .{
            .what = "floats in it, and nothing in it",
            .page =
            \\<div t=0 style="width:200px">
            \\<div t=a style="justify-self:end;clear:both">XX</div>
            \\<div t=b style="justify-self:end">
            \\<div style="float:left;width:30px;height:10px"></div></div>
            \\<div t=d style="justify-self:end">
            \\<div style="float:left;width:30px;height:10px"></div>XX</div>
            \\<div t=e style="justify-self:center"></div></div>
            ,
            .browser = "0=0,0,200,30 | a=180,0,20,10 | b=170,10,30,0 | d=150,10,50,20 | e=100,30,0,0",
        },
    });
}

test "one that is wider than the room stands there all the same, but at its beginning where it is asked to be `safe`; margins count, and an automatic one goes before (CSS Align 3 4.4, 6.1.1)" {
    try test_page.expectBrowser(&.{
        .{
            .what = "wider than the room",
            .page =
            \\<div t=0 style="width:200px">
            \\<div t=a style="justify-self:start;width:260px">XX</div>
            \\<div t=b style="justify-self:center;width:260px">XX</div>
            \\<div t=c style="justify-self:end;width:260px">XX</div>
            \\<div t=d style="justify-self:right;width:260px">XX</div>
            \\<div t=e style="justify-self:stretch;width:260px">XX</div>
            \\<div t=f style="justify-self:safe center;width:260px">XX</div>
            \\<div t=g style="justify-self:safe end;width:260px">XX</div>
            \\<div t=h style="justify-self:safe right;width:260px">XX</div>
            \\<div t=i style="justify-self:unsafe center;width:260px">XX</div>
            \\<div t=j style="justify-self:unsafe end;width:260px">XX</div></div>
            ,
            .in = "padding-left:100px",
            .browser = "0=100,0,200,100 | a=100,0,260,10 | b=70,10,260,10 | c=40,20,260,10 | d=40,30,260,10 | e=100,40,260,10 | f=100,50,260,10 | g=100,60,260,10 | h=100,70,260,10 | i=70,80,260,10 | j=40,90,260,10",
        },
        .{
            .what = "wider than the room, from the right",
            .page =
            \\<div t=0 style="width:200px;direction:rtl">
            \\<div t=a style="justify-self:start;width:260px">XX</div>
            \\<div t=b style="justify-self:center;width:260px">XX</div>
            \\<div t=c style="justify-self:end;width:260px">XX</div>
            \\<div t=d style="justify-self:left;width:260px">XX</div>
            \\<div t=e style="justify-self:stretch;width:260px">XX</div>
            \\<div t=f style="justify-self:safe center;width:260px">XX</div>
            \\<div t=g style="justify-self:safe end;width:260px">XX</div>
            \\<div t=h style="justify-self:safe left;width:260px">XX</div>
            \\<div t=i style="justify-self:unsafe center;width:260px">XX</div>
            \\<div t=j style="justify-self:unsafe end;width:260px">XX</div></div>
            ,
            .in = "padding-left:100px",
            .browser = "0=100,0,200,100 | a=40,0,260,10 | b=70,10,260,10 | c=100,20,260,10 | d=100,30,260,10 | e=40,40,260,10 | f=40,50,260,10 | g=40,60,260,10 | h=40,70,260,10 | i=70,80,260,10 | j=100,90,260,10",
        },
        .{
            .what = "automatic margins",
            .page =
            \\<div t=0 style="width:200px">
            \\<div t=a style="justify-self:center;margin:auto">XX</div>
            \\<div t=b style="justify-self:right;margin:0 auto">XX</div>
            \\<div t=d style="justify-self:left;margin-left:auto">XX</div>
            \\<div t=e style="justify-self:right;margin-right:auto">XX</div>
            \\<div t=f style="justify-self:right;margin-right:auto;margin-left:30px">XX</div>
            \\<div t=g style="justify-self:center;margin:0 auto;width:260px">XX</div>
            \\<div t=h style="justify-self:right;margin:0 auto;width:260px">XX</div>
            \\<div t=i style="justify-self:right;margin:0 auto 0 10px;width:260px">XX</div></div>
            ,
            .in = "padding-left:100px",
            .browser = "0=100,0,200,80 | a=190,0,20,10 | b=190,10,20,10 | d=280,20,20,10 | e=100,30,20,10 | f=130,40,20,10 | g=100,50,260,10 | h=100,60,260,10 | i=110,70,260,10",
        },
        .{
            .what = "margins",
            .page =
            \\<div t=0 style="width:200px">
            \\<div t=a style="justify-self:start;margin:0 10px 0 30px">XX</div>
            \\<div t=b style="justify-self:center;margin:0 10px 0 30px">XX</div>
            \\<div t=c style="justify-self:end;margin:0 10px 0 30px">XX</div>
            \\<div t=e style="justify-self:center;margin-left:-40px">XX</div>
            \\<div t=f style="justify-self:end;margin-right:-40px">XX</div>
            \\<div t=g style="justify-self:center;margin:0 30px 0 10px">XXXXX XXXXX XXXXX XXXXX</div>
            \\<div t=h style="justify-self:end;margin:0 30px 0 -10px">XXXXX XXXXX XXXXX XXXXX</div></div>
            ,
            .browser = "0=0,0,200,90 | a=30,0,20,10 | b=100,10,20,10 | c=170,20,20,10 | e=70,30,20,10 | f=220,40,20,10 | g=10,50,160,20 | h=-10,70,180,20",
        },
        .{
            .what = "what overflows in one that scrolls",
            .page =
            \\<div t=0 style="width:200px;overflow:auto;height:60px">
            \\<div t=a style="justify-self:center;width:260px;height:10px"></div>
            \\<div t=b style="justify-self:end;width:260px;height:10px"></div></div>
            ,
            .browser = "0=0,0,200,60 | a=-30,0,260,10 | b=-60,10,260,10",
        },
    });
}

test "`justify-self: auto` is what the box says that it is in, but nothing in an inline box and of a box that is nobody's (CSS Align 3 6.1.1)" {
    try test_page.expectBrowser(&.{
        // (In an inline box Safari 27.3 has the value of the block around that.)
        .{
            .what = "a block in an inline box",
            .page =
            \\<div t=0 style="width:200px;justify-items:center">XX<span>XX<div t=a>XX</div>XX</span>
            \\<span>
            \\<div t=b style="justify-self:end">XX</div></span>
            \\<span style="justify-items:end">
            \\<div t=d>XX</div>
            \\<div t=e style="justify-self:left">XX</div></span></div>
            ,
            .browser = "0=0,0,200,60 | a=0,10,200,10 | b=180,30,20,10 | d=0,40,200,10 | e=0,50,20,10",
        },
        .{
            .what = "anonymous boxes",
            .page =
            \\<div t=0 style="width:200px;justify-items:center">XX<div t=a>XX</div>
            \\<span t=b>XX</span>
            \\<div t=d>XX</div></div>
            ,
            .browser = "0=0,0,200,40 | a=90,10,20,10 | b=0,20,20,10 | d=90,30,20,10",
        },
        .{
            .what = "through display: contents",
            .page =
            \\<div t=0 style="width:200px;justify-items:center">
            \\<div style="display:contents">
            \\<div t=a>XX</div></div>
            \\<div style="display:contents;justify-items:end">
            \\<div t=b>XX</div></div></div>
            ,
            .browser = "0=0,0,200,20 | a=90,0,20,10 | b=90,10,20,10",
        },
        .{
            .what = "legacy alone, and -webkit-center",
            .page =
            \\<div t=0 style="width:200px;">
            \\<div t=a>XX</div></div>
            \\<div t=e style="width:200px;text-align:-webkit-center">
            \\<div t=f>XX</div>
            \\<div t=g style="width:50px">XX</div>
            \\<div t=h style="width:50px;justify-self:normal">XX</div>
            \\<div t=i style="justify-self:end">XX</div>
            \\<div t=j style="justify-self:stretch;width:50px">XX</div></div>
            ,
            .browser = "0=0,0,200,10 | a=0,0,200,10 | e=0,10,200,50 | f=0,10,200,10 | g=75,20,50,10 | h=75,30,50,10 | i=180,40,20,10 | j=0,50,50,10",
        },
        .{
            .what = "in items and in a button",
            .page =
            \\<div style="display:flex;width:200px">
            \\<div t=0 style="flex:1;justify-items:center">
            \\<div t=a>XX</div></div></div>
            \\<div style="display:grid;width:200px">
            \\<div t=e style="justify-items:end">
            \\<div t=f>XX</div></div></div>
            \\<button t=g style="width:100px;padding:0;border:0;font:inherit;justify-items:end">
            \\<div t=h>XX</div></button>
            ,
            .browser = "0=0,0,200,10 | a=90,0,20,10 | e=0,10,200,10 | f=180,10,20,10 | g=0,20,100,10 | h=80,20,20,10",
        },
    });
}

test "in columns a block stands in its column by `justify-self`, and what spans them in all of the room (CSS Align 3 6.1.1)" {
    try test_page.expectPieces(&.{
        // (What spans the columns stands by it too, as in Safari 27.3; in Chrome 160 that is as wide as all of them.)
        .{
            .what = "columns",
            .page =
            \\<div t=0 style="width:200px;columns:2;column-gap:0;justify-items:center">
            \\<div t=a>XX</div>
            \\<div t=b style="justify-self:end">XX</div>
            \\<div t=d style="column-span:all;justify-self:end">XX</div>
            \\<div t=e style="column-span:all">XX</div>
            \\<div t=f>X<br>X<br>X</div></div>
            ,
            .browser = "0=0,0,200,50 | a=40,0,20,10 | b=180,0,20,10 | d=180,10,20,10 | e=90,20,20,10 | f=45,30,10,20 + 145,30,10,10",
        },
    });
}

test "a table and a picture stand where `justify-self` says, and fill the room where it says `stretch`" {
    try test_page.expectBrowser(&.{
        // (Chrome 160 stretches a table, as the text says; Safari 27.3 does not.)
        .{
            .what = "tables",
            .page =
            \\<div t=0 style="width:200px">
            \\<table t=a style="border-spacing:0;justify-self:start"><tr><td style="padding:0">XX</td></tr></table>
            \\<table t=b style="border-spacing:0;justify-self:center"><tr><td style="padding:0">XX</td></tr></table>
            \\<table t=c style="border-spacing:0;justify-self:end"><tr><td style="padding:0">XX</td></tr></table>
            \\<table t=d style="border-spacing:0;justify-self:stretch"><tr><td style="padding:0">XX</td></tr></table>
            \\<table t=e style="border-spacing:0;justify-self:end;margin:0 10px 0 20px"><tr><td style="padding:0">XX</td></tr></table>
            \\<table t=f style="border-spacing:0;justify-self:center;margin:0 10px 0 20px"><tr><td style="padding:0">XXXXX XXXXX XXXXX XXXXX XXXXX</td></tr></table>
            \\<table t=g style="border-spacing:0;justify-self:center;width:100px"><tr><td style="padding:0">XX</td></tr></table>
            \\<table t=h style="border-spacing:0;justify-self:right;margin:0 auto"><tr><td style="padding:0">XX</td></tr></table></div>
            ,
            .browser = "0=0,0,200,90 | a=0,0,20,10 | b=90,10,20,10 | c=180,20,20,10 | d=0,30,200,10 | e=170,40,20,10 | f=20,50,170,20 | g=50,70,100,10 | h=90,80,20,10",
        },
        .{
            .what = "a caption and a cell",
            .page =
            \\<div t=0 style="width:200px;justify-items:center">
            \\<table t=a style="border-spacing:0"><caption t=b>XXX</caption><tr><td style="padding:0">XXXXXXXX</td></tr></table>
            \\<table t=d style="border-spacing:0"><caption t=e style="justify-self:end">XXX</caption><tr><td style="padding:0">XXXXXXXX</td></tr></table>
            \\<table t=f style="border-spacing:0;justify-items:end"><caption t=g>XXX</caption><tr><td t=h style="padding:0;justify-items:end;width:100px">
            \\<div t=i>XX</div></td></tr></table></div>
            ,
            .browser = "0=0,0,200,60 | a=60,0,80,20 | b=60,0,80,10 | d=60,20,80,20 | e=60,20,80,10 | f=50,40,100,20 | g=50,40,100,10 | h=50,50,100,10 | i=130,50,20,10",
        },
        // (So with a picture.)
        .{
            .what = "a replaced element",
            .page =
            \\<div t=0 style="width:200px">
            \\<canvas t=a width=40 height=10 style="display:block;justify-self:center"></canvas>
            \\<canvas t=b width=40 height=10 style="display:block;justify-self:end"></canvas>
            \\<canvas t=c width=40 height=10 style="display:block;justify-self:stretch"></canvas>
            \\<canvas t=d width=40 height=10 style="display:block;justify-self:right;margin-right:10px"></canvas>
            \\<canvas t=e width=40 height=10 style="display:block;justify-self:right;margin:0 auto"></canvas>
            \\<canvas t=f width=40 height=10 style="display:block;width:260px;justify-self:end"></canvas></div>
            ,
            .in = "padding-left:100px",
            .browser = "0=100,0,200,155 | a=180,0,40,10 | b=260,10,40,10 | c=100,20,200,50 | d=250,70,40,10 | e=180,80,40,10 | f=40,90,260,65",
        },
    });
}

test "a block with `justify-self` beside floats stands in the room between them (CSS Align 3 6.1.1)" {
    try test_page.expectBrowser(&.{
        // (Safari 27.3 centers it in the room without the float, and then moves it aside.)
        .{
            .what = "a context of its own beside a float",
            .page =
            \\<div t=0 style="width:200px">
            \\<div style="float:left;width:60px;height:300px"></div>
            \\<div t=a style="justify-self:start;overflow:hidden">XX</div>
            \\<div t=b style="justify-self:center;overflow:hidden">XX</div>
            \\<div t=c style="justify-self:end;overflow:hidden">XX</div>
            \\<div t=d style="justify-self:left;overflow:hidden">XX</div>
            \\<div t=e style="justify-self:right;overflow:hidden">XX</div>
            \\<div t=f style="justify-self:stretch;overflow:hidden">XX</div>
            \\<div t=g style="justify-self:normal;overflow:hidden">XX</div></div>
            ,
            .browser = "0=0,0,200,70 | a=60,0,20,10 | b=120,10,20,10 | c=180,20,20,10 | d=60,30,20,10 | e=180,40,20,10 | f=60,50,140,10 | g=60,60,140,10",
        },
        // (As above.)
        .{
            .what = "one with a width beside a float",
            .page =
            \\<div t=0 style="width:200px">
            \\<div style="float:right;width:60px;height:300px"></div>
            \\<div t=a style="justify-self:start;overflow:hidden;width:50px">XX</div>
            \\<div t=b style="justify-self:center;overflow:hidden;width:50px">XX</div>
            \\<div t=c style="justify-self:end;overflow:hidden;width:50px">XX</div>
            \\<div t=d style="justify-self:left;overflow:hidden;width:50px">XX</div>
            \\<div t=e style="justify-self:right;overflow:hidden;width:50px">XX</div>
            \\<div t=f style="justify-self:stretch;overflow:hidden;width:50px">XX</div>
            \\<div t=g style="justify-self:normal;overflow:hidden;width:50px">XX</div></div>
            ,
            .browser = "0=0,0,200,70 | a=0,0,50,10 | b=45,10,50,10 | c=90,20,50,10 | d=0,30,50,10 | e=90,40,50,10 | f=0,50,50,10 | g=0,60,50,10",
        },
        .{
            .what = "none of its own beside a float",
            .page =
            \\<div t=0 style="width:200px">
            \\<div style="float:left;width:60px;height:300px"></div>
            \\<div t=a style="justify-self:start;">XX</div>
            \\<div t=b style="justify-self:center;">XX</div>
            \\<div t=c style="justify-self:end;">XX</div></div>
            ,
            .browser = "0=0,0,200,330 | a=0,0,20,310 | b=90,310,20,10 | c=180,320,20,10",
        },
        .{
            .what = "no room beside a float",
            .page =
            \\<div t=0 style="width:200px">
            \\<div style="float:left;width:60px;height:30px"></div>
            \\<div t=a style="justify-self:center;overflow:hidden;width:150px">XX</div>
            \\<div t=b style="justify-self:end;overflow:hidden;width:150px">XX</div></div>
            ,
            .browser = "0=0,0,200,50 | a=25,30,150,10 | b=50,40,150,10",
        },
        // (As above.)
        .{
            .what = "contents wider than the room beside a float",
            .page =
            \\<div t=0 style="width:200px">
            \\<div style="float:left;width:60px;height:30px"></div>
            \\<div t=a style="justify-self:center;overflow:hidden">XXXXX XXXXX XXXXX</div>
            \\<div t=b style="justify-self:end;overflow:hidden">XXXXX XXXXX XXXXX</div></div>
            ,
            .browser = "0=0,0,200,40 | a=60,0,140,20 | b=60,20,140,20",
        },
        // (The end of the margin box is where the room ends: Chrome 160 and Safari 27.3 count a margin twice there.)
        .{
            .what = "margins beside a float",
            .page =
            \\<div t=0 style="width:200px">
            \\<div style="float:left;width:60px;height:300px"></div>
            \\<div t=a style="justify-self:center;overflow:hidden;margin:0 10px 0 20px">XX</div>
            \\<div t=b style="justify-self:end;overflow:hidden;margin:0 10px 0 20px">XX</div>
            \\<div t=c style="justify-self:right;overflow:hidden;margin:0 10px 0 20px">XX</div>
            \\<div t=a style="justify-self:center;overflow:hidden;margin:0 10px 0 80px">XX</div>
            \\<div t=b style="justify-self:end;overflow:hidden;margin:0 10px 0 80px">XX</div></div>
            ,
            .browser = "0=0,0,200,50 | a=115,0,20,10 | b=170,10,20,10 | c=170,20,20,10 | a=125,30,20,10 | b=170,40,20,10",
        },
    });
}
