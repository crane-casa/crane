//! A download is the browser's, and not its page's (GitHub #2560, #2196): it is whole though the page goes in whatever way, and as early as in the moment of the click.
//!
//! With a page that begins a download of nine seconds and whose process the system ends after four, Chrome 160 and Firefox 162 have the whole file; Safari 27.3 was not asked,
//! for it asks its user before it takes one. Of a page that closes right behind the click Chrome has the whole file too; Firefox and Safari were not asked. An ordinary
//! leaving, and a tab that is closed a second later, take no file from any of the three (January 1, 2027, on a Mac).

const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const devtools = @import("devtools");
const give_up = @import("give_up");
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const page_ways = @import("page_ways.zig");
const saved = @import("saved_downloads.zig");
const Tab = @import("cmds1_tabs.zig").Tab;
const Gate = @import("page_gate.zig").Gate;
const click = saved.click;

const has_processes = platform.capabilities.page_processes != .unsupported;
const patience = give_up.default_ms;

/// Longer than what the browser sends a page at once.
const long: *const [3_000_000]u8 = std.mem.asBytes(&@as([300_000][10]u8, @splat("0123456789".*)));
const zip = "Content-Type: application/zip\r\n";
const attached = zip ++ "Content-Disposition: attachment; filename=long.zip\r\n";

/// The same bytes as a server sends them that packs what it sends: one stored block after the other (RFC 1951 3.2.4) in a gzip member (RFC 1952).
fn packedUp(arena: std.mem.Allocator, bytes: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(arena, &.{ 0x1f, 0x8b, 8, 0, 0, 0, 0, 0, 0, 255 });
    var rest = bytes;
    while (true) {
        const piece: u16 = @intCast(@min(rest.len, 65_535));
        try out.append(arena, @intFromBool(piece == rest.len));
        var sizes: [4]u8 = undefined;
        std.mem.writeInt(u16, sizes[0..2], piece, .little);
        std.mem.writeInt(u16, sizes[2..4], ~piece, .little);
        try out.appendSlice(arena, &sizes);
        try out.appendSlice(arena, rest[0..piece]);
        rest = rest[piece..];
        if (rest.len == 0) break;
    }
    var end: [8]u8 = undefined;
    std.mem.writeInt(u32, end[0..4], std.hash.Crc32.hash(bytes), .little);
    std.mem.writeInt(u32, end[4..8], @truncate(bytes.len), .little);
    try out.appendSlice(arena, &end);
    return out.items;
}

const Run = struct {
    fx: events.Fixture,
    folder: saved.Folder = .{},
    arena: std.heap.ArenaAllocator = .init(testing.allocator),

    fn start(self: *Run, own_processes: bool) !void {
        return self.startWith(.{ .own_processes = own_processes, .close_wait_ms = patience, .renderer_limit = 8 });
    }

    fn startWith(self: *Run, fx: events.Fixture) !void {
        self.* = .{ .fx = fx };
        errdefer self.arena.deinit();
        const arena = self.arena.allocator();
        try self.folder.make();
        errdefer self.folder.remove();
        try self.fx.start(.{}, try arena.dupe(events.Page, &.{
            .{ "/page", "<!doctype html><title>page</title><body>", "" },
            .{ "/long", long, attached },
            .{ "/packed", try packedUp(arena, long), attached ++ "Content-Encoding: gzip\r\n" },
            .{ "/archive.zip", "PK", zip },
            .{ "/kept", long, attached ++ "Cache-Control: max-age=600\r\n" },
        }));
        errdefer self.fx.stop();
        _ = try Tab.browser(&self.fx).ok("Browser.setDownloadBehavior", .{ .behavior = "allow", .downloadPath = self.folder.path, .eventsEnabled = true });
    }

    fn stop(self: *Run) void {
        self.fx.stop();
        self.folder.remove();
        self.arena.deinit();
    }

    /// A tab with a renderer of its own, which goes with it.
    fn tab(self: *Run) !Tab {
        return Tab.first(&self.fx).opened("/page", null);
    }

    /// Until the browser has the rest of the download `guid` from its server, and its page's process has nothing to do with it any more.
    fn untilItsOwn(self: *Run, guid: []const u8) !void {
        const Ask = struct {
            guid: []const u8,
            is_so: bool = false,
            is_over: std.Io.Event = .unset,

            const Self = @This();
            const Task = struct {
                ask: *Self,

                pub fn run(task: *const Task, server: *devtools.Server) void {
                    for (server.downloads.known.items) |*one| if (std.mem.eql(u8, &one.guid, task.ask.guid)) {
                        task.ask.is_so = if (@hasField(@TypeOf(one.*), "carried")) @field(one, "carried") else true;
                    };
                    task.ask.is_over.set(testing.io);
                }
            };
        };
        const waiting: give_up.Deadline = .default();
        while (waiting.on("the browser to have the download")) {
            var ask: Ask = .{ .guid = guid };
            if (!self.fx.server.postTask(Ask.Task, .{ .ask = &ask })) return error.OutOfMemory;
            ask.is_over.waitUncancelable(testing.io);
            if (ask.is_so) return;
            std.Io.sleep(testing.io, .fromMilliseconds(1), .awake) catch {};
        }
        return error.StaysThePages;
    }

    fn expectWhole(self: *Run, name: []const u8) !void {
        try testing.expect(std.mem.eql(u8, long, try self.folder.readUpTo(name, 1 << 23)));
    }
};

