//! `fit-content(<length-percentage>)` as a width, a height, a limit of them or a `flex-basis` (CSS Sizing 4 4.3; GitHub #1745): it was taken, and laid out as `auto`. No browser takes it
//! (Chrome 160, Firefox 162 and Safari 27.3); css/css-sizing/fit-content-length-percentage-*.html ask for what is here.
//!
//! The words are 40 and 110 px wide at the least and at the most: a size of it is no less than the one, no more than the other, and between them what it says.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

/// What `t` says, the style of what it is in, and how wide and high its border box is, in px.
const Row = struct { []const u8, []const u8, []const u8 };

const rows = [_]Row{
    // Between the two, less than the one, more than the other.
    .{ "width: fit-content(80px)", "", "80 x 20" },
    .{ "width: fit-content(10px)", "", "40 x 30" },
    .{ "width: fit-content(0)", "", "40 x 30" },
    .{ "width: fit-content(200px)", "", "110 x 10" },
    .{ "width: fit-content(20%)", "", "80 x 20" },
    .{ "width: fit-content(100%)", "", "110 x 10" },
    .{ "width: fit-content(calc(10% + 30px))", "", "70 x 20" },
    .{ "width: fit-content(min(90px, 50%))", "", "90 x 20" },
    .{ "inline-size: fit-content(80px)", "", "80 x 20" },
    // Whatever room there is.
    .{ "width: fit-content(80px)", "width: 50px", "80 x 20" },
    // With paddings and borders, in and beside it.
    .{ "width: fit-content(80px); padding: 0 5px", "", "90 x 20" },
    .{ "width: fit-content(80px); padding: 0 5px; box-sizing: border-box", "", "80 x 20" },
    // As a limit.
    .{ "width: 200px; max-width: fit-content(80px)", "", "80 x 20" },
    .{ "width: 200px; max-width: fit-content(20%)", "", "80 x 20" },
    .{ "max-width: fit-content(200px)", "", "110 x 10" },
    .{ "width: 0; min-width: fit-content(80px)", "", "80 x 20" },
    .{ "width: 0; min-width: fit-content(10px)", "", "40 x 30" },
    .{ "width: 0; min-width: fit-content(200px)", "", "110 x 10" },
    // Boxes that are as wide as what is in them.
    .{ "float: left; width: fit-content(80px)", "", "80 x 20" },
    .{ "display: inline-block; width: fit-content(80px)", "", "80 x 20" },
    .{ "position: absolute; width: fit-content(80px)", "", "80 x 20" },
    .{ "position: absolute; left: 0; right: 0; width: fit-content(80px)", "", "80 x 20" },
    .{ "display: table; width: fit-content(80px)", "", "80 x 20" },
    .{ "width: fit-content(80px)", "display: grid", "80 x 20" },
    .{ "width: fit-content(80px)", "display: flex", "80 x 20" },
    .{ "width: fit-content(80px)", "display: flex; flex-direction: column", "80 x 20" },
    // A flex basis, by the room of the container and past it.
    .{ "flex-basis: fit-content(80px)", "display: flex", "80 x 20" },
    .{ "flex-basis: fit-content(20%)", "display: flex", "80 x 20" },
    .{ "flex-basis: fit-content(80px); flex-grow: 1", "display: flex", "400 x 10" },
    .{ "flex-basis: fit-content(10px)", "display: flex", "40 x 30" },
    .{ "flex-basis: fit-content(10px)", "display: flex; flex-direction: column", "400 x 10" },
    // Across the lines it is as high as its contents are, whatever it says (CSS Sizing 3 5.1).
    .{ "width: 80px; height: fit-content(5px)", "", "80 x 20" },
    .{ "width: 80px; height: fit-content(50px)", "", "80 x 20" },
    .{ "width: 80px; height: fit-content(50%)", "height: 100px", "80 x 20" },
    .{ "width: 80px; height: 50px; max-height: fit-content(5px)", "", "80 x 20" },
    .{ "width: 80px; height: 5px; min-height: fit-content(50px)", "", "80 x 20" },
    // And one whose lines go down says so of its height.
    .{ "writing-mode: vertical-lr; height: fit-content(80px)", "", "20 x 80" },
    .{ "writing-mode: vertical-lr; height: fit-content(50%)", "height: 160px", "20 x 80" },
    .{ "writing-mode: vertical-lr; width: fit-content(5px); height: 80px", "", "20 x 80" },
};

