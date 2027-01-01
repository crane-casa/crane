//! A selection that begins in one shadow tree and ends in another (Selection API 3; GitHub #2106). A live range is of one tree: `getRangeAt()` answers one that is collapsed at the later end, as `setStart()` and
//! `setEnd()` make it, and `getComposedRanges()` both ends, which stay where they are while nodes around them come and go.
//!
//! The rows are in sel667_selection_of_trees.js, which a browser runs as it stands.
const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const interfaces = @import("interfaces");
const platform = @import("platform");
const runtime = @import("runtime");
const helpers = @import("edges_node_holders_helpers.zig");

fn answers(source: []const u8, expected: []const u8) !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(@embedFile("sel667_selection_of_trees.js"));
    const answer = try page.evaluate(source);
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings(expected, answer);
}

fn set() !void {
    try answers("ends(['t1', 3, 't2', 3], ['t2', 3, 't1', 3], ['a', 1, 't1', 3], ['t1', 3, 'a', 1], ['t1', 3, 'c', 2], ['c', 2, 't1', 3], ['t1', 3, 't3', 2], ['t3', 2, 't2', 1], ['a', 1, 'r2', 2], ['h1', 0, 't1', 2], ['t1', 2, 'h1', 1], ['g', 2, 't1', 2], ['t1', 1, 't1', 4])",
        \\t1,3 t2,3: t2,3>t2,3 Range forward t2,3-t2,3 | t1,3-t2,3 | w,1-w,4 | "er1\nBravo\ninn"
        \\t2,3 t1,3: t2,3>t2,3 Range backward t2,3-t2,3 | t1,3-t2,3 | w,1-w,4 | "er1\nBravo\ninn"
        \\a,1 t1,3: t1,3>t1,3 Range forward t1,3-t1,3 | a,1-t1,3 | a,1-w,2 | "lpha\ninn"
        \\t1,3 a,1: t1,3>t1,3 Range backward t1,3-t1,3 | a,1-t1,3 | a,1-w,2 | "lpha\ninn"
        \\t1,3 c,2: c,2>c,2 Range forward c,2-c,2 | t1,3-c,2 | w,1-c,2 | "er1\nBravo\n\nCh"
        \\c,2 t1,3: c,2>c,2 Range backward c,2-c,2 | t1,3-c,2 | w,1-c,2 | "er1\nBravo\n\nCh"
        \\t1,3 t3,2: t3,2>t3,2 Range forward t3,2-t3,2 | t1,3-t3,2 | w,1-w,4 | "er1\nBravo\ninner2\nde"
        \\t3,2 t2,1: t3,2>t3,2 Range backward t3,2-t3,2 | t2,1-t3,2 | w,3-w,4 | "nner2\nde"
        \\a,1 r2,2: r2,2>r2,2 Range forward r2,2-r2,2 | a,1-r2,2 | a,1-w,4 | "lpha\n\nBravo\ninner2"
        \\h1,0 t1,2: t1,2>t1,2 Range forward t1,2-t1,2 | h1,0-t1,2 | h1,0-w,2 | "in"
        \\t1,2 h1,1: h1,1>h1,1 Range forward h1,1-h1,1 | t1,2-h1,1 | w,1-h1,1 | "ner1"
        \\g,2 t1,2: g,2>g,2 Range backward g,2-g,2 | t1,2-g,2 | w,1-g,2 | "ner1"
        \\t1,1 t1,4: t1,1>t1,4 Range forward t1,1-t1,4 | t1,1-t1,4 | w,1-w,2 | "nne"
    );
}

test "a selection over two trees has both of its ends, and a range that is collapsed at the later one" {
    try helpers.onFreshThread(set);
}

