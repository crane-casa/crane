//! What an SVG animation does to an element's style.
//!
//! `<animateTransform>` animates `transform`, a CSS property that has a presentation attribute, and so the animated value is
//! the element's computed `transform` (GitHub #141): in the override style, over every normal declaration and under an
//! important one (SVG Animations 2 2.6), which is where Firefox 162 has it; Chrome 160 has it at the attribute's level.
//! `<animate>` and `<set>` do not animate it.
//!
//! An animated `class` is the class that selectors match (GitHub #140). The attribute stays what it is for whoever reads the
//! attribute: `getAttribute()`, `classList`, `className.baseVal` and an attribute selector. So it is in Chrome 160 and
//! Firefox 162.
const std = @import("std");
const bind621_page = @import("bind621_page.zig");
const settle = @import("loop_settle.zig").settle;
const Fixture = bind621_page.Fixture;

const page =
    \\document.body.textContent = '';
    \\globalThis.sheet = document.head.appendChild(document.createElement('style'));
    \\globalThis.host = document.body.appendChild(document.createElement('section'));
    \\globalThis.named = (node) => { for (const e of node.querySelectorAll('[id]')) globalThis[e.id] = e; };
    \\// An svg element whose timeline stands at `time`.
    \\globalThis.put = (html, time, css = '') => { sheet.textContent = css; host.innerHTML = '<svg id=svg>' + html + '</svg>'; named(host); svg.pauseAnimations(); svg.setCurrentTime(time); };
    \\globalThis.transformOf = (e) => getComputedStyle(e).transform.replace('matrix', '').replace(/[()]/g, '');
    \\globalThis.fillOf = (e) => getComputedStyle(e).fill;
    \\// 'ok', or the first of `wanted`, [what, got, wanted], that is not so.
    \\globalThis.all = (name, wanted) => { for (const [what, got, want] of wanted) if (String(got) !== String(want)) return name + ', ' + what + ': ' + got + ', not ' + want; return 'ok'; };
    \\// Each of `steps`, [name, change, what is so then], one after another.
    \\globalThis.go = (steps) => { for (const [name, change, wanted] of steps) { change(); const said = all(name, wanted()); if (said !== 'ok') return said; } return 'ok'; };
    \\'ok'
;

/// A page that has loaded: its timelines run.
fn start() !Fixture {
    var fixture = try Fixture.start();
    errdefer fixture.stop();
    try settle(fixture.browser);
    try fixture.expectOk(page);
    return fixture;
}

