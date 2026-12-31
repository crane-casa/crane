//! What a client hears and has of a page's downloads (GitHub #707): Browser.
//! setDownloadBehavior, Browser.cancelDownload and the events Browser.downloadWillBegin and
//! Browser.downloadProgress, as Playwright sends them for each context
//! (packages/playwright-core/src/server/chromium/crBrowser.ts: `allowAndName` with the
//! folder of its artifacts, `deny` with `acceptDownloads: false`) and Puppeteer for its
//! `downloadBehavior`.
//!
//! What is asked and answered is Chrome for Testing 160.0.8195.19's
//! (wpt-results/lanes/cmds1/evidence/downloads/), but where docs/deviations.md says
//! otherwise.

const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const give_up = @import("give_up");
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;
const Str = platform.Str;

const set = "Browser.setDownloadBehavior";
const cancel = "Browser.cancelDownload";

const zip = "Content-Type: application/zip\r\n";
const long: *const [40_000]u8 = std.mem.asBytes(&@as([4000][10]u8, @splat("0123456789".*)));
const pages = [_]events.Page{
    .{ "/page", "<!doctype html><title>page</title><body>", "" },
    .{ "/other", "<!doctype html><title>other</title><body>", "" },
    .{ "/link", "<!doctype html><title>link</title><body style=\"margin: 0\"><a href=/other style=\"display: block; width: 100px; height: 40px\">other</a>", "" },
    .{ "/report", "report", "Content-Type: application/pdf\r\nContent-Disposition: attachment; filename=\"report.pdf\"\r\n" },
    .{ "/long", long, zip ++ "Content-Disposition: attachment; filename=long.zip\r\n" },
    .{ "/archive.zip", "PK", zip },
    .{ "/policy.zip", "PK", zip ++ "Content-Disposition: attachment\r\nContent-Security-Policy: default-src 'none'; sandbox\r\n" },
    .{ "/named", "named", zip ++ "Content-Disposition: attachment; filename=\"plain.zip\"; filename*=UTF-8''%e2%82%ac%20rates.zip\r\n" },
    .{ "/path", "path", zip ++ "Content-Disposition: attachment; filename=\"../../up/x.zip\"\r\n" },
    .{ "/data", "{\"a\":1}", "Content-Type: application/json\r\n" },
    .{ "/nothing", "", zip },
    .{ "/strict", "<!doctype html><title>strict</title><body>", "Content-Security-Policy: default-src 'none'\r\n" },
};

/// A folder for a test's downloads, absolute as a client gives it.
const Folder = struct {
    arena: std.heap.ArenaAllocator = .init(testing.allocator),
    path: []const u8 = "",

    fn make(self: *Folder) !void {
        const arena = self.arena.allocator();
        try platform.makeDirectoryPath(Str.from("tmp"));
        var nonce: [8]u8 = undefined;
        platform.fillRandom(&nonce);
        self.path = try std.fmt.allocPrint(arena, "{s}/cmds1-downloads-{x}", .{ try platform.realPath(arena, Str.from("tmp")), &nonce });
    }

    fn remove(self: *Folder) void {
        platform.deleteTree(Str.from(self.path)) catch {};
        self.arena.deinit();
    }

    /// The names of what is in it, in order, each after a space.
    fn list(self: *Folder) ![]const u8 {
        const arena = self.arena.allocator();
        const entries = platform.listDirectory(arena, Str.from(self.path)) catch |err| return if (err == error.NotFound) "" else err;
        const names = try arena.alloc([]const u8, entries.len);
        for (entries, names) |entry, *name| name.* = entry.name.slice();
        std.mem.sort([]const u8, names, {}, struct {
            fn less(_: void, a: []const u8, b: []const u8) bool {
                return std.mem.lessThan(u8, a, b);
            }
        }.less);
        return std.mem.join(arena, " ", names);
    }

    fn expect(self: *Folder, names: []const u8) !void {
        try testing.expectEqualStrings(names, try self.list());
    }

    fn read(self: *Folder, name: []const u8) ![]const u8 {
        const arena = self.arena.allocator();
        return platform.readFile(arena, Str.from(try std.fmt.allocPrint(arena, "{s}/{s}", .{ self.path, name })), 1 << 20);
    }
};

