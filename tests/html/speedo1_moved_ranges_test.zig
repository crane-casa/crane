//! Lane speedo1: "move preserving ranges" (html execcommand/common.zig Edit.movePreservingRanges; execCommand, "Assorted common
//! algorithms") has to do with the ranges that a move can change, and with no other.
//!
//! Its four rules are for an end in the node that is moved or below it, in its old parent and in its new one. Every other end
//! stays where it is, by these rules and by the DOM's own steps for a removal and an insertion. The move wrote both ends of every
//! live range of the document again, each with a call into the engine, and that for every node that a command moves: a page that
//! had made 8,000 ranges and dropped them, as an editor does that makes one at each key, joined two paragraphs in 2.4 ms and not in
//! 0.4 until the next collection. And a step of the DOM, a node that comes or goes or a text that changes, looked at every range for an end in nodes where
//! none ever was (dom/mutation.zig noRangeIn).
const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const engine = @import("engine");
const html = @import("html");
const interfaces = @import("interfaces");
const runtime = @import("runtime");
const helpers = @import("edges_node_holders_helpers.zig");
const own_seeds = @import("own_seeds.zig");

const Page = helpers.Page;
const Edit = html.execcommand.common.Edit;

/// `source` run in the page, which must answer `want`.
fn expect(page: Page, source: []const u8, want: []const u8) !void {
    const got = try page.evaluate(source);
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(want, got);
}

fn othersAreLeftAlone() !void {
    const page = try Page.open();
    defer page.close();
    // A thousand ranges beside the editing host, and one in the host's other paragraph.
    try expect(page,
        \\document.body.innerHTML = '<p id=beside>beside</p><div id=host contenteditable></div>';
        \\globalThis.kept = Array.from({ length: 1000 }, (_, i) => { const r = document.createRange(); r.setStart(i % 2 ? document.body : beside.firstChild, i % 3); return r; });
        \\host.focus();
        \\globalThis.join = () => {
        \\  host.innerHTML = '<p><b>foo</b></p><p><span style="color:red">bar</span></p><p>baz</p>';
        \\  const last = document.createRange(); last.setStart(host.lastChild.firstChild, 1); kept.push(last);
        \\  getSelection().collapse(host.childNodes[1].firstChild.firstChild, 0);
        \\  document.execCommand('delete');
        \\  return host.childNodes.length + ' ' + host.textContent;
        \\};
        \\'made'
    , "made");
    var counts: dom.work_counts.Counts = .{};
    {
        const counting = dom.work_counts.overrideForTest(&counts);
        defer counting.restore();
        try expect(page, "join()", "2 foobarbaz");
    }
    // The selection's range alone is where the command moves nodes.
    if (counts.ranges_rewritten > 20) {
        std.debug.print("one join of two paragraphs wrote the ends of {d} ranges again\n", .{counts.ranges_rewritten});
        return error.OtherRangesRewritten;
    }
    // Nor is one of them asked where it starts and ends: each step goes by it.
    if (counts.live_visits > 100) {
        std.debug.print("one join of two paragraphs asked {d} ranges\n", .{counts.live_visits});
        return error.OtherRangesAsked;
    }
    try expect(page, "String(kept.every((r, i) => i === 1000 ? r.startContainer.data === 'baz' && r.startOffset === 1 : r.startContainer === (i % 2 ? document.body : beside.firstChild) && r.startOffset === i % 3))", "true");
}

test "a command that joins two paragraphs writes to no range beside them" {
    try helpers.onFreshThread(othersAreLeftAlone);
}

/// What a page does to nodes in which no range ever started or ended, each once.
const elsewhere = [_][]const u8{
    "one.appendChild(two.firstChild)",
    "one.insertBefore(two.firstChild, one.firstChild)",
    "one.replaceChild(two.firstChild, one.firstChild)",
    "one.append(document.createElement('b'), 'text')",
    "one.firstChild.remove()",
    "two.remove()",
    "two.replaceWith(one.firstChild)",
    "two.replaceChildren()",
    "two.replaceChildren(...one.childNodes)",
    "two.textContent = 'other'",
    "two.innerHTML = '<i>other</i>'",
    "one.firstChild.data = 'other'",
    "one.firstChild.appendData('other')",
    "one.firstChild.deleteData(0, 1)",
    "one.firstChild.insertData(1, 'x')",
    "one.firstChild.splitText(1)",
    "one.firstChild.splitText(1), one.normalize()",
    "place.insertAdjacentHTML('beforeend', '<p>new <b>one</b></p>')",
    "document.adoptNode(two)",
    "const fragment = document.createDocumentFragment(); fragment.append(...two.childNodes); one.append(fragment)",
};

