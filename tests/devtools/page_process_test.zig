//! A page in a process of its own (GitHub #691, docs/research/a-process-for-each-page.md),
//! as a DevTools client sees it: it navigates, its scripts run, and when its process is killed the
//! page next to it, the client's connection and the browser go on.
//!
//! The pages' processes are this very test program, started again
//! (tests/test_runner/runner.zig `bePageProcess`): what crosses is what crosses in
//! crane.

const std = @import("std");
const testing = std.testing;
const browser = @import("browser");
const devtools = @import("devtools");
const platform = @import("platform");
const NetworkContext = @import("fetch").network.NetworkContext;
const give_up = @import("give_up");
const page_ways = @import("page_ways.zig");
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");

const Parsed = std.json.Parsed(std.json.Value);
/// Who asks the server for the processes of a site's workers (html's worker_processes.zig, by way of what the browser has for each page's process).
const WorkerProcesses = std.meta.Child(@FieldType(std.meta.Child(@FieldType(browser.shared_state.Relays, "shared_workers")), "processes"));

/// Before an expression: it is asked once the document is there, whole. (A closing parenthesis ends it.)
const loaded = "new Promise((r) => { const look = () => document.readyState === 'complete' && location.href !== 'about:blank' ? r() : setTimeout(look, 1); look(); }).then(() => ";

/// A server whose renderers are processes, and a client.
const Fixture = struct {
    allocator: std.mem.Allocator,
    profile: *browser.Profile,
    server: *devtools.Server,
    client: *cdp.Client,

    fn start(allocator: std.mem.Allocator) !*Fixture {
        return startWith(allocator, .{});
    }

    fn startWith(allocator: std.mem.Allocator, program: devtools.remote_renderer.Program) !*Fixture {
        return startLimited(allocator, program, 8);
    }

    fn startLimited(allocator: std.mem.Allocator, program: devtools.remote_renderer.Program, most: u32) !*Fixture {
        return startOn(allocator, program, most, null);
    }

    /// On the profile directory `profile_dir`.
    fn startIn(allocator: std.mem.Allocator, profile_dir: []const u8) !*Fixture {
        return startOn(allocator, .{}, 8, profile_dir);
    }

    fn startOn(allocator: std.mem.Allocator, program: devtools.remote_renderer.Program, most: u32, profile_dir: ?[]const u8) !*Fixture {
        const self = try allocator.create(Fixture);
        errdefer allocator.destroy(self);
        // (A host that is short of memory for a moment takes no process away from a test.)
        const profile = try browser.Profile.create(allocator, .{ .profile_dir = profile_dir, .watches_memory = false });
        errdefer profile.release();
        const server = try devtools.Server.start(allocator, page_ways.patient(.{ .port = 0, .page_processes = program, .default_profile = profile, .renderer_limit = most }));
        errdefer server.stop();
        self.* = .{ .allocator = allocator, .profile = profile, .server = server, .client = undefined };
        self.client = try self.connect();
        return self;
    }

    fn connect(self: *Fixture) !*cdp.Client {
        var path_buffer: [96]u8 = undefined;
        const path = try std.fmt.bufPrint(&path_buffer, "/devtools/browser/{s}", .{self.server.browser_id.slice()});
        const client = try cdp.Client.openWebSocket(self.allocator, self.server.port, path, null);
        errdefer client.close();
        if (client.upgrade_status != 101) return error.UpgradeRefused;
        return client;
    }

    /// The number of the process that waits ready, as soon as one does.
    fn waitsReady(self: *Fixture) !i64 {
        const waiting: give_up.Deadline = .default();
        while (true) {
            if (try Look.at(self.server, .ready)) |ready| return ready;
            if (!waiting.on("a process that waits ready")) return error.NoneReady;
        }
    }

    /// The process that waits ready, as soon as one does. The caller lets go of it.
    fn heldReady(self: *Fixture) !Waiting {
        const until: give_up.Deadline = .default();
        while (true) {
            if (try Waiting.of(self.server)) |its| return its;
            if (!until.on("a process that waits ready")) return error.NoneReady;
        }
    }

    /// One that nobody has asked for a copy yet, where processes are copied: one that gave none stays until the next tab is asked for.
    fn waitsUnasked(self: *Fixture) !Waiting {
        while (true) {
            const its = try self.heldReady();
            const copier = its.copier orelse return its;
            if (!copier.is_over.load(.acquire)) return its;
            its.release();
            (try Tab.open(self.client, self.allocator)).deinit();
        }
    }

    /// Every page answers: what the processes had to say of their start has been heard, that of the tab
    /// which the server starts with as well.
    fn pagesAnswer(self: *Fixture) !void {
        const listed = try send(self.client, "Target.getTargets", "{}", "");
        defer listed.deinit();
        for (cdp.at(listed.value, "result.targetInfos").?.array.items) |info| {
            if (!std.mem.eql(u8, cdp.stringAt(info, "type").?, "page")) continue;
            const session = try attach(self.client, self.allocator, cdp.stringAt(info, "targetId").?);
            defer self.allocator.free(session);
            (try send(self.client, "Runtime.evaluate", "{\"expression\":\"1\"}", session)).deinit();
        }
    }

    fn stop(self: *Fixture) void {
        self.client.close();
        self.server.stop();
        self.profile.release();
        self.allocator.destroy(self);
    }
};

/// `method`'s answer, OWNED; a CDP error fails the test, printed.
fn send(client: *cdp.Client, method: []const u8, params: []const u8, session: []const u8) !Parsed {
    const answer = try client.call(method, params, session);
    errdefer answer.deinit();
    if (cdp.at(answer.value, "error")) |err| {
        std.debug.print("{s} failed: {f}\n", .{ method, std.json.fmt(err, .{}) });
        return error.CommandFailed;
    }
    return answer;
}

/// A tab, and a session on it. OWNED.
const Tab = struct {
    allocator: std.mem.Allocator,
    target: []u8,
    session: []u8,

    fn open(client: *cdp.Client, allocator: std.mem.Allocator) !Tab {
        return openIn(client, allocator, "{\"url\":\"about:blank\"}");
    }

    fn openIn(client: *cdp.Client, allocator: std.mem.Allocator, params: []const u8) !Tab {
        const made = try send(client, "Target.createTarget", params, "");
        defer made.deinit();
        const target = try allocator.dupe(u8, cdp.stringAt(made.value, "result.targetId").?);
        errdefer allocator.free(target);
        return .{ .allocator = allocator, .target = target, .session = try attach(client, allocator, target) };
    }

    /// The tab that the server starts with.
    fn first(client: *cdp.Client, allocator: std.mem.Allocator) !Tab {
        const listed = try send(client, "Target.getTargets", "{}", "");
        defer listed.deinit();
        for (cdp.at(listed.value, "result.targetInfos").?.array.items) |info| {
            if (!std.mem.eql(u8, cdp.stringAt(info, "type").?, "page")) continue;
            const target = try allocator.dupe(u8, cdp.stringAt(info, "targetId").?);
            errdefer allocator.free(target);
            return .{ .allocator = allocator, .target = target, .session = try attach(client, allocator, target) };
        }
        return error.NoTab;
    }

    fn deinit(self: Tab) void {
        self.allocator.free(self.target);
        self.allocator.free(self.session);
    }

    fn navigate(self: Tab, client: *cdp.Client, url: []const u8) !void {
        const params = try std.fmt.allocPrint(self.allocator, "{{\"url\":{f}}}", .{std.json.fmt(url, .{})});
        defer self.allocator.free(params);
        (try send(client, "Page.navigate", params, self.session)).deinit();
    }

    /// A command whose answer nobody waits for here: the page stands in it.
    fn commandText(self: Tab, buffer: []u8, id: i64, method: []const u8, params: []const u8) ![]const u8 {
        return std.fmt.bufPrint(buffer, "{{\"id\":{d},\"method\":\"{s}\",\"params\":{s},\"sessionId\":\"{s}\"}}", .{ id, method, params, self.session });
    }

    fn navigateIn(self: Tab, client: *cdp.Client, site: *events.Site, path: []const u8) !void {
        const url = try std.fmt.allocPrint(self.allocator, "http://127.0.0.1:{d}{s}", .{ site.listener.port(), path });
        defer self.allocator.free(url);
        return self.navigate(client, url);
    }

    /// The answer to the evaluation of `expression`, whose value is a promise or not. OWNED.
    fn evaluate(self: Tab, client: *cdp.Client, expression: []const u8) !Parsed {
        const params = try std.fmt.allocPrint(self.allocator, "{{\"expression\":{f},\"returnByValue\":true,\"awaitPromise\":true}}", .{std.json.fmt(expression, .{})});
        defer self.allocator.free(params);
        return send(client, "Runtime.evaluate", params, self.session);
    }

    /// `expression`'s value is the text `expected`.
    fn expect(self: Tab, client: *cdp.Client, expression: []const u8, expected: []const u8) !void {
        const answer = try self.evaluate(client, expression);
        defer answer.deinit();
        try testing.expectEqualStrings(expected, cdp.stringAt(answer.value, "result.result.value") orelse "");
    }
};

fn attach(client: *cdp.Client, allocator: std.mem.Allocator, target: []const u8) ![]u8 {
    var buffer: [160]u8 = undefined;
    const attached = try send(client, "Target.attachToTarget", try std.fmt.bufPrint(&buffer, "{{\"targetId\":\"{s}\",\"flatten\":true}}", .{target}), "");
    defer attached.deinit();
    return allocator.dupe(u8, cdp.stringAt(attached.value, "result.sessionId") orelse return error.NotAttached);
}

/// What the devtools thread finds in the server's lists, which are its own to read: the system's number of a process.
const Look = struct {
    /// A tab's page, by its target; the shared workers of the only site that has some; the one that waits for the next tab. Or how many
    /// messages the browser has said to a tab's page, or how often it was woken by one; or 1 as long as a tab is still to be made there.
    of: Of,
    found: ?i64 = null,
    is_over: std.Io.Event = .unset,

    const Of = union(enum) { page: []const u8, workers, ready, rests, said_to: []const u8, read_of: []const u8, is_pending: []const u8 };

    const Task = struct {
        look: *Look,

        pub fn run(self: *const Task, server: *devtools.Server) void {
            const look = self.look;
            look.found = switch (look.of) {
                .page => |target| for (server.target_list.items) |t| {
                    if (t.type == .page and t.id.eql(target)) break t.context.side.remote.?.processId();
                } else null,
                .workers => for (server.contexts.items) |c| {
                    if (c.workers != 0 and !c.disposed) break c.side.remote.?.processId();
                } else null,
                .ready => if (server.ready) |ready| ready.process.runs else null,
                .rests => @intCast(server.ready_rests),
                .said_to => |target| for (server.target_list.items) |t| {
                    if (t.type == .page and t.id.eql(target)) break @intCast(t.context.side.remote.?.channel.sent.load(.monotonic));
                } else null,
                .read_of => |target| for (server.target_list.items) |t| {
                    if (t.type == .page and t.id.eql(target)) break @intCast(t.context.side.remote.?.channel.reads.load(.monotonic));
                } else null,
                .is_pending => |target| for (server.target_list.items) |t| {
                    if (t.type == .page and t.id.eql(target)) break @intFromBool(t.pending != null);
                } else null,
            };
            look.is_over.set(testing.io);
        }
    };

    fn at(server: *devtools.Server, of: Of) !?i64 {
        var look: Look = .{ .of = of };
        if (!server.postTask(Task, .{ .look = &look })) return error.OutOfMemory;
        look.is_over.waitUncancelable(testing.io);
        return look.found;
    }
};

/// The process that waits for the next tab. The devtools thread lets go of it whenever it likes - of one that gives no copy as the next one
/// is to be started - so a test has references of its own to whatever it reads of it.
const Waiting = struct {
    id: i64,
    channel: @FieldType(devtools.remote_renderer.Started, "channel"),
    copier: ?*devtools.remote_renderer.Copier,

    const Task = struct {
        found: *?Waiting,
        is_over: *std.Io.Event,

        pub fn run(self: *const Task, server: *devtools.Server) void {
            if (server.ready) |ready| self.found.* = .{ .id = ready.process.runs, .channel = ready.channel.retain(), .copier = if (ready.copier) |copier| copier.retain() else null };
            self.is_over.set(testing.io);
        }
    };

    /// Null: none waits.
    fn of(server: *devtools.Server) !?Waiting {
        var found: ?Waiting = null;
        var is_over: std.Io.Event = .unset;
        if (!server.postTask(Task, .{ .found = &found, .is_over = &is_over })) return error.OutOfMemory;
        is_over.waitUncancelable(testing.io);
        return found;
    }

    fn release(self: Waiting) void {
        if (self.copier) |copier| copier.release();
        self.channel.release();
    }
};

fn processOf(server: *devtools.Server, target: []const u8) !i64 {
    return (try Look.at(server, .{ .page = target })) orelse error.NoTarget;
}

test "a page in a process of its own: it navigates, its script runs, and it lies in another process than the next page" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    const fixture = try Fixture.start(testing.allocator);
    defer fixture.stop();
    const one = try Tab.open(fixture.client, testing.allocator);
    defer one.deinit();
    const other = try Tab.open(fixture.client, testing.allocator);
    defer other.deinit();
    try one.navigate(fixture.client, "data:text/html,<title>one</title><body><script>document.body.textContent = 6 * 7</script>");
    try one.expect(fixture.client, "new Promise((r) => { const look = () => document.readyState === 'complete' ? r(document.title + ' ' + document.body.textContent) : setTimeout(look, 1); look(); })", "one 42");
    try other.expect(fixture.client, "location.href", "about:blank");
    try testing.expect(try processOf(fixture.server, one.target) != try processOf(fixture.server, other.target));
}

test "a page's texts that hold half of a surrogate pair reach its client as they are, and its process goes on" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    const allocator = testing.allocator;
    const site = try events.Site.start(allocator, &.{ .{ "/page", "<!doctype html><title>page</title><p>text", "" }, .{ "/x", "x", "" } });
    defer site.stop();
    const fixture = try Fixture.start(allocator);
    defer fixture.stop();
    const client = fixture.client;
    const tab = try Tab.open(client, allocator);
    defer tab.deinit();
    try tab.navigateIn(client, site, "/page");
    try tab.expect(client, loaded ++ "document.title)", "page");
    // (No JSON reader of ours has a text for such a half: the messages are read as they stand.)
    const texts =
        \\(() => {
        \\  const half = '\ud800', add = (name, more) => document.body.appendChild(Object.assign(document.createElement(name), more));
        \\  document.title = 'title ' + half; document.body.setAttribute('class', half); document.body.append(half, new Comment(half));
        \\  add('style', { textContent: `.x::before { content: "${half}" }` }); add('script', { textContent: `// ${half}\n//# sourceURL=${half}` }); add('input', { value: half, placeholder: half });
        \\  console.log(half, { [half]: half }); console.error(new Error(half)); history.pushState(half, half, '#' + half); localStorage[half] = half; fetch('/x?' + half);
        \\  return 'half ' + half;
        \\})()
    ;
    const evaluated = try std.fmt.allocPrint(allocator, "{{\"returnByValue\":true,\"expression\":{f}}}", .{std.json.fmt(texts, .{})});
    defer allocator.free(evaluated);
    const commands = [_]struct { []const u8, []const u8 }{
        .{ "Page.enable", "{}" },
        .{ "Runtime.enable", "{}" },
        .{ "Log.enable", "{}" },
        .{ "Network.enable", "{}" },
        .{ "DOM.enable", "{}" },
        .{ "CSS.enable", "{}" },
        .{ "Debugger.enable", "{}" },
        .{ "Runtime.evaluate", evaluated },
        .{ "DOM.getDocument", "{\"depth\":-1}" },
        .{ "DOMSnapshot.captureSnapshot", "{\"computedStyles\":[\"content\"]}" },
        .{ "Accessibility.getFullAXTree", "{}" },
        .{ "Page.getNavigationHistory", "{}" },
        // Behind this one, the page that comes again.
        .{ "Page.reload", "{}" },
        .{ "Runtime.evaluate", "{\"expression\":\"Object.keys(localStorage)[0] + history.state\"}" },
    };
    const last = commands.len - 1;
    for (commands[0..last], 5000..) |command, id| {
        const text = try std.fmt.allocPrint(allocator, "{{\"id\":{d},\"method\":\"{s}\",\"params\":{s},\"sessionId\":\"{s}\"}}", .{ id, command[0], command[1], tab.session });
        defer allocator.free(text);
        try client.sendText(text);
    }
    var answers: usize = 0;
    var halves: usize = 0;
    while (answers < commands.len) {
        const text = (try client.receive()) orelse return error.ConnectionClosed;
        defer allocator.free(text);
        try testing.expect(std.unicode.utf8ValidateSlice(text));
        if (std.ascii.findIgnoreCase(text, "\\ud800") != null) halves += 1;
        if (std.mem.indexOf(u8, text, "targetCrashed") != null) return error.PageEnded;
        if (std.mem.startsWith(u8, text, "{\"method\":\"Page.loadEventFired\"")) {
            var again: [200]u8 = undefined;
            try client.sendText(try tab.commandText(&again, 5000 + last, commands[last][0], commands[last][1]));
        }
        if (!std.mem.startsWith(u8, text, "{\"id\":50")) continue;
        answers += 1;
        if (std.mem.indexOf(u8, text, "\"error\":") != null or std.mem.indexOf(u8, text, "exceptionDetails") != null) {
            std.debug.print("{s}\n", .{text[0..@min(text.len, 600)]});
            return error.CommandFailed;
        }
    }
    try testing.expect(halves > 6);
    // What the browser holds of it says it too.
    try client.sendText("{\"id\":6000,\"method\":\"Target.getTargets\"}");
    while (true) {
        const text = (try client.receive()) orelse return error.ConnectionClosed;
        defer allocator.free(text);
        try testing.expect(std.unicode.utf8ValidateSlice(text) and std.mem.indexOf(u8, text, "targetCrashed") == null);
        if (!std.mem.startsWith(u8, text, "{\"id\":6000")) continue;
        try testing.expect(std.ascii.findIgnoreCase(text, "/page#") != null);
        break;
    }
}

