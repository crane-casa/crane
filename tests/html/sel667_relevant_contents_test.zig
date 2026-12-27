//! What is in an element whose `content-visibility` says `auto` is skipped while nobody sees it (CSS Contain 2, 4; GitHub #1396). Crane laid all of it out: a long page was as slow
//! as without it, was longer than in a browser, and heard nothing.
//!
//! The tests are in sel667_relevant_contents.js, which a browser runs as it stands; what Chrome 160, Firefox 162 and Safari 27.3 say otherwise is noted there.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const dom = @import("dom");
const helpers = @import("edges_node_holders_helpers.zig");

const answers = [_][2][]const u8{
    .{ "off screen", "100 100 true" },
    .{ "on screen", "100 100 10 10 false" },
    .{ "how near", "1111000000" },
    .{ "how near to the side", "1111000000" },
    .{ "scrolled to", "100 100 10 10 false true 10 10 10 false true" },
    .{ "focus in it", "10 10 10 false true 10 false true" },
    .{ "focus on it", "10 true false" },
    .{ "the selection and the focus come and go, at once", "100 10 100 10 100 100" },
    .{ "focus and the view", "true 310 true 310" },
    .{ "the selection in it", "10 10 10 10 true false true" },
    .{ "the selection around it", "10 true false" },
    .{ "a caret in it", "10 true false" },
    .{ "a popover in it", "10 10 10 10 10 true false true" },
    .{ "the size that it was seen with", "10 false true 10 10" },
    .{ "what its intrinsic size computes to", "auto 50px auto 100px, auto none, auto 100px auto 50px, auto none auto 50px, auto 100px auto none, auto 100px, auto 100px, 100px, auto 100px" },
    .{ "hidden by its style attribute", "10 (auto 100px) 100 (100px) 10 (100px) 100 (100px) 100 (auto 100px) 10 10 (auto 100px)" },
    .{ "no intrinsic size", "0 true" },
    .{ "one in another", "100 100 10 10 false false" },
    .{ "one in another, off screen", "100 true" },
    .{ "what is in it is asked", "200 10 0 10 1 100 100" },
    .{ "texts", "\"\" \"\" \"\" text" },
    .{ "checkVisibility()", "true true true false" },
    .{ "observed sizes", "it 100 - it 20 in 20" },
    .{ "observed crossings", "it true 100 in false 0" },
    .{ "taken out and put back", "100 10 false false" },
    .{ "visible, and again", "10 100 100 true" },
    .{ "in a scroller", "100 100 10 100" },
    .{ "a line", "20 true" },
    .{ "containment", "17 0 none auto" },
    .{ "into view, from it", "true 310 true 310" },
    .{ "a frame in it", "waits" },
};

fn everyOne() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(@embedFile("sel667_relevant_contents.js"));
    var wrong: usize = 0;
    for (answers) |row| {
        const ask = try std.fmt.allocPrint(testing.allocator, "globalThis.said = 'nothing'; relevant.run({s}{s}{s}).then((s) => {{ globalThis.said = s; }});", .{ "'", row[0], "'" });
        defer testing.allocator.free(ask);
        try page.run(ask);
        try page.settle();
        const answer = try page.evaluate("said");
        defer testing.allocator.free(answer);
        if (std.mem.eql(u8, answer, row[1])) continue;
        wrong += 1;
        std.debug.print("{s}: {s} (and not {s})\n", .{ row[0], answer, row[1] });
    }
    try testing.expectEqual(@as(usize, 0), wrong);
    // There is no other test.
    const names = try page.evaluate("relevant.names.length + ''");
    defer testing.allocator.free(names);
    try testing.expectEqual(answers.len, try std.fmt.parseInt(usize, names, 10));
}

fn looks() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.head.innerHTML = '<style>.a { content-visibility: auto; contain-intrinsic-size: 50px 100px }</style>';
        \\document.body.innerHTML = '<p id=p>x</p>' + '<div class=a>text</div>'.repeat(100);
        \\globalThis.frames = async (n) => { for (let i = 0; i < n; i++) await new Promise((r) => requestAnimationFrame(r)); };
    );
    try page.settle();
    const sizes = dom.style.engine.rememberedSizes(page.browser.current_context.?.document_instance.?) orelse return error.NoneRemembered;
    const before = sizes.looks;
    try testing.expect(before != 0);
    // Frames in which the page changes a color, and nothing is elsewhere.
    try page.run("(async () => { for (let i = 0; i < 20; i++) { document.getElementById('p').style.color = `rgb(${i}, 0, 0)`; await frames(1); } })();");
    try page.settle();
    try testing.expectEqual(before, sizes.looks);
    try page.run("scrollTo(0, 3000);");
    try page.settle();
    try testing.expect(sizes.looks > before and sizes.looks <= before + 4);
}

test "a hundred such elements are looked at where a box may be elsewhere, and not in each frame" {
    try helpers.onFreshThread(looks);
}

test "what an element with `content-visibility: auto` has in it is there while the element is near the window, or has the focus, the selection or an element of the top layer in it" {
    try helpers.onFreshThread(everyOne);
}
