//! Where a key takes the caret of a field, and what it selects (GitHub #995):
//! Control+A, Home, End and the up and down arrows did nothing.
//!
//! The rows are Chrome for Testing 160.0.8195.19's on Linux, asked over CDP for each
//! key from each caret and selection (wpt-results/lanes/str652/995-evidence/
//! chrome.txt, selects.txt). The lines that a text area wraps are in
//! str652_text_area_test.zig.

const std = @import("std");
const testing = std.testing;
const builtin = @import("builtin");
const html = @import("html");
const helpers = @import("edges_node_holders_helpers.zig");
const harness = @import("editing4_harness.zig");
const user_input = html.user_input;

const Key = user_input.Key;

fn named(name: []const u8) Key {
    return if (std.mem.eql(u8, name, "a")) .{ .key = "a", .code = "KeyA", .key_code = 65, .text = "a" } else .{ .key = name, .code = name };
}

/// Press `combination`, "Control+Shift+Home" being one, on `keyboard`.
fn press(page: helpers.Page, keyboard: *user_input.Keyboard, combination: []const u8) void {
    var modifiers: user_input.Modifiers = .{};
    var parts = std.mem.splitScalar(u8, combination, '+');
    while (parts.next()) |part| {
        if (std.mem.eql(u8, part, "Shift")) {
            modifiers.shift = true;
        } else if (std.mem.eql(u8, part, "Control")) {
            modifiers.ctrl = true;
        } else if (std.mem.eql(u8, part, "Meta")) {
            modifiers.meta = true;
        } else {
            const document = page.browser.current_context.?.document_instance.?;
            user_input.keyDown(keyboard, document, named(part), modifiers);
            user_input.keyUp(keyboard, document, named(part), modifiers);
        }
    }
}

const script =
    \\document.body.innerHTML = '<input id=text><textarea id=area style="font-family: monospace"></textarea>';
    \\globalThis.put = (id, value, start, end, direction) => {
    \\  const field = document.getElementById(id);
    \\  field.value = value; field.focus(); field.setSelectionRange(start, end, direction);
    \\};
    \\globalThis.at = id => {
    \\  const field = document.getElementById(id);
    \\  return field.selectionStart + '-' + field.selectionEnd + ' ' + (field.selectionDirection === 'backward' ? 'b' : 'f');
    \\};
;

