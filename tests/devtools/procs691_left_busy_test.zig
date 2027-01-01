//! A page whose script runs when its tab's client takes it elsewhere is left, and not stopped (GitHub #2559). The tab goes on in a process of its own, at once to another
//! site, and the old page ends where nobody sees it: with the rest of its script, its unload events and what it sends and stores.
//!
//! Chrome 160 does so for another site (the next page is there after 0.5 s, the old one ends behind it), and waits for a page of the same site as long as its script takes.
//! Firefox 162.0.2 and Safari 27.3 wait for both. None of the three stops a script for a navigation (January 1, 2027, on a Mac; each driven by its own driver).

const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const ipc = @import("ipc");
const fetch = @import("fetch");
const devtools = @import("devtools");
const give_up = @import("give_up");
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;
const page_ways = @import("page_ways.zig");

const messages = devtools.renderer_messages;
const has_processes = platform.capabilities.page_processes != .unsupported;
const patience = give_up.default_ms;

/// The page's thread stands in `held()` for as long as the site holds the answer: a script that runs, until the test has seen enough.
const script = "<script>function held(path) { const ask = new XMLHttpRequest(); ask.open('GET', path ?? '/held', false); ask.send(); return ask.status }</script>";

const pages = [_]events.Page{
    .{ "/busy", "<!doctype html><title>busy</title>" ++ script ++ "<script>addEventListener('beforeunload', e => { navigator.sendBeacon('/asked'); e.preventDefault() });" ++
        "addEventListener('pagehide', () => navigator.sendBeacon('/left'))</script>", "" },
    .{ "/plain", "<!doctype html><title>plain</title>" ++ script ++ "<script>addEventListener('pagehide', () => navigator.sendBeacon('/left'))</script><iframe></iframe>", "" },
    .{ "/next", "<!doctype html><title>next</title>", "" },
    .{ "/stands", "<!doctype html><title>stands</title>" ++ script ++ "<script>held(); navigator.sendBeacon('/finished')</script>", "" },
    .{ "/form", "<!doctype html><title>form</title><form method=post action=/posted></form>", "" },
    .{ "/posted", "<!doctype html><title>posted</title>", events.asked_again },
    .{ "/worker.js", "setInterval(() => fetch('/tick'), 5)", "" },
    .{ "/held", "", "" },
    .{ "/held-too", "", "" },
    .{ "/tick", "", "" },
    .{ "/left", "", "" },
    .{ "/asked", "", "" },
    .{ "/finished", "", "" },
};

/// The same page of another site: the same server by its other name.
fn elsewhere(tab: Tab, path: []const u8) ![]const u8 {
    return tab.format("http://localhost:{d}{s}", .{ tab.fx.site.listener.port(), path });
}

/// How many processes have pages. (The server has begun with a page of its own, beside the fixture's.)
fn processes(fx: *events.Fixture) usize {
    const Ask = struct {
        found: usize = 0,
        is_over: std.Io.Event = .unset,

        const Self = @This();
        const Task = struct {
            ask: *Self,

            pub fn run(task: *const Task, server: *devtools.Server) void {
                task.ask.found = server.renderers.items.len;
                task.ask.is_over.set(testing.io);
            }
        };
    };
    var ask: Ask = .{};
    if (!fx.server.postTask(Ask.Task, .{ .ask = &ask })) return 0;
    ask.is_over.waitUncancelable(testing.io);
    return ask.found;
}

/// How many navigations the server looks after.
fn navigations(fx: *events.Fixture) usize {
    const Ask = struct {
        found: *usize,
        is_over: *std.Io.Event,

        pub fn run(ask: *const @This(), server: *devtools.Server) void {
            for (server.page_watches.items) |w| if (w.kind == .navigation) {
                ask.found.* += 1;
            };
            ask.is_over.set(testing.io);
        }
    };
    var found: usize = 0;
    var is_over: std.Io.Event = .unset;
    if (fx.server.postTask(Ask, .{ .found = &found, .is_over = &is_over })) is_over.waitUncancelable(testing.io);
    return found;
}

/// Until no more than `count` processes have a page.
fn awaitProcesses(fx: *events.Fixture, count: usize) !void {
    const waiting: give_up.Deadline = .default();
    while (waiting.on("the processes of the pages that were left to go")) {
        if (processes(fx) <= count) return;
        std.Io.sleep(testing.io, .fromMilliseconds(1), .awake) catch {};
    }
    return error.StaysForGood;
}