test "an animated transform is the element's computed transform" {
    var fixture = try start();
    defer fixture.stop();
    try fixture.expectOk(
        \\(() => {
        \\  const animated = (rest, to = 'type=scale from=1 to=3') => '<animateTransform attributeName=transform ' + to + ' begin=0s dur=4s ' + rest + ' />';
        \\  const base = 'transform="translate(10 20)"', scale = animated('');
        \\  put([
        \\    `<rect id=replace ${base}>${scale}</rect>`, `<rect id=sum ${base}>${animated('additive=sum')}</rect>`, `<rect id=repeated ${base}>${animated('additive=sum', 'type=translate values="0;30"')}</rect>`,
        \\    `<rect id=rotated>${animated('', 'type=rotate from=0 to=90')}</rect>`, `<rect id=about>${animated('', 'type=rotate from="0 5 5" to="90 5 5"')}</rect>`, `<rect id=skewed>${animated('', 'type=skewX from=0 to=90')}</rect>`,
        \\    `<rect id=two>${animated('', 'type=translate from="0 0" to="20 40"')}${animated('additive=sum')}</rect>`, `<rect id=by ${base}>${animated('', 'type=scale by=1')}</rect>`,
        \\    `<rect id=ruled ${base}>${scale}</rect>`, `<rect id=styled style="transform: scale(5)">${scale}</rect>`, `<rect id=important style="transform: scale(5) !important">${scale}</rect>`,
        \\    `<g id=g>${scale}<rect id=inside /></g>`, `<text id=text>x${scale}</text>`, `<a id=a ${base}>${scale}</a>`, `<clipPath id=clip ${base}>${scale}</clipPath>`,
        \\    `<linearGradient id=gradient gradientTransform="translate(10 20)">${scale.replace('=transform', '=gradientTransform')}</linearGradient>`, `<pattern id=pattern patternTransform="translate(10 20)">${scale.replace('=transform', '=patternTransform')}</pattern>`,
        \\    `<linearGradient id=wrong gradientTransform="translate(10 20)">${scale}</linearGradient>`, `<rect id=broken ${base}>${animated('', 'type=scale values="1;x"')}</rect>`,
        \\    `<rect id=setter ${base}><set attributeName=transform to="scale(2)" begin=0s dur=4s /></rect>`, `<rect id=animate ${base}><animate attributeName=transform values="scale(2);scale(4)" begin=0s dur=4s /></rect>`,
        \\  ].join(''), 2, '#ruled { transform: scale(3) }');
        \\  const twice = '2, 0, 0, 2, 0, 0', still = '1, 0, 0, 1, 10, 20';
        \\  return all('at two seconds of four', [
        \\    ['replace', transformOf(replace), twice], ['additive=sum', transformOf(sum), '2, 0, 0, 2, 10, 20'], ['a sum of moves', transformOf(repeated), '1, 0, 0, 1, 25, 20'],
        \\    ['rotate', transformOf(rotated), '0.707107, 0.707107, -0.707107, 0.707107, 0, 0'], ['rotate about a point', transformOf(about), '0.707107, 0.707107, -0.707107, 0.707107, 5, -2.07107'], ['skewX', transformOf(skewed), '1, 0, 1, 1, 0, 0'],
        \\    ['two of them', transformOf(two), '2, 0, 0, 2, 10, 20'], ['by', transformOf(by), '0.5, 0, 0, 0.5, 10, 20'],
        \\    ['over a rule', transformOf(ruled), twice], ['over the style attribute', transformOf(styled), twice], ['under an important declaration', transformOf(important), '5, 0, 0, 5, 0, 0'],
        \\    ['a g', transformOf(g), twice], ['its child', transformOf(inside), 'none'], ['a text', transformOf(text), twice], ['an a', transformOf(a), twice], ['a clipPath', transformOf(clip), twice],
        \\    ['a gradient', transformOf(gradient), twice], ['a pattern', transformOf(pattern), twice], ['transform of a gradient', transformOf(wrong), still],
        \\    ['a value that is no scale', transformOf(broken), still], ['a set', transformOf(setter), still], ['an animate', transformOf(animate), still],
        \\    ['the attribute', replace.getAttribute('transform'), 'translate(10 20)'], ['its box', (() => { const r = [replace, sum].map((e) => (e.setAttribute('width', 10), e.setAttribute('height', 10), e.getBoundingClientRect())); return [r[0].width, r[1].width, r[1].x - r[0].x, r[1].y - r[0].y]; })(), '20,20,10,20'],
        \\  ]);
        \\})()
    );
}

test "an animated transform follows its attribute, its animation and its timeline" {
    var fixture = try start();
    defer fixture.stop();
    try fixture.expectOk(
        \\(() => {
        \\  put('<rect id=one transform="translate(10 20)"><animateTransform id=move attributeName=transform type=scale from=1 to=3 begin=0s dur=4s additive=sum /></rect><rect id=other />', 2);
        \\  const is = (wanted) => () => [['the computed transform', transformOf(one), wanted], ['animVal', one.transform.animVal.numberOfItems, wanted === 'none' ? 0 : wanted.startsWith('1, 0') ? 1 : 2]];
        \\  return go([
        \\    ['at first', () => {}, is('2, 0, 0, 2, 10, 20')], ['another base', () => one.setAttribute('transform', 'translate(7 8)'), is('2, 0, 0, 2, 7, 8')], ['a base by its list', () => one.transform.baseVal.getItem(0).setTranslate(3, 4), is('2, 0, 0, 2, 3, 4')],
        \\    ['another end', () => move.setAttribute('to', '5'), is('3, 0, 0, 3, 3, 4')], ['a second later', () => svg.setCurrentTime(3), is('4, 0, 0, 4, 3, 4')], ['after its end', () => svg.setCurrentTime(5), is('1, 0, 0, 1, 3, 4')],
        \\    ['frozen', () => move.setAttribute('fill', 'freeze'), is('5, 0, 0, 5, 3, 4')], ['no base', () => one.removeAttribute('transform'), () => [['the computed transform', transformOf(one), '5, 0, 0, 5, 0, 0']]],
        \\    ['on another', () => { other.id = 'target'; move.setAttribute('href', '#target'); svg.setCurrentTime(5); }, () => [['the first', transformOf(one), 'none'], ['the other', transformOf(other), '5, 0, 0, 5, 0, 0']]],
        \\    ['taken away', () => move.remove(), () => [['the other', transformOf(other), 'none']]],
        \\  ]);
        \\})()
    );
}

