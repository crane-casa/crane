//! Lane ins653 (GitHub #758): `cloneNode` and `importNode` where nobody is told of a copy - no custom element, no template, no
//! control, no style attribute - are answered by the binding's direct path (engines/v8 direct_members.zig
//! `tryAnswerAfter`; Node's `clonePlain`): no exception text, no reaction scope, no arguments converted. The copy and its wrapper
//! are the generic callback's own.
//!
//! The first test counts that it engaged, once a call but for the few that find something owed; the second that it did not
//! where somebody is told, where the standard throws, and for an argument that must be converted; the third that the copies
//! are freed when script drops them.
const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const dom = @import("dom");
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;
const counts = bind621_page.counts;
const loopOf = bind621_page.loopOf;

const page_start =
    \\globalThis.made = [];
    \\globalThis.item = doc.createElement('li'); item.innerHTML = '<a href=#x class="one two">Item</a> text<!--note-->'; item.setAttribute('data-i', '7');
    \\globalThis.pattern = doc.createElement('template'); pattern.innerHTML = '<li class=listed><a href=#x>Item</a> text</li><i>last</i>';
    \\globalThis.fragment = doc.createDocumentFragment(); fragment.append(doc.createElement('b')); fragment.append(doc.createTextNode('t'));
    \\globalThis.sheet = doc.createElement('div'); sheet.innerHTML = '<p><b>1</b>2</p>'.repeat(15) + '<i></i>';
    \\globalThis.foreign = doc.implementation.createHTMLDocument('');
    \\globalThis.slotted = doc.createElement('div'); slotted.innerHTML = '<header><slot name=title></slot></header><main><slot>none</slot></main>';
    \\globalThis.busy = doc.createElement('p'); busy.className = 'a'; busy.classList.add('b'); busy.dataset.x = '1'; busy.append('t', doc.createElement('i')); busy.childNodes.length; busy.children.length; busy.onclick = () => {}; busy.addEventListener('x-y', () => {});
    \\sheet.querySelectorAll('*').length === 31 ? 'ok' : 'nodes'
;

/// The clone, made 100 times and kept in `made`, and what is true of each copy then.
const Case = struct { make: []const u8, is: []const u8 };

const direct = [_]Case{
    .{ .make = "made[i] = el.cloneNode();", .is = "c.localName === 'div' && c.className === 'x' && !c.firstChild && !c.isConnected && c.ownerDocument === doc" },
    .{ .make = "made[i] = el.cloneNode(false);", .is = "c.outerHTML === '<div id=\"a\" class=\"x\"></div>' && c.customElementRegistry === customElements" },
    .{ .make = "made[i] = el.cloneNode(undefined);", .is = "!c.firstChild" },
    .{ .make = "made[i] = el.cloneNode(true);", .is = "c.outerHTML === el.outerHTML && c.firstChild !== span && c.lastChild.isEqualNode(el.lastChild)" },
    .{ .make = "made[i] = span.firstChild.cloneNode();", .is = "c.nodeType === 3 && c.data === 'one' && !c.parentNode" },
    .{ .make = "made[i] = item.cloneNode(true);", .is = "c.outerHTML === item.outerHTML && c.firstChild.classList.length === 2 && c.lastChild.data === 'note'" },
    .{ .make = "made[i] = item.cloneNode(true, 'more');", .is = "c.childNodes.length === 3" },
    .{ .make = "made[i] = fragment.cloneNode(true);", .is = "c instanceof DocumentFragment && c.childNodes.length === 2 && c.firstChild.localName === 'b'" },
    .{ .make = "made[i] = fragment.cloneNode();", .is = "c instanceof DocumentFragment && c.childNodes.length === 0" },
    .{ .make = "made[i] = pattern.content.cloneNode(true);", .is = "c.ownerDocument === pattern.content.ownerDocument && c.firstChild.customElementRegistry === null && c.childNodes.length === 2" },
    .{ .make = "made[i] = doc.importNode(pattern.content, true);", .is = "c.ownerDocument === doc && c.firstChild.ownerDocument === doc && c.firstChild.customElementRegistry === customElements && c.firstChild.outerHTML === pattern.content.firstChild.outerHTML" },
    .{ .make = "made[i] = doc.importNode(pattern.content.lastChild);", .is = "c.localName === 'i' && c.ownerDocument === doc && !c.firstChild" },
    .{ .make = "made[i] = doc.importNode(item, false);", .is = "c.localName === 'li' && !c.firstChild" },
    .{ .make = "made[i] = foreign.importNode(item, true);", .is = "c.ownerDocument === foreign && c.firstChild.customElementRegistry === null && c.outerHTML === item.outerHTML" },
    // An element that script made lists, a dataset and listeners for: they are its own.
    .{ .make = "made[i] = busy.cloneNode(true);", .is = "c.className === 'a b' && c.dataset.x === '1' && c.classList !== busy.classList && c.childNodes.length === 2 && c.children[0] !== busy.children[0] && c.onclick === null" },
    // A slot, whose copy is born with its name.
    .{ .make = "made[i] = slotted.cloneNode(true);", .is = "c.innerHTML === slotted.innerHTML && c.querySelector('slot').name === 'title' && c.lastChild.firstChild.name === ''" },
    // As many nodes as are read: a div, fifteen times a p with a b, its text and a text, and three more.
    .{ .make = "made[i] = sheet.cloneNode(true);", .is = "c.outerHTML === sheet.outerHTML" },
};

