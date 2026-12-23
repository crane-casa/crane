//! What a page session hears when the back/forward cache shows a page again,
//! and when a traversal has to load one, beside what Chrome's session hears
//! (GitHub #567, #449, #884).
//!
//! The lists are Chrome for Testing 160.0.8195.19's, headless, with its
//! back/forward cache on, from one raw CDP session over the pages below
//! (wpt-results/lanes/str652/old3-evidence/chrome160-{restore,domains,late,
//! kinds,state,crash}.txt and old4-evidence/chrome160-inframe.txt). A line that begins
//! with "+" is Crane's alone:
//! - the page that is left says its pagehide, for it is the same renderer:
//!   Chrome's session has gone over to the other page's by then;
//! - once Chrome's list is through, what Chrome leaves out ([ruling
//!   str652-55]; docs/deviations.md): the frames that came back with the page,
//!   each with its contexts, and how far each document has come. Playwright
//!   and Puppeteer forget the page's frames at the main frame's frameNavigated,
//!   and Playwright's goBack() waits for a "load" that comes after it: over a
//!   connection to Chrome 160 it waits until its timeout.
//! The answers of the commands are left out of the comparison (Chrome's
//! browser process tells of a navigation before its renderer has answered the
//! script that asked for it), and so are the paints and the network's quiet,
//! which come when they come.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const browser_mod = @import("browser");
const devtools = @import("devtools");
const cdp = @import("cdp_client.zig");
const replay = @import("cdpr_replay.zig");
const LoopbackListener = @import("loopback_listener").LoopbackListener;

// ============================================================================
// The pages
// ============================================================================

/// The probe's page: it says when it runs, is shown and is left.
fn markup(comptime name: []const u8, comptime more: []const u8) []const u8 {
    return "<!doctype html><title>" ++ name ++ "</title><script>console.log('" ++ name ++ " runs');" ++
        "addEventListener('pageshow', e => console.log('" ++ name ++ " pageshow', e.persisted));" ++
        "addEventListener('pagehide', e => console.log('" ++ name ++ " pagehide', e.persisted));</script><p>" ++ name ++ "</p>" ++ more;
}

const pages = [_]struct { []const u8, []const u8 }{
    .{ "/a", markup("a", "") },
    .{ "/b", markup("b", "") },
    .{ "/c", markup("c", "") },
    .{ "/framed", markup("framed", "<iframe src=/f1></iframe>") },
    .{ "/nested", "<!doctype html><title>nested</title><iframe name=one src=/framed></iframe>" },
    .{ "/f1", "<!doctype html><title>f1</title>f1" },
    .{ "/f2", "<!doctype html><title>f2</title>f2" },
    .{ "/f3", "<!doctype html><title>f3</title>f3" },
    .{ "/form", "<!doctype html><title>form</title><form method=post action=/posted><input name=p value=1></form>" },
    .{ "/posted", "<!doctype html><title>posted</title>posted" },
    .{ "/styled", "<!doctype html><title>styled</title><style id=s>p { color: red }</style><p>styled" },
    .{ "/work", "<!doctype html><title>work</title><script>function work(n) {\n  return n;\n}</script>" },
};

