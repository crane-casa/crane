//! What an MCP client has of its pages' downloads (GitHub #707): the files, in a folder of
//! the browser's that a page cannot fill without end, the line in a tool's answer, and
//! list_downloads.

const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const give_up = @import("give_up");
const events = @import("page_events.zig");
const Harness = @import("mcp1_harness.zig").Harness;
const Str = platform.Str;

const attachment = "Content-Type: application/pdf\r\nContent-Disposition: attachment; filename=\"report.pdf\"\r\n";
const pages = [_]events.Page{
    .{ "/page", "<!doctype html><title>page</title><a id=a href=/report>report</a>", "" },
    .{ "/report", "report", attachment },
};

/// A server over a site, its first page at `/page`.
const Client = struct {
    h: Harness = .{},
    site: *events.Site = undefined,

    fn start(self: *Client) !void {
        try self.h.start();
        self.site = try events.Site.start(testing.allocator, &pages);
        _ = try self.says("navigate_page", try self.format("{{\"pageId\":1,\"url\":\"http://127.0.0.1:{d}/page\"}}", .{self.site.listener.port()}));
    }

    fn stop(self: *Client) void {
        self.site.stop();
        self.h.stop();
    }

    fn format(self: *Client, comptime text: []const u8, args: anytype) ![]const u8 {
        return std.fmt.allocPrint(self.h.arena.allocator(), text, args);
    }

    fn says(self: *Client, tool: []const u8, arguments: []const u8) ![]const u8 {
        const answer = try self.h.tool(tool, arguments);
        errdefer std.debug.print("{s}: {s}\n", .{ tool, answer.text });
        try testing.expect(!answer.is_error);
        return answer.text;
    }

    /// The page clicks its link, between two tools.
    fn click(self: *Client) !void {
        try self.h.evaluateBetweenCalls("a.click()");
    }

    /// The records of list_downloads, once `count` have ended.
    fn listed(self: *Client, count: usize) ![]const std.json.Value {
        const waiting: give_up.Deadline = .default();
        while (waiting.on("the downloads to end")) {
            const answer = try self.h.send("tools/call", "{\"name\":\"list_downloads\",\"arguments\":{}}");
            const list = answer.object.get("result").?.object.get("structuredContent").?.object.get("downloads").?.array.items;
            try self.expectSame(answer.object.get("result").?.object.get("content").?.array.items[0].object.get("text").?.string, list);
            var ended: usize = 0;
            for (list) |one| if (!std.mem.eql(u8, one.object.get("state").?.string, "inProgress")) {
                ended += 1;
            };
            if (ended >= count) return list;
            try self.h.settle(10);
        }
        return error.NeverEnded;
    }

    /// The two parts of the answer say the same, record by record (GitHub #1800).
    fn expectSame(self: *Client, text: []const u8, list: []const std.json.Value) !void {
        var expected: std.ArrayList(u8) = .empty;
        const a = self.h.arena.allocator();
        for (list, 0..) |one, i| {
            if (i != 0) try expected.append(a, '\n');
            const received = one.object.get("receivedBytes").?.integer;
            const state = member(one, "state");
            if (std.mem.eql(u8, state, "completed")) {
                try expected.print(a, "{s}: {s} ({d} bytes), from {s}", .{ member(one, "name"), member(one, "path"), received, member(one, "url") });
            } else if (std.mem.eql(u8, state, "canceled")) {
                try expected.print(a, "{s}: {s}, from {s}", .{ member(one, "name"), member(one, "reason"), member(one, "url") });
            } else {
                try expected.print(a, "{s}: {d}", .{ member(one, "name"), received });
                if (one.object.get("totalBytes")) |total| try expected.print(a, " of {d}", .{total.integer});
                try expected.print(a, " bytes so far, from {s}", .{member(one, "url")});
            }
        }
        try testing.expectEqualStrings(if (list.len == 0) "No page has downloaded anything." else expected.items, text);
    }
};

fn member(value: std.json.Value, name: []const u8) []const u8 {
    return (value.object.get(name) orelse return "").string;
}

fn expectFile(expected: []const u8, path: []const u8) !void {
    const there = try platform.readFile(testing.allocator, Str.from(path), 1000);
    defer testing.allocator.free(there);
    try testing.expectEqualStrings(expected, there);
}

fn mode(path: []const u8) !u32 {
    const stat = try std.Io.Dir.cwd().statFile(testing.io, path, .{});
    return @intCast(stat.permissions.toMode() & 0o777);
}

