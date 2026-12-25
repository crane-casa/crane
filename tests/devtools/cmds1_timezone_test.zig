//! Emulation.setTimezoneOverride (GitHub #718): the time zone that Playwright's
//! `newContext({ timezoneId })` and Puppeteer's `page.emulateTimezone()` give a
//! page, which send one command for it
//! (packages/playwright-core/src/server/chromium/crPage.ts `emulateTimezone`,
//! packages/puppeteer-core/src/cdp/EmulationManager.ts `#emulateTimezone`).
//!
//! What the page says is what Chrome for Testing 160.0.8195.19 said when it was
//! asked the same (`zone()` below; wpt-results/lanes/cmds1/evidence/timezone/). The
//! override is the tab's, as in Firefox; in Chrome it is the renderer process's, and
//! an invalid id that comes after a valid one is answered with success there
//! (docs/deviations.md, [ruling cmds1-1]).

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const set = "Emulation.setTimezoneOverride";

/// `zone()`: one line of all that asks for the time zone - Date's offset, its text and
/// a local time taken back to an instant; Intl.DateTimeFormat with no `timeZone` and
/// with one, which stays its own; Temporal; and `toLocaleString()`, whose format V8
/// keeps.
const zone_js =
    \\globalThis.zone = () => {
    \\  const at = new Date(1719835200000), style = { dateStyle: 'short', timeStyle: 'short', hourCycle: 'h23' };
    \\  const own = new Intl.DateTimeFormat('en-US', style), berlin = new Intl.DateTimeFormat('en-US', { ...style, timeZone: 'Europe/Berlin' });
    \\  return [at.getTimezoneOffset(), at, new Date(2024, 0, 15).getTime(), own.format(at), own.resolvedOptions().timeZone, berlin.format(at), Temporal.Now.timeZoneId(), at.toLocaleString('en-US', { hourCycle: 'h23' })].join(' | ');
    \\};
;
const tokyo = "-540 | Mon Jul 01 2024 21:00:00 GMT+0900 (Japan Standard Time) | 1705244400000 | 7/1/24, 21:00 | Asia/Tokyo | 7/1/24, 14:00 | Asia/Tokyo | 7/1/2024, 21:00:00";
const st_johns = "150 | Mon Jul 01 2024 09:30:00 GMT-0230 (Newfoundland Daylight Time) | 1705289400000 | 7/1/24, 09:30 | America/St_Johns | 7/1/24, 14:00 | America/St_Johns | 7/1/2024, 09:30:00";

const pages = [_]events.Page{
    .{ "/zone.js", zone_js, "" },
    .{ "/page", "<!doctype html><title>page</title><script src=/zone.js></script><script src=/ask.js></script><iframe src=/frame></iframe>", "" },
    .{ "/frame", "<!doctype html><title>frame</title><script src=/zone.js></script>", "" },
    .{ "/other", "<!doctype html><title>other</title><script src=/zone.js></script>", "" },
    // A page that gives the tab a new browsing context group.
    .{ "/apart", "<!doctype html><title>apart</title><script src=/zone.js></script><script src=/ask.js></script>", "Cross-Origin-Opener-Policy: same-origin\r\n" },
    // What a worker says when it is asked.
    .{ "/ask.js", "const ask = port => new Promise(said => { port.onmessage = e => said(e.data); port.postMessage('zone') });", "" },
    .{ "/worker.js", "importScripts('/zone.js'); const first = zone(); onmessage = e => { if (e.data == 'first') return postMessage(first); if (e.data != 'zone') { const until = Atomics.load(new Int32Array(e.data), 0); postMessage('at work'); while (Atomics.load(new Int32Array(e.data), 0) == until); } postMessage(zone()) };", "" },
    .{ "/nest.js", "const inner = new Worker('/worker.js'); inner.onmessage = e => postMessage(e.data); onmessage = e => inner.postMessage(e.data);", "" },
    .{ "/shared.js", "importScripts('/zone.js'); onconnect = e => { const port = e.ports[0]; port.onmessage = () => port.postMessage(zone()) };", "" },
    .{ "/service.js", "importScripts('/zone.js'); oninstall = () => skipWaiting(); onactivate = e => e.waitUntil(clients.claim()); onmessage = e => e.source.postMessage(zone());", "" },
};

