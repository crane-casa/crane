//! The middle button puts the caret where it is pressed, in an editor, in a field and in the text of a page, and Shift with it selects up to there; Shift and a
//! press of a link in an editor put the caret into the link; and a link that is a part of an editor does not get the focus. (upstream: selection/contenteditable/
//! modifying-selection-with-non-primary-mouse-button.tentative.html, modifying-selection-with-primary-mouse-button.tentative.html)

const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const harness = @import("cdpd1_harness.zig");
const Harness = harness.Harness;

/// No double quotes: the harness puts the URL into its JSON as it is. And no number sign, which would start the URL's fragment.
const page = "data:text/html,<!doctype html><style>body{margin:0;font:20px/40px monospace} p,div,input{position:absolute;left:0;margin:0;width:300px;height:40px;padding:0;border:0;font:inherit} a,i{font-style:normal}</style>" ++
    "<body><div id=editor contenteditable style='top:0;height:80px'><i id=one>first</i><br><i id=two>second</i></div>" ++
    "<div id=other contenteditable style='top:100px;height:80px'><i id=before>before</i><br><a id=link href='?there'>a link</a></div>" ++
    "<p id=plain style='top:200px'>plain</p><input id=field style='top:300px' value='some words in a field'>" ++
    "<script>var is = (n) => n ? (n.id || is(n.parentNode)) : 'none';" ++
    "var says = () => { const s = getSelection(); return [is(document.activeElement), is(s.anchorNode), is(s.focusNode), s.isCollapsed].join(); };" ++
    "var start = (e) => { editor.focus(); getSelection().collapse(e.firstChild, 1); };</script>";

const Fixture = struct {
    h: Harness = undefined,

    fn expect(self: *Fixture, expected: []const u8, source: []const u8) !void {
        const h = &self.h;
        const got = try h.host.evaluate(h.allocator, h.tab, source, .{}, give_up.hostCall(give_up.default_ms));
        defer got.deinit(h.allocator);
        const value = try std.fmt.allocPrint(h.arena(), "{{\"type\":\"string\",\"value\":\"{s}\"}}", .{expected});
        testing.expectEqualStrings(value, got.json) catch |err| {
            std.debug.print("{s}\n", .{source});
            return err;
        };
    }

    /// `says()` after a press and a release of `button` at `x`, `y`, from a caret in the element with the id `from`.
    fn press(self: *Fixture, button: []const u8, shift: bool, from: []const u8, x: u32, y: u32, expected: []const u8) !void {
        const h = &self.h;
        errdefer std.debug.print("{s}, shift {}, at {d}, {d}\n", .{ button, shift, x, y });
        try self.expect("undefined", try std.fmt.allocPrint(h.arena(), "String(start({s}))", .{from}));
        for ([_][]const u8{ "mousePressed", "mouseReleased" }) |event| {
            _ = try h.call("Input.dispatchMouseEvent", try std.fmt.allocPrint(h.arena(), "{{\"type\":\"{s}\",\"x\":{d},\"y\":{d},\"button\":\"{s}\",\"clickCount\":1,\"modifiers\":{d}}}", .{ event, x, y, button, @as(u8, if (shift) 8 else 0) }));
        }
        try self.expect(expected, "says()");
    }
};

test "the middle button puts the caret where it is pressed, and Shift with it selects" {
    var fixture: Fixture = .{};
    try fixture.h.init(testing.allocator);
    defer fixture.h.deinit();
    try fixture.h.load(page);
    try fixture.press("middle", false, "one", 30, 60, "editor,two,two,true");
    try fixture.press("middle", true, "one", 30, 60, "editor,one,two,false");
    try fixture.press("middle", false, "one", 30, 220, "none,plain,plain,true");
    try fixture.expect("undefined", "String(field.setSelectionRange(0, 0))");
    try fixture.press("middle", false, "one", 60, 320, "field,none,none,true");
    try fixture.expect("true", "String(field.selectionStart > 0 && field.selectionStart == field.selectionEnd)");
}

test "Shift and a press of a link in an editor do not select, and the link does not take the focus" {
    var fixture: Fixture = .{};
    try fixture.h.init(testing.allocator);
    defer fixture.h.deinit();
    try fixture.h.load(page);
    for ([_][]const u8{ "left", "middle" }) |button| {
        try fixture.press(button, true, "before", 30, 160, "other,link,link,true");
        try fixture.press(button, false, "before", 30, 160, "other,link,link,true");
    }
    try fixture.expect("other", "document.activeElement.blur(), link.focus(), other.focus(), is(document.activeElement)");
    try fixture.expect("none", "document.activeElement.blur(), link.focus(), is(document.activeElement)");
}
