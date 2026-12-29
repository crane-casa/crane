//! The caret of a vertical text (CSS Writing Modes 4 3.1) goes where the arrow points to, in an editing host and in a field: along its line down or
//! up, and to the line at its side, where it is as far down as before. Selection.modify() by "line" goes to the next line whichever way it is
//! (GitHub #1431; WPT selection/caret-position-should-be-correct-while-moveup-movedown.html). Until then a caret kept how far to the left it was,
//! as in lines that go across.
//!
//! The rows are Chrome 160's, and Firefox 162's but in `sideways-lr`, whose lines go up: there its upper arrow takes the caret back. In Safari
//! 27.3 the lower arrow takes it to the next line in every mode (html/line_axes.zig). By Selection.modify() the three go on alike, but that
//! Firefox keeps no column over a line that is shorter.

const std = @import("std");
const testing = std.testing;
const html = @import("html");
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

const user_input = html.user_input;

const markup =
    \\document.head.innerHTML = '<style>* { margin: 0; padding: 0; border: 0 } body { font: 10px/20px Ahem } textarea { font: inherit; display: block; resize: none } .rl { writing-mode: vertical-rl } .lr { writing-mode: vertical-lr } .up { writing-mode: sideways-lr }</style>';
    \\const text = 'abcdefgh<br>ij<br>klmnopqr', lines = Array.from({ length: 30 }, (_, i) => `<p>line${i % 10}</p>`).join('');
    \\document.body.innerHTML = ['rl', 'lr', 'up'].map((mode) => `<div id=${mode} class=${mode} contenteditable style="height: 100px; width: 100px">${text}</div><textarea id=${mode}field class=${mode} style="height: 100px; width: 100px">${text.replaceAll('<br>', '&#10;')}</textarea>`).join('') +
    \\  `<div id=box class=rl contenteditable style="height: 100px; width: 60px; overflow: auto">${lines}</div><textarea id=area class=rl style="height: 100px; width: 60px">${Array.from({ length: 30 }, (_, i) => 'line' + i % 10).join('\n')}</textarea>`;
    \\globalThis.put = (id, line, offset) => { const e = document.getElementById(id); e.focus({ preventScroll: true }); if (e.localName === 'textarea') { const at = e.value.split('\n').slice(0, line).join('\n').length + (line ? 1 : 0) + offset; e.setSelectionRange(at, at); } else getSelection().collapse(e.childNodes[0].nodeType === 3 ? e.childNodes[2 * line] : e.children[line].firstChild, offset); };
    \\globalThis.at = () => { const e = document.activeElement; if (e.localName === 'textarea') { const before = e.value.slice(0, e.selectionStart).split('\n'); return before.length - 1 + '/' + before.pop().length; } const { focusNode: n, focusOffset: o } = getSelection(); return (n.parentNode === e ? [...e.childNodes].indexOf(n) / 2 : [...e.children].indexOf(n.parentNode)) + '/' + o; };
;

fn press(page: helpers.Page, name: []const u8) !void {
    var keyboard: user_input.Keyboard = .{};
    const document = (page.browser.current_context orelse return error.NoPage).document_instance orelse return error.NoDocument;
    const pressed: user_input.Key = .{ .key = name, .code = name };
    user_input.keyDown(&keyboard, document, pressed, .{});
    user_input.keyUp(&keyboard, document, pressed, .{});
}

fn expect(page: helpers.Page, source: []const u8, expected: []const u8) !void {
    errdefer std.debug.print("{s}\n", .{source});
    const got = try page.evaluate(source);
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(expected, got);
}

/// Where the caret is put, the keys, and where it is after each.
const Row = struct { []const u8, []const []const u8, []const []const u8 };

const rows = [_]Row{
    // A letter on, and back.
    .{ "put('rl', 0, 5)", &.{ "ArrowDown", "ArrowUp", "ArrowUp" }, &.{ "0/6", "0/5", "0/4" } },
    .{ "put('lr', 0, 5)", &.{ "ArrowDown", "ArrowUp", "ArrowUp" }, &.{ "0/6", "0/5", "0/4" } },
    .{ "put('up', 0, 5)", &.{ "ArrowUp", "ArrowDown", "ArrowDown" }, &.{ "0/6", "0/5", "0/4" } },
    // A line on: it keeps how far down it was over the one that is shorter.
    .{ "put('rl', 0, 5)", &.{ "ArrowLeft", "ArrowLeft", "ArrowRight", "ArrowRight" }, &.{ "1/2", "2/5", "1/2", "0/5" } },
    .{ "put('lr', 0, 5)", &.{ "ArrowRight", "ArrowRight", "ArrowLeft", "ArrowLeft" }, &.{ "1/2", "2/5", "1/2", "0/5" } },
    .{ "put('up', 0, 5)", &.{ "ArrowRight", "ArrowRight", "ArrowLeft", "ArrowLeft" }, &.{ "1/2", "2/5", "1/2", "0/5" } },
    // To the ends of its line, and from the last line to the end of the text.
    .{ "put('rl', 0, 5)", &.{ "Home", "End", "ArrowLeft", "ArrowLeft", "ArrowLeft" }, &.{ "0/0", "0/8", "1/2", "2/8", "2/8" } },
};

fn arrows() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(markup);
    for (rows) |row| {
        const put, const keys, const places = row;
        for ([_]bool{ false, true }) |in_field| {
            const source = if (in_field) try std.fmt.allocPrint(testing.allocator, "put('{s}field', {s}", .{ put[5..7], put[10..] }) else try testing.allocator.dupe(u8, put);
            defer testing.allocator.free(source);
            try page.run(source);
            for (keys, places, 0..) |key, place, i| {
                errdefer std.debug.print("{s}, key {d}: {s}\n", .{ source, i + 1, key });
                try press(page, key);
                try expect(page, "at()", place);
            }
        }
    }
}

test "an arrow takes the caret of a vertical text where it points to" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(arrows);
}

fn modifies() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(markup);
    for ([_][]const u8{ "rl", "lr", "up" }) |mode| {
        errdefer std.debug.print("{s}\n", .{mode});
        const source = try std.fmt.allocPrint(testing.allocator, "put('{s}', 0, 5); globalThis.did = ['forward', 'forward', 'backward', 'backward'].map((way) => {{ getSelection().modify('move', way, 'line'); return at(); }}).join(' ')", .{mode});
        defer testing.allocator.free(source);
        try page.run(source);
        try expect(page, "did", "1/2 2/5 1/2 0/5");
    }
}

test "Selection.modify() by a line keeps how far along its line the caret of a vertical text is" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(modifies);
}

fn shows() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(markup);
    for ([_][]const u8{ "box", "area" }) |id| {
        errdefer std.debug.print("{s}\n", .{id});
        const source = try std.fmt.allocPrint(testing.allocator, "globalThis.shown = document.getElementById('{s}'); put('{s}', 2, 3)", .{ id, id });
        defer testing.allocator.free(source);
        try page.run(source);
        try expect(page, "shown.scrollLeft + ' ' + at()", "0 2/3");
        try press(page, "ArrowLeft");
        try expect(page, "shown.scrollLeft + ' ' + at()", "-20 3/3");
        try press(page, "ArrowRight");
        try expect(page, "shown.scrollLeft + ' ' + at()", "-20 2/3");
        try press(page, "PageDown");
        try expect(page, "shown.scrollLeft < -20 && shown.scrollTop === 0 && +at().split('/')[0] > 2 && at().split('/')[1] === '3'", "true");
    }
}

test "what is shown of a vertical text goes along with its caret, a line and a page to the left" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(shows);
}