test "pages in two processes have the browser's cookies and its network" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    const allocator = testing.allocator;
    const site = try events.Site.start(allocator, &.{
        .{ "/set", "set", "Set-Cookie: sid=secret; HttpOnly\r\nSet-Cookie: seen=1\r\n" },
        .{ "/echo", events.echo, "Content-Type: text/plain\r\n" },
    });
    defer site.stop();
    const fixture = try Fixture.start(allocator);
    defer fixture.stop();
    const one = try Tab.open(fixture.client, allocator);
    defer one.deinit();
    const other = try Tab.open(fixture.client, allocator);
    defer other.deinit();
    try testing.expect(try processOf(fixture.server, one.target) != try processOf(fixture.server, other.target));

    // What one page's response set, script sees but for the HttpOnly one, and the other page sends.
    try one.navigateIn(fixture.client, site, "/set");
    try one.expect(fixture.client, loaded ++ "document.cookie)", "seen=1");
    try other.navigateIn(fixture.client, site, "/echo");
    try other.expect(fixture.client, loaded ++ "/^Cookie: (.*)$/m.exec(document.body.textContent)[1])", "sid=secret; seen=1");

    // A client hears of the cookies that went and of those that came, which no page's process has.
    (try send(fixture.client, "Network.enable", "{}", one.session)).deinit();
    try one.navigateIn(fixture.client, site, "/set");
    var id_buffer: [64]u8 = undefined;
    const request: cdp.Client.RequestMatch = .{ .request_id = try fixture.client.requestIdFor("/set", &id_buffer) };
    const sent = try fixture.client.waitNetworkEventFor("Network.requestWillBeSentExtraInfo", request);
    defer sent.deinit();
    try testing.expectEqualStrings("sid=secret; seen=1", cdp.stringAt(sent.value, "params.headers.Cookie").?);
    const answered = try fixture.client.waitNetworkEventFor("Network.responseReceivedExtraInfo", request);
    defer answered.deinit();
    try testing.expectEqualStrings("sid=secret; HttpOnly\nseen=1", cdp.stringAt(answered.value, "params.headers.Set-Cookie").?);
    (try send(fixture.client, "Network.disable", "{}", one.session)).deinit();

    // One page hears what the other sets.
    try other.expect(fixture.client, "globalThis.heard = new Promise((r) => { cookieStore.onchange = (e) => r(e.changed.map((c) => c.name + '=' + c.value).join()); }), 'hears'", "hears");
    try one.expect(fixture.client, "document.cookie = 'late=2', document.cookie", "seen=1; late=2");
    try other.expect(fixture.client, "heard", "late=2");

    // What a page changes itself it hears of before the promise of that is kept.
    try one.expect(fixture.client, "(async () => { const heard = []; const hear = (e) => heard.push(...e.changed.map((c) => '+' + c.name), ...e.deleted.map((c) => '-' + c.name)); cookieStore.addEventListener('change', hear); let i = 0; for (; i < 30; i++) { await cookieStore.set('k' + i, '1'); if (heard.join() !== '+k' + i) break; heard.length = 0; await cookieStore.delete('k' + i); if (heard.join() !== '-k' + i) break; heard.length = 0; } cookieStore.removeEventListener('change', hear); return i + ' ' + heard.join(); })()", "30 ");

    // A client of either page is told of every cookie: by the browser, for the URLs that the page's
    // process says are its.
    for ([_][]const u8{ "Network.getCookies", "Network.getAllCookies" }) |method| {
        const answer = try send(fixture.client, method, "{}", other.session);
        defer answer.deinit();
        const cookies = cdp.at(answer.value, "result.cookies").?.array.items;
        try testing.expectEqual(3, cookies.len);
        try testing.expectEqualStrings("sid", cdp.stringAt(cookies[0], "name").?);
        try testing.expectEqualStrings("secret", cdp.stringAt(cookies[0], "value").?);
    }

    // An answer that a client makes sets cookies as a server's does, one that script may not see too.
    (try send(fixture.client, "Fetch.enable", "{\"patterns\":[{\"urlPattern\":\"*/made\"}]}", one.session)).deinit();
    var command_buffer: [256]u8 = undefined;
    try fixture.client.sendText(try one.commandText(&command_buffer, 9001, "Runtime.evaluate", "{\"expression\":\"globalThis.made = fetch('/made').then((r) => r.text())\"}"));
    const paused = try fixture.client.waitEventOn("Fetch.requestPaused", one.session);
    defer paused.deinit();
    const fulfilled = try std.fmt.allocPrint(allocator, "{{\"requestId\":\"{s}\",\"responseCode\":200,\"responseHeaders\":[{{\"name\":\"Set-Cookie\",\"value\":\"made=1; HttpOnly\"}},{{\"name\":\"set-cookie\",\"value\":\"open=1\"}}],\"body\":\"b2s=\"}}", .{cdp.stringAt(paused.value, "params.requestId").?});
    defer allocator.free(fulfilled);
    (try send(fixture.client, "Fetch.fulfillRequest", fulfilled, one.session)).deinit();
    try one.expect(fixture.client, "made", "ok");
    try one.expect(fixture.client, "document.cookie", "seen=1; late=2; open=1");
    try other.navigateIn(fixture.client, site, "/echo");
    try other.expect(fixture.client, loaded ++ "/^Cookie: (.*)$/m.exec(document.body.textContent)[1])", "sid=secret; seen=1; late=2; made=1; open=1");
}

test "a client that holds a page's request is told of the browser's cookies, and what it gives back goes out with them" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    const allocator = testing.allocator;
    const site = try events.Site.start(allocator, &.{
        .{ "/set", "set", "Set-Cookie: sid=secret; HttpOnly\r\n" },
        .{ "/echo", events.echo, "Content-Type: text/plain\r\n" },
    });
    defer site.stop();
    const fixture = try Fixture.start(allocator);
    defer fixture.stop();
    const other: Tab = try .open(fixture.client, allocator);
    defer other.deinit();
    for ([_][]const u8{ "none", "sid=secret" }) |expected| {
        const one: Tab = try .open(fixture.client, allocator);
        defer one.deinit();
        (try send(fixture.client, "Fetch.enable", "{\"patterns\":[{\"urlPattern\":\"*/echo\"}]}", one.session)).deinit();
        const url = try std.fmt.allocPrint(allocator, "{{\"url\":\"http://127.0.0.1:{d}/echo\"}}", .{site.listener.port()});
        defer allocator.free(url);
        var buffer: [512]u8 = undefined;
        try fixture.client.sendText(try one.commandText(&buffer, 7000, "Page.navigate", url));
        const paused = try fixture.client.waitEvent("Fetch.requestPaused");
        defer paused.deinit();
        const headers = cdp.at(paused.value, "params.request.headers").?.object;
        try testing.expectEqualStrings(expected, if (headers.get("Cookie")) |value| value.string else "none");
        // Playwright's and Puppeteer's users give back what they were told, and one more.
        var text: std.Io.Writer.Allocating = .init(allocator);
        defer text.deinit();
        try text.writer.print("{{\"requestId\":\"{s}\",\"headers\":[{{\"name\":\"X-Own\",\"value\":\"1\"}}", .{cdp.stringAt(paused.value, "params.requestId").?});
        for (headers.keys(), headers.values()) |name, value| try text.writer.print(",{f}", .{std.json.fmt(.{ .name = name, .value = value.string }, .{})});
        try text.writer.writeAll("]}");
        (try send(fixture.client, "Fetch.continueRequest", text.written(), one.session)).deinit();
        (try send(fixture.client, "Fetch.disable", "{}", one.session)).deinit();
        try one.expect(fixture.client, loaded ++ "/^X-Own: 1$/im.test(document.body.textContent) && (/^Cookie: ?(.*)$/im.exec(document.body.textContent)?.[1] ?? 'none'))", expected);
        try other.navigateIn(fixture.client, site, "/set");
    }
}

test "two pages of a site in two processes have one localStorage, and hear each other's writes" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    const allocator = testing.allocator;
    const site = try events.Site.start(allocator, &.{ .{ "/one", "one", "" }, .{ "/two", "two", "" } });
    defer site.stop();
    const fixture = try Fixture.start(allocator);
    defer fixture.stop();
    const one = try Tab.open(fixture.client, allocator);
    defer one.deinit();
    const other = try Tab.open(fixture.client, allocator);
    defer other.deinit();
    try testing.expect(try processOf(fixture.server, one.target) != try processOf(fixture.server, other.target));
    try one.navigateIn(fixture.client, site, "/one");
    try one.expect(fixture.client, loaded ++ "(localStorage.setItem('a', 1), localStorage.b = 2, localStorage.length + ''))", "2");
    // Its script has not read localStorage, and hears.
    try other.navigateIn(fixture.client, site, "/two");
    try other.expect(fixture.client, loaded ++ "(globalThis.heard = [], onstorage = (e) => heard.push(`${e.key}: ${e.oldValue} to ${e.newValue} by ${new URL(e.url).pathname}`), 'hears'))", "hears");
    try one.expect(fixture.client, "localStorage.setItem('a', 3), localStorage.removeItem('b'), localStorage.length + ''", "1");
    const all_heard = "new Promise((r) => { const look = () => heard.length >= 2 ? r(heard.join('; ')) : setTimeout(look, 1); look(); })";
    try other.expect(fixture.client, all_heard, "a: 1 to 3 by /one; b: 2 to null by /one");
    try other.expect(fixture.client, "localStorage.a + ' ' + localStorage.length", "3 1");
    // And the other way, a page that has left for another site and is back again too.
    try one.navigate(fixture.client, "data:text/html,<p>elsewhere");
    try one.expect(fixture.client, loaded ++ "'there')", "there");
    try other.expect(fixture.client, "localStorage.clear(), localStorage.c = 'later'", "later");
    try one.navigateIn(fixture.client, site, "/one");
    try one.expect(fixture.client, loaded ++ "Object.entries(localStorage).join())", "c,later");
    // What a page has written before it answers is there for whoever hears the answer, however long its task goes on after that.
    try one.expect(fixture.client, "new Promise((r) => setTimeout(() => { localStorage.mark = 'now'; r('written');" ++
        " const later = (n) => queueMicrotask(() => { if (n) return later(n - 1); let sum = 0; for (let i = 0; i < 4e8; i++) sum ^= i; globalThis.sum = sum; }); later(8); }))", "written");
    try other.expect(fixture.client, "localStorage.mark", "now");
}

test "two pages work at the same time: a script of each waits, without an end, for what the script of the other does next" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    const allocator = testing.allocator;
    const site = try events.Site.start(allocator, &.{ .{ "/one", "one", "" }, .{ "/two", "two", "" } });
    defer site.stop();
    const fixture = try Fixture.start(allocator);
    defer fixture.stop();
    const one = try Tab.open(fixture.client, allocator);
    defer one.deinit();
    const other = try Tab.open(fixture.client, allocator);
    defer other.deinit();
    try one.navigateIn(fixture.client, site, "/one");
    try one.expect(fixture.client, loaded ++ "(document.cookie = 'turn=one'))", "turn=one");
    try other.navigateIn(fixture.client, site, "/two");
    try other.expect(fixture.client, loaded ++ "document.cookie)", "turn=one");
    // (Two pages of one thread would stand in the first of the two scripts for ever.)
    const ones = "for (let i = 0; i < 100; i++) { while (document.cookie !== 'turn=one'); document.cookie = 'turn=two' } 'done'";
    var buffer: [400]u8 = undefined;
    try fixture.client.sendText(try one.commandText(&buffer, 9001, "Runtime.evaluate", "{\"expression\":\"" ++ ones ++ "\"}"));
    try other.expect(fixture.client, "for (let i = 0; i < 100; i++) { while (document.cookie !== 'turn=two'); document.cookie = 'turn=one' } 'done'", "done");
    const answer = try fixture.client.answerTo(9001);
    defer answer.deinit();
    try testing.expectEqualStrings("done", cdp.stringAt(answer.value, "result.result.value") orelse "");
}

test "a BroadcastChannel reaches a page in another process, after what was stored before it" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    const allocator = testing.allocator;
    const site = try events.Site.start(allocator, &.{.{ "/", "page", "" }});
    defer site.stop();
    const fixture = try Fixture.start(allocator);
    defer fixture.stop();
    const one: Tab = try .open(fixture.client, allocator);
    defer one.deinit();
    const two: Tab = try .open(fixture.client, allocator);
    defer two.deinit();
    try testing.expect(try processOf(fixture.server, one.target) != try processOf(fixture.server, two.target));
    for ([_]Tab{ one, two }) |tab| {
        try tab.navigateIn(fixture.client, site, "/");
        try tab.expect(fixture.client, loaded ++ "(globalThis.news = new BroadcastChannel('news'), globalThis.heard = new Promise((r) => { news.onmessage = r; }), 'open'))", "open");
    }
    try one.expect(fixture.client, "(localStorage.edition = '7', news.postMessage({ at: new Map([['page', 3]]), cover: new Blob(['ink'], { type: 'image/x' }) }), 'said')", "said");
    try two.expect(fixture.client, "heard.then(async (e) => [e.origin === origin, e.data.at.get('page'), e.data.cover.type, await e.data.cover.text(), localStorage.edition].join())", "true,3,image/x,ink,7");
    // The other way, from a worker of the page.
    try two.expect(fixture.client, "(new Worker(URL.createObjectURL(new Blob([\"new BroadcastChannel('news').postMessage('from a worker')\"]))), 'started')", "started");
    try one.expect(fixture.client, "heard.then((e) => e.data)", "from a worker");
}

test "a Web Lock is held by one page at a time, in whichever process, and a page that closes lets go of its own" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    const allocator = testing.allocator;
    const site = try events.Site.start(allocator, &.{.{ "/", "page", "" }});
    defer site.stop();
    const fixture = try Fixture.start(allocator);
    defer fixture.stop();
    const one: Tab = try .open(fixture.client, allocator);
    defer one.deinit();
    const two: Tab = try .open(fixture.client, allocator);
    defer two.deinit();
    try testing.expect(try processOf(fixture.server, one.target) != try processOf(fixture.server, two.target));
    for ([_]Tab{ one, two }) |tab| {
        try tab.navigateIn(fixture.client, site, "/");
        try tab.expect(fixture.client, loaded ++ "'loaded')", "loaded");
    }
    // What is written under a lock is there for whoever has it next.
    const count = "(async () => { for (let i = 0; i < 40; i++) await navigator.locks.request('count', async () => { const n = Number(localStorage.count ?? 0); await null; localStorage.count = n + 1; }); await new Promise((r) => setTimeout(r)); return 'counted'; })()";
    try one.expect(fixture.client, "globalThis.counts = " ++ count ++ ", 'counts'", "counts");
    try two.expect(fixture.client, count, "counted");
    try one.expect(fixture.client, "counts", "counted");
    try one.expect(fixture.client, "navigator.locks.request('count', () => localStorage.count)", "80");
    try one.expect(fixture.client, "new Promise((r) => navigator.locks.request('printer', (lock) => { r(lock.mode); return new Promise(() => {}); }))", "exclusive");
    try two.expect(fixture.client, "navigator.locks.request('printer', { ifAvailable: true }, (lock) => String(lock))", "null");
    try two.expect(fixture.client, "(globalThis.waits = navigator.locks.request('printer', () => 'mine'), navigator.locks.query().then((s) => [s.held.length, s.pending.length, s.held[0].name].join()))", "1,1,printer");
    var buffer: [96]u8 = undefined;
    (try send(fixture.client, "Target.closeTarget", try std.fmt.bufPrint(&buffer, "{{\"targetId\":\"{s}\"}}", .{one.target}), "")).deinit();
    try two.expect(fixture.client, "waits", "mine");
}

