//! A step of the user's in a field or in an editing host leaves the line of the caret in view (GitHub #1137): in the boxes around it
//! and in the window, by the least that shows it. A field scrolled its own text and no more, and an editing host nothing; PageUp and
//! PageDown left its caret where it was.
//!
//! The rows are Chrome for Testing 160.0.8195.19's and Firefox 162's on Linux (wpt-results/lanes/str652/1137-evidence/views.txt and
//! views2.txt), which agree but for the last pixel of a line, which Chrome does not show, and for the page keys. Those go on by as many
//! lines as in Chrome, and what is shown goes along with the caret.

const std = @import("std");
const testing = std.testing;
const interfaces = @import("interfaces");
const runtime = @import("runtime");
const html = @import("html");
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

const user_input = html.user_input;

/// make(): the page as it is at first. state(what): how far the bottom of `what` is from the window's, and how far the three boxes
/// are scrolled.
const markup =
    \\document.head.innerHTML = '<style>* { margin: 0; padding: 0; border: 0 } body { font: 10px/20px Ahem } input, textarea { font: inherit; display: block; width: 200px; height: 20px }</style>';
    \\const lines = name => Array.from({ length: 30 }, (_, i) => '<p>' + name + ' ' + (i + 1) + '</p>').join('');
    \\globalThis.make = () => { document.body.innerHTML = `<div style="height: 2000px">top</div><input id=field value=abc><div style="height: 2000px"></div><textarea id=area style="height: 60px">one&#10;two&#10;three&#10;four&#10;five</textarea><div style="height: 2000px"></div>
    \\<div id=box style="height: 100px; width: 300px; overflow: auto"><div style="height: 300px">in the box</div><input id=inner value=abc><div style="height: 300px"></div></div><div style="height: 2000px"></div>
    \\<div id=host contenteditable style="height: 100px; width: 300px; overflow: auto">${lines('line')}</div><div style="height: 2000px"></div><div id=long contenteditable>${lines('long')}</div><div style="height: 3000px">end</div>`; };
    \\make();
    \\globalThis.line = (id, n) => document.getElementById(id).children[n - 1];
    \\globalThis.put = (id, n) => getSelection().collapse(line(id, n).firstChild, 3);
    \\globalThis.state = what => [what.getBoundingClientRect().bottom - innerHeight, box.scrollTop, host.scrollTop, area.scrollTop].join();
    \\globalThis.heard = []; document.addEventListener('scroll', e => heard.push(e.target.id || 'page'), true);
    \\globalThis.back = () => { scrollTo(0, 0); box.scrollTop = host.scrollTop = 0; };
;

/// One key; "Shift+Home" one with a modifier, and "undo" and "selectAll" what the platform's keys for them do.
fn press(page: helpers.Page, name: []const u8) !void {
    var keyboard: user_input.Keyboard = .{};
    const document = (page.browser.current_context orelse return error.NoPage).document_instance orelse return error.NoDocument;
    const modifiers: user_input.Modifiers = .{ .shift = std.mem.startsWith(u8, name, "Shift+") };
    const key = if (std.mem.indexOfScalar(u8, name, '+')) |plus| name[plus + 1 ..] else name;
    const commands: []const user_input.EditorCommand = if (std.mem.eql(u8, name, "undo")) &.{.{ .does = .undo }} else if (std.mem.eql(u8, name, "selectAll")) &.{.{ .does = .select_all }} else &.{};
    const pressed: user_input.Key = .{ .key = key, .code = if (key.len == 1) "KeyX" else key, .text = if (std.mem.eql(u8, key, "Enter")) "\r" else if (key.len == 1) key else null, .commands = commands };
    user_input.keyDown(&keyboard, document, pressed, modifiers);
    user_input.keyUp(&keyboard, document, pressed, modifiers);
}

fn expect(page: helpers.Page, source: []const u8, expected: []const u8) !void {
    errdefer std.debug.print("{s}\n", .{source});
    const got = try page.evaluate(source);
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(expected, got);
}

/// Where the caret is, the key, what comes to the bottom of the window, and what `state` says of it.
const Row = struct { []const u8, []const u8, []const u8, []const u8 };

