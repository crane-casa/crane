//! A wheel input source of Perform Actions turns the wheel (WebDriver 15.5 "process a wheel action", 15.6.4 "dispatch a scroll action"): one
//! trusted `wheel` event at what is under the point, which scrolls it unless it is cancelled. The remote end refused all of them.
const std = @import("std");
const testing = std.testing;
const h = @import("harness.zig");

const page =
    \\<!doctype html><style>body { margin: 0 } #box { position: absolute; left: 20px; top: 30px; width: 100px; height: 100px; overflow: auto } #tall { height: 1000px }</style>
    \\<div id=box><div id=tall></div></div>
    \\<script>
    \\globalThis.seen = [];
    \\addEventListener('wheel', e => {
    \\  seen.push([e.target.id || e.target.localName, e.deltaX, e.deltaY, e.deltaMode, e.clientX, e.clientY, e.buttons, e.shiftKey, e.isTrusted].join(' '));
    \\  if (globalThis.cancels) e.preventDefault();
    \\}, {passive: false});
    \\addEventListener('mousemove', () => seen.push('a mouse moved'));
    \\</script>
;

fn turned(harness: *h.Harness, actions: []const u8) ![]u8 {
    const answer = try harness.send(.perform_actions, actions);
    defer answer.deinit();
    try testing.expectEqualStrings("null", try answer.data());
    harness.settle();
    return harness.eval("const s = seen.join(', ') + ', at ' + box.scrollTop + ' ' + box.scrollLeft; seen.length = 0; return s;");
}

fn expectTurned(harness: *h.Harness, actions: []const u8, want: []const u8) !void {
    const said = try turned(harness, actions);
    defer testing.allocator.free(said);
    try testing.expectEqualStrings(want, said);
}

fn turns() !void {
    var harness = try h.Harness.start(page);
    defer harness.deinit();
    // At a point of the viewport, where the mouse is not.
    try expectTurned(&harness, "{\"actions\":[{\"type\":\"wheel\",\"id\":\"w\",\"actions\":[{\"type\":\"scroll\",\"x\":50,\"y\":60,\"deltaX\":0,\"deltaY\":40}]}]}", "\"tall 0 40 0 50 60 0 false true, at 40 0\"");
    // From the middle of an element, with a key of another source held.
    const find = try harness.send(.find_element, "{\"using\":\"css selector\",\"value\":\"#box\"}");
    defer find.deinit();
    const box = try h.referenceOf(try find.data(), h.element_identifier);
    defer testing.allocator.free(box);
    const from_box = try std.fmt.allocPrint(testing.allocator,
        \\{{"actions":[{{"type":"key","id":"k","actions":[{{"type":"keyDown","value":"\uE008"}},{{"type":"pause"}},{{"type":"keyUp","value":"\uE008"}}]}},
        \\{{"type":"wheel","id":"w","actions":[{{"type":"pause","duration":1}},{{"type":"scroll","origin":{{"{s}":"{s}"}},"x":-5,"y":10,"deltaX":0,"deltaY":-15,"duration":1}}]}}]}}
    , .{ h.element_identifier, box });
    defer testing.allocator.free(from_box);
    try expectTurned(&harness, from_box, "\"tall 0 -15 0 65 90 0 true true, at 25 0\"");
    // A listener that cancels it keeps the box where it is.
    try harness.browser.current_context.?.runScript("cancels = true");
    try expectTurned(&harness, "{\"actions\":[{\"type\":\"wheel\",\"id\":\"w\",\"actions\":[{\"type\":\"scroll\",\"x\":50,\"y\":60,\"deltaX\":7,\"deltaY\":40,\"origin\":\"viewport\"}]}]}", "\"tall 7 40 0 50 60 0 false true, at 25 0\"");
    // A turn by nothing is none.
    try expectTurned(&harness, "{\"actions\":[{\"type\":\"wheel\",\"id\":\"w\",\"actions\":[{\"type\":\"scroll\",\"x\":50,\"y\":60,\"deltaX\":0,\"deltaY\":0}]}]}", "\", at 25 0\"");
}

test "a wheel source of Perform Actions fires a wheel event at what is under the point, and scrolls it" {
    try h.onFreshThread(turns);
}

fn refuses() !void {
    var harness = try h.Harness.start(page);
    defer harness.deinit();
    const Row = struct { []const u8, h.ErrorCode };
    for ([_]Row{
        .{ "{\"type\":\"scroll\",\"x\":1,\"y\":1,\"deltaX\":0}", .invalid_argument },
        .{ "{\"type\":\"scroll\",\"x\":1,\"deltaX\":0,\"deltaY\":1}", .invalid_argument },
        .{ "{\"type\":\"scroll\",\"x\":1,\"y\":1,\"deltaX\":0,\"deltaY\":1.5}", .invalid_argument },
        .{ "{\"type\":\"scroll\",\"x\":1,\"y\":1,\"deltaX\":0,\"deltaY\":1,\"origin\":\"pointer\"}", .invalid_argument },
        .{ "{\"type\":\"scroll\",\"x\":1,\"y\":1,\"deltaX\":0,\"deltaY\":1,\"duration\":-1}", .invalid_argument },
        .{ "{\"type\":\"pointerMove\",\"x\":1,\"y\":1}", .invalid_argument },
        .{ "{\"type\":\"scroll\",\"x\":-1,\"y\":1,\"deltaX\":0,\"deltaY\":1}", .move_target_out_of_bounds },
        .{ "{\"type\":\"scroll\",\"x\":1,\"y\":100000,\"deltaX\":0,\"deltaY\":1}", .move_target_out_of_bounds },
    }) |row| {
        const actions = try std.fmt.allocPrint(testing.allocator, "{{\"actions\":[{{\"type\":\"wheel\",\"id\":\"w\",\"actions\":[{s}]}}]}}", .{row[0]});
        defer testing.allocator.free(actions);
        const answer = try harness.send(.perform_actions, actions);
        defer answer.deinit();
        testing.expectEqual(row[1], try answer.errorCode()) catch |err| {
            std.debug.print("{s}\n", .{row[0]});
            return err;
        };
    }
    // A pointer source has no scroll.
    const pointer = try harness.send(.perform_actions, "{\"actions\":[{\"type\":\"pointer\",\"id\":\"p\",\"actions\":[{\"type\":\"scroll\",\"x\":1,\"y\":1,\"deltaX\":0,\"deltaY\":1}]}]}");
    defer pointer.deinit();
    try testing.expectEqual(h.ErrorCode.invalid_argument, try pointer.errorCode());
    const nothing = try harness.eval("return seen.length + box.scrollTop;");
    defer testing.allocator.free(nothing);
    try testing.expectEqualStrings("0", nothing);
}

test "a scroll that says no turn, or a point outside the viewport, is refused" {
    try h.onFreshThread(refuses);
}
