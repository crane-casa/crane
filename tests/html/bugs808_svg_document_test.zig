//! A document whose root element is an svg element, in a frame (GitHub #1118): how large the root is, and how large the viewport that its
//! clientWidth and clientHeight say (CSSOM View 6). The values are those of Chrome 159, Firefox 161 and Safari 27.3.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");
const loop_settle = @import("loop_settle.zig");
const Fixture = @import("bind621_page.zig").Fixture;

/// The documents, each in a frame of 300 by 200 px; say(i): the place and the size of the root of the `i`th, its client size and its
/// scroll size.
const script =
    \\document.body.innerHTML = '<style>iframe{border:0;width:300px;height:200px;display:block}</style>';
    \\const shapes = '<rect x="10" y="10" width="30" height="20"/><g><path d="M0 0H9V9z"/></g><text y="50">words <tspan>and more</tspan></text>';
    \\globalThis.frames_ = ['width="200" height="100"', '', 'viewBox="0 0 2 1"', 'width="100%" height="50%"', 'viewBox="0 0 2 1" width="100"', 'style="width:50px;height:60px"', 'width="900" height="800"'].map(a => { const f = document.createElement('iframe'); f.src = URL.createObjectURL(new Blob([`<svg xmlns="http://www.w3.org/2000/svg" ${a}>${shapes}</svg>`], { type: 'image/svg+xml' })); document.body.append(f); return f; });
    \\globalThis.say = i => { const e = frames_[i].contentDocument.documentElement, r = e.getBoundingClientRect(); return [e.localName, r.x, r.y, r.width, r.height, '/', e.clientWidth, e.clientHeight, '/', e.scrollWidth, e.scrollHeight].join(' '); };
;

fn documents() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    // A page with an origin of its own: the frames' is the same.
    var page = try Fixture.start();
    defer page.stop();
    try page.expectOk(script ++ "'ok'");
    try loop_settle.settle(page.browser);
    var failures: usize = 0;
    for ([_][]const u8{
        "svg 0 0 200 100 / 300 200 / 300 200",
        "svg 0 0 300 200 / 300 200 / 300 200",
        "svg 0 0 300 200 / 300 200 / 300 200",
        "svg 0 0 300 100 / 300 200 / 300 200",
        "svg 0 0 100 200 / 300 200 / 300 200",
        "svg 0 0 50 60 / 300 200 / 300 200",
        "svg 0 0 900 800 / 300 200 / 900 800",
    }, 0..) |expected, i| {
        const source = try std.fmt.allocPrint(testing.allocator, "say({d})", .{i});
        defer testing.allocator.free(source);
        const context = page.browser.current_context orelse return error.NoPage;
        const got = try context.evaluateScriptToString(source, testing.allocator);
        defer testing.allocator.free(got);
        if (std.mem.eql(u8, expected, got)) continue;
        failures += 1;
        std.debug.print("\ndocument {d}\n  expected {s}\n  got      {s}\n", .{ i, expected, got });
    }
    try testing.expectEqual(@as(usize, 0), failures);
}

test "the root of an SVG document has its own size, and says the viewport's for its client size (GitHub #1118)" {
    try helpers.onFreshThread(documents);
}
