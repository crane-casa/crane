//! The service workers of a site whose pages have a process each (GitHub #691): one registration for all of them, whose worker runs in a process of its own; who of
//! the three ends, ends alone.
//!
//! The pages' and the workers' processes are the test program itself, started again (tests/test_runner/runner.zig `bePageProcess`).

const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const platform = @import("platform");
const ends = @import("bst598_page_ends.zig");
const events = @import("page_events.zig");
const Page = ends.Page;

const script = "Content-Type: text/javascript\r\n";

/// It says what it knows of itself as it is installed, in a cache that every page of the site reads.
const worker =
    \\importScripts('/more.js');
    \\const first = registration.scope + ' ' + serviceWorker.state;
    \\oninstall = (e) => e.waitUntil(caches.open('said').then((cache) => cache.put('/said', new Response([first, more, registration.installing.state].join(' ')))).then(() => skipWaiting()));
    \\onactivate = (e) => e.waitUntil(clients.claim());
;
const site = [_]events.Page{
    .{ "/worker.js", worker, script },
    .{ "/more.js", "globalThis.more = 'more';", script },
};

/// The registration, once its worker is activated: what a page waits for.
const activated = "(async (r) => { const w = r.active ?? r.waiting ?? r.installing; while (w.state !== 'activated') await new Promise((done) => w.addEventListener('statechange', done, { once: true })); return r; })";

const known = "navigator.serviceWorker.getRegistration().then((r) => r ? [new URL(r.scope).pathname, r.active?.state, new URL(r.active.scriptURL).pathname].join(' ') : 'none')";

/// The process of the site's workers; null: there is none.
fn home(two: *ends.Two) !?i64 {
    // (The server's lists change on its own thread, which has answered this.)
    _ = try two.other.rec.result(try two.other.rec.send("Browser.getVersion", "{}", ""));
    for (two.server.contexts.items) |context| if (context.workers != 0 and !context.disposed) return context.side.remote.?.process;
    return null;
}

fn untilHomeIsNot(two: *ends.Two, process: i64) !void {
    const waiting: give_up.Deadline = .default();
    while (try home(two) == process) try waiting.check("the end of the workers' process");
}

test "a service worker that one page registers is every page's of the site, and runs in a process of its own" {
    if (!ends.supported) return error.SkipZigTest;
    var two: ends.Two = .{};
    try two.startWith(&site);
    defer two.stop();
    const one = &two.mine;
    const other = &two.other;
    try testing.expectEqualStrings("0", try other.evaluate("globalThis.changes = []; navigator.serviceWorker.oncontrollerchange = () => changes.push(new URL(navigator.serviceWorker.controller.scriptURL).pathname); navigator.serviceWorker.getRegistrations().then((all) => String(all.length))"));
    try testing.expectEqualStrings("/ activated /worker.js", try one.evaluate("navigator.serviceWorker.register('/worker.js').then(" ++ activated ++ ").then(() => " ++ known ++ ")"));

    // The other page's process has it from the browser, and was told that it is its client.
    try testing.expectEqualStrings("/ activated /worker.js", try other.evaluate(known));
    try testing.expectEqualStrings("/worker.js", try other.evaluate("new Promise((done) => { const look = () => changes.length ? done(changes.join()) : setTimeout(look, 1); look(); })"));
    try testing.expectEqualStrings("true", try other.evaluate("navigator.serviceWorker.ready.then((r) => String(r.active === navigator.serviceWorker.controller))"));
    // The worker had its registration, its own object and what it imported.
    const said = try two.format("{s}/ parsed more installing", .{two.origin});
    try testing.expectEqualStrings(said, try other.evaluate("caches.match('/said').then((r) => r.text())"));

    const process = (try home(&two)).?;
    try testing.expect(process != try two.processOf(one.target));
    try testing.expect(process != try two.processOf(other.target));

    // It is one registration: what one page does with it the other sees.
    try testing.expectEqualStrings("true", try other.evaluate("navigator.serviceWorker.getRegistration().then((r) => r.unregister()).then(String)"));
    try testing.expectEqualStrings("none", try one.evaluate(known));
}

test "a page that registered a service worker goes, and the site has it still" {
    if (!ends.supported) return error.SkipZigTest;
    var two: ends.Two = .{};
    try two.startWith(&site);
    defer two.stop();
    _ = try two.mine.evaluate("navigator.serviceWorker.register('/worker.js').then(" ++ activated ++ ").then(() => 'activated')");
    const process = (try home(&two)).?;
    const from = two.mine.rec.log.items.len;
    platform.killPageProcess(try two.processOf(two.mine.target));
    _ = try two.mine.untilEnded(from);
    try testing.expectEqualStrings("/ activated /worker.js", try two.other.evaluate(known));
    try testing.expectEqual(process, (try home(&two)).?);
    try two.mine.comesBack("/plain");
    try testing.expectEqualStrings("/ activated /worker.js", try two.mine.evaluate(known));
}

test "the process of a site's service workers is killed: the pages, the browser and the registrations stay, and the next worker is in a new one" {
    if (!ends.supported) return error.SkipZigTest;
    var two: ends.Two = .{};
    try two.startWith(&site);
    defer two.stop();
    _ = try two.mine.evaluate("navigator.serviceWorker.register('/worker.js').then(" ++ activated ++ ").then(() => 'activated')");
    const process = (try home(&two)).?;
    platform.killPageProcess(process);
    try untilHomeIsNot(&two, process);
    try two.othersGoOn(&.{});
    for ([_]*Page{ &two.mine, &two.other }) |page| try testing.expectEqualStrings("/ activated /worker.js", try page.evaluate(known));
    try testing.expectEqualStrings("/deeper/ activated /worker.js", try two.mine.evaluate("navigator.serviceWorker.register('/worker.js', { scope: '/deeper/' }).then(" ++ activated ++ ").then((r) => [new URL(r.scope).pathname, r.active.state, new URL(r.active.scriptURL).pathname].join(' '))"));
    try testing.expect((try home(&two)).? != process);
}

test "a service worker whose process ends before it is installed fails to be registered" {
    if (!ends.supported) return error.SkipZigTest;
    var two: ends.Two = .{};
    try two.startWith(&.{ .{ "/never.js", "oninstall = (e) => e.waitUntil(fetch('/began').then(() => new Promise(() => {})));", script }, .{ "/began", "", "" } });
    defer two.stop();
    _ = try two.mine.evaluate("navigator.serviceWorker.register('/never.js').then((r) => { globalThis.installing = r.installing; }), 'asked'");
    if (!two.site.awaitAsked("/began")) return error.ItWasNeverInstalled;
    platform.killPageProcess((try home(&two)).?);
    try testing.expectEqualStrings("redundant", try two.mine.evaluate("new Promise((done) => { const look = () => installing.state === 'redundant' ? done(installing.state) : installing.addEventListener('statechange', look, { once: true }); look(); })"));
    try testing.expectEqualStrings("none", try two.other.evaluate(known));
}
