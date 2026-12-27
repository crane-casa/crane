//! The words of a text, for the keys of a word and the double click: where a word ends (GitHub #1719), what is in one (#1730), and that those of a password are nobody's
//! to see (#1720).
//!
//! Each row was asked on December 26, 2026: of Chrome 160 and Firefox 162 on a Mac (by the Option key and the mouse) and on Linux, of Safari 27.3's WebKit on a Mac (by
//! `Selection.modify`) and of Playwright's WebKit 27.2 on Linux. Safari has every stop as here. Chrome and Firefox stop at the ends of the same words, and differ from
//! it and from one another at the marks between them. What a double click takes is the same in all, but that Firefox cuts a number at its marks, and that WebKit 27.2
//! takes `a:b` whole.
const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const html = @import("html");
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

const user_input = html.user_input;

fn press(page: helpers.Page, key: []const u8, modifiers: user_input.Modifiers) !void {
    const document = (page.browser.current_context orelse return error.NoPage).document_instance orelse return error.NoDocument;
    var keyboard: user_input.Keyboard = .{};
    user_input.keyDown(&keyboard, document, .{ .key = key }, modifiers);
    user_input.keyUp(&keyboard, document, .{ .key = key }, modifiers);
}

/// The modifier that makes an arrow go by a word: Option on a Mac, Control anywhere else.
fn wordKey(page: helpers.Page) !user_input.Modifiers {
    const name = try page.evaluate("navigator.platform");
    defer testing.allocator.free(name);
    return if (std.mem.startsWith(u8, name, "Mac")) .{ .alt = true } else .{ .ctrl = true };
}

fn expect(page: helpers.Page, source: []const u8, expected: []const u8, what: []const u8) !usize {
    const got = try page.evaluate(source);
    defer testing.allocator.free(got);
    if (std.mem.eql(u8, expected, got)) return 0;
    std.debug.print("{s}: \"{s}\", and not \"{s}\"\n", .{ what, got, expected });
    return 1;
}

/// A text as a script writes it, where the keys stop in it from its beginning on and from its end back, and what the first Control+Delete leaves.
const Row = struct { text: []const u8, right: []const u8, left: []const u8, left_by_delete: []const u8 };

const rows = [_]Row{
    // Marks are passed over. (Chrome stops at each one too, and Firefox behind it, and at "it" of "it's".)
    .{ .text = "one two  three, four-five", .right = "3 7 14 20 25", .left = "21 16 9 4 0", .left_by_delete = " two  three, four-five" },
    .{ .text = "Hello world. Next", .right = "5 11 17", .left = "13 6 0", .left_by_delete = " world. Next" },
    .{ .text = "a\\nbc  \\n\\n de, f", .right = "1 4 11 14", .left = "13 9 2 0", .left_by_delete = "\\nbc  \\n\\n de, f" },
    .{ .text = "it\\u2019s 1,234.5, or", .right = "4 12 16", .left = "14 5 0", .left_by_delete = " 1,234.5, or" },
    // What is in a word: an accent, a vowel sign, a point. (The same in all three.)
    .{ .text = "e\\u0301te\\u0301 nai\\u0308ve", .right = "5 12", .left = "6 0", .left_by_delete = " nai\\u0308ve" },
    .{ .text = "नमस्ते दुनिया", .right = "6 13", .left = "7 0", .left_by_delete = " दुनिया" },
    .{ .text = "\\uFB01nd me", .right = "3 6", .left = "4 0", .left_by_delete = " me" },
    .{ .text = "희진DJ x", .right = "2 4 6", .left = "5 2 0", .left_by_delete = "DJ x" },
};

fn stops() !void {
    const page = try helpers.Page.open();
    defer page.close();
    const word = try wordKey(page);
    var wrong: usize = 0;
    for (rows) |row| for ([_][]const u8{ "<textarea id=a></textarea>", "<div id=a contenteditable style=\"white-space: pre-wrap\"></div>" }) |markup| {
        const source = try std.fmt.allocPrint(testing.allocator,
            \\globalThis.text = "{s}"; document.body.innerHTML = '{s}'; globalThis.a = document.getElementById('a'); if ('value' in a) a.value = text; else a.textContent = text; a.focus();
            \\globalThis.go = (at) => {{ if ('value' in a) a.setSelectionRange(at, at); else getSelection().collapse(a.firstChild, at); globalThis.log = []; }};
            \\globalThis.at = () => 'value' in a ? a.selectionStart : getSelection().focusNode === a.firstChild ? getSelection().focusOffset : 'elsewhere';
        , .{ row.text, markup });
        defer testing.allocator.free(source);
        try page.run(source);
        for ([_][]const u8{ "ArrowRight", "ArrowLeft" }, [_][]const u8{ "go(0)", "go(text.length)" }, [_][]const u8{ row.right, row.left }) |key, from, expected| {
            try page.run(from);
            for (0..std.mem.count(u8, expected, " ") + 1) |_| {
                try press(page, key, word);
                try page.run("log.push(at())");
            }
            wrong += try expect(page, "log.join(' ')", expected, row.text);
        }
        try page.run("go(0)");
        try press(page, "Delete", word);
        const left = try std.fmt.allocPrint(testing.allocator, "String(('value' in a ? a.value : a.textContent.replace(/^\\u00a0/, ' ')) === \"{s}\")", .{row.left_by_delete});
        defer testing.allocator.free(left);
        wrong += try expect(page, left, "true", row.text);
    };
    try testing.expectEqual(@as(usize, 0), wrong);
}

