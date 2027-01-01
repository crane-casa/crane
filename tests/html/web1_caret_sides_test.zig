//! A caret goes to the right and to the left as it is seen, whichever way the text runs (GitHub #1921): Selection.modify() by "right" and "left", and the
//! two arrow keys in an editing host. (upstream: selection/bidi/)
const std = @import("std");
const html = @import("html");
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

const user_input = html.user_input;

fn expect(page: helpers.Page, expected: []const u8, expression: []const u8) !void {
    const said = try page.evaluate(expression);
    defer std.testing.allocator.free(said);
    std.testing.expectEqualStrings(expected, said) catch |err| {
        std.debug.print("{s}\n", .{expression});
        return err;
    };
}

fn press(page: helpers.Page, name: []const u8, modifiers: user_input.Modifiers) !void {
    const context = page.browser.current_context orelse return error.NoPage;
    var keyboard: user_input.Keyboard = .{};
    const document = context.document_instance orelse return error.NoDocument;
    user_input.keyDown(&keyboard, document, .{ .key = name, .code = name }, modifiers);
    user_input.keyUp(&keyboard, document, .{ .key = name, .code = name }, modifiers);
}

const begin =
    \\document.body.innerHTML = '<div id=latin dir=ltr>Hello World</div><div id=hebrew dir=rtl>\u05D0\u05D1\u05D2\u05D3\u05D4\u05D5</div><div id=latinInRtl dir=rtl>Hello World</div>'
    \\  + '<div id=hebrewInLtr dir=ltr>\u05D0\u05D1\u05D2\u05D3\u05D4\u05D5</div><div id=mixed dir=ltr>Hello \u05D0\u05D1\u05D2\u05D3\u05D4\u05D5 World</div><div id=three dir=rtl>\u05D0\u05D1 cd <b>\u05D2\u05D3</b></div>';
    \\const s = getSelection();
    \\// Each offset that the focus goes to.
    \\globalThis.goes = (element, from, way, times, by = 'character', alter = 'move') => { s.collapse(element.firstChild, from); return Array.from({ length: times }, () => (s.modify(alter, way, by), s.focusOffset)).join(); };
;

fn sides() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(begin);
    try expect(page, "4,5", "goes(latin, 3, 'right', 2)");
    try expect(page, "2,1", "goes(latin, 3, 'left', 2)");
    try expect(page, "4,5", "goes(latinInRtl, 3, 'right', 2)");
    // (From the end of a line that is seen there to the paragraph before it.)
    try expect(page, "2,1,0,11", "goes(hebrew, 3, 'right', 4)");
    try expect(page, "4,5", "goes(hebrew, 3, 'left', 2)");
    try expect(page, "2,1", "goes(hebrewInLtr, 3, 'right', 2)");
    try expect(page, "4,2", "[goes(hebrew, 3, 'forward', 1), goes(hebrew, 3, 'backward', 1)].join()");
    // To an end of its line, which is that of the paragraph.
    try expect(page, "0,6", "[goes(hebrew, 3, 'right', 1, 'lineboundary'), goes(hebrew, 3, 'left', 1, 'lineboundary')].join()");
    try expect(page, "0,11", "[goes(latinInRtl, 3, 'right', 1, 'lineboundary'), goes(latinInRtl, 3, 'left', 1, 'lineboundary', 'extend')].join()");
    // What is selected is left at the side that the caret goes to.
    try expect(page, "1,4", "[['right', 1], ['left', 4]].map(([way]) => { s.setBaseAndExtent(hebrew.firstChild, 1, hebrew.firstChild, 4); s.modify('move', way, 'character'); return s.focusOffset; }).join()");
}

test "right and left are sides of the page in a text that runs from right to left" {
    try helpers.onFreshThread(sides);
}

fn bothWays() !void {
    if (platform.capabilities.layout == .unsupported) return;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(begin);
    // Over every letter once, in the order in which they are seen: between the runs the same place of the line has two offsets.
    try expect(page, "5,6,11,10,9,8,7,6,13,14", "goes(mixed, 4, 'right', 10)");
    try expect(page, "12,5,4", "goes(mixed, 11, 'left', 3)");
    try expect(page, "13,12,7,8,9,10,11,12,5,4", "goes(mixed, 14, 'left', 10)");
    try expect(page, "5,6,11", "goes(mixed, 4, 'right', 3, 'character', 'extend')");
    try expect(page, "14", "goes(mixed, 7, 'right', 3).split(',').pop()");
}

test "a line with both kinds of letters is gone through as it is seen" {
    try helpers.onFreshThread(bothWays);
}

fn keys() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(begin ++ "document.body.contentEditable = true; document.body.focus(); s.collapse(hebrew.firstChild, 3)");
    try press(page, "ArrowRight", .{});
    try expect(page, "2", "s.focusOffset");
    try press(page, "ArrowLeft", .{});
    try press(page, "ArrowLeft", .{});
    try expect(page, "4", "s.focusOffset");
    try press(page, "ArrowRight", .{ .shift = true });
    try press(page, "ArrowRight", .{ .shift = true });
    try expect(page, "4 2", "s.anchorOffset + ' ' + s.focusOffset");
    try press(page, "ArrowLeft", .{});
    try expect(page, "4 true", "s.focusOffset + ' ' + s.isCollapsed");
}

test "an arrow key goes to its own side in an editable Hebrew paragraph" {
    try helpers.onFreshThread(keys);
}
