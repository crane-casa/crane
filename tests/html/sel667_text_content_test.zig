//! `textContent` of a node whose text is one Text node's - a Text, and an element with no child but one - is a direct
//! member: its answer is that node's own data (Node.direct_textContent; lane sel667, GitHub #595, [ruling sel667-51]). It was
//! a copy of the data and two walks of the node's subtree, 785 of the 2,750 instructions of a loop that reads a list's items
//! and their text. What is put together of several nodes is the getter's.
//!
//! The oracle walks `childNodes` and reads `data`, which are not `textContent`.
const std = @import("std");
const testing = std.testing;
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;
const counts = bind621_page.counts;
const loopOf = bind621_page.loopOf;

test "the text of a Text, and of an element that holds one and no more, is read from it" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    inline for (.{
        "if (span.textContent === 'one') k++;",
        "if (text.textContent === 'one') k++;",
    }) |body| {
        errdefer std.debug.print("{s}\n", .{body});
        const direct = try fixture.counter("direct_member_calls");
        const entries = try fixture.bindingEntries();
        try fixture.expectOk(comptime loopOf(body));
        try testing.expectEqual(@as(i64, 100), try fixture.counter("direct_member_calls") - direct);
        try testing.expectEqual(@as(u64, 0), try fixture.bindingEntries() - entries);
    }
    // More than one child, a node with no text of its own, one that is no node.
    inline for (.{
        "if (el.textContent === 'onetwothree') k++;",
        "if (doc.textContent === null) k++;",
        "try { get(Node.prototype, 'textContent').call({}); } catch (e) { if (e instanceof TypeError) k++; }",
    }) |body| {
        errdefer std.debug.print("{s}\n", .{body});
        const direct = try fixture.counter("direct_member_calls");
        try fixture.expectOk(comptime loopOf(body));
        try testing.expectEqual(@as(i64, 0), try fixture.counter("direct_member_calls") - direct);
    }
}

test "textContent is the data of the Text nodes below, of every kind of node and through every change" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\const bad = [];
        \\const same = (what, got, want) => { if (got !== want) bad.push(what + ': ' + String(got).slice(0, 40) + ' for ' + String(want).slice(0, 40)); };
        \\const below = (node) => { let s = ''; for (let c = node.childNodes, i = 0; i < c.length; i++) s += c[i].nodeType === 3 || c[i].nodeType === 4 ? c[i].data : c[i].nodeType === 1 ? below(c[i]) : ''; return s; };
        \\const wanted = (node) => ({ 1: below, 11: below, 3: (n) => n.data, 4: (n) => n.data, 7: (n) => n.data, 8: (n) => n.data, 2: (n) => n.value }[node.nodeType] ?? (() => null))(node);
        \\const xml = new DOMParser().parseFromString('<!DOCTYPE r><r a="v"><c><![CDATA[c < d]]></c><t>t</t><?p i?><e/><m>x<![CDATA[y]]></m><w><!--no--></w></r>', 'application/xml');
        \\const box = doc.body.appendChild(doc.createElement('div'));
        \\const long = 'l'.repeat(70000), edge = 'e'.repeat(32), wide = '\u00e9t\u00e9 \ud83d\ude00', lone = 'a\ud800b';
        \\const texts = ['', 'a', 'one', edge, edge + 'x', wide, lone, long, ' \n '];
        \\for (const t of texts) { const e = box.appendChild(doc.createElement('b')); e.append(doc.createTextNode(t)); }
        \\const nested = box.appendChild(doc.createElement('p'));
        \\nested.innerHTML = '<i>in</i>'; box.append(doc.createElement('u'), doc.createComment('no text'), 'loose');
        \\const host = box.appendChild(doc.createElement('div')); host.append('light');
        \\const shadow = host.attachShadow({ mode: 'open' }); shadow.innerHTML = '<s>dark</s>';
        \\const template = box.appendChild(doc.createElement('template')); template.innerHTML = '<q>inert</q>';
        \\const every = () => { const out = []; for (const root of [doc, xml, shadow, template.content, detached]) { const walk = doc.createTreeWalker(root); do out.push(walk.currentNode); while (walk.nextNode()); } out.push(xml.documentElement.getAttributeNode('a'), xml.doctype); return out; };
        \\const detached = doc.createElement('em'); detached.append('off');
        \\const check = (when) => { for (let again = 0; again < 2; again++) for (const node of every()) same(when + ' ' + node.nodeName, node.textContent, wanted(node)); };
        \\check('first');
        \\for (const e of box.querySelectorAll('b')) e.firstChild.appendData('+');
        \\check('appended');
        \\for (const e of box.querySelectorAll('b')) e.firstChild.data = 'new';
        \\check('written');
        \\for (const e of box.querySelectorAll('b')) e.firstChild.splitText(1);
        \\check('split');
        \\for (const e of box.querySelectorAll('b')) e.normalize();
        \\check('normal');
        \\for (const e of box.querySelectorAll('b')) { e.firstChild.before(doc.createComment('c')); }
        \\check('beside a comment');
        \\for (const e of box.querySelectorAll('b')) e.textContent = 'set';
        \\check('set');
        \\for (const e of box.querySelectorAll('b')) e.replaceChildren();
        \\check('emptied');
        \\bad.length === 0 ? 'ok' : bad.slice(0, 12).join('; ')
    );
}
