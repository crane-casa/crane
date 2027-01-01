//! What an agent learns of a page from a trace that it records (GitHub #415): how the load went, what the page's thread was busy with, and which
//! functions, tasks, layouts and requests were it.

const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const events = @import("page_events.zig");
const Harness = @import("mcp1_harness.zig").Harness;

const pages = [_]events.Page{
    .{
        "/page",
        "<!doctype html><title>page</title><body><script src=/s.js></script><img src=/none>",
        "",
    },
    .{
        "/s.js",
        \\function hot(times) { let n = 0; for (let i = 0; i < times * 1e6; i++) n += i % 7; return n }
        \\function lays() { for (let i = 0; i < 5; i++) { const p = document.createElement('p'); p.textContent = i; document.body.append(p); p.offsetTop } }
        \\addEventListener('load', () => setTimeout(function late() { hot(120); lays() }));
        ,
        "Content-Type: text/javascript\r\n",
    },
    .{ "/other", "<!doctype html><title>other</title>", "" },
};

const Client = struct {
    h: Harness = .{},
    site: *events.Site = undefined,

    fn start(self: *Client) !void {
        try self.h.start();
        self.site = try events.Site.start(testing.allocator, &pages);
        {
            const session = self.h.hold();
            defer self.h.letGo();
            session.trace_rest_ms = 300;
        }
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

    fn insight(self: *Client, set: []const u8, name: []const u8) ![]const u8 {
        return self.says("performance_analyze_insight", try self.format("{{\"pageId\":1,\"insightSetId\":\"{s}\",\"insightName\":\"{s}\"}}", .{ set, name }));
    }
};

fn expectIn(text: []const u8, words: []const []const u8) !void {
    for (words) |word| if (std.mem.indexOf(u8, text, word) == null) {
        std.debug.print("no \"{s}\" in\n{s}\n", .{ word, text });
        return error.NotThere;
    };
}

test "an agent has a page loaded with a trace, and is told what it was busy with" {
    var client: Client = .{};
    try client.start();
    defer client.stop();
    var number: [8]u8 = undefined;
    platform.fillRandom(&number);
    const path = try client.format("{s}/cmds1-{x}.trace.json", .{ std.mem.trimEnd(u8, try platform.tempDirectory(client.h.arena.allocator()), "/"), &number });
    defer std.Io.Dir.cwd().deleteFile(testing.io, path) catch {};
    const text = try client.says("performance_start_trace", try client.format("{{\"pageId\":1,\"filePath\":\"{s}\"}}", .{path}));
    const file = try std.Io.Dir.cwd().readFileAlloc(testing.io, path, client.h.arena.allocator(), .unlimited);
    try testing.expect(try std.json.validate(client.h.arena.allocator(), file));
    try expectIn(text, &.{ "The raw trace data was saved to ", ".trace.json.", "The performance trace has been stopped.", "## insight set id: NAVIGATION_1", "/page", "TTFB: ", "DOMContentLoaded: ", "Load: ", "insight name: DocumentLatency", "insight name: MainThread", "insight name: LongTasks", "insight name: Functions", "insight name: Requests" });
    // The page has been loaded again, and stands.
    try expectIn(try client.says("evaluate_script", "{\"pageId\":1,\"function\":\"() => document.title\"}"), &.{"page"});

    try expectIn(try client.insight("NAVIGATION_1", "Functions"), &.{ "hot() http://127.0.0.1:", "/s.js:1: " });
    try expectIn(try client.insight("NAVIGATION_1", "LongTasks"), &.{ "- at ", "  - function hot() " });
    try expectIn(try client.insight("NAVIGATION_1", "MainThread"), &.{"- scripts: "});
    try expectIn(try client.insight("NAVIGATION_1", "DocumentLatency"), &.{ "- redirects on the way: 0", "- first byte: " });
    try expectIn(try client.insight("NAVIGATION_1", "Requests"), &.{ "/s.js: ", "/none: ", "status 404", "1 of them failed" });
    if (comptime platform.capabilities.layout != .unsupported) try expectIn(try client.insight("NAVIGATION_1", "ForcedReflow"), &.{"FunctionCall late: "});
    try expectIn(try client.insight("NAVIGATION_7", "Functions"), &.{"No Performance Insights for the given insight set id."});
    try expectIn(try client.insight("NAVIGATION_1", "LCPBreakdown"), &.{"No Insight with the name LCPBreakdown found."});
}

test "an agent begins a trace and ends it, one at a time" {
    var client: Client = .{};
    try client.start();
    defer client.stop();
    try expectIn(try client.insight("NAVIGATION_1", "Functions"), &.{"No recorded traces found."});
    try expectIn(try client.says("performance_stop_trace", "{\"pageId\":1}"), &.{"Error: no active performance trace recording to stop."});
    const begin = "{\"pageId\":1,\"reload\":false,\"autoStop\":false}";
    try expectIn(try client.says("performance_start_trace", begin), &.{"The performance trace is being recorded. Use performance_stop_trace to stop it."});
    try expectIn(try client.says("performance_start_trace", begin), &.{"Error: a performance trace is already running."});
    _ = try client.says("new_page", try client.format("{{\"url\":\"http://127.0.0.1:{d}/other\"}}", .{client.site.listener.port()}));
    try expectIn(try client.says("performance_stop_trace", "{\"pageId\":2}"), &.{"Error: the active performance trace is running on page 1, not on page 2. Pass pageId: 1 to performance_stop_trace to stop it."});
    _ = try client.says("evaluate_script", "{\"pageId\":1,\"function\":\"() => { function busy() { let n = 0; for (let i = 0; i < 6e7; i++) n += i % 7; return n } return busy() > 0 }\"}");
    const text = try client.says("performance_stop_trace", "{\"pageId\":1}");
    try expectIn(text, &.{ "## insight set id: NO_NAVIGATION", "/page", "none: no page was loaded in it" });
    try testing.expect(std.mem.indexOf(u8, text, "NAVIGATION_1") == null);
    try expectIn(try client.insight("NO_NAVIGATION", "Functions"), &.{"- busy() "});
    // The next one goes with its page.
    try expectIn(try client.says("performance_start_trace", "{\"pageId\":2,\"reload\":false,\"autoStop\":false}"), &.{"is being recorded"});
    _ = try client.says("close_page", "{\"pageId\":2}");
    try expectIn(try client.says("performance_stop_trace", "{\"pageId\":1}"), &.{"Error: no active performance trace recording to stop."});
    try expectIn(try client.says("performance_start_trace", begin), &.{"is being recorded"});
}
