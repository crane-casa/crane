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

// What lies over an element, and what is the element's own: Chrome 159, Firefox 162 and Safari 27.3 refuse the first ones, and Chrome and Firefox name what is there.
const covered = [_]Page{.{
    "/covered",
    \\<!doctype html><title>page</title><style>
    \\body { margin: 0 } main > * { position: absolute; width: 100px; height: 30px; top: 0 } button { padding: 0; width: 100px; height: 30px } main > * > :not(button, input) { position: absolute; inset: 0; margin: 0 }
    \\</style><main>
    \\<div style="left: 0"><button id=one></button><div id=over class="shade of all"></div></div><div style="left: 100px"><button id=two></button><p></p></div>
    \\<div style="left: 200px"><button id=three></button><div style="pointer-events: none"></div></div><div style="left: 300px"><button id=four></button><div style="visibility: hidden"></div></div>
    \\<div style="left: 400px"><button id=five><span style="display: block"><b>five</b></span></button></div><div style="left: 500px"><input id=six type=checkbox style="margin: 0; width: 100px; height: 30px"><label for=six><i>six</i></label></div>
    \\<div style="left: 600px"><button id=seven></button><div style="right: 40px"></div></div><div style="left: 700px"><div id=eight></div></div></main>
    \\<iframe id=nine style="position: absolute; left: 0; top: 50px; width: 200px; height: 100px; border: 0" srcdoc="<button id=in>in</button>"></iframe><div id=screen style="display: none; position: absolute; left: 0; top: 50px; width: 200px; height: 100px"></div>
    \\<script>const tree = eight.attachShadow({ mode: 'open' }); tree.innerHTML = '<div style="height: 30px"></div>'; heard = []; addEventListener('click', (e) => heard.push(e.target.id), true);</script>
    ,
    "",
}};

test "an element that is under another one is not clicked, and the client hears what is there (GitHub #2081)" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    var client: Client = undefined;
    try client.start(.threads, &covered);
    defer client.stop();
    try client.go("/covered");
    for ([_][2][]const u8{
        .{ "one", "the element is under <div id=\"over\" class=\"shade of all\">" },
        .{ "two", "the element is under <p>" },
        .{ "three", "" },
        .{ "four", "" },
        .{ "five", "" },
        .{ "six", "" },
        .{ "seven", "the element is under <div>" },
        .{ "eight", "" },
        .{ "nine", "" },
    }) |one| try expectClick(&client, one[0], one[1]);
    try client.expectRun("[\"three\",\"four\",\"\",\"\",\"six\",\"eight\"]", "return heard");
    // What lies over a frame lies over what is in it.
    _ = try client.say(.POST, "/frame", try client.format("{{\"id\":{{\"element-6066-11e4-a52e-4f735466cecf\":\"{s}\"}}}}", .{try client.find("#nine")}));
    try expectClick(&client, "in", "");
    _ = try client.run("parent.document.getElementById('screen').style.display = 'block'");
    try expectClick(&client, "in", "the element is under <div id=\"screen\">");
}

/// A click of element `id` of the page: refused by what `why` says, or not where that is empty.
fn expectClick(client: *Client, id: []const u8, why: []const u8) !void {
    errdefer std.debug.print("{s}\n", .{id});
    const answer = try client.ask(.POST, try client.format("/session/{s}/element/{s}/click", .{ client.id, try client.find(try client.format("#{s}", .{id})) }), "{}");
    const value = answer.object.get("value").?;
    if (value != .object) return testing.expectEqualStrings(why, "");
    try testing.expectEqualStrings(why, value.object.get("message").?.string);
    try testing.expectEqualStrings("element click intercepted", value.object.get("error").?.string);
}
