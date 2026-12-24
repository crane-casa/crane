//! Lane bst598 (GitHub #1123, #1136, #1090): a layout hears of a state that some rule asks for, whichever rules there are by then.
//!
//! What the selectors of the sheets name is kept from one build of the active sheets to the next (StyleEngine.invalidationFeatures), and
//! with it which rules ask for a state, and whether one of them sets more than what is painted (invalidation.zig `Designated`). Meanwhile a
//! sheet leaves with its component, a rule is inserted, and another has its declarations written to: what was compiled of the sheet is freed.
//!
//! The states here are the focus, which a script moves.

const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

const setup =
    \\document.head.innerHTML = '<style id="own">* { margin: 0; border: 0; padding: 0; font: 10px sans-serif } #box { height: 5px }</style>';
    \\document.body.innerHTML = '<input id="field"><p id="box"></p><div id="host"></div>'; globalThis.own = document.getElementById('own').sheet;
    \\globalThis.field = document.getElementById('field'); globalThis.height = () => Math.round(document.getElementById('box').getBoundingClientRect().height);
    \\// The box's height with the focus and without, a style read before each question.
    \\globalThis.both = () => { const read = (move) => { move(); getComputedStyle(document.getElementById('box')).color; return height(); }; return read(() => field.focus()) + ' ' + read(() => field.blur()); };
    \\globalThis.is = (what, got, want) => { if (got !== want) throw new Error(what + ': ' + got + ', not ' + want); };
    \\globalThis.component = (css) => { const e = document.getElementById('host').appendChild(document.createElement('div')), root = e.attachShadow({ mode: 'open' }); root.innerHTML = '<style>' + css + '</style><input>'; getComputedStyle(root.lastChild).color; return e; };
    \\height(); is('no rule', both(), '5 5');
;

fn rules() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(setup);
    // One that is painted alone, and then has a height written into it, and none again.
    try page.run("own.insertRule('#field:focus + #box { color: red }', own.cssRules.length); is('a colour', both(), '5 5'); is('and again', both(), '5 5');");
    try page.run("globalThis.last = own.cssRules[own.cssRules.length - 1]; last.style.height = '30px'; is('a height', both(), '30 5'); last.style.height = ''; is('none again', both(), '5 5');");
    // One more, beside the one that paints alone.
    try page.run("own.insertRule('#field:focus + #box { height: 40px }', own.cssRules.length); is('one more', both(), '40 5'); own.deleteRule(own.cssRules.length - 1); is('without it', both(), '5 5');");
    // Components with rules for the state, which leave before the state moves.
    try page.run("for (let i = 0; i < 20; i++) { const e = component('input:focus { color: rgb(' + i + ', 0, 0) }'), f = component('input:focus { height: 9px }'); if (i & 1) field.focus(); e.remove(); f.remove(); } collectNow(); field.blur(); is('they are gone', both(), '5 5');");
    try page.run("const e = component('input { border: 0; padding: 0 } input:focus { height: 9px }'), inside = e.shadowRoot.lastChild; const tall = () => Math.round(inside.getBoundingClientRect().height); tall(); inside.focus(); getComputedStyle(inside).color; is('in its tree', tall(), 9); e.remove(); collectNow(); is('the page', both(), '5 5');");
}

test "bst598 state rules: the layout hears of a state by the rules there are when it moves, whatever sheets came, left or were edited" {
    try helpers.onFreshThread(rules);
}