const class_sheet = ".a { fill: rgb(1, 0, 0) } .b { fill: rgb(2, 0, 0) } [class~=b] { stroke: rgb(3, 0, 0) } .b + rect { fill: rgb(4, 0, 0) } g:has(> .b) { fill: rgb(5, 0, 0) } .b rect { fill: rgb(6, 0, 0) }";

test "an animated class is the class that selectors match" {
    var fixture = try start();
    defer fixture.stop();
    try fixture.expectOk("globalThis.css = '" ++ class_sheet ++ "'; 'ok'");
    try fixture.expectOk(
        \\(() => {
        \\  const set = '<set attributeName=class to=b begin=1s end=2s />';
        \\  put(`<g id=outer><rect id=one class=a>${set}</rect><rect id=next /></g><rect id=none>${set}</rect><g id=holder>${set}<rect id=inner /></g>`, 0, css);
        \\  const live = document.getElementsByClassName('b'), inSvg = svg.getElementsByClassName('b'), wasA = svg.getElementsByClassName('a');
        \\  const before = () => [
        \\    ['fills', [one, next, outer, none, holder, inner].map(fillOf), 'rgb(1, 0, 0),rgb(0, 0, 0),rgb(0, 0, 0),rgb(0, 0, 0),rgb(0, 0, 0),rgb(0, 0, 0)'],
        \\    ['matches', [one.matches('.a'), one.matches('.b'), none.matches('.b'), one.matches(':not(.b)')], 'true,false,false,true'], ['the queries', [document.querySelectorAll('.b').length, svg.querySelectorAll('.a').length, document.querySelector('.b')], '0,1,'],
        \\    ['the collections', [live.length, inSvg.length, wasA.length], '0,0,1'], ['closest', inner.closest('.b'), null], [':has', document.querySelectorAll('g:has(.b)').length, 0], ['animVal', [one, none].map((e) => e.className.animVal), 'a,'],
        \\  ];
        \\  const during = () => [
        \\    ['fills', [one, next, outer, none, holder, inner].map(fillOf), 'rgb(2, 0, 0),rgb(4, 0, 0),rgb(5, 0, 0),rgb(2, 0, 0),rgb(2, 0, 0),rgb(6, 0, 0)'], ['an attribute selector in the sheet', [one, none].map((e) => getComputedStyle(e).stroke), 'none,none'],
        \\    ['matches', [one.matches('.a'), one.matches('.b'), none.matches('.b'), one.matches(':not(.b)')], 'false,true,true,false'],
        \\    ['attribute selectors', [one.matches('[class~=b]'), one.matches('[class=a]'), none.matches('[class]')], 'false,true,false'],
        \\    ['the queries', [[...document.querySelectorAll('.b')].map((e) => e.id), svg.querySelectorAll('.a').length, document.querySelector('.b').id, document.querySelectorAll('g.b').length], 'one,none,holder,0,one,1'],
        \\    ['the collections', [live.length, inSvg.length, wasA.length, document.getElementsByClassName('b').length], '3,3,0,3'], ['closest', inner.closest('.b')?.id, 'holder'], [':has', document.querySelectorAll('g:has(.b)').length, 1],
        \\    ['the attribute', [one.getAttribute('class'), none.getAttribute('class'), one.className.baseVal, one.classList, one.classList.contains('b'), none.classList.length], 'a,,a,a,false,0'], ['animVal', [one, none].map((e) => e.className.animVal), 'b,b'],
        \\  ];
        \\  return go([['before it', () => {}, before], ['at one and a half', () => svg.setCurrentTime(1.5), during], ['after it', () => svg.setCurrentTime(2.5), before], ['again', () => svg.setCurrentTime(1), during], ['and back', () => svg.setCurrentTime(0), before]]);
        \\})()
    );
}

