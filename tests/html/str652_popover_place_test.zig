//! A popover that opens is there for the next click, and one that closes is not.

const std = @import("std");
const testing = std.testing;
const interfaces = @import("interfaces");
const html = @import("html");
const helpers = @import("edges_node_holders_helpers.zig");
const harness = @import("editing4_harness.zig");

fn hitAt(page: helpers.Page, x: f64, y: f64) ![]const u8 {
    const document = page.browser.current_context.?.document_instance.?;
    const hit = html.pointer_point.elementAt(document, .{ .x = x, .y = y }) orelse return "nothing";
    const id = try interfaces.Element.get_id(hit);
    return if (id.asSlice().len == 0) "another" else id.asSlice();
}

fn opensAndCloses() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.body.innerHTML = `<style>* { margin: 0; padding: 0; border: 0 } #under { position: absolute; left: 200px; top: 0; width: 100px; height: 100px }
        \\[popover], dialog { position: fixed; inset: auto; left: 200px; top: 0; width: 100px; height: 100px }</style><div id=under></div><div id=pop popover>pop</div><dialog id=dialog>dialog</dialog>`;
        \\globalThis.box = e => { const r = e.getBoundingClientRect(); return [r.x, r.y, r.width, r.height].join(); };
    );
    try testing.expectEqualStrings("under", try hitAt(page, 250, 50));
    for ([_][3][]const u8{ .{ "pop.showPopover()", "pop.hidePopover()", "pop" }, .{ "dialog.show()", "dialog.close()", "dialog" }, .{ "dialog.showModal()", "dialog.close()", "dialog" } }) |step| {
        errdefer std.debug.print("{s}\n", .{step[0]});
        try page.run(step[0]);
        try testing.expectEqualStrings(step[2], try hitAt(page, 250, 50));
        try page.run(step[1]);
        try testing.expectEqualStrings("under", try hitAt(page, 250, 50));
        try page.run(step[0]);
        try harness.expectEval(page, if (step[2][0] == 'p') "box(pop)" else "box(dialog)", "200,0,100,100");
        try page.run(step[1]);
        try harness.expectEval(page, if (step[2][0] == 'p') "box(pop)" else "box(dialog)", "0,0,0,0");
    }
}

test "a popover and a dialog are at their place from the call that opens them to the one that closes them" {
    try helpers.onFreshThread(opensAndCloses);
}
