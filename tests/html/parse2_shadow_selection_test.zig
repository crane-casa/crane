//! What the page hears of what its user selects in a shadow tree (GitHub #1294): the place of the host, by getSelection() and its range, and
//! never a node in the tree, which a closed one keeps to itself. The text is the selected one, getComposedRanges() has the ends for who has the
//! root, and typing and deleting go on where the selection is. A range that the page put into a tree itself is shown as it put it.
//!
//! The answers are Chrome 160's (wpt-results/lanes/parse2/evidence/selection-in-shadow-chrome-firefox-crane.txt); Safari does so too, and
//! Firefox 162 names the nodes.
const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const html = @import("html");
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

const user_input = html.user_input;
const pointer_point = html.pointer_point;

const markup =
    \\document.head.innerHTML = '<style>* { margin: 0 } body { font: 10px/20px Ahem } div, p { display: block }</style>';
    \\document.body.innerHTML = '<p id=before>before it</p><div id=closed></div><div id=open></div><p id=after>after it</p>';
    \\globalThis.roots = {}; for (const mode of ['closed', 'open']) { roots[mode] = document.getElementById(mode).attachShadow({ mode }); roots[mode].innerHTML = '<style>* { margin: 0 }</style><p>one two three</p><p contenteditable>four five</p><input value="six">'; }
    \\const name = n => !n ? 'null' : n.nodeType === 3 ? n.data : n.nodeType === 11 ? '#root' : '<' + n.localName + '>';
    \\globalThis.selects = () => { const s = getSelection(), r = s.getRangeAt(0); return [name(s.anchorNode) + ' ' + s.anchorOffset, name(s.focusNode) + ' ' + s.focusOffset, s.isCollapsed ? 'collapsed' : 'open', s.type, s.direction, name(r.startContainer) + ' ' + r.startOffset + ' ' + name(r.endContainer) + ' ' + r.endOffset + (r === s.getRangeAt(0) ? '' : ' another'), s.toString()].join(', ') + '; ' + s.getComposedRanges({ shadowRoots: Object.values(roots) }).map(r => name(r.startContainer) + ' ' + r.startOffset + ' ' + name(r.endContainer) + ' ' + r.endOffset); };
    \\globalThis.where = (mode, i, letters) => { const r = roots[mode].querySelectorAll('p, input')[i].getBoundingClientRect(); return (r.x + letters * 10 + 1) + ' ' + (r.y + 10); };
;

const Hand = struct {
    page: helpers.Page,
    mouse: user_input.Pointer = .{ .stays = true },

    fn goTo(self: *Hand, tree: []const u8, i: usize, letters: usize) !void {
        var buffer: [64]u8 = undefined;
        const found = try self.page.evaluate(try std.fmt.bufPrint(&buffer, "where('{s}', {d}, {d})", .{ tree, i, letters }));
        defer testing.allocator.free(found);
        var parts = std.mem.splitScalar(u8, found, ' ');
        const point: pointer_point.Point = .{ .x = try std.fmt.parseFloat(f64, parts.next().?), .y = try std.fmt.parseFloat(f64, parts.next().?) };
        const top = (self.page.browser.current_context orelse return error.NoPage).document_instance orelse return error.NoDocument;
        self.mouse.place(.{ .origin = .of((try interfaces.Document.get_documentElement(top)).?), .x = point.x, .y = point.y, .from_viewport = true });
        user_input.pointerMove(&self.mouse, pointer_point.elementAt(top, point) orelse return error.NothingThere, .{});
    }

    fn drag(self: *Hand, tree: []const u8, i: usize, from: usize, to: usize) !void {
        try self.goTo(tree, i, from);
        user_input.pointerDown(&self.mouse, 0, .{});
        if (from != to) try self.goTo(tree, i, to);
        user_input.pointerUp(&self.mouse, 0, .{});
        try self.page.settle();
    }

    fn expect(self: *Hand, source: []const u8, expected: []const u8) !void {
        errdefer std.debug.print("{s}\n", .{source});
        const got = try self.page.evaluate(source);
        defer testing.allocator.free(got);
        try testing.expectEqualStrings(expected, got);
    }
};

