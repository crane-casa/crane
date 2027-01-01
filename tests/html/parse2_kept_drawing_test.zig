//! A drawing that is read twice with nothing changed between the two is kept with what its reads found (dom.svg_geometry `Drawing.begin`), and
//! what is kept is true: after each kind of change the next reads say what a read of a page that changed once more says.
//!
//! Debug builds work out each kept box, place and hit again as well and compare.
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

const drawing =
    \\const markup = `<style id=sheet>
    \\  body { margin: 8px; --w: 2 } svg { display: block } .bar { fill: teal; stroke: red; stroke-width: var(--w) }
    \\  .wide .bar { transform: scale(1.5, 1) } #box:focus-within .bar { ry: 3px; stroke-width: 6px } #tick:checked ~ div .bar { height: 30px }
    \\  @keyframes slide { to { transform: translateX(40px) } } </style><input id=tick type=checkbox>
    \\  <div id=box tabindex=0><div id=above></div><svg id=s width=300 height=200 viewBox="0 0 150 100"><defs><symbol id=sym viewBox="0 0 10 10"><circle id=dot cx=5 cy=5 r=4 /></symbol>
    \\  <clipPath id=cut><rect id=hole x=40 y=40 width=20 height=20 /></clipPath></defs><g id=g transform="translate(5 5)"><rect id=r1 class=bar x=1 y=2 width=20 height=10 />
    \\  <rect id=r2 class=bar x="10%" y=20 width=20 height=10 /><g id=h clip-path="url(#cut)"><path id=p d="M30 30H70V70Z" fill=blue stroke=black stroke-width=3 /></g></g>
    \\  <use id=u href="#sym" x=80 y=10 width=30 height=30 /><polyline id=y points="100,60 120,60 120,90" fill=none stroke=green stroke-width=4 stroke-linejoin=miter /></svg></div>`;
    \\document.body.innerHTML = markup;
    \\const $ = id => document.getElementById(id), round = v => Math.round(v * 1e6) / 1e6 + 0, wrong = [], NS = 'http://www.w3.org/2000/svg';
    \\const make = (tag, attrs) => { const e = document.createElementNS(NS, tag); for (const k in attrs) e.setAttribute(k, attrs[k]); return e; };
    \\const list = (o, names) => names.map(n => round(o[n])).join(' '), box = r => list(r, ['x', 'y', 'width', 'height']), tried = f => { try { return f(); } catch (e) { return e.name; } };
    \\// All that can be asked of the drawing, one line for each element and one for the points. They are those of 231 in a grid at which the changes
    \\// below show, each at two of them where it does at more than one.
    \\const points = [[19.5, 43], [34, 43], [48.5, 81], [63, 24], [77.5, 24], [77.5, 62], [92, 62], [92, 100], [106.5, 100], [121, 119], [121, 138], [135.5, 100], [135.5, 138], [164.5, 43], [164.5, 62], [179, 43], [193.5, 43],
    \\  [222.5, 138], [237, 138], [237, 157]];
    \\const ask = () => {
    \\  const said = [];
    \\  for (const e of $('s').querySelectorAll('g, rect, path, circle, use, polyline, ellipse')) {
    \\    const ctm = e.getCTM(), screen = e.getScreenCTM();
    \\    said.push([e.id || e.localName, box(e.getBoundingClientRect()), box(e.getBBox()), box(e.getBBox({ stroke: true, clipped: true })), list(ctm, 'abcdef'.split('')), list(screen, 'abcdef'.split('')),
    \\      e.getTotalLength ? round(e.getTotalLength()) + ' ' + tried(() => list(e.getPointAtLength(25), ['x', 'y'])) + ' ' + e.isPointInStroke({ x: 30, y: 30 }) + e.isPointInFill({ x: 50, y: 50 }) : ''].join(' | '));
    \\  }
    \\  const at = $('s').getBoundingClientRect(), hits = [];
    \\  for (const [x, y] of points) hits.push(document.elementsFromPoint(at.x + x, at.y + y).slice(0, 3).map(e => e.id || e.localName).join('/'));
    \\  return [...said, hits.join(' ')];
    \\};
    \\let touched = 0;
    \\const check = (what, change) => {
    \\  // A drawing is kept from the second question on, and an `ask` puts many.
    \\  ask();
    \\  change();
    \\  const kept = [ask(), ask()];
    \\  document.body.dataset.touched = ++touched;
    \\  const fresh = ask();
    \\  kept.forEach((lines, i) => { for (const [n, line] of fresh.entries()) if (lines[n] !== line) { wrong.push(`${what}, read ${i + 1}: ${lines[n]?.slice(0, 300)}\n   not ${line.slice(0, 300)}`); break; } });
    \\  return fresh;
    \\};
;