test "an animated class keeps its place while the attribute, the animation and the element change" {
    var fixture = try start();
    defer fixture.stop();
    try fixture.expectOk("globalThis.css = '" ++ class_sheet ++ "'; 'ok'");
    try fixture.expectOk(
        \\(() => {
        \\  put('<rect id=one class=a><set id=way attributeName=class to=b begin=1s /></rect><rect id=next />', 1.5, css);
        \\  const live = document.getElementsByClassName('b');
        \\  const b = (attribute) => () => [['fill', [fillOf(one), fillOf(next)], 'rgb(2, 0, 0),rgb(4, 0, 0)'], ['matches', [one.matches('.b'), one.matches('.a'), one.matches('.c')], 'true,false,false'], ['queries', [document.querySelectorAll('.b').length, document.querySelectorAll('.a, .c').length, live.length], '1,0,1'], ['the attribute', one.getAttribute('class'), attribute], ['the list', one.classList, attribute ?? '']];
        \\  const own = (fill, attribute) => () => [['fill', [fillOf(one), fillOf(next)], fill + ',rgb(0, 0, 0)'], ['matches', one.matches('.b'), false], ['queries', [document.querySelectorAll('.b').length, live.length], '0,0'], ['the attribute', one.getAttribute('class'), attribute]];
        \\  const steps = [
        \\    ['at first', () => {}, b('a')], ['a token more', () => one.classList.add('c'), b('a c')], ['another class', () => one.setAttribute('class', 'c'), b('c')], ['by className', () => { one.className.baseVal = 'a'; }, b('a')],
        \\    ['none', () => one.removeAttribute('class'), b(null)], ['some other attributes', () => { for (let i = 0; i < 300; i++) one.setAttribute('data-' + i, i); }, b(null)], ['a class after them', () => one.setAttribute('class', 'a'), b('a')],
        \\    ['without them', () => { for (let i = 0; i < 300; i++) one.removeAttribute('data-' + i); }, b('a')], ['no attribute at all', () => { for (const n of one.getAttributeNames()) one.removeAttribute(n); }, b(null)], ['the class again', () => one.setAttribute('class', 'a'), b('a')],
        \\  ];
        \\  steps.push(['a copy', () => { globalThis.copy = one.cloneNode(false); svg.append(copy); }, () => [...b('a')(), ['the copy', [copy.matches('.b'), copy.matches('.a'), fillOf(copy), copy.getAttribute('class')], 'false,true,rgb(1, 0, 0),a']]], ['no copy', () => copy.remove(), b('a')]);
        \\  steps.push(['the animation gone', () => way.remove(), own('rgb(1, 0, 0)', 'a')], ['the attribute after it', () => one.setAttribute('class', 'c'), own('rgb(0, 0, 0)', 'c')]);
        \\  return go(steps);
        \\})()
    );
    // An animation that comes, or that another value is given, is sampled at the next frame, as in the browsers.
    try fixture.expectOk("one.append(way); one.setAttribute('class', 'a'); 'ok'");
    try settle(fixture.browser);
    try fixture.expectOk("all('back', [['fill', fillOf(one), 'rgb(2, 0, 0)'], ['matches', one.matches('.b'), true]])");
    try fixture.expectOk("way.setAttribute('to', 'c b'); 'ok'");
    try settle(fixture.browser);
    try fixture.expectOk("all('two classes', [['matches', one.matches('.c.b'), true], ['animVal', one.className.animVal, 'c b'], ['a query', document.querySelectorAll('.c').length, 1]])");
    // The element leaves the document and its animation with it.
    try fixture.expectOk("one.remove(); all('out of the document', [['matches', [one.matches('.b'), one.matches('.a')], 'false,true'], ['queries', document.querySelectorAll('.b').length, 0]])");
    try fixture.expectOk("svg.prepend(one); 'ok'");
    try settle(fixture.browser);
    try fixture.expectOk("all('in it again', [['matches', one.matches('.b'), true], ['fill', [fillOf(one), fillOf(next)], 'rgb(2, 0, 0),rgb(4, 0, 0)']])");
}

