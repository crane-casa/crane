//! What a response with `Clear-Site-Data` takes away of its site (Clear Site Data 4.2.4 and 4.2.5; GitHub #1169): the cookies of its registrable
//! domain with "cookies", every storage of its origin with "storage", each of the partition alone that the response came into. A site that
//! logged a person out so was still logged in.
//!
//! The pages are on names below localhost, whose origins are trustworthy with http (4.2 step 1), each a site of its own: the public suffix list
//! has no `localhost`. The test's server is the Browser's proxy.
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");
const http = @import("hc1_http_server.zig");
const loop_settle = @import("loop_settle.zig");
const Browser = @import("browser").Browser;

const page = "<!doctype html><script src=/kept.js></script><body>";
const routes = [_]http.Route{
    .{ .path = "/page", .content_type = "text/html", .body = page, .cache_control = "no-store", .headers = "Set-Cookie: secret=1; HttpOnly; Path=/\r\n" },
    .{ .path = "/tab", .content_type = "text/html", .body = page ++ "<script>onload = () => opener.postMessage('here', '*')</script>", .cache_control = "no-store" },
    .{ .path = "/kept.js", .content_type = "text/javascript", .cache_control = "no-store", .body = kept_script },
    .{ .path = "/cookies", .body = "bye", .cache_control = "no-store", .headers = "Clear-Site-Data: \"cookies\"\r\n" },
    .{ .path = "/storage", .body = "bye", .cache_control = "no-store", .headers = "Clear-Site-Data: \"storage\"\r\n" },
    .{ .path = "/both", .content_type = "text/html", .body = page, .cache_control = "no-store", .headers = "Clear-Site-Data: \"cookies\", \"storage\"\r\nSet-Cookie: new=1; Path=/\r\n" },
    .{ .path = "/worker.js", .content_type = "text/javascript", .cache_control = "no-store", .body = "fetch('/storage').then(() => { postMessage('done'); close(); });" },
    .{ .path = "/plain", .body = "hello", .cache_control = "no-store" },
};

/// `fill()` puts something of the site into each place that it has, and `left()` counts what is there.
const kept_script =
    \\const heard = [], open = () => new Promise((yes, no) => { const request = indexedDB.open('db', 1); request.onupgradeneeded = () => request.result.createObjectStore('store').put('value', 'key'); request.onsuccess = () => yes(request.result); request.onerror = () => no(request.error); });
    \\const fill = async () => {
    \\  document.cookie = 'plain=1; Path=/'; localStorage.name = 'value'; sessionStorage.name = 'value';
    \\  globalThis.base = await open(); base.onclose = () => heard.push('close of ' + base.name);
    \\  await (await caches.open('cache')).put('/kept', new Response('kept'));
    \\};
    \\const left = async () => [document.cookie || 'no cookie', localStorage.length, sessionStorage.length, (await indexedDB.databases()).length, (await caches.keys()).length].join(' ');
    \\addEventListener('storage', event => heard.push('storage ' + [event.key, event.oldValue, event.newValue, event.storageArea === localStorage ? 'local' : 'session'].join(' ')));
    \\addEventListener('message', async event => { if (self !== top) parent.postMessage(await eval('(async () => {' + event.data + '})()'), '*'); });
    \\const run = steps => { globalThis.answer = 'pending'; steps().then(value => { answer = String(value); }, error => { answer = 'failed: ' + error + ' ' + error.stack; }); };
;

const Site = struct {
    server: *http.Server,
    browser: *Browser,
    proxy: [64]u8 = undefined,

    fn open(self: *Site, url: []const u8) !void {
        self.server = try http.Server.start(testing.allocator, &routes);
        errdefer self.server.stop();
        const proxy = try self.server.proxyUrl(&self.proxy);
        self.browser = try Browser.init(testing.allocator, .{ .snapshot_path = "", .proxy = .{ .manual = .{ .http = proxy, .https = proxy, .no_proxy = "" } } });
        errdefer self.browser.deinit();
        try self.browser.navigate(url, .window);
        try loop_settle.settle(self.browser);
    }

    /// The tab goes to `url`: its session storage goes with it.
    fn go(self: *Site, url: []const u8) !void {
        try self.browser.navigateInPlace(url);
        try loop_settle.settle(self.browser);
    }

    fn close(self: *Site) void {
        self.browser.deinit();
        self.server.stop();
    }

    /// What `steps`, the body of an async function of the page, answers.
    fn expect(self: *Site, steps: []const u8, want: []const u8) !void {
        const context = self.browser.current_context orelse return error.NoPage;
        const source = try std.fmt.allocPrint(testing.allocator, "run(async () => {{ {s} }})", .{steps});
        defer testing.allocator.free(source);
        try context.runScript(source);
        try loop_settle.settle(self.browser);
        const answer = try context.evaluateScriptToString("answer", testing.allocator);
        defer testing.allocator.free(answer);
        try testing.expectEqualStrings(want, answer);
    }

    /// The names and hosts of the cookies there are, HttpOnly ones too, in alphabetical order.
    fn expectCookies(self: *Site, want: []const u8) !void {
        var names: std.ArrayList([]u8) = .empty;
        defer {
            for (names.items) |name| testing.allocator.free(name);
            names.deinit(testing.allocator);
        }
        for (self.browser.cookie_jar.cookies.items) |cookie| {
            const below = if (cookie.partition_key) |key| key.top_level_site else "";
            try names.append(testing.allocator, try std.fmt.allocPrint(testing.allocator, "{s} of {s}{s}{s}", .{ cookie.name, cookie.domain orelse "nobody", if (below.len == 0) "" else " below ", below }));
        }
        std.mem.sort([]u8, names.items, {}, struct {
            fn before(_: void, a: []u8, b: []u8) bool {
                return std.mem.lessThan(u8, a, b);
            }
        }.before);
        const all = try std.mem.join(testing.allocator, ", ", names.items);
        defer testing.allocator.free(all);
        try testing.expectEqualStrings(want, all);
    }
};

