//! Lane bind621 (GitHub #829): `new URL(url, base)` makes one object. "Set url's query object to a new URLSearchParams object" (URL 6.1,
//! "initialize a URL object") was done for every url, with its list parsed of the url's query; few pages ask a url for its searchParams,
//! and no script can tell that the object is made when one does.
//!
//! - a url makes its query object at the first `searchParams`, once;
//! - its list is of the query the url has then, however that query came to be, and from there on each changes the other;
//! - a url of a frame that is gone makes one too.
//!
//! And a url is its object, with one block of the heap if its text is long, from its first byte to its end: nothing is made of a base URL that is
//! given as text, a yes of `canParse()` asks for no memory, and a url that a page drops is given back with the others of its collection. Its
//! object is the realm's next url, as a dead event's is the next event (runtime.DeadObjects), and what waits so is one collection's dead of
//! every kind taken together.
const std = @import("std");
const testing = std.testing;
const bind621_page = @import("bind621_page.zig");
const loop_settle = @import("loop_settle.zig");
const h = @import("refcount_holders_helpers.zig");
const interfaces = @import("interfaces");
const runtime = h.runtime;
const Fixture = bind621_page.Fixture;

/// The page's objects of the interface `name`, by the Browser's slab.
fn live(fixture: *Fixture, name: []const u8) usize {
    var count: usize = 0;
    var slots = fixture.browser.scope.slab.iterateLive();
    while (slots.next()) |instance| if (std.mem.eql(u8, instance.vtable.name, name)) {
        count += 1;
    };
    return count;
}

test "a URL is one object until script asks for its searchParams" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    const urls = live(&fixture, "URL");
    const queries = live(&fixture, "URLSearchParams");
    try fixture.expectOk("globalThis.kept = []; for (let i = 0; i < 50; i++) kept.push(new URL('../x?y=' + i, 'https://example.test/a/b'), URL.parse('https://example.test/?' + i)); 'ok'");
    try testing.expectEqual(urls + 100, live(&fixture, "URL"));
    try testing.expectEqual(queries, live(&fixture, "URLSearchParams"));
    // Reading, writing and serializing the url needs none either.
    try fixture.expectOk("for (const url of kept) { url.search = '?z=' + url.search.length; url.href += '&more'; url.hash = url.search; JSON.stringify(url); } 'ok'");
    try testing.expectEqual(queries, live(&fixture, "URLSearchParams"));
    try fixture.expectOk("kept.slice(0, 10).every((url) => url.searchParams === url.searchParams && url.searchParams instanceof URLSearchParams && url.searchParams.has('more')) ? 'ok' : 'no'");
    try testing.expectEqual(queries + 10, live(&fixture, "URLSearchParams"));
}

test "a query object asked for late says what one asked for at once does, and each changes the other" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\(() => {
        \\  const bad = [];
        \\  // What may have happened to a url before its query object is asked for.
        \\  const steps = {
        \\    nothing: (u) => {},
        \\    search: (u) => { u.search = '?e=%C3%A9&f=1+2&g'; },
        \\    'search of raw text': (u) => { u.search = '?\u00e9=a b\t\n&"=\'<>#'; },
        \\    'an empty search': (u) => { u.search = ''; },
        \\    'a lone ?': (u) => { u.search = '?'; },
        \\    href: (u) => { u.href = 'https://other.test/?h=1&h=2'; },
        \\    'href with no query': (u) => { u.href = 'https://other.test/x'; },
        \\    'an href that fails': (u) => { try { u.href = 'https://a b'; } catch {} },
        \\    others: (u) => { u.protocol = 'http:'; u.host = 'x.test:81'; u.port = ''; u.pathname = '/p?q'; u.username = 'u'; u.password = 'p'; u.hash = 'h'; },
        \\  };
        \\  for (const text of ['https://example.test/a?b=c&b=d%20e', 'https://example.test/', 'https://example.test/?', 'foo:bar?b=\'&c', 'https://example.test/?\u00e9=%FF']) {
        \\    for (const [name, step] of Object.entries(steps)) {
        \\      const early = new URL(text), late = new URL(text), query = early.searchParams;
        \\      step(early); step(late);
        \\      const same = (what) => {
        \\        if (JSON.stringify([...query]) !== JSON.stringify([...late.searchParams])) bad.push(text + ', ' + name + ', ' + what + ': ' + JSON.stringify([...late.searchParams]) + ', not ' + JSON.stringify([...query]));
        \\        if (early.href !== late.href) bad.push(text + ', ' + name + ', ' + what + ': ' + late.href + ', not ' + early.href);
        \\      };
        \\      same('asked');
        \\      if (query !== early.searchParams || late.searchParams !== late.searchParams) bad.push(name + ': another object');
        \\      query.append('new', '\u00e9 &='); late.searchParams.append('new', '\u00e9 &='); same('appended');
        \\      step(early); step(late); same('changed again');
        \\      for (const params of [query, late.searchParams]) for (const key of [...params.keys()]) params.delete(key);
        \\      same('emptied');
        \\      if (late.search !== '') bad.push(text + ', ' + name + ': a query is left, ' + late.search);
        \\    }
        \\  }
        \\  return bad.length ? bad.slice(0, 6).join('\n') : 'ok';
        \\})()
    );
}

