//! Two traversals at once (GitHub #1896): a page asks for one while another is on its way, whose navigate event has been fired. To the same entry it asks for the same thing: the promises
//! are those of the first, which nobody settled for the second, and from then on none led to that entry any more. From the navigate event itself, where that is still being decided, it is
//! refused. To another entry it ends the first, as every navigation does: an intercepted one was left without an answer, and the second had the first one's entry.
//!
//! To another entry Chrome 160.0.8195.19 says what is here in every row, and Firefox 162.0 in all but the three where both are asked for in one task and nobody intercepts the first: the second has the first one's
//! entry there, and the first is aborted. To the same entry all three browsers do so where both are asked for in one task. From the navigate event itself, or a microtask later, Chrome rejects the second with an
//! InvalidStateError, as Crane does, Safari 27.3 with an AbortError, and Firefox never settles it: after a push the page cannot go back there any more, as it could not in Crane.
const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const Browser = @import("browser").Browser;

const page_url = "https://two.test/page.html";

/// `one`: the first traversal goes one entry back, to #B; the second is asked for `when`, to #B as well or to #A. `then`: the page navigates as #B comes. `takes`: how each traversal is intercepted; the
/// handler ends once the second has been asked for, or, where that goes elsewhere, when it has an answer. A row: where the page is at last, what became of each promise, how many navigate
/// events of a traversal there were, and whether the page can go back.
const script =
    \\const turn = () => new Promise(done => setTimeout(done)), watch = r => { const t = ['pending', 'pending']; [r.committed, r.finished].forEach((p, i) => p.then(e => { t[i] = new URL(e.url).hash; }, x => { t[i] = x.name; })); return t; };
    \\const firsts = { 'history.back()': () => { history.back(); }, 'navigation.back()': () => watch(navigation.back()), 'traverseTo()': key => watch(navigation.traverseTo(key)) };
    \\const place = b => location.hash + ' ' + (navigation.currentEntry.index - b) + '/' + (navigation.entries().length - b) + (navigation.currentEntry.url === location.href ? '' : ' with another entry');
    \\// The page is at #C, the last of four entries. (A page may make 200 navigations in ten seconds: those that are there still are gone back to.)
    \\let keys = null; const go = async key => { if (navigation.currentEntry.key !== key) watch(navigation.traverseTo(key)); for (let i = 0; i < 300 && navigation.currentEntry.key !== key; i++) await turn(); await turn(); };
    \\const begin = async () => { const made = u => { history.pushState(1, '', u); return navigation.currentEntry.key; }; keys ??= ['#0', '#A', '#B', '#C'].map(made); if (navigation.entries().at(-1).key !== keys[3]) { await go(keys[2]); keys[3] = made('#C'); } await go(keys[3]); };
    \\const one = async (where, first, when, then, takes) => { await begin(); const b = navigation.currentEntry.index - 2, l = navigation.entries(), key = l[b + 1].key, to = l[where === 'same' ? b + 1 : b].key; let second = null, events = 0;
    \\  const ask = () => { second ??= watch(navigation.traverseTo(to)); }, held = async () => { for (let i = 0; i < 300 && !second; i++) await turn(); if (where === 'same') for (let i = 0; i < 4; i++) await turn(); else for (let i = 0; i < 300 && second[1] === 'pending'; i++) await turn(); };
    \\  navigation.onnavigate = e => { if (e.navigationType !== 'traverse') return; if (++events === 1) { if (takes === 'handler') e.intercept({ handler: held }); else if (takes === 'precommit') e.intercept({ precommitHandler: when === 'behind it' ? turn : held }); } if (when === 'in its event') ask(); else if (when === 'a microtask later') queueMicrotask(ask); else if (when === 'a task later') setTimeout(ask); };
    \\  navigation.oncurrententrychange = () => { navigation.oncurrententrychange = null; if (then === 'a push') location.hash = 'P'; else if (when === 'behind it') setTimeout(ask); };
    \\  const own = firsts[first](key); if (when === 'beside it') ask(); for (let i = 0; i < 300 && (!second || second[1] === 'pending' || own?.[1] === 'pending'); i++) await turn(); for (let i = 0; i < 6; i++) await turn();
    \\  navigation.onnavigate = navigation.oncurrententrychange = null; const said = [place(b), 'the second ' + second?.join(' '), own ? 'the first ' + own.join(' ') : null, events === 1 ? 'one event' : events + ' events'], back = watch(navigation.back()); for (let i = 0; i < 30 && back[0] === 'pending'; i++) await turn();
    \\  return [...said, back[0] === 'pending' ? 'stands' : 'goes back'].filter(x => x).join(', '); };
    \\const wants = (where, first, when, then, takes) => { let at, second, own = null, events = 'one event'; if (where === 'same') { at = then === 'a push' ? '#P 2/3' : '#B 1/3'; own = second = then === 'a push' ? '#B AbortError' : '#B #B'; if (when === 'in its event' || when === 'a microtask later') second = 'InvalidStateError InvalidStateError'; }
    \\  else { at = '#A 0/3'; second = '#A #A'; events = '2 events'; own = takes === 'handler' ? '#B AbortError' : takes === 'precommit' && when !== 'behind it' ? 'AbortError AbortError' : '#B #B'; } return [at, 'the second ' + second, first === 'history.back()' ? null : 'the first ' + own, events, 'goes back'].filter(x => x).join(', '); };
    \\const table = []; for (const takes of ['', 'handler', 'precommit']) for (const first in firsts) for (const when of ['beside it', 'in its event', 'a microtask later', 'a task later', 'behind it']) for (const then of ['', 'a push']) for (const where of ['same', 'other']) {
    \\  // What comes a task later may come behind the push, and then it is the only one; and behind the first there is no other to its entry.
    \\  if (where === 'same' ? when === 'behind it' || when === 'a task later' && then && takes !== 'precommit' : then) continue; table.push([where, first, when, then, takes]); }
    \\globalThis.answer = async () => { const wrong = []; for (const row of table) { let got; try { got = await one(...row); } catch (x) { got = 'threw ' + x; } if (got !== wants(...row)) wrong.push(row.join(' | ') + ': ' + got + ' (and not: ' + wants(...row) + ')'); } return table.length + ' rows' + wrong.map(l => '\n' + l).join(''); };
;

test "a traversal that is asked for while another is on its way has the promises of that one where it goes to the same entry, and ends it where it goes elsewhere" {
    const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "" });
    defer browser.deinit();
    try browser.navigateWithOptions(page_url, .window, .{ .skip_load = true });
    const page = browser.current_context orelse return error.NoPage;
    try page.loadHTML("<!doctype html><link rel=icon href=\"data:,\"><body>", .{ .base_url = page_url });
    try page.runScript(script);
    try page.runScript("globalThis.off = null; answer().then(a => { off = a; }, x => { off = 'threw ' + x + x.stack; });");
    const give: give_up.Deadline = .default();
    while (true) {
        const said = try page.evaluateScriptToString("String(off)", testing.allocator);
        defer testing.allocator.free(said);
        if (!std.mem.eql(u8, said, "null")) return testing.expectEqualStrings("111 rows", said);
        try give.check("the page's rows");
        _ = try browser.runEventLoopBlocking(5);
    }
}
