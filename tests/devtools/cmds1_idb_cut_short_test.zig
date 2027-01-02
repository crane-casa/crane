//! A page that is stopped in the middle of an IndexedDB event, in a Browser with a profile directory (GitHub #1581): a client closes its tab
//! or ends its script, or the whole browser goes. A transaction is all or nothing: what its event's handler, or a microtask behind that, did
//! not come to the end of is no part of the database, for the next page and on the disk, and an upgrade leaves no version behind. What the
//! page has anywhere else - localStorage, Cache Storage - it had at once, and it stays.
//!
//! Chrome 160's answers to the same scripts: wpt-results/lanes/cmds1/evidence/idb/chrome160-cut-short.txt. The rows of a worker are in
//! tests/html/cmds1_idb_page_goes_test.zig.
const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const browser_mod = @import("browser");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

/// `count(name)` is what the database has, whole transactions alone; it makes none where there is none.
const lib =
    \\globalThis.log = [];
    \\const hears = t => { t.onabort = () => log.push('abort ' + (t.error && t.error.name)); t.oncomplete = () => log.push('complete'); };
    \\const openDb = (name, more) => new Promise(done => { const q = indexedDB.open(name, 1);
    \\  q.onupgradeneeded = () => { hears(q.transaction); q.result.createObjectStore('s').createIndex('i', 'x'); q.result.createObjectStore('other'); if (more) more(q); };
    \\  q.onsuccess = () => { log.push('open'); done(q.result); }; q.onerror = () => log.push('open ' + q.error.name); });
    \\const begin = db => { const t = db.transaction('s', 'readwrite'); hears(t); return t.objectStore('s'); };
    \\const three = (s, then) => { for (let i = 1; i <= 3; i++) s.put({ x: i }, i).onsuccess = () => then(i); };
    \\const hang = () => { console.log('it runs'); for (;;) (() => 0)(); };
    \\const settled = r => new Promise((done, fail) => { r.onsuccess = () => done(r.result); r.onerror = () => fail(r.error); });
    \\const count = async name => { const q = indexedDB.open(name); let made = false; q.onupgradeneeded = () => { made = true; q.transaction.abort(); };
    \\  const db = await settled(q).catch(e => { if (!made) throw e; }); if (made) return 'no database';
    \\  const has = [...db.objectStoreNames]; if (has.length < 2) { db.close(); return 'half of the stores: ' + has; }
    \\  const t = db.transaction(['s', 'other']), s = t.objectStore('s');
    \\  const all = await Promise.all([settled(s.count()), settled(s.index('i').count()), settled(t.objectStore('other').count())]); db.close();
    \\  return all.join(' '); };
    \\const others = async name => localStorage.getItem(name) + ' ' + await caches.match('/kept', { cacheName: name }).then(r => r ? r.text() : 'nothing');
    \\const counts = async names => { const all = []; for (const name of names) all.push(name + ': ' + await count(name)); return all.join('; '); };
;

/// (No cache keeps the page: nothing here asks one, and each write of it is one more that waits for the disk.)
const pages = [_]events.Page{.{ "/page", "<!doctype html><title>page</title><script>" ++ lib ++ "</script>", "Cache-Control: no-store\r\n" }};

/// What a page is stopped in, what its database has then, and what the page hears of it where it goes on.
const Case = struct {
    name: []const u8,
    code: []const u8,
    left: []const u8,
    heard: []const u8,
};