fn changes() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(drawing ++
        \\let hits = ask().at(-1), shown = 0;
        \\const seen = new Set([ask().join()]), told = (what, change) => {
        \\  const all = check(what, change), now = all.join(); if (seen.has(now)) wrong.push(what + ' changed nothing'); seen.add(now);
        \\  if (all.at(-1) !== hits) shown++; hits = all.at(-1);
        \\};
        \\// The attributes, by name and through the objects of the SVG DOM.
        \\told('an attribute', () => $('r1').setAttribute('x', 3));
        \\told('a path', () => $('p').setAttribute('d', 'M30 30H75V75Z'));
        \\told('the points of a polyline', () => $('y').setAttribute('points', '100,60 120,60 125,90'));
        \\told('a viewBox', () => $('s').setAttribute('viewBox', '0 0 160 100'));
        \\told('a transform', () => $('g').setAttribute('transform', 'translate(5 5) rotate(3)'));
        \\told('a base value', () => { $('r1').width.baseVal.value = 25; });
        \\told('an item of a transform', () => { const t = $('s').createSVGTransform(); t.setTranslate(2, 1); $('g').transform.baseVal.appendItem(t); });
        \\told('a shape that a use element shows', () => $('dot').setAttribute('r', 3));
        \\told('what a use element refers to', () => { $('s').querySelector('defs').append(make('g', { id: 'other' })); $('other').append(make('ellipse', { cx: 5, cy: 5, rx: 9, ry: 2 })); $('u').setAttribute('href', '#other'); });
        \\told('a shape of a clip path', () => $('hole').setAttribute('width', 30));
        \\// The style.
        \\told('a property', () => { $('r2').style.width = '31px'; });
        \\told('a rule', () => $('sheet').sheet.insertRule('#r2 { y: 25px }', 0));
        \\told('a declaration of a rule', () => { $('sheet').sheet.cssRules[0].style.y = '28px'; });
        \\told('an adopted sheet', () => { const sheet = new CSSStyleSheet(); sheet.replaceSync('#y { stroke-width: 9px }'); document.adoptedStyleSheets = [sheet]; });
        \\told('a rule of the adopted sheet', () => document.adoptedStyleSheets[0].replaceSync('#y { stroke-width: 7px }'));
        \\told('a variable far above', () => { document.body.style.setProperty('--w', 4); });
        \\told('a class far above', () => { document.body.className = 'wide'; });
        \\// States, which are no attribute.
        \\told('a checked box', () => { $('tick').checked = true; });
        \\told('the focus', () => $('box').focus());
        \\// The tree.
        \\told('an element more', () => $('g').prepend(make('rect', { id: 'r3', x: 60, y: 60, width: 9, height: 9, fill: 'red' })));
        \\told('the order', () => $('g').append($('r3')));
        \\told('one less', () => $('r1').remove());
        \\told('one that is not displayed', () => { $('r2').style.display = 'none'; });
        \\told('one that is only what is in it', () => { $('g').style.display = 'contents'; });
        \\// The layout alone.
        \\told('what is above it', () => { $('above').style.height = '13px'; });
        \\told('how large it is', () => { $('s').style.width = '280px'; });
        \\// An animation's time.
        \\const slide = $('p').animate([{ transform: 'none' }, { transform: 'translateX(20px)' }], 1000); slide.pause();
        \\told('a time of an animation', () => { slide.currentTime = 300; });
        \\told('another time of it', () => { slide.currentTime = 700; });
        \\told('its end', () => slide.cancel() ?? $('p').setAttribute('stroke-width', 5));
        \\const animated = make('animate', { attributeName: 'cx', from: 5, to: 9, dur: '10s', fill: 'freeze' }); $('dot').append(animated); $('u').setAttribute('href', '#sym'); $('s').pauseAnimations();
        \\told('a time of the drawing', () => $('s').setCurrentTime(4));
        \\told('another time of the drawing', () => $('s').setCurrentTime(8));
        \\// An attribute of a box that no point is beside, a path by its far end, two declarations, and what is above it show in the other answers alone.
        \\if (shown !== 26) wrong.push(`${shown} changes show at the points`);
        \\globalThis.answer = wrong.length ? wrong.join('\n') : 'right';
    );
    const answer = try page.evaluate("answer");
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings("right", answer);
}

test "what a drawing that is read again says is true after every kind of change (GitHub #1096)" {
    try helpers.onFreshThread(changes);
}