/// `expression` runs in the page of `tab`, whose user has pressed, and stands in `held()` by now. The command's id.
fn standsIn(tab: Tab, expression: []const u8) !i64 {
    tab.fx.site.hold("/held");
    const id = try tab.tell("Runtime.evaluate", .{ .expression = expression, .userGesture = true });
    if (!tab.fx.site.awaitAsked("/held")) return error.NeverStood;
    return id;
}

/// The pages have these limits from here on: once the one that the test is about runs its script, and until it was left.
fn limit(fx: *events.Fixture, limits: page_ways.Limits) void {
    page_ways.setLimits(fx.server, limits);
}

/// No message from `from` on is one of `methods`.
fn expectUnheard(tab: Tab, from: usize, methods: []const []const u8) !void {
    for (tab.fx.rec.log.items[from..]) |message| for (methods) |method| if (std.mem.eql(u8, cdp.stringAt(message.value, "method") orelse continue, method)) {
        std.debug.print("told: {f}\n", .{std.json.fmt(message.value, .{})});
        return error.Told;
    };
}

test "a page that is taken to another site has the rest of its script and its end, and no client hears more of it" {
    if (comptime !has_processes) return error.SkipZigTest;
    var fx: events.Fixture = .{ .own_processes = true, .close_wait_ms = patience };
    try fx.start(.{}, &pages);
    defer fx.stop();
    const tab = Tab.first(&fx);
    try tab.go("/busy");
    for ([_][]const u8{ "Runtime.enable", "Inspector.enable" }) |method| _ = try tab.ok(method, .{});
    const process = try fx.processOf(tab.target);
    const all = processes(&fx);
    const asked = try standsIn(tab,
        \\held(); console.log('unseen'); document.cookie = localStorage.late = sessionStorage.late = 'kept';
        \\navigator.sendBeacon('/finished?' + [alert('a'), confirm('b'), prompt('c'), window.open('/next')])
    );
    const from = fx.rec.log.items.len;
    limit(&fx, .{ .leave_ms = 1 });
    // It stands there still as the next page is there.
    try tab.goOn(try elsewhere(tab, "/next"));
    limit(&fx, .{});
    try tab.expect("next", "document.title");
    try testing.expect(process != try fx.processOf(tab.target));
    try testing.expectEqualStrings("Inspected target navigated or closed", cdp.stringAt(fx.rec.at(try tab.answerAt(asked)), "error.message").?);

    fx.site.letGo();
    for ([_][]const u8{ "/finished?,false,,", "/asked", "/left" }) |path| if (!fx.site.awaitAsked(path)) return error.Stopped;
    try awaitProcesses(&fx, all);
    try tab.goOn("/next");
    try tab.expect("kept kept kept", "`${document.cookie} ${localStorage.late} ${sessionStorage.late}`");
    try expectUnheard(tab, from, &.{ "Runtime.consoleAPICalled", "Page.javascriptDialogOpening", "Inspector.targetCrashed", "Target.attachedToTarget" });
}

const Way = enum { same_site, reload, history_step, another_site, of_a_frame };

/// `tab`, whose page is /plain and was another one of its site before, is taken `way`. The command's id.
fn take(tab: Tab, way: Way) !i64 {
    switch (way) {
        .same_site => return tab.tell("Page.navigate", .{ .url = try tab.format("{s}/next", .{tab.fx.origin}) }),
        .another_site => return tab.tell("Page.navigate", .{ .url = try elsewhere(tab, "/next") }),
        .reload => return tab.tell("Page.reload", .{}),
        else => unreachable,
    }
}

