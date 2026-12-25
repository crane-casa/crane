//! `mousewheel`, the name that `wheel` had before it was in a specification: a listener of it is called where the target has none of `wheel`,
//! as in Chrome and Safari, and the event has `wheelDelta`, as in all three browsers. A page that knew the old name alone heard nothing.
const std = @import("std");
const testing = std.testing;
const h = @import("harness.zig");

const page =
    \\<!doctype html><style>body { margin: 0 } #on { height: 200px }</style>
    \\<div id=on></div>
    \\<script>
    \\globalThis.seen = [];
    \\const tell = e => seen.push([e.currentTarget.id || 'window', e.type, e.deltaY, e.wheelDelta, e.wheelDeltaX, e.wheelDeltaY, e.cancelable].join(' '));
    \\</script>
;

const rows = [_]struct { []const u8, []const u8 }{
    .{ "addEventListener('mousewheel', tell, {passive: false})", "window mousewheel 100 -300 -21 -300 true" },
    // A target that listens to both is told of the one that is there.
    .{ "on.addEventListener('wheel', tell); on.addEventListener('mousewheel', tell); addEventListener('mousewheel', tell)", "on wheel 100 -300 -21 -300 true, window mousewheel 100 -300 -21 -300 true" },
    // Nobody can cancel it: the window's own are passive.
    .{ "addEventListener('mousewheel', tell)", "window mousewheel 100 -300 -21 -300 false" },
    // One that a page makes is what the page says.
    .{ "addEventListener('mousewheel', tell); on.addEventListener('wheel', tell); on.dispatchEvent(new WheelEvent('wheel', {deltaY: 100, deltaX: 7, bubbles: true})); removeEventListener('mousewheel', tell); on.removeEventListener('wheel', tell)", "on wheel 100 -100 -7 -100 false" },
};

const turn = "{\"actions\":[{\"type\":\"wheel\",\"id\":\"w\",\"actions\":[{\"type\":\"scroll\",\"x\":20,\"y\":20,\"deltaX\":7,\"deltaY\":100}]}]}";

fn heard() !void {
    var failed = false;
    for (rows) |row| {
        var harness = try h.Harness.start(page);
        defer harness.deinit();
        try harness.browser.current_context.?.runScript(row[0]);
        const answer = try harness.send(.perform_actions, turn);
        defer answer.deinit();
        _ = try answer.data();
        harness.settle();
        const said = try harness.eval("return seen.join(', ');");
        defer testing.allocator.free(said);
        const text = std.mem.trim(u8, said, "\"");
        if (std.mem.eql(u8, text, row[1])) continue;
        failed = true;
        std.debug.print("{s}\n  want {s}\n  got  {s}\n", .{ row[0], row[1], text });
    }
    if (failed) return error.TestUnexpectedResult;
}

test "a page that listens to mousewheel hears the wheel, with its wheelDelta" {
    try h.onFreshThread(heard);
}
