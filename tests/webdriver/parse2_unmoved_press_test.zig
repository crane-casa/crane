//! A press at a place that no action has moved the mouse to is no move: a page that has the pointer lock took the one that came before it for
//! a move with no button held (GitHub #1095; pointerlock/pointerlock-maintains-mousedown.html of WPT).
const std = @import("std");
const testing = std.testing;
const h = @import("harness.zig");

const page =
    \\<!doctype html><body>
    \\<script>
    \\globalThis.seen = [];
    \\for (const type of ['mouseover', 'mousemove', 'mousedown', 'mouseup']) document.addEventListener(type, e => seen.push(type + ' ' + e.buttons), true);
    \\</script>
    \\</body>
;

fn seen(harness: *h.Harness) ![]u8 {
    return harness.eval("const s = seen.join(', '); seen.length = 0; return s;");
}

fn presses() !void {
    var harness = try h.Harness.start(page);
    defer harness.deinit();
    const press = "{\"actions\":[{\"type\":\"pointer\",\"id\":\"a\",\"actions\":[{\"type\":\"pointerDown\",\"button\":0},{\"type\":\"pointerMove\",\"x\":5,\"y\":5},{\"type\":\"pointerUp\",\"button\":0}]}]}";
    // The boundary event is fired, for the element under the mouse is another one than before.
    for ([_][]const u8{ "\"mouseover 0, mousedown 1, mousemove 1, mouseup 0\"", "\"mousedown 1, mousemove 1, mouseup 0\"" }) |want| {
        const pressed = try harness.send(.perform_actions, press);
        defer pressed.deinit();
        _ = try pressed.data();
        const said = try seen(&harness);
        defer testing.allocator.free(said);
        try testing.expectEqualStrings(want, said);
        const released = try harness.send(.release_actions, "{}");
        defer released.deinit();
        _ = try released.data();
    }
    // A move that goes nowhere from there is one all the same.
    const stays = try harness.send(.perform_actions, "{\"actions\":[{\"type\":\"pointer\",\"id\":\"a\",\"actions\":[{\"type\":\"pointerMove\",\"origin\":\"pointer\",\"x\":0,\"y\":0}]}]}");
    defer stays.deinit();
    _ = try stays.data();
    const said = try seen(&harness);
    defer testing.allocator.free(said);
    try testing.expectEqualStrings("\"mousemove 0\"", said);
}

test "a press where no action moved the mouse is no move (GitHub #1095)" {
    try h.onFreshThread(presses);
}
