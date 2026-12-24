//! What the faces of a page say of themselves is read from their descriptors once, and not in each frame that shows a text or a
//! style that is another (GitHub #1024).
//!
//! CSS Fonts 4, 5.2 finds the face of a character among all the faces of its family by width, style, weight and unicode-range. A
//! font service gives a family one face for each weight and each part of it: 50 to 70 for two families, of which a page uses a
//! handful. Each update that had to see whether a text needs a face read the family, the ranges and the three axes of every face
//! of the document from their text, 13,000 instructions a face, and threw them away.
//!
//! What this file pins:
//! - a frame reads no descriptor of a face that is as it was;
//! - once every face of the page was asked for, a text that is another brings no update;
//! - each way in which a face comes, goes, takes another place or is described otherwise is seen by the next text that needs it: a
//!   Debug build reads all of them again as well, and fails where they are not what is kept.
//!
//! No page here calls requestAnimationFrame().
const std = @import("std");
const testing = std.testing;
const builtin = @import("builtin");
const runtime = @import("runtime");
const dom = @import("dom");
const helpers = @import("edges_node_holders_helpers.zig");
const resource_loading = dom.style.engine.resource_loading;
const DescriptorReads = resource_loading.font_loading.DescriptorReads;

const Page = helpers.Page;

fn documentOf(page: Page) *runtime.Instance {
    return page.browser.current_context.?.document_instance.?;
}

/// How many times the rendering of `page`'s tab was updated.
fn updates(page: Page) !u64 {
    const clocks = page.browser.event_loop.?.frame_clocks.items;
    try testing.expectEqual(@as(usize, 1), clocks.len);
    return clocks[0].frame_number;
}

fn expect(page: Page, source: []const u8, want: []const u8) !void {
    const got = try page.evaluate(source);
    defer testing.allocator.free(got);
    if (std.mem.eql(u8, want, got)) return;
    std.debug.print("{s}\n  answered {s}, not {s}\n", .{ source, got, want });
    return error.TestExpectedEqual;
}

/// `change` in a task of its own, with all that it brings.
fn after(page: Page, change: []const u8) !void {
    var buffer: [1024]u8 = undefined;
    try page.run(try std.fmt.bufPrint(&buffer, "setTimeout(() => {{ {s}; }}, 0);", .{change}));
    try page.settle();
}

/// Three families in three weights, each in six parts, and some texts that use two of the parts.
const service =
    \\globalThis.parts = ['U+0-FF', 'U+400-4FF', 'U+370-3FF', 'U+590-5FF', 'U+600-6FF', 'U+E00-E7F'];
    \\document.head.innerHTML = '<style>' + ['F', 'G', 'H'].flatMap((family) => [400, 600, 700].flatMap((weight) => parts.map((part) =>
    \\  `@font-face { font-family: ${family}; font-weight: ${weight}; src: url(data:font/woff2;base64,AAAA); unicode-range: ${part} }`))).join('')
    \\  + 'body { font-family: F } b { font-family: G; font-weight: 700 }</style>';
    \\document.body.innerHTML = '<p id=line>one</p><p id=other>\u0416</p><b id=bold>three</b>' + '<p>text</p>'.repeat(20);
    \\globalThis.n = 0;
    \\globalThis.asked = () => [...document.fonts].filter((f) => f.status !== 'unloaded').map((f) => f.family + f.weight + ' ' + f.unicodeRange).join('|');
;