const cases = [_]Case{
    .{ .name = "one store of two", .code = "{ const q = indexedDB.open(NAME, 1); q.onerror = () => log.push('open ' + q.error.name); q.onupgradeneeded = () => { hears(q.transaction); q.result.createObjectStore('s'); hang(); }; }", .left = "no database", .heard = "abort AbortError,open AbortError" },
    .{ .name = "both stores", .code = "openDb(NAME, hang)", .left = "no database", .heard = "abort AbortError,open AbortError" },
    .{ .name = "a microtask of the upgrade", .code = "openDb(NAME, async () => { await 0; hang(); })", .left = "no database", .heard = "abort AbortError,open AbortError" },
    .{ .name = "a write's event", .code = "openDb(NAME, q => { q.transaction.objectStore('s').put({ x: 1 }, 1).onsuccess = hang; })", .left = "no database", .heard = "abort AbortError,open AbortError" },
    .{ .name = "the last event of a transaction", .code = "openDb(NAME).then(db => { three(begin(db), i => { if (i === 3) hang(); }); })", .left = "0 0 0", .heard = "complete,open,abort AbortError" },
    .{ .name = "a microtask of the last event", .code = "openDb(NAME).then(db => { three(begin(db), i => { if (i === 3) Promise.resolve().then(hang); }); })", .left = "0 0 0", .heard = "complete,open,abort AbortError" },
    // These were over, or committed by the page itself.
    .{ .name = "complete", .code = "openDb(NAME, q => { q.transaction.addEventListener('complete', hang); })", .left = "0 0 0", .heard = "complete,open" },
    .{ .name = "behind commit()", .code = "openDb(NAME, q => { q.transaction.objectStore('s').put({ x: 1 }, 1); q.transaction.commit(); hang(); })", .left = "1 1 0", .heard = "complete,open" },
};

/// The profile directory of one test, and the page's origin, which the next Browser on it asks from.
const Profile = struct {
    tmp: testing.TmpDir,
    path: []u8,

    fn make() !Profile {
        var tmp = testing.tmpDir(.{});
        errdefer tmp.cleanup();
        const base = try tmp.dir.realPathFileAlloc(testing.io, ".", testing.allocator);
        defer testing.allocator.free(base);
        return .{ .tmp = tmp, .path = try std.fs.path.join(testing.allocator, &.{ base, "profile" }) };
    }

    fn remove(self: *Profile) void {
        testing.allocator.free(self.path);
        self.tmp.cleanup();
    }

    /// The Browser that opens the directory next.
    fn next(self: *const Profile) !Next {
        const host = try browser_mod.BrowserHost.start(testing.allocator, .{ .profile_dir = self.path });
        errdefer host.stop();
        const tabs = try host.listTabs(testing.allocator);
        defer browser_mod.Browser.freeTabs(testing.allocator, tabs);
        return .{ .host = host, .tab = tabs[0].id };
    }
};

/// A Browser on a profile that others have had. One is asked for all that they left: a Browser's start and its end write to the disk for good,
/// each some ten times, and on a busy disk each write waits behind everybody else's (GitHub #2229).
const Next = struct {
    host: *browser_mod.BrowserHost,
    tab: browser_mod.Browser.TabId,
    /// The page that it has. BORROWED.
    at: []const u8 = "",

    fn stop(self: Next) void {
        self.host.stop();
    }

    /// To a page of `url`. The one that is there stays, if it is one: nobody could tell by its address when the next had come.
    fn go(self: *Next, url: []const u8) !void {
        if (std.mem.eql(u8, self.at, url)) return;
        const host = self.host;
        var load: Load = .{ .url = url };
        try host.call(&load, Load.run);
        try load.result;
        // The document comes in the tasks behind that one.
        const waiting: give_up.Deadline = .default();
        while (waiting.on(url)) {
            const at = try evaluated(host, self.tab, "location.href");
            defer testing.allocator.free(at);
            if (std.mem.eql(u8, at, url)) break;
        }
        self.at = url;
    }

    /// What it has for a page of `url`'s origin, whose server is gone: `expression`'s string.
    fn expect(self: *Next, url: []const u8, expression: []const u8, want: []const u8) !void {
        try self.go(url);
        const source = try std.mem.concat(testing.allocator, u8, &.{ "(async () => {", lib, "return ", expression, "; })().catch(e => 'threw ' + e)" });
        defer testing.allocator.free(source);
        const said = try evaluated(self.host, self.tab, source);
        defer testing.allocator.free(said);
        try testing.expectEqualStrings(want, said);
    }

    const Load = struct {
        url: []const u8,
        result: anyerror!void = error.NeverRan,

        fn run(ctx: ?*anyopaque, browser: *browser_mod.Browser) void {
            const load: *Load = @ptrCast(@alignCast(ctx.?));
            const page = browser.current_context orelse return;
            load.result = page.loadHTML("<!doctype html><title>next</title>", .{ .base_url = load.url });
        }
    };

    /// The string that `source` comes to, OWNED.
    fn evaluated(host: *browser_mod.BrowserHost, tab: browser_mod.Browser.TabId, source: []const u8) ![]u8 {
        const answer = try host.evaluate(testing.allocator, tab, source, .{ .await_promise = true }, give_up.hostCall(give_up.default_ms));
        defer answer.deinit(testing.allocator);
        const parsed = try std.json.parseFromSlice(struct { value: []const u8 }, testing.allocator, answer.json, .{ .ignore_unknown_fields = true });
        defer parsed.deinit();
        return testing.allocator.dupe(u8, parsed.value.value);
    }
};