/// What a client hears of one download after another, on its own session.
const Heard = struct {
    fx: *events.Fixture,
    at: usize,

    fn from(fx: *events.Fixture) Heard {
        return .{ .fx = fx, .at = fx.rec.log.items.len };
    }

    /// The next `Browser.downloadWillBegin`.
    fn begins(self: *Heard) !Download {
        const index = try Tab.browser(self.fx).hears("Browser.downloadWillBegin", self.at, &.{});
        self.at = index + 1;
        const told = self.fx.rec.at(index);
        return .{ .fx = self.fx, .at = self.at, .guid = cdp.stringAt(told, "params.guid").?, .name = cdp.stringAt(told, "params.suggestedFilename").?, .url = cdp.stringAt(told, "params.url").?, .frame = cdp.stringAt(told, "params.frameId").? };
    }
};

const Download = struct {
    fx: *events.Fixture,
    at: usize,
    guid: []const u8,
    name: []const u8,
    url: []const u8,
    frame: []const u8,

    /// The first `Browser.downloadProgress` of it that says `state`.
    fn hears(self: Download, state: []const u8) !std.json.Value {
        errdefer {
            std.debug.print("the download {s} ({s}, {s}) was never {s}; what was told of downloads:\n", .{ self.name, self.guid, self.url, state });
            for (self.fx.rec.log.items) |message| if (std.mem.startsWith(u8, cdp.stringAt(message.value, "method") orelse "", "Browser.download")) std.debug.print("  {f}\n", .{std.json.fmt(message.value, .{})});
        }
        const index = try Tab.browser(self.fx).hears("Browser.downloadProgress", self.at, &.{ .{ .path = "params.guid", .equals = self.guid }, .{ .path = "params.state", .equals = state } });
        return cdp.at(self.fx.rec.at(index), "params").?;
    }

    /// It is whole, with `size` bytes: where the file is.
    fn completes(self: Download, size: i64) ![]const u8 {
        const told = try self.hears("completed");
        errdefer std.debug.print("{f}\n", .{std.json.fmt(told, .{})});
        try testing.expectEqual(size, number(told, "receivedBytes"));
        try testing.expectEqual(size, number(told, "totalBytes"));
        return cdp.stringAt(told, "filePath").?;
    }
};

fn number(value: std.json.Value, name: []const u8) i64 {
    return switch (cdp.at(value, name).?) {
        .integer => |one| one,
        .float => |one| @intFromFloat(one),
        else => -1,
    };
}

/// The user clicks a hyperlink of the page's with these attributes.
fn click(tab: Tab, attributes: []const u8) !void {
    try tab.run(try tab.format("(() => {{ const a = document.createElement('a'); Object.assign(a, {s}); document.body.append(a); a.click(); a.remove() }})()", .{attributes}));
}