test "a blob URL that a page made is read and revoked by a page of its site in another process, and goes with its page" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    const allocator = testing.allocator;
    const site = try events.Site.start(allocator, &.{.{ "/", "page", "" }});
    defer site.stop();
    const fixture = try Fixture.start(allocator);
    defer fixture.stop();
    const one: Tab = try .open(fixture.client, allocator);
    defer one.deinit();
    const two: Tab = try .open(fixture.client, allocator);
    defer two.deinit();
    try testing.expect(try processOf(fixture.server, one.target) != try processOf(fixture.server, two.target));
    for ([_]Tab{ one, two }) |tab| {
        try tab.navigateIn(fixture.client, site, "/");
        try tab.expect(fixture.client, loaded ++ "'loaded')", "loaded");
    }
    const read = "fetch(localStorage.url).then(async (r) => r.headers.get('content-type') + ' ' + await r.text(), (e) => e.name)";
    try one.expect(fixture.client, "(localStorage.url = URL.createObjectURL(new Blob(['ink'], { type: 'image/x' })), 'made')", "made");
    try two.expect(fixture.client, read, "image/x ink");
    try two.expect(fixture.client, "(globalThis.kept = new Request(localStorage.url), URL.revokeObjectURL(localStorage.url), 'revoked')", "revoked");
    try two.expect(fixture.client, read, "TypeError");
    try two.expect(fixture.client, "fetch(kept).then((r) => r.text())", "ink");
    // It goes with its page.
    try one.expect(fixture.client, "(localStorage.url = URL.createObjectURL(new Blob(['more'], { type: 'image/x' })), 'made')", "made");
    try two.expect(fixture.client, read, "image/x more");
    var buffer: [96]u8 = undefined;
    (try send(fixture.client, "Target.closeTarget", try std.fmt.bufPrint(&buffer, "{{\"targetId\":\"{s}\"}}", .{one.target}), "")).deinit();
    try two.expect(fixture.client, "(async () => { while (true) { const said = await " ++ read ++ "; if (said !== 'image/x more') return said; } })()", "TypeError");
}

test "a shared worker is one for the pages of a site in all their processes, in a process of its own that ends with the last of them" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    const allocator = testing.allocator;
    const site = try events.Site.start(allocator, &.{
        // (No page that the back button could show again: that would keep its worker.)
        .{ "/page", "a page", "Cache-Control: no-store\r\n" },
        .{ "/shared.js", "let pages = 0; onconnect = (e) => { const port = e.ports[0]; pages++; port.postMessage('page ' + pages); port.onmessage = (m) => port.postMessage(m.data + ' ' + pages); };", "Content-Type: text/javascript\r\n" },
    });
    defer site.stop();
    const fixture = try Fixture.start(allocator);
    defer fixture.stop();
    const client = fixture.client;
    const one = try Tab.open(client, allocator);
    defer one.deinit();
    const other = try Tab.open(client, allocator);
    defer other.deinit();
    const connect = "globalThis.heard = []; globalThis.worker = new SharedWorker('/shared.js', 'both'); worker.port.onmessage = (e) => heard.push(e.data); worker.onerror = () => heard.push('error'); ";
    const hears = "new Promise((r) => { const look = () => heard.length ? r(heard.shift()) : setTimeout(look, 1); look(); })";
    try one.navigateIn(client, site, "/page");
    try other.navigateIn(client, site, "/page");
    try one.expect(client, loaded ++ "(() => { " ++ connect ++ "})()).then(() => " ++ hears ++ ")", "page 1");
    try other.expect(client, loaded ++ "(() => { " ++ connect ++ "})()).then(() => " ++ hears ++ ")", "page 2");
    try one.expect(client, "worker.port.postMessage('hello'), " ++ hears, "hello 2");
    const home = (try Look.at(fixture.server, .workers)).?;
    for ([_]Tab{ one, other }) |tab| try testing.expect(home != try processOf(fixture.server, tab.target));

    // It goes on without the page that started it.
    platform.killPageProcess(try processOf(fixture.server, one.target));
    (try client.waitEventOn("Inspector.targetCrashed", one.session)).deinit();
    try other.expect(client, "worker.port.postMessage('still'), " ++ hears, "still 2");

    // A script that is none; and a worker whose process went has no message for its pages, whose next one is in a new process.
    try other.expect(client, "globalThis.none = new SharedWorker('/none.js'), new Promise((r) => none.onerror = (e) => r(e.type))", "error");
    try testing.expectEqual(home, (try Look.at(fixture.server, .workers)).?);
    platform.killPageProcess(home);
    const waiting: give_up.Deadline = .default();
    while (try Look.at(fixture.server, .workers) != null) if (!waiting.on("the end of the workers' process")) return error.StillThere;
    try other.expect(client, "(() => { " ++ connect ++ "})(), " ++ hears, "page 1");
    try testing.expect((try Look.at(fixture.server, .workers)).? != home);

    // The last page goes, its worker with it, and that one's process: at a reload, and with its tab.
    try other.expect(client, "globalThis.old = true, 'marked'", "marked");
    (try send(client, "Page.reload", "{}", other.session)).deinit();
    try expectNoWorkersProcess(fixture.server);
    try other.expect(client, "new Promise((r) => { const look = () => globalThis.old ? setTimeout(look, 1) : r(); look(); }).then(() => " ++ loaded ++ "(() => { " ++ connect ++ "})()).then(() => " ++ hears ++ "))", "page 1");
    var buffer: [80]u8 = undefined;
    (try send(client, "Target.closeTarget", try std.fmt.bufPrint(&buffer, "{{\"targetId\":\"{s}\"}}", .{other.target}), "")).deinit();
    try expectNoWorkersProcess(fixture.server);
}

/// What a worker says of the tab that it is of.
const says = "const says = () => new Date(0).getHours() + ' ' + (1234.5).toLocaleString() + (navigator.onLine ? ' on line' : ' off line'); ";

test "a shared worker has the time zone and the locale that a client gives its page, and is off line with it, though it runs in a process of its own" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    const allocator = testing.allocator;
    const site = try events.Site.start(allocator, &.{
        .{ "/page", "a page", "" },
        // (Its nested worker is of the same tab.)
        .{ "/shared.js", says ++ "const nested = new Worker('/nested.js'); onconnect = (e) => { const port = e.ports[0]; port.onmessage = () => nested.postMessage(0); nested.onmessage = (m) => port.postMessage(says() + ', ' + m.data); };", "Content-Type: text/javascript\r\n" },
        .{ "/nested.js", says ++ "onmessage = () => postMessage(says());", "Content-Type: text/javascript\r\n" },
    });
    defer site.stop();
    const fixture = try Fixture.start(allocator);
    defer fixture.stop();
    const client = fixture.client;
    // Two tabs of one site, whose workers are in one process: only the first is given something.
    const one = try Tab.open(client, allocator);
    defer one.deinit();
    const other = try Tab.open(client, allocator);
    defer other.deinit();
    for ([_]Tab{ one, other }, [_][]const u8{ "one", "other" }) |tab, name| {
        try tab.navigateIn(client, site, "/page");
        var buffer: [512]u8 = undefined;
        const asks = "globalThis.ask = () => new Promise((r) => { worker.port.onmessage = (e) => r(e.data); worker.port.postMessage(0); })";
        try tab.expect(client, try std.fmt.bufPrint(&buffer, "{s}(globalThis.worker = new SharedWorker('/shared.js', '{s}'), {s}, 'made'))", .{ loaded, name, asks }), "made");
    }
    const machine = try other.evaluate(client, "ask()");
    defer machine.deinit();
    (try one.evaluate(client, "ask()")).deinit();
    (try send(client, "Emulation.setTimezoneOverride", "{\"timezoneId\":\"Asia/Tokyo\"}", one.session)).deinit();
    for ([_]struct { []const u8, []const u8, []const u8 }{
        .{ "Emulation.setLocaleOverride", "{\"locale\":\"de-DE\"}", "9 1.234,5 on line, 9 1.234,5 on line" },
        .{ "Network.emulateNetworkConditions", "{\"offline\":true,\"latency\":0,\"downloadThroughput\":-1,\"uploadThroughput\":-1}", "9 1.234,5 off line, 9 1.234,5 off line" },
        .{ "Network.emulateNetworkConditions", "{\"offline\":false,\"latency\":0,\"downloadThroughput\":-1,\"uploadThroughput\":-1}", "9 1.234,5 on line, 9 1.234,5 on line" },
    }) |given| {
        errdefer std.debug.print("\n{s} {s}\n", .{ given[0], given[1] });
        (try send(client, given[0], given[1], one.session)).deinit();
        try one.expect(client, "ask()", given[2]);
        try other.expect(client, "ask()", cdp.stringAt(machine.value, "result.result.value").?);
    }
}

test "a shared worker has all that a client has set for its page from its first line on, and its script is asked for with it, in a process of its own as in the page's (GitHub #2346)" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    const allocator = testing.allocator;
    const first = "const first = [new Date(0).getHours(), (1234.5).toLocaleString(), navigator.onLine].join(' '); onconnect = (e) => e.ports[0].postMessage(first);";
    const asks = "new Promise((r) => { const worker = new SharedWorker(";
    const answers = "); worker.onerror = () => r('error'); worker.port.onmessage = (e) => r(e.data); })";
    for ([_]bool{ false, true }) |own| {
        errdefer std.debug.print("\n{s}\n", .{if (own) "a process each" else "one process"});
        var fx: events.Fixture = .{ .own_processes = own };
        try fx.start(.{}, &.{ .{ "/page", "a page", "" }, .{ "/shared.js", first, "Content-Type: text/javascript\r\n" } });
        defer fx.stop();
        fx.site.tells = &.{ "User-Agent", "Accept-Language", "X-Mine" };
        try fx.navigate("/page");
        const tab: Tab = .{ .allocator = allocator, .target = &.{}, .session = @constCast(fx.session) };
        for ([_][2][]const u8{
            .{ "Network.enable", "{}" },
            .{ "Network.setExtraHTTPHeaders", "{\"headers\":{\"X-Mine\":\"here\"}}" },
            .{ "Emulation.setUserAgentOverride", "{\"userAgent\":\"Mine/1\",\"acceptLanguage\":\"de-DE\"}" },
            .{ "Emulation.setTimezoneOverride", "{\"timezoneId\":\"Asia/Tokyo\"}" },
            .{ "Emulation.setLocaleOverride", "{\"locale\":\"de-DE\"}" },
        }) |word| (try send(fx.client, word[0], word[1], fx.session)).deinit();
        try tab.expect(fx.client, asks ++ "'/shared.js'" ++ answers, "9 1.234,5 true");
        {
            std.Io.Threaded.mutexLockUncancelable(&fx.site.lock);
            defer std.Io.Threaded.mutexUnlock(&fx.site.lock);
            const asked = fx.site.asked.items[std.mem.indexOf(u8, fx.site.asked.items, "/shared.js").?..];
            errdefer std.debug.print("asked: {s}\n", .{asked});
            for ([_][]const u8{ "Mine/1", "de-DE", "here" }) |its| try testing.expect(std.mem.indexOf(u8, asked, its) != null);
        }
        // (A blob's script needs no network, and no word of the browser's to begin.)
        (try send(fx.client, "Network.emulateNetworkConditions", "{\"offline\":true,\"latency\":0,\"downloadThroughput\":-1,\"uploadThroughput\":-1}", fx.session)).deinit();
        try tab.expect(fx.client, asks ++ "URL.createObjectURL(new Blob([\"" ++ first ++ "\"]))" ++ answers, "9 1.234,5 false");
    }
}

test "a shared worker's client blocks an address before the first line runs, in a process of its own as in the page's (GitHub #2346)" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    const allocator = testing.allocator;
    for ([_]bool{ false, true }) |own| {
        errdefer std.debug.print("\n{s}\n", .{if (own) "a process each" else "one process"});
        var fx: events.Fixture = .{ .own_processes = own };
        try fx.start(.{}, &.{
            .{ "/page", "a page", "" },
            .{ "/data", "the data", "" },
            .{ "/shared.js", "const answers = Promise.all(['/data?blocked', '/data'].map((url) => fetch(url).then(() => 'comes', () => 'is blocked'))); onconnect = (e) => answers.then((all) => e.ports[0].postMessage(all.join(', ')));", "Content-Type: text/javascript\r\n" },
        });
        defer fx.stop();
        try fx.navigate("/page");
        const client = fx.client;
        const tab: Tab = .{ .allocator = allocator, .target = &.{}, .session = @constCast(fx.session) };
        (try send(client, "Target.setAutoAttach", "{\"autoAttach\":true,\"waitForDebuggerOnStart\":true,\"flatten\":true,\"filter\":[{\"type\":\"shared_worker\"}]}", "")).deinit();
        try tab.expect(client, "globalThis.said = new Promise((r) => { const worker = new SharedWorker('/shared.js'); worker.port.onmessage = (e) => r(e.data); }), 'made'", "made");
        const attached = try client.waitEventOn("Target.attachedToTarget", "");
        defer attached.deinit();
        const worker = cdp.stringAt(attached.value, "params.sessionId").?;
        for ([_][2][]const u8{
            .{ "Network.enable", "{}" },
            .{ "Network.setBlockedURLs", "{\"urls\":[\"*blocked*\"]}" },
            .{ "Runtime.runIfWaitingForDebugger", "{}" },
        }) |word| (try send(client, word[0], word[1], worker)).deinit();
        try tab.expect(client, "said", "is blocked, comes");
    }
}

fn expectNoWorkersProcess(server: *devtools.Server) !void {
    const ending: give_up.Deadline = .default();
    while (try Look.at(server, .workers) != null) if (!ending.on("the end of the workers' process with its last page")) return error.StillThere;
}

test "a client's word for a permission is every page's, in whichever process, and a page's own answer too" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    const allocator = testing.allocator;
    const site = try events.Site.start(allocator, &.{.{ "/", "page", "" }});
    defer site.stop();
    const fixture = try Fixture.start(allocator);
    defer fixture.stop();
    var tabs: [2]Tab = undefined;
    for (&tabs, 0..) |*tab, made| {
        errdefer for (tabs[0..made]) |one| one.deinit();
        tab.* = try Tab.open(fixture.client, allocator);
    }
    defer for (tabs) |tab| tab.deinit();
    try testing.expect(try processOf(fixture.server, tabs[0].target) != try processOf(fixture.server, tabs[1].target));
    for (tabs) |tab| {
        try tab.navigateIn(fixture.client, site, "/");
        try tab.expect(fixture.client, loaded ++ "navigator.permissions.query({ name: 'geolocation' })).then((s) => { globalThis.status = s; globalThis.heard = new Promise((r) => { s.onchange = () => r(s.state); }); return s.state; })", "prompt");
    }
    (try send(fixture.client, "Browser.setPermission", "{\"permission\":{\"name\":\"geolocation\"},\"setting\":\"granted\"}", "")).deinit();
    for (tabs) |tab| {
        try tab.expect(fixture.client, "heard", "granted");
        try tab.expect(fixture.client, "navigator.permissions.query({ name: 'geolocation' }).then((s) => s.state)", "granted");
    }
    // Nobody is there to be asked: the answer is the site's from then on.
    try tabs[0].expect(fixture.client, "Notification.requestPermission()", "denied");
    try tabs[1].expect(fixture.client, "new Promise((r) => { const look = () => Notification.permission === 'denied' ? r('denied') : setTimeout(look, 1); look(); })", "denied");
}

