//! A page that a client closes has half a second for all that it does about it (GitHub #2191): for its listeners of `beforeunload`, where it is asked, and
//! again for those of `visibilitychange`, `pagehide` and `unload`. What has not begun by then does not begin, in whichever of its documents and worlds: a
//! listener that takes all of it does so once for the page. What the page has done by then is kept (GitHub #691).
//!
//! Chrome 160 (content/browser/renderer_host/render_frame_host_impl.cc BeforeUnloadTimeout and ClosePageTimeout) and WebKit
//! (UIProcess/WebPageProxy.cpp tryCloseTimedOut) have one time for the page too, half a second and a twentieth; their page's process goes with the rest.
//! Firefox waits without end for a tab that its user closes, and offers to stop the script.

const std = @import("std");
const testing = std.testing;
const devtools = @import("devtools");
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const page_ways = @import("page_ways.zig");
const all_ways = page_ways.ways;
const Tab = @import("cmds1_tabs.zig").Tab;

const pages = [_]events.Page{
    .{ "/page", "<!doctype html><title>page</title>", "" },
    .{ "/framed", "<!doctype html><title>framed</title><iframe src=/page></iframe><iframe src=/page></iframe>", "" },
};

/// What takes the page's time: it says that it has begun, and does not come back.
const loop = "console.log('begins'); for (;;) (() => 0)();";
/// (A job that returned the promise of the next one would keep them all: each would wait for the one behind it, a gigabyte of them in
/// half a second on a quick machine; GitHub #2301.)
const jobs = "console.log('begins'); const again = () => { Promise.resolve().then(again); }; again();";

const Case = struct {
    name: []const u8,
    method: []const u8 = "Target.closeTarget",
    page: []const u8 = "/page",
    script: []const u8,
    /// The script is a world's of the client's own.
    in_world: bool = false,
};

const cases = [_]Case{
    .{ .name = "many listeners of one event", .script = "for (let i = 0; i < 300; i++) addEventListener('pagehide', () => { " ++ loop ++ " })" },
    .{ .name = "each event of the end", .script = "for (const name of ['visibilitychange', 'pagehide', 'unload']) (name[0] == 'v' ? document : window).addEventListener(name, () => { " ++ loop ++ " })" },
    .{ .name = "each document", .page = "/framed", .script = "for (const one of [window, frames[0], frames[1]]) one.eval(\"addEventListener('pagehide', () => { " ++ loop ++ " })\")" },
    .{ .name = "jobs of promises", .script = "for (let i = 0; i < 20; i++) addEventListener('pagehide', () => { " ++ jobs ++ " })" },
    .{ .name = "a world of the client's", .in_world = true, .script = "for (let i = 0; i < 300; i++) addEventListener('pagehide', () => { " ++ loop ++ " })" },
    .{ .name = "many that are asked", .method = "Page.close", .script = "for (let i = 0; i < 300; i++) addEventListener('beforeunload', () => { " ++ loop ++ " })" },
    .{ .name = "each document that is asked", .method = "Page.close", .page = "/framed", .script = "for (const one of [window, frames[0], frames[1]]) one.eval(\"addEventListener('beforeunload', () => { " ++ loop ++ " })\")" },
};

test "a page that closes has one time for all that it does about it" {
    for (all_ways) |pages_in| {
        errdefer std.debug.print("the pages have {t}\n", .{pages_in});
        var fx: events.Fixture = .{ .own_processes = pages_in == .processes, .close_wait_ms = @import("give_up").floor_ms };
        // (Promise jobs that do not end have their second in a page's process, which is told for longer than that, and less on a thread.)
        try fx.start(.{ .jobs_wait_ms = if (pages_in == .processes) 1000 else 50 }, &pages);
        defer fx.stop();
        _ = try Tab.browser(&fx).ok("Target.setDiscoverTargets", .{ .discover = true });
        for (cases) |case| {
            errdefer std.debug.print("{s}\n", .{case.name});
            try closes(&fx, case);
        }
    }
}

fn closes(fx: *events.Fixture, case: Case) !void {
    const browser: Tab = .browser(fx);
    const page = try Tab.first(fx).opened(case.page, null);
    _ = try page.ok("Runtime.enable", .{});
    const world: ?i64 = if (case.in_world) world: {
        const frame = cdp.stringAt(try page.ok("Page.getFrameTree", .{}), "frameTree.frame.id").?;
        break :world cdp.at(try page.ok("Page.createIsolatedWorld", .{ .frameId = frame }), "executionContextId").?.integer;
    } else null;
    try page.runIn(world, case.script);
    const from = fx.rec.log.items.len;
    const asked = std.mem.eql(u8, case.method, "Page.close");
    page_ways.hasTime(fx.server);
    _ = if (asked) try page.ok(case.method, .{}) else try browser.ok(case.method, .{ .targetId = page.target });
    _ = try hearsLog(page, from, "begins");
    page_ways.timeIsOver(fx.server);
    _ = try browser.hears("Target.targetDestroyed", from, &.{.{ .path = "params.targetId", .equals = page.target }});
    try testing.expectEqual(1, fx.rec.countEvents("Runtime.consoleAPICalled", page.session, from, &.{}));
}

