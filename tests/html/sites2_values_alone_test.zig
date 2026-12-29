//! GitHub #1929: an element whose style has other values, with every rule as it was, has its children styled again, and what is further below only where a child
//! comes out as another one for its own children.
//!
//! The padding of a body restyled a page of 8,285 elements when one child of the body said `inherit` for a value: each child of the body was made again, which is
//! right, and got a new serial though it came out the same, and so did all that is below it.
//!
//! - Counted: the styles that are resolved by such a change in a page of 1,000 elements.
//! - Guarded: on random pages with values that an element has from others - `inherit`, `em`, `rem` and `lh`, custom properties, containers, the blocks that a flex
//!   container makes, slots, transitions - every style after random changes is the one that a copy of the page has in another document.
const std = @import("std");
const dom = @import("dom");
const helpers = @import("edges_node_holders_helpers.zig");

const a = std.testing.allocator;

fn stylesMade(page: helpers.Page) !u64 {
    return dom.animations.effect_stack.nextStyleSerial((page.browser.current_context.?.document_instance orelse return error.NoDocument).ctx);
}

const counted = [_]struct { what: []const u8, least: u64, most: u64, script: []const u8 }{
    // The body and its ten children.
    .{ .what = "the padding of the body, of which one child inherits", .least = 11, .most = 14, .script = "document.body.style.padding = '9px'; if (getComputedStyle(document.body.lastChild).paddingTop !== '9px') throw new Error('it does not inherit it')" },
    .{ .what = "a margin, which nobody inherits", .least = 1, .most = 3, .script = "document.body.children[2].style.marginLeft = '9px'" },
    .{ .what = "a color that each child has its own of", .least = 11, .most = 14, .script = "document.body.style.color = 'red'" },
    // (A style says whether it is an item's of a flex container, and theirs are asked for that.)
    .{ .what = "a display that makes items of its children", .least = 511, .most = 514, .script = "document.body.style.display = 'flex'" },
    // (Those of one section have it, and all that is in it.)
    .{ .what = "a color that is inherited all the way", .least = 100, .most = 106, .script = "document.body.children[3].style.color = 'blue'; if (getComputedStyle(document.body.children[3].lastChild.firstChild).color !== 'rgb(0, 0, 255)') throw new Error('it does not')" },
    .{ .what = "the font size of the root element, of which any length may be made", .least = 1000, .most = 1100, .script = "document.documentElement.style.fontSize = '20px'" },
};

fn countStyles() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.head.innerHTML = '<style>section { color: rgb(1, 2, 3); display: block } .inherits { padding: inherit }</style>';
        \\document.body.innerHTML = '<section>' + '<p><b>x</b></p>'.repeat(50) + '</section>'; const one = document.body.innerHTML; document.body.innerHTML = one.repeat(9) + one.replace('<section>', '<section class="inherits">');
        \\globalThis.readAll = () => { for (const e of document.querySelectorAll('*')) getComputedStyle(e).top; document.body.offsetHeight; }; readAll();
    );
    var failed = false;
    for (counted) |step| {
        errdefer std.debug.print("{s}\n", .{step.what});
        const before = try stylesMade(page);
        const script = try std.fmt.allocPrint(a, "{{ {s}; readAll(); }}", .{step.script});
        defer a.free(script);
        try page.run(script);
        const styles = try stylesMade(page) - before;
        const right = styles >= step.least and styles <= step.most;
        if (!right) std.debug.print("{s}: {d} styles of 1,000 elements, for {d} to {d}\n", .{ step.what, styles, step.least, step.most });
        failed = failed or !right;
    }
    try std.testing.expect(!failed);
}

test "a value that the children of an element read has them styled again, and not all that is below them" {
    try helpers.onFreshThread(countStyles);
}

fn whoReadsThem() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.head.innerHTML = '<style>#p::before { content: "x"; padding: inherit } #c { display: contents }</style>'; document.body.innerHTML = '<p id=p>x</p><div id=f><div id=c><b id=b>x</b></div></div>';
        \\const padding = () => getComputedStyle(p, '::before').paddingTop, display = () => getComputedStyle(b).display, is = (got, want) => { if (got !== want) throw new Error(`${got} for ${want}`); };
        \\document.body.offsetHeight; is(padding(), '0px'); is(display(), 'inline');
        \\p.style.padding = '7px'; document.body.offsetHeight; is(padding(), '7px'); p.style.padding = '8px'; is(padding(), '8px');
        \\f.style.display = 'flex'; document.body.offsetHeight; is(display(), 'block'); f.style.display = 'block'; is(display(), 'inline'); f.style.display = 'grid'; is(display(), 'block');
    );
}