test "a query object outlives its url, and a url its query object, whenever it was made" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk("globalThis.queries = []; for (let i = 0; i < 40; i++) { const url = new URL('https://example.test/?n=' + i); queries.push(url.searchParams); } 'ok'");
    try fixture.collect();
    try fixture.expectOk("queries.every((query, i) => { query.append('m', 1); return query.toString() === 'n=' + i + '&m=1'; }) ? 'ok' : 'no'");
    try fixture.expectOk("queries = null; globalThis.urls = []; for (let i = 0; i < 40; i++) { const url = new URL('https://example.test/?n=' + i); if (i % 2) url.searchParams.append('m', 1); urls.push(url); } 'ok'");
    try fixture.collect();
    try fixture.expectOk("urls.every((url, i) => { url.searchParams.append('l', 2); return url.href === 'https://example.test/?n=' + i + (i % 2 ? '&m=1' : '') + '&l=2'; }) ? 'ok' : 'no'");
}

test "a url of a frame that is gone gives its query object" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\(() => {
        \\  const frame = document.body.appendChild(document.createElement('iframe')), of = frame.contentWindow;
        \\  globalThis.left = [new of.URL('https://example.test/?a=1'), new of.URL('/b?a=1', 'https://example.test/')]; left[0].searchParams;
        \\  frame.remove();
        \\  return left.every((url) => url.searchParams.get('a') === '1' && (url.searchParams.set('a', '2'), url.search === '?a=2')) ? 'ok' : 'no';
        \\})()
    );
    try fixture.collect();
    try fixture.expectOk("left.every((url) => { url.search = 'c=3'; return [...url.searchParams].join() === 'c,3' && url.href.endsWith('?c=3'); }) ? 'ok' : 'no'");
}

/// What the Browser's heap is given back while this looks. (`heap.watchFrees` is the Debug check's own of a plain end: one at a time.)
const Freed = struct {
    count: std.atomic.Value(usize) = .init(0),

    fn begin(self: *Freed, fixture: *Fixture) !void {
        (fixture.browser.scope.existingHeapEngine() orelse return error.NoHeap).setAllocObserver(.{ .context = self, .on_alloc = pass, .on_free = note });
    }

    fn end(fixture: *Fixture) void {
        fixture.browser.scope.existingHeapEngine().?.setAllocObserver(null);
    }

    fn pass(_: ?*anyopaque, _: runtime.heap.PartitionId, _: usize, _: usize) void {}

    fn note(context: ?*anyopaque, _: runtime.heap.PartitionId, _: usize) void {
        const self: *Freed = @ptrCast(@alignCast(context.?));
        _ = self.count.fetchAdd(1, .monotonic);
    }
};

