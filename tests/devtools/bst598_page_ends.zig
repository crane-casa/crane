//! One browser whose pages have a process each, and two clients with a page each: one page ends, and the other, its client and the browser
//! go on (GitHub #691). For the tests of the ways in which a page's process ends, and of what is told and kept then
//! (bst598_page_ends_test.zig, bst598_page_ended_from_outside_test.zig, bst598_page_kept_test.zig).
//!
//! The pages' processes are the test program itself, started again (tests/test_runner/runner.zig `bePageProcess`).

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const browser = @import("browser");
const devtools = @import("devtools");
const platform = @import("platform");
const give_up = @import("give_up");
const cdp = @import("cdp_client.zig");
const replay = @import("cdpr_replay.zig");
const events = @import("page_events.zig");
const page_ways = @import("page_ways.zig");

/// Whether this system gives a page a process of its own.
pub const supported = platform.capabilities.page_processes != .unsupported;

/// The most that a page's heap holds: a page that keeps what it makes is there at once.
pub const memory_limit = 24 * 1024 * 1024;

/// A page that counts on for as long as it lives, a task in each millisecond.
const counting = "<!doctype html><title>counting</title><script>let turns = 0; setInterval(() => turns++, 1);</script>";
const pages_of_all = [_]events.Page{ .{ "/counting", counting, "" }, .{ "/plain", "<!doctype html><title>plain</title><p>a page", "" }, .{ "/next", "<!doctype html><title>next</title><p>the next page", "" } };