test "a client has a page's download in its folder, under its id, and hears of it from its beginning to its end" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    var folder: Folder = .{};
    try folder.make();
    defer folder.remove();
    const client: Tab = .browser(&fx);
    const page: Tab = .first(&fx);
    try page.go("/page");
    // The folder is made with the first download.
    _ = try client.ok(set, .{ .behavior = "allowAndName", .downloadPath = folder.path, .eventsEnabled = true });
    var heard: Heard = .from(&fx);
    try click(page, "{ href: '/report' }");
    const report = try heard.begins();
    try testing.expectEqualStrings("report.pdf", report.name);
    try testing.expectEqualStrings(try page.format("{s}/report", .{fx.origin}), report.url);
    try testing.expectEqualStrings(page.target, report.frame);
    const first = try report.hears("inProgress");
    try testing.expectEqual(0, number(first, "receivedBytes"));
    try testing.expectEqual(6, number(first, "totalBytes"));
    const path = try report.completes(6);
    try testing.expectEqualStrings(try page.format("{s}/{s}", .{ folder.path, report.guid }), path);
    try folder.expect(report.guid);
    try testing.expectEqualStrings("report", try folder.read(report.guid));
    // The page is as it was, and so it is when a client goes to a download.
    try page.expect("page", "document.title");
    const gone = try page.ok("Page.navigate", .{ .url = try page.format("{s}/report", .{fx.origin}) });
    try testing.expectEqualStrings("net::ERR_ABORTED", cdp.stringAt(gone, "errorText").?);
    try testing.expect(cdp.at(gone, "isDownload").?.bool);
    const again = try heard.begins();
    try testing.expect(!std.mem.eql(u8, report.guid, again.guid));
    _ = try again.completes(6);
    try page.expect("page", "document.title");
    // Another session hears nothing that it has not asked for.
    for (fx.rec.log.items) |message| if (std.mem.startsWith(u8, cdp.stringAt(message.value, "method") orelse "", "Browser.")) try testing.expectEqual(null, cdp.stringAt(message.value, "sessionId"));
}

test "a file has the name of its response, of its hyperlink or of its address, and the newest is there" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    var folder: Folder = .{};
    try folder.make();
    defer folder.remove();
    const page: Tab = .first(&fx);
    try page.go("/page");
    _ = try Tab.browser(&fx).ok(set, .{ .behavior = "allow", .downloadPath = folder.path, .eventsEnabled = true });
    const elsewhere = try page.format("http://localhost:{d}", .{fx.site.listener.port()});
    var heard: Heard = .from(&fx);
    for ([_]struct { []const u8, []const u8, []const u8 }{
        .{ "{ href: '/named' }", "\u{20ac} rates.zip", "named" },
        // A path leads nowhere: it is its last name (docs/deviations.md).
        .{ "{ href: '/path' }", "x.zip", "path" },
        .{ "{ href: '/archive.zip' }", "archive.zip", "PK" },
        .{ "{ href: '/other', download: '' }", "other.html", "<!doctype html><title>other</title><body>" },
        .{ "{ href: '/other', download: 'mine.txt' }", "mine.txt", "<!doctype html><title>other</title><body>" },
        .{ "{ href: '/report', download: 'mine.txt' }", "report.pdf", "report" },
        .{ "{ href: 'data:text/plain,abc', download: 'data.txt' }", "data.txt", "abc" },
        .{ "{ href: '/nothing', download: 'nothing.zip' }", "nothing.zip", "" },
        // GitHub's archives come with a policy that sandboxes a document.
        .{ "{ href: '/policy.zip' }", "policy.zip", "PK" },
        // One name again.
        .{ "{ href: '/named', download: 'archive.zip' }", "\u{20ac} rates.zip", "named" },
        .{ "{ href: '/other', download: 'archive.zip' }", "archive.zip", "<!doctype html><title>other</title><body>" },
    }) |case| {
        errdefer std.debug.print("of {s}\n", .{case[0]});
        try click(page, case[0]);
        const one = try heard.begins();
        try testing.expectEqualStrings(case[1], one.name);
        const path = try one.completes(@intCast(case[2].len));
        try testing.expectEqualStrings(try page.format("{s}/{s}", .{ folder.path, case[1] }), path);
        try testing.expectEqualStrings(case[2], try folder.read(case[1]));
    }
    // What a page made, which it lets go of as it has clicked; and its policy is for what the
    // page loads (docs/deviations.md).
    for ([_][]const u8{ "/strict", "/page" }) |where| {
        try page.go(where);
        try page.run("(() => { const a = document.createElement('a'); a.href = URL.createObjectURL(new Blob(['blob'], { type: 'text/plain' })); a.download = 'blob.txt'; a.click(); URL.revokeObjectURL(a.href) })()");
        const made = try heard.begins();
        try testing.expectEqualStrings("blob.txt", made.name);
        _ = try made.completes(4);
    }
    // The attribute is for what is of the page's origin (docs/deviations.md): another's link
    // is followed, and what its server calls an attachment has the server's name.
    try click(page, try page.format("{{ href: '{s}/report', download: 'mine.txt' }}", .{elsewhere}));
    const theirs = try heard.begins();
    try testing.expectEqualStrings("report.pdf", theirs.name);
    _ = try theirs.completes(6);
    try page.expect("page", "document.title");
    const from = fx.rec.log.items.len;
    try click(page, try page.format("{{ href: '{s}/other', download: 'mine.txt' }}", .{elsewhere}));
    _ = try page.hears("Page.loadEventFired", from, &.{});
    try page.expect("other", "document.title");
    try folder.expect("archive.zip blob.txt data.txt mine.txt nothing.zip other.html policy.zip report.pdf x.zip \u{20ac} rates.zip");
}

