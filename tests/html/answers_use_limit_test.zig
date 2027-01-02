//! How much the use elements of a document may make together (src/dom/svg_use_shadow.zig `most_instances`): up to it all is shown, what would go beyond is not, and what goes makes room.
const std = @import("std");
const dom = @import("dom");
const runtime = @import("runtime");
const helpers = @import("edges_node_holders_helpers.zig");
const testing = std.testing;
const developer_console = dom.developer_console;

/// How often the console said that not all is shown.
const Heard = struct {
    times: usize = 0,

    fn report(context: *anyopaque, message: *const developer_console.Message) void {
        const self: *Heard = @ptrCast(@alignCast(context));
        self.times += @intFromBool(message.level == .warn and std.mem.indexOf(u8, message.text, "<use>") != null);
    }
};

fn limited() !void {
    const page = try helpers.Page.open();
    defer page.close();
    const document = page.browser.current_context.?.document_instance.?;
    var heard: Heard = .{};
    const scope = runtime.BrowserScope.ofInstance(document);
    try developer_console.attach(scope, .{ .context = &heard, .report = &Heard.report });
    defer developer_console.detach(scope);
    dom.svg_use_shadow.limitInstances(document, 12);
    try page.run(
        \\globalThis.drawing = (count, inside) => { document.body.innerHTML = `<svg width="100" height="100"><defs><g id="g">${inside}</g></defs>${'<use href="#g"/>'.repeat(count)}</svg>`; return [...document.querySelectorAll('svg > use')]; };
        \\globalThis.shown = (uses) => uses.map((use) => use.getBBox().width === 4 ? 'x' : '-').join('');
        \\globalThis.rect = '<rect width="4" height="4"/>';
    );
    const cases = [_]struct { script: []const u8, answer: []const u8, said: usize }{
        // (A group and a rect: two nodes each.)
        .{ .script = "shown(drawing(6, rect))", .answer = "xxxxxx", .said = 0 },
        // What went away makes room, however often.
        .{ .script = "for (let i = 0; i < 50; i++) shown(drawing(6, rect)); shown(drawing(5, rect))", .answer = "xxxxx", .said = 0 },
        .{ .script = "{ const uses = drawing(6, rect); for (let i = 0; i < 20; i++) { document.querySelector('#g rect').setAttribute('width', i % 2 ? 4 : 5); shown(uses); } shown(uses) }", .answer = "xxxxxx", .said = 0 },
        // One more than there is room for.
        .{ .script = "shown(drawing(7, rect))", .answer = "xxxxxx-", .said = 1 },
        .{ .script = "shown(drawing(3, rect + '<rect/><rect/><rect/><rect/>'))", .answer = "xx-", .said = 1 },
        // The comment is a node of it, and the foreignObject with what it holds is not.
        .{ .script = "shown(drawing(5, rect + '<!-- --><foreignObject><p>a</p><p>b</p></foreignObject>'))", .answer = "xxxx-", .said = 1 },
        // A group that is shown again in another one counts as often as it is made: seven nodes for the first, and of the second three and one of its two groups.
        .{ .script = "shown(drawing(3, '<use href=\"#h\"/><use href=\"#h\"/></g><g id=\"h\">' + rect))", .answer = "xx-", .said = 1 },
        .{ .script = "shown(drawing(6, rect))", .answer = "xxxxxx", .said = 1 },
    };
    for (cases) |case| {
        const answer = try page.evaluate(case.script);
        defer testing.allocator.free(answer);
        testing.expectEqualStrings(case.answer, answer) catch |err| {
            std.debug.print("{s}\n", .{case.script});
            return err;
        };
        try testing.expectEqual(case.said, heard.times);
    }
}

test "the use elements of a document are shown up to a limit, and what goes makes room" {
    try helpers.onFreshThread(limited);
}

test "the limit is beyond what drawings need" {
    try testing.expectEqual(1_000_000, dom.svg_use_shadow.most_instances);
}