fn whereNoRangeIs() !void {
    const page = try Page.open();
    defer page.close();
    try expect(page,
        \\document.body.innerHTML = '<p id=beside>beside</p><div id=around></div>';
        \\globalThis.kept = Array.from({ length: 1000 }, (_, i) => { const r = document.createRange(); r.setStart(i % 2 ? beside : beside.firstChild, i % 2); return r; });
        \\globalThis.ready = () => {
        \\  around.innerHTML = '<div id=place><p id=one>one <b>foo</b> <i>two</i></p><p id=two><span>bar</span> three</p></div>';
        \\};
        \\'made'
    , "made");
    var wrong: usize = 0;
    for (elsewhere) |line| {
        try page.run("ready()");
        var counts: dom.work_counts.Counts = .{};
        const counting = dom.work_counts.overrideForTest(&counts);
        defer counting.restore();
        try page.run(line);
        if (counts.live_visits == 0) continue;
        std.debug.print("{s}: looked at {d} ranges\n", .{ line, counts.live_visits });
        wrong += 1;
    }
    if (wrong != 0) return error.RangesAskedForNothing;
    try expect(page, "String(kept.every((r, i) => r.startContainer === (i % 2 ? beside : beside.firstChild) && r.startOffset === i % 2))", "true");
}

test "a change of nodes in which no range ever was looks at no range" {
    try helpers.onFreshThread(whereNoRangeIs);
}

/// Every command of the draft that changes a page, and what a key does: each has two paragraphs with a selection from the first into
/// the second, or its caret at the start of the second.
const commands = [_][]const u8{
    "bold",          "italic",        "underline",    "strikethrough",       "subscript",       "superscript",     "backColor yellow",    "hiliteColor yellow", "foreColor red",
    "fontName Ahem", "fontSize 5",    "createLink x", "unlink",              "removeFormat",    "formatBlock h2",  "indent",              "outdent",            "insertOrderedList",
    "insertText x",  "justifyCenter", "justifyRight", "insertUnorderedList", "insertParagraph", "insertLineBreak", "insertHTML <i>x</i>", "insertImage x",      "insertHorizontalRule",
    "delete",        "forwardDelete", "undo",         "redo",                "justifyFull",     "justifyLeft",     "selectAll",
};

fn everyCommand() !void {
    const page = try Page.open();
    defer page.close();
    try expect(page,
        \\document.body.innerHTML = '<p id=beside>beside</p><div id=host contenteditable></div>';
        \\globalThis.kept = Array.from({ length: 1000 }, (_, i) => { const r = document.createRange(); r.setStart(i % 2 ? document.body : beside.firstChild, i % 3); return r; });
        \\host.focus();
        \\globalThis.ready = (caret) => {
        \\  // The selection's earlier ranges, one for each place that it was at, are on the document's list until they are collected.
        \\  TestUtils.gc();
        \\  host.innerHTML = '<p>one <b>foo</b> <i>two</i></p><p><span style="color:red">bar</span> three</p><p>baz</p>';
        \\  const [first, second] = host.childNodes;
        \\  if (caret) getSelection().collapse(second.firstChild.firstChild, 0); else getSelection().setBaseAndExtent(first.childNodes[1].firstChild, 1, second.lastChild, 3);
        \\};
        \\globalThis.does = (line) => { const at = line.indexOf(' '); return String(document.execCommand(at < 0 ? line : line.slice(0, at), false, at < 0 ? undefined : line.slice(at + 1))); };
        \\'made'
    , "made");
    var wrong: usize = 0;
    for ([_]bool{ true, false }) |caret| {
        for (commands ++ [_][]const u8{ "modify character", "modify word", "modify line", "modify paragraph" }) |line| {
            var source: [160]u8 = undefined;
            page.run(try std.fmt.bufPrint(&source, "ready({})", .{caret})) catch |err| return err;
            var counts: dom.work_counts.Counts = .{};
            const counting = dom.work_counts.overrideForTest(&counts);
            defer counting.restore();
            if (std.mem.startsWith(u8, line, "modify ")) {
                try page.run(try std.fmt.bufPrint(&source, "getSelection().modify('extend', 'forward', '{s}')", .{line["modify ".len..]}));
            } else {
                try page.run(try std.fmt.bufPrint(&source, "does('{s}')", .{line}));
            }
            std.log.info("{s}{s}: {d} passes over the ranges, {d} written again", .{ line, if (caret) " at a caret" else "", counts.live_visits / 1000, counts.ranges_rewritten });
            if (counts.ranges_rewritten < 100) continue;
            std.debug.print("{s}{s} wrote the ends of {d} ranges again\n", .{ line, if (caret) " at a caret" else "", counts.ranges_rewritten });
            wrong += 1;
        }
    }
    if (wrong != 0) return error.OtherRangesRewritten;
    try expect(page, "String(kept.every((r, i) => r.startContainer === (i % 2 ? document.body : beside.firstChild) && r.startOffset === i % 3))", "true");
}

