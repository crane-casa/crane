//! Lane bst598 (GitHub #2148): an isolated world's first wrapper of a node is a copy of its realm's prepared object, in one entry into the
//! engine (src/runtime/engines/v8/world_node_wrap.zig), and a list of nodes that the world has not met is spread in one go. An automation
//! client meets the nodes of a page so.
//!
//! - the binding is entered once for a list, not for each of its nodes;
//! - each node's wrapper is the one that the world has of it from there, of its interface in that world, and no other world's;
//! - a node that something waits for, or whose wrapper has more to it than its object, gets it as before: a document's named elements, a
//!   template's content;
//! - what a wrapper has of script's, and what the node keeps for script, stays through collections.

const std = @import("std");
const testing = std.testing;
const isolated_worlds = @import("browser").isolated_worlds;
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;

const markup =
    \\doc.body.insertAdjacentHTML('beforeend', '<section id=many>' + '<i>x</i>'.repeat(300) + '</section>'
    \\  + '<section id=kinds>text<!--comment--><svg><g></g><a></a></svg><math><mi></mi></math><x-y></x-y><unknown></unknown><template><b id=within></b></template><form name=f><input name=g></form><img><video></video><iframe></iframe></section>');
    \\'ok'
;

fn worldOf(fixture: *Fixture, comptime name: []const u8) !@import("runtime").Context {
    return isolated_worlds.createIsolatedWorld(try fixture.realm(), fixture.page, name, false);
}

test "bst598: a client's list of nodes that its world has not met is made in one go" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(markup);
    const world = try worldOf(&fixture, "__bst598_wraps__");
    // The first of an interface goes the long way.
    try Fixture.expectOkIn(world, "globalThis.first = document.querySelector('#many i'); 'ok'");
    for ([_][]const u8{
        "globalThis.all = [...document.querySelectorAll('#many i')]; all.length === 300 && all[0] === first ? 'ok' : all.length",
        "globalThis.texts = all.map((e) => e.firstChild); texts.every((t) => t.data === 'x') ? 'ok' : 'no text'",
    }, 0..) |read, i| {
        errdefer std.debug.print("{s}\n", .{read});
        const entries = try fixture.bindingEntries();
        try Fixture.expectOkIn(world, read);
        const entered = try fixture.bindingEntries() - entries;
        errdefer std.debug.print("{d}: {d} entries\n", .{ i, entered });
        try testing.expect(entered < 10);
    }
    try Fixture.expectOkIn(world,
        \\{
        \\const list = document.querySelectorAll('#many i'), kids = document.getElementById('many').childNodes;
        \\all.every((e, i) => e === list[i] && e === kids[i] && e.firstChild === texts[i] && Object.getPrototypeOf(e) === HTMLElement.prototype && texts[i].parentNode === e) ? 'ok' : 'another';
        \\}
    );
    // The page's are its own, and so are another client's.
    try Fixture.expectOkIn(world, "all.forEach((e, i) => { e.mark = i; }); 'ok'");
    try fixture.expectOk("[...doc.querySelectorAll('#many i')].every((e) => e.mark === undefined && e instanceof HTMLElement) ? 'ok' : 'the client\\'s'");
    const other = try worldOf(&fixture, "__bst598_other__");
    try Fixture.expectOkIn(other, "[...document.querySelectorAll('#many i')].every((e) => e.mark === undefined && e instanceof HTMLElement) ? 'ok' : 'another client\\'s'");
    // What script put on them is there, though nothing but the tree has them any more.
    try Fixture.expectOkIn(world, "delete globalThis.all; delete globalThis.first; delete globalThis.texts; 'ok'");
    for (0..2) |_| {
        try fixture.collect();
        try Fixture.expectOkIn(world, "[...document.querySelectorAll('#many i')].every((e, i) => e.mark === i) ? 'ok' : 'gone'");
    }
}

