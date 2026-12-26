//! Lane bst598: a page opens a database, listens for `versionchange` and keeps the connection nowhere else.
//!
//! Indexed Database API 3.0, 4.4: "An IDBDatabase object must not be garbage collected if its associated connection's close pending flag is false and it has one
//! or more event listeners registers whose type is one of abort, error, or versionchange." Crane collected it, and the handler that closes the database for a
//! newer version of the page never ran; a Debug build ended there, as the event is fired at an object whose wrapper the collector had taken. Chrome 160 and
//! Firefox 162 run the handler.
//!
//! - Guarded: which connections stay, and which go, by what they listen for; and that one which stays hears the event.
const std = @import("std");
const give_up = @import("give_up");
const Browser = @import("browser").Browser;

const testing = std.testing;
const page_url = "https://idb.test/page.html";

/// `forget`: opens database `name`, gives the connection to `then` and keeps none but a weak reference, `refs[name]`. `settle`: a request's end, and whether
/// it was blocked first.
const library =
    \\globalThis.refs = {}; globalThis.heard = [];
    \\const turn = () => new Promise(done => setTimeout(done));
    \\const collect = async () => { for (let i = 0; i < 3; i++) { await TestUtils.gc(); await turn(); } };
    \\const forget = (name, then) => new Promise((done, fail) => { const q = indexedDB.open(name, 1); q.onsuccess = e => { const db = e.target.result; refs[name] = new WeakRef(db); then(db); q.onsuccess = null; done(); }; q.onerror = fail; });
    \\const settle = (name, make) => new Promise((done, fail) => { let blocked = ''; const q = make(); q.onblocked = () => { blocked = ', blocked'; }; q.onsuccess = () => { q.result?.close(); done(name + ' done' + blocked); }; q.onerror = () => fail(q.error); });
;

fn start() !*Browser {
    const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "", .enable_test_utils = true });
    errdefer browser.deinit();
    try browser.navigateWithOptions(page_url, .window, .{ .skip_load = true });
    const page = browser.current_context orelse return error.NoPage;
    try page.loadHTML("<!doctype html><body>", .{ .base_url = page_url });
    try page.runScript(library);
    return browser;
}

/// Runs `body`, an async function's, in the page, and expects what it returns.
fn expectOf(browser: *Browser, body: []const u8, want: []const u8) !void {
    const page = browser.current_context orelse return error.NoPage;
    const source = try std.mem.concat(testing.allocator, u8, &.{ "globalThis.answer = 'pending'; (async () => {", body, "})().then(r => { answer = String(r); }, e => { answer = 'threw ' + e; });" });
    defer testing.allocator.free(source);
    try page.runScript(source);
    const waiting: give_up.Deadline = .default();
    const answer = while (waiting.on("the page's answer")) {
        const answer = try page.evaluateScriptToString("answer", testing.allocator);
        if (!std.mem.eql(u8, answer, "pending")) break answer;
        testing.allocator.free(answer);
        _ = try browser.runEventLoopBlocking(5);
    } else return error.TimedOut;
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings(want, answer);
}

test "bst598 forgotten connection: an open connection that nobody holds hears versionchange" {
    const browser = try start();
    defer browser.deinit();
    try expectOf(browser,
        \\await forget('a', db => { db.onversionchange = e => { heard.push('a ' + e.oldVersion + ' to ' + e.newVersion); e.target.close(); }; });
        \\await forget('b', db => { db.addEventListener('versionchange', e => { heard.push('b ' + e.oldVersion + ' to ' + e.newVersion); e.target.close(); }); });
        \\await collect();
        \\const ends = [await settle('a', () => indexedDB.open('a', 2)), await settle('b', () => indexedDB.deleteDatabase('b'))];
        \\return heard.concat(ends).join('; ');
    , "a 1 to 2; b 1 to null; a done; b done");
}

test "bst598 forgotten connection: which stay for their listeners, and which are collected" {
    const browser = try start();
    defer browser.deinit();
    try expectOf(browser,
        \\const nothing = () => {};
        \\for (const type of ['abort', 'error', 'versionchange', 'close', 'other']) await forget(type, db => { db.addEventListener(type, nothing); });
        \\await forget('none', nothing);
        \\await forget('handler', db => { db.onversionchange = nothing; });
        \\await forget('handler taken back', db => { db.onversionchange = nothing; db.onversionchange = null; });
        \\await forget('removed', db => { db.addEventListener('error', nothing); db.removeEventListener('error', nothing); });
        \\await forget('closed', db => { db.onversionchange = nothing; db.close(); });
        \\await forget('closed first', db => { db.close(); db.onversionchange = nothing; });
        \\await collect();
        \\const stay = () => Object.keys(refs).filter(name => refs[name].deref()).join();
        \\const first = stay(); await turn();
        \\for (const name of ['abort', 'error', 'versionchange', 'close', 'handler']) refs[name].deref()?.close();
        \\await collect();
        \\return first + '; once closed: ' + stay();
    , "abort,error,versionchange,close,handler; once closed: ");
}

test "bst598 forgotten connection: one that is collected closes its database" {
    const browser = try start();
    defer browser.deinit();
    try expectOf(browser,
        \\await forget('c', () => {}); await collect();
        \\return settle('c', () => indexedDB.open('c', 2));
    , "c done");
}
