//! The list that getClientRects() answers (GitHub #968): most pages read its length or
//! one of its boxes, and a DOMRect is made of a box when the page asks for it. It is
//! the same object each time, in the list's realm, for as long as the page has either.
const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const platform = @import("platform");
const Browser = browser_mod.Browser;

const markup =
    \\<!doctype html><style>body { margin: 0 } #box { width: 100px; height: 20px } #lines { font: 10px/10px monospace }</style>
    \\<body><div id=box></div><span id=lines>a<br>b<br>c</span><iframe srcdoc="<!doctype html><p id=p>text</p>"></iframe>
;

const Page = struct {
    browser: *Browser,

    fn open() !Page {
        const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "", .enable_test_utils = true });
        errdefer browser.deinit();
        try browser.navigate("about:blank", .window);
        const context = browser.current_context orelse return error.NoPage;
        try context.loadHTML(markup, .{ .base_url = "https://bst598.test/" });
        const page: Page = .{ .browser = browser };
        for (0..20) |_| _ = try browser.runEventLoopBlocking(5);
        try page.expect(
            \\globalThis.box = document.querySelector('#box'); globalThis.lines = document.querySelector('#lines');
            \\globalThis.count = (e, n) => { let k = 0; for (let i = 0; i < n; i++) k += e.getClientRects().length; return k; };
            \\count(box, 2) + ' ' + count(lines, 2)
        , "2 6");
        return page;
    }

    fn close(self: Page) void {
        self.browser.deinit();
    }

    fn expect(self: Page, source: []const u8, expected: []const u8) !void {
        const context = self.browser.current_context orelse return error.NoPage;
        const got = try context.evaluateScriptToString(source, testing.allocator);
        defer testing.allocator.free(got);
        errdefer std.debug.print("{s}\n", .{source});
        try testing.expectEqualStrings(expected, got);
    }

    /// The platform objects that were made so far.
    fn made(self: Page) usize {
        return self.browser.scope.slab.stats().total_allocated;
    }
};

test "bst598 box lists: a DOMRect is made of the box that a page asks for, and of no other" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try Page.open();
    defer page.close();
    const before = page.made();
    try page.expect("count(lines, 100)", "300");
    // A hundred lists.
    try testing.expectEqual(before + 100, page.made());
    try page.expect("globalThis.list = lines.getClientRects(); String(list[1] === list[1] && list.item(1) === list[1])", "true");
    try testing.expectEqual(before + 102, page.made());
    // An element with no box has a list of nothing.
    try page.expect("const none = document.createElement('p').getClientRects(); none.length + ' ' + none[0] + ' ' + none.item(0)", "0 undefined null");
}

test "bst598 box lists: a list's boxes are the same objects after a collection, and outlive it" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try Page.open();
    defer page.close();
    try page.expect(
        \\globalThis.list = lines.getClientRects(); list[0].own = 'kept'; list[0].x = 5;
        \\globalThis.alone = lines.getClientRects()[2]; alone.own = 'alone';
        \\globalThis.where = [...list].map((r) => r.y); TestUtils.gc(); TestUtils.gc();
        \\list[0].own + ' ' + list[0].x + ' ' + list[1].own + ' ' + alone.own + ' ' + (alone.y === where[2]) + ' ' + (alone.y > list[1].y)
    , "kept 5 undefined alone true true");
    // Each list has boxes of its own, as they are when it is asked for.
    try page.expect(
        \\const again = lines.getClientRects(); lines.style.marginLeft = '7px';
        \\[again[0] === list[0], again[0].x, lines.getClientRects()[0].x, [...list].length, list[3], list.item(3), 3 in list, Object.keys(list).join()].join(' ')
    , "false 0 7 3   false 0,1,2");
    // Thousands of lists of which one box is kept.
    try page.expect(
        \\globalThis.boxes = []; for (let i = 0; i < 3000; i++) { const l = lines.getClientRects(); if (i % 100 === 0) boxes.push(l[i % 3]); }
        \\TestUtils.gc(); String(boxes.every((r, i) => r.y === where[(i * 100) % 3] && r instanceof DOMRect))
    , "true");
}

test "bst598 box lists: a box is of the realm of its list, whoever asks for it" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try Page.open();
    defer page.close();
    try page.expect(
        \\globalThis.frame = document.querySelector('iframe'); const inside = frame.contentWindow, p = frame.contentDocument.querySelector('p');
        \\globalThis.theirs = p.getClientRects(); const item = DOMRectList.prototype.item.call(theirs, 0);
        \\[theirs.length, theirs instanceof inside.DOMRectList, item instanceof inside.DOMRect, item instanceof DOMRect, item === theirs[0]].join(' ')
    , "1 true true false true");
    // The frame goes, and the page still has its list.
    try page.expect("globalThis.more = frame.contentDocument.querySelector('p').getClientRects(); frame.remove(); TestUtils.gc(); 'gone'", "gone");
    for (0..20) |_| _ = try page.browser.runEventLoopBlocking(5);
    try page.expect("let said; try { said = typeof more[0] + ' ' + more.length; } catch (e) { said = e.name; } typeof said", "string");
}
