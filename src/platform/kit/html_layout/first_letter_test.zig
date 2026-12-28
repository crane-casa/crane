//! ::first-letter (first_letter.zig) in Ahem at 10 px. Each answer is worked out from the text of CSS Pseudo 4 2.2; the reference tests of css/css-pseudo and css/CSS2/selectors compare
//! Chrome, Firefox and Safari.

const test_page = @import("test_page.zig");

test "the first letter of a block has a box of its own, with the punctuation around it (CSS Pseudo 4 2.2)" {
    try test_page.expectBrowser(&.{
        .{ .what = "a larger one", .page = "<div t=a letter=\"font-size:20px\">Ab <span t=b>c</span></div>", .browser = "a=0,0,400,20 | letter=0,0,20,20 | b=40,8,10,10" },
        .{ .what = "with its marks", .page = "<div t=a letter=\"font-size:20px\">  (A) <span t=b>c</span></div>", .browser = "a=0,0,400,20 | letter=0,0,60,20 | b=70,8,10,10" },
        .{ .what = "one that floats", .page = "<div t=a letter=\"font-size:20px;float:left;margin-right:5px\">Ab c<br><span t=b>d</span><br><span t=c>e</span></div>", .browser = "a=0,0,400,30 | letter=0,0,20,20 | b=25,10,10,10 | c=0,20,10,10" },
        .{ .what = "with a frame", .page = "<div t=a letter=\"padding:0 3px\">A<span t=b>c</span></div>", .browser = "a=0,0,400,10 | letter=0,0,16,10 | b=16,0,10,10" },
        .{ .what = "in an inline box", .page = "<div t=a letter=\"font-size:20px\"><span t=b>Ab</span></div>", .browser = "a=0,0,400,20 | letter=0,0,20,20 | b=0,8,30,10" },
        .{ .what = "in the block that it begins with", .page = "<div letter=\"font-size:20px\"><div t=a>Ab</div><div t=b>c</div></div>", .browser = "letter=0,0,20,20 | a=0,0,400,20 | b=0,20,400,10" },
        .{ .what = "behind a float", .page = "<div letter=\"font-size:20px\"><div t=a style=\"float:left;width:30px;height:5px\">x</div>Ab</div>", .browser = "letter=30,0,20,20 | a=0,0,30,5" },
        .{ .what = "none in an inline block", .page = "<div letter=\"font-size:20px\"><span t=a style=\"display:inline-block\">x</span>Ab</div>", .browser = "letter=0,0,0,0 | a=0,0,10,10" },
        .{ .what = "none where a line break is first", .page = "<div t=a letter=\"font-size:20px\"><br>Ab</div>", .browser = "a=0,0,400,20 | letter=0,0,0,0" },
        .{ .what = "one that floats in a block that has another", .page = "<div letter=\"font-size:10px\"><div t=a letter=\"font-size:20px;float:left\">éb c</div></div>", .browser = "letter=0,0,0,0 | a=0,0,400,10 | letter=0,0,20,20" },
        .{ .what = "the rest wraps by itself", .page = "<div t=a letter=\"font-size:20px\" style=\"width:45px\">Ab cd</div>", .browser = "a=0,0,45,30 | letter=0,0,20,20" },
    });
}
