//! offsetParent, offsetTop and offsetLeft of an element that a component shows in a positioned box of its own shadow tree (CSSOM View 7): the
//! box is hidden from the element, so it is passed over. The offsetParent was the component, and the distance the one to the hidden box.
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");
const Browser = @import("browser").Browser;

const page =
    \\<!doctype html><style>body { margin: 0 } #around { position: relative; top: 7px; border: 3px solid } p { margin: 0; height: 20px }</style>
    \\<x-card><p id=p>text</p></x-card>
    \\<div id=around><x-card><p id=inside>text</p></x-card></div>
    \\<x-outer><p id=twice>text</p></x-outer>
    \\<x-fixed><p id=held>text</p></x-fixed>
    \\<script>
    \\const card = '<div style="position: relative; margin: 40px; border: 5px solid; padding: 10px"><slot></slot></div>';
    \\for (const host of document.querySelectorAll('x-card')) { host.style.display = 'block'; host.attachShadow({mode: 'open'}).innerHTML = card; }
    \\const outer = document.querySelector('x-outer').attachShadow({mode: 'closed'});
    \\outer.innerHTML = '<section style="position: absolute; top: 40px; left: 50px"><span><slot></slot></span></section>';
    \\outer.querySelector('span').attachShadow({mode: 'open'}).innerHTML = '<div style="position: absolute; top: 200px; margin-left: 100px"><slot></slot></div>';
    \\const fixed = document.querySelector('x-fixed').attachShadow({mode: 'open'});
    \\fixed.innerHTML = '<div style="position: fixed; top: 9px; left: 4px; padding: 6px"><slot></slot></div>';
    \\const tell = e => (e.offsetParent && (e.offsetParent.id || e.offsetParent.localName)) + ' ' + e.offsetTop + ' ' + e.offsetLeft;
    \\</script>
;

const rows = [_]struct { []const u8, []const u8 }{
    // 40 of margin, 5 of the hidden box's own border and 10 of its padding.
    .{ "tell(p)", "body 55 55" },
    .{ "tell(inside)", "around 55 55" },
    .{ "tell(twice)", "body 240 150" },
    // Behind a fixed box there is none.
    .{ "tell(held)", "null 15 10" },
    // In its own tree nothing is hidden.
    .{ "tell(document.querySelector('x-card').shadowRoot.firstChild)", "body 40 40" },
    .{ "tell(fixed.firstChild)", "null 9 4" },
    .{ "tell(around)", "body 137 0" },
};

fn asked() !void {
    const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "" });
    defer browser.deinit();
    try browser.navigate("about:blank", .window);
    const context = browser.current_context.?;
    try context.loadHTML(page, .{ .base_url = "http://offsets.test/" });
    var failed = false;
    for (rows) |row| {
        const said = try context.evaluateScriptToString(row[0], testing.allocator);
        defer testing.allocator.free(said);
        if (std.mem.eql(u8, said, row[1])) continue;
        failed = true;
        std.debug.print("{s}: want {s}, got {s}\n", .{ row[0], row[1], said });
    }
    if (failed) return error.TestUnexpectedResult;
}

test "a slotted element's offsets pass over the boxes of the shadow tree that it is shown in" {
    try helpers.onFreshThread(asked);
}
