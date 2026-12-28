//! Lane speedo1 (GitHub #1973): a script that several documents of an agent run is compiled for the first of them.
//!
//! V8 keeps what a text compiled to, for the next script of the same text, URL, place and host-defined options. The option was the
//! address of a record that each document made of its script for the import()s in it, so no two documents ever agreed on it: every
//! frame and every page load parsed and compiled its scripts anew, 5.9 ms of 7.9 for one of a benchmark's pages (Chrome 160: 2.1).
//! What the host defines of a script is now what the record said - its base URL and fetch options - and a document keeps no record.
//!
//! - The same script in a second document, and a third: found compiled. With another nonce or in a document of another base URL:
//!   not, since its import()s ask otherwise.
//! - Each script's import() goes by its own base URL still, whichever document made the text's compiled form.
//! - A module script too, whose import.meta is its own.
//! - A document of another origin finds nothing: it would learn from how long a script of another site takes to compile whether a page
//!   that the user has open, or had, runs it. V8 keeps its table for an isolate, and all tabs of a Browser are in one. (Two sites, and
//!   one origin below two: tests/devtools/speedo1_shared_script_test.zig.)
const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;

const page =
    \\// A frame whose document is what `markup` says, its scripts run before this returns.
    \\globalThis.frame = (markup) => {
    \\  const frame = document.body.appendChild(document.createElement('iframe')), its = frame.contentDocument;
    \\  its.open(); its.write('<!doctype html>' + markup); its.close();
    \\  return frame.contentWindow;
    \\};
    \\'ok'
;

/// How many of the scripts that `source` runs had been compiled before. (`source` itself is a text of its own.)
fn foundBy(fixture: *Fixture, comptime source: []const u8) !i64 {
    const before = try fixture.counter("scripts_compiled_before");
    try fixture.expectOk(source);
    return try fixture.counter("scripts_compiled_before") - before;
}

fn waitFor(fixture: *Fixture, source: []const u8) !void {
    const waiting: give_up.Deadline = .default();
    const realm = fixture.browser.getRealm() orelse return error.NoRealm;
    var asked: usize = 0;
    while (waiting.on(source)) : (asked += 1) {
        // (Another text each time: the same one would be found compiled, and be counted.)
        var text: [256]u8 = undefined;
        const held = try fixture.browser.evaluateScript(try std.fmt.bufPrint(&text, "{s} // {d}", .{ source, asked }));
        defer held.release();
        if (@import("engine").toBoolean(realm, held.borrow())) return;
        _ = try fixture.browser.runEventLoopBlocking(10);
    }
    std.debug.print("timed out waiting for: {s}\n", .{source});
    return error.TimedOut;
}

test "a script of several documents is compiled once, unless its imports ask otherwise" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page);
    try fixture.expectOk("globalThis.text = '<body><script>globalThis.f = (n) => n * 7; globalThis.answer = f(6);<' + '/script>'; 'ok'");
    try testing.expectEqual(@as(i64, 0), try foundBy(&fixture, "frame(text).answer === 42 ? 'ok' : 'one'"));
    try testing.expectEqual(@as(i64, 1), try foundBy(&fixture, "frame(text).answer === 42 ? 'ok' : 'two'"));
    // The first document is gone: what it compiled is not its own.
    try testing.expectEqual(@as(i64, 1), try foundBy(&fixture, "document.querySelector('iframe').remove(); frame(text).answer === 42 ? 'ok' : 'three'"));
    try testing.expectEqual(@as(i64, 0), try foundBy(&fixture, "frame(text.replace('<script>', '<script nonce=abc>')).answer === 42 ? 'ok' : 'a nonce'"));
    try testing.expectEqual(@as(i64, 1), try foundBy(&fixture, "frame(text.replace('<script>', '<script nonce=abc>')).answer === 42 ? 'ok' : 'the nonce again'"));
}

