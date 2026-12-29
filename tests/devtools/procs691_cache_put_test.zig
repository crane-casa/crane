//! What a page puts into a cache as it goes is kept, in one process and with a process for each page (GitHub #691, #2189): cache.put()
//! hands a response whose body is all here to the store in the call. It read the body in a task before, which a page that goes has not.
//!
//! Chrome 160 keeps it for each of these pages. Of a page that goes to another one Firefox 162 keeps it in 20 of 20 rounds, Safari 27.3 in 10 of 10
//! and Chrome in 26 of 30 (asked on December 29, 2026, by a page that each of them opened).
const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

/// `kept(name)` is what a cache has. The store may be told by one process after another has asked it: it is asked a hundred times.
const helpers =
    \\const kept = async name => { const c = await caches.open(name); let r; for (let i = 0; i < 100 && !(r = await c.match('/kept')); i++) await new Promise(done => setTimeout(done, 1));
    \\  return r ? r.text() : 'nothing'; };
    \\let made = 0;
    \\const frame = async (goes, code) => { const name = 'f' + ++made, f = document.createElement('iframe'), said = new Promise(done => addEventListener('message', done, { once: true })); f.src = '/page';
    \\  f.onload = () => f.contentWindow.eval(`caches.open('${name}').then(c => { ${code} })`); document.body.append(f); await said; goes(f); return kept(name); };
    \\const worker = async code => { const name = 'w' + ++made, w = new Worker(URL.createObjectURL(new Blob([`caches.open('${name}').then(c => { ${code} })`])));
    \\  await new Promise(done => { w.onmessage = done; }); return kept(name); };
;

const pages = [_]events.Page{
    .{ "/page", "<!doctype html><title>page</title><body><script>" ++ helpers ++ "</script>", "" },
    .{ "/text", "from the network", "" },
};

fn isThere(tab: Tab) !bool {
    const listed = try Tab.browser(tab.fx).ok("Target.getTargets", .{});
    for (cdp.at(listed, "targetInfos").?.array.items) |info| if (std.mem.eql(u8, cdp.stringAt(info, "targetId").?, tab.target)) return true;
    return false;
}

test "what a page puts into a cache as it goes is kept: as it is left, closed by a client or by itself, and by a frame and a worker that go at once" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const page: Tab = .first(&fx);
    try page.go("/page");
    var wrong: usize = 0;
    for ([_]struct { []const u8, []const u8 }{
        .{ "a frame that is removed in the task", "frame(() => {}, `c.put('/kept', new Response('kept')); parent.postMessage('go', '*'); frameElement.remove();`)" },
        .{ "a frame that is removed, in pagehide", "frame(f => f.remove(), `addEventListener('pagehide', () => { c.put('/kept', new Response('kept')); }); parent.postMessage('go', '*');`)" },
        .{ "a worker that closes itself in the task", "worker(`c.put('${location.origin}/kept', new Response('kept')); postMessage('go'); close();`)" },
    }) |case| {
        const what, const code = case;
        testing.expectEqualStrings("kept", try page.says(code)) catch {
            std.debug.print("{s}\n", .{what});
            wrong += 1;
        };
    }
    const Way = enum { left, closed_by_a_client, closed_by_itself };
    for (std.enums.values(Way)) |way| for ([_]struct { []const u8, []const u8, []const u8 }{
        .{ "made by the page", "new Response('kept')", "kept" },
        // Its body has arrived, all of it: another copy was read to its end.
        .{ "from the network", "await fetch('/text').then(async r => { await r.clone().text(); return r; })", "from the network" },
    }) |response| {
        const what, const made, const want = response;
        const tab = try page.opened("/page", null);
        const name = try page.format("{t} {s}", .{ way, what });
        try tab.expect("listens", try tab.format("(async () => {{ const c = await caches.open('{s}'), r = {s}; addEventListener('pagehide', () => {{ c.put('/kept', r); }}); return 'listens'; }})()", .{ name, made }));
        switch (way) {
            .left => try tab.goOn("/text"),
            .closed_by_a_client => _ = try tab.ok("Page.close", .{}),
            .closed_by_itself => try tab.run("setTimeout(() => close())"),
        }
        const waiting: give_up.Deadline = .default();
        if (way != .left) while (try isThere(tab)) try waiting.check("the end of a page that closes");
        testing.expectEqualStrings(want, try page.says(try page.format("kept('{s}')", .{name}))) catch {
            std.debug.print("{s}\n", .{name});
            wrong += 1;
        };
    };
    try testing.expectEqual(@as(usize, 0), wrong);
}

test "a response that was put is read: its body is used and locked at once, no other put takes it, and what a page looked at before is the same stream" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const page: Tab = .first(&fx);
    try page.go("/page");
    try page.expect("true true, again TypeError, true true, kept kept",
        \\(async () => { const c = await caches.open('used'), r = new Response('kept'), other = new Response('kept'), body = other.body;
        \\  const put = c.put('/a', r), said = [r.bodyUsed + ' ' + r.body.locked]; await put; said.push('again ' + await c.put('/b', r).then(() => 'put', e => e.name));
        \\  await c.put('/c', other); said.push((other.body === body) + ' ' + body.locked);
        \\  said.push((await (await c.match('/a')).text()) + ' ' + (await (await c.match('/c')).text())); return said.join(', '); })()
    );
}
