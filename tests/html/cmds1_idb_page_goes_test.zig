//! What a page wrote into IndexedDB is kept when the page goes away at once (GitHub #1471): its frame is removed or goes on to another
//! page, its worker or its window is closed. A transaction whose last request has succeeded, or whose commit() was called, is committed
//! ("commit a transaction" writes in parallel, IndexedDB 3.0 5.4), whatever becomes of its page; any other is aborted.
//!
//! The browsers send the commit to the store in the task that ended the transaction, behind all of its requests: Blink's
//! IDBTransaction::SetActive and commit(), Gecko's OnRequestFinished and SendCommit, WebKit's autoCommit and commitInternal. What each of
//! these pages leaves behind was asked of Chrome 160 and Firefox 162 (wpt-results/lanes/cmds1/evidence/idb/).
const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const Browser = @import("browser").Browser;

const page_url = "https://idb.test/page.html";

fn start() !*Browser {
    const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "" });
    errdefer browser.deinit();
    try browser.navigateWithOptions(page_url, .window, .{ .skip_load = true });
    const page = browser.current_context orelse return error.NoPage;
    try page.loadHTML("<!doctype html><body>", .{ .base_url = page_url });
    return browser;
}

fn evaluate(browser: *Browser, source: []const u8) ![]u8 {
    const page = browser.current_context orelse return error.NoPage;
    return page.evaluateScriptToString(source, testing.allocator);
}

/// Runs `body`, an async function's, in the page, and expects what it returns.
fn expectOf(browser: *Browser, body: []const u8, want: []const u8) !void {
    const source = try std.mem.concat(testing.allocator, u8, &.{ "globalThis.answer = 'pending'; (async () => {", helpers, body, "})().then(r => { answer = String(r) }, e => { answer = 'threw ' + e }); 'asked'" });
    defer testing.allocator.free(source);
    testing.allocator.free(try evaluate(browser, source));
    const waiting: give_up.Deadline = .default();
    const answer = while (waiting.on("the page's answer")) {
        const answer = try evaluate(browser, "answer");
        if (!std.mem.eql(u8, answer, "pending")) break answer;
        testing.allocator.free(answer);
        _ = try browser.runEventLoopBlocking(5);
    } else return error.TimedOut;
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings(want, answer);
}

/// `lib` is what the frame's and the worker's scripts have: a database with two stores, one of them with an index, and what they write.
/// `after(code)` is what the store has once a frame that ran `code` was removed, as soon as it said that it could be.
const helpers =
    \\const lib = `
    \\  const openDb = (name, more) => new Promise((done, fail) => { const q = indexedDB.open(name, 1);
    \\    q.onupgradeneeded = () => { q.result.createObjectStore('s').createIndex('i', 'x'); q.result.createObjectStore('other'); if (more) more(q); };
    \\    q.onsuccess = () => done(q.result); q.onerror = () => fail(q.error); });
    \\  const begin = db => { const t = db.transaction('s', 'readwrite'); return [t, t.objectStore('s')]; };
    \\  const three = (s, then) => { for (let i = 1; i <= 3; i++) { const r = s.put({ x: i }, i); if (then) r.onsuccess = () => then(i); } };
    \\`;
    \\const settled = r => new Promise((done, fail) => { r.onsuccess = () => done(r.result); r.onerror = () => fail(r.error); });
    \\const count = async name => { const q = indexedDB.open(name); let made = false; q.onupgradeneeded = () => { made = true; }; const db = await settled(q);
    \\  if (made) { db.close(); return 'no database'; }
    \\  const has = [...db.objectStoreNames]; if (has.length < 2) { db.close(); return 'half of the stores: ' + has; }
    \\  const t = db.transaction(['s', 'other']), s = t.objectStore('s');
    \\  const all = await Promise.all([settled(s.count()), settled(s.index('i').count()), settled(t.objectStore('other').count())]); db.close();
    \\  return all.join(' '); };
    \\const heard = () => new Promise(done => addEventListener('message', e => done(e.data), { once: true }));
    \\const after = async (code, goes = f => f.remove()) => { const name = 'd' + (globalThis.made = (globalThis.made || 0) + 1), f = document.createElement('iframe'), said = heard();
    \\  f.srcdoc = '<script>' + lib + 'const say = () => parent.postMessage("go", "*"); const name = "' + name + '";' + code + '<\/script>'; document.body.append(f);
    \\  await said; goes(f); return count(name); };
    \\
