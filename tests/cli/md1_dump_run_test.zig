//! Lane md1 batch 3 (GitHub #465): when the dump happens and what a run of
//! several pages prints - several URLs, each in its own tab; `--json`;
//! `--fail-on-http-error`; `--wait-until`, `--wait-selector` and `--timeout`
//! (the CLI's too); the response's `X-Robots-Tag` in the page record. Local
//! pages only (tests/cli/md1_site.zig).

const std = @import("std");
const testing = std.testing;
const crane = @import("crane");
const cli = crane.browser_cli;
const site_mod = @import("md1_site.zig");
const Site = site_mod.Site;
const Route = site_mod.Route;
const RefusingPort = @import("loopback_listener").RefusingPort;
const dump_run = @import("dump_run.zig");
const give_up = @import("give_up");
const both_ways = dump_run.both_ways;
const runDump = dump_run.runDump;

test "batch 3 flags: several URLs, --json, --fail-on-http-error, --wait-until, --wait-selector and --timeout, each only with a dump" {
    var bad: []const u8 = "";
    const o = try cli.parse(&.{ "--html-dump=markdown", "https://a.test/", "--json", "--fail-on-http-error", "--wait-until=domcontentloaded", "--wait-selector=main p", "--timeout=500", "https://b.test/" }, &bad);
    try testing.expectEqual(@as(usize, 2), o.dumpUrls().len);
    try testing.expectEqualStrings("https://a.test/", o.dumpUrls()[0]);
    try testing.expectEqualStrings("https://b.test/", o.dumpUrls()[1]);
    try testing.expectEqualStrings("https://a.test/", o.url);
    try testing.expect(o.json);
    try testing.expect(o.fail_on_http_error);
    try testing.expectEqual(cli.WaitUntil.domcontentloaded, o.wait_until);
    try testing.expectEqualStrings("main p", o.wait_selector.?);
    try testing.expectEqual(@as(u64, 500), o.timeout_ms);

    // The defaults: one URL, Chrome's --dump-dom wait (load), 30 s.
    const d = try cli.parse(&.{ "--html-dump=html", "https://a.test/" }, &bad);
    try testing.expectEqual(@as(usize, 1), d.dumpUrls().len);
    try testing.expectEqual(cli.WaitUntil.load, d.wait_until);
    try testing.expect(!d.json and !d.fail_on_http_error and d.wait_selector == null);
    try testing.expectEqual(cli.default_timeout_ms, d.timeout_ms);
    // No URL: the first window's about:blank, as before.
    try testing.expectEqual(@as(usize, 0), (try cli.parse(&.{"--dump-dom"}, &bad)).dumpUrls().len);

    // The separate-value spellings.
    const s = try cli.parse(&.{ "--dump-dom", "--wait-until", "load", "--wait-selector", "#x" }, &bad);
    try testing.expectEqual(cli.WaitUntil.load, s.wait_until);
    try testing.expectEqualStrings("#x", s.wait_selector.?);
    // Puppeteer's networkidle0: the engine's network_idle milestone
    // (GitHub #529; refused until then, [ruling md1-10]).
    try testing.expectEqual(cli.WaitUntil.networkidle, (try cli.parse(&.{ "--dump-dom", "--wait-until=networkidle" }, &bad)).wait_until);

    // Each is about a dump: alone it is refused, naming itself.
    for ([_][]const u8{ "--json", "--fail-on-http-error", "--wait-until=load", "--wait-selector=main" }) |flag| {
        try testing.expectError(error.NeedsHtmlDump, cli.parse(&.{ flag, "https://a.test/" }, &bad));
        try testing.expectEqualStrings(flag, bad);
    }
    // Several URLs only with a dump.
    try testing.expectError(error.TooManyArguments, cli.parse(&.{ "https://a.test/", "https://b.test/" }, &bad));
    try testing.expectEqualStrings("https://b.test/", bad);
    try testing.expectError(error.InvalidWaitUntil, cli.parse(&.{ "--dump-dom", "--wait-until=idle" }, &bad));
    try testing.expectEqualStrings("idle", bad);
    // --timeout: only with a dump.
    try testing.expectError(error.NeedsHtmlDump, cli.parse(&.{"--timeout=500"}, &bad));
    try testing.expectEqualStrings("--timeout=500", bad);
    try testing.expectError(error.InvalidTimeout, cli.parse(&.{ "--dump-dom", "--timeout=soon" }, &bad));

    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    try cli.writeOptionsError(&out.writer, "crane", error.NeedsHtmlDump, "--json", "");
    try cli.writeOptionsError(&out.writer, "crane", error.InvalidWaitUntil, "idle", "");
    try testing.expectEqualStrings(
        \\crane: --json: needs --html-dump (or --dump-dom)
        \\crane: idle: expected load, domcontentloaded or networkidle
        \\
    , out.written());
}

