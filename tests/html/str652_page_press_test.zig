//! What a press on the text of a page and of an editing host does to the caret and to what is selected (GitHub #1143): it gave the
//! host the focus and no caret, so that what a client typed after a click on a text that it writes in was lost.
//!
//! The rows are Chrome for Testing 160.0.8195.19's and Firefox 162's on Linux, which agree but where a row says so
//! (wpt-results/lanes/str652/richtext-evidence/pagepresses.txt), for letters of 10 pixels.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const html = @import("html");
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

const user_input = html.user_input;
const pointer_point = html.pointer_point;

/// sel(): what is selected, a Text node by what is in it. where(): a point from the corner of an element. since(): what the page heard.
const markup =
    \\document.head.innerHTML = '<style>* { margin: 0 } body { font: 10px/20px Ahem } div, p { width: 300px }</style>';
    \\document.body.innerHTML = `<div id=e contenteditable>one <b>two</b> three</div>
    \\<div id=wraps contenteditable>aaaa bbbb cccc dddd eeee ffff gggg hhhh iiii jjjj</div>
    \\<div id=blocks contenteditable style="height: 100px"><p>first line</p><p><br></p><p>third</p></div>
    \\<div id=pad contenteditable style="padding: 20px">in it</div>
    \\<div id=image contenteditable>ab<img src="data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7" width=40 height=20>cd</div>
    \\<p id=text>some words of a page, <a id=link href=#x>a link</a> and <i id=i>more</i> words</p>
    \\<p id=none style="user-select: none">nothing <b>here</b></p>
    \\<p id=button><button id=b style="font: inherit; border: 0; padding: 0">press me</button> beside</p>
    \\<ul id=list style="padding-left: 40px"><li id=li>an item</li></ul>
    \\<div id=nested contenteditable>out <span contenteditable=false>island</span> side</div>
    \\<p id=pieces>be<b>ca</b>use <i>it</i>'s so</p>`;
    \\globalThis.name_ = n => !n ? 'null' : n.nodeType === 3 ? '"' + n.data.slice(0, 10) + '"' : '<' + n.localName + (n.id ? ' ' + n.id : '') + '>';
    \\globalThis.sel = () => { const s = getSelection(); return s.rangeCount ? name_(s.anchorNode) + ' ' + s.anchorOffset + (s.isCollapsed ? '' : ' to ' + name_(s.focusNode) + ' ' + s.focusOffset) : 'nothing'; };
    \\globalThis.where = (id, x, y) => { const r = document.getElementById(id).getBoundingClientRect(); return (r.x + x) + ' ' + (r.y + y); };
    \\globalThis.reset = () => { document.onmousedown = document.onselectstart = null; getSelection().removeAllRanges(); document.activeElement.blur(); };
    \\globalThis.heard = []; for (const type of ['mousedown', 'focusin', 'selectstart', 'mouseup', 'click', 'dblclick']) document.addEventListener(type, () => heard.push(type));
    \\globalThis.since = () => heard.splice(0).join(' ');
;

const Hand = struct {
    page: helpers.Page,
    mouse: user_input.Pointer = .{},

    fn open() !Hand {
        const self: Hand = .{ .page = try helpers.Page.open() };
        errdefer self.page.close();
        try self.page.run(markup);
        return self;
    }

    fn document(self: *const Hand) !*runtime.Instance {
        return (self.page.browser.current_context orelse return error.NoPage).document_instance orelse error.NoDocument;
    }

    const Place = struct { []const u8, f64, f64 };

    fn move(self: *Hand, to: Place) !void {
        var buffer: [128]u8 = undefined;
        const found = try self.page.evaluate(try std.fmt.bufPrint(&buffer, "where('{s}', {d}, {d})", to));
        defer testing.allocator.free(found);
        var parts = std.mem.splitScalar(u8, found, ' ');
        const x = try std.fmt.parseFloat(f64, parts.next().?);
        const y = try std.fmt.parseFloat(f64, parts.next().?);
        const top = try self.document();
        self.mouse.place(.{ .origin = .of((try interfaces.Document.get_documentElement(top)).?), .x = x, .y = y, .from_viewport = true });
        user_input.pointerMove(&self.mouse, pointer_point.elementAt(top, .{ .x = x, .y = y }) orelse return error.NothingThere, .{});
    }

    /// `count` presses of `button` at one place, the last one held down.
    fn press(self: *Hand, at: Place, count: u32, button: u3, modifiers: user_input.Modifiers) !void {
        try self.move(at);
        for (1..count + 1) |n| {
            self.mouse.click_count = @intCast(n);
            user_input.pointerDown(&self.mouse, button, modifiers);
            if (n != count) user_input.pointerUp(&self.mouse, button, modifiers);
        }
    }

    fn release(self: *Hand, button: u3) void {
        user_input.pointerUp(&self.mouse, button, .{});
    }

    fn click(self: *Hand, at: Place) !void {
        try self.press(at, 1, 0, .{});
        self.release(0);
    }

    fn write(self: *Hand, letter: []const u8) !void {
        var keyboard: user_input.Keyboard = .{};
        const key: user_input.Key = .{ .key = letter, .code = "KeyX", .text = letter };
        user_input.keyDown(&keyboard, try self.document(), key, .{});
        user_input.keyUp(&keyboard, try self.document(), key, .{});
    }

    fn expect(self: *const Hand, source: []const u8, expected: []const u8) !void {
        errdefer std.debug.print("{s}\n", .{source});
        const got = try self.page.evaluate(source);
        defer testing.allocator.free(got);
        try testing.expectEqualStrings(expected, got);
    }
};