/// `<field> <start>-<end> <direction>: <keys> <start>-<end> <f or b>; ...`, in a field
/// of "hello world" and a text area of "one\ntwo three\n\nfour".
const chromes =
    \\text 3-3 none: Home 0-0 f; End 11-11 f; Shift+Home 0-3 b; Shift+End 3-11 f; Control+Home 0-0 f; Control+End 11-11 f; Control+Shift+Home 0-3 b; Control+Shift+End 3-11 f; ArrowUp 0-0 f; ArrowDown 11-11 f; Shift+ArrowUp 0-3 b; Shift+ArrowDown 3-11 f; Control+a 0-11 f
    \\text 11-11 none: Home 0-0 f; End 11-11 f; Shift+Home 0-11 b; Shift+End 11-11 f; Control+Home 0-0 f; Control+End 11-11 f; Control+Shift+Home 0-11 b; Control+Shift+End 11-11 f; ArrowUp 0-0 f; ArrowDown 11-11 f; Shift+ArrowUp 0-11 b; Shift+ArrowDown 11-11 f; Control+a 0-11 f
    \\text 2-7 forward: Home 0-0 f; End 11-11 f; Shift+Home 0-2 b; Shift+End 2-11 f; Control+Home 0-0 f; Control+End 11-11 f; Control+Shift+Home 0-2 b; Control+Shift+End 2-11 f; ArrowUp 0-0 f; ArrowDown 11-11 f; Shift+ArrowUp 0-2 b; Shift+ArrowDown 2-11 f; Control+a 0-11 f
    \\text 2-7 backward: Home 0-0 f; End 11-11 f; Shift+Home 0-7 b; Shift+End 7-11 f; Control+Home 0-0 f; Control+End 11-11 f; Control+Shift+Home 0-7 b; Control+Shift+End 7-11 f; ArrowUp 0-0 f; ArrowDown 11-11 f; Shift+ArrowUp 0-7 b; Shift+ArrowDown 7-11 f; Control+a 0-11 f
    \\text 0-0 none: Home 0-0 f; End 11-11 f; Shift+Home 0-0 f; Shift+End 0-11 f; Control+Home 0-0 f; Control+End 11-11 f; Control+Shift+Home 0-0 f; Control+Shift+End 0-11 f; ArrowUp 0-0 f; ArrowDown 11-11 f; Shift+ArrowUp 0-0 f; Shift+ArrowDown 0-11 f; Control+a 0-11 f
    \\area 1-1 none: Home 0-0 f; End 3-3 f; Shift+Home 0-1 b; Shift+End 1-3 f; Control+Home 0-0 f; Control+End 19-19 f; Control+Shift+Home 0-1 b; Control+Shift+End 1-19 f; ArrowUp 0-0 f; ArrowDown 5-5 f; Shift+ArrowUp 0-1 b; Shift+ArrowDown 1-5 f; Control+a 0-19 f
    \\area 9-9 none: Home 4-4 f; End 13-13 f; Shift+Home 4-9 b; Shift+End 9-13 f; Control+Home 0-0 f; Control+End 19-19 f; Control+Shift+Home 0-9 b; Control+Shift+End 9-19 f; ArrowUp 3-3 f; ArrowDown 14-14 f; Shift+ArrowUp 3-9 b; Shift+ArrowDown 9-14 f; Control+a 0-19 f
    \\area 14-14 none: Home 14-14 f; End 14-14 f; Shift+Home 14-14 f; Shift+End 14-14 f; Control+Home 0-0 f; Control+End 19-19 f; Control+Shift+Home 0-14 b; Control+Shift+End 14-19 f; ArrowUp 4-4 f; ArrowDown 15-15 f; Shift+ArrowUp 4-14 b; Shift+ArrowDown 14-15 f; Control+a 0-19 f
    \\area 17-17 none: Home 15-15 f; End 19-19 f; Shift+Home 15-17 b; Shift+End 17-19 f; Control+Home 0-0 f; Control+End 19-19 f; Control+Shift+Home 0-17 b; Control+Shift+End 17-19 f; ArrowUp 14-14 f; ArrowDown 19-19 f; Shift+ArrowUp 14-17 b; Shift+ArrowDown 17-19 f; Control+a 0-19 f
    \\area 5-9 forward: Home 4-4 f; End 13-13 f; Shift+Home 4-5 b; Shift+End 5-13 f; Control+Home 0-0 f; Control+End 19-19 f; Control+Shift+Home 0-5 b; Control+Shift+End 5-19 f; ArrowUp 3-3 f; ArrowDown 14-14 f; Shift+ArrowUp 3-5 b; Shift+ArrowDown 5-14 f; Control+a 0-19 f
    \\area 5-9 backward: Home 4-4 f; End 13-13 f; Shift+Home 4-9 b; Shift+End 9-13 f; Control+Home 0-0 f; Control+End 19-19 f; Control+Shift+Home 0-9 b; Control+Shift+End 9-19 f; ArrowUp 1-1 f; ArrowDown 14-14 f; Shift+ArrowUp 1-9 b; Shift+ArrowDown 9-14 f; Control+a 0-19 f
    \\area 19-19 none: Home 15-15 f; End 19-19 f; Shift+Home 15-19 b; Shift+End 19-19 f; Control+Home 0-0 f; Control+End 19-19 f; Control+Shift+Home 0-19 b; Control+Shift+End 19-19 f; ArrowUp 14-14 f; ArrowDown 19-19 f; Shift+ArrowUp 14-19 b; Shift+ArrowDown 19-19 f; Control+a 0-19 f
;