const page_a =
    \\<!doctype html><html lang="en"><head><title>Page A</title><link rel="canonical" href="/a"></head>
    \\<body><nav><a href="/home">Home</a></nav><main><h1>Page A</h1><p>Alpha.</p></main>
    \\<script>window.name = 'tab a';</script></body></html>
;
const page_b =
    \\<!doctype html><html lang="en"><head><title>Page B</title></head>
    \\<body><main><h1>Page B</h1><p id="name"></p></main>
    \\<script>document.getElementById('name').textContent = 'name: ' + (window.name || 'none');</script></body></html>
;
const page_gone =
    \\<!doctype html><title>Gone</title><h1>Not here</h1>
;

/// `text`'s lines, each parsed as JSON. OWNED: `freeLines`.
fn jsonLines(text: []const u8) ![]std.json.Parsed(std.json.Value) {
    var list: std.ArrayList(std.json.Parsed(std.json.Value)) = .empty;
    errdefer {
        for (list.items) |p| p.deinit();
        list.deinit(testing.allocator);
    }
    var lines = std.mem.splitScalar(u8, std.mem.trimEnd(u8, text, "\n"), '\n');
    while (lines.next()) |line| try list.append(testing.allocator, try std.json.parseFromSlice(std.json.Value, testing.allocator, line, .{}));
    return list.toOwnedSlice(testing.allocator);
}

fn freeLines(lines: []std.json.Parsed(std.json.Value)) void {
    for (lines) |p| p.deinit();
    testing.allocator.free(lines);
}

fn field(value: std.json.Value, name: []const u8) std.json.Value {
    return value.object.get(name) orelse .null;
}

