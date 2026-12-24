//! A page that makes and drops walkers, ranges, XPath results, lists and collections (GitHub #973, #934, #945):
//! - each that is made is new, whatever had been done to the dead one whose storage it may stand in, and it is of its own node;
//! - one whose interface leaves its storage with its realm (runtime.DeadObjects, which says why none of these does now), as an event does
//!   (node650_reused_objects_test.zig pins the rest of what that file says), asks the heap for few past the second collection.
const h = @import("refcount_holders_helpers.zig");
const std = h.std;
const testing = h.testing;
const runtime = h.runtime;

const page_script =
    \\document.body.innerHTML = '<section>' + '<p class=row>one<b class=x>two</b>three<b>four</b></p>'.repeat(100) + '</section>';
    \\globalThis.rows = Array.from(document.querySelectorAll('p')); globalThis.p = rows[0];
    \\globalThis.kept = rows.map((row) => [...row.childNodes]);
;

const kinds = [_]struct { []const u8, []const u8 }{
    .{ "TreeWalker", "document.createTreeWalker(rows[i % 100], 4)" },
    .{ "NodeIterator", "document.createNodeIterator(rows[i % 100], 4)" },
    .{ "Range", "document.createRange()" },
    .{ "XPathResult", "document.evaluate('b', rows[i % 100], null, 9, null)" },
    .{ "NodeList", "rows[i % 100].querySelectorAll('b')" },
    .{ "HTMLCollection", "rows[i % 100].getElementsByClassName('x' + i % 5000)" },
};

fn round(comptime made: []const u8) []const u8 {
    return "(function () { for (let i = 0; i < 5000; i++) { " ++ made ++ "; } })();";
}

fn engages() !void {
    var few = true;
    inline for (kinds) |kind| {
        const stays = comptime for (runtime.dead_object_interfaces) |name| {
            if (std.mem.eql(u8, name, kind[0])) break true;
        } else false;
        if (!stays) continue;
        const page = try h.Page.open();
        defer page.close();
        try page.run(page_script);
        const scope = runtime.BrowserScope.ofInstance((try page.node("document")).instance());
        for (0..2) |_| {
            try page.run(round(kind[1]));
            try page.run("TestUtils.gc();");
        }
        const before = scope.slab.stats().total_allocated;
        try page.run(round(kind[1]));
        const asked = scope.slab.stats().total_allocated - before;
        // The newest dead are never issued again (runtime.DeadObjectStorage), of a small object two thousand of them.
        if (asked > 2600) {
            std.debug.print("{s}: {d} of 5,000 asked of the heap\n", .{ kind[0], asked });
            few = false;
        }
    }
    try testing.expect(few);
}

test "past the second collection a page that makes and drops objects whose storage stays with its realm asks the heap for few" {
    try h.onFreshThread(engages);
}

fn isWhole() !void {
    const page = try h.Page.open();
    defer page.close();
    try page.run(page_script);
    try page.run(
        \\globalThis.other = document.implementation.createHTMLDocument('');
        \\other.body.innerHTML = '<div><b class=x>elsewhere</b></div>';
        \\// What dies had been used, had a property, was of another node, another type, another document. (None is a list that `look` asks for: one with
        \\// a property of the page's stays through young collections, and is the answer to the same question.)
        \\globalThis.use = [
        \\  (i) => { const w = document.createTreeWalker(rows[i % 100], 5, i % 2 ? (n) => 1 : null); w.nextNode(); w.lastChild(); w.currentNode = p; w.mine = i; },
        \\  (i) => { const it = document.createNodeIterator(rows[i % 100], 0xffffffff, i % 2 ? { acceptNode: () => 2 } : null); it.nextNode(); it.nextNode(); it.previousNode(); it.mine = i; },
        \\  (i) => { const r = new Range(), n = rows[i % 100]; if (i % 3) r.selectNode(n.firstChild); else r.setStart(n.firstChild, 2); r.toString(); r.mine = i; if (i % 5 === 0) r.cloneRange().collapse(true); },
        \\  (i) => { const r = document.evaluate(['count(b)', '*', 'string(b)', 'b'][i % 4], rows[i % 100], null, 0, null); r.mine = i; if (i % 4 === 1) r.iterateNext(); },
        \\  (i) => { const l = (i % 2 ? rows[i % 100] : other).querySelectorAll('*'); l.mine = i; l[0]; [...l]; },
        \\  (i) => { const l = (i % 3 ? rows[i % 100] : other).getElementsByTagName(['B', '*', 'i', 'u'][i % 4]); l.mine = i; l.length; l.x; },
        \\  (i) => { const l = rows[i % 100].getElementsByClassName('x' + i % 40 + ' a-class-of-more-than-sixteen-letters'); l.length; l.mine = i; },
        \\];
        \\globalThis.churn = () => { for (let i = 0; i < 6000; i++) use[i % use.length](i); };
        \\globalThis.look = (when) => {
        \\  const wrong = (what) => { throw new Error(when + ': ' + what); };
        \\  const made = [];
        \\  for (let i = 0; i < 700; i++) {
        \\    const row = rows[i % 100], w = document.createTreeWalker(row, 4), it = document.createNodeIterator(row, 1), r = document.createRange();
        \\    const x = document.evaluate('b', row, null, 7, null), n = document.evaluate('count(b)', row, null, 1, null), l = row.querySelectorAll('b'), c = row.getElementsByTagName('b'), s = row.getElementsByClassName('x');
        \\    if (w.root !== row || w.currentNode !== row || w.whatToShow !== 4 || w.filter !== null || 'mine' in w || w.nextNode() !== row.firstChild) wrong('a walker');
        \\    if (it.root !== row || it.referenceNode !== row || !it.pointerBeforeReferenceNode || it.filter !== null || 'mine' in it || it.nextNode() !== row) wrong('an iterator');
        \\    if (r.startContainer !== document || r.endContainer !== document || r.startOffset || r.endOffset || !r.collapsed || 'mine' in r) wrong('a range');
        \\    if (x.resultType !== 7 || x.snapshotLength !== 2 || x.snapshotItem(1) !== row.lastChild || 'mine' in x || n.resultType !== 1 || n.numberValue !== 2) wrong('an XPath result');
        \\    if (l.length !== 2 || l[1] !== row.lastChild || 'mine' in l || c.length !== 2 || c.item(0) !== row.childNodes[1] || 'mine' in c || s.length !== 1 || s[0] !== row.childNodes[1]) wrong('a list');
        \\    made.push([w, it, r, x, l, c, s, row]);
        \\  }
        \\  // And they stay so while others die beside them.
        \\  churn();
        \\  for (const [w, it, r, x, l, c, s, row] of made) if (w.root !== row || w.currentNode !== row.firstChild || it.referenceNode !== row || r.startContainer !== document || x.snapshotItem(0) !== row.childNodes[1] || l[0] !== row.childNodes[1] || c[1] !== row.lastChild || s.length !== 1) wrong('one that is kept');
        \\};
    );
    for (0..4) |_| {
        try page.run("churn(); TestUtils.gc(); look('after a full collection');");
        try page.run("churn(); globalThis.last = []; for (let i = 0; i < 1500000; i++) last = [last.length, i]; document.createElement('i'); look('after young ones');");
    }
}

test "a walker, a range, an XPath result or a list is new, whatever died where it stands, and stays its page's" {
    try h.onFreshThread(isWhole);
}
