//! Rows of columns, one below the other: `column-height` and `column-wrap` (CSS Multi-column Layout 2 4.2 and 4.4).
//!
//! The numbers are Chrome 160's, but where one says otherwise. Firefox 162 and Safari 27.3 know neither property and have one row on each of these pages. The pages whose name begins with `column-`
//! are those of WPT css/css-multicol/, which asks for them by pictures.

const test_page = @import("test_page.zig");

test "columns go on in another row below the first where a height is said for them (CSS Multicol 2 4.2, 4.4; GitHub #1602)" {
    try test_page.expectPieces(&.{
        .{
            .what = "column-height-001: column-height and column-wrap, auto height",
            .page =
            \\<div t=a style="columns:2;column-fill:auto;width:100px;gap:0;column-height:50px;column-wrap:wrap;"><div t=b style="height:200px;"></div></div>
            ,
            .browser = "a=0,0,100,100 | b=0,0,50,50 + 50,0,50,50 + 0,50,50,50 + 50,50,50,50",
        },
        .{
            .what = "column-height-002: column-height and column-wrap, with gaps, auto height",
            .page =
            \\<div t=a style="position:relative;columns:2;column-fill:auto;width:100px;gap:10px 20px;column-height:45px;column-wrap:wrap;"><div t=b style="position:absolute;left:0;top:45px;width:100%;height:10px;"></div><div t=c style="position:absolute;left:40px;top:0;width:20px;height:100px;"></div><div t=d style="height:180px;"></div></div>
            ,
            .browser = "a=0,0,100,100 | b=0,45,100,10 | c=40,0,20,100 | d=0,0,40,45 + 60,0,40,45 + 0,55,40,45 + 60,55,40,45",
        },
        .{
            .what = "column-height-003: auto column-height and column-wrap, fixed height, balanced",
            .page =
            \\<div t=a style="position:relative;width:100px;height:100px;"><div t=b style="columns:2;height:50px;gap:10px 0;column-wrap:wrap;"><div t=c style="height:180px;"></div><div t=d style="position:absolute;left:0;top:50px;width:100px;height:10px;"></div></div></div>
            ,
            .browser = "a=0,0,100,100 | b=0,0,100,50 | c=0,0,50,50 + 50,0,50,50 + 0,60,50,40 + 50,60,50,40 | d=0,50,100,10",
        },
        .{
            .what = "column-height-004: auto column-height and column-wrap, fixed height",
            .page =
            \\<div t=a style="position:relative;width:100px;height:100px;"><div t=b style="columns:2;column-fill:auto;height:30px;gap:5px 0;column-wrap:wrap;"><div t=c style="height:180px;"></div><div t=d style="position:absolute;left:0;top:30px;width:100px;height:5px;"></div><div t=e style="position:absolute;left:0;top:65px;width:100px;height:5px;"></div></div></div>
            ,
            .browser = "a=0,0,100,100 | b=0,0,100,30 | c=0,0,50,30 + 50,0,50,30 + 0,35,50,30 + 50,35,50,30 + 0,70,50,30 + 50,70,50,30 | d=0,30,100,5 | e=0,65,100,5",
        },
        .{
            .what = "column-height-005: column-height and no column-wrap",
            .page =
            \\<div t=a style="width:100px;height:100px;"><div t=b style="columns:2;column-fill:auto;column-height:100px;column-wrap:nowrap;width:50px;height:400px;gap:20px 0;"><div t=c style="height:400px;"></div></div></div>
            ,
            .browser = "a=0,0,100,100 | b=0,0,50,400 | c=0,0,25,100 + 25,0,25,100 + 50,0,25,100 + 75,0,25,100",
        },
        .{
            .what = "column-height-008: column-height and column-wrap in outer multicol, nested multicol",
            .page =
            \\<div t=a style="position:relative;width:100px;height:100px;"><div t=b style="columns:2;height:100px;gap:10px 0;column-height:60px;column-wrap:wrap;"><div t=c style="columns:2;gap:0;"><div t=d style="height:360px;"></div></div></div><div t=e style="position:absolute;top:60px;left:0;width:100px;height:10px;"></div></div>
            ,
            .browser = "a=0,0,100,100 | b=0,0,100,100 | c=0,0,50,60 + 50,0,50,60 + 0,70,50,30 + 50,70,50,30 | d=0,0,25,60 + 25,0,25,60 + 50,0,25,60 + 75,0,25,60 + 0,70,25,30 + 25,70,25,30 + 50,70,25,30 + 75,70,25,30 | e=0,60,100,10",
        },
        .{
            .what = "column-height-009: column-height, column-wrap, and column-rule",
            .page =
            \\<div t=a style="width:340px;orphans:1;widows:1;line-height:20px;"><div t=b style="columns:3;gap:20px;column-height:40px;column-wrap:wrap;"><div t=c style="width:50px;">a<br>b<br>c<br>d<br>e<br>f<br>g<br>h<br>i<br>j<br>k<br>l<br>m<br>n<br>o<br>p<br></div></div></div>
            ,
            .browser = "a=0,0,340,160 | b=0,0,340,160 | c=0,0,50,40 + 120,0,50,40 + 240,0,50,40 + 0,60,50,40 + 120,60,50,40 + 240,60,50,40 + 0,120,50,40 + 120,120,50,40",
        },
        .{
            .what = "column-height-010: column-wrap:auto - should wrap",
            .page =
            \\<div t=a style="columns:2;column-fill:auto;width:100px;gap:0;column-height:50px;column-wrap:auto;"><div t=b style="height:200px;"></div></div>
            ,
            .browser = "a=0,0,100,100 | b=0,0,50,50 + 50,0,50,50 + 0,50,50,50 + 50,50,50,50",
        },
        .{
            .what = "column-height-011: column-wrap:auto - should not wrap",
            .page =
            \\<div t=a style="width:100px;height:100px;"><div t=b style="columns:1;column-fill:auto;width:50px;gap:0;height:100px;column-wrap:auto;"><div t=c style="height:200px;"></div></div></div>
            ,
            .browser = "a=0,0,100,100 | b=0,0,50,100 | c=0,0,50,100 + 50,0,50,100",
        },
        .{
            .what = "column-height-012: Non-auto column-height should turn it into a multicol",
            .page =
            \\<div t=a style="position:relative;width:100px;height:100px;"><div t=b style="column-height:40px;row-gap:20px;"><div t=c style="height:80px;"></div></div><div t=d style="position:absolute;top:40px;width:100%;height:20px;"></div></div>
            ,
            .browser = "a=0,0,100,100 | b=0,0,100,100 | c=0,0,100,40 + 0,60,100,40 | d=0,40,100,20",
        },
        .{
            .what = "column-height-014: Unused space in last row, balanced columns",
            .page =
            \\<div t=a style="width:100px;height:100px;"><div t=b style="columns:2;column-height:25px;column-wrap:wrap;gap:0;"><div t=c style="height:160px;"></div></div></div>
            ,
            .browser = "a=0,0,100,100 | b=0,0,100,100 | c=0,0,50,25 + 50,0,50,25 + 0,25,50,25 + 50,25,50,25 + 0,50,50,25 + 50,50,50,25 + 0,75,50,5 + 50,75,50,5",
        },
        .{
            .what = "column-height-015: Unused space in last row, column-fill:auto",
            .page =
            \\<div t=a style="width:100px;height:100px;"><div t=b style="columns:2;column-height:25px;column-wrap:wrap;gap:0;column-fill:auto;"><div t=c style="height:160px;"></div></div></div>
            ,
            .browser = "a=0,0,100,100 | b=0,0,100,100 | c=0,0,50,25 + 50,0,50,25 + 0,25,50,25 + 50,25,50,25 + 0,50,50,25 + 50,50,50,25 + 0,75,50,10",
        },
        .{
            .what = "column-height-016: Unused space in rows due to forced breaks",
            .page =
            \\<div t=a style="width:100px;height:100px;"><div t=b style="columns:2;column-height:25px;column-wrap:wrap;gap:0;"><div t=c style="height:1px;break-after:column;"></div><div t=d style="height:1px;break-after:column;"></div><div t=e style="height:1px;break-after:column;"></div><div t=f style="height:1px;break-after:column;"></div><div t=g style="height:1px;break-after:column;"></div><div t=h style="height:1px;break-after:column;"></div><div t=i style="height:1px;break-after:column;"></div><div t=j style="height:1px;break-after:column;"></div></div></div>
            ,
            .browser = "a=0,0,100,100 | b=0,0,100,100 | c=0,0,50,1 | d=50,0,50,1 | e=0,25,50,1 | f=50,25,50,1 | g=0,50,50,1 | h=50,50,50,1 | i=0,75,50,1 | j=50,75,50,1",
        },
        .{
            .what = "column-height-017: Spanner that protrudes into row gap",
            .page =
            \\<div t=a style="position:relative;width:100px;height:100px;"><div t=b style="columns:2;column-height:40px;column-wrap:wrap;gap:20px 0;"><div t=c style="column-span:all;height:50px;"></div><div t=d style="height:80px;"></div></div><div t=e style="position:absolute;top:50px;width:100%;height:10px;"></div></div>
            ,
            .browser = "a=0,0,100,100 | b=0,0,100,100 | c=0,0,100,50 | d=0,60,50,40 + 50,60,50,40 | e=0,50,100,10",
        },
        .{
            .what = "column-height-018: Spanner that is moved to next row and protrudes into row gap",
            .page =
            \\<div t=a style="position:relative;width:100px;height:100px;"><div t=b style="columns:2;column-height:20px;column-wrap:wrap;gap:10px 0;"><div t=c style="height:20px;"></div><div t=d style="column-span:all;height:25px;"></div><div t=e style="height:60px;"></div></div><div t=f style="position:absolute;top:10px;width:100%;height:20px;"></div><div t=g style="position:absolute;top:55px;width:100%;height:5px;"></div><div t=h style="position:absolute;top:80px;width:100%;height:10px;"></div></div>
            ,
            .browser = "a=0,0,100,100 | b=0,0,100,110 | c=0,0,50,10 + 50,0,50,10 | d=0,30,100,25 | e=0,60,50,20 + 50,60,50,20 + 0,90,50,10 + 50,90,50,10 | f=0,10,100,20 | g=0,55,100,5 | h=0,80,100,10",
        },
        .{
            .what = "column-height-019: Spanner taking up several rows",
            .page =
            \\<div t=a style="position:relative;width:100px;height:100px;"><div t=b style="columns:2;column-height:5px;column-wrap:wrap;gap:5px 0;"><div t=c style="column-span:all;height:85px;"></div><div t=d style="height:10px;"></div></div><div t=e style="position:absolute;top:85px;width:100%;height:5px;"></div><div t=f style="position:absolute;top:95px;width:100%;height:5px;"></div></div>
            ,
            .browser = "a=0,0,100,100 | b=0,0,100,95 | c=0,0,100,85 | d=0,90,50,5 + 50,90,50,5 | e=0,85,100,5 | f=0,95,100,5",
        },
        .{
            .what = "column-height-020: Column balancing, auto block-size, specified column-height",
            .page =
            \\<div t=a style="position:relative;width:100px;height:100px;"><div t=b style="columns:2;column-height:20px;column-wrap:wrap;gap:10px 0;"><div t=c style="height:50px;"></div><div t=d style="column-span:all;height:10px;"></div><div t=e style="height:70px;"></div></div><div t=f style="position:absolute;top:20px;width:100%;height:10px;"></div><div t=g style="position:absolute;top:50px;width:100%;height:10px;"></div><div t=h style="position:absolute;top:80px;width:100%;height:10px;"></div></div>
            ,
            .browser = "a=0,0,100,100 | b=0,0,100,110 | c=0,0,50,20 + 50,0,50,20 + 0,30,50,5 + 50,30,50,5 | d=0,35,100,10 | e=0,45,50,5 + 50,45,50,5 + 0,60,50,20 + 50,60,50,20 + 0,90,50,10 + 50,90,50,10 | f=0,20,100,10 | g=0,50,100,10 | h=0,80,100,10",
        },
        .{
            .what = "column-height-021: column-height: 0",
            .page =
            \\<div t=a style="position:relative;columns:2 / 0;width:100px;gap:99px 0;column-fill:auto;"><div t=b style="height:4px;"></div><div t=c style="position:absolute;top:1px;left:0;width:100%;height:98px;"></div></div>
            ,
            .browser = "a=0,0,100,99 | b=0,0,50,1 + 50,0,50,1 + 0,99,50,1 + 50,99,50,1 | c=0,1,100,98",
        },
        .{
            .what = "column-height-022: column-height: 0",
            .page =
            \\<div t=a style="position:relative;columns:2 / 0;padding-bottom:1px;border-bottom:1px solid green;width:100px;gap:49px 0;column-fill:auto;"><div t=b style="height:6px;"></div><div t=c style="position:absolute;top:1px;left:0;width:100%;height:48px;"></div><div t=d style="position:absolute;top:50px;left:0;width:100%;height:48px;"></div></div>
            ,
            .browser = "a=0,0,100,100 | b=0,0,50,1 + 50,0,50,1 + 0,49,50,1 + 50,49,50,1 + 0,98,50,1 + 50,98,50,1 | c=0,1,100,48 | d=0,50,100,48",
        },
        .{
            .what = "column-height-023: column-height: 0",
            .page =
            \\<div t=a style="columns:2 / 0;width:100px;gap:20px 0;column-fill:auto;"><div t=b style="contain:size;height:20px;"></div><div t=c style="contain:size;height:20px;"></div><div t=d style="contain:size;height:20px;"></div><div t=e style="contain:size;height:20px;"></div><div t=f style="contain:size;height:20px;"></div><div t=g style="contain:size;height:20px;"></div><div t=h style="contain:size;height:20px;"></div><div t=i style="contain:size;height:20px;"></div><div t=j style="contain:size;height:20px;"></div><div t=k style="contain:size;height:20px;"></div></div>
            ,
            .browser = "a=0,0,100,80 | b=0,0,50,20 | c=50,0,50,20 | d=0,20,50,20 | e=50,20,50,20 | f=0,40,50,20 | g=50,40,50,20 | h=0,60,50,20 | i=50,60,50,20 | j=0,80,50,20 | k=50,80,50,20",
        },
        .{
            .what = "column-height-024: Column balancing, specified column-height, unused space",
            .page =
            \\<div t=a style="width:100px;height:100px;"><div t=b style="columns:2;column-height:20px;column-wrap:wrap;gap:5px 0;"><div t=c><div t=d style="break-before:column;height:1px;"></div><div t=e style="break-before:column;height:1px;"></div><div t=f style="break-before:column;height:1px;"></div><div t=g style="break-before:column;height:1px;"></div><div t=h style="break-before:column;height:1px;"></div><div t=i style="break-before:column;height:1px;"></div><div t=j style="break-before:column;height:1px;"></div><div t=k style="break-before:column;height:1px;"></div><div t=l style="break-before:column;height:40px;"></div></div></div></div>
            ,
            .browser = "a=0,0,100,100 | b=0,0,100,120 | c=0,0,50,1 + 50,0,50,1 + 0,25,50,1 + 50,25,50,1 + 0,50,50,1 + 50,50,50,1 + 0,75,50,1 + 50,75,50,1 + 0,100,50,20 + 50,100,50,20 | d=0,0,50,1 | e=50,0,50,1 | f=0,25,50,1 | g=50,25,50,1 | h=0,50,50,1 | i=50,50,50,1 | j=0,75,50,1 | k=50,75,50,1 | l=0,100,50,20 + 50,100,50,20",
        },
        .{
            .what = "column-height-030: Non-wrapping, balanced, with column-height",
            .page =
            \\<div t=a style="width:100px;height:100px;"><div t=b style="columns:2;column-wrap:nowrap;column-fill:balance;gap:0;width:50%;column-height:100px;"><div t=c style="height:400px;"></div></div></div>
            ,
            .browser = "a=0,0,100,100 | b=0,0,50,100 | c=0,0,25,100 + 25,0,25,100 + 50,0,25,100 + 75,0,25,100",
        },
        .{
            .what = "column-wrap-no-constraints-001: Auto height, column balancing, and column-wrap:wrap",
            .page =
            \\<div t=a style="width:100px;height:100px;"><div t=b style="columns:2;gap:20px 0;column-wrap:wrap;"><div t=c style="height:200px;"></div></div></div>
            ,
            .browser = "a=0,0,100,100 | b=0,0,100,100 | c=0,0,50,100 + 50,0,50,100",
        },
        .{
            .what = "column-wrap-no-constraints-002: Auto height, column balancing, and column-wrap:wrap, forced breaks",
            .page =
            \\<div t=a style="position:relative;width:100px;height:100px;"><div t=b style="columns:2;gap:10px 0;column-wrap:wrap;"><div t=c style="break-after:column;height:20px;"></div><div t=d style="break-after:column;height:20px;"></div><div t=e style="break-after:column;height:50px;"></div><div t=f style="break-after:column;height:50px;"></div><div t=g style="break-after:column;height:10px;"></div><div t=h style="break-after:column;height:10px;"></div></div><div t=i style="position:absolute;top:20px;width:100%;height:10px;"></div><div t=j style="position:absolute;top:80px;width:100%;height:10px;"></div></div>
            ,
            .browser = "a=0,0,100,100 | b=0,0,100,100 | c=0,0,50,20 | d=50,0,50,20 | e=0,30,50,50 | f=50,30,50,50 | g=0,90,50,10 | h=50,90,50,10 | i=0,20,100,10 | j=0,80,100,10",
        },
        .{
            .what = "the page of the issue",
            .page =
            \\<div t=c style="columns:2;column-height:50px;column-gap:0;width:200px"><p t=a style="margin:0;height:50px"></p><p t=b style="margin:0;height:50px"></p><p t=d style="margin:0;height:50px"></p></div>
            ,
            .browser = "c=0,0,200,110 | a=0,0,100,50 | b=100,0,100,50 | d=0,60,100,25 + 100,60,100,25",
        },
        .{
            .what = "without a gap",
            .page =
            \\<div t=c style="columns:2;column-height:50px;gap:0;width:200px"><p t=a style="margin:0;height:50px"></p><p t=b style="margin:0;height:50px"></p><p t=d style="margin:0;height:50px"></p></div>
            ,
            .browser = "c=0,0,200,100 | a=0,0,100,50 | b=100,0,100,50 | d=0,50,100,25 + 100,50,100,25",
        },
        .{
            .what = "lines",
            .page =
            \\<div t=c style="columns:2;column-height:30px;width:200px">XX XX XX XX XX XX XX XX XX XX XX XX XX XX XX XX XX XX XX XX XX XX XX XX XX XX XX<span t=s>XX</span></div>
            ,
            .browser = "c=0,0,200,70 | s=125,50,20,10",
        },
        .{
            .what = "nowrap",
            .page =
            \\<div t=c style="columns:2;column-height:30px;column-wrap:nowrap;width:200px"><p t=a style="margin:0;height:150px"></p></div>
            ,
            .browser = "c=0,0,200,30 | a=0,0,95,30 + 105,0,95,30 + 210,0,95,30 + 315,0,95,30 + 420,0,95,30",
        },
        .{
            .what = "wrap with a height alone",
            .page =
            \\<div t=c style="columns:2;column-wrap:wrap;height:30px;width:200px"><p t=a style="margin:0;height:150px"></p></div>
            ,
            .browser = "c=0,0,200,30 | a=0,0,95,30 + 105,0,95,30 + 0,40,95,30 + 105,40,95,30 + 0,80,95,15 + 105,80,95,15",
        },
        .{
            .what = "wrap with a largest height alone",
            .page =
            \\<div t=c style="columns:2;column-wrap:wrap;max-height:30px;width:200px"><p t=a style="margin:0;height:150px"></p></div>
            ,
            .browser = "c=0,0,200,30 | a=0,0,95,30 + 105,0,95,30 + 0,40,95,30 + 105,40,95,30 + 0,80,95,15 + 105,80,95,15",
        },
        .{
            .what = "wrap alone",
            .page =
            \\<div t=c style="columns:2;column-wrap:wrap;width:200px"><p t=a style="margin:0;height:150px"></p></div>
            ,
            .browser = "c=0,0,200,75 | a=0,0,95,75 + 105,0,95,75",
        },
        .{
            .what = "with a height too",
            .page =
            \\<div t=c style="columns:2;column-height:30px;height:100px;width:200px"><p t=a style="margin:0;height:150px"></p></div>
            ,
            .browser = "c=0,0,200,100 | a=0,0,95,30 + 105,0,95,30 + 0,40,95,30 + 105,40,95,30 + 0,80,95,15 + 105,80,95,15",
        },
        .{
            .what = "with a height less than one column",
            .page =
            \\<div t=c style="columns:2;column-height:30px;height:20px;width:200px"><p t=a style="margin:0;height:150px"></p></div>
            ,
            // (Chrome has rows of 20 px. "The height of each column is defined by the column-height property", 3.)
            .browser = "c=0,0,200,20 | a=0,0,95,30 + 105,0,95,30 + 0,40,95,30 + 105,40,95,30 + 0,80,95,15 + 105,80,95,15",
        },
        .{
            .what = "with a largest height",
            .page =
            \\<div t=c style="columns:2;column-height:30px;max-height:50px;width:200px"><p t=a style="margin:0;height:150px"></p></div>
            ,
            .browser = "c=0,0,200,50 | a=0,0,95,30 + 105,0,95,30 + 0,40,95,30 + 105,40,95,30 + 0,80,95,15 + 105,80,95,15",
        },
        .{
            .what = "with a least height",
            .page =
            \\<div t=c style="columns:2;column-height:30px;min-height:120px;width:200px"><p t=a style="margin:0;height:100px"></p></div>
            ,
            .browser = "c=0,0,200,120 | a=0,0,95,30 + 105,0,95,30 + 0,40,95,20 + 105,40,95,20",
        },
        .{
            .what = "less than one row",
            .page =
            \\<div t=c style="columns:2;column-height:30px;width:200px"><p t=a style="margin:0;height:10px"></p></div>
            ,
            .browser = "c=0,0,200,30 | a=0,0,95,5 + 105,0,95,5",
        },
        .{
            .what = "nothing in it",
            .page =
            \\<div t=c style="columns:2;column-height:30px;width:200px"></div>
            ,
            .browser = "c=0,0,200,0",
        },
        .{
            .what = "columns of no height",
            .page =
            \\<div t=c style="columns:2;column-height:0;width:200px"><p t=a style="margin:0;height:3px"></p></div>
            ,
            .browser = "c=0,0,200,10 | a=0,0,95,1 + 105,0,95,1 + 0,10,95,1",
        },
        .{
            .what = "column-height alone",
            .page =
            \\<div t=c style="column-height:30px;width:200px"><p t=a style="margin:0;height:80px"></p></div>
            ,
            .browser = "c=0,0,200,110 | a=0,0,200,30 + 0,40,200,30 + 0,80,200,20",
        },
        .{
            .what = "column-wrap alone, with a height",
            .page =
            \\<div t=c style="column-wrap:wrap;height:30px;width:200px"><p t=a style="margin:0;height:80px"></p></div>
            ,
            .browser = "c=0,0,200,30 | a=0,0,200,80",
        },
        .{
            .what = "a thing higher than its column",
            .page =
            \\<div t=c style="columns:2;column-height:30px;width:200px"><p t=a style="margin:0;height:40px;break-inside:avoid"></p><p t=b style="margin:0;height:40px"></p></div>
            ,
            .browser = "c=0,0,200,70 | a=0,0,95,30 + 105,0,95,10 | b=105,10,95,20 + 0,40,95,10 + 105,40,95,10",
        },
        .{
            .what = "a positioned box in the second row",
            .page =
            \\<div t=c style="columns:2;column-height:30px;width:200px"><div t=a style="position:relative;height:80px"><i t=p style="position:absolute;top:70px;left:5px;width:10px;height:10px"></i></div></div>
            ,
            .browser = "c=0,0,200,70 | a=0,0,95,30 + 105,0,95,30 + 0,40,95,10 + 105,40,95,10 | p=110,40,10,10",
        },
        .{
            .what = "one of the container",
            .page =
            \\<div t=c style="columns:2;column-height:30px;width:200px;position:relative"><div t=a style="height:80px"></div><i t=p style="position:absolute;top:35px;left:5px;width:10px;height:10px"></i></div>
            ,
            .browser = "c=0,0,200,70 | a=0,0,95,30 + 105,0,95,30 + 0,40,95,10 + 105,40,95,10 | p=5,35,10,10",
        },
        .{
            .what = "a float",
            .page =
            \\<div t=c style="columns:2;column-height:30px;width:200px"><div t=f style="float:left;width:20px;height:100px"></div><p t=a style="margin:0;height:100px"></p></div>
            ,
            .browser = "c=0,0,200,70 | f=0,0,20,30 + 105,0,20,30 + 0,40,20,20 + 105,40,20,20 | a=0,0,95,30 + 105,0,95,30 + 0,40,95,20 + 105,40,95,20",
        },
        .{
            .what = "from the right",
            .page =
            \\<div t=c style="columns:2;column-height:30px;width:200px;direction:rtl"><p t=a style="margin:0;height:100px"></p></div>
            ,
            .browser = "c=0,0,200,70 | a=105,0,95,30 + 0,0,95,30 + 105,40,95,20 + 0,40,95,20",
        },
        .{
            .what = "filled one after the other",
            .page =
            \\<div t=c style="columns:2;column-height:30px;width:200px;column-fill:auto"><p t=a style="margin:0;height:80px"></p></div>
            ,
            .browser = "c=0,0,200,70 | a=0,0,95,30 + 105,0,95,30 + 0,40,95,20",
        },
        .{
            .what = "a box across",
            .page =
            \\<div t=c style="columns:2;column-height:30px;width:200px"><p t=a style="margin:0;height:80px"></p><h1 t=h style="margin:0;column-span:all;height:10px"></h1><p t=b style="margin:0;height:80px"></p></div>
            ,
            .browser = "c=0,0,200,110 | a=0,0,95,30 + 105,0,95,30 + 0,40,95,10 + 105,40,95,10 | h=0,50,200,10 | b=0,60,95,10 + 105,60,95,10 + 0,80,95,30 + 105,80,95,30",
        },
        .{
            .what = "a box across, higher than a row",
            .page =
            \\<div t=c style="columns:2;column-height:30px;width:200px"><p t=a style="margin:0;height:20px"></p><h1 t=h style="margin:0;column-span:all;height:50px"></h1><p t=b style="margin:0;height:20px"></p></div>
            ,
            .browser = "c=0,0,200,110 | a=0,0,95,10 + 105,0,95,10 | h=0,40,200,50 | b=0,90,95,10 + 105,90,95,10",
        },
        .{
            .what = "another one in it",
            .page =
            \\<div t=c style="columns:2;column-height:30px;width:200px"><div t=i style="columns:2"><p t=a style="margin:0;height:200px"></p></div></div>
            ,
            .browser = "c=0,0,200,70 | i=0,0,95,30 + 105,0,95,30 + 0,40,95,20 + 105,40,95,20 | a=0,0,42.5,30 + 52.5,0,42.5,30 + 105,0,42.5,30 + 157.5,0,42.5,30 + 0,40,42.5,20 + 52.5,40,42.5,20 + 105,40,42.5,20 + 157.5,40,42.5,20",
        },
        .{
            .what = "a gap in percent",
            .page =
            \\<div t=c style="columns:2;column-height:30px;row-gap:50%;width:200px"><p t=a style="margin:0;height:100px"></p></div>
            ,
            .browser = "c=0,0,200,60 | a=0,0,95,30 + 105,0,95,30 + 0,30,95,20 + 105,30,95,20",
        },
        .{
            .what = "a gap in percent of a height",
            .page =
            \\<div t=c style="columns:2;column-height:30px;row-gap:50%;height:100px;width:200px"><p t=a style="margin:0;height:100px"></p></div>
            ,
            .browser = "c=0,0,200,100 | a=0,0,95,30 + 105,0,95,30 + 0,80,95,20 + 105,80,95,20",
        },
        .{
            .what = "breaks that are asked for",
            .page =
            \\<div t=c style="columns:2;column-height:30px;width:200px"><p t=a style="margin:0;break-after:column;height:5px"></p><p t=b style="margin:0;break-after:column;height:5px"></p><p t=d style="margin:0;height:5px"></p></div>
            ,
            .browser = "c=0,0,200,70 | a=0,0,95,5 | b=105,0,95,5 | d=0,40,95,2.5 + 105,40,95,2.5",
        },
        .{
            .what = "a fieldset",
            .page =
            \\<fieldset t=c style="columns:2;column-height:30px;width:200px;margin:0;border:2px solid;padding:3px"><p t=a style="margin:0;height:100px"></p></fieldset>
            ,
            .browser = "c=0,0,210,80 | a=5,5,95,30 + 110,5,95,30 + 5,45,95,20 + 110,45,95,20",
        },
        .{
            .what = "with a frame",
            .page =
            \\<div t=c style="columns:2;column-height:30px;width:200px;border:3px solid;padding:5px"><p t=a style="margin:0;height:100px"></p></div>
            ,
            .browser = "c=0,0,216,86 | a=8,8,95,30 + 113,8,95,30 + 8,48,95,20 + 113,48,95,20",
        },
    });
}

