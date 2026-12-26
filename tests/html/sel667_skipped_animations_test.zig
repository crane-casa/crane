//! The CSS animations and transitions of what `content-visibility` skips, and of what is in a closed `<details>`, go on, and the page hears of their turns and their ends when they
//! are seen again (CSS Contain 2, 4.5, 9; GitHub #1396). It heard of them at once: a page that takes something away at the end of its animation did so where nobody had seen it.
//!
//! The tests are in sel667_skipped_animations.js, which a browser runs as it stands.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

const answers = [_][2][]const u8{
    .{ "an animation ends", "start, false | start end, true" },
    .{ "an animation has another turn", "start, false | start iteration, false" },
    .{ "a transition ends", "run start, false | run start end, true" },
    .{ "the style goes on", "0.25 0.75" },
    .{ "an animation begins, and is asked for", "1, nothing | start" },
    .{ "its own animation", "start end, true | start end, true" },
    .{ "the animation of its ::before", "start end, true | start end, true" },
    .{ "the animation of a ::before in it", "start, false | start end, true" },
    .{ "an animation of a script", "nothing, true | nothing, true" },
    .{ "an animation that its element has lost", "start cancel, true | start cancel, true" },
};

fn everyOne() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(@embedFile("sel667_skipped_animations.js"));
    var wrong: usize = 0;
    for ([_][]const u8{ "hidden", "auto" }) |way| for (answers) |row| {
        const ask = try std.fmt.allocPrint(testing.allocator, "globalThis.said = 'nothing'; skipped.run('{s}', '{s}').then((s) => {{ globalThis.said = s; }});", .{ row[0], way });
        defer testing.allocator.free(ask);
        try page.run(ask);
        try page.settle();
        const answer = try page.evaluate("said");
        defer testing.allocator.free(answer);
        if (std.mem.eql(u8, answer, row[1])) continue;
        wrong += 1;
        std.debug.print("{s}, {s}: {s} (and not {s})\n", .{ way, row[0], answer, row[1] });
    };
    try testing.expectEqual(@as(usize, 0), wrong);
    // There is no other test.
    const names = try page.evaluate("skipped.names.length + ''");
    defer testing.allocator.free(names);
    try testing.expectEqual(answers.len, try std.fmt.parseInt(usize, names, 10));
}

test "a page hears of the turns and the ends of animations and transitions in skipped contents when they are seen again" {
    try helpers.onFreshThread(everyOne);
}

fn details() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(@embedFile("sel667_skipped_animations.js"));
    try page.run("globalThis.said = 'nothing'; skippedDetails().then((s) => { said = s; });");
    try page.settle();
    const answer = try page.evaluate("said");
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings("start | start end", answer);
}

test "so it does of those in a closed details" {
    try helpers.onFreshThread(details);
}