test "a frame downloads for its page, unless it is sandboxed, and what comes with an error is not saved" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    var folder: Folder = .{};
    try folder.make();
    defer folder.remove();
    const page: Tab = .first(&fx);
    try page.go("/page");
    _ = try Tab.browser(&fx).ok(set, .{ .behavior = "allow", .downloadPath = folder.path, .eventsEnabled = true });
    var heard: Heard = .from(&fx);
    const frame = "(attributes => { const f = document.createElement('iframe'); Object.assign(f, attributes); document.body.append(f) })";
    try page.run(frame ++ "({ src: '/archive.zip' })");
    const framed = try heard.begins();
    try testing.expect(!std.mem.eql(u8, page.target, framed.frame));
    _ = try framed.completes(2);
    try folder.expect("archive.zip");
    // Neither what the frame shows nor what its document asks for.
    try page.run(frame ++ "({ sandbox: 'allow-scripts allow-same-origin', src: '/long' })");
    try page.run(frame ++ "({ sandbox: 'allow-scripts allow-same-origin', id: 'boxed' })");
    try page.run("(() => { const d = boxed.contentDocument, a = d.createElement('a'); a.href = '/long'; a.download = ''; d.body.append(a); a.click(); a.removeAttribute('download'); a.click() })()");
    try testing.expect(fx.site.awaitAsked("/long"));
    // With leave to, both.
    try page.run(frame ++ "({ sandbox: 'allow-downloads', src: '/named' })");
    const allowed = try heard.begins();
    try testing.expectEqualStrings("\u{20ac} rates.zip", allowed.name);
    _ = try allowed.completes(5);
    // A document whose origin is its alone, and what it made: a page that is opened as a file
    // is one.
    try page.run(frame ++ "({ sandbox: 'allow-scripts allow-downloads', srcdoc: \"<script>const a = document.createElement('a'); a.href = URL.createObjectURL(new Blob(['own'])); a.download = 'own.txt'; a.click()</script>\" })");
    const own = try heard.begins();
    try testing.expectEqualStrings("own.txt", own.name);
    _ = try own.completes(3);
    try click(page, "{ href: '/gone', download: 'gone.txt' }");
    const missing = try heard.begins();
    try testing.expectEqualStrings("gone.txt", missing.name);
    const told = try missing.hears("canceled");
    try testing.expectEqual(0, number(told, "receivedBytes"));
    try testing.expectEqual(null, cdp.at(told, "filePath"));
    try folder.expect("archive.zip own.txt \u{20ac} rates.zip");
}

