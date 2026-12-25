//! Lane bst598 (GitHub #1286): a definition finds the elements that wait for it where its registry keeps them, and not by a walk over the document.
//!
//! `customElements.define()` upgrades the elements of its name that are in the document already (HTML 4.13.4 define() steps 17 and 18). They were looked for
//! among all nodes of all trees, once for each definition that some element waits for: rottentomatoes.com makes 88 definitions once its components are in the
//! page, 67 have elements, and 41 of those have one. Chrome (CustomElementRegistry::upgrade_candidates_) and Firefox (mCandidatesMap) keep them by their names.
//!
//! - Counted: the nodes that are walked over for a definition with one element, and with many.
//! - Guarded: which elements are upgraded and in which order, for elements that leave, move, go to another document or are dropped while they wait, and on
//!   random pages against the order that a script finds by itself. A Debug build holds each definition to a walk besides (html/upgrade.zig).
const std = @import("std");
const dom = @import("dom");
const helpers = @import("edges_node_holders_helpers.zig");

const a = std.testing.allocator;

/// 5,000 elements in 500 shadow trees, and behind them one element for each of ten names and 300 of another.
const long_page =
    \\for (let i = 0; i < 500; i++) document.body.appendChild(document.createElement('div')).attachShadow({ mode: 'open' }).innerHTML = '<p>a</p><p>b</p><p>c</p><section><b>d</b><b>e</b><b>f</b><b>g</b></section>';
    \\for (let i = 0; i < 10; i++) document.body.append(document.createElement('x-one' + i));
    \\for (let i = 0; i < 300; i++) document.body.append(document.createElement('x-many'));
    \\globalThis.made = 0; globalThis.define = (name) => customElements.define(name, class extends HTMLElement { constructor() { super(); made++; } });
    \\document.body.append(document.createElement('x-first')); define('x-first');
;

fn walkedFor(page: helpers.Page, script: []const u8) !u64 {
    // The audits of a Debug build walk too.
    const no_audit = dom.node_steps.overrideAuditForTest(false);
    defer no_audit.restore();
    var walked: u64 = 0;
    const counting = dom.tree_helpers.walk_count.overrideForTest(&walked);
    defer counting.restore();
    try page.run(script);
    return walked;
}

fn inALongPage() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(long_page);
    const one = try walkedFor(page, "for (let i = 0; i < 10; i++) define('x-one' + i); if (made !== 11) throw new Error(made + ' upgraded');");
    if (one > 100) std.debug.print("{d} nodes walked over for ten definitions with one element each\n", .{one});
    const many = try walkedFor(page, "define('x-many'); if (made !== 311) throw new Error(made + ' upgraded');");
    if (many > 1000) std.debug.print("{d} nodes walked over for a definition with 300 elements\n", .{many});
    const none = try walkedFor(page, "document.body.append(document.createElement('x-gone')); document.querySelector('x-gone').remove(); define('x-gone');");
    try std.testing.expect(one <= 100 and many <= 1000 and none <= 100);
}

test "a definition walks over no more than what is beside the elements that wait for it" {
    try helpers.onFreshThread(inALongPage);
}

