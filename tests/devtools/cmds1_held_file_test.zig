//! A client that holds requests is asked for those of a page of files too (GitHub #1557): the page's own, and those of its style sheet, script,
//! picture and frame, which it may let go, change, answer and fail, at the request and at the response, as it may those of the network. Chrome
//! 160.0.8195.19 (wpt-results/lanes/cmds1/t59-files/evidence/files.txt). Firefox and Safari have no DevTools protocol to ask.

const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;
const Str = platform.Str;

const files = [_]struct { []const u8, []const u8 }{
    .{ "page.html", "<!doctype html><title>the file</title><link rel=stylesheet href=s.css><script src=page.js></script><img src=i.svg><iframe src=frame.html></iframe><script src=none.js onerror=\"none = 'none'\"></script>" },
    .{ "page.js", "who = 'the file'" },
    .{ "other.js", "who = 'the other file'" },
    .{ "s.css", "html { color: rgb(1, 2, 3) }" },
    .{ "i.svg", "<svg xmlns='http://www.w3.org/2000/svg' width='5' height='5'/>" },
    .{ "frame.html", "<title>frame</title>" },
};

const Held = struct {
    fx: *events.Fixture,
    page: Tab,
    folder: []const u8,
    loads: i64,
    from: usize,

    /// A page of files on its way, its requests held at `stage`.
    fn open(fx: *events.Fixture, stage: []const u8) !Held {
        const arena = fx.arena_state.allocator();
        var nonce: [8]u8 = undefined;
        platform.fillRandom(&nonce);
        try platform.makeDirectoryPath(Str.from("tmp"));
        const folder = try std.fmt.allocPrint(arena, "{s}/cmds1-files-{x}", .{ try platform.realPath(arena, Str.from("tmp")), &nonce });
        try platform.makeDirectoryPath(Str.from(folder));
        errdefer platform.deleteTree(Str.from(folder)) catch {};
        for (files) |file| try std.Io.Dir.cwd().writeFile(testing.io, .{ .sub_path = try std.fmt.allocPrint(arena, "{s}/{s}", .{ folder, file[0] }), .data = file[1] });
        const page: Tab = .first(fx);
        _ = try page.ok("Page.enable", .{});
        _ = try page.ok("Fetch.enable", .{ .patterns = &[_]struct { urlPattern: []const u8, requestStage: []const u8 }{.{ .urlPattern = "*", .requestStage = stage }} });
        const from = fx.rec.log.items.len;
        return .{ .fx = fx, .page = page, .folder = folder, .from = from, .loads = try page.tell("Page.navigate", .{ .url = try page.format("file://{s}/page.html", .{folder}) }) };
    }

    fn close(self: *const Held) void {
        platform.deleteTree(Str.from(self.folder)) catch {};
    }

    /// The hold of the file `name`.
    fn of(self: *const Held, name: []const u8) !std.json.Value {
        const url = try self.page.format("file://{s}/{s}", .{ self.folder, name });
        return cdp.at(self.fx.rec.at(try self.page.hears("Fetch.requestPaused", self.from, &.{.{ .path = "params.request.url", .equals = url }})), "params").?;
    }

    /// Decide on each of `names`, in turn, that it goes on.
    fn pass(self: *const Held, names: []const []const u8) !void {
        for (names) |name| {
            errdefer std.debug.print("{s}\n", .{name});
            _ = try self.page.ok("Fetch.continueRequest", .{ .requestId = cdp.stringAt(try self.of(name), "requestId").? });
        }
    }

    fn loaded(self: *const Held) !void {
        _ = try self.page.hears("Page.loadEventFired", self.from, &.{});
    }
};

const Header = struct { name: []const u8, value: []const u8 };

test "a client is asked for each file of a page of files, which it lets go" {
    for (events.forms) |own_processes| {
        var fx: events.Fixture = .{ .own_processes = own_processes };
        try fx.start(.{}, &.{});
        defer fx.stop();
        const held: Held = try .open(&fx, "Request");
        defer held.close();
        for ([_]struct { []const u8, []const u8 }{ .{ "page.html", "Document" }, .{ "s.css", "Stylesheet" }, .{ "page.js", "Script" }, .{ "none.js", "Script" }, .{ "i.svg", "Image" }, .{ "frame.html", "Document" } }) |one| {
            errdefer std.debug.print("{s}\n", .{one[0]});
            const paused = try held.of(one[0]);
            try testing.expectEqualStrings(one[1], cdp.stringAt(paused, "resourceType").?);
            try testing.expect(cdp.stringAt(paused, "networkId") != null);
            _ = try held.page.ok("Fetch.continueRequest", .{ .requestId = cdp.stringAt(paused, "requestId").? });
        }
        try held.loaded();
        try held.page.expect("the file, the file, none, rgb(1, 2, 3)", "[document.title, who, none, getComputedStyle(document.documentElement).color].join(', ')");
    }
}