test "runDump --json: several URLs, each in its own tab, one object per URL in order - a failure does not stop the others" {
    const site = try Site.start(testing.allocator, &.{
        .{ .path = "/a", .body = page_a },
        .{ .path = "/b", .body = page_b },
        .{ .path = "/gone", .status = 404, .body = page_gone },
    });
    defer site.stop();
    const a = try site.url(testing.allocator, "/a");
    defer testing.allocator.free(a);
    const b = try site.url(testing.allocator, "/b");
    defer testing.allocator.free(b);
    const gone = try site.url(testing.allocator, "/gone");
    defer testing.allocator.free(gone);
    const refusing = try RefusingPort.hold();
    defer refusing.release();
    const refused = try std.fmt.allocPrint(testing.allocator, "http://127.0.0.1:{d}/", .{refusing.port()});
    defer testing.allocator.free(refused);
    const home = try site.url(testing.allocator, "/home");
    defer testing.allocator.free(home);

    for (both_ways) |processes| {
        var run = try runDump(processes, &.{ "--html-dump=markdown,links", "--json", a, b, gone, refused, "http://[bad/" });
        defer run.deinit();
        // Two of the five failed: the run says so in its status.
        try testing.expectEqual(@as(u8, 1), run.code);
        const lines = try jsonLines(run.out.written());
        defer freeLines(lines);
        try testing.expectEqual(@as(usize, 5), lines.len);

        const first = lines[0].value;
        try testing.expectEqualStrings(a, field(first, "url").string);
        try testing.expectEqualStrings(a, field(first, "requested_url").string);
        try testing.expectEqual(@as(i64, 200), field(first, "status").integer);
        try testing.expect(field(first, "error") == .null);
        try testing.expect(!field(first, "timed_out").bool);
        // Raw mode keeps the page's navigation (fit mode drops it).
        const page_a_markdown = try std.fmt.allocPrint(testing.allocator, "[Home]({s})\n\n# Page A\n\nAlpha.\n", .{home});
        defer testing.allocator.free(page_a_markdown);
        try testing.expectEqualStrings(page_a_markdown, field(first, "markdown").string);
        // The page signals at the top, the links as an array of records.
        try testing.expectEqualStrings(a, field(first, "canonical").string);
        try testing.expectEqualStrings("en", field(first, "lang").string);
        const links = field(first, "links").array.items;
        try testing.expectEqual(@as(usize, 2), links.len);
        try testing.expectEqualStrings(a, field(links[0], "url").string);
        try testing.expectEqualStrings("link", field(links[0], "tag").string);
        try testing.expectEqualStrings(home, field(links[1], "url").string);
        try testing.expectEqualStrings("nav", field(links[1], "region").string);
        try testing.expect(links[1].object.get("kind") == null);

        // Its own tab: page A's window.name is not page B's.
        try testing.expectEqualStrings(b, field(lines[1].value, "url").string);
        try testing.expectEqualStrings("# Page B\n\nname: none\n", field(lines[1].value, "markdown").string);

        // An HTTP error is a page, not a failure.
        try testing.expectEqual(@as(i64, 404), field(lines[2].value, "status").integer);
        try testing.expect(field(lines[2].value, "error") == .null);
        try testing.expectEqualStrings("# Not here\n", field(lines[2].value, "markdown").string);

        // A network error and a string that is no URL: named, with no dump.
        try testing.expectEqualStrings(refused, field(lines[3].value, "requested_url").string);
        try testing.expectEqualStrings("net::ERR_CONNECTION_REFUSED", field(lines[3].value, "error").string);
        try testing.expectEqual(@as(i64, 0), field(lines[3].value, "status").integer);
        try testing.expect(lines[3].value.object.get("markdown") == null);
        try testing.expectEqualStrings("http://[bad/", field(lines[4].value, "requested_url").string);
        try testing.expectEqualStrings("net::ERR_INVALID_URL", field(lines[4].value, "error").string);
    }

    // Each page was fetched once in each run.
    for ([_][]const u8{ "/a", "/b", "/gone" }) |path| try testing.expectEqual(@as(u32, both_ways.len), site.count(path));
}

test "runDump: each of several pages is laid out in a window of --viewport's size (GitHub #1539)" {
    const page = "data:text/html,<body><script>document.body.textContent = 'it is ' + [innerWidth, innerHeight, outerWidth, outerHeight].join('x')</script>";
    for (both_ways) |processes| {
        errdefer std.debug.print("{t}\n", .{processes});
        var run = try runDump(processes, &.{ "--viewport=800x600", "--html-dump=markdown", page, page ++ "2", page ++ "3" });
        defer run.deinit();
        try testing.expectEqual(0, run.code);
        try testing.expectEqual(3, std.mem.count(u8, run.out.written(), "it is 800x600x800x600"));
    }
}

