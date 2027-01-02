//! What an element inherits goes to its new value by the element's own transition, whether the one above it is the first of its page that an animation is on or the third (GitHub #2676).
const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const dom = @import("dom");
const give_up = @import("give_up");
const helpers = @import("edges_node_holders_helpers.zig");

fn until(page: helpers.Page, source: []const u8) !void {
    const waiting: give_up.Deadline = .default();
    while (waiting.on(source)) {
        const got = try page.evaluate(source);
        defer testing.allocator.free(got);
        if (std.mem.eql(u8, got, "true")) return;
        _ = try page.browser.runEventLoopBlocking(5);
    }
    return error.NeverHappened;
}

/// What has the transition: a child, what is in one, and what the page makes in one.
const Inside = struct { html: []const u8, rule: []const u8, read: []const u8 };
const insides = [_]Inside{
    .{ .html = "y<i>x</i>", .rule = "i", .read = "e.querySelector('i')" },
    .{ .html = "y<b>z<i>x</i></b>", .rule = "i", .read = "e.querySelector('i')" },
    .{ .html = "y<b>z</b>", .rule = "b::before { content: 'x' } b::before", .read = "e.querySelector('b'), '::before'" },
};

/// What is read before the first animation, and on which elements there is one.
const reads = [_][]const u8{ "", "document.body.offsetHeight", "rows[2].getAnimations({ subtree: true })", "rows.forEach((e) => getComputedStyle(@READ@).color)" };
const animations = [_][]const u8{ "", "rows.forEach((e) => e.animate({}, { duration: 0, fill: 'both' }))", "rows.forEach((e) => e.animate({}, 1e6))", "rows[0].animate({}, 1e6)", "rows.forEach((e) => e.animate({ borderTopColor: 'currentcolor' }, { duration: 0, fill: 'both' }))", "rows.forEach((e) => e.animate({ opacity: 0.5 }, 1e6))" };

fn eachGoesThere() !void {
    var wrong: usize = 0;
    // (A Debug build makes each style in full, but where it is told to take what is known as the others do.)
    for ([_]bool{ true, false }) |takes_known| for (insides) |inside| for (reads) |read| for (animations) |animate| {
        const page = try helpers.Page.open();
        defer page.close();
        const source = try std.mem.concat(testing.allocator, u8, &.{
            "const w = window;",
            \\const d = w.document, next = (f) => w.requestAnimationFrame(f), { getComputedStyle } = w; globalThis.over = false;
            \\d.head.innerHTML = `<style>@property --l { syntax: "<length>"; inherits: true; initial-value: 2px } @RULE@ { transition: --l 1000s }</style>`; d.body.insertAdjacentHTML('beforeend', '<div>@HTML@</div>'.repeat(3));
            \\const rows = [...d.querySelectorAll('div')], document_ = d; globalThis.ran = [0, 0, 0]; rows.forEach((e, n) => e.addEventListener('transitionrun', () => ran[n]++));
            \\next(() => { { const document = d;
            ,
            read,
            ";",
            animate,
            \\; } next(() => next(() => { rows.forEach((e) => e.style.setProperty('--l', '1px')); next(() => next(() => next(() => {
            \\  globalThis.said = ran.join() + ' ' + rows.map((e) => parseFloat(getComputedStyle(@READ@).getPropertyValue('--l')) > 1.5).join(); globalThis.over = true })) ) })) });
        });
        defer testing.allocator.free(source);
        var text: []u8 = try testing.allocator.dupe(u8, source);
        defer testing.allocator.free(text);
        for ([_][2][]const u8{ .{ "@RULE@", inside.rule }, .{ "@HTML@", inside.html }, .{ "@READ@", inside.read } }) |part| {
            const with = try std.mem.replaceOwned(u8, testing.allocator, text, part[0], part[1]);
            testing.allocator.free(text);
            text = with;
        }
        if (builtin.mode == .debug) (try (dom.style.engine.engineOf(page.browser.current_context.?.document_instance.?) orelse return error.NoStyleEngine).ensureRare()).takes_known = takes_known;
        try page.run(text);
        try until(page, "over");
        const got = try page.evaluate("said");
        defer testing.allocator.free(got);
        if (std.mem.eql(u8, got, "1,1,1 true,true,true")) continue;
        wrong += 1;
        std.debug.print("{s}, takes what is known: {}, read: '{s}', animated: '{s}': {s}\n", .{ inside.html, takes_known, read, animate, got });
    };
    try testing.expectEqual(0, wrong);
}

test "each of three elements goes to an inherited value by its transition, with an animation on the ones above, or one that moves nothing" {
    try helpers.onFreshThread(eachGoesThere);
}
