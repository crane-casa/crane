//! The end of a Browser whose process ends right behind it (Browser.leave, GitHub #1106).
//!
//! A program that printed its page has nothing more to do, and took the page apart all the same, object by object: a tenth to a third of
//! the instructions of a whole run. It leaves it as it stands now, and the system takes all of its memory back. What has to be seen to is
//! what is there afterwards: the profile.
//!
//! What this file pins:
//! - when `leave` returns, everything that the page stored a moment before is in the profile directory: localStorage, whose writes wait
//!   for seconds, a cookie, a database's transaction - with a Profile of several Browsers, once the last of them has left. A copy of the
//!   directory, made while the Browser still stands, is what the program's next run would find;
//! - what the page wants sent whatever becomes of it has left by then, to its last byte: a beacon, a fetch with keepalive, one that waits
//!   for its preflight, and a fetchLater(), which a page's end sends; and a request that cannot leave keeps nobody for long;
//! - it took nothing apart: the page is there, and so are its nodes;
//! - what another thread asked of the Browser is answered, also what its loop had taken and not come to, and a message of a page's session,
//!   which waits beside the loop: a host waits for the one, and DevTools' thread for the other.
//!
//! The Browsers here are ended afterwards as any test's.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const browser_mod = @import("browser");
const Browser = browser_mod.Browser;
const Profile = browser_mod.Profile;
const profile_page = @import("profile_page.zig");
const give_up = @import("give_up");
const Site = @import("site.zig").Site;
/// runtime.BrowserPause, the messages of the pages' sessions (this suite does not import runtime; the host's field names the type).
const SessionMessages = std.meta.Child(std.meta.Child(@FieldType(browser_mod.BrowserHost, "pause")));

const page_url = "https://example.test/";

const Directories = struct {
    tmp: std.testing.TmpDir,
    first: []u8,
    second: []u8,

    fn make() !Directories {
        var tmp = testing.tmpDir(.{});
        errdefer tmp.cleanup();
        const base = try tmp.dir.realPathFileAlloc(testing.io, ".", testing.allocator);
        defer testing.allocator.free(base);
        const first = try std.fs.path.join(testing.allocator, &.{ base, "profile" });
        errdefer testing.allocator.free(first);
        return .{ .tmp = tmp, .first = first, .second = try std.fs.path.join(testing.allocator, &.{ base, "copy" }) };
    }

    fn remove(self: *Directories) void {
        testing.allocator.free(self.first);
        testing.allocator.free(self.second);
        self.tmp.cleanup();
    }

    /// The first directory as it is on the disk now, in the second.
    fn copy(self: *Directories) !void {
        const io = testing.io;
        var from = try self.tmp.dir.openDir(io, "profile", .{ .iterate = true });
        defer from.close(io);
        try self.tmp.dir.createDirPath(io, "copy");
        var to = try self.tmp.dir.openDir(io, "copy", .{});
        defer to.close(io);
        var walker = try from.walk(testing.allocator);
        defer walker.deinit();
        while (try walker.next(io)) |entry| switch (entry.kind) {
            .directory => try to.createDirPath(io, entry.path),
            .file => try from.copyFile(entry.path, to, entry.path, io, .{}),
            else => {},
        };
    }
};

/// A Browser that leaves takes nothing of a Profile apart that it is the last holder of: a test that has none keeps none for it.
fn openPage(given: browser_mod.BrowserConfig) !*Browser {
    var config = given;
    config.own_profile = false;
    const browser = try Browser.init(testing.allocator, config);
    errdefer browser.deinit();
    const page = browser.current_context orelse return error.NoPage;
    try page.loadHTML("<!DOCTYPE html><title>storage</title><p id=p>text</p>", .{ .base_url = page_url });
    return browser;
}

fn expectScript(browser: *Browser, script: []const u8, want: []const u8) !void {
    const page = browser.current_context orelse return error.NoPage;
    const got = try page.evaluateScriptToString(script, testing.allocator);
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(want, got);
}

fn expectAnswer(browser: *Browser, script: []const u8, want: []const u8) !void {
    try expectScript(browser, script, "asked");
    const got = try profile_page.awaitAnswer(browser);
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(want, got);
}

const store =
    \\globalThis.answer = 'pending';
    \\localStorage.setItem('kept', 'one'); localStorage.setItem('kept', 'two'); document.cookie = 'biscuit=yes; max-age=100000';
    \\(async () => {
    \\  const opening = indexedDB.open('d', 1); opening.onupgradeneeded = () => opening.result.createObjectStore('s');
    \\  const db = await new Promise((done, fail) => { opening.onsuccess = () => done(opening.result); opening.onerror = () => fail(opening.error); });
    \\  const writing = db.transaction('s', 'readwrite'); writing.objectStore('s').put('three', 'k');
    \\  await new Promise((done) => { writing.oncomplete = done; }); localStorage.setItem('last', 'four'); return 'stored';
    \\})().then((said) => { answer = said; }, (e) => { answer = String(e); }); 'asked'