test "a client that holds the requests of pages in two processes knows them apart by their names" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    const allocator = testing.allocator;
    const site = try events.Site.start(allocator, &.{ .{ "/one", "one", "" }, .{ "/two", "two", "" }, .{ "/three", "three", "" } });
    defer site.stop();
    const fixture = try Fixture.start(allocator);
    defer fixture.stop();
    const client = fixture.client;
    const one = try Tab.open(client, allocator);
    defer one.deinit();
    const two = try Tab.open(client, allocator);
    defer two.deinit();
    (try send(client, "Fetch.enable", "{}", "")).deinit();
    var buffer: [256]u8 = undefined;
    for ([_]Tab{ one, two }, [_][]const u8{ "/one", "/two" }, 9001..) |tab, path, id| {
        var params: [80]u8 = undefined;
        try client.sendText(try tab.commandText(&buffer, @intCast(id), "Page.navigate", try std.fmt.bufPrint(&params, "{{\"url\":\"http://127.0.0.1:{d}{s}\"}}", .{ site.listener.port(), path })));
    }
    // (Each page asks for its site's icon as well.)
    const first = try client.waitNetworkEventFor("Fetch.requestPaused", .{ .url_suffix = "/one" });
    defer first.deinit();
    const second = try client.waitNetworkEventFor("Fetch.requestPaused", .{ .url_suffix = "/two" });
    defer second.deinit();
    for ([_]Parsed{ first, second }, [_]Parsed{ second, first }) |held, other| {
        const name = cdp.stringAt(held.value, "params.requestId").?;
        try testing.expect(!std.mem.eql(u8, name, cdp.stringAt(other.value, "params.requestId").?));
        (try send(client, "Fetch.continueRequest", try std.fmt.bufPrint(&buffer, "{{\"requestId\":\"{s}\"}}", .{name}), "")).deinit();
    }
    for ([_]Tab{ one, two }, [_][]const u8{ "one", "two" }, 9001..) |tab, text, id| {
        (try client.answerTo(@intCast(id))).deinit();
        try tab.expect(client, loaded ++ "document.body.textContent)", text);
    }

    // A page that comes later, in a process that did not run yet, is held too, and has the client's answer.
    const three = try Tab.open(client, allocator);
    defer three.deinit();
    const go = try std.fmt.allocPrint(allocator, "{{\"url\":\"http://127.0.0.1:{d}/three\"}}", .{site.listener.port()});
    defer allocator.free(go);
    var command: [256]u8 = undefined;
    try client.sendText(try three.commandText(&command, 9003, "Page.navigate", go));
    const third = try client.waitNetworkEventFor("Fetch.requestPaused", .{ .url_suffix = "/three" });
    defer third.deinit();
    (try send(client, "Fetch.fulfillRequest", try std.fmt.bufPrint(&buffer, "{{\"requestId\":\"{s}\",\"responseCode\":200,\"responseHeaders\":[{{\"name\":\"Content-Type\",\"value\":\"text/html\"}}],\"body\":\"bWFkZQ==\"}}", .{cdp.stringAt(third.value, "params.requestId").?}), "")).deinit();
    (try client.answerTo(9003)).deinit();
    try three.expect(client, loaded ++ "document.body.textContent)", "made");

    // One whose page has gone with its process is no request any more, and who asks for it hears that.
    try client.sendText(try three.commandText(&command, 9004, "Page.navigate", go));
    const gone = try client.waitNetworkEventFor("Fetch.requestPaused", .{ .url_suffix = "/three" });
    defer gone.deinit();
    platform.killPageProcess(try processOf(fixture.server, three.target));
    (try client.waitEventOn("Inspector.targetCrashed", three.session)).deinit();
    const refused = try client.call("Fetch.continueRequest", try std.fmt.bufPrint(&buffer, "{{\"requestId\":\"{s}\"}}", .{cdp.stringAt(gone.value, "params.requestId").?}), "");
    defer refused.deinit();
    try testing.expectEqualStrings("Invalid InterceptionId.", cdp.stringAt(refused.value, "error.message") orelse "");

    // And no page is held once the client holds nothing.
    (try send(client, "Fetch.disable", "{}", "")).deinit();
    try one.navigateIn(client, site, "/two");
    try one.expect(client, loaded ++ "document.body.textContent)", "two");
}

test "a client hears that its session on a page's worker has ended before the news of the page that came, which has a process of its own" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    const allocator = testing.allocator;
    const site = try events.Site.start(allocator, &.{.{ "/", "page", "" }});
    defer site.stop();
    const fixture = try Fixture.start(allocator);
    defer fixture.stop();
    const client = fixture.client;
    const tab = try Tab.open(client, allocator);
    defer tab.deinit();
    try tab.navigateIn(client, site, "/");
    try tab.expect(client, loaded ++ "'loaded')", "loaded");
    (try send(client, "Page.enable", "{}", tab.session)).deinit();
    (try send(client, "Target.setAutoAttach", "{\"autoAttach\":true,\"waitForDebuggerOnStart\":false,\"flatten\":true}", tab.session)).deinit();
    for (0..4) |_| {
        try tab.expect(client, "globalThis.w = new Worker(URL.createObjectURL(new Blob([\"postMessage('in')\"]))); new Promise((r) => w.onmessage = (e) => r(e.data))", "in");
        const attached = try client.waitEventOn("Target.attachedToTarget", tab.session);
        defer attached.deinit();
        const worker = cdp.stringAt(attached.value, "params.sessionId").?;
        // What the page's process says comes on a thread of its own, and the one that ends the session has much to do.
        var command: [256]u8 = undefined;
        var params: [80]u8 = undefined;
        try client.sendText(try tab.commandText(&command, 9001, "Page.navigate", try std.fmt.bufPrint(&params, "{{\"url\":\"http://127.0.0.1:{d}/\"}}", .{site.listener.port()})));
        for (0..400) |_| try client.sendText("{\"id\":9002,\"method\":\"Target.getTargets\"}");
        (try client.waitEventOn("Page.loadEventFired", tab.session)).deinit();
        (try send(client, "Browser.getVersion", "{}", "")).deinit();
        var ended: ?usize = null;
        var came: ?usize = null;
        for (client.queued.items, 0..) |text, i| {
            const message = try std.json.parseFromSlice(std.json.Value, allocator, text, .{});
            defer message.deinit();
            const method = cdp.stringAt(message.value, "method") orelse continue;
            if (std.mem.eql(u8, method, "Target.detachedFromTarget") and std.mem.eql(u8, cdp.stringAt(message.value, "params.sessionId").?, worker)) ended = i;
            if (std.mem.eql(u8, method, "Page.frameNavigated")) came = i;
        }
        try testing.expect(ended.? < came.?);
        for (client.queued.items) |text| allocator.free(text);
        client.queued.clearRetainingCapacity();
    }
}

test "a page in a process of its own is told where it is, by a client's grant that it never asked about" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    const allocator = testing.allocator;
    const site = try events.Site.start(allocator, &.{.{ "/", "page", "" }});
    defer site.stop();
    const fixture = try Fixture.start(allocator);
    defer fixture.stop();
    const tab = try Tab.open(fixture.client, allocator);
    defer tab.deinit();
    var buffer: [128]u8 = undefined;
    (try send(fixture.client, "Browser.grantPermissions", try std.fmt.bufPrint(&buffer, "{{\"origin\":\"http://127.0.0.1:{d}\",\"permissions\":[\"geolocation\"]}}", .{site.listener.port()}), "")).deinit();
    try tab.navigateIn(fixture.client, site, "/");
    (try send(fixture.client, "Emulation.setGeolocationOverride", "{\"latitude\":10,\"longitude\":20,\"accuracy\":0}", tab.session)).deinit();
    try tab.expect(fixture.client, loaded ++ "new Promise((r) => navigator.geolocation.getCurrentPosition((p) => r(`${p.coords.latitude} ${p.coords.longitude}`), (e) => r(e.message))))", "10 20");
}

test "pages in two processes have one Cache Storage, and what one holds goes with it" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    const allocator = testing.allocator;
    const site = try events.Site.start(allocator, &.{.{ "/page", "<!doctype html><title>page</title>", "" }});
    defer site.stop();
    const fixture = try Fixture.start(allocator);
    defer fixture.stop();
    const one = try Tab.open(fixture.client, allocator);
    defer one.deinit();
    const other = try Tab.open(fixture.client, allocator);
    defer other.deinit();
    try testing.expect(try processOf(fixture.server, one.target) != try processOf(fixture.server, other.target));
    try one.navigateIn(fixture.client, site, "/page");
    try other.navigateIn(fixture.client, site, "/page");

    try one.expect(fixture.client, "caches.open('v1').then((c) => { globalThis.mine = c; return c.put('/a', new Response('from one', { headers: { 'X-Kept': 'yes' } })) }).then(() => caches.keys()).then(String)", "v1");
    try other.expect(fixture.client, "caches.match('/a').then(async (r) => `${await r.text()} ${r.headers.get('X-Kept')} ${r.status}`)", "from one yes 200");
    // Deleted, it is there for the page that has it, and for nobody else.
    try other.expect(fixture.client, "caches.delete('v1').then(async (d) => `${d} ${await caches.has('v1')}`)", "true false");
    try one.expect(fixture.client, "mine.match('/a').then((r) => r.text()).then(async (t) => `${t} ${await caches.match('/a')}`)", "from one undefined");
    // The answers come in the order of the questions, a long one before the short one behind it.
    try one.expect(fixture.client, "caches.open('v2').then(async (c) => { await c.put('/long', new Response(new Uint8Array(9e6))); await c.put('/b', new Response('b')); const order = [];" ++
        " await Promise.all([c.match('/long').then((r) => r.arrayBuffer()).then((b) => order.push(b.byteLength)), c.match('/none').then((r) => order.push(String(r)))].reverse()); return order.sort().join() })", "9000000,undefined");
}

/// `db(name, version, upgrade)` opens a database, and `done(request)` waits for a request or a transaction.
const database_helpers = "globalThis.done = (r) => new Promise((ok, no) => { r.onsuccess = r.oncomplete = () => ok(r.result); r.onerror = r.onabort = () => no(r.error) });" ++
    " globalThis.db = (name, version, upgrade) => { const r = indexedDB.open(name, version); r.onupgradeneeded = () => upgrade(r.result, r.transaction); return done(r) }; 'ready'";

test "pages in two processes have one IndexedDB: records, key generators, and an upgrade that waits for the other page's connection" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    const allocator = testing.allocator;
    const site = try events.Site.start(allocator, &.{.{ "/page", "<!doctype html><title>page</title>", "" }});
    defer site.stop();
    const fixture = try Fixture.start(allocator);
    defer fixture.stop();
    const client = fixture.client;
    const one = try Tab.open(client, allocator);
    defer one.deinit();
    const other = try Tab.open(client, allocator);
    defer other.deinit();
    for ([_]Tab{ one, other }) |tab| {
        try tab.navigateIn(client, site, "/page");
        try tab.expect(client, database_helpers, "ready");
    }

    try one.expect(client, "db('books', 1, (d) => d.createObjectStore('s', { autoIncrement: true }).createIndex('by', 'n')).then(async (d) => {" ++
        " globalThis.mine = d; const t = d.transaction('s', 'readwrite'); for (let n = 0; n < 200; n++) t.objectStore('s').put({ n: 200 - n }); await done(t); return String(d.version) })", "1");
    // The other page finds them, by key and by index, forwards and backwards, and its own come after them.
    try other.expect(client, "db('books').then(async (d) => { globalThis.mine = d; const s = d.transaction('s', 'readwrite').objectStore('s');" ++
        " const all = await done(s.getAll()); const by = await done(s.index('by').getAllKeys(IDBKeyRange.bound(1, 3))); const last = await done(s.openCursor(null, 'prev'));" ++
        " return [all.length, all[0].n, by.join('-'), last.key, await done(s.add({ n: 0 }))].join() })", "200,200,200-199-198,200,201");
    try one.expect(client, "done(mine.transaction('s', 'readwrite').objectStore('s').add({ n: -1 })).then(async (k) => `${k} ${await done(mine.transaction('s').objectStore('s').count())}`)", "202 202");
    // An upgrade tells the other page's connection, and waits until that is closed.
    try other.expect(client, "globalThis.told = []; mine.onversionchange = (e) => { told.push(`${e.oldVersion}-${e.newVersion}`); }; 'listens'", "listens");
    try one.expect(client, "globalThis.up = []; mine.onversionchange = () => { up.push('mine'); mine.close() }; const r = indexedDB.open('books', 2); r.onblocked = () => up.push('blocked');" ++
        " r.onupgradeneeded = () => { up.push('upgrade'); r.result.createObjectStore('t') }; r.onsuccess = () => { up.push('open'); globalThis.mine = r.result };" ++
        " new Promise((ok) => { const look = () => up.includes('blocked') ? ok(up.join()) : setTimeout(look, 1); look() })", "mine,blocked");
    try other.expect(client, "told.push(mine.version), mine.close(), told.join()", "1-2,1");
    try one.expect(client, "new Promise((ok) => { const look = () => up.includes('open') ? ok(up.join()) : setTimeout(look, 1); look() })", "mine,blocked,upgrade,open");
    try other.expect(client, "db('books').then(async (d) => { globalThis.mine = d; return [d.version, ...d.objectStoreNames, (await indexedDB.databases()).map((i) => i.name + i.version)].join() })", "2,s,t,books2");
    // Deleted from here, it is gone there.
    try one.expect(client, "mine.close(), 'closed'", "closed");
    try other.expect(client, "mine.close(), done(indexedDB.deleteDatabase('books')).then(() => 'deleted')", "deleted");
    try one.expect(client, "indexedDB.databases().then((all) => String(all.length))", "0");
}

test "a page's process that is killed inside a transaction leaves nothing of it, and the next page's goes on" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    const allocator = testing.allocator;
    const site = try events.Site.start(allocator, &.{.{ "/page", "<!doctype html><title>page</title>", "" }});
    defer site.stop();
    const fixture = try Fixture.start(allocator);
    defer fixture.stop();
    const client = fixture.client;
    const one = try Tab.open(client, allocator);
    defer one.deinit();
    const other = try Tab.open(client, allocator);
    defer other.deinit();
    for ([_]Tab{ one, other }) |tab| {
        try tab.navigateIn(client, site, "/page");
        try tab.expect(client, database_helpers, "ready");
    }
    // Its transaction has written, and never ends: each request asks for the next.
    try one.expect(client, "db('d', 1, (d) => d.createObjectStore('s')).then(async (d) => { await done(d.transaction('s', 'readwrite').objectStore('s').put('before', 'k'));" ++
        " const s = d.transaction('s', 'readwrite').objectStore('s'); await done(s.put('half', 'k')); const again = () => { s.get('k').onsuccess = again }; again(); return 'runs' })", "runs");
    try other.expect(client, "db('d').then((d) => { const s = d.transaction('s', 'readwrite').objectStore('s'); globalThis.found = []; s.get('k').onsuccess = (e) => found.push(e.target.result); return 'asked' })", "asked");
    // An upgrade waits behind both.
    try other.expect(client, "globalThis.gone = []; indexedDB.deleteDatabase('d').onsuccess = () => gone.push('deleted'); String(found.length)", "0");
    try other.expect(client, "new Promise((r) => setTimeout(r)).then(() => String(found.length))", "0");
    platform.killPageProcess(try processOf(fixture.server, one.target));
    try other.expect(client, "new Promise((ok) => { const look = () => found.length ? ok(found.join()) : setTimeout(look, 1); look() })", "before");
}

test "a transaction that was committed and waits for another is on the disk when the browser ends, though no page heard that it may start" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    const allocator = testing.allocator;
    var directory = testing.tmpDir(.{});
    defer directory.cleanup();
    const base = try directory.dir.realPathFileAlloc(testing.io, ".", allocator);
    defer allocator.free(base);
    const profile_dir = try std.fs.path.join(allocator, &.{ base, "profile" });
    defer allocator.free(profile_dir);
    const site = try events.Site.start(allocator, &.{.{ "/page", "<!doctype html><title>page</title>", "" }});
    defer site.stop();
    for ([_]struct { []const u8, []const u8 }{
        // The first asks for one more as long as it hears of the last, and is not over when the browser ends.
        .{ "db('d', 1, (d) => { d.createObjectStore('s') }).then((d) => { const long = d.transaction('s', 'readwrite').objectStore('s'); const more = () => { long.put(0, 'long').onsuccess = more }; more();" ++
            " const t = d.transaction('s', 'readwrite'), s = t.objectStore('s'); s.put('a', 1); s.put('b', 2); t.commit(); return 'committed' })", "committed" },
        .{ "db('d').then((d) => done(d.transaction('s').objectStore('s').getAllKeys())).then((keys) => 'has ' + keys)", "has 1,2" },
    }) |step| {
        const code, const said = step;
        const fixture = try Fixture.startIn(allocator, profile_dir);
        defer fixture.stop();
        const tab = try Tab.open(fixture.client, allocator);
        defer tab.deinit();
        try tab.navigateIn(fixture.client, site, "/page");
        try tab.expect(fixture.client, database_helpers, "ready");
        try tab.expect(fixture.client, code, said);
    }
}