/// How many blocks of the Browser's heap the page gives back while it runs `source`.
fn freesOf(fixture: *Fixture, source: []const u8) !usize {
    var freed: Freed = .{};
    try freed.begin(fixture);
    defer Freed.end(fixture);
    try fixture.expectOk(source);
    return freed.count.load(.monotonic);
}

test "what a page makes and asks of URLs gives the heap nothing back but what the call itself stood on" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk("globalThis.kept = []; globalThis.script = document.createElement('script'); script.src = '../x?y=z'; 'ok'");
    const Row = struct { most: usize, body: []const u8 };
    for ([_]Row{
        .{ .most = 0, .body = "kept.push(new URL('../x?y=' + i, 'https://example.test/a/b'));" },
        .{ .most = 0, .body = "kept.push(new URL('https://example.test/a/b?' + i));" },
        .{ .most = 0, .body = "kept.push(URL.parse('/x?y=' + i, 'https://example.test/a/b'));" },
        .{ .most = 0, .body = "if (!URL.canParse('https://example.test/a/b?' + i) || !URL.canParse('../x', 'https://example.test/a/b')) throw i;" },
        // The text that the binding makes a String of.
        .{ .most = 500, .body = "if (script.src !== 'http://bind621.test/x?y=z') throw script.src;" },
    }) |row| {
        const loop = try std.mem.concat(testing.allocator, u8, &.{ "for (let i = 0; i < 500; i++) { ", row.body, " } 'ok'" });
        defer testing.allocator.free(loop);
        // What the page keeps for them once is made.
        try fixture.expectOk(loop);
        const frees = try freesOf(&fixture, loop);
        errdefer std.debug.print("{d} blocks given back by 500 times {s}\n", .{ frees, row.body });
        // A script that does nothing gives a few back.
        try testing.expect(frees < row.most + 100);
    }
}

/// How many blocks of the Browser's heap go back as the page drops what it `kept`, and all of it ends.
fn freesOfEnds(fixture: *Fixture) !usize {
    var freed: Freed = .{};
    try freed.begin(fixture);
    defer Freed.end(fixture);
    try fixture.expectOk("kept.length = 0; 'ok'");
    try fixture.collect();
    try loop_settle.settle(fixture.browser);
    return freed.count.load(.monotonic);
}

test "a URL's text stands in its object, unless it is long or a setter made it" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    // A State with its room, and the word before it, are 256 bytes of the heap.
    try testing.expectEqual(256, std.mem.alignForward(usize, @sizeOf(interfaces.URL.State) + @sizeOf(usize), 16));
    const none = live(&fixture, "URL");
    // The storage of the objects goes back too, when the page comes to rest (runtime.DeadObjects): what the ends of short ones give back, a
    // text has no part in.
    var short: usize = 0;
    const Row = struct { texts: enum { unknown, none, one_each }, body: []const u8 };
    for ([_]Row{
        // What the page keeps for them once is made.
        .{ .texts = .unknown, .body = "new URL('https://example.test/a/b?c=d&n=' + i)" },
        .{ .texts = .unknown, .body = "new URL('https://example.test/a/b?c=d&n=' + i)" },
        .{ .texts = .none, .body = "URL.parse('../x?y=' + i, 'https://example.test/a/b/c')" },
        // The longest that stands there, and one byte more.
        .{ .texts = .none, .body = "new URL('https://example.test/'.padEnd(96, 'a'))" },
        .{ .texts = .one_each, .body = "new URL('https://example.test/'.padEnd(97, 'a'))" },
        .{ .texts = .one_each, .body = "Object.assign(new URL('https://example.test/'), { hash: i })" },
    }, 0..) |row, at| {
        errdefer std.debug.print("row {d}: {s}\n", .{ at, row.body });
        const loop = try std.mem.concat(testing.allocator, u8, &.{ "for (let i = 0; i < 500; i++) kept.push(", row.body, "); kept.length === 500 ? 'ok' : 'no'" });
        defer testing.allocator.free(loop);
        if (at == 0) try fixture.expectOk("globalThis.kept = []; 'ok'");
        try fixture.expectOk(loop);
        const frees = try freesOfEnds(&fixture);
        errdefer std.debug.print("{d} blocks went back, {d} of short ones\n", .{ frees, short });
        switch (row.texts) {
            .unknown => short = frees,
            .none => try testing.expect(frees <= short + 100),
            .one_each => try testing.expect(frees >= short + 400 and frees <= short + 700),
        }
        try testing.expect(live(&fixture, "URL") <= none + 8);
    }
}