/// A loopback server of the pages, each request on a thread of its own with
/// `Connection: close` (cdp450_site.zig's shape).
const Site = struct {
    allocator: Allocator,
    listener: LoopbackListener,
    thread: ?std.Thread = null,
    active: std.atomic.Value(u32) = .init(0),

    fn start(allocator: Allocator) !*Site {
        const self = try allocator.create(Site);
        errdefer allocator.destroy(self);
        self.* = .{ .allocator = allocator, .listener = try LoopbackListener.open(.{}) };
        errdefer self.listener.close();
        self.thread = try std.Thread.spawn(.{}, serve, .{self});
        return self;
    }

    fn stop(self: *Site) void {
        self.listener.stop();
        self.thread.?.join();
        self.listener.close();
        while (self.active.load(.acquire) != 0) std.Thread.yield() catch {};
        self.allocator.destroy(self);
    }

    fn serve(self: *Site) void {
        while (self.listener.accept()) |stream| {
            _ = self.active.fetchAdd(1, .acq_rel);
            const thread = std.Thread.spawn(.{}, answerAndClose, .{ self, stream }) catch {
                _ = self.active.fetchSub(1, .acq_rel);
                stream.close(std.testing.io);
                continue;
            };
            thread.detach();
        }
    }

    fn answerAndClose(self: *Site, stream: std.Io.net.Stream) void {
        defer _ = self.active.fetchSub(1, .acq_rel);
        defer stream.close(std.testing.io);
        answer(stream) catch {};
    }

    fn answer(stream: std.Io.net.Stream) !void {
        var input: [8192]u8 = undefined;
        var reader = stream.reader(std.testing.io, &input);
        while (std.mem.indexOf(u8, reader.interface.buffered(), "\r\n\r\n") == null) try reader.interface.fillMore();
        const head_len = std.mem.indexOf(u8, reader.interface.buffered(), "\r\n\r\n").? + 4;
        const head = reader.interface.buffered()[0..head_len];
        // The form's body, before the answer.
        const post = std.mem.startsWith(u8, head, "POST ");
        while (post and reader.interface.buffered().len < head_len + "p=1".len) try reader.interface.fillMore();
        var parts = std.mem.tokenizeScalar(u8, head[0..std.mem.indexOf(u8, head, "\r\n").?], ' ');
        _ = parts.next() orelse return;
        const target = parts.next() orelse return;
        const path = if (std.mem.indexOfScalar(u8, target, '?')) |q| target[0..q] else target;
        var output: [2048]u8 = undefined;
        var writer = stream.writer(std.testing.io, &output);
        const out = &writer.interface;
        for (pages) |page| if (std.mem.eql(u8, page[0], path)) {
            try out.print("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: {d}\r\nConnection: close\r\n\r\n{s}", .{ page[1].len, page[1] });
            return out.flush();
        };
        // No error for a favicon: a failed resource is a Log entry.
        try out.writeAll(if (std.mem.eql(u8, path, "/favicon.ico")) "HTTP/1.1 204 No Content\r\nConnection: close\r\n\r\n" else "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
        return out.flush();
    }
};

// ============================================================================
// A page session and what it hears
// ============================================================================

const memory_limit = 48 * 1024 * 1024;

/// A Browser with one tab, the remote end on it - with room for the renderer
/// that a crashed tab is loaded again in - a client, and a session on the tab.
const Fixture = struct {
    gpa: replay.LeakChecked = .init,
    arena_state: std.heap.ArenaAllocator = undefined,
    site: *Site = undefined,
    profile: *browser_mod.Profile = undefined,
    host: *browser_mod.BrowserHost = undefined,
    tab: browser_mod.Browser.TabId = 0,
    server: *devtools.Server = undefined,
    client: *cdp.Client = undefined,
    rec: replay.Recorder = undefined,
    origin: []const u8 = "",
    target: []const u8 = "",
    session: []const u8 = "",
    /// How much of the log `heard` has told.
    told: usize = 0,
    /// A loader's, a frame's and a context's ids as they are first told: L1,
    /// L2; F1; C1.
    names: std.StringArrayHashMapUnmanaged([]const u8) = .empty,

    fn start(self: *Fixture, config: browser_mod.BrowserConfig) !void {
        const allocator = self.gpa.allocator();
        self.arena_state = .init(allocator);
        errdefer self.arena_state.deinit();
        self.site = try Site.start(allocator);
        errdefer self.site.stop();
        self.profile = try browser_mod.Profile.create(allocator, .{});
        errdefer self.profile.release();
        var own = config;
        own.profile = self.profile;
        self.host = try browser_mod.BrowserHost.start(allocator, own);
        errdefer self.host.stop();
        self.tab = try self.host.createTab(.{});
        self.server = try devtools.Server.start(allocator, .{ .port = 0, .default_host = self.host, .default_profile = self.profile, .renderer_limit = 2, .context_config = config });
        errdefer self.server.stop();
        const arena = self.arena_state.allocator();
        self.client = try cdp.Client.openWebSocket(allocator, self.server.port, try std.fmt.allocPrint(arena, "/devtools/browser/{s}", .{self.server.browser_id.slice()}), null);
        errdefer self.client.close();
        self.rec = .init(allocator, self.client);
        self.origin = try std.fmt.allocPrint(arena, "http://127.0.0.1:{d}", .{self.site.listener.port()});
        const targets = try self.rec.result(try self.rec.send("Target.getTargets", "{}", ""));
        for (targets.object.get("targetInfos").?.array.items) |info| {
            if (std.mem.eql(u8, info.object.get("type").?.string, "page")) self.target = info.object.get("targetId").?.string;
        }
        self.session = try self.attach();
    }

    fn attach(self: *Fixture) ![]const u8 {
        const arena = self.arena_state.allocator();
        const attached = try self.rec.result(try self.rec.send("Target.attachToTarget", try std.fmt.allocPrint(arena, "{{\"targetId\":\"{s}\",\"flatten\":true}}", .{self.target}), ""));
        return arena.dupe(u8, attached.object.get("sessionId").?.string);
    }

    fn stop(self: *Fixture) void {
        self.rec.deinit();
        self.client.close();
        self.server.stop();
        self.host.stop();
        self.profile.release();
        self.site.stop();
        self.arena_state.deinit();
        testing.expect(self.gpa.deinit() == .ok) catch @panic("leak");
    }

    /// `method`'s result on the session.
    fn call(self: *Fixture, method: []const u8, params: []const u8) !std.json.Value {
        return self.rec.result(try self.rec.send(method, params, self.session));
    }

    /// The domains of the probe's session.
    fn enable(self: *Fixture) !void {
        for ([_][]const u8{ "Page.enable", "Runtime.enable" }) |method| _ = try self.call(method, "{}");
        _ = try self.call("Page.setLifecycleEventsEnabled", "{\"enabled\":true}");
        try self.skip();
        // The first page's are the first that a test names.
        self.names.clearRetainingCapacity();
    }

    fn evaluate(self: *Fixture, expression: []const u8) ![]const u8 {
        const arena = self.arena_state.allocator();
        const answer = try self.call("Runtime.evaluate", try std.fmt.allocPrint(arena, "{{\"expression\":{f},\"returnByValue\":true}}", .{std.json.fmt(expression, .{})}));
        if (cdp.at(answer, "exceptionDetails")) |details| {
            std.debug.print("{s}: {f}\n", .{ expression, std.json.fmt(details, .{}) });
            return error.ScriptThrew;
        }
        return arena.dupe(u8, cdp.stringAt(answer, "result.value") orelse "");
    }

    /// Run `expression` and wait until the tab has stopped loading.
    fn run(self: *Fixture, expression: []const u8) !void {
        _ = try self.evaluate(expression);
        try self.settle();
    }

    fn navigate(self: *Fixture, to: []const u8) !void {
        const arena = self.arena_state.allocator();
        const url = if (to[0] == '/') try std.fmt.allocPrint(arena, "{s}{s}", .{ self.origin, to }) else to;
        _ = try self.call("Page.navigate", try std.fmt.allocPrint(arena, "{{\"url\":\"{s}\"}}", .{url}));
        try self.settle();
    }

    /// Read until the tab's traversal, reload or load has gone through: two
    /// evaluations in a loaded document with nothing on its way, the second
    /// from a task of the page's own after the first.
    fn settle(self: *Fixture) !void {
        for (0..2000) |_| {
            const arena = self.arena_state.allocator();
            const id = try self.rec.send("Runtime.evaluate", try std.fmt.allocPrint(arena, "{{\"expression\":{f},\"awaitPromise\":true,\"returnByValue\":true}}", .{std.json.fmt(
                \\new Promise(done => {
                \\  const loaded = w => w.document.readyState === 'complete' && [...w.document.querySelectorAll('iframe')].every(f => loaded(f.contentWindow));
                \\  setTimeout(() => setTimeout(() => done(String(loaded(window))), 20), 20);
                \\})
            , .{})}), self.session);
            const answer = self.rec.at(try self.rec.awaitResponse(id));
            // The document it ran in may have gone meanwhile: again.
            if (cdp.stringAt(answer, "result.result.value")) |value| if (std.mem.eql(u8, value, "true")) return;
        }
        return error.NeverSettled;
    }

    // ------------------------------------------------------------------------

    /// What came so far is told: its ids have their names, and nothing of it
    /// is in the next `expectHeard`.
    fn skip(self: *Fixture) !void {
        _ = try self.heard(.{});
    }

    const Only = struct {
        /// These events, or every one.
        methods: []const []const u8 = &.{},
        /// The session, or the fixture's.
        session: ?[]const u8 = null,
    };

    /// The events since the last call, a line each, as the probe writes them.
    fn heard(self: *Fixture, only: Only) ![]const u8 {
        const arena = self.arena_state.allocator();
        var out: std.ArrayList(u8) = .empty;
        defer self.told = self.rec.log.items.len;
        for (self.rec.log.items[self.told..]) |message| {
            const method = cdp.stringAt(message.value, "method") orelse continue;
            if (!std.mem.eql(u8, cdp.stringAt(message.value, "sessionId") orelse "", only.session orelse self.session)) continue;
            const text = try self.line(method, message.value) orelse continue;
            if (only.methods.len > 0) for (only.methods) |wanted| {
                if (std.mem.startsWith(u8, text, wanted)) break;
            } else continue;
            if (out.items.len > 0) try out.append(arena, '\n');
            try out.appendSlice(arena, text);
        }
        return out.items;
    }

    fn name(self: *Fixture, kind: u8, id: []const u8) ![]const u8 {
        const arena = self.arena_state.allocator();
        const key = try std.fmt.allocPrint(arena, "{c}{s}", .{ kind, id });
        const slot = try self.names.getOrPut(arena, key);
        if (!slot.found_existing) {
            var count: usize = 0;
            for (self.names.keys()) |other| count += @intFromBool(other[0] == kind);
            slot.value_ptr.* = try std.fmt.allocPrint(arena, "{c}{d}", .{ kind, count });
        }
        return slot.value_ptr.*;
    }

    fn path(self: *Fixture, url: []const u8) []const u8 {
        return if (std.mem.startsWith(u8, url, self.origin)) url[self.origin.len..] else url;
    }

    fn line(self: *Fixture, method: []const u8, message: std.json.Value) !?[]const u8 {
        const arena = self.arena_state.allocator();
        const short = method[std.mem.indexOfScalar(u8, method, '.').? + 1 ..];
        const Is = struct {
            fn one(what: []const u8, of: []const []const u8) bool {
                for (of) |other| if (std.mem.eql(u8, what, other)) return true;
                return false;
            }
        };
        const text = struct {
            fn at(from: std.json.Value, comptime field: []const u8) []const u8 {
                return cdp.stringAt(from, "params." ++ field) orelse "";
            }
        }.at;
        if (std.mem.eql(u8, short, "lifecycleEvent")) {
            if (Is.one(text(message, "name"), &.{ "networkAlmostIdle", "networkIdle" })) return null;
            return try std.fmt.allocPrint(arena, "lifecycle {s} {s} {s}", .{ text(message, "name"), try self.name('L', text(message, "loaderId")), try self.name('F', text(message, "frameId")) });
        }
        if (std.mem.eql(u8, short, "frameNavigated"))
            return try std.fmt.allocPrint(arena, "frameNavigated {s} {s} {s} {s}", .{ text(message, "type"), try self.name('F', text(message, "frame.id")), try self.name('L', text(message, "frame.loaderId")), self.path(text(message, "frame.url")) });
        if (std.mem.eql(u8, short, "frameStartedNavigating"))
            return try std.fmt.allocPrint(arena, "frameStartedNavigating {s} {s} {s} {s}", .{ text(message, "navigationType"), try self.name('F', text(message, "frameId")), try self.name('L', text(message, "loaderId")), self.path(text(message, "url")) });
        if (std.mem.eql(u8, short, "frameRequestedNavigation"))
            return try std.fmt.allocPrint(arena, "frameRequestedNavigation {s} {s} {s}", .{ text(message, "reason"), try self.name('F', text(message, "frameId")), self.path(text(message, "url")) });
        if (Is.one(short, &.{ "frameStartedLoading", "frameStoppedLoading", "frameAttached", "frameDetached" }))
            return try std.fmt.allocPrint(arena, "{s} {s}", .{ short, try self.name('F', text(message, "frameId")) });
        if (std.mem.eql(u8, short, "executionContextCreated"))
            return try std.fmt.allocPrint(arena, "contextCreated {s} {s}{s}", .{ try self.name('C', text(message, "context.uniqueId")), try self.name('F', text(message, "context.auxData.frameId")), if (cdp.at(message, "params.context.auxData.isDefault").?.bool) "" else " other world" });
        if (std.mem.eql(u8, short, "executionContextDestroyed"))
            return try std.fmt.allocPrint(arena, "contextDestroyed {s}", .{try self.name('C', text(message, "executionContextUniqueId"))});
        if (std.mem.eql(u8, short, "consoleAPICalled")) {
            var said: std.ArrayList(u8) = .empty;
            try said.appendSlice(arena, "console");
            for (cdp.at(message, "params.args").?.array.items) |arg| switch (cdp.at(arg, "value") orelse .null) {
                .string => |s| try said.print(arena, " {s}", .{s}),
                .bool => |b| try said.print(arena, " {}", .{b}),
                else => {},
            };
            return said.items;
        }
        if (std.mem.eql(u8, short, "navigatedWithinDocument"))
            return try std.fmt.allocPrint(arena, "navigatedWithinDocument {s} {s}", .{ text(message, "navigationType"), self.path(text(message, "url")) });
        if (std.mem.eql(u8, short, "scriptParsed")) return try std.fmt.allocPrint(arena, "scriptParsed {s}", .{self.path(text(message, "url"))});
        if (std.mem.eql(u8, short, "entryAdded")) return try std.fmt.allocPrint(arena, "log entry {s} {s}", .{ text(message, "entry.source"), text(message, "entry.text") });
        if (std.mem.eql(u8, short, "styleSheetAdded")) return "styleSheetAdded";
        if (std.mem.eql(u8, short, "backForwardCacheNotUsed")) {
            var said: std.ArrayList(u8) = .empty;
            try said.print(arena, "backForwardCacheNotUsed {s} {s}", .{ try self.name('F', text(message, "frameId")), try self.name('L', text(message, "loaderId")) });
            for (cdp.at(message, "params.notRestoredExplanations").?.array.items) |why| try said.print(arena, " {s} {s}", .{ cdp.stringAt(why, "type").?, cdp.stringAt(why, "reason").? });
            try said.appendSlice(arena, " tree");
            try self.tree(&said, cdp.at(message, "params.notRestoredExplanationsTree").?);
            return said.items;
        }
        if (Is.one(short, &.{ "executionContextsCleared", "domContentEventFired", "loadEventFired", "documentUpdated" })) return try arena.dupe(u8, short);
        return null;
    }

    fn tree(self: *Fixture, said: *std.ArrayList(u8), node: std.json.Value) !void {
        const arena = self.arena_state.allocator();
        try said.print(arena, " {s}", .{self.path(cdp.stringAt(node, "url").?)});
        for (cdp.at(node, "explanations").?.array.items) |why| try said.print(arena, " {s}", .{cdp.stringAt(why, "reason").?});
        for (cdp.at(node, "children").?.array.items) |child| {
            try said.appendSlice(arena, " [");
            try self.tree(said, child);
            try said.appendSlice(arena, " ]");
        }
    }

    /// The events since the last call are `chrome`'s, with the "+" lines
    /// between them.
    fn expectHeard(self: *Fixture, chrome: []const u8, only: Only) !void {
        const arena = self.arena_state.allocator();
        var expected: std.ArrayList(u8) = .empty;
        var lines = std.mem.splitScalar(u8, chrome, '\n');
        while (lines.next()) |one| {
            if (expected.items.len > 0) try expected.append(arena, '\n');
            try expected.appendSlice(arena, if (std.mem.startsWith(u8, one, "+ ")) one[2..] else one);
        }
        try testing.expectEqualStrings(expected.items, try self.heard(only));
    }

    /// Page.getNavigationHistory's entries: the current one with a star, each
    /// "<path> <title>".
    fn history(self: *Fixture) ![]const u8 {
        const arena = self.arena_state.allocator();
        const answer = try self.call("Page.getNavigationHistory", "{}");
        var out: std.ArrayList(u8) = .empty;
        for (answer.object.get("entries").?.array.items, 0..) |entry, i| {
            if (i > 0) try out.appendSlice(arena, ", ");
            try out.print(arena, "{s}{s} {s}", .{ if (@as(i64, @intCast(i)) == answer.object.get("currentIndex").?.integer) "*" else "", self.path(cdp.stringAt(entry, "url").?), cdp.stringAt(entry, "title").? });
        }
        return out.items;
    }

    fn goToEntry(self: *Fixture, from_current: i64) !void {
        const arena = self.arena_state.allocator();
        const answer = try self.call("Page.getNavigationHistory", "{}");
        const index: usize = @intCast(answer.object.get("currentIndex").?.integer + from_current);
        const id = answer.object.get("entries").?.array.items[index].object.get("id").?.integer;
        _ = try self.call("Page.navigateToHistoryEntry", try std.fmt.allocPrint(arena, "{{\"entryId\":{d}}}", .{id}));
        try self.settle();
    }
};

// ============================================================================
// Chrome's lists
// ============================================================================

test "a page that the back/forward cache shows again: the start of the traversal, the page's contexts and console as they were, its pageshow, and its frameNavigated with its own loader id, as Chrome tells them" {
    var f: Fixture = .{};
    try f.start(.{});
    defer f.stop();
    try f.enable();
    try f.navigate("/a");
    try f.expectHeard(
        \\frameStartedNavigating differentDocument F1 L1 /a
        \\frameStartedLoading F1
        \\lifecycle init L1 F1
        \\executionContextsCleared
        \\frameNavigated Navigation F1 L1 /a
        \\contextCreated C1 F1
        \\console a runs
        \\domContentEventFired
        \\lifecycle DOMContentLoaded L1 F1
        \\loadEventFired
        \\lifecycle load L1 F1
        \\console a pageshow false
        \\frameStoppedLoading F1
    , .{});
    try f.navigate("/b");
    try f.skip();
    try f.run("history.back()");
    try f.expectHeard(
        \\frameStartedNavigating historyDifferentDocument F1 L3 /a
        \\frameStartedLoading F1
        \\+ console b pagehide true
        \\frameStoppedLoading F1
        \\executionContextsCleared
        \\contextCreated C1 F1
        \\console a runs
        \\console a pageshow false
        \\console a pagehide true
        \\console a pageshow true
        \\frameNavigated BackForwardCacheRestore F1 L1 /a
        \\+ lifecycle DOMContentLoaded L1 F1
        \\+ lifecycle load L1 F1
    , .{});
    try f.run("history.forward()");
    try f.expectHeard(
        \\frameStartedNavigating historyDifferentDocument F1 L4 /b
        \\frameStartedLoading F1
        \\+ console a pagehide true
        \\frameStoppedLoading F1
        \\executionContextsCleared
        \\contextCreated C2 F1
        \\console b runs
        \\console b pageshow false
        \\console b pagehide true
        \\console b pageshow true
        \\frameNavigated BackForwardCacheRestore F1 L2 /b
        \\+ lifecycle DOMContentLoaded L2 F1
        \\+ lifecycle load L2 F1
    , .{});
    try f.goToEntry(-1);
    try f.expectHeard(
        \\frameStartedNavigating historyDifferentDocument F1 L5 /a
        \\frameStartedLoading F1
        \\+ console b pagehide true
        \\frameStoppedLoading F1
        \\executionContextsCleared
        \\contextCreated C1 F1
        \\console a runs
        \\console a pageshow false
        \\console a pagehide true
        \\console a pageshow true
        \\console a pagehide true
        \\console a pageshow true
        \\frameNavigated BackForwardCacheRestore F1 L1 /a
        \\+ lifecycle DOMContentLoaded L1 F1
        \\+ lifecycle load L1 F1
    , .{});
    // The contexts and the scripts' values are the page's own.
    try testing.expectEqualStrings("a", try f.evaluate("document.title"));
}

test "the frames of a page that is shown again are told after it, each before its contexts, and a click in one finds it" {
    var f: Fixture = .{};
    try f.start(.{});
    defer f.stop();
    try f.enable();
    try f.navigate("/nested");
    try f.skip();
    try f.navigate("/b");
    try f.skip();
    try f.run("history.back()");
    try f.expectHeard(
        \\frameStartedNavigating historyDifferentDocument F1 L7 /nested
        \\frameStartedLoading F1
        \\+ console b pagehide true
        \\frameStoppedLoading F1
        \\executionContextsCleared
        \\contextCreated C1 F1
        \\console framed runs
        \\console framed pageshow false
        \\console framed pagehide true
        \\console framed pageshow true
        \\frameNavigated BackForwardCacheRestore F1 L1 /nested
        \\+ frameAttached F2
        \\+ frameNavigated BackForwardCacheRestore F2 L3 /framed
        \\+ contextCreated C2 F2
        \\+ frameAttached F3
        \\+ frameNavigated BackForwardCacheRestore F3 L5 /f1
        \\+ contextCreated C3 F3
        \\+ lifecycle DOMContentLoaded L1 F1
        \\+ lifecycle load L1 F1
        \\+ lifecycle DOMContentLoaded L3 F2
        \\+ lifecycle load L3 F2
        \\+ lifecycle DOMContentLoaded L5 F3
        \\+ lifecycle load L5 F3
    , .{});
    // The context that was told is the frame's: its id is good.
    const from = f.rec.log.items.len;
    _ = try f.call("Runtime.disable", "{}");
    _ = try f.call("Runtime.enable", "{}");
    var found = false;
    for (f.rec.log.items[from..]) |message| {
        if (!std.mem.eql(u8, cdp.stringAt(message.value, "method") orelse "", "Runtime.executionContextCreated")) continue;
        const context = cdp.at(message.value, "params.context").?;
        const arena = f.arena_state.allocator();
        const answer = try f.call("Runtime.evaluate", try std.fmt.allocPrint(arena, "{{\"expression\":\"location.pathname\",\"contextId\":{d}}}", .{context.object.get("id").?.integer}));
        if (std.mem.eql(u8, cdp.stringAt(answer, "result.value").?, "/f1")) found = true;
    }
    try testing.expect(found);
}

test "every domain that has something to say of a page says it again when the page is shown again: its worlds, its scripts, its log entries, its style sheets and its document" {
    var f: Fixture = .{};
    try f.start(.{});
    defer f.stop();
    try f.enable();
    for ([_][]const u8{ "DOM.enable", "Log.enable", "Debugger.enable", "CSS.enable" }) |method| _ = try f.call(method, "{}");
    _ = try f.call("Page.addScriptToEvaluateOnNewDocument", "{\"source\":\"\",\"worldName\":\"w\"}");
    try f.navigate("/a");
    _ = try f.evaluate("fetch('/nothing'), ''");
    _ = try f.rec.awaitEvent("Log.entryAdded", f.session, f.told, &.{});
    try f.navigate("/styled");
    try f.navigate("/b");
    try f.skip();
    try f.run("history.go(-2)");
    try f.expectHeard(
        \\frameStartedNavigating historyDifferentDocument F1 L4 /a
        \\frameStartedLoading F1
        \\frameStoppedLoading F1
        \\executionContextsCleared
        \\log entry network Failed to load resource: the server responded with a status of 404 (Not Found)
        \\documentUpdated
        \\frameNavigated BackForwardCacheRestore F1 L1 /a
        \\+ lifecycle DOMContentLoaded L1 F1
        \\+ lifecycle load L1 F1
    , .{ .methods = &.{ "frame", "executionContextsCleared", "log entry", "documentUpdated", "lifecycle", "styleSheetAdded" } });
    try f.run("history.forward()");
    const said = try f.heard(.{ .methods = &.{ "executionContextsCleared", "contextCreated", "scriptParsed", "styleSheetAdded", "documentUpdated", "frameNavigated" } });
    // Both worlds' contexts, in either order; the sheet and the document
    // before the page is said to be there.
    try testing.expect(std.mem.indexOf(u8, said, "other world") != null);
    try testing.expectEqual(@as(usize, 2), std.mem.count(u8, said, "contextCreated"));
    const sheet = std.mem.indexOf(u8, said, "styleSheetAdded") orelse return error.NoStyleSheet;
    const updated = std.mem.indexOf(u8, said, "documentUpdated") orelse return error.NoDocumentUpdated;
    const navigated = std.mem.indexOf(u8, said, "frameNavigated BackForwardCacheRestore F1 L2 /styled") orelse return error.NotNavigated;
    try testing.expect(sheet < updated and updated < navigated);
    // And back at /a its scripts: the page's own.
    try f.skip();
    try f.run("history.back()");
    try testing.expect(std.mem.indexOf(u8, try f.heard(.{ .methods = &.{"scriptParsed"} }), "scriptParsed /a") != null);
}

test "a breakpoint that a client set by its script's URL holds in each page of the tab that has the script: loaded, reloaded, and shown again" {
    // DevTools' logpoint: its condition speaks, and lets the script go on. Of
    // two sessions, as DevTools' MCP server has them: one with Debugger alone.
    var f: Fixture = .{};
    try f.start(.{});
    defer f.stop();
    const arena = f.arena_state.allocator();
    try f.enable();
    const other = try f.attach();
    for ([_][]const u8{ f.session, other }, [_][]const u8{ "first", "other" }) |session, who| {
        _ = try f.rec.result(try f.rec.send("Debugger.enable", "{}", session));
        _ = try f.rec.result(try f.rec.send("Debugger.setBreakpointByUrl", try std.fmt.allocPrint(arena, "{{\"lineNumber\":1,\"url\":\"{s}/work\",\"condition\":\"console.log('{s}', n), false\"}}", .{ f.origin, who }), session));
    }
    const logged: Fixture.Only = .{ .methods = &.{"console "} };
    try f.navigate("/work");
    try f.skip();
    _ = try f.evaluate("work(1)");
    try f.expectHeard("console first\nconsole other", logged);
    try f.run("location.reload()");
    _ = try f.evaluate("work(2)");
    try f.expectHeard("console first\nconsole other", logged);
    try f.navigate("/b");
    try f.navigate("/work");
    try f.skip();
    _ = try f.evaluate("work(3)");
    try f.expectHeard("console first\nconsole other", logged);
    try f.goToEntry(-2);
    try f.skip();
    _ = try f.evaluate("work(4)");
    try f.expectHeard("console first\nconsole other", logged);
}

test "a navigation that the restored page's pageshow starts is told before the restore's end, as in Chrome" {
    var f: Fixture = .{};
    try f.start(.{});
    defer f.stop();
    try f.enable();
    try f.navigate("/a");
    _ = try f.evaluate("addEventListener('pageshow', () => { location.href = '/c'; }), ''");
    try f.navigate("/b");
    try f.skip();
    _ = try f.evaluate("history.back()");
    _ = try f.rec.awaitEvent("Page.loadEventFired", f.session, f.told, &.{});
    try f.settle();
    try f.expectHeard(
        \\frameStartedNavigating historyDifferentDocument F1 L3 /a
        \\frameStartedLoading F1
        \\+ console b pagehide true
        \\frameStoppedLoading F1
        \\executionContextsCleared
        \\contextCreated C1 F1
        \\console a runs
        \\console a pageshow false
        \\console a pagehide true
        \\console a pageshow true
        \\frameRequestedNavigation scriptInitiated F1 /c
        \\frameStartedNavigating differentDocument F1 L4 /c
        \\frameStartedLoading F1
        \\frameNavigated BackForwardCacheRestore F1 L1 /a
        \\+ lifecycle DOMContentLoaded L1 F1
        \\+ lifecycle load L1 F1
        \\+ console a pagehide true
        \\lifecycle init L4 F1
        \\executionContextsCleared
        \\frameNavigated Navigation F1 L4 /c
        \\contextCreated C3 F1
        \\console c runs
        \\domContentEventFired
        \\lifecycle DOMContentLoaded L4 F1
        \\loadEventFired
        \\lifecycle load L4 F1
        \\console c pageshow false
        \\frameStoppedLoading F1
    , .{});
}

test "each session of a tab hears a restore for itself, with the domains it enabled; one that comes later finds the page's frames, contexts and console" {
    var f: Fixture = .{};
    try f.start(.{});
    defer f.stop();
    try f.enable();
    const quiet = try f.attach();
    _ = try f.rec.result(try f.rec.send("Page.enable", "{}", quiet));
    try f.navigate("/framed");
    try f.navigate("/b");
    try f.skip();
    const from = f.told;
    try f.run("history.back()");
    f.told = from;
    // Page alone: no context, no console, no lifecycle.
    try testing.expectEqualStrings(
        \\frameStartedNavigating historyDifferentDocument F1 L5 /framed
        \\frameStartedLoading F1
        \\frameStoppedLoading F1
        \\frameNavigated BackForwardCacheRestore F1 L1 /framed
        \\frameAttached F2
        \\frameNavigated BackForwardCacheRestore F2 L3 /f1
    , try f.heard(.{ .session = quiet }));
    // Nobody hears the page left and shown again.
    for ([_][]const u8{ quiet, f.session }) |session| {
        _ = try f.rec.result(try f.rec.send("Target.detachFromTarget", try std.fmt.allocPrint(f.arena_state.allocator(), "{{\"sessionId\":\"{s}\"}}", .{session}), ""));
    }
    try testing.expect(try f.host.traverseHistoryAndWait(f.tab, 1, .{ .wait = .complete }));
    try testing.expect(try f.host.traverseHistoryAndWait(f.tab, -1, .{ .wait = .complete }));
    f.session = try f.attach();
    try f.settle();
    _ = try f.call("Page.enable", "{}");
    _ = try f.call("Page.getFrameTree", "{}");
    try f.skip();
    _ = try f.call("Runtime.enable", "{}");
    const said = try f.heard(.{});
    try testing.expectEqual(@as(usize, 2), std.mem.count(u8, said, "contextCreated"));
    try testing.expectEqual(@as(usize, 1), std.mem.count(u8, said, "console framed runs"));
    try testing.expectEqual(@as(usize, 2), std.mem.count(u8, said, "console framed pageshow true"));
}

test "a promise that a page left for the back/forward cache still owes is answered at once, as Chrome answers a session whose page has gone" {
    var f: Fixture = .{};
    try f.start(.{});
    defer f.stop();
    try f.enable();
    try f.navigate("/a");
    const waiting = try f.rec.send("Runtime.evaluate", "{\"expression\":\"new Promise(done => { settle = done; })\",\"awaitPromise\":true}", f.session);
    try f.navigate("/b");
    const answer = f.rec.at(try f.rec.awaitResponse(waiting));
    try testing.expectEqualStrings("Inspected target navigated or closed", cdp.stringAt(answer, "error.message") orelse "no error");
    try f.run("history.back()");
    // Its page may settle it now: nobody hears it a second time.
    _ = try f.evaluate("settle(1), ''");
    try f.settle();
    var answers: usize = 0;
    for (f.rec.log.items) |message| {
        const id = cdp.at(message.value, "id") orelse continue;
        answers += @intFromBool(id == .integer and id.integer == waiting);
    }
    try testing.expectEqual(@as(usize, 1), answers);
}

test "how a navigation began and what kind it is: a reload, a traversal that loads, in the page and in its frame" {
    var f: Fixture = .{};
    try f.start(.{ .back_forward_cache_size = 0 });
    defer f.stop();
    try f.enable();
    const only: Fixture.Only = .{ .methods = &.{ "frameRequestedNavigation", "frameStartedNavigating" } };
    try f.navigate("/a");
    try f.navigate("/framed");
    try f.skip();
    try f.run("location.reload()");
    try f.expectHeard(
        \\frameRequestedNavigation reload F1 /framed
        \\frameStartedNavigating reload F1 L5 /framed
        \\frameRequestedNavigation initialFrameNavigation F3 /f1
        \\frameStartedNavigating differentDocument F3 L7 /f1
    , only);
    try f.run("history.go(0)");
    try f.expectHeard(
        \\frameRequestedNavigation reload F1 /framed
        \\frameStartedNavigating reload F1 L8 /framed
        \\frameRequestedNavigation initialFrameNavigation F4 /f1
        \\frameStartedNavigating differentDocument F4 L10 /f1
    , only);
    _ = try f.call("Page.reload", "{}");
    try f.settle();
    try f.expectHeard(
        \\frameStartedNavigating reload F1 L11 /framed
        \\frameRequestedNavigation initialFrameNavigation F5 /f1
        \\frameStartedNavigating differentDocument F5 L13 /f1
    , only);
    try f.run("frames[0].location = '/f2'");
    try f.expectHeard(
        \\frameRequestedNavigation scriptInitiated F5 /f2
        \\frameStartedNavigating differentDocument F5 L14 /f2
    , only);
    try f.run("history.back()");
    try f.expectHeard(
        \\frameStartedNavigating historyDifferentDocument F5 L15 /f1
    , only);
    try f.run("frames[0].location.reload()");
    try f.expectHeard(
        \\frameRequestedNavigation reload F5 /f1
        \\frameStartedNavigating reload F5 L16 /f1
    , only);
    try f.run("history.back()");
    try f.expectHeard(
        \\frameStartedNavigating historyDifferentDocument F1 L17 /a
    , only);
    // The frame of a page that a traversal loads goes where the step has it.
    try f.goToEntry(1);
    try f.expectHeard(
        \\frameStartedNavigating historyDifferentDocument F1 L18 /framed
        \\frameRequestedNavigation initialFrameNavigation F6 /f1
        \\frameStartedNavigating historyDifferentDocument F6 L20 /f1
    , only);
}

// ============================================================================
// Page.backForwardCacheNotUsed
// ============================================================================

const not_used: Fixture.Only = .{ .methods = &.{ "frameNavigated Navigation F1", "backForwardCacheNotUsed", "contextCreated" } };

test "a traversal that has to load its page says why the back/forward cache had none, once the page is there" {
    // Chrome adds BrowsingInstanceNotSwapped to a page that could not be kept
    // and was left for one of its own site: its processes' own reason, which
    // no page of Crane has.
    var f: Fixture = .{};
    try f.start(.{});
    defer f.stop();
    try f.enable();
    try f.navigate("/form");
    try f.run("document.forms[0].submit(), ''");
    try f.navigate("/b");
    try f.skip();
    // Made of a POST.
    try f.run("history.back()");
    try f.expectHeard(
        \\frameNavigated Navigation F1 L4 /posted
        \\backForwardCacheNotUsed F1 L4 Circumstantial HTTPMethodNotGET tree /posted HTTPMethodNotGET
        \\contextCreated C4 F1
    , not_used);
    // A lock that its frame holds, which the next page asks for.
    try f.navigate("/framed");
    _ = try f.evaluate("frames[0].navigator.locks.request('l', () => new Promise(() => {})), ''");
    try f.settle();
    try f.navigate("/b");
    try f.run("navigator.locks.request('l', () => {}), ''");
    try f.skip();
    try f.run("history.back()");
    try testing.expect(std.mem.endsWith(u8, try f.heard(.{ .methods = &.{"backForwardCacheNotUsed"} }), " PageSupportNeeded WebLocksContention tree /framed [ /f1 WebLocksContention ]"));
    // A message for a BroadcastChannel of its frame's.
    try f.navigate("/framed");
    _ = try f.evaluate("window.channel = new frames[0].BroadcastChannel('b'), channel.onmessage = () => {}, ''");
    try f.navigate("/b");
    try f.run("new BroadcastChannel('b').postMessage(1), ''");
    try f.skip();
    try f.run("history.back()");
    try testing.expect(std.mem.endsWith(u8, try f.heard(.{ .methods = &.{"backForwardCacheNotUsed"} }), " Circumstantial BroadcastChannelOnMessage tree /framed [ /f1 BroadcastChannelOnMessage ]"));
    // A page with no HTTP address.
    try f.navigate("data:text/html,<title>data</title>");
    try f.navigate("/b");
    try f.skip();
    try f.run("history.back()");
    try testing.expect(std.mem.endsWith(u8, try f.heard(.{ .methods = &.{"backForwardCacheNotUsed"} }), " Circumstantial SchemeNotHTTPOrHTTPS tree data:text/html,<title>data</title> SchemeNotHTTPOrHTTPS"));
    // A page whose popup could still reach it.
    try f.navigate("/a");
    _ = try f.call("Runtime.evaluate", "{\"expression\":\"open('/c'), ''\",\"userGesture\":true}");
    try f.navigate("/b");
    try f.skip();
    try f.run("history.back()");
    try testing.expect(std.mem.endsWith(u8, try f.heard(.{ .methods = &.{"backForwardCacheNotUsed"} }), " Circumstantial RelatedActiveContentsExist tree /a RelatedActiveContentsExist"));
    // A page that is there again from the cache, a reload and a new page say
    // nothing.
    try f.navigate("/f1");
    try f.run("location.reload()");
    try testing.expectEqualStrings("", try f.heard(.{ .methods = &.{"backForwardCacheNotUsed"} }));
}

test "a page that made room for another in the back/forward cache, and a Browser with no such cache, say so" {
    {
        var f: Fixture = .{};
        try f.start(.{ .back_forward_cache_size = 1 });
        defer f.stop();
        try f.enable();
        for ([_][]const u8{ "/a", "/b", "/c" }) |path| try f.navigate(path);
        try f.skip();
        try f.run("history.go(-2)");
        try f.expectHeard("frameNavigated Navigation F1 L4 /a\nbackForwardCacheNotUsed F1 L4 Circumstantial CacheLimit tree /a CacheLimit\ncontextCreated C4 F1", not_used);
        // What the page itself is told is that there was a reason.
        try testing.expectEqualStrings("masked", try f.evaluate("performance.getEntriesByType('navigation')[0].notRestoredReasons.reasons.map(r => r.reason).join()"));
    }
    {
        var f: Fixture = .{};
        try f.start(.{ .back_forward_cache_size = 0 });
        defer f.stop();
        try f.enable();
        for ([_][]const u8{ "/a", "/b" }) |path| try f.navigate(path);
        try f.skip();
        try f.run("history.back()");
        try f.expectHeard("frameNavigated Navigation F1 L3 /a\nbackForwardCacheNotUsed F1 L3 Circumstantial BackForwardCacheDisabled tree /a BackForwardCacheDisabled\ncontextCreated C3 F1", not_used);
    }
}

test "the pages that a renderer's crash took say so when Back loads them again" {
    var f: Fixture = .{};
    try f.start(.{ .js_memory_limit = memory_limit });
    defer f.stop();
    try f.enable();
    try f.navigate("/a");
    try f.navigate("/b");
    const from = f.rec.log.items.len;
    _ = try f.rec.send("Runtime.evaluate", "{\"expression\":\"function step() { return Promise.resolve().then(step) } step(); 1; new Promise(() => {})\",\"awaitPromise\":true}", f.session);
    _ = try f.rec.awaitEvent("Inspector.targetCrashed", f.session, from, &.{});
    _ = try f.call("Page.reload", "{}");
    try f.settle();
    try f.skip();
    try f.run("history.back()");
    try testing.expect(std.mem.endsWith(u8, try f.heard(.{ .methods = &.{"backForwardCacheNotUsed"} }), " Circumstantial RendererProcessCrashed tree /a RendererProcessCrashed"));
}

// ============================================================================
// Page.getNavigationHistory's titles
// ============================================================================

test "an entry has the title its document had while it was the current one; the one a restore shows has the restored document's" {
    var f: Fixture = .{};
    try f.start(.{});
    defer f.stop();
    try f.enable();
    try f.navigate("/a");
    try f.run("document.title = 'a2'; history.pushState(1, '', '/a?1'); document.title = 'a3'");
    try testing.expectEqualStrings("/a a2, */a?1 a3", try f.history());
    try f.navigate("/b");
    // Chrome loads /a here, for a kept page comes back at the entry it was
    // left at alone; Crane shows it again, with the title it has.
    try f.run("history.go(-2)");
    try testing.expectEqualStrings("*/a a3, /a?1 a3, /b b", try f.history());
    try f.run("document.title = 'a4'");
    try testing.expectEqualStrings("*/a a4, /a?1 a3, /b b", try f.history());
    try f.run("history.forward()");
    try testing.expectEqualStrings("/a a4, */a?1 a3, /b b", try f.history());
}
