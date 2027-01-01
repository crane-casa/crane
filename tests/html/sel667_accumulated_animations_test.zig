//! An endless animation whose iterations add up (Web Animations 2, `iterationComposite`) has the right value in a late iteration, and one whose size does not depend on how many went before (GitHub #2324). Crane had
//! added one after the other: a length became an expression within an expression, too deep to be worked out after some hundred.
//!
//! The rows are those of Firefox 162 and Safari 27.3 where the two agree: a plain length, the first of the nested ones, a whole number and an angle. The later nested lengths are Firefox's, for Safari goes from one keyframe to the
//! other in one step there (6,006 and 8,008), and a matrix has the angle, the lean and the
//! scales that so many of it come to (docs/deviations.md; Safari, whose numbers stood here, takes one apart in another way). Chrome 160 does not add iterations up.
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

const a = testing.allocator;

const Row = struct { property: []const u8, from: []const u8, to: []const u8, iteration: u32, is: []const u8 };

const rows = [_]Row{
    .{ .property = "width", .from = "1px", .to = "2px", .iteration = 1_000_000, .is = "2.00000e+6" },
    .{ .property = "width", .from = "min(10%, 5px)", .to = "calc(min(10%, 5px) + 1px)", .iteration = 3, .is = "23.2500" },
    .{ .property = "width", .from = "min(10%, 5px)", .to = "calc(min(10%, 5px) + 1px)", .iteration = 1000, .is = "6005.25" },
    .{ .property = "marginLeft", .from = "max(1%, 2px)", .to = "clamp(1px, 2%, 9px)", .iteration = 1000, .is = "8005.00" },
    .{ .property = "zIndex", .from = "1", .to = "2", .iteration = 1000, .is = "2001.00" },
    .{ .property = "rotate", .from = "1deg", .to = "41deg", .iteration = 10, .is = "421.000" },
    .{ .property = "transform", .from = "matrix(1, 0, 0, 1, 0, 0)", .to = "matrix(1, .1, .2, 1, 5, 5)", .iteration = 10, .is = "0.548685" },
    .{ .property = "transform", .from = "matrix(1, 0, 0, 1, 0, 0)", .to = "matrix(1.1, .1, .1, 1.1, 5, 5)", .iteration = 1000, .is = "-96.2306" },
};

fn values() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run("document.body.innerHTML = '<div style=\"width: 400px\"><div id=one>x</div></div>'; globalThis.at = (property, from, to, iteration) => { const all = one.animate({ [property]: [from, to] }, { duration: 16, iterations: Infinity, iterationComposite: 'accumulate' }); all.pause(); all.currentTime = 16 * iteration + 4; const is = getComputedStyle(one)[property]; all.cancel(); return Number(/-?[\\d.]+(e[+-]?\\d+)?/.exec(is)[0]).toPrecision(6); };");
    var failed: usize = 0;
    for (rows) |row| {
        const script = try std.fmt.allocPrint(a, "at('{s}', '{s}', '{s}', {d})", .{ row.property, row.from, row.to, row.iteration });
        defer a.free(script);
        const said = try page.evaluate(script);
        defer a.free(said);
        if (std.mem.eql(u8, said, row.is)) continue;
        failed += 1;
        std.debug.print("{s} from {s} to {s} in iteration {d}: {s}, not {s}\n", .{ row.property, row.from, row.to, row.iteration, said, row.is });
    }
    try testing.expectEqual(0, failed);
}

test "what iterations add up to is right in a late one" {
    try helpers.onFreshThread(values);
}

/// Two lists of functions that do not go together: what the second one adds is a matrix, whatever is in it. (The first two rows of each are those of
/// web-animations/animation-model/keyframe-effects/effect-value-iteration-composite-operation.html.)
const mismatched = [_]struct { []const u8, []const u8, f64, []const u8 }{
    .{ "translateX(0px) scale(2)", "scale(3) translateX(10px)", 2, "matrix(6, 0, 0, 6, 60, 0)" },
    .{ "translateX(0px) scale(2)", "scale(3) translateX(10px)", 2.5, "matrix(6.5, 0, 0, 6.5, 135, 0)" },
    .{ "translateX(0px)", "scale(2) translateX(10px)", 2, "matrix(3, 0, 0, 3, 40, 0)" },
    .{ "translateX(0px)", "scale(2) translateX(10px)", 2.5, "matrix(3.5, 0, 0, 3.5, 80, 0)" },
    // Half a turn about an axis that is none of the three, made of twelve.
    .{ "none", "rotate3d(1, 1, 0, 15deg)", 12, "matrix3d(0, 1, 0, 0, 1, 0, 0, 0, 0, 0, -1, 0, 0, 0, 0, 1)" },
};

fn lists() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run("document.body.innerHTML = '<div id=one>x</div>'; globalThis.at = (from, to, iterations) => { const all = one.animate({ transform: [from, to] }, { duration: 16, iterations: Infinity, iterationComposite: 'accumulate' }); all.pause(); all.currentTime = 16 * iterations; const is = getComputedStyle(one).transform; all.cancel(); return is; };");
    var failed: usize = 0;
    for (mismatched) |row| {
        const script = try std.fmt.allocPrint(a, "at('{s}', '{s}', {d})", .{ row[0], row[1], row[2] });
        defer a.free(script);
        const said = try page.evaluate(script);
        defer a.free(said);
        if (std.mem.eql(u8, said, row[3])) continue;
        failed += 1;
        std.debug.print("{s} to {s} after {d} iterations: {s}, not {s}\n", .{ row[0], row[1], row[2], said, row[3] });
    }
    try testing.expectEqual(0, failed);
}

test "iterations add up as matrices where the functions of the two keyframes do not go together" {
    try helpers.onFreshThread(lists);
}