test "URLs of every length keep what they say while others are made, changed and collected around them" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk("globalThis.all = []; globalThis.seed = 7; 'ok'");
    for (0..12) |_| {
        try fixture.expectOk(
            \\(() => {
            \\  const rnd = (n) => (seed = (seed * 48271) % 2147483647) % n;
            \\  const word = (n) => Array.from({ length: n }, () => 'abcdefghij'[rnd(10)]).join('');
            \\  const bad = [], textOf = (said) => 'https://' + said.host + said.path + said.query + said.hash;
            \\  for (let i = 0; i < 300; i++) {
            \\    const said = { host: word(1 + rnd(20)) + '.test', path: '/' + word(rnd(60)), query: rnd(2) ? '?' + word(1 + rnd(30)) : '', hash: rnd(3) ? '' : '#' + word(1 + rnd(9)) };
            \\    all.push([rnd(2) ? new URL(textOf(said)) : URL.parse(said.path + said.query + said.hash, 'https://' + said.host + '/z?z#z'), said]);
            \\  }
            \\  for (const [u, said] of all) {
            \\    const w = word(rnd(90));
            \\    switch (rnd(9)) {
            \\      case 0: u.pathname = w; said.path = '/' + w; break;
            \\      case 1: u.search = w; said.query = w && '?' + w; break;
            \\      case 2: u.hash = w; said.hash = w && '#' + w; break;
            \\      case 3: u.host = 'a' + w.slice(0, 40) + '.test'; said.host = 'a' + w.slice(0, 40) + '.test'; break;
            \\      case 4: said.path = '/' + w; u.href = textOf(said); break;
            \\      case 5: { const q = new URLSearchParams(said.query); q.append(w, w); u.searchParams.append(w, w); said.query = '?' + q; break; }
            \\    }
            \\    if (u.href !== textOf(said) || u.host !== said.host || u.pathname !== said.path || u.search !== said.query || u.hash !== said.hash || u.origin !== 'https://' + said.host) bad.push(u.href + ', not ' + textOf(said));
            \\  }
            \\  all = all.filter(() => rnd(3));
            \\  return bad.length ? bad.length + ': ' + bad.slice(0, 5).join('; ') : 'ok';
            \\})()
        );
        try fixture.collect();
    }
}

test "the URLs that a page dropped end together, but for those with a query object" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    const none = live(&fixture, "URL");
    const dropped = "(() => { for (let i = 0; i < 300; i++) new URL('../x?y=' + i, 'https://example.test/a/b').hash = i; })(); 'ok'";
    const asked = "(() => { for (let i = 0; i < 300; i++) new URL('https://example.test/?' + i).searchParams; })(); 'ok'";
    // What the page keeps for them once is made.
    try fixture.expectOk(dropped);
    try fixture.collect();
    try loop_settle.settle(fixture.browser);
    for ([_]struct { []const u8, i64, i64 }{ .{ dropped, 290, 400 }, .{ asked, 0, 20 }, .{ dropped, 290, 400 } }) |row| {
        const before = try fixture.counter("plain_object_ends");
        try fixture.expectOk(row[0]);
        try fixture.collect();
        try loop_settle.settle(fixture.browser);
        const ended = try fixture.counter("plain_object_ends") - before;
        errdefer std.debug.print("{d} ended together, of {s}\n", .{ ended, row[0] });
        try testing.expect(ended >= row[1] and ended <= row[2]);
        // Each is gone, however it went.
        try testing.expect(live(&fixture, "URL") <= none + 8);
    }
}

const round_size = 5000;

