//! What stands inside a video, an audio, a progress, a meter, or an object that shows its resource, is for a browser that does not know
//! the element (HTML 4.8.7 to 4.8.9, 4.10.13, 4.10.14; GitHub #1411): it is not on the screen, takes no focus, and the Tab key passes
//! over it. The contents of an object that has nothing else to show are the page's, and so are a canvas's for the keyboard. Chrome 160
//! and Firefox 162 agree in all of it.
const std = @import("std");
const testing = std.testing;
const html = @import("html");
const helpers = @import("edges_node_holders_helpers.zig");
const Unanswered = @import("unanswered_listener.zig").Unanswered;

const user_input = html.user_input;

const picture = "data:image/gif;base64,R0lGODlhAQABAIAAAP///wAAACH5BAEAAAAALAAAAAABAAEAAAICRAEAOw==";

const script =
    \\globalThis.$ = id => document.getElementById(id);
    \\globalThis.active = () => document.activeElement.id || document.activeElement.localName;
    \\globalThis.focused = () => [...document.querySelectorAll('a')].filter(a => { a.focus(); const has = document.activeElement === a; a.blur(); return has; }).map(a => a.id).join();
;

fn expect(page: helpers.Page, source: []const u8, expected: []const u8) !void {
    const got = try page.evaluate(source);
    defer testing.allocator.free(got);
    if (!std.mem.eql(u8, expected, got)) std.debug.print("{s}\n  expected {s}\n  got      {s}\n", .{ source, expected, got });
    try testing.expectEqualStrings(expected, got);
}

fn show(page: helpers.Page, comptime markup: []const u8) !void {
    try page.run("document.body.innerHTML = `" ++ markup ++ "`");
    try page.settle();
}

fn focus() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(script);
    try show(page, "<video controls><a id=video href=#x>x</a></video><audio controls><a id=audio href=#x>x</a></audio><progress value=1 max=2><a id=progress href=#x>x</a></progress>" ++
        "<meter value=1><a id=meter href=#x>x</a></meter><object data='" ++ picture ++ "'><a id=object href=#x>x</a></object>");
    try expect(page, "focused()", "");
    // One level more, and in a shadow tree.
    try show(page, "<video><p><b><a id=deep href=#x>x</a></b></p></video>");
    try expect(page, "focused()", "");
    try show(page, "<canvas><a id=canvas href=#x>x</a></canvas><object><a id=object href=#x>x</a></object><picture><a id=picture href=#x>x</a></picture>");
    try expect(page, "focused()", "canvas,object,picture");
}

test "what is inside a video, an audio, a progress, a meter or an object that shows its picture takes no focus" {
    try helpers.onFreshThread(focus);
}

fn keyboard() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(script);
    try show(page, "<button id=first>first</button><video controls id=v><a id=inv href=#v>get the film</a></video><object data='" ++ picture ++ "'><a id=ino href=#o>get the picture</a></object>" ++
        "<progress value=1 max=2><a id=inp href=#p>half</a></progress><object><a id=inf href=#f>shown</a></object><video><a id=inw href=#w>x</a></video><button id=last>last</button>");
    const document = (page.browser.current_context orelse return error.NoPage).document_instance orelse return error.NoDocument;
    var keys: user_input.Keyboard = .{};
    for ([_][]const u8{ "first", "v", "inf", "last" }) |id| {
        user_input.keyDown(&keys, document, .{ .key = "Tab" }, .{});
        user_input.keyUp(&keys, document, .{ .key = "Tab" }, .{});
        try expect(page, "active()", id);
    }
}

test "the Tab key stops at a video that shows its controls, and not at a link in it" {
    try helpers.onFreshThread(keyboard);
}

fn text() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(script);
    try show(page, "<p id=a>a <progress value=1 max=2>half</progress> b</p><p id=b>a <meter value=1>one</meter> b</p><div id=c>a <object><b>shown</b> here</object> b</div>" ++
        "<div id=d>a <object data='" ++ picture ++ "'>not shown</object> b</div><div id=e><video><p id=p>no video</p></video></div>");
    try expect(page, "['a', 'b', 'c', 'd', 'e'].map(i => $(i).innerText.replace(/\\s+/g, ' ')).join('|')", "a b|a b|a shown here b|a b|");
    // It has no style, being in no tree of boxes.
    try expect(page, "getComputedStyle($('p')).display + '|' + $('p').innerText + '|' + $('p').checkVisibility()", "|no video|false");
}

test "innerText has the contents of an object that shows them, and none of a progress or a meter" {
    try helpers.onFreshThread(text);
}

fn atOnce() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(script);
    // What it represents is decided in a task of its own (4.8.7), which has not run where the markup is read by who has just written it.
    // Chrome 160 answers the same; web-platform-tests' getter.html for innerText asks so.
    try expect(page, "document.body.innerHTML = '<div id=x>a <object>b</object> c</div>', $('x').innerText.replace(/\\s+/g, ' ')", "a c");
    try page.settle();
    try expect(page, "$('x').innerText.replace(/\\s+/g, ' ')", "a b c");
    // One that shows its contents shows them still where it is put next.
    try expect(page, "document.body.prepend($('x')), $('x').innerText.replace(/\\s+/g, ' ')", "a b c");
}

test "the contents of an object are its page's once it is decided that it has nothing else to show" {
    try helpers.onFreshThread(atOnce);
}

fn whileItIsFetched() !void {
    var server: Unanswered = undefined;
    try server.open();
    // After the page, whose fetch ends with it.
    defer server.close();
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(script);
    var buffer: [256]u8 = undefined;
    try page.run(try std.fmt.bufPrint(&buffer, "document.body.innerHTML = `<div id=x>a <object id=o data='{s}/x.gif'>b</object> c</div>`", .{try server.origin()}));
    var turns: usize = 0;
    while (turns < 5) : (turns += 1) _ = try page.browser.runEventLoopBlocking(20);
    // Its steps have run, and it waits for its resource: Chrome 160 and Firefox 162 show none of the contents then.
    try expect(page, "$('x').innerText.replace(/\\s+/g, ' ')", "a c");
    // Nothing comes any more, and the contents are all that there is.
    try page.run("$('o').removeAttribute('data')");
    try page.settle();
    try expect(page, "$('x').innerText.replace(/\\s+/g, ' ')", "a b c");
}

test "the contents of an object are no text of the page's while its resource is fetched" {
    try helpers.onFreshThread(whileItIsFetched);
}