fn eachType() !void {
    var site: Site = undefined;
    try site.open("http://shop.localhost/page");
    defer site.close();
    try site.expect("await fill(); return left();", "plain=1 1 1 1 1");
    // Nothing of a response that does not say so, and each type for itself.
    try site.expect("await (await fetch('/plain')).text(); return left();", "plain=1 1 1 1 1");
    try site.expect("await fetch('/cookies'); return left();", "no cookie 1 1 1 1");
    try site.expectCookies("");
    try site.expect("document.cookie = 'plain=2; Path=/'; await fetch('/storage'); return left();", "plain=2 0 0 0 0");
    // The page's connection was closed by force, and it can open the database anew. No script of its own emptied the other two.
    try site.expect("return heard.sort().join(', ');", "close of db, storage    local, storage    session");
    try site.expect("const again = await open(), value = again.transaction('store').objectStore('store').count(); return new Promise(yes => { value.onsuccess = () => yes(value.result); });", "1");
}

test "a response takes the cookies of its site, or its storages, or both (GitHub #1169)" {
    try helpers.onFreshThread(eachType);
}

fn navigated() !void {
    var site: Site = undefined;
    try site.open("http://shop.localhost/page");
    defer site.close();
    try site.expect("await fill(); base.close(); return left();", "plain=1 1 1 1 1");
    try site.expectCookies("plain of shop.localhost, secret of shop.localhost");
    // Before the response is shown, and after its own `Set-Cookie`: WPT clear-site-data/set-cookie-before-clear-cookies and -after-, which
    // Chrome, Firefox and Safari pass.
    try site.go("http://shop.localhost/both");
    try site.expect("return left();", "no cookie 0 0 0 0");
    try site.expectCookies("");
}

test "a page that logs out by its own response begins with nothing of the site (GitHub #1169)" {
    try helpers.onFreshThread(navigated);
}

fn wholeDomain() !void {
    var site: Site = undefined;
    try site.open("http://a.shop.localhost/page");
    defer site.close();
    try site.expect("document.cookie = 'wide=1; Path=/x; Domain=shop.localhost'; await fill(); return left();", "plain=1 1 1 1 1");
    try site.go("http://b.shop.localhost/page");
    try site.go("http://bank.localhost/page");
    try site.expectCookies("plain of a.shop.localhost, secret of a.shop.localhost, secret of b.shop.localhost, secret of bank.localhost, wide of shop.localhost");
    try site.go("http://b.shop.localhost/both");
    try site.expectCookies("secret of bank.localhost");
    // The storages are the origin's.
    try site.go("http://a.shop.localhost/page");
    try site.expect("return left();", "no cookie 1 1 1 1");
}

test "the cookies that go are those of the whole registrable domain, the storages those of the origin (GitHub #1169)" {
    try helpers.onFreshThread(wholeDomain);
}

fn others() !void {
    var site: Site = undefined;
    try site.open("http://shop.localhost/page");
    defer site.close();
    // Another document of the origin hears of it, and so does this one, whose steps did not clear anything themselves.
    try site.expect(
        \\await fill(); const frame = document.createElement('iframe'); frame.src = '/page'; await new Promise(yes => { frame.onload = yes; document.body.append(frame); });
        \\await fetch('/storage'); await new Promise(yes => setTimeout(yes)); return [...heard].sort().join(', ') + '; ' + frame.contentWindow.eval('[...heard].sort().join(", ")');
    , "close of db, storage    local, storage    session; storage    local, storage    session");
    // A response that a worker fetched: before its page hears from it.
    try site.expect(
        \\heard.length = 0; await fill(); const worker = new Worker('/worker.js'); await new Promise(yes => { worker.onmessage = yes; }); return left();
    , "plain=1 0 0 0 0");
}

