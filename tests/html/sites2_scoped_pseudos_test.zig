//! Pseudo-elements with rules in scopes, on random pages of many like elements (GitHub #2266, #2252).
//!
//! A ::before, an ::after or a ::marker takes the rules that one of an element like its own matched, and "like" is said by the names of the elements above it that
//! some selector asks for. A rule of an `@scope` that those names rule out does not keep it from that. So a page here has rows that are the same one, in lists that
//! are in a scope or not, and its changes are what may tell two of them apart afterwards: a list becomes the root of a scope, a limit begins, a row is moved to
//! another list, a sheet whose scope is where it stands is put elsewhere, a rule comes and goes. After each every style is compared with that of a copy of the page
//! in another document; and a Debug build matches each that takes another one's rules in full as well.
const std = @import("std");
const dom = @import("dom");
const helpers = @import("edges_node_holders_helpers.zig");

const a = std.testing.allocator;

const random_page =
    \\{ let seed = @SEED@; const next = (n) => { seed ^= seed << 13; seed ^= seed >>> 17; seed ^= seed << 5; return (seed >>> 0) % n; }, one = (list) => list[next(list.length)];
    \\const frame = () => { const f = document.createElement('iframe'); f.style.width = '600px'; document.body.append(f); return f.contentWindow; };
    \\const own = frame(), other = frame(), doc = own.document, parts = ['::before', '::after', '::marker'];
    \\// The rows have the names x, y and z, and what is around them a, b, c and d. (Most pages name some of those only where a scope begins or ends.)
    \\const rowName = () => one(['.x', '.y', '.z', 'li', '.x.y', '.x', '.row']), around = () => one(['.a', '.b', '.c', '.d', '#one', '#two', 'ul', '[data-q]']);
    \\const start = () => one([around, around, around, () => around() + ' ' + around(), () => around() + ' > ' + around(), () => around() + ', ' + around(), () => `:is(${around()}, ${around()})`, () => 'section' + around().replace('ul', ''), () => around() + ':has(.y)'])();
    \\const say = (part) => part === '::marker' ? `color: rgb(${next(200)}, 0, 0)` : one([`content: '${next(99)}'`, `content: '${next(99)}'; color: rgb(0, ${next(200)}, 0)`, `content: 'c'; order: ${next(50)}`]);
    \\const plain = (inside) => { const part = one([...parts, ...parts, '']), s = inside ? one([rowName, rowName, () => '> ' + rowName(), () => ':scope > ' + rowName(), () => ':scope ' + rowName(), () => around() + ' ' + rowName(), () => ':scope', () => rowName() + ':first-child', () => rowName() + ':hover'])() : one([rowName, rowName, () => around() + ' ' + rowName(), () => rowName() + ':nth-child(2n)', () => rowName() + ' + ' + rowName()])(); return `${s}${s === ':scope' && part === '::marker' ? '' : part} { ${say(part)} }`; };
    \\const scoped = () => { const rules = Array.from({ length: 1 + next(3) }, () => plain(true)).join(' '), limit = next(3) ? '' : ` to (${one([around(), ':scope > ' + around(), '.z'])})`, whole = next(5) ? `@scope (${start()})${limit} { ${rules} }` : `@scope { ${rules} }`; return next(6) ? whole : `@scope (${start()}) { ${whole} }`; };
    \\// (The names above an element are asked for from some rules on that name one: each sheet of the head has those.)
    \\const many = Array.from({ length: 36 }, (_, i) => `.nil${i} ${one(['.x', '.row', 'li'])}${one(['', '::before', '::after'])} { order: ${i} }`).join(' ');
    \\const text = () => Array.from({ length: 2 + next(4) }, () => next(4) ? scoped() : plain(false)).join(' ');
    \\const dress = (e) => { e.className = ['a', 'b', 'c', 'd'].filter(() => !next(3)).join(' '); if (!next(4)) e.dataset.q = ''; else delete e.dataset.q; };
    \\const rows = [0, 1, 2].map(() => { const li = doc.createElement('li'); li.className = ['row', 'x', 'y', 'z'].filter((n, i) => !i || next(2)).join(' '); li.innerHTML = one(['x', 'x', '<i class=x>x</i>']); return li; });
    \\const list = () => { const ul = doc.createElement('ul'); dress(ul); const like = one(rows); for (let k = 3 + next(9); k > 0; k--) ul.append((next(6) ? like : one(rows)).cloneNode(true)); return ul; };
    \\const style = (at, words) => { const s = doc.createElement('style'); s.textContent = words; at.append(s); return s; };
    \\doc.head.append(doc.createElement('style')); style(doc.head, many); for (let k = 0; k < 2; k++) style(doc.head, text());
    \\for (let k = 0; k < 5; k++) { const s = doc.createElement('section'); dress(s); if (k < 2) s.id = ['one', 'two'][k]; for (let n = 1 + next(3); n > 0; n--) s.append(list()); doc.body.append(s); }
    \\style(one([...doc.querySelectorAll('section, ul')]), text());
    \\const some = (what) => one([...doc.querySelectorAll(what)]);
    \\const change = [ () => some('section, ul')?.classList.toggle(one(['a', 'b', 'c', 'd'])), () => some('section, ul')?.classList.toggle(one(['a', 'b', 'c', 'd'])), () => some('section, ul')?.toggleAttribute('data-q'), () => some('li')?.classList.toggle(one(['x', 'y', 'z'])),
    \\  () => { const row = some('li'), to = some('ul'); if (row && to) to.insertBefore(row, one([null, ...to.children])); }, () => { const row = some('li'), to = some('ul'); if (row && to) to.append(row.cloneNode(true)); }, () => some('li')?.remove(),
    \\  () => { const ul = some('ul'), to = some('section'); if (ul && to) to.append(ul); }, () => { const s = some('body style'), to = some('section, ul, body'); if (s && to) to.append(s); }, () => { const s = some('body style'), to = some('section, ul'); if (s && to) to.moveBefore(s, to.firstChild); },
    \\  () => { const s = some('style:not(:empty)'); if (s && s.textContent !== many) s.textContent = text(); }, () => { const one = doc.querySelector('#one'), two = doc.querySelector('#two'); if (one && two) { one.id = 'two'; two.id = 'one'; } }, () => { const s = some('section, ul'), to = some('section'); if (s && to && !s.contains(to)) { const t = doc.createElement('section'); dress(t); s.before(t); t.append(s); } } ];
    \\const all = (of) => [...of.querySelectorAll('html, body, section, ul, li, i')];
    \\const read = (view) => all(view.document).map((e) => { const s = view.getComputedStyle(e); return [e.localName + '.' + e.className, s.order, s.color, s.content, ...parts.map((p) => { const q = view.getComputedStyle(e, p); return [q.content, q.color, q.order]; })].join(); });
    \\globalThis.last = []; globalThis.step = () => { last = []; for (let k = 1 + next(3); k > 0; k--) { const at = next(change.length); last.push(at); change[at](); switch (next(4)) { case 0: doc.body.offsetHeight; break; case 1: { const e = some('li'); if (e) own.getComputedStyle(e, one(parts)).content; break; } } } if (next(2)) doc.body.offsetHeight; };
    \\globalThis.holds = () => { const kept = read(own), copy = doc.documentElement.cloneNode(true), to = other.document; to.replaceChild(copy, to.documentElement); if (next(2)) to.body.offsetHeight; const anew = read(other);
    \\  if (kept.length !== anew.length) return `${kept.length} elements, and ${anew.length} in the copy`; const at = kept.findIndex((k, i) => k !== anew[i]); return at < 0 ? 'ok' : `${at}: ${kept[at]} FOR ${anew[at]} after ${last.join(' and ')} IN ${doc.documentElement.outerHTML.replace(many, '').slice(0, 6000)}`; };
    \\doc.body.offsetHeight; read(own); }
;

fn asInACopy() !void {
    var prng = std.Random.DefaultPrng.init(std.testing.random_seed ^ 0x2266);
    for (0..6) |_| {
        const seed = prng.random().int(u31) | 1;
        errdefer std.debug.print("a random page of seed {d}\n", .{seed});
        const page = try helpers.Page.open();
        defer page.close();
        var number: [16]u8 = undefined;
        const script = try std.mem.replaceOwned(u8, a, random_page, "@SEED@", try std.fmt.bufPrint(&number, "{d}", .{seed}));
        defer a.free(script);
        try page.run(script);
        for (0..12) |round| {
            errdefer std.debug.print("round {d}\n", .{round});
            try page.run("step();");
            const said = try page.evaluate("holds()");
            defer a.free(said);
            try std.testing.expectEqualStrings("ok", said);
        }
    }
}

test "on random pages of like rows with rules for their pseudo-elements in scopes every style after a change is the one that a copy of the page has" {
    try helpers.onFreshThread(asInACopy);
}