test "a client's time zone is that of Date, Intl and Temporal in every realm of the page, and an empty id gives the machine's back" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const page: Tab = .first(&fx);
    try page.go("/page");
    const machine = try page.says("zone()");
    try testing.expect(!std.mem.eql(u8, machine, tokyo) and !std.mem.eql(u8, machine, st_johns));

    // An isolated world, as Playwright's of its own, and workers that run before the
    // client says anything; a Date whose fields were read, and a format, which is made
    // with a zone for good.
    const tree = try page.ok("Page.getFrameTree", .{});
    const world = cdp.at(try page.ok("Page.createIsolatedWorld", .{ .frameId = cdp.stringAt(tree, "frameTree.frame.id").?, .worldName = "client" }), "executionContextId").?.integer;
    try page.runIn(world, zone_js);
    try page.run("kept = new Date(1719835200000); kept.getHours(); made = new Intl.DateTimeFormat(); shadow = new ShadowRealm()");
    try page.run(try page.format("shadow.evaluate({f})", .{std.json.fmt(zone_js ++ "; 0", .{})}));
    _ = try page.says("ask(early = new Worker('/worker.js'))");
    _ = try page.says("ask(nested = new Worker('/nest.js'))");
    _ = try page.says("(shared = new SharedWorker('/shared.js'), ask(shared.port))");
    _ = try page.says("navigator.serviceWorker.register('/service.js').then(() => new Promise(taken => navigator.serviceWorker.controller ? taken() : navigator.serviceWorker.oncontrollerchange = taken))");

    for ([_][]const u8{ "Asia/Tokyo", "America/St_Johns", "", "Asia/Tokyo", "" }) |id| {
        const line = lineOf(id, machine);
        _ = try page.ok(set, .{ .timezoneId = id });
        try page.expect(line, "zone()");
        try page.expect(line, "frames[0].zone()");
        try testing.expectEqualStrings(line, try page.saysIn(world, "zone()"));
        try page.expect(line, "shadow.evaluate('zone()')");
        try page.expect(line, "ask(early)");
        try page.expect(line, "ask(nested)");
        try page.expect(line, "ask(shared.port)");
        try page.expect(line, "ask(new Worker('/worker.js'))");
        try page.expect(line, "ask(new Worker('/nest.js'))");
        // A frame that comes later.
        try page.expect(line, "new Promise(there => { const f = document.createElement('iframe'); f.onload = () => there(f.contentWindow.zone()); f.src = '/frame?' + Math.random(); document.body.append(f) })");
        // The service worker is of no tab: Chrome's is in a process of its own.
        try page.expect(machine, "new Promise(said => { navigator.serviceWorker.onmessage = e => said(e.data); navigator.serviceWorker.controller.postMessage('zone') })");
        try testing.expectEqualStrings(try page.says("new Date(1719835200000).getHours()"), try page.says("kept.getHours()"));
        try testing.expectEqualStrings(try page.says("String(new Date(1719835200000))"), try page.says("kept"));
        try testing.expect(std.mem.indexOf(u8, machine, try page.says("made.resolvedOptions().timeZone")) != null);
    }
}