test "a page whose time is over loses the listeners that are left, and nothing of what it has done" {
    for (all_ways) |pages_in| {
        errdefer std.debug.print("the pages have {t}\n", .{pages_in});
        var fx: events.Fixture = .{ .own_processes = pages_in == .processes, .close_wait_ms = @import("give_up").floor_ms };
        try fx.start(.{}, &pages);
        defer fx.stop();
        const browser: Tab = .browser(&fx);
        _ = try browser.ok("Target.setDiscoverTargets", .{ .discover = true });
        const other: Tab = .first(&fx);
        try other.go("/page");
        for ([_][]const u8{ "Target.closeTarget", "Page.close" }) |method| {
            errdefer std.debug.print("{s}\n", .{method});
            const page = try other.opened("/page", null);
            try page.expect("ready", "(async () => { const q = indexedDB.open('last', 1); q.onupgradeneeded = () => q.result.createObjectStore('s'); " ++
                "await new Promise((done, fail) => { q.onsuccess = done; q.onerror = fail; }); const cache = await caches.open('last'); " ++
                "onpagehide = () => { localStorage.last = 'kept'; cache.put('/last', new Response('kept')); navigator.sendBeacon('/sent'); " ++
                "const t = q.result.transaction('s', 'readwrite'); t.objectStore('s').put('kept', 'last'); t.commit(); " ++ loop ++ " }; return 'ready'; })()");
            _ = try page.ok("Runtime.enable", .{});
            page_ways.hasTime(fx.server);
            const from = fx.rec.log.items.len;
            _ = if (std.mem.eql(u8, method, "Page.close")) try page.ok(method, .{}) else try browser.ok(method, .{ .targetId = page.target });
            _ = try hearsLog(page, from, "begins");
            page_ways.timeIsOver(fx.server);
            _ = try browser.hears("Target.targetDestroyed", from, &.{.{ .path = "params.targetId", .equals = page.target }});
            try other.expect("kept, kept, kept", "(async () => { const q = indexedDB.open('last', 1); const db = await new Promise((done, fail) => { q.onsuccess = () => done(q.result); q.onerror = fail; }); " ++
                "const r = db.transaction('s').objectStore('s').get('last'); await new Promise((done) => { r.onsuccess = done; }); db.close(); " ++
                "const said = [localStorage.last, await (await caches.match('/last'))?.text(), r.result].join(', '); " ++
                "localStorage.clear(); await caches.delete('last'); await new Promise((done) => { indexedDB.deleteDatabase('last').onsuccess = done; }); return said; })()");
            try testing.expect(fx.site.awaitAsked("/sent"));
            testing.allocator.free(try fx.site.takeAsked(testing.allocator));
        }
    }
}

test "a page whose question has taken its time has its end, and one that stays has its listeners as before" {
    for (all_ways) |pages_in| {
        errdefer std.debug.print("the pages have {t}\n", .{pages_in});
        var fx: events.Fixture = .{ .own_processes = pages_in == .processes, .close_wait_ms = @import("give_up").floor_ms };
        try fx.start(.{}, &pages);
        defer fx.stop();
        const browser: Tab = .browser(&fx);
        _ = try browser.ok("Target.setDiscoverTargets", .{ .discover = true });
        const page = try Tab.first(&fx).opened("/framed", null);
        _ = try page.ok("Runtime.enable", .{});
        // The page asks its user, and its frame takes the time behind that.
        _ = try page.ok("Runtime.evaluate", .{ .userGesture = true, .expression = "onbeforeunload = event => event.preventDefault(); addEventListener('pagehide', () => console.log('ends')); " ++
            "addEventListener('hashchange', () => console.log('goes on')); frames[0].eval(\"addEventListener('beforeunload', () => { " ++ loop ++ " })\")" });
        var from = fx.rec.log.items.len;
        _ = try page.ok("Page.close", .{});
        _ = try page.hears("Page.javascriptDialogOpening", from, &.{.{ .path = "params.type", .equals = "beforeunload" }});
        _ = try page.ok("Page.handleJavaScriptDialog", .{ .accept = false });
        _ = try hearsLog(page, from, "begins");
        page_ways.thatIsOver(fx.server, page.target);
        try page.run("location.hash = 'stays'");
        _ = try hearsLog(page, from, "goes on");
        // Its user lets it go now.
        from = fx.rec.log.items.len;
        _ = try page.ok("Page.close", .{});
        _ = try page.hears("Page.javascriptDialogOpening", from, &.{.{ .path = "params.type", .equals = "beforeunload" }});
        _ = try page.ok("Page.handleJavaScriptDialog", .{ .accept = true });
        _ = try hearsLog(page, from, "begins");
        page_ways.thatIsOver(fx.server, page.target);
        _ = try hearsLog(page, from, "ends");
        _ = try browser.hears("Target.targetDestroyed", from, &.{.{ .path = "params.targetId", .equals = page.target }});
    }
}

