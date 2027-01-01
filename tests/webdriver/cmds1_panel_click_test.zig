//! Element Click of what a box of the page cuts off (WebDriver 12.1 "in view", 12.5.1; GitHub #2554): the element is scrolled to in the boxes that its user can scroll, wherever those stand in
//! the window, and is not for a click where only a script could bring it into sight.

const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const Client = @import("session_site.zig").Client;
const Page = @import("session_site.zig").Page;

const pages = [_]Page{.{
    "/panels",
    \\<!doctype html><title>page</title><style>
    \\body { margin: 0 } section { position: relative; width: 300px; height: 50px; margin: 5px } section > p { height: 120px; margin: 0 } button, input { height: 20px; margin: 0; padding: 0; border: 0 }
    \\</style>
    \\<section style="overflow: auto"><p></p><button id=low>low</button><p></p></section>
    \\<section style="overflow: scroll; white-space: nowrap"><span style="display: inline-block; width: 900px"></span><button id=right>right</button></section>
    \\<section style="overflow: auto"><p></p><section style="overflow: auto"><p></p><button id=inner>inner</button></section></section>
    \\<section style="overflow: hidden"><button id=shown>shown</button><p></p><button id=hidden>hidden</button></section>
    \\<section style="overflow: clip"><p></p><button id=clipped>clipped</button></section>
    \\<section style="overflow: auto"><p></p><input id=field></section>
    \\<section style="overflow: auto"><div style="position: sticky; top: 0; height: 50px; background: red" id=bar></div><button id=under>under</button></section>
    \\<section style="overflow: auto"><div style="height: 40px"></div><button id=partly style="height: 30px; display: block">partly</button><p></p></section>
    \\<iframe id=frame style="position: absolute; left: 400px; top: 30px; width: 200px; height: 100px; border: 2px solid" srcdoc="<!doctype html><style>body { margin: 0 }</style><div style='overflow: auto; height: 60px'><div style='height: 200px'></div><button id=framed onclick='parent.heard.push(this.id)'>framed</button></div>"></iframe>
    \\<script>heard = []; addEventListener('click', (e) => heard.push(e.target.id), true); const top_of = (id) => document.getElementById(id).parentElement.scrollTop;</script>
    ,
    "",
}};

test "cmds1: a click scrolls the boxes around an element that cut it off, and not those that a user cannot scroll" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    var client: Client = undefined;
    try client.start(.threads, &pages);
    defer client.stop();
    try client.go("/panels");
    for ([_]struct { []const u8, ?[]const u8 }{
        .{ "low", null },
        .{ "right", null },
        .{ "inner", null },
        .{ "shown", null },
        .{ "hidden", "element not interactable" },
        .{ "clipped", "element not interactable" },
        .{ "under", "element click intercepted" },
        .{ "partly", null },
    }) |one| try expectClick(&client, one[0], one[1]);
    try client.expectRun("[\"low\",\"right\",\"inner\",\"shown\",\"partly\"]", "return heard");
    // What only a script could scroll stays where it was.
    try client.expectRun("0", "return top_of('hidden')");
    const field = try client.find("#field");
    try testing.expectEqualStrings("null", try client.say(.POST, try client.format("/element/{s}/value", .{field}), "{\"text\":\"abc\"}"));
    try client.expectRun("[\"abc\",true]", "return [field.value, top_of('field') > 0]");
    _ = try client.say(.POST, "/frame", try client.format("{{\"id\":{{\"element-6066-11e4-a52e-4f735466cecf\":\"{s}\"}}}}", .{try client.find("#frame")}));
    try expectClick(&client, "framed", null);
    try client.expectRun("\"framed\"", "return parent.heard.at(-1)");
}

/// A click of element `id` of the page: refused with the error `what`, or not where that is null.
fn expectClick(client: *Client, id: []const u8, what: ?[]const u8) !void {
    errdefer std.debug.print("{s}\n", .{id});
    const answer = try client.ask(.POST, try client.format("/session/{s}/element/{s}/click", .{ client.id, try client.find(try client.format("#{s}", .{id})) }), "{}");
    const value = answer.object.get("value").?;
    if (value != .object) return testing.expectEqual(null, what);
    try testing.expectEqualStrings(what orelse "no error", value.object.get("error").?.string);
}
