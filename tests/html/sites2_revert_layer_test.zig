//! What `revert-layer` and `revert-rule` roll back to (CSS Cascading 5, 7.3.5 and 7.3.6), on a page.
//!
//! - GitHub #2164: more than eight of them, one below the other, lost the value that is below them all.
//! - The layer that is rolled back is the one at the declaration's own place in the cascade: the style attribute is not the rules in no layer, and the first layer of a
//!   document is not the first one of a shadow tree. And of an important declaration's layer it is all that stands between its important level and its normal one.
//!
//! Every row says what Chrome 160, Firefox 162 and Safari 27.3 say, asked on December 28, 2026; where one of them says something else, the row has it.
//!
//! Spec: https://drafts.csswg.org/css-cascade-5/#revert-layer
//! Spec: https://drafts.csswg.org/css-cascade-5/#revert-rule-keyword
const helpers = @import("edges_node_holders_helpers.zig");

/// `ask(what, want, css, make, property)`: the style that the element of `make` has with `css` in the head. With no property named: its color, and a custom property that the same text
/// declares.
const asking =
    \\globalThis.wrong = [];
    \\const names = { 'rgb(0, 0, 255)': 'blue', 'rgb(0, 0, 0)': 'black', 'rgb(255, 0, 0)': 'red' };
    \\const one = (what, want, css, make, property) => { const s = document.createElement('style'); s.textContent = css; document.head.append(s); const e = make();
    \\  const said = getComputedStyle(e).getPropertyValue(property), got = names[said] ?? said; if (got !== want) wrong.push(`${what} (${property}): ${got} for ${want}`);
    \\  s.remove(); (e.closest('.made') || e).remove(); };
    \\const custom = (text) => text.replaceAll('color:', '--v:');
    \\globalThis.ask = (what, want, css, make, property) => { if (property) return one(what, want, css, () => make((t) => t), property);
    \\  one(what, want, css, () => make((t) => t), 'color'); one(what, want === 'black' ? '' : want, custom(css), () => make(custom), '--v'); };
    \\globalThis.p = (style) => (text) => { const e = document.createElement('p'); e.className = 'made'; if (style) e.setAttribute('style', text(style)); document.body.append(e); return e; };
    \\const shadow = (inner, style, outside, find) => (text) => { const h = document.createElement('x-h'); h.className = 'made'; if (style) h.setAttribute('style', text(style)); h.innerHTML = outside; document.body.append(h);
    \\  h.attachShadow({ mode: 'open' }).innerHTML = `<style>${text(inner)}</style><slot></slot>`; return find(h); };
    \\globalThis.host = (inner, style) => shadow(inner, style, '', (h) => h);
    \\globalThis.slotted = (inner) => shadow(inner, null, '<p></p>', (h) => h.firstChild);
    \\globalThis.end = () => { if (wrong.length) throw new Error(wrong.length + ' wrong: ' + wrong.join('; ')); };
;

fn inARow() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(asking);
    try page.run(
        \\for (const n of [1, 7, 8, 9, 10, 100, 400]) {
        \\  const row = (say) => Array.from({ length: n }, (_, k) => say(k)).join(' ');
        \\  ask(`${n} layers with no name`, 'blue', '@layer { p { color: blue } } ' + row(() => '@layer { p { color: revert-layer } }'), p());
        \\  ask(`${n} layers with a name`, 'blue', '@layer a { p { color: blue } } ' + row((k) => `@layer b${k} { p { color: revert-layer } }`), p());
        \\  ask(`${n} layers over a rule of the first`, 'blue', '@layer a { p { color: red } p { color: blue } } ' + row((k) => `@layer b${k} { p { color: red } p { color: revert-layer } }`), p());
        \\  ask(`${n} layers, important`, 'blue', '@layer first { p { color: blue } } ' + row((k) => `@layer b${k} { p { color: revert-layer !important } }`), p());
        \\  ask(`${n} rules`, 'blue', 'p { color: blue } ' + row(() => 'p { color: revert-rule }'), p());
        \\  ask(`${n} rules, important`, 'blue', 'p { color: blue } ' + row(() => 'p { color: revert-rule !important }'), p());
        \\  ask(`${n} rules, important, each with a normal one of its own`, '5px', 'p { margin-left: 5px } ' + row(() => 'p { margin-left: revert-rule !important; margin-inline-start: 3px }'), p(), 'margin-left');
        \\  ask(`${n} rules of a layer over one in another`, 'blue', '@layer a { p { color: blue } } @layer b { ' + row(() => 'p { color: revert-rule }') + ' }', p());
        \\  ask(`${n} layers by turns with rules`, 'blue', '@layer { p { color: blue } } ' + row((k) => `@layer { p { color: ${k % 2 ? 'revert-rule' : 'revert-layer'} } }`), p());
        \\}
        \\end();
    );
}