fn moved() !void {
    try answers(
        \\changed({
        \\  'text before': () => o.t1.insertData(0, 'XX'),
        \\  'text in the end': () => o.t2.insertData(0, 'YY'),
        \\  'the first text goes': () => o.t1.remove(),
        \\  'the last text goes': () => o.t2.remove(),
        \\  'the first tree is emptied': () => { o.r1.innerHTML = ''; },
        \\  'the first host goes': () => o.h1.remove(),
        \\  'the last host goes': () => o.h2.remove(),
        \\  'the last host comes back': () => o.h2.replaceWith(o.h2),
        \\  'a node before': () => o.w.prepend('q'),
        \\  'all goes': () => { o.w.textContent = 'x'; },
        \\  'the last text is split': () => o.t2.splitText(1),
        \\  'setEnd': () => sel.getRangeAt(0).setEnd(o.c, 2),
        \\  'setStart': () => sel.getRangeAt(0).setStart(o.a, 2),
        \\  'setEnd before it': () => sel.getRangeAt(0).setEnd(o.a, 2),
        \\  'collapse': () => sel.getRangeAt(0).collapse(true),
        \\  'collapseToStart': () => sel.collapseToStart(),
        \\  'deleteFromDocument': () => sel.deleteFromDocument(),
        \\  'extend': () => sel.extend(o.c, 1),
        \\  'move': () => sel.modify('move', 'backward', 'character'),
        \\  'removeRange': () => sel.removeRange(sel.getRangeAt(0)),
        \\})
    ,
        \\text before: t2,3>t2,3 Range forward t2,3-t2,3 | t1,5-t2,3 | w,1-w,4 | "er1\nBravo\ninn"
        \\text in the end: t2,5>t2,5 Range forward t2,5-t2,5 | t1,3-t2,5 | w,1-w,4 | "er1\nBravo\nYYinn"
        \\the first text goes: t2,3>t2,3 Range forward t2,3-t2,3 | I,0-t2,3 | w,1-w,4 | "Bravo\ninn"
        \\the last text goes: B,0>B,0 Range forward B,0-B,0 | t1,3-B,0 | w,1-w,4 | "er1\nBravo"
        \\the first tree is emptied: t2,3>t2,3 Range forward t2,3-t2,3 | r1,0-t2,3 | w,1-w,4 | "Bravo\ninn"
        \\the first host goes: t2,3>t2,3 Range forward t2,3-t2,3 | w,1-t2,3 | w,1-w,3 | "Bravo\ninn"
        \\the last host goes: null>null None none none | t1,3-w,3 | w,1-w,3 | "er1\nBravo"
        \\the last host comes back: null>null None none none | t1,3-w,3 | w,1-w,3 | "er1\nBravo"
        \\a node before: t2,3>t2,3 Range forward t2,3-t2,3 | t1,3-t2,3 | w,2-w,5 | "er1\nBravo\ninn"
        \\all goes: null>null None none none | w,0-w,0 | w,0-w,0 | ""
        \\the last text is split: #textnner2,2>#textnner2,2 Range forward #textnner2,2-#textnner2,2 | t1,3-#textnner2,2 | w,1-w,4 | "er1\nBravo\ninn"
        \\setEnd: c,2>c,2 Range forward c,2-c,2 | t1,3-c,2 | w,1-c,2 | "er1\nBravo\n\nCh"
        \\setStart: a,2>a,2 Range forward a,2-a,2 | a,2-t2,3 | a,2-w,4 | "pha\n\nBravo\ninn"
        \\setEnd before it: a,2>a,2 Caret none a,2-a,2 | a,2-a,2 | a,2-a,2 | ""
        \\collapse: t2,3>t2,3 Caret none t2,3-t2,3 | t2,3-t2,3 | w,3-w,4 | ""
        \\collapseToStart: t2,3>t2,3 Caret none t2,3-t2,3 | t2,3-t2,3 | w,3-w,4 | ""
        \\deleteFromDocument: t2,3>t2,3 Range forward t2,3-t2,3 | t1,3-t2,3 | w,1-w,4 | "er1\nBravo\ninn"
        \\extend: c,1>c,1 Caret none c,1-c,1 | c,1-c,1 | c,1-c,1 | ""
        \\move: t1,3>t1,3 Caret none t1,3-t1,3 | t1,3-t1,3 | w,1-w,2 | ""
        \\removeRange: null>null None none none | none | none | ""
    );
}

test "the ends of a selection over two trees stay where they are as nodes come and go, and a host that goes leaves its place" {
    try helpers.onFreshThread(moved);
}

