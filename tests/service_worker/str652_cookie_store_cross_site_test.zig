//! cookieStore in a frame with a cross-site ancestor, and in a service worker such
//! a frame registered, sees and changes the cookies document.cookie does there:
//! those with SameSite=None (GitHub #472; RFC 6265bis 5.7 step 18.1, 5.8.2).
//!
//! A page on http://localhost frames http://b.localhost, another site. The frame
//! opens a page of its own site, first-party, which makes a cookie of each kind and
//! says which there are. (The proxy and the two hosts: partitioned_clients_test.zig.)

const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const Browser = @import("browser").Browser;
const http = @import("sw1b11_http_server.zig");

const frame_html =
    \\<!doctype html><script>
    \\const names = async () => (await cookieStore.getAll()).map(cookie => cookie.name).sort().join();
    \\const message = (target = self) => new Promise(resolve => target.addEventListener('message', event => resolve(event.data), { once: true }));
    \\(async () => {
    \\  const said = {};
    \\  let told = message();
    \\  const popup = open('/first-party.html');
    \\  said.made = await told;
    \\  said.all = await names();
    \\  said.strict = await cookieStore.get('strict');
    \\  said.none = (await cookieStore.get({ name: 'none' })).value;
    \\
    \\  const registration = await navigator.serviceWorker.register('/worker.js');
    \\  const worker = registration.installing || registration.waiting || registration.active;
    \\  await new Promise(resolve => {
    \\    const ask = () => { if (worker.state === 'activated') resolve(); };
    \\    worker.onstatechange = ask;
    \\    ask();
    \\  });
    \\  told = message(navigator.serviceWorker);
    \\  navigator.serviceWorker.startMessages();
    \\  worker.postMessage('names');
    \\  said.worker = await told;
    \\
    \\  await cookieStore.set('my-strict', '1');
    \\  await cookieStore.set({ name: 'my-lax', value: '1', sameSite: 'lax' });
    \\  await cookieStore.set({ name: 'my-none', value: '1', sameSite: 'none' });
    \\  said.written = await names();
    \\  await cookieStore.delete('strict');
    \\  await cookieStore.delete({ name: 'none' });
    \\  said.deleted = await names();
    \\  told = message();
    \\  popup.postMessage('names', '*');
    \\  said.left = await told;
    \\
    \\  const heard = [];
    \\  const last = new Promise(resolve => {
    \\    cookieStore.onchange = event => {
    \\      for (const cookie of [...event.changed, ...event.deleted]) heard.push(cookie.name);
    \\      if (heard.includes('last-none')) resolve();
    \\    };
    \\  });
    \\  await registration.cookies.subscribe([{}]);
    \\  popup.postMessage('change', '*');
    \\  await last;
    \\  said.heard = heard.join();
    \\  told = message(navigator.serviceWorker);
    \\  worker.postMessage('heard');
    \\  said.workerHeard = await told;
    \\  parent.postMessage(said, '*');
    \\})().catch(error => parent.postMessage({ error: String(error) }, '*'));
    \\</script>
;

const first_party_html =
    \\<!doctype html><script>
    \\const names = async () => (await cookieStore.getAll()).map(cookie => cookie.name).sort().join();
    \\const make = name => {
    \\  document.cookie = `${name}strict=1; Secure; SameSite=Strict`;
    \\  document.cookie = `${name}lax=1; Secure; SameSite=Lax`;
    \\  document.cookie = `${name}unset=1; Secure`;
    \\  document.cookie = `${name}none=1; Secure; SameSite=None`;
    \\};
    \\addEventListener('message', async event => {
    \\  if (event.data === 'change') make('last-'); else opener.postMessage(await names(), '*');
    \\});
    \\make('');
    \\names().then(all => opener.postMessage(all, '*'));
    \\</script>
;

const worker_js =
    \\const heard = [];
    \\let more;
    \\addEventListener('cookiechange', event => {
    \\  for (const cookie of [...event.changed, ...event.deleted]) heard.push(cookie.name);
    \\  more?.();
    \\});
    \\addEventListener('message', event => event.waitUntil((async () => {
    \\  if (event.data === 'names') return event.source.postMessage((await cookieStore.getAll()).map(cookie => cookie.name).sort().join());
    \\  while (!heard.includes('last-none')) await new Promise(resolve => { more = resolve; });
    \\  event.source.postMessage(heard.join());
    \\})()));
;

const routes = [_]http.Route{
    .{ .path = "/frame.html", .body = frame_html },
    .{ .path = "/first-party.html", .body = first_party_html },
    .{ .path = "/worker.js", .content_type = "text/javascript", .body = worker_js },
};

const page_url = "http://localhost/page.html";

const page_html =
    \\<!doctype html><script>
    \\globalThis.answer = null;
    \\addEventListener('message', event => { answer = event.data; });
    \\</script>
    \\<iframe src="http://b.localhost/frame.html"></iframe>
;

test "cookieStore in a frame with a cross-site ancestor reads, writes and hears of SameSite=None cookies only" {
    const allocator = testing.allocator;
    const server = try http.Server.start(allocator, &routes);
    defer server.stop();
    var proxy: [64]u8 = undefined;
    const browser = try Browser.init(allocator, .{
        .snapshot_path = "",
        .proxy = .{ .manual = .{ .http = try server.proxyUrl(&proxy), .no_proxy = "" } },
    });
    defer browser.deinit();
    try browser.navigateWithOptions(page_url, .window, .{ .skip_load = true });
    const page = browser.current_context orelse return error.NoPage;
    try page.loadHTML(page_html, .{ .base_url = page_url });

    const waiting: give_up.Deadline = .default();
    const answer = while (waiting.on("answer && Object.entries(answer).map(entry => entry.join(': ')).join('\\n')")) {
        const answer = try page.evaluateScriptToString("answer && Object.entries(answer).map(entry => entry.join(': ')).join('\\n')", allocator);
        if (!std.mem.eql(u8, answer, "null")) break answer;
        allocator.free(answer);
        _ = try browser.runEventLoopBlocking(10);
    } else return error.NoAnswer;
    defer allocator.free(answer);
    try testing.expectEqualStrings(
        \\made: lax,none,strict,unset
        \\all: none
        \\strict: 
        \\none: 1
        \\worker: none
        \\written: my-none,none
        \\deleted: my-none
        \\left: lax,my-none,strict,unset
        \\heard: last-none
        \\workerHeard: last-none
    , answer);
}
