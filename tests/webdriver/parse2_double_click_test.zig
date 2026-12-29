//! Perform Actions counts the presses that follow each other at one place, as a mouse's driver does (GitHub #1290): the second click of two
//! has `detail` 2, a dblclick follows it, and the word under the pointer is selected. WebDriver 2 leaves the count to the implementation
//! ("dispatch a pointerDown action"); the rule is chromedriver's: the same button, at most 2 pixels away, at most 500 ms after the last press.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const h = @import("harness.zig");

const page =
    \\<!doctype html><style>* { margin: 0 } p { font: 10px/20px Ahem }</style><p id=p>one two</p><p id=q>three</p>
    \\<script>globalThis.heard = []; for (const type of ['click', 'auxclick', 'dblclick']) document.addEventListener(type, e => heard.push(type + ' ' + e.detail), true);
    \\globalThis.downs = []; for (const type of ['mousedown', 'mouseup']) document.addEventListener(type, e => downs.push(e.detail), true);
    \\globalThis.said = () => heard.splice(0).join(', ') + '; ' + downs.splice(0).join(' ') + '; ' + getSelection();</script>
;

const Device = enum { mouse, pen, touch };

/// What the page hears of these `actions` of the source `id`, and what they leave selected.
fn hears(harness: *h.Harness, device: Device, id: []const u8, actions: []const u8, expected: []const u8) !void {
    errdefer std.debug.print("{s} {s}\n", .{ id, actions });
    const parameters = try std.fmt.allocPrint(testing.allocator, "{{\"actions\":[{{\"type\":\"pointer\",\"id\":\"{s}\",\"parameters\":{{\"pointerType\":\"{t}\"}},\"actions\":[{s}]}}]}}", .{ id, device, actions });
    defer testing.allocator.free(parameters);
    const answer = try harness.send(.perform_actions, parameters);
    defer answer.deinit();
    try testing.expectEqualStrings("null", try answer.data());
    try says(harness, expected);
}

fn says(harness: *h.Harness, expected: []const u8) !void {
    const said = try harness.eval("return said();");
    defer testing.allocator.free(said);
    try testing.expectEqualStrings(expected, said[1 .. said.len - 1]);
}

fn letGo(harness: *h.Harness) !void {
    const answer = try harness.send(.release_actions, "{}");
    defer answer.deinit();
    try testing.expectEqualStrings("null", try answer.data());
    const cleared = try harness.eval("getSelection().removeAllRanges(); said();");
    testing.allocator.free(cleared);
}

fn to(comptime x: []const u8, comptime y: []const u8) []const u8 {
    return "{\"type\":\"pointerMove\",\"x\":" ++ x ++ ",\"y\":" ++ y ++ "},";
}

fn pressOf(comptime button: []const u8) []const u8 {
    return "{\"type\":\"pointerDown\",\"button\":" ++ button ++ "},{\"type\":\"pointerUp\",\"button\":" ++ button ++ "}";
}

const click = pressOf("0");

fn wait(comptime ms: []const u8) []const u8 {
    return ",{\"type\":\"pause\",\"duration\":" ++ ms ++ "},";
}

const place = to("15", "10");

/// Presses of one mouse, and what the page hears of them: the clicks, the `detail` of each press and release, and what is selected.
const rows = [_][2][]const u8{
    .{ place ++ click, "click 1; 1 1; " },
    .{ place ++ click ++ "," ++ click, "click 1, click 2, dblclick 2; 1 1 2 2; one" },
    .{ place ++ click ++ "," ++ click ++ "," ++ click, "click 1, click 2, dblclick 2, click 3; 1 1 2 2 3 3; one two" },
    .{ place ++ click ++ wait("500") ++ click, "click 1, click 2, dblclick 2; 1 1 2 2; one" },
    .{ place ++ click ++ wait("501") ++ click, "click 1, click 1; 1 1 1 1; " },
    // From the last press, and not from the first.
    .{ place ++ click ++ wait("400") ++ click ++ wait("400") ++ click, "click 1, click 2, dblclick 2, click 3; 1 1 2 2 3 3; one two" },
    .{ place ++ click ++ "," ++ to("17", "8") ++ click, "click 1, click 2, dblclick 2; 1 1 2 2; one" },
    .{ place ++ click ++ "," ++ to("18", "10") ++ click, "click 1, click 1; 1 1 1 1; " },
    .{ place ++ click ++ "," ++ to("15", "13") ++ click, "click 1, click 1; 1 1 1 1; " },
    // It came back: where it was between them is nobody's.
    .{ place ++ click ++ "," ++ to("40", "30") ++ to("15", "10") ++ click, "click 1, click 2, dblclick 2; 1 1 2 2; one" },
    .{ place ++ click ++ "," ++ pressOf("1") ++ "," ++ click, "click 1, auxclick 1, click 1; 1 1 1 1 1 1; " },
};

fn counts() !void {
    var harness = try h.Harness.startOnVirtualClock(page);
    defer harness.deinit();
    for (rows) |row| {
        try hears(&harness, .mouse, "mouse", row[0], row[1]);
        try letGo(&harness);
    }
    // One command after the other are two clicks, as in Chrome 160 and, where the pointer moves first, in Firefox 162 (GitHub #2168): a client
    // clicks as fast as it hears of the last one, and means no double click by it.
    try hears(&harness, .mouse, "mouse", place ++ click, "click 1; 1 1; ");
    try hears(&harness, .mouse, "mouse", click, "click 1; 1 1; ");
    try letGo(&harness);
    try hears(&harness, .mouse, "mouse", place ++ click, "click 1; 1 1; ");
    // Another mouse of the client's is another one.
    try hears(&harness, .mouse, "other", place ++ click, "click 1; 1 1; ");
    try letGo(&harness);
    try hears(&harness, .pen, "pen", place ++ click ++ "," ++ click, "click 1, click 2, dblclick 2; 1 1 2 2; one");
}

/// Element Click is a click, however many of them there are at one place.
fn elementClicks() !void {
    var harness = try h.Harness.startOnVirtualClock(page);
    defer harness.deinit();
    const find = try harness.send(.find_element, "{\"using\":\"css selector\",\"value\":\"#q\"}");
    defer find.deinit();
    const element = try h.referenceOf(try find.data(), h.element_identifier);
    defer testing.allocator.free(element);
    for (0..2) |_| {
        const answer = try harness.sendTo(.element_click, element, "{}");
        defer answer.deinit();
        try testing.expectEqualStrings("null", try answer.data());
        try says(&harness, "click 1; 1 1; ");
    }
}

test "two clicks of Perform Actions at one place are a double click" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try h.onFreshThread(counts);
}

test "two of Element Click are two clicks" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try h.onFreshThread(elementClicks);
}
