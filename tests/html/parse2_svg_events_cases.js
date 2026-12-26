// What begins and ends an SVG animation: events at an element, the begin and the end of other animations, and script; and what keeps it from
// playing (SVG Animations 2 2.9 and 4.2, SMIL Animation 3.6; GitHub #1195).
//
// A case: its name; what is seen; what is in the svg element `s`, which is in a shadow tree of its own, so that each has its own ids; and the
// steps, one after the other. A number is a second that the timeline, which stands still, is taken to: seen is whether the element `r` has the
// animation's fill then. A function does something, with `$` for the elements by their ids: seen is what it gives, if anything.
//
// Chrome 159 and Firefox 162 were asked the same on 2026-12-25 (wpt-results/lanes/parse2/evidence/smil-events-*.txt). They agree in 61 of the 83.
// Where they differ, `F` is before the name where the answer is Firefox's and `C` where it is Chrome's, and why:
// - F: a time that comes from another animation moves with that one, and goes with it (SMIL Animation 3.6.8: "the instance time will maintain a
//   time dependency relationship"); an event and an offset back begins the animation in the past (3.6.4); an escaped hyphen (SMIL 3.0,
//   "Parsing timing specifiers"); what a `switch` did not choose does not play (SVG 2 5.6.1); an attribute that lets an animation play does so
//   when it changes, and nothing begins with one that does not play; and in what a `use` element shows, "each animation element is only triggered by
//   its own target" (SVG 2 5.5.4), and a base that is not in it is the one that the original names;
// - C: what stops an event stops it for an animation too, as for any listener; the instances of an animation begin when script begins it.
// `N` is neither's: a language that is changed on an element around the animation counts at once, as it does for what is drawn.
const NS = 'http://www.w3.org/2000/svg';
const send = (id, type, init) => ($) => { $(id).dispatchEvent(new Event(type, init)); };
const click = (id, init) => send(id, 'click', init);
const set = (id, name, value) => ($) => { $(id).setAttribute(name, value); };
const svgElement = (name, attributes) => { const e = document.createElementNS(NS, name); for (const key in attributes) e.setAttribute(key, attributes[key]); return e; };
const red = (attributes) => `<set attributeName=fill to=red ${attributes} />`;
const rect = (inside, before = '', after = '') => `${before}<rect id=r width=9 height=9>${inside}</rect>${after}`;
const q = '<rect id=q width=9 height=9 />';
const other = (attributes) => `<rect width=9 height=9><set id=a attributeName=fill to=lime ${attributes} /></rect>`;
const wider = (attributes) => `<rect id=r width=9 height=9><set attributeName=width to=50 ${attributes} /></rect>`;
const u = '<use id=u href="#r" />';
const wide = (...ids) => ($) => ids.map((id) => $(id).getBBox().width).join(' ');
const cases = [
  ['a click at the target', '0 -, 1 -, 1 red, 2 red, 2.9 red, 3 -, 4 -', rect(red('begin=click dur=2s')), [0, 1, click('r'), 1, 2, 2.9, 3, 4]],
  ['a click and an offset', '1 -, 1 -, 1.9 -, 2 red, 2.9 red, 3 -', rect(red('begin="click + 1s" dur=1s')), [1, click('r'), 1, 1.9, 2, 2.9, 3]],
  ['F a click and an offset back', '2 -, 2 red, 2.9 red, 3 -', rect(red('begin="click-1s" dur=2s')), [2, click('r'), 2, 2.9, 3]],
  ['F a click and an offset back beyond the end, frozen', '6 -, 6 red, 7 red', rect(red('begin="click-5s" dur=2s fill=freeze')), [6, click('r'), 6, 7]],
  ['a click and an offset back beyond the end', '6 -, 6 -, 7 -', rect(red('begin="click-5s" dur=2s')), [6, click('r'), 6, 7]],
  ['a click at another', '1 -, 1 -, 2 -, 2 red, 3 red', rect(red('begin="q.click"'), q), [1, click('r'), 1, 2, click('q'), 2, 3]],
  ['a click at an element of HTML', '1 -, 1 red, 2 red', rect(red('begin="outside.click"')), [1, click('outside'), 1, 2]],
  ['an event whose name has a hyphen', '1 -, 1 -, 2 -', rect(red('begin="r.some-thing"')), [1, send('r', 'some-thing'), 1, 2]],
  ['F an event whose name has an escaped hyphen', '1 -, 1 red, 2 red', rect(red('begin="r.some\\-thing"')), [1, send('r', 'some-thing'), 1, 2]],
  ['F an id with an escaped hyphen', '1 -, 1 red, 2 red', rect(red('begin="q\\-a.click"'), '<rect id="q-a" width=9 height=9 />'), [1, click('q-a'), 1, 2]],
  ['another case', '1 -, 1 -, 2 -', rect(red('begin=Click')), [1, click('r'), 1, 2]],
  ['a list', '1 -, 1 red, 2 -, 5 red, 6 -', rect(red('begin="5s; click; nonsense 1" dur=1s')), [1, click('r'), 1, 2, 5, 6]],
  ['an end by a click', '1 red, 1 -, 2 -', rect(red('begin=0s end=click dur=9s')), [1, click('r'), 1, 2]],
  ['a begin and an end by a click', '1 -, 1 -, 2 -, 2 red, 3 red, 3 -, 4 -, 4 red, 5 red', rect(red('begin=click end="q.click"'), q), [1, click('q'), 1, 2, click('r'), 2, 3, click('q'), 3, 4, click('r'), 4, 5]],
  ['a click that ends it and begins it', '1 red, 1 red, 2 red, 2 red, 3 red', rect(red('begin="0s; click" end=click dur=9s')), [1, click('r'), 1, 2, click('r'), 2, 3]],
  ['an end by a click, twice', '1 red, 1 -, 2 -, 3 red, 4 red, 4 -, 5 -', rect(red('begin="0s; 3s" end=click dur=2.5s')), [1, click('r'), 1, 2, 3, 4, click('r'), 4, 5]],
  ['an end by a click that was before the begin', '1 -, 1 -, 2 red, 3 red', rect(red('begin="2s" end=click dur=9s')), [1, click('r'), 1, 2, 3]],
  ['two clicks, restart=always', '1 -, 1 red, 2 red, 2 red, 3 red, 3.9 red, 4 -', rect(red('begin=click dur=2s')), [1, click('r'), 1, 2, click('r'), 2, 3, 3.9, 4]],
  ['clicks, restart=whenNotActive', '1 -, 1 red, 2 red, 2 red, 2.9 red, 3 -, 4 -, 4 red, 5 red, 6 -', rect(red('begin=click dur=2s restart=whenNotActive')), [1, click('r'), 1, 2, click('r'), 2, 2.9, 3, 4, click('r'), 4, 5, 6]],
  ['clicks, restart=never', '1 -, 1 red, 2 red, 2 red, 2.9 red, 3 -, 4 -, 4 -, 5 -', rect(red('begin=click dur=2s restart=never')), [1, click('r'), 1, 2, click('r'), 2, 2.9, 3, 4, click('r'), 4, 5]],
  ['two animations of one attribute', '1 -, 1 red, 2 red, 2 lime, 3 lime, 3 red', rect(red('begin=click') + '<set attributeName=fill to=lime begin=dblclick />'), [1, click('r'), 1, 2, send('r', 'dblclick'), 2, 3, click('r'), 3]],
  ['a click within the target, which bubbles', '1 -, 1 red, 2 red', `<g id=r>${q}${red('begin=click')}</g>`, [1, click('q', { bubbles: true }), 1, 2]],
  ['a click within the target, which does not', '1 -, 1 -, 2 -', `<g id=r>${q}${red('begin=click')}</g>`, [1, click('q'), 1, 2]],
  ['C a click that was stopped on its way', '1 -, 1 -, 2 -', `<g id=r>${q}${red('begin=click')}</g>`, [($) => { $('q').addEventListener('click', (e) => e.stopPropagation()); }, 1, click('q', { bubbles: true }), 1, 2]],
  ['C a click that was stopped by a listener there before', '1 -, 1 -, 2 -', rect(''), [($) => { $('r').addEventListener('click', (e) => e.stopImmediatePropagation()); $('r').innerHTML = red('begin=click'); }, 1, click('r'), 1, 2]],
  ['a click that is stopped by a listener that came after', '1 -, 1 red, 2 red', rect(red('begin=click')), [($) => { $('r').addEventListener('click', (e) => e.stopImmediatePropagation()); }, 1, click('r'), 1, 2]],
  ['a click that was prevented', '1 -, 1 red, 2 red', '<rect id=r width=9 height=9 onclick="event.preventDefault()">' + red('begin=click') + '</rect>', [1, click('r', { cancelable: true }), 1, 2]],
  ['a click at a base of another tree', '1 -, 1 -, 2 -', rect(red('begin="in_the_document.click"')), [1, () => { document.getElementById('in_the_document').dispatchEvent(new Event('click')); }, 1, 2]],
  ['begin says another event', '1 -, 1 -, 2 -, 2 red, 3 red', rect(red('id=a begin=click')), [set('a', 'begin', 'dblclick'), 1, click('r'), 1, 2, send('r', 'dblclick'), 2, 3]],
  ['begin says another event, after the click', '1 -, 1 red, 2 red, 2 red, 3 red, 6 -', rect(red('id=a begin=click dur=5s')), [1, click('r'), 1, 2, set('a', 'begin', 'dblclick'), 2, 3, 6]],
  ['begin says another event, a click to come', '1 -, 1 -, 2 -, 2 -, 3 red, 4 red', rect(red('id=a begin="click+2s"')), [1, click('r'), 1, 2, set('a', 'begin', 'dblclick'), 2, 3, 4]],
  ['F begin says another event, a base to come', '1 -, 1 -, 3 -, 4 -', rect(red('id=b begin="a.begin"'), other('begin=3s')), [1, set('b', 'begin', 'dblclick'), 1, 3, 4]],
  ['href says another target', '1 -, 1 -, 2 -, 2 red, 3 red', q + '<rect id=r width=9 height=9 /><set id=a href="#q" attributeName=fill to=red begin=click />', [set('a', 'href', '#r'), 1, click('q'), 1, 2, click('r'), 2, 3]],
  ['the base comes later', '1 -, 1 red, 2 red', rect(red('begin="q.click"')), [($) => { $('s').append(svgElement('rect', { id: 'q' })); }, 1, click('q'), 1, 2]],
  ['the base comes and is clicked at once', '1 -, 1 red, 2 red', rect(red('begin="q.click"')), [1, ($) => { const e = svgElement('rect', { id: 'q' }); $('s').append(e); e.dispatchEvent(new Event('click')); }, 1, 2]],
  ['the base goes', '1 -, 1 -, 2 -', rect(red('begin="q.click"'), q), [($, kept) => { kept.q = $('q'); kept.q.remove(); }, 1, ($, kept) => { kept.q.dispatchEvent(new Event('click')); }, 1, 2]],
  ['the base gives its id to another', '1 -, 1 -, 2 -, 2 red, 3 red', rect(red('begin="q.click"'), q + '<rect id=q2 width=9 height=9 />'), [($, kept) => { kept.old = $('q'); kept.next = $('q2'); kept.old.id = 'x'; kept.next.id = 'q'; }, 1, ($, kept) => { kept.old.dispatchEvent(new Event('click')); }, 1, 2, ($, kept) => { kept.next.dispatchEvent(new Event('click')); }, 2, 3]],
  ['the animation goes and comes', '1 -, 1 -, 2 -, 2 -, 3 -, 3 red, 4 red', rect(red('id=a begin=click')), [($, kept) => { kept.a = $('a'); kept.a.remove(); }, 1, click('r'), 1, 2, ($, kept) => { $('r').append(kept.a); }, 2, 3, click('r'), 3, 4]],
  ['the animation goes to another parent', '1 -, 1 -, 2 -, 2 red', rect(red('id=a begin=click'), '', q), [1, ($) => { $('q').append($('a')); $('a').setAttribute('href', '#r'); }, click('q'), 1, 2, click('r'), 2]],
  ['the svg element goes and comes', '1 -, 1 red, 2 red', rect(red('begin=click')), [($) => { const s = $('s'), parent = s.parentNode; s.remove(); parent.append(s); s.pauseAnimations(); }, 1, click('r'), 1, 2]],
  ['the begin event of another', '0.5 -, 1.5 red, 2 red, 3 red', rect(red('begin="a.beginEvent" dur=5s'), other('begin=1s dur=1s')), [0.5, 1.5, 2, 3]],
  ['the end event of another', '0.5 -, 1.5 -, 2.5 red, 3 red', rect(red('begin="a.endEvent" dur=5s'), other('begin=1s dur=1s')), [0.5, 1.5, 2.5, 3]],
  ['what script sees of it', 'null,null, 1 -', rect(red('begin=click')), [($) => [$('r').onclick, $('r').getAttribute('onclick')].map(String).join(), 1]],
  ['a seek to before a click', '3 -, 3 red, 4.5 -, 1 -, 3 red, 3.5 red, 4.5 -', rect(red('begin=click dur=1s')), [3, click('r'), 3, 4.5, 1, 3, 3.5, 4.5]],
  ['a seek to before a click, while it is active', '3 -, 3 red, 4 red, 1 -, 3 red, 3.5 red', rect(red('begin=click dur=3s')), [3, click('r'), 3, 4, 1, 3, 3.5]],
  ['a seek to within what a click began', '3 -, 3 red, 5 red, 4 red, 5 red, 6.5 -', rect(red('begin=click dur=3s')), [3, click('r'), 3, 5, 4, 5, 6.5]],
  ['a seek to before a beginElement()', '3 -, 3 red, 4.5 -, 1 -, 3 red, 3.5 red, 4.5 -', rect(red('id=a begin=indefinite dur=1s')), [3, ($) => { $('a').beginElement(); }, 3, 4.5, 1, 3, 3.5, 4.5]],
  ['F a base goes before it begins', '1 -, 1 -, 2.9 -, 3 -, 4 -', rect(red('begin="a.begin"'), other('begin=3s')), [1, ($) => { $('a').remove(); }, 1, 2.9, 3, 4]],
  ['F a base goes before it ends', '2 -, 2 -, 3 -, 4 -, 5 -', rect(red('begin="a.end"'), other('begin=1s dur=3s')), [2, ($) => { $('a').remove(); }, 2, 3, 4, 5]],
  ['F a base begins later than it said', '1 -, 1 -, 3.5 -, 4.5 -, 5.5 red, 6.5 -', rect(red('begin="a.begin" dur=1s'), other('begin=3s')), [1, set('a', 'begin', '5s'), 1, 3.5, 4.5, 5.5, 6.5]],
  ['F a base ends sooner than it said', '1 -, 1 red, 1.5 red, 2.5 -, 5.5 -', rect(red('begin="a.end" dur=1s'), other('begin=0s dur=5s')), [1, ($) => { $('a').endElement(); }, 1, 1.5, 2.5, 5.5]],
  ['F a base ends later than it said', '1 -, 1 -, 3.5 -, 5.5 red', rect(red('begin="a.end" dur=1s'), other('begin=0s dur=3s')), [1, set('a', 'dur', '5s'), 1, 3.5, 5.5]],
  ['a base that ends with what it begins', '1 red, 2.5 -, 3.5 -', rect(red('id=b begin=0s end="a.begin"'), other('begin="b.begin+2s"')), [1, 2.5, 3.5]],
  ['its own base', '0 red, 0.5 red, 1.5 -, 2.5 red, 3.5 -, 4.5 red, 5.5 -', rect(red('id=a begin="0s; a.end + 1s" dur=1s')), [0, 0.5, 1.5, 2.5, 3.5, 4.5, 5.5]],
  ['its own base, at once', '0 red, 0.5 red, 1.5 red, 2.5 red', rect(red('id=a begin="0s; a.end" dur=1s')), [0, 0.5, 1.5, 2.5]],
  ['its own base, by its begin', '0 -, 1.5 red, 2.5 -, 3.5 red, 4.5 -, 5.5 red', rect(red('id=a begin="1s; a.begin + 2s" dur=1s')), [0, 1.5, 2.5, 3.5, 4.5, 5.5]],
  ['no language is for it', '0 -, 1 -, 2 -', rect(red('begin=1s dur=2s systemLanguage=x-xl')), [0, 1, 2]],
  ['no language is for what it is in', '0 -, 1 -, 2 -', rect('', '', `<g systemLanguage=x-xl>${red('begin=1s dur=2s href="#r"')}</g>`), [0, 1, 2]],
  ['an extension is asked for', '0 -, 1 -, 2 -', rect(red('begin=1s dur=2s requiredExtensions="http://example.org/none"')), [0, 1, 2]],
  ['an empty list of extensions', '0 -, 1 -, 2 -', rect(red('begin=1s dur=2s requiredExtensions=""')), [0, 1, 2]],
  ['an empty list of languages', '0 -, 1 -, 2 -', rect(red('begin=1s dur=2s systemLanguage=""')), [0, 1, 2]],
  ['F its language comes to be the user\'s', '2 -, 2 red, 3 red', rect(red('id=a begin=1s dur=9s systemLanguage=x-xl')), [2, set('a', 'systemLanguage', 'en'), 2, 3]],
  ['N the language of what it is in comes to be the user\'s', '2 -, 2 red, 3 red', rect('', '', `<g id=g systemLanguage=x-xl>${red('begin=1s dur=9s href="#r"')}</g>`), [2, set('g', 'systemLanguage', 'en'), 2, 3]],
  ['N the language of what it is in is the user\'s no more', '2 red, 2 -, 3 -', rect('', '', `<g id=g systemLanguage=en>${red('begin=1s dur=9s href="#r"')}</g>`), [2, set('g', 'systemLanguage', 'x-xl'), 2, 3]],
  ['F no language is for its base', '2 -, 4 -', rect(red('begin="a.begin"'), other('begin=1s systemLanguage=x-xl')), [2, 4]],
  ['F in what a switch did not choose', '2 -, 3 -', rect('', '', `<switch><g systemLanguage=en></g><g>${red('begin=1s dur=9s href="#r"')}</g></switch>`), [2, 3]],
  ['in what a switch chose', '2 red, 3 red', rect('', '', `<switch><g systemLanguage=x-xl></g><g>${red('begin=1s dur=9s href="#r"')}</g></switch>`), [2, 3]],
  ['F a switch did not choose it', '2 -, 3 -', rect('', '', `<switch><g systemLanguage=en></g>${red('begin=1s dur=9s href="#r"')}</switch>`), [2, 3]],
  ['in what is not displayed', '2 red, 3 red', rect('', '', `<g display=none>${red('begin=1s dur=9s href="#r"')}</g>`), [2, 3]],
  ['a use of what is animated', '0 -, 9 9 9, 2 -, 50 50 50 b b b', `<g id=o>${wider('begin=1s onbegin="begun.push(\'b\')"')}</g><use id=u href="#o" /><use id=v href="#o" />`, [0, wide('o', 'u', 'v'), () => { begun.length = 0; }, 2, ($) => wide('o', 'u', 'v')($) + ' ' + begun.join(' ')]],
  ['a use of what is animated from outside', '2 -, 50 9', '<rect id=r width=9 height=9 /><set href="#r" attributeName=width to=50 begin=1s />' + u, [2, wide('r', 'u')]],
  ['a use of an animation that names its target', '2 -, 50 50', `<g id=r>${q}<set href="#q" attributeName=width to=50 begin=1s /></g>${u}`, [2, wide('q', 'u')]],
  ['a use of two animations of one attribute, the last of which is the one', '0.5 -, 2 -, 50 50', `<rect id=r width=9 height=9><set attributeName=width to=20 begin=1s /><set attributeName=width to=50 begin=1s /></rect>` + u, [0.5, 2, wide('r', 'u')]],
  ['a use, and a click at the target', '1 -, 2 -, 50 9', wider('begin=click') + u, [1, click('r'), 2, wide('r', 'u')]],
  ['a use, and a click at the use', '1 -, 2 -, 9 9', wider('begin=click') + u, [1, click('u'), 2, wide('r', 'u')]],
  ['a use, and a click at a named base', '1 -, 2 -, 50 50', q + wider('begin="q.click"') + u, [1, click('q'), 2, wide('r', 'u')]],
  ['C a use, and a beginElement()', '1 -, 2 -, 50 50', wider('id=a begin=indefinite') + u, [1, ($) => { $('a').beginElement(); }, 2, wide('r', 'u')]],
  ['F a use that comes after the click at the target', '1 -, 2 -, 3 -, 50 9', wider('begin=click'), [1, click('r'), 2, ($) => { $('s').append(svgElement('use', { id: 'u', href: '#r' })); }, 3, wide('r', 'u')]],
  ['C a use that comes after the click at a named base', '1 -, 2 -, 3 -, 50 50', q + wider('begin="q.click"'), [1, click('q'), 2, ($) => { $('s').append(svgElement('use', { id: 'u', href: '#r' })); }, 3, wide('r', 'u')]],
  ['a use of a base and what it begins', '1.5 -, 20 20, 3 -, 50 50', `<g id=o><rect width=9 height=9><set id=a attributeName=width to=20 begin=1s /></rect>${wider('begin="a.begin+1s"')}</g><use id=u href="#o"/>`, [1.5, wide('o', 'u'), 3, wide('o', 'u')]],
  ['F a use, and a base outside what it shows', '1.5 -, 9 9, 3 -, 50 50', other('begin=1s') + wider('begin="a.begin+1s"') + u, [1.5, wide('r', 'u'), 3, wide('r', 'u')]],
  ['a use of what moves and turns', '2 -, 50 50', '<rect id=r width=9 height=9><animateMotion path="M0,0 H100" dur=4s fill=freeze /></rect>' + u, [2, ($) => $('u').getBBox().x + ' ' + $('u').getBBox().x]],
  ['a use that is animated itself', '2 -, 30', '<rect id=r width=9 height=9 /><use id=u href="#r"><set attributeName=x to=30 begin=1s /></use>', [2, ($) => String($('u').getBBox().x)]],
];
