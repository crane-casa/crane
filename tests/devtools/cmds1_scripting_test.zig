//! Emulation.setScriptExecutionDisabled (GitHub #1001): Playwright's
//! `newContext({ javaScriptEnabled: false })` and Puppeteer's
//! `page.setJavaScriptEnabled(false)`, which both send `{"value":true}` on the page's
//! session (packages/playwright-core/src/server/chromium/crPage.ts,
//! packages/puppeteer-core/src/cdp/EmulationManager.ts), to see a page as a visitor
//! without scripts does. The client's own evaluations go on.
//!
//! What the pages say is what Chrome for Testing 160.0.8195.19 said when it was asked the
//! same (wpt-results/lanes/cmds1/evidence/scripting/).

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const disable = "Emulation.setScriptExecutionDisabled";

/// A page that counts how often each kind of its callbacks runs (`n`): what a click, a
/// timer, a frame, a message, a mutation and the rest call. `poke()` gives cause for each
/// that needs one, and `went(before, kinds)` says which ran since `before`, once `kinds`
/// have. The idle callback has a timeout: with timers of 5 ms a page is never idle in a
/// thread-checked build on a machine at work (GitHub #1365).
const live =
    \\<!doctype html><title>live</title><body><button id=b onclick="n.attribute++">b</button><div id=box style="width: 10px; height: 10px">x</div><noscript><p id=n>no</p></noscript><iframe src=/frame></iframe>
    \\<style>@media (scripting: none) { #box { color: rgb(1, 1, 1) } } @media (scripting: enabled) { #box { color: rgb(2, 2, 2) } }</style>
    \\<script>
    \\  n = { attribute: 0, channel: 0, custom: 0, frame: 0, idle: 0, inner: 0, interval: 0, listener: 0, message: 0, microtask: 0, mutation: 0, port: 0, resize: 0, text: 0, worker: 0 };
    \\  b.addEventListener('click', () => { n.listener++ });
    \\  setInterval(() => { n.interval++; n.inner = frames[0].ticks || 0 }, 5);
    \\  setInterval('n.text++', 5);
    \\  (function next() { n.frame++; requestAnimationFrame(next) })();
    \\  (function next() { n.idle++; requestIdleCallback(next, { timeout: 50 }) })();
    \\  new MutationObserver(() => { n.mutation++ }).observe(box, { attributes: true });
    \\  new ResizeObserver(() => { n.resize++ }).observe(box);
    \\  addEventListener('message', () => { n.message++ });
    \\  (channel = new BroadcastChannel('live')).onmessage = () => { n.channel++ };
    \\  (worker = new Worker(URL.createObjectURL(new Blob(['setInterval(() => postMessage(0), 5)'])))).onmessage = () => { n.worker++ };
    \\  customElements.define('x-y', class extends HTMLElement { connectedCallback() { n.custom++ } });
    \\  tick = () => fetch('/tick').then(r => r.text());
    \\  (async () => { for (;;) { await tick(); n.microtask++ } })();
    \\  (async () => { for (;;) { await tick(); await new Promise(r => { const { port1, port2 } = new MessageChannel; port1.onmessage = r; port2.postMessage(0) }); n.port++ } })();
    \\  poke = () => {
    \\    b.click(); box.setAttribute('a', Math.random()); box.style.width = 10 + Math.random() * 100 + 'px';
    \\    postMessage(0, '*'); new BroadcastChannel('live').postMessage(0); document.body.append(document.createElement('x-y'));
    \\  };
    \\  ran = before => Object.keys(n).filter(kind => n[kind] > before[kind]);
    \\  went = async kinds => {
    \\    const before = { ...n };
    \\    poke();
    \\    for (let i = 0; i < 40 || (i < 2000 && !kinds.every(kind => ran(before).includes(kind))); i++) await tick();
    \\    return ran(before).join(' ');
    \\  };
    \\</script>
;
const all = "attribute channel custom frame idle inner interval listener message microtask mutation port resize text worker";
/// What each page says of itself: its media feature, its `<noscript>`, and that of markup
/// that a script writes.
const look = "JSON.stringify([getComputedStyle(box).color, matchMedia('(scripting: none)').matches, document.querySelector('noscript').innerHTML, (div => (div.innerHTML = '<noscript><i>z</i></noscript>', div.querySelector('i') != null))(document.createElement('div'))])";

const pages = [_]events.Page{
    .{ "/live", live, "" },
    .{ "/frame", "<!doctype html><script>ticks = 0; setInterval(() => { ticks++ }, 5)</script>", "" },
    .{ "/tick", "x", "Cache-Control: no-store\r\n" },
    .{ "/scripted", "<!doctype html><title>as sent</title><body onload=\"document.title = 'loaded'\"><noscript><p id=n>no script</p></noscript><script>document.title = 'ran'</script><script src=/outer.js></script><script type=module>document.title = 'module'</script><a id=link href=\"javascript:document.title = 'link'\">l</a><a id=on href=/other>on</a><iframe src=/framed></iframe>", "" },
    .{ "/outer.js", "outer = 1", "" },
    .{ "/framed", "<!doctype html><title>framed</title><noscript>none</noscript><script>document.title = 'ran'</script>", "" },
    .{ "/other", "<!doctype html><title>other</title><script>document.title = 'ran'</script>", "" },
};
const without = "[document.title, document.getElementById('n') != null, globalThis.outer, frames[0].document.title, frames[0].document.body.firstChild?.textContent].join(' | ')";

test "no script of the page that is there runs once a client has switched them off, and they go on once it has them on again" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const page: Tab = .first(&fx);
    try page.go("/live");
    try page.expect(all, "went([" ++ comptime listed(all) ++ "])");
    try page.expect("[\"rgb(2, 2, 2)\",false,\"<p id=n>no</p>\",false]", look);

    _ = try page.ok(disable, .{ .value = true });
    // The jobs of promises that a fetch settles go on, in Chrome too.
    try page.expect("microtask", "went(['microtask'])");
    try page.expect("[\"rgb(1, 1, 1)\",true,\"&lt;p id=n&gt;no&lt;/p&gt;\",true]", look);
    // What the client's own evaluation gives the page to run is the page's.
    try page.expect("undefined", "(script => (script.textContent = 'added = 1', document.head.append(script), globalThis.added))(document.createElement('script'))");
    try page.expect("false", "(heard => { const i = document.createElement('i'); i.onclick = () => { heard = true }; i.click(); return heard })(false)");
    try page.expect("false", "(heard => { const target = new EventTarget; target.addEventListener('x', () => { heard = true }); target.dispatchEvent(new Event('x')); return heard })(false)");
    // The evaluation itself runs, with all that it calls.
    try page.expect("7 3", "Promise.resolve([Function('return 7')(), [1, 2].map(x => x + 1).at(-1)]).then(x => x.join(' '))");
    const document = cdp.stringAt(try page.ok("Runtime.evaluate", .{ .expression = "document" }), "result.objectId").?;
    const called = try page.ok("Runtime.callFunctionOn", .{ .objectId = document, .functionDeclaration = "function() { return this.title }", .returnByValue = true });
    try testing.expectEqualStrings("live", cdp.stringAt(called, "result.value").?);
    // So do an isolated world's listeners and frames, which are the client's: with them
    // Playwright sees where its click goes, and that an element stands still.
    const tree = try page.ok("Page.getFrameTree", .{});
    const world = cdp.at(try page.ok("Page.createIsolatedWorld", .{ .frameId = cdp.stringAt(tree, "frameTree.frame.id").?, .worldName = "client" }), "executionContextId").?.integer;
    try testing.expectEqualStrings("true", try page.saysIn(world, "(heard => (b.addEventListener('click', () => { heard = true }), b.click(), heard))(false)"));
    try testing.expectEqualStrings("a frame", try page.saysIn(world, "new Promise(there => requestAnimationFrame(() => there('a frame')))"));
    try testing.expectEqualStrings("idle", try page.saysIn(world, "new Promise(there => requestIdleCallback(() => there('idle'), { timeout: 50 }))"));

    _ = try page.ok(disable, .{ .value = false });
    // A frame and an idle callback that were dropped ask for no next one.
    const again = "attribute channel custom inner interval listener message microtask mutation resize text worker";
    try page.expect(again, "went([" ++ comptime listed(again) ++ "])");
    try page.expect("[\"rgb(2, 2, 2)\",false,\"<p id=n>no</p>\",false]", look);
}

