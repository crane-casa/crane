//! The fragments that a range makes for its own steps go as those steps end (DOM 5.5): surroundContents() takes the nodes out into one and
//! moves them into the new parent, and extractContents() and cloneContents() have made one before they can throw. One that stays is held by
//! the reference it was born with, which nobody ends, and it keeps its document, so the page that made one call stood until the Browser's
//! end.
const h = @import("refcount_holders_helpers.zig");
const std = h.std;
const testing = h.testing;
const Page = h.Page;

const page_script =
    \\globalThis.reset = () => { document.body.innerHTML = '<p>one<b>two</b>three<i>four</i></p><p>five</p>'; globalThis.p = document.body.firstChild; };
    \\globalThis.thrown = (f) => { try { f(); return 'nothing'; } catch (e) { return e.name; } };
    \\globalThis.expect = (got, want) => { if (got !== want) throw new Error(got + ' for ' + want); };
    \\reset();
;

const cases = [_][]const u8{
    // The nodes of the range go into the new parent, from an element, from the middle of one, from a text.
    "r.selectNode(p); r.surroundContents(document.createElement('u')); expect(document.body.innerHTML, '<u><p>one<b>two</b>three<i>four</i></p></u><p>five</p>')",
    "r.selectNodeContents(p); r.surroundContents(document.createElement('u')); expect(p.innerHTML, '<u>one<b>two</b>three<i>four</i></u>')",
    "r.setStart(p.firstChild, 1); r.setEnd(p.childNodes[2], 2); const u = document.createElement('u'); u.innerHTML = '<s>old</s>'; r.surroundContents(u); expect(p.innerHTML, 'o<u>ne<b>two</b>th</u>ree<i>four</i>')",
    "r.setStart(p.firstChild, 1); r.setEnd(p.firstChild, 2); r.surroundContents(document.createElement('u')); expect(p.innerHTML, 'o<u>n</u>e<b>two</b>three<i>four</i>')",
    "expect(thrown(() => r.surroundContents(document.createElement('u'))), 'HierarchyRequestError')",
    // It throws once the nodes are out: they are in the fragment, which goes with the last of them.
    "r.selectNodeContents(p); expect(thrown(() => r.surroundContents(p)), 'HierarchyRequestError'); expect(p.innerHTML, '')",
    // It throws before that.
    "r.setStart(p.firstChild, 1); r.setEnd(p.querySelector('b').firstChild, 1); expect(thrown(() => r.surroundContents(document.createElement('u'))), 'InvalidStateError')",
    // A doctype cannot go, and the level that finds it has its fragment already.
    "r.selectNodeContents(document); expect(thrown(() => r.extractContents()), 'HierarchyRequestError')",
    "r.selectNodeContents(document); expect(thrown(() => r.cloneContents()), 'HierarchyRequestError')",
    // What script is given is its own.
    "r.selectNodeContents(p); expect(r.extractContents().childNodes.length, 4)",
    "r.setStart(p.firstChild, 1); r.setEnd(p.querySelector('i').firstChild, 1); expect(r.cloneContents().textContent, 'netwothreef')",
};

fn eachGoes() !void {
    const page = try Page.open();
    defer page.close();
    try page.run(page_script);
    const scope = h.runtime.BrowserScope.ofInstance((try page.node("document")).instance());
    var buffer: [512]u8 = undefined;
    // What the page makes once for good: an exception's shape, a name's record.
    for (cases) |case| try page.run(try std.fmt.bufPrint(&buffer, "{{ const r = new Range(); {s}; reset(); }}", .{case}));
    var wrong = false;
    for (cases) |case| {
        try settle(page);
        const before = h.dom.instance_bridge.entryCount(scope);
        try page.run(try std.fmt.bufPrint(&buffer, "for (let i = 0; i < 20; i++) {{ const r = new Range(); {s}; reset(); }}", .{case}));
        try settle(page);
        const after = h.dom.instance_bridge.entryCount(scope);
        if (after != before) {
            std.debug.print("{d} nodes stay of 20 times {s}\n", .{ @as(i64, @intCast(after)) - @as(i64, @intCast(before)), case });
            wrong = true;
        }
    }
    try testing.expect(!wrong);
}

/// The dead go at once, or in slices between tasks.
fn settle(page: Page) !void {
    for (0..3) |_| {
        try page.collect();
        _ = try page.browser.runEventLoopBlocking(20);
    }
}

test "a fragment that a range made for its own steps goes with them, whether they end or throw" {
    try h.onFreshThread(eachGoes);
}

fn heldByScript() !void {
    const page = try Page.open();
    defer page.close();
    try page.run(page_script);
    // A node that the page holds keeps the fragment it is in, and the fragment the others.
    try page.run("{ const r = new Range(); globalThis.kept = p.querySelector('b'); r.selectNodeContents(p); expect(thrown(() => r.surroundContents(p)), 'HierarchyRequestError'); }");
    try settle(page);
    try page.run("expect(kept.parentNode.nodeType, 11); expect(kept.parentNode.childNodes.length, 4); expect(kept.parentNode.textContent, 'onetwothreefour'); expect(kept.parentNode.ownerDocument, document);");
    // A live range that was in a node that left the fragment is in it from then on, and holds it.
    try page.run("{ const r = new Range(); globalThis.other = new Range(); reset(); other.setStart(p.childNodes[1].firstChild, 1); other.collapse(true); r.selectNodeContents(p); r.surroundContents(document.createElement('u')); }");
    try settle(page);
    try page.run("expect(other.startContainer.nodeName.length > 0, true); expect(other.startContainer.ownerDocument, document); kept = other = null;");
}

test "a fragment that something else holds stays as long as that" {
    try h.onFreshThread(heldByScript);
}
