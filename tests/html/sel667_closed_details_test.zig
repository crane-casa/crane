//! A closed `<details>` shows its first `<summary>` and nothing else (HTML 15.5.5): the rest is in a slot of the element's own
//! shadow tree with `content-visibility: hidden`. It takes no room, is not hit, is not visible and cannot be focused, and
//! keeps its computed style (GitHub #713). A script that asks for its geometry is given what it would have, as of any contents
//! that `content-visibility: hidden` skips (CSS Contain 2 4; WPT closed-details-layout-apis.tentative.html). The figures are
//! Chrome 160's.
const std = @import("std");
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;

const page =
    \\document.body.textContent = '';
    \\document.head.appendChild(document.createElement('style')).textContent = 'body { margin: 0 } summary { height: 20px; list-style: none } .in { width: 100px; height: 50px }';
    \\globalThis.host = document.body.appendChild(document.createElement('section'));
    \\globalThis.named = (node) => { for (const e of node.querySelectorAll('[id]')) globalThis[e.id] = e; };
    \\globalThis.put = (html) => { host.innerHTML = html; named(host); };
    \\globalThis.box = (e) => { const r = e.getBoundingClientRect(), n = e.getClientRects().length; return [r.x, r.y, r.width === innerWidth ? 'all' : r.width, r.height].join(' ') + (n === 1 ? '' : ', ' + n + ' rects'); };
    \\globalThis.at = (y) => (document.elementFromPoint(5, y) || {}).id;
    \\// 'ok', or the first of `wanted`, [what, got, wanted], that is not so.
    \\globalThis.all = (name, wanted) => { for (const [what, got, want] of wanted) if (String(got) !== String(want)) return name + ', ' + what + ': ' + got + ', not ' + want; return 'ok'; };
    \\// Each of `steps`, [name, change, what is so then], one after another.
    \\globalThis.go = (steps) => { for (const [name, change, wanted] of steps) { change(); const said = all(name, wanted()); if (said !== 'ok') return said; } return 'ok'; };
    \\'ok'
;

test "a closed details takes the room of its first summary, and the rest of it is not shown" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page);
    try fixture.expectOk(
        \\(() => {
        \\  put('<details id=dt><summary id=sm>S</summary><div id=part class=in><button id=btn>B</button></div></details><div id=after class=in></div>');
        \\  const closed = () => [
        \\    ['the details', box(dt), '0 0 all 20'], ['the summary', box(sm), '0 0 all 20'], ['what follows', box(after), '0 20 100 50'], ['a hit', at(25), 'after'],
        \\    ['its height', dt.offsetHeight + ' ' + dt.scrollHeight + ' ' + document.documentElement.scrollHeight, '20 20 ' + innerHeight],
        \\    ['checkVisibility()', [dt, sm, part, btn, after].map((e) => e.checkVisibility()), 'true,true,false,false,true'],
        \\    ['display', [part, btn].map((e) => getComputedStyle(e).display), 'block,inline-block'],
        \\    ['focus', (btn.focus(), document.activeElement === btn), false],
        \\    // Asked for, and then all of it again.
        \\    ['its geometry', box(part) + '; ' + part.offsetWidth + ' ' + part.offsetHeight, '0 20 100 50; 100 50'], ['the button is in it', btn.getBoundingClientRect().y, 20],
        \\    ['the details after', box(dt), '0 0 all 20'], ['what follows after', box(after), '0 20 100 50'], ['a hit after', at(25), 'after'], ['its scroll height after', dt.scrollHeight, 20], ['checkVisibility() after', part.checkVisibility(), false],
        \\  ];
        \\  const open = () => [
        \\    ['the details', box(dt), '0 0 all 70'], ['its contents', box(part), '0 20 100 50'], ['what follows', box(after), '0 70 100 50'], ['a hit', at(65), 'part'],
        \\    ['checkVisibility()', [part, btn].map((e) => e.checkVisibility()), 'true,true'], ['focus', (btn.focus(), document.activeElement === btn), true], ['blur', (btn.blur(), document.activeElement === btn), false],
        \\  ];
        \\  return go([
        \\    ['closed', () => {}, closed], ['opened', () => { dt.open = true; }, open], ['closed again', () => { dt.open = false; }, closed], ['opened by its attribute', () => dt.setAttribute('open', ''), open],
        \\    ['closed by its attribute', () => dt.toggleAttribute('open'), closed], ['a click on the summary', () => sm.click(), open], ['and another', () => sm.click(), closed],
        \\  ]);
        \\})()
    );
}

