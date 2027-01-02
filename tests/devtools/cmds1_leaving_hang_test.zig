//! A page whose script never ends is left by a navigation, whether the script had begun before the navigation or begins while its answer is
//! on the way. The first kind was stopped (GitHub #130), and the second held the tab for good: the answer came to a thread that took it no
//! more, and Page.navigate, WebDriver's Navigate To and Playwright's goto() ran out of their time. Chrome 160 goes there at once, in another
//! process. A script of the page that comes, or of one that stays, is never stopped for it.

const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const browser_mod = @import("browser");
const devtools = @import("devtools");
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;
const page_ways = @import("page_ways.zig");

/// It says so as its script stands, which is in a task of its own, behind the start of the navigation.
fn standing(comptime again: []const u8, comptime first: []const u8) []const u8 {
    return "<!doctype html><title>stands</title><script>onbeforeunload = () => { set" ++ again ++ "(() => { fetch('/stands'); " ++ first ++ "for (;;) (() => 0)(); }) }</script>";
}

// (How long a script may take that is in a navigation's way is as long as a test waits until the script has said that it stands, and is over then,
// `page_ways.timeIsOver`: a machine with more to do than processors would have stopped it before.)

/// What takes longer than that and a look behind it (BrowserHost.follow_ms, a quarter of a second): the script stands in a request until the site
/// answers (`Work`).
const works = "{ const request = new XMLHttpRequest(); request.open('GET', '/work', false); request.send(); }";

const Work = struct {
    thread: std.Thread,

    fn begin(fx: *events.Fixture) !Work {
        fx.site.hold("/work");
        return .{ .thread = try .spawn(.{}, run, .{fx}) };
    }

    fn run(fx: *events.Fixture) void {
        defer fx.site.letGo();
        if (!fx.site.awaitAsked("/work")) return;
        page_ways.timeIsOver(fx.server);
        // wall-clock: lower bound: the script has to take longer than the two, and load only lengthens it
        std.Io.sleep(testing.io, .fromMilliseconds(400), .awake) catch {};
    }
};

const pages = [_]events.Page{
    .{ "/once", standing("Timeout", ""), "" },
    .{ "/again", standing("Interval", ""), "" },
    // (It stands in a request first, which takes no processor.)
    .{ "/rests-once", standing("Timeout", works), "" },
    .{ "/rests-again", standing("Interval", works), "" },
    .{ "/leaving", "<!doctype html><title>stands</title><script>onpagehide = () => { fetch('/stands', { keepalive: true }); for (;;) (() => 0)(); }</script>", "" },
    .{ "/waits", "<!doctype html><title>waits</title><script>fetch('/go').then(() => { fetch('/stands'); for (;;) (() => 0)(); })</script>", "" },
    .{ "/go", "", "" },
    .{ "/works", "<!doctype html><title>works</title><script>" ++ works ++ "document.title = 'done'</script>", "" },
    .{ "/work", "", "" },
    .{ "/next", "<!doctype html><title>next</title>", "" },
    .{ "/none", events.nothing, "" },
    .{ "/stands", "", "" },
};

test "a script that begins to stand while the next page is on its way does not keep the tab" {
    for (events.forms) |in_own_process| {
        for ([_][]const u8{ "/once", "/again" }) |path| {
            errdefer std.debug.print("{s}, a process for each page: {}\n", .{ path, in_own_process });
            var fx: events.Fixture = .{ .own_processes = in_own_process };
            try fx.start(.{}, &pages);
            defer fx.stop();
            const tab: Tab = .first(&fx);
            try tab.go(path);
            fx.site.hold("/next");
            const url = try tab.format("{s}/next", .{fx.origin});
            _ = try fx.rec.send("Page.navigate", try tab.format("{{\"url\":\"{s}\"}}", .{url}), tab.session);
            try testing.expect(fx.site.awaitAsked("/stands"));
            page_ways.timeIsOver(fx.server);
            fx.site.letGo();
            const waiting: give_up.Deadline = .default();
            while (waiting.on(url)) {
                const info = try Tab.browser(&fx).ok("Target.getTargetInfo", .{ .targetId = tab.target });
                if (std.mem.eql(u8, cdp.stringAt(info, "targetInfo.url").?, url)) break;
                std.Io.sleep(testing.io, .fromMilliseconds(5), .awake) catch {};
            } else return error.StillThere;
            try tab.expect("next", "document.title");
        }
    }
}