test "a client answers for a page of files, names another file, and fails one" {
    for (events.forms) |own_processes| {
        var fx: events.Fixture = .{ .own_processes = own_processes };
        try fx.start(.{}, &.{});
        defer fx.stop();
        const held: Held = try .open(&fx, "Request");
        defer held.close();
        // <title>the client</title><script src=page.js></script><script src=other.js onerror="none = 'failed'"></script>
        _ = try held.page.ok("Fetch.fulfillRequest", .{ .requestId = cdp.stringAt(try held.of("page.html"), "requestId").?, .responseCode = 200, .responseHeaders = &[_]Header{.{ .name = "content-type", .value = "text/html" }}, .body = "PHRpdGxlPnRoZSBjbGllbnQ8L3RpdGxlPjxzY3JpcHQgc3JjPXBhZ2UuanM+PC9zY3JpcHQ+PHNjcmlwdCBzcmM9b3RoZXIuanMgb25lcnJvcj0ibm9uZSA9ICdmYWlsZWQnIj48L3NjcmlwdD4=" });
        _ = try held.page.ok("Fetch.continueRequest", .{ .requestId = cdp.stringAt(try held.of("page.js"), "requestId").?, .url = try held.page.format("file://{s}/other.js", .{held.folder}) });
        _ = try held.page.ok("Fetch.failRequest", .{ .requestId = cdp.stringAt(try held.of("other.js"), "requestId").?, .errorReason = "BlockedByClient" });
        try held.loaded();
        try held.page.expect("the client, the other file, failed", "[document.title, who, none].join(', ')");
    }
}

test "a page of files that its client fails does not load, and the client hears why" {
    for (events.forms) |own_processes| {
        var fx: events.Fixture = .{ .own_processes = own_processes };
        try fx.start(.{}, &.{});
        defer fx.stop();
        const held: Held = try .open(&fx, "Request");
        defer held.close();
        _ = try held.page.ok("Fetch.failRequest", .{ .requestId = cdp.stringAt(try held.of("page.html"), "requestId").?, .errorReason = "AccessDenied" });
        const answer = fx.rec.at(try held.page.answerAt(held.loads));
        try testing.expectEqualStrings("net::ERR_ACCESS_DENIED", cdp.stringAt(answer, "result.errorText").?);
    }
}

test "a client has a file's response, its text, and may put its own in its place; a file that is not there has a reason" {
    for (events.forms) |own_processes| {
        var fx: events.Fixture = .{ .own_processes = own_processes };
        try fx.start(.{}, &.{});
        defer fx.stop();
        const held: Held = try .open(&fx, "Response");
        defer held.close();
        const page = try held.of("page.html");
        try testing.expectEqual(200, cdp.at(page, "responseStatusCode").?.integer);
        try testing.expectEqualStrings("text/html", cdp.stringAt(cdp.at(page, "responseHeaders").?.array.items[0], "value").?);
        try held.pass(&.{ "page.html", "s.css" });
        const script = cdp.stringAt(try held.of("page.js"), "requestId").?;
        // who = 'the file'
        const body = try held.page.ok("Fetch.getResponseBody", .{ .requestId = script });
        try testing.expectEqualStrings("d2hvID0gJ3RoZSBmaWxlJw==", cdp.stringAt(body, "body").?);
        // who = 'the client'
        _ = try held.page.ok("Fetch.fulfillRequest", .{ .requestId = script, .responseCode = 200, .responseHeaders = &[_]Header{.{ .name = "content-type", .value = "text/javascript" }}, .body = "d2hvID0gJ3RoZSBjbGllbnQn" });
        const none = try held.of("none.js");
        try testing.expectEqualStrings("Failed", cdp.stringAt(none, "responseErrorReason").?);
        try held.pass(&.{ "none.js", "i.svg", "frame.html" });
        try held.loaded();
        try held.page.expect("the file, the client, none", "[document.title, who, none].join(', ')");
    }
}
