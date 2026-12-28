//! ::first-line (first_line.zig) in Ahem at 10 px. Each answer is worked out from the text of CSS Pseudo 4 2.1; the reference tests of css/css-pseudo and css/CSS2/selectors compare Chrome, Firefox and
//! Safari.

const test_page = @import("test_page.zig");

test "what is on the first line of a block has the style of its ::first-line, and what is behind that its own (CSS Pseudo 4 2.1)" {
    try test_page.expectBrowser(&.{
        .{ .what = "larger letters", .page = "<div t=a line=\"font-size:20px\" style=\"width:100px\">ab cd <span t=b>ef</span></div>", .browser = "a=0,0,100,30 | b=0,20,20,10" },
        .{ .what = "smaller ones, of which there are more", .page = "<div t=a line=\"font-size:5px\" style=\"width:40px\">ab cd ef <span t=b>gh</span></div>", .browser = "a=0,0,40,15 | b=0,5,20,10" },
        .{ .what = "an inline box on both", .page = "<div t=a line=\"font-size:20px\" style=\"width:100px\"><span t=b>ab cd ef</span></div>", .browser = "a=0,0,100,30 | b=0,0,100,30" },
        .{ .what = "a higher line", .page = "<div t=a line=\"line-height:30px\" style=\"width:20px\">ab <span t=b>cd</span></div>", .browser = "a=0,0,20,40 | b=0,30,20,10" },
        .{ .what = "that of the block that it begins with", .page = "<div line=\"font-size:20px\"><div t=a>ab</div><div t=b>cd</div></div>", .browser = "a=0,0,400,20 | b=0,20,400,10" },
        .{ .what = "none of an inline block's", .page = "<div line=\"font-size:20px\"><span t=a style=\"display:inline-block\">x</span></div>", .browser = "a=0,8,10,10" },
        .{ .what = "as wide as its contents", .page = "<div t=a line=\"font-size:20px\" style=\"float:left\">ab cd</div>", .browser = "a=0,0,100,20" },
        .{ .what = "beside a float", .page = "<div t=a line=\"font-size:20px\" style=\"width:60px\"><div t=b style=\"float:left;width:20px;height:5px\"></div>ab <span t=c>cd ef</span></div>", .browser = "a=0,0,60,30 | b=0,0,20,5 | c=0,20,50,10" },
        .{ .what = "the indent behind a line that a float has emptied", .page = "<div t=a line=\"font-size:20px\" style=\"width:40px;text-indent:20px\"><div style=\"position:absolute\"></div><div t=b style=\"float:left;width:40px;height:20px\"></div><span t=c>x</span></div>", .browser = "a=0,0,40,40 | b=0,0,40,20 | c=20,20,20,20" },
        .{ .what = "a line break ends it", .page = "<div t=a line=\"font-size:20px\">ab<br><span t=b>cd</span></div>", .browser = "a=0,0,400,30 | b=0,20,20,10" },
    });
}