/// `kinds` as the strings of a list.
fn listed(comptime kinds: []const u8) []const u8 {
    var list: []const u8 = "";
    var each = std.mem.tokenizeScalar(u8, kinds, ' ');
    while (each.next()) |kind| list = list ++ "'" ++ kind ++ "',";
    return list;
}

test "the pages that come run no script, and show what they have for a visitor without" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const page: Tab = .first(&fx);
    // As a client's first commands, before the page.
    _ = try page.ok(disable, .{ .value = true });
    _ = try page.ok("Page.enable", .{});
    _ = try page.ok("Page.addScriptToEvaluateOnNewDocument", .{ .source = "early = 'early'" });
    try page.go("/scripted");
    try page.expect("as sent | true |  | framed | none", without);
    // The client's own script for new documents ran.
    try page.expect("early", "early");
    try page.expect("as sent", "(link.click(), fetch('/tick').then(() => document.title))");
    // A link goes on, as does another site, a `data:` page and markup that the client sets.
    const from = fx.rec.log.items.len;
    try page.run("on.click()");
    _ = try fx.rec.awaitEvent("Page.loadEventFired", page.session, from, &.{});
    try page.expect("other", "document.title");
    try page.go(try page.format("http://localhost:{d}/other", .{fx.site.listener.port()}));
    try page.expect("other", "document.title");
    try page.go("data:text/html,<noscript>none</noscript><script>document.title = 'ran'</script>");
    try page.expect("| none", "[document.title, document.body.firstChild.textContent].join('| ')");
    const tree = try page.ok("Page.getFrameTree", .{});
    _ = try page.ok("Page.setDocumentContent", .{ .frameId = cdp.stringAt(tree, "frameTree.frame.id").?, .html = "<title>set</title><script>document.title = 'ran'</script>" });
    try page.expect("set", "document.title");
    // The next page once they are on again.
    _ = try page.ok(disable, .{ .value = false });
    try page.go("/scripted");
    try page.expect("loaded | false | 1 | ran | ", without);
}

