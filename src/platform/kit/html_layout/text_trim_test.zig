//! `text-box-trim` (text_trim.zig) in Ahem at 10 px, whose letters go 8 px above the baseline and 2 below it: in a line of 20 px they have 5 px above them and 5 below.
//! Each answer is by the text of CSS Inline 3 6.2, and as in Chrome, Firefox and Safari (WPT css/css-inline/text-box-trim, whose pages these are made after).

const test_page = @import("test_page.zig");

test "the first and the last line of a block are trimmed to the edges of their letters (CSS Inline 3 6.2)" {
    try test_page.expectBrowser(&.{
        .{ .what = "nothing", .page = "<div t=a style=\"line-height:20px\">AA<br><span t=b>BB</span></div><div t=c>C</div>", .browser = "a=0,0,400,40 | b=0,25,20,10 | c=0,40,400,10" },
        .{ .what = "both", .page = "<div t=a style=\"line-height:20px;text-box-trim:trim-both\">AA<br><span t=b>BB</span></div><div t=c>C</div>", .browser = "a=0,0,400,30 | b=0,20,20,10 | c=0,30,400,10" },
        .{ .what = "the start", .page = "<div t=a style=\"line-height:20px;text-box-trim:trim-start\"><span t=b>BB</span></div>", .browser = "a=0,0,400,15 | b=0,0,20,10" },
        .{ .what = "the end", .page = "<div t=a style=\"line-height:20px;text-box-trim:trim-end\"><span t=b>BB</span></div>", .browser = "a=0,0,400,15 | b=0,5,20,10" },
        .{ .what = "to the baseline", .page = "<div t=a style=\"line-height:20px;text-box-trim:trim-both;text-box-edge:cap alphabetic\"><span t=b>BB</span></div>", .browser = "a=0,0,400,8 | b=0,0,20,10" },
        .{ .what = "a taller line", .page = "<div t=a style=\"line-height:20px;text-box-trim:trim-both\">A<span t=b style=\"font-size:20px\">B</span></div>", .browser = "a=0,0,400,10 | b=10,-8,20,20" },
        .{ .what = "a height of its own", .page = "<div t=a style=\"line-height:20px;text-box-trim:trim-both;height:50px\"><span t=b>BB</span></div>", .browser = "a=0,0,400,50 | b=0,0,20,10" },
        .{ .what = "its own frame", .page = "<div t=a style=\"line-height:20px;text-box-trim:trim-both;padding:3px;border:1px solid\"><span t=b>BB</span></div>", .browser = "a=0,0,400,18 | b=4,4,20,10" },
        .{ .what = "a line of nothing at its end", .page = "<div t=a style=\"line-height:20px;text-box-trim:trim-end\">AA<br><span></span></div>", .browser = "a=0,0,400,15" },
        // (The tops of its letters, 5 px from the middle of the line, are at the side where the block ends, and their baseline, 3 px from it, is where it begins.)
        .{ .what = "the end of lines that go to the right", .page = "<div t=a style=\"writing-mode:vertical-lr;height:50px;line-height:20px;text-box-trim:trim-end;text-box-edge:cap alphabetic\">AA</div>", .browser = "a=0,0,15,50" },
        .{ .what = "their start", .page = "<div t=a style=\"writing-mode:vertical-lr;height:50px;line-height:20px;text-box-trim:trim-start;text-box-edge:cap alphabetic\">AA</div>", .browser = "a=0,0,13,50" },
        .{ .what = "an inline-block is none of its blocks", .page = "<div t=a style=\"line-height:20px;text-box-trim:trim-both\"><span t=b style=\"display:inline-block\">B</span></div>", .browser = "a=0,0,400,10 | b=0,-5,10,20" },
    });
}

test "what is trimmed of a block is trimmed of the block that it begins or ends (CSS Inline 3 6.2)" {
    try test_page.expectBrowser(&.{
        .{ .what = "in one another", .page = "<div t=a style=\"line-height:20px;text-box-trim:trim-both\"><div t=b>AA</div><div t=c>BB</div><div t=d>CC</div></div>", .browser = "a=0,0,400,50 | b=0,0,400,15 | c=0,15,400,20 | d=0,35,400,15" },
        .{ .what = "over a margin", .page = "<div t=a style=\"line-height:20px;text-box-trim:trim-both\"><div t=b style=\"margin:4px 0\">AA</div></div>", .browser = "a=0,0,400,10 | b=0,0,400,10" },
        .{ .what = "not over a padding, nor over a border", .page = "<div t=a style=\"line-height:20px;text-box-trim:trim-both\"><div t=b style=\"padding-top:1px;border-bottom:1px solid\">AA</div></div>", .browser = "a=0,0,400,22 | b=0,0,400,22" },
        .{ .what = "by the edges of the innermost", .page = "<div t=a style=\"line-height:20px;text-box-trim:trim-end\"><div t=b style=\"text-box-edge:cap alphabetic\">AA</div></div>", .browser = "a=0,0,400,13 | b=0,0,400,13" },
        .{ .what = "a block in an inline box", .page = "<div t=a style=\"line-height:20px;text-box-trim:trim-both\"><span><div t=b>AA</div></span>BB</div>", .browser = "a=0,0,400,30 | b=0,0,400,15" },
        .{ .what = "not in a flex container", .page = "<div t=a style=\"line-height:20px;text-box-trim:trim-both;display:flex\"><div t=b>AA</div></div>", .browser = "a=0,0,400,20 | b=0,0,20,20" },
        // (Chrome 160 makes b 10 px high.)
        .{ .what = "nor of lines that lie across", .page = "<div t=a style=\"writing-mode:vertical-lr;height:50px;width:fit-content;line-height:20px;text-box-trim:trim-both\"><div t=b style=\"writing-mode:horizontal-tb\">AA</div></div>", .browser = "a=0,0,20,50 | b=0,0,20,20" },
        .{ .what = "of an item", .page = "<div t=a style=\"line-height:20px;display:flex\"><div t=b style=\"text-box-trim:trim-both\">AA</div></div>", .browser = "a=0,0,400,10 | b=0,0,20,10" },
    });
}

test "an inline box is as high as the edges of its letters where it is trimmed, and its line as it was (CSS Inline 3 6.2)" {
    try test_page.expectBrowser(&.{
        .{ .what = "both", .page = "<div t=a style=\"line-height:20px\"><span t=b style=\"text-box-trim:trim-both;text-box-edge:cap alphabetic\">AA</span></div>", .browser = "a=0,0,400,20 | b=0,5,20,8" },
        .{ .what = "its frame is around that", .page = "<div t=a style=\"line-height:20px\"><span t=b style=\"text-box-trim:trim-end;text-box-edge:cap alphabetic;padding:2px 0;border:1px solid\">AA</span></div>", .browser = "a=0,0,400,20 | b=0,2,22,14" },
    });
}