/// The browser's word that the time of a page is over, as its server says it: of the devtools thread.
const LateWord = struct {
    target: []const u8,
    was_said: *std.Io.Event,

    /// When the page's end was asked for: at some time before it was asked whether it may go.
    const since_ns = 0;

    pub fn run(self: *const LateWord, server: *devtools.Server) void {
        for (server.target_list.items) |t| if (t.type == .page and t.id.eql(self.target)) {
            if (t.context.side.remote) |remote| {
                remote.tell(.{ .abort_end = .{ .tab = t.tab, .page_has_ms = 0, .since_ns = since_ns } }) catch {};
            } else devtools.host_bridge.abortTabEnd(t.context.side.host, t.tab, 0, since_ns);
        };
        self.was_said.set(testing.io);
    }
};

test "the word that a page's time is over stops no script of it once its user has let it stay, and stops what keeps it from the next question" {
    var wrong: usize = 0;
    for (all_ways) |pages_in| hearsLate(pages_in) catch |err| {
        std.debug.print("the pages have {t}: {t}\n", .{ pages_in, err });
        wrong += 1;
    };
    try testing.expectEqual(0, wrong);
}

fn hearsLate(pages_in: @import("page_ways.zig").Way) !void {
    var fx: events.Fixture = .{ .own_processes = pages_in == .processes, .close_wait_ms = @import("give_up").floor_ms };
    try fx.start(.{}, &pages);
    defer fx.stop();
    const browser: Tab = .browser(&fx);
    _ = try browser.ok("Target.setDiscoverTargets", .{ .discover = true });
    const page = try Tab.first(&fx).opened("/page", null);
    _ = try page.ok("Runtime.evaluate", .{ .userGesture = true, .expression = "onbeforeunload = event => event.preventDefault()" });
    var from = fx.rec.log.items.len;
    _ = try page.ok("Page.close", .{});
    _ = try page.hears("Page.javascriptDialogOpening", from, &.{.{ .path = "params.type", .equals = "beforeunload" }});
    _ = try page.ok("Page.handleJavaScriptDialog", .{ .accept = false });
    // The next script stands in a request, and has more to do behind it. The browser said the word before it heard that the page stays (GitHub #2240).
    fx.site.hold("/page");
    const script = try page.tell("Runtime.evaluate", .{ .returnByValue = true, .expression = "const x = new XMLHttpRequest(); x.open('GET', '/page', false); x.send(); let n = 0; for (let i = 0; i < 100000; i++) n += i; `${x.status} ${n}`" });
    try testing.expect(fx.site.awaitHeld());
    var was_said: std.Io.Event = .unset;
    try testing.expect(fx.server.postTask(LateWord, .{ .target = page.target, .was_said = &was_said }));
    was_said.waitUncancelable(testing.io);
    fx.site.letGo();
    const answer = fx.rec.at(try page.answerAt(script));
    errdefer std.debug.print("{f}\n", .{std.json.fmt(answer, .{})});
    try testing.expectEqualStrings("200 4999950000", cdp.stringAt(answer, "result.result.value") orelse "");
    // A script without an end keeps it from being asked again.
    from = fx.rec.log.items.len;
    _ = try page.ok("Runtime.enable", .{});
    _ = try page.tell("Runtime.evaluate", .{ .expression = loop });
    _ = try hearsLog(page, from, "begins");
    _ = try page.ok("Page.close", .{});
    page_ways.thatIsOver(fx.server, page.target);
    _ = try page.hears("Page.javascriptDialogOpening", from, &.{.{ .path = "params.type", .equals = "beforeunload" }});
    _ = try page.ok("Page.handleJavaScriptDialog", .{ .accept = true });
    _ = try browser.hears("Target.targetDestroyed", from, &.{.{ .path = "params.targetId", .equals = page.target }});
}

/// Where the client hears `words` on the page's console, at or after `from`.
fn hearsLog(page: Tab, from: usize, words: []const u8) !usize {
    var at = from;
    while (true) {
        const index = try page.hears("Runtime.consoleAPICalled", at, &.{});
        const said = cdp.at(page.fx.rec.at(index), "params.args").?.array.items[0];
        if (std.mem.eql(u8, cdp.stringAt(said, "value") orelse "", words)) return index;
        at = index + 1;
    }
}