/// A Browser of its own for its page: what the embedder's `--user-data-dir` is.
fn start(fx: *events.Fixture, profile: *const Profile) !Tab {
    // (What hangs is to be stopped, and not to have its time first.)
    fx.* = .{ .shares = false, .close_wait_ms = 50 };
    try fx.start(.{ .profile_dir = profile.path, .jobs_wait_ms = 50 }, &pages);
    errdefer fx.stop();
    const page: Tab = .first(fx);
    try page.go("/page");
    return page;
}

/// `tab`'s page is in the middle of `code`, whose database is `name`.
fn hangIn(tab: Tab, code: []const u8, name: []const u8) !void {
    const arena = tab.fx.arena_state.allocator();
    _ = try tab.ok("Runtime.enable", .{});
    const from = tab.fx.rec.log.items.len;
    const quoted = try std.fmt.allocPrint(arena, "{f}", .{std.json.fmt(name, .{})});
    try tab.run(try std.mem.concat(arena, u8, &.{ try std.mem.replaceOwned(u8, arena, code, "NAME", quoted), "; 'asked'" }));
    _ = try tab.hears("Runtime.consoleAPICalled", from, &.{.{ .path = "params.type", .equals = "log" }});
}

/// What `counts` says of every case.
fn listed(arena: std.mem.Allocator) !struct { asked: []const u8, want: []const u8 } {
    var asked: std.ArrayList(u8) = .empty;
    var want: std.ArrayList(u8) = .empty;
    for (cases, 0..) |case, i| {
        try asked.print(arena, "{s}{f}", .{ if (i == 0) "counts([" else ", ", std.json.fmt(case.name, .{}) });
        try want.print(arena, "{s}{s}: {s}", .{ if (i == 0) "" else "; ", case.name, case.left });
    }
    try asked.appendSlice(arena, "])");
    return .{ .asked = asked.items, .want = want.items };
}

test "a tab that is closed in the middle of an IndexedDB event leaves a transaction whole or not at all" {
    var profile = try Profile.make();
    defer profile.remove();
    var strings: std.heap.ArenaAllocator = .init(testing.allocator);
    defer strings.deinit();
    const arena = strings.allocator();
    const all = try listed(arena);
    const origin = origin: {
        var fx: events.Fixture = undefined;
        const page = try start(&fx, &profile);
        defer fx.stop();
        for (cases) |case| {
            const tab = try page.opened("/page", null);
            try hangIn(tab, case.code, case.name);
            _ = try Tab.browser(&fx).ok("Target.closeTarget", .{ .targetId = tab.target });
        }
        // Every one of them can be opened, and by a page beside it.
        try page.expect(all.want, all.asked);
        // The rest of a page's is its own at once.
        const tab = try page.opened("/page", null);
        try hangIn(tab, "caches.open(NAME).then(c => c.put('/kept', new Response('kept'))).then(() => openDb(NAME, () => { localStorage.setItem(NAME, 'kept'); hang(); }))", "elsewhere");
        _ = try Tab.browser(&fx).ok("Target.closeTarget", .{ .targetId = tab.target });
        try page.expect("no database, kept kept", "Promise.all([count('elsewhere'), others('elsewhere')]).then(a => a.join(', '))");
        break :origin try std.fmt.allocPrint(arena, "{s}/page", .{fx.origin});
    };
    var next = try profile.next();
    defer next.stop();
    try next.expect(origin, all.asked, all.want);
    try next.expect(origin, "Promise.all([count('elsewhere'), others('elsewhere')]).then(a => a.join(', '))", "no database, kept kept");
}

