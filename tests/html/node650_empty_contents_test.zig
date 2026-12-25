//! A template that script made and asked for its contents, with nothing in them, goes with them in one step (GitHub #963).
//!
//! `document.createElement('template').content` makes two nodes, and script holds a wrapper of each. A collection finds both dead. The
//! template's goes where it was found, for the contents hold their template; with the contents' nothing holds the two any more. As a tree
//! that lost its last hold they were weighed, walked and asked what they had made, 820 of the 3,200 instructions of the expression.
//!
//! What this file pins:
//! - they go like a lone element: no tree is read, none is queued, and what they leave is written again (runtime.DeadStorage);
//! - a template or contents with anything more go as before, whatever that is, and what lives on is whole: the contents of a template
//!   that script holds, a template whose contents script holds, one in the page, in another one's contents, in a frame;
//! - the figure and the counts are what they were when all of them have gone.
const h = @import("refcount_holders_helpers.zig");
const std = h.std;
const testing = h.testing;
const dom = h.dom;
const runtime = h.runtime;
const give_up = @import("give_up");
const Probes = @import("natural_collection.zig").Probes;
const work_counts = dom.work_counts;

const Books = struct {
    nodes: usize,
    held: usize,
    queued: u64,
    alone: u64,

    fn of(page: h.Page) Books {
        const scope = page.browser.scope;
        const books = &page.browser.agent_host.deferred_teardown.books;
        return .{ .nodes = dom.instance_bridge.entryCount(scope), .held = scope.dom_memory.held(), .queued = books.queued, .alone = books.freed_lone };
    }
};

fn settle(page: h.Page) !void {
    try page.run("TestUtils.gc(); TestUtils.gc();");
    const deadline = give_up.Deadline.default();
    while (true) {
        _ = try page.browser.runEventLoopBlocking(20);
        if (page.browser.agent_host.deferred_teardown.isEmpty()) return;
        if (deadline.expired()) return error.TestConditionNeverCame;
    }
}

/// A young collection of the engine's own, and a return to script, where what it found is let go of.
const young =
    \\globalThis.young = () => { const at = minorCollections(); let last; while (minorCollections() === at) last = new Array(1 << 14).fill(0); document.body.title = 'x'; };
;

fn theTwoGoInOneStep() !void {
    var probes: Probes = .{};
    const page = try h.Page.open();
    defer page.close();
    try probes.define(page.browser.getRealm() orelse return error.NoRealm);
    try page.run(young);
    // The first contents, and the first of each interface, are made by the steps, and the inert document with them.
    try page.run("for (let i = 0; i < 3; i++) document.createElement('template').content.nodeType; young();");
    try settle(page);
    const scope = page.browser.scope;
    var counts: work_counts.Counts = .{};
    const override = work_counts.overrideForTest(&counts);
    defer override.restore();
    const start = Books.of(page);
    // A young collection lets go of the template's wrapper where it finds it, and the contents' is the last hold of the two; a full one
    // finds both, and the template goes last.
    const loop = "(function () { for (let i = 0; i < 3000; i++) if (document.createElement('template').content.nodeType !== 11) throw new Error('no fragment'); })();";
    const sources = [_][]const u8{ loop ++ " young();", loop };
    var fewest: usize = std.math.maxInt(usize);
    for (0..6) |round| {
        const asked = scope.slab.stats().total_allocated;
        const before = Books.of(page);
        try page.run(sources[round % 2]);
        try settle(page);
        const after = Books.of(page);
        errdefer std.debug.print("round {d}: {d} trees read, {d} queued, {d} alone, {d} asked of the heap, {d} nodes and {d} bytes more than at the start\n", .{ round, counts.dead_trees_read, after.queued - before.queued, after.alone - before.alone, scope.slab.stats().total_allocated - asked, after.nodes -| start.nodes, after.held -| start.held });
        // (A loop's last one may be named by a register still.)
        try testing.expect(counts.dead_trees_read <= 2 * (round + 1));
        try testing.expect(after.queued - before.queued <= 2);
        try testing.expect(after.alone - before.alone >= 2990);
        try testing.expect(after.nodes <= start.nodes + 4 and after.held <= start.held + 4 * 600);
        fewest = @min(fewest, scope.slab.stats().total_allocated - asked);
    }
    // Two for each at first, and from the third round on next to none: but for one that a collection of the engine's own came into, which
    // is a small period before a large one.
    errdefer std.debug.print("{d} were asked of the heap in the best of the rounds\n", .{fewest});
    try testing.expect(fewest <= 300);
}

test "node650: a template that was asked for its contents, and they, go in one step when script lets go of both" {
    try h.onFreshThread(theTwoGoInOneStep);
}