test "a file is there, though the page closes itself right behind the click that asked for it, or its client closes it" {
    for (events.forms) |own_processes| for ([_]enum { closes_itself, target_closed, page_closed }{ .closes_itself, .target_closed, .page_closed }) |way| {
        errdefer std.debug.print("{t}, processes: {}\n", .{ way, own_processes });
        var run: Run = undefined;
        try run.start(own_processes);
        defer run.stop();
        const client: Tab = .browser(&run.fx);
        // (A page that is the only one in its tab's history may close it.)
        const made = try client.ok("Target.createTarget", .{ .url = try client.format("{s}/page", .{run.fx.origin}) });
        const tab = try (Tab{ .fx = &run.fx, .target = cdp.stringAt(made, "targetId").? }).another();
        try tab.expect("page", "new Promise(done => { const look = () => document.title ? done(document.title) : setTimeout(look, 1); look() })");
        const from = run.fx.rec.log.items.len;
        var heard: saved.Heard = .from(&run.fx);
        run.fx.site.hold("/archive.zip");
        switch (way) {
            .closes_itself => _ = try tab.tell("Runtime.evaluate", .{ .expression = "(() => { const a = document.createElement('a'); a.href = '/archive.zip'; a.download = ''; document.body.append(a); a.click() })(); close()" }),
            .target_closed => {
                try click(tab, "{ href: '/archive.zip', download: '' }");
                _ = try client.tell("Target.closeTarget", .{ .targetId = tab.target });
            },
            .page_closed => {
                try click(tab, "{ href: '/archive.zip', download: '' }");
                _ = try tab.tell("Page.close", .{});
            },
        }
        _ = try client.hears("Target.detachedFromTarget", from, &.{.{ .path = "params.sessionId", .equals = tab.session }});
        if (!run.fx.site.awaitAsked("/archive.zip")) return error.NeverAsked;
        run.fx.site.letGo();
        const one = try heard.begins();
        try testing.expectEqualStrings(tab.target, one.frame);
        _ = try one.completes(2);
        try run.folder.expect("archive.zip");
        try testing.expectEqualStrings("PK", try run.folder.read("archive.zip"));
    };
}

test "a download goes on when the process of its page has gone, and nobody misses a byte of it" {
    if (comptime !has_processes) return error.SkipZigTest;
    for ([_]enum { killed, crashed, left, closed, goes_on }{ .killed, .crashed, .left, .closed, .goes_on }) |way| for ([_][]const u8{ "/long", "/packed" }) |path| {
        errdefer std.debug.print("{t}, {s}\n", .{ way, path });
        var run: Run = undefined;
        try run.start(true);
        defer run.stop();
        const tab = try run.tab();
        _ = try tab.ok("Page.enable", .{});
        const from_here = run.fx.rec.log.items.len;
        var heard: saved.Heard = .from(&run.fx);
        run.fx.site.holdHalf(path, false);
        try click(tab, try tab.format("{{ href: '{s}' }}", .{path}));
        const one = try heard.begins();
        try run.untilItsOwn(one.guid);
        const process = try run.fx.processOf(tab.target);
        switch (way) {
            .killed => platform.killPageProcess(process),
            .crashed => _ = try tab.tell("Page.crash", .{}),
            .left => {
                _ = try tab.ok("Runtime.enable", .{});
                const from = run.fx.rec.log.items.len;
                _ = try tab.tell("Runtime.evaluate", .{ .expression = "console.log('begins'); for (;;) (() => 0)();" });
                _ = try tab.hears("Runtime.consoleAPICalled", from, &.{});
                page_ways.setLimits(run.fx.server, .short);
                try tab.goOn("/page");
                page_ways.setLimits(run.fx.server, .{});
            },
            .closed => _ = try Tab.browser(&run.fx).ok("Target.closeTarget", .{ .targetId = tab.target }),
            .goes_on => {},
        }
        if (way != .goes_on) try untilGone(process);
        run.fx.site.letGo();
        const told = try one.hears("completed");
        try testing.expectEqual(@as(i64, long.len), saved.number(told, "receivedBytes"));
        try run.folder.expect("long.zip");
        try run.expectWhole("long.zip");
        // The page's session hears of it still.
        if (way == .goes_on or way == .left) _ = try tab.hears("Page.downloadProgress", from_here, &.{ .{ .path = "params.guid", .equals = one.guid }, .{ .path = "params.state", .equals = "completed" } });
    };
}