fn everyKey() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(script);
    var wrong: std.ArrayList(u8) = .empty;
    defer wrong.deinit(testing.allocator);
    var rows = std.mem.tokenizeScalar(u8, chromes, '\n');
    while (rows.next()) |row| {
        const head_end = std.mem.indexOf(u8, row, ": ").?;
        var head = std.mem.splitScalar(u8, row[0..head_end], ' ');
        const id = head.next().?;
        const range = head.next().?;
        const direction = head.next().?;
        const dash = std.mem.indexOfScalar(u8, range, '-').?;
        var cells = std.mem.splitSequence(u8, row[head_end + 2 ..], "; ");
        while (cells.next()) |cell| {
            const keys_end = std.mem.indexOfScalar(u8, cell, ' ').?;
            const keys = cell[0..keys_end];
            // macOS has others for these.
            if (builtin.os.tag == .macos and std.mem.startsWith(u8, keys, "Control")) continue;
            const put = try std.fmt.allocPrint(testing.allocator, "put('{s}', {s}, {s}, {s}, '{s}')", .{ id, if (std.mem.eql(u8, id, "text")) "'hello world'" else "'one\\ntwo three\\n\\nfour'", range[0..dash], range[dash + 1 ..], direction });
            defer testing.allocator.free(put);
            try page.run(put);
            var keyboard: user_input.Keyboard = .{};
            press(page, &keyboard, keys);
            const is = try page.evaluate(if (std.mem.eql(u8, id, "text")) "at('text')" else "at('area')");
            defer testing.allocator.free(is);
            if (!std.mem.eql(u8, is, cell[keys_end + 1 ..])) try wrong.print(testing.allocator, "{s}: {s} goes to {s}, not to {s}\n", .{ row[0..head_end], keys, is, cell[keys_end + 1 ..] });
        }
    }
    try testing.expectEqualStrings("", wrong.items);
}

test "each key that goes by lines, and the one that selects all, takes the caret of a field where Chrome's does" {
    try helpers.onFreshThread(everyKey);
}

fn column() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(script);
    try page.run("put('area', 'a long line\\nab\\nanother one', 8, 8)");
    var keyboard: user_input.Keyboard = .{};
    const path = [_]struct { []const u8, []const u8 }{
        .{ "ArrowDown", "14-14 f" }, .{ "ArrowDown", "23-23 f" }, .{ "ArrowUp", "14-14 f" },   .{ "ArrowUp", "8-8 f" },
        // Any other key ends it.
        .{ "ArrowDown", "14-14 f" }, .{ "ArrowLeft", "13-13 f" }, .{ "ArrowDown", "16-16 f" },
    };
    for (path) |step| {
        press(page, &keyboard, step[0]);
        try harness.expectEval(page, "at('area')", step[1]);
    }
    // A caret that the page has put elsewhere since has a column of its own.
    try page.run("put('area', 'a long line\\nab\\nanother one', 8, 8)");
    press(page, &keyboard, "ArrowDown");
    try page.run("document.getElementById('area').setSelectionRange(12, 12)");
    press(page, &keyboard, "ArrowDown");
    try harness.expectEval(page, "at('area')", "15-15 f");
    // Also where that is the end of what the key had selected.
    try page.run("put('area', 'a long line\\nab\\nanother one', 8, 8)");
    press(page, &keyboard, "Shift+ArrowDown");
    try harness.expectEval(page, "at('area')", "8-14 f");
    try page.run("document.getElementById('area').setSelectionRange(14, 14)");
    press(page, &keyboard, "ArrowDown");
    try harness.expectEval(page, "at('area')", "17-17 f");
}

test "the up and down arrows keep the column that they came from, over a line that is shorter" {
    try helpers.onFreshThread(column);
}

