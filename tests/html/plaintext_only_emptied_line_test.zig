//! A line that a deletion empties in a `contenteditable=plaintext-only` keeps the element that its letters were in (Refs #1151).
//!
//! The next letter had the element's style while the caret stayed: the state overrides carry it (specs/w3c/execCommand.md), and they are
//! unset when the caret moves. In a rich text the user makes the style again; in a plaintext-only host nobody can, for its styling
//! commands are disabled. Gecko keeps the element for that reason (HTMLEditorDeleteHandler.cpp: "Don't remove empty inline elements in the
//! plaintext-only mode because nobody can restore the style again"), and so does the specification's own order: "delete the selection"
//! pads the emptied parent (step 25.3) before it strips what is empty (25.4). In a rich text all three browsers strip first.
//!
//! WPT editing/plaintext-only/insertText.html, "Moving caret shouldn't cause loosing the style"; for the rich text editing/run/delete.html.

const std = @import("std");
const testing = std.testing;
const html = @import("html");
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");
const harness = @import("editing4_harness.zig");

const user_input = html.user_input;

const down: user_input.Key = .{ .key = "ArrowDown", .code = "ArrowDown", .key_code = 40 };
const up: user_input.Key = .{ .key = "ArrowUp", .code = "ArrowUp", .key_code = 38 };
const letter: user_input.Key = .{ .key = "a", .code = "KeyA", .key_code = 65, .text = "a" };

fn press(page: helpers.Page, key: user_input.Key) !void {
    var keyboard: user_input.Keyboard = .{};
    const document = (page.browser.current_context orelse return error.NoPage).document_instance orelse return error.NoDocument;
    user_input.keyDown(&keyboard, document, key, .{});
    user_input.keyUp(&keyboard, document, key, .{});
}

const Row = struct {
    host: []const u8 = "plaintext-only",
    markup: []const u8,
    command: []const u8 = "delete",
    /// What the deletion leaves.
    left: []const u8,
    /// ... with a letter written then.
    written: []const u8,
    /// ... and with one written after the caret has gone to the next paragraph and come back.
    written_later: []const u8,
};

const rows = [_]Row{
    .{ .markup = "<p><b>A[]</b></p><p>B</p>", .left = "<p><b><br></b></p><p>B</p>", .written = "<p><b>a</b></p><p>B</p>", .written_later = "<p><b>a</b></p><p>B</p>" },
    .{ .markup = "<p><b>[]A</b></p><p>B</p>", .command = "forwardDelete", .left = "<p><b><br></b></p><p>B</p>", .written = "<p><b>a</b></p><p>B</p>", .written_later = "<p><b>a</b></p><p>B</p>" },
    .{ .markup = "<p><b>[A]</b></p><p>B</p>", .left = "<p><b><br></b></p><p>B</p>", .written = "<p><b>a</b></p><p>B</p>", .written_later = "<p><b>a</b></p><p>B</p>" },
    .{ .markup = "<p><b><i>[A]</i></b></p><p>B</p>", .left = "<p><b><i><br></i></b></p><p>B</p>", .written = "<p><b><i>a</i></b></p><p>B</p>", .written_later = "<p><b><i>a</i></b></p><p>B</p>" },
    // With something else on the line the element goes, and the caret comes back into the text beside it.
    .{ .markup = "<p>x<b>[A]</b>y</p><p>B</p>", .left = "<p>xy</p><p>B</p>", .written = "<p>x<b>a</b>y</p><p>B</p>", .written_later = "<p>xay</p><p>B</p>" },
    // A rich text, whose user makes the style again.
    .{ .host = "true", .markup = "<p><b>[A]</b></p><p>B</p>", .left = "<p><br></p><p>B</p>", .written = "<p><b>a</b></p><p>B</p>", .written_later = "<p>a</p><p>B</p>" },
};

const Way = enum { stays, by_line, by_keys };

fn write(page: helpers.Page, row: Row, way: Way) !bool {
    const arena = testing.allocator;
    const setup = try std.fmt.allocPrint(arena, "document.getElementById('host').setAttribute('contenteditable', '{s}'); document.getElementById('host').focus(); setupHost({f}); document.execCommand('{s}')", .{ row.host, std.json.fmt(row.markup, .{}), row.command });
    defer arena.free(setup);
    try page.run(setup);
    const left = try page.evaluate("hostHTML()");
    defer arena.free(left);
    switch (way) {
        .stays => {},
        .by_line => try page.run("getSelection().modify('move', 'forward', 'line'); if (getSelection().focusNode.data !== 'B') throw new Error('not on the next line'); getSelection().modify('move', 'backward', 'line');"),
        .by_keys => {
            try press(page, down);
            try page.run("if (getSelection().focusNode.data !== 'B') throw new Error('not on the next line');");
            try press(page, up);
        },
    }
    try press(page, letter);
    const written = try page.evaluate("hostHTML()");
    defer arena.free(written);
    const expected = if (way == .stays) row.written else row.written_later;
    if (std.mem.eql(u8, left, row.left) and std.mem.eql(u8, written, expected)) return true;
    std.debug.print("{s} of {s} in {s}, {s}: expected {s} and then {s}, got {s} and {s}\n", .{ row.command, row.markup, row.host, @tagName(way), row.left, expected, left, written });
    return false;
}

fn emptiedLines() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(harness.setup_script);
    var failures: usize = 0;
    for (rows) |row| for (std.enums.values(Way)) |way| {
        // With no layout there are no lines for the caret to go over.
        if (way != .stays and platform.capabilities.layout == .unsupported) continue;
        if (!try write(page, row, way)) failures += 1;
    };
    try testing.expectEqual(@as(usize, 0), failures);
}

test "a line emptied in a plaintext-only host keeps the element that its letters were in, for the letter that comes after the caret was elsewhere" {
    try helpers.onFreshThread(emptiedLines);
}
