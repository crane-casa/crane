//! What the MCP server is to a browser while nobody uses it, and between two calls of who does (GitHub #1509). It is a DevTools client of its
//! own browser: it was attached to the browser's page from the start on, had the page's workers wait for it, and read what it was told only
//! while a tool ran. So the workers of a page that `crane <address>` opened never ran, those of an agent's page ran with its next call, and
//! what a page logs and loads piled up for as long as the browser was there.
//!
//! No test looks at a clock: a worker says that it runs with a request, the browser's list of targets says who is attached, and the server's
//! idle time is on a clock of the tests'.

const std = @import("std");
const testing = std.testing;
const events = @import("page_events.zig");
const daemon_mod = @import("cmds1_mcp_daemon.zig");
const Daemon = daemon_mod.Daemon;
const Client = daemon_mod.Client;

const pages = [_]events.Page{
    .{ "/plain", "<!doctype html><title>plain</title><p>plain", "" },
    .{ "/workers", "<!doctype html><title>workers</title><script>new Worker('/dedicated.js'); new SharedWorker('/shared.js'); navigator.serviceWorker.register('/service.js')</script>", "" },
    // Its worker, once the site has answered.
    .{ "/later", "<!doctype html><title>later</title><script>fetch('/go').then(() => new Worker('/dedicated.js'))</script>", "" },
    .{ "/talks", "<!doctype html><title>talks</title><script>fetch('/go').then(() => { for (let i = 0; i < 3500; i++) console.log('line ' + i); fetch('/said') })</script>", "" },
    // More than is kept, in entries.
    .{ "/much", "<!doctype html><title>much</title><script>fetch('/go').then(async () => { for (let i = 0; i < 10010; i++) console.log(i); const url = URL.createObjectURL(new Blob(['b'])); for (let i = 0; i < 1010; i++) await (await fetch(url)).text(); fetch('/said') })</script>", "" },
    // And in bytes.
    .{ "/large", "<!doctype html><title>large</title><script>fetch('/go').then(() => { const large = 'x'.repeat(1 << 20); for (let i = 0; i < 40; i++) console.warn(large + i); console.log('the last'); fetch('/said') })</script>", "" },
    // Its thread waits in a request until the site answers.
    .{ "/busy", "<!doctype html><title>busy</title><script>onload = () => setTimeout(() => { const r = new XMLHttpRequest(); r.open('GET', '/go', false); r.send(); document.title = 'free' })</script>", "" },
    .{ "/mocks", "<!doctype html><title>mocks</title><script>fetch('/go').then(() => fetch('/mocked')).then(r => r.text()).then(text => fetch('/' + text))</script>", "" },
    .{ "/answer", "mocked-ran", "" },
    .{ "/mocked-ran", "ran", "" },
    .{ "/speaks", "<!doctype html><title>speaks</title><script>opener.postMessage('it speaks', '*')</script>", "" },
    .{ "/refused", "<!doctype html><title>refused</title><script>opener.postMessage('it was let in', '*')</script>", "" },
    .{ "/dedicated.js", "fetch('/dedicated-ran')", "" },
    .{ "/shared.js", "fetch('/shared-ran')", "" },
    .{ "/service.js", "fetch('/service-ran')", "" },
    .{ "/go", "go", "" },
    .{ "/said", "said", "" },
    .{ "/dedicated-ran", "ran", "" },
    .{ "/shared-ran", "ran", "" },
    .{ "/service-ran", "ran", "" },
};

test "the workers of a page run while nobody is at the MCP port" {
    var d: Daemon = .{};
    try d.start(&pages, .{});
    defer d.stop();
    try d.open("/workers");
    for ([_][]const u8{ "/dedicated-ran", "/shared-ran", "/service-ran" }) |ran| try d.asked(ran);
}

test "a worker that a page starts between two calls runs, and waits for no other call" {
    var d: Daemon = .{};
    try d.start(&pages, .{});
    defer d.stop();
    var client: Client = try .come(&d);
    d.site.hold("/go");
    try client.expect("/later", "new_page", try d.format("{{\"url\":\"{s}/later\"}}", .{d.origin}));
    // The client says no more.
    d.site.letGo();
    try d.asked("/dedicated-ran");
    // The same of a page that the browser opens beside it.
    _ = try d.site.takeAsked(d.arena.allocator());
    try d.open("/workers");
    for ([_][]const u8{ "/dedicated-ran", "/shared-ran", "/service-ran" }) |ran| try d.asked(ran);
}