test "what a page put off until its end is sent when its browser context is disposed of, and when the browser ends" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    const allocator = testing.allocator;
    const site = try events.Site.start(allocator, &.{ .{ "/page", "<!doctype html><title>page</title>", "" }, .{ "/disposed", "", "" }, .{ "/ended", "", "" } });
    defer site.stop();
    {
        const fixture = try Fixture.start(allocator);
        defer fixture.stop();
        const client = fixture.client;
        const made = try send(client, "Target.createBrowserContext", "{}", "");
        defer made.deinit();
        const context = cdp.stringAt(made.value, "result.browserContextId").?;
        for ([_]?[]const u8{ context, null }, [_][]const u8{ "/disposed", "/ended" }) |its, later| {
            const params = if (its) |id| try std.fmt.allocPrint(allocator, "{{\"url\":\"about:blank\",\"browserContextId\":\"{s}\"}}", .{id}) else try allocator.dupe(u8, "{\"url\":\"about:blank\"}");
            defer allocator.free(params);
            const tab = try Tab.openIn(client, allocator, params);
            defer tab.deinit();
            try tab.navigateIn(client, site, "/page");
            const source = try std.fmt.allocPrint(allocator, "String(fetchLater('{s}').activated)", .{later});
            defer allocator.free(source);
            try tab.expect(client, source, "false");
        }
        const params = try std.fmt.allocPrint(allocator, "{{\"browserContextId\":\"{s}\"}}", .{context});
        defer allocator.free(params);
        (try send(client, "Target.disposeBrowserContext", params, "")).deinit();
        try testing.expect(site.awaitAsked("/disposed"));
    }
    try testing.expect(site.awaitAsked("/ended"));
}

test "a worker of a page in a process of its own is a target: it waits for its client, answers it, and goes" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    const fixture = try Fixture.start(testing.allocator);
    defer fixture.stop();
    const client = fixture.client;
    const tab = try Tab.open(client, testing.allocator);
    defer tab.deinit();
    (try send(client, "Target.setAutoAttach", "{\"autoAttach\":true,\"waitForDebuggerOnStart\":true,\"flatten\":true}", tab.session)).deinit();
    try tab.expect(client, "globalThis.w = new Worker(URL.createObjectURL(new Blob(['postMessage(6 * 7); onmessage = (e) => postMessage(e.data + 1)'])));" ++
        "globalThis.said = []; w.onmessage = (e) => said.push(e.data); 'made'", "made");

    const attached = try client.waitEventOn("Target.attachedToTarget", tab.session);
    defer attached.deinit();
    try testing.expectEqualStrings("worker", cdp.stringAt(attached.value, "params.targetInfo.type").?);
    try testing.expect(cdp.at(attached.value, "params.waitingForDebugger").?.bool);
    const worker: Tab = .{ .allocator = testing.allocator, .target = &.{}, .session = @constCast(cdp.stringAt(attached.value, "params.sessionId").?) };
    // Its script waits: what it is to say has not been said.
    try worker.expect(client, "typeof onmessage + ' ' + (onmessage === null)", "object true");
    try tab.expect(client, "String(said.length)", "0");
    (try send(client, "Runtime.runIfWaitingForDebugger", "{}", worker.session)).deinit();
    try tab.expect(client, "new Promise((r) => { const look = () => said.length > 0 ? r(said.join()) : setTimeout(look, 1); look(); })", "42");
    try worker.expect(client, "typeof onmessage", "function");

    // What it fetches is told to its own session, and to its page's what went over the network, by one name.
    const site = try events.Site.start(testing.allocator, &.{.{ "/data", "some data", "Access-Control-Allow-Origin: *\r\n" }});
    defer site.stop();
    for ([_]Tab{ tab, worker }) |one| (try send(client, "Network.enable", "{}", one.session)).deinit();
    var expression: [96]u8 = undefined;
    try worker.expect(client, try std.fmt.bufPrint(&expression, "fetch('http://127.0.0.1:{d}/data').then((r) => r.text())", .{site.listener.port()}), "some data");
    const response = try client.waitEventOn("Network.responseReceived", worker.session);
    defer response.deinit();
    const told = try client.waitEventOn("Network.responseReceivedExtraInfo", tab.session);
    defer told.deinit();
    try testing.expectEqualStrings(cdp.stringAt(response.value, "params.requestId").?, cdp.stringAt(told.value, "params.requestId").?);

    // It ends, and its target with it.
    try tab.expect(client, "w.terminate(), 'ended'", "ended");
    const detached = try client.waitEventOn("Target.detachedFromTarget", tab.session);
    defer detached.deinit();
    try testing.expectEqualStrings(worker.session, cdp.stringAt(detached.value, "params.sessionId").?);

    // One that is there when its page's process is killed ends with that, and its client hears both.
    try tab.expect(client, "globalThis.late = new Worker(URL.createObjectURL(new Blob(['onmessage = () => {}']))), 'made'", "made");
    const second = try client.waitEventOn("Target.attachedToTarget", tab.session);
    defer second.deinit();
    const session = cdp.stringAt(second.value, "params.sessionId").?;
    platform.killPageProcess(try processOf(fixture.server, tab.target));
    (try client.waitEventOn("Inspector.targetCrashed", session)).deinit();
    (try client.waitEventOn("Inspector.targetCrashed", tab.session)).deinit();
}

test "the workers of pages in processes of their own are targets by names that no page and no other worker has, and a client finds each by its own" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    const allocator = testing.allocator;
    const fixture = try Fixture.start(allocator);
    defer fixture.stop();
    const client = fixture.client;
    var names: [3][32]u8 = undefined;
    var tabs: [names.len]Tab = undefined;
    var count: usize = 0;
    defer for (tabs[0..count]) |tab| tab.deinit();
    var expression: [160]u8 = undefined;
    for (&tabs, &names, 0..) |*tab, *name, i| {
        tab.* = try Tab.open(client, allocator);
        count += 1;
        (try send(client, "Target.setAutoAttach", "{\"autoAttach\":true,\"waitForDebuggerOnStart\":false,\"flatten\":true}", tab.session)).deinit();
        try tab.expect(client, try std.fmt.bufPrint(&expression, "globalThis.w = new Worker(URL.createObjectURL(new Blob(['globalThis.of = \"page {d}\"']))), 'made'", .{i}), "made");
        const attached = try client.waitEventOn("Target.attachedToTarget", tab.session);
        defer attached.deinit();
        name.* = cdp.stringAt(attached.value, "params.targetInfo.targetId").?[0..32].*;
    }
    for (names, 0..) |name, i| {
        for (names[0..i]) |other| try testing.expect(!std.mem.eql(u8, &name, &other));
        // (A name is somebody's half and a number: a tab's, or a count from 1. The first worker of the first tab had that tab's
        // name, for both had one half.)
        for (tabs) |tab| try testing.expect(!std.mem.eql(u8, name[0..16], tab.target[0..16]));
        const session = try attach(client, allocator, &name);
        defer allocator.free(session);
        const worker: Tab = .{ .allocator = allocator, .target = &.{}, .session = session };
        try worker.expect(client, "new Promise((r) => { const look = () => globalThis.of ? r(globalThis.of) : setTimeout(look, 1); look(); })", try std.fmt.bufPrint(&expression, "page {d}", .{i}));
    }
}

test "what a page's thread stands in is answered in its process: a held request, a dialog; its window and its popup are the browser's" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    const allocator = testing.allocator;
    const site = try events.Site.start(allocator, &.{ .{ "/", "a page", "" }, .{ "/popup", "a popup", "" } });
    defer site.stop();
    const fixture = try Fixture.start(allocator);
    defer fixture.stop();
    const client = fixture.client;
    const tab = try Tab.open(client, allocator);
    defer tab.deinit();
    try tab.navigateIn(client, site, "/");
    var command_buffer: [512]u8 = undefined;

    // A request that its script waits for, answered by the client.
    (try send(client, "Fetch.enable", "{\"patterns\":[{\"urlPattern\":\"*/held\"}]}", tab.session)).deinit();
    try client.sendText(try tab.commandText(&command_buffer, 9001, "Runtime.evaluate", "{\"expression\":\"(() => { const x = new XMLHttpRequest(); x.open('GET', '/held', false); x.send(); return x.status + x.responseText; })()\"}"));
    const paused = try client.waitEventOn("Fetch.requestPaused", tab.session);
    defer paused.deinit();
    var buffer: [256]u8 = undefined;
    const fulfilled = try std.fmt.bufPrint(&buffer, "{{\"requestId\":\"{s}\",\"responseCode\":201,\"body\":\"aGVsZA==\"}}", .{cdp.stringAt(paused.value, "params.requestId").?});
    (try send(client, "Fetch.fulfillRequest", fulfilled, tab.session)).deinit();
    try tab.expect(client, "'its script goes on'", "its script goes on");
    (try send(client, "Fetch.disable", "{}", tab.session)).deinit();

    // A dialog.
    (try send(client, "Page.enable", "{}", tab.session)).deinit();
    try client.sendText(try tab.commandText(&command_buffer, 9002, "Runtime.evaluate", "{\"expression\":\"globalThis.said = prompt('?')\"}"));
    (try client.waitEventOn("Page.javascriptDialogOpening", tab.session)).deinit();
    (try send(client, "Page.handleJavaScriptDialog", "{\"accept\":true,\"promptText\":\"an answer\"}", tab.session)).deinit();
    try tab.expect(client, "said", "an answer");

    // Its window.
    const window = try send(client, "Browser.getWindowForTarget", "{}", tab.session);
    defer window.deinit();
    const resized = try std.fmt.bufPrint(&buffer, "{{\"windowId\":{d},\"bounds\":{{\"width\":777,\"height\":555}}}}", .{cdp.at(window.value, "result.windowId").?.integer});
    (try send(client, "Browser.setWindowBounds", resized, tab.session)).deinit();
    try tab.expect(client, "String(outerWidth)", "777");

    // A popup that can reach its opener is in the same process, and a target of its own.
    (try send(client, "Target.setDiscoverTargets", "{\"discover\":true}", "")).deinit();
    _ = client.dropQueued("Target.targetCreated");
    try tab.expect(client, "globalThis.popup = open('/popup'), 'opened'", "opened");
    const created = try client.waitEvent("Target.targetCreated");
    defer created.deinit();
    const target = cdp.stringAt(created.value, "params.targetInfo.targetId").?;
    try testing.expectEqualStrings(tab.target, cdp.stringAt(created.value, "params.targetInfo.openerId").?);
    try testing.expectEqual(try processOf(fixture.server, tab.target), try processOf(fixture.server, target));
    const popup: Tab = .{ .allocator = allocator, .target = @constCast(target), .session = try attach(client, allocator, target) };
    defer allocator.free(popup.session);
    try popup.expect(client, loaded ++ "document.body.textContent + (opener !== null))", "a popuptrue");
}

test "what a page downloads is the browser's to save: its client hears of it, cancels it, and hears of its end when the process goes" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    const allocator = testing.allocator;
    const site = try events.Site.start(allocator, &.{ .{ "/", "a page", "" }, .{ "/long.bin", "twenty bytes and more of them", "Content-Disposition: attachment\r\n" } });
    defer site.stop();
    var tmp = testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    const folder = try tmp.dir.realPathFileAlloc(testing.io, ".", allocator);
    defer allocator.free(folder);
    const fixture = try Fixture.start(allocator);
    defer fixture.stop();
    const client = fixture.client;
    const tab = try Tab.open(client, allocator);
    defer tab.deinit();
    try tab.navigateIn(client, site, "/");
    const allow = try std.fmt.allocPrint(allocator, "{{\"behavior\":\"allowAndName\",\"eventsEnabled\":true,\"downloadPath\":{f}}}", .{std.json.fmt(folder, .{})});
    defer allocator.free(allow);
    (try send(client, "Browser.setDownloadBehavior", allow, "")).deinit();
    try tab.expect(client, "globalThis.save = (href, download) => Object.assign(document.createElement('a'), { href, download }).click(), 'there'", "there");

    // All of it there at once.
    try tab.expect(client, "save('data:text/plain,hello', 'hello.txt'), 'clicked'", "clicked");
    const begun = try client.waitEvent("Browser.downloadWillBegin");
    defer begun.deinit();
    const guid = cdp.stringAt(begun.value, "params.guid").?;
    try testing.expectEqualStrings("hello.txt", cdp.stringAt(begun.value, "params.suggestedFilename").?);
    const done = try waitDownload(client, guid, "completed");
    defer done.deinit();
    const path = try std.fs.path.join(allocator, &.{ folder, guid });
    defer allocator.free(path);
    try testing.expectEqualStrings(path, cdp.stringAt(done.value, "params.filePath").?);
    const saved = try tmp.dir.readFileAlloc(testing.io, guid, allocator, .unlimited);
    defer allocator.free(saved);
    try testing.expectEqualStrings("hello", saved);

    // Two that are on their way: a client cancels the one, and the other ends with its process.
    site.holdHalf("/long.bin", false);
    for ([_]bool{ true, false }) |cancels| {
        try tab.expect(client, "save('/long.bin', ''), 'clicked'", "clicked");
        const long = try client.waitEvent("Browser.downloadWillBegin");
        defer long.deinit();
        const its = cdp.stringAt(long.value, "params.guid").?;
        var buffer: [96]u8 = undefined;
        if (cancels) {
            (try send(client, "Browser.cancelDownload", try std.fmt.bufPrint(&buffer, "{{\"guid\":\"{s}\"}}", .{its}), "")).deinit();
        } else platform.killPageProcess(try processOf(fixture.server, tab.target));
        (try waitDownload(client, its, "canceled")).deinit();
    }
    // Nothing is left of either.
    var files: usize = 0;
    var entries = tmp.dir.iterate();
    while (try entries.next(testing.io)) |_| files += 1;
    try testing.expectEqual(1, files);
}

/// The Browser.downloadProgress of `guid` that has `state`. OWNED.
fn waitDownload(client: *cdp.Client, guid: []const u8, state: []const u8) !Parsed {
    while (true) {
        const event = try client.waitEvent("Browser.downloadProgress");
        if (std.mem.eql(u8, cdp.stringAt(event.value, "params.guid").?, guid) and std.mem.eql(u8, cdp.stringAt(event.value, "params.state").?, state)) return event;
        event.deinit();
    }
}

test "the pages of all browser contexts have as many processes as there may be in all, and share from then on" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    const fixture = try Fixture.startLimited(testing.allocator, .{}, 4);
    defer fixture.stop();
    const made = try send(fixture.client, "Target.createBrowserContext", "{}", "");
    defer made.deinit();
    var buffer: [128]u8 = undefined;
    const own = "{\"url\":\"about:blank\"}";
    const others = try std.fmt.bufPrint(&buffer, "{{\"url\":\"about:blank\",\"browserContextId\":\"{s}\"}}", .{cdp.stringAt(made.value, "result.browserContextId").?});
    var processes: [5]i64 = undefined;
    for (&processes, [_][]const u8{ own, own, others, own, others }) |*process, params| {
        const tab = try Tab.openIn(fixture.client, testing.allocator, params);
        defer tab.deinit();
        try tab.expect(fixture.client, "String(6 * 7)", "42");
        process.* = try processOf(fixture.server, tab.target);
    }
    // The first tab, which the server starts with, has the fourth; the third shares that one, being its context's.
    try testing.expectEqual(@as(usize, 4), fixture.server.renderers.items.len);
    try testing.expect(processes[0] != processes[1] and processes[2] != processes[0] and processes[2] != processes[1] and processes[3] != processes[2]);
    // A context's pages share with none of another's.
    try testing.expectEqual(processes[2], processes[4]);
}

