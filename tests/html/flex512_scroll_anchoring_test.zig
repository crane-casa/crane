//! What one looks at in a page, and in a box that is scrolled, stays where it is when something above it comes, goes or has another size (CSS Scroll Anchoring 1;
//! GitHub #2249): the scroll position follows, whoever reads it next has the new one, and the page hears of it once, in the next frame.
const std = @import("std");
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

/// For each change: the scroll position of the box right behind it, `then` in the third frame after it, how often it was told of a `scroll` and of a `scrollend`; and
/// between and behind these the position and the scrolls of a box in it, if there is one.
const page_script =
    \\const said = [];
    \\const frames = async () => { for (let k = 0; k < 3; k++) await new Promise(requestAnimationFrame); };
    \\const plain = '<div id=a></div><div id=b></div>' + [1, 2, 3, 4, 5, 6, 7, 8].map((k) => '<p id=p' + k + '>' + k + '</p>').join('');
    \\const rows = {
    \\  'grows above': () => { a.style.height = '90px'; },
    \\  'shrinks above': () => { a.style.height = '20px'; },
    \\  'a box comes above': () => { s.insertAdjacentHTML('afterbegin', '<div style="height: 25px"></div>'); },
    \\  'a box goes above': () => { a.remove(); },
    \\  'one above is not displayed': () => { a.style.display = 'none'; },
    \\  'a margin above': () => { b.style.marginBottom = '15px'; },
    \\  'grows in view': () => { p2.style.height = '130px'; },
    \\  'the first in part grows': () => { p1.style.height = '130px'; },
    \\  'grows below': () => { p5.style.height = '130px'; },
    \\  'grows twice': () => { a.style.height = '90px'; a.style.height = '100px'; },
    \\  'grows and is read, and grows': () => { a.style.height = '90px'; s.scrollTop; a.style.height = '100px'; },
    \\  'grows and is back': () => { a.style.height = '90px'; s.scrollTop; a.style.height = '50px'; },
    \\  'grows, and what is seen goes': () => { a.style.height = '90px'; p1.remove(); p2.remove(); p3.remove(); },
    \\  'grows, and is scrolled': () => { a.style.height = '90px'; s.scrollTop = 300; },
    \\  'grows, and is scrolled by': () => { a.style.height = '90px'; s.scrollBy(0, 10); },
    \\  'grows, with a margin of what is seen': () => { a.style.height = '90px'; p1.style.marginTop = p2.style.marginTop = '4px'; },
    \\  'grows, with a padding of the container': () => { a.style.height = '90px'; s.style.paddingTop = '10px'; },
    \\  'the container is higher': () => { s.style.height = '150px'; a.style.height = '90px'; },
    \\  'grows, with a color of what is seen': () => { a.style.height = '90px'; p1.style.color = p2.style.color = 'red'; },
    \\  'grows, and one above is positioned': () => { a.style.height = '90px'; b.style.position = 'absolute'; },
    \\  'grows, and one below is positioned': () => { a.style.height = '90px'; p8.style.position = 'absolute'; },
    \\  'grows, and one above is relative': () => { a.style.height = '90px'; b.style.position = 'relative'; },
    \\  'grows, and what is seen is relative': () => { a.style.height = '90px'; p1.style.position = p2.style.position = 'relative'; },
    \\  'grows, and what is seen is transformed': () => { a.style.height = '90px'; p1.style.transform = p2.style.transform = 'translateX(3px)'; },
    \\  'more than there is to scroll': () => { a.style.height = '0'; p8.remove(); p7.remove(); p6.remove(); p5.remove(); },
    \\  'the anchor says none': () => { a.style.height = '90px'; },
    \\  'the container says none': () => { a.style.height = '90px'; },
    \\  'the container says none too': () => { s.style.overflowAnchor = 'none'; a.style.height = '90px'; },
    \\  'around it none is said': () => { a.style.height = '90px'; },
    \\  'at its beginning': () => { a.style.height = '90px'; },
    \\  'hidden': () => { a.style.height = '90px'; },
    \\  'clipped to the side': () => { a.style.height = '90px'; },
    \\  'snaps': () => { a.style.height = '90px'; },
    \\  'to the side': () => { a.style.width = '90px'; },
    \\  'vertical lines': () => { a.style.height = 'auto'; a.style.width = '90px'; },
    \\  'from below': () => { a.style.height = '90px'; },
    \\  'rows of a table': () => { r1.style.height = '90px'; },
    \\  'items': () => { a.style.height = '90px'; },
    \\  'a line of text': () => { a.style.height = '90px'; },
    \\  'the words before grow': () => { w.innerHTML = 'one<br>two<br>three'; },
    \\  'one in another': () => { a.style.height = '90px'; },
    \\  'one in another, in the inner one': () => { i1.style.height = '90px'; },
    \\  'one in another, in both': () => { a.style.height = '90px'; i1.style.height = '90px'; },
    \\  'a shadow tree': () => { a.style.height = '90px'; },
    \\  'slotted': () => { a.style.height = '90px'; },
    \\  'a float is what is seen': () => { a.style.height = '90px'; },
    \\  'positioned in it': () => { a.style.height = '90px'; },
    \\  'a rule': () => { t.sheet.insertRule('#a { height: 90px !important }'); },
    \\  'a picture': () => { m.width = 40; m.height = 90; },
    \\  'one below grows, and what is edited is below it': () => { p2.style.height = '130px'; },
    \\  'one below grows, and is under the padding for scrolls': () => { p2.style.height = '130px'; },
    \\  'the first that is seen goes': () => { p1.remove(); },
    \\  'the first that is seen is not displayed': () => { p1.style.display = 'none'; },
    \\  'the first that is seen goes, and one above grows': () => { a.style.height = '90px'; p1.remove(); },
    \\  'the first that are seen go': () => { p1.remove(); p2.style.display = 'none'; },
    \\  'what it is in goes': () => { s.firstChild.style.display = 'none'; },
    \\  'what it is in goes, once it was read': () => { a.style.height = '90px'; s.scrollTop; s.firstChild.remove(); },
    \\  'the first that is seen goes elsewhere': () => { s.append(p1); },
    \\  'a page in a frame': () => {},
    \\};
    \\const forms = {
    \\  'the anchor says none': () => { p1.style.overflowAnchor = 'none'; },
    \\  'the container says none': () => { s.style.overflowAnchor = 'none'; },
    \\  'around it none is said': () => { document.body.style.overflowAnchor = 'none'; },
    \\  'at its beginning': () => { s.style.setProperty('--at', 0); },
    \\  'hidden': () => { s.style.overflow = 'hidden'; },
    \\  'clipped to the side': () => { s.style.overflowX = 'hidden'; },
    \\  'snaps': () => { s.style.scrollSnapType = 'y proximity'; p6.style.scrollSnapAlign = 'start'; },
    \\  'to the side': () => { s.innerHTML = '<div style="display: flex; width: 900px">' + plain + '</div>'; for (const e of s.firstChild.children) e.style.cssText = 'flex: none; width: 100px'; s.scrollLeft = 170; },
    \\  'vertical lines': () => { s.style.writingMode = 'vertical-lr'; for (const e of s.children) e.style.cssText = 'width: 100px; height: auto'; a.style.width = b.style.width = '50px'; s.scrollLeft = 170; },
    \\  'from below': () => { s.style.display = 'flex'; s.style.flexDirection = 'column-reverse'; for (const e of s.children) e.style.flex = 'none'; s.scrollTop = -170; },
    \\  'rows of a table': () => { s.innerHTML = '<table cellpadding=0 cellspacing=0>' + [1, 2, 3, 4, 5, 6, 7, 8].map((k) => '<tr id=r' + k + ' style="height: 60px"><td>' + k + '</td></tr>').join('') + '</table>'; },
    \\  'items': () => { s.style.display = 'grid'; s.style.gridTemplateColumns = '1fr 1fr'; },
    \\  'a line of text': () => { s.innerHTML = '<div id=a></div>' + 'word '.repeat(200); },
    \\  'the words before grow': () => { s.innerHTML = '<div style="line-height: 20px"><span id=w>one</span> ' + 'word<br>'.repeat(40) + '</div>'; },
    \\  'one in another': () => { p2.outerHTML = '<div id=i style="overflow: auto; height: 90px"><div id=i1 style="height: 50px"></div>' + '<div style="height: 40px">x</div>'.repeat(9) + '</div>'; i.scrollTop = 70; },
    \\  'a shadow tree': () => { const h = document.createElement('div'); h.attachShadow({ mode: 'open' }).innerHTML = '<div style="height: 700px"><div style="height: 100px"></div><div style="height: 100px"></div></div>'; p1.before(h); },
    \\  'slotted': () => { const h = document.createElement('div'); h.attachShadow({ mode: 'open' }).innerHTML = '<slot></slot>'; h.append(...s.children); s.append(h); },
    \\  'a float is what is seen': () => { for (const e of [p1, p2, p3]) e.style.cssFloat = 'left'; },
    \\  'positioned in it': () => { s.style.position = 'relative'; p1.before(Object.assign(document.createElement('div'), { id: 'o', textContent: 'o' })); o.style.cssText = 'position: absolute; top: 160px; height: 80px; width: 50px'; for (const e of [p1, p2, p3]) e.style.overflowAnchor = 'none'; },
    \\  'a picture': () => { a.innerHTML = '<img id=m style="display: block">'; a.style.height = 'auto'; },
    \\};
    \\Object.assign(forms, {
    \\  'one below grows, and what is edited is below it': () => { p3.contentEditable = true; p3.focus({ preventScroll: true }); },
    \\  'one below grows, and is under the padding for scrolls': () => { s.style.scrollPaddingTop = '130px'; },
    \\});
    \\forms['what it is in goes'] = forms['what it is in goes, once it was read'] = () => { const h = document.createElement('div'); h.append(a, b, p1); s.prepend(h); };
    \\forms['one in another, in the inner one'] = forms['one in another, in both'] = forms['one in another'];
    \\for (const [name, change] of Object.entries(rows)) {
    \\  document.body.style.overflowAnchor = '';
    \\  document.body.innerHTML = '<style id=t>#s { height: 200px; width: 300px; overflow: auto } #a, #b { height: 50px } p { margin: 0; height: 100px }</style><div id=s>' + plain + '</div>';
    \\  if (forms[name]) forms[name]();
    \\  if (name == 'a page in a frame') {
    \\    document.body.innerHTML = '<iframe id=f style="width: 300px; height: 200px; border: 0"></iframe>'; const w = f.contentWindow; w.document.body.style.margin = 0;
    \\    w.document.body.innerHTML = '<div id=a style="height: 50px"></div><div style="height: 900px"></div>'; const e = w.document.getElementById('a'); w.scrollTo(0, 170); await frames();
    \\    let events = 0; w.onscroll = () => events++; e.style.height = '90px'; const row = [w.scrollY, w.pageYOffset]; await frames(); said.push(name + ': ' + row.concat('then', w.scrollY, w.document.scrollingElement.scrollTop, events).join(' ')); continue;
    \\  }
    \\  if (s.scrollLeft === 0 && s.scrollTop === 0) s.scrollTop = s.style.getPropertyValue('--at') || 170;
    \\  await frames();
    \\  let events = 0, ends = 0, inner = 0; s.onscroll = () => events++; s.onscrollend = () => ends++; const i = document.getElementById('i'); if (i) i.onscroll = () => inner++;
    \\  change();
    \\  const row = [s.scrollTop, s.scrollLeft].concat(i ? [i.scrollTop] : []); await frames(); row.push('then', s.scrollTop, s.scrollLeft, events, ends); if (i) row.push(i.scrollTop, inner);
    \\  said.push(name + ': ' + row.join(' '));
    \\}