test "a request that a client has mocked is answered while the client is silent" {
    var d: Daemon = .{};
    try d.start(&pages, .{ .category_network_mocks = true });
    defer d.stop();
    var client: Client = try .come(&d);
    d.site.hold("/go");
    try client.expect("/mocks", "new_page", try d.format("{{\"url\":\"{s}/mocks\"}}", .{d.origin}));
    try client.expect("Network mock configured.", "mock_network", try d.format("{{\"pageId\":2,\"route\":\"*://*:*/mocked\",\"upstream\":\"{s}/answer\"}}", .{d.origin}));
    d.site.letGo();
    try d.asked("/mocked-ran");
}

test "the MCP server is attached to the pages while a client is there, and to none before and after" {
    var d: Daemon = .{};
    try d.start(&pages, .{});
    defer d.stop();
    try d.open("/plain");
    try testing.expect(!try d.attached("/plain"));

    // Two clients, of which one leaves, and then the other.
    var one: Client = try .come(&d);
    try testing.expect(try d.attached("/plain"));
    var other: Client = try .come(&d);
    try one.leave();
    try testing.expect(try d.attached("/plain"));
    try other.expect("/plain", "list_pages", "{}");
    try other.leave();
    try testing.expect(!try d.attached("/plain"));

    // One that says nothing for as long as a session lasts, in either version of the protocol.
    var silent: Client = try .come(&d);
    try testing.expect(try d.attached("/plain"));
    d.clock.advance(29 * std.time.ms_per_min);
    try silent.expect("/plain", "list_pages", "{}");
    d.clock.advance(31 * std.time.ms_per_min);
    try d.untilLeft("/plain");
    var modern: Client = .{ .daemon = &d, .modern = true };
    try modern.expect("/plain", "list_pages", "{}");
    try testing.expect(try d.attached("/plain"));
    d.clock.advance(31 * std.time.ms_per_min);
    try d.untilLeft("/plain");
}

test "a page keeps its number while no client is there, and is the next one's as it was the first one's" {
    var d: Daemon = .{};
    try d.start(&pages, .{});
    defer d.stop();
    try d.open("/plain");
    var first: Client = try .come(&d);
    // The second page, and then the first one goes on.
    try first.expect("2: ", "new_page", try d.format("{{\"url\":\"{s}/later\"}}", .{d.origin}));
    try first.expect("ran", "evaluate_script", "{\"pageId\":2,\"function\":\"() => { console.log('of the first'); return 'ran' }\"}");
    try first.expect("of the first", "list_console_messages", "{\"pageId\":2}");
    try first.leave();
    try d.open("/workers");

    var second: Client = try .come(&d);
    const listed = try second.run("list_pages", "{}");
    try testing.expect(std.mem.indexOf(u8, listed, try d.format("1: workers ({s}/workers)", .{d.origin})) != null);
    try testing.expect(std.mem.indexOf(u8, listed, try d.format("2: later ({s}/later)", .{d.origin})) != null);
    try second.expect("later", "evaluate_script", "{\"pageId\":2,\"function\":\"() => document.title\"}");
    try second.expect("Successfully reloaded the page.", "navigate_page", "{\"pageId\":2,\"type\":\"reload\"}");
    try second.expect(try d.format("GET {s}/later [200]", .{d.origin}), "list_network_requests", "{\"pageId\":2}");
}

test "a page that was let go of is the next client's whole, though the thread that reads for the clients had its turn between them" {
    var d: Daemon = .{};
    try d.start(&pages, .{});
    defer d.stop();
    try d.open("/plain");
    try letGo(&d);
    {
        // A page had said something while the client was there, the thread was to read it, and waited for the lock while the client was let go (GitHub #1809).
        const server = d.http.mcp_server;
        server.watcher.acquire();
        defer server.watcher.release();
        try server.session.catchUp();
    }
    var second: Client = try .come(&d);
    try second.expect("Successfully reloaded the page.", "navigate_page", "{\"pageId\":1,\"type\":\"reload\"}");
    try second.expect(try d.format("GET {s}/plain [200]", .{d.origin}), "list_network_requests", "{\"pageId\":1}");
    try second.expect("ran", "evaluate_script", "{\"pageId\":1,\"function\":\"() => { console.log('of the second'); return 'ran' }\"}");
    try second.expect("of the second", "list_console_messages", "{\"pageId\":1}");
}