;

const Case = struct { []const u8, []const u8, []const u8 };

fn expectAfter(browser: *Browser, cases: []const Case) !void {
    for (cases) |case| {
        const name, const code, const want = case;
        errdefer std.debug.print("{s}\n", .{name});
        const body = try std.fmt.allocPrint(testing.allocator, "return after(`{s}`);", .{code});
        defer testing.allocator.free(body);
        try expectOf(browser, body, want);
    }
}

test "a frame that is removed as soon as its transaction's last request succeeded leaves its records" {
    const browser = try start();
    defer browser.deinit();
    try expectAfter(browser, &.{
        .{ "said in the last event", "openDb(name).then(db => { three(begin(db)[1], i => { if (i === 3) say(); }); });", "3 3 0" },
        .{ "said in a microtask of it", "openDb(name).then(db => { three(begin(db)[1], i => { if (i === 3) Promise.resolve().then(say); }); });", "3 3 0" },
        .{ "said beside close()", "openDb(name).then(db => { three(begin(db)[1], i => { if (i === 3) { say(); db.close(); } }); });", "3 3 0" },
        // What had not succeeded, or was not over, is no part of the database.
        .{ "said in the first of three", "openDb(name).then(db => { three(begin(db)[1], i => { if (i === 1) say(); }); });", "0 0 0" },
        .{ "said before any", "openDb(name).then(db => { three(begin(db)[1]); say(); });", "0 0 0" },
        .{ "removed in the last event itself", "openDb(name).then(db => { three(begin(db)[1], i => { if (i === 3) { say(); frameElement.remove(); } }); });", "0 0 0" },
        .{ "aborted, and said", "openDb(name).then(db => { const [t, s] = begin(db); three(s, i => { if (i === 3) { t.abort(); say(); } }); });", "0 0 0" },
    });
}

test "a frame that is removed as soon as it called commit() leaves its records" {
    const browser = try start();
    defer browser.deinit();
    try expectAfter(browser, &.{
        .{ "three writes", "openDb(name).then(db => { const [t, s] = begin(db); three(s); t.commit(); say(); });", "3 3 0" },
        .{ "removed in the same task", "openDb(name).then(db => { const [t, s] = begin(db); three(s); t.commit(); say(); frameElement.remove(); });", "3 3 0" },
        .{ "in the event of the first", "openDb(name).then(db => { const [t, s] = begin(db); three(s, i => { if (i === 1) { t.commit(); say(); } }); });", "3 3 0" },
        .{ "reads between the writes", "openDb(name).then(db => { const [t, s] = begin(db); s.get(1); s.put({ x: 1 }, 1); s.count(); s.put({ x: 2 }, 2); s.delete(1); t.commit(); say(); });", "1 1 0" },
        .{ "a cursor that goes on", "openDb(name).then(db => { const [t, s] = begin(db); three(s); let first = true; s.openCursor().onsuccess = e => { if (!first) return; first = false; e.target.result.update({ x: 9 }); e.target.result.continue(); s.put({ x: 4 }, 4); t.commit(); say(); }; });", "4 4 0" },
        // All of it or nothing.
        .{ "an add() among them that fails", "openDb(name).then(db => { const [t, s] = begin(db); s.put({ x: 1 }, 1); s.add({ x: 2 }, 1); s.put({ x: 3 }, 3); t.commit(); say(); });", "0 0 0" },
        .{ "behind a transaction that is not over", "openDb(name).then(db => { begin(db)[1].put({ x: 1 }, 1); const [t, s] = begin(db); s.put({ x: 2 }, 2); t.commit(); say(); frameElement.remove(); });", "1 1 0" },
        .{ "behind one that would never be over", "openDb(name).then(db => { const long = begin(db)[1]; let i = 0; const more = () => { long.put({ x: 1 }, 'long' + i++ % 2).onsuccess = more; }; more(); const [t, s] = begin(db); s.put({ x: 2 }, 2); t.commit(); say(); });", "1 1 0" },
        .{ "beside one that would never be over", "openDb(name).then(db => { const long = begin(db)[1]; let i = 0; const more = () => { long.put({ x: 1 }, 'long' + i++ % 2).onsuccess = more; }; more(); const t = db.transaction('other', 'readwrite'); t.objectStore('other').put(2, 2); t.commit(); say(); });", "0 0 1" },
    });
}