test "a client cancels a download, and nothing is left of its file" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    var folder: Folder = .{};
    try folder.make();
    defer folder.remove();
    const client: Tab = .browser(&fx);
    const page: Tab = .first(&fx);
    try page.go("/page");
    _ = try client.ok(set, .{ .behavior = "allow", .downloadPath = folder.path, .eventsEnabled = true });
    try client.refused(cancel, .{ .guid = "x" }, -32602, "No download item found for the given GUID");
    var heard: Heard = .from(&fx);
    fx.site.holdHalf("/long", false);
    try click(page, "{ href: '/long' }");
    const one = try heard.begins();
    // What has come is in the file, and the file has not its name yet.
    const waiting: give_up.Deadline = .default();
    while (waiting.on("half of the file")) {
        const there = folder.read("long.zip.crdownload") catch continue;
        if (there.len == long.len / 2) break;
    }
    try folder.expect("long.zip.crdownload");
    _ = try client.ok(cancel, .{ .guid = one.guid });
    const told = try one.hears("canceled");
    try testing.expectEqual(0, number(told, "receivedBytes"));
    try testing.expectEqual(@as(i64, long.len), number(told, "totalBytes"));
    try folder.expect("");
    // It has ended, which is no error; another has not begun yet.
    _ = try client.ok(cancel, .{ .guid = one.guid });
    fx.site.letGo();
    try click(page, "{ href: '/long' }");
    _ = try (try heard.begins()).completes(long.len);
    try folder.expect("long.zip");
}

test "a download goes on when its page has gone, and its tab, and ends where its server does" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    var folder: Folder = .{};
    try folder.make();
    defer folder.remove();
    const client: Tab = .browser(&fx);
    const page: Tab = .first(&fx);
    _ = try client.ok(set, .{ .behavior = "allow", .downloadPath = folder.path, .eventsEnabled = true });
    // A tab of its own renderer's, which the server ends with its last tab.
    const tab = try page.opened("/page", null);
    var heard: Heard = .from(&fx);
    // A page starts a link's download, and goes on to its next page before the answer.
    fx.site.hold("/archive.zip");
    try click(tab, "{ href: '/archive.zip', download: '' }");
    try testing.expect(fx.site.awaitHeld());
    try tab.go("/other");
    fx.site.letGo();
    const early = try heard.begins();
    try testing.expectEqualStrings(tab.target, early.frame);
    _ = try early.completes(2);
    fx.site.holdHalf("/long", false);
    try click(tab, "{ href: '/long' }");
    const one = try heard.begins();
    try click(tab, "{ href: '/long', download: 'also.zip' }");
    const two = try heard.begins();
    try testing.expectEqualStrings("long.zip", two.name);
    try tab.go("/page");
    _ = try client.ok("Target.closeTarget", .{ .targetId = tab.target });
    _ = try client.hears("Target.detachedFromTarget", 0, &.{.{ .path = "params.sessionId", .equals = tab.session }});
    fx.site.letGo();
    _ = try one.completes(long.len);
    _ = try two.completes(long.len);
    try folder.expect("archive.zip long.zip");
    try testing.expectEqualStrings(long, try folder.read("long.zip"));
    // A connection that is lost.
    fx.site.holdHalf("/long", true);
    try page.go("/page");
    try click(page, "{ href: '/long' }");
    const cut = try heard.begins();
    fx.site.letGo();
    _ = try cut.hears("canceled");
    try folder.expect("archive.zip long.zip");
}

