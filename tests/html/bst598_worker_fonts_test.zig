//! A worker makes, loads and keeps fonts as a page does (GitHub #977): `new FontFace()` threw
//! an InvalidStateError in every kind of a worker, for a face took the base of its addresses and its
//! fetch from the document of its realm's Window, which a worker has not. A worker's base is
//! its own script's URL (CSS Font Loading 3, 2: the relevant settings object's API base URL).
//!
//! One script says what it sees in a page, a dedicated, a shared and a service worker. Chrome 160
//! and Firefox 162 say the same text in all four.
const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const give_up = @import("give_up");
const platform = @import("platform");
const hc1 = @import("hc1_http_server.zig");
const Browser = browser_mod.Browser;

const script =
    \\const report = [];
    \\const say = (face, load) => load().then((got) => report.push(face.family + ' ' + face.status + (got === face ? '' : ' another')), (e) => report.push(face.family + ' ' + face.status + ' ' + e.name));
    \\async function run() {
    \\  const beside = new FontFace('beside', 'url(font.ttf)', { weight: 'bold', unicodeRange: 'U+41' });
    \\  report.push([beside.status, beside.weight, beside.unicodeRange, beside.style].join());
    \\  await say(beside, () => { const asked = beside.load(); report.push(beside.status); return asked; });
    \\  const second = new FontFace('second', 'local(nothing), url(missing.ttf) format("truetype"), url("font.ttf")');
    \\  await say(second, () => second.load());
    \\  const missing = new FontFace('missing', 'url(missing.ttf)');
    \\  await say(missing, () => missing.load());
    \\  const twice = new FontFace('twice', 'url(font.ttf)');
    \\  twice.load();
    \\  await say(twice, () => twice.load());
    \\  const bytes = await (await fetch('font.ttf')).arrayBuffer();
    \\  const buffer = new FontFace('buffer', bytes);
    \\  await say(buffer, () => buffer.loaded);
    \\  const view = new FontFace('view', new Uint8Array(bytes));
    \\  await say(view, () => view.load());
    \\  const wrong = new FontFace('wrong', new Uint8Array(20));
    \\  await say(wrong, () => wrong.loaded);
    \\  const syntax = new FontFace('syntax', 'nonsense(');
    \\  await say(syntax, () => syntax.loaded);
    \\  try { beside.weight = 'nonsense'; } catch (e) { report.push(e.name + ' ' + beside.weight); }
    \\
    \\  const set = globalThis.document ? document.fonts : self.fonts, late = new FontFace('late', 'url(font.ttf)');
    \\  const over = new Promise((done) => { set.onloadingdone = (e) => done(e.type + ' ' + e.fontfaces.map((face) => face.family)); });
    \\  set.add(beside); set.add(late); set.add(late);
    \\  report.push([set.size, set.has(late), set.has(second), set.status, set.check('12px late'), set.check('12px beside')].join());
    \\  const matched = await set.load('12px late');
    \\  report.push([matched.length, matched[0] === late, late.status, await over, await set.ready === set, set.check('12px late')].join());
    \\  report.push([set.delete(late), set.delete(late), set.size].join());
    \\  set.clear(); report.push(String(set.size));
    \\  return report.join(' | ');
    \\}
    \\if (!globalThis.document) {
    \\  const answer = (to) => run().then((text) => to.postMessage(text), (e) => to.postMessage('threw ' + e + ' after ' + report.join(' | ')));
    \\  if (self.constructor.name === 'DedicatedWorkerGlobalScope') answer(self);
    \\  else if (self.constructor.name === 'SharedWorkerGlobalScope') onconnect = (e) => answer(e.ports[0]);
    \\  else onmessage = (e) => e.waitUntil(answer(e.source));
    \\}
;

const page =
    \\<!doctype html><base href="/dir/"><script src="fonts.js"></script><script>
    \\globalThis.said = {};
    \\run().then((text) => said.page = text, (e) => said.page = 'threw ' + e + ' after ' + report.join(' | '));
    \\const dedicated = new Worker('fonts.js'); dedicated.onmessage = (e) => said.dedicated = e.data; dedicated.onerror = (e) => said.dedicated = 'error ' + e.message;
    \\const shared = new SharedWorker('fonts.js'); shared.port.onmessage = (e) => said.shared = e.data; shared.onerror = (e) => said.shared = 'error ' + e.message;
    \\navigator.serviceWorker.onmessage = (e) => said.service = e.data;
    \\navigator.serviceWorker.register('/dir/fonts.js').then((r) => (r.installing || r.waiting || r.active).postMessage('run'), (e) => said.service = 'no ' + e);
    \\</script>