test "a page has its time for a navigation to its own site, for a reload and a history step, for a frame of it, and where another tab shares its thread" {
    for (events.forms) |own_processes| for (std.enums.values(Way)) |way| {
        errdefer std.debug.print("{t}, processes: {}\n", .{ way, own_processes });
        var fx: events.Fixture = .{ .own_processes = own_processes, .close_wait_ms = patience, .renderer_limit = 8 };
        try fx.start(.{}, &pages);
        defer fx.stop();
        const tab = Tab.first(&fx);
        try tab.go("/next");
        const beside = if (own_processes) try tab.opened("/plain", null) else null;
        try tab.goOn("/plain");
        const history = try tab.ok("Page.getNavigationHistory", .{});
        const last = cdp.at(history, "entries").?.array.items[@intCast(cdp.at(history, "currentIndex").?.integer - 1)];
        const frame = cdp.stringAt(cdp.at(try tab.ok("Page.getFrameTree", .{}), "frameTree.childFrames").?.array.items[0], "frame.id").?;
        if (way == .another_site) try tab.expect("true", "!!window.open('/next')");
        const process = if (own_processes) try fx.processOf(tab.target) else 0;
        _ = try standsIn(tab, "held(); navigator.sendBeacon('/finished')");
        limit(&fx, .{ .leave_ms = 1 });
        const from = fx.rec.log.items.len;
        const asked = switch (way) {
            .history_step => try tab.tell("Page.navigateToHistoryEntry", .{ .entryId = cdp.at(last, "id").?.integer }),
            .of_a_frame => try tab.tell("Page.navigate", .{ .url = try elsewhere(tab, "/next"), .frameId = frame }),
            else => try take(tab, way),
        };
        if (beside) |other| {
            // It was busy after this one, and has been left by now.
            fx.site.holdToo("/held-too");
            _ = try other.tell("Runtime.evaluate", .{ .expression = "held('/held-too')" });
            if (!fx.site.awaitAsked("/held-too")) return error.NeverStood;
            try other.goOn(try elsewhere(other, "/next"));
            try testing.expectEqual(process, try fx.processOf(tab.target));
        } else {
            // wall-clock: lower bound: a script was once stopped after a second, and load only lengthens the wait
            std.Io.sleep(testing.io, .fromMilliseconds(1500), .awake) catch {};
        }
        limit(&fx, .{});

        fx.site.letGo();
        if (!fx.site.awaitAsked("/finished")) return error.Stopped;
        _ = try tab.answerAt(asked);
        _ = try tab.hears("Page.frameNavigated", from, &.{});
        if (way != .of_a_frame and !fx.site.awaitAsked("/left")) return error.EndsWithoutItsEvents;
        if (own_processes) try testing.expectEqual(process, try fx.processOf(tab.target));
        try tab.expect(switch (way) {
            .reload, .of_a_frame => "plain",
            else => "next",
        }, "document.title");
    };
}

test "a page whose script never ends is left when its time is over, and ends" {
    for (events.forms) |own_processes| for ([_]Way{ .same_site, .reload, .another_site }) |way| for ([_]bool{ false, true }) |shares| {
        errdefer std.debug.print("{t}, processes: {}, shares: {}\n", .{ way, own_processes, shares });
        var fx: events.Fixture = .{ .own_processes = own_processes, .close_wait_ms = 1 };
        try fx.start(.{}, &pages);
        defer fx.stop();
        const tab = Tab.first(&fx);
        try tab.go("/plain");
        _ = try tab.ok("Runtime.enable", .{});
        if (shares) try tab.expect("true", "!!window.open('/next')");
        const all = processes(&fx);
        const from = fx.rec.log.items.len;
        _ = try tab.tell("Runtime.evaluate", .{ .expression = "console.log('begins'); for (;;) {}" });
        _ = try tab.hears("Runtime.consoleAPICalled", from, &.{});
        limit(&fx, .short);
        _ = try take(tab, way);
        _ = try tab.hears("Page.loadEventFired", from, &.{});
        try tab.expect(if (way == .reload) "plain" else "next", "document.title");
        try awaitProcesses(&fx, all);
        try expectUnheard(tab, from, &.{"Inspector.targetCrashed"});
    };
}