/// What such a box takes in one that is as wide as what is in it: the style of `t`, that of the box around it, and how wide this is.
const around = [_]Row{
    .{ "width: fit-content(80px)", "width: min-content", "80" },
    .{ "width: fit-content(80px)", "width: max-content", "80" },
    .{ "width: fit-content(80px)", "width: auto; float: left", "80" },
    // "Cyclic percentage intrinsic size contribution, we treat width as the initial value."
    .{ "width: fit-content(50%)", "width: min-content", "40" },
    .{ "width: fit-content(50%)", "width: max-content", "110" },
    .{ "width: 200px; max-width: fit-content(80px)", "width: min-content", "80" },
    .{ "width: 200px; max-width: fit-content(50%)", "width: min-content", "110" },
    .{ "width: 50px; min-width: fit-content(80px)", "width: max-content", "80" },
    .{ "width: 0; min-width: fit-content(50%)", "width: max-content", "40" },
};

fn sizes() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\globalThis.size = (own, around, asked) => {
        \\  document.body.innerHTML = `<div style="width: 400px; ${around}"><div id="t" style="font: 10px/1 Ahem; ${own}">XXXX XX XXX</div></div>`;
        \\  const box = (asked ? t.parentNode : t).getBoundingClientRect();
        \\  return asked ? `${box.width}` : `${box.width} x ${box.height}`;
        \\};
    );
    var wrong: std.ArrayList(u8) = .empty;
    defer wrong.deinit(testing.allocator);
    for ([_][]const Row{ &rows, &around }, 0..) |some, asked| for (some) |row| {
        const question = try std.fmt.allocPrint(testing.allocator, "size('{s}', '{s}', {d})", .{ row[0], row[1], asked });
        defer testing.allocator.free(question);
        const answer = try page.evaluate(question);
        defer testing.allocator.free(answer);
        if (!std.mem.eql(u8, answer, row[2])) try wrong.print(testing.allocator, "{s} in {s}: {s}, not {s}\n", .{ row[0], row[1], answer, row[2] });
    };
    try testing.expectEqualStrings("", wrong.items);
}

test "fit-content() of a length is a width, a limit and a flex basis no less than the longest word and no more than the line" {
    try helpers.onFreshThread(sizes);
}

fn changes() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.body.innerHTML = '<div id="a" style="width: 400px"><div id="t" style="font: 10px/1 Ahem; width: fit-content(20%)">XXXX XX XXX</div></div>';
        \\globalThis.at = () => t.offsetWidth;
    );
    for ([_][2][]const u8{
        .{ "at()", "80" },
        .{ "a.style.width = '450px'; at()", "90" },
        .{ "a.style.width = '100px'; at()", "40" },
        .{ "t.style.width = 'fit-content(70px)'; at()", "70" },
        .{ "t.style.width = 'fit-content(75px)'; at()", "75" },
        .{ "t.firstChild.data = 'XX XX'; at()", "50" },
        .{ "t.firstChild.data = 'XXXXXXXXX'; at()", "90" },
        .{ "t.style.width = 'fit-content'; at()", "90" },
        .{ "t.firstChild.data = 'XXXX XXXX XXXX'; at()", "100" },
        .{ "t.style.width = 'fit-content(75px)'; at()", "75" },
        .{ "getComputedStyle(t).width", "75px" },
        .{ "t.style.width", "fit-content(75px)" },
    }) |case| {
        const found = try page.evaluate(case[0]);
        defer testing.allocator.free(found);
        testing.expectEqualStrings(case[1], found) catch |err| {
            std.debug.print("{s}\n", .{case[0]});
            return err;
        };
    }
}

test "a width of fit-content() follows its container, its contents and its own value" {
    try helpers.onFreshThread(changes);
}
