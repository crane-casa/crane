//! A style attribute that a script wrote through CSSOM has its text made for its first reader (GitHub #766). Until then all of them
//! have one value number, whatever they say, and what a query or a style walk remembers of a value it remembers by its number: each
//! reads the attribute first (GitHub #689, #667).
const std = @import("std");
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;

const page =
    \\document.body.textContent = '';
    \\globalThis.host = document.body.appendChild(document.createElement('section'));
    \\globalThis.colorAt = (i) => i % 3 ? 'red' : 'blue';
    \\// Sixty rows, whose style attributes nobody has read.
    \\globalThis.rows = () => { host.textContent = ''; return Array.from({ length: 60 }, (_, i) => { const p = host.appendChild(document.createElement('p')); p.className = 'row'; p.style.color = colorAt(i); return p; }); };
    \\globalThis.places = (all, found) => [...found].map((e) => all.indexOf(e)).join();
    \\globalThis.wanted = (color) => Array.from({ length: 60 }, (_, i) => i).filter((i) => colorAt(i) === color).join();
    \\'ok'
;

test "a query tells the style attributes apart that nobody has read" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page);
    try fixture.expectOk(
        \\(() => {
        \\  for (const [selector, color] of [
        \\    ['[style="color: red;"]', 'red'], ['[style="color: blue;"]', 'blue'], ['[STYLE="color: red;"]', 'red'], ['[style*="red"]', 'red'], ['p[style^="color: b"]', 'blue'], ['[style$="red;"].row', 'red'],
        \\    ['[style="color: red;"], .none', 'red'], ['.none, [style*="blue"]', 'blue'], ['[style="color: blue;"], [style="color: green;"], b', 'blue'], [':is([style*="red"], i)', 'red'], ['.row:not([style*="red"])', 'blue'],
        \\    ['section > [style~="red;"]', 'red'], ['.row[style="color: red;"]', 'red'], ['[style="COLOR: RED;" i]', 'red'],
        \\  ]) {
        \\    const other = color === 'red' ? 'blue' : 'red';
        \\    // Asked again and again, in a page that has changed each time and in one that has not: what a query keeps is in use.
        \\    for (let round = 0; round < 5; round++) {
        \\      const say = (what, got, want) => selector + ', round ' + round + ', ' + what + ': ' + got + ', not ' + want;
        \\      let all = rows();
        \\      for (let i = 0; i < 2; i++) { const got = places(all, document.querySelectorAll(selector)); if (got !== wanted(color)) return say('all', got, wanted(color)); }
        \\      all.forEach((p, i) => { p.style.color = colorAt(i) === 'red' ? 'blue' : 'red'; });
        \\      let got = places(all, host.querySelectorAll(selector));
        \\      if (got !== wanted(other)) return say('the colors changed about', got, wanted(other));
        \\      all = rows();
        \\      got = all.indexOf(document.querySelector(selector));
        \\      if (got !== (color === 'red' ? 1 : 0)) return say('the first', got, color === 'red' ? 1 : 0);
        \\      all = rows();
        \\      got = [0, 1, 2, 3].map((i) => all[i].matches(selector) === (colorAt(i) === color) && (all[i + 4].closest(selector) === all[i + 4]) === (colorAt(i + 4) === color)).join();
        \\      if (got !== 'true,true,true,true') return say('matches() and closest()', got, 'true four times');
        \\    }
        \\  }
        \\  return 'ok';
        \\})()
    );
}

test "a rule that names the style attribute tells the ones apart that nobody has read" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page);
    try fixture.expectOk(
        \\(() => {
        \\  document.head.appendChild(document.createElement('style')).textContent = '[style*="red"] { outline: 7px solid } .row[style="color: blue;"] { outline: 5px solid }';
        \\  const widths = (all) => all.map((p) => getComputedStyle(p).outlineWidth).join();
        \\  for (let round = 0; round < 3; round++) {
        \\    const all = rows(), wanted = all.map((_, i) => colorAt(i) === 'red' ? '7px' : '5px').join(), about = all.map((_, i) => colorAt(i) === 'red' ? '5px' : '7px').join();
        \\    if (widths(all) !== wanted) return 'round ' + round + ': ' + widths(all);
        \\    all.forEach((p, i) => { p.style.color = colorAt(i) === 'red' ? 'blue' : 'red'; });
        \\    if (widths(all) !== about) return 'round ' + round + ', the colors changed about: ' + widths(all);
        \\  }
        \\  return 'ok';
        \\})()
    );
}