test "runDump: without --json each URL's dumps print under a line naming the format and the URL; --fail-on-http-error fails a 404 and still prints it" {
    const site = try Site.start(testing.allocator, &.{
        .{ .path = "/a", .body = page_a },
        .{ .path = "/gone", .status = 404, .body = page_gone },
    });
    defer site.stop();
    const a = try site.url(testing.allocator, "/a");
    defer testing.allocator.free(a);
    const gone = try site.url(testing.allocator, "/gone");
    defer testing.allocator.free(gone);

    for (both_ways) |processes| {
        var run = try runDump(processes, &.{ "--html-dump=markdown", a, gone });
        defer run.deinit();
        try testing.expectEqual(@as(u8, 0), run.code);
        const want = try std.fmt.allocPrint(testing.allocator, "<!-- crane html-dump: markdown {s} -->\n[Home]({s}/home)\n\n# Page A\n\nAlpha.\n<!-- crane html-dump: markdown {s} -->\n# Not here\n", .{ a, a[0 .. a.len - "/a".len], gone });
        defer testing.allocator.free(want);
        try testing.expectEqualStrings(want, run.out.written());
        try testing.expectEqualStrings("", run.err.written());
    }
    for (both_ways) |processes| {
        var run = try runDump(processes, &.{ "--html-dump=markdown", "--fail-on-http-error", gone });
        defer run.deinit();
        try testing.expectEqual(@as(u8, 1), run.code);
        try testing.expectEqualStrings("# Not here\n", run.out.written());
        const want = try std.fmt.allocPrint(testing.allocator, "crane: {s}: HTTP status 404\n", .{gone});
        defer testing.allocator.free(want);
        try testing.expectEqualStrings(want, run.err.written());
    }
}

test "runDump: a page that cannot be loaded, and a string that is no URL, are named and not printed; the one beside them is" {
    const site = try Site.start(testing.allocator, &.{.{ .path = "/a", .body = page_a }});
    defer site.stop();
    const a = try site.url(testing.allocator, "/a");
    defer testing.allocator.free(a);
    const refusing = try RefusingPort.hold();
    defer refusing.release();
    const refused = try std.fmt.allocPrint(testing.allocator, "http://127.0.0.1:{d}/", .{refusing.port()});
    defer testing.allocator.free(refused);
    const failures = try std.fmt.allocPrint(testing.allocator, "crane: {s}: net::ERR_CONNECTION_REFUSED\ncrane: http://[bad/: net::ERR_INVALID_URL\n", .{refused});
    defer testing.allocator.free(failures);
    for (both_ways) |processes| {
        var run = try runDump(processes, &.{ "--dump-dom", refused, a, "http://[bad/" });
        defer run.deinit();
        try testing.expectEqual(@as(u8, 1), run.code);
        try testing.expect(std.mem.indexOf(u8, run.out.written(), "<h1>Page A</h1><p>Alpha.</p>") != null);
        try testing.expectEqual(@as(usize, 1), std.mem.count(u8, run.out.written(), "<!-- crane html-dump:"));
        try testing.expectEqualStrings(failures, run.err.written());
    }
}

test "runDump: a page that goes for a document which never comes is dumped as it stands: the server had none (204), or its script stopped the load" {
    const site = try Site.start(testing.allocator, &.{
        .{ .path = "/nothing", .status = 204 },
        .{ .path = "/slow", .hang = true },
        .{ .path = "/asked", .count_of = "/slow" },
        .{ .path = "/one", .body = "<!doctype html><h1>One</h1><script>onload = () => { location = '/nothing'; };</script>" },
        // (It stops the load once the server has been asked.)
        .{ .path = "/two", .body = "<!doctype html><h1>Two</h1><script>const before = new XMLHttpRequest();" ++
            "onload = async () => { before.open('GET', '/asked', false); before.send(); location = '/slow'; while (await (await fetch('/asked')).text() === before.responseText) {} stop(); };</script>" },
    });
    defer site.stop();
    const one = try site.url(testing.allocator, "/one");
    defer testing.allocator.free(one);
    const two = try site.url(testing.allocator, "/two");
    defer testing.allocator.free(two);
    for (both_ways) |processes| for ([_][]const u8{ "--html-dump=markdown", "--dump-dom" }) |format| {
        // (The status is asked for in one of the two alone.)
        var run = try runDump(processes, if (std.mem.eql(u8, format, "--dump-dom")) &.{ format, "--timeout=60000", one, two } else &.{ format, "--timeout=60000", "--fail-on-http-error", one, two });
        defer run.deinit();
        try testing.expectEqualStrings("", run.err.written());
        try testing.expectEqual(@as(u8, 0), run.code);
        for ([_][]const u8{ "One", "Two" }) |title| try testing.expect(std.mem.indexOf(u8, run.out.written(), title) != null);
        try testing.expect(site.count("/nothing") != 0 and site.count("/slow") != 0);
    };
}