test "an animated class goes with each element, and the values of a list are each a class, an empty one too" {
    var fixture = try start();
    defer fixture.stop();
    try fixture.expectOk("globalThis.css = '" ++ class_sheet ++ "'; 'ok'");
    try fixture.expectOk(
        \\(() => {
        \\  // Several elements alike in one tree: each has its own answer.
        \\  put('<g id=rows>' + '<rect class=a />'.repeat(40) + '</g>', 0, css);
        \\  const rows = [...svg.querySelectorAll('rect')], set = (to) => { const s = document.createElementNS('http://www.w3.org/2000/svg', 'set'); for (const [k, v] of [['attributeName', 'class'], ['to', to], ['begin', '1s']]) s.setAttribute(k, v); return s; };
        \\  rows.forEach((row, i) => { if (i % 3 === 0) row.append(set(i % 2 ? 'b' : '')); });
        \\  const wanted = rows.map((_, i) => i % 3 ? 'a' : i % 2 ? 'b' : '-').join('');
        \\  const said = () => rows.map((row) => row.matches('.a') ? 'a' : row.matches('.b') ? 'b' : '-').join('');
        \\  const fills = () => rows.map((row, i) => { const f = fillOf(row); return f === 'rgb(1, 0, 0)' ? 'a' : f === 'rgb(2, 0, 0)' ? 'b' : f === 'rgb(4, 0, 0)' && i % 3 === 1 ? 'a' : '-'; }).join('');
        \\  if (said() !== 'a'.repeat(40)) return 'before: ' + said();
        \\  svg.setCurrentTime(2);
        \\  let answer = all('forty', [['matches', said(), wanted], ['the lists', [svg.querySelectorAll('.a').length, svg.querySelectorAll('.b').length], [...wanted].filter((c) => c === 'a').length + ',' + [...wanted].filter((c) => c === 'b').length], ['fills', fills(), wanted]]);
        \\  if (answer !== 'ok') return answer;
        \\  rows.forEach((row, i) => { if (i % 2) row.remove(); });
        \\  if (svg.querySelectorAll('.b').length !== 0 || svg.querySelectorAll('.a').length !== [...wanted].filter((c, i) => c === 'a' && i % 2 === 0).length) return 'after some left';
        \\
        \\  const animate = (values, dur) => `<rect class=x><animate attributeName=class values="${values}" dur=${dur}s fill=freeze calcMode=discrete /></rect>`;
        \\  put(animate('a;b;', 4) + animate('a;b;;', 3) + animate('a;;b', 3) + animate('c a;b c', 2), 0, css);
        \\  const at = (time) => { svg.setCurrentTime(time); return [...svg.children].map((e) => '"' + e.className.animVal + '" ' + ['a', 'b', 'c', 'x'].filter((c) => e.matches('.' + c)).join('')).join('; '); };
        \\  return all('the values of a list', [
        \\    ['at first', at(0.1), '"a" a; "a" a; "a" a; "c a" ac'], ['at one and a half', at(1.5), '"a" a; "b" b; "" ; "b c" bc'], ['at two and a half', at(2.5), '"b" b; "" ; "b" b; "b c" bc'], ['at the end', at(9), '"b" b; "" ; "b" b; "b c" bc'],
        \\  ]);
        \\})()
    );
}
