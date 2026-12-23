//! Lane bind621 (GitHub #621): a radio button's group is found by its name, not by a walk of the page.
//!
//! Each button that is checked unchecks the others of its group (HTML 4.10.5.1.16), and :indeterminate and the validation of a
//! required button ask for the group too. For a button with no form each of these walked every node of the page: 400 groups in a
//! page of 20,000 elements were 32 ms of an innerHTML and 76 ms of clicks (Chrome 160: 0.8 and 1.8).
//!
//! - a button that comes in checked, is set, is clicked, is matched or is validated takes as many steps in a large page as in a
//!   small one, with no form and in one form around them all;
//! - the group is the buttons of the same tree, owner and name, whatever comes, goes, moves or is renamed: the page's own script
//!   asks it of every button, checked in Chrome 160 too.
const std = @import("std");
const testing = std.testing;
const instruction_count = @import("instruction_count");
const Fixture = @import("bind621_page.zig").Fixture;

/// The instructions of `source`, which answers "ok", in a page of `others` elements and eighty groups of two buttons, below `outer`.
fn instructionsOf(outer: []const u8, others: usize, source: []const u8) !u64 {
    var fixture = try Fixture.start();
    defer fixture.stop();
    var setup: [1024]u8 = undefined;
    try fixture.expectOk(try std.fmt.bufPrint(&setup,
        \\globalThis.groups = (name, checked) => Array.from({{ length: 80 }}, (_, i) => `<p><input type=radio name=${{name}}${{i}} ${{checked}}><input type=radio name=${{name}}${{i}} required></p>`).join('');
        \\globalThis.made = document.createElement('{s}'); made.innerHTML = '<p>text</p>'.repeat({d}) + '<div>' + groups('n', 'checked') + '</div><div></div>'; document.body.append(made);
        \\globalThis.rows = [...made.querySelectorAll('div:first-of-type > p')]; globalThis.out = made.lastChild;
        \\// The first questions may walk the page.
        \\for (const row of rows.slice(0, 4)) row.lastChild.checked = true;
        \\rows.length === 80 && !rows[0].firstChild.checked ? 'ok' : 'no groups'
    , .{ outer, others }));
    try fixture.collect();
    var counter = try instruction_count.Counter.start();
    defer counter.deinit();
    try fixture.expectOk(source);
    return counter.read();
}

test "a group is found as fast in a large page as in a small one" {
    const each = "let k = 0; for (const row of rows.slice(4)) { const [a, b] = row.children; ";
    const all = " } k === 76 ? 'ok' : 'k=' + k";
    const cases = [_]struct { []const u8, []const u8 }{
        .{ "div", each ++ "b.checked = true; if (!a.checked) k++;" ++ all },
        .{ "div", each ++ "b.click(); if (!a.checked) k++;" ++ all },
        .{ "div", each ++ "a.checked = false; if (b.matches(':indeterminate')) k++;" ++ all },
        .{ "div", each ++ "a.checked = false; if (!b.checkValidity()) k++;" ++ all },
        .{ "div", "out.innerHTML = groups('more', 'checked'); out.children.length === 80 ? 'ok' : 'none'" },
        .{ "form", each ++ "b.checked = true; if (!a.checked) k++;" ++ all },
        .{ "form", each ++ "a.checked = false; if (b.matches(':indeterminate')) k++;" ++ all },
    };
    inline for (cases) |case| {
        // Each is the least of up to three: what the collector left to its threads this one may have to do, on a machine that is busy.
        var least: [2]u64 = @splat(std.math.maxInt(u64));
        const as_long = for (0..3) |_| {
            for ([_]usize{ 3_000, 12_000 }, &least) |others, *count| count.* = @min(count.*, try instructionsOf(case[0], others, case[1]));
            if (least[1] < least[0] * 3 / 2) break true;
        } else false;
        errdefer std.debug.print("in a {s}: {s}\n{d} instructions among 3,000 other elements, {d} among 12,000\n", .{ case[0], case[1], least[0], least[1] });
        try testing.expect(as_long);
    }
}