test "a word's keys go to its end and back to its beginning, and Control+Delete leaves the space behind it (GitHub #1719, #1730)" {
    try helpers.onFreshThread(stops);
}

fn secrets() !void {
    const page = try helpers.Page.open();
    defer page.close();
    const word = try wordKey(page);
    var extending = word;
    extending.shift = true;
    try page.run("document.body.innerHTML = '<input id=a type=password>'; globalThis.a = document.getElementById('a'); a.focus(); globalThis.put = (from, to = from) => { a.value = 'one two three'; a.setSelectionRange(from, to); };");
    var wrong: usize = 0;
    for ([_]struct { from: []const u8, key: []const u8, extends: bool = false, is: []const u8 }{
        .{ .from = "put(13)", .key = "ArrowLeft", .is = "13 letters, 0-0" },
        .{ .from = "put(0)", .key = "ArrowRight", .is = "13 letters, 13-13" },
        .{ .from = "put(6)", .key = "ArrowLeft", .extends = true, .is = "13 letters, 0-6" },
        .{ .from = "put(6)", .key = "ArrowRight", .extends = true, .is = "13 letters, 6-13" },
        .{ .from = "put(13)", .key = "Backspace", .is = "0 letters, 0-0" },
        .{ .from = "put(0)", .key = "Delete", .is = "0 letters, 0-0" },
        .{ .from = "put(6)", .key = "Backspace", .is = "7 letters, 0-0" },
        .{ .from = "put(4, 7)", .key = "Delete", .is = "10 letters, 4-4" },
    }) |row| {
        try page.run(row.from);
        try press(page, row.key, if (row.extends) extending else word);
        wrong += try expect(page, "`${a.value.length} letters, ${a.selectionStart}-${a.selectionEnd}`", row.is, row.key);
    }
    try testing.expectEqual(@as(usize, 0), wrong);
}

test "a password is one word to the keys, which show nobody where its spaces are (GitHub #1720)" {
    try helpers.onFreshThread(secrets);
}

/// The letter of a paragraph, by its place in the text, that the mouse is pressed on twice, and what is selected then.
const Press = struct { text: []const u8, at: usize, takes: []const u8 };

fn doubleClicks() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    const top = (page.browser.current_context orelse return error.NoPage).document_instance orelse return error.NoDocument;
    var wrong: usize = 0;
    for ([_]Press{
        .{ .text = "Hello world. Next", .at = 7, .takes = "world" },
        .{ .text = "Hello world: next", .at = 7, .takes = "world" },
        .{ .text = "the dogs' tail", .at = 5, .takes = "dogs" },
        .{ .text = "in 2026. Next", .at = 5, .takes = "2026" },
        .{ .text = "costs 1,234.50, or", .at = 8, .takes = "1,234.50" },
        .{ .text = "Mr. X", .at = 1, .takes = "Mr" },
        .{ .text = "a:b", .at = 0, .takes = "a" },
        .{ .text = "nai\\u0308ve x", .at = 1, .takes = "naïve" },
        .{ .text = "cafe\\u0301. x", .at = 2, .takes = "café" },
    }) |row| {
        const source = try std.fmt.allocPrint(testing.allocator,
            \\document.body.style.margin = '0'; document.body.innerHTML = '<p id=a style="font: 16px monospace; margin: 10px"></p>'; globalThis.a = document.getElementById('a'); a.textContent = "{s}"; getSelection().removeAllRanges();
            \\globalThis.r = document.createRange(); r.setStart(a.firstChild, {d}); r.setEnd(a.firstChild, {d}); globalThis.box = r.getBoundingClientRect();
        , .{ row.text, row.at, row.at + 1 });
        defer testing.allocator.free(source);
        try page.run(source);
        const place = try page.evaluate("`${box.x + box.width * 0.4} ${box.y + box.height / 2}`");
        defer testing.allocator.free(place);
        var numbers = std.mem.splitScalar(u8, place, ' ');
        const x = try std.fmt.parseFloat(f64, numbers.next().?);
        const y = try std.fmt.parseFloat(f64, numbers.next().?);
        var mouse: user_input.Pointer = .{ .stays = true };
        defer user_input.pointerGone(&mouse);
        mouse.place(.{ .origin = .of((try interfaces.Document.get_documentElement(top)).?), .x = x, .y = y, .from_viewport = true });
        user_input.pointerMove(&mouse, html.pointer_point.elementAt(top, .{ .x = x, .y = y }) orelse return error.NothingThere, .{});
        for ([_]u32{ 1, 2 }) |count| {
            mouse.click_count = count;
            user_input.pointerDown(&mouse, 0, .{});
            user_input.pointerUp(&mouse, 0, .{});
        }
        wrong += try expect(page, "String(getSelection()).normalize()", row.takes, row.text);
    }
    try testing.expectEqual(@as(usize, 0), wrong);
}

test "a double click takes the word alone, without the mark behind it and with its accents (GitHub #1730)" {
    try helpers.onFreshThread(doubleClicks);
}