test "a tab whose script hangs in a microtask closes, or goes elsewhere, and the tab that shares its process goes on" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    const fixture = try Fixture.startLimited(testing.allocator, .{}, 1);
    defer fixture.stop();
    const client = fixture.client;
    const other = try Tab.open(client, testing.allocator);
    defer other.deinit();
    try other.expect(client, "'is there'", "is there");
    const process = try processOf(fixture.server, other.target);
    for ([_]bool{ true, false }) |closes| {
        const tab = try Tab.open(client, testing.allocator);
        defer tab.deinit();
        (try send(client, "Runtime.enable", "{}", tab.session)).deinit();
        try testing.expectEqual(process, try processOf(fixture.server, tab.target));
        var buffer: [320]u8 = undefined;
        try client.sendText(try tab.commandText(&buffer, 9001, "Runtime.evaluate", "{\"expression\":\"Promise.resolve().then(() => { console.log('hangs'); for (;;); })\"}"));
        (try client.waitEventOn("Runtime.consoleAPICalled", tab.session)).deinit();
        page_ways.setLimits(fixture.server, .short);
        defer page_ways.setLimits(fixture.server, .{});
        if (closes) {
            (try send(client, "Target.closeTarget", try std.fmt.bufPrint(&buffer, "{{\"targetId\":\"{s}\"}}", .{tab.target}), "")).deinit();
        } else {
            try tab.navigate(client, "data:text/html,<title>there</title>");
            try tab.expect(client, loaded ++ "document.title)", "there");
        }
        try other.expect(client, "'goes on'", "goes on");
        try testing.expectEqual(process, try processOf(fixture.server, other.target));
    }
    try testing.expectEqual(@as(usize, 0), client.dropQueued("Inspector.targetCrashed"));
}

test "a tab that opens, has its client and closes is told to no other page's process" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    const fixture = try Fixture.start(testing.allocator);
    defer fixture.stop();
    const client = fixture.client;
    // Clients that wait for each new worker of their pages, as Playwright does, and one page's that does not.
    const waits = "{\"autoAttach\":true,\"waitForDebuggerOnStart\":true,\"flatten\":true}";
    (try send(client, "Target.setAutoAttach", "{\"autoAttach\":true,\"waitForDebuggerOnStart\":false,\"flatten\":true}", "")).deinit();
    var there: [3]Tab = undefined;
    var opened: usize = 0;
    defer for (there[0..opened]) |tab| tab.deinit();
    for (&there, 0..) |*tab, i| {
        tab.* = try Tab.open(client, testing.allocator);
        opened += 1;
        if (i > 0) (try send(client, "Target.setAutoAttach", waits, tab.session)).deinit();
        try tab.expect(client, "'is there'", "is there");
    }
    var before: [there.len]i64 = undefined;
    for (there, &before) |tab, *said| said.* = (try Look.at(fixture.server, .{ .said_to = tab.target })).?;
    for ([_]bool{ true, false }) |its_client_waits| {
        const next = try Tab.open(client, testing.allocator);
        defer next.deinit();
        if (its_client_waits) (try send(client, "Target.setAutoAttach", waits, next.session)).deinit();
        try next.navigate(client, "data:text/html,<title>next</title>");
        try next.expect(client, loaded ++ "document.title)", "next");
        var buffer: [96]u8 = undefined;
        (try send(client, "Target.closeTarget", try std.fmt.bufPrint(&buffer, "{{\"targetId\":\"{s}\"}}", .{next.target}), "")).deinit();
    }
    for (there, before) |tab, said| try testing.expectEqual(said, (try Look.at(fixture.server, .{ .said_to = tab.target })).?);
}

test "a frame that comes, loads and goes wakes the browser's process a few times, and not with each word that is said of it" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    const site = try events.Site.start(testing.allocator, &.{ .{ "/page", "a page", "" }, .{ "/frame", "a frame", "" } });
    defer site.stop();
    const fixture = try Fixture.start(testing.allocator);
    defer fixture.stop();
    const tab = try Tab.open(fixture.client, testing.allocator);
    defer tab.deinit();
    try tab.navigateIn(fixture.client, site, "/page");
    const frames = 30;
    const before = (try Look.at(fixture.server, .{ .read_of = tab.target })).?;
    try tab.expect(fixture.client, std.fmt.comptimePrint("(async () => {{ for (let i = 0; i < {d}; i++) {{ const frame = document.createElement('iframe'); frame.src = '/frame?' + i; " ++
        "await new Promise(done => {{ frame.onload = done; document.body.append(frame); }}); frame.remove(); await new Promise(done => setTimeout(done)); }} return 'done'; }})()", .{frames}), "done");
    const reads = @as(f64, @floatFromInt((try Look.at(fixture.server, .{ .read_of = tab.target })).? - before)) / frames;
    // It was 15 (its history five times, the service workers' clients five, what it loaded, where it went, the log): each a wake of a thread there.
    errdefer std.debug.print("{d:.1} for each\n", .{reads});
    try testing.expect(reads <= 9);
}

/// Whether a process is a copy of another one: it has begun no program since it was made. Linux's word for it: PF_FORKNOEXEC, among
/// the flags of proc_pid_stat(5), field 9.
fn isCopy(id: i64) !bool {
    var path: [64]u8 = undefined;
    var buffer: [1024]u8 = undefined;
    const text = try std.Io.Dir.cwd().readFile(testing.io, try std.fmt.bufPrint(&path, "/proc/{d}/stat", .{id}), &buffer);
    // The second field is a name in parentheses, and may have any byte in it.
    var fields = std.mem.tokenizeScalar(u8, text[std.mem.lastIndexOfScalar(u8, text, ')').? + 1 ..], ' ');
    for (3..9) |_| _ = fields.next();
    return try std.fmt.parseInt(u32, fields.next().?, 10) & 0x40 != 0;
}

test "a browser begins one program for its pages: the first tab's process is a copy of the one that waits, as the next tab's is (GitHub #2330)" {
    if (comptime platform.capabilities.page_process_copies == .unsupported) return error.SkipZigTest;
    const allocator = testing.allocator;
    const fixture = try Fixture.startWith(allocator, .{ .keeps_one_ready = true });
    defer fixture.stop();
    const first: Tab = try .first(fixture.client, allocator);
    defer first.deinit();
    try first.expect(fixture.client, "String(6 * 7)", "42");
    const waits = try fixture.waitsReady();
    const next: Tab = try .open(fixture.client, allocator);
    defer next.deinit();
    try next.expect(fixture.client, "String(6 * 7)", "42");
    var programs: u32 = 0;
    for ([_]i64{ waits, try processOf(fixture.server, first.target), try processOf(fixture.server, next.target) }) |id| programs += @intFromBool(!try isCopy(id));
    try testing.expectEqual(1, programs);
}

test "a process waits ready for the next tab, and one that was killed as it waited is not missed" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    const fixture = try Fixture.startWith(testing.allocator, .{ .keeps_one_ready = true });
    defer fixture.stop();
    for ([_]bool{ false, true }) |killed| {
        const tab = try Tab.open(fixture.client, testing.allocator);
        defer tab.deinit();
        try tab.expect(fixture.client, "String(6 * 7)", "42");
        const ready = try fixture.heldReady();
        defer ready.release();
        if (killed) {
            platform.killPageProcess(ready.id);
            // It goes a little later: its end of the channel is closed then. (One that is killed as it is taken is a page that crashed.)
            var nothing: [1]u8 = undefined;
            _ = platform.pageChannelRead(ready.channel.stream, &nothing) catch {};
        }
        const next = try Tab.open(fixture.client, testing.allocator);
        defer next.deinit();
        try next.expect(fixture.client, "String(6 * 7)", "42");
        const then = try fixture.heldReady();
        defer then.release();
        const is_copied = then.copier != null;
        try testing.expectEqual(!killed and !is_copied, try processOf(fixture.server, next.target) == ready.id);
        // One that is copied stays for the next.
        if (is_copied) try testing.expectEqual(!killed, then.id == ready.id);
    }
}

/// What the devtools thread is told of the process that waits.
const ReadyWord = struct {
    word: Word,

    const Word = enum {
        /// The system gives no copies, as macOS, or a container that refuses them: each process is a program that is started.
        no_copies,
        /// It has waited for long enough.
        rested,
    };

    pub fn run(self: *const ReadyWord, server: *devtools.Server) void {
        switch (self.word) {
            // (As one that gave none, and so many before it that no other is tried.)
            .no_copies => if (server.ready) |ready| if (ready.copier) |copier| {
                server.barren_copiers = std.math.maxInt(u8) - 1;
                copier.given.store(0, .monotonic);
                copier.is_over.store(true, .release);
            },
            .rested => server.readyRested(),
        }
    }

    fn say(server: *devtools.Server, word: Word) !void {
        if (!server.postTask(ReadyWord, .{ .word = word })) return error.OutOfMemory;
    }
};

/// A server that starts each process, and copies none, and one of them waits.
fn startedAlone(allocator: std.mem.Allocator, stays_ms: ?u32) !*Fixture {
    return startedAloneBeside(allocator, stays_ms, null);
}

fn startedAloneBeside(allocator: std.mem.Allocator, stays_ms: ?u32, between: @FieldType(devtools.remote_renderer.Program, "between")) !*Fixture {
    const fixture = try Fixture.startWith(allocator, .{ .keeps_one_ready = true, .ready_stays_ms = stays_ms, .between = between });
    errdefer fixture.stop();
    try fixture.pagesAnswer();
    (try fixture.heldReady()).release();
    if (comptime devtools.remote_renderer.has_copies) {
        try ReadyWord.say(fixture.server, .no_copies);
        // (The next tab finds that it gives none, and one that was started takes its place.)
        const tab: Tab = try .open(fixture.client, allocator);
        defer tab.deinit();
        try tab.expect(fixture.client, "String(6 * 7)", "42");
    }
    return fixture;
}

test "a process that waits and that nobody takes goes after a while where it was started, and the next tab brings one back (GitHub #2331)" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    const allocator = testing.allocator;
    const fixture = try startedAlone(allocator, null);
    defer fixture.stop();
    for (0..2) |_| {
        const waited = try fixture.waitsReady();
        try ReadyWord.say(fixture.server, .rested);
        try testing.expectEqual(null, try Look.at(fixture.server, .ready));
        // The next tab has a process of its own, and the one after it the one that waited.
        const next: Tab = try .open(fixture.client, allocator);
        defer next.deinit();
        try next.expect(fixture.client, "String(6 * 7)", "42");
        try testing.expect(try processOf(fixture.server, next.target) != waited);
        const waits = try fixture.waitsReady();
        const last: Tab = try .open(fixture.client, allocator);
        defer last.deinit();
        try last.expect(fixture.client, "String(6 * 7)", "42");
        try testing.expectEqual(waits, try processOf(fixture.server, last.target));
    }
}

test "a process that waited goes to the tab that asks for it or goes away, whichever word comes first, and never both (GitHub #2331)" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    const allocator = testing.allocator;
    const fixture = try startedAlone(allocator, null);
    defer fixture.stop();
    (try send(fixture.client, "Target.setDiscoverTargets", "{\"discover\":true}", "")).deinit();
    for ([_]bool{ true, false }) |rests_first| {
        const waited = try fixture.waitsReady();
        if (rests_first) try ReadyWord.say(fixture.server, .rested);
        const tab: Tab = try .open(fixture.client, allocator);
        defer tab.deinit();
        if (!rests_first) try ReadyWord.say(fixture.server, .rested);
        try tab.expect(fixture.client, "String(6 * 7)", "42");
        try testing.expectEqual(!rests_first, try processOf(fixture.server, tab.target) == waited);
        // (What waited next may have been told the second word. The next round begins with one that waits.)
        const another: Tab = try .open(fixture.client, allocator);
        defer another.deinit();
        try another.expect(fixture.client, "String(6 * 7)", "42");
    }
    try testing.expectEqual(0, fixture.client.dropQueued("Target.targetCrashed"));
}

test "a process that waits is let go by itself once its time is over, and one that is copied stays (GitHub #2331)" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    const allocator = testing.allocator;
    // Its time is over as soon as it is there.
    const fixture = try Fixture.startWith(allocator, .{ .keeps_one_ready = true, .ready_stays_ms = 0 });
    defer fixture.stop();
    try fixture.pagesAnswer();
    if (comptime devtools.remote_renderer.has_copies) {
        const waits = try fixture.waitsReady();
        try ReadyWord.say(fixture.server, .rested);
        try testing.expectEqual(waits, try fixture.waitsReady());
        try ReadyWord.say(fixture.server, .no_copies);
    }
    const before = (try Look.at(fixture.server, .rests)).?;
    const tab: Tab = try .open(fixture.client, allocator);
    defer tab.deinit();
    try tab.expect(fixture.client, "String(6 * 7)", "42");
    const until: give_up.Deadline = .default();
    while ((try Look.at(fixture.server, .rests)).? == before or try Look.at(fixture.server, .ready) != null) if (!until.on("a process that waited and has gone")) return error.ItStays;
}

test "the profiler sees what a page does whose process is a copy of the one that waited" {
    if (comptime platform.capabilities.page_process_copies == .unsupported) return error.SkipZigTest;
    const allocator = testing.allocator;
    const fixture = try Fixture.startWith(allocator, .{ .keeps_one_ready = true });
    defer fixture.stop();
    const client = fixture.client;
    const waits = try fixture.heldReady();
    defer waits.release();
    try testing.expect(waits.copier != null);
    const tab = try Tab.open(client, allocator);
    defer tab.deinit();
    for ([_][2][]const u8{
        .{ "Profiler.enable", "{}" },
        .{ "Profiler.setSamplingInterval", "{\"interval\":200}" },
        .{ "Profiler.start", "{}" },
        .{ "Runtime.evaluate", "{\"expression\":\"(function busyWork() { let x = 0; for (let i = 0; i < 5e7; i++) x += Math.sqrt(i ^ x); return x })()\"}" },
    }) |command| (try send(client, command[0], command[1], tab.session)).deinit();
    const stopped = try send(client, "Profiler.stop", "{}", tab.session);
    defer stopped.deinit();
    var its: i64 = 0;
    for (cdp.at(stopped.value, "result.profile.nodes").?.array.items) |node| {
        if (std.mem.eql(u8, cdp.stringAt(node, "callFrame.functionName").?, "busyWork")) its += cdp.at(node, "hitCount").?.integer;
    }
    // (One look at its start and one at its end are the engine's own, whoever sends signals.)
    errdefer std.debug.print("{d} looks at busyWork\n", .{its});
    try testing.expect(its > 5);
}

/// The next page's process is given the number that `target`'s has, as it comes again: as if as many processes had been made between the two as there are
/// numbers for them.
const SameNumber = struct {
    target: []const u8,
    is_over: std.Io.Event = .unset,

    const Task = struct {
        same: *SameNumber,

        pub fn run(self: *const Task, server: *devtools.Server) void {
            for (server.target_list.items) |t| if (t.type == .page and t.id.eql(self.same.target)) {
                const first = t.context.side.remote.?.first_id;
                while (devtools.renderer_messages.firstIdOf(server.processes_made) != first) server.processes_made += 1;
            };
            self.same.is_over.set(testing.io);
        }
    };
};

test "a request that a client holds at the browser's own session goes on in its page, however many pages came and went since an older one was opened" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    const allocator = testing.allocator;
    const site = try events.Site.start(allocator, &.{ .{ "/one", "one", "" }, .{ "/two", "two", "" } });
    defer site.stop();
    const fixture = try Fixture.start(allocator);
    defer fixture.stop();
    const client = fixture.client;
    (try send(client, "Fetch.enable", "{}", "")).deinit();
    var tabs: [2]Tab = undefined;
    var made: usize = 0;
    defer for (tabs[0..made]) |tab| tab.deinit();
    var buffer: [256]u8 = undefined;
    for (&tabs, [_][]const u8{ "/one", "/two" }, 9001..) |*tab, path, id| {
        if (made == 1) {
            var same: SameNumber = .{ .target = tabs[0].target };
            if (!fixture.server.postTask(SameNumber.Task, .{ .same = &same })) return error.OutOfMemory;
            same.is_over.waitUncancelable(testing.io);
        }
        tab.* = try .open(client, allocator);
        made += 1;
        var params: [80]u8 = undefined;
        try client.sendText(try tab.commandText(&buffer, @intCast(id), "Page.navigate", try std.fmt.bufPrint(&params, "{{\"url\":\"http://127.0.0.1:{d}{s}\"}}", .{ site.listener.port(), path })));
    }
    // (Each page asks for its site's icon as well.)
    for ([_][]const u8{ "/one", "/two" }) |path| {
        const held = try client.waitNetworkEventFor("Fetch.requestPaused", .{ .url_suffix = path });
        defer held.deinit();
        errdefer std.debug.print("the request of {s} is {s}\n", .{ path, cdp.stringAt(held.value, "params.requestId").? });
        (try send(client, "Fetch.continueRequest", try std.fmt.bufPrint(&buffer, "{{\"requestId\":\"{s}\"}}", .{cdp.stringAt(held.value, "params.requestId").?}), "")).deinit();
    }
    for (tabs, [_][]const u8{ "one", "two" }, 9001..) |tab, text, id| {
        (try client.answerTo(@intCast(id))).deinit();
        try tab.expect(client, loaded ++ "document.body.textContent)", text);
    }
}

