//! What an element answers for a custom property when one above it changes: its own value where it declares one, and its parent's else.
//!
//! A new value goes down the tree to the styles that did not read it, with no style resolved for it (dom/style/custom_carry.zig). Two styles were left with
//! a wrong one:
//!
//! - an element's own, `--w: 5px`, was lost. Another element above it had had that very value once, so that the element's value was its parent's; when that
//!   one took another, the element's custom properties came to the same as before and it went on with the record it had, which is one over its
//!   parent's OLD values. The next new value from above was then written over its own;
//! - a style that asked for a state, `:focus` or `:hover`, was passed over while the state was elsewhere, since it is resolved again when it is read. Once the
//!   state was back it was not: it stood again, and had the value from before. (An update of the styles between the two hides it, and a focus that scrolls
//!   makes one.)
const std = @import("std");
const Fixture = @import("bind621_page.zig").Fixture;

test "an element's own value of a custom property stands whatever values the ones above it take" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\{
        \\  el.innerHTML = '<div id=above><div id=middle style="--d: 1"><b id=own style="--w: 5px"><i id=under></i></b></div></div>';
        \\  const [above, middle, own, under] = ['above', 'middle', 'own', 'under'].map((id) => document.getElementById(id)), bad = [];
        \\  const valueOf = (e) => getComputedStyle(e).getPropertyValue('--w');
        \\  for (const value of ['5px', '7px', '9px', '5px', '3px', '', '5px', '8px', '7px']) {
        \\    above.style.setProperty('--w', value);
        \\    if (valueOf(middle) !== value) bad.push('the one between has ' + valueOf(middle) + ' for ' + value);
        \\    if (valueOf(own) !== '5px' || valueOf(under) !== '5px') bad.push(value + ' above: ' + valueOf(own) + ' and ' + valueOf(under));
        \\  }
        \\  bad.length === 0 ? 'ok' : bad.join('; ');
        \\}
    );
}

test "a style that a state is asked for has the values of now when the state is back" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\document.head.appendChild(document.createElement('style')).textContent = '#one:focus ~ p { z-index: 1 } #one:focus ~ div::before { content: "a" }';
        \\el.innerHTML = '<input id=one><input id=two><p id=asks></p><div id=boxed></div>';
        \\globalThis.valueOf = (id, pseudo) => getComputedStyle(document.getElementById(id), pseudo).getPropertyValue('--x');
        \\globalThis.focusOn = (id) => document.getElementById(id).focus({ preventScroll: true });
        \\globalThis.write = (value) => { document.documentElement.style.setProperty('--x', value); getComputedStyle(document.documentElement).color; };
        \\globalThis.three = () => [valueOf('asks'), valueOf('boxed'), valueOf('boxed', '::before')].join(); 'ok'
    );
    // The focus goes to another, and comes back.
    try fixture.expectOk(
        \\{
        \\  const bad = [];
        \\  for (let i = 0; i < 4; i++) {
        \\    focusOn('one'); three(); focusOn('two'); write('v' + i); focusOn('one');
        \\    if (three() !== `v${i},v${i},v${i}`) bad.push('v' + i + ': ' + three());
        \\  }
        \\  bad.length === 0 ? 'ok' : bad.join('; ');
        \\}
    );
    // It comes, and goes again.
    try fixture.expectOk(
        \\{
        \\  const bad = []; document.activeElement.blur(); three();
        \\  for (let i = 0; i < 4; i++) {
        \\    focusOn('one'); write('w' + i); document.activeElement.blur();
        \\    if (three() !== `w${i},w${i},w${i}`) bad.push('w' + i + ': ' + three());
        \\  }
        \\  bad.length === 0 ? 'ok' : bad.join('; ');
        \\}
    );
}

test "every element answers its own value or its parent's, whatever is declared, moved and focused" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    // The model: what each element declares, and from it what each answers. The elements, the names and the values are few, so that one above
    // often has what one below declares, and another right after.
    try fixture.expectOk(
        \\document.head.appendChild(document.createElement('style')).textContent = '#one:focus ~ div .asks { z-index: 1 } .reads { margin-left: var(--b, 0px) } .rule { --c: 2px }';
        \\el.innerHTML = '<input id=one><input id=two><div id=tree></div>';
        \\globalThis.names = ['--a', '--b', '--c']; globalThis.tree = document.getElementById('tree'); globalThis.fields = ['one', 'two'].map((id) => document.getElementById(id));
        \\globalThis.answers = (e, name) => { for (let at = e; at !== el; at = at.parentNode) { const own = at.style.getPropertyValue(name); if (own) return own; if (name === '--c' && at.classList.contains('rule')) return '2px'; } return ''; };
        \\globalThis.play = (seed) => {
        \\  const next = (n) => { seed ^= seed << 13; seed ^= seed >>> 17; seed ^= seed << 5; return (seed >>> 0) % n; };
        \\  tree.textContent = ''; const all = [tree], said = [];
        \\  for (let i = 1; i < 7; i++) { const e = document.createElement('div'); e.className = ['', 'asks', 'reads', 'rule', 'asks rule'][next(5)]; all.push(all[Math.max(0, i - 1 - next(2))].appendChild(e)); }
        \\  for (let step = 0; step < 80; step++) {
        \\    const e = all[next(all.length)], name = names[next(3)], value = next(6) ? ['1px', '2px'][next(2)] : '';
        \\    switch (next(8)) {
        \\      case 0: fields[next(2)].focus({ preventScroll: true }); said.push('focus'); break;
        \\      case 1: if (document.activeElement) document.activeElement.blur(); said.push('blur'); break;
        \\      case 2: { const to = all[next(all.length)]; if (e !== tree && !e.contains(to)) { to.appendChild(e); said.push(all.indexOf(e) + ' into ' + all.indexOf(to)); } break; }
        \\      default: e.style.setProperty(name, value); said.push(all.indexOf(e) + ' ' + name + ' ' + value);
        \\    }
        \\    for (const one of next(3) ? all : [all[next(all.length)]]) for (const asked of names) {
        \\      const got = getComputedStyle(one).getPropertyValue(asked), want = answers(one, asked);
        \\      if (got !== want) return step + ': ' + all.indexOf(one) + ' answers ' + asked + ' ' + got + ', not ' + want + ' after ' + said.slice(-6).join(', ');
        \\    }
        \\  }
        \\  return 'ok';
        \\};
        \\'ok'
    );
    for (1..25) |seed| {
        var source: [40]u8 = undefined;
        try fixture.expectOk(try std.fmt.bufPrint(&source, "play({d})", .{seed * 7919}));
    }
}