/// Two drawings in turn, one that leaves the document while it is kept, and one whose picture comes with nothing changed.
fn others() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(drawing ++
        \\const second = make('svg', { id: 'second', width: 50, height: 50 }); second.append(make('rect', { id: 'z', x: 1, y: 1, width: 5, height: 5 })); document.body.append(second);
        \\const of = id => box($(id).getBoundingClientRect()), said = [];
        \\const first = [of('p'), of('z')].join('; ');
        \\for (let i = 0; i < 6; i++) if ([of('p'), of('z')].join('; ') !== first) wrong.push('in turn: ' + i);
        \\for (let i = 0; i < 4; i++) if (of('p') !== first.split('; ')[0]) wrong.push('the first alone: ' + i);
        \\for (let i = 0; i < 4; i++) if (of('z') !== first.split('; ')[1]) wrong.push('the second alone: ' + i);
        \\const z = $('z'); second.remove(); for (let i = 0; i < 4; i++) if (box(z.getBoundingClientRect()) !== '0 0 0 0') wrong.push('out of the document');
        \\document.body.prepend(second); for (let i = 0; i < 4; i++) if (of('z') !== '9 9 5 5') wrong.push('in it again: ' + of('z'));
        \\const png = 'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAQAAAACCAIAAADwyuo0AAAAEElEQVR42mP4z8AARwzIHABvqgf5aN2vpwAAAABJRU5ErkJggg==';
        \\const image = make('image', { id: 'i', x: 10, y: 10 }); second.append(image); image.setAttribute('href', png);
        \\for (let i = 0; i < 4; i++) if (box(image.getBBox()) !== '0 0 0 0') wrong.push('a picture that is not there: ' + box(image.getBBox()));
        \\globalThis.after = () => { for (let i = 0; i < 4; i++) if (box(image.getBBox()) !== '10 10 4 2') wrong.push('the picture: ' + box(image.getBBox())); return wrong.length ? wrong.join('\n') : 'right'; };
    );
    try page.settle();
    const answer = try page.evaluate("after()");
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings("right", answer);
}

test "one drawing is kept at a time, and no longer than it stands (GitHub #1096)" {
    try helpers.onFreshThread(others);
}

/// The characters of a text are in no style and in no attribute (GitHub #1167): what stands on them does not outlive them, whoever writes them.
fn writtenTexts() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.body.innerHTML = '<svg id=s width=400 height=200><g id=g><text id=t x=10 y=50 font-family=Ahem font-size=10>ab<tspan id=u>c</tspan></text></g><path id=line d="M10 100H300" /><text id=o font-family=Ahem font-size=10><textPath href="#line">xyz</textPath></text></svg><p id=p>beside</p>';
        \\const $ = id => document.getElementById(id), box = b => [b.x, b.y, b.width, b.height].join(' '), said = [];
        \\const ask = () => [box($('t').getBBox()), box($('u').getBoundingClientRect()), box($('g').getBBox()), $('t').getNumberOfChars(), document.elementFromPoint(45, 50).id, $('o').getStartPositionOfChar(1).y].join('; ');
        \\const check = (what, change, want) => { for (let i = 0; i < 3; i++) ask(); change(); for (let i = 0; i < 3; i++) if (ask() !== want) said.push(`${what}, read ${i + 1}: ${ask()}\n   not ${want}`); };
        \\document.body.style.margin = 0; $('s').style.display = 'block';
        \\check('as written', () => {}, '10 42 30 10; 30 42 10 10; 10 42 30 10; 3; s; 100');
        \\check('the data of its text', () => { $('t').firstChild.data = 'abab'; }, '10 42 50 10; 50 42 10 10; 10 42 50 10; 5; t; 100');
        \\check('a text behind', () => $('u').after('de'), '10 42 70 10; 50 42 10 10; 10 42 70 10; 7; t; 100');
        \\check('a text that leaves', () => $('t').firstChild.remove(), '10 42 30 10; 10 42 10 10; 10 42 30 10; 3; s; 100');
        \\check('a text of the page', () => { $('p').textContent = 'other'; }, '10 42 30 10; 10 42 10 10; 10 42 30 10; 3; s; 100');
        \\check('its content', () => { $('u').textContent = 'a longer one'; }, '10 42 140 10; 10 42 120 10; 10 42 140 10; 14; u; 100');
        \\check('where it is', () => $('t').setAttribute('dx', 5), '15 42 140 10; 15 42 120 10; 15 42 140 10; 14; u; 100');
        \\check('the path of another one', () => $('line').setAttribute('d', 'M10 120H300'), '15 42 140 10; 15 42 120 10; 15 42 140 10; 14; u; 120');
        \\check('its font', () => $('u').setAttribute('font-size', 5), '15 42 80 10; 15 46 60 5; 15 42 80 10; 14; u; 120');
        \\// Each write is read twice, so that the drawing is kept each time: what is kept of an old one goes.
        \\for (let i = 0; i < 300; i++) { $('u').textContent = 'n'.repeat(1 + i % 7); ask(); if ($('u').getComputedTextLength() !== 5 * (1 + i % 7)) said.push('turn ' + i); }
        \\globalThis.answer = said.length ? said.slice(0, 9).join('\n') : 'right';
    );
    const answer = try page.evaluate("answer");
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings("right", answer);
}

test "a text of a kept drawing that is written anew is measured anew (GitHub #1167)" {
    try helpers.onFreshThread(writtenTexts);
}
