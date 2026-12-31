//! A button goes down or up, or the mouse goes on, where the page changed under it, with no frame in between: the page hears first what the mouse
//! is over now (GitHub #2335). Pointer Events 4, 3.1.3 and 3.1.4: the boundary events that a change of the layout makes due may be delayed, and are
//! sent before the event that is dispatched next, as in Chrome 160 and Firefox 162
//! (wpt-results/lanes/cmds1/t65-client/evidence/due.py, due-move.py). `buttons` says already what the event says that they come before, as in Chrome; in Firefox
//! what it was until then. (tests/devtools/str652_still_mouse_test.zig has those that come with a frame.)

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const html = @import("html");
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

const user_input = html.user_input;
const Page = helpers.Page;

const markup =
    \\document.body.innerHTML = `<div id=outer style="height: 50px"><div id=child style="height: 50px"></div></div><div id=low style="height: 50px"></div>`;
    \\globalThis.said = [];
    \\for (const type of ['pointerover', 'pointerout', 'pointerdown', 'pointerup', 'pointermove', 'mouseover', 'mouseout', 'mousedown', 'mouseup', 'mousemove', 'click'])
    \\  document.addEventListener(type, e => said.push(type + ' ' + e.target.id + (/over|out/.test(type) ? '(' + (e.relatedTarget?.id ?? '-') + ',' + e.buttons + (e.shiftKey ? ',shift' : '') + ')' : '')), true);
    \\globalThis.heard = () => said.splice(0).join(' ') + ' | ' + [...document.querySelectorAll('[id]:hover')].map(e => e.id).join(' ');
;

const Step = union(enum) { down, up, move: f64, run: []const u8, heard: []const u8 };

const cases = [_][]const Step{
    // What the press takes away is not under the mouse when the button goes up.
    &.{ .{ .run = "child.addEventListener('mousedown', () => child.remove())" }, .down, .up, .{ .heard = "pointerdown child mousedown child pointerover outer(outer,0,shift) mouseover outer(outer,0,shift) pointerup outer mouseup outer | outer" } },
    // Nor what it only hides.
    &.{ .{ .run = "child.addEventListener('mousedown', () => { child.style.display = 'none' })" }, .down, .up, .{ .heard = "pointerdown child mousedown child pointerout child(outer,0,shift) pointerover outer(child,0,shift) mouseout child(outer,0,shift) mouseover outer(child,0,shift) pointerup outer mouseup outer click outer | outer" } },
    // Before a press as well.
    &.{ .{ .run = "child.remove()" }, .down, .up, .{ .heard = "pointerover outer(outer,1,shift) mouseover outer(outer,1,shift) pointerdown outer mousedown outer pointerup outer mouseup outer click outer | outer" } },
    // The same element is come over again, for it was gone.
    &.{ .{ .run = "child.addEventListener('mousedown', () => { const c = child; c.remove(); outer.append(c) })" }, .down, .up, .{ .heard = "pointerdown child mousedown child pointerover child(outer,0,shift) mouseover child(outer,0,shift) pointerup child mouseup child click child | outer child" } },
    // A move goes on from what came in the place of what is gone, within that and out of it. From what the page only changed it goes at once.
    &.{ .{ .run = "child.addEventListener('click', () => child.remove())" }, .down, .up, .{ .run = "said.length = 0" }, .{ .move = 50 }, .{ .heard = "pointerover outer(outer,0) mouseover outer(outer,0) pointerout outer(low,0) pointerover low(outer,0) mouseout outer(low,0) mouseover low(outer,0) pointermove low mousemove low | low" } },
    &.{ .{ .run = "child.addEventListener('click', () => child.remove())" }, .down, .up, .{ .run = "said.length = 0" }, .{ .move = 5 }, .{ .heard = "pointerover outer(outer,0) mouseover outer(outer,0) pointermove outer mousemove outer | outer" } },
    &.{ .{ .run = "child.addEventListener('click', () => { child.style.display = 'none' })" }, .down, .up, .{ .run = "said.length = 0" }, .{ .move = 50 }, .{ .heard = "pointerout child(low,0) pointerover low(child,0) mouseout child(low,0) mouseover low(child,0) pointermove low mousemove low | low" } },
    // What a listener takes away meanwhile is not gone to.
    &.{ .{ .run = "child.addEventListener('click', () => child.remove()); outer.addEventListener('mouseover', () => low.remove(), { once: true })" }, .down, .up, .{ .run = "said.length = 0" }, .{ .move = 50 }, .{ .heard = "pointerover outer(outer,0) mouseover outer(outer,0) pointerout outer(,0) pointerover (outer,0) mouseout outer(,0) mouseover (outer,0) pointermove  mousemove  | " } },
    // Where nothing changed there is nothing to hear, and what the page does with a press may change all but what is under the mouse.
    &.{ .down, .up, .{ .heard = "pointerdown child mousedown child pointerup child mouseup child click child | outer child" } },
    &.{ .{ .run = "child.addEventListener('mousedown', () => document.body.append('more'))" }, .down, .up, .{ .heard = "pointerdown child mousedown child pointerup child mouseup child click child | outer child" } },
};

fn presses() !void {
    if (platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    for (cases, 0..) |steps, i| {
        errdefer std.debug.print("case {d}\n", .{i});
        const page = try Page.open();
        defer page.close();
        try page.run(markup);
        const document = page.browser.current_context.?.document_instance.?;
        const child = (try interfaces.Document.call_getElementById(document, runtime.DOMString.initInterned("child"))) orelse return error.NoChild;
        var mouse: user_input.Pointer = .{ .stays = true };
        defer user_input.pointerGone(&mouse);
        mouse.place(.{ .origin = user_input.Weak.of(child), .x = 0, .y = 0 });
        const shift: user_input.Modifiers = .{ .shift = true };
        user_input.pointerMove(&mouse, user_input.hitTest(child, 0, 0), .{});
        mouse.click_count = 1;
        try page.run("said.length = 0");
        for (steps) |step| switch (step) {
            .down => user_input.pointerDown(&mouse, 0, shift),
            .up => user_input.pointerUp(&mouse, 0, shift),
            .move => |by| {
                const at = mouse.point.?;
                const to = html.pointer_point.fromPage(document, .{ .x = at.x, .y = at.y + by });
                const under = html.pointer_point.elementAt(document, .{ .x = at.x, .y = at.y + by }) orelse return error.NothingThere;
                mouse.place(.{ .origin = user_input.Weak.of(under), .x = to.x, .y = to.y, .from_viewport = true });
                user_input.pointerMove(&mouse, under, .{});
            },
            .run => |script| try page.run(script),
            .heard => |expected| {
                const got = try page.evaluate("heard()");
                defer testing.allocator.free(got);
                try testing.expectEqualStrings(expected, got);
            },
        };
    }
}

test "a press, a release and a move find the boundary events that are due sent before them" {
    try helpers.onFreshThread(presses);
}