test "an id that names no time zone is refused, and what was in force stays" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const page: Tab = .first(&fx);
    try page.go("/page");
    const machine = try page.says("zone()");
    // Chrome's words and its list: its ICU's, by the letter - and without "Foo/Bar",
    // which Playwright's and Puppeteer's own tests send.
    const wrong = [_][]const u8{ "Foo/Bar", "Baz/Qux", "utc", "america/new_york", " Asia/Tokyo", "Asia/Tokyo ", "+05:30", "Z", "UTC+3", "GMT-3:7:9", "\u{c1}sia/Tokyo" };
    for (wrong) |id| {
        try page.refused(set, .{ .timezoneId = id }, -32602, "Invalid timezone id");
        try page.expect(machine, "zone()");
    }
    _ = try page.ok(set, .{ .timezoneId = "Asia/Tokyo" });
    for (wrong) |id| {
        try page.refused(set, .{ .timezoneId = id }, -32602, "Invalid timezone id");
        try page.expect(tokyo, "zone()");
    }
    try page.refused(set, .{}, -32602, "Invalid parameters");
    // Zones by other names, and offsets, which ICU knows.
    const known = [_][2][]const u8{
        .{ "UTC", "Mon Jul 01 2024 12:00:00 GMT+0000 (Coordinated Universal Time) UTC UTC" },
        .{ "GMT+05:30", "Mon Jul 01 2024 17:30:00 GMT+0530 (GMT+05:30) +05:30 +05:30" },
        .{ "US/Pacific", "Mon Jul 01 2024 05:00:00 GMT-0700 (Pacific Daylight Time) America/Los_Angeles America/Los_Angeles" },
        .{ "Asia/Kolkata", "Mon Jul 01 2024 17:30:00 GMT+0530 (India Standard Time) Asia/Calcutta Asia/Calcutta" },
        .{ "Etc/GMT+12", "Mon Jul 01 2024 00:00:00 GMT-1200 (GMT-12:00) Etc/GMT+12 Etc/GMT+12" },
        .{ "EST", "Mon Jul 01 2024 07:00:00 GMT-0500 (Eastern Standard Time) America/Panama America/Panama" },
    };
    for (known) |one| {
        _ = try page.ok(set, .{ .timezoneId = one[0] });
        try page.expect(one[1], "[new Date(1719835200000), new Intl.DateTimeFormat().resolvedOptions().timeZone, Temporal.Now.timeZoneId()].join(' ')");
    }
}

test "the time zone ends with the session that set it, and a second session hears that one is in force" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const page: Tab = .first(&fx);
    try page.go("/page");
    const machine = try page.says("zone()");
    const second = try page.another();
    _ = try second.ok(set, .{ .timezoneId = "Asia/Tokyo" });
    try page.refused(set, .{ .timezoneId = "America/St_Johns" }, -32000, "Timezone override is already in effect");
    // The same one again is no change, and an empty one clears what the session
    // itself set: nothing.
    _ = try page.ok(set, .{ .timezoneId = "Asia/Tokyo" });
    _ = try page.ok(set, .{ .timezoneId = "" });
    try page.expect(tokyo, "zone()");
    try second.detach();
    try page.expect(machine, "zone()");
    _ = try page.ok(set, .{ .timezoneId = "America/St_Johns" });
    try page.expect(st_johns, "zone()");
    // It is a page's command: the connection's own session has none.
    try Tab.browser(&fx).refused(set, .{ .timezoneId = "Asia/Tokyo" }, -32601, "'Emulation.setTimezoneOverride' wasn't found");
}

/// Two pages answer each other's messages, each saying its zone as the message comes,
/// after an `await`, in a timer's task and in a frame's, until each has said it a dozen
/// times: `turns()` is what a page said, each line once.
const turns_js =
    \\globalThis.turns = (post, first) => new Promise(done => {
    \\  const said = new Set();
    \\  let left = 12;
    \\  const say = async () => {
    \\    said.add(zone()); await null; said.add(zone()); await Promise.resolve().then(() => said.add(zone()));
    \\    await new Promise(r => setTimeout(r)); said.add(zone());
    \\    await new Promise(r => requestAnimationFrame(() => r(said.add(zone())))); queueMicrotask(() => said.add(zone()));
    \\  };
    \\  globalThis.answer = async () => { await say(); left -= 1; if (left >= 0) post(); if (left == 0) done([...said].join(' and ')) };
    \\  if (first) post();
    \\});
;

test "two tabs of one Browser have two time zones, each its own through messages, timers, frames and promises" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const one: Tab = .first(&fx);
    try one.go("/page");
    const two = try one.beside("/other");
    const machine = try two.says("zone()");
    for ([_]Tab{ one, two }) |tab| {
        try tab.run(turns_js);
        try tab.run("channel = new BroadcastChannel('turns'); channel.onmessage = () => answer()");
    }
    const zones = [_][2][]const u8{ .{ "Asia/Tokyo", "" }, .{ "Asia/Tokyo", "America/St_Johns" }, .{ "", "America/St_Johns" }, .{ "America/St_Johns", "America/St_Johns" }, .{ "", "" } };
    for (zones) |ids| {
        _ = try one.ok(set, .{ .timezoneId = ids[0] });
        _ = try two.ok(set, .{ .timezoneId = ids[1] });
        const waiting = try two.begin("turns(() => channel.postMessage(0), false)");
        const first = try one.begin("turns(() => channel.postMessage(0), true)");
        try testing.expectEqualStrings(lineOf(ids[0], machine), try one.end(first));
        try testing.expectEqualStrings(lineOf(ids[1], machine), try two.end(waiting));
        try one.expect(lineOf(ids[0], machine), "frames[0].zone()");
    }
}