fn noneIsReadAgain() !void {
    const page = try Page.open();
    defer page.close();
    try page.run(service);
    try page.settle();
    try expect(page, "asked()", "F400 U+0-FF|F400 U+400-4FF|G700 U+0-FF");
    const scope = runtime.BrowserScope.ofInstance(documentOf(page));
    var read: usize = 0;
    inline for (.{
        "line.firstChild.data = 'data ' + ++n",
        "line.style.color = ++n & 1 ? 'red' : 'blue'",
        "bold.textContent = 'text ' + ++n",
        "document.body.append(Object.assign(document.createElement('i'), { textContent: 'more' }))",
        "other.className = 'c' + ++n; line.firstChild.data = 'data ' + ++n",
        "line.style.fontWeight = ++n & 1 ? '500' : '450'",
    }) |change| {
        const before = DescriptorReads.read(scope);
        for (0..3) |_| try after(page, change);
        const count = DescriptorReads.read(scope) - before;
        if (count != 0) std.debug.print("{d} faces read in three frames: {s}\n", .{ count, change });
        read += count;
    }
    try testing.expectEqual(@as(usize, 0), read);
    // And the script's own questions.
    const before = DescriptorReads.read(scope);
    try expect(page, "[document.fonts.check('12px Nobodys', 'a'), document.fonts.check('700 12px H', 'a'), document.fonts.check('12px F', '\\u05d0')].join()", "true,false,false");
    try testing.expectEqual(before, DescriptorReads.read(scope));
}

test "parse2 faces: a frame reads no descriptor of a face that is as it was" {
    if (builtin.mode != .debug) return error.SkipZigTest;
    try helpers.onFreshThread(noneIsReadAgain);
}

fn nothingLeftToAsk() !void {
    const page = try Page.open();
    defer page.close();
    try page.run(
        \\document.head.innerHTML = '<style>@font-face { font-family: F; src: url(data:font/woff2;base64,AAAA) } @font-face { font-family: G; src: url(data:font/woff2;base64,AAAB) } body { font-family: F } b { font-family: G }</style>';
        \\document.body.innerHTML = '<p id=line>one</p><b>two</b>';
        \\globalThis.asked = () => [...document.fonts].map((f) => +(f.status !== 'unloaded')).join('');
    );
    try page.settle();
    try expect(page, "asked()", "11");
    inline for (.{ "line.firstChild.data = 'data'", "line.textContent = 'text'", "line.append('more')", "document.body.append('text')" }) |change| {
        const before = try updates(page);
        try after(page, change);
        errdefer std.debug.print("after {s}\n", .{change});
        try testing.expectEqual(before, try updates(page));
    }
    // One more face, and a text that needs it.
    try after(page, "document.fonts.add(new FontFace('F', 'url(data:font/woff2;base64,AAAC)', { unicodeRange: 'U+400-4FF' }))");
    try expect(page, "asked()", "110");
    try after(page, "line.textContent = '\\u0416'");
    try expect(page, "asked()", "111");
}

test "parse2 faces: a page whose faces were all asked for is not updated for a text, until another face comes" {
    try helpers.onFreshThread(nothingLeftToAsk);
}

