//! IndexedDB as a page has it, in one process and with a process for each page (GitHub #691). There the browser says when a transaction
//! starts, and its word is on the way for a moment. In which order two transactions are answered, and what is kept of one that was
//! committed as its page went, is the same in both.
//!
//! Chrome 160 answers the first of two transactions first, 120 times of 120, and so does WebKit, which runs them on one queue
//! (IndexedDB/idbtransaction-oncomplete.any.js asks for it). What each browser keeps of a page that goes at once was asked for
//! tests/html/cmds1_idb_page_goes_test.zig.
const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

/// `lib` is what a frame's and a worker's scripts have as well: a database with two stores, one of them with an index, and three writes.
/// `count(name)` is what a database has. `frame(code)` is that once a frame that ran `code` was removed, as soon as it said that it could be;
/// `worker(code)`, once a worker said that it goes. `standStill()` waits for the site's server, and no task of the page runs meanwhile.
const helpers =
    \\const lib = `
    \\  const openDb = (name, more) => new Promise((done, fail) => { const q = indexedDB.open(name, 1);
    \\    q.onupgradeneeded = () => { q.result.createObjectStore('s').createIndex('i', 'x'); q.result.createObjectStore('other'); if (more) more(q); };
    \\    q.onsuccess = () => done(q.result); q.onerror = () => fail(q.error); });
    \\  const begin = db => { const t = db.transaction('s', 'readwrite'); return [t, t.objectStore('s')]; };
    \\  const three = s => { for (let i = 1; i <= 3; i++) s.put({ x: i }, i); };
    \\`;
    \\(0, eval)(lib.replaceAll('  const ', 'var '));
    \\const settled = r => new Promise((done, fail) => { r.onsuccess = () => done(r.result); r.onerror = () => fail(r.error); });
    \\const count = async name => { const q = indexedDB.open(name); let made = false; q.onupgradeneeded = () => { made = true; }; const db = await settled(q);
    \\  if (made) { db.close(); return 'no database'; }
    \\  const t = db.transaction(['s', 'other']), s = t.objectStore('s');
    \\  const all = await Promise.all([settled(s.count()), settled(s.index('i').count()), settled(t.objectStore('other').count())]); db.close();
    \\  return all.join(' '); };
    \\let made = 0;
    \\const frame = async code => { const name = 'f' + ++made, f = document.createElement('iframe'), said = new Promise(done => addEventListener('message', done, { once: true }));
    \\  f.srcdoc = '<script>' + lib + 'const say = () => parent.postMessage("go", "*"); const name = "' + name + '";' + code + '<\/script>'; document.body.append(f);
    \\  await said; f.remove(); return count(name); };
    \\const worker = async code => { const name = 'w' + ++made, w = new Worker(URL.createObjectURL(new Blob([lib, `const name = '${name}';`, code])));
    \\  await new Promise(done => { w.onmessage = done; }); if (code.includes('for (;;)')) w.terminate(); return count(name); };
    \\const standStill = () => { const x = new XMLHttpRequest(); x.open('GET', '/page', false); x.send(); };
;

const pages = [_]events.Page{.{ "/page", "<!doctype html><title>page</title><body><script>" ++ helpers ++ "</script>", "" }};

/// Whether the browser has `tab` still.
fn isThere(tab: Tab) !bool {
    const listed = try Tab.browser(tab.fx).ok("Target.getTargets", .{});
    for (cdp.at(listed, "targetInfos").?.array.items) |info| if (std.mem.eql(u8, cdp.stringAt(info, "targetId").?, tab.target)) return true;
    return false;
}