const rows = [_]Row{
    .{ "field.focus({ preventScroll: true }); field.setSelectionRange(1, 1)", "x", "field", "0,0,0,0" },
    .{ "field.focus({ preventScroll: true }); field.setSelectionRange(1, 1)", "ArrowRight", "field", "0,0,0,0" },
    .{ "field.focus({ preventScroll: true }); field.setSelectionRange(1, 1)", "Backspace", "field", "0,0,0,0" },
    // The line of the caret, and not the whole area.
    .{ "area.focus({ preventScroll: true }); area.setSelectionRange(16, 16)", "x", "area", "0,0,0,20" },
    .{ "area.scrollTop = 20; area.focus({ preventScroll: true }); area.setSelectionRange(16, 16)", "ArrowUp", "area", "20,0,0,20" },
    .{ "inner.focus({ preventScroll: true })", "x", "box", "0,220,0,0" },
    .{ "host.focus({ preventScroll: true }); put('host', 2)", "x", "line('host', 2)", "0,0,0,0" },
    .{ "host.focus({ preventScroll: true }); put('host', 2)", "Backspace", "line('host', 2)", "0,0,0,0" },
    .{ "host.focus({ preventScroll: true }); put('host', 2)", "Enter", "line('host', 3)", "0,0,0,0" },
    .{ "host.focus({ preventScroll: true }); put('host', 2)", "ArrowRight", "line('host', 2)", "0,0,0,0" },
    .{ "host.focus({ preventScroll: true }); put('host', 2)", "ArrowDown", "line('host', 3)", "0,0,0,0" },
    .{ "host.focus({ preventScroll: true }); put('host', 2)", "Shift+Home", "line('host', 2)", "0,0,0,0" },
    .{ "host.focus({ preventScroll: true }); put('host', 21)", "x", "host", "0,0,320,0" },
    .{ "host.focus({ preventScroll: true }); put('host', 21)", "Shift+ArrowDown", "host", "0,0,340,0" },
    .{ "long.focus({ preventScroll: true }); put('long', 29)", "x", "line('long', 29)", "0,0,0,0" },
    // Four lines of the five that the box shows.
    .{ "host.focus({ preventScroll: true }); put('host', 2)", "PageDown", "line('host', 6)", "0,0,80,0" },
    .{ "host.focus({ preventScroll: true }); put('host', 21)", "Shift+PageDown", "host", "0,0,400,0" },
    .{ "host.focus({ preventScroll: true }); put('host', 21)", "Shift+PageUp", "host", "0,0,240,0" },
    .{ "host.focus({ preventScroll: true }); put('host', 2)", "PageUp", "line('host', 1)", "0,0,0,0" },
    .{ "area.focus({ preventScroll: true }); area.setSelectionRange(0, 0)", "PageDown", "area", "40,0,0,40" },
};

fn views() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(markup);
    for (rows) |row| {
        errdefer std.debug.print("{s}: {s}\n", .{ row[0], row[1] });
        try page.run("make(); back()");
        try page.run(row[0]);
        try page.run("back(); heard.length = 0");
        try press(page, row[1]);
        var buffer: [64]u8 = undefined;
        try expect(page, try std.fmt.bufPrint(&buffer, "state({s})", .{row[2]}), row[3]);
        // It is where it was shown: the next step scrolls nothing.
        try press(page, "Shift");
        try expect(page, try std.fmt.bufPrint(&buffer, "state({s})", .{row[2]}), row[3]);
    }
}

test "a letter, a deletion and a key leave the line of the caret in view, in the boxes around it and in the window" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(views);
}

fn stays() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(markup);
    // Where the caret is seen nothing moves, and by the least where it is not: the line comes to the top from under it.
    try page.run("host.focus({ preventScroll: true }); put('host', 3); scrollTo(0, host.offsetTop - 50)");
    try press(page, "x");
    try expect(page, "[scrollY - host.offsetTop, host.scrollTop].join()", "-50,0");
    try page.run("host.scrollTop = 200; scrollTo(0, host.offsetTop - 50)");
    try press(page, "x");
    try expect(page, "[scrollY - host.offsetTop, host.scrollTop].join()", "-50,40");
    // A script that puts the caret somewhere scrolls nothing, nor does one that writes, nor what is selected as a whole.
    try page.run("back(); put('host', 21); document.execCommand('insertText', false, 'y'); getSelection().modify('move', 'forward', 'character')");
    try expect(page, "[scrollY, host.scrollTop].join()", "0,0");
    try press(page, "selectAll");
    try expect(page, "[scrollY, host.scrollTop].join()", "0,0");
    // An undo scrolls nothing, in either browser.
    try page.run("put('host', 21)");
    try press(page, "x");
    try page.run("back()");
    try press(page, "undo");
    try expect(page, "[scrollY, host.scrollTop, line('host', 21).textContent].join()", "0,0,linye 21");
}

test "what is in view stays, and a script that moves the caret scrolls nothing" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(stays);
}