;

/// What a worker of a blob is told: a relative address has no base there. And a font set with nothing on its way is ready,
/// as a page's is: nothing in Font Loading 3 ends the first [[ReadyPromise]] of a set that no document has, so Chrome 160 and
/// Firefox 162 leave these two waiting for ever, where 3.4 says that a callback of `ready` "will always get called, even when no
/// font loads occur because the fonts in question are already loaded" (docs/deviations.md).
const inline_page =
    \\<!doctype html><script>
    \\globalThis.said = {};
    \\const inline = (name, source) => { const worker = new Worker(URL.createObjectURL(new Blob([source]))); worker.onmessage = (e) => said[name] = e.data; worker.onerror = (e) => said[name] = 'error ' + e.message; };
    \\const settled = "Promise.race([self.fonts.ready, new Promise((late) => setTimeout(late, 50, 'pending'))]).then((got) => got === self.fonts ? 'ready' : got)";
    \\inline('blob', "const face = new FontFace('none', 'url(font.ttf)'), first = face.status; face.load().then(() => 'loaded', (e) => e.name).then((text) => postMessage(first + ' ' + text + ' ' + face.status));");
    \\inline('empty', settled + ".then(postMessage)");
    \\inline('loaded', "const face = new FontFace('here', 'url(" + location.origin + "/dir/font.ttf)'); face.load().then(() => { self.fonts.add(face); return " + settled + "; }).then(postMessage, (e) => postMessage(e.name));");
    \\</script>
;

/// Three workers whose font is still on its way: one the page ends, one that closes itself, one that is there when the Browser goes. Each has a font
/// of its own: for one address the HTTP cache has the others wait for the first one's answer, 20 s at most (http_cache.zig in_flight_wait_ms).
const ending_page =
    \\<!doctype html><base href="/dir/"><script>
    \\globalThis.said = [];
    \\const source = (which, then) => "const face = new FontFace('held', 'url(" + location.origin + "/dir/held-" + which + ".ttf)'); self.fonts.add(face); face.load().then(() => postMessage('loaded'), (e) => postMessage(e.name)); postMessage('asked');" + then;
    \\const make = (which, then) => { const worker = new Worker(URL.createObjectURL(new Blob([source(which, then)]))); worker.onmessage = (e) => said.push(e.data); worker.onerror = (e) => said.push('error ' + e.message); return worker; };
    \\globalThis.ended = make('ended', ''); make('closed', ' setTimeout(close, 0);'); globalThis.left = make('left', '');
    \\</script>
;

const expected = "unloaded,bold,U+41,normal | loading | beside loaded | second loaded | missing error NetworkError | twice loaded | buffer loaded | view loaded | wrong error SyntaxError | syntax error SyntaxError | SyntaxError bold | 2,true,false,loaded,false,true | 1,true,loaded,loadingdone late,true,true | true,false,1 | 0";

/// A Browser whose requests all go to `server`, at the page `path` of http://localhost - a secure context, as a service worker needs.
fn open(server: *const hc1.Server, comptime path: []const u8) !*Browser {
    var buffer: [64]u8 = undefined;
    const proxy = try server.proxyUrl(&buffer);
    const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "", .proxy = .{ .manual = .{ .http = proxy, .no_proxy = "" } } });
    errdefer browser.deinit();
    try browser.navigate("http://localhost" ++ path, .window);
    return browser;
}

/// `source` as the page answers it once it is `want`, or after a limit nothing should reach.
fn wait(browser: *Browser, source: []const u8, want: []const u8) !void {
    const waiting = give_up.Deadline.default();
    while (true) {
        const got = if (browser.current_context) |context| try context.evaluateScriptToString(source, testing.allocator) else try testing.allocator.dupe(u8, "no page");
        defer testing.allocator.free(got);
        if (std.mem.eql(u8, got, want)) return;
        if (waiting.expired()) return testing.expectEqualStrings(want, got);
        _ = try browser.runEventLoopBlocking(20);
    }
}

