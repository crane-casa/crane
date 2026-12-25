//! A page that the back/forward cache keeps holds up nobody's IndexedDB. Its tasks wait until it is shown again, and with them a
//! transaction that it had begun, or a database that it was opening: every other page of its site that came to the same store waited for it,
//! and the next page is one of its site as a rule.
//!
//! What it committed as it went is written, and its events come when it is shown again. What was not over when somebody needs the store ends
//! with the page: it is given up, as Chrome does it (content/browser/indexed_db, Connection::DisallowInactiveClient: "kTransactionIsOngoing
//! AndBlockingOthers"). As long as nobody does, the page stays (IndexedDB/back-forward-cache-open-transaction.window.html).
//! What the pages here leave behind was asked of Chrome 160 and Firefox 162 (wpt-results/lanes/cmds1/evidence/idb/idbtop_any.py).
const std = @import("std");
const testing = std.testing;
const http = @import("module1_http_server.zig");
const Place = @import("str652_navigation_place.zig").Place;

const lib =
    \\<script>
    \\const settled = r => new Promise((done, fail) => { r.onsuccess = () => done(r.result); r.onerror = () => fail(r.error); });
    \\const openDb = name => new Promise((done, fail) => { const q = indexedDB.open(name, 1); q.onupgradeneeded = () => q.result.createObjectStore('s'); q.onsuccess = () => done(q.result); q.onerror = () => fail(q.error); });
    \\const begin = () => { const t = db.transaction('s', 'readwrite'); t.oncomplete = () => log.push('complete'); t.onabort = () => log.push('abort'); return [t, t.objectStore('s')]; };
    \\const three = s => { for (let i = 1; i <= 3; i++) s.put(i, i).onsuccess = () => log.push('put ' + i); };
    \\const count = async name => { const db = await openDb(name); const n = await settled(db.transaction('s').objectStore('s').count()); db.close(); return n; };
    \\const keep = promise => { window.said = undefined; promise.then(v => { said = String(v); }, e => { said = 'threw ' + e; }); return 'asked'; };
    \\let db, log = []; addEventListener('pageshow', e => log.push('shown ' + e.persisted));
    \\</script>
;
const routes = [_]http.Route{
    .{ .path = "/a", .content_type = "text/html", .body = "<!doctype html><title>a</title>" ++ lib },
    .{ .path = "/b", .content_type = "text/html", .body = "<!doctype html><title>b</title>" ++ lib },
};

/// The page /a, its database "d" open.
fn start() !Place {
    const place = try Place.start(&routes, false);
    errdefer place.stop();
    try place.show("/a");
    try answer(place, "openDb('d').then(d => { db = d; return 'open'; })", "open");
    return place;
}

fn answer(place: Place, promise: []const u8, want: []const u8) !void {
    const ask = try std.fmt.allocPrint(testing.allocator, "keep({s})", .{promise});
    defer testing.allocator.free(ask);
    try place.run(ask);
    try place.until("window.said !== undefined");
    try place.expect("said", want);
}

/// `does`, and on to /b.
fn leave(place: Place, does: []const u8) !void {
    const script = try std.fmt.allocPrint(testing.allocator, "(() => {{ {s}; location.href = '/b'; return ''; }})()", .{does});
    defer testing.allocator.free(script);
    try place.run(script);
    try place.until("document.title === 'b' && document.readyState === 'complete'");
    try place.turns(1);
}

fn back(place: Place) !void {
    try place.run("(history.back(), '')");
    try place.until("document.title === 'a' && document.readyState === 'complete' && log.length > 0");
}

const three_in_pagehide = "addEventListener('pagehide', () => { const [t, s] = begin(); three(s); t.commit(); }, { once: true })";

test "what a page commits as it is left is there for the next one, and the page hears of it when it is shown again" {
    for ([_][]const u8{
        three_in_pagehide,
        "document.addEventListener('visibilitychange', () => { const [t, s] = begin(); three(s); t.commit(); }, { once: true })",
    }) |does| {
        const place = try start();
        defer place.stop();
        errdefer std.debug.print("{s}\n", .{does});
        try place.run("(log = [], '')");
        try leave(place, does);
        try answer(place, "count('d')", "3");
        try back(place);
        try place.until("log.includes('complete')");
        try place.expect("log.join()", "shown true,put 1,put 2,put 3,complete");
        try answer(place, "count('d')", "3");
    }
}

test "a transaction that a page had not committed ends with the page once somebody needs the store" {
    const Case = struct { []const u8, []const u8 };
    for ([_]Case{
        .{ "addEventListener('pagehide', () => three(begin()[1]))", "0" },
        // It would never be over.
        .{ "const s = begin()[1]; let i = 0; const more = () => { s.put(1, i++ % 3).onsuccess = more; }; more()", "0" },
        // One behind it, which was committed.
        .{ "addEventListener('pagehide', () => { begin()[1].put(1, 1); const [t, s] = begin(); s.put(2, 2); t.commit(); })", "1" },
    }) |case| {
        const does, const left = case;
        const place = try start();
        defer place.stop();
        errdefer std.debug.print("{s}\n", .{does});
        try leave(place, does);
        try answer(place, "count('d')", left);
        // It was given up: the way back makes it anew.
        try back(place);
        try place.expect("log.join()", "shown false");
    }
}

test "a transaction that goes on in a page that is kept, its connection closed, is in the way of an upgrade" {
    const place = try start();
    defer place.stop();
    try leave(place, "addEventListener('pagehide', () => { three(begin()[1]); db.close(); })");
    try answer(place, "(async () => { const d = await settled(indexedDB.open('d', 2)), n = await settled(d.transaction('s').objectStore('s').count()); d.close(); return d.version + ' ' + n; })()", "2 0");
}

test "a page whose transaction is in nobody's way is kept, and goes on with it when it is shown again" {
    const place = try start();
    defer place.stop();
    try place.run("(log = [], '')");
    try leave(place, "addEventListener('pagehide', () => { three(begin()[1]); db.close(); }, { once: true })");
    try answer(place, "openDb('another').then(d => { d.close(); return 'open'; })", "open");
    try back(place);
    try place.until("log.includes('complete')");
    try place.expect("log.join()", "shown true,put 1,put 2,put 3,complete");
    try answer(place, "count('d')", "3");
}

test "a database that a page was opening as it was left is there for the next one" {
    for ([_][]const u8{
        "addEventListener('pagehide', () => { indexedDB.open('x', 1).onupgradeneeded = () => {}; })",
        "addEventListener('pagehide', () => { indexedDB.open('d', 2); })",
        "addEventListener('pagehide', () => { db.close(); indexedDB.deleteDatabase('d'); })",
    }) |does| {
        const place = try start();
        defer place.stop();
        errdefer std.debug.print("{s}\n", .{does});
        try leave(place, does);
        try answer(place, "openDb('x').then(d => { d.close(); return 'open'; })", "open");
        try answer(place, "settled(indexedDB.open('d')).then(d => { d.close(); return 'open'; })", "open");
    }
}

test "a worker of a page that is kept is in nobody's way either" {
    const place = try start();
    defer place.stop();
    const long = "const s = db.transaction('s', 'readwrite').objectStore('s'); let i = 0; const more = () => { s.put(1, i++ % 3).onsuccess = more; }; more(); postMessage('begun');";
    try answer(place, "new Promise(done => { window.worker = new Worker(URL.createObjectURL(new Blob([`indexedDB.open('d').onsuccess = e => { const db = e.target.result; " ++ long ++ " }`]))); worker.onmessage = e => done(e.data); })", "begun");
    try leave(place, "");
    try answer(place, "count('d')", "0");
}
