//! Single things of the browser's own rules and of how a value is written, which Chrome, Firefox and Safari have alike.
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

fn expect(page: helpers.Page, want: []const u8, source: []const u8) !void {
    const said = try page.evaluate(source);
    defer testing.allocator.free(said);
    errdefer std.debug.print("{s}\n", .{source});
    try testing.expectEqualStrings(want, said);
}

fn forms() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run("const f = document.createElement('iframe'); document.body.append(f); globalThis.win = f.contentWindow;");
    // A form in a table is not shown in an HTML document, whatever a page says, and is a block in an XML one.
    const count = "const shown = [...win.document.querySelectorAll('form')].map((one) => win.getComputedStyle(one).display).join()";
    try page.run("f.srcdoc = '<style>form { display: block !important }</style><table id=t><form></form><tr id=r></tr></table>'; f.onload = () => { win.r.append(win.document.createElement('form')); };");
    try page.settle();
    try expect(page, "none,none", "(() => { " ++ count ++ "; return shown; })()");
    try page.run("f.removeAttribute('srcdoc'); f.src = 'data:application/xhtml+xml,' + encodeURIComponent('<html xmlns=\"http://www.w3.org/1999/xhtml\"><body onload=\"parent.postMessage([...document.querySelectorAll(`form`)].map((one) => getComputedStyle(one).display).join(), `*`)\"><table><form></form><tbody><form></form><tr><form></form></tr></tbody></table></body></html>'); onmessage = (e) => { globalThis.said = e.data; };");
    try page.settle();
    try expect(page, "block,block,block", "said");
}

test "a form in a table is hidden in an HTML document alone" {
    try helpers.onFreshThread(forms);
}

fn gradients() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run("globalThis.written = (value) => { document.body.style.backgroundImage = ''; document.body.style.backgroundImage = value; return document.body.style.backgroundImage; };");
    for ([_][2][]const u8{
        .{ "radial-gradient(ellipse farthest-corner at center, blue, green)", "radial-gradient(blue, green)" },
        .{ "radial-gradient(circle at center center, blue, green)", "radial-gradient(circle, blue, green)" },
        .{ "conic-gradient(at center, blue, green)", "conic-gradient(blue, green)" },
        .{ "conic-gradient(from 10deg at center top, blue, green)", "conic-gradient(from 10deg at center top, blue, green)" },
    }) |case| {
        const source = try std.fmt.allocPrint(testing.allocator, "written('{s}')", .{case[0]});
        defer testing.allocator.free(source);
        try expect(page, case[1], source);
    }
}

test "a gradient in the middle is written without its place" {
    try helpers.onFreshThread(gradients);
}