test "what a page downloads is in a folder of the browser's, and a tool's answer says where" {
    var client: Client = .{};
    try client.start();
    defer client.stop();
    try testing.expectEqualStrings("No page has downloaded anything.", try client.says("list_downloads", "{}"));
    try client.click();
    // The next answer has it, begun or there, and says each once.
    const waiting: give_up.Deadline = .default();
    while (waiting.on("the line of a download")) {
        const answer = try client.says("list_pages", "{}");
        if (std.mem.indexOf(u8, answer, "Downloaded report.pdf to ") != null) break;
        try client.h.settle(10);
    }
    try testing.expectEqual(null, std.mem.indexOf(u8, try client.says("list_pages", "{}"), "ownload"));
    const report = (try client.listed(1))[0];
    const path = member(report, "path");
    const folder = std.fs.path.dirname(path).?;
    defer platform.deleteTree(Str.from(folder)) catch {};
    try testing.expectEqualStrings("completed", member(report, "state"));
    try testing.expectEqual(6, report.object.get("receivedBytes").?.integer);
    try testing.expect(std.mem.startsWith(u8, std.fs.path.basename(folder), "crane-downloads-"));
    try testing.expectEqualStrings("report.pdf", std.fs.path.basename(path));
    try expectFile("report", path);
    try testing.expectEqual(0o700, try mode(folder));
    try testing.expectEqual(0o600, try mode(path));
    try testing.expectEqualStrings(try client.format("report.pdf: {s} (6 bytes), from {s}", .{ path, member(report, "url") }), try client.says("list_downloads", "{}"));
    // Another of that name does not take its place.
    try client.click();
    const second = (try client.listed(2))[1];
    try testing.expectEqualStrings("report (1).pdf", std.fs.path.basename(member(second, "path")));
    try testing.expectEqualStrings(folder, std.fs.path.dirname(member(second, "path")).?);
    // A page of another context has another folder.
    _ = try client.says("new_page", try client.format("{{\"url\":\"http://127.0.0.1:{d}/page\",\"isolatedContext\":\"other\"}}", .{client.site.listener.port()}));
    _ = try client.says("evaluate_script", "{\"pageId\":2,\"function\":\"() => { a.click() }\"}");
    const other = (try client.listed(3))[2];
    const its = std.fs.path.dirname(member(other, "path")).?;
    defer platform.deleteTree(Str.from(its)) catch {};
    try testing.expectEqualStrings("report.pdf", std.fs.path.basename(member(other, "path")));
    try testing.expect(!std.mem.eql(u8, folder, its));
}

/// A folder that the command line names, a relative path, which no other run of a test has.
const Named = struct {
    buffer: [40]u8 = undefined,

    fn path(self: *Named) []const u8 {
        var nonce: [8]u8 = undefined;
        platform.fillRandom(&nonce);
        return std.fmt.bufPrint(&self.buffer, "tmp/cmds1-mcp-{x}", .{&nonce}) catch unreachable;
    }
};

test "a page fills no more than the folder has room for, and the client hears why" {
    var named: Named = .{};
    const folder = named.path();
    defer platform.deleteTree(Str.from(folder)) catch {};
    try platform.makeDirectoryPath(Str.from(folder));
    var buffer: [64]u8 = undefined;
    const mine = try std.fmt.bufPrint(&buffer, "{s}/report.pdf", .{folder});
    try platform.writeFileAtomic(Str.from(mine), .from("mine"));
    var client: Client = .{ .h = .{ .options = .{ .downloads = .{ .path = folder, .max_files = 2, .max_bytes = 13 } } } };
    try client.start();
    defer client.stop();
    try client.click();
    const one = (try client.listed(1))[0];
    try testing.expectEqualStrings("report (1).pdf", std.fs.path.basename(member(one, "path")));
    try testing.expect(std.fs.path.isAbsolute(member(one, "path")));
    try expectFile("mine", mine);
    try client.click();
    _ = try client.listed(2);
    try client.click();
    const refused = (try client.listed(3))[2];
    try testing.expectEqualStrings("canceled", member(refused, "state"));
    try testing.expectEqualStrings("files", member(refused, "limit"));
    try client.click();
    const waiting: give_up.Deadline = .default();
    while (waiting.on("the line of a refusal")) {
        const answer = try client.says("list_pages", "{}");
        if (std.mem.indexOf(u8, answer, "The download of report.pdf was not saved: the folder has 2 downloads, as many as it may have (--max-downloads).") != null) break;
        try client.h.settle(10);
    }
    try testing.expectEqual(3, try countIn(folder));
}

fn countIn(folder: []const u8) !usize {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    return (try platform.listDirectory(arena_state.allocator(), Str.from(folder))).len;
}

test "a page writes no more bytes than the folder has room for" {
    var named: Named = .{};
    const folder = named.path();
    defer platform.deleteTree(Str.from(folder)) catch {};
    var client: Client = .{ .h = .{ .options = .{ .downloads = .{ .path = folder, .max_bytes = 11 } } } };
    try client.start();
    defer client.stop();
    try client.click();
    try testing.expectEqualStrings("completed", member((try client.listed(1))[0], "state"));
    try client.click();
    const refused = (try client.listed(2))[1];
    try testing.expectEqualStrings("bytes", member(refused, "limit"));
    try testing.expect(std.mem.endsWith(u8, try client.says("list_downloads", "{}"), try client.format("not saved: the folder may have 11 bytes, and has no room for it (--max-download-bytes), from {s}", .{member(refused, "url")})));
    // Nothing is left of it.
    try testing.expectEqual(1, try countIn(folder));
}
