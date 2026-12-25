//! What a drawing does not show cannot have the focus (GitHub #1198): the content of a `defs`, a `clipPath` or a `symbol`, a gradient, a title, what a
//! `switch` did not choose or what a condition excludes had it, and the Tab key stopped at each.
const std = @import("std");
const testing = std.testing;
const html = @import("html");
const helpers = @import("edges_node_holders_helpers.zig");

const user_input = html.user_input;

fn expect(page: helpers.Page, source: []const u8, expected: []const u8) !void {
    const got = try page.evaluate(source);
    defer testing.allocator.free(got);
    if (!std.mem.eql(u8, expected, got)) std.debug.print("{s}\n  expected {s}\n  got      {s}\n", .{ source, expected, got });
    try testing.expectEqualStrings(expected, got);
}

fn focus() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(@embedFile("parse2_svg_focus_cases.js"));
    try expect(page, "wrong()", "");
}

test "parse2_svg_focus: an element of a drawing has the focus where it is drawn, and nowhere else (GitHub #1198)" {
    try helpers.onFreshThread(focus);
}

const script =
    \\globalThis.active = () => document.activeElement.id || document.activeElement.localName;
    \\globalThis.make = (markup) => { document.body.innerHTML = '<svg width=300 height=200>' + markup + '</svg><button id=last>1</button>'; };
    \\globalThis.take = (id) => { const element = document.getElementById(id); element.focus(); globalThis.seen = []; element.onblur = () => seen.push('blur'); };
;

fn press(page: helpers.Page) !void {
    const document = (page.browser.current_context orelse return error.NoPage).document_instance orelse return error.NoDocument;
    var keys: user_input.Keyboard = .{};
    user_input.keyDown(&keys, document, .{ .key = "Tab" }, .{});
    user_input.keyUp(&keys, document, .{ .key = "Tab" }, .{});
}

fn keyboard() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(script);
    try page.run(
        \\make(`<text tabindex=0 id=a>1</text><defs><text tabindex=0 id=b>2</text><a href="#1" id=c><rect width=9 height=9 /></a></defs><symbol id=d tabindex=0><rect id=e tabindex=0 width=9 height=9 /></symbol>
        \\<defs><foreignObject width=9 height=9><input id=f></foreignObject></defs><foreignObject width=9 height=9><input id=g></foreignObject><rect id=h tabindex=0 requiredExtensions=x width=9 height=9 />`);
    );
    for ([_][]const u8{ "a", "g", "last" }) |id| {
        try press(page);
        try expect(page, "active()", id);
    }
}

test "parse2_svg_focus: the Tab key passes over what is not drawn" {
    try helpers.onFreshThread(keyboard);
}

/// An element that has the focus and is drawn no more loses it with the next rendering update (HTML 8.1.7.3, step 17), as in both browsers, which tell
/// it so in Chrome alone. The last row is not theirs: neither looks which child a `switch` chooses when it has another one.
fn taken() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(script);
    const group = "<defs></defs><g id=group><rect id=r tabindex=0 width=9 height=9 /></g>";
    const rows = [_]struct { []const u8, []const u8, []const u8 }{
        .{ group, "r.setAttribute('systemLanguage', 'x-xl')", "body" },
        .{ group, "group.setAttribute('requiredExtensions', 'x')", "body" },
        .{ group, "group.setAttribute('id', 'x')", "r" },
        .{ "<foreignObject id=group width=9 height=9><input id=r></foreignObject>", "group.setAttribute('requiredExtensions', 'x')", "body" },
        .{ "<switch id=group><rect id=r tabindex=0 width=9 height=9 /></switch>", "group.prepend(document.createElementNS('http://www.w3.org/2000/svg', 'g'))", "body" },
    };
    for (rows) |row| {
        var buffer: [512]u8 = undefined;
        try page.run(try std.fmt.bufPrint(&buffer, "make(`{s}`)", .{row[0]}));
        try page.settle();
        try page.run("take('r')");
        try page.settle();
        try expect(page, "[active(), seen].join()", "r,");
        try page.run(row[1]);
        try expect(page, "[active(), seen].join()", "r,");
        try page.settle();
        try expect(page, "[active(), seen].join()", if (std.mem.eql(u8, row[2], "r")) "r," else "body,blur");
        // And the keyboard goes on from there.
        try press(page);
        try expect(page, "active()", "last");
    }
    // One that is put where nothing is drawn was taken out first.
    try page.run("make('" ++ group ++ "')");
    try page.run("take('r'); document.querySelector('defs').append(r)");
    try expect(page, "[active(), seen].join()", "body,");
    try page.run("r.focus()");
    try expect(page, "active()", "body");
}

test "parse2_svg_focus: what is drawn no more loses the focus" {
    try helpers.onFreshThread(taken);
}