fn pages() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(markup);
    try page.run(
        \\globalThis.caret = () => { const s = getSelection(); return s.focusNode.data + ' ' + s.focusOffset + (s.isCollapsed ? '' : ' from ' + s.anchorNode.data); };
        \\host.focus({ preventScroll: true }); put('host', 3); scrollTo(0, host.offsetTop - 50);
        \\globalThis.now = () => [caret(), host.scrollTop, scrollY - host.offsetTop].join();
    );
    // The caret stays where its user looks, on the third of the five lines that are seen, and no line is left out.
    const steps = [_]struct { []const u8, []const u8 }{
        .{ "PageDown", "line 7 3,80,-50" },
        .{ "PageDown", "line 11 3,160,-50" },
        .{ "PageUp", "line 7 3,80,-50" },
        // What is selected grows by the least.
        .{ "Shift+PageDown", "line 11 3 from line 7,120,-50" },
        .{ "Shift+PageUp", "line 7 3,120,-50" },
        .{ "Shift+PageUp", "line 3 3 from line 7,40,-50" },
        // To the start of the first line as soon as it comes to that, and to the end of the last one.
        .{ "PageUp", "line 1 0,0,-50" },
        .{ "PageDown", "line 5 3,80,-50" },
    };
    for (steps) |step| {
        errdefer std.debug.print("{s}\n", .{step[0]});
        try press(page, step[0]);
        try expect(page, "now()", step[1]);
    }
    try page.run("put('host', 28)");
    try press(page, "PageDown");
    try expect(page, "now()", "line 30 7,500,-50");
    // Where the caret goes no further the page scrolls, as from a text area.
    try press(page, "PageDown");
    try expect(page, "[caret(), host.scrollTop, scrollY - host.offsetTop + 50 - (innerHeight - 40)].join()", "line 30 7,500,0");
    // From the end of what is selected that the key goes to, whichever way it was selected.
    for ([_]struct { []const u8, []const u8 }{ .{ "PageDown", "line 16 3,240,-50" }, .{ "PageUp", "line 6 3,80,-50" } }) |row| {
        try page.run("getSelection().setBaseAndExtent(line('host', 12).firstChild, 3, line('host', 10).firstChild, 3); host.scrollTop = 160; scrollTo(0, host.offsetTop - 50)");
        try press(page, row[0]);
        try expect(page, "now()", row[1]);
    }
    // In its column, over the lines that are shorter.
    try page.run("host.innerHTML = '<p>a long line</p>' + '<p>b</p>'.repeat(5) + '<p>a long line</p>'.repeat(5); host.scrollTop = 0; getSelection().collapse(host.firstChild.firstChild, 5); scrollTo(0, host.offsetTop - 50)");
    try press(page, "PageDown");
    try expect(page, "now()", "b 1,80,-50");
    try press(page, "PageDown");
    try expect(page, "now()", "a long line 5,120,-50");
}

test "a page key takes the caret of an editing host a page on, in its column, and what is shown goes along" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(pages);
}

fn heardOnce() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(markup);
    try page.run("host.focus({ preventScroll: true }); put('host', 21)");
    for (0..3) |_| _ = try page.browser.runEventLoopBlocking(20);
    try page.run("heard.length = 0");
    // Nobody asks where anything is: whoever listens hears of it all the same.
    try press(page, "x");
    for (0..10) |_| _ = try page.browser.runEventLoopBlocking(20);
    try expect(page, "heard.join()", "host,page");
}

test "a page that listens for scrolls hears of what the caret brought into view" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(heardOnce);
}

fn nothing() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run("document.body.innerHTML = '<div id=host contenteditable><p>one</p></div><input id=field>'; host.focus(); getSelection().collapse(host.firstChild.firstChild, 3);");
    const browser = html.platform_state.of(page.browser.getRealm() orelse return error.NoRealm) orelse return error.NoBrowserPlatform;
    const before = platform.adapter.layoutPasses(browser);
    for (0..200) |_| try press(page, "x");
    try page.run("field.focus({ preventScroll: true })");
    for (0..200) |_| try press(page, "x");
    // The page asks for no place and listens to no scroll: nothing is laid out for it.
    try testing.expectEqual(before, platform.adapter.layoutPasses(browser));
    try expect(page, "host.textContent.length + ' ' + field.value.length", "203 200");
    // One that asks is told of the last of them, and has laid the page out once.
    try expect(page, "String(scrollY)", "0");
    try testing.expectEqual(before + 1, platform.adapter.layoutPasses(browser));
}

test "typing where nobody asks for a place lays nothing out" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(nothing);
}
