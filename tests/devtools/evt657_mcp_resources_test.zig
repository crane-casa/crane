//! What a client of Crane's MCP server reads and subscribes to beside the tools (GitHub #1494): the open pages, and of each its console, its
//! requests and its document. An agent whose host wakes it on `notifications/resources/updated` need not ask.
//!
//! Both transports, and both ways to subscribe: `resources/subscribe` up to 2025-11-25, `subscriptions/listen` of 2026-07-28.

const std = @import("std");
const testing = std.testing;
const devtools = @import("devtools");
const rig_mod = @import("evt657_mcp_rig.zig");
const Rig = rig_mod.Rig;

fn overBoth(modern: bool, scene: *const fn (rig: *Rig) anyerror!void) !void {
    for ([_]rig_mod.Transport{ .stdio, .http }) |transport| {
        var rig: Rig = .{ .transport = transport, .modern = modern };
        try rig.start();
        defer rig.stop();
        scene(&rig) catch |err| {
            std.debug.print("over {t}: {t}\n", .{ transport, err });
            return err;
        };
    }
}

fn args(rig: *Rig, comptime format: []const u8, values: anytype) ![]const u8 {
    return std.fmt.allocPrint(rig.arena.allocator(), format, values);
}

fn onPage(rig: *Rig, function: []const u8) !void {
    _ = try rig.run("evaluate_script", try args(rig, "{{\"pageId\":1,\"function\":{f}}}", .{std.json.fmt(function, .{})}));
}

fn read(rig: *Rig, uri: []const u8) ![]const u8 {
    const result = try rig.call("resources/read", try args(rig, "{{\"uri\":\"{s}\"}}", .{uri}));
    if (result.object.get("message")) |message| return message.string;
    const content = result.object.get("contents").?.array.items[0].object;
    try testing.expectEqualStrings(uri, content.get("uri").?.string);
    return content.get("text").?.string;
}

/// The addresses that resources/list names, one after the other.
fn listed(rig: *Rig) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    const result = try rig.call("resources/list", "{}");
    for ((result.object.get("resources") orelse return error.NoResources).array.items) |one| {
        try out.appendSlice(rig.arena.allocator(), one.object.get("uri").?.string);
        try out.append(rig.arena.allocator(), ' ');
    }
    return out.items;
}

/// The next word of the server's is that `uri` is another one than it was.
fn expectUpdated(rig: *Rig, uri: []const u8) !void {
    const said = try rig.told();
    try testing.expectEqualStrings("notifications/resources/updated", said.method);
    try testing.expectEqualStrings(uri, said.params.object.get("uri").?.string);
}

const console = "crane://pages/1/console";
const document = "crane://pages/1/document";

test "the pages, and each page's console, requests and document, are listed and read" {
    for ([_]bool{ false, true }) |modern| try overBoth(modern, struct {
        fn scene(rig: *Rig) !void {
            try testing.expectEqualStrings("crane://pages crane://pages/1/console crane://pages/1/network crane://pages/1/document ", try listed(rig));
            try testing.expectEqual(3, (try rig.call("resources/templates/list", "{}")).object.get("resourceTemplates").?.array.items.len);
            try onPage(rig, "() => { console.log('one'); console.error('two'); document.body.innerHTML = '<h1>Title</h1><p>A text.</p>'; }");
            try testing.expectEqualStrings("msgid=1 [log] one (1 args)\nmsgid=2 [error] two (1 args)", try read(rig, console));
            try testing.expectEqualStrings("msgid=2 [error] two (1 args)", try read(rig, console ++ "?after=1"));
            try testing.expectEqualStrings("", try read(rig, console ++ "?after=2"));
            try testing.expectEqualStrings("", try read(rig, "crane://pages/1/network"));
            try testing.expect(std.mem.startsWith(u8, try read(rig, document), "# Title\n\nA text."));
            try testing.expectEqualStrings("1: about:blank", try read(rig, "crane://pages"));
            _ = try rig.run("new_page", "{\"url\":\"about:blank\"}");
            try testing.expect(std.mem.endsWith(u8, try listed(rig), "crane://pages/2/console crane://pages/2/network crane://pages/2/document "));
            // One that there is not. The newest version has another number for it.
            for ([_][]const u8{ "crane://pages/3/console", "crane://pages/1/cookies", "https://a.test/" }) |uri| {
                const said = try rig.call("resources/read", try args(rig, "{{\"uri\":\"{s}\"}}", .{uri}));
                try testing.expectEqual(@as(i64, if (rig.modern) -32602 else -32002), said.object.get("code").?.integer);
                try testing.expectEqualStrings(uri, said.object.get("data").?.object.get("uri").?.string);
            }
        }
    }.scene);
}