/// Each: something more than an empty template and its contents. What `make` answers is what script holds on to; `check` says that it is whole.
const cases = [_]struct { what: []const u8, make: []const u8, check: []const u8 }{
    .{ .what = "the template alone", .make = "(() => { const t = document.createElement('template'); t.content.mark = i; return t; })()", .check = "x.localName === 'template' && x.content.mark === i && x.content === x.content && x.content.ownerDocument !== document && x.content.childNodes.length === 0" },
    .{ .what = "the contents alone", .make = "(() => { const c = document.createElement('template').content; c.mark = i; return c; })()", .check = "x.nodeType === 11 && x.mark === i && (x.append('a', document.createElement('b')), x.childNodes.length >= 2) && x.lastChild.localName === 'b'" },
    .{ .what = "a child in the contents", .make = "(() => { const t = document.createElement('template'); t.content.append('text' + i); return t.content.firstChild; })()", .check = "x.data === 'text' + i && x.parentNode.nodeType === 11 && x.parentNode.firstChild === x" },
    .{ .what = "a child of the template", .make = "(() => { const t = document.createElement('template'); t.content; return t.appendChild(document.createElement('i')); })()", .check = "x.parentNode.localName === 'template' && x.parentNode.content.nodeType === 11 && x.parentNode.content.firstChild === null" },
    .{ .what = "a parent", .make = "(() => { const p = document.createElement('p'), t = p.appendChild(document.createElement('template')); t.content; return p; })()", .check = "x.firstChild.localName === 'template' && x.firstChild.content.nodeType === 11" },
    .{ .what = "in the contents of another", .make = "(() => { const o = document.createElement('template'), t = document.createElement('template'); o.content.append(t); t.content.append(String(i)); t.content; return o; })()", .check = "x.content.firstChild.content.textContent === String(i) && x.content.firstChild.content.ownerDocument === x.content.ownerDocument" },
    .{ .what = "an attribute, a style and a class", .make = "(() => { const t = document.createElement('template'); t.id = 'a' + i; t.style.color = 'red'; t.classList.add('b'); t.content; return i % 2 ? t : null; })()", .check = "x === null || x.id === 'a' + i && x.style.color === 'red' && x.className === 'b' && x.content.firstChild === null" },
    .{ .what = "a listener on each", .make = "(() => { const t = document.createElement('template'), heard = { n: 0 }; t.addEventListener('x', () => heard.n++); t.content.addEventListener('x', () => heard.n++); heard.t = i % 2 ? t : null; return heard; })()", .check = "x.t === null || (x.n = 0, x.t.dispatchEvent(new Event('x')), x.t.content.dispatchEvent(new Event('x')), x.n === 2)" },
    .{ .what = "a copy", .make = "(() => { const t = document.createElement('template'); t.content; const copy = t.cloneNode(true); copy.content.append('c'); return copy; })()", .check = "x.content.textContent === 'c'" },
    .{ .what = "a kept list of children", .make = "(() => { const t = document.createElement('template'); return t.content.childNodes; })()", .check = "x.length === 0" },
    .{ .what = "a range in the contents", .make = "(() => { const t = document.createElement('template'), r = document.createRange(); r.setStart(t.content, 0); return r; })()", .check = "x.startContainer.nodeType === 11 && x.startOffset === 0" },
    .{ .what = "a template that is adopted", .make = "(() => { const t = document.createElement('template'); t.content; return document.implementation.createHTMLDocument('').adoptNode(t); })()", .check = "x.ownerDocument !== document && x.content.ownerDocument !== document && x.content.firstChild === null" },
};

fn whatLivesOnIsWhole() !void {
    var probes: Probes = .{};
    const page = try h.Page.open();
    defer page.close();
    try probes.define(page.browser.getRealm() orelse return error.NoRealm);
    try page.run(young);
    try page.run("globalThis.none = () => { for (let i = 0; i < 100; i++) document.createElement('template').content.nodeType; }; none();");
    var source: [4096]u8 = undefined;
    // The first round makes what stays: a document for the contents of each document's templates.
    var start: Books = undefined;
    for (0..2) |round| {
        if (round == 1) {
            try settle(page);
            start = Books.of(page);
        }
        for (cases) |case| {
            errdefer std.debug.print("round {d}, {s}\n", .{ round, case.what });
            try page.run(try std.fmt.bufPrint(&source,
                \\globalThis.held = []; for (let i = 0; i < 60; i++) held.push({s});
                \\globalThis.look = (when) => held.forEach((x, i) => {{ if (!({s})) throw new Error('{s}: ' + i + ' ' + when); }});
                \\none(); young(); look('after a young collection'); none(); TestUtils.gc(); look('after a full one');
                \\held.splice(0, 30, ...held.slice(0, 30).map(() => null)); globalThis.look = null;
            , .{ case.make, case.check, case.what }));
            try dom.refcount.verifyTree(try page.node("document"));
            try page.run(try std.fmt.bufPrint(&source,
                \\none(); TestUtils.gc(); held.forEach((x, i) => {{ if (i >= 30 && !({s})) throw new Error('{s}: ' + i + ' when others went'); }}); held = null;
            , .{ case.check, case.what }));
            try settle(page);
        }
    }
    const end = Books.of(page);
    errdefer std.debug.print("{d} nodes and {d} bytes at the start, {d} and {d} at the end\n", .{ start.nodes, start.held, end.nodes, end.held });
    try testing.expectEqual(start.nodes, end.nodes);
    try testing.expectEqual(start.held, end.held);
}

test "node650: a template or contents that have anything more, or that script holds, are whole while the others go" {
    try h.onFreshThread(whatLivesOnIsWhole);
}

fn aFramesTemplates() !void {
    const page = try h.Page.open();
    defer page.close();
    // A frame's templates that wait for a collection when the frame goes, and one that script keeps.
    for (0..3) |_| {
        try page.run(
            \\(() => {
            \\  const frame = document.body.appendChild(document.createElement('iframe')), d = frame.contentWindow.document;
            \\  for (let i = 0; i < 200; i++) d.createElement('template').content.nodeType;
            \\  globalThis.kept = d.createElement('template'); kept.content.append('kept');
            \\  for (let i = 0; i < 200; i++) d.createElement('template').content.nodeType;
            \\  frame.remove();
            \\})();
            \\TestUtils.gc();
            \\if (kept.content.textContent !== 'kept') throw new Error('the one that script kept is not whole');
        );
        _ = try page.browser.runEventLoopBlocking(20);
        try page.run("TestUtils.gc(); if (kept.content.textContent !== 'kept') throw new Error('not whole when the frame has gone'); kept = null;");
        try settle(page);
    }
}

test "node650: the templates of a frame that goes before a collection found them end with it, and one that script kept does not" {
    try h.onFreshThread(aFramesTemplates);
}