test "a frame that is removed in the middle of an upgrade leaves what it said was done, and the database to others" {
    const browser = try start();
    defer browser.deinit();
    try expectAfter(browser, &.{
        .{ "said as it made the stores", "openDb(name, say);", "0 0 0" },
        .{ "said as a write into them succeeded", "openDb(name, q => { q.transaction.objectStore('s').put({ x: 1 }, 1).onsuccess = say; });", "1 1 0" },
        .{ "commit() in it", "openDb(name, q => { q.transaction.objectStore('s').put({ x: 1 }, 1); q.transaction.commit(); say(); });", "1 1 0" },
        .{ "said, and more to come", "openDb(name, q => { const s = q.transaction.objectStore('s'); let i = 0; const more = () => { s.put({ x: 1 }, i++ % 2).onsuccess = more; }; more(); say(); });", "no database" },
        .{ "removed in upgradeneeded itself", "openDb(name, () => { say(); frameElement.remove(); });", "no database" },
    });
}

test "what a frame commits as it goes, in pagehide, is there: removed, or on to another page" {
    const browser = try start();
    defer browser.deinit();
    const code = "openDb(name).then(db => { addEventListener('pagehide', () => { const [t, s] = begin(db); three(s); if (COMMITS) t.commit(); }); say(); });";
    inline for (.{ .{ "true", "3 3 0" }, .{ "false", "0 0 0" } }) |case| {
        const commits, const want = case;
        const source = comptime blk: {
            @setEvalBranchQuota(10_000);
            var out: [std.mem.replacementSize(u8, code, "COMMITS", commits)]u8 = undefined;
            _ = std.mem.replace(u8, code, "COMMITS", commits, &out);
            const done = out;
            break :blk done;
        };
        errdefer std.debug.print("commit() {s}\n", .{commits});
        try expectOf(browser, "return after(`" ++ source ++ "`);", want);
        try expectOf(browser, "const next = f => new Promise(done => { f.onload = done; f.srcdoc = '<p>next'; }); let over; const last = await after(`" ++ source ++ "`, f => { over = next(f); }); await over; return last;", want);
    }
}

test "a worker that closes itself, and a window that closes itself, as their last request succeeds or behind commit() leave their records" {
    const browser = try start();
    defer browser.deinit();
    const worker = "const name = 'w' + Math.random(); const w = new Worker(URL.createObjectURL(new Blob([lib, `const name = '${name}';`, `CODE`]))); await new Promise(done => { w.onmessage = done; }); return count(name);";
    inline for (.{
        .{ "openDb(name).then(db => { three(begin(db)[1], i => { if (i === 3) { postMessage('go'); close(); } }); });", "3 3 0" },
        .{ "openDb(name).then(db => { const [t, s] = begin(db); three(s); t.commit(); postMessage('go'); close(); });", "3 3 0" },
        .{ "openDb(name).then(db => { three(begin(db)[1], i => { if (i === 1) { postMessage('go'); close(); } }); });", "0 0 0" },
    }) |case| {
        const code, const want = case;
        errdefer std.debug.print("a worker: {s}\n", .{code});
        const body = try std.mem.replaceOwned(u8, testing.allocator, worker, "CODE", code);
        defer testing.allocator.free(body);
        try expectOf(browser, body, want);
    }
    try expectOf(browser, "const name = 'popup', w = open('about:blank'); w.eval(lib + `const name = '${name}'; openDb(name).then(db => { three(begin(db)[1], i => { if (i === 3) { opener.postMessage('go', '*'); close(); } }); });`); await heard(); return count(name);", "3 3 0");
}