/// `is(want)`: which of the page's buttons are checked, by their IDs in tree order; `set(id)` checks one and says who is left.
const rules =
    \\globalThis.bad = [];
    \\globalThis.is = (want, root = document) => { const got = [...root.querySelectorAll('input:checked')].map((e) => e.id).join(''); if (got !== want) bad.push('checked: ' + got + ', not ' + want); };
    \\globalThis.set = (id, want) => { $(id).checked = true; is(want); };
    \\globalThis.said = () => bad.length === 0 ? 'ok' : bad.slice(0, 5).join('; ');
    \\globalThis.begin = () => {
    \\  bad = [];
    \\  const button = (id, name) => `<input type=radio id=${id} name=${name}>`;
    \\  document.body.innerHTML = '<div id=top>' + button('a', 'n') + button('b', 'n') + '<p id=inner>' + button('c', 'n') + button('d', 'm') + '</p></div><form id=f>' + button('e', 'n') + button('g', 'n') + '</form><div id=out></div>';
    \\  const kept = {}; for (const e of document.querySelectorAll('[id]')) kept[e.id] = e;
    \\  globalThis.$ = (id) => kept[id];
    \\  // Asked often enough that the page's list of names is made.
    \\  for (let i = 0; i < 3; i++) { set('a', 'a' + (i ? 'g' : '')); set('b', 'b' + (i ? 'g' : '')); set('e', 'be'); set('g', 'bg'); }
    \\  set('d', 'bdg');
    \\};
    \\'ok'
;

const ways = [_][]const u8{
    "set('c', 'cdg'); set('a', 'adg')",
    "$('c').name = 'x'; set('c', 'bcdg'); $('c').name = 'n'; is('cdg'); set('a', 'adg')",
    "$('d').name = 'n'; is('dg'); set('b', 'bg')",
    "$('d').name = ''; set('d', 'bdg'); $('b').name = ''; set('a', 'abdg')",
    "$('a').type = 'checkbox'; set('a', 'abdg'); $('a').type = 'radio'; is('adg')",
    "$('a').remove(); $('a').checked = true; is('bdg'); $('top').append($('a')); is('dag'); set('b', 'bdg')",
    "$('inner').remove(); $('c').checked = true; is('bg'); $('out').append($('inner')); is('gcd')",
    "$('f').append($('c')); is('bdg'); set('c', 'bdc'); set('e', 'bde')",
    "$('c').setAttribute('form', 'f'); set('c', 'bcd'); $('c').removeAttribute('form'); is('cd'); set('g', 'cdg')",
    "$('f').replaceWith(...$('f').childNodes); is('dg'); set('a', 'ad'); set('g', 'dg')",
    "$('out').innerHTML = '<input type=radio id=h name=n checked><input type=radio id=i name=n checked>'; is('dgi')",
    "const h = document.createElement('input'); h.type = 'radio'; h.id = 'h'; h.name = 'n'; h.checked = true; is('bdg'); $('top').prepend(h); is('hdg'); set('b', 'bdg')",
    "const s = $('out').attachShadow({ mode: 'open' }); s.innerHTML = '<input type=radio id=h name=n checked><input type=radio id=i name=n>'; is('bdg'); is('h', s); s.lastChild.checked = true; is('i', s); is('bdg')",
    "const e = document.createElement('div'); e.innerHTML = '<input type=radio id=h name=n checked><input type=radio id=i name=n>'; e.lastChild.checked = true; is('i', e); is('bdg'); $('out').append(e); is('dgi')",
    "$('b').checked = false; if (!$('a').matches(':indeterminate') || !$('c').matches(':indeterminate') || $('e').matches(':indeterminate') || $('d').matches(':indeterminate')) bad.push('indeterminate'); $('c').checked = true; if ($('a').matches(':indeterminate')) bad.push('not any more')",
    "$('a').required = true; $('b').checked = false; if ($('c').validity.valid || !$('e').validity.valid) bad.push('missing'); $('c').checked = true; if (!$('a').validity.valid) bad.push('there is one')",
    "$('a').click(); is('adg'); addEventListener('click', (e) => e.preventDefault(), { once: true }); $('c').click(); is('adg'); $('c').click(); is('cdg')",
    "for (const id of ['a', 'b', 'c']) $(id).remove(); $('out').append($('c'), $('a'), $('b')); is('dgb'); set('c', 'dgc'); set('a', 'dga')",
};

test "a group is its tree's buttons of one name and one owner, whatever changes" {
    inline for (ways) |way| {
        var fixture = try Fixture.start();
        defer fixture.stop();
        errdefer std.debug.print("way: {s}\n", .{way});
        try fixture.expectOk(rules);
        try fixture.expectOk("begin(); { " ++ way ++ "; } said()");
    }
}
