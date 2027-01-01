//! What a WebDriver client may click (GitHub #2081): not what a person could not, as far as the page's style says so.

const std = @import("std");
const testing = std.testing;
const Client = @import("session_site.zig").Client;
const Page = @import("session_site.zig").Page;

const pages = [_]Page{.{
    "/page",
    \\<!doctype html><title>page</title><style>.hidden { visibility: hidden } .gone { display: none }</style>
    \\<button id=plain>b</button><button id=disabled disabled>b</button><button id=gone class=gone>b</button><button id=attribute hidden>b</button>
    \\<div class=gone><button id=inside>b</button></div><button id=hidden class=hidden>b</button><div class=hidden><button id=inherits>b</button>
    \\<button id=shown style="visibility: visible">b</button></div><button id=none style="pointer-events: none">b</button>
    \\<div style="pointer-events: none"><button id=auto style="pointer-events: auto">b</button></div>
    \\<div style="height: 30px"><a id=around><i style="position: absolute">b</i></a></div><div style="height: 30px"><a id=beside><i style="float: left">b</i></a></div><div id=flat style="height: 0">b</div>
    \\<math><a id=formula><mspace width=50px height=10px></mspace></a></math>
    \\<div id=empty></div><span id=nothing></span><a id=icon style="display: inline-block; width: 16px; height: 16px"></a><a id=block><div>b</div></a>
    \\<button id=left style="position: absolute; left: -9999px">b</button><button id=above style="position: absolute; margin-top: -100vh; top: 0">b</button>
    \\<button id=below style="position: absolute; top: 5000px">b</button><button id=contents style="display: contents">b</button>
    \\<select id=select><option id=one>1<option id=two>2</select><select class=gone><option id=nowhere>1<option>2</select>
    \\<map name=m><area id=area shape=rect coords="0,0,9,9"></map><img usemap="#m" width=10 height=10>
    \\<script>clicked = []; addEventListener('click', e => clicked.push(e.target.id), true)</script>
    ,
    "",
}};

test "what a page's style keeps from a person is not clicked, and the client hears why" {
    var client: Client = undefined;
    try client.start(.threads, &pages);
    defer client.stop();
    try client.go("/page");
    for ([_][2][]const u8{
        .{ "plain", "null" },
        // A click on it comes to nothing, as a person's does.
        .{ "disabled", "null" },
        .{ "gone", "element not interactable" },
        .{ "attribute", "element not interactable" },
        .{ "inside", "element not interactable" },
        .{ "hidden", "element not interactable" },
        .{ "inherits", "element not interactable" },
        .{ "shown", "null" },
        .{ "none", "element click intercepted" },
        .{ "auto", "null" },
        .{ "empty", "element not interactable" },
        .{ "nothing", "element not interactable" },
        .{ "icon", "null" },
        .{ "block", "null" },
        .{ "left", "element not interactable" },
        .{ "above", "element not interactable" },
        .{ "below", "null" },
        // One without a size is no place for a pointer, whatever is in it or beside it: so in Safari 27.3, and chromedriver has "element has zero size" for it.
        .{ "contents", "element not interactable" },
        .{ "around", "element not interactable" },
        .{ "beside", "element not interactable" },
        .{ "flat", "element not interactable" },
        // (The space in the link has the click there, and no name.)
        .{ "formula", "null" },
        .{ "two", "null" },
        .{ "nowhere", "element not interactable" },
        .{ "area", "null" },
    }) |one| try client.expect(one[1], .POST, try client.format("/element/{s}/click", .{try client.find(try client.format("#{s}", .{one[0]}))}), "{}");
    // (Of an option, its select has it. The block in the link `block` has the click there, and no name: so it is in Chrome 159, Firefox 162 and Safari 27.3.)
    try client.expectRun("[\"plain\",\"shown\",\"auto\",\"icon\",\"\",\"below\",\"\",\"select\",\"area\"]", "return clicked");
    try client.expectRun("\"2\"", "return select.value");
}