/// Each names a page of its own; `globalThis.said` is what the definitions upgraded, in order.
const cases = [_]struct { what: []const u8, script: []const u8, want: []const u8 }{
    .{ .what = "in tree order, a host's shadow tree before its children", .want = "2 1 3", .script = "put('<div id=h><x-w id=1></x-w></div><x-w id=3></x-w>'); first(); h.attachShadow({ mode: 'open' }).innerHTML = '<x-w id=2></x-w>'; define('x-w');" },
    .{ .what = "one that leaves is upgraded when it comes back", .want = "2, 1", .script = "put('<x-w id=1></x-w><x-w id=2></x-w>'); first(); const e = by(1); e.remove(); define('x-w'); say(','); document.body.append(e);" },
    .{ .what = "one that left with its box", .want = "2, 1", .script = "put('<p><x-w id=1></x-w></p><x-w id=2></x-w>'); first(); const p = document.querySelector('p'); p.remove(); define('x-w'); say(','); document.body.append(p);" },
    .{ .what = "ones that moved are upgraded where they stand", .want = "3 2 1", .script = "put('<div id=h></div><x-w id=1></x-w><x-w id=2></x-w><x-w id=3></x-w>'); first(); document.body.append(by(1)); h.attachShadow({ mode: 'open' }).append(by(3)); define('x-w');" },
    .{ .what = "one that moved again and again is upgraded once", .want = "1 2", .script = "put('<x-w id=2></x-w>'); first(); const e = document.createElement('x-w'); e.id = 1; for (let i = 0; i < 300; i++) document.body.prepend(e); define('x-w');" },
    .{ .what = "one that went to a frame's document waits there", .want = "2, 1", .script = "put('<x-w id=1></x-w><x-w id=2></x-w><iframe></iframe>'); first(); const e = by(1); frames[0].document.body.append(e); define('x-w'); say(','); document.body.append(e);" },
    .{ .what = "a frame's registry upgrades what came to it", .want = "2 1", .script = "put('<x-w id=1></x-w><iframe></iframe>'); first(); const w = frames[0]; w.document.body.innerHTML = '<x-w id=2></x-w><x-v></x-v>'; w.customElements.define('x-v', class extends w.HTMLElement {}); w.document.body.append(by(1)); w.customElements.define('x-w', class extends w.HTMLElement { constructor() { super(); say(this.id); } });" },
    .{ .what = "ones that are dropped while they wait", .want = "7", .script = "first(); for (let k = 0; k < 5; k++) { for (let i = 0; i < 200; i++) document.body.append(document.createElement('x-w')); document.body.replaceChildren(); collectNow(); } put('<x-w id=7></x-w>'); define('x-w');" },
    .{ .what = "what is in a template or in no document waits until it is put in", .want = "1, 3, 2", .script = "put('<template><x-w id=2></x-w></template><x-w id=1></x-w>'); first(); const e = document.createElement('div'); e.innerHTML = '<x-w id=3></x-w>'; define('x-w'); say(','); document.body.append(e); say(','); document.body.append(document.querySelector('template').content);" },
    .{ .what = "a customized button waits for its own definition", .want = "2, 1 4", .script = "put('<button is=x-one id=1></button><button is=x-two id=2></button><button id=3></button><button is=x-one id=4></button>'); first(); const button = () => class extends HTMLButtonElement { constructor() { super(); say(this.id); } }; customElements.define('x-two', button(), { extends: 'button' }); say(','); customElements.define('x-one', button(), { extends: 'button' });" },
    .{ .what = "what an upgrade puts in waits for the next definition", .want = "1 2, 10 5 20", .script = "put('<x-w id=1></x-w><x-u id=5></x-u><x-w id=2></x-w>'); first(); customElements.define('x-w', class extends HTMLElement { constructor() { super(); say(this.id); this.attachShadow({ mode: 'open' }).innerHTML = `<p><x-u id=${this.id}0></x-u></p>`; } }); say(','); define('x-u');" },
    .{ .what = "a name in another namespace waits for nothing", .want = "1", .script = "put('<svg><x-w id=2></x-w></svg><x-w id=1></x-w>'); first(); define('x-w');" },
    .{ .what = "one with a prefix waits", .want = "1 2", .script = "put('<x-w id=1></x-w>'); first(); const e = document.createElementNS('http://www.w3.org/1999/xhtml', 'p:x-w'); e.id = 2; document.body.append(e); define('x-w');" },
    .{ .what = "a definition in the middle of an upgrade", .want = "1 5 2", .script = "put('<x-w id=1></x-w><x-u id=5></x-u><x-w id=2></x-w>'); first(); customElements.define('x-w', class extends HTMLElement { constructor() { super(); say(this.id); if (this.id === '1') define('x-u'); } });" },
};

fn eachCase() !void {
    for (cases) |case| {
        errdefer std.debug.print("{s}\n", .{case.what});
        const page = try helpers.Page.open();
        defer page.close();
        try page.run(
            \\globalThis.said = ''; globalThis.say = (what) => { said += what === ',' ? ',' : (said ? ' ' : '') + what; };
            \\globalThis.put = (html) => { document.body.innerHTML = html; }; globalThis.by = (id) => document.getElementById(id);
            \\globalThis.define = (name) => customElements.define(name, class extends HTMLElement { constructor() { super(); say(this.id); } });
            \\// The first definition that some element waits for has the registry look at all of the document.
            \\globalThis.first = () => { document.body.append(document.createElement('x-first')); customElements.define('x-first', class extends HTMLElement {}); };
        );
        const script = try std.fmt.allocPrint(a, "{{ {s} }}", .{case.script});
        defer a.free(script);
        try page.run(script);
        const said = try page.evaluate("said");
        defer a.free(said);
        try std.testing.expectEqualStrings(case.want, said);
    }
}

test "the elements that wait for a definition are upgraded where they stand when it comes, each once" {
    try helpers.onFreshThread(eachCase);
}