test "a worker that is terminated while it runs what its transaction called has done no part of it: neither of an upgrade nor of its writes" {
    const browser = try start();
    defer browser.deinit();
    // It says that it is there, and never comes back. (GitHub #1581: a handler that is ended looked like one that had asked for all it wanted.)
    const worker = "const name = 'cut' + Math.random(); const w = new Worker(URL.createObjectURL(new Blob([lib, `const name = '${name}', hang = () => { postMessage('go'); for (;;); };`, `CODE`]))); await new Promise(done => { w.onmessage = done; }); w.terminate(); return count(name);";
    var wrong: usize = 0;
    for ([_]Case{
        .{ "before the upgrade", "openDb(name); hang();", "no database" },
        .{ "in upgradeneeded, one of two stores made", "indexedDB.open(name, 1).onupgradeneeded = e => { e.target.result.createObjectStore('s'); hang(); };", "no database" },
        .{ "in upgradeneeded, both made", "openDb(name, hang);", "no database" },
        .{ "in a microtask of it", "openDb(name, () => { Promise.resolve().then(hang); });", "no database" },
        .{ "in a write's event", "openDb(name, q => { q.transaction.objectStore('s').put({ x: 1 }, 1).onsuccess = hang; });", "no database" },
        .{ "in the second listener of it", "openDb(name, q => { const r = q.transaction.objectStore('s').put({ x: 1 }, 1); r.addEventListener('success', () => {}); r.addEventListener('success', hang); });", "no database" },
        .{ "in a microtask of a write's event", "openDb(name, q => { q.transaction.objectStore('s').put({ x: 1 }, 1).onsuccess = async () => { await 0; hang(); }; });", "no database" },
        .{ "in the event of a write that failed, which it lets pass", "openDb(name, q => { const s = q.transaction.objectStore('s'); s.put({ x: 1 }, 1); s.add({ x: 2 }, 1).onerror = e => { e.preventDefault(); hang(); }; });", "no database" },
        .{ "in the last event of a later transaction", "openDb(name).then(db => { three(begin(db)[1], i => { if (i === 3) hang(); }); });", "0 0 0" },
        .{ "in a microtask of that", "openDb(name).then(db => { three(begin(db)[1], i => { if (i === 3) Promise.resolve().then(hang); }); });", "0 0 0" },
        // What was over before is there, and what commit() was called on.
        .{ "in complete", "openDb(name, q => { q.transaction.oncomplete = hang; });", "0 0 0" },
        .{ "behind commit()", "openDb(name, q => { q.transaction.objectStore('s').put({ x: 1 }, 1); q.transaction.commit(); hang(); });", "1 1 0" },
    }) |case| {
        const what, const code, const want = case;
        const body = try std.mem.replaceOwned(u8, testing.allocator, worker, "CODE", code);
        defer testing.allocator.free(body);
        expectOf(browser, body, want) catch |err| {
            std.debug.print("{s}: {t}\n", .{ what, err });
            wrong += 1;
        };
    }
    try testing.expectEqual(@as(usize, 0), wrong);
}

test "the events of a transaction that commit() was called on come one by one and in order, before those of the next" {
    const browser = try start();
    defer browser.deinit();
    try expectOf(browser,
        \\eval(lib + 'globalThis.openDb = openDb');
        \\const db = await openDb('order'), out = [];
        \\const t = db.transaction('s', 'readwrite'), s = t.objectStore('s'), u = db.transaction('s', 'readwrite'), v = u.objectStore('s');
        \\const first = s.put({ x: 1 }, 1), got = s.get(1), second = s.put({ x: 2 }, 1), twice = s.add({ x: 3 }, 3);
        \\const over = new Promise(done => { u.oncomplete = () => { out.push('second complete'); done(); }; });
        \\first.onsuccess = () => out.push('put ' + first.result + ' ' + got.readyState); got.onsuccess = () => out.push('got ' + got.result.x + ' ' + second.readyState);
        \\second.onsuccess = () => out.push('put again'); twice.onsuccess = () => out.push('added ' + twice.result); t.oncomplete = () => out.push('complete');
        \\const next = v.get(1); next.onsuccess = () => out.push('the next gets ' + next.result.x);
        \\t.commit(); out.push(first.readyState); try { first.result; } catch (e) { out.push(e.name); }
        \\await over; db.close(); return out.join(', ');
    , "pending, InvalidStateError, put 1 pending, got 1 pending, put again, added 3, complete, the next gets 2, second complete");
    try expectOf(browser,
        \\eval(lib + 'globalThis.openDb = openDb');
        \\const db = await openDb('failure'), out = [];
        \\const t = db.transaction('s', 'readwrite'), s = t.objectStore('s'), wait = new Promise(done => { t.onabort = () => { out.push('abort ' + t.error.name); done(); }; });
        \\const say = (r, name) => { r.onsuccess = () => out.push(name + ' ok'); r.onerror = e => { out.push(name + ' ' + r.error.name); e.preventDefault(); }; };
        \\say(s.put({ x: 1 }, 1), 'first'); say(s.add({ x: 1 }, 1), 'again'); say(s.put({ x: 1 }, 2), 'last'); t.commit();
        \\await wait; const left = await settled(db.transaction('s').objectStore('s').count()); db.close(); return out.join(', ') + ', ' + left;
    , "first ok, again AbortError, last AbortError, abort ConstraintError, 0");
}