test "no editing command, nor Selection.modify(), writes to a range beside what it changes" {
    try helpers.onFreshThread(everyCommand);
}

const random_moves =
    \\let state = 1;
    \\const rand = (n) => { state = (Math.imul(state, 1664525) + 1013904223) >>> 0; return (state >>> 8) % n; };
    \\const index = (n) => Array.prototype.indexOf.call(n.parentNode.childNodes, n);
    \\const length = (n) => n.nodeType === 3 ? n.length : n.childNodes.length;
    \\document.body.innerHTML = '<div id=host contenteditable></div>';
    \\// The four rules, for an end before the move.
    \\const follow = ([node, offset], moved, from, was, to, at) => {
    \\  if (moved.contains(node)) return [node, offset];
    \\  if (node === to && offset > at) offset++;
    \\  if (node === from && (offset === was || offset === was + 1)) return [to, offset + at - was];
    \\  if (node === from && offset > was + 1) offset--;
    \\  return [node, offset];
    \\};
    \\globalThis.setUp = (seed) => {
    \\  state = seed * 7919 + 1; host.replaceChildren();
    \\  const all = [host], parents = [host];
    \\  for (let i = 0; i < 16; i++) {
    \\    const parent = parents[rand(parents.length)], node = rand(5) < 3 ? document.createElement('span') : document.createTextNode('abcdef'.slice(rand(6)));
    \\    parent.insertBefore(node, parent.childNodes[rand(parent.childNodes.length + 1)] ?? null);
    \\    all.push(node); if (node.nodeType === 1) parents.push(node);
    \\  }
    \\  const place = () => { const n = rand(8) ? all[rand(all.length)] : document.body; return [n, rand(length(n) + 1)]; };
    \\  globalThis.ranges = Array.from({ length: 12 }, () => { const r = document.createRange(); r.setStart(...place()); r.setEnd(...place()); return r; });
    \\  getSelection().removeAllRanges(); if (rand(2)) getSelection().addRange(ranges[0]);
    \\  globalThis.moved = all[1 + rand(all.length - 1)];
    \\  const allowed = parents.filter((p) => !moved.contains(p));
    \\  globalThis.target = allowed[rand(allowed.length)];
    \\  const at = Math.min(rand(length(target) + 2), length(target)), from = moved.parentNode, was = index(moved);
    \\  globalThis.expected = ranges.map((r) => [[r.startContainer, r.startOffset], [r.endContainer, r.endOffset]].map((end) => follow(end, moved, from, was, target, at)));
    \\  return String(at);
    \\};
    \\globalThis.check = () => {
    \\  const wrong = ranges.findIndex((r, i) => r.startContainer !== expected[i][0][0] || r.startOffset !== expected[i][0][1] || r.endContainer !== expected[i][1][0] || r.endOffset !== expected[i][1][1]);
    \\  return moved.parentNode !== target ? 'not moved' : wrong < 0 ? 'right' : `range ${wrong}: ${ranges[wrong].startOffset} to ${ranges[wrong].endOffset}, and not ${expected[wrong][0][1]} to ${expected[wrong][1][1]}`;
    \\};
;

/// The node that the page calls `name`.
fn nodeOf(page: Page, comptime name: []const u8) !*runtime.Instance {
    const held = try page.browser.evaluateScript(name);
    defer held.release();
    const document = page.browser.current_context.?.document_instance.?;
    return engine.convertToPlatformObject(document.ctx, held.borrow()) orelse error.NoNode;
}

fn endsFollow() !void {
    const page = try Page.open();
    defer page.close();
    try page.run(random_moves);
    const document = page.browser.current_context.?.document_instance.?;
    var edit: Edit = .{ .document = document, .selection = (try interfaces.Document.call_getSelection(document)) orelse return error.NoSelection, .allocator = testing.allocator };
    const first = own_seeds.first(0x3a);
    for (first..first + 200) |seed| {
        var source: [32]u8 = undefined;
        const at = try page.evaluate(try std.fmt.bufPrint(&source, "setUp({d})", .{seed}));
        defer testing.allocator.free(at);
        try edit.movePreservingRanges(try nodeOf(page, "moved"), try nodeOf(page, "target"), try std.fmt.parseInt(u32, at, 10));
        errdefer std.debug.print("the move of seed {d}\n", .{seed});
        try expect(page, "check()", "right");
    }
}

test "random moves leave each end of a range where the four rules put it" {
    try helpers.onFreshThread(endsFollow);
}