const page_dcl =
    \\<!doctype html><html><body><main><h1>Waiting</h1><p id="state">parsing</p></main>
    \\<img src="/slow" alt="pic">
    \\<script>document.addEventListener('DOMContentLoaded', () => { document.getElementById('state').textContent = 'interactive'; });</script>
    \\</body></html>
;

test "runDump --wait-until=domcontentloaded dumps at DOMContentLoaded; at load, a subresource that never answers runs into --timeout and what is there is dumped" {
    const site = try Site.start(testing.allocator, &.{
        .{ .path = "/dcl", .body = page_dcl },
        .{ .path = "/slow", .hang = true },
    });
    defer site.stop();
    const page = try site.url(testing.allocator, "/dcl");
    defer testing.allocator.free(page);
    for (both_ways) |processes| {
        var run = try runDump(processes, &.{ "--html-dump=markdown", "--json", "--wait-until=domcontentloaded", "--html-markdown-images=none", page });
        defer run.deinit();
        try testing.expectEqual(@as(u8, 0), run.code);
        const lines = try jsonLines(run.out.written());
        defer freeLines(lines);
        try testing.expect(!field(lines[0].value, "timed_out").bool);
        try testing.expectEqualStrings("# Waiting\n\ninteractive\n", field(lines[0].value, "markdown").string);
        try testing.expectEqualStrings("", run.err.written());
    }
    for (both_ways) |processes| try expectGivesUp(processes, page, &.{"--html-markdown-images=none"}, "# Waiting\n\ninteractive\n");
}

/// A dump of `page`, which never gets ready, gives up at `--timeout`: that is no failure, stderr
/// names the limit, and what is printed is what was there. How far a page gets within a
/// limit is the machine's affair and nothing here depends on it: the limits begin at 1 ms,
/// and each is eight times as long as the last, until what was there is all that the page
/// ever has.
fn expectGivesUp(processes: dump_run.Processes, page: []const u8, flags: []const []const u8, whole: []const u8) !void {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const waiting: give_up.Deadline = .start(180_000);
    var limit_ms: u64 = 1;
    var there: []const u8 = "";
    while (waiting.on("a dump of all that the page has")) : (limit_ms *= 8) {
        const limit = try std.fmt.allocPrint(arena, "--timeout={d}", .{limit_ms});
        var run = try runDump(processes, try std.mem.concat(arena, []const u8, &.{ &.{ "--html-dump=markdown", "--json", limit }, flags, &.{page} }));
        defer run.deinit();
        try testing.expectEqualStrings(try std.fmt.allocPrint(arena, "crane: {s}: not ready after {d} ms; dumping what is there\n", .{ page, limit_ms }), run.err.written());
        try testing.expectEqual(@as(u8, 0), run.code);
        const lines = try jsonLines(run.out.written());
        defer freeLines(lines);
        try testing.expectEqual(@as(usize, 1), lines.len);
        try testing.expect(field(lines[0].value, "timed_out").bool);
        there = try arena.dupe(u8, field(lines[0].value, "markdown").string);
        if (std.mem.eql(u8, whole, there)) return;
    }
    return testing.expectEqualStrings(whole, there);
}

