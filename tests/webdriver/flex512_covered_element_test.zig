//! What a press at an element is on that something else lies over (WebDriver 15.2.3; GitHub #643). So it is in Chrome 159, in Firefox 162, and in the WebKit of Safari 27.3 for a press at the point.

const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const Client = @import("session_site.zig").Client;
const Page = @import("session_site.zig").Page;

const pages = [_]Page{
    .{
        "/page",
        \\<!doctype html><title>page</title><style>
        \\body { margin: 0 } button { position: absolute; left: 50px; top: 40px; width: 100px; height: 30px } div { position: absolute; left: 0; top: 0; width: 300px; height: 60px; background: #eee }
        \\</style><button>under</button><div></div><script>
        \\heard = []; for (const type of ['mousemove', 'mousedown', 'mouseup', 'click']) addEventListener(type, (e) => heard.push(type + ' ' + e.target.localName + ' ' + e.clientX + ' ' + e.clientY));
        \\</script>
        ,
        "",
    },
    .{
        "/link",
        \\<!doctype html><title>page</title><div>before <a><div>in the link</div></a> behind</div><script>heard = []; addEventListener('click', (e) => heard.push(e.target.localName));</script>
        ,
        "",
    },
};

test "a pointer that is put on an element is over what lies over the middle of it, and over the element beside that" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    var client: Client = undefined;
    try client.start(.threads, &pages);
    defer client.stop();
    try client.go("/page");
    const button = try client.find("button");
    for ([_]struct { u32, []const u8 }{
        .{ 0, "[\"mousemove div 100 55\",\"mousedown div 100 55\",\"mouseup div 100 55\",\"click div 100 55\"]" },
        .{ 10, "[\"mousemove button 100 65\",\"mousedown button 100 65\",\"mouseup button 100 65\",\"click button 100 65\"]" },
    }) |one| {
        _ = try client.run("heard.length = 0");
        const press = try client.format("{{\"actions\":[{{\"type\":\"pointer\",\"id\":\"mouse\",\"actions\":[{{\"type\":\"pointerMove\",\"x\":0,\"y\":{d},\"origin\":{{\"element-6066-11e4-a52e-4f735466cecf\":\"{s}\"}}}},{{\"type\":\"pointerDown\",\"button\":0}},{{\"type\":\"pointerUp\",\"button\":0}}]}}]}}", .{ one[0], button });
        try testing.expectEqualStrings("null", try client.say(.POST, "/actions", press));
        try client.expectRun(one[1], "return heard");
    }
}

test "the middle of a link with a block in it is that of the block" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    var client: Client = undefined;
    try client.start(.threads, &pages);
    defer client.stop();
    try client.go("/link");
    _ = try client.say(.POST, "/actions", try client.format("{{\"actions\":[{{\"type\":\"pointer\",\"id\":\"mouse\",\"actions\":[{{\"type\":\"pointerMove\",\"x\":0,\"y\":0,\"origin\":{{\"element-6066-11e4-a52e-4f735466cecf\":\"{s}\"}}}},{{\"type\":\"pointerDown\",\"button\":0}},{{\"type\":\"pointerUp\",\"button\":0}}]}}]}}", .{try client.find("a")}));
    try client.expectRun("[\"div\"]", "return heard");
}
