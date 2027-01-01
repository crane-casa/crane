//! Two things that a key does for the focus it finds: Space clicks the button that it was pressed on, not one that has got the focus since (upstream:
//! uievents/order-of-events/focus-events/focus-management-expectations.html), and an access key reaches into shadow trees
//! (shadow-dom/accesskey.tentative.html).
const std = @import("std");
const html = @import("html");
const runtime = @import("runtime");
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

const user_input = html.user_input;

fn press(page: helpers.Page, key: user_input.Key, modifiers: user_input.Modifiers) !void {
    const context = page.browser.current_context orelse return error.NoPage;
    const document = context.document_instance orelse return error.NoDocument;
    var keyboard: user_input.Keyboard = .{};
    user_input.keyDown(&keyboard, document, key, modifiers);
    user_input.keyUp(&keyboard, document, key, modifiers);
}

fn expect(page: helpers.Page, expected: []const u8, expression: []const u8) !void {
    const said = try page.evaluate(expression);
    defer std.testing.allocator.free(said);
    try std.testing.expectEqualStrings(expected, said);
}

const space: user_input.Key = .{ .key = " ", .code = "Space", .key_code = 32, .text = " " };
const enter: user_input.Key = .{ .key = "Enter", .code = "Enter", .key_code = 13, .text = "\r" };

fn focusMoves() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.body.innerHTML = '<button id=a></button><button id=b></button><input id=c type=checkbox>';
        \\globalThis.heard = [];
        \\onclick = (e) => heard.push(e.target.id);
        \\globalThis.next = b;
        \\a.onkeydown = () => next.focus();
        \\a.focus();
    );
    try press(page, space, .{});
    try expect(page, "b ", "document.activeElement.id + ' ' + heard");
    // The button that it is pressed on with the focus is clicked.
    try press(page, space, .{});
    try expect(page, "b", "heard.join()");
    try page.run("heard.length = 0; next = c; a.focus()");
    try press(page, space, .{});
    try expect(page, "c,,false", "[document.activeElement.id, heard, c.checked].join()");
    // Enter clicks at its keypress, which the newly focused element gets.
    try page.run("next = b; a.focus()");
    try press(page, enter, .{});
    try expect(page, "b", "heard.join()");
}

test "Space clicks the button that it was pressed on, and not one that its keydown has focused" {
    try helpers.onFreshThread(focusMoves);
}

fn accessKeys() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.body.innerHTML = '<div id=shown></div><div id=shut></div><button id=last accesskey=g></button>';
        \\globalThis.heard = [];
        \\const fill = (host, mode, markup) => { const root = host.attachShadow({ mode }); root.innerHTML = markup; for (const one of root.querySelectorAll('button')) one.onclick = () => heard.push(one.id); return root; };
        \\const outer = fill(shown, 'open', '<p></p><div id=inner></div><button id=second accesskey=k></button>');
        \\fill(outer.getElementById('inner'), 'open', '<button id=first accesskey=g></button>');
        \\fill(shut, 'closed', '<button id=hidden accesskey=h></button>');
        \\last.onclick = () => heard.push('last');
    );
    const mac = std.mem.startsWith(u8, platform.identity.navigator_platform.slice(), "Mac");
    const combination: user_input.Modifiers = if (mac) .{ .ctrl = true, .alt = true } else .{ .alt = true };
    for ([_][]const u8{ "g", "k", "h" }) |name| try press(page, .{ .key = name, .text = name }, combination);
    try expect(page, "first,second,hidden", "heard.join()");
}

test "an access key finds the first element that has it, those in shadow trees too" {
    try helpers.onFreshThread(accessKeys);
}
