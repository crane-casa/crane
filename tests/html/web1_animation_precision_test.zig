//! What an animation is made of is counted with as the page says it, not as its text has it, which has six digits
//! (GitHub #1908); and commitStyles() of an animation that waits writes what stands under it (GitHub #1910).
const std = @import("std");
const helpers = @import("edges_node_holders_helpers.zig");

fn expectScript(page: helpers.Page, source: []const u8, expected: []const u8) !void {
    const value = try page.evaluate(source);
    defer std.testing.allocator.free(value);
    std.testing.expectEqualStrings(expected, value) catch |err| {
        std.debug.print("script: {s}\n", .{source});
        return err;
    };
}

fn precision() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\const sheet = document.createElement('style');
        \\sheet.textContent = `
        \\  @keyframes line { from { outline-width: 0px } to { outline-width: 10px } }
        \\  @keyframes wide { from, to { width: 33.3333333333% } }
        \\  @keyframes shade { from { color: rgba(0, 0, 0, 0.431372549) } to { color: rgba(0, 0, 0, 0.980392157) } }
        \\  @keyframes part { from { outline-width: 0px; animation-timing-function: cubic-bezier(0, 0.2333333333333333, 1, 0.2333333333333333) } to { outline-width: 10px } }
        \\  div { outline: solid; outline-width: 0px }
        \\  #outer { width: 300px }`;
        \\document.head.appendChild(sheet);
        \\document.body.innerHTML = '<div id=outer><div id=a></div></div>';
        \\globalThis.a = document.getElementById('a');
        \\globalThis.easing = 'cubic-bezier(0, 0.2333333333333333, 1, 0.2333333333333333)';
        \\globalThis.cs = (p) => getComputedStyle(a).getPropertyValue(p);
    );
    // A transition's timing function.
    try page.run("a.style.transition = 'outline-width 100s -50s ' + easing; cs('outline-width'); a.style.outlineWidth = '10px';");
    try expectScript(page, "cs('outline-width')", "3px");
    try expectScript(page, "a.getAnimations()[0].effect.getTiming().easing", "cubic-bezier(0, 0.233333, 1, 0.233333)");
    try page.run("a.style.cssText = '';");
    // A CSS animation's, from the element's style and from a keyframe.
    try page.run("a.style.animation = 'line 100s -50s ' + easing;");
    try expectScript(page, "cs('outline-width')", "3px");
    try page.run("a.style.animation = 'part 100s -50s';");
    try expectScript(page, "cs('outline-width')", "3px");
    // The values of a keyframe: a rule's and a script's.
    try page.run("a.style.animation = 'wide 100s -50s';");
    try expectScript(page, "a.getBoundingClientRect().width.toFixed(4)", "100.0000");
    try expectScript(page, "a.getAnimations()[0].effect.getKeyframes()[0].width", "33.3333%");
    try page.run("a.style.animation = 'shade 100s -30s linear';");
    try expectScript(page, "cs('color')", "rgba(0, 0, 0, 0.596)");
    try page.run("a.style.animation = ''; globalThis.one = a.animate({ width: ['33.3333333333%', '33.3333333333%'] }, 1000); one.pause();");
    try expectScript(page, "a.getBoundingClientRect().width.toFixed(4)", "100.0000");
    try page.run("one.effect.setKeyframes([{ width: '33.3333333333%' }, { width: '33.3333333333%' }]);");
    try expectScript(page, "a.getBoundingClientRect().width.toFixed(4)", "100.0000");
    // A copy of an effect has the values themselves too.
    try page.run("globalThis.two = new Animation(new KeyframeEffect(one.effect), document.timeline); one.cancel(); two.pause();");
    try expectScript(page, "a.getBoundingClientRect().width.toFixed(4)", "100.0000");
    try expectScript(page, "two.effect.getKeyframes()[0].width", "33.3333%");
}

test "an animation counts with the numbers of the page, not with their six digits (GitHub #1908)" {
    try helpers.onFreshThread(precision);
}

fn waitingCommit() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.body.innerHTML = '<div id=a style="opacity: 0.1"></div>';
        \\globalThis.a = document.getElementById('a');
        \\const one = a.animate({ opacity: 0.2 }, 1000), two = a.animate({ opacity: 0.5, '--x': 'y' }, { duration: 1000, delay: 1000 });
        \\one.currentTime = 500; two.currentTime = 500;
        \\two.commitStyles(); one.cancel(); two.cancel();
    );
    try expectScript(page, "a.style.opacity", "0.15");
    // Nothing stands under it: the value that the element has by itself.
    try page.run(
        \\a.style.cssText = 'opacity: 0.1';
        \\const three = a.animate({ marginLeft: '7px' }, { duration: 1000, delay: 1000 });
        \\three.currentTime = 500; three.commitStyles(); three.cancel();
    );
    try expectScript(page, "a.style.marginLeft + ' ' + a.style.opacity", "0px 0.1");
}

test "commitStyles() of an animation that has not begun writes what stands under it (GitHub #1910)" {
    try helpers.onFreshThread(waitingCommit);
}