fn round(comptime made: []const u8) []const u8 {
    return "(function () { for (let i = 0; i < 5000; i++) { " ++ made ++ "; } })();";
}

const a_url = "new URL('../x?y=' + i, 'https://example.test/a/b')";
const an_event = "new Event('x')";

fn waitingOf(page: h.Page) !*runtime.DeadObjects.Agent {
    const agent = page.browser.event_loop orelse return error.NoEventLoop;
    return &(agent.deferred_teardown orelse return error.NoQueue).dead_objects;
}

fn deadUrlsAreTheNextOnes() !void {
    const page = try h.Page.open();
    defer page.close();
    const scope = runtime.BrowserScope.ofInstance((try page.node("document")).instance());
    // The first round's nobody counted; what the second's leave stays.
    for (0..2) |_| {
        try page.run(comptime round(a_url));
        try page.run("TestUtils.gc();");
    }
    for (0..3) |_| {
        const before = scope.slab.stats().total_allocated;
        try page.run(comptime round(a_url));
        const asked = scope.slab.stats().total_allocated - before;
        errdefer std.debug.print("{d} objects asked of the heap\n", .{asked});
        // The newest dead may not be issued yet.
        try testing.expect(asked < round_size / 2);
        try page.run("TestUtils.gc();");
    }
    // Each is a url as any other, whatever the one before it in its place was.
    try page.run(comptime "(function () { const u = new URL('https://u:p@example.test:81/a?b=c#d'); u.searchParams.append('e', 'f'); globalThis.kept = u; })(); " ++ round("const u = " ++ a_url ++ "; u.hash = i; if (u.searchParams.size !== 1 || u.href !== 'https://example.test/x?y=' + i + '#' + i) throw new Error(u.href)"));
    try page.run("TestUtils.gc();");
    try page.run(comptime round("const u = " ++ a_url ++ "; if (u.href !== 'https://example.test/x?y=' + i || u.hash !== '' || u.searchParams.get('y') !== String(i)) throw new Error(u.href)") ++ " if (kept.href !== 'https://u:p@example.test:81/a?b=c&e=f#d') throw new Error(kept.href);");
}

test "the object of a dead URL is the realm's next one, and a URL as any other" {
    try h.onFreshThread(deadUrlsAreTheNextOnes);
}

fn oneCollectionsDeadWait() !void {
    const page = try h.Page.open();
    defer page.close();
    const waiting = try waitingOf(page);
    const both = comptime round(an_event ++ "; " ++ a_url);
    for (0..2) |_| {
        try page.run(both);
        try page.run("TestUtils.gc();");
    }
    try testing.expect(waiting.resting() >= 2 * round_size - 200 and waiting.resting() <= 2 * round_size + 200);
    // The events' go with the first dead url of the next collection, although no event died: the kinds have no cap each.
    try page.run(comptime round(a_url));
    try page.run("TestUtils.gc();");
    errdefer std.debug.print("{d} wait\n", .{waiting.resting()});
    // (And the newest of the collection before, which no url could be made in yet.)
    try testing.expect(waiting.resting() >= round_size - 100 and waiting.resting() <= round_size + runtime.DeadObjectStorage.least_age_count + 100);
}

test "what waits of dead events and URLs is one collection's, both kinds taken together" {
    try h.onFreshThread(oneCollectionsDeadWait);
}

test "of the objects that end together, those with a block beside their State say ahead of their end which that writes" {
    inline for (.{ "URL", "MutationObserver" }) |name| {
        const vtable = @field(interfaces, name).vtable;
        try testing.expect(vtable.ends_plainly != null and vtable.ends_ahead != null);
    }
    inline for (.{ "Event", "CustomEvent", "ResizeObserver" }) |name| {
        const vtable = @field(interfaces, name).vtable;
        try testing.expect(vtable.ends_plainly != null and vtable.ends_ahead == null);
    }
    // An object with more to end, and a node, are none of theirs.
    inline for (.{ "Response", "HTMLDivElement", "Window" }) |name| try testing.expect(@field(interfaces, name).vtable.ends_ahead == null);
}
