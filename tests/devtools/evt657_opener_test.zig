//! Who opened a tab, in its target's info (GitHub #1257). Playwright makes its
//! `popup` event out of `openerId`, and a link with target=_blank opens its tab
//! with no opener that a script could reach: such a tab named nobody, and the
//! event never came. Chrome 160.0.8195.19 (its answers, for each way below):
//! - `openerId` is the target of the page whose document opened the tab, a
//!   frame's page for a script in a frame, on the tab's page target; and on its
//!   tab target once the two are there, for who lists them or comes later. As the
//!   tab target is made it names nobody (GitHub #1552): Puppeteer's
//!   `waitForTarget(t => t.opener() === page.target())` takes the first that does,
//!   and wants the page. `openerFrameId` is the frame itself;
//! - `canAccessOpener` says whether the tab has an opener, as `window.opener`
//!   does: not for a link or a form with target=_blank, nor with noopener;
//! - the page stays named while it lives, and is named no more once it is
//!   closed.

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const devtools = @import("devtools");
const fixture = @import("f3_worker_fixture.zig");

const Fixture = fixture.Fixture;
const LeakChecked = fixture.LeakChecked;

const Way = struct {
    name: []const u8,
    /// Runs on the page; opens /other/page.html in a new tab, with `query`.
    source: []const u8,
    query: []const u8,
    /// `window.opener` is there in the new tab.
    reachable: bool,
    from_frame: bool = false,
};

const ways = [_]Way{
    .{ .name = "a link with target=_blank", .source = "const a = document.createElement('a'); a.href = '/other/page.html?link'; a.target = '_blank'; document.body.append(a); a.click(); 0", .query = "?link", .reachable = false },
    .{ .name = "a link with target=_blank and rel=opener", .source = "const b = document.createElement('a'); b.href = '/other/page.html?rel'; b.target = '_blank'; b.rel = 'opener'; document.body.append(b); b.click(); 0", .query = "?rel", .reachable = true },
    .{ .name = "a form with target=_blank", .source = "const f = document.createElement('form'); f.action = '/other/page.html'; f.innerHTML = '<input name=form>'; f.target = '_blank'; document.body.append(f); f.submit(); 0", .query = "?form=", .reachable = false },
    .{ .name = "window.open()", .source = "window.open('/other/page.html?open'); 0", .query = "?open", .reachable = true },
    .{ .name = "window.open() with noopener", .source = "window.open('/other/page.html?noopener', '_blank', 'noopener'); 0", .query = "?noopener", .reachable = false },
    .{ .name = "a script in a frame", .source = "const i = document.createElement('iframe'); i.srcdoc = '<script>open(\"/other/page.html?frame\")</script>'; document.body.append(i); 0", .query = "?frame", .reachable = true, .from_frame = true },
    .{ .name = "a link in a frame", .source = "const j = document.createElement('iframe'); j.srcdoc = '<a href=\"/other/page.html?framelink\" target=_blank>a</a><script>document.querySelector(\"a\").click()</script>'; document.body.append(j); 0", .query = "?framelink", .reachable = false, .from_frame = true },
};

/// `info`, a TargetInfo, names the fixture's page as the one that opened it.
fn expectOpener(fx: *Fixture, info: std.json.Value, way: Way) !void {
    errdefer std.debug.print("opened by {s}: {s}\n", .{ way.name, cdp.stringAt(info, "type") orelse "?" });
    try testing.expectEqualStrings(fx.pageId(), cdp.stringAt(info, "openerId") orelse return error.NamesNobody);
    try testing.expectEqual(way.reachable, cdp.at(info, "canAccessOpener").?.bool);
    const frame = cdp.stringAt(info, "openerFrameId") orelse return error.NamesNoFrame;
    try testing.expectEqual(way.from_frame, !std.mem.eql(u8, fx.pageId(), frame));
}

fn run(fx: *Fixture, source: []const u8) !void {
    fx.allocator.free(try fx.evaluate(source));
}

test "a tab names the page that opened it, however it was opened, on its page target, and says whether it can reach it; its tab target names nobody as it is made" {
    var gpa: LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    var fx = try Fixture.open(gpa.allocator(), .{});
    defer fx.close();

    for (ways) |way| {
        var source_buffer: [512]u8 = undefined;
        try run(&fx, try std.fmt.bufPrint(&source_buffer, "{{ {s} }}", .{way.source}));
        const tab = try fx.awaitEvent("Target.targetCreated", "", "tab");
        defer tab.deinit();
        try expectNobody(cdp.at(tab.value, "params.targetInfo").?);
        const page = try fx.awaitEvent("Target.targetCreated", "", "page");
        defer page.deinit();
        try expectOpener(&fx, cdp.at(page.value, "params.targetInfo").?, way);
        // As its page comes to its first address, nothing has changed for who hears of the tab: it has begun.
        while (true) {
            const changed = try fx.awaitEvent("Target.targetInfoChanged", "", "page");
            defer changed.deinit();
            if (std.mem.endsWith(u8, cdp.stringAt(changed.value, "params.targetInfo.url").?, way.query)) break;
        }
        const listed = try fx.call("Target.getTargets", "{\"filter\":[{\"type\":\"tab\"}]}", "");
        defer listed.deinit();
        for (cdp.at(listed.value, "result.targetInfos").?.array.items) |info| {
            if (std.mem.endsWith(u8, cdp.stringAt(info, "url").?, way.query)) break try expectOpener(&fx, info, way);
        } else return error.NoTab;
        while (fx.client.?.queued.pop()) |text| {
            defer fx.allocator.free(text);
            const told = try std.json.parseFromSlice(std.json.Value, fx.allocator, text, .{});
            defer told.deinit();
            if (!std.mem.eql(u8, cdp.stringAt(told.value, "method") orelse continue, "Target.targetInfoChanged")) continue;
            try testing.expect(!std.mem.eql(u8, "tab", cdp.stringAt(told.value, "params.targetInfo.type").?));
        }
    }
}

