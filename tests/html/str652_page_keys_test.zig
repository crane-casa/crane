//! PageUp and PageDown in a field (GitHub #1036). The rows are Chrome 160's on Linux, whose page of a
//! text area is all of its height but an eighth, in whole lines (wpt-results/lanes/str652/
//! fields-evidence/pagekeys.txt, numberkeys.txt). Firefox 162 goes on by the whole height, so that no
//! line of before is left, and in a field of one line to the ends of its text.

const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const html = @import("html");
const helpers = @import("edges_node_holders_helpers.zig");

const user_input = html.user_input;

const script =
    \\document.head.innerHTML = '<style>* { margin: 0 } .five { font: 16px/20px monospace; height: 100px; width: 300px; padding: 0; border: 0 }</style>';
    \\document.body.innerHTML = '<div id=box></div><p style="height: 3000px">';
    \\const text = [...Array(20).keys()].map(i => 'line ' + String(i + 1).padStart(2, '0')).join('\n');
    \\const at = place => { const [line, column] = place.split(':'); return (line - 1) * 8 + +column; };
    \\const named = place => { const lines = t.value.slice(0, place).split('\n'); return lines.length + ':' + lines.at(-1).length; };
    \\globalThis.make = (attributes, start, end, direction) => {
    \\  box.innerHTML = '<textarea id=t ' + attributes + '></textarea>'; t.value = text; t.focus(); t.setSelectionRange(at(start), at(end), direction); scrollTo(0, 0);
    \\};
    \\globalThis.said = () => (t.selectionStart === t.selectionEnd ? '' : named(t.selectionStart) + '-') + named(t.selectionEnd) + (t.selectionDirection === 'backward' ? ' backward' : '');
;

const Row = struct { attributes: []const u8 = "class=five", from: []const u8, to: ?[]const u8 = null, direction: []const u8 = "none", keys: []const u8, places: []const u8 };

const rows = [_]Row{
    .{ .from = "1:3", .keys = "down down down down down", .places = "5:3 9:3 13:3 17:3 20:7" },
    .{ .from = "11:3", .keys = "down up up up up", .places = "15:3 11:3 7:3 3:3 1:0" },
    // The first line has only its start, and the last its end.
    .{ .from = "6:3", .keys = "up", .places = "2:3" },
    .{ .from = "5:3", .keys = "up", .places = "1:0" },
    .{ .from = "15:3", .keys = "down", .places = "19:3" },
    .{ .from = "16:3", .keys = "down", .places = "20:7" },
    // A selection is left at the end that the key goes to.
    .{ .from = "6:3", .to = "9:3", .keys = "down", .places = "13:3" },
    .{ .from = "8:3", .to = "10:3", .direction = "backward", .keys = "down", .places = "14:3" },
    .{ .from = "8:3", .to = "10:3", .keys = "up", .places = "4:3" },
    // Shift takes the end that moves along.
    .{ .from = "1:3", .keys = "DOWN DOWN UP", .places = "1:3-5:3 1:3-9:3 1:3-5:3" },
    .{ .from = "8:3", .keys = "UP DOWN DOWN", .places = "4:3-8:3|backward 8:3 8:3-12:3" },
    // By what it shows.
    .{ .attributes = "rows=1", .from = "1:3", .keys = "down down", .places = "2:3 3:3" },
    .{ .attributes = "rows=2", .from = "1:3", .keys = "down down", .places = "2:3 3:3" },
    .{ .attributes = "rows=3", .from = "1:3", .keys = "down down", .places = "3:3 5:3" },
    .{ .attributes = "rows=8", .from = "1:3", .keys = "down down", .places = "8:3 15:3" },
    .{ .attributes = "rows=12", .from = "1:3", .keys = "down down", .places = "11:3 20:7" },
    .{ .attributes = "style='font: 16px monospace; line-height: 1.5; height: 120px'", .from = "1:3", .keys = "down", .places = "5:3" },
    .{ .attributes = "class=five readonly", .from = "1:3", .keys = "down", .places = "5:3" },
};

fn press(page: helpers.Page, down: bool, shift: bool) !void {
    var keyboard: user_input.Keyboard = .{};
    const document = (page.browser.current_context orelse return error.NoPage).document_instance orelse return error.NoDocument;
    const name = if (down) "PageDown" else "PageUp";
    const key: user_input.Key = .{ .key = name, .code = name, .key_code = if (down) 34 else 33 };
    user_input.keyDown(&keyboard, document, key, .{ .shift = shift });
    user_input.keyUp(&keyboard, document, key, .{ .shift = shift });
}

fn expect(page: helpers.Page, question: []const u8, expected: []const u8) !void {
    const got = try page.evaluate(question);
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(expected, got);
}

fn carets() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(script);
    for (rows) |row| {
        const make = try std.fmt.allocPrint(testing.allocator, "make(\"{s}\", '{s}', '{s}', '{s}')", .{ row.attributes, row.from, row.to orelse row.from, row.direction });
        defer testing.allocator.free(make);
        try page.run(make);
        var keys = std.mem.splitScalar(u8, row.keys, ' ');
        var places = std.mem.splitScalar(u8, row.places, ' ');
        while (keys.next()) |key| {
            errdefer std.debug.print("{s}, from {s}: {s}\n", .{ row.attributes, row.from, key });
            try press(page, std.ascii.eqlIgnoreCase(key, "down"), std.ascii.isUpper(key[0]));
            const place = try std.mem.replaceOwned(u8, testing.allocator, places.next().?, "|", " ");
            defer testing.allocator.free(place);
            try expect(page, "said()", place);
        }
    }
}

test "PageUp and PageDown take the caret of a text area a page of its lines on" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(carets);
}

fn pages() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(script);
    // At the end of its text the page around it goes on.
    try page.run("make('class=five', '20:7', '20:7', 'none')");
    try press(page, true, false);
    try expect(page, "said() + ' ' + (scrollY > 100)", "20:7 true");
    // A field of one line keeps its caret.
    try page.run("box.innerHTML = '<input id=field value=\"some text\">'; field.focus(); field.setSelectionRange(2, 2); scrollTo(0, 300)");
    try press(page, true, false);
    try expect(page, "field.selectionStart + ' ' + (scrollY > 400)", "2 true");
    try page.run("scrollTo(0, 300)");
    try press(page, false, false);
    try expect(page, "field.selectionStart + ' ' + scrollY", "2 0");
    try page.run("scrollTo(0, 300)");
    try press(page, true, true);
    try expect(page, "field.selectionStart + ' ' + scrollY", "2 300");
}

test "PageUp and PageDown scroll the page from a field of one line, and from the end of a text area" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(pages);
}
