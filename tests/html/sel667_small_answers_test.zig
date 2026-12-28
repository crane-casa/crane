//! Small answers about style, scrolling and clips that differed from Chrome's and Firefox's (GitHub #1405).
//!
//! The functions are in sel667_small_answers.js, which a browser runs as it stands.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn answers(source: []const u8, expected: []const u8) !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(@embedFile("sel667_small_answers.js"));
    const answer = try page.evaluate(source);
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings(expected, answer);
}

fn styles() !void {
    try answers("smallStyles()",
        \\textarea: inline-block auto 0px text pre-wrap
        \\img: inline clip content-box auto normal
        \\canvas: inline clip content-box auto normal
        \\video: inline clip content-box auto normal
        \\audio: inline visible 0px auto normal
        \\select: inline-block clip content-box default pre
        \\option: block visible 0px default nowrap
        \\label: inline visible 0px default normal
        \\in a label: inline visible 0px default normal
        \\a field in a label: inline-block clip 0px text normal
        \\file: inline-block clip 0px default pre
        \\marquee: inline-block hidden 0px auto nowrap
    );
}

test "a textarea is an inline-block, a picture clips what is drawn in it, and a label, an option and a file field have the pointer and the lines of every browser" {
    try helpers.onFreshThread(styles);
}

fn scrolls() !void {
    try answers("smallScrolls()",
        \\as wide: 200 200, 200 200, 200 200, 200 200, 200 200, 200 200
        \\as wide, a part in view: 50 200, 50 200, 50 200, 50 200, 50 200, 50 200
        \\as wide, before: 50 200, 50 200, 50 200, 50 200, 50 200, 50 200
        \\as wide, in view: 50 200, 50 200, 50 200, 50 200, 50 200, 50 200
        \\narrower: 190 200, 190 190, 190 190, 195 195, 195 195, 190 190
        \\wider: 200 200, 200 200, 210 210, 205 205, 205 205, 200 200
        \\wider, around it: 50 200, 50 200, 200 400, 50 300, 50 300, 50 200
    );
}

test "scrollIntoView() brings a box to the edge of a scroller that is exactly as wide, and scrollIntoViewIfNeeded() to its middle" {
    try helpers.onFreshThread(scrolls);
}

fn texts() !void {
    try answers("smallTexts()",
        \\a "" "" 4, b "" "" 3, c "" "" 1, d "zw" "zw" 2, e "w" "w" 1, f "before  after" "before  after" 15, g "s" "s" 5, h "" "" 4
    );
}

test "innerText of an element in what content-visibility: hidden or a closed details skips is empty" {
    try helpers.onFreshThread(texts);
}

fn observed() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(@embedFile("sel667_small_answers.js"));
    try page.run("smallObserved.begin();");
    try page.settle();
    const first = try page.evaluate("smallObserved.said()");
    defer testing.allocator.free(first);
    try testing.expectEqualStrings("p 50x20, q 50x20", first);
    for ([_][]const u8{ "nothing", "nothing", "p 70x20", "nothing", "nothing", "nothing", "nothing", "q 80x20", "q 0x0", "q 80x20" }, 0..) |expected, i| {
        var buffer: [80]u8 = undefined;
        try page.run(try std.fmt.bufPrint(&buffer, "smallObserved.steps[{d}][1](smallObserved);", .{i}));
        try page.settle();
        const got = try page.evaluate("smallObserved.said()");
        defer testing.allocator.free(got);
        errdefer std.debug.print("step {d}\n", .{i});
        try testing.expectEqualStrings(expected, got);
    }
}

test "a ResizeObserver hears of no other size of what is skipped, and of the new one once it is seen again" {
    try helpers.onFreshThread(observed);
}

fn skipped() !void {
    try answers("smallSkipped()",
        \\scrolled: 25 30 of 300 300
        \\hidden: 25 30 of 300 300
        \\moved: 40 30 of 300 300
        \\asked for a box in it: 40 30 of 300 300
        \\moved again: 40 50 of 300 300
        \\shown: 40 50 of 300 300
        \\hidden and shown: 40 50 of 300 300
        \\less to scroll while it was hidden: 10 50 of 110 300
        \\in a hidden box: 25 30 of 300 300
        \\moved: 60 30 of 300 300
        \\shown: 60 30 of 300 300
    );
}

test "a scroller that skips its contents has them to scroll, and keeps its place until they are seen again" {
    try helpers.onFreshThread(skipped);
}

fn lines() !void {
    try answers("smallLines()",
        \\font: 20px serif: 0 one
        \\font: 16px monospace: 0 one
        \\font: 13.3333px Arial: 0 one
        \\font: 40px sans-serif: 0 one
        \\font: 20px/1.5 serif: 0 one
        \\font: 20px/30px serif: 0 one
        \\font: 0px serif: 0 one
    );
}

