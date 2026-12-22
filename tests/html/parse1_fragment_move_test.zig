//! parse1 (GitHub #677, [rulings parse1-14, parse1-15]): the fragment innerHTML, outerHTML
//! and insertAdjacentHTML parse with the fast fragment parser holds unnotified children
//! (dom.NodeBase.FragmentBits): no script can reach it, so DOM insert step 4.1 takes its
//! children with the unlink alone - no removing step runs for a node leaving it - and the
//! insertion clears the mark. A fragment that reaches script - createContextualFragment's,
//! which the fast parser builds too, and a template's contents - never carries it, and its
//! children's removal keeps every step: its removing steps, and its MutationObserver's
//! record.
//!
//! A removing step of the test's own counts the nodes removed from a DocumentFragment and
//! from anything else. The page is a real Browser's (native_read_page), on
//! std.testing.allocator. These name only generated interfaces, src/dom and src/html.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const interfaces = @import("interfaces");
const dom = @import("dom");
const html = @import("html");
const native_read_page = @import("native_read_page.zig");

const Page = native_read_page.Page;
const str = native_read_page.str;

/// What the test's removing step saw.
const Removed = struct {
    var from_fragment: usize = 0;
    var from_elsewhere: usize = 0;

    fn reset() void {
        from_fragment = 0;
        from_elsewhere = 0;
    }

    fn removing(_: *dom.NodeBase, old_parent: ?*dom.NodeBase) bool {
        const parent = old_parent orelse return true;
        if (parent.node_type == dom.NodeBase.DOCUMENT_FRAGMENT_NODE) from_fragment += 1 else from_elsewhere += 1;
        return true;
    }
};

fn truthy(page: Page, source: []const u8) !bool {
    const held = try page.browser.evaluateScript(source);
    defer held.release();
    const realm = page.browser.getRealm() orelse return error.NoRealm;
    return engine.toBoolean(realm, held.borrow());
}

fn holdsUnnotified(fragment: *runtime.Instance) bool {
    return dom.instance_bridge.getNodeBase(fragment).?.fragmentBits().holds_unnotified_children;
}

fn sinksMoveWithoutRemovingSteps(page: Page) !void {
    const registries = dom.mutation.overrideRegistriesForTest();
    defer registries.restore();
    dom.node_steps.registerRemoving(.{ .run = &Removed.removing });

    // innerHTML into an empty box, then over its children; insertAdjacentHTML; outerHTML.
    // Every markup here is the fast parser's.
    Removed.reset();
    try testing.expect(try truthy(page,
        \\globalThis.box = document.createElement('div');
        \\document.body.append(box);
        \\box.innerHTML = '<p class="x">a <b>b</b></p>';
        \\box.innerHTML = '<p>c</p>';
        \\box.insertAdjacentHTML('beforeend', '<span>x <i>y</i></span>');
        \\box.firstChild.outerHTML = '<em>z</em>';
        \\box.innerHTML === '<em>z</em><span>x <i>y</i></span>'
    ));
    // No node left a fragment through a removing step...
    try testing.expectEqual(@as(usize, 0), Removed.from_fragment);
    // ...and the children the sinks replaced left the box with theirs: the first p and its
    // three descendants, then the second p and its text.
    try testing.expectEqual(@as(usize, 6), Removed.from_elsewhere);

    // The same sinks, observed: one record each, as before, and a live range in the box
    // moved by the removal alone.
    try testing.expect(try truthy(page,
        \\const observer = new MutationObserver(() => {});
        \\observer.observe(box, { childList: true, subtree: true });
        \\const range = document.createRange();
        \\range.setStart(box, 2);
        \\range.setEnd(box, 2);
        \\box.innerHTML = '<p class="x">a <b>b</b></p>';
        \\const records = observer.takeRecords();
        \\records.length === 1 && records[0].target === box &&
        \\  records[0].addedNodes.length === 1 && records[0].addedNodes[0] === box.firstChild &&
        \\  records[0].removedNodes.length === 2 &&
        \\  range.startContainer === box && range.startOffset === 0 && range.endOffset === 0
    ));
}

