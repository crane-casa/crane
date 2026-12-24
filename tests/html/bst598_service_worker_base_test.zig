//! The addresses that a page gives navigator.serviceWorker - a script's, a scope's, a client's, a cookie subscription's - are resolved
//! against its settings object's API base URL (Service Workers, register() and getRegistration()), which is its document's base URL (HTML,
//! "API base URL"): a `<base>` counts, and an `srcdoc` document has its creator's. Each was resolved against the document's own URL
//! (GitHub #1022). Chrome 160 and Firefox 162 give what stands here, but that Chrome lets no `about:blank` frame register.
const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const give_up = @import("give_up");
const hc1 = @import("hc1_http_server.zig");
const Browser = browser_mod.Browser;

const probe =
    \\const said = [], path = (address) => address.replace('http://localhost', '');
    \\const reg = (script, scope) => navigator.serviceWorker.register(script, scope && { scope }).then((r) => { said.push(path(r.scope) + ' ' + path((r.installing || r.waiting || r.active).scriptURL)); return r; }, (e) => { said.push(script + ' ' + e.name); });
    \\const get = (address) => navigator.serviceWorker.getRegistration(...(address === undefined ? [] : [address])).then((r) => said.push(r ? path(r.scope) : 'none'), (e) => said.push(e.name));
;

const page =
    \\<!doctype html><base href="/dir/"><script src="/probe.js"></script><script>
    \\(async () => {
    \\  await get('a'); const own = await reg('sw.js'); await reg('sw.js', 'x/'); await reg('/sw.js', '/');
    \\  await get('x/y'); await get(); await get('../none'); await get('http://[bad');
    \\  await own.cookies.subscribe([{ name: 'a', url: 'q' }]).then(() => own.cookies.getSubscriptions()).then((all) => said.push(path(all[0].url)), (e) => said.push(e.name));
    \\  // The base is what it is when the call is made.
    \\  document.querySelector('base').href = '/other/'; await reg('sw.js'); document.querySelector('base').remove(); await get('dir/a');
    \\  const answer = new Promise((done) => { onmessage = (event) => done(event.data); });
    \\  const frame = document.createElement('iframe'); frame.srcdoc = '<script src="/probe.js"><\/script><base href="/dir/"><script>(async () => { await reg("sw.js", "in/"); await get("in/a"); parent.postMessage(said.join(), "*"); })()<\/script>'; document.body.append(frame);
    \\  said.push('frame ' + await answer);
    \\  // A document of no address of its own has its creator's origin: one that nothing was loaded into, and one that script wrote.
    \\  for (const kind of ['blank', 'written']) {
    \\    const inner = document.body.appendChild(document.createElement('iframe')).contentWindow;
    \\    if (kind === 'written') { inner.document.open(); inner.document.write('<p>written'); inner.document.close(); }
    \\    said.push(kind + ' ' + await inner.navigator.serviceWorker.register('/dir/sw.js', { scope: '/dir/' + kind + '/' }).then((r) => path(r.scope), (e) => e.name));
    \\  }
    \\  const alone = document.createElement('iframe'); alone.sandbox = 'allow-scripts'; const heard = new Promise((done) => { onmessage = (event) => done(event.data); });
    \\  alone.srcdoc = '<script>(async () => { try { parent.postMessage(await navigator.serviceWorker.register("http://localhost/dir/sw.js").then(() => "registered", (e) => e.name), "*"); } catch (e) { parent.postMessage(e.name, "*"); } })()<\/script>'; document.body.append(alone);
    \\  said.push('alone ' + (await heard !== 'registered'));
    \\  globalThis.told = said.join(' | ');
    \\})().catch((e) => { globalThis.told = 'threw ' + e; });
    \\</script>
;

const routes = [_]hc1.Route{
    .{ .path = "/page.html", .body = page, .content_type = "text/html" },
    .{ .path = "/probe.js", .body = probe, .content_type = "text/javascript" },
    .{ .path = "/sw.js", .body = "// the root's", .content_type = "text/javascript" },
    .{ .path = "/dir/sw.js", .body = "// the directory's", .content_type = "text/javascript" },
    .{ .path = "/other/sw.js", .body = "// another's", .content_type = "text/javascript" },
};

test "bst598 service worker base: an address that a page gives a service worker's API has the document's base URL" {
    const server = try hc1.Server.start(testing.allocator, &routes);
    defer server.stop();
    var buffer: [64]u8 = undefined;
    const proxy = try server.proxyUrl(&buffer);
    const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "", .proxy = .{ .manual = .{ .http = proxy, .no_proxy = "" } } });
    defer browser.deinit();
    try browser.navigate("http://localhost/page.html", .window);
    const waiting = give_up.Deadline.default();
    while (true) {
        const told = if (browser.current_context) |context| try context.evaluateScriptToString("globalThis.told || ''", testing.allocator) else try testing.allocator.dupe(u8, "");
        defer testing.allocator.free(told);
        if (told.len != 0 or waiting.expired())
            return testing.expectEqualStrings("none | /dir/ /dir/sw.js | /dir/x/ /dir/sw.js | / /sw.js | /dir/x/ | /dir/ | / | TypeError | /dir/q | /other/ /other/sw.js | /dir/ | frame /dir/in/ /dir/sw.js,/dir/in/ | blank /dir/blank/ | written /dir/written/ | alone true", told);
        _ = try browser.runEventLoopBlocking(20);
    }
}