test "a value is found below any number of revert-layer and revert-rule" {
    try helpers.onFreshThread(inARow);
}

fn byItsPlace() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(asking);
    try page.run(
        \\ask('the style attribute over a rule', 'blue', 'p { color: blue }', p('color: revert-layer'));
        \\ask('the style attribute over a rule in a layer', 'blue', '@layer a { p { color: blue } }', p('color: revert-layer'));
        \\ask('important in the style attribute, over a rule', 'blue', 'p { color: blue }', p('color: revert-layer !important'));
        \\ask('important in the style attribute, over an important rule', 'blue', 'p { color: blue !important }', p('color: revert-layer !important'));
        \\ask('important in the style attribute and in the rule below it', 'blue', '@layer a { p { color: blue } } p { color: revert-layer !important } p { color: red }', p('color: revert-layer !important'));
        \\ask('a rule over a layer', 'blue', '@layer a { p { color: blue } } p { color: revert-layer }', p());
        \\ask('the upper one of two rules in a layer', 'blue', '@layer a { p { color: blue } } @layer b { p { color: red } p { color: revert-layer } }', p());
        \\ask('important in the first layer, over an important one in the second', 'black', '@layer a, b; @layer a { p { color: revert-layer !important } p { color: red } } @layer b { p { color: blue !important } }', p());
        \\ask('important in the last layer', 'blue', '@layer a, b; @layer b { p { color: revert-layer !important } p { color: red } } @layer a { p { color: blue } }', p());
        \\ask('important, and a normal one in a later layer', 'blue', '@layer a, b, c; @layer b { p { color: revert-layer !important } } @layer c { p { color: red } } @layer a { p { color: blue } }', p());
        \\ask('important in a layer, and an important one in none', 'blue', '@layer a, b; @layer b { p { color: revert-layer !important } } @layer a { p { color: blue } } p { color: red !important }', p());
        \\ask('important in no layer', 'blue', '@layer a { p { color: blue } } p { color: revert-layer !important } p { color: red }', p());
        \\ask('the document over :host', 'blue', 'x-h { color: revert-layer }', host(':host { color: blue }'));
        \\ask('a layer of the document over :host', 'blue', '@layer a { x-h { color: revert-layer } }', host(':host { color: blue }'));
        \\ask('the first layer of the document over the first one of the shadow tree', 'blue', '@layer a { x-h { color: revert-layer } }', host('@layer z { :host { color: blue } }'));
        \\ask('the style attribute over :host', 'blue', '', host(':host { color: blue }', 'color: revert-layer'));
        \\ask('important in :host, over the document', 'black', 'x-h { color: blue }', host(':host { color: revert-layer !important }'));
        \\ask('the document over ::slotted()', 'blue', 'p { color: revert-layer }', slotted('::slotted(p) { color: blue }'));
        \\ask('a rule over another', 'blue', 'p { color: blue } p { color: revert-rule }', p());
        \\ask('the style attribute, as a rule', 'blue', 'p { color: blue }', p('color: revert-rule'));
        \\ask('a rule of the document over :host', 'blue', 'x-h { color: revert-rule }', host(':host { color: blue }'));
        \\ask('important, with a normal one of the same layer', '5px', '@layer a { p { margin-left: 5px } } @layer b { p { margin-left: revert-layer !important; margin-inline-start: 3px } }', p(), 'margin-left');
    );
    // Firefox 162 has 3px for both: it takes back the declaration, and not the rule.
    try page.run(
        \\ask('important, with a normal one of the same rule', '5px', 'p { margin-left: 5px } p { margin-left: revert-rule !important; margin-inline-start: 3px }', p(), 'margin-left');
        \\ask('a rule with another one before it', '5px', 'p { margin-left: 5px } p { margin-inline-start: 3px; margin-left: revert-rule }', p(), 'margin-left');
        \\end();
    );
}

test "revert-layer takes back the layer at its own place in the cascade" {
    try helpers.onFreshThread(byItsPlace);
}

