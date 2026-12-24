//! What a press in a field does to its caret and its selection (GitHub #1132): it gave the field the focus and nothing else, so
//! that what a client typed after a click on a field with a text went in front of the text.
//!
//! The rows are Chrome for Testing 160.0.8195.19's and Firefox 162's on Linux, which agree but where a row says so
//! (wpt-results/lanes/str652/1067-evidence/fieldclicks.txt, fieldpresses.txt), for letters of 10 pixels.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const html = @import("html");
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

const user_input = html.user_input;
const pointer_point = html.pointer_point;

/// make(kind, attributes, value): `t`, a field at the corner of the page. said(): its selection, and what it heard since.
const script =
    \\document.head.innerHTML = '<style>* { margin: 0 } textarea, input { display: block; font: 10px/20px Ahem; padding: 0; border: 0; overflow: hidden } textarea { width: 200px; height: 60px } input { width: 300px; height: 40px }</style>';
    \\document.body.innerHTML = '<div id=box></div>';
    \\globalThis.lines = [...Array(20).keys()].map(i => 'line ' + String(i + 1).padStart(2, '0')).join('\n');
    \\globalThis.words = [...Array(24).keys()].map(i => 'word' + (i + 1)).join(' ');
    \\globalThis.make = (kind, attributes, value) => {
    \\  box.innerHTML = '<' + kind + ' ' + attributes + '>'; globalThis.t = box.firstElementChild; if (value) t.value = value;
    \\  globalThis.heard = []; for (const type of ['select', 'mouseup', 'dblclick']) t.addEventListener(type, () => heard.push(type));
    \\};
    \\globalThis.said = () => (document.activeElement === t ? '' : 'not focused ') + t.selectionStart + (t.selectionEnd === t.selectionStart ? '' : '-' + t.selectionEnd + (t.selectionDirection === 'backward' ? ' backward' : ''));
;

const Hand = struct {
    page: helpers.Page,
    mouse: user_input.Pointer = .{},

    fn open() !Hand {
        const self: Hand = .{ .page = try helpers.Page.open() };
        errdefer self.page.close();
        try self.page.run(script);
        return self;
    }

    fn document(self: *const Hand) !*runtime.Instance {
        return (self.page.browser.current_context orelse return error.NoPage).document_instance orelse error.NoDocument;
    }

    fn move(self: *Hand, x: f64, y: f64) !void {
        const top = try self.document();
        self.mouse.place(.{ .origin = .of((try interfaces.Document.get_documentElement(top)).?), .x = x, .y = y, .from_viewport = true });
        user_input.pointerMove(&self.mouse, pointer_point.elementAt(top, .{ .x = x, .y = y }) orelse return error.NothingThere, .{});
    }

    /// `count` presses of `button` at one place, the last one held down.
    fn press(self: *Hand, x: f64, y: f64, count: u32, button: u3, modifiers: user_input.Modifiers) !void {
        try self.move(x, y);
        for (1..count + 1) |n| {
            self.mouse.click_count = @intCast(n);
            user_input.pointerDown(&self.mouse, button, modifiers);
            if (n != count) user_input.pointerUp(&self.mouse, button, modifiers);
        }
    }

    fn release(self: *Hand, button: u3) void {
        user_input.pointerUp(&self.mouse, button, .{});
    }

    fn write(self: *Hand, letter: []const u8) !void {
        var keyboard: user_input.Keyboard = .{};
        const key: user_input.Key = .{ .key = letter, .code = "KeyX", .text = letter };
        user_input.keyDown(&keyboard, try self.document(), key, .{});
        user_input.keyUp(&keyboard, try self.document(), key, .{});
    }

    fn expect(self: *const Hand, source: []const u8, expected: []const u8) !void {
        errdefer std.debug.print("{s}\n", .{source});
        const got = try self.page.evaluate(source);
        defer testing.allocator.free(got);
        try testing.expectEqualStrings(expected, got);
    }
};

const Row = struct { make: []const u8, at: [2]f64, caret: []const u8, typed: ?[]const u8 = null, button: u3 = 0, modifiers: user_input.Modifiers = .{} };

const hello = "make('input', '', 'hello world')";