test "what was compiled is let go where memory is short" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page);
    try fixture.expectOk("globalThis.text = '<body><script>globalThis.answer = ((n) => n * 7)(6);<' + '/script>'; 'ok'");
    try testing.expectEqual(@as(i64, 0), try foundBy(&fixture, "frame(text).answer === 42 ? 'ok' : 'one'"));
    try testing.expectEqual(@as(i64, 1), try foundBy(&fixture, "frame(text).answer === 42 ? 'ok' : 'two'"));
    @import("engine").notifyMemoryPressure(fixture.browser.getAgent() orelse return error.NoAgent, .critical);
    try testing.expectEqual(@as(i64, 0), try foundBy(&fixture, "frame(text).answer === 42 ? 'ok' : 'three'"));
}

test "a script's import goes by its own base URL, whichever document compiled the text" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page);
    // The base element's URL says which of an import map's scopes "m" is found in.
    try fixture.expectOk(
        \\const map = '<script type=importmap>{"scopes": {"http://a.test/": {"m": "data:text/javascript,export default \'a\'"}, "http://b.test/": {"m": "data:text/javascript,export default \'b\'"}}}<' + '/script>';
        \\const load = '<body><script>globalThis.load = () => import("m").then((ns) => ns.default, (e) => "failed: " + e.message);<' + '/script>';
        \\globalThis.said = null;
        \\const frames = ['a', 'b', 'a', 'b'].map((host) => frame(`<base href="http://${host}.test/">` + map + load));
        \\Promise.all(frames.map((each) => each.load())).then((all) => { said = all.join(); });
        \\'ok'
    );
    try waitFor(&fixture, "said !== null");
    try fixture.expectOk("said === 'a,b,a,b' ? 'ok' : said");
}

test "a module script of several documents is compiled once, and its import.meta is its document's" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page);
    try fixture.expectOk(
        \\globalThis.module = '<body><script type=module>globalThis.url = import.meta.url; import("./x.js").catch((e) => { globalThis.failed = e.message; });<' + '/script>';
        \\globalThis.one = frame('<base href="http://a.test/one/">' + module);
        \\'ok'
    );
    try waitFor(&fixture, "one.url !== undefined");
    const before = try fixture.counter("scripts_compiled_before");
    try fixture.expectOk("globalThis.two = frame('<base href=\"http://a.test/one/\">' + module); globalThis.other = frame('<base href=\"http://a.test/two/\">' + module); 'ok'");
    try waitFor(&fixture, "two.url !== undefined && other.url !== undefined");
    try testing.expectEqual(@as(i64, 1), try fixture.counter("scripts_compiled_before") - before);
    try fixture.expectOk("const urls = [one, two, other].map((w) => w.url).join(); urls === 'http://a.test/one/,http://a.test/one/,http://a.test/two/' ? 'ok' : urls");
}

test "frames in a sandbox share no compiled script, with each other or with their page" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\globalThis.heard = 0;
        \\addEventListener('message', (event) => { if (event.data === 42) heard++; });
        \\globalThis.add = (sandbox) => {
        \\  const frame = document.createElement('iframe');
        \\  if (sandbox) frame.sandbox = 'allow-scripts';
        \\  frame.srcdoc = '<!doctype html><script src="data:text/javascript,parent.postMessage(((n) => n * 7)(6), `*`)"><' + '/script>';
        \\  document.body.append(frame);
        \\  return 'ok';
        \\};
        \\'ok'
    );
    var before = try fixture.counter("scripts_compiled_before");
    for ([_]struct { add: []const u8, wait: []const u8, found: i64 }{
        .{ .add = "add(false) // 1", .wait = "heard === 1", .found = 0 },
        .{ .add = "add(false) // 2", .wait = "heard === 2", .found = 1 },
        .{ .add = "add(true) // 3", .wait = "heard === 3", .found = 0 },
        .{ .add = "add(true) // 4", .wait = "heard === 4", .found = 0 },
        .{ .add = "add(false) // 5", .wait = "heard === 5", .found = 1 },
    }) |step| {
        try fixture.expectOk(step.add);
        try waitFor(&fixture, step.wait);
        const now = try fixture.counter("scripts_compiled_before");
        try testing.expectEqual(step.found, now - before);
        before = now;
    }
}
