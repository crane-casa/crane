//! The editor's commands that a client names with a key (Input.dispatchKeyEvent's
//! `commands`; GitHub #995): they run in place of what the key does by itself.
//! Playwright names them on macOS, where the browser and not the page says what a key
//! does in the editor: `press('Meta+ArrowLeft')` comes with `moveToLeftEndOfLine`.

const std = @import("std");
const testing = std.testing;
const events = @import("page_events.zig");
const Fixture = events.Fixture;

const pages = [_]events.Page{.{ "/field", "<!doctype html><title>field</title><input id=text><div id=edit contenteditable></div>" ++
    "<script>const put = (value, at) => { text.value = value; text.focus(); text.setSelectionRange(at, at); return '' };" ++
    "const is = () => JSON.stringify(text.value) + ' ' + text.selectionStart + '-' + text.selectionEnd + ' ' + (text.selectionDirection === 'backward' ? 'b' : 'f');</script>", "" }};

/// Press a key that does nothing by itself, or `key`, with `commands`, a JSON array.
fn press(f: *Fixture, key: []const u8, commands: []const u8) !void {
    const arena = f.arena_state.allocator();
    _ = try f.call("Input.dispatchKeyEvent", try std.fmt.allocPrint(arena, "{{\"type\":\"rawKeyDown\",\"key\":\"{s}\",\"code\":\"{s}\",\"commands\":{s}}}", .{ key, key, commands }));
    _ = try f.call("Input.dispatchKeyEvent", try std.fmt.allocPrint(arena, "{{\"type\":\"keyUp\",\"key\":\"{s}\",\"code\":\"{s}\"}}", .{ key, key }));
}

test "a key does what the client says that it does in the editor, in a field" {
    var f: Fixture = .{};
    try f.start(.{}, &pages);
    defer f.stop();
    try f.enable();
    try f.navigate("/field");
    const Row = struct { key: []const u8 = "F13", commands: []const u8, is: []const u8 };
    for ([_]Row{
        .{ .commands = "[\"selectAll\"]", .is = "\"hello world\" 0-11 f" },
        .{ .commands = "[\"moveToEndOfLine\"]", .is = "\"hello world\" 11-11 f" },
        .{ .commands = "[\"moveToLeftEndOfLine\"]", .is = "\"hello world\" 0-0 f" },
        .{ .commands = "[\"moveToBeginningOfLineAndModifySelection\"]", .is = "\"hello world\" 0-5 b" },
        .{ .commands = "[\"moveToEndOfDocumentAndModifySelection:\"]", .is = "\"hello world\" 5-11 f" },
        .{ .commands = "[\"moveWordLeft\"]", .is = "\"hello world\" 0-0 f" },
        .{ .commands = "[\"moveDown\"]", .is = "\"hello world\" 11-11 f" },
        .{ .commands = "[\"deleteForward\"]", .is = "\"helloworld\" 5-5 f" },
        .{ .commands = "[\"deleteWordBackward\"]", .is = "\" world\" 0-0 f" },
        .{ .commands = "[\"deleteBackward\",\"deleteBackward\"]", .is = "\"hel world\" 3-3 f" },
        .{ .commands = "[\"selectAll\",\"copy\",\"moveRight\",\"paste\"]", .is = "\"hello worldhello world\" 22-22 f" },
        .{ .commands = "[\"deleteBackward\",\"undo\"]", .is = "\"hello world\" 5-5 f" },
        .{ .commands = "[\"deleteWordBackward\",\"undo\",\"redo\"]", .is = "\" world\" 0-0 f" },
        // One that is not carried out ends them, and with none before it the key does
        // what it does by itself.
        .{ .commands = "[\"moveLeft\",\"makeCoffee\",\"moveLeft\"]", .is = "\"hello world\" 4-4 f" },
        .{ .key = "End", .commands = "[\"makeCoffee\"]", .is = "\"hello world\" 11-11 f" },
        .{ .key = "End", .commands = "[]", .is = "\"hello world\" 11-11 f" },
        // In place of the key's own.
        .{ .key = "End", .commands = "[\"moveLeft\"]", .is = "\"hello world\" 4-4 f" },
    }) |row| {
        errdefer std.debug.print("{s} with {s}\n", .{ row.key, row.commands });
        _ = try f.evaluate("put('hello world', 5)");
        try press(&f, row.key, row.commands);
        try testing.expectEqualStrings(row.is, try f.evaluate("is()"));
    }
    // A page that cancels the key cancels them.
    _ = try f.evaluate("text.addEventListener('keydown', e => e.preventDefault()), put('hello world', 5)");
    try press(&f, "F13", "[\"selectAll\"]");
    try testing.expectEqualStrings("\"hello world\" 5-5 f", try f.evaluate("is()"));
}

test "a key does what the client says that it does in the editor, in what can be edited" {
    var f: Fixture = .{};
    try f.start(.{}, &pages);
    defer f.stop();
    try f.enable();
    try f.navigate("/field");
    _ = try f.evaluate("edit.textContent = 'hello', edit.focus(), getSelection().collapse(edit.firstChild, 5), ''");
    const Row = struct { commands: []const u8, is: []const u8 };
    for ([_]Row{
        .{ .commands = "[\"moveToBeginningOfDocument\"]", .is = "hello 0-0" },
        .{ .commands = "[\"moveRight\",\"moveRightAndModifySelection\"]", .is = "hello 1-2" },
        .{ .commands = "[\"deleteBackward\"]", .is = "hllo 1-1" },
        .{ .commands = "[\"undo\"]", .is = "hello 1-2" },
        .{ .commands = "[\"selectAll\",\"deleteBackward\"]", .is = " 0-0" },
    }) |row| {
        errdefer std.debug.print("{s}\n", .{row.commands});
        try press(&f, "F13", row.commands);
        try testing.expectEqualStrings(row.is, try f.evaluate("(s => edit.textContent + ' ' + s.anchorOffset + '-' + s.focusOffset)(getSelection())"));
    }
}