test "a page that was let go of is not asked to tell of its document before it has a session again" {
    var d: Daemon = .{};
    try d.start(&pages, .{});
    defer d.stop();
    try d.open("/plain");
    try letGo(&d);
    const server = d.http.mcp_server;
    server.watcher.acquire();
    defer server.watcher.release();
    // One who heard of it has not taken that back yet. What is asked of nobody now counts as asked, and the next one would hear of nothing.
    const page = server.session.pages.items[0];
    try server.session.readContent(page, 1);
    try testing.expectEqual(0, page.watching_content);
}

/// A client comes and goes, and the server lets go of the browser's page.
fn letGo(d: *Daemon) !void {
    var first: Client = try .come(d);
    try first.leave();
    try d.untilLeft("/plain");
}

test "what a page says is read while its client is silent" {
    var d: Daemon = .{};
    try d.start(&pages, .{});
    defer d.stop();
    var client: Client = try .come(&d);
    d.site.hold("/go");
    try client.expect("/talks", "new_page", try d.format("{{\"url\":\"{s}/talks\"}}", .{d.origin}));
    d.site.letGo();
    try d.asked("/said");
    try d.untilRead();
    try client.expect("Showing 1-1 of 3500 (Page 1 of 3500).", "list_console_messages", "{\"pageId\":2,\"pageSize\":1}");
}

test "what is kept of a page has an end, in entries and in bytes: the oldest goes, and the list says so once" {
    var d: Daemon = .{};
    try d.start(&pages, .{});
    defer d.stop();
    var client: Client = try .come(&d);
    for ([_][]const u8{ "/much", "/large" }) |path| {
        d.site.hold("/go");
        try client.expect(path, "new_page", try d.format("{{\"url\":\"{s}{s}\"}}", .{ d.origin, path }));
        d.site.letGo();
        try d.asked("/said");
        _ = try d.site.takeAsked(d.arena.allocator());
    }
    try d.untilRead();

    const messages = try client.run("list_console_messages", "{\"pageId\":2,\"pageSize\":1}");
    try testing.expectEqual(@as(usize, 1), std.mem.count(u8, messages, "10 older messages are no longer kept"));
    try testing.expect(std.mem.indexOf(u8, messages, "msgid=11 [log] 10 ") != null);
    const requests = try client.run("list_network_requests", "{\"pageId\":2,\"pageSize\":1}");
    try testing.expectEqual(@as(usize, 1), std.mem.count(u8, requests, "older requests are no longer kept"));
    // Not on a page of the list behind its first.
    try testing.expect(std.mem.indexOf(u8, try client.run("list_network_requests", "{\"pageId\":2,\"pageSize\":1,\"pageIdx\":1}"), "older requests") == null);

    const large = try client.run("list_console_messages", "{\"pageId\":3,\"types\":[\"log\"]}");
    try testing.expect(std.mem.indexOf(u8, large, "older messages are no longer kept") != null);
    try testing.expect(std.mem.indexOf(u8, large, "msgid=41 [log] the last") != null);
}

test "a client that comes while a page is busy is answered at once" {
    var d: Daemon = .{};
    try d.start(&pages, .{});
    defer d.stop();
    d.site.hold("/go");
    try d.open("/busy");
    // The page's thread waits for the site.
    try testing.expect(d.site.awaitHeld());
    var client: Client = try .come(&d);
    try client.expect("/busy", "list_pages", "{}");
    try testing.expect(d.site.awaitHeld());
    // What needs the page waits for it.
    d.site.letGo();
    try client.expect("free", "evaluate_script", "{\"pageId\":1,\"function\":\"() => document.title\"}");
}

test "the URL rules hold for a page, for its workers and for what it opens, from their first request on, and while nobody is at the port" {
    var d: Daemon = .{};
    try d.start(&pages, .{ .blocked_url_patterns = &.{ "*://*:*/shared-ran", "*://*:*/refused" } });
    defer d.stop();
    try d.open("/workers");
    for ([_][]const u8{ "/dedicated-ran", "/service-ran" }) |ran| try d.asked(ran);
    try testing.expect(try d.attached("/workers"));
    // The shared worker ran as well, and what it asked for was refused.
    try d.asked("/shared.js");

    // What a page opens while a tool works on it waits for its rules, and not for the tool.
    var client: Client = try .come(&d);
    try client.expect("it speaks", "evaluate_script", "{\"pageId\":1,\"function\":\"() => new Promise(done => { onmessage = e => done(e.data); open('/refused'); open('/speaks') })\"}");
    try client.leave();
    try testing.expect(try d.attached("/workers"));
    const all = try d.site.takeAsked(d.arena.allocator());
    for ([_][]const u8{ "/shared-ran", "/refused" }) |refused| try testing.expect(std.mem.indexOf(u8, all, refused) == null);
}