test "bst598: every kind of node that a client meets is of its interface in the client's world, and the same at each read" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(markup);
    // Some have a wrapper of the page's with something on it, and one a listener that the page's script holds by nothing else.
    try fixture.expectOk("for (const e of doc.querySelectorAll('#kinds *')) if (e.localName !== 'g') e.mark = 'page'; doc.querySelector('#kinds svg').addEventListener('x', () => { globalThis.heard = 1; }); 'ok'");
    const world = try worldOf(&fixture, "__bst598_kinds__");
    for (0..3) |round| {
        errdefer std.debug.print("round {d}\n", .{round});
        try Fixture.expectOkIn(world,
            \\{
            \\const kinds = document.getElementById('kinds'), all = [...kinds.childNodes].flatMap((n) => [n, ...n.childNodes]);
            \\const say = (n) => Object.prototype.toString.call(n).slice(8, -1);
            \\const said = all.map(say).join();
            \\const right = 'Text,Comment,SVGSVGElement,SVGGElement,SVGAElement,MathMLElement,MathMLElement,HTMLElement,HTMLUnknownElement,HTMLTemplateElement,HTMLFormElement,HTMLInputElement,HTMLImageElement,HTMLVideoElement,HTMLIFrameElement';
            \\const wrong = [];
            \\if (said !== right) wrong.push(said);
            \\if (all.some((n) => n.mark === 'page')) wrong.push("the page's");
            \\if (all.some((n) => Object.getPrototypeOf(n) !== window[say(n)].prototype)) wrong.push('a prototype');
            \\if (all.some((n, i) => n !== [...kinds.childNodes].flatMap((m) => [m, ...m.childNodes])[i])) wrong.push('another at the second read');
            \\const template = kinds.querySelector('template'), form = kinds.querySelector('form');
            \\if (template.content.firstChild.id !== 'within' || template.content !== template.content) wrong.push('the content');
            \\if (document.f !== form || form.g !== form.firstChild || form.elements.g !== form.g) wrong.push('the names');
            \\wrong.length === 0 ? 'ok' : wrong.join('; ');
            \\}
        );
        if (round == 0) try Fixture.expectOkIn(world, "for (const n of document.getElementById('kinds').childNodes) n.own = n.nodeName; 'ok'");
        try fixture.collect();
        try Fixture.expectOkIn(world, "[...document.getElementById('kinds').childNodes].every((n) => n.own === n.nodeName) ? 'ok' : 'what the client put on one is gone'");
    }
    try fixture.expectOk("doc.querySelector('#kinds svg').dispatchEvent(new Event('x')); heard === 1 && doc.querySelector('#kinds svg').mark === 'page' ? 'ok' : 'the page lost its own'");
    // A document that a script made, whose elements have names before any world has it.
    try fixture.expectOk("globalThis.made = doc.implementation.createHTMLDocument(''); made.body.innerHTML = '<form name=named></form>'; doc.body.addEventListener('hand', () => {}); 'ok'");
    try Fixture.expectOkIn(world, "document.body.addEventListener('hand', (e) => { globalThis.given = e.detail; }); 'ok'");
    try fixture.expectOk("doc.body.dispatchEvent(new CustomEvent('hand', { detail: made })); 'ok'");
    try Fixture.expectOkIn(world, "given instanceof HTMLDocument && given.named === given.forms[0] && given.body.firstChild === given.named ? 'ok' : 'no document'");
}

test "bst598: nodes that a client drops go, whether or not the page has them" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    const world = try worldOf(&fixture, "__bst598_drops__");
    try Fixture.expectOkIn(world,
        \\globalThis.refs = [];
        \\(() => { for (let i = 0; i < 50; i++) { const root = document.createElement('div'); root.innerHTML = '<p><b>x</b></p>'; refs.push(new WeakRef(root.firstChild), new WeakRef(root.firstChild.firstChild.firstChild)); } })();
        \\'ok'
    );
    try fixture.collectAll();
    try Fixture.expectOkIn(world, "refs.every((r) => r.deref() === undefined) ? 'ok' : refs.filter((r) => r.deref()).length + ' are left'");
}
