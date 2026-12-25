//! What becomes of text that is put into a field, by a client or a user (GitHub #1361) and by the page's own commands (GitHub #1362).
//! Asked of Chrome 160: wpt-results/lanes/cmds1/evidence/fields/byscript-chrome160.txt.

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const page =
    \\<!doctype html><title>page</title><style>#f { width: 200px; height: 40px }</style><body><script>
    \\log = [];
    \\for (const type of ['beforeinput', 'input']) addEventListener(type, e => log.push([type, e.inputType, e.data == null ? '' : JSON.stringify(e.data)].filter(Boolean).join(' ')), true);
    \\make = html => { document.body.innerHTML = html; f = document.querySelector('#f'); f.focus(); f.setSelectionRange?.(1, 1); log.length = 0; };
    \\at = () => log.splice(0).join(', ') + ' -> ' + JSON.stringify(f.value);
    \\</script>
;
const pages = [_]events.Page{.{ "/page", page, "" }};

const Key = struct { type: []const u8 = "rawKeyDown", key: []const u8, code: []const u8, windowsVirtualKeyCode: i64, modifiers: i64 = 2, commands: []const []const u8 };

/// `text` is pasted into the field that `markup` makes.
fn paste(tab: Tab, markup: []const u8, text: []const u8) !void {
    try tab.run(try tab.format("make('<textarea id=f></textarea>'); f.value = {f}; f.select()", .{std.json.fmt(text, .{})}));
    _ = try tab.ok("Input.dispatchKeyEvent", Key{ .key = "c", .code = "KeyC", .windowsVirtualKeyCode = 67, .commands = &.{"copy"} });
    try tab.run(try tab.format("make('{s}')", .{markup}));
    _ = try tab.ok("Input.dispatchKeyEvent", Key{ .key = "v", .code = "KeyV", .windowsVirtualKeyCode = 86, .commands = &.{"paste"} });
}

fn drop(tab: Tab, text: []const u8) !void {
    const Item = struct { mimeType: []const u8 = "text/plain", data: []const u8 };
    const data = .{ .items = @as([]const Item, &.{.{ .data = text }}), .dragOperationsMask = 1 };
    for ([_][]const u8{ "dragEnter", "dragOver", "drop" }) |kind| _ = try tab.ok("Input.dispatchDragEvent", .{ .type = kind, .x = 20, .y = 20, .data = data });
}

const input = "<input id=f value=vw>";
const area = "<textarea id=f>vw</textarea>";

test "a line break in what is put into an input is a space, and those at its end are left out" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const tab: Tab = .first(&fx);
    try tab.go("/page");
    // The text, as the page's events have it and as an input has it.
    const cases = [_]struct { []const u8, []const u8 }{ .{ "x\ny", "x y" }, .{ "x\r\ny", "x y" }, .{ "x\ry", "x y" }, .{ "\nx\n\ny\n", " x  y" }, .{ "x\n", "x" } };
    for (cases) |case| {
        const text, const taken = case;
        errdefer std.debug.print("{f}\n", .{std.json.fmt(text, .{})});
        const quoted = try tab.format("{f}", .{std.json.fmt(text, .{})});
        try tab.run("make('" ++ input ++ "')");
        _ = try tab.ok("Input.insertText", .{ .text = text });
        try tab.expect(try tab.format("beforeinput insertText {s}, input insertText \"{s}\" -> \"v{s}w\"", .{ quoted, taken, taken }), "at()");
        try drop(tab, text);
        try tab.expect(try tab.format("beforeinput insertFromDrop {s}, input insertFromDrop \"{s}\" -> \"v{s}w{s}\"", .{ quoted, taken, taken, taken }), "at()");
        // The clipboard has one kind of line break.
        try paste(tab, input, text);
        const pasted = try std.mem.replaceOwned(u8, fx.arena_state.allocator(), try std.mem.replaceOwned(u8, fx.arena_state.allocator(), text, "\r\n", "\n"), "\r", "\n");
        try tab.expect(try tab.format("beforeinput insertFromPaste {f}, input insertFromPaste \"{s}\" -> \"v{s}w\"", .{ std.json.fmt(pasted, .{}), taken, taken }), "at()");
        try tab.run(try tab.format("make('" ++ input ++ "'); document.execCommand('insertText', false, {s})", .{quoted}));
        try tab.expect(try tab.format("\"v{s}w\"", .{taken}), "JSON.stringify(f.value)");
        // What script gives an input has its line breaks stripped, by the standard.
        try tab.run(try tab.format("f.value = {s}", .{quoted}));
        try testing.expect(std.mem.indexOfAny(u8, try tab.says("f.value"), "\r\n") == null);
    }
    // Nothing but line breaks is nothing, or takes the selection's place.
    for ([_][2][]const u8{ .{ "", "beforeinput insertText \"\\r\\n\\n\" -> \"vw\"" }, .{ "f.select()", "beforeinput insertText \"\\r\\n\\n\", input insertText \"\" -> \"\"" } }) |case| {
        try tab.run(try tab.format("make('" ++ input ++ "'); {s}", .{case[0]}));
        _ = try tab.ok("Input.insertText", .{ .text = "\r\n\n" });
        try tab.expect(case[1], "at()");
    }
    // It is a space that counts; a text area keeps its lines.
    try tab.run("make('<input id=f value=vw maxlength=4>')");
    _ = try tab.ok("Input.insertText", .{ .text = "x\r\nyz" });
    try tab.expect("vx w", "f.value");
    try tab.run("make('" ++ area ++ "')");
    _ = try tab.ok("Input.insertText", .{ .text = "x\ny\n" });
    try tab.expect("beforeinput insertText \"x\\ny\\n\", input insertText \"x\\ny\\n\" -> \"vx\\ny\\nw\"", "at()");
}

test "a page's own command in a field is told by its input event alone, and breaks the line of a text area" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const tab: Tab = .first(&fx);
    try tab.go("/page");
    for ([_]struct { []const u8, []const u8, []const u8 }{
        .{ input, "'insertText', false, 'z'", "true input insertText \"z\" -> \"vzw\"" },
        .{ input, "'delete'", "true input deleteContentBackward -> \"w\"" },
        .{ input, "'forwardDelete'", "true input deleteContentForward -> \"v\"" },
        .{ input, "'insertLineBreak'", "true  -> \"vw\"" },
        .{ input, "'insertParagraph'", "true  -> \"vw\"" },
        .{ area, "'insertText', false, 'z'", "true input insertText \"z\" -> \"vzw\"" },
        .{ area, "'insertHTML', false, '<b>z</b>'", "true input -> \"vzw\"" },
        .{ area, "'delete'", "true input deleteContentBackward -> \"w\"" },
        .{ area, "'forwardDelete'", "true input deleteContentForward -> \"v\"" },
        .{ area, "'insertLineBreak'", "true input insertLineBreak -> \"v\\nw\"" },
        .{ area, "'insertParagraph'", "true input insertParagraph -> \"v\\nw\"" },
        // One that the user may not change is no page's to change this way.
        .{ "<textarea id=f readonly>vw</textarea>", "'insertLineBreak'", "false  -> \"vw\"" },
    }) |case| {
        errdefer std.debug.print("{s}, {s}\n", .{ case[0], case[1] });
        try tab.run(try tab.format("make('{s}')", .{case[0]}));
        try tab.expect(case[2], try tab.format("document.execCommand({s}) + ' ' + at()", .{case[1]}));
    }
}