test "a client that has subscribed hears that a resource is another one, once, and again when it has changed since" {
    try overBoth(false, struct {
        fn scene(rig: *Rig) !void {
            try rig.openStream();
            for ([_][]const u8{ console, document }) |uri| _ = try rig.call("resources/subscribe", try args(rig, "{{\"uri\":\"{s}\"}}", .{uri}));
            // The page says it by itself, and no call asks.
            try onPage(rig, "() => { setTimeout(() => { console.log('one'); console.log('two'); }, 200); }");
            try expectUpdated(rig, console);
            // At most once in a second of the server's clock, which stands still: the next word is of the other one.
            try onPage(rig, "() => { console.log('three'); document.body.textContent = 'another text'; }");
            try expectUpdated(rig, document);
            try testing.expectEqualStrings("another text\n", try read(rig, document));
            rig.clock.advance(1000);
            try expectUpdated(rig, console);
            // No more of it: what comes next is of the document again.
            _ = try rig.call("resources/unsubscribe", "{\"uri\":\"" ++ console ++ "\"}");
            rig.clock.advance(1000);
            try onPage(rig, "() => { console.log('four'); document.body.textContent = 'and another'; }");
            try expectUpdated(rig, document);
        }
    }.scene);
}

test "a document is another one when its Markdown is, and not for each change in it" {
    var h: @import("mcp1_harness.zig").Harness = .{};
    try h.start();
    defer h.stop();
    const session = h.mcp_server.session;
    const page = session.pages.items[0];
    const allocator = h.gpa.allocator();
    // A second session on the page, by hand: what it is told, in the order in which it is told.
    _ = try h.tool("evaluate_script", "{\"pageId\":1,\"function\":\"() => { document.body.innerHTML = '<p id=a>text</p>'; }\"}");
    const link = try h.server.openLocal();
    defer link.close();
    const attach = try std.fmt.allocPrint(allocator, "{{\"id\":1,\"method\":\"Target.attachToTarget\",\"params\":{{\"targetId\":\"{s}\",\"flatten\":true}}}}", .{page.target_id});
    defer allocator.free(attach);
    try link.send(attach);
    const attached = try next(link, "\"id\":1,");
    defer allocator.free(attached);
    const at = std.mem.indexOf(u8, attached, "\"sessionId\":\"").? + 13;
    const its = attached[at .. at + std.mem.indexOfScalar(u8, attached[at..], '"').?];
    const steps = [_]struct { do: []const u8, told: bool }{
        .{ .do = "a.className = 'x'", .told = false },
        .{ .do = "a.textContent = 'another text'", .told = true },
        .{ .do = "a.setAttribute('data-n', 1); a.textContent = 'x'; a.textContent = 'another text'", .told = false },
        .{ .do = "a.hidden = true", .told = true },
    };
    // Asked again, the watch says whether a look is on its way still: a second after a change, or nine times what the last one took (GitHub #2211).
    const watch = try std.fmt.allocPrint(allocator, "{{\"id\":2,\"method\":\"Crane._craneWatchDocument\",\"params\":{{\"content\":true}},\"sessionId\":\"{s}\"}}", .{its});
    defer allocator.free(watch);
    try link.send(watch);
    allocator.free(try next(link, "\"id\":2,"));
    for (steps) |step| {
        errdefer std.debug.print("{s}\n", .{step.do});
        const source = try std.fmt.allocPrint(allocator, "{{\"id\":3,\"method\":\"Runtime.evaluate\",\"params\":{{\"expression\":\"{s}\"}},\"sessionId\":\"{s}\"}}", .{ step.do, its });
        defer allocator.free(source);
        try link.send(source);
        allocator.free(try next(link, "\"id\":3,"));
        var told: usize = 0;
        const waiting: @import("give_up").Deadline = .default();
        while (waiting.on(step.do)) : (try testing.io.sleep(.fromMilliseconds(5), .awake)) {
            try link.send(watch);
            const looks = while (true) {
                const message = link.receive(null) orelse return error.Closed;
                defer allocator.free(message);
                if (std.mem.indexOf(u8, message, "Crane._craneDocumentChanged") != null) told += 1;
                if (std.mem.indexOf(u8, message, "\"id\":2,") != null) break std.mem.indexOf(u8, message, "\"looks\":true") != null;
            };
            if (!looks) break;
        } else return error.StillLooks;
        try testing.expectEqual(@intFromBool(step.told), told);
    }
}