/// Stands before the process that is copied, and keeps the number of its first copy to himself: as where that process ends in the moment in which it has
/// made one. He keeps it until the copy has begun to work, and has said something of its tab.
const NumberLost = struct {
    /// The process's own end of what it is asked over, and the one that the browser has in its place.
    copier: ?platform.PageChannel = null,
    asked: platform.PageChannel = undefined,
    thread: ?std.Thread = null,
    copy: std.atomic.Value(i64) = .init(0),

    fn stand(context: *anyopaque, process: platform.PageProcess) platform.PageProcess {
        const self: *NumberLost = @ptrCast(@alignCast(context));
        if (process.copier.handle < 0 or self.copier != null) return process;
        var pair: [2]std.c.fd_t = undefined;
        if (std.c.socketpair(std.c.AF.UNIX, std.c.SOCK.SEQPACKET | std.c.SOCK.CLOEXEC, 0, &pair) != 0) return process;
        self.copier = process.copier;
        self.asked = .{ .handle = pair[1] };
        self.thread = std.Thread.spawn(.{}, lose, .{self}) catch @panic("no thread for a lost number");
        var its = process;
        its.copier = .{ .handle = pair[0] };
        return its;
    }

    fn lose(self: *NumberLost) void {
        defer platform.pageChannelClose(self.asked);
        const channel = platform.waitForPageCopy(self.asked) catch return;
        defer platform.pageChannelClose(channel);
        const copy = platform.copyPageProcess(self.copier.?, channel) catch 0;
        self.copy.store(copy, .release);
        const waiting: give_up.Deadline = .default();
        while (copy != 0 and unheard(channel) == 0 and waiting.on("the first word of a copy")) std.Io.sleep(testing.io, .fromMilliseconds(1), .awake) catch {};
    }

    /// How many bytes were said at this end that nobody has read (unix(7), SIOCOUTQ).
    fn unheard(channel: platform.PageChannel) c_int {
        var bytes: c_int = 0;
        return if (std.c.ioctl(@intCast(channel.handle), std.os.linux.T.IOCOUTQ, &bytes) == 0) bytes else -1;
    }

    fn end(self: *NumberLost) void {
        if (self.thread) |thread| thread.join();
        if (self.copier) |copier| platform.pageChannelClose(copier);
    }
};

test "a copy whose number nobody heard ends by itself, and the tab that it was made for has another process" {
    if (comptime platform.capabilities.page_process_copies == .unsupported) return error.SkipZigTest;
    var lost: NumberLost = .{};
    defer lost.end();
    const fixture = try Fixture.startWith(testing.allocator, .{ .keeps_one_ready = true, .between = .{ .context = &lost, .stand = NumberLost.stand } });
    defer fixture.stop();
    const client = fixture.client;
    const first = try Tab.open(client, testing.allocator);
    defer first.deinit();
    try first.expect(client, "String(6 * 7)", "42");
    _ = try fixture.waitsReady();
    (try send(client, "Target.setDiscoverTargets", "{\"discover\":true}", "")).deinit();
    const tab = try Tab.open(client, testing.allocator);
    defer tab.deinit();
    // (A tab that has crashed answers nothing until somebody loads it again.)
    var buffer: [256]u8 = undefined;
    try client.sendText(try tab.commandText(&buffer, 9001, "Runtime.evaluate", "{\"expression\":\"String(6 * 7)\"}"));
    while (true) {
        const text = (try client.receive()) orelse return error.ConnectionClosed;
        defer testing.allocator.free(text);
        if (std.mem.indexOf(u8, text, "\"method\":\"Target.targetCrashed\"") != null) return error.TheTabHasCrashed;
        if (std.mem.indexOf(u8, text, "\"id\":9001") == null) continue;
        try testing.expect(std.mem.indexOf(u8, text, "\"value\":\"42\"") != null);
        break;
    }
    const copy = lost.copy.load(.acquire);
    try testing.expect(copy != 0);
    const waiting: give_up.Deadline = .default();
    while (std.c.waitpid(@intCast(copy), null, std.c.W.NOHANG) == 0) {
        if (!waiting.on("the end of a copy that nobody knows")) {
            // (Whoever ends the browser would wait for it for good.)
            platform.killPageProcess(copy);
            return error.StillThere;
        }
        std.Io.sleep(testing.io, .fromMilliseconds(1), .awake) catch {};
    }
    try testing.expect(try processOf(fixture.server, tab.target) != 0);
}

/// The first word of the site's shared worker, or "error" where it did not start.
const worker_says = "new Promise((r) => { const worker = new SharedWorker('/shared.js'); worker.onerror = () => r('error'); worker.port.onmessage = (e) => r(e.data); })";

test "a process that waits and gives no copy is no end of what was to have one: a site's workers and a page have a process that was started for them" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    const allocator = testing.allocator;
    const site = try events.Site.start(allocator, &.{
        .{ "/page", "a page", "" },
        .{ "/shared.js", "onconnect = (e) => e.ports[0].postMessage('here');", "Content-Type: text/javascript\r\n" },
    });
    defer site.stop();
    // It has a thread that who copies it does not know of; or the system ended it as it waited.
    for ([_]bool{ false, true }) |is_killed| {
        if (is_killed and !devtools.remote_renderer.has_copies) continue;
        errdefer std.debug.print("the process that waited {s}\n", .{if (is_killed) "was killed" else "has another thread"});
        const fixture = try Fixture.startWith(allocator, .{ .keeps_one_ready = true, .arguments = if (is_killed) &.{"--type=page"} else &.{ "--type=page", "--has-another-thread" } });
        defer fixture.stop();
        const client = fixture.client;
        (try send(client, "Target.setDiscoverTargets", "{\"discover\":true}", "")).deinit();
        const page = try Tab.open(client, allocator);
        defer page.deinit();
        try page.navigateIn(client, site, "/page");
        for ([_]bool{ true, false }) |for_workers| {
            const waited = try fixture.waitsUnasked();
            defer waited.release();
            if (is_killed) {
                platform.killPageProcess(waited.id);
                // It goes a little later, and its end of this is closed then. (Until it has gone it may take the word that asks for a copy.)
                var nothing: [1]u8 = undefined;
                _ = platform.pageChannelRead(waited.copier.?.end, &nothing) catch {};
            }
            if (for_workers) {
                try page.expect(client, loaded ++ worker_says ++ ")", "here");
                // It was asked, and gave none. (Null where processes are not copied: it is the workers' itself.)
                if (waited.copier) |its| try testing.expect(its.is_over.load(.acquire));
            } else {
                const next = try Tab.open(client, allocator);
                defer next.deinit();
                try next.expect(client, "String(6 * 7)", "42");
                // And another one waits for the next tab.
                try testing.expect(try fixture.waitsReady() != waited.id);
            }
        }
        try testing.expectEqual(0, client.dropQueued("Target.targetCrashed"));
    }
}

/// Whether the site's service worker starts.
const service_worker_says = "navigator.serviceWorker.register('/sw.js').then(() => navigator.serviceWorker.ready).then(() => 'here', (e) => 'error')";
const site_with_workers = [_]events.Page{
    .{ "/page", "a page", "" },
    .{ "/shared.js", "onconnect = (e) => e.ports[0].postMessage('here');", "Content-Type: text/javascript\r\n" },
    .{ "/sw.js", "oninstall = () => {};", "Content-Type: text/javascript\r\n" },
};

test "a site's first worker has another process when the one that waited, which was started and is not copied, has ended (GitHub #2383)" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    const allocator = testing.allocator;
    const site = try events.Site.start(allocator, &site_with_workers);
    defer site.stop();
    for ([_][]const u8{ worker_says, service_worker_says }) |asks| for ([_]bool{ true, false }) |has_gone| {
        errdefer std.debug.print("{s}, the process that waited {s}\n", .{ asks, if (has_gone) "has gone" else "goes as it is taken" });
        const fixture = try startedAlone(allocator, null);
        defer fixture.stop();
        const client = fixture.client;
        const page = try Tab.open(client, allocator);
        defer page.deinit();
        try page.navigateIn(client, site, "/page");
        const waited = try fixture.heldReady();
        defer waited.release();
        try testing.expectEqual(null, waited.copier);
        platform.killPageProcess(waited.id);
        if (has_gone) {
            var nothing: [1]u8 = undefined;
            _ = platform.pageChannelRead(waited.channel.stream, &nothing) catch {};
        }
        var buffer: [512]u8 = undefined;
        try page.expect(client, try std.fmt.bufPrint(&buffer, "{s}{s})", .{ loaded, asks }), "here");
        try testing.expect((try Look.at(fixture.server, .workers)).? != waited.id);
    };
}

/// Ends each process that the server starts from the moment on in which it is told to, before that has said a word.
const EndsEach = struct {
    now: std.atomic.Value(bool) = .init(false),
    ended: std.atomic.Value(u32) = .init(0),

    fn stand(context: *anyopaque, process: platform.PageProcess) platform.PageProcess {
        const self: *EndsEach = @ptrCast(@alignCast(context));
        if (self.now.load(.acquire)) {
            platform.killPageProcess(process.id);
            _ = self.ended.fetchAdd(1, .monotonic);
        }
        return process;
    }
};

test "a site's worker whose processes all end before their first word hears of it after the second, and the next worker is asked for anew (GitHub #2383)" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    const allocator = testing.allocator;
    const site = try events.Site.start(allocator, &site_with_workers);
    defer site.stop();
    var ends: EndsEach = .{};
    const fixture = try startedAloneBeside(allocator, null, .{ .context = &ends, .stand = EndsEach.stand });
    defer fixture.stop();
    const client = fixture.client;
    const page = try Tab.open(client, allocator);
    defer page.deinit();
    try page.navigateIn(client, site, "/page");
    const waited = try fixture.heldReady();
    defer waited.release();
    ends.now.store(true, .release);
    platform.killPageProcess(waited.id);
    try page.expect(client, loaded ++ worker_says ++ ")", "error");
    try testing.expect(ends.ended.load(.monotonic) != 0);
    ends.now.store(false, .release);
    try page.expect(client, loaded ++ worker_says ++ ")", "here");
    try page.expect(client, loaded ++ service_worker_says ++ ")", "here");
}

test "pages whose processes are copies of one draw different random numbers, have threads of the engine's, and one that is killed takes none of the others with it" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    const allocator = testing.allocator;
    const site = try events.Site.start(allocator, &.{.{ "/", "page", "" }});
    defer site.stop();
    const fixture = try Fixture.startWith(allocator, .{ .keeps_one_ready = true });
    defer fixture.stop();
    const client = fixture.client;
    // The first is the one that the browser starts with.
    var tabs: [4]Tab = undefined;
    var made: usize = 0;
    defer for (tabs[0..made]) |tab| tab.deinit();
    for (&tabs, 0..) |*tab, i| {
        tab.* = if (i == 0) try .first(client, allocator) else try .open(client, allocator);
        made += 1;
        try tab.navigateIn(client, site, "/");
        try tab.expect(client, loaded ++ "'loaded')", "loaded");
        _ = try fixture.waitsReady();
    }
    // The numbers that each draws, of the page and of a frame of it, its ids and its keys.
    const drawn = "(async () => { const frame = document.body.appendChild(document.createElement('iframe')), key = await crypto.subtle.generateKey({ name: 'AES-GCM', length: 128 }, true, ['encrypt']), pair = await crypto.subtle.generateKey({ name: 'ECDSA', namedCurve: 'P-256' }, true, ['sign'])," ++
        " told = async (key) => new Uint8Array(await crypto.subtle.exportKey('raw', key)).join(); return [Math.random(), frame.contentWindow.Math.random(), crypto.randomUUID(), crypto.getRandomValues(new Uint32Array(2)).join(), await told(key), await told(pair.publicKey)," ++
        " URL.createObjectURL(new Blob(['a'])).split('/').pop(), new Response(new FormData()).headers.get('content-type').replace(' ', '')].join(' '); })()";
    var seen: std.StringArrayHashMapUnmanaged(void) = .empty;
    defer {
        for (seen.keys()) |key| allocator.free(key);
        seen.deinit(allocator);
    }
    for (tabs) |tab| {
        const answer = try tab.evaluate(client, drawn);
        defer answer.deinit();
        // And what the engine calls itself: a page's objects have it in their names, which no other page's answer to.
        const engine = try send(client, "Runtime.getIsolateId", "{}", tab.session);
        defer engine.deinit();
        const all = try std.mem.concat(allocator, u8, &.{ cdp.stringAt(answer.value, "result.result.value").?, " ", cdp.stringAt(engine.value, "result.id").? });
        defer allocator.free(all);
        var each = std.mem.splitScalar(u8, all, ' ');
        while (each.next()) |number| {
            const copy = try allocator.dupe(u8, number);
            const place = seen.getOrPut(allocator, copy) catch |err| {
                allocator.free(copy);
                return err;
            };
            if (place.found_existing) {
                std.debug.print("two pages drew {s}\n", .{copy});
                allocator.free(copy);
                return error.SameNumber;
            }
        }
    }
    // What the engine does on threads of its own is done: WebAssembly's compiler, and a collection beside the script.
    for (tabs[2..]) |tab| try tab.expect(client, "WebAssembly.compile(new Uint8Array([0, 97, 115, 109, 1, 0, 0, 0])).then((m) => { let kept = []; for (let i = 0; i < 3e5; i++) kept.push({ i }); return String(m instanceof WebAssembly.Module && kept.length); })", "300000");
    platform.killPageProcess(try processOf(fixture.server, tabs[2].target));
    (try client.waitEventOn("Inspector.targetCrashed", tabs[2].session)).deinit();
    for ([_]Tab{ tabs[0], tabs[1], tabs[3] }) |tab| try tab.expect(client, "String(6 * 7)", "42");
    try tabs[2].navigateIn(client, site, "/");
    try tabs[2].expect(client, loaded ++ "'again')", "again");
}

/// What the heap of a page's Browser has drawn: read in the page's process.
const Draws = extern struct {
    /// Which of two buckets each kind of node goes to.
    halves: [2]u64 = @splat(0),
    /// Where its generator stands: which freed memory is let go next.
    order: [4]u64 = @splat(0),

    fn read(context: ?*anyopaque, page: *browser.Browser) void {
        const self: *Draws = @ptrCast(@alignCast(context.?));
        const heap = page.scope.existingHeapEngine().?;
        self.* = .{ .halves = .{ heap.halves.factor, heap.halves.addend }, .order = heap.prng.s };
    }
};

test "pages whose processes are copies of one have a random order of their own in Crane's heap (GitHub #2337)" {
    if (comptime platform.capabilities.page_process_copies == .unsupported) return error.SkipZigTest;
    var fx: events.Fixture = .{ .own_processes = true };
    try fx.start(.{}, &.{});
    defer fx.stop();
    const made = try fx.rec.result(try fx.rec.send("Target.createTarget", "{\"url\":\"about:blank\"}", ""));
    var draws: [2]Draws = .{ .{}, .{} };
    for (&draws, [_][]const u8{ fx.target, made.object.get("targetId").?.string }) |*its, target| {
        const process = try fx.processOf(target);
        try testing.expect(try isCopy(process));
        try fx.looker.look(process, its, Draws.read);
    }
    // (A generator that was never seeded stands at nothing.)
    for (draws) |its| try testing.expect(!std.mem.allEqual(u64, &its.order, 0));
    try testing.expect(draws[0].halves[0] != draws[1].halves[0] and draws[0].halves[1] != draws[1].halves[1]);
    try testing.expect(!std.mem.eql(u64, &draws[0].order, &draws[1].order));
}