test "a box across rows of columns, and rows of no height, in other containers and around tables and items (CSS Multicol 2 4.2, 4.4; GitHub #1602)" {
    try test_page.expectPieces(&.{
        .{
            .what = "a box across, without a height",
            .page =
            \\<div t=c style="columns:2;column-gap:0;row-gap:10px;width:200px;column-wrap:wrap"><p t=a style="margin:0;height:20px;break-after:column"></p><p t=b style="margin:0;height:10px;break-after:column"></p><p t=d style="margin:0;height:30px"></p><h1 t=h style="margin:0;column-span:all;height:7px"></h1><p t=e style="margin:0;height:20px"></p></div>
            ,
            .browser = "c=0,0,200,62 | a=0,0,100,20 | b=100,0,100,10 | d=0,30,100,15 + 100,30,100,15 | h=0,45,200,7 | e=0,52,100,10 + 100,52,100,10",
        },
        .{
            .what = "below one",
            .page =
            \\<div t=c style="columns:2;column-gap:0;row-gap:10px;width:200px;column-wrap:wrap"><h1 t=h style="margin:0;column-span:all;height:7px"></h1><p t=a style="margin:0;height:20px;break-after:column"></p><p t=b style="margin:0;height:10px;break-after:column"></p><p t=d style="margin:0;height:30px;break-after:column"></p><p t=e style="margin:0;height:20px;break-after:column"></p><p t=f style="margin:0;height:9px"></p></div>
            ,
            .browser = "c=0,0,200,81.5 | h=0,0,200,7 | a=0,7,100,20 | b=100,7,100,10 | d=0,37,100,30 | e=100,37,100,20 | f=0,77,100,4.5 + 100,77,100,4.5",
        },
        .{
            .what = "filled one after the other, without a height",
            .page =
            \\<div t=c style="columns:2;column-gap:0;row-gap:10px;width:200px;column-wrap:wrap;column-fill:auto"><p t=a style="margin:0;height:20px;break-after:column"></p><p t=b style="margin:0;height:10px;break-after:column"></p><p t=d style="margin:0;height:30px"></p></div>
            ,
            .browser = "c=0,0,200,60 | a=0,0,100,20 | b=100,0,100,10 | d=0,30,100,30",
        },
        .{
            .what = "a box across that ends with its row",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;column-height:30px;column-fill:auto;gap:0"><p t=a style="margin:0;height:20px"></p><h1 t=h style="margin:0;column-span:all;height:10px"></h1><p t=b style="margin:0;height:50px"></p></div>
            ,
            .browser = "c=0,0,200,60 | a=0,0,100,10 + 100,0,100,10 | h=0,10,200,10 | b=0,20,100,10 + 100,20,100,10 + 0,30,100,30",
        },
        .{
            .what = "a box across alone, higher than two rows",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;column-height:30px"><h1 t=h style="margin:0;column-span:all;height:80px"></h1></div>
            ,
            .browser = "c=0,0,200,80 | h=0,0,200,80",
        },
        .{
            .what = "a box across with margins",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;column-height:30px"><p t=a style="margin:0;height:100px"></p><h1 t=h style="margin:10px 0;column-span:all;height:10px"></h1><p t=b style="margin:0;height:20px"></p></div>
            ,
            .browser = "c=0,0,200,150 | a=0,0,100,30 + 100,0,100,30 + 0,40,100,20 + 100,40,100,20 | h=0,90,200,10 | b=0,120,100,10 + 100,120,100,10",
        },
        .{
            .what = "without a height, in the columns of another",
            .page =
            \\<div style="columns:2;column-gap:0;width:400px;height:60px;column-fill:auto"><div style="height:20px"></div><div t=i style="columns:2;column-wrap:wrap;column-gap:0;row-gap:10px"><p t=a style="margin:0;height:20px;break-after:column"></p><p t=b style="margin:0;height:10px;break-after:column"></p><p t=d style="margin:0;height:10px"></p></div></div>
            ,
            // (In Chrome the second row goes on in the next column of the other container, though it has room in this one: 5 px of 10.)
            .browser = "i=0,20,200,35 | a=0,20,100,20 | b=100,20,100,10 | d=0,50,100,5 + 100,50,100,5",
        },
        .{
            .what = "below something, in the columns of another",
            .page =
            \\<div style="columns:2;column-gap:0;width:400px;height:60px;column-fill:auto"><div style="height:20px"></div><div t=i style="columns:2;column-height:30px;column-gap:0;row-gap:10px"><p t=a style="margin:0;height:200px"></p></div></div>
            ,
            .browser = "i=0,20,200,40 + 200,0,200,60 + 400,0,200,60 + 600,0,200,30 | a=0,20,100,30 + 100,20,100,30 + 200,0,100,30 + 300,0,100,30 + 400,0,100,30 + 500,0,100,30 + 600,0,100,10 + 700,0,100,10",
        },
        .{
            .what = "in columns of no height",
            .page =
            \\<div style="columns:2;column-gap:0;width:400px"><div t=i style="columns:2;column-height:30px;column-gap:0;row-gap:10px"><p t=a style="margin:0;height:200px"></p></div></div>
            ,
            .browser = "i=0,0,200,75 + 200,0,200,70 | a=0,0,100,30 + 100,0,100,30 + 0,40,100,30 + 100,40,100,30 + 200,0,100,30 + 300,0,100,30 + 200,40,100,10 + 300,40,100,10",
        },
        .{
            .what = "a flex container",
            .page =
            \\<div t=c style="columns:2;column-height:30px;column-gap:0;width:200px"><div t=f style="display:flex"><div t=a style="height:100px;width:20px"></div><div t=b style="height:50px;width:20px"></div></div></div>
            ,
            .browser = "c=0,0,200,70 | f=0,0,100,30 + 100,0,100,30 + 0,40,100,20 + 100,40,100,20 | a=0,0,20,30 + 100,0,20,30 + 0,40,20,20 + 100,40,20,20 | b=20,0,20,30 + 120,0,20,20",
        },
        .{
            .what = "a box across at the end, in the middle of a row",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;column-height:30px"><p t=a style="margin:0;height:20px;"></p><h1 t=h style="margin:0;column-span:all;height:10px"></h1></div>
            ,
            .browser = "c=0,0,200,30 | a=0,0,100,10 + 100,0,100,10 | h=0,10,200,10",
        },
        .{
            .what = "one that ends with the row",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;column-height:30px"><p t=a style="margin:0;height:40px;"></p><h1 t=h style="margin:0;column-span:all;height:10px"></h1></div>
            ,
            .browser = "c=0,0,200,30 | a=0,0,100,20 + 100,0,100,20 | h=0,20,200,10",
        },
        .{
            .what = "one that ends in the gap",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;column-height:30px"><h1 t=h style="margin:0;column-span:all;height:35px"></h1></div>
            ,
            // (In Chrome the container is 30 px high, and what comes behind it stands over the end of the box.)
            .browser = "c=0,0,200,35 | h=0,0,200,35",
        },
        .{
            .what = "one with a margin below that is higher than a row",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;column-height:30px"><h1 t=h style="margin:0 0 50px;column-span:all;height:10px"></h1><p t=a style="margin:0;height:20px;"></p></div>
            ,
            .browser = "c=0,0,200,70 | h=0,0,200,10 | a=0,60,100,10 + 100,60,100,10",
        },
        .{
            .what = "three one below the other",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;column-height:30px"><h1 t=h style="margin:0;column-span:all;height:10px"></h1><h1 t=i style="margin:0;column-span:all;height:15px"></h1><h1 t=j style="margin:0;column-span:all;height:10px"></h1><p t=a style="margin:0;height:20px;"></p></div>
            ,
            .browser = "c=0,0,200,70 | h=0,0,200,10 | i=0,10,200,15 | j=0,40,200,10 | a=0,50,100,10 + 100,50,100,10",
        },
        .{
            .what = "two with margins",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;column-height:30px"><h1 t=h style="margin:0 0 5px;column-span:all;height:10px"></h1><h1 t=i style="margin:8px 0;column-span:all;height:15px"></h1><p t=a style="margin:0;height:20px;"></p></div>
            ,
            .browser = "c=0,0,200,110 | h=0,0,200,10 | i=0,48,200,15 | a=0,80,100,10 + 100,80,100,10",
        },
        .{
            .what = "one with negative margins",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;column-height:30px"><p t=a style="margin:0;height:20px;"></p><h1 t=h style="margin:-5px 0 -5px;column-span:all;height:10px"></h1><p t=b style="margin:0;height:20px;"></p></div>
            ,
            .browser = "c=0,0,200,30 | a=0,0,100,10 + 100,0,100,10 | h=0,5,200,10 | b=0,10,100,10 + 100,10,100,10",
        },
        .{
            .what = "filled one after the other, a box across",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;column-height:30px;column-fill:auto"><p t=a style="margin:0;height:100px;"></p><h1 t=h style="margin:0;column-span:all;height:10px"></h1><p t=b style="margin:0;height:20px;"></p></div>
            ,
            .browser = "c=0,0,200,110 | a=0,0,100,30 + 100,0,100,30 + 0,40,100,20 + 100,40,100,20 | h=0,60,200,10 | b=0,80,100,20",
        },
        .{
            .what = "a height, and a box across",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;column-height:30px;height:50px"><p t=a style="margin:0;height:20px;"></p><h1 t=h style="margin:0;column-span:all;height:10px"></h1><p t=b style="margin:0;height:200px;"></p></div>
            ,
            .browser = "c=0,0,200,50 | a=0,0,100,10 + 100,0,100,10 | h=0,10,200,10 | b=0,20,100,10 + 100,20,100,10 + 0,40,100,30 + 100,40,100,30 + 0,80,100,30 + 100,80,100,30 + 0,120,100,30 + 100,120,100,30",
        },
        .{
            .what = "a box across of no height",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;column-height:30px"><p t=a style="margin:0;height:20px;"></p><h1 t=h style="margin:0;column-span:all;height:0"></h1><p t=b style="margin:0;height:20px;"></p></div>
            ,
            .browser = "c=0,0,200,30 | a=0,0,100,10 + 100,0,100,10 | h=0,10,200,0 | b=0,10,100,10 + 100,10,100,10",
        },
        .{
            .what = "the same at the end of a row",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:200px;column-height:30px"><p t=a style="margin:0;height:60px;"></p><h1 t=h style="margin:0;column-span:all;height:0"></h1><p t=b style="margin:0;height:20px;"></p></div>
            ,
            .browser = "c=0,0,200,70 | a=0,0,100,30 + 100,0,100,30 | h=0,30,200,0 | b=0,40,100,10 + 100,40,100,10",
        },
        .{
            .what = "a table",
            .page =
            \\<div t=c style="columns:2;column-height:30px;column-gap:0;width:200px"><table t=f style="border-spacing:0"><tr><td t=a style="padding:0;height:20px;width:20px"></td></tr><tr><td t=b style="padding:0;height:20px"></td></tr><tr><td t=d style="padding:0;height:20px"></td></tr><tr><td t=e style="padding:0;height:20px"></td></tr></table></div>
            ,
            .browser = "c=0,0,200,70 | f=0,0,20,30 + 100,0,20,30 + 0,40,20,10 + 100,40,20,10 | a=0,0,20,20 | b=0,20,20,10 + 100,0,20,10 | d=100,10,20,20 | e=0,40,20,10 + 100,40,20,10",
        },
    });
}