test "a navigation is over as its page comes, though that one never rests, and has no say in the time that it has for the next" {
    for (events.forms) |own_processes| {
        errdefer std.debug.print("processes: {}\n", .{own_processes});
        var fx: events.Fixture = .{ .own_processes = own_processes, .close_wait_ms = patience };
        try fx.start(.{}, &pages);
        defer fx.stop();
        defer fx.site.letGo();
        const tab = Tab.first(&fx);
        _ = try tab.ok("Page.enable", .{});
        const all = processes(&fx);
        fx.site.hold("/held");
        _ = try tab.tell("Page.navigate", .{ .url = try tab.format("{s}/stands", .{fx.origin}) });
        // Its script has stood since the page came.
        if (!fx.site.awaitAsked("/held")) return error.NeverStood;
        try testing.expectEqual(0, navigations(&fx));
        if (own_processes) {
            limit(&fx, .{ .busy_ms = 1 });
            try tab.goOn("/next");
            limit(&fx, .{});
            try tab.expect("next", "document.title");
        }
        fx.site.letGo();
        if (!fx.site.awaitAsked("/finished")) return error.Stopped;
        try awaitProcesses(&fx, all);
    }
}

test "a tab has one page at most that was left and goes on, however many were" {
    if (comptime !has_processes) return error.SkipZigTest;
    var fx: events.Fixture = .{ .own_processes = true, .close_wait_ms = 1, .renderer_limit = 32 };
    try fx.start(.{}, &pages);
    defer fx.stop();
    const tab = Tab.first(&fx);
    try tab.go("/plain");
    _ = try tab.ok("Runtime.enable", .{});
    const all = processes(&fx);
    for (0..10) |i| {
        const from = fx.rec.log.items.len;
        _ = try tab.tell("Runtime.evaluate", .{ .expression = "console.log('begins'); for (;;) {}" });
        _ = try tab.hears("Runtime.consoleAPICalled", from, &.{});
        limit(&fx, .{ .leave_ms = 1 });
        try tab.goOn(if (i % 2 == 0) try elsewhere(tab, "/plain") else "/plain");
        limit(&fx, .{});
        try awaitProcesses(&fx, all + 1);
    }
    // The last one is there still, and goes with the browser.
    try testing.expectEqual(all + 1, processes(&fx));
}