;
const read =
    \\globalThis.answer = 'pending';
    \\(async () => {
    \\  const opening = indexedDB.open('d', 1); opening.onupgradeneeded = () => opening.result.createObjectStore('s');
    \\  const db = await new Promise((done, fail) => { opening.onsuccess = () => done(opening.result); opening.onerror = () => fail(opening.error); });
    \\  const asking = db.transaction('s').objectStore('s').get('k'); const got = await new Promise((done) => { asking.onsuccess = () => done(asking.result); });
    \\  return [localStorage.getItem('kept'), localStorage.getItem('last'), document.cookie, got].join();
    \\})().then((said) => { answer = said; }, (e) => { answer = String(e); }); 'asked'
;

/// Each Browser on a thread of its own, as the directory's other tests have theirs.
fn onThread(comptime case: anytype, arguments: anytype) !void {
    const Run = struct {
        arguments: @TypeOf(arguments),
        failure: ?anyerror = null,

        fn thread(self: *@This()) void {
            @call(.auto, case, self.arguments) catch |err| {
                self.failure = err;
            };
        }
    };
    var run: Run = .{ .arguments = arguments };
    const thread = try std.Thread.spawn(.{}, Run.thread, .{&run});
    thread.join();
    if (run.failure) |err| return err;
}

fn isThere(directory: []const u8) !void {
    const browser = try openPage(.{ .snapshot_path = "", .profile_dir = directory });
    defer browser.deinit();
    try expectAnswer(browser, read, "two,four,biscuit=yes,three");
}

fn whatAPageStored() !void {
    var directories = try Directories.make();
    defer directories.remove();
    const browser = try openPage(.{ .snapshot_path = "", .profile_dir = directories.first });
    defer browser.deinit();
    try expectAnswer(browser, store, "stored");
    const nodes = browser.scope.slab.stats().total_allocated;
    browser.leave();
    // Nothing is taken apart, and nothing made for it but what the stores needed.
    try testing.expect(browser.current_context != null and browser.agent != null);
    try testing.expect(browser.scope.slab.stats().total_allocated >= nodes);
    try directories.copy();
    try onThread(isThere, .{@as([]const u8, directories.second)});
}

test "node650: what a page stored is in the profile directory when its Browser has left, and the page is as it was" {
    try onThread(whatAPageStored, .{});
}

fn whatAProfileKeeps() !void {
    var directories = try Directories.make();
    defer directories.remove();
    // (Not the test's allocator: nobody frees a Profile that was left.)
    const profile = try Profile.create(std.heap.page_allocator, .{ .profile_dir = directories.first });
    {
        const browser = try openPage(.{ .snapshot_path = "", .profile = profile });
        defer browser.deinit();
        try expectAnswer(browser, store, "stored");
        // One holder less is not the last.
        profile.retain();
        profile.leave();
        try expectScript(browser, "localStorage.setItem('last', 'four'); localStorage.getItem('last')", "four");
    }
    profile.leave();
    try directories.copy();
    try onThread(isThere, .{@as([]const u8, directories.second)});
}

test "node650: what the Browsers of a Profile stored is in its directory when the last holder has left" {
    try onThread(whatAProfileKeeps, .{});
}

/// A Browser at a page of `site`, whose requests wait for `latency_ms` before they leave.
fn openSite(site: *Site, latency_ms: u32) !*Browser {
    const url = try site.url(testing.allocator, "/b.html");
    defer testing.allocator.free(url);
    const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "", .own_profile = false });
    errdefer browser.deinit();
    try browser.navigate(url, .window);
    const page = browser.current_context orelse return error.NoPage;
    const tab = page.browsing_context orelse return error.NoPage;
    try tab.host_overrides.setNetworkConditions(tab.allocator, 1, &.{.{ .url_pattern = "", .conditions = .{ .latency_ms = latency_ms } }});
    return browser;
}