const Row = struct { Hand.Place, []const u8 };

const caret_rows = [_]Row{
    .{ .{ "e", 13, 10 }, "\"one \" 1" },
    .{ .{ "e", 53, 10 }, "\"two\" 1" },
    // What is under the pointer (Firefox; in Chrome the end of the text before it).
    .{ .{ "e", 41, 10 }, "\"two\" 0" },
    .{ .{ "e", 69, 10 }, "\"two\" 3" },
    .{ .{ "e", 93, 10 }, "\" three\" 2" },
    .{ .{ "e", 250, 10 }, "\" three\" 6" },
    .{ .{ "wraps", 33, 30 }, "\"aaaa bbbb \" 33" },
    // The space that a line wraps at is on none (Chrome; Firefox has the caret after it).
    .{ .{ "wraps", 296, 10 }, "\"aaaa bbbb \" 29" },
    .{ .{ "blocks", 23, 10 }, "\"first line\" 2" },
    .{ .{ "blocks", 23, 30 }, "<p> 0" },
    .{ .{ "blocks", 23, 50 }, "\"third\" 2" },
    // Under the last line the text ends.
    .{ .{ "blocks", 23, 80 }, "\"third\" 5" },
    .{ .{ "blocks", 250, 80 }, "\"third\" 5" },
    .{ .{ "pad", 10, 5 }, "\"in it\" 0" },
    .{ .{ "pad", 10, 30 }, "\"in it\" 0" },
    .{ .{ "image", 72, 10 }, "\"cd\" 1" },
    .{ .{ "nested", 62, 10 }, "\"island\" 2" },
    .{ .{ "text", 63, 10 }, "\"some words\" 6" },
    // Beside the paragraph, on the body.
    .{ .{ "text", 400, 10 }, "\"a link\" 6" },
    .{ .{ "none", 33, 10 }, "nothing" },
    .{ .{ "none", 93, 10 }, "nothing" },
    .{ .{ "b", 23, 10 }, "nothing" },
    .{ .{ "button", 143, 10 }, "\" beside\" 6" },
    .{ .{ "li", 33, 10 }, "\"an item\" 3" },
    .{ .{ "li", -20, 10 }, "\"an item\" 0" },
};

fn carets() !void {
    var hand = try Hand.open();
    defer hand.page.close();
    for (caret_rows) |row| {
        errdefer std.debug.print("at {s} {d}, {d}\n", row[0]);
        try hand.page.run("reset()");
        try hand.click(row[0]);
        try hand.expect("sel()", row[1]);
        // The second button takes the caret there too.
        try hand.page.run("reset()");
        try hand.press(row[0], 1, 2, .{});
        hand.release(2);
        try hand.expect("sel()", row[1]);
    }
    // What is typed goes there.
    try hand.page.run("reset()");
    try hand.click(.{ "e", 53, 10 });
    try hand.write("X");
    try hand.expect("e.innerHTML", "one <b>tXwo</b> three");
    try hand.click(.{ "blocks", 250, 80 });
    try hand.write("X");
    try hand.expect("blocks.innerHTML", "<p>first line</p><p><br></p><p>thirdX</p>");
    try hand.click(.{ "blocks", 23, 30 });
    try hand.write("X");
    try hand.expect("blocks.innerHTML", "<p>first line</p><p>X</p><p>thirdX</p>");
}

