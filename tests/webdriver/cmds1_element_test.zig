//! What a WebDriver client reads of an element and of its page, and what it changes of them besides pressing keys and buttons (GitHub #2047).

const std = @import("std");
const testing = std.testing;
const Client = @import("session_site.zig").Client;
const Page = @import("session_site.zig").Page;

const pages = [_]Page{
    .{
        "/form",
        \\<!doctype html><title>form</title><style>.gone { display: none } #box { position: absolute; left: 10px; top: 20px; width: 30px; height: 40px }</style>
        \\<h1 id=head title="a &quot;title&quot;">A   <b>bold</b>
        \\ head</h1><p id=two>one<br>two<span class=gone>three</span> <span style="visibility: hidden">four</span></p>
        \\<pre id=pre>a  b
        \\ c</pre><p id=loud style="text-transform: uppercase">stra&szlig;e</p><table id=table><tr><td>1<td>2<tr><td>3</table>
        \\<input id=text value=before><input id=box2 type=checkbox checked><input id=range type=range value=7><textarea id=area>before</textarea>
        \\<input id=fixed value=before readonly><button id=button disabled>b</button><p id=page contenteditable>before</p>
        \\<fieldset disabled><legend><input id=legend></legend><input id=inside></fieldset>
        \\<select id=select><optgroup disabled><option id=option1>1</optgroup><option id=option2 selected>2</select><div id=box></div>
        \\<script>events = []; for (const type of ['focus', 'input', 'change', 'blur']) addEventListener(type, e => events.push(type + ' ' + e.target.id), true)</script>
        ,
        "",
    },
    .{ "/xml", "<note xmlns:a='urn:a'>a<a:b>c</a:b></note>", "Content-Type: application/xml\r\n" },
    .{ "/two", "<!doctype html><title>two</title>", "" },
};

/// `what` of the element that `selector` finds.
fn read(client: *Client, selector: []const u8, what: []const u8) ![]const u8 {
    return client.say(.GET, try client.format("/element/{s}/{s}", .{ try client.find(selector), what }), "");
}

fn expectRead(client: *Client, expected: []const u8, selector: []const u8, what: []const u8) !void {
    errdefer std.debug.print("{s} {s}\n", .{ selector, what });
    try testing.expectEqualStrings(expected, try read(client, selector, what));
}

test "what a client reads of an element" {
    var client: Client = undefined;
    try client.start(.threads, &pages);
    defer client.stop();
    try client.go("/form");
    for ([_][3][]const u8{
        .{ "#head", "text", "\"A bold head\"" },
        .{ "#two", "text", "\"one\\ntwo\"" },
        .{ "#pre", "text", "\"a  b\\n c\"" },
        .{ "#loud", "text", "\"STRASSE\"" },
        .{ "#table", "text", "\"1 2\\n3\"" },
        .{ ".gone", "text", "\"\"" },
        .{ "#head", "name", "\"h1\"" },
        .{ "#head", "attribute/title", "\"a \\\"title\\\"\"" },
        .{ "#head", "attribute/none", "null" },
        .{ "#box2", "attribute/checked", "\"true\"" },
        .{ "#text", "attribute/readonly", "null" },
        .{ "#text", "property/value", "\"before\"" },
        .{ "#text", "property/none", "null" },
        .{ "#area", "property/maxLength", "-1" },
        .{ "#loud", "css/text-transform", "\"uppercase\"" },
        .{ "#loud", "css/%74ext-transform", "\"uppercase\"" },
        .{ "#box", "rect", "{\"x\":10,\"y\":20,\"width\":30,\"height\":40}" },
        .{ "#box2", "selected", "true" },
        .{ "#text", "selected", "false" },
        .{ "#option1", "selected", "false" },
        .{ "#option2", "selected", "true" },
        .{ "#text", "enabled", "true" },
        .{ "#button", "enabled", "false" },
        .{ "#legend", "enabled", "true" },
        .{ "#inside", "enabled", "false" },
        .{ "#option1", "enabled", "false" },
        .{ "#option2", "enabled", "true" },
    }) |its| try expectRead(&client, its[2], its[0], its[1]);
    // An element, where a property has one.
    const button = try client.find("#button");
    _ = try client.run("document.querySelector('#head').mine = document.querySelector('#button')");
    try testing.expect(std.mem.indexOf(u8, try read(&client, "#head", "property/mine"), button) != null);
    // One that is gone.
    _ = try client.run("document.querySelector('#button').remove()");
    try client.expect("stale element reference", .GET, try client.format("/element/{s}/text", .{button}), "");
    try client.expect("no such element", .GET, "/element/none/text", "");
}

