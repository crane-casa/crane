//! WebDriver BiDi's commands and events for a client of the DevTools protocol, in Crane's own domain (docs/devtools.md; GitHub #2040): the runner of the web
//! tests drives `crane` as it ships, and some of them have testdriver ask for BiDi.

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const pages = [_]events.Page{.{ "/page", "<!doctype html><title>its title</title>", "" }};

test "a client has BiDi's commands done in a page, and hears the events that it subscribed to" {
    for (events.forms) |in_processes| {
        var fx: events.Fixture = .{ .own_processes = in_processes };
        try fx.start(.{}, &pages);
        defer fx.stop();
        const page: Tab = .first(&fx);
        try page.go("/page");
        const none = try page.ok("Crane.bidiCommand", .{ .method = "no.such", .params = .{} });
        try testing.expectEqualStrings("unknown_command", cdp.stringAt(none, "error").?);
        const subscribed = try page.ok("Crane.bidiCommand", .{ .method = "session.subscribe", .params = .{ .events = &[_][]const u8{"log.entryAdded"} } });
        const subscription = cdp.stringAt(subscribed, "value.subscription").?;
        const from = fx.rec.log.items.len;
        _ = try page.ok("Runtime.evaluate", .{ .expression = "console.warn('first')" });
        // (An event goes out in a task of its own.)
        _ = try page.ok("Runtime.evaluate", .{ .expression = "new Promise(done => setTimeout(done))", .awaitPromise = true });
        // Whoever has not enabled the domain hears none of its events.
        _ = try page.ok("Crane.enable", .{});
        try testing.expectEqual(null, fx.rec.eventIndex("Crane.bidiEvent", page.session, from, &.{}));
        _ = try page.ok("Runtime.evaluate", .{ .expression = "console.warn('second')" });
        const heard = fx.rec.at(try page.hears("Crane.bidiEvent", from, &.{}));
        try testing.expectEqualStrings("log.entryAdded", cdp.stringAt(heard, "params.method").?);
        try testing.expectEqualStrings("second", cdp.stringAt(heard, "params.params.text").?);
        try testing.expectEqualStrings("warn", cdp.stringAt(heard, "params.params.level").?);
        _ = try page.ok("Crane.bidiCommand", .{ .method = "session.unsubscribe", .params = .{ .subscriptions = &[_][]const u8{subscription} } });
        const last = fx.rec.log.items.len;
        _ = try page.ok("Runtime.evaluate", .{ .expression = "console.warn('third')" });
        _ = try page.ok("Runtime.evaluate", .{ .expression = "0" });
        try testing.expectEqual(null, fx.rec.eventIndex("Crane.bidiEvent", page.session, last, &.{}));
        try page.refused("Crane.bidiCommand", .{}, -32000, "Invalid parameters");
    }
}

test "a permission that BiDi sets for an origin is that of its pages, and they hear of it" {
    for (events.forms) |in_processes| {
        var fx: events.Fixture = .{ .own_processes = in_processes };
        try fx.start(.{}, &pages);
        defer fx.stop();
        const page: Tab = .first(&fx);
        try page.go("/page");
        _ = try page.ok("Runtime.evaluate", .{ .expression = "heard = []; navigator.permissions.query({ name: 'geolocation' }).then(status => { kept = status; heard.push(status.state); status.onchange = () => heard.push(status.state); })", .awaitPromise = true });
        const origin = cdp.stringAt(try page.ok("Runtime.evaluate", .{ .expression = "location.href" }), "result.value").?;
        for ([_][]const u8{ "granted", "denied" }) |state| {
            const answer = try page.ok("Crane.bidiCommand", .{ .method = "permissions.setPermission", .params = .{ .descriptor = .{ .name = "geolocation" }, .state = state, .origin = origin } });
            try testing.expect(cdp.at(answer, "value") != null);
        }
        const heard = try page.ok("Runtime.evaluate", .{ .expression = "heard.join(' ')" });
        try testing.expectEqualStrings("prompt granted denied", cdp.stringAt(heard, "result.value").?);
        // One without an origin, and one for what is no permission.
        const for_none = try page.ok("Crane.bidiCommand", .{ .method = "permissions.setPermission", .params = .{ .descriptor = .{ .name = "geolocation" }, .state = "granted" } });
        const of_none = try page.ok("Crane.bidiCommand", .{ .method = "permissions.setPermission", .params = .{ .descriptor = .{ .name = "no such" }, .state = "granted", .origin = origin } });
        for ([_]std.json.Value{ for_none, of_none }) |refused| try testing.expectEqualStrings("invalid_argument", cdp.stringAt(refused, "error").?);
    }
}