test "a press on a text puts the caret at the letter that is nearest, and what is typed goes there" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(carets);
}

const Pressed = struct { Hand.Place, u32, ?Hand.Place, []const u8, ?[]const u8 };

const selected_rows = [_]Pressed{
    .{ .{ "e", 53, 10 }, 2, null, "\"two\" 0 to \"two\" 3", "two" },
    .{ .{ "text", 63, 10 }, 2, null, "\"some words\" 5 to \"some words\" 10", "words" },
    // The space that is there (Chrome; Firefox takes the word before it).
    .{ .{ "text", 42, 10 }, 2, null, "\"some words\" 4 to \"some words\" 5", " " },
    // Behind a line that wraps the last word of it (Firefox; Chrome the space there).
    .{ .{ "wraps", 296, 10 }, 2, null, "\"aaaa bbbb \" 25 to \"aaaa bbbb \" 29", "ffff" },
    // A word goes on in the next element.
    .{ .{ "pieces", 33, 10 }, 2, null, "\"be\" 0 to \"use \" 3", "because" },
    .{ .{ "pieces", 83, 10 }, 2, null, "\"it\" 0 to \"'s so\" 2", "it's" },
    // The paragraph (Firefox; in Chrome up to the start of the next one).
    .{ .{ "e", 53, 10 }, 3, null, "\"one \" 0 to \" three\" 6", "one two three" },
    .{ .{ "wraps", 63, 10 }, 3, null, "\"aaaa bbbb \" 0 to \"aaaa bbbb \" 49", "aaaa bbbb cccc dddd eeee ffff gggg hhhh iiii jjjj" },
    .{ .{ "blocks", 23, 10 }, 3, null, "\"first line\" 0 to \"first line\" 10", "first line" },
    .{ .{ "blocks", 23, 50 }, 3, null, "\"third\" 0 to \"third\" 5", "third" },
    .{ .{ "text", 63, 10 }, 3, null, "\"some words\" 0 to \" words\" 6", "some words of a page, a link and more words" },
    .{ .{ "li", 33, 10 }, 3, null, "\"an item\" 0 to \"an item\" 7", "an item" },
    // A drag.
    .{ .{ "e", 13, 10 }, 1, .{ "e", 93, 10 }, "\"one \" 1 to \" three\" 2", "ne two t" },
    .{ .{ "e", 93, 10 }, 1, .{ "e", 13, 10 }, "\" three\" 2 to \"one \" 1", "ne two t" },
    .{ .{ "text", 13, 10 }, 1, .{ "text", 123, 10 }, "\"some words\" 1 to \"some words\" 12", "ome words o" },
    .{ .{ "text", 63, 10 }, 2, .{ "text", 123, 10 }, "\"some words\" 5 to \"some words\" 13", "words of" },
    .{ .{ "text", 123, 10 }, 2, .{ "text", 63, 10 }, "\"some words\" 13 to \"some words\" 5", "words of" },
    .{ .{ "blocks", 23, 10 }, 1, .{ "blocks", 33, 50 }, "\"first line\" 2 to \"third\" 3", null },
    // Not from what is no text of the page, nor from a link, which would be dragged.
    .{ .{ "none", 13, 10 }, 1, .{ "none", 63, 10 }, "nothing", "" },
    .{ .{ "none", 13, 10 }, 2, null, "nothing", "" },
    .{ .{ "b", 13, 10 }, 1, .{ "button", 123, 10 }, "nothing", "" },
    .{ .{ "b", 13, 10 }, 2, null, "nothing", "" },
};