test "the open pages of the origin hear that their storages are empty, whoever fetched the response (GitHub #1169)" {
    try helpers.onFreshThread(others);
}

fn running() !void {
    var site: Site = undefined;
    try site.open("http://shop.localhost/page");
    defer site.close();
    // Of a transaction that is at work the requests fail and then it does itself, before its connection says that it was closed.
    try site.expect(
        \\await fill(); const said = [], work = () => { const put = transaction.objectStore('store').put('late', 'other'); put.onsuccess = work; put.onerror = () => said.push('request ' + put.error.name); };
        \\const transaction = base.transaction('store', 'readwrite'); transaction.oncomplete = () => said.push('complete'); transaction.onabort = () => said.push('transaction ' + transaction.error.name);
        \\const over = new Promise(yes => { base.onclose = () => { said.push('close'); yes(); }; }); work(); await fetch('/storage'); await over;
        \\try { base.transaction('store'); } catch (error) { said.push(error.name); } return said.join(', ') + '; ' + await left();
    , "request AbortError, transaction AbortError, close, InvalidStateError; plain=1 0 0 0 0");
    // One that is being made: the request that opens it fails. And what waits for it makes a database of its own.
    try site.expect(
        \\const said = [], request = indexedDB.open('made', 3); let work;
        \\const over = new Promise(yes => { request.onsuccess = () => yes('opened'); request.onerror = () => yes(request.error.name); });
        \\await new Promise(yes => { request.onupgradeneeded = () => { const store = request.result.createObjectStore('store'); work = () => { store.put('value', 'key').onsuccess = work; }; work(); yes(); }; });
        \\const behind = indexedDB.open('made', 1), next = new Promise(yes => { behind.onsuccess = () => yes(`version ${behind.result.version} with ${behind.result.objectStoreNames.length}`); behind.onerror = () => yes(behind.error.name); });
        \\await fetch('/storage'); return await over + ', ' + await next + '; ' + await left();
    , "AbortError, version 1 with 0; plain=1 0 0 1 0");
}

test "what a page does in a database when it goes is aborted, and the page hears close (GitHub #1169)" {
    try helpers.onFreshThread(running);
}

fn tabs() !void {
    var site: Site = undefined;
    try site.open("http://shop.localhost/page");
    defer site.close();
    try site.expect(
        \\await fill(); let popup; await new Promise(yes => { addEventListener('message', yes, { once: true }); popup = window.open('/tab'); }); popup.sessionStorage.other = 'of the other tab';
        \\const there = () => popup.eval('left()'), before = await there(); await fetch('/storage'); return before + '; ' + await there() + '; ' + await left();
    , "plain=1 1 2 1 1; plain=1 0 0 0 0; plain=1 0 0 0 0");
}

test "the session storage of each tab goes, whichever of them fetched the response (GitHub #1169)" {
    try helpers.onFreshThread(tabs);
}

fn partitions() !void {
    var site: Site = undefined;
    try site.open("http://bank.localhost/page");
    defer site.close();
    try site.expect("await fill(); base.close(); document.cookie = 'own=1; Secure; Path=/; Partitioned'; return left();", "plain=1; own=1 1 1 1 1");
    try site.go("http://shop.localhost/page");
    // bank's frame in shop's page has storages of its own, and a partitioned cookie, which are what its log-out takes away.
    try site.expect(
        \\const frame = document.createElement('iframe'); frame.src = 'http://bank.localhost/page'; await new Promise(yes => { frame.onload = yes; document.body.append(frame); });
        \\const ask = steps => new Promise(yes => { addEventListener('message', event => yes(event.data), { once: true }); frame.contentWindow.postMessage(steps, '*'); });
        \\const before = await ask("await fill(); base.close(); document.cookie = 'below=1; Secure; SameSite=None; Path=/; Partitioned'; return left();");
        \\return before + '; ' + await ask("await fetch('/both'); return left();");
    , "below=1 1 1 1 1; no cookie 0 0 0 0");
    // (The cookies that are in no partition are one jar for every site: they go. The one of the site at the top stays, and so does all that
    // its own pages keep.)
    try site.expectCookies("own of bank.localhost below http://bank.localhost, secret of shop.localhost");
    try site.go("http://bank.localhost/page");
    try site.expect("return left();", "own=1 1 1 1 1");
}

test "a frame that logs out takes away what it has below this site, not what its own pages have (GitHub #1169)" {
    try helpers.onFreshThread(partitions);
}
