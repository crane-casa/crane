//! The editor's commands that a key press may come with, by their names (CDP's
//! Input.dispatchKeyEvent `commands`; GitHub #995).
//!
//! On macOS AppKit, not the page, says what a key does in the editor: Chromium's
//! browser process asks it and sends the names along with the key
//! (content/app_shim_remote_cocoa/render_widget_host_view_cocoa.mm), and Blink runs
//! those in place of its own table of keys (WebFrameWidgetImpl::
//! HandleCurrentKeyboardEvent). Playwright names them so on a Mac, from a table of its
//! own (server/macEditingCommands.ts); nothing else in the key says that Control+E goes
//! to the end of the line.

const std = @import("std");

pub const EditorCommand = struct {
    does: Does,
    /// To the end, and not to the start; or to the right, and not to the left.
    forward: bool = false,
    /// To a side, as the letters are seen: in a text that runs from right to left the next one is at the left (caret_sides.zig).
    by_side: bool = false,
    /// The selection goes along.
    extend: bool = false,

    pub const Does = enum {
        move_character,
        move_word,
        move_line,
        move_to_line_edge,
        move_to_text_edge,
        delete_character,
        delete_word,
        select_all,
        copy,
        cut,
        paste,
        undo,
        redo,
    };

    /// The command `name`, as Blink reads it (WebLocalFrameImpl::ExecuteCommand): its
    /// first letter small or not, and with the colon of a method of AppKit's or without.
    /// Null for one that Crane does not carry out: the key does what it does by itself
    /// then.
    pub fn named(name: []const u8) ?EditorCommand {
        const plain = if (std.mem.endsWith(u8, name, ":")) name[0 .. name.len - 1] else name;
        var buffer: [longest]u8 = undefined;
        if (plain.len == 0 or plain.len > longest) return null;
        @memcpy(buffer[0..plain.len], plain);
        buffer[0] = std.ascii.toLower(buffer[0]);
        return commands.get(buffer[0..plain.len]);
    }
};

const longest = blk: {
    var most: usize = 0;
    for (list) |entry| most = @max(most, entry[0].len);
    break :blk most;
};

const commands = std.StaticStringMap(EditorCommand).initComptime(list);

const list = blk: {
    var all: []const struct { []const u8, EditorCommand } = &.{
        .{ "deleteBackward", .{ .does = .delete_character } },
        .{ "deleteForward", .{ .does = .delete_character, .forward = true } },
        .{ "deleteWordBackward", .{ .does = .delete_word } },
        .{ "deleteWordForward", .{ .does = .delete_word, .forward = true } },
        .{ "selectAll", .{ .does = .select_all } },
        .{ "copy", .{ .does = .copy } },
        .{ "cut", .{ .does = .cut } },
        .{ "paste", .{ .does = .paste } },
        .{ "undo", .{ .does = .undo } },
        .{ "redo", .{ .does = .redo } },
    };
    // Each that moves the caret has a twin that takes the selection along. A paragraph is a
    // line, as for the keys (user_input.zig).
    for ([_]struct { []const u8, EditorCommand.Does, bool }{
        .{ "moveLeft", .move_character, false },
        .{ "moveRight", .move_character, true },
        .{ "moveBackward", .move_character, false },
        .{ "moveForward", .move_character, true },
        .{ "moveWordLeft", .move_word, false },
        .{ "moveWordRight", .move_word, true },
        .{ "moveWordBackward", .move_word, false },
        .{ "moveWordForward", .move_word, true },
        .{ "moveUp", .move_line, false },
        .{ "moveDown", .move_line, true },
        .{ "moveToBeginningOfLine", .move_to_line_edge, false },
        .{ "moveToEndOfLine", .move_to_line_edge, true },
        .{ "moveToLeftEndOfLine", .move_to_line_edge, false },
        .{ "moveToRightEndOfLine", .move_to_line_edge, true },
        .{ "moveToBeginningOfParagraph", .move_to_line_edge, false },
        .{ "moveToEndOfParagraph", .move_to_line_edge, true },
        .{ "moveToBeginningOfDocument", .move_to_text_edge, false },
        .{ "moveToEndOfDocument", .move_to_text_edge, true },
    }) |motion| {
        const name, const does, const forward = motion;
        const by_side = std.mem.find(u8, name, "Left") != null or std.mem.find(u8, name, "Right") != null;
        all = all ++ .{
            .{ name, EditorCommand{ .does = does, .forward = forward, .by_side = by_side } },
            .{ name ++ "AndModifySelection", EditorCommand{ .does = does, .forward = forward, .by_side = by_side, .extend = true } },
        };
    }
    break :blk all;
};

test "a command is found by its name, as AppKit and Blink write it" {
    const Row = struct { []const u8, ?EditorCommand };
    for ([_]Row{
        .{ "selectAll", .{ .does = .select_all } },
        .{ "SelectAll", .{ .does = .select_all } },
        .{ "selectAll:", .{ .does = .select_all } },
        .{ "moveToEndOfLine", .{ .does = .move_to_line_edge, .forward = true } },
        .{ "moveToBeginningOfDocumentAndModifySelection", .{ .does = .move_to_text_edge, .extend = true } },
        .{ "moveWordRightAndModifySelection", .{ .does = .move_word, .forward = true, .by_side = true, .extend = true } },
        .{ "moveWordForward", .{ .does = .move_word, .forward = true } },
        .{ "deleteWordBackward", .{ .does = .delete_word } },
        .{ "scrollToEndOfDocument", null },
        .{ "moveToEndOfLineAndModifySelectionAndMore", null },
        .{ ":", null },
        .{ "", null },
    }) |row| {
        const name, const command = row;
        try std.testing.expectEqual(command, EditorCommand.named(name));
    }
}