test "the text of an element is what is seen of it in its shadow tree" {
    var client: Client = undefined;
    try client.start(.threads, &pages);
    defer client.stop();
    try client.go("/two");
    _ = try client.run(
        \\document.body.innerHTML = '<div id=a>light</div><div id=b></div>';
        \\for (const id of ['a', 'b']) document.querySelector('#' + id).attachShadow({ mode: 'closed' }).innerHTML = 'shadow <slot><i style="display: none">hidden</i>own</slot>'
    );
    try expectRead(&client, "\"shadow light\"", "#a", "text");
    try expectRead(&client, "\"shadow own\"", "#b", "text");
}

test "a client clears what a user can write in" {
    var client: Client = undefined;
    try client.start(.threads, &pages);
    defer client.stop();
    try client.go("/form");
    for ([_][3][]const u8{
        .{ "#text", "value", "" },
        .{ "#area", "value", "" },
        .{ "#range", "value", "50" },
        .{ "#page", "textContent", "" },
        // (Nothing is cleared of what is empty: no events.)
        .{ "#legend", "value", "" },
    }) |its| {
        try client.expect("null", .POST, try client.format("/element/{s}/clear", .{try client.find(its[0])}), "{}");
        try client.expectRun(try client.format("\"{s}\"", .{its[2]}), try client.format("return document.querySelector('{s}').{s}", .{ its[0], its[1] }));
    }
    try client.expectRun("\"focus text,change text,blur text,focus area,change area,blur area,focus range,change range,blur range,focus page,blur page\"", "return events.join()");
    for ([_][]const u8{ "#fixed", "#inside", "#box2", "#button", "#head" }) |selector| {
        try client.expect("invalid element state", .POST, try client.format("/element/{s}/clear", .{try client.find(selector)}), "{}");
    }
}

test "a page's source is the page as it is now" {
    var client: Client = undefined;
    try client.start(.threads, &pages);
    defer client.stop();
    try client.go("/two");
    _ = try client.run("document.body.append('added <')");
    try client.expect("\"<html><head><title>two</title></head><body>added &lt;</body></html>\"", .GET, "/source", "");
    try client.go("/xml");
    try client.expect("\"<note xmlns:a=\\\"urn:a\\\">a<a:b>c</a:b></note>\"", .GET, "/source", "");
    try client.expect("\"a:b\"", .GET, try client.format("/element/{s}/name", .{try client.find("*|b")}), "");
}

test "a client sets a cookie, and takes one away" {
    for (Client.forms) |form| {
        errdefer std.debug.print("{t}\n", .{form});
        var client: Client = undefined;
        try client.start(form, &pages);
        defer client.stop();
        try client.go("/two");
        try client.expect("null", .POST, "/cookie", "{\"cookie\":{\"name\":\"a\",\"value\":\"b\"}}");
        try client.expect("null", .POST, "/cookie", "{\"cookie\":{\"name\":\"hidden\",\"value\":\"c\",\"httpOnly\":true,\"path\":\"/two\",\"domain\":\"127.0.0.1\",\"sameSite\":\"Strict\",\"expiry\":4102444800,\"secure\":null}}");
        try client.expectRun("\"a=b\"", "return document.cookie");
        try client.expect("{\"name\":\"a\",\"value\":\"b\",\"path\":\"/\",\"domain\":\"127.0.0.1\",\"secure\":false,\"httpOnly\":false,\"sameSite\":\"Lax\"}", .GET, "/cookie/a", "");
        const hidden = try client.say(.GET, "/cookie/hidden", "");
        for ([_][]const u8{ "\"value\":\"c\"", "\"path\":\"/two\"", "\"httpOnly\":true", "\"expiry\":", "\"sameSite\":\"Strict\"" }) |part| try testing.expect(std.mem.indexOf(u8, hidden, part) != null);
        for ([_][2][]const u8{
            .{ "invalid argument", "{\"name\":\"a\"}" },
            .{ "invalid argument", "{\"name\":\"a\",\"value\":\"b\",\"secure\":1}" },
            .{ "invalid argument", "{\"name\":\"a\",\"value\":\"b\",\"expiry\":-1}" },
            .{ "invalid argument", "{\"name\":\"a\",\"value\":\"b\",\"expiry\":0.5}" },
            .{ "invalid argument", "{\"name\":\"a\",\"value\":\"b\",\"sameSite\":\"any\"}" },
            .{ "invalid cookie domain", "{\"name\":\"a\",\"value\":\"b\",\"domain\":\"example.com\"}" },
            .{ "unable to set cookie", "{\"name\":\"a\",\"value\":\"b; HttpOnly\"}" },
        }) |its| try client.expect(its[0], .POST, "/cookie", try client.format("{{\"cookie\":{s}}}", .{its[1]}));
        try client.expect("null", .DELETE, "/cookie/none", "");
        try client.expect("null", .DELETE, "/cookie/a", "");
        try client.expect("no such cookie", .GET, "/cookie/a", "");
        try client.expectRun("\"\"", "return document.cookie");
        try client.go("/two");
        try testing.expect(std.mem.indexOf(u8, try client.say(.GET, "/cookie", ""), "\"hidden\"") != null);
    }
}

