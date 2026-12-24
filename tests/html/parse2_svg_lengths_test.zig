//! How long a shape is, where a length along it ends, and whether a point is in it or in its stroke: getTotalLength(), getPointAtLength(),
//! isPointInFill() and isPointInStroke() (SVG 2 4.4.3), which Crane did not have (GitHub #274).
//!
//! Chrome 160, Firefox 162 and Safari 27.3 were asked the same on 2026-12-24. They agree on every straight line here; the lengths of curves
//! are the true ones, of which they are up to 1.1 per cent short. Where they differ, the case says whose answer this is.
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

const script =
    \\const NS = 'http://www.w3.org/2000/svg', n = v => Math.round(v * 100) / 100 + 0, wrong = [];
    \\const tried = f => { try { return f(); } catch (e) { return 'throws ' + e.name; } };
    \\const same = (what, got, want) => { if (got !== want) wrong.push(what + ': ' + got + ' | not ' + want); };
    \\const stage = document.createElement('div'); document.body.append(stage);
    \\const draw = m => { stage.innerHTML = `<svg width=200 height=100>${m}</svg>`; return document.getElementById('r'); };
    \\const make = (tag, attrs) => { const e = document.createElementNS(NS, tag); for (const k in attrs) e.setAttribute(k, attrs[k]); return e; };
    \\const at = (e, d) => tried(() => { const p = e.getPointAtLength(d); return n(p.x) + ' ' + n(p.y); });
    \\// The length, and the points at 0, at 5, in the middle, beyond the end and below 0, which is where 0 is.
    \\const measured = e => { const total = tried(() => e.getTotalLength()); return [n(total), at(e, 0), at(e, 5), at(e, .5 * total || 0), at(e, 1e9)].join('; ') + (at(e, -3) === at(e, 0) ? '' : '; -3 is ' + at(e, -3)); };
    \\const none = '0; ' + Array(4).fill('throws InvalidStateError').join('; ');
    \\const shapes = {
    \\  'a line': ['<line id=r x1=10 y1=10 x2=40 y2=50 />', '50; 10 10; 13 14; 25 30; 40 50'],
    \\  'a line of a point': ['<line id=r x1=10 y1=10 x2=10 y2=10 />', '0; 10 10; 10 10; 10 10; 10 10'],
    \\  'a line in per cent': ['<line id=r x1="10%" y1="10%" x2="20%" y2="10%" />', '20; 20 10; 25 10; 30 10; 40 10'],
    \\  'a rect': ['<rect id=r x=10 y=10 width=30 height=20 />', '100; 10 10; 15 10; 40 30; 10 10'],
    \\  'a round rect': ['<rect id=r x=10 y=10 width=30 height=20 rx=5 />', '91.42; 15 10; 20 10; 35 30; 15 10'],
    \\  'a rounder rect': ['<rect id=r x=10 y=10 width=30 height=20 rx=5 ry=8 />', '89.39; 15 10; 20 10; 35 30; 15 10'],
    \\  'a rect by css': ['<rect id=r style="width: 30px; height: 10px; x: 1px" />', '80; 1 0; 6 0; 31 10; 1 0'],
    \\  'a rect of no size': ['<rect id=r x=10 y=10 />', none],  // Safari has 0 0
    \\  'a rect of no height': ['<rect id=r x=10 y=10 width=20 height=0 />', none],  // Firefox; Chrome has 40, Safari 0 0
    \\  'a circle': ['<circle id=r cx=20 cy=20 r=10 />', '62.83; 30 20; 28.78 24.79; 10 20; 30 20'],
    \\  'a circle of nothing': ['<circle id=r cx=20 cy=20 />', none],
    \\  'an ellipse': ['<ellipse id=r cx=20 cy=20 rx=10 ry=5 />', '48.44; 30 20; 26.92 23.61; 10 20; 30 20'],
    \\  'a polyline': ['<polyline id=r points="0,0 10,0 10,10" />', '20; 0 0; 5 0; 10 0; 10 10'],
    \\  'a polyline of a point': ['<polyline id=r points="3,4" />', '0; 3 4; 3 4; 3 4; 3 4'],
    \\  'a polygon': ['<polygon id=r points="0,0 10,0 10,10" />', '34.14; 0 0; 5 0; 10 7.07; 0 0'],
    \\  'a polygon of nothing': ['<polygon id=r points="" />', none],
    \\  'a closed path': ['<path id=r d="M0 0L30 0L30 40Z" />', '120; 0 0; 5 0; 30 30; 0 0'],
    \\  'two': ['<path id=r d="M0 0H10M20 20V30" />', '20; 0 0; 5 0; 10 0; 20 30'],  // Firefox: 20 20 in the middle
    \\  'two, one closed': ['<path id=r d="M0 0H10V10ZM20 20V30" />', '44.14; 0 0; 5 0; 8.54 8.54; 20 30'],
    \\  'quadratic curves': ['<path id=r d="M0 0Q20 40 40 0T80 0" />', '118.32; 0 0; 2.35 4.42; 40 0; 80 0'],
    \\  'cubic curves': ['<path id=r d="M0 0C0 40 40 40 40 0S80 -40 80 0" />', '160; 0 0; 0.22 4.99; 40 0; 80 0'],
    \\  'a curve that turns on the spot': ['<path id=r d="M0 0C40 40 0 40 40 0" />', '73.14; 0 0; 3.48 3.59; 20 30; 40 0'],
    \\  'a long curve': ['<path id=r d="M0 0C1000 0 0 1000 1000 1000" />', '1676.54; 0 0; 5 0.01; 500 500; 1000 1000'],
    \\  'an arc': ['<path id=r d="M10 10A20 10 30 1 1 30 20" />', '74.15; 10 10; 6.77 6.19; 25.57 -2.75; 30 20'],
    \\  'a circle of arcs': ['<path id=r d="M10 20A10 10 0 0 1 30 20A10 10 0 0 1 10 20" />', '62.83; 10 20; 11.22 15.21; 30 20; 10 20'],
    \\  'moves alone': ['<path id=r d="M5 5M20 30" />', '0; 20 30; 20 30; 20 30; 20 30'],  // Firefox; Chrome and Safari have 5 5
    \\  'a move at the end': ['<path id=r d="M0 0L10 0M50 50" />', '10; 0 0; 5 0; 5 0; 10 0'],  // Firefox: 50 50 beyond the end
    \\  'a path of nothing': ['<path id=r />', none],
    \\  'a path with an error': ['<path id=r d="M0 0L10 0X" />', '10; 0 0; 5 0; 5 0; 10 0'],
    \\  'a path that goes back': ['<path id=r d="M0 0H10H5" />', '15; 0 0; 5 0; 7.5 0; 5 0'],
    \\  'a path by css': ['<path id=r d="M0 0H5" style="d: path(\'M0 0L30 40\')" />', '50; 0 0; 3 4; 15 20; 30 40'],  // Safari: the attribute's
    \\  'with a pathLength': ['<path id=r pathLength=100 d="M10 10L40 50" />', '50; 10 10; 13 14; 25 30; 40 50'],
    \\  'scaled': ['<path id=r d="M10 10L40 50" transform="scale(2)" />', '50; 10 10; 13 14; 25 30; 40 50'],
    \\  'in a g that is not displayed': ['<g display=none><path id=r d="M10 10L40 50" /></g>', '50; 10 10; 13 14; 25 30; 40 50'],
    \\  'in a defs': ['<defs><rect id=r x=10 y=10 width=30 height=20 /></defs>', '100; 10 10; 15 10; 40 30; 10 10'],
    \\  'not displayed': ['<rect id=r x=10 y=10 width=30 height=20 display=none />', '100; 10 10; 15 10; 40 30; 10 10'],  // Safari knows a path alone
    \\};
    \\for (const [name, [markup, want]] of Object.entries(shapes)) same(name, measured(draw(markup)), want);
    \\// In no document: every shape has its length (Firefox); Chrome and Safari know a path's alone.
    \\const loose = [['path', { d: 'M10 10L40 50' }, '50; 10 10; 13 14; 25 30; 40 50'], ['rect', { x: 10, y: 10, width: 30, height: 20 }, '100; 10 10; 15 10; 40 30; 10 10'], ['line', { x1: 10, y1: 10, x2: 40, y2: 50 }, '50; 10 10; 13 14; 25 30; 40 50'],
    \\  ['circle', { cx: 20, cy: 20, r: 10 }, '62.83; 30 20; 28.78 24.79; 10 20; 30 20'], ['polygon', { points: '0,0 10,0 10,10' }, '34.14; 0 0; 5 0; 10 7.07; 0 0'], ['path', {}, none]];
    \\for (const [tag, attrs, want] of loose) { const e = make(tag, attrs); same(tag + ' in no document', measured(e), want); make('svg', {}).append(e); same(tag + ' in an svg element in no document', measured(e), want); }
    \\{ const svg = make('svg', { width: 100 }), e = make('line', { x2: '10%' }); svg.append(e); same('per cent of an svg element in no document', e.getTotalLength(), 10); }
    \\// The argument, and the point: a new one each time.
    \\const line = draw(shapes['a line'][0]);
    \\same('what is given', [undefined, NaN, Infinity, '5', null].map(d => at(line, d)).join(), 'throws TypeError,throws TypeError,throws TypeError,13 14,10 10');
    \\same('no argument', tried(() => line.getPointAtLength()), 'throws TypeError');
    \\const p = tried(() => line.getPointAtLength(5)); p.x = 70; same('the point', [Object.prototype.toString.call(p), p.x, at(line, 5)].join(), '[object SVGPoint],70,13 14');
    \\
    \\// isPointInFill() and isPointInStroke(): the first letter says whether the point is in the fill, the second in the stroke.
    \\const points = [[10, 10], [15, 15], [9, 9], [8, 10], [7.9, 10], [40, 30], [41, 31], [42.5, 31], [25, 20], [0, 0]];
    \\const inside = e => points.map(([x, y]) => tried(() => (e.isPointInFill({ x, y }) ? 'f' : '-') + (e.isPointInStroke({ x, y }) ? 's' : '-'))).join(' ');
    \\const rect = '<rect id=r x=10 y=10 width=30 height=20 ', ring = 'd="M10 10H40V30H10ZM15 15H35V25H15Z" />', stroked = 'fs f- -s -s -- fs -s -- f- --', plain = 'fs f- -- -- -- fs -- -- f- --';
    \\const fills = {
    \\  'a rect': [rect + '/>', plain], 'a stroke of 4': [rect + 'stroke=red stroke-width=4 />', stroked],
    \\  'a stroke of 4, not painted': [rect + 'stroke-width=4 fill=none />', stroked],  // Safari asks for a stroke that is
    \\  'scaled': [rect + 'stroke-width=4 transform="scale(3)" />', stroked], 'dashes': [rect + 'stroke-width=4 stroke-dasharray="5 5" />', plain],
    \\  'a stroke that does not scale': [rect + 'stroke-width=4 transform="scale(2)" vector-effect="non-scaling-stroke" />', 'fs f- -s -- -- fs -s -- f- --'],
    \\  'a stroke of 0': [rect + 'stroke-width=0 />', 'f- f- -- -- -- f- -- -- f- --'],  // Chrome has a hair's breadth of one
    \\  'an open path': ['<path id=r stroke-width=4 d="M10 10H40V30" />', 'fs -- -- -- -- fs -- -- f- --'],
    \\  'evenodd': ['<path id=r fill-rule=evenodd ' + ring, 'fs fs -- -- -- fs -- -- -- --'], 'nonzero': ['<path id=r clip-rule=evenodd ' + ring, 'fs fs -- -- -- fs -- -- f- --'],
    \\  'a line': ['<line id=r x1=10 y1=10 x2=40 y2=10 stroke-width=4 />', 'fs -- -- -- -- -- -- -- -- --'],
    \\  'round caps': ['<line id=r x1=10 y1=10 x2=40 y2=10 stroke-width=4 stroke-linecap=round />', 'fs -- -s -s -- -- -- -- -- --'],
    \\  'no size': ['<rect id=r x=10 y=10 />', '-- -- -- -- -- -- -- -- -- --'],
    \\  'hidden, and nothing for a pointer': [rect + 'visibility=hidden pointer-events=none />', plain], 'clipped': ['<clipPath id=c><rect width=2 height=2 /></clipPath>' + rect + 'clip-path="url(#c)" />', plain],
    \\  'not displayed': [rect + 'display=none />', plain],  // Firefox; Chrome and Safari have nothing in it
    \\};
    \\for (const [name, [markup, want]] of Object.entries(fills)) same('in ' + name, inside(draw(markup)), want);
    \\same('in a path in no document', inside(make('path', { d: 'M10 10H40V30H10Z', stroke: 'red' })), 'f- f- -- -- -- f- -- -- f- --');  // Firefox
    \\const corner = draw('<rect id=r width=30 height=20 stroke-width=4 />');
    \\same('points given', [undefined, null, {}, { x: NaN }, { x: Infinity, y: 1 }, { y: 5 }, { x: 5, y: 5, w: 2 }, 5].map(q => tried(() => (corner.isPointInFill(q) ? 'f' : '-') + (corner.isPointInStroke(q) ? 's' : '-'))).join(), 'fs,fs,fs,--,--,fs,f-,throws TypeError');
    \\same('no point', corner.isPointInFill() + ' ' + corner.isPointInStroke(), 'true true');
    \\globalThis.answer = wrong.length + ' wrong' + (wrong.length ? '\n' + wrong.join('\n') : '');