test "a box of 10lh is as wide as ten lines are high, where the font says how high a line is" {
    try helpers.onFreshThread(lines);
}

fn rootLines() !void {
    try answers("smallRootLines()",
        \\1lh 0, 0, 1rlh 0, 0, 2lh 0, 0, 2rlh 0, 0, rlh 0, 0
    );
}

test "lh and rlh of a normal line height on the root are of its font, and of the initial one for the font and the line themselves" {
    try helpers.onFreshThread(rootLines);
}

fn screen() !void {
    try answers("smallScreen()",
        \\true; width 0, height 0, availWidth 0, availHeight 0, availTop 0, availLeft 0, colorDepth 24, pixelDepth 24; true
    );
}

test "the screen of a window whose frame has gone has no size" {
    try helpers.onFreshThread(screen);
}

fn transforms() !void {
    try answers("smallTransforms()",
        \\view-box rect: 0px 0px; (150, 75); 150px 37.5px; 150px 37.5px
        \\view-box viewBox: 0px 0px; (25, 25); 25px 12.5px; 25px 12.5px
        \\view-box inner svg: 0px 0px; (40, 20); 40px 10px; 40px 10px
        \\view-box g: 0px 0px; (150, 75); 150px 37.5px; 150px 37.5px
        \\view-box empty g: 0px 0px; (150, 75); 150px 37.5px; 150px 37.5px
        \\view-box in defs: 0px 0px; (150, 75); 150px 37.5px; 150px 37.5px
        \\view-box foreignObject: 0px 0px; (150, 75); 150px 37.5px; 150px 37.5px
        \\fill-box rect: 0px 0px; (50, 30); 50px 15px; 50px 15px
        \\fill-box viewBox: 0px 0px; (10, 5); 10px 2.5px; 10px 2.5px
        \\fill-box inner svg: 0px 0px; (10, 5); 10px 2.5px; 10px 2.5px
        \\fill-box g: 0px 0px; (50, 30); 50px 15px; 50px 15px
        \\fill-box empty g: 0px 0px; (0, 0); 0px 0px; 0px 0px
        \\fill-box in defs: 0px 0px; (10, 5); 10px 2.5px; 10px 2.5px
        \\fill-box foreignObject: 0px 0px; (20, 10); 20px 5px; 20px 5px
        \\stroke-box rect: 0px 0px; (55, 35); 55px 17.5px; 55px 17.5px
        \\stroke-box viewBox: 0px 0px; (11, 6); 11px 3px; 11px 3px
        \\stroke-box inner svg: 0px 0px; (10, 5); 10px 2.5px; 10px 2.5px
        \\stroke-box g: 0px 0px; (50, 30); 50px 15px; 50px 15px
        \\stroke-box empty g: 0px 0px; (0, 0); 0px 0px; 0px 0px
        \\stroke-box in defs: 0px 0px; (10, 5); 10px 2.5px; 10px 2.5px
        \\stroke-box foreignObject: 0px 0px; (20, 10); 20px 5px; 20px 5px
        \\content-box rect: 0px 0px; (50, 30); 50px 15px; 50px 15px
        \\content-box viewBox: 0px 0px; (10, 5); 10px 2.5px; 10px 2.5px
        \\content-box inner svg: 0px 0px; (10, 5); 10px 2.5px; 10px 2.5px
        \\content-box g: 0px 0px; (50, 30); 50px 15px; 50px 15px
        \\content-box empty g: 0px 0px; (0, 0); 0px 0px; 0px 0px
        \\content-box in defs: 0px 0px; (10, 5); 10px 2.5px; 10px 2.5px
        \\content-box foreignObject: 0px 0px; (20, 10); 20px 5px; 20px 5px
        \\border-box rect: 0px 0px; (55, 35); 55px 17.5px; 55px 17.5px
        \\border-box viewBox: 0px 0px; (11, 6); 11px 3px; 11px 3px
        \\border-box inner svg: 0px 0px; (10, 5); 10px 2.5px; 10px 2.5px
        \\border-box g: 0px 0px; (50, 30); 50px 15px; 50px 15px
        \\border-box empty g: 0px 0px; (0, 0); 0px 0px; 0px 0px
        \\border-box in defs: 0px 0px; (10, 5); 10px 2.5px; 10px 2.5px
        \\border-box foreignObject: 0px 0px; (20, 10); 20px 5px; 20px 5px
    );
}

test "the computed transform and its origin of what is in a drawing are by its reference box" {
    try helpers.onFreshThread(transforms);
}