test "a download that the browser has in its cache already is whole too" {
    for (events.forms) |own_processes| {
        errdefer std.debug.print("processes: {}\n", .{own_processes});
        var run: Run = undefined;
        try run.start(own_processes);
        defer run.stop();
        const tab = try run.tab();
        var heard: saved.Heard = .from(&run.fx);
        try tab.expect(try tab.format("{d}", .{long.len}), "fetch('/kept').then(its => its.arrayBuffer()).then(its => String(its.byteLength))");
        // (Whoever asks for it again has no answer.)
        run.fx.site.hold("/kept");
        try click(tab, "{ href: '/kept' }");
        const one = try heard.begins();
        _ = try one.hears("completed");
        try run.expectWhole("long.zip");
        run.fx.site.letGo();
    }
}

/// Until the system has no such process.
fn untilGone(process: i64) !void {
    const waiting: give_up.Deadline = .default();
    while (waiting.on("the page's process to go")) {
        std.posix.kill(@intCast(process), @fromBackingInt(@intCast(0))) catch return;
        std.Io.sleep(testing.io, .fromMilliseconds(1), .awake) catch {};
    }
    return error.StaysForGood;
}

test "a download without its page ends as any other: by its client, by a lost connection, with its browser context and with the browser, and nothing is left of it" {
    if (comptime !has_processes) return error.SkipZigTest;
    for ([_]enum { by_its_client, by_its_server, with_its_context, with_the_browser }{ .by_its_client, .by_its_server, .with_its_context, .with_the_browser }) |way| {
        errdefer std.debug.print("{t}\n", .{way});
        var run: Run = undefined;
        try run.start(true);
        var is_over = false;
        defer if (!is_over) run.stop();
        const client: Tab = .browser(&run.fx);
        const context = cdp.stringAt(try client.ok("Target.createBrowserContext", .{}), "browserContextId").?;
        _ = try client.ok("Browser.setDownloadBehavior", .{ .behavior = "allow", .downloadPath = run.folder.path, .eventsEnabled = true, .browserContextId = context });
        const tab = try Tab.first(&run.fx).opened("/page", context);
        var heard: saved.Heard = .from(&run.fx);
        run.fx.site.holdHalf("/long", way == .by_its_server);
        try click(tab, "{ href: '/long' }");
        const one = try heard.begins();
        try run.untilItsOwn(one.guid);
        const from = run.fx.rec.log.items.len;
        platform.killPageProcess(try run.fx.processOf(tab.target));
        _ = try tab.hears("Inspector.targetCrashed", from, &.{});
        switch (way) {
            .by_its_client => _ = try client.ok("Browser.cancelDownload", .{ .guid = one.guid, .browserContextId = context }),
            .by_its_server => run.fx.site.letGo(),
            .with_its_context => _ = try client.ok("Target.disposeBrowserContext", .{ .browserContextId = context }),
            .with_the_browser => {
                is_over = true;
                run.fx.stop();
                defer run.arena.deinit();
                defer run.folder.remove();
                try run.folder.expect("");
                continue;
            },
        }
        _ = try one.hears("canceled");
        try run.folder.expect("");
    }
}

/// The first word of a page on a download that it waits for no answer to: that the rest is the browser's.
const as_it_lets_go: Gate.Rule = .{ .keeps_from = letsGo, .closes_at = letsGo };

fn letsGo(_: std.mem.Allocator, all: []const u8) bool {
    return Gate.isFor(all, .downloads) and !Gate.isOfCall(all);
}

test "a download is canceled whole in the moment in which its page lets go of it, by its client or because its process ends" {
    if (comptime !has_processes) return error.SkipZigTest;
    for ([_]enum { by_its_client, with_its_page }{ .by_its_client, .with_its_page }) |way| {
        errdefer std.debug.print("{t}\n", .{way});
        var gate: Gate = .{ .rule = as_it_lets_go };
        var run: Run = undefined;
        try run.startWith(.{ .own_processes = true, .close_wait_ms = patience, .between = .{ .context = &gate, .stand = Gate.stand } });
        defer gate.join();
        defer run.stop();
        defer gate.openAll();
        const tab = try gate.tab(&run.fx);
        try tab.go("/page");
        var heard: saved.Heard = .from(&run.fx);
        run.fx.site.holdHalf("/long", false);
        gate.holds.store(true, .release);
        try click(tab, "{ href: '/long' }");
        const one = try heard.begins();
        gate.closed.waitUncancelable(testing.io);
        switch (way) {
            .by_its_client => {
                _ = try Tab.browser(&run.fx).ok("Browser.cancelDownload", .{ .guid = one.guid });
                gate.openAll();
            },
            .with_its_page => {
                // (What it said last is lost: the gate has it.)
                platform.killPageProcess(gate.process);
                platform.pageChannelShutdown(gate.browser);
            },
        }
        _ = try one.hears("canceled");
        try run.folder.expect("");
        run.fx.site.letGo();
    }
}