/// A change of the page's faces, a text that comes after it, and which faces were asked for then.
const steps = [_][3][]const u8{
    // A script's face comes, is described otherwise twice, and goes.
    .{ "document.fonts.add(globalThis.own = new FontFace('F', 'url(data:font/woff2;base64,AAAB)', { unicodeRange: 'U+3040-30FF' }))", "\\u0416", "latin,cyrillic" },
    .{ "own.unicodeRange = 'U+4E00-9FFF'", "\\u3042", "latin,cyrillic" },
    .{ "own.unicodeRange = 'U+590-5FF'", "\\u05d0", "latin,cyrillic,own" },
    .{ "document.fonts.add(globalThis.second = new FontFace('G', 'url(data:font/woff2;base64,AAAC)', { unicodeRange: 'U+370-3FF' }))", "a", "latin,cyrillic,own" },
    // Another family's until it is this one's, in any case.
    .{ "second.family = 'f'", "\\u03a9", "latin,cyrillic,own,second" },
    // The later of two that have a character is the text's, until it goes.
    .{ "document.fonts.add(globalThis.third = new FontFace('F', 'url(data:font/woff2;base64,AAAD)', { unicodeRange: 'U+600-6FF' })); document.fonts.add(globalThis.fourth = new FontFace('F', 'url(data:font/woff2;base64,AAAE)', { unicodeRange: 'U+600-6FF' }))", "a", "latin,cyrillic,own,second" },
    .{ "document.fonts.delete(fourth)", "\\u0627", "latin,cyrillic,own,second,third" },
    // Another weight's.
    .{ "document.fonts.add(globalThis.fifth = new FontFace('F', 'url(data:font/woff2;base64,AAAF)', { unicodeRange: 'U+E00-E7F', weight: '900' }))", "\\u0e01", "latin,cyrillic,own,second,third" },
    .{ "fifth.weight = '400'", "\\u0e02", "latin,cyrillic,own,second,third,fifth" },
    // A rule's descriptor, by its style.
    .{ "sheet.cssRules[2].style.unicodeRange = 'U+2200-22FF'", "\\u2200", "latin,cyrillic,greek,own,second,third,fifth" },
    // A rule comes, and one goes.
    .{ "sheet.insertRule('@font-face { font-family: F; src: url(data:font/woff2;base64,AAAG); unicode-range: U+10A0-10FF }', 3); names.splice(3, 0, 'georgian')", "\\u10d0", "latin,cyrillic,greek,georgian,own,second,third,fifth" },
    .{ "sheet.insertRule('@font-face { font-family: F; src: url(data:font/woff2;base64,AAAH); unicode-range: U+530-58F }', 0); names.unshift('armenian'); sheet.insertRule('@font-face { font-family: F; src: url(data:font/woff2;base64,AAAI); unicode-range: U+530-58F }', 1); names.splice(1, 0, 'other')", "a", "latin,cyrillic,greek,georgian,own,second,third,fifth" },
    .{ "sheet.deleteRule(1); names.splice(1, 1)", "\\u0531", "armenian,latin,cyrillic,greek,georgian,own,second,third,fifth" },
    // One that cannot be had is no face of the family: the one before it has the character.
    .{ "document.fonts.add(globalThis.sixth = new FontFace('F', 'url(data:font/woff2;base64,AAAJ)', { unicodeRange: 'U+16A0-16FF' })); document.fonts.add(globalThis.seventh = new FontFace('F', 'local(\"No Such Font At All\")', { unicodeRange: 'U+16A0-16FF' }))", "\\u16a0", "armenian,latin,cyrillic,greek,georgian,own,second,third,fifth,sixth,seventh" },
};

fn eachWay() !void {
    const page = try Page.open();
    defer page.close();
    try page.run(
        \\document.head.innerHTML = '<style>' + ['U+0-7F', 'U+400-4FF', 'U+500-52F'].map((range) => `@font-face { font-family: F; src: url(data:font/woff2;base64,AAAA); unicode-range: ${range} }`).join('') + 'body { font-family: F }</style>';
        \\document.body.innerHTML = '<p id=line>one</p>';
        \\globalThis.sheet = document.styleSheets[0]; globalThis.names = ['latin', 'cyrillic', 'greek'];
        \\// The rules' faces in the order of their rules, then the script's.
        \\globalThis.asked = () => [...document.fonts].map((f, i) => f.status === 'unloaded' ? '' : i < names.length ? names[i] : ['own', 'second', 'third', 'fifth', 'sixth', 'seventh'].find((name) => globalThis[name] === f)).filter(Boolean).join();
    );
    try page.settle();
    try expect(page, "asked()", "latin");
    inline for (steps) |step| {
        errdefer std.debug.print("after {s}\n", .{step[0]});
        try after(page, step[0]);
        try after(page, "line.firstChild.data = '" ++ step[1] ++ "'");
        try page.settle();
        try expect(page, "asked()", step[2]);
        // What was found is what a read of all finds, once more.
        try after(page, "line.firstChild.data += 'a'");
        try expect(page, "asked()", step[2]);
    }
}

test "parse2 faces: a face that comes, goes or is described otherwise is what the next text finds" {
    try helpers.onFreshThread(eachWay);
}