test "scripts are off for one tab, while any of its sessions says so" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const page: Tab = .first(&fx);
    _ = try page.ok(disable, .{ .value = true });
    try page.go("/other");
    try page.expect("other", "document.title");
    const other = try page.beside("/other");
    try other.expect("ran", "document.title");
    const second = try page.another();
    _ = try second.ok(disable, .{ .value = false });
    try page.go("/other?2");
    try page.expect("other", "document.title");
    _ = try second.ok(disable, .{ .value = true });
    _ = try page.ok(disable, .{ .value = false });
    try page.go("/other?3");
    try page.expect("other", "document.title");
    try second.detach();
    try page.go("/other?4");
    try page.expect("ran", "document.title");
    try page.refused(disable, .{}, -32602, "Invalid parameters");
    try Tab.browser(&fx).refused(disable, .{ .value = true }, -32601, "'Emulation.setScriptExecutionDisabled' wasn't found");
}

test "a tab that crashed has its scripts off in its new page too" {
    var fx: events.Fixture = .{};
    try fx.start(.{ .js_memory_limit = events.memory_limit }, &pages);
    defer fx.stop();
    const page: Tab = .first(&fx);
    try page.go("/other");
    _ = try page.ok(disable, .{ .value = true });
    try page.crash();
    try page.goOn("/other");
    try page.expect("other", "document.title");
    _ = try page.ok(disable, .{ .value = false });
    try page.goOn("/other?2");
    try page.expect("ran", "document.title");
}