test "#677: innerHTML, insertAdjacentHTML and outerHTML move the fast parser's nodes out of their fragment with no removing step" {
    try native_read_page.onPage(sinksMoveWithoutRemovingSteps);
}

fn markSetForInsertionAndCleared(page: Page) !void {
    const box = try page.element("div");
    const box_base = dom.instance_bridge.getNodeBase(box).?;

    // The sinks' parse marks the fast parser's fragment (of two children: one alone is inserted
    // with no fragment)...
    const fragment = try html.html_insertion.legacyParse(box, "<p>a <b>b</b></p>c", null);
    defer dom.node_creation.destroyUninserted(fragment);
    const fragment_base = dom.instance_bridge.getNodeBase(fragment).?;
    try testing.expect(holdsUnnotified(fragment));
    // ...and the insertion that takes its children clears it.
    try dom.mutation.replaceAll(@as(?*dom.NodeBase, fragment_base), box_base);
    try testing.expect(!holdsUnnotified(fragment));
    try testing.expect(fragment_base.firstChild() == null);
    try testing.expectEqual(@as(usize, 2), box_base.childCount());

    // The full parser's fragment (a comment is not the fast parser's) is never marked.
    const full = try html.html_insertion.legacyParse(box, "<p>a<!--c--></p>", null);
    defer dom.node_creation.destroyUninserted(full);
    try testing.expect(!holdsUnnotified(full));
}

test "#677: the sinks' fast-parsed fragment is marked, and its insertion clears the mark" {
    try native_read_page.onPage(markSetForInsertionAndCleared);
}

fn scriptFragmentsKeepEveryStep(page: Page) !void {
    const registries = dom.mutation.overrideRegistriesForTest();
    defer registries.restore();
    dom.node_steps.registerRemoving(.{ .run = &Removed.removing });

    // createContextualFragment's fragment goes to script: never marked, though the fast
    // parser builds it.
    const contextual = try page.object(
        \\globalThis.box = document.createElement('div');
        \\document.body.append(box);
        \\const range = document.createRange();
        \\range.selectNodeContents(box);
        \\globalThis.contextual = range.createContextualFragment('<p class="x">a <b>b</b></p>');
        \\contextual
    );
    try testing.expect(!holdsUnnotified(contextual));
    // A template's contents are never marked either.
    const contents = try page.object(
        \\globalThis.template = document.createElement('template');
        \\template.innerHTML = '<p>a</p>';
        \\template.content
    );
    try testing.expect(!holdsUnnotified(contents));

    // Inserting the contextual fragment runs each node's removing steps with the fragment
    // as the old parent, as before.
    Removed.reset();
    try testing.expect(try truthy(page, "box.append(contextual); box.childNodes.length === 1"));
    try testing.expectEqual(@as(usize, 4), Removed.from_fragment);

    // A MutationObserver on a contextual fragment gets its removal record when the
    // fragment is inserted (DOM insert step 4.2), as in Chrome 159 (headless, the same
    // script: one record, one removed node), whose contextual fragment never takes its
    // fast path. Crane's does, and must not be marked.
    try testing.expect(try truthy(page,
        \\const again = document.createRange();
        \\again.selectNodeContents(box);
        \\const fragment = again.createContextualFragment('<p class="x">a <b>b</b></p>');
        \\const observer = new MutationObserver(() => {});
        \\observer.observe(fragment, { childList: true });
        \\const moved = fragment.firstChild;
        \\box.appendChild(fragment);
        \\const records = observer.takeRecords();
        \\records.length === 1 && records[0].target === fragment &&
        \\  records[0].removedNodes.length === 1 && records[0].removedNodes[0] === moved &&
        \\  records[0].addedNodes.length === 0 && moved.parentNode === box
    ));
}

test "#677: createContextualFragment's and a template's fragments are never marked, and keep every removal step" {
    try native_read_page.onPage(scriptFragmentsKeepEveryStep);
}