;

fn lengths() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(script);
    const answer = try page.evaluate("answer");
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings("0 wrong", answer);
}

test "a shape has a length, points along it, an inside and a stroke (GitHub #274)" {
    try helpers.onFreshThread(lengths);
}

/// SVG 2 5.13.2: four that "are all deprecated and defined to have no effect", and deselectAll().
fn deprecated() !void {
    const page = try helpers.Page.open();
    defer page.close();
    const said = try page.evaluate(
        \\(() => {
        \\  document.body.innerHTML = '<svg><svg id=inner></svg></svg><p>text</p>';
        \\  const svg = document.querySelector('svg'), selection = getSelection(), tried = f => { try { return f(); } catch (e) { return e.name; } };
        \\  const said = [svg.suspendRedraw(100), svg.suspendRedraw(0), svg.unsuspendRedraw(1), svg.unsuspendRedrawAll(), svg.forceRedraw(), tried(() => svg.suspendRedraw()), tried(() => svg.unsuspendRedraw())];
        \\  for (const e of [svg, inner]) { selection.selectAllChildren(document.querySelector('p')); said.push(selection.rangeCount + ' ' + e.deselectAll() + ' ' + selection.rangeCount); }
        \\  said.push(document.implementation.createHTMLDocument('').adoptNode(svg).deselectAll());
        \\  return said.map(String).join();
        \\})()
    );
    defer testing.allocator.free(said);
    try testing.expectEqualStrings("1,1,undefined,undefined,undefined,TypeError,TypeError,1 undefined 0,1 undefined 0,undefined", said);
}

test "the deprecated members of an svg element are there (GitHub #274)" {
    try helpers.onFreshThread(deprecated);
}