/// Stands before the first page's process, and has the browser hear late that the page's thread has come to a reload: with the page's request for it, which is on its
/// way by then, and behind that nothing for a while. The page hears nothing either between the reload and its request. But its questions go through, and the answers that it waits for.
const Gate = struct {
    /// The system's number of that process.
    process: i64 = 0,
    page: platform.PageChannel = undefined,
    browser: platform.PageChannel = undefined,
    /// It is what the next reload meets.
    holds: std.atomic.Value(bool) = .init(false),
    /// The page has asked for the page that is loaded again. The browser may hear of it. And of all that comes behind it.
    requested: std.Io.Event = .unset,
    opens: std.Io.Event = .unset,
    ends: std.Io.Event = .unset,
    threads: [2]?std.Thread = .{ null, null },
    /// For whom writes to the page, and for what waits until it has asked.
    lock: std.Io.Mutex = .init,
    waits: bool = false,
    for_page: std.ArrayList([]const u8) = .empty,

    /// (src/ipc/channel.zig `Header`.)
    const Header = extern struct { length: u32, service: u16, kind: u8, reserved: u8, call: u64 };

    fn stand(context: *anyopaque, process: platform.PageProcess) platform.PageProcess {
        const self: *Gate = @ptrCast(@alignCast(context));
        const pair = platform.newPageChannelPair() catch return process;
        self.process = process.id;
        self.page = process.channel;
        self.browser = pair[1];
        self.threads = .{ std.Thread.spawn(.{}, hear, .{self}) catch @panic("no thread"), std.Thread.spawn(.{}, speak, .{self}) catch @panic("no thread") };
        var its = process;
        its.channel = pair[0];
        return its;
    }

    /// The tab whose page is in that process: the one that the server has begun with.
    fn tab(self: *const Gate, fx: *events.Fixture) !Tab {
        const listed = try Tab.browser(fx).ok("Target.getTargets", .{});
        for (cdp.at(listed, "targetInfos").?.array.items) |info| {
            if (!std.mem.eql(u8, cdp.stringAt(info, "type").?, "page")) continue;
            const its: Tab = .{ .fx = fx, .target = cdp.stringAt(info, "targetId").? };
            if (try fx.processOf(its.target) == self.process) return its.another();
        }
        return error.NoSuchTab;
    }

    fn openAll(self: *Gate) void {
        self.holds.store(false, .release);
        self.tellPage();
        for ([_]*std.Io.Event{ &self.requested, &self.opens, &self.ends }) |event| event.set(testing.io);
    }

    /// Once both processes have let go of their ends.
    fn join(self: *Gate) void {
        for (self.threads) |thread| (thread orelse return).join();
        platform.pageChannelClose(self.page);
        platform.pageChannelClose(self.browser);
    }

    /// One message, whole.
    fn next(from: platform.PageChannel, arena: std.mem.Allocator) ?[]u8 {
        var header: Header = undefined;
        if (!readAll(from, std.mem.asBytes(&header))) return null;
        const all = arena.alloc(u8, @sizeOf(Header) + header.length) catch return null;
        @memcpy(all[0..@sizeOf(Header)], std.mem.asBytes(&header));
        return if (readAll(from, all[@sizeOf(Header)..])) all else null;
    }

    fn headerOf(all: []const u8) Header {
        return std.mem.bytesToValue(Header, all[0..@sizeOf(Header)]);
    }

    fn has(all: []const u8, service: ipc.Service, text: []const u8) bool {
        return headerOf(all).service == @backingInt(service) and std.mem.indexOf(u8, all, text) != null;
    }

    fn hear(self: *Gate) void {
        defer platform.pageChannelShutdown(self.page);
        var arena: std.heap.ArenaAllocator = .init(std.heap.c_allocator);
        defer arena.deinit();
        while (next(self.browser, arena.allocator())) |all| : (_ = arena.reset(.retain_capacity)) {
            std.Io.Threaded.mutexLockUncancelable(&self.lock);
            defer std.Io.Threaded.mutexUnlock(&self.lock);
            if (self.waits and headerOf(all).call == 0) {
                self.for_page.append(std.heap.c_allocator, std.heap.c_allocator.dupe(u8, all) catch return) catch return;
                continue;
            }
            if (!write(self.page, all)) return;
            if (self.holds.load(.acquire) and has(all, .devtools, "Page.reload")) self.waits = true;
        }
    }

    /// The page hears what it was to hear behind the reload.
    fn tellPage(self: *Gate) void {
        std.Io.Threaded.mutexLockUncancelable(&self.lock);
        defer std.Io.Threaded.mutexUnlock(&self.lock);
        self.waits = false;
        for (self.for_page.items) |all| {
            _ = write(self.page, all);
            std.heap.c_allocator.free(all);
        }
        self.for_page.clearAndFree(std.heap.c_allocator);
    }

    fn speak(self: *Gate) void {
        defer platform.pageChannelShutdown(self.browser);
        var arena: std.heap.ArenaAllocator = .init(std.heap.c_allocator);
        defer arena.deinit();
        var kept: std.ArrayList([]const u8) = .empty;
        while (next(self.page, arena.allocator())) |all| {
            if (kept.items.len == 0 and !(self.holds.load(.acquire) and isPassed(arena.allocator(), all))) {
                if (!write(self.browser, all)) return;
                _ = arena.reset(.retain_capacity);
                continue;
            }
            // (Its thread waits for the answer to a question, and would never come to the request.)
            if (headerOf(all).call != 0) {
                if (!write(self.browser, all)) return;
                continue;
            }
            kept.append(arena.allocator(), all) catch return;
            if (!isRequest(arena.allocator(), all)) continue;
            self.holds.store(false, .release);
            self.tellPage();
            self.requested.set(testing.io);
            self.opens.waitUncancelable(testing.io);
            for (kept.items) |one| if (!write(self.browser, one)) return;
            kept = .empty;
            _ = arena.reset(.retain_capacity);
            self.ends.waitUncancelable(testing.io);
        }
    }

    /// Whether it says that the page's thread has come to a navigation.
    fn isPassed(arena: std.mem.Allocator, all: []const u8) bool {
        if (!has(all, .devtools, "")) return false;
        const said = ipc.wire.decode(all[@sizeOf(Header)..], arena, messages.ToBrowser) catch return false;
        return said == .passed;
    }

    /// Whether it asks for the page that is loaded again. (Its icon is asked for with its address too.)
    fn isRequest(arena: std.mem.Allocator, all: []const u8) bool {
        if (!has(all, .network, "/posted")) return false;
        const said = ipc.wire.decode(all[@sizeOf(Header)..], arena, fetch.network.messages.FromPage) catch return false;
        return said == .start and std.mem.endsWith(u8, said.start.request.url, "/posted");
    }

    fn readAll(from: platform.PageChannel, into: []u8) bool {
        var at: usize = 0;
        while (at < into.len) {
            const got = platform.pageChannelRead(from, into[at..]) catch return false;
            if (got == 0) return false;
            at += got;
        }
        return true;
    }

    fn write(to: platform.PageChannel, bytes: []const u8) bool {
        return (platform.pageChannelWrite(to, .from(bytes), .empty, true) catch return false) == bytes.len;
    }
};

