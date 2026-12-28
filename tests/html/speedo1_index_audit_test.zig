//! The index of which effects are for which element is built again for the elements that were given something, and is otherwise as it was
//! (dom.animations.effect_stack `buildGiven`; GitHub #1543, #2096). So each way in which an effect stops to apply with nothing said of it has to be
//! seen there: here, an effect that a script holds while its animation is collected.
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

/// `where` gets another animation, and a style is read.
fn anEffectWithoutItsAnimation(comptime where: []const u8) !void {
    const page = try helpers.Page.open();
    defer page.close();
    // Nobody keeps it: it stands (no frame is asked for, and no event waits for one), and its element is in no document.
    try page.run(
        \\globalThis.e = document.createElement('div'); globalThis.shown = document.body.appendChild(document.createElement('p'));
        \\(() => { const a = new Animation(new KeyframeEffect(e, { opacity: [0, 0.5] }, 1000)); a.currentTime = 500; globalThis.effect = a.effect; })();
        \\// The index is built with it.
        \\getComputedStyle(shown).opacity;
    );
    try page.run("collectNow();");
    // That element alone is built again.
    try page.run("globalThis.b = " ++ where ++ ".animate({ opacity: [0.25, 0.25] }, { duration: 100000, fill: 'both' }); b.pause();");
    try page.run(
        \\getComputedStyle(shown).opacity;
        \\// The new one alone: 2 where the first was not collected.
        \\globalThis.said = document.getAnimations().length + e.getAnimations().length + ' ' + (effect.target === e);
    );
    const said = try page.evaluate("said");
    defer testing.allocator.free(said);
    try testing.expectEqualStrings("1 true", said);
}

fn itsElement() !void {
    try anEffectWithoutItsAnimation("e");
}

fn anotherElement() !void {
    try anEffectWithoutItsAnimation("shown");
}

test "an effect that a script holds after its animation was collected is no more in the index when its element gets another one" {
    try helpers.onFreshThread(itsElement);
}

test "nor when another element gets one" {
    try helpers.onFreshThread(anotherElement);
}