/// The sockets that a process has open, by the numbers that the kernel knows them by (Linux).
fn socketsOf(buffer: []u64, id: i64) ![]const u64 {
    var path: [64]u8 = undefined;
    var dir = try std.Io.Dir.cwd().openDir(testing.io, try std.fmt.bufPrint(&path, "/proc/{d}/fd", .{id}), .{ .iterate = true });
    defer dir.close(testing.io);
    var found: usize = 0;
    var files = dir.iterate();
    while (try files.next(testing.io)) |file| {
        var target: [256]u8 = undefined;
        const length = dir.readLink(testing.io, file.name, &target) catch continue;
        const name = target[0..length];
        if (!std.mem.startsWith(u8, name, "socket:[")) continue;
        if (found == buffer.len) return error.TooMany;
        buffer[found] = try std.fmt.parseInt(u64, name["socket:[".len .. name.len - 1], 10);
        found += 1;
    }
    return buffer[0..found];
}

test "a page whose process is a copy has no way to the browser but its own: not the one of the process that was copied, nor the one on which copies are asked for" {
    if (comptime platform.capabilities.page_process_copies == .unsupported) return error.SkipZigTest;
    const allocator = testing.allocator;
    const fixture = try Fixture.startWith(allocator, .{ .keeps_one_ready = true });
    defer fixture.stop();
    const first: Tab = try .first(fixture.client, allocator);
    defer first.deinit();
    const next: Tab = try .open(fixture.client, allocator);
    defer next.deinit();
    for ([_]Tab{ first, next }) |tab| try tab.expect(fixture.client, "String(6 * 7)", "42");
    var buffers: [3][16]u64 = undefined;
    const waits = try socketsOf(&buffers[0], try fixture.waitsReady());
    const firsts = try socketsOf(&buffers[1], try processOf(fixture.server, first.target));
    const nexts = try socketsOf(&buffers[2], try processOf(fixture.server, next.target));
    // Its channel, and the other one.
    try testing.expectEqual(2, waits.len);
    for ([_][]const u64{ firsts, nexts }) |its| try testing.expectEqual(1, its.len);
    try testing.expect(firsts[0] != nexts[0]);
    for (waits) |other| for ([_]u64{ firsts[0], nexts[0] }) |its| try testing.expect(other != its);
}

/// How many pieces of code V8 has made for the page's functions, its baseline compiler's and its optimizing one's: a heap snapshot lists them.
fn compiledCode(client: *cdp.Client, tab: Tab) !usize {
    const allocator = tab.allocator;
    (try send(client, "HeapProfiler.takeHeapSnapshot", "{}", tab.session)).deinit();
    // Its pieces came before the answer.
    var whole: std.ArrayList(u8) = .empty;
    defer whole.deinit(allocator);
    const piece = "HeapProfiler.addHeapSnapshotChunk";
    var pieces: usize = 0;
    for (client.queued.items) |text| pieces += @intFromBool(std.mem.indexOf(u8, text[0..@min(text.len, 100)], piece) != null);
    for (0..pieces) |_| {
        const event = try client.waitEventOn(piece, tab.session);
        defer event.deinit();
        try whole.appendSlice(allocator, cdp.stringAt(event.value, "params.chunk").?);
    }
    const Snapshot = struct { snapshot: struct { meta: struct { node_fields: []const []const u8 } }, nodes: []const u64, strings: []const []const u8 };
    const read = try std.json.parseFromSlice(Snapshot, allocator, whole.items, .{ .ignore_unknown_fields = true });
    defer read.deinit();
    const fields = read.value.snapshot.meta.node_fields;
    const name = for (fields, 0..) |field, i| {
        if (std.mem.eql(u8, field, "name")) break i;
    } else return error.NoNames;
    var found: usize = 0;
    var at = name;
    while (at < read.value.nodes.len) : (at += fields.len) found += @intFromBool(std.mem.eql(u8, read.value.strings[read.value.nodes[at]], "system / InstructionStream"));
    return found;
}

test "V8's optimizing compiler makes code for a page's hot functions in the third tab as in the first, in one process and in processes that are copies" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    const allocator = testing.allocator;
    const functions = 6;
    for ([_]bool{ false, true }) |processes| {
        const profile = try browser.Profile.create(allocator, .{ .watches_memory = false });
        defer profile.release();
        const host: ?*browser.BrowserHost = if (processes) null else try .start(allocator, .{ .profile = profile });
        defer if (host) |its| its.stop();
        if (host) |its| _ = try its.createTab(.{});
        const server = try devtools.Server.start(allocator, page_ways.patient(.{ .port = 0, .default_host = host, .page_processes = if (processes) .{ .keeps_one_ready = true } else null, .default_profile = profile }));
        defer server.stop();
        var path_buffer: [96]u8 = undefined;
        const client = try cdp.Client.openWebSocket(allocator, server.port, try std.fmt.bufPrint(&path_buffer, "/devtools/browser/{s}", .{server.browser_id.slice()}), null);
        defer client.close();
        var tabs: [3]Tab = undefined;
        var made: usize = 0;
        defer for (tabs[0..made]) |tab| tab.deinit();
        for (&tabs) |*tab| {
            tab.* = try .open(client, allocator);
            made += 1;
            // One waits for the next tab from here on, and it is that one's copy where the system has such.
            const waiting: give_up.Deadline = .default();
            while (processes and try Look.at(server, .ready) == null) try waiting.check("a process that waits ready");
        }
        for ([_]Tab{ tabs[0], tabs[2] }) |tab| {
            errdefer std.debug.print("\nthe tab {s}, with processes: {}\n", .{ if (std.mem.eql(u8, tab.target, tabs[0].target)) "that is the first" else "that is the third", processes });
            try tab.expect(client, std.fmt.comptimePrint("globalThis.hot = Array.from({{ length: {d} }}, (_, c) => new Function('n', 'let s = ' + c + '; for (let i = 0; i < n; i++) s = (s + i * 3) | 0; return s;')); String(hot.length)", .{functions}), std.fmt.comptimePrint("{d}", .{functions}));
            const before = try compiledCode(client, tab);
            // A baseline compiler's piece for each, and an optimizing one's, once a thread has had the time for that.
            const compiling: give_up.Deadline = .default();
            while (try compiledCode(client, tab) < before + 2 * functions) {
                try compiling.check("the code of the page's hot functions");
                try tab.expect(client, "for (const f of hot) for (let k = 0; k < 2000; k++) f(1000); 'ran'", "ran");
            }
        }
    }
}

test "the system's memory runs short: the browser tells its pages, and lets the process go that waits ready" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    const fixture = try Fixture.startWith(testing.allocator, .{ .keeps_one_ready = true });
    defer fixture.stop();
    const tab = try Tab.open(fixture.client, testing.allocator);
    defer tab.deinit();
    // (A page that stands only behind the word of the shortage has a process wait behind it again.)
    try fixture.pagesAnswer();
    // Nothing else holds it: a page that is told collects it.
    try tab.expect(fixture.client, "globalThis.weak = new WeakRef({}), 'held'", "held");
    _ = try fixture.waitsReady();
    (try send(fixture.client, "Memory.simulatePressureNotification", "{\"level\":\"critical\"}", "")).deinit();
    try tab.expect(fixture.client, "new Promise((r) => { const look = () => weak.deref() ? setTimeout(look, 1) : r('gone'); look(); })", "gone");
    // (The browser may hear of it after its page has.)
    const ending: give_up.Deadline = .default();
    while (true) {
        if (try Look.at(fixture.server, .ready) == null) break;
        if (!ending.on("the end of the process that waits ready")) return error.StillThere;
    }
    // The next tab starts its own, and one waits behind it again.
    const next = try Tab.open(fixture.client, testing.allocator);
    defer next.deinit();
    try next.expect(fixture.client, "String(6 * 7)", "42");
    _ = try fixture.waitsReady();
}

test "what a page has loaded leaves no memory in the browser's process: what its Profile's heap has free goes back" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    const allocator = testing.allocator;
    const much = try allocator.alloc(u8, 3 << 20);
    defer allocator.free(much);
    @memset(much, 'x');
    const site = try events.Site.start(allocator, &.{ .{ "/page", "<!doctype html><title>page</title>", "" }, .{ "/much", much, "" } });
    defer site.stop();
    const fixture = try Fixture.start(allocator);
    defer fixture.stop();
    // (None where general memory is the host's.)
    const heap = (if (fixture.profile.scope.general) fixture.profile.scope.existingHeapEngine() else null) orelse return error.SkipZigTest;
    // (The network's thread looks after what is left 5 s after a transfer. It was asked for nothing yet.)
    fixture.profile.scope.existing(NetworkContext).?.keeping.look_ns = 20 * std.time.ns_per_ms;
    const tab = try Tab.open(fixture.client, allocator);
    defer tab.deinit();
    try tab.navigateIn(fixture.client, site, "/page");
    try tab.expect(fixture.client, "fetch('/much').then((r) => r.arrayBuffer()).then((b) => String(b.byteLength))", "3145728");
    const waiting: give_up.Deadline = .default();
    while (true) {
        const stats = heap.stats();
        const free = stats.bytes.spans_empty + stats.objects.spans_empty;
        if (free == 0) break;
        waiting.check("the Profile's heap to give back what is free") catch |err| {
            std.debug.print("{d} spans are free and take memory still\n", .{free});
            return err;
        };
        std.Io.sleep(testing.io, .fromMilliseconds(5), .awake) catch {};
    }
}

test "a server that has ended is asked for no process any more, though its Profile and the thread that starts its service workers go on" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    const fixture = try Fixture.start(testing.allocator);
    const profile = fixture.profile;
    profile.retain();
    defer profile.release();
    {
        defer fixture.stop();
        try fixture.pagesAnswer();
    }
    // As that thread asks (service_worker/away_host.zig `start`).
    const processes = profile.scope.existing(WorkerProcesses).?;
    processes.lock();
    defer processes.unlock();
    try testing.expect(processes.maker == null);
    try testing.expectEqual(null, try processes.homeOf("http://a.test"));
}

test "a server that cannot start leaves no page's process behind" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    const fixture = try Fixture.start(testing.allocator);
    defer fixture.stop();
    // Its port is taken; its first page's process has been started by then.
    try testing.expect(std.meta.isError(devtools.Server.start(testing.allocator, .{ .port = fixture.server.port, .page_processes = .{}, .default_profile = fixture.profile })));
}

test "a page that hangs in its first script is the entry that its tab is at, for the browser that is asked meanwhile, and the one that is loaded again" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    const fixture = try Fixture.start(testing.allocator);
    defer fixture.stop();
    const client = fixture.client;
    const tab = try Tab.open(client, testing.allocator);
    defer tab.deinit();
    try tab.navigate(client, "data:text/html,<title>before</title>");
    try tab.expect(client, loaded ++ "document.title)", "before");
    (try send(client, "Runtime.enable", "{}", tab.session)).deinit();
    var buffer: [320]u8 = undefined;
    try client.sendText(try tab.commandText(&buffer, 9001, "Page.navigate", "{\"url\":\"data:text/html,<title>hangs</title><script>console.log('hangs'); while (performance.navigation.type !== 1);</script>\"}"));
    (try client.waitEventOn("Runtime.consoleAPICalled", tab.session)).deinit();
    for ([_][]const u8{ "as it hangs", "as its process has gone", "loaded again" }) |when| {
        errdefer std.debug.print("\n{s}\n", .{when});
        const listed = try send(client, "Page.getNavigationHistory", "{}", tab.session);
        defer listed.deinit();
        const entries = cdp.at(listed.value, "result.entries").?.array.items;
        try testing.expectEqual(@as(i64, @intCast(entries.len - 1)), cdp.at(listed.value, "result.currentIndex").?.integer);
        try testing.expect(std.mem.indexOf(u8, cdp.stringAt(entries[entries.len - 1], "url").?, "hangs") != null);
        if (std.mem.eql(u8, when, "as it hangs")) {
            platform.killPageProcess(try processOf(fixture.server, tab.target));
            (try client.waitEventOn("Inspector.targetCrashed", tab.session)).deinit();
        } else if (std.mem.eql(u8, when, "as its process has gone")) {
            (try send(client, "Page.reload", "{}", tab.session)).deinit();
            // (It says so again, and goes on.)
            (try client.waitEventOn("Runtime.consoleAPICalled", tab.session)).deinit();
            try tab.expect(client, loaded ++ "document.title)", "hangs");
        }
    }
}

test "a page's process is killed: its client hears it, and the other page, its client and the browser go on" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    const fixture = try Fixture.start(testing.allocator);
    defer fixture.stop();
    const one = try Tab.open(fixture.client, testing.allocator);
    defer one.deinit();
    // (One that goes before it has said a word is replaced by another, and nobody hears of it.)
    try one.expect(fixture.client, "String(6 * 7)", "42");
    // The other page works, for a client of its own.
    const second = try fixture.connect();
    defer second.close();
    const other = try Tab.open(second, testing.allocator);
    defer other.deinit();
    try other.navigate(second, "data:text/html,<title>other</title><script>let turns = 0; const c = new MessageChannel(); c.port1.onmessage = () => { turns++; c.port2.postMessage(0); }; c.port2.postMessage(0);</script>");
    try other.expect(second, "new Promise((r) => { const look = () => typeof turns !== 'undefined' && turns > 10 ? r('it works') : setTimeout(look, 1); look(); })", "it works");

    platform.killPageProcess(try processOf(fixture.server, one.target));
    const told = try fixture.client.waitEventOn("Inspector.targetCrashed", one.session);
    told.deinit();

    // The page beside it has gone on, and goes on.
    try other.expect(second, "new Promise((r) => { const from = turns, look = () => turns > from + 10 ? r('it works') : setTimeout(look, 1); look(); })", "it works");
    // So do the killed page's client and the browser: a new tab, and the killed one again.
    const third = try Tab.open(fixture.client, testing.allocator);
    defer third.deinit();
    try third.expect(fixture.client, "String(6 * 7)", "42");
    (try send(fixture.client, "Page.reload", "{}", one.session)).deinit();
    try one.expect(fixture.client, "String(1 + 1)", "2");
}

test "a navigation that a page's process had not answered as it was killed is carried out by the next one" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    const fixture = try Fixture.start(testing.allocator);
    defer fixture.stop();
    const client = fixture.client;
    const tab = try Tab.open(client, testing.allocator);
    defer tab.deinit();
    // It is there, and its thread stands in a script, and takes nothing more of what it is told.
    try tab.expect(client, "String(6 * 7)", "42");
    var buffer: [256]u8 = undefined;
    try client.sendText(try tab.commandText(&buffer, 9001, "Runtime.evaluate", "{\"expression\":\"while (true);\"}"));
    try client.sendText(try tab.commandText(&buffer, 9002, "Page.navigate", "{\"url\":\"data:text/html,<title>again</title>\"}"));
    // The browser has handed both on once it answers this.
    (try send(client, "Browser.getVersion", "{}", "")).deinit();
    platform.killPageProcess(try processOf(fixture.server, tab.target));

    const navigated = try client.answerTo(9002);
    defer navigated.deinit();
    try testing.expect(cdp.stringAt(navigated.value, "result.frameId") != null);
    try tab.expect(client, loaded ++ "document.title)", "again");
    // The script that it stood in has gone with it.
    const script = try client.answerTo(9001);
    defer script.deinit();
    try testing.expectEqualStrings("Target crashed", cdp.stringAt(script.value, "error.message").?);
}

test "a navigation that was asked for before its tab was there is carried out by the next process too" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    const fixture = try Fixture.start(testing.allocator);
    defer fixture.stop();
    const client = fixture.client;
    var buffer: [256]u8 = undefined;
    const looking: give_up.Deadline = .default();
    const tab = while (true) {
        const tab = try Tab.open(client, testing.allocator);
        errdefer tab.deinit();
        try client.sendText(try tab.commandText(&buffer, 9001, "Runtime.evaluate", "{\"expression\":\"while (true);\"}"));
        try client.sendText(try tab.commandText(&buffer, 9002, "Page.navigate", "{\"url\":\"data:text/html,<title>again</title>\"}"));
        // Its process has only just been started, as a rule, and what is asked of it waits in the browser.
        if ((try Look.at(fixture.server, .{ .is_pending = tab.target })).? == 1) break tab;
        if (!looking.on("a tab whose client asks before it is there")) return error.NeverPending;
        tab.deinit();
    };
    defer tab.deinit();
    // It is there now, and has been told all of it.
    const waiting: give_up.Deadline = .default();
    while ((try Look.at(fixture.server, .{ .is_pending = tab.target })).? == 1) if (!waiting.on("the tab")) return error.NotMade;
    platform.killPageProcess(try processOf(fixture.server, tab.target));

    const navigated = try client.answerTo(9002);
    defer navigated.deinit();
    try testing.expect(cdp.stringAt(navigated.value, "result.frameId") != null);
    try tab.expect(client, loaded ++ "document.title)", "again");
}
