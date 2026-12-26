//! A `touchstart`, a `touchmove` and a `wheel` that nobody on their way can cancel say `cancelable: false` (DOM 2.8 "Observing event
//! listeners"; GitHub #1110): a page asks before it calls preventDefault(). Chrome 160 and Firefox 162 say so of all three, Safari 27.3 of
//! `wheel` (WPT dom/events/non-cancelable-when-passive/).
const std = @import("std");
const testing = std.testing;
const h = @import("harness.zig");

const page =
    \\<!doctype html><style>body { margin: 0 } #around { height: 300px } #on { height: 200px } #beside { height: 50px }</style>
    \\<div id=around><div id=on></div><div id=beside></div></div>
    \\<script>
    \\globalThis.seen = [];
    \\const tell = e => seen.push(e.type + ' ' + e.cancelable);
    \\const hear = (target, passive, ...types) => { for (const type of types) target.addEventListener(type, tell, {passive}); };
    \\const all = ['touchstart', 'touchmove', 'wheel'];
    \\</script>
;

/// What listens, and what the three events said.
const rows = [_]struct { []const u8, []const u8 }{
    // Listeners of the window, the document and the body are passive unless they say something else (DOM 2.7).
    .{ "for (const type of all) addEventListener(type, tell)", "touchstart false, touchmove false, wheel false" },
    .{ "hear(on, true, ...all)", "touchstart false, touchmove false, wheel false" },
    .{ "hear(on, true, ...all); hear(beside, false, ...all); on.addEventListener('touchend', () => {}, {passive: false})", "touchstart false, touchmove false, wheel false" },
    // One that may cancel it, anywhere on the way.
    .{ "for (const type of all) on.addEventListener(type, tell)", "touchstart true, touchmove true, wheel true" },
    .{ "hear(on, true, ...all); hear(window, false, 'touchmove')", "touchstart false, touchmove true, touchmove true, wheel false" },
    .{ "hear(on, true, ...all); around.addEventListener('wheel', () => {}, {capture: true})", "touchstart false, touchmove false, wheel true" },
    // Handlers. On a computer the touch events have theirs as content attributes alone (GitHub #145).
    .{ "on.setAttribute('ontouchstart', 'tell(event)'); on.onwheel = tell; document.body.setAttribute('ontouchmove', 'tell(event)')", "touchstart true, touchmove false, wheel true" },
    // Where the event leaves a shadow tree.
    .{ "const root = on.attachShadow({mode: 'open'}); root.innerHTML = '<p style=\"height: 100%\"></p>'; hear(root.firstChild, true, ...all); hear(around, false, 'touchstart')", "touchstart true, touchstart true, touchmove false, wheel false" },
};

const actions =
    \\{"actions":[
    \\{"type":"pointer","id":"finger","parameters":{"pointerType":"touch"},"actions":[{"type":"pointerMove","x":20,"y":20},{"type":"pointerDown","button":0},{"type":"pointerMove","x":50,"y":50},{"type":"pointerUp","button":0}]},
    \\{"type":"wheel","id":"w","actions":[{"type":"pause"},{"type":"pause"},{"type":"pause"},{"type":"pause"},{"type":"scroll","x":20,"y":20,"deltaX":0,"deltaY":10}]}]}
;

fn asked() !void {
    var failed = false;
    for (rows) |row| {
        var harness = try h.Harness.start(page);
        defer harness.deinit();
        try harness.browser.current_context.?.runScript(row[0]);
        const answer = try harness.send(.perform_actions, actions);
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

test "an event that no listener on its way can cancel is not cancelable: touchstart, touchmove and wheel (GitHub #1110)" {
    try h.onFreshThread(asked);
}
