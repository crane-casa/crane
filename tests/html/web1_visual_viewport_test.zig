//! `resize` of a VisualViewport whose Window nobody listens to: in a frame that changes its size, and in a window that a script opened and resizes before it was drawn.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn expect(page: helpers.Page, want: []const u8, source: []const u8) !void {
    const said = try page.evaluate(source);
    defer testing.allocator.free(said);
    errdefer std.debug.print("{s}\n", .{source});
    try testing.expectEqualStrings(want, said);
}

fn frames() !void {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run("document.body.innerHTML = '<div><iframe id=f style=\"width: 300px; height: 200px\"></iframe></div>'; globalThis.said = []; globalThis.view = f.contentWindow.visualViewport; globalThis.hear = () => said.push(`${view.width} ${view.height}`);");
    try page.settle();
    try page.run("view.addEventListener('resize', hear);");
    try page.settle();
    try expect(page, "", "said.splice(0).join()");
    try page.run("f.style.width = '200px';");
    try page.settle();
    try expect(page, "200 200", "said.splice(0).join()");
    // By a handler too, and after the window's own.
    try page.run("view.removeEventListener('resize', hear); view.onresize = () => said.push('view'); f.contentWindow.onresize = () => said.push('window'); f.style.height = '100px';");
    try page.settle();
    try expect(page, "window,view", "said.splice(0).join()");
    // Nobody listens any more.
    try page.run("view.onresize = null; f.contentWindow.onresize = null; f.style.height = '50px';");
    try page.settle();
    try expect(page, "", "said.splice(0).join()");
}

test "the visual viewport of a frame hears of its size, though nobody listens to the window" {
    try helpers.onFreshThread(frames);
}

fn popups() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run("globalThis.said = []; globalThis.opened = open('about:blank', 'one', 'width=300,height=300'); opened.onresize = () => said.push(`window ${opened.innerWidth}`); opened.visualViewport.onresize = () => said.push('view'); opened.resizeTo(500, 600);");
    try page.settle();
    try expect(page, "window 500,view", "said.splice(0).join()");
}

test "a window that a script opens and resizes at once hears of it" {
    try helpers.onFreshThread(popups);
}