test "a clone that nobody is told of is made by the direct path, once a call" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page_start);
    var failed = false;
    inline for (direct) |case| {
        const before = try fixture.counter("direct_makes");
        try fixture.expectOk(comptime loopOf(case.make ++ " k++;"));
        const calls = try fixture.counter("direct_makes") - before;
        // A call that finds the agent owing something at its return - what a collection found dead, a report of its memory -
        // leaves the copy to the generic callback, whose end pays (runtime.gc DeferredTeardown.owesHere).
        if (calls < 90 or calls > 100) {
            std.debug.print("{d} direct clones, not 100: {s}\n", .{ calls, case.make });
            failed = true;
        }
        fixture.expectOk(comptime "made.length === 100 && new Set(made).size === 100 && made.every((c) => " ++ case.is ++ ") ? 'ok' : (made[0].outerHTML ?? String(made[0]))") catch {
            std.debug.print("  of: {s}\n", .{case.make});
            failed = true;
        };
    }
    try testing.expect(!failed);
}

const Generic = struct { what: []const u8, setup: []const u8 = "", make: []const u8 };

const generic = [_]Generic{
    .{ .what = "a number, a string, null for the boolean", .make = "if (item.cloneNode(1).childNodes.length === 3 && item.cloneNode('').childNodes.length === 0 && item.cloneNode(null).childNodes.length === 0) k++;" },
    .{ .what = "options, a dictionary or null", .make = "const all = doc.importNode(item, { selfOnly: false }), self = doc.importNode(item, { selfOnly: true }), none = doc.importNode(item, null); if (all.childNodes.length === 3 && !self.childNodes.length && none.childNodes.length === 3) k++;" },
    .{ .what = "a document, a shadow root and no node", .setup = "globalThis.root = doc.createElement('div').attachShadow({ mode: 'open' });", .make = "let threw = 0; try { doc.importNode(foreign, true); } catch (e) { if (e.name === 'NotSupportedError') threw++; } try { doc.importNode(root, true); } catch (e) { if (e.name === 'NotSupportedError') threw++; } try { root.cloneNode(true); } catch (e) { if (e.name === 'NotSupportedError') threw++; } try { doc.importNode({}, true); } catch (e) { if (e instanceof TypeError) threw++; } try { doc.importNode(); } catch (e) { if (e instanceof TypeError) threw++; } if (threw === 5) k++;" },
    .{ .what = "a document of its own", .make = "const c = foreign.cloneNode(true); if (c.body && c !== foreign) k++;" },
    .{ .what = "a doctype, an attribute and a processing instruction", .make = "const t = doc.doctype.cloneNode(), a = item.getAttributeNode('data-i').cloneNode(), p = doc.createProcessingInstruction('x', 'y').cloneNode(); if (t.name === 'html' && a.value === '7' && p.data === 'y') k++;" },
    .{ .what = "a custom element, one whose name another registry defines, and one by `is`", .setup = "globalThis.heard = 0; customElements.define('x-c', class extends HTMLElement { constructor() { super(); heard++; } }); customElements.define('x-p', class extends HTMLParagraphElement { constructor() { super(); heard++; } }, { extends: 'p' }); globalThis.customs = doc.createElement('div'); customs.innerHTML = '<x-c></x-c>'; globalThis.waits = doc.createElement('div'); waits.innerHTML = '<x-waits></x-waits>'; new CustomElementRegistry().define('x-waits', class extends HTMLElement {}); globalThis.built = doc.createElement('p', { is: 'x-p' });", .make = "heard = 0; made[0] = customs.cloneNode(true); made[1] = waits.cloneNode(true); made[2] = built.cloneNode(); if (heard === 2) k++;" },
    .{ .what = "a template, a script, an input, a textarea, an image and a style", .setup = "globalThis.kinds = ['<template><b></b></template>', '<script></script>', '<input value=v>', '<textarea>t</textarea>', '<img alt=i>', '<style>b {}</style>'].map((m) => { const d = doc.createElement('div'); d.innerHTML = m; return d; });", .make = "if (kinds.every((d) => { const c = d.cloneNode(true); return c.innerHTML === d.innerHTML; })) k++;" },
    .{ .what = "a style attribute and an event handler's", .setup = "globalThis.styled = doc.createElement('p'); styled.setAttribute('style', 'margin-left: 3px'); globalThis.handled = doc.createElement('p'); handled.setAttribute('onclick', 'this.told = true');", .make = "const s = styled.cloneNode(), h = handled.cloneNode(); h.click(); if (s.style.marginLeft === '3px' && h.told) k++;" },
    .{ .what = "a nonce, which is kept beside its attribute", .setup = "globalThis.guarded = doc.createElement('p'); guarded.setAttribute('nonce', 'abc');", .make = "if (guarded.cloneNode().nonce === 'abc') k++;" },
    .{ .what = "a shadow host whose shadow root may be cloned", .setup = "globalThis.hosts = doc.createElement('div'); hosts.setHTMLUnsafe('<p><template shadowrootmode=open shadowrootclonable><u></u></template></p>');", .make = "made[0] = hosts.cloneNode(true); if (made[0].querySelector('p').shadowRoot.innerHTML === '<u></u>') k++;" },
    .{ .what = "more nodes than are read", .setup = "globalThis.many = doc.createElement('div'); many.innerHTML = '<b></b>'.repeat(64);", .make = "made[0] = many.cloneNode(true); if (made[0].childNodes.length === 64) k++;" },
    .{ .what = "an element with a registry of its own", .setup = "globalThis.scoped = new CustomElementRegistry(); globalThis.own = doc.importNode(foreign.createElement('p'), { customElementRegistry: scoped });", .make = "if (own.cloneNode().customElementRegistry === scoped) k++;" },
};

