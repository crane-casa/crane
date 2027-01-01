//! The events of one transition, and of one CSS animation, come in the order in which they were queued (Web Animations 1, 4.4 step 6): its end was told before its
//! beginning where it was ended before the frame that tells of both (GitHub #2600). "Positions of cancelled animations sort before positions of animations that have
//! not been cancelled" (CSS Animations 2, 2.2) is for two animations, and an animation has one position for all that is told of it.
const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const helpers = @import("edges_node_holders_helpers.zig");
const Page = helpers.Page;

/// `before` is done in a frame, `after` in the task behind it, whose events wait for the next frame with those of the first: what is told, each with what it is of and where. (What the case before tells of its elements as they go is its own.)
fn told(page: Page, before: []const u8, after: []const u8, expected: []const u8) !void {
    const source = try std.mem.concat(testing.allocator, u8, &.{
        "{ document.body.innerHTML = '<p id=a></p><p id=b></p>'; const own = globalThis.heard = []; globalThis.over = false; a.offsetHeight;",
        "for (const type of ['transitionrun', 'transitionstart', 'transitionend', 'transitioncancel', 'animationstart', 'animationend', 'animationcancel']) for (const p of [a, b]) p.addEventListener(type, (e) => own.push([e.type, p.id, e.propertyName ?? e.animationName].join(' ')));",
        "requestAnimationFrame(() => { ",
        before,
        "; setTimeout(() => { ",
        after,
        "; a.offsetHeight; requestAnimationFrame(() => requestAnimationFrame(() => { over = true })) }) }) }",
    });
    defer testing.allocator.free(source);
    try page.run(source);
    const waiting: give_up.Deadline = .default();
    while (waiting.on("two frames")) {
        const got = try page.evaluate("over");
        defer testing.allocator.free(got);
        if (std.mem.eql(u8, got, "true")) break;
        _ = try page.browser.runEventLoopBlocking(5);
    }
    const got = try page.evaluate("heard.join(', ')");
    defer testing.allocator.free(got);
    errdefer std.debug.print("{s}\n{s}\n", .{ before, after });
    try testing.expectEqualStrings(expected, got);
}

fn inOrder() !void {
    const page = try Page.open();
    defer page.close();
    try page.run(
        \\document.head.innerHTML = `<style>
        \\  p { color: rgb(0, 0, 0); top: 0; transition: color 100s linear, top 100s linear } .on { color: rgb(9, 9, 9) } .up { top: 9px } .still { transition: none }
        \\  @keyframes one { to { left: 9px } } @keyframes two { to { left: 7px } } .one { animation: one 100s } .both { animation: one 100s, two 100s } .two { animation: two 100s }
        \\</style>`
    );
    // Its beginning, and then its end.
    try told(page, "a.className = 'on'", "a.className = 'on still'", "transitionrun a color, transitionstart a color, transitioncancel a color");
    try told(page, "a.className = 'one'", "a.className = ''", "animationstart a one, animationcancel a one");
    // Of two of one element the one that was cancelled is first, with all that is told of it, though its name is the later one.
    try told(page, "a.className = 'on up'", "a.style.transitionProperty = 'color'", "transitionrun a top, transitionstart a top, transitioncancel a top, transitionrun a color, transitionstart a color");
    try told(page, "a.className = 'both'", "a.className = 'one'", "animationstart a two, animationcancel a two, animationstart a one");
    try told(page, "a.className = 'both'", "a.className = 'two'", "animationstart a one, animationcancel a one, animationstart a two");
    // Of two elements the first one's are first, cancelled or not.
    try told(page, "a.className = b.className = 'on'", "b.className = 'on still'", "transitionrun a color, transitionstart a color, transitionrun b color, transitionstart b color, transitioncancel b color");
}

test "what is told of a transition or an animation that was ended at once begins with its beginning" {
    try helpers.onFreshThread(inOrder);
}