test "a details' first summary leads, wherever it stands and whatever comes and goes" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page);
    for ([_][]const u8{ "", " open" }) |open| {
        var buffer: [2048]u8 = undefined;
        try fixture.expectOk(try std.fmt.bufPrint(&buffer,
            \\(() => {{
            \\  put('<details id=dt style="line-height: 18px"{s}><p id=para class=in style="margin: 0"></p>text<summary id=one>1</summary><summary id=two>2</summary></details><div id=after class=in></div>');
            \\  // `height`: of what is beside the leading summary. The text takes a line of 18.
            \\  const lead = (summary, height) => () => [['the first', box(summary), '0 0 all 20'], ['the paragraph', box(para), '0 20 100 50'], ['what follows', box(after), '0 ' + (dt.open ? 20 + height : 20) + ' 100 50']];
            \\  return go([
            \\    ['at first', () => {{}}, lead(one, 88)],
            \\    ['the first one goes', () => one.remove(), lead(two, 68)],
            \\    ['one comes last', () => dt.append(one), lead(two, 88)],
            \\    ['it goes first', () => dt.prepend(one), lead(one, 88)],
            \\    ['more contents', () => {{ para.insertAdjacentHTML('afterend', '<div id=more class=in></div>'); named(dt); }}, lead(one, 138)],
            \\    ['less', () => more.remove(), lead(one, 88)],
            \\    ['both go', () => {{ one.remove(); two.remove(); }}, () => [['a line for the legend', dt.offsetHeight, dt.open ? 86 : 18], ['the paragraph', box(para), '0 18 100 50']]],
            \\    ['one comes', () => para.after(two), lead(two, 68)],
            \\  ]);
            \\}})()
        , .{open}));
    }
}

test "what content-visibility: hidden skips has its geometry when it is asked for, and shows nothing" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page);
    try fixture.expectOk(
        \\(() => {
        \\  put('<div id=skip style="content-visibility: hidden"><div id=part class=in style="margin: 10px 0 0 5px"><i id=far style="position: absolute; top: 3px; left: 4px; width: 7px; height: 2000px"></i></div></div><div id=after class=in></div>');
        \\  const wanted = () => [
        \\    ['the box', box(skip), '0 0 all 0'], ['what follows', box(after), '0 0 100 50'], ['a hit', at(12), 'after'], ['the page', document.documentElement.scrollHeight, innerHeight], ['checkVisibility()', part.checkVisibility(), false],
        \\    ['its geometry', box(part), '5 10 100 50'], ['of one out of the flow', box(far), '4 3 7 2000'], ['the box after', box(skip), '0 0 all 0'], ['what follows after', box(after), '0 0 100 50'], ['a hit after', at(12), 'after'], ['the page after', document.documentElement.scrollHeight, innerHeight],
        \\  ];
        \\  return go([
        \\    ['skipped', () => {}, wanted],
        \\    ['shown', () => { skip.style.contentVisibility = 'visible'; }, () => [['the box', skip.getBoundingClientRect().y + ' ' + skip.offsetHeight, '10 50'], ['its contents', box(part), '5 10 100 50'], ['what follows', box(after), '0 60 100 50'], ['a hit', at(12), 'far']]],
        \\    ['skipped again', () => { skip.style.contentVisibility = 'hidden'; }, wanted],
        \\    ['changed meanwhile', () => { part.style.height = '30px'; }, () => [['its geometry', box(part), '5 10 100 30'], ['what follows', box(after), '0 0 100 50']]],
        \\  ]);
        \\})()
    );
}

test "closed details in one another, each with its geometry" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page);
    try fixture.expectOk(
        \\(() => {
        \\  put('<details id=dt><summary>S</summary><details id=inner1><summary id=sm>S</summary><div id=part class=in></div></details><div id=last class=in></div></details><div id=after class=in></div>');
        \\  return go([
        \\    ['closed', () => {}, () => [['what follows', box(after), '0 20 100 50'], ['the inner contents', box(part), '0 40 100 50'], ['what follows the inner one', box(last), '0 40 100 50'], ['what follows after', box(after), '0 20 100 50']]],
        \\    ['the inner one opened', () => { inner1.open = true; }, () => [['the inner one', box(inner1), '0 20 all 70'], ['what follows the inner one', box(last), '0 90 100 50'], ['what follows', box(after), '0 20 100 50'], ['visible', part.checkVisibility(), false]]],
        \\    ['both', () => { dt.open = true; }, () => [['what follows', box(after), '0 140 100 50'], ['visible', part.checkVisibility(), true]]],
        \\  ]);
        \\})()
    );
}