test "a window has the size and the place that a client gives it, is as large as its screen, or not to be seen" {
    for (Client.forms) |form| {
        errdefer std.debug.print("{t}\n", .{form});
        var client: Client = undefined;
        try client.start(form, &pages);
        defer client.stop();
        try client.go("/two");
        for ([_][2][]const u8{
            .{ "{\"x\":0,\"y\":0,\"width\":400,\"height\":500}", "{\"width\":400,\"height\":500}" },
            .{ "{\"x\":10,\"y\":-7,\"width\":300,\"height\":500}", "{\"x\":10.5,\"y\":-7,\"width\":300.9,\"height\":null}" },
        }) |its| try client.expect(its[0], .POST, "/window/rect", its[1]);
        for ([_][]const u8{ "null", "{\"width\":-1}", "{\"height\":\"1\"}", "{\"x\":2147483648}", "{\"y\":true}" }) |wrong| try client.expect("invalid argument", .POST, "/window/rect", wrong);
        const rect = "{\"x\":10,\"y\":-7,\"width\":300,\"height\":500}";
        try client.expect(rect, .GET, "/window/rect", "");
        const seen = "return [document.visibilityState, innerWidth, matchMedia('(max-width: 300px)').matches, document.fullscreenElement === document.documentElement]";
        try client.expectRun("[\"visible\",300,true,false]", seen);
        const size = "return [outerWidth === screen.availWidth && outerHeight === screen.availHeight, outerWidth === screen.width && outerHeight === screen.height]";
        const own = "[\"visible\",1920,false,false]";
        _ = try client.say(.POST, "/window/maximize", "{}");
        try client.expectRun("[true,false]", size);
        try client.expectRun(own, seen);
        _ = try client.say(.POST, "/window/fullscreen", "{}");
        try client.expectRun("[false,true]", size);
        try client.expectRun("[\"visible\",1920,false,true]", seen);
        _ = try client.say(.POST, "/window/maximize", "{}");
        try client.expectRun(own, seen);
        try client.expect(rect, .POST, "/window/minimize", "{}");
        try client.expectRun("[\"hidden\",300,true,false]", seen);
        // Nothing new of it, and it is there again, as it was.
        try client.expect(rect, .POST, "/window/rect", "{}");
        try client.expectRun("[\"visible\",300,true,false]", seen);
    }
}

test "a new window's type is a string, and a window that has gone is missed before a prompt is" {
    var client: Client = undefined;
    try client.start(.threads, &pages);
    defer client.stop();
    for ([_][]const u8{ "null", "[]", "{\"type\":1}", "{\"type\":{}}", "{\"type\":true}" }) |wrong| try client.expect("invalid argument", .POST, "/window/new", wrong);
    for ([_][2][]const u8{ .{ "tab", "{}" }, .{ "tab", "{\"type\":null}" }, .{ "window", "{\"type\":\"window\"}" } }) |its| {
        const made = try client.say(.POST, "/window/new", its[1]);
        try testing.expect(std.mem.indexOf(u8, made, try client.format("\"type\":\"{s}\"", .{its[0]})) != null);
    }
    try client.expect("no such alert", .GET, "/alert/text", "");
    try client.expect("invalid argument", .POST, "/alert/text", "{\"text\":[97]}");
    _ = try client.say(.DELETE, "/window", "");
    for ([_][3][]const u8{ .{ "GET", "/alert/text", "" }, .{ "POST", "/alert/accept", "{}" }, .{ "POST", "/alert/dismiss", "{}" }, .{ "POST", "/alert/text", "{\"text\":\"a\"}" }, .{ "POST", "/window/new", "{}" } }) |its| {
        try client.expect("no such window", if (its[0][0] == 'G') .GET else .POST, its[1], its[2]);
    }
}

test "a client is told what this browser cannot do yet" {
    var client: Client = undefined;
    try client.start(.threads, &pages);
    defer client.stop();
    try client.go("/two");
    try client.expect("unsupported operation", .GET, "/screenshot", "");
    try client.expect("unsupported operation", .GET, try client.format("/element/{s}/screenshot", .{try client.find("html")}), "");
    try client.expect("unsupported operation", .POST, "/print", "{}");
}