test "a tab that is opened for a download alone is closed once that has begun, and one that has shown a page, or was opened with none, stays (GitHub #1242)" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    var folder: Folder = .{};
    try folder.make();
    defer folder.remove();
    const client: Tab = .browser(&fx);
    const page: Tab = .first(&fx);
    _ = try client.ok(set, .{ .behavior = "allow", .downloadPath = folder.path, .eventsEnabled = true });
    _ = try client.ok("Target.setDiscoverTargets", .{ .discover = true });
    try page.go("/page");
    for ([_][]const u8{
        "window.w = window.open('/archive.zip')",
        "window.w = window.open('/archive.zip', '', 'width=200,height=100')",
        "window.w = null; window.open('/archive.zip', '', 'noopener')",
        "window.w = null; const a = document.createElement('a'); a.href = '/archive.zip'; a.target = '_blank'; document.body.append(a); a.click(); a.remove()",
        "window.w = null; const f = document.createElement('form'); f.action = '/archive.zip'; f.target = '_blank'; document.body.append(f); f.submit(); f.remove()",
    }) |opens| {
        var heard: Heard = .from(&fx);
        const from = fx.rec.log.items.len;
        try page.run(try page.format("(() => {{ {s} }})()", .{opens}));
        const its = try heard.begins();
        _ = try client.hears("Target.targetDestroyed", from, &.{.{ .path = "params.targetId", .equals = its.frame }});
        _ = try its.completes(2);
        try page.expect("true", "window.w === null || window.w.closed");
    }
    // The client opens one.
    var heard: Heard = .from(&fx);
    const from = fx.rec.log.items.len;
    _ = try client.ok("Target.createTarget", .{ .url = try page.format("{s}/archive.zip", .{fx.origin}) });
    const its = try heard.begins();
    _ = try client.hears("Target.targetDestroyed", from, &.{.{ .path = "params.targetId", .equals = its.frame }});
    _ = try its.completes(2);

    // None of these is told of as gone, and the page that is opened last is.
    const stays = fx.rec.log.items.len;
    for ([_][]const u8{
        "w = window.open(); w.location = '/archive.zip'",
        "w = window.open('about:blank'); w.location = '/archive.zip'",
        "w = window.open('/other'); await new Promise((r) => { w.onload = r }); w.location = '/archive.zip'",
        "const f = document.createElement('iframe'); f.src = '/archive.zip'; document.body.append(f)",
    }) |opens| {
        heard = .from(&fx);
        try page.run(try page.format("(async () => {{ let w = window; {s}; window.w = w; }})()", .{opens}));
        _ = try (try heard.begins()).completes(2);
        try page.expect("false", "window.w.closed");
    }
    const made = try client.ok("Target.createTarget", .{ .url = "about:blank" });
    const blank = try (Tab{ .fx = &fx, .target = cdp.stringAt(made, "targetId").? }).another();
    heard = .from(&fx);
    _ = try blank.ok("Page.navigate", .{ .url = try page.format("{s}/archive.zip", .{fx.origin}) });
    _ = try (try heard.begins()).completes(2);
    const last = try page.opened("/other", null);
    _ = try client.ok("Target.closeTarget", .{ .targetId = last.target });
    const first_gone = try client.hears("Target.targetDestroyed", stays, &.{});
    try testing.expectEqualStrings(last.target, cdp.stringAt(fx.rec.at(first_gone), "params.targetId").?);
}

test "a click with the alt key downloads what a link leads to" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    var folder: Folder = .{};
    try folder.make();
    defer folder.remove();
    const page: Tab = .first(&fx);
    try page.go("/link");
    _ = try Tab.browser(&fx).ok(set, .{ .behavior = "allow", .downloadPath = folder.path, .eventsEnabled = true });
    var heard: Heard = .from(&fx);
    const alt = 1;
    try press(page, alt);
    const other = try heard.begins();
    try testing.expectEqualStrings("other.html", other.name);
    _ = try other.completes(41);
    // What no page may read of another origin, a file may have.
    try page.run(try page.format("document.querySelector('a').href = 'http://localhost:{d}/data'", .{fx.site.listener.port()}));
    try press(page, alt);
    const theirs = try heard.begins();
    try testing.expectEqualStrings("data.json", theirs.name);
    _ = try theirs.completes(7);
    try page.expect("link", "document.title");
    try page.run("document.querySelector('a').href = '/other'");
    // A script's click asks for nothing of it.
    const from = fx.rec.log.items.len;
    try page.run("document.querySelector('a').dispatchEvent(new MouseEvent('click', { altKey: true, bubbles: true }))");
    _ = try page.hears("Page.loadEventFired", from, &.{});
    try page.expect("other", "document.title");
    try testing.expectEqual(null, fx.rec.eventIndex("Browser.downloadWillBegin", "", from, &.{}));
}

