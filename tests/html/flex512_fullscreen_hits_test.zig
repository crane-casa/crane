//! What is in a fullscreen document element is found where it is seen, by a script, by a pointer and by a driver's click, and is painted once (Fullscreen 5.2, CSSOM View 5; GitHub #2561).
const std = @import("std");
const testing = std.testing;
const html = @import("html");
const platform = @import("platform");
const runtime = @import("runtime");
const helpers = @import("edges_node_holders_helpers.zig");

const State = struct { name: []const u8, script: []const u8, ids: [2][]const u8, wanted: []const u8 };

const begin =
    \\document.head.innerHTML = '<style>body { margin: 0 } button { display: block; width: 100px; height: 30px } dialog { margin: 0; border: 0; padding: 0; width: 50px; height: 50px }</style><style id=more></style>';
    \\document.body.innerHTML = '<div id=box style="height: 300px"><button id=in></button></div><dialog id=over></dialog><div style="height: 3000px"></div><button id=last></button>';
    \\globalThis.at = (...ids) => ids.map((id) => { const it = document.getElementById(id); it.scrollIntoView(); const r = it.getBoundingClientRect(); const all = document.elementsFromPoint(r.right - 5, r.y + r.height / 2); return all.map((one) => one.id || one.localName).join(); }).join(' | ');
;

fn finds() !void {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(begin);
    try page.settle();
    const document = page.browser.current_context.?.document_instance.?;
    const all = "in,box,body,html | last,body,html";
    for ([_]State{
        .{ .name = "nothing is fullscreen", .script = "", .ids = .{ "in", "last" }, .wanted = all },
        .{ .name = "the document element is", .script = "root.requestFullscreen()", .ids = .{ "in", "last" }, .wanted = all },
        .{ .name = "a dialog is over it", .script = "over.showModal()", .ids = .{ "over", "over" }, .wanted = "over,html | over,html" },
        .{ .name = "the dialog is closed", .script = "over.close()", .ids = .{ "in", "last" }, .wanted = all },
        .{ .name = "it is left", .script = "document.exitFullscreen()", .ids = .{ "in", "last" }, .wanted = all },
        // (Its backdrop, which is its own, lies over the rest of the page.)
        .{ .name = "another element is", .script = "box.requestFullscreen()", .ids = .{ "in", "box" }, .wanted = "in,box,div,body,html | box,div,body,html" },
        .{ .name = "that is left", .script = "document.exitFullscreen()", .ids = .{ "in", "last" }, .wanted = all },
    }) |state| {
        errdefer std.debug.print("where {s}\n", .{state.name});
        html.user_activation.notifyActivation(document);
        try page.run("globalThis.root = document.documentElement;");
        try page.run(state.script);
        try page.settle();
        const ask = try std.fmt.allocPrint(testing.allocator, "at('{s}', '{s}')", .{ state.ids[0], state.ids[1] });
        defer testing.allocator.free(ask);
        const said = try page.evaluate(ask);
        defer testing.allocator.free(said);
        try testing.expectEqualStrings(state.wanted, said);
    }
}

test "what is in a fullscreen document element is found where it is seen (GitHub #2561)" {
    try helpers.onFreshThread(finds);
}

fn seen(document: *runtime.Instance) !u64 {
    var picture = try html.page_picture.of(document, .{ .width = 400, .height = 300 }, testing.allocator) orelse return error.NoPicture;
    defer picture.deinit();
    var hasher: std.hash.Wyhash = .init(0);
    picture.fingerprint(&hasher);
    return hasher.final();
}

fn paints() !void {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(begin);
    const document = page.browser.current_context.?.document_instance.?;
    // Half transparent, so that what is painted twice is seen; and a backdrop, of which a document element has none. One that is positioned is in its place as any other.
    for ([_][]const u8{ "", "html { position: absolute }", "html { position: fixed; width: 200px }" }) |style| {
        const source = try std.fmt.allocPrint(testing.allocator, "more.textContent = 'button {{ background: rgb(0 200 0 / .5) }} ::backdrop {{ background: red }} {s}';", .{style});
        defer testing.allocator.free(source);
        try page.run(source);
        try page.settle();
        const before = try seen(document);
        html.user_activation.notifyActivation(document);
        try page.run("document.documentElement.requestFullscreen()");
        try page.settle();
        const is_full = try page.evaluate("String(document.fullscreenElement === document.documentElement)");
        defer testing.allocator.free(is_full);
        try testing.expectEqualStrings("true", is_full);
        errdefer std.debug.print("with {s}\n", .{style});
        try testing.expectEqual(before, try seen(document));
        try page.run("document.exitFullscreen()");
        try page.settle();
        try testing.expectEqual(before, try seen(document));
    }
}

test "a fullscreen document element is painted as it is without that, and once (GitHub #2561)" {
    try helpers.onFreshThread(paints);
}