/// The next message that has `part` in it. OWNED.
fn next(link: *@import("devtools").LocalLink, part: []const u8) ![]u8 {
    while (true) {
        const message = link.receive(null) orelse return error.Closed;
        if (std.mem.indexOf(u8, message, part) != null) return message;
        link.allocator.free(message);
    }
}

test "who has asked for the list hears of a page that comes or goes, and a page that has gone is told of no more" {
    try overBoth(false, struct {
        fn scene(rig: *Rig) !void {
            try rig.openStream();
            _ = try listed(rig);
            _ = try rig.run("new_page", "{\"url\":\"about:blank\"}");
            try testing.expectEqualStrings("notifications/resources/list_changed", (try rig.told()).method);
            _ = try rig.call("resources/subscribe", "{\"uri\":\"crane://pages/2/console\"}");
            rig.clock.advance(1000);
            _ = try rig.run("close_page", "{\"pageId\":2}");
            try testing.expectEqualStrings("notifications/resources/list_changed", (try rig.told()).method);
            const said = try rig.call("resources/subscribe", "{\"uri\":\"crane://pages/2/console\"}");
            try testing.expectEqual(-32002, said.object.get("code").?.integer);
        }
    }.scene);
}

test "subscriptions/listen says what it will tell, and everything that it tells has its id" {
    try overBoth(true, struct {
        fn scene(rig: *Rig) !void {
            const sent = try rig.listen("{\"toolsListChanged\":true,\"resourcesListChanged\":true,\"resourceSubscriptions\":[\"" ++ console ++ "\",\"crane://pages/7/console\"]}");
            const first = try rig.told();
            try testing.expectEqualStrings("notifications/subscriptions/acknowledged", first.method);
            // What there is of what it asked for: no list of tools that changes, and no page 7.
            const honored = first.params.object.get("notifications").?.object;
            try testing.expect(honored.get("toolsListChanged") == null and honored.get("resourcesListChanged").?.bool);
            try testing.expectEqual(1, honored.get("resourceSubscriptions").?.array.items.len);
            try onPage(rig, "() => { console.log('one'); }");
            const second = try rig.told();
            try testing.expectEqualStrings("notifications/resources/updated", second.method);
            try testing.expectEqualStrings(console, second.params.object.get("uri").?.string);
            _ = try rig.run("new_page", "{\"url\":\"about:blank\"}");
            const third = try rig.told();
            try testing.expectEqualStrings("notifications/resources/list_changed", third.method);
            for ([_]Rig.Told{ first, second, third }) |said| {
                try testing.expectEqual(sent.id, said.params.object.get("_meta").?.object.get("io.modelcontextprotocol/subscriptionId").?.integer);
            }
            if (rig.transport == .http) return;
            // Over stdio it is taken back by a message, and is not answered. Another one goes on.
            _ = try rig.listen("{\"resourceSubscriptions\":[\"" ++ console ++ "\"]}");
            _ = try rig.told();
            try rig.notify("notifications/cancelled", try args(rig, "{{\"requestId\":{d}}}", .{sent.id}));
            rig.clock.advance(1000);
            try onPage(rig, "() => { console.log('two'); }");
            const other = try rig.told();
            try testing.expect(other.params.object.get("_meta").?.object.get("io.modelcontextprotocol/subscriptionId").?.integer != sent.id);
            rig.closeInput();
            try testing.expectEqual(null, try rig.answer(sent));
        }
    }.scene);
}

test "a subscription has a limit, and --slim has no resources" {
    var rig: Rig = .{ .transport = .stdio };
    try rig.start();
    defer rig.stop();
    for (0..100) |i| _ = try rig.call("resources/subscribe", try args(&rig, "{{\"uri\":\"{s}?after={d}\"}}", .{ console, i }));
    const said = try rig.call("resources/subscribe", "{\"uri\":\"" ++ console ++ "?after=100\"}");
    try testing.expectEqualStrings("100 resources are the most that one client can subscribe to", said.object.get("message").?.string);

    var h: @import("mcp1_harness.zig").Harness = .{ .options = .{ .slim = true } };
    try h.start();
    defer h.stop();
    const none = try h.send("resources/list", "{}");
    try testing.expectEqualStrings("Method not found", none.object.get("error").?.object.get("message").?.string);
}
