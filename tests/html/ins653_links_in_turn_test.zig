//! A page asks its links one after another, and then again: a menu that marks the entry of the page it is on, a list of links that is
//! filtered. The url of a link's href is parsed for the first question, and stands with the Browser for the next ones, for as many links
//! as a long page has (dom.hyperlink_url, GitHub #963): 64 places, one for each hash of an href, had two links that met in a place push
//! each other out, and of 40 links of a menu every other question parsed again.
//!
//! - Each url is parsed once, however many links are asked in turn, to the most that the Browser keeps; one that went is parsed again.
//! - What a getter answers is what `new URL(href, document.baseURI)` says, whatever was asked before, wherever the base has gone since.
//! - The store has a limit in bytes too: a page that asks for the parts of long data: URLs leaves the last one there.
//!
//! And a form that has nothing of its own - no control, no name of the past - says itself that it names none, where V8 asks it for each
//! of its members before the prototype has a say (HTML 4.10.3 [LegacyOverrideBuiltIns]).

const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;
const Recent = dom.hyperlink_url.Recent;

const links =
    \\globalThis.links = (n, href) => Array.from({ length: n }, (_, i) => { const a = document.createElement('a'); a.href = href(i); return a; });
    \\globalThis.asks = (all, times) => { let k = 0; for (let t = 0; t < times; t++) for (const a of all) k += a.search.length + a.pathname.length; return k; };
    \\'ok'
;

test "the url of each of a page's links is parsed once, whichever of them were asked between" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(links);
    var counted: dom.work_counts.Counts = .{};
    const counting = dom.work_counts.overrideForTest(&counted);
    defer counting.restore();
    inline for (.{
        // tests/perf/workloads/url.html's row.
        .{ 16, "(i) => 'https://example.com/path?q=' + i + '&r=' + i * 7" },
        .{ 40, "(i) => '/section/page-' + i" },
        .{ 100, "(i) => '?page=' + i" },
        // With those before them, more than a page has: the last ones asked are there.
        .{ 500, "(i) => 'https://' + i + '.example.com/a/list/of/links/' + i % 7" },
    }) |row| {
        errdefer std.debug.print("{d} links, {s}: {d} parsed\n", .{ row[0], row[1], counted.link_urls_parsed });
        try fixture.expectOk(std.fmt.comptimePrint("globalThis.all = links({d}, {s}); asks(all, 1) > 0 ? 'ok' : 'nothing'", .{ row[0], row[1] }));
        try testing.expectEqual(@as(u64, row[0]), counted.link_urls_parsed);
        try fixture.expectOk("asks(all, 3) > 0 && asks(all.reverse(), 2) > 0 ? 'ok' : 'nothing'");
        try testing.expectEqual(@as(u64, row[0]), counted.link_urls_parsed);
        // Another link with an href that was asked is another reader of the same url.
        try fixture.expectOk("asks(all.map((a) => a.cloneNode()), 1) > 0 ? 'ok' : 'nothing'");
        try testing.expectEqual(@as(u64, row[0]), counted.link_urls_parsed);
        counted.link_urls_parsed = 0;
    }
    // More than the Browser keeps are parsed again.
    try fixture.expectOk("asks(links(2000, (i) => '/many/' + i), 2) > 0 ? 'ok' : 'nothing'");
    try testing.expect(counted.link_urls_parsed > 2000);
}

