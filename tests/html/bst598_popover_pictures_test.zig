//! A popover opens with no change of the tree or of an attribute, and what it shows may use pictures and web fonts that nothing used before
//! (GitHub #1718): they are looked for at the next frame. Chrome 160, Firefox 162 and Safari 27.3 ask for each as the popover opens.
const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const helpers = @import("edges_node_holders_helpers.zig");

const Case = struct { what: []const u8, markup: []const u8, open: []const u8 = "document.querySelector('div').showPopover();" };

/// Each on a page of its own: a look for one finds what the others wait for.
const fonts = [_]Case{
    .{ .what = "a text in it", .markup = "<div popover><p style=\"font-family: Own\">x</p></div>" },
    .{ .what = "and a button opens it", .markup = "<button popovertarget=p>b</button><div popover id=p><p style=\"font-family: Own\">x</p></div>", .open = "document.querySelector('button').click();" },
    .{ .what = "a rule for :popover-open", .markup = "<style>:popover-open { font-family: Own }</style><div popover>x</div>" },
    .{ .what = "a dialog that is modal", .markup = "<style>:modal { font-family: Own }</style><dialog open>x</dialog>", .open = "const d = document.querySelector('dialog'); d.close(); d.showModal();" },
};

fn theFonts() !void {
    for (fonts) |case| {
        const page = try helpers.Page.open();
        defer page.close();
        // No font: it fails once it was asked for.
        try page.run("document.head.innerHTML = '<style>@font-face { font-family: Own; src: url(data:font/ttf,x) }</style>'; globalThis.own = () => [...document.fonts][0].status;");
        const markup = try std.mem.concat(testing.allocator, u8, &.{ "document.body.innerHTML = `", case.markup, "`;" });
        defer testing.allocator.free(markup);
        try page.run(markup);
        try page.settle();
        for ([_][]const u8{ "unloaded", "error" }, [_][]const u8{ "", case.open }) |status, change| {
            try page.run(change);
            try page.settle();
            const now = try page.evaluate("own()");
            defer testing.allocator.free(now);
            testing.expectEqualStrings(status, now) catch |err| {
                std.debug.print("{s}\n", .{case.what});
                return err;
            };
        }
    }
}

test "a web font that only something in a popover uses is asked for when the popover opens" {
    try helpers.onFreshThread(theFonts);
}

/// The styles that were read to look for pictures and fonts.
fn readsOf(page: helpers.Page) !usize {
    return dom.style.engine.resource_loading.selectionReadsForTest(page.browser.current_context.?.document_instance orelse return error.NoDocument) orelse 0;
}

fn aPicture() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run("document.body.innerHTML = '<div popover><p style=\"background: url(data:image/gif;base64,R0lGODlhAQABAAAAACw=)\">x</p></div>';");
    try page.settle();
    const before = try readsOf(page);
    try page.run("document.querySelector('div').showPopover();");
    try page.settle();
    try testing.expect(try readsOf(page) > before);
}

test "and so is a picture" {
    try helpers.onFreshThread(aPicture);
}
