//! Page.setBypassCSP (GitHub #1001): Playwright's `newContext({ bypassCSP: true })` and
//! Puppeteer's `page.setBypassCSP(true)`, with which a test puts scripts and styles of its
//! own into pages that forbid them. Both send `{"enabled":true}` on the page's session,
//! whose Page domain is enabled (packages/playwright-core/src/server/chromium/crPage.ts,
//! packages/puppeteer-core/src/cdp/Page.ts).
//!
//! What the pages say is what Chrome for Testing 160.0.8195.19 said when it was asked the
//! same (wpt-results/lanes/cmds1/evidence/csp/).

const std = @import("std");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const bypass = "Page.setBypassCSP";

/// What a policy can forbid, in one page: its origin, scripts, handlers, styles, a base and
/// a frame, and to a script of the client's another script, markup and a fetch.
const strict = "Content-Security-Policy: default-src 'none'; script-src 'nonce-a'; style-src 'none'; base-uri 'none'; require-trusted-types-for 'script'; sandbox allow-scripts\r\n";
const body =
    \\<!doctype html><title>p</title><script nonce=a>seen = []; addEventListener('securitypolicyviolation', e => seen.push(e.effectiveDirective)); try { evaluated = eval('1') } catch (e) { evaluated = e.name }</script>
    \\<script>inline = 1</script><style>p { color: rgb(1, 2, 3) }</style><p id=d onclick="handler = 1">x</p><i style="color: rgb(4, 5, 6)">y</i><base href="/base/"><iframe src="/frame"></iframe>
;
const did =
    \\(async () => {
    \\  const it = what => { try { return what() } catch (e) { return e.name } }, d = document.getElementById('d'), script = document.createElement('script');
    \\  d.click();
    \\  it(() => script.textContent = 'added = 1');
    \\  document.head.append(script);
    \\  const markup = it(() => (d.innerHTML = '<b>z</b>', d.innerHTML)), fetched = await fetch('/plain').then(r => r.status, e => e.name);
    \\  // Its violation is the last to be told.
    \\  while (fetched != 200 && !seen.includes('connect-src')) await new Promise(r => setTimeout(r));
    \\  return JSON.stringify([origin == 'null', globalThis.inline, globalThis.handler, globalThis.added, evaluated, markup, getComputedStyle(d).color, getComputedStyle(document.querySelector('i')).color, new URL(document.baseURI).pathname, it(() => frames[0].inline), fetched, [...new Set(seen)].sort()]);
    \\})()
;
const enforced = "[true,null,null,null,\"EvalError\",\"TypeError\",\"rgb(0, 0, 0)\",\"rgb(0, 0, 0)\",\"/strict\",\"SecurityError\",\"TypeError\",[\"base-uri\",\"connect-src\",\"frame-src\",\"require-trusted-types-for\",\"script-src-attr\",\"script-src-elem\",\"style-src-attr\",\"style-src-elem\"]]";
const bypassed = "[false,1,1,1,1,\"<b>z</b>\",\"rgb(1, 2, 3)\",\"rgb(4, 5, 6)\",\"/base/\",1,200,[]]";

/// A `<meta>` policy that comes now, and whether a script still runs after it.
const late_meta =
    \\(() => {
    \\  const meta = document.createElement('meta'), script = document.createElement('script');
    \\  meta.httpEquiv = 'Content-Security-Policy';
    \\  meta.content = "script-src 'none'";
    \\  script.textContent = 'late = 1';
    \\  document.head.append(meta, script);
    \\  return globalThis.late;
    \\})()
;

const no_scripts = "Content-Security-Policy: script-src 'none'\r\n";
const no_requests = "Content-Security-Policy: connect-src 'none'\r\n";
const pages = [_]events.Page{
    .{ "/strict", body, strict },
    .{ "/plain", "<!doctype html><title>plain</title>", "Access-Control-Allow-Origin: *\r\n" },
    .{ "/frame", "<!doctype html><script>inline = 1</script>", no_scripts },
    .{ "/srcdoc", "<!doctype html><script>inline = 1</script><iframe srcdoc=\"<script>inline = 1</script>\"></iframe>", no_scripts },
    .{ "/meta", "<!doctype html><title>meta</title><meta http-equiv=Content-Security-Policy content=\"script-src 'none'\"><script>inline = 1</script>", "" },
    .{ "/reported", "<!doctype html><script>seen = []; addEventListener('securitypolicyviolation', e => seen.push(e.effectiveDirective)); inline = 1</script><script>inline += 1</script>", "Content-Security-Policy-Report-Only: script-src 'none'\r\n" },
    .{ "/requests", "<!doctype html><title>requests</title>", no_requests },
    .{ "/worker.js", "fetch('/plain').then(() => postMessage('fetched'), () => postMessage('refused'))", no_requests },
    .{ "/framed", "<!doctype html><iframe src=/ancestors></iframe><iframe src=/options></iframe>", "" },
    .{ "/ancestors", "<!doctype html>here", "Content-Security-Policy: frame-ancestors 'none'\r\n" },
    .{ "/options", "<!doctype html>here", "X-Frame-Options: DENY\r\n" },
    .{ "/history", "<!doctype html><title>history</title>", "" },
};

