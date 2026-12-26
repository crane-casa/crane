//! `--blockedUrlPattern` and `--allowedUrlPattern` keep the pages of an MCP client away from a site (GitHub #1514): from what a page opens and
//! starts as well, and from its first request on. The server tells each new page and worker its rules once it has heard of it, and the document
//! of a popup and the first request of a shared worker had gone out by then.
//!
//! The site says what it was asked for. It stands for the address that the browser is to be kept away from.

const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const events = @import("page_events.zig");
const daemon_mod = @import("cmds1_mcp_daemon.zig");
const Daemon = daemon_mod.Daemon;
const Client = daemon_mod.Client;

const pages = [_]events.Page{
    .{ "/start", "<!doctype html><title>start</title><p>start", "" },
    .{ "/speaks", "<!doctype html><title>speaks</title><script>opener.postMessage('it speaks', '*')</script>", "" },
    .{ "/goes-on", "", "Location: /refused?redirected\r\n" },
    .{ "/refused", "<!doctype html><title>refused</title>", "" },
    .{ "/dedicated.js", "fetch('/refused?dedicated').catch(() => {}).then(() => fetch('/dedicated-done'))", "" },
    .{ "/shared.js", "fetch('/refused?shared').catch(() => {}).then(() => fetch('/shared-done'))", "" },
    .{ "/service.js", "fetch('/refused?service').catch(() => {}).then(() => fetch('/service-done'))", "" },
    .{ "/dedicated-done", "done", "" },
    .{ "/shared-done", "done", "" },
    .{ "/service-done", "done", "" },
};

/// Every way of a page to have something else ask for an address, and one that is allowed, which says when it runs.
const opens =
    \\() => {
    \\  open('/refused?popup');
    \\  open('/refused?noopener', '', 'noopener');
    \\  const link = document.createElement('a'); link.href = '/refused?link'; link.target = '_blank'; document.body.append(link); link.click();
    \\  const form = document.createElement('form'); form.action = '/refused?form'; form.method = 'post'; form.target = '_blank'; document.body.append(form); form.submit();
    \\  open('/goes-on');
    \\  new Worker('/dedicated.js'); new SharedWorker('/shared.js'); navigator.serviceWorker.register('/service.js');
    \\  return new Promise(done => { onmessage = e => done(e.data); open('/speaks'); });
    \\}
;

test "the URL rules hold for whatever a page opens or starts, from its first request on" {
    var d: Daemon = .{};
    try d.start(&pages, .{ .blocked_url_patterns = &.{"*://*:*/refused"} });
    defer d.stop();
    try d.open("/start");
    var client: Client = try .come(&d);
    try client.expect("it speaks", "evaluate_script", try d.format("{{\"pageId\":1,\"function\":{f}}}", .{std.json.fmt(@as([]const u8, opens), .{})}));
    for ([_][]const u8{ "/goes-on", "/dedicated-done", "/shared-done", "/service-done" }) |ran| try d.asked(ran);
    // The page and the six that it opened.
    try client.expect("\n7: ", "list_pages", "{}");
    const asked = try d.site.takeAsked(d.arena.allocator());
    if (std.mem.indexOf(u8, asked, "/refused") == null) return;
    std.debug.print("the site was asked for\n{s}", .{asked});
    return error.LetThrough;
}

test "a page that waits for its rules goes on when the client goes at that moment" {
    var d: Daemon = .{};
    try d.start(&pages, .{ .blocked_url_patterns = &.{"*://*:*/refused"} });
    defer d.stop();
    try d.open("/start");
    var client: Client = try .come(&d);
    // While the lock is held nobody uses the server's session, so nobody lets a new page go on, nor the page that opens it: its `open()` waits too.
    const watcher = &d.http.mcp_server.watcher;
    watcher.acquire();
    const leaving = opened: {
        errdefer watcher.release();
        _ = try d.host.evaluate(d.arena.allocator(), d.tab, "setTimeout(() => { open('/speaks'); open('/refused') }); 0", .{}, give_up.hostCall(give_up.default_ms));
        const waiting: give_up.Deadline = .default();
        while (try d.pageCount() != 2) try waiting.check("the new page");
        const thread = try std.Thread.spawn(.{}, leave, .{&client});
        while (d.http.sessionCount() != 0) try waiting.check("the client's session to end");
        break :opened thread;
    };
    watcher.release();
    leaving.join();
    try d.asked("/speaks");
    // The rules hold on: nobody is needed for them.
    try testing.expect(try d.attached("/speaks"));
    try testing.expect(std.mem.indexOf(u8, try d.site.takeAsked(d.arena.allocator()), "/refused") == null);
}

fn leave(client: *Client) void {
    client.leave() catch |err| std.debug.print("the client did not leave: {t}\n", .{err});
}
