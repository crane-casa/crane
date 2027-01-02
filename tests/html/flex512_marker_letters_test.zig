//! A rule that gives the marker of one list item letters of its own is a fact of the whole page for the style engine, which names the markers of the other items to the layout from then on. They
//! have the letters of their items as before: nothing in the page is another one for it, and a layout of the changed part is that of the whole page, which a checking build holds it against
//! (GitHub #2644).
const std = @import("std");
const testing = std.testing;
const html = @import("html");
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

const area: platform.Rect = .{ .width = 400, .height = 200 };

fn letters() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.body.innerHTML = '<style>li::marker { color: rgb(1, 2, 3) }</style><ul><li>one<li>two<li style="list-style: none">three</ul>';
        \\const all = [...document.querySelectorAll('li')], sheet = document.styleSheets[0], heights = () => String(all.map((e) => e.getBoundingClientRect().height));
        \\const before = heights(), one = all[0].getBoundingClientRect().height;
        \\sheet.insertRule('.other::marker { font-size: 60px }', 1);
        \\all[0].firstChild.data = 'another';
        \\if (heights() !== before) throw new Error('a rule for no item: ' + heights() + ' and not ' + before);
        \\// For this one.
        \\all[0].className = 'other';
        \\const taller = heights();
        \\if (!(all[0].getBoundingClientRect().height > one + 20) || all[1].getBoundingClientRect().height !== one) throw new Error('a rule for the first: ' + taller);
        \\all[1].firstChild.data = 'more';
        \\if (heights() !== taller) throw new Error('beside it: ' + heights() + ' and not ' + taller);
        \\sheet.deleteRule(1);
        \\all[1].firstChild.data = 'less';
        \\if (heights() !== before) throw new Error('without the rule: ' + heights() + ' and not ' + before);
    );
}

test "a rule for the marker of one list item moves no other item, and a layout of a part knows it" {
    try helpers.onFreshThread(letters);
}

fn pixelsOf(page: helpers.Page) ![]const u8 {
    var picture = try html.page_picture.of(page.browser.current_context.?.document_instance.?, area, testing.allocator) orelse return error.NoPicture;
    defer picture.deinit();
    return html.page_picture.pixels(&picture, area, 1, .white, testing.allocator);
}

fn pictures() !void {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run("document.head.innerHTML = '<style>li::marker { color: rgb(200, 0, 0) } .picture { list-style-image: linear-gradient(red, blue) }</style>'; document.body.innerHTML = '<ul><li>one<li>two<li class=picture>three</ul>'; globalThis.first = document.querySelector('li').firstChild;");
    const before = try pixelsOf(page);
    defer testing.allocator.free(before);
    try page.run("document.styleSheets[0].insertRule('.other::marker { font-size: 60px }', 1); first.data = 'another';");
    const part = try pixelsOf(page);
    defer testing.allocator.free(part);
    try testing.expect(!std.mem.eql(u8, before, part));
    try page.run("document.documentElement.style.display = 'none'; document.documentElement.clientHeight; document.documentElement.style.display = '';");
    const whole = try pixelsOf(page);
    defer testing.allocator.free(whole);
    try testing.expectEqualSlices(u8, whole, part);
    // The markers are in it: without them it is another one.
    try page.run("document.querySelector('ul').style.listStyle = 'none'; document.querySelector('.picture').style.listStyleImage = 'none';");
    const without = try pixelsOf(page);
    defer testing.allocator.free(without);
    try testing.expect(!std.mem.eql(u8, whole, without));
}

test "the markers of a list are in its picture as before once a rule gave another item's marker letters" {
    try helpers.onFreshThread(pictures);
}