/// css/css-cascade/revert-layer-001 to -007 and -009 to -015 compare pictures (-008 does not, and is run as it is): their sheets here, and the computed style that makes
/// the picture. Chrome 159 and Safari 27.3 pass them all, and Firefox 162 all but -010 (wpt.fyi, December 18, 2026).
fn picturesByTheirStyle() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\globalThis.wrong = [];
        \\const red = 'background-color: red; background-color: revert-layer', green = 'background-color: green', size = '#target { width: 100px; height: 100px } ', box = '<div id=target></div>';
        \\const see = (which, css, html, want, { shadow, on = 'target', pseudo } = {}) => {
        \\  document.head.innerHTML = '<style></style>'; document.head.firstChild.textContent = css; document.body.innerHTML = html; if (shadow) document.getElementById(on).attachShadow({ mode: 'open' }).innerHTML = shadow;
        \\  const style = getComputedStyle(document.getElementById('target'), pseudo);
        \\  for (const [name, value] of Object.entries(want)) if (style.getPropertyValue(name) !== value) wrong.push(`${which} ${name}: ${style.getPropertyValue(name)} for ${value}`); };
        \\const isGreen = { 'background-color': 'rgb(0, 128, 0)' };
        \\see('001', `${size} @layer { #target { ${green} } } @layer { #target { ${red} } }`, box, isGreen);
        \\see('002', `${size} @layer { #target { ${green} } } #target { ${red} }`, box, isGreen);
        \\see('003', `@layer { #target { width: 100px; height: 100px; ${green} } } @layer { #target { width: 200px; height: 200px; background-color: red } #target { all: revert-layer } }`, box, { ...isGreen, width: '100px', height: '100px' });
        \\see('004', `${size} #target { ${red} }`, box, isGreen, { shadow: `<style>:host { ${green} }</style>` });
        \\see('005', `${size} @layer { #target { ${green} } } @layer { #target { background-color: red; background-color: red !important; background-color: revert-layer !important } } @layer { #target { background-color: red; background-color: red !important } }`, box, isGreen);
        \\see('006', '#target { display: inline; display: revert-layer }', box, { display: 'block' });
        \\see('007', `${size} @layer { #target { ${green} } } @layer { #target { ${red} } } @layer { #target { ${red} } } @layer { #target { ${red} } }`, box, isGreen);
        \\see('009', `${size} #target { ${green} }`, `<div id=target style="${red}"></div>`, isGreen);
        \\see('010', `#target { width: 150px; height: 100px; animation: anim linear 2s -1s paused } @keyframes anim { from { width: 50px } to { width: revert-layer } }`, box, { width: '100px' });
        \\see('011', `#target { width: var(--x); --x: 150px; animation: anim linear 2s -1s paused } @property --x { syntax: '<length>'; initial-value: 0px; inherits: false } @keyframes anim { from { --x: 50px } to { --x: revert-layer } }`, box, { width: '100px' });
        \\see('012', `${size} #target { ${green} !important }`, '<div id=target style="background-color: red !important; background-color: revert-layer !important"></div>', isGreen);
        \\see('013', '#target { background-color: revert-layer }', box, isGreen, { shadow: `<style>@layer first { :host { ${green} } } @layer second { :host { background-color: revert-layer } }</style>` });
        \\see('014', '#target { background-color: revert-layer }', `<div id=host>${box}</div>`, isGreen, { on: 'host', shadow: `<style>@layer first { ::slotted(*) { ${green} } } @layer second { ::slotted(*) { background-color: revert-layer } }</style><slot></slot>` });
        \\see('015', `@layer first { input::placeholder { ${green} } } @layer second { input::placeholder { background-color: revert-layer } }`, '<input id=target placeholder=placeholder>', isGreen, { pseudo: '::placeholder' });
        \\// What an important one in the style attribute takes back beside it: a running animation.
        \\see('animated', `#target { width: 150px; animation: anim linear 2s -1s paused } @keyframes anim { from { width: 50px } to { width: 60px } }`, '<div id=target style="width: revert-layer !important"></div>', { width: '150px' });
        \\see('animated, the style attribute', `#target { width: 150px; animation: anim linear 2s -1s paused } @keyframes anim { from { width: 50px } to { width: 60px } }`, '<div id=target style="width: revert-layer"></div>', { width: '55px' });
        \\see('animated to what is below, and the style attribute says it too', `#target { width: 150px; animation: anim linear 2s -1s paused } @keyframes anim { from { width: 50px } to { width: revert-layer } }`, '<div id=target style="width: revert-layer"></div>', { width: '100px' });
        \\if (wrong.length) throw new Error(wrong.length + ' wrong: ' + wrong.join('; '));
    );
}

test "what the pictures of the web tests of revert-layer show is in the computed style" {
    try helpers.onFreshThread(picturesByTheirStyle);
}