test "a server is asked once by a navigation, whichever comes first: the page to it, or the end of the page's time" {
    if (comptime !has_processes) return error.SkipZigTest;
    for ([_]bool{ true, false }) |page_comes_first| {
        errdefer std.debug.print("the page comes first: {}\n", .{page_comes_first});
        var gate: Gate = .{};
        var fx: events.Fixture = .{ .own_processes = true, .close_wait_ms = patience, .between = .{ .context = &gate, .stand = Gate.stand } };
        try fx.start(.{}, &pages);
        defer gate.join();
        defer fx.stop();
        // (The server's end reads all that the page has said.)
        defer gate.openAll();
        fx.site.tells = &.{};
        const tab = try gate.tab(&fx);
        try tab.go("/form");
        const all = processes(&fx);
        var from = fx.rec.log.items.len;
        try tab.run("document.forms[0].submit()");
        _ = try tab.hears("Page.loadEventFired", from, &.{});
        try tab.expect("posted", "document.title");

        from = fx.rec.log.items.len;
        if (!page_comes_first) {
            gate.holds.store(true, .release);
            limit(&fx, .{ .busy_ms = 1 });
        }
        _ = try tab.tell("Page.reload", .{});
        _ = try tab.hears("Page.loadEventFired", from, &.{});
        limit(&fx, .{});
        try tab.expect("posted", "document.title");
        try testing.expectEqual(page_comes_first, try fx.processOf(tab.target) == gate.process);
        // The old page has asked by now, and hears only then that it was left.
        if (!page_comes_first) gate.requested.waitUncancelable(testing.io);
        // The browser hears of its request now, and of nothing behind it until the site has been asked for something else.
        gate.opens.set(testing.io);
        try tab.goOn("/next");
        gate.openAll();
        try awaitProcesses(&fx, all);
        const asked = try fx.site.takeAsked(testing.allocator);
        defer testing.allocator.free(asked);
        errdefer std.debug.print("the site was asked for\n{s}", .{asked});
        // (A client's reload asks for the page that a form has made with a GET.)
        try testing.expectEqual(@as(usize, 1), std.mem.count(u8, asked, "/posted POST"));
        try testing.expectEqual(@as(usize, 2), std.mem.count(u8, asked, "/posted"));
    }
}

test "the workers of a page that was left go on with it, and their clients hear that they have gone" {
    if (comptime !has_processes) return error.SkipZigTest;
    var fx: events.Fixture = .{ .own_processes = true, .close_wait_ms = patience };
    try fx.start(.{}, &pages);
    defer fx.stop();
    const tab = Tab.first(&fx);
    try tab.go("/plain");
    _ = try tab.ok("Target.setAutoAttach", .{ .autoAttach = true, .waitForDebuggerOnStart = false, .flatten = true });
    const all = processes(&fx);
    const from = fx.rec.log.items.len;
    try tab.run("const worker = new Worker('/worker.js')");
    const session = cdp.stringAt(fx.rec.at(try tab.hears("Target.attachedToTarget", from, &.{})), "params.sessionId").?;
    _ = try standsIn(tab, "held(); navigator.sendBeacon('/finished')");
    limit(&fx, .{ .leave_ms = 1 });
    try tab.goOn(try elsewhere(tab, "/next"));
    _ = try tab.hears("Target.detachedFromTarget", from, &.{.{ .path = "params.sessionId", .equals = session }});
    testing.allocator.free(try fx.site.takeAsked(testing.allocator));
    if (!fx.site.awaitAsked("/tick")) return error.WorkerStopped;
    fx.site.letGo();
    if (!fx.site.awaitAsked("/finished")) return error.Stopped;
    try awaitProcesses(&fx, all);
}