test "a link's parts are those of its href in its document, whatever was asked before it" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(links);
    try fixture.expectOk(
        \\const parts = ['href', 'protocol', 'username', 'password', 'host', 'hostname', 'port', 'pathname', 'search', 'hash', 'origin'];
        \\const all = links(24, () => '');
        \\let seed = 3; const draw = (n) => ((seed = (Math.imul(seed, 1103515245) + 12345) & 0x7fffffff) >>> 12) % n;
        \\const shapes = [(i) => '/p/' + i, (i) => '?q=' + i, (i) => '#h' + i, (i) => 'https://u:p' + i + '@h' + i % 9 + '.test:81/x', (i) => '../up/' + i, (i) => '//other.test/' + i, (i) => 'data:,' + i, (i) => 'mailto:a' + i, (i) => 'x'.repeat(i) + '?long', (i) => 'http://[' + i, (i) => ' /tab\t/' + i + '\u20ac'];
        \\const bases = [null, 'https://one.test/a/b/c', 'http://two.test:8080/d?e#f', 'https://one.test/a/b/d'];
        \\const base = document.createElement('base');
        \\const wrong = [];
        \\for (let step = 0; step < 3000 && !wrong.length; step++) {
        \\  if (draw(100) === 0) { const to = bases[draw(4)]; if (to === null) base.remove(); else { base.href = to; document.head.append(base); } }
        \\  const a = all[draw(all.length)];
        \\  if (draw(3) === 0) a.setAttribute('href', shapes[draw(shapes.length)](draw(400)));
        \\  const part = parts[draw(parts.length)], href = a.getAttribute('href');
        \\  let url = null; try { url = new URL(href, document.baseURI); } catch {}
        \\  const says = url ? url[part] : part === 'href' ? href : part === 'protocol' ? ':' : '';
        \\  if (a[part] !== says) wrong.push(`${part} of ${JSON.stringify(href)} in ${document.baseURI}: ${JSON.stringify(a[part])}, not ${JSON.stringify(says)}`);
        \\}
        \\wrong.length ? wrong[0] : 'ok'
    );
}

test "long urls leave no more than the last one behind" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(links);
    const scope = fixture.browser.scope;
    try fixture.expectOk("asks(links(300, (i) => '/short/' + i), 1) > 0 ? 'ok' : 'nothing'");
    const recent = scope.existingTable(.link_urls, Recent) orelse return error.NoStore;
    try testing.expectEqual(@as(usize, 300), recent.count());
    try testing.expect(recent.bytes() < 300 * 512);
    // Twenty of 200 KB: each is longer than what the store may have of others beside it.
    try fixture.expectOk("asks(links(20, (i) => 'data:text/plain,' + i + 'x'.repeat(200000)), 2) > 0 ? 'ok' : 'nothing'");
    try testing.expect(recent.count() <= 2 and recent.bytes() < 1_000_000);
    // A short one is enough for the rest to go.
    try fixture.expectOk("asks(links(8, (i) => '/after/' + i), 3) > 0 ? 'ok' : 'nothing'");
    try testing.expectEqual(@as(usize, 8), recent.count());
    try testing.expect(recent.bytes() < 8 * 512);
}

/// A loop's body: a read of a form that has no control and no name of the past.
const form_reads = [_][]const u8{
    "if (form.action === 'http://bind621.test/orders') k++;",
    "if (form.method === 'get') k++;",
    "if (form.nobody === undefined) k++;",
    "if (form.appendChild !== undefined) k++;",
};

test "a form that names nothing says so itself" {
    if (!bind621_page.counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk("globalThis.form = document.createElement('form'); form.setAttribute('action', '/orders'); 'ok'");
    inline for (form_reads) |body| {
        errdefer std.debug.print("read: {s}\n", .{body});
        const missed = try fixture.counter("direct_named_misses");
        try fixture.expectOk(comptime bind621_page.loopOf(body));
        try testing.expectEqual(@as(i64, 100), try fixture.counter("direct_named_misses") - missed);
    }
    // With a control in it, in a document whose controls may name it, or beside one that the parser gave it, it looks for its names.
    try fixture.expectOk(
        \\const at = (f) => [f.a?.id, f.b?.id, 'a' in f, 'b' in f, f.length].join();
        \\const said = [at(form)];
        \\form.append(Object.assign(document.createElement('input'), { name: 'a', id: 'one' })); said.push(at(form));
        \\const other = document.createElement('form'); other.id = 'other'; said.push(at(other));
        \\document.body.append(other); document.body.append(Object.assign(document.createElement('input'), { name: 'b', id: 'two' })); document.body.lastChild.setAttribute('form', 'other'); said.push(at(other));
        \\const table = new DOMParser().parseFromString('<table><form id=t><tr><td><input name=a id=three></table>', 'text/html').querySelector('table'); table.remove(); said.push(at(table.querySelector('form')));
        \\JSON.stringify(said) === JSON.stringify([',,false,false,0', 'one,,true,false,1', ',,false,false,0', ',two,false,true,1', 'three,,true,false,1']) ? 'ok' : JSON.stringify(said)
    );
}
