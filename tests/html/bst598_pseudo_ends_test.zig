//! Lane bst598 (GitHub #1330): what runs in a `::before`, an `::after` or a `::marker` ends when no rule makes the pseudo-element any more.
//!
//! The update of an element's style leaves the pseudo-elements alone that no rule makes: one that nobody reads has no style. So the animation of one whose rule
//! had gone went on for ever, and the page asked for a frame sixty times a second: the shimmer of a placeholder, whose class goes when the content is there.
//!
//! - Guarded: which animations and transitions the document has after each way for a rule to go, in the same task and two frames later, and their events; the
//!   answers are those of Chrome 160 and Firefox 162.
const std = @import("std");
const helpers = @import("edges_node_holders_helpers.zig");
const give_up = @import("give_up");

const a = std.testing.allocator;

/// `ways`: what makes the rule go. Each has a `::before`, an `::after` and a `::marker` that run something for ever, on an element of its own.
const setup =
    \\globalThis.ways = {
    \\  'the class goes': (s, b) => { b.className = 'on'; }, 'the sheet goes': (s) => s.remove(), 'the text of the sheet': (s) => { s.textContent = '.other { color: red }'; },
    \\  'the rule goes': (s) => { while (s.sheet.cssRules.length) s.sheet.deleteRule(0); }, 'the sheet is off': (s) => { s.sheet.disabled = true; }, 'the selector is another': (s) => { for (const r of s.sheet.cssRules) r.selectorText = '.other::before'; },
    \\  'the element is hidden': (s, b) => { b.style.display = 'none'; }, 'its parent, and the class goes': (s, b) => { b.parentNode.style.display = 'none'; b.className = 'on'; }, 'nothing goes': () => {},
    \\  'no content': (s) => { for (const r of s.sheet.cssRules) r.style.removeProperty('content'); }, 'the content is none': (s) => { for (const r of s.sheet.cssRules) if (r.style.content) r.style.content = 'none'; },
    \\  'the value stays': (s, b, kind) => { b.style.color = kind === 'animation' ? 'blue' : 'lime'; b.className = 'on'; }, 'no list item': (s, b) => { b.style.display = 'block'; }, 'the marker has nothing in it': (s, b) => { for (const r of s.sheet.cssRules) if (r.selectorText.includes('marker')) r.style.removeProperty('content'); b.style.listStyle = 'none'; },
    \\};
    \\const rules = (own, moved) => ['before', 'after', 'marker'].map((p) => `.b::${p} { content: 'x'; ${own} } .on.b::${p} { ${moved} }`).join(' ');
    \\const kinds = { animation: rules('animation: k 9s infinite', ''), transition: rules('color: red; transition: color 9s', 'color: lime') };
    \\globalThis.frame = () => new Promise((r) => requestAnimationFrame(() => setTimeout(r)));
    \\globalThis.tell = async (kind, what, shadow) => {
    \\  document.body.innerHTML = '<style>@keyframes k { from { color: blue } }</style><div id=box></div>'; const box = document.getElementById('box'), root = shadow ? box.attachShadow({ mode: 'open' }) : box;
    \\  root.innerHTML = '<style>@keyframes k { from { color: blue } }</style><style>' + kinds[kind] + '</style><ul><li class=b>y</li></ul>'; const s = root.querySelectorAll('style')[1], b = root.querySelector('li'), events = [];
    \\  for (const e of ['cancel', 'end']) b.addEventListener(kind + e, (x) => events.push(e + x.pseudoElement)); await frame(); if (kind === 'transition') b.classList.add('on'); await frame(); await frame();
    \\  const count = () => document.getAnimations().length + '/' + b.getAnimations({ subtree: true }).length + (shadow ? '/' + root.getAnimations().length : ''), before = count(); ways[what](s, b, kind); const own = b.getAnimations({ subtree: true }).length, now = count();
    \\  await frame(); await frame(); return `${before} ${own} ${now} ${count()} ${events.sort().join()}`;
    \\};
    \\// How many of the three run on. An inline marker is there with no content of its own, and a transition whose end is what its element says goes on.
    \\const left = (kind, what) => ({ 'nothing goes': 3, 'no content': 1, 'the value stays': kind === 'animation' ? 0 : 1, 'no list item': 2, 'the marker has nothing in it': 2 })[what] ?? 0;
    \\const gone = { 0: 'cancel::after,cancel::before,cancel::marker', 1: 'cancel::after,cancel::before', 2: 'cancel::marker', 3: '' };
    \\globalThis.wrong = async (kind, shadow) => { const out = []; for (const what of Object.keys(ways)) { const n = left(kind, what), said = await tell(kind, what, shadow), want = shadow ? `0/3/3 ${n} 0/${n}/${n} 0/${n}/${n} ${gone[n]}` : `3/3 ${n} ${n}/${n} ${n}/${n} ${gone[n]}`; if (said !== want) out.push(`${what}: ${said}, not ${want}`); } return out.join('\n'); };
;

/// The ways of which the document says something else than the browsers do.
fn everyWay(comptime kind: []const u8, comptime shadow: bool) !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run("{ " ++ setup ++ " }");
    try page.run("globalThis.out = null; wrong('" ++ kind ++ "', " ++ (if (shadow) "true" else "false") ++ ").then((w) => { globalThis.out = w; }, (e) => { globalThis.out = 'threw ' + e; });");
    const waiting: give_up.Deadline = .default();
    while (waiting.on("the last of the ways for a rule to go")) {
        const done = try page.evaluate("String(out !== null)");
        defer a.free(done);
        if (std.mem.eql(u8, done, "true")) break;
        try page.turn();
    }
    const said = try page.evaluate("String(out)");
    defer a.free(said);
    try std.testing.expectEqualStrings("", said);
}

fn animations() !void {
    try everyWay("animation", false);
    try everyWay("animation", true);
}

fn transitions() !void {
    try everyWay("transition", false);
    try everyWay("transition", true);
}

test "the animation of a pseudo-element is cancelled when no rule makes it any more" {
    try helpers.onFreshThread(animations);
}

test "the transition of a pseudo-element is cancelled when no rule makes it any more" {
    try helpers.onFreshThread(transitions);
}