/// The user clicks at the page's corner, with the keys `modifiers` held.
fn press(tab: Tab, modifiers: u8) !void {
    for ([_][]const u8{ "mousePressed", "mouseReleased" }) |kind| _ = try tab.ok("Input.dispatchMouseEvent", .{ .type = kind, .x = 10, .y = 10, .button = "left", .clickCount = 1, .modifiers = modifiers });
}

test "a client answers a link's download in its server's place" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    var folder: Folder = .{};
    try folder.make();
    defer folder.remove();
    const page: Tab = .first(&fx);
    try page.go("/page");
    _ = try Tab.browser(&fx).ok(set, .{ .behavior = "allow", .downloadPath = folder.path, .eventsEnabled = true });
    _ = try page.ok("Fetch.enable", .{ .patterns = &[_]struct { urlPattern: []const u8 }{.{ .urlPattern = "*/archive.zip" }} });
    var heard: Heard = .from(&fx);
    try click(page, "{ href: '/archive.zip', download: 'mine.zip' }");
    const paused = cdp.at(fx.rec.at(try page.hears("Fetch.requestPaused", heard.at, &.{})), "params").?;
    try testing.expectEqualStrings("Document", cdp.stringAt(paused, "resourceType").?);
    try testing.expectEqualStrings(page.target, cdp.stringAt(paused, "frameId").?);
    // No Network event names it, and a client that saw a name would wait for one.
    try testing.expectEqual(null, cdp.at(paused, "networkId"));
    _ = try page.ok("Fetch.fulfillRequest", .{
        .requestId = cdp.stringAt(paused, "requestId").?,
        .responseCode = 200,
        .responseHeaders = &[_]struct { name: []const u8, value: []const u8 }{.{ .name = "Content-Disposition", .value = "attachment; filename=mocked.zip" }},
        .body = "bW9ja2Vk",
    });
    const mocked = try heard.begins();
    try testing.expectEqualStrings("mocked.zip", mocked.name);
    _ = try mocked.completes(6);
    try testing.expectEqualStrings("mocked", try folder.read("mocked.zip"));
}

test "each context has its own say of downloads, which ends with the session that had it" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    var folder: Folder = .{};
    try folder.make();
    defer folder.remove();
    const client: Tab = .browser(&fx);
    const page: Tab = .first(&fx);
    try page.go("/page");
    var heard: Heard = .from(&fx);
    // Nobody has said where to: it is told, and nothing is saved (docs/deviations.md).
    _ = try client.ok(set, .{ .behavior = "default", .eventsEnabled = true });
    try click(page, "{ href: '/report' }");
    _ = try (try heard.begins()).hears("canceled");
    _ = try client.ok(set, .{ .behavior = "deny", .eventsEnabled = true });
    try click(page, "{ href: '/report' }");
    const denied = try heard.begins();
    try testing.expectEqual(6, number(try denied.hears("inProgress"), "totalBytes"));
    _ = try denied.hears("canceled");
    // Another context, which hears of this one's.
    const context = cdp.stringAt(try client.ok("Target.createBrowserContext", .{}), "browserContextId").?;
    _ = try client.ok(set, .{ .behavior = "allow", .browserContextId = context, .downloadPath = folder.path, .eventsEnabled = true });
    try click(page, "{ href: '/report' }");
    _ = try (try heard.begins()).hears("canceled");
    const inside = try page.opened("/page", context);
    try click(inside, "{ href: '/report' }");
    _ = try (try heard.begins()).completes(6);
    try folder.expect("report.pdf");
    // It ends with the context, too.
    fx.site.holdHalf("/long", false);
    try click(inside, "{ href: '/long' }");
    const last = try heard.begins();
    try client.refused(cancel, .{ .guid = last.guid }, -32602, "No download item found for the given GUID");
    _ = try client.ok("Target.disposeBrowserContext", .{ .browserContextId = context });
    _ = try last.hears("canceled");
    try folder.expect("report.pdf");
    fx.site.letGo();
    // A second session of the client's.
    const second: Tab = .{ .fx = &fx, .session = cdp.stringAt(try client.ok("Target.attachToBrowserTarget", .{}), "sessionId").? };
    _ = try second.ok(set, .{ .behavior = "allow", .downloadPath = folder.path });
    try click(page, "{ href: '/archive.zip' }");
    _ = try (try heard.begins()).completes(2);
    try second.detach();
    try click(page, "{ href: '/archive.zip' }");
    _ = try (try heard.begins()).hears("canceled");
    // A session that asks for no events hears of none.
    _ = try client.ok(set, .{ .behavior = "allow", .downloadPath = folder.path });
    const from = fx.rec.log.items.len;
    try click(page, "{ href: '/named' }");
    const waiting: give_up.Deadline = .default();
    while (waiting.on("a file that nobody is told of")) {
        _ = folder.read("\u{20ac} rates.zip") catch continue;
        break;
    }
    try page.expect("page", "document.title");
    try testing.expectEqual(null, fx.rec.eventIndex("Browser.downloadWillBegin", "", from, &.{}));
    try client.refused(set, .{ .behavior = "allow" }, -32602, "downloadPath not provided");
    // The MCP server's own (domains/downloads.zig) is no client's.
    try client.refused("Browser._craneSaveDownloads", .{ .maxFiles = 1, .maxBytes = 1 }, -32601, "'Browser._craneSaveDownloads' wasn't found");
    try client.refused(set, .{ .behavior = "deny", .browserContextId = "ABC" }, -32602, "Failed to find browser context for id ABC");
    try client.refused(cancel, .{ .guid = "x", .browserContextId = "ABC" }, -32602, "Failed to find browser context for id ABC");
}