fn whatThePageHears() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(script);
    try page.run(
        \\globalThis.said = [];
        \\for (const type of ['keydown', 'keyup', 'selectstart', 'select', 'beforeinput', 'input']) addEventListener(type, e => said.push(e.type + (e.isTrusted ? '' : ' untrusted')), true);
        \\globalThis.heard = () => said.splice(0).join(' ');
    );
    const control = if (builtin.os.tag == .macos) "Meta" else "Control";
    var keyboard: user_input.Keyboard = .{};
    const Row = struct { keys: []const u8, hears: []const u8, at: []const u8 };
    for ([_]Row{
        .{ .keys = control ++ "+a", .hears = "keydown selectstart select keyup", .at = "0-11 f" },
        .{ .keys = "Shift+Home", .hears = "keydown select keyup", .at = "0-5 b" },
        .{ .keys = "Shift+ArrowLeft", .hears = "keydown select keyup", .at = "4-5 b" },
        // A caret alone selects nothing.
        .{ .keys = "Home", .hears = "keydown keyup", .at = "0-0 f" },
        .{ .keys = "ArrowDown", .hears = "keydown keyup", .at = "11-11 f" },
        .{ .keys = "ArrowLeft", .hears = "keydown keyup", .at = "4-4 f" },
    }) |row| {
        errdefer std.debug.print("{s}\n", .{row.keys});
        try page.run("put('text', 'hello world', 5, 5)");
        // What the script's own selection queued is through.
        try page.settle();
        try page.run("said.length = 0");
        press(page, &keyboard, row.keys);
        try harness.expectEval(page, "heard()", row.hears);
        try harness.expectEval(page, "at('text')", row.at);
    }
    // What is selected is replaced by what is typed.
    try page.run("put('text', 'hello world', 5, 5)");
    press(page, &keyboard, control ++ "+a");
    user_input.keyDown(&keyboard, page.browser.current_context.?.document_instance.?, .{ .key = "z", .code = "KeyZ", .key_code = 90, .text = "z" }, .{});
    try harness.expectEval(page, "document.getElementById('text').value", "z");
    // A key that the page cancels does none of it.
    try page.run("document.getElementById('text').addEventListener('keydown', e => e.preventDefault()); put('text', 'hello world', 2, 2)");
    for ([_][]const u8{ control ++ "+a", "Home", "Shift+End", "ArrowUp" }) |keys| press(page, &keyboard, keys);
    try harness.expectEval(page, "at('text')", "2-2 f");
}

test "a page hears select for what the user selects in a field by a key, and the key that it cancels does nothing" {
    try helpers.onFreshThread(whatThePageHears);
}

fn otherFields() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(script);
    const control = if (builtin.os.tag == .macos) "Meta" else "Control";
    var keyboard: user_input.Keyboard = .{};
    // A field that cannot be written to can be gone through, and selected.
    try page.run("document.getElementById('text').readOnly = true; put('text', 'read only', 2, 2)");
    press(page, &keyboard, "Home");
    try harness.expectEval(page, "at('text')", "0-0 f");
    press(page, &keyboard, "Shift+End");
    try harness.expectEval(page, "at('text')", "0-9 f");
    try page.run("put('text', 'read only', 2, 2)");
    press(page, &keyboard, control ++ "+a");
    try harness.expectEval(page, "at('text')", "0-9 f");
    // An address and a number have no selection that a script can read.
    try page.run("document.getElementById('text').readOnly = false");
    for ([_][3][]const u8{ .{ "email", "a@b.cd", "z" }, .{ "number", "123", "7" } }) |row| {
        const set = try std.fmt.allocPrint(testing.allocator, "(f => {{ f.type = '{s}'; f.value = '{s}'; f.focus() }})(document.getElementById('text'))", .{ row[0], row[1] });
        defer testing.allocator.free(set);
        try page.run(set);
        press(page, &keyboard, control ++ "+a");
        user_input.keyDown(&keyboard, page.browser.current_context.?.document_instance.?, .{ .key = row[2], .text = row[2] }, .{});
        try harness.expectEval(page, "document.getElementById('text').value", row[2]);
    }
}

test "a field that is read-only, an address field and a number field take the keys too" {
    try helpers.onFreshThread(otherFields);
}