/// Its last paragraph waits for the page's load event, an answer to `word`, and a timer, in this order.
const page_late =
    \\<!doctype html><html><body><main><h1>Late</h1></main>
    \\<script>addEventListener('load', () => fetch('word').then(() => setTimeout(() => { const p = document.createElement('p'); p.id = 'late'; p.textContent = 'arrived'; document.querySelector('main').append(p); }, 300)));</script>
    \\</body></html>
;

test "runDump --wait-selector waits past load until an element matches; one that never matches runs into --timeout" {
    const site = try Site.start(testing.allocator, &.{
        .{ .path = "/late/page", .body = page_late },
        .{ .path = "/late/word" },
        // The same page where the word never comes: at load, and however long after it, the paragraph is not there.
        .{ .path = "/held/page", .body = page_late },
        .{ .path = "/held/word", .hang = true },
    });
    defer site.stop();
    const page = try site.url(testing.allocator, "/late/page");
    defer testing.allocator.free(page);
    const held = try site.url(testing.allocator, "/held/page");
    defer testing.allocator.free(held);
    for (both_ways) |processes| {
        var run = try runDump(processes, &.{ "--html-dump=markdown", held });
        defer run.deinit();
        try testing.expectEqualStrings("# Late\n", run.out.written());
    }
    for (both_ways) |processes| {
        var run = try runDump(processes, &.{ "--html-dump=markdown", "--wait-selector=main > #late", page });
        defer run.deinit();
        try testing.expectEqual(@as(u8, 0), run.code);
        try testing.expectEqualStrings("# Late\n\narrived\n", run.out.written());
        try testing.expectEqualStrings("", run.err.written());
    }
    for (both_ways) |processes| try expectGivesUp(processes, page, &.{"--wait-selector=#never"}, "# Late\n\narrived\n");
    for (both_ways) |processes| {
        var run = try runDump(processes, &.{ "--html-dump=markdown", "--wait-selector=main >", page });
        defer run.deinit();
        try testing.expectEqual(@as(u8, 1), run.code);
        try testing.expectEqualStrings("crane: --wait-selector=main >: not a valid CSS selector\n", run.err.written());
    }
}

const page_robots =
    \\<!doctype html><html lang="en"><head><title>Robots</title><meta name="robots" content="noarchive"></head><body><p>Hi</p></body></html>
;

test "the page record carries the response's X-Robots-Tag, its values combined as Fetch gets a header" {
    const site = try Site.start(testing.allocator, &.{
        .{ .path = "/robots", .body = page_robots, .headers = &.{ .{ "X-Robots-Tag", "noindex, nofollow" }, .{ "X-Robots-Tag", "googlebot: noarchive" } } },
        .{ .path = "/plain", .body = page_robots },
    });
    defer site.stop();
    const robots = try site.url(testing.allocator, "/robots");
    defer testing.allocator.free(robots);
    const plain = try site.url(testing.allocator, "/plain");
    defer testing.allocator.free(plain);

    for (both_ways) |processes| {
        var run = try runDump(processes, &.{ "--html-dump=links", "--json", robots, plain });
        defer run.deinit();
        try testing.expectEqual(@as(u8, 0), run.code);
        const lines = try jsonLines(run.out.written());
        defer freeLines(lines);
        const with = lines[0].value;
        try testing.expectEqualStrings("noindex, nofollow, googlebot: noarchive", field(with, "x_robots_tag").string);
        try testing.expectEqualStrings("noarchive", field(with, "robots").array.items[0].string);
        // A response without the header: none.
        try testing.expect(lines[1].value.object.get("x_robots_tag") == null);

        // The links dump's own page record says the same.
        var plain_run = try runDump(processes, &.{ "--html-dump=links", robots });
        defer plain_run.deinit();
        const record = std.mem.sliceTo(plain_run.out.written(), '\n');
        try testing.expect(std.mem.indexOf(u8, record, "\"x_robots_tag\":\"noindex, nofollow, googlebot: noarchive\"") != null);
    }
}