test "a page whose script a client ends in the middle of an IndexedDB event hears that the transaction is aborted" {
    var profile = try Profile.make();
    defer profile.remove();
    var fx: events.Fixture = undefined;
    const page = try start(&fx, &profile);
    defer fx.stop();
    var wrong: usize = 0;
    for (cases) |case| {
        const tab = try page.opened("/page", null);
        try hangIn(tab, case.code, case.name);
        _ = try tab.ok("Runtime.terminateExecution", .{});
        // Its database can be opened again once all of that is over.
        const heard = try tab.says(try tab.format("count({f}).then(left => left + ', ' + log)", .{std.json.fmt(case.name, .{})}));
        const want = try tab.format("{s}, {s}", .{ case.left, case.heard });
        testing.expectEqualStrings(want, heard) catch {
            std.debug.print("{s}\n", .{case.name});
            wrong += 1;
        };
    }
    try testing.expectEqual(@as(usize, 0), wrong);
}

test "a page whose scripts a client switches off in the middle of a transaction leaves nothing of it" {
    var profile = try Profile.make();
    defer profile.remove();
    var fx: events.Fixture = undefined;
    const page = try start(&fx, &profile);
    defer fx.stop();
    var wrong: usize = 0;
    // Each goes on for as long as somebody hears its events: none of them ends by itself.
    for ([_]Case{
        .{ .name = "an upgrade", .code = "openDb(NAME, q => { const s = q.transaction.objectStore('s'); const more = () => { s.put({ x: 1 }, log.length).onsuccess = more; log.push(''); }; more(); })", .left = "no database", .heard = "" },
        .{ .name = "a later transaction", .code = "openDb(NAME).then(db => { const s = begin(db); const more = () => { s.put({ x: 1 }, log.length).onsuccess = more; log.push(''); }; more(); })", .left = "0 0 0", .heard = "" },
    }) |case| {
        const tab = try page.opened("/page", null);
        try tab.run(try std.mem.replaceOwned(u8, fx.arena_state.allocator(), case.code, "NAME", try tab.format("{f}", .{std.json.fmt(case.name, .{})})));
        const waiting: give_up.Deadline = .default();
        while (waiting.on(case.name)) if (std.mem.eql(u8, try tab.says("log.length > 9"), "true")) break;
        _ = try tab.ok("Emulation.setScriptExecutionDisabled", .{ .value = true });
        testing.expectEqualStrings(case.left, try page.says(try page.format("count({f})", .{std.json.fmt(case.name, .{})}))) catch {
            std.debug.print("{s}\n", .{case.name});
            wrong += 1;
        };
    }
    try testing.expectEqual(@as(usize, 0), wrong);
}

test "a browser that ends while a page is in the middle of an IndexedDB event leaves a transaction whole or not at all" {
    try endsInAnEvent(.stopped);
}

test "a browser whose pages are ended in the middle of an IndexedDB event leaves a transaction whole or not at all" {
    try endsInAnEvent(.pages_ended);
}

/// One Browser after the other ends so, on the same profile, each with a database and an origin of its own.
fn endsInAnEvent(end: enum { stopped, pages_ended }) !void {
    var strings: std.heap.ArenaAllocator = .init(testing.allocator);
    defer strings.deinit();
    const arena = strings.allocator();
    var profile = try Profile.make();
    defer profile.remove();
    var urls: [cases.len][]const u8 = undefined;
    for (cases, &urls) |case, *url| {
        var fx: events.Fixture = undefined;
        const page = try start(&fx, &profile);
        defer fx.stop();
        try hangIn(page, case.code, case.name);
        // As a daemon does that is told to stop.
        if (end == .pages_ended) (try fx.browserHost()).endPages();
        url.* = try std.fmt.allocPrint(arena, "{s}/page", .{fx.origin});
    }
    var next = try profile.next();
    defer next.stop();
    var wrong: usize = 0;
    for (cases, urls) |case, url| next.expect(url, try std.fmt.allocPrint(arena, "count({f})", .{std.json.fmt(case.name, .{})}), case.left) catch |err| {
        std.debug.print("{s}: {t}\n", .{ case.name, err });
        wrong += 1;
    };
    try testing.expectEqual(@as(usize, 0), wrong);
}