fn selections() !void {
    var hand = try Hand.open();
    defer hand.page.close();
    for (selected_rows) |row| {
        errdefer std.debug.print("{d} presses at {s} {d}, {d}\n", .{ row[1], row[0][0], row[0][1], row[0][2] });
        try hand.page.run("reset()");
        try hand.press(row[0], row[1], 0, .{});
        if (row[2]) |to| {
            try hand.move(.{ row[0][0], (row[0][1] + to[1]) / 2, row[0][2] });
            try hand.move(to);
        }
        try hand.expect("sel()", row[3]);
        hand.release(0);
        // The pointer goes on without the button, and what is selected stays.
        try hand.move(.{ "text", 100, 10 });
        try hand.expect("sel()", row[3]);
        if (row[4]) |text| try hand.expect("getSelection().toString()", text);
    }
    // With Shift what is selected goes on from where it began.
    try hand.page.run("reset()");
    try hand.click(.{ "text", 23, 10 });
    try hand.press(.{ "text", 123, 10 }, 1, 0, .{ .shift = true });
    hand.release(0);
    try hand.expect("sel()", "\"some words\" 2 to \"some words\" 12");
    // A press in what is selected leaves it until the button is up, and has its caret there then.
    try hand.press(.{ "text", 63, 10 }, 1, 0, .{});
    try hand.expect("sel()", "\"some words\" 2 to \"some words\" 12");
    hand.release(0);
    try hand.expect("sel()", "\"some words\" 6");
}

test "a second press on a text selects the word, a third the paragraph, and a drag what it goes over" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(selections);
}

fn whatThePageSays() !void {
    var hand = try Hand.open();
    defer hand.page.close();
    // selectstart, before the selection is another one (Selection API; Firefox fires it for a range alone).
    try hand.page.run("reset(); since()");
    try hand.click(.{ "e", 13, 10 });
    try hand.expect("since()", "mousedown focusin selectstart mouseup click");
    // A press that is canceled is the page's.
    try hand.page.run("reset(); document.onmousedown = e => e.preventDefault()");
    try hand.click(.{ "e", 13, 10 });
    try hand.expect("sel() + ' ' + document.activeElement.nodeName", "nothing BODY");
    try hand.press(.{ "text", 63, 10 }, 2, 0, .{});
    hand.release(0);
    try hand.expect("sel()", "nothing");
    // A selectstart that is canceled leaves what is selected as it is.
    try hand.page.run("reset(); document.onselectstart = e => e.preventDefault()");
    try hand.press(.{ "text", 63, 10 }, 2, 0, .{});
    hand.release(0);
    try hand.expect("sel()", "nothing");
    try hand.press(.{ "text", 13, 10 }, 1, 0, .{});
    try hand.move(.{ "text", 123, 10 });
    hand.release(0);
    try hand.expect("sel()", "nothing");
}

test "a page may keep a press and a selection for itself" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(whatThePageSays);
}

fn atAPoint() !void {
    var hand = try Hand.open();
    defer hand.page.close();
    try hand.page.run(
        \\globalThis.at = (id, x, y) => { const p = where(id, x, y).split(' ').map(Number), a = document.caretPositionFromPoint(...p), r = document.caretRangeFromPoint(...p); return (a ? name_(a.offsetNode) + ' ' + a.offset : 'null') + (r ? r.collapsed && r.startContainer === a.offsetNode && r.startOffset === a.offset ? '' : ' other' : a ? ' null' : ''); };
    );
    for (caret_rows) |row| {
        if (row[1][0] == 'n') continue;
        errdefer std.debug.print("at {s} {d}, {d}\n", row[0]);
        var buffer: [128]u8 = undefined;
        try hand.expect(try std.fmt.bufPrint(&buffer, "at('{s}', {d}, {d})", row[0]), row[1]);
    }
    // Not only in what a user may select.
    try hand.expect("at('none', 33, 10)", "\"nothing \" 3");
    try hand.expect("at('b', 23, 10)", "\"press me\" 2");
    // Beside an image the child that it is.
    try hand.expect("at('image', 30, 10)", "<div image> 1");
    try hand.expect("at('image', 55, 10)", "<div image> 2");
    // ... and so of what else no place is in. A canvas has it in itself. The very middle is before it, where a client clicks.
    inline for (.{ .{ "img", "<div image> 1" }, .{ "video", "<div image> 1" }, .{ "iframe", "<div image> 1" }, .{ "progress", "<div image> 1" }, .{ "canvas", "<canvas> 0" } }) |row| {
        errdefer std.debug.print("over {s}\n", .{row[0]});
        try hand.page.run("image.children[0].replaceWith(Object.assign(document.createElement('" ++ row[0] ++ "'), { style: 'width: 40px; height: 20px; border: 0' }))");
        try hand.expect("at('image', 40, 10)", row[1]);
    }
    try hand.expect("String(document.caretPositionFromPoint(-5, 10))", "null");
    try hand.expect("String(document.caretRangeFromPoint(-5, 10))", "null");
}

test "caretPositionFromPoint() and caretRangeFromPoint() say where a press would put the caret" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(atAPoint);
}