test "rows of columns in the columns of another container: what has no room below goes on in the next one (CSS Multicol 2 4.4; GitHub #1602)" {
    try test_page.expectPieces(&.{
        .{
            .what = "column-height-007: column-height and column-wrap in inner multicol, nested multicol, room for one row",
            .page =
            \\<div t=a style="position:relative;width:100px;height:100px;"><div t=b style="columns:2;column-fill:auto;height:150px;gap:0;"><div t=c style="columns:2;column-fill:auto;column-height:100px;column-wrap:wrap;gap:10px 0;"><div t=d style="height:360px;"></div></div></div><div t=e style="position:absolute;top:60px;right:0;width:25px;height:40px;"></div></div>
            ,
            .browser = "a=0,0,100,100 | b=0,0,100,150 | c=0,0,50,150 + 50,0,50,100 | d=0,0,25,100 + 25,0,25,100 + 50,0,25,100 + 75,0,25,60 | e=75,60,25,40",
        },
        .{
            .what = "column-height-025: column-height and column-wrap in inner multicol, nested multicol, not enough room for one row",
            .page =
            \\<div t=a style="position:relative;width:100px;height:100px;"><div t=b style="columns:5;column-fill:auto;height:100px;gap:13px 0;"><div t=c style="columns:2;column-fill:auto;column-height:350px;column-wrap:wrap;gap:13px 0;"><div t=d style="height:900px;"></div></div></div><div t=e style="position:absolute;top:50px;left:60px;width:20px;height:50px;"></div></div>
            ,
            .browser = "a=0,0,100,100 | b=0,0,100,100 | c=0,0,20,100 + 20,0,20,100 + 40,0,20,100 + 60,0,20,100 + 80,0,20,100 | d=0,0,10,100 + 10,0,10,100 + 20,0,10,100 + 30,0,10,100 + 40,0,10,100 + 50,0,10,100 + 60,0,10,50 + 70,0,10,50 + 80,0,10,100 + 90,0,10,100 | e=60,50,20,50",
        },
        .{
            .what = "column-height-026: column-height and column-wrap in inner multicol, nested multicol, room for exactly four rows",
            .page =
            \\<div t=a style="width:100px;height:100px;"><div t=b style="columns:2;column-fill:auto;height:100px;gap:0;"><div t=c style="columns:2;column-fill:auto;column-height:25px;column-wrap:wrap;gap:0;"><div t=d style="height:400px;"></div></div></div></div>
            ,
            .browser = "a=0,0,100,100 | b=0,0,100,100 | c=0,0,50,100 + 50,0,50,100 | d=0,0,25,25 + 25,0,25,25 + 0,25,25,25 + 25,25,25,25 + 0,50,25,25 + 25,50,25,25 + 0,75,25,25 + 25,75,25,25 + 50,0,25,25 + 75,0,25,25 + 50,25,25,25 + 75,25,25,25 + 50,50,25,25 + 75,50,25,25 + 50,75,25,25 + 75,75,25,25",
        },
        .{
            .what = "column-height-027: column-height and column-wrap in inner multicol, nested multicol, room for three rows and parts of the gap after",
            .page =
            \\<div t=a style="position:relative;width:100px;height:100px;"><div t=b style="columns:2;column-fill:auto;height:100px;gap:0;"><div t=c style="columns:2;column-fill:auto;column-height:25px;column-wrap:wrap;gap:10px 0;"><div t=d style="height:300px;"></div></div></div><div t=e style="position:absolute;top:25px;left:0;width:100px;height:10px;"></div><div t=f style="position:absolute;top:60px;left:0;width:100px;height:10px;"></div><div t=g style="position:absolute;top:95px;left:0;width:100px;height:5px;"></div></div>
            ,
            .browser = "a=0,0,100,100 | b=0,0,100,100 | c=0,0,50,100 + 50,0,50,95 | d=0,0,25,25 + 25,0,25,25 + 0,35,25,25 + 25,35,25,25 + 0,70,25,25 + 25,70,25,25 + 50,0,25,25 + 75,0,25,25 + 50,35,25,25 + 75,35,25,25 + 50,70,25,25 + 75,70,25,25 | e=0,25,100,10 | f=0,60,100,10 | g=0,95,100,5",
        },
        .{
            .what = "column-height-028: column-height and column-wrap in inner multicol, nested multicol, room for three rows and then some",
            .page =
            \\<div t=a style="position:relative;width:100px;height:100px;"><div t=b style="columns:2;column-fill:auto;height:100px;gap:0;"><div t=c style="columns:2;column-fill:auto;column-height:20px;column-wrap:wrap;gap:10px 0;"><div t=d style="height:240px;"></div></div></div><div t=e style="position:absolute;top:20px;left:0;width:100px;height:10px;"></div><div t=f style="position:absolute;top:50px;left:0;width:100px;height:10px;"></div><div t=g style="position:absolute;top:80px;left:0;width:100px;height:20px;"></div></div>
            ,
            .browser = "a=0,0,100,100 | b=0,0,100,100 | c=0,0,50,100 + 50,0,50,80 | d=0,0,25,20 + 25,0,25,20 + 0,30,25,20 + 25,30,25,20 + 0,60,25,20 + 25,60,25,20 + 50,0,25,20 + 75,0,25,20 + 50,30,25,20 + 75,30,25,20 + 50,60,25,20 + 75,60,25,20 | e=0,20,100,10 | f=0,50,100,10 | g=0,80,100,20",
        },
        .{
            .what = "column-height-029: column-height and column-wrap in inner multicol, nested multicol, column spanner",
            .page =
            \\<div t=a style="position:relative;width:100px;height:100px;"><div t=b style="columns:2;column-fill:auto;height:100px;gap:0;"><div t=c style="columns:2;column-fill:auto;column-height:60px;column-wrap:wrap;gap:13px 0;"><div t=d style="height:100px;"></div><div t=e style="column-span:all;height:20px;"></div><div t=f style="height:80px;"></div></div></div><div t=g style="position:absolute;top:50px;left:0;width:50px;height:50px;"></div><div t=h style="position:absolute;top:60px;left:50px;width:50px;height:40px;"></div></div>
            ,
            .browser = "a=0,0,100,100 | b=0,0,100,100 | c=0,0,50,100 + 50,0,50,60 | d=0,0,25,50 + 25,0,25,50 | e=50,0,50,20 | f=50,20,25,40 + 75,20,25,40 | g=0,50,50,50 | h=50,60,50,40",
        },
        .{
            .what = "in the columns of another",
            .page =
            \\<div t=c style="columns:2;column-gap:0;width:400px;height:100px;column-fill:auto"><div t=i style="columns:2;column-height:30px;column-gap:0"><p t=a style="margin:0;height:300px"></p></div></div>
            ,
            .browser = "c=0,0,400,100 | i=0,0,200,100 + 200,0,200,100 + 400,0,200,30 | a=0,0,100,30 + 100,0,100,30 + 0,40,100,30 + 100,40,100,30 + 200,0,100,30 + 300,0,100,30 + 200,40,100,30 + 300,40,100,30 + 400,0,100,30 + 500,0,100,30",
        },
    });
}