test "two transactions that may run together are answered in the order in which a page made them, however long its script goes on" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const page: Tab = .first(&fx);
    try page.go("/page");
    // (The browser's word comes while the script stands still. Were it to come later on some host, the order would not be tried, and be no worse.)
    try page.expect("0 of 40 the other way round",
        \\(async () => { const db = await openDb('order'); let wrong = 0;
        \\  for (const [mode, store] of [['readonly', 's'], ['readwrite', 'other']]) for (const goesOn of [() => {}, standStill]) for (let i = 0; i < 10; i++) {
        \\    const heard = await new Promise(done => { const heard = []; let left = 2;
        \\      const first = db.transaction('s', mode); first.objectStore('s').openCursor().onsuccess = () => heard.push('first'); goesOn();
        \\      const second = db.transaction(store, mode); goesOn(); second.objectStore(store).count().onsuccess = () => heard.push('second');
        \\      first.oncomplete = second.oncomplete = () => { if (!--left) done(heard); }; });
        \\    if (heard[0] !== 'first') wrong++; }
        \\  return wrong + ' of 40 the other way round'; })()
    );
}

test "what a page has committed as it goes is kept, whether or not the browser had let its transaction start by then" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const page: Tab = .first(&fx);
    try page.go("/page");
    var wrong: usize = 0;
    for ([_]struct { []const u8, []const u8, []const u8 }{
        .{ "a frame that is removed in the task of commit()", "frame(`openDb(name).then(db => { const [t, s] = begin(db); three(s); t.commit(); say(); frameElement.remove(); });`)", "3 3 0" },
        .{ "behind a transaction that is not over", "frame(`openDb(name).then(db => { begin(db)[1].put({ x: 1 }, 1); const [t, s] = begin(db); s.put({ x: 2 }, 2); t.commit(); say(); frameElement.remove(); });`)", "1 1 0" },
        .{ "in pagehide", "frame(`openDb(name).then(db => { addEventListener('pagehide', () => { const [t, s] = begin(db); three(s); t.commit(); }); say(); });`)", "3 3 0" },
        .{ "in pagehide, without commit()", "frame(`openDb(name).then(db => { addEventListener('pagehide', () => { three(begin(db)[1]); }); say(); });`)", "0 0 0" },
        .{ "a worker that closes itself in the task of commit()", "worker(`openDb(name).then(db => { const [t, s] = begin(db); three(s); t.commit(); postMessage('go'); close(); });`)", "3 3 0" },
        .{ "a worker that is ended in the task of commit()", "worker(`openDb(name).then(db => { const [t, s] = begin(db); three(s); t.commit(); postMessage('go'); for (;;) (() => 0)(); });`)", "3 3 0" },
        .{ "a worker that is ended before commit()", "worker(`openDb(name).then(db => { three(begin(db)[1]); postMessage('go'); for (;;) (() => 0)(); });`)", "0 0 0" },
        .{ "a worker's upgrade that is ended behind commit()", "worker(`openDb(name, q => { three(q.transaction.objectStore('s')); q.transaction.commit(); postMessage('go'); for (;;) (() => 0)(); });`)", "3 3 0" },
    }) |case| {
        const what, const code, const want = case;
        testing.expectEqualStrings(want, try page.says(try page.format("(async () => {{ const all = new Set(); for (let i = 0; i < 4; i++) all.add(await {s}); return [...all].join(' or '); }})()", .{code}))) catch {
            std.debug.print("{s}\n", .{what});
            wrong += 1;
        };
    }
    // The page itself, which is closed: by its own script, and by a client.
    for ([_]enum { by_itself, by_a_client }{ .by_itself, .by_a_client }) |closed| for (0..4) |round| {
        const tab = try page.opened("/page", null);
        const name = try page.format("{t} {d}", .{ closed, round });
        try tab.expect("listens", try tab.format("openDb('{s}').then(db => {{ addEventListener('pagehide', () => {{ const [t, s] = begin(db); three(s); t.commit(); }}); return 'listens'; }})", .{name}));
        if (closed == .by_itself) try tab.run("setTimeout(() => close())") else _ = try tab.ok("Page.close", .{});
        const waiting: give_up.Deadline = .default();
        while (try isThere(tab)) try waiting.check("the end of a page that closes");
        testing.expectEqualStrings("3 3 0", try page.says(try page.format("count('{s}')", .{name}))) catch {
            std.debug.print("a page that is closed {s}\n", .{name});
            wrong += 1;
        };
    };
    try testing.expectEqual(@as(usize, 0), wrong);
}