fn lineOf(id: []const u8, machine: []const u8) []const u8 {
    return if (id.len == 0) machine else if (id[1] == 's') tokyo else st_johns;
}

test "a page and the window that it opened, which have one agent, each have their own time zone when one calls the other" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const page: Tab = .first(&fx);
    try page.go("/page");
    const machine = try page.says("zone()");
    _ = try page.ok(set, .{ .timezoneId = "Asia/Tokyo" });
    _ = try page.says("(pop = open('/other'), new Promise(there => pop.addEventListener('load', there)))");
    const popup = try page.popup("/other");
    // The window has the machine's until its own session says another, as in Firefox.
    var its: []const u8 = machine;
    for ([_][]const u8{ "", "America/St_Johns", "Asia/Tokyo", "" }) |id| {
        _ = try popup.ok(set, .{ .timezoneId = id });
        its = lineOf(id, machine);
        try popup.expect(its, "zone()");
        // The page's script calls a listener of the window's, whose script calls one of
        // the page's: each hears its own, and what goes on after the call does too.
        try popup.run("onask = e => { heard = [zone(), (opener.dispatchEvent(new Event('back')), zone())].join(' and ') }; addEventListener('ask', onask)");
        try page.run("onback = () => { back = zone() }; addEventListener('back', onback)");
        try page.expect(try page.format("{s} and {s} and {s} and {s} and {s}", .{ tokyo, its, its, tokyo, tokyo }), "[zone(), (pop.dispatchEvent(new Event('ask')), pop.heard), back, zone()].join(' and ')");
        try popup.run("removeEventListener('ask', onask)");
        try page.run("removeEventListener('back', onback)");
        // Their promises are settled by one script, and their reactions run in one
        // checkpoint.
        try popup.run("wait = new Promise(r => go = r).then(() => { said = zone() })");
        try page.expect(
            try page.format("{s} and {s}", .{ tokyo, its }),
            "(async () => { let mine; const own = new Promise(r => mine = r).then(() => zone()); pop.go(); mine(); const line = await own; await pop.wait; return line + ' and ' + pop.said })()",
        );
        // Messages, there and back.
        for ([_]Tab{ page, popup }) |tab| {
            try tab.run(turns_js);
            try tab.run("onmessage = () => answer()");
        }
        const waiting = try popup.begin("turns(() => opener.postMessage(0, '*'), false)");
        const first = try page.begin("turns(() => pop.postMessage(0, '*'), true)");
        try testing.expectEqualStrings(tokyo, try page.end(first));
        try testing.expectEqualStrings(its, try popup.end(waiting));
    }
    // The window goes, with a zone of its own; the page keeps its.
    _ = try popup.ok(set, .{ .timezoneId = "America/St_Johns" });
    _ = try page.says("(pop.close(), new Promise(gone => setTimeout(gone)))");
    try page.expect(tokyo, "zone()");
}

test "the pages of another Browser of the process hear nothing of it" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const page: Tab = .first(&fx);
    try page.go("/page");
    const machine = try page.says("zone()");
    const context = cdp.stringAt(try Tab.browser(&fx).ok("Target.createBrowserContext", .{}), "browserContextId").?;
    const stranger = try page.opened("/page", context);
    // Each runs on a thread of its own, at the same time.
    const busy = "(async () => { const said = new Set(); for (let i = 0; i < 40; i++) { said.add(zone()); await new Promise(r => setTimeout(r)) } return [...said].join(' and ') })()";
    for ([_][2][]const u8{ .{ "Asia/Tokyo", "" }, .{ "Asia/Tokyo", "America/St_Johns" }, .{ "", "America/St_Johns" }, .{ "", "" } }) |ids| {
        _ = try page.ok(set, .{ .timezoneId = ids[0] });
        _ = try stranger.ok(set, .{ .timezoneId = ids[1] });
        const here = try page.begin(busy);
        const there = try stranger.begin(busy);
        try testing.expectEqualStrings(lineOf(ids[0], machine), try page.end(here));
        try testing.expectEqualStrings(lineOf(ids[1], machine), try stranger.end(there));
        try stranger.expect(lineOf(ids[1], machine), "ask(new Worker('/worker.js'))");
    }
}

