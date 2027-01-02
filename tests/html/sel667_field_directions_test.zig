//! A field whose text runs from right to left, or both ways (GitHub #1340): a press puts the caret beside the letter that is seen there, an arrow takes it over
//! the one that is seen on its side, and the field scrolls to where the caret is. All of it went by the order of the text, as if the first letter were the left one.
//!
//! The presses are Firefox 162's on macOS, and Chrome 160's but at an edge between letters of two directions, where that takes the other offset of the same
//! place, and beside the text. The keys are Firefox 162's. (Chrome 160 goes through the text in one direction, the field's. Safari's driver pressed nothing there.)

const std = @import("std");
const testing = std.testing;
const html = @import("html");
const interfaces = @import("interfaces");
const helpers = @import("edges_node_holders_helpers.zig");

const user_input = html.user_input;
const pointer_point = html.pointer_point;

/// Letters of 10 px, and a field of 200 at the corner of the page. `heb` is five letters.
const script =
    \\document.head.innerHTML = '<style>* { margin: 0 } input, textarea { display: block; font: 10px/20px Ahem; padding: 0; border: 0; width: 200px; height: 40px }</style>';
    \\document.body.innerHTML = '<div id=box></div>';
    \\globalThis.heb = '\u05D0\u05D1\u05D2\u05D3\u05D4'; globalThis.three = '\u05D0\u05D1\u05D2';
    \\globalThis.make = (html, value) => { box.innerHTML = html; globalThis.t = box.firstElementChild; t.value = value; globalThis.sizes = [t.scrollWidth, t.clientWidth, t.scrollLeft].join(); t.focus(); };
    \\globalThis.put = (at) => t.setSelectionRange(at, at);
    \\globalThis.said = () => t.selectionStart + (t.selectionEnd === t.selectionStart ? '' : '-' + t.selectionEnd + (t.selectionDirection === 'backward' ? 'b' : ''));
;

fn pressKey(page: helpers.Page, name: []const u8, modifiers: user_input.Modifiers) void {
    var keyboard: user_input.Keyboard = .{};
    const document = page.browser.current_context.?.document_instance.?;
    user_input.keyDown(&keyboard, document, .{ .key = name, .code = name }, modifiers);
    user_input.keyUp(&keyboard, document, .{ .key = name, .code = name }, modifiers);
}

fn said(page: helpers.Page, out: *std.ArrayList(u8)) !void {
    const is = try page.evaluate("said()");
    defer testing.allocator.free(is);
    try out.print(testing.allocator, "{s}{s}", .{ if (out.items.len == 0) "" else " ", is });
}

fn keys() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(script);
    const Row = struct { make: []const u8, from: []const u8, key: []const u8, modifiers: user_input.Modifiers = .{}, to: []const u8 };
    const rtl = "make('<input dir=rtl>', heb)";
    const ltr = "make('<input>', heb)";
    const both = "make('<input>', 'abc ' + three + ' def')";
    const both_rtl = "make('<input dir=rtl>', 'abc ' + three + ' def')";
    for ([_]Row{
        .{ .make = rtl, .from = "0", .key = "ArrowLeft", .to = "1 2 3 4 5 5" },
        .{ .make = rtl, .from = "5", .key = "ArrowRight", .to = "4 3 2 1 0 0" },
        .{ .make = rtl, .from = "2", .key = "ArrowLeft", .modifiers = .{ .shift = true }, .to = "2-3 2-4 2-5 2-5" },
        .{ .make = rtl, .from = "2", .key = "ArrowRight", .modifiers = .{ .shift = true }, .to = "1-2b 0-2b 0-2b" },
        .{ .make = rtl, .from = "2", .key = "End", .to = "5" },
        .{ .make = rtl, .from = "2", .key = "Home", .to = "0" },
        .{ .make = ltr, .from = "0", .key = "ArrowLeft", .to = "1 2 3 4 5 5 5" },
        .{ .make = ltr, .from = "5", .key = "ArrowRight", .to = "4 3 2 1 0 0 0" },
        .{ .make = both, .from = "0", .key = "ArrowRight", .to = "1 2 3 4 6 5 4 8 9 10 11 11" },
        .{ .make = both, .from = "11", .key = "ArrowLeft", .to = "10 9 8 7 5 6 7 3 2 1 0 0" },
        .{ .make = both_rtl, .from = "0", .key = "ArrowLeft", .to = "4 5 6 7 8 10 9 8 8" },
        .{ .make = both_rtl, .from = "11", .key = "ArrowRight", .to = "7 6 5 4 3 1 2 3 3" },
        .{ .make = "make('<textarea dir=auto></textarea>', three + ' def')", .from = "0", .key = "ArrowLeft", .to = "1 2 3 4 6 5 4 4" },
        // No letter of it runs to the left.
        .{ .make = "make('<input dir=rtl>', 'abc')", .from = "0", .key = "ArrowRight", .to = "1 2 3 3" },
        .{ .make = "make('<input dir=rtl>', 'abc')", .from = "3", .key = "ArrowLeft", .to = "2 1 0 0" },
        // Dots go the way of their field.
        .{ .make = "make('<input type=password dir=rtl>', 'abc')", .from = "0", .key = "ArrowLeft", .to = "1 2 3 3" },
        .{ .make = "make('<input>', 'abc')", .from = "1", .key = "ArrowRight", .to = "2 3 3" },
    }) |row| {
        errdefer std.debug.print("{s} from {s}: {s}\n", .{ row.make, row.from, row.key });
        try page.run(row.make);
        const put = try std.fmt.allocPrint(testing.allocator, "put({s})", .{row.from});
        defer testing.allocator.free(put);
        try page.run(put);
        var is: std.ArrayList(u8) = .empty;
        defer is.deinit(testing.allocator);
        for (0..std.mem.count(u8, row.to, " ") + 1) |_| {
            pressKey(page, row.key, row.modifiers);
            try said(page, &is);
        }
        try testing.expectEqualStrings(row.to, is.items);
    }
    // What is selected collapses to the end that the key points to.
    for ([_][3][]const u8{ .{ rtl, "ArrowLeft", "3" }, .{ rtl, "ArrowRight", "1" }, .{ ltr, "ArrowLeft", "1" }, .{ ltr, "ArrowRight", "3" } }) |row| {
        try page.run(row[0]);
        try page.run("t.setSelectionRange(1, 3)");
        pressKey(page, row[1], .{});
        const is = try page.evaluate("said()");
        defer testing.allocator.free(is);
        try testing.expectEqualStrings(row[2], is);
    }
}