;

/// Chrome 160 says these, and so does Safari 27.3, which was not asked for the events, but for a text that a text before it moves (`the words before grow`: 170) and for what is edited (170).
/// Firefox 162 looks at no `padding` or `height` of the container (220 and 210), and sees nothing more in what is edited than in the rest (170). Of a place that went and
/// came back in one task (`grows and is back`) Firefox tells the page, and Chrome does not.
const answers =
    \\grows above: 210 0 then 210 0 1 1
    \\shrinks above: 140 0 then 140 0 1 1
    \\a box comes above: 195 0 then 195 0 1 1
    \\a box goes above: 120 0 then 120 0 1 1
    \\one above is not displayed: 120 0 then 120 0 1 1
    \\a margin above: 185 0 then 185 0 1 1
    \\grows in view: 170 0 then 170 0 0 0
    \\the first in part grows: 170 0 then 170 0 0 0
    \\grows below: 170 0 then 170 0 0 0
    \\grows twice: 220 0 then 220 0 1 1
    \\grows and is read, and grows: 220 0 then 220 0 1 1
    \\grows and is back: 170 0 then 170 0 0 0
    \\grows, and what is seen goes: 170 0 then 170 0 0 0
    \\grows, and is scrolled: 300 0 then 300 0 1 1
    \\grows, and is scrolled by: 220 0 then 220 0 1 1
    \\grows, with a margin of what is seen: 170 0 then 170 0 0 0
    \\grows, with a padding of the container: 170 0 then 170 0 0 0
    \\the container is higher: 170 0 then 170 0 0 0
    \\grows, with a color of what is seen: 210 0 then 210 0 1 1
    \\grows, and one above is positioned: 170 0 then 170 0 0 0
    \\grows, and one below is positioned: 170 0 then 170 0 0 0
    \\grows, and one above is relative: 210 0 then 210 0 1 1
    \\grows, and what is seen is relative: 170 0 then 170 0 0 0
    \\grows, and what is seen is transformed: 170 0 then 170 0 0 0
    \\more than there is to scroll: 120 0 then 120 0 1 1
    \\the anchor says none: 210 0 then 210 0 1 1
    \\the container says none: 170 0 then 170 0 0 0
    \\the container says none too: 170 0 then 170 0 0 0
    \\around it none is said: 210 0 then 210 0 1 1
    \\at its beginning: 0 0 then 0 0 0 0
    \\hidden: 210 0 then 210 0 1 1
    \\clipped to the side: 210 0 then 210 0 1 1
    \\snaps: 210 0 then 210 0 1 1
    \\to the side: 0 170 then 0 170 0 0
    \\vertical lines: 0 210 then 0 210 1 1
    \\from below: -210 0 then -210 0 1 1
    \\rows of a table: 200 0 then 200 0 1 1
    \\items: 210 0 then 210 0 1 1
    \\a line of text: 210 0 then 210 0 1 1
    \\the words before grow: 210 0 then 210 0 1 1
    \\one in another: 210 0 70 then 210 0 1 1 70 0
    \\one in another, in the inner one: 170 0 110 then 170 0 0 0 110 1
    \\one in another, in both: 210 0 110 then 210 0 1 1 110 1
    \\a shadow tree: 210 0 then 210 0 1 1
    \\slotted: 210 0 then 210 0 1 1
    \\a float is what is seen: 210 0 then 210 0 1 1
    \\positioned in it: 170 0 then 170 0 0 0
    \\a rule: 210 0 then 210 0 1 1
    \\a picture: 260 0 then 260 0 1 1
    \\one below grows, and what is edited is below it: 200 0 then 200 0 1 1
    \\one below grows, and is under the padding for scrolls: 200 0 then 200 0 1 1
    \\the first that is seen goes: 70 0 then 70 0 1 1
    \\the first that is seen is not displayed: 70 0 then 70 0 1 1
    \\the first that is seen goes, and one above grows: 110 0 then 110 0 1 1
    \\the first that are seen go: 0 0 then 0 0 1 1
    \\what it is in goes: 0 0 then 0 0 1 1
    \\what it is in goes, once it was read: 0 0 then 0 0 1 1
    \\the first that is seen goes elsewhere: 70 0 then 70 0 1 1
    \\a page in a frame: 210 210 then 210 210 1
;

fn positions() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run("globalThis.all = (async () => { " ++ page_script ++ " return said.join('\\n'); })(); all.then((text) => { globalThis.answer = text; }, (e) => { globalThis.answer = 'THROWN: ' + e; });");
    while (true) {
        try page.settle();
        const is_said = try page.evaluate("String(globalThis.answer !== undefined)");
        defer std.testing.allocator.free(is_said);
        if (std.mem.eql(u8, is_said, "true")) break;
    }
    const said = try page.evaluate("answer");
    defer std.testing.allocator.free(said);
    try std.testing.expectEqualStrings(answers, said);
}

test "what one looks at stays where it is when something above it has another size, comes or goes" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(positions);
}