fn clips() !void {
    try answers("smallClips()",
        \\div, two: .##...../####..../####..../.##...../
        \\div, the outer moved: ..#...../..##..../..##..../..#...../
        \\div, the outer larger: .##...../####..../####..../.##...../
        \\div, the inner moved: ...#..../..##..../..##..../...#..../
        \\div, three: .##...../####..../
        \\div, a shape: .##...../####..../####..../.##...../
        \\rect, two: .##...../####..../####..../.##...../
        \\rect, the outer moved: ..#...../..##..../..##..../..#...../
        \\rect, the outer larger: .##...../####..../####..../.##...../
        \\rect, the inner moved: ...#..../..##..../..##..../...#..../
        \\rect, three: .##...../####..../
        \\rect, a shape: .##...../####..../####..../.##...../
    );
}

test "a clipPath that another clips leaves the points of both, each by the box and in the coordinates of what is clipped" {
    try helpers.onFreshThread(clips);
}

fn window() !void {
    try answers(
        "(() => { const now = () => `${outerWidth} ${outerHeight}`, said = []; resizeTo(-1, -1); said.push(now()); resizeTo(300, 200); said.push(now()); resizeBy(-250, 40); said.push(now()); resizeBy(-2147483648, 0); said.push(now()); return said.join(', '); })()",
        "100 100, 300 200, 100 240, 100 240",
    );
}

test "a script makes a window no smaller than 100 px" {
    try helpers.onFreshThread(window);
}

fn counts() !void {
    try answers("smallCounts()",
        \\first: 40 6px, 5 42px, 6
        \\one less: 30 5px, 4 35px, 6
        \\one more: 30 6px, 4 42px, 6
    );
}

test "sibling-index() and sibling-count() count in a registered property, in a rule and in keyframes, but in no rule from outside of a shadow tree" {
    try helpers.onFreshThread(counts);
}

fn ranges() !void {
    try answers("smallRanges()",
        \\first: no yes no, no yes no, no yes yes, yes yes yes, no no no, yes yes yes, black green black, no yes no
        \\  in the container: no yes no, yes yes yes, no yes yes
        \\the first is last: no yes no, no yes no, no yes yes, yes yes yes, no no no, yes yes yes, black green black, no yes no
        \\  in the container: no yes no, yes yes yes, no yes yes
        \\one less: no yes, no yes, no yes, yes yes, no no, no no, black green, no yes
        \\  in the container: no yes, yes yes, no yes
        \\a plain container: no yes no
        \\a plain container: no yes
        \\a plain container: no yes no
        \\a plain container: no yes no
        \\in a shadow tree: yes, yes
    );
}

test "they count in the ranges of style(), on the element in if() and on the container in @container" {
    try helpers.onFreshThread(ranges);
}

fn taints() !void {
    try answers("smallTaints()",
        \\from nothing: nothing, no image, ["initial","url(\"data:,a\")"]
        \\to nothing: url("data:,a"), an image, ["url(\"data:,a\")","initial"]
        \\from an attribute: url("data:,a"), no image, ["url(\"data:,a\")","none"]
        \\to the same text, tainted: url("data:,a"), an image, ["url(\"data:,a\")","url(\"data:,a\")"]
        \\between two: 2, an image
        \\from a tainted one, at its beginning: 1, no image
        \\half way from it: 2, no image
        \\at the end: 3, no image
        \\to a tainted one, at the beginning: 3, no image
        \\added to one: 42, no image
        \\to a tainted number that is the same: 42, no image, an image before true, in a transition
    );
}

test "a custom property goes from no value to one and to none in a transition, and what an animation makes of an attribute's value loads nothing" {
    try helpers.onFreshThread(taints);
}

fn spaces() !void {
    try answers("smallSpaces()", "3,3,3,3,3");
    // (Chrome 160; Firefox 162 and Safari 27.3 pass css/css-text/text-autospace/text-autospace-break-001.html, which has the first three.)
    try answers("autospaced()", "0,0,80+0,20,42.5 | 0,0,80+0,20,42.5 | 20,0,42.5+0,20,20 | 0,0,20+0,20,20 | 0,0,42.5 | 0,16,62.5 | 0,16,65 | 0,0,40");
}

test "two spaces with a letter of no width between them are both there" {
    try helpers.onFreshThread(spaces);
}

fn tracks() !void {
    // (Chrome 160, Firefox 162 and Safari 27.3 pass css/css-grid/subgrid/repeat-auto-fill-006.html, which has the second.)
    try answers("turnedTracks()", "100px 20px / 30px 60px | 10px / subgrid [a] [x] [x] [x] [b]");
}

test "a grid whose lines go down answers for its tracks, and a subgrid whose lines do for its lines" {
    try helpers.onFreshThread(tracks);
}

fn inherited() !void {
    try answers("smallInherited()", "180");
}

test "an element that has its parent's scroll margin comes into view with it" {
    try helpers.onFreshThread(inherited);
}
