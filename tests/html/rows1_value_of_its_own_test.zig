//! What is in an element that begins a transition goes to the value that it will have (CSS Transitions 1 3: the after-change style inherits "from the after-change style of the parent"), but for
//! what a rule of its own gives it: that stays, though it is the one that it would inherit as well (GitHub #2733). The values themselves are written here: what is held against a copy of
//! itself is wrong in both alike.
//!
//! Every line is what Firefox 162 says, but that it has no `orphans`. What is an element's own Chrome 160 and Safari 27.3 leave alone too; of what is inherited they begin no transition at
//! the time at which this asks, but for Chrome's of a ::before.
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

fn staysItsOwn() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\// Two elements, one in the other, both with `transition: all`. Each of the two has a value of `p`; then the outer one gets another.
        \\const say = (x, p, pseudo) => { const a = x.getAnimations({ subtree: true }).find((a) => a.transitionProperty === p && a.effect.target === x && (a.effect.pseudoElement ?? null) === (pseudo ?? null)), key = p.startsWith('--') ? p : p.replace(/-./g, (part) => part[1].toUpperCase()); return getComputedStyle(x, pseudo).getPropertyValue(p) + (a ? ' to ' + a.effect.getKeyframes()[1][key] : ''); };
        \\const values = { 'color': ['rgb(255, 0, 0)', 'rgb(0, 0, 255)'], 'font-size': ['10px', '30px'], 'font-weight': ['400', '900'], 'line-height': ['20px', '40px'], 'letter-spacing': ['1px', '5px'], 'word-spacing': ['1px', '5px'], 'text-indent': ['1px', '5px'], 'visibility': ['hidden', 'visible'],
        \\  'border-spacing': ['1px 1px', '5px 5px'], 'caret-color': ['rgb(255, 0, 0)', 'rgb(0, 0, 255)'], 'text-shadow': ['rgb(255, 0, 0) 1px 1px 0px', 'rgb(0, 0, 255) 5px 5px 0px'], 'fill': ['rgb(255, 0, 0)', 'rgb(0, 0, 255)'], 'stroke-width': ['1px', '5px'], 'fill-opacity': ['0', '1'], 'orphans': ['2', '9'],
        \\  'tab-size': ['2', '9'], 'text-underline-offset': ['1px', '5px'], '--r': ['1px', '5px'], '--c': ['rgb(255, 0, 0)', 'rgb(0, 0, 255)'] };
        \\const sheet = '@property --r { syntax: "<length>"; inherits: true; initial-value: 0px }\n@property --c { syntax: "<color>"; inherits: true; initial-value: black }\n.t { transition: all 1000s steps(1, end), --r 1000s steps(1, end), --c 1000s steps(1, end) }\n';
        \\const build = (rules, html) => { document.head.innerHTML = '<style></style>'; document.querySelector('style').textContent = sheet + rules; document.body.innerHTML = html; return [document.querySelector('#e'), document.querySelector('#i')]; };
        \\const out = [];
        \\// Every inherited property: the inner one has by its own rule what it would inherit too, and keeps it; one without a rule goes with the outer one.
        \\const moved = [], stayed = [];
        \\for (const [p, [from, to]] of Object.entries(values)) {
        \\  const [e, i] = build(`.from { ${p}: ${from} } .to { ${p}: ${to} }`, '<div id=e class="t from"><b id=i class="t from">x</b><i class=t>y</i></div>'), y = i.nextSibling; say(i, p); say(y, p);
        \\  const was = getComputedStyle(i).getPropertyValue(p); e.className = 't to'; const own = say(i, p), other = say(y, p);
        \\  if (own !== was) moved.push(`${p}: ${own}`); if (!other.startsWith(was + ' to ')) stayed.push(`${p}: ${other}`);
        \\}
        \\out.push('of its own, moved: ' + moved.join(', ') + '; without, stayed: ' + stayed.join(', '));
        \\// How it says so: what hangs on the one above goes with it, and what does not stays.
        \\for (const [p, from, to, list] of [
        \\  ['color', 'rgb(255, 0, 0)', 'rgb(0, 0, 255)', ['red', 'rgb(255 0 0)', 'var(--own)', 'var(--above)', 'inherit', 'unset', 'currentcolor', 'var(--none)', 'red !important', 'revert-layer', 'revert']],
        \\  ['font-size', '20px', '40px', ['20px', '1em', '100%', '2rem', 'calc(1em + 0px)', 'max(1em, 20px)', 'min(1em, 20px)', 'inherit', 'var(--size)']],
        \\  ['--r', '20px', '40px', ['20px', 'inherit', 'unset', 'calc(10px + 10px)', 'var(--size)']],
        \\]) for (const says of list) {
        \\  const [e, i] = build(`html { font-size: 10px } #e { --above: ${from}; } .from { ${p}: ${from} } .to { ${p}: ${to} } #i { --own: red; --size: 20px; ${p}: ${says} }`, '<div id=e class="t from"><b id=i class=t>x</b></div>'); say(i, p); e.className = 't to'; out.push(`${p}: ${says}: ${say(i, p)}`);
        \\}
        \\// Where: a style attribute, a presentational hint, one between the two, a pseudo-element, and a slotted element by its tree's rule and by its slot's.
        \\const color = '.from { color: rgb(255, 0, 0) } .to { color: rgb(0, 0, 255) } ';
        \\for (const [name, rules, html] of [
        \\  ['attribute', color, '<div id=e class="t from"><b id=i class=t style="color: red">x</b></div>'], ['hint', color, '<div id=e class="t from"><font id=i class=t color=red>x</font></div>'],
        \\  ['between', color, '<div id=e class="t from"><p class=from><b id=i class=t>x</b></p></div>'], ['between, without', color, '<div id=e class="t from"><p><b id=i class=t>x</b></p></div>'],
        \\  ['between, with a transition', color, '<div id=e class="t from"><p class="t from"><b id=i class=t>x</b></p></div>'], ['deep', color, '<div id=e class="t from"><p><span><b id=i class="t from">x</b></span></p></div>'],
        \\]) { const [e, i] = build(rules, html); say(i, 'color'); e.className = 't to'; out.push(`${name}: ${say(i, 'color')}`); }
        \\for (const own of ['color: red', '']) {
        \\  const [e] = build(color + `#e::before { content: "x"; transition: all 1000s steps(1, end); ${own} }`, '<div id=e class="t from">x</div>'); say(e, 'color', '::before'); e.className = 't to'; out.push(`::before { ${own} }: ${say(e, 'color', '::before')}`);
        \\}
        \\for (const [name, inside] of [['::slotted', '::slotted(b) { color: red }'], ['slot', 'slot { color: red }'], ['slot without', '']]) {
        \\  const [e, i] = build(color, '<div id=e class="t from"><b id=i class=t>x</b></div>'); e.attachShadow({ mode: 'open' }).innerHTML = `<style>${inside}</style><slot></slot>`; say(i, 'color'); e.className = 't to'; out.push(`${name}: ${say(i, 'color')}`);
        \\}
        \\// While the outer one's transition runs, the inner one is given what that goes to, and something else, and loses what it has.
        \\for (const [name, change] of [['is given the same', (i) => { i.className = 't to'; }], ['another thing', (i) => { i.style.opacity = '0.5'; }], ['loses it', (i) => { i.className = 't'; }], ['a third', (i) => { i.style.color = 'lime'; }]]) {
        \\  const [e, i] = build(color, '<div id=e class="t from"><b id=i class="t from">x</b></div>'); say(i, 'color'); e.className = 't to'; say(i, 'color'); change(i); out.push(`${name}: ${say(i, 'color')}`);
        \\}
        \\// One between the two takes a rule that gives it what it has now, and loses it again.
        \\for (const [then, loses] of [['to', 0], ['to', 1], ['green', 1], ['another thing', 0]]) {
        \\  const [e, i] = build(color + '.green { color: rgb(0, 128, 0) } ', '<div id=e class="t from"><p><b id=i class=t>x</b><i class=t>y</i></p></div>'), p = i.parentNode, y = i.nextSibling; say(i, 'color'); say(y, 'color'); if (loses) p.className = 'from'; say(i, 'color');
        \\  if (then !== 'to') { e.className = 't to'; say(i, 'color'); say(y, 'color'); } p.className = loses ? '' : 'from'; if (then !== 'another thing') e.className = `t ${then}`; else i.style.opacity = y.style.opacity = '0.5'; out.push(`between, ${loses ? 'loses' : 'takes'} a rule, ${then}: ${say(i, 'color')}, ${say(y, 'color')}`);
        \\}
        \\// An animation of a script above is no other thing.
        \\{ const [e, i] = build(color, '<div id=e class=from><b id=i class="t from">x</b><i class=t>y</i></div>'), y = i.nextSibling; say(i, 'color'); say(y, 'color'); e.animate({ color: ['rgb(0, 0, 255)', 'rgb(0, 0, 255)'] }, 1e6); out.push('below an animation: ' + say(i, 'color') + ', ' + say(y, 'color')); i.style.opacity = y.style.opacity = 0.5; out.push('and then: ' + say(i, 'color') + ', ' + say(y, 'color')); }
        \\globalThis.said = out.join('\n');
    );
    const got = try page.evaluate("said");
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(
        \\of its own, moved: ; without, stayed: 
        \\color: red: rgb(255, 0, 0)
        \\color: rgb(255 0 0): rgb(255, 0, 0)
        \\color: var(--own): rgb(255, 0, 0)
        \\color: var(--above): rgb(255, 0, 0)
        \\color: inherit: rgb(255, 0, 0) to rgb(0, 0, 255)
        \\color: unset: rgb(255, 0, 0) to rgb(0, 0, 255)
        \\color: currentcolor: rgb(255, 0, 0) to rgb(0, 0, 255)
        \\color: var(--none): rgb(255, 0, 0) to rgb(0, 0, 255)
        \\color: red !important: rgb(255, 0, 0)
        \\color: revert-layer: rgb(255, 0, 0) to rgb(0, 0, 255)
        \\color: revert: rgb(255, 0, 0) to rgb(0, 0, 255)
        \\font-size: 20px: 20px
        \\font-size: 1em: 20px to 40px
        \\font-size: 100%: 20px to 40px
        \\font-size: 2rem: 20px
        \\font-size: calc(1em + 0px): 20px to 40px
        \\font-size: max(1em, 20px): 20px to 40px
        \\font-size: min(1em, 20px): 20px
        \\font-size: inherit: 20px to 40px
        \\font-size: var(--size): 20px
        \\--r: 20px: 20px
        \\--r: inherit: 20px to 40px
        \\--r: unset: 20px to 40px
        \\--r: calc(10px + 10px): 20px
        \\--r: var(--size): 20px
        \\attribute: rgb(255, 0, 0)
        \\hint: rgb(255, 0, 0)
        \\between: rgb(255, 0, 0)
        \\between, without: rgb(255, 0, 0) to rgb(0, 0, 255)
        \\between, with a transition: rgb(255, 0, 0)
        \\deep: rgb(255, 0, 0)
        \\::before { color: red }: rgb(255, 0, 0)
        \\::before {  }: rgb(255, 0, 0) to rgb(0, 0, 255)
        \\::slotted: rgb(255, 0, 0)
        \\slot: rgb(255, 0, 0)
        \\slot without: rgb(255, 0, 0) to rgb(0, 0, 255)
        \\is given the same: rgb(255, 0, 0) to rgb(0, 0, 255)
        \\another thing: rgb(255, 0, 0)
        \\loses it: rgb(255, 0, 0)
        \\a third: rgb(255, 0, 0) to rgb(0, 255, 0)
        \\between, takes a rule, to: rgb(255, 0, 0), rgb(255, 0, 0)
        \\between, loses a rule, to: rgb(255, 0, 0) to rgb(0, 0, 255), rgb(255, 0, 0) to rgb(0, 0, 255)
        \\between, loses a rule, green: rgb(255, 0, 0) to rgb(0, 128, 0), rgb(255, 0, 0) to rgb(0, 128, 0)
        \\between, takes a rule, another thing: rgb(255, 0, 0), rgb(255, 0, 0)
        \\below an animation: rgb(255, 0, 0), rgb(0, 0, 255)
        \\and then: rgb(255, 0, 0), rgb(0, 0, 255)
    , got);
}

test "what an element has by a rule of its own stays when a transition of it begins above" {
    try helpers.onFreshThread(staysItsOwn);
}
