//! Lane speedo1 (GitHub #1975): what an effect does to an element's `display` is the update's to see.
//!
//! CSS Animations 2 2.1 ends what runs below an element that comes to have no box, and CSS Transitions 2 3 ends its transitions. The
//! update of the styles went to the elements that a change of the document marked; an effect of `display` that ends, or is let go,
//! changes no document, and marked none. The animations in the element ran on until something else read their elements' styles: as a
//! rule the look for the pictures in it, for which such an effect asks.
const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const helpers = @import("edges_node_holders_helpers.zig");
const give_up = @import("give_up");

const Page = helpers.Page;

/// The animations of the page that run, asked without a read of any style.
fn running(page: Page) !usize {
    const registry = dom.animations.registry.of(page.browser.current_context.?.document_instance.?.ctx) orelse return error.NoRegistry;
    var count: usize = 0;
    for (registry.animations.items) |link| {
        const animation = dom.animations.hooks.animationOf(link.get() orelse continue) orelse continue;
        if (animation.playState() == .running) count += 1;
    }
    return count;
}

/// The page has two frames more. (It is not idle after them, while an animation runs.)
fn frames(page: Page) !void {
    try page.run("globalThis.frames_ = 0; requestAnimationFrame(() => requestAnimationFrame(() => { frames_ = 2; }));");
    const give: give_up.Deadline = .default();
    while (true) {
        const had = try page.evaluate("String(frames_)");
        defer testing.allocator.free(had);
        if (std.mem.eql(u8, had, "2")) return;
        try give.check("two frames");
        try page.turn();
    }
}

fn effectHides() !void {
    const page = try Page.open();
    defer page.close();
    try page.run(
        \\document.head.innerHTML = '<style>@keyframes turns { to { rotate: 1turn } } .turns { animation: turns 100s }</style>';
        \\document.body.innerHTML = '<div id=e style="display: none"><p><b class=turns></b></p></div>';
        \\globalThis.shows = e.animate({ display: ['block', 'block'] }, 100000);
    );
    try frames(page);
    const document = page.browser.current_context.?.document_instance.?;
    // The script's, and with the box that it gives the element the one below.
    try testing.expectEqual(@as(usize, 2), try running(page));
    try page.run("shows.cancel();");
    dom.style.engine.recalculateStyles(document);
    try testing.expectEqual(@as(usize, 0), try running(page));
    // And it begins again where the element is shown.
    try page.run("shows.play();");
    dom.style.engine.recalculateStyles(document);
    try testing.expectEqual(@as(usize, 2), try running(page));
}

test "speedo1: what runs below an element ends with the update after an effect has hidden it" {
    try helpers.onFreshThread(effectHides);
}