test "a page's session hears of its downloads too, and says where they go" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    var folder: Folder = .{};
    try folder.make();
    defer folder.remove();
    const page: Tab = .first(&fx);
    try page.go("/page");
    _ = try page.ok("Page.setDownloadBehavior", .{ .behavior = "allow", .downloadPath = folder.path });
    _ = try page.ok("Network.enable", .{});
    var from = fx.rec.log.items.len;
    try click(page, "{ href: '/report' }");
    const begun = fx.rec.at(try page.hears("Page.downloadWillBegin", from, &.{.{ .path = "params.suggestedFilename", .equals = "report.pdf" }}));
    try testing.expectEqualStrings(page.target, cdp.stringAt(begun, "params.frameId").?);
    _ = try page.hears("Page.downloadProgress", from, &.{ .{ .path = "params.guid", .equals = cdp.stringAt(begun, "params.guid").? }, .{ .path = "params.state", .equals = "completed" } });
    try folder.expect("report.pdf");
    // The navigation has ended where the download began, for whoever counts the page's
    // requests; and a link's download is none of them.
    const ended = fx.rec.at(try page.hears("Network.loadingFailed", from, &.{.{ .path = "params.type", .equals = "Document" }}));
    try testing.expectEqualStrings("net::ERR_ABORTED", cdp.stringAt(ended, "params.errorText").?);
    try testing.expect(cdp.at(ended, "params.canceled").?.bool);
    from = fx.rec.log.items.len;
    try click(page, "{ href: '/report', download: '' }");
    _ = try page.hears("Page.downloadProgress", from, &.{.{ .path = "params.state", .equals = "completed" }});
    try testing.expectEqual(null, fx.rec.eventIndex("Network.requestWillBeSent", page.session, from, &.{}));
    try page.refused("Page.setDownloadBehavior", .{ .behavior = "allow" }, -32602, "downloadPath not provided");
    // It ends with the session.
    const second = try page.another();
    _ = try second.ok("Page.enable", .{});
    try page.detach();
    try click(second, "{ href: '/archive.zip' }");
    _ = try second.hears("Page.downloadProgress", from, &.{.{ .path = "params.state", .equals = "canceled" }});
    try folder.expect("report.pdf");
}