test "a table with a break in it is as high as what is in it, in columns that wrap in the columns of another container (GitHub #2306)" {
    // (Chrome 160. Safari 27.3 answers alike but where the outer columns are balanced, which it puts otherwise; Firefox 162 makes no break in a table.)
    try test_page.expectBrowser(&.{
        .{ .what = "two, wrap, table-header-group, XX", .page = "<div t=g style=\"position:relative;font-size:10px;line-height:1;width:800px;column-gap:0\"><div t=o style=\"columns:2;column-gap:0\"><div t=c style=\"columns:4;column-gap:0;column-wrap:wrap\"><div t=a><div t=b style=\"display:table-header-group\">S<div t=x style=\"break-before:column\">XX</div></div></div></div></div></div>", .browser = "g=0,0,800,10 | o=0,0,800,10 | c=0,0,400,10 | a=0,0,200,10 | b=0,0,120,10 | x=100,0,20,10" },
        .{ .what = "two, wrap, table-row, XX", .page = "<div t=g style=\"position:relative;font-size:10px;line-height:1;width:800px;column-gap:0\"><div t=o style=\"columns:2;column-gap:0\"><div t=c style=\"columns:4;column-gap:0;column-wrap:wrap\"><div t=a><div t=b style=\"display:table-row\">S<div t=x style=\"break-before:column\">XX</div></div></div></div></div></div>", .browser = "g=0,0,800,10 | o=0,0,800,10 | c=0,0,400,10 | a=0,0,200,10 | b=0,0,120,10 | x=100,0,20,10" },
        .{ .what = "two, wrap, table-cell, XX", .page = "<div t=g style=\"position:relative;font-size:10px;line-height:1;width:800px;column-gap:0\"><div t=o style=\"columns:2;column-gap:0\"><div t=c style=\"columns:4;column-gap:0;column-wrap:wrap\"><div t=a><div t=b style=\"display:table-cell\">S<div t=x style=\"break-before:column\">XX</div></div></div></div></div></div>", .browser = "g=0,0,800,10 | o=0,0,800,10 | c=0,0,400,10 | a=0,0,200,10 | b=0,0,120,10 | x=100,0,20,10" },
        .{ .what = "two, wrap, table, XX", .page = "<div t=g style=\"position:relative;font-size:10px;line-height:1;width:800px;column-gap:0\"><div t=o style=\"columns:2;column-gap:0\"><div t=c style=\"columns:4;column-gap:0;column-wrap:wrap\"><div t=a><div t=b style=\"display:table\">S<div t=x style=\"break-before:column\">XX</div></div></div></div></div></div>", .browser = "g=0,0,800,10 | o=0,0,800,10 | c=0,0,400,10 | a=0,0,200,10 | b=0,0,120,10 | x=100,0,20,10" },
        .{ .what = "two, wrap, block, XX", .page = "<div t=g style=\"position:relative;font-size:10px;line-height:1;width:800px;column-gap:0\"><div t=o style=\"columns:2;column-gap:0\"><div t=c style=\"columns:4;column-gap:0;column-wrap:wrap\"><div t=a><div t=b style=\"display:block\">S<div t=x style=\"break-before:column\">XX</div></div></div></div></div></div>", .browser = "g=0,0,800,10 | o=0,0,800,10 | c=0,0,400,10 | a=0,0,200,10 | b=0,0,200,10 | x=100,0,100,10" },
        .{ .what = "fill, wrap, table-row-group, XX", .page = "<div t=g style=\"position:relative;font-size:10px;line-height:1;width:800px;column-gap:0\"><div t=o style=\"columns:2;column-gap:0;height:50px;column-fill:auto\"><div t=c style=\"columns:4;column-gap:0;column-wrap:wrap\"><div t=a><div t=b style=\"display:table-row-group\">S<div t=x style=\"break-before:column\">XX</div></div></div></div></div></div>", .browser = "g=0,0,800,50 | o=0,0,800,50 | c=0,0,400,10 | a=0,0,200,10 | b=0,0,120,10 | x=100,0,20,10" },
        .{ .what = "none, wrap, table, XX", .page = "<div t=g style=\"position:relative;font-size:10px;line-height:1;width:800px;column-gap:0\"><div t=o style=\"\"><div t=c style=\"columns:4;column-gap:0;column-wrap:wrap\"><div t=a><div t=b style=\"display:table\">S<div t=x style=\"break-before:column\">XX</div></div></div></div></div></div>", .browser = "g=0,0,800,10 | o=0,0,800,10 | c=0,0,800,10 | a=0,0,400,10 | b=0,0,220,10 | x=200,0,20,10" },
    });
}