fn ofUser() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(@embedFile("sel667_selection_of_trees.js"));
    try page.run("make(); let told = 0; document.addEventListener('selectionchange', () => told++);");
    const document = (page.browser.current_context orelse return error.NoPage).document_instance orelse return error.NoDocument;
    const selection = (try interfaces.Document.call_getSelection(document)) orelse return error.NoSelection;
    const first = try inTreeOf(document, "h1");
    const other = try inTreeOf(document, "b");
    var said: std.ArrayList(u8) = .empty;
    defer said.deinit(testing.allocator);
    for ([_][2]dom.selection.End{
        .{ .{ .node = first, .offset = 3 }, .{ .node = other, .offset = 2 } },
        .{ .{ .node = other, .offset = 2 }, .{ .node = first, .offset = 3 } },
    }) |ends| {
        try dom.selection.setEnds(selection, ends[0], ends[1]);
        try page.settle();
        const answer = try page.evaluate("`${state()} told ${told}`");
        defer testing.allocator.free(answer);
        try said.print(testing.allocator, "{s}\n", .{answer});
    }
    // From the one tree the user goes on into the other.
    try dom.selection.collapse(selection, other, 1);
    try dom.selection.extend(selection, first, 2);
    const ends = dom.selection.endsOf(selection) orelse return error.NothingSelected;
    try testing.expect(ends.anchor.node == other and ends.focus.node == first and dom.selection.rangeOf(selection) == null);
    const answer = try page.evaluate("state()");
    defer testing.allocator.free(answer);
    try said.print(testing.allocator, "{s}", .{answer});
    try testing.expectEqualStrings(
        \\w,1>b,2 Range forward w,1-b,2 | t1,3-b,2 | w,1-b,2 | "er1\nBr" told 1
        \\b,2>w,1 Range backward w,1-b,2 | t1,3-b,2 | w,1-b,2 | "er1\nBr" told 2
        \\b,1>w,1 Range backward w,1-b,1 | t1,2-b,1 | w,1-b,1 | "ner1\nB"
    , said.items);
}

/// The first text in the shadow tree of element `id`, or in the element itself.
fn inTreeOf(document: *runtime.Instance, id: []const u8) !*runtime.Instance {
    const element = (try interfaces.Document.call_getElementById(document, .initInterned(id))) orelse return error.NoElement;
    var at: *runtime.Instance = if (dom.shadow_hosts.rootForHost(element)) |root| root else element;
    while (try interfaces.Node.get_firstChild(at)) |child| at = child;
    return at;
}

test "what a user selects over two trees is his, and the page is shown the places of the hosts" {
    try helpers.onFreshThread(ofUser);
}

fn collected() !void {
    try answers(
        \\(() => {
        \\  const gc = () => { TestUtils.gc(); TestUtils.gc(); }, said = [];
        \\  make(); sel.setBaseAndExtent(o.t1, 3, o.t3, 3); gc(); said.push(state());
        \\  o.h1.remove(); gc(); said.push(state());
        \\  o.r2.lastChild.remove(); gc(); said.push(state());
        \\  o.w.textContent = ''; gc(); said.push(state());
        \\  // Nobody keeps the trees that went, and each selection after them is made in new ones.
        \\  for (let i = 0; i < 12; i++) {
        \\    make(); sel.setBaseAndExtent(...[[o.t1, 2, o.t3, 1], [o.t3, 1, o.a, 2], [o.t2, 1, o.t2, 4], [o.r1, 0, o.c, 1]][i % 4]);
        \\    if (i % 3 === 0) gc();
        \\    if (i % 5 === 0) sel.getRangeAt(0).setEnd(o.c, 2); else if (i % 5 === 1) o.h2.remove(); else if (i % 5 === 2) o.w.replaceChildren();
        \\    if (i % 2 === 0) gc();
        \\    String(sel); sel.getComposedRanges();
        \\  }
        \\  return said.join('\n');
        \\})()
    ,
        \\t3,3>t3,3 Range forward t3,3-t3,3 | t1,3-t3,3 | w,1-w,4 | "er1\nBravo\ninner2\ndee"
        \\t3,3>t3,3 Range forward t3,3-t3,3 | w,1-t3,3 | w,1-w,3 | "Bravo\ninner2\ndee"
        \\null>null None none none | w,1-r2,1 | w,1-w,3 | "Bravo\ninner2"
        \\null>null None none none | w,0-w,0 | w,0-w,0 | ""
    );
}

test "the ends of a selection are kept while it has them, and no longer" {
    try helpers.onFreshThread(collected);
}