pub const Two = struct {
    gpa: replay.LeakChecked = .init,
    arena_state: std.heap.ArenaAllocator = undefined,
    site: *events.Site = undefined,
    origin: []const u8 = "",
    profile: *browser.Profile = undefined,
    server: *devtools.Server = undefined,
    /// The most processes that pages may have.
    processes: u32 = 8,
    /// Its pages' `BrowserConfig.unix_epoch`.
    unix_epoch: ?i64 = null,
    /// The page that ends, and the one that goes on, each its own client's.
    mine: Page = undefined,
    other: Page = undefined,
    /// Whether each page's process is a copy of one that waits, where the platform copies, or is started.
    are_copies: bool = true,
    /// How far the other page had counted when it was last looked at, and how much its client had heard.
    counted: i64 = 0,
    heard: usize = 0,

    pub fn start(self: *Two) !void {
        return self.startWith(&.{});
    }

    /// (The process is the test's own program: a fault that it is to have is the system's to say.)
    const program: devtools.remote_renderer.Program = .{ .arguments = &.{ "--type=page", "--ends-on-purpose" } };

    /// `pages`: the site's, beside `/plain`, `/next` and `/counting`.
    pub fn startWith(self: *Two, pages: []const events.Page) !void {
        const allocator = self.gpa.allocator();
        self.arena_state = .init(allocator);
        errdefer self.arena_state.deinit();
        const arena = self.arena_state.allocator();
        self.site = try events.Site.start(allocator, try std.mem.concat(arena, events.Page, &.{ &pages_of_all, pages }));
        errdefer self.site.stop();
        self.origin = try std.fmt.allocPrint(arena, "http://127.0.0.1:{d}", .{self.site.listener.port()});
        self.profile = try browser.Profile.create(allocator, .{});
        errdefer self.profile.release();
        self.server = try devtools.Server.start(allocator, page_ways.patient(.{ .port = 0, .page_processes = if (self.are_copies) page_ways.program(true, program) else page_ways.startedProgram(program), .default_profile = self.profile, .renderer_limit = self.processes, .context_config = .{ .js_memory_limit = memory_limit, .unix_epoch = self.unix_epoch } }));
        errdefer self.server.stop();
        self.mine = try self.connect();
        errdefer self.mine.close();
        try self.mine.open("/plain");
        self.other = try self.connect();
        errdefer self.other.close();
        try self.other.open("/counting");
        try self.look();
    }

    /// A page that runs a script has no time for a navigation of its tab from here on, and none once the tab has left it (page_ways.zig `Limits`).
    pub fn hurry(self: *Two) void {
        page_ways.setLimits(self.server, .short);
    }

    /// It has a test's again.
    pub fn rest(self: *Two) void {
        page_ways.setLimits(self.server, .{});
    }

    pub fn stop(self: *Two) void {
        self.other.close();
        self.mine.close();
        self.server.stop();
        self.profile.release();
        self.site.stop();
        self.arena_state.deinit();
        testing.expect(self.gpa.deinit() == .ok) catch @panic("leak");
    }

    /// A client more, on the browser, with no page yet. It hears of every target.
    pub fn connect(self: *Two) !Page {
        const arena = self.arena_state.allocator();
        const client = try cdp.Client.openWebSocket(self.gpa.allocator(), self.server.port, try std.fmt.allocPrint(arena, "/devtools/browser/{s}", .{self.server.browser_id.slice()}), null);
        errdefer client.close();
        if (client.upgrade_status != 101) return error.UpgradeRefused;
        var page: Page = .{ .two = self, .client = client, .rec = .init(self.gpa.allocator(), client) };
        errdefer page.rec.deinit();
        _ = try page.rec.result(try page.rec.send("Target.setDiscoverTargets", "{\"discover\":true}", ""));
        return page;
    }

    fn look(self: *Two) !void {
        self.counted = try self.other.number("turns");
        self.heard = self.other.rec.log.items.len;
    }

    /// The other page has counted on since it was last looked at, with the same script in the same process; its client has heard of the end of `ended`
    /// - each once, and nothing on a session of its own - and the browser takes a client and a page more.
    pub fn othersGoOn(self: *Two, ended: []const []const u8) !void {
        const was = self.counted;
        errdefer {
            std.debug.print("the page that ends is {s}, the other one {s}, and of those that crashed the browser said\n", .{ self.mine.target, self.other.target });
            var at = self.heard;
            while (self.other.rec.eventIndex("Target.targetCrashed", "", at, &.{})) |i| : (at = i + 1) std.debug.print("  {f}\n", .{std.json.fmt(self.other.rec.at(i), .{})});
        }
        _ = try self.other.evaluate(try self.format("new Promise((done) => {{ const look = () => turns > {d} ? done('on') : setTimeout(look, 1); look(); }})", .{was + 2}));
        for (ended) |target| {
            _ = try self.other.rec.awaitEvent("Target.targetCrashed", "", self.heard, &.{.{ .path = "params.targetId", .equals = target }});
            try testing.expectEqual(1, self.other.rec.countEvents("Target.targetCrashed", "", self.heard, &.{.{ .path = "params.targetId", .equals = target }}));
        }
        try testing.expectEqual(ended.len, self.other.rec.countEvents("Target.targetCrashed", "", self.heard, &.{}));
        for ([_][]const u8{ "Inspector.targetCrashed", "Inspector.detached", "Runtime.executionContextsCleared" }) |method| {
            try testing.expectEqual(0, self.other.rec.countEvents(method, self.other.session, self.heard, &.{}));
        }
        try testing.expectEqual(0, self.other.rec.countEvents("Target.targetDestroyed", "", self.heard, &.{.{ .path = "params.targetId", .equals = self.other.target }}));
        try self.look();
        try testing.expect(self.counted > was);

        var third = try self.connect();
        defer third.close();
        try third.open("/plain");
        try testing.expectEqualStrings("42", try third.evaluate("String(6 * 7)"));
        try third.shut();
        // What it made is no news for the next look.
        self.heard = self.other.rec.log.items.len;
    }

    /// The system's number of the process that `target`'s page runs in.
    pub fn processOf(self: *Two, target: []const u8) !i64 {
        return (try self.find(.{ .page = target })) orelse error.NoTarget;
    }

    /// A process: of the page of a target, of the workers of a site (the only one that has some), or the one that waits for the next tab.
    pub const Which = union(enum) { page: []const u8, workers, ready };

    /// The system's number of that process; null: there is none. (The server's own thread looks: its lists are that thread's.)
    pub fn find(self: *Two, which: Which) !?i64 {
        const Search = struct {
            which: Which,
            found: ?i64 = null,
            is_over: std.Io.Event = .unset,

            const Self = @This();
            const Task = struct {
                search: *Self,

                pub fn run(task: *const Task, server: *devtools.Server) void {
                    task.search.found = in(server, task.search.which);
                    task.search.is_over.set(testing.io);
                }
            };

            fn in(server: *devtools.Server, wanted: Which) ?i64 {
                switch (wanted) {
                    .page => |target| for (server.target_list.items) |t| {
                        if (t.type == .page and t.id.eql(target)) return t.context.side.remote.?.processId();
                    },
                    .workers => for (server.contexts.items) |context| {
                        if (context.workers != 0 and !context.disposed) return context.side.remote.?.processId();
                    },
                    .ready => if (server.ready) |ready| return ready.process.runs,
                }
                return null;
            }
        };
        var search: Search = .{ .which = which };
        if (!self.server.postTask(Search.Task, .{ .search = &search })) return error.NoServer;
        search.is_over.waitUncancelable(testing.io);
        return search.found;
    }

    /// Whether process `id` is there. One that has ended and was not waited for is.
    pub fn lives(id: i64) bool {
        return std.c.kill(@intCast(id), @fromBackingInt(0)) == 0;
    }

    /// Until process `id` has gone.
    pub fn untilGone(_: *Two, id: i64) !void {
        const waiting: give_up.Deadline = .default();
        while (lives(id)) {
            try waiting.check("the page's process to go");
            std.Io.sleep(testing.io, .fromMilliseconds(1), .awake) catch {};
        }
    }

    /// As `untilGone`, of a process whose page, `target`'s, does not stop when it is asked to: what the system ends. The time that it has for it is over at once.
    pub fn untilEndedBySystem(self: *Two, id: i64, target: []const u8) !void {
        const waiting: give_up.Deadline = .default();
        while (lives(id)) {
            try waiting.check("the page's process to be ended");
            page_ways.nothingStopsIt(self.server, target);
            std.Io.sleep(testing.io, .fromMilliseconds(1), .awake) catch {};
        }
    }

    pub fn format(self: *Two, comptime text: []const u8, args: anytype) ![]const u8 {
        return std.fmt.allocPrint(self.arena_state.allocator(), text, args);
    }
};