/// The server takes a copy of a navigation behind the word that goes ahead of it to the page's thread, and before the command itself goes there
/// (devtools server.zig `watchNavigate`, `giveToPage`). It waits there until the page's thread has heard the one, and stands before it gets the
/// other: what a machine with more to do than processors comes to by itself, one time in fifteen (GitHub #2275).
const Between = struct {
    fx: *events.Fixture,
    child: std.mem.Allocator,
    /// The command's length, which nothing else has.
    len: std.atomic.Value(usize) = .init(0),
    /// The server's.
    thread: std.Thread.Id = 0,
    stood: bool = false,

    fn allocator(self: *Between) std.mem.Allocator {
        return .{ .ptr = self, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    fn alloc(ptr: *anyopaque, len: usize, alignment: std.mem.Alignment, at: usize) ?[*]u8 {
        const self: *Between = @ptrCast(@alignCast(ptr));
        if (len == self.len.load(.acquire)) self.hold();
        return self.child.rawAlloc(len, alignment, at);
    }

    fn resize(ptr: *anyopaque, memory: []u8, alignment: std.mem.Alignment, len: usize, at: usize) bool {
        const self: *Between = @ptrCast(@alignCast(ptr));
        return self.child.rawResize(memory, alignment, len, at);
    }

    fn remap(ptr: *anyopaque, memory: []u8, alignment: std.mem.Alignment, len: usize, at: usize) ?[*]u8 {
        const self: *Between = @ptrCast(@alignCast(ptr));
        return self.child.rawRemap(memory, alignment, len, at);
    }

    fn free(ptr: *anyopaque, memory: []u8, alignment: std.mem.Alignment, at: usize) void {
        const self: *Between = @ptrCast(@alignCast(ptr));
        self.child.rawFree(memory, alignment, at);
    }

    /// The next copy of a command that is `len` long, once its word has gone.
    fn waitFor(self: *Between, len: usize) !void {
        const Ask = struct {
            thread: *std.Thread.Id,
            is_over: *std.Io.Event,

            pub fn run(ask: *const @This(), _: *devtools.Server) void {
                ask.thread.* = std.Thread.getCurrentId();
                ask.is_over.set(testing.io);
            }
        };
        var is_over: std.Io.Event = .unset;
        if (!self.fx.server.postTask(Ask, .{ .thread = &self.thread, .is_over = &is_over })) return error.OutOfMemory;
        is_over.waitUncancelable(testing.io);
        self.len.store(len, .release);
    }

    /// A copy of the command is taken: the first of the server's own thread that finds the word gone.
    fn hold(self: *Between) void {
        if (std.Thread.getCurrentId() != self.thread) return;
        const watches = self.fx.server.page_watches.items;
        if (watches.len == 0 or watches[watches.len - 1].leaves != null) return;
        const marker = watches[watches.len - 1].marker orelse return;
        self.len.store(0, .release);
        const waiting: give_up.Deadline = .default();
        while (waiting.on("the page's thread to hear of the navigation")) {
            if (marker.passed.heard() != null) break;
            std.Io.sleep(testing.io, .fromMilliseconds(1), .awake) catch {};
        }
        self.fx.site.letGo();
        self.stood = self.fx.site.awaitAsked("/stands");
        // (As `page_ways.timeIsOver`: this is the server's own thread.)
        page_ways.Limits.short.put(&self.fx.server.options);
    }
};

test "a script that begins to stand between the word of a navigation and the navigation does not keep the tab" {
    for (events.forms) |in_own_process| {
        errdefer std.debug.print("a process for each page: {}\n", .{in_own_process});
        var fx: events.Fixture = .{ .own_processes = in_own_process };
        var between: Between = .{ .fx = &fx, .child = fx.gpa.allocator() };
        fx.server_allocator = between.allocator();
        // (What stands is a promise's job.)
        try fx.start(.{ .jobs_wait_ms = 50 }, &pages);
        defer fx.stop();
        const tab: Tab = .first(&fx);
        fx.site.hold("/go");
        try tab.go("/waits");
        // (So long an address that no other text is as long.)
        const params = try tab.format("{{\"url\":\"{s}/next?{s}\"}}", .{ fx.origin, &@as([3000]u8, @splat('n')) });
        const command = try tab.format("{{\"id\":{d},\"method\":\"Page.navigate\",\"params\":{s},\"sessionId\":\"{s}\"}}", .{ fx.rec.next_id, params, tab.session });
        try between.waitFor(command.len);
        const asked = try fx.rec.send("Page.navigate", params, tab.session);
        const answer = fx.rec.at(try fx.rec.awaitResponse(asked));
        try testing.expect(between.stood);
        try testing.expectEqual(null, cdp.at(answer, "result.errorText"));
        const waiting: give_up.Deadline = .default();
        while (waiting.on("the next page")) if (std.mem.eql(u8, "next", tab.says("document.title") catch "")) break;
        try tab.expect("next", "document.title");
    }
}

test "a page whose last handler never ends is left" {
    for (events.forms) |in_own_process| {
        errdefer std.debug.print("a process for each page: {}\n", .{in_own_process});
        var fx: events.Fixture = .{ .own_processes = in_own_process };
        try fx.start(.{}, &pages);
        defer fx.stop();
        const tab: Tab = .first(&fx);
        try tab.go("/leaving");
        const going = try tab.tell("Page.navigate", .{ .url = try tab.format("{s}/next", .{fx.origin}) });
        try testing.expect(fx.site.awaitAsked("/stands"));
        page_ways.timeIsOver(fx.server);
        _ = try tab.answerAt(going);
        const waiting: give_up.Deadline = .default();
        while (waiting.on("the next page")) if (std.mem.eql(u8, "next", tab.says("document.title") catch "")) break;
        try tab.expect("next", "document.title");
    }
}

test "an embedder's navigation leaves a page whose script begins to stand meanwhile" {
    const Command = struct {
        host: *browser_mod.BrowserHost,
        tab: browser_mod.Browser.TabId,
        url: []const u8,
        landed: anyerror![]u8 = error.NotRun,

        fn run(self: *@This()) void {
            self.landed = self.host.navigate(testing.allocator, self.tab, self.url, .{ .wait = .complete, .timeout_ms = give_up.hostCall(give_up.default_ms) });
        }
    };
    for ([_][]const u8{ "/rests-once", "/rests-again", "/leaving" }) |path| {
        errdefer std.debug.print("{s}\n", .{path});
        // (The embedder's own Browser has the time itself, from the command on: nobody can say that it is over.)
        var fx: events.Fixture = .{ .own_processes = false, .limits = .{ .busy_ms = 1000 } };
        try fx.start(.{}, &pages);
        defer fx.stop();
        const tab: Tab = .first(&fx);
        try tab.go(path);
        fx.site.hold("/next");
        fx.site.holdToo("/work");
        var command: Command = .{ .host = fx.host, .tab = fx.tab, .url = try tab.format("{s}/next", .{fx.origin}) };
        const thread = try std.Thread.spawn(.{}, Command.run, .{&command});
        const stood = std.mem.eql(u8, path, "/leaving") or fx.site.awaitAsked("/stands");
        // wall-clock: lower bound: most of the script's time passes before it comes to its loop, or to its last handler
        std.Io.sleep(testing.io, .fromMilliseconds(800), .awake) catch {};
        fx.site.letGo();
        thread.join();
        const landed = try command.landed;
        defer testing.allocator.free(landed);
        try testing.expect(stood);
        try testing.expectEqualStrings(command.url, landed);
        try tab.expect("next", "document.title");
    }
}

test "the page that comes keeps its script, however long that runs" {
    for (events.forms) |in_own_process| {
        errdefer std.debug.print("a process for each page: {}\n", .{in_own_process});
        var fx: events.Fixture = .{ .own_processes = in_own_process };
        try fx.start(.{}, &pages);
        defer fx.stop();
        const tab: Tab = .first(&fx);
        try tab.go("/next");
        const work: Work = try .begin(&fx);
        defer work.thread.join();
        try tab.go("/works");
        try tab.expect("done", "document.title");
    }
}

test "a page that stays, for the navigation comes to nothing, keeps its scripts" {
    for (events.forms) |in_own_process| {
        errdefer std.debug.print("a process for each page: {}\n", .{in_own_process});
        var fx: events.Fixture = .{ .own_processes = in_own_process };
        try fx.start(.{}, &pages);
        defer fx.stop();
        const tab: Tab = .first(&fx);
        try tab.go("/next");
        _ = fx.rec.at(try fx.rec.awaitResponse(try fx.rec.send("Page.navigate", try tab.format("{{\"url\":\"{s}/none\"}}", .{fx.origin}), tab.session)));
        const work: Work = try .begin(&fx);
        defer work.thread.join();
        try tab.expect("next", "(() => { " ++ works ++ " return document.title; })()");
    }
}
