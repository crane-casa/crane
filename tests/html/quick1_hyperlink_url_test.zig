//! A hyperlink's URL getters read the url "set the url" makes, kept parsed on
//! the element (GitHub #656, lane quick1): what each getter answers must
//! follow everything the spec's "reinitialize url" would see - an href
//! change, a <base> inserted, changed or removed, the document's URL
//! changed, adoption into a document with another base URL or another
//! encoding - and a blob URL with an opaque path keeps its url after it is
//! revoked. HTML 4.6.3 "API for a and area elements".
//! tests/html is one executable: the engine may already be started.
const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const browser_mod = @import("browser");

const Browser = browser_mod.Browser;

const page_url = "http://quick1.test/dir/page.html";

const Fixture = struct {
    browser: *Browser,
    page: u64,

    fn start(markup: []const u8) !Fixture {
        const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "" });
        errdefer browser.deinit();
        try browser.navigateWithOptions(page_url, .window, .{ .skip_load = true });
        const context = browser.current_context orelse return error.NoPage;
        try context.loadHTML(markup, .{ .base_url = page_url });
        return .{ .browser = browser, .page = browser.hostTraversableId() orelse return error.NoPage };
    }

    fn stop(self: *Fixture) void {
        self.browser.deinit();
    }

    /// Run `source` in the page, which must answer "ok".
    fn expectOk(self: *Fixture, source: []const u8) !void {
        const realm = self.browser.traversableRealm(self.page) orelse return error.NoRealm;
        const answer = try engine.evaluateClassicScriptToString(realm, .{ .utf8 = source }, "", null, testing.allocator, .{ .report = ignoreReport });
        defer testing.allocator.free(answer);
        if (!std.mem.eql(u8, answer, "ok")) std.debug.print("answer: {s}\n", .{answer});
        try testing.expectEqualStrings("ok", answer);
    }
};

fn ignoreReport(_: ?*anyopaque, _: *const engine.ErrorInfo) void {}

/// The page's helper: `check(label, got, want)` collects mismatches, and
/// `done()` answers "ok" or lists them.
const helpers =
    \\const bad = [];
    \\function check(label, got, want) { if (got !== want) bad.push(label + ': ' + JSON.stringify(got) + ' != ' + JSON.stringify(want)); }
    \\function done() { return bad.length ? bad.join('; ') : 'ok'; }
    \\
;

test "the getters follow an href change, and a setter then a getter" {
    var fixture = try Fixture.start("<!doctype html><body>");
    defer fixture.stop();
    try fixture.expectOk(helpers ++
        \\const a = document.createElement('a');
        \\check('none', a.search + a.pathname + a.href, '');
        \\check('no href protocol', a.protocol, ':');
        \\a.href = 'https://example.com/p?x=1#f';
        \\for (let i = 0; i < 3; i++) check('search ' + i, a.search, '?x=1');
        \\check('host', a.host, 'example.com');
        \\a.href = 'https://example.org:8080/q?y=2';
        \\check('search after change', a.search, '?y=2');
        \\check('host after change', a.host, 'example.org:8080');
        \\check('port', a.port, '8080');
        \\check('hash gone', a.hash, '');
        \\a.setAttribute('href', 'https://[::1]/z');
        \\check('hostname', a.hostname, '[::1]');
        \\a.search = '?set';
        \\check('search set', a.search, '?set');
        \\check('href after set', a.href, 'https://[::1]/z?set');
        \\a.pathname = '/new';
        \\check('pathname set', a.pathname, '/new');
        \\a.removeAttribute('href');
        \\check('removed', a.search + a.host + a.href, '');
        \\a.href = 'http://a b/';
        \\check('failure: href is the attribute', a.href, 'http://a b/');
        \\check('failure: search', a.search, '');
        \\done()
    );
}

test "the getters follow a base element inserted, changed and removed, and the document's URL" {
    var fixture = try Fixture.start("<!doctype html><head></head><body>");
    defer fixture.stop();
    try fixture.expectOk(helpers ++
        \\const a = document.createElement('a');
        \\a.href = 'sub/x.html?q=1';
        \\check('page base', a.pathname, '/dir/sub/x.html');
        \\check('page href', a.href, 'http://quick1.test/dir/sub/x.html?q=1');
        \\const base = document.createElement('base');
        \\base.href = 'https://other.test/root/';
        \\document.head.append(base);
        \\check('base inserted', a.href, 'https://other.test/root/sub/x.html?q=1');
        \\check('base inserted host', a.host, 'other.test');
        \\base.href = 'https://third.test/';
        \\check('base changed', a.pathname, '/sub/x.html');
        \\check('base changed host', a.host, 'third.test');
        \\base.remove();
        \\check('base removed', a.href, 'http://quick1.test/dir/sub/x.html?q=1');
        \\history.pushState(null, '', '/elsewhere/deeper/page2.html');
        \\check('pushState', a.pathname, '/elsewhere/deeper/sub/x.html');
        \\done()
    );
}

test "adopted into a document with another base URL or another encoding, the getters follow" {
    var fixture = try Fixture.start("<!doctype html><meta charset=windows-1252><body>");
    defer fixture.stop();
    try fixture.expectOk(helpers ++
        \\check('encoding', document.characterSet, 'windows-1252');
        \\const a = document.createElement('a');
        \\a.href = 'https://example.com/?\u00e9';
        \\check('windows-1252 query', a.search, '?%E9');
        \\const other = document.implementation.createHTMLDocument('');
        \\other.body.append(a);
        \\check('utf-8 query after adoption', a.search, '?%C3%A9');
        \\const rel = document.createElement('a');
        \\rel.href = 'r.html';
        \\check('relative here', rel.pathname, '/dir/r.html');
        \\const based = document.implementation.createHTMLDocument('');
        \\const b = based.createElement('base'); b.href = 'https://based.test/x/'; based.head.append(b);
        \\based.body.append(rel);
        \\check('relative after adoption', rel.href, 'https://based.test/x/r.html');
        \\document.body.append(rel);
        \\check('relative back', rel.href, 'http://quick1.test/dir/r.html');
        \\done()
    );
}

test "a blob URL keeps its url after it is revoked" {
    var fixture = try Fixture.start("<!doctype html><body>");
    defer fixture.stop();
    try fixture.expectOk(helpers ++
        \\const url = URL.createObjectURL(new Blob(['x']));
        \\const a = document.createElement('a');
        \\a.href = url;
        \\check('protocol', a.protocol, 'blob:');
        \\const path = a.pathname;
        \\check('origin', a.origin, 'http://quick1.test');
        \\URL.revokeObjectURL(url);
        \\check('protocol after revoke', a.protocol, 'blob:');
        \\check('pathname after revoke', a.pathname, path);
        \\check('href after revoke', a.href, url);
        \\done()
    );
}