test "a clone that somebody is told of, that throws, or whose argument is converted, is the generic callback's" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page_start);
    var failed = false;
    inline for (generic) |case| failed = !try isGeneric(&fixture, case) or failed;
    try testing.expect(!failed);
}

/// Whether the clones of `case` are what they should be, and none was direct: said, when not.
fn isGeneric(fixture: *Fixture, comptime case: Generic) !bool {
    if (case.setup.len != 0) try fixture.expectOk(comptime case.setup ++ " 'ok'");
    const before = try fixture.counter("direct_makes");
    fixture.expectOk(comptime loopOf(case.make)) catch |err| {
        std.debug.print("{s}: {s}\n", .{ case.what, @errorName(err) });
        return false;
    };
    const calls = try fixture.counter("direct_makes") - before;
    if (calls != 0) std.debug.print("{s}: {d} direct clones\n", .{ case.what, calls });
    return calls == 0;
}

test "the copies a page drops are freed, and their tree with them" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page_start);
    const drop = comptime loopOf("item.cloneNode(true); doc.importNode(pattern.content, true); if (item.cloneNode(true).lastChild.data === 'note') k++;");
    try fixture.expectOk(drop);
    const nodes = try nodesLeft(&fixture);
    for (0..20) |_| try fixture.expectOk(drop);
    try testing.expectEqual(nodes, try nodesLeft(&fixture));
}

/// The nodes of the page's Browser once every tree that script dropped is freed: a slice of them goes each time the binding
/// returns.
fn nodesLeft(fixture: *Fixture) !usize {
    const scope = runtime.BrowserScope.ofInstance(fixture.browser.current_context.?.document_instance.?);
    var left = dom.instance_bridge.entryCount(scope);
    var same: usize = 0;
    while (same < 3) {
        try fixture.collect();
        const now = dom.instance_bridge.entryCount(scope);
        same = if (now == left) same + 1 else 0;
        left = now;
    }
    return left;
}

test "a copy of a node of another realm has its wrapper in that realm" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\globalThis.frame = doc.body.appendChild(doc.createElement('iframe')); globalThis.inside = frame.contentDocument;
        \\const p = inside.body.appendChild(inside.createElement('p'));
        \\const a = Node.prototype.cloneNode.call(p, true), b = Document.prototype.importNode.call(inside, el, true), c = doc.importNode(p, true);
        \\a instanceof frame.contentWindow.HTMLParagraphElement && b instanceof frame.contentWindow.HTMLDivElement && c instanceof HTMLParagraphElement
        \\  && b.ownerDocument === inside && b.customElementRegistry === frame.contentWindow.customElements && c.customElementRegistry === customElements ? 'ok' : 'a realm'
    );
}

test "a copy of a node that was moved into a frame's document is of the realm that the nodes below it are of" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    // The node itself keeps the wrapper that it had. Its copy is a node of the frame's document from the start.
    try fixture.expectOk(
        \\globalThis.frame = doc.body.appendChild(doc.createElement('iframe')); const W = frame.contentWindow;
        \\const p = doc.createElement('p'); p.append(doc.createElement('b')); W.document.body.append(p);
        \\const deep = p.cloneNode(true), alone = p.cloneNode();
        \\const wrong = [deep, deep.firstChild, alone].filter((n) => !(n instanceof W.HTMLElement) || n instanceof HTMLElement || n.ownerDocument !== W.document);
        \\p instanceof HTMLParagraphElement && deep.isEqualNode(p) && !wrong.length ? 'ok' : wrong.length + ' of 3 are of another realm'
    );
}