test "a page's policy forbids nothing while a client bypasses it, from the next page on" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const page: Tab = .first(&fx);
    try page.go("/strict");
    try page.expect(enforced, did);
    _ = try page.ok(bypass, .{ .enabled = true });
    // The page that is there keeps the policy that it has.
    try page.expect("null", "globalThis.inline ?? null");
    try page.expect("TypeError", "fetch('/plain').catch(e => e.name)");
    try page.go("/strict?next");
    try page.expect(bypassed, did);
    // Another site, and with it another agent cluster.
    try page.go(try page.format("http://localhost:{d}/strict", .{fx.site.listener.port()}));
    try page.expect(bypassed, did);
    try page.go("/srcdoc");
    try page.expect("1 1", "inline + ' ' + frames[0].inline");
    // A `<meta>`'s policy, the page's own and one that comes later.
    try page.go("/meta");
    try page.expect("1", "inline");
    try page.expect("1", late_meta);
    // Nothing is reported either.
    try page.go("/reported");
    try page.expect("2 []", "inline + ' ' + JSON.stringify(seen)");
    // A worker has its page's policy, unless it came with one of its own.
    try page.go("/requests");
    try page.expect("fetched", "new Promise(said => { const w = new Worker(URL.createObjectURL(new Blob([`fetch('${location.origin}/plain').then(() => postMessage('fetched'), () => postMessage('refused'))`]))); w.onmessage = e => said(e.data) })");
    try page.expect("refused", "new Promise(said => { const w = new Worker('/worker.js'); w.onmessage = e => said(e.data) })");
    // Who may frame a page is the framed one's to say.
    try page.go("/framed");
    try page.expect("SecurityError SecurityError", "[0, 1].map(i => { try { return frames[i].document.body.textContent } catch (e) { return e.name } }).join(' ')");
    // Off again: the page that is there has no policy, but for one that comes now, and the
    // next has its own.
    try page.go("/strict");
    _ = try page.ok(bypass, .{ .enabled = false });
    try page.expect("1", "inline");
    try page.go("/history");
    try page.expect("undefined", late_meta);
    try page.go("/strict");
    try page.expect(enforced, did);
}

test "the bypass is of one tab, and ends with the session that asked for it" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const page: Tab = .first(&fx);
    const inline_runs = "globalThis.inline";
    // It is asked for beside Page.enable: without that domain Chrome holds pages to their policies.
    _ = try page.ok(bypass, .{ .enabled = true });
    try page.go("/meta");
    try page.expect("1", inline_runs);
    const other = try page.beside("/meta");
    try other.expect("undefined", inline_runs);
    _ = try page.says("(pop = open('/meta'), new Promise(there => pop.addEventListener('load', there)))");
    try page.expect("undefined", "pop.inline");
    // Another session has not said anything: it does not end it.
    const second = try page.another();
    _ = try second.ok("Page.enable", .{});
    _ = try second.ok(bypass, .{ .enabled = false });
    try page.go("/meta?2");
    try page.expect("1", inline_runs);
    _ = try second.ok(bypass, .{ .enabled = true });
    _ = try page.ok(bypass, .{ .enabled = false });
    try page.go("/meta?3");
    try page.expect("1", inline_runs);
    try second.detach();
    try page.go("/meta?4");
    try page.expect("undefined", inline_runs);
    // And with the domain.
    _ = try page.ok(bypass, .{ .enabled = true });
    _ = try page.ok("Page.disable", .{});
    try page.go("/meta?5");
    try page.expect("undefined", inline_runs);
    try page.refused(bypass, .{}, -32602, "Invalid parameters");
    try Tab.browser(&fx).refused(bypass, .{ .enabled = true }, -32601, "'Page.setBypassCSP' wasn't found");
}

test "a tab that crashed bypasses its new page's policy too" {
    var fx: events.Fixture = .{};
    try fx.start(.{ .js_memory_limit = events.memory_limit }, &pages);
    defer fx.stop();
    const page: Tab = .first(&fx);
    try page.go("/plain");
    _ = try page.ok(bypass, .{ .enabled = true });
    try page.crash();
    try page.goOn("/meta");
    try page.expect("1", "globalThis.inline");
    _ = try page.ok(bypass, .{ .enabled = false });
    try page.goOn("/meta?2");
    try page.expect("undefined", "globalThis.inline");
}