fn selections() !void {
    var hand: Hand = .{ .page = try helpers.Page.open() };
    defer hand.page.close();
    defer user_input.pointerGone(&hand.mouse);
    try hand.page.run(markup);
    for ([_][2][]const u8{ .{ "closed", "1" }, .{ "open", "2" } }) |tree| {
        errdefer std.debug.print("{s}\n", .{tree[0]});
        var buffer: [512]u8 = undefined;
        const shown = struct {
            fn at(to: []u8, place: []const u8, comptime rest: []const u8, args: anytype) ![]const u8 {
                return std.fmt.bufPrint(to, "<body> {s}, <body> {s}, collapsed, " ++ rest, .{ place, place } ++ args);
            }
        }.at;
        try hand.drag(tree[0], 0, 3, 3);
        try hand.expect("selects()", try shown(&buffer, tree[1], "Caret, none, <body> {s} <body> {s}, ; one two three 3 one two three 3", .{ tree[1], tree[1] }));
        try hand.drag(tree[0], 0, 0, 7);
        try hand.expect("selects()", try shown(&buffer, tree[1], "Range, forward, <body> {s} <body> {s}, one two; one two three 0 one two three 7", .{ tree[1], tree[1] }));
        try hand.expect("getSelection().deleteFromDocument(), roots.open.querySelector('p').textContent + '|' + roots.closed.querySelector('p').textContent", if (tree[0][0] == 'c') "one two three| three" else " three| three");
        try hand.drag(tree[0], 1, 3, 3);
        try hand.expect("selects()", try shown(&buffer, tree[1], "Caret, none, <body> {s} <body> {s}, ; four five 3 four five 3", .{ tree[1], tree[1] }));
        try hand.expect("document.execCommand('insertText', false, 'X'), selects()", try shown(&buffer, tree[1], "Caret, none, <body> {s} <body> {s}, ; fouXr five 4 fouXr five 4", .{ tree[1], tree[1] }));
        try hand.expect("getSelection().modify('extend', 'forward', 'character'), selects()", try shown(&buffer, tree[1], "Range, forward, <body> {s} <body> {s}, r; fouXr five 4 fouXr five 5", .{ tree[1], tree[1] }));
        try hand.expect("getSelection().collapseToEnd(), selects()", try shown(&buffer, tree[1], "Caret, none, <body> {s} <body> {s}, ; fouXr five 5 fouXr five 5", .{ tree[1], tree[1] }));
        // A field in the tree, which has a selection of its own.
        try hand.drag(tree[0], 2, 1, 1);
        try hand.expect("getSelection().anchorNode.localName + ' ' + getSelection().anchorOffset + ' ' + getSelection().rangeCount", if (tree[0][0] == 'c') "body 1 1" else "body 2 1");
    }
}

fn pages() !void {
    var hand: Hand = .{ .page = try helpers.Page.open() };
    defer hand.page.close();
    defer user_input.pointerGone(&hand.mouse);
    try hand.page.run(markup);
    // The host's place is where it is now.
    try hand.drag("closed", 1, 3, 3);
    try hand.expect("before.before(document.createElement('i')), selects()", "<body> 2, <body> 2, collapsed, Caret, none, <body> 2 <body> 2, ; four five 3 four five 3");
    // (An element right before the host moves no range that stands there.)
    try hand.expect("document.getElementById('closed').before(document.createElement('b')), selects()", "<body> 3, <body> 3, collapsed, Caret, none, <body> 3 <body> 3, ; four five 3 four five 3");
    // The page goes on from what it was told.
    try hand.expect("globalThis.kept = getSelection().getRangeAt(0), kept.setEnd(after.firstChild, 3), selects().split(', ').slice(0, 6).join(', ') + ', ' + (kept === getSelection().getRangeAt(0))", "<body> 3, after it 3, open, Range, forward, <body> 3 after it 3, true");
    try hand.drag("closed", 1, 3, 3);
    try hand.expect("getSelection().extend(after.firstChild, 2), getSelection().anchorNode.data + ' ' + getSelection().anchorOffset + ', ' + getSelection().focusNode.data + ' ' + getSelection().focusOffset", "after it 2, after it 2");
    try hand.drag("closed", 1, 3, 3);
    try hand.expect("getSelection().removeRange(getSelection().getRangeAt(0)), getSelection().rangeCount + getSelection().type", "0None");
    // What it puts into a tree is its own.
    try hand.expect("getSelection().collapse(roots.closed.querySelector('p').firstChild, 3), selects()", "one two three 3, one two three 3, collapsed, Caret, none, one two three 3 one two three 3, ; one two three 3 one two three 3");
    // Its host has left the page, and what is in it is nowhere.
    try hand.drag("closed", 1, 3, 3);
    try hand.expect("document.getElementById('closed').remove(), selects()", "<body> 3, <body> 3, collapsed, Caret, none, <body> 3 <body> 3, ; <body> 3 <body> 3");
}

test "what the user selects in a shadow tree is at its host for the page" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(selections);
}

test "a page goes on from what it is told of a selection in a shadow tree, and has what it put there itself" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(pages);
}