test "a page that was left and the tab's next page of its site have one session storage" {
    if (comptime !has_processes) return error.SkipZigTest;
    var fx: events.Fixture = .{ .own_processes = true, .close_wait_ms = patience };
    try fx.start(.{}, &pages);
    defer fx.stop();
    const tab = Tab.first(&fx);
    try tab.go("/plain");
    try tab.run("sessionStorage.early = 1");
    _ = try standsIn(tab, "held(); sessionStorage.late = sessionStorage.early + ' and late'");
    limit(&fx, .{ .busy_ms = 1 });
    const from = fx.rec.log.items.len;
    _ = try tab.tell("Page.reload", .{});
    _ = try tab.hears("Page.loadEventFired", from, &.{});
    try tab.expect("1 undefined", "`${sessionStorage.early} ${sessionStorage.late}`");
    try tab.run("sessionStorage.early = 2");
    fx.site.letGo();
    const waiting: give_up.Deadline = .default();
    while (waiting.on("what the old page has written")) if (!std.mem.eql(u8, try tab.says("sessionStorage.late"), "undefined")) break;
    try tab.expect("2 and late", "sessionStorage.late");
}

test "the last of two navigations is where the tab goes, and both are answered" {
    if (comptime !has_processes) return error.SkipZigTest;
    var fx: events.Fixture = .{ .own_processes = true, .close_wait_ms = patience };
    try fx.start(.{}, &pages);
    defer fx.stop();
    const tab = Tab.first(&fx);
    try tab.go("/plain");
    _ = try standsIn(tab, "held(); navigator.sendBeacon('/finished')");
    limit(&fx, .{ .leave_ms = 1 });
    const first = try take(tab, .same_site);
    try tab.goOn(try elsewhere(tab, "/plain"));
    _ = try tab.answerAt(first);
    try tab.expect("localhost plain", "`${location.hostname} ${document.title}`");
    fx.site.letGo();
    if (!fx.site.awaitAsked("/finished")) return error.Stopped;
}

test "what a client has asked of a busy page for the next one holds there, when the tab goes on without it" {
    if (comptime !has_processes) return error.SkipZigTest;
    var fx: events.Fixture = .{ .own_processes = true, .close_wait_ms = patience };
    try fx.start(.{}, &pages);
    defer fx.stop();
    const tab = Tab.first(&fx);
    try tab.go("/plain");
    _ = try standsIn(tab, "held()");
    limit(&fx, .{ .leave_ms = 1 });
    const given = try tab.tell("Page.addScriptToEvaluateOnNewDocument", .{ .source = "window.given = 'there'" });
    const evaluated = try tab.tell("Runtime.evaluate", .{ .expression = "1" });
    try tab.goOn(try elsewhere(tab, "/next"));
    try tab.expect("there", "window.given");
    try testing.expect(cdp.stringAt(fx.rec.at(try tab.answerAt(given)), "result.identifier") != null);
    // A script is that page's alone.
    try testing.expectEqualStrings("Inspected target navigated or closed", cdp.stringAt(fx.rec.at(try tab.answerAt(evaluated)), "error.message").?);
    fx.site.letGo();
}

test "a browser context whose tab has left a page that never ends is disposed of" {
    if (comptime !has_processes) return error.SkipZigTest;
    var fx: events.Fixture = .{ .own_processes = true, .renderer_limit = 8 };
    try fx.start(.{}, &pages);
    defer fx.stop();
    const browser = Tab.browser(&fx);
    const all = processes(&fx);
    const context = cdp.stringAt(try browser.ok("Target.createBrowserContext", .{}), "browserContextId").?;
    const tab = try Tab.first(&fx).opened("/plain", context);
    _ = try tab.ok("Runtime.enable", .{});
    const from = fx.rec.log.items.len;
    _ = try tab.tell("Runtime.evaluate", .{ .expression = "console.log('begins'); for (;;) {}" });
    _ = try tab.hears("Runtime.consoleAPICalled", from, &.{});
    limit(&fx, .{ .leave_ms = 1 });
    try tab.goOn(try elsewhere(tab, "/next"));
    limit(&fx, .{});
    try testing.expectEqual(all + 2, processes(&fx));
    _ = try browser.ok("Target.disposeBrowserContext", .{ .browserContextId = context });
    try awaitProcesses(&fx, all);
}
