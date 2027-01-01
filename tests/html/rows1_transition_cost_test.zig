//! What a transition costs that a page starts and nobody looks at (GitHub #1543): a list whose hundred rows fade at once, as every to-do
//! list of Speedometer has it. Counted in what is made for it, not in time.
//!
//! - The style that it gives its element is the one without it and its two values, which are known: no rule is cascaded again.
const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const give_up = @import("give_up");
const helpers = @import("edges_node_holders_helpers.zig");
const Page = helpers.Page;

fn expect(page: Page, source: []const u8, expected: []const u8) !void {
    const got = try page.evaluate(source);
    defer testing.allocator.free(got);
    errdefer std.debug.print("{s}\n", .{source});
    try testing.expectEqualStrings(expected, got);
}

const rows = 40;

/// A list of `rows` rows, whose labels have another color, and move to it, once the list has the class `on`. `more` is style.
fn open(more: []const u8) !Page {
    const page = try Page.open();
    errdefer page.close();
    const source = try std.mem.concat(testing.allocator, u8, &.{
        "document.head.innerHTML = `<style>li { border: 1px solid } label { color: rgb(0, 0, 0); transition: color 100s linear } .on label { color: rgb(200, 100, 0) }",
        more,
        "</style>`; document.body.innerHTML = '<ul id=l>' + '<li><label>a <b>row</b></label></li>'.repeat(40) + '</ul>'; globalThis.labels = [...document.querySelectorAll('label')]; globalThis.styles = (e) => { const s = getComputedStyle(e); return [s.color, s.borderTopColor, s.textDecorationColor, s.backgroundColor].join(' ') }; l.offsetHeight;",
    });
    defer testing.allocator.free(source);
    try page.run(source);
    return page;
}

fn startsWithoutACascade() !void {
    const page = try open("");
    defer page.close();
    var counts: dom.work_counts.Counts = .{};
    const counting = dom.work_counts.overrideForTest(&counts);
    defer counting.restore();
    try expect(page, "l.className = 'on'; l.offsetHeight; labels.every((e) => getComputedStyle(e).color === 'rgb(0, 0, 0)')", "true");
    try testing.expectEqual(@as(u64, rows), counts.styles_moved);
    try testing.expectEqual(@as(u64, 0), counts.animated_styles);
    try testing.expectEqual(@as(u64, 0), counts.keyframe_cascades);
}

test "the style of an element whose transition starts is made without a cascade" {
    try helpers.onFreshThread(startsWithoutACascade);
}

/// Halfway through, everything that goes by the color has the one of now: what the element has of it, and what its children inherit. (That a style is the one that
/// the cascade makes, a Debug build looks at for each.)
fn whatGoesByTheColor() !void {
    for ([_][2][]const u8{
        .{ "", "rgb(100, 50, 0) rgb(100, 50, 0) rgb(100, 50, 0) rgba(0, 0, 0, 0)|rgb(100, 50, 0) rgb(100, 50, 0) rgb(100, 50, 0) rgba(0, 0, 0, 0)" },
        .{ "label { border: 2px solid; background: currentcolor }", "rgb(100, 50, 0) rgb(100, 50, 0) rgb(100, 50, 0) rgb(100, 50, 0)|rgb(100, 50, 0) rgb(100, 50, 0) rgb(100, 50, 0) rgba(0, 0, 0, 0)" },
        // Two at once, of which one goes by the other.
        .{ "label { transition: color 100s linear, background-color 100s linear } .on label { background-color: currentcolor }", "rgb(100, 50, 0) rgb(100, 50, 0) rgb(100, 50, 0) color(srgb 0.196078 0.0980392 0 / 0.5)|rgb(100, 50, 0) rgb(100, 50, 0) rgb(100, 50, 0) rgba(0, 0, 0, 0)" },
        // An important rule goes before no transition (CSS Transitions 2 4.2).
        .{ ".on label { color: rgb(200, 100, 0) !important }", "rgb(100, 50, 0) rgb(100, 50, 0) rgb(100, 50, 0) rgba(0, 0, 0, 0)|rgb(100, 50, 0) rgb(100, 50, 0) rgb(100, 50, 0) rgba(0, 0, 0, 0)" },
        // And an animation of the color before its transition.
        .{ "@keyframes k { to { color: rgb(0, 0, 50) } } label { animation: k 100s linear }", "rgb(0, 0, 25) rgb(0, 0, 25) rgb(0, 0, 25) rgba(0, 0, 0, 0)|rgb(0, 0, 25) rgb(0, 0, 25) rgb(0, 0, 25) rgba(0, 0, 0, 0)" },
    }) |case| {
        const page = try open(case[0]);
        defer page.close();
        try expect(page, "l.className = 'on'; l.offsetHeight; for (const a of document.getAnimations()) { a.pause(); a.currentTime = 50000 } styles(labels[3]) + '|' + styles(labels[3].firstElementChild)", case[1]);
    }
}

test "what goes by the color of an element has the one that its transition has now" {
    try helpers.onFreshThread(whatGoesByTheColor);
}