const rows = [_]Row{
    .{ .make = hello, .at = .{ 150, 20 }, .caret = "11", .typed = "hello worldX" },
    .{ .make = "make('input', 'value=\"hello world\"')", .at = .{ 150, 20 }, .caret = "11", .typed = "hello worldX" },
    // The edge that is nearest.
    .{ .make = hello, .at = .{ 23, 20 }, .caret = "2", .typed = "heXllo world" },
    .{ .make = hello, .at = .{ 27, 20 }, .caret = "3", .typed = "helXlo world" },
    // Above its line, and under it.
    .{ .make = hello, .at = .{ 23, 2 }, .caret = "0" },
    .{ .make = hello, .at = .{ 23, 38 }, .caret = "11" },
    .{ .make = "make('input', 'style=\"padding-left: 50px\"', 'hello world')", .at = .{ 10, 20 }, .caret = "0" },
    .{ .make = "make('input', 'style=\"padding-left: 50px\"', 'hello world')", .at = .{ 73, 20 }, .caret = "2" },
    .{ .make = "make('input', 'style=\"text-align: right\"', 'hello world')", .at = .{ 277, 20 }, .caret = "9" },
    .{ .make = "make('input', 'style=\"text-align: center\"', 'hello world')", .at = .{ 152, 20 }, .caret = "6" },
    .{ .make = "make('input', 'type=password', 'hello world')", .at = .{ 23, 20 }, .caret = "2", .typed = "heXllo world" },
    .{ .make = "make('input', 'placeholder=\"hello world\"')", .at = .{ 53, 20 }, .caret = "0", .typed = "X" },
    .{ .make = "make('input', 'readonly', 'hello world')", .at = .{ 53, 20 }, .caret = "5", .typed = "hello world" },
    // Whatever was selected before, whether it had the focus or not.
    .{ .make = hello ++ "; t.focus(); t.setSelectionRange(0, 0)", .at = .{ 53, 20 }, .caret = "5" },
    .{ .make = hello ++ "; t.focus(); t.select()", .at = .{ 53, 20 }, .caret = "5" },
    .{ .make = hello ++ "; t.focus(); t.setSelectionRange(0, 0)", .at = .{ 53, 20 }, .caret = "5", .button = 2 },
    // The page keeps the press for itself.
    .{ .make = hello ++ "; t.focus(); t.setSelectionRange(1, 1); t.onmousedown = e => e.preventDefault()", .at = .{ 53, 20 }, .caret = "1" },
    // With Shift the end that moves goes there.
    .{ .make = hello ++ "; t.focus(); t.setSelectionRange(2, 2)", .at = .{ 53, 20 }, .caret = "2-5", .modifiers = .{ .shift = true } },
    .{ .make = hello ++ "; t.focus(); t.setSelectionRange(4, 7)", .at = .{ 13, 20 }, .caret = "1-4 backward", .modifiers = .{ .shift = true } },
    // Scrolled, sideways and down.
    .{ .make = "make('input', '', 'abcdefghij'.repeat(6)); t.scrollLeft = 100", .at = .{ 53, 20 }, .caret = "15" },
    .{ .make = "make('textarea', '', lines); t.scrollTop = 100", .at = .{ 32, 30 }, .caret = "51" },
    .{ .make = "make('textarea', '', lines)", .at = .{ 32, 30 }, .caret = "11" },
    .{ .make = "make('textarea', '', lines)", .at = .{ 180, 30 }, .caret = "15" },
    .{ .make = "make('textarea', '', 'ab\\ncd')", .at = .{ 12, 50 }, .caret = "5", .typed = "ab\ncdX" },
    .{ .make = "make('textarea', '', 'ab\\n')", .at = .{ 12, 30 }, .caret = "3", .typed = "ab\nX" },
    .{ .make = "make('textarea', '')", .at = .{ 100, 30 }, .caret = "0", .typed = "X" },
    .{ .make = "make('textarea', 'placeholder=\"some words that are here\"')", .at = .{ 100, 30 }, .caret = "0", .typed = "X" },
    .{ .make = "make('textarea', 'style=\"padding: 20px\"', lines)", .at = .{ 52, 5 }, .caret = "0" },
    // A line that it wraps ends where the next one begins.
    .{ .make = "make('textarea', '', words)", .at = .{ 32, 30 }, .caret = "21" },
    .{ .make = "make('textarea', '', words)", .at = .{ 198, 30 }, .caret = "36" },
    .{ .make = "make('textarea', '', 'abcdefghij'.repeat(6))", .at = .{ 199, 30 }, .caret = "40" },
};