test "a value reaches the element's own pseudo-element, and a grandchild through one with display: contents" {
    try helpers.onFreshThread(whoReadsThem);
}

/// In the first of two frames `step()` gives an element, the root too, another value, or takes one, and reads a style or a size now and then. `holds()` has a copy of its
/// whole document put into the second frame, and compares every style.
const random_page =
    \\{ let seed = @SEED@; const next = (n) => { seed ^= seed << 13; seed ^= seed >>> 17; seed ^= seed << 5; return (seed >>> 0) % n; }, one = (list) => list[next(list.length)];
    \\const frame = () => { const f = document.createElement('iframe'); f.style.width = '600px'; document.body.append(f); return f.contentWindow; };
    \\const own = frame(), other = frame(), doc = own.document, classes = ['a', 'b', 'c'];
    \\const declaration = () => one(['color: inherit', () => `color: rgb(${next(9)}, 0, 0)`, 'padding: inherit', () => `padding: ${next(9)}px`, () => `padding: ${next(3)}em`, () => `margin-left: ${next(5)}rem`, () => `margin-left: ${next(3)}lh`, () => `font-size: ${10 + next(5)}px`,
    \\  () => `font-size: ${1 + next(2)}.5em`, 'font-size: larger', 'font: inherit', () => `line-height: ${1 + next(3)}`, 'line-height: 20px', 'display: flex', 'display: inline', 'display: none', 'display: contents', 'display: inherit', () => `--v: ${next(9)}`, () => `--w: calc(var(--v, 1) * 1em)`,
    \\  'border: 1px solid currentcolor', 'margin-left: var(--w)', 'text-align: center', 'text-align: match-parent', 'text-align: -webkit-match-parent', 'background-color: inherit', () => `background-color: rgb(0, ${next(9)}, 0)`, 'container-name: n', 'container-type: inline-size', 'visibility: hidden',
    \\  'justify-items: legacy center', 'justify-items: legacy', 'color-scheme: dark', 'color: light-dark(red, blue)', 'writing-mode: vertical-rl', 'direction: rtl', 'all: unset', 'all: initial', 'font-family: monospace', 'transition: color 1s', 'zoom: 1.5', 'text-transform: uppercase', 'letter-spacing: 0.1em',
    \\  () => `width: ${50 + next(50)}px`, 'width: 50cqw', 'cursor: help', 'white-space: pre']);
    \\const still = ' *, *::before { transition-duration: 0s !important }', say = () => { const d = declaration(); return typeof d === 'function' ? d() : d; }, some = () => Array.from({ length: 1 + next(3) }, say).join('; ');
    \\const css = Array.from({ length: 8 }, () => `${one(['', '', '.a ', '.b > ', 'p + '])}${one(['.a', '.b', '.c', 'p', 'b', '.a::before', '*', 'li::marker'])} { ${some()}; content: 'x' }`).join('\n') + (next(3) ? '' : one(['\n@container n style(--v: 3) { b { top: 3px } }', '\n@container n (width > 60px) { b { top: 4px } }', '\n@container style(--w: 1em) { p { top: 5px } }', '\n@container n style(color: rgb(3, 0, 0)) { i { top: 6px } }']));
    \\const tree = (d) => { const e = doc.createElement(one(['div', 'p', 'b', 'i', 'ul', 'li', 'span'])); if (next(2)) e.className = one(classes); if (!next(3)) e.style.cssText = some(); if (!next(3)) e.append('x'); for (let k = d ? next(4) : 0; k > 0; k--) e.append(tree(d - 1)); return e; };
    \\doc.head.innerHTML = '<style></style>'; doc.head.firstChild.textContent = css; for (let k = 0; k < 4; k++) doc.body.append(tree(3));
    \\for (const e of [...doc.body.children].slice(0, 2)) if (e.localName === 'div' || e.localName === 'p') { const r = e.attachShadow({ mode: 'open', clonable: true }), s = doc.createElement('style'), slot = doc.createElement('slot'), inner = tree(2); s.textContent = css + still; slot.append(tree(1)); inner.append(slot); r.append(s, inner, tree(2)); }
    \\if (!next(3)) { const s = doc.createElement('select'); s.className = 'a'; s.innerHTML = '<option>1</option><option class=b>2</option>'; doc.body.append(s); } if (!next(3)) { const d = doc.createElement('details'); d.innerHTML = '<summary>s</summary><p class=a><b>x</b></p>'; doc.body.append(d); }
    \\const all = (of) => { const found = []; const walk = (e) => { if (e.localName !== 'style') found.push(e); if (e.shadowRoot) for (const c of e.shadowRoot.children) walk(c); for (const c of e.children) walk(c); }; walk(of.documentElement); return found; };
    \\const read = (view) => all(view.document).map((e) => { const s = view.getComputedStyle(e), b = view.getComputedStyle(e, '::before'); return [e.localName, ...['color', 'paddingTop', 'marginLeft', 'fontSize', 'lineHeight', 'display', 'borderTopColor', 'textAlign', 'backgroundColor', 'justifyItems', 'top', 'width', 'direction', 'writingMode', 'letterSpacing', 'visibility', 'fontFamily', 'cursor', 'zoom'].map((p) => s[p]), s.getPropertyValue('--v'), s.getPropertyValue('--w'), b.color, b.fontSize, b.marginLeft, b.paddingTop, b.display].join(); });
    \\globalThis.last = []; globalThis.step = () => { last = []; for (let k = 1 + next(3); k > 0; k--) { const list = all(doc), e = next(4) ? one(list) : one([doc.documentElement, doc.body, ...doc.body.children]); const what = say();
    \\  switch (next(5)) { case 0: case 1: { const at = what.indexOf(':'); e.style.setProperty(what.slice(0, at), what.slice(at + 1).trim()); last.push(`${e.localName}: ${what}`); break; } case 2: e.style.cssText = ''; last.push(`${e.localName}: nothing`); break; case 3: e.className = next(3) ? one(classes) : ''; last.push(`${e.localName}.${e.className}`); break; default: if (e.localName === 'details') e.open = !e.open; else if (e !== doc.documentElement && e !== doc.head && e.localName !== 'select' && e.localName !== 'slot') { doc.body.offsetHeight; e.append(tree(1)); doc.body.offsetHeight; } last.push(`${e.localName}+`); }
    \\  switch (next(5)) { case 0: own.getComputedStyle(one(list)).color; break; case 1: doc.body.offsetHeight; break; case 2: own.getComputedStyle(one(list), '::before').color; break; } } if (next(2)) doc.body.offsetHeight; };
    \\globalThis.holds = () => { const kept = read(own), copy = doc.documentElement.cloneNode(true), to = other.document; to.replaceChild(copy, to.documentElement); const anew = read(other);
    \\  if (kept.length !== anew.length) return `${kept.length} elements, and ${anew.length} in the copy`; const at = kept.findIndex((k, i) => k !== anew[i]); return at < 0 ? 'ok' : `${at}: ${kept[at]} FOR ${anew[at]} after ${last.join(' and ')} with ${css} IN ${doc.documentElement.outerHTML.slice(0, 1500)}`; };
    \\// (A transition that runs is nothing that a copy has. And the layout is asked before and after a child comes: GitHub #1931 is about a ::before that comes with one.)
    \\doc.head.append(doc.createElement('style')); doc.head.lastChild.textContent = still; other.document.body.offsetHeight; read(own); }
;

fn asInACopy() !void {
    var prng = std.Random.DefaultPrng.init(std.testing.random_seed ^ 0x19291);
    // Three pages a run, each another one: with six a busy machine did not get through in 300 s (GitHub #2202).
    for (0..3) |_| {
        const seed = prng.random().int(u31) | 1;
        errdefer std.debug.print("a random page of seed {d}\n", .{seed});
        const page = try helpers.Page.open();
        defer page.close();
        var number: [16]u8 = undefined;
        const script = try std.mem.replaceOwned(u8, a, random_page, "@SEED@", try std.fmt.bufPrint(&number, "{d}", .{seed}));
        defer a.free(script);
        try page.run(script);
        for (0..20) |round| {
            errdefer std.debug.print("round {d}\n", .{round});
            try page.run("step();");
            const said = try page.evaluate("holds()");
            defer a.free(said);
            try std.testing.expectEqualStrings("ok", said);
        }
    }
}

test "on random pages with values from the elements around every style after a change is the one that a copy of the page has" {
    try helpers.onFreshThread(asInACopy);
}
