//! An effect that is yet to come makes its element hold what is fixed in it, or stand on a layer of its own, before it has a value, so the index of who is animated has it. Whether it is
//! yet to come goes by which way its animation plays as well: one that is turned round at its end is, from the frame on in which that happens (GitHub #2650).
//!
//! A Debug build holds the index to every animation in each frame (effect_stack.zig `assertIndexed`).
const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const helpers = @import("edges_node_holders_helpers.zig");

fn playsBack() !void {
    const page = try helpers.Page.open();
    defer page.close();
    // One after the other: an index that something else moves in the same frame is made anew. Of some the time at which they are turned round is a last digit behind their end.
    try page.run(
        \\globalThis.done = false; const e = document.createElement('p'); document.body.append(e);
        \\(function next(left) {
        \\  if (left === 0) { done = true; return; }
        \\  const a = e.animate({ filter: ['none', 'blur(3px)'] }, 100 + left / 7); a.finish(); a.reverse(); getComputedStyle(e).filter;
        \\  requestAnimationFrame(() => { a.cancel(); next(left - 1); });
        \\})(40);
    );
    const waiting: give_up.Deadline = .default();
    while (waiting.on("the animations that play back")) {
        const got = try page.evaluate("done");
        defer testing.allocator.free(got);
        if (std.mem.eql(u8, got, "true")) return;
        _ = try page.browser.runEventLoopBlocking(5);
    }
    return error.NeverHappened;
}

test "an effect whose animation is turned round at its end is one that is yet to come" {
    try helpers.onFreshThread(playsBack);
}