fn expectNobody(info: std.json.Value) !void {
    errdefer std.debug.print("{f}\n", .{std.json.fmt(info, .{})});
    for ([_][]const u8{ "openerId", "openerFrameId" }) |name| try testing.expectEqual(null, cdp.at(info, name));
    try testing.expect(!cdp.at(info, "canAccessOpener").?.bool);
}

test "a tab that a client makes has its page's address from the first" {
    var gpa: LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    var fx = try Fixture.open(gpa.allocator(), .{});
    defer fx.close();
    try fx.ok("Target.createTarget", "{\"url\":\"about:blank\"}", "");
    for ([_][]const u8{ "tab", "page" }) |kind| {
        const made = try fx.awaitEvent("Target.targetCreated", "", kind);
        defer made.deinit();
        try testing.expectEqualStrings("about:blank", cdp.stringAt(made.value, "params.targetInfo.url").?);
    }
}

test "a client that connects once the tabs are there is told who opened them as well" {
    var gpa: LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    const allocator = gpa.allocator();
    var fx = try Fixture.open(allocator, .{});
    defer fx.close();

    var source_buffer: [512]u8 = undefined;
    for (ways) |way| {
        try run(&fx, try std.fmt.bufPrint(&source_buffer, "{{ {s} }}", .{way.source}));
        // At its address, by which it is known below.
        while (true) {
            const page = try fx.awaitEvent("Target.targetInfoChanged", "", "page");
            defer page.deinit();
            if (std.mem.endsWith(u8, cdp.stringAt(page.value, "params.targetInfo.url").?, way.query)) break;
        }
    }
    fx.stopServer();
    fx.server = try devtools.Server.start(allocator, .{ .port = 0, .default_host = (try fx.browserHost()) });
    var path_buffer: [96]u8 = undefined;
    fx.client = try cdp.Client.openWebSocket(allocator, fx.server.?.port, try std.fmt.bufPrint(&path_buffer, "/devtools/browser/{s}", .{fx.server.?.browser_id.slice()}), null);
    const listed = try fx.call("Target.getTargets", "{}", "");
    defer listed.deinit();
    var url_buffer: [96]u8 = undefined;
    // The first page's id is another server's, and so another text.
    const first = for (cdp.at(listed.value, "result.targetInfos").?.array.items) |info| {
        if (std.mem.eql(u8, cdp.stringAt(info, "url").?, try fx.url(&url_buffer, "/page.html"))) break cdp.stringAt(info, "targetId").?;
    } else return error.NoFirstPage;
    @memcpy(&fx.page_id_buffer, first);
    for (ways) |way| {
        const info = for (cdp.at(listed.value, "result.targetInfos").?.array.items) |info| {
            if (std.mem.endsWith(u8, cdp.stringAt(info, "url").?, way.query)) break info;
        } else return error.NoTab;
        try expectOpener(&fx, info, way);
    }
}

test "a page that is closed is named no more by the tab that it opened" {
    var gpa: LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    var fx = try Fixture.open(gpa.allocator(), .{});
    defer fx.close();

    // A chain: the page opens one tab, which opens another.
    try run(&fx, "window.open('/other/page.html?first'); 0");
    const first = try fx.awaitEvent("Target.targetCreated", "", "page");
    defer first.deinit();
    const first_id = cdp.stringAt(first.value, "params.targetInfo.targetId").?;
    var params_buffer: [128]u8 = undefined;
    const attached = try fx.call("Target.attachToTarget", try std.fmt.bufPrint(&params_buffer, "{{\"targetId\":\"{s}\",\"flatten\":true}}", .{first_id}), "");
    defer attached.deinit();
    try fx.ok("Runtime.evaluate", "{\"expression\":\"open('/other/page.html?second'); 0\"}", cdp.stringAt(attached.value, "result.sessionId").?);
    const second = try fx.awaitEvent("Target.targetCreated", "", "page");
    defer second.deinit();
    try testing.expectEqualStrings(first_id, cdp.stringAt(second.value, "params.targetInfo.openerId") orelse return error.NamesNobody);

    try fx.ok("Target.closeTarget", try std.fmt.bufPrint(&params_buffer, "{{\"targetId\":\"{s}\"}}", .{first_id}), "");
    while (true) {
        const gone = try fx.awaitEvent("Target.targetDestroyed", "", null);
        defer gone.deinit();
        if (std.mem.eql(u8, first_id, cdp.stringAt(gone.value, "params.targetId").?)) break;
    }
    const info = try fx.call("Target.getTargetInfo", try std.fmt.bufPrint(&params_buffer, "{{\"targetId\":\"{s}\"}}", .{cdp.stringAt(second.value, "params.targetInfo.targetId").?}), "");
    defer info.deinit();
    try testing.expect(cdp.at(info.value, "result.targetInfo.openerId") == null);
    try testing.expect(!cdp.at(info.value, "result.targetInfo.canAccessOpener").?.bool);
}