/// A client, and its page.
pub const Page = struct {
    two: *Two,
    client: *cdp.Client,
    /// All that it has heard, in order.
    rec: replay.Recorder,
    target: []const u8 = "",
    session: []const u8 = "",

    pub fn close(self: *Page) void {
        self.rec.deinit();
        self.client.close();
    }

    /// A new tab, attached, with the page at `path` in it.
    pub fn open(self: *Page, path: []const u8) !void {
        const made = try self.rec.result(try self.rec.send("Target.createTarget", "{\"url\":\"about:blank\"}", ""));
        self.target = made.object.get("targetId").?.string;
        self.session = try self.attach();
        try self.navigate(path);
    }

    /// A session more on the page.
    pub fn attach(self: *Page) ![]const u8 {
        const attached = try self.rec.result(try self.rec.send("Target.attachToTarget", try self.two.format("{{\"targetId\":\"{s}\",\"flatten\":true}}", .{self.target}), ""));
        return attached.object.get("sessionId").?.string;
    }

    /// The tab goes.
    pub fn shut(self: *Page) !void {
        _ = try self.rec.result(try self.rec.send("Target.closeTarget", try self.two.format("{{\"targetId\":\"{s}\"}}", .{self.target}), ""));
        _ = try self.rec.awaitEvent("Target.targetDestroyed", "", 0, &.{.{ .path = "params.targetId", .equals = self.target }});
    }

    /// `method` on the page's session, not waited for.
    pub fn send(self: *Page, method: []const u8, params: []const u8) !i64 {
        return self.rec.send(method, params, self.session);
    }

    /// `method`'s result. An error is printed.
    pub fn call(self: *Page, method: []const u8, params: []const u8) !std.json.Value {
        const id = try self.send(method, params);
        return self.rec.result(id) catch |err| {
            if (self.rec.responseIndex(id)) |i| std.debug.print("{s}: {f}\n", .{ method, std.json.fmt(self.rec.at(i), .{}) });
            return err;
        };
    }

    /// The page at `path` of the site, loaded.
    pub fn navigate(self: *Page, path: []const u8) !void {
        _ = try self.call("Page.navigate", try self.two.format("{{\"url\":\"{s}{s}\"}}", .{ self.two.origin, path }));
        try self.arrived(path);
    }

    /// The page at `path`, loaded: the page before it may stand there still when its successor has been asked for.
    pub fn arrived(self: *Page, path: []const u8) !void {
        const waiting: give_up.Deadline = .default();
        const there = try self.two.format("complete {s}{s}", .{ self.two.origin, path });
        while (!std.mem.eql(u8, try self.evaluate("document.readyState + ' ' + location.href"), there)) try waiting.check("the page to have come");
    }

    /// The text that `expression`, or the promise it is, comes to.
    pub fn evaluate(self: *Page, expression: []const u8) ![]const u8 {
        const answer = try self.call("Runtime.evaluate", try self.two.format("{{\"expression\":{f},\"returnByValue\":true,\"awaitPromise\":true}}", .{std.json.fmt(expression, .{})}));
        if (cdp.at(answer, "exceptionDetails")) |details| {
            std.debug.print("{s}: {f}\n", .{ expression, std.json.fmt(details, .{}) });
            return error.ScriptThrew;
        }
        return cdp.stringAt(answer, "result.value") orelse "";
    }

    pub fn number(self: *Page, expression: []const u8) !i64 {
        return std.fmt.parseInt(i64, try self.evaluate(try self.two.format("String({s})", .{expression})), 10);
    }

    /// `script` runs in the page by a timer, so that no command waits for it. It is not to come to its end.
    pub fn begin(self: *Page, script: []const u8) !void {
        _ = try self.call("Runtime.evaluate", try self.two.format("{{\"expression\":{f}}}", .{std.json.fmt(try self.two.format("setTimeout(() => {{ {s} }}); 0", .{script}), .{})}));
    }

    /// The page's end is heard: on its session, and then by whoever hears of targets. Where in the log the second stands.
    pub fn untilEnded(self: *Page, from: usize) !usize {
        const own = try self.rec.awaitEvent("Inspector.targetCrashed", self.session, from, &.{});
        const told = try self.rec.awaitEvent("Target.targetCrashed", "", from, &.{.{ .path = "params.targetId", .equals = self.target }});
        try testing.expect(own < told);
        return told;
    }

    /// The same tab again, with the page at `path`, in a process of its own.
    pub fn comesBack(self: *Page, path: []const u8) !void {
        const from = self.rec.log.items.len;
        _ = try self.call("Page.reload", "{}");
        _ = try self.rec.awaitEvent("Inspector.targetReloadedAfterCrash", self.session, from, &.{});
        try self.arrived(path);
        try testing.expectEqualStrings("42", try self.evaluate("String(6 * 7)"));
    }
};