fn font() ![]u8 {
    if (platform.capabilities.font_decoding == .unsupported) return error.SkipZigTest;
    return std.Io.Dir.cwd().readFileAlloc(testing.io, "tests/wpt/fonts/Ahem.ttf", testing.allocator, .limited(1 << 20));
}

test "bst598 worker fonts: a FontFace and a FontFaceSet do in each kind of a worker what they do in a page" {
    const bytes = try font();
    defer testing.allocator.free(bytes);
    const routes = [_]hc1.Route{
        .{ .path = "/page.html", .body = page, .content_type = "text/html" },
        .{ .path = "/dir/fonts.js", .body = script, .content_type = "text/javascript" },
        .{ .path = "/dir/font.ttf", .body = bytes, .content_type = "font/ttf" },
    };
    const server = try hc1.Server.start(testing.allocator, &routes);
    defer server.stop();
    const browser = try open(server, "/page.html");
    defer browser.deinit();
    try wait(browser, "typeof said === 'undefined' ? '' : String(Object.keys(said).length)", "4");
    var wrong: usize = 0;
    for ([_][]const u8{ "page", "dedicated", "shared", "service" }) |name| {
        var source: [32]u8 = undefined;
        const got = try browser.current_context.?.evaluateScriptToString(try std.fmt.bufPrint(&source, "said.{s}", .{name}), testing.allocator);
        defer testing.allocator.free(got);
        if (std.mem.eql(u8, got, expected)) continue;
        std.debug.print("{s}: {s}\n", .{ name, got });
        wrong += 1;
    }
    try testing.expectEqual(@as(usize, 0), wrong);
}

test "bst598 worker fonts: a blob's worker has no base for a relative address, and a font set with nothing on its way is ready" {
    const bytes = try font();
    defer testing.allocator.free(bytes);
    const routes = [_]hc1.Route{
        .{ .path = "/inline.html", .body = inline_page, .content_type = "text/html" },
        .{ .path = "/dir/font.ttf", .body = bytes, .content_type = "font/ttf" },
    };
    const server = try hc1.Server.start(testing.allocator, &routes);
    defer server.stop();
    const browser = try open(server, "/inline.html");
    defer browser.deinit();
    try wait(browser, "typeof said === 'undefined' ? '' : [said.blob, said.empty, said.loaded].join()", "unloaded NetworkError error,ready,ready");
}

test "bst598 worker fonts: a worker ends while its font is on its way, by the page, by itself and with the Browser" {
    const bytes = try font();
    defer testing.allocator.free(bytes);
    const routes = [_]hc1.Route{
        .{ .path = "/ending.html", .body = ending_page, .content_type = "text/html" },
        .{ .path = "/dir/held-ended.ttf", .body = bytes, .content_type = "font/ttf", .hold = true, .cache_control = "no-store" },
        .{ .path = "/dir/held-closed.ttf", .body = bytes, .content_type = "font/ttf", .hold = true, .cache_control = "no-store" },
        .{ .path = "/dir/held-left.ttf", .body = bytes, .content_type = "font/ttf", .hold = true, .cache_control = "no-store" },
    };
    const server = try hc1.Server.start(testing.allocator, &routes);
    defer server.stop();
    const browser = try open(server, "/ending.html");
    defer browser.deinit();
    try wait(browser, "typeof said === 'undefined' ? '' : said.join()", "asked,asked,asked");
    // The one that closes itself may end before its fetch has begun; the other two ask.
    const waiting = give_up.Deadline.default();
    while ((server.count("/dir/held-ended.ttf") == 0 or server.count("/dir/held-left.ttf") == 0) and !waiting.expired()) _ = try browser.runEventLoopBlocking(10);
    try testing.expectEqual(1, server.count("/dir/held-ended.ttf"));
    try testing.expectEqual(1, server.count("/dir/held-left.ttf"));
    try browser.current_context.?.runScript("ended.terminate();");
    for (0..10) |_| _ = try browser.runEventLoopBlocking(10);
    // Nobody is told of a font that came to no end.
    try wait(browser, "said.join()", "asked,asked,asked");
}
