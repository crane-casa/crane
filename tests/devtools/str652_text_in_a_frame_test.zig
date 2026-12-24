//! Text that a client sends goes into the field that has the focus, in whatever
//! frame it is (GitHub #988). Input.insertText looked at the page's own document
//! alone, answered with success and wrote nothing: Playwright's fill() sends it, so
//! a form in a frame stayed empty. Keys have gone there all along. Chrome
//! 160.0.8195.19 writes `abcd` for the keys a and b and insertText's cd
//! (wpt-results/lanes/str652/click-evidence/probe8.txt).

const std = @import("std");
const testing = std.testing;
const events = @import("page_events.zig");

/// Says into the page around it what its fields hear.
const hears = "<script>for (const type of ['beforeinput', 'input']) addEventListener(type, e => (top.heard ||= []).push(name + ' ' + type + ' ' + e.target.id + ' ' + e.inputType + ' ' + e.data))</script>";

const pages = [_]events.Page{
    .{ "/tab", events.markup("tab", "<input id=own>" ++ hears ++ "<iframe name=outer src=/outer></iframe>"), "" },
    .{ "/outer", "<!doctype html>" ++ hears ++ "<input id=field><iframe name=inner src=/inner></iframe>", "" },
    .{ "/inner", "<!doctype html>" ++ hears ++ "<textarea id=area></textarea><div id=host contenteditable></div>", "" },
};

test "Input.insertText writes into the field that has the focus, in a frame and in a frame in that, with its events there" {
    var f: events.Fixture = .{};
    try f.start(.{}, &pages);
    defer f.stop();
    try f.enable();
    try f.navigate("/tab");
    const outer = "frames[0]";
    const inner = "frames[0].frames[0]";
    for ([_]struct { []const u8, []const u8, []const u8, []const u8 }{
        .{ "window", "own", "value", "" },
        .{ outer, "field", "value", "outer" },
        .{ inner, "area", "value", "inner" },
        .{ inner, "host", "textContent", "inner" },
        .{ "window", "own", "value", "" },
    }) |case| {
        const window, const id, const has, const name = case;
        errdefer std.debug.print("{s} {s}\n", .{ window, id });
        const arena = f.arena_state.allocator();
        _ = try f.evaluate(try std.fmt.allocPrint(arena, "heard = [], (e => {{ e.{s} = ''; e.focus() }})({s}.document.getElementById('{s}')), ''", .{ has, window, id }));
        _ = try f.call("Input.insertText", "{\"text\":\"cd\"}");
        _ = try f.call("Input.dispatchKeyEvent", "{\"type\":\"char\",\"text\":\"e\"}");
        try testing.expectEqualStrings("cde", try f.evaluate(try std.fmt.allocPrint(arena, "{s}.document.getElementById('{s}').{s}", .{ window, id, has })));
        try testing.expectEqualStrings(
            try std.fmt.allocPrint(arena, "{s} beforeinput {s} insertText cd,{s} input {s} insertText cd,{s} beforeinput {s} insertText e,{s} input {s} insertText e", .{ name, id, name, id, name, id, name, id }),
            try f.evaluate("String(heard)"),
        );
    }
    // Nothing has the focus: the text goes nowhere.
    _ = try f.evaluate("heard = [], document.activeElement.blur(), ''");
    _ = try f.call("Input.insertText", "{\"text\":\"cd\"}");
    try testing.expectEqualStrings("cde 0", try f.evaluate("own.value + ' ' + heard.length"));
}
