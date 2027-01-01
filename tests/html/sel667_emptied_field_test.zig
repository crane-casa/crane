//! A field that its user has written in and emptied again is :user-invalid where it is required, and :user-valid where it is not, once he leaves it (GitHub #1726): that is the moment at
//! which a page can say that it is needed. Crane said nothing, for the value is what it was. `change` is fired for another value alone, as before.
//!
//! The rows are Chrome 160's, Firefox 162's and WebKit 27.2's.
const std = @import("std");
const testing = std.testing;
const html = @import("html");
const runtime = @import("runtime");
const helpers = @import("edges_node_holders_helpers.zig");

const user_input = html.user_input;

fn press(page: helpers.Page, key: user_input.Key) !void {
    const context = page.browser.current_context orelse return error.NoPage;
    const document = context.document_instance orelse return error.NoDocument;
    var keyboard: user_input.Keyboard = .{};
    user_input.keyDown(&keyboard, document, key, .{});
    user_input.keyUp(&keyboard, document, key, .{});
}

/// `keys`: each letter is typed, and `<` deletes the one before.
fn row(markup: []const u8, keys: []const u8, then: []const u8, want: []const u8) !void {
    errdefer std.debug.print("{s} {s} {s}\n", .{ markup, keys, then });
    const page = try helpers.Page.open();
    defer page.close();
    const begin = try std.fmt.allocPrint(testing.allocator, "document.body.innerHTML = '{s}<button id=b>b</button>'; globalThis.i = document.body.firstChild; globalThis.changes = 0; i.onchange = () => changes++; i.focus();", .{markup});
    defer testing.allocator.free(begin);
    try page.run(begin);
    for (keys) |*key| if (key.* == '<')
        try press(page, .{ .key = "Backspace", .code = "Backspace", .key_code = 8 })
    else
        try press(page, .{ .key = key[0..1], .text = key[0..1] });
    try page.run(then);
    try page.run("b.focus()");
    const said = try page.evaluate("[i.matches(':user-invalid') ? 'invalid' : '', i.matches(':user-valid') ? 'valid' : '', changes].join(' ')");
    defer testing.allocator.free(said);
    try testing.expectEqualStrings(want, said);
}

fn rows() !void {
    try row("<input required>", "ab<<", "", "invalid  0");
    try row("<input>", "ab<<", "", " valid 0");
    try row("<input>", "ab", "i.value = ''", " valid 0");
    try row("<textarea required></textarea>", "ab<<", "", "invalid  0");
    try row("<input required value=a>", "b<", "", " valid 0");
    try row("<input required>", "", "", "  0");
    try row("<input required>", "", "i.value = 'a'; i.value = ''", "  0");
    try row("<input required>", "ab", "", " valid 1");
}

test "a field that was written in and emptied again is valid or not for its user once he leaves it, without a change event" {
    try helpers.onFreshThread(rows);
}