test "a worker at work hears of it when its task is over, and one that starts has it from its first line" {
    var fx: events.Fixture = .{};
    // The page and its worker share memory, with which the page ends the worker's task.
    try fx.start(.{}, &([_]events.Page{.{ "/isolated", "<!doctype html><title>isolated</title><script src=/zone.js></script><script src=/ask.js></script>", "Cross-Origin-Opener-Policy: same-origin\r\nCross-Origin-Embedder-Policy: require-corp\r\n" }} ++ isolated_pages));
    defer fx.stop();
    const page: Tab = .first(&fx);
    try page.go("/isolated");
    const machine = try page.says("zone()");
    try page.expect("at work", "(cell = new Int32Array(new SharedArrayBuffer(4)), new Promise(said => { w = new Worker('/worker.js'); w.onmessage = e => said(e.data); w.postMessage(cell.buffer) }))");
    _ = try page.ok(set, .{ .timezoneId = "Asia/Tokyo" });
    // Its task began before; the next one has the zone.
    try page.expect(machine, "new Promise(said => { w.onmessage = e => said(e.data); Atomics.store(cell, 0, 1) })");
    try page.expect(tokyo, "ask(w)");
    try page.expect(tokyo, "new Promise(said => { const w = new Worker('/worker.js'); w.onmessage = e => said(e.data); w.postMessage('first') })");
    try page.expect(tokyo, "new Promise(said => { const w = new Worker('/nest.js'); w.onmessage = e => said(e.data); w.postMessage('first') })");
}

const isolated_pages = blk: {
    var all = pages;
    for (&all) |*one| one[2] = "Cross-Origin-Embedder-Policy: require-corp\r\n";
    break :blk all;
};

test "the time zone outlives a navigation, a reload and a page's stay in the back/forward cache" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const page: Tab = .first(&fx);
    try page.go("/page");
    const machine = try page.says("(own = 'kept', zone())");
    _ = try page.ok(set, .{ .timezoneId = "Asia/Tokyo" });
    try page.go("/other");
    try page.expect(tokyo, "zone()");
    // Another site: another agent of the same Browser.
    try page.go(try page.format("http://localhost:{d}/other", .{fx.site.listener.port()}));
    try page.expect(tokyo, "zone()");
    _ = try page.ok(set, .{ .timezoneId = "America/St_Johns" });
    try fx.goToEntry(-2);
    try page.expect(try page.format("kept {s}", .{st_johns}), "own + ' ' + zone()");
    _ = try page.ok(set, .{ .timezoneId = "" });
    try fx.goToEntry(1);
    try page.expect(machine, "zone()");
    // Another browsing context group.
    _ = try page.ok(set, .{ .timezoneId = "Asia/Tokyo" });
    try page.go("/apart");
    try page.expect(tokyo, "zone()");
    try page.expect(tokyo, "ask(new Worker('/worker.js'))");
    _ = try page.ok(set, .{ .timezoneId = "America/St_Johns" });
    try page.expect(st_johns, "zone()");
    try page.go("/other");
    try page.expect(st_johns, "zone()");
}

test "a tab that crashed has the time zone again in its new page" {
    var fx: events.Fixture = .{};
    try fx.start(.{ .js_memory_limit = events.memory_limit }, &pages);
    defer fx.stop();
    const page: Tab = .first(&fx);
    try page.go("/page");
    _ = try page.ok(set, .{ .timezoneId = "Asia/Tokyo" });
    const from = fx.rec.log.items.len;
    _ = try page.ok("Inspector.enable", .{});
    _ = try fx.rec.send("Runtime.evaluate", "{\"expression\":\"const keep = []; for (;;) keep.push(new Array(8192).fill(0));\"}", page.session);
    _ = try fx.rec.awaitEvent("Inspector.targetCrashed", page.session, from, &.{});
    try page.goOn("/page");
    try page.expect(tokyo, "zone()");
    try page.expect(tokyo, "ask(new Worker('/worker.js'))");
    // It is still this session's, to change and to clear.
    _ = try page.ok(set, .{ .timezoneId = "America/St_Johns" });
    try page.expect(st_johns, "zone()");
}