/// `step()` changes the page, `defines()` defines a name and says 'ok' if it upgraded the elements of it that a walk by script finds, in that order, and if every
/// element of a defined name that is in the document is one of its class. What the constructors made while the name was defined is not among those: two classes
/// that each make an element of the other's name go on at that by themselves, eight deep.
const random_page =
    \\{ let seed = @SEED@; const next = (n) => { seed ^= seed << 13; seed ^= seed >>> 17; seed ^= seed << 5; return (seed >>> 0) % n; }, one = (list) => list[next(list.length)];
    \\const names = ['x-a', 'x-b', 'x-c', 'x-d', 'x-e', 'x-f', 'x-g', 'x-h'], plain = ['div', 'section', 'b'], left = names.slice(), classes = {}, out = [], made = new WeakSet(); let ids = 0, nested = 0;
    \\document.body.append(document.createElement('iframe')); const frame = frames[0], other = frame.document.body;
    \\const walk = (n, all = []) => { for (const c of n.children) { all.push(c); if (c.shadowRoot) walk(c.shadowRoot, all); walk(c, all); } return all; };
    \\const tree = (deep) => { const e = document.createElement(next(5) < 3 ? one(names) : one(plain)); e.id = 'e' + ids++; if (next(4) === 0 && e.localName !== 'b' && !e.shadowRoot) { try { e.attachShadow({ mode: 'open' }).append(tree(0)); } catch {} } for (let i = next(3); deep > 0 && i > 0; i--) e.append(tree(deep - 1)); return e; };
    \\const boxes = () => [document.body, ...walk(document.body).filter((e) => e.localName !== 'iframe').flatMap((e) => e.shadowRoot ? [e, e.shadowRoot] : [e])];
    \\const put = (node) => { const into = one(boxes()); try { into.insertBefore(node, into.childNodes[next(into.childNodes.length + 1)] ?? null); } catch {} };
    \\const some = () => { const all = walk(document.body).filter((e) => e.localName !== 'iframe'); return all.length ? one(all) : null; };
    \\const again = (e) => { for (const x of [e, ...walk(e)]) x.id = 'e' + ids++; return e; };
    \\const text = () => `<${one(names)} id=e${ids++}><p><${one(names)} id=e${ids++}></p></${names[0]}>`;
    \\globalThis.step = () => { const e = some(); switch (next(9)) {
    \\  case 0: case 1: put(tree(3)); break;
    \\  case 2: if (e) { e.remove(); out.push(e); } break;
    \\  case 3: if (out.length) put(out.splice(next(out.length), 1)[0]); break;
    \\  case 4: if (e) put(e); break;
    \\  case 5: { const into = one(boxes()); if (into !== document.body) into.innerHTML = text(); break; }
    \\  case 6: if (e) put(again(e.cloneNode(true))); break;
    \\  case 7: if (e) { other.append(e); out.push(e); } break;
    \\  case 8: { const d = document.createElement('div'); d.setHTMLUnsafe(`<section id=e${ids++}><template shadowrootmode=open>${text()}</template>${text()}</section>`); put(d); break; }
    \\} };
    \\globalThis.defines = () => { if (!left.length) return 'ok'; const name = left.splice(next(left.length), 1)[0], there = next(4) === 0, w = there ? frame : window, want = walk(there ? other : document.body).filter((e) => e.localName === name && !made.has(e)).map((e) => e.id).join(), got = [], inner = next(2) ? left[0] : undefined, first = ids;
    \\  if (there) left.push(name);
    \\  if (there ? frame.customElements.get(name) : false) return 'ok';
    \\  const c = class extends w.HTMLElement { constructor() { super(); made.add(this); got.push(this.id); if (inner && !this.shadowRoot && ids < 3000 && nested < 8) { nested++; this.attachShadow({ mode: 'open' }).innerHTML = `<p><${inner} id=e${ids++}></p>`; nested--; } } };
    \\  w.customElements.define(name, c); const upgraded = got.filter((id) => +id.slice(1) < first).join(); if (!there) classes[name] = c;
    \\  if (upgraded !== want) return `${name}: ${upgraded}, a walk: ${want}`;
    \\  const missed = walk(document.body).find((e) => classes[e.localName] && !made.has(e)); return missed ? `${missed.localName} ${missed.id} is not upgraded` : 'ok'; }; }
;

fn asAScriptFinds() !void {
    var prng = std.Random.DefaultPrng.init(std.testing.random_seed ^ 0x1286);
    for (0..10) |_| {
        const seed = prng.random().int(u31) | 1;
        errdefer std.debug.print("a random page of seed {d}\n", .{seed});
        const page = try helpers.Page.open();
        defer page.close();
        var number: [16]u8 = undefined;
        const script = try std.mem.replaceOwned(u8, a, random_page, "@SEED@", try std.fmt.bufPrint(&number, "{d}", .{seed}));
        defer a.free(script);
        try page.run(script);
        for (0..14) |round| {
            errdefer std.debug.print("round {d}\n", .{round});
            try page.run("for (let i = 0; i < 6; i++) step();");
            const said = try page.evaluate("defines()");
            defer a.free(said);
            try std.testing.expectEqualStrings("ok", said);
        }
    }
}

test "on random pages a definition upgrades the elements that a walk finds, in its order" {
    try helpers.onFreshThread(asAScriptFinds);
}