test "an arrow takes the caret of a field over the letter that is seen on its side" {
    try helpers.onFreshThread(keys);
}

fn presses() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(script);
    var mouse: user_input.Pointer = .{};
    const document = page.browser.current_context.?.document_instance.?;
    const Row = struct { make: []const u8, at: []const f64, to: []const u8 };
    for ([_]Row{
        .{ .make = "make('<input dir=rtl>', heb)", .at = &.{ 5, 152, 158, 168, 178, 188, 198 }, .to = "5 5 4 3 2 1 0" },
        .{ .make = "make('<textarea dir=rtl></textarea>', heb)", .at = &.{ 5, 152, 158, 168, 178, 188, 198 }, .to = "5 5 4 3 2 1 0" },
        .{ .make = "make('<input>', heb)", .at = &.{ 2, 8, 18, 28, 38, 48 }, .to = "5 4 3 2 1 0" },
        .{ .make = "make('<input>', 'abc ' + three + ' def')", .at = &.{ 2, 8, 38, 42, 48, 58, 68, 72, 78, 108, 150 }, .to = "0 1 4 7 6 5 4 7 8 11 11" },
        .{ .make = "make('<input dir=rtl>', 'abc')", .at = &.{ 172, 178, 188, 198 }, .to = "0 1 2 3" },
    }) |row| {
        errdefer std.debug.print("{s}\n", .{row.make});
        try page.run(row.make);
        var is: std.ArrayList(u8) = .empty;
        defer is.deinit(testing.allocator);
        for (row.at) |x| {
            mouse.place(.{ .origin = .of((try interfaces.Document.get_documentElement(document)).?), .x = x, .y = 18, .from_viewport = true });
            user_input.pointerMove(&mouse, pointer_point.elementAt(document, .{ .x = x, .y = 18 }) orelse return error.NothingThere, .{});
            mouse.click_count = 1;
            user_input.pointerDown(&mouse, 0, .{});
            user_input.pointerUp(&mouse, 0, .{});
            try said(page, &is);
        }
        try testing.expectEqualStrings(row.to, is.items);
    }
}

test "a press in a field puts the caret beside the letter that is seen there, whichever way the text runs" {
    try helpers.onFreshThread(presses);
}

fn scrolls() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(script);
    // Thirty letters, 300 px, in 200: at its start it shows the right end.
    for ([_][]const u8{ "make('<input dir=rtl>', heb.repeat(6))", "make('<textarea dir=rtl wrap=off></textarea>', heb.repeat(6))" }) |make| {
        errdefer std.debug.print("{s}\n", .{make});
        try page.run(make);
        pressKey(page, "End", .{});
        try page.run("sizes += ' ' + Math.round(t.scrollLeft)");
        pressKey(page, "Home", .{});
        try page.run("sizes += ' ' + Math.abs(Math.round(t.scrollLeft))");
        for (0..21) |_| pressKey(page, "ArrowLeft", .{});
        try page.run("sizes += ' ' + Math.round(t.scrollLeft)");
        const sizes = try page.evaluate("sizes");
        defer testing.allocator.free(sizes);
        try testing.expectEqualStrings("300,200,0 -100 0 -10", sizes);
    }
}

test "a field whose text runs to the left shows its right end first, and scrolls to the left with its caret" {
    try helpers.onFreshThread(scrolls);
}
