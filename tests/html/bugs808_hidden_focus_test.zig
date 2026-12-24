//! An element whose computed `visibility` is not `visible` does not take the focus, and loses it with the next rendering update. HTML 6.6.2
//! names no such condition; Chrome 159, Firefox 161 and Safari 27.3 all have it, and a page closes its menus, dialogs and side bars so,
//! for `visibility` can be part of a transition.
const std = @import("std");
const testing = std.testing;
const html = @import("html");
const helpers = @import("edges_node_holders_helpers.zig");

const user_input = html.user_input;

const script =
    \\globalThis.$ = id => document.getElementById(id);
    \\globalThis.active = () => document.activeElement.id || document.activeElement.localName;
    \\globalThis.focused = markup => { document.body.innerHTML = markup; $('t').focus(); const at = active(); document.activeElement.blur(); return at; };
;

fn expect(page: helpers.Page, source: []const u8, expected: []const u8) !void {
    const got = try page.evaluate(source);
    defer testing.allocator.free(got);
    if (!std.mem.eql(u8, expected, got)) std.debug.print("{s}\n  expected {s}\n  got      {s}\n", .{ source, expected, got });
    try testing.expectEqualStrings(expected, got);
}

fn focus() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(script);
    try expect(page, "['visibility:hidden', 'visibility:collapse', 'opacity:0', 'width:0;height:0;overflow:hidden;padding:0;border:0', 'clip-path:inset(50%)', 'transform:scale(0)', 'pointer-events:none'].map(style => focused(`<button id=t style='${style}'>x</button>`)).join()", "body,body,t,t,t,t,t");
    try expect(page, "['<p id=t tabindex=0 style=\"visibility:hidden\">x</p>', '<div style=\"visibility:hidden\"><input id=t></div>', '<div style=\"visibility:hidden\"><input id=t style=\"visibility:visible\"></div>', '<div style=\"width:0;height:0;overflow:hidden\"><input id=t></div>'].map(focused).join()", "body,body,t,t");
    // The first element of a dialog that can have it is a visible one.
    try expect(page, "document.body.innerHTML = '<dialog id=d><button id=a style=\"visibility:hidden\">a</button><button id=b>b</button></dialog>'; $('d').showModal(); const at = active(); $('d').close(); at", "b");
}

test "an element that is not visible does not take the focus" {
    try helpers.onFreshThread(focus);
}

fn keyboard() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(script);
    try page.run("document.body.innerHTML = '<nav style=\"visibility:hidden\"><a href=\"#1\" id=a>a</a><button id=b>b</button></nav><button id=c>c</button><nav id=n><button id=d>d</button></nav><button id=e>e</button>'");
    const document = (page.browser.current_context orelse return error.NoPage).document_instance orelse return error.NoDocument;
    var keys: user_input.Keyboard = .{};
    const order = [_][]const u8{ "c", "d", "e" };
    for (order) |id| {
        user_input.keyDown(&keys, document, .{ .key = "Tab" }, .{});
        user_input.keyUp(&keys, document, .{ .key = "Tab" }, .{});
        try expect(page, "active()", id);
    }
    // Hidden while it has the focus: the next frame takes it away, and Tab goes on from there.
    try page.run("$('d').focus(); globalThis.seen = []; $('d').onblur = () => seen.push('blur'); $('n').style.visibility = 'hidden';");
    try expect(page, "[active(), seen].join()", "d,");
    try page.settle();
    try expect(page, "[active(), seen].join()", "body,blur");
    user_input.keyDown(&keys, document, .{ .key = "Tab" }, .{});
    user_input.keyUp(&keys, document, .{ .key = "Tab" }, .{});
    try expect(page, "active()", "e");
}

test "the Tab key passes over what is not visible, and an element that is hidden loses the focus" {
    try helpers.onFreshThread(keyboard);
}
