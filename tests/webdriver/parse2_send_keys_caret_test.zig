//! Element Send Keys puts the caret behind the text of a field (WebDriver 12.5.3 step 8), and the field shows it there, as after a key of its
//! user's: a client that types into a long text sees what it types (WPT dom/events/scrolling/input-text-scroll-event-when-using-arrow-keys.html,
//! which Firefox and Safari pass).
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const h = @import("harness.zig");

const page =
    \\<!doctype html><style>* { margin: 0 } input, textarea { font: 10px/20px Ahem; padding: 0; border: 0; width: 100px; height: 40px }</style>
    \\<input id=line value="xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx"><textarea id=lines>
    \\1
    \\2
    \\3
    \\4
    \\5</textarea><input id=short value="xx">
    \\<script>globalThis.heard = []; for (const e of [line, lines, short]) for (const type of ['scroll', 'scrollend']) e.addEventListener(type, () => heard.push(type));</script>
;

fn shows() !void {
    var harness = try h.Harness.start(page);
    defer harness.deinit();
    // The arrow to the right, which has nowhere to go.
    for ([_][2][]const u8{ .{ "line", "\"400 0 50 scroll,scrollend\"" }, .{ "lines", "\"0 60 9 scroll,scrollend\"" }, .{ "short", "\"0 0 2 \"" } }) |row| {
        errdefer std.debug.print("{s}\n", .{row[0]});
        const selector = try std.fmt.allocPrint(testing.allocator, "{{\"using\":\"css selector\",\"value\":\"#{s}\"}}", .{row[0]});
        defer testing.allocator.free(selector);
        const find = try harness.send(.find_element, selector);
        defer find.deinit();
        const field = try h.referenceOf(try find.data(), h.element_identifier);
        defer testing.allocator.free(field);
        const answer = try harness.sendTo(.element_send_keys, field, "{\"text\":\"\\uE014\"}");
        defer answer.deinit();
        try testing.expectEqualStrings("null", try answer.data());
        harness.settle();
        const script = try std.fmt.allocPrint(testing.allocator, "return [{s}.scrollLeft, {s}.scrollTop, {s}.selectionStart, heard.splice(0).join()].join(' ');", .{ row[0], row[0], row[0] });
        defer testing.allocator.free(script);
        const said = try harness.eval(script);
        defer testing.allocator.free(said);
        try testing.expectEqualStrings(row[1], said);
    }
}

test "a field shows the caret that Element Send Keys puts behind its text" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try h.onFreshThread(shows);
}