fn carets() !void {
    var hand = try Hand.open();
    defer hand.page.close();
    for (rows) |row| {
        errdefer std.debug.print("{s} at {d}, {d}\n", .{ row.make, row.at[0], row.at[1] });
        try hand.page.run(row.make);
        try hand.press(row.at[0], row.at[1], 1, row.button, row.modifiers);
        hand.release(row.button);
        try hand.expect("said()", row.caret);
        const typed = row.typed orelse continue;
        try hand.write("X");
        try hand.expect("t.value", typed);
    }
    // The fields whose selection no script may ask for, by what is typed.
    for ([_][3][]const u8{ .{ "type=number", "12345", "126345" }, .{ "type=email", "a@b.example", "a@6b.example" } }) |of| {
        const make = try std.fmt.allocPrint(testing.allocator, "make('input', '{s}', '{s}')", .{ of[0], of[1] });
        defer testing.allocator.free(make);
        try hand.page.run(make);
        try hand.press(23, 20, 1, 0, .{});
        hand.release(0);
        try hand.write("6");
        try hand.expect("t.value", of[2]);
    }
    // The end of a line that wraps is of that line to the keys too.
    try hand.page.run("make('textarea', '', words)");
    try hand.press(198, 30, 1, 0, .{});
    hand.release(0);
    var keyboard: user_input.Keyboard = .{};
    for ([_][2][]const u8{ .{ "Home", "18" }, .{ "End", "36" }, .{ "ArrowDown", "54" } }) |step| {
        user_input.keyDown(&keyboard, try hand.document(), .{ .key = step[0], .code = step[0] }, .{});
        user_input.keyUp(&keyboard, try hand.document(), .{ .key = step[0], .code = step[0] }, .{});
        try hand.expect("said()", step[1]);
    }
}

test "a press in a field puts its caret at the letter that is nearest" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(carets);
}

fn selections() !void {
    var hand = try Hand.open();
    defer hand.page.close();
    const Pressed = struct { x: f64, count: u32, to: ?f64 = null, selected: []const u8 };
    for ([_]Pressed{
        .{ .x = 23, .count = 2, .selected = "0-5" },
        .{ .x = 83, .count = 2, .selected = "6-11" },
        // On a space the word after it, as in Chrome (Firefox takes the one before it).
        .{ .x = 55, .count = 2, .selected = "6-11" },
        .{ .x = 200, .count = 2, .selected = "6-11" },
        .{ .x = 23, .count = 3, .selected = "0-11" },
        // A drag, over the edges of the field too.
        .{ .x = 23, .count = 1, .to = 77, .selected = "2-8" },
        .{ .x = 77, .count = 1, .to = 23, .selected = "2-8 backward" },
        .{ .x = 23, .count = 1, .to = 400, .selected = "2-11" },
        .{ .x = 73, .count = 1, .to = 0, .selected = "0-7 backward" },
    }) |pressed| {
        errdefer std.debug.print("{d} presses at {d}, to {?d}\n", .{ pressed.count, pressed.x, pressed.to });
        try hand.page.run(hello ++ "; document.body.style.height = '500px'");
        try hand.press(pressed.x, 20, pressed.count, 0, .{});
        if (pressed.to) |to| {
            try hand.move((pressed.x + to) / 2, 20);
            try hand.move(to, 20);
        }
        try hand.expect("said()", pressed.selected);
        hand.release(0);
        // The pointer goes on without the button, and the field keeps what it has.
        try hand.move(50, 20);
        try hand.expect("said()", pressed.selected);
    }
    // Over the lines of a text area.
    try hand.page.run("make('textarea', '', lines)");
    try hand.press(23, 10, 1, 0, .{});
    try hand.move(53, 50);
    try hand.expect("said()", "2-21");
    hand.release(0);
}

test "a second press in a field selects the word, a third all of it, and a drag what it goes over" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(selections);
}

fn inAFrame() !void {
    var hand = try Hand.open();
    defer hand.page.close();
    try hand.page.run(
        \\document.body.innerHTML = '<iframe id=frame style="position: absolute; left: 100px; top: 50px; border: 0; width: 400px; height: 200px"></iframe>';
        \\frame.contentDocument.body.innerHTML = '<style>* { margin: 0 } input { display: block; font: 10px/20px Ahem; padding: 0; border: 0; width: 300px; height: 40px }</style><input id=inner value="hello world">';
        \\globalThis.inner = frame.contentDocument.getElementById('inner');
    );
    try hand.press(100 + 53, 50 + 20, 1, 0, .{});
    hand.release(0);
    try hand.expect("String(inner.selectionStart)", "5");
    try hand.write("X");
    try hand.expect("inner.value", "helloX world");
    // A finger's tap too.
    var finger: user_input.Pointer = .{ .pointer_id = 2, .pointer_type = .touch };
    const top = try hand.document();
    finger.place(.{ .origin = .of((try interfaces.Document.get_documentElement(top)).?), .x = 100 + 23, .y = 50 + 20, .from_viewport = true });
    finger.touch_hit = .of(pointer_point.elementAt(top, .{ .x = 100 + 23, .y = 50 + 20 }) orelse return error.NothingThere);
    finger.touch_change = .pressed;
    user_input.touchFrame(&.{&finger}, .{});
    finger.touch_change = .released;
    user_input.touchFrame(&.{&finger}, .{});
    try hand.expect("String(inner.selectionStart)", "2");
}

test "a press in a field of a frame, and a tap, find the letter there" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(inAFrame);
}