fn whatAPageSends() !void {
    const site = try Site.start(testing.allocator);
    defer site.stop();
    const browser = try openSite(site, 50);
    defer browser.deinit();
    const fetches = &browser.agent_host.fetches;
    // One that is cross-origin and of a type that is not safelisted is asked for first (a CORS-preflight request), and is answered with none
    // of the headers that allow it: what is to leave is the question.
    inline for (.{
        "navigator.sendBeacon('/beacon', 'b')",
        "!!fetch('/kept', { method: 'POST', body: 'k', keepalive: true })",
        "fetchLater('/later', { method: 'POST', body: 'l' }).activated === false",
        "navigator.sendBeacon('http://localhost:' + location.port + '/asked-first', new Blob(['{}'], { type: 'application/json' }))",
    }) |send| {
        const before = site.requests.load(.acquire);
        try expectScript(browser, "String(" ++ send ++ ")", "true");
        browser.leave();
        errdefer std.debug.print("not sent: {s}\n", .{send});
        try testing.expect(!fetches.hasToBeSent());
        const deadline = give_up.Deadline.default();
        while (site.requests.load(.acquire) == before) {
            if (deadline.expired()) return error.TestConditionNeverCame;
            std.Thread.yield() catch {};
        }
    }
}

test "node650: what a page wants sent whatever becomes of it has left when its Browser has" {
    try onThread(whatAPageSends, .{});
}

fn whatCannotLeave() !void {
    const site = try Site.start(testing.allocator);
    defer site.stop();
    // (An hour, which the test does not wait for.)
    const browser = try openSite(site, 3_600_000);
    defer browser.deinit();
    try expectScript(browser, "String(navigator.sendBeacon('/beacon', 'b'))", "true");
    browser.leave();
    try testing.expect(browser.agent_host.fetches.hasToBeSent());
}

test "node650: a request that cannot leave does not keep a Browser that does" {
    try onThread(whatCannotLeave, .{});
}

/// What another thread asks of a Browser: a task of its loop, or a message of a page's session, which waits beside the loop. One that
/// `kills` ends the agent, as a host does that ends (BrowserHost.endPages).
const Asked = struct {
    kills: ?*std.atomic.Value(bool) = null,
    ran: u32 = 0,
    dropped: u32 = 0,

    fn post(self: *Asked, browser: *Browser) !void {
        const loop = browser.event_loop orelse return error.NoLoop;
        if (!loop.taskSink().post(.{ .run = run, .drop = drop, .data = self, .source = .internal })) return error.BrowserGone;
    }

    /// Whether the message waits, or - it is dropped at once - the Browser is gone.
    fn postMessage(self: *Asked, browser: *Browser) !bool {
        const messages = try browser.scope.of(SessionMessages);
        return messages.postMessage(.{ .run = run, .drop = drop, .data = self, .source = .internal });
    }

    fn run(data: ?*anyopaque) void {
        const self: *Asked = @ptrCast(@alignCast(data.?));
        self.ran += 1;
        if (self.kills) |killed| killed.store(true, .release);
    }

    fn drop(data: ?*anyopaque) void {
        const self: *Asked = @ptrCast(@alignCast(data.?));
        self.dropped += 1;
    }
};

fn whatAHostAsks() !void {
    var last: Asked = .{};
    var waiting: Asked = .{};
    {
        const browser = try openPage(.{ .snapshot_path = "" });
        defer browser.deinit();
        last.kills = &browser.agent_host.killed;
        try last.post(browser);
        try waiting.post(browser);
        // One turn takes both, and runs nothing more once the agent is killed.
        _ = try browser.runEventLoopBlocking(0);
        try testing.expectEqual(1, last.ran);
        try testing.expectEqual(0, waiting.ran + waiting.dropped);
        browser.leave();
        try testing.expectEqual(1, waiting.dropped);
    }
    // The end that a build which looks for leaks goes on to drops it no second time.
    try testing.expectEqual(1, waiting.dropped);
    try testing.expectEqual(0, waiting.ran + last.dropped);
}

test "node650: what a host asked of a Browser that leaves is answered, though its loop had taken it and not come to it" {
    try onThread(whatAHostAsks, .{});
}

fn whatASessionAsks() !void {
    var waiting: Asked = .{};
    var late: Asked = .{};
    {
        const browser = try openPage(.{ .snapshot_path = "" });
        defer browser.deinit();
        try testing.expect(try waiting.postMessage(browser));
        browser.leave();
        // DevTools' thread waits for the message that ends its sessions (browser_side.uninstallAndWait), and the program for that thread.
        try testing.expectEqual(1, waiting.dropped);
        try testing.expect(!try late.postMessage(browser));
        try testing.expectEqual(1, late.dropped);
    }
    try testing.expectEqual(1, waiting.dropped);
    try testing.expectEqual(0, waiting.ran + late.ran);
}

test "node650: a message of a page's session that a Browser had not come to when it left is answered, and a later one at once" {
    try onThread(whatASessionAsks, .{});
}
