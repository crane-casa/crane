//! What a client hears of the service workers that are registered (GitHub #2659): the protocol's `ServiceWorker.enable`, `disable` and
//! `workerRegistrationUpdated`. What Chrome 160 tells, and when: wpt-results/lanes/driver/evidence/swdomain-chrome160.txt. Firefox and Safari have no such
//! protocol.

const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const pages = [_]events.Page{
    .{ "/page", "<!doctype html><title>page</title>", "" },
    .{ "/worker.js", "onfetch = () => {}", "Content-Type: text/javascript\r\n" },
};

const Client = struct {
    tab: Tab,
    /// How much of the log `hears` has told.
    told: usize = 0,

    fn enable(self: *Client) !void {
        self.told = self.tab.fx.rec.log.items.len;
        _ = try self.tab.ok("ServiceWorker.enable", .{});
    }

    fn registers(self: *const Client, scope: []const u8) !void {
        try self.tab.expect("registered", try self.tab.format("navigator.serviceWorker.register('/worker.js', {{ scope: '{s}' }}).then(() => 'registered')", .{scope}));
    }

    fn unregisters(self: *const Client, scope: []const u8) !void {
        try self.tab.expect("true", try self.tab.format("navigator.serviceWorker.getRegistrations().then((all) => all.find((one) => one.scope.endsWith('{s}')).unregister())", .{scope}));
    }

    /// The events of the session since the last call, a word for each registration, its path behind `+`, or `-` where it is deleted, and `;` behind each event.
    fn hears(self: *Client, expected: []const u8) !void {
        const fx = self.tab.fx;
        const arena = fx.arena_state.allocator();
        var out: std.ArrayList(u8) = .empty;
        const waiting: give_up.Deadline = .default();
        while (waiting.on("what is registered")) {
            _ = try Tab.browser(fx).ok("Browser.getVersion", .{});
            out.clearRetainingCapacity();
            for (fx.rec.log.items[self.told..]) |message| {
                const method = cdp.stringAt(message.value, "method") orelse continue;
                if (!std.mem.startsWith(u8, method, "ServiceWorker.") or !std.mem.eql(u8, cdp.stringAt(message.value, "sessionId") orelse "", self.tab.session)) continue;
                try testing.expectEqualStrings("ServiceWorker.workerRegistrationUpdated", method);
                for (cdp.at(message.value, "params.registrations").?.array.items) |one| {
                    _ = try std.fmt.parseInt(u64, cdp.stringAt(one, "registrationId").?, 10);
                    const scope = cdp.stringAt(one, "scopeURL").?;
                    try testing.expect(std.mem.startsWith(u8, scope, fx.origin));
                    try out.print(arena, "{s}{s} ", .{ if (cdp.at(one, "isDeleted").?.bool) "-" else "+", scope[fx.origin.len..] });
                }
                try out.append(arena, ';');
            }
            if (std.mem.count(u8, out.items, ";") >= std.mem.count(u8, expected, ";")) break;
        }
        self.told = fx.rec.log.items.len;
        try testing.expectEqualStrings(expected, out.items);
    }
};

fn hearsWhatIsRegistered(fixture: events.Fixture) !void {
    var fx = fixture;
    try fx.start(.{}, &pages);
    defer fx.stop();
    var one: Client = .{ .tab = .first(&fx) };
    try one.tab.go("/page");
    // There is none: it is told so, behind the answer.
    try one.enable();
    try one.hears(";");
    try one.registers("/a/");
    try one.hears("+/a/ ;");
    // Enabled it is: no more is said. Nor of a registration that is there.
    _ = try one.tab.ok("ServiceWorker.enable", .{});
    try one.registers("/a/");
    try one.registers("/b/");
    try one.hears("+/b/ ;");

    // Another session hears of both, the latest first, and each hears what comes of it in the other's.
    var other: Client = .{ .tab = try one.tab.another() };
    try other.enable();
    try other.hears("+/b/ +/a/ ;");
    try one.unregisters("/a/");
    try one.hears("-/a/ ;");
    try other.hears("-/a/ ;");

    // The page is another one, and the session goes on.
    try one.tab.go("/page?2");
    _ = try other.tab.ok("ServiceWorker.disable", .{});
    _ = try other.tab.ok("ServiceWorker.disable", .{});
    _ = try one.tab.ok("Storage.clearDataForOrigin", .{ .origin = fx.origin, .storageTypes = "service_workers" });
    try one.hears("-/b/ ;");
    try other.hears("");
    try one.registers("/c/");
    try one.hears("+/c/ ;");
    try other.enable();
    try other.hears("+/c/ ;");
    try other.tab.detach();
    try one.unregisters("/c/");
    try one.hears("-/c/ ;");
}

test "a client hears which service workers are registered, and of each that comes and goes" {
    try hearsWhatIsRegistered(.{});
}

test "the same of pages that are processes" {
    try hearsWhatIsRegistered(.{ .own_processes = true });
}

test "the same in a Browser that has its storages to itself" {
    try hearsWhatIsRegistered(.{ .shares = false });
}

test "a client hears of the browser context of its page alone, and the browser's own session of none" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    var one: Client = .{ .tab = .first(&fx) };
    try one.tab.go("/page");
    const context = cdp.stringAt(try Tab.browser(&fx).ok("Target.createBrowserContext", .{}), "browserContextId").?;
    var apart: Client = .{ .tab = try one.tab.opened("/page", context) };
    try one.enable();
    try apart.enable();
    try apart.registers("/a/");
    try apart.hears(";+/a/ ;");
    try one.registers("/b/");
    try one.hears(";+/b/ ;");
    try Tab.browser(&fx).refused("ServiceWorker.enable", .{}, -32601, "'ServiceWorker.enable' wasn't found");
    // The context ends with the session that hears of it.
    _ = try Tab.browser(&fx).ok("Target.disposeBrowserContext", .{ .browserContextId = context });
    try one.unregisters("/b/");
    try one.hears("-/b/ ;");
}
